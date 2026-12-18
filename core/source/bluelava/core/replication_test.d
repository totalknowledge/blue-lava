// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.replication_test;

import bluelava.core.authentication;
import bluelava.core.command;
import bluelava.core.component_pool : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain : Domain, DomainConfig;
import bluelava.core.domain_types;
import bluelava.core.entity_control;
import bluelava.core.entity_model;
import bluelava.core.interest;
import bluelava.core.membership;
import bluelava.core.network_identity;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.replication;
import bluelava.core.types;
import bluelava.sulfur.native;

package @Component("test.body") @Replicated
struct Body
{
    @Editable @Interpolated double x = 0;
    @Editable double y = 0;
    @Editable @Replicated(PropertyReplication.everyone, ReplicationDelivery.unreliable) double speed = 0;
    @Editable @Replicated(PropertyReplication.ownerOnly) int stamina = 10;
    @Editable @Transient @Replicated(PropertyReplication.initialOnly) int seed = 0;
    @Editable @NotReplicated int secret = 7;
}

package @Component("test.brain")
struct Brain
{
    @Editable int plan = 0;
}

package @Component("test.tag") @Replicated
struct Tag
{
    @Editable string label = "tag";
}

package @CommandPayload("test.push")
struct PushPayload
{
    @Editable double dx = 0;
}

private final class GrantingAuthenticator : ParticipantAuthenticator
{
    override string authenticatorIdentifier() const
    {
        return "bluelava.test.granting";
    }

    override const(string)[] credentialSchemes() const
    {
        return ["test"];
    }

    override AuthenticationResult authenticate(const ParticipantInfo participant,
        const ParticipantCredential credential)
    {
        AuthenticationResult result;
        result.outcome = AuthenticationOutcome.accepted;
        result.principal = credential.principal;
        result.permissions = ["bluelava.domain.join.*"];
        return result;
    }
}

private immutable(ubyte)[] bodyOf(const(ubyte)[] frame)
{
    ProtocolFrameReader reader;
    reader.append(frame);
    immutable(ubyte)[] frameBody;
    assert(reader.next(frameBody) == ProtocolStatus.success && frameBody.length != 0);
    return frameBody;
}

/// In-process stand-in for a network: frames queue in both directions until `pump`. With
/// `datagramCapacity` set it reports that unreliable frames travel as datagrams of that size.
package final class Loopback : ProtocolTransport, ProtocolTransportLimits
{
    static struct Link
    {
        ProtocolClient client;
        immutable(ubyte)[][] toClient;
        immutable(ubyte)[][] toServer;
        bool closed;
    }

    ProtocolHost host;
    Link[ulong] links;
    bool dropUnreliable;
    /// Reliable frames to lose per connection, standing in for a broken replica or server bug.
    size_t[ulong] dropReliable;
    size_t reliableBytes;
    size_t unreliableBytes;
    size_t datagramCapacity;
    size_t reliableFrames;
    size_t unreliableFrames;
    size_t largestReliable;
    size_t largestUnreliable;

    override size_t frameCapacity(ulong connectionHandle, ProtocolDelivery delivery)
    {
        return delivery == ProtocolDelivery.unreliable ? datagramCapacity : 0;
    }

    override string transportIdentifier() const
    {
        return "bluelava.test.loopback";
    }

    override ProtocolStatus send(ulong connectionHandle, const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        Link* link = connectionHandle in links;
        if (link is null || link.closed)
        {
            return ProtocolStatus.notConnected;
        }
        if (delivery == ProtocolDelivery.unreliable)
        {
            unreliableBytes += frame.length;
            ++unreliableFrames;
            largestUnreliable = frame.length > largestUnreliable ? frame.length : largestUnreliable;
            if (dropUnreliable)
            {
                return ProtocolStatus.success;
            }
        }
        else
        {
            reliableBytes += frame.length;
            ++reliableFrames;
            largestReliable = frame.length > largestReliable ? frame.length : largestReliable;
            if (dropReliable.get(connectionHandle, 0) != 0)
            {
                --dropReliable[connectionHandle];
                return ProtocolStatus.success;
            }
        }
        link.toClient ~= bodyOf(frame);
        return ProtocolStatus.success;
    }

    override void close(ulong connectionHandle, ParticipantDisconnectReason reason, string diagnostic)
    {
        if (Link* link = connectionHandle in links)
        {
            link.closed = true;
        }
    }

    /// Delivers queued frames both ways until nothing is left.
    void pump()
    {
        bool progress = true;
        while (progress)
        {
            progress = false;
            foreach (handle; links.keys)
            {
                Link* link = handle in links;
                while (link.toServer.length != 0)
                {
                    auto frame = link.toServer[0];
                    link.toServer = link.toServer[1 .. $];
                    host.receive(this, handle, frame);
                    progress = true;
                    link = handle in links;
                }
                while (link.toClient.length != 0)
                {
                    auto frame = link.toClient[0];
                    link.toClient = link.toClient[1 .. $];
                    link.client.receive(frame);
                    progress = true;
                    link = handle in links;
                }
            }
        }
    }

    /// Drops the connection as a network failure would.
    void sever(ulong handle)
    {
        Link* link = handle in links;
        link.closed = true;
        link.toClient = null;
        link.toServer = null;
        link.client.transportClosed(true);
        host.connectionClosed(this, handle, true);
    }
}

