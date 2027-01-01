// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.script;

import bluelava.core.context : EngineContext;
import bluelava.core.entity_model : Entity, EntityReference;
import bluelava.core.scripting;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api;
import bluelava.sulfur.native;
import std.conv : to;

/// Scene surface of the script API: scripts drive the scene representations of entities through the
/// active `bluelava.scene` provider's `SceneEntityAssociation`. Entities are addressed by numeric
/// `Domain.id()` and entity identifiers, as in the rest of the script API; scripts never receive
/// scene instances, nodes or native handles. Transforms, placement and visibility are component and
/// entity state, so scripts change them through the component and entity surfaces. Pass
/// `functions()` to `ScriptRuntime.create` as additional functions; the object and the capability
/// must outlive that runtime.
final class ScriptSceneApi
{
    private EngineContext engine;
    private SceneEntityAssociation scene;

    this(EngineContext engine, SceneEntityAssociation association)
    {
        this.engine = engine;
        scene = association;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        return [
            ScriptFunction(ScriptApiSurface.scene, "scene_path",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptSceneApi, "findPath", "scene_path"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_play_animation", null,
                &scriptCallTrampoline!(ScriptSceneApi, "playAnimation", "scene_play_animation"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_I64])),
            ScriptFunction(ScriptApiSurface.scene, "scene_set_animation_speed",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptSceneApi, "setAnimationSpeed", "scene_set_animation_speed"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_animation_speed",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_F64),
                &scriptCallTrampoline!(ScriptSceneApi, "animationSpeed", "scene_animation_speed"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_stop_animation",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptSceneApi, "stopAnimation", "scene_stop_animation"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_set_light_color",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptSceneApi, "setLightColor", "scene_set_light_color"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_particles_emit",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptSceneApi, "emitParticles", "scene_particles_emit"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_particles_restart",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptSceneApi, "restartParticles", "scene_particles_restart"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_particles_clear",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptSceneApi, "clearParticles", "scene_particles_clear"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_particles_destroy",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptSceneApi, "destroyParticles", "scene_particles_destroy"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_particles_count",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptSceneApi, "particleCount", "scene_particles_count"), self),
        ];
    }

    /// scene_play_animation(domain, entity, animation[, loop[, speed]]) starts a named animation.
    sulfur_status playAnimation(ref ScriptCall call)
    {
        if (call.arguments.length < 3 || call.arguments.length > 5)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 3 to 5 arguments");
        EntityReference entity;
        string animation;
        long loop;
        double speed = 1;
        if (!entityArgument(call, entity) || !call.text(2, animation) ||
            (call.arguments.length >= 4 && !flag(call, 3, loop)) ||
            (call.arguments.length == 5 && !call.floating(4, speed)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.playAnimation(entity, animation, loop != 0, failure, speed), failure);
    }

    sulfur_status setAnimationSpeed(ref ScriptCall call)
    {
        EntityReference entity;
        double speed;
        if (!call.expectArguments(3) || !entityArgument(call, entity) || !call.floating(2, speed))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.setAnimationSpeed(entity, speed, failure), failure);
    }

    sulfur_status animationSpeed(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        double speed;
        auto status = scene.animationSpeed(entity, speed, failure);
        return status == SceneStatus.success ? call.returnFloat(speed) : sceneResult(call, status, failure);
    }

    /// scene_stop_animation(domain, entity)
    sulfur_status stopAnimation(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.stopAnimation(entity, failure), failure);
    }

    /// scene_set_light_color(domain, entity, red, green, blue): colors every light of the entity's
    /// representation.
    sulfur_status setLightColor(ref ScriptCall call)
    {
        EntityReference entity;
        double red, green, blue;
        if (!call.expectArguments(5) || !entityArgument(call, entity) || !call.floating(2, red) ||
            !call.floating(3, green) || !call.floating(4, blue))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.setLightColor(entity, cast(float) red, cast(float) green, cast(float) blue,
            failure), failure);
    }

    /// scene_particles_emit(domain, entity, count): emits a burst from the entity's particle emitter and
    /// returns the number of particles emitted.
    sulfur_status emitParticles(ref ScriptCall call)
    {
        EntityReference entity;
        long count;
        if (!call.expectArguments(3) || !entityArgument(call, entity) || !call.integer(2, count))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (count < 0 || count > uint.max)
            return call.failRuntime("invalid particle count " ~ to!string(count));
        SceneFailure failure;
        uint emitted;
        SceneStatus status = scene.emitParticles(entity, cast(uint) count, emitted, failure);
        return status == SceneStatus.success ? call.returnInteger(emitted) : call.failRuntime(failure.describe());
    }

    /// scene_particles_restart(domain, entity)
    sulfur_status restartParticles(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.restartParticles(entity, failure), failure);
    }

    /// scene_particles_clear(domain, entity): removes the entity's live particles.
    sulfur_status clearParticles(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.clearParticles(entity, failure), failure);
    }

    /// scene_particles_destroy(domain, entity): destroys the emitter and its particles at once and
    /// removes the entity's particle component.
    sulfur_status destroyParticles(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.destroyParticles(entity, failure), failure);
    }

    /// scene_particles_count(domain, entity): the number of live particles.
    sulfur_status particleCount(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(2) || !entityArgument(call, entity))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        uint count;
        SceneStatus status = scene.particleCount(entity, count, failure);
        return status == SceneStatus.success ? call.returnInteger(count) : call.failRuntime(failure.describe());
    }

    /// The live entity named by the domain and entity identifiers in arguments 0 and 1.
    private string pathResult;

    sulfur_status findPath(ref ScriptCall call)
    {
        EntityReference entity;
        if (!call.expectArguments(10) || !entityArgument(call, entity)) return SULFUR_STATUS_INVALID_ARGUMENT;
        double[8] args;
        foreach (i, ref v; args)
            if (!call.floating(i + 2, v)) return SULFUR_STATUS_INVALID_ARGUMENT;
        Route route;
        foreach (domain; engine.domains().enumerate())
            if (domain.id() == entity.domainIdentifier)
                if (auto nav = domain.components().get!SceneNavigationComponent(entity))
                    route = nav.query(args[0 .. 3], args[3 .. 6], args[6], args[7]);
        pathResult = route.json();
        if (call.result !is null)
        {
            *call.result = sulfur_embed_value.init;
            call.result.kind = SULFUR_EMBED_STRING;
            call.result.as.string.data = pathResult.ptr;
            call.result.as.string.size = pathResult.length;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private bool entityArgument(ref ScriptCall call, out EntityReference entity)
    {
        ulong domainId, entityId;
        if (!call.identifier(0, domainId) || !call.identifier(1, entityId))
            return false;
        foreach (domain; engine.domains().enumerate())
        {
            if (domain.id() != domainId)
                continue;
            Entity live;
            if (!domain.entities().lookup(entityId, live))
            {
                call.failRuntime("unknown entity " ~ to!string(entityId));
                return false;
            }
            entity = live.reference();
            return true;
        }
        call.failRuntime("unknown domain " ~ to!string(domainId));
        return false;
    }

    private static bool flag(ref ScriptCall call, size_t index, out long value)
    {
        if (call.arguments[index].kind == SULFUR_EMBED_BOOL)
        {
            value = call.arguments[index].as.boolean ? 1 : 0;
            return true;
        }
        return call.integer(index, value);
    }

    private static sulfur_status sceneResult(ref ScriptCall call, SceneStatus status, SceneFailure failure)
    {
        if (status == SceneStatus.success)
            return call.returnNothing();
        return call.failRuntime(failure.describe());
    }
}
