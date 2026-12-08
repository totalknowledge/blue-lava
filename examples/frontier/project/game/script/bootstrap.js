// SPDX-License-Identifier: MIT

const api = bluelava;
const scope = "survey";
const pages = ["main", "load", "options", "packages", "credits", "confirm"];
const groups = ["display", "audio", "controls", "game", "access"];
const settings = {
    width: "window.width", height: "window.height", fullscreen: "window.fullscreen",
    vsync: "graphics.vsync", fps: "runtime.frameRateLimit",
    master: "audio.masterVolume", music: "audio.group.music", effects: "audio.group.effects",
    cinema: "cutscene.gain",
    sensitivity: "input.sensitivityScale", deadzone: "input.deadZoneScale", invert: "frontier.invertMap",
    difficulty: "frontier.difficulty", autosave: "frontier.autosave", grit: "frontier.grit",
    ui: "ui.scale", text: "ui.textScale", sub: "accessibility.subtitles", motion: "ui.reducedMotion"
};
const briefing = {
    "frontier": ["Frontier", "Base game · Cinder Basin survey", "Required by every package", "Built-in"],
    "northern-reaches": ["Northern Reaches", "An icebound relay and a second survey", "Requires Frontier", "Frontier 1.0–1.9 · official signature"],
    "enhanced-weather": ["Enhanced Weather", "Dust fronts reduce visibility and suit endurance", "Requires Northern Reaches", "Frontier 1.0–1.9 · script authorization"]
};

let currentPage = "main";
let session = "";
let cinematic = 0;
let vista = 0;
let manual = [];
let saveIndex = 0;
let packageIndex = 0;
let packages = [];
let pending = [];
let actionAfterConfirm = "";
let captureActive = false;
let stagedBinding = null;
let resetBindings = false;
const navigationInput = new Set();
let keyFocus = 0;
let focusedControls = [];
let requestedFocus = "";
const disabledControls = new Set();

function control(id) {
    const handle = api.ui_find_interface(session === "mainMenu" ? "frontier" : "survey");
    return handle ? api.ui_interface_find(handle, id) : 0;
}

function text(id, value) {
    const handle = control(id);
    if (handle) api.ui_set_text(handle, value);
}

function enabled(id, value) {
    if (value) disabledControls.delete(id);
    else disabledControls.add(id);
    const handle = control(id);
    if (handle) api.ui_set_enabled(handle, value ? 1 : 0);
}

function visible(id, value) {
    const handle = control(id);
    if (handle) api.ui_set_visible(handle, value ? 1 : 0);
}

function interfaceVisible(id, show) {
    const handle = api.ui_find_interface(id);
    if (handle) api.ui_interface_set_visible(handle, show ? 1 : 0);
}

function notice(value) {
    text(session === "mainMenu" ? "menu-status" : "field-status", value);
}

function setFocus(ids) {
    focusedControls = ids.filter(id => !disabledControls.has(id) && control(id));
    keyFocus = 0;
    requestedFocus = focusedControls[0] || "";
}

function page(name) {
    currentPage = name;
    for (const item of pages) visible(item + "-page", item === name);
    const navigation = {
        main: ["new", "load", "options", "packages", "credits", "exit"],
        load: ["previous-save", "next-save", "load-save", "delete-save", "back-load"],
        options: ["category-display", "category-audio", "category-controls", "category-game", "category-access", "apply", "cancel", "defaults"],
        packages: ["previous-package", "next-package", "enable-package", "disable-package", "back-packages"],
        credits: ["back-credits"],
        confirm: ["confirm", "back-confirm"]
    };
    setFocus(navigation[name]);
}

