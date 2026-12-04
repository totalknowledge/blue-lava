// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.component_query;

import bluelava.core.component_pool : ComponentPool;
import bluelava.core.entity : Entity, EntityLifecycleState, EntityManager;
import bluelava.core.types : componentIdentifierOf;
import bluelava.sulfur.native : sulfur_scheduler_run_native;
import core.atomic : atomicStore;
import core.thread : Thread, thread_attachThis, thread_detachThis;
import std.conv : to;

package string buildSerialQueryParams(size_t count)()
{
    string code = "Entity";
    foreach (index; 0 .. count)
    {
        code ~= ", ref Ts[" ~ to!string(index) ~ "]";
    }
    return code;
}

package string buildParallelQueryParams(size_t count)()
{
    string code = "Entity, uint";
    foreach (index; 0 .. count)
    {
        code ~= ", ref Ts[" ~ to!string(index) ~ "]";
    }
    return code;
}

package string buildSerialQueryArgs(size_t count)()
{
    string code = "entity";
    foreach (index; 0 .. count)
    {
        code ~= ", *cast(Ts[" ~ to!string(index) ~ "]*) slots[" ~ to!string(index) ~ "]";
    }
    return code;
}

package string buildParallelQueryArgs(size_t count)()
{
    string code = "row.entity, workerIndex";
    foreach (index; 0 .. count)
    {
        code ~= ", *cast(Ts[" ~ to!string(index) ~ "]*) row.slots[" ~ to!string(index) ~ "]";
    }
    return code;
}

/// Typed visitor signature for serial multi-component dense iteration.
template ComponentQueryVisitor(Ts...)
    if (Ts.length >= 1)
{
    mixin("alias ComponentQueryVisitor = void delegate(" ~
        buildSerialQueryParams!(Ts.length)() ~ ");");
}

/// Typed visitor signature for data-parallel multi-component iteration via Sulfur's scheduler.
template ComponentParallelVisitor(Ts...)
    if (Ts.length >= 1)
{
    mixin("alias ComponentParallelVisitor = void delegate(" ~
        buildParallelQueryParams!(Ts.length)() ~ ");");
}

private struct ParallelQueryRow(size_t N)
{
    Entity entity;
    void*[N] slots;
}

private struct ParallelQueryBatch(Ts...)
{
    ParallelQueryRow!(Ts.length)[] rows;
    ComponentParallelVisitor!Ts visitor;
    shared bool hadException;
}

extern(C) private void executeParallelQuerySlice(Ts...)(void* rawUser,
    ulong first, ulong end, uint workerIndex)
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
        ParallelQueryBatch!Ts* batch = cast(ParallelQueryBatch!Ts*) rawUser;
        foreach (index; cast(size_t) first .. cast(size_t) end)
        {
            auto row = batch.rows[index];
            mixin("batch.visitor(" ~ buildParallelQueryArgs!(Ts.length)() ~ ");");
        }
    }
    catch (Exception)
    {
        ParallelQueryBatch!Ts* batch = cast(ParallelQueryBatch!Ts*) rawUser;
        atomicStore(batch.hadException, true);
    }
}

package Entity[] executeQueryEntities(EntityManager entityManager,
    ref ComponentPool[string] pools, const string[] requiredTypes,
    const string[] excludedTypes, bool includeInactive)
{
    if (entityManager is null || requiredTypes.length == 0)
    {
        return null;
    }
    ComponentPool pivot = null;
    foreach (typeId; requiredTypes)
    {
        ComponentPool* found = typeId in pools;
        if (found is null || (*found).count() == 0)
        {
            return null;
        }
        if (pivot is null || (*found).count() < pivot.count())
        {
            pivot = *found;
        }
    }

    entityManager.beginMutationBoundary();
    scope (exit) entityManager.endMutationBoundary();

    Entity[] matched;
    foreach (entId; pivot.entities())
    {
        Entity entity;
        if (!entityManager.lookup(entId, entity) ||
            (!includeInactive && entity.state() != EntityLifecycleState.active))
        {
            continue;
        }
        bool eligible = true;
        foreach (typeId; requiredTypes)
        {
            if (!pools[typeId].contains(entId))
            {
                eligible = false;
                break;
            }
        }
        if (eligible)
        {
            foreach (excludedId; excludedTypes)
            {
                if (auto exPool = excludedId in pools)
                {
                    if ((*exPool).contains(entId))
                    {
                        eligible = false;
                        break;
                    }
                }
            }
        }
        if (eligible)
        {
            matched ~= entity;
        }
    }
    return matched;
}

