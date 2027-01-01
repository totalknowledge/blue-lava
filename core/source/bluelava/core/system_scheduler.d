// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.system_scheduler;

import bluelava.core.types : validIdentifier;
import bluelava.core.development : SystemOrigin, runningSystem;
import bluelava.sulfur.native : sulfur_scheduler_run_native;
import core.atomic : atomicLoad, atomicStore, cas;
import core.thread : Thread, thread_attachThis, thread_detachThis;
import std.math : isInfinity, isNaN;

/// Update phases aligned with Domain simulation and Sulfur Runtime execution phases.
enum SystemPhase
{
    preUpdate,
    fixedUpdate,
    update,
    postUpdate,
    prepareRender,
}

/// Threading eligibility of a registered system.
enum SystemExecutionMode
{
    serial,
    parallel,
}

/// Result status for system registration, dependency planning, and execution.
enum SystemStatus
{
    success,
    invalidDescriptor,
    duplicateIdentifier,
    systemNotFound,
    invalidDependency,
    missingDependency,
    circularDependency,
    initializationFailed,
    executionFailed,
    domainDestroyed,
}

/// Authoritative metadata describing a gameplay or simulation system.
struct SystemDescriptor
{
    string identifier;
    string displayName;
    string owningModule;
    SystemPhase phase = SystemPhase.update;
    int priority = 0;
    string[] requiredSystems;
    string[] runAfter;
    string[] runBefore;
    string[] readComponents;
    string[] writeComponents;
    string[] excludedComponents;
    SystemExecutionMode executionMode = SystemExecutionMode.serial;
    double workEstimate = 1.0;
    bool enabled = true;
    /// Changes authoritative state, so it does not run in replica domains (`DomainAuthority.replica`).
    bool authorityOnly;
}

/// One topological wave of systems (either one serial system or N conflict-free parallel systems).
struct SystemWave
{
    bool parallel;
    string[] systemIdentifiers;
}

/// Deterministic topological and conflict-partitioned execution plan for one phase.
struct SystemExecutionPlan
{
    SystemPhase phase;
    string[] orderedSystems;
    SystemWave[] waves;
}

private bool containsIdentifier(const string[] items, string target)
{
    foreach (item; items)
    {
        if (item == target)
        {
            return true;
        }
    }
    return false;
}

public SystemStatus validateSystemDescriptor(const SystemDescriptor descriptor)
{
    if (!validIdentifier(descriptor.identifier) || descriptor.displayName.length == 0)
    {
        return SystemStatus.invalidDescriptor;
    }
    if (descriptor.owningModule.length != 0 && !validIdentifier(descriptor.owningModule))
    {
        return SystemStatus.invalidDescriptor;
    }
    if (descriptor.phase < SystemPhase.preUpdate ||
        descriptor.phase > SystemPhase.prepareRender)
    {
        return SystemStatus.invalidDescriptor;
    }
    if (descriptor.executionMode < SystemExecutionMode.serial ||
        descriptor.executionMode > SystemExecutionMode.parallel)
    {
        return SystemStatus.invalidDescriptor;
    }
    if (isNaN(descriptor.workEstimate) || isInfinity(descriptor.workEstimate) ||
        descriptor.workEstimate <= 0.0)
    {
        return SystemStatus.invalidDescriptor;
    }

    foreach (dep; descriptor.requiredSystems)
    {
        if (!validIdentifier(dep) || dep == descriptor.identifier)
        {
            return SystemStatus.invalidDependency;
        }
    }
    foreach (dep; descriptor.runAfter)
    {
        if (!validIdentifier(dep) || dep == descriptor.identifier ||
            containsIdentifier(descriptor.runBefore, dep))
        {
            return SystemStatus.invalidDependency;
        }
    }
    foreach (dep; descriptor.runBefore)
    {
        if (!validIdentifier(dep) || dep == descriptor.identifier)
        {
            return SystemStatus.invalidDependency;
        }
    }
    foreach (comp; descriptor.readComponents)
    {
        if (!validIdentifier(comp) || containsIdentifier(descriptor.excludedComponents, comp))
        {
            return SystemStatus.invalidDescriptor;
        }
    }
    foreach (comp; descriptor.writeComponents)
    {
        if (!validIdentifier(comp) || containsIdentifier(descriptor.excludedComponents, comp))
        {
            return SystemStatus.invalidDescriptor;
        }
    }
    foreach (comp; descriptor.excludedComponents)
    {
        if (!validIdentifier(comp))
        {
            return SystemStatus.invalidDescriptor;
        }
    }
    return SystemStatus.success;
}

