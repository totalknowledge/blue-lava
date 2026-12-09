# Classic Chess

Classic Chess opens with a 2.8-second Blue Lava splash and a shared main and pause menu. **New Game** sets up the standard chess position and randomly assigns you White or Black; the computer plays the other side. White moves first. Starting another game resets the position and assigns a new side. The window opens at 1440 × 900 with a rook icon.

## Run and package

Run these commands from the Blue Lava checkout with `bluelavacli` on your path. The game project uses the standard Blue Lava content layout and packages for offline play.

```sh
bluelavacli run examples/classic-chess/
bluelavacli build examples/classic-chess/
./examples/classic-chess/bundle/classic-chess
```

Pass a writable preferences directory and a separate save directory to keep options and saved games across launches. The development Player and packaged Player accept the same flags.

```sh
chess_state="${XDG_DATA_HOME:-$HOME/.local/share}/classic-chess"
mkdir -p "$chess_state/preferences" "$chess_state/saves"
bluelavacli run examples/classic-chess/ \
  --user-config "$chess_state/preferences" \
  --save-store "saves=$chess_state/saves"
```

## Controls

- **Mouse**, **Tab**, or the **Up** and **Down** arrows with **Enter** operate the menus. **Exit Game** closes Classic Chess.
- On your turn, click one of your pieces to lift it, then click a legal destination to place it. Click it again or click off the board to deselect it. Selection and placement play short wooden taps.
- Moves include captures, castling and en passant. Pawns promote to queens. The board status shows “White’s Turn to Move” on your turn and “Black is Thinking” while the computer picks its move, along with check, checkmate and stalemate.
- **Escape** opens the pause menu over the board. **Escape** or **Resume** returns to the same session.
- **Save Game** writes the current position, turn, and camera side to the chessboard save slot. **Load Game** opens that slot when it exists.
- **Options** adjusts fullscreen, windowed resolution, vertical synchronization, frame rate, and master volume. **Apply** uses the Player’s settings and preference store.

## Asset credits

- The board and six individual pieces are the v1 GLBs from [Chess Set and Board by 3D Assets](https://3dassets.dev/packs/classic-chess-essentials), released under [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/). The starting-position scene uses the same meshes with a walnut and ivory palette and fixed lighting.
- The piece sounds and the rook window icon are original.
- Blue Lava logo and splash artwork © 2026 Bryan Patrick Coleman. The title artwork uses DejaVu Serif lettering.
