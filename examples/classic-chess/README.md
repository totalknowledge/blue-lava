# Classic Chess

Classic Chess opens with a 2.8-second Blue Lava splash and a shared main and pause menu. **New Game** sets up the standard chess position and randomly assigns White or Black to face you. White moves first in local two-player play. Starting another game resets the position and assigns a new side.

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

- **Mouse** or **Tab** and **Enter** operate the menus.
- Click a piece of the side to move to lift it, then click a legal destination to place it. Click it again or click off the board to deselect it. Selection and placement play short wooden taps.
- Moves include captures, castling and en passant. Pawns promote to queens. The board status shows whose turn it is, check, checkmate and stalemate.
- **Escape** opens the pause menu over the board. **Escape** or **Resume** returns to the same session.
- **Save Game** writes the current position, turn, and camera side to the chessboard save slot. **Load Game** opens that slot when it exists.
- **Options** adjusts fullscreen, windowed resolution, vertical synchronization, frame rate, and master volume. **Apply** uses the Player’s settings and preference store.

## Asset credits

- The board and six individual pieces are the v1 GLBs from [Chess Set and Board by 3D Assets](https://3dassets.dev/packs/classic-chess-essentials), released under [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/). The starting-position scene uses the same meshes with a walnut and ivory palette and fixed lighting.
- The piece sounds are original synthesized audio.
- Blue Lava logo and splash artwork © 2026 Bryan Patrick Coleman. The title artwork uses DejaVu Serif lettering.