private final class ClientEnd : ProtocolClientTransport
{
    Loopback network;
    ulong handle;

    this(Loopback loopback, ulong connectionHandle)
    {
        network = loopback;
        handle = connectionHandle;
    }

    override ProtocolStatus send(const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        Loopback.Link* link = handle in network.links;
        if (link is null || link.closed)
        {
            return ProtocolStatus.notConnected;
        }
        link.toServer ~= bodyOf(frame);
        return ProtocolStatus.success;
    }

    override void close()
    {
        if (Loopback.Link* link = handle in network.links)
        {
            link.closed = true;
        }
    }
}

package EngineContext manualContext()
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    assert(ctx !is null);
    assert(ctx.types().register!Body("test.mod") == TypeRegistrationStatus.success);
    assert(ctx.types().register!Brain("test.mod") == TypeRegistrationStatus.success);
    assert(ctx.types().register!Tag("test.mod") == TypeRegistrationStatus.success);
    assert(ctx.types().register!PushPayload("test.mod") == TypeRegistrationStatus.success);
    return ctx;
}

/// The authority: a context with an `arena` domain, a protocol host and a replication server.
package final class Authority
{
    EngineContext ctx;
    ProtocolHost host;
    ReplicationServer server;
    Loopback network;
    Domain arena;
    ulong time;

    this()
    {
        ctx = manualContext();
        assert(ctx.participants().registerAuthenticator(new GrantingAuthenticator()) == ParticipantStatus.success);
        DomainConfig config;
        config.identifier = "arena";
        config.name = "Arena";
        config.description = "replication test domain";
        assert(ctx.domains().create(config, arena) == DomainStatus.success);
        assert(arena.start() == DomainStatus.success);
        host = new ProtocolHost(ctx, ProtocolIdentity.init);
        server = new ReplicationServer(ctx, host);
        network = new Loopback();
        network.host = host;
        assert(host.attachTransport(network) == ProtocolStatus.success);
    }

    EntityReference spawn(ulong identifier, Body body_, bool withTag = false)
    {
        Entity entity;
        assert(arena.entities().create(EntityConfig(identifier, "unit"), entity) == EntityStatus.success);
        assert(arena.components().attach!Body(entity.reference(), body_) == ComponentStatus.success);
        assert(arena.components().attach!Brain(entity.reference(), Brain(4)) == ComponentStatus.success);
        if (withTag)
        {
            assert(arena.components().attach!Tag(entity.reference(), Tag("hero")) == ComponentStatus.success);
        }
        return entity.reference();
    }

    /// One replication pass 50 ms after the previous one, delivered to every replica.
    void step()
    {
        time += 50_000_000;
        server.replicate(time);
        network.pump();
    }

    void close()
    {
        server.close();
        host.close();
        ctx.destroy();
    }
}

