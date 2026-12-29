// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.input_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope;
import bluelava.core.modules;
import bluelava.core.resource;
import bluelava.core.scripting;
import bluelava.core.scripting_runtime : ScriptRuntime;
import bluelava.core.system : SystemDescriptor, SystemExecutionContext, SystemPhase, SystemStatus;
import bluelava.core.trust : ContentOrigin, NativeModuleSource;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.input.api;
import bluelava.modules.input.engine : InputActionEngine, inputAllowRebindingSetting;
import bluelava.modules.input.events;
import bluelava.modules.input.script;
import bluelava.modules.input.sulfur_provider;
import bluelava.sulfur.native;
import std.math : abs;

private final class RecordingListener : InputListener
{
    InputActionState[] actions;
    InputDeviceEvent[] devices;

    void onInputAction(const InputActionState state) { actions ~= state; }
    void onInputDevice(const InputDeviceEvent event) { devices ~= event; }
}

private final class InMemoryInputProvider : ResourceProvider, InputDefinitionProvider
{
    InputDefinitionDocument[string] docs;

    bool exists(ResourceId id) { return (id.value in docs) !is null; }
    ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
    OwnedResource retrieve(ResourceId id) { return OwnedResource(id); }
    void release(ResourceId id) {}
    void destroy() { docs.clear(); }

    bool inputDefinitionExists(string id) { return (id in docs) !is null; }
    bool loadInputDefinition(string id, out InputDefinitionDocument def, out string error)
    {
        if (auto found = id in docs)
        {
            def = *found;
            return true;
        }
        error = "not found";
        return false;
    }
    bool listInputDefinitions(out string[] ids, out string error)
    {
        ids = docs.keys.dup;
        return true;
    }
}

private final class InMemoryPrefStore : InputUserPreferenceStore
{
    InputUserPreferences[string] saved;

    bool loadInputUserPreferences(string gameId, out InputUserPreferences prefs, out string error)
    {
        if (auto found = gameId in saved)
        {
            prefs = *found;
            return true;
        }
        prefs.gameIdentifier = gameId;
        return true;
    }

    bool saveInputUserPreferences(const InputUserPreferences prefs, out string error)
    {
        InputUserPreferences copy;
        copy.gameIdentifier = prefs.gameIdentifier;
        foreach (ref ov; prefs.overrides)
        {
            InputBindingOverride o;
            o.bindingIdentifier = ov.bindingIdentifier;
            o.action = ov.action;
            o.context = ov.context;
            o.removed = ov.removed;
            o.binding.identifier = ov.binding.identifier;
            o.binding.action = ov.binding.action;
            o.binding.context = ov.binding.context;
            o.binding.kind = ov.binding.kind;
            o.binding.primary = ov.binding.primary;
            o.binding.requiredModifiers = ov.binding.requiredModifiers;
            o.binding.chordControls = ov.binding.chordControls.dup;
            copy.overrides ~= o;
        }
        saved[prefs.gameIdentifier] = copy;
        return true;
    }
}

private extern(C) ulong inputTestClock(void* user)
{
    return *cast(ulong*) user;
}

private InputCapability activateHeadlessInput(out EngineContext context, ulong* time = null)
{
    EngineConfig cfg;
    cfg.mode = EngineExecutionMode.manual;
    if (time !is null)
    {
        cfg.clock = &inputTestClock;
        cfg.clockUser = time;
    }
    context = EngineContext.create(cfg);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    assert(context.modules().registerDescriptor(sulfurInputModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().activateCapabilities([inputCapability]) == ModuleActivationStatus.success);
    auto cap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);
    assert(cap !is null);
    return cap;
}

