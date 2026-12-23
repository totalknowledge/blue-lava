// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.context_test;

import bluelava.core.context;
import bluelava.core.modules;
import bluelava.sulfur.native;
import std.conv : to;

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.render_on_demand = true;

    EngineContext first = EngineContext.create(config);
    assert(first !is null);
    assert(first.state() == sulfur_runtime_state.SULFUR_RUNTIME_CREATED);
    assert(first.isOwnerThread());

    EngineContext second = EngineContext.create(config);
    assert(second !is null);
    assert(first.id() != second.id());

    assert(first.initialize() == SULFUR_STATUS_SUCCESS);
    assert(first.state() == sulfur_runtime_state.SULFUR_RUNTIME_RUNNING);

    static ulong tickHookCount;
    extern(C) static sulfur_status tickHook(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* nativeContext, void* user)
    {
        assert(runtime !is null);
        assert(nativeContext !is null);
        assert(user is null);
        ++tickHookCount;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_runtime_hook hook;
    assert(first.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 0,
        &tickHook, null, &hook) == SULFUR_STATUS_SUCCESS);
    assert(first.tick() == SULFUR_STATUS_SUCCESS);
    assert(tickHookCount == 1);

    static ulong eventCount;
    static struct TestEvent
    {
        ulong value;
    }

    static TestEvent payload = {42};
    static sulfur_event_type eventType = sulfur_event_type(TestEvent.sizeof,
        null, null, null, null);

    extern(C) static sulfur_event_flow eventHandler(const(void)* rawPayload,
        void* user)
    {
        assert(user is null);
        const(TestEvent)* event = cast(const(TestEvent)*) rawPayload;
        assert(event.value == 42);
        ++eventCount;
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    sulfur_event_subscription subscription;
    assert(first.registerEvent(&eventType, 0, &eventHandler, null,
        &subscription) == SULFUR_STATUS_SUCCESS);
    assert(first.emitEvent(&eventType, &payload) == SULFUR_STATUS_SUCCESS);
    assert(eventCount == 1);

    foreach (i; 0 .. 192)
    {
        assert(first.enqueueEvent(&eventType, &payload) == SULFUR_STATUS_SUCCESS);
    }
    assert(first.tick() == SULFUR_STATUS_SUCCESS);
    assert(eventCount == 193);

    assert(first.requestStop() == SULFUR_STATUS_SUCCESS);
    assert(first.shutdown() == SULFUR_STATUS_SUCCESS);
    assert(first.state() == sulfur_runtime_state.SULFUR_RUNTIME_STOPPED);

    first.destroy();
    first.destroy();
    second.destroy();
}

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;

    foreach (iteration; 0 .. 10)
    {
        EngineContext context = EngineContext.create(config);
        assert(context !is null);
        assert(context.initialize() == SULFUR_STATUS_SUCCESS);
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
        assert(context.shutdown() == SULFUR_STATUS_SUCCESS);
        context.destroy();
    }
}

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;

    EngineContext first = EngineContext.create(config);
    EngineContext second = EngineContext.create(config);
    assert(first !is null);
    assert(second !is null);
    assert(first.modules() !is second.modules());
    assert(first.modules().count() == 0);
    assert(second.modules().count() == 0);

    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.context";
    descriptor.displayName = "Context Module";
    descriptor.description = "A module registered only in the first context";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.providedCapabilities = ["context-test"];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.factory = &noOpModuleFactory;

    assert(first.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(first.modules().count() == 1);
    assert(second.modules().count() == 0);

    first.destroy();
    second.destroy();
}

private struct BatchProbe
{
    struct Value
    {
        int number;
        ubyte[256] padding;
    }

    __gshared sulfur_event_type batched = sulfur_event_type(Value.sizeof, null, null, null, null);
    __gshared sulfur_event_type native = sulfur_event_type(Value.sizeof, null, null, null, null);

    EngineContext context;
    string log;
    int stopAt = -1;
    EventBatchSubscription removable;

