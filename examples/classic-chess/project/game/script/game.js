// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

const api = bluelava;
const saveScope = "chess";
const computerDelaySteps = 45;
const sideNames = ["White", "Black"];
const boardClicks = [];
let rules;
let chessAi;
let createBoard;
let board;
let position;
let sessionState;
let boardView = 0;
let boardGeneration = null;
let viewArming = false;
let viewWait = 0;
let viewFailed = false;
let viewSide;
let gameOver;
let statusInterface;
let hud;
let menuMissing = false;
let computerWait = 0;
let computerSearch = null;
const transform = "bluelava.scene.transform";
const lookHeight = 0;
const yawLimit = 45;
const tiltMin = 20;
const tiltMax = 75;
const distanceMin = 0.45;
const distanceMax = 1.8;
const yawSpeed = 36;
const tiltSpeed = 28;
const startDistance = Math.hypot(0.67, 0.62);
const startTilt = Math.atan2(0.67, 0.62) * 180 / Math.PI;
let yaw = 0;
let tilt = startTilt;
let distance = startDistance;
let zoomSteps = 0;
let viewDirtyAt = 0;
let viewClock = 0;
let whiteCamera = 0;
let blackCamera = 0;
let coordinates = 0;
let coordinatesShown = false;
let typedFile = -1;
let typedRank = -1;
let squareKeysLive = false;
const squarePresses = [];
const keyHeld = {};
const squareMarks = {
    "board-coordinates": "coordinates",
    "square-a": "a", "square-b": "b", "square-c": "c", "square-d": "d",
    "square-e": "e", "square-f": "f", "square-g": "g", "square-h": "h",
    "square-1": "1", "square-2": "2", "square-3": "3", "square-4": "4",
    "square-5": "5", "square-6": "6", "square-7": "7", "square-8": "8"
};

function showStatus(text) {
    if (hud) api.ui_set_text(hud, text);
}

function readScript(reference, exports) {
    const bytes = new Uint8Array(api.resource_bytes(reference));
    const source = decodeURIComponent(bytes.reduce((encoded, byte) =>
        encoded + "%" + byte.toString(16).padStart(2, "0"), ""));
    return Function('"use strict";\n' + source + '\nreturn ' + exports + ';')();
}

function entityNamed(domain, name) {
    const count = Number(api.entity_count(domain));
    for (let id = 1, seen = 0; seen < count && id < count + 4096; id++) {
        if (!Number(api.entity_exists(domain, id))) continue;
        seen++;
        if (api.entity_name(domain, id) === name) return id;
    }
    return 0;
}

function clamp(value, minimum, maximum) {
    return Math.min(maximum, Math.max(minimum, value));
}

function subtract(left, right) {
    return [left[0] - right[0], left[1] - right[1], left[2] - right[2]];
}

function cross(left, right) {
    return [
        left[1] * right[2] - left[2] * right[1],
        left[2] * right[0] - left[0] * right[2],
        left[0] * right[1] - left[1] * right[0]
    ];
}

function normalize(vector) {
    const length = Math.hypot(vector[0], vector[1], vector[2]);
    return length === 0 ? [0, 0, 0] : vector.map(component => component / length);
}

function quaternionFromAxes(xAxis, yAxis, zAxis) {
    const [m00, m10, m20] = xAxis;
    const [m01, m11, m21] = yAxis;
    const [m02, m12, m22] = zAxis;
    const trace = m00 + m11 + m22;
    let x, y, z, w;
    if (trace > 0) {
        const scale = Math.sqrt(trace + 1) * 2;
        w = 0.25 * scale;
        x = (m21 - m12) / scale;
        y = (m02 - m20) / scale;
        z = (m10 - m01) / scale;
    } else if (m00 > m11 && m00 > m22) {
        const scale = Math.sqrt(1 + m00 - m11 - m22) * 2;
        w = (m21 - m12) / scale;
        x = 0.25 * scale;
        y = (m01 + m10) / scale;
        z = (m02 + m20) / scale;
    } else if (m11 > m22) {
        const scale = Math.sqrt(1 + m11 - m00 - m22) * 2;
        w = (m02 - m20) / scale;
        x = (m01 + m10) / scale;
        y = 0.25 * scale;
        z = (m12 + m21) / scale;
    } else {
        const scale = Math.sqrt(1 + m22 - m00 - m11) * 2;
        w = (m10 - m01) / scale;
        x = (m02 + m20) / scale;
        y = (m12 + m21) / scale;
        z = 0.25 * scale;
    }
    return [x, y, z, w];
}

