// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Applies the declarative operations of game-defined save migrations to a snapshot in memory.
module bluelava.core.persistence_migration;

import bluelava.core.persistence_core_participants : coreComponentsParticipantId,
    coreDomainsParticipantId, coreEntitiesParticipantId, coreGameDataParticipantId,
    coreRelationshipsParticipantId;
import bluelava.core.persistence_model;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.conv : to;
import std.string : indexOf;

/// A migration step in code, for changes that the declarative operations cannot express. It runs after the
/// operations that the manifest lists for the same step.
alias PersistenceSaveMigrationFn = bool delegate(ref PersistenceSnapshot snapshot, out string error);

private enum string gameDataKeyPrefix = "data:";

private PropertyMapEntry[] fieldsOf(const PropertyValue map)
{
    PropertyMapEntry[] fields;
    foreach (ref entry; map.mapValue)
    {
        fields ~= PropertyMapEntry(entry.key, entry.value);
    }
    return fields;
}

private bool has(const PropertyValue map, string key)
{
    PropertyValue ignored;
    return propMapGet(map, key, ignored);
}

private void setField(ref PropertyValue map, string key, PropertyValue value)
{
    auto fields = fieldsOf(map);
    foreach (ref field; fields)
    {
        if (field.key == key)
        {
            field.value = value;
            map = propMap(fields);
            return;
        }
    }
    map = propMap(fields ~ PropertyMapEntry(key, value));
}

private void removeField(ref PropertyValue map, string key)
{
    PropertyMapEntry[] kept;
    foreach (ref field; fieldsOf(map))
    {
        if (field.key != key)
        {
            kept ~= field;
        }
    }
    map = propMap(kept);
}

/// Renames the domain in a record key. Every participant writes keys as `kind:domain` or `kind:domain:rest`.
private string renameKeyDomain(string key, string from, string to)
{
    ptrdiff_t start = key.indexOf(':') + 1;
    if (start == 0)
    {
        return key;
    }
    string rest = key[start .. $];
    if (rest == from || rest.startsWith(from ~ ":"))
    {
        return key[0 .. start] ~ to ~ rest[from.length .. $];
    }
    return key;
}

/// The field in which a participant's record names its domain.
private string domainField(const ref PersistenceEntry entry)
{
    if (entry.participantIdentifier == coreDomainsParticipantId)
    {
        return "identifier";
    }
    return has(entry.payload, "domain") ? "domain" : "domainIdentifier";
}

/// The name of the field that holds a component's values, or null for a component saved as a single value.
private string componentFields(const PropertyValue payload)
{
    PropertyValue values;
    foreach (name; ["properties", "customPayload"])
    {
        if (propMapGet(payload, name, values) && values.kind == PropertyValueKind.map)
        {
            return name;
        }
    }
    return null;
}

private bool refersToScript(string reference, string script)
{
    string record = "@script:" ~ script;
    return reference == record || reference.endsWith("://" ~ record);
}

/// Replaces every string equal to a resource reference, however deep it is stored.
private PropertyValue replaceStrings(const PropertyValue value, scope string delegate(string) replace)
{
    PropertyValue copy = clonePropertyValue(value);
    if (value.kind == PropertyValueKind.string)
    {
        copy.stringValue = replace(value.stringValue);
    }
    else if (value.kind == PropertyValueKind.array)
    {
        PropertyValue[] items;
        foreach (ref item; value.arrayValue)
        {
            items ~= replaceStrings(item, replace);
        }
        copy = propArray(items);
    }
    else if (value.kind == PropertyValueKind.map)
    {
        PropertyMapEntry[] fields;
        foreach (ref field; value.mapValue)
        {
            fields ~= PropertyMapEntry(field.key, replaceStrings(field.value, replace));
        }
        copy = propMap(fields);
    }
    return copy;
}

