// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.component;

public import bluelava.core.component_pool : ComponentLifecycleEvent,
    ComponentLifecycleEventKind, ComponentOperationOutcome, ComponentOperationState,
    ComponentStatus, componentLifecycleEventType;
public import bluelava.core.component_query : ComponentParallelVisitor,
    ComponentQueryVisitor;
import bluelava.core.component_pool : ComponentOperationQueue, ComponentPool,
    PendingComponentKey, PendingComponentOp, PendingComponentOpKind,
    emitComponentLifecycleEvent, flushComponentQueue, lookupComponentDescriptor,
    mapEntityToComponentStatus, removeEntityFromAllPools;
import bluelava.core.component_query : executeForEach, executeForEachParallel,
    executeQueryEntities;
import bluelava.core.entity : Entity, EntityCompanionHooks, EntityManager,
    EntityReference, EntityStatus, ParallelLockGuard;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : PropertyValue, TypeCategory, TypeDescriptor,
    TypeRegistrationStatus, componentIdentifierOf;
import bluelava.sulfur.native;

/// Copies a component value into GC-scanned memory. `idup` on bytes allocates a
/// no-scan block, which would hide references (strings, arrays) the component holds.
private immutable(ubyte)[] scannedCopy(const(ubyte)[] bytes)
{
    import core.memory : GC;
    import core.stdc.string : memcpy;
    ubyte* block = cast(ubyte*) GC.malloc(bytes.length, 0);
    memcpy(block, bytes.ptr, bytes.length);
    return cast(immutable(ubyte)[]) block[0 .. bytes.length];
}

/// Domain-owned component storage, metadata property bridge, and dense query manager.
final class ComponentManager
{
    private TypeRegistry typeRegistry;
    private EntityManager entityManager;
    private sulfur_runtime* nativeRuntime;
    private ComponentPool[string] pools;
    private string[] poolOrder;
    private ComponentOperationQueue queue;
    private bool destroyed;
    private ulong layout = 1;
    private sulfur_status lastEventDeliveryStatus = SULFUR_STATUS_SUCCESS;

    this(TypeRegistry types, EntityManager entities, sulfur_runtime* runtime)
    {
        typeRegistry = types;
        entityManager = entities;
        nativeRuntime = runtime;
        if (entityManager !is null)
        {
            EntityCompanionHooks hooks;
            hooks.onEntityDestroying = &handleEntityDestroying;
            hooks.hasPendingCompanion = () => queue.hasPending();
            hooks.flushCompanionPass = &flushPendingBatch;
            hooks.failRemainingCompanion = &queue.failRemaining;
            hooks.onDomainDestroyed = &destroyAll;
            entityManager.setCompanionHooks(hooks);
        }
    }

    sulfur_status lastEventStatus() const { return lastEventDeliveryStatus; }
    size_t poolCount() const { return poolOrder.length; }

    /// Changes whenever a component is added or removed, which can move the others. Pointers from
    /// `get` and `getRaw` stay valid while it is unchanged, so a system that visits the same
    /// components every frame can keep them instead of looking each one up again. Never 0.
    ulong layoutRevision() const { return layout; }

    size_t componentCount(string typeIdentifier) const
    {
        const(ComponentPool)* found = typeIdentifier in pools;
        return found is null ? 0 : (*found).count();
    }

    bool operationOutcome(ulong operationId, out ComponentOperationOutcome outcome) const
    {
        return queue.lookup(operationId, outcome);
    }

    private static ComponentStatus mapEntityStatus(EntityStatus st)
    {
        return mapEntityToComponentStatus(st);
    }

    private ComponentStatus validateComponentType(string typeIdentifier,
        out TypeDescriptor descriptor) const
    {
        return lookupComponentDescriptor(cast(TypeRegistry) typeRegistry, typeIdentifier, descriptor);
    }

