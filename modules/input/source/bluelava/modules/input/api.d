// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.api;

import std.ascii : toLower;
import std.conv : to;
import std.math : isFinite;
import std.string : startsWith;

enum inputCapability = "bluelava.input";

/// Identifies a connected or virtual input device. Zero is never valid.
struct InputDeviceHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

/// Identifies a local input owner (player, seat, or domain group). Zero is the default shared owner.
struct InputOwnerId
{
    ulong value;

    bool isShared() const
    {
        return value == 0;
    }
}

/// Device classifications mirroring Sulfur's input taxonomy without exposing native headers.
enum InputDeviceClassification
{
    unknown,
    keyboard,
    pointer,
    touch,
    tablet,
    controller,
    accessibility,
    other,
}

enum InputConnectionKind
{
    unknown,
    usb,
    bluetooth,
    wireless,
    internal,
    virtualDevice,
}

enum InputControlKind
{
    key,
    button,
    absoluteAxis,
    relativeAxis,
    trigger,
    switchControl,
    hat,
    contact,
    pressure,
    tilt,
    rotation,
    distance,
    proximity,
    nativeControl,
}

enum InputModifier : uint
{
    none = 0,
    shift = 1U << 0,
    control = 1U << 1,
    alt = 1U << 2,
    superKey = 1U << 3,
    capsLock = 1U << 4,
    numLock = 1U << 5,
}

enum InputFeedbackCapability : uint
{
    none = 0,
    rumble = 1U << 0,
    force = 1U << 1,
    led = 1U << 2,
}

struct InputDeviceInfo
{
    InputDeviceHandle handle;
    InputDeviceClassification classification = InputDeviceClassification.unknown;
    InputConnectionKind connection = InputConnectionKind.unknown;
    string name;
    string manufacturer;
    string persistentId;
    uint vendorId;
    uint productId;
    ulong seatId;
    uint feedbackCapabilities;
    bool physicalDevice;
    bool virtualDevice;
    bool logicalSource;
    size_t controlCount;
    bool focused;
    bool synchronizedState = true;
}

struct InputControlInfo
{
    size_t index;
    InputControlKind kind = InputControlKind.key;
    uint nativeType;
    uint nativeCode;
    uint meaning;
    string logicalName;
    double minimum = 0.0;
    double maximum = 1.0;
}

struct InputContactState
{
    ulong contactId;
    double x = 0.0;
    double y = 0.0;
}

struct InputSyncDiagnostics
{
    ulong droppedEvents;
    ulong synchronizationEvents;
    ulong retryFailures;
    size_t unsynchronizedDevices;
}

enum InputDeviceEventKind
{
    connected,
    disconnected,
    capabilitiesChanged,
    focusChanged,
    stateSynchronized,
    eventsLost,
}

struct InputDeviceEvent
{
    InputDeviceEventKind kind;
    InputDeviceHandle device;
    InputDeviceClassification classification;
    string persistentId;
    bool focused;
    ulong lostCount;
    ulong monotonicNanoseconds;
}

/// Physical or injected input event kinds used by providers and virtual devices.
enum InputControlEventKind
{
    keyPressed,
    keyReleased,
    keyRepeated,
    buttonPressed,
    buttonReleased,
    absoluteChanged,
    relativeChanged,
    pointerMoved,
    scrolled,
    contactBegan,
    contactMoved,
    contactEnded,
    contactCancelled,
    gestureBegan,
    gestureUpdated,
    gestureEnded,
    switchChanged,
    modifiersChanged,
    pointerEntered,
    pointerLeft,
}

enum InputActionValueKind
{
    digital,
    scalar,
    vector2,
    relative2,
}

enum InputActionPhase
{
    inactive,
    pressed,
    held,
    repeated,
    released,
    cancelled,
    changed,
}

struct InputActionValue
{
    InputActionValueKind kind = InputActionValueKind.digital;
    bool active;
    double scalar = 0.0;
    double x = 0.0;
    double y = 0.0;

    static InputActionValue makeDigital(bool pressed)
    {
        InputActionValue value;
        value.kind = InputActionValueKind.digital;
        value.active = pressed;
        value.scalar = pressed ? 1.0 : 0.0;
        return value;
    }