// 1. Device discovery across classifications, virtual devices, control state, focus, contacts, and events
unittest
{
    EngineContext context;
    InputCapability input = activateHeadlessInput(context);
    scope (exit) context.destroy();

    auto listener = new RecordingListener();
    input.addListener(listener);

    InputDeviceInfo kbInfo;
    kbInfo.classification = InputDeviceClassification.keyboard;
    kbInfo.name = "Test Keyboard";
    kbInfo.persistentId = "kb-main-01";
    kbInfo.virtualDevice = true;
    InputControlInfo[] kbControls = [
        InputControlInfo(0, InputControlKind.key, 0, 57, 57, "key.space", 0, 1),
        InputControlInfo(1, InputControlKind.key, 0, 17, 17, "key.w", 0, 1),
        InputControlInfo(2, InputControlKind.key, 0, 31, 31, "key.s", 0, 1),
        InputControlInfo(3, InputControlKind.key, 0, 30, 30, "key.a", 0, 1),
        InputControlInfo(4, InputControlKind.key, 0, 32, 32, "key.d", 0, 1),
        InputControlInfo(5, InputControlKind.key, 0, 1, 1, "key.escape", 0, 1),
    ];
    InputDeviceHandle kb;
    assert(input.registerVirtualDevice(kbInfo, kbControls, kb) == InputStatus.success);
    assert(kb.isValid());

    InputDeviceInfo padInfo;
    padInfo.classification = InputDeviceClassification.controller;
    padInfo.name = "Test Gamepad";
    padInfo.persistentId = "pad-p1";
    padInfo.virtualDevice = true;
    padInfo.feedbackCapabilities = InputFeedbackCapability.rumble;
    InputControlInfo[] padControls = [
        InputControlInfo(0, InputControlKind.button, 0, 304, 304, "controller.south", 0, 1),
        InputControlInfo(1, InputControlKind.absoluteAxis, 0, 0, 0, "controller.left_x", -1, 1),
        InputControlInfo(2, InputControlKind.trigger, 0, 5, 5, "controller.right_trigger", 0, 1),
        InputControlInfo(3, InputControlKind.hat, 0, 0, 0, "hat.0", 0, 8),
    ];
    InputDeviceHandle pad;
    assert(input.registerVirtualDevice(padInfo, padControls, pad) == InputStatus.success);

    InputDeviceInfo tabletInfo;
    tabletInfo.classification = InputDeviceClassification.tablet;
    tabletInfo.name = "Stylus";
    tabletInfo.persistentId = "tablet-01";
    tabletInfo.virtualDevice = true;
    InputDeviceHandle tablet;
    assert(input.registerVirtualDevice(tabletInfo,
        [InputControlInfo(0, InputControlKind.pressure, 0, 0, 0, "tablet.pressure", 0, 1)],
        tablet) == InputStatus.success);

    InputDeviceInfo a11yInfo;
    a11yInfo.classification = InputDeviceClassification.accessibility;
    a11yInfo.name = "Switch Board";
    a11yInfo.virtualDevice = true;
    InputDeviceHandle a11y;
    assert(input.registerVirtualDevice(a11yInfo,
        [InputControlInfo(0, InputControlKind.switchControl, 0, 1, 1, "switch.1", 0, 1)],
        a11y) == InputStatus.success);

    assert(input.devices().length == 4);
    InputDeviceInfo queried;
    assert(input.deviceInfo(pad, queried));
    assert(queried.classification == InputDeviceClassification.controller);
    assert(queried.persistentId == "pad-p1");
    assert(queried.feedbackCapabilities == InputFeedbackCapability.rumble);
    assert(input.deviceControls(pad).length == 4);
    assert(input.deviceControls(pad)[0].logicalName == "controller.south");

    assert(input.injectFocusEvent(kb, true, 10) == InputStatus.success);
    assert(input.injectControlEvent(kb, 0, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 20) ==
        InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);

    bool focused;
    assert(input.deviceFocus(kb, focused) && focused);
    double val;
    assert(input.controlState(kb, 0, val) && val == 1.0);
    assert(listener.devices.length >= 4);

    assert(input.unregisterVirtualDevice(a11y) == InputStatus.success);
    assert(input.devices().length == 3);
}

