// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

const api = bluelava;
const saveScope = "chess";
const resolutions = [[1024,640], [1280,720], [1280,800], [1440,900], [1600,1000], [1920,1080]];
const frameRates = [0, 30, 60, 90, 120, 144];
const transform = "bluelava.scene.transform";
const squareSize = 0.05;
const boardHalfWidth = 4 * squareSize;
const pieceHeight = 0.0192;
const liftHeight = 0.024;
const backRank = ["rook", "knight", "bishop", "queen", "king", "bishop", "knight", "rook"];
const homeRanks = [0, 1, 6, 7];
const sideNames = ["White", "Black"];

let menu = 0;
let statusInterface = 0;
let hud = 0;
let state = "";
let page = "menu";
let splash = 0;
let boardView = 0;
let boardGeneration = null;
let savedBoard = "";
let resolutionIndex = -1;
let frameRateIndex = -1;
const actions = [];
const boardClicks = [];
let boardDomain;
let squares = [];
let pieces = [];
let selected = null;
let viewSide = 0;
let turn = 0;
let castlingRights = 15;
let enPassant = -1;
let promotions = 0;
let gameOver = false;

function squareAt(x, z) {
    const file = Math.floor((x + boardHalfWidth) / squareSize);
    const rank = Math.floor((boardHalfWidth - z) / squareSize);
    return file >= 0 && file < 8 && rank >= 0 && rank < 8 ? rank * 8 + file : -1;
}

function place(piece, square, height = pieceHeight) {
    if (square >= 0) {
        api.component_set_number(boardDomain, piece.id, transform, "translationX", (square % 8 - 3.5) * squareSize);
        api.component_set_number(boardDomain, piece.id, transform, "translationZ", (3.5 - (square >> 3)) * squareSize);
    }
    api.component_set_number(boardDomain, piece.id, transform, "translationY", square >= 0 ? height : -2);
}

function promote(piece) {
    const home = "abcdefgh"[piece.home % 8] + ((piece.home >> 3) + 1);
    api.scene_play_animation(boardDomain, piece.id, "promote-" + home);
    piece.type = "queen";
    promotions |= piece.promotionFlag;
}

function initializeBoard() {
    boardDomain = api.domain_find("board");
    const loading = Boolean(api.session_active_save());
    const recorded = loading && Boolean(api.persistence_has(saveScope, "view-side"));
    const get = key => Number(api.persistence_get_integer(saveScope, key));
    viewSide = recorded ? get("view-side") : loading ? 0 : Number(Math.random() >= 0.5);
    turn = recorded ? get("turn") : 0;
    castlingRights = recorded ? get("castling-rights") : 15;
    enPassant = recorded ? get("en-passant") : -1;
    promotions = recorded ? get("promotions") : 0;
    squares = Array(64).fill(null);
    pieces = [];
    selected = null;
    for (const rank of homeRanks) {
        for (let file = 0; file < 8; file++) {
            const pawn = rank === 1 || rank === 6;
            const home = rank * 8 + file;
            const side = Number(rank >= 6);
            const id = pieces.length + 2;
            const getPosition = key => api.component_get_number(boardDomain, id, transform, key);
            const square = !recorded ? home : getPosition("translationY") < 0 ? -1
                : squareAt(getPosition("translationX"), getPosition("translationZ"));
            const promotionFlag = pawn ? 1 << (side * 8 + file) : 0;
            const piece = { id, home, square, side, promotionFlag, type: pawn ? "pawn" : backRank[file] };
            pieces.push(piece);
            api.component_set_text(boardDomain, id, transform, "authority", "gameplay");
            place(piece, square);
            if (square >= 0) {
                squares[square] = piece;
                if (promotions & promotionFlag) promote(piece);
            }
        }
    }
    updateBoardStatus();
}

function clearPath(from, to) {
    const fileStep = Math.sign(to % 8 - from % 8);
    const rankStep = Math.sign((to >> 3) - (from >> 3));
    const step = fileStep + rankStep * 8;
    for (let square = from + step; square !== to; square += step) {
        if (squares[square]) return false;
    }
    return true;
}

function pieceReaches(piece, from, to) {
    if (from === to) return false;
    const fileDelta = Math.abs(to % 8 - from % 8);
    const rankDelta = (to >> 3) - (from >> 3);
    const distance = Math.abs(rankDelta);
    switch (piece.type) {
        case "pawn": return fileDelta === 1 && rankDelta === (piece.side === 0 ? 1 : -1);
        case "knight": return fileDelta * distance === 2;
        case "king": return fileDelta <= 1 && distance <= 1;
        case "bishop": return fileDelta === distance && clearPath(from, to);
        case "rook": return (fileDelta === 0 || distance === 0) && clearPath(from, to);
        case "queen": return (fileDelta === distance || fileDelta === 0 || distance === 0) && clearPath(from, to);
    }
    return false;
}

function attacked(square, bySide) {
    return squares.some((piece, from) => piece && piece.side === bySide && pieceReaches(piece, from, square));
}

