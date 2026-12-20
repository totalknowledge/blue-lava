// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman
// Causal Horizon's session flow: the main menu over the circling backdrop, the pause menu and the HUD.

const api = bluelava;

let menu = 0;
let backdropView = 0;
let fieldView = 0;
let fieldGeneration = null;
let state = "";
let pauseHeld = false;
let pauseQueued = false;
const actions = [];

function control(id) {
    return api.ui_interface_find(menu, id);
}

function visible(id, value) {
    api.ui_set_visible(control(id), Number(value));
}

function updateSession(next) {
    const previous = state;
    state = next;
    const inMenu = next === "mainMenu";
    const paused = next === "paused";
    visible("panel", inMenu || paused);
    visible("hud", next === "active" || paused);
    if (inMenu) {
        fieldGeneration = null;
        if (fieldView) {
            api.cutscene_destroy(fieldView);
            fieldView = 0;
        }
        if (!backdropView) backdropView = api.cutscene_start("content://@cutscene:menu-view", "menu");
        if (previous === "active" || previous === "paused") {
            const score = api.ui_text(control("score"));
            api.ui_set_text(control("last-score"), "Last score " + score);
            visible("last-score", true);
        }
    }
    if (inMenu || paused) {
        visible("resume", paused);
        visible("main-menu", paused);
        visible("new-game", inMenu);
        visible("title", inMenu);
        visible("tagline", inMenu);
        visible("paused-label", paused);
        api.ui_focus(control(paused ? "resume" : "new-game"));
    } else {
        api.ui_focus(0);
    }
}

function handle(id) {
    switch (id) {
        case "new-game":
            visible("last-score", false);
            api.session_start_new_game();
            break;
        case "resume": api.session_resume(); break;
        case "main-menu": api.session_return_to_menu(0); break;
        case "exit": api.session_exit(0); break;
        case "escape":
            if (state === "active") api.session_pause();
            else if (state === "paused") api.session_resume();
            break;
    }
}

function takePause() {
    const down = Number(api.input_action_active("pause")) !== 0;
    const pressed = pauseQueued || (down && !pauseHeld);
    pauseQueued = false;
    pauseHeld = down;
    return pressed;
}

function on_init() {
    menu = api.ui_find_interface("causal-horizon");
    api.event_on("input_action", event => {
        if (Number(event.owner) !== 0 || event.action !== "pause") return;
        if (event.pressed && !event.repeated) pauseQueued = true;
    });
    api.event_on("ui_event", event => {
        if (Number(event.interface) !== Number(menu)) return;
        if (event.kind === "activated") actions.push(event.control_id);
    });
}

function on_update() {
    const next = api.session_state();
    if (next !== state) updateSession(next);
    if (takePause()) actions.push("escape");

    if (next === "active" || next === "paused") {
        const generation = api.session_generation();
        if (generation !== fieldGeneration) {
            fieldGeneration = generation;
            if (backdropView) {
                api.cutscene_destroy(backdropView);
                backdropView = 0;
            }
            if (fieldView) api.cutscene_destroy(fieldView);
            fieldView = api.cutscene_start("content://@cutscene:field-view", "field");
        }
    }
    for (const id of actions.splice(0)) handle(id);
    if (api.session_state() === "active") api.ui_focus(0);
}