// 2. Multi-binding determinism (keyboard + controller), composite 2D WASD, dead zones, scaling,
//    chords, contexts with priority/consumption/blocking, and safe deactivation reconciliation
unittest
{
    EngineContext context;
    InputCapability input = activateHeadlessInput(context);
    scope (exit) context.destroy();

    InputDefinitionDocument doc;
    doc.identifier = "core-input";
    doc.contexts = [
        InputContextDefinition("gameplay", "Gameplay", "", 10, true, false, true, false),
        InputContextDefinition("menu", "Menu", "", 50, true, true, false, false),
        InputContextDefinition("system", "System", "", 100, false, false, true, true),
    ];
    doc.actions = [
        InputActionDefinition("jump", "Jump", "", InputActionValueKind.digital, "gameplay"),
        InputActionDefinition("move", "Move", "", InputActionValueKind.vector2, "gameplay"),
        InputActionDefinition("throttle", "Throttle", "", InputActionValueKind.scalar, "gameplay"),
        InputActionDefinition("menu_confirm", "Confirm", "", InputActionValueKind.digital, "menu"),
        InputActionDefinition("screenshot", "Screenshot", "", InputActionValueKind.digital, "system", true, true),
        InputActionDefinition("dash_chord", "Dash", "", InputActionValueKind.digital, "gameplay"),
    ];

    InputBindingDefinition jumpKb;
    jumpKb.identifier = "jump.kb";
    jumpKb.action = "jump";
    jumpKb.context = "gameplay";
    jumpKb.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");

    InputBindingDefinition jumpPad;
    jumpPad.identifier = "jump.pad";
    jumpPad.action = "jump";
    jumpPad.context = "gameplay";
    jumpPad.primary = InputControlMatch(InputDeviceClassification.controller, "", InputControlKind.button, "controller.south");

    InputBindingDefinition moveWasd;
    moveWasd.identifier = "move.wasd";
    moveWasd.action = "move";
    moveWasd.context = "gameplay";
    moveWasd.kind = InputBindingKind.composite2D;
    moveWasd.up = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.w");
    moveWasd.down = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.s");
    moveWasd.left = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.a");
    moveWasd.right = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.d");

    InputBindingDefinition throttleTrigger;
    throttleTrigger.identifier = "throttle.rt";
    throttleTrigger.action = "throttle";
    throttleTrigger.context = "gameplay";
    throttleTrigger.primary = InputControlMatch(InputDeviceClassification.controller, "", InputControlKind.trigger, "controller.right_trigger");
    throttleTrigger.deadZone = 0.2;
    throttleTrigger.scale = 2.0;

    InputBindingDefinition menuConfirm;
    menuConfirm.identifier = "menu.confirm";
    menuConfirm.action = "menu_confirm";
    menuConfirm.context = "menu";
    menuConfirm.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");

    InputBindingDefinition screenshotBind;
    screenshotBind.identifier = "sys.shot";
    screenshotBind.action = "screenshot";
    screenshotBind.context = "system";
    screenshotBind.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.f12");

    InputBindingDefinition chordBind;
    chordBind.identifier = "dash.chord";
    chordBind.action = "dash_chord";
    chordBind.context = "gameplay";
    chordBind.kind = InputBindingKind.chord;
    chordBind.chordControls = [
        InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.w"),
        InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space"),
    ];

    doc.bindings = [jumpKb, jumpPad, moveWasd, throttleTrigger, menuConfirm, screenshotBind, chordBind];
    InputFailure failure;
    assert(input.loadDefinition(doc, failure) == InputStatus.success, failure.describe());

    // Register virtual keyboard & controller
    InputDeviceHandle kb, pad;
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.keyboard, InputConnectionKind.virtualDevice, "KB"),
        [
            InputControlInfo(0, InputControlKind.key, 0, 57, 57, "key.space", 0, 1),
            InputControlInfo(1, InputControlKind.key, 0, 17, 17, "key.w", 0, 1),
            InputControlInfo(2, InputControlKind.key, 0, 32, 32, "key.d", 0, 1),
            InputControlInfo(3, InputControlKind.key, 0, 88, 88, "key.f12", 0, 1),
        ], kb) == InputStatus.success);
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.controller, InputConnectionKind.virtualDevice, "Pad"),
        [
            InputControlInfo(0, InputControlKind.button, 0, 304, 304, "controller.south", 0, 1),
            InputControlInfo(1, InputControlKind.trigger, 0, 5, 5, "controller.right_trigger", 0, 1),
        ], pad) == InputStatus.success);

    // Multi-binding determinism: press Space AND controller.south, then release Space -> jump stays active!
    assert(input.injectControlEvent(kb, 0, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 100) == InputStatus.success);
    assert(input.injectControlEvent(pad, 0, InputControlEventKind.buttonPressed, 1.0, 0, 0, 0, 0, 110) == InputStatus.success);
    assert(input.injectControlEvent(kb, 0, InputControlEventKind.keyReleased, 0.0, 0, 0, 0, 0, 120) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    InputActionState st;
    assert(input.actionState("jump", st));
    assert(st.active, "releasing one binding must not deactivate action held by another");
    // Now release controller.south -> jump releases cleanly
    assert(input.injectControlEvent(pad, 0, InputControlEventKind.buttonReleased, 0.0, 0, 0, 0, 0, 130) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("jump", st) && !st.active && st.released);

    // Composite 2D WASD diagonal normalization (W + D => ~(0.7071, 0.7071))
    assert(input.injectControlEvent(kb, 1, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 200) == InputStatus.success);
    assert(input.injectControlEvent(kb, 2, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 210) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("move", st));
    assert(st.active && abs(st.current.x - 0.70710678) < 0.01 && abs(st.current.y - 0.70710678) < 0.01);

    // Dead zone + scale on analog trigger
    assert(input.injectControlEvent(pad, 1, InputControlEventKind.absoluteChanged, 0.1, 0, 0, 0, 0, 220) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("throttle", st) && !st.active && st.current.scalar == 0.0);
    assert(input.injectControlEvent(pad, 1, InputControlEventKind.absoluteChanged, 0.6, 0, 0, 0, 0, 230) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("throttle", st) && st.active && abs(st.current.scalar - 1.0) < 0.01);

    // Deactivating context cancels held actions immediately (never stuck held!)
    assert(input.deactivateContext("gameplay") == InputStatus.success);
    assert(input.actionState("move", st) && !st.active && st.cancelled);
    assert(input.activateContext("gameplay") == InputStatus.success);

    // Priority & lower-context blocking: activate "menu" (priority 50, blocksLowerContexts=true)
    assert(input.activateContext("menu") == InputStatus.success);
    assert(input.injectControlEvent(kb, 0, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 300) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("menu_confirm", st) && st.active);
    assert(input.actionState("jump", st) && !st.active);

    // Global action still activates even during text entry & modal blocking
    input.setTextEntryActive(true);
    input.setModalBlockingActive(true);
    assert(input.injectControlEvent(kb, 3, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 310) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("screenshot", st) && st.active);
}

