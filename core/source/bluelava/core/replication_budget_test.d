// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.replication_budget_test;

import bluelava.core.context;
import bluelava.core.entity_model;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope, ManifestStatus;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.replication;
import bluelava.core.replication_test;
import bluelava.core.serialization;
import bluelava.core.types;

private void configure(EngineContext ctx, ConfigurationScope scopeLevel, ConfigurationEntry[] entries)
{
    ConfigurationLayer layer;
    layer.scopeLevel = scopeLevel;
    layer.sourceIdentifier = "replication-budget-test";
    layer.entries = entries;
    assert(ctx.configuration().applyLayer(layer, ModuleExecutionEnvironment.server) == ManifestStatus.success);
}

/// Nodes and size of each frame queued for a replica, decoded within `budget`.
private PortableValueSize[] queuedFrames(Authority authority, ulong handle, const SerializationBudget budget)
{
    PortableValueSize[] sizes;
    foreach (frameBody; authority.network.links[handle].toClient)
    {
        ProtocolMessage message;
        assert(decodeProtocolFrame(frameBody, message, budget) == ProtocolStatus.success);
        PortableValueSize size = portableValueSize(message.payload);
        size.bytes = 4 + frameBody.length;
        sizes ~= size;
    }
    return sizes;
}

private EntityReference[] spawnUnits(Authority authority, size_t count)
{
    EntityReference[] units;
    foreach (identifier; 1 .. count + 1)
    {
        units ~= authority.spawn(identifier, Body(identifier, 0, identifier));
    }
    return units;
}

private void moveAll(Authority authority, EntityReference[] units, double y)
{
    foreach (ref unit; units)
    {
        authority.arena.components().get!Body(unit).y = y;
    }
}

// Without configuration, as the example games run, a large snapshot is sent within Sulfur's
// default budget and reassembled by the replica.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference[] units = spawnUnits(authority, 2_000);
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();

    authority.time += 50_000_000;
    authority.server.replicate(authority.time);
    PortableValueSize[] frames = queuedFrames(authority, 1, SerializationBudget.init);
    assert(frames.length > 0);
    foreach (ref frame; frames)
    {
        assert(frame.nodes <= SerializationBudget.init.maxNodes);
    }
    authority.network.pump();
    assert(alice.replication.synchronized_("arena"));
    assert(alice.replication.entityCount("arena") == 2_000);
    assert(authority.server.statistics().sendFailures == 0);
}

// A game that raises its replication budget sends snapshots far over Sulfur's former 4,096-node
// limit as single messages, still within the protocol's frame limit.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    SerializationBudget raised = SerializationBudget(4_000_000, 32, 64 * 1024 * 1024, 512 * 1024 * 1024);
    configure(authority.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(raised.maxNodes)),
        ConfigurationEntry("serialization.replication.maxEncodedBytes", propUint(raised.maxEncodedBytes)),
        ConfigurationEntry("serialization.replication.maxDecodedBytes", propUint(raised.maxDecodedBytes)),
    ]);
    EntityReference[] units = spawnUnits(authority, 2_000);
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    configure(alice.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(raised.maxNodes)),
        ConfigurationEntry("serialization.replication.maxEncodedBytes", propUint(raised.maxEncodedBytes)),
        ConfigurationEntry("serialization.replication.maxDecodedBytes", propUint(raised.maxDecodedBytes)),
    ]);

    authority.time += 50_000_000;
    authority.server.replicate(authority.time);
    PortableValueSize[] frames = queuedFrames(authority, 1, raised);
    assert(frames.length == 1);
    assert(frames[0].nodes > 4 * 4_096);
    assert(frames[0].bytes <= 4 + authority.host.frameLimit());
    authority.network.pump();
    assert(alice.replication.entityCount("arena") == 2_000);

    // A replica whose own budget is smaller refuses the message instead of decoding it.
    auto bob = new Replica(authority, 2, "bob");
    scope (exit) bob.close();
    configure(bob.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(4_096)),
    ]);
    authority.step();
    assert(bob.client.state() == ProtocolClientState.closed);
    assert(bob.client.closeReason() == ParticipantDisconnectReason.protocolViolation);
    assert(alice.client.state() == ProtocolClientState.joined);

    moveAll(authority, units, 9);
    authority.step();
    assert(alice.component!Body(networkId(authority, units[1_999])).y == 9);
}