function listSaves() {
    manual = [];
    try {
        const count = api.session_save_count(scope, "");
        for (let i = 0; i < count; ++i) manual.push(api.session_save_at(scope, "", i));
    } catch (error) {
        notice("Enable a save destination with --save-store saves=PATH.");
    }
    saveIndex = Math.min(saveIndex, Math.max(manual.length - 1, 0));
    enabled("continue", manual.length > 0);
    if (currentPage === "main" && manual.length > 0 && !focusedControls.includes("continue")) {
        setFocus(["continue", ...focusedControls]);
    }
    text("selected-save", manual.length ? (saveIndex + 1) + " / " + manual.length + "  ·  " + manual[saveIndex] : "No saved games");
    for (const id of ["load-save", "delete-save"]) enabled(id, manual.length > 0);
    for (const id of ["previous-save", "next-save"]) enabled(id, manual.length > 1);
}

function readSettings() {
    for (const [name, key] of Object.entries(settings)) {
        const handle = control("setting-" + name);
        if (handle) {
            const state = api.settings_get(key);
            api.ui_set_value(handle, Number(state.pending ?? state.requested ?? state.default));
        }
    }
    enabled("setting-grit", Boolean(api.package_is_active("enhanced-weather")));
}

function showPackages() {
    packages = [];
    for (let i = 0; i < api.package_count(); ++i) packages.push(api.package_at(i));
    packageIndex = Math.min(packageIndex, packages.length - 1);
    const current = packages[packageIndex];
    if (!current) return;
    const info = briefing[current] || [current, api.package_kind(current), "", ""];
    text("package-title", info[0] + "  " + api.package_version(current));
    text("package-detail", info[1]);
    const state = api.package_state(current);
    text("package-state", "State: " + state + (api.package_is_verified(current) ? " · signature verified" : ""));
    text("package-dependency", info[2]);
    text("package-compatibility", info[3]);
    enabled("enable-package", current !== "frontier" && state === "available" && !api.package_is_active(current));
    enabled("disable-package", current !== "frontier" && Boolean(api.package_is_active(current)));
}

function stopVista() {
    if (vista) {
        api.cutscene_destroy(vista);
        vista = 0;
    }
}

function startVista() {
    try {
        vista = api.cutscene_start("content://@cutscene:title-vista", "menu");
    } catch (error) {
        notice(String(error));
    }
}

function restoreSave(save = "") {
    stopVista();
    try {
        if (save) api.session_load_game(scope, save);
        else api.session_continue_game(scope);
    } catch (error) {
        startVista();
        throw error;
    }
}

function playCinematic(name, domain = "world") {
    stopVista();
    interfaceVisible("survey", false);
    api.input_context_deactivate("survey");
    notice("Loading cinematic…");
    try {
        cinematic = api.cutscene_start(name, domain);
    } catch (error) {
        api.input_context_activate("survey");
        interfaceVisible("survey", true);
        notice(String(error));
    }
}

function syncSession(next) {
    session = next;
    const menu = next === "mainMenu";
    interfaceVisible("frontier", menu);
    interfaceVisible("survey", !menu && !cinematic);
    if (menu) {
        page("main");
        listSaves();
        startVista();
    } else {
        stopVista();
    }
    visible("pause-page", next === "paused");
    visible("return-page", false);
    if (next === "paused") setFocus(["resume", "save", "title"]);
    if (next === "active" && !cinematic) setFocus(["interact", "pause"]);
}

function on_ui(event) {
    if (event.kind === "activated") pending.push(event.control_id);
}

function on_navigation(event) {
    if (event.phase === "pressed" && event.context === "navigation") navigationInput.add(event.action);
}

function on_init() {
    if (api.package_active_count() < 1) throw new Error("Frontier needs its base content package");
    api.event_on("ui_event", on_ui);
    api.event_on("input_action", on_navigation);
}

function confirm(action, message) {
    actionAfterConfirm = action;
    text("confirm-text", message);
    page("confirm");
}

