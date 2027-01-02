// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.audio.sulfur_provider_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.module_descriptors;
import bluelava.modules.audio.api;
import bluelava.modules.audio.sulfur_provider;

unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    assert(engine !is null);
    scope (exit) engine.destroy();
    assert(engine.modules().registerDescriptor(sulfurAudioModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    engine.modules().activateCapabilities([audioCapability]);
    auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
    assert(audio !is null);
    DomainConfig config;
    config.identifier = "offline";
    config.name = "Offline";
    config.description = "Offline audio";
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    assert(domain.start() == DomainStatus.success);
    assert(audio.setListener(config.identifier, AudioListenerComponent.init) == AudioStatus.success);
    assert(audio.setGroupGain(config.identifier, "music", 0.5) == AudioStatus.success);
    float[] samples;
    assert(audio.render(config.identifier, 1024, samples) == AudioStatus.success);
    assert(samples.length == 2048);
    foreach (sample; samples)
        assert(sample == 0);
    assert(domain.pause() == DomainStatus.success);
    assert(audio.render(config.identifier, 32, samples) == AudioStatus.unavailable);
    assert(domain.resume() == DomainStatus.success);
    assert(audio.render(config.identifier, 32, samples) == AudioStatus.success);
    assert(domain.stop() == DomainStatus.success);
    assert(audio.render(config.identifier, 32, samples) == AudioStatus.notFound);
}

import bluelava.core.resource;
import bluelava.sulfur.native;

private final class SampleProvider : ResourceProvider
{
    size_t loads;
    bool exists(ResourceId id) { return id.value == "sample" || id.value == "sample-44100"; }
    ResourceMetadata metadata(ResourceId id)
    {
        ResourceMetadata info;
        info.identifier = id;
        return info;
    }
    OwnedResource retrieve(ResourceId id)
    {
        ++loads;
        const(ubyte)[] header = [
            0x52, 0x49, 0x46, 0x46, 0x24, 0x02, 0, 0, 0x57, 0x41, 0x56, 0x45,
            0x66, 0x6d, 0x74, 0x20, 16, 0, 0, 0, 1, 0, 1, 0,
            0x80, 0xbb, 0, 0, 0, 0x77, 1, 0, 2, 0, 16, 0,
            0x64, 0x61, 0x74, 0x61, 0, 2, 0, 0,
        ];
        auto bytes = header.dup;
        if (id.value == "sample-44100")
        {
            bytes[24 .. 28] = [0x44, 0xac, 0, 0];
            bytes[28 .. 32] = [0x88, 0x58, 1, 0];
        }
        foreach (index; 0 .. 256)
            bytes ~= [cast(ubyte) 0x00, cast(ubyte) 0x30];
        OwnedResource result;
        result.identifier = id;
        result.bytes = bytes.idup;
        return result;
    }
    void release(ResourceId id) {}
    void destroy() {}
}

private extern(C) sulfur_event_flow countEvents(const(void)* payload, void* user)
{
    auto event = cast(const(PlaybackEvent)*) payload;
    if (event.kind == PlaybackEventKind.started)
        ++*cast(uint*) user;
    return SULFUR_EVENT_CONTINUE;
}

unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.server);
    auto provider = new SampleProvider;
    assert(engine.resources().add("audio-test", provider));
    assert(engine.modules().registerDescriptor(sulfurAudioModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([audioCapability]) == ModuleActivationStatus.success);
    auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
    DomainConfig config;
    config.identifier = "audio-test";
    config.name = "Independent voices";
    config.description = "Offline playback of cached audio";
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    assert(domain.start() == DomainStatus.success);
    uint started;
    sulfur_event_subscription subscription;
    assert(engine.registerEvent(&audioPlaybackEventType, 0, &countEvents, &started, &subscription) ==
        SULFUR_STATUS_SUCCESS);
    scope (exit) engine.unregisterEvent(subscription);

    SoundSourceComponent description;
    description.resource = "audio-test://sample";
    SoundHandle first, second, streaming;
    assert(audio.createSound(config.identifier, description, first) == AudioStatus.success);
    description.spatial = true;
    assert(audio.createSound(config.identifier, description, second) == AudioStatus.success);
    description.spatial = false;
    assert(provider.loads == 1);
    description.streaming = true;
    assert(audio.createSound(config.identifier, description, streaming) == AudioStatus.success);
    assert(first != second && second != streaming);
    assert(provider.loads == 2);
    assert(audio.play(first) == AudioStatus.success);
    float[] samples;
    assert(audio.render(config.identifier, 128, samples) == AudioStatus.success);
    import std.algorithm.searching : any;
    assert(samples.any!(sample => sample != 0));
    SoundState state;
    assert(audio.state(second, state) == AudioStatus.success && state.state == PlaybackState.stopped);
    assert(audio.setGroup(first, "dialogue") == AudioStatus.success);
    assert(audio.setGroupGain(config.identifier, "dialogue", 0) == AudioStatus.success);
    assert(audio.seek(first, 16) == AudioStatus.success);
    assert(audio.render(config.identifier, 32, samples) == AudioStatus.success);
    assert(audio.render(config.identifier, 32, samples) == AudioStatus.success);
    assert(!samples.any!(sample => sample != 0));
    assert(audio.setGroupGain(config.identifier, "dialogue", 1) == AudioStatus.success);
    assert(audio.render(config.identifier, 32, samples) == AudioStatus.success);
    assert(samples.any!(sample => sample != 0));
    PropertyValue preference;
    preference.kind = PropertyValueKind.floatingPoint;
    preference.floatingValue = 0.5;
    assert(engine.configuration().setUserPreference(settingAudioMasterVolume, preference).ok());
    float gain;
    assert(audio.masterGain(gain) == AudioStatus.success && gain == 0.5f);
    preference.kind = PropertyValueKind.boolean;
    preference.booleanValue = true;
    assert(engine.configuration().setUserPreference(settingAudioMasterMuted, preference).ok());
    assert(audio.masterGain(gain) == AudioStatus.success && gain == 0.0f);
    assert(engine.configuration().restoreDefault(settingAudioMasterMuted).ok());
    assert(audio.masterGain(gain) == AudioStatus.success && gain == 0.5f);
    assert(engine.configuration().restoreDefault(settingAudioMasterVolume).ok());
    assert(audio.play(streaming) == AudioStatus.success);
    assert(audio.render(config.identifier, 512, samples) == AudioStatus.success);
    assert(engine.dispatchEvents() == SULFUR_STATUS_SUCCESS);
    assert(started == 2);
    assert(audio.destroySound(first) == AudioStatus.success);
    assert(audio.play(first) == AudioStatus.notFound);
}

unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    assert(engine.resources().add("audio-test", new SampleProvider));
    assert(engine.modules().registerDescriptor(sulfurAudioModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([audioCapability]) == ModuleActivationStatus.success);
    auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
    DomainConfig config;
    config.identifier = "resampled";
    config.name = "Resampled playback";
    config.description = "Offline playback of a 44.1 kHz clip";
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    assert(domain.start() == DomainStatus.success);
    SoundSourceComponent description;
    description.resource = "audio-test://sample-44100";
    description.pitch = 0.75f;
    SoundHandle sound;
    assert(audio.createSound(config.identifier, description, sound) == AudioStatus.success);
    float pitch;
    assert(audio.pitch(sound, pitch) == AudioStatus.success && pitch == 0.75f);
    assert(audio.setPitch(sound, 1.25f) == AudioStatus.success);
    assert(audio.setPitch(sound, 0) == AudioStatus.invalid);
    assert(audio.pitch(sound, pitch) == AudioStatus.success && pitch == 1.25f);
    assert(audio.setPlaybackRate(sound, 1) == AudioStatus.success);
    assert(audio.pitch(sound, pitch) == AudioStatus.success && pitch == 1);
    assert(audio.play(sound) == AudioStatus.success);
    float[] samples;
    assert(audio.render(config.identifier, 128, samples) == AudioStatus.success);
    import std.algorithm.searching : any;
    assert(samples.any!(sample => sample != 0));
}

