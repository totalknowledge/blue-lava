// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman
// Main menu backdrop: the camera slowly orbits the character idling on the large grass platform.

const api = bluelava;
const transform = "bluelava.scene.transform";
const pitch = -20 * Math.PI / 180;

let domain = 0;
let view = 0;
let character = 0;
let idling = false;

function entityNamed(name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    throw new Error("The backdrop has no entity named " + name);
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    view = Number(entity);
    character = entityNamed("Character");
}

function on_update() {
    if (!idling) {
        api.scene_play_animation(domain, character, "idle", 1);
        idling = true;
    }
    const yaw = Number(api.domain_simulation_time(domain)) / 1e9 * 0.15;
    const sy = Math.sin(yaw / 2), cy = Math.cos(yaw / 2), sp = Math.sin(pitch / 2), cp = Math.cos(pitch / 2);
    api.component_set_number(domain, view, transform, "rotationX", cy * sp);
    api.component_set_number(domain, view, transform, "rotationY", sy * cp);
    api.component_set_number(domain, view, transform, "rotationZ", -sy * sp);
    api.component_set_number(domain, view, transform, "rotationW", cy * cp);
}
