# Architecture

A Blue Lava application chooses capabilities. Core resolves and coordinates them, then optional providers perform the selected work with Sulfur or another implementation.

[Engine internals](engine-internals.html) · [Scripting](scripting.html) · [D API reference](api/index.html)

## Runtime ownership

| Component | Responsibility | Status |
| --- | --- | --- |
| Core | Engine contexts, domains, entity identity, components, systems, prefabs, module activation, and resource coordination. | Implemented |
| Player | Generic application runtime for loading a game database, applying its manifest and settings, and starting the local simulation. Windowed and headless builds are available. | Implemented |
| Server | Dedicated headless game sessions, authoritative gameplay, replication, and persistent worlds. | Planned |
| Designer | Graphical authoring and inspection of the real runtime, driven by the same component metadata used by games. | Planned |
| Builder | Validation, asset processing, script compilation, and game distribution composition. | Planned |
| Patcher | Controlled installation, updates, verification, repair, and migrations. | Planned |
| Optional modules | Scene, presentation, input, UI, shaders, compute, and other capabilities. A provider implements a capability for the applications that request it. | Varies by capability |

## Domains and providers

An `EngineContext` owns one Sulfur Runtime and independent registries. A domain has its own simulation time, lifecycle, gameplay entities, components, and systems. A domain can run independently of presentation, and a single context may own several domains.

A module descriptor declares its supported environments, dependencies, provided capabilities, and factory. A game's manifest determines which capabilities activate. Applications and gameplay reach the active provider through its capability interface. The registry keeps providers alive while a domain retains their resources and tears them down in dependency order.

Blue Lava distinguishes gameplay entities from Sulfur scene occurrences. A scene occurrence can visualize an entity, while the gameplay identity remains stable across asset and renderer changes.

## Foundation boundaries

Sulfur owns general-purpose execution, geometry, rendering, scene evaluation, physics, and language infrastructure. Blue Lava consumes its public C API through D ImportC. Wardrobe owns durable object and binary storage. Blue Lava’s optional Wardrobe integration uses structured BSON, while active simulation state stays in memory.

The `builtin://` provider resolves bundled resources such as the default window icon. Installed games use the read-only `game://` provider. Other providers can use the same cache and resolution interfaces. [Resource and SDK integration guide](sulfur-integration.html)

## Design records

See the [repository architecture decisions](https://github.com/totalknowledge/blue-lava/blob/main/ARCHITECTURE.md) for ownership, execution order, and decisions awaiting review. See [Foundations](foundations.md) for the native and storage APIs.
