// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.authority_link;

import bluelava.core.context : EngineContext;
import bluelava.core.participant : ParticipantDisconnectReason;
import bluelava.core.protocol;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind;
import std.stdio : stderr;

private enum size_t readChunkBytes = 16 * 1024;

/// Connects a `ProtocolClient` to a remote authority through `NetworkCapability`: the participant
/// side of `NetworkParticipantBridge`. The link opens its own client endpoint, connects to the
/// peer, opens the stream that carries reliable frames once the session is open, and then lets the
/// protocol client send `hello` with its stored credential. Unreliable frames travel as datagrams
/// when they fit. A closed session is reported as `transportClosed`, and a rejected session, a
/// transport error or a reset stream as `transportFailed`. Opening again after a closure
/// reconnects. Owner-thread only; call `closeLink()` before the network capability shuts down.
final class NetworkAuthorityLink : ProtocolClientTransport, ProtocolClientLink
{
    private EngineContext engine;
    private NetworkCapability network;
    private ProtocolClient client;
    private NetworkPeer peer;
    private string caFile;
    private NetworkEndpoint endpoint;
    private NetworkSession session;
    private NetworkStream control;
    private ProtocolFrameReader reader;
    private ubyte[] unsent;
    private bool closing;
    private bool notified;
    private string lastDiagnostic;
    private sulfur_event_subscription subscription;

    this(EngineContext context, NetworkCapability capability, ProtocolClient protocolClient,
        NetworkPeer authority, string trustedCaFile = null)
    {
        engine = context;
        network = capability;
        client = protocolClient;
        peer = authority;
        caFile = trustedCaFile;
    }

    string linkDiagnostic() const
    {
        return lastDiagnostic;
    }

    bool linkOpening() const
    {
        return session.value != 0 && !notified;
    }

    ProtocolStatus openLink(out string diagnosticText)
    {
        if (session.value != 0)
        {
            diagnosticText = "the link is already connected";
            return ProtocolStatus.invalidArgument;
        }
        if (subscription == 0 && engine.registerEvent(&networkEventType, 0, &onNetworkEvent,
            cast(void*) this, &subscription) != SULFUR_STATUS_SUCCESS)
        {
            diagnosticText = "could not subscribe to network events";
            return ProtocolStatus.transportFailed;
        }
        if (endpoint.value == 0)
        {
            NetworkEndpointConfig config;
            config.bindAddress = peer.host.canFind(':') ? "::" : "0.0.0.0";
            config.caFile = caFile;
            if (network.createEndpoint(config, endpoint, diagnosticText) != NetworkStatus.success)
            {
                endpoint = NetworkEndpoint.init;
                lastDiagnostic = diagnosticText;
                return ProtocolStatus.transportFailed;
            }
        }
        closing = false;
        notified = false;
        unsent = null;
        reader = ProtocolFrameReader(defaultMaximumFrameBytes);
        if (network.connect(endpoint, peer, session, diagnosticText) != NetworkStatus.success)
        {
            session = NetworkSession.init;
            lastDiagnostic = diagnosticText;
            return ProtocolStatus.transportFailed;
        }
        return ProtocolStatus.success;
    }

    void closeLink()
    {
        if (session.value != 0)
        {
            close();
            finish(false, "closed");
        }
        if (endpoint.value != 0)
        {
            cast(void) network.releaseEndpoint(endpoint);
            endpoint = NetworkEndpoint.init;
        }
        if (subscription != 0 && !engine.isDestroyed())
        {
            cast(void) engine.unregisterEvent(subscription);
        }
        subscription = 0;
    }

    override ProtocolStatus send(const(ubyte)[] frame, ProtocolDelivery delivery)
    {
        if (session.value == 0 || closing)
        {
            return ProtocolStatus.notConnected;
        }
        if (delivery == ProtocolDelivery.unreliable)
        {
            size_t largest;
            if (network.maxDatagramPayload(session, largest) == NetworkStatus.success && frame.length <= largest)
            {
                return network.sendDatagram(session, frame) == NetworkStatus.success
                    ? ProtocolStatus.success : ProtocolStatus.transportFailed;
            }
        }
        if (control.value == 0)
        {
            return ProtocolStatus.notConnected;
        }
        unsent ~= frame;
        return flush() ? ProtocolStatus.success : ProtocolStatus.transportFailed;
    }

