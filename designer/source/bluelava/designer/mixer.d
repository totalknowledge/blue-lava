// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Audio mixer dialog: one row for each group of the open project, whose sounds play together
/// through the mix being edited. Only levels, routing and effects are saved. Mute, Solo and the sounds that are
/// playing belong to the audition and end with the dialog.
module bluelava.designer.mixer;

import bluelava.designer.edit_history : FileState, captureFiles;
import bluelava.designer.json_text : member, prettyJson, removeMember, setMember;
import bluelava.designer.pages;
import bluelava.designer.projects : CompositionNodeKind, ProjectComposition, audioSourceComponentType,
    projectAudioResources;
import bluelava.modules.audio.api;
import bluelava.modules.ui.api;
import std.algorithm.comparison : clamp;
import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : join;
import std.conv : to;
import std.json : JSONOptions, JSONType, JSONValue, parseJSON;
import std.math : round;
import std.path : buildPath;

/// The group that plays the sounds of the game's interfaces.
private enum uiGroup = "ui";

string mixPath(string sourceRoot)
{
    return buildPath(sourceRoot, "audio", "mix.json");
}

private void setChain(ref JSONValue owner, string key, const AudioEffect[] chain)
{
    if (!chain.length)
        return removeMember(owner, key);
    JSONValue[] list;
    foreach (ref effect; chain)
    {
        JSONValue item = parseJSON(effect.unsupported.length ? effect.unsupported : "{}",
            JSONOptions.preserveObjectOrder);
        setMember(item, "type", JSONValue(effect.type));
        if (effect.enabled)
            removeMember(item, "enabled");
        else
            setMember(item, "enabled", JSONValue(false));
        if (auto kind = audioEffectKind(effect.type))
            foreach (setting; kind.settings)
            {
                double value = round(effect.setting(setting.key) * 1000.0) / 1000;
                // A whole number reads better without the exponent that the JSON writer gives it.
                setMember(item, setting.key, value == round(value) ? JSONValue(cast(long) value) : JSONValue(value));
            }
        list ~= item;
    }
    setMember(owner, key, JSONValue(list));
}

/// Writes the levels, routing and effects over the saved text, keeping anything else the file holds.
string audioMixText(string saved, const AudioMix mix)
{
    static double level(float gain) { return round(gain * 10_000.0) / 10_000; }
    AudioMix ignored;
    JSONValue root = parseJSON(parseAudioMix(saved, ignored) is null ? saved : "{}",
        JSONOptions.preserveObjectOrder);
    setMember(root, "formatVersion", JSONValue(1));
    setMember(root, "master", JSONValue(level(mix.master)));
    setChain(root, "masterEffects", mix.effects.get("master", null));
    JSONValue groups = parseJSON("{}", JSONOptions.preserveObjectOrder);
    auto previous = member(root, "groups");
    foreach (name; mix.groups.keys.sort)
    {
        auto kept = previous is null ? null : member(*previous, name);
        JSONValue group = kept is null ? parseJSON("{}", JSONOptions.preserveObjectOrder) : *kept;
        setMember(group, "gain", JSONValue(level(mix.groups[name])));
        if (string parent = mix.parent(name))
            setMember(group, "parent", JSONValue(parent));
        else
            removeMember(group, "parent");
        setChain(group, "effects", mix.effects.get(name, null));
        setMember(groups, name, group);
    }
    setMember(root, "groups", groups);
    return prettyJson(root) ~ "\n";
}

/// Something a group can play in the mixer.
private struct MixerSound
{
    string label;
    SoundSourceComponent source;
}

private final class MixerGroup
{
    string name;
    /// Named by an audio source or the interfaces, and not only by the saved mix.
    bool used;
    MixerSound[] sounds;
    size_t chosen;
    bool muted, soloed;
    SoundHandle playing;
    UiControlHandle row;
    /// What the meter shows, so that it is changed only when it moves.
    int meter = -1;
    bool clipped;
}

