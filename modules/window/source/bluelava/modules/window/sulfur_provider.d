// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.window.sulfur_provider;

import bluelava.core.configuration;
import bluelava.core.builtin_resource : builtinBrandingIcon;
import bluelava.core.context : EngineContext, EventBatchSubscription;
import bluelava.core.development : ProfileScope, ProfileSection;
import bluelava.core.module_descriptors;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.window.api;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurWindowModuleIdentifier = "bluelava.window.sulfur";

alias SulfurFrameRenderer = void delegate(sulfur_graphics_target* target, double scale);

interface SulfurWindowAccess
{
    sulfur_window_context* nativeWindowContext();
    sulfur_window* nativeWindow();
    sulfur_graphics_context* nativeGraphics();
    size_t addFrameRenderer(SulfurFrameRenderer renderer);
    void removeFrameRenderer(size_t handle);
    /// Draws and presents one frame outside the Runtime's render phase, while a development host holds the
    /// game. Returns false during a frame that is already being drawn.
    bool drawHeldFrame();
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
    private bool revealAfterPresent;
    private bool eventLoopAttached;
    private EventBatchSubscription windowSubscription;
    private bool windowSubscribed;
    private EventBatchSubscription inputSubscription;
    private bool inputSubscribed;
    private sulfur_runtime_hook renderHook;
    private bool renderHookAdded;
    private FrameRendererEntry[] frameRenderers;
    private size_t nextFrameRendererHandle = 1;
    private sulfur_graphics_color clearColor = sulfur_graphics_color(0.04f, 0.05f, 0.09f, 1.0f);
    private ulong configListenerHandle;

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

        sulfur_window_configuration config;
        sulfur_window_configuration_default(&config);
        config.title = request.title.toStringz;
        config.app_id = request.applicationId.toStringz;
        config.width = request.width;
        config.height = request.height;
        config.resizable = request.resizable;
        if (request.useConfiguredSize && context.configuration() !is null)
        {
            PropertyValue width, height;
            if (context.configuration().get(settingWindowWidth, width))
                config.width = cast(uint) width.unsignedValue;
            if (context.configuration().get(settingWindowHeight, height))
                config.height = cast(uint) height.unsignedValue;
        }
        applyInitialWindowMode(config);
        version (Windows)
        {
            // Win32 can present to a hidden HWND. Maximization needs ShowWindow first
            // so the swapchain uses the maximized client area on its very first frame.
            revealAfterPresent = !config.maximized;
            config.visible = !revealAfterPresent;
        }
        if (sulfur_window_create(windowContext, &config, &window) != SULFUR_STATUS_SUCCESS)
            return false;
        if (request.iconResource.length != 0 && !applyTitleIcon(request.iconResource) &&
            request.iconResource != builtinBrandingIcon)
        {
            cast(void) applyTitleIcon(builtinBrandingIcon);
        }

