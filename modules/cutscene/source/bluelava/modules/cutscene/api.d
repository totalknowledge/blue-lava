// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.cutscene.api;

import bluelava.core.types : validIdentifier;
import std.math : isFinite;
import bluelava.modules.graphics.api : PaneBounds;
import bluelava.modules.video.presentation_api : VideoFit, VideoPlacement;

enum cutsceneCapability = "bluelava.cutscene";
enum CutsceneStatus { success, invalidDefinition, invalidOperation, unavailable, notFound, forbidden, failed }
enum CutsceneState { playing, paused, completed, stopped, failed }
enum CutsceneSkip { always, never, afterPosition, afterCompletion, segment }
enum CutsceneCueKind { video, scene, animation, audio, caption, signal, camera, shader, ui, prefab, transform }
enum CutsceneEventKind { cue, completed, skipped, stopped, failed }

struct CutsceneHandle
{
    ulong value;
}

struct CaptionText
{
    string language, text, speaker;
    bool accessibility;
}

enum transformProperties = ["translationX", "translationY", "translationZ", "scaleX", "scaleY", "scaleZ"];
enum KeyInterpolation { linear, step, smooth }

struct TransformKey
{
    ulong timeNanoseconds;
    double value;
    KeyInterpolation interpolation;
}

/// Keys are relative to the cue. The outgoing key controls the following interval.
double sampleKeys(const(TransformKey)[] keys, ulong time)
{
    assert(keys.length);
    if (time <= keys[0].timeNanoseconds)
        return keys[0].value;
    foreach (i; 1 .. keys.length)
    {
        auto b = keys[i];
        if (time >= b.timeNanoseconds)
            continue;
        auto a = keys[i - 1];
        if (a.interpolation == KeyInterpolation.step)
            return a.value;
        double t = cast(double)(time - a.timeNanoseconds) / (b.timeNanoseconds - a.timeNanoseconds);
        if (a.interpolation == KeyInterpolation.smooth)
            t = t * t * (3 - 2 * t);
        return a.value * (1 - t) + b.value * t;
    }
    return keys[$ - 1].value;
}

struct CutsceneCue
{
    string identifier;
    CutsceneCueKind kind;
    ulong startNanoseconds, durationNanoseconds;
    string[] after;
    string resource, target;
    ulong entity;
    bool muted, authoritative, once;
    CaptionText[] captions;
    double[] values;
    bool retain;
    uint camera;
    ulong fadeInNanoseconds, fadeOutNanoseconds;
    string prefab, localId;
    TransformKey[] keys;
}

struct CutsceneSegment
{
    string identifier;
    ulong durationNanoseconds;
    bool skippable;
    CutsceneCue[] cues;
}

struct CutsceneDefinition
{
    string identifier;
    CutsceneSegment[] segments;
    CutsceneCue[] completion;
    CutsceneSkip skip;
    ulong skipAfterNanoseconds;
    bool seekable;
    bool persistProgress;
    bool pauseCinematicDomain;
    bool driveManualDomain;
    string[] pausedDomains, suspendedSystems;
    string[] activeInputContexts, suppressedInputContexts;
    string skipAction, pauseAction, resumeAction, nextAction;
    PaneBounds bounds;
    bool fullWindow;
    int stackingOrder = 100;
    VideoPlacement videoPlacement;
    string captionParent;
    string nextCutscene;
}

interface CutsceneDefinitionProvider
{
    bool loadCutsceneDefinition(string identifier, out CutsceneDefinition definition, out string error);
}

struct CutsceneRequest
{
    string resource, domain;
    bool manual;
    bool allowGameplay;
}

struct CutsceneProgress
{
    CutsceneState state;
    string resource, segment;
    ulong positionNanoseconds, durationNanoseconds;
    string error;
}

struct CutsceneEvent
{
    CutsceneEventKind kind;
    CutsceneHandle handle;
    string resource, segment, cue, signal;
    ulong positionNanoseconds;
    bool authoritative;
}

