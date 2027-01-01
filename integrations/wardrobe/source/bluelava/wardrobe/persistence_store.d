// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.persistence_store;

import bluelava.core.module_descriptors : ModuleVersion;
import bluelava.core.persistence_model;
import bluelava.core.persistence_storage : PersistenceStorageProvider,
    persistenceEntryCompositeKey;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.wardrobe.manifest_store : checkPropertyValue, decodePropertyValue, decodeStringList,
    encodePropertyValue, encodeStringList;
import bluelava.wardrobe.native;
import core.sync.mutex : Mutex;
import std.algorithm.searching : startsWith;
import std.algorithm.sorting : sort;
import std.array : replace;
import std.bitmanip : littleEndianToNative, nativeToLittleEndian;
import std.conv : to;
import std.digest.crc : CRC64ECMA;

enum string persistenceManifestDrawer = "save_manifest";
enum string persistenceEntryDrawer = "save_entry";

private string hexEncode(string input)
{
    static immutable char[16] digits = "0123456789abcdef";
    char[] output;
    output.reserve(input.length * 2);
    foreach (ubyte b; cast(const(ubyte)[]) input)
    {
        output ~= digits[b >> 4];
        output ~= digits[b & 0x0F];
    }
    return cast(string) output;
}

private string slotIdentifierToken(string scopeIdentifier, string instanceKey, string saveIdentifier)
{
    return hexEncode(scopeIdentifier) ~ "-" ~
        hexEncode(instanceKey) ~ "-" ~
        hexEncode(saveIdentifier);
}

private string manifestPointer(string scopeIdentifier, string instanceKey, string saveIdentifier)
{
    return "@" ~ persistenceManifestDrawer ~ ":" ~
        slotIdentifierToken(scopeIdentifier, instanceKey, saveIdentifier);
}

private string entryPointer(string slotToken, ulong revision, string compositeKey)
{
    return "@" ~ persistenceEntryDrawer ~ ":" ~ slotToken ~ "-r" ~
        revision.to!string ~ "-" ~ hexEncode(compositeKey);
}

private string bsonStr(const BsonValue doc, string key, string fallback = "")
{
    BsonValue f;
    return (doc.tryGet(key, f) && f.kind == BsonKind.stringValue) ? f.textValue : fallback;
}

private long bsonInt(const BsonValue doc, string key, long fallback = 0)
{
    BsonValue f;
    return doc.tryGet(key, f) ? f.intValue : fallback;
}

private bool bsonBool(const BsonValue doc, string key, bool fallback = false)
{
    BsonValue f;
    return doc.tryGet(key, f) ? f.boolValue : fallback;
}

private BsonValue encodeModVersion(const ModuleVersion ver)
{
    return BsonValue.makeDocument([
        BsonEntry("major", BsonValue.fromInt64(ver.major)),
        BsonEntry("minor", BsonValue.fromInt64(ver.minor)),
        BsonEntry("patch", BsonValue.fromInt64(ver.patch)),
    ]);
}

private ModuleVersion decodeModVersion(const BsonValue doc)
{
    return ModuleVersion(
        cast(uint) bsonInt(doc, "major"),
        cast(uint) bsonInt(doc, "minor"),
        cast(uint) bsonInt(doc, "patch"));
}

/// Checksum of a record, to notice damage that still decodes. Saves from before it have none.
private struct RecordChecksum
{
    private CRC64ECMA crc;

    void put(ulong number)
    {
        crc.put(nativeToLittleEndian(number)[]);
    }

    void put(const(char)[] text)
    {
        put(text.length);
        crc.put(cast(const(ubyte)[]) text);
    }

    /// The database may store the fields of a map in another order, so they count sorted.
    void put(const PropertyValue value)
    {
        put(cast(ulong) value.kind);
        final switch (value.kind)
        {
        case PropertyValueKind.boolean:
            put(value.booleanValue ? 1UL : 0UL);
            break;
        case PropertyValueKind.signedInteger:
            put(cast(ulong) value.signedValue);
            break;
        case PropertyValueKind.unsignedInteger:
            put(value.unsignedValue);
            break;
        case PropertyValueKind.enumeration:
            put(value.signedValue != 0 ? cast(ulong) value.signedValue : value.unsignedValue);
            break;
        case PropertyValueKind.floatingPoint:
            put(*cast(const(ulong)*) &value.floatingValue);
            break;
        case PropertyValueKind.string:
            put(value.stringValue);
            break;
        case PropertyValueKind.bytes:
            put(cast(const(char)[]) value.bytesValue);
            break;
        case PropertyValueKind.array:
            put(value.arrayValue.length);
            foreach (ref item; value.arrayValue)
            {
                put(item);
            }
            break;
        case PropertyValueKind.map:
            put(value.mapValue.length);
            auto order = new size_t[value.mapValue.length];
            foreach (i, ref index; order)
            {
                index = i;
            }
            order.sort!((a, b) => value.mapValue[a].key < value.mapValue[b].key);
            foreach (index; order)
            {
                put(value.mapValue[index].key);
                put(value.mapValue[index].value);
            }
            break;
        case PropertyValueKind.unsupported:
            break;
        }
    }

