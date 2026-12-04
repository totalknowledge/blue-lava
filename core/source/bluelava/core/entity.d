// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity;

public import bluelava.core.entity_model;
import bluelava.sulfur.native;

/// Domain-owned entity storage and lifecycle manager.
final class EntityManager
{
    private Entity[ulong] entities;
    private ulong[] identifiers;
    private uint[ulong] generations;
    private EntityOperationQueue queue;
    private ulong nextIdentifier = 1;
    private ulong contextIdentifier;
    private ulong domainIdentifier;
    private sulfur_runtime* nativeRuntime;
    private bool domainDestroyed;
    private ulong mutationDepth;
    private bool processingPending;
    private string domainName;
    private sulfur_status lastEventDeliveryStatus = SULFUR_STATUS_SUCCESS;

    this(string owningDomainName, ulong domainId, ulong owningContextId,
        sulfur_runtime* runtime)
    {
        domainName = owningDomainName;
        domainIdentifier = domainId;
        contextIdentifier = owningContextId != 0 ? owningContextId : 1UL;
        nativeRuntime = runtime;
    }

    this(string owningDomainName, ulong domainId, sulfur_runtime* runtime)
    {
        this(owningDomainName, domainId, 1UL, runtime);
    }

    ulong domainId() const { return domainIdentifier; }
    ulong contextId() const { return contextIdentifier; }
    size_t count() const { return identifiers.length; }
    sulfur_status lastEventStatus() const { return lastEventDeliveryStatus; }

    bool operationOutcome(ulong operationId, out EntityOperationOutcome outcome) const
    {
        return queue.lookup(operationId, outcome);
    }

    EntityStatus create(EntityConfig config, out Entity entity)
    {
        EntityOperationOutcome ignored;
        return create(config, entity, ignored);
    }

    EntityStatus create(EntityConfig config, out Entity entity,
        out EntityOperationOutcome outcome)
    {
        entity = null;
        ulong opId = queue.allocateId();
        if (domainDestroyed)
        {
            return queue.record(opId, EntityOperationState.cancelled,
                EntityStatus.domainDestroyed, EntityReference.init, outcome);
        }

        ulong targetId = config.identifier;
        if (targetId == 0)
        {
            targetId = queue.allocateEntityId(nextIdentifier, entities, generations);
            if (targetId == 0)
            {
                return queue.record(opId, EntityOperationState.failed,
                    EntityStatus.invalidIdentifier, EntityReference.init, outcome);
            }
        }
        else
        {
            if ((targetId in entities) !is null ||
                (targetId in queue.reservedGenerations) !is null)
            {
                return queue.record(opId, EntityOperationState.failed,
                    EntityStatus.duplicateIdentifier, EntityReference.init, outcome);
            }
            if (targetId >= nextIdentifier)
            {
                nextIdentifier = (targetId == ulong.max) ? 1UL : targetId + 1UL;
            }
        }

        uint gen = EntityOperationQueue.nextGenerationFor(targetId, generations);
        if (gen == 0)
        {
            return queue.record(opId, EntityOperationState.failed,
                EntityStatus.invalidIdentifier, EntityReference.init, outcome);
        }

        config.identifier = targetId;
        EntityReference reservedRef = EntityReference(domainName, domainIdentifier,
            targetId, contextIdentifier, gen);
        if (mutationDepth != 0)
        {
            queue.reservedGenerations[targetId] = gen;
            queue.pending ~= PendingEntityOperation(opId,
                PendingEntityOperationKind.create, config, targetId, gen);
            return queue.record(opId, EntityOperationState.pending,
                EntityStatus.success, reservedRef, outcome);
        }

        EntityStatus status = createCommitted(config, targetId, gen, entity);
        return queue.record(opId,
            status == EntityStatus.success
                ? EntityOperationState.completed : EntityOperationState.failed,
            status,
            status == EntityStatus.success ? entity.reference() : EntityReference.init,
            outcome);
    }

    private EntityStatus createCommitted(EntityConfig config, ulong id,
        uint gen, out Entity entity)
    {
        entity = null;
        if ((id in entities) !is null)
        {
            return EntityStatus.duplicateIdentifier;
        }
        generations[id] = gen;
        entity = new Entity(domainName, contextIdentifier, domainIdentifier,
            id, gen, config);
        entities[id] = entity;
        identifiers ~= id;
        emitLifecycle(EntityLifecycleEventKind.created, id, gen);
        return EntityStatus.success;
    }

    bool lookup(ulong identifier, out Entity entity)
    {
        Entity* found = identifier in entities;
        if (found is null || (*found).state() == EntityLifecycleState.destroyed)
        {
            entity = null;
            return false;
        }
        entity = *found;
        return true;
    }

    Entity[] enumerate()
    {
        Entity[] result;
        foreach (identifier; identifiers)
        {
            Entity* found = identifier in entities;
            if (found !is null && (*found).state() != EntityLifecycleState.destroyed)
            {
                result ~= *found;
            }
        }
        return result;
    }

