// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.native_modules;

public import bluelava_bindings;
public import bluelava.core.native_host : NativeModuleAdapter;
public import bluelava.core.trust : ExecutionTrustPolicy, NativeModuleCandidate, NativeModuleDenial,
    NativeModuleSource;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry : ModuleRegistry;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceProvider;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : fromCString;
import std.format : format;
import std.string : toStringz;

version (Windows)
{
    import core.sys.windows.windows : HMODULE, LoadLibraryExW, FreeLibrary, GetProcAddress, GetLastError;
    import std.file : exists, mkdirRecurse, remove, rmdir, tempDir, write;
    import std.path : absolutePath, buildPath, dirName;
    import std.utf : toUTF16z;
    import std.uuid : randomUUID;

    private enum uint searchDllLoadDir = 0x00000100;
    private enum uint searchDefaultDirs = 0x00001000;

    private void* moduleSymbol(void* handle, const(char)* name)
    {
        return cast(void*) GetProcAddress(cast(HMODULE) handle, name);
    }

    private bool closeModule(void* handle)
    {
        return FreeLibrary(cast(HMODULE) handle) != 0;
    }
}
else
{
    private alias moduleSymbol = dlsym;

    private bool closeModule(void* handle)
    {
        return dlclose(handle) == 0;
    }
}

version (Posix) extern(C)
{
    enum RTLD_NOW = 2;
    void* dlopen(const(char)* filename, int flags);
    void* dlsym(void* handle, const(char)* name);
    int dlclose(void* handle);
    const(char)* dlerror();

    version (linux)
    {
        enum uint MFD_CLOEXEC = 1u;
        int memfd_create(const(char)* name, uint flags);
        ptrdiff_t write(int fd, const(void)* buf, size_t count);
        int close(int fd);
    }
}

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

extern(C)
{
    alias NativeEntry = bluelava_module_status function(bluelava_module_entry_info* out_info,
        bluelava_module_error* error);
}

private string[] copyNativeStringArray(const(char*)* items, size_t count)
{
    string[] result;
    if (items is null || count == 0)
    {
        return result;
    }
    foreach (index; 0 .. count)
    {
        const(char)* raw = items[index];
        if (raw !is null)
        {
            result ~= fromCString(raw);
        }
    }
    return result;
}

private ModuleExecutionEnvironment[] decodeEnvironmentMask(uint mask)
{
    ModuleExecutionEnvironment[] environments;
    if ((mask & BLUELAVA_MODULE_ENV_CLIENT) != 0)
    {
        environments ~= ModuleExecutionEnvironment.client;
    }
    if ((mask & BLUELAVA_MODULE_ENV_SERVER) != 0)
    {
        environments ~= ModuleExecutionEnvironment.server;
    }
    if ((mask & BLUELAVA_MODULE_ENV_HEADLESS) != 0)
    {
        environments ~= ModuleExecutionEnvironment.headless;
    }
    if ((mask & BLUELAVA_MODULE_ENV_DESIGNER) != 0)
    {
        environments ~= ModuleExecutionEnvironment.designer;
    }
    if ((mask & BLUELAVA_MODULE_ENV_SHARED) != 0)
    {
        environments ~= ModuleExecutionEnvironment.sharedEnvironment;
    }
    return environments;
}

final class NativeLibrary
{
    private void* handle;
    package uint referenceCount;
    private string path;
    private string extractedPath;
    package bluelava_module_entry_info nativeEntry;
    private const(bluelava_module_descriptor)* descriptor;

    this(string libraryPath = null)
    {
        path = libraryPath;
    }

    private bool validateLoadedHandle(void* loadedHandle, out string error)
    {
        const(char)[] entryName = "bluelava_module_entry\0";
        void* symbol = moduleSymbol(loadedHandle, entryName.ptr);
        if (symbol is null)
        {
            closeModule(loadedHandle);
            error = "missing bluelava_module_entry";
            return false;
        }

        NativeEntry entry = cast(NativeEntry) symbol;
        bluelava_module_error nativeError;
        bluelava_module_entry_info info;
        info.structure_size = bluelava_module_entry_info.sizeof;
        if (entry(&info, &nativeError) != BLUELAVA_MODULE_STATUS_SUCCESS)
        {
            closeModule(loadedHandle);
            string msg = fromCString(nativeError.message);
            error = msg.length != 0 ? msg : "native entry point failed";
            return false;
        }
        if (info.structure_size != bluelava_module_entry_info.sizeof ||
            info.abi_version != BLUELAVA_NATIVE_ABI_VERSION ||
            info.descriptor is null || info.lifecycle is null)
        {
            closeModule(loadedHandle);
            error = "incompatible ABI or invalid module descriptor";
            return false;
        }
        if (info.descriptor.structure_size != bluelava_module_descriptor.sizeof ||
            info.lifecycle.structure_size != bluelava_module_lifecycle.sizeof ||
            info.lifecycle.create is null || info.lifecycle.initialize is null ||
            info.lifecycle.start is null || info.lifecycle.execute is null ||
            info.lifecycle.shutdown is null || info.lifecycle.destroy is null)
        {
            closeModule(loadedHandle);
            error = "invalid native module descriptor or lifecycle table";
            return false;
        }
        if (info.domain_lifecycle !is null &&
            info.domain_lifecycle.structure_size != bluelava_module_domain_lifecycle.sizeof)
        {
            closeModule(loadedHandle);
            error = "invalid native module domain lifecycle table";
            return false;
        }

        handle = loadedHandle;
        descriptor = info.descriptor;
        nativeEntry = info;
        return true;
    }

