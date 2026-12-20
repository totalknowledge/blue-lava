<p align="center"><img src="resources/branding/logo.png" alt="Blue Lava" width="500"></p>

# Blue Lava

[![Release](https://img.shields.io/github/v/release/totalknowledge/blue-lava)](https://github.com/totalknowledge/blue-lava/releases)
[![License: MIT and GPL-3.0-or-later](https://img.shields.io/badge/license-MIT%20%7C%20GPL--3.0--or--later-267dff)](LICENSE.md)
[![Documentation](https://img.shields.io/badge/docs-Blue%20Lava-267dff)](https://totalknowledge.github.io/blue-lava/)
[![Development status: pre-release](https://img.shields.io/badge/status-pre--release-586577)](https://totalknowledge.github.io/blue-lava/roadmap.html)

[**Download 0.26.1211**](https://github.com/totalknowledge/blue-lava/releases/latest/download/bluelava-source.tar.gz) · [SHA-256 checksum](https://github.com/totalknowledge/blue-lava/releases/latest/download/bluelava-source.tar.gz.sha256) · [Changelog](https://totalknowledge.github.io/blue-lava/changelog.html)

Blue Lava is a modular engine for games, scientific simulations, visualization, and interactive applications. Build a 2D interface, a 3D game, or a headless simulation around the same D engine core. Each application selects the capabilities it needs, and each simulation domain can run on its own clock.

[Website](https://totalknowledge.github.io/blue-lava/) · [Downloads](https://totalknowledge.github.io/blue-lava/downloads.html) · [Getting started](https://totalknowledge.github.io/blue-lava/getting-started.html) · [Documentation](https://totalknowledge.github.io/blue-lava/architecture.html) · [API reference](https://totalknowledge.github.io/blue-lava/api/) · [Changelog](https://totalknowledge.github.io/blue-lava/changelog.html)

## What you can build with today

- **Independent simulations.** Use fixed, variable, or manual domain updates with entities, typed components, ordered gameplay systems, and reusable prefabs. Use Sulfur Math for numerical work and simulation algorithms.
- **Native and offscreen experiences.** Compose scene assets, bind them to entities, and present them through Sulfur’s Vulkan renderer. Use native windows, input, UI, and Graphics shaders as needed.
- **Video and cutscenes.** Play Wardrobe video resources, coordinate cinematic timelines, and capture offscreen Graphics targets. [Video and cutscenes](https://totalknowledge.github.io/blue-lava/video-and-cutscenes.html)
- **Data-driven games.** Load game manifests, configuration, prefabs, and binary resources from Wardrobe with the generic Player. Keep mutable simulation state in memory.
- **Extensible runtimes.** Select a provider by capability, embed scripts through configurable bindings, and load authorized native modules through a versioned C interface.

Development is pre-release. The repository has a reusable Core, windowed and headless Players, and an optional dedicated Server for authoritative game logic and scientific simulations. The graphical Designer, Builder, Patcher, and high-level multiplayer workflows are planned. See the [capability status](https://totalknowledge.github.io/blue-lava/capabilities.html) and [roadmap](https://totalknowledge.github.io/blue-lava/roadmap.html).

## Architecture

**Core** owns the engine context, domain lifecycles, gameplay state, capability selection, and resource coordination. **Player** loads game content and activates the requested providers. Optional providers are reusable by other applications and can be replaced behind capability interfaces.

[Sulfur](https://github.com/totalknowledge/sulfur) supplies the native runtime, Math, Graphics, and language infrastructure. [Wardrobe](https://github.com/totalknowledge/wardrobe) supplies structured storage and binary resources. Read the [architecture guide](https://totalknowledge.github.io/blue-lava/architecture.html) and [design decisions](ARCHITECTURE.md).

## Download

The current source release is **0.26.1211** for Linux x86-64. Download [`bluelava-source.tar.gz`](https://github.com/totalknowledge/blue-lava/releases/latest/download/bluelava-source.tar.gz) and its [SHA-256 checksum](https://github.com/totalknowledge/blue-lava/releases/latest/download/bluelava-source.tar.gz.sha256), then check the archive with `sha256sum -c`. [Release downloads](https://totalknowledge.github.io/blue-lava/downloads.html)

## Build from source

Use Linux x86-64, Bazel 9.3.3 (or Bazelisk), Clang, Python 3, and pkg-config. Bazel selects the pinned LDC 1.43.0 toolchain. Acquire packaged Sulfur and Wardrobe SDKs before building. The first build in each Bazel server also downloads the latest official [Sulfur release](https://github.com/totalknowledge/sulfur/releases) into `external/sulfur` when it is newer than the SDK there. The setup commands use sibling checkout locations by default. You can start from the release archive or from a git clone.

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
