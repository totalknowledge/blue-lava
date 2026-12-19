// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of scripts/view.gd: the camera follows the player, orbits, zooms and eases into place.
// Blue Lava addition: the mouse wheel zooms, and dragging with the right mouse button held turns the camera.

const api = bluelava;
const transform = "bluelava.scene.transform";
const zoomMinimum = 16;
const zoomMaximum = 4;
const zoomSpeed = 10;
const rotationSpeed = 120;
// Each wheel notch moves the zoom target by this many units.
const wheelZoomStep = 1;
// Degrees the camera turns for each pixel the pointer moves while the right mouse button is held.
const dragDegreesPerPixel = 0.25;

let domain = 0;
let view = 0;
let camera = 0;
let player = 0;
let position = [0, 0, 0];
let rotation = [-25, 45];
let cameraRotation = [-25, 45];
let cameraDistance = 10;
let zoom = 10;
let dragging = false;
let pointer = null;
let dragX = 0;
let dragY = 0;
let wheelSteps = 0;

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

// Wheel deltas are notches, or 120 per notch on some devices. Ignore horizontal and implausible values.
function wheelNotches(event) {
    const dx = Number(event.delta_x);
    let dy = Number(event.delta_y);
    if (!Number.isFinite(dx) || !Number.isFinite(dy) || Math.abs(dx) > 0.5) return 0;
    if (Math.abs(dy) >= 60) dy /= 120;
    return Math.abs(dy) > 3 ? 0 : dy;
}

function onMouse(event) {
    if (Number(event.owner) !== 0) return;
    // Mouse input that arrives while a menu is open must not move the camera after it closes.
    const playing = api.session_state() === "active";
    if (event.action === "camera_drag") {
        if (event.pressed && !event.repeated) {
            dragging = playing;
            pointer = null;
        } else if (event.released || event.cancelled) {
            dragging = false;
        }
    } else if (event.action === "camera_pointer") {
        // Pointer positions are window coordinates, so the turn comes from the change between them.
        const next = [Number(event.x), Number(event.y)];
        if (!next.every(Number.isFinite)) return;
        if (dragging && playing && pointer) {
            dragX += next[0] - pointer[0];
            dragY += next[1] - pointer[1];
        }
        pointer = next;
    } else if (event.action === "camera_zoom" && playing) {
        wheelSteps += wheelNotches(event);
    }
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
    api.event_on("input_action", onMouse);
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
    // Dragging right turns the camera like the right arrow; dragging up raises it like the up arrow.
    cameraRotation[0] = Math.max(-80, Math.min(-10, cameraRotation[0] + dragY * dragDegreesPerPixel));
    cameraRotation[1] += dragX * dragDegreesPerPixel;
    dragX = 0;
    dragY = 0;
    zoom += (actionValue("zoom_out") - actionValue("zoom_in")) * zoomSpeed * delta;
    // Wheel up zooms in.
    zoom -= wheelSteps * wheelZoomStep;
    wheelSteps = 0;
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
