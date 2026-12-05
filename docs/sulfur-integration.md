# Sulfur Native Integration

## Interoperability decision

Blue Lava consumes Sulfur directly through D ImportC from the public C headers in the acquired SDK. The minimal `sulfur_bindings.c` translation unit includes `<sulfur/status.h>`, `<sulfur/event.h>`, `<sulfur/runtime.h>`, `<sulfur/input.h>`, `<sulfur/window.h>`, `<sulfur/graphics_scene.h>` used by scene presentation, `<sulfur/ui.h>`, `<sulfur/format/asset.h>`, `<sulfur/format/gltf.h>`, `<sulfur/scene.h>`, `<sulfur/format/model.h>`, `<sulfur/format/x3d_static_scene.h>` used by the scene module, `<sulfur/execution_policy.h>`, `<sulfur/cache.h>`, and the Embed headers `<sulfur/embed.h>` and `<sulfur/embed/{binding,runtime,webassembly,javascript,python,java}.h>` used by scripting (see `docs/scripting.md`). Including a header only declares its functions; a target links only the Sulfur libraries it depends on. D imports this module directly; Blue Lava does not translate, copy, or wrap these declarations.

The public package namespace remains `bluelava.sulfur`. Sulfur declarations are namespaced by the imported C headers and retain their native C names.

## rules_d ImportC support

rules_d 0.13.1 accepts only `.d` and `.di` sources and does not propagate CcInfo compilation contexts into D actions. Blue Lava applies two tracked unified-diff patches through a Bzlmod `single_version_override`:

- `tools/rules_d-providers.patch` extends DInfo with native header and include-directory propagation.
- `tools/rules_d-importc-compile.patch` permits `.c` sources, extracts CcInfo headers and include directories, passes `-P-I` to LDC for C preprocessing, declares native headers as action inputs, and sets `CC`/`CPP` for the sandboxed preprocessor.

The patch is intentionally limited to ImportC support. It does not replace rules_d linking or compilation behavior.

## SDK acquisition and linking

Acquisition remains from `../sulfur/dist/` to `external/sulfur/`. The SDK supplies public headers and precompiled modular shared or static libraries. `@sulfur_sdk//:sulfur_modular_shared` is the development default. `tools/acquire-sulfur.sh` also generates `@sulfur_sdk//:sulfur_embed_shared` and one `sulfur_embed_<language>_shared` target per Sulfur Embed adapter, so applications link only the language runtimes they use. It also generates `@sulfur_sdk//:sulfur_window_shared` and `@sulfur_sdk//:sulfur_ui_shared` for the window, input and UI modules, `@sulfur_sdk//:sulfur_format_x3d_shared` (with `sulfur_format_x3d_shared_runfiles`) for the scene module, which links Sulfur's X3D library and the scene audio and embed libraries it needs but no Vulkan library, `@sulfur_sdk//:sulfur_graphics_shared` (with `sulfur_graphics_shared_runfiles`) for the offscreen-only graphics provider of the headless Player, which links Sulfur Graphics and Compute but not Sulfur Window, and reads the shared-library version from the acquired `libsulfur-core.so.N` instead of assuming one. Static targets can be selected explicitly later. Blue Lava never builds Sulfur implementation sources.

Headers and libraries come from the same acquired SDK distribution. Header changes participate in Bazel action dependencies and invalidate affected D targets.

## Resource resolution

Blue Lava's `ResourceProviderRegistry` is the userdata owner passed to Sulfur asset callbacks. Direct resolution and relative resolution use only registered providers. Relative identifiers retain the source provider or location and reject absolute paths, traversal, and unauthorized provider boundaries. Zero-size and oversized resources are rejected using Sulfur's supplied byte limit.

Native callback-owned resource bytes are allocated outside the D GC and released exactly once through `sulfur_asset_resource.release`. A single native owner holds data, resolved, and effective location strings until Sulfur releases the resource.

## Wardrobe

Wardrobe remains optional. Its public `wardrobe-client.h` is consumed through `wardrobe_bindings.c` and the precompiled Wardrobe client library. `WardrobeResourceProvider` executes canonical BSON commands (`wardrobe_cabi_execute_bson`) using native BSON binary (`0x05`) payloads for resources and dynamic native modules, existence queries (`ReturnShape::Exists`), metadata projections, and structured `GameManifest` and `ConfigurationLayer` records.

## Build and test

```bash
bazel build //...
bazel test //...
bazel build --config=release //...
bazel test --config=release //...
```
