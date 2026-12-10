# Blue Lava Architectural Decisions

This file records the architectural decisions made for Blue Lava and the ones still waiting for confirmation. Read it before changing module boundaries, adding a module, or changing how Blue Lava reaches Sulfur. Add a new entry when a decision is made, and move a pending entry to accepted only when the project owner confirms it.

`website/engine-internals.html` describes how the current code works. This file records why it is shaped that way and where new work belongs.

## Accepted decisions

### AD-1. Sulfur first

Keep as much functionality in Sulfur as possible. Blue Lava consumes Sulfur's public C API and adds game-specific and simulation-specific behavior on top of it.

- Codex makes all changes inside Sulfur. Blue Lava agents do not edit `../sulfur`.
- When Sulfur is missing something Blue Lava needs, write a numbered proposal in `external-requests/` that names the missing capability, the proposed public API, and the Blue Lava code waiting for it.
- Blue Lava code that waits on a requested Sulfur API stays in the tree behind a Bazel target tagged `manual`, so `bazel build //...` stays green until the API ships.
- Exception, 2026-12-05: at the project owner's request, Claude added Sulfur's unified scene document interface (`include/sulfur/format/scene_document.h`, request 010 item 1) on the Sulfur branch `claude/scene-document`, in the worktree `../sulfur-scene-document`, kept apart from Codex's work in `../sulfur`.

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
| Video playback and recording | Video module |
| Video texture conversion | Video Presentation over Graphics |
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
├── server/           dedicated headless runtime
├── application/      shared Player and Server initialization
├── designer/         GPL development environment (not started)
├── modules/          optional runtime modules
│   ├── graphics/
│   ├── window/
│   ├── input/
│   ├── scene/
│   ├── network/
│   └── ui/
├── integrations/
│   ├── sulfur/       Sulfur native bindings
│   └── wardrobe/     Wardrobe storage integration
└── resources/        built-in resources served under builtin:// (see AD-19)
```

The Player and runtime modules are developed in parallel. Each Player feature that needs a Sulfur subsystem is built as a reusable module first.

### AD-7. Integrations supply bindings, modules link libraries

- `integrations/sulfur` holds one D ImportC translation unit, `sulfur_bindings.c`, that declares the Sulfur public headers Blue Lava uses. One translation unit keeps one D type per Sulfur handle, so Core and the modules can pass handles such as `sulfur_event_loop*` to each other without casts.
- Declaring a header does not link its library. Each module depends on the `@sulfur_sdk` target for the Sulfur libraries it calls, so a headless build never links windowing or UI. It links Sulfur Graphics only through the offscreen-only graphics target (AD-23, AD-28).
- `integrations/wardrobe` holds the Wardrobe bindings and the Wardrobe resource provider. Wardrobe stays optional.

### AD-8. Module sets by application

| Module | Single-player game | Dedicated server | Headless scientific simulation |
| --- | --- | --- | --- |
| Core | ✓ | ✓ | ✓ |
| Graphics and shaders | ✓ | Optional (offscreen) | Optional (offscreen) |
| Math | Optional | Optional | ✓ |
| Scene | ✓ | Optional | ✓ |
| Window | ✓ | | |
| Input | ✓ | | |
| Physics | ✓ | Optional | ✓ |
| Audio | ✓ | Optional | |
| Video | Optional | Optional | Optional |
| UI | ✓ | | |
| Network | Optional | Optional | Optional |
| Scripting | Optional | Optional | Optional |
| Wardrobe | Optional | Optional | Optional |

Execution environments enforce this at activation. The window, input and UI providers support only the `client` and `designer` environments, so a `server` or `headless` context cannot activate them.

### AD-9. Sulfur owns the generic resource cache

Sulfur owns the generic resource cache. Blue Lava consumes it and keeps game-specific resource identity, providers and lifetime policy. `<sulfur/cache.h>` now ships in the acquired SDK, and `core/source/bluelava/core/resource_cache.d` is part of `bluelava_core` (see AD-14).

### AD-10. Scripting is split between Sulfur and Core

Sulfur owns language runtimes, binding marshalling, script contexts, sandbox workers and execution limits. Core coordinates game, domain and entity script lifetimes through the existing Runtime, DomainModule and SystemManager. Activated providers expose their bindings through `ScriptBindingProvider`. The Player selects capabilities and starts the Core scripting module after applying game configuration.

Wardrobe stores structured definitions in the `script` drawer. Manifests, domains and prefab entities reference those definitions. The program bytes remain in ordinary resources and load through the context's resource cache. Core checks definition and program origins and grants the intersection of the script's required surfaces and the game's permissions. Public mods run in Sulfur sandbox workers after explicit authorization.

Both Player builds link WebAssembly and JavaScript. Core selects the adapter through Sulfur using the stored language name. See `website/scripting.html` for authoring and adapter requirements.

### AD-11. Installed game content is a read-only Wardrobe database

- `openGameDatabase` (`integrations/wardrobe`, `bluelava.wardrobe.game_database`) opens a game database read-only, selects its manifest and validates it. It lives in the Wardrobe integration rather than the Player so the Server can load games the same way.
- The Player links the Wardrobe integration, because Wardrobe is the game content distribution mechanism. Core still does not depend on Wardrobe.
- The open database is registered with the context's `ResourceProviderRegistry` under `game`, which owns and closes it.
- Wardrobe `0.26.725` (`338e6b7`) supports shared `WARDROBE_READ_ONLY` locking and `wardrobe_close_checked` (syncing drawer files/metadata and checkpointing committed WAL entries on close), allowing concurrent read-only opens across contexts and processes without a read-write recovery pass. See `external-requests/001-shared-read-only-access.md`.

### AD-12. The manifest decides activation and configuration

- `EngineContext.applyManifest` activates required modules and required capabilities as one unit. When any of them fails, it deactivates every module it activated and returns `invalidModuleRequirement`. Optional modules and optional capabilities then activate where a provider can run in the current execution environment, and are skipped otherwise.
- With a game loaded, the Player's capability set is the manifest's set plus any `--capability` values. The built-in client set applies only when no game is loaded.
- `applyStoredConfiguration` (`bluelava.wardrobe.game_database`) applies the layers stored in a Wardrobe database, ordered by scope and then by source identifier. It rejects any layer whose scope that database may not supply. Installed game content may supply only `gameDeveloper` and `officialContent` layers. The user preferences database, given with `--user-config`, may supply only `userPreferences` layers and is a separate storage boundary.
- The Player uses the loaded game's manifest title for the window.

### AD-13. Prefab definitions are Wardrobe records

- Prefabs are stored as structured BSON records at `@prefab:<identifier>`, encoded beside manifests and configuration in `bluelava.wardrobe.manifest_store`.
- `WardrobeResourceProvider` implements Core's `PrefabProvider` directly, with no separate adapter class. Inheritance, validation and instantiation stay in Core's `PrefabRegistry`.
- `upsertPrefab` validates prefab structure before writing. It rejects relationships whose `externalTarget` is set, because runtime entity references have no meaning in stored content.
- The Player installs the game database as the context's prefab provider when it adopts the game.

### AD-14. Each EngineContext owns one resource cache

- `EngineContext.create` creates one `ResourceCache` over the context's `ResourceProviderRegistry`. `EngineConfig.resourceCacheBudgetBytes` sets its budget, and 0 means unlimited. A context whose cache cannot be created is not returned.
- The context registers a `SULFUR_RUNTIME_END_TICK` hook that collects the cache once per tick. Deferred release and budget eviction therefore run on Sulfur's runtime, not on a Blue Lava loop.
- `EngineContext.destroy` destroys domains, then modules, then the cache, then the resource providers, then the Sulfur Runtime. The cache never outlives the providers it reads. Domains are destroyed while the runtime still exists (AD-20). A cache that is still busy because handles are held is reported through `resourceCacheTeardownStatus()` rather than ignored.
- The Player reads game prefabs through `CachedPrefabProvider` over the game database, so prefab definitions are shared through Sulfur's cache. When the cache cannot load a prefab, `CachedPrefabProvider.loadPrefab` returns the source provider's error or the reason the stored definition is invalid, not just the identifier (AD-21).
- The SDK was re-acquired from Sulfur HEAD with Sulfur's own `./scripts/distribute`, run on a `git archive` snapshot outside `../sulfur`. No Sulfur file was changed, and the live working tree's uncommitted edits were not packaged.

### AD-15. Startup content is declared in the manifest and instantiated by Core

- `GameManifest.startupInstances` lists `StartupPrefabInstance` values (a startup domain identifier and a prefab identifier). Validation returns `invalidStartupInstance` when an instance names a domain that is not a startup domain, or has no prefab identifier.
- `EngineContext.applyManifest` activates modules, so component types exist, then creates startup domains, then instantiates the startup instances in declaration order through `PrefabRegistry`. Instances go only into domains created by that call, so applying a manifest twice does not duplicate content. A failed instantiation returns `startupInstantiationFailed`, and the `applyManifest` overload with a `ManifestFailure` names the domain, the prefab and the cause (AD-21).
- Startup instances are stored in the Wardrobe manifest record.

### AD-16. Native modules are discovered, authorized and loaded as separate steps

- Native modules run with full process privileges, so finding one never loads it. Discovery produces `NativeModuleCandidate` values (source, origin, identifier, integrity verification). The `ExecutionTrustPolicy` (AD-22) decides which candidates may load. Only permitted candidates are loaded.
- `WardrobeModuleDiscovery` keeps the steps apart. `discoverCandidates` only lists the `module` drawer, and `loadCandidate` loads one candidate the caller has authorized. `discoverDescriptors` runs the three steps with the policy given at construction and reports what it refused through `denials()`. `ResourceModuleDiscovery` in Core takes a source, an origin and a policy in the same way.
- `registerNativeModules` (Player) applies the policy built by `playerTrustPolicy` (AD-22).
- A refused candidate is reported on stderr and left unloaded. A manifest that requires its capability then fails at activation with the dependency path (AD-21). A permitted module that fails to load or register stops the Player. `WardrobeModuleDiscovery.error()` reports why discovery failed, because an empty result alone cannot tell "no modules" from "failed".
- Registration only describes modules; the manifest and the requested capabilities decide which ones activate. A provider supplied as a native module competes with the linked providers like any other. `--provider CAPABILITY=ID` chooses between them, and an unselected capability with several providers stays ambiguous (AD-4).

### AD-17. Local authoritative execution runs on Sulfur's runtime

- In local play the Player process is the authority for its startup domains. A game can also choose a dedicated Server and select a transport provider for remote play.
- `runLocalAuthority` (Player) starts each startup domain in manifest order. The existing `DomainManager` runtime hook advances them on every Sulfur Runtime tick, so modules and systems execute only through Sulfur's runtime and scheduler. On exit the domains stop in reverse order before the runtime shuts down.
- A failed domain update makes the hook return `SULFUR_STATUS_COMPUTE_FAILED`. Sulfur's `run` then stops and returns that status, and the Player exits with status 1. A domain whose last status is not success after a normal stop also produces exit status 1.

### AD-18. Executables supply their own linked providers

Revised by the project owner on 2026-12-05: the headless Player now links the scene and offscreen graphics providers (AD-28).

- `//player:player` (options and runtime) depends on Core, the Wardrobe integration and the library-neutral module `api` targets only. Linked providers are passed in as a `LinkedProviderRegistration` function.
- `//player:bluelava-player` links `providers.d` and the Sulfur window, input, graphics, scene and UI providers.
- `//player:bluelava-player-headless` links `headless_providers.d`, which registers the Sulfur scene provider (`scene_sulfur`) and the offscreen-only Sulfur graphics provider (`graphics_sulfur_offscreen`). It always runs in the `headless` environment and never links or loads the Sulfur window or UI libraries, Wayland or xkbcommon, so it runs without a display server. It loads Sulfur Graphics and Compute, the X3D library with the scene audio and embed libraries it needs, and Sulfur core, math, scene, format and audio.
- Capabilities that a build lacks fail at activation as missing providers. They are not silently ignored. Graphics activates only where a Vulkan device exists.

