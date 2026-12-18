// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.participants;

import bluelava.core.context : EngineContext;
import bluelava.core.participant : ParticipantDisconnectReason, ParticipantId, ParticipantStatus;
import bluelava.core.protocol;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.sulfur.native;
import std.stdio : stderr;

/// Transport identifier the bridge records in `ParticipantConnection.transport`.
enum networkParticipantTransport = networkCapability;

private enum size_t readChunkBytes = 16 * 1024;

private final class BridgedSession
{
    NetworkSession session;
    NetworkStream control;
    ProtocolFrameReader reader;
    ubyte[] unsent;
    /// Receive buffer for datagrams, sized from the largest datagram the session carries.
    ubyte[] datagram;
    bool closing;
}

/// Receives the session's pending datagrams into `buffer`, which starts at the session's largest
/// datagram payload and grows only to fit a datagram that arrives, up to `frameLimit`. Larger
/// datagrams are discarded.
package bool receiveDatagram(NetworkCapability network, NetworkSession session, size_t frameLimit,
    ref ubyte[] buffer, out const(ubyte)[] datagram)
{
    if (buffer.length == 0)
    {
        size_t largest;
        if (network.maxDatagramPayload(session, largest) != NetworkStatus.success || largest == 0)
        {
            largest = 1500;
        }
        buffer = new ubyte[largest < frameLimit ? largest : frameLimit];
    }
    while (true)
    {
        size_t count;
        NetworkStatus status = network.receiveDatagram(session, buffer, count);
        if (status == NetworkStatus.invalidRange)
        {
            if (count > buffer.length && count <= frameLimit)
            {
                buffer.length = count;
                continue;
            }
            cast(void) network.discardDatagram(session);
            continue;
        }
        if (status != NetworkStatus.success)
        {
            return false;
        }
        datagram = buffer[0 .. count];
        return true;
    }
}

/// Serves a `ProtocolHost` on one route of a `NetworkCapability` listening endpoint. The bridge
/// registers itself as that route's service, so it accepts only the sessions requested on its route
/// and never competes with other services on the endpoint (AD-21). Each accepted session
/// becomes a remote participant; the first stream the peer opens carries reliable frames, and
/// datagrams carry unreliable frames. Closed sessions disconnect their participant with reason
/// `transportClosed`, transport errors with `transportFailed`. Owner-thread only; call `close()`
/// before the network capability shuts down.
final class NetworkParticipantBridge : ProtocolTransport, ProtocolTransportLimits
{
    private EngineContext engine;
    private NetworkCapability network;
    private ProtocolHost host;
    private NetworkEndpoint listener;
    private string route;
    private NetworkService service;
    private string lastDiagnostic;
    private BridgedSession[ulong] sessions;
    private sulfur_event_subscription subscription;
    private bool acceptingGameplay = true;

    /// `servicePath` is the route the protocol is served on, such as `/game`.
    this(EngineContext context, NetworkCapability capability, ProtocolHost protocolHost,
        NetworkEndpoint listeningEndpoint, string servicePath)
    {
        engine = context;
        network = capability;
        host = protocolHost;
        listener = listeningEndpoint;
        route = servicePath.idup;
    }

