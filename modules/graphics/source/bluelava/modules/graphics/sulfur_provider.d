// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.graphics.sulfur_provider;

import bluelava.core.development : ProfileScope, ProfileSection;
import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.modules.graphics.api;
version (BlueLavaGraphicsWindowPanes)
    import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;
import std.conv : to;
import std.stdio : stderr;

enum sulfurGraphicsModuleIdentifier = "bluelava.graphics.sulfur";

/// Sulfur-specific access to the graphics module, for Sulfur-based consumers that sample an
/// offscreen target's texture, read it back, or arrange a pane's layout.
interface SulfurGraphicsAccess
{
    /// The window context's graphics context when a window module is active, otherwise the
    /// module's own. Borrowed: never destroy it.
    sulfur_graphics_context* nativeGraphics();
    sulfur_pane* nativePane(GraphicsHandle pane);
    sulfur_graphics_target* nativeTarget(GraphicsHandle target);
    sulfur_buffer* nativeBuffer(GraphicsBufferHandle buffer);
    bool describeGeometryBuffers(GraphicsGeometryBuffers buffers, out sulfur_graphics_geometry_buffers native);
    sulfur_graphics_texture* nativeTexture(GraphicsTextureHandle texture);
    sulfur_graphics_texture* retainTexture(GraphicsTextureHandle texture);
    void releaseTexture(GraphicsTextureHandle texture);
    bool surfaceViewport(GraphicsHandle handle, out sulfur_scene_viewport viewport);
    GraphicsTextureHandle publishTexture(sulfur_graphics_texture* texture, void delegate() release);
    void retireTexture(GraphicsTextureHandle texture);
}

/// Sulfur view of the frame handed to a renderer.
interface SulfurGraphicsFrame
{
    /// The pane's frame target (in pane space) or the offscreen target, active during the renderer.
    sulfur_graphics_target* nativeTarget();
}

