// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of scripts/view.gd: the camera follows the player, orbits, zooms and eases into place.

const api = bluelava;
const transform = "bluelava.scene.transform";
const zoomMinimum = 16;
const zoomMaximum = 4;
const zoomSpeed = 10;
const rotationSpeed = 120;

let domain = 0;
let view = 0;
let camera = 0;
let player = 0;
let position = [0, 0, 0];
let rotation = [-25, 45];
let cameraRotation = [-25, 45];
let cameraDistance = 10;
let zoom = 10;

function entityNamed(name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    throw new Error("The level has no entity named " + name);
}

function get(entity, field) {
    return Number(api.component_get_number(domain, entity, transform, field));
}

function actionValue(action) {
    return Math.min(1, Math.max(0, Number(api.input_action_value(action))));
}

function lerp(from, to, weight) {
    return from + (to - from) * weight;
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    view = Number(entity);
    camera = entityNamed("Camera");
    player = entityNamed("Player");
    position = ["translationX", "translationY", "translationZ"].map(field => get(view, field));
    const [qx, qy, qz, qw] = ["rotationX", "rotationY", "rotationZ", "rotationW"].map(field => get(view, field));
    const degrees = 180 / Math.PI;
    rotation = [Math.asin(Math.max(-1, Math.min(1, 2 * (qw * qx - qy * qz)))) * degrees,
        Math.atan2(2 * (qw * qy + qx * qz), 1 - 2 * (qx * qx + qy * qy)) * degrees];
    cameraRotation = rotation.slice();
    cameraDistance = get(camera, "translationZ");
    zoom = cameraDistance;
}

function on_update(domainId, entity, deltaNs) {
    const delta = Number(deltaNs) / 1e9;
    const state = api.physics_body_state(domain, player);
    position = position.map((value, axis) => lerp(value, Number(state[axis + 1]), delta * 4));
    rotation = rotation.map((value, axis) => lerp(value, cameraRotation[axis], delta * 6));
    cameraDistance = lerp(cameraDistance, zoom, 8 * delta);

    let pitchInput = actionValue("camera_down") - actionValue("camera_up");
    let yawInput = actionValue("camera_right") - actionValue("camera_left");
    const length = Math.hypot(pitchInput, yawInput);
    if (length > 1) {
        pitchInput /= length;
        yawInput /= length;
    }
    cameraRotation[0] = Math.max(-80, Math.min(-10, cameraRotation[0] + pitchInput * rotationSpeed * delta));
    cameraRotation[1] += yawInput * rotationSpeed * delta;
    zoom += (actionValue("zoom_out") - actionValue("zoom_in")) * zoomSpeed * delta;
    zoom = Math.max(zoomMaximum, Math.min(zoomMinimum, zoom));

    // Rotation order YXZ, as Godot applies rotation_degrees.
    const halfPitch = rotation[0] * Math.PI / 360;
    const halfYaw = rotation[1] * Math.PI / 360;
    const values = {
        translationX: position[0], translationY: position[1], translationZ: position[2],
        rotationX: Math.cos(halfYaw) * Math.sin(halfPitch), rotationY: Math.sin(halfYaw) * Math.cos(halfPitch),
        rotationZ: -Math.sin(halfYaw) * Math.sin(halfPitch), rotationW: Math.cos(halfYaw) * Math.cos(halfPitch)
    };
    for (const field in values) api.component_set_number(domain, view, transform, field, values[field]);
    api.component_set_number(domain, camera, transform, "translationZ", cameraDistance);
}
