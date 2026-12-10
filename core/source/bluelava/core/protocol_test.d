// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.protocol_test;

import bluelava.core.authentication;
import bluelava.core.command;
import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types;
import bluelava.core.entity_control;
import bluelava.core.entity_model;
import bluelava.core.membership;
import bluelava.core.network_identity;
import bluelava.core.module_descriptors : ModuleVersion;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.types;

private final class AcceptingAuthenticator : ParticipantAuthenticator
{
    override string authenticatorIdentifier() const
    {
        return "bluelava.test.protocol";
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
        if (credential.secret == cast(immutable(ubyte)[]) "ok")
        {
            result.outcome = AuthenticationOutcome.accepted;
            result.principal = credential.principal;
            result.permissions = ["game.*"];
        }
        return result;
    }
}

/// Records what the host sends and closes; frames are decoded back into messages.
private final class RecordingTransport : ProtocolTransport
{
    ProtocolMessage[][ulong] sent;
    ProtocolDelivery[] deliveries;
    ParticipantDisconnectReason[ulong] closed;

    override string transportIdentifier() const
    {
        return "bluelava.test.transport";
    }

    override ProtocolStatus send(ulong connectionHandle, const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        ProtocolFrameReader reader;
        reader.append(frame);
        immutable(ubyte)[] frameBody;
        assert(reader.next(frameBody) == ProtocolStatus.success && frameBody.length != 0);
        ProtocolMessage message;
        assert(decodeProtocolFrame(frameBody, message) == ProtocolStatus.success);
        sent[connectionHandle] ~= message;
        deliveries ~= delivery;
        return ProtocolStatus.success;
    }

    override void close(ulong connectionHandle, ParticipantDisconnectReason reason, string diagnostic)
    {
        closed[connectionHandle] = reason;
    }
}

private ProtocolIdentity testIdentity()
{
    ProtocolIdentity identity;
    identity.gameIdentifier = "bluelava.test.game";
    identity.gameVersion = ModuleVersion(1, 2, 3);
    identity.packages = [ProtocolPackage("bluelava.test.game", ModuleVersion(1, 2, 3)),
        ProtocolPackage("bluelava.test.expansion", ModuleVersion(0, 4, 0))];
    return identity;
}

private immutable(ubyte)[] frameBodyOf(const ProtocolMessage message)
{
    immutable(ubyte)[] frame;
    assert(encodeProtocolFrame(message, frame) == ProtocolStatus.success);
    return frame[4 .. $];
}

private ProtocolMessage helloFrom(string principal, string secret, ProtocolIdentity identity = testIdentity())
{
    return protocolHello(identity,
        ParticipantCredential("test", principal, cast(immutable(ubyte)[]) secret), "Display " ~ principal);
}

// Values and frames round-trip through Sulfur Embed's portable encoding, and the frame reader
// reassembles frames from arbitrary fragments.
unittest
{
    ProtocolMessage message;
    message.type = "bluelava.test.state";
    message.schemaVersion = 3;
    message.payload = propMap([
        PropertyMapEntry("count", propUint(42)),
        PropertyMapEntry("offset", propInt(-7)),
        PropertyMapEntry("ratio", propFloat(0.25)),
        PropertyMapEntry("name", propString("crate")),
        PropertyMapEntry("blob", propBytes([1, 2, 3])),
        PropertyMapEntry("tags", propArray([propString("a"), propBool(true)])),
    ]);
    immutable(ubyte)[] first, second;
    assert(encodeProtocolFrame(message, first) == ProtocolStatus.success);
    ProtocolMessage other = message;
    other.type = "bluelava.test.other";
    assert(encodeProtocolFrame(other, second) == ProtocolStatus.success);

    ProtocolFrameReader reader;
    immutable(ubyte)[] stream = first ~ second;
    immutable(ubyte)[] frameBody;
    foreach (index; 0 .. stream.length)
    {
        reader.append(stream[index .. index + 1]);
        if (index + 1 < first.length)
        {
            assert(reader.next(frameBody) == ProtocolStatus.success && frameBody.length == 0);
        }
    }
    assert(reader.next(frameBody) == ProtocolStatus.success);
    ProtocolMessage decoded;
    assert(decodeProtocolFrame(frameBody, decoded) == ProtocolStatus.success);
    assert(decoded.type == message.type && decoded.schemaVersion == 3);
    assert(propMapUint(decoded.payload, "count") == 42);
    assert(propMapInt(decoded.payload, "offset") == -7);
    assert(propMapFloat(decoded.payload, "ratio") == 0.25);
    assert(propMapString(decoded.payload, "name") == "crate");
    PropertyValue field;
    assert(propMapGet(decoded.payload, "blob", field) && field.bytesValue == [1, 2, 3]);
    assert(propMapGet(decoded.payload, "tags", field) && field.arrayValue.length == 2);
    assert(reader.next(frameBody) == ProtocolStatus.success);
    assert(decodeProtocolFrame(frameBody, decoded) == ProtocolStatus.success);
    assert(decoded.type == "bluelava.test.other");
    assert(reader.next(frameBody) == ProtocolStatus.success && frameBody.length == 0);

    // Oversized and corrupt frames are refused.
    immutable(ubyte)[] refused;
    assert(encodeProtocolFrame(message, refused, 16) == ProtocolStatus.frameTooLarge);
    ProtocolFrameReader limited = ProtocolFrameReader(16);
    limited.append(second);
    assert(limited.next(frameBody) == ProtocolStatus.frameTooLarge);
    ubyte[] corrupt = first[4 .. $].dup;
    corrupt[0] = 'X';
    assert(decodeProtocolFrame(corrupt, decoded) == ProtocolStatus.malformedFrame);
    ubyte[] truncated = first[4 .. $ - 1].dup;
    assert(decodeProtocolFrame(truncated, decoded) == ProtocolStatus.malformedFrame);
}

