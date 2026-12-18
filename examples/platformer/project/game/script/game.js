// SPDX-License-Identifier: MIT
// Copyright (c) 2023/2026 Kenney; Blue Lava port (c) 2026 Bryan Patrick Coleman
// Port of scripts/hud.gd together with the Blue Lava main menu, pause menu, options, controls, saves and splash.

const api = bluelava;
const scope = "platformer";
const saveIdentifier = "platformer";
const resolutions = [[1024, 640], [1280, 720], [1280, 800], [1440, 900], [1600, 1000], [1920, 1080]];
const frameRates = [0, 30, 60, 90, 120, 144];
const bindingActions = ["move_forward", "move_back", "move_left", "move_right", "jump", "camera_left",
    "camera_right", "camera_up", "camera_down", "zoom_in", "zoom_out", "pause"];
const pages = ["menu", "options", "controls", "load", "credits"];

let menu = 0;
let splash = 0;
// Only one cutscene runs at a time: the menu backdrop view and the level view take turns.
let backdropView = 0;
let levelView = 0;
let levelGeneration = null;
let state = "";
let page = "menu";
let coins = -1;
let resolutionIndex = -1;
let frameRateIndex = -1;
let capturing = "";
let pauseHeld = false;
let pauseQueued = false;
const actions = [];

function control(id) {
    return api.ui_interface_find(menu, id);
}

function visible(id, value) {
    api.ui_set_visible(control(id), Number(value));
}

function enabled(id, value) {
    api.ui_set_enabled(control(id), Number(value));
}

function notice(message) {
    api.ui_set_text(control("status"), message);
    visible("status", Boolean(message));
}

function savedGame() {
    try {
        const count = Number(api.session_save_count(scope, ""));
        for (let index = 0; index < count; index++) {
            if (api.session_save_at(scope, "", index) === saveIdentifier) return true;
        }
    } catch (error) {
        notice(String(error));
    }
    return false;
}

function showPage(next) {
    page = next;
    for (const name of pages) visible(name + "-page", name === next);
    visible("logo", next === "menu" || next === "options");
    visible("game-title", next === "options" || (next === "menu" && state !== "paused"));
    visible("paused-label", next === "menu" && state === "paused");
    const first = { options: "resolution", controls: "move_forward-key", load: "restore", credits: "credits-back" }[next]
        ?? (state === "paused" ? "resume" : "new-game");
    api.ui_focus(control(first));
}

function updateSession(next) {
    state = next;
    const inMenu = next === "mainMenu";
    const paused = next === "paused";
    visible("panel", inMenu || paused);
    visible("hud", next === "active" || paused);
    if (inMenu) {
        levelGeneration = null;
        if (levelView) {
            api.cutscene_destroy(levelView);
            levelView = 0;
        }
        if (!splash && !backdropView) backdropView = api.cutscene_start("content://@cutscene:menu-view", "menu");
    }
    if (inMenu || paused) {
        for (const id of ["resume", "save-game", "main-menu"]) visible(id, paused);
        visible("credits", inMenu);
        enabled("load-game", savedGame());
        notice("");
        showPage("menu");
    } else {
        api.ui_focus(0);
    }
}

function resetProgress() {
    api.persistence_set_integer(scope, "coins", 0);
    api.persistence_set_text(scope, "falling", "{}");
}

// --- Options ---------------------------------------------------------------

function requested(name) {
    const setting = api.settings_get(name);
    return setting.requested ?? setting.default;
}

function openOptions() {
    const width = Number(requested("window.width"));
    const height = Number(requested("window.height"));
    resolutionIndex = resolutions.findIndex(([w, h]) => w === width && h === height);
    frameRateIndex = frameRates.indexOf(Number(requested("runtime.frameRateLimit")));
    api.ui_dropdown_select(control("resolution"), resolutionIndex + 1);
    api.ui_dropdown_select(control("frame-rate"), frameRateIndex + 1);
    api.ui_set_value(control("fullscreen"), Number(requested("window.fullscreen")));
    api.ui_set_value(control("vsync"), Number(requested("graphics.vsync")));
    const volume = Math.round(100 * Number(requested("audio.masterVolume")));
    api.ui_set_value(control("volume"), volume);
    api.ui_set_text(control("volume-value"), String(volume));
    notice("");
    showPage("options");
}