final class AudioMixer
{
    private UiCapability ui;
    private AudioMixAudition audition;
    private AudioCapability audio;
    private MixerGroup[] groups;
    private MixerGroup master;
    private AudioMix mix;
    private string path;
    private string[] sounds;
    private bool opened, heard;
    /// The group whose routing and effects show, or `size_t.max` for the master, and the chosen effect.
    private size_t chosen, effect;
    private size_t effectRows;
    private UiControlHandle[] settingRows;

    this(UiCapability ui)
    {
        this.ui = ui;
    }

    /// Without a provider the levels can be edited and saved, and nothing plays.
    void attach(AudioCapability audio)
    {
        this.audio = audio;
        audition = cast(AudioMixAudition) audio;
    }

    bool open() const { return opened; }

    /// Fills the dialog from the project's audio sources and its saved mix, starting at `focus`.
    void show(const ProjectComposition composition, string focus)
    {
        import std.file : exists, readText;

        close();
        opened = true;
        path = mixPath(composition.sourceRoot);
        sounds = projectAudioResources(composition.sourceRoot);
        mix = AudioMix.init;
        master = new MixerGroup;
        master.name = "master";
        string problem;
        bool saved = exists(path);
        if (saved)
        {
            try
                problem = parseAudioMix(readText(path), mix);
            catch (Exception ex)
                problem = ex.msg;
        }

        MixerGroup[string] found;
        MixerGroup group(string name)
        {
            return found.require(name, { auto made = new MixerGroup; made.name = name; return made; }());
        }
        foreach (node; composition.nodes)
        {
            if (node.kind != CompositionNodeKind.component || node.name != audioSourceComponentType)
                continue;
            auto source = readSource(node.properties);
            // A source without a group of its own follows the master level alone.
            if (!source.group.length || source.group == "master")
                continue;
            auto owner = group(source.group);
            owner.used = true;
            if (!source.resource.length)
                continue;
            string entity = node.parent < composition.nodes.length ? composition.nodes[node.parent].name : "";
            owner.sounds ~= MixerSound((entity.length ? entity ~ ": " : "") ~ soundName(source.resource), source);
        }
        group(uiGroup).used = true;
        foreach (name; mix.groups.byKey)
            cast(void) group(name);
        foreach (name; mix.parents.byValue)
            cast(void) group(name);
        foreach (name; found.keys.sort)
            addRow(found[name]);
        chosen = size_t.max;
        foreach (index, item; groups)
            if (item.name == focus)
            {
                chosen = index;
                cast(void) ui.focusControl(ui.findControl(mixerControl(index, "level")));
            }
        UiDropdownItem[] kinds;
        foreach (index, ref kind; audioEffectKinds)
            kinds ~= UiDropdownItem(index + 1, 0, index + 1, kind.label);
        cast(void) ui.setDropdownItems(ui.findControl(mixerEffectKind), kinds);
        cast(void) ui.selectDropdownItem(ui.findControl(mixerEffectKind), 1);
        showChannel();

        heard = audition !is null && audition.beginAudition() == AudioStatus.success;
        cast(void) ui.setValue(ui.findControl(mixerControl(size_t.max, "level")), mix.master * 100);
        showLevel(size_t.max, mix.master);
        setText(mixerNewGroup, "");
        apply();
        setText(mixerStatus, problem.length ? "The saved mix cannot be used: " ~ problem ~ ". Saving replaces it." :
            !heard ? "No audio output is available. The mix can still be changed and saved." :
            unsupported().length ? unsupported() :
            saved ? "Play sounds together and set their levels. Mute and Solo are not saved." :
            "This game has no saved mix, so every group plays at 100%. Mute and Solo are not saved.");
        poll();
    }

    /// Ends the audition and forgets every change that was not saved.
    void close()
    {
        if (!opened)
            return;
        opened = heard = false;
        if (audition !is null)
            audition.endAudition();
        foreach (group; groups)
            cast(void) ui.destroyControl(group.row);
        groups = null;
        showSettings(null);
    }

