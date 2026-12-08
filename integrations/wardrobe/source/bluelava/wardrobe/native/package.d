// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.native;

public import bluelava.wardrobe.native.bson;
public import wardrobe_bindings;
import core.stdc.string : strlen;
import core.sync.mutex : Mutex;
import std.string : toStringz;

extern(D):

public string wardrobeVersion()
{
    const(char)* nativeVersion = wardrobe_version();
    return nativeVersion is null ? null : nativeVersion[0 .. strlen(nativeVersion)].idup;
}

public final class WardrobeNativeClient
{
    private WardrobeCClient* handle;
    private Mutex mutex;

    private this(WardrobeCClient* handle)
    {
        this.handle = handle;
        mutex = new Mutex();
    }

    static WardrobeNativeClient open(string target, int accessMode = WARDROBE_READ_WRITE)
    {
        char* nativeError;
        immutable(char)* targetText = toStringz(target);
        WardrobeCClient* handle = wardrobe_open(targetText, accessMode,
            null, &nativeError);
        if (nativeError !is null)
        {
            wardrobe_free_string(nativeError);
        }
        if (handle is null)
        {
            return null;
        }
        return new WardrobeNativeClient(handle);
    }

    static WardrobeNativeClient open(string target, int accessMode,
        out string error)
    {
        char* nativeError;
        immutable(char)* targetText = toStringz(target);
        WardrobeCClient* handle = wardrobe_open(targetText, accessMode,
            null, &nativeError);
        if (nativeError !is null)
        {
            error = nativeError[0 .. strlen(nativeError)].idup;
            wardrobe_free_string(nativeError);
        }
        if (handle is null)
        {
            return null;
        }
        error = null;
        return new WardrobeNativeClient(handle);
    }

    /// Executes one canonical JSON command and returns the JSON response string.
    string execute(string commandJson)
    {
        synchronized (mutex)
        {
            if (handle is null)
            {
                return null;
            }
            immutable(char)* nativeCommand = toStringz(commandJson);
            char* nativeResult = wardrobe_execute(handle, nativeCommand);
            if (nativeResult is null)
            {
                return null;
            }
            string result = nativeResult[0 .. strlen(nativeResult)].idup;
            wardrobe_free_string(nativeResult);
            return result;
        }
    }

    /// Executes one canonical command encoded as either raw BSON or UTF-8 JSON bytes
    /// and returns the resulting BSON response bytes.
    bool executeBson(const(ubyte)[] commandBytes, out immutable(ubyte)[] resultBson,
        out string error)
    {
        synchronized (mutex)
        {
            resultBson = null;
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            if (commandBytes.length == 0)
            {
                error = `{"error":"Wardrobe command buffer cannot be empty"}`;
                return false;
            }

            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_execute_bson(handle, commandBytes.ptr,
                commandBytes.length, &rawResult, &rawLength, &rawError);
            return finishBsonCall(status, rawResult, rawLength, rawError, resultBson, error);
        }
    }