function applyOptions() {
    const entries = [
        ["window.fullscreen", Boolean(api.ui_value(control("fullscreen")))],
        ["graphics.vsync", Boolean(api.ui_value(control("vsync")))],
        ["audio.masterVolume", api.ui_value(control("volume")) / 100]
    ];
    if (resolutionIndex >= 0) {
        const [width, height] = resolutions[resolutionIndex];
        entries.push(["window.width", width], ["window.height", height]);
    }
    if (frameRateIndex >= 0) entries.push(["runtime.frameRateLimit", frameRates[frameRateIndex]]);
    try {
        for (const [name, value] of entries) {
            if (requested(name) !== value) api.settings_stage(name, value);
        }
        api.settings_apply();
    } catch (error) {
        api.settings_cancel();
        throw error;
    }
    showPage("menu");
    notice("Options applied.");
}

// --- Controls --------------------------------------------------------------

const controlNames = {
    "key.space": "Space", "key.escape": "Escape", "key.left": "Left", "key.right": "Right", "key.up": "Up", "key.down": "Down",
    "key.78": "Num +", "key.74": "Num −", "controller.south": "Pad A", "controller.east": "Pad B",
    "controller.west": "Pad X", "controller.north": "Pad Y", "controller.start": "Start", "controller.back": "Back",
    "controller.left_trigger": "LT", "controller.right_trigger": "RT", "controller.left_shoulder": "LB",
    "controller.right_shoulder": "RB"
};
const axisNames = { "controller.left_x": ["L Right", "L Left"], "controller.left_y": ["L Down", "L Up"],
    "controller.right_x": ["R Right", "R Left"], "controller.right_y": ["R Down", "R Up"] };

function controlName(binding) {
    const name = String(binding.control);
    if (axisNames[name]) return axisNames[name][Number(binding.invert) ? 1 : 0];
    if (controlNames[name]) return controlNames[name];
    const short = name.replace(/^(key|controller|mouse)\./, "");
    return short.length === 1 ? short.toUpperCase() : short.replace(/_/g, " ");
}

function refreshBindings() {
    const bindings = api.input_bindings();
    for (const action of bindingActions) {
        for (const device of ["key", "pad"]) {
            const binding = bindings.find(entry => entry.identifier === action + "-" + device);
            api.ui_set_text(control(action + "-" + device), binding ? controlName(binding) : "—");
        }
    }
}

function beginCapture(identifier) {
    capturing = identifier;
    api.ui_set_text(control(identifier), "Press…");
    api.input_capture_begin(identifier, 5000, 1);
}

function finishCapture() {
    const capture = api.input_capture_state();
    if (capture.state === "capturing") return;
    const identifier = capturing;
    capturing = "";
    refreshBindings();
    api.ui_focus(control(identifier));
    if (capture.state === "timedOut") notice("No input received.");
    else if (capture.state === "captured" && capture.application_status !== "success") notice(capture.application_status);
    else notice("");
}

// --- Menu actions ----------------------------------------------------------

function loadSavedGame() {
    if (backdropView) {
        api.cutscene_destroy(backdropView);
        backdropView = 0;
    }
    try {
        api.session_load_game(scope, saveIdentifier);
    } catch (error) {
        if (api.session_state() === "mainMenu") backdropView = api.cutscene_start("content://@cutscene:menu-view", "menu");
        throw error;
    }
}

