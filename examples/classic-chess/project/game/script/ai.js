// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

const pieceValues = [0, 100, 320, 330, 500, 900, 0];
const mateScore = 100000;
const nodesPerSlice = 128;
const difficulties = [
    { name: "Tim", elo: 800, depth: 1, nodeBudget: 2000 },
    { name: "Bob", elo: 1100, depth: 2, nodeBudget: 6000 },
    { name: "John", elo: 1400, depth: 3, nodeBudget: 18000 },
    { name: "Lucy", elo: 1600, depth: 4, nodeBudget: 42000 },
    { name: "Francis", elo: 1800, depth: 5, nodeBudget: 75000 },
    { name: "Clara", elo: 2000, depth: 6, nodeBudget: 110000 },
    { name: "Victor", elo: 2200, depth: 7, nodeBudget: 160000 },
    { name: "Alice", elo: 2400, depth: 8, nodeBudget: 225000 }
];

function positionBonus(type, side, square) {
    const file = square % 8;
    const rank = side === 0 ? square >> 3 : 7 - (square >> 3);
    const centre = 3.5 - Math.max(Math.abs(file - 3.5), Math.abs(rank - 3.5));
    switch (type) {
        case 1: return rank * 6 + (file >= 2 && file <= 5 ? rank * 3 : 0);
        case 2: return centre * 10;
        case 3: return centre * 6;
        case 4: return rank === 6 ? 15 : 0;
        case 5: return centre * 3;
        case 6: return rank === 0 && (file <= 2 || file >= 6) ? 20 : -rank * 8;
    }
    return 0;
}

// Scores the position from the point of view of the side to move.
function evaluate(rules, cells, side) {
    let score = 0;
    for (let square = 0; square < 64; square++) {
        const cell = cells[square];
        if (!cell) continue;
        const type = rules.pieceType(cell);
        const color = rules.pieceSide(cell);
        const value = pieceValues[type] + positionBonus(type, color, square);
        score += color === side ? value : -value;
    }
    return score;
}

function orderMoves(rules, moves, cells) {
    return moves.sort((a, b) => (b.capture ? pieceValues[b.capture] * 10 - pieceValues[rules.pieceType(cells[b.from])] : 0) -
        (a.capture ? pieceValues[a.capture] * 10 - pieceValues[rules.pieceType(cells[a.from])] : 0));
}

function* quiescence(rules, board, budget, alpha, beta, depth, ply) {
    if (budget.remaining === 0) return null;
    if (--budget.remaining % nodesPerSlice === 0) yield;

    const inCheck = rules.inCheck(board);
    const drawn = rules.drawReason(board, false);
    if (!inCheck) {
        if (drawn || !rules.hasLegalMove(board)) return 0;
        const standing = evaluate(rules, board.cells, board.turn);
        if (standing >= beta) return standing;
        alpha = Math.max(alpha, standing);
        if (depth <= 0) return alpha;
    }

    const moves = orderMoves(rules, rules.candidateMoves(board, !inCheck), board.cells);
    let legal = false;
    for (const move of moves) {
        const undo = rules.tryMove(board, move);
        if (!undo) continue;
        if (drawn) {
            rules.unmakeMove(board, undo);
            return 0;
        }
        legal = true;
        const response = yield* quiescence(rules, board, budget, -beta, -alpha, depth - 1, ply + 1);
        rules.unmakeMove(board, undo);
        if (response === null) return null;
        alpha = Math.max(alpha, -response);
        if (alpha >= beta) break;
    }
    return inCheck && !legal ? -mateScore + ply : alpha;
}

function* search(rules, board, budget, depth, alpha, beta, ply) {
    if (depth <= 0) return yield* quiescence(rules, board, budget, alpha, beta, 4, ply);
    if (budget.remaining === 0) return null;
    if (--budget.remaining % nodesPerSlice === 0) yield;

    const moves = orderMoves(rules, rules.candidateMoves(board), board.cells);
    const drawn = rules.drawReason(board, false);
    let legal = false;
    for (const move of moves) {
        const undo = rules.tryMove(board, move);
        if (!undo) continue;
        if (drawn) {
            rules.unmakeMove(board, undo);
            return 0;
        }
        legal = true;
        const response = yield* search(rules, board, budget, depth - 1, -beta, -alpha, ply + 1);
        rules.unmakeMove(board, undo);
        if (response === null) return null;
        alpha = Math.max(alpha, -response);
        if (alpha >= beta) break;
    }
    return legal ? alpha : rules.inCheck(board) ? -mateScore + ply : 0;
}

function* searchPosition(rules, board, difficulty) {
    const rootMoves = orderMoves(rules, rules.candidateMoves(board), board.cells).filter(move => {
        const undo = rules.tryMove(board, move);
        if (!undo) return false;
        rules.unmakeMove(board, undo);
        return true;
    });
    if (rootMoves.length === 0 || rules.drawReason(board)) return null;

    const budget = { remaining: difficulty.nodeBudget };
    let best = rootMoves[0];
    deepening:
    for (let depth = 1; depth <= difficulty.depth; depth++) {
        let bestScore = -Infinity;
        let bestMove = best;
        for (const move of rootMoves) {
            const undo = rules.tryMove(board, move);
            const response = yield* search(rules, board, budget, depth - 1, -Infinity, -bestScore, 1);
            rules.unmakeMove(board, undo);
            if (response === null) break deepening;
            if (-response > bestScore) {
                bestScore = -response;
                bestMove = move;
            }
        }
        best = bestMove;
        if (bestScore >= mateScore - depth) break;
        rootMoves.splice(rootMoves.indexOf(best), 1);
        rootMoves.unshift(best);
    }
    return { from: best.from, to: best.to };
}

function chooseComputerMove(rules, position, difficulty) {
    return searchPosition(rules, rules.copyPosition(position), difficulty);
}
