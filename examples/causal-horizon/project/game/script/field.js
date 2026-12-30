// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman
// Causal Horizon's playfield: the ship, its shots and the rocks all fall toward the Well at the center.
// Rocks the Well swallows make it heavier, the pulse shoves nearby rocks away, and quick hits build a multiplier.
// Waves never end: each brings two more rocks, and every fifth wave adds another saucer that fires in random directions.

const api = bluelava;
const transform = "bluelava.scene.transform";
const boardScope = "causal-horizon";
const boardKey = "leaderboard";
const boardSave = "leaderboard";
const boardLimit = 10;
const initialChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
const halfWidth = 16;
const halfHeight = 9;
const rockSizes = [
    { radius: 1.35, score: 20, growth: 0.12 },
    { radius: 0.8, score: 50, growth: 0.07 },
    { radius: 0.45, score: 100, growth: 0.04 }
];
const wellBaseRadius = 0.9;
const wellBaseMass = 36;
const shipGravityFactor = 0.55;
const turnSpeed = 4.6;
const thrustAcceleration = 13;
const shipDrag = 0.35;
const shipMaximumSpeed = 13;
const shipRadius = 0.5;
const shotSpeed = 17;
const shotLifetime = 1.25;
const fireInterval = 0.17;
const pulseRadius = 6.5;
const pulseDuration = 0.35;
const pulseRecharge = 6;
const multiplierWindow = 1.6;
const maximumMultiplier = 5;
const invulnerableTime = 2.5;
const extraLifeEvery = 10000;
// Each rock reserves pool slots for every fragment it can still split into.
const fragmentSlots = [7, 3, 1];
const rockEntryInterval = 0.4;
const wellGrowthWaves = 15;
const saucerRadius = 0.6;
const saucerScore = 500;
const saucerEvery = 5;
const saucerEntryDelay = 3;
const saucerEntryInterval = 4;
const boltSpeed = 7;
const boltLifetime = 2.2;
const boltRadius = 0.15;

let domain = 0;
const ids = {};
let menu = 0;
const shots = [];
const rocks = [];
const sparkEmitters = [];
const saucers = [];
const bolts = [];
let pendingRocks = 0;
let rockEntryTimer = 0;
let pendingSaucers = 0;
let saucerTimer = 0;
let waveDirection = 1;
let sparkNext = 0;
const ship = { x: 0, y: -6, vx: 2.4, vy: 0, angle: -Math.PI / 2, alive: true, visible: true, safeUntil: 0, respawnAt: 0 };
const well = { radius: wellBaseRadius, mass: wellBaseMass, spin: 0 };
const pulse = { active: false, x: 0, y: 0, age: 0, charge: 1 };
let time = 0;
let flameOn = false;
let fireCooldown = 0;
let pulseHeld = false;
let score = 0;
let lives = 3;
let nextLifeAt = extraLifeEvery;
let wave = 0;
let waveDelay = 1;
let multiplier = 1;
let multiplierTimer = 0;
let gameOverAt = 0;
let bannerUntil = 0;
let enteringInitials = false;
let initialsSaved = false;
const initials = [0, 0, 0];
let initialSlot = 0;
let initialLeftHeld = false;
let initialRightHeld = false;
let initialThrustHeld = false;
let initialFireHeld = false;
let initialPulseHeld = false;
const shown = {};
const initialControls = ["initial-0", "initial-1", "initial-2", "initial-save"];
const saveSlot = 3;
let focusedControl = "";
const initialEvents = [];

function indexEntities() {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        ids[api.entity_name(domain, id)] = id;
    }
}

function entity(name) {
    if (!ids[name]) throw new Error("The field has no entity named " + name);
    return ids[name];
}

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

function setActive(item, active) {
    if (item.shown === active) return;
    item.shown = active;
    if (active) api.entity_activate(domain, item.id);
    else api.entity_deactivate(domain, item.id);
}

function play(name, pitchSpread) {
    const source = api.audio_source(domain, entity("Sound-" + name));
    api.audio_stop(source);
    api.audio_set_pitch(source, 1 + (Math.random() * 2 - 1) * (pitchSpread ?? 0.08));
    api.audio_play(source);
}

