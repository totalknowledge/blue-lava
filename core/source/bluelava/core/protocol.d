// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.protocol;

import bluelava.core.authentication;
import bluelava.core.command;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.network_identity : NetworkEntityId;
import bluelava.core.module_descriptors : ModuleVersion;
import bluelava.core.participant;
import bluelava.core.persistence_model : propArray, propBytes, propMap, propMapGet, propMapString,
    propMapUint, propString, propUint;
import bluelava.core.scripting : propertyFromEmbed, propertyToEmbed;
import bluelava.core.serialization;
import bluelava.core.types;
import bluelava.sulfur.native;
import std.algorithm.sorting : sort;
import std.conv : to;
import std.stdio : stderr;

/// Version of the frame layout and the built-in handshake messages.
enum uint protocolVersion = 1;

/// Largest frame body accepted by default.
enum size_t defaultMaximumFrameBytes = 1024 * 1024;

private immutable ubyte[4] frameMagic = ['B', 'L', 'V', 'P'];
private enum size_t frameHeaderBytes = 4 + 2 + 2 + 4 + 2;

/// Built-in message types.
enum protocolHelloMessage = "bluelava.protocol.hello";
enum protocolWelcomeMessage = "bluelava.protocol.welcome";
enum protocolRejectMessage = "bluelava.protocol.reject";
enum protocolGoodbyeMessage = "bluelava.protocol.goodbye";
enum protocolCommandMessage = "bluelava.protocol.command";
enum protocolCommandResultMessage = "bluelava.protocol.commandResult";

/// How a message travels: in order and without loss, or as an independent datagram.
enum ProtocolDelivery : uint
{
    reliable = 0,
    unreliable = 1,
}

/// Status codes of protocol operations.
enum ProtocolStatus : uint
{
    success = 0,
    invalidArgument,
    malformedFrame,
    frameTooLarge,
    unknownMessageType,
    schemaMismatch,
    duplicateMessageType,
    notConnected,
    transportFailed,
    /// A payload exceeds the serialization budget of its workload.
    serializationBudgetExceeded,
}

/// A registered message type. `schemaVersion` is the version of its payload layout; a frame with
/// another schema version is refused rather than guessed at.
struct ProtocolMessageType
{
    string identifier;
    uint schemaVersion = 1;
    ProtocolDelivery delivery = ProtocolDelivery.reliable;
    /// Whose serialization budget bounds the payload.
    SerializationWorkload workload = SerializationWorkload.messages;
}

/// One decoded message. The payload is a property value, normally a map, using the same value
/// model as type metadata and persistence.
struct ProtocolMessage
{
    string type;
    uint schemaVersion = 1;
    PropertyValue payload;
}

/// Identifier and version of one active content package.
struct ProtocolPackage
{
    string identifier;
    ModuleVersion packageVersion;
}

/// What both ends must agree on before a participant may join: the protocol version, the game,
/// and the active content packages with their versions.
struct ProtocolIdentity
{
    uint version_ = protocolVersion;
    string gameIdentifier;
    ModuleVersion gameVersion;
    ProtocolPackage[] packages;

    /// Identity of the game bound to `context` and its active content packages.
    static ProtocolIdentity fromContext(EngineContext context)
    {
        ProtocolIdentity identity;
        if (context.configuration().hasManifest())
        {
            identity.gameIdentifier = context.configuration().manifest().identifier;
            identity.gameVersion = context.configuration().manifest().gameVersion;
        }
        foreach (record; context.packages().activePackages())
        {
            identity.packages ~= ProtocolPackage(record.manifest.identifier, record.manifest.gameVersion);
        }
        return identity;
    }

    /// Describes the first difference from `other`, or returns null when they match. Package
    /// order is not significant.
    string mismatch(const ProtocolIdentity other) const
    {
        if (version_ != other.version_)
        {
            return "protocol version " ~ other.version_.to!string ~ " is not " ~ version_.to!string;
        }
        if (gameIdentifier != other.gameIdentifier)
        {
            return "game '" ~ other.gameIdentifier ~ "' is not '" ~ gameIdentifier ~ "'";
        }
        if (!gameVersion.isEqualTo(other.gameVersion))
        {
            return "game version " ~ versionText(other.gameVersion) ~ " is not " ~ versionText(gameVersion);
        }
        string[] mine = packageTexts(packages);
        string[] theirs = packageTexts(other.packages);
        if (mine != theirs)
        {
            return "content packages differ";
        }
        return null;
    }

    private static string[] packageTexts(const ProtocolPackage[] list)
    {
        string[] texts;
        foreach (ref item; list)
        {
            texts ~= item.identifier ~ "@" ~ versionText(item.packageVersion);
        }
        texts.sort();
        return texts;
    }
}

private string versionText(const ModuleVersion value)
{
    return value.major.to!string ~ "." ~ value.minor.to!string ~ "." ~ value.patch.to!string;
}

private bool parseVersion(string text, out ModuleVersion value)
{
    import std.array : split;
    string[] parts = text.split(".");
    if (parts.length != 3)
    {
        return false;
    }
    try
    {
        value = ModuleVersion(parts[0].to!uint, parts[1].to!uint, parts[2].to!uint);
    }
    catch (Exception)
    {
        return false;
    }
    return true;
}

