// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.timeline;

import bluelava.cooking.source_parser : parseCutsceneDefinitionJson;
import bluelava.designer.projects;
import bluelava.designer.modeling : EntityTransform;
import bluelava.modules.cutscene.api;
import std.algorithm : canFind, max, remove, sort;
import std.conv : to;
import std.exception : enforce;
import std.json;
import std.math : isFinite;
import std.string : startsWith;

enum timelineId = "designer.timeline";
enum timelineResource = "game://@cutscene:" ~ timelineId;
enum ms = 1_000_000UL;

interface TimelinePreview
{
    void showPose(size_t row, EntityTransform pose);
    void clearPose();
    bool playCue(string resource, ulong duration);
    void stopCues();
    void tickCues(ulong delta);
}

/// The name of a `transformProperties` entry as the timeline shows it, such as `Position → Y`.
string transformPropertyLabel(string property)
{
    enum position = "translation";
    return property.startsWith(position) ? "Position → " ~ property[position.length .. $] :
        "Scale → " ~ property["scale".length .. $];
}

/// What a saved track binds to. Renaming the entity does not change it.
string trackBinding(string prefab, string localId, string property)
{
    return prefab ~ "/" ~ localId ~ "." ~ property;
}

/// The entity's display name. When another entity in its domain has the same name, its stable ID follows.
string trackEntityLabel(const ProjectComposition scene, const CompositionNode entity)
{
    bool sharedName, sharedId;
    foreach (other; scene.nodes)
        if (other.kind == CompositionNodeKind.entity && other.domainIdentifier == entity.domainIdentifier &&
            other.name == entity.name &&
            (other.prefabIdentifier != entity.prefabIdentifier || other.localId != entity.localId))
        {
            sharedName = true;
            sharedId = sharedId || other.localId == entity.localId;
        }
    if (!sharedName)
        return entity.name;
    return entity.name ~ " (" ~ (sharedId ? entity.prefabIdentifier ~ "/" : "") ~ entity.localId ~ ")";
}

struct SceneTimeline
{
    string domain;
    CutsceneCue[] cues;

    ulong duration() const
    {
        ulong end = ms;
        foreach (cue; cues)
            end = max(end, cue.keys.length ? cue.keys[$-1].timeNanoseconds :
                cue.startNanoseconds + cue.durationNanoseconds);
        return end;
    }

    size_t find(const CompositionNode node, string property) const
    {
        foreach (i, cue; cues)
            if (cue.keys.length && cue.prefab == node.prefabIdentifier &&
                cue.localId == node.localId && cue.target == property)
                return i;
        return size_t.max;
    }

    bool hasKey(const CompositionNode node, string property, ulong time) const
    {
        auto track = find(node, property);
        return track != size_t.max && cues[track].keys.canFind!(key => key.timeNanoseconds == time);
    }

    void put(const CompositionNode node, string property, TransformKey key, ulong from = ulong.max)
    {
        enforce(node.kind == CompositionNodeKind.entity && node.domainIdentifier == domain &&
            transformProperties.canFind(property) && isFinite(key.value), "Choose an entity and a finite value.");
        size_t index = find(node, property);
        if (index == size_t.max)
        {
            enforce(from == ulong.max, "No track to move.");
            CutsceneCue cue;
            cue.kind = CutsceneCueKind.transform;
            cue.prefab = node.prefabIdentifier;
            cue.localId = node.localId;
            cue.target = property;
            cue.authoritative = cue.retain = true;
            index = cues.length;
            cues ~= cue;
        }
        auto keys = cues[index].keys.dup;
        bool found;
        foreach (i, old; keys)
        {
            if (old.timeNanoseconds == (from == ulong.max ? key.timeNanoseconds : from))
            {
                keys = keys.remove(i);
                found = true;
                break;
            }
        }
        enforce(found || from == ulong.max, "Scrub to a key before moving it.");
        foreach (old; keys)
            enforce(old.timeNanoseconds != key.timeNanoseconds, "A key already exists at that time.");
        keys ~= key;
        sort!"a.timeNanoseconds < b.timeNanoseconds"(keys);
        cues[index].keys = keys;
    }

    void erase(size_t track, ulong time)
    {
        if (track < cues.length)
            foreach (i, key; cues[track].keys)
                if (key.timeNanoseconds == time)
                {
                    cues[track].keys = cues[track].keys.remove(i);
                    if (!cues[track].keys.length)
                        cues = cues.remove(track);
                    return;
                }
        throw new Exception("Scrub to a key to delete it.");
    }