    static InputActionValue makeScalar(double amount, bool active = true)
    {
        InputActionValue value;
        value.kind = InputActionValueKind.scalar;
        value.active = active;
        value.scalar = amount;
        return value;
    }

    static InputActionValue makeVector2(double vx, double vy, bool active = true)
    {
        InputActionValue value;
        value.kind = InputActionValueKind.vector2;
        value.active = active;
        value.x = vx;
        value.y = vy;
        value.scalar = vx != 0.0 || vy != 0.0 ? 1.0 : 0.0;
        return value;
    }

    static InputActionValue makeRelative2(double dx, double dy, bool active = true)
    {
        InputActionValue value;
        value.kind = InputActionValueKind.relative2;
        value.active = active;
        value.x = dx;
        value.y = dy;
        value.scalar = dx != 0.0 || dy != 0.0 ? 1.0 : 0.0;
        return value;
    }
}

struct InputActionDefinition
{
    string identifier;
    string displayName;
    string description;
    InputActionValueKind valueKind = InputActionValueKind.digital;
    string contextIdentifier;
    bool globalAction;
    bool allowDuringTextInput;
    bool consumeInput = true;
    bool enabled = true;
    double repeatDelaySeconds = 0.0;
    double repeatIntervalSeconds = 0.0;
}

struct InputActionState
{
    string action;
    string context;
    InputOwnerId owner;
    InputActionValue current;
    InputActionValue previous;
    InputActionPhase phase = InputActionPhase.inactive;
    bool active;
    bool pressed;
    bool released;
    bool repeated;
    bool held;
    bool cancelled;
    double deltaScalar = 0.0;
    double deltaX = 0.0;
    double deltaY = 0.0;
    ulong timestampNanoseconds;
    InputDeviceHandle originatingDevice;
}

enum InputBindingKind
{
    control,
    axis1D,
    composite2D,
    chord,
    gesture,
    touch,
}

enum InputBindingAxis
{
    scalar,
    x,
    y,
    positiveX,
    negativeX,
    positiveY,
    negativeY,
}

enum InputInterpretation
{
    automatic,
    absolute,
    relative,
}

struct InputControlMatch
{
    InputDeviceClassification deviceClass = InputDeviceClassification.unknown;
    string persistentDeviceId;
    InputControlKind controlKind = InputControlKind.key;
    string control;
    uint meaning;
    uint nativeCode;
    bool hasNativeCode;

    bool isEmpty() const
    {
        return control.length == 0 && meaning == 0 && !hasNativeCode;
    }
}

struct InputBindingDefinition
{
    string identifier;
    string action;
    string context;
    InputBindingKind kind = InputBindingKind.control;
    InputControlMatch primary;
    InputControlMatch negative;
    InputControlMatch up;
    InputControlMatch down;
    InputControlMatch left;
    InputControlMatch right;
    InputControlMatch[] chordControls;
    uint requiredModifiers;
    uint forbiddenModifiers;
    InputBindingAxis targetAxis = InputBindingAxis.scalar;
    InputInterpretation interpretation = InputInterpretation.automatic;
    double deadZone = 0.0;
    double sensitivity = 1.0;
    double scale = 1.0;
    bool invert;
    double activationThreshold = 0.5;
    bool repeatEnabled;
    double repeatDelaySeconds = 0.0;
    double repeatIntervalSeconds = 0.0;
    bool normalizeComposite = true;
    bool allowRebind = true;
    string sourceOrigin;
}

struct InputBindingConflict
{
    string context;
    string firstBinding;
    string firstAction;
    string secondBinding;
    string secondAction;
    string control;
    string reason;
}

struct InputContextDefinition
{
    string identifier;
    string displayName;
    string description;
    int priority;
    bool consumesMatchedInputs = true;
    bool blocksLowerContexts;
    bool activeByDefault;
    bool globalContext;
}

/// Game-defined input actions, contexts, and default bindings stored as one structured record.
struct InputDefinitionDocument
{
    string identifier;
    string origin;
    InputContextDefinition[] contexts;
    InputActionDefinition[] actions;
    InputBindingDefinition[] bindings;
}

/// One user-specific binding override stored independently of the installed game database.
struct InputBindingOverride
{
    string bindingIdentifier;
    string action;
    string context;
    bool removed;
    InputBindingDefinition binding;
}

