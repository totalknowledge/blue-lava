// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.component_pool;

import bluelava.core.entity : EntityManager, EntityStatus;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : TypeCategory, TypeDescriptor;
import bluelava.sulfur.native;
import core.memory : GC;
import core.stdc.string : memcpy, memset;

/// Status returned by domain component operations.
enum ComponentStatus
{
    success,
    typeNotRegistered,
    invalidComponentType,
    invalidPayloadSize,
    duplicateComponent,
    componentNotFound,
    entityNotFound,
    staleReference,
    propertyError,
    invalidLifecycleTransition,
    domainDestroyed,
    eventDeliveryFailed,
}

/// Execution state for immediate or deferred structural component operations.
enum ComponentOperationState
{
    pending,
    completed,
    failed,
    cancelled,
}

/// Observable outcome of an immediate or deferred structural component operation.
struct ComponentOperationOutcome
{
    ulong operationId;
    ComponentOperationState state;
    ComponentStatus status;
    EntityReference entityReference;
    string typeIdentifier;
}

/// Component lifecycle notification kind.
enum ComponentLifecycleEventKind
{
    added,
    removed,
}

/// Self-contained POD payload emitted on Sulfur's event bus for component transitions.
struct ComponentLifecycleEvent
{
    ulong contextIdentifier;
    ulong domainIdentifier;
    ulong entityIdentifier;
    uint entityGeneration;
    char[192] typeIdentifierBuffer = 0;
    ushort typeIdentifierLength;
    ComponentLifecycleEventKind kind;

    string typeIdentifier() const
    {
        return typeIdentifierBuffer[0 .. typeIdentifierLength].idup;
    }

    static ComponentLifecycleEvent make(ulong contextId, ulong domainId,
        ulong entityId, uint generation, string typeId,
        ComponentLifecycleEventKind eventKind)
    {
        ComponentLifecycleEvent ev;
        ev.contextIdentifier = contextId;
        ev.domainIdentifier = domainId;
        ev.entityIdentifier = entityId;
        ev.entityGeneration = generation;
        ev.kind = eventKind;
        size_t copyLen = typeId.length <= ev.typeIdentifierBuffer.length
            ? typeId.length : ev.typeIdentifierBuffer.length;
        if (copyLen != 0)
        {
            memcpy(ev.typeIdentifierBuffer.ptr, typeId.ptr, copyLen);
        }
        ev.typeIdentifierLength = cast(ushort) copyLen;
        return ev;
    }
}

/// Sulfur event type for component lifecycle notifications.
static immutable sulfur_event_type componentLifecycleEventType = sulfur_event_type(
    ComponentLifecycleEvent.sizeof, null, null, null, null);

package enum PendingComponentOpKind
{
    attach,
    remove,
    addRelationship,
    deactivateEntity,
}

package struct PendingComponentKey
{
    ulong entityIdentifier;
    string typeIdentifier;
}

package struct PendingComponentOp
{
    ulong operationId;
    PendingComponentOpKind kind;
    EntityReference target;
    string typeIdentifier;
    immutable(ubyte)[] payload;
    EntityReference relatedTarget;
}

package struct ComponentOperationQueue
{
    PendingComponentOp[] pending;
    uint[PendingComponentKey] pendingAdditions;
    ComponentOperationOutcome[ulong] outcomes;
    ulong nextOperationId = 1;

    ulong allocateId() { return nextOperationId++; }
    bool hasPending() const { return pending.length != 0; }

    bool lookup(ulong operationId, out ComponentOperationOutcome outcome) const
    {
        const(ComponentOperationOutcome)* found = operationId in outcomes;
        if (found is null)
        {
            outcome = ComponentOperationOutcome.init;
            return false;
        }
        outcome = *found;
        return true;
    }

    ComponentStatus record(ulong opId, ComponentOperationState state,
        ComponentStatus status, EntityReference reference, string typeId,
        out ComponentOperationOutcome outcome)
    {
        outcome = ComponentOperationOutcome(opId, state, status, reference, typeId);
        outcomes[opId] = outcome;
        return status;
    }

    void update(ulong opId, ComponentOperationState state, ComponentStatus status)
    {
        if (auto rec = opId in outcomes)
        {
            rec.state = state;
            rec.status = status;
        }
    }

    void failRemaining(bool isDomainTeardown)
    {
        if (pending.length == 0)
        {
            return;
        }
        PendingComponentOp[] leftover = pending;
        pending = null;
        ComponentOperationState endState = isDomainTeardown
            ? ComponentOperationState.cancelled : ComponentOperationState.failed;
        ComponentStatus endStatus = isDomainTeardown
            ? ComponentStatus.domainDestroyed : ComponentStatus.invalidLifecycleTransition;
        foreach (op; leftover)
        {
            pendingAdditions.remove(PendingComponentKey(op.target.entityIdentifier, op.typeIdentifier));
            update(op.operationId, endState, endStatus);
        }
    }
}

