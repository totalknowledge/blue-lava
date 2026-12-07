# Capabilities

Blue Lava is in active, pre-release development. The tables separate engine integration from the native functionality available through its foundations.

| Capability | Current implementation |
| --- | --- |
| Domains, entities, components, systems | Independent clocks and lifecycles, fixed/variable/manual stepping, typed component metadata, entity relationships, and ordered systems with conflict-aware parallel execution. |
| Graphics and scene presentation | Vulkan-backed panes and offscreen targets. Sulfur loads and evaluates scene documents; Blue Lava associates scene instances, nodes, mounts, and transforms with entities. |
| Shaders and compute | SPIR-V programs, entity-bound materials, post-processing chains, and an optional compute provider. |
| Mathematics and physics | Native mathematics and coordinate transforms come from Sulfur. The Physics provider in the current development sources adds domain-owned rigid-body worlds, colliders, constraints, queries, entity events, and optional scene synchronization. |
| Windowing, input, and UI | Native Linux windows and input, UI controls, and bindings to component properties. Games can also run without a window. |
| Audio and video | The Audio provider in current development sources supports resource-backed playback, scene audio, and offline mixing or opt-in system output. Video is available in Sulfur. Blue Lava video integration is planned. |
| Embedded scripting | Configurable engine bindings through Sulfur Embed. Document scripts use Sulfur’s sandbox and per-origin Blue Lava permissions. |
| Resources and persistence | Per-context resource providers and a shared cache, built-in resources, read-only installed game databases, manifests, configuration, and prefab records. A complete save-game workflow is planned. |
| Extensible providers | Stable capability names, explicit provider selection, dependency checks, and authorized loading of native modules through a versioned C interface. |
| Headless and standalone execution | Embed Core, run the headless Player, or select offscreen presentation with a Vulkan device. The ordinary Player can run a local game independently. |
| Networking and multiplayer | Sulfur supplies native networking facilities. The dedicated Server, multiplayer sessions, authority, and replication are planned Blue Lava features. |

## Select providers

A game's manifest declares required and optional capabilities. Core resolves the active implementation for each capability. If several providers are registered, select one explicitly with the Player’s `--provider CAPABILITY=ID` option. [Configuration and launch examples](getting-started.md#launch-the-player)

## Physics and Audio configuration

For these providers, use a Sulfur SDK that includes Physics, Scene Physics, Format Audio, and Scene Audio. Physics can run without a scene. Audio can mix offline without opening a device.

| Capability | Configuration and prefab integration |
| --- | --- |
| `bluelava.physics` | Settings include gravity, dimension, precision, signed axes, units, contact tolerance, and solver iterations. The provider recognizes `bluelava.physics.body`, `bluelava.physics.collider`, `bluelava.physics.material`, and `bluelava.physics.constraint`. A `bluelava.physics.constraint-target` relationship identifies the other body. A placed occurrence can use `physics` transform authority. Kinematic bodies can follow scene or gameplay authority. |
| `bluelava.audio` | Prefabs use `bluelava.audio.source` and `bluelava.audio.listener`. Sources resolve through existing resource providers. Each playback instance owns its playback state and gain. Group gain applies independently. `AudioCapability.render` produces interleaved 48 kHz stereo. |

A setting under `bluelava.physics.<domainIdentifier>.<name>` overrides the corresponding global Physics setting. For Audio, `bluelava.audio.output` or `bluelava.audio.<domainIdentifier>.output` enables system playback.

| Physics setting suffix | Manifest value |
| --- | --- |
| `dimension`, `precision` | Unsigned integers. Use `2` or `3` dimensions, and `32` or `64` bits. |
| `rightAxis`, `upAxis`, `frontAxis` | Signed axis identifiers from `±1` through `±3`, each designating a distinct axis. |
| `gravityX`, `gravityY`, `gravityZ` | Floating-point gravity in world units. |
| `metersPerUnit`, `kilogramsPerUnit`, `secondsPerUnit` | Floating-point unit scales. The provider currently requires `secondsPerUnit` to be `1`. |
| `contactTolerance`, `sleepTime`, `sleepLinearSpeed`, `sleepAngularSpeed` | Floating-point contact and sleep settings. |
| `substeps`, `solverIterations`, `ccdIterations` | Unsigned iteration counts. |

Audio group gains use `bluelava.audio.group.<name>.gain` or `bluelava.audio.<domainIdentifier>.group.<name>.gain` with a per-domain override.

See the [roadmap](roadmap.md) for the remaining work and the [API reference](api/index.html) for declarations and defaults.
