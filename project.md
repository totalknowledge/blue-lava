# Blue Lava 0.26.1223

Blue Lava runs D applications, simulations and games on Linux and native Windows x86-64. The [complete Blue Lava distribution](https://github.com/totalknowledge/blue-lava/releases) includes the tools, runtime, libraries and three editable examples.

## What changed

- **Updated to Sulfur 0.26.1223** with native file and directory selection, native image decoding, and native screen-background skin sizing.
- **UI Designer**: Renders the canvas through Sulfur UI with aligned hit testing and dragging, declarative UI Flow actions (including ordered multi-step button actions, session/option actions, and ambient screen sounds), sound creation/import, typography/layout/button-style/SVG/motion editing, startup screen selection, screen backgrounds, interface rename/delete, and tighter margins matching Domain Modeler.
- **Domain Modeler**: Create domains, prefabs, 2D scenes, and imported model entities from the Add dialog; attach PNG/SVG artwork to 2D entities; edit keyboard input and audio sources; show 2D scenes behind HUDs.
- **Script Editor & Execution trust**: New Script dialog, syntax/registration guidance, `src/build.sh` accounting for compiled languages (including Java bytecode), compiled Java artifact attachment and API selection, UI Click handler registration, a compact bordered Project / Game capability matrix (`WASM`, `JS`, `Python`, `Java`), expanded Mods sandbox settings (filesystem, network, host APIs) with per-mod overrides removed from the Designer, and Embedded / X3D origin overrides.
- **Designer layout**: Draggable pane splitters across all multi-pane pages (including between Options and Output on Projects) with persistent positions in `designer.json`, plus automatic vertical scrollbars on scrollable panes.
- **CLI, packaging, and projects**: `bluelavacli new` and `bluelavacli info` commands; **Build → Package...** dialog for `.deb`, `.rpm`, `.tar.gz`, `.tar.xz`, `.AppImage`, `.msix`, `.msi`, `.exe`, and `.zip`; project **Clone** command; opt-in script language bundles on Linux (`javascript`, `webassembly`, `java`, `python`); configurable WebAssembly instruction limit; and **Include README.md** build option.

## Try the release

Extract `blue-lava-linux-x86_64.tar.gz` or `blue-lava-windows-x86_64.zip` into a writable directory. From that directory, run these commands in Bash or Git Bash. Close Designer before running the next command. On Linux, first extract `bluelava-javascript-linux-x86_64.tar.gz` into the same directory, because the examples use JavaScript.

```bash
./bin/bluelava-designer examples/causal-horizon
./bin/bluelavacli run examples/causal-horizon
./bin/bluelavacli build examples/causal-horizon
```

Open the Domain Modeler to inspect a scene, change a component property and undo the edit. The 2D–3D slider changes the view, and its 2D end is a 2D editing mode. Each project keeps its slider position. Choose PNG or SVG artwork for a 2D entity in the Property Inspector. The interface canvas edits UI layouts. The Build menu calls the CLI for run, build and clean operations.

Causal Horizon uses an orthographic camera and JavaScript to simulate gravity around a collapsing star. Classic Chess and the 3D Platformer show two approaches to 3D scenes, menus and input. A production build writes a game to the example’s `bundle/` directory. Distribute the whole bundle with its notices.

## Game bundles

Launch the executable at the top of the bundle. The Player detects `content/game/` beside it, reads game metadata from the cooked manifest and uses `resources/` for built-in assets. Older bundles with `bundle.json` remain supported. Keep `lib/` with the executable on both platforms, including `lib/lib.manifest` on Windows. Linux script workers live in `libexec/`. A bundle contains only the script languages selected on Designer’s Script page. Server Admin ships separately from games.

Designer’s **Build Options → Include README.md** saves `includeReadme` in `project.json`. By default the build copies a regular, non-symlink `README.md` from the project root if present. Use `bluelavacli build <project> --no-readme` or `--include-readme` to override the choice for one build.

## Game packages

Choose **Build → Package...** in Designer to make installers and archives from the bundle, or run `bluelavacli package <project> --format deb --format tar.gz`. Pick one or more formats. Designer shows only the details those formats need and saves them under `packaging` in `project.json`. Finished packages go to `dist/` in the project unless you choose another folder. The version comes from the game manifest as `major.minor.patch`.

| Format | Made on | Tool |
| --- | --- | --- |
| `.deb` | Linux | `dpkg-deb` or [nfpm](https://nfpm.goreleaser.com/) |
| `.rpm` | Linux | `rpmbuild` or nfpm |
| `.tar.gz`, `.tar.xz` | Linux | `tar` with `gzip` or `xz` |
| `.AppImage` | Linux | [appimagetool](https://github.com/AppImage/appimagetool) |
| `.msix` | Windows | `makeappx` from the Windows SDK |
| `.msi` | Windows | `wix` from the [WiX Toolset](https://wixtoolset.org/) |
| `.exe` | Windows | `iscc` from [Inno Setup](https://jrsoftware.org/isinfo.php) or `makensis` from [NSIS](https://nsis.sourceforge.io/) |
| `.zip` | Windows | None |

Designer looks for these tools on `PATH` and in the folders listed under **Settings → Packaging tool folders**, and turns off the formats it cannot make. The `.deb` and `.rpm` packages install the game in `/opt/<package>`, link it from `/usr/bin` and add its menu entry.

For the Microsoft Store, copy Identity name, Publisher and Publisher name from Partner Center exactly. The logo folder needs `StoreLogo.png`, `Square150x150Logo.png` and `Square44x44Logo.png`. The Store signs the package after you submit it. To install an `.msix` yourself, sign it first. Keep the Upgrade code that Designer generates, because Windows uses it to replace an older version of the game.

## Application icons

Choose a square PNG in Designer’s Icon field. Designer copies external images into the game’s assets and saves the resource URI in the manifest. For example, `content://@asset:icon.png` uses `project/game/asset/icon.png`. The packaged Player uses the game’s artwork when available and falls back to Blue Lava branding. Windows embeds multiple icon sizes directly into the executable.

Linux windowed bundles provide desktop entries under `share/applications/` and matching icons under `share/icons/hicolor/`. Run the executable directly for portable use. For menu and dock integration, put the suite’s `bin/` or the game’s executable directory on your desktop session’s `PATH` and add its absolute `share/` path to `XDG_DATA_DIRS` alongside the standard directories. The desktop entry name matches the Wayland application ID. Server Admin needs connection arguments and stays out of the menu.

## Package map

| Download | Contents |
| --- | --- |
| Blue Lava | All packages below and the editable projects in `examples/` |
| SDK | D imports in `import/`, static libraries in `lib/bluelava/` and the native module ABI in `include/bluelava/module.h` |
| Designer | Graphical editor and CLI toolchain |
| CLI | Cooking, shader tools, development and production Players, and Server Admin |
| Player | Windowed and headless production Players |
| Server | Dedicated headless runtime |
| Server Admin | `bluelava-admin` for commands, interactive sessions and the graphical console |
| JavaScript, WebAssembly, Java, Python | One script language each for Linux. No other Linux download contains a language. Windows builds link JavaScript and WebAssembly |

Start tools from `bin/`. On Windows, these launchers forward arguments to the programs beside their DLLs in `lib/`. Linux uses `lib/` for shared libraries. Extract a script language package over the Blue Lava directory to add `languages/<language>/`. Third-party licenses are under `LICENSES/`. Keep `share/bluelava/`, the notice files and the license directories with the executables. The standalone SDK targets native development with matching Sulfur and Wardrobe headers and libraries. Use the source archive for the Bazel workspace and dependency definitions.

Linux packages target glibc 2.43. Windowed Linux applications use Wayland and Vulkan. Windows uses native Win32 and Vulkan. The WebTransport provider and script sandbox workers are Linux-only in this release. Run remote Server Admin sessions on Linux. Windows builds include the administration commands but cannot establish WebTransport sessions.

## Release checks

The release workflow builds both platforms, checks the tag against the Bazel module version, extracts each archive and exercises the executables away from the checkout. It validates the examples and builds a production Causal Horizon bundle. Pull requests and manual runs produce workflow artifacts. A version tag publishes the verified packages, source and SHA-256 checksums to GitHub Releases.
