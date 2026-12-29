// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.sprites;

import std.algorithm.comparison : max;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.conv : to;
import std.exception : enforce;
import std.json : JSONValue, parseJSON;

enum animationFolder = "sprite-clips";
enum animationPrefix = "content://@asset:" ~ animationFolder ~ "/";

bool spriteScene(string scene)
{
    return scene.startsWith(animationPrefix) && scene.endsWith(".gltf");
}

struct SpriteClip
{
    string name;
    int[] frames;
    int milliseconds = 100;
    bool loop = true;

    size_t frameAt(long elapsed) const
    {
        if (!frames.length || elapsed <= 0)
            return 0;
        auto step = cast(size_t)(elapsed / milliseconds);
        return loop ? step % frames.length : step < frames.length ? step : frames.length - 1;
    }
}

struct SpriteRegion
{
    int image, x, y, width, height;
}

final class SpriteBook
{
    // Paths are relative to the asset drawer after import.
    string[] images;
    int width, height, rows = 1, columns = 1;
    double originX = 0.5, originY = 0.5;
    SpriteClip[] clips;
    size_t active, primary, cursor;
    bool playing;

    int count() const { return cast(int)images.length * rows * columns; }
    ref SpriteClip clip() { return clips[active]; }

    SpriteRegion region(int id) const
    {
        int w = width / columns, h = height / rows;
        return SpriteRegion(id / (rows * columns), id % columns * w, id / columns % rows * h, w, h);
    }

    void checkGrid() const
    {
        enforce(images.length && images.length <= 256 && rows > 0 && columns > 0 &&
            rows <= 256 && columns <= 256 && count <= 4096 && width > 0 && height > 0 &&
            width % columns == 0 && height % rows == 0,
            "Use an evenly divisible grid of up to 4096 frames or up to 256 equal-size images.");
    }

    void validate() const
    {
        checkGrid();
        enforce(originX >= 0 && originX <= 1 && originY >= 0 && originY <= 1,
            "Origin X and Y must be between 0 and 1.");
        enforce(primary < clips.length, "Choose a default clip.");
        bool[string] names;
        foreach (ref item; clips)
        {
            enforce(item.name.length && !item.name.canFind('\0') && !(item.name in names),
                "Give each clip a unique name.");
            names[item.name] = true;
            enforce(item.frames.length && item.frames.length <= 4096, "Choose 1–4096 frames for " ~ item.name ~ ".");
            enforce(item.milliseconds > 0 && item.milliseconds <= 60000, "Use 1–60000 ms per frame.");
            foreach (id; item.frames)
                enforce(id >= 0 && id < count, "Missing frame " ~ (id+1).to!string ~ " in " ~ item.name);
        }
    }

    void insert(int id)
    {
        import std.array : insertInPlace;
        playing = false;
        cursor = clip.frames.length ? cursor + 1 : 0;
        clip.frames.insertInPlace(cursor, id);
    }

    void move(int step)
    {
        import std.algorithm.mutation : swap;
        playing = false;
        if (!clip.frames.length || (step < 0 && cursor == 0) || (step > 0 && cursor + 1 == clip.frames.length))
            return;
        swap(clip.frames[cursor], clip.frames[cursor + step]);
        cursor += step;
    }

    void removeFrame()
    {
        import std.algorithm.mutation : remove;
        playing = false;
        if (!clip.frames.length)
            return;
        clip.frames = clip.frames.remove(cursor);
        if (cursor && cursor == clip.frames.length)
            --cursor;
    }

    JSONValue metadata()
    {
        JSONValue doc;
        doc["images"] = JSONValue(images);
        doc["width"] = width;
        doc["height"] = height;
        doc["rows"] = rows;
        doc["columns"] = columns;
        doc["origin"] = JSONValue([originX, originY]);
        doc["default"] = primary;
        JSONValue[] entries;
        foreach (ref item; clips)
        {
            JSONValue entry;
            entry["name"] = item.name;
            entry["frames"] = JSONValue(item.frames);
            entry["ms"] = item.milliseconds;
            entry["loop"] = item.loop;
            entries ~= entry;
        }
        doc["clips"] = JSONValue(entries);
        return doc;
    }

    static SpriteBook decode(JSONValue doc)
    {
        import std.path : isAbsolute;
        auto book = new SpriteBook;
        foreach (value; doc["images"].array)
        {
            string path = value.str;
            enforce(path.length && !isAbsolute(path) && !path.canFind("..") &&
                !path.canFind(':') && !path.canFind('\\'), "Invalid image path.");
            book.images ~= path;
        }
        book.width = doc["width"].integer.to!int;
        book.height = doc["height"].integer.to!int;
        book.rows = doc["rows"].integer.to!int;
        book.columns = doc["columns"].integer.to!int;
        auto origin = doc["origin"].array;
        enforce(origin.length == 2, "Missing origin.");
        book.originX = origin[0].toString().to!double;
        book.originY = origin[1].toString().to!double;
        book.active = book.primary = doc["default"].integer.to!size_t;
        foreach (entry; doc["clips"].array)
        {
            SpriteClip item;
            item.name = entry["name"].str;
            item.milliseconds = entry["ms"].integer.to!int;
            item.loop = entry["loop"].boolean;
            foreach (frame; entry["frames"].array)
                item.frames ~= frame.integer.to!int;
            book.clips ~= item;
        }
        book.validate();
        return book;
    }

