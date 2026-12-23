// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.presentation_sulfur;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.core.scripting;
import std.conv : to;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleIdentifier, SulfurGraphicsAccess, SulfurGraphicsFrame;
import bluelava.modules.ui.api;
import bluelava.modules.video.api;
import bluelava.modules.video.presentation_api;
import bluelava.modules.video.sulfur_provider : mapStatus, SulfurVideoAccess, sulfurVideoModuleIdentifier;
import bluelava.sulfur.native;
import std.algorithm : min, max;

enum sulfurVideoPresentationModuleIdentifier = "bluelava.video.presentation.sulfur";

ModuleDescriptor sulfurVideoPresentationModuleDescriptor(EngineContext engine)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurVideoPresentationModuleIdentifier;
    descriptor.displayName = "Sulfur Video Presentation";
    descriptor.description = "Present Video playback through Sulfur Graphics";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.requiredDependencies = [sulfurGraphicsModuleIdentifier, sulfurVideoModuleIdentifier];
    descriptor.providedCapabilities = [videoPresentationCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new SulfurVideoPresentation(engine);
    return descriptor;
}

private final class Presentation
{
    GraphicsTextureHandle texture;
    sulfur_graphics_video* bridge;
    sulfur_video_frame* uploaded;
    uint width, height;
    VideoStatus status;
    UiCapability ui;
    SulfurUiTextureAccess uiTextures;
    UiControlHandle label;
    GraphicsExtent labelExtent;
    bool[ulong] samplingSurfaces;
}

private final class SulfurVideoPresentation : EngineModule, ModuleLifecycle, VideoPresentationCapability, ScriptBindingProvider
{
    private EngineContext engine;
    private SulfurGraphicsAccess graphics;
    private GraphicsCapability graphicsApi;
    private SulfurVideoAccess nativeVideo;
    private VideoCapability video;
    private Presentation[ulong] presentations;
    private sulfur_runtime_hook hook;
    private sulfur_graphics_geometry* quad;

    this(EngineContext engine) { this.engine = engine; }

    ScriptBindings scriptBindings(const ScriptingConfig)
    {
        auto signature = new ScriptSignature([SULFUR_EMBED_I64]);
        void* self = cast(void*) this;
        return ScriptBindings([
            ScriptFunction(ScriptApiSurface.video, "video_attach_texture", signature,
                &scriptCallTrampoline!(SulfurVideoPresentation, "scriptAttach", "video_attach_texture"), self),
            ScriptFunction(ScriptApiSurface.video, "video_detach_texture", signature,
                &scriptCallTrampoline!(SulfurVideoPresentation, "scriptDetach", "video_detach_texture"), self),
            ScriptFunction(ScriptApiSurface.video, "video_texture",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(SulfurVideoPresentation, "scriptTexture", "video_texture"), self),
        ]);
    }

