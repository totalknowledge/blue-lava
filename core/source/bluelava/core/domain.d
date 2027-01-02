// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain;

public import bluelava.core.domain_types;
import bluelava.core.component : ComponentManager;
import bluelava.core.context : EngineContext;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.system : SystemManager, SystemPhase, SystemStatus;
import bluelava.sulfur.native;

/// Independent simulation and ownership context.
///
/// A domain created by an `EngineContext` holds a strong reference to that context, so the
/// context and its Sulfur Runtime stay reachable for as long as the domain is. The context does
/// not release its native resources on collection; they are released only by
/// `EngineContext.destroy()`, which destroys every domain first.
final class Domain
{
    private DomainConfig configuration;
    private ulong stableIdentifier;
    private ulong contextIdentifier;
    private DomainLifecycleState lifecycleState = DomainLifecycleState.created;
    private ulong elapsedRealNanoseconds;
    private ulong lifecycleRevision;
    private ulong simulationNanoseconds;
    private ulong fixedAccumulatorNanoseconds;
    private ulong variableAccumulatorNanoseconds;
    private ulong completedUpdateCount;
    private ModuleRegistry moduleRegistry;
    private void*[string] moduleState;
    private string[] initializedModules;
    private EntityManager entityManager;
    private ComponentManager componentManager;
    private SystemManager systemManager;
    private sulfur_runtime* nativeRuntime;
    private EngineContext owner;
    private void delegate(string) onDestroyedCallback;
    private bool inLifecycleTransition;
    private DomainStatus lastOperationStatus = DomainStatus.success;
    private string failedModuleName;
    private DomainAuthority domainAuthority = DomainAuthority.authoritative;

    this(ModuleRegistry modules, DomainConfig config,
        ulong stableId, ulong owningContextId, sulfur_runtime* runtime,
        EngineContext owningContext, void delegate(string) onDestroyed = null)
    {
        owner = owningContext;
        moduleRegistry = modules;
        configuration = config;
        configuration.scripts = config.scripts.dup;
        stableIdentifier = stableId;
        contextIdentifier = owningContextId;
        nativeRuntime = runtime;
        onDestroyedCallback = onDestroyed;
        entityManager = new EntityManager(config.identifier, stableId,
            owningContextId, runtime);
        componentManager = new ComponentManager(
            modules is null ? null : modules.types(), entityManager, runtime);
        systemManager = new SystemManager(this, modules);
    }

    this(ModuleRegistry modules, DomainConfig config,
        ulong stableId, sulfur_runtime* runtime)
    {
        this(modules, config, stableId, 1UL, runtime, null, null);
    }

    /// Engine context that created this domain, or null for a domain constructed without one.
    EngineContext owningContext() { return owner; }

    EntityManager entities() { return entityManager; }
    ComponentManager components() { return componentManager; }
    SystemManager systems() { return systemManager; }
    string identifier() const { return configuration.identifier; }
    string name() const { return configuration.name; }
    string description() const { return configuration.description; }
    DomainConfig config() const
    {
        auto copy = configuration;
        return DomainConfig(copy.identifier, copy.name, copy.description, copy.timeScale,
            copy.fixedDeltaNanoseconds, copy.updateIntervalNanoseconds, copy.maxElapsedNanoseconds,
            copy.maxFixedSteps, copy.stepMode, copy.scripts.dup);
    }
    DomainStepMode stepMode() const { return configuration.stepMode; }
    ulong id() const { return stableIdentifier; }
    ulong contextId() const { return contextIdentifier; }
    DomainLifecycleState state() const { return lifecycleState; }
    ulong stateRevision() const { return lifecycleRevision; }
    ulong elapsedSimulationNanoseconds() const { return simulationNanoseconds; }
    ulong elapsedRealNanosecondsValue() const { return elapsedRealNanoseconds; }
    ulong fixedRemainderNanoseconds() const { return fixedAccumulatorNanoseconds; }
    ulong variableRemainderNanoseconds() const { return variableAccumulatorNanoseconds; }
    /// How many updates of this domain have completed since it was created. Time alone cannot tell, because
    /// variable updates differ in length. An update that still runs is not counted.
    ulong completedUpdates() const { return completedUpdateCount; }
    double timeScale() const { return configuration.timeScale; }
    ulong maxElapsedNanoseconds() const { return configuration.maxElapsedNanoseconds; }
    uint maxFixedSteps() const { return configuration.maxFixedSteps; }
    DomainStatus lastStatus() const { return lastOperationStatus; }
    DomainAuthority authority() const { return domainAuthority; }

