// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Serialization budgets for Sulfur Embed's portable value encoding.
///
/// Every portable encode and decode in Blue Lava runs within a budget: the most value nodes, the
/// deepest nesting, the most encoded bytes and the most decoded memory one value may use. Budgets
/// are settings of the existing configuration system, one set per workload, so a game sets the
/// budgets it needs in its manifest or its game-developer configuration. Remote input is decoded
/// within the workload budget further limited by the deployment's `serialization.remote.*`
/// settings, which can only tighten it. Nothing received from a participant or a script changes
/// the receiving side's budget, and the settings accept no user, modification or runtime override.
///
/// Budgets limit what one value may use; they are never used to size an allocation. Framing,
/// transport and message limits stay separate (see `bluelava.core.protocol`).
module bluelava.core.serialization;

import bluelava.core.configuration : ConfigurationManager;
import bluelava.core.manifest : ConfigurationScope, ConfigurationSettingPolicy, ManifestStatus;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.sulfur.native;
import std.conv : to;

/// Kinds of work that serialize portable values, each with its own budget.
enum SerializationWorkload : uint
{
    /// Gameplay communication: protocol handshake, commands and game messages.
    messages = 0,
    /// Replication snapshots, updates and state.
    replication,
    /// Values passed into and out of script contexts.
    scripting,
    /// Other structured data encoded with the portable encoding.
    data,
}

/// Limits for one portable value. The defaults are Sulfur's own.
struct SerializationBudget
{
    size_t maxNodes = SULFUR_EMBED_PORTABLE_MAX_NODES;
    size_t maxDepth = SULFUR_EMBED_PORTABLE_MAX_DEPTH;
    size_t maxEncodedBytes = SULFUR_EMBED_PORTABLE_MAX_BYTES;
    size_t maxDecodedBytes = SULFUR_EMBED_PORTABLE_MAX_DECODED_BYTES;

    /// The budget as the limits Sulfur Embed takes per call.
    sulfur_embed_value_limits limits() const
    {
        return sulfur_embed_value_limits(maxNodes, maxDepth, maxEncodedBytes, maxDecodedBytes);
    }

    bool valid() const
    {
        return maxNodes != 0 && maxDepth != 0 && maxEncodedBytes != 0 && maxDecodedBytes != 0;
    }

    /// This budget with each limit lowered to `cap`'s where `cap` sets one (non-zero).
    SerializationBudget constrainedBy(const SerializationBudget cap) const
    {
        static size_t lower(size_t value, size_t limit)
        {
            return limit != 0 && limit < value ? limit : value;
        }
        return SerializationBudget(lower(maxNodes, cap.maxNodes), lower(maxDepth, cap.maxDepth),
            lower(maxEncodedBytes, cap.maxEncodedBytes), lower(maxDecodedBytes, cap.maxDecodedBytes));
    }
}

/// The resolved budgets of one engine context.
struct SerializationBudgets
{
    SerializationBudget[SerializationWorkload.max + 1] workloads;
    /// Deployment limits on remote input; a zero field sets no limit.
    SerializationBudget remoteLimit = SerializationBudget(0, 0, 0, 0);

    /// Budget for values this side produces, or receives from a trusted source.
    SerializationBudget local(SerializationWorkload workload) const
    {
        return workloads[workload];
    }

    /// Budget for values received from a remote participant.
    SerializationBudget remote(SerializationWorkload workload) const
    {
        return workloads[workload].constrainedBy(remoteLimit);
    }
}

/// Prefix of the budget settings: `serialization.<workload>.<limit>`, for example
/// `serialization.replication.maxNodes`, and `serialization.remote.<limit>` for the deployment's
/// limits on remote input.
enum string serializationSettingPrefix = "serialization.";
enum string serializationRemoteWorkload = "remote";

/// Largest replication message in bytes, frame included, for bandwidth management; 0 leaves
/// messages as large as the replication budget, the protocol frame limit and the transport allow.
enum string replicationMaxMessageBytesSetting = "replication.maxMessageBytes";

private immutable string[4] limitNames = ["maxNodes", "maxDepth", "maxEncodedBytes", "maxDecodedBytes"];

/// Identifier of one budget setting.
string serializationSetting(SerializationWorkload workload, string limit)
{
    return serializationSettingPrefix ~ to!string(workload) ~ "." ~ limit;
}

/// Identifier of one deployment limit on remote input.
string serializationRemoteSetting(string limit)
{
    return serializationSettingPrefix ~ serializationRemoteWorkload ~ "." ~ limit;
}

private size_t limitOf(const SerializationBudget budget, size_t index)
{
    final switch (index)
    {
    case 0:
        return budget.maxNodes;
    case 1:
        return budget.maxDepth;
    case 2:
        return budget.maxEncodedBytes;
    case 3:
        return budget.maxDecodedBytes;
    }
}

private void setLimit(ref SerializationBudget budget, size_t index, size_t value)
{
    final switch (index)
    {
    case 0:
        budget.maxNodes = value;
        break;
    case 1:
        budget.maxDepth = value;
        break;
    case 2:
        budget.maxEncodedBytes = value;
        break;
    case 3:
        budget.maxDecodedBytes = value;
        break;
    }
}

