# Sulfur Complete SDK Packaging

## Required capability

Provide a complete installable Linux Sulfur SDK package with modular and monolithic static/shared linking models, public pkg-config metadata, complete resources and a truthful distribution manifest.

## Blue Lava integration requirement

Blue Lava consumes packaged SDK artifacts copied from `../sulfur/dist/` into `external/sulfur/`. It must preserve the distribution directory structure and use the manifest plus pkg-config files for dependency resolution. Blue Lava development builds use modular shared libraries by default.

## Identified deficiency

The inspected `dist/` SDK version `0.26.1202` contains public headers and metadata only. Its manifest reports:

- `included_subsystems: []`
- `shared_libraries: []`
- `static_libraries: []`
- `artifacts: []`
- No distributed libraries.
- No `lib/pkgconfig/*.pc` files despite one source pkg-config template at `tools/distribution/pkgconfig/sulfur-core.pc`.
- No staged Sulfur license files or native resources.

Consequently, the SDK cannot support modular shared linking, modular static linking, monolithic shared linking or monolithic static linking. Blue Lava's acquisition script correctly rejects this incomplete package instead of inventing a partial SDK layout.

## Required distribution layout

The staged SDK should preserve a distribution-independent layout similar to:

```text
dist/
├── VERSION
├── manifest.json
├── include/sulfur/
├── lib/
│   ├── pkgconfig/
│   ├── modular shared libraries
│   ├── modular static archives
│   ├── monolithic shared libraries
│   └── monolithic static archives
└── share/sulfur/
    ├── licenses/
    └── resources/
```

Do not require Blue Lava to infer ABI names or transitive dependencies outside the manifest and pkg-config metadata.

## Required linking models

Provide all four implemented models as consistently isolated variants:

1. Modular shared libraries.
2. Modular static archives.
3. Monolithic shared libraries.
4. Monolithic static archives.

The implementations must not mix modular and monolithic objects. Modular packages must list only the public subsystem dependencies they require. Runtime and Event must not gain Vulkan, Windowing or graphics dependencies merely for modular headless use.

## Manifest requirements

The manifest must identify:

- Distribution version and source revision.
- Target operating system and architecture.
- Distribution model.
- Included subsystems.
- Public header paths.
- Shared and static artifact paths.
- pkg-config metadata paths.
- Resource paths.
- License paths.
- Every artifact's checksum and linking model.
- Compatibility metadata sufficient to reject mismatched SDK variants.

## pkg-config requirements

Stage valid pkg-config metadata for each modular subsystem and supported monolithic package. Metadata must provide correct:

- `prefix`, `libdir`, and `includedir` values.
- `Libs` and `Libs.private` values.
- Transitive public subsystem dependencies.
- Static-only dependencies through `-static` metadata where appropriate.

The staged paths must work with `PKG_CONFIG_PATH=<sdk>/lib/pkgconfig` without copying or modifying the SDK.

## Resources and licenses

Include applicable native resources and license notices under `share/sulfur/`. Preserve third-party attribution and binary resource requirements. Resource paths must be discoverable from manifest metadata and remain independent of the selected linkage model.

## Runtime distribution implications

Keep the complete SDK in development distributions. Game-build functionality must later derive the smallest required runtime library and resource set from the manifest and pkg-config graph. It must not copy the entire development SDK into ordinary runtime distributions by default.

## Shared-library requirements

Each distributed shared library should:

- Use a stable SONAME and versioned filename.
- Declare only true direct Sulfur dependency relationships.
- Export only the intended public ABI.
- Install into the SDK `lib/` directory without relative-runpath assumptions.
- Provide an import strategy that works for static and shared variants on Linux and anticipated Windows/Android packaging.

## Validation

From outside the Sulfur source repository, validate acquisition and linking for:

- Modular shared Status, Event and Runtime.
- Modular static Status, Event and Runtime.
- Monolithic shared SDK use.
- Monolithic static SDK use.
- D ImportC/native ABI consumers.
- Native D callbacks implemented across the C ABI.
- Repeated headless Event/Runtime creation and destruction.
- pkg-config-only compiler/linker discovery.
- Mismatched implementation rejection.
- Distribution resource and license completeness.

## Acceptance criteria

- `sulfur/dist/manifest.json` truthfully describes every staged artifact.
- `dist/lib/pkgconfig/*.pc` exists and validates.
- All modular and monolithic libraries exist for supported static/shared combinations.
- Headers, resources and licenses are complete.
- The SDK can be acquired and linked without a Sulfur source checkout.
- Blue Lava can select modular shared libraries by default and retain future static/monolithic options.
