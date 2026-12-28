# Scripting, native modules, and trust

Sulfur Embed owns language execution, marshalling, sandbox workers, and limits. Core owns script definitions, game and entity lifetimes, and which binding surfaces a script may see. Each provider registers its own surface (`input`, `ui`, `scene`, `physics`, `session`, and the others). Player and Server must not grow a private scripting system.

## Bindings

Use Sulfur's generic language API and the shared typed value model. Pass game-level handles. Do not pass native pointers, D class references, or Sulfur objects into a script.

Expose a capability through one consistent surface across JavaScript, WebAssembly, Java, and Python (Java and Python are Linux-only). Do not add a language-specific engine API. Integer `0`/`1` remains valid for existing yes/no bindings. Prefer a real boolean for new boolean results where the adapter supports it. Do not mass-convert old bindings in an unrelated change.

- A script function works only when its surface is listed in the script's `requiredSurfaces` and `scripting.api.<surface>` is `true` in the game's configuration.
- Trusted WebAssembly scripts can set and stage settings with typed functions such as `settings_set_boolean` and `settings_stage_text`. Sandboxed scripts and public mods still cannot change settings.
- `time_utc` and `time_local_offset` return UTC time and local offset (including daylight saving time).
- `session_enable_domain(domain, 0|1)` selects which gameplay domains future `session_start_new_game` and `session_load_game` calls create.
- Script state that must survive a save uses the explicit capture and restore path. Ordinary variables are not persisted by accident.

## Background updates, time, and failure

Account for execution time, memory, cancellation, and failure. A script must not stall an unrelated domain or the audio path. Unbounded loops belong under Sulfur's execution limits, not an ad-hoc Blue Lava watchdog.

A script whose `update` needs longer than a frame can set `"backgroundUpdate": true` in its script definition. Its `update` entry point then runs on one shared script thread (or in its sandbox worker) while frames keep rendering. Engine calls are executed on the engine thread at a fixed point each frame. Timers, events, handlers, and other entry points wait until `update` returns. Each update may compute for up to five seconds (or the sandbox CPU limit). Pass callbacks (such as to `timer_add`) by name, and register parallel systems.

## Platform build hooks and native modules

- **Linux**: `bluelavacli` runs `project/game/script/src/build.sh` with Bash, and cooks every file in `module/` except `.dll`.
- **Windows**: `bluelavacli` runs `project/game/script/src/build.bat` or `build.ps1` (no longer `build.sh`), and cooks only `.dll` files in `module/`. One project can keep modules for both platforms side by side.

## Trust

Discovery, authorization, registration, and execution are different steps. Loading a native module path must not run it until it is authorized.

- Installed first-party games may run. Official expansions need a verified manifest. Unverified expansions stay untrusted.
- Public mods are untrusted. Native modules, scripts, and executable shaders need a user authorization stored with preferences, not in the distributed game.
- Embedded document scripts run in Sulfur's sandbox unless disabled. An explicit global disable overrides stored allowances.

Specific-origin authorization overrides a global allowance. An explicit denial wins over an allowance for the same origin. Command-line choices override earlier stored choices. Official expansion verification is an Ed25519 signature over a canonical SHA-256 manifest. Private signing keys never ship with content.

`--dev-trust` lets a project's build script run with the user's privileges. Use it only for a project the user trusts. A script or mod cannot grant itself a capability or raise its trust.
