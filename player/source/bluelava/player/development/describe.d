// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Words for what the session found. The overlay and a connected Designer show the same ones.
module bluelava.player.development.describe;

import bluelava.core.context : EngineContext;
import bluelava.core.domain_types : DomainStepMode;
import bluelava.modules.physics.api;
import bluelava.player.development.contacts : Interaction, PhysicsSnapshot;
import bluelava.player.development.inspector;
import std.conv : to;
import std.format : format;

struct InspectionRow
{
    /// Stays the same while the value it shows changes.
    ulong id;
    ulong parent;
    string text;
    bool branch;
    /// The value a click edits. Null on every other row.
    string component;
    string property;
}

/// What an editor of the selected value shows.
struct EditorText
{
    string title;
    /// Why it cannot change, or what it accepts.
    string hint;
    string input;
    bool editable;
}

/// Fits JSON numbers as well, and is never 0.
private ulong rowId(InstanceKey key, string path)
{
    return (hashOf(path, hashOf(key.domain * 31 + key.entity * 1_000_003 + key.generation)) & 0x1F_FFFF_FFFF_FFFF) | 1;
}

string describeMode(DomainStepMode mode)
{
    final switch (mode)
    {
    case DomainStepMode.fixed: return "fixed";
    case DomainStepMode.variable: return "variable";
    case DomainStepMode.manual: return "manual";
    }
}

/// The clock of a domain and what the simulation controls do to it.
string describeClock(const DomainRow domain, bool paused)
{
    string text = domain.identifier ~ ": ";
    final switch (domain.mode)
    {
    case DomainStepMode.fixed:
        text ~= "fixed clock, steps of " ~ milliseconds(domain.updateNanoseconds);
        break;
    case DomainStepMode.variable:
        text ~= "variable clock, ticks at least " ~ milliseconds(domain.updateNanoseconds) ~ " apart";
        break;
    case DomainStepMode.manual:
        text ~= "manual clock";
        break;
    }
    if (domain.timeScale != 1)
        text ~= ", time scale " ~ format("%.6g", domain.timeScale);
    text ~= ". " ~ (!domain.running ? "The game has it " ~ domain.state : paused ? "Paused here" : "Running") ~
        " at " ~ format("%.6f", domain.simulatedNanoseconds / 1e9) ~ " s, " ~
        (domain.mode == DomainStepMode.fixed ? "step " : "tick ") ~ domain.updates.to!string ~ ". ";
    if (!domain.running)
        return text ~ "Pause and Step simulation do not affect it until the game runs it.";
    if (domain.mode == DomainStepMode.manual)
        return text ~ "Pause holds it with the rest of the game. Only the game advances it, so Step simulation " ~
            "does not.";
    if (domain.timeScale == 0)
        return text ~ "Its time scale is 0, so Step simulation does not advance it.";
    return text ~ "Pause and Step simulation both affect it.";
}

private string milliseconds(ulong nanoseconds)
{
    return format("%.3f ms", nanoseconds / 1e6);
}

