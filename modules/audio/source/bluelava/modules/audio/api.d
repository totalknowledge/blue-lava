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

/// One number of an effect, with the range the mixer offers.
struct AudioEffectSetting
{
    string key;
    string label;
    string unit;
    float minimum, maximum, initial;
}

struct AudioEffectKind
{
    string type;
    string label;
    immutable(AudioEffectSetting)[] settings;
}

/// The effects that a mix can use.
immutable AudioEffectKind[] audioEffectKinds = [
    AudioEffectKind("eq", "Equalizer", [
        AudioEffectSetting("low", "Low", "dB", -24, 24, 0),
        AudioEffectSetting("mid", "Mid", "dB", -24, 24, 0),
        AudioEffectSetting("high", "High", "dB", -24, 24, 0)]),
    AudioEffectKind("compressor", "Compressor", [
        AudioEffectSetting("threshold", "Threshold", "dB", -60, 0, -20),
        AudioEffectSetting("ratio", "Ratio", ": 1", 1, 20, 4),
        AudioEffectSetting("attack", "Attack", "ms", 1, 200, 10),
        AudioEffectSetting("release", "Release", "ms", 10, 2000, 150),
        AudioEffectSetting("makeup", "Make-up", "dB", 0, 24, 0)]),
    AudioEffectKind("reverb", "Reverb", [
        AudioEffectSetting("decay", "Decay", "s", 0.1, 10, 1.5),
        AudioEffectSetting("delay", "Pre-delay", "ms", 0, 100, 20),
        AudioEffectSetting("mix", "Mix", "%", 0, 100, 25)]),
    AudioEffectKind("limiter", "Limiter", [
        AudioEffectSetting("ceiling", "Ceiling", "dB", -24, 0, -1),
        AudioEffectSetting("release", "Release", "ms", 10, 1000, 50)]),
];

/// The kind of effect `type` names, or null for one that this version cannot play.
immutable(AudioEffectKind)* audioEffectKind(string type)
{
    foreach (ref kind; audioEffectKinds)
        if (kind.type == type)
            return &kind;
    return null;
}

struct AudioEffect
{
    string type;
    bool enabled = true;
    float[string] settings;
    /// The saved JSON of an effect that this version cannot play. It is kept, and passes sound unchanged.
    string unsupported;

    float setting(string key) const
    {
        if (auto found = key in settings)
            return *found;
        if (auto kind = audioEffectKind(type))
            foreach (setting; kind.settings)
                if (setting.key == key)
                    return setting.initial;
        return 0;
    }

    AudioEffect dup() const
    {
        AudioEffect copy = {type: type, enabled: enabled, unsupported: unsupported};
        foreach (key, value; settings)
            copy.settings[key] = value;
        return copy;
    }
}

/// The mix an author saved with the game. A group's sounds, and those of the groups that feed it, go
/// through its effects in order, then its level, then to its parent. Everything ends at the master:
/// its level, then its effects, so that a limiter there is last. Sounds of "master" join it directly.
///
/// The player's volume settings and the gains that scripts set multiply these levels. A group that the
/// mix does not name plays at full level into the master.
struct AudioMix
{
    float master = 1;
    float[string] groups;
    /// The group that each group feeds. The others feed the master.
    string[string] parents;
    /// The effects of each group and of "master", in the order that sound passes them.
    AudioEffect[][string] effects;

    float gain(string group) const
    {
        if (group == "master")
            return master;
        auto found = group in groups;
        return found is null ? 1 : *found;
    }

    /// Null for a group that feeds the master.
    string parent(string group) const
    {
        auto found = group in parents;
        return found is null || *found == "master" || !found.length ? null : *found;
    }

    /// Whether groups need to be mixed apart, and not only scaled.
    bool routed() const
    {
        foreach (group; parents.byKey)
            if (parent(group) !is null)
                return true;
        foreach (chain; effects.byValue)
            foreach (ref effect; chain)
                if (effect.enabled && !effect.unsupported.length)
                    return true;
        return false;
    }

    /// Whether sound of `group` reaches `target`, or is its own.
    bool feeds(string group, string target) const
    {
        foreach (_; 0 .. parents.length + 1)
        {
            if (group == target)
                return true;
            group = parent(group);
            if (group is null)
                return false;
        }
        return false;
    }

    /// The groups of a routing loop as "a → b → a", or null. A loop could never be heard or stop.
    string loop() const
    {
        foreach (start; parents.byKey)
        {
            string path = start, at = start;
            foreach (_; 0 .. parents.length)
            {
                at = parent(at);
                if (at is null)
                    break;
                path ~= " → " ~ at;
                if (at == start)
                    return path;
            }
        }
        return null;
    }

    AudioMix dup() const
    {
        AudioMix copy = {master: master};
        foreach (group, gain; groups)
            copy.groups[group] = gain;
        foreach (group, parent; parents)
            copy.parents[group] = parent;
        foreach (group, chain; effects)
            foreach (ref effect; chain)
                copy.effects[group] ~= effect.dup;
        return copy;
    }
}

