// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// What the physics solver did in the latest step. It watches the events that Physics sends to every listener and
/// reads bodies through the Physics capability, so the simulation runs as it does without it.
module bluelava.player.development.contacts;

import bluelava.core.component : ComponentManager;
import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : Entity, EntityLifecycleState, EntityReference;
import bluelava.modules.physics.api;
import bluelava.modules.physics.events;
import std.algorithm.searching : canFind;

/// The most events kept of one step. The selected entity's come first once there is no room.
enum size_t maximumStepEvents = 2_048;
private enum size_t reservedStepEvents = 64;
/// The most interactions listed for one entity.
enum size_t maximumInteractions = 32;

/// One reported interaction, as the selected entity sees it.
struct Interaction
{
    ulong otherEntity;
    uint otherGeneration;
    PhysicsEventKind kind;
    PhysicsPhase phase;
    /// Normals point from the selected entity toward the other one.
    PhysicsContact[] contacts;
}

struct PhysicsSnapshot
{
    /// Why there is no live body, or null when `state` holds one.
    string missing;
    /// Whether the entity takes part in physics at all, so interactions can be expected.
    bool participates;
    PhysicsState state;
    /// The settings of the collider component. Physics does not report the shape it made of them.
    bool hasCollider;
    ColliderComponent collider;
    /// The latest completed step of the domain, or 0 before the first.
    ulong step;
    Interaction[] interactions;
    /// Interactions of this entity beyond the ones listed.
    size_t unlisted;
    /// Events of the step that were not kept, which can include this entity's.
    size_t dropped;
}

private struct StepEvents
{
    ulong step;
    PhysicsEvent[] events;
    size_t dropped;

    void begin(ulong number)
    {
        step = number;
        events.length = 0;
        cast(void) events.assumeSafeAppend();
        dropped = 0;
    }
}

private final class DomainEvents
{
    Domain domain;
    /// The step that ran last, and the one before it. While a step still runs, the earlier one is the completed one.
    StepEvents current, previous;
}

final class PhysicsWatch
{
    private EngineContext context;
    private sulfur_event_subscription[3] subscriptions;
    private DomainEvents[ulong] domains;
    private ulong watchedDomain, watchedEntity;

    bool attach(EngineContext context)
    {
        this.context = context;
        // Before every other listener, which can stop an event. Watching never does.
        foreach (index, type; [&physicsCollisionEventType, &physicsContactEventType, &physicsTriggerEventType])
            if (context.registerEvent(type, int.max, &receive, cast(void*) this, &subscriptions[index]) !=
                SULFUR_STATUS_SUCCESS)
                return false;
        return true;
    }

    void close()
    {
        if (context !is null && !context.isDestroyed())
            foreach (ref subscription; subscriptions)
                if (subscription != 0)
                    cast(void) context.unregisterEvent(subscription);
        subscriptions[] = 0;
        domains = null;
    }

    /// The entity whose events are kept even in a step with more events than fit.
    void watch(ulong domain, ulong entity)
    {
        watchedDomain = domain;
        watchedEntity = entity;
    }

    /// Forgets domains that are gone.
    void keep(const ulong[] live)
    {
        foreach (id; domains.keys)
            if (!live.canFind(id))
                domains.remove(id);
    }

    private extern(C) static sulfur_event_flow receive(const(void)* payload, void* user)
    {
        try
            (cast(PhysicsWatch) user).record(*cast(const(PhysicsEvent)*) payload);
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private void record(const ref PhysicsEvent event)
    {
        auto found = event.domainIdentifier in domains;
        if (found is null)
        {
            foreach (domain; context.domains().enumerate())
            {
                if (domain.id() != event.domainIdentifier)
                    continue;
                auto added = new DomainEvents;
                added.domain = domain;
                domains[event.domainIdentifier] = added;
                found = event.domainIdentifier in domains;
                break;
            }
            if (found is null)
                return;
        }
        auto kept = *found;
        // Physics sends the events of a step before the step counts as completed.
        const ulong step = kept.domain.completedUpdates() + 1;
        if (kept.current.step != step)
        {
            auto reused = kept.previous;
            kept.previous = kept.current;
            kept.current = reused;
            kept.current.begin(step);
        }
        const bool watched = event.domainIdentifier == watchedDomain &&
            (event.entityA == watchedEntity || event.entityB == watchedEntity);
        if (kept.current.events.length < maximumStepEvents + (watched ? reservedStepEvents : 0))
            kept.current.events ~= event;
        else
            ++kept.current.dropped;
    }

    PhysicsSnapshot inspect(Domain domain, Entity entity)
    {
        PhysicsSnapshot result;
        auto reference = entity.reference();
        auto components = domain.components();
        const bool hasBody = components.has!RigidBodyComponent(reference);
        result.hasCollider = components.has!ColliderComponent(reference);
        if (result.hasCollider)
            result.collider = *components.get!ColliderComponent(reference);
        result.participates = hasBody;
        result.step = domain.completedUpdates();
        auto physics = cast(PhysicsCapability) context.modules().capabilityProvider(physicsCapability);
        if (!hasBody)
            result.missing = result.hasCollider ? "This entity has a collider but no body, so Physics ignores it."
                : "This entity has no physics components.";
        else if (physics is null)
            result.missing = "No physics module is active.";
        else if (physics.state(reference, result.state) != PhysicsStatus.success)
        {
            auto body = components.get!RigidBodyComponent(reference);
            result.missing = entity.state() != EntityLifecycleState.active ? "No live body while the entity is inactive."
                : !result.hasCollider && body.authoredBody.length == 0
                ? "No live body. The entity needs a collider as well."
                : "No live body yet. Physics makes one in the next step.";
        }

        auto found = domain.id() in domains;
        if (found is null || result.step == 0)
            return result;
        auto kept = *found;
        const(StepEvents)* events = kept.current.step == result.step ? &kept.current
            : kept.previous.step == result.step ? &kept.previous : null;
        // Another step without an event reported nothing.
        if (events is null)
            return result;
        result.dropped = events.dropped;
        foreach (const ref event; events.events)
        {
            const bool first = event.entityA == reference.entityIdentifier && event.generationA == reference.generation;
            const bool second = event.entityB == reference.entityIdentifier && event.generationB == reference.generation;
            if (!first && !second)
                continue;
            result.participates = true;
            if (result.interactions.length == maximumInteractions)
            {
                ++result.unlisted;
                continue;
            }
            Interaction seen;
            seen.otherEntity = first ? event.entityB : event.entityA;
            seen.otherGeneration = first ? event.generationB : event.generationA;
            seen.kind = event.kind;
            seen.phase = event.phase;
            foreach (contact; event.contacts[0 .. event.contactCount])
            {
                PhysicsContact own = contact;
                if (!first)
                {
                    own.normal = PhysicsVector(0 - contact.normal.x, 0 - contact.normal.y, 0 - contact.normal.z);
                    own.shapeA = contact.shapeB;
                    own.shapeB = contact.shapeA;
                }
                seen.contacts ~= own;
            }
            result.interactions ~= seen;
        }
        return result;
    }
}
