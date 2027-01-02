# Player, Server, sessions, CLI, and packaging

Shared application startup lives in `application/`. Player and Server both use it. Do not copy session, domain, persistence, or startup logic into either executable.

## Targets

| Binary | Bazel target | Role |
| --- | --- | --- |
| Windowed production Player | `//player:bluelava-player` | Presents a game. No cooking dependency. |
| Headless production Player | `//player:bluelava-player-headless` | No display server. |
| Development Players | `//player:bluelava-player-dev`, `//player:bluelava-player-dev-headless` | Cook and live-reload a project. |
| CLI | `//cli:bluelavacli` | GPL development tool. Delegates to cooking and the Players. |
| Designer | `//designer:bluelava-designer` | Graphical project, scene, and UI editor. Runs CLI commands as child processes. |
| Server Admin | `//admin:bluelava-admin` | Command, interactive, and graphical administration over WebTransport on Linux. |
| Dedicated Server | `//server:bluelava-server` | Optional authoritative process. |

Windowed executables on Windows link with an 8 MB stack because Intel's Vulkan driver can overflow the default 1 MB stack during shader compilation.

## CLI workflow

```bash
bluelavacli new my-game --title "My Game"
bluelavacli info my-game
bluelavacli validate my-game
bluelavacli run my-game
bluelavacli run my-game --no-script-build
bluelavacli run my-game --domain level
bluelavacli run my-game --interface main-menu
bluelavacli build my-game
bluelavacli package my-game --format deb --format tar.gz
bluelavacli reimport my-game @scene:models/hero.glb ../art/hero.glb
bluelavacli clean my-game
```

- `info` inspects the project and local tools (D compiler, Sulfur/Wardrobe SDKs, Vulkan driver, packaging toolchains).
- `validate` checks the project tree without writing files.
- `run` cooks and launches a development Player. Pass `--no-script-build` when scripts are already built (Designer uses this after a successful build to avoid building scripts twice). Pass `--domain ID` or `--interface ID` to playtest a single domain or UI screen without modifying the saved startup sequence. Pass `--headless --frames N` for headless smoke checks when the game supports headless startup. Pass `--designer-overlay` to inspect live entities with their domain clock, physics body and contacts, change component values in the running game without touching project files, pause and step the simulation, stop JavaScript at breakpoints and graph frame times inside the game's window (F10 hides it). Pass `--profile-output FILE --profile-frames N` to write CPU and frame times as JSON, also with `--headless`.
- `build` assembles a production bundle: the MIT Player, shared libraries, cooked Wardrobe databases, built-in resources, and license notices. On Windows, builds also bundle the redistributable Visual C++ runtime DLLs when Visual Studio 2026 or its Build Tools are installed. The bundle must not contain the CLI, the cooking library, or a shader compiler.
- `package` rebuilds by default; `--no-build` refuses outdated bundles whose project sources or Blue Lava version changed since the build.
- `reimport` updates an imported 3D model in place while keeping its resource ID and prefab transforms.
- `clean` removes generated `build` and `bundle` output only.

## Sessions

Core session management moves between menu and gameplay domains using existing domain, prefab, persistence, and resource facilities. The manifest defines startup and session behavior. Local play can be authoritative without a network. Dedicated and listen-server modes reuse that authority when the game selects them.

Use `GameSessionManager.setGameplayDomainEnabled(domain, enabled)` (or the `session_enable_domain(domain, 0|1)` script binding under `scripting.api.session`) to select which gameplay domains future `startNewGame` and `loadGame` calls create. Every gameplay domain starts enabled; disabling unused domains avoids loading their prefabs and resources. A save still restores every domain it contains, and a session joined under remote authority creates every domain.

## What the executables own

- Player owns presentation, window identity, and development integration. It uses capability providers for graphics, audio, input, and UI. It must still run headless.
- Server owns deployment, connections, and authoritative simulation. It must not initialize windows or UI. Simulation timing is independent of any client frame rate.
- Designer is GPL authoring tooling. Keep project edits, undo/redo, clipboard (Edit menu), component properties, multi-entity transforms, prefab creation, 2D tile maps, sprite clips, cutscene timelines, mouse/controller input capture, the 2D–3D viewport with game camera preview, model preview/reimport, the interface canvas, and **Build → Package...** in the editor. Run, build, and clean through the CLI. Designer is never part of a packaged game. Authored resources must load in the runtime through the same content model.

## Default locations

On Linux, preferences default to `${XDG_CONFIG_HOME:-$HOME/.config}/bluelava/<game>/preferences`. A game that declares a `saves` persistence scope gets `${XDG_DATA_HOME:-$HOME/.local/share}/bluelava/<game>/saves` unless `--save-store` already supplies `saves`. On Windows the equivalent roots are `%APPDATA%` for preferences and `%LOCALAPPDATA%` for saves, each followed by `bluelava/<game>/`. Installed content stays read-only. Preferences and saves are separate databases.

Packaged applications must run without Bazel, a compiler, or a Designer install. Do not ship unused capability libraries just because they exist in the repository.

## SDK distributions

Use the release configuration and `tools/package-release.py` with the inputs in `.github/workflows/release.yml`. Package the SDK, Designer, Player, Server, Server Admin, and CLI separately. The complete Linux archive also includes JavaScript, WebAssembly, Java, and Python; separate Linux Designer/CLI downloads still use add-on language packages. Windows builds link JavaScript and WebAssembly.

Executable discovery starts in `bin/`. Installed resources are in `share/bluelava/resources/` beside the SDK's `VERSION` marker. Preserve explicit, environment, runfiles, and game bundle precedence. Windows DLLs belong beside executables (with `lib/lib.manifest`). Linux shared libraries and workers use `lib/` and `libexec/`.

Verify extracted archives away from Bazel. Only version tags publish after both platform jobs pass. The release tag, module version, and `BlueLavaEngineVersion` must agree. See `project.md` for the package map.
