# 003. Persistence durability flush, checked close, and multi-command transactions

## Status update (2026-12-08)

Partially resolved in Wardrobe `0.26.725` (`775ddd6`, `5932347`) and integrated into Blue Lava:

- **Resolved — Checked close (`wardrobe_close_checked`)**: Now exported by `wardrobe-client.h`, syncing drawer files and metadata and checkpointing committed WAL entries before releasing the lock. Integrated into `WardrobeNativeClient.closeChecked`, `WardrobeResourceProvider.closeChecked`, and `WardrobePersistenceStorageProvider.close`.
- **Resolved — Multi-command transactions & atomic grouping**: Now exported via `wardrobe_batch`, `wardrobe_batch_json`, `wardrobe_begin_transaction`, `wardrobe_transaction_execute_bson`, `wardrobe_transaction_execute_json`, `wardrobe_commit_transaction`, and `wardrobe_rollback_transaction`. Integrated into `WardrobeNativeClient` and `WardrobePersistenceStorageProvider`:
  - `writeSnapshot`, `applyIncremental`, and `writeBatch` (used by `PersistenceManager.saveScopesAtomic`) execute all entry upserts, manifest updates, and superseded entry deletions inside one interactive Wardrobe transaction with full rollback on error (leaving zero orphaned entries).
  - `deleteSave` executes manifest + entry deletions atomically via `wardrobe_batch`.
  - `WardrobePersistenceStorageProvider.capabilities()` now accurately reports `multiRecordTransactions = true` and `atomicBatch = true`.

## Remaining missing capability

- **Mid-session explicit durable flush / checkpoint (`wardrobe_flush` / `wardrobe_checkpoint`)**:
  - Wardrobe commits each transaction durably to WAL under `DurabilityPolicy::Strict` and checkpoints durably on `wardrobe_close_checked`, but does not yet expose an explicit `wardrobe_flush` or `wardrobe_checkpoint` C API function to force a drawer checkpoint while keeping the handle open.
  - Consequently, `WardrobePersistenceStorageProvider.capabilities().durableFlush` continues to report `false` until an explicit mid-session flush/checkpoint API is exposed.

## Proposed public API (remaining)

```c
int wardrobe_flush(WardrobeCClient *client, char **out_error);
int wardrobe_checkpoint(WardrobeCClient *client, char **out_error);
```

## Blue Lava code waiting for it

- `integrations/wardrobe/source/bluelava/wardrobe/persistence_store.d` (`WardrobePersistenceStorageProvider.flush` and `capabilities().durableFlush`).
