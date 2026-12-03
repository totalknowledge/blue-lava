// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.resource;

import bluelava.core.resource;
import bluelava.wardrobe.native;
import std.json : JSONValue, parseJSON;
import std.string : format, indexOf;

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
            if ("type" in record) result.typeName = record["type"].str;
            if ("mediaType" in record) result.mediaType = record["mediaType"].str;
        }
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        result.metadata = metadata(identifier);
        JSONValue record = readPointer(identifier.value);
        if (!record.isNull && "data" in record)
        {
            immutable(ubyte)[] bytes;
            foreach (item; record["data"].array)
            {
                bytes ~= cast(ubyte) item.integer;
            }
            result.bytes = bytes;
        }
        return result;
    }

    void release(ResourceId identifier)
    {
        // Wardrobe-backed resource payloads are copied values owned by this provider.
    }

    void destroy()
    {
        if (destroyed) return;
        destroyed = true;
        if (client !is null)
        {
            client.close();
            client = null;
        }
    }

    ~this()
    {
        destroy();
    }

    private JSONValue readPointer(string pointer)
    {
        if (destroyed || client is null) return JSONValue(null);
        string drawer = resourceDrawer(pointer);
        string id = resourceId(pointer);
        JSONValue filter = JSONValue(["Pointer": pointer]);
        JSONValue command = JSONValue(["read": JSONValue(["filter": filter,
            "options": JSONValue.init])]);
        string response = client.execute(command.toString);
        if (response is null || response.length == 0) return JSONValue(null);
        try
        {
            JSONValue result = parseJSON(response);
            if ("error" in result) return JSONValue(null);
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

    private string resourceDrawer(string pointer)
    {
        if (pointer.length > 1 && pointer[0] == '@')
        {
            ptrdiff_t separator = pointer[1 .. $].indexOf(':');
            return separator >= 0 ? pointer[1 .. 1 + separator] : "resource";
        }
        return "resource";
    }

    private string resourceId(string pointer)
    {
        ptrdiff_t separator = pointer.indexOf(':');
        return separator >= 0 ? pointer[separator + 1 .. $] : pointer;
    }
}
