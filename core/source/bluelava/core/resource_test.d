// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.resource_test;

import bluelava.core.resource;
import bluelava.sulfur.native;

unittest
{
    final class InMemoryResourceProvider : ResourceProvider
    {
        immutable(ubyte)[][string] entries;
        ulong releaseCount;
        bool destroyed;

        bool exists(ResourceId identifier)
        {
            return (identifier.value in entries) !is null;
        }

        ResourceMetadata metadata(ResourceId identifier)
        {
            ResourceMetadata info;
            info.identifier = identifier;
            if (exists(identifier))
            {
                info.typeName = "binary";
                info.mediaType = "application/octet-stream";
            }
            return info;
        }

        OwnedResource retrieve(ResourceId identifier)
        {
            OwnedResource owned;
            owned.identifier = identifier;
            owned.metadata = metadata(identifier);
            if (auto found = identifier.value in entries)
            {
                owned.bytes = *found;
            }
            return owned;
        }

        void release(ResourceId identifier)
        {
            ++releaseCount;
        }

        void destroy()
        {
            destroyed = true;
            entries.clear();
        }
    }

    ResourceProviderRegistry registry = new ResourceProviderRegistry();
    InMemoryResourceProvider provider = new InMemoryResourceProvider();
    assert(!registry.add("", provider));
    assert(!registry.add("asset", null));
    assert(registry.add("asset", provider));
    assert(!registry.add("asset", provider));
    assert(registry.get("asset") is provider);
    assert(registry.get("missing") is null);

    immutable float[3] vertices = [1.5f, -2.0f, 3.25f];
    immutable(ubyte)[] vertexBytes = (cast(immutable(ubyte)*) vertices.ptr)[0 .. vertices.sizeof].idup;
    immutable(ubyte)[] emptyBytes = (cast(immutable(ubyte)[]) "x")[0 .. 0];
    provider.entries["@asset:models/triangle.bin"] = vertexBytes;
    provider.entries["@asset:models/empty.bin"] = emptyBytes;

    import std.string : toStringz;

    // Sulfur reads the registry's resources through the scheme it registered.
    string triangle = registry.nativeLocation("@asset:models/triangle.bin");
    assert(triangle.length != 0);
    assert(registry.nativeLocation("asset://models/triangle.bin") != triangle);
    assert(registry.nativeLocation("@other:models/triangle.bin") is null);
    assert(registry.nativeLocation("@asset:../secret.bin") is null);

    sulfur_asset_resource direct;
    assert(sulfur_asset_load(triangle.toStringz, 64, &direct) == SULFUR_STATUS_SUCCESS);
    assert(direct.size == vertexBytes.length);
    assert((cast(const(float)*) direct.data)[0 .. 3] == vertices);
    assert(provider.releaseCount == 1);
    sulfur_asset_resource_release(&direct);
    assert(direct.data is null);

    sulfur_asset_resource tooSmall;
    assert(sulfur_asset_load(triangle.toStringz, 4, &tooSmall) != SULFUR_STATUS_SUCCESS);
    sulfur_asset_resource emptyResource;
    assert(sulfur_asset_load(registry.nativeLocation("@asset:models/empty.bin").toStringz, 64,
        &emptyResource) != SULFUR_STATUS_SUCCESS);

    // References inside a resource resolve relative to it, within its provider and drawer.
    string document = registry.nativeLocation("@asset:models/triangle.gltf");
    sulfur_asset_resource relative;
    sulfur_asset_location location;
    assert(sulfur_asset_resolve(document.toStringz, "triangle.bin", 64, null, &relative, &location) ==
        SULFUR_STATUS_SUCCESS);
    assert(relative.size == vertexBytes.length);
    sulfur_asset_resource_release(&relative);
    provider.entries["@asset:secret.bin"] = vertexBytes;
    provider.entries["@other:models/triangle.bin"] = vertexBytes;
    sulfur_asset_resource escaped;
    assert(sulfur_asset_resolve(document.toStringz, "../secret.bin", 64, null, &escaped, &location) !=
        SULFUR_STATUS_SUCCESS);
    assert(sulfur_asset_resolve(document.toStringz, "/@other:models/triangle.bin", 64, null, &escaped,
        &location) != SULFUR_STATUS_SUCCESS);

    import std.string : fromStringz;
    provider.entries["@scene:Textures/map.png"] = vertexBytes;
    string scene = registry.nativeLocation("asset://@scene:hero.glb");
    assert(sulfur_asset_resolve(scene.toStringz, "Textures/map.png", 64, null, &relative, &location) ==
        SULFUR_STATUS_SUCCESS);
    string authority;
    assert(registry.identityOfNativeLocation(location.effective.fromStringz, authority) ==
        "asset://@scene:Textures/map.png");
    sulfur_asset_resource_release(&relative);
    assert(sulfur_asset_resolve(scene.toStringz, "/@other:models/triangle.bin", 64, null, &escaped,
        &location) != SULFUR_STATUS_SUCCESS);

    // Each registry is its own scheme: another registry's documents never reach this one.
    auto otherRegistry = new ResourceProviderRegistry();
    auto otherProvider = new InMemoryResourceProvider();
    assert(otherRegistry.add("asset", otherProvider));
    string otherDocument = otherRegistry.nativeLocation("@asset:models/triangle.gltf");
    assert(otherDocument.length != 0 && otherDocument != document);
    assert(sulfur_asset_resolve(otherDocument.toStringz, triangle.toStringz, 64, null, &escaped, &location) !=
        SULFUR_STATUS_SUCCESS);
    otherRegistry.destroy();
    assert(otherProvider.destroyed);
    sulfur_asset_resource unregistered;
    assert(sulfur_asset_load(otherDocument.toStringz, 64, &unregistered) != SULFUR_STATUS_SUCCESS);

    registry.destroy();
    assert(provider.destroyed);
}
