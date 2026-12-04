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

    auto resolve = nativeAssetResolver();
    auto resolveRelative = nativeRelativeAssetResolver();
    void* user = nativeAssetResolveUser(registry);

    sulfur_asset_resource direct;
    assert(resolve("@asset:models/triangle.bin\0".ptr, 64, user, &direct) == SULFUR_STATUS_SUCCESS);
    assert(direct.size == vertexBytes.length);
    assert(direct.data !is null);
    assert(provider.releaseCount == 1);
    sulfur_asset_resource_release(&direct);
    assert(direct.data is null);

    sulfur_asset_resource tooSmall;
    assert(resolve("@asset:models/triangle.bin\0".ptr, 4, user, &tooSmall) == SULFUR_STATUS_INVALID_RANGE);

    sulfur_asset_resource emptyRes;
    assert(resolve("@asset:models/empty.bin\0".ptr, 64, user, &emptyRes) == SULFUR_STATUS_UNSUPPORTED);

    sulfur_asset_resource unknownProvider;
    assert(resolve("@other:models/triangle.bin\0".ptr, 64, user, &unknownProvider) == SULFUR_STATUS_UNSUPPORTED);

    sulfur_asset_resource traversal;
    sulfur_asset_location location;
    assert(resolveRelative("@asset:models/triangle.gltf\0".ptr, "../secret.bin\0".ptr,
        64, user, &traversal, &location) == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(resolveRelative("@asset:models/triangle.gltf\0".ptr, "/secret.bin\0".ptr,
        64, user, &traversal, &location) == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(resolveRelative("@asset:models/triangle.gltf\0".ptr, "@other:secret.bin\0".ptr,
        64, user, &traversal, &location) == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(resolveRelative("@asset:models/triangle.gltf\0".ptr, "http://example.com/a.bin\0".ptr,
        64, user, &traversal, &location) == SULFUR_STATUS_INVALID_ARGUMENT);

    enum string gltfJson = `{
        "asset": { "version": "2.0" },
        "buffers": [{ "uri": "triangle.bin", "byteLength": 12 }],
        "bufferViews": [{ "buffer": 0, "byteOffset": 0, "byteLength": 12 }],
        "accessors": [{
            "bufferView": 0,
            "componentType": 5126,
            "count": 1,
            "type": "VEC3"
        }]
    }`;

    sulfur_gltf_config config;
    sulfur_gltf_config_default(&config);
    config.resolve = resolve;
    config.resolve_relative = resolveRelative;
    config.resolve_user = user;

    sulfur_gltf_diagnostic diagnostic;
    sulfur_gltf_document* document;
    assert(sulfur_gltf_document_load_memory(gltfJson.ptr, gltfJson.length,
        "@asset:models/triangle.gltf\0".ptr, &config, &diagnostic, &document) == SULFUR_STATUS_SUCCESS);
    assert(document !is null);

    float[3] readBack;
    assert(sulfur_gltf_accessor_read_f32(document, 0, 0, 1, readBack.ptr, readBack.length) == SULFUR_STATUS_SUCCESS);
    assert(readBack[0] == 1.5f && readBack[1] == -2.0f && readBack[2] == 3.25f);

    sulfur_gltf_document_destroy(document);
    registry.destroy();
    assert(provider.destroyed);
}
