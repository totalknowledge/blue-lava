# Starter Kit 3D Platformer

This is a Blue Lava port of Kenney's [Starter Kit 3D Platformer](https://github.com/KenneyNL/Starter-Kit-3D-Platformer), revision `3fa8a04b1c01ab23db43123d4ce814a34c3fc7f0`. It is laid out like any other developer's content project. It has no build files and no native code. All of its gameplay is in JavaScript run by the Player.

A splash screen opens on a main menu, with the level orbiting behind it. **New Game** starts the level from the original `main.tscn`. Collect coins, break bricks from below, and ride falling platforms. Falling off the level restarts it.

## Run and package

Run these commands from the Blue Lava checkout with `bluelavacli` on your path.

```sh
bluelavacli run examples/platformer/
bluelavacli build examples/platformer/
./examples/platformer/bundle/platformer
```

Options, bindings and saved games need a writable preferences database and a save store. The development Player and the packaged Player accept the same flags. Without a save store, **Save Game** reports that no storage is available.

```sh
platformer_state="${XDG_DATA_HOME:-$HOME/.local/share}/blue-lava-platformer"
mkdir -p "$platformer_state/preferences" "$platformer_state/saves"
bluelavacli run examples/platformer/ \
  --user-config "$platformer_state/preferences" \
  --save-store "saves=$platformer_state/saves"
```

## Controls

| Action | Keyboard | Controller |
| --- | --- | --- |
| Move | W A S D | Left stick |
| Jump, double jump | Space | B (east button) |
| Orbit the camera | Arrow keys | Right stick |
| Zoom | Numpad + and − | Right and left triggers |
| Pause menu | Escape | Start |

These bindings are the ones in the original `project.godot`. The menus work with the mouse, the keyboard (Tab and Enter) and the controller.

- **Pause** overlays the paused level. Escape or **Resume** returns to the game.
- **Save Game** and **Load Game** keep one save. A save holds the following:
  - the player's pose and the camera;
  - the coin count;
  - which coins are collected and which bricks are broken;
  - which platforms are falling.
- **Options** covers fullscreen, resolution, vertical sync, frame-rate limit and master volume.
- **Options › Controls** rebinds the keyboard and controller binding of each action. Select a binding, then press the new key or button within five seconds. **Defaults** restores the original bindings.

## Project layout

Everything is under `project/game/`.

| Path | Contents |
| --- | --- |
| `manifest.json` | Domains, the session, persistence and the settings the game declares. |
| `prefab/level.json` | The translated `main.tscn` level. |
| `prefab/backdrop.json` | The menu backdrop. |
| `scene/environment/world.x3d` | The sky, sun and camera rig. |
| `scene/models/` | The original glTF models and their textures. |
| `scene/collision/` | Platform collision meshes. |
| `script/` | One script per original object: `player`, `view`, `coin`, `brick`, `cloud` and `platform-falling`. Also `game` for the HUD and menus, and `backdrop` for the orbiting menu camera. |
| `ui/platformer.json` | The HUD and menu layout. |
| `asset/ui-skins.svg` | The skins for every control state. |
| `font/` | The Lilita One font. |
| `input/platformer.json` | Input actions and contexts. |

The level's scenes and the original models place right along negative X. The game therefore sets `bluelava.physics.level.rightAxis` to `-1`, so that the physics bodies attached to scene occurrences, such as the coins and falling platforms, sit where their models are drawn.

## Differences from the original

Blue Lava cannot yet reproduce these parts of the original:

- **Particles and decals.** There are no particles for the dust trail, coin stars or brick debris, and no blob shadow. Sulfur has no particle emitters or decals; see `external-requests/004-particles-and-projected-decals.md`.
- **Pitch and animation speed.** Sounds play without the random 0.9 to 1.1 pitch, footsteps do not change pitch with speed, and the walk animation plays at a fixed speed. Sulfur supports pitch and clip speed, but Blue Lava's audio and scene scripting do not expose them yet.
- **Sky.** The sky panorama is drawn on an unlit sphere, because there is no equirectangular sky background.
- **HUD.** The coin counter's text shadow is a second label offset by two pixels. The HUD keeps its pixel size when the window is resized: it does not scale with the window as the original's `canvas_items` stretch mode does.
- **Starting from a save.** `--continue-game` and `--load-save` fail with "stop the active cutscene before restoring a checkpoint", because the splash screen is still playing when the Player restores the save. Use **Load Game** instead.

Rendering, shadows, animations and sound were checked through engine state and by building the bundle. They still need to be confirmed visually in a window.

## Licenses and credits

- Original game, scripts and scene: © 2023 Kenney, MIT License. The ported scripts keep that notice. Blue Lava port © 2026 Bryan Patrick Coleman, MIT License.
- Models, sprites and sounds: Kenney, [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
- Lilita One: © 2011 Juan Montoreano, SIL Open Font License 1.1.

Both license texts ship with the game content under `project/game/asset/licenses/`.
