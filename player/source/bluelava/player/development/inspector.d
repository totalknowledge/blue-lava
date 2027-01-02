// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Reads the live instances and domain clocks of a running game. It never changes them.
module bluelava.player.development.inspector;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain_types : DomainLifecycleState, DomainStepMode;
import bluelava.core.entity_model : Entity, EntityLifecycleState;
import bluelava.player.development.contacts : PhysicsSnapshot, PhysicsWatch;
import bluelava.core.types : componentIdentifierOf;
import bluelava.modules.physics.api : RigidBodyComponent;
import bluelava.player.development.editing : editText, liveBodyValue, whyFixed;
import std.algorithm.searching : canFind;
import std.array : appender;
import std.conv : to;
import std.format : format;
import std.uni : toLower;

/// Identifies one instance for as long as it lives. A later instance in the same slot has another generation.
struct InstanceKey
{
    ulong domain;
    ulong entity;
    uint generation;

    bool valid() const
    {
        return entity != 0;
    }
}

struct InstanceRow
{
    InstanceKey key;
    string name;
    /// The prefab it came from, or null when that is not known.
    string prefab;
    bool active;
}

struct DomainRow
{
    ulong id;
    string identifier;
    string state;
    DomainStepMode mode;
    bool running;
    ulong simulatedNanoseconds;
    /// Completed updates: steps of a fixed domain, ticks of the others.
    ulong updates;
    /// The length of one step, or the least time between two ticks. 0 when its owner decides.
    ulong updateNanoseconds;
    double timeScale;
    InstanceRow[] instances;
}

struct PropertyRow
{
    string identifier;
    string name;
    string value;
    /// Why the value cannot be changed while the game runs, or null when it can.
    string fixedBecause;
    /// The exact value, as the editor starts with it.
    string input;
    /// What the editor accepts, such as `a number` or the names of an enumeration.
    string accepts;
}

struct ComponentRow
{
    string identifier;
    string name;
    PropertyRow[] properties;
}

struct InstanceDetails
{
    InstanceKey key;
    string name;
    string description;
    string prefab;
    string localId;
    string[] tags;
    string[] scripts;
    bool active;
    ComponentRow[] components;
    PhysicsSnapshot physics;
}

/// Every domain with its live instances, in the order they were created.
DomainRow[] inspectDomains(EngineContext context)
{
    DomainRow[] rows;
    foreach (domain; context.domains().enumerate())
    {
        DomainRow row;
        row.id = domain.id();
        row.identifier = domain.identifier();
        row.state = domain.state().to!string;
        row.mode = domain.stepMode();
        row.running = domain.state() == DomainLifecycleState.running;
        row.simulatedNanoseconds = domain.elapsedSimulationNanoseconds();
        row.updates = domain.completedUpdates();
        auto config = domain.config();
        row.updateNanoseconds = row.mode == DomainStepMode.fixed ? config.fixedDeltaNanoseconds
            : row.mode == DomainStepMode.variable ? config.updateIntervalNanoseconds : 0;
        row.timeScale = domain.timeScale();
        foreach (entity; domain.entities().enumerate())
        {
            if (entity is null || entity.state() == EntityLifecycleState.destroyed)
                continue;
            row.instances ~= InstanceRow(InstanceKey(row.id, entity.id(), entity.generation()), instanceName(entity),
                entity.definitionId(), entity.state() == EntityLifecycleState.active);
        }
        rows ~= row;
    }
    return rows;
}

/// The components and current values of one instance. False when it no longer exists.
bool inspectInstance(EngineContext context, InstanceKey key, PhysicsWatch physics, out InstanceDetails details)
{
    foreach (domain; context.domains().enumerate())
    {
        Entity entity;
        if (domain.id() != key.domain || !domain.entities().lookup(key.entity, entity))
            continue;
        if (entity is null || entity.generation() != key.generation || entity.state() == EntityLifecycleState.destroyed)
            return false;
        details.key = key;
        details.name = instanceName(entity);
        details.description = entity.description();
        details.prefab = entity.definitionId();
        details.localId = entity.localId();
        details.tags = entity.tags();
        details.scripts = entity.scripts().dup;
        details.active = entity.state() == EntityLifecycleState.active;
        if (physics !is null)
            details.physics = physics.inspect(domain, entity);
        foreach (typeIdentifier; domain.components().componentTypes(key.entity))
        {
            ComponentRow component;
            component.identifier = typeIdentifier;
            component.name = typeIdentifier;
            TypeDescriptor type;
            if (context.types().lookup(typeIdentifier, type))
            {
                component.name = type.displayName;
                foreach (property; type.properties)
                {
                    PropertyValue value;
                    PropertyRow row;
                    row.identifier = property.identifier;
                    row.name = property.name;
                    if (property.readable && domain.components().getProperty(key.entity, typeIdentifier,
                            property.identifier, value) == ComponentStatus.success)
                    {
                        row.value = describeProperty(property, value);
                        row.input = editText(property, value);
                        row.fixedBecause = whyFixed(context, domain, entity, type, property);
                        row.accepts = accepted(property);
                        double live;
                        if (typeIdentifier == componentIdentifierOf!RigidBodyComponent && physics !is null &&
                            details.physics.missing is null &&
                            liveBodyValue(property.identifier, details.physics.state, live))
                        {
                            // The component keeps what was set. Physics moves the body on from there.
                            value.floatingValue = live;
                            row.input = editText(property, value);
                            row.value ~= " (set), " ~ describeProperty(property, value) ~ " now";
                        }
                    }
                    else
                    {
                        row.value = "(not readable)";
                        row.fixedBecause = "Its module does not let it be read.";
                    }
                    component.properties ~= row;
                }
            }
            details.components ~= component;
        }
        return true;
    }
    return false;
}

