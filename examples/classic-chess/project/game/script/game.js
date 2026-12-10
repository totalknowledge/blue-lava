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
let viewFailed = false;
let viewSide;
let gameOver;
let statusInterface;
let hud;
let computerWait = 0;
let computerSearch = null;

function readScript(reference, exports) {
    const bytes = new Uint8Array(api.resource_bytes(reference));
    const source = decodeURIComponent(bytes.reduce((encoded, byte) =>
        encoded + "%" + byte.toString(16).padStart(2, "0"), ""));
    return Function('"use strict";\n' + source + '\nreturn ' + exports + ';')();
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
    updateStatus();
    updateCheckpointData();
    const view = viewSide === 0 ? "board-view" : "board-view-black";
    boardView = api.cutscene_start("content://@cutscene:" + view, "board");
}

function updateCheckpointData() {
    for (const [key, value] of [["view-side", viewSide], ["turn", position.turn],
        ["castling-rights", position.castlingRights], ["en-passant", position.enPassant],
        ["promotions", rules.promotions(position)], ["halfmove-clock", position.halfmoveClock]]) {
        api.persistence_set_integer(saveScope, key, value);
    }
    api.persistence_set_text(saveScope, "repetition-history", position.history.join(" "));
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
    api.ui_set_text(hud, status + (check && !gameOver ? "  ·  Check" : ""));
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
    hud = api.ui_interface_find(statusInterface, "status-text");

    api.event_on("input_action", event => {
        if (Number(event.owner) === 0 && event.action === "board-click" && event.pressed) {
            boardClicks.push([event.x, event.y]);
        }
    });
    api.event_on("cutscene_event", event => {
        if (boardView && Number(event.handle) === Number(boardView) && event.kind === 4) viewFailed = true;
    });
}

function on_update() {
    const clicks = boardClicks.splice(0);
    const state = api.session_state();
    if (state !== sessionState) {
        sessionState = state;
        api.ui_interface_set_visible(statusInterface, Number(state === "active" || (state === "paused" && viewFailed)));
        if (state !== "active") {
            computerSearch = null;
            computerWait = 0;
            if (state === "paused" && board && position && boardGeneration === api.session_generation()) {
                board.clearSelection(position);
            }
            if (state === "mainMenu") {
                boardGeneration = null;
                boardView = 0;
                board = null;
                position = null;
                viewFailed = false;
            }
        }
    }
    if (state !== "active") return;
    const generation = api.session_generation();
    if (generation !== boardGeneration) {
        boardGeneration = generation;
        computerSearch = null;
        computerWait = 0;
        boardView = 0;
        try {
            initializeGame();
        } catch (error) {
            viewFailed = true;
            api.ui_set_text(hud, String(error));
            api.session_pause();
        }
        return;
    }
    if (viewFailed) {
        api.ui_set_text(hud, "The chessboard display could not be started.");
        api.session_pause();
        return;
    }
    if (!boardView) return;
    try {
        for (const [x, y] of clicks) {
            if (gameOver || position.turn !== viewSide) break;
            const request = board.interaction(position, boardView, x, y);
            if (request?.selected) playSound(1);
            else if (request) playMove(request.from, request.to);
        }
        updateComputer();
    } catch (error) {
        computerSearch = null;
        computerWait = 0;
        api.ui_set_text(hud, String(error));
    }
}
