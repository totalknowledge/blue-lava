// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.participants_test;

import bluelava.core.authentication;
import bluelava.core.context;
import bluelava.core.module_descriptors : ModuleVersion;
import bluelava.core.participant;
import bluelava.core.persistence_model;
import bluelava.core.protocol;
import bluelava.core.types;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.modules.network.participants;
import bluelava.sulfur.native;

/// In-memory NetworkCapability: the test queues sessions, streams, bytes and datagrams, and the
/// bridge's writes, datagrams, closes and releases are recorded.
private final class FakeNetwork : NetworkCapability
{
    NetworkSession[] pendingSessions;
    NetworkStream[][ulong] pendingStreams;
    ubyte[][ulong] inbound;
    ubyte[][ulong] written;
    ubyte[][][ulong] incomingDatagrams;
    ubyte[][][ulong] sentDatagrams;
    uint[ulong] closedSessions;
    bool[ulong] releasedSessions;
    size_t writeLimit = size_t.max;

    NetworkStatus createEndpoint(const NetworkEndpointConfig, out NetworkEndpoint, out string)
    {
        return NetworkStatus.unsupported;
    }
    NetworkStatus endpointPort(NetworkEndpoint, out ushort) { return NetworkStatus.unsupported; }
    NetworkStatus listeningEndpoint(out NetworkEndpoint) { return NetworkStatus.notFound; }
    NetworkStatus releaseEndpoint(NetworkEndpoint) { return NetworkStatus.success; }
    NetworkStatus connect(NetworkEndpoint, const NetworkPeer, out NetworkSession, out string)
    {
        return NetworkStatus.unsupported;
    }

    /// The service for an endpoint has the endpoint's number, so tests can address both alike.
    NetworkStatus registerService(NetworkEndpoint endpoint, string path, out NetworkService service, out string)
    {
        service = NetworkService(endpoint.value);
        return NetworkStatus.success;
    }
    NetworkStatus releaseService(NetworkService) { return NetworkStatus.success; }