/// Encodes a property value with Sulfur Embed's portable encoding, within `budget`. A value over
/// the budget returns `serializationBudgetExceeded`. The buffer is sized from the value's actual
/// encoding, never from the budget. The encoding is the same for every budget.
ProtocolStatus encodeProtocolValue(const PropertyValue value, out immutable(ubyte)[] bytes,
    const SerializationBudget budget = SerializationBudget.init)
{
    if (!budget.valid())
    {
        return ProtocolStatus.invalidArgument;
    }
    sulfur_embed_value embedded;
    if (!propertyToEmbed(value, embedded, budget.maxDepth))
    {
        return portableValueSize(value).depth > budget.maxDepth
            ? ProtocolStatus.serializationBudgetExceeded : ProtocolStatus.invalidArgument;
    }
    sulfur_embed_value_limits limits = budget.limits();
    size_t size;
    sulfur_status status = sulfur_embed_value_encode_with_limits(&embedded, &limits, null, 0, &size);
    if (status == SULFUR_STATUS_SUCCESS)
    {
        auto buffer = new ubyte[size];
        status = sulfur_embed_value_encode_with_limits(&embedded, &limits, buffer.ptr, buffer.length, &size);
        bytes = cast(immutable(ubyte)[]) buffer[0 .. size];
    }
    if (status == SULFUR_STATUS_INVALID_RANGE)
    {
        return ProtocolStatus.serializationBudgetExceeded;
    }
    return status == SULFUR_STATUS_SUCCESS ? ProtocolStatus.success : ProtocolStatus.invalidArgument;
}

/// Decodes a value written by `encodeProtocolValue`, within `budget`. Untrusted input is rejected,
/// not repaired: input over the encoded-size or decoded-memory budget returns
/// `serializationBudgetExceeded`, and malformed input, or input over the node or depth budget,
/// returns `malformedFrame`. Decoding allocates for the value received, never for the budget.
ProtocolStatus decodeProtocolValue(const(ubyte)[] bytes, out PropertyValue value,
    const SerializationBudget budget = SerializationBudget.init)
{
    if (!budget.valid())
    {
        return ProtocolStatus.invalidArgument;
    }
    if (bytes.length > budget.maxEncodedBytes)
    {
        return ProtocolStatus.serializationBudgetExceeded;
    }
    sulfur_embed_value_limits limits = budget.limits();
    sulfur_embed_value embedded;
    sulfur_status status = sulfur_embed_value_decode_with_limits(bytes.ptr, bytes.length, &limits, &embedded);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return status == SULFUR_STATUS_INVALID_RANGE
            ? ProtocolStatus.serializationBudgetExceeded : ProtocolStatus.malformedFrame;
    }
    scope (exit) sulfur_embed_value_release(&embedded);
    return propertyFromEmbed(embedded, value, &sulfur_embed_buffer_contiguous, budget.maxDepth)
        ? ProtocolStatus.success : ProtocolStatus.malformedFrame;
}

/// Bytes a frame adds around a payload of message type `type`, including the length prefix.
size_t protocolFrameOverhead(const(char)[] type)
{
    return 4 + frameHeaderBytes + type.length;
}

/// Encodes a message as one length-prefixed frame:
/// `u32 body length`, then the body `"BLVP"`, `u16 protocol version`, `u16 reserved`,
/// `u32 schema version`, `u16 type length`, the type identifier and the encoded payload.
/// Integers are little-endian.
ProtocolStatus encodeProtocolFrame(const ProtocolMessage message, out immutable(ubyte)[] frame,
    size_t maximumFrameBytes = defaultMaximumFrameBytes,
    const SerializationBudget budget = SerializationBudget.init)
{
    if (!validIdentifier(message.type) || message.type.length > ushort.max)
    {
        return ProtocolStatus.invalidArgument;
    }
    immutable(ubyte)[] payload;
    ProtocolStatus status = encodeProtocolValue(message.payload, payload, budget);
    if (status != ProtocolStatus.success)
    {
        return status;
    }
    size_t bodyLength = frameHeaderBytes + message.type.length + payload.length;
    if (bodyLength > maximumFrameBytes || bodyLength > uint.max)
    {
        return ProtocolStatus.frameTooLarge;
    }
    auto buffer = new ubyte[4 + bodyLength];
    size_t offset = 0;
    putLittleEndian(buffer, offset, cast(uint) bodyLength, 4);
    buffer[offset .. offset + 4] = frameMagic[];
    offset += 4;
    putLittleEndian(buffer, offset, protocolVersion, 2);
    putLittleEndian(buffer, offset, 0, 2);
    putLittleEndian(buffer, offset, message.schemaVersion, 4);
    putLittleEndian(buffer, offset, message.type.length, 2);
    buffer[offset .. offset + message.type.length] = cast(const(ubyte)[]) message.type;
    offset += message.type.length;
    buffer[offset .. $] = payload[];
    frame = cast(immutable(ubyte)[]) buffer;
    return ProtocolStatus.success;
}

/// Decodes a frame body, the bytes after the length prefix, with the payload within `budget`.
ProtocolStatus decodeProtocolFrame(const(ubyte)[] frameBody, out ProtocolMessage message,
    const SerializationBudget budget = SerializationBudget.init)
{
    SerializationBudget copy = budget;
    return decodeProtocolFrame(frameBody, message, (const(char)[] type) => copy);
}

