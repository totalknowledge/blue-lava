# Sulfur Native Integration

## Interoperability decision

Blue Lava consumes Sulfur directly through D ImportC from the public C headers in the acquired SDK. The minimal `sulfur_bindings.c` translation unit includes only generic headers: `<sulfur/status.h>`, `<sulfur/event.h>`, `<sulfur/runtime.h>`, `<sulfur/scheduler_native.h>`, `<sulfur/input.h>`, `<sulfur/window.h>`, `<sulfur/graphics_scene.h>`, `<sulfur/ui.h>`, `<sulfur/format.h>`, `<sulfur/format/asset.h>`, `<sulfur/format/scene_document.h>`, `<sulfur/scene.h>`, `<sulfur/math/transform.h>`, `<sulfur/math/hash.h>`, `<sulfur/execution_policy.h>`, `<sulfur/embed.h>`, `<sulfur/embed/binding.h>`, `<sulfur/embed/runtime.h>`, `<sulfur/cache.h>` and `<sulfur/compute.h>`. No format-specific (X3D, glTF, model) or language-specific (WebAssembly, JavaScript, Python, Java) header is included: Sulfur selects the format loader and the language adapter. Including a header only declares its functions; a target links only the Sulfur libraries it depends on. D imports this module directly; Blue Lava does not translate, copy, or wrap these declarations.

The public package namespace remains `bluelava.sulfur`. Sulfur declarations are namespaced by the imported C headers and retain their native C names.

## rules_d ImportC support

rules_d 0.13.1 accepts only `.d` and `.di` sources and does not propagate CcInfo compilation contexts into D actions. Blue Lava applies two tracked unified-diff patches through a Bzlmod `single_version_override`:

- `tools/rules_d-providers.patch` extends DInfo with native header and include-directory propagation.
- `tools/rules_d-importc-compile.patch` permits `.c` sources, extracts CcInfo headers and include directories, passes `-P-I` to LDC for C preprocessing, declares native headers as action inputs, and sets `CC`/`CPP` for the sandboxed preprocessor.

The patch is intentionally limited to ImportC support. It does not replace rules_d linking or compilation behavior.

## SDK acquisition and linking

`tools/acquire-sulfur.sh` copies a Sulfur distribution (`../sulfur/dist/` by default, or `--source`) to `external/sulfur/` and generates `external/sulfur/BUILD.bazel` from the distribution's module manifest. Each Sulfur module becomes `@sulfur_sdk//:sulfur_<module>`, which links that library and every library it requires transitively, and `@sulfur_sdk//:sulfur_<module>_runfiles`, which ships them. `sulfur_headers` carries the public headers and `sulfur_embed_workers` the sandbox workers. Sulfur loads optional adapters, such as the X3D scene adapter and the Embed language adapters, from libraries the executable links: a target that needs one depends on it (for example `@sulfur_sdk//:sulfur_format_x3d` or `@sulfur_sdk//:sulfur_embed_javascript`), not only on its runfiles. Blue Lava never builds Sulfur implementation sources.

Headers and libraries come from the same acquired SDK distribution. Header changes participate in Bazel action dependencies and invalidate affected D targets.

## Resource resolution

Each `ResourceProviderRegistry` registers a Sulfur asset provider for a scheme of its own, `bluelava-resource-<n>`, with `sulfur_asset_provider_register` when it is created, and unregisters it when it is destroyed. `nativeLocation(identifier)` names a resource as `<scheme>://<provider>/<percent-encoded resource path>`. Sulfur resolves relative references against that location with its own URL rules and asks the registry's provider callback for the result, so Blue Lava has no resolver callbacks and no cache of its own. The callback refuses a reference that leaves the source document's scheme, provider or drawer. Because Sulfur caches records by location, separate registries never share records.

Native callback-owned resource bytes are allocated outside the D GC and released exactly once through `sulfur_asset_resource.release`. Empty and oversized resources are refused using Sulfur's byte limit.

## Wardrobe

Wardrobe remains optional. Its public `wardrobe-client.h` is consumed through `wardrobe_bindings.c` and the precompiled Wardrobe client library. `WardrobeResourceProvider` executes canonical BSON commands (`wardrobe_cabi_execute_bson`) using native BSON binary (`0x05`) payloads for resources and dynamic native modules, existence queries (`ReturnShape::Exists`), metadata projections, and structured `GameManifest` and `ConfigurationLayer` records.

## Build and test

```bash
bazel build //...
bazel test //...
bazel build --config=release //...
bazel test --config=release //...
```
