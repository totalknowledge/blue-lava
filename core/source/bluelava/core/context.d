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
    bool render_on_demand;
}

/// Reusable Blue Lava engine context that owns exactly one Sulfur Runtime.
final class EngineContext
{
    private sulfur_runtime* nativeRuntime;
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
        sulfur_runtime_config nativeConfig;
        nativeConfig.mode = cast(sulfur_runtime_mode) config.mode;
        nativeConfig.fixed_delta_ns = config.fixedDeltaNanoseconds;
        nativeConfig.tick_interval_ns = config.tickIntervalNanoseconds;
        nativeConfig.frame_interval_ns = config.frameIntervalNanoseconds;
        nativeConfig.max_elapsed_ns = config.maximumElapsedNanoseconds;
        nativeConfig.max_fixed_updates = config.maximumFixedUpdates;
        nativeConfig.render_on_demand = config.render_on_demand;

        sulfur_runtime* runtime;
        sulfur_status status = sulfur_runtime_create(&nativeConfig, &runtime);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return null;
        }

        return new EngineContext(runtime);
    }

    private this(sulfur_runtime* runtime)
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
        destroyNativeRuntime();
    }

    /// Initializes Sulfur runtime phases and starts the context lifecycle.
    sulfur_status initialize()
    {
        if (destroyed || nativeRuntime is null || initialized)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_status status = sulfur_runtime_initialize(nativeRuntime);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            initialized = true;
        }
        return status;
    }

    /// Executes one runtime tick. Valid for every execution mode.
    sulfur_status tick()
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_tick(nativeRuntime);
    }

    /// Runs Sulfur Runtime for continuous, fixed-rate or event-driven modes.
    sulfur_status run()
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_run(nativeRuntime);
    }

    /// Registers a handler for a native Sulfur event type.
    sulfur_status registerEvent(sulfur_event_type* eventType,
        int priority, sulfur_event_handler_fn handler, void* user,
        sulfur_event_subscription* subscription)
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_on(events, eventType, priority, handler, user,
            subscription);
    }

    /// Emits an event through the context's native Sulfur event context.
    sulfur_status emitEvent(sulfur_event_type* eventType,
        const(void)* payload)
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_emit(events, eventType, payload);
    }

    /// Dispatches pending events owned by the native runtime event context.
    sulfur_status dispatchEvents(size_t limit = 0, size_t* dispatched = null)
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_dispatch(events, limit, dispatched);
    }

    /// Requests a cooperative runtime stop.
    sulfur_status requestStop()
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_request_stop(nativeRuntime);
    }

    /// Runs Sulfur shutdown phases and returns to stopped state.
    sulfur_status shutdown()
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_runtime_state nativeState = sulfur_runtime_get_state(nativeRuntime);
        sulfur_status status;
        if (nativeState == sulfur_runtime_state.SULFUR_RUNTIME_CREATED ||
            nativeState == sulfur_runtime_state.SULFUR_RUNTIME_STOPPED)
        {
            status = SULFUR_STATUS_SUCCESS;
        }
        else
        {
            status = sulfur_runtime_shutdown(nativeRuntime);
        }
        initialized = false;
        return status;
    }

    /// Returns Sulfur's native runtime state.
    sulfur_runtime_state state()
    {
        return nativeRuntime is null
            ? sulfur_runtime_state.SULFUR_RUNTIME_STOPPED
            : sulfur_runtime_get_state(nativeRuntime);
    }

    private void destroyNativeRuntime()
    {
        if (nativeRuntime !is null)
        {
            if (initialized &&
                sulfur_runtime_get_state(nativeRuntime) != sulfur_runtime_state.SULFUR_RUNTIME_STOPPED)
            {
                (cast(void) sulfur_runtime_shutdown(nativeRuntime));
            }
            sulfur_runtime_destroy(nativeRuntime);
            nativeRuntime = null;
            initialized = false;
        }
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
        destroyNativeRuntime();
    }

    /// Registers a native callback at a Sulfur runtime phase.
    sulfur_status registerRuntimeHook(sulfur_runtime_phase phase, int priority,
        sulfur_runtime_hook_fn callback, void* user, sulfur_runtime_hook* hook)
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_hook_add(nativeRuntime, phase, priority,
            callback, user, hook);
    }

    /// Requests a Sulfur on-demand render eligibility in the current or next tick.
    sulfur_status requestRender()
    {
        if (nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_request_render(nativeRuntime);
    }
}

unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.render_on_demand = true;

    EngineContext first = EngineContext.create(config);
    assert(first !is null);
    assert(first.state() == sulfur_runtime_state.SULFUR_RUNTIME_CREATED);

    EngineContext second = EngineContext.create(config);
    assert(second !is null);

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

    assert(first.requestStop() == SULFUR_STATUS_SUCCESS);
    assert(first.shutdown() == SULFUR_STATUS_SUCCESS);
    assert(first.state() == sulfur_runtime_state.SULFUR_RUNTIME_STOPPED);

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

    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    assert(context.shutdown() == SULFUR_STATUS_SUCCESS);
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
