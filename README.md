<p align="center"><img src="resources/branding/logo.png" alt="Blue Lava" width="500"></p>

# Blue Lava

[![Release](https://img.shields.io/github/v/release/totalknowledge/blue-lava)](https://github.com/totalknowledge/blue-lava/releases)
[![License: MIT and GPL-3.0-or-later](https://img.shields.io/badge/license-MIT%20%7C%20GPL--3.0--or--later-267dff)](LICENSE.md)
[![Documentation](https://img.shields.io/badge/docs-Blue%20Lava-267dff)](https://totalknowledge.github.io/blue-lava/)
[![Development status: pre-release](https://img.shields.io/badge/status-pre--release-586577)](https://totalknowledge.github.io/blue-lava/roadmap.html)

[**Download 0.26.1219**](https://totalknowledge.github.io/blue-lava/downloads.html) · [Linux SDK layout](https://github.com/totalknowledge/blue-lava/releases/download/v0.26.1219/bluelava-sdk-layout-linux-x86_64.tar.gz) · [Windows SDK layout](https://github.com/totalknowledge/blue-lava/releases/download/v0.26.1219/bluelava-sdk-layout-windows-x86_64.zip) · [Release notes and checksums](https://github.com/totalknowledge/blue-lava/releases/tag/v0.26.1219)

Blue Lava is a modular engine for games, scientific simulations, visualization, and interactive applications. Build a 2D interface, a 3D game, or a headless simulation around the same D engine core. Each application selects the capabilities it needs, and each simulation domain can run on its own clock.

[Website](https://totalknowledge.github.io/blue-lava/) · [Downloads](https://totalknowledge.github.io/blue-lava/downloads.html) · [Getting started](https://totalknowledge.github.io/blue-lava/getting-started.html) · [Documentation](https://totalknowledge.github.io/blue-lava/architecture.html) · [API reference](https://totalknowledge.github.io/blue-lava/api/) · [Changelog](https://totalknowledge.github.io/blue-lava/changelog.html)

## What you can build with today

- **Independent simulations.** Use fixed, variable, or manual domain updates with entities, typed components, ordered gameplay systems, and reusable prefabs. Use Sulfur Math for numerical work and simulation algorithms.
- **Native and offscreen experiences.** Compose scene assets, bind them to entities, and present them through Sulfur’s Vulkan renderer. Use native windows, input, UI, and Graphics shaders as needed.
- **Video and cutscenes.** Play Wardrobe video resources, coordinate cinematic timelines, and capture offscreen Graphics targets. [Video and cutscenes](https://totalknowledge.github.io/blue-lava/video-and-cutscenes.html)
- **Data-driven games.** Load game manifests, configuration, prefabs, and binary resources from Wardrobe with the generic Player. Keep mutable simulation state in memory.
- **Extensible runtimes.** Select a provider by capability, embed scripts through configurable bindings, and load authorized native modules through a versioned C interface.

## Try the Designer

Extract the **SDK layout** for Linux or Windows x86-64 into a writable folder. From that folder, open [Causal Horizon](examples/causal-horizon/) in Designer or launch it with the CLI. Use Bash or Git Bash.

```bash
./bin/bluelava-designer examples/causal-horizon
./bin/bluelavacli run examples/causal-horizon
./bin/bluelavacli build examples/causal-horizon
```

In the Domain Modeler, select a component, edit a property in the inspector, and use **Ctrl+Z** to undo or **Ctrl+Y** to redo. Move the 2D–3D slider to change the view. The UI Designer has a canvas for arranging controls. Run, build or clean the open project from the Build menu.

In **Causal Horizon**, gravity bends your shots around a collapsing star. Fire with Space and use Shift to push rocks away. The SDK also includes [Classic Chess](examples/classic-chess/) and the [3D Platformer](examples/platformer/).

## Architecture

**Core** owns the engine context, domain lifecycles, gameplay state, capability selection, and resource coordination. **Player** loads game content and activates the requested providers. Optional providers are reusable by other applications and can be replaced behind capability interfaces.

[Sulfur](https://github.com/totalknowledge/sulfur) supplies the native runtime, Math, Graphics, and language infrastructure. [Wardrobe](https://github.com/totalknowledge/wardrobe) supplies structured storage and binary resources. Read the [architecture guide](https://totalknowledge.github.io/blue-lava/architecture.html) and [design decisions](ARCHITECTURE.md).

## Choose a package

The [downloads page](https://totalknowledge.github.io/blue-lava/downloads.html) lists the complete SDK layout, standalone SDK libraries and headers, Designer, CLI, Player, Server, Server Admin, source and SHA-256 checksums. See the [package map](project.md) for the contents of each archive. To ship a game, distribute the `bundle/` produced by the CLI or Designer.

Linux binaries require glibc 2.43. Windowed applications use Wayland on Linux and Win32 on Windows, with Vulkan on both. WebTransport, remote Server Admin sessions and script sandbox workers are available on Linux only in this release.

## Build from source

Use Bazel 9.3.3 or Bazelisk. Bazel selects LDC 1.43.0.

**Windows x86-64** requires Git for Windows, Visual Studio C++ Build Tools, the Windows SDK, LLVM, Python 3 and Rust with the MSVC target. Run `bazelisk build --config=release //...` in the checkout. Bazel builds Sulfur and Wardrobe from the pinned sources when no local SDKs are staged.

**Linux x86-64** requires Clang, Python 3, pkg-config and binutils. These commands assume the packaged SDKs are in `../sulfur/dist` and `../wardrobe/target/dist`. The first build in each Bazel server checks for a newer compatible Sulfur release.

```bash
git clone https://github.com/totalknowledge/blue-lava.git
cd blue-lava
./tools/acquire-sulfur.sh
./tools/acquire-wardrobe.sh
bazel build //...
bazel test //...
bazel run //player:bluelava-player-headless -- --frames 10
```

See the [source build guide](https://totalknowledge.github.io/blue-lava/getting-started.html) for SDK paths, development prerequisites, the windowed Player, and targeted tests.

## Contributing

Open a [GitHub issue](https://github.com/totalknowledge/blue-lava/issues) with a small reproduction, or see the [contributor guide](https://totalknowledge.github.io/blue-lava/contributing.html) for setup and pull requests.

## Support Blue Lava

If you find Blue Lava useful, please consider making a donation to support its continued development. Your support helps fund new features, testing, documentation, and ongoing maintenance.

Blue Lava is free and open-source software. Donations, code contributions, bug reports, and GitHub stars are all greatly appreciated.

[**Donate through GitHub Sponsors**](https://github.com/sponsors/totalknowledge)

## Licensing

The redistributable runtime and reusable libraries are MIT-licensed. Development-only tooling uses GPL-3.0-or-later. Independently created games, assets, and scripts keep their own licenses. See the [licensing overview](LICENSE.md), [MIT license](LICENSES/MIT.txt), and [GPL-3.0-or-later license](LICENSES/GPL-3.0-or-later.txt).
