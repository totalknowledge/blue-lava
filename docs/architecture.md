# Blue Lava Architecture

## Repository boundaries

Blue Lava is organized around reusable runtime components and development tooling. Runtime components must not depend on GPL development applications.

## Sulfur

Sulfur owns the native application runtime, event infrastructure, scheduling, graphics, mathematics, physics, scenes, windowing, input, UI, audio, networking and language embedding. Blue Lava must consume Sulfur public APIs and must not copy or modify Sulfur implementation.

Native integration should prefer D ImportC for Sulfur public headers and direct linking against Sulfur's compiled libraries. Direct `extern(C)` declarations are a fallback only when direct header consumption is unsuitable. Generated bindings may be evaluated when they avoid maintaining duplicated declarations. Wrapper libraries and manually duplicated APIs require a demonstrated technical requirement.

## Wardrobe

Wardrobe owns structured database and resource storage behavior. Blue Lava uses it for project, distribution, configuration and persistent-state storage through an optional native integration. Blue Lava must not introduce a competing database or archive format.

Core exposes a database-independent `ResourceProvider` contract and an explicit per-`EngineContext` provider registry. Providers remain independently owned and may target separate databases. Resource retrieval returns owned byte values and metadata; active simulation state remains in memory. The Wardrobe provider is outside Core and uses persistent C ABI handles. It closes owned handles during deterministic provider destruction.

`BuiltinResourceProvider` (`bluelava.core.builtin_resource`) is a read-only provider for the resources that ship with Blue Lava in `resources/`, registered by the Player under `builtin`. It finds the resources directory from the executable's location, never from the working directory: Bazel runfiles in development mode, or the directories named by a `bundle.json` marker in bundled mode (PD-4), and leaves caching to `ResourceCache`. The window icon (`WindowRequest.iconResource`) defaults to `builtin://branding/icon.png`. See AD-19 in `ARCHITECTURE.md`.

## Core

The core is a headless reusable library. It is independent of player executables, servers, designers, builders and development CLIs.

`bluelava.core` provides `EngineContext`, a reusable per-instance owner of one Sulfur Runtime. EngineContext exposes initialization, manual ticking, execution, stop, shutdown and destruction. It delegates Runtime phase hooks and Event Context registration and dispatch to Sulfur directly.

EngineContext owns native Runtime resources and performs deterministic destruction. It has no global state or singleton lifecycle. Multiple EngineContext instances may exist independently. Sulfur Runtime retains ownership of its Event Context and Event Loop.

EngineContext configuration covers only Sulfur execution modes and timing fields. It does not impose coordinate systems, dimensions, units or reference frames. Domain management is engine-context-owned and may eventually contain Sulfur scenes and scene instances, but domain creation remains headless and spatially independent.

Each EngineContext owns one independent DomainManager and may create multiple Domains. Domain identifiers are stable within the context, names and descriptions are descriptive metadata, and configuration is domain-specific. Domains have independent created, initializing, running, paused, stopping and stopped states. Domain simulation time is separate from real elapsed time and may use fixed, variable or manual execution. Time scaling and update frequencies are independent for each Domain.

Domains provide ownership boundaries for future entities, components, systems, spatial representations and module-specific state. Modules may maintain independent state for each Domain and participate in initialization, start, pause, resume, stop and destruction. Dependency ordering is respected during initialization and domain-owned resources prevent module unloading until cleanup completes. No scene graph, entity system or environmental model is implemented in Core.

Each EngineContext owns an independent ModuleRegistry. ModuleDescriptor values describe stable identifiers, display metadata, semantic versions, engine compatibility, dependencies, capabilities, execution environments and a factory. Registration stores descriptors only: it does not call factories, initialize native resources or execute module functionality.

ModuleDiscovery providers return explicit metadata. Built-in and statically linked modules are registered explicitly.

Each EngineContext owns an independent in-memory TypeRegistry. D types use compile-time reflection and Blue Lava UDA attributes to generate stable descriptors and type-safe property callbacks. C and other native modules provide equivalent C-compatible descriptors and callbacks explicitly; dynamic loading and runtime source inspection are not performed. Registered object instances retain the owning type and prevent module-owned unregistration until released. Future discovery implementations may support manifests or externally supplied metadata, but dynamic loading and native module ABIs are outside this registry infrastructure. Discovery and lookup remain metadata-only and do not require graphics or Wardrobe dependencies.

Domains own independent EntityManagers, ComponentManagers, and SystemManagers. Entities have stable in-domain identifiers, generation- and context-validated runtime references, optional names, descriptions, definition identifiers and tags. Active, inactive and destroyed states are independent of domain lifecycle; pause and stop preserve entities and components, while domain destruction deterministically destroys systems, components and entities. Named logical relationships remain within one domain and are cleaned without automatically destroying related entities.