    EntityStatus activate(ulong identifier)
    {
        if (domainDestroyed)
        {
            return EntityStatus.domainDestroyed;
        }
        Entity entity;
        if (!lookup(identifier, entity))
        {
            return EntityStatus.entityNotFound;
        }
        if (entity.state() == EntityLifecycleState.active)
        {
            return EntityStatus.success;
        }
        entity.lifecycleState = EntityLifecycleState.active;
        emitLifecycle(EntityLifecycleEventKind.activated, identifier, entity.generation());
        return EntityStatus.success;
    }

    EntityStatus deactivate(ulong identifier)
    {
        if (domainDestroyed)
        {
            return EntityStatus.domainDestroyed;
        }
        Entity entity;
        if (!lookup(identifier, entity))
        {
            return EntityStatus.entityNotFound;
        }
        if (entity.state() == EntityLifecycleState.inactive)
        {
            return EntityStatus.success;
        }
        entity.lifecycleState = EntityLifecycleState.inactive;
        emitLifecycle(EntityLifecycleEventKind.deactivated, identifier, entity.generation());
        return EntityStatus.success;
    }

    EntityStatus destroy(ulong identifier)
    {
        EntityOperationOutcome ignored;
        return destroy(identifier, ignored);
    }

    EntityStatus destroy(ulong identifier, out EntityOperationOutcome outcome)
    {
        ulong opId = queue.allocateId();
        if (domainDestroyed)
        {
            return queue.record(opId, EntityOperationState.cancelled,
                EntityStatus.domainDestroyed, EntityReference.init, outcome);
        }

        Entity current;
        uint targetGen = 0;
        if (lookup(identifier, current))
        {
            targetGen = current.generation();
        }
        else if (auto resGen = identifier in queue.reservedGenerations)
        {
            targetGen = *resGen;
        }
        else
        {
            return queue.record(opId, EntityOperationState.failed,
                EntityStatus.entityNotFound, EntityReference.init, outcome);
        }

        EntityReference targetRef = EntityReference(domainName, domainIdentifier,
            identifier, contextIdentifier, targetGen);
        return destroyByGeneration(opId, identifier, targetGen, targetRef, outcome);
    }

    EntityStatus destroy(EntityReference reference, out EntityOperationOutcome outcome)
    {
        ulong opId = queue.allocateId();
        if (domainDestroyed)
        {
            return queue.record(opId, EntityOperationState.cancelled,
                EntityStatus.domainDestroyed, reference, outcome);
        }
        if (!ownsReferenceDomain(reference))
        {
            return queue.record(opId, EntityOperationState.failed,
                EntityStatus.entityNotFound, reference, outcome);
        }

        Entity live;
        if (lookup(reference.entityIdentifier, live))
        {
            if (live.generation() != reference.generation)
            {
                return queue.record(opId, EntityOperationState.failed,
                    EntityStatus.staleReference, reference, outcome);
            }
        }
        else if (auto resGen = reference.entityIdentifier in queue.reservedGenerations)
        {
            if (*resGen != reference.generation)
            {
                return queue.record(opId, EntityOperationState.failed,
                    EntityStatus.staleReference, reference, outcome);
            }
        }
        else
        {
            EntityStatus st = (reference.entityIdentifier in generations) !is null
                ? EntityStatus.staleReference : EntityStatus.entityNotFound;
            return queue.record(opId, EntityOperationState.failed, st, reference, outcome);
        }
        return destroyByGeneration(opId, reference.entityIdentifier,
            reference.generation, reference, outcome);
    }

    private EntityStatus destroyByGeneration(ulong opId, ulong identifier,
        uint expectedGen, EntityReference targetRef, out EntityOperationOutcome outcome)
    {
        if (mutationDepth != 0)
        {
            queue.pending ~= PendingEntityOperation(opId,
                PendingEntityOperationKind.destroy, EntityConfig.init,
                identifier, expectedGen);
            return queue.record(opId, EntityOperationState.pending,
                EntityStatus.success, targetRef, outcome);
        }
        EntityStatus status = destroyCommitted(identifier, expectedGen);
        return queue.record(opId,
            status == EntityStatus.success
                ? EntityOperationState.completed : EntityOperationState.failed,
            status, targetRef, outcome);
    }

    private EntityStatus destroyCommitted(ulong identifier, uint expectedGen)
    {
        Entity entity;
        if (!lookup(identifier, entity))
        {
            return EntityStatus.entityNotFound;
        }
        if (expectedGen != 0 && entity.generation() != expectedGen)
        {
            return EntityStatus.staleReference;
        }

        uint committedGen = entity.generation();
        EntityReference target = entity.reference();
        entity.markDestroyed();
        entities.remove(identifier);
        foreach (index, existing; identifiers)
        {
            if (existing == identifier)
            {
                identifiers = identifiers[0 .. index] ~ identifiers[index + 1 .. $];
                break;
            }
        }
        foreach (otherId; identifiers)
        {
            if (auto other = otherId in entities)
            {
                (*other).removeDestroyedRelationship(target);
            }
        }
        emitLifecycle(EntityLifecycleEventKind.destroyed, identifier, committedGen);
        return EntityStatus.success;
    }