/// Decodes a frame body with the payload within the budget `budgetFor` gives for its message type.
ProtocolStatus decodeProtocolFrame(const(ubyte)[] frameBody, out ProtocolMessage message,
    scope SerializationBudget delegate(const(char)[] type) budgetFor)
{
    if (frameBody.length < frameHeaderBytes || frameBody[0 .. 4] != frameMagic[])
    {
        return ProtocolStatus.malformedFrame;
    }
    size_t offset = 4;
    ulong frameVersion = getLittleEndian(frameBody, offset, 2);
    offset += 2;
    message.schemaVersion = cast(uint) getLittleEndian(frameBody, offset, 4);
    size_t typeLength = cast(size_t) getLittleEndian(frameBody, offset, 2);
    if (frameVersion != protocolVersion)
    {
        return ProtocolStatus.schemaMismatch;
    }
    if (frameBody.length < offset + typeLength)
    {
        return ProtocolStatus.malformedFrame;
    }
    message.type = (cast(const(char)[]) frameBody[offset .. offset + typeLength]).idup;
    offset += typeLength;
    if (!validIdentifier(message.type))
    {
        return ProtocolStatus.malformedFrame;
    }
    return decodeProtocolValue(frameBody[offset .. $], message.payload, budgetFor(message.type));
}

private void putLittleEndian(ubyte[] buffer, ref size_t offset, ulong value, size_t width)
{
    foreach (index; 0 .. width)
    {
        buffer[offset + index] = cast(ubyte)(value >> (8 * index));
    }
    offset += width;
}

private ulong getLittleEndian(const(ubyte)[] buffer, ref size_t offset, size_t width)
{
    ulong value = 0;
    foreach (index; 0 .. width)
    {
        value |= cast(ulong) buffer[offset + index] << (8 * index);
    }
    offset += width;
    return value;
}

/// Splits a reliable byte stream into frame bodies. Bytes may arrive in any fragmentation.
struct ProtocolFrameReader
{
    private ubyte[] pending;
    private size_t maximumFrameBytes = defaultMaximumFrameBytes;
    private bool failed;

    this(size_t maximumBytes)
    {
        maximumFrameBytes = maximumBytes;
    }

    /// Appends received bytes.
    void append(const(ubyte)[] bytes)
    {
        if (!failed)
        {
            pending ~= bytes;
        }
    }

    /// Removes the next complete frame body. Returns `success` with an empty body when no frame is
    /// complete yet, and `frameTooLarge` permanently once a frame exceeds the limit.
    ProtocolStatus next(out immutable(ubyte)[] frameBody)
    {
        if (failed)
        {
            return ProtocolStatus.frameTooLarge;
        }
        if (pending.length < 4)
        {
            return ProtocolStatus.success;
        }
        size_t offset = 0;
        size_t bodyLength = cast(size_t) getLittleEndian(pending, offset, 4);
        if (bodyLength > maximumFrameBytes || bodyLength < frameHeaderBytes)
        {
            failed = true;
            pending = null;
            return ProtocolStatus.frameTooLarge;
        }
        if (pending.length < 4 + bodyLength)
        {
            return ProtocolStatus.success;
        }
        frameBody = pending[4 .. 4 + bodyLength].idup;
        pending = pending[4 + bodyLength .. $].dup;
        return ProtocolStatus.success;
    }
}

/// Registry of message types both ends understand. The built-in handshake types are registered
/// when the registry is created; games and modules register their own.
final class ProtocolMessageRegistry
{
    private ProtocolMessageType[string] types;

    this()
    {
        foreach (identifier; [protocolHelloMessage, protocolWelcomeMessage, protocolRejectMessage,
            protocolGoodbyeMessage, protocolCommandMessage, protocolCommandResultMessage])
        {
            types[identifier] = ProtocolMessageType(identifier, 1, ProtocolDelivery.reliable);
        }
    }

    ProtocolStatus register(ProtocolMessageType type)
    {
        if (!validIdentifier(type.identifier) || type.schemaVersion == 0)
        {
            return ProtocolStatus.invalidArgument;
        }
        if ((type.identifier in types) !is null)
        {
            return ProtocolStatus.duplicateMessageType;
        }
        types[type.identifier.idup] = type;
        return ProtocolStatus.success;
    }

    bool lookup(string identifier, out ProtocolMessageType type) const
    {
        if (const(ProtocolMessageType)* found = identifier in types)
        {
            type = *found;
            return true;
        }
        return false;
    }

    /// Checks that `message` names a registered type with its registered schema version.
    ProtocolStatus check(const ProtocolMessage message, out ProtocolMessageType type) const
    {
        if (!lookup(message.type, type))
        {
            return ProtocolStatus.unknownMessageType;
        }
        return type.schemaVersion == message.schemaVersion
            ? ProtocolStatus.success : ProtocolStatus.schemaMismatch;
    }
}

private SerializationWorkload workloadOf(const ProtocolMessageRegistry registry, const(char)[] identifier)
{
    ProtocolMessageType type;
    return registry.lookup(cast(string) identifier, type) ? type.workload : SerializationWorkload.messages;
}

/// Builds the `hello` message a connecting participant sends first.
ProtocolMessage protocolHello(const ProtocolIdentity identity, const ParticipantCredential credential,
    string displayName)
{
    PropertyValue[] packages;
    foreach (ref item; identity.packages)
    {
        packages ~= propMap([PropertyMapEntry("identifier", propString(item.identifier)),
            PropertyMapEntry("version", propString(versionText(item.packageVersion)))]);
    }
    ProtocolMessage message;
    message.type = protocolHelloMessage;
    message.payload = propMap([
        PropertyMapEntry("protocol", propUint(identity.version_)),
        PropertyMapEntry("game", propString(identity.gameIdentifier)),
        PropertyMapEntry("gameVersion", propString(versionText(identity.gameVersion))),
        PropertyMapEntry("packages", propArray(packages)),
        PropertyMapEntry("scheme", propString(credential.scheme)),
        PropertyMapEntry("principal", propString(credential.principal)),
        PropertyMapEntry("secret", propBytes(credential.secret)),
        PropertyMapEntry("displayName", propString(displayName)),
    ]);
    return message;
}

