// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.protocol;

import bluelava.core.authentication : ParticipantCredential;
import bluelava.core.module_descriptors : BlueLavaEngineVersion;
import bluelava.core.persistence_model : persistencePatternMatches, propArray, propBool, propBytes,
    propFloat, propMap, propMapGet, propMapString, propMapUint, propString, propUint;
import bluelava.core.protocol : ProtocolMessage, ProtocolMessageRegistry, ProtocolMessageType,
    ProtocolDelivery, protocolVersion;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, validIdentifier;
import std.conv : to;

/// Schema version of the administration messages. Gameplay protocol compatibility is unchanged.
enum uint adminProtocolVersion = 1;

enum adminHelloMessage = "bluelava.admin.hello";
enum adminWelcomeMessage = "bluelava.admin.welcome";
enum adminRejectMessage = "bluelava.admin.reject";
enum adminRequestMessage = "bluelava.admin.request";
enum adminResponseMessage = "bluelava.admin.response";
enum adminCompleteMessage = "bluelava.admin.complete";
enum adminGoodbyeMessage = "bluelava.admin.goodbye";

enum adminStatusPermission = "admin.status";
enum adminParticipantReadPermission = "admin.participant.read";
enum adminParticipantManagePermission = "admin.participant.manage";
enum adminAdmissionManagePermission = "admin.admission.manage";
enum adminDomainReadPermission = "admin.domain.read";
enum adminDomainManagePermission = "admin.domain.manage";
enum adminSessionManagePermission = "admin.session.manage";
enum adminPersistenceReadPermission = "admin.persistence.read";
enum adminPersistenceManagePermission = "admin.persistence.manage";
enum adminConfigurationReadPermission = "admin.configuration.read";
enum adminShutdownPermission = "admin.shutdown";
enum adminAllPermission = "admin.*";

enum AdminStatus : uint
{
    success = 0,
    denied = 1,
    invalid = 2,
    unavailable = 3,
    failed = 4,
    /// Accepted for later completion. This is not a successful persist or a completed shutdown.
    accepted = 5,
    confirmationRequired = 6,
}

string adminStatusText(AdminStatus status)
{
    final switch (status)
    {
    case AdminStatus.success: return "success";
    case AdminStatus.denied: return "denied";
    case AdminStatus.invalid: return "invalid";
    case AdminStatus.unavailable: return "unavailable";
    case AdminStatus.failed: return "failed";
    case AdminStatus.accepted: return "accepted";
    case AdminStatus.confirmationRequired: return "confirmation required";
    }
}

/// Registers the administration messages on a protocol registry. Gameplay hello is left as it is.
void registerAdminMessages(ProtocolMessageRegistry registry)
{
    foreach (identifier; [adminHelloMessage, adminWelcomeMessage, adminRejectMessage,
        adminRequestMessage, adminResponseMessage, adminCompleteMessage, adminGoodbyeMessage])
    {
        cast(void) registry.register(ProtocolMessageType(identifier, adminProtocolVersion,
            ProtocolDelivery.reliable));
    }
}

/// Whether `granted` allows `permission`, including a trailing `*` prefix grant.
bool adminPermissionAllows(const(string)[] granted, string permission)
{
    if (permission.length == 0)
    {
        return false;
    }
    foreach (item; granted)
    {
        if (persistencePatternMatches(item, permission))
        {
            return true;
        }
    }
    return false;
}

/// Permission required to perform `operation`, or null when the operation is unknown.
string adminOperationPermission(string operation)
{
    switch (operation)
    {
    case "status":
    case "module.list":
    case "package.list":
        return adminStatusPermission;
    case "participant.list":
    case "participant.inspect":
        return adminParticipantReadPermission;
    case "participant.disconnect":
        return adminParticipantManagePermission;
    case "admission.status":
    case "admission.open":
    case "admission.close":
        return adminAdmissionManagePermission;
    case "domain.list":
    case "domain.inspect":
        return adminDomainReadPermission;
    case "domain.start":
    case "domain.pause":
    case "domain.resume":
    case "domain.stop":
    case "domain.timeScale":
        return adminDomainManagePermission;
    case "session.status":
    case "session.new":
    case "session.pause":
    case "session.resume":
    case "session.end":
    case "session.continue":
        return adminSessionManagePermission;
    case "save.list":
    case "save.inspect":
        return adminPersistenceReadPermission;
    case "save.create":
    case "save.restore":
        return adminPersistenceManagePermission;
    case "configuration.list":
    case "configuration.inspect":
        return adminConfigurationReadPermission;
    case "shutdown":
        return adminShutdownPermission;
    default:
        return null;
    }
}

