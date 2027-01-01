// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.system;

public import bluelava.core.system_scheduler : SystemDescriptor,
    SystemExecutionMode, SystemExecutionPlan, SystemPhase, SystemStatus,
    SystemWave, validateSystemDescriptor;
import bluelava.core.component : ComponentManager, ComponentParallelVisitor,
    ComponentQueryVisitor;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainAuthority;
import bluelava.core.entity : Entity, EntityManager;
import bluelava.core.module_registry : ModuleRegistry;
import bluelava.core.system_scheduler : buildPhaseExecutionPlan,
    executeParallelSystemWave, executeScheduledRange;

/// Execution context supplied to systems during a domain phase update.
struct SystemExecutionContext
{
    Domain domain;
    EntityManager entities;
    ComponentManager components;
    SystemPhase phase;
    ulong deltaNanoseconds;
    uint workerIndex;

    Entity[] queryEntities(const string[] requiredTypes,
        const string[] excludedTypes = null, bool includeInactive = false)
    {
        return components is null
            ? null : components.queryEntities(requiredTypes, excludedTypes, includeInactive);
    }

    size_t forEach(Ts...)(scope ComponentQueryVisitor!Ts visitor, bool includeInactive = false)
        if (Ts.length >= 1)
    {
        return components is null ? 0 : components.forEach!Ts(visitor, includeInactive);
    }

    size_t forEachParallel(Ts...)(double workEstimate,
        scope ComponentParallelVisitor!Ts visitor, out uint workersUsed,
        bool includeInactive = false)
        if (Ts.length >= 1)
    {
        workersUsed = 0;
        return components is null ? 0 : components.forEachParallel!Ts(
            workEstimate, visitor, workersUsed, includeInactive);
    }

    size_t forEachParallel(Ts...)(double workEstimate,
        scope ComponentParallelVisitor!Ts visitor, bool includeInactive = false)
        if (Ts.length >= 1)
    {
        uint ignoredWorkers;
        return forEachParallel!Ts(workEstimate, visitor, ignoredWorkers, includeInactive);
    }

    uint runParallelRange(ulong elementCount, double workEstimate,
        scope void delegate(ulong first, ulong end, uint worker) callback)
    {
        if (elementCount == 0 || callback is null)
        {
            return 0;
        }
        bool wasParallel = entities !is null && entities.isParallelActive();
        if (entities !is null)
        {
            entities.setParallelActive(true);
        }
        scope (exit)
        {
            if (entities !is null)
            {
                entities.setParallelActive(wasParallel);
            }
        }
        bool failed;
        return executeScheduledRange(elementCount, workEstimate, callback, failed);
    }
}

/// Core execution contract for object-based domain systems.
interface DomainSystem
{
    bool executeSystem(ref SystemExecutionContext context);
}

/// Optional initialization and teardown hooks for stateful domain systems.
interface SystemLifecycle
{
    bool initializeSystem(Domain domain);
    void shutdownSystem(Domain domain);
}

alias SystemExecuteDelegate = bool delegate(ref SystemExecutionContext context);

extern(C)
{
    alias NativeSystemExecuteFn = bool function(void* domain,
        ulong deltaNanoseconds, uint workerIndex, void* userData);
}

private struct RegisteredSystemEntry
{
    SystemDescriptor descriptor;
    DomainSystem instance;
    SystemExecuteDelegate callback;
    NativeSystemExecuteFn nativeCallback;
    void* nativeUserData;
    bool initialized;
    ulong activationRevision;

    bool invoke(Domain owningDomain, SystemPhase phase, ulong deltaNs, uint workerIdx)
    {
        import bluelava.core.development : SimulationProfiler, SystemOrigin, runningSystem;
        import core.time : MonoTime;
        import std.conv : to;
        auto engine = owningDomain is null ? null : owningDomain.owningContext();
        auto profiler = engine is null ? null : cast(SimulationProfiler)engine.development().profiler;
        SystemOrigin previous;
        MonoTime start;
        ulong cpu;
        if (profiler !is null)
        {
            previous = runningSystem;
            runningSystem = SystemOrigin(owningDomain.identifier(), descriptor.identifier, phase.to!string);
            cpu = profiler.cpuNow();
            start = MonoTime.currTime;
        }
        scope (exit) if (profiler !is null)
        {
            auto elapsed = (MonoTime.currTime - start).total!"nsecs";
            auto origin = runningSystem;
            runningSystem = previous;
            profiler.invocation(origin, elapsed, cpu, profiler.cpuNow(),
                descriptor.executionMode == SystemExecutionMode.parallel);
        }
        SystemExecutionContext ctx;
        ctx.domain = owningDomain;
        ctx.entities = owningDomain is null ? null : owningDomain.entities();
        ctx.components = owningDomain is null ? null : owningDomain.components();
        ctx.phase = phase;
        ctx.deltaNanoseconds = deltaNs;
        ctx.workerIndex = workerIdx;

        if (instance !is null)
        {
            return instance.executeSystem(ctx);
        }
        if (callback !is null)
        {
            return callback(ctx);
        }
        if (nativeCallback !is null)
        {
            return nativeCallback(cast(void*) owningDomain, deltaNs, workerIdx, nativeUserData);
        }
        return false;
    }
}