/// A replica: its own context, protocol client and replication client.
package final class Replica
{
    EngineContext ctx;
    ProtocolClient client;
    ReplicationClient replication;
    ParticipantId id;
    ulong handle;

    this(Authority authority, ulong connectionHandle, string principal, bool admit = true)
    {
        ctx = manualContext();
        client = new ProtocolClient(ProtocolIdentity.init);
        replication = new ReplicationClient(ctx, client);
        handle = connectionHandle;
        connect(authority, principal);
        if (admit)
        {
            assert(authority.ctx.membership().admit(id, "arena") == MembershipStatus.success);
        }
    }

    void connect(Authority authority, string principal)
    {
        Loopback.Link link;
        link.client = client;
        authority.network.links[handle] = link;
        ParticipantId opened;
        assert(authority.host.connectionOpened(authority.network, handle, opened) == ParticipantStatus.success);
        assert(client.connect(new ClientEnd(authority.network, handle),
            ParticipantCredential("test", principal, null), principal) == ProtocolStatus.success);
        authority.network.pump();
        assert(client.state() == ProtocolClientState.joined);
        id = client.participant();
    }

    T* component(T)(NetworkEntityId identifier)
    {
        EntityReference reference;
        if (!replication.entity("arena", identifier, reference))
        {
            return null;
        }
        Domain arena;
        assert(ctx.domains().lookup("arena", arena));
        return arena.components().get!T(reference);
    }

    void close()
    {
        replication.close();
        ctx.destroy();
    }
}

package NetworkEntityId networkId(Authority authority, EntityReference entity)
{
    NetworkEntityId identifier;
    assert(authority.ctx.networkEntities().find(entity, identifier));
    return identifier;
}

// S27: a new member receives a snapshot of the domain filtered by replication policy: only
// replicated components and properties, owner-only values only for the owner, initial-only values,
// and nothing from entities without replicated components.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference hero = authority.spawn(1, Body(1, 2, 3, 5, 9, 3), true);
    EntityReference prop = authority.spawn(2, Body(4, 5, 0, 6, 0, 0));
    Entity scenery;
    assert(authority.arena.entities().create(EntityConfig(3, "scenery"), scenery) == EntityStatus.success);
    assert(authority.arena.components().attach!Brain(scenery.reference(), Brain(1)) == ComponentStatus.success);

    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    auto bob = new Replica(authority, 2, "bob");
    scope (exit) bob.close();
    assert(authority.ctx.entityControl().assignOwner(hero, alice.id) == EntityControlStatus.success);

    authority.step();
    assert(authority.server.statistics().snapshots == 2);
    assert(alice.replication.synchronized_("arena") && bob.replication.synchronized_("arena"));
    assert(alice.replication.entityCount("arena") == 2 && bob.replication.entityCount("arena") == 2);

    NetworkEntityId heroId = networkId(authority, hero);
    Body* aliceHero = alice.component!Body(heroId);
    assert(aliceHero !is null);
    assert(aliceHero.x == 1 && aliceHero.y == 2 && aliceHero.speed == 3);
    assert(aliceHero.stamina == 5 && aliceHero.seed == 9 && aliceHero.secret == 7);
    Body* bobHero = bob.component!Body(heroId);
    assert(bobHero.stamina == 10 && bobHero.seed == 9);
    assert(alice.component!Brain(heroId) is null);
    assert(alice.component!Tag(heroId).label == "hero");
    assert(bob.component!Body(networkId(authority, prop)).x == 4);

    NetworkEntityId none;
    assert(!authority.ctx.networkEntities().find(scenery.reference(), none));
    Domain replicaArena;
    assert(alice.ctx.domains().lookup("arena", replicaArena));
    assert(replicaArena.config().name == "Arena");
    assert(replicaArena.entities().enumerate().length == 2);
}

