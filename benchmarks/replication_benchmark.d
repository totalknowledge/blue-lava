// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Replication cost on a representative case: one domain with `entityCount` replicated entities,
/// each with a replicated body (reliable, unreliable and owner-only properties) and an
/// authority-only component, and `replicaCount` replicas joined over an in-process loopback. It
/// measures the authority's replication pass, the replicas' application of what it sent, and the
/// bytes sent, for the initial snapshot, idle passes and passes where some entities change.
module replication_benchmark;

import bluelava.core;
import bluelava.core.component_pool : ComponentStatus;
import bluelava.core.protocol;
import bluelava.core.replication;
import core.time : MonoTime;
import std.conv : to;
import std.stdio : writefln;

@Component("bench.body") @Replicated
struct BenchBody
{
    @Editable @Interpolated double x = 0;
    @Editable double y = 0;
    @Editable double z = 0;
    @Editable @Replicated(PropertyReplication.everyone, ReplicationDelivery.unreliable) double speed = 0;
    @Editable @Replicated(PropertyReplication.ownerOnly) int stamina = 100;
    @Editable @NotReplicated int secret = 0;
}

@Component("bench.brain")
struct BenchBrain
{
    @Editable int plan = 0;
    @Editable double threat = 0;
}

final class BenchAuthenticator : ParticipantAuthenticator
{
    override string authenticatorIdentifier() const { return "bench.authenticator"; }
    override const(string)[] credentialSchemes() const { return ["bench"]; }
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

immutable(ubyte)[] frameBody(const(ubyte)[] frame)
{
    ProtocolFrameReader reader;
    reader.append(frame);
    immutable(ubyte)[] result;
    cast(void) reader.next(result);
    return result;
}

final class Loopback : ProtocolTransport
{
    ProtocolHost host;
    ProtocolClient[ulong] clients;
    immutable(ubyte)[][][ulong] toClient;
    immutable(ubyte)[][][ulong] toServer;
    size_t bytes;

    override string transportIdentifier() const { return "bench.loopback"; }

    override ProtocolStatus send(ulong handle, const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        bytes += frame.length;
        toClient[handle] ~= frameBody(frame);
        return ProtocolStatus.success;
    }

    override void close(ulong handle, ParticipantDisconnectReason reason, string diagnostic) {}

    void deliverToClients()
    {
        foreach (handle, ref frames; toClient)
        {
            foreach (frame; frames)
            {
                clients[handle].receive(frame);
            }
            frames = null;
        }
    }

    void deliverToServer()
    {
        foreach (handle, ref frames; toServer)
        {
            foreach (frame; frames)
            {
                host.receive(this, handle, frame);
            }
            frames = null;
        }
    }
}

final class ClientEnd : ProtocolClientTransport
{
    Loopback network;
    ulong handle;
    this(Loopback loopback, ulong connection) { network = loopback; handle = connection; }
    override ProtocolStatus send(const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        network.toServer[handle] ~= frameBody(frame);
        return ProtocolStatus.success;
    }
    override void close() {}
}

EngineContext benchContext()
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    cast(void) ctx.types().register!BenchBody("bench");
    cast(void) ctx.types().register!BenchBrain("bench");
    return ctx;
}

