// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.testing;

import bluelava.core.context : EngineContext;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.sulfur.native;

/// In-memory network for tests. Each side is the `NetworkCapability` of one engine context. A
/// client side's `connect` reaches the side that listens on the peer's port, and is routed by the
/// peer's path to the service registered for it; a path no service owns is refused. Bytes, datagrams and
/// closures are queued, and `pump()` delivers the resulting network events into each side's
/// context through Sulfur Events, as a real transport's event loop would.
final class InMemoryNetwork
{
    private InMemoryNetworkSide[] sides;
    private ulong nextHandle = 1;

    /// Adds the network of `context`. A non-zero `listenPort` gives it a listening endpoint.
    InMemoryNetworkSide side(EngineContext context, ushort listenPort = 0)
    {
        auto created = new InMemoryNetworkSide(this, context);
        if (listenPort != 0)
        {
            created.listener = NetworkEndpoint(nextHandle++);
            created.listenPort = listenPort;
        }
        sides ~= created;
        return created;
    }

    /// Delivers queued events until none are left.
    void pump()
    {
        bool progress = true;
        while (progress)
        {
            progress = false;
            foreach (side; sides)
            {
                while (side.events.length != 0)
                {
                    NetworkEvent event = side.events[0];
                    side.events = side.events[1 .. $];
                    if (!side.context.isDestroyed())
                    {
                        cast(void) side.context.emitEvent(&networkEventType, &event);
                    }
                    progress = true;
                }
            }
        }
    }

    /// Fails every open session, as a lost connection would.
    void severAll()
    {
        foreach (side; sides)
        {
            foreach (handle, ref session; side.sessions)
            {
                if (!session.closed)
                {
                    session.closed = true;
                    side.queue(NetworkEventKind.transportError, NetworkEndpoint.init, NetworkSession(handle));
                }
            }
        }
    }

    private ulong allocate()
    {
        return nextHandle++;
    }

    private InMemoryNetworkSide listening(ushort port)
    {
        foreach (side; sides)
        {
            if (side.listenPort == port && side.listener.value != 0)
            {
                return side;
            }
        }
        return null;
    }
}

/// One context's view of an `InMemoryNetwork`.
final class InMemoryNetworkSide : NetworkCapability
{
    private static struct Session
    {
        InMemoryNetworkSide peerSide;
        ulong peer;
        bool open;
        bool closed;
        ulong[] incomingStreams;
        ubyte[][] datagrams;
    }

    private static struct Stream
    {
        ulong session;
        InMemoryNetworkSide peerSide;
        ulong peer;
        ubyte[] inbound;
        bool peerFinished;
    }

    private InMemoryNetwork network;
    private EngineContext context;
    private NetworkEndpoint listener;
    private ushort listenPort;
    private ulong[string] servicesByPath;
    private ulong[][ulong] pendingSessions;
    /// Sessions refused because no service owned their path.
    size_t refusedSessions;
    private Session[ulong] sessions;
    private Stream[ulong] streams;
    private bool[ulong] endpoints;
    private NetworkEvent[] events;
    /// Total bytes written to streams and datagrams sent by this side.
    size_t bytesSent;

    private this(InMemoryNetwork owner, EngineContext owningContext)
    {
        network = owner;
        context = owningContext;
    }

    private void queue(NetworkEventKind kind, NetworkEndpoint endpoint, NetworkSession session,
        NetworkStream stream = NetworkStream.init)
    {
        NetworkEvent event;
        event.kind = kind;
        event.endpoint = endpoint;
        event.session = session;
        event.stream = stream;
        events ~= event;
    }

    size_t openSessions() const
    {
        size_t count;
        foreach (ref session; sessions)
        {
            if (!session.closed)
            {
                ++count;
            }
        }
        return count;
    }

    NetworkStatus createEndpoint(const NetworkEndpointConfig, out NetworkEndpoint endpoint, out string)
    {
        endpoint = NetworkEndpoint(network.allocate());
        endpoints[endpoint.value] = true;
        return NetworkStatus.success;
    }

    NetworkStatus endpointPort(NetworkEndpoint endpoint, out ushort port)
    {
        port = endpoint == listener ? listenPort : 0;
        return NetworkStatus.success;
    }

    NetworkStatus listeningEndpoint(out NetworkEndpoint endpoint)
    {
        endpoint = listener;
        return listener.value == 0 ? NetworkStatus.notFound : NetworkStatus.success;
    }