function text(id, value) {
    if (shown[id] === value) return;
    shown[id] = value;
    api.ui_set_text(api.ui_interface_find(menu, id), value);
}

function visible(id, value) {
    if (shown["visible:" + id] === value) return;
    shown["visible:" + id] = value;
    api.ui_set_visible(api.ui_interface_find(menu, id), Number(value));
}

function banner(title, detail, seconds) {
    text("banner", title);
    text("banner-detail", detail);
    visible("banner", true);
    visible("banner-detail", Boolean(detail));
    bannerUntil = seconds === Infinity ? Infinity : time + seconds;
}

function wrap(body, margin) {
    const width = halfWidth + margin;
    const height = halfHeight + margin;
    if (body.x > width) body.x -= 2 * width;
    else if (body.x < -width) body.x += 2 * width;
    if (body.y > height) body.y -= 2 * height;
    else if (body.y < -height) body.y += 2 * height;
}

// The Well pulls with an inverse-square force, softened near the core so nothing is flung to infinity.
function fall(body, factor, delta) {
    const distanceSquared = Math.max(body.x * body.x + body.y * body.y, 2.25);
    const distance = Math.sqrt(distanceSquared);
    const pull = well.mass * factor / distanceSquared;
    body.vx -= body.x / distance * pull * delta;
    body.vy -= body.y / distance * pull * delta;
}

function burst(x, y, count) {
    const emitter = sparkEmitters[sparkNext];
    sparkNext = (sparkNext + 1) % sparkEmitters.length;
    place(emitter.id, x, y, 0);
    // The emitter moves when the scene next syncs, so its burst waits one update.
    emitter.pending = count;
}

function emitPendingSparks() {
    for (const emitter of sparkEmitters) {
        if (emitter.pending && !emitter.moved) {
            emitter.moved = true;
            continue;
        }
        if (emitter.pending) {
            api.scene_particles_emit(domain, emitter.id, emitter.pending);
            emitter.pending = 0;
            emitter.moved = false;
        }
    }
}

// --- Rocks -------------------------------------------------------------------

function spawnRock(size, x, y, vx, vy) {
    const rock = rocks.find(candidate => !candidate.live);
    if (!rock) return;
    Object.assign(rock, { live: true, size, x, y, vx, vy, angle: Math.random() * Math.PI * 2, spin: (Math.random() * 2 - 1) * 1.6 });
    place(rock.id, x, y, rock.angle, rockSizes[size].radius);
    setActive(rock, true);
}

function removeRock(rock) {
    rock.live = false;
    setActive(rock, false);
}

function roomForLargeRock() {
    const reserved = rocks.reduce((total, rock) => total + (rock.live ? fragmentSlots[rock.size] : 0), 0);
    return reserved + fragmentSlots[0] <= rocks.length;
}

function enterRock() {
    let angle = Math.random() * Math.PI * 2;
    let x = 13 * Math.cos(angle);
    let y = 7.6 * Math.sin(angle);
    if (Math.hypot(x - ship.x, y - ship.y) < 5) {
        x = -x;
        y = -y;
    }
    const distance = Math.hypot(x, y);
    const speed = Math.sqrt(well.mass / distance) * (0.75 + Math.random() * 0.3);
    spawnRock(0, x, y, -y / distance * speed * waveDirection, x / distance * speed * waveDirection);
    pendingRocks--;
}

function startWave() {
    wave++;
    well.radius = wellBaseRadius;
    well.mass = wellBaseMass + Math.min(wave, wellGrowthWaves) * 2;
    waveDirection = wave % 2 ? 1 : -1;
    pendingRocks = 1 + 2 * wave;
    while (pendingRocks > 0 && roomForLargeRock()) enterRock();
    rockEntryTimer = rockEntryInterval;
    pendingSaucers = Math.floor(wave / saucerEvery);
    saucerTimer = saucerEntryDelay;
    const detail = wave === 1 ? "Shoot the rocks before the Well eats them." :
        pendingSaucers ? (pendingSaucers === 1 ? "A saucer is coming." : pendingSaucers + " saucers are coming.") : "";
    banner("Wave " + wave, detail, 2);
}

