// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.resource_cache;

import bluelava.core.prefab_model : clonePrefab, Prefab, PrefabProvider, validatePrefabStructure,
    PrefabStatus;
import bluelava.core.resource : resourceDependencies, ResourceProviderRegistry;
import bluelava.sulfur.native;
import core.memory : GC;
import core.stdc.stdlib : free, malloc;
import core.stdc.string : strlen;
import std.conv : to;
import std.string : fromStringz, toStringz;

/// Counted reference to one cached resource. Copies retain, destruction releases.
/// Release handles on the cache's owner thread; do not leave them to GC finalization.
struct ResourceHandle
{
    private sulfur_cache_entry* entry;
    private bool holdsBytes;

    this(ref return scope ResourceHandle other)
    {
        entry = other.entry;
        holdsBytes = other.holdsBytes;
        if (entry !is null)
        {
            sulfur_cache_retain(entry);
        }
    }

    ~this()
    {
        release();
    }

    /// Drops this reference. The cache frees the object once no references remain.
    void release()
    {
        if (entry !is null)
        {
            sulfur_cache_release(entry);
            entry = null;
        }
    }

    bool isValid() const { return entry !is null; }

    sulfur_status dependOn(ref const ResourceHandle dependency)
    {
        if (entry is null || dependency.entry is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return sulfur_cache_add_dependency(entry, cast(sulfur_cache_entry*) dependency.entry);
    }

    /// Borrowed object produced by the resource class's loader; valid while this handle is held.
    void* object() const
    {
        return entry is null ? null : sulfur_cache_entry_object(cast(sulfur_cache_entry*) entry);
    }

    /// Increases each time the resource is reloaded after invalidation.
    ulong resourceVersion() const
    {
        return entry is null ? 0 : sulfur_cache_entry_version(cast(sulfur_cache_entry*) entry);
    }

    /// Borrowed bytes of a handle returned by ResourceCache.acquireBytes.
    const(ubyte)[] bytes() const
    {
        if (!holdsBytes || entry is null)
        {
            return null;
        }
        auto resource = cast(const(sulfur_asset_resource)*) sulfur_cache_entry_object(cast(sulfur_cache_entry*) entry);
        return resource is null || resource.data is null
            ? null : (cast(const(ubyte)*) resource.data)[0 .. resource.size];
    }
}

/// Loader-side access to the cache while one entry is loading.
struct ResourceLoadContext
{
    private ResourceCache owner;
    private sulfur_cache_entry* loading;

    /// Acquires the stored bytes of another resource, typically the loading resource's own source.
    sulfur_status acquireBytes(string identifier, out ResourceHandle handle)
    {
        return owner.acquireBytes(identifier, handle);
    }

    /// Acquires another resource of any registered class.
    sulfur_status acquire(uint classId, string identifier, out ResourceHandle handle)
    {
        return owner.acquire(classId, identifier, handle);
    }

    /// Records that the loading resource depends on `dependency`: invalidating the dependency
    /// invalidates the loading resource, and the dependency stays alive while it is cached.
    sulfur_status dependOn(ref const ResourceHandle dependency)
    {
        if (dependency.entry is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return sulfur_cache_add_dependency(loading, cast(sulfur_cache_entry*) dependency.entry);
    }
}

/// Produces and frees the objects of one resource class (decoded images, scenes, definitions).
/// Implementations must not throw across the cache; return a status instead.
interface ResourceLoader
{
    sulfur_status load(ref ResourceLoadContext context, string identifier,
        out void* object, out size_t residentBytes);

    /// May return SULFUR_STATUS_RESOURCE_BUSY; the cache retries during collect().
    sulfur_status destroy(void* object);
}

private final class ResourceClassBinding
{
    ResourceCache owner;
    ResourceLoader loader;
    uint classId;
}

/// Engine-context-scoped game resource cache. Counting, dependency tracking, invalidation,
/// budgets and deferred release are Sulfur's `sulfur_cache`; this class maps Blue Lava
/// resource identifiers and providers onto it. Single host caller at a time.
final class ResourceCache
{
    private sulfur_cache* nativeCache;
    private ResourceProviderRegistry providers;
    private ResourceClassBinding bytesBinding;
    private ResourceClassBinding[string] bindingsByName;
    private uint[] classIds;
    private bool destroyed;

