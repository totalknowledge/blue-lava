// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Changes one component value of one live instance. The change lives in the running game alone: prefabs, project
/// files and later runs keep what was authored.
module bluelava.player.development.editing;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.development : ComponentSettings;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainAuthority;
import bluelava.core.entity_model : Entity, EntityLifecycleState, EntityReference;
import bluelava.core.types;
import bluelava.modules.physics.api;
import bluelava.modules.scene.entity_api : gameplayAuthority, physicsAuthority, SceneEffectsComponent,
    SceneLightComponent, SceneTransformComponent;
import bluelava.player.development.inspector : InstanceKey;
import std.algorithm.searching : canFind, startsWith;
import std.conv : ConvException, to;
import std.format : format;
import std.math : isFinite, sqrt;
import std.string : strip;

struct PropertyEdit
{
    InstanceKey instance;
    string component;
    string property;
    string text;
}

struct EditResult
{
    PropertyEdit edit;
    bool applied;
    /// What the instance holds now, or why nothing changed.
    string message;
}

private enum bodyType = componentIdentifierOf!RigidBodyComponent;
private enum transformType = componentIdentifierOf!SceneTransformComponent;
private immutable string[] poseFields = ["x", "y", "z", "rotationX", "rotationY", "rotationZ", "rotationW"];
private immutable string[] velocityFields = ["velocityX", "velocityY", "velocityZ", "angularX", "angularY", "angularZ"];
private immutable string[] rotationFields = ["rotationX", "rotationY", "rotationZ", "rotationW"];

/// Why a value cannot be changed while the game runs, or null when it can.
string whyFixed(EngineContext context, Domain domain, Entity entity, const ref TypeDescriptor type,
    const ref PropertyDescriptor property)
{
    if (domain.authority() == DomainAuthority.replica)
        return "This domain copies a game that runs elsewhere.";
    if (!property.writable)
        return "Read only.";
    if (!property.editable)
        return "Read only. Its module does not offer it for editing.";
    final switch (property.valueKind)
    {
    case PropertyValueKind.boolean, PropertyValueKind.signedInteger, PropertyValueKind.unsignedInteger,
            PropertyValueKind.floatingPoint:
        break;
    case PropertyValueKind.enumeration:
        if (property.members.length == 0)
            return "Not supported. Its module does not name the possible values.";
        break;
    case PropertyValueKind.string:
        // Most text names an asset or another object, and a wrong name can end the game.
        if (property.referenceKind != PropertyReferenceKind.none || (type.identifier.startsWith("bluelava.") &&
                type.identifier != componentIdentifierOf!SceneLightComponent &&
                type.identifier != componentIdentifierOf!SceneEffectsComponent))
            return "Not supported. Names of assets and modes can only change in the project.";
        break;
    case PropertyValueKind.array, PropertyValueKind.map, PropertyValueKind.bytes, PropertyValueKind.unsupported:
        return "Not supported. Only numbers, text, choices and true or false can change here.";
    }
    if (property.referenceKind != PropertyReferenceKind.none)
        return "Not supported. It refers to another object.";

    auto reference = entity.reference();
    auto components = domain.components();
    auto transform = components.get!SceneTransformComponent(reference);
    if (type.identifier == transformType && transform.authority != gameplayAuthority)
        return transform.authority == physicsAuthority ? "Physics moves it. Change the body instead."
            : "The scene moves it, and would replace the value.";
    if (modulesUsing(context, type.identifier).length != 0 && entity.state() != EntityLifecycleState.active)
        return "Its module cannot check a value while the instance is inactive.";
    if (type.identifier == bodyType)
    {
        auto body = components.get!RigidBodyComponent(reference);
        if (body.authoredBody.length != 0)
            return "The scene file defines this body.";
        PhysicsState state;
        const bool live = bodyState(context, reference, state);
        if (live && (property.identifier == "continuous" || property.identifier == "allowSleep"))
            return "Physics only reads it when it makes the body.";
        if (body.motion == PhysicsMotion.kinematicBody && transform !is null &&
            transform.authority != physicsAuthority && poseFields.canFind(property.identifier))
            return "The transform of this kinematic body moves it.";
        if (body.motion == PhysicsMotion.staticBody && velocityFields.canFind(property.identifier))
            return "A static body does not move.";
    }
    return null;
}

