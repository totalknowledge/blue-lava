// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity;

import bluelava.core.types : validIdentifier;
import bluelava.sulfur.native;

/// Stable entity identity within one domain.
struct EntityReference
{
    string domainName;
    ulong domainIdentifier;
    ulong entityIdentifier;

    bool isValid() const
    {
        return domainName.length != 0 && domainIdentifier != 0 && entityIdentifier != 0;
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
    ulong domainIdentifier;
    ulong entityIdentifier;
    EntityLifecycleEventKind kind;
}

/// Sulfur event type for entity lifecycle notifications.
static sulfur_event_type entityLifecycleEventType = sulfur_event_type(
    EntityLifecycleEvent.sizeof, null, null, null, null);

enum EntityStatus
{
    success,
    invalidIdentifier,
    duplicateIdentifier,
    entityNotFound,
    invalidLifecycleTransition,
    invalidRelationship,
    relationshipNotFound,
    domainDestroyed,
}

struct EntityConfig
{
    ulong identifier;
    string name;
    string description;
    string definitionIdentifier;
    string[] tags;
}

/// A live, domain-owned entity without component or spatial requirements.
final class Entity
{
    private ulong domainIdentifier;
    private ulong stableIdentifier;
    private EntityLifecycleState lifecycleState = EntityLifecycleState.active;
    private string entityName;
    private string entityDescription;
    private string definitionIdentifier;
    private string[] entityTags;
    private EntityReference[][string] relationships;
    private string domainName;

    this(string owningDomainName, ulong domainId, ulong entityId, const EntityConfig config)
    {
        domainName = owningDomainName;
        domainIdentifier = domainId;
        stableIdentifier = entityId;
        entityName = config.name;
        entityDescription = config.description;
        definitionIdentifier = config.definitionIdentifier;
        entityTags = config.tags.dup;
    }

    ulong id() { return stableIdentifier; }
    ulong domainId() { return domainIdentifier; }
    string name() { return entityName; }
    string description() { return entityDescription; }
    string definitionId() { return definitionIdentifier; }
    EntityLifecycleState state() { return lifecycleState; }

    EntityReference reference()
    {
        return EntityReference(domainName, domainIdentifier, stableIdentifier);
    }

    string[] tags()
    {
        return entityTags.dup;
    }

    bool hasTag(string tag)
    {
        foreach (existing; entityTags)
        {
            if (existing == tag) return true;
        }
        return false;
    }

    void addTag(string tag)
    {
        if (lifecycleState != EntityLifecycleState.destroyed && tag.length != 0 && !hasTag(tag))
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

    void setName(string value) { if (lifecycleState != EntityLifecycleState.destroyed) entityName = value; }
    void setDescription(string value) { if (lifecycleState != EntityLifecycleState.destroyed) entityDescription = value; }

    EntityReference[] related(string relationshipName)
    {
        EntityReference[]* found = relationshipName in relationships;
        return found is null ? null : (*found).dup;
    }

    string[] relationshipNames()
    {
        string[] result;
        foreach (name, targets; relationships)
        {
            if (targets.length != 0) result ~= name;
        }
        return result;
    }

    private bool hasRelationship(string name, EntityReference target)
    {
        EntityReference[]* found = name in relationships;
        if (found is null) return false;
        foreach (existing; *found)
        {
            if (existing.domainIdentifier == target.domainIdentifier &&
                existing.entityIdentifier == target.entityIdentifier) return true;
        }
        return false;
    }

    private EntityStatus addRelationship(string name, EntityReference target)
    {
        if (lifecycleState == EntityLifecycleState.destroyed || name.length == 0)
            return EntityStatus.invalidRelationship;
        if (hasRelationship(name, target)) return EntityStatus.success;
        relationships[name] ~= target;
        return EntityStatus.success;
    }

    private EntityStatus removeRelationship(string name, EntityReference target)
    {
        EntityReference[]* found = name in relationships;
        if (found is null) return EntityStatus.relationshipNotFound;
        foreach (index, existing; *found)
        {
            if (existing.domainIdentifier == target.domainIdentifier &&
                existing.entityIdentifier == target.entityIdentifier)
            {
                *found = (*found)[0 .. index] ~ (*found)[index + 1 .. $];
                if ((*found).length == 0) relationships.remove(name);
                return EntityStatus.success;
            }
        }
        return EntityStatus.relationshipNotFound;
    }

    private void removeDestroyedRelationship(EntityReference target)
    {
        foreach (name; relationshipNames())
        {
            removeRelationship(name, target);
        }
    }

    private void markDestroyed()
    {
        lifecycleState = EntityLifecycleState.destroyed;
        relationships = null;
    }
}

private enum PendingEntityOperationKind
{
    create,
    destroy,
}

private struct PendingEntityOperation
{
    PendingEntityOperationKind kind;
    EntityConfig config;
    ulong entityIdentifier;
}

/// Domain-owned entity storage and lifecycle manager.
final class EntityManager
{
    private Entity[ulong] entities;
    private ulong[] identifiers;
    private ulong nextIdentifier = 1;
    private ulong domainIdentifier;
    private sulfur_runtime* nativeRuntime;
    private bool domainDestroyed;
    private ulong mutationDepth;
    private PendingEntityOperation[] pendingOperations;
    private string domainName;

