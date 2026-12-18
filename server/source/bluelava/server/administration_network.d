// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.server.administration_network;

import bluelava.core.context : EngineContext;
import bluelava.core.module_registry : ModuleActivationFailure, ModuleActivationStatus;
import bluelava.core.protocol : ProtocolFrameReader, ProtocolStatus, defaultMaximumFrameBytes;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.modules.network.participants : NetworkParticipantBridge;
import bluelava.server.administration : AdministrationService, administrationListen, administrationRoute;
import bluelava.sulfur.native;
import std.conv : ConvException, to;
import std.stdio : stderr;
import std.string : lastIndexOf;

private enum size_t readChunkBytes = 16 * 1024;

private final class AdminSession
{
    NetworkSession session;
    NetworkStream control;
    ProtocolFrameReader reader;
    ubyte[] unsent;
    bool closing;
}

/// Serves administration on one route of a listening endpoint. It does not create gameplay
/// participants. The route is claimed before game scripts start, so they cannot take it (AD-21).
final class AdminNetworkBridge
{
    private EngineContext engine;
    private NetworkCapability network;
    private AdministrationService service;
    private NetworkEndpoint listener;
    private string route;
    private NetworkService registered;
    private string lastDiagnostic;
    private AdminSession[ulong] sessions;
    private sulfur_event_subscription subscription;
    private bool opened;

    this(EngineContext context, NetworkCapability capability, AdministrationService administration,
        NetworkEndpoint listeningEndpoint, string servicePath)
    {
        engine = context;
        network = capability;
        service = administration;
        listener = listeningEndpoint;
        route = servicePath.idup;
    }

    string diagnostic() const
    {
        return lastDiagnostic;
    }

    NetworkService routeService() const
    {
        return registered;
    }

