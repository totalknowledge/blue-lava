# Blue Lava Project Structure, Cooking, Expansions and Mods

Blue Lava separates **authoring source projects** (individual editable files under `project/`) from **cooked Wardrobe content packages** (read-only Wardrobe databases under `build/` in development and `content/` + `mod/` in production bundles). Games, official expansions, and community mods all share the exact same content package architecture, manifest model, discovery, dependency resolution, and resource override infrastructure.

## Development Project Structure

```text
my-game/
    project.json
    project/
        game/
            manifest.json
            asset/
            scene/
            domain/
            entity/
            prefab/
            component/
            system/
            script/
            shader/
            audio/
            video/
            input/
            ui/
            cutscene/
            configuration/
            persistence/
            module/
        expansion/
            northern-reaches/
                manifest.json
                ...
        mod/
            enhanced-weather/
                manifest.json
                ...
    build/
        content/
            game/
                <gameDatabaseName>/        # e.g. my-game/ or resources/
            expansion/
                northern-reaches/
                    northern-reaches/
        mod/
            enhanced-weather/
                enhanced-weather/
        .cook-state/
```

- Singular directory and category names are used throughout.
- Packages only need directories for the categories they contain.
- Native assets (`asset/`, `scene/`, `audio/`, `video/`) and non-JSON media remain in their native source formats; Blue Lava authored definitions (`manifest.json`, `prefab/*.json`, `domain/*.json`, `configuration/*.json`, `script/*.json`, `shader/*.json`, `input/*.json`, `ui/*.json`, `cutscene/*.json`, `component/*.json`, `system/*.json`) use human-editable JSON.
- Standalone expansion and mod projects are supported via a top-level `project/manifest.json` referencing an external base game (`externalBaseGamePath` in `project.json`).

## Configurable Wardrobe Database Naming

Wardrobe is the storage engine, never the hard-coded database name:

- `ProjectConfig.gameDatabaseName` defaults to `projectIdentifier` and can be set to any valid identifier such as `"resources"`.
- Expansion and mod database names default to their package identifiers and can be customized via `expansionDatabaseNames` / `modDatabaseNames`.
- Each Wardrobe database directory stays intact as a single content package finalized with `wardrobe_close_checked` for immediate shared `WARDROBE_READ_ONLY` opens.

## Shared Cooking Library (`//cooking:bluelava_cooking`)

`bluelava.cooking` is an MIT-licensed library reusable by Development Player, Builder, Designer, and CI without duplicating logic:

- **`project_model.d`**: Loads `project.json` and discovers multi-package or standalone source layouts.
- **`source_parser.d`**: Parses editable JSON source definitions into Core's authoritative `GameManifest`, `ConfigurationLayer`, `DomainConfig`, `Prefab`, `ScriptDefinition`, `ShaderDefinition`, `InputDefinitionDocument`, `UiDefinition`, `CutsceneDefinition`, and structured BSON records, reusing Core and module validators.
- **`cooker.d` (`ContentCooker`)**:
  - **Incremental SHA-256 cooking** (`sulfur_sha256_single`): Tracks file hashes, manifest hash, config/database name, compiler/engine version, and dependency manifest hashes under `build/.cook-state/`. Unchanged packages are reused with zero recooking.
  - **Staged atomic updates & failure recovery**: Cooks into an isolated staging directory, finalizes with `wardrobe_close_checked`, and swaps into place only on complete success. Failed cooks leave previously valid databases untouched and never mutate an open read-only database.
  - **Shader & script handling**: Compiles GLSL sources to SPIR-V via `glslc` + `spirv-val` when needed, stores precompiled `.spv` directly, preserves `.js`/`.py` source scripts for source runtimes, and stores `.wasm` compiled artifacts directly.
  - **Integrity generation**: Produces `@integrity:manifest` (`SignedContentManifest` with SHA-256 digests and optional external Ed25519 signature via `ContentSignerDelegate`).
  - **Bundle assembly (`ContentCooker.assembleBundle`)**: Produces the production layout (`content/game/<dbName>/`, `content/expansion/<id>/<dbName>/`, `mod/<id>/<dbName>/`, optional `resources/`) without copying `project/` source files or `.cook-state/`.
- **`live_updater.d` (`DevelopmentLiveUpdater`)**: Detects source changes during interactive development, cooks incrementally into staged databases, swaps read-only `ResourceProvider` handles via `ContentPackageManager.reloadPackageProvider`, invalidates affected `ResourceCache` entries, and reports `requiresRestart` when manifest, domain, or native module changes cannot be hot-swapped safely.

## Production vs. Development Player

- **Production binaries** (`//player:bluelava-player`, `//player:bluelava-player-headless`) have **zero dependency on `//cooking`** or shader compilers. They discover bundled content via `--content-root` (or auto-discovered `<exeDir>/content` + `<exeDir>/mod`), validate manifests and Ed25519 signatures (`--publisher-key`), resolve dependencies, load user `PackageActivationPreferences`, and explicitly reject `--project` and `--dev-trust`.
- **Development binaries** (`//player:bluelava-player-dev`, `//player:bluelava-player-dev-headless`) link `//cooking:bluelava_cooking`, cook `--project PATH` just-in-time into `build/`, execute through the exact same Player package discovery and activation pipeline, and poll `DevelopmentLiveUpdater` on Sulfur Runtime ticks (`--live-reload-interval-ms`, `--no-live-reload`) to reload updated assets and definitions while surviving live cooking failures.

## Content Package Management, Overrides, Security & Persistence

- **Core (`bluelava.core.content_package`)**: `EngineContext.packages()` owns `ContentPackageManager`, library-neutral `ContentPackageBackend` (implemented by `WardrobePackageBackend`), deterministic Kahn topological dependency/conflict/version resolver (`resolveContentPackages`), optional `PackageEntitlementValidator`, and Sulfur `"package_lifecycle"` events.
- **Resource Overrides (`bluelava.core.resource`)**: Explicit package-qualified references (`frontier://@asset:sky.txt`, `northern-reaches://@asset:sky.txt`) resolve unambiguously without override. Logical overridable references (`content://...`, `game://...`) resolve in validated package precedence order under `GameManifest.overridePolicy` (`allowOverrides`, `allowedCategories`, `protectedResources`, `allowedPackages`). `ContentTrust` checks the **winning supplying package's** `ContentOrigin`, preventing mods from inheriting base game trust.
- **Configuration & Preferences**: Expansions may supply only `officialContent` layers; mods may supply only `modification` layers. User activation preferences persist in the writable user preferences database (`@package_preference:<gameId>`) or `userPreferences` configuration layer.
- **Scripting (`scripting.api.packages`)**: Off by default per PD-1; when granted, `ScriptPackageApi` exposes discovery, status, verification, ordering, and activation/deactivation requests without exposing raw Wardrobe handles.
- **Persistence**: Saves stamp active game/expansion/mod versions (`contentDependencies`) and `packageActivationOrder`, honoring `PersistenceScopeDefinition.missingPackagePolicy` without silently discarding authoritative state or authorizing executable content.

## End-to-End Example Project

See `examples/content_packages/frontier/` and `//examples/content_packages:content_packages_example_test` for a complete file-based base game, official expansion (`northern-reaches`), and community mod (`enhanced-weather`) exercised with both `bluelava-player-dev-headless` and production `bluelava-player-headless`.

For day-to-day project execution, validation, cooking, cleaning, and production bundle building, see the command-line tool guide in `docs/cli.md` (`//cli:bluelavacli`).