/// Contiguous, aligned sparse-set storage pool for one component type within one domain.
package final class ComponentPool
{
    private TypeDescriptor descriptor;
    private TypeRegistry typeRegistry;
    private size_t effectiveAlignment;
    private size_t slotStride;
    private size_t slotCapacity;
    private void* rawAllocation;
    private ubyte* alignedBase;
    private ulong[] denseEntityIds;
    private size_t[ulong] sparseIndices;

    this(TypeDescriptor typeDesc, TypeRegistry registry)
    {
        descriptor = typeDesc;
        typeRegistry = registry;
        effectiveAlignment = typeDesc.alignment > (void*).alignof
            ? typeDesc.alignment : (void*).alignof;
        size_t rem = typeDesc.size % effectiveAlignment;
        slotStride = rem == 0 ? typeDesc.size : (typeDesc.size + effectiveAlignment - rem);
    }

    string typeIdentifier() const { return descriptor.identifier; }
    size_t elementSize() const { return descriptor.size; }
    size_t count() const { return denseEntityIds.length; }
    const(ulong)[] entities() const { return denseEntityIds; }

    bool contains(ulong entityId) const
    {
        return (entityId in sparseIndices) !is null;
    }

    private ubyte* slotPtr(size_t denseIndex)
    {
        return alignedBase + (denseIndex * slotStride);
    }

    private const(ubyte)* constSlotPtr(size_t denseIndex) const
    {
        return alignedBase + (denseIndex * slotStride);
    }

    void* getSlot(ulong entityId)
    {
        size_t* idx = entityId in sparseIndices;
        return idx is null ? null : cast(void*) slotPtr(*idx);
    }

    const(void)* getConstSlot(ulong entityId) const
    {
        const(size_t)* idx = entityId in sparseIndices;
        return idx is null ? null : cast(const(void)*) constSlotPtr(*idx);
    }

    private void ensureCapacity(size_t required)
    {
        if (required <= slotCapacity)
        {
            return;
        }
        size_t newCapacity = slotCapacity == 0 ? 8 : slotCapacity * 2;
        while (newCapacity < required)
        {
            newCapacity *= 2;
        }
        size_t totalBytes = (newCapacity * slotStride) + effectiveAlignment;
        void* allocated = GC.malloc(totalBytes, 0);
        memset(allocated, 0, totalBytes);

        size_t rawAddr = cast(size_t) allocated;
        size_t rem = rawAddr % effectiveAlignment;
        size_t alignedAddr = rem == 0 ? rawAddr : (rawAddr + effectiveAlignment - rem);
        ubyte* nextBase = cast(ubyte*) alignedAddr;

        size_t liveBytes = denseEntityIds.length * slotStride;
        if (liveBytes != 0 && alignedBase !is null)
        {
            memcpy(nextBase, alignedBase, liveBytes);
            memset(alignedBase, 0, liveBytes);
        }
        rawAllocation = allocated;
        alignedBase = nextBase;
        slotCapacity = newCapacity;
    }

    private void initializeSlot(void* slot, const(ubyte)[] initialBytes)
    {
        if (initialBytes.length != 0)
        {
            memcpy(slot, initialBytes.ptr, descriptor.size);
            return;
        }
        if (descriptor.initPlacement !is null)
        {
            descriptor.initPlacement(slot);
            return;
        }
        if (descriptor.construct !is null)
        {
            void* temp = descriptor.construct();
            if (temp !is null)
            {
                memcpy(slot, temp, descriptor.size);
                if (descriptor.destroy !is null)
                {
                    descriptor.destroy(temp);
                }
                return;
            }
        }
        memset(slot, 0, descriptor.size);
    }

    private void destructSlot(void* slot)
    {
        if (descriptor.destructPlacement !is null)
        {
            descriptor.destructPlacement(slot);
        }
        if (descriptor.destroy !is null)
        {
            descriptor.destroy(slot);
        }
    }

    ComponentStatus insert(ulong entityId, const(ubyte)[] initialBytes, out void* outSlot)
    {
        outSlot = null;
        if ((entityId in sparseIndices) !is null)
        {
            return ComponentStatus.duplicateComponent;
        }
        if (initialBytes.length != 0 && initialBytes.length != descriptor.size)
        {
            return ComponentStatus.invalidPayloadSize;
        }

        size_t nextIndex = denseEntityIds.length;
        ensureCapacity(nextIndex + 1);
        void* slot = cast(void*) slotPtr(nextIndex);
        initializeSlot(slot, initialBytes);

        denseEntityIds ~= entityId;
        sparseIndices[entityId] = nextIndex;
        if (typeRegistry !is null)
        {
            typeRegistry.retainInstance(descriptor.identifier);
        }
        outSlot = slot;
        return ComponentStatus.success;
    }

    ComponentStatus setBytes(ulong entityId, const(ubyte)[] bytes)
    {
        if (bytes.length != descriptor.size)
        {
            return ComponentStatus.invalidPayloadSize;
        }
        void* slot = getSlot(entityId);
        if (slot is null)
        {
            return ComponentStatus.componentNotFound;
        }
        if (descriptor.destructPlacement !is null)
        {
            descriptor.destructPlacement(slot);
        }
        memcpy(slot, bytes.ptr, descriptor.size);
        return ComponentStatus.success;
    }

    bool remove(ulong entityId)
    {
        size_t* foundIdx = entityId in sparseIndices;
        if (foundIdx is null)
        {
            return false;
        }
        size_t idx = *foundIdx;
        size_t lastIdx = denseEntityIds.length - 1;
        void* targetSlot = cast(void*) slotPtr(idx);
        destructSlot(targetSlot);

        if (idx != lastIdx)
        {
            ulong movedEntity = denseEntityIds[lastIdx];
            memcpy(targetSlot, slotPtr(lastIdx), descriptor.size);
            denseEntityIds[idx] = movedEntity;
            sparseIndices[movedEntity] = idx;
        }
        memset(slotPtr(lastIdx), 0, slotStride);
        denseEntityIds = denseEntityIds[0 .. lastIdx];
        sparseIndices.remove(entityId);
        if (typeRegistry !is null)
        {
            typeRegistry.releaseInstance(descriptor.identifier);
        }
        return true;
    }

    void clearAll()
    {
        foreach_reverse (index; 0 .. denseEntityIds.length)
        {
            destructSlot(cast(void*) slotPtr(index));
            if (typeRegistry !is null)
            {
                typeRegistry.releaseInstance(descriptor.identifier);
            }
        }
        if (alignedBase !is null && denseEntityIds.length != 0)
        {
            memset(alignedBase, 0, denseEntityIds.length * slotStride);
        }
        denseEntityIds = null;
        sparseIndices.clear();
        rawAllocation = null;
        alignedBase = null;
        slotCapacity = 0;
    }
}

