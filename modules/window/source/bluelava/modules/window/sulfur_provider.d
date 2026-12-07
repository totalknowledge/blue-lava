// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.window.sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.modules.window.api;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle;
import bluelava.sulfur.native;
import std.conv : to;
import std.stdio : stderr;
import std.string : toStringz;

enum sulfurWindowModuleIdentifier = "bluelava.window.sulfur";

alias SulfurFrameRenderer = void delegate(sulfur_graphics_target* target, double scale);

interface SulfurWindowAccess
{
    sulfur_window_context* nativeWindowContext();
    sulfur_window* nativeWindow();
    sulfur_graphics_context* nativeGraphics();
    size_t addFrameRenderer(SulfurFrameRenderer renderer);
    void removeFrameRenderer(size_t handle);
}

final class SulfurWindowModule : EngineModule, ModuleLifecycle, WindowCapability, SulfurWindowAccess
{
    private static struct FrameRendererEntry
    {
        size_t handle;
        SulfurFrameRenderer renderer;
    }

    private EngineContext context;
    private WindowRequest request;
    private sulfur_window_context* windowContext;
    private sulfur_window* window;
    private sulfur_graphics_context* graphics;
    private bool eventLoopAttached;
    private sulfur_event_subscription windowSubscription;
    private bool windowSubscribed;
    private sulfur_event_subscription inputSubscription;
    private bool inputSubscribed;
    private sulfur_runtime_hook renderHook;
    private bool renderHookAdded;
    private FrameRendererEntry[] frameRenderers;
    private size_t nextFrameRendererHandle = 1;
    private sulfur_graphics_color clearColor = sulfur_graphics_color(0.04f, 0.05f, 0.09f, 1.0f);

    this(EngineContext context, WindowRequest request)
    {
        this.context = context;
        this.request = request;
    }

