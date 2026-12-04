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
public import bluelava.core.manifest;
public import bluelava.core.configuration;
public import bluelava.core.prefab;
import core.time : MonoTime;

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
    sulfur_event_clock_fn clock;
    void* clockUser;
    sulfur_runtime_pace_fn externalPace;
    void* paceUser;
}

/// Reusable Blue Lava engine context that owns exactly one Sulfur Runtime.
final class EngineContext
{
    private sulfur_runtime* nativeRuntime;
    private ulong instanceIdentifier;
    private bool initialized;
    private ModuleRegistry moduleRegistry;
    private TypeRegistry typeRegistry;
    private DomainManager domainManager;
    private ResourceProviderRegistry resourceProviders;
    private ConfigurationManager configurationManager;
    private PrefabRegistry prefabRegistry;
    private bool destroyed;

    /// Creates a native Sulfur Runtime for this context.
    static EngineContext create(EngineConfig config = EngineConfig.init)
    {
        if (config.mode < EngineExecutionMode.continuous ||
            config.mode > EngineExecutionMode.manual)
        {
            return null;
        }

        sulfur_runtime_config nativeConfig;
        nativeConfig.mode = cast(sulfur_runtime_mode) config.mode;
        nativeConfig.fixed_delta_ns = config.fixedDeltaNanoseconds;
        nativeConfig.tick_interval_ns = config.tickIntervalNanoseconds;
        nativeConfig.frame_interval_ns = config.frameIntervalNanoseconds;
        nativeConfig.max_elapsed_ns = config.maximumElapsedNanoseconds;
        nativeConfig.max_fixed_updates = config.maximumFixedUpdates;
        nativeConfig.render_on_demand = config.render_on_demand;
        nativeConfig.clock = config.clock;
        nativeConfig.clock_user = config.clockUser;
        nativeConfig.external_pace = config.externalPace;
        nativeConfig.pace_user = config.paceUser;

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
        ulong ticks = cast(ulong) MonoTime.currTime.ticks;
        instanceIdentifier = ((cast(ulong) cast(void*) runtime) ^ (ticks * 0x9E3779B97F4A7C15UL)) | 1UL;
        typeRegistry = new TypeRegistry();
        moduleRegistry = new ModuleRegistry(typeRegistry);
        domainManager = new DomainManager(moduleRegistry, nativeRuntime, instanceIdentifier);
        resourceProviders = new ResourceProviderRegistry();
        configurationManager = new ConfigurationManager();
        prefabRegistry = new PrefabRegistry(typeRegistry);
    }

    ulong id() const
    {
        return instanceIdentifier;
    }

    bool isDestroyed() const
    {
        return destroyed;
    }

    ModuleRegistry modules()
    {
        return moduleRegistry;
    }

    TypeRegistry types()
    {
        return typeRegistry;
    }

    DomainManager domains()
    {
        return domainManager;
    }

    ResourceProviderRegistry resources()
    {
        return resourceProviders;
    }

    ConfigurationManager configuration()
    {
        return configurationManager;
    }

    PrefabRegistry prefabs()
    {
        return prefabRegistry;
    }

    ManifestStatus applyManifest(GameManifest gameManifest,
        bool activateRequiredModules = true,
        bool createStartupDomains = true)
    {
        if (destroyed)
        {
            return ManifestStatus.invalidMetadata;
        }
        ManifestStatus bound = configurationManager.bindManifest(gameManifest,
            moduleRegistry.actualEngineVersion(),
            moduleRegistry.actualExecutionEnvironment());
        if (bound != ManifestStatus.success)
        {
            return bound;
        }

        if (activateRequiredModules)
        {
            foreach (modId; gameManifest.requiredModules)
            {
                if (!moduleRegistry.moduleIsActive(modId))
                {
                    auto actStatus = moduleRegistry.activateModule(modId);
                    if (actStatus != ModuleActivationStatus.success &&
                        actStatus != ModuleActivationStatus.alreadyActive)
                    {
                        return ManifestStatus.invalidModuleRequirement;
                    }
                }
            }
            foreach (cap; gameManifest.requiredCapabilities)
            {
                ModuleDescriptor provider;
                if (moduleRegistry.resolveCapabilityProvider(cap, provider) !=
                    ModuleActivationStatus.success)
                {
                    return ManifestStatus.invalidModuleRequirement;
                }
                if (!moduleRegistry.moduleIsActive(provider.identifier))
                {
                    auto actStatus = moduleRegistry.activateModule(provider.identifier);
                    if (actStatus != ModuleActivationStatus.success &&
                        actStatus != ModuleActivationStatus.alreadyActive)
                    {
                        return ManifestStatus.invalidModuleRequirement;
                    }
                }
            }
        }

        if (createStartupDomains)
        {
            foreach (domConfig; gameManifest.startupDomains)
            {
                Domain existing;
                if (!domainManager.lookup(domConfig.identifier, existing))
                {
                    Domain created;
                    if (domainManager.create(domConfig, created) != DomainStatus.success)
                    {
                        return ManifestStatus.invalidDomainDeclaration;
                    }
                }
            }
        }
        return ManifestStatus.success;
    }

