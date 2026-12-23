// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.link;

import bluelava.admin.client : AdminClient, AdminFrameTransport;
import bluelava.core.protocol : ProtocolFrameReader, ProtocolStatus, defaultMaximumFrameBytes;
import bluelava.sulfur.native;
import std.string : fromStringz, toStringz;

/// WebTransport connection for the administration tool. Certificate verification uses `caFile`.
/// There is no verification bypass.
final class WebTransportAdminLink : AdminFrameTransport
{
    private AdminClient client;
    private ProtocolFrameReader reader;
    private ubyte[] unsent;
    private bool closing;
    private string lastDiagnostic;
    version (BlueLavaWebTransport)
    {
        private sulfur_webtransport_endpoint* endpoint;
        private sulfur_webtransport_session* session;
        private sulfur_webtransport_stream* stream;
    }

    string diagnostic() const
    {
        return lastDiagnostic;
    }

    void bind(AdminClient administration)
    {
        client = administration;
    }

    bool open(string host, ushort port, string path, string caFile, uint timeoutMs)
    {
        version (BlueLavaWebTransport)
        {
            if (caFile.length == 0)
            {
                lastDiagnostic = "a CA file is required";
                return false;
            }
            sulfur_webtransport_configuration config;
            config.ca_file = caFile.toStringz;
            config.allow_native_clients = true;
            sulfur_webtransport_diagnostic detail;
            if (sulfur_webtransport_endpoint_create(&config, &endpoint, &detail) != SULFUR_STATUS_SUCCESS)
            {
                lastDiagnostic = detail.message.ptr.fromStringz.idup;
                endpoint = null;
                return false;
            }
            if (sulfur_webtransport_connect(endpoint, host.toStringz, port, path.toStringz, &session,
                &detail) != SULFUR_STATUS_SUCCESS)
            {
                lastDiagnostic = detail.message.ptr.fromStringz.idup;
                close();
                return false;
            }
            uint waited;
            while (waited < timeoutMs)
            {
                auto state = sulfur_webtransport_session_state(session, &detail);
                if (state == SULFUR_WEBTRANSPORT_OPEN)
                {
                    break;
                }
                if (state == SULFUR_WEBTRANSPORT_FAILED || state == SULFUR_WEBTRANSPORT_CLOSED)
                {
                    lastDiagnostic = detail.message.ptr.fromStringz.idup;
                    if (lastDiagnostic.length == 0)
                    {
                        lastDiagnostic = "the administration connection failed";
                    }
                    close();
                    return false;
                }
                cast(void) sulfur_webtransport_endpoint_poll(endpoint, 20, &detail);
                waited += 20;
            }
            if (sulfur_webtransport_session_state(session, &detail) != SULFUR_WEBTRANSPORT_OPEN)
            {
                lastDiagnostic = "timed out connecting";
                close();
                return false;
            }
            if (sulfur_webtransport_stream_open(session, SULFUR_WEBTRANSPORT_BIDIRECTIONAL, &stream) !=
                SULFUR_STATUS_SUCCESS)
            {
                lastDiagnostic = "could not open the administration stream";
                close();
                return false;
            }
            reader = ProtocolFrameReader(defaultMaximumFrameBytes);
            return true;
        }
        else
        {
            (cast(void) host);
            (cast(void) port);
            (cast(void) path);
            (cast(void) caFile);
            (cast(void) timeoutMs);
            lastDiagnostic = "this administration tool was built without WebTransport";
            return false;
        }
    }

    override ProtocolStatus send(const(ubyte)[] frame)
    {
        version (BlueLavaWebTransport)
        {
            if (stream is null || closing)
            {
                return ProtocolStatus.notConnected;
            }
            unsent ~= frame;
            return flush() ? ProtocolStatus.success : ProtocolStatus.transportFailed;
        }
        else
        {
            (cast(void) frame);
            return ProtocolStatus.transportFailed;
        }
    }

    override void close()
    {
        version (BlueLavaWebTransport)
        {
            closing = true;
            if (session !is null)
            {
                cast(void) sulfur_webtransport_session_close(session);
                sulfur_webtransport_session_destroy(session);
                session = null;
                stream = null;
            }
            if (endpoint !is null)
            {
                sulfur_webtransport_endpoint_destroy(endpoint);
                endpoint = null;
            }
        }
        else
        {
            closing = true;
        }
    }

    /// Reads available frames into the bound client. Returns false when the connection has failed.
    bool pump()
    {
        version (BlueLavaWebTransport)
        {
            if (endpoint is null || session is null || stream is null || client is null)
            {
                return false;
            }
            sulfur_webtransport_diagnostic detail;
            cast(void) sulfur_webtransport_endpoint_poll(endpoint, 20, &detail);
            ubyte[16 * 1024] buffer;
            while (!closing)
            {
                size_t count;
                auto status = sulfur_webtransport_stream_read(stream, buffer.ptr, buffer.length, &count);
                if (status == SULFUR_STATUS_RESOURCE_BUSY)
                {
                    break;
                }
                if (status != SULFUR_STATUS_SUCCESS || count == 0)
                {
                    lastDiagnostic = "the administration connection closed";
                    close();
                    return false;
                }
                reader.append(buffer[0 .. count]);
            }
            while (!closing)
            {
                immutable(ubyte)[] frameBody;
                if (reader.next(frameBody) != ProtocolStatus.success)
                {
                    lastDiagnostic = "frame too large";
                    close();
                    return false;
                }
                if (frameBody.length == 0)
                {
                    return true;
                }
                client.receive(frameBody);
            }
            return !closing;
        }
        else
        {
            return false;
        }
    }

    private bool flush()
    {
        version (BlueLavaWebTransport)
        {
            while (unsent.length != 0)
            {
                size_t written;
                auto status = sulfur_webtransport_stream_write(stream, unsent.ptr, unsent.length, &written);
                if (written != 0)
                {
                    unsent = unsent[written .. $];
                }
                if (status == SULFUR_STATUS_RESOURCE_BUSY || (status == SULFUR_STATUS_SUCCESS && written == 0))
                {
                    return true;
                }
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    return false;
                }
            }
            return true;
        }
        else
        {
            return false;
        }
    }
}