/// Operations that replace or terminate authoritative state, or disconnect someone.
bool adminOperationRequiresConfirmation(string operation)
{
    switch (operation)
    {
    case "participant.disconnect":
    case "admission.close":
    case "domain.stop":
    case "session.new":
    case "session.end":
    case "session.continue":
    case "save.restore":
    case "shutdown":
        return true;
    default:
        return false;
    }
}

bool adminOperationMutates(string operation)
{
    switch (operation)
    {
    case "participant.disconnect":
    case "admission.open":
    case "admission.close":
    case "domain.start":
    case "domain.pause":
    case "domain.resume":
    case "domain.stop":
    case "domain.timeScale":
    case "session.new":
    case "session.pause":
    case "session.resume":
    case "session.end":
    case "session.continue":
    case "save.create":
    case "save.restore":
    case "shutdown":
        return true;
    default:
        return false;
    }
}

struct AdminReply
{
    string requestId;
    AdminStatus status;
    PropertyValue result;
    string diagnostic;
    bool completion;
}

ProtocolMessage adminHello(const ParticipantCredential credential, string displayName)
{
    ProtocolMessage message;
    message.type = adminHelloMessage;
    message.schemaVersion = adminProtocolVersion;
    message.payload = propMap([
        PropertyMapEntry("protocolVersion", propUint(protocolVersion)),
        PropertyMapEntry("adminVersion", propUint(adminProtocolVersion)),
        PropertyMapEntry("engineMajor", propUint(BlueLavaEngineVersion.major)),
        PropertyMapEntry("engineMinor", propUint(BlueLavaEngineVersion.minor)),
        PropertyMapEntry("enginePatch", propUint(BlueLavaEngineVersion.patch)),
        PropertyMapEntry("scheme", propString(credential.scheme)),
        PropertyMapEntry("principal", propString(credential.principal)),
        PropertyMapEntry("secret", propBytes(credential.secret)),
        PropertyMapEntry("displayName", propString(displayName)),
    ]);
    return message;
}

ProtocolMessage adminRequest(string requestId, string operation, PropertyValue parameters)
{
    ProtocolMessage message;
    message.type = adminRequestMessage;
    message.schemaVersion = adminProtocolVersion;
    message.payload = propMap([
        PropertyMapEntry("requestId", propString(requestId)),
        PropertyMapEntry("operation", propString(operation)),
        PropertyMapEntry("schemaVersion", propUint(adminProtocolVersion)),
        PropertyMapEntry("parameters", parameters),
    ]);
    return message;
}

ProtocolMessage adminReplyMessage(const AdminReply reply)
{
    ProtocolMessage message;
    message.type = reply.completion ? adminCompleteMessage : adminResponseMessage;
    message.schemaVersion = adminProtocolVersion;
    message.payload = propMap([
        PropertyMapEntry("requestId", propString(reply.requestId)),
        PropertyMapEntry("status", propUint(reply.status)),
        PropertyMapEntry("result", reply.result.kind == PropertyValueKind.map ? reply.result : propMap(null)),
        PropertyMapEntry("diagnostic", propString(reply.diagnostic)),
    ]);
    return message;
}

bool adminParameterBool(const PropertyValue parameters, string key)
{
    PropertyValue value;
    return propMapGet(parameters, key, value) && value.kind == PropertyValueKind.boolean &&
        value.booleanValue;
}

string adminParameterString(const PropertyValue parameters, string key)
{
    PropertyValue value;
    if (!propMapGet(parameters, key, value) || value.kind != PropertyValueKind.string)
    {
        return null;
    }
    return value.stringValue;
}

ulong adminParameterUint(const PropertyValue parameters, string key, ulong fallback)
{
    PropertyValue value;
    if (!propMapGet(parameters, key, value))
    {
        return fallback;
    }
    if (value.kind == PropertyValueKind.unsignedInteger)
    {
        return value.unsignedValue;
    }
    if (value.kind == PropertyValueKind.signedInteger && value.signedValue >= 0)
    {
        return cast(ulong) value.signedValue;
    }
    return fallback;
}