function stageDefaults() {
    stagedBinding = null;
    resetBindings = true;
    for (const key of Object.values(settings)) {
        if (key === "frontier.grit" && !api.package_is_active("enhanced-weather")) continue;
        api.settings_stage(key, api.settings_get(key).default);
    }
    for (const key of ["graphics.renderScale", "graphics.shadowsEnabled"]) {
        api.settings_stage(key, api.settings_get(key).default);
    }
    readSettings();
    notice("Defaults staged. Choose Apply to keep them.");
}

function applyOptions() {
    for (const [name, key] of Object.entries(settings)) {
        if (name === "grit" && !api.package_is_active("enhanced-weather")) continue;
        const value = api.ui_value(control("setting-" + name));
        const state = api.settings_get(key);
        if (Number(state.pending ?? state.requested ?? state.default) !== value) {
            api.settings_stage(key, typeof state.default === "boolean" ? Boolean(value) : value);
        }
    }
    api.settings_apply();
    if (resetBindings) api.input_restore_defaults();
    if (stagedBinding) {
        api.input_rebind("interact-key", stagedBinding.device_class, stagedBinding.control_kind, stagedBinding.control);
    }
    resetBindings = false;
    stagedBinding = null;
    page("main");
    notice("Preferences applied.");
}

function saveRun(id, caption) {
    api.session_save_game(scope, id, caption);
    notice("Saved " + caption + ".");
}

function handle(id) {
    if (id.startsWith("category-")) {
        const category = id.slice("category-".length);
        for (const key of groups) visible("settings-" + key, key === category);
        return;
    }
    switch (id) {
        case "new":
            stopVista();
            api.session_start_new_game();
            playCinematic("content://@cutscene:incoming");
            break;
        case "continue":
            if (manual.length) restoreSave();
            break;
        case "load": listSaves(); page("load"); break;
        case "previous-save":
        case "next-save":
            if (manual.length) saveIndex = (saveIndex + manual.length + (id === "next-save" ? 1 : -1)) % manual.length;
            listSaves();
            break;
        case "load-save":
            if (manual.length) restoreSave(manual[saveIndex]);
            break;
        case "delete-save":
            if (manual.length) confirm("delete", "Delete " + manual[saveIndex] + "?");
            break;
        case "exit": confirm("exit", "Close Frontier?"); break;
        case "confirm":
            if (actionAfterConfirm === "exit") api.session_exit(0);
            else {
                api.persistence_delete_save(scope, manual[saveIndex]);
                listSaves();
                page("load");
            }
            break;
        case "back-confirm": page(actionAfterConfirm === "delete" ? "load" : "main"); break;
        case "options": readSettings(); page("options"); break;
        case "apply": applyOptions(); break;
        case "cancel":
            if (captureActive) api.input_capture_cancel();
            captureActive = false;
            resetBindings = false;
            stagedBinding = null;
            api.settings_cancel();
            page("main");
            break;
        case "defaults": stageDefaults(); break;
        case "setting-low":
        case "setting-high":
            api.settings_preset(id === "setting-low" ? "survey-low" : "survey-high", 1);
            readSettings();
            notice("Graphics preset staged.");
            break;
        case "rebind":
            api.input_capture_begin("interact-key", 7000, 0);
            captureActive = true;
            notice("Press a key, mouse button or controller button for Interact.");
            break;
        case "reset-input":
            stagedBinding = null;
            resetBindings = true;
            notice("Default bindings staged. Choose Apply to keep them.");
            break;
        case "packages": showPackages(); page("packages"); break;
        case "previous-package":
        case "next-package":
            if (packages.length) packageIndex = (packageIndex + packages.length + (id === "next-package" ? 1 : -1)) % packages.length;
            showPackages();
            break;
        case "enable-package":
        case "disable-package": {
            const current = packages[packageIndex];
            if (!current || current === "frontier") break;
            const accepted = id === "enable-package" ? api.package_request_activate(current) : api.package_request_deactivate(current);
            if (!accepted) {
                notice("Package request rejected. Check dependencies and authorization.");
                break;
            }
            const persisted = api.package_save_preferences();
            notice(persisted ? (current === "enhanced-weather" && id === "enable-package"
                ? "Restart with --allow-mod enhanced-weather to authorize its script."
                : "Package preference saved. Restart if the activation state has not changed.")
                : "Package preference could not be saved.");
            showPackages();
            break;
        }
        case "credits": page("credits"); break;
        case "back-credits":
        case "back-packages":
        case "back-load": page("main"); break;
        case "interact":
            api.input_trigger_action("interact", 1);
            api.input_trigger_action("interact", 0);
            break;
        case "pause": api.session_pause(); break;
        case "resume": api.session_resume(); break;
        case "save": saveRun("manual", "Manual survey"); break;
        case "title": visible("pause-page", false); visible("return-page", true); setFocus(["return-save","return-menu","return-cancel"]); break;
        case "return-cancel": visible("return-page", false); visible("pause-page", true); setFocus(["resume","save","title"]); break;
        case "return-save": api.session_return_to_menu(1); break;
        case "return-menu":
        case "finish": api.session_return_to_menu(0); break;
        case "continue-survey": visible("complete-page", false); break;
    }
}

