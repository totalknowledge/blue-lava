// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.context_test;

import bluelava.core.context;
import bluelava.core.modules;
import bluelava.sulfur.native;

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
