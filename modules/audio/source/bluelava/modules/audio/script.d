// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.audio.script;

import bluelava.core.context : EngineContext;
import bluelava.core.entity_model : Entity;
import bluelava.core.scripting;
import bluelava.core.scripting_runtime : scriptEventIntegers;
import bluelava.modules.audio.events;
import bluelava.modules.audio.api;
import bluelava.sulfur.native;
import std.conv : to;

final class ScriptAudioApi
{
    private EngineContext engine;

    this(EngineContext engine) { this.engine = engine; }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        auto source = new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64);
        auto handle = new ScriptSignature([SULFUR_EMBED_I64]);
        return [
            ScriptFunction(ScriptApiSurface.audio, "audio_source", source,
                &scriptCallTrampoline!(ScriptAudioApi, "source", "audio_source"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_listener",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptAudioApi, "listener", "audio_listener"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_play", handle,
                &scriptCallTrampoline!(ScriptAudioApi, "play", "audio_play"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_pause", handle,
                &scriptCallTrampoline!(ScriptAudioApi, "pause", "audio_pause"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_resume", handle,
                &scriptCallTrampoline!(ScriptAudioApi, "resume", "audio_resume"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_stop", handle,
                &scriptCallTrampoline!(ScriptAudioApi, "stop", "audio_stop"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_gain",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptAudioApi, "gain", "audio_gain"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_set_pitch",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptAudioApi, "setPitch", "audio_set_pitch"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_pitch",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_F64),
                &scriptCallTrampoline!(ScriptAudioApi, "pitch", "audio_pitch"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_set_playback_rate",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptAudioApi, "setPlaybackRate", "audio_set_playback_rate"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_group",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptAudioApi, "group", "audio_group"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_group_gain",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptAudioApi, "groupGain", "audio_group_gain"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_looping",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptAudioApi, "looping", "audio_looping"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_seek",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptAudioApi, "seek", "audio_seek"), self),
            ScriptFunction(ScriptApiSurface.audio, "audio_state",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptAudioApi, "state", "audio_state"), self),
        ];
    }

    private AudioCapability provider()
    {
        return cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
    }

    private Entity entityArgument(ref ScriptCall call)
    {
        ulong domainId, entityId;
        if (!call.expectArguments(2) || !call.identifier(0, domainId) || !call.identifier(1, entityId))
            return null;
        foreach (domain; engine.domains().enumerate())
        {
            Entity entity;
            if (domain.id() == domainId && domain.entities().lookup(entityId, entity))
                return entity;
        }
        call.failRuntime("unknown entity");
        return null;
    }

    private static sulfur_status result(ref ScriptCall call, AudioStatus status)
    {
        return status == AudioStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status source(ref ScriptCall call)
    {
        auto entity = entityArgument(call);
        if (entity is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        if (audio is null)
            return call.failRuntime("audio is unavailable");
        SoundHandle handle;
        auto status = audio.soundFor(entity.reference(), handle);
        if (status != AudioStatus.success)
            return call.failRuntime(to!string(status));
        if (handle.value > long.max)
            return call.failRuntime("sound identifier exceeds scripting integer range");
        return call.returnInteger(cast(long) handle.value);
    }

    sulfur_status listener(ref ScriptCall call)
    {
        auto entity = entityArgument(call);
        if (entity is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        return audio is null ? call.failRuntime("audio is unavailable") :
            result(call, audio.setListenerEntity(entity.reference()));
    }

    sulfur_status group(ref ScriptCall call)
    {
        SoundHandle handle;
        string name;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.text(1, name))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        return audio is null ? call.failRuntime("audio is unavailable") : result(call, audio.setGroup(handle, name));
    }

    sulfur_status groupGain(ref ScriptCall call)
    {
        ulong domainId;
        string name;
        double gain;
        if (!call.expectArguments(3) || !call.identifier(0, domainId) || !call.text(1, name) ||
            !call.floating(2, gain))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        if (audio is null)
            return call.failRuntime("audio is unavailable");
        foreach (domain; engine.domains().enumerate())
        {
            if (domain.id() == domainId)
                return result(call, audio.setGroupGain(domain.identifier(), name, cast(float) gain));
        }
        return call.failRuntime("unknown domain");
    }

    sulfur_status playback(string operation)(ref ScriptCall call)
    {
        SoundHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        return audio is null ? call.failRuntime("audio is unavailable") :
            result(call, __traits(getMember, audio, operation)(handle));
    }

    sulfur_status play(ref ScriptCall call) { return playback!"play"(call); }
    sulfur_status pause(ref ScriptCall call) { return playback!"pause"(call); }
    sulfur_status resume(ref ScriptCall call) { return playback!"resume"(call); }
    sulfur_status stop(ref ScriptCall call) { return playback!"stop"(call); }

    sulfur_status looping(ref ScriptCall call)
    {
        SoundHandle handle;
        long looping;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.integer(1, looping))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        return audio is null ? call.failRuntime("audio is unavailable") :
            result(call, audio.setLooping(handle, looping != 0));
    }

    sulfur_status seek(ref ScriptCall call)
    {
        SoundHandle handle;
        long frame;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.integer(1, frame))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (frame < 0)
            return call.failRuntime("source frame must be nonnegative");
        auto audio = provider();
        return audio is null ? call.failRuntime("audio is unavailable") :
            result(call, audio.seek(handle, cast(ulong) frame));
    }

    sulfur_status state(ref ScriptCall call)
    {
        SoundHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        if (audio is null)
            return call.failRuntime("audio is unavailable");
        SoundState state;
        auto status = audio.state(handle, state);
        return status == AudioStatus.success ? call.returnInteger(cast(long) state.state) :
            call.failRuntime(to!string(status));
    }

    sulfur_status pitch(ref ScriptCall call)
    {
        SoundHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        if (audio is null)
            return call.failRuntime("audio is unavailable");
        float value;
        auto status = audio.pitch(handle, value);
        return status == AudioStatus.success ? call.returnFloat(value) : call.failRuntime(to!string(status));
    }

    sulfur_status gain(ref ScriptCall call) { return setParameter!"setGain"(call); }
    sulfur_status setPitch(ref ScriptCall call) { return setParameter!"setPitch"(call); }
    sulfur_status setPlaybackRate(ref ScriptCall call) { return setParameter!"setPlaybackRate"(call); }

    private sulfur_status setParameter(string operation)(ref ScriptCall call)
    {
        SoundHandle handle;
        double value;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.floating(1, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto audio = provider();
        return audio is null ? call.failRuntime("audio is unavailable") :
            result(call, __traits(getMember, audio, operation)(handle, cast(float) value));
    }
}

ScriptEvent[] audioScriptEvents()
{
    return [ScriptEvent(ScriptApiSurface.audio, "audio_playback", &audioPlaybackEventType, &convertPlaybackEvent)];
}

private extern(C) sulfur_status convertPlaybackEvent(const(void)* payload, void*, sulfur_embed_value* argument) nothrow
{
    if (payload is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    auto event = cast(const(PlaybackEvent)*) payload;
    string[6] keys = ["domain", "entity", "generation", "sound", "kind", "frame"];
    ulong[6] values = [event.domainIdentifier, event.entityIdentifier, event.generation,
        event.sound.value, event.kind, event.frame];
    return scriptEventIntegers(keys[], values[], argument);
}
