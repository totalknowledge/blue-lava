// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

const api = bluelava;
const saveScope = "chess";
const difficultySetting = "chess.aiDifficulty";
const resolutions = [[1024,640], [1280,720], [1280,800], [1440,900], [1600,1000], [1920,1080]];
const frameRates = [0, 30, 60, 90, 120, 144];
const menuButtons = {
    menu: ["new-game", "resume", "save-game", "load-game", "options", "exit-game"],
    options: ["game-tab", "display-tab", "difficulty", "resolution", "frame-rate",
        "fullscreen", "vsync", "volume", "apply", "back"],
    load: ["save-list", "restore", "cancel-load"]
};
let menu = 0;
let state = "";
let page = "menu";
let splash = 0;
let savedBoard = "";
let savedGames = [];
let resolutionIndex = -1;
let frameRateIndex = -1;
let difficultyDepth = 2;
let escapeHeld = false;
const actions = [];
const keyPresses = [];
let focusedControl = "";
const shownControls = {};
const enabledControls = {};

function control(id) {
    return api.ui_interface_find(menu, id);
}

function visible(id, value) {
    shownControls[id] = Boolean(value);
    api.ui_set_visible(control(id), Number(value));
}

function enabled(id, value) {
    enabledControls[id] = Boolean(value);
    api.ui_set_enabled(control(id), Number(value));
}

function focus(id) {
    focusedControl = id;
    api.ui_focus(control(id));
}

function selectable(id) {
    return shownControls[id] !== false && shownControls[id + "-slot"] !== false &&
        enabledControls[id] !== false;
}

const dropdowns = ["difficulty", "resolution", "frame-rate"];

// An open dropdown list takes the arrow keys for its own items and blocks focus outside it.
function dropdownOpen() {
    return page === "options" && dropdowns.some(id => Number(api.ui_dropdown_is_open(control(id))) !== 0);
}

// Up and Down already move between focused buttons. When nothing has the focus, start at an end of the menu.
function moveFocus(step) {
    if (focusedControl || dropdownOpen()) return;
    const order = (menuButtons[page] || []).filter(selectable);
    if (order.length !== 0) focus(order[step > 0 ? 0 : order.length - 1]);
}

function notice(message) {
    api.ui_set_text(control("status"), message);
    visible("status", Boolean(message));
}

function refreshSaves() {
    savedBoard = "";
    savedGames = [];
    let storageAvailable = false;
    try {
        const count = Number(api.session_save_count(saveScope, ""));
        storageAvailable = true;
        for (let index = 0; index < count; index++) savedGames.push(api.session_save_at(saveScope, "", index));
        if (savedGames.length > 0) savedBoard = savedGames[0];
    } catch (error) {
        if (!String(error).includes("Storage destination 'saves' is not registered")) {
            notice(String(error));
        }
    }
    enabled("save-game", state === "paused" && storageAvailable);
    enabled("load-game", savedGames.length > 0);
    if (page === "load") showSavedGames();
}

function showSavedGames() {
    api.ui_dropdown_set_items(control("save-list"), savedGames.map((name, index) => ({
        id: index + 1,
        label: name
    })));
    if (savedGames.length > 0) api.ui_dropdown_select(control("save-list"), 1);
}

function defaultSaveName() {
    const now = new Date();
    const month = String(now.getMonth() + 1).padStart(2, "0");
    const day = String(now.getDate()).padStart(2, "0");
    let name = now.getFullYear() + "-" + month + "-" + day;
    if (savedGames.includes(name)) {
        const hours = String(now.getHours()).padStart(2, "0");
        const minutes = String(now.getMinutes()).padStart(2, "0");
        name += "-" + hours + minutes;
    }
    return name;
}

function saveIdentifier(name) {
    return name.trim().replace(/\s+/g, "-");
}

function openSaveDialog() {
    refreshSaves();
    api.ui_set_text(control("save-name"), defaultSaveName());
    api.ui_modal_open(control("save-dialog"));
    focus("save-name");
}

function confirmSave() {
    const name = String(api.ui_text(control("save-name"))).trim();
    const identifier = saveIdentifier(name);
    if (!identifier || identifier.includes("\t")) {
        notice("Enter a name for this game.");
        return;
    }
    api.session_save_game(saveScope, identifier, name);
    api.ui_modal_close(control("save-dialog"));
    refreshSaves();
    notice(name + " saved.");
}

function showPage(next) {
    page = next;
    const options = next === "options";
    const paused = state === "paused" && !options;
    visible("panel-art", !options && !paused);
    visible("pause-art", paused);
    visible("options-art", options);
    visible("wordmark", !options);
    visible("paused-label", paused);
    visible("pause-spacing", paused);
    for (const name of ["menu", "options", "load"]) {
        visible(name + "-page", name === next);
    }
    const firstControl = options ? "game-tab"
        : next === "load" ? "save-list"
        : state === "paused" ? "resume" : "new-game";
    focus(firstControl);
}

function updateSession(next) {
    state = next;
    const inMenu = next === "mainMenu";
    const paused = next === "paused";

    if (!inMenu && !paused) {
        api.ui_focus(0);
    }
    api.ui_interface_set_visible(menu, Number(inMenu || paused));
    if (inMenu || paused) {
        visible("backdrop", inMenu);
        visible("resume-slot", paused);
        notice("");
        refreshSaves();
        showPage("menu");
    }
}

function requested(name) {
    const setting = api.settings_get(name);
    return setting.requested ?? setting.default;
}

