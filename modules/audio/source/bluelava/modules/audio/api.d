// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.audio.api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.types : Component, Editable;
import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode;

/// While active the movie clock owns the mixer instead of the playback device.
interface GameAudioCapture
{
    void movieMode(bool enabled);
    bool mixMovieBlock(float[] stereo);
}

enum audioCapability = "bluelava.audio";

enum AudioStatus { success, notFound, invalid, unavailable, failed }
enum PlaybackState { stopped, scheduled, playing, paused }
enum PlaybackEventKind { started, paused, resumed, stopped, ended }

struct SoundHandle { ulong value; }

@Component("bluelava.audio.source")
struct SoundSourceComponent
{
    @Editable string resource;
    @Editable string group = "effects";
    @Editable bool spatial;
    @Editable bool streaming;
    @Editable bool looping;
    @Editable bool autoplay;
    @Editable float gain = 1;
    @Editable float pitch = 1;
    @Editable double x = 0, y = 0, z = 0;
}

@Component("bluelava.audio.listener")
struct AudioListenerComponent
{
    @Editable bool enabled = true;
    @Editable bool followScene;
    @Editable bool camera;
    @Editable double x = 0, y = 0, z = 0;
    @Editable double rotationX = 0, rotationY = 0, rotationZ = 0, rotationW = 1;
}

struct SoundState
{
    PlaybackState state;
    ulong frame, playedFrames, durationFrames, starvedFrames;
    bool ended;
}

struct PlaybackEvent
{
    ulong contextIdentifier, domainIdentifier, entityIdentifier;
    uint generation;
    SoundHandle sound;
    PlaybackEventKind kind;
    ulong frame;
}

interface AudioCapability
{
    /// Plays a non-spatial effect on the UI bus and releases it on completion, even outside a game.
    AudioStatus playUiSound(string resource);
    /// Creates a non-spatial sound on the UI bus (even outside a game) owned by the caller so it
    /// can observe state, stop playback, and release it with `destroySound`.
    AudioStatus createUiSound(string resource, out SoundHandle sound);
    /// True while an effect is playing or its final samples are queued for output.
    bool uiSoundPending();
    AudioStatus createSound(string domain, SoundSourceComponent description, out SoundHandle sound);
    AudioStatus destroySound(SoundHandle sound);
    AudioStatus soundFor(EntityReference entity, out SoundHandle sound);
    AudioStatus play(SoundHandle sound);
    AudioStatus pause(SoundHandle sound);
    AudioStatus resume(SoundHandle sound);
    AudioStatus stop(SoundHandle sound);
    AudioStatus seek(SoundHandle sound, ulong sourceFrame);
    AudioStatus setLooping(SoundHandle sound, bool looping);
    AudioStatus setGain(SoundHandle sound, float gain);
    AudioStatus setPitch(SoundHandle sound, float pitch);
    AudioStatus pitch(SoundHandle sound, out float pitch);
    AudioStatus setPlaybackRate(SoundHandle sound, float rate);
    AudioStatus state(SoundHandle sound, out SoundState state);
    AudioStatus setGroupGain(string domain, string group, float gain);
    AudioStatus groupGain(string domain, string group, out float gain);
    AudioStatus setGlobalGroupGain(string group, float gain);
    AudioStatus setMasterGain(float gain);
    AudioStatus masterGain(out float gain);
    AudioStatus setMasterMuted(bool muted);
    bool isMasterMuted();
    AudioStatus setGroup(SoundHandle sound, string group);
    AudioStatus setListener(string domain, AudioListenerComponent listener);
    AudioStatus setListenerEntity(EntityReference entity);
    AudioStatus setSceneListener(string domain, SceneInstanceHandle instance, SceneNode occurrence, bool camera);
    AudioStatus render(string domain, size_t frames, out float[] stereoSamples);
}