private bool scale(ref PropertyValue value, double factor, double offset)
{
    import std.math : isFinite, round;

    double result;
    switch (value.kind)
    {
    case PropertyValueKind.floatingPoint:
        result = value.floatingValue * factor + offset;
        if (!isFinite(result))
        {
            return false;
        }
        value = propFloat(result);
        return true;
    case PropertyValueKind.signedInteger:
        result = round(value.signedValue * factor + offset);
        if (!(result >= -0x1p63 && result < 0x1p63))
        {
            return false;
        }
        value = propInt(cast(long) result);
        return true;
    case PropertyValueKind.unsignedInteger:
        result = round(value.unsignedValue * factor + offset);
        if (!(result >= 0 && result < 0x1p64))
        {
            return false;
        }
        value = propUint(cast(ulong) result);
        return true;
    default:
        return false;
    }
}

/// Converts a number to another number kind when that loses nothing.
package PropertyValue convertNumber(const PropertyValue value, PropertyValueKind kind)
{
    alias Kind = PropertyValueKind;
    if (value.kind == Kind.signedInteger)
    {
        if (kind == Kind.floatingPoint && cast(long) cast(double) value.signedValue == value.signedValue)
        {
            return propFloat(value.signedValue);
        }
        if (kind == Kind.unsignedInteger && value.signedValue >= 0)
        {
            return propUint(value.signedValue);
        }
    }
    else if (value.kind == Kind.unsignedInteger)
    {
        if (kind == Kind.floatingPoint && value.unsignedValue <= 1UL << 53)
        {
            return propFloat(value.unsignedValue);
        }
        if (kind == Kind.signedInteger && value.unsignedValue <= long.max)
        {
            return propInt(value.unsignedValue);
        }
    }
    else if (value.kind == Kind.floatingPoint)
    {
        double number = value.floatingValue;
        if (kind == Kind.signedInteger && number >= -0x1p63 && number < 0x1p63 && cast(long) number == number)
        {
            return propInt(cast(long) number);
        }
        if (kind == Kind.unsignedInteger && number >= 0 && number < 0x1p64 && cast(ulong) number == number)
        {
            return propUint(cast(ulong) number);
        }
    }
    return clonePropertyValue(value);
}

