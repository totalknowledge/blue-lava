// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.protocol_budget_test;

import bluelava.core.authentication;
import bluelava.core.context;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope, ManifestStatus;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.serialization;
import bluelava.core.types;
import bluelava.sulfur.native;
import core.memory : GC;

/// The payload `{"count": u64 3, "delta": i64 -2, "items": [1.5, true, "lava", bytes 1 2]}` as the
/// Sulfur SDK before configurable limits (0.26.1209, Sulfur e8d7436) encoded it.
private immutable ubyte[] previousSdkPayload = [
    0x08, 0x03, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x63, 0x6F, 0x75, 0x6E, 0x74, 0x03, 0x03,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x64, 0x65, 0x6C, 0x74, 0x61,
    0x02, 0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x05, 0x00, 0x00, 0x00, 0x69, 0x74, 0x65,
    0x6D, 0x73, 0x07, 0x04, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x3F,
    0x01, 0x01, 0x05, 0x04, 0x00, 0x00, 0x00, 0x6C, 0x61, 0x76, 0x61, 0x06, 0x02, 0x00, 0x00, 0x00,
    0x01, 0x02,
];

private PropertyValue previousPayload()
{
    return propMap([
        PropertyMapEntry("count", propUint(3)),
        PropertyMapEntry("delta", propInt(-2)),
        PropertyMapEntry("items", propArray([propFloat(1.5), propBool(true), propString("lava"),
            propBytes([1, 2])])),
    ]);
}

/// A flat array of `count` numbers: `count + 1` nodes.
private PropertyValue numbers(size_t count)
{
    PropertyValue[] items;
    items.length = count;
    foreach (index, ref item; items)
    {
        item = propUint(index);
    }
    return propArray(items);
}

private PropertyValue nested(size_t depth)
{
    PropertyValue value = propUint(depth);
    foreach (level; 1 .. depth)
    {
        value = propArray([value]);
    }
    return value;
}

// Data encoded before configurable limits still decodes, under the default and any larger budget,
// and the encoding of a value is the same for every budget.
unittest
{
    sulfur_embed_value_limits sulfurDefaults;
    assert(sulfur_embed_value_limits_default(&sulfurDefaults) == SULFUR_STATUS_SUCCESS);
    assert(SerializationBudget.init.limits() == sulfurDefaults);

    SerializationBudget large = SerializationBudget(1_000_000, 256, 64 * 1024 * 1024, 256 * 1024 * 1024);
    foreach (budget; [SerializationBudget.init, large])
    {
        PropertyValue decoded;
        assert(decodeProtocolValue(previousSdkPayload, decoded, budget) == ProtocolStatus.success);
        assert(propMapUint(decoded, "count") == 3);
        assert(propMapInt(decoded, "delta") == -2);
        immutable(ubyte)[] encoded;
        assert(encodeProtocolValue(previousPayload(), encoded, budget) == ProtocolStatus.success);
        assert(encoded == previousSdkPayload);
    }

    // A complete frame in the existing layout, built byte for byte around the earlier payload.
    immutable string type = "bluelava.test.state";
    ubyte[] frameBody = ['B', 'L', 'V', 'P', 1, 0, 0, 0, 2, 0, 0, 0, cast(ubyte) type.length, 0];
    frameBody ~= cast(const(ubyte)[]) type;
    frameBody ~= previousSdkPayload;
    ProtocolMessage message;
    assert(decodeProtocolFrame(frameBody, message) == ProtocolStatus.success);
    assert(message.type == type && message.schemaVersion == 2);
    assert(propMapGet(message.payload, "items", message.payload) && message.payload.arrayValue.length == 4);
    message.type = type;
    message.schemaVersion = 2;
    message.payload = previousPayload();
    immutable(ubyte)[] frame;
    assert(encodeProtocolFrame(message, frame, defaultMaximumFrameBytes, large) == ProtocolStatus.success);
    assert(frame[4 .. $] == frameBody);
}

// The measured size of a value matches what the encoder writes, so senders can plan messages.
unittest
{
    PropertyValue[] samples = [
        previousPayload(),
        propMap(null),
        propArray(null),
        propString(""),
        propBytes(null),
        numbers(300),
        nested(20),
        propMap([PropertyMapEntry("é", propString("ünïcode")), PropertyMapEntry("", propBool(false)),
            PropertyMapEntry("entities", propArray([propMap([PropertyMapEntry("x", propFloat(-0.5))])]))]),
    ];
    foreach (ref sample; samples)
    {
        immutable(ubyte)[] encoded;
        assert(encodeProtocolValue(sample, encoded) == ProtocolStatus.success);
        assert(portableValueSize(sample).bytes == encoded.length);
    }
}

