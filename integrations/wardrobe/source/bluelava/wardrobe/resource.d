// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.resource;

import bluelava.core.resource;
import bluelava.wardrobe.native;
import std.json : JSONValue, parseJSON;

final class WardrobeResourceProvider : ResourceProvider
{
    private WardrobeNativeClient client;
    private bool destroyed;

    static WardrobeResourceProvider open(string target, int accessMode)
    {
        WardrobeNativeClient client = WardrobeNativeClient.open(target, accessMode);
        return client is null ? null : new WardrobeResourceProvider(client);
    }

    private this(WardrobeNativeClient client)
    {
        this.client = client;
    }

    bool exists(ResourceId identifier)
    {
        JSONValue readResult = readPointer(identifier.value);
        return readResult.isNull ? false : true;
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        JSONValue record = readPointer(identifier.value);
        ResourceMetadata result;
        result.identifier = identifier;
        if (!record.isNull)
        {
            if (auto typeField = "type" in record)
            {
                if (!typeField.isNull)
                {
                    result.typeName = typeField.str;
                }
            }
            if (auto mediaField = "mediaType" in record)
            {
                if (!mediaField.isNull)
                {
                    result.mediaType = mediaField.str;
                }
            }
        }
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        JSONValue record = readPointer(identifier.value);
        if (record.isNull)
        {
            return result;
        }
        if (auto typeField = "type" in record)
        {
            if (!typeField.isNull)
            {
                result.metadata.typeName = typeField.str;
            }
        }
        if (auto mediaField = "mediaType" in record)
        {
            if (!mediaField.isNull)
            {
                result.metadata.mediaType = mediaField.str;
            }
        }
        result.metadata.identifier = identifier;
        if (auto dataField = "data" in record)
        {
            if (!dataField.isNull)
            {
                immutable(ubyte)[] bytes;
                foreach (item; dataField.array)
                {
                    bytes ~= cast(ubyte) item.integer;
                }
                result.bytes = bytes;
            }
        }
        return result;
    }

    void release(ResourceId identifier)
    {
        // Wardrobe-backed resource payloads are copied values owned by this provider.
    }

    void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        if (client !is null)
        {
            client.close();
            client = null;
        }
    }

    private JSONValue readPointer(string pointer)
    {
        if (destroyed || client is null)
        {
            return JSONValue(null);
        }
        JSONValue filter = JSONValue(["Pointer": pointer]);
        string[string] emptyOptions;
        JSONValue command = JSONValue(["read": JSONValue(["filter": filter,
            "options": JSONValue(emptyOptions)])]);
        string response = client.execute(command.toString);
        if (response is null || response.length == 0)
        {
            return JSONValue(null);
        }
        try
        {
            JSONValue result = parseJSON(response);
            if ("error" in result)
            {
                return JSONValue(null);
            }
            if ("read" in result)
            {
                JSONValue readValue = result["read"];
                if ("Record" in readValue)
                {
                    return readValue["Record"];
                }
                if ("Records" in readValue && readValue["Records"].array.length != 0)
                {
                    return readValue["Records"][0];
                }
            }
            return JSONValue(null);
        }
        catch (Exception)
        {
            return JSONValue(null);
        }
    }
}