    bool initializeModule()
    {
        sulfur_event_loop* loop = context is null ? null : context.eventLoop();
        if (loop is null || sulfur_window_context_create(&windowContext) != SULFUR_STATUS_SUCCESS)
            return false;
        if (sulfur_window_attach_event_loop(windowContext, loop) != SULFUR_STATUS_SUCCESS)
            return false;
        eventLoopAttached = true;
        if (sulfur_window_context_get_graphics(windowContext, &graphics) != SULFUR_STATUS_SUCCESS)
            return false;

        sulfur_window_config config;
        sulfur_window_config_default(&config);
        config.title = request.title.toStringz;
        config.width = request.width;
        config.height = request.height;
        config.resizable = request.resizable;
        if (sulfur_window_create(windowContext, &config, &window) != SULFUR_STATUS_SUCCESS)
            return false;
        if (request.iconResource.length != 0)
            applyTitleIcon();

        if (context.registerEvent(&sulfur_window_event_type, 0, &receiveWindowEvent,
            cast(void*) this, &windowSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        windowSubscribed = true;
        if (context.registerEvent(&sulfur_input_event_type, 50, &routePaneInput,
            cast(void*) this, &inputSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        inputSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_RENDER, 0, &renderFrame,
            cast(void*) this, &renderHook) != SULFUR_STATUS_SUCCESS)
            return false;
        renderHookAdded = true;
        return true;
    }

    bool startModule()
    {
        return true;
    }

    bool executeModule(ulong deltaNanoseconds)
    {
        return true;
    }

    void shutdownModule()
    {
        if (renderHookAdded)
        {
            cast(void) context.removeRuntimeHook(renderHook);
            renderHookAdded = false;
        }
        if (windowSubscribed)
        {
            cast(void) context.unregisterEvent(windowSubscription);
            windowSubscribed = false;
        }
        if (inputSubscribed)
        {
            cast(void) context.unregisterEvent(inputSubscription);
            inputSubscribed = false;
        }
        frameRenderers = null;
        if (eventLoopAttached)
        {
            cast(void) sulfur_window_detach_event_loop(windowContext);
            eventLoopAttached = false;
        }
        if (window !is null)
        {
            sulfur_window_destroy(window);
            window = null;
        }
        if (windowContext !is null)
        {
            sulfur_window_context_destroy(windowContext);
            windowContext = null;
            graphics = null;
        }
    }

    void destroyModule()
    {
    }

    bool isOpen()
    {
        return window !is null && !sulfur_window_should_close(window);
    }

    bool closeRequested()
    {
        return window is null || sulfur_window_should_close(window);
    }

    void requestClose()
    {
        if (window !is null)
            cast(void) sulfur_window_request_close(window);
    }

    sulfur_window_context* nativeWindowContext()
    {
        return windowContext;
    }

    sulfur_window* nativeWindow()
    {
        return window;
    }

    sulfur_graphics_context* nativeGraphics()
    {
        return graphics;
    }

    size_t addFrameRenderer(SulfurFrameRenderer renderer)
    {
        if (renderer is null)
            return 0;
        size_t handle = nextFrameRendererHandle++;
        frameRenderers ~= FrameRendererEntry(handle, renderer);
        return handle;
    }

    void removeFrameRenderer(size_t handle)
    {
        foreach (index, entry; frameRenderers)
        {
            if (entry.handle == handle)
            {
                frameRenderers = frameRenderers[0 .. index] ~ frameRenderers[index + 1 .. $];
                return;
            }
        }
    }

    /// Loads the requested icon through the context's resource cache, decodes it with Sulfur and
    /// sets it as the application icon the compositor shows and as the icon of a title bar Sulfur
    /// draws. A compositor that supports neither leaves the window without one (UNSUPPORTED from
    /// Sulfur). Any other failure is reported as a warning and the window opens without an icon.
    private void applyTitleIcon()
    {
        ResourceCache cache = context.resourceCache();
        ResourceHandle bytes;
        sulfur_status status = cache is null ? SULFUR_STATUS_INVALID_ARGUMENT
            : cache.acquireBytes(request.iconResource, bytes);
        scope (exit) bytes.release();
        if (status != SULFUR_STATUS_SUCCESS)
            return warnIconFailure("unable to load", status);

        const(ubyte)[] encoded = bytes.bytes();
        sulfur_image* image;
        status = sulfur_image_decode_memory(encoded.ptr, encoded.length, 0, 0, &image);
        if (status != SULFUR_STATUS_SUCCESS)
            return warnIconFailure("unable to decode", status);
        scope (exit) sulfur_image_destroy(image);

        sulfur_status application = sulfur_window_set_application_icon(window, image);
        status = sulfur_window_set_title_icon(window, image);
        if (application == SULFUR_STATUS_UNSUPPORTED && status == SULFUR_STATUS_UNSUPPORTED &&
            request.developmentDiagnostics)
            stderr.writeln(sulfurWindowModuleIdentifier, ": info: the compositor shows no application icon ",
                "and draws this window's title bar, so the icon '", request.iconResource, "' is not shown.");
        foreach (result; [application, status])
            if (result != SULFUR_STATUS_SUCCESS && result != SULFUR_STATUS_UNSUPPORTED)
                return warnIconFailure("unable to set", result);
    }

    private void warnIconFailure(string action, sulfur_status status)
    {
        stderr.writeln(sulfurWindowModuleIdentifier, ": warning: ", action, " the window icon '",
            request.iconResource, "': ", sulfur_status_string(status).to!string,
            ". The window opens without an icon.");
    }

    private sulfur_status drawFrame()
    {
        if (window is null || sulfur_window_should_close(window))
            return SULFUR_STATUS_SUCCESS;

        sulfur_graphics_target* target;
        sulfur_status status = sulfur_window_frame_begin(window, &target);
        if (status != SULFUR_STATUS_SUCCESS)
            return status == SULFUR_STATUS_DEVICE_LOST ? status : SULFUR_STATUS_SUCCESS;

        sulfur_window_info info;
        double scale = sulfur_window_get_info(window, &info) == SULFUR_STATUS_SUCCESS
            ? info.display_scale : 1.0;
        cast(void) sulfur_graphics_clear(target, clearColor);
        foreach (entry; frameRenderers)
            entry.renderer(target, scale);
        return sulfur_window_frame_end(window);
    }

    private static extern(C) sulfur_status renderFrame(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* frame, void* user)
    {
        try
        {
            return (cast(SulfurWindowModule) user).drawFrame();
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    private static extern(C) sulfur_event_flow routePaneInput(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurWindowModule) user;
            sulfur_pane* root;
            bool consumed;
            auto status = sulfur_window_get_default_pane(self.window, &root);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                sulfur_input_event event = *cast(const(sulfur_input_event)*) payload;
                status = sulfur_pane_route_input(root, &event, &consumed);
            }
            if (status != SULFUR_STATUS_SUCCESS)
                stderr.writeln(sulfurWindowModuleIdentifier, ": pane input: ", status);
            return consumed ? SULFUR_EVENT_STOP : SULFUR_EVENT_CONTINUE;
        }
        catch (Exception)
        {
            return SULFUR_EVENT_CONTINUE;
        }
    }

    private static extern(C) sulfur_event_flow receiveWindowEvent(const(void)* payload, void* user)
    {
        try
        {
            SulfurWindowModule self = cast(SulfurWindowModule) user;
            const(sulfur_window_event)* event = cast(const(sulfur_window_event)*) payload;
            if (event.window == self.window && event.kind == SULFUR_WINDOW_CLOSE_REQUESTED)
                cast(void) self.context.requestStop();
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

ModuleDescriptor sulfurWindowModuleDescriptor(EngineContext context, WindowRequest request)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurWindowModuleIdentifier;
    descriptor.displayName = "Sulfur Window";
    descriptor.description = "Native windows and frame presentation through Sulfur Windowing.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.providedCapabilities = [windowCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurWindowModule(context, request);
    return descriptor;
}
