// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.resource_cache_test;

import bluelava.core.prefab_model : Prefab, PrefabEntityTemplate, PrefabProvider;
import bluelava.core.resource;
import bluelava.core.resource_cache;
import bluelava.core.context : EngineContext;
import bluelava.sulfur.native;
import std.algorithm.searching : startsWith;

private final class MemoryResourceProvider : ResourceProvider
{
    immutable(ubyte)[][string] stored;
    string[][string] dependencies;
    size_t retrievals;

    bool exists(ResourceId identifier) { return (identifier.value in stored) !is null; }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata meta;
        meta.identifier = identifier;
        if (auto deps = identifier.value in dependencies)
        {
            meta.dependencies = *deps;
        }
        return meta;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        ++retrievals;
        OwnedResource owned;
        owned.identifier = identifier;
        if (auto found = identifier.value in stored)
        {
            owned.bytes = *found;
        }
        return owned;
    }

    void release(ResourceId identifier) {}
    void destroy() {}
}

private final class MemoryPrefabSource : PrefabProvider
{
    Prefab[string] stored;
    size_t loads;

    bool prefabExists(string identifier) { return (identifier in stored) !is null; }

    bool loadPrefab(string identifier, out Prefab prefab, out string error)
    {
        ++loads;
        if (auto found = identifier in stored)
        {
            prefab = *found;
            return true;
        }
        error = "no stored prefab named '" ~ identifier ~ "'";
        return false;
    }
}

/// Counts decoded objects so tests can check deterministic destruction.
private final class LengthLoader : ResourceLoader
{
    size_t live;

