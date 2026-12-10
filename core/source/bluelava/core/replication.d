// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.replication;

import bluelava.core.command;
import bluelava.core.component_pool : ComponentLifecycleEvent, ComponentStatus, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainConfig;
import bluelava.core.domain_types : DomainAuthority, DomainStatus;
import bluelava.core.entity_control : EntityControlEvent, entityControlEventType;
import bluelava.core.entity_model;
import bluelava.core.interest;
import bluelava.core.network_identity;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.serialization;
import bluelava.core.types;
import bluelava.sulfur.native;
import std.conv : to;
import std.stdio : stderr;

/// Full state of the replicated entities of one domain, sent when a participant starts or
/// restarts receiving the domain. A replica replaces everything it held for the domain.
enum replicationSnapshotMessage = "bluelava.replication.snapshot";
/// Ordered changes since the previous snapshot or update of a domain.
enum replicationUpdateMessage = "bluelava.replication.update";
/// Latest values of properties replicated over the unreliable channel.
enum replicationStateMessage = "bluelava.replication.state";
/// The participant no longer receives a domain.
enum replicationLeaveMessage = "bluelava.replication.leave";
/// Replica to authority: acknowledges a `state` sequence.
enum replicationAckMessage = "bluelava.replication.ack";
/// Replica to authority: asks for a new snapshot of a domain.
enum replicationResyncMessage = "bluelava.replication.resync";

/// Registers the replication message types. Both ends call this on their message registry;
/// already registered types are kept.
void registerReplicationMessages(ProtocolMessageRegistry registry)
{
    foreach (type; [
        ProtocolMessageType(replicationSnapshotMessage, 1, ProtocolDelivery.reliable,
            SerializationWorkload.replication),
        ProtocolMessageType(replicationUpdateMessage, 1, ProtocolDelivery.reliable,
            SerializationWorkload.replication),
        ProtocolMessageType(replicationStateMessage, 1, ProtocolDelivery.unreliable,
            SerializationWorkload.replication),
        ProtocolMessageType(replicationLeaveMessage, 1, ProtocolDelivery.reliable,
            SerializationWorkload.replication),
        ProtocolMessageType(replicationAckMessage, 1, ProtocolDelivery.unreliable,
            SerializationWorkload.replication),
        ProtocolMessageType(replicationResyncMessage, 1, ProtocolDelivery.reliable,
            SerializationWorkload.replication),
    ])
    {
        cast(void) registry.register(type);
    }
}

/// Counters from the most recent replication pass of a `ReplicationServer`.
struct ReplicationPassStatistics
{
    size_t views;
    size_t entities;
    size_t propertiesRead;
    size_t dirtyEntities;
    size_t snapshots;
    size_t updates;
    size_t stateMessages;
    size_t sendFailures;
}

private struct ReplicatedProperty
{
    size_t descriptorIndex;
    string identifier;
    PropertyReplication policy;
    ReplicationDelivery delivery;
    bool interpolated;
    bool entityReference;
}

private struct ReplicatedType
{
    bool replicated;
    TypeDescriptor descriptor;
    ReplicatedProperty[] properties;

    ptrdiff_t indexOf(string property) const
    {
        foreach (index, ref item; properties)
        {
            if (item.identifier == property)
            {
                return index;
            }
        }
        return -1;
    }
}

/// Replication metadata of registered types, derived once from `effectiveReplication` and rebuilt
/// when the set of registered types changes.
private final class ReplicatedTypeCache
{
    private EngineContext engine;
    private ReplicatedType[string] cached;
    private size_t registeredCount = size_t.max;

    this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    const(ReplicatedType)* lookup(string typeIdentifier)
    {
        size_t current = engine.types().count();
        if (current != registeredCount)
        {
            cached = null;
            registeredCount = current;
        }
        if (const(ReplicatedType)* found = typeIdentifier in cached)
        {
            return found;
        }
        ReplicatedType type;
        if (engine.types().lookup(typeIdentifier, type.descriptor))
        {
            type.replicated = type.descriptor.replication != PropertyReplication.inherit &&
                type.descriptor.replication != PropertyReplication.none;
            foreach (index, ref property; type.descriptor.properties)
            {
                PropertyReplication policy = effectiveReplication(type.descriptor, property);
                if (policy == PropertyReplication.none)
                {
                    continue;
                }
                type.replicated = true;
                type.properties ~= ReplicatedProperty(index, property.identifier, policy,
                    effectiveDelivery(type.descriptor, property), property.interpolated,
                    property.referenceKind == PropertyReferenceKind.entity);
            }
        }
        cached[typeIdentifier.idup] = type;
        return typeIdentifier in cached;
    }
}

private bool readProperty(const ref TypeDescriptor descriptor, size_t index, TypeRegistryReader reader,
    void* instance, out PropertyValue value)
{
    const(PropertyDescriptor)* property = &descriptor.properties[index];
    if (property.read !is null)
    {
        return property.read(instance, value);
    }
    return reader(descriptor.identifier, instance, property.identifier, value);
}

private alias TypeRegistryReader = bool delegate(string type, void* instance, string property,
    out PropertyValue value);

private struct WorldComponent
{
    string type;
    PropertyValue[] values;
}

private struct WorldEntity
{
    NetworkEntityId id;
    EntityReference reference;
    string name;
    string definition;
    bool active;
    ulong owner;
    ulong controller;
    WorldComponent[] components;

    const(WorldComponent)* component(string type) const
    {
        foreach (ref item; components)
        {
            if (item.type == type)
            {
                return &item;
            }
        }
        return null;
    }
}

/// Value equality by kind. Unused fields are ignored, so default NaN floating fields do not make
/// equal values differ.
private bool sameValue(const ref PropertyValue a, const ref PropertyValue b)
{
    if (a.kind != b.kind)
    {
        return false;
    }
    final switch (a.kind)
    {
    case PropertyValueKind.boolean:
        return a.booleanValue == b.booleanValue;
    case PropertyValueKind.signedInteger:
    case PropertyValueKind.enumeration:
        return a.signedValue == b.signedValue && a.unsignedValue == b.unsignedValue;
    case PropertyValueKind.unsignedInteger:
        return a.unsignedValue == b.unsignedValue;
    case PropertyValueKind.floatingPoint:
        return a.floatingValue == b.floatingValue ||
            (a.floatingValue != a.floatingValue && b.floatingValue != b.floatingValue);
    case PropertyValueKind.string:
        return a.stringValue == b.stringValue;
    case PropertyValueKind.unsupported:
        return true;
    case PropertyValueKind.bytes:
        return a.bytesValue == b.bytesValue;
    case PropertyValueKind.array:
        if (a.arrayValue.length != b.arrayValue.length)
        {
            return false;
        }
        foreach (index; 0 .. a.arrayValue.length)
        {
            if (!sameValue(a.arrayValue[index], b.arrayValue[index]))
            {
                return false;
            }
        }
        return true;
    case PropertyValueKind.map:
        if (a.mapValue.length != b.mapValue.length)
        {
            return false;
        }
        foreach (index; 0 .. a.mapValue.length)
        {
            if (a.mapValue[index].key != b.mapValue[index].key ||
                !sameValue(a.mapValue[index].value, b.mapValue[index].value))
            {
                return false;
            }
        }
        return true;
    }
}

private bool sameComponents(const(WorldComponent)[] a, const(WorldComponent)[] b)
{
    if (a.length != b.length)
    {
        return false;
    }
    foreach (index; 0 .. a.length)
    {
        if (a[index].type != b[index].type || a[index].values.length != b[index].values.length)
        {
            return false;
        }
        foreach (property; 0 .. a[index].values.length)
        {
            if (!sameValue(a[index].values[property], b[index].values[property]))
            {
                return false;
            }
        }
    }
    return true;
}

/// Divides the items of one kind of replication message between as many ordered messages as
/// needed. Each message stays within the replication serialization budget, within the frame that
/// the protocol and the transport carry as one unit for the message's delivery, and within
/// `replication.maxMessageBytes` when set. `envelope` is the message payload with empty item
/// arrays; its own fields are fixed in size, so it is measured once. An item too large for an
/// empty message is still sent alone, and its send reports the failure.
private struct MessageSegments
{
    private size_t nodeLimit;
    private size_t byteLimit;
    private size_t nodes;
    private size_t bytes;
    private size_t items;