function waveCleared() {
    return pendingRocks === 0 && pendingSaucers === 0 && rocks.every(rock => !rock.live) && saucers.every(saucer => !saucer.live);
}

// --- Saucers -----------------------------------------------------------------

function enterSaucer() {
    const saucer = saucers.find(candidate => !candidate.live);
    if (!saucer) return;
    const side = Math.random() < 0.5 ? -1 : 1;
    const y = (3 + Math.random() * 4) * (Math.random() < 0.5 ? -1 : 1);
    Object.assign(saucer, { live: true, x: -side * (halfWidth + saucerRadius), y, vx: side * (2.5 + Math.random()),
        vy: (Math.random() * 2 - 1) * 1.5, turnTimer: 1.5 + Math.random(), fireTimer: 1 + Math.random() * 0.6 });
    place(saucer.id, saucer.x, saucer.y, 0);
    setActive(saucer, true);
    pendingSaucers--;
}

function fireBolt(saucer) {
    const bolt = bolts.find(candidate => !candidate.live);
    if (!bolt) return;
    const angle = Math.random() * Math.PI * 2;
    Object.assign(bolt, { live: true, age: 0, x: saucer.x, y: saucer.y, vx: Math.cos(angle) * boltSpeed, vy: Math.sin(angle) * boltSpeed });
    place(bolt.id, bolt.x, bolt.y, 0);
    setActive(bolt, true);
    play("zap", 0.15);
}

function downSaucer(saucer) {
    addScore(saucerScore * multiplier);
    multiplier = Math.min(maximumMultiplier, multiplier + 1);
    multiplierTimer = multiplierWindow;
    burst(saucer.x, saucer.y, 36);
    play("saucer-down", 0.08);
    saucer.live = false;
    setActive(saucer, false);
}

function flySaucers(delta) {
    for (const saucer of saucers) {
        if (!saucer.live) continue;
        saucer.turnTimer -= delta;
        if (saucer.turnTimer <= 0) {
            saucer.vy = (Math.random() * 2 - 1) * 2;
            saucer.turnTimer = 1.5 + Math.random();
        }
        // Saucers have engines: they steer clear of the Well instead of falling in.
        const distance = Math.hypot(saucer.x, saucer.y);
        if (distance < well.radius + 3.5 && distance > 0.001) {
            saucer.x += saucer.x / distance * 3 * delta;
            saucer.y += saucer.y / distance * 3 * delta;
        }
        saucer.x += saucer.vx * delta;
        saucer.y += saucer.vy * delta;
        wrap(saucer, saucerRadius);
        saucer.fireTimer -= delta;
        if (saucer.fireTimer <= 0) {
            fireBolt(saucer);
            saucer.fireTimer = 0.9 + Math.random() * 0.7;
        }
        for (const shot of shots) {
            if (shot.live && Math.hypot(shot.x - saucer.x, shot.y - saucer.y) < saucerRadius + 0.1) {
                shot.live = false;
                setActive(shot, false);
                downSaucer(saucer);
                break;
            }
        }
        if (saucer.live && ship.alive && time >= ship.safeUntil &&
            Math.hypot(ship.x - saucer.x, ship.y - saucer.y) < saucerRadius + shipRadius) {
            loseShip();
        }
    }
    for (const bolt of bolts) {
        if (!bolt.live) continue;
        bolt.age += delta;
        fall(bolt, 1, delta);
        bolt.x += bolt.vx * delta;
        bolt.y += bolt.vy * delta;
        wrap(bolt, boltRadius);
        if (bolt.age > boltLifetime || Math.hypot(bolt.x, bolt.y) < well.radius) {
            bolt.live = false;
            setActive(bolt, false);
        } else if (ship.alive && time >= ship.safeUntil && Math.hypot(ship.x - bolt.x, ship.y - bolt.y) < boltRadius + shipRadius) {
            bolt.live = false;
            setActive(bolt, false);
            loseShip();
        }
    }
}

