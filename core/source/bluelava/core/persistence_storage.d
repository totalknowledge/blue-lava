// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence_storage;

import bluelava.core.persistence_model;
import bluelava.sulfur.native : sulfur_event_type;
import core.sync.mutex : Mutex;
import std.algorithm.searching : startsWith;
import std.algorithm.sorting : sort;

/// Lifecycle event kinds emitted through Sulfur's event system for persistence operations.
enum PersistenceEventKind : uint
{
    saveStarted = 0,
    saveCompleted = 1,
    saveFailed = 2,
    restoreStarted = 3,
    restoreCompleted = 4,
    restoreFailed = 5,
    scopeDeleted = 6,
}

/// Sulfur event payload emitted for persistence lifecycle notifications.
struct PersistenceLifecycleEvent
{
    ulong contextIdentifier;
    PersistenceEventKind kind;
    PersistenceStatus status;
    ulong sequenceNumber;
    char[128] scopeBuffer = 0;
    ushort scopeLength;
    char[128] saveBuffer = 0;
    ushort saveLength;

    string scopeIdentifier() const
    {
        return scopeLength == 0 ? "" : scopeBuffer[0 .. scopeLength].idup;
    }

    string saveIdentifier() const
    {
        return saveLength == 0 ? "" : saveBuffer[0 .. saveLength].idup;
    }

    static PersistenceLifecycleEvent make(ulong contextId, PersistenceEventKind eventKind,
        PersistenceStatus opStatus, ulong seq, string scopeId, string saveId)
    {
        PersistenceLifecycleEvent ev;
        ev.contextIdentifier = contextId;
        ev.kind = eventKind;
        ev.status = opStatus;
        ev.sequenceNumber = seq;
        size_t sLen = scopeId.length < ev.scopeBuffer.length ? scopeId.length : ev.scopeBuffer.length;
        if (sLen > 0)
        {
            ev.scopeBuffer[0 .. sLen] = scopeId[0 .. sLen];
            ev.scopeLength = cast(ushort) sLen;
        }
        size_t idLen = saveId.length < ev.saveBuffer.length ? saveId.length : ev.saveBuffer.length;
        if (idLen > 0)
        {
            ev.saveBuffer[0 .. idLen] = saveId[0 .. idLen];
            ev.saveLength = cast(ushort) idLen;
        }
        return ev;
    }
}

/// Sulfur event type for persistence lifecycle events.
static immutable sulfur_event_type persistenceLifecycleEventType = sulfur_event_type(
    PersistenceLifecycleEvent.sizeof, null, null, null, null);

/// Library-neutral persistence storage provider interface.
/// Core depends solely on this interface and never exposes provider-specific storage types.
interface PersistenceStorageProvider
{
    string providerKind() const;
    string destinationIdentifier() const;
    PersistenceStoreCapabilities capabilities() const;
    bool isOpen() const;

    PersistenceStatus open(out string error);
    PersistenceStatus close(out string error);

    /// Atomically writes a complete checkpoint or named save snapshot.
    /// Must never expose an incomplete save or corrupt a previously valid save on failure.
    PersistenceStatus writeSnapshot(const PersistenceSnapshot snapshot, out string error);

    /// Applies selective or incremental entry updates and tombstones to a save/live scope.
    PersistenceStatus applyIncremental(const PersistenceSnapshot delta, out string error);

    /// Atomically applies multiple snapshot and/or incremental operations targeting this
    /// storage provider inside a single transaction or atomic batch.
    PersistenceStatus writeBatch(const PersistenceBatchOperation[] operations, out string error);

    /// Reads a complete snapshot for the requested scope, instance, and save identifier.
    PersistenceStatus readSnapshot(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out PersistenceSnapshot snapshot, out string error);

    /// Reads only the metadata for a saved record without loading payload entries.
    PersistenceStatus readMetadata(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out PersistenceRecordMetadata metadata, out string error);