    private bool ownsReferenceDomain(const EntityReference reference) const
    {
        return reference.isValid() &&
            reference.contextIdentifier == contextIdentifier &&
            reference.domainName == domainName &&
            reference.domainIdentifier == domainIdentifier;
    }

    EntityStatus resolve(EntityReference reference, out Entity entity)
    {
        entity = null;
        if (!ownsReferenceDomain(reference))
        {
            return EntityStatus.entityNotFound;
        }
        Entity candidate;
        if (!lookup(reference.entityIdentifier, candidate))
        {
            return EntityStatus.entityNotFound;
        }
        if (candidate.generation() != reference.generation)
        {
            return EntityStatus.staleReference;
        }
        entity = candidate;
        return EntityStatus.success;
    }

    EntityStatus addRelationship(ulong sourceIdentifier, string relName,
        EntityReference target)
    {
        if (domainDestroyed)
        {
            return EntityStatus.domainDestroyed;
        }
        Entity source;
        if (!lookup(sourceIdentifier, source))
        {
            return EntityStatus.entityNotFound;
        }
        Entity targetEntity;
        if (resolve(target, targetEntity) != EntityStatus.success)
        {
            return EntityStatus.invalidRelationship;
        }
        return source.addRelationship(relName, targetEntity.reference());
    }

    EntityStatus removeRelationship(ulong sourceIdentifier, string relName,
        EntityReference target)
    {
        if (domainDestroyed)
        {
            return EntityStatus.domainDestroyed;
        }
        Entity source;
        if (!lookup(sourceIdentifier, source))
        {
            return EntityStatus.entityNotFound;
        }
        return source.removeRelationship(relName, target);
    }

    void beginMutationBoundary()
    {
        ++mutationDepth;
    }

    void endMutationBoundary()
    {
        if (mutationDepth == 0)
        {
            return;
        }
        --mutationDepth;
        if (mutationDepth == 0 && !processingPending && !domainDestroyed)
        {
            processPendingOperations();
        }
    }

    private void processPendingOperations()
    {
        processingPending = true;
        scope (exit) processingPending = false;

        enum uint maxPasses = 64u;
        uint pass = 0;
        while (queue.pending.length != 0 && !domainDestroyed && pass < maxPasses)
        {
            ++pass;
            PendingEntityOperation[] batch = queue.pending;
            queue.pending = null;
            foreach (op; batch)
            {
                if (domainDestroyed)
                {
                    queue.failOrCancel(op, EntityOperationState.cancelled,
                        EntityStatus.domainDestroyed);
                    continue;
                }
                EntityStatus st;
                if (op.kind == PendingEntityOperationKind.create)
                {
                    queue.reservedGenerations.remove(op.entityIdentifier);
                    Entity created;
                    st = createCommitted(op.config, op.entityIdentifier,
                        op.expectedGeneration, created);
                }
                else
                {
                    st = destroyCommitted(op.entityIdentifier, op.expectedGeneration);
                }
                queue.update(op.operationId,
                    st == EntityStatus.success
                        ? EntityOperationState.completed : EntityOperationState.failed,
                    st);
            }
        }
        queue.failRemaining(domainDestroyed);
    }

    void destroyAll()
    {
        domainDestroyed = true;
        queue.cancelAll();

        ulong[] snapshot = identifiers.dup;
        identifiers = null;
        foreach_reverse (id; snapshot)
        {
            if (auto found = id in entities)
            {
                Entity ent = *found;
                entities.remove(id);
                if (ent.state() != EntityLifecycleState.destroyed)
                {
                    uint gen = ent.generation();
                    ent.markDestroyed();
                    emitLifecycle(EntityLifecycleEventKind.destroyed, id, gen);
                }
            }
        }
        entities.clear();
    }

    private void emitLifecycle(EntityLifecycleEventKind kind, ulong entityId, uint gen)
    {
        if (nativeRuntime is null)
        {
            return;
        }
        sulfur_event_context* events;
        sulfur_status getStatus = sulfur_runtime_get_events(nativeRuntime, &events);
        if (getStatus != SULFUR_STATUS_SUCCESS || events is null)
        {
            lastEventDeliveryStatus = getStatus;
            return;
        }
        EntityLifecycleEvent payload = EntityLifecycleEvent(
            contextIdentifier, domainIdentifier, entityId, gen, kind);
        beginMutationBoundary();
        scope (exit) endMutationBoundary();
        lastEventDeliveryStatus = sulfur_event_emit(events,
            cast(sulfur_event_type*) &entityLifecycleEventType, &payload);
    }
}
