// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.graphics.sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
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
    bool surfaceViewport(GraphicsHandle handle, out sulfur_scene_viewport viewport);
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
    SulfurGraphicsAccess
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

    private static final class Frame : GraphicsFrame, SulfurGraphicsFrame
    {
        GraphicsHandle frameHandle;
        sulfur_graphics_target* native;
        GraphicsExtent frameExtent;
        double frameScale = 1.0;

        GraphicsHandle handle() { return frameHandle; }
        GraphicsExtent extent() { return frameExtent; }
        double scale() { return frameScale; }
        sulfur_graphics_target* nativeTarget() { return native; }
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
    private ulong nextHandle = 1;
    private Surface rendering;
    private Frame frame;

    this(EngineContext context)
    {
        this.context = context;
        frame = new Frame;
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

    GraphicsHandle createPane(PaneDescription description, GraphicsRenderer renderer)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            if (window is null || renderer is null)
                return GraphicsHandle.init;
            sulfur_pane_config config;
            config.bounds = sulfur_window_rect(description.bounds.x, description.bounds.y,
                description.bounds.width, description.bounds.height);
            config.stacking_order = description.stackingOrder;
            config.visible = description.visible;
            config.buffered = description.buffered;
            Surface surface = newSurface(renderer, description.redrawEveryFrame);
            if (sulfur_pane_create(window.nativeWindow(), &config, &surface.pane) != SULFUR_STATUS_SUCCESS)
                return GraphicsHandle.init;
            surfaces ~= surface;
            return surface.handle;
        }
        else
            return GraphicsHandle.init;
    }

    bool setPaneBounds(GraphicsHandle pane, PaneBounds bounds)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            sulfur_pane* native = nativePane(pane);
            sulfur_window_rect rectangle = sulfur_window_rect(bounds.x, bounds.y, bounds.width,
                bounds.height);
            return native !is null && sulfur_pane_set_bounds(native, &rectangle) == SULFUR_STATUS_SUCCESS;
        }
        else
            return false;
    }

    bool setPaneStackingOrder(GraphicsHandle pane, int stackingOrder)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            sulfur_pane* native = nativePane(pane);
            return native !is null &&
                sulfur_pane_set_stacking_order(native, stackingOrder) == SULFUR_STATUS_SUCCESS;
        }
        else
            return false;
    }

    bool setPaneVisible(GraphicsHandle pane, bool visible)
    {
        version (BlueLavaGraphicsWindowPanes)
        {
            sulfur_pane* native = nativePane(pane);
            return native !is null && sulfur_pane_set_visible(native, visible) == SULFUR_STATUS_SUCCESS;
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
        return surface.handle;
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
        return true;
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
                return true;
            }
        }
        return false;
    }

    sulfur_graphics_context* nativeGraphics()
    {
        return graphics;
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
                sulfur_pane_info info;
                if (sulfur_pane_get_info(surface.pane, &info) != SULFUR_STATUS_SUCCESS || !info.visible)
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
        scope (exit) rendering = null;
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
            sulfur_status status = sulfur_graphics_begin(surface.target, surface.extent.width,
                surface.extent.height, 1);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            surface.owner.draw(surface, surface.target, surface.extent, 1.0);
            status = sulfur_graphics_end(surface.target);
            if (status == SULFUR_STATUS_SUCCESS)
                surface.invalidated = false;
            return status;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    version (BlueLavaGraphicsWindowPanes)
    {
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
                    continue;
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    paneFailure = status;
                    continue;
                }
                sulfur_pane_info info;
                GraphicsExtent extent = sulfur_pane_get_info(surface.pane, &info) == SULFUR_STATUS_SUCCESS
                    ? GraphicsExtent(info.bounds.width, info.bounds.height) : GraphicsExtent.init;
                draw(surface, paneTarget, extent, scale);
                status = sulfur_pane_frame_end(surface.pane);
                if (status == SULFUR_STATUS_SUCCESS)
                    surface.invalidated = false;
                else
                    paneFailure = status;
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
}

ModuleDescriptor sulfurGraphicsModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurGraphicsModuleIdentifier;
    descriptor.displayName = "Sulfur Graphics";
    version (BlueLavaGraphicsWindowPanes)
    {
        descriptor.description = "Vulkan rendering through Sulfur Graphics: window panes and offscreen targets.";
        descriptor.optionalDependencies = [sulfurWindowModuleIdentifier];
    }
    else
        descriptor.description = "Vulkan rendering through Sulfur Graphics: offscreen targets, without a window.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.providedCapabilities = [graphicsCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer, ModuleExecutionEnvironment.headless];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurGraphicsModule(context);
    return descriptor;
}