    /// Compile only used frames. STEP keys toggle quads at boundaries; the final key
    /// holds the last frame for its full interval. The authoring data travels with the asset.
    string gltf()
    {
        import std.base64 : Base64;
        import std.uri : encodeComponent;
        import std.string : split;
        validate();
        JSONValue doc = parseJSON(`{"asset":{"version":"2.0"},"scene":0,
            "extensionsUsed":["KHR_materials_unlit"],"samplers":[{"magFilter":9728,"minFilter":9728,
            "wrapS":33071,"wrapT":33071}]}`);
        doc["extras"] = metadata();
        JSONValue[] sources, textures, materials, nodes, meshes, views, accessors, animations;
        ubyte[] data;
        int accessor(float[] values, int components, bool bounds = false)
        {
            JSONValue view, entry;
            view["buffer"] = 0;
            view["byteOffset"] = data.length;
            view["byteLength"] = values.length * float.sizeof;
            data ~= cast(ubyte[])values;
            entry["bufferView"] = views.length;
            entry["componentType"] = 5126;
            entry["type"] = ["", "SCALAR", "VEC2", "VEC3"][components];
            entry["count"] = values.length / components;
            if (bounds)
            {
                import std.algorithm.comparison : min;
                auto lo = values[0 .. components].dup, hi = lo.dup;
                foreach (i, v; values)
                {
                    auto k = i % components;
                    lo[k] = min(lo[k], v);
                    hi[k] = max(hi[k], v);
                }
                entry["min"] = JSONValue(lo);
                entry["max"] = JSONValue(hi);
            }
            views ~= view;
            accessors ~= entry;
            return cast(int)accessors.length-1;
        }
        foreach (i, image; images)
        {
            string uri = "/@asset:";
            foreach (j, part; image.split("/"))
                uri ~= (j ? "/" : "") ~ encodeComponent(part);
            JSONValue source, texture;
            source["uri"] = uri;
            texture["source"] = i;
            texture["sampler"] = 0;
            auto material = parseJSON(`{"alphaMode":"BLEND","doubleSided":true,
                "extensions":{"KHR_materials_unlit":{}},"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}`);
            material["pbrMetallicRoughness"]["baseColorTexture"]["index"] = i;
            sources ~= source;
            textures ~= texture;
            materials ~= material;
        }
        auto cell = region(0);
        float unit = 1.0f / max(cell.width, cell.height);
        float x = -cast(float)originX * cell.width * unit, right = x + cell.width * unit;
        float top = cast(float)originY * cell.height * unit, bottom = top - cell.height * unit;
        auto position = accessor([x,bottom,0, right,bottom,0, right,top,0, x,bottom,0, right,top,0, x,top,0], 3, true);
        int[] ids, roots;
        foreach (ref item; clips)
            foreach (id; item.frames)
            {
                if (ids.canFind(id))
                    continue;
                auto rect = region(id);
                float u = (rect.x+0.5f)/width, v = (rect.y+0.5f)/height;
                float r = (rect.x+rect.width-0.5f)/width, b = (rect.y+rect.height-0.5f)/height;
                JSONValue attributes, primitive, mesh, node;
                attributes["POSITION"] = position;
                attributes["TEXCOORD_0"] = accessor([u,b,r,b,r,v,u,b,r,v,u,v], 2);
                primitive["attributes"] = attributes;
                primitive["material"] = rect.image;
                mesh["primitives"] = JSONValue([primitive]);
                node["mesh"] = meshes.length;
                node["name"] = "Frame " ~ (id+1).to!string;
                if (id != clips[primary].frames[0])
                    node["scale"] = JSONValue([0,0,0]);
                roots ~= cast(int)nodes.length;
                ids ~= id;
                meshes ~= mesh;
                nodes ~= node;
            }
        foreach (ref item; clips)
        {
            JSONValue animation;
            JSONValue[] channels, samplers;
            foreach (index, id; ids)
            {
                float[] times, scales;
                foreach (i; 0 .. item.frames.length+1)
                {
                    if (i && i < item.frames.length && (item.frames[i-1] == id) == (item.frames[i] == id))
                        continue;
                    float scale = item.frames[i == item.frames.length ? i-1 : i] == id ? 1 : 0;
                    times ~= cast(float)(i * item.milliseconds / 1000.0);
                    scales ~= [scale,scale,scale];
                }
                JSONValue channel, target, sampler;
                sampler["input"] = accessor(times, 1, true);
                sampler["output"] = accessor(scales, 3);
                sampler["interpolation"] = "STEP";
                target["node"] = index;
                target["path"] = "scale";
                channel["target"] = target;
                channel["sampler"] = samplers.length;
                channels ~= channel;
                samplers ~= sampler;
            }
            animation["name"] = item.name;
            animation["channels"] = JSONValue(channels);
            animation["samplers"] = JSONValue(samplers);
            animations ~= animation;
        }
        JSONValue scene, buffer;
        scene["nodes"] = JSONValue(roots);
        buffer["byteLength"] = data.length;
        buffer["uri"] = "data:application/octet-stream;base64," ~ Base64.encode(data);
        doc["buffers"] = JSONValue([buffer]);
        doc["bufferViews"] = JSONValue(views);
        doc["accessors"] = JSONValue(accessors);
        doc["images"] = JSONValue(sources);
        doc["textures"] = JSONValue(textures);
        doc["materials"] = JSONValue(materials);
        doc["nodes"] = JSONValue(nodes);
        doc["meshes"] = JSONValue(meshes);
        doc["animations"] = JSONValue(animations);
        doc["scenes"] = JSONValue([scene]);
        return doc.toString();
    }
}

interface SpritePreview
{
    bool displaySprites(SpriteBook book, string[] paths);
    void closeSprites();
    void showSprites(bool visible);
}