    NetworkStatus releaseEndpoint(NetworkEndpoint endpoint)
    {
        endpoints.remove(endpoint.value);
        return NetworkStatus.success;
    }

    NetworkStatus connect(NetworkEndpoint endpoint, const NetworkPeer peer, out NetworkSession session,
        out string diagnostic)
    {
        if ((endpoint.value in endpoints) is null)
        {
            diagnostic = "unknown endpoint";
            return NetworkStatus.notFound;
        }
        InMemoryNetworkSide server = network.listening(peer.port);
        ulong local = network.allocate();
        session = NetworkSession(local);
        const(ulong)* service = server is null ? null : peer.path in server.servicesByPath;
        if (service is null)
        {
            sessions[local] = Session(null, 0, false, true);
            queue(NetworkEventKind.sessionRejected, endpoint, session);
            if (server !is null)
            {
                ++server.refusedSessions;
                server.queue(NetworkEventKind.sessionRejected, server.listener, NetworkSession.init);
            }
            return NetworkStatus.success;
        }
        ulong remote = network.allocate();
        sessions[local] = Session(server, remote, true);
        server.sessions[remote] = Session(this, local, true);
        server.pendingSessions[*service] ~= remote;
        NetworkEvent available;
        available.kind = NetworkEventKind.sessionAvailable;
        available.endpoint = server.listener;
        available.service = NetworkService(*service);
        server.events ~= available;
        queue(NetworkEventKind.sessionOpened, endpoint, session);
        return NetworkStatus.success;
    }

    NetworkStatus registerService(NetworkEndpoint endpoint, string path, out NetworkService service,
        out string diagnostic)
    {
        if (endpoint.value == 0 || endpoint != listener)
        {
            diagnostic = "the endpoint does not listen";
            return NetworkStatus.invalidArgument;
        }
        if (!validServicePath(path))
        {
            diagnostic = "invalid route";
            return NetworkStatus.invalidArgument;
        }
        if ((path in servicesByPath) !is null)
        {
            diagnostic = "the route " ~ path ~ " is already owned by another service";
            return NetworkStatus.invalidArgument;
        }
        service = NetworkService(network.allocate());
        servicesByPath[path.idup] = service.value;
        pendingSessions[service.value] = null;
        return NetworkStatus.success;
    }

    NetworkStatus releaseService(NetworkService service)
    {
        foreach (path, value; servicesByPath)
        {
            if (value == service.value)
            {
                servicesByPath.remove(path);
                foreach (pending; pendingSessions.get(service.value, null))
                {
                    cast(void) closeSession(NetworkSession(pending), 0, "the route was released");
                }
                pendingSessions.remove(service.value);
                return NetworkStatus.success;
            }
        }
        return NetworkStatus.notFound;
    }

