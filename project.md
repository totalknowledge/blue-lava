# Blue Lava 0.26.1231

Built against [Sulfur 0.26.1231](https://github.com/totalknowledge/sulfur/releases/tag/v0.26.1231).

Blue Lava runs D applications, simulations and games on Linux and native Windows x86-64. The [complete Blue Lava distribution](https://github.com/totalknowledge/blue-lava/releases) includes the tools, runtime, libraries and three editable examples.

## What changed

- **Drawing only what changes.** The Designer now draws and presents a frame only when something on screen changed, so an open project left alone uses almost no processor or graphics time. Panes redraw on demand by default. A pane that shows something new every frame sets `redrawEveryFrame`, and a video cutscene does so itself. The Player still draws every frame.
- **Updated to Sulfur 0.26.1231.** Sulfur now decides when an interface has to be drawn again, which replaces Blue Lava's own tracking.
- **Designer interface.** Long labels wrap onto more lines instead of being cut off, and the script permission table shows its rows.
- **Tests and CI.** CI opens the Designer on every page and fails if it draws while idle or misses a change. Pull requests compare the Designer's frame times with their base.

## Try the release

Extract `blue-lava-linux-x86_64.tar.gz` or `blue-lava-windows-x86_64.zip` into a writable directory. From that directory, run these commands in Bash or Git Bash. Close Designer before running the next command.

```bash
./bin/bluelava-designer examples/causal-horizon
./bin/bluelavacli run examples/causal-horizon
./bin/bluelavacli build examples/causal-horizon
```

**Run** and **Build and Run** playtest the current Domain Modeler domain or open UI Designer screen. Use **Projects** to run the saved startup sequence. Only the development run receives the selection. The [CLI examples](https://github.com/totalknowledge/blue-lava/blob/v0.26.1231/README.md#playtest-a-level-or-screen) use `--domain` or `--interface`.

Open the Domain Modeler to inspect a scene, change a component property and undo the edit. The 2D–3D slider changes the view, and its 2D end is a 2D editing mode. Each project keeps its slider position. **Game camera** shows the framing the Player will use at a chosen window shape. Choose PNG or SVG artwork for a 2D entity in the Property Inspector. The interface canvas edits UI layouts. The Build menu calls the CLI for run, build and clean operations.

Causal Horizon uses an orthographic camera and JavaScript to simulate gravity around a collapsing star. Classic Chess and the 3D Platformer show two approaches to 3D scenes, menus and input. A production build writes a game to the example’s `bundle/` directory. Distribute the whole bundle with its notices.

## Game bundles

Launch the executable at the top of the bundle. The Player detects `content/game/` beside it, reads game metadata from the cooked manifest and uses `resources/` for built-in assets. Older bundles with `bundle.json` remain supported. Keep `lib/` with the executable on both platforms, including `lib/lib.manifest` on Windows. Linux script workers live in `libexec/`. A bundle contains only the script languages selected on Designer’s Script page. Server Admin ships separately from games.

Designer’s **Build Options → Include README.md** saves `includeReadme` in `project.json`. By default the build copies a regular, non-symlink `README.md` from the project root if present. Use `bluelavacli build <project> --no-readme` or `--include-readme` to override the choice for one build.

## Saves across versions

Set `persistence.saveVersion` in `manifest.json` and list the steps from older versions under `persistence.migrations`. The Player and the server then open saves from earlier releases of the game, and leave the stored save unchanged if a step is missing or fails. A save from a newer release is refused and never overwritten. The [persistence documentation](https://totalknowledge.github.io/blue-lava/persistence.html#save-versions-and-migrations) lists the operations.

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

### Named export presets

In **Build → Package...**, type a name and choose **New** to start with blank settings.
Choose formats, output folder, build options and content, then **Save preset**.
To copy a preset, select it, change the name field and choose **Duplicate**.
**Rename** uses the same field. **Delete** removes the selected preset from the
project and leaves its files on disk. Save edits before switching presets or
choosing **Package all**. **Package** saves and exports the current selection.

For example, these entries in `project.json` give Frontier a base-game demo and
a full release with all expansions and mods. Existing fields under `packaging`
still belong to **Default**. The CLI uses those fields when no preset is requested.

```json
{
  "packaging": {
    "presets": {
      "Demo": {"formats": ["zip", "tar.gz"], "include": ["frontier"], "output": "dist/demo"},
      "Full": {"formats": ["zip", "tar.gz"], "includeReadme": true, "output": "dist/full"}
    }
  }
}
```

```sh
bluelavacli package my-game --preset Demo
bluelavacli package my-game --all-presets
```

Enter comma-separated manifest IDs in Designer. Empty **Include IDs** includes
every package. The base game always ships. **Exclude IDs** removes optional
packages. Filters apply to whole cooked packages during bundle assembly, so
the source project must still cook successfully. Named exports rebuild their
own `bundle-<name>` and default to `dist/<name>`. The `headless`, `force` and
`includeReadme` flags are per preset. The game version is shared.

Batch export checks host formats, tools, required package IDs and output paths
before building. It skips presets targeting only the other OS. Give presets
distinct destinations or package names. Keep signing credentials outside
`project.json` and configure local packaging tools in Designer settings.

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