/// Sulfur graphics glue. With the Sulfur window module active it borrows the window context's
/// graphics context and renders its panes inside the window module's frames, where Sulfur
/// composites them by stacking order. Without a window it owns a graphics context, which is
/// enough for offscreen targets. Offscreen targets render from their own runtime render hooks.
///
/// Window panes are compiled only with the `BlueLavaGraphicsWindowPanes` version, which the
/// `graphics_sulfur` target sets. The `graphics_sulfur_offscreen` target builds the same module
/// without it: it links no Sulfur Window library, never borrows a window context, and creates no
/// panes, so headless applications render offscreen targets without a display server.
final class SulfurGraphicsModule : EngineModule, ModuleLifecycle, GraphicsCapability,
    SulfurGraphicsAccess, PersistenceParticipant, GraphicsWindowExtent, GameFrameCapture
{
    private static final class Surface
    {
        SulfurGraphicsModule owner;
        GraphicsHandle handle;
        sulfur_pane* pane;
        sulfur_graphics_target* target;
        GraphicsExtent extent;
        GraphicsRenderer renderer;
        bool redrawEveryFrame;
        bool invalidated = true;
        sulfur_runtime_hook hook;
        bool hookAdded;
    }

    private struct Texture
    {
        sulfur_graphics_texture* native;
        size_t users;
        void delegate() release;
        bool retired;
    }

    private static final class Frame : GraphicsFrame, SulfurGraphicsFrame
    {
        SulfurGraphicsModule owner;
        GraphicsHandle frameHandle;
        sulfur_graphics_target* native;
        GraphicsExtent frameExtent;
        double frameScale = 1.0;

        GraphicsHandle handle() { return frameHandle; }
        GraphicsExtent extent() { return frameExtent; }
        double scale() { return frameScale; }
        sulfur_graphics_target* nativeTarget() { return native; }

        bool drawGeometry(GraphicsGeometryHandle geometry, float[4] color)
        {
            auto resource = geometry.value in owner.geometries;
            return native !is null && resource !is null &&
                sulfur_graphics_draw(native, *resource, sulfur_graphics_color(color[0], color[1], color[2], color[3])) ==
                    SULFUR_STATUS_SUCCESS;
        }
    }

    private EngineContext context;
    version (BlueLavaGraphicsWindowPanes)
        private SulfurWindowAccess window;
    private sulfur_graphics_context* graphics;
    private bool ownsGraphics;
    private size_t frameRenderer;
    private sulfur_runtime_hook presentHook;
    private bool presentHookAdded;
    private sulfur_status paneFailure = SULFUR_STATUS_SUCCESS;
    private Surface[] surfaces;
    private sulfur_buffer*[ulong] buffers;
    private Texture[ulong] textures;
    private sulfur_graphics_geometry*[ulong] geometries;
    private ulong nextHandle = 1;
    private Surface rendering;
    private Frame frame;

    this(EngineContext context)
    {
        this.context = context;
        frame = new Frame;
        frame.owner = this;
    }

    bool initializeModule()
    {
        if (context is null || graphics !is null || anotherGraphicsProviderActive())
            return false;
        version (BlueLavaGraphicsWindowPanes)
            window = cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
        if (!windowed())
        {
            if (sulfur_graphics_context_create(&graphics) != SULFUR_STATUS_SUCCESS)
            {
                graphics = null;
                return false;
            }
            ownsGraphics = true;
            return true;
        }
        return initializeWindowPanes();
    }

    private bool initializeWindowPanes()
    {
        version (BlueLavaGraphicsWindowPanes)
        {

            if (sulfur_window_context_get_graphics(window.nativeWindowContext(), &graphics) !=
                SULFUR_STATUS_SUCCESS)
            {
                graphics = null;
                return false;
            }
            frameRenderer = window.addFrameRenderer(&renderPanes);
            if (frameRenderer == 0)
                return false;
            if (context.registerRuntimeHook(SULFUR_RUNTIME_PRESENT, 0, &reportPaneFailure,
                cast(void*) this, &presentHook) != SULFUR_STATUS_SUCCESS)
                return false;
            presentHookAdded = true;
            return true;
        }
        else
            return false;
    }

    bool startModule()
    {
        return true;
    }

    bool executeModule(ulong deltaNanoseconds)
    {
        return true;
    }

    /// Stops rendering, destroys panes and offscreen targets in reverse creation order, then the
    /// graphics context if the module owns it. A borrowed context stays with the window context.
    void shutdownModule()
    {
        if (presentHookAdded)
        {
            cast(void) context.removeRuntimeHook(presentHook);
            presentHookAdded = false;
        }
        version (BlueLavaGraphicsWindowPanes)
        {
            if (frameRenderer != 0)
            {
                window.removeFrameRenderer(frameRenderer);
                frameRenderer = 0;
            }
        }
        foreach_reverse (surface; surfaces)
            release(surface);
        surfaces = null;
        foreach (geometry; geometries)
            sulfur_graphics_geometry_release(geometry);
        geometries = null;
        foreach (buffer; buffers)
            sulfur_buffer_destroy(buffer);
        buffers = null;
        foreach (ref texture; textures)
            releaseNativeTexture(texture);
        textures = null;
        if (ownsGraphics)
        {
            sulfur_status status = sulfur_graphics_context_destroy(graphics);
            if (status != SULFUR_STATUS_SUCCESS)
                stderr.writeln(sulfurGraphicsModuleIdentifier,
                    ": warning: unable to destroy the graphics context: ",
                    sulfur_status_string(status).to!string, ".");
            ownsGraphics = false;
        }
        graphics = null;
        version (BlueLavaGraphicsWindowPanes)
            window = null;
    }

    void destroyModule()
    {
    }

    bool windowed()
    {
        version (BlueLavaGraphicsWindowPanes)
            return window !is null;
        else
            return false;
    }

    bool windowExtent(out GraphicsExtent extent)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            sulfur_window_information info;
            if (window !is null && sulfur_window_get_information(window.nativeWindow(), &info) == SULFUR_STATUS_SUCCESS)
            {
                extent = GraphicsExtent(info.logical_width, info.logical_height);
                return extent.width != 0 && extent.height != 0;
            }
        }
        return false;
    }

    GraphicsHandle createPane(PaneDescription description, GraphicsRenderer renderer)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            if (window is null || renderer is null)
                return GraphicsHandle.init;
            sulfur_pane_configuration config;
            config.bounds = sulfur_window_rect(description.bounds.x, description.bounds.y,
                description.bounds.width, description.bounds.height);
            config.stacking_order = description.stackingOrder;
            config.visible = description.visible;
            config.buffered = description.buffered;
            Surface surface = newSurface(renderer, description.redrawEveryFrame);
            if (sulfur_pane_create(window.nativeWindow(), &config, &surface.pane) != SULFUR_STATUS_SUCCESS)
                return GraphicsHandle.init;
            surfaces ~= surface;
            cast(void) context.requestRender();
            return surface.handle;
        }
        else
            return GraphicsHandle.init;
    }

    bool setPaneBounds(GraphicsHandle pane, PaneBounds bounds)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            sulfur_window_rect rectangle = sulfur_window_rect(bounds.x, bounds.y, bounds.width,
                bounds.height);
            return changePane(pane, (native) => sulfur_pane_set_bounds(native, &rectangle));
        }
        else
            return false;
    }

    bool setPaneStackingOrder(GraphicsHandle pane, int stackingOrder)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            return changePane(pane, (native) => sulfur_pane_set_stacking_order(native, stackingOrder));
        }
        else
            return false;
    }

    bool setPaneVisible(GraphicsHandle pane, bool visible)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            return changePane(pane, (native) => sulfur_pane_set_visible(native, visible));
        }
        else
            return false;
    }

    GraphicsHandle createOffscreenTarget(OffscreenTargetDescription description,
        GraphicsRenderer renderer)
    {
        if (graphics is null || renderer is null || description.extent.width == 0 ||
            description.extent.height == 0)
            return GraphicsHandle.init;
        Surface surface = newSurface(renderer, description.redrawEveryFrame);
        surface.extent = description.extent;
        if (sulfur_graphics_offscreen_target_create(graphics, description.extent.width,
            description.extent.height, &surface.target) != SULFUR_STATUS_SUCCESS)
            return GraphicsHandle.init;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_RENDER, description.renderPriority,
            &renderOffscreenTarget, cast(void*) surface, &surface.hook) != SULFUR_STATUS_SUCCESS)
        {
            sulfur_graphics_target_destroy(surface.target);
            return GraphicsHandle.init;
        }
        surface.hookAdded = true;
        surfaces ~= surface;
        cast(void) context.requestRender();
        return surface.handle;
    }

    bool drawGameFrame(GraphicsHandle output, bool delegate(GraphicsFrame) drawUi)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            import std.algorithm : sort, SwapStrategy;
            auto dest = find(output);
            GraphicsExtent logical;
            if (!dest || dest.target is null || rendering !is dest || !windowExtent(logical)) return false;
            struct Layer { int order; Surface surface; }
            Layer[] layers;
            if (drawUi !is null) layers ~= Layer(0, null);
            foreach (surface; surfaces)
            {
                if (surface.pane is null) continue;
                sulfur_pane_information info;
                if (sulfur_pane_get_information(surface.pane, &info) != SULFUR_STATUS_SUCCESS) return false;
                if (!info.visible) continue;
                // Never silently stretch a split-screen or inset view across the whole movie.
                if (info.bounds.x || info.bounds.y || info.bounds.width != logical.width ||
                    info.bounds.height != logical.height) return false;
                layers ~= Layer(info.stacking_order, surface);
            }
            if (!layers.length) return false;
            auto extent = dest.extent;
            auto target = dest.target;
            bool ok = sulfur_graphics_clear(target, sulfur_graphics_color(0, 0, 0, 1)) == SULFUR_STATUS_SUCCESS;
            foreach (layer; layers.sort!("a.order < b.order", SwapStrategy.stable)())
            {
                if (!ok) break;
                if (layer.surface !is null)
                {
                    auto paneFrame = new Frame;
                    paneFrame.owner = this;
                    paneFrame.native = target;
                    paneFrame.frameExtent = extent;
                    paneFrame.frameHandle = layer.surface.handle;
                    layer.surface.renderer(paneFrame);
                    paneFrame.native = null;
                }
                else
                {
                    auto uiFrame = new Frame;
                    uiFrame.owner = this;
                    uiFrame.native = target;
                    uiFrame.frameExtent = extent;
                    uiFrame.frameScale = cast(double)extent.width / logical.width;
                    ok = drawUi(uiFrame);
                    uiFrame.native = null;
                }
            }
            return ok;
        }
        else return false;
    }

    bool resizeOffscreenTarget(GraphicsHandle target, GraphicsExtent extent)
    {
        Surface surface = find(target);
        if (surface is null || surface.target is null || surface is rendering ||
            extent.width == 0 || extent.height == 0 ||
            sulfur_graphics_target_resize(surface.target, extent.width, extent.height) !=
                SULFUR_STATUS_SUCCESS)
            return false;
        surface.extent = extent;
        surface.invalidated = true;
        cast(void) context.requestRender();
        return true;
    }

    bool setTargetPresentationPreference(GraphicsHandle target,
        GraphicsPresentationPreference preference)
    {
        sulfur_graphics_presentation_preference nativePref;
        final switch (preference)
        {
            case GraphicsPresentationPreference.vsync:
                nativePref = SULFUR_PRESENTATION_VSYNC;
                break;
            case GraphicsPresentationPreference.lowLatency:
                nativePref = SULFUR_PRESENTATION_LOW_LATENCY;
                break;
            case GraphicsPresentationPreference.allowTearing:
                nativePref = SULFUR_PRESENTATION_ALLOW_TEARING;
                break;
        }
        Surface surface = find(target);
        if (surface !is null && surface.target !is null)
        {
            return sulfur_graphics_target_set_presentation_preference(surface.target, nativePref) ==
                SULFUR_STATUS_SUCCESS;
        }
        version (BlueLavaGraphicsWindowPanes)
        {
            if (window !is null && window.nativeWindow() !is null)
            {
                return sulfur_window_set_presentation_preference(window.nativeWindow(), nativePref) ==
                    SULFUR_STATUS_SUCCESS;
            }
        }
        return false;
    }

    bool targetPresentationInfo(GraphicsHandle target, out GraphicsPresentationInfo info)
    {
        sulfur_graphics_presentation_information raw;
        Surface surface = find(target);
        if (surface !is null && surface.target !is null)
        {
            if (sulfur_graphics_target_get_presentation_information(surface.target, &raw) != SULFUR_STATUS_SUCCESS)
                return false;
            info.requested = cast(GraphicsPresentationPreference) raw.requested;
            info.effective = cast(GraphicsPresentationMode) raw.effective;
            info.changePending = raw.change_pending;
            return true;
        }
        version (BlueLavaGraphicsWindowPanes)
        {
            if (window !is null && window.nativeWindow() !is null)
            {
                if (sulfur_window_get_presentation_information(window.nativeWindow(), &raw) != SULFUR_STATUS_SUCCESS)
                    return false;
                info.requested = cast(GraphicsPresentationPreference) raw.requested;
                info.effective = cast(GraphicsPresentationMode) raw.effective;
                info.changePending = raw.change_pending;
                return true;
            }
        }
        return false;
    }

    bool invalidate(GraphicsHandle handle)
    {
        Surface surface = find(handle);
        if (surface is null)
            return false;
        surface.invalidated = true;
        version (BlueLavaGraphicsWindowPanes)
        {
            if (surface.pane !is null)
                cast(void) sulfur_pane_invalidate(surface.pane);
        }
        cast(void) context.requestRender();
        return true;
    }

    bool destroy(GraphicsHandle handle)
    {
        if (rendering !is null)
            return false;
        foreach (index, surface; surfaces)
        {
            if (surface.handle == handle)
            {
                release(surface);
                surfaces = surfaces[0 .. index] ~ surfaces[index + 1 .. $];
                cast(void) context.requestRender();
                return true;
            }
        }
        return false;
    }

    sulfur_graphics_context* nativeGraphics()
    {
        return graphics;
    }

    GraphicsBufferHandle createBuffer(ulong size, uint usage)
    {
        enum uint validUsage = GraphicsBufferUsage.storage | GraphicsBufferUsage.uniform |
            GraphicsBufferUsage.vertex | GraphicsBufferUsage.index | GraphicsBufferUsage.indirect;
        if (graphics is null || size == 0 || usage == 0 || (usage & ~validUsage) != 0)
            return GraphicsBufferHandle.init;
        sulfur_buffer_description description;
        description.size = size;
        description.preference = SULFUR_MEMORY_AUTOMATIC;
        static foreach (pair; [
            [cast(uint) GraphicsBufferUsage.storage, SULFUR_BUFFER_STORAGE],
            [cast(uint) GraphicsBufferUsage.uniform, SULFUR_BUFFER_UNIFORM],
            [cast(uint) GraphicsBufferUsage.vertex, SULFUR_BUFFER_VERTEX],
            [cast(uint) GraphicsBufferUsage.index, SULFUR_BUFFER_INDEX],
            [cast(uint) GraphicsBufferUsage.indirect, SULFUR_BUFFER_INDIRECT]])
        {
            if ((usage & pair[0]) != 0)
                description.usage |= pair[1];
        }
        sulfur_buffer* buffer;
        if (sulfur_graphics_buffer_create(graphics, &description, &buffer) != SULFUR_STATUS_SUCCESS)
            return GraphicsBufferHandle.init;
        auto handle = GraphicsBufferHandle(nextHandle++);
        buffers[handle.value] = buffer;
        return handle;
    }

    bool writeBuffer(GraphicsBufferHandle handle, ulong offset, const(ubyte)[] bytes)
    {
        auto buffer = nativeBuffer(handle);
        return buffer !is null &&
            sulfur_buffer_write(buffer, offset, bytes.ptr, bytes.length) == SULFUR_STATUS_SUCCESS;
    }

    bool readBuffer(GraphicsBufferHandle handle, ulong offset, ubyte[] bytes)
    {
        auto buffer = nativeBuffer(handle);
        return buffer !is null &&
            sulfur_buffer_read(buffer, offset, bytes.ptr, bytes.length) == SULFUR_STATUS_SUCCESS;
    }

    bool destroyBuffer(GraphicsBufferHandle handle)
    {
        auto buffer = nativeBuffer(handle);
        if (buffer is null)
            return false;
        sulfur_buffer_destroy(buffer);
        return buffers.remove(handle.value);
    }

    sulfur_buffer* nativeBuffer(GraphicsBufferHandle handle)
    {
        auto buffer = handle.value in buffers;
        return buffer is null ? null : *buffer;
    }

    GraphicsTextureHandle createWritableTexture(GraphicsExtent extent, GraphicsTextureFormat format)
    {
        if (graphics is null || format < GraphicsTextureFormat.min || format > GraphicsTextureFormat.max)
            return GraphicsTextureHandle.init;
        sulfur_graphics_texture* texture;
        auto nativeFormat = format == GraphicsTextureFormat.rgba8 ? SULFUR_IMAGE_RGBA8 : SULFUR_IMAGE_RGBA32F;
        if (sulfur_graphics_storage_texture_create(graphics, extent.width, extent.height, nativeFormat, &texture) !=
            SULFUR_STATUS_SUCCESS)
            return GraphicsTextureHandle.init;
        auto handle = GraphicsTextureHandle(nextHandle++);
        textures[handle.value] = Texture(texture);
        return handle;
    }

    bool destroyTexture(GraphicsTextureHandle handle)
    {
        auto texture = handle.value in textures;
        if (texture is null || texture.users != 0 || texture.release !is null)
            return false;
        releaseNativeTexture(*texture);
        return textures.remove(handle.value);
    }

    sulfur_graphics_texture* nativeTexture(GraphicsTextureHandle handle)
    {
        auto texture = handle.value in textures;
        return texture is null || (texture.retired && texture.users == 0) ? null : texture.native;
    }

    sulfur_graphics_texture* retainTexture(GraphicsTextureHandle handle)
    {
        auto texture = handle.value in textures;
        if (texture is null || texture.retired)
            return null;
        ++texture.users;
        return texture.native;
    }

    void releaseTexture(GraphicsTextureHandle handle)
    {
        auto texture = handle.value in textures;
        if (texture !is null && texture.users != 0 && --texture.users == 0 && texture.retired)
        {
            releaseNativeTexture(*texture);
            textures.remove(handle.value);
        }
    }

    GraphicsTextureHandle publishTexture(sulfur_graphics_texture* texture, void delegate() release)
    {
        if (texture is null || release is null || graphics is null)
            return GraphicsTextureHandle.init;
        auto handle = GraphicsTextureHandle(nextHandle++);
        textures[handle.value] = Texture(texture, 0, release);
        return handle;
    }

    void retireTexture(GraphicsTextureHandle handle)
    {
        auto texture = handle.value in textures;
        if (texture is null || texture.release is null)
            return;
        texture.retired = true;
        if (texture.users == 0)
        {
            releaseNativeTexture(*texture);
            textures.remove(handle.value);
        }
    }

    private static void releaseNativeTexture(ref Texture texture)
    {
        if (texture.release is null)
            sulfur_graphics_texture_release(texture.native);
        else
            texture.release();
    }

    bool describeGeometryBuffers(GraphicsGeometryBuffers buffers, out sulfur_graphics_geometry_buffers native)
    {
        if (buffers.topology < GraphicsTopology.min || buffers.topology > GraphicsTopology.max)
            return false;
        enum sulfur_graphics_topology[] topologies = [SULFUR_GRAPHICS_TRIANGLES, SULFUR_GRAPHICS_TRIANGLE_STRIP,
            SULFUR_GRAPHICS_LINES, SULFUR_GRAPHICS_LINE_STRIP, SULFUR_GRAPHICS_POINTS];
        native.vertices = nativeBuffer(buffers.vertices);
        native.indices = nativeBuffer(buffers.indices);
        native.indirect = nativeBuffer(buffers.indirect);
        if (native.vertices is null || (buffers.indices.value != 0 && native.indices is null) ||
            (buffers.indirect.value != 0 && native.indirect is null))
            return false;
        native.vertex_offset = buffers.vertexOffset;
        native.index_offset = buffers.indexOffset;
        native.indirect_offset = buffers.indirectOffset;
        native.vertex_count = buffers.vertexCount;
        native.index_count = buffers.indexCount;
        native.topology = topologies[buffers.topology];
        native.bounds.min = sulfur_vec3f(buffers.boundsMinimum[0], buffers.boundsMinimum[1], buffers.boundsMinimum[2]);
        native.bounds.max = sulfur_vec3f(buffers.boundsMaximum[0], buffers.boundsMaximum[1], buffers.boundsMaximum[2]);
        native.has_texcoords = buffers.hasTextureCoordinates;
        native.has_normals = buffers.hasNormals;
        return true;
    }

    GraphicsGeometryHandle createGeometry(GraphicsGeometryBuffers buffers)
    {
        sulfur_graphics_geometry_buffers description;
        sulfur_graphics_geometry* geometry;
        if (!describeGeometryBuffers(buffers, description) ||
            sulfur_graphics_geometry_create_from_buffers(graphics, &description, &geometry) != SULFUR_STATUS_SUCCESS)
            return GraphicsGeometryHandle.init;
        auto handle = GraphicsGeometryHandle(nextHandle++);
        geometries[handle.value] = geometry;
        return handle;
    }

    bool destroyGeometry(GraphicsGeometryHandle handle)
    {
        auto geometry = handle.value in geometries;
        if (geometry is null)
            return false;
        sulfur_graphics_geometry_release(*geometry);
        return geometries.remove(handle.value);
    }

    sulfur_pane* nativePane(GraphicsHandle pane)
    {
        Surface surface = find(pane);
        return surface is null ? null : surface.pane;
    }

    sulfur_graphics_target* nativeTarget(GraphicsHandle target)
    {
        Surface surface = find(target);
        return surface is null ? null : surface.target;
    }

    bool surfaceViewport(GraphicsHandle handle, out sulfur_scene_viewport viewport)
    {
        Surface surface = find(handle);
        if (surface is null)
            return false;
        version (BlueLavaGraphicsWindowPanes)
        {
            if (surface.pane !is null)
            {
                sulfur_pane_information info;
                if (sulfur_pane_get_information(surface.pane, &info) != SULFUR_STATUS_SUCCESS || !info.visible)
                    return false;
                viewport = sulfur_scene_viewport(info.bounds.x, info.bounds.y, info.bounds.width, info.bounds.height);
                return viewport.width > 0 && viewport.height > 0;
            }
        }
        viewport = sulfur_scene_viewport(0, 0, surface.extent.width, surface.extent.height);
        return viewport.width > 0 && viewport.height > 0;
    }

    private bool anotherGraphicsProviderActive()
    {
        foreach (descriptor; context.modules().findByCapability(graphicsCapability))
            if (descriptor.identifier != sulfurGraphicsModuleIdentifier &&
                context.modules().moduleIsActive(descriptor.identifier))
                return true;
        return false;
    }

    private Surface newSurface(GraphicsRenderer renderer, bool redrawEveryFrame)
    {
        Surface surface = new Surface;
        surface.owner = this;
        surface.handle = GraphicsHandle(nextHandle++);
        surface.renderer = renderer;
        surface.redrawEveryFrame = redrawEveryFrame;
        return surface;
    }

    private Surface find(GraphicsHandle handle)
    {
        foreach (surface; surfaces)
            if (surface.handle == handle)
                return surface;
        return null;
    }

    /// Releases a surface through Sulfur: a pane still referenced by an in-flight frame is
    /// destroyed by Sulfur when that frame completes, and a target is destroyed after its
    /// last submission.
    private void release(Surface surface)
    {
        if (surface.hookAdded)
        {
            cast(void) context.removeRuntimeHook(surface.hook);
            surface.hookAdded = false;
        }
        version (BlueLavaGraphicsWindowPanes)
        {
            if (surface.pane !is null)
            {
                sulfur_pane_destroy(surface.pane);
                surface.pane = null;
            }
        }
        if (surface.target !is null)
        {
            cast(void) sulfur_graphics_target_wait(surface.target);
            sulfur_graphics_target_destroy(surface.target);
            surface.target = null;
        }
    }

    private void draw(Surface surface, sulfur_graphics_target* target, GraphicsExtent extent,
        double scale)
    {
        rendering = surface;
        scope (exit)
        {
            rendering = null;
            frame.native = null;
        }
        frame.frameHandle = surface.handle;
        frame.native = target;
        frame.frameExtent = extent;
        frame.frameScale = scale;
        surface.renderer(frame);
    }

    private static extern(C) sulfur_status renderOffscreenTarget(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            Surface surface = cast(Surface) user;
            if (!surface.redrawEveryFrame && !surface.invalidated)
                return SULFUR_STATUS_SUCCESS;
            auto profiled = ProfileScope(surface.owner.context.development.profiler, ProfileSection.render);
            sulfur_status status = sulfur_graphics_begin(surface.target, surface.extent.width,
                surface.extent.height, 1);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            surface.owner.draw(surface, surface.target, surface.extent, 1.0);
            status = sulfur_graphics_end(surface.target);
            if (status == SULFUR_STATUS_SUCCESS)
                surface.invalidated = false;
            if (surface.redrawEveryFrame)
                cast(void) surface.owner.context.requestRender();
            return status;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    version (BlueLavaGraphicsWindowPanes)
    {
        /// Applies `change` to a pane and requests a frame when it left the pane different.
        private bool changePane(GraphicsHandle pane, scope sulfur_status delegate(sulfur_pane*) change)
        {
            sulfur_pane* native = nativePane(pane);
            sulfur_pane_information before, after;
            if (native is null || sulfur_pane_get_information(native, &before) != SULFUR_STATUS_SUCCESS ||
                change(native) != SULFUR_STATUS_SUCCESS)
                return false;
            if (sulfur_pane_get_information(native, &after) != SULFUR_STATUS_SUCCESS || before != after)
                cast(void) context.requestRender();
            return true;
        }

        /// Renders the panes inside the window module's frame. Sulfur composites them by stacking
        /// order when the window frame ends, so the order of these calls does not matter.
        private void renderPanes(sulfur_graphics_target* windowTarget, double scale)
        {
            foreach (surface; surfaces)
            {
                if (surface.pane is null)
                    continue;
                sulfur_status status;
                if (!surface.redrawEveryFrame && !surface.invalidated)
                {
                    status = sulfur_pane_frame_reuse(surface.pane);
                    if (status == SULFUR_STATUS_SUCCESS)
                        continue;
                    if (status != SULFUR_STATUS_RESOURCE_BUSY)
                    {
                        paneFailure = status;
                        continue;
                    }
                }
                sulfur_graphics_target* paneTarget;
                status = sulfur_pane_frame_begin(surface.pane, &paneTarget);
                if (status == SULFUR_STATUS_RESOURCE_BUSY)
                {
                    cast(void) context.requestRender();
                    continue;
                }
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    paneFailure = status;
                    continue;
                }
                sulfur_pane_information info;
                GraphicsExtent extent = sulfur_pane_get_information(surface.pane, &info) == SULFUR_STATUS_SUCCESS
                    ? GraphicsExtent(info.bounds.width, info.bounds.height) : GraphicsExtent.init;
                draw(surface, paneTarget, extent, scale);
                status = sulfur_pane_frame_end(surface.pane);
                if (status == SULFUR_STATUS_SUCCESS)
                    surface.invalidated = false;
                else
                    paneFailure = status;
                if (surface.redrawEveryFrame && info.visible)
                    cast(void) context.requestRender();
            }
        }

        /// Returns a pane failure recorded during the window frame, which the window's frame
        /// renderer interface cannot return itself, so Sulfur's run stops with that status.
        private static extern(C) sulfur_status reportPaneFailure(sulfur_runtime* runtime,
            const(sulfur_runtime_context)* tick, void* user)
        {
            SulfurGraphicsModule self = cast(SulfurGraphicsModule) user;
            sulfur_status status = self.paneFailure;
            self.paneFailure = SULFUR_STATUS_SUCCESS;
            return status;
        }
    }

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return sulfurGraphicsModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreDomainsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        import std.conv : to;
        error = null;
        // Persist explicitly requested generated graphics buffer contents and surface config metadata;
        // never serialize native Vulkan device/pipeline/target handles.
        foreach (id, buf; buffers)
        {
            if (buf is null) continue;
            sulfur_buffer_information info;
            if (sulfur_buffer_get_information(buf, &info) != SULFUR_STATUS_SUCCESS || info.size == 0)
                continue;
            auto bytes = new ubyte[cast(size_t) info.size];
            if (!readBuffer(GraphicsBufferHandle(id), 0, bytes))
                continue;
            entries ~= PersistenceEntry(participantIdentifier(),
                "graphics_buffer:" ~ id.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("handle", propUint(id)),
                    PropertyMapEntry("byteSize", propUint(info.size)),
                    PropertyMapEntry("usage", propUint(info.usage)),
                    PropertyMapEntry("bytes", propBytes(bytes)),
                ]));
        }
        foreach (surface; surfaces)
        {
            if (surface is null) continue;
            entries ~= PersistenceEntry(participantIdentifier(),
                "graphics_surface:" ~ surface.handle.value.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("handle", propUint(surface.handle.value)),
                    PropertyMapEntry("width", propUint(surface.extent.width)),
                    PropertyMapEntry("height", propUint(surface.extent.height)),
                    PropertyMapEntry("redrawEveryFrame", propBool(surface.redrawEveryFrame)),
                ]));
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed graphics persistence entry";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.recordKey.length > 16 && entry.recordKey[0 .. 16] == "graphics_buffer:")
            {
                ulong id = propMapUint(entry.payload, "handle", 0);
                PropertyValue bytesVal;
                if (propMapGet(entry.payload, "bytes", bytesVal) &&
                    bytesVal.kind == PropertyValueKind.bytes &&
                    (id in buffers) !is null)
                {
                    cast(void) writeBuffer(GraphicsBufferHandle(id), 0, bytesVal.bytesValue);
                }
            }
            else if (entry.recordKey.length > 17 && entry.recordKey[0 .. 17] == "graphics_surface:")
            {
                ulong id = propMapUint(entry.payload, "handle", 0);
                uint w = cast(uint) propMapUint(entry.payload, "width", 0);
                uint h = cast(uint) propMapUint(entry.payload, "height", 0);
                foreach (surface; surfaces)
                {
                    if (surface !is null && surface.handle.value == id)
                    {
                        // A pane's creator decides how it redraws. The saved pane with this handle may
                        // have been another one.
                        if (surface.pane is null)
                            surface.redrawEveryFrame = propMapBool(entry.payload, "redrawEveryFrame",
                                surface.redrawEveryFrame);
                        if (surface.target !is null && w > 0 && h > 0 &&
                            (w != surface.extent.width || h != surface.extent.height))
                        {
                            cast(void) resizeOffscreenTarget(surface.handle, GraphicsExtent(w, h));
                        }
                        surface.invalidated = true;
                        break;
                    }
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        foreach (surface; surfaces)
        {
            if (surface !is null) surface.invalidated = true;
        }
        cast(void) this.context.requestRender();
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
    }
}

ModuleDescriptor sulfurGraphicsModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurGraphicsModuleIdentifier;
    descriptor.displayName = "Sulfur Graphics";
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer, ModuleExecutionEnvironment.headless];
    version (BlueLavaGraphicsWindowPanes)
    {
        descriptor.description = "Vulkan rendering through Sulfur Graphics: window panes and offscreen targets.";
        descriptor.optionalDependencies = [sulfurWindowModuleIdentifier];
    }
    else
    {
        descriptor.description = "Vulkan rendering through Sulfur Graphics: offscreen targets, without a window.";
        descriptor.executionEnvironments ~= ModuleExecutionEnvironment.server;
    }
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.providedCapabilities = [graphicsCapability];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurGraphicsModule(context);
    return descriptor;
}