### AD-19. Built-in resources and branding

- `resources/` at the repository root holds the resources that ship with Blue Lava:
  - `resources/branding/`: Blue Lava's logo (`logo.png`, the original artwork, moved from `resources/images/bluelava.png`) and icon (`icon.png`), shared by every application.
  - `resources/engine/`: default engine resources. It is created when the first one exists.
  - Application-specific assets that ship with Blue Lava's own applications go in `resources/<application>/` when one exists. Games supply their assets through their own content (the Wardrobe game database), not through `resources/`.
- Sulfur-owned default resources, such as Sulfur's UI fonts and theme, stay in Sulfur and are not copied here.
- `BuiltinResourceProvider` (`bluelava.core.builtin_resource`, part of `bluelava_core`) implements Core's `ResourceProvider` and is registered under `builtin`, so `builtin://branding/icon.png` resolves through the existing provider registry, its Sulfur asset provider and `ResourceCache`. It is read-only: the interface has no write operations, identifiers are relative paths that may not leave the resources directory, and files are only read. It reads a file on each request and keeps nothing; caching stays in `ResourceCache` (AD-14). It imports neither Wardrobe nor Sulfur.
- The Player registers it during initialization: `locateBuiltinResources` runs before the engine context is created (PD-4), and `registerBuiltinResources` registers the provider after the context is created and before the game is adopted.
- `WindowRequest.iconResource` is an optional resource identifier. Empty means no icon. The Sulfur window provider acquires the bytes through the context's `ResourceCache`, decodes them with Sulfur's `sulfur_image_decode_memory`, and calls `sulfur_window_set_title_icon`.
- If a game icon fails to resolve, decode or apply, the window provider reports its URI and Sulfur status and tries `builtin://branding/icon.png`.
- `GameManifest.icon` is the game's icon resource, stored in the Wardrobe manifest record next to `title`. The Player resolves the manifest before registering the window provider, and defaults to Blue Lava's icon when the manifest omits it.
- Bazel ships the resources as runtime data: `//resources:branding` and `//resources:builtin` are filegroups, and `//player:bluelava-player` and `//player:player_test` list `//resources:builtin` in `data`. `//player:bluelava-player-headless` does not.
- The icon was derived from the logo with Pillow 12.1.1: crop the 988×988 square centered on the logo's circle (center 758,510, radius 494), mask it with a 4× supersampled anti-aliased circle, and resize to 256×256 with Lanczos filtering. The logo is unchanged.

### AD-20. Domains keep their EngineContext alive; only `destroy()` releases native resources

- Every domain created by an `EngineContext` holds a strong reference to it (`Domain.owningContext()`). The context, and therefore its Sulfur Runtime, stays reachable while any domain is, even after the caller drops its own reference to the context.
- `EngineContext` has no finalizer. Garbage collection never destroys the Sulfur Runtime, so collection order and timing cannot free native state that a domain, entity manager or component manager still uses. Native resources are released only by `EngineContext.destroy()`. A context that is never destroyed leaks its runtime rather than freeing it at an unpredictable time and on an unpredictable thread.
- Context, domain manager and domain form a reference cycle. That cycle is ordinary garbage-collected memory and owns nothing native on its own, so the tracing collector reclaims it once nothing outside references it. No reference counting is involved.
- `destroy()` is deterministic and ordered: domains first (their modules, systems and entities stop and emit their final events while the runtime exists), then modules, the resource cache, the resource providers and finally the runtime. Calling it while domains are running is safe. Those domains report `destroyed` and make no further native calls; entity creation returns `domainDestroyed`, and runtime operations on the destroyed context return `SULFUR_STATUS_INVALID_ARGUMENT`. Calling it again does nothing.
- The Wardrobe integration's `WardrobeNativeClient` still closes its handle in a finalizer when `close()` was not called. Its owners (`WardrobeResourceProvider`, the context's provider registry) close it explicitly, so the finalizer is only a fallback.

### AD-21. Startup failures carry structured detail through Core

- Core keeps the detail of a failure as it crosses boundaries instead of reducing it to a status. Each step returns its status and fills a detail value.
- `PrefabInstantiationResult` records the prefab in the inheritance chain that failed (`failedPrefab`), the chain from the requested prefab to it (`inheritanceChain`), the entity template (`failedEntity`), the component type (`failedComponent`), the subject (`failedSubject`) and the underlying error (`reason`), such as the provider's message or an entity, component or relationship status.
- `ModuleActivationFailure` records the activation status and the dependency path from the requested module or capability to the module, dependency or capability requirement that failed. `ModuleRegistry.activateModule` and `activateCapabilities` have overloads that return it. `ModuleResolution.failurePath` carries it out of dependency resolution.
- `ManifestFailure` (`bluelava.core.context`) combines them for `EngineContext.applyManifest`: the domain, the prefab, the module activation failure, the domain creation status and the prefab result. Each detail type has `describe()`, the one formatter shared by every application.
- The Player reports `ManifestFailure.describe()` together with the game database location. The Wardrobe prefab provider's error names the record (`@prefab:<identifier>`), and `CachedPrefabProvider` passes it through (AD-14).

### AD-22. Execution trust has three independently configured tiers

Decided by the project owner on 2026-12-05. `bluelava.core.trust` holds the types: `TrustTier`, `ExecutableKind`, `ExecutionAuthorization`, `NativeModuleCandidate` and `ExecutionTrustPolicy`.

- **First-party:** the installed game and official expansions. Trusted by default.
  - The installed game is trusted because the user chose to run it.
  - An official expansion is trusted only when its signature or content hash was verified (`NativeModuleCandidate.integrityVerified`). Unverified or unsigned packages are untrusted.
  - First-party trust comes from verification, never from stored authorizations.
- **Public mods:** native modules and mod scripts. Untrusted by default.
  - Per-mod authorization is stored as `ExecutionAuthorization` records (tier, kind, mod identifier, allowed) in the user preferences database's `authorization` drawer. `WardrobeResourceProvider` provides `upsertAuthorization` and `readAllAuthorizations`.
  - `--allow-mod ID` and `--deny-mod ID` override the stored records for both native modules and scripts. A denial overrides an allowance.
  - Authorizations never go into distributed game content.
- **Embedded document scripts:** ECMAScript in X3D and other scene formats. Enabled by default and always run inside Sulfur's worker sandbox, under the `sulfur_execution_policy` Blue Lava passes.
  - They can be enabled or disabled per document origin, or for every origin (`everyOrigin`, `"*"`), through records in the same drawer.
  - `--no-scripts` disables document and gameplay scripts regardless of stored settings.
- **Precedence:** a decision for a specific origin beats one for every origin. Later decisions for the same tier, kind and origin replace earlier ones, so command-line decisions applied after stored ones win. `--module` paths are trusted because the user named them.
- **Player construction:** `playerTrustPolicy` (Player) builds the policy in this order: `ExecutionTrustPolicy.standard()`, then the `--user-config` authorizations, then `--allow-mod`, `--deny-mod` and `--no-scripts`.
- **Current consumers:** native module loading, shader and compute programs, scene document scripts and gameplay scripts use the context's execution trust policy.
- **Scripting decisions:** mod scripts and document scripts still go through the existing scripting architecture (AD-10). PD-1 to PD-3 are unchanged.
- **Per-document scripts:** Scene assets retain scripts so each instance can use the current policy when Sulfur checks a composed document or external script. The callback checks both origins, using stable `provider://path` identities backed by registered content origins. Community providers also require mod script authorization, and official expansions require verified integrity. The runtime uses the SDK's sandbox worker and honors `--no-scripts`.
- **Expansion verification** (decided by the project owner on 2026-12-05): Ed25519 signatures over a SHA-256 manifest, with the public key embedded in the Player and installer. Expansions stay untrusted whenever signature verification is not implemented or fails.
  - `bluelava.core.content_verification` defines the format. A `SignedContentManifest` lists the SHA-256 digest of each resource pointer. `canonicalManifestBytes` gives the signed bytes: a version line, the content identifier, then `<lowercase hex digest>  <pointer>` lines sorted by pointer, each ending in a line feed.
  - `verifySignedContent` takes the manifest, the embedded public key and a resource reader. Only `ContentVerificationStatus.verified` may set `NativeModuleCandidate.integrityVerified`.
  - Verification uses Sulfur Math, which needs no Graphics, Compute or Vulkan: `sulfur_ed25519_verify` checks the signature over the canonical bytes first, then `sulfur_sha256_single` checks the digest of every listed resource. It fails closed: a missing or malformed signature is reported as such, a failing Sulfur call as `verificationUnavailable`, a wrong signature as `invalidSignature`, an absent resource as `missingContent` and a changed one as `digestMismatch`.
  - Tests cover valid, tampered-resource, missing-resource, renamed-manifest, bad-signature and missing-signature packages with RFC 8032's first test key. No private key is embedded.
  - No official public key exists yet. The project owner generates the key pair and keeps the private key outside distributed software. The public key is embedded once the expansion loader exists.

