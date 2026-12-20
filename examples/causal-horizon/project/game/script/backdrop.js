// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman
// Main menu backdrop: rocks circle the Well on fixed orbits while the accretion arcs spin.

const api = bluelava;
const transform = "bluelava.scene.transform";

let domain = 0;
let accretion = 0;
const orbits = [];

function place(id, x, y, angle, scale) {
    api.component_set_number(domain, id, transform, "translationX", x);
    api.component_set_number(domain, id, transform, "translationY", y);
    api.component_set_number(domain, id, transform, "rotationZ", Math.sin(angle / 2));
    api.component_set_number(domain, id, transform, "rotationW", Math.cos(angle / 2));
    if (scale !== undefined) {
        api.component_set_number(domain, id, transform, "scaleX", scale);
        api.component_set_number(domain, id, transform, "scaleY", scale);
    }
}

function on_init(domainId) {
    domain = Number(domainId);
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        const name = api.entity_name(domain, id);
        if (name === "Accretion") accretion = id;
        if (!name.startsWith("Rock-")) continue;
        const index = orbits.length;
        orbits.push({
            id,
            radiusX: 4 + index * 1.05,
            radiusY: 2.6 + index * 0.62,
            phase: index * 2.4,
            speed: 0.9 / Math.pow(1 + index * 0.35, 1.5),
            scale: [1.1, 0.7, 0.4][index % 3],
            spin: (index % 2 ? 1 : -1) * (0.3 + index * 0.05)
        });
    }
}

function on_update() {
    const seconds = Number(api.domain_simulation_time(domain)) / 1e9;
    for (const orbit of orbits) {
        const angle = orbit.phase + seconds * orbit.speed;
        place(orbit.id, orbit.radiusX * Math.cos(angle), orbit.radiusY * Math.sin(angle), seconds * orbit.spin, orbit.scale);
    }
    if (accretion) place(accretion, 0, 0, seconds * 0.7);
}
