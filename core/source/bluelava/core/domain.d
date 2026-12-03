// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain;

import bluelava.core.modules;
import bluelava.core.types;
import bluelava.core.entity;
import bluelava.sulfur.native;
import std.math : isNaN, isInfinity;

/// Independent execution policy for one domain.
enum DomainStepMode
{
    fixed,
    variable,
    manual,
}

/// Domain lifecycle state.
enum DomainLifecycleState
{
    created,
    initializing,
    running,
    paused,
    stopping,
    stopped,
    destroyed,
}

/// Domain configuration. Spatial and environmental properties are intentionally absent.
@Configuration("bluelava.core.domain-config")
struct DomainConfig
{
    @Property("identifier")
    string identifier;

    @Property("name")
    string name;

    @Property("description")
    string description;

    @Editable
    double timeScale = 1.0;

    @Editable
    ulong fixedDeltaNanoseconds = 16_666_667;

    @Editable
    ulong updateIntervalNanoseconds = 16_666_667;

    DomainStepMode stepMode = DomainStepMode.variable;
}

/// Result of domain registry operations.
enum DomainStatus
{
    success,
    invalidConfiguration,
    duplicateIdentifier,
    domainNotFound,
    invalidLifecycleTransition,
    initializationFailed,
}

/// Independent simulation and ownership context.
final class Domain
{
    private DomainConfig configuration;
    private ulong stableIdentifier;
    private DomainLifecycleState lifecycleState = DomainLifecycleState.created;
    private ulong elapsedRealNanoseconds;
    private ulong simulationNanoseconds;
    private ulong fixedAccumulatorNanoseconds;
    private ulong variableAccumulatorNanoseconds;
    private ModuleRegistry moduleRegistry;
    private void*[string] moduleState;
    private string[] initializedModules;
    private EntityManager entityManager;
    private sulfur_runtime* nativeRuntime;

    /// Construct a domain instance.
    this(ModuleRegistry modules, DomainConfig config,
        ulong stableId, sulfur_runtime* runtime)
    {
        moduleRegistry = modules;
        configuration = config;
        stableIdentifier = stableId;
        nativeRuntime = runtime;
        entityManager = new EntityManager(config.identifier, stableId, runtime);
    }

    EntityManager entities()
    {
        return entityManager;
    }

    string identifier()
    {
        return configuration.identifier;
    }

    string name()
    {
        return configuration.name;
    }

    string description()
    {
        return configuration.description;
    }

    DomainConfig config()
    {
        return configuration;
    }

    ulong id()
    {
        return stableIdentifier;
    }

    DomainLifecycleState state()
    {
        return lifecycleState;
    }

    ulong elapsedSimulationNanoseconds()
    {
        return simulationNanoseconds;
    }

    ulong elapsedRealNanosecondsValue()
    {
        return elapsedRealNanoseconds;
    }

    double timeScale()
    {
        return configuration.timeScale;
    }

