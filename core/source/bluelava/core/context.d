// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.context;

public import bluelava.sulfur.native;
public import bluelava.core.modules;
public import bluelava.core.types;
public import bluelava.core.type_registry;
public import bluelava.core.domain;
public import bluelava.core.domain_manager;
public import bluelava.core.resource;

/// Execution mode for an independent engine context.
enum EngineExecutionMode
{
    continuous,
    fixedRate,
    eventDriven,
    manual,
}

/// Configuration for an engine context. Spatial dimensions and units are
/// intentionally omitted; those belong to later domain or spatial contexts.
struct EngineConfig
{
    EngineExecutionMode mode = EngineExecutionMode.manual;
    ulong fixedDeltaNanoseconds;
    ulong tickIntervalNanoseconds;
    ulong frameIntervalNanoseconds;
    ulong maximumElapsedNanoseconds;
    uint maximumFixedUpdates;
    bool renderOnDemand;
}

/// Reusable Blue Lava engine context that owns exactly one Sulfur Runtime.
final class EngineContext
{
    private sulfurRuntime* nativeRuntime;
    private bool initialized;
    private ModuleRegistry moduleRegistry;
    private TypeRegistry typeRegistry;
    private DomainManager domainManager;
    private ResourceProviderRegistry resourceProviders;
    private bool destroyed;

    /// Creates a native Sulfur Runtime for this context.
    /// Sulfur Runtime creates its own headless event context and event loop.
    static EngineContext create(const EngineConfig config = EngineConfig.init)
    {
        sulfurRuntimeConfig nativeConfig;
        nativeConfig.mode = cast(sulfurRuntimeMode) config.mode;
        nativeConfig.fixedDeltaNs = config.fixedDeltaNanoseconds;
        nativeConfig.tickIntervalNs = config.tickIntervalNanoseconds;
        nativeConfig.frameIntervalNs = config.frameIntervalNanoseconds;
        nativeConfig.maxElapsedNs = config.maximumElapsedNanoseconds;
        nativeConfig.maxFixedUpdates = config.maximumFixedUpdates;
        nativeConfig.renderOnDemand = config.renderOnDemand;

        sulfurRuntime* runtime;
        sulfurStatus status = sulfur_runtime_create(&nativeConfig, &runtime);
        if (status != sulfurStatusSuccess)
        {
            return null;
        }

        return new EngineContext(runtime);
    }

    private this(sulfurRuntime* runtime)
    {
        nativeRuntime = runtime;
        moduleRegistry = new ModuleRegistry();
        typeRegistry = new TypeRegistry();
        domainManager = new DomainManager(moduleRegistry, nativeRuntime);
        resourceProviders = new ResourceProviderRegistry();
    }

    /// Returns this context's independent module descriptor registry.
    ModuleRegistry modules()
    {
        return moduleRegistry;
    }

    /// Returns this context's independent type descriptor registry.
    TypeRegistry types()
    {
        return typeRegistry;
    }

    /// Returns this context's independent domain registry.
    DomainManager domains()
    {
        return domainManager;
    }

    /// Returns this context's independent resource provider registry.
    ResourceProviderRegistry resources()
    {
        return resourceProviders;
    }

    ~this()
    {
        destroy();
    }

    /// Initializes Sulfur runtime phases and starts the context lifecycle.
    sulfurStatus initialize()
    {
        if (destroyed || nativeRuntime is null || initialized)
        {
            return sulfurStatusInvalidArgument;
        }

        sulfurStatus status = sulfur_runtime_initialize(nativeRuntime);
        if (status == sulfurStatusSuccess)
        {
            initialized = true;
        }
        return status;
    }