void main(string[] arguments)
{
    size_t entityCount = arguments.length > 1 ? arguments[1].to!size_t : 1000;
    size_t replicaCount = arguments.length > 2 ? arguments[2].to!size_t : 4;
    size_t changedPerPass = entityCount / 10;
    enum passes = 100;

    auto authority = benchContext();
    cast(void) authority.participants().registerAuthenticator(new BenchAuthenticator());
    DomainConfig domainConfig;
    domainConfig.identifier = "world";
    domainConfig.name = "World";
    domainConfig.description = "benchmark domain";
    Domain world;
    cast(void) authority.domains().create(domainConfig, world);
    cast(void) world.start();
    foreach (index; 0 .. entityCount)
    {
        Entity entity;
        cast(void) world.entities().create(EntityConfig(index + 1, "unit"), entity);
        cast(void) world.components().attach!BenchBody(entity.reference(), BenchBody(index, index, 0, 1));
        cast(void) world.components().attach!BenchBrain(entity.reference(), BenchBrain(1, 0.5));
    }

    auto host = new ProtocolHost(authority, ProtocolIdentity.init);
    auto server = new ReplicationServer(authority, host);
    auto network = new Loopback();
    network.host = host;
    cast(void) host.attachTransport(network);
    EngineContext[] replicas;
    ReplicationClient[] replicationClients;
    foreach (index; 0 .. replicaCount)
    {
        ulong handle = index + 1;
        auto ctx = benchContext();
        auto client = new ProtocolClient(ProtocolIdentity.init);
        replicationClients ~= new ReplicationClient(ctx, client);
        replicas ~= ctx;
        network.clients[handle] = client;
        ParticipantId participant;
        cast(void) host.connectionOpened(network, handle, participant);
        cast(void) client.connect(new ClientEnd(network, handle),
            ParticipantCredential("bench", "player" ~ index.to!string, null), "player");
        network.deliverToServer();
        network.deliverToClients();
        cast(void) authority.membership().admit(participant, "world");
    }

    ulong time;
    double serverMicroseconds(void delegate() pass)
    {
        MonoTime start = MonoTime.currTime;
        pass();
        return (MonoTime.currTime - start).total!"nsecs" / 1000.0;
    }

    // Initial snapshot.
    size_t bytesBefore = network.bytes;
    time += 50_000_000;
    double snapshotServer = serverMicroseconds(() => server.replicate(time));
    double snapshotClient = serverMicroseconds(() => network.deliverToClients());
    size_t snapshotBytes = network.bytes - bytesBefore;
    network.deliverToServer();

    // Idle passes.
    double idleServer = 0;
    foreach (pass; 0 .. passes)
    {
        time += 50_000_000;
        idleServer += serverMicroseconds(() => server.replicate(time));
        network.deliverToClients();
        network.deliverToServer();
    }

    // Passes where `changedPerPass` entities move.
    double changeServer = 0;
    double changeClient = 0;
    size_t changeBytes = 0;
    size_t propertiesRead = 0;
    size_t dirty = 0;
    foreach (pass; 0 .. passes)
    {
        foreach (offset; 0 .. changedPerPass)
        {
            ulong identifier = (pass * changedPerPass + offset) % entityCount + 1;
            BenchBody* moving = world.components().get!BenchBody(identifier);
            moving.y += 1;
            moving.speed += 0.5;
        }
        time += 50_000_000;
        size_t passBytes = network.bytes;
        changeServer += serverMicroseconds(() => server.replicate(time));
        propertiesRead += server.statistics().propertiesRead;
        dirty += server.statistics().dirtyEntities;
        changeBytes += network.bytes - passBytes;
        changeClient += serverMicroseconds(() => network.deliverToClients());
        network.deliverToServer();
    }

    writefln("replication benchmark: %s entities, %s replicas, %s passes", entityCount, replicaCount, passes);
    writefln("  snapshot: authority %.1f us, replicas %.1f us, %s bytes", snapshotServer, snapshotClient,
        snapshotBytes);
    writefln("  idle pass: authority %.1f us", idleServer / passes);
    writefln("  %s changed entities per pass: authority %.1f us, replicas %.1f us, %.0f bytes, %.0f dirty, %.0f properties read",
        changedPerPass, changeServer / passes, changeClient / passes, cast(double) changeBytes / passes,
        cast(double) dirty / passes, cast(double) propertiesRead / passes);

    foreach (client; replicationClients)
    {
        client.close();
    }
    foreach (ctx; replicas)
    {
        ctx.destroy();
    }
    server.close();
    host.close();
    authority.destroy();
}