interface CutsceneCapability
{
    CutsceneStatus describe(string resource, out CutsceneDefinition definition, out string error);
    CutsceneStatus start(CutsceneRequest request, out CutsceneHandle handle, out string error);
    CutsceneStatus inspect(CutsceneHandle handle, out CutsceneProgress progress);
    CutsceneStatus queue(CutsceneHandle handle, string resource);
    CutsceneStatus pause(CutsceneHandle handle);
    CutsceneStatus resume(CutsceneHandle handle);
    CutsceneStatus stop(CutsceneHandle handle);
    CutsceneStatus restart(CutsceneHandle handle);
    CutsceneStatus skip(CutsceneHandle handle);
    CutsceneStatus next(CutsceneHandle handle);
    CutsceneStatus seek(CutsceneHandle handle, ulong positionNanoseconds);
    CutsceneStatus advance(CutsceneHandle handle, ulong deltaNanoseconds);
    CutsceneStatus destroy(CutsceneHandle handle);
}

bool validateCutsceneDefinition(const CutsceneDefinition definition, out string error)
{
    if (!validIdentifier(definition.identifier) || definition.segments.length == 0 ||
        definition.skip < CutsceneSkip.min || definition.skip > CutsceneSkip.max ||
        definition.videoPlacement.fit < VideoFit.min ||
        definition.videoPlacement.fit > VideoFit.max ||
        !(definition.videoPlacement.horizontalAlignment >= 0 && definition.videoPlacement.horizontalAlignment <= 1) ||
        !(definition.videoPlacement.verticalAlignment >= 0 && definition.videoPlacement.verticalAlignment <= 1) ||
        !(definition.videoPlacement.opacity >= 0 && definition.videoPlacement.opacity <= 1) ||
        ((definition.bounds.width == 0) != (definition.bounds.height == 0)) ||
        (definition.persistProgress && (!definition.seekable || definition.pausedDomains.length != 0 ||
            definition.suspendedSystems.length != 0 || definition.pauseCinematicDomain ||
            definition.driveManualDomain)))
    {
        error = "invalid cutscene identity, presentation, segments or skip policy";
        return false;
    }

    bool[string] segmentIds;
    bool[string] cueIds;
    ulong total;
    foreach (segment; definition.segments)
    {
        if (!validIdentifier(segment.identifier) || segment.identifier in segmentIds ||
            segment.durationNanoseconds == 0 || segment.durationNanoseconds > ulong.max - total)
        {
            error = "invalid segment " ~ segment.identifier;
            return false;
        }
        segmentIds[segment.identifier] = true;
        total += segment.durationNanoseconds;
        ulong[string] ends;
        ulong[2][][ulong] animations;
        foreach (cue; segment.cues)
        {
            if (!validCue(cue) || cue.identifier in cueIds ||
                cue.startNanoseconds > segment.durationNanoseconds ||
                cue.durationNanoseconds > segment.durationNanoseconds - cue.startNanoseconds ||
                (definition.seekable && (cue.authoritative || cue.once || cue.after.length != 0 ||
                    (cue.kind != CutsceneCueKind.video && cue.kind != CutsceneCueKind.caption))))
            {
                error = "invalid cue " ~ cue.identifier ~ " in segment " ~ segment.identifier;
                return false;
            }
            ulong start = cue.startNanoseconds;
            foreach (dependency; cue.after)
            {
                auto end = dependency in ends;
                if (end is null)
                {
                    error = "unknown or forward completion dependency " ~ dependency;
                    return false;
                }
                if (*end > start)
                    start = *end;
            }
            if (cue.durationNanoseconds > segment.durationNanoseconds - start)
            {
                error = "cue does not fit after its dependencies " ~ cue.identifier;
                return false;
            }
            ulong end = start + cue.durationNanoseconds;
            if (cue.kind == CutsceneCueKind.animation)
            {
                foreach (range; animations.get(cue.entity, null))
                    if (start < range[1] && range[0] < end)
                    {
                        error = "animation overlaps another override for the same entity " ~ cue.identifier;
                        return false;
                    }
                animations[cue.entity] ~= [start, end];
            }
            ends[cue.identifier] = end;
            cueIds[cue.identifier] = true;
        }
    }
    foreach (cue; definition.completion)
    {
        if (!validCue(cue) || cue.identifier in cueIds || cue.kind != CutsceneCueKind.signal ||
            cue.startNanoseconds != 0 || cue.durationNanoseconds != 0 || cue.after.length != 0)
        {
            error = "invalid completion signal " ~ cue.identifier;
            return false;
        }
        cueIds[cue.identifier] = true;
    }
    return true;
}

