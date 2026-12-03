// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.native;

import core.sync.mutex : Mutex;
import core.stdc.string : strlen;
import std.string : toStringz;

extern(C):

struct WardrobeCClient;
enum wardrobeReadWrite = 0;
enum wardrobeReadOnly = 1;

struct WardrobeCStatus
{
    int ok;
    size_t databaseCount;
}

WardrobeCClient* wardrobe_cabi_open(const(char)* target, int accessMode,
    const(char)* profile, char** outError);
char* wardrobe_cabi_execute(WardrobeCClient* client, const(char)* commandJson);
void wardrobe_cabi_close(WardrobeCClient* client);
void wardrobe_cabi_free_string(char* value);
const(char)* wardrobe_cabi_version();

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

    static WardrobeNativeClient open(string target, int accessMode = wardrobeReadWrite)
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
        close();
    }
}

unittest
{
    import std.algorithm.searching : startsWith;
    assert(wardrobeVersion().length != 0);
    assert(wardrobeVersion().startsWith("wardrobe-cabi-"));
}

unittest
{
    import std.file : mkdirRecurse, rmdirRecurse;
    import std.format : format;
    import std.path : buildPath;
    import std.string : indexOf;

    static ulong testSequence;
    string target = buildPath("/tmp",
        format("bluelava-wardrobe-%s", ++testSequence));
    mkdirRecurse(target);
    scope (exit) rmdirRecurse(target);

    WardrobeNativeClient writer = WardrobeNativeClient.open(target, wardrobeReadWrite);
    assert(writer !is null);
    assert(writer.execute(`{"status":"Databases"}`) != null);

    string upsert = `{"upsert":{"payload":{"_id":"sprite-1","type":"image","mediaType":"image/png","data":[137,80,78,71]},"filter":{"Pointer":"@image:sprite-1"},"options":{}}}`;
    string created = writer.execute(upsert);
    assert(created !is null && created.indexOf(`"error"`) < 0);

    string read = `{"read":{"filter":{"Pointer":"@image:sprite-1"},"options":{}}}`;
    string record = writer.execute(read);
    assert(record !is null && record.indexOf("image/png") >= 0);
    writer.close();

    WardrobeNativeClient recovery = WardrobeNativeClient.open(target, wardrobeReadWrite);
    assert(recovery !is null);
    recovery.close();

    string openError;
    WardrobeNativeClient reader = WardrobeNativeClient.open(target,
        wardrobeReadOnly, openError);
    assert(reader !is null, openError);
    assert(reader.execute(read).indexOf("image/png") >= 0);
    string rejected = reader.execute(upsert);
    assert(rejected !is null && rejected.indexOf(`"error"`) >= 0);
    reader.close();
}
