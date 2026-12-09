// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of objects/brick.gd: a brick breaks when the player hits its bottom detector.

const api = bluelava;
const transform = "bluelava.scene.transform";

let domain = 0;
let brick = 0;
let detector = 0;
let sound = 0;
let exploded = false;
let hit = false;

function entityNamed(name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    throw new Error("The level has no entity named " + name);
}

// The detector is the BrickDetector entity placed at this brick's position.
function nearestNamed(name, x, z) {
    let nearest = 0, best = Infinity;
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) !== name) continue;
        // The authored body position, which a deactivated (already used) trigger keeps too.
        const distance = Math.hypot(Number(api.component_get_number(domain, id, "bluelava.physics.body", "x")) - x,
            Number(api.component_get_number(domain, id, "bluelava.physics.body", "z")) - z);
        if (distance < best) {
            best = distance;
            nearest = id;
        }
    }
    return nearest;
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    brick = Number(entity);
    const x = Number(api.component_get_number(domain, brick, transform, "translationX"));
    const z = Number(api.component_get_number(domain, brick, transform, "translationZ"));
    detector = nearestNamed("BrickDetector", x, z);
    sound = entityNamed("Sound-break");
    api.event_on("physics_trigger", event => {
        if (Number(event.phase) !== 0 || exploded) return;
        const a = Number(event.entity_a), b = Number(event.entity_b);
        const other = a === detector ? b : b === detector ? a : 0;
        if (other && api.entity_name(domain, other) === "Player") hit = true;
    });
}

function on_update() {
    if (!hit || exploded) return;
    exploded = true;
    const source = api.audio_source(domain, sound);
    api.audio_stop(source);
    api.audio_set_pitch(source, 0.9 + Math.random() * 0.2);
    api.audio_play(source);
    // particles.restart(): the burst of debris outlives the brick, and its emitter is released once
    // the last piece expires.
    api.scene_particles_restart(domain, brick);
    api.entity_deactivate(domain, detector);
    api.entity_deactivate(domain, brick);
}