// A compatible, authenticated hello joins the participant and is answered with welcome; later
// messages go to registered handlers; unknown messages disconnect the participant.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);

    auto host = new ProtocolHost(ctx, testIdentity());
    scope (exit) host.close();
    auto transport = new RecordingTransport();
    assert(host.attachTransport(transport) == ProtocolStatus.success);
    assert(host.messages().register(ProtocolMessageType("bluelava.test.chat", 2)) ==
        ProtocolStatus.success);
    string[] chat;
    assert(host.registerHandler("bluelava.test.chat",
        (ParticipantId participant, const ref ProtocolMessage message) {
            chat ~= propMapString(message.payload, "text");
        }) == ProtocolStatus.success);
    assert(host.registerHandler("bluelava.test.unregistered",
        (ParticipantId, const ref ProtocolMessage) {}) == ProtocolStatus.unknownMessageType);

    ParticipantId participant;
    assert(host.connectionOpened(transport, 5, participant) == ParticipantStatus.success);

    // Messages other than hello are refused before joining.
    ProtocolMessage chatMessage;
    chatMessage.type = "bluelava.test.chat";
    chatMessage.schemaVersion = 2;
    chatMessage.payload = propMap([PropertyMapEntry("text", propString("hi"))]);

    host.receive(transport, 5, frameBodyOf(helloFrom("alice", "ok")));
    ParticipantInfo info;
    assert(ctx.participants().find(participant, info));
    assert(info.state == ParticipantState.joined);
    assert(info.principal == "alice");
    assert(info.displayName == "Display alice");
    assert(transport.sent[5].length == 1);
    assert(transport.sent[5][0].type == protocolWelcomeMessage);
    assert(propMapUint(transport.sent[5][0].payload, "participant") == participant.value);
    assert(propMapString(transport.sent[5][0].payload, "principal") == "alice");

    host.receive(transport, 5, frameBodyOf(chatMessage));
    assert(chat == ["hi"]);

    ProtocolMessage reply;
    reply.type = "bluelava.test.chat";
    reply.schemaVersion = 2;
    reply.payload = propMap([PropertyMapEntry("text", propString("welcome"))]);
    assert(host.send(participant, reply) == ProtocolStatus.success);
    reply.schemaVersion = 1;
    assert(host.send(participant, reply) == ProtocolStatus.schemaMismatch);

    // A message with a stale schema version is a protocol violation.
    chatMessage.schemaVersion = 1;
    host.receive(transport, 5, frameBodyOf(chatMessage));
    assert(ctx.participants().find(participant, info));
    assert(info.state == ParticipantState.disconnecting);
    assert(info.disconnectReason == ParticipantDisconnectReason.protocolViolation);
    assert(transport.closed[5] == ParticipantDisconnectReason.protocolViolation);
    assert(transport.sent[5][$ - 1].type == protocolGoodbyeMessage);
    assert(host.send(participant, reply) == ProtocolStatus.notConnected);

    // The transport then reports the closure; the recorded reason is kept.
    host.connectionClosed(transport, 5, false);
    assert(ctx.participants().find(participant, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.protocolViolation);
}

