// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.webtransport;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig, ScriptApiSurface;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.modules.network.script : NetworkScript;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurWebTransportModuleIdentifier = "bluelava.network.webtransport";

ModuleDescriptor sulfurWebTransportModuleDescriptor(EngineContext context, NetworkHostOptions options = NetworkHostOptions.init)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurWebTransportModuleIdentifier;
    descriptor.displayName = "Sulfur WebTransport";
    descriptor.description = "WebTransport endpoints, sessions, streams, and datagrams on the Sulfur Runtime.";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = [networkCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new WebTransportModule(context, options);
    return descriptor;
}

private final class Endpoint
{
    sulfur_webtransport_endpoint* native;
    NetworkEndpoint handle;
    /// The route Sulfur serves on this endpoint; empty for client endpoints.
    string path;
    /// The service that owns `path`, if one is registered.
    NetworkService service;
    Session[ulong] sessionsByNativeId;
}

private final class Session
{
    sulfur_webtransport_session* native;
    Endpoint endpoint;
    NetworkSession handle;
    ulong nativeId;
    Stream[ulong] streamsByNativeId;
}

private final class Stream
{
    sulfur_webtransport_stream* native;
    Session session;
    NetworkStream handle;
    ulong nativeId;
}

private final class WebTransportModule : EngineModule, ModuleLifecycle, NetworkCapability, ScriptBindingProvider
{
    private EngineContext engine;
    private NetworkHostOptions hostOptions;
    private sulfur_event_subscription subscription;
    private Endpoint[ulong] endpoints;
    private Session[ulong] sessions;
    private Stream[ulong] streams;
    private Endpoint[ulong] services;
    private NetworkEndpoint listener, client;
    private ulong nextHandle = 1;

    this(EngineContext engine, NetworkHostOptions options)
    {
        this.engine = engine;
        hostOptions = options;
    }

    bool initializeModule() { return true; }
    bool executeModule(ulong deltaNanoseconds) { return true; }
    void destroyModule() {}