function cameraPose(side) {
    const azimuth = (side === 0 ? 0 : Math.PI) + yaw * Math.PI / 180;
    const elevation = tilt * Math.PI / 180;
    const horizontal = Math.cos(elevation) * distance;
    const eye = [Math.sin(azimuth) * horizontal, lookHeight + Math.sin(elevation) * distance, Math.cos(azimuth) * horizontal];
    const target = [0, lookHeight, 0];
    const zAxis = normalize(subtract(eye, target));
    const xAxis = normalize(cross([0, 1, 0], zAxis));
    const yAxis = cross(zAxis, xAxis);
    const rotation = quaternionFromAxes(xAxis, yAxis, zAxis);
    return {
        translationX: eye[0], translationY: eye[1], translationZ: eye[2],
        rotationX: rotation[0], rotationY: rotation[1], rotationZ: rotation[2], rotationW: rotation[3],
        scaleX: 1, scaleY: 1, scaleZ: 1
    };
}

function applyBoardView() {
    const domain = api.domain_find("board");
    const camera = viewSide === 0 ? whiteCamera : blackCamera;
    if (!camera) return;
    api.component_set_text(domain, camera, transform, "authority", "gameplay");
    const pose = cameraPose(viewSide);
    for (const field in pose) api.component_set_number(domain, camera, transform, field, pose[field]);
}

function openBoardView() {
    const view = viewSide === 0 ? "board-view" : "board-view-black";
    boardView = api.cutscene_start("content://@cutscene:" + view, "board");
    viewArming = false;
    applyBoardView();
}

function readRetainedView() {
    const has = key => Boolean(api.persistence_has(saveScope, key));
    if (!has("view-yaw") || !has("view-tilt") || !has("view-distance")) return;
    yaw = clamp(Number(api.persistence_get_number(saveScope, "view-yaw")), -yawLimit, yawLimit);
    tilt = clamp(Number(api.persistence_get_number(saveScope, "view-tilt")), tiltMin, tiltMax);
    distance = clamp(Number(api.persistence_get_number(saveScope, "view-distance")), distanceMin, distanceMax);
}

function retainBoardView() {
    api.persistence_set_number(saveScope, "view-yaw", yaw);
    api.persistence_set_number(saveScope, "view-tilt", tilt);
    api.persistence_set_number(saveScope, "view-distance", distance);
    viewDirtyAt = 0;
}

function noteViewChange() {
    viewDirtyAt = Date.now();
    applyBoardView();
}

function updateBoardView() {
    const now = Date.now();
    const delta = viewClock === 0 ? 0 : Math.min(0.05, (now - viewClock) / 1000);
    viewClock = now;
    const held = name => Number(api.input_action_active(name)) !== 0;
    const turn = (held("board-clockwise") ? 1 : 0) - (held("board-counterclockwise") ? 1 : 0);
    const tiltDir = (held("board-tilt-up") ? 1 : 0) - (held("board-tilt-down") ? 1 : 0);
    let changed = false;
    if (turn !== 0) {
        const nextYaw = clamp(yaw + turn * yawSpeed * delta, -yawLimit, yawLimit);
        if (nextYaw !== yaw) {
            yaw = nextYaw;
            changed = true;
        }
    }
    if (tiltDir !== 0) {
        const nextTilt = clamp(tilt + tiltDir * tiltSpeed * delta, tiltMin, tiltMax);
        if (nextTilt !== tilt) {
            tilt = nextTilt;
            changed = true;
        }
    }
    if (zoomSteps !== 0) {
        distance = clamp(distance * Math.exp(-zoomSteps * 0.08), distanceMin, distanceMax);
        zoomSteps = 0;
        changed = true;
    }
    if (changed) noteViewChange();
    else if (viewDirtyAt !== 0 && now - viewDirtyAt >= 3000) retainBoardView();
}

function zoomNotch(event) {
    const dx = Number(event.delta_x);
    const dy = Number(event.delta_y);
    if (!Number.isFinite(dx) || !Number.isFinite(dy) || Math.abs(dx) > 0.5) return 0;
    let step = dy;
    if (Math.abs(step) >= 60) step /= 120;
    if (!Number.isFinite(step) || Math.abs(step) > 3) return 0;
    return step;
}

function collectSquareEdges() {
    const marks = [];
    for (const action in squareMarks) {
        const down = Number(api.input_action_active(action)) !== 0;
        if (down && !keyHeld[action]) marks.push(squareMarks[action]);
        keyHeld[action] = down;
    }
    return marks;
}