    this(string owningDomainName, ulong domainId, sulfur_runtime* runtime)
    {
        domainName = owningDomainName;
        domainIdentifier = domainId;
        nativeRuntime = runtime;
    }

    ulong domainId() { return domainIdentifier; }
    size_t count() { return identifiers.length; }

    EntityStatus create(EntityConfig config, out Entity entity)
    {
        entity = null;
        if (domainDestroyed) return EntityStatus.domainDestroyed;
        if (mutationDepth != 0)
        {
            pendingOperations ~= PendingEntityOperation(PendingEntityOperationKind.create,
                config, 0);
            return EntityStatus.success;
        }
        return createImmediate(config, entity);
    }

    private EntityStatus createImmediate(EntityConfig config, out Entity entity)
    {
        entity = null;
        ulong requested = config.identifier;
        if (requested == 0)
        {
            do
            {
                requested = nextIdentifier++;
            }
            while ((requested in entities) !is null);
        }
        else if ((requested in entities) !is null)
        {
            return EntityStatus.duplicateIdentifier;
        }
        else
        {
            nextIdentifier = requested >= nextIdentifier ? requested + 1 : nextIdentifier;
        }

        config.identifier = requested;
        entity = new Entity(domainName, domainIdentifier, requested, config);
        entities[requested] = entity;
        identifiers ~= requested;
        emitLifecycle(EntityLifecycleEventKind.created, requested);
        return EntityStatus.success;
    }

    bool lookup(ulong identifier, out Entity entity)
    {
        Entity* found = identifier in entities;
        if (found is null)
        {
            entity = null;
            return false;
        }
        entity = *found;
        if (entity.state() == EntityLifecycleState.destroyed)
        {
            entity = null;
            return false;
        }
        return true;
    }

    Entity[] enumerate()
    {
        Entity[] result;
        foreach (identifier; identifiers)
        {
            Entity* found = identifier in entities;
            if (found !is null && (*found).state() != EntityLifecycleState.destroyed)
                result ~= *found;
        }
        return result;
    }

    EntityStatus activate(ulong identifier)
    {
        if (domainDestroyed) return EntityStatus.domainDestroyed;
        Entity entity;
        if (!lookup(identifier, entity)) return EntityStatus.entityNotFound;
        if (entity.state() == EntityLifecycleState.destroyed)
            return EntityStatus.invalidLifecycleTransition;
        if (entity.state() == EntityLifecycleState.active) return EntityStatus.success;
        entity.lifecycleState = EntityLifecycleState.active;
        emitLifecycle(EntityLifecycleEventKind.activated, identifier);
        return EntityStatus.success;
    }

    EntityStatus deactivate(ulong identifier)
    {
        if (domainDestroyed) return EntityStatus.domainDestroyed;
        Entity entity;
        if (!lookup(identifier, entity)) return EntityStatus.entityNotFound;
        if (entity.state() == EntityLifecycleState.destroyed)
            return EntityStatus.invalidLifecycleTransition;
        if (entity.state() == EntityLifecycleState.inactive) return EntityStatus.success;
        entity.lifecycleState = EntityLifecycleState.inactive;
        emitLifecycle(EntityLifecycleEventKind.deactivated, identifier);
        return EntityStatus.success;
    }