`ComponentManager` (`bluelava.core.component`) reuses the owning `EngineContext`'s `TypeRegistry` (`TypeCategory.component`) to manage per-type contiguous aligned sparse-set pools (`ComponentPool`), authoritative metadata property access/validation, module/type unregistration guards, Sulfur `componentLifecycleEventType` notifications, coordinated deferred structural mutations, and dense serial/parallel multi-component queries (`forEach`, `forEachParallel` via `sulfur_scheduler_run_native`).

`SystemManager` (`bluelava.core.system`) registers D object, delegate, and C-callable gameplay/simulation systems across `preUpdate`, `fixedUpdate`, `update`, `postUpdate`, and `prepareRender` phases. It validates `requiredSystems` and `runBefore`/`runAfter` DAG constraints with cycle rejection, partitions conflict-free `parallel` systems into concurrent execution waves dispatched on Sulfur's native scheduler (`sulfur_scheduler_run_native`), and flushes structural entity/component mutation boundaries deterministically between waves.

Scripting (`bluelava.core.scripting`) exposes domains, entities, components, systems, gameplay events and resources to scripts as one language-neutral table of native functions registered through Sulfur Embed bindings. Sulfur owns the language runtimes, adapter registration, execution contexts and binding infrastructure; Core maps the `scripting.*` configuration settings onto Sulfur's execution policy, so designers grant API surfaces with Sulfur `SULFUR_EXECUTION_BINDING` grants. WebAssembly is enabled by default. Player and Server select the language and load scripts. See `docs/scripting.md`.

## Modularity

Capabilities must remain explicitly selectable. Multiple contexts, statically linked modules, dynamically loaded native modules and third-party modules must be possible without introducing mandatory global initialization.

A future native module ABI, when implemented, must use a versioned C-compatible interface and must not expose D implementation details unnecessarily.

## Spatial dimensions and coordinate contexts

Blue Lava supports 2D, 2.5D, 3D and mixed-dimensional applications through a common architecture. It must not create separate dimensional engine cores or assume that every domain is three-dimensional, Cartesian or rendered.

Sulfur owns coordinate charts, dimensionality, reference-frame transformations, unit scaling, spatial measures and camera-relative rendering. Blue Lava uses those capabilities at domain or spatial-context boundaries. Spatial dimensionality, coordinate systems, units and scale may vary between contexts; they must not become global engine assumptions.

Spatial functionality is not implemented by the initial native interoperability task. This section defines constraints for later implementation.

Native module discovery and loading use a versioned C ABI independent of the Blue Lava release version. The public header at `include/bluelava/module.h` uses opaque handles, fixed-width integers, explicit structure sizes and function-pointer lifecycle and host-callback tables. Linux discovery validates the exported `bluelava_module_entry` entry point from either filesystem paths or in-memory Wardrobe BSON module payloads (`memfd_create`), registers `EngineModule` / `DomainModule` adapters automatically, provides versioned C host callbacks for engine metadata, domain state, and native `TypeRegistry` registration, and keeps libraries referenced while native resources remain active. Native modules must not expose D classes or runtime objects across the ABI.

The module registry validates required, optional and capability dependencies, transitive graphs, semantic version constraints, engine compatibility and execution environments before activation. Activation uses deterministic dependency order and reverse cleanup order.

Each `EngineContext` owns an independent `ConfigurationManager` and `GameManifest` binding (`bluelava.core.manifest`). Manifests declare engine compatibility, execution environments, module/capability requirements, startup domains, and authoritative setting policies (`ConfigurationSettingPolicy`) enforcing scoped overrides (`engineDefaults`, `gameDeveloper`, `officialContent`, `modification`, `userPreferences`, `deployment`, `runtimeState`), circumstance restrictions, and secret/confidential setting isolation.

`WardrobeResourceProvider` (`bluelava.wardrobe.resource`) executes canonical BSON commands (`wardrobe_cabi_execute_bson`) with native BSON Binary (`0x05`) payloads to store and retrieve binary resources, resource dependency metadata, dynamically loaded native modules (`@module:*`), game manifests (`@manifest:*`), and scoped persistent configuration layers (`@configuration:*`) across independent Wardrobe databases while keeping live runtime state in memory.

Native integration consumes Sulfur and Wardrobe public C headers through D ImportC translation units. Sulfur and Wardrobe are precompiled dependencies; Blue Lava does not copy declarations or compile implementation sources. rules_d propagates CcInfo headers and include directories into D ImportC actions through a tracked minimal patch.
