// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.script;

import bluelava.core.scripting;
import bluelava.modules.network.api;
import bluelava.modules.network.events : networkEventType;
import bluelava.sulfur.native;
import std.conv : to;

/// Script access to the network capability. Scripts reach only what is delegated to them (AD-21):
/// the services they register, the sessions those services accept or that the script connects,
/// and the streams of those sessions. Handles of other owners, such as the authority's protocol
/// sessions, are refused.
package final class NetworkScript
{
    private NetworkCapability network;
    private NetworkEndpoint delegate() listener;
    private string listenerPath;
    private NetworkStatus delegate(out NetworkSession, out string) connectPeer;
    private NetworkService[string] servicesByPath;
    private bool[ulong] ownedServices;
    private bool[ulong] ownedSessions;
    private bool[ulong] ownedStreams;

    this(NetworkCapability network, typeof(listener) listener, string listenerPath, typeof(connectPeer) connectPeer)
    {
        this.network = network;
        this.listener = listener;
        this.listenerPath = listenerPath;
        this.connectPeer = connectPeer;
    }

    ScriptBindings bindings()
    {
        enum surface = ScriptApiSurface.network;
        void* self = cast(void*) this;
        auto noArgs = new ScriptSignature([], SULFUR_EMBED_I64);
        auto oneHandle = new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64);
        auto twoIntegers = new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64);
        ScriptFunction[] functions = [
            ScriptFunction(surface, "network_listener", noArgs,
                &scriptCallTrampoline!(NetworkScript, "listenerHandle", "network_listener"), self),
            ScriptFunction(surface, "network_service", new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(NetworkScript, "registerService", "network_service"), self),
            ScriptFunction(surface, "network_connect", noArgs,
                &scriptCallTrampoline!(NetworkScript, "connect", "network_connect"), self),
            ScriptFunction(surface, "network_accept", oneHandle,
                &scriptCallTrampoline!(NetworkScript, "accept!false", "network_accept"), self),
            ScriptFunction(surface, "network_stream_accept", oneHandle,
                &scriptCallTrampoline!(NetworkScript, "accept!true", "network_stream_accept"), self),
            ScriptFunction(surface, "network_session_state", oneHandle,
                &scriptCallTrampoline!(NetworkScript, "sessionValue!false", "network_session_state"), self),
            ScriptFunction(surface, "network_session_close_code", oneHandle,
                &scriptCallTrampoline!(NetworkScript, "sessionValue!true", "network_session_close_code"), self),
            ScriptFunction(surface, "network_session_close",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(NetworkScript, "closeSession", "network_session_close"), self),
            ScriptFunction(surface, "network_stream_open", twoIntegers,
                &scriptCallTrampoline!(NetworkScript, "openStream", "network_stream_open"), self),
            ScriptFunction(surface, "network_stream_read", null,
                &scriptCallTrampoline!(NetworkScript, "read!false", "network_stream_read"), self),
            ScriptFunction(surface, "network_datagram_receive", null,
                &scriptCallTrampoline!(NetworkScript, "read!true", "network_datagram_receive"), self),
            ScriptFunction(surface, "network_stream_write", null,
                &scriptCallTrampoline!(NetworkScript, "write!false", "network_stream_write"), self),
            ScriptFunction(surface, "network_datagram_send", null,
                &scriptCallTrampoline!(NetworkScript, "write!true", "network_datagram_send"), self),
        ];
        static foreach (command; ["session_release", "stream_release", "stream_finish", "datagram_discard",
            "datagram_max_payload"])
        {
            functions ~= ScriptFunction(surface, "network_" ~ command, oneHandle,
                &scriptCallTrampoline!(NetworkScript, "command!\"" ~ command ~ "\"", "network_" ~ command), self);
        }
        static foreach (command; ["stream_reset", "stream_cancel"])
        {
            functions ~= ScriptFunction(surface, "network_" ~ command, twoIntegers,
                &scriptCallTrampoline!(NetworkScript, "streamSignal!\"" ~ command ~ "\"", "network_" ~ command), self);
        }
        return ScriptBindings(functions, [ScriptEvent(surface, "network_event", &networkEventType, &convertEvent)],
            () { auto keep = this; cast(void) keep; });
    }

    /// The script's service for the host listener's configured route, registered on first use;
    /// zero when the host has no listener. Fails when another service, such as the authority,
    /// owns that route.
    sulfur_status listenerHandle(ref ScriptCall call)
    {
        if (listener().value == 0)
        {
            return call.returnInteger(0);
        }
        NetworkService service;
        string diagnostic;
        auto status = claim(listenerPath, service, diagnostic);
        return result(call, status, cast(long) service.value, 0, diagnostic);
    }

    /// Registers the script's service for another route of the host listener.
    sulfur_status registerService(ref ScriptCall call)
    {
        string path;
        if (!call.text(0, path))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (listener().value == 0)
        {
            return call.failRuntime("the host has no network listener");
        }
        NetworkService service;
        string diagnostic;
        auto status = claim(path, service, diagnostic);
        return result(call, status, cast(long) service.value, 0, diagnostic);
    }

    private NetworkStatus claim(string path, out NetworkService service, out string diagnostic)
    {
        if (NetworkService* existing = path in servicesByPath)
        {
            service = *existing;
            return NetworkStatus.success;
        }
        auto status = network.registerService(listener(), path, service, diagnostic);
        if (status == NetworkStatus.success)
        {
            servicesByPath[path.idup] = service;
            ownedServices[service.value] = true;
        }
        return status;
    }

    sulfur_status connect(ref ScriptCall call)
    {
        NetworkSession session;
        string diagnostic;
        auto status = connectPeer(session, diagnostic);
        if (status == NetworkStatus.success)
        {
            ownedSessions[session.value] = true;
        }
        return result(call, status, cast(long) session.value, 0, diagnostic);
    }

    sulfur_status accept(bool stream)(ref ScriptCall call)
    {
        ulong handle;
        if (!call.identifier(0, handle))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        static if (stream)
        {
            if ((handle in ownedSessions) is null)
            {
                return result(call, NetworkStatus.notFound);
            }
            NetworkStream accepted;
            auto status = network.acceptStream(NetworkSession(handle), accepted);
            if (status == NetworkStatus.success)
            {
                ownedStreams[accepted.value] = true;
            }
        }
        else
        {
            if ((handle in ownedServices) is null)
            {
                return result(call, NetworkStatus.notFound);
            }
            NetworkSession accepted;
            auto status = network.accept(NetworkService(handle), accepted);
            if (status == NetworkStatus.success)
            {
                ownedSessions[accepted.value] = true;
            }
        }
        return result(call, status, cast(long) accepted.value, 0);
    }

    sulfur_status sessionValue(bool closeCode)(ref ScriptCall call)
    {
        NetworkSession session;
        if (!call.identifier(0, session.value))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if ((session.value in ownedSessions) is null)
        {
            return result(call, NetworkStatus.notFound);
        }
        NetworkSessionInfo info;
        auto status = network.sessionInfo(session, info);
        return result(call, status, closeCode ? cast(long) info.closeCode : cast(long) info.state);
    }

    sulfur_status closeSession(ref ScriptCall call)
    {
        NetworkSession session;
        uint code;
        string reason;
        if (!call.identifier(0, session.value) || !unsignedCode(call, 1, code) || !call.text(2, reason))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if ((session.value in ownedSessions) is null)
        {
            return result(call, NetworkStatus.notFound);
        }
        return result(call, network.closeSession(session, code, reason));
    }

    sulfur_status openStream(ref ScriptCall call)
    {
        NetworkSession session;
        long direction;
        if (!call.identifier(0, session.value) || !call.integer(1, direction) ||
            direction < NetworkDirection.min || direction > NetworkDirection.max)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if ((session.value in ownedSessions) is null)
        {
            return result(call, NetworkStatus.notFound);
        }
        NetworkStream stream;
        auto status = network.openStream(session, cast(NetworkDirection) direction, stream);
        if (status == NetworkStatus.success)
        {
            ownedStreams[stream.value] = true;
        }
        return result(call, status, cast(long) stream.value, 0);
    }

    sulfur_status read(bool datagram)(ref ScriptCall call)
    {
        ulong handle;
        long capacity = 65_536;
        if (!call.expectArguments(datagram ? 1 : 2) || !call.identifier(0, handle))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        static if (!datagram)
        {
            if (!call.integer(1, capacity) || capacity <= 0 || capacity > 65_536)
            {
                return call.failRuntime("capacity must be between 1 and 65536 bytes");
            }
        }
        if (!owns(handle, datagram))
        {
            return result(call, NetworkStatus.notFound);
        }
        ubyte[65_536] bytes = void;
        size_t count;
        auto buffer = bytes[0 .. cast(size_t) capacity];
        auto status = datagram ? network.receiveDatagram(NetworkSession(handle), buffer, count) :
            network.readStream(NetworkStream(handle), buffer, count);
        if (status == NetworkStatus.wouldBlock)
        {
            return call.returnNothing();
        }
        if (status != NetworkStatus.success)
        {
            return result(call, status);
        }
        sulfur_embed_value borrowed;
        borrowed.kind = SULFUR_EMBED_BYTES;
        borrowed.as.bytes.data = bytes.ptr;
        borrowed.as.bytes.size = count;
        return call.result is null ? SULFUR_STATUS_SUCCESS : sulfur_embed_value_retain(&borrowed, call.result);
    }

    sulfur_status write(bool datagram)(ref ScriptCall call)
    {
        ulong handle;
        if (!call.expectArguments(datagram ? 3 : 2) || !call.identifier(0, handle))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (!owns(handle, datagram))
        {
            return result(call, NetworkStatus.notFound);
        }
        auto argument = &call.arguments[1];
        if (argument.kind != SULFUR_EMBED_BYTES ||
            (argument.as.bytes.data is null && argument.as.bytes.size != 0))
        {
            return call.failRuntime("payload must be bytes");
        }
        auto data = (cast(const(ubyte)*) argument.as.bytes.data)[0 .. argument.as.bytes.size];
        static if (datagram)
        {
            uint lifetimeMs;
            if (!unsignedCode(call, 2, lifetimeMs))
            {
                return SULFUR_STATUS_INVALID_ARGUMENT;
            }
            return result(call, network.sendDatagram(NetworkSession(handle), data, lifetimeMs), 1, 0);
        }
        else
        {
            size_t written;
            auto status = network.writeStream(NetworkStream(handle), data, written);
            return result(call, status, cast(long) written, 0);
        }
    }

    sulfur_status command(string name)(ref ScriptCall call)
    {
        ulong handle;
        if (!call.identifier(0, handle))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        enum sessionCommand = name == "datagram_max_payload" || name == "session_release" ||
            name == "datagram_discard";
        if (!owns(handle, sessionCommand))
        {
            return result(call, NetworkStatus.notFound);
        }
        static if (name == "datagram_max_payload")
        {
            size_t size;
            auto status = network.maxDatagramPayload(NetworkSession(handle), size);
            return result(call, status, cast(long) size, 0);
        }
        else static if (name == "session_release")
        {
            ownedSessions.remove(handle);
            return result(call, network.releaseSession(NetworkSession(handle)));
        }
        else static if (name == "datagram_discard")
        {
            return result(call, network.discardDatagram(NetworkSession(handle)), 1, 0);
        }
        else static if (name == "stream_release")
        {
            ownedStreams.remove(handle);
            return result(call, network.releaseStream(NetworkStream(handle)));
        }
        else
        {
            return result(call, network.finishStream(NetworkStream(handle)));
        }
    }

    sulfur_status streamSignal(string name)(ref ScriptCall call)
    {
        NetworkStream stream;
        uint code;
        if (!call.identifier(0, stream.value) || !unsignedCode(call, 1, code))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (!owns(stream.value, false))
        {
            return result(call, NetworkStatus.notFound);
        }
        static if (name == "stream_reset")
        {
            return result(call, network.resetStream(stream, code));
        }
        else
        {
            return result(call, network.cancelStream(stream, code));
        }
    }

    private bool owns(ulong handle, bool session) const
    {
        return session ? (handle in ownedSessions) !is null : (handle in ownedStreams) !is null;
    }

    private static bool unsignedCode(ref ScriptCall call, size_t index, out uint value)
    {
        long number;
        if (!call.integer(index, number) || number < 0 || number > uint.max)
        {
            return false;
        }
        value = cast(uint) number;
        return true;
    }

    private static sulfur_status result(ref ScriptCall call, NetworkStatus status, long success = 1,
        long blocked = -1, string diagnostic = null)
    {
        if (status == NetworkStatus.success || status == NetworkStatus.wouldBlock)
        {
            return call.returnInteger(status == NetworkStatus.success ? success : blocked);
        }
        return call.failRuntime(diagnostic.length != 0 ? diagnostic : status.to!string);
    }
}

private extern(C) sulfur_status convertEvent(const(void)* payload, void*, sulfur_embed_value* output)
{
    auto event = cast(const(NetworkEvent)*) payload;
    enum keys = ["kind", "endpoint", "service", "session", "stream", "status"];
    long[6] values = [cast(long) event.kind, cast(long) event.endpoint.value, cast(long) event.service.value,
        cast(long) event.session.value, cast(long) event.stream.value, cast(long) event.status];
    sulfur_embed_pair[6] entries;
    foreach (index, key; keys)
    {
        entries[index].key = key.ptr;
        entries[index].key_size = key.length;
        entries[index].value.kind = SULFUR_EMBED_I64;
        entries[index].value.as.i64 = values[index];
    }
    sulfur_embed_value map;
    map.kind = SULFUR_EMBED_MAP;
    map.as.map.items = entries.ptr;
    map.as.map.count = entries.length;
    return sulfur_embed_value_retain(&map, output);
}
