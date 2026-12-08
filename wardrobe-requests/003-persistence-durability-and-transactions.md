# 003. Persistence durability, checked close, and multi-command transactions

## Status: Resolved (2026-12-08)

All required Wardrobe capabilities for Blue Lava persistence are now satisfied in Wardrobe `0.26.725` (`775ddd6`, `5932347`), and the earlier request for an explicit mid-session flush/checkpoint API has been withdrawn.

### Resolved capabilities

- **Checked close (`wardrobe_close_checked`)**: Exported by `wardrobe-client.h`, syncing drawer files and metadata and checkpointing committed WAL entries before releasing the lock. Integrated into `WardrobeNativeClient.closeChecked`, `WardrobeResourceProvider.closeChecked`, `WardrobePersistenceStorageProvider.close`, and Core's `PersistenceManager.closeOwnedProviders` / `closeStorageProvider` so checked-close failures are explicitly surfaced.
- **Multi-command transactions & atomic grouping**: Exported via `wardrobe_batch`, `wardrobe_batch_json`, `wardrobe_begin_transaction`, `wardrobe_transaction_execute_bson`, `wardrobe_transaction_execute_json`, `wardrobe_commit_transaction`, and `wardrobe_rollback_transaction`. Integrated into `WardrobeNativeClient` and `WardrobePersistenceStorageProvider`:
  - `writeSnapshot`, `applyIncremental`, and `writeBatch` (`PersistenceManager.saveScopesAtomic`) execute all entry upserts, manifest updates, and superseded entry deletions inside one interactive Wardrobe transaction with full rollback on error (leaving zero orphaned entries).
  - `deleteSave` executes manifest + entry deletions atomically via `wardrobe_batch`.
- **Provider-managed commit durability (`DurabilityPolicy::Strict`)**: Embedded local Wardrobe opened via `wardrobe_open` uses Wardrobe's default `DurabilityPolicy::Strict` (per-commit WAL durability), guaranteeing that successfully committed writes and transactions are durably recoverable without application-managed flushing.

### Withdrawn request: `wardrobe_flush` / `wardrobe_checkpoint`

Durable persistence and explicit flushing are not the same capability. Blue Lava does not manage WAL synchronization, filesystem synchronization, checkpointing, internal database buffers, or database recovery; persistence providers are responsible for satisfying their own configured durability guarantees.

Accordingly:
- Core's `PersistenceStorageProvider` no longer defines `flush()`, and `PersistenceStoreCapabilities` reports `durabilityPolicy` (`PersistenceDurabilityPolicy`), `durableCommits`, and `checkedClose` instead of `durableFlush`.
- The no-op `WardrobePersistenceStorageProvider.flush()` has been removed.
- Blue Lava does **not** request or require a `wardrobe_flush` or `wardrobe_checkpoint` API.
