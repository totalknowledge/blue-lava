// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.graphics.sulfur_window_test;

import bluelava.core.context;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.modules.window.api : WindowRequest, windowCapability;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleDescriptor,
    sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;

private struct PaneInputProbe
{
    bool pressed, focused, cancelled, locallyPositioned;
}

private extern(C) sulfur_status receivePaneInput(sulfur_pane* pane, const(sulfur_input_event)* event,
    sulfur_layout_rect viewport, sulfur_pane_input_result* result, void* user)
{
    auto probe = cast(PaneInputProbe*) user;
    switch (event.kind)
    {
        case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
            probe.pressed = true;
            probe.locallyPositioned = event.x == 10 && event.y == 10 && viewport.width == 120 && viewport.height == 80;
            result.consumed = result.capture = true;
            break;
        case sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED:
            probe.focused |= event.focused;
            probe.cancelled |= !event.focused;
            break;
        default:
            break;
    }
    return SULFUR_STATUS_SUCCESS;
}

// With the window module, graphics borrows the window context's graphics context, renders its
// panes inside the window's frames in pane space, and keeps the window active until it shuts down.
unittest
{
    import bluelava.core.configuration : settingWindowWidth, settingWindowHeight;
    import bluelava.core.manifest;
    import bluelava.core.types : PropertyValue, PropertyValueKind;

    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    scope (exit) context.destroy();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
    WindowRequest request;
    request.title = "Blue Lava graphics test";
    request.useConfiguredSize = true;
    assert(context.modules().registerDescriptor(sulfurGraphicsModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().registerDescriptor(sulfurWindowModuleDescriptor(context, request)) ==
        ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);

    GameManifest manifest;
    manifest.identifier = "bluelava.test.window";
    manifest.title = request.title;
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.client];
    assert(context.applyManifest(manifest) == ManifestStatus.success);
    ConfigurationLayer layer;
    layer.sourceIdentifier = "test.window";
    layer.entries = [
        ConfigurationEntry(settingWindowWidth, PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 640)),
        ConfigurationEntry(settingWindowHeight, PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 480)),
    ];
    assert(context.configuration().applyLayer(layer, ModuleExecutionEnvironment.client) == ManifestStatus.success);

    assert(context.modules().activateCapabilities([graphicsCapability]) ==
        ModuleActivationStatus.success);
    assert(context.modules().activeModuleIdentifiers() ==
        [sulfurWindowModuleIdentifier, sulfurGraphicsModuleIdentifier]);
    GraphicsCapability graphics =
        cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
    SulfurWindowAccess window =
        cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
    assert(graphics.windowed());
    sulfur_window_information windowInfo;
    assert(sulfur_window_get_information(window.nativeWindow(), &windowInfo) == SULFUR_STATUS_SUCCESS);
    version (Windows)
    {
        assert(windowInfo.logical_width == 640 && windowInfo.logical_height == 480);
        assert(!windowInfo.visible);
    }
    sulfur_graphics_context* windowGraphics;
    assert(sulfur_window_context_get_graphics(window.nativeWindowContext(), &windowGraphics) ==
        SULFUR_STATUS_SUCCESS);
    assert((cast(SulfurGraphicsAccess) graphics).nativeGraphics() is windowGraphics);

    GraphicsExtent paneExtent;
    ulong draws;
    PaneDescription description;
    description.bounds = PaneBounds(20, 10, 120, 80);
    description.stackingOrder = -1;
    GraphicsHandle pane = graphics.createPane(description, (GraphicsFrame frame) {
        ++draws;
        paneExtent = frame.extent();
        assert(sulfur_graphics_fill_rect((cast(SulfurGraphicsFrame) frame).nativeTarget(), 0.0f, 0.0f,
            frame.extent().width, frame.extent().height,
            sulfur_graphics_color(0.2f, 0.6f, 0.3f, 1.0f)) == SULFUR_STATUS_SUCCESS);
    });
    assert(pane.isValid());
    assert((cast(SulfurGraphicsAccess) graphics).nativePane(pane) !is null);
    assert(graphics.setPaneStackingOrder(pane, -2));
    // The pane that wants every frame shares the window with one that is drawn on demand.
    ulong liveDraws;
    description.redrawEveryFrame = true;
    GraphicsHandle live = graphics.createPane(description, (GraphicsFrame frame) { ++liveDraws; });

    void run(uint ticks)
    {
        foreach (_; 0 .. ticks)
            assert(context.tick() == SULFUR_STATUS_SUCCESS);
    }
    foreach (_; 0 .. 120)
    {
        run(1);
        if (draws != 0 && liveDraws >= 3)
            break;
    }
    assert(draws != 0 && liveDraws >= 3);
    assert(paneExtent == GraphicsExtent(120, 80));
    run(5);
    ulong settled = draws, settledLive = liveDraws;
    run(5);
    assert(draws == settled);
    assert(liveDraws > settledLive);
    assert(graphics.invalidate(pane));
    run(3);
    assert(draws == settled + 1);
    assert(graphics.setPaneBounds(pane, PaneBounds(20, 10, 130, 90)));
    run(3);
    assert(paneExtent == GraphicsExtent(130, 90));
    assert(graphics.setPaneBounds(pane, PaneBounds(20, 10, 120, 80)));
    assert(graphics.destroy(live));

    PaneInputProbe input;
    auto nativePane = (cast(SulfurGraphicsAccess) graphics).nativePane(pane);
    assert(sulfur_pane_set_input_handler(nativePane, &receivePaneInput, &input) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_window_get_information(window.nativeWindow(), &windowInfo) == SULFUR_STATUS_SUCCESS);
    assert(windowInfo.visible);
    sulfur_input_event event;
    event.window_id = windowInfo.id;
    event.device_id = 1;
    event.x = 30;
    event.y = 20;
    event.kind = sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED;
    assert(sulfur_event_emit(context.eventContext(), &sulfur_input_event_type, &event) == SULFUR_STATUS_SUCCESS);
    event.kind = sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED;
    event.control_index = 1;
    assert(sulfur_event_emit(context.eventContext(), &sulfur_input_event_type, &event) == SULFUR_STATUS_SUCCESS);
    assert(input.pressed && input.focused && input.locallyPositioned);
    event.kind = sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED;
    event.focused = false;
    assert(sulfur_event_emit(context.eventContext(), &sulfur_input_event_type, &event) == SULFUR_STATUS_SUCCESS);
    assert(input.cancelled);

    version (Windows)
    {
        layer.entries[0].value.unsignedValue = 720;
        assert(context.configuration().applyLayer(layer, ModuleExecutionEnvironment.client) == ManifestStatus.success);
        assert(sulfur_window_get_information(window.nativeWindow(), &windowInfo) == SULFUR_STATUS_SUCCESS);
        assert(windowInfo.logical_width == 720 && windowInfo.logical_height == 480);
    }

    assert(context.modules().deactivateModule(sulfurWindowModuleIdentifier) ==
        ModuleActivationStatus.dependentsActive);
    assert(context.modules().deactivateModule(sulfurGraphicsModuleIdentifier) ==
        ModuleActivationStatus.success);
    ulong drawsAtShutdown = draws;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == drawsAtShutdown);
}

