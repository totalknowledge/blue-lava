// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.context;

public import bluelava.sulfur.native;
public import bluelava.core.modules;
public import bluelava.core.types;
public import bluelava.core.type_registry;
public import bluelava.core.development : DevelopmentHooks;
public import bluelava.core.domain;
public import bluelava.core.domain_manager;
public import bluelava.core.event_batch : EventBatchSubscription;
public import bluelava.core.resource;
public import bluelava.core.manifest;
public import bluelava.core.configuration;
public import bluelava.core.prefab;
public import bluelava.core.persistence;
public import bluelava.core.session;
public import bluelava.core.authentication;
public import bluelava.core.participant;
public import bluelava.core.membership;
public import bluelava.core.entity_control;
public import bluelava.core.command;
public import bluelava.core.network_identity;
public import bluelava.core.content_package;
public import bluelava.core.resource_cache;
public import bluelava.core.shader_model;
public import bluelava.core.trust : ContentOrigin, ContentTrust;
import bluelava.core.event_batch : EventBatchDispatcher;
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
    sulfur_event_clock_function clock;
    void* clockUser;
    /// `clock` runs at the system clock's speed, apart from the times a development host holds the game.
    bool clockFollowsSystem;
    sulfur_runtime_pace_function externalPace;
    void* paceUser;
    /// Bound on unreferenced resident bytes in the context's resource cache; 0 means unlimited.
    size_t resourceCacheBudgetBytes;
}

/// Why applying a manifest failed, with the detail each failing step reports.
struct ManifestFailure
{
    ManifestStatus status = ManifestStatus.success;
    /// Why a manifest setting was refused, if one was.
    string settingRejection;
    /// Startup domain being created or populated, if any.
    string domainIdentifier;
    /// Startup prefab being instantiated, if any.
    string prefabIdentifier;
    /// Module activation failure, for `ManifestStatus.invalidModuleRequirement`.
    ModuleActivationFailure moduleActivation;
    /// Domain creation failure, for `ManifestStatus.invalidDomainDeclaration`.
    DomainStatus domainStatus = DomainStatus.success;
    /// Prefab resolution or instantiation failure, for `ManifestStatus.startupInstantiationFailed`.
    PrefabInstantiationResult prefab;

    /// One-line account of the failure for diagnostics.
    string describe() const
    {
        import std.conv : to;

        switch (status)
        {
        case ManifestStatus.invalidModuleRequirement:
            return "a required module or capability could not be activated: " ~
                moduleActivation.describe();
        case ManifestStatus.invalidDomainDeclaration:
            return "the startup domain '" ~ domainIdentifier ~ "' could not be created: " ~
                domainStatus.to!string;
        case ManifestStatus.startupInstantiationFailed:
            return "the startup prefab '" ~ prefabIdentifier ~ "' could not be instantiated in the domain '" ~
                domainIdentifier ~ "': " ~ prefab.describe();
        default:
            return settingRejection.length == 0 ? status.to!string : status.to!string ~ ": " ~ settingRejection;
        }
    }
}

