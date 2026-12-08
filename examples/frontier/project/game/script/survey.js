// SPDX-License-Identifier: MIT

const api = bluelava;
const scope = "survey";
const rocks = [[-3,-1],[-3,0],[-3,1],[0,-2],[1,-2],[2,-2],[2,1],[2,2]];
const basin = {
    name: "CINDER BASIN",
    items: [[-3,-2],[-1,2],[3,0]],
    relay: [4,-3],
    film: "content://@cutscene:relay-awake"
};
const north = {
    name: "NORTHERN REACHES",
    items: [[-4,-3],[3,2]],
    relay: [4,-3],
    film: "northern-reaches://@cutscene:northern-relay"
};
let firstTick = true;
let area = 0;
let collected = 0;
let suit = 100;
let reversed = false;
let lastMap = "";
let coldTime = 0;
let tone = 0;
let tryInteract = false;
let turnMap = false;

function number(key, fallback = 0) {
    return api.persistence_has(scope, key) ? api.persistence_get_integer(scope, key) : fallback;
}

function record(key, value) {
    api.persistence_set_integer(scope, key, value);
}

function text(id, value) {
    const ui = api.ui_find_interface("survey");
    const handle = ui ? api.ui_interface_find(ui, id) : 0;
    if (handle) api.ui_set_text(handle, value);
}

function setting(key) {
    return api.settings_get(key).requested;
}

function distance(x, z, point) {
    return Math.hypot(x - point[0], z - point[1]);
}

function draw(map, x, z, storm, complete) {
    const markerX = Math.round(x);
    const markerZ = Math.round(z);
    const visibleRange = storm ? 2 + (setting("ui.reducedMotion") ? 1 : 0) : 12;
    const signature = [area, markerX, markerZ, collected, storm, complete, reversed].join(",");
    if (lastMap !== signature) {
        lastMap = signature;
        for (let row = 0; row < 7; ++row) {
            for (let col = 0; col < 9; ++col) {
                const cx = reversed ? 4 - col : col - 4;
                const cz = reversed ? 3 - row : row - 3;
                let symbol = "·";
                if (markerX === cx && markerZ === cz) symbol = "@";
                else if (distance(cx, cz, [x,z]) > visibleRange) symbol = "░";
                else if (map.relay[0] === cx && map.relay[1] === cz) symbol = complete ? "✓" : "▲";
                else if (rocks.some(p => p[0] === cx && p[1] === cz)) symbol = "■";
                else if (map.items.some((p,i) => p[0] === cx && p[1] === cz && !(collected & (1 << i)))) symbol = "◆";
                text("cell-" + col + "-" + row, symbol);
            }
        }
    }
}

function relocate(domain, player, state, x, z) {
    state[1] = x;
    state[2] = 0.65;
    state[3] = z;
    state[8] = state[9] = state[10] = 0;
    api.physics_restore_body_state(domain, player, state);
}

function on_input(event) {
    if (event.phase !== "pressed") return;
    if (event.action === "interact") tryInteract = true;
    if (event.action === "look") turnMap = true;
}

function on_init() {
    firstTick = true;
    api.event_on("input_action", on_input);
}

function on_update(domain, player, delta) {
    if (api.session_state() !== "active") return;
    if (firstTick) {
        firstTick = false;
        area = number("area");
        collected = number("inventory");
        suit = number("suit", 100);
        tone = api.audio_source(domain, player);
    }
    const state = api.physics_body_state(domain, player);
    const x = state[1], z = state[3];
    api.component_set_number(domain, player, "bluelava.audio.listener", "x", x);
    api.component_set_number(domain, player, "bluelava.audio.listener", "y", state[2]);
    api.component_set_number(domain, player, "bluelava.audio.listener", "z", z);
    const map = area ? north : basin;
    const dt = Number(delta) / 1000000000;
    const enabledWeather = Boolean(api.package_is_active("enhanced-weather"));
    const intensity = enabledWeather ? setting("frontier.grit") * setting("game.weatherIntensity") : 0;
    const storm = intensity > 0 && Math.floor(Number(api.domain_simulation_time(domain)) / 6000000000) % 3 === 1;
    const complete = Boolean(number("complete"));
    const pickup = map.items.findIndex((point, i) => !(collected & (1 << i)) && distance(x,z,point) < .78);
    const atRelay = distance(x,z,map.relay) < .82;
    const itemCount = map.items.filter((_,i) => collected & (1 << i)).length;
    const difficulty = setting("frontier.difficulty");

    if (turnMap) {
        turnMap = false;
        reversed = !reversed;
    }
    let vx = api.input_action_x("move", domain);
    let vz = -api.input_action_y("move", domain);
    if (reversed) { vx = -vx; vz = -vz; }
    if (setting("frontier.invertMap")) vz = -vz;
    const speed = storm ? 1.5 : 2.6;
    api.physics_force(domain, player, (vx * speed - state[8]) * 19, 0, (vz * speed - state[10]) * 19, x,state[2],z);

    coldTime += dt;
    if (coldTime >= 1) {
        coldTime -= 1;
        const shelter = distance(x,z,[0,0]) < 1.4;
        const exposure = (storm ? Math.ceil(intensity) : 0) + (area ? 1 : 0);
        if (shelter || exposure > 0) {
            suit = Math.max(0, Math.min(100, suit + (shelter ? 6 : -(difficulty + 1) * exposure)));
            record("suit", suit);
        }
        if (suit === 0) {
            relocate(domain,player,state,0,0);
            suit = 65;
            record("suit", suit);
            text("field-status", "The suit returned you to the marked shelter.");
        }
    }

    let prompt = "WASD / left stick moves · E / South interacts · Q rotates the map";
    if (pickup !== -1) prompt = "Interact to retrieve this signal cell.";
    else if (atRelay && !complete) prompt = itemCount === map.items.length ? "Interact to power the relay." : "The relay needs every signal cell.";
    else if (atRelay && complete && !area && api.package_is_active("northern-reaches")) prompt = "Interact to enter Northern Reaches.";
    else if (distance(x,z,[0,0]) < 1.4) prompt = "Shelter · suit recharging";
    if (tryInteract) {
        tryInteract = false;
        if (pickup !== -1) {
            collected |= 1 << pickup;
            record("inventory", collected);
            api.audio_play(tone);
            if (setting("frontier.autosave")) record("autosave", 1);
        } else if (atRelay && itemCount === map.items.length && !complete) {
            record("complete", 1);
            api.persistence_set_text(scope, "cinematic", map.film);
            if (setting("frontier.autosave")) record("autosave", 1);
        } else if (atRelay && complete && !area && api.package_is_active("northern-reaches")) {
            area = 1;
            collected = 0;
            record("area", area);
            record("inventory", 0);
            record("complete", 0);
            relocate(domain,player,state,0,0);
        }
    }
    const listener = api.ui_find_interface("survey");
    if (listener) {
        draw(map,x,z,storm,complete);
        text("sector", map.name + "  /  FIELD SURVEY" + (reversed ? "  ↓ S" : "  ↑ N"));
        text("suit", "Suit: " + suit + "%");
        text("inventory", "Signal cells: " + itemCount + " / " + map.items.length);
        text("objective", complete ? "Relay powered. Survey complete." :
            itemCount === map.items.length ? "Return the cells to the relay" : "Recover the lost signal cells");
        text("weather", storm ? "Weather: dust front · visibility limited" : area ? "Weather: freezing" : "Weather: clear");
        text("prompt", prompt);
    }
}