/// Persisted user binding overrides for one game.
struct InputUserPreferences
{
    string gameIdentifier;
    InputBindingOverride[] overrides;
}

/// Lifecycle state of an interactive input binding capture session.
enum InputCaptureState : uint
{
    idle = 0,
    capturing = 1,
    captured = 2,
    cancelled = 3,
    timedOut = 4,
}

/// Configuration for interactively capturing the next keyboard, mouse, or controller input.
struct InputCaptureRequest
{
    string action;
    string context;
    string bindingIdentifier;
    ulong timeoutNanoseconds = 10_000_000_000UL;
    string cancelControl = "key.escape";
    bool allowKeyboard = true;
    bool allowMouse = true;
    bool allowController = true;
    bool captureModifiers = true;
    bool suppressGameplayActions = true;
    double axisThreshold = 0.5;
    bool applyImmediately = false;
}

/// Result and current state of an interactive binding capture session.
struct InputCaptureResult
{
    InputCaptureState state = InputCaptureState.idle;
    string action;
    string context;
    string bindingIdentifier;
    InputControlMatch capturedControl;
    uint modifiers;
    ulong timestampNanoseconds;
    InputStatus applicationStatus;
    InputFailure applicationFailure;
}

enum InputStatus
{
    success,
    invalidDefinition,
    notFound,
    duplicateIdentifier,
    unauthorized,
    conflict,
    unavailable,
    unsupported,
    failed,
}

struct InputFailure
{
    InputStatus status = InputStatus.success;
    string subject;
    string reason;

    string describe() const
    {
        string text = "input";
        if (subject.length != 0)
            text ~= " '" ~ subject ~ "'";
        if (reason.length != 0)
            return text ~ ": " ~ reason;
        return text ~ ": " ~ to!string(status);
    }
}

/// Reads structured input definitions from a storage provider (implemented by Wardrobe).
interface InputDefinitionProvider
{
    bool inputDefinitionExists(string identifier);
    bool loadInputDefinition(string identifier, out InputDefinitionDocument definition, out string error);
    bool listInputDefinitions(out string[] identifiers, out string error);
}

/// Reads and writes user-specific input binding preferences independently of installed game content.
interface InputUserPreferenceStore
{
    bool loadInputUserPreferences(string gameIdentifier, out InputUserPreferences preferences, out string error);
    bool saveInputUserPreferences(const InputUserPreferences preferences, out string error);
}

/// Receives action and device notifications directly from an `InputCapability` provider.
interface InputListener
{
    void onInputAction(const InputActionState state);
    void onInputDevice(const InputDeviceEvent event);
}

/// Validates an input definition document before registration or persistence.
InputStatus validateInputDefinition(const InputDefinitionDocument definition, out InputFailure failure)
{
    if (definition.identifier.length == 0)
    {
        failure = InputFailure(InputStatus.invalidDefinition, "", "input definition requires an identifier");
        return failure.status;
    }
    bool[string] contexts;
    foreach (ctx; definition.contexts)
    {
        if (ctx.identifier.length == 0)
        {
            failure = InputFailure(InputStatus.invalidDefinition, definition.identifier,
                "context requires an identifier");
            return failure.status;
        }
        if ((ctx.identifier in contexts) !is null)
        {
            failure = InputFailure(InputStatus.duplicateIdentifier, ctx.identifier,
                "duplicate context identifier");
            return failure.status;
        }
        contexts[ctx.identifier] = true;
    }
    bool[string] actions;
    foreach (action; definition.actions)
    {
        if (action.identifier.length == 0)
        {
            failure = InputFailure(InputStatus.invalidDefinition, definition.identifier,
                "action requires an identifier");
            return failure.status;
        }
        if ((action.identifier in actions) !is null)
        {
            failure = InputFailure(InputStatus.duplicateIdentifier, action.identifier,
                "duplicate action identifier");
            return failure.status;
        }
        if (!isFinite(action.repeatDelaySeconds) || !isFinite(action.repeatIntervalSeconds) ||
            action.repeatDelaySeconds < 0.0 || action.repeatIntervalSeconds < 0.0)
        {
            failure = InputFailure(InputStatus.invalidDefinition, action.identifier,
                "repeat timings must be finite and non-negative");
            return failure.status;
        }
        actions[action.identifier] = true;
    }
    bool[string] bindingIds;
    foreach (binding; definition.bindings)
    {
        InputStatus st = validateInputBinding(binding, failure);
        if (st != InputStatus.success)
            return st;
        if (binding.identifier.length != 0)
        {
            if ((binding.identifier in bindingIds) !is null)
            {
                failure = InputFailure(InputStatus.duplicateIdentifier, binding.identifier,
                    "duplicate binding identifier");
                return failure.status;
            }
            bindingIds[binding.identifier] = true;
        }
    }
    return InputStatus.success;
}