    /// Writes the mix. `record` receives the file as it was, for undo.
    string save(scope void delegate(FileState[] before) record)
    {
        import std.file : mkdirRecurse, write;
        import std.path : dirName;

        AudioMix kept = mix.dup;
        kept.groups = null;
        // A group that nothing uses and that changes nothing leaves the file.
        foreach (group; groups)
            if (group.used || mix.gain(group.name) != 1 || mix.parent(group.name) !is null ||
                mix.effects.get(group.name, null).length)
                kept.groups[group.name] = mix.gain(group.name);
        try
        {
            auto before = captureFiles([path]);
            mkdirRecurse(dirName(path));
            write(path, audioMixText(before[0].exists ? before[0].text : "", kept));
            record(before);
        }
        catch (Exception ex)
        {
            setText(mixerStatus, "The mix was not saved: " ~ ex.msg);
            return ex.msg;
        }
        return null;
    }

    bool handle(const UiEvent event)
    {
        if (!opened || !event.controlIdentifier.startsWith(mixerDialog ~ "."))
            return false;
        if (event.controlIdentifier == mixerAddGroup)
        {
            if (event.kind == UiEventKind.activated)
                addGroup();
            return true;
        }
        if (event.controlIdentifier == mixerClearClips)
        {
            if (event.kind == UiEventKind.activated && audition !is null)
                audition.clearAuditionClips();
            return true;
        }
        if (handleChannel(event))
            return true;
        string setting;
        size_t index;
        if (!readMixerControl(event.controlIdentifier, index, setting) ||
            (index != size_t.max && index >= groups.length))
            return true;
        if (setting == "level" &&
            (event.kind == UiEventKind.sliderPreviewChanged || event.kind == UiEventKind.sliderValueChanged))
        {
            // The dialog shows whole percents, so that is what it sets.
            float gain = cast(float) (round(clamp(event.value, 0, mixerMaximum)) / 100);
            if (index == size_t.max)
                mix.master = gain;
            else
                mix.groups[groups[index].name] = gain;
            showLevel(index, gain);
            apply();
            return true;
        }
        if (index == size_t.max)
            return true;
        auto group = groups[index];
        if (event.kind == UiEventKind.checkboxChanged && (setting == "mute" || setting == "solo"))
        {
            (setting == "mute" ? group.muted : group.soloed) = event.value == 1;
            apply();
        }
        else if (event.kind == UiEventKind.dropdownSelectionChanged && setting == "sound" &&
            event.itemId && event.itemId <= group.sounds.length)
        {
            bool wasPlaying = group.playing.value != 0;
            stop(index);
            group.chosen = cast(size_t) event.itemId - 1;
            if (wasPlaying)
                play(index);
        }
        else if (event.kind == UiEventKind.activated && setting == "play")
        {
            if (group.playing.value)
                stop(index);
            else
                play(index);
        }
        return true;
    }

    /// Moves the meters, and returns Play to the sounds that ended.
    void poll()
    {
        if (!opened)
            return;
        showMeter(size_t.max, master);
        foreach (index, group; groups)
        {
            showMeter(index, group);
            SoundState state;
            if (group.playing.value && (audio.state(group.playing, state) != AudioStatus.success ||
                state.state == PlaybackState.stopped))
                stop(index);
        }
    }

    private string channelName() const
    {
        return chosen < groups.length ? groups[chosen].name : "master";
    }

    /// Names the effects that this version cannot play, so that nobody listens for them in vain.
    private string unsupported() const
    {
        string[] names;
        foreach (group, chain; mix.effects)
            foreach (ref item; chain)
                if (item.unsupported.length)
                    names ~= item.type ~ " on " ~ group;
        names.sort();
        return !names.length ? null : "Not supported and left out of the sound, but kept in the file: " ~
            names.join(", ") ~ ".";
    }