// S28: entity creation and destruction, component addition and removal, activation and ownership
// changes reach replicas in order, keeping the definition identifier.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference hero = authority.spawn(1, Body(1, 0, 0, 5, 0, 0));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    auto bob = new Replica(authority, 2, "bob");
    scope (exit) bob.close();
    authority.step();
    NetworkEntityId heroId = networkId(authority, hero);

    Entity minion;
    EntityConfig minionConfig = EntityConfig(2, "minion");
    minionConfig.definitionIdentifier = "test.prefab.minion";
    assert(authority.arena.entities().create(minionConfig, minion) == EntityStatus.success);
    assert(authority.arena.components().attach!Body(minion.reference(), Body(7)) == ComponentStatus.success);
    assert(authority.arena.components().attach!Tag(hero, Tag("leader")) == ComponentStatus.success);
    Entity flicker;
    assert(authority.arena.entities().create(EntityConfig(3, "flicker"), flicker) == EntityStatus.success);
    assert(authority.arena.components().attach!Tag(flicker.reference(), Tag("gone")) == ComponentStatus.success);
    assert(authority.arena.entities().destroy(3) == EntityStatus.success);
    authority.step();

    NetworkEntityId minionId = networkId(authority, minion.reference());
    EntityReference replicaMinion;
    assert(alice.replication.entity("arena", minionId, replicaMinion));
    Domain aliceArena;
    assert(alice.ctx.domains().lookup("arena", aliceArena));
    Entity replicaEntity;
    assert(aliceArena.entities().resolve(replicaMinion, replicaEntity) == EntityStatus.success);
    assert(replicaEntity.definitionId() == "test.prefab.minion" && replicaEntity.name() == "minion");
    assert(alice.component!Body(minionId).x == 7);
    assert(alice.component!Tag(heroId).label == "leader");
    assert(alice.replication.entityCount("arena") == 2);

    // Removal, deactivation and ownership.
    assert(authority.arena.components().remove!Tag(hero) == ComponentStatus.success);
    assert(authority.arena.entities().deactivate(2) == EntityStatus.success);
    assert(authority.ctx.entityControl().assignOwner(hero, bob.id) == EntityControlStatus.success);
    authority.step();
    assert(alice.component!Tag(heroId) is null);
    assert(aliceArena.entities().resolve(replicaMinion, replicaEntity) == EntityStatus.success &&
        replicaEntity.state() == EntityLifecycleState.inactive);
    assert(bob.component!Body(heroId).stamina == 5);
    assert(alice.component!Body(heroId).stamina == 10);

    assert(authority.arena.entities().destroy(2) == EntityStatus.success);
    authority.step();
    assert(!alice.replication.entity("arena", minionId, replicaMinion));
    assert(alice.replication.entityCount("arena") == 1);
    assert(aliceArena.entities().enumerate().length == 1);
    assert(alice.replication.statistics().resyncRequests == 0);
    assert(alice.replication.statistics().applyFailures == 0);
}

