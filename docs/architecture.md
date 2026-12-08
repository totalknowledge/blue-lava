# Engine internals

## Repository boundaries

Blue Lava is organized around reusable runtime components and development tooling. Runtime components must not depend on GPL development applications.

## Sulfur

Sulfur owns the native application runtime, event infrastructure, scheduling, graphics, mathematics, physics, scenes, windowing, input, UI, audio, networking and language embedding. Blue Lava must consume Sulfur public APIs and must not copy or modify Sulfur implementation.

Native integration should prefer D ImportC for Sulfur public headers and direct linking against Sulfur's compiled libraries. Direct `extern(C)` declarations are a fallback only when direct header consumption is unsuitable. Generated bindings may be evaluated when they avoid maintaining duplicated declarations. Wrapper libraries and manually duplicated APIs require a demonstrated technical requirement.

## Wardrobe

Wardrobe owns structured database and resource storage behavior. The optional native integration supports installed game content, configuration, prefabs, and binary resources. Project authoring, distribution building, and complete save workflows are longer-term uses.

Core exposes a database-independent `ResourceProvider` contract and an explicit per-`EngineContext` provider registry. Providers remain independently owned and may target separate databases. Resource retrieval returns owned byte values and metadata; active simulation state remains in memory. The Wardrobe provider is outside Core and uses persistent C ABI handles. It closes owned handles during deterministic provider destruction.

`BuiltinResourceProvider` (`bluelava.core.builtin_resource`) is a read-only provider registered by the Player under `builtin`. Development builds can resolve resources using Bazel runfiles. Bundled mode uses the paths associated with `bundle.json`. `ResourceCache` owns caching, and the default window icon is `builtin://branding/icon.png`. See AD-19 in the [architecture decisions](../ARCHITECTURE.md).

## Core

The core is a headless reusable library. It is independent of player executables, servers, designers, builders and development CLIs.

`bluelava.core` provides `EngineContext`, a reusable per-instance owner of one Sulfur Runtime. EngineContext exposes initialization, manual ticking, execution, stop, shutdown and destruction. It delegates Runtime phase hooks and Event Context registration and dispatch to Sulfur directly.

EngineContext owns native Runtime resources and performs deterministic destruction. It has no global state or singleton lifecycle. Multiple EngineContext instances may exist independently. Sulfur Runtime retains ownership of its Event Context and Event Loop.

EngineContext configuration covers Runtime execution and timing as well as the resource-cache budget. Domain creation is headless and spatially independent. The optional Scene and Physics providers configure spatial conventions for their own domain state.

Each EngineContext owns one independent DomainManager and may create multiple Domains. Domain identifiers are stable within the context, names and descriptions are descriptive metadata, and configuration is domain-specific. Domains have independent created, initializing, running, paused, stopping and stopped states. Domain simulation time is separate from real elapsed time and may use fixed, variable or manual execution. Time scaling and update frequencies are independent for each Domain.

Domains own their gameplay entities, components, systems, and module-specific state. Modules may participate in domain initialization, start, pause, resume, stop, and destruction. Initialization respects dependency order, and domain-owned resources prevent module unloading until cleanup completes. Sulfur Scene owns the scene graph.

Each EngineContext owns an independent ModuleRegistry. ModuleDescriptor values describe stable identifiers, display metadata, semantic versions, engine compatibility, dependencies, capabilities, execution environments and a factory. Registration stores descriptors only: it does not call factories, initialize native resources or execute module functionality.

ModuleDiscovery providers return explicit metadata. Built-in and statically linked modules are registered explicitly.

Each EngineContext owns an independent in-memory TypeRegistry. D types use compile-time reflection and Blue Lava UDA attributes to generate stable descriptors and type-safe property callbacks. Native modules provide equivalent C-compatible descriptors and callbacks explicitly. Registered object instances retain the owning type and prevent module-owned unregistration until released. Type lookup is independent of rendering and storage. Authorized native module loading is handled separately.

Domains own independent EntityManagers, ComponentManagers, and SystemManagers. Entities have stable in-domain identifiers, generation- and context-validated runtime references, optional names, descriptions, definition identifiers and tags. Active, inactive and destroyed states are independent of domain lifecycle; pause and stop preserve entities and components, while domain destruction deterministically destroys systems, components and entities. Named logical relationships remain within one domain and are cleaned without automatically destroying related entities.

`ComponentManager` (`bluelava.core.component`) reuses the owning `EngineContext`'s `TypeRegistry` (`TypeCategory.component`) to manage per-type contiguous aligned sparse-set pools (`ComponentPool`), authoritative metadata property access/validation, module/type unregistration guards, Sulfur `componentLifecycleEventType` notifications, coordinated deferred structural mutations, and dense serial/parallel multi-component queries (`forEach`, `forEachParallel` via `sulfur_scheduler_run_native`).

`SystemManager` (`bluelava.core.system`) registers D object, delegate, and C-callable gameplay/simulation systems across `preUpdate`, `fixedUpdate`, `update`, `postUpdate`, and `prepareRender` phases. It validates `requiredSystems` and `runBefore`/`runAfter` DAG constraints with cycle rejection, partitions conflict-free `parallel` systems into concurrent execution waves dispatched on Sulfur's native scheduler (`sulfur_scheduler_run_native`), and flushes structural entity/component mutation boundaries deterministically between waves.

Scripting exposes domains, entities, components, systems, gameplay events, and optional capabilities as one language-neutral binding space. Core maps `scripting.*` settings to Sulfur's execution policy. WebAssembly is enabled by default, each API surface is opt-in, and hosts select a linked language adapter and load scripts. See [Scripting](scripting.md).