function inCheck(side) {
    const king = squares.findIndex(piece => piece && piece.side === side && piece.type === "king");
    return king >= 0 && attacked(king, 1 - side);
}

function legalMove(piece, to) {
    const from = piece.square;
    const target = squares[to];
    if (to < 0 || from === to || target?.side === piece.side || target?.type === "king") return null;

    const move = { capture: target ? to : -1, rookFrom: -1, rookTo: -1, enPassant: -1 };
    if (piece.type === "pawn") {
        const step = piece.side === 0 ? 8 : -8;
        if (pieceReaches(piece, from, to) && (target || to === enPassant)) {
            if (!target) move.capture = to - step;
        } else if (target || to !== from + step) {
            if (target || (from >> 3) !== (piece.side === 0 ? 1 : 6) ||
                to !== from + 2 * step || squares[from + step]) return null;
            move.enPassant = from + step;
        }
    } else if (piece.type === "king" && (from >> 3) === (to >> 3) && Math.abs(to - from) === 2) {
        const direction = Math.sign(to - from);
        const flag = 1 << (piece.side * 2 + (direction === 1 ? 1 : 0));
        const rookFrom = (from >> 3) * 8 + (direction === 1 ? 7 : 0);
        const rook = squares[rookFrom];
        if (!(castlingRights & flag) || from !== piece.home || to !== piece.home + direction * 2 ||
            target || rook?.side !== piece.side || rook?.type !== "rook" ||
            !clearPath(from, rookFrom) || inCheck(piece.side)) return null;
        move.rookFrom = rookFrom;
        move.rookTo = from + direction;
        squares[from] = null;
        const throughCheck = attacked(move.rookTo, 1 - piece.side);
        squares[from] = piece;
        if (throughCheck) return null;
    } else if (!pieceReaches(piece, from, to)) return null;

    const captured = squares[move.capture];
    const rook = squares[move.rookFrom];
    squares[from] = null;
    if (captured) squares[move.capture] = null;
    if (rook) {
        squares[move.rookFrom] = null;
        squares[move.rookTo] = rook;
    }
    squares[to] = piece;
    const leavesKingInCheck = inCheck(piece.side);
    squares[to] = null;
    squares[from] = piece;
    if (captured) squares[move.capture] = captured;
    if (rook) {
        squares[move.rookFrom] = rook;
        squares[move.rookTo] = null;
    }
    return leavesKingInCheck ? null : move;
}

function clearCastlingRights(piece) {
    const firstBit = piece.side * 2;
    if (piece.type === "king") castlingRights &= ~(3 << firstBit);
    if (piece.type === "rook") castlingRights &= ~(1 << (firstBit + Number(piece.home % 8 === 7)));
}

function playSound(index) {
    const sound = api.audio_source(api.domain_find("menu"), index);
    api.audio_play(sound);
}

function clearSelection() {
    if (!selected) return;
    place(selected, selected.square);
    selected = null;
}

function movePiece(piece, to, move) {
    if (move.capture >= 0) {
        const captured = squares[move.capture];
        clearCastlingRights(captured);
        place(captured, -1);
        captured.square = -1;
        squares[move.capture] = null;
    }
    if (move.rookFrom >= 0) {
        const rook = squares[move.rookFrom];
        squares[move.rookFrom] = null;
        squares[move.rookTo] = rook;
        rook.square = move.rookTo;
        place(rook, rook.square);
    }
    clearCastlingRights(piece);
    squares[piece.square] = null;
    squares[to] = piece;
    piece.square = to;
    place(piece, to);
    if (piece.type === "pawn" && ((to >> 3) === 0 || (to >> 3) === 7)) promote(piece);
    enPassant = move.enPassant;
    selected = null;
    turn = 1 - turn;
    updateBoardStatus();
    playSound(2);
}

function updateBoardStatus() {
    gameOver = !pieces.some(piece => piece.square >= 0 && piece.side === turn &&
        squares.some((_, square) => legalMove(piece, square)));
    const check = inCheck(turn);
    const status = gameOver ? check ? sideNames[1 - turn] + " wins by checkmate" : "Stalemate"
        : sideNames[turn] + " to move" + (check ? " · Check" : "");
    api.ui_set_text(hud, "You are " + sideNames[viewSide] + "  ·  " + status);
}

function clickBoard(x, y) {
    if (gameOver) return;
    const hit = api.cutscene_pick_scene(boardView, "scene", x, y);
    if (!hit.found) {
        clearSelection();
        return;
    }
    const piece = pieces[Number(hit.entity) - 2];
    if (piece?.side === turn) {
        if (selected === piece) clearSelection();
        else {
            clearSelection();
            selected = piece;
            place(selected, selected.square, pieceHeight + liftHeight);
            playSound(1);
        }
        return;
    }
    if (selected) {
        const to = piece ? piece.square : squareAt(hit.x, hit.z);
        const move = legalMove(selected, to);
        if (move) movePiece(selected, to, move);
    }
}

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

