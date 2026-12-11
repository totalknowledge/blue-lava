// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

function createBoard(api, rules, domain) {
    const transform = "bluelava.scene.transform";
    const squareSize = 0.05;
    const boardHalfWidth = 4 * squareSize;
    const pieceHeight = 0.0192;
    const liftHeight = 0.024;
    const entityByHome = new Map(rules.pieceHomes.map((home, index) => [home, index + 2]));
    let selectedSquare = -1;

    function squareAt(x, z) {
        const file = Math.floor((x + boardHalfWidth) / squareSize);
        const rank = Math.floor((boardHalfWidth - z) / squareSize);
        return file >= 0 && file < 8 && rank >= 0 && rank < 8 ? rank * 8 + file : -1;
    }

    function place(home, square, height = pieceHeight) {
        const entity = entityByHome.get(home);
        if (square >= 0) {
            api.component_set_number(domain, entity, transform, "translationX", (square % 8 - 3.5) * squareSize);
            api.component_set_number(domain, entity, transform, "translationZ", (3.5 - (square >> 3)) * squareSize);
        }
        api.component_set_number(domain, entity, transform, "translationY", square >= 0 ? height : -2);
    }

    function promote(home) {
        const name = "abcdefgh"[home % 8] + ((home >> 3) + 1);
        api.scene_play_animation(domain, entityByHome.get(home), "promote-" + name);
    }

    function restoredPlacements() {
        return rules.pieceHomes.map(home => {
            const entity = entityByHome.get(home);
            const coordinate = axis => api.component_get_number(domain, entity, transform, "translation" + axis);
            return coordinate("Y") < 0 ? -1 : squareAt(coordinate("X"), coordinate("Z"));
        });
    }

    function synchronize(position) {
        selectedSquare = -1;
        const squareByHome = new Map();
        for (const [square, piece] of position.cells.entries()) {
            if (piece) squareByHome.set(rules.pieceHome(piece), square);
        }
        const promotions = rules.promotions(position);
        for (const [home, entity] of entityByHome) {
            api.component_set_text(domain, entity, transform, "authority", "gameplay");
            const square = squareByHome.get(home) ?? -1;
            place(home, square);
            if (promotions & rules.promotionFlag(home)) promote(home);
        }
    }

    function clearSelection(position) {
        if (selectedSquare < 0) return;
        place(rules.pieceHome(position.cells[selectedSquare]), selectedSquare);
        selectedSquare = -1;
    }

    function choose(position, square) {
        const piece = square >= 0 && square < 64 ? position.cells[square] : 0;
        if (piece && rules.pieceSide(piece) === position.turn) {
            const wasSelected = selectedSquare === square;
            clearSelection(position);
            if (wasSelected) return null;
            selectedSquare = square;
            place(rules.pieceHome(piece), square, pieceHeight + liftHeight);
            return { selected: true };
        }
        return selectedSquare >= 0 && square >= 0 ? { from: selectedSquare, to: square } : null;
    }

    function interaction(position, view, x, y) {
        const hit = api.cutscene_pick_scene(view, "scene", x, y);
        if (!hit.found) {
            clearSelection(position);
            return null;
        }
        const home = rules.pieceHomes[Number(hit.entity) - 2];
        const square = home === undefined ? squareAt(hit.x, hit.z)
            : position.cells.findIndex(piece => piece && rules.pieceHome(piece) === home);
        return square < 0 ? null : choose(position, square);
    }

    function presentMove(position, change) {
        const { move, captured, rookTo, piece } = change;
        if (captured) place(rules.pieceHome(captured), -1);
        if (rookTo >= 0) place(rules.pieceHome(position.cells[rookTo]), rookTo);
        const home = rules.pieceHome(piece);
        place(home, move.to);
        if (position.cells[move.to] !== piece) promote(home);
        selectedSquare = -1;
    }

    return { restoredPlacements, synchronize, clearSelection, interaction, choose, presentMove };
}