/// Domain-owned system registry, dependency wave planner, and Sulfur scheduler coordinator.
final class SystemManager
{
    private Domain owningDomain;
    private ModuleRegistry moduleRegistry;
    private RegisteredSystemEntry[string] entries;
    private string[] registrationOrder;
    private SystemExecutionPlan[uint] cachedPlans;
    private bool[uint] planValid;
    private bool destroyed;
    private bool executing;
    private SystemStatus lastOperationStatus = SystemStatus.success;
    private string failedSystemIdentifier;

    this(Domain domain, ModuleRegistry modules)
    {
        owningDomain = domain;
        moduleRegistry = modules;
    }

    size_t count() const { return registrationOrder.length; }
    SystemStatus lastStatus() const { return lastOperationStatus; }
    string lastFailedSystem() const { return failedSystemIdentifier; }

    private void invalidatePlans()
    {
        planValid.clear();
        cachedPlans.clear();
    }

    private ulong nextActivationRevision = 1;

    private SystemStatus registerInternal(SystemDescriptor descriptor,
        DomainSystem instance, SystemExecuteDelegate callback,
        NativeSystemExecuteFn nativeFn, void* nativeUser)
    {
        if (destroyed)
        {
            return SystemStatus.domainDestroyed;
        }
        if (executing)
        {
            return SystemStatus.executionFailed;
        }
        SystemStatus valid = validateSystemDescriptor(descriptor);
        if (valid != SystemStatus.success)
        {
            return valid;
        }
        if ((descriptor.identifier in entries) !is null)
        {
            return SystemStatus.duplicateIdentifier;
        }

        RegisteredSystemEntry entry;
        entry.descriptor = descriptor;
        entry.instance = instance;
        entry.callback = callback;
        entry.nativeCallback = nativeFn;
        entry.nativeUserData = nativeUser;

        if (auto lifecycle = cast(SystemLifecycle) instance)
        {
            if (!lifecycle.initializeSystem(owningDomain))
            {
                failedSystemIdentifier = descriptor.identifier;
                lastOperationStatus = SystemStatus.initializationFailed;
                return SystemStatus.initializationFailed;
            }
            entry.initialized = true;
        }

        if (moduleRegistry !is null && descriptor.owningModule.length != 0)
        {
            moduleRegistry.retainDomainResource(descriptor.owningModule);
        }
        entry.activationRevision = nextActivationRevision++;
        entries[descriptor.identifier] = entry;
        registrationOrder ~= descriptor.identifier;
        invalidatePlans();
        return SystemStatus.success;
    }

    SystemStatus register(SystemDescriptor descriptor, DomainSystem instance)
    {
        if (instance is null)
        {
            return SystemStatus.invalidDescriptor;
        }
        return registerInternal(descriptor, instance, null, null, null);
    }

    SystemStatus register(SystemDescriptor descriptor, SystemExecuteDelegate callback)
    {
        if (callback is null)
        {
            return SystemStatus.invalidDescriptor;
        }
        return registerInternal(descriptor, null, callback, null, null);
    }

    SystemStatus registerNative(SystemDescriptor descriptor,
        NativeSystemExecuteFn callback, void* userData = null)
    {
        if (callback is null)
        {
            return SystemStatus.invalidDescriptor;
        }
        return registerInternal(descriptor, null, null, callback, userData);
    }

    private void shutdownEntry(ref RegisteredSystemEntry entry)
    {
        if (entry.initialized)
        {
            entry.initialized = false;
            if (auto lifecycle = cast(SystemLifecycle) entry.instance)
            {
                lifecycle.shutdownSystem(owningDomain);
            }
        }
        if (moduleRegistry !is null && entry.descriptor.owningModule.length != 0)
        {
            moduleRegistry.releaseDomainResource(entry.descriptor.owningModule);
        }
    }

    SystemStatus unregister(string identifier)
    {
        if (destroyed)
        {
            return SystemStatus.domainDestroyed;
        }
        if (executing)
        {
            return SystemStatus.executionFailed;
        }
        RegisteredSystemEntry* found = identifier in entries;
        if (found is null)
        {
            return SystemStatus.systemNotFound;
        }
        RegisteredSystemEntry removed = *found;
        entries.remove(identifier);
        foreach (index, existing; registrationOrder)
        {
            if (existing == identifier)
            {
                registrationOrder = registrationOrder[0 .. index] ~ registrationOrder[index + 1 .. $];
                break;
            }
        }
        shutdownEntry(removed);
        invalidatePlans();
        return SystemStatus.success;
    }

    SystemStatus unregisterModule(string moduleIdentifier)
    {
        if (destroyed)
        {
            return SystemStatus.domainDestroyed;
        }
        if (executing)
        {
            return SystemStatus.executionFailed;
        }
        string[] matching;
        foreach (id; registrationOrder)
        {
            if (entries[id].descriptor.owningModule == moduleIdentifier)
            {
                matching ~= id;
            }
        }
        foreach_reverse (id; matching)
        {
            unregister(id);
        }
        return SystemStatus.success;
    }