    bool load(out string error)
    {
        if (handle !is null)
        {
            error = "library is already loaded";
            return false;
        }
        version (Windows)
        {
            void* loadedHandle = LoadLibraryExW(absolutePath(path).toUTF16z, null,
                searchDllLoadDir | searchDefaultDirs);
            if (loadedHandle is null)
            {
                error = format("LoadLibraryExW failed for %s (Windows error %s)", path, GetLastError());
                return false;
            }
        }
        else
        {
            const(char)[] terminated = path ~ '\0';
            void* loadedHandle = dlopen(terminated.ptr, RTLD_NOW);
            if (loadedHandle is null)
            {
                const(char)* failure = dlerror();
                error = failure is null ? "dlopen failed" : fromCString(failure);
                return false;
            }
        }
        return validateLoadedHandle(loadedHandle, error);
    }

    bool loadFromBytes(const(ubyte)[] binary, string logicalName, out string error)
    {
        if (handle !is null)
        {
            error = "library is already loaded";
            return false;
        }
        if (binary.length == 0)
        {
            error = "native module binary cannot be empty";
            return false;
        }
        version (Windows)
        {
            string directory = buildPath(tempDir(), "bluelava-module-" ~ randomUUID().toString());
            extractedPath = buildPath(directory, "module.dll");
            try
            {
                mkdirRecurse(directory);
                write(extractedPath, binary);
            }
            catch (Exception failure)
            {
                error = "failed writing native module binary: " ~ failure.msg;
                discardExtracted();
                return false;
            }

            void* loadedHandle = LoadLibraryExW(absolutePath(extractedPath).toUTF16z, null,
                searchDllLoadDir | searchDefaultDirs);
            if (loadedHandle is null)
            {
                error = format("LoadLibraryExW failed for stored module %s (Windows error %s)",
                    logicalName, GetLastError());
                discardExtracted();
                return false;
            }
            path = logicalName;
            if (!validateLoadedHandle(loadedHandle, error))
            {
                discardExtracted();
                return false;
            }
            return true;
        }
        else version (linux)
        {
            string label = logicalName.length != 0 ? logicalName : "bluelava_module";
            int fd = memfd_create(toStringz(label), MFD_CLOEXEC);
            if (fd < 0)
            {
                error = "memfd_create failed";
                return false;
            }
            scope (exit) close(fd);

            size_t writtenTotal = 0;
            while (writtenTotal < binary.length)
            {
                ptrdiff_t written = write(fd, binary.ptr + writtenTotal,
                    binary.length - writtenTotal);
                if (written <= 0)
                {
                    error = "failed writing native module binary to memory descriptor";
                    return false;
                }
                writtenTotal += cast(size_t) written;
            }

            string fdPath = format("/proc/self/fd/%s", fd);
            void* loadedHandle = dlopen(toStringz(fdPath), RTLD_NOW);
            if (loadedHandle is null)
            {
                const(char)* failure = dlerror();
                error = failure is null
                    ? "dlopen from memory descriptor failed"
                    : fromCString(failure);
                return false;
            }
            path = logicalName;
            return validateLoadedHandle(loadedHandle, error);
        }
        else
        {
            error = "in-memory native module loading is not supported on this platform";
            return false;
        }
    }