    long finish()
    {
        return littleEndianToNative!long(crc.finish());
    }
}

private long entryChecksum(const PersistenceEntry entry)
{
    RecordChecksum checksum;
    checksum.put(entry.participantIdentifier);
    checksum.put(entry.recordKey);
    checksum.put(entry.schemaVersion);
    checksum.put(entry.payload);
    return checksum.finish();
}

/// Covers what identifies the save and which records belong to it.
private long manifestChecksum(const PersistenceRecordMetadata meta, const string[] order,
    const string[string] pointers)
{
    RecordChecksum checksum;
    checksum.put(meta.scopeIdentifier);
    checksum.put(meta.instanceKey);
    checksum.put(meta.saveIdentifier);
    checksum.put(meta.saveVersion);
    checksum.put(meta.sequenceNumber);
    foreach (key; order)
    {
        if (auto pointer = key in pointers)
        {
            checksum.put(key);
            checksum.put(*pointer);
        }
    }
    return checksum.finish();
}

private bool isLocalWardrobeTarget(string target)
{
    if (target.length == 0)
        return false;
    if (target.startsWith("wardrobe://local/") ||
        target.startsWith("wardrobe+file://") ||
        target.startsWith("file://"))
    {
        return true;
    }
    if (target.startsWith("wardrobe://") || target.startsWith("wardrobe+unix://"))
    {
        return false;
    }
    return true;
}

/// Embedded Wardrobe-backed PersistenceStorageProvider.
///
/// Uses canonical singular drawers (`save_manifest`, `save_entry`), native BSON binary
/// representation for binary payloads, interactive Wardrobe transactions for atomic
/// multi-record checkpoints and incremental updates, atomic command batches for save
/// deletion, Wardrobe's `DurabilityPolicy::Strict` for per-commit WAL durability on
/// local embedded databases, and `wardrobe_close_checked` for checked finalization on close.
final class WardrobePersistenceStorageProvider : PersistenceStorageProvider
{
    private string targetPath;
    private string destId;
    private PersistenceAccessMode accessMode;
    private WardrobeNativeClient client;
    private Mutex mutex;

    /// Optional fault injection hooks for verifying interrupted-write and checked-close failure paths.
    bool failAfterEntriesBeforeManifestCommit = false;
    bool failNextWrite = false;
    bool failNextClose = false;
    string injectedError = "Simulated interrupted Wardrobe write";

    private this(string target, string destinationId, PersistenceAccessMode mode,
        WardrobeNativeClient openedClient)
    {
        targetPath = target;
        destId = destinationId.length == 0 ? "wardrobe" : destinationId;
        accessMode = mode;
        client = openedClient;
        mutex = new Mutex();
    }

    static WardrobePersistenceStorageProvider openDatabase(string target,
        PersistenceAccessMode mode, string destinationId, out string error)
    {
        if (target.length == 0)
        {
            error = "Wardrobe persistence database path is required";
            return null;
        }
        int nativeMode = mode == PersistenceAccessMode.readOnly
            ? WARDROBE_READ_ONLY : WARDROBE_READ_WRITE;
        WardrobeNativeClient opened = WardrobeNativeClient.open(target, nativeMode, error);
        if (opened is null)
        {
            return null;
        }
        return new WardrobePersistenceStorageProvider(target, destinationId, mode, opened);
    }

    string databasePath() const
    {
        return targetPath;
    }

    WardrobeNativeClient nativeClient()
    {
        return client;
    }

    override string providerKind() const
    {
        return "wardrobe";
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
        // Embedded local Wardrobe opens through `wardrobe_open` with Wardrobe's default
        // `DurabilityPolicy::Strict` (per-commit WAL durability). Remote targets delegate
        // durability policy to the remote Wardrobe server configuration.
        bool localTarget = isLocalWardrobeTarget(targetPath);
        caps.durabilityPolicy = localTarget
            ? PersistenceDurabilityPolicy.strict
            : PersistenceDurabilityPolicy.relaxed;
        caps.durableCommits = localTarget;
        caps.checkedClose = true;
        return caps;
    }

    override bool isOpen() const
    {
        return client !is null;
    }

    override PersistenceStatus open(out string error)
    {
        synchronized (mutex)
        {
            if (client !is null)
            {
                error = null;
                return PersistenceStatus.success;
            }
            int nativeMode = accessMode == PersistenceAccessMode.readOnly
                ? WARDROBE_READ_ONLY : WARDROBE_READ_WRITE;
            client = WardrobeNativeClient.open(targetPath, nativeMode, error);
            return client is null ? PersistenceStatus.storageError : PersistenceStatus.success;
        }
    }