    /// Shows where the chosen group goes and what it passes on the way.
    private void showChannel()
    {
        UiDropdownItem[] channels, targets;
        foreach (index, group; groups)
        {
            string parent = mix.parent(group.name);
            channels ~= UiDropdownItem(index + 1, 0, index + 1, group.name ~ " → " ~ (parent is null ? "Master" : parent));
        }
        channels ~= UiDropdownItem(groups.length + 1, 0, groups.length + 1, "Master");
        ulong current = chosen < groups.length ? chosen + 1 : groups.length + 1;
        auto list = ui.findControl(mixerChannel);
        cast(void) ui.setDropdownItems(list, channels);
        cast(void) ui.selectDropdownItem(list, current);

        bool isGroup = chosen < groups.length;
        targets = [UiDropdownItem(1, 0, 1, isGroup ? "Master" : "The speakers")];
        ulong target = 1;
        if (isGroup)
            foreach (index, group; groups)
            {
                if (index == chosen)
                    continue;
                // Sound of that group already comes through here, so it would go round for ever.
                bool loops = mix.feeds(group.name, channelName());
                UiDropdownItem item = {id: index + 2, value: index + 2,
                    label: loops ? group.name ~ " (would loop)" : group.name,
                    flags: loops ? UiDropdownItemFlag.disabled : 0};
                targets ~= item;
                if (mix.parent(channelName()) == group.name)
                    target = index + 2;
            }
        list = ui.findControl(mixerParent);
        cast(void) ui.setDropdownItems(list, targets);
        cast(void) ui.selectDropdownItem(list, target);
        cast(void) ui.setEnabled(list, isGroup);
        effect = 0;
        showEffects();
    }

    private void showEffects()
    {
        auto list = ui.findControl(mixerEffects);
        foreach (index; 0 .. effectRows)
            cast(void) ui.removeCollectionItem(list, mixerEffectRow + index);
        auto chain = mix.effects.get(channelName(), null);
        effectRows = chain.length;
        if (effect >= chain.length)
            effect = chain.length ? chain.length - 1 : 0;
        foreach (index, ref item; chain)
        {
            auto kind = audioEffectKind(item.type);
            UiCollectionItem row;
            row.id = mixerEffectRow + index;
            row.text = (index + 1).to!string ~ ".  " ~ (kind is null ? item.type ~ " (not supported, left out)" :
                kind.label) ~ (item.enabled ? "" : " (off)");
            cast(void) ui.insertCollectionItem(list, row);
        }
        bool any = chain.length != 0;
        if (any)
            cast(void) ui.selectCollectionItem(list, mixerEffectRow + effect, true);
        cast(void) ui.setEnabled(ui.findControl(mixerEffectUp), any && effect > 0);
        cast(void) ui.setEnabled(ui.findControl(mixerEffectDown), any && effect + 1 < chain.length);
        cast(void) ui.setEnabled(ui.findControl(mixerEffectRemove), any);
        cast(void) ui.setEnabled(ui.findControl(mixerEffectSwitch), any && !chain[effect].unsupported.length);
        setText(mixerEffectSwitch, any && !chain[effect].enabled ? "Turn on" : "Turn off");
        showSettings(any ? &chain[effect] : null);
    }

    private void showSettings(const(AudioEffect)* item)
    {
        foreach (row; settingRows)
            cast(void) ui.destroyControl(row);
        settingRows = null;
        auto kind = item is null ? null : audioEffectKind(item.type);
        if (opened)
            setText(mixerSettingsNote, item is null ? "No effects. Choose one and add it." : kind is null ?
                "This version cannot play " ~ item.type ~ ". The sound passes it unchanged, and saving keeps it." :
                kind.label ~ " settings");
        if (kind is null)
            return;
        foreach (index, ref setting; kind.settings)
        {
            UiControlHandle row;
            UiFailure failure;
            float value = item.setting(setting.key);
            if (ui.createControl(ui.findControl(mixerSettings), mixerSettingRow(index, setting.label, setting.minimum,
                setting.maximum, value, settingText(setting, value)), row, failure) == UiStatus.success)
                settingRows ~= row;
        }
    }