// S29: only changed properties are sent; initial-only and unreplicated properties never are;
// unreliable properties travel in state messages that are resent until acknowledged.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference hero = authority.spawn(1, Body(1, 2, 0, 5, 9, 0));
    EntityReference idle = authority.spawn(2, Body(3, 4));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    authority.step();
    NetworkEntityId heroId = networkId(authority, hero);

    // Nothing changed: no update and no state.
    authority.step();
    assert(authority.server.statistics().updates == 0 && authority.server.statistics().stateMessages == 0);
    assert(authority.server.statistics().dirtyEntities == 0);

    Body* source = authority.arena.components().get!Body(hero);
    source.y = 20;
    source.seed = 99;
    source.secret = 1;
    size_t before = authority.network.reliableBytes;
    authority.step();
    assert(authority.server.statistics().updates == 1 && authority.server.statistics().dirtyEntities == 1);
    assert(alice.component!Body(heroId).y == 20);
    assert(alice.component!Body(heroId).seed == 9 && alice.component!Body(heroId).secret == 7);
    size_t deltaBytes = authority.network.reliableBytes - before;
    assert(deltaBytes < 400);

    // Unreliable values are resent while their state messages are lost, then acknowledged.
    authority.network.dropUnreliable = true;
    source.speed = 6;
    authority.step();
    assert(authority.server.statistics().stateMessages == 1 && authority.server.statistics().updates == 0);
    authority.step();
    assert(authority.server.statistics().stateMessages == 1);
    assert(alice.component!Body(heroId).speed == 0);
    authority.network.dropUnreliable = false;
    authority.step();
    assert(alice.component!Body(heroId).speed == 6);
    authority.step();
    assert(authority.server.statistics().stateMessages == 0);
    assert(alice.replication.statistics().stateMessages == 1);
    assert(alice.component!Body(networkId(authority, idle)).y == 4);
}

// Snapshots and updates larger than one encoded value are split into ordered parts.
unittest
{
    import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope, ManifestStatus;
    import bluelava.core.module_descriptors : ModuleExecutionEnvironment;

    auto authority = new Authority();
    scope (exit) authority.close();
    // Sulfur's former 4,096-node limit, so 600 bodies need more than one encoded value.
    ConfigurationLayer layer;
    layer.scopeLevel = ConfigurationScope.gameDeveloper;
    layer.sourceIdentifier = "replication-split-test";
    layer.entries = [ConfigurationEntry("serialization.replication.maxNodes", propUint(4_096))];
    assert(authority.ctx.configuration().applyLayer(layer, ModuleExecutionEnvironment.server) == ManifestStatus.success);
    EntityReference[] units;
    foreach (identifier; 1 .. 601)
    {
        units ~= authority.spawn(identifier, Body(identifier));
    }
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    authority.step();
    assert(alice.replication.synchronized_("arena"));
    assert(alice.replication.entityCount("arena") == 600);
    assert(alice.replication.statistics().snapshots == 1);
    assert(authority.server.statistics().sendFailures == 0);

    foreach (ref unit; units)
    {
        authority.arena.components().get!Body(unit).y = 3;
    }
    authority.step();
    assert(authority.server.statistics().updates > 1);
    assert(alice.replication.statistics().updates == authority.server.statistics().updates);
    assert(alice.component!Body(networkId(authority, units[599])).y == 3);
    assert(alice.replication.statistics().resyncRequests == 0);
}

private final class RangeInterest : InterestPolicy
{
    double[ulong] range;

    override void select(ParticipantId participant, Domain domain, const(EntityReference)[] candidates,
        bool[] interested)
    {
        foreach (index, candidate; candidates)
        {
            Body* body_ = domain.components().get!Body(candidate);
            interested[index] = body_ !is null && body_.x <= range.get(participant.value, 0);
        }
    }
}

// S30: a game-supplied interest policy decides what each participant receives; entering interest
// creates the entity for that participant and leaving destroys it, and owned entities are always
// included.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference near = authority.spawn(1, Body(1));
    EntityReference far = authority.spawn(2, Body(50));
    EntityReference mine = authority.spawn(3, Body(100));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    auto bob = new Replica(authority, 2, "bob");
    scope (exit) bob.close();
    auto interest = new RangeInterest();
    interest.range[alice.id.value] = 10;
    interest.range[bob.id.value] = 1000;
    authority.server.setInterestPolicy("arena", interest);
    assert(authority.ctx.entityControl().assignOwner(mine, alice.id) == EntityControlStatus.success);
    authority.step();

    EntityReference local;
    assert(alice.replication.entityCount("arena") == 2);
    assert(alice.replication.entity("arena", networkId(authority, near), local));
    assert(alice.replication.entity("arena", networkId(authority, mine), local));
    assert(!alice.replication.entity("arena", networkId(authority, far), local));
    assert(bob.replication.entityCount("arena") == 3);

    authority.arena.components().get!Body(far).x = 5;
    authority.arena.components().get!Body(near).x = 20;
    authority.step();
    assert(alice.replication.entity("arena", networkId(authority, far), local));
    assert(!alice.replication.entity("arena", networkId(authority, near), local));
    assert(alice.component!Body(networkId(authority, far)).x == 5);
    assert(bob.replication.entityCount("arena") == 3);

    // Removing the domain policy restores the default: everything in the domain.
    authority.server.setInterestPolicy("arena", null);
    authority.step();
    assert(alice.replication.entityCount("arena") == 3);
    assert(alice.replication.statistics().resyncRequests == 0);
}