// Each limit of a budget is enforced on encode and decode; a larger budget accepts values over a
// smaller one. The tight budget is Sulfur's former fixed node and depth limits.
unittest
{
    SerializationBudget tight = SerializationBudget(4_096, 32);
    PropertyValue big = numbers(10_000);
    immutable(ubyte)[] encoded;
    assert(encodeProtocolValue(big, encoded, tight) == ProtocolStatus.serializationBudgetExceeded);
    SerializationBudget large = SerializationBudget(20_000);
    assert(encodeProtocolValue(big, encoded, large) == ProtocolStatus.success);
    PropertyValue decoded;
    assert(decodeProtocolValue(encoded, decoded, large) == ProtocolStatus.success);
    assert(decoded.arrayValue.length == 10_000);
    assert(decodeProtocolValue(encoded, decoded, tight) != ProtocolStatus.success);

    PropertyValue deep = nested(40);
    assert(encodeProtocolValue(deep, encoded, tight) == ProtocolStatus.serializationBudgetExceeded);
    SerializationBudget deeper = tight;
    deeper.maxDepth = 64;
    assert(encodeProtocolValue(deep, encoded, deeper) == ProtocolStatus.success);
    assert(decodeProtocolValue(encoded, decoded, deeper) == ProtocolStatus.success);
    assert(decodeProtocolValue(encoded, decoded, tight) == ProtocolStatus.serializationBudgetExceeded);

    SerializationBudget small;
    small.maxEncodedBytes = 64;
    assert(encodeProtocolValue(numbers(20), encoded, small) == ProtocolStatus.serializationBudgetExceeded);
    assert(encodeProtocolValue(numbers(20), encoded) == ProtocolStatus.success);
    assert(decodeProtocolValue(encoded, decoded, small) == ProtocolStatus.serializationBudgetExceeded);

    SerializationBudget frugal;
    frugal.maxDecodedBytes = 256;
    assert(decodeProtocolValue(encoded, decoded, frugal) == ProtocolStatus.serializationBudgetExceeded);

    assert(encodeProtocolValue(big, encoded, SerializationBudget(0)) == ProtocolStatus.invalidArgument);
}

// Budgets bound values; they never size an allocation. Encoding and decoding a small value under
// very large budgets allocates for the value only.
unittest
{
    SerializationBudget huge = SerializationBudget(size_t.max / 64, 1024, size_t.max / 4, size_t.max / 4);
    PropertyValue value = previousPayload();
    immutable(ubyte)[] encoded;
    PropertyValue decoded;
    assert(encodeProtocolValue(value, encoded, huge) == ProtocolStatus.success);
    ulong before = GC.allocatedInCurrentThread();
    foreach (round; 0 .. 100)
    {
        assert(encodeProtocolValue(value, encoded, huge) == ProtocolStatus.success);
        assert(decodeProtocolValue(encoded, decoded, huge) == ProtocolStatus.success);
    }
    assert(GC.allocatedInCurrentThread() - before < 256 * 1024);
}

private final class AcceptingAuthenticator : ParticipantAuthenticator
{
    override string authenticatorIdentifier() const
    {
        return "bluelava.test.budget";
    }

    override const(string)[] credentialSchemes() const
    {
        static immutable string[] schemes = ["test"];
        return schemes;
    }

    override AuthenticationResult authenticate(const ParticipantInfo participant,
        const ParticipantCredential credential)
    {
        AuthenticationResult result;
        result.outcome = AuthenticationOutcome.accepted;
        result.principal = credential.principal;
        return result;
    }
}

private final class NullTransport : ProtocolTransport
{
    ParticipantDisconnectReason[ulong] closed;
    size_t frames;

    override string transportIdentifier() const
    {
        return "bluelava.test.null";
    }

    override ProtocolStatus send(ulong connectionHandle, const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        ++frames;
        return ProtocolStatus.success;
    }

    override void close(ulong connectionHandle, ParticipantDisconnectReason reason, string diagnostic)
    {
        closed[connectionHandle] = reason;
    }
}

private ConfigurationLayer layer(ConfigurationScope scopeLevel, ConfigurationEntry[] entries)
{
    ConfigurationLayer result;
    result.scopeLevel = scopeLevel;
    result.sourceIdentifier = "budget-test";
    result.entries = entries;
    return result;
}

private immutable(ubyte)[] bodyOf(const ProtocolMessage message, const SerializationBudget budget)
{
    immutable(ubyte)[] frame;
    assert(encodeProtocolFrame(message, frame, defaultMaximumFrameBytes, budget) == ProtocolStatus.success);
    return frame[4 .. $];
}