/// Reads a `hello` message. Returns false when a field is missing or has the wrong kind.
bool parseProtocolHello(const ProtocolMessage message, out ProtocolIdentity identity,
    out ParticipantCredential credential, out string displayName)
{
    if (message.type != protocolHelloMessage || message.payload.kind != PropertyValueKind.map)
    {
        return false;
    }
    PropertyValue field;
    if (!propMapGet(message.payload, "protocol", field) || field.kind != PropertyValueKind.unsignedInteger)
    {
        return false;
    }
    identity.version_ = cast(uint) field.unsignedValue;
    identity.gameIdentifier = propMapString(message.payload, "game");
    if (!parseVersion(propMapString(message.payload, "gameVersion"), identity.gameVersion))
    {
        return false;
    }
    if (!propMapGet(message.payload, "packages", field) || field.kind != PropertyValueKind.array)
    {
        return false;
    }
    foreach (ref item; field.arrayValue)
    {
        ProtocolPackage package_;
        package_.identifier = propMapString(item, "identifier");
        if (item.kind != PropertyValueKind.map || package_.identifier.length == 0 ||
            !parseVersion(propMapString(item, "version"), package_.packageVersion))
        {
            return false;
        }
        identity.packages ~= package_;
    }
    credential.scheme = propMapString(message.payload, "scheme");
    credential.principal = propMapString(message.payload, "principal");
    if (propMapGet(message.payload, "secret", field))
    {
        if (field.kind != PropertyValueKind.bytes)
        {
            return false;
        }
        credential.secret = field.bytesValue;
    }
    displayName = propMapString(message.payload, "displayName");
    return true;
}

/// Delivers frames for one transport. Implemented by transport bridges such as the network
/// module's; `connectionHandle` is the transport's own session handle.
interface ProtocolTransport
{
    /// Transport identifier recorded in `ParticipantConnection.transport`.
    string transportIdentifier() const;

    /// Sends one complete frame, including its length prefix.
    ProtocolStatus send(ulong connectionHandle, const(ubyte)[] frame, ProtocolDelivery delivery);

    /// Closes the connection after any queued reliable frames. The transport later reports the
    /// closure through `ProtocolHost.connectionClosed`.
    void close(ulong connectionHandle, ParticipantDisconnectReason reason, string diagnostic);
}

/// Implemented by a transport whose connections carry frames of limited size with some delivery,
/// such as datagrams. Senders that divide content between messages, such as replication, keep
/// each frame within it.
interface ProtocolTransportLimits
{
    /// Largest complete frame, including its length prefix, that the connection carries as one
    /// unit with `delivery`, or 0 when the transport sets no limit of its own.
    size_t frameCapacity(ulong connectionHandle, ProtocolDelivery delivery);
}

/// Handles one registered message type received from a joined participant.
alias ProtocolMessageHandler = void delegate(ParticipantId participant, const ref ProtocolMessage message);

/// Authority side of the shared protocol for one engine context. Transports report connections and
/// frames; the host runs the handshake, which checks the protocol, game and content package
/// versions and authenticates the credential through `ParticipantRegistry`, then dispatches
/// registered messages from joined participants. When Core disconnects a remote participant, for
/// example on a failed authentication or a removal, the host sends `goodbye` and closes its
/// connection. Owner-thread only. Call `close()` before destroying the context.
///
/// Payloads are encoded and decoded within the serialization budgets of the context's
/// configuration (see `bluelava.core.serialization`), for the workload of each message type.
/// Messages received from participants are decoded within the remote budgets, which the
/// deployment may tighten; a message over its budget is refused as a protocol violation.
final class ProtocolHost
{
    private EngineContext engine;
    private ProtocolMessageRegistry messageRegistry;
    private ProtocolIdentity hostIdentity;
    private size_t maximumFrameBytes;
    private SerializationBudgets budgets;
    private ulong budgetRevision = ulong.max;
    private ProtocolTransport[string] transports;
    private bool[ParticipantConnection] openConnections;
    private ProtocolMessageHandler[string] handlers;
    private sulfur_event_subscription lifecycleSubscription;
    private sulfur_event_subscription commandSubscription;
    private bool[ulong] remoteCommandTickets;

    this(EngineContext context, ProtocolIdentity identity, ProtocolMessageRegistry registry = null,
        size_t maximumBytes = defaultMaximumFrameBytes)
    {
        engine = context;
        hostIdentity = identity;
        messageRegistry = registry is null ? new ProtocolMessageRegistry() : registry;
        maximumFrameBytes = maximumBytes;
        cast(void) engine.registerEvent(&participantLifecycleEventType, 0, &onParticipantLifecycle,
            cast(void*) this, &lifecycleSubscription);
        cast(void) engine.registerEvent(&commandResultEventType, 0, &onCommandResult,
            cast(void*) this, &commandSubscription);
        handlers[protocolCommandMessage] = &handleCommand;
        handlers[protocolGoodbyeMessage] = &handleGoodbye;
    }

    ProtocolMessageRegistry messages()
    {
        return messageRegistry;
    }

    const(ProtocolIdentity) identity() const
    {
        return hostIdentity;
    }

    size_t frameLimit() const
    {
        return maximumFrameBytes;
    }

    /// The serialization budgets in effect, resolved from the context's configuration.
    SerializationBudgets serializationBudgets()
    {
        if (!engine.isDestroyed() && engine.configuration().revision() != budgetRevision)
        {
            budgetRevision = engine.configuration().revision();
            budgets = resolveSerializationBudgets(engine.configuration());
        }
        return budgets;
    }