bool adminParameterFloat(const PropertyValue parameters, string key, out double value)
{
    PropertyValue found;
    if (!propMapGet(parameters, key, found))
    {
        return false;
    }
    if (found.kind == PropertyValueKind.floatingPoint)
    {
        value = found.floatingValue;
        return true;
    }
    if (found.kind == PropertyValueKind.string)
    {
        try
        {
            import std.conv : to;
            value = found.stringValue.to!double;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }
    return false;
}

/// Pages `items` using `offset` and `limit` parameters. `limit` defaults to 50 and is capped at 200.
T[] adminPage(T)(T[] items, const PropertyValue parameters, out size_t total)
{
    total = items.length;
    size_t offset = cast(size_t) adminParameterUint(parameters, "offset", 0);
    size_t limit = cast(size_t) adminParameterUint(parameters, "limit", 50);
    if (limit == 0 || limit > 200)
    {
        limit = 50;
    }
    if (offset > items.length)
    {
        offset = items.length;
    }
    size_t end = offset + limit;
    if (end > items.length)
    {
        end = items.length;
    }
    return items[offset .. end].dup;
}

PropertyValue adminUnavailable(string why)
{
    return propMap([
        PropertyMapEntry("available", propBool(false)),
        PropertyMapEntry("reason", propString(why)),
    ]);
}

PropertyValue adminAvailable(PropertyValue value)
{
    return propMap([
        PropertyMapEntry("available", propBool(true)),
        PropertyMapEntry("value", value),
    ]);
}

bool adminSettingIsConfidential(string identifier, bool policyConfidential)
{
    if (policyConfidential)
    {
        return true;
    }
    import std.string : toLower;
    string name = identifier.toLower();
    foreach (word; ["secret", "password", "privatekey", "private-key", "credential", "digest", "token"])
    {
        import std.algorithm.searching : canFind;
        if (name.canFind(word))
        {
            return true;
        }
    }
    return false;
}

bool validAdminRequestId(string requestId)
{
    return validIdentifier(requestId) && requestId.length <= 64;
}

/// Describes an administration compatibility failure, or null when the hello may proceed.
/// Game identifier and content packages are not compared.
string adminCompatibilityFailure(const PropertyValue payload)
{
    PropertyValue versionValue;
    if (!propMapGet(payload, "protocolVersion", versionValue) ||
        versionValue.kind != PropertyValueKind.unsignedInteger ||
        versionValue.unsignedValue != protocolVersion)
    {
        return "administration protocol version is not " ~ protocolVersion.to!string;
    }
    PropertyValue adminVersion;
    if (!propMapGet(payload, "adminVersion", adminVersion) ||
        adminVersion.kind != PropertyValueKind.unsignedInteger ||
        adminVersion.unsignedValue != adminProtocolVersion)
    {
        return "administration schema version is not " ~ adminProtocolVersion.to!string;
    }
    PropertyValue major;
    PropertyValue minor;
    if (!propMapGet(payload, "engineMajor", major) || !propMapGet(payload, "engineMinor", minor) ||
        major.kind != PropertyValueKind.unsignedInteger ||
        minor.kind != PropertyValueKind.unsignedInteger ||
        major.unsignedValue != BlueLavaEngineVersion.major ||
        minor.unsignedValue != BlueLavaEngineVersion.minor)
    {
        return "engine version is not " ~ BlueLavaEngineVersion.major.to!string ~ "." ~
            BlueLavaEngineVersion.minor.to!string;
    }
    return null;
}

AdminReply adminReadReply(const ProtocolMessage message)
{
    AdminReply reply;
    reply.completion = message.type == adminCompleteMessage;
    reply.requestId = propMapString(message.payload, "requestId");
    reply.status = cast(AdminStatus) propMapUint(message.payload, "status");
    PropertyValue result;
    if (propMapGet(message.payload, "result", result))
    {
        reply.result = result;
    }
    reply.diagnostic = propMapString(message.payload, "diagnostic");
    return reply;
}

unittest
{
    assert(adminPermissionAllows(["admin.*"], adminShutdownPermission));
    assert(adminPermissionAllows(["admin.status"], adminStatusPermission));
    assert(!adminPermissionAllows(["admin.status"], adminShutdownPermission));
    assert(adminOperationPermission("participant.disconnect") == adminParticipantManagePermission);
    assert(adminOperationRequiresConfirmation("shutdown"));
    assert(!adminOperationRequiresConfirmation("status"));
    assert(adminSettingIsConfidential("authentication.tokenDigest", false));
    assert(!adminSettingIsConfidential("window.width", false));

    PropertyValue hello = adminHello(ParticipantCredential("token", "ada", [1, 2, 3]), "Ada").payload;
    assert(adminCompatibilityFailure(hello) is null);
    PropertyValue[] entries;
    foreach (entry; hello.mapValue)
    {
        if (entry.key != "engineMinor")
        {
            entries ~= PropertyMapEntry(entry.key, entry.value);
        }
    }
    entries ~= PropertyMapEntry("engineMinor", propUint(BlueLavaEngineVersion.minor + 1));
    assert(adminCompatibilityFailure(propMap(entries)) !is null);
}