    bool startModule()
    {
        auto status = engine.registerEvent(&sulfur_webtransport_event_type,
            0, &onTransportEvent, cast(void*) this, &subscription);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            stderr.writeln(sulfurWebTransportModuleIdentifier, ": could not subscribe to transport events: ",
                sulfur_status_string(status).fromStringz);
            return false;
        }
        if (hostOptions.listener.serverPath.length != 0)
        {
            string diagnostic;
            auto result = createEndpoint(hostOptions.listener, listener, diagnostic);
            if (result != NetworkStatus.success)
            {
                stderr.writeln(sulfurWebTransportModuleIdentifier, ": ", diagnostic);
                shutdownModule();
                return false;
            }
        }
        return true;
    }

    void shutdownModule()
    {
        if (subscription == 0)
        {
            return;
        }
        auto status = engine.unregisterEvent(subscription);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            stderr.writeln(sulfurWebTransportModuleIdentifier, ": could not unsubscribe from transport events: ",
                sulfur_status_string(status).fromStringz);
        }
        foreach (endpoint; endpoints.byValue)
        {
            sulfur_webtransport_endpoint_destroy(endpoint.native);
        }
        subscription = 0;
        endpoints = null;
        sessions = null;
        streams = null;
        services = null;
        listener = NetworkEndpoint.init;
        client = NetworkEndpoint.init;
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        if (!config.surfaceEnabled(ScriptApiSurface.network))
        {
            return ScriptBindings.init;
        }
        auto script = new NetworkScript(this, () => listener, hostOptions.listener.serverPath, &connectConfiguredPeer);
        return script.bindings();
    }

    private NetworkStatus connectConfiguredPeer(out NetworkSession session, out string diagnostic)
    {
        if (hostOptions.peer.host.length == 0)
        {
            diagnostic = "no WebTransport peer is configured by the host";
            return NetworkStatus.unavailable;
        }
        if (client.value == 0)
        {
            NetworkEndpointConfig config;
            config.bindAddress = hostOptions.peer.host.canFind(':') ? "::" : "0.0.0.0";
            config.caFile = hostOptions.clientCaFile;
            auto status = createEndpoint(config, client, diagnostic);
            if (status != NetworkStatus.success)
            {
                return status;
            }
        }
        return connect(client, hostOptions.peer, session, diagnostic);
    }

    NetworkStatus listeningEndpoint(out NetworkEndpoint endpoint)
    {
        endpoint = listener;
        return listener.value == 0 ? NetworkStatus.notFound : NetworkStatus.success;
    }

    NetworkStatus createEndpoint(const NetworkEndpointConfig config, out NetworkEndpoint handle,
        out string diagnostic)
    {
        if (!available())
        {
            return NetworkStatus.unavailable;
        }
        foreach (value; [config.bindAddress, config.caFile, config.serverPath, config.certificateFile,
            config.privateKeyFile, config.allowedOrigin])
        {
            if (value.canFind('\0'))
            {
                diagnostic = "endpoint configuration contains an embedded NUL";
                return NetworkStatus.invalidArgument;
            }
        }
        sulfur_webtransport_configuration native;
        native.bind_address = optionalCString(config.bindAddress);
        native.port = config.port;
        native.max_sessions = config.maxSessions;
        native.ca_file = optionalCString(config.caFile);
        native.server_path = optionalCString(config.serverPath);
        native.certificate_file = optionalCString(config.certificateFile);
        native.private_key_file = optionalCString(config.privateKeyFile);
        native.allowed_origin = optionalCString(config.allowedOrigin);
        native.allow_native_clients = config.allowNativeClients;
        const limits = config.limits;
        sulfur_webtransport_options options;
        options.limits = sulfur_webtransport_limits(limits.maxStreams, limits.streamSendBytes,
            limits.streamReceiveBytes, limits.sessionBytes, limits.endpointBytes, limits.incomingDatagrams,
            limits.outgoingDatagrams, limits.connectTimeoutMs, limits.idleTimeoutMs, limits.shutdownTimeoutMs);
        sulfur_webtransport_diagnostic detail;
        auto endpoint = new Endpoint;
        auto status = sulfur_webtransport_endpoint_create_with_options(&native, &options, &endpoint.native, &detail);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            diagnostic = detail.message[].ptr.fromStringz.idup;
            return mapStatus(status);
        }
        status = sulfur_webtransport_endpoint_attach(endpoint.native, engine.eventLoop());
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_webtransport_endpoint_destroy(endpoint.native);
            diagnostic = "could not attach WebTransport to the Sulfur Runtime: " ~
                sulfur_status_string(status).fromStringz.idup;
            return mapStatus(status);
        }
        endpoint.handle = NetworkEndpoint(sulfur_webtransport_endpoint_id(endpoint.native));
        endpoint.path = config.serverPath.idup;
        endpoints[endpoint.handle.value] = endpoint;
        handle = endpoint.handle;
        return NetworkStatus.success;
    }

    NetworkStatus endpointPort(NetworkEndpoint handle, out ushort port)
    {
        auto endpoint = findEndpoint(handle);
        if (endpoint is null)
        {
            return NetworkStatus.notFound;
        }
        port = sulfur_webtransport_endpoint_port(endpoint.native);
        return NetworkStatus.success;
    }

    NetworkStatus releaseEndpoint(NetworkEndpoint handle)
    {
        auto endpoint = findEndpoint(handle);
        if (endpoint is null)
        {
            return NetworkStatus.notFound;
        }
        foreach (session; endpoint.sessionsByNativeId.byValue)
        {
            foreach (stream; session.streamsByNativeId.byValue)
            {
                streams.remove(stream.handle.value);
            }
            sessions.remove(session.handle.value);
        }
        if (endpoint.service.value != 0)
        {
            services.remove(endpoint.service.value);
        }
        sulfur_webtransport_endpoint_destroy(endpoint.native);
        endpoints.remove(handle.value);
        if (client == handle)
        {
            client = NetworkEndpoint.init;
        }
        if (listener == handle)
        {
            listener = NetworkEndpoint.init;
        }
        return NetworkStatus.success;
    }

    NetworkStatus connect(NetworkEndpoint handle, const NetworkPeer peer, out NetworkSession session,
        out string diagnostic)
    {
        auto endpoint = findEndpoint(handle);
        if (endpoint is null)
        {
            return NetworkStatus.notFound;
        }
        if (peer.host.canFind('\0') || peer.path.canFind('\0'))
        {
            return NetworkStatus.invalidArgument;
        }
        sulfur_webtransport_session* native;
        sulfur_webtransport_diagnostic detail;
        auto status = sulfur_webtransport_connect(endpoint.native, peer.host.toStringz, peer.port,
            peer.path.toStringz, &native, &detail);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            diagnostic = detail.message[].ptr.fromStringz.idup;
            return mapStatus(status);
        }
        session = adoptSession(endpoint, native);
        return NetworkStatus.success;
    }

    // Sulfur serves one route per endpoint and does not report a session's request path, so a
    // service can only own the endpoint's configured route (external request 006).
    NetworkStatus registerService(NetworkEndpoint handle, string path, out NetworkService service,
        out string diagnostic)
    {
        auto endpoint = findEndpoint(handle);
        if (endpoint is null)
        {
            return NetworkStatus.notFound;
        }
        if (endpoint.path.length == 0)
        {
            diagnostic = "the endpoint does not listen";
            return NetworkStatus.invalidArgument;
        }
        if (!validServicePath(path))
        {
            diagnostic = "a service route must begin with '/' and contain no whitespace, query or fragment";
            return NetworkStatus.invalidArgument;
        }
        if (path != endpoint.path)
        {
            diagnostic = "this WebTransport endpoint serves only " ~ endpoint.path ~
                "; serve " ~ path ~ " on its own endpoint";
            return NetworkStatus.unsupported;
        }
        if (endpoint.service.value != 0)
        {
            diagnostic = "the route " ~ path ~ " is already owned by another service";
            return NetworkStatus.invalidArgument;
        }
        endpoint.service = NetworkService(nextHandle++);
        services[endpoint.service.value] = endpoint;
        service = endpoint.service;
        return NetworkStatus.success;
    }

    NetworkStatus releaseService(NetworkService service)
    {
        auto endpoint = available() ? services.get(service.value, null) : null;
        if (endpoint is null)
        {
            return NetworkStatus.notFound;
        }
        services.remove(service.value);
        endpoint.service = NetworkService.init;
        return NetworkStatus.success;
    }

    NetworkStatus accept(NetworkService service, out NetworkSession session)
    {
        auto endpoint = available() ? services.get(service.value, null) : null;
        if (endpoint is null)
        {
            return NetworkStatus.notFound;
        }
        sulfur_webtransport_session* native;
        auto status = sulfur_webtransport_accept(endpoint.native, &native);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            session = adoptSession(endpoint, native);
        }
        return mapStatus(status);
    }

    NetworkStatus sessionInfo(NetworkSession handle, out NetworkSessionInfo info)
    {
        auto session = findSession(handle);
        if (session is null)
        {
            return NetworkStatus.notFound;
        }
        sulfur_webtransport_diagnostic detail;
        final switch (sulfur_webtransport_session_state(session.native, &detail))
        {
        case SULFUR_WEBTRANSPORT_CONNECTING: info.state = NetworkSessionState.connecting; break;
        case SULFUR_WEBTRANSPORT_OPEN: info.state = NetworkSessionState.open; break;
        case SULFUR_WEBTRANSPORT_CLOSING: info.state = NetworkSessionState.closing; break;
        case SULFUR_WEBTRANSPORT_CLOSED: info.state = NetworkSessionState.closed; break;
        case SULFUR_WEBTRANSPORT_FAILED: info.state = NetworkSessionState.failed; break;
        }
        info.diagnostic = detail.message[].ptr.fromStringz.idup;
        if (info.state == NetworkSessionState.closing || info.state == NetworkSessionState.closed ||
            info.state == NetworkSessionState.failed)
        {
            const(char)* reason;
            auto status = sulfur_webtransport_session_close_information(session.native, &info.closeCode, &reason);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return mapStatus(status);
            }
            info.closeReason = reason.fromStringz.idup;
        }
        return NetworkStatus.success;
    }

    NetworkStatus closeSession(NetworkSession handle, uint code, string reason)
    {
        auto session = findSession(handle);
        if (session is null)
        {
            return NetworkStatus.notFound;
        }
        if (reason.canFind('\0'))
        {
            return NetworkStatus.invalidArgument;
        }
        return mapStatus(sulfur_webtransport_session_shutdown(session.native, code, optionalCString(reason)));
    }

    NetworkStatus releaseSession(NetworkSession handle)
    {
        auto session = findSession(handle);
        if (session is null)
        {
            return NetworkStatus.notFound;
        }
        foreach (stream; session.streamsByNativeId.byValue)
        {
            streams.remove(stream.handle.value);
        }
        sulfur_webtransport_session_destroy(session.native);
        session.endpoint.sessionsByNativeId.remove(session.nativeId);
        sessions.remove(handle.value);
        return NetworkStatus.success;
    }

    NetworkStatus openStream(NetworkSession handle, NetworkDirection direction, out NetworkStream stream)
    {
        auto session = findSession(handle);
        if (session is null)
        {
            return NetworkStatus.notFound;
        }
        if (direction > NetworkDirection.max)
        {
            return NetworkStatus.invalidArgument;
        }
        auto nativeDirection = direction == NetworkDirection.bidirectional ?
            SULFUR_WEBTRANSPORT_BIDIRECTIONAL : SULFUR_WEBTRANSPORT_UNIDIRECTIONAL;
        sulfur_webtransport_stream* native;
        auto status = sulfur_webtransport_stream_open(session.native, nativeDirection, &native);
        return status == SULFUR_STATUS_SUCCESS ? adoptStream(session, native, stream) : mapStatus(status);
    }

    NetworkStatus acceptStream(NetworkSession handle, out NetworkStream stream)
    {
        auto session = findSession(handle);
        if (session is null)
        {
            return NetworkStatus.notFound;
        }
        sulfur_webtransport_stream* native;
        auto status = sulfur_webtransport_stream_accept(session.native, &native);
        return status == SULFUR_STATUS_SUCCESS ? adoptStream(session, native, stream) : mapStatus(status);
    }

    NetworkStatus streamInfo(NetworkStream handle, out NetworkStreamInfo info)
    {
        auto stream = findStream(handle);
        if (stream is null)
        {
            return NetworkStatus.notFound;
        }
        sulfur_webtransport_stream_information native;
        auto status = sulfur_webtransport_stream_get_information(stream.native, &native);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            info = NetworkStreamInfo(native.direction == SULFUR_WEBTRANSPORT_BIDIRECTIONAL ?
                NetworkDirection.bidirectional : NetworkDirection.unidirectional, native.incoming,
                streamState(native.send), streamState(native.receive), native.send_error, native.receive_error);
        }
        return mapStatus(status);
    }

    NetworkStatus readStream(NetworkStream handle, ubyte[] bytes, out size_t count)
    {
        auto stream = findStream(handle);
        return stream is null ? NetworkStatus.notFound :
            mapStatus(sulfur_webtransport_stream_read(stream.native, bytes.ptr, bytes.length, &count));
    }

    NetworkStatus writeStream(NetworkStream handle, const(ubyte)[] bytes, out size_t count)
    {
        auto stream = findStream(handle);
        return stream is null ? NetworkStatus.notFound :
            mapStatus(sulfur_webtransport_stream_write(stream.native, bytes.ptr, bytes.length, &count));
    }

    NetworkStatus finishStream(NetworkStream handle)
    {
        auto stream = findStream(handle);
        return stream is null ? NetworkStatus.notFound : mapStatus(sulfur_webtransport_stream_finish(stream.native));
    }

    NetworkStatus resetStream(NetworkStream handle, uint code)
    {
        auto stream = findStream(handle);
        return stream is null ? NetworkStatus.notFound : mapStatus(sulfur_webtransport_stream_reset(stream.native, code));
    }

    NetworkStatus cancelStream(NetworkStream handle, uint code)
    {
        auto stream = findStream(handle);
        return stream is null ? NetworkStatus.notFound : mapStatus(sulfur_webtransport_stream_cancel(stream.native, code));
    }

    NetworkStatus releaseStream(NetworkStream handle)
    {
        auto stream = findStream(handle);
        if (stream is null)
        {
            return NetworkStatus.notFound;
        }
        sulfur_webtransport_stream_destroy(stream.native);
        stream.session.streamsByNativeId.remove(stream.nativeId);
        streams.remove(handle.value);
        return NetworkStatus.success;
    }

    NetworkStatus maxDatagramPayload(NetworkSession handle, out size_t size)
    {
        auto session = findSession(handle);
        if (session is null)
        {
            return NetworkStatus.notFound;
        }
        size = sulfur_webtransport_datagram_max_payload(session.native);
        return size != 0 ? NetworkStatus.success : NetworkStatus.wouldBlock;
    }

    NetworkStatus sendDatagram(NetworkSession handle, const(ubyte)[] bytes, uint lifetimeMs)
    {
        auto session = findSession(handle);
        return session is null ? NetworkStatus.notFound :
            mapStatus(sulfur_webtransport_datagram_send_expiring(session.native, bytes.ptr, bytes.length, lifetimeMs));
    }

    NetworkStatus receiveDatagram(NetworkSession handle, ubyte[] bytes, out size_t count)
    {
        auto session = findSession(handle);
        return session is null ? NetworkStatus.notFound :
            mapStatus(sulfur_webtransport_datagram_receive(session.native, bytes.ptr, bytes.length, &count));
    }

    NetworkStatus discardDatagram(NetworkSession handle)
    {
        auto session = findSession(handle);
        return session is null ? NetworkStatus.notFound : mapStatus(sulfur_webtransport_datagram_discard(session.native));
    }

    private bool available() { return subscription != 0 && engine.isOwnerThread(); }

    private Endpoint findEndpoint(NetworkEndpoint handle)
    {
        return available() ? endpoints.get(handle.value, null) : null;
    }

    private Session findSession(NetworkSession handle)
    {
        return available() ? sessions.get(handle.value, null) : null;
    }

    private Stream findStream(NetworkStream handle)
    {
        return available() ? streams.get(handle.value, null) : null;
    }

    private NetworkSession adoptSession(Endpoint endpoint, sulfur_webtransport_session* native)
    {
        auto session = new Session;
        session.native = native;
        session.endpoint = endpoint;
        session.nativeId = sulfur_webtransport_session_id(native);
        session.handle = NetworkSession(nextHandle++);
        sessions[session.handle.value] = session;
        endpoint.sessionsByNativeId[session.nativeId] = session;
        return session.handle;
    }

    private NetworkStatus adoptStream(Session session, sulfur_webtransport_stream* native, out NetworkStream handle)
    {
        sulfur_webtransport_stream_information info;
        auto status = sulfur_webtransport_stream_get_information(native, &info);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_webtransport_stream_destroy(native);
            return mapStatus(status);
        }
        auto stream = new Stream;
        stream.native = native;
        stream.nativeId = info.id;
        stream.session = session;
        stream.handle = NetworkStream(nextHandle++);
        streams[stream.handle.value] = stream;
        session.streamsByNativeId[stream.nativeId] = stream;
        handle = stream.handle;
        return NetworkStatus.success;
    }

    /// Closes the sessions Sulfur accepted on a route that no service owns.
    private void refuseUnroutedSessions(Endpoint endpoint)
    {
        while (true)
        {
            sulfur_webtransport_session* native;
            if (sulfur_webtransport_accept(endpoint.native, &native) != SULFUR_STATUS_SUCCESS || native is null)
            {
                return;
            }
            cast(void) sulfur_webtransport_session_shutdown(native, 0, "no service owns this route");
            sulfur_webtransport_session_destroy(native);
        }
    }

    private extern(C) static sulfur_event_flow onTransportEvent(const(void)* payload, void* user) nothrow
    {
        try
        {
            auto module_ = cast(WebTransportModule) user;
            module_.deliverEvent(*cast(const(sulfur_webtransport_event)*) payload);
        }
        catch (Exception error)
        {
            try { stderr.writeln(sulfurWebTransportModuleIdentifier, ": ", error.msg); }
            catch (Exception) {}
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private void deliverEvent(ref const sulfur_webtransport_event native)
    {
        auto endpoint = findEndpoint(NetworkEndpoint(native.endpoint_id));
        if (endpoint is null)
        {
            return;
        }
        NetworkEvent event;
        event.endpoint = endpoint.handle;
        event.status = mapStatus(native.status);
        final switch (native.kind)
        {
        case SULFUR_WEBTRANSPORT_EVENT_SESSION_OPEN: event.kind = NetworkEventKind.sessionOpened; break;
        case SULFUR_WEBTRANSPORT_EVENT_SESSION_AVAILABLE:
            event.kind = NetworkEventKind.sessionAvailable;
            if (endpoint.service.value == 0)
            {
                refuseUnroutedSessions(endpoint);
                return;
            }
            event.service = endpoint.service;
            break;
        case SULFUR_WEBTRANSPORT_EVENT_SESSION_REJECTED: event.kind = NetworkEventKind.sessionRejected; break;
        case SULFUR_WEBTRANSPORT_EVENT_STREAM_AVAILABLE: event.kind = NetworkEventKind.streamAvailable; break;
        case SULFUR_WEBTRANSPORT_EVENT_STREAM_READABLE: event.kind = NetworkEventKind.streamReadable; break;
        case SULFUR_WEBTRANSPORT_EVENT_STREAM_WRITABLE: event.kind = NetworkEventKind.streamWritable; break;
        case SULFUR_WEBTRANSPORT_EVENT_STREAM_COMPLETED: event.kind = NetworkEventKind.streamCompleted; break;
        case SULFUR_WEBTRANSPORT_EVENT_STREAM_RESET: event.kind = NetworkEventKind.streamReset; break;
        case SULFUR_WEBTRANSPORT_EVENT_DATAGRAM_AVAILABLE: event.kind = NetworkEventKind.datagramAvailable; break;
        case SULFUR_WEBTRANSPORT_EVENT_SESSION_CLOSED: event.kind = NetworkEventKind.sessionClosed; break;
        case SULFUR_WEBTRANSPORT_EVENT_TRANSPORT_ERROR: event.kind = NetworkEventKind.transportError; break;
        }
        auto session = endpoint.sessionsByNativeId.get(native.session_id, null);
        if (session !is null)
        {
            event.session = session.handle;
            auto stream = session.streamsByNativeId.get(native.stream_id, null);
            if (stream !is null)
            {
                event.stream = stream.handle;
            }
            else if (native.stream_id != ulong.max && event.kind != NetworkEventKind.streamAvailable)
            {
                return;
            }
        }
        else if (native.session_id != 0 && event.kind != NetworkEventKind.sessionAvailable)
        {
            return;
        }
        auto status = engine.emitEvent(&networkEventType, &event);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            stderr.writeln(sulfurWebTransportModuleIdentifier, ": could not deliver ", event.kind, ": ",
                sulfur_status_string(status).fromStringz);
        }
    }
}

