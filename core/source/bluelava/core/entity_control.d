// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity_control;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainDestroyedEvent, DomainLifecycleState, domainDestroyedEventType;
import bluelava.core.entity_model;
import bluelava.core.membership;
import bluelava.core.participant;
import bluelava.core.persistence_core_participants : coreEntitiesParticipantId;
import bluelava.core.persistence_model;
import bluelava.core.persistence_participant;
import bluelava.core.persistence_storage : persistenceEntryCompositeKey;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.sulfur.native;
import std.conv : to;
import std.stdio : stderr;

/// Persistence participant identifier of entity ownership and control.
enum string coreEntityControlParticipantId = "bluelava.core.entity-control";

/// What happens to a participant's entities when it stops being a member of their domain, for
/// example because it left the domain or disconnected for good.
enum EntityDeparturePolicy : uint
{
    /// Ownership and control return to the authority.
    release = 0,
    /// The participant's owned entities are destroyed.
    destroy = 1,
    /// Control returns to the authority, but ownership stays recorded for the principal and is
    /// reclaimed when that principal is admitted to the domain again.
    retainForPrincipal = 2,
}

enum EntityControlStatus : uint
{
    success = 0,
    invalidArgument,
    entityNotFound,
    participantNotJoined,
    notMember,
    notPermitted,
    contextDestroyed,
}

/// Ownership and control of one entity. A participant identifier of 0 means the authority, the
/// engine process itself. The owner decides who controls the entity; the controller's commands
/// drive it. Principals identify the participants across reconnections and saved games.
struct EntityControlInfo
{
    EntityReference entity;
    ParticipantId owner;
    ParticipantId controller;
    string ownerPrincipal;
    string controllerPrincipal;
}

/// Sulfur event payload emitted whenever an entity's owner or controller changes.
struct EntityControlEvent
{
    ulong contextIdentifier;
    ulong domainIdentifier;
    ulong entityIdentifier;
    uint generation;
    ulong previousOwner;
    ulong owner;
    ulong previousController;
    ulong controller;
}

/// Sulfur event type for entity ownership and control changes.
static immutable sulfur_event_type entityControlEventType = sulfur_event_type(
    EntityControlEvent.sizeof, null, null, null, null);

private struct EntityKey
{
    ulong domain;
    ulong entity;
}

/// Context-owned ownership and control of entities by participants. State is stored as Blue Lava
/// records keyed by entity identity, never as native handles. Entities without a record belong to
/// the authority. Owner-thread only, like the context.
///
/// Rules: the authority may assign or revoke the owner and controller of any entity. An owner may
/// transfer ownership and choose the controller of its own entities. A new owner or controller must
/// be a `joined` member of the entity's domain. Changing the owner revokes the controller unless
/// the new owner is the controller. Records end when the entity or its domain is destroyed, and a
/// participant's records follow the departure policy when it stops being a member of the domain.
final class EntityControl
{
    private EngineContext engine;
    private EntityControlInfo[EntityKey] records;
    private EntityDeparturePolicy departure = EntityDeparturePolicy.release;
    private sulfur_event_subscription membershipSubscription;
    private sulfur_event_subscription entitySubscription;
    private sulfur_event_subscription domainSubscription;
    private EntityControlPersistenceParticipant persistenceParticipantInstance;
    private bool destroyed;

    package this(EngineContext owningContext)
    {
        engine = owningContext;
        persistenceParticipantInstance = new EntityControlPersistenceParticipant(this);
    }