/// A value as the text that gives the same value back.
string editText(const PropertyDescriptor property, const PropertyValue value)
{
    switch (value.kind)
    {
    case PropertyValueKind.boolean:
        return value.booleanValue ? "true" : "false";
    case PropertyValueKind.signedInteger:
        return value.signedValue.to!string;
    case PropertyValueKind.unsignedInteger:
        return value.unsignedValue.to!string;
    case PropertyValueKind.floatingPoint:
        return numberText(value.floatingValue, property.size == float.sizeof);
    case PropertyValueKind.string:
        return value.stringValue;
    case PropertyValueKind.enumeration:
        foreach (member; property.members)
            if (member.value == value.signedValue)
                return member.name;
        return value.signedValue.to!string;
    default:
        return null;
    }
}

private string numberText(double value, bool single)
{
    foreach (digits; 6 .. 17)
    {
        string text = format("%.*g", digits, value);
        if (value.isFinite && (single ? text.to!float == cast(float) value : text.to!double == value))
            return text;
    }
    return format("%.17g", value);
}

/// Reads what a developer typed. Returns null, or what is wrong with it.
string parseValue(const PropertyDescriptor property, string text, out PropertyValue value)
{
    value.kind = property.valueKind;
    const string typed = text.strip();
    const size_t bits = property.size == 0 || property.size > 8 ? 64 : property.size * 8;
    double number = 0;
    try
    {
        switch (property.valueKind)
        {
        case PropertyValueKind.boolean:
            if (typed != "true" && typed != "false")
                return "Enter true or false.";
            value.booleanValue = typed == "true";
            return null;
        case PropertyValueKind.signedInteger:
            value.signedValue = typed.to!long;
            if (bits < 64 && (value.signedValue < -(1L << (bits - 1)) || value.signedValue >= 1L << (bits - 1)))
                return "That number is too large for this value.";
            number = value.signedValue;
            break;
        case PropertyValueKind.unsignedInteger:
            value.unsignedValue = typed.to!ulong;
            if (bits < 64 && value.unsignedValue >= 1UL << bits)
                return "That number is too large for this value.";
            number = value.unsignedValue;
            break;
        case PropertyValueKind.floatingPoint:
            number = value.floatingValue = typed.to!double;
            if (!number.isFinite || (bits == 32 && !(cast(float) number).isFinite))
                return "Enter a finite number.";
            break;
        case PropertyValueKind.string:
            value.stringValue = text;
            return null;
        case PropertyValueKind.enumeration:
            string names;
            foreach (member; property.members)
            {
                if (member.name == typed)
                {
                    value.signedValue = member.value;
                    value.unsignedValue = cast(ulong) member.value;
                    return null;
                }
                names ~= (names.length == 0 ? "" : ", ") ~ member.name;
            }
            return "Enter one of: " ~ names ~ ".";
        default:
            return "This kind of value cannot be edited.";
        }
    }
    catch (ConvException)
        return property.valueKind == PropertyValueKind.floatingPoint ? "Enter a number."
            : property.valueKind == PropertyValueKind.signedInteger ? "Enter a whole number."
            : "Enter a whole number from 0.";
    if (property.hasMinimum && number < property.minimum)
        return "The least value is " ~ property.minimum.to!string ~ ".";
    if (property.hasMaximum && number > property.maximum)
        return "The greatest value is " ~ property.maximum.to!string ~ ".";
    return null;
}

