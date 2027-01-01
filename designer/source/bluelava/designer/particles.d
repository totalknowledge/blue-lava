// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.particles;

import bluelava.designer.edit_history : FileState, captureFiles;
import bluelava.designer.projects : ProjectComposition, entityComponent, appendComponent, writeComponentProperties;
import std.algorithm : canFind, startsWith, endsWith;
import std.conv : to;
import std.exception : enforce;
import std.file : exists, isFile, mkdirRecurse, readText, write;
import std.json;
import std.math : isFinite, round;
import std.path : buildPath, dirName;
import std.string : split, strip, replace;

enum emitterType = "bluelava.scene.particles";
enum particleShapes = ["point", "line", "box", "sphere", "cone", "disc"];
enum particleFields = ["maxParticles", "rate", "burst", "lifetime", "dimension", "velocity",
    "speed", "angularSpread", "size", "scale", "colorStart", "colorEnd", "texture"];
// A document and its dependencies must share a resource drawer.
private enum quadPrefix = "content://@asset:designer/particles/";
private enum imagePrefix = "content://@asset:";

enum ParticleAction { restart, change, pause, resume, stop }

/// Only Entity preview opts into simulation. The normal viewport never instantiates an emitter.
interface ParticlePreview
{
    string particles(ParticleAction action, ParticleEffect effect);
}

struct ParticleEffect
{
    JSONValue properties;

    static ParticleEffect sparks()
    {
        return ParticleEffect(parseJSON(`{"shape":"point","maxParticles":128,"rate":32,"burst":16,
            "lifetime":1,"dimensionX":0.3,"dimensionY":0.3,"dimensionZ":0.3,
            "speed":2,"angularSpread":0.7,"size":0.08,"sizeEnd":0,
            "colorStartGreen":0.7,"colorStartBlue":0.2,"colorEndGreen":0.15,
            "colorEndBlue":0,"colorEndAlpha":0,"seeded":true,"seed":17}`));
    }

    static ParticleEffect forEntity(const ProjectComposition project, size_t entity)
    {
        size_t index;
        if (!entityComponent(project, entity, emitterType, index)) return sparks();
        auto p = project.nodes[index].properties;
        return ParticleEffect(p.type == JSONType.object ? parseJSON(p.toString()) : parseJSON("{}"));
    }

    string shape() { return "shape" in properties ? properties["shape"].str : "point"; }

    string mesh() { return "meshScene" in properties ? properties["meshScene"].str : ""; }

    string texture()
    {
        string value = mesh;
        return value.startsWith(quadPrefix) && value.endsWith(".x3d") ?
            imagePrefix ~ value[quadPrefix.length .. $ - 4] : value;
    }

    double number(string key, double fallback)
    {
        return key in properties ? properties[key].get!double : fallback;
    }

    string field(string key)
    {
        import std.format : format;
        if (key == "texture") return texture;
        if (key == "colorStart" || key == "colorEnd")
        {
            string result = "#";
            foreach (part; ["Red", "Green", "Blue", "Alpha"])
                result ~= format!"%02X"(cast(uint) round(number(key ~ part, 1) * 255));
            return result;
        }
        if (key == "velocity" || key == "dimension" || key == "scale")
        {
            string result;
            foreach (part; key == "scale" ? ["Start", "Middle", "End"] : ["X", "Y", "Z"])
                result ~= (result.length ? " " : "") ~
                    number((key == "scale" ? "size" : key) ~ part, key == "scale" ? 1 : 0).to!string;
            return result;
        }
        double fallback = key == "maxParticles" ? 256 : key == "rate" ? 10 :
            key == "lifetime" ? 1 : key == "size" ? 0.1 : 0;
        return number(key, fallback).to!string;
    }

    /// Only edit the fields represented in the panel. Keep custom curves, atlas and motion settings.
    void setField(string key, string value)
    {
        import std.ascii : isHexDigit;
        import std.conv : parse;
        value = value.strip;
        if (key == "texture")
        {
            if (value == texture) return;
            enforce(!value.length || value.startsWith(imagePrefix) || value.startsWith("content://@scene:"),
                "Choose a game image or a scene mesh.");
            properties["meshScene"] = value.startsWith(imagePrefix) ?
                quadPrefix ~ value[imagePrefix.length .. $] ~ ".x3d" : value;
            properties["mesh"] = 0;
            properties["presentation"] = "billboard";
            return;
        }
        if (key == "colorStart" || key == "colorEnd")
        {
            enforce((value.length == 7 || value.length == 9) && value[0] == '#', "Use #RRGGBB or #RRGGBBAA.");
            string digits = value[1 .. $] ~ (value.length == 7 ? "FF" : "");
            foreach (c; digits) enforce(isHexDigit(c), "Invalid color digit.");
            foreach (i, part; ["Red", "Green", "Blue", "Alpha"])
            {
                string channel = digits[2*i .. 2*i + 2];
                properties[key ~ part] = parse!uint(channel, 16) / 255.0;
            }
            return;
        }
        double numeric(string text)
        {
            double v = text.to!double;
            enforce(v.isFinite && (key == "velocity" || v >= 0), "Invalid " ~ key);
            return v;
        }
        if (key == "velocity" || key == "dimension" || key == "scale")
        {
            auto parts = value.replace(",", " ").split();
            enforce(parts.length == 3, key ~ " needs three numbers.");
            foreach (i, part; key == "scale" ? ["Start", "Middle", "End"] : ["X", "Y", "Z"])
                properties[(key == "scale" ? "size" : key) ~ part] = numeric(parts[i]);
        }
        else if (key == "burst" || key == "maxParticles")
            properties[key] = value.to!uint;
        else properties[key] = numeric(value);
    }