    private ComponentPool getOrCreatePool(TypeDescriptor descriptor)
    {
        if (auto existing = descriptor.identifier in pools)
        {
            return *existing;
        }
        ComponentPool created = new ComponentPool(descriptor, typeRegistry);
        pools[descriptor.identifier] = created;
        poolOrder ~= descriptor.identifier;
        return created;
    }

    private ComponentStatus resolveCurrentReference(ulong entityId, out EntityReference reference)
    {
        reference = EntityReference.init;
        if (destroyed || entityManager is null || entityManager.isDomainDestroyed())
        {
            return ComponentStatus.domainDestroyed;
        }
        Entity live;
        if (entityManager.lookup(entityId, live))
        {
            reference = live.reference();
            return ComponentStatus.success;
        }
        uint resGen;
        if (entityManager.lookupReservedGeneration(entityId, resGen))
        {
            reference = EntityReference(entityManager.owningDomainName(),
                entityManager.domainId(), entityId, entityManager.contextId(), resGen);
            return ComponentStatus.success;
        }
        return ComponentStatus.entityNotFound;
    }

    private bool resolveOrRecordFailure(ulong entityId, string typeIdentifier,
        out EntityReference reference, out ComponentOperationOutcome outcome)
    {
        auto guard = ParallelLockGuard(
            (entityManager !is null && entityManager.isParallelActive()) ? entityManager.parallelMutex() : null);
        ComponentStatus refSt = resolveCurrentReference(entityId, reference);
        if (refSt == ComponentStatus.success) { return true; }
        ComponentOperationState state = refSt == ComponentStatus.domainDestroyed
            ? ComponentOperationState.cancelled : ComponentOperationState.failed;
        queue.record(queue.allocateId(), state, refSt, reference, typeIdentifier, outcome);
        return false;
    }

    ComponentStatus attachRaw(ulong entityId, string typeIdentifier, const(ubyte)[] bytes = null)
    {
        ComponentOperationOutcome ignored;
        return attachRaw(entityId, typeIdentifier, bytes, ignored);
    }

    ComponentStatus attachRaw(ulong entityId, string typeIdentifier,
        const(ubyte)[] initialBytes, out ComponentOperationOutcome outcome)
    {
        EntityReference reference;
        if (!resolveOrRecordFailure(entityId, typeIdentifier, reference, outcome))
        {
            return outcome.status;
        }
        return attachRaw(reference, typeIdentifier, initialBytes, outcome);
    }

    ComponentStatus attachRaw(EntityReference r, string typeId, const(ubyte)[] bytes = null)
    {
        ComponentOperationOutcome ignored;
        return attachRaw(r, typeId, bytes, ignored);
    }

    ComponentStatus attachRaw(EntityReference reference, string typeIdentifier,
        const(ubyte)[] initialBytes, out ComponentOperationOutcome outcome)
    {
        auto guard = ParallelLockGuard(
            (entityManager !is null && entityManager.isParallelActive()) ? entityManager.parallelMutex() : null);
        ulong opId = queue.allocateId();
        if (destroyed || entityManager is null || entityManager.isDomainDestroyed())
        {
            return queue.record(opId, ComponentOperationState.cancelled,
                ComponentStatus.domainDestroyed, reference, typeIdentifier, outcome);
        }
        EntityStatus entSt = entityManager.validateLiveOrReserved(reference);
        if (entSt != EntityStatus.success)
        {
            return queue.record(opId, ComponentOperationState.failed,
                mapEntityStatus(entSt), reference, typeIdentifier, outcome);
        }
        TypeDescriptor desc;
        ComponentStatus typeSt = validateComponentType(typeIdentifier, desc);
        if (typeSt != ComponentStatus.success)
        {
            return queue.record(opId, ComponentOperationState.failed, typeSt, reference, typeIdentifier, outcome);
        }
        if (initialBytes.length != 0 && initialBytes.length != desc.size)
        {
            return queue.record(opId, ComponentOperationState.failed,
                ComponentStatus.invalidPayloadSize, reference, typeIdentifier, outcome);
        }
        PendingComponentKey key = PendingComponentKey(reference.entityIdentifier, typeIdentifier);
        if ((key in queue.pendingAdditions) !is null)
        {
            return queue.record(opId, ComponentOperationState.failed,
                ComponentStatus.duplicateComponent, reference, typeIdentifier, outcome);
        }
        if (auto existingPool = typeIdentifier in pools)
        {
            Entity liveNow;
            if (entityManager.resolve(reference, liveNow) == EntityStatus.success &&
                (*existingPool).contains(reference.entityIdentifier))
            {
                return queue.record(opId, ComponentOperationState.failed,
                    ComponentStatus.duplicateComponent, reference, typeIdentifier, outcome);
            }
        }
        if (entityManager.isMutationDeferred())
        {
            queue.pendingAdditions[key] = reference.generation;
            queue.pending ~= PendingComponentOp(opId, PendingComponentOpKind.attach,
                reference, typeIdentifier, initialBytes.length != 0 ? scannedCopy(initialBytes) : null);
            return queue.record(opId, ComponentOperationState.pending,
                ComponentStatus.success, reference, typeIdentifier, outcome);
        }
        ComponentStatus st = commitAttach(reference, desc, initialBytes);
        return queue.record(opId,
            st == ComponentStatus.success ? ComponentOperationState.completed : ComponentOperationState.failed,
            st, reference, typeIdentifier, outcome);
    }