function on_update() {
    const current = api.session_state();
    if (requestedFocus && current === session && !cinematic) {
        const handle = control(requestedFocus);
        requestedFocus = "";
        if (handle) {
            try {
                api.ui_focus(handle);
            } catch (error) {
                notice("Selection: " + api.ui_text(handle));
            }
        }
    }
    if (current !== session) syncSession(current);
    if (current === "exiting") return;
    if (current === "mainMenu" && captureActive) {
        const capture = api.input_capture_state();
        if (capture.state !== "capturing") {
            captureActive = false;
            if (capture.state === "captured") {
                stagedBinding = capture;
                notice("Interact: " + capture.control + " staged. Choose Apply to keep it.");
            } else {
                notice("Binding unchanged.");
            }
        }
    }
    if (cinematic) {
        if (navigationInput.delete("skip")) api.cutscene_skip(cinematic);
        if (api.cutscene_state(cinematic) >= 2) {
            api.cutscene_destroy(cinematic);
            cinematic = 0;
            api.input_context_activate("survey");
            interfaceVisible("survey", true);
            if (api.persistence_has(scope, "complete") && api.persistence_get_integer(scope, "complete")) {
                visible("complete-page", true);
                setFocus(["continue-survey", "finish"]);
            } else {
                setFocus(["interact", "pause"]);
            }
        }
    } else if (current === "active") {
        if (navigationInput.delete("pause")) pending.push("pause");
        if (api.persistence_has(scope, "cinematic")) {
            const next = api.persistence_get_text(scope, "cinematic");
            api.persistence_delete(scope, "cinematic");
            playCinematic(next);
        }
        if (api.persistence_has(scope, "autosave")) {
            api.persistence_delete(scope, "autosave");
            try {
                saveRun("autosave", "Automatic survey checkpoint");
            } catch (error) {
                notice(String(error));
            }
        }
    } else if (current === "paused" && navigationInput.delete("pause")) {
        pending.push("resume");
    }
    if (!cinematic && !captureActive && focusedControls.some(id => !disabledControls.has(id)) && navigationInput.delete("menu-next")) {
        do {
            keyFocus = (keyFocus + 1) % focusedControls.length;
        } while (disabledControls.has(focusedControls[keyFocus]));
        requestedFocus = focusedControls[keyFocus];
    }
    if (!cinematic && !captureActive && focusedControls.length && !disabledControls.has(focusedControls[keyFocus]) &&
        navigationInput.delete("menu-select")) {
        pending.push(focusedControls[keyFocus]);
    }
    navigationInput.clear();
    for (const id of pending.splice(0)) {
        try {
            handle(id);
        } catch (error) {
            notice(String(error));
        }
    }
}