extern(C) private sulfur_status collectResourceCache(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    try
    {
        ResourceCache cache = cast(ResourceCache) user;
        return cache is null ? SULFUR_STATUS_SUCCESS : cache.collect();
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

extern(C) private sulfur_status dispatchPendingEvents(sulfur_runtime*,
    const(sulfur_runtime_context)*, void* user)
{
    return (cast(EngineContext) user).dispatchEvents(size_t.max);
}

/// Reusable Blue Lava engine context that owns exactly one Sulfur Runtime.
///
/// Native resources are released only by `destroy()`, never by garbage collection: a context has
/// no finalizer, so collection order and timing cannot destroy the Sulfur Runtime while a domain
/// still uses it. Each domain holds a strong reference to its context, so the context stays
/// reachable while any domain is. The resulting context, domain manager and domain reference
/// cycle is ordinary garbage-collected memory and owns nothing native on its own. A context that
/// is never destroyed leaks its Sulfur Runtime.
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
    private PersistenceManager persistenceManager;
    private GameSessionManager sessionManager;
    private ParticipantRegistry participantRegistry;
    private DomainMembership domainMembership;
    private EntityControl entityControlInstance;
    private CommandProcessor commandProcessor;
    private NetworkEntityRegistry networkEntityRegistry;
    private ContentPackageManager packageManager;
    private ContentTrust executionTrust;
    private ResourceCache resourceCacheInstance;
    private sulfur_runtime_hook resourceCacheHook;
    private sulfur_status resourceCacheTeardown = SULFUR_STATUS_SUCCESS;
    private DevelopmentHooks developmentHooks;
    private bool destroyed;
    private bool destroying;
    private EventBatchDispatcher eventBatch;
    private bool renderOnDemandEnabled;
    private EngineExecutionMode runtimeMode;

    /// Creates a native Sulfur Runtime for this context.
    static EngineContext create(EngineConfig config = EngineConfig.init)
    {
        if (config.mode < EngineExecutionMode.continuous ||
            config.mode > EngineExecutionMode.manual)
        {
            return null;
        }

        sulfur_runtime_configuration nativeConfig;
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

        EngineContext context = new EngineContext(runtime);
        context.renderOnDemandEnabled = config.render_on_demand;
        context.systemClock = config.clock is null || config.clockFollowsSystem;
        context.runtimeMode = config.mode;
        sulfur_runtime_hook eventDrainHook;
        sulfur_runtime_hook eventDispatchHook;
        if (ResourceCache.create(context.resourceProviders, config.resourceCacheBudgetBytes,
                context.resourceCacheInstance) != SULFUR_STATUS_SUCCESS ||
            context.registerRuntimeHook(SULFUR_RUNTIME_POLL, int.min, &dispatchPendingEvents,
                cast(void*) context, &eventDrainHook) != SULFUR_STATUS_SUCCESS ||
            context.registerRuntimeHook(SULFUR_RUNTIME_DISPATCH, 0, &dispatchPendingEvents,
                cast(void*) context, &eventDispatchHook) != SULFUR_STATUS_SUCCESS ||
            context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &collectResourceCache,
                cast(void*) context.resourceCacheInstance, &context.resourceCacheHook) !=
                SULFUR_STATUS_SUCCESS ||
            context.participantRegistry.attach() != SULFUR_STATUS_SUCCESS ||
            context.domainMembership.attach() != SULFUR_STATUS_SUCCESS ||
            context.entityControlInstance.attach() != SULFUR_STATUS_SUCCESS ||
            context.commandProcessor.attach() != SULFUR_STATUS_SUCCESS ||
            context.networkEntityRegistry.attach() != SULFUR_STATUS_SUCCESS)
        {
            context.destroy();
            return null;
        }
        context.persistenceManager.installRuntimeHook();
        return context;
    }

    private this(sulfur_runtime* runtime)
    {
        nativeRuntime = runtime;
        ulong ticks = cast(ulong) MonoTime.currTime.ticks;
        instanceIdentifier = ((cast(ulong) cast(void*) runtime) ^ (ticks * 0x9E3779B97F4A7C15UL)) | 1UL;
        eventBatch = new EventBatchDispatcher();
        typeRegistry = new TypeRegistry();
        moduleRegistry = new ModuleRegistry(typeRegistry);
        domainManager = new DomainManager(moduleRegistry, nativeRuntime, instanceIdentifier, this);
        resourceProviders = new ResourceProviderRegistry();
        configurationManager = new ConfigurationManager();
        import bluelava.core.scripting : registerScriptingSettings;
        registerScriptingSettings(configurationManager);
        import bluelava.core.serialization : registerSerializationSettings;
        cast(void) registerSerializationSettings(configurationManager);
        registerPersistenceSettings(configurationManager);
        registerRuntimeSettings(configurationManager);
        ContentPackageManager.registerPreferenceSettings(configurationManager);
        configurationManager.setEventEmitter((const ref ConfigurationChangedEvent ev) {
            if (!destroyed && nativeRuntime !is null)
            {
                ConfigurationChangedEvent copy = ev;
                copy.contextIdentifier = instanceIdentifier;
                cast(void) enqueueEvent(&configurationChangedEventType, &copy);
            }
        });
        configurationManager.addChangeListener((const string[] changed) {
            import std.algorithm.searching : canFind;
            if (!destroyed && changed.canFind(settingRuntimeFrameRateLimit))
            {
                applyConfiguredFrameRateLimit();
            }
        });
        double initialFrameRate;
        if (frameRateLimit(initialFrameRate) == SULFUR_STATUS_SUCCESS)
            configurationManager.setEffectiveValue(settingRuntimeFrameRateLimit, makeFloat(initialFrameRate));
        prefabRegistry = new PrefabRegistry(typeRegistry);
        persistenceManager = new PersistenceManager(this);
        sessionManager = new GameSessionManager(this);
        participantRegistry = new ParticipantRegistry(this);
        domainMembership = new DomainMembership(this);
        entityControlInstance = new EntityControl(this);
        cast(void) persistenceManager.registerParticipant(entityControlInstance.persistenceParticipant());
        commandProcessor = new CommandProcessor(this);
        networkEntityRegistry = new NetworkEntityRegistry(this);
        packageManager = new ContentPackageManager(this);
        executionTrust = new ContentTrust();
    }

    ulong id() const
    {
        return instanceIdentifier;
    }

    bool isDestroyed() const
    {
        return destroyed;
    }

    /// What a development host set to observe and hold this context. Empty in production.
    ref DevelopmentHooks development()
    {
        return developmentHooks;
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

    /// Context-owned persistence coordinator for scopes, policies, participants, and storage providers.
    PersistenceManager persistence()
    {
        return persistenceManager;
    }

    /// Context-owned game session coordinator for menu/gameplay transitions, saves, and clean exit.
    GameSessionManager session()
    {
        return sessionManager;
    }

    /// Context-owned registry of local and remote participants and their connection lifecycle.
    ParticipantRegistry participants()
    {
        return participantRegistry;
    }

    /// Context-owned record of which participants are admitted to which domains.
    DomainMembership membership()
    {
        return domainMembership;
    }

    /// Context-owned ownership and control of entities by participants.
    EntityControl entityControl()
    {
        return entityControlInstance;
    }

    /// Context-owned authoritative command processing for local and remote participants.
    CommandProcessor commands()
    {
        return commandProcessor;
    }

    /// Context-owned map between entities and the network entity identifiers shared with replicas.
    NetworkEntityRegistry networkEntities()
    {
        return networkEntityRegistry;
    }

    /// Context-owned content package coordinator for base games, expansions, and mods.
    ContentPackageManager packages()
    {
        return packageManager;
    }

    /// The context's execution trust policy and the content origins of its resource providers,
    /// consulted before executable content read through a provider runs.
    ContentTrust contentTrust()
    {
        return executionTrust;
    }

    /// Context-owned Sulfur resource cache reading through `resources()`. It is collected at the
    /// end of every runtime tick and destroyed before the resource providers.
    ResourceCache resourceCache()
    {
        return resourceCacheInstance;
    }

    /// Result of destroying the resource cache during `destroy()`. SULFUR_STATUS_RESOURCE_BUSY
    /// means resource handles were still held when the context was destroyed.
    sulfur_status resourceCacheTeardownStatus() const
    {
        return resourceCacheTeardown;
    }

    ManifestStatus applyManifest(GameManifest gameManifest,
        bool activateRequiredModules = true,
        bool createStartupDomains = true,
        bool instantiateStartupInstances = true)
    {
        ManifestFailure ignored;
        return applyManifest(gameManifest, ignored, activateRequiredModules,
            createStartupDomains, instantiateStartupInstances);
    }

    /// Binds the manifest, activates its modules and creates and populates its startup domains.
    /// On failure `failure` records which domain, prefab, module or capability failed and why.
    ManifestStatus applyManifest(GameManifest gameManifest, out ManifestFailure failure,
        bool activateRequiredModules = true,
        bool createStartupDomains = true,
        bool instantiateStartupInstances = true)
    {
        return applyManifest(gameManifest, failure, activateRequiredModules, createStartupDomains,
            instantiateStartupInstances, null);
    }

    ManifestStatus applyManifest(GameManifest gameManifest, out ManifestFailure failure,
        bool activateRequiredModules, bool createStartupDomains, bool instantiateStartupInstances,
        scope ManifestStatus delegate() configureBeforeActivation)
    {
        if (destroyed)
        {
            failure.status = ManifestStatus.invalidMetadata;
            return failure.status;
        }
        ManifestStatus bound = configurationManager.bindManifest(gameManifest,
            moduleRegistry.actualEngineVersion(),
            moduleRegistry.actualExecutionEnvironment());
        if (bound != ManifestStatus.success)
        {
            failure.status = bound;
            failure.settingRejection = configurationManager.rejectionReason();
            return bound;
        }

        if (!gameManifest.persistence.isEmpty() && persistenceManager !is null)
        {
            string persistenceError;
            if (persistenceManager.applyManifestConfig(gameManifest.persistence, persistenceError) !=
                PersistenceStatus.success)
            {
                failure.status = ManifestStatus.invalidPersistenceConfig;
                return failure.status;
            }
        }

        if (sessionManager !is null)
        {
            sessionManager.bindManifest(gameManifest);
        }

        if (!gameManifest.multiplayer.isEmpty())
        {
            ParticipantReconnectionPolicy reconnectionPolicy;
            reconnectionPolicy.gracePeriodNanoseconds = gameManifest.multiplayer.reconnectionGraceNanoseconds;
            reconnectionPolicy.duplicateLogin = gameManifest.multiplayer.duplicateLogin;
            participantRegistry.setReconnectionPolicy(reconnectionPolicy);
            entityControlInstance.setDeparturePolicy(gameManifest.multiplayer.entityDeparture);
        }

        if (configureBeforeActivation !is null)
        {
            failure.status = configureBeforeActivation();
            if (failure.status != ManifestStatus.success)
            {
                return failure.status;
            }
        }

        if (activateRequiredModules)
        {
            ManifestStatus activation = activateManifestModules(gameManifest, failure.moduleActivation);
            if (activation != ManifestStatus.success)
            {
                failure.status = activation;
                return activation;
            }
        }

        if (createStartupDomains)
        {
            import std.algorithm.searching : canFind;
            bool server = moduleRegistry.actualExecutionEnvironment() == ModuleExecutionEnvironment.server;
            bool menuOnlyStartup = gameManifest.session.startInMainMenu &&
                gameManifest.session.menuDomains.length != 0;
            const(string)[] startupDomainFilter;
            if (server)
            {
                startupDomainFilter = sessionManager.effectiveGameplayDomains();
            }
            else if (menuOnlyStartup)
            {
                startupDomainFilter = gameManifest.session.menuDomains;
            }
            Domain[string] createdDomains;
            foreach (domConfig; gameManifest.startupDomains)
            {
                if ((server || menuOnlyStartup) && !startupDomainFilter.canFind(domConfig.identifier))
                {
                    continue;
                }
                Domain existing;
                if (!domainManager.lookup(domConfig.identifier, existing))
                {
                    Domain created;
                    DomainStatus domainStatus = domainManager.create(domConfig, created);
                    if (domainStatus != DomainStatus.success)
                    {
                        failure.status = ManifestStatus.invalidDomainDeclaration;
                        failure.domainIdentifier = domConfig.identifier;
                        failure.domainStatus = domainStatus;
                        return failure.status;
                    }
                    createdDomains[domConfig.identifier] = created;
                }
            }

            // Instances go only into newly created, non-restored domains, so applying a manifest
            // again or restoring a saved game does not duplicate startup content.
            if (instantiateStartupInstances)
            {
                foreach (instance; gameManifest.startupInstances)
                {
                    if (persistenceManager !is null &&
                        persistenceManager.isDomainRestored(instance.domainIdentifier))
                    {
                        continue;
                    }
                    Domain* target = instance.domainIdentifier in createdDomains;
                    if (target is null)
                    {
                        continue;
                    }
                    PrefabInstantiationResult result;
                    if (prefabRegistry.instantiate(*target, instance.prefabIdentifier, result) !=
                        PrefabStatus.success)
                    {
                        failure.status = ManifestStatus.startupInstantiationFailed;
                        failure.domainIdentifier = instance.domainIdentifier;
                        failure.prefabIdentifier = instance.prefabIdentifier;
                        failure.prefab = result;
                        return failure.status;
                    }
                }
            }
        }
        return ManifestStatus.success;
    }

    /// Activates the manifest's required modules and capabilities together, deactivating everything
    /// this call activated when any of them fails, then activates the optional modules and
    /// capabilities that can run in the current execution environment.
    private ManifestStatus activateManifestModules(const GameManifest gameManifest,
        out ModuleActivationFailure failure)
    {
        bool[string] activeBefore;
        foreach (identifier; moduleRegistry.activeModuleIdentifiers())
        {
            activeBefore[identifier] = true;
        }

        bool requiredActive = true;
        foreach (modId; gameManifest.requiredModules)
        {
            ModuleActivationStatus status = moduleRegistry.activateModule(modId, failure);
            if (status != ModuleActivationStatus.success &&
                status != ModuleActivationStatus.alreadyActive)
            {
                requiredActive = false;
                break;
            }
        }
        if (requiredActive && moduleRegistry.activateCapabilities(gameManifest.requiredCapabilities,
            failure) != ModuleActivationStatus.success)
        {
            requiredActive = false;
        }
        if (!requiredActive)
        {
            foreach_reverse (identifier; moduleRegistry.activeModuleIdentifiers())
            {
                if ((identifier in activeBefore) is null)
                {
                    cast(void) moduleRegistry.deactivateModule(identifier);
                }
            }
            return ManifestStatus.invalidModuleRequirement;
        }

        foreach (modId; gameManifest.optionalModules)
        {
            ModuleDescriptor ignored;
            if (moduleRegistry.lookup(modId, ignored))
            {
                cast(void) moduleRegistry.activateModule(modId);
            }
        }
        foreach (capability; gameManifest.optionalCapabilities)
        {
            cast(void) moduleRegistry.activateCapabilities([capability]);
        }
        return ManifestStatus.success;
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
        int priority, sulfur_event_handler_function handler, void* user,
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

    /// Registers `handler` for events delivered from the batch drained once per tick. Handlers of one
    /// event type run in priority order, then in registration order, until one returns
    /// `SULFUR_EVENT_STOP`. While a type has batched handlers, handlers registered for it directly with
    /// Sulfur or through `registerEvent` do not run.
    sulfur_status registerBatchedEvent(const(sulfur_event_type)* eventType, int priority,
        sulfur_event_handler_function handler, void* user, EventBatchSubscription* subscription)
    {
        return eventBatch.register(eventContext(), eventType, priority, handler, user, subscription);
    }

    sulfur_status unregisterBatchedEvent(EventBatchSubscription subscription)
    {
        return eventBatch.unregister(eventContext(), subscription);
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

    /// Drains up to `limit` of the events pending now, in one call when they fit the batch, and
    /// delivers them in order. A `limit` of 0 means Sulfur's default of 64.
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
        return eventBatch.dispatch(events, limit, dispatched);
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

    /// Releases the context's native resources in dependency order: domains (stopping their
    /// modules, systems and entities while the runtime still exists), then modules, the resource
    /// cache, the resource providers and finally the Sulfur Runtime. Domains still referenced
    /// afterwards report `DomainLifecycleState.destroyed` and make no further native calls.
    /// Calling it again does nothing.
    void destroy()
    {
        if (destroyed || destroying)
        {
            return;
        }
        destroying = true;
        scope (exit) destroyed = true;

        if (commandProcessor !is null)
        {
            commandProcessor.destroy();
        }
        if (networkEntityRegistry !is null)
        {
            networkEntityRegistry.destroy();
        }
        if (participantRegistry !is null)
        {
            participantRegistry.destroy();
        }
        if (domainMembership !is null)
        {
            domainMembership.destroy();
        }
        if (entityControlInstance !is null)
        {
            entityControlInstance.destroy();
        }
        if (sessionManager !is null)
        {
            sessionManager.destroy();
            sessionManager = null;
        }
        if (persistenceManager !is null)
        {
            persistenceManager.detachRuntimeHooksAndDrain();
        }
        if (domainManager !is null)
        {
            domainManager.shutdownAndDestroy();
        }
        if (moduleRegistry !is null)
        {
            moduleRegistry.deactivateAll();
        }
        if (persistenceManager !is null)
        {
            persistenceManager.closeAndDestroy();
            persistenceManager = null;
        }
        if (packageManager !is null)
        {
            packageManager.destroy();
            packageManager = null;
        }
        if (resourceCacheInstance !is null)
        {
            cast(void) resourceCacheInstance.collect();
            resourceCacheTeardown = resourceCacheInstance.destroy();
            resourceCacheInstance = null;
        }
        if (resourceProviders !is null)
        {
            resourceProviders.destroy();
            resourceProviders = null;
        }
        destroyNativeRuntime();
    }

    sulfur_status registerRuntimeHook(sulfur_runtime_phase phase, int priority,
        sulfur_runtime_hook_function callback, void* user, sulfur_runtime_hook* hook)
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

    /// Sets the Sulfur Runtime's presentation frame rate limit (0 disables the limit) without
    /// changing domain fixed/variable simulation timing, and updates effective setting state.
    sulfur_status setFrameRateLimit(double framesPerSecond)
    {
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        sulfur_status status = sulfur_runtime_set_frame_rate_limit(nativeRuntime, framesPerSecond);
        if (status == SULFUR_STATUS_SUCCESS && configurationManager !is null)
        {
            double effective = framesPerSecond;
            cast(void) sulfur_runtime_get_frame_rate_limit(nativeRuntime, &effective);
            PropertyValue effVal;
            effVal.kind = PropertyValueKind.floatingPoint;
            effVal.floatingValue = effective;
            configurationManager.setEffectiveValue(settingRuntimeFrameRateLimit, effVal);
        }
        return status;
    }

    /// Reads the Sulfur Runtime's effective frame rate limit (0 means unlimited).
    sulfur_status frameRateLimit(out double framesPerSecond)
    {
        framesPerSecond = 0.0;
        if (destroyed || nativeRuntime is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_runtime_get_frame_rate_limit(nativeRuntime, &framesPerSecond);
    }

    private void applyConfiguredFrameRateLimit()
    {
        PropertyValue val;
        if (configurationManager !is null &&
            configurationManager.get(settingRuntimeFrameRateLimit, val) &&
            val.kind == PropertyValueKind.floatingPoint)
        {
            cast(void) setFrameRateLimit(val.floatingValue);
        }
    }

    private bool systemClock;
    bool usesSystemClock() const { return systemClock; }

    bool renderOnDemand() const
    {
        return renderOnDemandEnabled;
    }

    EngineExecutionMode executionMode() const
    {
        return runtimeMode;
    }
}