InputStatus validateInputBinding(const InputBindingDefinition binding, out InputFailure failure)
{
    if (binding.action.length == 0)
    {
        failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
            "binding requires a target action");
        return failure.status;
    }
    foreach (number; [binding.deadZone, binding.sensitivity, binding.scale,
        binding.activationThreshold, binding.repeatDelaySeconds, binding.repeatIntervalSeconds])
    {
        if (!isFinite(number))
        {
            failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
                "binding numeric parameters must be finite");
            return failure.status;
        }
    }
    if (binding.deadZone < 0.0 || binding.deadZone >= 1.0)
    {
        failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
            "deadZone must be in [0, 1)");
        return failure.status;
    }
    if (binding.activationThreshold < 0.0 || binding.activationThreshold > 1.0)
    {
        failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
            "activationThreshold must be in [0, 1]");
        return failure.status;
    }
    if (binding.repeatDelaySeconds < 0.0 || binding.repeatIntervalSeconds < 0.0)
    {
        failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
            "repeat timings must be non-negative");
        return failure.status;
    }
    final switch (binding.kind)
    {
    case InputBindingKind.control:
    case InputBindingKind.gesture:
    case InputBindingKind.touch:
        if (binding.primary.isEmpty())
        {
            failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
                "binding requires a primary control match");
            return failure.status;
        }
        break;
    case InputBindingKind.axis1D:
        if (binding.primary.isEmpty() || binding.negative.isEmpty())
        {
            failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
                "1D directional binding requires both primary (positive) and negative matches");
            return failure.status;
        }
        break;
    case InputBindingKind.composite2D:
        if (binding.up.isEmpty() && binding.down.isEmpty() &&
            binding.left.isEmpty() && binding.right.isEmpty())
        {
            failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
                "composite 2D binding requires at least one directional match");
            return failure.status;
        }
        break;
    case InputBindingKind.chord:
        if (binding.chordControls.length < 2)
        {
            failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
                "chord binding requires at least two controls");
            return failure.status;
        }
        foreach (part; binding.chordControls)
        {
            if (part.isEmpty())
            {
                failure = InputFailure(InputStatus.invalidDefinition, binding.identifier,
                    "chord controls must not be empty");
                return failure.status;
            }
        }
        break;
    }
    return InputStatus.success;
}