    private ComponentStatus commitAttach(EntityReference reference,
        TypeDescriptor descriptor, const(ubyte)[] initialBytes)
    {
        Entity live;
        EntityStatus entSt = entityManager.resolve(reference, live);
        if (entSt != EntityStatus.success) { return mapEntityStatus(entSt); }
        void* slot;
        ComponentStatus st = getOrCreatePool(descriptor).insert(reference.entityIdentifier, initialBytes, slot);
        if (st == ComponentStatus.success)
        {
            ++layout;
            emitLifecycle(ComponentLifecycleEventKind.added, reference, descriptor.identifier);
        }
        return st;
    }

    ComponentStatus remove(ulong entityId, string typeIdentifier)
    {
        ComponentOperationOutcome ignored;
        return remove(entityId, typeIdentifier, ignored);
    }

    ComponentStatus remove(ulong entityId, string typeIdentifier, out ComponentOperationOutcome outcome)
    {
        EntityReference reference;
        if (!resolveOrRecordFailure(entityId, typeIdentifier, reference, outcome))
        {
            return outcome.status;
        }
        return remove(reference, typeIdentifier, outcome);
    }

    ComponentStatus remove(EntityReference r, string typeIdentifier)
    {
        ComponentOperationOutcome ignored;
        return remove(r, typeIdentifier, ignored);
    }

    ComponentStatus remove(EntityReference reference, string typeIdentifier,
        out ComponentOperationOutcome outcome)
    {
        auto guard = ParallelLockGuard(
            (entityManager !is null && entityManager.isParallelActive()) ? entityManager.parallelMutex() : null);
        ulong opId = queue.allocateId();
        if (destroyed || entityManager is null || entityManager.isDomainDestroyed())
        {
            return queue.record(opId, ComponentOperationState.cancelled,
                ComponentStatus.domainDestroyed, reference, typeIdentifier, outcome);
        }
        EntityStatus entSt = entityManager.validateLiveOrReserved(reference);
        if (entSt != EntityStatus.success)
        {
            return queue.record(opId, ComponentOperationState.failed,
                mapEntityStatus(entSt), reference, typeIdentifier, outcome);
        }
        PendingComponentKey key = PendingComponentKey(reference.entityIdentifier, typeIdentifier);
        bool hasLive = false;
        if (auto pool = typeIdentifier in pools) { hasLive = (*pool).contains(reference.entityIdentifier); }
        if (!hasLive && (key in queue.pendingAdditions) is null)
        {
            return queue.record(opId, ComponentOperationState.failed,
                ComponentStatus.componentNotFound, reference, typeIdentifier, outcome);
        }
        if (entityManager.isMutationDeferred())
        {
            queue.pending ~= PendingComponentOp(opId, PendingComponentOpKind.remove,
                reference, typeIdentifier, null);
            return queue.record(opId, ComponentOperationState.pending,
                ComponentStatus.success, reference, typeIdentifier, outcome);
        }
        ComponentStatus st = commitRemove(reference, typeIdentifier);
        return queue.record(opId,
            st == ComponentStatus.success ? ComponentOperationState.completed : ComponentOperationState.failed,
            st, reference, typeIdentifier, outcome);
    }