    extern(C) static sulfur_event_flow first(const(void)* payload, void* user)
    {
        auto probe = cast(BatchProbe*) user;
        const number = (cast(const(Value)*) payload).number;
        probe.log ~= "a" ~ number.to!string ~ " ";
        if (number == 7)
            assert(probe.context.unregisterBatchedEvent(probe.removable) == SULFUR_STATUS_SUCCESS);
        return number == probe.stopAt ? SULFUR_EVENT_STOP : SULFUR_EVENT_CONTINUE;
    }

    extern(C) static sulfur_event_flow second(const(void)* payload, void* user)
    {
        (cast(BatchProbe*) user).log ~= "b" ~ (cast(const(Value)*) payload).number.to!string ~ " ";
        return SULFUR_EVENT_CONTINUE;
    }

    extern(C) static sulfur_event_flow other(const(void)* payload, void* user)
    {
        (cast(BatchProbe*) user).log ~= "n" ~ (cast(const(Value)*) payload).number.to!string ~ " ";
        return SULFUR_EVENT_CONTINUE;
    }

    void enqueue(sulfur_event_type* type, int number)
    {
        auto value = Value(number);
        assert(context.enqueueEvent(type, &value) == SULFUR_STATUS_SUCCESS);
    }
}

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    scope (exit) context.destroy();
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);

    auto probe = new BatchProbe;
    probe.context = context;
    EventBatchSubscription first;
    sulfur_event_subscription native;
    assert(context.registerBatchedEvent(&BatchProbe.batched, 0, &BatchProbe.second, probe, &probe.removable) ==
        SULFUR_STATUS_SUCCESS);
    assert(context.registerBatchedEvent(&BatchProbe.batched, 10, &BatchProbe.first, probe, &first) ==
        SULFUR_STATUS_SUCCESS);
    assert(context.registerEvent(&BatchProbe.native, 0, &BatchProbe.other, probe, &native) ==
        SULFUR_STATUS_SUCCESS);

    probe.stopAt = 2;
    probe.enqueue(&BatchProbe.batched, 1);
    probe.enqueue(&BatchProbe.native, 5);
    probe.enqueue(&BatchProbe.batched, 2);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(probe.log == "a1 b1 n5 a2 ", probe.log);

    probe.log = null;
    auto value = BatchProbe.Value(3);
    assert(context.emitEvent(&BatchProbe.batched, &value) == SULFUR_STATUS_SUCCESS);
    assert(probe.log == "a3 b3 ", probe.log);

    // The payloads exceed the batch's first payload buffer, so the drain continues in a larger one.
    probe.log = null;
    string expected;
    foreach (number; 10 .. 510)
    {
        probe.enqueue(&BatchProbe.native, number);
        expected ~= "n" ~ number.to!string ~ " ";
    }
    size_t dispatched;
    assert(context.dispatchEvents(size_t.max, &dispatched) == SULFUR_STATUS_SUCCESS);
    assert(dispatched == 500 && probe.log == expected);

    foreach (number; 0 .. 70)
        probe.enqueue(&BatchProbe.native, number);
    assert(context.dispatchEvents(0, &dispatched) == SULFUR_STATUS_SUCCESS);
    assert(dispatched == 64);
    assert(context.dispatchEvents(0, &dispatched) == SULFUR_STATUS_SUCCESS);
    assert(dispatched == 6);

    // A handler removed while an event is delivered does not receive it.
    probe.log = null;
    probe.enqueue(&BatchProbe.batched, 7);
    probe.enqueue(&BatchProbe.batched, 8);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(probe.log == "a7 a8 ", probe.log);

    assert(context.unregisterBatchedEvent(first) == SULFUR_STATUS_SUCCESS);
    assert(context.unregisterBatchedEvent(first) == SULFUR_STATUS_INVALID_ARGUMENT);
    probe.log = null;
    probe.enqueue(&BatchProbe.batched, 9);
    assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(probe.log.length == 0);
}