function shatter(rock, shot) {
    const value = rockSizes[rock.size].score * multiplier;
    addScore(value);
    multiplier = Math.min(maximumMultiplier, multiplier + 1);
    multiplierTimer = multiplierWindow;
    burst(rock.x, rock.y, 10 + (2 - rock.size) * 8);
    play("shatter", 0.12);
    if (rock.size < 2) {
        const speed = Math.hypot(shot.vx, shot.vy) || 1;
        const sideX = -shot.vy / speed;
        const sideY = shot.vx / speed;
        for (const side of [-1, 1]) {
            const kick = 1.6 + Math.random() * 1.2;
            spawnRock(rock.size + 1, rock.x + sideX * side * 0.3, rock.y + sideY * side * 0.3,
                rock.vx + sideX * side * kick, rock.vy + sideY * side * kick);
        }
    }
    removeRock(rock);
}

function swallow(rock) {
    well.radius += rockSizes[rock.size].growth;
    well.mass += 6 - rock.size * 2;
    burst(rock.x, rock.y, 6);
    play("swallow", 0.15);
    removeRock(rock);
}

// --- Ship --------------------------------------------------------------------

function addScore(value) {
    score += value;
    while (score >= nextLifeAt) {
        lives++;
        nextLifeAt += extraLifeEvery;
        banner("Extra ship", "", 1.5);
    }
}

function actionValue(action) {
    return Math.min(1, Math.max(0, Number(api.input_action_value(action))));
}

function held(action) {
    return Number(api.input_action_active(action)) !== 0;
}

function loseShip() {
    ship.alive = false;
    lives--;
    multiplier = 1;
    multiplierTimer = 0;
    burst(ship.x, ship.y, 40);
    play("ship-lost", 0.05);
    api.entity_deactivate(domain, entity("Ship"));
    ship.visible = false;
    if (flameOn) {
        api.entity_deactivate(domain, entity("Flame"));
        flameOn = false;
    }
    if (lives <= 0) {
        gameOverAt = time + 2;
        banner("The Horizon wins", "Final score " + score.toLocaleString("en-US"), Infinity);
    } else {
        ship.respawnAt = time + 1.5;
    }
}

function respawnClear() {
    return rocks.every(rock => !rock.live || Math.hypot(rock.x, rock.y + 6) > rockSizes[rock.size].radius + 3) &&
        saucers.every(saucer => !saucer.live || Math.hypot(saucer.x, saucer.y + 6) > 4);
}

function respawn() {
    Object.assign(ship, { x: 0, y: -6, vx: Math.sqrt(well.mass * shipGravityFactor / 6), vy: 0, angle: -Math.PI / 2, alive: true, safeUntil: time + invulnerableTime });
}

function steer(delta) {
    const turn = actionValue("turn_left") - actionValue("turn_right");
    ship.angle += turn * turnSpeed * delta;
    const thrust = actionValue("thrust");
    const forwardX = -Math.sin(ship.angle);
    const forwardY = Math.cos(ship.angle);
    ship.vx += forwardX * thrust * thrustAcceleration * delta;
    ship.vy += forwardY * thrust * thrustAcceleration * delta;
    fall(ship, shipGravityFactor, delta);
    const drag = Math.max(0, 1 - shipDrag * delta);
    ship.vx *= drag;
    ship.vy *= drag;
    const speed = Math.hypot(ship.vx, ship.vy);
    if (speed > shipMaximumSpeed) {
        ship.vx *= shipMaximumSpeed / speed;
        ship.vy *= shipMaximumSpeed / speed;
    }
    ship.x += ship.vx * delta;
    ship.y += ship.vy * delta;
    wrap(ship, 0.5);

    const flame = thrust > 0.05;
    if (flame !== flameOn) {
        flameOn = flame;
        if (flame) api.entity_activate(domain, entity("Flame"));
        else api.entity_deactivate(domain, entity("Flame"));
    }

    fireCooldown -= delta;
    if (held("fire") && fireCooldown <= 0) {
        const shot = shots.find(candidate => !candidate.live);
        if (shot) {
            Object.assign(shot, { live: true, age: 0, x: ship.x + forwardX * 0.85, y: ship.y + forwardY * 0.85,
                vx: ship.vx + forwardX * shotSpeed, vy: ship.vy + forwardY * shotSpeed });
            place(shot.id, shot.x, shot.y, 0);
            setActive(shot, true);
            play("shot", 0.1);
            fireCooldown = fireInterval;
        }
    }

    const pulsePressed = held("pulse");
    if (pulsePressed && !pulseHeld && pulse.charge >= 1) startPulse();
    pulseHeld = pulsePressed;
}