## Modularity

Capabilities must remain explicitly selectable. Multiple contexts, statically linked modules, dynamically loaded native modules and third-party modules must be possible without introducing mandatory global initialization.

Native modules use a versioned C-compatible interface. See the host lifecycle below.

## Spatial dimensions and coordinate contexts

Blue Lava supports 2D, 2.5D, 3D and mixed-dimensional applications through a common architecture. It must not create separate dimensional engine cores or assume that every domain is three-dimensional, Cartesian or rendered.

Sulfur owns coordinate charts, dimensionality, reference-frame transformations, unit scaling, spatial measures and camera-relative rendering. Blue Lava uses those capabilities at domain or spatial-context boundaries. Spatial dimensionality, coordinate systems, units and scale may vary between contexts; they must not become global engine assumptions.

The Scene provider supports authored or configured axis and unit conventions. The Physics provider can create 2D and 3D worlds with independent domain settings.

## Native module and configuration lifecycle

Native module discovery and loading use a versioned C ABI independent of the Blue Lava release version. The public header at `include/bluelava/module.h` uses opaque handles, fixed-width integers, explicit structure sizes and function-pointer lifecycle and host-callback tables. Linux discovery validates the exported `bluelava_module_entry` entry point from either filesystem paths or in-memory Wardrobe BSON module payloads (`memfd_create`), registers `EngineModule` / `DomainModule` adapters automatically, provides versioned C host callbacks for engine metadata, domain state, and native `TypeRegistry` registration, and keeps libraries referenced while native resources remain active. Native modules must not expose D classes or runtime objects across the ABI.

The module registry validates required, optional and capability dependencies, transitive graphs, semantic version constraints, engine compatibility and execution environments before activation. Activation uses deterministic dependency order and reverse cleanup order.

Each `EngineContext` owns an independent `ConfigurationManager` and `GameManifest` binding (`bluelava.core.manifest`). Manifests declare engine compatibility, execution environments, module/capability requirements, startup domains, and authoritative setting policies (`ConfigurationSettingPolicy`) enforcing scoped overrides (`engineDefaults`, `gameDeveloper`, `officialContent`, `modification`, `userPreferences`, `deployment`, `runtimeState`), circumstance restrictions, and secret/confidential setting isolation.

`WardrobeResourceProvider` (`bluelava.wardrobe.resource`) executes canonical BSON commands (`wardrobe_execute_bson`) with native BSON Binary (`0x05`) payloads to store and retrieve binary resources, resource dependency metadata, dynamically loaded native modules (`@module:*`), game manifests (`@manifest:*`), scoped persistent configuration layers (`@configuration:*`), input definitions (`@input:*`), user input binding overrides (`@input_preference:*`), and UI definitions (`@ui:*`) across independent Wardrobe databases while keeping live runtime state in memory.

## Input and UI architecture

The library-neutral Input capability (`bluelava.modules.input.api`) separates device discovery, control state, game-defined actions (digital, scalar, 2D vector, relative 2D), configurable bindings, prioritized action contexts, and per-domain transition latches from native backends. `InputActionEngine` (`bluelava.modules.input.engine`) evaluates multi-binding state deterministically, enforces configuration and trust policies, detects conflicts, and reconciles state on focus loss, device disconnection, lost events, context deactivation, and Sulfur synchronization. `SulfurInputModule` (`bluelava.modules.input.sulfur_provider`) attaches to Sulfur's `sulfur_input_context` (both windowed via Wayland and headlessly via `SULFUR_INPUT_BACKEND_APPLICATION`), subscribing at priority 150 (lifecycle, sync, global actions) and priority 0 (gameplay actions after Sulfur UI at 100 and Window/Scene pane routing at 50), respecting active Sulfur text input sessions and blocking modals.

The library-neutral UI capability (`bluelava.modules.ui.api`) covers all Sulfur UI control families (containers, panes, labels/artwork, standard/toggle/repeat/grouped/connected buttons, two- and three-state checkboxes, radio buttons, switches, selection groups, horizontal/vertical/stepped sliders, text fields, menu/select/typeahead dropdowns, tooltip/dialog/card/popover/notification modals, flat lists and hierarchical trees, progress/activity indicators, and pane tabs/splitters/scrollbars) together with styles, themes, resource-backed SVG/visual skins, hit shapes, accessibility, and typed events. `UiInterfaceManager` (`bluelava.modules.ui.manager`) loads Wardrobe `@ui:*` definitions with content-trust enforcement, scopes independent instances of the same definition, wires `UiBindings` (component properties with deferred entity resolution, domain state, configuration, authorized user preferences, and script values/collections with loop prevention) and UI-to-Input gameplay actions, and cleans up automatically when domains are destroyed. `Player` loads `manifest.inputDefinitions`, applies separate `--user-config` `input_preference` overrides without mutating the read-only game database, and instantiates `manifest.startupInterfaces` before gameplay scripts start, skipping cleanly in headless environments.

Native integration consumes Sulfur and Wardrobe public C headers through D ImportC translation units. Sulfur and Wardrobe are precompiled dependencies; Blue Lava does not copy declarations or compile implementation sources. rules_d propagates CcInfo headers and include directories into D ImportC actions through a tracked minimal patch.


## Video and cutscenes

Both Players register Video playback, presentation, recording and cutscene coordination. Games select the capabilities in their manifest. The headless Player provides offscreen presentation and can run playback and timeline logic without activating Graphics. See [Video and cutscenes](video-and-cutscenes.md).