    /// Marks the domain as authoritative or as a replica of a remote authority. Only a domain that
    /// has not started yet may change, so its modules, systems and scripts see one authority for
    /// their whole lifetime.
    DomainStatus setAuthority(DomainAuthority value)
    {
        if (lifecycleState != DomainLifecycleState.created)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        domainAuthority = value;
        return DomainStatus.success;
    }
    string lastFailedModule() const { return failedModuleName; }

    DomainStatus setTimeScale(double value)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (!isValidTimeScale(value))
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.timeScale = value;
        return DomainStatus.success;
    }

    DomainStatus setFixedDeltaNanoseconds(ulong value)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (configuration.stepMode == DomainStepMode.fixed && value == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.fixedDeltaNanoseconds = value;
        return DomainStatus.success;
    }

    DomainStatus setUpdateIntervalNanoseconds(ulong value)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (configuration.stepMode == DomainStepMode.variable && value == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.updateIntervalNanoseconds = value;
        return DomainStatus.success;
    }

    DomainStatus setMaxElapsedNanoseconds(ulong value)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        configuration.maxElapsedNanoseconds = value;
        return DomainStatus.success;
    }

    DomainStatus setMaxFixedSteps(uint value)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (configuration.stepMode == DomainStepMode.fixed && value == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.maxFixedSteps = value;
        return DomainStatus.success;
    }

    DomainStatus setStepMode(DomainStepMode mode)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        DomainConfig candidate = configuration;
        candidate.stepMode = mode;
        if (!validateDomainConfig(candidate))
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.stepMode = mode;
        return DomainStatus.success;
    }

    DomainStatus applyRestoredConfig(const DomainConfig candidate)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (candidate.identifier != configuration.identifier || !validateDomainConfig(candidate))
        {
            return DomainStatus.invalidConfiguration;
        }
        configuration.name = candidate.name;
        configuration.description = candidate.description;
        configuration.timeScale = candidate.timeScale;
        configuration.fixedDeltaNanoseconds = candidate.fixedDeltaNanoseconds;
        configuration.updateIntervalNanoseconds = candidate.updateIntervalNanoseconds;
        configuration.maxElapsedNanoseconds = candidate.maxElapsedNanoseconds;
        configuration.maxFixedSteps = candidate.maxFixedSteps;
        configuration.stepMode = candidate.stepMode;
        configuration.scripts = candidate.scripts.dup;
        return DomainStatus.success;
    }

    DomainStatus restoreTimingState(ulong elapsedReal, ulong simNanoseconds,
        ulong fixedRemainder, ulong variableRemainder)
    {
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        elapsedRealNanoseconds = elapsedReal;
        simulationNanoseconds = simNanoseconds;
        fixedAccumulatorNanoseconds = fixedRemainder;
        variableAccumulatorNanoseconds = variableRemainder;
        return DomainStatus.success;
    }

    void* moduleStateValue(string moduleIdentifier)
    {
        void** found = moduleIdentifier in moduleState;
        return found is null ? null : *found;
    }

    void setModuleStateValue(string moduleIdentifier, void* stateVal)
    {
        if (lifecycleState != DomainLifecycleState.destroyed)
        {
            moduleState[moduleIdentifier] = stateVal;
        }
    }

    void releaseModuleStateValue(string moduleIdentifier)
    {
        moduleState.remove(moduleIdentifier);
    }

    DomainStatus start()
    {
        if (inLifecycleTransition ||
            (lifecycleState != DomainLifecycleState.created &&
             lifecycleState != DomainLifecycleState.stopped))
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        inLifecycleTransition = true;
        scope (exit) inLifecycleTransition = false;

        lastOperationStatus = DomainStatus.success;
        failedModuleName = null;
        lifecycleState = DomainLifecycleState.initializing;
        ++lifecycleRevision;
        entityManager.beginMutationBoundary();
        scope (exit) entityManager.endMutationBoundary();

        string[] initSucceeded;
        string[] activeIds = moduleRegistry is null
            ? null : moduleRegistry.activeModuleIdentifiers();
        foreach (modId; activeIds)
        {
            moduleRegistry.retainDomainResource(modId);
            DomainModule domMod = lookupActiveDomainModule(moduleRegistry, modId);
            if (domMod !is null && !domMod.initializeDomain(cast(void*) this))
            {
                failedModuleName = modId;
                lastOperationStatus = DomainStatus.initializationFailed;
                moduleState.remove(modId);
                moduleRegistry.releaseDomainResource(modId);
                rollbackInitializedDomainModules(moduleRegistry, cast(void*) this,
                    initSucceeded, moduleState);
                lifecycleState = DomainLifecycleState.stopped;
                ++lifecycleRevision;
                return DomainStatus.initializationFailed;
            }
            initSucceeded ~= modId;
        }

        string[] startSucceeded;
        foreach (modId; initSucceeded)
        {
            DomainModule domMod = lookupActiveDomainModule(moduleRegistry, modId);
            if (domMod !is null && !domMod.startDomain(cast(void*) this))
            {
                failedModuleName = modId;
                lastOperationStatus = DomainStatus.initializationFailed;
                foreach_reverse (startedId; startSucceeded)
                {
                    DomainModule startedMod = lookupActiveDomainModule(moduleRegistry, startedId);
                    if (startedMod !is null)
                    {
                        (cast(void) startedMod.stopDomain(cast(void*) this));
                    }
                }
                rollbackInitializedDomainModules(moduleRegistry, cast(void*) this,
                    initSucceeded, moduleState);
                lifecycleState = DomainLifecycleState.stopped;
                ++lifecycleRevision;
                return DomainStatus.initializationFailed;
            }
            startSucceeded ~= modId;
        }

        initializedModules = initSucceeded;
        lifecycleState = DomainLifecycleState.running;
        ++lifecycleRevision;
        return DomainStatus.success;
    }

    DomainStatus pause()
    {
        if (inLifecycleTransition || lifecycleState != DomainLifecycleState.running)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        inLifecycleTransition = true;
        scope (exit) inLifecycleTransition = false;
        entityManager.beginMutationBoundary();
        scope (exit) entityManager.endMutationBoundary();

        DomainStatus status = pauseDomainModules(moduleRegistry, cast(void*) this,
            initializedModules, failedModuleName);
        lastOperationStatus = status;
        if (status == DomainStatus.success)
        {
            lifecycleState = DomainLifecycleState.paused;
            ++lifecycleRevision;
        }
        return status;
    }

    DomainStatus resume()
    {
        if (inLifecycleTransition || lifecycleState != DomainLifecycleState.paused)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        inLifecycleTransition = true;
        scope (exit) inLifecycleTransition = false;
        entityManager.beginMutationBoundary();
        scope (exit) entityManager.endMutationBoundary();

        DomainStatus status = resumeDomainModules(moduleRegistry, cast(void*) this,
            initializedModules, failedModuleName);
        lastOperationStatus = status;
        if (status == DomainStatus.success)
        {
            lifecycleState = DomainLifecycleState.running;
            ++lifecycleRevision;
        }
        return status;
    }

    DomainStatus stop()
    {
        if (inLifecycleTransition)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (lifecycleState == DomainLifecycleState.stopped)
        {
            return DomainStatus.success;
        }
        if (lifecycleState != DomainLifecycleState.running &&
            lifecycleState != DomainLifecycleState.paused)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        inLifecycleTransition = true;
        scope (exit) inLifecycleTransition = false;
        entityManager.beginMutationBoundary();
        scope (exit) entityManager.endMutationBoundary();

        lifecycleState = DomainLifecycleState.stopping;
        ++lifecycleRevision;
        DomainStatus status = stopAndDestroyDomainModules(moduleRegistry,
            cast(void*) this, initializedModules, moduleState, failedModuleName);
        initializedModules = null;
        fixedAccumulatorNanoseconds = 0;
        variableAccumulatorNanoseconds = 0;
        lifecycleState = DomainLifecycleState.stopped;
        ++lifecycleRevision;
        lastOperationStatus = status;
        return status;
    }

    DomainStatus destroy()
    {
        if (inLifecycleTransition)
        {
            return DomainStatus.invalidLifecycleTransition;
        }
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return DomainStatus.success;
        }
        DomainStatus stopResult = DomainStatus.success;
        if (lifecycleState == DomainLifecycleState.running ||
            lifecycleState == DomainLifecycleState.paused)
        {
            stopResult = stop();
        }
        inLifecycleTransition = true;
        scope (exit) inLifecycleTransition = false;

        systemManager.destroyAll();
        entityManager.destroyAll();
        moduleState.clear();
        lifecycleState = DomainLifecycleState.destroyed;
        ++lifecycleRevision;
        emitDestroyed();
        if (onDestroyedCallback !is null)
        {
            auto cb = onDestroyedCallback;
            onDestroyedCallback = null;
            cb(configuration.identifier);
        }
        lastOperationStatus = stopResult;
        return stopResult;
    }

    package void forceTerminalDestroy()
    {
        onDestroyedCallback = null;
        if (lifecycleState == DomainLifecycleState.destroyed)
        {
            return;
        }
        if (initializedModules.length != 0)
        {
            string ignoredFailure;
            (cast(void) stopAndDestroyDomainModules(moduleRegistry, cast(void*) this,
                initializedModules, moduleState, ignoredFailure));
            initializedModules = null;
        }
        systemManager.destroyAll();
        entityManager.destroyAll();
        moduleState.clear();
        lifecycleState = DomainLifecycleState.destroyed;
        ++lifecycleRevision;
        emitDestroyed();
    }

    private void emitDestroyed()
    {
        if (nativeRuntime is null)
        {
            return;
        }
        sulfur_event_context* events;
        if (sulfur_runtime_get_events(nativeRuntime, &events) != SULFUR_STATUS_SUCCESS || events is null)
        {
            return;
        }
        DomainDestroyedEvent payload = DomainDestroyedEvent(contextIdentifier, stableIdentifier);
        cast(void) sulfur_event_emit(events, cast(sulfur_event_type*) &domainDestroyedEventType, &payload);
    }

    private bool runSystemPhases(const SystemPhase[] phases, ulong stepDelta)
    {
        foreach (phase; phases)
        {
            if (systemManager.executePhase(phase, stepDelta) != SystemStatus.success)
            {
                failedModuleName = systemManager.lastFailedSystem();
                lastOperationStatus = DomainStatus.updateFailed;
                return false;
            }
        }
        return true;
    }

    package bool executePrepareRender(ulong deltaNanoseconds)
    {
        if (inLifecycleTransition || lifecycleState != DomainLifecycleState.running)
        {
            return true;
        }
        static immutable SystemPhase[1] renderPhase = [SystemPhase.prepareRender];
        return runSystemPhases(renderPhase, deltaNanoseconds);
    }

    private bool dispatchUpdateStep(bool fixedStep, ulong stepDelta, bool isManual = false)
    {
        static immutable SystemPhase[1] fixedPhases = [SystemPhase.fixedUpdate];
        static immutable SystemPhase[3] varPhases = [
            SystemPhase.preUpdate, SystemPhase.update, SystemPhase.postUpdate];
        static immutable SystemPhase[4] manualPhases = [
            SystemPhase.preUpdate, SystemPhase.fixedUpdate,
            SystemPhase.update, SystemPhase.postUpdate];
        const(SystemPhase)[] phases = isManual ? manualPhases[]
            : (fixedStep ? fixedPhases[] : varPhases[]);
        if (!runSystemPhases(phases, stepDelta)) { return false; }

        entityManager.beginMutationBoundary();
        scope (exit) entityManager.endMutationBoundary();
        foreach (modId; initializedModules)
        {
            DomainModule domMod = lookupActiveDomainModule(moduleRegistry, modId);
            if (domMod is null) { continue; }
            bool ok = fixedStep
                ? domMod.fixedUpdateDomain(cast(void*) this, stepDelta)
                : domMod.variableUpdateDomain(cast(void*) this, stepDelta);
            if (!ok)
            {
                failedModuleName = modId;
                lastOperationStatus = DomainStatus.updateFailed;
                return false;
            }
        }
        ++completedUpdateCount;
        return true;
    }

    ulong advanceRealTime(ulong realDeltaNanoseconds)
    {
        if (inLifecycleTransition || lifecycleState != DomainLifecycleState.running)
        {
            return 0;
        }
        lastOperationStatus = DomainStatus.success;
        failedModuleName = null;
        elapsedRealNanoseconds = saturatingAddNanoseconds(
            elapsedRealNanoseconds, realDeltaNanoseconds);
        if (configuration.stepMode == DomainStepMode.manual)
        {
            return 0;
        }

        ulong delta = computeScaledDomainDelta(configuration, realDeltaNanoseconds, true);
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
            fixedAccumulatorNanoseconds = saturatingAddNanoseconds(
                fixedAccumulatorNanoseconds, delta);
            uint stepCap = configuration.maxFixedSteps > 0 ? configuration.maxFixedSteps : 64u;
            ulong updates = 0;
            while (fixedAccumulatorNanoseconds >= fixedDelta && updates < stepCap)
            {
                fixedAccumulatorNanoseconds -= fixedDelta;
                simulationNanoseconds = saturatingAddNanoseconds(
                    simulationNanoseconds, fixedDelta);
                bool stepOk = dispatchUpdateStep(true, fixedDelta);
                ++updates;
                if (!stepOk || lifecycleState != DomainLifecycleState.running)
                {
                    return updates;
                }
            }
            if (fixedAccumulatorNanoseconds >= fixedDelta)
            {
                fixedAccumulatorNanoseconds %= fixedDelta;
            }
            return updates;
        }

        if (configuration.stepMode == DomainStepMode.variable)
        {
            ulong interval = configuration.updateIntervalNanoseconds;
            if (interval == 0)
            {
                return 0;
            }
            variableAccumulatorNanoseconds = saturatingAddNanoseconds(
                variableAccumulatorNanoseconds, delta);
            if (variableAccumulatorNanoseconds >= interval)
            {
                ulong stepDelta = variableAccumulatorNanoseconds;
                variableAccumulatorNanoseconds = 0;
                simulationNanoseconds = saturatingAddNanoseconds(
                    simulationNanoseconds, stepDelta);
                dispatchUpdateStep(false, stepDelta);
                return stepDelta;
            }
        }
        return 0;
    }

    /// Advances a running domain by exactly one update, whatever time has passed: a fixed domain by its
    /// fixed step and a variable one by its update interval. A manual domain only its owner advances.
    /// Returns the simulated time, or 0 when nothing ran.
    package ulong advanceOneStep(ulong realDeltaNanoseconds)
    {
        if (inLifecycleTransition || lifecycleState != DomainLifecycleState.running)
        {
            return 0;
        }
        lastOperationStatus = DomainStatus.success;
        failedModuleName = null;
        const bool fixed = configuration.stepMode == DomainStepMode.fixed;
        const ulong stepDelta = fixed ? configuration.fixedDeltaNanoseconds : configuration.updateIntervalNanoseconds;
        if (configuration.stepMode == DomainStepMode.manual || stepDelta == 0 || configuration.timeScale == 0)
        {
            return 0;
        }
        elapsedRealNanoseconds = saturatingAddNanoseconds(elapsedRealNanoseconds, realDeltaNanoseconds);
        simulationNanoseconds = saturatingAddNanoseconds(simulationNanoseconds, stepDelta);
        cast(void) dispatchUpdateStep(fixed, stepDelta);
        return stepDelta;
    }

    ulong advanceManual(ulong deltaNanoseconds)
    {
        if (inLifecycleTransition ||
            lifecycleState != DomainLifecycleState.running ||
            configuration.stepMode != DomainStepMode.manual)
        {
            return 0;
        }
        lastOperationStatus = DomainStatus.success;
        failedModuleName = null;
        elapsedRealNanoseconds = saturatingAddNanoseconds(
            elapsedRealNanoseconds, deltaNanoseconds);
        ulong delta = computeScaledDomainDelta(configuration, deltaNanoseconds, false);
        if (delta == 0)
        {
            return 0;
        }
        simulationNanoseconds = saturatingAddNanoseconds(simulationNanoseconds, delta);
        dispatchUpdateStep(false, delta, true);
        return delta;
    }
}