    NetworkStatus accept(NetworkService, out NetworkSession session)
    {
        if (pendingSessions.length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        session = pendingSessions[0];
        pendingSessions = pendingSessions[1 .. $];
        return NetworkStatus.success;
    }

    NetworkStatus sessionInfo(NetworkSession, out NetworkSessionInfo) { return NetworkStatus.success; }

    NetworkStatus closeSession(NetworkSession session, uint code = 0, string reason = null)
    {
        closedSessions[session.value] = code;
        return NetworkStatus.success;
    }

    NetworkStatus releaseSession(NetworkSession session)
    {
        releasedSessions[session.value] = true;
        return NetworkStatus.success;
    }

    NetworkStatus openStream(NetworkSession, NetworkDirection, out NetworkStream)
    {
        return NetworkStatus.unsupported;
    }

    NetworkStatus acceptStream(NetworkSession session, out NetworkStream stream)
    {
        NetworkStream[]* queue = session.value in pendingStreams;
        if (queue is null || (*queue).length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        stream = (*queue)[0];
        *queue = (*queue)[1 .. $];
        return NetworkStatus.success;
    }

    NetworkStatus streamInfo(NetworkStream, out NetworkStreamInfo) { return NetworkStatus.success; }

    NetworkStatus readStream(NetworkStream stream, ubyte[] bytes, out size_t count)
    {
        ubyte[]* queued = stream.value in inbound;
        if (queued is null || (*queued).length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        count = bytes.length < (*queued).length ? bytes.length : (*queued).length;
        bytes[0 .. count] = (*queued)[0 .. count];
        *queued = (*queued)[count .. $];
        return NetworkStatus.success;
    }

    NetworkStatus writeStream(NetworkStream stream, const(ubyte)[] bytes, out size_t count)
    {
        count = bytes.length < writeLimit ? bytes.length : writeLimit;
        if (count == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        written[stream.value] ~= bytes[0 .. count];
        return NetworkStatus.success;
    }

    NetworkStatus finishStream(NetworkStream) { return NetworkStatus.success; }
    NetworkStatus resetStream(NetworkStream, uint) { return NetworkStatus.success; }
    NetworkStatus cancelStream(NetworkStream, uint) { return NetworkStatus.success; }
    NetworkStatus releaseStream(NetworkStream) { return NetworkStatus.success; }

    NetworkStatus maxDatagramPayload(NetworkSession, out size_t size)
    {
        size = 1200;
        return NetworkStatus.success;
    }

    NetworkStatus sendDatagram(NetworkSession session, const(ubyte)[] bytes, uint lifetimeMs = 0)
    {
        sentDatagrams[session.value] ~= bytes.dup;
        return NetworkStatus.success;
    }

    NetworkStatus receiveDatagram(NetworkSession session, ubyte[] bytes, out size_t count)
    {
        ubyte[][]* queue = session.value in incomingDatagrams;
        if (queue is null || (*queue).length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        count = (*queue)[0].length;
        if (count > bytes.length)
        {
            return NetworkStatus.invalidRange;
        }
        bytes[0 .. count] = (*queue)[0][];
        *queue = (*queue)[1 .. $];
        return NetworkStatus.success;
    }

    NetworkStatus discardDatagram(NetworkSession session)
    {
        ubyte[][]* queue = session.value in incomingDatagrams;
        if (queue !is null && (*queue).length != 0)
        {
            *queue = (*queue)[1 .. $];
        }
        return NetworkStatus.success;
    }
}

private final class AcceptingAuthenticator : ParticipantAuthenticator
{
    override string authenticatorIdentifier() const
    {
        return "bluelava.test.network";
    }

    override const(string)[] credentialSchemes() const
    {
        static immutable string[] schemes = ["test"];
        return schemes;
    }

    override AuthenticationResult authenticate(const ParticipantInfo, const ParticipantCredential credential)
    {
        AuthenticationResult result;
        result.outcome = AuthenticationOutcome.accepted;
        result.principal = credential.principal;
        return result;
    }
}

private void emit(EngineContext ctx, NetworkEventKind kind, ulong session = 0, ulong stream = 0,
    ulong endpoint = 1)
{
    NetworkEvent event;
    event.kind = kind;
    event.endpoint = NetworkEndpoint(endpoint);
    if (kind == NetworkEventKind.sessionAvailable)
    {
        event.service = NetworkService(endpoint);
    }
    event.session = NetworkSession(session);
    event.stream = NetworkStream(stream);
    assert(ctx.emitEvent(&networkEventType, &event) == SULFUR_STATUS_SUCCESS);
}

private ProtocolMessage[] decodeAll(const(ubyte)[] bytes)
{
    ProtocolFrameReader reader;
    reader.append(bytes);
    ProtocolMessage[] messages;
    while (true)
    {
        immutable(ubyte)[] frameBody;
        assert(reader.next(frameBody) == ProtocolStatus.success);
        if (frameBody.length == 0)
        {
            return messages;
        }
        ProtocolMessage message;
        assert(decodeProtocolFrame(frameBody, message) == ProtocolStatus.success);
        messages ~= message;
    }
}

// Accepted sessions become remote participants that complete the handshake over their first
// stream, exchange datagrams, and are disconnected when the session closes or fails.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);

    ProtocolIdentity identity;
    identity.gameIdentifier = "bluelava.test.game";
    identity.gameVersion = ModuleVersion(1, 0, 0);
    auto host = new ProtocolHost(ctx, identity);
    scope (exit) host.close();
    assert(host.messages().register(ProtocolMessageType("bluelava.test.position", 1,
        ProtocolDelivery.unreliable)) == ProtocolStatus.success);
    double[] positions;
    assert(host.registerHandler("bluelava.test.position", (ParticipantId, const ref ProtocolMessage message) {
        positions ~= propMapFloat(message.payload, "x");
    }) == ProtocolStatus.success);

    auto network = new FakeNetwork();
    auto bridge = new NetworkParticipantBridge(ctx, network, host, NetworkEndpoint(1), "/game");
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);

    network.pendingSessions = [NetworkSession(10), NetworkSession(20)];
    emit(ctx, NetworkEventKind.sessionAvailable);
    ParticipantId first, second;
    assert(ctx.participants().findByConnection(ParticipantConnection(networkParticipantTransport, 10), first));
    assert(ctx.participants().findByConnection(ParticipantConnection(networkParticipantTransport, 20), second));

    // Sessions on another endpoint are not the bridge's.
    network.pendingSessions = [NetworkSession(30)];
    emit(ctx, NetworkEventKind.sessionAvailable, 0, 0, 2);
    assert(network.pendingSessions.length == 1);

    network.pendingStreams[10] = [NetworkStream(100)];
    emit(ctx, NetworkEventKind.streamAvailable, 10);
    immutable(ubyte)[] hello;
    assert(encodeProtocolFrame(protocolHello(identity,
        ParticipantCredential("test", "alice", null), "Alice"), hello) == ProtocolStatus.success);
    network.inbound[100] = hello[0 .. 7].dup;
    emit(ctx, NetworkEventKind.streamReadable, 10, 100);
    ParticipantInfo info;
    assert(ctx.participants().find(first, info));
    assert(info.state == ParticipantState.connecting);
    network.inbound[100] = hello[7 .. $].dup;
    emit(ctx, NetworkEventKind.streamReadable, 10, 100);
    assert(ctx.participants().find(first, info));
    assert(info.state == ParticipantState.joined);
    assert(info.principal == "alice");
    ProtocolMessage[] replies = decodeAll(network.written[100]);
    assert(replies.length == 1 && replies[0].type == protocolWelcomeMessage);

    // Unreliable messages travel as datagrams in both directions.
    ProtocolMessage position;
    position.type = "bluelava.test.position";
    position.payload = propMap([PropertyMapEntry("x", propFloat(2.5))]);
    assert(host.send(first, position) == ProtocolStatus.success);
    assert(network.sentDatagrams[10].length == 1);
    immutable(ubyte)[] datagram;
    assert(encodeProtocolFrame(position, datagram) == ProtocolStatus.success);
    network.incomingDatagrams[10] = [datagram.dup];
    emit(ctx, NetworkEventKind.datagramAvailable, 10);
    assert(positions == [2.5]);

    // The bridge reports the datagram size so replication keeps unreliable messages within it;
    // reliable frames go on the stream, which sets no limit of its own.
    assert(bridge.frameCapacity(10, ProtocolDelivery.unreliable) == 1200);
    assert(bridge.frameCapacity(10, ProtocolDelivery.reliable) == 0);
    assert(host.frameCapacity(first, ProtocolDelivery.unreliable) == 1200);
    assert(host.frameCapacity(first, ProtocolDelivery.reliable) == 4 + host.frameLimit());

    // Datagrams are received into a buffer sized from the datagram payload, which grows only for a
    // larger datagram that arrives; a datagram over the frame limit is discarded. Receiving does not
    // allocate a buffer of the frame limit's size.
    import core.memory : GC;
    position.payload = propMap([PropertyMapEntry("x", propFloat(3.5)),
        PropertyMapEntry("padding", propBytes(new immutable(ubyte)[](3000)))]);
    immutable(ubyte)[] large;
    assert(encodeProtocolFrame(position, large) == ProtocolStatus.success);
    ubyte[] oversized = new ubyte[host.frameLimit() + 64];
    network.incomingDatagrams[10] = [oversized, large.dup, datagram.dup];
    emit(ctx, NetworkEventKind.datagramAvailable, 10);
    assert(positions == [2.5, 3.5, 2.5]);
    ulong before = GC.allocatedInCurrentThread();
    foreach (round; 0 .. 50)
    {
        network.incomingDatagrams[10] = [datagram.dup];
        emit(ctx, NetworkEventKind.datagramAvailable, 10);
    }
    assert(positions.length == 53);
    assert(GC.allocatedInCurrentThread() - before < host.frameLimit());

    // Reliable frames that cannot be written yet are sent when the stream is writable.
    network.writeLimit = 0;
    ProtocolMessage notice;
    notice.type = protocolGoodbyeMessage;
    notice.payload = propMap(null);
    size_t writtenBefore = network.written[100].length;
    assert(host.send(first, notice) == ProtocolStatus.success);
    assert(network.written[100].length == writtenBefore);
    network.writeLimit = size_t.max;
    emit(ctx, NetworkEventKind.streamWritable, 10, 100);
    assert(network.written[100].length > writtenBefore);

    emit(ctx, NetworkEventKind.sessionClosed, 10);
    assert(ctx.participants().find(first, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.transportClosed);
    assert((10 in network.releasedSessions) !is null);

    emit(ctx, NetworkEventKind.transportError, 20);
    assert(ctx.participants().find(second, info));
    assert(info.disconnectReason == ParticipantDisconnectReason.transportFailed);

    bridge.close();
}

// The authority removing a participant closes its session with the reason as the close code;
// garbage on the control stream is a protocol violation.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);
    ProtocolIdentity identity;
    identity.gameIdentifier = "bluelava.test.game";
    identity.gameVersion = ModuleVersion(1, 0, 0);
    auto host = new ProtocolHost(ctx, identity);
    scope (exit) host.close();
    auto network = new FakeNetwork();
    auto bridge = new NetworkParticipantBridge(ctx, network, host, NetworkEndpoint(1), "/game");
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) bridge.close();

    network.pendingSessions = [NetworkSession(40), NetworkSession(50)];
    emit(ctx, NetworkEventKind.sessionAvailable);
    network.pendingStreams[40] = [NetworkStream(400)];
    network.pendingStreams[50] = [NetworkStream(500)];
    emit(ctx, NetworkEventKind.streamAvailable, 40);
    emit(ctx, NetworkEventKind.streamAvailable, 50);

    immutable(ubyte)[] hello;
    assert(encodeProtocolFrame(protocolHello(identity,
        ParticipantCredential("test", "bob", null), "Bob"), hello) == ProtocolStatus.success);
    network.inbound[400] = hello.dup;
    emit(ctx, NetworkEventKind.streamReadable, 40, 400);
    ParticipantId removed;
    assert(ctx.participants().findByConnection(ParticipantConnection(networkParticipantTransport, 40), removed));
    assert(ctx.participants().beginDisconnect(removed, ParticipantDisconnectReason.removed) ==
        ParticipantStatus.success);
    assert(network.closedSessions[40] == ParticipantDisconnectReason.removed);
    ProtocolMessage[] replies = decodeAll(network.written[400]);
    assert(replies[$ - 1].type == protocolGoodbyeMessage);
    emit(ctx, NetworkEventKind.sessionClosed, 40);
    ParticipantInfo info;
    assert(ctx.participants().find(removed, info));
    assert(info.state == ParticipantState.disconnected);
    assert(info.disconnectReason == ParticipantDisconnectReason.removed);

    ubyte[] garbage = [255, 255, 255, 255, 0, 0];
    network.inbound[500] = garbage;
    emit(ctx, NetworkEventKind.streamReadable, 50, 500);
    assert(network.closedSessions[50] == ParticipantDisconnectReason.protocolViolation);
}

// The authority link is the participant side of the bridge: a client context connects through
// its network, completes the handshake on the stream it opens, exchanges reliable and unreliable
// messages, leaves with a goodbye, and can connect again after a lost connection.
unittest
{
    import bluelava.modules.network.authority_link : NetworkAuthorityLink;
    import bluelava.modules.network.testing : InMemoryNetwork;

    auto server = EngineContext.create();
    assert(server !is null);
    scope (exit) server.destroy();
    auto clientContext = EngineContext.create();
    assert(clientContext !is null);
    scope (exit) clientContext.destroy();
    assert(server.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);
    server.participants().setReconnectionPolicy(ParticipantReconnectionPolicy(60_000_000_000));

    ProtocolIdentity identity;
    identity.gameIdentifier = "bluelava.test.game";
    identity.gameVersion = ModuleVersion(1, 0, 0);
    auto messages = [ProtocolMessageType("bluelava.test.note", 1, ProtocolDelivery.reliable),
        ProtocolMessageType("bluelava.test.position", 1, ProtocolDelivery.unreliable)];
    auto host = new ProtocolHost(server, identity);
    scope (exit) host.close();
    foreach (type; messages)
    {
        assert(host.messages().register(type) == ProtocolStatus.success);
    }
    string[] notes;
    double[] positions;
    assert(host.registerHandler("bluelava.test.note", (ParticipantId, const ref ProtocolMessage message) {
        notes ~= propMapString(message.payload, "text");
    }) == ProtocolStatus.success);
    assert(host.registerHandler("bluelava.test.position", (ParticipantId, const ref ProtocolMessage message) {
        positions ~= propMapFloat(message.payload, "x");
    }) == ProtocolStatus.success);

    auto network = new InMemoryNetwork();
    auto serverNetwork = network.side(server, 4433);
    auto clientNetwork = network.side(clientContext);
    NetworkEndpoint listening;
    assert(serverNetwork.listeningEndpoint(listening) == NetworkStatus.success);
    auto bridge = new NetworkParticipantBridge(server, serverNetwork, host, listening, "/game");
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) bridge.close();

    auto client = new ProtocolClient(identity);
    foreach (type; messages)
    {
        assert(client.messages().register(type) == ProtocolStatus.success);
    }
    string[] received;
    assert(client.registerHandler("bluelava.test.note", (const ref ProtocolMessage message) {
        received ~= propMapString(message.payload, "text");
    }) == ProtocolStatus.success);
    client.setCredential(ParticipantCredential("test", "alice", null), "Alice");
    auto link = new NetworkAuthorityLink(clientContext, clientNetwork, client, NetworkPeer("localhost", 4433));
    scope (exit) link.closeLink();
    string diagnostic;
    assert(link.openLink(diagnostic) == ProtocolStatus.success);
    network.pump();
    assert(client.state() == ProtocolClientState.joined);
    ParticipantId alice = client.participant();
    ParticipantInfo info;
    assert(server.participants().find(alice, info) && info.principal == "alice");

    ProtocolMessage note;
    note.type = "bluelava.test.note";
    note.payload = propMap([PropertyMapEntry("text", propString("hello"))]);
    assert(client.send(note) == ProtocolStatus.success);
    ProtocolMessage position;
    position.type = "bluelava.test.position";
    position.payload = propMap([PropertyMapEntry("x", propFloat(1.5))]);
    assert(client.send(position) == ProtocolStatus.success);
    note.payload = propMap([PropertyMapEntry("text", propString("welcome"))]);
    assert(host.send(alice, note) == ProtocolStatus.success);
    network.pump();
    assert(notes == ["hello"] && positions == [1.5] && received == ["welcome"]);

    // A lost connection closes the client with transportFailed; opening again reclaims the record.
    network.severAll();
    network.pump();
    assert(client.state() == ProtocolClientState.closed);
    assert(client.closeReason() == ParticipantDisconnectReason.transportFailed);
    assert(server.participants().awaitingReconnection(alice));
    assert(link.openLink(diagnostic) == ProtocolStatus.success);
    network.pump();
    assert(client.state() == ProtocolClientState.joined && client.participant() == alice);

    // Leaving sends goodbye, and the authority disconnects the participant for good.
    client.disconnect();
    network.pump();
    assert(server.participants().find(alice, info));
    assert(info.state == ParticipantState.disconnected);
    assert(!server.participants().awaitingReconnection(alice));
    assert(clientNetwork.openSessions() == 0 && serverNetwork.openSessions() == 0);
}

// AD-21: one listening endpoint, two routes with one owner each. The authority bridge accepts only
// sessions requested on its route, a game-defined service only those on its own, a route cannot
// be claimed twice, and a request for a route nobody owns is refused.
unittest
{
    import bluelava.modules.network.authority_link : NetworkAuthorityLink;
    import bluelava.modules.network.testing : InMemoryNetwork;

    auto server = EngineContext.create();
    assert(server !is null);
    scope (exit) server.destroy();
    auto clientContext = EngineContext.create();
    assert(clientContext !is null);
    scope (exit) clientContext.destroy();
    assert(server.participants().registerAuthenticator(new AcceptingAuthenticator()) ==
        ParticipantStatus.success);
    ProtocolIdentity identity;
    identity.gameIdentifier = "bluelava.test.game";
    identity.gameVersion = ModuleVersion(1, 0, 0);
    auto host = new ProtocolHost(server, identity);
    scope (exit) host.close();

    auto network = new InMemoryNetwork();
    auto serverNetwork = network.side(server, 4433);
    auto clientNetwork = network.side(clientContext);
    NetworkEndpoint listening;
    assert(serverNetwork.listeningEndpoint(listening) == NetworkStatus.success);
    auto bridge = new NetworkParticipantBridge(server, serverNetwork, host, listening, "/game");
    assert(bridge.open() == SULFUR_STATUS_SUCCESS);
    scope (exit) bridge.close();

    // The authority's route cannot be taken; another route can.
    NetworkService intruder;
    string diagnostic;
    assert(serverNetwork.registerService(listening, "/game", intruder, diagnostic) == NetworkStatus.invalidArgument);
    assert(diagnostic.length != 0);
    assert(serverNetwork.registerService(listening, "game", intruder, diagnostic) == NetworkStatus.invalidArgument);
    auto second = new NetworkParticipantBridge(server, serverNetwork, new ProtocolHost(server, identity),
        listening, "/game");
    assert(second.open() != SULFUR_STATUS_SUCCESS && second.diagnostic().length != 0);
    NetworkService chat;
    assert(serverNetwork.registerService(listening, "/chat", chat, diagnostic) == NetworkStatus.success);
    scope (exit) cast(void) serverNetwork.releaseService(chat);
    assert(chat != bridge.routeService());

    NetworkEndpoint clientEndpoint;
    assert(clientNetwork.createEndpoint(NetworkEndpointConfig.init, clientEndpoint, diagnostic) ==
        NetworkStatus.success);

    // A session for /chat reaches the chat service only.
    NetworkSession chatClient;
    assert(clientNetwork.connect(clientEndpoint, NetworkPeer("localhost", 4433, "/chat"), chatClient, diagnostic) ==
        NetworkStatus.success);
    network.pump();
    assert(server.participants().participants().length == 0);
    NetworkSession chatSession;
    assert(serverNetwork.accept(chat, chatSession) == NetworkStatus.success && chatSession.value != 0);
    assert(serverNetwork.accept(chat, chatSession) == NetworkStatus.wouldBlock);
    assert(serverNetwork.accept(bridge.routeService(), chatSession) == NetworkStatus.wouldBlock);

    // A session for /game reaches the authority, which handshakes with it.
    auto client = new ProtocolClient(identity);
    client.setCredential(ParticipantCredential("test", "alice", null), "Alice");
    auto link = new NetworkAuthorityLink(clientContext, clientNetwork, client, NetworkPeer("localhost", 4433, "/game"));
    scope (exit) link.closeLink();
    assert(link.openLink(diagnostic) == ProtocolStatus.success);
    network.pump();
    assert(client.state() == ProtocolClientState.joined);
    assert(serverNetwork.accept(chat, chatSession) == NetworkStatus.wouldBlock);

    // A route nobody owns is refused, and so is one whose service was released.
    NetworkSession lost;
    assert(clientNetwork.connect(clientEndpoint, NetworkPeer("localhost", 4433, "/admin"), lost, diagnostic) ==
        NetworkStatus.success);
    network.pump();
    NetworkSessionInfo info;
    assert(clientNetwork.sessionInfo(lost, info) == NetworkStatus.success && info.state == NetworkSessionState.closed);
    assert(serverNetwork.refusedSessions == 1);
    assert(serverNetwork.releaseService(chat) == NetworkStatus.success);
    assert(clientNetwork.connect(clientEndpoint, NetworkPeer("localhost", 4433, "/chat"), lost, diagnostic) ==
        NetworkStatus.success);
    network.pump();
    assert(serverNetwork.refusedSessions == 2);
    assert(serverNetwork.accept(chat, chatSession) == NetworkStatus.notFound);
    assert(client.state() == ProtocolClientState.joined);
}
