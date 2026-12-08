# Blue Lava CLI (`bluelavacli`)

`bluelavacli` is the command-line development and build tool for Blue Lava projects. It is the command-line interface for Builder functionality and delegates directly to the shared MIT-licensed cooking library (`//cooking:bluelava_cooking`) and the Blue Lava Player runtimes without duplicating cooking or runtime logic.

`bluelavacli` is licensed under **GPL-3.0-or-later**. Production bundles assembled by `bluelavacli build` ship only the **MIT-licensed** production Player, required runtime libraries, cooked Wardrobe databases, built-in resources, and applicable license notices—never `bluelavacli`, the cooking library, shader compilers, or editable project source files.

## Building and Running `bluelavacli`

```bash
bazel build //cli:bluelavacli
bazel run //cli:bluelavacli -- help
```

## Commands

### `bluelavacli run [project] [options] [-- <player-args>...]`

Incrementally cooks a development project and launches the development Player (`bluelava-player-dev` or `bluelava-player-dev-headless`) with live development updates enabled.

```bash
bluelavacli run .
bluelavacli run examples/content_packages/frontier --headless --dev-trust --frames 10
bluelavacli run path/to/myproject --live-reload-interval-ms 100 --expansion northern-reaches
```

Key options:
- `--headless`: Launch `bluelava-player-dev-headless`.
- `--force`: Force a full recook before launching.
- `--build-dir PATH`: Override the cooked output directory.
- `--game-db-name NAME`, `--expansion-db ID=NAME`, `--mod-db ID=NAME`: Override Wardrobe database base names.
- `--dev-trust`, `--live-reload-interval-ms MS`, `--no-live-reload`: Development trust and live reload controls.
- Applicable Player options (`--frames`, `--title`, `--icon`, `--resources`, `--size`, `--capability`, `--provider`, `--manifest`, `--user-config`, `--save-store`, `--load-save`, `--new-game`, `--no-local-authority`, `--module`, `--mod-dir`, `--expansion`, `--disable-expansion`, `--mod`, `--disable-mod`, `--mod-order`, `--publisher-key`, `--allow-mod`, `--deny-mod`, `--no-scripts`) are forwarded directly to the development Player.

### `bluelavacli build [project] [options]`

Cooks the project and assembles a self-contained redistributable production bundle.

```bash
bluelavacli build .
bluelavacli build path/to/myproject --output dist/mygame --executable-name mygame
bluelavacli build path/to/myproject --headless --output dist/server-headless --game-db-name game_data
```

Key options:
- `-o, --output PATH`: Output directory for the assembled bundle (defaults to `bundleRoot` in `project.json`, or `<project>/bundle`).
- `--build-dir PATH`: Intermediate cooking output directory.
- `--executable-name NAME`: Filename for the bundled production Player executable (defaults to `executableName` in `project.json`, or the base game identifier).
- `--game-db-name NAME`, `--expansion-db ID=NAME`, `--mod-db ID=NAME`: Override cooked Wardrobe database names.
- `--headless`: Bundle `bluelava-player-headless` and only the headless runtime library closure (omitting window/UI libraries and optional built-in resources unless `--resources` is explicitly passed).
- `--force`: Force a full recook before bundling.
- `--resources PATH`: Override the built-in resources directory to bundle.
- `--player-binary PATH`: Explicit production Player executable override.

#### Redistributable Bundle Layout

```text
<bundle>/
  <executableName>      # Production Player (uses $ORIGIN/lib RPATH; zero //cooking dependency)
  bundle.json           # Bundled-mode marker (format 1)
  lib/                  # Required Sulfur and Wardrobe shared libraries
  libexec/              # Required Sulfur embed sandbox workers
  content/
    game/<gameDbName>/
    expansion/<id>/<dbName>/
  mod/<id>/<dbName>/
  resources/            # Blue Lava built-in resources (windowed builds or explicit --resources)
  licenses/             # Blue Lava MIT license, NOTICES.txt, third-party & project notices
```

Launching `<bundle>/<executableName>` automatically detects bundled mode from `bundle.json`, resolves shared libraries from `<bundle>/lib/`, and discovers cooked packages under `<bundle>/content/` and `<bundle>/mod/` without requiring Bazel, development tools, or editable source files.

### `bluelavacli cook [project] [options]`

Incrementally cooks editable project sources into Wardrobe databases using `ContentCooker`.

```bash
bluelavacli cook path/to/myproject
bluelavacli cook . --force --output custom-build --game-db-name resources
```

### `bluelavacli validate [project] [options]`

Validates `project.json`, manifests, package dependency/conflict resolution, and all authored JSON definitions (`configuration`, `prefab`, `entity`, `script`, `shader`, `domain`, `input`, `ui`, `cutscene`, `component`, `system`, `persistence`) without writing any artifacts.

```bash
bluelavacli validate path/to/myproject
```

### `bluelavacli clean [project] [options]`

Removes generated `build` and `bundle` directories only. Never deletes editable `project/` source content, `project.json`, saved games, or user preferences, and refuses unsafe target paths.

```bash
bluelavacli clean path/to/myproject
bluelavacli clean . --build-only
bluelavacli clean . --bundle-only
```

### `bluelavacli version` and `bluelavacli help [command]`

Prints version/licensing information or global and per-command help.

## Exit Codes

- `0`: Command succeeded (or delegated Player exited cleanly).
- `1`: Project configuration, validation, cooking, bundle assembly, clean safety, or runtime failure.
- `2`: Invalid CLI command or option syntax.
