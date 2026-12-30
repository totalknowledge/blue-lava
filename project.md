# Blue Lava 0.26.1230

Built against [Sulfur 0.26.1230](https://github.com/totalknowledge/sulfur/releases/tag/v0.26.1230).

Blue Lava runs D applications, simulations and games on Linux and native Windows x86-64. The [complete Blue Lava distribution](https://github.com/totalknowledge/blue-lava/releases) includes the tools, runtime, libraries and three editable examples.

## What changed

- **Updated to Sulfur 0.26.1230.** Fixes Win32 window sizing on scaled displays and after fullscreen or maximize, letting Blue Lava drop its DPI manifest workaround.
- **Domain Modeler.** Preview the game camera's framing and let an added camera become the one the game uses. Save a color on one object without altering its shared material, offer a 3D scene for the first object the viewport cannot show, align selection and picking in portrait panes, keep the hierarchy expanded and the inspector in sync after edits, keep transform axes and leading digits readable, save typed values when clicking the viewport, stop viewport shortcuts while a text field has focus, and stop offering reimport for built-in shapes while listing the placements a reimport updates.
- **Designer workflow.** Name what Run will start and show its result in every editor. Name timeline tracks by entity and property and show which time Set key uses. Show which scripts and entities use an input action and how to connect one.
- **Packaging and Windows.** Rebuild before packaging by default (`bluelavacli package --no-build` refuses outdated bundles). Bundle the redistributable Visual C++ runtime DLLs with Windows games when Visual Studio 2026 or its Build Tools are installed.
- **Examples.** Fix Causal Horizon's menus in wide, narrow and paused windows and keep its initials buttons focused properly. Move one button per arrow key in Classic Chess's menus.
- **Tests and CI.** Fix the remaining test suites on Windows and run them in CI.

## Try the release

Extract `blue-lava-linux-x86_64.tar.gz` or `blue-lava-windows-x86_64.zip` into a writable directory. From that directory, run these commands in Bash or Git Bash. Close Designer before running the next command.

```bash
./bin/bluelava-designer examples/causal-horizon
./bin/bluelavacli run examples/causal-horizon
./bin/bluelavacli build examples/causal-horizon
```

**Run** and **Build and Run** playtest the current Domain Modeler domain or open UI Designer screen. Use **Projects** to run the saved startup sequence. Only the development run receives the selection. The [CLI examples](https://github.com/totalknowledge/blue-lava/blob/v0.26.1230/README.md#playtest-a-level-or-screen) use `--domain` or `--interface`.

Open the Domain Modeler to inspect a scene, change a component property and undo the edit. The 2D–3D slider changes the view, and its 2D end is a 2D editing mode. Each project keeps its slider position. **Game camera** shows the framing the Player will use at a chosen window shape. Choose PNG or SVG artwork for a 2D entity in the Property Inspector. The interface canvas edits UI layouts. The Build menu calls the CLI for run, build and clean operations.

Causal Horizon uses an orthographic camera and JavaScript to simulate gravity around a collapsing star. Classic Chess and the 3D Platformer show two approaches to 3D scenes, menus and input. A production build writes a game to the example’s `bundle/` directory. Distribute the whole bundle with its notices.

## Game bundles

Launch the executable at the top of the bundle. The Player detects `content/game/` beside it, reads game metadata from the cooked manifest and uses `resources/` for built-in assets. Older bundles with `bundle.json` remain supported. Keep `lib/` with the executable on both platforms, including `lib/lib.manifest` on Windows. Linux script workers live in `libexec/`. A bundle contains only the script languages selected on Designer’s Script page. Server Admin ships separately from games.

Designer’s **Build Options → Include README.md** saves `includeReadme` in `project.json`. By default the build copies a regular, non-symlink `README.md` from the project root if present. Use `bluelavacli build <project> --no-readme` or `--include-readme` to override the choice for one build.

## Game packages

Choose **Build → Package...** in Designer to make installers and archives from the bundle, or run `bluelavacli package <project> --format deb --format tar.gz`. Pick one or more formats. Designer shows only the details those formats need and saves them under `packaging` in `project.json`. Finished packages go to `dist/` in the project unless you choose another folder. The version comes from the game manifest as `major.minor.patch`. Building also records the Blue Lava version in the cooked manifest as `builtWith`, and packaging adds `packagedWith`.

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

For the Microsoft Store, copy Identity name, Publisher and Publisher name from Partner Center exactly. For Logo, choose one image and Blue Lava makes every logo size from it. To supply finished logos instead, enter a folder that holds `StoreLogo.png`, `Square150x150Logo.png` and `Square44x44Logo.png`. The Store signs the package after you submit it. To install an `.msix` yourself, sign it first. Keep the Upgrade code that Designer generates, because Windows uses it to replace an older version of the game.

## Application icons

Choose a square PNG in Designer’s Icon field. Designer copies external images into the game’s assets and saves the resource URI in the manifest. For example, `content://@asset:icon.png` uses `project/game/asset/icon.png`. The packaged Player uses the game’s artwork when available and falls back to Blue Lava branding. Windows embeds multiple icon sizes directly into the executable.

To add shortcuts for the suite or a windowed game, extract the entire archive where you want to keep it. Both installers register the current folder for your account. Run the installer again after moving or updating the folder. You can also run the executable directly.

- **Linux bundles, `.tar.gz` and `.tar.xz`** — Run `./install.sh` without `sudo`. It installs the application menu entries and icons under `$XDG_DATA_HOME` (normally `~/.local/share`) and adds shortcuts to your desktop if the folder exists. Some desktops ask you to allow launching the shortcut. The launcher ID matches the Wayland application ID.
- **Debian and RPM** — The package manager installs the launcher and icon under `/usr/share` and removes them with the package. No separate script is needed.
- **Windows ZIP** — Double-click `install.cmd` to add Start menu and desktop shortcuts using the icons embedded in the executables.

The suite adds Designer and Player shortcuts when those programs are included. Server Admin needs connection arguments and stays out of the menu. Headless games have no desktop shortcuts.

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
| JavaScript, WebAssembly, Java, Python | One script language each for Linux, to add to the separate Designer or CLI download. The complete Blue Lava download already includes all four. Windows builds link JavaScript and WebAssembly |

Start tools from `bin/`. On Windows, these launchers forward arguments to the programs beside their DLLs in `lib/`. Linux uses `lib/` for shared libraries. Script languages are in `languages/<language>/` in the complete Linux download. To add one to the separate Designer or CLI download, extract its package over that directory. Third-party licenses are under `LICENSES/`. Keep `share/bluelava/`, the notice files and the license directories with the executables. The standalone SDK targets native development with matching Sulfur and Wardrobe headers and libraries. Use the source archive for the Bazel workspace and dependency definitions.

Linux packages target glibc 2.43. Windowed Linux applications use Wayland and Vulkan. Windows uses native Win32 and Vulkan. The WebTransport provider and script sandbox workers are Linux-only in this release. Run remote Server Admin sessions on Linux. Windows builds include the administration commands but cannot establish WebTransport sessions.

## Release checks

The release workflow builds both platforms, checks the tag against the Bazel module version, extracts each archive and exercises the executables away from the checkout. It validates the examples and builds a production Causal Horizon bundle. Pull requests and manual runs produce workflow artifacts. A version tag publishes the verified packages, source and SHA-256 checksums to GitHub Releases.
