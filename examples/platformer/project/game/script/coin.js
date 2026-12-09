// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of objects/coin.gd: the coin spins and bobs, and the player collects it on contact.

const api = bluelava;
const scope = "platformer";
const transform = "bluelava.scene.transform";

let domain = 0;
let coin = 0;
let sound = 0;
let baseY = 0;
let grabbed = false;

function entityNamed(name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    throw new Error("The level has no entity named " + name);
}

function time() {
    return Number(api.domain_simulation_time(domain)) / 1e9;
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    coin = Number(entity);
    sound = entityNamed("Sound-coin");
    baseY = Number(api.component_get_number(domain, coin, transform, "translationY")) - Math.sin(time() * 5) / 5;
    api.event_on("physics_trigger", event => {
        if (Number(event.phase) !== 0 || grabbed) return;
        const a = Number(event.entity_a), b = Number(event.entity_b);
        const other = a === coin ? b : b === coin ? a : 0;
        if (other && api.entity_name(domain, other) === "Player") grabbed = true;
    });
}

function on_update() {
    if (grabbed) {
        const coins = Number(api.persistence_has(scope, "coins")) ? Number(api.persistence_get_integer(scope, "coins")) : 0;
        api.persistence_set_integer(scope, "coins", coins + 1);
        const source = api.audio_source(domain, sound);
        api.audio_stop(source);
        api.audio_set_pitch(source, 0.9 + Math.random() * 0.2);
        api.audio_play(source);
        api.entity_deactivate(domain, coin);
        return;
    }
    const t = time();
    api.component_set_number(domain, coin, transform, "translationY", baseY + Math.sin(t * 5) / 5);
    api.component_set_number(domain, coin, transform, "rotationY", Math.sin(t));
    api.component_set_number(domain, coin, transform, "rotationW", Math.cos(t));
}