/// Maps standard Linux evdev / Sulfur control codes into portable game-facing logical control names.
string canonicalControlName(InputDeviceClassification deviceClass, InputControlKind kind,
    uint meaning, uint nativeCode)
{
    const uint code = meaning != 0 ? meaning : nativeCode;
    if (kind == InputControlKind.key)
    {
        switch (code)
        {
        case 1: return "key.escape";
        case 2: return "key.1";
        case 3: return "key.2";
        case 4: return "key.3";
        case 5: return "key.4";
        case 6: return "key.5";
        case 7: return "key.6";
        case 8: return "key.7";
        case 9: return "key.8";
        case 10: return "key.9";
        case 11: return "key.0";
        case 14: return "key.backspace";
        case 15: return "key.tab";
        case 16: return "key.q";
        case 17: return "key.w";
        case 18: return "key.e";
        case 19: return "key.r";
        case 20: return "key.t";
        case 21: return "key.y";
        case 22: return "key.u";
        case 23: return "key.i";
        case 24: return "key.o";
        case 25: return "key.p";
        case 28: return "key.enter";
        case 29: return "key.left_ctrl";
        case 30: return "key.a";
        case 31: return "key.s";
        case 32: return "key.d";
        case 33: return "key.f";
        case 34: return "key.g";
        case 35: return "key.h";
        case 36: return "key.j";
        case 37: return "key.k";
        case 38: return "key.l";
        case 42: return "key.left_shift";
        case 44: return "key.z";
        case 45: return "key.x";
        case 46: return "key.c";
        case 47: return "key.v";
        case 48: return "key.b";
        case 49: return "key.n";
        case 50: return "key.m";
        case 54: return "key.right_shift";
        case 56: return "key.left_alt";
        case 57: return "key.space";
        case 59: return "key.f1";
        case 60: return "key.f2";
        case 61: return "key.f3";
        case 62: return "key.f4";
        case 63: return "key.f5";
        case 64: return "key.f6";
        case 65: return "key.f7";
        case 66: return "key.f8";
        case 67: return "key.f9";
        case 68: return "key.f10";
        case 87: return "key.f11";
        case 88: return "key.f12";
        case 97: return "key.right_ctrl";
        case 100: return "key.right_alt";
        case 102: return "key.home";
        case 103: return "key.up";
        case 104: return "key.page_up";
        case 105: return "key.left";
        case 106: return "key.right";
        case 107: return "key.end";
        case 108: return "key.down";
        case 109: return "key.page_down";
        case 111: return "key.delete";
        default: return "key." ~ to!string(code);
        }
    }
    if (kind == InputControlKind.button)
    {
        if (deviceClass == InputDeviceClassification.pointer)
        {
            switch (code)
            {
            case 272: return "mouse.left";
            case 273: return "mouse.right";
            case 274: return "mouse.middle";
            case 275: return "mouse.side";
            case 276: return "mouse.extra";
            default: return "mouse.button_" ~ to!string(code);
            }
        }
        if (deviceClass == InputDeviceClassification.controller)
        {
            switch (code)
            {
            case 304: return "controller.south";
            case 305: return "controller.east";
            case 307: return "controller.north";
            case 308: return "controller.west";
            case 310: return "controller.left_bumper";
            case 311: return "controller.right_bumper";
            case 314: return "controller.select";
            case 315: return "controller.start";
            case 316: return "controller.mode";
            case 317: return "controller.left_stick";
            case 318: return "controller.right_stick";
            case 544: return "controller.dpad_up";
            case 545: return "controller.dpad_down";
            case 546: return "controller.dpad_left";
            case 547: return "controller.dpad_right";
            default: return "controller.button_" ~ to!string(code);
            }
        }
        return "button." ~ to!string(code);
    }
    if (kind == InputControlKind.relativeAxis)
    {
        if (code == 0) return "pointer.delta_x";
        if (code == 1) return "pointer.delta_y";
        if (code == 6) return "scroll.horizontal";
        if (code == 8) return "scroll.vertical";
        return "relative." ~ to!string(code);
    }
    if (kind == InputControlKind.absoluteAxis)
    {
        if (deviceClass == InputDeviceClassification.controller)
        {
            switch (code)
            {
            case 0: return "controller.left_x";
            case 1: return "controller.left_y";
            case 3: return "controller.right_x";
            case 4: return "controller.right_y";
            default: return "controller.axis_" ~ to!string(code);
            }
        }
        return "axis." ~ to!string(code);
    }
    if (kind == InputControlKind.trigger)
    {
        if (code == 2 || code == 0) return "controller.left_trigger";
        if (code == 5 || code == 1) return "controller.right_trigger";
        return "trigger." ~ to!string(code);
    }
    if (kind == InputControlKind.hat)
        return "hat." ~ to!string(code);
    if (kind == InputControlKind.pressure)
        return "tablet.pressure";
    if (kind == InputControlKind.tilt)
        return code == 1 ? "tablet.tilt_y" : "tablet.tilt_x";
    if (kind == InputControlKind.rotation)
        return "tablet.rotation";
    if (kind == InputControlKind.distance)
        return "tablet.distance";
    if (kind == InputControlKind.proximity)
        return "tablet.proximity";
    if (kind == InputControlKind.contact)
        return "touch.contact";
    if (kind == InputControlKind.switchControl)
        return "switch." ~ to!string(code);
    return "control." ~ to!string(code);
}