    NetworkStatus accept(NetworkService service, out NetworkSession session)
    {
        ulong[]* pending = service.value in pendingSessions;
        if (pending is null)
        {
            return NetworkStatus.notFound;
        }
        if ((*pending).length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        session = NetworkSession((*pending)[0]);
        *pending = (*pending)[1 .. $];
        return NetworkStatus.success;
    }

    NetworkStatus sessionInfo(NetworkSession session, out NetworkSessionInfo info)
    {
        Session* found = session.value in sessions;
        if (found is null)
        {
            return NetworkStatus.notFound;
        }
        info.state = found.closed ? NetworkSessionState.closed : NetworkSessionState.open;
        return NetworkStatus.success;
    }

    NetworkStatus closeSession(NetworkSession session, uint code = 0, string reason = null)
    {
        Session* found = session.value in sessions;
        if (found is null || found.closed)
        {
            return NetworkStatus.success;
        }
        found.closed = true;
        queue(NetworkEventKind.sessionClosed, NetworkEndpoint.init, session);
        if (found.peerSide !is null)
        {
            if (Session* other = found.peer in found.peerSide.sessions)
            {
                if (!other.closed)
                {
                    other.closed = true;
                    found.peerSide.queue(NetworkEventKind.sessionClosed, NetworkEndpoint.init,
                        NetworkSession(found.peer));
                }
            }
        }
        return NetworkStatus.success;
    }

    NetworkStatus releaseSession(NetworkSession session)
    {
        sessions.remove(session.value);
        return NetworkStatus.success;
    }

    NetworkStatus openStream(NetworkSession session, NetworkDirection, out NetworkStream stream)
    {
        Session* found = session.value in sessions;
        if (found is null || found.closed || found.peerSide is null)
        {
            return NetworkStatus.unavailable;
        }
        ulong local = network.allocate();
        ulong remote = network.allocate();
        streams[local] = Stream(session.value, found.peerSide, remote);
        found.peerSide.streams[remote] = Stream(found.peer, this, local);
        found.peerSide.sessions[found.peer].incomingStreams ~= remote;
        found.peerSide.queue(NetworkEventKind.streamAvailable, NetworkEndpoint.init, NetworkSession(found.peer));
        stream = NetworkStream(local);
        return NetworkStatus.success;
    }

    NetworkStatus acceptStream(NetworkSession session, out NetworkStream stream)
    {
        Session* found = session.value in sessions;
        if (found is null || found.incomingStreams.length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        stream = NetworkStream(found.incomingStreams[0]);
        found.incomingStreams = found.incomingStreams[1 .. $];
        return NetworkStatus.success;
    }

    NetworkStatus streamInfo(NetworkStream, out NetworkStreamInfo) { return NetworkStatus.success; }

    NetworkStatus readStream(NetworkStream stream, ubyte[] bytes, out size_t count)
    {
        Stream* found = stream.value in streams;
        if (found is null)
        {
            return NetworkStatus.notFound;
        }
        if (found.inbound.length == 0)
        {
            return found.peerFinished ? NetworkStatus.success : NetworkStatus.wouldBlock;
        }
        count = bytes.length < found.inbound.length ? bytes.length : found.inbound.length;
        bytes[0 .. count] = found.inbound[0 .. count];
        found.inbound = found.inbound[count .. $];
        return NetworkStatus.success;
    }

    NetworkStatus writeStream(NetworkStream stream, const(ubyte)[] bytes, out size_t count)
    {
        Stream* found = stream.value in streams;
        if (found is null || found.peerSide is null)
        {
            return NetworkStatus.notFound;
        }
        Session* session = found.session in sessions;
        if (session is null || session.closed)
        {
            return NetworkStatus.failed;
        }
        Stream* other = found.peer in found.peerSide.streams;
        if (other is null)
        {
            return NetworkStatus.failed;
        }
        other.inbound ~= bytes;
        count = bytes.length;
        bytesSent += bytes.length;
        found.peerSide.queue(NetworkEventKind.streamReadable, NetworkEndpoint.init,
            NetworkSession(other.session), NetworkStream(found.peer));
        return NetworkStatus.success;
    }

    NetworkStatus finishStream(NetworkStream) { return NetworkStatus.success; }
    NetworkStatus resetStream(NetworkStream, uint) { return NetworkStatus.success; }
    NetworkStatus cancelStream(NetworkStream, uint) { return NetworkStatus.success; }

    NetworkStatus releaseStream(NetworkStream stream)
    {
        streams.remove(stream.value);
        return NetworkStatus.success;
    }

    NetworkStatus maxDatagramPayload(NetworkSession, out size_t size)
    {
        size = 1200;
        return NetworkStatus.success;
    }

    NetworkStatus sendDatagram(NetworkSession session, const(ubyte)[] bytes, uint lifetimeMs = 0)
    {
        Session* found = session.value in sessions;
        if (found is null || found.closed || found.peerSide is null)
        {
            return NetworkStatus.failed;
        }
        if (Session* other = found.peer in found.peerSide.sessions)
        {
            other.datagrams ~= bytes.dup;
            bytesSent += bytes.length;
            found.peerSide.queue(NetworkEventKind.datagramAvailable, NetworkEndpoint.init,
                NetworkSession(found.peer));
        }
        return NetworkStatus.success;
    }

    NetworkStatus receiveDatagram(NetworkSession session, ubyte[] bytes, out size_t count)
    {
        Session* found = session.value in sessions;
        if (found is null || found.datagrams.length == 0)
        {
            return NetworkStatus.wouldBlock;
        }
        if (found.datagrams[0].length > bytes.length)
        {
            count = found.datagrams[0].length;
            return NetworkStatus.invalidRange;
        }
        count = found.datagrams[0].length;
        bytes[0 .. count] = found.datagrams[0][];
        found.datagrams = found.datagrams[1 .. $];
        return NetworkStatus.success;
    }

    NetworkStatus discardDatagram(NetworkSession session)
    {
        Session* found = session.value in sessions;
        if (found !is null && found.datagrams.length != 0)
        {
            found.datagrams = found.datagrams[1 .. $];
        }
        return NetworkStatus.success;
    }
}