function typedSquare(file, rank) {
    if (file >= 0) {
        if (typedRank >= 0) {
            const square = typedRank * 8 + file;
            typedFile = -1;
            typedRank = -1;
            return square;
        }
        typedFile = file;
        return -1;
    }
    if (typedFile >= 0) {
        const square = rank * 8 + typedFile;
        typedFile = -1;
        typedRank = -1;
        return square;
    }
    typedRank = rank;
    return -1;
}

function applySquare(square) {
    const request = board.choose(position, square);
    if (request?.selected) playSound(1);
    else if (request) playMove(request.from, request.to);
}

function toggleCoordinates() {
    if (!coordinates) return;
    coordinatesShown = !coordinatesShown;
    const domain = api.domain_find("board");
    if (coordinatesShown) api.entity_activate(domain, coordinates);
    else api.entity_deactivate(domain, coordinates);
}

function initializeGame() {
    board = createBoard(api, rules, api.domain_find("board"));
    viewFailed = false;
    const loading = Boolean(api.session_active_save());
    const recorded = loading && Boolean(api.persistence_has(saveScope, "view-side"));
    if (recorded) {
        const get = key => Number(api.persistence_get_integer(saveScope, key));
        const has = key => Boolean(api.persistence_has(saveScope, key));
        viewSide = get("view-side");
        position = rules.createPosition(board.restoredPlacements(), {
            turn: get("turn"),
            castlingRights: get("castling-rights"),
            enPassant: get("en-passant"),
            promotions: get("promotions"),
            halfmoveClock: has("halfmove-clock") ? get("halfmove-clock") : 0,
            history: has("repetition-history")
                ? api.persistence_get_text(saveScope, "repetition-history").split(" ") : []
        });
    } else {
        viewSide = loading ? 0 : Number(Math.random() >= 0.5);
        position = rules.createPosition();
    }
    board.synchronize(position);
    const domain = api.domain_find("board");
    whiteCamera = entityNamed(domain, "White view");
    blackCamera = entityNamed(domain, "Black view");
    coordinates = entityNamed(domain, "Coordinates");
    coordinatesShown = false;
    typedFile = -1;
    typedRank = -1;
    if (coordinates) api.entity_deactivate(domain, coordinates);
    yaw = 0;
    tilt = startTilt;
    distance = startDistance;
    viewDirtyAt = 0;
    viewClock = 0;
    if (recorded) readRetainedView();
    applyBoardView();
    updateStatus();
    updateCheckpointData();
    viewArming = true;
    viewWait = 0;
}

function updateCheckpointData() {
    for (const [key, value] of [["view-side", viewSide], ["turn", position.turn],
        ["castling-rights", position.castlingRights], ["en-passant", position.enPassant],
        ["promotions", rules.promotions(position)], ["halfmove-clock", position.halfmoveClock]]) {
        api.persistence_set_integer(saveScope, key, value);
    }
    api.persistence_set_text(saveScope, "repetition-history", position.history.join(" "));
    retainBoardView();
}

function playSound(index) {
    const sound = api.audio_source(api.domain_find("menu"), index);
    api.audio_play(sound);
}

function updateStatus() {
    const { turn } = position;
    const check = rules.inCheck(position);
    const canMove = rules.hasLegalMove(position);
    const draw = canMove && rules.drawReason(position);
    gameOver = !canMove || Boolean(draw);
    let status;
    if (!canMove) status = check ? sideNames[1 - turn] + " wins by checkmate" : "Stalemate";
    else if (draw) status = "Draw by " + draw;
    else status = turn === viewSide ? sideNames[turn] + "'s Turn to Move" : sideNames[turn] + " is Thinking";
    showStatus(status + (check && !gameOver ? "  ·  Check" : ""));
}

function playMove(from, to) {
    const change = rules.playMove(position, from, to);
    if (!change) return false;
    board.presentMove(position, change);
    updateCheckpointData();
    updateStatus();
    playSound(2);
    return true;
}

function updateComputer() {
    if (gameOver || position.turn === viewSide) return;
    if (!computerSearch) {
        if (++computerWait < computerDelaySteps) return;
        const setting = api.settings_get("chess.aiDifficulty");
        const difficulty = chessAi.difficulties[Number(setting.requested ?? setting.default) - 1];
        computerSearch = chessAi.chooseComputerMove(rules, position, difficulty);
    }

    const deadline = Date.now() + 3;
    let result = computerSearch.next();
    for (let slice = 1; slice < 8 && !result.done && Date.now() < deadline; slice++) {
        result = computerSearch.next();
    }
    if (!result.done) return;

    computerSearch = null;
    computerWait = 0;
    const choice = result.value;
    if (!choice || !playMove(choice.from, choice.to)) {
        throw new Error("The computer could not find a legal move.");
    }
}