    sulfur_status open()
    {
        if (opened)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        NetworkStatus claimed = network.registerService(listener, route, registered, lastDiagnostic);
        if (claimed != NetworkStatus.success)
        {
            if (lastDiagnostic.length == 0)
            {
                lastDiagnostic = "unable to serve the administration route " ~ route;
            }
            return claimed == NetworkStatus.unsupported ? SULFUR_STATUS_UNSUPPORTED :
                SULFUR_STATUS_INVALID_ARGUMENT;
        }
        service.bindTransport(&sendFrame, &closeConnection);
        sulfur_status status = engine.registerEvent(&networkEventType, 0, &onNetworkEvent,
            cast(void*) this, &subscription);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            releaseRoute();
            return status;
        }
        status = service.install();
        if (status != SULFUR_STATUS_SUCCESS)
        {
            cast(void) engine.unregisterEvent(subscription);
            subscription = 0;
            releaseRoute();
            lastDiagnostic = "unable to install the administration hook";
            return status;
        }
        opened = true;
        return SULFUR_STATUS_SUCCESS;
    }

    void close()
    {
        foreach (handle; sessions.keys)
        {
            finish(handle, "server closing");
        }
        if (subscription != 0 && engine !is null && !engine.isDestroyed())
        {
            cast(void) engine.unregisterEvent(subscription);
        }
        subscription = 0;
        releaseRoute();
        opened = false;
    }

    private void releaseRoute()
    {
        if (registered.value != 0)
        {
            cast(void) network.releaseService(registered);
            registered = NetworkService.init;
        }
    }

    private void sendFrame(ulong connection, immutable(ubyte)[] frame)
    {
        AdminSession* session = connection in sessions;
        if (session is null || (*session).closing)
        {
            return;
        }
        (*session).unsent ~= frame;
        cast(void) flush(*session);
    }

    private void closeConnection(ulong connection, string diagnostic)
    {
        finish(connection, diagnostic);
    }

    private bool flush(AdminSession session)
    {
        if (session.control.value == 0)
        {
            return true;
        }
        while (session.unsent.length != 0)
        {
            size_t written;
            NetworkStatus status = network.writeStream(session.control, session.unsent, written);
            session.unsent = session.unsent[written .. $];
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
            if (network.accept(registered, session) != NetworkStatus.success || session.value == 0)
            {
                return;
            }
            auto bridged = new AdminSession();
            bridged.session = session;
            bridged.reader = ProtocolFrameReader(defaultMaximumFrameBytes);
            sessions[session.value] = bridged;
            service.connectionOpened(session.value);
        }
    }

    private void acceptStreams(AdminSession session)
    {
        while (true)
        {
            NetworkStream stream;
            if (network.acceptStream(session.session, stream) != NetworkStatus.success || stream.value == 0)
            {
                return;
            }
            if (session.control.value == 0)
            {
                session.control = stream;
                readControl(session);
                cast(void) flush(session);
            }
            else
            {
                cast(void) network.resetStream(stream, 1);
                cast(void) network.releaseStream(stream);
            }
        }
    }

    private void readControl(AdminSession session)
    {
        ubyte[readChunkBytes] buffer;
        while (!session.closing)
        {
            size_t count;
            NetworkStatus status = network.readStream(session.control, buffer[], count);
            if (status == NetworkStatus.wouldBlock)
            {
                break;
            }
            if (status != NetworkStatus.success || count == 0)
            {
                finish(session.session.value, "stream ended");
                return;
            }
            session.reader.append(buffer[0 .. count]);
        }
        while ((session.session.value in sessions) !is null && !session.closing)
        {
            immutable(ubyte)[] frameBody;
            if (session.reader.next(frameBody) != ProtocolStatus.success)
            {
                finish(session.session.value, "frame too large");
                return;
            }
            if (frameBody.length == 0)
            {
                return;
            }
            service.receive(session.session.value, frameBody);
        }
    }

    private void finish(ulong handle, string diagnostic)
    {
        AdminSession* session = handle in sessions;
        if (session is null)
        {
            return;
        }
        if (!(*session).closing)
        {
            (*session).closing = true;
            cast(void) flush(*session);
            cast(void) network.closeSession((*session).session, 0, diagnostic);
        }
        sessions.remove(handle);
        service.connectionClosed(handle);
        cast(void) network.releaseSession(NetworkSession(handle));
    }

    private void deliver(const NetworkEvent event)
    {
        if (event.kind == NetworkEventKind.sessionAvailable)
        {
            if (registered.value != 0 && event.service == registered)
            {
                acceptSessions();
            }
            return;
        }
        AdminSession* session = event.session.value in sessions;
        if (session is null)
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
            acceptStreams(*session);
            break;
        case NetworkEventKind.streamReadable:
            if (event.stream == (*session).control)
            {
                readControl(*session);
            }
            break;
        case NetworkEventKind.streamWritable:
            if (event.stream == (*session).control)
            {
                cast(void) flush(*session);
            }
            break;
        case NetworkEventKind.datagramAvailable:
            cast(void) network.discardDatagram(event.session);
            break;
        case NetworkEventKind.streamReset:
        case NetworkEventKind.sessionClosed:
        case NetworkEventKind.transportError:
            finish(event.session.value, event.kind == NetworkEventKind.transportError ?
                "transport error" : "session closed");
            break;
        }
    }

    private extern(C) static sulfur_event_flow onNetworkEvent(const(void)* payload, void* user)
    {
        try
        {
            (cast(AdminNetworkBridge) user).deliver(*cast(const(NetworkEvent)*) payload);
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava.admin: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

/// Claims the administration route. A separate listening endpoint is created when deployment
/// configuration sets one, which real WebTransport needs for a second route.
bool serveAdministration(EngineContext context, NetworkParticipantBridge gameplay,
    string certificateFile, string privateKeyFile, ulong configuredTickNanoseconds,
    void delegate() shutdown, out AdministrationService service, out AdminNetworkBridge bridge,
    out string error)
{
    string route = administrationRoute(context);
    if (!validServicePath(route))
    {
        error = "administration route '" ~ route ~ "' is not a valid service path.";
        return false;
    }
    ModuleActivationFailure failure;
    if (context.modules().capabilityProvider(networkCapability) is null &&
        context.modules().activateCapabilities([networkCapability], failure) != ModuleActivationStatus.success)
    {
        error = "unable to activate " ~ networkCapability ~ ": " ~ failure.describe();
        return false;
    }
    auto network = cast(NetworkCapability) context.modules().capabilityProvider(networkCapability);
    if (network is null)
    {
        error = "administration requires an active " ~ networkCapability ~ " provider.";
        return false;
    }
    service = new AdministrationService(context);
    service.setConfiguredTickNanoseconds(configuredTickNanoseconds);
    service.bindShutdown(shutdown);
    if (gameplay !is null)
    {
        service.bindGameplayAdmission(
            () => gameplay.acceptingGameplayConnections(),
            (bool open) { gameplay.setAcceptingGameplay(open); });
    }
    string listen = administrationListen(context);
    NetworkEndpoint endpoint;
    if (listen.length != 0)
    {
        string host;
        ushort port;
        if (!parseListen(listen, host, port, error))
        {
            return false;
        }
        if (certificateFile.length == 0 || privateKeyFile.length == 0)
        {
            error = "administration listen requires a TLS certificate and private key.";
            return false;
        }
        NetworkEndpointConfig config;
        config.bindAddress = host;
        config.port = port;
        config.serverPath = route;
        config.certificateFile = certificateFile;
        config.privateKeyFile = privateKeyFile;
        string diagnostic;
        if (network.createEndpoint(config, endpoint, diagnostic) != NetworkStatus.success)
        {
            error = diagnostic.length != 0 ? diagnostic : "unable to listen for administration.";
            return false;
        }
    }
    else if (network.listeningEndpoint(endpoint) != NetworkStatus.success)
    {
        error = "administration has no listening endpoint. Set " ~
            "bluelava.server.admin.listen to a HOST:PORT.";
        return false;
    }
    bridge = new AdminNetworkBridge(context, network, service, endpoint, route);
    sulfur_status status = bridge.open();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        string why = bridge.diagnostic();
        bridge = null;
        error = "unable to serve administration on " ~ route ~ ": " ~
            (why.length != 0 ? why : sulfur_status_string(status).to!string) ~ ".";
        if (status == SULFUR_STATUS_UNSUPPORTED)
        {
            error ~= " Set bluelava.server.admin.listen to a separate HOST:PORT.";
        }
        return false;
    }
    return true;
}

private bool parseListen(string value, out string host, out ushort port, out string error)
{
    auto colon = value.lastIndexOf(':');
    if (colon <= 0 || colon >= value.length - 1)
    {
        error = "administration listen address must look like HOST:PORT.";
        return false;
    }
    host = value[0 .. colon];
    try
    {
        port = value[colon + 1 .. $].to!ushort;
    }
    catch (ConvException)
    {
        error = "administration listen address must look like HOST:PORT.";
        return false;
    }
    if (port == 0)
    {
        error = "administration listen address must look like HOST:PORT.";
        return false;
    }
    return true;
}
