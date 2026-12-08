# Frontier

Survey Cinder Basin after a storm knocks its relay offline. Recover the three field cells, then return them to the relay. Shelter at the center of the survey map recharges your suit. Northern Reaches extends the survey to a freezing second area.

## Run and build

From the Blue Lava checkout, build and add the CLI to your shell if it is not already installed.

```bash
bazel build //cli:bluelavacli //player:bluelava-player-dev //player:bluelava-player
export PATH="$PWD/bazel-bin/cli:$PATH"
bluelavacli run examples/frontier
bluelavacli build examples/frontier
./examples/frontier/bundle/frontier
```

Frontier opens a native Wayland window and uses the Sulfur Vulkan and PipeWire runtime. The development Player cooks and live-updates the source project. The bundle contains the production Player and cooked content.

To keep saves and preferences between launches, pass two separate locations to either Player. The preferences directory must exist. Keep both outside the project build and bundle directories.

```bash
frontier_state="${XDG_DATA_HOME:-$HOME/.local/share}/frontier"
mkdir -p "$frontier_state/preferences"
bluelavacli run examples/frontier \
  --user-config "$frontier_state/preferences" \
  --save-store "saves=$frontier_state/saves"
```

Use the same flags with the bundled executable. Manual saves replace the manual slot. Enabling autosave keeps an independent checkpoint when a cell is recovered or a relay is powered. Continue uses the latest compatible save. Use Load Game to select or delete a slot.

## Controls

| Action | Keyboard | Controller |
| --- | --- | --- |
| Move | WASD | Left stick |
| Pick up a cell or use the relay | E | South face button |
| Rotate the survey map | Q | North face button |
| Pause or resume | Escape | Start |
| Skip a cinematic | Space | East face button |
| Navigate menus | Tab and Enter | D-pad Down and Right |

The mouse can operate the menus and the on-screen Interact and Pause controls. In Options, capture a new Interact binding or restore the authored bindings. Apply commits staged settings. Cancel discards them. Restore Defaults stages the defaults for review.

## Packages

Use Expansions and Mods to inspect packages and change activation. Northern Reaches requires Frontier. Enhanced Weather depends on Northern Reaches and must be authorized on launch with `--allow-mod enhanced-weather`. Its dust fronts limit the map display, drain the suit, and sound a warning at the shelter. Change storm intensity in Gameplay options when the mod is active.

For a development session with both packages, add `--expansion northern-reaches --mod enhanced-weather --allow-mod enhanced-weather` to the run command. Production requires a trusted publisher signature for Northern Reaches. A normal CLI build produces the base game and packages the expansion as unsigned content.

## Project files

`project/game/` holds the base manifest, startup domains, prefabs, UI and input definitions, scripts, and cinematic assets. `project/expansion/northern-reaches/` and `project/mod/enhanced-weather/` use the same package structure. The survey map and HUD use Blue Lava’s declarative UI. The menu vista and real-time relay sequences use Sulfur scenes through the cinematic controller.

The scenes, illustrations, original synthesized score, and signal sounds are MIT-licensed with the example. See the repository’s [MIT license](../../LICENSES/MIT.txt).
