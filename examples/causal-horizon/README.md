# Causal Horizon

Causal Horizon is a 2D arcade shooter set in a rock field that circles a collapsing star, the Well. You fly a small dart, shoot the rocks apart, and keep yourself out of the Well. Everything falls toward the Well: the rocks, your ship, every shot you fire and the saucers' bullets, so shots curve and trick shots around the star are part of the game. The game, its art and its sounds are original to Blue Lava.

## Run and package

Run these commands from the Blue Lava checkout with `bluelavacli` on your path.

```sh
bluelavacli run examples/causal-horizon/
bluelavacli build examples/causal-horizon/
./examples/causal-horizon/bundle/causal-horizon
```

## How to play

- Large rocks split into two medium rocks, and medium rocks split into two small ones. They score 20, 50 and 100 points.
- **The Well.** Its gravity pulls on everything, and it grows stronger each wave. A rock that falls in is lost and scores nothing. The Well also grows bigger and heavier with each rock it swallows, so slow play makes the field more dangerous. Flying into the Well destroys your ship.
- **Pulse.** The pulse sends out a shockwave that pushes nearby rocks away from your ship. It takes six seconds to recharge. The HUD shows its charge.
- **Multiplier.** Each hit within 1.6 seconds of the previous one raises the score multiplier, up to ×5. A lost ship resets it.
- **Endless waves.** Wave 1 has three large rocks, and each wave after it has two more. When the field is full, the rest of a wave's rocks drift in as earlier ones are destroyed.
- **Saucers.** From wave 5 a saucer joins the wave, and every fifth wave adds another: one at wave 5, two at wave 10, and so on. Saucers wander the field, steer clear of the Well and fire bullets in random directions. The bullets fall toward the Well like your shots. A saucer scores 500 points, and a wave ends only when its rocks and saucers are all gone.
- The edges of the field wrap around. You start with three ships, earn another every 10,000 points, and blink while you are briefly safe after a respawn.

## Controls

| Action | Keyboard | Controller |
| --- | --- | --- |
| Turn | A and D, or Left and Right | Left stick |
| Thrust | W or Up | Right trigger |
| Fire (hold to keep firing) | Space | A (south button) |
| Pulse | Left Shift or E | X (west button) |
| Pause menu | Escape | Start |

The menus work with the mouse, the keyboard and the controller.

## Project layout

Everything is under `project/game/`.

| Path | Contents |
| --- | --- |
| `manifest.json` | The menu and field domains, the session and the startup interface. |
| `prefab/field.json` | The playfield: the Well, the ship, and the pools of shots, rocks, saucers, saucer bullets and spark emitters that `field.js` reuses. |
| `prefab/backdrop.json` | The rocks that circle the Well behind the main menu. |
| `scene/world.x3d` | The orthographic camera over a 32 × 18 unit field, the background and the star field. |
| `scene/` | The ship, flame, rocks, shot, saucer, saucer bullet, Well, accretion arcs and pulse ring, each drawn with flat X3D 2D geometry. |
| `script/field.js` | All gameplay: steering, gravity, wrapping, collisions, splitting, the pulse, waves, saucers and the HUD. |
| `script/backdrop.js` | The rocks' fixed orbits behind the main menu. |
| `script/game.js` | The main menu, pause menu and HUD visibility. |
| `ui/causal-horizon.json` | The HUD and menus, laid out at 1280 × 720 and scaled to the window height. |
| `asset/ui-skins.svg` | The button and focus skins. |
| `audio/` | Synthesized sound effects for shots, shattering, the pulse, the Well, saucers and a lost ship. |
| `input/causal-horizon.json` | Input actions and contexts. |

The game is fully 2D. The scene is drawn through an `OrthoViewpoint` that looks down on the XY plane, and every object is a flat X3D 2D shape with an emissive material that the scene does not light. Gameplay sets each object's position, rotation about Z and scale through `bluelava.scene.transform`. Explosion sparks are camera-facing `bluelava.scene.particles` quads that fade from pink to orange.

## License

Code, art and sounds © 2026 Bryan Patrick Coleman, MIT License.