// 3. Domain stepping transition preservation (fixed, variable, manual) + rebinding, conflicts, preferences
unittest
{
    EngineContext context;
    ulong time = 1_000_000;
    InputCapability input = activateHeadlessInput(context, &time);
    scope (exit) context.destroy();

    InputFailure failure;
    assert(input.registerContext(InputContextDefinition("play", "Play", "", 0, true, false, true, false), failure) == InputStatus.success);
    assert(input.registerAction(InputActionDefinition("fire", "Fire", "", InputActionValueKind.digital, "play"), failure) == InputStatus.success);
    InputBindingDefinition b;
    b.identifier = "fire.kb";
    b.action = "fire";
    b.context = "play";
    b.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");
    assert(input.registerBinding(b, failure) == InputStatus.success);

    // Register a fixed-step domain (fixedDelta = 20ms) and a manual-step domain
    Domain fixedDom, manualDom;
    DomainConfig fCfg;
    fCfg.identifier = "sim.fixed";
    fCfg.name = "Fixed";
    fCfg.description = "Fixed step";
    fCfg.stepMode = DomainStepMode.fixed;
    fCfg.fixedDeltaNanoseconds = 20_000_000;
    assert(context.domains().create(fCfg, fixedDom) == DomainStatus.success);

    DomainConfig mCfg;
    mCfg.identifier = "sim.manual";
    mCfg.name = "Manual";
    mCfg.description = "Manual step";
    mCfg.stepMode = DomainStepMode.manual;
    assert(context.domains().create(mCfg, manualDom) == DomainStatus.success);

    size_t fixedPressedObservations = 0;
    size_t fixedHeldObservations = 0;
    SystemDescriptor sysDesc;
    sysDesc.identifier = "input.reader";
    sysDesc.displayName = "Input Reader";
    sysDesc.phase = SystemPhase.fixedUpdate;
    assert(fixedDom.systems().register(sysDesc, (ref SystemExecutionContext execCtx) {
        InputActionState st;
        assert(input.domainActionState(execCtx.domain.id(), "fire", st));
        if (st.pressed) ++fixedPressedObservations;
        if (st.held) ++fixedHeldObservations;
        return true;
    }) == SystemStatus.success);

    assert(fixedDom.start() == DomainStatus.success);
    assert(manualDom.start() == DomainStatus.success);

    InputDeviceHandle kb;
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.keyboard, InputConnectionKind.virtualDevice, "KB"),
        [InputControlInfo(0, InputControlKind.key, 0, 57, 57, "key.space", 0, 1)], kb) == InputStatus.success);
    assert(input.injectControlEvent(kb, 0, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 100) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);

    // Advance fixed domain by 5ms (0 fixed steps): pressed MUST stay preserved!
    assert(fixedDom.advanceRealTime(5_000_000) == 0);
    assert(fixedPressedObservations == 0);
    // Advance by 40ms (2 fixed steps): step 1 observes pressed=true, step 2 observes pressed=false, held=true!
    assert(fixedDom.advanceRealTime(40_000_000) == 2);
    assert(fixedPressedObservations == 1);
    assert(fixedHeldObservations >= 1);

    // Manual domain still has its own independent latched pressed transition until advanceManual runs!
    InputActionState manState;
    assert(input.domainActionState(manualDom.id(), "fire", manState) && manState.pressed);
    assert(manualDom.advanceManual(16_000_000) == 16_000_000);
    assert(input.domainActionState(manualDom.id(), "fire", manState) && !manState.pressed && manState.held);

    // Rebinding, conflict detection, preference persistence, and restore defaults
    InputBindingDefinition b2 = b;
    b2.identifier = "alt.kb";
    assert(input.registerBinding(b2, failure) == InputStatus.success);
    assert(input.detectBindingConflicts("play").length == 1);

    auto store = new InMemoryPrefStore();
    input.setUserPreferenceStore(store, "test-game");
    InputBindingOverride ov;
    ov.bindingIdentifier = "fire.kb";
    ov.action = "fire";
    ov.context = "play";
    ov.binding = b;
    ov.binding.primary.control = "key.enter";
    assert(input.setBindingOverride(ov, failure) == InputStatus.success);
    assert(input.detectBindingConflicts("play").length == 0);
    assert("test-game" in store.saved && store.saved["test-game"].overrides.length == 1);

    assert(input.restoreDefaultBindings("fire") == InputStatus.success);
    assert(input.detectBindingConflicts("play").length == 1);

    assert(store.saved["test-game"].overrides.length == 0);
    InputCaptureRequest capture;
    capture.bindingIdentifier = b.identifier;
    capture.applyImmediately = true;
    assert(input.beginBindingCapture(capture, failure) == InputStatus.success);
    assert(input.triggerAction("fire", InputActionValue.makeDigital(true)) == InputStatus.unavailable);
    assert(input.injectControlEvent(kb, 0, InputControlEventKind.keyPressed, 1.0, 0, 0,
        InputModifier.shift, 0, 500) == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    auto captured = input.bindingCaptureState();
    assert(captured.state == InputCaptureState.captured);
    assert(captured.capturedControl.control == "key.space");
    assert(captured.modifiers == InputModifier.shift);
    assert(captured.applicationStatus == InputStatus.success, captured.applicationFailure.describe());
    assert(store.saved["test-game"].overrides[0].binding.requiredModifiers == InputModifier.shift);
    InputActionState suppressed;
    assert(input.actionState("fire", suppressed) && !suppressed.active);
    assert(input.beginBindingCapture(capture, failure) == InputStatus.success);
    input.cancelBindingCapture();
    assert(input.bindingCaptureState().state == InputCaptureState.cancelled);

    capture.applyImmediately = false;
    auto pointerAction = InputActionDefinition("pick", "Pick", "", InputActionValueKind.vector2, "play");
    assert(input.registerAction(pointerAction, failure) == InputStatus.success);
    InputBindingDefinition pointerBinding;
    pointerBinding.identifier = "pick.button";
    pointerBinding.action = "pick";
    pointerBinding.context = "play";
    pointerBinding.interpretation = InputInterpretation.absolute;
    pointerBinding.primary = InputControlMatch(InputDeviceClassification.pointer, "", InputControlKind.button, "mouse.left");
    assert(input.registerBinding(pointerBinding, failure) == InputStatus.success);
    foreach (deviceClass; [InputDeviceClassification.pointer, InputDeviceClassification.controller])
    {
        InputDeviceInfo deviceInfo;
        deviceInfo.classification = deviceClass;
        deviceInfo.name = "Virtual capture test";
        InputDeviceHandle device;
        string controlName = deviceClass == InputDeviceClassification.pointer ? "mouse.left" : "controller.south";
        uint code = deviceClass == InputDeviceClassification.pointer ? 272 : 304;
        assert(input.registerVirtualDevice(deviceInfo,
            [InputControlInfo(0, InputControlKind.button, 0, code, code, controlName, 0, 1)], device) ==
            InputStatus.success);
        assert(input.beginBindingCapture(capture, failure) == InputStatus.success);
        assert(input.injectControlEvent(device, 0, InputControlEventKind.buttonPressed, 1.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
        assert(input.bindingCaptureState().state == InputCaptureState.captured);
        assert(input.bindingCaptureState().capturedControl.deviceClass == deviceClass);
        if (deviceClass == InputDeviceClassification.pointer)
        {
            assert(input.injectControlEvent(device, 0, InputControlEventKind.buttonReleased, 0.0) == InputStatus.success);
            assert(input.injectControlEvent(device, 0, InputControlEventKind.buttonPressed, 1.0, 210, 124) == InputStatus.success);
            assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
            InputActionState pointerState;
            assert(input.actionState("pick", pointerState) && pointerState.active);
            assert(pointerState.current.x == 210 && pointerState.current.y == 124);
        }
    }
    capture.timeoutNanoseconds = 100_000;
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(input.beginBindingCapture(capture, failure) == InputStatus.success);
    time += capture.timeoutNanoseconds;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(input.bindingCaptureState().state == InputCaptureState.timedOut);

    // Disabling rebinding in ConfigurationManager blocks rebinding
    ConfigurationLayer lockLayer;
    lockLayer.scopeLevel = ConfigurationScope.gameDeveloper;
    lockLayer.sourceIdentifier = "lock";
    lockLayer.entries = [ConfigurationEntry(inputAllowRebindingSetting, PropertyValue(PropertyValueKind.boolean, false))];
    assert(context.configuration().applyLayer(lockLayer, ModuleExecutionEnvironment.headless) == ManifestStatus.success);
    assert(input.setBindingOverride(ov, failure) == InputStatus.unauthorized);

    // Untrusted community mod input definitions are rejected by ContentTrust
    auto modProv = new InMemoryInputProvider();
    InputDefinitionDocument modDoc;
    modDoc.identifier = "mod_input";
    modDoc.actions = [InputActionDefinition("cheat", "Cheat")];
    modProv.docs["mod_input"] = modDoc;
    assert(context.resources().add("mod_a", modProv));
    context.contentTrust().recordProviderOrigin("mod_a",
        ContentOrigin(NativeModuleSource.communityModification, "mod_a", false));
    assert(input.loadDefinitionResource("mod_a://@input:mod_input", failure) == InputStatus.unauthorized);
}

// 4. Gameplay Scripting Integration (JavaScript): discovery, queries, event subscription, policy enforcement
unittest
{
    EngineContext context;
    InputCapability input = activateHeadlessInput(context);
    scope (exit) context.destroy();

    InputFailure failure;
    assert(input.registerContext(InputContextDefinition("game", "Game", "", 10, true, false, true, false), failure) == InputStatus.success);
    assert(input.registerAction(InputActionDefinition("jump", "Jump", "", InputActionValueKind.digital, "game"), failure) == InputStatus.success);
    InputBindingDefinition b;
    b.identifier = "jump.kb";
    b.action = "jump";
    b.context = "game";
    b.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");
    assert(input.registerBinding(b, failure) == InputStatus.success);

    ScriptingConfig cfg;
    cfg.languages[ScriptLanguage.javascript] = true;
    cfg.surfaces[ScriptApiSurface.input] = true;
    cfg.surfaces[ScriptApiSurface.event] = true;
    cfg.surfaces[ScriptApiSurface.settings] = true;

    SettingsPresetDefinition preset;
    preset.identifier = "reduced";
    PropertyValue renderScale;
    renderScale.kind = PropertyValueKind.floatingPoint;
    renderScale.floatingValue = 0.5;
    preset.entries = [ConfigurationEntry(settingGraphicsRenderScale, renderScale)];
    assert(context.configuration().registerPreset(preset) == ManifestStatus.success);

    auto bindingProvider = cast(ScriptBindingProvider) context.modules().activeModule(sulfurInputModuleIdentifier);
    assert(bindingProvider !is null);
    auto offered = bindingProvider.scriptBindings(cfg);

    ScriptRuntime runtime;
    sulfur_embed_diagnostic diag;
    assert(ScriptRuntime.create(context, cfg, "javascript", sulfur_embed_configuration.init,
        offered.functions, runtime, diag, offered.events) == SULFUR_STATUS_SUCCESS);
    scope (exit) runtime.destroy();

    const string js = `
        let receivedAction = "";
        let receivedActive = 0;
        function onAction(ev) {
            receivedAction = ev.action;
            receivedActive = ev.active;
        }
        function setup() {
            bluelava.event_on("input_action", "onAction");
            return bluelava.input_action_count();
        }
        function configure() {
            bluelava.settings_stage("runtime.frameRateLimit", 60);
            const staged = bluelava.settings_get("runtime.frameRateLimit");
            if (staged.requested !== 0 || staged.pending !== 60) return 0;
            bluelava.settings_cancel();
            if ("pending" in bluelava.settings_get("runtime.frameRateLimit")) return 0;
            bluelava.settings_stage("runtime.frameRateLimit", 60);
            bluelava.settings_apply();
            const applied = bluelava.settings_get("runtime.frameRateLimit");
            if (applied.requested !== 60 || Math.abs(applied.effective - 60) > 0.001) return 0;
            bluelava.settings_restore("runtime.frameRateLimit");
            bluelava.settings_stage("graphics.qualityPreset", "reduced");
            if (bluelava.settings_get("graphics.renderScale").pending !== 0.5) return 0;
            bluelava.settings_apply();
            if (bluelava.settings_get("graphics.renderScale").requested !== 0.5) return 0;
            bluelava.input_add_binding("jump.alt", "jump", "game", "keyboard", "key", "key.space");
            if (bluelava.input_binding_conflicts("game").length !== 1) return 0;
            bluelava.input_tune_binding("jump.alt", 1.5, 0.2, 1, 1, 0);
            const alternative = bluelava.input_bindings("jump").find(item => item.identifier === "jump.alt");
            if (!alternative || alternative.sensitivity !== 1.5 || alternative.invert !== 1) return 0;
            bluelava.input_remove_binding("jump.alt");
            return bluelava.input_binding_count("jump") === 1 ? 1 : 0;
        }
        function check() {
            return receivedAction === "jump" && receivedActive === 1 && bluelava.input_action_active("jump") === 1 ? 1 : 0;
        }
    `;
    static sulfur_status evalJs(sulfur_embed_context* ctx, string source, string filename)
    {
        import std.string : toStringz;
        sulfur_embed_request req;
        req.operation = SULFUR_EMBED_EVALUATE;
        req.as.evaluate.source = source.ptr;
        req.as.evaluate.size = source.length;
        req.as.evaluate.filename = filename.toStringz;
        return sulfur_embed_execute(ctx, &req, null);
    }
    static sulfur_status callJs(sulfur_embed_context* ctx, string name, out sulfur_embed_value res)
    {
        import std.string : toStringz;
        sulfur_embed_request req;
        req.operation = SULFUR_EMBED_CALL;
        req.as.call.name = name.toStringz;
        return sulfur_embed_execute(ctx, &req, &res);
    }

    assert(evalJs(runtime.context(), js, "input_script.js") == SULFUR_STATUS_SUCCESS);
    sulfur_embed_value res;
    assert(callJs(runtime.context(), "setup", res) == SULFUR_STATUS_SUCCESS);
    assert(res.kind == SULFUR_EMBED_I64 && res.as.i64 == 1);

    assert(callJs(runtime.context(), "configure", res) == SULFUR_STATUS_SUCCESS);
    assert(res.kind == SULFUR_EMBED_I64 && res.as.i64 == 1);
    assert(input.triggerAction("jump", InputActionValue.makeDigital(true)) == InputStatus.success);
    assert(callJs(runtime.context(), "check", res) == SULFUR_STATUS_SUCCESS);
    assert(res.kind == SULFUR_EMBED_I64 && res.as.i64 == 1);

    // Untrusted/mod script cannot rebind or hijack another input owner
    ScriptingConfig modCfg = cfg;
    modCfg.profile = SULFUR_EXECUTION_GAME_MOD;
    auto modOffered = bindingProvider.scriptBindings(modCfg);
    bool checkedRebindPolicy = false;
    foreach (fn; modOffered.functions)
    {
        if (fn.name == "input_rebind")
        {
            sulfur_embed_value[4] args;
            string[4] strs = ["jump.kb", "keyboard", "key", "key.enter"];
            foreach (i, s; strs)
            {
                args[i].kind = SULFUR_EMBED_STRING;
                args[i].as.string.data = s.ptr;
                args[i].as.string.size = s.length;
            }
            sulfur_embed_value outVal;
            sulfur_embed_diagnostic modDiag;
            assert(fn.call(null, null, args.ptr, args.length, &outVal, &modDiag, fn.user) != SULFUR_STATUS_SUCCESS);
            assert(modDiag.kind == SULFUR_EMBED_ERROR_POLICY);
            checkedRebindPolicy = true;
        }
    }
    assert(checkedRebindPolicy);
}

// Two actions bound to opposite halves of one stick axis in the same context both follow the
// stick, alongside keyboard bindings for the same actions (the 3D platformer's movement layout).
// Context consumption must not stop the second binding on the axis from seeing the event.
unittest
{
    EngineContext context;
    InputCapability input = activateHeadlessInput(context);
    scope (exit) context.destroy();

    InputDefinitionDocument doc;
    doc.identifier = "split-axis";
    InputContextDefinition gameplay;
    gameplay.identifier = "gameplay";
    gameplay.activeByDefault = true;
    doc.contexts = [gameplay];
    foreach (name; ["move_forward", "move_back"])
        doc.actions ~= InputActionDefinition(name, name, "", InputActionValueKind.scalar, "gameplay");

    InputBindingDefinition keyBinding(string action, string control)
    {
        InputBindingDefinition binding;
        binding.identifier = action ~ "-key";
        binding.action = action;
        binding.context = "gameplay";
        binding.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, control);
        return binding;
    }
    InputBindingDefinition stickBinding(string action, bool invert)
    {
        InputBindingDefinition binding;
        binding.identifier = action ~ "-pad";
        binding.action = action;
        binding.context = "gameplay";
        binding.primary = InputControlMatch(InputDeviceClassification.controller, "",
            InputControlKind.absoluteAxis, "controller.left_y");
        binding.deadZone = 0.2;
        binding.invert = invert;
        return binding;
    }
    doc.bindings = [keyBinding("move_forward", "key.w"), stickBinding("move_forward", true),
        keyBinding("move_back", "key.s"), stickBinding("move_back", false)];
    InputFailure failure;
    assert(input.loadDefinition(doc, failure) == InputStatus.success, failure.describe());

    InputDeviceHandle kb, pad;
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.keyboard, InputConnectionKind.virtualDevice, "KB"),
        [InputControlInfo(0, InputControlKind.key, 0, 17, 17, "key.w", 0, 1),
         InputControlInfo(1, InputControlKind.key, 0, 31, 31, "key.s", 0, 1)], kb) == InputStatus.success);
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.controller, InputConnectionKind.virtualDevice, "Pad"),
        [InputControlInfo(0, InputControlKind.absoluteAxis, 0, 1, 1, "controller.left_y", -1, 1)], pad) ==
        InputStatus.success);

    ulong time = 100;
    void send(InputDeviceHandle device, size_t control, InputControlEventKind kind, double value)
    {
        assert(input.injectControlEvent(device, control, kind, value, 0, 0, 0, 0, time += 10) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    }
    // The platformer clamps each action to [0, 1] before using it.
    double clamped(string action)
    {
        InputActionState state;
        assert(input.actionState(action, state));
        return state.current.scalar < 0.0 ? 0.0 : (state.current.scalar > 1.0 ? 1.0 : state.current.scalar);
    }

    alias Kind = InputControlEventKind;
    send(pad, 0, Kind.absoluteChanged, -1.0);
    assert(clamped("move_forward") == 1.0 && clamped("move_back") == 0.0);
    send(pad, 0, Kind.absoluteChanged, 1.0);
    assert(clamped("move_forward") == 0.0 && clamped("move_back") == 1.0, "stick back must drive move_back");
    send(pad, 0, Kind.absoluteChanged, 0.0);
    assert(clamped("move_forward") == 0.0 && clamped("move_back") == 0.0);

    // Keyboard presses and releases still drive the same actions.
    send(kb, 0, Kind.keyPressed, 1.0);
    send(kb, 0, Kind.keyRepeated, 1.0);
    assert(clamped("move_forward") == 1.0);
    send(kb, 1, Kind.keyPressed, 1.0);
    send(kb, 0, Kind.keyReleased, 0.0);
    assert(clamped("move_forward") == 0.0 && clamped("move_back") == 1.0);
    send(kb, 1, Kind.keyReleased, 0.0);
    assert(clamped("move_forward") == 0.0 && clamped("move_back") == 0.0);
}