function on_init() {
    rules = readScript("game://@script:rules.js", "createRules")();
    chessAi = readScript("game://@script:ai.js", "{ difficulties, chooseComputerMove }");
    createBoard = readScript("game://@script:board.js", "createBoard");
    statusInterface = api.ui_find_interface("chess-status");
    // Playing one screen from Designer leaves the other one out.
    if (Number(statusInterface)) hud = api.ui_interface_find(statusInterface, "status-text");
    menuMissing = !Number(api.ui_find_interface("chess-menu"));
    if (menuMissing) showStatus(sideNames[0] + "'s Turn to Move");

    api.event_on("input_action", event => {
        if (Number(event.owner) !== 0) return;
        const mark = squareMarks[event.action];
        if (mark) {
            if (event.released || event.cancelled) keyHeld[event.action] = false;
            else if (event.repeated) keyHeld[event.action] = true;
            else if (event.pressed && !keyHeld[event.action]) {
                keyHeld[event.action] = true;
                squarePresses.push(mark);
            }
            return;
        }
        if (event.action === "board-click" && event.pressed) boardClicks.push([event.x, event.y]);
        if (event.action === "board-zoom") zoomSteps += zoomNotch(event);
    });
    api.event_on("cutscene_event", event => {
        if (boardView && Number(event.handle) === Number(boardView) && event.kind === 4) viewFailed = true;
    });
}

function on_update() {
    const clicks = boardClicks.splice(0);
    const state = api.session_state();
    if (state !== sessionState) {
        const previousState = sessionState;
        sessionState = state;
        if (hud) {
            api.ui_interface_set_visible(statusInterface,
                Number(menuMissing || state === "active" || (state === "paused" && viewFailed)));
        }
        if (previousState === "active" && state !== "active" && viewDirtyAt !== 0 && position) retainBoardView();
        if (state !== "active") {
            computerSearch = null;
            computerWait = 0;
            if (state === "paused" && board && position && boardGeneration === api.session_generation()) {
                board.clearSelection(position);
            }
            if (state === "mainMenu") {
                boardGeneration = null;
                boardView = 0;
                viewArming = false;
                board = null;
                position = null;
                viewFailed = false;
            }
        }
    }
    if (state !== "active") {
        zoomSteps = 0;
        typedFile = -1;
        typedRank = -1;
        squarePresses.length = 0;
        squareKeysLive = false;
        return;
    }
    const generation = api.session_generation();
    if (generation !== boardGeneration) {
        boardGeneration = generation;
        computerSearch = null;
        computerWait = 0;
        boardView = 0;
        viewArming = false;
        try {
            initializeGame();
        } catch (error) {
            viewFailed = true;
            showStatus(String(error));
            api.session_pause();
        }
        return;
    }
    if (viewArming) {
        try {
            openBoardView();
        } catch (error) {
            viewWait += 1;
            if (viewWait > 90) {
                viewFailed = true;
                viewArming = false;
                showStatus(String(error));
                api.session_pause();
            }
            return;
        }
    }
    if (viewFailed) {
        showStatus("The chessboard display could not be started.");
        api.session_pause();
        return;
    }
    if (!boardView) return;
    try {
        api.ui_focus(0);
        const firstKeys = !squareKeysLive;
        if (firstKeys) {
            for (const action in squareMarks) keyHeld[action] = Number(api.input_action_active(action)) !== 0;
            squarePresses.length = 0;
            squareKeysLive = true;
        }
        const typing = squarePresses.splice(0);
        if (!firstKeys) {
            for (const mark of collectSquareEdges()) typing.push(mark);
        }
        const playersTurn = !gameOver && position.turn === viewSide;
        for (const [x, y] of clicks) {
            typedFile = -1;
            typedRank = -1;
            if (!playersTurn) break;
            const request = board.interaction(position, boardView, x, y);
            if (request?.selected) playSound(1);
            else if (request) playMove(request.from, request.to);
        }
        for (const mark of typing) {
            if (mark === "coordinates") {
                toggleCoordinates();
                continue;
            }
            if (!playersTurn) continue;
            const file = "abcdefgh".indexOf(mark);
            const square = typedSquare(file, file < 0 ? Number(mark) - 1 : -1);
            if (square >= 0) applySquare(square);
        }
        updateComputer();
        updateBoardView();
    } catch (error) {
        computerSearch = null;
        computerWait = 0;
        showStatus(String(error));
    }
}