package bool systemsHaveDataConflict(const ref SystemDescriptor left,
    const ref SystemDescriptor right)
{
    foreach (written; left.writeComponents)
    {
        if (containsIdentifier(right.readComponents, written) ||
            containsIdentifier(right.writeComponents, written))
        {
            return true;
        }
    }
    foreach (written; right.writeComponents)
    {
        if (containsIdentifier(left.readComponents, written) ||
            containsIdentifier(left.writeComponents, written))
        {
            return true;
        }
    }
    return false;
}

package SystemStatus buildPhaseExecutionPlan(SystemPhase phase,
    SystemDescriptor[] allDescriptors, out SystemExecutionPlan plan)
{
    plan = SystemExecutionPlan(phase, null, null);
    bool[string] enabledAnyPhase;
    SystemDescriptor[] phaseNodes;
    size_t[string] nodeIndex;

    foreach (desc; allDescriptors)
    {
        if (desc.enabled)
        {
            enabledAnyPhase[desc.identifier] = true;
            if (desc.phase == phase)
            {
                nodeIndex[desc.identifier] = phaseNodes.length;
                phaseNodes ~= desc;
            }
        }
    }

    foreach (ref const node; phaseNodes)
    {
        foreach (req; node.requiredSystems)
        {
            if ((req in enabledAnyPhase) is null)
            {
                return SystemStatus.missingDependency;
            }
        }
    }

    size_t count = phaseNodes.length;
    if (count == 0)
    {
        return SystemStatus.success;
    }

    bool[][] edges = new bool[][](count, count);
    size_t[] inDegree = new size_t[](count);

    foreach (idx, ref const node; phaseNodes)
    {
        foreach (predName; node.runAfter)
        {
            if (auto predIdx = predName in nodeIndex)
            {
                if (!edges[*predIdx][idx])
                {
                    edges[*predIdx][idx] = true;
                    ++inDegree[idx];
                }
            }
        }
        foreach (succName; node.runBefore)
        {
            if (auto succIdx = succName in nodeIndex)
            {
                if (!edges[idx][*succIdx])
                {
                    edges[idx][*succIdx] = true;
                    ++inDegree[*succIdx];
                }
            }
        }
    }

    bool[] scheduled = new bool[](count);
    size_t scheduledCount = 0;

    while (scheduledCount < count)
    {
        size_t[] ready;
        foreach (idx; 0 .. count)
        {
            if (!scheduled[idx] && inDegree[idx] == 0)
            {
                ready ~= idx;
            }
        }
        if (ready.length == 0)
        {
            return SystemStatus.circularDependency;
        }

        // Insertion sort ready nodes by higher priority first, then registration index.
        foreach (i; 1 .. ready.length)
        {
            size_t current = ready[i];
            size_t pos = i;
            while (pos > 0)
            {
                size_t prev = ready[pos - 1];
                bool higher = phaseNodes[current].priority > phaseNodes[prev].priority ||
                    (phaseNodes[current].priority == phaseNodes[prev].priority && current < prev);
                if (!higher)
                {
                    break;
                }
                ready[pos] = prev;
                --pos;
            }
            ready[pos] = current;
        }

        size_t lead = ready[0];
        size_t[] chosen = [lead];
        bool isParallelWave = (phaseNodes[lead].executionMode == SystemExecutionMode.parallel);

        if (isParallelWave)
        {
            size_t[] skipped;
            foreach (rIdx; 1 .. ready.length)
            {
                size_t candidate = ready[rIdx];
                if (phaseNodes[candidate].executionMode != SystemExecutionMode.parallel)
                {
                    skipped ~= candidate;
                    continue;
                }
                bool conflict = false;
                foreach (member; chosen)
                {
                    if (systemsHaveDataConflict(phaseNodes[member], phaseNodes[candidate]))
                    {
                        conflict = true;
                        break;
                    }
                }
                if (!conflict)
                {
                    foreach (earlier; skipped)
                    {
                        if (systemsHaveDataConflict(phaseNodes[earlier], phaseNodes[candidate]))
                        {
                            conflict = true;
                            break;
                        }
                    }
                }
                if (conflict)
                {
                    skipped ~= candidate;
                }
                else
                {
                    chosen ~= candidate;
                }
            }
        }

        string[] waveNames;
        foreach (member; chosen)
        {
            scheduled[member] = true;
            ++scheduledCount;
            waveNames ~= phaseNodes[member].identifier;
            plan.orderedSystems ~= phaseNodes[member].identifier;
            foreach (succ; 0 .. count)
            {
                if (edges[member][succ] && inDegree[succ] > 0)
                {
                    --inDegree[succ];
                }
            }
        }
        plan.waves ~= SystemWave(isParallelWave && chosen.length > 1, waveNames);
    }
    return SystemStatus.success;
}

