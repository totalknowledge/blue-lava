// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman
// Causal Horizon's session flow: the main menu over the circling backdrop, the pause menu, the HUD and the leaderboard.

const api = bluelava;
const boardScope = "causal-horizon";
const boardKey = "leaderboard";
const boardSave = "leaderboard";
const boardLimit = 10;
const boardRows = ["board-0", "board-1", "board-2", "board-3", "board-4",
    "board-5", "board-6", "board-7", "board-8", "board-9"];

let menu = 0;
let backdropView = 0;
let fieldView = 0;
let fieldGeneration = null;
let state = "";
let page = "menu";
let pauseHeld = false;
let pauseQueued = false;
const actions = [];

function control(id) {
    return api.ui_interface_find(menu, id);
}

function visible(id, value) {
    api.ui_set_visible(control(id), Number(value));
}

function restoreLeaderboard() {
    try {
        api.persistence_restore(boardScope, boardSave);
    } catch (error) {
        // The first launch has no saved leaderboard yet.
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

function formatScore(score) {
    return Number(score).toLocaleString("en-US");
}

function showLeaderboard() {
    const entries = readLeaderboard().slice().sort((left, right) => Number(right.score) - Number(left.score)).slice(0, boardLimit);
    visible("board-empty", entries.length === 0);
    for (let index = 0; index < boardRows.length; index++) {
        const entry = entries[index];
        if (entry) {
            const rank = String(index + 1).padStart(2, " ");
            api.ui_set_text(control(boardRows[index]), rank + "   " + entry.initials + "   " + formatScore(entry.score));
            visible(boardRows[index], true);
        } else {
            visible(boardRows[index], false);
        }
    }
}

function updateSession(next) {
    const previous = state;
    state = next;
    const inMenu = next === "mainMenu";
    const paused = next === "paused";
    const board = inMenu && page === "leaderboard";
    visible("panel", (inMenu && !board) || paused);
    visible("board", board);
    visible("hud", next === "active" || paused);
    // The pause menu replaces the wave banner and the initials screen.
    visible("field-overlay", next === "active");
    if (inMenu) visible("initials", false);
    if (!inMenu) page = "menu";
    if (inMenu) {
        fieldGeneration = null;
        if (fieldView) {
            api.cutscene_destroy(fieldView);
            fieldView = 0;
        }
        if (board) {
            if (backdropView) {
                api.cutscene_destroy(backdropView);
                backdropView = 0;
            }
        } else if (!backdropView) {
            backdropView = api.cutscene_start("content://@cutscene:menu-view", "menu");
        }
        if (previous === "active" || previous === "paused") {
            const score = api.ui_text(control("score"));
            api.ui_set_text(control("last-score"), "Last score " + score);
            visible("last-score", true);
        }
        restoreLeaderboard();
        if (board) showLeaderboard();
    }
    if (inMenu || paused) {
        visible("resume", paused);
        visible("main-menu", paused);
        visible("new-game", inMenu && !board);
        visible("leaderboard", inMenu && !board);
        visible("exit", !board);
        visible("title", inMenu && !board);
        visible("tagline", inMenu && !board);
        visible("paused-label", paused);
        if (board) visible("last-score", false);
        visible("help-move", inMenu && !board);
        visible("help-rules", inMenu && !board);
        visible("board-title", board);
        visible("board-empty", board && readLeaderboard().length === 0);
        visible("board-back", board);
        if (!board) {
            for (const id of boardRows) visible(id, false);
        }
        api.ui_focus(control(paused ? "resume" : board ? "board-back" : "new-game"));
    } else {
        api.ui_focus(0);
    }
}

function handle(id) {
    switch (id) {
        case "new-game":
            visible("last-score", false);
            page = "menu";
            api.session_start_new_game();
            break;
        case "leaderboard":
            page = "leaderboard";
            restoreLeaderboard();
            updateSession(state);
            break;
        case "board-back":
            page = "menu";
            updateSession(state);
            break;
        case "resume": api.session_resume(); break;
        case "main-menu": api.session_return_to_menu(0); break;
        case "exit": api.session_exit(0); break;
        case "escape":
            if (state === "active") api.session_pause();
            else if (state === "paused") api.session_resume();
            else if (state === "mainMenu" && page === "leaderboard") {
                page = "menu";
                updateSession(state);
            }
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
    restoreLeaderboard();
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
}