/// Applies `edit` at once. Call it only between two ticks. Nothing changes unless everything about it is valid.
EditResult applyEdit(EngineContext context, PropertyEdit edit)
{
    EditResult refuse(string why)
    {
        return EditResult(edit, false, edit.property ~ " was not changed. " ~ why);
    }

    Domain domain;
    foreach (each; context.domains().enumerate())
        if (each.id() == edit.instance.domain)
            domain = each;
    if (domain is null)
        return refuse("Its domain is gone.");
    Entity entity;
    if (!domain.entities().lookup(edit.instance.entity, entity) || entity is null ||
        entity.generation() != edit.instance.generation || entity.state() == EntityLifecycleState.destroyed)
        return refuse("The instance was removed.");
    auto reference = entity.reference();
    auto components = domain.components();
    TypeDescriptor type;
    auto slot = components.getRaw(reference, edit.component);
    if (slot is null || !context.types().lookup(edit.component, type))
        return refuse("The instance no longer has this component.");
    const(PropertyDescriptor)* property;
    foreach (ref each; type.properties)
        if (each.identifier == edit.property)
            property = &each;
    if (property is null)
        return refuse("The component has no such value.");
    if (auto reason = whyFixed(context, domain, entity, type, *property))
        return refuse(reason);
    PropertyValue value;
    if (auto problem = parseValue(*property, edit.text, value))
        return refuse(problem);

    // Kept as untyped memory, which the collector scans for the references in it.
    auto before = new void[type.size];
    before[] = slot[0 .. type.size];
    PhysicsState state;
    const bool moves = edit.component == bodyType &&
        (poseFields.canFind(edit.property) || velocityFields.canFind(edit.property)) &&
        bodyState(context, reference, state);
    auto users = modulesUsing(context, edit.component);
    string restore(string why)
    {
        cast(void) components.setRaw(reference, edit.component, cast(const(ubyte)[]) before);
        foreach (user; users)
            cast(void) user.takeComponents(reference);
        if (moves)
            cast(void) physicsOf(context).restoreState(reference, state);
        return why;
    }

    // The component of a moving body still holds where it started. Only the edited value may change.
    if (moves)
        adoptState(*components.get!RigidBodyComponent(reference), state, poseFields.canFind(edit.property));
    bool turned;
    if (rotationFields.canFind(edit.property))
    {
        if (auto problem = keepRotation(components, edit, type, value.floatingValue, turned))
            return refuse(restore(problem));
    }
    if (components.setProperty(edit.instance.entity, edit.component, edit.property, value) != ComponentStatus.success)
        return refuse(restore("Its module does not accept this value."));
    if (auto problem = componentProblem(components, reference, edit.component))
        return refuse(restore(problem));
    if (moves)
    {
        auto body = components.get!RigidBodyComponent(reference);
        auto status = poseFields.canFind(edit.property)
            ? physicsOf(context).setPose(reference, PhysicsPose(PhysicsVector(body.x, body.y, body.z), body.rotationX,
                body.rotationY, body.rotationZ, body.rotationW))
            : physicsOf(context).setVelocity(reference, PhysicsVector(body.velocityX, body.velocityY, body.velocityZ),
                PhysicsVector(body.angularX, body.angularY, body.angularZ));
        if (status != PhysicsStatus.success)
            return refuse(restore("Physics cannot use this value."));
    }
    foreach (user; users)
        if (auto problem = user.takeComponents(reference))
            return refuse(restore(problem));

    PropertyValue now;
    if (components.getProperty(edit.instance.entity, edit.component, edit.property, now) != ComponentStatus.success)
        return refuse("The value could not be read back.");
    return EditResult(edit, true, edit.property ~ " is now " ~ editText(*property, now) ~ "." ~
        (turned ? " The other rotation values changed with it, so it stays a valid rotation." : ""));
}

private PhysicsCapability physicsOf(EngineContext context)
{
    return cast(PhysicsCapability) context.modules().capabilityProvider(physicsCapability);
}

/// The live state of a body. False when Physics has not made one.
bool bodyState(EngineContext context, EntityReference entity, out PhysicsState state)
{
    auto physics = physicsOf(context);
    return physics !is null && physics.state(entity, state) == PhysicsStatus.success;
}

/// The live counterpart of a body component's value. False for values that are settings and nothing else.
bool liveBodyValue(string property, const PhysicsState state, out double value)
{
    switch (property)
    {
    case "x": value = state.pose.position.x; return true;
    case "y": value = state.pose.position.y; return true;
    case "z": value = state.pose.position.z; return true;
    case "rotationX": value = state.pose.rotationX; return true;
    case "rotationY": value = state.pose.rotationY; return true;
    case "rotationZ": value = state.pose.rotationZ; return true;
    case "rotationW": value = state.pose.rotationW; return true;
    case "velocityX": value = state.velocity.x; return true;
    case "velocityY": value = state.velocity.y; return true;
    case "velocityZ": value = state.velocity.z; return true;
    case "angularX": value = state.angularVelocity.x; return true;
    case "angularY": value = state.angularVelocity.y; return true;
    case "angularZ": value = state.angularVelocity.z; return true;
    default: return false;
    }
}

private ComponentSettings[] modulesUsing(EngineContext context, string typeIdentifier)
{
    ComponentSettings[] users;
    foreach (identifier; context.modules().activeModuleIdentifiers())
    {
        auto user = cast(ComponentSettings) context.modules().activeModule(identifier);
        if (user !is null && user.usesComponent(typeIdentifier))
            users ~= user;
    }
    return users;
}