/// What an instance holds: its body and interactions as Physics has them, then its components.
InspectionRow[] describeInstance(EngineContext context, const ref InstanceDetails details)
{
    InspectionRow[] rows;
    ulong branch;
    void open(string path, string text)
    {
        branch = rowId(details.key, path);
        rows ~= InspectionRow(branch, 0, text, true);
    }
    void add(string path, string text, string component = null, string property = null)
    {
        rows ~= InspectionRow(rowId(details.key, path), branch, text, false, component, property);
    }

    const physics = &details.physics;
    open("physics", "Physics body, live");
    if (physics.missing !is null)
        add("physics/missing", physics.missing);
    else
    {
        const state = &physics.state;
        add("physics/motion", "Motion: " ~ (state.motion == PhysicsMotion.staticBody ? "static"
            : state.motion == PhysicsMotion.dynamicBody ? "dynamic" : "kinematic"));
        add("physics/position", "Position: " ~ vector(state.pose.position));
        add("physics/rotation", format("Rotation: %.6g, %.6g, %.6g, %.6g", state.pose.rotationX, state.pose.rotationY,
            state.pose.rotationZ, state.pose.rotationW));
        add("physics/velocity", "Velocity: " ~ vector(state.velocity));
        add("physics/angular", "Angular velocity: " ~ vector(state.angularVelocity));
        add("physics/sleeping", state.sleeping ? "Asleep" : "Awake");
        add("physics/collider", physics.hasCollider ? "Collider, from its settings:"
            : "Collider not reported, its scene defines it.");
        if (physics.hasCollider)
            add("physics/shape", "    " ~ shape(physics.collider));
    }
    if (physics.participates)
    {
        open("interactions", physics.step == 0 ? "Interactions" : "Interactions in step " ~ physics.step.to!string);
        if (physics.step == 0)
            add("interactions/none", "No step has completed yet.");
        else if (physics.interactions.length == 0 && physics.dropped == 0)
            add("interactions/none", "Physics reported none for this instance.");
        size_t line;
        void next(string text) { add("interactions/" ~ (line++).to!string, text); }
        foreach (interaction; physics.interactions)
        {
            next(heading(context, details.key.domain, interaction));
            if (interaction.contacts.length == 0)
                next("    Physics reported no points or normals for it.");
            foreach (contact; interaction.contacts)
            {
                // Short lines, because the list cuts long ones off.
                next("    Point " ~ vector(contact.point));
                next("    Normal " ~ vector(contact.normal));
                next(format("    Depth %.6g, impulse %.6g", contact.penetration, contact.normalImpulse) ~
                    (contact.shapeA != 0 || contact.shapeB != 0
                        ? ", shapes " ~ contact.shapeA.to!string ~ " and " ~ contact.shapeB.to!string : ""));
            }
        }
        if (physics.unlisted != 0)
            next(physics.unlisted.to!string ~ " more are not listed.");
        if (physics.dropped != 0)
            next("The step had too many events to keep. " ~ physics.dropped.to!string ~
                " are missing and can include this instance's.");
    }
    foreach (component; details.components)
    {
        open("component/" ~ component.identifier, component.name);
        foreach (property; component.properties)
            add("component/" ~ component.identifier ~ "/" ~ property.identifier, property.name ~ ": " ~
                property.value ~ (property.fixedBecause is null ? "" : "  (fixed)"), component.identifier,
                property.identifier);
    }
    return rows;
}

/// The editor for one value of the selected instance.
EditorText describeEditor(const InstanceDetails* details, string component, string property)
{
    if (details !is null)
        foreach (ref each; details.components)
            if (each.identifier == component)
                foreach (ref value; each.properties)
                    if (value.identifier == property)
                        return EditorText(each.name ~ " " ~ value.name, value.fixedBecause is null
                            ? "Enter " ~ value.accepts ~ "." : value.fixedBecause, value.input,
                            value.fixedBecause is null);
    return EditorText(null, null, null, false);
}

private string heading(EngineContext context, ulong domain, const Interaction interaction)
{
    const name = nameInstance(context, InstanceKey(domain, interaction.otherEntity, interaction.otherGeneration));
    string kind;
    final switch (interaction.kind)
    {
    case PhysicsEventKind.collision: kind = "Collision"; break;
    case PhysicsEventKind.contact: kind = "Contact"; break;
    case PhysicsEventKind.trigger: kind = "Trigger"; break;
    }
    string phase;
    final switch (interaction.phase)
    {
    case PhysicsPhase.begin: phase = "began"; break;
    case PhysicsPhase.persist: phase = "continued"; break;
    case PhysicsPhase.end: phase = "ended"; break;
    }
    return kind ~ " " ~ phase ~ " with " ~ (name is null ? "a removed instance" : name) ~ "  #" ~
        interaction.otherEntity.to!string;
}

private string vector(const PhysicsVector value)
{
    // Adding zero turns -0 into 0.
    return format("%.6g, %.6g, %.6g", value.x + 0.0, value.y + 0.0, value.z + 0.0);
}

private string shape(const ColliderComponent collider)
{
    string text;
    final switch (collider.shape)
    {
    case PhysicsShape.sphere: text = format("sphere, radius %.6g", collider.radius); break;
    case PhysicsShape.circle: text = format("circle, radius %.6g", collider.radius); break;
    case PhysicsShape.box:
        text = format("box, half size %.6g, %.6g, %.6g", collider.halfX, collider.halfY, collider.halfZ);
        break;
    case PhysicsShape.capsule:
        text = format("capsule, radius %.6g, half length %.6g", collider.radius, collider.halfY);
        break;
    case PhysicsShape.plane:
        text = format("plane, normal %.6g, %.6g, %.6g", collider.normalX, collider.normalY, collider.normalZ);
        break;
    case PhysicsShape.convexHull: text = "convex hull"; break;
    case PhysicsShape.triangleMesh: text = "triangle mesh"; break;
    }
    return text ~ (collider.resource.length == 0 ? "" : ", from " ~ collider.resource) ~
        (collider.trigger ? ", trigger" : "");
}
