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

/// Where a game keeps its saved mix.
enum audioMixResource = "game://@audio:mix.json";

/// The levels an author saved with the game. The player's volume settings and the gains that
/// scripts set multiply them, and a group that the mix does not name plays at full level.
struct AudioMix
{
    float master = 1;
    float[string] groups;

    float gain(string group) const
    {
        if (group == "master")
            return master;
        auto found = group in groups;
        return found is null ? 1 : *found;
    }
}

/// Reads the text of a saved mix. Returns null, or why it cannot be used.
string parseAudioMix(string text, out AudioMix mix)
{
    import std.json : JSONType, JSONValue, parseJSON;
    import std.math : isFinite;

    static bool level(const JSONValue value, out float gain)
    {
        double number = value.type == JSONType.float_ ? value.floating :
            value.type == JSONType.integer ? value.integer : double.nan;
        gain = cast(float) number;
        return isFinite(gain) && gain >= 0;
    }
    AudioMix read;
    try
    {
        JSONValue root = parseJSON(text);
        if (root.type != JSONType.object)
            return "the mix is not a JSON object";
        auto version_ = "formatVersion" in root.object;
        if (version_ is null || version_.type != JSONType.integer || version_.integer != 1)
            return "the mix needs formatVersion 1";
        if (auto master = "master" in root.object)
            if (!level(*master, read.master))
                return "the master level must be 0 or more";
        if (auto groups = "groups" in root.object)
        {
            if (groups.type != JSONType.object)
                return "groups is not a JSON object";
            foreach (name, group; groups.object)
            {
                float gain = 1;
                if (!name.length || name == "master")
                    return "a group cannot be named '" ~ name ~ "'";
                if (group.type != JSONType.object)
                    return "group '" ~ name ~ "' is not a JSON object";
                if (auto value = "gain" in group.object)
                    if (!level(*value, gain))
                        return "the level of group '" ~ name ~ "' must be 0 or more";
                read.groups[name] = gain;
            }
        }
    }
    catch (Exception ex)
        return ex.msg;
    mix = read;
    return null;
}

/// The loudest recent sample of one group or the master, where 1 is full scale.
struct AudioLevel
{
    float peak = 0;
    /// Went over full scale since the audition began or `clearAuditionClips`.
    bool clipped;
}

/// Plays sounds through a mix that is being edited, apart from the game's domains. Nothing here
/// changes the mix or the volumes of the running game.
interface AudioMixAudition
{
    /// Starts an empty audition. Without `output` the caller takes the sound from `renderAudition`.
    AudioStatus beginAudition(bool output = true);
    void endAudition();
    /// The levels to play at. With any group in `soloed`, only those are heard; `muted` always wins.
    AudioStatus setAuditionMix(const AudioMix mix, const string[] muted, const string[] soloed);
    /// Creates a stopped sound in its group, without position. `AudioCapability` plays and destroys it.
    AudioStatus createAuditionSound(SoundSourceComponent description, out SoundHandle sound);
    /// The level of `group`, or of everything for "master".
    AudioLevel auditionLevel(string group);
    void clearAuditionClips();
    /// Mixes the next stereo samples of an audition without output.
    AudioStatus renderAudition(float[] stereo);
}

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

unittest
{
    AudioMix mix;
    assert(mix.gain("music") == 1 && mix.gain("master") == 1);
    assert(parseAudioMix(`{"formatVersion":1,"master":0.5,"groups":{"music":{"gain":0.25},"ui":{}}}`, mix) is null);
    assert(mix.gain("master") == 0.5f && mix.gain("music") == 0.25f && mix.gain("ui") == 1 && mix.gain("voice") == 1);
    foreach (text; [`[]`, `{}`, `{"formatVersion":2}`, `{"formatVersion":1,"master":-1}`, `{"formatVersion":1,`,
        `{"formatVersion":1,"groups":{"music":0.5}}`, `{"formatVersion":1,"groups":{"music":{"gain":"loud"}}}`,
        `{"formatVersion":1,"groups":{"master":{"gain":1}}}`])
    {
        assert(parseAudioMix(text, mix).length && mix == AudioMix.init, text);
    }
}