    override void close()
    {
        if (session.value == 0 || closing)
        {
            return;
        }
        closing = true;
        cast(void) flush();
        cast(void) network.closeSession(session, ParticipantDisconnectReason.requested, "leaving");
    }

    private bool flush()
    {
        while (unsent.length != 0)
        {
            size_t written;
            NetworkStatus status = network.writeStream(control, unsent, written);
            unsent = unsent[written .. $];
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

    private void opened()
    {
        if (network.openStream(session, NetworkDirection.bidirectional, control) != NetworkStatus.success)
        {
            control = NetworkStream.init;
            cast(void) network.closeSession(session, ParticipantDisconnectReason.transportFailed,
                "could not open the control stream");
            finish(true, "could not open the control stream");
            return;
        }
        notified = true;
        cast(void) client.connectionOpened(this);
    }

    private void readControl()
    {
        ubyte[readChunkBytes] buffer;
        while (session.value != 0)
        {
            size_t count;
            NetworkStatus status = network.readStream(control, buffer[], count);
            if (status == NetworkStatus.wouldBlock)
            {
                break;
            }
            if (status != NetworkStatus.success || count == 0)
            {
                close();
                break;
            }
            reader.append(buffer[0 .. count]);
        }
        while (session.value != 0)
        {
            immutable(ubyte)[] frameBody;
            if (reader.next(frameBody) != ProtocolStatus.success)
            {
                close();
                return;
            }
            if (frameBody.length == 0)
            {
                return;
            }
            client.receive(frameBody);
        }
    }

    private void receiveDatagrams()
    {
        ubyte[] buffer = new ubyte[defaultMaximumFrameBytes + 4];
        while (session.value != 0)
        {
            size_t count;
            NetworkStatus status = network.receiveDatagram(session, buffer, count);
            if (status == NetworkStatus.invalidRange)
            {
                cast(void) network.discardDatagram(session);
                continue;
            }
            if (status != NetworkStatus.success)
            {
                return;
            }
            ProtocolFrameReader single = ProtocolFrameReader(defaultMaximumFrameBytes);
            single.append(buffer[0 .. count]);
            immutable(ubyte)[] frameBody;
            if (single.next(frameBody) == ProtocolStatus.success && frameBody.length != 0)
            {
                client.receive(frameBody);
            }
        }
    }

    private void finish(bool failed, string why)
    {
        if (session.value == 0)
        {
            return;
        }
        NetworkSessionInfo info;
        if (network.sessionInfo(session, info) == NetworkStatus.success && info.diagnostic.length != 0)
        {
            why = info.diagnostic;
        }
        lastDiagnostic = why;
        if (control.value != 0)
        {
            cast(void) network.releaseStream(control);
        }
        cast(void) network.releaseSession(session);
        session = NetworkSession.init;
        control = NetworkStream.init;
        unsent = null;
        notified = false;
        client.transportClosed(failed);
    }

    private void deliver(const NetworkEvent event)
    {
        if (session.value == 0 || event.session != session)
        {
            return;
        }
        final switch (event.kind)
        {
        case NetworkEventKind.sessionAvailable:
        case NetworkEventKind.streamAvailable:
        case NetworkEventKind.streamCompleted:
            break;
        case NetworkEventKind.sessionOpened:
            opened();
            break;
        case NetworkEventKind.streamReadable:
            if (event.stream == control)
            {
                readControl();
            }
            break;
        case NetworkEventKind.streamWritable:
            if (event.stream == control)
            {
                cast(void) flush();
            }
            break;
        case NetworkEventKind.streamReset:
            if (event.stream == control)
            {
                finish(true, "the control stream was reset");
            }
            break;
        case NetworkEventKind.datagramAvailable:
            receiveDatagrams();
            break;
        case NetworkEventKind.sessionRejected:
            finish(true, "the authority refused the session");
            break;
        case NetworkEventKind.sessionClosed:
            finish(false, "the session closed");
            break;
        case NetworkEventKind.transportError:
            finish(true, "transport error");
            break;
        }
    }

    private extern(C) static sulfur_event_flow onNetworkEvent(const(void)* payload, void* user)
    {
        try
        {
            (cast(NetworkAuthorityLink) user).deliver(*cast(const(NetworkEvent)*) payload);
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln(networkCapability, ": authority link: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_EVENT_CONTINUE;
    }
}
