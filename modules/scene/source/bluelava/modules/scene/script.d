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
            ScriptFunction(ScriptApiSurface.scene, "scene_play_animation", null,
                &scriptCallTrampoline!(ScriptSceneApi, "playAnimation", "scene_play_animation"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_I64])),
            ScriptFunction(ScriptApiSurface.scene, "scene_stop_animation",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptSceneApi, "stopAnimation", "scene_stop_animation"), self),
            ScriptFunction(ScriptApiSurface.scene, "scene_set_light_color",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptSceneApi, "setLightColor", "scene_set_light_color"), self),
        ];
    }

    /// scene_play_animation(domain, entity, animation[, loop]): plays the named animation of the scene
    /// that contains the entity, from its start. `loop` defaults to 0.
    sulfur_status playAnimation(ref ScriptCall call)
    {
        if (call.arguments.length != 3 && call.arguments.length != 4)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 3 or 4 arguments");
        EntityReference entity;
        string animation;
        long loop;
        if (!entityArgument(call, entity) || !call.text(2, animation) ||
            (call.arguments.length == 4 && !flag(call, 3, loop)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        SceneFailure failure;
        return sceneResult(call, scene.playAnimation(entity, animation, loop != 0, failure), failure);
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

    /// The live entity named by the domain and entity identifiers in arguments 0 and 1.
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