function currentInitials() {
    return initialChars[initials[0]] + initialChars[initials[1]] + initialChars[initials[2]];
}

function showInitials() {
    for (let index = 0; index < 3; index++) {
        const mark = index === initialSlot ? "[" + initialChars[initials[index]] + "]" : " " + initialChars[initials[index]] + " ";
        text("initial-" + index, mark);
    }
}

function beginInitials() {
    enteringInitials = true;
    initialsSaved = false;
    initials[0] = 0;
    initials[1] = 0;
    initials[2] = 0;
    initialSlot = 0;
    initialEvents.length = 0;
    initialLeftHeld = held("turn_left");
    initialRightHeld = held("turn_right");
    initialThrustHeld = held("thrust");
    initialFireHeld = held("fire");
    initialPulseHeld = held("pulse");
    visible("banner", false);
    visible("banner-detail", false);
    bannerUntil = 0;
    visible("initials", true);
    text("initials-help", "A D change letter · W previous · Space next · Shift save");
    showInitials();
}

function restoreLeaderboard() {
    try {
        api.persistence_restore(boardScope, boardSave);
    } catch (error) {
        // The first finished game has no saved leaderboard yet.
    }
}

function readLeaderboard() {
    if (!Number(api.persistence_has(boardScope, boardKey))) return [];
    try {
        const parsed = JSON.parse(String(api.persistence_get_text(boardScope, boardKey)));
        if (!Array.isArray(parsed)) return [];
        return parsed.filter(entry => entry && typeof entry.initials === "string" && Number.isFinite(Number(entry.score)));
    } catch (error) {
        return [];
    }
}

function saveLeaderboard() {
    restoreLeaderboard();
    const entries = readLeaderboard();
    entries.push({ initials: currentInitials(), score });
    entries.sort((left, right) => Number(right.score) - Number(left.score));
    api.persistence_set_text(boardScope, boardKey, JSON.stringify(entries.slice(0, boardLimit)));
    api.persistence_save(boardScope, boardSave, "save");
}

function finishInitials() {
    if (initialsSaved) return;
    initialsSaved = true;
    try {
        saveLeaderboard();
    } catch (error) {
        initialsSaved = false;
        text("initials-help", "Could not save the score. Press Shift to try again.");
        return;
    }
    visible("initials", false);
    api.session_return_to_menu(0);
}

function cycleInitial(delta) {
    if (initialSlot === saveSlot) return;
    initials[initialSlot] = (initials[initialSlot] + delta + initialChars.length) % initialChars.length;
    showInitials();
}

function moveInitialSlot(delta) {
    initialSlot = Math.max(0, Math.min(saveSlot, initialSlot + delta));
    showInitials();
}

function confirmInitial() {
    if (initialSlot < 2) moveInitialSlot(1);
    else finishInitials();
}

function updateInitials() {
    if (!enteringInitials || initialsSaved) return;
    const left = held("turn_left");
    const right = held("turn_right");
    const thrust = held("thrust");
    const fire = held("fire");
    const pulse = held("pulse");
    if (left && !initialLeftHeld) cycleInitial(-1);
    if (right && !initialRightHeld) cycleInitial(1);
    if (thrust && !initialThrustHeld) moveInitialSlot(-1);
    if (fire && !initialFireHeld) confirmInitial();
    if (pulse && !initialPulseHeld) finishInitials();
    initialLeftHeld = left;
    initialRightHeld = right;
    initialThrustHeld = thrust;
    initialFireHeld = fire;
    initialPulseHeld = pulse;
    for (const event of initialEvents.splice(0)) {
        initialSlot = event.slot;
        if (!event.activated) continue;
        // A click changes the letter. The keyboard and controller change it with the turn actions.
        if (event.clicked && event.slot < saveSlot) cycleInitial(1);
        else confirmInitial();
        if (initialsSaved) return;
    }
    // The selected button keeps the keyboard focus, also after the pause menu closes.
    const selected = initialControls[initialSlot];
    if (focusedControl !== selected && api.session_state() === "active") {
        try {
            api.ui_focus(api.ui_interface_find(menu, selected));
        } catch (error) {
            // game.js shows the screen again just after the pause menu closes.
        }
    }
}