    private this() {}

    /// Creates a cache reading stored bytes through `resourceProviders`.
    /// `budgetBytes` bounds unreferenced resident resources; 0 means unlimited.
    static sulfur_status create(ResourceProviderRegistry resourceProviders, size_t budgetBytes,
        out ResourceCache cache)
    {
        if (resourceProviders is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        auto created = new ResourceCache();
        created.providers = resourceProviders;
        sulfur_cache_description desc;
        desc.budget_bytes = budgetBytes;
        sulfur_status st = sulfur_cache_create(&desc, &created.nativeCache);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            return st;
        }

        created.bytesBinding = new ResourceClassBinding();
        created.bytesBinding.owner = created;
        sulfur_cache_class bytesClass;
        bytesClass.name = "bytes";
        bytesClass.load = &loadStoredBytes;
        bytesClass.destroy = &destroyStoredBytes;
        bytesClass.user = cast(void*) created.bytesBinding;
        st = sulfur_cache_register_class(created.nativeCache, &bytesClass, &created.bytesBinding.classId);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            sulfur_cache_destroy(created.nativeCache);
            return st;
        }
        created.classIds ~= created.bytesBinding.classId;
        cache = created;
        return SULFUR_STATUS_SUCCESS;
    }

    /// Registers a resource class. Names are unique per cache.
    sulfur_status registerClass(string name, ResourceLoader loader, out uint classId)
    {
        if (destroyed)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (name.length == 0 || name == "bytes" || loader is null || (name in bindingsByName) !is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        auto binding = new ResourceClassBinding();
        binding.owner = this;
        binding.loader = loader;
        sulfur_cache_class nativeClass;
        nativeClass.name = name.toStringz;
        nativeClass.load = &loadWithLoader;
        nativeClass.destroy = &destroyWithLoader;
        nativeClass.user = cast(void*) binding;
        sulfur_status st = sulfur_cache_register_class(nativeCache, &nativeClass, &binding.classId);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            return st;
        }
        bindingsByName[name] = binding;
        classIds ~= binding.classId;
        classId = binding.classId;
        return SULFUR_STATUS_SUCCESS;
    }

    /// Looks up a registered class by name.
    bool classIdentifier(string name, out uint classId) const
    {
        if (auto binding = name in bindingsByName)
        {
            classId = (*binding).classId;
            return true;
        }
        return false;
    }

    /// Acquires the stored bytes of a resource, loading them through the provider on first use.
    sulfur_status acquireBytes(string identifier, out ResourceHandle handle)
    {
        sulfur_status st = acquireEntry(bytesBinding.classId, identifier, handle);
        if (st == SULFUR_STATUS_SUCCESS)
        {
            handle.holdsBytes = true;
        }
        return st;
    }

    /// Acquires a resource of a registered class.
    sulfur_status acquire(uint classId, string identifier, out ResourceHandle handle)
    {
        if (classId == bytesBinding.classId)
        {
            return acquireBytes(identifier, handle);
        }
        return acquireEntry(classId, identifier, handle);
    }