// A key level recovers a press or release when the edge event never arrived, and does not repeat it.
unittest
{
    EngineConfig cfg;
    cfg.mode = EngineExecutionMode.manual;
    auto context = EngineContext.create(cfg);
    assert(context !is null);
    scope (exit) context.destroy();
    auto engine = new InputActionEngine(context);
    auto listener = new RecordingListener();
    engine.addListener(listener);

    InputDefinitionDocument doc;
    doc.identifier = "held-keys";
    doc.contexts = [
        InputContextDefinition("play", "Play", "", 0, false, false, true, true)
    ];
    doc.actions = [
        InputActionDefinition("file-a", "File a", "", InputActionValueKind.digital, "play", false, true),
        InputActionDefinition("file-b", "File b", "", InputActionValueKind.digital, "play", false, false)
    ];
    InputBindingDefinition fileA;
    fileA.identifier = "file-a.key";
    fileA.action = "file-a";
    fileA.context = "play";
    fileA.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.a");
    InputBindingDefinition fileB;
    fileB.identifier = "file-b.key";
    fileB.action = "file-b";
    fileB.context = "play";
    fileB.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.b");
    doc.bindings = [fileA, fileB];
    InputFailure failure;
    assert(engine.loadDefinition(doc, failure) == InputStatus.success, failure.describe());

    InputDeviceInfo keyboard;
    keyboard.handle = InputDeviceHandle(7);
    keyboard.classification = InputDeviceClassification.keyboard;
    keyboard.focused = true;
    double levelA = 1.0;
    double levelB = 1.0;
    bool readKey(string logicalName, uint code, out InputControlInfo control, out double value)
    {
        control = InputControlInfo.init;
        control.kind = InputControlKind.key;
        control.nativeCode = code;
        control.logicalName = logicalName;
        if (logicalName == "key.a")
        {
            value = levelA;
            return true;
        }
        if (logicalName == "key.b")
        {
            value = levelB;
            return true;
        }
        return false;
    }

    engine.recoverKeyboardLevels(keyboard, 1_000, true, &readKey);
    assert(listener.actions.length == 1);
    assert(listener.actions[0].action == "file-a" && listener.actions[0].pressed);
    InputActionState state;
    assert(engine.actionState("file-a", state) && state.active);
    assert(engine.actionState("file-b", state) && !state.active);

    engine.recoverKeyboardLevels(keyboard, 2_000, true, &readKey);
    assert(listener.actions.length == 1);

    levelA = 0.0;
    engine.recoverKeyboardLevels(keyboard, 3_000, true, &readKey);
    assert(listener.actions.length == 2);
    assert(listener.actions[1].action == "file-a" && listener.actions[1].released);
    assert(engine.actionState("file-a", state) && !state.active);
}

