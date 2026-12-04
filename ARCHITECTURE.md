# Blue Lava Architectural Decisions

This file records the architectural decisions made for Blue Lava and the ones still waiting for confirmation. Read it before changing module boundaries, adding a module, or changing how Blue Lava reaches Sulfur. Add a new entry when a decision is made, and move a pending entry to accepted only when the project owner confirms it.

`docs/architecture.md` describes how the current code works. This file records why it is shaped that way and where new work belongs.

## Accepted decisions

### AD-1. Sulfur first

Keep as much functionality in Sulfur as possible. Blue Lava consumes Sulfur's public C API and adds game-specific and simulation-specific behavior on top of it.

- Codex makes all changes inside Sulfur. Blue Lava agents do not edit `../sulfur`.
- When Sulfur is missing something Blue Lava needs, write a numbered proposal in `sulfur-requests/` that names the missing capability, the proposed public API, and the Blue Lava code waiting for it.
- Blue Lava code that waits on a requested Sulfur API stays in the tree behind a Bazel target tagged `manual`, so `bazel build //...` stays green until the API ships.

### AD-2. Applications select, Core coordinates, modules implement, Sulfur provides

```text
  Player        Server        Designer          applications: choose capabilities
     \             |             /
      Blue Lava Core                            module selection, activation,
                                                dependencies, ownership, lifecycle
           |
  Optional Blue Lava modules                    graphics, scene, window, input,
                                                physics, animation, audio, UI, network
           |
  Sulfur (default)  |  alternative libraries    native implementations
```

- An application asks Core for capabilities, such as `bluelava.window` or `bluelava.ui`. It does not know how Sulfur initializes Vulkan, creates a window, or opens an audio context.
- Core owns access to the Sulfur Runtime, Events, Scheduler, resource caching and asset resolution. Core resolves which module provides each requested capability, orders dependencies, activates the modules, and tears them down in reverse order.
- Core does not contain the Sulfur integrations for optional subsystems. Each optional subsystem is a runtime module that initializes and manages its own Sulfur subsystem.
- Sulfur is the default implementation of every module. A different library can provide the same capability through its own module without changing the Player.

### AD-3. Responsibility breakdown