function handle(id) {
    if (id.endsWith("-key") || id.endsWith("-pad")) {
        if (!capturing) beginCapture(id);
        return;
    }
    switch (id) {
        case "new-game":
            resetProgress();
            api.session_start_new_game();
            break;
        case "resume": api.session_resume(); break;
        case "save-game":
            api.session_save_game(scope, saveIdentifier, "Starter Kit: 3D Platformer");
            enabled("load-game", true);
            notice("Game saved.");
            break;
        case "load-game":
            api.ui_set_text(control("save-description"), coins >= 0 && state === "paused"
                ? "Return to the saved game? Unsaved progress is lost." : "Continue from the saved game.");
            notice("");
            showPage("load");
            break;
        case "restore": loadSavedGame(); break;
        case "options": openOptions(); break;
        case "apply": applyOptions(); break;
        case "controls":
            refreshBindings();
            notice("");
            showPage("controls");
            break;
        case "restore-controls":
            api.input_restore_defaults();
            refreshBindings();
            break;
        case "credits": showPage("credits"); break;
        case "main-menu": api.session_return_to_menu(0); break;
        case "exit": api.session_exit(0); break;
        case "controls-back":
            notice("");
            showPage("options");
            break;
        case "back":
        case "cancel-load":
        case "credits-back":
            notice("");
            showPage("menu");
            break;
        case "escape":
            if (capturing) break;
            if (state === "active") api.session_pause();
            else if (page === "controls") handle("controls-back");
            else if (page !== "menu") handle("back");
            else if (state === "paused") api.session_resume();
            break;
    }
}

// --- Lifecycle -------------------------------------------------------------

function on_init() {
    menu = api.ui_find_interface("platformer");
    if (api.session_state() !== "active") splash = api.cutscene_start("content://@cutscene:splash", "menu");
    api.event_on("input_action", event => {
        if (Number(event.owner) !== 0 || event.action !== "pause") return;
        if (event.pressed && !event.repeated) pauseQueued = true;
    });
    api.event_on("ui_event", event => {
        if (splash || Number(event.interface) !== Number(menu)) return;
        const id = event.control_id;
        if (event.kind === "activated") actions.push(id);
        if (event.kind === "dropdownSelectionChanged") {
            if (id === "resolution") resolutionIndex = Number(event.item_id) - 1;
            if (id === "frame-rate") frameRateIndex = Number(event.item_id) - 1;
        }
        if (id === "volume" && (event.kind === "sliderPreviewChanged" || event.kind === "sliderValueChanged")) {
            api.ui_set_text(control("volume-value"), String(Math.round(Number(event.value))));
        }
    });
}

function takePause() {
    const down = Number(api.input_action_active("pause")) !== 0;
    const pressed = pauseQueued || (down && !pauseHeld);
    pauseQueued = false;
    pauseHeld = down;
    return pressed;
}

function on_update() {
    if (splash) {
        if (Number(api.cutscene_state(splash)) < 2) {
            takePause();
            return;
        }
        api.cutscene_destroy(splash);
        splash = 0;
        if (api.session_state() === "mainMenu") backdropView = api.cutscene_start("content://@cutscene:menu-view", "menu");
    }
    const next = api.session_state();
    if (next !== state) updateSession(next);
    if (takePause()) actions.push("escape");
    if (capturing) finishCapture();

    if (next === "active" || next === "paused") {
        const generation = api.session_generation();
        if (generation !== levelGeneration) {
            levelGeneration = generation;
            if (backdropView) {
                api.cutscene_destroy(backdropView);
                backdropView = 0;
            }
            if (levelView) api.cutscene_destroy(levelView);
            levelView = api.cutscene_start("content://@cutscene:level-view", "level");
        }
        const count = Number(api.persistence_has(scope, "coins")) ? Number(api.persistence_get_integer(scope, "coins")) : 0;
        if (count !== coins) {
            coins = count;
            api.ui_set_text(control("coins"), String(count));
        }
    }
    for (const id of actions.splice(0)) {
        try {
            handle(id);
        } catch (error) {
            notice(String(error));
        }
    }
    if (api.session_state() === "active") api.ui_focus(0);
}
