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
    const(char)* nativeVersion = wardrobe_cabi_version();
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
        WardrobeCClient* handle = wardrobe_cabi_open(targetText, accessMode,
            null, &nativeError);
        if (nativeError !is null)
        {
            wardrobe_cabi_free_string(nativeError);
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
        WardrobeCClient* handle = wardrobe_cabi_open(targetText, accessMode,
            null, &nativeError);
        if (nativeError !is null)
        {
            error = nativeError[0 .. strlen(nativeError)].idup;
            wardrobe_cabi_free_string(nativeError);
        }
        if (handle is null)
        {
            return null;
        }
        error = null;
        return new WardrobeNativeClient(handle);
    }

    string execute(string commandJson)
    {
        synchronized (mutex)
        {
            if (handle is null)
            {
                return null;
            }
            immutable(char)* nativeCommand = toStringz(commandJson);
            char* nativeResult = wardrobe_cabi_execute(handle, nativeCommand);
            if (nativeResult is null)
            {
                return null;
            }
            string result = nativeResult[0 .. strlen(nativeResult)].idup;
            wardrobe_cabi_free_string(nativeResult);
            return result;
        }
    }

    bool executeBson(const(ubyte)[] commandBson, out immutable(ubyte)[] resultBson,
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
            if (commandBson.length == 0)
            {
                error = `{"error":"Wardrobe BSON command buffer cannot be empty"}`;
                return false;
            }

            ubyte* rawResult = null;
            size_t rawLength = 0;
            char* rawError = null;
            int status = wardrobe_cabi_execute_bson(handle, commandBson.ptr,
                commandBson.length, &rawResult, &rawLength, &rawError);
            if (rawError !is null)
            {
                error = rawError[0 .. strlen(rawError)].idup;
                wardrobe_cabi_free_string(rawError);
            }
            if (status == 0)
            {
                if (rawResult !is null)
                {
                    wardrobe_cabi_free_bytes(rawResult, rawLength);
                }
                return false;
            }
            if (rawResult !is null && rawLength > 0)
            {
                resultBson = rawResult[0 .. rawLength].idup;
                wardrobe_cabi_free_bytes(rawResult, rawLength);
            }
            return true;
        }
    }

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
        if (!decodeBsonDocument(resultBytes, resultDocument))
        {
            error = `{"error":"Failed to decode BSON command result"}`;
            return false;
        }
        return true;
    }

    void close()
    {
        synchronized (mutex)
        {
            if (handle !is null)
            {
                wardrobe_cabi_close(handle);
                handle = null;
            }
        }
    }

    ~this()
    {
        if (handle !is null)
        {
            wardrobe_cabi_close(handle);
            handle = null;
        }
    }
}
