// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain;

import bluelava.core.modules;
import bluelava.core.types;
import bluelava.sulfur.native;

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

    private this(ModuleRegistry modules, DomainConfig config,
        ulong stableId)
    {
        moduleRegistry = modules;
        configuration = config;
        stableIdentifier = stableId;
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
        if (value < 0.0)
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
        if (lifecycleState != DomainLifecycleState.created &&
            lifecycleState != DomainLifecycleState.stopped)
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
                foreach (moduleIdentifier; initializedModules)
                {
                    DomainModule domainModule = cast(DomainModule)
                        moduleRegistry.activeModule(moduleIdentifier);
                    if (domainModule !is null)
                    {
                        domainModule.fixedUpdateDomain(cast(void*) this, fixedDelta);
                    }
                }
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
                variableAccumulatorNanoseconds -= interval;
                simulationNanoseconds += interval;
                foreach (moduleIdentifier; initializedModules)
                {
                    DomainModule domainModule = cast(DomainModule)
                        moduleRegistry.activeModule(moduleIdentifier);
                    if (domainModule !is null)
                    {
                        domainModule.variableUpdateDomain(cast(void*) this, interval);
                    }
                }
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

extern(C) private sulfurStatus domainRuntimeUpdate(sulfurRuntime* runtime,
    const(sulfurRuntimeContext)* context, void* user)
{
    DomainManager manager = cast(DomainManager) user;
    if (manager !is null && context !is null)
    {
        foreach (domain; manager.enumerate())
        {
            domain.advanceRealTime(context.deltaNs);
        }
    }
    return sulfurStatusSuccess;
}

/// Engine-context-owned domain registry and lifecycle manager.
final class DomainManager
{
    private ModuleRegistry moduleRegistry;
    private Domain[string] domains;
    private string[] identifiers;
    private ulong nextStableIdentifier = 1;
    private sulfurRuntime* nativeRuntime;
    private sulfurRuntimeHook runtimeHook;

    this(ModuleRegistry modules, sulfurRuntime* runtime)
    {
        moduleRegistry = modules;
        nativeRuntime = runtime;
    }

    /// Creates and retains a domain in memory without initializing its modules.
    DomainStatus create(DomainConfig config, out Domain domain)
    {
        domain = null;
        if (!validIdentifier(config.identifier) || config.name.length == 0 ||
            config.description.length == 0 || config.timeScale < 0.0)
        {
            return DomainStatus.invalidConfiguration;
        }
        if ((config.identifier in domains) !is null)
        {
            return DomainStatus.duplicateIdentifier;
        }
        if (config.stepMode == DomainStepMode.fixed &&
            config.fixedDeltaNanoseconds == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        if (config.stepMode == DomainStepMode.variable &&
            config.updateIntervalNanoseconds == 0)
        {
            return DomainStatus.invalidConfiguration;
        }

        ulong stableId = nextStableIdentifier++;
        domain = new Domain(moduleRegistry, config, stableId);
        domains[config.identifier] = domain;
        identifiers ~= config.identifier;

        if (nativeRuntime !is null && runtimeHook == 0)
        {
            sulfur_runtime_hook_add(nativeRuntime, sulfurRuntimePhaseUpdate,
                0, &domainRuntimeUpdate, cast(void*) this, &runtimeHook);
        }
        return DomainStatus.success;
    }

    bool lookup(string identifier, out Domain domain)
    {
        Domain* found = identifier in domains;
        if (found is null)
        {
            domain = null;
            return false;
        }
        domain = *found;
        return true;
    }

    Domain[] enumerate()
    {
        Domain[] result;
        foreach (identifier; identifiers)
        {
            Domain* domain = identifier in domains;
            if (domain !is null)
            {
                result ~= *domain;
            }
        }
        return result;
    }

    size_t count()
    {
        return identifiers.length;
    }

    DomainStatus destroy(string identifier)
    {
        Domain* found = identifier in domains;
        if (found is null)
        {
            return DomainStatus.domainNotFound;
        }
        Domain domain = *found;
        if (domain.state() == DomainLifecycleState.running ||
            domain.state() == DomainLifecycleState.paused)
        {
            DomainStatus stopped = domain.stop();
            if (stopped != DomainStatus.success)
            {
                return stopped;
            }
        }
        domains.remove(identifier);
        foreach (index, registered; identifiers)
        {
            if (registered == identifier)
            {
                identifiers = identifiers[0 .. index] ~ identifiers[index + 1 .. $];
                break;
            }
        }
        return DomainStatus.success;
    }

    void destroyAll()
    {
        foreach (identifier; identifiers)
        {
            destroy(identifier);
        }
    }
}