    override PersistenceStatus close(out string error)
    {
        synchronized (mutex)
        {
            error = null;
            bool injectCloseFailure = failNextClose;
            failNextClose = false;
            if (client !is null)
            {
                WardrobeNativeClient closing = client;
                client = null;
                if (!closing.closeChecked(error))
                {
                    return PersistenceStatus.storageError;
                }
            }
            if (injectCloseFailure)
            {
                error = injectedError;
                return PersistenceStatus.storageError;
            }
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus writeSnapshot(const PersistenceSnapshot snapshot, out string error)
    {
        PersistenceBatchOperation[1] single = [PersistenceBatchOperation(cast(PersistenceSnapshot) snapshot, false)];
        return writeBatch(single[], error);
    }

    override PersistenceStatus applyIncremental(const PersistenceSnapshot delta, out string error)
    {
        PersistenceBatchOperation[1] single = [PersistenceBatchOperation(cast(PersistenceSnapshot) delta, true)];
        return writeBatch(single[], error);
    }

    override PersistenceStatus writeBatch(const PersistenceBatchOperation[] operations, out string error)
    {
        synchronized (mutex)
        {
            if (client is null)
            {
                error = "Wardrobe persistence store is closed";
                return PersistenceStatus.storageError;
            }
            if (accessMode == PersistenceAccessMode.readOnly)
            {
                error = "Wardrobe persistence store is read-only";
                return PersistenceStatus.readOnlyStore;
            }
            if (failNextWrite)
            {
                failNextWrite = false;
                error = injectedError;
                return PersistenceStatus.storageError;
            }
            if (operations.length == 0)
            {
                error = null;
                return PersistenceStatus.success;
            }

            string txId;
            if (!client.beginTransaction(txId, error))
            {
                return PersistenceStatus.storageError;
            }
            bool committed = false;
            scope (exit)
            {
                if (!committed)
                {
                    string rollbackErr;
                    cast(void) client.rollbackTransaction(txId, rollbackErr);
                }
            }

            foreach (ref op; operations)
            {
                PersistenceStatus st = op.incremental
                    ? stageIncrementalInTransaction(txId, op.snapshot, error)
                    : stageSnapshotInTransaction(txId, op.snapshot, error);
                if (st != PersistenceStatus.success)
                {
                    return st;
                }
            }

            if (!client.commitTransaction(txId, error))
            {
                return PersistenceStatus.storageError;
            }
            committed = true;
            error = null;
            return PersistenceStatus.success;
        }
    }

    private PersistenceStatus stageSnapshotInTransaction(string txId,
        const PersistenceSnapshot snapshot, out string error)
    {
        string scopeId = snapshot.metadata.scopeIdentifier;
        string instKey = snapshot.metadata.instanceKey;
        string saveId = snapshot.metadata.saveIdentifier;
        string slotToken = slotIdentifierToken(scopeId, instKey, saveId);
        string manPtr = manifestPointer(scopeId, instKey, saveId);

        ulong existingRev = 0;
        string[string] oldEntryMap;
        BsonValue existingManifest;
        string ignoredErr;
        if (readPointerInTransaction(txId, manPtr, existingManifest, ignoredErr) == PersistenceStatus.success)
        {
            existingRev = cast(ulong) bsonInt(existingManifest, "activeRevision", 0);
            decodeEntryIndex(existingManifest, oldEntryMap);
        }

        ulong nextRev = existingRev + 1;
        string[string] newEntryMap;
        string[] newEntryOrder;

        foreach (ref entry; snapshot.entries)
        {
            if (entry.deleted) continue;
            string compKey = persistenceEntryCompositeKey(
                entry.participantIdentifier, entry.recordKey);
            string ptr = entryPointer(slotToken, nextRev, compKey);
            BsonValue entryDoc = encodeEntryRecord(ptr, entry);
            if (!upsertPointerInTransaction(txId, ptr, entryDoc, error))
            {
                return PersistenceStatus.storageError;
            }
            if ((compKey in newEntryMap) is null)
            {
                newEntryOrder ~= compKey;
            }
            newEntryMap[compKey] = ptr;
        }

        if (failAfterEntriesBeforeManifestCommit)
        {
            failAfterEntriesBeforeManifestCommit = false;
            error = injectedError;
            return PersistenceStatus.storageError;
        }

        PersistenceRecordMetadata committedMeta = cloneMetadata(snapshot.metadata);
        committedMeta.complete = true;
        BsonValue manDoc = encodeManifestRecord(manPtr, committedMeta, nextRev,
            newEntryOrder, newEntryMap);
        if (!upsertPointerInTransaction(txId, manPtr, manDoc, error))
        {
            return PersistenceStatus.storageError;
        }

        foreach (oldKey, oldPtr; oldEntryMap)
        {
            if (!deletePointerInTransaction(txId, oldPtr, error))
            {
                return PersistenceStatus.storageError;
            }
        }

        error = null;
        return PersistenceStatus.success;
    }

    private PersistenceStatus stageIncrementalInTransaction(string txId,
        const PersistenceSnapshot delta, out string error)
    {
        string scopeId = delta.metadata.scopeIdentifier;
        string instKey = delta.metadata.instanceKey;
        string saveId = delta.metadata.saveIdentifier;
        string slotToken = slotIdentifierToken(scopeId, instKey, saveId);
        string manPtr = manifestPointer(scopeId, instKey, saveId);

        ulong existingRev = 0;
        ulong existingCreated = 0;
        string[string] activeEntryMap;
        string[] activeOrder;
        BsonValue existingManifest;
        PersistenceStatus existing = readPointerInTransaction(txId, manPtr, existingManifest, error);
        if (existing == PersistenceStatus.success)
        {
            existingRev = cast(ulong) bsonInt(existingManifest, "activeRevision", 0);
            existingCreated = cast(ulong) bsonInt(existingManifest, "createdUnixSeconds", 0);
            if (!decodeEntryIndexOrdered(existingManifest, activeOrder, activeEntryMap))
            {
                error = "The record index of save '" ~ saveId ~ "' is damaged";
                return PersistenceStatus.corruptedData;
            }
        }
        else if (existing != PersistenceStatus.notFound)
        {
            return existing;
        }

        ulong nextRev = existingRev + 1;
        string[] obsoletePointers;

        foreach (delKey; delta.deletedKeys)
        {
            if (auto oldPtr = delKey in activeEntryMap)
            {
                obsoletePointers ~= *oldPtr;
                activeEntryMap.remove(delKey);
            }
        }

        foreach (ref entry; delta.entries)
        {
            string compKey = persistenceEntryCompositeKey(
                entry.participantIdentifier, entry.recordKey);
            if (entry.deleted)
            {
                if (auto oldPtr = compKey in activeEntryMap)
                {
                    obsoletePointers ~= *oldPtr;
                    activeEntryMap.remove(compKey);
                }
                continue;
            }

            string ptr = entryPointer(slotToken, nextRev, compKey);
            BsonValue entryDoc = encodeEntryRecord(ptr, entry);
            if (!upsertPointerInTransaction(txId, ptr, entryDoc, error))
            {
                return PersistenceStatus.storageError;
            }
            if (auto oldPtr = compKey in activeEntryMap)
            {
                obsoletePointers ~= *oldPtr;
            }
            else
            {
                activeOrder ~= compKey;
            }
            activeEntryMap[compKey] = ptr;
        }

        if (failAfterEntriesBeforeManifestCommit)
        {
            failAfterEntriesBeforeManifestCommit = false;
            error = injectedError;
            return PersistenceStatus.storageError;
        }

        string[] compactedOrder;
        foreach (k; activeOrder)
        {
            if ((k in activeEntryMap) !is null)
            {
                compactedOrder ~= k;
            }
        }

        PersistenceRecordMetadata committedMeta = cloneMetadata(delta.metadata);
        committedMeta.complete = true;
        if (existingCreated != 0)
        {
            committedMeta.createdUnixSeconds = existingCreated;
        }

        BsonValue manDoc = encodeManifestRecord(manPtr, committedMeta, nextRev,
            compactedOrder, activeEntryMap);
        if (!upsertPointerInTransaction(txId, manPtr, manDoc, error))
        {
            return PersistenceStatus.storageError;
        }

        foreach (oldPtr; obsoletePointers)
        {
            if (!deletePointerInTransaction(txId, oldPtr, error))
            {
                return PersistenceStatus.storageError;
            }
        }

        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus readSnapshot(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out PersistenceSnapshot snapshot, out string error)
    {
        synchronized (mutex)
        {
            if (client is null)
            {
                error = "Wardrobe persistence store is closed";
                return PersistenceStatus.storageError;
            }
            string manPtr = manifestPointer(scopeIdentifier, instanceKey, saveIdentifier);
            BsonValue manDoc;
            PersistenceStatus found = readPointer(manPtr, manDoc, error);
            if (found != PersistenceStatus.success)
            {
                return found;
            }
            PersistenceRecordMetadata meta;
            if (!decodeManifestRecord(manDoc, meta, error) ||
                !isRequestedSave(meta, scopeIdentifier, instanceKey, saveIdentifier, error))
            {
                return PersistenceStatus.corruptedData;
            }
            if (!meta.complete)
            {
                error = "Persisted manifest is incomplete";
                return PersistenceStatus.corruptedData;
            }

            string[string] entryMap;
            string[] order;
            BsonValue checksum;
            if (!decodeEntryIndexOrdered(manDoc, order, entryMap) || (manDoc.tryGet("checksum", checksum) &&
                checksum.intValue != manifestChecksum(meta, order, entryMap)))
            {
                error = "The record index of save '" ~ saveIdentifier ~ "' is damaged";
                return PersistenceStatus.corruptedData;
            }
            PersistenceEntry[] entries;
            entries.reserve(order.length);
            foreach (k; order)
            {
                auto ptr = k in entryMap;
                if (ptr is null) continue;
                BsonValue entryDoc;
                PersistenceEntry decoded;
                string problem;
                PersistenceStatus read = readPointer(*ptr, entryDoc, problem);
                if (read == PersistenceStatus.storageError)
                {
                    error = problem;
                    return read;
                }
                if (read != PersistenceStatus.success || !decodeEntryRecord(entryDoc, decoded, problem) ||
                    persistenceEntryCompositeKey(decoded.participantIdentifier, decoded.recordKey) != k)
                {
                    error = "Record '" ~ k.replace("\x1f", " ") ~ "' of save '" ~ saveIdentifier ~
                        "' is damaged" ~ (problem.length != 0 ? ": " ~ problem : "");
                    return PersistenceStatus.corruptedData;
                }
                entries ~= decoded;
            }

            snapshot.metadata = meta;
            snapshot.entries = entries;
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus readMetadata(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out PersistenceRecordMetadata metadata, out string error)
    {
        synchronized (mutex)
        {
            if (client is null)
            {
                error = "Wardrobe persistence store is closed";
                return PersistenceStatus.storageError;
            }
            string manPtr = manifestPointer(scopeIdentifier, instanceKey, saveIdentifier);
            BsonValue manDoc;
            PersistenceStatus found = readPointer(manPtr, manDoc, error);
            if (found != PersistenceStatus.success)
            {
                return found;
            }
            if (!decodeManifestRecord(manDoc, metadata, error) ||
                !isRequestedSave(metadata, scopeIdentifier, instanceKey, saveIdentifier, error))
            {
                return PersistenceStatus.corruptedData;
            }
            if (!metadata.complete)
            {
                error = "Persisted manifest is incomplete";
                return PersistenceStatus.corruptedData;
            }
            error = null;
            return PersistenceStatus.success;
        }
    }

    override PersistenceStatus listSaves(string scopeIdentifier, string instanceKey,
        string categoryFilter, out PersistenceRecordMetadata[] saves, out string error)
    {
        synchronized (mutex)
        {
            if (client is null)
            {
                error = "Wardrobe persistence store is closed";
                return PersistenceStatus.storageError;
            }
            string[] pointers;
            if (!listDrawerPointers(persistenceManifestDrawer, pointers, error))
            {
                // Empty/uncreated drawer simply has no saves yet.
                saves = null;
                error = null;
                return PersistenceStatus.success;
            }

            PersistenceRecordMetadata[] list;
            foreach (ptr; pointers)
            {
                BsonValue doc;
                string readErr;
                if (readPointer(ptr, doc, readErr) != PersistenceStatus.success) continue;
                PersistenceRecordMetadata meta;
                if (!decodeManifestRecord(doc, meta, readErr)) continue;
                if (!meta.complete) continue;
                if (scopeIdentifier.length != 0 && meta.scopeIdentifier != scopeIdentifier) continue;
                if (instanceKey.length != 0 && meta.instanceKey != instanceKey) continue;
                if (categoryFilter.length != 0 && meta.category != categoryFilter) continue;
                list ~= meta;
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
        PersistenceSnapshot full;
        PersistenceStatus st = readSnapshot(scopeIdentifier, instanceKey, saveIdentifier, full, error);
        if (st != PersistenceStatus.success) return st;

        PersistenceEntry[] matched;
        foreach (ref e; full.entries)
        {
            if (participantFilter.length != 0 && e.participantIdentifier != participantFilter) continue;
            if (keyPrefix.length != 0 && !e.recordKey.startsWith(keyPrefix)) continue;
            matched ~= e;
        }
        entries = matched;
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus deleteSave(string scopeIdentifier, string instanceKey,
        string saveIdentifier, out string error)
    {
        synchronized (mutex)
        {
            if (client is null)
            {
                error = "Wardrobe persistence store is closed";
                return PersistenceStatus.storageError;
            }
            if (accessMode == PersistenceAccessMode.readOnly)
            {
                error = "Wardrobe persistence store is read-only";
                return PersistenceStatus.readOnlyStore;
            }

            string manPtr = manifestPointer(scopeIdentifier, instanceKey, saveIdentifier);
            BsonValue manDoc;
            PersistenceStatus found = readPointer(manPtr, manDoc, error);
            if (found != PersistenceStatus.success)
            {
                return found;
            }
            string[string] entryMap;
            decodeEntryIndex(manDoc, entryMap);

            // Delete manifest and every referenced entry atomically in one Wardrobe batch.
            BsonValue[] deleteCommands;
            deleteCommands.reserve(1 + entryMap.length);
            deleteCommands ~= makeDeletePointerCommand(manPtr);
            foreach (k, ptr; entryMap)
            {
                deleteCommands ~= makeDeletePointerCommand(ptr);
            }
            BsonValue batchResponse;
            if (!client.executeBatchDocuments(deleteCommands, batchResponse, error))
            {
                return PersistenceStatus.storageError;
            }
            error = null;
            return PersistenceStatus.success;
        }
    }

    override void destroy()
    {
        string ignored;
        cast(void) close(ignored);
    }

    // --- BSON Record Encoding / Decoding ---

    private static BsonValue encodeEntryRecord(string pointer, const PersistenceEntry entry)
    {
        return BsonValue.makeDocument([
            BsonEntry("_id", BsonValue.fromString(pointer)),
            BsonEntry("participant", BsonValue.fromString(entry.participantIdentifier)),
            BsonEntry("recordKey", BsonValue.fromString(entry.recordKey)),
            BsonEntry("schemaVersion", BsonValue.fromInt64(entry.schemaVersion)),
            BsonEntry("payload", encodePropertyValue(entry.payload)),
            BsonEntry("checksum", BsonValue.fromInt64(entryChecksum(entry))),
        ]);
    }

    private static bool decodeEntryRecord(const BsonValue doc, out PersistenceEntry entry, out string error)
    {
        if (doc.kind != BsonKind.document)
        {
            error = "Persistence entry record is not a BSON document";
            return false;
        }
        entry.participantIdentifier = bsonStr(doc, "participant");
        entry.recordKey = bsonStr(doc, "recordKey");
        long schemaVersion = bsonInt(doc, "schemaVersion", 1);
        if (schemaVersion < 1 || schemaVersion > uint.max)
        {
            error = "Persistence entry has an invalid schema version";
            return false;
        }
        entry.schemaVersion = cast(uint) schemaVersion;
        entry.deleted = false;
        BsonValue payloadVal;
        if (!doc.tryGet("payload", payloadVal))
        {
            error = "Persistence entry missing payload";
            return false;
        }
        if (!checkPropertyValue(payloadVal))
        {
            error = "Persistence entry has an invalid payload";
            return false;
        }
        entry.payload = decodePropertyValue(payloadVal);
        if (entry.participantIdentifier.length == 0 || entry.recordKey.length == 0)
        {
            error = "Persistence entry missing participant or recordKey";
            return false;
        }
        BsonValue saved;
        if (doc.tryGet("checksum", saved) && saved.intValue != entryChecksum(entry))
        {
            error = "Persistence entry does not match its checksum";
            return false;
        }
        error = null;
        return true;
    }

    private static BsonValue encodeManifestRecord(string pointer,
        const PersistenceRecordMetadata meta, ulong activeRevision,
        const string[] entryOrder, const string[string] entryMap)
    {
        BsonValue[] modulesArr;
        foreach (ref m; meta.modules)
        {
            modulesArr ~= BsonValue.makeDocument([
                BsonEntry("id", BsonValue.fromString(m.identifier)),
                BsonEntry("version", encodeModVersion(m.versionNumber)),
                BsonEntry("schema", BsonValue.fromInt64(m.schemaVersion)),
            ]);
        }

        BsonValue[] contentDepsArr;
        foreach (ref d; meta.contentDependencies)
        {
            contentDepsArr ~= BsonValue.makeDocument([
                BsonEntry("id", BsonValue.fromString(d.identifier)),
                BsonEntry("kind", BsonValue.fromString(d.kind)),
                BsonEntry("version", encodeModVersion(d.versionNumber)),
                BsonEntry("required", BsonValue.fromBool(d.required)),
            ]);
        }

        BsonValue[] indexArr;
        foreach (k; entryOrder)
        {
            if (auto ptr = k in entryMap)
            {
                indexArr ~= BsonValue.makeDocument([
                    BsonEntry("k", BsonValue.fromString(k)),
                    BsonEntry("p", BsonValue.fromString(*ptr)),
                ]);
            }
        }

        BsonValue doc = BsonValue.makeDocument([
            BsonEntry("_id", BsonValue.fromString(pointer)),
            BsonEntry("saveIdentifier", BsonValue.fromString(meta.saveIdentifier)),
            BsonEntry("scopeIdentifier", BsonValue.fromString(meta.scopeIdentifier)),
            BsonEntry("instanceKey", BsonValue.fromString(meta.instanceKey)),
            BsonEntry("category", BsonValue.fromString(meta.category)),
            BsonEntry("displayName", BsonValue.fromString(meta.displayName)),
            BsonEntry("gameIdentifier", BsonValue.fromString(meta.gameIdentifier)),
            BsonEntry("gameVersion", encodeModVersion(meta.gameVersion)),
            BsonEntry("persistenceSchemaVersion", BsonValue.fromInt64(meta.persistenceSchemaVersion)),
            BsonEntry("saveVersion", BsonValue.fromInt64(meta.saveVersion)),
            BsonEntry("authority", BsonValue.fromInt32(cast(int) meta.authority)),
            BsonEntry("mode", BsonValue.fromInt32(cast(int) meta.mode)),
            BsonEntry("sequenceNumber", BsonValue.fromInt64(cast(long) meta.sequenceNumber)),
            BsonEntry("createdUnixSeconds", BsonValue.fromInt64(cast(long) meta.createdUnixSeconds)),
            BsonEntry("modifiedUnixSeconds", BsonValue.fromInt64(cast(long) meta.modifiedUnixSeconds)),
            BsonEntry("complete", BsonValue.fromBool(meta.complete)),
            BsonEntry("activeRevision", BsonValue.fromInt64(cast(long) activeRevision)),
            BsonEntry("modules", BsonValue.fromArray(modulesArr)),
            BsonEntry("contentDependencies", BsonValue.fromArray(contentDepsArr)),
            BsonEntry("requiredResources", encodeStringList(meta.requiredResources)),
            BsonEntry("entryIndex", BsonValue.fromArray(indexArr)),
            BsonEntry("checksum", BsonValue.fromInt64(manifestChecksum(meta, entryOrder, entryMap))),
        ]);

        if (meta.packageActivationOrder.length != 0)
        {
            doc.set("packageActivationOrder", encodeStringList(meta.packageActivationOrder));
        }
        if (meta.customMetadata.length != 0)
        {
            BsonEntry[] customFields;
            foreach (ref cm; meta.customMetadata)
            {
                customFields ~= BsonEntry(cm.key, encodePropertyValue(cm.value));
            }
            doc.set("customMetadata", BsonValue.makeDocument(customFields));
        }

        return doc;
    }

    private static bool decodeManifestRecord(const BsonValue doc,
        out PersistenceRecordMetadata meta, out string error)
    {
        if (doc.kind != BsonKind.document)
        {
            error = "Manifest record is not a BSON document";
            return false;
        }
        meta.saveIdentifier = bsonStr(doc, "saveIdentifier");
        meta.scopeIdentifier = bsonStr(doc, "scopeIdentifier");
        meta.instanceKey = bsonStr(doc, "instanceKey");
        meta.category = bsonStr(doc, "category", "save");
        meta.displayName = bsonStr(doc, "displayName");
        meta.gameIdentifier = bsonStr(doc, "gameIdentifier");
        meta.persistenceSchemaVersion = cast(uint) bsonInt(doc, "persistenceSchemaVersion", 1);
        long saveVersion = bsonInt(doc, "saveVersion", 1);
        long authority = bsonInt(doc, "authority");
        long mode = bsonInt(doc, "mode", PersistenceOperationMode.checkpoint);
        if (saveVersion < 1 || saveVersion > uint.max || authority < 0 || authority > PersistenceAuthority.max ||
            mode < 0 || mode > PersistenceOperationMode.max)
        {
            error = "Manifest record has an invalid version, authority or mode";
            return false;
        }
        meta.saveVersion = cast(uint) saveVersion;
        meta.authority = cast(PersistenceAuthority) authority;
        meta.mode = cast(PersistenceOperationMode) mode;
        meta.sequenceNumber = cast(ulong) bsonInt(doc, "sequenceNumber");
        meta.createdUnixSeconds = cast(ulong) bsonInt(doc, "createdUnixSeconds");
        meta.modifiedUnixSeconds = cast(ulong) bsonInt(doc, "modifiedUnixSeconds");
        meta.complete = bsonBool(doc, "complete");

        BsonValue f;
        if (doc.tryGet("gameVersion", f))
        {
            meta.gameVersion = decodeModVersion(f);
        }
        if (doc.tryGet("modules", f) && f.kind == BsonKind.array)
        {
            foreach (ref item; f.arrayValues)
            {
                PersistedModuleVersion mv;
                mv.identifier = bsonStr(item, "id");
                mv.schemaVersion = cast(uint) bsonInt(item, "schema", 1);
                BsonValue ver;
                if (item.tryGet("version", ver))
                {
                    mv.versionNumber = decodeModVersion(ver);
                }
                meta.modules ~= mv;
            }
        }
        if (doc.tryGet("contentDependencies", f) && f.kind == BsonKind.array)
        {
            foreach (ref item; f.arrayValues)
            {
                PersistedContentDependency dep;
                dep.identifier = bsonStr(item, "id");
                dep.kind = bsonStr(item, "kind");
                dep.required = bsonBool(item, "required", true);
                BsonValue ver;
                if (item.tryGet("version", ver))
                {
                    dep.versionNumber = decodeModVersion(ver);
                }
                meta.contentDependencies ~= dep;
            }
        }
        if (doc.tryGet("packageActivationOrder", f))
        {
            meta.packageActivationOrder = decodeStringList(f);
        }
        if (doc.tryGet("requiredResources", f))
        {
            meta.requiredResources = decodeStringList(f);
        }
        if (doc.tryGet("customMetadata", f) && f.kind == BsonKind.document)
        {
            foreach (ref entry; f.entries)
            {
                meta.customMetadata ~= PropertyMapEntry(entry.key, decodePropertyValue(entry.value));
            }
        }
        if (meta.saveIdentifier.length == 0 || meta.scopeIdentifier.length == 0)
        {
            error = "Manifest record missing saveIdentifier or scopeIdentifier";
            return false;
        }
        error = null;
        return true;
    }

    private static bool isRequestedSave(const PersistenceRecordMetadata meta, string scopeIdentifier,
        string instanceKey, string saveIdentifier, out string error)
    {
        if (meta.scopeIdentifier == scopeIdentifier && meta.instanceKey == instanceKey &&
            meta.saveIdentifier == saveIdentifier)
        {
            return true;
        }
        error = "The manifest of save '" ~ saveIdentifier ~ "' describes another save";
        return false;
    }

    private static void decodeEntryIndex(const BsonValue doc, out string[string] map)
    {
        BsonValue arr;
        if (!doc.tryGet("entryIndex", arr) || arr.kind != BsonKind.array) return;
        foreach (ref item; arr.arrayValues)
        {
            string k = bsonStr(item, "k");
            string p = bsonStr(item, "p");
            if (k.length != 0 && p.length != 0)
            {
                map[k] = p;
            }
        }
    }

    /// Returns false when the index is missing or any item of it is damaged.
    private static bool decodeEntryIndexOrdered(const BsonValue doc, out string[] order,
        out string[string] map)
    {
        BsonValue arr;
        if (!doc.tryGet("entryIndex", arr) || arr.kind != BsonKind.array) return false;
        foreach (ref item; arr.arrayValues)
        {
            string k = bsonStr(item, "k");
            string p = bsonStr(item, "p");
            if (k.length == 0 || p.length == 0 || (k in map) !is null)
            {
                return false;
            }
            order ~= k;
            map[k] = p;
        }
        return true;
    }

    // --- Low-Level Wardrobe BSON Commands ---

    private static BsonValue makeUpsertPointerCommand(string pointer, const BsonValue payload)
    {
        return BsonValue.makeDocument([
            BsonEntry("upsert", BsonValue.makeDocument([
                BsonEntry("payload", payload.clone()),
                BsonEntry("filter", BsonValue.makeDocument([
                    BsonEntry("Pointer", BsonValue.fromString(pointer)),
                ])),
                BsonEntry("options", BsonValue.makeDocument()),
            ])),
        ]);
    }

    private static BsonValue makeReadPointerCommand(string pointer)
    {
        return BsonValue.makeDocument([
            BsonEntry("read", BsonValue.makeDocument([
                BsonEntry("filter", BsonValue.makeDocument([
                    BsonEntry("Pointer", BsonValue.fromString(pointer)),
                ])),
                BsonEntry("options", BsonValue.makeDocument([
                    BsonEntry("hydrate", BsonValue.fromBool(false)),
                ])),
            ])),
        ]);
    }

    private static BsonValue makeDeletePointerCommand(string pointer)
    {
        return BsonValue.makeDocument([
            BsonEntry("delete", BsonValue.makeDocument([
                BsonEntry("filter", BsonValue.makeDocument([
                    BsonEntry("Pointer", BsonValue.fromString(pointer)),
                ])),
                BsonEntry("options", BsonValue.makeDocument()),
            ])),
        ]);
    }

    private static bool extractReadRecord(string pointer, const BsonValue response,
        out BsonValue record, out string error)
    {
        BsonValue readVal;
        if (!response.tryGet("read", readVal) || readVal.kind != BsonKind.document)
        {
            error = "Unexpected Wardrobe read response";
            return false;
        }
        BsonValue rec;
        if (readVal.tryGet("Record", rec) && rec.kind == BsonKind.document)
        {
            record = rec;
            return true;
        }
        if (readVal.tryGet("Records", rec) && rec.kind == BsonKind.array &&
            rec.arrayValues.length > 0 && rec.arrayValues[0].kind == BsonKind.document)
        {
            record = rec.arrayValues[0];
            return true;
        }
        error = "Record not found: " ~ pointer;
        return false;
    }

    private bool upsertPointerInTransaction(string txId, string pointer,
        const BsonValue payload, out string error)
    {
        BsonValue response;
        return client.executeInTransactionDocument(txId,
            makeUpsertPointerCommand(pointer, payload), response, error);
    }

    /// `notFound` when the record does not exist. A local database that cannot read one is damaged.
    private PersistenceStatus readPointerInTransaction(string txId, string pointer,
        out BsonValue record, out string error)
    {
        BsonValue response;
        if (!client.executeInTransactionDocument(txId,
            makeReadPointerCommand(pointer), response, error))
        {
            return readFailure();
        }
        return extractReadRecord(pointer, response, record, error)
            ? PersistenceStatus.success : PersistenceStatus.notFound;
    }

    private bool deletePointerInTransaction(string txId, string pointer, out string error)
    {
        BsonValue response;
        return client.executeInTransactionDocument(txId,
            makeDeletePointerCommand(pointer), response, error);
    }

    private PersistenceStatus readFailure() const
    {
        return isLocalWardrobeTarget(targetPath) ? PersistenceStatus.corruptedData : PersistenceStatus.storageError;
    }

    private PersistenceStatus readPointer(string pointer, out BsonValue record, out string error)
    {
        BsonValue response;
        if (!client.executeBsonDocument(makeReadPointerCommand(pointer), response, error))
        {
            return readFailure();
        }
        return extractReadRecord(pointer, response, record, error)
            ? PersistenceStatus.success : PersistenceStatus.notFound;
    }

    private bool listDrawerPointers(string drawer, out string[] pointers, out string error)
    {
        BsonValue cmd = BsonValue.makeDocument([
            BsonEntry("read", BsonValue.makeDocument([
                BsonEntry("filter", BsonValue.makeDocument([
                    BsonEntry("Drawer", BsonValue.fromString(drawer)),
                ])),
                BsonEntry("options", BsonValue.makeDocument([
                    BsonEntry("return_shape", BsonValue.fromString("Pointers")),
                ])),
            ])),
        ]);
        BsonValue response;
        if (!client.executeBsonDocument(cmd, response, error))
        {
            return false;
        }
        BsonValue readVal;
        BsonValue ptrsVal;
        if (response.tryGet("read", readVal) && readVal.tryGet("Pointers", ptrsVal))
        {
            pointers = decodeStringList(ptrsVal);
            return true;
        }
        pointers = null;
        return true;
    }
}