    sulfur_status scriptAttach(ref ScriptCall call)
    {
        VideoHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto status = attach(handle);
        return status == VideoStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status scriptDetach(ref ScriptCall call)
    {
        VideoHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto status = detach(handle);
        return status == VideoStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status scriptTexture(ref ScriptCall call)
    {
        VideoHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        GraphicsTextureHandle textureHandle;
        auto status = texture(handle, textureHandle);
        return status == VideoStatus.success ? call.returnInteger(cast(long) textureHandle.value) :
            call.failRuntime(to!string(status));
    }

    bool initializeModule()
    {
        auto graphicsModule = engine.modules().activeModule(sulfurGraphicsModuleIdentifier);
        graphics = cast(SulfurGraphicsAccess) graphicsModule;
        graphicsApi = cast(GraphicsCapability) graphicsModule;
        auto provider = engine.modules().activeModule(sulfurVideoModuleIdentifier);
        nativeVideo = cast(SulfurVideoAccess) provider;
        video = cast(VideoCapability) provider;
        return graphics !is null && graphicsApi !is null && nativeVideo !is null && video !is null;
    }

    private sulfur_status createQuad()
    {
        immutable float[8] corners = [0, 0, 1, 0, 1, 1, 0, 1];
        immutable uint[6] indices = [0, 1, 2, 0, 2, 3];
        sulfur_graphics_geometry_description geometry;
        geometry.positions = corners.ptr;
        geometry.position_components = 2;
        geometry.vertex_count = 4;
        geometry.texcoords = corners.ptr;
        geometry.indices = indices.ptr;
        geometry.index_count = 6;
        geometry.topology = SULFUR_GRAPHICS_TRIANGLES;
        return sulfur_graphics_geometry_create(graphics.nativeGraphics(), &geometry, &quad);
    }

    bool startModule()
    {
        return engine.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, 0, &onPrepare, cast(void*) this, &hook) ==
            SULFUR_STATUS_SUCCESS;
    }

    bool executeModule(ulong deltaNanoseconds) { return true; }
    void shutdownModule()
    {
        if (hook != 0)
            cast(void) engine.removeRuntimeHook(hook);
    }
    void destroyModule()
    {
        foreach (presentation; presentations)
            release(presentation);
        presentations = null;
        sulfur_graphics_geometry_release(quad);
        quad = null;
    }

    VideoStatus attach(VideoHandle handle)
    {
        VideoPlayback playback;
        if (!engine.isOwnerThread() || video.inspect(handle, playback) != VideoStatus.success)
            return VideoStatus.notFound;
        if ((handle.value in presentations) is null)
            presentations[handle.value] = new Presentation;
        cast(void) engine.requestRender();
        return VideoStatus.success;
    }

    VideoStatus detach(VideoHandle handle)
    {
        if (!engine.isOwnerThread())
            return VideoStatus.invalidArgument;
        auto entry = handle.value in presentations;
        if (entry is null)
            return VideoStatus.notFound;
        release(*entry);
        presentations.remove(handle.value);
        cast(void) engine.requestRender();
        return VideoStatus.success;
    }

    VideoStatus texture(VideoHandle handle, out GraphicsTextureHandle texture)
    {
        if (!engine.isOwnerThread())
            return VideoStatus.invalidArgument;
        auto entry = handle.value in presentations;
        if (entry is null)
            return VideoStatus.notFound;
        texture = (*entry).texture;
        return (*entry).status;
    }

    VideoStatus showInUi(VideoHandle handle, UiControlHandle parent, GraphicsExtent extent, out UiControlHandle control)
    {
        if (!engine.isOwnerThread() || extent.width == 0 || extent.height == 0)
            return VideoStatus.invalidArgument;
        auto module_ = engine.modules().capabilityProvider(uiCapability);
        auto ui = cast(UiCapability) module_;
        auto textures = cast(SulfurUiTextureAccess) module_;
        if (ui is null || textures is null)
            return VideoStatus.unsupported;
        auto result = attach(handle);
        if (result != VideoStatus.success)
            return result;
        auto presentation = presentations[handle.value];
        if (presentation.label.isValid())
            return VideoStatus.invalidArgument;
        UiControlDescription description;
        description.kind = UiControlKind.label;
        description.hasAcceptsInput = true;
        description.acceptsInput = false;
        UiFailure failure;
        if (ui.createControl(parent, description, control, failure) != UiStatus.success)
            return VideoStatus.backendFailure;
        presentation.ui = ui;
        presentation.uiTextures = textures;
        presentation.label = control;
        presentation.labelExtent = extent;
        if (presentation.texture.value != 0)
        {
            auto status = setUiTexture(presentation, graphics.nativeTexture(presentation.texture),
                presentation.width, presentation.height);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                cast(void) ui.destroyControl(control);
                presentation.label = UiControlHandle.init;
                control = UiControlHandle.init;
                return mapStatus(status);
            }
        }
        return VideoStatus.success;
    }