    /// Executes one runtime tick. Valid for every execution mode.
    sulfurStatus tick()
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }
        return sulfur_runtime_tick(nativeRuntime);
    }

    /// Runs Sulfur Runtime for continuous, fixed-rate or event-driven modes.
    sulfurStatus run()
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }
        return sulfur_runtime_run(nativeRuntime);
    }

    /// Registers a handler for a native Sulfur event type.
    sulfurStatus registerEvent(const(sulfurEventType)* eventType,
        int priority, sulfurEventHandlerFn handler, void* user,
        sulfurEventSubscription* subscription)
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }

        sulfurEventContext* events;
        sulfurStatus status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != sulfurStatusSuccess)
        {
            return status;
        }
        return sulfur_event_on(events, eventType, priority, handler, user,
            subscription);
    }

    /// Emits an event through the context's native Sulfur event context.
    sulfurStatus emitEvent(const(sulfurEventType)* eventType,
        const(void)* payload)
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }

        sulfurEventContext* events;
        sulfurStatus status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != sulfurStatusSuccess)
        {
            return status;
        }
        return sulfur_event_emit(events, eventType, payload);
    }

    /// Dispatches pending events owned by the native runtime event context.
    sulfurStatus dispatchEvents(size_t limit = 0, size_t* dispatched = null)
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }

        sulfurEventContext* events;
        sulfurStatus status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != sulfurStatusSuccess)
        {
            return status;
        }
        return sulfur_event_dispatch(events, limit, dispatched);
    }

    /// Requests a cooperative runtime stop.
    sulfurStatus requestStop()
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }
        return sulfur_runtime_request_stop(nativeRuntime);
    }

    /// Runs Sulfur shutdown phases and returns to stopped state.
    sulfurStatus shutdown()
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }

        sulfurRuntimeState nativeState = sulfur_runtime_get_state(nativeRuntime);
        sulfurStatus status;
        if (nativeState == sulfurRuntimeState.sulfurRuntimeCreated ||
            nativeState == sulfurRuntimeState.sulfurRuntimeStopped)
        {
            status = sulfurStatusSuccess;
        }
        else
        {
            status = sulfur_runtime_shutdown(nativeRuntime);
        }
        initialized = false;
        return status;
    }

    /// Returns Sulfur's native runtime state.
    sulfurRuntimeState state()
    {
        return nativeRuntime is null
            ? sulfurRuntimeState.sulfurRuntimeStopped
            : sulfur_runtime_get_state(nativeRuntime);
    }

    /// Destroys the owned Sulfur Runtime and any resources it owns.
    void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;

        if (domainManager !is null)
        {
            domainManager.destroyAll();
        }
        if (resourceProviders !is null)
        {
            resourceProviders.destroy();
            resourceProviders = null;
        }
        if (nativeRuntime !is null)
        {
            if (initialized && state() != sulfurRuntimeState.sulfurRuntimeStopped)
            {
                (cast(void) sulfur_runtime_shutdown(nativeRuntime));
            }
            sulfur_runtime_destroy(nativeRuntime);
            nativeRuntime = null;
            initialized = false;
        }
    }

    /// Registers a native callback at a Sulfur runtime phase.
    sulfurStatus registerRuntimeHook(sulfurRuntimePhase phase, int priority,
        sulfurRuntimeHookFn callback, void* user, sulfurRuntimeHook* hook)
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }
        return sulfur_runtime_hook_add(nativeRuntime, phase, priority,
            callback, user, hook);
    }

    /// Requests a Sulfur on-demand render eligibility in the current or next tick.
    sulfurStatus requestRender()
    {
        if (nativeRuntime is null)
        {
            return sulfurStatusInvalidArgument;
        }
        return sulfur_runtime_request_render(nativeRuntime);
    }
}

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.renderOnDemand = true;

    EngineContext first = EngineContext.create(config);
    assert(first !is null);
    assert(first.state() == sulfurRuntimeState.sulfurRuntimeCreated);

    EngineContext second = EngineContext.create(config);
    assert(second !is null);

    assert(first.initialize() == sulfurStatusSuccess);
    assert(first.state() == sulfurRuntimeState.sulfurRuntimeRunning);

    static ulong tickHookCount;
    extern(C) static sulfurStatus tickHook(sulfurRuntime* runtime,
        const(sulfurRuntimeContext)* nativeContext, void* user)
    {
        assert(runtime !is null);
        assert(nativeContext !is null);
        assert(user is null);
        ++tickHookCount;
        return sulfurStatusSuccess;
    }

    sulfurRuntimeHook hook;
    assert(first.registerRuntimeHook(sulfurRuntimePhaseUpdate, 0,
        &tickHook, null, &hook) == sulfurStatusSuccess);
    assert(first.tick() == sulfurStatusSuccess);
    assert(tickHookCount == 1);

    static ulong eventCount;
    static struct TestEvent
    {
        ulong value;
    }

    static TestEvent payload = {42};
    static sulfurEventType eventType = sulfurEventType(TestEvent.sizeof,
        null, null, null, null);

    extern(C) static sulfurEventFlow eventHandler(const(void)* rawPayload,
        void* user)
    {
        assert(user is null);
        const(TestEvent)* event = cast(const(TestEvent)*) rawPayload;
        assert(event.value == 42);
        ++eventCount;
        return sulfurEventFlow.sulfurEventContinue;
    }

    sulfurEventSubscription subscription;
    assert(first.registerEvent(&eventType, 0, &eventHandler, null,
        &subscription) == sulfurStatusSuccess);
    assert(first.emitEvent(&eventType, &payload) == sulfurStatusSuccess);
    assert(eventCount == 1);

    assert(first.requestStop() == sulfurStatusSuccess);
    assert(first.shutdown() == sulfurStatusSuccess);
    assert(first.state() == sulfurRuntimeState.sulfurRuntimeStopped);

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
        assert(context.initialize() == sulfurStatusSuccess);
        assert(context.tick() == sulfurStatusSuccess);
        assert(context.shutdown() == sulfurStatusSuccess);
        context.destroy();
    }
}

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;

    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    assert(context.shutdown() == sulfurStatusSuccess);
    context.destroy();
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
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.providedCapabilities = ["context-test"];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.factory = &noOpModuleFactory;

    assert(first.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(first.modules().count() == 1);
    assert(second.modules().count() == 0);

    first.destroy();
    second.destroy();
}