    /// Marks the resource stale in every class, together with everything that depends on it.
    /// Holders keep their current object; the next acquire reloads.
    sulfur_status invalidate(string identifier)
    {
        if (destroyed || identifier.length == 0)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        const(char)* key = identifier.toStringz;
        foreach (classId; classIds)
        {
            sulfur_status st = sulfur_cache_invalidate(nativeCache, classId, key);
            if (st != SULFUR_STATUS_SUCCESS)
            {
                return st;
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Retries deferred destruction and evicts unreferenced resources over budget. Call once per frame.
    sulfur_status collect()
    {
        return destroyed ? SULFUR_STATUS_INVALID_ARGUMENT : sulfur_cache_collect(nativeCache);
    }

    sulfur_status stats(out sulfur_cache_stats result) const
    {
        return destroyed ? SULFUR_STATUS_INVALID_ARGUMENT : sulfur_cache_get_stats(cast(sulfur_cache*) nativeCache, &result);
    }

    /// Destroys every cached resource. Returns SULFUR_STATUS_RESOURCE_BUSY, and keeps the cache
    /// usable, while handles are still held or destruction is still pending.
    sulfur_status destroy()
    {
        if (destroyed)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        sulfur_status st = sulfur_cache_destroy(nativeCache);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            return st;
        }
        nativeCache = null;
        destroyed = true;
        bindingsByName = null;
        classIds = null;
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status acquireEntry(uint classId, string identifier, out ResourceHandle handle)
    {
        if (destroyed || identifier.length == 0)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        sulfur_cache_entry* entry;
        sulfur_status st = sulfur_cache_acquire(nativeCache, classId, identifier.toStringz, &entry);
        if (st == SULFUR_STATUS_SUCCESS)
        {
            handle.entry = entry;
        }
        return st;
    }
}

extern(C) private sulfur_status loadStoredBytes(void* user, sulfur_cache* cache,
    sulfur_cache_entry* entry, const(char)* key, void** object, size_t* residentBytes)
{
    if (user is null || key is null || object is null || residentBytes is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    auto binding = cast(ResourceClassBinding) user;
    auto resource = cast(sulfur_asset_resource*) malloc(sulfur_asset_resource.sizeof);
    if (resource is null)
    {
        return SULFUR_STATUS_ALLOCATION_FAILED;
    }
    *resource = sulfur_asset_resource.init;
    try
    {
        string identifier = key[0 .. strlen(key)].idup;
        string location = binding.owner.providers.nativeLocation(identifier);
        sulfur_status st = location is null ? SULFUR_STATUS_UNSUPPORTED
            : sulfur_asset_load(location.toStringz, size_t.max, resource);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            free(resource);
            return st;
        }

        // Stored dependency metadata (for example Wardrobe resource relationships) becomes cache edges.
        string[] dependencies;
        resourceDependencies(binding.owner.providers, identifier, dependencies);
        foreach (dependency; dependencies)
        {
            sulfur_cache_entry* dependencyEntry;
            st = sulfur_cache_acquire(cache, binding.classId, dependency.toStringz, &dependencyEntry);
            if (st == SULFUR_STATUS_SUCCESS)
            {
                st = sulfur_cache_add_dependency(entry, dependencyEntry);
                sulfur_cache_release(dependencyEntry);
            }
            if (st != SULFUR_STATUS_SUCCESS)
            {
                sulfur_asset_resource_release(resource);
                free(resource);
                return st;
            }
        }

        *object = resource;
        *residentBytes = resource.size;
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        sulfur_asset_resource_release(resource);
        free(resource);
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
}

extern(C) private sulfur_status destroyStoredBytes(void* user, void* object)
{
    auto resource = cast(sulfur_asset_resource*) object;
    if (resource !is null)
    {
        sulfur_asset_resource_release(resource);
        free(resource);
    }
    return SULFUR_STATUS_SUCCESS;
}

extern(C) private sulfur_status loadWithLoader(void* user, sulfur_cache* cache,
    sulfur_cache_entry* entry, const(char)* key, void** object, size_t* residentBytes)
{
    if (user is null || key is null || object is null || residentBytes is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    auto binding = cast(ResourceClassBinding) user;
    try
    {
        auto context = ResourceLoadContext(binding.owner, entry);
        void* loaded;
        size_t loadedBytes;
        sulfur_status st = binding.loader.load(context, key[0 .. strlen(key)].idup, loaded, loadedBytes);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            return st;
        }
        *object = loaded;
        *residentBytes = loadedBytes;
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
}

extern(C) private sulfur_status destroyWithLoader(void* user, void* object)
{
    if (user is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        return (cast(ResourceClassBinding) user).loader.destroy(object);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
}

/// Resource class holding validated Prefab definitions loaded from a PrefabProvider.
final class PrefabResourceLoader : ResourceLoader
{
    private PrefabProvider provider;
    private string[string] failures;

    this(PrefabProvider prefabProvider) { provider = prefabProvider; }

    /// Removes and returns why the last load of `identifier` failed, or null.
    string takeFailure(string identifier)
    {
        synchronized (this)
        {
            string* failure = identifier in failures;
            string result = failure is null ? null : *failure;
            failures.remove(identifier);
            return result;
        }
    }

    private void recordFailure(string identifier, string failure)
    {
        synchronized (this)
        {
            failures[identifier] = failure;
        }
    }

    sulfur_status load(ref ResourceLoadContext context, string identifier,
        out void* object, out size_t residentBytes)
    {
        Prefab loaded;
        string error;
        if (provider is null || !provider.loadPrefab(identifier, loaded, error))
        {
            recordFailure(identifier, provider is null ? "no prefab provider" : error);
            return SULFUR_STATUS_UNSUPPORTED;
        }
        string failedSubject;
        PrefabStatus valid = validatePrefabStructure(loaded, failedSubject);
        if (valid != PrefabStatus.success)
        {
            recordFailure(identifier, "the stored definition is invalid (" ~ valid.to!string ~
                " at '" ~ failedSubject ~ "')");
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        auto stored = new Prefab;
        *stored = clonePrefab(loaded);
        // The cache holds the pointer outside GC-visible memory.
        GC.addRoot(stored);
        object = stored;
        residentBytes = Prefab.sizeof;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status destroy(void* object)
    {
        if (object !is null)
        {
            GC.removeRoot(object);
        }
        return SULFUR_STATUS_SUCCESS;
    }
}

/// PrefabProvider that caches another provider's definitions in a ResourceCache, so
/// definitions are shared, invalidated by identifier, and evicted under the cache budget.
final class CachedPrefabProvider : PrefabProvider
{
    private ResourceCache cache;
    private PrefabProvider source;
    private PrefabResourceLoader loader;
    private uint prefabClassId;

    private this() {}

    static sulfur_status create(ResourceCache resourceCache, PrefabProvider sourceProvider,
        out CachedPrefabProvider provider)
    {
        if (resourceCache is null || sourceProvider is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        auto created = new CachedPrefabProvider();
        created.cache = resourceCache;
        created.source = sourceProvider;
        created.loader = new PrefabResourceLoader(sourceProvider);
        sulfur_status st = resourceCache.registerClass("prefab", created.loader,
            created.prefabClassId);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            return st;
        }
        provider = created;
        return SULFUR_STATUS_SUCCESS;
    }

    bool prefabExists(string identifier)
    {
        return source.prefabExists(identifier);
    }

    bool loadPrefab(string identifier, out Prefab prefab, out string error)
    {
        ResourceHandle handle;
        sulfur_status st = cache.acquire(prefabClassId, identifier, handle);
        if (st != SULFUR_STATUS_SUCCESS)
        {
            string failure = loader.takeFailure(identifier);
            error = failure.length != 0 ? failure : "the resource cache could not load the prefab '" ~
                identifier ~ "': " ~ fromStringz(sulfur_status_string(st)).idup;
            return false;
        }
        prefab = clonePrefab(*cast(const(Prefab)*) handle.object());
        return true;
    }
}

/// Holds resource references for one lifetime (a domain, level or preload set) and releases
/// them together.
final class ResourceScope
{
    private ResourceHandle[] held;

    void hold(ref ResourceHandle handle)
    {
        held ~= handle;
    }

    size_t count() const { return held.length; }

    /// Releases every held reference. Call before the scope is dropped.
    void releaseAll()
    {
        foreach (ref handle; held)
        {
            handle.release();
        }
        held = null;
    }
}