// S31: late joiners get the current state; a gap in the update sequence makes the replica ask for
// a new snapshot; a participant reconnecting within its grace period (PD-24) is resynchronized and
// keeps its entities.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    authority.ctx.participants().setReconnectionPolicy(ParticipantReconnectionPolicy(60_000_000_000));
    EntityReference hero = authority.spawn(1, Body(1, 1, 0, 5));
    EntityReference other = authority.spawn(2, Body(2, 2));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    assert(authority.ctx.entityControl().assignOwner(hero, alice.id) == EntityControlStatus.success);
    authority.step();
    foreach (round; 0 .. 3)
    {
        authority.arena.components().get!Body(other).y += 1;
        authority.step();
    }

    // Late join: the snapshot carries the current state.
    auto carol = new Replica(authority, 3, "carol");
    scope (exit) carol.close();
    authority.arena.components().get!Body(other).y = 42;
    authority.step();
    assert(carol.replication.synchronized_("arena") && carol.replication.entityCount("arena") == 2);
    assert(carol.component!Body(networkId(authority, other)).y == 42);
    assert(alice.component!Body(networkId(authority, other)).y == 42);

    // A lost update is detected from the sequence and repaired by a new snapshot.
    authority.network.dropReliable[1] = 1;
    authority.arena.components().get!Body(other).y = 43;
    authority.step();
    assert(alice.component!Body(networkId(authority, other)).y == 42);
    authority.arena.components().get!Body(other).y = 44;
    authority.step();
    assert(alice.replication.statistics().resyncRequests == 1);
    assert(!alice.replication.synchronized_("arena"));
    authority.step();
    assert(alice.replication.synchronized_("arena"));
    assert(alice.replication.statistics().snapshots == 2);
    assert(alice.component!Body(networkId(authority, other)).y == 44);

    // Reconnection: the record, membership and ownership are kept, and the replica is resynchronized.
    ParticipantId before = alice.id;
    authority.network.sever(1);
    assert(authority.ctx.participants().awaitingReconnection(before));
    authority.arena.components().get!Body(other).y = 50;
    assert(authority.arena.entities().destroy(2) == EntityStatus.success);
    authority.step();
    alice.handle = 4;
    alice.connect(authority, "alice");
    assert(alice.id == before);
    authority.step();
    assert(alice.replication.synchronized_("arena"));
    assert(alice.replication.entityCount("arena") == 1);
    assert(alice.component!Body(networkId(authority, hero)).stamina == 5);
    assert(authority.ctx.entityControl().owner(hero) == alice.id);
    assert(alice.replication.statistics().snapshots == 3);
}

