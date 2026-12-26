# Engine source

## Repository map

| Folder | Contents |
| --- | --- |
| `core/` | Domains, entities, components, systems, manifests, configuration, scripting policy, native module loading |
| `modules/` | Optional capabilities: audio, cutscene, graphics, input, math, network, physics, scene, shader, ui, video, window |
| `integrations/` | Sulfur (native runtime) and Wardrobe (storage) bindings |
| `application/`, `player/`, `server/`, `admin/` | Shared application host, Player, dedicated Server, Server Admin |
| `cooking/`, `cli/`, `designer/` | Content cooking, `bluelavacli`, the graphical editor |
| `include/bluelava/module.h` | C interface for native modules |
| `website/` | The published documentation, written directly as HTML |

Read `ARCHITECTURE.md` before a change that crosses these boundaries. Core must not depend on a module's provider. The runtime is MIT-licensed and must not depend on the GPL tools in `cli/`, `cooking/` and `designer/`.

## Build and test

Use Bazel 9.3.3 or Bazelisk.

```bash
bazel build //...
bazel test //...
bazel test //core:bluelava_core_test
bazel run //player:bluelava-player-headless -- --frames 10
```

- **Linux** needs Clang, Python 3, pkg-config and binutils. The build uses LDC 1.43.0.
- **Windows** needs Git for Windows, Visual Studio 2026 C++ Build Tools with the Windows SDK, LLVM, Python 3 and the Rust MSVC toolchain. The Sulfur SDK does not link with Visual Studio 2022. Run `bazelisk build --config=release //...`, and add `--enable_runfiles` to test commands.
- Bazel downloads the Sulfur SDK, which must be 0.26.1225 or newer.
- Many tests assume Linux paths, `.so` modules or sandbox workers and fail on Windows without any change. Compare with an unmodified checkout before blaming an edit. D also stops a module at its first failing `unittest`, so check that a new test ran.

## Embed Core

Create an `EngineContext`, add a domain and step it. The [embedding example](https://totalknowledge.github.io/blue-lava/getting-started.html#embed-a-headless-domain) is a complete program. Destroy the context when finished. Importing `bluelava.core` brings in the public Core modules.

## Native modules

Use a native module only when scripts and the existing capabilities cannot do the job.

1. Include `bluelava/module.h` and export the function named by `BLUELAVA_MODULE_ENTRY`, which is `bluelava_module_entry`.
2. Report the ABI version `BLUELAVA_MODULE_ABI_VERSION` and a descriptor with the module's identifier, version and supported environments.
3. Never pass D classes or runtime objects across the interface.
4. Load it during development with `bluelavacli run my-game --module PATH`, or place it in `project/game/module/` to cook it into the game as `@module:<name>`.

Windows builds cook only `.dll` files from `module/`. Linux builds skip `.dll` files. A project can hold both under the same name. Native modules need authorization to load, and restoring a save never grants it.

## Documentation

When a change affects users, update the matching page in `website/`, plus `website/changelog.html` and `project.md`, which becomes the release notes. The version is set in `MODULE.bazel` and `core/source/bluelava/core/module_descriptors.d`.
