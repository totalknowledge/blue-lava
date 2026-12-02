# Blue Lava

Blue Lava is a modular, general-purpose game and interactive simulation engine built on Sulfur and Wardrobe.

## Status

The initial repository and compilable `bluelava-core` D library are implemented. Engine contexts, module registries, entity systems, lifecycle coordination, Sulfur integration and Wardrobe integration are planned and are not yet implemented.

## Foundations

- Sulfur provides application runtime, rendering, mathematics, physics, scene management, windowing, input, UI, audio, networking and language embedding.
- Wardrobe provides structured persistence and resource storage. It is the planned foundation for project storage, distributed content, binary resources, compiled artifacts, configuration and persistent state.

Blue Lava is independent of both foundations. Dependency locations will remain configurable; the sibling repositories are not modified or copied into this repository.

Native interoperability will prefer D ImportC for Sulfur public headers and direct linking against Sulfur compiled libraries. Direct `extern(C)` declarations or generated bindings will be used only where direct header consumption is unsuitable. No native wrapper or binding is implemented yet.

The intended engine architecture supports 2D, 2.5D, 3D and mixed-dimensional worlds without separate dimensional cores. Sulfur's coordinate systems, reference frames, unit scaling and spatial transformations will be used at world or spatial-context boundaries. Spatial implementation is not part of the current initial core.

## Architecture

- `core/` — reusable engine library.
- `player/` — planned generic modular game runtime.
- `server/` — planned headless server runtime.
- `designer/` — planned graphical development environment.
- `builder/` — planned project and distribution builder.
- `patcher/` — planned installation, update and repair tooling.
- `cli/` — planned development and validation CLI.
- `modules/` — optional runtime and third-party capabilities.
- `sdk/` — public interfaces and third-party development support.
- `integrations/sulfur/` — planned Sulfur integration boundary.
- `integrations/wardrobe/` — planned Wardrobe integration boundary.
- `examples/`, `tests/`, `benchmarks/` and `docs/` — examples and validation infrastructure.

These directories represent architectural boundaries. Only implemented components are added; remaining components are introduced when their functionality is requested.

## Technology

Blue Lava uses D and the LDC LLVM compiler. DUB is the initial build and package system. Git is the source-control system. Linux is the initial development platform, while the architecture accommodates Windows and Android.

## Development prerequisites

```bash
sudo apt install ldc dub
```

## Build and test

Run the initial core package operations from `core/`:

```bash
dub build --compiler=ldc2
dub build --compiler=ldc2 --build=release
dub test --compiler=ldc2
```

## Initial public API

The `bluelava.core` module provides `coreVersion()`, currently returning `0.1.0`. This minimal declaration verifies that the library package compiles and can be consumed.

## Licensing

Blue Lava uses component-specific licensing. MIT covers redistributable runtime components and reusable development libraries. GPL-3.0-or-later covers development-only tooling. See `LICENSE.md` and `LICENSES/` for complete terms.

The GPL license of development tooling does not apply to independently created game content, assets or scripts.

## Future build and distribution infrastructure

Future automation may use GitHub Actions for builds and testing, versioned Linux and Windows releases, Android packages, checksums and signing, and separate runtime and development-tool distributions. Dependency acquisition for Sulfur and Wardrobe will remain explicit and configurable.

GitHub Actions workflows and release jobs are not implemented as part of the initial repository setup.