// Thousands of replicated entities: the snapshot and an update that changes every entity reach
// the replica complete, whatever the number of messages they take.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    EntityReference[] units = spawnUnits(authority, 5_000);
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    authority.step();
    assert(alice.replication.entityCount("arena") == 5_000);
    moveAll(authority, units, 4);
    authority.step();
    assert(authority.server.statistics().updates >= 1);
    assert(alice.replication.statistics().resyncRequests == 0);
    foreach (index; [0, 2_499, 4_999])
    {
        assert(alice.component!Body(networkId(authority, units[index])).y == 4);
    }
}

// Messages stay within a smaller configured budget and within `replication.maxMessageBytes`, and
// the replica reconstructs the snapshot and updates from the parts.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    configure(authority.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(1_500)),
    ]);
    configure(authority.ctx, ConfigurationScope.deployment, [
        ConfigurationEntry(replicationMaxMessageBytesSetting, propUint(8 * 1024)),
    ]);
    EntityReference[] units = spawnUnits(authority, 1_200);
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    configure(alice.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(1_500)),
    ]);
    SerializationBudget small = SerializationBudget(1_500);

    authority.time += 50_000_000;
    authority.server.replicate(authority.time);
    PortableValueSize[] frames = queuedFrames(authority, 1, small);
    size_t nodes;
    foreach (ref frame; frames)
    {
        assert(frame.nodes <= 1_500);
        assert(frame.bytes <= 8 * 1024);
        nodes += frame.nodes;
    }
    assert(frames.length >= nodes / 1_500);
    authority.network.pump();
    assert(alice.replication.entityCount("arena") == 1_200);
    assert(authority.network.largestReliable <= 8 * 1024);

    moveAll(authority, units, 2);
    authority.step();
    assert(authority.network.largestReliable <= 8 * 1024);
    assert(alice.component!Body(networkId(authority, units[1_199])).y == 2);
    assert(authority.server.statistics().sendFailures == 0);
}

// Unreliable state is divided so each message fits the datagram the transport carries.
unittest
{
    auto authority = new Authority();
    scope (exit) authority.close();
    authority.network.datagramCapacity = 1_200;
    EntityReference[] units = spawnUnits(authority, 500);
    auto alice = new Replica(authority, 1, "alice");
    scope (exit) alice.close();
    authority.step();
    foreach (ref unit; units)
    {
        authority.arena.components().get!Body(unit).speed = 7;
    }
    authority.step();
    assert(authority.network.unreliableFrames > 1);
    assert(authority.network.largestUnreliable <= 1_200);
    assert(alice.component!Body(networkId(authority, units[499])).speed == 7);
    assert(alice.component!Body(networkId(authority, units[0])).speed == 7);
}

// Sessions of two authorities in one process keep their own budgets: each divides its messages by
// its own configuration, and each replica decodes by its own.
unittest
{
    auto coarse = new Authority();
    scope (exit) coarse.close();
    auto fine = new Authority();
    scope (exit) fine.close();
    configure(coarse.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(200_000)),
    ]);
    configure(fine.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(800)),
    ]);
    EntityReference[] coarseUnits = spawnUnits(coarse, 1_000);
    EntityReference[] fineUnits = spawnUnits(fine, 1_000);
    auto coarseReplica = new Replica(coarse, 1, "alice");
    scope (exit) coarseReplica.close();
    auto fineReplica = new Replica(fine, 1, "alice");
    scope (exit) fineReplica.close();
    configure(coarseReplica.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(200_000)),
    ]);
    configure(fineReplica.ctx, ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(800)),
    ]);

    foreach (pass; 0 .. 3)
    {
        moveAll(coarse, coarseUnits, pass);
        moveAll(fine, fineUnits, pass);
        coarse.time += 50_000_000;
        fine.time += 50_000_000;
        coarse.server.replicate(coarse.time);
        fine.server.replicate(fine.time);
        foreach (ref frame; queuedFrames(coarse, 1, SerializationBudget(200_000)))
        {
            assert(frame.nodes <= 200_000);
        }
        foreach (ref frame; queuedFrames(fine, 1, SerializationBudget(800)))
        {
            assert(frame.nodes <= 800);
        }
        fine.network.pump();
        coarse.network.pump();
    }
    assert(coarse.network.reliableFrames * 5 < fine.network.reliableFrames);
    assert(coarseReplica.client.state() == ProtocolClientState.joined);
    assert(fineReplica.client.state() == ProtocolClientState.joined);
    assert(coarseReplica.component!Body(networkId(coarse, coarseUnits[999])).y == 2);
    assert(fineReplica.component!Body(networkId(fine, fineUnits[999])).y == 2);
}