    ModuleDescriptor toModuleDescriptor(ModuleRegistry modules,
        TypeRegistry types = null, bool unloadOnDestroy = false)
    {
        ModuleDescriptor result;
        if (descriptor is null)
        {
            return result;
        }
        result.identifier = fromCString(descriptor.identifier);
        result.displayName = fromCString(descriptor.display_name);
        result.description = fromCString(descriptor.description);
        auto nativeVer = __traits(getMember, *descriptor, "version");
        result.semanticVersion = ModuleVersion(nativeVer.major,
            nativeVer.minor, nativeVer.patch);
        result.engineCompatibility = ModuleEngineCompatibility(
            ModuleVersion(descriptor.engine_minimum.major,
                descriptor.engine_minimum.minor,
                descriptor.engine_minimum.patch),
            ModuleVersion(descriptor.engine_maximum.major,
                descriptor.engine_maximum.minor,
                descriptor.engine_maximum.patch));
        result.requiredDependencies = copyNativeStringArray(
            cast(const(char*)*) descriptor.required_dependencies,
            descriptor.required_dependency_count);
        result.optionalDependencies = copyNativeStringArray(
            cast(const(char*)*) descriptor.optional_dependencies,
            descriptor.optional_dependency_count);
        result.providedCapabilities = copyNativeStringArray(
            cast(const(char*)*) descriptor.provided_capabilities,
            descriptor.provided_capability_count);
        result.executionEnvironments = decodeEnvironmentMask(
            descriptor.execution_environment_mask);
        NativeLibrary self = this;
        result.instanceFactory = () => NativeModuleAdapter.create(
            self, modules, types, unloadOnDestroy);
        return result;
    }

    ModuleRegistrationStatus registerWith(ModuleRegistry modules,
        TypeRegistry types = null, bool unloadOnDestroy = false)
    {
        if (modules is null || !isLoaded() || descriptor is null)
        {
            return ModuleRegistrationStatus.invalidDescriptor;
        }
        return modules.registerDescriptor(
            toModuleDescriptor(modules, types, unloadOnDestroy));
    }

    void retain() { ++referenceCount; }

    bool release(out string error)
    {
        if (referenceCount > 0)
        {
            --referenceCount;
            return false;
        }
        if (handle is null)
        {
            return true;
        }
        if (!closeModule(handle))
        {
            version (Windows)
            {
                error = format("FreeLibrary failed (Windows error %s)", GetLastError());
            }
            else
            {
                const(char)* failure = dlerror();
                error = failure is null ? "dlclose failed" : fromCString(failure);
            }
            return false;
        }
        handle = null;
        descriptor = null;
        discardExtracted();
        return true;
    }

    private void discardExtracted()
    {
        version (Windows)
        {
            if (extractedPath.length == 0)
            {
                return;
            }
            try
            {
                if (exists(extractedPath))
                {
                    remove(extractedPath);
                }
                string directory = dirName(extractedPath);
                if (exists(directory))
                {
                    rmdir(directory);
                }
            }
            catch (Exception)
            {
            }
            extractedPath = null;
        }
    }

    bool isLoaded() const { return handle !is null; }
    const(bluelava_module_descriptor)* moduleDescriptor() const { return descriptor; }
}

/// Discovers native modules stored in any ResourceProvider and loads those a trust policy permits.
final class ResourceModuleDiscovery : ModuleDiscovery
{
    private ResourceProvider provider;
    private ResourceId[] moduleResources;
    private ModuleRegistry modules;
    private TypeRegistry types;
    private NativeModuleSource moduleSource;
    private string moduleOrigin;
    private ExecutionTrustPolicy trustPolicy;
    private NativeLibrary[] loadedLibraries;
    private NativeModuleDenial[] deniedCandidates;

    this(ResourceProvider resourceProvider, ResourceId[] identifiers,
        ModuleRegistry moduleRegistry, TypeRegistry typeRegistry,
        NativeModuleSource source, string origin, ExecutionTrustPolicy policy)
    {
        provider = resourceProvider;
        moduleResources = identifiers.dup;
        modules = moduleRegistry;
        types = typeRegistry;
        moduleSource = source;
        moduleOrigin = origin;
        trustPolicy = policy;
    }

    ModuleDescriptor[] discoverDescriptors()
    {
        ModuleDescriptor[] result;
        deniedCandidates = null;
        if (provider is null || modules is null)
        {
            return result;
        }
        foreach (resId; moduleResources)
        {
            NativeModuleCandidate candidate = NativeModuleCandidate(moduleSource, moduleOrigin, resId.value);
            string reason;
            if (!trustPolicy.permitsNativeModule(candidate, reason))
            {
                deniedCandidates ~= NativeModuleDenial(candidate, reason);
                continue;
            }
            OwnedResource owned = provider.retrieve(resId);
            scope (exit) provider.release(resId);
            if (owned.bytes.length == 0)
            {
                return null;
            }
            NativeLibrary library = new NativeLibrary();
            string loadError;
            if (!library.loadFromBytes(owned.bytes, resId.value, loadError))
            {
                return null;
            }
            loadedLibraries ~= library;
            result ~= library.toModuleDescriptor(modules, types, true);
        }
        return result;
    }

    NativeLibrary[] libraries() { return loadedLibraries; }

    /// Candidates the trust policy did not permit during the last `discoverDescriptors` call.
    const(NativeModuleDenial)[] denials() const { return deniedCandidates; }
}