private void adoptState(ref RigidBodyComponent body, const PhysicsState state, bool pose)
{
    if (pose)
    {
        body.x = state.pose.position.x;
        body.y = state.pose.position.y;
        body.z = state.pose.position.z;
        body.rotationX = state.pose.rotationX;
        body.rotationY = state.pose.rotationY;
        body.rotationZ = state.pose.rotationZ;
        body.rotationW = state.pose.rotationW;
        return;
    }
    body.velocityX = state.velocity.x;
    body.velocityY = state.velocity.y;
    body.velocityZ = state.velocity.z;
    body.angularX = state.angularVelocity.x;
    body.angularY = state.angularVelocity.y;
    body.angularZ = state.angularVelocity.z;
}

/// A rotation is a unit quaternion, so the other three values make room for the edited one.
private string keepRotation(ComponentManager)(ComponentManager components, const PropertyEdit edit,
    const ref TypeDescriptor type, double value, out bool turned)
{
    size_t present;
    foreach (ref property; type.properties)
        present += rotationFields.canFind(property.identifier) &&
            property.valueKind == PropertyValueKind.floatingPoint;
    if (present != 4)
        return null;
    if (value < -1 || value > 1)
        return "A rotation value lies between -1 and 1.";
    PropertyValue[string] others;
    double length = 0;
    foreach (field; rotationFields)
    {
        if (field == edit.property)
            continue;
        PropertyValue other;
        if (components.getProperty(edit.instance.entity, edit.component, field, other) != ComponentStatus.success)
            return "The rotation could not be read.";
        others[field] = other;
        length += other.floatingValue * other.floatingValue;
    }
    length = sqrt(length);
    const double room = sqrt(1 - value * value);
    if (length == 0)
        return room < 1e-9 ? null : "Change one of the other rotation values first.";
    const double scale = room / length;
    foreach (field, ref other; others)
    {
        const double next = other.floatingValue * scale;
        turned = turned || next != other.floatingValue;
        other.floatingValue = next;
        cast(void) components.setProperty(edit.instance.entity, edit.component, field, other);
    }
    return null;
}

/// What a component that checks itself says about its values.
private string componentProblem(ComponentManager)(ComponentManager components, EntityReference reference, string type)
{
    if (type == componentIdentifierOf!SceneLightComponent)
        return components.get!SceneLightComponent(reference).problem();
    if (type == componentIdentifierOf!SceneEffectsComponent)
        return components.get!SceneEffectsComponent(reference).problem();
    return null;
}

unittest
{
    PropertyDescriptor property;
    property.valueKind = PropertyValueKind.floatingPoint;
    property.size = double.sizeof;
    PropertyValue value;
    assert(parseValue(property, " 1.5 ", value) is null && value.floatingValue == 1.5);
    foreach (text; ["", "fast", "nan", "inf", "1.5x"])
        assert(parseValue(property, text, value) !is null, text);
    value.kind = PropertyValueKind.floatingPoint;
    value.floatingValue = 0.1;
    assert(editText(property, value) == "0.1");
    value.floatingValue = 1.0 / 3;
    assert(editText(property, value).to!double == 1.0 / 3);
    property.size = float.sizeof;
    value.floatingValue = 0.1f;
    assert(editText(property, value) == "0.1" && parseValue(property, "1e39", value) !is null);

    property.valueKind = PropertyValueKind.unsignedInteger;
    property.size = ubyte.sizeof;
    assert(parseValue(property, "255", value) is null && value.unsignedValue == 255);
    assert(parseValue(property, "256", value) !is null && parseValue(property, "-1", value) !is null);
    property.valueKind = PropertyValueKind.signedInteger;
    property.hasMinimum = true;
    property.minimum = -3;
    assert(parseValue(property, "-3", value) is null && parseValue(property, "-4", value) !is null);
    assert(parseValue(property, "200", value) !is null && parseValue(property, "1.5", value) !is null);

    property.valueKind = PropertyValueKind.enumeration;
    property.members = [EnumerationMember("slow", 0), EnumerationMember("fast", 4)];
    assert(parseValue(property, "fast", value) is null && value.signedValue == 4);
    assert(parseValue(property, "4", value) == "Enter one of: slow, fast.");
}
