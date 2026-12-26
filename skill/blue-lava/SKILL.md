---
name: blue-lava
description: Build games, simulations and interactive applications with the Blue Lava engine. Use for Blue Lava projects (project.json, manifests, prefabs, scenes, UI, input), gameplay scripts that call the `bluelava` API, the `bluelavacli` tool, game bundles and packages, native modules, or changes to the Blue Lava D source.
---

# Blue Lava

Blue Lava is a D engine for games and simulations on Linux and Windows x86-64. A game is a folder of JSON definitions, assets and scripts. `bluelavacli` cooks that folder into read-only databases, and the Player runs them. Most games need no D code and no compiler.

This skill describes Blue Lava 0.26.1225. Run `bluelavacli version` to see which version is installed.

## Choose the work

| Task | Read |
| --- | --- |
| Create or edit a game project: manifest, configuration, prefabs, UI, input, assets, bundles, packages | [references/projects.md](references/projects.md) |
| Write gameplay scripts in JavaScript, WebAssembly, Python or Java | [references/scripting.md](references/scripting.md) |
| Change the engine, embed Core in a D program, or write a native module | [references/engine.md](references/engine.md) |

## Work on a game

```bash
bluelavacli new my-game --title "My Game"
bluelavacli validate my-game
bluelavacli run my-game
bluelavacli build my-game
```

1. Edit the files under `my-game/project/`. Never edit `build/` or `bundle/`, which are generated.
2. Run `validate` after each change to a JSON file. It checks the project without writing anything.
3. Run `run --headless --frames 120` to check simulation code without a window. This works only for games that can start without a display. See [Headless runs](references/projects.md#headless-runs).
4. Run `run` to play. Changed scripts, assets and definitions reload while the game runs. Changes to the manifest, domains or native modules need a restart.

`bluelavacli help <command>` lists every option. The exit code is `0` for success, `1` for a project or runtime failure and `2` for a mistake in the command.

## Rules

- **Start from what works.** `bluelavacli new` makes a valid project. `examples/causal-horizon` is a 2D game, `examples/classic-chess` is turn-based with menus and saves, and `examples/platformer` is 3D with physics. Copy patterns from them before inventing a format.
- **Enable what a script uses.** A script function works only when its surface is listed in the script's `requiredSurfaces` and `scripting.api.<surface>` is `true` in the game's configuration. The language must be selected too.
- **Declare capabilities.** The manifest's `requiredCapabilities` lists what the game cannot run without, such as `bluelava.window`, `bluelava.ui` or `bluelava.scene.presentation`. List a capability it can do without in `optionalCapabilities`.
- **Keep simulation separate from display.** Each domain has its own clock. Use the update delta or the domain's simulation time for gameplay, not the wall clock.
- **Do not weaken trust settings to make an error go away.** `--dev-trust` lets a project's build script run with the user's privileges. Use it only for a project the user trusts.

## Platform differences

| | Linux | Windows |
| --- | --- | --- |
| Script languages | JavaScript, WebAssembly, Java, Python | JavaScript, WebAssembly |
| Script build hook | `build.sh`, run with Bash | `build.bat`, run with `cmd.exe` |
| Native modules cooked from `module/` | Every file except `.dll` | Only `.dll` |
| WebTransport networking, remote Server Admin, sandbox workers | Available | Not available |
| Packages | `deb`, `rpm`, `tar.gz`, `tar.xz`, `appimage` | `msix`, `msi`, `exe`, `zip` |

If a Windows script build fails with `'build.bat' is not recognized`, the shell has `NoDefaultCurrentDirectoryInExePath` set. Some coding agents set it. Remove it from the environment for that command.

## Documentation

- [Getting started](https://totalknowledge.github.io/blue-lava/getting-started.html)
- [Command-line tool](https://totalknowledge.github.io/blue-lava/cli.html)
- [Scripting](https://totalknowledge.github.io/blue-lava/scripting.html)
- [D API reference](https://totalknowledge.github.io/blue-lava/api/)
- [Changelog](https://totalknowledge.github.io/blue-lava/changelog.html)