    private ComponentStatus commitRemove(EntityReference reference, string typeIdentifier)
    {
        Entity live;
        EntityStatus entSt = entityManager.resolve(reference, live);
        if (entSt != EntityStatus.success) { return mapEntityStatus(entSt); }
        ComponentPool* pool = typeIdentifier in pools;
        if (pool is null || !(*pool).remove(reference.entityIdentifier))
        {
            return ComponentStatus.componentNotFound;
        }
        ++layout;
        emitLifecycle(ComponentLifecycleEventKind.removed, reference, typeIdentifier);
        return ComponentStatus.success;
    }

    bool has(ulong entityId, string typeIdentifier) { return getRaw(entityId, typeIdentifier) !is null; }
    bool has(EntityReference r, string typeIdentifier) { return getRaw(r, typeIdentifier) !is null; }

    void* getRaw(ulong entityId, string typeIdentifier)
    {
        Entity live;
        if (destroyed || entityManager is null || !entityManager.lookup(entityId, live)) { return null; }
        ComponentPool* pool = typeIdentifier in pools;
        return pool is null ? null : (*pool).getSlot(entityId);
    }

    void* getRaw(EntityReference reference, string typeIdentifier)
    {
        Entity live;
        if (destroyed || entityManager is null ||
            entityManager.resolve(reference, live) != EntityStatus.success) { return null; }
        ComponentPool* pool = typeIdentifier in pools;
        return pool is null ? null : (*pool).getSlot(reference.entityIdentifier);
    }

    ComponentStatus setRaw(ulong entityId, string typeIdentifier, const(ubyte)[] bytes)
    {
        EntityReference reference;
        ComponentStatus refSt = resolveCurrentReference(entityId, reference);
        return refSt != ComponentStatus.success ? refSt : setRaw(reference, typeIdentifier, bytes);
    }

    ComponentStatus setRaw(EntityReference reference, string typeIdentifier, const(ubyte)[] bytes)
    {
        if (destroyed || entityManager is null || entityManager.isDomainDestroyed())
        {
            return ComponentStatus.domainDestroyed;
        }
        Entity live;
        EntityStatus st = entityManager.resolve(reference, live);
        if (st != EntityStatus.success) { return mapEntityStatus(st); }
        ComponentPool* pool = typeIdentifier in pools;
        return pool is null ? ComponentStatus.componentNotFound : (*pool).setBytes(reference.entityIdentifier, bytes);
    }

    private ComponentStatus resolvePropertySlot(ulong entityId, string typeIdentifier, out void* slot)
    {
        slot = null;
        if (destroyed || entityManager is null || entityManager.isDomainDestroyed())
        {
            return ComponentStatus.domainDestroyed;
        }
        slot = getRaw(entityId, typeIdentifier);
        if (slot !is null) { return ComponentStatus.success; }
        Entity live;
        return entityManager.lookup(entityId, live)
            ? ComponentStatus.componentNotFound : ComponentStatus.entityNotFound;
    }

    ComponentStatus getProperty(ulong entityId, string typeId, string propId, out PropertyValue val)
    {
        void* slot;
        ComponentStatus st = resolvePropertySlot(entityId, typeId, slot);
        if (st != ComponentStatus.success) { return st; }
        return typeRegistry.getProperty(typeId, slot, propId, val) ==
            TypeRegistrationStatus.success ? ComponentStatus.success : ComponentStatus.propertyError;
    }