package size_t executeForEach(Ts...)(EntityManager entityManager,
    ref ComponentPool[string] pools, scope ComponentQueryVisitor!Ts visitor,
    bool includeInactive)
{
    if (entityManager is null || visitor is null)
    {
        return 0;
    }
    ComponentPool[Ts.length] resolvedPools;
    size_t minCount = size_t.max;
    size_t pivotIndex = 0;
    static foreach (index, T; Ts)
    {
        {
            ComponentPool* found = componentIdentifierOf!T in pools;
            if (found is null || (*found).count() == 0 || (*found).elementSize() != T.sizeof)
            {
                return 0;
            }
            resolvedPools[index] = *found;
            if ((*found).count() < minCount)
            {
                minCount = (*found).count();
                pivotIndex = index;
            }
        }
    }

    entityManager.beginMutationBoundary();
    scope (exit) entityManager.endMutationBoundary();

    size_t visited = 0;
    foreach (entId; resolvedPools[pivotIndex].entities())
    {
        Entity entity;
        if (!entityManager.lookup(entId, entity) ||
            (!includeInactive && entity.state() != EntityLifecycleState.active))
        {
            continue;
        }
        void*[Ts.length] slots;
        bool allMatched = true;
        foreach (index; 0 .. Ts.length)
        {
            slots[index] = resolvedPools[index].getSlot(entId);
            if (slots[index] is null)
            {
                allMatched = false;
                break;
            }
        }
        if (allMatched)
        {
            ++visited;
            mixin("visitor(" ~ buildSerialQueryArgs!(Ts.length)() ~ ");");
        }
    }
    return visited;
}

package size_t executeForEachParallel(Ts...)(EntityManager entityManager,
    ref ComponentPool[string] pools, double workEstimate,
    scope ComponentParallelVisitor!Ts visitor, out uint workersUsed,
    bool includeInactive)
{
    workersUsed = 0;
    if (entityManager is null || visitor is null)
    {
        return 0;
    }
    ComponentPool[Ts.length] resolvedPools;
    size_t minCount = size_t.max;
    size_t pivotIndex = 0;
    static foreach (index, T; Ts)
    {
        {
            ComponentPool* found = componentIdentifierOf!T in pools;
            if (found is null || (*found).count() == 0 || (*found).elementSize() != T.sizeof)
            {
                return 0;
            }
            resolvedPools[index] = *found;
            if ((*found).count() < minCount)
            {
                minCount = (*found).count();
                pivotIndex = index;
            }
        }
    }

    entityManager.beginMutationBoundary();
    scope (exit) entityManager.endMutationBoundary();

    ParallelQueryRow!(Ts.length)[] matchedRows;
    matchedRows.reserve(minCount);
    foreach (entId; resolvedPools[pivotIndex].entities())
    {
        Entity entity;
        if (!entityManager.lookup(entId, entity) ||
            (!includeInactive && entity.state() != EntityLifecycleState.active))
        {
            continue;
        }
        ParallelQueryRow!(Ts.length) row;
        row.entity = entity;
        bool allMatched = true;
        foreach (index; 0 .. Ts.length)
        {
            row.slots[index] = resolvedPools[index].getSlot(entId);
            if (row.slots[index] is null)
            {
                allMatched = false;
                break;
            }
        }
        if (allMatched)
        {
            matchedRows ~= row;
        }
    }

    if (matchedRows.length == 0)
    {
        return 0;
    }

    ParallelQueryBatch!Ts batch;
    batch.rows = matchedRows;
    batch.visitor = visitor;

    bool wasParallel = entityManager.isParallelActive();
    entityManager.setParallelActive(true);
    scope (exit) entityManager.setParallelActive(wasParallel);

    double effectiveEstimate = workEstimate > 0.0 ? workEstimate : 1.0;
    workersUsed = sulfur_scheduler_run_native(cast(ulong) matchedRows.length,
        effectiveEstimate, &executeParallelQuerySlice!Ts, cast(void*) &batch);
    return matchedRows.length;
}
