// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of scripts/player.gd from Kenney's Starter Kit 3D Platformer.

const api = bluelava;
const scope = "platformer";
const transform = "bluelava.scene.transform";
const movementSpeed = 250;
const jumpStrength = 7;
const triggers = new Set(["Coin", "BrickDetector", "FallingPlatformArea"]);

let domain = 0;
let player = 0;
let model = 0;
let view = 0;
let footsteps = 0;
const sounds = {};

let gravity = 0;
let previouslyFloored = false;
let jumpSingle = true;
let jumpDouble = true;
let jumpHeld = false;
let jumpQueued = false;
let rotationY = 0;
let rotationDirection = 0;
let scale = [1, 1, 1];
let trailEmitting = false;
let animation = "";
let footstepsPlaying = false;

function entityNamed(name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    throw new Error("The level has no entity named " + name);
}

function actionValue(action) {
    if (Number(api.input_action_active(action)) === 0) return 0;
    return Math.min(1, Math.max(0, Number(api.input_action_value(action))));
}

function axis(negative, positive) {
    return actionValue(positive) - actionValue(negative);
}

function lerp(from, to, weight) {
    return from + (to - from) * weight;
}

function lerpAngle(from, to, weight) {
    const turn = 2 * Math.PI;
    const difference = (to - from) % turn;
    return from + ((2 * difference) % turn - difference) * weight;
}

function play(name) {
    const sound = api.audio_source(domain, sounds[name]);
    api.audio_stop(sound);
    api.audio_set_pitch(sound, 0.9 + Math.random() * 0.2);
    api.audio_play(sound);
}

function onFloor(x, y, z) {
    for (const hit of api.physics_overlap_sphere(domain, x, y + 0.29, z, 0.28)) {
        const id = Number(hit);
        if (id !== player && !triggers.has(api.entity_name(domain, id))) return true;
    }
    return false;
}

function viewYaw() {
    const qx = Number(api.component_get_number(domain, view, transform, "rotationX"));
    const qy = Number(api.component_get_number(domain, view, transform, "rotationY"));
    const qz = Number(api.component_get_number(domain, view, transform, "rotationZ"));
    const qw = Number(api.component_get_number(domain, view, transform, "rotationW"));
    return Math.atan2(2 * (qw * qy + qx * qz), 1 - 2 * (qx * qx + qy * qy));
}

function animate(name, speed = 1) {
    if (animation === name) {
        if (name === "walk") api.scene_set_animation_speed(domain, model, speed);
        return;
    }
    animation = name;
    api.scene_play_animation(domain, model, name, name === "jump" ? 0 : 1, speed);
}

function jump() {
    play("jump");
    gravity = -jumpStrength;
    scale = [0.5, 1.5, 0.5];
    if (jumpSingle) {
        jumpSingle = false;
        jumpDouble = true;
    } else {
        jumpDouble = false;
    }
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    player = Number(entity);
    model = entityNamed("Character");
    view = entityNamed("View");
    for (const name of ["jump", "land"]) sounds[name] = entityNamed("Sound-" + name);
    footsteps = api.audio_source(domain, player);
    api.event_on("input_action", event => {
        if (Number(event.owner) !== 0 || event.action !== "jump") return;
        if (event.pressed && !event.repeated) jumpQueued = true;
    });
}

function on_update(domainId, entity, deltaNs) {
    const delta = Number(deltaNs) / 1e9;
    const state = api.physics_body_state(domain, player);
    const [x, y, z] = [Number(state[1]), Number(state[2]), Number(state[3])];
    const floored = onFloor(x, y, z);
    const landed = floored && gravity > 2 && !previouslyFloored;
    previouslyFloored = floored;

    // Controls: camera-relative input, as Input.get_axis rotated by the view's yaw.
    let inputX = axis("move_left", "move_right");
    let inputZ = axis("move_forward", "move_back");
    const yaw = viewYaw();
    const rotatedX = inputX * Math.cos(yaw) + inputZ * Math.sin(yaw);
    const rotatedZ = -inputX * Math.sin(yaw) + inputZ * Math.cos(yaw);
    const length = Math.hypot(rotatedX, rotatedZ);
    const normalize = length > 1 ? 1 / length : 1;
    const movementX = rotatedX * normalize * movementSpeed * delta;
    const movementZ = rotatedZ * normalize * movementSpeed * delta;
    const jumpDown = Number(api.input_action_active("jump")) !== 0;
    if ((jumpQueued || (jumpDown && !jumpHeld)) && (jumpSingle || jumpDouble)) jump();
    jumpQueued = false;
    jumpHeld = jumpDown;

    // Gravity.
    gravity += 25 * delta;
    if (gravity > 0 && floored) {
        jumpSingle = true;
        gravity = 0;
    }

    // Effects: footsteps, the dust trail and idle, walk and jump animations.
    const speedFactor = Math.hypot(Number(state[8]), Number(state[10])) / movementSpeed / delta;
    let footstepsWanted = false;
    const trailWanted = floored && speedFactor > 0.75;
    if (trailWanted !== trailEmitting) {
        trailEmitting = trailWanted;
        api.component_set(domain, model, "bluelava.scene.particles", "emitting", trailWanted);
    }
    if (floored) {
        if (speedFactor > 0.05) {
            animate("walk", speedFactor);
            footstepsWanted = speedFactor > 0.3;
        } else {
            animate("idle");
        }
    } else {
        animate("jump");
    }
    if (footstepsWanted) api.audio_set_pitch(footsteps, speedFactor);
    if (footstepsWanted !== footstepsPlaying) {
        footstepsPlaying = footstepsWanted;
        if (footstepsWanted && Number(api.audio_state(footsteps)) === 0) api.audio_play(footsteps);
        else if (footstepsWanted) api.audio_resume(footsteps);
        else api.audio_pause(footsteps);
    }

    // Movement: the velocity eases toward the input; gravity drives the vertical velocity.
    const velocityX = lerp(Number(state[8]), movementX, delta * 10);
    const velocityZ = lerp(Number(state[10]), movementZ, delta * 10);
    api.physics_restore_body_state(domain, player, [state[0], x, y, z, 0, 0, 0, 1,
        velocityX, -gravity, velocityZ, 0, 0, 0, false]);

    // Rotation toward the direction of travel.
    if (Math.hypot(velocityZ, velocityX) > 0) rotationDirection = Math.atan2(velocityX, velocityZ);
    rotationY = lerpAngle(rotationY, rotationDirection, delta * 10);

    // Falling off the level restarts it.
    if (y < -10) {
        api.persistence_set_integer(scope, "coins", 0);
        api.persistence_set_text(scope, "falling", "{}");
        api.session_start_new_game();
        return;
    }

    // Squash and stretch, and the landing effect.
    scale = scale.map(value => lerp(value, 1, delta * 10));
    if (landed) {
        scale = [1.25, 0.75, 1.25];
        play("land");
    }

    const values = {
        translationX: x, translationY: y, translationZ: z,
        rotationX: 0, rotationY: Math.sin(rotationY / 2), rotationZ: 0, rotationW: Math.cos(rotationY / 2),
        scaleX: scale[0], scaleY: scale[1], scaleZ: scale[2]
    };
    for (const field in values) api.component_set_number(domain, model, transform, field, values[field]);
}