// A game that turns on `window.rememberState` saves the window it was closed with. A window that started in
// fullscreen comes back visible, and with its title bar, when the player leaves fullscreen.
unittest
{
    import bluelava.core.configuration;
    import bluelava.core.manifest;
    import bluelava.core.types : PropertyValue, PropertyValueKind;

    static final class Store : UserPreferenceStore
    {
        PropertyValue[string] saved;

        bool loadUserPreferences(out ConfigurationLayer layer, out string error)
        {
            return false;
        }

        bool saveUserPreferences(const ConfigurationLayer layer, out string error)
        {
            saved = null;
            foreach (entry; layer.entries)
                saved[entry.identifier] = entry.value;
            return true;
        }
    }

    static PropertyValue flag(bool value)
    {
        return PropertyValue(PropertyValueKind.boolean, value);
    }

    foreach (remember; [true, false])
    {
        EngineConfig config;
        config.mode = EngineExecutionMode.manual;
        EngineContext context = EngineContext.create(config);
        assert(context !is null);
        scope (exit) context.destroy();
        context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
        WindowRequest request;
        request.title = "Blue Lava window state test";
        request.useConfiguredSize = true;
        assert(context.modules().registerDescriptor(sulfurWindowModuleDescriptor(context, request)) ==
            ModuleRegistrationStatus.success);
        assert(context.initialize() == SULFUR_STATUS_SUCCESS);
        GameManifest manifest;
        manifest.identifier = "bluelava.test.windowstate";
        manifest.title = request.title;
        manifest.gameVersion = ModuleVersion(1, 0, 0);
        manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        manifest.supportedEnvironments = [ModuleExecutionEnvironment.client];
        assert(context.applyManifest(manifest) == ManifestStatus.success);
        auto store = new Store;
        context.configuration().setUserPreferenceStore(store);
        ConfigurationLayer layer;
        layer.sourceIdentifier = "test.windowstate";
        layer.entries = [
            ConfigurationEntry(settingRememberWindow, flag(remember)),
            ConfigurationEntry(settingWindowFullscreen, flag(true)),
            ConfigurationEntry(settingWindowWidth, PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 640)),
            ConfigurationEntry(settingWindowHeight, PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 480)),
        ];
        assert(context.configuration().applyLayer(layer, ModuleExecutionEnvironment.client) ==
            ManifestStatus.success);
        assert(context.modules().activateCapabilities([windowCapability]) == ModuleActivationStatus.success);
        SulfurWindowAccess window =
            cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);

        sulfur_window_information info;
        void waitFor(bool fullscreen)
        {
            foreach (_; 0 .. 120)
            {
                assert(context.tick() == SULFUR_STATUS_SUCCESS);
                assert(sulfur_window_get_information(window.nativeWindow(), &info) == SULFUR_STATUS_SUCCESS);
                if (info.visible && info.fullscreen == fullscreen)
                    break;
            }
            assert(info.visible && info.fullscreen == fullscreen);
        }
        waitFor(true);
        assert(context.configuration().setUserPreference(settingWindowFullscreen, flag(false),
            ModuleExecutionEnvironment.client, false, false).ok());
        waitFor(false);
        version (Windows)
        {
            assert(info.decoration_provider != SULFUR_WINDOW_DECORATION_PROVIDER_NONE);
            assert(info.logical_width == 640 && info.logical_height == 480);
        }

        const uint width = info.width, height = info.height;
        assert(context.modules().deactivateModule(sulfurWindowModuleIdentifier) == ModuleActivationStatus.success);
        if (remember)
        {
            assert(!store.saved[settingWindowFullscreen].booleanValue);
            assert(!store.saved[settingWindowMaximized].booleanValue);
            assert(store.saved[settingWindowWidth].unsignedValue == width);
            assert(store.saved[settingWindowHeight].unsignedValue == height);
        }
        else
            assert(store.saved.length == 0);
    }
}