private bool validCue(const CutsceneCue cue)
{
    if (!validIdentifier(cue.identifier) || cue.kind < CutsceneCueKind.min ||
        cue.kind > CutsceneCueKind.max || (cue.kind == CutsceneCueKind.signal && cue.authoritative && !cue.once) ||
        (cue.retain && !cue.authoritative) ||
        cue.fadeInNanoseconds > cue.durationNanoseconds ||
        cue.fadeOutNanoseconds > cue.durationNanoseconds - cue.fadeInNanoseconds)
        return false;
    if (cue.keys.length)
    {
        import std.algorithm : canFind;
        if (cue.kind != CutsceneCueKind.transform || !cue.authoritative || cue.entity ||
            cue.values.length || !cue.durationNanoseconds || !validIdentifier(cue.prefab) ||
            !validIdentifier(cue.localId) || !transformProperties.canFind(cue.target))
            return false;
        foreach (i, key; cue.keys)
            if (!isFinite(key.value) || key.timeNanoseconds > cue.durationNanoseconds ||
                (i && key.timeNanoseconds <= cue.keys[i-1].timeNanoseconds) ||
                key.interpolation < KeyInterpolation.min || key.interpolation > KeyInterpolation.max)
                return false;
        return true;
    }
    foreach (value; cue.values)
        if (!isFinite(value))
        return false;
    final switch (cue.kind)
    {
        case CutsceneCueKind.video:
        case CutsceneCueKind.audio:
            return cue.resource.length != 0 && cue.durationNanoseconds != 0;
        case CutsceneCueKind.scene:
            return (cue.resource.length != 0) != (cue.entity != 0) && cue.durationNanoseconds != 0;
        case CutsceneCueKind.animation:
            return cue.entity != 0 && cue.target.length != 0 && cue.durationNanoseconds != 0;
        case CutsceneCueKind.caption:
            if (cue.durationNanoseconds == 0 || cue.captions.length == 0)
                return false;
            bool[string] variants;
            foreach (caption; cue.captions)
            {
                string key = caption.language ~ (caption.accessibility ? ":caption" : ":subtitle");
                if (!validIdentifier(caption.language) || caption.text.length == 0 || key in variants)
                    return false;
                variants[key] = true;
            }
            return true;
        case CutsceneCueKind.signal:
            return cue.target.length != 0 && cue.durationNanoseconds == 0;
        case CutsceneCueKind.camera:
            return cue.target.length != 0 && cue.durationNanoseconds != 0;
        case CutsceneCueKind.shader:
            return cue.entity != 0 && cue.target.length != 0 && cue.values.length != 0 && cue.durationNanoseconds != 0;
        case CutsceneCueKind.ui:
            return cue.target.length != 0 && cue.durationNanoseconds != 0;
        case CutsceneCueKind.prefab:
            return cue.authoritative && validIdentifier(cue.resource) && cue.durationNanoseconds != 0;
        case CutsceneCueKind.transform:
            return cue.authoritative && cue.entity != 0 && cue.values.length == 10 && cue.durationNanoseconds != 0;
    }
}
