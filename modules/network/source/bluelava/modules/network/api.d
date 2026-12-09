// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.api;

enum networkCapability = "bluelava.network";

struct NetworkEndpoint { ulong value; }
struct NetworkSession { ulong value; }
struct NetworkStream { ulong value; }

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
    NetworkSession session;
    NetworkStream stream;
    NetworkStatus status;
}

/// Owner-thread API. Endpoint release invalidates its sessions and streams, and session release
/// invalidates its streams. Stream I/O may make partial progress. A successful empty read is EOF.
/// Datagram receive preserves the whole message on invalidRange and returns its required capacity.
interface NetworkCapability
{
    NetworkStatus createEndpoint(const NetworkEndpointConfig config, out NetworkEndpoint endpoint,
        out string diagnostic);
    NetworkStatus endpointPort(NetworkEndpoint endpoint, out ushort port);
    NetworkStatus releaseEndpoint(NetworkEndpoint endpoint);

    NetworkStatus connect(NetworkEndpoint endpoint, const NetworkPeer peer, out NetworkSession session,
        out string diagnostic);
    NetworkStatus accept(NetworkEndpoint endpoint, out NetworkSession session);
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