    /// Lists available complete saves/checkpoints matching optional scope, instance, and category filters.
    PersistenceStatus listSaves(string scopeIdentifier, string instanceKey,
        string categoryFilter, out PersistenceRecordMetadata[] saves, out string error);

    /// Queries persisted entries filtered by participant and/or key prefix.
    PersistenceStatus queryEntries(string scopeIdentifier, string instanceKey,
        string saveIdentifier, string participantFilter, string keyPrefix,
        out PersistenceEntry[] entries, out string error);

    /// Deletes a saved record/checkpoint.
    PersistenceStatus deleteSave(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out string error);

    /// Ensures buffered durability requirements are satisfied.
    PersistenceStatus flush(out string error);

    /// Deterministic teardown releasing storage handles.
    void destroy();
}

/// Deterministic composite key isolating saves across scopes, instances, and save identifiers.
public string persistenceSlotKey(string scopeIdentifier, string instanceKey, string saveIdentifier)
{
    return scopeIdentifier ~ "\x1f" ~ instanceKey ~ "\x1f" ~ saveIdentifier;
}

/// Deterministic entry key combining participant identifier and record key.
public string persistenceEntryCompositeKey(string participantIdentifier, string recordKey)
{
    return participantIdentifier ~ "\x1f" ~ recordKey;
}

/// Thread-safe in-memory PersistenceStorageProvider for headless/ephemeral storage and unit testing.
/// Supports deterministic failure injection for interrupted-save and durability tests.
final class MemoryPersistenceStorageProvider : PersistenceStorageProvider
{
    private string destId;
    private PersistenceAccessMode accessMode;
    private bool opened = true;
    private Mutex mutex;
    private PersistenceSnapshot[string] committed;

    /// Fault-injection controls for deterministic failure testing.
    bool failNextWrite = false;
    bool failNextFlush = false;
    bool simulateInterruptedWrite = false;
    string injectedError = "Injected storage failure";
    ulong writeCount = 0;

    this(string destinationId = "memory", PersistenceAccessMode mode = PersistenceAccessMode.readWrite)
    {
        destId = destinationId.length == 0 ? "memory" : destinationId;
        accessMode = mode;
        mutex = new Mutex();
    }

    override string providerKind() const
    {
        return "memory";
    }

    override string destinationIdentifier() const
    {
        return destId;
    }

    override PersistenceStoreCapabilities capabilities() const
    {
        PersistenceStoreCapabilities caps;
        caps.atomicSingleRecord = true;
        caps.atomicBatch = true;
        caps.multiRecordTransactions = true;
        caps.crossDatabaseAtomicity = false;
        caps.binaryPayloads = true;
        caps.readOnly = (accessMode == PersistenceAccessMode.readOnly);
        caps.durableFlush = true;
        return caps;
    }

    override bool isOpen() const
    {
        return opened;
    }

