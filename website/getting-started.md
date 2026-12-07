# Getting started

## Install prerequisites

Blue Lava currently targets Linux x86-64. Install Git, Bazel 9.3.3 or Bazelisk, Clang, Python 3, pkg-config, binutils, and standard archive utilities. Bazel’s D rules acquire the pinned LDC 1.43.0 toolchain. A native window also needs a Wayland session and a working Vulkan driver. Offscreen graphics needs Vulkan but can run without Wayland.

## Acquire the SDKs

Clone Blue Lava and make packaged modular Sulfur and Wardrobe client SDKs available. With conventionally named sibling checkouts, the setup scripts read `../sulfur/dist/` and `../wardrobe/target/dist/`.

```bash
git clone https://github.com/totalknowledge/blue-lava.git
cd blue-lava
./tools/acquire-sulfur.sh
./tools/acquire-wardrobe.sh
```

For packages elsewhere, use `./tools/acquire-sulfur.sh --source /path/to/sulfur` (the directory containing `dist/`) and `./tools/acquire-wardrobe.sh --source-dist /path/to/wardrobe-package`. The scripts validate and install SDK artifacts beneath the ignored `external/` directory. Ordinary Blue Lava builds consume those packages without rebuilding either foundation.

If preparing Sulfur from source, run its `./scripts/distribute --bazel-option=--config=release` from the Sulfur checkout first. For Wardrobe, point the acquisition script to an expanded C client SDK or a directory containing the client archive.

Use a Sulfur SDK with the Scene Document adapter and the provider libraries declared in the checked-out Bazel targets. The Physics and Audio providers require packaged `physics`, `scene-physics`, `format-audio`, and `scene-audio` libraries.

[Sulfur preparation](https://totalknowledge.github.io/sulfur/getting-started.html) · [Wardrobe C client](https://github.com/totalknowledge/wardrobe/tree/master/bindings/c) · [SDK integration details](sulfur-integration.html)

## Build and test

```bash
bazel build //...
bazel test //...
bazel test //core:bluelava_core_test
bazel test //modules/scene:scene_presentation_sulfur_test
```

Apply `--config=debug` or `--config=release` to either command. To inspect the target graph use `bazel query //...`. On hosts with a small system temporary volume, set `TMPDIR` to a volume with adequate space before invoking Bazel.

## Launch the Player

A smoke run of the headless Player stops after ten Runtime ticks.

```bash
bazel run //player:bluelava-player-headless -- --frames 10
bazel run //player:bluelava-player -- --title "Blue Lava" --size 1280x720
```

The windowed command opens the default window without loading a game. Close the window to exit. For game content, pass the database path and, if it contains multiple manifests, the manifest ID.

```bash
bazel run //player:bluelava-player -- --game /path/to/game --manifest my.game
```

Use `--user-config` to load a separate preferences database. Use `--capability` to add a capability to a loaded game's requested set, or replace the default set for a game-less run. Choose among registered providers with `--provider CAPABILITY=ID`. To see all supported flags, run the Player with `--help`.

## Embed a headless domain

Link `//core:bluelava_core` from your D target. This example advances a domain by one manual step without activating providers. Check the return statuses and destroy the context explicitly so domain and native resources are released.

```d
import bluelava.core;

void runSimulation()
{
    auto engine = EngineContext.create();
    assert(engine !is null);
    scope (exit) engine.destroy();

    auto initialization = engine.initialize();
    assert(initialization == 0);

    DomainConfig config;
    config.identifier = "simulation";
    config.name = "Simulation";
    config.description = "Manually stepped domain";
    config.stepMode = DomainStepMode.manual;

    Domain domain;
    auto creation = engine.domains().create(config, domain);
    assert(creation == DomainStatus.success);
    auto start = domain.start();
    assert(start == DomainStatus.success);

    auto simulated = domain.advanceManual(16_666_667);
    assert(simulated == 16_666_667);
}
```

For complete examples of what the current engine exercises, see the [showcase](showcase.md) and the [Core API](api/core.html).