// Incompatible versions and rejected credentials are answered with reject and closed; a transport
// failure disconnects a joined participant; a removal by the authority sends goodbye.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);
    auto host = new ProtocolHost(ctx, testIdentity());
    scope (exit) host.close();
    auto transport = new RecordingTransport();
    assert(host.attachTransport(transport) == ProtocolStatus.success);

    ParticipantId outdated, wrongSecret, notHello, failing, removed;
    assert(host.connectionOpened(transport, 1, outdated) == ParticipantStatus.success);
    assert(host.connectionOpened(transport, 2, wrongSecret) == ParticipantStatus.success);
    assert(host.connectionOpened(transport, 3, notHello) == ParticipantStatus.success);
    assert(host.connectionOpened(transport, 4, failing) == ParticipantStatus.success);
    assert(host.connectionOpened(transport, 6, removed) == ParticipantStatus.success);

    ProtocolIdentity older = testIdentity();
    older.packages[1].packageVersion = ModuleVersion(0, 3, 0);
    host.receive(transport, 1, frameBodyOf(helloFrom("bob", "ok", older)));
    ParticipantInfo info;
    assert(ctx.participants().find(outdated, info));
    assert(info.disconnectReason == ParticipantDisconnectReason.incompatibleVersion);
    assert(transport.sent[1][0].type == protocolRejectMessage);
    assert(propMapUint(transport.sent[1][0].payload, "reason") ==
        ParticipantDisconnectReason.incompatibleVersion);
    assert(propMapString(transport.sent[1][0].payload, "diagnostic") == "content packages differ");
    assert(transport.closed[1] == ParticipantDisconnectReason.incompatibleVersion);

    host.receive(transport, 2, frameBodyOf(helloFrom("eve", "wrong")));
    assert(ctx.participants().find(wrongSecret, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.authenticationFailed);
    assert(transport.sent[2][0].type == protocolRejectMessage);
    assert(transport.closed[2] == ParticipantDisconnectReason.authenticationFailed);

    ProtocolMessage goodbye;
    goodbye.type = protocolGoodbyeMessage;
    goodbye.payload = propMap(null);
    host.receive(transport, 3, frameBodyOf(goodbye));
    assert(ctx.participants().find(notHello, info));
    assert(info.disconnectReason == ParticipantDisconnectReason.protocolViolation);
    host.receive(transport, 3, [0, 1, 2]);

    host.receive(transport, 4, frameBodyOf(helloFrom("carol", "ok")));
    host.connectionClosed(transport, 4, true);
    assert(ctx.participants().find(failing, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.transportFailed);
    assert((4 in transport.closed) is null);

    host.receive(transport, 6, frameBodyOf(helloFrom("dave", "ok")));
    assert(ctx.participants().beginDisconnect(removed, ParticipantDisconnectReason.removed) ==
        ParticipantStatus.success);
    assert(transport.sent[6][$ - 1].type == protocolGoodbyeMessage);
    assert(propMapUint(transport.sent[6][$ - 1].payload, "reason") == ParticipantDisconnectReason.removed);
    assert(transport.closed[6] == ParticipantDisconnectReason.removed);
}

// Joined participants submit commands through the protocol: refusals are answered at once, queued
// commands when they are applied.
unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    auto ctx = EngineContext.create(config);
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);
    auto host = new ProtocolHost(ctx, testIdentity());
    scope (exit) host.close();
    auto transport = new RecordingTransport();
    assert(host.attachTransport(transport) == ProtocolStatus.success);

    DomainConfig domainConfig;
    domainConfig.identifier = "arena";
    domainConfig.name = "Arena";
    domainConfig.description = "protocol command test";
    Domain arena;
    assert(ctx.domains().create(domainConfig, arena) == DomainStatus.success);
    assert(arena.start() == DomainStatus.success);
    Entity avatar;
    assert(arena.entities().create(EntityConfig(5, "avatar"), avatar) == EntityStatus.success);
    NetworkEntityId avatarId;
    assert(ctx.networkEntities().identify(avatar.reference(), avatarId) == NetworkIdentityStatus.success);
    EntityReference[] targets;
    assert(ctx.commands().register(CommandDescriptor("game.jump", null, null, CommandTarget.controlledEntity),
        (ref CommandExecution execution) {
            targets ~= execution.target;
            return CommandResult(CommandStatus.applied);
        }) == CommandStatus.success);

    ParticipantId participant;
    assert(host.connectionOpened(transport, 9, participant) == ParticipantStatus.success);
    host.receive(transport, 9, frameBodyOf(helloFrom("alice", "ok")));
    DomainMembershipPolicy open;
    open.domainIdentifier = "arena";
    open.admissionPermission = "game.play";
    assert(ctx.membership().setPolicy(open) == MembershipStatus.success);
    assert(ctx.membership().admit(participant, "arena") == MembershipStatus.success);

    ProtocolMessage jump;
    jump.type = protocolCommandMessage;
    jump.payload = propMap([
        PropertyMapEntry("domain", propString("arena")),
        PropertyMapEntry("command", propString("game.jump")),
        PropertyMapEntry("networkEntity", propUint(avatarId.value)),
        PropertyMapEntry("sequence", propUint(1)),
    ]);
    host.receive(transport, 9, frameBodyOf(jump));
    ProtocolMessage last = transport.sent[9][$ - 1];
    assert(last.type == protocolCommandResultMessage);
    assert(propMapUint(last.payload, "sequence") == 1);
    assert(propMapUint(last.payload, "status") == CommandStatus.notControlled);

    assert(ctx.entityControl().assignOwner(avatar.reference(), participant) == EntityControlStatus.success);
    jump.payload = propMap([
        PropertyMapEntry("domain", propString("arena")),
        PropertyMapEntry("command", propString("game.jump")),
        PropertyMapEntry("networkEntity", propUint(avatarId.value)),
        PropertyMapEntry("sequence", propUint(2)),
    ]);
    size_t sentBefore = transport.sent[9].length;
    host.receive(transport, 9, frameBodyOf(jump));
    assert(transport.sent[9].length == sentBefore);
    ctx.commands().applyQueued();
    assert(targets == [avatar.reference()]);
    last = transport.sent[9][$ - 1];
    assert(last.type == protocolCommandResultMessage);
    assert(propMapUint(last.payload, "sequence") == 2);
    assert(propMapUint(last.payload, "status") == CommandStatus.applied);
}

