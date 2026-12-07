// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.events;

import bluelava.modules.input.api;
import bluelava.sulfur.native;

/// Fixed-size Sulfur event payload emitted whenever a game-defined action changes state.
struct InputActionEventPayload
{
    ulong contextIdentifier;
    char[128] actionBuffer = 0;
    size_t actionLength;
    char[128] contextBuffer = 0;
    size_t contextLength;
    ulong owner;
    ulong device;
    InputActionValueKind valueKind;
    InputActionPhase phase;
    bool active;
    bool previousActive;
    bool pressed;
    bool released;
    bool repeated;
    bool held;
    bool cancelled;
    double scalar = 0.0;
    double previousScalar = 0.0;
    double x = 0.0;
    double y = 0.0;
    double previousX = 0.0;
    double previousY = 0.0;
    double deltaScalar = 0.0;
    double deltaX = 0.0;
    double deltaY = 0.0;
    ulong timestampNanoseconds;

    string actionName() const
    {
        const size_t len = actionLength <= actionBuffer.length ? actionLength : actionBuffer.length;
        return cast(string) actionBuffer[0 .. len].idup;
    }

    string contextName() const
    {
        const size_t len = contextLength <= contextBuffer.length ? contextLength : contextBuffer.length;
        return cast(string) contextBuffer[0 .. len].idup;
    }

    static InputActionEventPayload fromState(ulong contextId, const InputActionState state)
    {
        InputActionEventPayload payload;
        payload.contextIdentifier = contextId;
        payload.actionLength = state.action.length < payload.actionBuffer.length
            ? state.action.length : payload.actionBuffer.length;
        if (payload.actionLength != 0)
            payload.actionBuffer[0 .. payload.actionLength] = state.action[0 .. payload.actionLength];
        payload.contextLength = state.context.length < payload.contextBuffer.length
            ? state.context.length : payload.contextBuffer.length;
        if (payload.contextLength != 0)
            payload.contextBuffer[0 .. payload.contextLength] = state.context[0 .. payload.contextLength];
        payload.owner = state.owner.value;
        payload.device = state.originatingDevice.value;
        payload.valueKind = state.current.kind;
        payload.phase = state.phase;
        payload.active = state.active;
        payload.previousActive = state.previous.active;
        payload.pressed = state.pressed;
        payload.released = state.released;
        payload.repeated = state.repeated;
        payload.held = state.held;
        payload.cancelled = state.cancelled;
        payload.scalar = state.current.scalar;
        payload.previousScalar = state.previous.scalar;
        payload.x = state.current.x;
        payload.y = state.current.y;
        payload.previousX = state.previous.x;
        payload.previousY = state.previous.y;
        payload.deltaScalar = state.deltaScalar;
        payload.deltaX = state.deltaX;
        payload.deltaY = state.deltaY;
        payload.timestampNanoseconds = state.timestampNanoseconds;
        return payload;
    }
}

/// Fixed-size Sulfur event payload emitted for input device connection, capability, focus, and sync events.
struct InputDeviceEventPayload
{
    ulong contextIdentifier;
    InputDeviceEventKind kind;
    ulong device;
    InputDeviceClassification classification;
    char[128] persistentIdBuffer = 0;
    size_t persistentIdLength;
    bool focused;
    ulong lostCount;
    ulong monotonicNanoseconds;

    string persistentId() const
    {
        const size_t len = persistentIdLength <= persistentIdBuffer.length
            ? persistentIdLength : persistentIdBuffer.length;
        return cast(string) persistentIdBuffer[0 .. len].idup;
    }

    static InputDeviceEventPayload fromEvent(ulong contextId, const InputDeviceEvent event)
    {
        InputDeviceEventPayload payload;
        payload.contextIdentifier = contextId;
        payload.kind = event.kind;
        payload.device = event.device.value;
        payload.classification = event.classification;
        payload.persistentIdLength = event.persistentId.length < payload.persistentIdBuffer.length
            ? event.persistentId.length : payload.persistentIdBuffer.length;
        if (payload.persistentIdLength != 0)
            payload.persistentIdBuffer[0 .. payload.persistentIdLength] =
                event.persistentId[0 .. payload.persistentIdLength];
        payload.focused = event.focused;
        payload.lostCount = event.lostCount;
        payload.monotonicNanoseconds = event.monotonicNanoseconds;
        return payload;
    }
}

__gshared sulfur_event_type inputActionEventType = sulfur_event_type(InputActionEventPayload.sizeof, null, null, null, null);
__gshared sulfur_event_type inputDeviceEventType = sulfur_event_type(InputDeviceEventPayload.sizeof, null, null, null, null);