    this(const SerializationBudget budget, size_t frameCapacity, size_t messageBytes, string type,
        const PropertyValue envelope)
    {
        PortableValueSize fixed = portableValueSize(envelope);
        size_t capacity = frameCapacity;
        if (messageBytes != 0 && messageBytes < capacity)
        {
            capacity = messageBytes;
        }
        size_t overhead = protocolFrameOverhead(type);
        size_t payload = capacity > overhead ? capacity - overhead : 0;
        if (budget.maxEncodedBytes < payload)
        {
            payload = budget.maxEncodedBytes;
        }
        nodeLimit = budget.maxNodes > fixed.nodes ? budget.maxNodes - fixed.nodes : 0;
        byteLimit = payload > fixed.bytes ? payload - fixed.bytes : 0;
    }

    /// Whether the current message has no room for an item of `size`, so a new message starts.
    bool full(const PortableValueSize size) const
    {
        return items != 0 && (nodes + size.nodes > nodeLimit || bytes + size.bytes > byteLimit);
    }

    void add(const PortableValueSize size)
    {
        nodes += size.nodes;
        bytes += size.bytes;
        ++items;
    }

    void clear()
    {
        nodes = 0;
        bytes = 0;
        items = 0;
    }
}

private struct ViewKey
{
    ulong participant;
    string domain;
}

private struct PropertyKey
{
    ulong entity;
    string component;
    size_t property;
}

private struct KnownComponent
{
    PropertyValue[] sent;
    bool[] hasSent;
}

private struct KnownEntity
{
    KnownComponent[string] components;
    ulong owner;
    ulong controller;
    bool active;
    string name;
}

private struct PendingValue
{
    PropertyValue value;
    ulong sentSequence;
}

private struct View
{
    ParticipantId participant;
    string domain;
    bool needsSnapshot = true;
    ulong sequence;
    ulong stateSequence;
    ulong commandSequenceSent;
    KnownEntity[ulong] known;
    PendingValue[PropertyKey] pending;
}

private struct StructuralKey
{
    ulong domain;
    ulong entity;
}

private bool visibleTo(PropertyReplication policy, ulong participant, const ref WorldEntity entity)
{
    final switch (policy)
    {
    case PropertyReplication.inherit:
    case PropertyReplication.none:
        return false;
    case PropertyReplication.everyone:
    case PropertyReplication.initialOnly:
        return true;
    case PropertyReplication.ownerOnly:
        return entity.owner == participant;
    case PropertyReplication.controllerOnly:
        return entity.controller == participant || (entity.controller == 0 && entity.owner == participant);
    }
}

/// Authority side of replication for one engine context. Each pass, run by a Sulfur end-of-tick
/// runtime hook or by `replicate`, it reads the replicated properties (PD-25) of the domains that
/// remote participants are members of, works out per entity what changed since the previous pass,
/// and sends each participant what its interest policy selects:
///
/// - a `snapshot` when it starts receiving a domain, after reconnecting, or when it asks to resync;
/// - ordered `update` messages with created and destroyed entities, added and removed components,
///   ownership changes and reliable property changes;
/// - `state` messages with unreliable property values, resent until acknowledged.
///
/// Entity and component lifecycle events and entity control events mark entities whose structure
/// changed, so a pass compares only those and the entities whose values changed. Call `close()`
/// before destroying the context. Owner-thread only.
final class ReplicationServer
{
    private EngineContext engine;
    private ProtocolHost host;
    private ReplicatedTypeCache typeCache;
    private InterestPolicy defaultInterest;
    private InterestPolicy[string] domainInterest;
    private View[ViewKey] views;
    private WorldEntity[ulong] previousWorld;
    private bool[StructuralKey] structural;
    private ulong[ulong] commandSequences;
    private sulfur_event_subscription componentSubscription;
    private sulfur_event_subscription entitySubscription;
    private sulfur_event_subscription controlSubscription;
    private sulfur_event_subscription commandSubscription;
    private sulfur_runtime_hook passHook;
    private ReplicationPassStatistics lastPass;
    private ulong currentServerTime;
    private bool closed;