    EntityStatus destroy(ulong identifier)
    {
        if (domainDestroyed) return EntityStatus.success;
        if (mutationDepth != 0)
        {
            pendingOperations ~= PendingEntityOperation(PendingEntityOperationKind.destroy,
                EntityConfig.init, identifier);
            return EntityStatus.success;
        }
        return destroyImmediate(identifier);
    }

    private EntityStatus destroyImmediate(ulong identifier)
    {
        Entity entity;
        if (!lookup(identifier, entity)) return EntityStatus.entityNotFound;
        EntityReference target = entity.reference();
        entity.markDestroyed();
        foreach (other; enumerate())
        {
            other.removeDestroyedRelationship(target);
        }
        entities.remove(identifier);
        emitLifecycle(EntityLifecycleEventKind.destroyed, identifier);
        foreach (index, existing; identifiers)
        {
            if (existing == identifier)
            {
                identifiers = identifiers[0 .. index] ~ identifiers[index + 1 .. $];
                break;
            }
        }
        return EntityStatus.success;
    }

    EntityStatus resolve(EntityReference reference, out Entity entity)
    {
        entity = null;
        if (!reference.isValid() || reference.domainName != domainName ||
            reference.domainIdentifier != domainIdentifier)
            return EntityStatus.entityNotFound;
        if (!lookup(reference.entityIdentifier, entity))
            return EntityStatus.entityNotFound;
        return EntityStatus.success;
    }

    EntityStatus addRelationship(ulong sourceIdentifier, string name,
        EntityReference target)
    {
        if (domainDestroyed) return EntityStatus.domainDestroyed;
        Entity source;
        if (!lookup(sourceIdentifier, source)) return EntityStatus.entityNotFound;
        Entity targetEntity;
        if (target.domainIdentifier != domainIdentifier ||
            !lookup(target.entityIdentifier, targetEntity))
            return EntityStatus.invalidRelationship;
        return source.addRelationship(name, target);
    }

    EntityStatus removeRelationship(ulong sourceIdentifier, string name,
        EntityReference target)
    {
        if (domainDestroyed) return EntityStatus.domainDestroyed;
        Entity source;
        if (!lookup(sourceIdentifier, source)) return EntityStatus.entityNotFound;
        return source.removeRelationship(name, target);
    }

    void beginMutationBoundary()
    {
        ++mutationDepth;
    }

    void endMutationBoundary()
    {
        if (mutationDepth == 0) return;
        --mutationDepth;
        if (mutationDepth == 0) processPendingOperations();
    }

    private void processPendingOperations()
    {
        while (pendingOperations.length != 0)
        {
            PendingEntityOperation[] current = pendingOperations;
            pendingOperations = null;
            foreach (operation; current)
            {
                if (operation.kind == PendingEntityOperationKind.create)
                {
                    Entity created;
                    createImmediate(operation.config, created);
                }
                else
                {
                    destroyImmediate(operation.entityIdentifier);
                }
            }
        }
    }

    void destroyAll()
    {
        domainDestroyed = true;
        pendingOperations = null;
        while (identifiers.length != 0)
        {
            ulong identifier = identifiers[$ - 1];
            destroyImmediate(identifier);
        }
    }

    private void emitLifecycle(EntityLifecycleEventKind kind, ulong entityIdentifier)
    {
        if (nativeRuntime is null) return;
        sulfur_event_context* events;
        if (sulfur_runtime_get_events(nativeRuntime, &events) != SULFUR_STATUS_SUCCESS ||
            events is null) return;
        EntityLifecycleEvent payload;
        payload.domainIdentifier = domainIdentifier;
        payload.entityIdentifier = entityIdentifier;
        payload.kind = kind;
        beginMutationBoundary();
        sulfur_event_emit(events, &entityLifecycleEventType, &payload);
        endMutationBoundary();
    }
}
