# Blue Lava

Blue Lava is a modular, general-purpose game and interactive simulation engine built on Sulfur and Wardrobe.

## Status

The initial repository, compilable `bluelava-core` D library, reusable `EngineContext` lifecycle and engine-context-owned Domain Management are implemented. Module registries and domain lifecycle support are implemented; entity systems, spatial management and Wardrobe integration remain future work.

## Foundations

- Sulfur provides application runtime, rendering, mathematics, physics, scene management, windowing, input, UI, audio, networking and language embedding.
- Wardrobe provides structured persistence and resource storage. It is the planned foundation for project storage, distributed content, binary resources, compiled artifacts, configuration and persistent state.

Blue Lava is independent of both foundations. Dependency locations will remain configurable; the sibling repositories are not modified or copied into this repository.

Native interoperability will prefer D ImportC for Sulfur public headers and direct linking against Sulfur compiled libraries. Direct `extern(C)` declarations or generated bindings will be used only where direct header consumption is unsuitable. No native wrapper or binding is implemented yet.

The intended engine architecture supports 2D, 2.5D, 3D and mixed-dimensional domains without separate dimensional cores. Sulfur's coordinate systems, reference frames, unit scaling and spatial transformations will be used at domain or spatial-context boundaries. Spatial implementation is not part of the current initial core.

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

Blue Lava uses D and the LDC LLVM compiler. Bazel 9.3.3 with Bzlmod and `bazel-contrib/rules_d` is the sole build, test and dependency system. Git is the source-control system. Linux is the initial development platform, while the architecture accommodates Windows and Android.

## Development prerequisites

```bash
sudo apt install bazel bazelisk ldc clang pkg-config
```

## Build and test

Blue Lava uses Bazel 9.3.3, Bzlmod and `bazel-contrib/rules_d` with LDC 1.43.0.

Build and test all registered targets:

```bash
bazel build //...
bazel test //...
```

Build or test individual targets with standard Bazel labels:

```bash
bazel build //core:bluelava_core
bazel test //core:bluelava_core_test
bazel build //integrations/sulfur:bluelava_sulfur
bazel test //integrations/sulfur:bluelava_sulfur_test
```

Debug and release configurations:

```bash
bazel build --config=debug //...
bazel build --config=release //...
bazel test --config=debug //...
bazel test --config=release //...
```

Clean and inspect the target graph:

```bash
bazel clean
bazel query //...
```

The complete packaged Sulfur SDK must be acquired separately:

```bash
./tools/acquire-sulfur.sh
```

Acquisition preserves `../sulfur/dist/` under `external/sulfur/`, including headers, libraries, pkg-config metadata, resources, licenses and manifest data. It does not compile or modify Sulfur.

Blue Lava development builds use Sulfur modular shared libraries by default. Modular static and optional monolithic configurations remain future native linking choices and must not be mixed.

Acquired dependencies remain under `external/` and are not downloaded or updated by ordinary builds. A complete SDK is required for native Sulfur targets.

## Initial public API

The `bluelava.core` module provides `coreVersion()`, currently returning `0.1.0`, and `EngineContext` for independent headless runtime lifecycles.

An engine context supports named execution configuration, initialization, manual ticks, runtime-run modes, runtime phase callbacks, event registration and dispatch, stop requests and deterministic shutdown. It also owns independent in-memory module and type registries and a DomainManager for creating, enumerating, starting, pausing, resuming, stopping and destroying independent Domains.

Domains maintain independent lifecycle and simulation state, fixed-variable-manual stepping, time scaling and update frequencies. Active modules may maintain per-Domain state and participate in ordered lifecycle operations. Domain resources prevent module unloading until cleanup completes. Domain creation does not initialize graphics, devices, windowing, audio, networking or database state.

## Licensing

Blue Lava uses component-specific licensing. MIT covers redistributable runtime components and reusable development libraries. GPL-3.0-or-later covers development-only tooling. See `LICENSE.md` and `LICENSES/` for complete terms.

The GPL license of development tooling does not apply to independently created game content, assets or scripts.

## Future build and distribution infrastructure

Future automation may use GitHub Actions for builds and testing, versioned Linux and Windows releases, Android packages, checksums and signing, and separate runtime and development-tool distributions. Dependency acquisition for Sulfur and Wardrobe will remain explicit and configurable.

GitHub Actions workflows and release jobs are not implemented as part of the initial repository setup.