/// Applies one operation. The caller works on a copy, which it discards when this fails.
public bool applyMigrationOperation(ref PersistenceSnapshot snapshot, const PersistenceMigrationOperation op,
    out string error)
{
    alias Kind = PersistenceMigrationOperationKind;

    if (op.scopeIdentifier.length != 0 && op.scopeIdentifier != snapshot.metadata.scopeIdentifier)
    {
        return true;
    }
    bool fail(string reason)
    {
        error = op.kind.to!string ~ " " ~ (op.component.length != 0 ? op.component ~ "." : "") ~
            (op.name.length != 0 ? op.name : op.from ~ " to " ~ op.to) ~ ": " ~ reason;
        return false;
    }

    final switch (op.kind)
    {
    case Kind.renameDomain:
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier == coreDomainsParticipantId &&
                propMapString(entry.payload, "identifier") == op.to)
            {
                return fail("the save already has that domain");
            }
        }
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier == coreGameDataParticipantId)
            {
                continue;
            }
            string field = domainField(entry);
            if (propMapString(entry.payload, field) == op.from)
            {
                setField(entry.payload, field, propString(op.to));
                entry.recordKey = renameKeyDomain(entry.recordKey, op.from, op.to);
            }
            if (entry.participantIdentifier == coreRelationshipsParticipantId)
            {
                PropertyValue[] links;
                PropertyValue saved;
                cast(void) propMapGet(entry.payload, "relationships", saved);
                foreach (ref item; saved.arrayValue)
                {
                    PropertyValue link = clonePropertyValue(item);
                    if (propMapString(link, "targetDomain") == op.from)
                    {
                        setField(link, "targetDomain", propString(op.to));
                    }
                    links ~= link;
                }
                setField(entry.payload, "relationships", propArray(links));
            }
        }
        return true;

    case Kind.removeDomain:
        PersistenceEntry[] kept;
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier != coreGameDataParticipantId &&
                propMapString(entry.payload, domainField(entry)) == op.name)
            {
                continue;
            }
            if (entry.participantIdentifier == coreRelationshipsParticipantId)
            {
                PropertyValue[] links;
                PropertyValue saved;
                cast(void) propMapGet(entry.payload, "relationships", saved);
                foreach (ref item; saved.arrayValue)
                {
                    if (propMapString(item, "targetDomain") != op.name)
                    {
                        links ~= clonePropertyValue(item);
                    }
                }
                if (links.length == 0)
                {
                    continue;
                }
                setField(entry.payload, "relationships", propArray(links));
            }
            kept ~= entry;
        }
        snapshot.entries = kept;
        return true;

    case Kind.renameResource:
        replaceReferences(snapshot, op.from.canFind('@'), (string text) => text == op.from ? op.to : text);
        return true;

    case Kind.removeResource:
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier != coreDomainsParticipantId &&
                entry.participantIdentifier != coreEntitiesParticipantId)
            {
                continue;
            }
            PropertyValue scripts;
            if (propMapGet(entry.payload, "scripts", scripts))
            {
                PropertyValue[] others;
                foreach (ref item; scripts.arrayValue)
                {
                    if (item.stringValue != op.name)
                    {
                        others ~= clonePropertyValue(item);
                    }
                }
                setField(entry.payload, "scripts", propArray(others));
            }
            if (propMapString(entry.payload, "definitionId") == op.name)
            {
                setField(entry.payload, "definitionId", propString(""));
            }
        }
        string[] required;
        foreach (resource; snapshot.metadata.requiredResources)
        {
            if (resource != op.name)
            {
                required ~= resource;
            }
        }
        snapshot.metadata.requiredResources = required;
        return true;

    case Kind.renameScript:
        replaceReferences(snapshot, true, (string text) => refersToScript(text, op.from)
            ? text[0 .. $ - op.from.length] ~ op.to : text);
        string oldPrefix = gameDataKeyPrefix ~ "script." ~ op.from ~ ".";
        string newPrefix = gameDataKeyPrefix ~ "script." ~ op.to ~ ".";
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier == coreGameDataParticipantId &&
                entry.recordKey.startsWith(oldPrefix))
            {
                string key = newPrefix ~ entry.recordKey[oldPrefix.length .. $];
                if (findData(snapshot, key) >= 0)
                {
                    return fail("the save already has data '" ~ key[gameDataKeyPrefix.length .. $] ~ "'");
                }
                entry.recordKey = key;
            }
        }
        return true;

    case Kind.renameComponent:
    case Kind.removeComponent:
    case Kind.upgradeComponent:
        string type = op.kind == Kind.renameComponent ? op.from : op.name;
        bool[string] taken;
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier == coreComponentsParticipantId)
            {
                taken[entry.recordKey] = true;
            }
        }
        PersistenceEntry[] remaining;
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier == coreComponentsParticipantId &&
                propMapString(entry.payload, "typeIdentifier") == type)
            {
                if (op.kind == Kind.removeComponent)
                {
                    continue;
                }
                if (op.kind == Kind.upgradeComponent)
                {
                    if (entry.schemaVersion > op.schemaVersion)
                    {
                        return fail("the component was saved with its later version " ~
                            entry.schemaVersion.to!string);
                    }
                    entry.schemaVersion = op.schemaVersion;
                }
                else
                {
                    if (entry.recordKey.endsWith(":" ~ op.from))
                    {
                        entry.recordKey = entry.recordKey[0 .. $ - op.from.length] ~ op.to;
                    }
                    if (entry.recordKey in taken)
                    {
                        return fail("an entity already has that component");
                    }
                    setField(entry.payload, "typeIdentifier", propString(op.to));
                }
            }
            remaining ~= entry;
        }
        snapshot.entries = remaining;
        return true;

    case Kind.renameProperty:
    case Kind.removeProperty:
    case Kind.setProperty:
    case Kind.addProperty:
    case Kind.scaleProperty:
        foreach (ref entry; snapshot.entries)
        {
            if (entry.participantIdentifier != coreComponentsParticipantId ||
                propMapString(entry.payload, "typeIdentifier") != op.component)
            {
                continue;
            }
            string field = componentFields(entry.payload);
            if (field is null)
            {
                return fail("the component saves no named properties, so it needs a migration in code");
            }
            PropertyValue values;
            cast(void) propMapGet(entry.payload, field, values);
            PropertyValue current;
            bool present = propMapGet(values, op.kind == Kind.renameProperty ? op.from : op.name, current);
            if (op.kind == Kind.setProperty || (op.kind == Kind.addProperty && !present))
            {
                setField(values, op.name, clonePropertyValue(op.value));
            }
            else if (!present || op.kind == Kind.addProperty)
            {
                continue;
            }
            else if (op.kind == Kind.renameProperty)
            {
                if (has(values, op.to))
                {
                    return fail("the component already has that property");
                }
                removeField(values, op.from);
                setField(values, op.to, current);
            }
            else if (op.kind == Kind.removeProperty)
            {
                removeField(values, op.name);
            }
            else
            {
                if (!scale(current, op.factor, op.offset))
                {
                    return fail("the saved value is not a number, or the result is out of range");
                }
                setField(values, op.name, current);
            }
            setField(entry.payload, field, values);
        }
        return true;

    case Kind.renameData:
    case Kind.removeData:
    case Kind.setData:
    case Kind.addData:
    case Kind.scaleData:
        string prefix = gameDataKeyPrefix ~ (op.script.length != 0 ? "script." ~ op.script ~ "." : "");
        ptrdiff_t index = findData(snapshot, prefix ~ (op.kind == Kind.renameData ? op.from : op.name));
        if (op.kind == Kind.setData || (op.kind == Kind.addData && index < 0))
        {
            if (index < 0)
            {
                snapshot.entries ~= PersistenceEntry(coreGameDataParticipantId, prefix ~ op.name);
                index = snapshot.entries.length - 1;
            }
            snapshot.entries[index].payload = clonePropertyValue(op.value);
        }
        else if (index < 0 || op.kind == Kind.addData)
        {
            return true;
        }
        else if (op.kind == Kind.renameData)
        {
            if (findData(snapshot, prefix ~ op.to) >= 0)
            {
                return fail("the save already has that data");
            }
            snapshot.entries[index].recordKey = prefix ~ op.to;
        }
        else if (op.kind == Kind.removeData)
        {
            snapshot.entries = snapshot.entries[0 .. index] ~ snapshot.entries[index + 1 .. $];
        }
        else if (!scale(snapshot.entries[index].payload, op.factor, op.offset))
        {
            return fail("the saved value is not a number, or the result is out of range");
        }
        return true;
    }
}

