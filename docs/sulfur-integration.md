# Sulfur Native Integration

## Interoperability decision

Blue Lava uses direct D declarations with LDC and Bazel for the initial Sulfur bindings. LDC successfully consumed the representative Status, Event and Runtime C headers in an ImportC compilation check, but the integration package uses direct `extern(C)` declarations for this initial ABI boundary.

This choice avoids maintaining headers through a wrapper library and keeps declarations limited to Status, Event and Runtime. Generated bindings and additional ImportC-based integration may be evaluated as later bindings expand.

Native ABI declarations are in `integrations/sulfur/source/bluelava/sulfur/native/package.d`. The public package namespace is `bluelava.sulfur`.

## Acquisition

Acquire the complete packaged Sulfur SDK from the Blue Lava repository root:

```bash
./tools/acquire-sulfur.sh
```

Dependency locations are configurable:

```bash
./tools/acquire-sulfur.sh --source /path/to/sulfur --destination /path/to/artifacts
```

The default source is `../sulfur/dist/` and the default destination is `external/sulfur/`. Acquisition preserves the SDK distribution structure, headers, shared libraries, static archives, optional monolithic libraries, resources, licenses and metadata.

The script validates `manifest.json`, `VERSION`, public headers, pkg-config metadata and the manifest artifact lists before replacing the existing acquired SDK. Missing or incompatible SDK content is reported as an acquisition error.

`external/` is excluded from Git. The source Sulfur repository is not modified.

## Library layout

```text
external/sulfur/
├── VERSION
├── manifest.json
├── include/sulfur/
├── lib/
│   ├── pkgconfig/
│   ├── modular libraries and archives/
│   └── monolithic libraries and archives/
└── share/sulfur/
    ├── licenses/
    └── resources/
```

Blue Lava development builds use modular shared Sulfur libraries by default. The integration retains future support for modular shared, modular static, monolithic shared and monolithic static linking through manifest/pkg-config metadata. Blue Lava will not mix implementations between these models.

No Vulkan, Windowing, Graphics, UI or Audio library is required for the Status, Event and Runtime integration.

## Linking models

`modular-shared` is the Blue Lava development default. Future build tooling may independently select:

- modular shared libraries;
- modular static archives;
- monolithic shared libraries;
- monolithic static archives.

The selected model must be resolved from the distributed manifest and pkg-config metadata. A build must reject SDK entries that combine incompatible modular and monolithic implementations.

## Build and test

Use Bazel labels rather than package-local DUB commands:

```bash
bazel build //integrations/sulfur:bluelava_sulfur
bazel test //integrations/sulfur:bluelava_sulfur_test
bazel build --config=release //integrations/sulfur:bluelava_sulfur
bazel test --config=release //integrations/sulfur:bluelava_sulfur_test
```

The native test creates and destroys Event contexts and Runtime contexts, registers an Event handler and a Runtime phase hook implemented in D, executes runtime and event operations, checks native error values and repeats resource cleanup.

## Existing core

Use Bazel labels for core build and tests:

```bash
bazel build //core:bluelava_core
bazel test //core:bluelava_core_test
bazel build --config=release //core:bluelava_core
bazel test --config=release //core:bluelava_core_test
```

## Wardrobe Native Integration

Acquire the packaged Wardrobe client with:

```bash
./tools/acquire-wardrobe.sh
./tools/acquire-wardrobe.sh --source /path/to/wardrobe --destination /path/to/artifacts
```

The default source is `../wardrobe/target/dist/` and the default destination is `external/wardrobe/`. The acquisition preserves the public header, shared library, static archive, license files and `BUILD-INFO`, and validates the x86-64 library ABI.

Wardrobe is optional. Core and Sulfur-only targets do not depend on `@wardrobe_sdk`. Wardrobe targets use `@wardrobe_sdk//:wardrobe_client_shared` by default and preserve a static target for explicit static linking.

Build and test the integration with:

```bash
bazel build //integrations/wardrobe:bluelava_wardrobe
bazel test //integrations/wardrobe:bluelava_wardrobe_test
bazel build --config=release //integrations/wardrobe:bluelava_wardrobe
bazel test --config=release //integrations/wardrobe:bluelava_wardrobe_test
```

Set `LD_LIBRARY_PATH=external/wardrobe/lib:external/sulfur/lib` for direct execution of development binaries when the packaged shared libraries are not located by the system loader.
