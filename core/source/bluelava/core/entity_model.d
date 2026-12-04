// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity_model;

import bluelava.sulfur.native;

/// Serializable persistent identity independent of transient runtime context handles.
struct PersistentEntityId
{
    string domainName;
    ulong entityIdentifier;

    bool isValid() const
    {
        return domainName.length != 0 && entityIdentifier != 0;
    }
}

/// Generation- and context-validated runtime entity reference.
struct EntityReference
{
    string domainName;
    ulong domainIdentifier;
    ulong entityIdentifier;
    ulong contextIdentifier = 1;
    uint generation = 1;

    bool isValid() const
    {
        return domainName.length != 0 && domainIdentifier != 0 &&
            entityIdentifier != 0 && contextIdentifier != 0 && generation != 0;
    }

    PersistentEntityId persistentId() const
    {
        return PersistentEntityId(domainName, entityIdentifier);
    }
}

enum EntityLifecycleState
{
    active,
    inactive,
    destroyed,
}

enum EntityLifecycleEventKind
{
    created,
    activated,
    deactivated,
    destroyed,
}

struct EntityLifecycleEvent
{
    ulong contextIdentifier;
    ulong domainIdentifier;
    ulong entityIdentifier;
    uint generation;
    EntityLifecycleEventKind kind;
}

/// Sulfur event type for entity lifecycle notifications.
static immutable sulfur_event_type entityLifecycleEventType = sulfur_event_type(
    EntityLifecycleEvent.sizeof, null, null, null, null);

enum EntityStatus
{
    success,
    invalidIdentifier,
    duplicateIdentifier,
    entityNotFound,
    staleReference,
    invalidLifecycleTransition,
    invalidRelationship,
    relationshipNotFound,
    domainDestroyed,
    eventDeliveryFailed,
}

enum EntityOperationState
{
    pending,
    completed,
    failed,
    cancelled,
}

struct EntityOperationOutcome
{
    ulong operationId;
    EntityOperationState state;
    EntityStatus status;
    EntityReference reference;
}

struct EntityConfig
{
    ulong identifier;
    string name;
    string description;
    string definitionIdentifier;
    string[] tags;
}

package enum PendingEntityOperationKind
{
    create,
    destroy,
}

package struct PendingEntityOperation
{
    ulong operationId;
    PendingEntityOperationKind kind;
    EntityConfig config;
    ulong entityIdentifier;
    uint expectedGeneration;
}

package struct EntityOperationQueue
{
    EntityOperationOutcome[ulong] outcomes;
    uint[ulong] reservedGenerations;
    PendingEntityOperation[] pending;
    ulong nextOperationId = 1;

    ulong allocateId()
    {
        return nextOperationId++;
    }

    bool lookup(ulong operationId, out EntityOperationOutcome outcome) const
    {
        const(EntityOperationOutcome)* found = operationId in outcomes;
        if (found is null)
        {
            outcome = EntityOperationOutcome.init;
            return false;
        }
        outcome = *found;
        return true;
    }

    EntityStatus record(ulong opId, EntityOperationState state,
        EntityStatus status, EntityReference reference, out EntityOperationOutcome outcome)
    {
        outcome = EntityOperationOutcome(opId, state, status, reference);
        outcomes[opId] = outcome;
        return status;
    }

    void update(ulong opId, EntityOperationState state, EntityStatus status)
    {
        if (auto rec = opId in outcomes)
        {
            rec.state = state;
            rec.status = status;
        }
    }

    void failOrCancel(const ref PendingEntityOperation op,
        EntityOperationState state, EntityStatus status)
    {
        if (op.kind == PendingEntityOperationKind.create)
        {
            reservedGenerations.remove(op.entityIdentifier);
        }
        update(op.operationId, state, status);
    }

    void cancelAll()
    {
        foreach (op; pending)
        {
            failOrCancel(op, EntityOperationState.cancelled, EntityStatus.domainDestroyed);
        }
        pending = null;
        reservedGenerations.clear();
    }

    void failRemaining(bool destroyed)
    {
        if (pending.length == 0)
        {
            return;
        }
        PendingEntityOperation[] leftover = pending;
        pending = null;
        EntityOperationState endState = destroyed
            ? EntityOperationState.cancelled : EntityOperationState.failed;
        EntityStatus endStatus = destroyed
            ? EntityStatus.domainDestroyed : EntityStatus.invalidLifecycleTransition;
        foreach (op; leftover)
        {
            failOrCancel(op, endState, endStatus);
        }
    }

    ulong allocateEntityId(ref ulong nextIdentifier,
        const Entity[ulong] entities, const uint[ulong] generations) const
    {
        foreach (attempt; 0 .. 1_000_000)
        {
            if (nextIdentifier == 0)
            {
                nextIdentifier = 1;
            }
            ulong candidate = nextIdentifier;
            nextIdentifier = (nextIdentifier == ulong.max) ? 1UL : nextIdentifier + 1UL;
            if ((candidate in entities) !is null ||
                (candidate in reservedGenerations) !is null)
            {
                continue;
            }
            const(uint)* pastGen = candidate in generations;
            if (pastGen !is null && *pastGen == uint.max)
            {
                continue;
            }
            return candidate;
        }
        return 0;
    }

    static uint nextGenerationFor(ulong id, const uint[ulong] generations)
    {
        const(uint)* pastGen = id in generations;
        if (pastGen is null)
        {
            return 1u;
        }
        return *pastGen == uint.max ? 0u : (*pastGen + 1u);
    }
}

