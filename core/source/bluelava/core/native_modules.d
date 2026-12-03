// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.native_modules;

public import bluelava_bindings;
import bluelava.core.module_descriptors;
import core.stdc.stdint;
import core.stdc.stdlib : getenv;

extern(C):

enum RTLD_NOW = 2;
void* dlopen(const(char)* filename, int flags);
void* dlsym(void* handle, const(char)* name);
int dlclose(void* handle);
const(char)* dlerror();

alias NativeModuleVersion = bluelava_module_version;
alias NativeModuleDescriptor = bluelava_module_descriptor;
alias NativeModuleError = bluelava_module_error;
alias NativeModuleEntry = bluelava_module_entry_info;
alias NativeModuleLifecycle = bluelava_module_lifecycle;
alias NativeDomainLifecycle = bluelava_module_domain_lifecycle;
alias NativeModuleInstance = bluelava_module_instance;
alias NativeModuleHost = bluelava_module_host;
alias NativeStatus = bluelava_module_status;
enum BLUELAVA_NATIVE_ABI_VERSION = BLUELAVA_MODULE_ABI_VERSION;

alias NativeCreate = bluelava_module_status function(bluelava_module_host* host,
    bluelava_module_instance** instance, bluelava_module_error* error);
alias NativeInitialize = bluelava_module_status function(bluelava_module_instance* instance,
    bluelava_module_error* error);
alias NativeStart = bluelava_module_status function(bluelava_module_instance* instance,
    bluelava_module_error* error);
alias NativeExecute = bluelava_module_status function(bluelava_module_instance* instance,
    ulong delta_nanoseconds, bluelava_module_error* error);
alias NativeShutdown = void function(bluelava_module_instance* instance);
alias NativeDestroy = void function(bluelava_module_instance* instance);
alias NativeDomainInitialize = bluelava_module_status function(bluelava_module_instance* instance,
    void* domain, bluelava_module_error* error);
alias NativeDomainStop = void function(bluelava_module_instance* instance, void* domain);
alias NativeEntry = bluelava_module_status function(bluelava_module_entry_info* out_info,
    bluelava_module_error* error);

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
    private bluelava_module_entry_info nativeEntry;
    private const(bluelava_module_descriptor)* descriptor;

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
        bluelava_module_error nativeError;
        bluelava_module_entry_info info;
        info.structure_size = bluelava_module_entry_info.sizeof;
        if (entry(&info, &nativeError) != BLUELAVA_MODULE_STATUS_SUCCESS)
        {
            dlclose(handle);
            handle = null;
            error = cString(nativeError.message).length != 0
                ? cString(nativeError.message) : "native entry point failed";
            return false;
        }
        if (info.structure_size != bluelava_module_entry_info.sizeof ||
            info.abi_version != BLUELAVA_NATIVE_ABI_VERSION ||
            info.descriptor is null || info.lifecycle is null)
        {
            dlclose(handle);
            handle = null;
            error = "incompatible ABI or invalid module descriptor";
            return false;
        }
        if (info.descriptor.structure_size != bluelava_module_descriptor.sizeof ||
            info.lifecycle.structure_size != bluelava_module_lifecycle.sizeof ||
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
        if (referenceCount > 0)
        {
            --referenceCount;
            return false;
        }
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
    const(bluelava_module_descriptor)* moduleDescriptor() { return descriptor; }
}

unittest
{
    NativeLibrary missing = new NativeLibrary("bazel-bin/native-module-that-does-not-exist.so");
    string missingError;
    assert(!missing.load(missingError));
    assert(missingError.length != 0);

    string nativePath = "native_module_test.so";
    const(char)* testSrcdir = getenv("TEST_SRCDIR");
    const(char)* testWorkspace = getenv("TEST_WORKSPACE");
    if (testSrcdir !is null && testWorkspace !is null)
    {
        import core.stdc.string : strlen;
        string srcdir = testSrcdir[0 .. strlen(testSrcdir)].idup;
        string workspace = testWorkspace[0 .. strlen(testWorkspace)].idup;
        nativePath = srcdir ~ "/" ~ workspace ~ "/native_module_test.so";
    }

    NativeLibrary native = new NativeLibrary(nativePath);
    string loadError;
    if (!native.load(loadError))
    {
        native = new NativeLibrary("bazel-bin/native_module_test.so");
        assert(native.load(loadError), loadError);
    }
    assert(native.moduleDescriptor() !is null);
    assert(native.moduleDescriptor().structure_size == bluelava_module_descriptor.sizeof);

    native.retain();
    string unloadError;
    assert(!native.release(unloadError));
    assert(native.isLoaded());
    assert(native.release(unloadError));
    assert(!native.isLoaded());
}