    /// Largest frame, including its length prefix, that a message with `delivery` to `participant`
    /// should use: the protocol frame limit, lowered to what the transport carries as one unit.
    /// Returns 0 when the participant is not connected.
    size_t frameCapacity(ParticipantId participant, ProtocolDelivery delivery)
    {
        ParticipantInfo info;
        if (!engine.participants().find(participant, info) || info.kind != ParticipantKind.remote ||
            (info.connection in openConnections) is null)
        {
            return 0;
        }
        size_t capacity = 4 + maximumFrameBytes;
        ProtocolTransport* transport = info.connection.transport in transports;
        if (transport !is null)
        {
            if (auto limited = cast(ProtocolTransportLimits) *transport)
            {
                size_t carried = limited.frameCapacity(info.connection.handle, delivery);
                if (carried != 0 && carried < capacity)
                {
                    capacity = carried;
                }
            }
        }
        return capacity;
    }

    /// Stops listening for participant changes. Transports should be detached first.
    void close()
    {
        foreach (subscription; [lifecycleSubscription, commandSubscription])
        {
            if (subscription != 0 && !engine.isDestroyed())
            {
                cast(void) engine.unregisterEvent(subscription);
            }
        }
        lifecycleSubscription = 0;
        commandSubscription = 0;
        remoteCommandTickets = null;
        transports = null;
        openConnections = null;
    }

    ProtocolStatus attachTransport(ProtocolTransport transport)
    {
        if (transport is null || !validIdentifier(transport.transportIdentifier()))
        {
            return ProtocolStatus.invalidArgument;
        }
        transports[transport.transportIdentifier().idup] = transport;
        return ProtocolStatus.success;
    }

    void detachTransport(string transportIdentifier)
    {
        transports.remove(transportIdentifier);
    }

    /// Registers the handler for a registered message type, replacing any earlier handler.
    ProtocolStatus registerHandler(string messageType, ProtocolMessageHandler handler)
    {
        ProtocolMessageType type;
        if (handler is null || !messageRegistry.lookup(messageType, type))
        {
            return ProtocolStatus.unknownMessageType;
        }
        handlers[messageType.idup] = handler;
        return ProtocolStatus.success;
    }

    /// A transport accepted a connection. Adds a `connecting` remote participant for it.
    ParticipantStatus connectionOpened(ProtocolTransport transport, ulong connectionHandle,
        out ParticipantId participant)
    {
        auto connection = ParticipantConnection(transport.transportIdentifier(), connectionHandle);
        ParticipantStatus status = engine.participants().addRemote(connection, participant);
        if (status == ParticipantStatus.success)
        {
            openConnections[ParticipantConnection(connection.transport.idup, connectionHandle)] = true;
        }
        return status;
    }

    /// A transport closed a connection, cleanly or because it failed.
    void connectionClosed(ProtocolTransport transport, ulong connectionHandle, bool failed)
    {
        auto connection = ParticipantConnection(transport.transportIdentifier(), connectionHandle);
        openConnections.remove(connection);
        ParticipantId participant;
        if (engine.participants().findByConnection(connection, participant))
        {
            cast(void) engine.participants().completeDisconnect(participant, failed
                ? ParticipantDisconnectReason.transportFailed
                : ParticipantDisconnectReason.transportClosed);
        }
    }

    /// A transport received one frame body on a connection.
    void receive(ProtocolTransport transport, ulong connectionHandle, const(ubyte)[] frameBody)
    {
        auto connection = ParticipantConnection(transport.transportIdentifier(), connectionHandle);
        ParticipantId participant;
        if ((connection in openConnections) is null ||
            !engine.participants().findByConnection(connection, participant))
        {
            return;
        }
        ParticipantInfo info;
        cast(void) engine.participants().find(participant, info);

        ProtocolMessage message;
        ProtocolMessageType type;
        SerializationBudgets limits = serializationBudgets();
        ProtocolStatus decoded = decodeProtocolFrame(frameBody, message,
            (const(char)[] identifier) => limits.remote(workloadOf(messageRegistry, identifier)));
        if (decoded == ProtocolStatus.serializationBudgetExceeded)
        {
            refuse(participant, info, ParticipantDisconnectReason.protocolViolation,
                "message exceeds the serialization budget");
            return;
        }
        if (decoded != ProtocolStatus.success || messageRegistry.check(message, type) != ProtocolStatus.success)
        {
            refuse(participant, info, ParticipantDisconnectReason.protocolViolation,
                "malformed or unknown message");
            return;
        }
        if (info.state == ParticipantState.connecting)
        {
            handleHello(participant, info, message);
            return;
        }
        ProtocolMessageHandler* handler = message.type in handlers;
        if (info.state != ParticipantState.joined || handler is null)
        {
            refuse(participant, info, ParticipantDisconnectReason.protocolViolation,
                "message '" ~ message.type ~ "' is not accepted now");
            return;
        }
        (*handler)(participant, message);
    }

    /// Sends a registered message to a participant over its connection.
    ProtocolStatus send(ParticipantId participant, const ProtocolMessage message)
    {
        ParticipantInfo info;
        if (!engine.participants().find(participant, info) || info.kind != ParticipantKind.remote ||
            (info.connection in openConnections) is null)
        {
            return ProtocolStatus.notConnected;
        }
        return sendTo(info.connection, message);
    }

    private ProtocolStatus sendTo(const ParticipantConnection connection, const ProtocolMessage message)
    {
        ProtocolMessageType type;
        ProtocolStatus status = messageRegistry.check(message, type);
        if (status != ProtocolStatus.success)
        {
            return status;
        }
        ProtocolTransport* transport = connection.transport in transports;
        if (transport is null)
        {
            return ProtocolStatus.notConnected;
        }
        immutable(ubyte)[] frame;
        status = encodeProtocolFrame(message, frame, maximumFrameBytes,
            serializationBudgets().local(type.workload));
        if (status != ProtocolStatus.success)
        {
            return status;
        }
        return (*transport).send(connection.handle, frame, type.delivery);
    }