        if (context.registerBatchedEvent(&sulfur_window_event_type, 0, &receiveWindowEvent,
            cast(void*) this, &windowSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        windowSubscribed = true;
        if (context.registerBatchedEvent(&sulfur_input_event_type, 50, &routePaneInput,
            cast(void*) this, &inputSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        inputSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_RENDER, 0, &renderFrame,
            cast(void*) this, &renderHook) != SULFUR_STATUS_SUCCESS)
            return false;
        renderHookAdded = true;
        if (context.configuration() !is null)
        {
            configListenerHandle = context.configuration().addChangeListener(&onConfigurationChanged);
            PropertyValue remember;
            rememberWindow = request.useConfiguredSize &&
                context.configuration().get(settingRememberWindow, remember) && remember.booleanValue;
            PropertyValue unknownDisplay;
            unknownDisplay.kind = PropertyValueKind.unsupported;
            context.configuration().setEffectiveValue(settingWindowDisplay, unknownDisplay);
            applyConfiguredWindowSettings();
            syncEffectiveWindowSettings();
        }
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
        if (configListenerHandle != 0 && context !is null && context.configuration() !is null)
        {
            context.configuration().removeChangeListener(configListenerHandle);
            configListenerHandle = 0;
            auto settings = context.configuration();
            if (windowState.length && settings.userPreferenceStore() !is null)
            {
                foreach (id, value; windowState)
                    settings.setUserPreference(id, value, ModuleExecutionEnvironment.headless, false, false);
                string error;
                if (!settings.saveUserPreferences(error))
                {
                    stderr.writeln("Could not save window preferences: ", error);
                }
            }
        }
        if (renderHookAdded)
        {
            cast(void) context.removeRuntimeHook(renderHook);
            renderHookAdded = false;
        }
        if (windowSubscribed)
        {
            cast(void) context.unregisterBatchedEvent(windowSubscription);
            windowSubscribed = false;
        }
        if (inputSubscribed)
        {
            cast(void) context.unregisterBatchedEvent(inputSubscription);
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

    WindowDisplayInfo[] displays()
    {
        if (windowContext is null)
            return null;
        size_t count = sulfur_window_display_count(windowContext);
        WindowDisplayInfo[] result;
        result.reserve(count);
        foreach (i; 0 .. count)
        {
            sulfur_window_display_information raw;
            if (sulfur_window_get_display(windowContext, i, &raw) == SULFUR_STATUS_SUCCESS)
            {
                WindowDisplayInfo info;
                info.id = raw.id;
                info.name = raw.name.ptr.fromStringz.idup;
                info.description = raw.description.ptr.fromStringz.idup;
                info.width = raw.mode_width;
                info.height = raw.mode_height;
                info.refreshMillihz = raw.refresh_millihz;
                info.scale = raw.scale;
                result ~= info;
            }
        }
        return result;
    }

    bool requestSize(uint width, uint height)
    {
        if (window is null || width == 0 || height == 0)
            return false;
        bool ok = sulfur_window_request_size(window, width, height) == SULFUR_STATUS_SUCCESS;
        if (ok)
            syncEffectiveWindowSettings();
        return ok;
    }

    bool setFullscreen(bool fullscreen)
    {
        if (window is null)
            return false;
        bool ok = sulfur_window_set_fullscreen(window, fullscreen) == SULFUR_STATUS_SUCCESS;
        version (Windows)
        {
            // A fullscreen launch may have captured a hidden normal placement
            // before the first frame. Reveal the restored window as well.
            if (ok && !fullscreen && !revealAfterPresent)
                ok = sulfur_window_set_visible(window, true) == SULFUR_STATUS_SUCCESS;
        }
        if (ok)
            syncEffectiveWindowSettings();
        return ok;
    }

    bool setFullscreenDisplay(ulong displayId)
    {
        if (window is null)
            return false;
        bool ok = sulfur_window_set_fullscreen_display(window, displayId) == SULFUR_STATUS_SUCCESS;
        if (ok)
            syncEffectiveWindowSettings();
        return ok;
    }

    bool setMaximized(bool maximized)
    {
        if (window is null)
            return false;
        bool ok = sulfur_window_set_maximized(window, maximized) == SULFUR_STATUS_SUCCESS;
        if (ok)
            syncEffectiveWindowSettings();
        return ok;
    }

    bool setPresentationPreference(WindowPresentationPreference preference)
    {
        if (window is null)
            return false;
        sulfur_graphics_presentation_preference nativePref;
        final switch (preference)
        {
            case WindowPresentationPreference.vsync:
                nativePref = SULFUR_PRESENTATION_VSYNC;
                break;
            case WindowPresentationPreference.lowLatency:
                nativePref = SULFUR_PRESENTATION_LOW_LATENCY;
                break;
            case WindowPresentationPreference.allowTearing:
                nativePref = SULFUR_PRESENTATION_ALLOW_TEARING;
                break;
        }
        bool ok = sulfur_window_set_presentation_preference(window, nativePref) == SULFUR_STATUS_SUCCESS;
        if (ok)
            syncEffectivePresentationSettings();
        return ok;
    }

    bool presentationInfo(out WindowPresentationInfo info)
    {
        if (window is null)
            return false;
        sulfur_graphics_presentation_information raw;
        if (sulfur_window_get_presentation_information(window, &raw) != SULFUR_STATUS_SUCCESS)
            return false;
        info.requested = cast(WindowPresentationPreference) raw.requested;
        info.effective = cast(WindowPresentationMode) raw.effective;
        info.changePending = raw.change_pending;
        return true;
    }

    bool windowInfo(out uint width, out uint height, out bool fullscreen,
        out bool maximized, out double displayScale)
    {
        if (window is null)
            return false;
        sulfur_window_information raw;
        if (sulfur_window_get_information(window, &raw) != SULFUR_STATUS_SUCCESS)
            return false;
        width = raw.width;
        height = raw.height;
        fullscreen = raw.fullscreen;
        maximized = raw.maximized;
        displayScale = raw.display_scale;
        return true;
    }

    private void onConfigurationChanged(const string[] changed)
    {
        if (window is null)
            return;
        bool sizeChanged = changed.canFind(settingWindowWidth) || changed.canFind(settingWindowHeight);
        if (sizeChanged)
        {
            PropertyValue wVal, hVal;
            if (context.configuration().get(settingWindowWidth, wVal) &&
                context.configuration().get(settingWindowHeight, hVal))
            {
                cast(void) requestSize(cast(uint) wVal.unsignedValue, cast(uint) hVal.unsignedValue);
            }
        }
        if (changed.canFind(settingWindowDisplay))
        {
            PropertyValue dispVal;
            if (context.configuration().get(settingWindowDisplay, dispVal))
                cast(void) setFullscreenDisplay(dispVal.unsignedValue);
        }
        if (changed.canFind(settingWindowMode) || changed.canFind(settingWindowFullscreen))
        {
            bool wantFullscreen = configuredFullscreen();
            if (wantFullscreen != lastRequestedFullscreen)
            {
                lastRequestedFullscreen = wantFullscreen;
                cast(void) setFullscreen(wantFullscreen);
            }
        }
        if (changed.canFind(settingWindowMaximized))
        {
            PropertyValue maxVal;
            if (context.configuration().get(settingWindowMaximized, maxVal))
                cast(void) setMaximized(maxVal.booleanValue);
        }
        if (changed.canFind(settingGraphicsPresentationMode) || changed.canFind(settingGraphicsVsync))
        {
            applyConfiguredPresentationPreference();
        }
    }

    private bool lastRequestedFullscreen;

    private string configuredWindowMode()
    {
        if (context is null || context.configuration() is null)
            return "windowed";
        PropertyValue modeVal;
        if (context.configuration().get(settingWindowMode, modeVal) &&
            modeVal.kind == PropertyValueKind.string && modeVal.stringValue.length != 0)
            return modeVal.stringValue;
        return "windowed";
    }

    private string configuredDecorationMode()
    {
        if (context is null || context.configuration() is null)
            return "auto";
        PropertyValue decVal;
        if (context.configuration().get(settingWindowDecoration, decVal) &&
            decVal.kind == PropertyValueKind.string && decVal.stringValue.length != 0)
            return decVal.stringValue;
        return "auto";
    }

    private bool configuredFullscreen()
    {
        string mode = configuredWindowMode();
        if (mode == "borderless" || mode == "fullscreen")
            return true;
        if (context is null || context.configuration() is null)
            return false;
        PropertyValue fsVal;
        return context.configuration().get(settingWindowFullscreen, fsVal) &&
            fsVal.kind == PropertyValueKind.boolean && fsVal.booleanValue;
    }

    private void applyInitialWindowMode(ref sulfur_window_configuration config)
    {
        string mode = configuredWindowMode();
        bool wantFullscreen = configuredFullscreen();
        string decoration = configuredDecorationMode();
        lastRequestedFullscreen = wantFullscreen;
        config.fullscreen = wantFullscreen;
        // Win32 uses WS_POPUP while fullscreen and needs the configured
        // decorations when the player switches back to a normal window.
        version (Windows) {}
        else if (wantFullscreen)
        {
            // Avoid probing libdecor on Linux for a fullscreen launch.
            config.decorated = false;
            config.decoration_mode = SULFUR_WINDOW_DECORATION_NONE;
            return;
        }
        switch (decoration)
        {
            case "native":
                config.decorated = true;
                config.decoration_mode = SULFUR_WINDOW_DECORATION_LIBDECOR;
                break;
            case "sulfur":
                config.decorated = true;
                config.decoration_mode = SULFUR_WINDOW_DECORATION_SULFUR;
                break;
            case "none":
                config.decorated = false;
                config.decoration_mode = SULFUR_WINDOW_DECORATION_NONE;
                break;
            default:
                config.decorated = true;
                config.decoration_mode = SULFUR_WINDOW_DECORATION_AUTO;
                break;
        }
        if (wantFullscreen) return;
        config.maximized = request.maximized;
        if (mode == "windowed" && context !is null && context.configuration() !is null)
        {
            PropertyValue maxVal;
            if (context.configuration().get(settingWindowMaximized, maxVal) && maxVal.booleanValue)
                config.maximized = true;
        }
    }

    private void applyConfiguredWindowSettings()
    {
        if (window is null || context is null || context.configuration() is null)
            return;
        PropertyValue dispVal;
        if (context.configuration().get(settingWindowDisplay, dispVal))
            cast(void) sulfur_window_set_fullscreen_display(window, dispVal.unsignedValue);
        applyConfiguredPresentationPreference();
    }

    private void applyConfiguredPresentationPreference()
    {
        if (window is null || context is null || context.configuration() is null)
            return;
        WindowPresentationPreference pref = WindowPresentationPreference.vsync;
        PropertyValue modeVal, vsyncVal;
        bool hasMode = context.configuration().get(settingGraphicsPresentationMode, modeVal) &&
            modeVal.kind == PropertyValueKind.string;
        bool hasVsync = context.configuration().get(settingGraphicsVsync, vsyncVal) &&
            vsyncVal.kind == PropertyValueKind.boolean;
        if (hasMode && modeVal.stringValue == "allow_tearing")
            pref = WindowPresentationPreference.allowTearing;
        else if (hasMode && modeVal.stringValue == "low_latency")
            pref = WindowPresentationPreference.lowLatency;
        else if (hasVsync && !vsyncVal.booleanValue)
            pref = WindowPresentationPreference.allowTearing;
        cast(void) setPresentationPreference(pref);
    }

    // Keep the last usable client size even when closing maximized or minimized.
    private PropertyValue[string] windowState;
    private bool rememberWindow;

    private void syncEffectiveWindowSettings()
    {
        if (window is null || context is null || context.configuration() is null)
            return;
        sulfur_window_information info;
        if (sulfur_window_get_information(window, &info) == SULFUR_STATUS_SUCCESS)
        {
            PropertyValue w, h, fs, mx, modeVal, decVal;
            w.kind = PropertyValueKind.unsignedInteger;
            w.unsignedValue = info.width;
            h.kind = PropertyValueKind.unsignedInteger;
            h.unsignedValue = info.height;
            fs.kind = PropertyValueKind.boolean;
            fs.booleanValue = info.fullscreen;
            mx.kind = PropertyValueKind.boolean;
            mx.booleanValue = info.maximized;
            modeVal.kind = PropertyValueKind.string;
            if (info.fullscreen)
            {
                string requestedMode = configuredWindowMode();
                modeVal.stringValue = requestedMode == "fullscreen" ? "fullscreen" : "borderless";
            }
            else
            {
                modeVal.stringValue = "windowed";
            }
            decVal.kind = PropertyValueKind.string;
            final switch (info.decoration_provider)
            {
                case SULFUR_WINDOW_DECORATION_PROVIDER_NONE:
                    decVal.stringValue = "none";
                    break;
                case SULFUR_WINDOW_DECORATION_PROVIDER_COMPOSITOR:
                case SULFUR_WINDOW_DECORATION_PROVIDER_LIBDECOR:
                    decVal.stringValue = "native";
                    break;
                case SULFUR_WINDOW_DECORATION_PROVIDER_SULFUR:
                    decVal.stringValue = "sulfur";
                    break;
                case SULFUR_WINDOW_DECORATION_PROVIDER_UNKNOWN:
                    decVal.stringValue = configuredDecorationMode();
                    break;
            }
            if (rememberWindow && info.width >= 64 && info.height >= 64)
            {
                // Do not turn a fullscreen checkbox into a forced borderless mode.
                // A forced mode takes precedence over the checkbox on the next launch.
                if (!info.fullscreen && configuredWindowMode() != "windowed")
                    windowState[settingWindowMode] = modeVal;
                windowState[settingWindowFullscreen] = fs;
                if (!info.fullscreen)
                {
                    windowState[settingWindowMaximized] = mx;
                    if (!info.maximized)
                    {
                        windowState[settingWindowWidth] = w;
                        windowState[settingWindowHeight] = h;
                    }
                }
            }
            context.configuration().setEffectiveValue(settingWindowWidth, w);
            context.configuration().setEffectiveValue(settingWindowHeight, h);
            context.configuration().setEffectiveValue(settingWindowFullscreen, fs);
            context.configuration().setEffectiveValue(settingWindowMode, modeVal);
            context.configuration().setEffectiveValue(settingWindowDecoration, decVal);
            context.configuration().setEffectiveValue(settingWindowMaximized, mx);
        }
        syncEffectivePresentationSettings();
    }

    private void syncEffectivePresentationSettings()
    {
        if (window is null || context is null || context.configuration() is null)
            return;
        WindowPresentationInfo pInfo;
        if (!presentationInfo(pInfo))
            return;
        string modeName = "unconfigured";
        bool effectiveVsync = true;
        final switch (pInfo.effective)
        {
            case WindowPresentationMode.unconfigured:
                modeName = "unconfigured";
                break;
            case WindowPresentationMode.queued:
                modeName = "queued";
                effectiveVsync = true;
                break;
            case WindowPresentationMode.latest:
                modeName = "latest";
                effectiveVsync = true;
                break;
            case WindowPresentationMode.immediate:
                modeName = "immediate";
                effectiveVsync = false;
                break;
        }
        PropertyValue effMode, effVsync;
        effMode.kind = PropertyValueKind.string;
        effMode.stringValue = modeName;
        effVsync.kind = PropertyValueKind.boolean;
        effVsync.booleanValue = effectiveVsync;
        context.configuration().setEffectiveValue(settingGraphicsPresentationMode, effMode);
        context.configuration().setEffectiveValue(settingGraphicsVsync, effVsync);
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
        cast(void) context.requestRender();
        return handle;
    }

    void removeFrameRenderer(size_t handle)
    {
        foreach (index, entry; frameRenderers)
        {
            if (entry.handle == handle)
            {
                frameRenderers = frameRenderers[0 .. index] ~ frameRenderers[index + 1 .. $];
                cast(void) context.requestRender();
                return;
            }
        }
    }

    /// Loads the requested icon through the context's resource cache, decodes it with Sulfur and
    /// sets it as the application icon the compositor shows and as the icon of a title bar Sulfur
    /// draws. A compositor that supports neither leaves the window without one (UNSUPPORTED from
    /// Sulfur). Failed resource loads let the caller retry with the built-in icon.
    private bool applyTitleIcon(string resource)
    {
        ResourceCache cache = context.resourceCache();
        ResourceHandle bytes;
        sulfur_status status = cache is null ? SULFUR_STATUS_INVALID_ARGUMENT
            : cache.acquireBytes(resource, bytes);
        scope (exit) bytes.release();
        if (status != SULFUR_STATUS_SUCCESS)
            return warnIconFailure(resource, "resolve", status);

        const(ubyte)[] encoded = bytes.bytes();
        sulfur_image* image;
        status = sulfur_image_decode_memory(encoded.ptr, encoded.length, 0, 0, &image);
        if (status != SULFUR_STATUS_SUCCESS)
            return warnIconFailure(resource, "decode", status);
        scope (exit) sulfur_image_destroy(image);

        sulfur_status application = sulfur_window_set_application_icon(window, image);
        status = sulfur_window_set_title_icon(window, image);
        if (application == SULFUR_STATUS_UNSUPPORTED && status == SULFUR_STATUS_UNSUPPORTED &&
            request.developmentDiagnostics)
            stderr.writeln(sulfurWindowModuleIdentifier, ": info: the compositor shows no application icon ",
                "and draws this window's title bar, so the icon '", resource, "' is not shown.");
        foreach (result; [application, status])
            if (result != SULFUR_STATUS_SUCCESS && result != SULFUR_STATUS_UNSUPPORTED)
                return warnIconFailure(resource, "set", result);
        return true;
    }

    private bool warnIconFailure(string resource, string action, sulfur_status status)
    {
        stderr.writeln(sulfurWindowModuleIdentifier, ": unable to ", action, " window icon resource '",
            resource, "': ", sulfur_status_string(status).to!string, ".");
        return false;
    }

    private bool drawingFrame;

    bool drawHeldFrame()
    {
        if (drawingFrame)
            return false;
        cast(void) drawFrame();
        return true;
    }

    private sulfur_status drawFrame()
    {
        if (window is null || sulfur_window_should_close(window))
            return SULFUR_STATUS_SUCCESS;
        drawingFrame = true;
        scope (exit) drawingFrame = false;
        auto profiled = ProfileScope(context.development.profiler, ProfileSection.render);

        sulfur_graphics_target* target;
        sulfur_status status = sulfur_window_frame_begin(window, &target);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (status != SULFUR_STATUS_DEVICE_LOST)
                cast(void) context.requestRender();
            return status == SULFUR_STATUS_DEVICE_LOST ? status : SULFUR_STATUS_SUCCESS;
        }

        sulfur_window_information info;
        double scale = sulfur_window_get_information(window, &info) == SULFUR_STATUS_SUCCESS
            ? info.display_scale : 1.0;
        cast(void) sulfur_graphics_clear(target, clearColor);
        foreach (entry; frameRenderers)
            entry.renderer(target, scale);
        bool presented;
        status = sulfur_window_frame_present(window, &presented);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        syncEffectivePresentationSettings();
        if (!presented)
            return context.requestRender();
        if (!revealAfterPresent)
            return SULFUR_STATUS_SUCCESS;
        revealAfterPresent = false;
        return sulfur_window_set_visible(window, true);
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
            else if (event.window == self.window && event.kind == SULFUR_WINDOW_CONFIGURED)
            {
                self.syncEffectiveWindowSettings();
                cast(void) self.context.requestRender();
            }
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