    /// Subscribes to membership, entity and domain events. Called once by `EngineContext.create`.
    package sulfur_status attach()
    {
        sulfur_status status = engine.registerEvent(&domainMembershipEventType, 0, &onMembership,
            cast(void*) this, &membershipSubscription);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = engine.registerEvent(&entityLifecycleEventType, 0, &onEntityLifecycle,
                cast(void*) this, &entitySubscription);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = engine.registerEvent(&domainDestroyedEventType, 0, &onDomainDestroyed,
                cast(void*) this, &domainSubscription);
        }
        return status;
    }

    /// Persistence participant saving ownership and control by principal and persistent entity
    /// identity. Registered with the context's persistence manager.
    PersistenceParticipant persistenceParticipant()
    {
        return persistenceParticipantInstance;
    }

    EntityDeparturePolicy departurePolicy() const
    {
        return departure;
    }

    void setDeparturePolicy(EntityDeparturePolicy policy)
    {
        departure = policy;
    }

    /// Makes `newOwner` the owner of `entity`, or returns it to the authority when `newOwner` is 0.
    /// `actor` is 0 for the authority or the participant requesting the change, which must be the
    /// current owner.
    EntityControlStatus assignOwner(EntityReference entity, ParticipantId newOwner,
        ParticipantId actor = ParticipantId.init)
    {
        EntityControlStatus status = checkChange(entity, newOwner, actor);
        if (status != EntityControlStatus.success)
        {
            return status;
        }
        EntityControlInfo before = current(entity);
        EntityControlInfo after = before;
        after.entity = entity;
        after.owner = newOwner;
        after.ownerPrincipal = principalOf(newOwner);
        if (before.controller != newOwner || !newOwner.valid())
        {
            after.controller = ParticipantId.init;
            after.controllerPrincipal = null;
        }
        store(after, before);
        return EntityControlStatus.success;
    }

    /// Makes `newController` the controller of `entity`, or revokes control when it is 0. `actor` is
    /// 0 for the authority or the participant requesting the change, which must be the owner.
    EntityControlStatus assignController(EntityReference entity, ParticipantId newController,
        ParticipantId actor = ParticipantId.init)
    {
        EntityControlStatus status = checkChange(entity, newController, actor);
        if (status != EntityControlStatus.success)
        {
            return status;
        }
        EntityControlInfo before = current(entity);
        EntityControlInfo after = before;
        after.entity = entity;
        after.controller = newController;
        after.controllerPrincipal = principalOf(newController);
        store(after, before);
        return EntityControlStatus.success;
    }

    /// Reads the record of a live entity. Entities without a record belong to the authority.
    bool find(EntityReference entity, out EntityControlInfo info) const
    {
        if (const(EntityControlInfo)* found = EntityKey(entity.domainIdentifier, entity.entityIdentifier) in records)
        {
            if (found.entity.generation == entity.generation)
            {
                info = *found;
                return true;
            }
        }
        return false;
    }

    ParticipantId owner(EntityReference entity) const
    {
        EntityControlInfo info;
        return find(entity, info) ? info.owner : ParticipantId.init;
    }

    ParticipantId controller(EntityReference entity) const
    {
        EntityControlInfo info;
        return find(entity, info) ? info.controller : ParticipantId.init;
    }

    /// Whether `participant` may drive `entity`: it is the controller, or the owner of an entity
    /// without a controller.
    bool canControl(ParticipantId participant, EntityReference entity) const
    {
        EntityControlInfo info;
        if (!participant.valid() || !find(entity, info))
        {
            return false;
        }
        return info.controller.valid() ? info.controller == participant : info.owner == participant;
    }

    /// Entities `participant` may drive (`canControl`).
    EntityReference[] controlledBy(ParticipantId participant) const
    {
        EntityReference[] result;
        foreach (ref info; records)
        {
            if (participant.valid() &&
                (info.controller.valid() ? info.controller == participant : info.owner == participant))
            {
                result ~= info.entity;
            }
        }
        return result;
    }

    /// Entities owned by `participant`.
    EntityReference[] ownedBy(ParticipantId participant) const
    {
        EntityReference[] result;
        foreach (ref info; records)
        {
            if (participant.valid() && info.owner == participant)
            {
                result ~= info.entity;
            }
        }
        return result;
    }

    /// Unsubscribes. Called by `EngineContext.destroy`.
    package void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        foreach (subscription; [membershipSubscription, entitySubscription, domainSubscription])
        {
            if (subscription != 0)
            {
                cast(void) engine.unregisterEvent(subscription);
            }
        }
        membershipSubscription = 0;
        entitySubscription = 0;
        domainSubscription = 0;
    }

    private EntityControlStatus checkChange(EntityReference entity, ParticipantId target,
        ParticipantId actor)
    {
        if (destroyed || engine.isDestroyed())
        {
            return EntityControlStatus.contextDestroyed;
        }
        if (!liveEntity(entity))
        {
            return EntityControlStatus.entityNotFound;
        }
        if (actor.valid() && owner(entity) != actor)
        {
            return EntityControlStatus.notPermitted;
        }
        if (target.valid())
        {
            ParticipantInfo info;
            if (!engine.participants().find(target, info) || info.state != ParticipantState.joined)
            {
                return EntityControlStatus.participantNotJoined;
            }
            if (!engine.membership().isMember(target, entity.domainName))
            {
                return EntityControlStatus.notMember;
            }
        }
        return EntityControlStatus.success;
    }

    private bool liveEntity(EntityReference entity)
    {
        Domain domain;
        if (!entity.isValid() || !engine.domains().lookup(entity.domainName, domain) ||
            domain.id() != entity.domainIdentifier)
        {
            return false;
        }
        Entity resolved;
        return domain.entities().resolve(entity, resolved) == EntityStatus.success;
    }

    private string principalOf(ParticipantId participant)
    {
        ParticipantInfo info;
        if (participant.valid() && engine.participants().find(participant, info))
        {
            return info.principal;
        }
        return null;
    }

    private EntityControlInfo current(EntityReference entity) const
    {
        EntityControlInfo info;
        if (!find(entity, info))
        {
            info.entity = entity;
        }
        return info;
    }

    private void store(EntityControlInfo after, const EntityControlInfo before)
    {
        auto key = EntityKey(after.entity.domainIdentifier, after.entity.entityIdentifier);
        if (!after.owner.valid() && !after.controller.valid() && after.ownerPrincipal.length == 0 &&
            after.controllerPrincipal.length == 0)
        {
            records.remove(key);
        }
        else
        {
            records[key] = after;
        }
        if (before.owner != after.owner || before.controller != after.controller)
        {
            notify(after.entity, before, after);
        }
    }

    private void notify(EntityReference entity, const EntityControlInfo before, const EntityControlInfo after)
    {
        if (engine.isDestroyed())
        {
            return;
        }
        EntityControlEvent event;
        event.contextIdentifier = engine.id();
        event.domainIdentifier = entity.domainIdentifier;
        event.entityIdentifier = entity.entityIdentifier;
        event.generation = entity.generation;
        event.previousOwner = before.owner.value;
        event.owner = after.owner.value;
        event.previousController = before.controller.value;
        event.controller = after.controller.value;
        cast(void) engine.emitEvent(&entityControlEventType, &event);
    }

    /// Applies the departure policy to `participant`'s records in the domain it left.
    private void participantLeft(ParticipantId participant, ulong domainIdentifier)
    {
        EntityReference[] toDestroy;
        foreach (key; records.keys)
        {
            EntityControlInfo* found = key in records;
            if (found is null || key.domain != domainIdentifier ||
                (found.owner != participant && found.controller != participant))
            {
                continue;
            }
            EntityControlInfo before = *found;
            EntityControlInfo after = before;
            if (after.controller == participant)
            {
                after.controller = ParticipantId.init;
                after.controllerPrincipal = null;
            }
            if (after.owner == participant)
            {
                final switch (departure)
                {
                case EntityDeparturePolicy.release:
                    after.owner = ParticipantId.init;
                    after.ownerPrincipal = null;
                    break;
                case EntityDeparturePolicy.destroy:
                    after.owner = ParticipantId.init;
                    after.ownerPrincipal = null;
                    toDestroy ~= after.entity;
                    break;
                case EntityDeparturePolicy.retainForPrincipal:
                    after.owner = ParticipantId.init;
                    after.controller = ParticipantId.init;
                    break;
                }
            }
            store(after, before);
        }
        foreach (entity; toDestroy)
        {
            Domain domain;
            if (engine.domains().lookup(entity.domainName, domain))
            {
                EntityOperationOutcome outcome;
                cast(void) domain.entities().destroy(entity, outcome);
            }
        }
    }

    /// Gives a newly admitted participant the records retained for its principal in that domain.
    private void participantAdmitted(ParticipantId participant, ulong domainIdentifier)
    {
        string principal = principalOf(participant);
        if (principal.length == 0)
        {
            return;
        }
        foreach (key; records.keys)
        {
            EntityControlInfo* found = key in records;
            if (found is null || key.domain != domainIdentifier)
            {
                continue;
            }
            EntityControlInfo before = *found;
            EntityControlInfo after = before;
            if (!after.owner.valid() && after.ownerPrincipal == principal)
            {
                after.owner = participant;
            }
            if (!after.controller.valid() && after.controllerPrincipal == principal)
            {
                after.controller = participant;
            }
            store(after, before);
        }
    }

    private void removeWhere(bool delegate(EntityKey) matches)
    {
        foreach (key; records.keys)
        {
            if (matches(key))
            {
                EntityControlInfo before = records[key];
                records.remove(key);
                if (before.owner.valid() || before.controller.valid())
                {
                    notify(before.entity, before, EntityControlInfo.init);
                }
            }
        }
    }

    private extern(C) static sulfur_event_flow onMembership(const(void)* payload, void* user)
    {
        try
        {
            auto control = cast(EntityControl) user;
            auto event = cast(const(DomainMembershipEvent)*) payload;
            if (event.contextIdentifier != control.engine.id())
            {
                return SULFUR_EVENT_CONTINUE;
            }
            if (event.change == DomainMembershipChange.admitted)
            {
                control.participantAdmitted(ParticipantId(event.participant), event.domainIdentifier);
            }
            else if (event.reason != DomainMembershipEndReason.domainDestroyed)
            {
                control.participantLeft(ParticipantId(event.participant), event.domainIdentifier);
            }
        }
        catch (Exception error)
        {
            reportHandlerFailure(error);
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onEntityLifecycle(const(void)* payload, void* user)
    {
        try
        {
            auto control = cast(EntityControl) user;
            auto event = *cast(const(EntityLifecycleEvent)*) payload;
            if (event.contextIdentifier == control.engine.id() &&
                event.kind == EntityLifecycleEventKind.destroyed)
            {
                control.removeWhere((EntityKey key) => key.domain == event.domainIdentifier &&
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
            auto control = cast(EntityControl) user;
            auto event = *cast(const(DomainDestroyedEvent)*) payload;
            if (event.contextIdentifier == control.engine.id())
            {
                control.removeWhere((EntityKey key) => key.domain == event.domainIdentifier);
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
        stderr.writeln("bluelava.core.entity_control: ", error.msg);
    }
    catch (Exception)
    {
    }
}

/// Saves entity ownership and control by persistent entity identity and principal, never by
/// participant identifier, which is meaningful only within one context. Restored records belong
/// to their principals and are claimed when those principals are admitted to the entity's domain.
final class EntityControlPersistenceParticipant : PersistenceParticipant
{
    private EntityControl control;
    private bool[string][string] capturedKeysByScope;

    package this(EntityControl owner)
    {
        control = owner;
    }

    override string participantIdentifier() const
    {
        return coreEntityControlParticipantId;
    }

    override uint persistenceSchemaVersion() const
    {
        return 1;
    }

    override PersistenceRestoreStage restoreStage() const
    {
        return PersistenceRestoreStage.relationships;
    }

    override string[] applicableScopes() const
    {
        return null;
    }

    override string[] restoreDependencies() const
    {
        return [coreEntitiesParticipantId];
    }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        bool[string] currentKeys;
        if (context.policy.includeEntities && context.permitsParticipant(participantIdentifier()))
        {
            foreach (ref info; control.records)
            {
                if (info.ownerPrincipal.length == 0 && info.controllerPrincipal.length == 0)
                {
                    continue;
                }
                Domain domain;
                Entity entity;
                if (!context.permitsDomain(info.entity.domainName) ||
                    !control.engine.domains().lookup(info.entity.domainName, domain) ||
                    domain.entities().resolve(info.entity, entity) != EntityStatus.success ||
                    !context.permitsEntity(entity))
                {
                    continue;
                }
                string key = "entity:" ~ info.entity.domainName ~ ":" ~ info.entity.entityIdentifier.to!string;
                currentKeys[key] = true;
                entries ~= PersistenceEntry(participantIdentifier(), key, persistenceSchemaVersion(), false,
                    propMap([
                        PropertyMapEntry("domain", propString(info.entity.domainName)),
                        PropertyMapEntry("entityId", propUint(info.entity.entityIdentifier)),
                        PropertyMapEntry("ownerPrincipal", propString(info.ownerPrincipal)),
                        PropertyMapEntry("controllerPrincipal", propString(info.controllerPrincipal)),
                    ]));
            }
        }
        capturedKeysByScope[context.scopeDef.identifier] = currentKeys;
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        bool[string] previous;
        if (auto found = context.scopeDef.identifier in capturedKeysByScope)
        {
            previous = (*found).dup;
        }
        PersistenceStatus status = captureState(context, entries, error);
        if (status != PersistenceStatus.success)
        {
            return status;
        }
        bool[string] current = capturedKeysByScope[context.scopeDef.identifier];
        foreach (key; previous.byKey)
        {
            if ((key in current) is null)
            {
                deletedKeys ~= persistenceEntryCompositeKey(participantIdentifier(), key);
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        error = null;
        foreach (ref entry; entries)
        {
            if (entry.deleted)
            {
                continue;
            }
            if (entry.payload.kind != PropertyValueKind.map ||
                propMapString(entry.payload, "domain").length == 0 ||
                propMapUint(entry.payload, "entityId") == 0)
            {
                error = "Malformed entity control record '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.incrementalRestore)
        {
            control.removeWhere((EntityKey key) => true);
        }
        foreach (ref entry; entries)
        {
            if (entry.deleted)
            {
                continue;
            }
            string domainName = propMapString(entry.payload, "domain");
            ulong entityId = propMapUint(entry.payload, "entityId");
            EntityReference live;
            if (!context.resolveEntityReference(PersistentEntityId(domainName, entityId), live))
            {
                continue;
            }
            EntityControlInfo before = control.current(live);
            EntityControlInfo after;
            after.entity = live;
            after.ownerPrincipal = propMapString(entry.payload, "ownerPrincipal");
            after.controllerPrincipal = propMapString(entry.payload, "controllerPrincipal");
            control.store(after, before);
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        foreach (participant; control.engine.participants().participants())
        {
            if (participant.state != ParticipantState.joined)
            {
                continue;
            }
            foreach (domainIdentifier; control.engine.membership().domainsOf(participant.id))
            {
                Domain domain;
                if (control.engine.domains().lookup(domainIdentifier, domain))
                {
                    control.participantAdmitted(participant.id, domain.id());
                }
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        capturedKeysByScope = null;
    }
}