function startPulse() {
    Object.assign(pulse, { active: true, x: ship.x, y: ship.y, age: 0, charge: 0 });
    place(entity("Pulse"), ship.x, ship.y, 0, 0.1);
    api.entity_activate(domain, entity("Pulse"));
    play("pulse", 0.03);
    for (const rock of rocks) {
        if (!rock.live) continue;
        const dx = rock.x - ship.x;
        const dy = rock.y - ship.y;
        const distance = Math.hypot(dx, dy);
        if (distance > pulseRadius + rockSizes[rock.size].radius || distance < 0.001) continue;
        const shove = 3 + 8 * (1 - Math.min(1, distance / pulseRadius));
        rock.vx += dx / distance * shove;
        rock.vy += dy / distance * shove;
    }
}

// --- Update ------------------------------------------------------------------

function on_init(domainId) {
    domain = Number(domainId);
    indexEntities();
    menu = api.ui_find_interface("causal-horizon");
    for (let index = 0; ids["Shot-" + index]; index++) shots.push({ id: ids["Shot-" + index], live: false, shown: false });
    for (let index = 0; ids["Rock-" + index]; index++) rocks.push({ id: ids["Rock-" + index], live: false, shown: false });
    for (let index = 0; ids["Saucer-" + index]; index++) saucers.push({ id: ids["Saucer-" + index], live: false, shown: false });
    for (let index = 0; ids["Bolt-" + index]; index++) bolts.push({ id: ids["Bolt-" + index], live: false, shown: false });
    for (let index = 0; ids["Sparks-" + index]; index++) sparkEmitters.push({ id: ids["Sparks-" + index], pending: 0, moved: false });
    ship.vx = Math.sqrt(well.mass * shipGravityFactor / 6);
    ship.safeUntil = invulnerableTime;
    visible("initials", false);
    api.event_on("ui_event", event => {
        if (Number(event.interface) !== Number(menu)) return;
        // This domain gets no events while paused. After resuming, only the pause menu's lost focus arrives,
        // so any lost focus clears the control.
        if (event.kind === "focusLost") focusedControl = "";
        if (event.kind === "focusGained") focusedControl = event.control_id;
        const slot = initialControls.indexOf(event.control_id);
        if (slot < 0) return;
        if (!enteringInitials || api.session_state() !== "active") return;
        if (event.kind === "focusGained") initialEvents.push({ slot, activated: false });
        if (event.kind === "activated") {
            const clicked = event.source === "pointer" || event.source === "touch";
            initialEvents.push({ slot, activated: true, clicked });
        }
    });
}