    override PersistenceStatus open(out string error)
    {
        synchronized (mutex)
        {
            opened = true;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus close(out string error)
    {
        synchronized (mutex)
        {
            if (failNextFlush)
            {
                failNextFlush = false;
                error = injectedError;
                return PersistenceStatus.storageError;
            }
            opened = false;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus writeSnapshot(const PersistenceSnapshot snapshot, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            if (accessMode == PersistenceAccessMode.readOnly)
            {
                error = "Storage provider is read-only";
                return PersistenceStatus.readOnlyStore;
            }
            if (failNextWrite || simulateInterruptedWrite)
            {
                failNextWrite = false;
                simulateInterruptedWrite = false;
                error = injectedError;
                return PersistenceStatus.storageError;
            }
            PersistenceSnapshot staged = cloneSnapshot(snapshot);
            staged.metadata.complete = true;
            string slot = persistenceSlotKey(
                staged.metadata.scopeIdentifier,
                staged.metadata.instanceKey,
                staged.metadata.saveIdentifier);
            committed[slot] = staged;
            ++writeCount;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus applyIncremental(const PersistenceSnapshot delta, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            if (accessMode == PersistenceAccessMode.readOnly)
            {
                error = "Storage provider is read-only";
                return PersistenceStatus.readOnlyStore;
            }
            if (failNextWrite || simulateInterruptedWrite)
            {
                failNextWrite = false;
                simulateInterruptedWrite = false;
                error = injectedError;
                return PersistenceStatus.storageError;
            }

            string slot = persistenceSlotKey(
                delta.metadata.scopeIdentifier,
                delta.metadata.instanceKey,
                delta.metadata.saveIdentifier);

            PersistenceEntry[string] merged;
            string[] order;
            if (auto existing = slot in committed)
            {
                foreach (ref entry; existing.entries)
                {
                    string key = persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey);
                    merged[key] = entry;
                    order ~= key;
                }
            }

            foreach (delKey; delta.deletedKeys)
            {
                merged.remove(delKey);
            }

            foreach (ref entry; delta.entries)
            {
                string key = persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey);
                if (entry.deleted)
                {
                    merged.remove(key);
                }
                else
                {
                    if ((key in merged) is null)
                    {
                        order ~= key;
                    }
                    merged[key] = PersistenceEntry(
                        entry.participantIdentifier.idup,
                        entry.recordKey.idup,
                        entry.schemaVersion,
                        false,
                        clonePropertyValue(entry.payload));
                }
            }

            PersistenceSnapshot next;
            next.metadata = cloneMetadata(delta.metadata);
            next.metadata.complete = true;
            if (auto existing = slot in committed)
            {
                if (existing.metadata.createdUnixSeconds != 0)
                {
                    next.metadata.createdUnixSeconds = existing.metadata.createdUnixSeconds;
                }
            }
            foreach (key; order)
            {
                if (auto found = key in merged)
                {
                    next.entries ~= *found;
                }
            }

            committed[slot] = next;
            ++writeCount;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus writeBatch(const PersistenceBatchOperation[] operations, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            if (accessMode == PersistenceAccessMode.readOnly)
            {
                error = "Storage provider is read-only";
                return PersistenceStatus.readOnlyStore;
            }
            if (failNextWrite || simulateInterruptedWrite)
            {
                failNextWrite = false;
                simulateInterruptedWrite = false;
                error = injectedError;
                return PersistenceStatus.storageError;
            }
            if (operations.length == 0)
            {
                error = null;
                return PersistenceStatus.success;
            }

            PersistenceSnapshot[string] stagedMap;
            foreach (k, ref v; committed)
            {
                stagedMap[k] = cloneSnapshot(v);
            }

            foreach (ref op; operations)
            {
                string slot = persistenceSlotKey(
                    op.snapshot.metadata.scopeIdentifier,
                    op.snapshot.metadata.instanceKey,
                    op.snapshot.metadata.saveIdentifier);

                if (!op.incremental)
                {
                    PersistenceSnapshot staged = cloneSnapshot(op.snapshot);
                    staged.metadata.complete = true;
                    stagedMap[slot] = staged;
                    continue;
                }

                PersistenceEntry[string] merged;
                string[] order;
                if (auto existing = slot in stagedMap)
                {
                    foreach (ref entry; existing.entries)
                    {
                        string key = persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey);
                        merged[key] = entry;
                        order ~= key;
                    }
                }
                foreach (delKey; op.snapshot.deletedKeys)
                {
                    merged.remove(delKey);
                }
                foreach (ref entry; op.snapshot.entries)
                {
                    string key = persistenceEntryCompositeKey(entry.participantIdentifier, entry.recordKey);
                    if (entry.deleted)
                    {
                        merged.remove(key);
                    }
                    else
                    {
                        if ((key in merged) is null) order ~= key;
                        merged[key] = PersistenceEntry(
                            entry.participantIdentifier.idup,
                            entry.recordKey.idup,
                            entry.schemaVersion,
                            false,
                            clonePropertyValue(entry.payload));
                    }
                }
                PersistenceSnapshot next;
                next.metadata = cloneMetadata(op.snapshot.metadata);
                next.metadata.complete = true;
                if (auto existing = slot in stagedMap)
                {
                    if (existing.metadata.createdUnixSeconds != 0)
                    {
                        next.metadata.createdUnixSeconds = existing.metadata.createdUnixSeconds;
                    }
                }
                foreach (key; order)
                {
                    if (auto found = key in merged) next.entries ~= *found;
                }
                stagedMap[slot] = next;
            }

            committed = stagedMap;
            ++writeCount;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus readSnapshot(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out PersistenceSnapshot snapshot, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            string slot = persistenceSlotKey(scopeIdentifier, instanceKey, saveIdentifier);
            auto found = slot in committed;
            if (found is null || !found.metadata.complete)
            {
                error = "Save not found";
                return PersistenceStatus.notFound;
            }
            snapshot = cloneSnapshot(*found);
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus readMetadata(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out PersistenceRecordMetadata metadata, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            string slot = persistenceSlotKey(scopeIdentifier, instanceKey, saveIdentifier);
            auto found = slot in committed;
            if (found is null || !found.metadata.complete)
            {
                error = "Save not found";
                return PersistenceStatus.notFound;
            }
            metadata = cloneMetadata(found.metadata);
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus listSaves(string scopeIdentifier, string instanceKey,
        string categoryFilter, out PersistenceRecordMetadata[] saves, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            PersistenceRecordMetadata[] list;
            foreach (ref snap; committed)
            {
                if (!snap.metadata.complete)
                {
                    continue;
                }
                if (scopeIdentifier.length != 0 && snap.metadata.scopeIdentifier != scopeIdentifier)
                {
                    continue;
                }
                if (instanceKey.length != 0 && snap.metadata.instanceKey != instanceKey)
                {
                    continue;
                }
                if (categoryFilter.length != 0 && snap.metadata.category != categoryFilter)
                {
                    continue;
                }
                list ~= cloneMetadata(snap.metadata);
            }
            list.sort!((a, b) => a.sequenceNumber < b.sequenceNumber ||
                (a.sequenceNumber == b.sequenceNumber && a.saveIdentifier < b.saveIdentifier));
            saves = list;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus queryEntries(string scopeIdentifier, string instanceKey,
        string saveIdentifier, string participantFilter, string keyPrefix,
        out PersistenceEntry[] entries, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            string slot = persistenceSlotKey(scopeIdentifier, instanceKey, saveIdentifier);
            auto found = slot in committed;
            if (found is null || !found.metadata.complete)
            {
                error = "Save not found";
                return PersistenceStatus.notFound;
            }
            PersistenceEntry[] matched;
            foreach (ref entry; found.entries)
            {
                if (participantFilter.length != 0 && entry.participantIdentifier != participantFilter)
                {
                    continue;
                }
                if (keyPrefix.length != 0 && !entry.recordKey.startsWith(keyPrefix))
                {
                    continue;
                }
                matched ~= PersistenceEntry(
                    entry.participantIdentifier.idup,
                    entry.recordKey.idup,
                    entry.schemaVersion,
                    entry.deleted,
                    clonePropertyValue(entry.payload));
            }
            entries = matched;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus deleteSave(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            if (accessMode == PersistenceAccessMode.readOnly)
            {
                error = "Storage provider is read-only";
                return PersistenceStatus.readOnlyStore;
            }
            string slot = persistenceSlotKey(scopeIdentifier, instanceKey, saveIdentifier);
            if ((slot in committed) is null)
            {
                error = "Save not found";
                return PersistenceStatus.notFound;
            }
            committed.remove(slot);
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus flush(out string error)
    {
        synchronized (mutex)
        {
            if (!opened)
            {
                error = "Storage provider is closed";
                return PersistenceStatus.storageError;
            }
            if (failNextFlush)
            {
                failNextFlush = false;
                error = injectedError;
                return PersistenceStatus.storageError;
            }
            error = null;
            return PersistenceStatus.success;
        }
    }

    override void destroy()
    {
        synchronized (mutex)
        {
            opened = false;
            committed.clear();
        }
    }
}