// A key repeat that arrives after release must not press the action again.
unittest
{
    EngineContext context;
    InputCapability input = activateHeadlessInput(context);
    scope (exit) context.destroy();

    InputDefinitionDocument doc;
    doc.identifier = "repeat-after-release";
    doc.contexts = [
        InputContextDefinition("play", "Play", "", 0, false, false, true, true)
    ];
    doc.actions = [
        InputActionDefinition("file-a", "File a", "", InputActionValueKind.digital, "play")
    ];
    InputBindingDefinition fileA;
    fileA.identifier = "file-a.key";
    fileA.action = "file-a";
    fileA.context = "play";
    fileA.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.a");
    doc.bindings = [fileA];
    InputFailure failure;
    assert(input.loadDefinition(doc, failure) == InputStatus.success, failure.describe());

    InputDeviceHandle keyboard;
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.keyboard,
            InputConnectionKind.virtualDevice, "KB"),
        [InputControlInfo(0, InputControlKind.key, 0, 30, 30, "key.a", 0, 1)],
        keyboard) == InputStatus.success);
    assert(input.injectControlEvent(keyboard, 0, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 100)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    InputActionState state;
    assert(input.actionState("file-a", state) && state.active && state.pressed);

    assert(input.injectControlEvent(keyboard, 0, InputControlEventKind.keyReleased, 0.0, 0, 0, 0, 0, 200)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("file-a", state) && !state.active && state.released);

    assert(input.injectControlEvent(keyboard, 0, InputControlEventKind.keyRepeated, 1.0, 0, 0, 0, 0, 300)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("file-a", state) && !state.active && !state.pressed);
}