    ComponentStatus setProperty(ulong entityId, string typeId, string propId, PropertyValue val)
    {
        void* slot;
        ComponentStatus st = resolvePropertySlot(entityId, typeId, slot);
        if (st != ComponentStatus.success) { return st; }
        return typeRegistry.setProperty(typeId, slot, propId, val) ==
            TypeRegistrationStatus.success ? ComponentStatus.success : ComponentStatus.propertyError;
    }

    string[] componentTypes(ulong entityId)
    {
        string[] result;
        Entity live;
        if (destroyed || entityManager is null || !entityManager.lookup(entityId, live)) { return result; }
        foreach (typeId; poolOrder)
        {
            if (auto pool = typeId in pools)
            {
                if ((*pool).contains(entityId)) { result ~= typeId; }
            }
        }
        return result;
    }

    ComponentStatus attach(T)(ulong id, T v = T.init) { return attachRaw(id, componentIdentifierOf!T, asBytes(v)); }
    ComponentStatus attach(T)(EntityReference r, T v = T.init) { return attachRaw(r, componentIdentifierOf!T, asBytes(v)); }
    ComponentStatus attach(T)(ulong id, T v, out ComponentOperationOutcome o) { return attachRaw(id, componentIdentifierOf!T, asBytes(v), o); }
    ComponentStatus attach(T)(EntityReference r, T v, out ComponentOperationOutcome o) { return attachRaw(r, componentIdentifierOf!T, asBytes(v), o); }
    bool has(T)(ulong id) { return has(id, componentIdentifierOf!T); }
    bool has(T)(EntityReference r) { return has(r, componentIdentifierOf!T); }
    T* get(T)(ulong id) { return cast(T*) getRaw(id, componentIdentifierOf!T); }
    T* get(T)(EntityReference r) { return cast(T*) getRaw(r, componentIdentifierOf!T); }
    ComponentStatus set(T)(ulong id, T v) { return setRaw(id, componentIdentifierOf!T, asBytes(v)); }
    ComponentStatus set(T)(EntityReference r, T v) { return setRaw(r, componentIdentifierOf!T, asBytes(v)); }
    ComponentStatus remove(T)(ulong id) { return remove(id, componentIdentifierOf!T); }
    ComponentStatus remove(T)(EntityReference r) { return remove(r, componentIdentifierOf!T); }
    ComponentStatus remove(T)(ulong id, out ComponentOperationOutcome o) { return remove(id, componentIdentifierOf!T, o); }
    ComponentStatus remove(T)(EntityReference r, out ComponentOperationOutcome o) { return remove(r, componentIdentifierOf!T, o); }

    private static const(ubyte)[] asBytes(T)(ref const T value)
    {
        return (cast(const(ubyte)*) &value)[0 .. T.sizeof];
    }

    ComponentStatus read(T)(ulong entityId, out T value)
    {
        EntityReference reference;
        ComponentStatus refSt = resolveCurrentReference(entityId, reference);
        return refSt != ComponentStatus.success ? refSt : read!T(reference, value);
    }

    ComponentStatus read(T)(EntityReference reference, out T value)
    {
        if (destroyed || entityManager is null || entityManager.isDomainDestroyed())
        {
            return ComponentStatus.domainDestroyed;
        }
        Entity live;
        EntityStatus st = entityManager.resolve(reference, live);
        if (st != EntityStatus.success) { return mapEntityStatus(st); }
        T* ptr = get!T(reference);
        if (ptr is null) { return ComponentStatus.componentNotFound; }
        value = *ptr;
        return ComponentStatus.success;
    }

    Entity[] queryEntities(const string[] requiredTypes, bool includeInactive = false)
    {
        return destroyed ? null : executeQueryEntities(entityManager, pools, requiredTypes, null, includeInactive);
    }

    Entity[] queryEntities(const string[] requiredTypes, const string[] excludedTypes, bool includeInactive = false)
    {
        return destroyed ? null : executeQueryEntities(entityManager, pools, requiredTypes, excludedTypes, includeInactive);
    }

