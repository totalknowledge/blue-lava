# Classic Chess

Classic Chess opens with a 2.8-second Blue Lava splash and a shared main and pause menu. **New Game** sets up the standard chess position and randomly assigns you White or Black; the computer plays the other side. White moves first. Starting another game resets the position and assigns a new side. The window opens at 1440 × 900 with a rook icon.

## Run and package

Run these commands from the Blue Lava checkout with `bluelavacli` on your path. The game project uses the standard Blue Lava content layout and packages for offline play.

```sh
bluelavacli run examples/classic-chess/
bluelavacli build examples/classic-chess/
./examples/classic-chess/bundle/classic-chess
```

**Apply** saves Options for the next launch. On Linux, Classic Chess stores them under `${XDG_CONFIG_HOME:-$HOME/.config}/bluelava/classic-chess/preferences`. The development and packaged Players use the same preferences. Pass `--user-config PATH` to use a different Wardrobe database directory.

Saved games are kept under `${XDG_DATA_HOME:-$HOME/.local/share}/bluelava/classic-chess/saves`. Pass `--save-store saves=PATH` to use a different Wardrobe database.

## Controls

- **Mouse**, **Tab**, or the **Up** and **Down** arrows with **Enter** operate the menus. Release an arrow key before pressing it again to move the highlight. **Exit Game** closes Classic Chess.
- During a game, the **mouse wheel** zooms the board. The **Left** arrow rotates it clockwise and the **Right** arrow counterclockwise, up to 45 degrees from the starting view. The **Up** and **Down** arrows tilt the board. Three seconds after the view stops changing, that position is kept with the game. **Tab** shows or hides the rank and file labels.
- On your turn, click one of your pieces to lift it, or type its square, such as `a2`. Click a legal destination or type that square, such as `a3`, to place it. A file can come before or after its rank. Click the piece again or click off the board to deselect it. Selection and placement play short wooden taps.
- Moves include captures, castling and en passant. Pawns promote to queens. The board status shows “White’s Turn to Move” on your turn and “Black is Thinking” while the computer picks its move, along with check, checkmate and stalemate.
- **Escape** opens the pause menu over the board. **Escape** or **Resume** returns to the same session.
- **Save Game** opens a dialog whose name starts as today’s date. Change the name if you want, then save. **Load Game** lists the saved games, newest first.
- **Options → Game Options** lets you choose a computer opponent by name and estimated Elo, from Tim (800) to Alice (2400). Bob (1100) is the default. **Apply** uses the selected difficulty for subsequent searches.
- **Options → Display** adjusts fullscreen, windowed resolution, vertical synchronization, frame rate, and master volume.

## Scripts

- `menu.js` handles menus and settings. `game.js` coordinates gameplay on Blue Lava’s update callback.
- `board.js` presents the position and translates selections into move requests. `rules.js` owns the position and validates moves for both the game and the computer. `ai.js` searches a copy of the position across runtime updates.
- The game automatically draws on stalemate, insufficient material, fivefold repetition, or 75 moves per side without a pawn move or capture. Checkmate takes precedence.

Blue Lava currently loads one entry script per definition. The example loads its helper scripts from the exact game resources granted to each entry script. Package-backed JavaScript imports are a separate engine capability.

## Asset credits

- The board and six individual pieces are the v1 GLBs from [Chess Set and Board by 3D Assets](https://3dassets.dev/packs/classic-chess-essentials), released under [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/). The starting-position scene uses the same meshes with a walnut and ivory palette and fixed lighting.
- The piece sounds and the rook window icon are original.
- Blue Lava logo and splash artwork © 2026 Bryan Patrick Coleman. The title artwork uses DejaVu Serif lettering.