/// A game's own files, with a saved mix that the test can change.
private final class MixProvider : ResourceProvider
{
    string mix;
    bool exists(ResourceId id) { return mix.length && id.value == "@audio:mix.json"; }
    ResourceMetadata metadata(ResourceId id)
    {
        ResourceMetadata info;
        info.identifier = id;
        return info;
    }
    OwnedResource retrieve(ResourceId id)
    {
        OwnedResource result;
        result.identifier = id;
        result.bytes = cast(immutable(ubyte)[]) mix;
        return result;
    }
    void release(ResourceId id) {}
    void destroy() {}
}

private float loudest(const float[] samples)
{
    import std.math : abs;
    float peak = 0;
    foreach (sample; samples)
        if (abs(sample) > peak)
            peak = abs(sample);
    return peak;
}

private bool near(float left, float right)
{
    import std.math : isClose;
    return isClose(left, right, 1e-3, 1e-4);
}

// The saved mix is a layer under the player's volumes and the gains of scripts.
unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.server);
    auto game = new MixProvider;
    assert(engine.resources().add("audio-test", new SampleProvider));
    assert(engine.resources().add("game", game));
    assert(engine.modules().registerDescriptor(sulfurAudioModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([audioCapability]) == ModuleActivationStatus.success);
    auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
    DomainConfig config;
    config.identifier = config.name = config.description = "mixed";
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);

    // Plays a music loop and a UI sound in a new run of the domain.
    SoundHandle music, click;
    void start()
    {
        assert(domain.start() == DomainStatus.success);
        SoundSourceComponent source;
        source.resource = "audio-test://sample";
        source.looping = true;
        source.group = "music";
        assert(audio.createSound(config.identifier, source, music) == AudioStatus.success);
        source.group = "ui";
        assert(audio.createSound(config.identifier, source, click) == AudioStatus.success);
    }
    float heard(SoundHandle[] playing...)
    {
        float[] samples;
        // A changed gain is reached over the next block.
        assert(audio.render(config.identifier, 512, samples) == AudioStatus.success);
        foreach (sound; playing)
            assert(audio.play(sound) == AudioStatus.success);
        assert(audio.render(config.identifier, 512, samples) == AudioStatus.success);
        foreach (sound; playing)
            assert(audio.stop(sound) == AudioStatus.success);
        return samples.loudest;
    }

    start();
    float full = heard(music);
    assert(full > 0.1 && near(heard(click), full) && near(heard(music, click), 2 * full));
    assert(domain.stop() == DomainStatus.success);

    game.mix = `{"formatVersion":1,"master":0.5,"groups":{"music":{"gain":0.5}}}`;
    start();
    assert(near(heard(music), full / 4) && near(heard(click), full / 2));
    assert(near(heard(music, click), full * 3 / 4));
    float gain;
    assert(audio.groupGain(config.identifier, "music", gain) == AudioStatus.success && gain == 1);
    assert(audio.groupGain(config.identifier, "master", gain) == AudioStatus.success && gain == 1);
    assert(audio.masterGain(gain) == AudioStatus.success && gain == 1);
    assert(audio.setGroupGain(config.identifier, "music", 0.5) == AudioStatus.success);
    assert(near(heard(music), full / 8));
    assert(audio.groupGain(config.identifier, "music", gain) == AudioStatus.success && gain == 0.5);
    assert(audio.setGlobalGroupGain("ui", 0.5) == AudioStatus.success);
    assert(near(heard(click), full / 4));
    assert(audio.setMasterGain(0.5) == AudioStatus.success);
    assert(near(heard(click), full / 8));
    assert(audio.masterGain(gain) == AudioStatus.success && gain == 0.5);
    assert(audio.setMasterGain(1) == AudioStatus.success);
    assert(audio.setGlobalGroupGain("ui", 1) == AudioStatus.success);
    assert(domain.stop() == DomainStatus.success);

    // A damaged mix is reported and the game plays as if it had none.
    game.mix = `{"formatVersion":1,"master":`;
    start();
    assert(near(heard(click), full));
}