    size_t forEach(Ts...)(scope ComponentQueryVisitor!Ts visitor, bool includeInactive = false) if (Ts.length >= 1)
    {
        return destroyed ? 0 : executeForEach!Ts(entityManager, pools, visitor, includeInactive);
    }

    size_t forEachParallel(Ts...)(double workEstimate, scope ComponentParallelVisitor!Ts visitor,
        out uint workersUsed, bool includeInactive = false) if (Ts.length >= 1)
    {
        workersUsed = 0;
        return destroyed ? 0 : executeForEachParallel!Ts(entityManager, pools, workEstimate, visitor, workersUsed, includeInactive);
    }

    size_t forEachParallel(Ts...)(double workEstimate, scope ComponentParallelVisitor!Ts visitor,
        bool includeInactive = false) if (Ts.length >= 1)
    {
        uint ignoredWorkers;
        return forEachParallel!Ts(workEstimate, visitor, ignoredWorkers, includeInactive);
    }

    package EntityStatus deferOrAddRelationship(EntityReference source, string relName, EntityReference target)
    {
        if (destroyed || entityManager is null) { return EntityStatus.domainDestroyed; }
        auto guard = ParallelLockGuard(entityManager.isParallelActive() ? entityManager.parallelMutex() : null);
        if (entityManager.isMutationDeferred())
        {
            queue.pending ~= PendingComponentOp(0, PendingComponentOpKind.addRelationship,
                source, relName, null, target);
            return EntityStatus.success;
        }
        return entityManager.addRelationship(source.entityIdentifier, relName, target);
    }

    package void deferOrApplyDeactivate(EntityReference target)
    {
        if (destroyed || entityManager is null) { return; }
        auto guard = ParallelLockGuard(entityManager.isParallelActive() ? entityManager.parallelMutex() : null);
        if (entityManager.isMutationDeferred())
        {
            queue.pending ~= PendingComponentOp(0, PendingComponentOpKind.deactivateEntity,
                target, null, null, EntityReference.init);
            return;
        }
        entityManager.deactivate(target.entityIdentifier);
    }

    private void flushPendingBatch()
    {
        flushComponentQueue(queue, destroyed, (const ref PendingComponentOp op) {
            if (op.kind == PendingComponentOpKind.attach)
            {
                TypeDescriptor desc;
                ComponentStatus st = validateComponentType(op.typeIdentifier, desc);
                return st == ComponentStatus.success ? commitAttach(op.target, desc, op.payload) : st;
            }
            if (op.kind == PendingComponentOpKind.remove)
            {
                return commitRemove(op.target, op.typeIdentifier);
            }
            Entity live;
            if (entityManager.resolve(op.target, live) != EntityStatus.success)
            {
                return ComponentStatus.entityNotFound;
            }
            if (op.kind == PendingComponentOpKind.addRelationship)
            {
                return entityManager.addRelationship(live.id(), op.typeIdentifier, op.relatedTarget) ==
                    EntityStatus.success ? ComponentStatus.success : ComponentStatus.entityNotFound;
            }
            entityManager.deactivate(live.id());
            return ComponentStatus.success;
        });
    }

    private void handleEntityDestroying(EntityReference target)
    {
        removeEntityFromAllPools(pools, poolOrder, target, nativeRuntime, entityManager, layout,
            lastEventDeliveryStatus);
    }

    package void destroyAll()
    {
        if (destroyed) { return; }
        destroyed = true;
        ++layout;
        queue.failRemaining(true);
        queue.pendingAdditions.clear();
        foreach_reverse (typeId; poolOrder)
        {
            if (auto pool = typeId in pools) { (*pool).clearAll(); }
        }
        pools.clear();
        poolOrder = null;
    }

    private void emitLifecycle(ComponentLifecycleEventKind kind, EntityReference target, string typeId)
    {
        emitComponentLifecycleEvent(nativeRuntime, entityManager, kind, target, typeId, lastEventDeliveryStatus);
    }
}
