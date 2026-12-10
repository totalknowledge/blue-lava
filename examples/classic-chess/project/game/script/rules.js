// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

function createRules() {
    const pawn = 1;
    const knight = 2;
    const bishop = 3;
    const rook = 4;
    const queen = 5;
    const king = 6;
    const backRank = [rook, knight, bishop, queen, king, bishop, knight, rook];
    const pieceHomes = [0, 1, 6, 7].flatMap(rank => Array.from({ length: 8 }, (_, file) => rank * 8 + file));

    function pieceType(piece) {
        return piece & 7;
    }

    function pieceSide(piece) {
        return (piece >> 3) & 1;
    }

    function pieceHome(piece) {
        return piece >> 4;
    }

    function encodePiece(home, type) {
        return (home << 4) | (Number(home >= 48) << 3) | type;
    }

    function promotionFlag(home) {
        const rank = home >> 3;
        if (rank !== 1 && rank !== 6) return 0;
        return 1 << ((rank === 1 ? 0 : 8) + home % 8);
    }

    function createPosition(placements = pieceHomes, {
        turn = 0, castlingRights = 15, enPassant = -1, promotions = 0, halfmoveClock = 0, history = []
    } = {}) {
        const cells = new Uint16Array(64);
        for (const [index, home] of pieceHomes.entries()) {
            const square = placements[index];
            if (square < 0) continue;
            const flag = promotionFlag(home);
            const type = flag ? (promotions & flag ? queen : pawn) : backRank[home % 8];
            cells[square] = encodePiece(home, type);
        }
        const board = { cells, turn, castlingRights, enPassant, halfmoveClock, history: history.slice() };
        if (board.history.length === 0) board.history.push(positionKey(board));
        return board;
    }

    function copyPosition(board) {
        return { ...board, cells: board.cells.slice(), history: board.history.slice() };
    }

    function promotions(board) {
        let flags = 0;
        for (const piece of board.cells) {
            if (pieceType(piece) === queen) flags |= promotionFlag(pieceHome(piece));
        }
        return flags;
    }

    const knightSteps = [[1, 2], [2, 1], [2, -1], [1, -2], [-1, -2], [-2, -1], [-2, 1], [-1, 2]];
    const kingSteps = [[1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0], [-1, -1], [0, -1], [1, -1]];
    const bishopRays = [[1, 1], [1, -1], [-1, 1], [-1, -1]];
    const rookRays = [[1, 0], [-1, 0], [0, 1], [0, -1]];
    const queenRays = bishopRays.concat(rookRays);
    const slidingAttacks = [[bishopRays, bishop], [rookRays, rook]];

    function onBoard(file, rank) {
        return file >= 0 && file < 8 && rank >= 0 && rank < 8;
    }

    function attackedOn(cells, square, bySide) {
        const file = square % 8;
        const rank = square >> 3;
        const enemy = bySide << 3;
        const pawnRank = rank - (bySide === 0 ? 1 : -1);
        for (const df of [-1, 1]) {
            if (onBoard(file + df, pawnRank) && (cells[pawnRank * 8 + file + df] & 15) === (enemy | 1)) return true;
        }
        for (const [df, dr] of knightSteps) {
            if (onBoard(file + df, rank + dr) && (cells[(rank + dr) * 8 + file + df] & 15) === (enemy | 2)) return true;
        }
        for (const [df, dr] of kingSteps) {
            if (onBoard(file + df, rank + dr) && (cells[(rank + dr) * 8 + file + df] & 15) === (enemy | 6)) return true;
        }
        for (const [rays, slider] of slidingAttacks) {
            for (const [df, dr] of rays) {
                for (let f = file + df, r = rank + dr; onBoard(f, r); f += df, r += dr) {
                    const cell = cells[r * 8 + f];
                    if (!cell) continue;
                    if ((cell & 15) === (enemy | slider) || (cell & 15) === (enemy | 5)) return true;
                    break;
                }
            }
        }
        return false;
    }

    function kingSquare(cells, side) {
        return cells.indexOf(encodePiece(side === 0 ? 4 : 60, king));
    }

    function* generateCandidates(board, capturesOnly) {
        const side = board.turn;
        const { cells } = board;
        for (let from = 0; from < 64; from++) {
            const cell = cells[from];
            if (!cell || pieceSide(cell) !== side) continue;
            const type = pieceType(cell);
            const file = from % 8;
            const rank = from >> 3;
            if (type === pawn) {
                const step = side === 0 ? 8 : -8;
                const one = from + step;
                const lastRank = side === 0 ? 7 : 0;
                if (!cells[one] && (!capturesOnly || (one >> 3) === lastRank)) {
                    yield { from, to: one, capture: 0 };
                    const two = one + step;
                    if (!capturesOnly && rank === (side === 0 ? 1 : 6) && !cells[two]) {
                        yield { from, to: two, capture: 0 };
                    }
                }
                for (const df of [-1, 1]) {
                    if (file + df < 0 || file + df > 7) continue;
                    const to = one + df;
                    const target = cells[to];
                    if (target && pieceSide(target) !== side && pieceType(target) !== king) {
                        yield { from, to, capture: pieceType(target) };
                    } else if (!target && to === board.enPassant &&
                        (cells[to - step] & 15) === ((1 - side) << 3 | pawn)) {
                        yield { from, to, capture: pawn };
                    }
                }
            } else if (type === knight || type === king) {
                for (const [df, dr] of type === knight ? knightSteps : kingSteps) {
                    if (!onBoard(file + df, rank + dr)) continue;
                    const to = (rank + dr) * 8 + file + df;
                    const target = cells[to];
                    if (target ? pieceSide(target) !== side && pieceType(target) !== king : !capturesOnly) {
                        yield { from, to, capture: pieceType(target) };
                    }
                }
                if (type === king && !capturesOnly && from === (side === 0 ? 4 : 60)) {
                    for (const kingside of [true, false]) {
                        const flag = 1 << (side * 2 + (kingside ? 1 : 0));
                        const rookFrom = from + (kingside ? 3 : -4);
                        const between = kingside ? [from + 1, from + 2] : [from - 1, from - 2, from - 3];
                        if (!(board.castlingRights & flag) || cells[rookFrom] !== encodePiece(rookFrom, rook) ||
                            between.some(square => cells[square])) continue;
                        const pass = from + (kingside ? 1 : -1);
                        if (attackedOn(cells, from, 1 - side)) continue;
                        cells[from] = 0;
                        const throughCheck = attackedOn(cells, pass, 1 - side);
                        cells[from] = cell;
                        if (throughCheck) continue;
                        yield { from, to: from + (kingside ? 2 : -2), capture: 0 };
                    }
                }
            } else {
                const rays = type === bishop ? bishopRays : type === rook ? rookRays : queenRays;
                for (const [df, dr] of rays) {
                    for (let f = file + df, r = rank + dr; onBoard(f, r); f += df, r += dr) {
                        const to = r * 8 + f;
                        const target = cells[to];
                        if (target ? pieceSide(target) !== side && pieceType(target) !== king : !capturesOnly) {
                            yield { from, to, capture: pieceType(target) };
                        }
                        if (target) break;
                    }
                }
            }
        }
    }

    function candidateMoves(board, capturesOnly = false) {
        return Array.from(generateCandidates(board, capturesOnly));
    }

    const cornerRights = { 0: 1, 7: 2, 56: 4, 63: 8 };

    function inCheck(board, side = board.turn) {
        return attackedOn(board.cells, kingSquare(board.cells, side), 1 - side);
    }

    function makeMove(board, move) {
        const { cells, turn, castlingRights, enPassant, halfmoveClock } = board;
        const piece = cells[move.from];
        const type = pieceType(piece);
        const undo = {
            move, piece, turn, castlingRights, enPassant, halfmoveClock,
            captured: cells[move.to], captureSquare: move.to, rookFrom: -1, rookTo: -1
        };
        if (type === pawn && move.to === enPassant && !cells[move.to]) {
            undo.captureSquare = move.to + (turn === 0 ? -8 : 8);
            undo.captured = cells[undo.captureSquare];
            cells[undo.captureSquare] = 0;
        }
        if (type === king && Math.abs(move.to - move.from) === 2) {
            undo.rookFrom = move.to > move.from ? move.from + 3 : move.from - 4;
            undo.rookTo = (move.from + move.to) >> 1;
            cells[undo.rookTo] = cells[undo.rookFrom];
            cells[undo.rookFrom] = 0;
        }
        const rank = move.to >> 3;
        const promoted = type === pawn && (rank === 0 || rank === 7);
        cells[move.to] = promoted ? encodePiece(pieceHome(piece), queen) : piece;
        cells[move.from] = 0;
        if (type === king) board.castlingRights &= ~(3 << (turn * 2));
        board.castlingRights &= ~((cornerRights[move.from] || 0) | (cornerRights[move.to] || 0));
        board.enPassant = type === pawn && Math.abs(move.to - move.from) === 16 ? (move.from + move.to) >> 1 : -1;
        board.halfmoveClock = type === pawn || undo.captured ? 0 : halfmoveClock + 1;
        board.turn = 1 - turn;
        return undo;
    }

    function unmakeMove(board, undo) {
        const { cells } = board;
        const { move } = undo;
        cells[move.from] = undo.piece;
        cells[move.to] = 0;
        cells[undo.captureSquare] = undo.captured;
        if (undo.rookFrom >= 0) {
            cells[undo.rookFrom] = cells[undo.rookTo];
            cells[undo.rookTo] = 0;
        }
        board.castlingRights = undo.castlingRights;
        board.enPassant = undo.enPassant;
        board.halfmoveClock = undo.halfmoveClock;
        board.turn = undo.turn;
    }

    function tryMove(board, move) {
        const undo = makeMove(board, move);
        if (!inCheck(board, undo.turn)) return undo;
        unmakeMove(board, undo);
        return null;
    }

    function hasLegalMove(board) {
        for (const move of generateCandidates(board, false)) {
            const undo = tryMove(board, move);
            if (!undo) continue;
            unmakeMove(board, undo);
            return true;
        }
        return false;
    }

    function positionKey(board) {
        let enPassant = -1;
        if (board.enPassant >= 0) {
            for (const move of generateCandidates(board, true)) {
                if (move.to !== board.enPassant || pieceType(board.cells[move.from]) !== pawn) continue;
                const undo = tryMove(board, move);
                if (!undo) continue;
                unmakeMove(board, undo);
                enPassant = board.enPassant;
                break;
            }
        }
        let key = "";
        for (const piece of board.cells) key += "0123456789abcdef"[piece & 15];
        return key + ":" + board.turn + ":" + board.castlingRights + ":" + enPassant;
    }

    function playMove(board, from, to) {
        const move = candidateMoves(board).find(move => move.from === from && move.to === to);
        const undo = move && tryMove(board, move);
        if (!undo) return null;
        if (board.halfmoveClock === 0 || undo.castlingRights !== board.castlingRights) board.history.length = 0;
        board.history.push(positionKey(board));
        return undo;
    }

    function insufficientMaterial(board) {
        let knights = 0;
        let bishops = 0;
        let bishopColor = -1;
        for (let square = 0; square < 64; square++) {
            const type = pieceType(board.cells[square]);
            if (!type || type === king) continue;
            if (type === knight) {
                knights++;
                if (knights > 1 || bishops) return false;
            } else if (type === bishop) {
                const color = (square + (square >> 3)) & 1;
                if (knights || (bishops && color !== bishopColor)) return false;
                bishopColor = color;
                bishops++;
            } else return false;
        }
        return true;
    }

    function drawReason(board, includeRepetition = true) {
        if (board.halfmoveClock >= 150) return "seventy-five-move rule";
        if (insufficientMaterial(board)) return "insufficient material";
        if (includeRepetition && board.history.length >= 17) {
            const key = positionKey(board);
            if (board.history.filter(previous => previous === key).length >= 5) return "fivefold repetition";
        }
        return "";
    }

    return { pieceHomes, pieceType, pieceSide, pieceHome, promotionFlag, createPosition, copyPosition, promotions, candidateMoves,
        tryMove, unmakeMove, playMove, inCheck, hasLegalMove, drawReason };
}