package void emitComponentLifecycleEvent(sulfur_runtime* runtime, EntityManager entityManager,
    ComponentLifecycleEventKind kind, EntityReference target, string typeId,
    ref sulfur_status outStatus)
{
    if (runtime is null)
    {
        return;
    }
    sulfur_event_context* events;
    sulfur_status getStatus = sulfur_runtime_get_events(runtime, &events);
    if (getStatus != SULFUR_STATUS_SUCCESS || events is null)
    {
        outStatus = getStatus;
        return;
    }
    ComponentLifecycleEvent payload = ComponentLifecycleEvent.make(target.contextIdentifier,
        target.domainIdentifier, target.entityIdentifier, target.generation, typeId, kind);
    if (entityManager !is null)
    {
        entityManager.beginMutationBoundary();
    }
    scope (exit)
    {
        if (entityManager !is null)
        {
            entityManager.endMutationBoundary();
        }
    }
    outStatus = sulfur_event_emit(events,
        cast(sulfur_event_type*) &componentLifecycleEventType, &payload);
}

package ComponentStatus mapEntityToComponentStatus(EntityStatus st)
{
    if (st == EntityStatus.domainDestroyed) { return ComponentStatus.domainDestroyed; }
    if (st == EntityStatus.staleReference) { return ComponentStatus.staleReference; }
    return ComponentStatus.entityNotFound;
}

package ComponentStatus lookupComponentDescriptor(TypeRegistry registry,
    string typeIdentifier, out TypeDescriptor descriptor)
{
    if (registry is null || !registry.lookup(typeIdentifier, descriptor))
    {
        descriptor = TypeDescriptor.init;
        return ComponentStatus.typeNotRegistered;
    }
    return descriptor.category == TypeCategory.component
        ? ComponentStatus.success : ComponentStatus.invalidComponentType;
}

package void flushComponentQueue(ref ComponentOperationQueue queue, bool destroyed,
    scope ComponentStatus delegate(const ref PendingComponentOp op) executor)
{
    if (!queue.hasPending() || destroyed) { return; }
    PendingComponentOp[] batch = queue.pending;
    queue.pending = null;
    foreach (op; batch)
    {
        PendingComponentKey key = PendingComponentKey(op.target.entityIdentifier, op.typeIdentifier);
        if (op.kind == PendingComponentOpKind.attach)
        {
            queue.pendingAdditions.remove(key);
        }
        if (destroyed)
        {
            queue.update(op.operationId, ComponentOperationState.cancelled, ComponentStatus.domainDestroyed);
            continue;
        }
        ComponentStatus st = executor(op);
        if (op.operationId != 0)
        {
            queue.update(op.operationId,
                st == ComponentStatus.success ? ComponentOperationState.completed : ComponentOperationState.failed, st);
        }
    }
}

package void removeEntityFromAllPools(ref ComponentPool[string] pools, const string[] poolOrder,
    EntityReference target, sulfur_runtime* runtime, EntityManager entMgr, ref ulong layout,
    ref sulfur_status outSt)
{
    foreach_reverse (typeId; poolOrder)
    {
        if (auto pool = typeId in pools)
        {
            if ((*pool).remove(target.entityIdentifier))
            {
                ++layout;
                emitComponentLifecycleEvent(runtime, entMgr,
                    ComponentLifecycleEventKind.removed, target, typeId, outSt);
            }
        }
    }
}