private const(char)* optionalCString(string value)
{
    return value.length != 0 ? value.toStringz : null;
}

private NetworkStreamState streamState(sulfur_webtransport_stream_state state)
{
    final switch (state)
    {
    case SULFUR_WEBTRANSPORT_STREAM_UNAVAILABLE: return NetworkStreamState.unavailable;
    case SULFUR_WEBTRANSPORT_STREAM_OPEN: return NetworkStreamState.open;
    case SULFUR_WEBTRANSPORT_STREAM_FINISHED: return NetworkStreamState.finished;
    case SULFUR_WEBTRANSPORT_STREAM_RESET: return NetworkStreamState.reset;
    case SULFUR_WEBTRANSPORT_STREAM_CANCELLED: return NetworkStreamState.cancelled;
    case SULFUR_WEBTRANSPORT_STREAM_FAILED: return NetworkStreamState.failed;
    case SULFUR_WEBTRANSPORT_STREAM_SESSION_CLOSED: return NetworkStreamState.sessionClosed;
    }
}

private NetworkStatus mapStatus(sulfur_status status)
{
    switch (status)
    {
    case SULFUR_STATUS_SUCCESS: return NetworkStatus.success;
    case SULFUR_STATUS_RESOURCE_BUSY: return NetworkStatus.wouldBlock;
    case SULFUR_STATUS_INVALID_ARGUMENT: return NetworkStatus.invalidArgument;
    case SULFUR_STATUS_INVALID_RANGE: return NetworkStatus.invalidRange;
    case SULFUR_STATUS_UNSUPPORTED: return NetworkStatus.unsupported;
    default: return NetworkStatus.failed;
    }
}