private void registerPush(EngineContext ctx)
{
    assert(ctx.commands().register(CommandDescriptor("test.push", "test.push", null, CommandTarget.controlledEntity),
        (ref CommandExecution execution) {
            auto payload = cast(const(PushPayload)*) execution.payload;
            Body* body_ = execution.domain.components().get!Body(execution.target);
            if (body_ is null)
            {
                return CommandResult(CommandStatus.rejected, "no body");
            }
            body_.x += payload.dx;
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);
}

private PropertyValue push(double dx)
{
    return propMap([PropertyMapEntry("dx", propFloat(dx))]);
}

// S32: interpolated properties of other participants' entities are shown between authoritative
// samples, behind the authority's time.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference other = authority.spawn(1, Body(0));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    alice.replication.setInterpolationDelay(50_000_000);
    authority.step();
    alice.replication.advance(50_000_000);
    NetworkEntityId otherId = networkId(authority, other);

    authority.arena.components().get!Body(other).x = 10;
    authority.arena.components().get!Body(other).y = 10;
    authority.step();
    assert(alice.component!Body(otherId).y == 10);
    assert(alice.component!Body(otherId).x == 0);
    alice.replication.advance(25_000_000);
    assert(alice.component!Body(otherId).x == 5);
    alice.replication.advance(25_000_000);
    assert(alice.component!Body(otherId).x == 10);
    alice.replication.advance(500_000_000);
    assert(alice.component!Body(otherId).x == 10);
}

// S32: commands are predicted on the replica at once; when the authority reports which commands it
// processed, controlled entities are reset to the authoritative state and the rest replayed.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    registerPush(authority.ctx);
    EntityReference hero = authority.spawn(1, Body(1));
    EntityReference other = authority.spawn(2, Body(100));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    registerPush(alice.ctx);
    assert(authority.ctx.entityControl().assignOwner(hero, alice.id) == EntityControlStatus.success);
    authority.step();
    NetworkEntityId heroId = networkId(authority, hero);
    Body* predicted = alice.component!Body(heroId);

    ulong first, second, third;
    assert(alice.replication.submit("arena", "test.push", heroId, push(1), first) == ProtocolStatus.success);
    assert(predicted.x == 2);
    assert(alice.replication.submit("arena", "test.push", heroId, push(1), second) == ProtocolStatus.success);
    assert(predicted.x == 3 && alice.replication.pendingPredictions() == 2);
    authority.network.pump();
    authority.ctx.commands().applyQueued();
    authority.step();
    assert(predicted.x == 3 && alice.replication.pendingPredictions() == 0);

    // A correction from the authority is applied under the still-unprocessed prediction.
    assert(alice.replication.submit("arena", "test.push", heroId, push(1), third) == ProtocolStatus.success);
    assert(predicted.x == 4);
    authority.network.pump();
    authority.arena.components().get!Body(hero).x += 10;
    authority.step();
    assert(alice.replication.pendingPredictions() == 1);
    assert(predicted.x == 14);
    assert(alice.replication.statistics().replays >= 1);
    authority.ctx.commands().applyQueued();
    authority.step();
    assert(alice.replication.pendingPredictions() == 0 && predicted.x == 14);
    assert(authority.arena.components().get!Body(hero).x == 14);

    // A command the authority refuses is rolled back.
    NetworkEntityId otherId = networkId(authority, other);
    ulong refused;
    assert(alice.replication.submit("arena", "test.push", otherId, push(5), refused) == ProtocolStatus.success);
    assert(alice.component!Body(otherId).x == 105);
    authority.network.pump();
    assert(alice.replication.pendingPredictions() == 0);
    assert(alice.component!Body(otherId).x == 100);
    assert(authority.arena.components().get!Body(other).x == 100);
}

// The authority replicates from its end-of-tick runtime hook and the replica interpolates from its
// update-phase hook, so applications need no replication loop of their own.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference unit = authority.spawn(1, Body(3));
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    assert(authority.ctx.initialize() == SULFUR_STATUS_SUCCESS);
    assert(authority.ctx.tick() == SULFUR_STATUS_SUCCESS);
    authority.network.pump();
    assert(alice.replication.synchronized_("arena"));
    assert(alice.component!Body(networkId(authority, unit)).x == 3);
    assert(alice.ctx.initialize() == SULFUR_STATUS_SUCCESS);
    assert(alice.ctx.tick() == SULFUR_STATUS_SUCCESS);
    assert(alice.component!Body(networkId(authority, unit)).x == 3);
}