function on_update(domainId, entityId, deltaNs) {
    const delta = Math.min(Number(deltaNs) / 1e9, 0.05);
    time += delta;
    emitPendingSparks();

    if (gameOverAt && time >= gameOverAt) {
        gameOverAt = 0;
        beginInitials();
    }
    if (enteringInitials) {
        updateInitials();
        // Saving returns to the menu and drops this domain, so stop before present().
        if (initialsSaved) return;
    } else if (ship.alive) steer(delta);
    else if (lives > 0 && time >= ship.respawnAt && respawnClear()) respawn();

    for (const shot of shots) {
        if (!shot.live) continue;
        shot.age += delta;
        fall(shot, 1, delta);
        shot.x += shot.vx * delta;
        shot.y += shot.vy * delta;
        wrap(shot, 0.2);
        if (shot.age > shotLifetime || Math.hypot(shot.x, shot.y) < well.radius) {
            shot.live = false;
            setActive(shot, false);
        }
    }

    for (const rock of rocks) {
        if (!rock.live) continue;
        fall(rock, 1, delta);
        rock.x += rock.vx * delta;
        rock.y += rock.vy * delta;
        rock.angle += rock.spin * delta;
        wrap(rock, rockSizes[rock.size].radius);
        const radius = rockSizes[rock.size].radius;
        if (Math.hypot(rock.x, rock.y) < well.radius + radius * 0.35) {
            swallow(rock);
            continue;
        }
        for (const shot of shots) {
            if (shot.live && Math.hypot(shot.x - rock.x, shot.y - rock.y) < radius + 0.1) {
                shot.live = false;
                setActive(shot, false);
                shatter(rock, shot);
                break;
            }
        }
        if (rock.live && ship.alive && time >= ship.safeUntil &&
            Math.hypot(ship.x - rock.x, ship.y - rock.y) < radius * 0.85 + shipRadius) {
            loseShip();
        }
    }
    if (ship.alive && Math.hypot(ship.x, ship.y) < well.radius + 0.15) loseShip();

    if (pulse.active) {
        pulse.age += delta;
        if (pulse.age >= pulseDuration) {
            pulse.active = false;
            api.entity_deactivate(domain, entity("Pulse"));
        } else {
            place(entity("Pulse"), pulse.x, pulse.y, 0, pulseRadius * pulse.age / pulseDuration);
        }
    }
    pulse.charge = Math.min(1, pulse.charge + delta / pulseRecharge);
    if (multiplierTimer > 0) {
        multiplierTimer -= delta;
        if (multiplierTimer <= 0) multiplier = 1;
    }

    flySaucers(delta);
    if (wave > 0 && pendingRocks > 0) {
        rockEntryTimer -= delta;
        if (rockEntryTimer <= 0 && roomForLargeRock()) {
            enterRock();
            rockEntryTimer = rockEntryInterval;
        }
    }
    if (wave > 0 && pendingSaucers > 0) {
        saucerTimer -= delta;
        if (saucerTimer <= 0 && saucers.some(saucer => !saucer.live)) {
            enterSaucer();
            saucerTimer = saucerEntryInterval;
        }
    }

    if (!enteringInitials && lives > 0 && waveCleared()) {
        waveDelay -= delta;
        if (waveDelay <= 0) {
            startWave();
            waveDelay = 2;
        }
    }

    present(delta);
}

function present(delta) {
    if (ship.alive) {
        const blinking = time < ship.safeUntil && Math.floor(time * 8) % 2 === 1;
        if (blinking === ship.visible) {
            ship.visible = !blinking;
            if (ship.visible) api.entity_activate(domain, entity("Ship"));
            else api.entity_deactivate(domain, entity("Ship"));
        }
        place(entity("Ship"), ship.x, ship.y, ship.angle);
        if (flameOn) place(entity("Flame"), ship.x, ship.y, ship.angle, 0.85 + Math.random() * 0.3);
    }
    for (const shot of shots) if (shot.live) place(shot.id, shot.x, shot.y, 0);
    for (const rock of rocks) if (rock.live) place(rock.id, rock.x, rock.y, rock.angle);
    for (const saucer of saucers) if (saucer.live) place(saucer.id, saucer.x, saucer.y, 0.12 * Math.sin(time * 3 + saucer.id));
    for (const bolt of bolts) if (bolt.live) place(bolt.id, bolt.x, bolt.y, 0);
    const throb = 1 + 0.03 * Math.sin(time * 5);
    well.spin += 0.6 * (1 + (well.radius - wellBaseRadius)) * delta;
    place(entity("Well"), 0, 0, 0, well.radius * throb);
    place(entity("Accretion"), 0, 0, well.spin, well.radius);

    text("score", score.toLocaleString("en-US"));
    text("lives", "Ships " + Math.max(0, lives));
    text("wave", "Wave " + Math.max(1, wave));
    text("multiplier", multiplier > 1 ? "×" + multiplier : "");
    text("pulse", pulse.charge >= 1 ? "Pulse ready" : "Pulse " + Math.floor(pulse.charge * 100) + "%");
    if (time >= bannerUntil) {
        visible("banner", false);
        visible("banner-detail", false);
    }
    if (enteringInitials) showInitials();
}