    sulfur_status load(ref ResourceLoadContext context, string identifier,
        out void* object, out size_t residentBytes)
    {
        ResourceHandle source;
        sulfur_status st = context.acquireBytes(identifier, source);
        if (st != SULFUR_STATUS_SUCCESS) { return st; }
        st = context.dependOn(source);
        if (st != SULFUR_STATUS_SUCCESS) { return st; }
        auto length = new size_t;
        *length = source.bytes().length;
        ++live;
        object = length;
        residentBytes = size_t.sizeof;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status destroy(void* object)
    {
        --live;
        return SULFUR_STATUS_SUCCESS;
    }
}

private ResourceCache makeCache(out MemoryResourceProvider provider)
{
    provider = new MemoryResourceProvider();
    provider.stored["scene.x3d"] = cast(immutable(ubyte)[]) "scene";
    provider.stored["texture.png"] = cast(immutable(ubyte)[]) "texture";
    provider.dependencies["scene.x3d"] = ["mem://texture.png"];
    auto registry = new ResourceProviderRegistry();
    bool added = registry.add("mem", provider);
    assert(added);
    ResourceCache cache;
    sulfur_status created = ResourceCache.create(registry, 0, cache);
    assert(created == SULFUR_STATUS_SUCCESS);
    return cache;
}

// Stored bytes are shared, counted and released deterministically.
unittest
{
    MemoryResourceProvider provider;
    ResourceCache cache = makeCache(provider);

    ResourceHandle first;
    assert(cache.acquireBytes("mem://texture.png", first) == SULFUR_STATUS_SUCCESS);
    assert(first.bytes() == cast(const(ubyte)[]) "texture");
    ResourceHandle second;
    assert(cache.acquireBytes("mem://texture.png", second) == SULFUR_STATUS_SUCCESS);
    assert(second.object() is first.object());
    assert(provider.retrievals == 1);

    ResourceHandle missing;
    assert(cache.acquireBytes("mem://absent.png", missing) != SULFUR_STATUS_SUCCESS);
    assert(!missing.isValid());

    // Held references keep the cache from being destroyed.
    assert(cache.destroy() == SULFUR_STATUS_RESOURCE_BUSY);
    first.release();
    second.release();
    assert(cache.destroy() == SULFUR_STATUS_SUCCESS);
}

// Dependencies from provider metadata drive invalidation of dependents.
unittest
{
    MemoryResourceProvider provider;
    ResourceCache cache = makeCache(provider);
    auto loader = new LengthLoader();
    uint lengthClass;
    assert(cache.registerClass("length", loader, lengthClass) == SULFUR_STATUS_SUCCESS);
    uint duplicate;
    assert(cache.registerClass("length", loader, duplicate) == SULFUR_STATUS_INVALID_ARGUMENT);

    ResourceHandle decoded;
    assert(cache.acquire(lengthClass, "mem://scene.x3d", decoded) == SULFUR_STATUS_SUCCESS);
    assert(*cast(size_t*) decoded.object() == 5);
    assert(loader.live == 1);
    ulong firstVersion = decoded.resourceVersion();

    // Changing the texture invalidates scene bytes (metadata edge) and the decoded scene (loader edge).
    provider.stored["scene.x3d"] = cast(immutable(ubyte)[]) "scene-v2";
    assert(cache.invalidate("mem://texture.png") == SULFUR_STATUS_SUCCESS);
    assert(*cast(size_t*) decoded.object() == 5);

    ResourceHandle reloaded;
    assert(cache.acquire(lengthClass, "mem://scene.x3d", reloaded) == SULFUR_STATUS_SUCCESS);
    assert(reloaded.resourceVersion() > firstVersion);
    assert(*cast(size_t*) reloaded.object() == 8);

    decoded.release();
    reloaded.release();
    assert(cache.collect() == SULFUR_STATUS_SUCCESS);
    assert(cache.destroy() == SULFUR_STATUS_SUCCESS);
    assert(loader.live == 0);
}

// ResourceScope releases everything it holds at once.
unittest
{
    MemoryResourceProvider provider;
    ResourceCache cache = makeCache(provider);
    auto level = new ResourceScope();
    ResourceHandle texture;
    assert(cache.acquireBytes("mem://texture.png", texture) == SULFUR_STATUS_SUCCESS);
    level.hold(texture);
    texture.release();
    assert(level.count() == 1);
    assert(cache.destroy() == SULFUR_STATUS_RESOURCE_BUSY);
    level.releaseAll();
    assert(cache.destroy() == SULFUR_STATUS_SUCCESS);
}

// Prefab definitions are cached once and reloaded only after invalidation.
unittest
{
    MemoryResourceProvider provider;
    ResourceCache cache = makeCache(provider);
    auto source = new MemoryPrefabSource();
    PrefabEntityTemplate root;
    root.localId = "root";
    Prefab prefab;
    prefab.identifier = "bluelava.test.cache.crate";
    prefab.entities = [root];
    source.stored[prefab.identifier] = prefab;

    CachedPrefabProvider cached;
    assert(CachedPrefabProvider.create(cache, source, cached) == SULFUR_STATUS_SUCCESS);
    Prefab loaded;
    string error;
    assert(cached.loadPrefab(prefab.identifier, loaded, error));
    assert(cached.loadPrefab(prefab.identifier, loaded, error));
    assert(source.loads == 1);
    assert(loaded.entities.length == 1);

    assert(cache.invalidate(prefab.identifier) == SULFUR_STATUS_SUCCESS);
    assert(cached.loadPrefab(prefab.identifier, loaded, error));
    assert(source.loads == 2);
    // The source provider's error reaches the caller through the cache, and so does the reason a
    // stored definition is invalid.
    assert(!cached.loadPrefab("bluelava.test.cache.absent", loaded, error));
    assert(error == "no stored prefab named 'bluelava.test.cache.absent'", error);
    Prefab empty;
    empty.identifier = "bluelava.test.cache.empty";
    source.stored[empty.identifier] = empty;
    assert(!cached.loadPrefab(empty.identifier, loaded, error));
    assert(error.startsWith("the stored definition is invalid"), error);
    assert(cache.destroy() == SULFUR_STATUS_SUCCESS);
}

// Each EngineContext owns one cache over its own providers and destroys it before them.
unittest
{
    EngineContext context = EngineContext.create();
    assert(context !is null);
    assert(context.resourceCache() !is null);
    auto provider = new MemoryResourceProvider();
    provider.stored["level.bin"] = cast(immutable(ubyte)[]) "level";
    bool added = context.resources().add("mem", provider);
    assert(added);

    ResourceHandle handle;
    assert(context.resourceCache().acquireBytes("mem://level.bin", handle) == SULFUR_STATUS_SUCCESS);
    assert(handle.bytes() == cast(const(ubyte)[]) "level");
    ResourceHandle again;
    assert(context.resourceCache().acquireBytes("mem://level.bin", again) == SULFUR_STATUS_SUCCESS);
    assert(provider.retrievals == 1);
    handle.release();
    again.release();

    EngineContext other = EngineContext.create();
    assert(other.resourceCache() !is context.resourceCache());
    ResourceHandle missing;
    assert(other.resourceCache().acquireBytes("mem://level.bin", missing) != SULFUR_STATUS_SUCCESS);
    other.destroy();

    context.destroy();
    assert(context.resourceCacheTeardownStatus() == SULFUR_STATUS_SUCCESS);
    assert(context.resourceCache() is null);
}