    DomainStatus setTimeScale(double value)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (value < 0.0 || isNaN(value) || isInfinity(value))
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.timeScale = value;
        return DomainStatus.success;
    }

    DomainStatus setFixedDeltaNanoseconds(ulong value)
    {
        if (configuration.stepMode == DomainStepMode.fixed && value == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.fixedDeltaNanoseconds = value;
        return DomainStatus.success;
    }

    DomainStatus setUpdateIntervalNanoseconds(ulong value)
    {
        if (value == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.updateIntervalNanoseconds = value;
        return DomainStatus.success;
    }

    void* moduleStateValue(string moduleIdentifier)
    {
        void** found = moduleIdentifier in moduleState;
        return found is null ? null : *found;
    }

    void setModuleStateValue(string moduleIdentifier, void* state)
    {
        moduleState[moduleIdentifier] = state;
    }

    void releaseModuleStateValue(string moduleIdentifier)
    {
        moduleState.remove(moduleIdentifier);
    }

    private bool invokeInitialized(DomainModule domainModule,
        bool function(DomainModule, void*) operation)
    {
        return operation(domainModule, cast(void*) this);
    }

    DomainStatus start()
    {
        if (lifecycleState != DomainLifecycleState.created)
        {
            return DomainStatus.invalidLifecycleTransition;
        }

        lifecycleState = DomainLifecycleState.initializing;
        foreach (moduleIdentifier; moduleRegistry.activeModuleIdentifiers())
        {
            EngineModule instance = moduleRegistry.activeModule(moduleIdentifier);
            DomainModule domainModule = cast(DomainModule) instance;
            initializedModules ~= moduleIdentifier;
            moduleRegistry.retainDomainResource(moduleIdentifier);
            if (domainModule !is null)
            {
                if (!domainModule.initializeDomain(cast(void*) this))
                {
                    cleanupModules(initializedModules);
                    initializedModules = null;
                    lifecycleState = DomainLifecycleState.stopped;
                    return DomainStatus.initializationFailed;
                }
            }

            if (domainModule !is null)
            {
                if (!domainModule.startDomain(cast(void*) this))
                {
                    cleanupModules(initializedModules);
                    initializedModules = null;
                    lifecycleState = DomainLifecycleState.stopped;
                    return DomainStatus.initializationFailed;
                }
            }
        }

        lifecycleState = DomainLifecycleState.running;
        return DomainStatus.success;
    }

    DomainStatus pause()
    {
        if (lifecycleState != DomainLifecycleState.running)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        foreach_reverse (moduleIdentifier; initializedModules)
        {
            DomainModule domainModule = cast(DomainModule)
                moduleRegistry.activeModule(moduleIdentifier);
            if (domainModule !is null && !domainModule.pauseDomain(cast(void*) this))
            {
                return DomainStatus.initializationFailed;
            }
        }
        lifecycleState = DomainLifecycleState.paused;
        return DomainStatus.success;
    }

    DomainStatus resume()
    {
        if (lifecycleState != DomainLifecycleState.paused)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        foreach (moduleIdentifier; initializedModules)
        {
            DomainModule domainModule = cast(DomainModule)
                moduleRegistry.activeModule(moduleIdentifier);
            if (domainModule !is null && !domainModule.resumeDomain(cast(void*) this))
            {
                return DomainStatus.initializationFailed;
            }
        }
        lifecycleState = DomainLifecycleState.running;
        return DomainStatus.success;
    }

    DomainStatus stop()
    {
        if (lifecycleState == DomainLifecycleState.stopped)
        {
            return DomainStatus.success;
        }
        if (lifecycleState != DomainLifecycleState.running &&
            lifecycleState != DomainLifecycleState.paused)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        lifecycleState = DomainLifecycleState.stopping;
        cleanupModules(initializedModules);
        initializedModules = null;
        lifecycleState = DomainLifecycleState.stopped;
        return DomainStatus.success;
    }

    DomainStatus destroy()
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.success;
        }
        if (lifecycleState == DomainLifecycleState.running ||
            lifecycleState == DomainLifecycleState.paused)
        {
            DomainStatus stopped = stop();
            if (stopped != DomainStatus.success) return stopped;
        }
        if (lifecycleState == DomainLifecycleState.created ||
            lifecycleState == DomainLifecycleState.stopped)
        {
            entityManager.destroyAll();
            lifecycleState = DomainLifecycleState.destroyed;
            return DomainStatus.success;
        }
        return DomainStatus.invalidLifecycleTransition;
    }

    private void cleanupModules(string[] moduleIdentifiers)
    {
        foreach_reverse (moduleIdentifier; moduleIdentifiers)
        {
            EngineModule instance = moduleRegistry.activeModule(moduleIdentifier);
            DomainModule domainModule = cast(DomainModule) instance;
            if (domainModule !is null)
            {
                domainModule.stopDomain(cast(void*) this);
                domainModule.destroyDomain(cast(void*) this);
            }
            moduleRegistry.releaseDomainResource(moduleIdentifier);
        }
        foreach (moduleIdentifier; moduleIdentifiers)
        {
            moduleState.remove(moduleIdentifier);
        }
    }

    private ulong scaledDelta(ulong realDelta)
    {
        if (configuration.timeScale == 0.0)
        {
            return 0;
        }
        double scaled = cast(double) realDelta * configuration.timeScale;
        if (scaled >= ulong.max)
        {
            return ulong.max;
        }
        return cast(ulong) scaled;
    }

    /// Advances simulation time and invokes active module fixed or variable updates.
    ulong advanceRealTime(ulong realDeltaNanoseconds)
    {
        if (lifecycleState != DomainLifecycleState.running)
        {
            return 0;
        }
        elapsedRealNanoseconds += realDeltaNanoseconds;
        ulong delta = scaledDelta(realDeltaNanoseconds);
        if (delta == 0)
        {
            return 0;
        }

        if (configuration.stepMode == DomainStepMode.fixed)
        {
            ulong fixedDelta = configuration.fixedDeltaNanoseconds;
            if (fixedDelta == 0)
            {
                return 0;
            }
            fixedAccumulatorNanoseconds += delta;
            ulong updates;
            while (fixedAccumulatorNanoseconds >= fixedDelta)
            {
                fixedAccumulatorNanoseconds -= fixedDelta;
                simulationNanoseconds += fixedDelta;
                entityManager.beginMutationBoundary();
                foreach (moduleIdentifier; initializedModules)
                {
                    DomainModule domainModule = cast(DomainModule)
                        moduleRegistry.activeModule(moduleIdentifier);
                    if (domainModule !is null)
                    {
                        (cast(void) domainModule.fixedUpdateDomain(cast(void*) this, fixedDelta));
                    }
                }
                entityManager.endMutationBoundary();
                ++updates;
                if (updates == uint.max)
                {
                    break;
                }
            }
            return updates;
        }

        if (configuration.stepMode == DomainStepMode.variable)
        {
            variableAccumulatorNanoseconds += delta;
            ulong interval = configuration.updateIntervalNanoseconds;
            if (interval != 0 && variableAccumulatorNanoseconds >= interval)
            {
                ulong accumulatedElapsed = variableAccumulatorNanoseconds;
                variableAccumulatorNanoseconds -= interval;
                simulationNanoseconds += interval;
                entityManager.beginMutationBoundary();
                foreach (moduleIdentifier; initializedModules)
                {
                    DomainModule domainModule = cast(DomainModule)
                        moduleRegistry.activeModule(moduleIdentifier);
                    if (domainModule !is null)
                    {
                        (cast(void) domainModule.variableUpdateDomain(cast(void*) this,
                            accumulatedElapsed));
                    }
                }
                entityManager.endMutationBoundary();
                return interval;
            }
        }

        return 0;
    }

    /// Manually advances simulation while the domain is running.
    ulong advanceManual(ulong deltaNanoseconds)
    {
        if (lifecycleState != DomainLifecycleState.running ||
            configuration.stepMode != DomainStepMode.manual)
        {
            return 0;
        }
        ulong delta = scaledDelta(deltaNanoseconds);
        simulationNanoseconds += delta;
        foreach (moduleIdentifier; initializedModules)
        {
            DomainModule domainModule = cast(DomainModule)
                moduleRegistry.activeModule(moduleIdentifier);
            if (domainModule !is null)
            {
                domainModule.variableUpdateDomain(cast(void*) this, delta);
            }
        }
        return delta;
    }
}