    private static string settingText(ref immutable AudioEffectSetting setting, float value)
    {
        import std.format : format;
        return format(stepOf(setting) < 1 ? "%.1f %s" : "%.0f %s", value, setting.unit);
    }

    private static double stepOf(ref immutable AudioEffectSetting setting)
    {
        return setting.maximum - setting.minimum < 20 ? 0.1 : 1;
    }

    /// Events of the chosen group's routing and effects.
    private bool handleChannel(const UiEvent event)
    {
        string name = channelName();
        auto chain = name in mix.effects;
        size_t count = chain is null ? 0 : chain.length;
        switch (event.controlIdentifier)
        {
            case mixerChannel:
                if (event.kind == UiEventKind.dropdownSelectionChanged && event.itemId)
                {
                    size_t next = event.itemId > groups.length ? size_t.max : cast(size_t) event.itemId - 1;
                    if (next != chosen)
                    {
                        chosen = next;
                        showChannel();
                    }
                }
                return true;
            case mixerParent:
                if (event.kind == UiEventKind.dropdownSelectionChanged && event.itemId && chosen < groups.length)
                    setParent(event.itemId == 1 || event.itemId - 2 >= groups.length ? null :
                        groups[cast(size_t) event.itemId - 2].name);
                return true;
            case mixerEffects:
                if (event.kind == UiEventKind.collectionSelectionChanged && event.itemId >= mixerEffectRow &&
                    event.itemId - mixerEffectRow < count && event.itemId - mixerEffectRow != effect)
                {
                    effect = cast(size_t) (event.itemId - mixerEffectRow);
                    showEffects();
                }
                return true;
            case mixerEffectAdd:
                UiDropdownChoice choice;
                if (event.kind == UiEventKind.activated &&
                    ui.dropdownSelection(ui.findControl(mixerEffectKind), choice) == UiStatus.success &&
                    choice.itemId && choice.itemId <= audioEffectKinds.length)
                {
                    AudioEffect added = {type: audioEffectKinds[cast(size_t) choice.itemId - 1].type};
                    mix.effects[name] ~= added;
                    effect = count;
                    changed();
                }
                return true;
            case mixerEffectUp, mixerEffectDown:
                bool up = event.controlIdentifier == mixerEffectUp;
                if (event.kind == UiEventKind.activated && (up ? effect > 0 && effect < count : effect + 1 < count))
                {
                    import std.algorithm.mutation : swap;
                    size_t other = up ? effect - 1 : effect + 1;
                    swap((*chain)[effect], (*chain)[other]);
                    effect = other;
                    changed();
                }
                return true;
            case mixerEffectSwitch:
                if (event.kind == UiEventKind.activated && effect < count)
                {
                    (*chain)[effect].enabled = !(*chain)[effect].enabled;
                    changed();
                }
                return true;
            case mixerEffectRemove:
                if (event.kind == UiEventKind.activated && effect < count)
                {
                    import std.algorithm.mutation : remove;
                    *chain = (*chain).remove(effect);
                    changed();
                }
                return true;
            case mixerEffectKind:
                return true;
            default:
        }
        size_t index;
        if (!readMixerSetting(event.controlIdentifier, index))
            return false;
        if ((event.kind != UiEventKind.sliderPreviewChanged && event.kind != UiEventKind.sliderValueChanged) ||
            effect >= count)
            return true;
        auto kind = audioEffectKind((*chain)[effect].type);
        if (kind is null || index >= kind.settings.length)
            return true;
        auto setting = &kind.settings[index];
        double step = stepOf(*setting);
        float value = cast(float) clamp(round(event.value / step) * step, setting.minimum, setting.maximum);
        (*chain)[effect].settings[setting.key] = value;
        setText(mixerSetting(index, "text"), settingText(*setting, value));
        apply();
        return true;
    }