/// Reads the text of a saved mix. Returns null, or why it cannot be used.
string parseAudioMix(string text, out AudioMix mix)
{
    import std.exception : enforce;
    import std.json : JSONType, JSONValue, parseJSON;
    import std.math : isFinite;

    static float number(const JSONValue value, string name)
    {
        double read = value.type == JSONType.float_ ? value.floating :
            value.type == JSONType.integer ? value.integer : double.nan;
        enforce(isFinite(cast(float) read), name ~ " must be a number");
        return cast(float) read;
    }
    static float level(const JSONValue value, string name)
    {
        float gain = number(value, name);
        enforce(gain >= 0, name ~ " must be 0 or more");
        return gain;
    }
    static AudioEffect[] chain(const JSONValue value, string owner)
    {
        enforce(value.type == JSONType.array, "the effects of " ~ owner ~ " are not a list");
        AudioEffect[] result;
        foreach (item; value.array)
        {
            auto type = item.type == JSONType.object ? "type" in item.object : null;
            enforce(type !is null && type.type == JSONType.string, "an effect of " ~ owner ~ " has no type");
            AudioEffect effect = {type: type.str};
            if (auto enabled = "enabled" in item.object)
            {
                enforce(enabled.type == JSONType.true_ || enabled.type == JSONType.false_,
                    "enabled of an effect of " ~ owner ~ " must be true or false");
                effect.enabled = enabled.type == JSONType.true_;
            }
            if (auto kind = audioEffectKind(effect.type))
                foreach (setting; kind.settings)
                {
                    auto saved = setting.key in item.object;
                    if (saved is null)
                        continue;
                    string name = setting.key ~ " of the " ~ effect.type ~ " of " ~ owner;
                    float amount = number(*saved, name);
                    enforce(amount >= setting.minimum && amount <= setting.maximum, name ~ " is out of range");
                    effect.settings[setting.key] = amount;
                }
            else
                effect.unsupported = item.toString();
            result ~= effect;
        }
        return result;
    }
    AudioMix read;
    try
    {
        JSONValue root = parseJSON(text);
        enforce(root.type == JSONType.object, "the mix is not a JSON object");
        auto version_ = "formatVersion" in root.object;
        enforce(version_ !is null && version_.type == JSONType.integer && version_.integer == 1,
            "the mix needs formatVersion 1");
        if (auto master = "master" in root.object)
            read.master = level(*master, "the master level");
        if (auto effects = "masterEffects" in root.object)
            read.effects["master"] = chain(*effects, "the master");
        if (auto groups = "groups" in root.object)
        {
            enforce(groups.type == JSONType.object, "groups is not a JSON object");
            foreach (name, group; groups.object)
            {
                enforce(name.length && name != "master", "a group cannot be named '" ~ name ~ "'");
                string owner = "group '" ~ name ~ "'";
                enforce(group.type == JSONType.object, owner ~ " is not a JSON object");
                auto gain = "gain" in group.object;
                read.groups[name] = gain is null ? 1 : level(*gain, "the level of " ~ owner);
                if (auto parent = "parent" in group.object)
                {
                    enforce(parent.type == JSONType.string && parent.str.length, "the parent of " ~ owner ~
                        " is not the name of a group");
                    if (parent.str != "master")
                        read.parents[name] = parent.str;
                }
                if (auto effects = "effects" in group.object)
                    read.effects[name] = chain(*effects, owner);
            }
        }
        if (string loop = read.loop())
            return "groups feed each other in a loop: " ~ loop;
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
    /// The mix to play through. With any group in `soloed`, only those and the groups that feed them are
    /// heard; `muted` always wins. Refuses a mix with a routing loop.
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
    assert(mix.gain("music") == 1 && mix.gain("master") == 1 && !mix.routed);
    assert(parseAudioMix(`{"formatVersion":1,"master":0.5,"groups":{"music":{"gain":0.25},"ui":{}}}`, mix) is null);
    assert(mix.gain("master") == 0.5f && mix.gain("music") == 0.25f && mix.gain("ui") == 1 && mix.gain("voice") == 1);
    assert(!mix.routed && mix.parent("music") is null);
    assert(parseAudioMix(`{"formatVersion":1,"masterEffects":[{"type":"limiter","ceiling":-3}],"groups":{
        "steps":{"parent":"effects"},"effects":{"parent":"world"},"ui":{"parent":"master"},
        "music":{"effects":[{"type":"eq","low":-6},{"type":"chorus","depth":[1]},{"type":"reverb","enabled":false}]}}}`,
        mix) is null);
    assert(mix.routed && mix.parent("ui") is null && mix.feeds("steps", "world") && !mix.feeds("world", "steps"));
    assert(mix.effects["master"][0].setting("ceiling") == -3 && mix.effects["master"][0].setting("release") == 50);
    auto chain = mix.dup.effects["music"];
    assert(chain.length == 3 && chain[0].setting("low") == -6 && !chain[2].enabled);
    assert(audioEffectKind("chorus") is null && chain[1].unsupported.length && !chain[0].unsupported.length);
    foreach (text; [`[]`, `{}`, `{"formatVersion":2}`, `{"formatVersion":1,"master":-1}`, `{"formatVersion":1,`,
        `{"formatVersion":1,"groups":{"music":0.5}}`, `{"formatVersion":1,"groups":{"music":{"gain":"loud"}}}`,
        `{"formatVersion":1,"groups":{"master":{"gain":1}}}`,
        `{"formatVersion":1,"masterEffects":[{"type":"limiter","ceiling":3}]}`,
        `{"formatVersion":1,"masterEffects":[{}]}`,
        `{"formatVersion":1,"groups":{"a":{"parent":"a"}}}`,
        `{"formatVersion":1,"groups":{"a":{"parent":"b"},"b":{"parent":"c"},"c":{"parent":"a"},"d":{"parent":"a"}}}`])
    {
        assert(parseAudioMix(text, mix).length && mix == AudioMix.init, text);
    }
}
