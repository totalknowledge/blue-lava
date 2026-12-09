// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of objects/cloud.gd: each cloud drifts up and down at its own random rate.

const api = bluelava;
const transform = "bluelava.scene.transform";

let domain = 0;
let cloud = 0;
let baseY = 0;
const randomVelocity = 0.1 + Math.random() * 1.9;
const randomTime = 0.1 + Math.random() * 1.9;

function offset() {
    const t = Number(api.domain_simulation_time(domain)) / 1e9;
    return Math.sin(t * randomTime) * randomVelocity / randomTime;
}

function on_init(domainId, entity) {
    domain = Number(domainId);
    cloud = Number(entity);
    baseY = Number(api.component_get_number(domain, cloud, transform, "translationY")) - offset();
}

function on_update() {
    api.component_set_number(domain, cloud, transform, "translationY", baseY + offset());
}