unittest
{
    import bluelava.core.context;
    import std.file : mkdirRecurse, rmdirRecurse;
    import std.format : format;
    import std.path : buildPath;
    import std.string : indexOf;

    static ulong resourceTestSequence;
    string target = buildPath("/tmp",
        format("bluelava-wardrobe-resource-%s", ++resourceTestSequence));
    mkdirRecurse(target);
    scope (exit) rmdirRecurse(target);

    immutable float[3] point = [4.0f, 5.0f, 6.0f];
    const(ubyte)* rawBytes = cast(const(ubyte)*) point.ptr;
    JSONValue[] byteItems;
    foreach (i; 0 .. point.sizeof)
    {
        byteItems ~= JSONValue(cast(long) rawBytes[i]);
    }

    enum string gltfJson = `{
        "asset": { "version": "2.0" },
        "buffers": [{ "uri": "point.bin", "byteLength": 12 }],
        "bufferViews": [{ "buffer": 0, "byteOffset": 0, "byteLength": 12 }],
        "accessors": [{
            "bufferView": 0,
            "componentType": 5126,
            "count": 1,
            "type": "VEC3"
        }]
    }`;
    JSONValue[] gltfItems;
    foreach (ch; cast(const(ubyte)[]) gltfJson)
    {
        gltfItems ~= JSONValue(cast(long) ch);
    }

    WardrobeNativeClient setup = WardrobeNativeClient.open(target, WARDROBE_READ_WRITE);
    assert(setup !is null);

    JSONValue binPayload = JSONValue([
        "_id": JSONValue("models/point.bin"),
        "type": JSONValue("buffer"),
        "mediaType": JSONValue("application/octet-stream"),
        "data": JSONValue(byteItems),
    ]);
    string[string] emptyOptions;
    JSONValue upsertBin = JSONValue([
        "upsert": JSONValue([
            "payload": binPayload,
            "filter": JSONValue(["Pointer": "@asset:models/point.bin"]),
            "options": JSONValue(emptyOptions),
        ]),
    ]);
    string upsertBinResult = setup.execute(upsertBin.toString);
    assert(upsertBinResult !is null && upsertBinResult.indexOf(`"error"`) < 0);

    JSONValue gltfPayload = JSONValue([
        "_id": JSONValue("models/point.gltf"),
        "type": JSONValue("gltf"),
        "mediaType": JSONValue("model/gltf+json"),
        "data": JSONValue(gltfItems),
    ]);
    JSONValue upsertGltf = JSONValue([
        "upsert": JSONValue([
            "payload": gltfPayload,
            "filter": JSONValue(["Pointer": "@asset:models/point.gltf"]),
            "options": JSONValue(emptyOptions),
        ]),
    ]);
    string upsertGltfResult = setup.execute(upsertGltf.toString);
    assert(upsertGltfResult !is null && upsertGltfResult.indexOf(`"error"`) < 0);
    setup.close();

    WardrobeNativeClient checkpoint = WardrobeNativeClient.open(target, WARDROBE_READ_WRITE);
    assert(checkpoint !is null);
    checkpoint.close();

    WardrobeResourceProvider provider = WardrobeResourceProvider.open(target, WARDROBE_READ_ONLY);
    assert(provider !is null);
    assert(provider.exists(ResourceId("@asset:models/point.gltf")));
    assert(!provider.exists(ResourceId("@asset:models/missing.gltf")));

    ResourceMetadata meta = provider.metadata(ResourceId("@asset:models/point.gltf"));
    assert(meta.typeName == "gltf");
    assert(meta.mediaType == "model/gltf+json");

    OwnedResource gltfOwned = provider.retrieve(ResourceId("@asset:models/point.gltf"));
    assert(gltfOwned.bytes.length == gltfJson.length);

    EngineContext context = EngineContext.create();
    assert(context !is null);
    assert(context.resources().add("asset", provider));

    sulfur_gltf_config config;
    sulfur_gltf_config_default(&config);
    config.resolve = nativeAssetResolver();
    config.resolve_relative = nativeRelativeAssetResolver();
    config.resolve_user = nativeAssetResolveUser(context.resources());

    sulfur_gltf_diagnostic diagnostic;
    sulfur_gltf_document* document;
    assert(sulfur_gltf_document_load_memory(gltfOwned.bytes.ptr, gltfOwned.bytes.length,
        "@asset:models/point.gltf\0".ptr, &config, &diagnostic, &document) == SULFUR_STATUS_SUCCESS);
    assert(document !is null);

    float[3] values;
    assert(sulfur_gltf_accessor_read_f32(document, 0, 0, 1, values.ptr, values.length) == SULFUR_STATUS_SUCCESS);
    assert(values[0] == 4.0f && values[1] == 5.0f && values[2] == 6.0f);

    sulfur_gltf_document_destroy(document);
    context.destroy();
}
