// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.script;

import bluelava.core.context : EngineContext;
import bluelava.core.entity_model : Entity, EntityReference;
import bluelava.core.scripting;
import bluelava.core.scripting_runtime : scriptEventIntegers;
import bluelava.modules.physics.events;
import bluelava.modules.physics.api;
import bluelava.sulfur.native;
import std.conv : to;

final class ScriptPhysicsApi
{
    private EngineContext engine;

    this(EngineContext engine) { this.engine = engine; }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        auto location = new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
            SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
            SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64]);
        return [
            ScriptFunction(ScriptApiSurface.physics, "physics_force", location,
                &scriptCallTrampoline!(ScriptPhysicsApi, "force", "physics_force"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_impulse", location,
                &scriptCallTrampoline!(ScriptPhysicsApi, "impulse", "physics_impulse"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_torque",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptPhysicsApi, "torque", "physics_torque"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_raycast",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptPhysicsApi, "raycast", "physics_raycast"), self),
        ];
    }

    private PhysicsCapability provider()
    {
        return cast(PhysicsCapability) engine.modules().capabilityProvider(physicsCapability);
    }

    private bool entityArgument(ref ScriptCall call, out EntityReference reference)
    {
        ulong domainId, entityId;
        if (!call.identifier(0, domainId) || !call.identifier(1, entityId))
            return false;
        foreach (domain; engine.domains().enumerate())
        {
            Entity entity;
            if (domain.id() == domainId && domain.entities().lookup(entityId, entity))
            {
                reference = entity.reference();
                return true;
            }
        }
        call.failRuntime("unknown entity");
        return false;
    }

    private static bool vectorArgument(ref ScriptCall call, size_t start, out PhysicsVector vector)
    {
        return call.floating(start, vector.x) && call.floating(start + 1, vector.y) &&
            call.floating(start + 2, vector.z);
    }

    private static sulfur_status result(ref ScriptCall call, PhysicsStatus status)
    {
        return status == PhysicsStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status force(ref ScriptCall call)
    {
        EntityReference entity;
        PhysicsVector vector, at;
        if (!call.expectArguments(8) || !entityArgument(call, entity) ||
            !vectorArgument(call, 2, vector) || !vectorArgument(call, 5, at))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        return physics is null ? call.failRuntime("physics is unavailable") :
            result(call, physics.applyForce(entity, vector, at));
    }

    sulfur_status impulse(ref ScriptCall call)
    {
        EntityReference entity;
        PhysicsVector vector, at;
        if (!call.expectArguments(8) || !entityArgument(call, entity) ||
            !vectorArgument(call, 2, vector) || !vectorArgument(call, 5, at))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        return physics is null ? call.failRuntime("physics is unavailable") :
            result(call, physics.applyImpulse(entity, vector, at));
    }

    sulfur_status torque(ref ScriptCall call)
    {
        EntityReference entity;
        PhysicsVector vector;
        if (!call.expectArguments(5) || !entityArgument(call, entity) || !vectorArgument(call, 2, vector))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        return physics is null ? call.failRuntime("physics is unavailable") :
            result(call, physics.applyTorque(entity, vector));
    }

    sulfur_status raycast(ref ScriptCall call)
    {
        ulong domain;
        PhysicsVector origin, displacement;
        if (!call.expectArguments(7) || !call.identifier(0, domain) ||
            !vectorArgument(call, 1, origin) || !vectorArgument(call, 4, displacement))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        if (physics is null)
            return call.failRuntime("physics is unavailable");
        PhysicsHit hit;
        auto status = physics.raycast(domain, origin, displacement, PhysicsQuery.init, hit);
        if (status != PhysicsStatus.success)
            return call.failRuntime(to!string(status));
        if (hit.entity.entityIdentifier > long.max)
            return call.failRuntime("entity identifier exceeds scripting integer range");
        return call.returnInteger(cast(long) hit.entity.entityIdentifier);
    }
}

ScriptEvent[] physicsScriptEvents()
{
    return [
        ScriptEvent(ScriptApiSurface.physics, "physics_collision", &physicsCollisionEventType, &convertPhysicsEvent),
        ScriptEvent(ScriptApiSurface.physics, "physics_contact", &physicsContactEventType, &convertPhysicsEvent),
        ScriptEvent(ScriptApiSurface.physics, "physics_trigger", &physicsTriggerEventType, &convertPhysicsEvent),
    ];
}

private extern(C) sulfur_status convertPhysicsEvent(const(void)* payload, void*, sulfur_embed_value* argument) nothrow
{
    if (payload is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    auto event = cast(const(PhysicsEvent)*) payload;
    string[8] keys = ["domain", "entity_a", "entity_b", "generation_a", "generation_b", "kind", "phase", "contacts"];
    ulong[8] values = [event.domainIdentifier, event.entityA, event.entityB, event.generationA,
        event.generationB, event.kind, event.phase, event.contactCount];
    return scriptEventIntegers(keys[], values[], argument);
}