    private void setParent(string parent)
    {
        string name = channelName();
        if (parent == mix.parent(name))
            return;
        if (parent !is null && mix.feeds(parent, name))
        {
            setText(mixerStatus, parent ~ " already gets its sound from " ~ name ~ ", so this would be a loop.");
            showChannel();
            return;
        }
        if (parent is null)
            mix.parents.remove(name);
        else
            mix.parents[name] = parent;
        apply();
        showChannel();
        setText(mixerStatus, name ~ " now goes to " ~ (parent is null ? "the master" : parent) ~ ".");
    }

    private void changed()
    {
        apply();
        showEffects();
    }

    private void addRow(MixerGroup group)
    {
        // Interfaces and scripts choose their sounds while the game runs, so offer all of them.
        if (!group.sounds.length)
            foreach (resource; sounds)
            {
                SoundSourceComponent source;
                source.resource = resource;
                source.group = group.name;
                group.sounds ~= MixerSound(soundName(resource), source);
            }
        string[] labels;
        foreach (sound; group.sounds)
            labels ~= sound.label;
        size_t index = groups.length;
        UiFailure failure;
        if (ui.createControl(ui.findControl(mixerGroups), mixerRow(index, group.name, labels, mix.gain(group.name) * 100),
            group.row, failure) != UiStatus.success)
        {
            setText(mixerStatus, "Group " ~ group.name ~ " cannot be shown: " ~ failure.describe());
            return;
        }
        groups ~= group;
        if (labels.length)
            cast(void) ui.selectDropdownItem(ui.findControl(mixerControl(index, "sound")), 1);
        cast(void) ui.setEnabled(ui.findControl(mixerControl(index, "sound")), labels.length != 0);
        cast(void) ui.setEnabled(ui.findControl(mixerControl(index, "play")), labels.length != 0);
    }

    private void addGroup()
    {
        import std.string : strip;

        string name;
        cast(void) ui.text(ui.findControl(mixerNewGroup), name);
        name = name.strip;
        if (!name.length || name == "master")
        {
            setText(mixerStatus, "Enter the name of a group, as audio sources or scripts use it.");
            return;
        }
        foreach (group; groups)
            if (group.name == name)
            {
                setText(mixerStatus, "Group " ~ name ~ " is already in the mixer.");
                return;
            }
        auto group = new MixerGroup;
        group.name = name;
        // The person asked for it, so it stays in the file even at 100%.
        group.used = true;
        addRow(group);
        showChannel();
        setText(mixerNewGroup, "");
        setText(mixerStatus, "Added group " ~ name ~ ".");
    }

    private void play(size_t index)
    {
        auto group = groups[index];
        if (!heard || group.chosen >= group.sounds.length)
            return;
        auto source = group.sounds[group.chosen].source;
        if (audition.createAuditionSound(source, group.playing) != AudioStatus.success ||
            audio.play(group.playing) != AudioStatus.success)
        {
            stop(index);
            setText(mixerStatus, "Unable to play " ~ source.resource ~ ". Check the source and audio output.");
            return;
        }
        setText(mixerControl(index, "play"), "Stop");
    }

    private void stop(size_t index)
    {
        auto group = groups[index];
        if (group.playing.value)
            cast(void) audio.destroySound(group.playing);
        group.playing = SoundHandle.init;
        setText(mixerControl(index, "play"), "Play");
    }

    private void apply()
    {
        if (!heard)
            return;
        string[] muted, soloed;
        foreach (group; groups)
        {
            if (group.muted)
                muted ~= group.name;
            if (group.soloed)
                soloed ~= group.name;
        }
        cast(void) audition.setAuditionMix(mix, muted, soloed);
    }

    private void showLevel(size_t index, float gain)
    {
        setText(mixerControl(index, "percent"), mixerPercent(gain * 100));
    }

