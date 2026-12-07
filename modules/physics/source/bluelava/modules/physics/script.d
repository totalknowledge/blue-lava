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
            ScriptFunction(ScriptApiSurface.physics, "physics_angular_impulse",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptPhysicsApi, "angularImpulse", "physics_angular_impulse"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_raycast",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptPhysicsApi, "raycast", "physics_raycast"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_overlap_sphere",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptPhysicsApi, "overlapSphere", "physics_overlap_sphere"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_sweep_sphere",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptPhysicsApi, "sweepSphere", "physics_sweep_sphere"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_overlap_collider",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptPhysicsApi, "overlapCollider", "physics_overlap_collider"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_sweep_collider",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptPhysicsApi, "sweepCollider", "physics_sweep_collider"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_body_state",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptPhysicsApi, "bodyState", "physics_body_state"), self),
            ScriptFunction(ScriptApiSurface.physics, "physics_restore_body_state",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_ARRAY]),
                &scriptCallTrampoline!(ScriptPhysicsApi, "restoreBodyState", "physics_restore_body_state"), self),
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
        return hitEntity(call, status, hit);
    }

    sulfur_status overlapSphere(ref ScriptCall call)
    {
        ulong domain;
        PhysicsPose pose;
        ColliderComponent sphere;
        if (!call.expectArguments(5) || !call.identifier(0, domain) ||
            !vectorArgument(call, 1, pose.position) || !call.floating(4, sphere.radius))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        if (physics is null)
            return call.failRuntime("physics is unavailable");
        EntityReference[] hits;
        auto status = physics.overlap(domain, sphere, pose, PhysicsQuery.init, hits);
        return overlapEntities(call, status, hits);
    }

    private static sulfur_status overlapEntities(ref ScriptCall call, PhysicsStatus status,
        const(EntityReference)[] hits)
    {
        if (status != PhysicsStatus.success)
            return call.failRuntime(to!string(status));
        auto items = new sulfur_embed_value[hits.length];
        foreach (index, ref hit; hits)
        {
            if (hit.entityIdentifier > long.max)
                return call.failRuntime("entity identifier exceeds scripting integer range");
            items[index].kind = SULFUR_EMBED_I64;
            items[index].as.i64 = cast(long) hit.entityIdentifier;
        }
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value array;
        array.kind = SULFUR_EMBED_ARRAY;
        array.as.array.items = items.ptr;
        array.as.array.count = items.length;
        return sulfur_embed_value_retain(&array, call.result);
    }

    sulfur_status sweepSphere(ref ScriptCall call)
    {
        ulong domain;
        PhysicsPose pose;
        ColliderComponent sphere;
        PhysicsVector displacement;
        if (!call.expectArguments(8) || !call.identifier(0, domain) ||
            !vectorArgument(call, 1, pose.position) || !call.floating(4, sphere.radius) ||
            !vectorArgument(call, 5, displacement))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        if (physics is null)
            return call.failRuntime("physics is unavailable");
        PhysicsHit hit;
        auto status = physics.sweep(domain, sphere, pose, displacement, PhysicsQuery.init, hit);
        return hitEntity(call, status, hit);
    }

    private bool colliderQuery(ref ScriptCall call, out EntityReference entity, out ColliderComponent shape,
        out PhysicsPose pose)
    {
        if (!entityArgument(call, entity) || !vectorArgument(call, 2, pose.position) ||
            !call.floating(5, pose.rotationX) || !call.floating(6, pose.rotationY) ||
            !call.floating(7, pose.rotationZ) || !call.floating(8, pose.rotationW))
            return false;
        foreach (domain; engine.domains().enumerate())
        {
            if (domain.id() != entity.domainIdentifier)
                continue;
            if (auto collider = domain.components().get!ColliderComponent(entity))
            {
                shape = *collider;
                return true;
            }
            break;
        }
        call.failRuntime("entity has no collider component");
        return false;
    }

    sulfur_status overlapCollider(ref ScriptCall call)
    {
        EntityReference entity;
        ColliderComponent shape;
        PhysicsPose pose;
        if (!call.expectArguments(9) || !colliderQuery(call, entity, shape, pose))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        if (physics is null)
            return call.failRuntime("physics is unavailable");
        EntityReference[] hits;
        auto status = physics.overlap(entity.domainIdentifier, shape, pose, PhysicsQuery.init, hits);
        return overlapEntities(call, status, hits);
    }

    sulfur_status sweepCollider(ref ScriptCall call)
    {
        EntityReference entity;
        ColliderComponent shape;
        PhysicsPose pose;
        PhysicsVector displacement;
        if (!call.expectArguments(12) || !colliderQuery(call, entity, shape, pose) ||
            !vectorArgument(call, 9, displacement))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        if (physics is null)
            return call.failRuntime("physics is unavailable");
        PhysicsHit hit;
        auto status = physics.sweep(entity.domainIdentifier, shape, pose, displacement, PhysicsQuery.init, hit);
        return hitEntity(call, status, hit);
    }

    private static sulfur_status hitEntity(ref ScriptCall call, PhysicsStatus status, const ref PhysicsHit hit)
    {
        if (status != PhysicsStatus.success)
            return call.failRuntime(to!string(status));
        if (hit.entity.entityIdentifier > long.max)
            return call.failRuntime("entity identifier exceeds scripting integer range");
        return call.returnInteger(cast(long) hit.entity.entityIdentifier);
    }

    sulfur_status angularImpulse(ref ScriptCall call)
    {
        EntityReference entity;
        PhysicsVector impulse;
        if (!call.expectArguments(5) || !entityArgument(call, entity) || !vectorArgument(call, 2, impulse))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        return physics is null ? call.failRuntime("physics is unavailable") :
            result(call, physics.applyAngularImpulse(entity, impulse));
    }

    sulfur_status bodyState(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto physics = provider();
        if (physics is null)
            return call.failRuntime("physics is unavailable");
        PhysicsState state;
        auto status = physics.state(entity, state);
        if (status != PhysicsStatus.success || call.result is null)
            return result(call, status);
        double[13] numbers = [state.pose.position.x, state.pose.position.y, state.pose.position.z,
            state.pose.rotationX, state.pose.rotationY, state.pose.rotationZ, state.pose.rotationW,
            state.velocity.x, state.velocity.y, state.velocity.z,
            state.angularVelocity.x, state.angularVelocity.y, state.angularVelocity.z];
        sulfur_embed_value[15] items;
        items[0].kind = SULFUR_EMBED_I64;
        items[0].as.i64 = state.motion;
        foreach (index, number; numbers)
        {
            items[index + 1].kind = SULFUR_EMBED_F64;
            items[index + 1].as.f64 = number;
        }
        items[$ - 1].kind = SULFUR_EMBED_BOOL;
        items[$ - 1].as.boolean = state.sleeping;
        sulfur_embed_value array;
        array.kind = SULFUR_EMBED_ARRAY;
        array.as.array.items = items.ptr;
        array.as.array.count = items.length;
        return sulfur_embed_value_retain(&array, call.result);
    }

    sulfur_status restoreBodyState(ref ScriptCall call)
    {
        import std.math : isFinite;
        EntityReference entity;
        if (!call.expectArguments(3) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto data = &call.arguments[2];
        if (data.kind != SULFUR_EMBED_ARRAY || data.as.array.count != 15 || data.as.array.items is null)
            return call.failRuntime("expected a physics body state array");
        auto items = cast(sulfur_embed_value*) data.as.array.items;
        long motion;
        if (sulfur_embed_value_to_i64(items, &motion) != SULFUR_STATUS_SUCCESS ||
            motion < PhysicsMotion.min || motion > PhysicsMotion.max || items[14].kind != SULFUR_EMBED_BOOL)
            return call.failRuntime("invalid body motion or sleeping state");
        double[13] numbers;
        foreach (index, ref number; numbers)
            if (sulfur_embed_value_to_f64(items + index + 1, &number) != SULFUR_STATUS_SUCCESS || !number.isFinite)
                return call.failRuntime("physics state must contain finite numbers");
        PhysicsState state;
        state.motion = cast(PhysicsMotion) motion;
        state.pose = PhysicsPose(PhysicsVector(numbers[0], numbers[1], numbers[2]), numbers[3], numbers[4],
            numbers[5], numbers[6]);
        state.velocity = PhysicsVector(numbers[7], numbers[8], numbers[9]);
        state.angularVelocity = PhysicsVector(numbers[10], numbers[11], numbers[12]);
        state.sleeping = items[14].as.boolean;
        auto physics = provider();
        return physics is null ? call.failRuntime("physics is unavailable") :
            result(call, physics.restoreState(entity, state));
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
