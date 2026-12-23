// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.sulfur_provider;

import bluelava.core.context : EngineContext, EventBatchSubscription;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.scripting : ScriptApiSurface, ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.modules.input.api;
import bluelava.modules.input.engine : InputActionEngine;
import bluelava.modules.input.script : ScriptInputApi, inputScriptEvents;
version (BlueLavaInputWindow)
    import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;
import std.conv : to;
import std.string : fromStringz, toStringz;

enum sulfurInputModuleIdentifier = "bluelava.input.sulfur";

interface SulfurInputAccess
{
    sulfur_input_context* nativeInput();
}

/// Sulfur provider of `bluelava.input`: owns a `sulfur_input_context`, attaches to Sulfur
/// Windowing when active (and supports headless/application-provided input when windowing is
/// absent), reconciles device/control/focus/sync state, and coordinates game-defined actions,
/// contexts, bindings, and domain stepping through `InputActionEngine`.
final class SulfurInputModule : EngineModule, ModuleLifecycle, DomainModule, ScriptBindingProvider,
    SulfurInputAccess, InputCapability, InputContextStatus, PersistenceParticipant
{
    private EngineContext context;
    private InputActionEngine engine;
    private sulfur_input_context* input;
    private bool applicationBackendInitialized;
    private bool eventLoopAttached;
    version (BlueLavaInputWindow)
    {
        private sulfur_window_context* attachedWindowContext;
        private ulong attachedWindowId;
    }
    private EventBatchSubscription observerSubscription;
    private bool observerSubscribed;
    private EventBatchSubscription gameplaySubscription;
    private bool gameplaySubscribed;
    private sulfur_event_subscription domainDestroyedSubscription;
    private bool domainDestroyedSubscribed;
    private sulfur_runtime_hook repeatHook;
    private bool repeatHookAdded;
    private ulong[ulong] virtualDevices;
    private bool[ulong] unsynchronizedDevices;

    this(EngineContext context)
    {
        this.context = context;
        this.engine = new InputActionEngine(context);
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        if (!config.surfaceEnabled(ScriptApiSurface.input))
            return ScriptBindings.init;
        auto api = new ScriptInputApi(context, this, config);
        return ScriptBindings(api.functions(), inputScriptEvents(), null);
    }

    bool initializeModule()
    {
        if (context is null)
            return false;
        if (sulfur_input_context_create(&input) != SULFUR_STATUS_SUCCESS)
            return false;

        bool attachedToWindow = false;
        version (BlueLavaInputWindow)
        {
            auto windowAccess = cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
            if (windowAccess !is null && windowAccess.nativeWindowContext() !is null)
            {
                if (sulfur_window_attach_input(windowAccess.nativeWindowContext(), input) != SULFUR_STATUS_SUCCESS)
                {
                    shutdownModule();
                    return false;
                }
                attachedWindowContext = windowAccess.nativeWindowContext();
                attachedToWindow = true;
                sulfur_window_information winInfo;
                if (windowAccess.nativeWindow() !is null &&
                    sulfur_window_get_information(windowAccess.nativeWindow(), &winInfo) == SULFUR_STATUS_SUCCESS)
                    attachedWindowId = winInfo.id;
            }
        }

        if (!attachedToWindow && context.eventLoop() !is null)
        {
            if (sulfur_input_attach_event_loop(input, context.eventLoop()) != SULFUR_STATUS_SUCCESS)
            {
                shutdownModule();
                return false;
            }
            eventLoopAttached = true;
        }

        // Always initialize the application backend so virtual / test / custom devices work
        // alongside native Wayland devices (or headlessly without a window).
        sulfur_status appStatus = sulfur_input_backend_initialize(input, SULFUR_INPUT_BACKEND_APPLICATION);
        if (appStatus == SULFUR_STATUS_SUCCESS || appStatus == SULFUR_STATUS_RESOURCE_BUSY)
            applicationBackendInitialized = true;

        // Priority 150 observes lifecycle and global actions before UI and pane routing.
        // Binding capture consumes input here before any action mapper sees it.
        if (context.registerBatchedEvent(&sulfur_input_event_type, 150, &observeInputEvent,
            cast(void*) this, &observerSubscription) != SULFUR_STATUS_SUCCESS)
        {
            shutdownModule();
            return false;
        }
        observerSubscribed = true;

        // Priority 0 gameplay mapper runs AFTER UI (100) and Scene pane routing (50), so UI and
        // scene document interactions consume input before gameplay actions see it.
        if (context.registerBatchedEvent(&sulfur_input_event_type, 0, &handleGameplayInputEvent,
            cast(void*) this, &gameplaySubscription) != SULFUR_STATUS_SUCCESS)
        {
            shutdownModule();
            return false;
        }
        gameplaySubscribed = true;

        if (context.registerEvent(&domainDestroyedEventType, 0, &handleDomainDestroyed,
            cast(void*) this, &domainDestroyedSubscription) != SULFUR_STATUS_SUCCESS)
        {
            shutdownModule();
            return false;
        }
        domainDestroyedSubscribed = true;

        if (context.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 0, &advanceRepeatHook,
            cast(void*) this, &repeatHook) == SULFUR_STATUS_SUCCESS)
            repeatHookAdded = true;

        return true;
    }

    bool startModule() { return true; }
    bool executeModule(ulong deltaNanoseconds) { return true; }

    void shutdownModule()
    {
        cancelBindingCapture();
        if (repeatHookAdded)
        {
            cast(void) context.removeRuntimeHook(repeatHook);
            repeatHookAdded = false;
        }
        if (domainDestroyedSubscribed)
        {
            cast(void) context.unregisterEvent(domainDestroyedSubscription);
            domainDestroyedSubscribed = false;
        }
        if (gameplaySubscribed)
        {
            cast(void) context.unregisterBatchedEvent(gameplaySubscription);
            gameplaySubscribed = false;
        }
        if (observerSubscribed)
        {
            cast(void) context.unregisterBatchedEvent(observerSubscription);
            observerSubscribed = false;
        }
        engine.reset();
        virtualDevices.clear();
        unsynchronizedDevices.clear();
        version (BlueLavaInputWindow)
        {
            if (attachedWindowContext !is null)
            {
                cast(void) sulfur_window_detach_input(attachedWindowContext);
                attachedWindowContext = null;
                attachedWindowId = 0;
            }
        }
        if (eventLoopAttached && input !is null)
        {
            cast(void) sulfur_input_detach_event_loop(input);
            eventLoopAttached = false;
        }
        if (input !is null)
        {
            sulfur_input_context_destroy(input);
            input = null;
        }
        applicationBackendInitialized = false;
    }

    void destroyModule() {}

    // -------------------------------------------------------------------------
    // DomainModule: step-accurate transition latches for fixed, variable, manual stepping
    // -------------------------------------------------------------------------

    bool initializeDomain(void* domainHandle)
    {
        Domain domain = cast(Domain) domainHandle;
        if (domain !is null)
            engine.registerDomain(domain.id());
        return true;
    }

    bool startDomain(void* domainHandle)
    {
        Domain domain = cast(Domain) domainHandle;
        if (domain !is null)
            engine.registerDomain(domain.id());
        return true;
    }

    bool pauseDomain(void* domainHandle) { return true; }
    bool resumeDomain(void* domainHandle) { return true; }

    bool fixedUpdateDomain(void* domainHandle, ulong fixedDeltaNanoseconds)
    {
        Domain domain = cast(Domain) domainHandle;
        if (domain !is null)
            engine.consumeDomainStep(domain.id());
        return true;
    }

    bool variableUpdateDomain(void* domainHandle, ulong deltaNanoseconds)
    {
        Domain domain = cast(Domain) domainHandle;
        if (domain !is null)
            engine.consumeDomainStep(domain.id());
        return true;
    }

    bool stopDomain(void* domainHandle)
    {
        Domain domain = cast(Domain) domainHandle;
        if (domain !is null)
            engine.unregisterDomain(domain.id());
        return true;
    }

    void destroyDomain(void* domainHandle)
    {
        Domain domain = cast(Domain) domainHandle;
        if (domain !is null)
            engine.unregisterDomain(domain.id());
    }

    sulfur_input_context* nativeInput() { return input; }

    // -------------------------------------------------------------------------
    // Device & control discovery
    // -------------------------------------------------------------------------

    InputDeviceInfo[] devices()
    {
        if (input is null)
            return null;
        size_t count;
        if (sulfur_input_device_count(input, &count) != SULFUR_STATUS_SUCCESS)
            return null;
        InputDeviceInfo[] list;
        list.reserve(count);
        foreach (idx; 0 .. count)
        {
            sulfur_input_device_information raw;
            if (sulfur_input_device_at(input, idx, &raw) == SULFUR_STATUS_SUCCESS)
                list ~= toDeviceInfo(raw);
        }
        return list;
    }

    bool deviceInfo(InputDeviceHandle device, out InputDeviceInfo info)
    {
        if (input is null || !device.isValid())
            return false;
        sulfur_input_device_information raw;
        if (sulfur_input_device_get(input, device.value, &raw) != SULFUR_STATUS_SUCCESS)
            return false;
        info = toDeviceInfo(raw);
        return true;
    }

    InputControlInfo[] deviceControls(InputDeviceHandle device)
    {
        if (input is null || !device.isValid())
            return null;
        sulfur_input_device_information rawDev;
        if (sulfur_input_device_get(input, device.value, &rawDev) != SULFUR_STATUS_SUCCESS)
            return null;
        const devClass = toClassification(rawDev.classification);
        InputControlInfo[] list;
        list.reserve(rawDev.control_count);
        foreach (idx; 0 .. rawDev.control_count)
        {
            sulfur_input_control rawCtrl;
            if (sulfur_input_control_get(input, device.value, idx, &rawCtrl) == SULFUR_STATUS_SUCCESS)
                list ~= toControlInfo(idx, devClass, rawCtrl);
        }
        return list;
    }

    bool controlState(InputDeviceHandle device, size_t controlIndex, out double value)
    {
        if (input is null || !device.isValid())
            return false;
        return sulfur_input_state_get(input, device.value, controlIndex, &value) == SULFUR_STATUS_SUCCESS;
    }

    bool deviceFocus(InputDeviceHandle device, out bool focused)
    {
        if (input is null || !device.isValid())
            return false;
        return sulfur_input_focus_get(input, device.value, &focused) == SULFUR_STATUS_SUCCESS;
    }

    InputContactState[] deviceContacts(InputDeviceHandle device)
    {
        if (input is null || !device.isValid())
            return null;
        size_t count;
        if (sulfur_input_contact_count(input, device.value, &count) != SULFUR_STATUS_SUCCESS)
            return null;
        InputContactState[] list;
        list.reserve(count);
        foreach (idx; 0 .. count)
        {
            sulfur_input_contact raw;
            if (sulfur_input_contact_at(input, device.value, idx, &raw) == SULFUR_STATUS_SUCCESS)
                list ~= InputContactState(raw.id, raw.x, raw.y);
        }
        return list;
    }

    InputSyncDiagnostics diagnostics()
    {
        InputSyncDiagnostics result;
        if (input is null)
            return result;
        sulfur_input_diagnostics raw;
        if (sulfur_input_get_diagnostics(input, &raw) == SULFUR_STATUS_SUCCESS)
        {
            result.droppedEvents = raw.dropped_events;
            result.synchronizationEvents = raw.synchronization_events;
            result.retryFailures = raw.retry_failures;
            result.unsynchronizedDevices = raw.unsynchronized_devices;
        }
        return result;
    }

    // -------------------------------------------------------------------------
    // Virtual / application-provided devices
    // -------------------------------------------------------------------------

    InputStatus registerVirtualDevice(const InputDeviceInfo info, const InputControlInfo[] controls,
        out InputDeviceHandle handle)
    {
        handle = InputDeviceHandle.init;
        if (input is null || !applicationBackendInitialized)
            return InputStatus.unavailable;

        sulfur_input_device_information rawInfo;
        rawInfo.backend = SULFUR_INPUT_BACKEND_APPLICATION;
        rawInfo.connection = toNativeConnection(info.connection == InputConnectionKind.unknown
            ? InputConnectionKind.virtualDevice : info.connection);
        rawInfo.classification = toNativeClassification(info.classification);
        rawInfo.name = info.name.length != 0 ? info.name.toStringz : "Virtual Device".ptr;
        rawInfo.manufacturer = info.manufacturer.length != 0 ? info.manufacturer.toStringz : "Blue Lava".ptr;
        rawInfo.persistent_id = info.persistentId.length != 0 ? info.persistentId.toStringz : null;
        rawInfo.vendor_id = info.vendorId;
        rawInfo.product_id = info.productId;
        rawInfo.seat_id = info.seatId;
        rawInfo.feedback_capabilities = info.feedbackCapabilities;
        rawInfo.physical_device = false;
        rawInfo.virtual_device = true;
        rawInfo.logical_source = info.logicalSource;

        sulfur_input_control[] rawControls;
        rawControls.length = controls.length;
        foreach (idx, ref ctrl; controls)
        {
            rawControls[idx].kind = toNativeControlKind(ctrl.kind);
            rawControls[idx].native_type = ctrl.nativeType;
            uint code = ctrl.nativeCode;
            uint meaning = ctrl.meaning;
            if (meaning == 0 && ctrl.logicalName.length != 0)
                meaning = canonicalControlCode(ctrl.logicalName);
            if (code == 0 && meaning != 0)
                code = meaning;
            rawControls[idx].native_code = code;
            rawControls[idx].meaning = meaning;
            rawControls[idx].minimum = ctrl.minimum;
            rawControls[idx].maximum = ctrl.maximum;
        }

        sulfur_input_device_id deviceId;
        sulfur_status st = sulfur_input_device_register(input, &rawInfo,
            rawControls.length != 0 ? rawControls.ptr : null, rawControls.length, &deviceId);
        if (st != SULFUR_STATUS_SUCCESS)
            return InputStatus.failed;
        handle = InputDeviceHandle(deviceId);
        virtualDevices[deviceId] = deviceId;
        return InputStatus.success;
    }

    InputStatus unregisterVirtualDevice(InputDeviceHandle handle)
    {
        if (input is null || !handle.isValid())
            return InputStatus.notFound;
        if ((handle.value in virtualDevices) is null)
            return InputStatus.notFound;
        sulfur_status st = sulfur_input_device_remove(input, handle.value);
        virtualDevices.remove(handle.value);
        engine.cancelDeviceActions(handle, 0);
        return st == SULFUR_STATUS_SUCCESS ? InputStatus.success : InputStatus.failed;
    }

    InputStatus injectControlEvent(InputDeviceHandle device, size_t controlIndex,
        InputControlEventKind kind, double value = 0.0, double x = 0.0, double y = 0.0,
        uint modifiers = 0, ulong contactId = 0, ulong timestampNanoseconds = 0)
    {
        if (input is null || !device.isValid())
            return InputStatus.unavailable;
        sulfur_input_event ev;
        ev.kind = toNativeEventKind(kind);
        ev.device_id = device.value;
        ev.control_index = controlIndex;
        ev.value = value;
        ev.x = x;
        ev.y = y;
        ev.modifiers = modifiers;
        ev.contact_id = contactId;
        ev.monotonic_ns = timestampNanoseconds;
        version (BlueLavaInputWindow)
            ev.window_id = attachedWindowId;
        sulfur_status st = sulfur_input_publish(input, &ev);
        return st == SULFUR_STATUS_SUCCESS ? InputStatus.success : InputStatus.failed;
    }

    InputStatus injectFocusEvent(InputDeviceHandle device, bool focused, ulong timestampNanoseconds = 0)
    {
        if (input is null || !device.isValid())
            return InputStatus.unavailable;
        sulfur_input_event ev;
        ev.kind = SULFUR_INPUT_FOCUS_CHANGED;
        ev.device_id = device.value;
        ev.focused = focused;
        ev.monotonic_ns = timestampNanoseconds;
        version (BlueLavaInputWindow)
            ev.window_id = attachedWindowId;
        return sulfur_input_publish(input, &ev) == SULFUR_STATUS_SUCCESS
            ? InputStatus.success : InputStatus.failed;
    }

    InputStatus injectTextEvent(bool preedit, string text, size_t caret = 0,
        size_t selectionStart = 0, size_t selectionEnd = 0,
        size_t deleteBefore = 0, size_t deleteAfter = 0)
    {
        if (input is null)
            return InputStatus.unavailable;
        ulong winId = 0;
        version (BlueLavaInputWindow)
            winId = attachedWindowId;
        sulfur_input_text_session_id sessionId = 0;
        cast(void) sulfur_input_text_session_get_active(input, winId, &sessionId);
        sulfur_status st = sulfur_input_text_inject(input, winId, sessionId, 0,
            preedit ? SULFUR_INPUT_TEXT_PREEDIT : SULFUR_INPUT_TEXT_COMMITTED,
            text.toStringz, caret, selectionStart, selectionEnd, deleteBefore, deleteAfter, false);
        return st == SULFUR_STATUS_SUCCESS ? InputStatus.success : InputStatus.failed;
    }

    // -------------------------------------------------------------------------
    // Delegations to InputActionEngine
    // -------------------------------------------------------------------------

    void setDeviceOwner(InputDeviceHandle device, InputOwnerId owner) { engine.setDeviceOwner(device, owner); }
    InputOwnerId deviceOwner(InputDeviceHandle device) { return engine.deviceOwner(device); }
    void setDomainOwner(string domainIdentifier, InputOwnerId owner) { engine.setDomainOwner(domainIdentifier, owner); }
    InputOwnerId domainOwner(string domainIdentifier) { return engine.domainOwner(domainIdentifier); }

    InputStatus loadDefinition(const InputDefinitionDocument definition, out InputFailure failure)
    {
        return engine.loadDefinition(definition, failure);
    }

    InputStatus loadDefinitionResource(string resourceIdentifier, out InputFailure failure)
    {
        return engine.loadDefinitionResource(resourceIdentifier, failure);
    }

    InputStatus registerContext(const InputContextDefinition def, out InputFailure failure)
    {
        return engine.registerContext(def, failure);
    }

    InputStatus registerAction(const InputActionDefinition def, out InputFailure failure)
    {
        return engine.registerAction(def, failure);
    }

    InputStatus registerBinding(const InputBindingDefinition def, out InputFailure failure)
    {
        return engine.registerBinding(def, failure);
    }

    InputContextDefinition[] contexts() { return engine.contexts(); }
    InputActionDefinition[] actions() { return engine.actions(); }
    InputBindingDefinition[] bindings(string actionIdentifier = null) { return engine.bindings(actionIdentifier); }

    InputStatus activateContext(string contextIdentifier, InputOwnerId owner = InputOwnerId.init)
    {
        return engine.activateContext(contextIdentifier, owner);
    }

    InputStatus deactivateContext(string contextIdentifier, InputOwnerId owner = InputOwnerId.init)
    {
        return engine.deactivateContext(contextIdentifier, owner);
    }

    bool isContextActive(string contextIdentifier, InputOwnerId owner = InputOwnerId.init)
    {
        return engine.isContextActive(contextIdentifier, owner);
    }

    string[] activeContexts(InputOwnerId owner = InputOwnerId.init)
    {
        return engine.activeContexts(owner);
    }

    InputStatus setContextPriority(string contextIdentifier, int priority)
    {
        return engine.setContextPriority(contextIdentifier, priority);
    }

    bool isContextSuppressed(string identifier, InputOwnerId owner)
    {
        return engine.isContextSuppressed(identifier, owner);
    }

    ulong contextRevision(string identifier, InputOwnerId owner)
    {
        return engine.contextRevision(identifier, owner);
    }

    InputStatus suppressContext(string contextIdentifier, bool suppressed, InputOwnerId owner = InputOwnerId.init)
    {
        return engine.suppressContext(contextIdentifier, suppressed, owner);
    }

    InputStatus setActionEnabled(string actionIdentifier, bool enabled)
    {
        return engine.setActionEnabled(actionIdentifier, enabled);
    }

    bool isActionEnabled(string actionIdentifier)
    {
        return engine.isActionEnabled(actionIdentifier);
    }

    InputStatus setBindingOverride(const InputBindingOverride overrideEntry, out InputFailure failure)
    {
        return engine.setBindingOverride(overrideEntry, failure);
    }

    InputStatus restoreDefaultBindings(string actionIdentifier = null)
    {
        return engine.restoreDefaultBindings(actionIdentifier);
    }

    InputBindingConflict[] detectBindingConflicts(string contextIdentifier = null)
    {
        return engine.detectBindingConflicts(contextIdentifier);
    }

    InputUserPreferences exportUserPreferences(string gameIdentifier)
    {
        return engine.exportUserPreferences(gameIdentifier);
    }

    InputStatus applyUserPreferences(const InputUserPreferences preferences, out InputFailure failure)
    {
        return engine.applyUserPreferences(preferences, failure);
    }

    void setUserPreferenceStore(InputUserPreferenceStore store, string gameIdentifier)
    {
        engine.setUserPreferenceStore(store, gameIdentifier);
    }

    InputStatus saveUserPreferences(out InputFailure failure)
    {
        return engine.saveUserPreferences(failure);
    }

    // -------------------------------------------------------------------------
    // Interactive binding capture
    // -------------------------------------------------------------------------

    private bool captureActive;
    private InputCaptureRequest captureRequest;
    private InputCaptureResult captureResult;
    private sulfur_event_timer captureTimer;

    InputStatus beginBindingCapture(const InputCaptureRequest request, out InputFailure failure)
    {
        import std.math : isFinite;
        if (captureActive)
        {
            failure = InputFailure(InputStatus.conflict, request.bindingIdentifier,
                "a binding capture is already active");
            return failure.status;
        }
        if (!engine.rebindingAllowed())
        {
            failure = InputFailure(InputStatus.unauthorized, request.bindingIdentifier,
                "input rebinding is disabled by configuration");
            return failure.status;
        }
        if (!isFinite(request.axisThreshold) || request.axisThreshold <= 0.0 ||
            (request.applyImmediately && request.bindingIdentifier.length == 0))
        {
            failure = InputFailure(InputStatus.invalidDefinition, request.bindingIdentifier,
                "capture requires a positive axis threshold and a binding identifier for immediate application");
            return failure.status;
        }
        if (!request.allowKeyboard && !request.allowMouse && !request.allowController)
        {
            failure = InputFailure(InputStatus.invalidDefinition, request.bindingIdentifier,
                "at least one input device class must be enabled for capture");
            return failure.status;
        }
        if (request.timeoutNanoseconds != 0 &&
            sulfur_event_loop_after(context.eventLoop(), request.timeoutNanoseconds,
                &expireCapture, cast(void*) this, &captureTimer) != SULFUR_STATUS_SUCCESS)
        {
            failure = InputFailure(InputStatus.unavailable, request.bindingIdentifier,
                "unable to schedule binding capture timeout");
            return failure.status;
        }
        captureRequest = request;
        captureActive = true;
        captureResult = InputCaptureResult.init;
        captureResult.state = InputCaptureState.capturing;
        captureResult.action = request.action;
        captureResult.context = request.context;
        captureResult.bindingIdentifier = request.bindingIdentifier;
        if (request.suppressGameplayActions)
            engine.cancelAllActiveActions(0);
        failure = InputFailure.init;
        return InputStatus.success;
    }

    void cancelBindingCapture()
    {
        if (!captureActive)
            return;
        finishCapture(InputCaptureState.cancelled, sulfur_event_loop_now_nanoseconds(context.eventLoop()));
    }

    private void finishCapture(InputCaptureState state, ulong timestamp)
    {
        if (captureTimer != 0)
        {
            cast(void) sulfur_event_loop_cancel_timer(context.eventLoop(), captureTimer);
            captureTimer = 0;
        }
        captureActive = false;
        captureResult.state = state;
        captureResult.timestampNanoseconds = timestamp;
    }

    private static extern(C) void expireCapture(void* user)
    {
        auto self = cast(SulfurInputModule) user;
        self.captureTimer = 0;
        self.finishCapture(InputCaptureState.timedOut, sulfur_event_loop_now_nanoseconds(self.context.eventLoop()));
    }

    InputCaptureResult bindingCaptureState()
    {
        return captureResult;
    }

    private bool deviceAllowedForCapture(InputDeviceClassification devClass) const
    {
        switch (devClass)
        {
            case InputDeviceClassification.keyboard:
                return captureRequest.allowKeyboard;
            case InputDeviceClassification.pointer:
                return captureRequest.allowMouse;
            case InputDeviceClassification.controller:
                return captureRequest.allowController;
            default:
                return false;
        }
    }

    private bool tryConsumeForCapture(const InputDeviceInfo devInfo, const InputControlInfo ctrlInfo,
        InputControlEventKind ctrlKind, double value, uint modifiers, ulong timestampNs)
    {
        if (!captureActive)
            return false;

        import std.math : fabs;
        bool isButtonPress = ctrlKind == InputControlEventKind.keyPressed ||
            ctrlKind == InputControlEventKind.buttonPressed;
        bool isAxisTrigger = (ctrlKind == InputControlEventKind.absoluteChanged ||
            ctrlKind == InputControlEventKind.relativeChanged) &&
            fabs(value) >= captureRequest.axisThreshold;

        if (!isButtonPress && !isAxisTrigger)
            return captureRequest.suppressGameplayActions;

        if (isButtonPress && captureRequest.cancelControl.length != 0 &&
            ctrlInfo.logicalName == captureRequest.cancelControl)
        {
            finishCapture(InputCaptureState.cancelled, timestampNs);
            return true;
        }

        import std.algorithm.searching : canFind;
        enum modifierKeys = ["key.left_shift", "key.right_shift", "key.left_ctrl",
            "key.right_ctrl", "key.left_alt", "key.right_alt", "key.left_meta", "key.right_meta"];
        if (!deviceAllowedForCapture(devInfo.classification) ||
            (captureRequest.captureModifiers && modifierKeys.canFind(ctrlInfo.logicalName)))
            return captureRequest.suppressGameplayActions;

        InputControlMatch match;
        match.deviceClass = devInfo.classification;
        match.controlKind = ctrlInfo.kind;
        match.control = ctrlInfo.logicalName;
        match.meaning = ctrlInfo.meaning;
        match.nativeCode = ctrlInfo.nativeCode;
        match.hasNativeCode = ctrlInfo.meaning == 0 && ctrlInfo.nativeCode != 0;

        finishCapture(InputCaptureState.captured, timestampNs);
        captureResult.capturedControl = match;
        enum chordModifiers = InputModifier.shift | InputModifier.control | InputModifier.alt | InputModifier.superKey;
        captureResult.modifiers = captureRequest.captureModifiers ? modifiers & chordModifiers : 0;

        if (captureRequest.applyImmediately && captureRequest.bindingIdentifier.length != 0)
        {
            InputBindingDefinition updated;
            bool found = false;
            foreach (ref existing; engine.bindings())
            {
                if (existing.identifier == captureRequest.bindingIdentifier)
                {
                    updated = existing;
                    found = true;
                    break;
                }
            }
            if (!found)
            {
                updated.identifier = captureRequest.bindingIdentifier;
                updated.action = captureRequest.action;
                updated.context = captureRequest.context;
            }
            updated.primary = match;
            updated.requiredModifiers = captureResult.modifiers;
            InputBindingOverride ov;
            ov.bindingIdentifier = updated.identifier;
            ov.action = updated.action;
            ov.context = updated.context;
            ov.binding = updated;
            captureResult.applicationStatus = engine.setBindingOverride(ov, captureResult.applicationFailure);
        }

        return true;
    }

    bool actionState(string actionIdentifier, out InputActionState state,
        InputOwnerId owner = InputOwnerId.init)
    {
        return engine.actionState(actionIdentifier, state, owner);
    }

    bool domainActionState(ulong domainId, string actionIdentifier, out InputActionState state,
        InputOwnerId owner = InputOwnerId.init)
    {
        return engine.domainActionState(domainId, actionIdentifier, state, owner);
    }

    InputStatus triggerAction(string actionIdentifier, InputActionValue value,
        InputOwnerId owner = InputOwnerId.init, ulong timestampNanoseconds = 0)
    {
        if (captureActive && captureRequest.suppressGameplayActions)
            return InputStatus.unavailable;
        return engine.triggerAction(actionIdentifier, value, owner, timestampNanoseconds);
    }

    void setTextEntryActive(bool active) { engine.setTextEntryActive(active); }
    bool isTextEntryActive()
    {
        if (engine.isTextEntryActive())
            return true;
        return hasActiveSulfurTextSession(0);
    }

    void setModalBlockingActive(bool active) { engine.setModalBlockingActive(active); }
    bool isModalBlockingActive() { return engine.isModalBlockingActive(); }

    void reconcileAllState()
    {
        reconcileWithSulfur(0);
    }

    void addListener(InputListener listener) { engine.addListener(listener); }
    void removeListener(InputListener listener) { engine.removeListener(listener); }

    // -------------------------------------------------------------------------
    // Native event callbacks
    // -------------------------------------------------------------------------

    private bool hasActiveSulfurTextSession(ulong windowId)
    {
        if (input is null)
            return false;
        ulong targetWindow = windowId;
        version (BlueLavaInputWindow)
        {
            if (targetWindow == 0)
                targetWindow = attachedWindowId;
        }
        sulfur_input_text_session_id sessionId = 0;
        if (sulfur_input_text_session_get_active(input, targetWindow, &sessionId) == SULFUR_STATUS_SUCCESS &&
            sessionId != 0)
            return true;
        return false;
    }

    private void reconcileWithSulfur(ulong timestampNs)
    {
        if (input is null)
            return;
        foreach (dev; devices())
        {
            bool focused = true;
            if (sulfur_input_focus_get(input, dev.handle.value, &focused) == SULFUR_STATUS_SUCCESS && !focused)
            {
                engine.cancelDeviceActions(dev.handle, timestampNs);
                continue;
            }
            foreach (ctrl; deviceControls(dev.handle))
            {
                double val = 0.0;
                if (sulfur_input_state_get(input, dev.handle.value, ctrl.index, &val) == SULFUR_STATUS_SUCCESS)
                    engine.reconcileControlState(dev, ctrl, val, timestampNs);
            }
        }
        unsynchronizedDevices.clear();
    }

    private bool dispatchNativeEvent(const(sulfur_input_event)* ev, bool globalOnly)
    {
        if (input is null || ev is null)
            return false;

        if (globalOnly)
        {
            switch (ev.kind)
            {
            case SULFUR_INPUT_DEVICE_CONNECTED:
            case SULFUR_INPUT_DEVICE_DISCONNECTED:
            case SULFUR_INPUT_CAPABILITIES_CHANGED:
            case SULFUR_INPUT_FOCUS_CHANGED:
            case SULFUR_INPUT_STATE_SYNCHRONIZED:
            case SULFUR_INPUT_EVENTS_LOST:
                InputDeviceInfo devInfo;
                bool hasInfo = deviceInfo(InputDeviceHandle(ev.device_id), devInfo);
                InputDeviceEvent devEv;
                devEv.device = InputDeviceHandle(ev.device_id);
                devEv.classification = hasInfo ? devInfo.classification : InputDeviceClassification.unknown;
                devEv.persistentId = hasInfo ? devInfo.persistentId : null;
                devEv.focused = ev.focused;
                devEv.lostCount = ev.lost_count;
                devEv.monotonicNanoseconds = ev.monotonic_ns;
                if (ev.kind == SULFUR_INPUT_DEVICE_CONNECTED)
                    devEv.kind = InputDeviceEventKind.connected;
                else if (ev.kind == SULFUR_INPUT_DEVICE_DISCONNECTED)
                {
                    devEv.kind = InputDeviceEventKind.disconnected;
                    unsynchronizedDevices.remove(ev.device_id);
                }
                else if (ev.kind == SULFUR_INPUT_CAPABILITIES_CHANGED)
                    devEv.kind = InputDeviceEventKind.capabilitiesChanged;
                else if (ev.kind == SULFUR_INPUT_FOCUS_CHANGED)
                {
                    devEv.kind = InputDeviceEventKind.focusChanged;
                    if (!ev.focused && ev.window_id != 0)
                        cancelBindingCapture();
                }
                else if (ev.kind == SULFUR_INPUT_STATE_SYNCHRONIZED)
                {
                    devEv.kind = InputDeviceEventKind.stateSynchronized;
                    if (!captureActive || !captureRequest.suppressGameplayActions)
                        reconcileWithSulfur(ev.monotonic_ns);
                }
                else
                {
                    devEv.kind = InputDeviceEventKind.eventsLost;
                    if (ev.device_id != 0)
                        unsynchronizedDevices[ev.device_id] = true;
                }
                engine.notifyDeviceEvent(devEv);
                return false;
            default:
                break;
            }
        }

        InputControlEventKind ctrlKind;
        if (!toControlEventKind(ev.kind, ctrlKind))
            return false;

        InputDeviceInfo devInfo;
        if (!deviceInfo(InputDeviceHandle(ev.device_id), devInfo))
        {
            devInfo.handle = InputDeviceHandle(ev.device_id);
        }

        InputControlInfo ctrlInfo;
        ctrlInfo.index = ev.control_index;
        sulfur_input_control rawCtrl;
        // Pointer motion leaves control_index at 0. On a pointer device that slot is the
        // scroll wheel, so looking it up makes every mouse move activate scroll bindings.
        if (ev.kind == SULFUR_INPUT_POINTER_MOVED)
        {
            ctrlInfo.kind = InputControlKind.relativeAxis;
            ctrlInfo.logicalName = "pointer.move";
        }
        else if (sulfur_input_control_get(input, ev.device_id, ev.control_index, &rawCtrl) == SULFUR_STATUS_SUCCESS)
            ctrlInfo = toControlInfo(ev.control_index, devInfo.classification, rawCtrl);
        else if (ev.kind == SULFUR_INPUT_CONTACT_BEGAN || ev.kind == SULFUR_INPUT_CONTACT_MOVED ||
            ev.kind == SULFUR_INPUT_CONTACT_ENDED || ev.kind == SULFUR_INPUT_CONTACT_CANCELLED)
        {
            ctrlInfo.kind = InputControlKind.contact;
            ctrlInfo.logicalName = "touch.contact";
        }
        else if (ev.kind == SULFUR_INPUT_GESTURE_BEGAN || ev.kind == SULFUR_INPUT_GESTURE_UPDATED ||
            ev.kind == SULFUR_INPUT_GESTURE_ENDED)
        {
            ctrlInfo.kind = InputControlKind.nativeControl;
            ctrlInfo.logicalName = "gesture." ~ to!string(ev.control_index);
        }

        if (globalOnly && tryConsumeForCapture(devInfo, ctrlInfo, ctrlKind, ev.value, ev.modifiers,
            ev.monotonic_ns))
            return true;

        const bool textSession = hasActiveSulfurTextSession(ev.window_id);
        cast(void) engine.processControlEvent(devInfo, ctrlInfo, ctrlKind, ev.value, ev.x, ev.y,
            ev.modifiers, ev.contact_id, ev.monotonic_ns, globalOnly, textSession);
        return false;
    }

    private static extern(C) sulfur_event_flow observeInputEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurInputModule) user;
            if (self.dispatchNativeEvent(cast(const(sulfur_input_event)*) payload, true))
                return SULFUR_EVENT_STOP;
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow handleGameplayInputEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurInputModule) user;
            self.dispatchNativeEvent(cast(const(sulfur_input_event)*) payload, false);
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow handleDomainDestroyed(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurInputModule) user;
            auto ev = cast(const(DomainDestroyedEvent)*) payload;
            if (ev !is null && ev.contextIdentifier == self.context.id())
                self.engine.unregisterDomain(ev.domainIdentifier);
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_status advanceRepeatHook(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* frame, void* user)
    {
        try
        {
            auto self = cast(SulfurInputModule) user;
            if (frame !is null)
            {
                if (!self.captureActive || !self.captureRequest.suppressGameplayActions)
                {
                    self.recoverHeldKeys(frame.elapsed_ns);
                    self.engine.advanceRepeats(frame.elapsed_ns);
                }

            }
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void recoverHeldKeys(ulong timestampNs)
    {
        if (input is null)
            return;
        const bool textSession = hasActiveSulfurTextSession(0);
        foreach (dev; devices())
        {
            if (dev.classification != InputDeviceClassification.keyboard || !dev.focused)
                continue;
            engine.recoverKeyboardLevels(dev, timestampNs, textSession,
                (string logicalName, uint code, out InputControlInfo control, out double value) {
                    return readKeyboardLevel(dev, logicalName, code, control, value);
                });
        }
    }

    private bool readKeyboardLevel(const InputDeviceInfo dev, string logicalName, uint code,
        out InputControlInfo control, out double value)
    {
        bool matches(size_t index, const sulfur_input_control raw)
        {
            if (raw.kind != SULFUR_INPUT_CONTROL_KEY)
                return false;
            control = toControlInfo(index, dev.classification, raw);
            return control.logicalName == logicalName;
        }
        if (code < dev.controlCount)
        {
            sulfur_input_control raw;
            if (sulfur_input_control_get(input, dev.handle.value, code, &raw) == SULFUR_STATUS_SUCCESS &&
                matches(code, raw))
                return sulfur_input_state_get(input, dev.handle.value, code, &value) == SULFUR_STATUS_SUCCESS;
        }
        foreach (idx; 0 .. dev.controlCount)
        {
            sulfur_input_control raw;
            if (sulfur_input_control_get(input, dev.handle.value, idx, &raw) != SULFUR_STATUS_SUCCESS ||
                !matches(idx, raw))
                continue;
            return sulfur_input_state_get(input, dev.handle.value, idx, &value) == SULFUR_STATUS_SUCCESS;
        }
        return false;
    }

    // -------------------------------------------------------------------------
    // Native <-> Neutral conversion helpers
    // -------------------------------------------------------------------------

    private InputDeviceInfo toDeviceInfo(const sulfur_input_device_information raw)
    {
        InputDeviceInfo info;
        info.handle = InputDeviceHandle(raw.id);
        info.classification = toClassification(raw.classification);
        info.connection = toConnection(raw.connection);
        info.name = raw.name !is null ? raw.name.fromStringz.idup : "";
        info.manufacturer = raw.manufacturer !is null ? raw.manufacturer.fromStringz.idup : "";
        info.persistentId = raw.persistent_id !is null ? raw.persistent_id.fromStringz.idup : "";
        info.vendorId = raw.vendor_id;
        info.productId = raw.product_id;
        info.seatId = raw.seat_id;
        info.feedbackCapabilities = raw.feedback_capabilities;
        info.physicalDevice = raw.physical_device;
        info.virtualDevice = raw.virtual_device;
        info.logicalSource = raw.logical_source;
        info.controlCount = raw.control_count;
        bool foc = false;
        if (sulfur_input_focus_get(input, raw.id, &foc) == SULFUR_STATUS_SUCCESS)
            info.focused = foc;
        info.synchronizedState = (raw.id in unsynchronizedDevices) is null;
        return info;
    }

    private static InputControlInfo toControlInfo(size_t idx, InputDeviceClassification devClass,
        const sulfur_input_control raw)
    {
        InputControlInfo info;
        info.index = idx;
        info.kind = toControlKind(raw.kind);
        info.nativeType = raw.native_type;
        info.nativeCode = raw.native_code;
        info.meaning = raw.meaning;
        info.logicalName = canonicalControlName(devClass, info.kind, raw.meaning, raw.native_code);
        info.minimum = raw.minimum;
        info.maximum = raw.maximum;
        return info;
    }

    private static InputDeviceClassification toClassification(sulfur_input_classification c)
    {
        switch (c)
        {
        case SULFUR_INPUT_CLASS_KEYBOARD: return InputDeviceClassification.keyboard;
        case SULFUR_INPUT_CLASS_POINTER: return InputDeviceClassification.pointer;
        case SULFUR_INPUT_CLASS_TOUCH: return InputDeviceClassification.touch;
        case SULFUR_INPUT_CLASS_TABLET: return InputDeviceClassification.tablet;
        case SULFUR_INPUT_CLASS_CONTROLLER: return InputDeviceClassification.controller;
        case SULFUR_INPUT_CLASS_ACCESSIBILITY: return InputDeviceClassification.accessibility;
        case SULFUR_INPUT_CLASS_OTHER: return InputDeviceClassification.other;
        default: return InputDeviceClassification.unknown;
        }
    }

    private static sulfur_input_classification toNativeClassification(InputDeviceClassification c)
    {
        final switch (c)
        {
        case InputDeviceClassification.unknown: return SULFUR_INPUT_CLASS_UNKNOWN;
        case InputDeviceClassification.keyboard: return SULFUR_INPUT_CLASS_KEYBOARD;
        case InputDeviceClassification.pointer: return SULFUR_INPUT_CLASS_POINTER;
        case InputDeviceClassification.touch: return SULFUR_INPUT_CLASS_TOUCH;
        case InputDeviceClassification.tablet: return SULFUR_INPUT_CLASS_TABLET;
        case InputDeviceClassification.controller: return SULFUR_INPUT_CLASS_CONTROLLER;
        case InputDeviceClassification.accessibility: return SULFUR_INPUT_CLASS_ACCESSIBILITY;
        case InputDeviceClassification.other: return SULFUR_INPUT_CLASS_OTHER;
        }
    }

    private static InputConnectionKind toConnection(sulfur_input_connection c)
    {
        switch (c)
        {
        case SULFUR_INPUT_CONNECTION_USB: return InputConnectionKind.usb;
        case SULFUR_INPUT_CONNECTION_BLUETOOTH: return InputConnectionKind.bluetooth;
        case SULFUR_INPUT_CONNECTION_WIRELESS: return InputConnectionKind.wireless;
        case SULFUR_INPUT_CONNECTION_INTERNAL: return InputConnectionKind.internal;
        case SULFUR_INPUT_CONNECTION_VIRTUAL: return InputConnectionKind.virtualDevice;
        default: return InputConnectionKind.unknown;
        }
    }

    private static sulfur_input_connection toNativeConnection(InputConnectionKind c)
    {
        final switch (c)
        {
        case InputConnectionKind.unknown: return SULFUR_INPUT_CONNECTION_UNKNOWN;
        case InputConnectionKind.usb: return SULFUR_INPUT_CONNECTION_USB;
        case InputConnectionKind.bluetooth: return SULFUR_INPUT_CONNECTION_BLUETOOTH;
        case InputConnectionKind.wireless: return SULFUR_INPUT_CONNECTION_WIRELESS;
        case InputConnectionKind.internal: return SULFUR_INPUT_CONNECTION_INTERNAL;
        case InputConnectionKind.virtualDevice: return SULFUR_INPUT_CONNECTION_VIRTUAL;
        }
    }

    private static InputControlKind toControlKind(sulfur_input_control_kind k)
    {
        switch (k)
        {
        case SULFUR_INPUT_CONTROL_KEY: return InputControlKind.key;
        case SULFUR_INPUT_CONTROL_BUTTON: return InputControlKind.button;
        case SULFUR_INPUT_CONTROL_ABSOLUTE_AXIS: return InputControlKind.absoluteAxis;
        case SULFUR_INPUT_CONTROL_RELATIVE_AXIS: return InputControlKind.relativeAxis;
        case SULFUR_INPUT_CONTROL_TRIGGER: return InputControlKind.trigger;
        case SULFUR_INPUT_CONTROL_SWITCH: return InputControlKind.switchControl;
        case SULFUR_INPUT_CONTROL_HAT: return InputControlKind.hat;
        case SULFUR_INPUT_CONTROL_CONTACT: return InputControlKind.contact;
        case SULFUR_INPUT_CONTROL_PRESSURE: return InputControlKind.pressure;
        case SULFUR_INPUT_CONTROL_TILT: return InputControlKind.tilt;
        case SULFUR_INPUT_CONTROL_ROTATION: return InputControlKind.rotation;
        case SULFUR_INPUT_CONTROL_DISTANCE: return InputControlKind.distance;
        case SULFUR_INPUT_CONTROL_PROXIMITY: return InputControlKind.proximity;
        default: return InputControlKind.nativeControl;
        }
    }

    private static sulfur_input_control_kind toNativeControlKind(InputControlKind k)
    {
        final switch (k)
        {
        case InputControlKind.key: return SULFUR_INPUT_CONTROL_KEY;
        case InputControlKind.button: return SULFUR_INPUT_CONTROL_BUTTON;
        case InputControlKind.absoluteAxis: return SULFUR_INPUT_CONTROL_ABSOLUTE_AXIS;
        case InputControlKind.relativeAxis: return SULFUR_INPUT_CONTROL_RELATIVE_AXIS;
        case InputControlKind.trigger: return SULFUR_INPUT_CONTROL_TRIGGER;
        case InputControlKind.switchControl: return SULFUR_INPUT_CONTROL_SWITCH;
        case InputControlKind.hat: return SULFUR_INPUT_CONTROL_HAT;
        case InputControlKind.contact: return SULFUR_INPUT_CONTROL_CONTACT;
        case InputControlKind.pressure: return SULFUR_INPUT_CONTROL_PRESSURE;
        case InputControlKind.tilt: return SULFUR_INPUT_CONTROL_TILT;
        case InputControlKind.rotation: return SULFUR_INPUT_CONTROL_ROTATION;
        case InputControlKind.distance: return SULFUR_INPUT_CONTROL_DISTANCE;
        case InputControlKind.proximity: return SULFUR_INPUT_CONTROL_PROXIMITY;
        case InputControlKind.nativeControl: return SULFUR_INPUT_CONTROL_NATIVE;
        }
    }

    private static bool toControlEventKind(sulfur_input_event_kind k, out InputControlEventKind result)
    {
        switch (k)
        {
        case SULFUR_INPUT_KEY_PRESSED: result = InputControlEventKind.keyPressed; return true;
        case SULFUR_INPUT_KEY_RELEASED: result = InputControlEventKind.keyReleased; return true;
        case SULFUR_INPUT_KEY_REPEATED: result = InputControlEventKind.keyRepeated; return true;
        case SULFUR_INPUT_BUTTON_PRESSED: result = InputControlEventKind.buttonPressed; return true;
        case SULFUR_INPUT_BUTTON_RELEASED: result = InputControlEventKind.buttonReleased; return true;
        case SULFUR_INPUT_ABSOLUTE_CHANGED: result = InputControlEventKind.absoluteChanged; return true;
        case SULFUR_INPUT_RELATIVE_CHANGED: result = InputControlEventKind.relativeChanged; return true;
        case SULFUR_INPUT_POINTER_MOVED: result = InputControlEventKind.pointerMoved; return true;
        case SULFUR_INPUT_SCROLLED: result = InputControlEventKind.scrolled; return true;
        case SULFUR_INPUT_CONTACT_BEGAN: result = InputControlEventKind.contactBegan; return true;
        case SULFUR_INPUT_CONTACT_MOVED: result = InputControlEventKind.contactMoved; return true;
        case SULFUR_INPUT_CONTACT_ENDED: result = InputControlEventKind.contactEnded; return true;
        case SULFUR_INPUT_CONTACT_CANCELLED: result = InputControlEventKind.contactCancelled; return true;
        case SULFUR_INPUT_GESTURE_BEGAN: result = InputControlEventKind.gestureBegan; return true;
        case SULFUR_INPUT_GESTURE_UPDATED: result = InputControlEventKind.gestureUpdated; return true;
        case SULFUR_INPUT_GESTURE_ENDED: result = InputControlEventKind.gestureEnded; return true;
        case SULFUR_INPUT_SWITCH_CHANGED: result = InputControlEventKind.switchChanged; return true;
        case SULFUR_INPUT_MODIFIERS_CHANGED: result = InputControlEventKind.modifiersChanged; return true;
        case SULFUR_INPUT_POINTER_ENTERED: result = InputControlEventKind.pointerEntered; return true;
        case SULFUR_INPUT_POINTER_LEFT: result = InputControlEventKind.pointerLeft; return true;
        default: return false;
        }
    }

    private static sulfur_input_event_kind toNativeEventKind(InputControlEventKind k)
    {
        final switch (k)
        {
        case InputControlEventKind.keyPressed: return SULFUR_INPUT_KEY_PRESSED;
        case InputControlEventKind.keyReleased: return SULFUR_INPUT_KEY_RELEASED;
        case InputControlEventKind.keyRepeated: return SULFUR_INPUT_KEY_REPEATED;
        case InputControlEventKind.buttonPressed: return SULFUR_INPUT_BUTTON_PRESSED;
        case InputControlEventKind.buttonReleased: return SULFUR_INPUT_BUTTON_RELEASED;
        case InputControlEventKind.absoluteChanged: return SULFUR_INPUT_ABSOLUTE_CHANGED;
        case InputControlEventKind.relativeChanged: return SULFUR_INPUT_RELATIVE_CHANGED;
        case InputControlEventKind.pointerMoved: return SULFUR_INPUT_POINTER_MOVED;
        case InputControlEventKind.scrolled: return SULFUR_INPUT_SCROLLED;
        case InputControlEventKind.contactBegan: return SULFUR_INPUT_CONTACT_BEGAN;
        case InputControlEventKind.contactMoved: return SULFUR_INPUT_CONTACT_MOVED;
        case InputControlEventKind.contactEnded: return SULFUR_INPUT_CONTACT_ENDED;
        case InputControlEventKind.contactCancelled: return SULFUR_INPUT_CONTACT_CANCELLED;
        case InputControlEventKind.gestureBegan: return SULFUR_INPUT_GESTURE_BEGAN;
        case InputControlEventKind.gestureUpdated: return SULFUR_INPUT_GESTURE_UPDATED;
        case InputControlEventKind.gestureEnded: return SULFUR_INPUT_GESTURE_ENDED;
        case InputControlEventKind.switchChanged: return SULFUR_INPUT_SWITCH_CHANGED;
        case InputControlEventKind.modifiersChanged: return SULFUR_INPUT_MODIFIERS_CHANGED;
        case InputControlEventKind.pointerEntered: return SULFUR_INPUT_POINTER_ENTERED;
        case InputControlEventKind.pointerLeft: return SULFUR_INPUT_POINTER_LEFT;
        }
    }

    // --- PersistenceParticipant ---
    // Persists game-specific action context state ONLY when explicitly requested by policy.
    // Never restores physical keys or buttons as being held.

    override string participantIdentifier() const { return sulfurInputModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreDomainsParticipantId]; }

    private static bool explicitlyRequested(const PersistencePolicy policy)
    {
        foreach (ref rule; policy.participantRules)
        {
            if (rule.include && persistencePatternMatches(rule.target, sulfurInputModuleIdentifier))
            {
                return true;
            }
        }
        return false;
    }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!explicitlyRequested(context.policy) || engine is null)
        {
            return PersistenceStatus.success;
        }

        // Capture active contexts for default owner (0) and action enabled flags.
        PropertyValue[] activeCtxVals;
        foreach (ctxId; engine.activeContexts(InputOwnerId(0)))
        {
            activeCtxVals ~= propString(ctxId);
        }
        PropertyValue[] actionStateVals;
        foreach (actionDef; engine.actions())
        {
            actionStateVals ~= propMap([
                PropertyMapEntry("action", propString(actionDef.identifier)),
                PropertyMapEntry("enabled", propBool(engine.isActionEnabled(actionDef.identifier))),
            ]);
        }
        entries ~= PersistenceEntry(participantIdentifier(), "input_contexts:default",
            persistenceSchemaVersion(), false, propMap([
                PropertyMapEntry("owner", propUint(0)),
                PropertyMapEntry("activeContexts", propArray(activeCtxVals)),
                PropertyMapEntry("actions", propArray(actionStateVals)),
            ]));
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
                error = "Malformed input persistence entry";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        if (engine is null)
        {
            error = null;
            return PersistenceStatus.success;
        }
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            InputOwnerId owner = InputOwnerId(propMapUint(entry.payload, "owner", 0));
            // Deactivate currently active contexts for this owner, then activate restored ones.
            foreach (existing; engine.activeContexts(owner))
            {
                cast(void) engine.deactivateContext(existing, owner);
            }
            PropertyValue ctxArr;
            if (propMapGet(entry.payload, "activeContexts", ctxArr) &&
                ctxArr.kind == PropertyValueKind.array)
            {
                foreach (ref item; ctxArr.arrayValue)
                {
                    if (item.kind == PropertyValueKind.string && item.stringValue.length != 0)
                    {
                        cast(void) engine.activateContext(item.stringValue, owner);
                    }
                }
            }
            PropertyValue actArr;
            if (propMapGet(entry.payload, "actions", actArr) &&
                actArr.kind == PropertyValueKind.array)
            {
                foreach (ref item; actArr.arrayValue)
                {
                    string actId = propMapString(item, "action");
                    bool en = propMapBool(item, "enabled", true);
                    if (actId.length != 0)
                    {
                        cast(void) engine.setActionEnabled(actId, en);
                    }
                }
            }
        }
        // Never restore physical keys/buttons as held: reconcile live state cleanly.
        reconcileAllState();
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        reconcileAllState();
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

ModuleDescriptor sulfurInputModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurInputModuleIdentifier;
    descriptor.displayName = "Sulfur Input";
    descriptor.description = "Game-defined input actions, contexts, bindings, and Sulfur device discovery.";
    descriptor.semanticVersion = ModuleVersion(0, 2, 0);
    version (BlueLavaInputWindow)
        descriptor.optionalDependencies = [sulfurWindowModuleIdentifier];
    descriptor.providedCapabilities = [inputCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer, ModuleExecutionEnvironment.headless];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurInputModule(context);
    return descriptor;
}
