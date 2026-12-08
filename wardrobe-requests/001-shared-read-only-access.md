# 001. Shared read-only access to installed game databases

## Missing capability

Opening an embedded Wardrobe database with `WARDROBE_READ_ONLY` still:

1. Creates `.wardrobe-storage.lock` inside the database directory with `create_new`
   (`embedded/src/wrdb_lib/storage_lock.rs`, `acquire_embedded_lock`). Only one process can open
   the database, and the directory must be writable.
2. Refuses to open a database whose last writer closed without a checkpoint: "Storage ... requires
   WAL recovery. Open it with a ReadWrite engine to complete recovery".

Blue Lava installs game content as an immutable Wardrobe database and opens it read-only during
play (AGENTS.md: "Installed game content should remain immutable during ordinary gameplay").
With the current behavior:

- Two Player or Server processes cannot run the same installed game at once.
- A game installed on a read-only location (system package directory, read-only mount, signed
  image) cannot be opened at all.
- Within one process, a second read-only handle to the same database fails, so the game
  database cannot be opened by two independent engine contexts.

## Proposed behavior

- A read-only open takes a shared lock (for example `flock(LOCK_SH)` on an existing lock file, or
  no lock when the directory is not writable) and conflicts only with read-write owners, which
  take the exclusive lock.
- A read-only open never writes to the database directory.
- A writer can produce a checkpointed, read-only-ready database in one call, for example
  `wardrobe_cabi_checkpoint(handle)` or a "checkpoint on close" option, so builders and patchers
  do not need to reopen read-write only to complete recovery.

## Proposed public API

No new types are needed for shared locking: the existing `WARDROBE_READ_ONLY` access mode takes
the shared lock. For checkpointing, one C ABI function:

```c
int wardrobe_cabi_checkpoint(wardrobe_handle* handle, char** error_json);
```

## Blue Lava code waiting for it

- `integrations/wardrobe/source/bluelava/wardrobe/game_database.d` (`openGameDatabase`,
  milestone P04) opens installed content read-only.
- `player/source/bluelava/player/player_test.d` and
  `integrations/wardrobe/source/bluelava/wardrobe/wardrobe_test.d` reopen test databases
  read-write only to complete WAL recovery before the read-only open.
- Milestone P11 (standalone headless Player) cannot run alongside a client Player on the same
  installed game until reads are shared.

Blue Lava works around this today by opening each game database from one context at a time.

## Status update (2026-12-08)

Resolved for shared read-only locking and checkpoint-on-close in Wardrobe `0.26.725` (`338e6b7`):

- `WARDROBE_READ_ONLY` acquires a shared OS lock on Unix without writing to the database directory, allowing multiple concurrent `WARDROBE_READ_ONLY` handles across contexts and processes.
- `wardrobe_close_checked` syncs drawer files/metadata and checkpoints committed WAL entries on close, so databases closed cleanly open immediately in `WARDROBE_READ_ONLY` mode without a second read-write recovery reopen.
- Blue Lava now uses `wardrobe_close_checked` in `WardrobeNativeClient.closeChecked` / `close`, `WardrobeResourceProvider.closeChecked`, and `WardrobePersistenceStorageProvider.close`, and verifies concurrent read-only opens in `integrations/wardrobe/source/bluelava/wardrobe/wardrobe_test.d`.
- No additional Wardrobe API is required for this request; mid-session durability is governed by Wardrobe's `DurabilityPolicy::Strict` (see `wardrobe-requests/003-persistence-durability-and-transactions.md`).