    VideoStatus draw(VideoHandle handle, GraphicsFrame frame, VideoPlacement placement)
    {
        auto target = cast(SulfurGraphicsFrame) frame;
        if (!engine.isOwnerThread() || target is null || placement.fit < VideoFit.min ||
            placement.fit > VideoFit.max ||
            !(placement.horizontalAlignment >= 0 && placement.horizontalAlignment <= 1) ||
            !(placement.verticalAlignment >= 0 && placement.verticalAlignment <= 1) ||
            !(placement.opacity >= 0 && placement.opacity <= 1))
            return VideoStatus.invalidArgument;
        auto entry = handle.value in presentations;
        if (entry is null)
            return VideoStatus.notFound;
        auto presentation = *entry;
        if (presentation.texture.value == 0)
            return presentation.status;
        auto extent = frame.extent();
        float width = extent.width, height = extent.height;
        if (placement.fit != VideoFit.stretch)
        {
            float sx = width / presentation.width, sy = height / presentation.height;
            float scale = placement.fit == VideoFit.contain ? min(sx, sy) : max(sx, sy);
            width = scale * presentation.width;
            height = scale * presentation.height;
        }
        float x = (extent.width - width) * placement.horizontalAlignment;
        float y = (extent.height - height) * placement.verticalAlignment;
        auto native = target.nativeTarget();
        auto status = sulfur_graphics_push_state(native);
        if (status != SULFUR_STATUS_SUCCESS)
            return mapStatus(status);
        auto transform = sulfur_transform_2d_to_mat4f(sulfur_transform_2d_matrix_f64(width, 0, 0, height, x, y));
        status = sulfur_graphics_apply_transform(native, transform);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_graphics_draw_textured(native, quad, graphics.nativeTexture(presentation.texture),
                null, SULFUR_GRAPHICS_FILTER_LINEAR, sulfur_graphics_color(1, 1, 1, placement.opacity));
            if (status == SULFUR_STATUS_SUCCESS && frame.handle().isValid())
                presentation.samplingSurfaces[frame.handle().value] = true;
        }
        auto restored = sulfur_graphics_pop_state(native);
        return mapStatus(status == SULFUR_STATUS_SUCCESS ? restored : status);
    }

    private void release(Presentation presentation)
    {
        if (presentation.label.isValid())
        {
            cast(void) presentation.ui.destroyControl(presentation.label);
            presentation.label = UiControlHandle.init;
        }
        clear(presentation);
    }

    private sulfur_status setUiTexture(Presentation presentation, sulfur_graphics_texture* texture,
        uint width, uint height)
    {
        return presentation.label.isValid() ? presentation.uiTextures.setControlTexture(presentation.label.value,
            texture, width, height, presentation.labelExtent.width, presentation.labelExtent.height) :
            SULFUR_STATUS_SUCCESS;
    }

    private void clear(Presentation presentation, bool clearLabel = true)
    {
        if (clearLabel)
            cast(void) setUiTexture(presentation, null, 0, 0);
        graphics.retireTexture(presentation.texture);
        presentation.texture = GraphicsTextureHandle.init;
        presentation.bridge = null;
        sulfur_video_frame_release(presentation.uploaded);
        presentation.uploaded = null;
    }

    private VideoStatus upload(Presentation presentation, sulfur_video_frame* frame)
    {
        foreach (id; presentation.samplingSurfaces.keys)
        {
            auto handle = GraphicsHandle(id);
            auto target = graphics.nativeTarget(handle);
            if (target !is null)
            {
                auto status = sulfur_graphics_target_wait(target);
                if (status != SULFUR_STATUS_SUCCESS)
                    return mapStatus(status);
            }
            else if (graphics.nativePane(handle) !is null)
                cast(void) graphicsApi.invalidate(handle);
            else
                presentation.samplingSurfaces.remove(id);
        }
        auto desc = sulfur_video_frame_get_description(frame);
        if (presentation.bridge !is null && presentation.width == desc.width && presentation.height == desc.height)
            return mapStatus(sulfur_graphics_video_update(presentation.bridge, frame));

        sulfur_graphics_video* bridge;
        auto status = sulfur_graphics_video_create(graphics.nativeGraphics(), desc.width, desc.height, &bridge);
        if (status == SULFUR_STATUS_SUCCESS && quad is null)
            status = createQuad();
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_graphics_video_update(bridge, frame);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_graphics_video_destroy(bridge);
            return mapStatus(status);
        }

        auto registered = graphics.publishTexture(sulfur_graphics_video_texture(bridge),
            () => sulfur_graphics_video_destroy(bridge));
        if (registered.value == 0)
        {
            sulfur_graphics_video_destroy(bridge);
            return VideoStatus.backendFailure;
        }
        status = setUiTexture(presentation, sulfur_graphics_video_texture(bridge), desc.width, desc.height);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            graphics.retireTexture(registered);
            return mapStatus(status);
        }
        clear(presentation, false);
        presentation.bridge = bridge;
        presentation.texture = registered;
        presentation.width = desc.width;
        presentation.height = desc.height;
        return VideoStatus.success;
    }

    private extern(C) static sulfur_status onPrepare(sulfur_runtime*, const(sulfur_runtime_context)*, void* user)
    {
        try
        {
            auto provider = cast(SulfurVideoPresentation) user;
            foreach (id; provider.presentations.keys)
            {
                auto presentation = provider.presentations[id];
                auto handle = VideoHandle(id);
                auto frame = provider.nativeVideo.retainVideoFrame(handle);
                scope (exit) sulfur_video_frame_release(frame);
                if (frame is null)
                {
                    VideoPlayback playback;
                    if (provider.video.inspect(handle, playback) != VideoStatus.success)
                        cast(void) provider.detach(handle);
                    else if (presentation.uploaded !is null)
                        provider.clear(presentation);
                    continue;
                }
                if (frame == presentation.uploaded)
                    continue;
                presentation.status = provider.upload(presentation, frame);
                if (presentation.status == VideoStatus.busy)
                    cast(void) provider.engine.requestRender();
                if (presentation.status == VideoStatus.success)
                {
                    sulfur_video_frame_release(presentation.uploaded);
                    presentation.uploaded = frame;
                    frame = null;
                    cast(void) provider.engine.requestRender();
                }
            }
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }
}