    private void showMeter(size_t index, MixerGroup group)
    {
        auto level = heard ? audition.auditionLevel(group.name) : AudioLevel.init;
        int meter = meterPercent(level.peak);
        if (meter == group.meter && level.clipped == group.clipped)
            return;
        group.meter = meter;
        group.clipped = level.clipped;
        cast(void) ui.configureProgress(ui.findControl(mixerControl(index, "meter")), mixerMeter(meter, level.clipped));
        setText(mixerControl(index, "clip"), level.clipped ? "Clip" : "");
    }

    private void setText(string identifier, string text)
    {
        cast(void) ui.setText(ui.findControl(identifier), text);
    }
}

/// A peak on the meter's scale: 60 dB from empty to full scale.
private int meterPercent(float peak)
{
    import std.math : log10;
    return peak <= 0.001 ? 0 : cast(int) clamp(100 * (1 + 20 * log10(peak) / 60), 0, 100);
}

private string soundName(string resource)
{
    enum prefix = "content://@audio:";
    return resource.startsWith(prefix) ? resource[prefix.length .. $] : resource;
}

private SoundSourceComponent readSource(const JSONValue properties)
{
    SoundSourceComponent source;
    if (properties.type != JSONType.object)
        return source;
    foreach (key, value; properties.object)
    {
        bool isNumber = value.type == JSONType.float_ || value.type == JSONType.integer;
        float number = !isNumber ? 0 : value.type == JSONType.float_ ? value.floating : value.integer;
        bool isFlag = value.type == JSONType.true_ || value.type == JSONType.false_;
        bool flag = value.type == JSONType.true_;
        if (key == "resource" && value.type == JSONType.string) source.resource = value.str;
        if (key == "group" && value.type == JSONType.string) source.group = value.str;
        if (key == "gain" && isNumber) source.gain = number;
        if (key == "pitch" && isNumber) source.pitch = number;
        if (key == "looping" && isFlag) source.looping = flag;
        if (key == "streaming" && isFlag) source.streaming = flag;
    }
    return source;
}

unittest
{
    assert(meterPercent(0) == 0 && meterPercent(1) == 100 && meterPercent(4) == 100);
    assert(meterPercent(0.5) == 89 && meterPercent(0.0005) == 0);

    AudioMix mix, read;
    mix.master = 0.8;
    mix.groups = ["music": 0.7f, "ui": 1.0f];
    string text = audioMixText("", mix);
    assert(text.canFind("0.7\n"), text);
    assert(parseAudioMix(text, read) is null && read.master == 0.8f && read.groups == mix.groups);
    // What a later version adds to the file stays, and a group that is gone goes.
    string newer = `{"formatVersion":1,"note":"mine","groups":{"music":{"gain":0.2,"parent":"x"},"old":{"gain":2}}}`;
    auto saved = parseJSON(audioMixText(newer, mix));
    assert(saved["note"].str == "mine" && saved["groups"]["music"]["parent"].str == "x");
    assert(saved["groups"]["music"]["gain"].floating == 0.7 && "old" !in saved["groups"]);

    // Routing and effects come back as they were, and an effect this version cannot play keeps its settings.
    mix.parents["ui"] = "music";
    mix.effects["master"] = [AudioEffect("limiter", false, ["ceiling": -3])];
    mix.effects["music"] = [AudioEffect("chorus", true, null, `{"type":"chorus","depth":[1,2]}`), AudioEffect("eq")];
    text = audioMixText("", mix);
    assert(parseAudioMix(text, read) is null, text);
    assert(read.parents == mix.parents && read.effects["master"][0].setting("ceiling") == -3);
    assert(!read.effects["master"][0].enabled && read.effects["music"][1].type == "eq");
    assert(parseJSON(text)["groups"]["music"]["effects"][0]["depth"].array.length == 2);
    mix.parents = null;
    mix.effects = null;
    text = audioMixText(text, mix);
    assert(!text.canFind("parent") && !text.canFind("ffects"), text);
}
