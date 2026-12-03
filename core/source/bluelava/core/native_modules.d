// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.native_modules;

import core.stdc.stdint;
import bluelava.core.module_descriptors;

extern(C):

enum BLUELAVA_NATIVE_ABI_VERSION = 1;
enum RTLD_NOW = 2;
void* dlopen(const(char)* filename, int flags);
void* dlsym(void* handle, const(char)* name);
int dlclose(void* handle);
const(char)* dlerror();

struct NativeModuleVersion
{
    uint32_t major;
    uint32_t minor;
    uint32_t patch;
}

struct NativeModuleDescriptor
{
    uint32_t structureSize;
    const(char)* identifier;
    const(char)* displayName;
    const(char)* description;
    NativeModuleVersion nativeVersion;
    NativeModuleVersion engineMinimum;
    NativeModuleVersion engineMaximum;
    const(char)** requiredDependencies;
    size_t requiredDependencyCount;
    const(char)** optionalDependencies;
    size_t optionalDependencyCount;
    const(char)** providedCapabilities;
    size_t providedCapabilityCount;
    uint32_t executionEnvironmentMask;
}

struct NativeModuleError
{
    int32_t code;
    const(char)* message;
}

struct NativeModuleEntry
{
    uint32_t structureSize;
    uint32_t abiVersion;
    const(NativeModuleDescriptor)* descriptor;
    const(NativeModuleLifecycle)* lifecycle;
    const(NativeDomainLifecycle)* domainLifecycle;
}

struct NativeModuleInstance;
struct NativeModuleHost;

alias NativeStatus = int;
enum NativeStatus success = 0;
enum NativeStatus invalidArgument = 1;
enum NativeStatus unsupportedAbi = 2;
enum NativeStatus invalidDescriptor = 3;
enum NativeStatus initializationFailed = 4;
enum NativeStatus runtimeFailure = 5;

alias NativeCreate = int function(NativeModuleHost* host,
    NativeModuleInstance** instance, NativeModuleError* error);
alias NativeInitialize = int function(NativeModuleInstance* instance,
    NativeModuleError* error);
alias NativeStart = int function(NativeModuleInstance* instance,
    NativeModuleError* error);
alias NativeExecute = int function(NativeModuleInstance* instance,
    ulong deltaNanoseconds, NativeModuleError* error);
alias NativeShutdown = void function(NativeModuleInstance* instance);
alias NativeDestroy = void function(NativeModuleInstance* instance);

struct NativeModuleLifecycle
{
    uint32_t structureSize;
    NativeCreate create;
    NativeInitialize initialize;
    NativeStart start;
    NativeExecute execute;
    NativeShutdown shutdown;
    NativeDestroy destroy;
}

alias NativeDomainInitialize = int function(NativeModuleInstance* instance,
    void* domain, NativeModuleError* error);
alias NativeDomainStop = void function(NativeModuleInstance* instance, void* domain);

struct NativeDomainLifecycle
{
    uint32_t structureSize;
    NativeDomainInitialize initialize;
    NativeDomainInitialize start;
    NativeDomainInitialize pause;
    NativeDomainInitialize resume;
    NativeDomainStop stop;
    NativeDomainStop destroy;
}

alias NativeEntry = int function(NativeModuleEntry* outInfo,
    NativeModuleError* error);

private string cString(const(char)* value)
{
    if (value is null) return null;
    import core.stdc.string : strlen;
    return value[0 .. strlen(value)].idup;
}

final class NativeLibrary
{
    private void* handle;
    private uint referenceCount;
    private string path;
    private NativeModuleEntry nativeEntry;
    private const(NativeModuleDescriptor)* descriptor;

    this(string libraryPath)
    {
        path = libraryPath;
    }

    bool load(out string error)
    {
        const(char)[] terminated = path ~ '\0';
        handle = dlopen(terminated.ptr, RTLD_NOW);
        if (handle is null)
        {
            const(char)* failure = dlerror();
            error = failure is null ? "dlopen failed" : cString(failure);
            return false;
        }

        const(char)[] entryName = "bluelava_module_entry\0";
        void* symbol = dlsym(handle, entryName.ptr);
        if (symbol is null)
        {
            dlclose(handle);
            handle = null;
            error = "missing bluelava_module_entry";
            return false;
        }

        NativeEntry entry = cast(NativeEntry) symbol;
        NativeModuleError nativeError;
        NativeModuleEntry info;
        info.structureSize = NativeModuleEntry.sizeof;
        if (entry(&info, &nativeError) != success)
        {
            dlclose(handle);
            handle = null;
            error = cString(nativeError.message).length != 0
                ? cString(nativeError.message) : "native entry point failed";
            return false;
        }
        if (info.structureSize != NativeModuleEntry.sizeof ||
            info.abiVersion != BLUELAVA_NATIVE_ABI_VERSION ||
            info.descriptor is null || info.lifecycle is null)
        {
            dlclose(handle);
            handle = null;
            error = "incompatible ABI or invalid module descriptor";
            return false;
        }
        if (info.descriptor.structureSize != NativeModuleDescriptor.sizeof ||
            info.lifecycle.structureSize != NativeModuleLifecycle.sizeof ||
            info.lifecycle.create is null || info.lifecycle.initialize is null ||
            info.lifecycle.start is null || info.lifecycle.execute is null ||
            info.lifecycle.shutdown is null || info.lifecycle.destroy is null)
        {
            dlclose(handle);
            handle = null;
            error = "invalid native module descriptor or lifecycle table";
            return false;
        }

        descriptor = info.descriptor;
        nativeEntry = info;
        return true;
    }

    void retain() { ++referenceCount; }

    bool release(out string error)
    {
        if (referenceCount > 0) --referenceCount;
        if (referenceCount != 0) return false;
        if (handle is null) return true;
        if (dlclose(handle) != 0)
        {
            const(char)* failure = dlerror();
            error = failure is null ? "dlclose failed" : cString(failure);
            return false;
        }
        handle = null;
        return true;
    }

    bool isLoaded() { return handle !is null; }
    const(NativeModuleDescriptor)* moduleDescriptor() { return descriptor; }
}

unittest
{
    NativeLibrary missing = new NativeLibrary("bazel-bin/native-module-that-does-not-exist.so");
    string missingError;
    assert(!missing.load(missingError));
    assert(missingError.length != 0);

    NativeLibrary native = new NativeLibrary("bazel-bin/native_module_test.so");
    string loadError;
    assert(native.load(loadError), loadError);
    assert(native.moduleDescriptor() !is null);
    assert(native.moduleDescriptor().structureSize == NativeModuleDescriptor.sizeof);

    native.retain();
    string unloadError;
    assert(!native.release(unloadError));
    assert(native.isLoaded());
    assert(native.release(unloadError));
    assert(!native.isLoaded());
}