/// Resolves a portable logical control name into its canonical code if known (0 if custom).
uint canonicalControlCode(string name)
{
    string lower;
    foreach (char c; name)
        lower ~= cast(char) toLower(c);
    switch (lower)
    {
    case "key.escape": return 1;
    case "key.1": return 2;
    case "key.2": return 3;
    case "key.3": return 4;
    case "key.4": return 5;
    case "key.5": return 6;
    case "key.6": return 7;
    case "key.7": return 8;
    case "key.8": return 9;
    case "key.9": return 10;
    case "key.0": return 11;
    case "key.backspace": return 14;
    case "key.tab": return 15;
    case "key.q": return 16;
    case "key.w": return 17;
    case "key.e": return 18;
    case "key.r": return 19;
    case "key.t": return 20;
    case "key.y": return 21;
    case "key.u": return 22;
    case "key.i": return 23;
    case "key.o": return 24;
    case "key.p": return 25;
    case "key.enter": return 28;
    case "key.left_ctrl": return 29;
    case "key.a": return 30;
    case "key.s": return 31;
    case "key.d": return 32;
    case "key.f": return 33;
    case "key.g": return 34;
    case "key.h": return 35;
    case "key.j": return 36;
    case "key.k": return 37;
    case "key.l": return 38;
    case "key.left_shift": return 42;
    case "key.z": return 44;
    case "key.x": return 45;
    case "key.c": return 46;
    case "key.v": return 47;
    case "key.b": return 48;
    case "key.n": return 49;
    case "key.m": return 50;
    case "key.right_shift": return 54;
    case "key.left_alt": return 56;
    case "key.space": return 57;
    case "key.f1": return 59;
    case "key.f2": return 60;
    case "key.f3": return 61;
    case "key.f4": return 62;
    case "key.f5": return 63;
    case "key.f6": return 64;
    case "key.f7": return 65;
    case "key.f8": return 66;
    case "key.f9": return 67;
    case "key.f10": return 68;
    case "key.f11": return 87;
    case "key.f12": return 88;
    case "key.right_ctrl": return 97;
    case "key.right_alt": return 100;
    case "key.home": return 102;
    case "key.up": return 103;
    case "key.page_up": return 104;
    case "key.left": return 105;
    case "key.right": return 106;
    case "key.end": return 107;
    case "key.down": return 108;
    case "key.page_down": return 109;
    case "key.delete": return 111;
    case "mouse.left": return 272;
    case "mouse.right": return 273;
    case "mouse.middle": return 274;
    case "mouse.side": return 275;
    case "mouse.extra": return 276;
    case "controller.south": return 304;
    case "controller.east": return 305;
    case "controller.north": return 307;
    case "controller.west": return 308;
    case "controller.left_bumper": return 310;
    case "controller.right_bumper": return 311;
    case "controller.select": return 314;
    case "controller.start": return 315;
    case "controller.mode": return 316;
    case "controller.left_stick": return 317;
    case "controller.right_stick": return 318;
    case "controller.dpad_up": return 544;
    case "controller.dpad_down": return 545;
    case "controller.dpad_left": return 546;
    case "controller.dpad_right": return 547;
    case "controller.left_x": return 0;
    case "controller.left_y": return 1;
    case "controller.right_x": return 3;
    case "controller.right_y": return 4;
    case "controller.left_trigger": return 2;
    case "controller.right_trigger": return 5;
    case "pointer.delta_x": return 0;
    case "pointer.delta_y": return 1;
    case "scroll.horizontal": return 6;
    case "scroll.vertical": return 8;
    default: return 0;
    }
}

/// Library-neutral input capability covering device discovery, control state, game-defined
/// actions, bindings, contexts, preferences, timing, and virtual/application-provided input.
interface InputContextStatus
{
    bool isContextSuppressed(string identifier, InputOwnerId owner);
    ulong contextRevision(string identifier, InputOwnerId owner);
}

interface InputCapability
{
    // Device & control discovery
    InputDeviceInfo[] devices();
    bool deviceInfo(InputDeviceHandle device, out InputDeviceInfo info);
    InputControlInfo[] deviceControls(InputDeviceHandle device);
    bool controlState(InputDeviceHandle device, size_t controlIndex, out double value);
    bool deviceFocus(InputDeviceHandle device, out bool focused);
    InputContactState[] deviceContacts(InputDeviceHandle device);
    InputSyncDiagnostics diagnostics();