/// A live, domain-owned entity without component or spatial requirements.
final class Entity
{
    private ulong contextIdentifier;
    private ulong domainIdentifier;
    private ulong stableIdentifier;
    private uint entityGeneration;
    package EntityLifecycleState lifecycleState = EntityLifecycleState.active;
    private string entityName;
    private string entityDescription;
    private string definitionIdentifier;
    private string[] entityTags;
    private EntityReference[][string] relationships;
    private string domainName;

    this(string owningDomainName, ulong owningContextId, ulong domainId,
        ulong entityId, uint generation, const EntityConfig config)
    {
        domainName = owningDomainName;
        contextIdentifier = owningContextId;
        domainIdentifier = domainId;
        stableIdentifier = entityId;
        entityGeneration = generation;
        entityName = config.name;
        entityDescription = config.description;
        definitionIdentifier = config.definitionIdentifier;
        entityTags = config.tags.dup;
    }

    ulong id() const { return stableIdentifier; }
    uint generation() const { return entityGeneration; }
    ulong domainId() const { return domainIdentifier; }
    ulong contextId() const { return contextIdentifier; }
    string name() const { return entityName; }
    string description() const { return entityDescription; }
    string definitionId() const { return definitionIdentifier; }
    EntityLifecycleState state() const { return lifecycleState; }

    EntityReference reference() const
    {
        return EntityReference(domainName, domainIdentifier,
            stableIdentifier, contextIdentifier, entityGeneration);
    }

    PersistentEntityId persistentId() const
    {
        return PersistentEntityId(domainName, stableIdentifier);
    }

    string[] tags() const { return entityTags.dup; }

    bool hasTag(string tag) const
    {
        foreach (existing; entityTags)
        {
            if (existing == tag)
            {
                return true;
            }
        }
        return false;
    }

    void addTag(string tag)
    {
        if (lifecycleState != EntityLifecycleState.destroyed &&
            tag.length != 0 && !hasTag(tag))
        {
            entityTags ~= tag;
        }
    }

    void removeTag(string tag)
    {
        foreach (index, existing; entityTags)
        {
            if (existing == tag)
            {
                entityTags = entityTags[0 .. index] ~ entityTags[index + 1 .. $];
                return;
            }
        }
    }

    void setName(string value)
    {
        if (lifecycleState != EntityLifecycleState.destroyed)
        {
            entityName = value;
        }
    }

    void setDescription(string value)
    {
        if (lifecycleState != EntityLifecycleState.destroyed)
        {
            entityDescription = value;
        }
    }

    EntityReference[] related(string relationshipName)
    {
        EntityReference[]* found = relationshipName in relationships;
        return found is null ? null : (*found).dup;
    }

    string[] relationshipNames()
    {
        string[] result;
        foreach (relName, targets; relationships)
        {
            if (targets.length != 0)
            {
                result ~= relName;
            }
        }
        return result;
    }

    package static bool sameReference(const EntityReference a, const EntityReference b)
    {
        return a.contextIdentifier == b.contextIdentifier &&
            a.domainIdentifier == b.domainIdentifier &&
            a.domainName == b.domainName &&
            a.entityIdentifier == b.entityIdentifier &&
            a.generation == b.generation;
    }

    private bool hasRelationship(string relName, EntityReference target)
    {
        EntityReference[]* found = relName in relationships;
        if (found is null)
        {
            return false;
        }
        foreach (existing; *found)
        {
            if (sameReference(existing, target))
            {
                return true;
            }
        }
        return false;
    }

    package EntityStatus addRelationship(string relName, EntityReference target)
    {
        if (lifecycleState == EntityLifecycleState.destroyed || relName.length == 0)
        {
            return EntityStatus.invalidRelationship;
        }
        if (hasRelationship(relName, target))
        {
            return EntityStatus.success;
        }
        relationships[relName] ~= target;
        return EntityStatus.success;
    }

    package EntityStatus removeRelationship(string relName, EntityReference target)
    {
        EntityReference[]* found = relName in relationships;
        if (found is null)
        {
            return EntityStatus.relationshipNotFound;
        }
        foreach (index, existing; *found)
        {
            if (sameReference(existing, target))
            {
                *found = (*found)[0 .. index] ~ (*found)[index + 1 .. $];
                if ((*found).length == 0)
                {
                    relationships.remove(relName);
                }
                return EntityStatus.success;
            }
        }
        return EntityStatus.relationshipNotFound;
    }

    package void removeDestroyedRelationship(EntityReference target)
    {
        foreach (relName; relationshipNames())
        {
            removeRelationship(relName, target);
        }
    }

    package void markDestroyed()
    {
        lifecycleState = EntityLifecycleState.destroyed;
        relationships.clear();
    }
}