    /// A joined participant leaves on request.
    private void handleGoodbye(ParticipantId participant, const ref ProtocolMessage message)
    {
        cast(void) engine.participants().beginDisconnect(participant, ParticipantDisconnectReason.requested);
    }

    /// Submits a `command` message to the context's `CommandProcessor` for the participant. A
    /// refusal is answered at once with `commandResult`; a queued command is answered when applied.
    private void handleCommand(ParticipantId participant, const ref ProtocolMessage message)
    {
        if (message.payload.kind != PropertyValueKind.map)
        {
            sendCommandResult(participant, 0, CommandStatus.invalidArgument, "malformed command");
            return;
        }
        string domainIdentifier = propMapString(message.payload, "domain");
        ulong sequence = propMapUint(message.payload, "sequence");
        EntityReference target;
        NetworkEntityId networkEntity = NetworkEntityId(propMapUint(message.payload, "networkEntity"));
        if (networkEntity.valid() && !engine.networkEntities().resolve(networkEntity, target))
        {
            sendCommandResult(participant, sequence, CommandStatus.entityNotFound,
                "unknown network entity");
            return;
        }
        PropertyValue payload;
        if (!propMapGet(message.payload, "payload", payload))
        {
            payload = propMap(null);
        }
        ulong ticket;
        string diagnostic;
        CommandStatus status = engine.commands().submit(participant, domainIdentifier,
            propMapString(message.payload, "command"), target, payload, sequence, ticket, diagnostic);
        if (status == CommandStatus.queued)
        {
            remoteCommandTickets[ticket] = true;
            return;
        }
        sendCommandResult(participant, sequence, status, diagnostic);
    }

    private void sendCommandResult(ParticipantId participant, ulong sequence, CommandStatus status,
        string diagnostic)
    {
        ProtocolMessage result;
        result.type = protocolCommandResultMessage;
        result.payload = propMap([
            PropertyMapEntry("sequence", propUint(sequence)),
            PropertyMapEntry("status", propUint(status)),
            PropertyMapEntry("diagnostic", propString(diagnostic)),
        ]);
        cast(void) send(participant, result);
    }

    private void commandApplied(const CommandResultEvent event)
    {
        if ((event.ticket in remoteCommandTickets) is null)
        {
            return;
        }
        remoteCommandTickets.remove(event.ticket);
        CommandOutcome outcome;
        string diagnostic;
        if (engine.commands().outcome(event.ticket, outcome))
        {
            diagnostic = outcome.diagnostic;
        }
        sendCommandResult(ParticipantId(event.participant), event.clientSequence, event.status, diagnostic);
    }

