# Starter Kit: 3D Platformer

This is a Blue Lava port of Kenney's [Starter Kit: 3D Platformer](https://github.com/KenneyNL/Starter-Kit-3D-Platformer), revision `3fa8a04b1c01ab23db43123d4ce814a34c3fc7f0`. It is laid out like any other developer's content project. It has no build files and no native code. All of its gameplay is in JavaScript run by the Player.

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

Add `--continue-game` to restore the latest saved game at launch, or use
`--load-save platformer=platformer` to select this example's save explicitly.
Both flags also work with the packaged Player.

## Controls

| Action | Keyboard | Controller |
| --- | --- | --- |
| Move | W A S D | Left stick |
| Jump, double jump | Space | B (east button) |
| Orbit the camera | Arrow keys, or drag with the right mouse button held | Right stick |
| Zoom | Numpad + and −, or the mouse wheel | Right and left triggers |
| Pause menu | Escape | Start |

The keyboard and controller bindings are the ones in the original `project.godot`. The mouse wheel and right-button drag are Blue Lava additions. The menus work with the mouse, the keyboard (the Up and Down arrows or Tab to move, Enter to choose) and the controller.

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
| `scene/models/` | The original glTF models and their textures. Also `particle.gltf`, a quad that draws the original `particle.png` for the coin stars. |
| `scene/collision/` | Platform collision meshes. |
| `script/` | One script per original object: `player`, `view`, `coin`, `brick`, `cloud` and `platform-falling`. Also `game` for the HUD and menus, and `backdrop` for the orbiting menu camera. |
| `ui/platformer.json` | The HUD and menu layout, laid out at 1280 × 720 and scaled to the window height. |
| `asset/ui-skins.svg` | The button, field and focus skins for every control state. |
| `asset/ui-indicators.svg` | The checkbox and slider skins, each drawn on one 32 × 32 artboard. |
| `asset/icon.png` | A transparent render of the original character for the window decoration. |
| `asset/menu-logo.png` | The original menu artwork. |
| `font/` | The Lilita One font. |
| `input/platformer.json` | Input actions and contexts. |

The dust trail, coin stars and brick debris use `bluelava.scene.particles` emitters with the original `GPUParticles3D` and `ParticleProcessMaterial` settings: amounts, rates, lifetimes, emission shapes, directions, spreads, speeds, gravity, damping, scales, the authored scale curves and the coin's color ramp.

- **Dust.** The trail is on the `Character` entity. `player.js` turns it on while the character runs on the ground faster than the original threshold of 0.75. When the character stops, emission stops and the dust already emitted rises and shrinks over its lifetime.
- **Coin stars.** Each coin emits eight stars a second that slow with the original damping of 0.5. Collecting the coin deactivates it, which stops emission; the stars already emitted keep moving and fading.
- **Brick debris.** The emitter is on the `Brick` entity, in the brick's own coordinates and plane, as the original's `local_coords` and `disable_z` place it. `brick.js` restarts it when the brick breaks, as the original's `particles.restart()` does, which emits the burst of five pieces with the original 0.1 s preprocess, 1.25 speed scale and 60 Hz simulation step. The pieces outlive the deactivated brick, and the emitter is released once they expire, without the original's one-second timer.

Godot's negative `linear_accel` slows particles along their velocity, so the brick's `-2` to `-1` is expressed as `damping` from 1 to 2, which decelerates along the velocity in the same way. The two differ only once a particle's speed reaches zero. The brick's color ramp is not applied, because the original's `colormap` material ignores vertex color. The coin's ramp is applied with the original values, which Godot multiplies without an sRGB conversion.

The physics world adopts the level scene's imported axes. Physics bodies attached to scene occurrences, such as coins and falling platforms, use the same coordinate convention as their models.

The world uses `bluelava.scene.environment` to display the original equirectangular
panorama. Sound effects choose a pitch from 0.9 to 1.1. The walking animation and
footstep pitch follow the player's movement speed.

## Differences from the original

Blue Lava cannot yet reproduce these parts of the original:

- **Blob shadow.** The character has no blob shadow. Sulfur can project a decal; this sample does not attach one.
- **Particle details.** Sulfur samples emission positions and spread directions with its own uniform distributions, which follow the same authored ranges as Godot's but not its random sequence. The coin stars have no proximity fade where they meet other surfaces.
- **Environment.** The panorama uses the original texture. Lighting and post-processing currently differ from the original Godot environment, which also applies ambient tint, SSAO, glow and color adjustments.

## Licenses and credits

- Original game, scripts and scene: © 2023 Kenney, MIT License. The ported scripts keep that notice. Blue Lava port © 2026 Bryan Patrick Coleman, MIT License.
- Models, sprites and sounds: Kenney, [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
- Lilita One: © 2011 Juan Montoreano, SIL Open Font License 1.1.

Both license texts ship with the game content under `project/game/asset/licenses/`.
