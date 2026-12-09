// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of objects/platform_falling.gd: the platform drops once the player lands on it.

const api = bluelava;
const scope = "platformer";
const transform = "bluelava.scene.transform";

let domain = 0;
let platform = 0;
let area = 0;
let sound = 0;
let key = "";
let falling = false;
let fallVelocity = 0;
let scale = 1;
let touched = false;

function entityNamed(name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    throw new Error("The level has no entity named " + name);
}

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

// Fall velocities of the dropping platforms by entity, kept as one game-data entry so that a new game clears them together.
function fallingPlatforms() {
    return Number(api.persistence_has(scope, "falling")) ? JSON.parse(api.persistence_get_text(scope, "falling")) : {};
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    platform = Number(entity);
    key = String(platform);
    const x = Number(api.component_get_number(domain, platform, transform, "translationX"));
    const z = Number(api.component_get_number(domain, platform, transform, "translationZ"));
    area = nearestNamed("FallingPlatformArea", x, z);
    const saved = fallingPlatforms()[key];
    if (saved !== undefined) {
        falling = true;
        fallVelocity = saved;
    }
    scale = Number(api.component_get_number(domain, platform, transform, "scaleX"));
    api.event_on("physics_trigger", event => {
        if (Number(event.phase) !== 0) return;
        const a = Number(event.entity_a), b = Number(event.entity_b);
        const other = a === area ? b : b === area ? a : 0;
        if (other && api.entity_name(domain, other) === "Player") touched = true;
    });
}

function on_update(domainId, entity, deltaNs) {
    const delta = Number(deltaNs) / 1e9;
    if (touched && !falling) {
        if (!sound) sound = entityNamed("Sound-fall");
        const source = api.audio_source(domain, sound);
        api.audio_stop(source);
        api.audio_set_pitch(source, 0.9 + Math.random() * 0.2);
        api.audio_play(source);
        scale = 1.25;
        falling = true;
    }
    touched = false;
    scale += (1 - scale) * delta * 10;
    api.component_set_number(domain, platform, transform, "scaleX", scale);
    api.component_set_number(domain, platform, transform, "scaleZ", scale);
    if (!falling) return;
    fallVelocity += 15 * delta;
    const y = Number(api.component_get_number(domain, platform, transform, "translationY")) - fallVelocity * delta;
    api.component_set_number(domain, platform, transform, "translationY", y);
    const platforms = fallingPlatforms();
    platforms[key] = fallVelocity;
    api.persistence_set_text(scope, "falling", JSON.stringify(platforms));
    if (y < -10) {
        api.entity_deactivate(domain, area);
        api.entity_deactivate(domain, platform);
    }
}