    /// Executes one canonical command encoded as a UTF-8 JSON string and returns a
    /// decoded BSON response document.
    bool executeJsonToBsonDocument(string commandJson,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] resultBytes;
        if (!executeBson(cast(const(ubyte)[]) commandJson, resultBytes, error))
        {
            resultDocument = BsonValue.makeNull();
            return false;
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Executes one canonical command encoded as a BSON document and returns the
    /// decoded BSON response document.
    bool executeBsonDocument(const BsonValue commandDocument,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] commandBytes;
        if (!encodeBsonDocument(commandDocument, commandBytes))
        {
            resultDocument = BsonValue.makeNull();
            error = `{"error":"Failed to encode BSON command"}`;
            return false;
        }
        immutable(ubyte)[] resultBytes;
        if (!executeBson(commandBytes, resultBytes, error))
        {
            resultDocument = BsonValue.makeNull();
            return false;
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Direct RUDIC upsert accepting raw BSON or UTF-8 JSON byte buffers for
    /// payload, filter, and options, returning a decoded BSON response document.
    bool upsert(const(ubyte)[] payloadBytes, const(ubyte)[] filterBytes,
        const(ubyte)[] optionsBytes, out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] resultBytes;
        synchronized (mutex)
        {
            resultDocument = BsonValue.makeNull();
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            if (payloadBytes.length == 0)
            {
                error = `{"error":"Wardrobe payload buffer cannot be empty"}`;
                return false;
            }
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_upsert(
                handle,
                payloadBytes.ptr, payloadBytes.length,
                filterBytes.length == 0 ? null : filterBytes.ptr, filterBytes.length,
                optionsBytes.length == 0 ? null : optionsBytes.ptr, optionsBytes.length,
                &rawResult, &rawLength, &rawError);
            if (!finishBsonCall(status, rawResult, rawLength, rawError, resultBytes, error))
            {
                return false;
            }
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Direct RUDIC read accepting raw BSON or UTF-8 JSON byte buffers for
    /// filter and options, returning a decoded BSON response document.
    bool read(const(ubyte)[] filterBytes, const(ubyte)[] optionsBytes,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] resultBytes;
        synchronized (mutex)
        {
            resultDocument = BsonValue.makeNull();
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_read(
                handle,
                filterBytes.length == 0 ? null : filterBytes.ptr, filterBytes.length,
                optionsBytes.length == 0 ? null : optionsBytes.ptr, optionsBytes.length,
                &rawResult, &rawLength, &rawError);
            if (!finishBsonCall(status, rawResult, rawLength, rawError, resultBytes, error))
            {
                return false;
            }
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Direct RUDIC delete accepting raw BSON or UTF-8 JSON byte buffers for
    /// filter and options, returning a decoded BSON response document.
    bool deleteRecords(const(ubyte)[] filterBytes, const(ubyte)[] optionsBytes,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] resultBytes;
        synchronized (mutex)
        {
            resultDocument = BsonValue.makeNull();
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_delete(
                handle,
                filterBytes.length == 0 ? null : filterBytes.ptr, filterBytes.length,
                optionsBytes.length == 0 ? null : optionsBytes.ptr, optionsBytes.length,
                &rawResult, &rawLength, &rawError);
            if (!finishBsonCall(status, rawResult, rawLength, rawError, resultBytes, error))
            {
                return false;
            }
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Direct RUDIC inspect accepting raw BSON or UTF-8 JSON byte buffers for
    /// filter and options, returning a decoded BSON response document.
    bool inspect(const(ubyte)[] filterBytes, const(ubyte)[] optionsBytes,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] resultBytes;
        synchronized (mutex)
        {
            resultDocument = BsonValue.makeNull();
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_inspect(
                handle,
                filterBytes.length == 0 ? null : filterBytes.ptr, filterBytes.length,
                optionsBytes.length == 0 ? null : optionsBytes.ptr, optionsBytes.length,
                &rawResult, &rawLength, &rawError);
            if (!finishBsonCall(status, rawResult, rawLength, rawError, resultBytes, error))
            {
                return false;
            }
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Direct RUDIC count accepting raw BSON or UTF-8 JSON byte buffers for
    /// filter and options, returning a decoded BSON response document.
    bool count(const(ubyte)[] filterBytes, const(ubyte)[] optionsBytes,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] resultBytes;
        synchronized (mutex)
        {
            resultDocument = BsonValue.makeNull();
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_count(
                handle,
                filterBytes.length == 0 ? null : filterBytes.ptr, filterBytes.length,
                optionsBytes.length == 0 ? null : optionsBytes.ptr, optionsBytes.length,
                &rawResult, &rawLength, &rawError);
            if (!finishBsonCall(status, rawResult, rawLength, rawError, resultBytes, error))
            {
                return false;
            }
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Executes an array of canonical JSON commands atomically as one transaction.
    string executeBatchJson(string commandsJson)
    {
        synchronized (mutex)
        {
            if (handle is null)
            {
                return null;
            }
            immutable(char)* nativeCommands = toStringz(commandsJson);
            char* nativeResult = wardrobe_batch_json(handle, nativeCommands);
            if (nativeResult is null)
            {
                return null;
            }
            string result = nativeResult[0 .. strlen(nativeResult)].idup;
            wardrobe_free_string(nativeResult);
            return result;
        }
    }

    /// Executes an atomic batch encoded as either raw BSON (`{"commands":[...]}`)
    /// or UTF-8 JSON (`[...]` or `{"commands":[...]}`), returning BSON result bytes.
    bool executeBatch(const(ubyte)[] commandsBytes, out immutable(ubyte)[] resultBson,
        out string error)
    {
        synchronized (mutex)
        {
            resultBson = null;
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            if (commandsBytes.length == 0)
            {
                error = `{"error":"Wardrobe batch commands buffer cannot be empty"}`;
                return false;
            }
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_batch(handle, commandsBytes.ptr, commandsBytes.length,
                &rawResult, &rawLength, &rawError);
            return finishBsonCall(status, rawResult, rawLength, rawError, resultBson, error);
        }
    }

    /// Executes an array of canonical BSON command documents atomically as one
    /// transaction and returns the decoded BSON `Batch` result document.
    bool executeBatchDocuments(const BsonValue[] commands,
        out BsonValue resultDocument, out string error)
    {
        BsonValue[] cloned;
        cloned.reserve(commands.length);
        foreach (ref cmd; commands)
        {
            cloned ~= cmd.clone();
        }
        BsonValue envelope = BsonValue.makeDocument([
            BsonEntry("commands", BsonValue.fromArray(cloned)),
        ]);
        immutable(ubyte)[] batchBytes;
        if (!encodeBsonDocument(envelope, batchBytes))
        {
            resultDocument = BsonValue.makeNull();
            error = `{"error":"Failed to encode BSON batch commands"}`;
            return false;
        }
        immutable(ubyte)[] resultBytes;
        if (!executeBatch(batchBytes, resultBytes, error))
        {
            resultDocument = BsonValue.makeNull();
            return false;
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Begins an interactive Wardrobe transaction and returns its transaction ID.
    bool beginTransaction(out string transactionId, out string error)
    {
        synchronized (mutex)
        {
            transactionId = null;
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            char* rawError = null;
            char* rawTxId = wardrobe_begin_transaction(handle, &rawError);
            if (rawError !is null)
            {
                error = rawError[0 .. strlen(rawError)].idup;
                wardrobe_free_string(rawError);
            }
            if (rawTxId is null)
            {
                return false;
            }
            transactionId = rawTxId[0 .. strlen(rawTxId)].idup;
            wardrobe_free_string(rawTxId);
            return true;
        }
    }

    /// Executes one canonical JSON command inside an active transaction.
    string executeInTransactionJson(string transactionId, string commandJson)
    {
        synchronized (mutex)
        {
            if (handle is null)
            {
                return null;
            }
            immutable(char)* nativeTxId = toStringz(transactionId);
            immutable(char)* nativeCommand = toStringz(commandJson);
            char* nativeResult = wardrobe_transaction_execute_json(handle, nativeTxId, nativeCommand);
            if (nativeResult is null)
            {
                return null;
            }
            string result = nativeResult[0 .. strlen(nativeResult)].idup;
            wardrobe_free_string(nativeResult);
            return result;
        }
    }

    /// Executes one canonical command encoded as either raw BSON or UTF-8 JSON bytes
    /// inside an active transaction, returning BSON response bytes.
    bool executeInTransactionBson(string transactionId, const(ubyte)[] commandBytes,
        out immutable(ubyte)[] resultBson, out string error)
    {
        synchronized (mutex)
        {
            resultBson = null;
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            if (transactionId.length == 0)
            {
                error = `{"error":"Wardrobe transaction ID cannot be empty"}`;
                return false;
            }
            if (commandBytes.length == 0)
            {
                error = `{"error":"Wardrobe transaction command buffer cannot be empty"}`;
                return false;
            }
            immutable(char)* nativeTxId = toStringz(transactionId);
            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_transaction_execute_bson(handle, nativeTxId,
                commandBytes.ptr, commandBytes.length, &rawResult, &rawLength, &rawError);
            return finishBsonCall(status, rawResult, rawLength, rawError, resultBson, error);
        }
    }

    /// Executes one canonical BSON command document inside an active transaction
    /// and returns the decoded BSON response document.
    bool executeInTransactionDocument(string transactionId, const BsonValue commandDocument,
        out BsonValue resultDocument, out string error)
    {
        immutable(ubyte)[] commandBytes;
        if (!encodeBsonDocument(commandDocument, commandBytes))
        {
            resultDocument = BsonValue.makeNull();
            error = `{"error":"Failed to encode BSON transaction command"}`;
            return false;
        }
        immutable(ubyte)[] resultBytes;
        if (!executeInTransactionBson(transactionId, commandBytes, resultBytes, error))
        {
            resultDocument = BsonValue.makeNull();
            return false;
        }
        return decodeBsonResult(resultBytes, resultDocument, error);
    }

    /// Commits an active Wardrobe transaction atomically.
    bool commitTransaction(string transactionId, out string error)
    {
        synchronized (mutex)
        {
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            if (transactionId.length == 0)
            {
                error = `{"error":"Wardrobe transaction ID cannot be empty"}`;
                return false;
            }
            immutable(char)* nativeTxId = toStringz(transactionId);
            char* rawError = null;
            int status = wardrobe_commit_transaction(handle, nativeTxId, &rawError);
            if (rawError !is null)
            {
                error = rawError[0 .. strlen(rawError)].idup;
                wardrobe_free_string(rawError);
            }
            return status != 0;
        }
    }

    /// Rolls back an active Wardrobe transaction, discarding all staged writes.
    bool rollbackTransaction(string transactionId, out string error)
    {
        synchronized (mutex)
        {
            error = null;
            if (handle is null)
            {
                error = `{"error":"Wardrobe client is closed"}`;
                return false;
            }
            if (transactionId.length == 0)
            {
                error = `{"error":"Wardrobe transaction ID cannot be empty"}`;
                return false;
            }
            immutable(char)* nativeTxId = toStringz(transactionId);
            char* rawError = null;
            int status = wardrobe_rollback_transaction(handle, nativeTxId, &rawError);
            if (rawError !is null)
            {
                error = rawError[0 .. strlen(rawError)].idup;
                wardrobe_free_string(rawError);
            }
            return status != 0;
        }
    }

    /// Finalizes and closes the handle using `wardrobe_close_checked`, syncing
    /// drawer files/metadata and checkpointing committed WAL entries before
    /// releasing the storage lock. The handle is consumed regardless of status.
    bool closeChecked(out string error)
    {
        synchronized (mutex)
        {
            error = null;
            if (handle is null)
            {
                return true;
            }
            WardrobeCClient* closing = handle;
            handle = null;
            char* rawError = null;
            int status = wardrobe_close_checked(closing, &rawError);
            if (rawError !is null)
            {
                error = rawError[0 .. strlen(rawError)].idup;
                wardrobe_free_string(rawError);
            }
            return status != 0;
        }
    }

    void close()
    {
        string ignored;
        cast(void) closeChecked(ignored);
    }

    ~this()
    {
        if (handle !is null)
        {
            wardrobe_close(handle);
            handle = null;
        }
    }

    private static bool finishBsonCall(int status, ubyte* rawResult, size_t rawLength,
        char* rawError, out immutable(ubyte)[] resultBson, out string error)
    {
        resultBson = null;
        error = null;
        if (rawError !is null)
        {
            error = rawError[0 .. strlen(rawError)].idup;
            wardrobe_free_string(rawError);
        }
        if (status == 0)
        {
            if (rawResult !is null)
            {
                wardrobe_free_bytes(rawResult, rawLength);
            }
            return false;
        }
        if (rawResult !is null && rawLength > 0)
        {
            resultBson = rawResult[0 .. rawLength].idup;
            wardrobe_free_bytes(rawResult, rawLength);
        }
        return true;
    }

    private static bool decodeBsonResult(const(ubyte)[] resultBytes,
        out BsonValue resultDocument, out string error)
    {
        if (!decodeBsonDocument(resultBytes, resultDocument))
        {
            resultDocument = BsonValue.makeNull();
            error = `{"error":"Failed to decode BSON command result"}`;
            return false;
        }
        return true;
    }
}
