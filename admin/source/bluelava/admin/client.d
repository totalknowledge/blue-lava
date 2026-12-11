// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.client;

import bluelava.admin.protocol;
import bluelava.core.authentication : ParticipantCredential;
import bluelava.core.participant : ParticipantDisconnectReason;
import bluelava.core.persistence_model : propMap, propMapGet, propMapString, propString;
import bluelava.core.protocol : ProtocolMessage, ProtocolMessageRegistry, ProtocolMessageType,
    ProtocolStatus, decodeProtocolFrame, encodeProtocolFrame;
import bluelava.core.serialization : SerializationBudget;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import std.conv : to;

interface AdminFrameTransport
{
    ProtocolStatus send(const(ubyte)[] frame);
    void close();
}

enum AdminClientState : uint
{
    idle = 0,
    connecting = 1,
    ready = 2,
    closed = 3,
}

/// One administration connection. It does not join a game or load game content.
final class AdminClient
{
    private ProtocolMessageRegistry registry;
    private AdminFrameTransport transport;
    private AdminClientState currentState;
    private string principalName;
    private string[] grantedPermissions;
    private string endDiagnostic;
    private ParticipantDisconnectReason endReason;
    private ulong nextRequest = 1;
    private string outstandingId;
    private string outstandingOperation;
    private bool outstandingDone;
    private AdminReply outstanding;

    this()
    {
        registry = new ProtocolMessageRegistry();
        registerAdminMessages(registry);
    }

    AdminClientState state() const
    {
        return currentState;
    }

    string principal() const
    {
        return principalName;
    }

    const(string)[] permissions() const
    {
        return grantedPermissions;
    }

    string closeDiagnostic() const
    {
        return endDiagnostic;
    }

    ParticipantDisconnectReason closeReason() const
    {
        return endReason;
    }

    ProtocolStatus connect(AdminFrameTransport connection, const ParticipantCredential credential,
        string displayName)
    {
        if (connection is null || currentState == AdminClientState.connecting ||
            currentState == AdminClientState.ready)
        {
            return ProtocolStatus.invalidArgument;
        }
        transport = connection;
        currentState = AdminClientState.connecting;
        endDiagnostic = null;
        endReason = ParticipantDisconnectReason.none;
        return sendMessage(adminHello(credential, displayName));
    }

    /// Sends one operation and returns when its response or completion arrives.
    /// `wait` pumps the transport until it returns false or the deadline passes.
    AdminReply request(string operation, PropertyValue parameters,
        scope bool delegate() wait)
    {
        AdminReply reply;
        if (currentState != AdminClientState.ready)
        {
            reply.status = AdminStatus.unavailable;
            reply.diagnostic = "not connected";
            return reply;
        }
        if (outstandingId.length != 0)
        {
            reply.status = AdminStatus.unavailable;
            reply.diagnostic = "another request is still outstanding";
            return reply;
        }
        if (parameters.kind != PropertyValueKind.map)
        {
            parameters = propMap(null);
        }
        outstandingId = nextRequest.to!string;
        outstandingOperation = operation;
        ++nextRequest;
        outstandingDone = false;
        ProtocolStatus sent = sendMessage(adminRequest(outstandingId, operation, parameters));
        if (sent != ProtocolStatus.success)
        {
            reply.status = AdminStatus.failed;
            reply.diagnostic = "could not send the request";
            outstandingId = null;
            outstandingOperation = null;
            return reply;
        }
        while (!outstandingDone && currentState == AdminClientState.ready)
        {
            if (!wait())
            {
                break;
            }
        }
        if (!outstandingDone)
        {
            reply.requestId = outstandingId;
            reply.status = AdminStatus.unavailable;
            reply.diagnostic = currentState == AdminClientState.closed ? endDiagnostic : "request timed out";
            outstandingId = null;
            outstandingOperation = null;
            return reply;
        }
        reply = outstanding;
        outstandingId = null;
        outstandingOperation = null;
        outstandingDone = false;
        return reply;
    }

    void receive(const(ubyte)[] frameBody)
    {
        if (currentState != AdminClientState.connecting && currentState != AdminClientState.ready)
        {
            return;
        }
        ProtocolMessage message;
        ProtocolMessageType type;
        ProtocolStatus decoded = decodeProtocolFrame(frameBody, message);
        if (decoded != ProtocolStatus.success || registry.check(message, type) != ProtocolStatus.success)
        {
            fail(ParticipantDisconnectReason.protocolViolation, "malformed or unknown message");
            return;
        }
        if (message.type == adminRejectMessage)
        {
            fail(ParticipantDisconnectReason.authenticationFailed,
                propMapString(message.payload, "diagnostic"));
            return;
        }
        if (message.type == adminGoodbyeMessage)
        {
            fail(ParticipantDisconnectReason.requested, propMapString(message.payload, "diagnostic"));
            return;
        }
        if (currentState == AdminClientState.connecting)
        {
            if (message.type != adminWelcomeMessage)
            {
                fail(ParticipantDisconnectReason.protocolViolation, "the first message must be welcome");
                return;
            }
            principalName = propMapString(message.payload, "principal");
            grantedPermissions = null;
            PropertyValue permissions;
            if (propMapGet(message.payload, "permissions", permissions) &&
                permissions.kind == PropertyValueKind.array)
            {
                foreach (ref permission; permissions.arrayValue)
                {
                    grantedPermissions ~= permission.stringValue;
                }
            }
            currentState = AdminClientState.ready;
            return;
        }
        if (message.type != adminResponseMessage && message.type != adminCompleteMessage)
        {
            return;
        }
        AdminReply reply = adminReadReply(message);
        if (reply.requestId != outstandingId)
        {
            return;
        }
        bool waitForCompletion = message.type == adminResponseMessage &&
            reply.status == AdminStatus.accepted && outstandingOperation != "shutdown";
        outstanding = reply;
        if (!waitForCompletion)
        {
            outstandingDone = true;
        }
    }

    /// The transport closed. Does not try to send goodbye.
    void transportClosed(string diagnostic)
    {
        if (currentState == AdminClientState.closed)
        {
            return;
        }
        currentState = AdminClientState.closed;
        endReason = ParticipantDisconnectReason.transportClosed;
        endDiagnostic = diagnostic;
        transport = null;
    }

    void disconnect()
    {
        if (currentState != AdminClientState.connecting && currentState != AdminClientState.ready)
        {
            return;
        }
        ProtocolMessage goodbye;
        goodbye.type = adminGoodbyeMessage;
        goodbye.schemaVersion = adminProtocolVersion;
        goodbye.payload = propMap([PropertyMapEntry("diagnostic", propString(""))]);
        cast(void) sendMessage(goodbye);
        finish(ParticipantDisconnectReason.requested, null);
    }

    private ProtocolStatus sendMessage(const ProtocolMessage message)
    {
        immutable(ubyte)[] frame;
        ProtocolStatus status = encodeProtocolFrame(message, frame);
        if (status != ProtocolStatus.success)
        {
            return status;
        }
        status = transport.send(frame);
        if (status != ProtocolStatus.success)
        {
            finish(ParticipantDisconnectReason.transportFailed, "could not send");
        }
        return status;
    }

    private void fail(ParticipantDisconnectReason reason, string diagnostic)
    {
        finish(reason, diagnostic);
    }

    private void finish(ParticipantDisconnectReason reason, string diagnostic)
    {
        if (currentState == AdminClientState.closed)
        {
            return;
        }
        currentState = AdminClientState.closed;
        endReason = reason;
        endDiagnostic = diagnostic;
        if (transport !is null)
        {
            transport.close();
        }
    }
}