// A participant reconnecting within the grace period is welcomed under its earlier identifier, and
// a duplicate login closes the earlier connection with a goodbye.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);
    ctx.participants().setReconnectionPolicy(ParticipantReconnectionPolicy(1_000_000_000));
    auto host = new ProtocolHost(ctx, testIdentity());
    scope (exit) host.close();
    auto transport = new RecordingTransport();
    assert(host.attachTransport(transport) == ProtocolStatus.success);

    ParticipantId first;
    assert(host.connectionOpened(transport, 1, first) == ParticipantStatus.success);
    host.receive(transport, 1, frameBodyOf(helloFrom("alice", "ok")));
    host.connectionClosed(transport, 1, true);
    assert(ctx.participants().awaitingReconnection(first));

    ParticipantId second;
    assert(host.connectionOpened(transport, 2, second) == ParticipantStatus.success);
    assert(second != first);
    host.receive(transport, 2, frameBodyOf(helloFrom("alice", "ok")));
    ProtocolMessage welcome = transport.sent[2][$ - 1];
    assert(welcome.type == protocolWelcomeMessage);
    assert(propMapUint(welcome.payload, "participant") == first.value);
    ParticipantId current;
    assert(ctx.participants().findByConnection(ParticipantConnection(transport.transportIdentifier(), 2),
        current) && current == first);

    ParticipantId third;
    assert(host.connectionOpened(transport, 3, third) == ParticipantStatus.success);
    host.receive(transport, 3, frameBodyOf(helloFrom("alice", "ok")));
    assert(transport.sent[2][$ - 1].type == protocolGoodbyeMessage);
    assert(transport.closed[2] == ParticipantDisconnectReason.duplicateLogin);
    assert(propMapUint(transport.sent[3][$ - 1].payload, "participant") == first.value);
    assert((3 in transport.closed) is null);
}