    void sound(ulong time, string resource, ulong length)
    {
        enforce(length && time <= ulong.max - length && resource.startsWith("content://@audio:"),
            "Choose a project sound and a positive duration.");
        CutsceneCue cue;
        cue.kind = CutsceneCueKind.audio;
        cue.resource = resource["content://".length .. $];
        cue.startNanoseconds = time;
        cue.durationNanoseconds = length;
        cues ~= cue;
    }

    size_t resolve(const ProjectComposition scene, const CutsceneCue cue) const
    {
        size_t row = size_t.max;
        string label = trackBinding(cue.prefab, cue.localId, cue.target) ~ " at " ~
            (cue.keys[0].timeNanoseconds / ms).to!string ~ " ms";
        foreach (i, node; scene.nodes)
            if (node.kind == CompositionNodeKind.entity && node.domainIdentifier == domain &&
                node.localId == cue.localId && node.prefabIdentifier == cue.prefab)
            {
                enforce(row == size_t.max, "Ambiguous track " ~ label);
                row = i;
            }
        size_t component;
        enforce(row != size_t.max && entityComponent(scene, row, transformComponentType, component),
            "Missing transform for " ~ label);
        auto props = scene.nodes[component].properties;
        enforce(props.type == JSONType.object && "authority" in props && props["authority"].str == "gameplay" &&
            !entityComponent(scene, row, "bluelava.physics.body", component),
            "Track requires gameplay authority and no physics body: " ~ trackEntityLabel(scene, scene.nodes[row]) ~
            " → " ~ transformPropertyLabel(cue.target) ~ " (" ~ label ~ ")");
        return row;
    }

    EntityTransform[size_t] pose(const ProjectComposition scene, ulong time) const
    {
        EntityTransform[size_t] result;
        foreach (cue; cues)
        {
            if (!cue.keys.length)
                continue;
            auto row = resolve(scene, cue);
            auto node = scene.nodes[row];
            if (row !in result)
                result[row] = EntityTransform(node.translation, node.rotation, node.scale);
            foreach (i, property; transformProperties)
                if (cue.target == property)
                {
                    double value = sampleKeys(cue.keys, time);
                    if (i < 3)
                        result[row].translation[i] = value;
                    else
                        result[row].scale[i-3] = value;
                }
        }
        return result;
    }

    string encode() const
    {
        JSONValue root, segment;
        root["identifier"] = timelineId;
        root["designerDomain"] = domain;
        segment["identifier"] = "main";
        segment["durationNanoseconds"] = duration;
        segment["cues"] = JSONValue[].init;
        foreach (i, cue; cues)
        {
            JSONValue item;
            item["identifier"] = "track" ~ i.to!string;
            item["kind"] = cue.kind.to!string;
            if (cue.keys.length)
            {
                item["authoritative"] = true;
                item["retain"] = true;
                item["prefab"] = cue.prefab;
                item["localId"] = cue.localId;
                item["target"] = cue.target;
                item["durationNanoseconds"] = duration;
                item["keys"] = JSONValue[].init;
                foreach (key; cue.keys)
                {
                    JSONValue k;
                    k["timeNanoseconds"] = key.timeNanoseconds;
                    k["value"] = key.value;
                    k["interpolation"] = key.interpolation.to!string;
                    item["keys"].array ~= k;
                }
            }
            else
            {
                item["resource"] = cue.resource;
                item["startNanoseconds"] = cue.startNanoseconds;
                item["durationNanoseconds"] = cue.durationNanoseconds;
            }
            segment["cues"].array ~= item;
        }
        root["segments"] = [segment];
        return root.toPrettyString();
    }

    static SceneTimeline decode(string text)
    {
        CutsceneDefinition def;
        string error;
        enforce(parseCutsceneDefinitionJson(text, timelineId, def, error), error);
        enforce(validateCutsceneDefinition(def, error), error);
        enforce(def.identifier == timelineId && def.segments.length == 1, "Expected a Designer timeline.");
        auto root = parseJSON(text);
        enforce("designerDomain" in root && root["designerDomain"].type == JSONType.string,
            "This cutscene was not created by the timeline editor.");
        auto result = SceneTimeline(root["designerDomain"].str, def.segments[0].cues);
        foreach (cue; result.cues)
            enforce(cue.keys.length || cue.kind == CutsceneCueKind.audio, "Unsupported timeline cue.");
        return result;
    }
}