    // Virtual / application-provided input devices
    InputStatus registerVirtualDevice(const InputDeviceInfo info, const InputControlInfo[] controls,
        out InputDeviceHandle handle);
    InputStatus unregisterVirtualDevice(InputDeviceHandle handle);
    InputStatus injectControlEvent(InputDeviceHandle device, size_t controlIndex,
        InputControlEventKind kind, double value = 0.0, double x = 0.0, double y = 0.0,
        uint modifiers = 0, ulong contactId = 0, ulong timestampNanoseconds = 0);
    InputStatus injectFocusEvent(InputDeviceHandle device, bool focused, ulong timestampNanoseconds = 0);
    InputStatus injectTextEvent(bool preedit, string text, size_t caret = 0,
        size_t selectionStart = 0, size_t selectionEnd = 0,
        size_t deleteBefore = 0, size_t deleteAfter = 0);

    // Ownership
    void setDeviceOwner(InputDeviceHandle device, InputOwnerId owner);
    InputOwnerId deviceOwner(InputDeviceHandle device);
    void setDomainOwner(string domainIdentifier, InputOwnerId owner);
    InputOwnerId domainOwner(string domainIdentifier);

    // Definitions, contexts, actions, bindings
    InputStatus loadDefinition(const InputDefinitionDocument definition, out InputFailure failure);
    InputStatus loadDefinitionResource(string resourceIdentifier, out InputFailure failure);
    InputStatus registerContext(const InputContextDefinition context, out InputFailure failure);
    InputStatus registerAction(const InputActionDefinition action, out InputFailure failure);
    InputStatus registerBinding(const InputBindingDefinition binding, out InputFailure failure);

    InputContextDefinition[] contexts();
    InputActionDefinition[] actions();
    InputBindingDefinition[] bindings(string actionIdentifier = null);

    InputStatus activateContext(string contextIdentifier, InputOwnerId owner = InputOwnerId.init);
    InputStatus deactivateContext(string contextIdentifier, InputOwnerId owner = InputOwnerId.init);
    bool isContextActive(string contextIdentifier, InputOwnerId owner = InputOwnerId.init);
    string[] activeContexts(InputOwnerId owner = InputOwnerId.init);
    InputStatus setContextPriority(string contextIdentifier, int priority);
    InputStatus suppressContext(string contextIdentifier, bool suppressed, InputOwnerId owner = InputOwnerId.init);

    InputStatus setActionEnabled(string actionIdentifier, bool enabled);
    bool isActionEnabled(string actionIdentifier);

    // Rebinding, conflicts, preferences
    InputStatus setBindingOverride(const InputBindingOverride overrideEntry, out InputFailure failure);
    InputStatus restoreDefaultBindings(string actionIdentifier = null);
    InputBindingConflict[] detectBindingConflicts(string contextIdentifier = null);
    InputUserPreferences exportUserPreferences(string gameIdentifier);
    InputStatus applyUserPreferences(const InputUserPreferences preferences, out InputFailure failure);
    void setUserPreferenceStore(InputUserPreferenceStore store, string gameIdentifier);
    InputStatus saveUserPreferences(out InputFailure failure);

    // Interactive binding capture (keyboard, mouse, controller)
    InputStatus beginBindingCapture(const InputCaptureRequest request, out InputFailure failure);
    void cancelBindingCapture();
    InputCaptureResult bindingCaptureState();

    // Action state queries (immediate and domain-step-latched)
    bool actionState(string actionIdentifier, out InputActionState state,
        InputOwnerId owner = InputOwnerId.init);
    bool domainActionState(ulong domainId, string actionIdentifier, out InputActionState state,
        InputOwnerId owner = InputOwnerId.init);

    // Programmatic / UI-generated gameplay actions
    InputStatus triggerAction(string actionIdentifier, InputActionValue value,
        InputOwnerId owner = InputOwnerId.init, ulong timestampNanoseconds = 0);

    // UI/Text coordination hints & reconciliation
    void setTextEntryActive(bool active);
    bool isTextEntryActive();
    void setModalBlockingActive(bool active);
    bool isModalBlockingActive();
    void reconcileAllState();

    // Listeners
    void addListener(InputListener listener);
    void removeListener(InputListener listener);
}