/// Registers the budget settings as engine defaults. A game sets workload budgets in its manifest
/// or game-developer configuration; official content may too. The deployment may only set the
/// remote limits. No other scope may override either unless a game's manifest policy allows it.
ManifestStatus registerSerializationSettings(ConfigurationManager configuration)
{
    if (configuration is null)
    {
        return ManifestStatus.invalidSettingPolicy;
    }
    SerializationBudget defaults;
    foreach (workload; __traits(allMembers, SerializationWorkload))
    {
        foreach (index, limit; limitNames)
        {
            ConfigurationSettingPolicy policy = budgetPolicy(
                serializationSetting(__traits(getMember, SerializationWorkload, workload), limit),
                limitOf(defaults, index), 1);
            policy.description = "Most " ~ limitDescription(index) ~ " one portable " ~ workload ~
                " value may use.";
            policy.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent];
            ManifestStatus status = configuration.registerEngineDefault(policy);
            if (status != ManifestStatus.success)
            {
                return status;
            }
        }
    }
    foreach (index, limit; limitNames)
    {
        ConfigurationSettingPolicy policy = budgetPolicy(serializationRemoteSetting(limit), 0, 0);
        policy.description = "Deployment limit on the " ~ limitDescription(index) ~
            " of one value received from a remote participant; 0 keeps the game's budget.";
        policy.overridableScopes = [ConfigurationScope.deployment];
        ManifestStatus status = configuration.registerEngineDefault(policy);
        if (status != ManifestStatus.success)
        {
            return status;
        }
    }
    ConfigurationSettingPolicy messageBytes = budgetPolicy(replicationMaxMessageBytesSetting, 0, 0);
    messageBytes.category = "replication";
    messageBytes.description = "Largest replication message in bytes; 0 sets no limit beyond the " ~
        "replication budget, the protocol frame limit and the transport.";
    messageBytes.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent,
        ConfigurationScope.deployment];
    return configuration.registerEngineDefault(messageBytes);
}

private ConfigurationSettingPolicy budgetPolicy(string identifier, size_t defaultValue, double minimum)
{
    ConfigurationSettingPolicy policy;
    policy.identifier = identifier;
    policy.displayName = identifier;
    policy.category = "serialization";
    policy.valueKind = PropertyValueKind.unsignedInteger;
    policy.defaultValue.kind = PropertyValueKind.unsignedInteger;
    policy.defaultValue.unsignedValue = defaultValue;
    policy.hasMinimum = true;
    policy.minimum = minimum;
    return policy;
}

private string limitDescription(size_t index)
{
    static immutable string[4] descriptions = ["value nodes", "nesting depth", "encoded bytes",
        "decoded memory in bytes"];
    return descriptions[index];
}

/// Resolves the budgets through the configuration precedence rules. Settings that are missing or
/// out of range keep Sulfur's defaults.
SerializationBudgets resolveSerializationBudgets(const ConfigurationManager configuration)
{
    SerializationBudgets budgets;
    if (configuration is null)
    {
        return budgets;
    }
    foreach (workload; __traits(allMembers, SerializationWorkload))
    {
        enum kind = __traits(getMember, SerializationWorkload, workload);
        foreach (index, limit; limitNames)
        {
            size_t value;
            if (settingValue(configuration, serializationSetting(kind, limit), value) && value != 0)
            {
                setLimit(budgets.workloads[kind], index, value);
            }
        }
    }
    foreach (index, limit; limitNames)
    {
        size_t value;
        if (settingValue(configuration, serializationRemoteSetting(limit), value))
        {
            setLimit(budgets.remoteLimit, index, value);
        }
    }
    return budgets;
}

private bool settingValue(const ConfigurationManager configuration, string identifier, out size_t value)
{
    PropertyValue resolved;
    if (!configuration.get(identifier, resolved))
    {
        return false;
    }
    if (resolved.kind == PropertyValueKind.unsignedInteger)
    {
        value = cast(size_t) resolved.unsignedValue;
        return true;
    }
    if (resolved.kind == PropertyValueKind.signedInteger && resolved.signedValue >= 0)
    {
        value = cast(size_t) resolved.signedValue;
        return true;
    }
    return false;
}

/// Size of one value: its nodes and nesting depth as Sulfur Embed counts them, and the bytes of
/// its portable encoding. Senders use it to plan how values are divided between messages; the
/// encoder still checks every value against its budget.
struct PortableValueSize
{
    size_t nodes;
    size_t depth;
    size_t bytes;

    /// Whether a value of this size fits `budget`.
    bool fits(const SerializationBudget budget) const
    {
        return nodes <= budget.maxNodes && depth <= budget.maxDepth && bytes <= budget.maxEncodedBytes;
    }
}

/// Measures `value` as Sulfur Embed's portable encoding writes it: one kind byte per node, then
/// one byte for a boolean, eight for a number, a four-byte length and the bytes for a string or
/// byte string, and a four-byte count for an array or map, whose keys are written as
/// length-prefixed strings. A test checks this against the encoder.
PortableValueSize portableValueSize(const ref PropertyValue value)
{
    PortableValueSize size;
    measure(value, 1, size);
    return size;
}

private void measure(const ref PropertyValue value, size_t depth, ref PortableValueSize size)
{
    ++size.nodes;
    size.bytes += 1;
    if (depth > size.depth)
    {
        size.depth = depth;
    }
    final switch (value.kind)
    {
    case PropertyValueKind.boolean:
        size.bytes += 1;
        break;
    case PropertyValueKind.signedInteger:
    case PropertyValueKind.unsignedInteger:
    case PropertyValueKind.floatingPoint:
    case PropertyValueKind.enumeration:
    case PropertyValueKind.unsupported:
        size.bytes += 8;
        break;
    case PropertyValueKind.string:
        size.bytes += 4 + value.stringValue.length;
        break;
    case PropertyValueKind.bytes:
        size.bytes += 4 + value.bytesValue.length;
        break;
    case PropertyValueKind.array:
        size.bytes += 4;
        foreach (ref item; value.arrayValue)
        {
            measure(item, depth + 1, size);
        }
        break;
    case PropertyValueKind.map:
        size.bytes += 4;
        foreach (ref entry; value.mapValue)
        {
            size.bytes += 4 + entry.key.length;
            measure(entry.value, depth + 1, size);
        }
        break;
    }
}