private string describeProperty(const PropertyDescriptor property, const PropertyValue value)
{
    if (value.kind == PropertyValueKind.enumeration)
        foreach (member; property.members)
            if (member.value == value.signedValue)
                return member.name;
    return describeValue(value);
}

private string accepted(const PropertyDescriptor property)
{
    string range;
    if (property.hasMinimum)
        range ~= ", at least " ~ property.minimum.to!string;
    if (property.hasMaximum)
        range ~= ", at most " ~ property.maximum.to!string;
    switch (property.valueKind)
    {
    case PropertyValueKind.boolean:
        return "true or false";
    case PropertyValueKind.signedInteger:
        return "a whole number" ~ range;
    case PropertyValueKind.unsignedInteger:
        return "a whole number from 0" ~ range;
    case PropertyValueKind.floatingPoint:
        return "a number" ~ range;
    case PropertyValueKind.enumeration:
        string names;
        foreach (member; property.members)
            names ~= (names.length == 0 ? "" : ", ") ~ member.name;
        return names;
    default:
        return "text";
    }
}

/// The name of an instance that another one touched, which can be gone by now.
string nameInstance(EngineContext context, InstanceKey key)
{
    foreach (domain; context.domains().enumerate())
    {
        Entity entity;
        if (domain.id() == key.domain && domain.entities().lookup(key.entity, entity) && entity !is null &&
            entity.generation() == key.generation)
            return instanceName(entity);
    }
    return null;
}

private string instanceName(Entity entity)
{
    if (entity.name().length != 0)
        return entity.name();
    if (entity.localId().length != 0)
        return entity.localId();
    return entity.definitionId().length != 0 ? entity.definitionId() : "Entity " ~ entity.id().to!string;
}

/// Whether an instance fits the text typed into the filter.
bool matches(const InstanceRow row, string filter)
{
    if (filter.length == 0)
        return true;
    const string wanted = filter.toLower;
    return row.name.toLower.canFind(wanted) || row.prefab.toLower.canFind(wanted) || row.key.entity.to!string == filter;
}

/// A property value as short text.
string describeValue(const PropertyValue value, size_t depth = 2)
{
    enum size_t maximumEntries = 16;
    final switch (value.kind)
    {
    case PropertyValueKind.boolean:
        return value.booleanValue ? "true" : "false";
    case PropertyValueKind.signedInteger:
        return value.signedValue.to!string;
    case PropertyValueKind.unsignedInteger:
        return value.unsignedValue.to!string;
    case PropertyValueKind.floatingPoint:
        return format("%.6g", value.floatingValue);
    case PropertyValueKind.string:
        return value.stringValue.length > 200 ? value.stringValue[0 .. 200].toValid ~ "…" : value.stringValue;
    case PropertyValueKind.enumeration:
        return value.stringValue.length != 0 ? value.stringValue : value.signedValue.to!string;
    case PropertyValueKind.array:
        if (depth == 0)
            return "[" ~ value.arrayValue.length.to!string ~ " values]";
        auto list = appender!string("[");
        foreach (index, entry; value.arrayValue)
        {
            if (index == maximumEntries)
            {
                list ~= ", … " ~ value.arrayValue.length.to!string ~ " values";
                break;
            }
            list ~= (index == 0 ? "" : ", ") ~ describeValue(entry, depth - 1);
        }
        return list[] ~ "]";
    case PropertyValueKind.map:
        if (depth == 0)
            return "{" ~ value.mapValue.length.to!string ~ " values}";
        auto entries = appender!string("{");
        foreach (index, entry; value.mapValue)
        {
            if (index == maximumEntries)
            {
                entries ~= ", … " ~ value.mapValue.length.to!string ~ " values";
                break;
            }
            entries ~= (index == 0 ? "" : ", ") ~ entry.key ~ ": " ~ describeValue(entry.value, depth - 1);
        }
        return entries[] ~ "}";
    case PropertyValueKind.bytes:
        return value.bytesValue.length.to!string ~ " bytes";
    case PropertyValueKind.unsupported:
        return "(no readable value)";
    }
}

/// Drops a character that was cut in half.
private string toValid(string text)
{
    size_t end = text.length;
    while (end != 0 && (text[end - 1] & 0xC0) == 0x80)
        --end;
    if (end != 0 && (text[end - 1] & 0x80) != 0)
        --end;
    return text[0 .. end];
}

unittest
{
    PropertyValue number;
    number.kind = PropertyValueKind.floatingPoint;
    number.floatingValue = 1.5;
    PropertyValue list;
    list.kind = PropertyValueKind.array;
    list.arrayValue = [cast(immutable) number, cast(immutable) number];
    assert(describeValue(list) == "[1.5, 1.5]" && describeValue(list, 0) == "[2 values]");
    assert(toValid("aé"[0 .. 2]) == "a");
    InstanceRow row;
    row.name = "Meteor 3";
    row.prefab = "meteor";
    assert(matches(row, "METEOR") && matches(row, "") && !matches(row, "ship"));
}