    this(EngineContext context, ProtocolHost protocolHost)
    {
        engine = context;
        host = protocolHost;
        typeCache = new ReplicatedTypeCache(context);
        defaultInterest = new EverythingInterestPolicy();
        registerReplicationMessages(host.messages());
        cast(void) host.registerHandler(replicationAckMessage, &handleAck);
        cast(void) host.registerHandler(replicationResyncMessage, &handleResync);
        cast(void) engine.registerEvent(&componentLifecycleEventType, 0, &onComponentLifecycle,
            cast(void*) this, &componentSubscription);
        cast(void) engine.registerEvent(&entityLifecycleEventType, 0, &onEntityLifecycle,
            cast(void*) this, &entitySubscription);
        cast(void) engine.registerEvent(&entityControlEventType, 0, &onEntityControl,
            cast(void*) this, &controlSubscription);
        cast(void) engine.registerEvent(&commandResultEventType, 0, &onCommandResult,
            cast(void*) this, &commandSubscription);
        cast(void) engine.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 100, &replicationPassHook,
            cast(void*) this, &passHook);
    }

    /// Sets the interest policy for one domain, or for every domain without one when
    /// `domainIdentifier` is empty. Null restores the default `EverythingInterestPolicy`.
    void setInterestPolicy(string domainIdentifier, InterestPolicy policy)
    {
        if (domainIdentifier.length == 0)
        {
            defaultInterest = policy is null ? new EverythingInterestPolicy() : policy;
        }
        else if (policy is null)
        {
            domainInterest.remove(domainIdentifier);
        }
        else
        {
            domainInterest[domainIdentifier.idup] = policy;
        }
    }

    ReplicationPassStatistics statistics() const
    {
        return lastPass;
    }

    /// Runs one replication pass. `serverTimeNanoseconds` is sent with every message so replicas
    /// can interpolate; the runtime hook passes the runtime's elapsed time.
    void replicate(ulong serverTimeNanoseconds)
    {
        if (closed || engine.isDestroyed())
        {
            return;
        }
        currentServerTime = serverTimeNanoseconds;
        lastPass = ReplicationPassStatistics.init;
        reconcileViews();
        lastPass.views = views.length;

        bool[string] replicatedDomains;
        foreach (ref view; views)
        {
            replicatedDomains[view.domain] = true;
        }
        WorldEntity[ulong] currentWorld;
        foreach (domainIdentifier, unused; replicatedDomains)
        {
            Domain domain;
            if (!engine.domains().lookup(domainIdentifier, domain))
            {
                continue;
            }
            bool[ulong] dirty;
            WorldEntity[] world = capture(domain, dirty);
            foreach (ref entity; world)
            {
                currentWorld[entity.id.value] = entity;
            }
            EntityReference[] candidates;
            candidates.reserve(world.length);
            foreach (ref entity; world)
            {
                candidates ~= entity.reference;
            }
            InterestPolicy* specific = domainIdentifier in domainInterest;
            InterestPolicy policy = specific is null ? defaultInterest : *specific;
            foreach (key, ref view; views)
            {
                if (view.domain != domainIdentifier)
                {
                    continue;
                }
                bool[] interested = new bool[world.length];
                policy.select(view.participant, domain, candidates, interested);
                foreach (index, ref entity; world)
                {
                    if (entity.owner == view.participant.value || entity.controller == view.participant.value)
                    {
                        interested[index] = true;
                    }
                }
                if (view.needsSnapshot)
                {
                    sendSnapshot(view, domain, world, interested);
                }
                else
                {
                    sendChanges(view, domain, world, interested, dirty);
                }
            }
        }
        previousWorld = currentWorld;
        structural = null;
    }

    /// Stops replicating: removes the hook and subscriptions. Transports should be detached first.
    void close()
    {
        if (closed)
        {
            return;
        }
        closed = true;
        if (!engine.isDestroyed())
        {
            foreach (subscription; [componentSubscription, entitySubscription, controlSubscription,
                commandSubscription])
            {
                if (subscription != 0)
                {
                    cast(void) engine.unregisterEvent(subscription);
                }
            }
            if (passHook != 0)
            {
                cast(void) engine.removeRuntimeHook(passHook);
            }
        }
        views = null;
        previousWorld = null;
    }

    /// Creates views for every joined remote participant's memberships, removes the others, and
    /// tells participants that are still joined which domains they no longer receive.
    private void reconcileViews()
    {
        bool[ViewKey] wanted;
        foreach (info; engine.participants().participants())
        {
            if (info.kind != ParticipantKind.remote || info.state != ParticipantState.joined)
            {
                continue;
            }
            foreach (domainIdentifier; engine.membership().domainsOf(info.id))
            {
                auto key = ViewKey(info.id.value, domainIdentifier);
                wanted[key] = true;
                if ((key in views) is null)
                {
                    View view;
                    view.participant = info.id;
                    view.domain = domainIdentifier;
                    views[key] = view;
                }
            }
        }
        ViewKey[] removed;
        foreach (key, ref view; views)
        {
            if ((key in wanted) is null)
            {
                removed ~= key;
            }
        }
        foreach (key; removed)
        {
            ParticipantInfo info;
            if (engine.participants().find(ParticipantId(key.participant), info) &&
                info.state == ParticipantState.joined)
            {
                ProtocolMessage leave;
                leave.type = replicationLeaveMessage;
                leave.payload = propMap([PropertyMapEntry("domain", propString(key.domain))]);
                cast(void) send(ParticipantId(key.participant), leave);
            }
            views.remove(key);
        }
    }

    private WorldEntity[] capture(Domain domain, ref bool[ulong] dirty)
    {
        WorldEntity[] world;
        auto components = domain.components();
        TypeRegistryReader reader = (string type, void* instance, string property, out PropertyValue value) =>
            engine.types().getProperty(type, instance, property, value) == TypeRegistrationStatus.success;
        foreach (entity; domain.entities().enumerate())
        {
            WorldEntity item;
            foreach (typeIdentifier; components.componentTypes(entity.id()))
            {
                const(ReplicatedType)* type = typeCache.lookup(typeIdentifier);
                if (type is null || !type.replicated)
                {
                    continue;
                }
                void* instance = components.getRaw(entity.id(), typeIdentifier);
                if (instance is null)
                {
                    continue;
                }
                WorldComponent component;
                component.type = typeIdentifier;
                component.values = new PropertyValue[type.properties.length];
                foreach (index, ref property; type.properties)
                {
                    PropertyValue value;
                    if (readProperty(type.descriptor, property.descriptorIndex, reader, instance, value))
                    {
                        if (property.entityReference)
                        {
                            value = toNetworkReference(domain, value);
                        }
                        component.values[index] = value;
                    }
                    ++lastPass.propertiesRead;
                }
                item.components ~= component;
            }
            if (item.components.length == 0)
            {
                continue;
            }
            item.reference = entity.reference();
            if (engine.networkEntities().identify(item.reference, item.id) != NetworkIdentityStatus.success)
            {
                continue;
            }
            item.name = entity.name();
            item.definition = entity.definitionId();
            item.active = entity.state() == EntityLifecycleState.active;
            item.owner = engine.entityControl().owner(item.reference).value;
            item.controller = engine.entityControl().controller(item.reference).value;
            const(WorldEntity)* before = item.id.value in previousWorld;
            if (before is null || !sameComponents(before.components, item.components) ||
                (StructuralKey(domain.id(), entity.id()) in structural) !is null)
            {
                dirty[item.id.value] = true;
            }
            world ~= item;
        }
        lastPass.entities += world.length;
        lastPass.dirtyEntities += dirty.length;
        return world;
    }

    private PropertyValue toNetworkReference(Domain domain, PropertyValue value)
    {
        ulong identifier = value.kind == PropertyValueKind.unsignedInteger ? value.unsignedValue :
            value.kind == PropertyValueKind.signedInteger ? cast(ulong) value.signedValue : 0;
        Entity target;
        NetworkEntityId network;
        if (identifier != 0 && domain.entities().lookup(identifier, target))
        {
            cast(void) engine.networkEntities().identify(target.reference(), network);
        }
        return propUint(network.value);
    }

    private void sendSnapshot(ref View view, Domain domain, const(WorldEntity)[] world, const(bool)[] interested)
    {
        view.known = null;
        view.pending = null;
        DomainConfig config = domain.config();
        ulong commandSequence = commandSequences.get(view.participant.value, 0);
        PropertyValue snapshotPayload(size_t part, bool last, PropertyValue[] entities)
        {
            return propMap([
                PropertyMapEntry("domain", propString(view.domain)),
                PropertyMapEntry("name", propString(config.name)),
                PropertyMapEntry("description", propString(config.description)),
                PropertyMapEntry("sequence", propUint(view.sequence + 1)),
                PropertyMapEntry("part", propUint(part)),
                PropertyMapEntry("final", propBool(last)),
                PropertyMapEntry("serverTime", propUint(currentServerTime)),
                PropertyMapEntry("commandSequence", propUint(commandSequence)),
                PropertyMapEntry("entities", propArray(entities)),
            ]);
        }
        MessageSegments segments = segmentsFor(view, replicationSnapshotMessage, ProtocolDelivery.reliable,
            snapshotPayload(0, false, null));
        PropertyValue[][] parts = [null];
        foreach (index, ref entity; world)
        {
            if (!interested[index])
            {
                continue;
            }
            PropertyValue state = entityState(view, entity);
            PortableValueSize size = portableValueSize(state);
            if (segments.full(size))
            {
                parts ~= null;
                segments.clear();
            }
            parts[$ - 1] ~= state;
            segments.add(size);
        }
        foreach (part, entities; parts)
        {
            ProtocolMessage snapshot;
            snapshot.type = replicationSnapshotMessage;
            snapshot.payload = snapshotPayload(part, part + 1 == parts.length, entities);
            if (send(view.participant, snapshot) != ProtocolStatus.success)
            {
                view.known = null;
                return;
            }
            ++view.sequence;
        }
        view.needsSnapshot = false;
        view.commandSequenceSent = commandSequence;
        ++lastPass.snapshots;
    }

    private void sendChanges(ref View view, Domain domain, const(WorldEntity)[] world, const(bool)[] interested,
        const bool[ulong] dirty)
    {
        PropertyValue[] created;
        PropertyValue[] changed;
        PropertyValue[] destroyed;
        bool[ulong] present;
        foreach (index, ref entity; world)
        {
            if (!interested[index])
            {
                continue;
            }
            present[entity.id.value] = true;
            KnownEntity* known = entity.id.value in view.known;
            if (known is null)
            {
                created ~= entityState(view, entity);
                continue;
            }
            if ((entity.id.value in dirty) !is null)
            {
                PropertyValue change;
                if (entityChange(view, *known, entity, change))
                {
                    changed ~= change;
                }
            }
        }
        ulong[] gone;
        foreach (identifier, ref known; view.known)
        {
            if ((identifier in present) is null)
            {
                gone ~= identifier;
            }
        }
        foreach (identifier; gone)
        {
            view.known.remove(identifier);
            destroyed ~= propUint(identifier);
            PropertyKey[] stale;
            foreach (key, ref value; view.pending)
            {
                if (key.entity == identifier)
                {
                    stale ~= key;
                }
            }
            foreach (key; stale)
            {
                view.pending.remove(key);
            }
        }

        ulong commandSequence = commandSequences.get(view.participant.value, 0);
        if (created.length == 0 && changed.length == 0 && destroyed.length == 0 &&
            commandSequence == view.commandSequenceSent)
        {
            sendPendingState(view);
            return;
        }
        // Destroyed entities go first, then created ones, then changes, split across as many
        // ordered updates as the replication budget and the frame limits need.
        PropertyValue[][3] batch;
        PropertyValue updatePayload()
        {
            return propMap([
                PropertyMapEntry("domain", propString(view.domain)),
                PropertyMapEntry("sequence", propUint(view.sequence + 1)),
                PropertyMapEntry("serverTime", propUint(currentServerTime)),
                PropertyMapEntry("commandSequence", propUint(commandSequence)),
                PropertyMapEntry("destroyed", propArray(batch[0])),
                PropertyMapEntry("created", propArray(batch[1])),
                PropertyMapEntry("changed", propArray(batch[2])),
            ]);
        }
        MessageSegments segments = segmentsFor(view, replicationUpdateMessage, ProtocolDelivery.reliable,
            updatePayload());
        bool flush()
        {
            ProtocolMessage update;
            update.type = replicationUpdateMessage;
            update.payload = updatePayload();
            batch = [null, null, null];
            segments.clear();
            if (send(view.participant, update) != ProtocolStatus.success)
            {
                view.needsSnapshot = true;
                return false;
            }
            ++view.sequence;
            ++lastPass.updates;
            return true;
        }
        foreach (kind, items; [destroyed, created, changed])
        {
            foreach (ref item; items)
            {
                PortableValueSize size = portableValueSize(item);
                if (segments.full(size) && !flush())
                {
                    return;
                }
                batch[kind] ~= item;
                segments.add(size);
            }
        }
        if (!flush())
        {
            return;
        }
        view.commandSequenceSent = commandSequence;
        sendPendingState(view);
    }

    private void sendPendingState(ref View view)
    {
        if (view.pending.length == 0)
        {
            return;
        }
        PropertyValue[] values;
        PropertyKey[] keys;
        PropertyValue statePayload(ulong sequence)
        {
            return propMap([
                PropertyMapEntry("domain", propString(view.domain)),
                PropertyMapEntry("sequence", propUint(sequence)),
                PropertyMapEntry("serverTime", propUint(currentServerTime)),
                PropertyMapEntry("values", propArray(values)),
            ]);
        }
        // State goes unreliably, so each message is kept within one datagram where the transport
        // says how large one may be.
        MessageSegments segments = segmentsFor(view, replicationStateMessage, ProtocolDelivery.unreliable,
            statePayload(0));
        void flush()
        {
            ulong sequence = ++view.stateSequence;
            foreach (key; keys)
            {
                view.pending[key].sentSequence = sequence;
            }
            ProtocolMessage state;
            state.type = replicationStateMessage;
            state.payload = statePayload(sequence);
            if (send(view.participant, state) == ProtocolStatus.success)
            {
                ++lastPass.stateMessages;
            }
            values = null;
            keys = null;
            segments.clear();
        }
        foreach (key, ref pending; view.pending)
        {
            const(ReplicatedType)* type = typeCache.lookup(key.component);
            if (type is null || key.property >= type.properties.length)
            {
                continue;
            }
            PropertyValue item = propMap([
                PropertyMapEntry("entity", propUint(key.entity)),
                PropertyMapEntry("component", propString(key.component)),
                PropertyMapEntry("property", propString(type.properties[key.property].identifier)),
                PropertyMapEntry("value", pending.value),
            ]);
            PortableValueSize size = portableValueSize(item);
            if (segments.full(size))
            {
                flush();
            }
            values ~= item;
            keys ~= key;
            segments.add(size);
        }
        if (values.length != 0)
        {
            flush();
        }
    }

    /// Full state of an entity as `view` may see it, recording what was sent.
    private PropertyValue entityState(ref View view, const ref WorldEntity entity)
    {
        KnownEntity known;
        known.owner = entity.owner;
        known.controller = entity.controller;
        known.active = entity.active;
        known.name = entity.name;
        PropertyValue[] components;
        foreach (ref component; entity.components)
        {
            components ~= componentState(view, known, entity, component, true);
        }
        view.known[entity.id.value] = known;
        return propMap([
            PropertyMapEntry("entity", propUint(entity.id.value)),
            PropertyMapEntry("name", propString(entity.name)),
            PropertyMapEntry("definition", propString(entity.definition)),
            PropertyMapEntry("active", propBool(entity.active)),
            PropertyMapEntry("owner", propUint(entity.owner)),
            PropertyMapEntry("controller", propUint(entity.controller)),
            PropertyMapEntry("components", propArray(components)),
        ]);
    }

    /// A component with every property `view` may see, including initial-only properties.
    private PropertyValue componentState(ref View view, ref KnownEntity known, const ref WorldEntity entity,
        const ref WorldComponent component, bool initial)
    {
        const(ReplicatedType)* type = typeCache.lookup(component.type);
        KnownComponent record;
        record.sent = new PropertyValue[component.values.length];
        record.hasSent = new bool[component.values.length];
        PropertyMapEntry[] properties;
        foreach (index, ref property; type.properties)
        {
            if (!visibleTo(property.policy, view.participant.value, entity))
            {
                continue;
            }
            properties ~= PropertyMapEntry(property.identifier, component.values[index]);
            record.sent[index] = component.values[index];
            record.hasSent[index] = true;
        }
        known.components[component.type] = record;
        return propMap([
            PropertyMapEntry("type", propString(component.type)),
            PropertyMapEntry("properties", propMap(properties)),
        ]);
    }

    /// Changes of a known entity since what `view` was sent. Reliable property changes go into
    /// `change`; unreliable ones become pending state. False when nothing reliable changed.
    private bool entityChange(ref View view, ref KnownEntity known, const ref WorldEntity entity,
        out PropertyValue change)
    {
        PropertyMapEntry[] fields;
        if (known.owner != entity.owner || known.controller != entity.controller)
        {
            known.owner = entity.owner;
            known.controller = entity.controller;
            fields ~= PropertyMapEntry("owner", propUint(entity.owner));
            fields ~= PropertyMapEntry("controller", propUint(entity.controller));
        }
        if (known.active != entity.active)
        {
            known.active = entity.active;
            fields ~= PropertyMapEntry("active", propBool(entity.active));
        }
        PropertyValue[] added;
        PropertyValue[] properties;
        foreach (ref component; entity.components)
        {
            KnownComponent* record = component.type in known.components;
            if (record is null)
            {
                added ~= componentState(view, known, entity, component, false);
                continue;
            }
            const(ReplicatedType)* type = typeCache.lookup(component.type);
            PropertyMapEntry[] values;
            foreach (index, ref property; type.properties)
            {
                if (property.policy == PropertyReplication.initialOnly)
                {
                    continue;
                }
                if (!visibleTo(property.policy, view.participant.value, entity))
                {
                    record.hasSent[index] = false;
                    continue;
                }
                if (record.hasSent[index] && sameValue(record.sent[index], component.values[index]))
                {
                    continue;
                }
                record.sent[index] = component.values[index];
                bool firstTime = !record.hasSent[index];
                record.hasSent[index] = true;
                if (property.delivery == ReplicationDelivery.unreliable && !firstTime)
                {
                    view.pending[PropertyKey(entity.id.value, component.type, index)] =
                        PendingValue(component.values[index], 0);
                    continue;
                }
                values ~= PropertyMapEntry(property.identifier, component.values[index]);
            }
            if (values.length != 0)
            {
                properties ~= propMap([
                    PropertyMapEntry("type", propString(component.type)),
                    PropertyMapEntry("properties", propMap(values)),
                ]);
            }
        }
        PropertyValue[] removed;
        string[] removedTypes;
        foreach (type, ref record; known.components)
        {
            if (entity.component(type) is null)
            {
                removedTypes ~= type;
                removed ~= propString(type);
            }
        }
        foreach (type; removedTypes)
        {
            known.components.remove(type);
        }
        if (fields.length == 0 && added.length == 0 && properties.length == 0 && removed.length == 0)
        {
            return false;
        }
        fields ~= PropertyMapEntry("entity", propUint(entity.id.value));
        fields ~= PropertyMapEntry("added", propArray(added));
        fields ~= PropertyMapEntry("removed", propArray(removed));
        fields ~= PropertyMapEntry("properties", propArray(properties));
        change = propMap(fields);
        return true;
    }

    /// Plans the messages of one type for `view` from the replication budget, the frame the
    /// participant's connection carries with `delivery`, and `replication.maxMessageBytes`.
    private MessageSegments segmentsFor(const ref View view, string type, ProtocolDelivery delivery,
        const PropertyValue envelope)
    {
        size_t capacity = host.frameCapacity(view.participant, delivery);
        if (capacity == 0)
        {
            capacity = 4 + host.frameLimit();
        }
        size_t messageBytes;
        PropertyValue configured;
        if (engine.configuration().get(replicationMaxMessageBytesSetting, configured) &&
            configured.kind == PropertyValueKind.unsignedInteger)
        {
            messageBytes = cast(size_t) configured.unsignedValue;
        }
        return MessageSegments(host.serializationBudgets().local(SerializationWorkload.replication), capacity,
            messageBytes, type, envelope);
    }

    private ProtocolStatus send(ParticipantId participant, const ProtocolMessage message)
    {
        ProtocolStatus status = host.send(participant, message);
        if (status != ProtocolStatus.success)
        {
            ++lastPass.sendFailures;
            if (status != ProtocolStatus.notConnected)
            {
                reportFailure("could not send " ~ message.type ~ " to participant", status);
            }
        }
        return status;
    }

    private void handleAck(ParticipantId participant, const ref ProtocolMessage message)
    {
        View* view = ViewKey(participant.value, propMapString(message.payload, "domain")) in views;
        if (view is null)
        {
            return;
        }
        ulong acknowledged = propMapUint(message.payload, "sequence");
        PropertyKey[] done;
        foreach (key, ref pending; view.pending)
        {
            if (pending.sentSequence == acknowledged)
            {
                done ~= key;
            }
        }
        foreach (key; done)
        {
            view.pending.remove(key);
        }
    }

    private void handleResync(ParticipantId participant, const ref ProtocolMessage message)
    {
        if (View* view = ViewKey(participant.value, propMapString(message.payload, "domain")) in views)
        {
            view.needsSnapshot = true;
        }
    }

    private void markStructural(ulong contextIdentifier, ulong domainIdentifier, ulong entityIdentifier)
    {
        if (contextIdentifier == engine.id())
        {
            structural[StructuralKey(domainIdentifier, entityIdentifier)] = true;
        }
    }

    private extern(C) static sulfur_event_flow onComponentLifecycle(const(void)* payload, void* user)
    {
        auto event = cast(const(ComponentLifecycleEvent)*) payload;
        (cast(ReplicationServer) user).markStructural(event.contextIdentifier, event.domainIdentifier,
            event.entityIdentifier);
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onEntityLifecycle(const(void)* payload, void* user)
    {
        auto event = cast(const(EntityLifecycleEvent)*) payload;
        (cast(ReplicationServer) user).markStructural(event.contextIdentifier, event.domainIdentifier,
            event.entityIdentifier);
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onEntityControl(const(void)* payload, void* user)
    {
        auto event = cast(const(EntityControlEvent)*) payload;
        (cast(ReplicationServer) user).markStructural(event.contextIdentifier, event.domainIdentifier,
            event.entityIdentifier);
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onCommandResult(const(void)* payload, void* user)
    {
        auto server = cast(ReplicationServer) user;
        auto event = cast(const(CommandResultEvent)*) payload;
        if (event.contextIdentifier == server.engine.id() &&
            event.clientSequence > server.commandSequences.get(event.participant, 0))
        {
            server.commandSequences[event.participant] = event.clientSequence;
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

extern(C) private sulfur_status replicationPassHook(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    try
    {
        (cast(ReplicationServer) user).replicate(context is null ? 0 : context.elapsed_ns);
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception error)
    {
        reportFailure(error.msg, ProtocolStatus.success);
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}

private void reportFailure(string what, ProtocolStatus status)
{
    try
    {
        if (status == ProtocolStatus.success)
        {
            stderr.writeln("bluelava.replication: ", what);
        }
        else
        {
            stderr.writeln("bluelava.replication: ", what, ": ", status);
        }
    }
    catch (Exception)
    {
    }
}

/// Default delay behind the authority at which replicas show interpolated properties.
enum ulong defaultInterpolationDelayNanoseconds = 100_000_000;

/// Interpolation samples kept per property.
enum size_t interpolationSamples = 16;

private struct ReplicaComponent
{
    PropertyValue[string] authoritative;
}

private struct ReplicaEntity
{
    EntityReference reference;
    ulong owner;
    ulong controller;
    ReplicaComponent[string] components;
}

private struct TrackKey
{
    ulong entity;
    string component;
    string property;
}

private struct InterpolationTrack
{
    ulong[] times;
    PropertyValue[] values;
}

private struct ReplicaDomain
{
    string identifier;
    bool createdDomain;
    bool awaitingSnapshot = true;
    bool receivingSnapshot;
    /// The connection was lost; the first update on the new connection asks for a snapshot.
    bool resyncAfterReconnect;
    ulong sequence;
    ulong stateSequence;
    ReplicaEntity[ulong] entities;
    InterpolationTrack[TrackKey] tracks;
}

private struct PredictedCommand
{
    ulong sequence;
    string domain;
    string command;
    NetworkEntityId target;
    PropertyValue payload;
}

/// Counters kept by a `ReplicationClient`.
struct ReplicationClientStatistics
{
    size_t snapshots;
    size_t updates;
    size_t stateMessages;
    size_t staleStateMessages;
    size_t resyncRequests;
    size_t applyFailures;
    size_t replays;
}

/// Replica side of replication for one engine context and one `ProtocolClient`. It creates the
/// replicated domains and entities in its context, binds them to their network identifiers, and
/// applies snapshots, updates and state. A gap in the update sequence makes it ask for a new
/// snapshot. Properties marked `@Interpolated` are shown `interpolationDelay` behind the
/// authority's time, interpolated with Sulfur Math, except on entities this participant controls.
/// `submit` sends a command and predicts it at once through the context's `CommandProcessor`;
/// when the authority reports which commands it has processed, the controlled entities are reset to
/// the authoritative state and the remaining predictions are replayed. The client keeps the
/// `ProtocolClient`'s serialization budgets set to those its context's configuration resolves to.
/// Call `close()` before destroying the context. Owner-thread only.
final class ReplicationClient : CommandRoute
{
    private EngineContext engine;
    private ProtocolClient client;
    private ulong budgetListener;
    private ReplicatedTypeCache typeCache;
    private ReplicaDomain[string] domains;
    private PredictedCommand[] predictions;
    private ulong nextCommandSequence;
    private ulong clock;
    private long serverOffset;
    private bool haveServerTime;
    private ulong delay = defaultInterpolationDelayNanoseconds;
    private ulong messageServerTime;
    private sulfur_runtime_hook interpolationHook;
    private ReplicationClientStatistics counters;
    private bool closed;

    this(EngineContext context, ProtocolClient protocolClient)
    {
        engine = context;
        client = protocolClient;
        typeCache = new ReplicatedTypeCache(context);
        registerReplicationMessages(client.messages());
        client.setSerializationBudgets(resolveSerializationBudgets(context.configuration()));
        budgetListener = context.configuration().addChangeListener((const string[] changed) {
            client.setSerializationBudgets(resolveSerializationBudgets(engine.configuration()));
        });
        cast(void) client.registerHandler(replicationSnapshotMessage, &handleSnapshot);
        cast(void) client.registerHandler(replicationUpdateMessage, &handleUpdate);
        cast(void) client.registerHandler(replicationStateMessage, &handleState);
        cast(void) client.registerHandler(replicationLeaveMessage, &handleLeave);
        cast(void) client.registerHandler(protocolCommandResultMessage, &handleCommandResult);
        cast(void) engine.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 200, &interpolationTickHook,
            cast(void*) this, &interpolationHook);
    }

    ReplicationClientStatistics statistics() const
    {
        return counters;
    }

    ulong interpolationDelay() const
    {
        return delay;
    }

    void setInterpolationDelay(ulong nanoseconds)
    {
        delay = nanoseconds;
    }

    /// Whether the replica holds a current snapshot of the domain.
    bool synchronized_(string domainIdentifier) const
    {
        const(ReplicaDomain)* domain = domainIdentifier in domains;
        return domain !is null && !domain.awaitingSnapshot;
    }

    /// The local entity standing for a network entity in a replicated domain.
    bool entity(string domainIdentifier, NetworkEntityId identifier, out EntityReference reference) const
    {
        const(ReplicaDomain)* domain = domainIdentifier in domains;
        if (domain is null)
        {
            return false;
        }
        if (const(ReplicaEntity)* found = identifier.value in domain.entities)
        {
            reference = found.reference;
            return true;
        }
        return false;
    }

    size_t entityCount(string domainIdentifier) const
    {
        const(ReplicaDomain)* domain = domainIdentifier in domains;
        return domain is null ? 0 : domain.entities.length;
    }

    size_t pendingPredictions() const
    {
        return predictions.length;
    }

    /// Sends a command to the authority and predicts it locally when the command is registered in
    /// this context. `sequence` is the client sequence the authority reports back.
    ProtocolStatus submit(string domainIdentifier, string command, NetworkEntityId target,
        PropertyValue payload, out ulong sequence)
    {
        sequence = nextCommandSequence + 1;
        PropertyMapEntry[] fields = [
            PropertyMapEntry("domain", propString(domainIdentifier)),
            PropertyMapEntry("command", propString(command)),
            PropertyMapEntry("networkEntity", propUint(target.value)),
            PropertyMapEntry("sequence", propUint(sequence)),
        ];
        if (payload.kind == PropertyValueKind.map)
        {
            fields ~= PropertyMapEntry("payload", payload);
        }
        ProtocolMessage message;
        message.type = protocolCommandMessage;
        message.payload = propMap(fields);
        ProtocolStatus status = client.send(message);
        if (status != ProtocolStatus.success)
        {
            sequence = 0;
            return status;
        }
        nextCommandSequence = sequence;
        auto prediction = PredictedCommand(sequence, domainIdentifier.idup, command.idup, target, payload);
        predictions ~= prediction;
        predict(prediction);
        return ProtocolStatus.success;
    }

    /// `CommandRoute`: sends the command to the authority and predicts it. A target must be a
    /// replicated entity. The authority's verdict arrives later, so success is `queued`.
    CommandStatus submitCommand(string domainIdentifier, string command, EntityReference target,
        const PropertyValue payload, out string diagnostic)
    {
        NetworkEntityId identifier;
        if (target != EntityReference.init && !engine.networkEntities().find(target, identifier))
        {
            diagnostic = "the target is not a replicated entity";
            return CommandStatus.entityNotFound;
        }
        ulong sequence;
        ProtocolStatus status = submit(domainIdentifier, command, identifier, payload, sequence);
        if (status != ProtocolStatus.success)
        {
            diagnostic = "the command could not be sent: " ~ status.to!string;
            return status == ProtocolStatus.notConnected ? CommandStatus.participantNotJoined
                : CommandStatus.invalidArgument;
        }
        return CommandStatus.queued;
    }

    /// `CommandRoute`: replicated entities of the domain this participant controls, or owns
    /// without a controller, according to the authority.
    EntityReference[] controlledEntities(string domainIdentifier)
    {
        EntityReference[] result;
        if (const(ReplicaDomain)* domain = domainIdentifier in domains)
        {
            foreach (ref entity; domain.entities)
            {
                if (predictedLocally(entity))
                {
                    result ~= entity.reference;
                }
            }
        }
        return result;
    }

    /// Advances the replica clock and writes interpolated values. The update-phase hook calls this
    /// with each tick's delta, before commands and domains update; manual applications may call it.
    void advance(ulong deltaNanoseconds)
    {
        clock += deltaNanoseconds;
        if (!haveServerTime)
        {
            return;
        }
        long renderTime = cast(long) clock + serverOffset - cast(long) delay;
        foreach (domainIdentifier, ref domain; domains)
        {
            foreach (key, ref track; domain.tracks)
            {
                ReplicaEntity* entity = key.entity in domain.entities;
                if (entity is null || track.times.length == 0 || predictedLocally(*entity))
                {
                    continue;
                }
                PropertyValue value = sample(track, renderTime);
                writeProperty(entity.reference, key.component, key.property, value);
            }
        }
    }

    /// The connection to the authority was lost. Predictions it never received are rolled back,
    /// and every domain waits for the snapshot a new connection brings. Replicated entities stay
    /// until then, so presentation keeps showing the last known state.
    void connectionLost()
    {
        ulong[][string] touched;
        foreach (ref prediction; predictions)
        {
            touched[prediction.domain] ~= prediction.target.value;
        }
        predictions = null;
        foreach (identifier, targets; touched)
        {
            if (ReplicaDomain* domain = identifier in domains)
            {
                rollbackAndReplay(*domain, targets);
            }
        }
        foreach (ref domain; domains)
        {
            domain.awaitingSnapshot = true;
            domain.receivingSnapshot = false;
            domain.resyncAfterReconnect = true;
        }
    }

    /// Stops replicating and destroys the replicated entities and the domains this client created.
    void close()
    {
        if (closed)
        {
            return;
        }
        closed = true;
        if (!engine.isDestroyed())
        {
            engine.configuration().removeChangeListener(budgetListener);
            if (interpolationHook != 0)
            {
                cast(void) engine.removeRuntimeHook(interpolationHook);
            }
            foreach (identifier; domains.keys)
            {
                discardDomain(identifier);
            }
        }
        domains = null;
    }

    private void handleSnapshot(const ref ProtocolMessage message)
    {
        string identifier = propMapString(message.payload, "domain");
        noteServerTime(message.payload);
        ulong sequence = propMapUint(message.payload, "sequence");
        if (propMapUint(message.payload, "part") != 0)
        {
            ReplicaDomain* receiving = identifier in domains;
            if (receiving is null || !receiving.receivingSnapshot || sequence != receiving.sequence + 1)
            {
                if (receiving !is null && !receiving.receivingSnapshot)
                {
                    return;
                }
                if (receiving !is null)
                {
                    receiving.receivingSnapshot = false;
                    requestResync(*receiving, "snapshot part out of order");
                }
                return;
            }
            receiving.sequence = sequence;
            applySnapshotPart(*receiving, message.payload);
            return;
        }
        if (identifier in domains)
        {
            clearEntities(domains[identifier]);
        }
        else
        {
            ReplicaDomain created;
            created.identifier = identifier;
            Domain existing;
            if (!engine.domains().lookup(identifier, existing))
            {
                DomainConfig config;
                config.identifier = identifier;
                config.name = propMapString(message.payload, "name", identifier);
                config.description = propMapString(message.payload, "description", identifier);
                if (config.description.length == 0)
                {
                    config.description = identifier;
                }
                Domain domain;
                if (engine.domains().create(config, domain) != DomainStatus.success)
                {
                    ++counters.applyFailures;
                    reportFailure("could not create replica domain " ~ identifier, ProtocolStatus.success);
                    return;
                }
                cast(void) domain.setAuthority(DomainAuthority.replica);
                created.createdDomain = true;
            }
            domains[identifier.idup] = created;
        }
        ReplicaDomain* domain = identifier in domains;
        domain.sequence = sequence;
        domain.stateSequence = 0;
        domain.awaitingSnapshot = true;
        domain.receivingSnapshot = true;
        domain.resyncAfterReconnect = false;
        applySnapshotPart(*domain, message.payload);
    }

    private void applySnapshotPart(ref ReplicaDomain domain, const PropertyValue payload)
    {
        PropertyValue entities;
        if (propMapGet(payload, "entities", entities))
        {
            foreach (ref state; entities.arrayValue)
            {
                createEntity(domain, state);
            }
        }
        PropertyValue last;
        if (propMapGet(payload, "final", last) && last.booleanValue)
        {
            domain.receivingSnapshot = false;
            domain.awaitingSnapshot = false;
            ++counters.snapshots;
            reconcile(domain, propMapUint(payload, "commandSequence"));
        }
    }

    private void handleUpdate(const ref ProtocolMessage message)
    {
        ReplicaDomain* domain = propMapString(message.payload, "domain") in domains;
        if (domain is null)
        {
            return;
        }
        if (domain.awaitingSnapshot)
        {
            // An authority that kept the participant's view across the reconnection continues
            // its update sequence; the state missed meanwhile needs a snapshot.
            if (domain.resyncAfterReconnect && !domain.receivingSnapshot)
            {
                domain.resyncAfterReconnect = false;
                requestResync(*domain, "reconnected");
            }
            return;
        }
        ulong sequence = propMapUint(message.payload, "sequence");
        if (sequence != domain.sequence + 1)
        {
            requestResync(*domain, "update sequence gap");
            return;
        }
        domain.sequence = sequence;
        ulong serverTime = noteServerTime(message.payload);
        PropertyValue items;
        if (propMapGet(message.payload, "destroyed", items))
        {
            foreach (ref item; items.arrayValue)
            {
                destroyEntity(*domain, item.unsignedValue);
            }
        }
        if (propMapGet(message.payload, "created", items))
        {
            foreach (ref item; items.arrayValue)
            {
                createEntity(*domain, item);
            }
        }
        if (propMapGet(message.payload, "changed", items))
        {
            foreach (ref item; items.arrayValue)
            {
                applyChange(*domain, item, serverTime);
            }
        }
        ++counters.updates;
        reconcile(*domain, propMapUint(message.payload, "commandSequence"));
    }

    private void handleState(const ref ProtocolMessage message)
    {
        string identifier = propMapString(message.payload, "domain");
        ReplicaDomain* domain = identifier in domains;
        if (domain is null || domain.awaitingSnapshot)
        {
            return;
        }
        ulong sequence = propMapUint(message.payload, "sequence");
        if (sequence <= domain.stateSequence)
        {
            ++counters.staleStateMessages;
            return;
        }
        domain.stateSequence = sequence;
        ulong serverTime = noteServerTime(message.payload);
        PropertyValue values;
        if (propMapGet(message.payload, "values", values))
        {
            foreach (ref item; values.arrayValue)
            {
                ReplicaEntity* entity = propMapUint(item, "entity") in domain.entities;
                PropertyValue value;
                if (entity is null || !propMapGet(item, "value", value))
                {
                    continue;
                }
                receiveProperty(*domain, propMapUint(item, "entity"), *entity, propMapString(item, "component"),
                    propMapString(item, "property"), value, serverTime);
            }
        }
        ++counters.stateMessages;
        ProtocolMessage ack;
        ack.type = replicationAckMessage;
        ack.payload = propMap([
            PropertyMapEntry("domain", propString(identifier)),
            PropertyMapEntry("sequence", propUint(sequence)),
        ]);
        cast(void) client.send(ack);
    }

    private void handleLeave(const ref ProtocolMessage message)
    {
        discardDomain(propMapString(message.payload, "domain"));
    }

    private void handleCommandResult(const ref ProtocolMessage message)
    {
        auto status = cast(CommandStatus) propMapUint(message.payload, "status");
        if (status == CommandStatus.applied || status == CommandStatus.queued)
        {
            return;
        }
        ulong sequence = propMapUint(message.payload, "sequence");
        foreach (index, ref prediction; predictions)
        {
            if (prediction.sequence == sequence)
            {
                string domainIdentifier = prediction.domain;
                NetworkEntityId target = prediction.target;
                predictions = predictions[0 .. index] ~ predictions[index + 1 .. $];
                if (ReplicaDomain* domain = domainIdentifier in domains)
                {
                    rollbackAndReplay(*domain, [target.value]);
                }
                return;
            }
        }
    }

    private void requestResync(ref ReplicaDomain domain, string reason)
    {
        domain.awaitingSnapshot = true;
        ++counters.resyncRequests;
        ProtocolMessage resync;
        resync.type = replicationResyncMessage;
        resync.payload = propMap([
            PropertyMapEntry("domain", propString(domain.identifier)),
            PropertyMapEntry("reason", propString(reason)),
        ]);
        cast(void) client.send(resync);
    }

    private ulong noteServerTime(const PropertyValue payload)
    {
        ulong serverTime = propMapUint(payload, "serverTime");
        messageServerTime = serverTime;
        long offset = cast(long) serverTime - cast(long) clock;
        if (!haveServerTime || offset > serverOffset)
        {
            serverOffset = offset;
        }
        haveServerTime = true;
        return serverTime;
    }

    private void createEntity(ref ReplicaDomain domain, const PropertyValue state)
    {
        ulong identifier = propMapUint(state, "entity");
        if (identifier in domain.entities)
        {
            destroyEntity(domain, identifier);
        }
        Domain local;
        if (!engine.domains().lookup(domain.identifier, local))
        {
            ++counters.applyFailures;
            return;
        }
        EntityConfig config;
        config.name = propMapString(state, "name");
        config.definitionIdentifier = propMapString(state, "definition");
        Entity entity;
        if (local.entities().create(config, entity) != EntityStatus.success ||
            engine.networkEntities().bind(NetworkEntityId(identifier), entity.reference()) !=
                NetworkIdentityStatus.success)
        {
            ++counters.applyFailures;
            reportFailure("could not create replica entity", ProtocolStatus.success);
            return;
        }
        PropertyValue field;
        if (propMapGet(state, "active", field) && !field.booleanValue)
        {
            cast(void) local.entities().deactivate(entity.id());
        }
        ReplicaEntity replica;
        replica.reference = entity.reference();
        replica.owner = propMapUint(state, "owner");
        replica.controller = propMapUint(state, "controller");
        domain.entities[identifier] = replica;
        ReplicaEntity* stored = identifier in domain.entities;
        if (propMapGet(state, "components", field))
        {
            foreach (ref component; field.arrayValue)
            {
                addComponent(domain, identifier, *stored, component);
            }
        }
    }

    private void addComponent(ref ReplicaDomain domain, ulong identifier, ref ReplicaEntity entity,
        const PropertyValue component)
    {
        string type = propMapString(component, "type");
        Domain local;
        if (!engine.domains().lookup(domain.identifier, local) ||
            local.components().attachRaw(entity.reference, type) != ComponentStatus.success)
        {
            ++counters.applyFailures;
            reportFailure("could not attach replicated component " ~ type, ProtocolStatus.success);
            return;
        }
        entity.components[type] = ReplicaComponent.init;
        PropertyValue properties;
        if (propMapGet(component, "properties", properties))
        {
            foreach (ref entry; properties.mapValue)
            {
                entity.components[type].authoritative[entry.key] = entry.value;
                writeProperty(entity.reference, type, entry.key, entry.value);
                const(ReplicatedType)* replicated = typeCache.lookup(type);
                ptrdiff_t index = replicated is null ? -1 : replicated.indexOf(entry.key);
                if (index >= 0 && replicated.properties[index].interpolated)
                {
                    TrackKey key = TrackKey(identifier, type, entry.key);
                    domain.tracks[key] = InterpolationTrack([messageServerTime], [entry.value]);
                }
            }
        }
    }

    private void applyChange(ref ReplicaDomain domain, const PropertyValue change, ulong serverTime)
    {
        ulong identifier = propMapUint(change, "entity");
        ReplicaEntity* entity = identifier in domain.entities;
        if (entity is null)
        {
            requestResync(domain, "change for an unknown entity");
            return;
        }
        PropertyValue field;
        if (propMapGet(change, "owner", field))
        {
            entity.owner = field.unsignedValue;
            entity.controller = propMapUint(change, "controller");
        }
        Domain local;
        if (propMapGet(change, "active", field) && engine.domains().lookup(domain.identifier, local))
        {
            cast(void) (field.booleanValue ? local.entities().activate(entity.reference.entityIdentifier)
                : local.entities().deactivate(entity.reference.entityIdentifier));
        }
        if (propMapGet(change, "removed", field) && field.arrayValue.length != 0 &&
            engine.domains().lookup(domain.identifier, local))
        {
            foreach (ref type; field.arrayValue)
            {
                cast(void) local.components().remove(entity.reference, type.stringValue);
                entity.components.remove(type.stringValue);
                TrackKey[] stale;
                foreach (key, ref track; domain.tracks)
                {
                    if (key.entity == identifier && key.component == type.stringValue)
                    {
                        stale ~= key;
                    }
                }
                foreach (key; stale)
                {
                    domain.tracks.remove(key);
                }
            }
        }
        if (propMapGet(change, "added", field))
        {
            foreach (ref component; field.arrayValue)
            {
                addComponent(domain, identifier, *entity, component);
            }
        }
        if (propMapGet(change, "properties", field))
        {
            foreach (ref component; field.arrayValue)
            {
                string type = propMapString(component, "type");
                PropertyValue values;
                if (!propMapGet(component, "properties", values))
                {
                    continue;
                }
                foreach (ref entry; values.mapValue)
                {
                    receiveProperty(domain, identifier, *entity, type, entry.key, entry.value, serverTime);
                }
            }
        }
    }

    /// Records an authoritative value; interpolated properties of entities this participant does
    /// not control are written by `advance`, everything else at once.
    private void receiveProperty(ref ReplicaDomain domain, ulong identifier, ref ReplicaEntity entity,
        string type, string property, PropertyValue value, ulong serverTime)
    {
        ReplicaComponent* component = type in entity.components;
        if (component is null)
        {
            return;
        }
        component.authoritative[property] = value;
        InterpolationTrack* track = TrackKey(identifier, type, property) in domain.tracks;
        if (track !is null && !predictedLocally(entity))
        {
            if (track.times.length != 0 && serverTime < track.times[$ - 1])
            {
                return;
            }
            track.times ~= serverTime;
            track.values ~= value;
            if (track.times.length > interpolationSamples)
            {
                track.times = track.times[$ - interpolationSamples .. $].dup;
                track.values = track.values[$ - interpolationSamples .. $].dup;
            }
            return;
        }
        writeProperty(entity.reference, type, property, value);
    }

    private void destroyEntity(ref ReplicaDomain domain, ulong identifier)
    {
        ReplicaEntity* entity = identifier in domain.entities;
        if (entity is null)
        {
            return;
        }
        EntityReference reference = entity.reference;
        domain.entities.remove(identifier);
        engine.networkEntities().unbind(NetworkEntityId(identifier));
        TrackKey[] stale;
        foreach (key, ref track; domain.tracks)
        {
            if (key.entity == identifier)
            {
                stale ~= key;
            }
        }
        foreach (key; stale)
        {
            domain.tracks.remove(key);
        }
        Domain local;
        if (engine.domains().lookup(domain.identifier, local))
        {
            cast(void) local.entities().destroy(reference.entityIdentifier);
        }
    }

    private void clearEntities(ref ReplicaDomain domain)
    {
        foreach (identifier; domain.entities.keys)
        {
            destroyEntity(domain, identifier);
        }
        domain.tracks = null;
    }

    private void discardDomain(string identifier)
    {
        ReplicaDomain* domain = identifier in domains;
        if (domain is null)
        {
            return;
        }
        clearEntities(*domain);
        bool created = domain.createdDomain;
        domains.remove(identifier);
        if (created)
        {
            cast(void) engine.domains().destroy(identifier);
        }
        PredictedCommand[] kept;
        foreach (ref prediction; predictions)
        {
            if (prediction.domain != identifier)
            {
                kept ~= prediction;
            }
        }
        predictions = kept;
    }

    /// Drops predictions the authority has processed, then resets the entities predictions touched
    /// to the authoritative state and replays the remaining predictions.
    private void reconcile(ref ReplicaDomain domain, ulong processedSequence)
    {
        ulong[] touched;
        PredictedCommand[] remaining;
        foreach (ref prediction; predictions)
        {
            if (prediction.domain != domain.identifier)
            {
                remaining ~= prediction;
                continue;
            }
            touched ~= prediction.target.value;
            if (prediction.sequence > processedSequence)
            {
                remaining ~= prediction;
            }
        }
        predictions = remaining;
        if (touched.length != 0)
        {
            rollbackAndReplay(domain, touched);
        }
    }

    private void rollbackAndReplay(ref ReplicaDomain domain, const(ulong)[] touched)
    {
        foreach (identifier; touched)
        {
            ReplicaEntity* entity = identifier in domain.entities;
            if (entity is null)
            {
                continue;
            }
            foreach (type, ref component; entity.components)
            {
                foreach (property, ref value; component.authoritative)
                {
                    writeProperty(entity.reference, type, property, value);
                }
            }
        }
        foreach (ref prediction; predictions)
        {
            if (prediction.domain == domain.identifier)
            {
                predict(prediction);
                ++counters.replays;
            }
        }
    }

    private void predict(const ref PredictedCommand prediction)
    {
        EntityReference target;
        if (prediction.target.valid())
        {
            cast(void) entity(prediction.domain, prediction.target, target);
        }
        cast(void) engine.commands().predict(prediction.domain, prediction.command, target,
            prediction.payload, prediction.sequence);
    }

    private bool predictedLocally(const ref ReplicaEntity entity) const
    {
        ulong self = client.participant().value;
        return self != 0 && (entity.controller == self || (entity.controller == 0 && entity.owner == self));
    }

    private PropertyValue sample(const ref InterpolationTrack track, long renderTime)
    {
        if (renderTime <= cast(long) track.times[0])
        {
            return track.values[0];
        }
        foreach (index; 1 .. track.times.length)
        {
            if (renderTime < cast(long) track.times[index])
            {
                ulong start = track.times[index - 1];
                ulong span = track.times[index] - start;
                double fraction = span == 0 ? 1.0 : cast(double) (renderTime - cast(long) start) / span;
                return interpolate(track.values[index - 1], track.values[index], fraction);
            }
        }
        return track.values[$ - 1];
    }

    private void writeProperty(EntityReference reference, string type, string property, PropertyValue value)
    {
        Domain local;
        if (!engine.domains().lookup(reference.domainName, local))
        {
            return;
        }
        void* instance = local.components().getRaw(reference, type);
        const(ReplicatedType)* replicated = typeCache.lookup(type);
        if (instance is null || replicated is null)
        {
            ++counters.applyFailures;
            return;
        }
        ptrdiff_t index = replicated.indexOf(property);
        if (index < 0)
        {
            ++counters.applyFailures;
            return;
        }
        const(PropertyDescriptor)* descriptor =
            &replicated.descriptor.properties[replicated.properties[index].descriptorIndex];
        if (replicated.properties[index].entityReference)
        {
            EntityReference target;
            ulong local_ = 0;
            if (value.unsignedValue != 0 && engine.networkEntities().resolve(NetworkEntityId(value.unsignedValue), target))
            {
                local_ = target.entityIdentifier;
            }
            value = descriptor.valueKind == PropertyValueKind.signedInteger ? propInt(cast(long) local_) : propUint(local_);
        }
        bool written = descriptor.write !is null ? descriptor.write(instance, value) :
            engine.types().setProperty(type, instance, property, value) == TypeRegistrationStatus.success;
        if (!written)
        {
            ++counters.applyFailures;
        }
    }
}

/// Linear interpolation of floating-point values and arrays of them through Sulfur Math. Other
/// values, and arrays of different lengths, step to `to` at the end of the interval.
private PropertyValue interpolate(const PropertyValue from, const PropertyValue to, double fraction)
{
    if (from.kind == PropertyValueKind.floatingPoint && to.kind == PropertyValueKind.floatingPoint)
    {
        return propFloat(sulfur_math_lerp_f64(from.floatingValue, to.floatingValue, fraction));
    }
    if (from.kind == PropertyValueKind.array && to.kind == PropertyValueKind.array &&
        from.arrayValue.length == to.arrayValue.length)
    {
        PropertyValue[] items;
        items.reserve(from.arrayValue.length);
        foreach (index; 0 .. from.arrayValue.length)
        {
            items ~= interpolate(from.arrayValue[index], to.arrayValue[index], fraction);
        }
        return propArray(items);
    }
    return fraction >= 1.0 ? cast(PropertyValue) to : cast(PropertyValue) from;
}

extern(C) private sulfur_status interpolationTickHook(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    try
    {
        (cast(ReplicationClient) user).advance(context is null ? 0 : context.delta_ns);
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception error)
    {
        reportFailure(error.msg, ProtocolStatus.success);
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}