    /// Claims the route, subscribes to network events and attaches the bridge to the protocol
    /// host. When the route cannot be claimed, `diagnostic()` says why.
    sulfur_status open()
    {
        NetworkStatus claimed = network.registerService(listener, route, service, lastDiagnostic);
        if (claimed != NetworkStatus.success)
        {
            if (lastDiagnostic.length == 0)
            {
                lastDiagnostic = "unable to serve the route " ~ route;
            }
            return claimed == NetworkStatus.unsupported ? SULFUR_STATUS_UNSUPPORTED : SULFUR_STATUS_INVALID_ARGUMENT;
        }
        sulfur_status status = engine.registerEvent(&networkEventType, 0, &onNetworkEvent,
            cast(void*) this, &subscription);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            releaseRoute();
            return status;
        }
        if (host.attachTransport(this) != ProtocolStatus.success)
        {
            cast(void) engine.unregisterEvent(subscription);
            subscription = 0;
            releaseRoute();
            lastDiagnostic = "the protocol host already has a network transport";
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Why `open()` failed.
    string diagnostic() const
    {
        return lastDiagnostic;
    }

    /// When false, new gameplay sessions are refused. Sessions already accepted stay open, and
    /// this does not affect any other route on the endpoint.
    void setAcceptingGameplay(bool accepting)
    {
        acceptingGameplay = accepting;
    }

    bool acceptingGameplayConnections() const
    {
        return acceptingGameplay;
    }

    /// The service this bridge owns on the endpoint; empty until `open()` succeeds.
    NetworkService routeService() const
    {
        return service;
    }

    private void releaseRoute()
    {
        if (service.value != 0)
        {
            cast(void) network.releaseService(service);
            service = NetworkService.init;
        }
    }

    /// Closes every bridged session, reports each closure and detaches from the host.
    void close()
    {
        foreach (handle; sessions.keys)
        {
            BridgedSession bridged = sessions[handle];
            cast(void) network.closeSession(bridged.session, ParticipantDisconnectReason.shutdown,
                "server closing");
            finishSession(handle, false);
        }
        host.detachTransport(transportIdentifier());
        releaseRoute();
        if (subscription != 0 && !engine.isDestroyed())
        {
            cast(void) engine.unregisterEvent(subscription);
        }
        subscription = 0;
    }

    override string transportIdentifier() const
    {
        return networkParticipantTransport;
    }

    override ProtocolStatus send(ulong connectionHandle, const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        BridgedSession* bridged = connectionHandle in sessions;
        if (bridged is null || (*bridged).closing)
        {
            return ProtocolStatus.notConnected;
        }
        if (delivery == ProtocolDelivery.unreliable)
        {
            size_t largest;
            if (network.maxDatagramPayload((*bridged).session, largest) == NetworkStatus.success &&
                frame.length <= largest)
            {
                return network.sendDatagram((*bridged).session, frame) == NetworkStatus.success
                    ? ProtocolStatus.success : ProtocolStatus.transportFailed;
            }
        }
        if ((*bridged).control.value == 0)
        {
            return ProtocolStatus.notConnected;
        }
        (*bridged).unsent ~= frame;
        return flush(*bridged) ? ProtocolStatus.success : ProtocolStatus.transportFailed;
    }

    /// Unreliable frames go as one datagram when they fit the session's largest datagram payload;
    /// reliable frames go on the session's stream, which sets no limit of its own.
    override size_t frameCapacity(ulong connectionHandle, ProtocolDelivery delivery)
    {
        BridgedSession* bridged = connectionHandle in sessions;
        size_t largest;
        if (delivery != ProtocolDelivery.unreliable || bridged is null ||
            network.maxDatagramPayload((*bridged).session, largest) != NetworkStatus.success)
        {
            return 0;
        }
        return largest;
    }

    override void close(ulong connectionHandle, ParticipantDisconnectReason reason, string diagnostic)
    {
        BridgedSession* bridged = connectionHandle in sessions;
        if (bridged is null || (*bridged).closing)
        {
            return;
        }
        (*bridged).closing = true;
        cast(void) flush(*bridged);
        cast(void) network.closeSession((*bridged).session, reason, diagnostic);
    }

    private bool flush(BridgedSession bridged)
    {
        while (bridged.unsent.length != 0)
        {
            size_t written;
            NetworkStatus status = network.writeStream(bridged.control, bridged.unsent, written);
            bridged.unsent = bridged.unsent[written .. $];
            if (status == NetworkStatus.wouldBlock || (status == NetworkStatus.success && written == 0))
            {
                return true;
            }
            if (status != NetworkStatus.success)
            {
                return false;
            }
        }
        return true;
    }

    private void acceptSessions()
    {
        while (true)
        {
            NetworkSession session;
            if (network.accept(service, session) != NetworkStatus.success || session.value == 0)
            {
                return;
            }
            if (!acceptingGameplay)
            {
                cast(void) network.closeSession(session, ParticipantDisconnectReason.removed,
                    "admission is closed");
                cast(void) network.releaseSession(session);
                continue;
            }
            auto bridged = new BridgedSession;
            bridged.session = session;
            bridged.reader = ProtocolFrameReader(host.frameLimit());
            sessions[session.value] = bridged;
            ParticipantId participant;
            if (host.connectionOpened(this, session.value, participant) != ParticipantStatus.success)
            {
                sessions.remove(session.value);
                cast(void) network.closeSession(session, ParticipantDisconnectReason.removed,
                    "connection refused");
                cast(void) network.releaseSession(session);
            }
        }
    }

    private void acceptStreams(BridgedSession bridged)
    {
        while (true)
        {
            NetworkStream stream;
            if (network.acceptStream(bridged.session, stream) != NetworkStatus.success || stream.value == 0)
            {
                return;
            }
            if (bridged.control.value == 0)
            {
                bridged.control = stream;
                readControl(bridged);
            }
            else
            {
                cast(void) network.resetStream(stream, ParticipantDisconnectReason.protocolViolation);
                cast(void) network.releaseStream(stream);
            }
        }
    }

    private void readControl(BridgedSession bridged)
    {
        ubyte[readChunkBytes] buffer;
        while (!bridged.closing)
        {
            size_t count;
            NetworkStatus status = network.readStream(bridged.control, buffer[], count);
            if (status == NetworkStatus.wouldBlock)
            {
                break;
            }
            if (status != NetworkStatus.success || count == 0)
            {
                // End of the control stream ends the participant's connection.
                close(bridged.session.value, ParticipantDisconnectReason.transportClosed, "stream ended");
                break;
            }
            bridged.reader.append(buffer[0 .. count]);
        }
        deliverFrames(bridged);
    }

    private void deliverFrames(BridgedSession bridged)
    {
        while (true)
        {
            immutable(ubyte)[] frameBody;
            if (bridged.reader.next(frameBody) != ProtocolStatus.success)
            {
                close(bridged.session.value, ParticipantDisconnectReason.protocolViolation,
                    "frame too large");
                return;
            }
            if (frameBody.length == 0 || (bridged.session.value in sessions) is null)
            {
                return;
            }
            host.receive(this, bridged.session.value, frameBody);
        }
    }

    private void receiveDatagrams(BridgedSession bridged)
    {
        while ((bridged.session.value in sessions) !is null)
        {
            const(ubyte)[] datagram;
            if (!receiveDatagram(network, bridged.session, host.frameLimit() + 4, bridged.datagram, datagram))
            {
                return;
            }
            ProtocolFrameReader single = ProtocolFrameReader(host.frameLimit());
            single.append(datagram);
            immutable(ubyte)[] frameBody;
            if (single.next(frameBody) == ProtocolStatus.success && frameBody.length != 0)
            {
                host.receive(this, bridged.session.value, frameBody);
            }
        }
    }

    private void finishSession(ulong handle, bool failed)
    {
        BridgedSession* bridged = handle in sessions;
        if (bridged is null)
        {
            return;
        }
        NetworkSession session = (*bridged).session;
        sessions.remove(handle);
        host.connectionClosed(this, handle, failed);
        cast(void) network.releaseSession(session);
    }

    private void deliver(const NetworkEvent event)
    {
        if (event.kind == NetworkEventKind.sessionAvailable)
        {
            if (service.value != 0 && event.service == service)
            {
                acceptSessions();
            }
            return;
        }
        BridgedSession* bridged = event.session.value in sessions;
        if (bridged is null)
        {
            return;
        }
        final switch (event.kind)
        {
        case NetworkEventKind.sessionOpened:
        case NetworkEventKind.sessionAvailable:
        case NetworkEventKind.sessionRejected:
        case NetworkEventKind.streamCompleted:
            break;
        case NetworkEventKind.streamAvailable:
            acceptStreams(*bridged);
            break;
        case NetworkEventKind.streamReadable:
            if (event.stream == (*bridged).control)
            {
                readControl(*bridged);
            }
            break;
        case NetworkEventKind.streamWritable:
            if (event.stream == (*bridged).control)
            {
                cast(void) flush(*bridged);
            }
            break;
        case NetworkEventKind.streamReset:
            if (event.stream == (*bridged).control)
            {
                finishSession(event.session.value, true);
            }
            break;
        case NetworkEventKind.datagramAvailable:
            receiveDatagrams(*bridged);
            break;
        case NetworkEventKind.sessionClosed:
            finishSession(event.session.value, false);
            break;
        case NetworkEventKind.transportError:
            finishSession(event.session.value, true);
            break;
        }
    }

    private extern(C) static sulfur_event_flow onNetworkEvent(const(void)* payload, void* user)
    {
        try
        {
            (cast(NetworkParticipantBridge) user).deliver(*cast(const(NetworkEvent)*) payload);
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln(networkParticipantTransport, ": participant bridge: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_EVENT_CONTINUE;
    }
}