// An audition meters each group before they are mixed, and leaves the running game alone.
unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.server);
    assert(engine.resources().add("audio-test", new SampleProvider));
    assert(engine.modules().registerDescriptor(sulfurAudioModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([audioCapability]) == ModuleActivationStatus.success);
    auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
    auto audition = cast(AudioMixAudition) audio;
    SoundSourceComponent source;
    source.resource = "audio-test://sample";
    source.group = "music";
    source.looping = true;
    SoundHandle music, click;
    assert(audition.createAuditionSound(source, music) == AudioStatus.unavailable);
    assert(audition.beginAudition(false) == AudioStatus.success);
    assert(audition.createAuditionSound(source, music) == AudioStatus.success);
    source.group = "ui";
    source.looping = false;
    assert(audition.createAuditionSound(source, click) == AudioStatus.success);

    float[] samples = new float[2 * 1000];
    float mixed()
    {
        // A changed gain is reached over the next block.
        assert(audition.renderAudition(samples) == AudioStatus.success);
        assert(audition.renderAudition(samples) == AudioStatus.success);
        return samples.loudest;
    }
    assert(mixed() == 0 && audition.auditionLevel("music").peak == 0);
    assert(audio.play(music) == AudioStatus.success);
    float full = mixed();
    assert(full > 0.1 && near(audition.auditionLevel("music").peak, full));
    assert(audition.auditionLevel("ui").peak == 0 && near(audition.auditionLevel("master").peak, full));

    // The UI sound plays over the loop and then ends, which nobody has to hear about.
    assert(audio.play(click) == AudioStatus.success);
    assert(audition.renderAudition(samples) == AudioStatus.success && near(samples.loudest, 2 * full));
    SoundState state;
    assert(audio.state(click, state) == AudioStatus.success && state.state != PlaybackState.playing);

    AudioMix mix;
    mix.master = 0.5;
    mix.groups["music"] = 0.5;
    assert(audition.setAuditionMix(mix, null, null) == AudioStatus.success);
    assert(near(mixed(), full / 4));
    assert(audition.setAuditionMix(mix, ["music"], null) == AudioStatus.success && mixed() == 0);
    assert(audition.setAuditionMix(mix, null, ["ui"]) == AudioStatus.success && mixed() == 0);
    assert(audition.setAuditionMix(mix, null, ["music"]) == AudioStatus.success && near(mixed(), full / 4));
    assert(audition.setAuditionMix(mix, ["music"], ["music"]) == AudioStatus.success && mixed() == 0);

    // The clip light stays on until it is cleared.
    assert(!audition.auditionLevel("music").clipped);
    mix.groups["music"] = 2 / full;
    assert(audition.setAuditionMix(mix, null, null) == AudioStatus.success && mixed() > 0.9);
    mix.groups["music"] = 0;
    assert(audition.setAuditionMix(mix, null, null) == AudioStatus.success && mixed() == 0);
    assert(audition.auditionLevel("music").clipped && !audition.auditionLevel("ui").clipped);
    audition.clearAuditionClips();
    assert(!audition.auditionLevel("music").clipped);
    foreach (_; 0 .. 200)
        cast(void) mixed();
    assert(audition.auditionLevel("music").peak < 0.001);

    audition.endAudition();
    assert(audio.play(music) == AudioStatus.notFound && audition.auditionLevel("master") == AudioLevel.init);
    assert(audition.renderAudition(samples) == AudioStatus.unavailable);
}