// Jump bound to Space and a controller button fires from either source, as Player does.
unittest
{
    EngineContext context;
    InputCapability input = activateHeadlessInput(context);
    scope (exit) context.destroy();

    InputDefinitionDocument doc;
    doc.identifier = "mixed-jump";
    doc.contexts = [
        InputContextDefinition("gameplay", "Gameplay", "", 0, false, false, true, true)
    ];
    doc.actions = [
        InputActionDefinition("jump", "Jump", "", InputActionValueKind.digital, "gameplay")
    ];
    InputBindingDefinition jumpKey;
    jumpKey.identifier = "jump-key";
    jumpKey.action = "jump";
    jumpKey.context = "gameplay";
    jumpKey.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");
    InputBindingDefinition jumpPad;
    jumpPad.identifier = "jump-pad";
    jumpPad.action = "jump";
    jumpPad.context = "gameplay";
    jumpPad.primary = InputControlMatch(InputDeviceClassification.controller, "", InputControlKind.button,
        "controller.east");
    doc.bindings = [jumpKey, jumpPad];
    InputFailure failure;
    assert(input.loadDefinition(doc, failure) == InputStatus.success, failure.describe());

    InputDeviceHandle keyboard;
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.keyboard,
            InputConnectionKind.virtualDevice, "KB"),
        [InputControlInfo(0, InputControlKind.key, 0, 57, 57, "key.space", 0, 1)],
        keyboard) == InputStatus.success);
    InputDeviceHandle pad;
    assert(input.registerVirtualDevice(
        InputDeviceInfo(InputDeviceHandle.init, InputDeviceClassification.controller,
            InputConnectionKind.virtualDevice, "Pad"),
        [InputControlInfo(0, InputControlKind.button, 0, 305, 305, "controller.east", 0, 1)],
        pad) == InputStatus.success);

    InputActionState state;
    assert(input.injectControlEvent(keyboard, 0, InputControlEventKind.keyPressed, 1.0, 0, 0, 0, 0, 100)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("jump", state) && state.active && state.pressed);
    assert(input.injectControlEvent(keyboard, 0, InputControlEventKind.keyReleased, 0.0, 0, 0, 0, 0, 200)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("jump", state) && !state.active);

    assert(input.injectControlEvent(pad, 0, InputControlEventKind.buttonPressed, 1.0, 0, 0, 0, 0, 300)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("jump", state) && state.active && state.pressed);
    assert(input.injectControlEvent(pad, 0, InputControlEventKind.buttonReleased, 0.0, 0, 0, 0, 0, 400)
        == InputStatus.success);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(input.actionState("jump", state) && !state.active);
}