function refreshSaves() {
    savedBoard = "";
    let storageAvailable = false;
    try {
        const count = api.session_save_count(saveScope, "");
        storageAvailable = true;
        if (count > 0) {
            savedBoard = api.session_save_at(saveScope, "", 0);
        }
    } catch (error) {
        if (!String(error).includes("Storage destination 'saves' is not registered")) {
            notice(String(error));
        }
    }
    enabled("save-game", state === "paused" && storageAvailable);
    enabled("load-game", Boolean(savedBoard));
}

function showPage(next) {
    page = next;
    for (const name of ["menu", "options", "load"]) {
        visible(name + "-page", name === next);
    }
    const firstControl = next === "options" ? "resolution"
        : next === "load" ? "restore"
        : state === "paused" ? "resume" : "new-game";
    api.ui_focus(control(firstControl));
}

function updateSession(next) {
    state = next;
    const inMenu = next === "mainMenu";
    const paused = next === "paused";

    if (inMenu) {
        boardView = 0;
        boardGeneration = null;
    }
    if (!inMenu && !paused) {
        api.ui_focus(0);
    }
    api.ui_interface_set_visible(menu, Number(inMenu || paused));
    api.ui_interface_set_visible(statusInterface, Number(next === "active"));
    if (inMenu || paused) {
        visible("backdrop", inMenu);
        visible("paused-label", paused);
        visible("resume", paused);
        notice("");
        refreshSaves();
        showPage("menu");
    }
}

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
    api.ui_set_value(control("volume"), Math.round(100 * Number(requested("audio.masterVolume"))));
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
        case "resume": api.session_resume(); break;
        case "save-game":
            for (const [key, value] of [["view-side", viewSide], ["turn", turn], ["castling-rights", castlingRights],
                ["en-passant", enPassant], ["promotions", promotions]]) {
                api.persistence_set_integer(saveScope, key, value);
            }
            api.session_save_game(saveScope, "chessboard", "Chessboard");
            refreshSaves();
            notice("Chessboard saved.");
            break;
        case "load-game":
            if (savedBoard) {
                notice("");
                showPage("load");
            }
            break;
        case "restore":
            if (savedBoard) {
                api.session_load_game(saveScope, savedBoard);
            }
            break;
        case "options": openOptions(); break;
        case "apply": applyOptions(); break;
        case "back":
        case "cancel-load":
            notice("");
            showPage("menu");
            break;
        case "escape":
            if (state === "active") {
                clearSelection();
                api.session_pause();
            }
            else if (page !== "menu") handle("back");
            else if (state === "paused") api.session_resume();
            break;
    }
}

function on_init() {
    menu = api.ui_find_interface("chess-menu");
    statusInterface = api.ui_find_interface("chess-status");
    hud = api.ui_interface_find(statusInterface, "status-text");
    splash = api.cutscene_start("content://@cutscene:startup", "menu");
    api.event_on("cutscene_event", event => {
        if (Number(event.handle) === Number(boardView) && event.kind === 4) actions.push("view-failed");
    });
    api.event_on("input_action", event => {
        if (state === "active" && event.action === "board-click" && Number(event.owner) === 0 && event.pressed) {
            boardClicks.push([event.x, event.y]);
        }
    });
    api.event_on("ui_event", event => {
        if (splash || Number(event.interface) !== Number(menu)) return;
        const id = event.control_id;
        if (event.kind === "activated") actions.push(id);
        if (event.kind === "dropdownSelectionChanged") {
            if (id === "resolution") resolutionIndex = Number(event.item_id) - 1;
            if (id === "frame-rate") frameRateIndex = Number(event.item_id) - 1;
        }
    });
}

function on_update() {
    if (splash) {
        if (Number(api.cutscene_state(splash)) < 2) return;
        api.cutscene_destroy(splash);
        splash = 0;
    }
    const next = api.session_state();
    if (next !== state) updateSession(next);
    const pausePressed = api.input_action_pressed("pause-menu");
    if (pausePressed) actions.push("escape");
    const clicks = boardClicks.splice(0);
    if (next === "active") {
        const generation = api.session_generation();
        if (generation !== boardGeneration) {
            boardGeneration = generation;
            try {
                initializeBoard();
                const view = viewSide === 0 ? "board-view" : "board-view-black";
                boardView = api.cutscene_start("content://@cutscene:" + view, "board");
            } catch (error) {
                api.session_pause();
                updateSession("paused");
                notice(String(error));
            }
        } else if (!pausePressed && boardView) {
            for (const [x, y] of clicks) {
                try {
                    clickBoard(x, y);
                } catch (error) {
                    api.ui_set_text(hud, String(error));
                }
            }
        }
    }
    for (const id of actions.splice(0)) {
        try {
            if (id === "view-failed") throw new Error("The chessboard display could not be started.");
            handle(id);
        } catch (error) {
            notice(String(error));
        }
    }
}