private ptrdiff_t findData(const ref PersistenceSnapshot snapshot, string key)
{
    foreach (i, ref entry; snapshot.entries)
    {
        if (entry.participantIdentifier == coreGameDataParticipantId && entry.recordKey == key)
        {
            return i;
        }
    }
    return -1;
}

/// Replaces references to resources. One that could be mistaken for other text, such as a prefab's
/// identifier, is replaced only where an entity names its prefab.
private void replaceReferences(ref PersistenceSnapshot snapshot, bool everywhere,
    scope string delegate(string) replace)
{
    foreach (ref entry; snapshot.entries)
    {
        if (everywhere)
        {
            entry.payload = replaceStrings(entry.payload, replace);
        }
        else if (entry.participantIdentifier == coreEntitiesParticipantId)
        {
            setField(entry.payload, "definitionId",
                propString(replace(propMapString(entry.payload, "definitionId"))));
        }
    }
    foreach (ref resource; snapshot.metadata.requiredResources)
    {
        resource = replace(resource);
    }
}

/// Forgets required resources that a migrated save no longer refers to.
package void dropUnusedResources(ref PersistenceSnapshot snapshot)
{
    bool[string] used;
    void collect(const PropertyValue value)
    {
        if (value.kind == PropertyValueKind.string)
        {
            used[value.stringValue] = true;
        }
        foreach (ref item; value.arrayValue)
        {
            collect(item);
        }
        foreach (ref field; value.mapValue)
        {
            collect(field.value);
        }
    }
    foreach (ref entry; snapshot.entries)
    {
        collect(entry.payload);
    }
    string[] required;
    foreach (resource; snapshot.metadata.requiredResources)
    {
        if (resource in used)
        {
            required ~= resource;
        }
    }
    snapshot.metadata.requiredResources = required;
}