### AD-23. Graphics is thin glue over Sulfur's panes and targets

Confirmed by the project owner on 2026-12-05. It replaces a first version with two Sulfur providers, viewport clips and a Blue Lava render order, which the owner rejected.

- `bluelava.graphics` stays an overridable capability. `//modules/graphics:graphics_api` holds `GraphicsCapability`, `PaneDescription`, `OffscreenTargetDescription`, `GraphicsHandle`, `GraphicsFrame` and `GraphicsRenderer`, and mirrors Sulfur's model: window panes and offscreen targets.
- One Sulfur provider, `bluelava.graphics.sulfur` (`graphics_sulfur`), supports both. It lists the Sulfur window module as an optional dependency:
  - With the window module active, it borrows the window context's graphics context through `sulfur_window_context_get_graphics` and never destroys it. Window panes are Sulfur panes (`sulfur_pane_create`). The provider renders each one inside the window module's frame, as one of its frame renderers, with `sulfur_pane_frame_begin`/`end`. A pane that does not redraw every frame uses `sulfur_pane_frame_reuse`, and redraws when Sulfur reports its cache invalid or after `invalidate`. Sulfur composites panes by stacking order when the window frame ends. The window module keeps its render hook, clear and presentation.
  - Without a window (no window module, or an environment where it cannot run) it owns a context from `sulfur_graphics_context_create`, which is enough for offscreen targets.
  - Offscreen targets are `sulfur_graphics_target`s from `sulfur_graphics_offscreen_target_create`, for pre-rendering that feeds scenes, panes or other targets (`SulfurGraphicsAccess.nativeTarget`, then `sulfur_graphics_target_get_texture`). Each one renders from its own `SULFUR_RUNTIME_RENDER` hook at its `renderPriority` (default 100, above the window module's 0), so Sulfur's hook priorities order offscreen work before the window frame and producers before consumers.
  - Offscreen targets render on demand by default (confirmed 2026-12-05): once after creation, then in the next frame after `invalidate` or a resize. `OffscreenTargetDescription.redrawEveryFrame` makes a target render every frame.
- Blue Lava adds no ordering layer, viewport emulation or rendering loop. Renderers draw in their pane's or target's own space. Teardown goes through Sulfur: `sulfur_pane_destroy` (Sulfur defers panes still in flight), and `sulfur_graphics_target_wait` before `sulfur_graphics_target_destroy`. The provider keeps only what the glue needs: each pane's or target's native handle, renderer and redraw flag.
- A pane failure inside the window frame cannot be returned by the window's frame renderer interface. The provider returns it from a `SULFUR_RUNTIME_PRESENT` hook, so Sulfur's run stops with that status.
- One graphics provider per context. The Sulfur provider refuses to initialize when another provider of `bluelava.graphics` is active.
- The same source builds two targets with the same identifier, `bluelava.graphics.sulfur`. `graphics_sulfur` sets the D version `BlueLavaGraphicsWindowPanes` and supports panes as above. `graphics_sulfur_offscreen` compiles the pane and window code out and depends only on `@sulfur_sdk//:sulfur_graphics_shared` (Sulfur Graphics and Compute), so it never borrows a window context: `windowed()` is false and pane calls fail. One binary links one of them. `//modules/graphics:graphics_sulfur_offscreen_test` runs the offscreen tests against it.
- `//modules/graphics:graphics_sulfur_window_test` opens a real Wayland window and stays tagged `manual` (confirmed 2026-12-05), so `bazel test //...` passes without a display server. Run it with `bazel test --test_env=WAYLAND_DISPLAY --test_env=XDG_RUNTIME_DIR //modules/graphics:graphics_sulfur_window_test`.
- Optional dependencies in Core (`ModuleRegistry`): an optional dependency that cannot run in the current execution environment is skipped. An active optional dependency is ordered before its dependent for teardown and cannot be deactivated while the dependent is active.

### AD-24. The Sulfur UI draws in the window's default pane

Confirmed by the project owner on 2026-12-05.


The Sulfur UI module keeps drawing with the window's Sulfur graphics as one of the window module's frame renderers. It now draws inside the window's default pane (`sulfur_window_get_default_pane`, stacking order 0) rather than on the unpaned window content, which Sulfur draws beneath every pane. Graphics panes with a negative stacking order composite under the UI and positive ones over it.

### AD-25. The Player registers the Sulfur graphics provider

Confirmed by the project owner on 2026-12-05.


`//player:bluelava-player` links `graphics_sulfur` and registers `sulfurGraphicsModuleDescriptor`. The Player selects nothing for graphics beyond the usual `--provider` option, and `bluelava.graphics` is part of the built-in client capability set (window, input, graphics, UI and, since AD-28, scene).

### AD-26. Scene is a capability whose Sulfur provider is glue over Sulfur's assets and instances

Proposed by Claude for milestone 01 "Scene capability and provider" and confirmed by the project owner on 2026-12-05, on the condition that scenes and domains can select their coordinate convention rather than having one hardcoded (below).

- `bluelava.scene` is an overridable capability. `//modules/scene:scene_api` holds `SceneCapability`, `SceneInstanceHandle`, `SceneNode`, `SceneAxis`, `SceneAxes`, `SceneConvention`, `SceneStatus` and `SceneFailure`, and depends on neither Core nor Sulfur. `//modules/scene:scene_sulfur` is the Sulfur provider `bluelava.scene.sulfur`. It runs in the `client`, `server`, `headless` and `designer` environments and links no Vulkan, window or UI library (`@sulfur_sdk//:sulfur_format_x3d_shared`). `SulfurSceneAccess.nativeInstance` gives Sulfur-based consumers the `sulfur_scene_instance`, so they edit, query and later render it with Sulfur's own APIs; Blue Lava does not wrap them.
- Scene assets follow Sulfur's model: one shared asset, many instances. Each scene resource is loaded once per context into the context's `ResourceCache` (AD-14) as class `bluelava.scene.sulfur`, keyed by its resource identifier. Each instance holds a cache handle on its scene, because an imported Sulfur asset must outlive its instances, and releases it after `sulfur_scene_instance_destroy`. Invalidating the resource identifier reloads it for later instances. The loader is created with the module descriptor and registered with the cache once, so the module can be deactivated and activated again in one context.
- Loading goes through Sulfur's format-independent scene document interface (`<sulfur/format/scene_document.h>`) only, loaded from the bytes Core's resource cache holds at the resource's provider location (`ResourceProviderRegistry.nativeLocation`), so every resource the document refers to is resolved by Sulfur through the registry's Sulfur asset provider (PD-11). `sulfur_scene_document_load_memory` identifies the format (X3D, glTF, GLB, OBJ or FBX), selects Sulfur's loader and composes Inline documents itself; Blue Lava calls no X3D-specific or model-specific loader. Instances are created with `sulfur_scene_document_instance_create`, which applies the scene's initial bindings and binds a viewpoint: the scene's first, or one Sulfur generates to frame a scene that has none. Partial composition (failed Inlines, unsupported nodes) is reported as a warning naming the first retained diagnostic; a document that does not load is a `SceneFailure` with Sulfur's format-independent diagnostic (AD-21). The cache budget counts each scene by its source size, because Sulfur reports no retained size for a loaded document.
- Instances belong to domains (AD-20). An instance can be created in any domain that is not destroyed, including before it starts, and survives stop and start like the domain's entities. It is destroyed by `destroyInstance`, by its domain's destruction or by the provider's deactivation. Instances are therefore released while the runtime still exists, before the cache, during `EngineContext.destroy()`.
- A `SULFUR_RUNTIME_PREPARE` hook at `sceneEvaluationPriority` (-100) steps each document at its domain's simulation time in seconds, after the domains' `prepareRender` systems. Scene submits one pending load per instance through Sulfur's Scheduler and applies completed jobs in submission order on the Runtime owner thread. Teardown cancels and joins its pending jobs before releasing their dependencies. Scene uses Sulfur's readiness and deadlines to request frames for on-demand rendering and to wake the event-driven Runtime.
- Composition across formats uses `sulfur_scene_instance_replace_subscene`. `attachScene` mounts another scene resource beneath an authored node (a Sulfur definition) of an instance, replacing any scene mounted there; Sulfur converts the mounted scene's axes and unit to the host's. Sulfur's release callback drops the mounted scene's cache handle when it is replaced or the instance is destroyed.
- Coordinate conventions are selectable, never hardcoded. A `SceneConvention` names the axes that point right, up and to the front (each `±X`, `±Y` or `±Z`, so right-handed and left-handed, Y-up and Z-up conventions are all expressible) and the meters per unit. A domain gets one with `setDomainConvention`; an instance can choose its own with the `createInstance` overload that takes one. An instance is presented in its own convention, otherwise its domain's, otherwise in the scene's authored coordinates. `authoredConvention` reports what the scene's format records, from Sulfur's `sulfur_scene_asset.axes` and `unit_meters` (glTF records right `-X`, up `+Y`, front `+Z`, 1 m; X3D right `+X`, up `+Y`, front `+Z`). Unspecified axes or a zero unit match any authored value. A convention with repeated coordinate axes, or a negative or non-finite unit, is refused as `invalidConvention`.
- Scene configures conversion using `sulfur_scene_instance_set_axes`. The native root stores gameplay placement. An explicit conversion that needs an unrecorded source axis or unit returns `unsupportedConvention`.
- Active Audio providers lend the document runtime a renderer and sample rate when Sulfur reports that the document needs audio. Scene can attach and detach the renderer during document playback.
- Nested document and resolved resource dependencies enter Core's cache through the generic document resolver. Invalidating a dependency reloads the scene for subsequent instances. Existing instances retain their source until destroyed.

### AD-27. Core announces domain destruction through a Sulfur event

Proposed by Claude with AD-26 and confirmed by the project owner on 2026-12-05 as written.

Domain modules (`DomainModule`) are told about a domain only while it runs: `stop()` destroys their per-domain state. State that lives as long as the domain, such as scene instances, needs to know when the domain is destroyed. `Domain` therefore emits `domainDestroyedEventType` (`DomainDestroyedEvent`: context identifier and the domain's stable `id()`) through the runtime's Sulfur event context when it becomes `destroyed`, from `Domain.destroy()` and from `EngineContext.destroy()`, synchronously and while the runtime still exists. This follows the entity lifecycle events, and adds no Blue Lava event mechanism.

### AD-28. Both Players register the Sulfur scene provider; the headless Player renders offscreen

Proposed by Claude with AD-26, then revised and confirmed by the project owner on 2026-12-05. Headless applications need scene loading and Sulfur's offscreen graphics targets, so they can do buffered offscreen renders without a display server.

- `//player:bluelava-player` links `scene_sulfur` and registers `sulfurSceneModuleDescriptor`. `bluelava.scene` is part of the built-in client capability set: window, input, graphics, UI and scene.
- `//player:bluelava-player-headless` links and registers `scene_sulfur` and `graphics_sulfur_offscreen` (AD-18, AD-23), with no window, input or UI provider. Its built-in capability set without a game is `bluelava.scene` (`defaultHeadlessCapabilities`). Graphics is registered but requested only by a game or `--capability bluelava.graphics`, because activating it needs a Vulkan device, and a game-less headless run should not fail on a host without one.
- The windowed Player started with `--headless` requests the same headless set.
- `tools/acquire-sulfur.sh` generates one target per Sulfur module from the distribution's manifest (PD-12). The scene module links `@sulfur_sdk//:sulfur_format_x3d`, and the headless Player's graphics provider `@sulfur_sdk//:sulfur_graphics`, which does not include Sulfur Window.

### AD-29. Optional Physics and Audio providers

- Player registers `bluelava.physics.sulfur` and `bluelava.audio.sulfur`.
  A manifest can request either capability and the existing provider selection
  rules apply. An application that needs neither provider can link Core alone.
- The standalone `physics_sulfur` and `audio_sulfur` targets omit Scene. Player
  links the Scene-enabled variants for the same provider identifiers. They
  use Scene when its Sulfur provider is active. Neither requires a graphics,
  window, or UI capability.
- The Physics provider owns one Sulfur world per running domain and steps it
  from the domain's fixed, variable, or manual update. Physics-owned scene
  occurrences and instance roots use Sulfur's transform authority. The bridge
  evaluates documents at the domain's simulation timestamp before sampling
  kinematic targets. Entity APIs capture and restore pose, velocity, and sleep
  state for game-owned persistence.
- A 3D world without explicit axis settings adopts the presented axes when all
  scene instances already in its domain agree on a complete convention. Sulfur
  converts the default gravity into those axes. The world retains its chosen
  axes for its lifetime, and the Scene Physics bridge converts individual scenes.
- Audio lends a domain renderer to Scene documents and reuses the shared
  resource cache. Per-domain audio settings decide whether playback goes to
  Sulfur's system output, which the native renderer services. Offline callers
  render without opening an output device. Audio assigns gameplay voices to
  Sulfur gain buses and uses the renderer's output gain for the master group.

### AD-30. Video playback, presentation, recording and cutscene coordination

- `bluelava.video` owns playback instances. The Sulfur provider acquires encoded bytes through Core's resource cache and constructs independent Sulfur playback handles. Audio contexts are leased from an active Sulfur Audio provider when available.
- `bluelava.video.presentation` bridges playback frames into Graphics. The Graphics provider retires each published texture when its current consumers release it. `bluelava.video.recording` is separately selected by the application and owns output destinations.
- `bluelava.cutscene` coordinates optional capabilities in the Sulfur Runtime. Wardrobe stores a cutscene as one structured record in the `cutscene` drawer. Startup uses the manifest's `startupCutscene` field and the same controller applications can call directly.
- Video and cutscene playback participate in game-selected persistence policies. Video reconstructs native playbacks from resource identity and position. Cutscene checkpoints that reconstruct active progress require an explicitly seekable definition. Presentation resources are recreated on demand.

### AD-31. Networking is selected per application and deployment

A game may run without gameplay networking or select only the capabilities it needs. Player and Server use the existing manifest requirements, execution environments, capability provider selection, and trusted native module loading. The dedicated Server runs authoritative gameplay regardless of transport selection. Networking providers consume Sulfur public transport APIs. Blue Lava owns gameplay protocols, remote sessions, authority, and replication.

- `//modules/network:network_api` is the shared, library-neutral endpoint, session, stream, and datagram API. The current provider, `bluelava.network.webtransport`, attaches endpoints to each host's Sulfur Runtime event loop and uses Sulfur's TLS, lifetime, and buffering. Its module descriptor is reusable by Player, Server, and Designer.
- `--define=bluelava_webtransport=1` links the optional Sulfur SDK companion in Player and Server. A manifest, capability request, or explicit host endpoint option activates the capability. The default SDK and standalone Player can run offline.
- The host supplies listening addresses, TLS certificate and private-key paths, and any permitted outgoing peer and CA. Gameplay scripts acquire sessions through the opt-in `scripting.api.network` surface. The provider gives scripts handles and byte transfers for host-approved endpoints.
- `network_event` publishes transport readiness and lifecycle notifications through Sulfur Events. A stream write reports partial progress, a read can report would-block or EOF, and a datagram remains one message. Callers release stream, session, and endpoint handles after use.

Numerical and scientific workloads use Sulfur's high-level Math API. Sulfur Scheduler distributes eligible Math work. Compute remains available for specialized programs and Graphics owns rendering shaders.

## Pending decisions

These are proposed and implemented as defaults where noted, but are not confirmed by the project owner.

### PD-1. Script API surfaces start off

Every `bluelava` script API surface starts disabled. A game grants each surface explicitly through Sulfur execution-binding grants.

### PD-2. Yes/no results return 1 or 0

Script API calls that answer yes or no return the integer 1 or 0, so every language adapter sees the same value type.

### PD-3. Parallel script systems get one context each

A script system registers as serial by default and then runs in the `ScriptRuntime` context on the Runtime owner thread. A system registered with `parallel` declares the components it reads, writes and excludes, and the scheduler plans it into parallel waves like a native system. Each parallel system gets its own Sulfur Embed context, which Core creates with the runtime's adapter and policy and the Player or Server fills through a `ScriptContextLoader`. That context exposes only the domain, entity and component functions, limited to the declared components, so every parallel system costs one interpreter. Core hands the context to the worker thread before the system runs.

Core opens each in-process parallel system's context with `sulfur_embed_context_open` and moves it between threads with Sulfur's thread handoff (`sulfur_embed_context_release_thread` and `acquire_thread`). The selected adapter must advertise multiple, concurrent contexts and thread handoff. Each sandboxed parallel system uses its own Sulfur worker and the same scheduler wave and component access declarations.

### PD-4. Development and bundled modes, and the resource root lookup order

The project owner asked for these to differ between development runs and bundled games and left the details to Claude (2026-12-04). They await the owner's review.

- The mode is detected at runtime from the executable's location, not from the build configuration, because developers also run release builds under Bazel.
  - Bundled mode: a bundle marker `bundle.json` exists at `<exe dir>/../share/bluelava/` (layout `<bundle>/bin/<exe>`, `<bundle>/share/bluelava/resources/` for the engine's built-in resources, `<bundle>/share/<game id>/` for game assets) or at `<exe dir>/` (flat layout, `<exe dir>/resources/`).
  - Development mode: no marker.
- The marker is JSON: `{"format": 1, "game": {"identifier": ..., "name": ...}, "resources": [...]}`. Only `format` and the optional `resources` (directories relative to the marker, inside the bundle; the first that exists wins) affect built-in resource lookup. A marker that cannot be read, has another format, or names a directory outside the bundle still selects bundled mode, with a warning, and uses the layout's default `resources/` directory. The future builder writes the marker.
- Development lookup: `--resources PATH`, then `BLUELAVA_RESOURCES`, then Bazel runfiles (`$RUNFILES_DIR/_main/resources`, `$RUNFILES_MANIFEST_FILE`, `<exe>.runfiles/_main/resources`, `<exe>.runfiles_manifest`).
- Bundled lookup: `--resources PATH` (kept for support and debugging), then the marker's resource directories. `BLUELAVA_RESOURCES` and runfiles are ignored, so a development environment cannot redirect a shipped game.
- The executable path comes from `thisExePath()`, never from the working directory or `argv[0]`. A relative `--resources` or `BLUELAVA_RESOURCES` value is taken relative to the working directory, because the user typed it there. An option or environment directory that does not exist is an error in either mode.
- The Player locates the resources before creating the engine context and logs the mode and the resource root once at startup.

### PD-6. Missing built-in resources and unsupported title icons

Chosen by Claude at the owner's request (2026-12-04); awaiting the owner's review.

- No built-in resources in development mode is an error for a windowed run: it means the executable's Bazel target lacks `//resources:builtin` in `data`. The message says so.
- No built-in resources in a bundle warns and continues, matching the confirmed warn-and-continue rule for icons (AD-19).
- Headless runs need no built-in resources in either mode and never load an icon, because the window module cannot activate in the `headless` environment (AD-8). `//player:bluelava-player-headless` ships without them.
- The window provider sets the icon with `sulfur_window_set_application_icon`, which compositor-drawn frames and task switchers show, and with `sulfur_window_set_title_icon`. Only when both report `SULFUR_STATUS_UNSUPPORTED` does the window open without one; development mode then logs one info line (`WindowRequest.developmentDiagnostics`) and bundled mode stays silent. Any other failure is a warning.

### PD-7. Game-defined UI is a library-neutral description built by the UI provider and bound to components

Proposed by Claude for milestone 11 "Game-defined UI" (2026-12-05); awaiting the owner's review. Blue Lava implements no control, layout, drawing, focus or input dispatch. Games describe interfaces; the selected `bluelava.ui` provider builds them with its own toolkit, so a game can bring its own toolkit by supplying another provider (AD-4).

- `//modules/ui:ui_api` (no Core, no Sulfur) holds `UiCapability`, `UiControlDescription` (kind, identifier, text, `UiPlacement`, container gap and padding, slider range, initial value, enabled, visible, children), `UiControlKind` (`column`, `row`, `label`, `button`, `checkbox`, `slider`), `UiControlHandle`, `UiControlListener`, `UiStatus`, `UiFailure` and `validateUiDescription`. Values are numbers: a checkbox is 0 or 1, a slider its value; labels and buttons have text. Identifiers are unique among a provider's live controls. Listeners hear only user changes, never programmatic ones, so a binding never hears its own write.
- The Sulfur provider (`bluelava.ui.sulfur`) implements `UiCapability`. Rows and columns are detached Sulfur panes with Sulfur's row and column layout, controls are Sulfur labels, buttons, checkboxes and sliders inserted with `sulfur_pane_insert_control`, and a top-level interface is inserted into the window's default pane (AD-24) with its placement as the Sulfur layout item. It keeps only the handle, identifier and parent maps, and forwards `sulfur_ui_event_type` activations, `sulfur_ui_checkbox_event_type` and `sulfur_ui_slider_event_type` value changes to listeners. A control's optional `icon` is loaded with `sulfur_visual_load` from its resource location and set with `sulfur_ui_control_set_icon`; its optional `skin` is set as the background artwork with `sulfur_ui_control_set_skin_file`. Both are resource identifiers resolved through the provider registry.
- `//modules/ui:ui_binding` (Core and `ui_api`, no Sulfur UI or window library) works with any provider:
  - `UiBindings` binds a control to one component property of one entity (domain identifier, entity, component type, property). `display` pushes the property into the control, as text for labels and buttons and as a value for checkboxes and sliders, from one `SULFUR_RUNTIME_PREPARE` hook at `uiBindingPriority` (-50), after the domains' `prepareRender` systems and before the window frame, and only when the value changed. `edit` writes user changes back through Core's component properties; a button writes its `activationValue` on each activation. `both` does both. A binding ends with its control or domain; a property that cannot be read or written is reported once on stderr and retried.
  - `ScriptUiApi` serves the new `ui` script API surface (`ScriptApiSurface.ui`, setting `scripting.api.ui`, off by default per PD-1): `ui_create`, `ui_destroy`, `ui_find`, `ui_set_text`, `ui_set_value`, `ui_value`, `ui_set_enabled`, `ui_set_visible`, `ui_bind` and `ui_unbind`. Adding the surface to Core's enum keeps one grant mechanism for every surface; Core still knows nothing about UI beyond the surface name.
- Buttons drive gameplay by writing component state rather than by calling script callbacks, so no-code content can wire a menu without a script. Systems, native or scripted, react to the state.
- Not decided or not done yet:
  - How installed game content stores interface descriptions. The likely shape is structured Wardrobe records beside prefabs (`@ui:<identifier>`, AD-13) that the Player builds after `applyManifest`, but nothing reads or writes them yet.
  - The active UI provider supplies `UiBindings` and `ScriptUiApi` for each authorized script. The script owns its bindings and created controls.
  - Text entry, lists, images and modals are not described yet. Text entry also needs a Sulfur control.
  - The SDK in `external/sulfur` predates Sulfur's radio button, switch and selection group controls; re-acquiring it makes them available to describe.

### PD-8. Scene presentation is a capability whose Sulfur provider is glue over Sulfur's scene renderer

Proposed by Claude for "Scene presentation" (2026-12-05); awaiting the owner's review. Blue Lava adds no rendering, camera, viewport, lighting, material or mesh system: Sulfur's `sulfur_graphics_scene_renderer` (`graphics_scene.h`) draws the scene with the scene's own cameras, lights, materials, meshes and background.

- `bluelava.scene.presentation` is an overridable capability, separate from `bluelava.scene` so simulation-only builds can link Scene without Graphics. `//modules/scene:scene_presentation_api` (`scene_api` and `graphics_api` only) holds `ScenePresentationCapability`, `ScenePresentationDescription`, `ScenePresentationHandle`, `ScenePresentationStatus`, `ScenePresentationFailure`, `boundViewpoint` and `scenePresentationPriority`.
- The Sulfur provider `bluelava.scene.presentation.sulfur` requires the Sulfur scene and graphics modules (AD-4), so Core tears it down before both. Like graphics (AD-23), one source builds two targets: `scene_presentation_sulfur` over `graphics_sulfur` and `scene_presentation_sulfur_offscreen` over `graphics_sulfur_offscreen`. The latter is also eligible in the `server` environment.
- Association: `presentInPane` and `presentOffscreen` take a scene instance, the graphics module's own `PaneDescription` or `OffscreenTargetDescription`, and a `ScenePresentationDescription`. The provider creates the pane or target through `GraphicsCapability` with its own graphics renderer and returns its `GraphicsHandle`, so the game moves, resizes, restacks and samples it through the graphics capability. The surface is destroyed only with its presentation.
- Renderer: one `sulfur_graphics_scene_renderer` per presentation, created on the graphics module's context (`SulfurGraphicsAccess.nativeGraphics`) over the instance (`SulfurSceneAccess.nativeInstance`).
- Preparation: one `SULFUR_RUNTIME_PREPARE` hook at `scenePresentationPriority` (-150) calls `sulfur_graphics_scene_renderer_prepare` (automatic deformation) for every presentation, after the scene module evaluates instances at -100. A change to the instance's spatial, material or lighting revision, its bound viewpoint or the selected camera invalidates the surface, so on-demand targets and panes are drawn again and a pane's retained frame no longer holds renderer resources. When preparation reports `RESOURCE_BUSY`, the surface is invalidated, a target's submission is awaited with `sulfur_graphics_target_wait`, and preparation runs once more. A failed preparation returns its status, so Sulfur's run stops (as in AD-17).
- Camera and aspect: the description's `camera` is a camera occurrence or `boundViewpoint` (the default), which follows the scene's binding (`sulfur_scene_instance_binding`) as it changes. `sulfur_graphics_scene_camera_prepare` receives it with the surface's width over height each time the surface is drawn. A camera that does not exist, or a scene that binds no viewpoint, is refused with `invalidCamera` when the presentation is created or the camera selected.
- Document interaction: `SulfurScenePresentationInput` accepts pointer phases and keyboard events routed by the host and returns Sulfur's capture or consumption result. Focus loss and input cancellation clear document input through Sulfur. Before evaluation, the first visible presentation using the bound viewpoint supplies the current viewport dimensions. Pointer input uses the receiving surface's viewport.
- Drawing: inside the surface's existing graphics renderer, the provider clears to `clearColor` (Sulfur's draw never clears) and calls `sulfur_graphics_scene_renderer_draw` with depth test and write, back-face culling, and the description's `drawBackground` and `shadowAtlasSize` passed through unchanged. A draw failure cannot be returned by the graphics renderer, so it is returned from a `SULFUR_RUNTIME_PRESENT` hook, as AD-23 does for panes.
- Destruction order: a presentation releases its surface first (Sulfur destroys or defers the pane; a target is awaited and destroyed), then `sulfur_graphics_scene_renderer_destroy`. This happens on `destroyPresentation`, on provider deactivation (newest first), and when the scene module announces that the instance is about to be destroyed. For that, the scene module now emits `sceneInstanceDestroyingEventType` (`SceneInstanceDestroyingEvent`: context identifier and instance handle) through the runtime's Sulfur event context, synchronously, before every `sulfur_scene_instance_destroy`: from `destroyInstance`, from domain destruction (including during `EngineContext.destroy()`, through the event context it keeps from activation) and from its own deactivation. This follows AD-27. Every renderer is therefore destroyed before its instance, and, because the provider depends on the graphics module, before the graphics context.
- Both Players register the provider (`//player:bluelava-player` the windowed build, `//player:bluelava-player-headless` the offscreen build). Neither adds `bluelava.scene.presentation` to its built-in capability set; a game or `--capability` requests it.
- `integrations/sulfur` declares `<sulfur/graphics_scene.h>`.
- Not decided or not done yet:
  - A scene that binds no viewpoint is presented through the viewpoint Sulfur generates for it (AD-26).
  - Pane presentations are covered by the offscreen tests' code path only. No test opens a window with a scene pane yet; the manual window test target is where one would go.
  - Which entity or prefab owns a presentation, and how installed game content describes one, is not decided.
  - Windowed presentations route pointer, keyboard, and text input through Sulfur panes. Remaining touch coverage is recorded under request 017.
  - Host navigation and environment lighting remain open.

### PD-9. Entities are associated with scenes through components the scene provider follows

Proposed by Claude for "Entity and scene association" (2026-12-05); the owner answered its four open questions the same day (shared world plus swappable or appended scenes, transforms with one clear authority, inactive entities hidden but not destroyed, script access through safe handles), and the result awaits review. Core keeps gameplay identity and knows nothing about scenes; Sulfur keeps the scene graph and its evaluation. The association is ordinary component data, so prefabs, the designer, serialization and scripts describe it with no scene-specific schema (AD-13, "one authoritative definition of shared metadata").

- `//modules/scene:scene_entity_api` (`scene_api` and Core) holds four components and one interface:
  - `SceneInstanceComponent` (`bluelava.scene.instance`, editable `scene`): the entity owns an instance of that scene resource in its own domain and the domain's convention. An empty `scene` holds none. The entity holding a domain's world, or one floor of it, holds this component.
  - `SceneNodeComponent` (`bluelava.scene.node`, editable `node`): the entity is represented by the one occurrence named `node` in the instance of the entity it relates to through `bluelava.scene.host` (`sceneHostRelationship`). Binding neither creates nor removes anything in the scene, so a door, spawn point or switch in an authored level gets gameplay identity without being copied.
  - `SceneMountComponent` (`bluelava.scene.mount`, editable `scene` and `parent`): the scene is placed into the host's instance, beneath the occurrence named `parent` or at the top. The provider adds a definition to the host instance (`sulfur_scene_instance_add_definition`), instantiates it there (`sulfur_scene_instance_instantiate`), fills it with the scene (`sulfur_scene_instance_replace_subscene`) and records the placed occurrence as the entity's node. Many entities therefore share one world instance and one presentation; appending a floor is one more mount entity, swapping one is a change of its `scene` (the same definition's subscene is replaced in place), and removing the component or destroying the entity removes the occurrence and definition. An entity holds a node binding or a mount, not both (`SceneStatus.unsupported`).
  - `SceneTransformComponent` (`bluelava.scene.transform`): the representing node's transform relative to its parent, as translation, rotation quaternion and scale in Sulfur's evaluated coordinates, with an `authority` field. `"scene"` (default): the scene, its animations and sensors drive the node and the component is overwritten with the evaluated transform after each frame, so attaching it moves nothing. `"gameplay"`: the component is written to the node (`sulfur_scene_instance_set_local_f64`, or `set_root_f64` for an entity's own instance) when it changes and whenever the node is bound or placed again; the node's authored placement position is disabled, because gameplay took it over with the rest of the transform. Switching from scene to gameplay keeps the last evaluated transform, so nothing jumps. Any other authority is reported. Nodes placed in a reference frame report `unsupported`, since Sulfur does not publish the frame's evaluated transform.
  - `SceneEntityAssociation`: `entityInstance`, `entityNode`, `nodeEntity` (a node, or its nearest bound or placed ancestor, otherwise the instance's owner; so a pick hit answers with gameplay identity), `associationFailure`, and `playAnimation`, `stopAnimation` and `setLightColor` on the entity's representation.
- Visibility: an inactive entity's representation is hidden with `sulfur_scene_instance_set_hidden(true)`, not destroyed; activating the entity clears the flag, so the scene's own authored and animated visibility applies again. That covers a bound node, a placed scene and every top-level occurrence of an entity's own instance (so deactivating a floor's entity hides the floor).
- Animation and behavior: each instance has a Sulfur scene document runtime (AD-26), stepped from the evaluation hook with the domain's simulation time. `playAnimation` plays a clip of the instance holding the representation by name through `sulfur_scene_document_runtime_set_animation` at full weight, replacing only that entity's previous clip, so clips of different entities play and blend together. For an entity placed with `SceneMountComponent`, `playAnimation` plays a clip of the mounted scene itself. The host's document runtime plays only its own document's clips, so the provider plays mounted clips with Sulfur Animation: it maps the mounted scene's occurrences and definitions to the host's from the subscene mapping (`sulfur_scene_get_subscene`, `sulfur_scene_get_occurrence_definition`, `sulfur_scene_next_occurrence`), advances each clip with `sulfur_animation_playback_advance` at the domain's simulation time, and applies the clips of each host with one `sulfur_animation_apply_layers` call after the host is evaluated. A clip stops when its entity leaves that mount or the mount is replaced; a structural change to the host remaps it.
- Scripts: `//modules/scene:scene_script` serves `scene_play_animation(domain, entity, name[, loop])`, `scene_stop_animation(domain, entity)` and `scene_set_light_color(domain, entity, r, g, b)` on a new `ScriptApiSurface.scene`, off by default like every surface (PD-1). Scripts name entities by domain and entity identifier, the same handles they already use; no native pointer reaches them.
- The Sulfur provider registers all four components as its own types, so Core refuses to deactivate it while entities hold them and unregisters them on deactivation, as for every module-owned type. It follows Core's `componentLifecycleEventType`: `added` (directly, from a prefab, or from a deferred flush) creates the instance, binding or placement; `removed`, which Core also emits when the entity or its domain is destroyed, undoes it. No Core change and no Blue Lava event mechanism was needed.
- Core has no property-change event, so component edits and entity activation are applied from the existing evaluation hook (priority -100), before evaluation, like UI bindings (PD-7): instances first, then bindings and placements, then visibility and gameplay transforms; scene-authority transforms are read back after evaluation. A binding or placement waiting for its host relationship or the host's instance tries again each frame, because prefabs add relationships after components. A host instance that is destroyed returns its bindings and placements to waiting.
- Failures are not silent: a scene that cannot be instantiated, a name that matches no occurrence, or an unknown transform authority is reported once on stderr and kept as the entity's `associationFailure`.
- Node names: `sulfur_scene_instance_find_occurrence` finds the occurrences of a name, independently of the format. A name that several occurrences share binds to the first.
- Scene-authority transforms are decomposed in double precision with `sulfur_transform_decompose_trs_f64`.
- Not decided or not done yet:
  - Whether an entity's own instance can take a convention other than its domain's.
  - Changing the `bluelava.scene.host` relationship takes effect when the node is bound or placed again (name, scene or structure change, or the component re-attached), because Core reports no relationship changes.
  - The active Scene provider supplies `ScriptSceneApi` when the game and script grant `scripting.api.scene`.
  - A presentation component (PD-8's open question on which entity owns a presentation).
  - Prefab instantiation is covered by the same component events but has no scene-specific test yet.

### PD-10. Shader definitions are Wardrobe records; Sulfur creates and runs the shaders; compute is an optional capability

Revised by the project owner on 2026-12-05 (shader definitions, compute device management, server-side compute, shader compilation), and again the same day: Blue Lava has no device selection logic whatsoever. Applications say what they want done, and Sulfur decides which devices do it. Implemented by Claude against Sulfur main `4f7066d` ("Shader to scene integration"); awaiting the owner's review of the implementation. Blue Lava holds no Vulkan pipeline management and executes no shader itself: it stores definitions, loads them through Core's providers and resource cache, checks content trust, and hands SPIR-V and parameters to Sulfur's public shader, scene renderer and Compute APIs.

- **Shader definitions.** `bluelava.core.shader_model` holds `ShaderDefinition`: the kind (`geometry`, `postProcess`, `compute`), one compiled program resource and entry point per stage, parameter declarations with defaults, texture bindings and compute requirements (local size, shared memory, buffer bindings, and required features named as Sulfur's `sulfur_compute_capabilities` fields). `ShaderStageProgram.source` may name a stage's source resource for development tooling; runtime applications never read it. A definition names resources only, so it does not depend on the graphics or compute provider that runs it. `validateShaderDefinition` checks the structure for each kind, including Sulfur's limits for geometry and post-processing shaders (four float parameters, texture slots 0 to 3, a post-processing shader sampling its frame in slot 0).
  - Storage: structured records in the singular `shader` drawer at `@shader:<identifier>`, as prefabs are (AD-13). `encodeShaderRecord` and `decodeShaderRecord` (`bluelava.wardrobe.manifest_store`) store enums by name, and `WardrobeResourceProvider` implements Core's `ShaderDefinitionProvider` (`upsertShaderDefinition`, `shaderExists`, `loadShaderDefinition`). No JSON file format exists.
  - A shader identifier is `provider://definition`. `ResourceProviderRegistry.resolve` (now public) finds the provider, which must implement `ShaderDefinitionProvider`. Stage program identifiers are absolute resource identifiers in any provider.
- **Resource management.** `loadShaderSource` (`//modules/shader:shader_resource`) loads the definition, validates it, reads each stage program through the context's `ResourceCache`, checks the SPIR-V magic number and makes the entry depend on each program, so invalidating a program reloads every shader built from it for later users. Cache classes: `bluelava.shader.program` (`ShaderProgramLibrary`: definition and code), `bluelava.shader.sulfur_graphics` (Sulfur graphics shaders) and `bluelava.compute.program` (Sulfur compute programs). Blue Lava adds no shader cache of its own.
- **Content trust.** `ExecutableKind.shader` joins AD-22's kinds. Core's per-context `ContentTrust` holds the policy and each resource provider's `ContentOrigin` (source, origin, integrity verification). Installed games and verified official expansions are trusted. A mod's shaders need an `ExecutableKind.shader` authorization, and `--allow-mod` and `--deny-mod` apply to them. A provider with no recorded origin is refused. The check covers the definition's provider and every stage program's provider before Sulfur sees any code (`ShaderStatus.untrusted`, `ComputeStatus.untrusted`), because Sulfur's structural validation is not a security sandbox. The Player records the game database provider as `installedGame`.
- **Graphics shaders and associations.** `bluelava.shader.sulfur` requires the Sulfur graphics provider and runs in the `client`, `headless` and `designer` environments. The `shader_sulfur_offscreen` build is also eligible for the `server` environment. It creates shaders with `sulfur_graphics_shader_create` from the definition's stages (Sulfur supplies the default vertex stage) once a graphics target exists, shares one per definition through the cache, and destroys them through the cache before the graphics context goes (`retireAll` at shutdown).
  - Entities: `ShaderMaterialComponent` (`bluelava.shader.material`: editable `shader` and `section`, -1 for every mesh section) gives an entity a geometry shader and a parameter block starting from the definition's defaults. Prefabs carry it as component data. Edits apply from a `SULFUR_RUNTIME_PREPARE` hook at -120, before presentations prepare.
  - Scene presentation applies each binding to the occurrences that represent the entity, through PD-9's associations, with `sulfur_graphics_scene_renderer_set_occurrence_shader` (deepest binding wins, cleared when removed). `ScenePresentationDescription.postProcessShaders` runs post-processing shaders in order with `sulfur_graphics_draw_post_process`, through two intermediate targets, the last pass writing the surface. Without an active shader provider a non-empty list is refused.
  - Draw definitions declare uniform or storage buffer bindings and may name byte resources for defaults. Shader cache entries keep the programs and defaults alive. Scene Presentation owns native shader variants for per-entity and per-pass buffer overrides. It retires each variant once Sulfur releases the renderer's references.
  - Scripting: `ScriptApiSurface.shader` (`scripting.api.shader`, off by default per PD-1) sets and reads entity and workload parameters. Scripts receive no programs, buffers or native handles.
- **Compute.** `bluelava.compute.sulfur` provides `bluelava.compute` and `bluelava.math` in client, server, headless, and designer environments. Math array operations use Sulfur's high-level Math context through native Scheduler jobs. For programmable workloads, Sulfur validates the SPIR-V and declared bindings.
  - No device selection: `ComputeCapability` has no device handles. A buffer is a `sulfur_buffer` from `sulfur_buffer_create` with automatic memory placement, and a program's pipeline comes from `sulfur_compute_prepare`, which names no device. Sulfur decides where each runs, keeps buffers where they are processed and moves them when that changes. Blue Lava never opens, selects or borrows a device.
  - A workload binds ranges of its buffers to the program's bindings and dispatches a fixed number of workgroups in up to three dimensions; its parameters are the push constants. Applications read and write buffers through the capability, and Sulfur synchronizes on access.
  - Execution: scheduled workloads run in creation order in `SULFUR_RUNTIME_UPDATE` after domain systems. Explicit dependent batches submit asynchronously with `sulfur_compute_submit_batch` and retain their workloads until completion. The Graphics shader service dispatches Graphics-owned compute on Sulfur's graphics context and accepts shared buffers and writable textures.
- **Shader compilation.** `glslc` and `spirv-val` from the Vulkan SDK (`vulkan_sdk_tools`, a `dev_dependency` in `MODULE.bazel`) compile and validate test shaders at build time (`//modules/compute:scale_offset_spirv`, `//modules/shader:tint_spirv` and `swap_spirv`). The Builder and Designer will use the same tools. The Player and Server consume precompiled SPIR-V resources and link no shader compiler.
- Not decided or not done yet:
  - High-level Math and rendering resource interoperation and authoring of workload dependencies are tracked under request 016.
  - Designer and Builder shader compilation tooling.
  - Origins of providers other than the game database, such as `builtin://`, are not recorded yet, so their shaders are refused.
  - Offscreen targets whose renderer draws nothing were seen to make the runtime tick fail with `INVALID_ARGUMENT` in an earlier compute test; not investigated further.

### PD-11. Each resource provider registry is a Sulfur asset provider with its own scheme

Proposed and implemented by Claude on 2026-12-06 for "Retool Blue Lava for Sulfur's abstracted API"; awaiting the owner's review.

- `ResourceProviderRegistry` registers itself with `sulfur_asset_provider_register` under a scheme of its own, `bluelava-resource-<n>`, when it is created, and unregisters before its providers are destroyed. Sulfur's record cache is process-wide and keyed by location, so a scheme per registry keeps two engine contexts from sharing records.
- `nativeLocation(identifier)` gives `<scheme>://<provider>/<percent-encoded resource path>`. Sulfur resolves relative references with its own URL rules and calls the registry's callback, which refuses a reference that leaves the source's scheme, provider or drawer. That keeps the authorization the earlier resolver callbacks enforced without any resolver code in Blue Lava.
- Scenes, UI icons and skins, window icons and the resource cache all name resources by provider location. Blue Lava adds no cache: `ResourceCache` stays the owner of game resource identity (AD-14), and Sulfur caches what it decodes.

### PD-12. Sulfur adapters are selected by linking, not by Blue Lava code

Proposed and implemented by Claude on 2026-12-06 for "Retool Blue Lava for Sulfur's abstracted API"; awaiting the owner's review.

- Blue Lava includes no format-specific or language-specific Sulfur header. Sulfur chooses the scene loader (`sulfur_scene_document_load_memory`) and the language adapter (`sulfur_embed_context_open`).
- Sulfur finds those adapters in the libraries the executable links. An executable that loads X3D scenes links `@sulfur_sdk//:sulfur_format_x3d`, and one that runs a language links `@sulfur_sdk//:sulfur_embed_<language>`. Shipping the library only as runfiles is not enough, because Sulfur's lookup resolves against the libraries already loaded.
- `tools/acquire-sulfur.sh` generates one `sulfur_<module>` and one `sulfur_<module>_runfiles` target per Sulfur module from the distribution's manifest, each including the module's transitive requirements.
- Script functions with fixed parameter types are registered with `sulfur_embed_register_typed_binding`, so every language reaches them through Sulfur's marshalling. Variadic or dynamically typed functions stay untyped (`sulfur_embed_register_bindings`) and are bound only where the adapter supports it.

### PD-13. Modular, game-defined persistence coordinated by Core over neutral providers

Proposed and implemented on 2026-12-07 for Complete Blue Lava Persistence and Simulation Configuration; awaiting the owner's review.

- **Core coordination (`bluelava.core.persistence`)**: `EngineContext` owns one `PersistenceManager` (`context.persistence()`), keeping Core independent of Wardrobe and all presentation capabilities (`graphics`, `window`, `input`, `ui`). Core defines open-ended named `PersistenceScopeDefinition`s, declarative `PersistencePolicy` inclusion/exclusion/override rules, `PersistenceAuthority` enforcement, `PersistenceParticipant`, `PersistenceStorageProvider`, and `MemoryPersistenceStorageProvider`.
- **Metadata (`bluelava.core.types`)**: `PropertyDescriptor` records `PropertyPersistence` (`persistent`, `transient`, `runtimeOnly`, `reconstructedFromResource`) and `PropertyReferenceKind` (`none`, `entity`, `resource`). `TypeDescriptor` adds `schemaVersion` and optional `TypeSerialize`/`TypeDeserialize` custom serializers. `runtimeOnly` and `unsupported` properties can never be serialized even under policy overrides.
- **Wardrobe provider (`bluelava.wardrobe.persistence_store`)**: `WardrobePersistenceStorageProvider` implements `PersistenceStorageProvider` over embedded `WardrobeNativeClient` (`wardrobe_*` C API with unified BSON/JSON intake) using singular drawers (`save_manifest`, `save_entry`), native BSON binary encoding for `PropertyValueKind.bytes`, interactive Wardrobe transactions (`wardrobe_begin_transaction` / `wardrobe_transaction_execute_bson` / `wardrobe_commit_transaction` / `wardrobe_rollback_transaction`) for atomic multi-record checkpoints, incremental updates, and multi-scope batches (`PersistenceManager.saveScopesAtomic`), atomic command batches (`wardrobe_batch`) for save deletion, Wardrobe's `DurabilityPolicy::Strict` for per-commit WAL durability on embedded local stores, and `wardrobe_close_checked` on close. Durability is owned by each persistence provider according to its configured durability policy (`PersistenceDurabilityPolicy`, `durableCommits`, `checkedClose`), not application-managed flushing; `PersistenceStorageProvider` has no `flush()` operation and `external-requests/003-persistence-durability-and-transactions.md` is closed without requesting a Wardrobe flush or checkpoint API.
- **Participants & restoration**: Core participants (`domains`, `entities`, `components`, `relationships`, `systems`, `game-data`) and active capability modules (`scene`, `scene.presentation`, `physics`, `audio`, `compute`, `graphics`, `shader`, `input`, `ui`) implement `PersistenceParticipant`. Restoration validates metadata/compatibility/trust, runs chained migrations, stage-validates all participants before mutating live state, restores in `(restoreStage, restoreDependencies)` topological order, and runs `reconstructTransient`.
- **Scripting & Player**: `ScriptApiSurface.persistence` (`scripting.api.persistence`, off by default per PD-1) exposes authorized persistence functions and the `"persistence_lifecycle"` event through `ScriptPersistenceApi`, with authorization enforced in Core. Player mounts configured Wardrobe stores (`--save-store`), restores configured saves (`--load-save`) without duplicating startup prefabs, defaults to local single-player authority (`--no-local-authority` to disable), and executes `lifecycleShutdown` triggers on clean exit.
- **Simulation configuration**: `DomainConfig.maxElapsedNanoseconds` and `DomainConfig.maxFixedSteps` are annotated `@Editable`, validated consistently via `validateDomainConfig` inside `validateGameManifest`, serialized in Wardrobe `manifest` records (omitting defaults on write to respect `external-requests/002-read-only-open-rejects-drawers-with-many-field-names.md`), and preserved through domain persistence checkpoints.

### PD-14. Unified content packages, shared cooking library, and strict production/dev Player split

Proposed and implemented on 2026-12-08 for Blue Lava Project Structure, Cooking, Expansions and Mods; awaiting the owner's review.

- **Unified manifest (`bluelava.core.manifest`)**: `GameManifest` is extended in place with `ContentPackageKind` (`game`, `expansion`, `mod`), `targetGameIdentifier`, `compatibleGameVersions`, `publisher`, `packageDependencies`, `conflictingPackages`, `resourceContributions`, `ContentOverridePolicy`, `requestedAuthorizations`, `PackageSignatureMetadata`, and `autoActivate`—no separate runtime manifest system for expansions or mods.
- **Core package coordination (`bluelava.core.content_package`, `bluelava.core.resource`)**: `EngineContext.packages()` owns `ContentPackageManager`, library-neutral `ContentPackageBackend` (implemented by `WardrobePackageBackend`), deterministic topological dependency/conflict/version resolution (`resolveContentPackages`), optional `PackageEntitlementValidator`, `LayeredPrefabProvider`/`LayeredScriptDefinitionProvider`/`LayeredShaderDefinitionProvider`, and multi-package resource override precedence on `ResourceProviderRegistry` where explicit package-qualified references (`<pkg>://...`) are never overridden and `ContentTrust` always checks the winning supplying package's `ContentOrigin`.
- **Shared cooking (`//cooking:bluelava_cooking`, MIT)**: Reusable by Development Player, Builder, Designer, and CI. Discovers the standard singular-category development project layout (`project/game/`, `project/expansion/<id>/`, `project/mod/<id>/`, or standalone expansion/mod projects), uses configurable Wardrobe database base names (never hard-coded `"wardrobe"`), performs incremental SHA-256 cooking via Sulfur Math with staged atomic swaps and `wardrobe_close_checked` (retaining prior valid databases on cook failure), compiles GLSL to SPIR-V via `glslc`/`spirv-val`, generates `@integrity:manifest` (`SignedContentManifest`), supports interactive live updates (`DevelopmentLiveUpdater`), and assembles production bundles (`ContentCooker.assembleBundle`) without source files.
- **Production vs. Development Player (`player/`)**: Production binaries (`bluelava-player`, `bluelava-player-headless`) have zero Bazel dependency on `//cooking`, discover bundled `content/` + `mod/` layouts, verify Ed25519 signatures, load user `PackageActivationPreferences`, and reject `--project` / `--dev-trust`. Development binaries (`bluelava-player-dev`, `bluelava-player-dev-headless`) inject `cookDevelopmentProject` and execute cooked outputs through the exact same Player package pipeline.
- **Script builds**: The CLI runs the base game's `script/src/build.sh` before `run`, `cook`, and `build` when the caller passes `--dev-trust`. Shared discovery skips `script/src/`. Validation, Player startup, and live recooking use runtime-ready resources without invoking the hook.
- **Scripting & Persistence**: `ScriptApiSurface.packages` (`scripting.api.packages`, off by default per PD-1) exposes neutral package discovery/status/activation/ordering bindings (`ScriptPackageApi`) and `"package_lifecycle"` events without Wardrobe handles. Persistence stamps active package dependencies and `packageActivationOrder` and validates restore compatibility under `PersistenceContentDependencyPolicy` without discarding authoritative state or elevating trust.

### PD-15. Reusable Core game session management and provider-managed durability

Proposed and implemented on 2026-12-08 for Complete Game Session Management and Correct Persistence Durability Requirements; awaiting the owner's review.

- **Provider-managed durability (`bluelava.core.persistence_model`, `persistence_storage`, `persistence`, `bluelava.wardrobe.persistence_store`)**: Durable persistence is decoupled from explicit flushing. `PersistenceStorageProvider` removes `flush()`, and `PersistenceStoreCapabilities` reports `PersistenceDurabilityPolicy` (`none`, `relaxed`, `strict`), `durableCommits`, and `checkedClose`. Local embedded Wardrobe stores report `strict` durability backed by Wardrobe `0.26.725`'s default `DurabilityPolicy::Strict` per-commit WAL durability and `wardrobe_close_checked`. `PersistenceManager` adds `waitPendingAsyncChecked`, `closeStorageProvider`, and `closeOwnedProviders` so pending write and checked-close failures are never silently discarded during saves, session transitions, or shutdown.
- **Core session coordinator (`bluelava.core.session`, `EngineContext.session()`)**: Reuses existing `DomainManager`, `PrefabRegistry`, `PersistenceManager`, `ResourceCache`, and Sulfur events (`sessionLifecycleEventType`) without duplicating persistence or domain management. Supports `enterMainMenu`, `startNewGame`, `listSavedGames`, `findLatestSavedGame`, `continueLatestGame`, `saveGame`, `loadGame`, `pauseGameplay`, `resumeGameplay`, `endSession`, `returnToMainMenu`, and `requestExit` across menu and gameplay domains without restarting the executable.
- **Manifest & extensibility (`SessionManifestConfig`, `SessionLifecycleHandler`)**: `GameManifest.session` declares menu vs. gameplay domains, session persistence scopes, startup mode (`startInMainMenu`), and policies (omitted from Wardrobe BSON when empty). Games and Player capability bridges register `SessionLifecycleHandler` hooks to customize initialization, restoration, cleanup, pause presentation, and UI/cutscene coordination while keeping Core independent of optional modules.
- **Authority & scripting (`ScriptApiSurface.session`, `ScriptSessionApi`)**: Disabled by default per PD-1; enforces `allowScriptSessionControl`, client vs. authoritative execution boundaries, and per-scope script persistence permissions (`allowScriptRead`/`allowScriptSave`/`allowScriptRestore`) in Core. Player adds `--continue-game`, registers `PlayerSessionPresentationHandler`, and propagates shutdown persistence and checked-close errors as non-zero exit codes.

### PD-16. Player and dedicated Server share runtime application initialization

- `//application:application` owns the shared runtime application code for game content, module discovery and selection, Wardrobe persistence store initialization, startup restoration, and runtime execution. Player owns presentation and live development updates. Server owns deployment policy and process signals. Both continue to use Core's sessions, domains and configuration over the Sulfur Runtime.
- `//server:bluelava-server` selects the server execution environment. It runs the manifest's gameplay domains and applies deployment settings from an operator-supplied read-only Wardrobe database before module activation. Runtime pacing is a host option. The manifest still defines each domain's simulation timing.
- The dedicated Server is an optional executable. The base build registers Math, Compute, Scene and Physics, and the game manifest or the deployment selects what to activate. Offscreen Graphics, Scene presentation and shaders, Audio, and Video are independently available with the `bluelava_server_offscreen`, `bluelava_server_audio`, and `bluelava_server_video` build definitions. Combining offscreen and Video enables video presentation and recording providers. Server video defaults to silent playback. Audio device output is a deployment or game setting.
- Authoritative gameplay uses the existing GameplayScripting module and the game's configured script surfaces. During startup restoration the Server activates scripting support for the gameplay domains and begins game-wide scripts after restoring the saved session.
- Server session completion runs configured shutdown persistence, waits for writes, and checks storage close. Stored saves can be selected by scope or through Core's latest-save selection.
- The optional Sulfur WebTransport SDK companion supplies both transport roles. Network deployments can also supply trusted modules using the capability registry.

### PD-17. Artifact-scoped redistribution notices

- The CLI uses the SDK publisher's `redistribution-notices.json` for each shared library and worker it already selected. Entries identify the artifact by its package-relative path and SHA-256 digest. SDK publishers own the associated license text and statically incorporated dependency notices. System libraries supplied by the operating system are outside the bundle.
- The CLI copies applicable notice text into `licenses/THIRD-PARTY-NOTICES.txt`, retaining every component attribution when two entries share the same text. A publisher can request a separate, flat destination for a notice that must remain a standalone file. Blue Lava's MIT license and notices supplied by the game author retain their own names.
- Custom Player executables and built-in resource trees can supply an adjacent `.notices.json` with the same format. A licensing inventory determines the notices in the bundle.

## Open questions

- Linked providers. The Player links the Sulfur providers statically and registers them in `player/source/bluelava/player/providers.d`. Since AD-16, a different library can supply a capability as a native module without relinking the Player, subject to the native module trust policy. Whether the Sulfur providers themselves should also ship as native modules, which would need a C ABI wrapper around D modules, is still open.
- Wardrobe remains independently selectable through its Bazel target. Gameplay scripting is a Core module enabled by the game host.

## Player Foundation milestone scopes

No written definition existed for milestones P04 to P11, so each scope below was derived from the milestone title and the decisions above. Each milestone is done when its acceptance items pass under `bazel build //...` and `bazel test //...`.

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
- The loaded manifest supplies the window title and icon in both development and packaged launches. The Player uses Blue Lava branding when launched without a game and uses the built-in icon when a game omits its icon.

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
- `EngineContext.applyManifest` creates startup domains and then instantiates the startup instances in declaration order, after the manifest's modules are active so their component types exist. A failed instantiation stops the Player with a message naming the domain, the prefab, its resource and the cause (AD-21).
- Startup instances are stored and read with the rest of the manifest record in Wardrobe.

### P09. Dynamic provider and game module discovery

- Before the manifest is applied, the Player discovers the native modules stored in the game database's `module` drawer through `WardrobeModuleDiscovery` and loads those its trust policy permits (AD-16), so a game can ship its own modules without relinking the Player.
- `--module PATH` loads a native module from the filesystem through the versioned C ABI. This is how a different library supplies a capability provider without relinking the Player. Explicit `--provider` selection still decides between several providers.
- A permitted module that fails to load or register stops the Player. A module the trust policy refuses is reported, not silently skipped.

### P10. Local authoritative execution

- The Player is the only authority for the domains it runs locally: there is no network transport, replication or remote session in this mode. Multiplayer authority stays with the Server.
- After the manifest is applied, the Player starts every startup domain. The Sulfur Runtime advances them each tick through the existing domain runtime hook, so systems run on Sulfur's runtime and scheduler only.
- A failed domain update stops the run with a non-zero exit. On exit the Player stops the startup domains in reverse order, shuts the runtime down and destroys the context.

### P11. Standalone headless build target

- `//player:bluelava-player-headless` is a separate binary that links Core and the Wardrobe integration only. It does not link the window, input or UI modules or the Sulfur client libraries, and always runs in the `headless` environment.
- The shared Player library no longer depends on the client modules. Each executable supplies its own linked providers.
- `bazel run //player:bluelava-player-headless -- --frames N` exits with status 0.