    ~this()
    {
        destroyNativeRuntime();
    }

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

    sulfur_status tick()
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_tick(nativeRuntime);
    }

    sulfur_status run()
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_run(nativeRuntime);
    }

    sulfur_status registerEvent(const(sulfur_event_type)* eventType,
        int priority, sulfur_event_handler_fn handler, void* user,
        sulfur_event_subscription* subscription)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_on(events, cast(sulfur_event_type*) eventType,
            priority, handler, user, subscription);
    }

    sulfur_status unregisterEvent(sulfur_event_subscription subscription)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_off(events, subscription);
    }

    sulfur_status emitEvent(const(sulfur_event_type)* eventType,
        const(void)* payload)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_emit(events, cast(sulfur_event_type*) eventType, payload);
    }

    sulfur_status enqueueEvent(const(sulfur_event_type)* eventType,
        const(void)* payload)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_event_context* events;
        sulfur_status status = sulfur_runtime_get_events(nativeRuntime, &events);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return sulfur_event_enqueue(events, cast(sulfur_event_type*) eventType, payload);
    }

    sulfur_status dispatchEvents(size_t limit = 0, size_t* dispatched = null)
    {
        if (destroyed || nativeRuntime is null)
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

    /// Borrowed Event Context owned by this context's Sulfur Runtime, or null once destroyed.
    sulfur_event_context* eventContext()
    {
        if (destroyed || nativeRuntime is null)
        {
            return null;
        }
        sulfur_event_context* events;
        return sulfur_runtime_get_events(nativeRuntime, &events) == SULFUR_STATUS_SUCCESS
            ? events : null;
    }

    /// Borrowed Event Loop owned by this context's Sulfur Runtime, or null once destroyed.
    sulfur_event_loop* eventLoop()
    {
        if (destroyed || nativeRuntime is null)
        {
            return null;
        }
        sulfur_event_loop* loop;
        return sulfur_runtime_get_event_loop(nativeRuntime, &loop) == SULFUR_STATUS_SUCCESS
            ? loop : null;
    }

    bool isOwnerThread()
    {
        if (destroyed || nativeRuntime is null)
        {
            return false;
        }
        sulfur_event_loop* loop;
        if (sulfur_runtime_get_event_loop(nativeRuntime, &loop) != SULFUR_STATUS_SUCCESS ||
            loop is null)
        {
            return false;
        }
        return sulfur_event_loop_is_owner_thread(loop);
    }

    sulfur_status requestStop()
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_request_stop(nativeRuntime);
    }

    sulfur_status shutdown()
    {
        if (destroyed || nativeRuntime is null)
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

    void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;

        if (domainManager !is null)
        {
            domainManager.shutdownAndDestroy();
        }
        if (moduleRegistry !is null)
        {
            moduleRegistry.deactivateAll();
        }
        if (resourceProviders !is null)
        {
            resourceProviders.destroy();
            resourceProviders = null;
        }
        destroyNativeRuntime();
    }

    sulfur_status registerRuntimeHook(sulfur_runtime_phase phase, int priority,
        sulfur_runtime_hook_fn callback, void* user, sulfur_runtime_hook* hook)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_hook_add(nativeRuntime, phase, priority,
            callback, user, hook);
    }

    sulfur_status removeRuntimeHook(sulfur_runtime_hook hook)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_hook_remove(nativeRuntime, hook);
    }

    sulfur_status enableRuntimeHook(sulfur_runtime_hook hook, bool enabled)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_hook_enable(nativeRuntime, hook, enabled);
    }

    sulfur_status addRuntimePhase(sulfur_runtime_phase after,
        sulfur_runtime_phase before, sulfur_runtime_phase* customPhase)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_add_phase(nativeRuntime, after, before, customPhase);
    }

    sulfur_status requestRender()
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_request_render(nativeRuntime);
    }
}