function showOptionsTab(gameOptions) {
    api.ui_set_selected(control("game-tab"), Number(gameOptions));
    api.ui_set_selected(control("display-tab"), Number(!gameOptions));
    visible("gameplay-options", gameOptions);
    visible("display-options", !gameOptions);
    visible("difficulty", gameOptions);
    for (const id of ["resolution", "frame-rate", "fullscreen", "vsync", "volume"]) {
        visible(id, !gameOptions);
    }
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
    api.ui_set_value(control("volume"), Math.round(100 * Number(requested("audio.masterVolume"))));
    difficultyDepth = Number(requested(difficultySetting));
    api.ui_dropdown_select(control("difficulty"), difficultyDepth);
    showOptionsTab(true);
    notice("");
    showPage("options");
}

function applyOptions() {
    const entries = [
        ["window.fullscreen", Boolean(api.ui_value(control("fullscreen")))],
        ["graphics.vsync", Boolean(api.ui_value(control("vsync")))],
        ["audio.masterVolume", api.ui_value(control("volume")) / 100],
        [difficultySetting, difficultyDepth]
    ];
    if (resolutionIndex >= 0) {
        const [width, height] = resolutions[resolutionIndex];
        entries.push(["window.width", width], ["window.height", height]);
    }
    if (frameRateIndex >= 0) {
        entries.push(["runtime.frameRateLimit", frameRates[frameRateIndex]]);
    }
    try {
        for (const [name, value] of entries) {
            if (requested(name) !== value) {
                api.settings_stage(name, value);
            }
        }
        api.settings_apply();
    } catch (error) {
        api.settings_cancel();
        throw error;
    }
    showPage("menu");
    notice("Preferences applied.");
}

function handle(id) {
    switch (id) {
        case "new-game":
            api.session_start_new_game();
            break;
        case "resume":
            if (state === "paused" && page === "menu") api.session_resume();
            break;
        case "save-game":
            if (state === "paused") openSaveDialog();
            break;
        case "save-confirm":
            confirmSave();
            break;
        case "load-game":
            if (savedGames.length > 0) {
                notice("");
                showPage("load");
                showSavedGames();
            }
            break;
        case "restore":
            if (savedBoard) {
                api.session_load_game(saveScope, savedBoard);
            }
            break;
        case "options": openOptions(); break;
        case "game-tab": showOptionsTab(true); break;
        case "display-tab": showOptionsTab(false); break;
        case "exit-game": api.session_exit(0); break;
        case "apply": applyOptions(); break;
        case "back":
        case "cancel-load":
            notice("");
            showPage("menu");
            break;
        case "escape":
            if (state === "active") api.session_pause();
            else if (page !== "menu") handle("back");
            else if (state === "paused") api.session_resume();
            break;
    }
}

function on_init() {
    const aiBytes = new Uint8Array(api.resource_bytes("game://@script:ai.js"));
    const aiSource = decodeURIComponent(aiBytes.reduce((encoded, byte) =>
        encoded + "%" + byte.toString(16).padStart(2, "0"), ""));
    const difficulties = Function('"use strict";\n' + aiSource + '\nreturn difficulties;')();
    menu = api.ui_find_interface("chess-menu");
    // Playing only the status screen from Designer leaves the menu out.
    if (!Number(menu)) return;
    api.ui_dropdown_set_items(control("difficulty"), difficulties.map(difficulty => ({
        id: difficulty.depth,
        label: difficulty.name + " · Estimated Elo " + difficulty.elo
    })));
    splash = api.cutscene_start("content://@cutscene:startup", "menu");
    api.event_on("input_action", event => {
        if (Number(event.owner) !== 0) return;
        if (event.action === "pause-menu") {
            if (event.released || event.cancelled) escapeHeld = false;
            if (event.pressed && !event.repeated && !escapeHeld) {
                escapeHeld = true;
                if (!splash) keyPresses.push("escape");
            }
        }
        if ((event.action === "menu-up" || event.action === "menu-down") && event.pressed && !event.repeated) {
            keyPresses.push(event.action);
        }
    });
    api.event_on("ui_event", event => {
        if (splash || (state !== "mainMenu" && state !== "paused") ||
            Number(event.interface) !== Number(menu)) return;
        const id = event.control_id;
        if (event.kind === "activated") actions.push(id);
        if (event.kind === "modalResult" && id === "save-dialog" && Number(event.action_id) === 1) {
            actions.push("save-confirm");
        }
        if (event.kind === "focusGained") focusedControl = id;
        if (event.kind === "focusLost" && focusedControl === id) focusedControl = "";
        if (event.kind === "dropdownSelectionChanged") {
            if (id === "resolution") resolutionIndex = Number(event.item_id) - 1;
            if (id === "frame-rate") frameRateIndex = Number(event.item_id) - 1;
            if (id === "difficulty") difficultyDepth = Number(event.item_id);
            if (id === "save-list") savedBoard = savedGames[Number(event.item_id) - 1] || savedBoard;
        }
    });
}

function on_update() {
    if (!Number(menu)) return;
    if (splash) {
        keyPresses.length = 0;
        if (Number(api.cutscene_state(splash)) < 2) return;
        api.cutscene_destroy(splash);
        splash = 0;
    }
    const next = api.session_state();
    if (next !== state) updateSession(next);
    const keys = keyPresses.splice(0);
    const saveDialogOpen = Number(api.ui_modal_is_open(control("save-dialog"))) !== 0;
    const pausePressed = keys.includes("escape");
    if (pausePressed && !saveDialogOpen && !dropdownOpen()) actions.push("escape");
    if ((next === "mainMenu" || next === "paused") && !saveDialogOpen) {
        for (const key of keys) {
            if (key === "menu-up") moveFocus(-1);
            if (key === "menu-down") moveFocus(1);
        }
    }
    for (const id of actions.splice(0)) {
        try {
            handle(id);
        } catch (error) {
            notice(String(error));
        }
    }
}