// The authority decodes remote messages within its own budgets, which its deployment may tighten.
// A larger message is refused as a protocol violation whatever the sender encoded it with, and
// hosts of different contexts in one process keep their own budgets.
unittest
{
    auto generous = EngineContext.create();
    scope (exit) generous.destroy();
    auto strict = EngineContext.create();
    scope (exit) strict.destroy();
    assert(generous.configuration().applyLayer(layer(ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.messages.maxNodes", propUint(50_000)),
    ])) == ManifestStatus.success);
    assert(strict.configuration().applyLayer(layer(ConfigurationScope.gameDeveloper, [
        ConfigurationEntry("serialization.messages.maxNodes", propUint(50_000)),
    ])) == ManifestStatus.success);
    assert(strict.configuration().applyLayer(layer(ConfigurationScope.deployment, [
        ConfigurationEntry("serialization.remote.maxNodes", propUint(1_000)),
    ]), ModuleExecutionEnvironment.server) == ManifestStatus.success);

    ProtocolHost[2] hosts;
    NullTransport[2] transports;
    ParticipantId[2] participants;
    foreach (index, ctx; [generous, strict])
    {
        assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
            ParticipantStatus.success);
        hosts[index] = new ProtocolHost(ctx, ProtocolIdentity.init);
        transports[index] = new NullTransport();
        assert(hosts[index].attachTransport(transports[index]) == ProtocolStatus.success);
        assert(hosts[index].messages().register(ProtocolMessageType("bluelava.test.bulk")) ==
            ProtocolStatus.success);
        assert(hosts[index].registerHandler("bluelava.test.bulk", (ParticipantId, const ref ProtocolMessage) {}) ==
            ProtocolStatus.success);
        assert(hosts[index].connectionOpened(transports[index], 1, participants[index]) ==
            ParticipantStatus.success);
        hosts[index].receive(transports[index], 1, bodyOf(protocolHello(ProtocolIdentity.init,
            ParticipantCredential("test", "player", null), "Player"), SerializationBudget.init));
    }
    scope (exit)
    {
        foreach (host; hosts)
        {
            host.close();
        }
    }
    assert(hosts[0].serializationBudgets().remote(SerializationWorkload.messages).maxNodes == 50_000);
    assert(hosts[1].serializationBudgets().remote(SerializationWorkload.messages).maxNodes == 1_000);
    assert(hosts[1].serializationBudgets().local(SerializationWorkload.messages).maxNodes == 50_000);

    ProtocolMessage bulk;
    bulk.type = "bluelava.test.bulk";
    bulk.payload = propMap([PropertyMapEntry("values", numbers(5_000))]);
    immutable(ubyte)[] frameBody = bodyOf(bulk, SerializationBudget(100_000));
    foreach (index; 0 .. 2)
    {
        hosts[index].receive(transports[index], 1, frameBody);
    }
    ParticipantInfo info;
    assert(generous.participants().find(participants[0], info) && info.state == ParticipantState.joined);
    assert(strict.participants().find(participants[1], info) && info.state == ParticipantState.disconnecting);
    assert(info.disconnectReason == ParticipantDisconnectReason.protocolViolation);
    assert(transports[1].closed[1] == ParticipantDisconnectReason.protocolViolation);

    // Without budget settings a host uses Sulfur's defaults; a host sends within its own budget.
    auto plain = EngineContext.create();
    scope (exit) plain.destroy();
    ProtocolHost plainHost = new ProtocolHost(plain, ProtocolIdentity.init);
    scope (exit) plainHost.close();
    assert(plainHost.serializationBudgets() == SerializationBudgets.init);
    assert(hosts[0].send(participants[0], bulk) == ProtocolStatus.success);

    // A configuration change takes effect on the next message.
    assert(generous.configuration().applyLayer(layer(ConfigurationScope.deployment, [
        ConfigurationEntry("serialization.remote.maxEncodedBytes", propUint(1024)),
    ]), ModuleExecutionEnvironment.server) == ManifestStatus.success);
    hosts[0].receive(transports[0], 1, frameBody);
    assert(generous.participants().find(participants[0], info) && info.state == ParticipantState.disconnecting);
}

// A client decodes what the authority sends within its own budget.
unittest
{
    auto client = new ProtocolClient(ProtocolIdentity.init);
    assert(client.messages().register(ProtocolMessageType("bluelava.test.bulk")) == ProtocolStatus.success);
    final class Sink : ProtocolClientTransport
    {
        override ProtocolStatus send(const(ubyte)[] frame, ProtocolDelivery delivery)
        {
            return ProtocolStatus.success;
        }

        override void close()
        {
        }
    }
    assert(client.connect(new Sink(), ParticipantCredential("test", "player", null), "Player") ==
        ProtocolStatus.success);
    ProtocolMessage bulk;
    bulk.type = "bluelava.test.bulk";
    // One level deeper than Sulfur's default depth budget, which the client uses.
    bulk.payload = nested(SerializationBudget.init.maxDepth + 1);
    SerializationBudget deeper;
    deeper.maxDepth = SerializationBudget.init.maxDepth * 2;
    client.receive(bodyOf(bulk, deeper));
    assert(client.state() == ProtocolClientState.closed);
    assert(client.closeReason() == ParticipantDisconnectReason.protocolViolation);
    assert(client.closeDiagnostic() == "message exceeds the serialization budget" ||
        client.closeDiagnostic() == "malformed or unknown message");
}
