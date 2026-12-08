// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.script;

import bluelava.core.scripting;
import bluelava.core.scripting_runtime : integerPair, textPair;
import bluelava.modules.video.api;
import bluelava.modules.video.events : videoEventType;
import bluelava.sulfur.native;
import std.conv : to;

final class VideoScript
{
    private VideoCapability video;

    this(VideoCapability video) { this.video = video; }

    ScriptBindings bindings()
    {
        void* self = cast(void*) this;
        ScriptFunction[] functions = [
            ScriptFunction(ScriptApiSurface.video, "video_exists",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(VideoScript, "exists", "video_exists"), self),
            ScriptFunction(ScriptApiSurface.video, "video_create_timed",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_I64, SULFUR_EMBED_I64],
                    SULFUR_EMBED_I64), &scriptCallTrampoline!(VideoScript, "create!true", "video_create_timed"), self),
            ScriptFunction(ScriptApiSurface.video, "video_speed",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(VideoScript, "speed", "video_speed"), self),
            ScriptFunction(ScriptApiSurface.video, "video_loop",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(VideoScript, "loop", "video_loop"), self),
            ScriptFunction(ScriptApiSurface.video, "video_create",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(VideoScript, "create!false", "video_create"), self),
        ];
        static foreach (name; ["play", "pause", "resume", "stop", "restart", "step", "destroy"])
            functions ~= ScriptFunction(ScriptApiSurface.video, "video_" ~ name, new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(VideoScript, "command!\"" ~ name ~ "\"", "video_" ~ name), self);
        static foreach (name; ["seek", "advance"])
            functions ~= ScriptFunction(ScriptApiSurface.video, "video_" ~ name,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(VideoScript, "timedCommand!\"" ~ name ~ "\"", "video_" ~ name), self);
        static foreach (name; ["state", "positionNanoseconds", "durationNanoseconds"])
            functions ~= ScriptFunction(ScriptApiSurface.video, "video_" ~ name,
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(VideoScript, "inspect!\"" ~ name ~ "\"", "video_" ~ name), self);
        return ScriptBindings(functions, [ScriptEvent(ScriptApiSurface.video, "video_playback",
            &videoEventType, &convertVideoEvent)]);
    }

    sulfur_status create(bool timed)(ref ScriptCall call)
    {
        VideoDescription description;
        long muted;
        if (!call.expectArguments(timed ? 4 : 3) || !call.text(0, description.resource) || !call.text(1, description.domain) ||
            !call.integer(2, muted) || (muted != 0 && muted != 1))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        description.configuration.muted = muted != 0;
        static if (timed)
        {
            long timing;
            if (!call.integer(3, timing) || timing < VideoTiming.min || timing > VideoTiming.max)
                return SULFUR_STATUS_INVALID_ARGUMENT;
            description.configuration.timing = cast(VideoTiming) timing;
        }
        VideoHandle handle;
        auto status = video.create(description, handle);
        return status == VideoStatus.success ? call.returnInteger(cast(long) handle.value) : result(call, status);
    }

    sulfur_status exists(ref ScriptCall call)
    {
        string resource;
        if (!call.expectArguments(1) || !call.text(0, resource))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(video.resourceAvailable(resource) ? 1 : 0);
    }

    sulfur_status speed(ref ScriptCall call)
    {
        VideoHandle handle;
        double speed;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.floating(1, speed))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return result(call, video.setSpeed(handle, speed));
    }

    sulfur_status loop(ref ScriptCall call)
    {
        VideoHandle handle;
        long enabled, start, end;
        if (!call.expectArguments(4) || !call.identifier(0, handle.value) || !call.integer(1, enabled) ||
            !call.integer(2, start) || !call.integer(3, end) || (enabled != 0 && enabled != 1) || start < 0 || end < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return result(call, video.setLoop(handle, enabled != 0, cast(ulong) start, cast(ulong) end));
    }

    sulfur_status command(string name)(ref ScriptCall call)
    {
        VideoHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return result(call, __traits(getMember, video, name)(handle));
    }

    sulfur_status timedCommand(string name)(ref ScriptCall call)
    {
        VideoHandle handle;
        long time;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.integer(1, time) || time < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return result(call, __traits(getMember, video, name)(handle, cast(ulong) time));
    }

    sulfur_status inspect(string field)(ref ScriptCall call)
    {
        VideoHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        VideoPlayback playback;
        auto status = video.inspect(handle, playback);
        if (status != VideoStatus.success)
            return result(call, status);
        return call.returnInteger(to!long(__traits(getMember, playback, field)));
    }

    private static sulfur_status result(ref ScriptCall call, VideoStatus status)
    {
        return status == VideoStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }
}

private extern(C) sulfur_status convertVideoEvent(const(void)* payload, void*, sulfur_embed_value* argument) nothrow
{
    if (payload is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    auto event = cast(const(VideoEvent)*) payload;
    sulfur_embed_pair[8] fields = [
        integerPair("kind", event.kind),
        integerPair("handle", event.handle.value),
        textPair("resource", event.resource),
        integerPair("domain", event.domainIdentifier),
        integerPair("entity", event.entityIdentifier),
        integerPair("position", event.positionNanoseconds),
        integerPair("state", event.state),
        integerPair("status", event.status),
    ];
    sulfur_embed_value value;
    value.kind = SULFUR_EMBED_MAP;
    value.as.map.items = fields.ptr;
    value.as.map.count = fields.length;
    try
    {
        return sulfur_embed_value_retain(&value, argument);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}