    void validate(string root)
    {
        import std.math : PI;
        enforce(properties.type == JSONType.object && particleShapes.canFind(shape), "Unknown emission shape.");
        double limit = number("maxParticles", 256);
        enforce(limit > 0 && limit <= 1_000_000 && number("burst", 0) <= limit,
            "Use a positive particle limit up to 1,000,000 and a burst no larger than the limit.");
        enforce(number("lifetime", 1) > 0, "Lifetime must be positive.");
        enforce(number("angularSpread", 0) <= PI, "Spread is in radians, up to pi.");
        string location = texture;
        if (!location.length) return;
        bool image = location.startsWith(imagePrefix);
        enforce(image || location.startsWith("content://@scene:"), "Use a game image or scene.");
        string file = location[image ? imagePrefix.length : "content://@scene:".length .. $];
        enforce(file.length && file[0] != '/' && !file.canFind("..") && !file.canFind('\\') &&
            !file.canFind(':') && isFile(buildPath(root, image ? "asset" : "scene", file)),
            "Missing texture or mesh: " ~ location);
    }

    /// The preview serves this document from memory. Attaching writes identical bytes for the cooker.
    string billboard()
    {
        import std.uri : encodeComponent;
        if (!mesh.startsWith(quadPrefix)) return null;
        string url;
        foreach (part; texture[imagePrefix.length .. $].split("/"))
            url ~= (url.length ? "/" : "") ~ encodeComponent(part);
        return `<?xml version="1.0" encoding="UTF-8"?>
<X3D profile="Full" version="4.0"><Scene><Shape><Appearance alphaMode="BLEND">
<UnlitMaterial emissiveColor="1 1 1"/><ImageTexture url="&quot;/@asset:` ~ url ~ `&quot;"/>
</Appearance><IndexedFaceSet solid="false" coordIndex="0 1 2 3 -1" texCoordIndex="0 1 2 3 -1">
<Coordinate point="-0.5 -0.5 0 0.5 -0.5 0 0.5 0.5 0 -0.5 0.5 0"/>
<TextureCoordinate point="0 0 1 0 1 1 0 1"/></IndexedFaceSet></Shape></Scene></X3D>
`;
    }

    static ParticleEffect load(string root, string path)
    {
        auto json = parseJSON(readText(path));
        enforce(json["typeIdentifier"].str == emitterType, "Choose a particle effect preset.");
        auto effect = ParticleEffect(json["properties"]);
        effect.validate(root);
        return effect;
    }

    string save(string root, string name, out FileState[] before)
    {
        import std.ascii : isAlphaNum;
        validate(root);
        enforce(name.length && name.length <= 96, "Enter an effect name.");
        foreach (c; name) enforce(c.isAlphaNum || c == '-' || c == '_', "Use letters, digits, - or _.");
        string path = buildPath(root, ".bluelava", "effects", name ~ ".json");
        mkdirRecurse(dirName(path));
        before = captureFiles([path]);
        auto preset = JSONValue(["typeIdentifier":JSONValue(emitterType), "properties":properties]);
        write(path, preset.toPrettyString() ~ "\n");
        return path;
    }

    void attach(const ProjectComposition project, size_t entity, out FileState[] before)
    {
        import bluelava.designer.json_text : setMember;
        validate(project.sourceRoot);
        auto node = project.nodes[entity];
        string quad = billboard();
        string path;
        if (quad.length)
        {
            path = buildPath(project.sourceRoot, "asset", mesh[imagePrefix.length .. $]);
            enforce(!exists(path) || readText(path) == quad, "An unrelated file already exists at " ~ path);
        }
        before = captureFiles([node.prefabPath, path]);
        if (quad.length && !exists(path))
        {
            mkdirRecurse(dirName(path));
            write(path, quad);
        }
        string error;
        scope (failure) foreach (state; before) state.restore(error);
        size_t index;
        auto ordered = parseJSON(properties.toString(), JSONOptions.preserveObjectOrder);
        if (entityComponent(project, entity, emitterType, index))
        {
            string[] keys;
            JSONValue[] values;
            foreach (member; ordered.orderedObject)
            {
                keys ~= member.key;
                values ~= member.value;
            }
            enforce(writeComponentProperties(node.prefabPath, node.localId, project.nodes[index].componentIndex,
                keys, values, error, true), error);
        }
        else
        {
            auto entry = parseJSON("{}", JSONOptions.preserveObjectOrder);
            setMember(entry, "typeIdentifier", JSONValue(emitterType));
            setMember(entry, "properties", ordered);
            enforce(appendComponent(node.prefabPath, node.localId, entry, index, error), error);
        }
    }
}