    SystemStatus setEnabled(string identifier, bool enabled)
    {
        if (destroyed)
        {
            return SystemStatus.domainDestroyed;
        }
        if (executing)
        {
            return SystemStatus.executionFailed;
        }
        RegisteredSystemEntry* found = identifier in entries;
        if (found is null)
        {
            return SystemStatus.systemNotFound;
        }
        found.descriptor.enabled = enabled;
        found.activationRevision = nextActivationRevision++;
        invalidatePlans();
        return SystemStatus.success;
    }

    bool isEnabled(string identifier) const
    {
        const(RegisteredSystemEntry)* found = identifier in entries;
        return found !is null && found.descriptor.enabled;
    }

    ulong activationRevision(string identifier) const
    {
        auto found = identifier in entries;
        return found is null ? 0 : found.activationRevision;
    }

    bool lookup(string identifier, out SystemDescriptor descriptor)
    {
        RegisteredSystemEntry* found = identifier in entries;
        if (found is null)
        {
            descriptor = SystemDescriptor.init;
            return false;
        }
        descriptor = found.descriptor;
        return true;
    }

    SystemDescriptor[] enumerate()
    {
        SystemDescriptor[] list;
        foreach (id; registrationOrder)
        {
            if (auto found = id in entries)
            {
                list ~= found.descriptor;
            }
        }
        return list;
    }

    SystemStatus buildPlan(SystemPhase phase, out SystemExecutionPlan plan)
    {
        if (destroyed)
        {
            plan = SystemExecutionPlan.init;
            return SystemStatus.domainDestroyed;
        }
        uint key = cast(uint) phase;
        if (auto valid = key in planValid)
        {
            if (*valid)
            {
                plan = cachedPlans[key];
                return SystemStatus.success;
            }
        }
        SystemDescriptor[] descriptors = enumerate();
        if (owningDomain !is null && owningDomain.authority() == DomainAuthority.replica)
        {
            foreach (ref descriptor; descriptors)
            {
                if (descriptor.authorityOnly)
                {
                    descriptor.enabled = false;
                }
            }
        }
        SystemStatus st = buildPhaseExecutionPlan(phase, descriptors, plan);
        if (st == SystemStatus.success)
        {
            cachedPlans[key] = plan;
            planValid[key] = true;
        }
        return st;
    }

    SystemStatus executePhase(SystemPhase phase, ulong deltaNanoseconds)
    {
        if (destroyed)
        {
            return SystemStatus.domainDestroyed;
        }
        if (executing)
        {
            return SystemStatus.executionFailed;
        }
        SystemExecutionPlan plan;
        SystemStatus planSt = buildPlan(phase, plan);
        if (planSt != SystemStatus.success)
        {
            lastOperationStatus = planSt;
            failedSystemIdentifier = null;
            return planSt;
        }
        if (plan.waves.length == 0)
        {
            lastOperationStatus = SystemStatus.success;
            failedSystemIdentifier = null;
            return SystemStatus.success;
        }

        executing = true;
        scope (exit) executing = false;
        lastOperationStatus = SystemStatus.success;
        failedSystemIdentifier = null;

        EntityManager entMgr = owningDomain is null ? null : owningDomain.entities();
        foreach (ref const wave; plan.waves)
        {
            if (entMgr !is null)
            {
                entMgr.beginMutationBoundary();
            }
            bool waveOk = true;
            string waveFailureId = null;

            if (!wave.parallel || wave.systemIdentifiers.length == 1)
            {
                string sysId = wave.systemIdentifiers[0];
                if (auto found = sysId in entries)
                {
                    try
                    {
                        waveOk = found.invoke(owningDomain, phase, deltaNanoseconds, 0u);
                    }
                    catch (Exception)
                    {
                        waveOk = false;
                    }
                    if (!waveOk)
                    {
                        waveFailureId = sysId;
                    }
                }
            }
            else
            {
                if (entMgr !is null) { entMgr.setParallelActive(true); }
                double totalEst = 0.0;
                foreach (sysId; wave.systemIdentifiers)
                {
                    totalEst += entries[sysId].descriptor.workEstimate;
                }
                double avgEst = totalEst / cast(double) wave.systemIdentifiers.length;
                waveOk = executeParallelSystemWave(wave.systemIdentifiers, avgEst,
                    (string sysId, uint worker) => entries[sysId].invoke(
                        owningDomain, phase, deltaNanoseconds, worker),
                    waveFailureId);
                if (entMgr !is null) { entMgr.setParallelActive(false); }
            }

            if (entMgr !is null)
            {
                entMgr.endMutationBoundary();
            }
            if (!waveOk)
            {
                failedSystemIdentifier = waveFailureId;
                lastOperationStatus = SystemStatus.executionFailed;
                return SystemStatus.executionFailed;
            }
        }
        return SystemStatus.success;
    }

    package void destroyAll()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        invalidatePlans();
        foreach_reverse (id; registrationOrder)
        {
            if (auto found = id in entries)
            {
                shutdownEntry(*found);
            }
        }
        entries.clear();
        registrationOrder = null;
    }
}