    private extern(C) static sulfur_event_flow onCommandResult(const(void)* payload, void* user)
    {
        try
        {
            auto host = cast(ProtocolHost) user;
            auto event = *cast(const(CommandResultEvent)*) payload;
            if (event.contextIdentifier == host.engine.id())
            {
                host.commandApplied(event);
            }
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava.protocol: could not send a command result: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private void handleHello(ParticipantId participant, const ParticipantInfo info,
        const ProtocolMessage message)
    {
        ProtocolIdentity remoteIdentity;
        ParticipantCredential credential;
        string displayName;
        if (!parseProtocolHello(message, remoteIdentity, credential, displayName))
        {
            refuse(participant, info, ParticipantDisconnectReason.protocolViolation,
                "the first message must be a valid hello");
            return;
        }
        string difference = hostIdentity.mismatch(remoteIdentity);
        if (difference !is null)
        {
            refuse(participant, info, ParticipantDisconnectReason.incompatibleVersion, difference);
            return;
        }
        ParticipantRegistry registry = engine.participants();
        cast(void) registry.beginAuthentication(participant);
        cast(void) registry.setDisplayName(participant, displayName);
        AuthenticationResult result;
        ParticipantStatus status = registry.authenticate(participant, credential, result);
        if (status == ParticipantStatus.authenticationUnavailable)
        {
            refuse(participant, info, ParticipantDisconnectReason.authenticationFailed,
                "authentication is unavailable");
            return;
        }
        if (status != ParticipantStatus.success)
        {
            // The registry disconnected the participant; the lifecycle handler closes it.
            return;
        }
        ParticipantInfo joined;
        cast(void) registry.find(participant, joined);
        PropertyValue[] permissions;
        foreach (permission; joined.permissions)
        {
            permissions ~= propString(permission);
        }
        ProtocolMessage welcome;
        welcome.type = protocolWelcomeMessage;
        welcome.payload = propMap([
            PropertyMapEntry("participant", propUint(participant.value)),
            PropertyMapEntry("principal", propString(joined.principal)),
            PropertyMapEntry("permissions", propArray(permissions)),
        ]);
        cast(void) sendTo(joined.connection, welcome);
    }

    private void refuse(ParticipantId participant, const ParticipantInfo info,
        ParticipantDisconnectReason reason, string diagnostic)
    {
        ParticipantRegistry registry = engine.participants();
        if (info.state == ParticipantState.disconnecting || info.state == ParticipantState.disconnected)
        {
            return;
        }
        pendingDiagnostic = diagnostic;
        scope (exit) pendingDiagnostic = null;
        cast(void) registry.beginDisconnect(participant, reason);
    }

    private string pendingDiagnostic;

    private void closeConnection(const ParticipantLifecycleEvent event)
    {
        string transportName = event.transport[].ptr.fromStringz.idup;
        auto connection = ParticipantConnection(transportName, event.connectionHandle);
        if ((connection in openConnections) is null)
        {
            return;
        }
        openConnections.remove(connection);
        ProtocolTransport* transport = transportName in transports;
        if (transport is null)
        {
            return;
        }
        ProtocolMessage goodbye;
        goodbye.type = event.previousState == ParticipantState.connecting ||
            event.previousState == ParticipantState.authenticating
            ? protocolRejectMessage : protocolGoodbyeMessage;
        goodbye.payload = propMap([
            PropertyMapEntry("reason", propUint(event.reason)),
            PropertyMapEntry("diagnostic", propString(pendingDiagnostic)),
        ]);
        immutable(ubyte)[] frame;
        if (encodeProtocolFrame(goodbye, frame, maximumFrameBytes) == ProtocolStatus.success)
        {
            cast(void) (*transport).send(connection.handle, frame, ProtocolDelivery.reliable);
        }
        // A `disconnecting` participant becomes `disconnected` when the transport reports the
        // closure through `connectionClosed`; its recorded reason is kept.
        (*transport).close(connection.handle, event.reason, pendingDiagnostic);
    }

    private extern(C) static sulfur_event_flow onParticipantLifecycle(const(void)* payload, void* user)
    {
        try
        {
            auto host = cast(ProtocolHost) user;
            auto event = *cast(const(ParticipantLifecycleEvent)*) payload;
            if (event.kind == ParticipantKind.remote &&
                (event.currentState == ParticipantState.disconnecting ||
                    event.currentState == ParticipantState.disconnected))
            {
                host.closeConnection(event);
            }
        }
        catch (Exception error)
        {
            try
            {
                stderr.writeln("bluelava.protocol: could not close a participant connection: ", error.msg);
            }
            catch (Exception)
            {
            }
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

/// Sends frames from the participant side of one connection, for example over a Sulfur network
/// client session. Frames are complete and include their length prefix.
interface ProtocolClientTransport
{
    ProtocolStatus send(const(ubyte)[] frame, ProtocolDelivery delivery);

    /// Closes the connection after any queued reliable frames.
    void close();
}

/// Opens the connections a `ProtocolClient` uses, for example the network module's client bridge.
/// Once a connection is open the link calls `ProtocolClient.connectionOpened`, delivers frame
/// bodies to `ProtocolClient.receive`, and reports the closure through `transportClosed`.
interface ProtocolClientLink
{
    /// Starts connecting. Opening again after a closure reconnects.
    ProtocolStatus openLink(out string diagnostic);

    /// Closes any connection and releases the link's resources.
    void closeLink();

    /// A connection is being opened, but the client has not been told yet.
    bool linkOpening() const;

    /// Why the last connection attempt or connection failed, as the transport reported it.
    string linkDiagnostic() const;
}

enum ProtocolClientState : uint
{
    idle = 0,
    /// `hello` sent; waiting for `welcome`.
    connecting,
    joined,
    closed,
}

/// Handles one registered message type received by a client.
alias ProtocolClientHandler = void delegate(const ref ProtocolMessage message);

/// Participant side of the shared protocol for one connection. It sends `hello`, records the
/// participant identifier and permissions from `welcome`, closes on `reject` or `goodbye`, and
/// dispatches other registered messages to handlers. It needs no engine context, so headless
/// tools and replicas use it alike. Owner-thread only.
final class ProtocolClient
{
    private ProtocolMessageRegistry messageRegistry;
    private ProtocolIdentity clientIdentity;
    private size_t maximumFrameBytes;
    private ProtocolClientTransport transport;
    private ProtocolClientHandler[string] handlers;
    private ProtocolClientState currentState;
    private ParticipantId participantId;
    private string participantPrincipal;
    private string[] grantedPermissions;
    private ParticipantDisconnectReason endReason;
    private string endDiagnostic;
    private ParticipantCredential storedCredential;
    private string storedDisplayName;
    private SerializationBudgets budgets;

    this(ProtocolIdentity identity, ProtocolMessageRegistry registry = null,
        size_t maximumBytes = defaultMaximumFrameBytes)
    {
        clientIdentity = identity;
        messageRegistry = registry is null ? new ProtocolMessageRegistry() : registry;
        maximumFrameBytes = maximumBytes;
    }

    /// Sets the serialization budgets for this client's messages, normally those its context's
    /// configuration resolves to. Until set, Sulfur's default budgets apply.
    void setSerializationBudgets(const SerializationBudgets value)
    {
        budgets = value;
    }

    SerializationBudgets serializationBudgets() const
    {
        return budgets;
    }

    ProtocolMessageRegistry messages()
    {
        return messageRegistry;
    }

    ProtocolClientState state() const
    {
        return currentState;
    }

    /// The identifier the authority gave this participant in `welcome`.
    ParticipantId participant() const
    {
        return participantId;
    }

    string principal() const
    {
        return participantPrincipal;
    }

    const(string)[] permissions() const
    {
        return grantedPermissions;
    }

    /// Why the connection ended, from `reject` or `goodbye`, or a local protocol or transport failure.
    ParticipantDisconnectReason closeReason() const
    {
        return endReason;
    }

    string closeDiagnostic() const
    {
        return endDiagnostic;
    }

    /// Sends `hello` over a newly opened connection.
    ProtocolStatus connect(ProtocolClientTransport connection, const ParticipantCredential credential,
        string displayName)
    {
        if (connection is null)
        {
            return ProtocolStatus.invalidArgument;
        }
        if (currentState == ProtocolClientState.connecting || currentState == ProtocolClientState.joined)
        {
            return ProtocolStatus.invalidArgument;
        }
        transport = connection;
        participantId = ParticipantId.init;
        endReason = ParticipantDisconnectReason.none;
        endDiagnostic = null;
        currentState = ProtocolClientState.connecting;
        ProtocolStatus status = sendMessage(protocolHello(clientIdentity, credential, displayName));
        if (status != ProtocolStatus.success)
        {
            finish(ParticipantDisconnectReason.transportFailed, "could not send hello");
        }
        return status;
    }

    /// Sets the credential and display name that `connectionOpened` presents, for connections a
    /// `ProtocolClientLink` opens later, including reconnections.
    void setCredential(const ParticipantCredential credential, string displayName)
    {
        storedCredential = ParticipantCredential(credential.scheme.idup, credential.principal.idup,
            credential.secret.idup);
        storedDisplayName = displayName.idup;
    }

    /// A link opened a connection for this client: sends `hello` with the stored credential.
    ProtocolStatus connectionOpened(ProtocolClientTransport connection)
    {
        return connect(connection, storedCredential, storedDisplayName);
    }

    /// Registers the handler for a registered message type, replacing any earlier handler.
    ProtocolStatus registerHandler(string messageType, ProtocolClientHandler handler)
    {
        ProtocolMessageType type;
        if (handler is null || !messageRegistry.lookup(messageType, type))
        {
            return ProtocolStatus.unknownMessageType;
        }
        handlers[messageType.idup] = handler;
        return ProtocolStatus.success;
    }

    /// The transport received one frame body. A malformed frame or an unexpected message closes
    /// the connection with reason `protocolViolation`. Registered messages without a handler are
    /// ignored.
    void receive(const(ubyte)[] frameBody)
    {
        if (currentState != ProtocolClientState.connecting && currentState != ProtocolClientState.joined)
        {
            return;
        }
        ProtocolMessage message;
        ProtocolMessageType type;
        ProtocolStatus decoded = decodeProtocolFrame(frameBody, message,
            (const(char)[] identifier) => budgets.local(workloadOf(messageRegistry, identifier)));
        if (decoded == ProtocolStatus.serializationBudgetExceeded)
        {
            violation("message exceeds the serialization budget");
            return;
        }
        if (decoded != ProtocolStatus.success || messageRegistry.check(message, type) != ProtocolStatus.success)
        {
            violation("malformed or unknown message");
            return;
        }
        if (message.type == protocolRejectMessage || message.type == protocolGoodbyeMessage)
        {
            finish(cast(ParticipantDisconnectReason) propMapUint(message.payload, "reason"),
                propMapString(message.payload, "diagnostic"));
            return;
        }
        if (currentState == ProtocolClientState.connecting)
        {
            if (message.type != protocolWelcomeMessage)
            {
                violation("the first message must be welcome");
                return;
            }
            participantId = ParticipantId(propMapUint(message.payload, "participant"));
            participantPrincipal = propMapString(message.payload, "principal");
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
            currentState = ProtocolClientState.joined;
        }
        if (ProtocolClientHandler* handler = message.type in handlers)
        {
            (*handler)(message);
        }
    }

    /// Sends a registered message. Only valid once joined.
    ProtocolStatus send(const ProtocolMessage message)
    {
        if (currentState != ProtocolClientState.joined)
        {
            return ProtocolStatus.notConnected;
        }
        return sendMessage(message);
    }

    /// Sends `goodbye` and closes the connection.
    void disconnect()
    {
        if (currentState != ProtocolClientState.connecting && currentState != ProtocolClientState.joined)
        {
            return;
        }
        ProtocolMessage goodbye;
        goodbye.type = protocolGoodbyeMessage;
        goodbye.payload = propMap([
            PropertyMapEntry("reason", propUint(ParticipantDisconnectReason.requested)),
            PropertyMapEntry("diagnostic", propString("")),
        ]);
        cast(void) sendMessage(goodbye);
        finish(ParticipantDisconnectReason.requested, null);
    }

    /// The transport reports that the connection closed.
    void transportClosed(bool failed)
    {
        if (currentState == ProtocolClientState.connecting || currentState == ProtocolClientState.joined)
        {
            currentState = ProtocolClientState.closed;
            endReason = failed ? ParticipantDisconnectReason.transportFailed
                : ParticipantDisconnectReason.transportClosed;
            transport = null;
        }
    }

    private ProtocolStatus sendMessage(const ProtocolMessage message)
    {
        ProtocolMessageType type;
        ProtocolStatus status = messageRegistry.check(message, type);
        if (status != ProtocolStatus.success)
        {
            return status;
        }
        if (transport is null)
        {
            return ProtocolStatus.notConnected;
        }
        immutable(ubyte)[] frame;
        status = encodeProtocolFrame(message, frame, maximumFrameBytes, budgets.local(type.workload));
        if (status != ProtocolStatus.success)
        {
            return status;
        }
        return transport.send(frame, type.delivery);
    }

    private void violation(string diagnostic)
    {
        finish(ParticipantDisconnectReason.protocolViolation, diagnostic);
    }

    private void finish(ParticipantDisconnectReason reason, string diagnostic)
    {
        currentState = ProtocolClientState.closed;
        endReason = reason;
        endDiagnostic = diagnostic;
        if (transport !is null)
        {
            transport.close();
            transport = null;
        }
    }
}

private const(char)[] fromStringz(const(char)* text)
{
    import core.stdc.string : strlen;
    return text[0 .. strlen(text)];
}
