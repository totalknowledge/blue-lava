# Causal Horizon

Causal Horizon is a 2D arcade shooter set in a rock field that circles a collapsing star, the Well. You fly a small dart, shoot the rocks apart, and keep yourself out of the Well. Everything falls toward the Well: the rocks, your ship, every shot you fire and the saucers' bullets, so shots curve and trick shots around the star are part of the game. The game, its art and its sounds are original to Blue Lava.

## Run and package

Run these commands from the Blue Lava checkout with `bluelavacli` on your path.

```sh
bluelavacli run examples/causal-horizon/
bluelavacli build examples/causal-horizon/
./examples/causal-horizon/bundle/causal-horizon
```

The leaderboard is kept in the Player’s default save store for this game. On Linux that is `${XDG_DATA_HOME:-$HOME/.local/share}/bluelava/causal-horizon/saves`. Pass `--save-store saves=PATH` to use a different store.

## How to play

- Large rocks split into two medium rocks, and medium rocks split into two small ones. They score 20, 50 and 100 points.
- **The Well.** Its gravity pulls on everything, and it grows stronger each wave. A rock that falls in is lost and scores nothing. The Well also grows bigger and heavier with each rock it swallows, so slow play makes the field more dangerous. Flying into the Well destroys your ship.
- **Pulse.** The pulse sends out a shockwave that pushes nearby rocks away from your ship. It takes six seconds to recharge. The HUD shows its charge.
- **Multiplier.** Each hit within 1.6 seconds of the previous one raises the score multiplier, up to ×5. A lost ship resets it.
- **Endless waves.** Wave 1 has three large rocks, and each wave after it has two more. When the field is full, the rest of a wave's rocks drift in as earlier ones are destroyed.
- **Saucers.** From wave 5 a saucer joins the wave, and every fifth wave adds another: one at wave 5, two at wave 10, and so on. Saucers wander the field, steer clear of the Well and fire bullets in random directions. The bullets fall toward the Well like your shots. A saucer scores 500 points, and a wave ends only when its rocks and saucers are all gone.
- The edges of the field wrap around. You start with three ships, earn another every 10,000 points, and blink while you are briefly safe after a respawn.
- When the last ship is lost, **The Horizon wins**. Enter three initials, then the score is saved on the leaderboard.

## Controls

| Action | Keyboard | Controller |
| --- | --- | --- |
| Turn | A and D, or Left and Right | Left stick |
| Thrust | W or Up | Right trigger |
| Fire (hold to keep firing) | Space | A (south button) |
| Pulse | Left Shift or E | X (west button) |
| Pause menu | Escape | Start |
| Change the current initial | A and D, or Left and Right | Left stick |
| Previous initial | W or Up | Right trigger or D-pad up |
| Next initial, or save the last one | Space or Enter | A (south button) |
| Move between the initials and **Save** | Up and Down, or Tab | D-pad up and down |
| Save initials | Left Shift or E | X (west button) |

Click a letter to cycle it, or click **Save**. The menus work with the mouse, the keyboard and the controller. **Leaderboard** on the main menu opens a separate screen that lists the saved initials and scores.

## Project layout

Everything is under `project/game/`.

| Path | Contents |
| --- | --- |
| `manifest.json` | The menu and field domains, the session, the leaderboard save and the startup interface. |
| `prefab/field.json` | The playfield: the Well, the ship, and the pools of shots, rocks, saucers, saucer bullets and spark emitters that `field.js` reuses. |
| `prefab/backdrop.json` | The rocks that circle the Well behind the main menu. |
| `scene/world.x3d` | The orthographic camera over a 32 × 18 unit field, the background and the star field. |
| `scene/` | The ship, flame, rocks, shot, saucer, saucer bullet, Well, accretion arcs and pulse ring, each drawn with flat X3D 2D geometry. |
| `script/field.js` | All gameplay: steering, gravity, wrapping, collisions, splitting, the pulse, waves, saucers, the HUD and initials after a game ends. |
| `script/backdrop.js` | The rocks' fixed orbits behind the main menu. |
| `script/game.js` | The main menu, pause menu, leaderboard and HUD visibility. |
| `ui/causal-horizon.json` | The HUD and menus, laid out at 1280 × 720 and scaled to the window height. |
| `asset/ui-skins.svg` | The button and focus skins. |
| `asset/board-backdrop.png` | The dark fill behind the leaderboard screen. |
| `audio/` | Synthesized sound effects for shots, shattering, the pulse, the Well, saucers and a lost ship. |
| `input/causal-horizon.json` | Input actions and contexts. |

The game is fully 2D. The scene is drawn through an `OrthoViewpoint` that looks down on the XY plane, and every object is a flat X3D 2D shape with an emissive material that the scene does not light. Gameplay sets each object's position, rotation about Z and scale through `bluelava.scene.transform`. Explosion sparks are camera-facing `bluelava.scene.particles` quads that fade from pink to orange.

## License

Code, art and sounds © 2026 Bryan Patrick Coleman, MIT License.