| Sulfur capability | Blue Lava owner |
| --- | --- |
| Runtime | Core |
| Events | Core |
| Scheduler | Core |
| Resource caching | Core (consumes Sulfur's cache, see AD-9) |
| Asset resolution | Core |
| Language embedding | Core scripting integration (see AD-10) |
| Mathematics | Used wherever needed |
| Graphics | Graphics module |
| Scene management | Scene module |
| Windowing | Window module |
| Input | Input module |
| Physics | Physics module |
| Animation | Animation module |
| Audio | Audio module |
| UI | UI module |
| Networking | Network module |

### AD-4. Capabilities and providers

- A capability is a stable string identifier in the `bluelava.` namespace, such as `bluelava.window`, `bluelava.input` and `bluelava.ui`. Each module's `api` package exports its capability identifier and any library-neutral interface.
- A provider is a module whose `ModuleDescriptor` lists the capability in `providedCapabilities`. Provider identifiers name the capability and the library, such as `bluelava.window.sulfur`.
- `ModuleRegistry.activateCapabilities` activates the provider for each requested capability. When more than one provider is registered for a capability, the application chooses one with `ModuleRegistry.selectCapabilityProvider`. An unselected capability with several providers is rejected as ambiguous rather than picked silently.
- `ModuleRegistry.capabilityProvider` returns the active module for a capability. Applications cast it to the capability's library-neutral interface, such as `WindowCapability`.
- A failed `activateCapabilities` call deactivates every module it activated, so a partial capability set is never left running.
- Library-specific modules may depend on each other directly. The Sulfur UI module requires the Sulfur window and input modules because Sulfur UI renders into Sulfur window frames. Replacing the UI library therefore means supplying the UI provider and the providers it requires.

### AD-5. Module layout

Each runtime module lives in `modules/<name>/` and has separate Bazel targets:

- `<name>_api`: capability identifier, request structures and library-neutral interfaces. It does not depend on Sulfur, so alternative providers and applications can use it alone.
- `<name>_sulfur`: the Sulfur provider. It depends on Core, the module's `api` target, and only the Sulfur SDK libraries it uses.

Alternative providers add their own `<name>_<library>` target. Modules are added when there is work for them, not as empty directories.

### AD-6. Repository organization

```text
bluelava/
├── core/             headless engine library
├── player/           generic game runtime
├── server/           dedicated headless runtime (not started)
├── designer/         GPL development environment (not started)
├── modules/          optional runtime modules
│   ├── window/
│   ├── input/
│   └── ui/           (graphics, scene, physics, animation, audio, network to follow)
└── integrations/
    ├── sulfur/       Sulfur native bindings
    └── wardrobe/     Wardrobe storage integration
```

The Player and runtime modules are developed in parallel. Each Player feature that needs a Sulfur subsystem is built as a reusable module first.

### AD-7. Integrations supply bindings, modules link libraries

- `integrations/sulfur` holds one D ImportC translation unit, `sulfur_bindings.c`, that declares the Sulfur public headers Blue Lava uses. One translation unit keeps one D type per Sulfur handle, so Core and the modules can pass handles such as `sulfur_event_loop*` to each other without casts.
- Declaring a header does not link its library. Each module depends on the `@sulfur_sdk` target for the Sulfur libraries it calls, so a headless build never links windowing, graphics or UI.
- `integrations/wardrobe` holds the Wardrobe bindings and the Wardrobe resource provider. Wardrobe stays optional.

### AD-8. Module sets by application

| Module | Single-player game | Dedicated server | Headless scientific simulation |
| --- | --- | --- | --- |
| Core | ✓ | ✓ | ✓ |
| Graphics | ✓ | | |
| Scene | ✓ | Optional | Optional |
| Window | ✓ | | |
| Input | ✓ | | |
| Physics | ✓ | ✓ | ✓ |
| Audio | ✓ | | |
| UI | ✓ | | |
| Network | Optional | ✓ | Optional |
| Scripting | Optional | Optional | Optional |
| Wardrobe | Optional | Optional | Optional |

Execution environments enforce this at activation. The window, input and UI providers support only the `client` and `designer` environments, so a `server` or `headless` context cannot activate them.

### AD-9. Sulfur owns the generic resource cache

Sulfur owns the generic resource cache. Blue Lava consumes it and keeps game-specific resource identity, providers and lifetime policy. `<sulfur/cache.h>` now ships in the acquired SDK, and `core/source/bluelava/core/resource_cache.d` is part of `bluelava_core` (see AD-14).

### AD-10. Scripting is split between Sulfur and Core

Sulfur owns the language runtimes, adapter registration, execution contexts and permissions. Core exposes the `bluelava` script API as one language-neutral binding table. WebAssembly is enabled by default. JavaScript, Python and Java are configurable. See `docs/scripting.md`. The runtime targets are tagged `manual` until the Sulfur Embed targets are acquired.

### AD-11. Installed game content is a read-only Wardrobe database

- `openGameDatabase` (`integrations/wardrobe`, `bluelava.wardrobe.game_database`) opens a game database read-only, selects its manifest and validates it. It lives in the Wardrobe integration rather than the Player so the Server can load games the same way.
- The Player links the Wardrobe integration, because Wardrobe is the game content distribution mechanism. Core still does not depend on Wardrobe.
- The open database is registered with the context's `ResourceProviderRegistry` under `game`, which owns and closes it.
- Wardrobe currently takes an exclusive lock and may need WAL recovery even for read-only opens. Builders must checkpoint content before shipping it, and one installed game can be open in only one context at a time. See `wardrobe-requests/001-shared-read-only-access.md`.

### AD-12. The manifest decides activation and configuration

- `EngineContext.applyManifest` activates required modules and required capabilities as one unit. When any of them fails, it deactivates every module it activated and returns `invalidModuleRequirement`. Optional modules and optional capabilities then activate where a provider can run in the current execution environment, and are skipped otherwise.
- With a game loaded, the Player's capability set is the manifest's set plus any `--capability` values. The built-in client set applies only when no game is loaded.
- `applyStoredConfiguration` (`bluelava.wardrobe.game_database`) applies the layers stored in a Wardrobe database, ordered by scope and then by source identifier. It rejects any layer whose scope that database may not supply. Installed game content may supply only `gameDeveloper` and `officialContent` layers. The user preferences database, given with `--user-config`, may supply only `userPreferences` layers and is a separate storage boundary.
- The manifest title is the window title unless `--title` is given.

### AD-13. Prefab definitions are Wardrobe records

- Prefabs are stored as structured BSON records at `@prefab:<identifier>`, encoded beside manifests and configuration in `bluelava.wardrobe.manifest_store`.
- `WardrobeResourceProvider` implements Core's `PrefabProvider` directly, with no separate adapter class. Inheritance, validation and instantiation stay in Core's `PrefabRegistry`.
- `upsertPrefab` validates prefab structure before writing. It rejects relationships whose `externalTarget` is set, because runtime entity references have no meaning in stored content.
- The Player installs the game database as the context's prefab provider when it adopts the game.

### AD-14. Each EngineContext owns one resource cache

- `EngineContext.create` creates one `ResourceCache` over the context's `ResourceProviderRegistry`. `EngineConfig.resourceCacheBudgetBytes` sets its budget, and 0 means unlimited. A context whose cache cannot be created is not returned.
- The context registers a `SULFUR_RUNTIME_END_TICK` hook that collects the cache once per tick. Deferred release and budget eviction therefore run on Sulfur's runtime, not on a Blue Lava loop.
- `EngineContext.destroy` destroys domains, then modules, then the cache, then the resource providers. The cache never outlives the providers it reads. A cache that is still busy because handles are held is reported through `resourceCacheTeardownStatus()` rather than ignored.
- The Player reads game prefabs through `CachedPrefabProvider` over the game database, so prefab definitions are shared through Sulfur's cache.
- The SDK was re-acquired from Sulfur HEAD with Sulfur's own `./scripts/distribute`, run on a `git archive` snapshot outside `../sulfur`. No Sulfur file was changed, and the live working tree's uncommitted edits were not packaged.

### AD-15. Startup content is declared in the manifest and instantiated by Core

- `GameManifest.startupInstances` lists `StartupPrefabInstance` values (a startup domain identifier and a prefab identifier). Validation returns `invalidStartupInstance` when an instance names a domain that is not a startup domain, or has no prefab identifier.
- `EngineContext.applyManifest` activates modules, so component types exist, then creates startup domains, then instantiates the startup instances in declaration order through `PrefabRegistry`. Instances go only into domains created by that call, so applying a manifest twice does not duplicate content. A failed instantiation returns `startupInstantiationFailed`.
- Startup instances are stored in the Wardrobe manifest record.

### AD-16. The Player discovers native modules before applying the manifest

- `registerNativeModules` (Player) registers each `--module PATH` through `NativeLibrary` and the versioned C ABI. It then registers every module stored in the game database's `module` drawer through `WardrobeModuleDiscovery`. Registration only describes modules; the manifest and the requested capabilities decide which ones activate.
- A module that fails to load or register stops the Player. `WardrobeModuleDiscovery.error()` reports why discovery returned nothing, because an empty result alone cannot tell "no modules" from "failed".
- A provider supplied as a native module competes with the linked providers like any other. `--provider CAPABILITY=ID` chooses between them, and an unselected capability with several providers stays ambiguous (AD-4).
- Native modules run with full process privileges. Only the user (`--module`) and the installed game content can supply them. Community modifications do not load native modules through this path.

### AD-17. Local authoritative execution runs on Sulfur's runtime

- In local play the Player process is the only authority for its startup domains. No network transport, replication or remote session is involved. Multiplayer authority remains with the Server, which is not started yet.
- `runLocalAuthority` (Player) starts each startup domain in manifest order. The existing `DomainManager` runtime hook advances them on every Sulfur Runtime tick, so modules and systems execute only through Sulfur's runtime and scheduler. On exit the domains stop in reverse order before the runtime shuts down.
- A failed domain update makes the hook return `SULFUR_STATUS_COMPUTE_FAILED`. Sulfur's `run` then stops and returns that status, and the Player exits with status 1. A domain whose last status is not success after a normal stop also produces exit status 1.

### AD-18. Executables supply their own linked providers

- `//player:player` (options and runtime) depends on Core, the Wardrobe integration and the library-neutral module `api` targets only. Linked providers are passed in as a `LinkedProviderRegistration` function.
- `//player:bluelava-player` links `providers.d` and the Sulfur window, input and UI providers. `//player:bluelava-player-headless` links none, always runs in the `headless` environment, and does not load the Sulfur window, UI, graphics or compute libraries. It still loads Sulfur core, math, scene, format and audio, which come in transitively through Sulfur's shared libraries.
- Capabilities that a headless build lacks fail at activation as missing providers. They are not silently ignored.

## Pending decisions

These are proposed and implemented as defaults where noted, but are not confirmed by the project owner.

### PD-1. Script API surfaces start off

Every `bluelava` script API surface starts disabled. A game grants each surface explicitly through Sulfur execution-binding grants.

### PD-2. Yes/no results return 1 or 0

Script API calls that answer yes or no return the integer 1 or 0, so every language adapter sees the same value type.

### PD-3. Parallel script systems get one context each

A script system registers as serial by default and then runs in the `ScriptRuntime` context on the Runtime owner thread. A system registered with `parallel` declares the components it reads, writes and excludes, and the scheduler plans it into parallel waves like a native system. Each parallel system gets its own Sulfur Embed context, which Core creates with the runtime's adapter and policy and the Player or Server fills through a `ScriptContextLoader`. That context exposes only the domain, entity and component functions, limited to the declared components, so every parallel system costs one interpreter. Core hands the context to the worker thread before the system runs.

Core refuses `parallel` until Sulfur can move an idle context to another thread (`sulfur-requests/004-embed-context-thread-handoff.md`). WebAssembly also needs several contexts per process (`sulfur-requests/005-webassembly-multiple-contexts.md`). Java stays serial, because Sulfur allows one Java VM per process.

## Open questions

- Linked providers. The Player links the Sulfur providers statically and registers them in `player/source/bluelava/player/providers.d`. Since AD-16, a different library can supply a capability as a native module without relinking the Player. Whether the Sulfur providers themselves should also ship as native modules, which would need a C ABI wrapper around D modules, is still open.
- Scripting and Wardrobe as modules. Both are optional today through separate Bazel targets, but neither is activated through capabilities yet.

## Player Foundation milestone scopes

No written definition existed for milestones P04 to P11, so each scope below was derived from the milestone title and the decisions above. Each milestone is done when its acceptance items pass under `bazel build //...` and `bazel test //...`. Progress notes are in `PLAYER_FOUNDATION_PROGRESS.md`.

### P04. Wardrobe game database loading

- `bluelava-player --game PATH` opens the Wardrobe database at PATH read-only. Installed content is never opened for writing during play.
- `--manifest ID` selects a manifest by identifier. Without it, the database's `manifest` drawer must hold exactly one manifest; zero or several is an error, not a guess.
- The manifest is validated before use. A missing database, missing manifest or invalid manifest stops the Player with exit status 1 and a message.
- The opened database is registered with the context's `ResourceProviderRegistry` under `game`, which owns it and closes it when the context is destroyed.
- Without `--game`, the Player behaves as before.

### P05. Manifest-driven configuration and module activation

- When a game is loaded, the manifest decides the capability set: its required capabilities must all activate (atomically, with rollback), and its optional capabilities activate when a provider supports the current execution environment. `--capability` adds to that set. The built-in client default set applies only when no game is loaded.
- Required and optional modules named by the manifest are activated the same way. Optional ones that cannot run in the current environment are skipped and reported.
- Configuration is applied in precedence order: manifest defaults, then the game database's `configuration` drawer (only `gameDeveloper` and `officialContent` layers are accepted from installed content), then user preferences from a separate Wardrobe database given by `--user-config PATH` (only `userPreferences` layers are accepted). Policy violations stop the Player.
- The manifest title is used as the window title unless `--title` is given.

### P06. Wardrobe-backed PrefabProvider

- Prefab definitions are stored as structured BSON records at `@prefab:<identifier>` in a Wardrobe database, next to manifests and configuration.
- `WardrobeResourceProvider` implements Core's `PrefabProvider`, so prefabs load on demand through the existing `PrefabRegistry`. Inheritance, validation and instantiation stay in Core.
- Stored prefabs hold only authored data. Relationships to entities outside the prefab hold runtime references and are rejected on write.
- The Player installs the game database as the prefab provider when a game is loaded.

### P07. Resource cache integration and ownership

- The Sulfur SDK is re-acquired with `<sulfur/cache.h>` through Sulfur's own packaging step, without editing Sulfur sources. `bluelava_resource_cache` folds into `bluelava_core` and loses its `manual` tag once its test passes.
- Each `EngineContext` owns one `ResourceCache` over its resource providers. It is destroyed before the providers it reads from, and collection runs once per runtime tick.
- When a game is loaded, the Player reads prefabs through `CachedPrefabProvider`, so prefab definitions are shared and invalidated through Sulfur's cache.

### P08. Startup domain and entity instantiation

- A manifest may list startup instances: a prefab identifier and the startup domain it is placed in. Validation rejects instances that name an unknown startup domain.
- `EngineContext.applyManifest` creates startup domains and then instantiates the startup instances in declaration order, after the manifest's modules are active so their component types exist. A failed instantiation stops the Player.
- Startup instances are stored and read with the rest of the manifest record in Wardrobe.

### P09. Dynamic provider and game module discovery

- Before the manifest is applied, the Player loads every native module stored in the game database's `module` drawer through `WardrobeModuleDiscovery`, so a game can ship its own modules without relinking the Player.
- `--module PATH` loads a native module from the filesystem through the versioned C ABI. This is how a different library supplies a capability provider without relinking the Player. Explicit `--provider` selection still decides between several providers.
- A module that fails to load or register stops the Player; nothing is silently skipped.

### P10. Local authoritative execution

- The Player is the only authority for the domains it runs locally: there is no network transport, replication or remote session in this mode. Multiplayer authority stays with the Server.
- After the manifest is applied, the Player starts every startup domain. The Sulfur Runtime advances them each tick through the existing domain runtime hook, so systems run on Sulfur's runtime and scheduler only.
- A failed domain update stops the run with a non-zero exit. On exit the Player stops the startup domains in reverse order, shuts the runtime down and destroys the context.

### P11. Standalone headless build target

- `//player:bluelava-player-headless` is a separate binary that links Core and the Wardrobe integration only. It does not link the window, input or UI modules or the Sulfur client libraries, and always runs in the `headless` environment.
- The shared Player library no longer depends on the client modules. Each executable supplies its own linked providers.
- `bazel run //player:bluelava-player-headless -- --frames N` exits with status 0.