private struct NativeRangeBatch
{
    SystemOrigin origin;
    void delegate(ulong, ulong, uint) callback;
    shared bool failed;
}

extern(C) private void invokeNativeRange(void* rawUser, ulong first, ulong end, uint worker)
{
    if (rawUser is null || first >= end)
    {
        return;
    }
    bool attachedForeign = (Thread.getThis() is null);
    if (attachedForeign)
    {
        thread_attachThis();
    }
    scope (exit)
    {
        if (attachedForeign)
        {
            thread_detachThis();
        }
    }
    try
    {
        NativeRangeBatch* batch = cast(NativeRangeBatch*) rawUser;
        auto previous = runningSystem;
        runningSystem = batch.origin;
        scope (exit) runningSystem = previous;
        batch.callback(first, end, worker);
    }
    catch (Exception)
    {
        NativeRangeBatch* batch = cast(NativeRangeBatch*) rawUser;
        atomicStore(batch.failed, true);
    }
}

package uint executeScheduledRange(ulong elementCount, double workEstimate,
    scope void delegate(ulong first, ulong end, uint worker) callback, out bool hadFailure)
{
    hadFailure = false;
    if (elementCount == 0 || callback is null)
    {
        return 0;
    }
    NativeRangeBatch batch;
    batch.origin = runningSystem;
    batch.callback = callback;
    double est = workEstimate > 0.0 ? workEstimate : 1.0;
    uint workers = sulfur_scheduler_run_native(elementCount, est,
        &invokeNativeRange, cast(void*) &batch);
    hadFailure = atomicLoad(batch.failed);
    return workers;
}

package bool executeParallelSystemWave(const string[] systemIds, double avgEstimate,
    scope bool delegate(string sysId, uint worker) runner, out string failedId)
{
    failedId = null;
    shared int firstFailedIdx = -1;
    bool rangeException;
    executeScheduledRange(systemIds.length, avgEstimate,
        (ulong first, ulong end, uint worker) {
            foreach (idx; cast(size_t) first .. cast(size_t) end)
            {
                if (!runner(systemIds[idx], worker))
                {
                    cas(&firstFailedIdx, -1, cast(int) idx);
                }
            }
        }, rangeException);
    int failIdx = atomicLoad(firstFailedIdx);
    if (rangeException || failIdx >= 0)
    {
        failedId = failIdx >= 0 ? systemIds[cast(size_t) failIdx] : systemIds[0];
        return false;
    }
    return true;
}
