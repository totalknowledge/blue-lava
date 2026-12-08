# Blue Lava Persistence and Simulation Configuration

Blue Lava provides a modular, library-neutral, game-defined persistence framework coordinated by Core (`bluelava.core.persistence`) with embedded Wardrobe (`bluelava.wardrobe.persistence_store`) as the initial storage provider.

Blue Lava provides persistence **mechanisms**, not a predetermined definition of a saved game. Games, simulations, and applications declare their own persistence scopes, policies, storage destinations, and custom participants.

## Architecture

- **Core (`bluelava.core.persistence`)** owns `PersistenceManager` (attached to `EngineContext.persistence()`), scope and policy enforcement, authority checks, dependency-ordered restoration, migration chaining, Sulfur-scheduled asynchronous writes, and core state participants (`domains`, `entities`, `components`, `relationships`, `systems`, and `game-data`).
- **Neutral storage boundary (`PersistenceStorageProvider`)** hides storage backend details from Core and applications, including atomic multi-snapshot batching (`writeBatch` / `PersistenceManager.saveScopesAtomic`). Multiple destinations may be active simultaneously (e.g., authoritative world saves, client preferences, user profiles, scientific checkpoints), and cross-database atomic claims are rejected explicitly when providers do not report `crossDatabaseAtomicity`.
- **Wardrobe provider (`WardrobePersistenceStorageProvider`)** implements `PersistenceStorageProvider` using embedded Wardrobe (`WardrobeNativeClient` over the `wardrobe_*` C API with unified BSON/JSON intake), singular drawers (`save_manifest`, `save_entry`), native BSON binary encoding for `PropertyValueKind.bytes` (no Base64), interactive Wardrobe transactions (`wardrobe_begin_transaction` / `wardrobe_transaction_execute_bson` / `wardrobe_commit_transaction` / `wardrobe_rollback_transaction`) for atomic multi-record checkpoints, incremental updates, and multi-scope batches (leaving zero orphaned entries on rollback), atomic command batches (`wardrobe_batch`) for save deletion, Wardrobe's `DurabilityPolicy::Strict` for per-commit WAL durability on local embedded stores, and `wardrobe_close_checked` for checked finalization on close.
- **Provider-managed durability (no application flush/checkpoint API)**: Durable persistence is owned by each provider according to its configured durability policy (`PersistenceDurabilityPolicy`: `none`, `relaxed`, `strict`), reported alongside `durableCommits` and `checkedClose` in `PersistenceStoreCapabilities`. Blue Lava does not manage WAL synchronization, filesystem synchronization, checkpointing, internal database buffers, or database recovery, and `PersistenceStorageProvider` has no `flush()` operation. When saving, ending a session, returning to the main menu, or exiting, Blue Lava completes pending async writes (`waitPendingAsyncChecked`), verifies write/transaction commits, closes owned stores (`closeOwnedProviders` / `closeStorageProvider`), and surfaces any persistence or checked-close failure.
- **Headless and cross-environment**: Persistence has no dependency on Graphics, Window, Input, or UI, and runs identically in `client`, `server`, `headless`, and `designer` environments.

## Scopes and Policies

- **Persistence Scopes (`PersistenceScopeDefinition`)** are open-ended named identifiers (not a closed enum), supporting concepts such as `application`, `server`, `world`, `domain`, `session`, `user`, `character`, `client`, `project`, or game-specific scopes.
  - Each scope configures its destination provider, partition key, optional per-instance `instanceKey`, allowed execution environments, `PersistenceAuthority`, explicit script permissions (`allowScriptRead`, `allowScriptWrite`, `allowScriptSave`, `allowScriptRestore`), policies, related scopes, required participants, and `PersistenceMissingPolicy`.
- **Persistence Policies (`PersistencePolicy`)** declaratively control:
  - Operation mode (`checkpoint`, `incremental`, `selectiveUpdate`).
  - Automatic triggers (`explicitOnly`, `periodic`, `lifecycleStart`, `lifecyclePause`, `lifecycleStop`, `lifecycleShutdown`, `automatic`).
  - Inclusion/exclusion rules (`PersistenceRule` with exact or prefix `*` wildcards) for domains, entity tags, entity prefab definitions, component types, properties, participants, and explicitly registered game data keys.
  - Retention limits (`maxRetainedSaves`, `maxRetainedAutosaves`, `maxRetainedCheckpoints`), enforced only after a new save commits cleanly.

## Authority and Security

- A `client` context without local authority (`setLocalAuthority(false)`) cannot write, save, or delete scopes with `PersistenceAuthority.authoritativeServer` (`PersistenceStatus.authorityViolation`).
- Single-player execution enables local authority (`setLocalAuthority(true)`), allowing both client-local and authoritative scopes to run in the same process.
- Only host-registered storage providers (`registerStorageProvider`) are accepted. Policies cannot redirect authoritative scopes to unauthorized destinations (`PersistenceStatus.destinationViolation`).
- Installed game databases remain read-only and separate from writable persistence databases. Saves reference original resource identifiers rather than copying installed assets.
- Restoring a save never elevates `ContentTrust` or authorizes untrusted scripts, shaders, or native modules.

## Persistence Metadata

`bluelava.core.types` extends `PropertyDescriptor` and `TypeDescriptor` with:

- `PropertyPersistence`: `persistent` (default), `transient`, `runtimeOnly`, `reconstructedFromResource`.
- `PropertyReferenceKind`: `none`, `entity`, `resource`.
- D UDAs: `@Persistent`, `@Transient`, `@RuntimeOnly`, `@ReconstructedFromResource`, `@EntityRef`, `@ResourceRef`, `@SchemaVersion(uint)`, and `@CustomSerializer(&serializeFn, &deserializeFn)`.
- Properties marked `runtimeOnly` (or with `PropertyValueKind.unsupported`) are **never** serialized, even if a policy attempts to set `overrideMetadata = true`.

## Participants and Dependency-Ordered Restoration

Modules and systems participate via `PersistenceParticipant`. Active `EngineModule`s implementing `PersistenceParticipant` are discovered automatically by `PersistenceManager`; Core and game-specific participants register via `registerParticipant`.

Restoration runs in staged, dependency-validated order:

1. Read and validate snapshot metadata (`complete == true`, game identity/version, schema version, content dependencies, required resources).
2. Resolve active and registered participants sorted by `(restoreStage, restoreDependencies)`, rejecting cycles (`dependencyCycle`) and missing required participants (`missingDependency`).
3. Run chained `PersistenceMigrationHandler`s and participant `migrateState(from, to, entries)`.
4. Stage-validate all participant payloads via `validateState(...)` **before** mutating live engine state.
5. Restore in stage order: `configuration` (domains) → `entities` → `components` → `relationships` → `systemsAndCapabilities` (systems, Scene, ScenePresentation, Physics, Audio, Compute/Math, Graphics, Shader, Input, UI) → `scriptsAndGameData` → `activation` (`reconstructTransient`).
6. Mark restored domains so new-game startup prefab instantiation does not duplicate restored entities.

## Capability Participants

- **Scene (`bluelava.scene.sulfur`)**: Domain conventions, standalone instances/root transforms, entity animations (clip, time, loop, weight, paused), and light color overrides.
- **Scene Presentation (`bluelava.scene.presentation.sulfur`)**: Camera selection, clear color, background, shadow atlas size, and post-processing shader parameters.
- **Physics (`bluelava.physics.sulfur`)**: Live world gravity and body pose, linear/angular velocity, and sleeping state via Sulfur's public physics APIs; reconstructs native bodies/colliders/joints from components without serializing solver memory.
- **Audio (`bluelava.audio.sulfur`)**: Gain group levels, listener pose/entity, voice resource refs, gain, looping, group, playback position, and playing/paused/stopped state.
- **Compute & Math (`bluelava.compute.sulfur`)**: Synchronizes in-flight compute batches and math jobs before readback, persists selected buffer contents via `sulfur_buffer_read` (native BSON binary) and workload definitions/parameters/dispatch counts without serializing GPU handles.
- **Graphics (`bluelava.graphics.sulfur`)** and **Shaders (`bluelava.shader.sulfur`)**: Persists readable graphics buffer contents, surface configuration metadata, and runtime entity/compute shader parameters; reconstructs native resources through Sulfur.
- **Input (`bluelava.input.sulfur`)**: User rebindings remain in `InputUserPreferences` / `ConfigurationManager`; game-specific action context state is persisted only when explicitly listed in `policy.participantRules`, and live held keys/buttons are never restored (`reconcileAllState`).
- **UI (`bluelava.ui.sulfur` / `UiInterfaceManager`)**: Persists selected game-relevant interface state (values, text, selected tabs by stable local ID, dropdown choice, collection selections, pane scroll offsets) and reconstructs controls from `UiDefinition` resources.

## Scripting Surface (`scripting.api.persistence`)

Disabled by default per PD-1; when granted in configuration, `ScriptPersistenceApi` exposes typed bindings (`bluelava.persistence_scope_count`, `persistence_scope_at`, `persistence_has`, `persistence_get_*`, `persistence_set_*`, `persistence_delete`, `persistence_script_get_*`, `persistence_script_set_*`, `persistence_save`, `persistence_checkpoint`, `persistence_restore`, `persistence_save_count`, `persistence_save_at`, `persistence_delete_save`, `persistence_status`, `persistence_pending_count`) and the `"persistence_lifecycle"` event. Every call is enforced independently by Core `PersistenceManager`.

## Simulation Configuration (`DomainConfig`)

`DomainConfig` serializes, deserializes, validates, defaults, and round-trips all fields—including `maxElapsedNanoseconds` (default `250_000_000`) and `maxFixedSteps` (default `64`)—across both Wardrobe `manifest` records and Core persistence checkpoints.

## Player Integration

The Player supports:

- `--save-store ID=PATH` — Mounts a writable Wardrobe persistence store for destination `ID`.
- `--load-save SCOPE=SAVE` — Restores saved state at startup and skips duplicate startup prefab instantiation for restored domains.
- `--continue-game` — Continues the most recent applicable complete saved game at startup through `GameSessionManager`.
- `--new-game` — Starts fresh without loading saves.
- `--no-local-authority` — Disables local authoritative persistence (default `true` for single-player local play).
- Clean shutdown runs `lifecycleShutdown` triggers, completes pending async writes (`waitPendingAsyncChecked`), stops domains, closes owned persistence providers with checked-close verification (`closeOwnedProviders`), and returns a non-zero exit status if persistence or checked close fails.

## Representative Examples

Runnable and Bazel-tested examples live in `examples/persistence/`:

1. `examples/persistence/single_player_saves.d` (`//examples/persistence:single_player_saves`)
2. `examples/persistence/authoritative_world_client_prefs.d` (`//examples/persistence:authoritative_world_client_prefs`)
3. `examples/persistence/headless_scientific_checkpoint.d` (`//examples/persistence:headless_scientific_checkpoint`)
