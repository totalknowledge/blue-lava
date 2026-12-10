// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.api;

enum networkCapability = "bluelava.network";

struct NetworkEndpoint { ulong value; }
struct NetworkSession { ulong value; }
struct NetworkStream { ulong value; }
/// A service registered on a listening endpoint: the one owner of the sessions requested on its
/// route (AD-21).
struct NetworkService { ulong value; }

/// Whether `path` can name a service route: it begins with '/', is at most 512 bytes, and has no
/// whitespace, query, fragment or NUL.
bool validServicePath(const(char)[] path)
{
    import std.algorithm.searching : canFind;

    return path.length != 0 && path.length <= 512 && path[0] == '/' &&
        !path.canFind!(c => " \r\n\t#?\0".canFind(c));
}

enum NetworkStatus
{
    success,
    wouldBlock,
    invalidArgument,
    invalidRange,
    notFound,
    unavailable,
    unsupported,
    failed,
}

enum NetworkSessionState { connecting, open, closing, closed, failed }
enum NetworkDirection { bidirectional, unidirectional }
enum NetworkStreamState { unavailable, open, finished, reset, cancelled, failed, sessionClosed }

struct NetworkSessionInfo
{
    NetworkSessionState state;
    uint closeCode;
    string closeReason;
    string diagnostic;
}

struct NetworkStreamInfo
{
    NetworkDirection direction;
    bool incoming;
    NetworkStreamState send, receive;
    uint sendError, receiveError;
}

struct NetworkLimits
{
    uint maxStreams;
    size_t streamSendBytes, streamReceiveBytes;
    size_t sessionBytes, endpointBytes;
    uint incomingDatagrams, outgoingDatagrams;
    uint connectTimeoutMs, idleTimeoutMs, shutdownTimeoutMs;
}

struct NetworkEndpointConfig
{
    string bindAddress;
    ushort port;
    uint maxSessions = 32;
    string caFile;
    string serverPath;
    string certificateFile;
    string privateKeyFile;
    string allowedOrigin;
    bool allowNativeClients = true;
    NetworkLimits limits;
}

struct NetworkPeer
{
    string host;
    ushort port;
    string path = "/game";
}

struct NetworkHostOptions
{
    NetworkEndpointConfig listener;
    NetworkPeer peer;
    string clientCaFile;
}

enum NetworkEventKind
{
    sessionOpened, sessionAvailable, sessionRejected, streamAvailable, streamReadable,
    streamWritable, streamCompleted, streamReset, datagramAvailable, sessionClosed, transportError,
}

struct NetworkEvent
{
    NetworkEventKind kind;
    NetworkEndpoint endpoint;
    /// For `sessionAvailable` on a listening endpoint: the service the session was routed to.
    /// Only that service's owner accepts it.
    NetworkService service;
    NetworkSession session;
    NetworkStream stream;
    NetworkStatus status;
}

/// Owner-thread API. Endpoint release invalidates its sessions, streams and services, and session
/// release invalidates its streams.
///
/// Incoming sessions are never accepted from an endpoint directly. Each route of a listening
/// endpoint has one owner, which registers a service for it and accepts only the sessions routed to
/// that service. A request for a route no service owns is refused. A provider that cannot route by
/// request path refuses services for any route but the endpoint's configured one; another service
/// then needs its own endpoint. Stream I/O may make partial progress. A successful empty read is EOF.
/// Datagram receive preserves the whole message on invalidRange and returns its required capacity.
interface NetworkCapability
{
    NetworkStatus createEndpoint(const NetworkEndpointConfig config, out NetworkEndpoint endpoint,
        out string diagnostic);
    NetworkStatus endpointPort(NetworkEndpoint endpoint, out ushort port);
    /// The listening endpoint the host configured (`NetworkHostOptions.listener`), if any.
    NetworkStatus listeningEndpoint(out NetworkEndpoint endpoint);
    NetworkStatus releaseEndpoint(NetworkEndpoint endpoint);

    NetworkStatus connect(NetworkEndpoint endpoint, const NetworkPeer peer, out NetworkSession session,
        out string diagnostic);
    /// Claims `path` on the listening `endpoint`. Fails with `invalidArgument` when the route is
    /// invalid or already owned, and with `unsupported` when the provider cannot route it on this
    /// endpoint.
    NetworkStatus registerService(NetworkEndpoint endpoint, string path, out NetworkService service,
        out string diagnostic);
    /// Gives up the route. Sessions already accepted stay open; pending ones are refused.
    NetworkStatus releaseService(NetworkService service);
    /// Accepts the next session routed to `service`; `wouldBlock` when there is none.
    NetworkStatus accept(NetworkService service, out NetworkSession session);
    NetworkStatus sessionInfo(NetworkSession session, out NetworkSessionInfo info);
    NetworkStatus closeSession(NetworkSession session, uint code = 0, string reason = null);
    NetworkStatus releaseSession(NetworkSession session);

    NetworkStatus openStream(NetworkSession session, NetworkDirection direction, out NetworkStream stream);
    NetworkStatus acceptStream(NetworkSession session, out NetworkStream stream);
    NetworkStatus streamInfo(NetworkStream stream, out NetworkStreamInfo info);
    NetworkStatus readStream(NetworkStream stream, ubyte[] bytes, out size_t count);
    NetworkStatus writeStream(NetworkStream stream, const(ubyte)[] bytes, out size_t count);
    NetworkStatus finishStream(NetworkStream stream);
    NetworkStatus resetStream(NetworkStream stream, uint code);
    NetworkStatus cancelStream(NetworkStream stream, uint code);
    NetworkStatus releaseStream(NetworkStream stream);

    NetworkStatus maxDatagramPayload(NetworkSession session, out size_t size);
    NetworkStatus sendDatagram(NetworkSession session, const(ubyte)[] bytes, uint lifetimeMs = 0);
    NetworkStatus receiveDatagram(NetworkSession session, ubyte[] bytes, out size_t count);
    NetworkStatus discardDatagram(NetworkSession session);
}
