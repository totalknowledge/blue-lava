// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.network_identity;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.entity_model;
import bluelava.sulfur.native;
import std.stdio : stderr;

/// Identity of an entity shared by the authority and its replicas. The authority allocates
/// identifiers in increasing order from 1 and never reuses them within a context, so a stale
/// identifier cannot name a different entity. It carries no native handle, entity identifier or
/// generation.
struct NetworkEntityId
{
    ulong value;

    bool valid() const
    {
        return value != 0;
    }
}

enum NetworkIdentityStatus : uint
{
    success = 0,
    invalidArgument,
    entityNotFound,
    alreadyBound,
    contextDestroyed,
}

private struct EntityKey
{
    ulong domain;
    ulong entity;
}

/// Context-owned map between live entities and network entity identifiers. On the authority,
/// `identify` allocates identifiers. On a replica, `bind` records which local entity stands for an
/// authority's identifier. Identifiers are released when their entity or domain is destroyed.
/// Owner-thread only, like the context.
final class NetworkEntityRegistry
{
    private EngineContext engine;
    private EntityReference[ulong] entities;
    private ulong[EntityKey] identifiers;
    private ulong nextIdentifier = 1;
    private sulfur_event_subscription entitySubscription;
    private sulfur_event_subscription domainSubscription;
    private bool destroyed;

    package this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    /// Subscribes to entity and domain destruction. Called once by `EngineContext.create`.
    package sulfur_status attach()
    {
        sulfur_status status = engine.registerEvent(&entityLifecycleEventType, 0, &onEntityLifecycle,
            cast(void*) this, &entitySubscription);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return engine.registerEvent(&domainDestroyedEventType, 0, &onDomainDestroyed,
            cast(void*) this, &domainSubscription);
    }

    /// The identifier of a live entity, allocating one on first use. Used by the authority.
    NetworkIdentityStatus identify(EntityReference entity, out NetworkEntityId identifier)
    {
        if (destroyed || engine.isDestroyed())
        {
            return NetworkIdentityStatus.contextDestroyed;
        }
        if (!live(entity))
        {
            return NetworkIdentityStatus.entityNotFound;
        }
        if (find(entity, identifier))
        {
            return NetworkIdentityStatus.success;
        }
        while ((nextIdentifier in entities) !is null)
        {
            ++nextIdentifier;
        }
        identifier = NetworkEntityId(nextIdentifier++);
        store(identifier, entity);
        return NetworkIdentityStatus.success;
    }

    /// The identifier already assigned to `entity`, without allocating one.
    bool find(EntityReference entity, out NetworkEntityId identifier) const
    {
        const(ulong)* found = EntityKey(entity.domainIdentifier, entity.entityIdentifier) in identifiers;
        if (found is null || entities[*found].generation != entity.generation)
        {
            return false;
        }
        identifier = NetworkEntityId(*found);
        return true;
    }

    /// The live entity an identifier names.
    bool resolve(NetworkEntityId identifier, out EntityReference entity) const
    {
        if (const(EntityReference)* found = identifier.value in entities)
        {
            entity = *found;
            return true;
        }
        return false;
    }

    /// The persistent identity of the entity an identifier names.
    bool persistentId(NetworkEntityId identifier, out PersistentEntityId persistent) const
    {
        EntityReference entity;
        if (!resolve(identifier, entity))
        {
            return false;
        }
        persistent = entity.persistentId();
        return true;
    }

    /// Records that the local `entity` stands for the authority's `identifier`. Used by replicas.
    NetworkIdentityStatus bind(NetworkEntityId identifier, EntityReference entity)
    {
        if (destroyed || engine.isDestroyed())
        {
            return NetworkIdentityStatus.contextDestroyed;
        }
        if (!identifier.valid())
        {
            return NetworkIdentityStatus.invalidArgument;
        }
        if (!live(entity))
        {
            return NetworkIdentityStatus.entityNotFound;
        }
        NetworkEntityId existing;
        if ((identifier.value in entities) !is null || find(entity, existing))
        {
            return NetworkIdentityStatus.alreadyBound;
        }
        store(identifier, entity);
        return NetworkIdentityStatus.success;
    }

    /// Forgets an identifier without destroying its entity.
    void unbind(NetworkEntityId identifier)
    {
        if (const(EntityReference)* found = identifier.value in entities)
        {
            identifiers.remove(EntityKey(found.domainIdentifier, found.entityIdentifier));
            entities.remove(identifier.value);
        }
    }

    size_t count() const
    {
        return entities.length;
    }

    /// Unsubscribes and forgets every identifier. Called by `EngineContext.destroy`.
    package void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        foreach (subscription; [entitySubscription, domainSubscription])
        {
            if (subscription != 0 && !engine.isDestroyed())
            {
                cast(void) engine.unregisterEvent(subscription);
            }
        }
        entities = null;
        identifiers = null;
    }

    private bool live(EntityReference entity)
    {
        Domain domain;
        Entity resolved;
        return engine.domains().lookup(entity.domainName, domain) && domain.id() == entity.domainIdentifier &&
            domain.entities().resolve(entity, resolved) == EntityStatus.success;
    }

    private void store(NetworkEntityId identifier, EntityReference entity)
    {
        entities[identifier.value] = entity;
        identifiers[EntityKey(entity.domainIdentifier, entity.entityIdentifier)] = identifier.value;
    }

    private void release(bool delegate(EntityKey) matches)
    {
        EntityKey[] removed;
        foreach (key, identifier; identifiers)
        {
            if (matches(key))
            {
                removed ~= key;
            }
        }
        foreach (key; removed)
        {
            entities.remove(identifiers[key]);
            identifiers.remove(key);
        }
    }

    private extern(C) static sulfur_event_flow onEntityLifecycle(const(void)* payload, void* user)
    {
        try
        {
            auto registry = cast(NetworkEntityRegistry) user;
            auto event = *cast(const(EntityLifecycleEvent)*) payload;
            if (event.contextIdentifier == registry.engine.id() &&
                event.kind == EntityLifecycleEventKind.destroyed)
            {
                registry.release((EntityKey key) => key.domain == event.domainIdentifier &&
                    key.entity == event.entityIdentifier);
            }
        }
        catch (Exception error)
        {
            reportHandlerFailure(error);
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onDomainDestroyed(const(void)* payload, void* user)
    {
        try
        {
            auto registry = cast(NetworkEntityRegistry) user;
            auto event = *cast(const(DomainDestroyedEvent)*) payload;
            if (event.contextIdentifier == registry.engine.id())
            {
                registry.release((EntityKey key) => key.domain == event.domainIdentifier);
            }
        }
        catch (Exception error)
        {
            reportHandlerFailure(error);
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

private void reportHandlerFailure(Exception error)
{
    try
    {
        stderr.writeln("bluelava.core.network_identity: ", error.msg);
    }
    catch (Exception)
    {
    }
}
