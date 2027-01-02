// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.audio.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.audio.script : ScriptAudioApi, audioScriptEvents;
import bluelava.core.context : EngineContext;
import bluelava.core.development : ComponentSettings;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainLifecycleState;
import bluelava.core.entity_model : Entity, EntityReference, EntityLifecycleState, PersistentEntityId;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.resource : ResourceProviderRegistry;
import bluelava.core.resource_cache : ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeRegistrationStatus, componentIdentifierOf;
import bluelava.modules.audio.api;
import bluelava.modules.audio.effects : EffectChain;
import bluelava.modules.scene.api : SceneCapability, SceneInstanceHandle, SceneNode, sceneCapability;
public import bluelava.modules.audio.events;
import bluelava.sulfur;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

version (BlueLavaAudioScene)
{
    import bluelava.modules.scene.entity_api : SceneEntityAssociation;
    import bluelava.modules.scene.sulfur_provider;
}

enum sulfurAudioModuleIdentifier = "bluelava.audio.sulfur";

ModuleDescriptor sulfurAudioModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurAudioModuleIdentifier;
    descriptor.displayName = "Sulfur Audio";
    descriptor.description = "Independent audio playback and offline rendering";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = [audioCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new SulfurAudioModule(context);
    return descriptor;
}

private enum uint outputRate = 48_000;
private enum uint voiceCapacity = 128;
private enum size_t renderBlock = 512;
private enum size_t outputQueueFrames = 4 * renderBlock;
private enum size_t streamCapacity = 8_192;

private AudioStatus statusOf(sulfur_status status)
{
    switch (status)
    {
        case SULFUR_STATUS_SUCCESS: return AudioStatus.success;
        case SULFUR_STATUS_INVALID_ARGUMENT, SULFUR_STATUS_INVALID_RANGE: return AudioStatus.invalid;
        case SULFUR_STATUS_UNSUPPORTED: return AudioStatus.unavailable;
        default: return AudioStatus.failed;
    }
}

private final class AudioResourceLoader : ResourceLoader
{
    private ResourceProviderRegistry resources;

    this(ResourceProviderRegistry resources) { this.resources = resources; }

    sulfur_status load(ref ResourceLoadContext context, string identifier, out void* object,
        out size_t residentBytes)
    {
        auto location = resources.nativeLocation(identifier);
        if (location.length == 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        sulfur_audio_decoder* decoder;
        auto status = sulfur_audio_load(location.toStringz, &decoder);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        scope (exit) sulfur_audio_decoder_destroy(decoder);
        sulfur_audio_decoder_information info;
        status = sulfur_audio_decoder_get_information(decoder, &info);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        sulfur_audio_resource* resource;
        status = sulfur_audio_decoder_create_resource_limited(decoder, &info.format, 128 * 1024 * 1024, &resource);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        sulfur_audio_buffer_view view;
        status = sulfur_audio_resource_get_view(resource, &view);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_format_storage_size(&view.format, view.frames, &residentBytes);
        if (status == SULFUR_STATUS_SUCCESS)
            object = resource;
        else
            sulfur_audio_resource_destroy(resource);
        return status;
    }

    sulfur_status destroy(void* object)
    {
        sulfur_audio_resource_destroy(cast(sulfur_audio_resource*) object);
        return SULFUR_STATUS_SUCCESS;
    }

}

private final class DomainAudio
{
    Domain domain;
    string name;
    sulfur_audio_renderer* renderer;
    sulfur_audio_stream* playback;
    sulfur_audio_destination* destination;
    size_t sceneLeases;
    ulong frame;
    ulong[ulong] entitySounds;
    sulfur_audio_gain_bus*[string] groups;
    float[string] groupGains;
    /// What the player and scripts set each group in `groups` to, without the game's mix.
    float[string] busGains;
    EntityReference listenerEntity;
    bool manualListener;
    bool motionReady;
    sulfur_audio_listener listener;
    /// Set when groups are mixed apart. `renderer` then holds the sounds that join the master directly.
    Desk desk;
    Strip[string] strips;
    /// `strips` with each group before the one it feeds. Null after the routing changed.
    Strip[] order;
    bool deskOutput;
    float level;
    version (BlueLavaAudioScene)
    {
        SceneInstanceHandle listenerScene;
        sulfur_scene_audio* listenerBridge;
        SceneInstanceHandle explicitListenerScene;
        SceneNode explicitListenerNode;
        bool explicitListenerCamera;
    }
}

private final class Voice
{
    DomainAudio domain;
    EntityReference entity;
    SoundSourceComponent description;
    string group;
    /// The renderer that holds `element`: the domain's, or that of its group's strip.
    sulfur_audio_renderer* renderer;
    sulfur_audio_sound* sound;
    sulfur_audio_element* element;
    sulfur_audio_source* stream;
    sulfur_audio_decoder* decoder;
    float gain = 1.0f;
    bool looping;
    bool feed;
    version (BlueLavaAudioScene)
    {
        SceneInstanceHandle scene;
        uint occurrence;
        sulfur_scene_audio* bridge;
    }
}

/// One group of a domain: its own sounds, its effects and its level.
private final class Strip
{
    string group;
    sulfur_audio_renderer* renderer;
    bool motionReady;
    EffectChain effects;
    /// The gains the last block ended with, so that a change fades in over one block.
    float direct, level;
    float[renderBlock * 2] samples;
}

/// Where the groups of several domains meet: one master with its effects, and one output.
private final class Desk
{
    AudioMix mix;
    bool[string] muted, soloed;
    EffectChain effects;
    float level, volume;
    sulfur_audio_stream* playback;
    bool metered;
    AudioLevel[string] levels;

    this(const AudioMix mix, bool metered)
    {
        this.mix = mix.dup;
        this.metered = metered;
        effects = new EffectChain(outputRate);
    }

    /// Whether the sounds of `group` itself are heard.
    bool hearsSounds(string group) const
    {
        foreach (name; soloed.byKey)
            if (mix.feeds(group, name))
                return true;
        return soloed.length == 0;
    }

    /// Whether what arrives at `group` goes on. A group that a soloed one feeds stays open for it.
    bool passes(string group) const
    {
        if (group in muted)
            return false;
        foreach (name; soloed.byKey)
            if (mix.feeds(name, group))
                return true;
        return hearsSounds(group);
    }

    void measure(string group, const float[] samples)
    {
        import std.math : abs;

        if (!metered)
            return;
        float peak = 0;
        foreach (sample; samples)
            if (abs(sample) > peak)
                peak = abs(sample);
        auto last = levels.get(group, AudioLevel.init);
        // Falls about 25 dB a second, so a short sound stays readable.
        last.peak *= 0.97f;
        if (peak > last.peak)
            last.peak = peak;
        last.clipped = last.clipped || peak > 1;
        levels[group] = last;
    }

    void release()
    {
        effects.destroy();
        if (playback !is null)
            sulfur_audio_stream_destroy(playback);
        playback = null;
    }
}

/// Scales stereo `samples` from the gain of the last block to `target`.
private void fade(float[] samples, ref float current, float target)
{
    import std.math : isNaN;

    if (isNaN(current) || current == target)
        samples[] *= target;
    else
        foreach (i, ref sample; samples)
            sample *= current + (target - current) * (i / 2 + 1) / (samples.length / 2);
    current = target;
}

private final class SulfurAudioModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, DomainModule, AudioCapability,
    SulfurSceneAudioAccess, SulfurAudioContextAccess, SulfurAudioRouteAccess, GameAudioCapture, PersistenceParticipant,
    ComponentSettings, AudioMixAudition
{
    private struct PendingVoiceRestore
    {
        string domain;
        ulong entityId;
        SoundSourceComponent description;
        PlaybackState playbackState;
        ulong frame;
    }

    private struct PendingDomainAudioRestore
    {
        string domain;
        float[string] groupGains;
        bool manualListener;
        ulong listenerEntityId;
        double lx, ly, lz, rx, ry, rz, rw;
    }

    private EngineContext engine;
    private DomainAudio[string] domains;
    private Voice[ulong] voices;
    private ulong nextVoice = 1;
    private uint resourceClass;
    private sulfur_audio_context* native;
    private size_t contextLeases;
    private bool contextRetired;
    private sulfur_audio_layout layout;
    private sulfur_audio_format format;
    private sulfur_runtime_hook outputHook;
    private PendingDomainAudioRestore[] pendingDomainRestores;
    private PendingVoiceRestore[] pendingVoiceRestores;
    private ulong configListenerHandle;
    private float masterVolumeLevel = 1.0f;
    private bool masterMutedFlag = false;
    private float[string] globalGroupGains;
    private DomainAudio mediaRouteDomain;
    private AudioMix mix;
    private string mixText;
    /// Mixes the game's groups when the mix routes them or has effects.
    private Desk desk;
    private DomainAudio audition;
    version (BlueLavaAudioScene)
        private sulfur_event_subscription sceneDestroying;

    this(EngineContext engine) { this.engine = engine; }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        return ScriptBindings((new ScriptAudioApi(engine)).functions(), audioScriptEvents());
    }

    bool initializeModule()
    {
        if (engine.types().register!SoundSourceComponent(sulfurAudioModuleIdentifier) != TypeRegistrationStatus.success ||
            engine.types().register!AudioListenerComponent(sulfurAudioModuleIdentifier) != TypeRegistrationStatus.success)
            return false;
        if (!engine.resourceCache().classIdentifier(audioCapability, resourceClass) &&
            engine.resourceCache().registerClass(audioCapability, new AudioResourceLoader(engine.resources()), resourceClass) != SULFUR_STATUS_SUCCESS)
            return false;
        if (sulfur_audio_layout_get_standard(SULFUR_AUDIO_LAYOUT_STEREO, &layout) != SULFUR_STATUS_SUCCESS)
            return false;
        format.sample_type = SULFUR_AUDIO_SAMPLE_F32;
        format.layout = SULFUR_AUDIO_INTERLEAVED;
        format.sample_rate = outputRate;
        if (sulfur_audio_layout_fill_format(&layout, &format) != SULFUR_STATUS_SUCCESS)
            return false;
        version (BlueLavaAudioScene)
            if (engine.registerEvent(&sceneInstanceDestroyingEventType, 0, &beforeSceneDestroyed,
                cast(void*) this, &sceneDestroying) != SULFUR_STATUS_SUCCESS)
                return false;
        if (engine.configuration() !is null)
        {
            configListenerHandle = engine.configuration().addChangeListener(&onAudioConfigurationChanged);
            applyConfiguredAudioSettings();
        }
        return true;
    }

    bool startModule()
    {
        return engine.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &serviceOutput, cast(void*) this,
            &outputHook) == SULFUR_STATUS_SUCCESS;
    }

    bool executeModule(ulong delta) { return true; }
    void shutdownModule() {}
    void destroyModule()
    {
        if (configListenerHandle != 0 && engine !is null && engine.configuration() !is null)
        {
            engine.configuration().removeChangeListener(configListenerHandle);
            configListenerHandle = 0;
        }
        version (BlueLavaAudioScene)
            if (sceneDestroying != 0)
                cast(void) engine.unregisterEvent(sceneDestroying);
        if (outputHook != 0)
            cast(void) engine.removeRuntimeHook(outputHook);
        endAudition();
        foreach (id; voices.keys)
            cast(void) destroySound(SoundHandle(id));
        foreach (domain; domains.values)
            releaseDomainAudio(domain);
        domains = null;
        if (mediaRouteDomain !is null)
        {
            releaseDomainAudio(mediaRouteDomain);
            mediaRouteDomain = null;
        }
        if (desk !is null)
            desk.release();
        desk = null;
        contextRetired = true;
        releaseRetiredContext();
    }

    sulfur_status acquireAudioContext(out sulfur_audio_context* audio, out void delegate() release)
    {
        if (contextRetired || !engine.isOwnerThread())
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (native is null)
        {
            auto status = sulfur_audio_context_create(&native);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        ++contextLeases;
        audio = native;
        release = &releaseContextLease;
        return SULFUR_STATUS_SUCCESS;
    }

    private void releaseContextLease()
    {
        --contextLeases;
        releaseRetiredContext();
    }

    private void releaseRetiredContext()
    {
        if (contextRetired && contextLeases == 0 && native !is null)
        {
            sulfur_audio_context_destroy(native);
            native = null;
        }
    }

    private sulfur_status ensureDomain(string name, out DomainAudio domain)
    {
        if (auto existing = name in domains)
        {
            domain = *existing;
            return SULFUR_STATUS_SUCCESS;
        }
        loadMix();
        auto created = new DomainAudio;
        created.name = name;
        created.desk = desk;
        created.listener = sulfur_audio_listener_default();
        auto status = sulfur_audio_renderer_create(&layout, outputRate, voiceCapacity, &created.renderer);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        float masterGain;
        status = configuredGroupGain(created, "master", masterGain);
        created.groupGains["master"] = masterGain;
        if (status == SULFUR_STATUS_SUCCESS)
            status = applyMasterGain(created);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_audio_renderer_destroy(created.renderer);
            return status;
        }
        domains[name] = created;
        domain = created;
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status enableMotion(DomainAudio audio, sulfur_audio_renderer* renderer)
    {
        bool* ready = &audio.motionReady;
        foreach (strip; audio.strips.byValue)
            if (strip.renderer is renderer)
                ready = &strip.motionReady;
        if (*ready)
            return SULFUR_STATUS_SUCCESS;
        auto motion = sulfur_audio_motion_default();
        auto status = sulfur_audio_renderer_enable_motion(renderer, &motion);
        *ready = status == SULFUR_STATUS_SUCCESS;
        return status;
    }

    private void releaseDomainAudio(DomainAudio domain)
    {
        version (BlueLavaAudioScene)
            sulfur_scene_audio_destroy(domain.listenerBridge);
        sulfur_audio_destination_destroy(domain.destination);
        if (domain.playback !is null)
            sulfur_audio_stream_destroy(domain.playback);
        foreach (strip; domain.strips.byValue)
        {
            strip.effects.destroy();
            sulfur_audio_renderer_destroy(strip.renderer);
        }
        domain.strips = null;
        domain.order = null;
        sulfur_audio_renderer_destroy(domain.renderer);
        domains.remove(domain.name);
    }

    bool initializeDomain(void* handle)
    {
        auto domain = cast(Domain) handle;
        DomainAudio audio;
        if (ensureDomain(domain.identifier(), audio) != SULFUR_STATUS_SUCCESS)
            return false;
        audio.domain = domain;
        return true;
    }

    bool startDomain(void* handle)
    {
        auto domain = cast(Domain) handle;
        auto audio = domains[domain.identifier()];
        if (!synchronize(audio))
            return false;
        PropertyValue output;
        if (!engine.configuration().get(audioCapability ~ "." ~ audio.name ~ ".output", output) &&
            !engine.configuration().get(audioCapability ~ ".output", output))
            return true;
        if (output.kind != PropertyValueKind.boolean)
            return false;
        if (!output.booleanValue)
            return true;
        auto status = startOutput(audio);
        if (status != SULFUR_STATUS_SUCCESS)
            stderr.writeln(sulfurAudioModuleIdentifier, ": ", fromStringz(sulfur_status_string(status)));
        version (Windows)
        {
            // A machine with no usable output device can still run the game silently.
            if (status == SULFUR_STATUS_UNSUPPORTED)
                return true;
        }
        return status == SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status openPlayback(out sulfur_audio_stream* stream)
    {
        if (native is null)
        {
            auto initialized = sulfur_audio_context_create(&native);
            if (initialized != SULFUR_STATUS_SUCCESS)
                return initialized;
        }
        sulfur_audio_playback_description playback;
        playback.format = format;
        playback.queue_frames = outputQueueFrames;
        return sulfur_audio_playback_create(native, &playback, &stream);
    }

    private sulfur_status startOutput(DomainAudio audio)
    {
        if (audio.desk !is null)
        {
            auto shared_ = startDesk(audio.desk);
            audio.deskOutput = shared_ == SULFUR_STATUS_SUCCESS;
            return shared_;
        }
        auto status = openPlayback(audio.playback);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_playback_set_gain(audio.playback, masterMutedFlag ? 0.0f : 1.0f);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_destination_create_stream(audio.playback, renderBlock, &audio.destination);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_stream_start(audio.playback);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_audio_destination_destroy(audio.destination);
            audio.destination = null;
            sulfur_audio_stream_destroy(audio.playback);
            audio.playback = null;
        }
        return status;
    }

    bool pauseDomain(void* handle)
    {
        auto audio = domains[(cast(Domain) handle).identifier()];
        return audio.playback is null || sulfur_audio_stream_stop(audio.playback) == SULFUR_STATUS_SUCCESS;
    }

    bool resumeDomain(void* handle)
    {
        auto audio = domains[(cast(Domain) handle).identifier()];
        return audio.playback is null || sulfur_audio_stream_start(audio.playback) == SULFUR_STATUS_SUCCESS;
    }

    bool stopDomain(void* handle) { return pauseDomain(handle); }

    void destroyDomain(void* handle)
    {
        string name = (cast(Domain) handle).identifier();
        auto found = name in domains;
        if (found is null)
            return;
        auto audio = *found;
        foreach (id; voices.keys)
            if (voices[id].domain is audio)
                cast(void) destroySound(SoundHandle(id));
        audio.entitySounds = null;
        audio.listenerEntity = EntityReference.init;
        audio.domain = null;
        audio.deskOutput = false;
        sulfur_audio_destination_destroy(audio.destination);
        audio.destination = null;
        if (audio.playback !is null)
        {
            sulfur_audio_stream_destroy(audio.playback);
            audio.playback = null;
        }
        if (audio.sceneLeases == 0)
            releaseDomainAudio(audio);
    }

    bool fixedUpdateDomain(void* handle, ulong delta) { return synchronize(domains[(cast(Domain) handle).identifier()]); }
    bool variableUpdateDomain(void* handle, ulong delta) { return synchronize(domains[(cast(Domain) handle).identifier()]); }

    sulfur_status acquireSceneRenderer(string name, out sulfur_audio_renderer* renderer, out uint sampleRate)
    {
        DomainAudio audio;
        auto status = ensureDomain(name, audio);
        if (status == SULFUR_STATUS_SUCCESS)
            status = enableMotion(audio, audio.renderer);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            ++audio.sceneLeases;
            engine.modules().retainDomainResource(sulfurAudioModuleIdentifier);
            renderer = audio.renderer;
            sampleRate = outputRate;
        }
        return status;
    }

    void releaseSceneRenderer(sulfur_audio_renderer* renderer)
    {
        foreach (audio; domains.values)
        {
            if (audio.renderer != renderer || audio.sceneLeases == 0)
                continue;
            --audio.sceneLeases;
            engine.modules().releaseDomainResource(sulfurAudioModuleIdentifier);
            if (audio.sceneLeases == 0 && audio.domain is null)
                releaseDomainAudio(audio);
            return;
        }
    }

    private Voice voiceFor(SoundHandle handle)
    {
        auto found = handle.value in voices;
        if (found is null)
            return null;
        auto voice = *found;
        if (voice.entity.isValid())
        {
            Entity entity;
            if (voice.domain.domain is null ||
                !voice.domain.domain.entities().lookup(voice.entity.entityIdentifier, entity) ||
                entity.reference() != voice.entity || entity.state() != EntityLifecycleState.active ||
                !voice.domain.domain.components().has!SoundSourceComponent(voice.entity))
                return null;
        }
        return voice;
    }

    AudioStatus createSound(string domain, SoundSourceComponent description, out SoundHandle sound)
    {
        auto found = domain in domains;
        if (found is null || (*found).domain is null)
            return AudioStatus.notFound;
        return createVoice(*found, description, EntityReference.init, sound);
    }

    private AudioStatus createVoice(DomainAudio domain, SoundSourceComponent description,
        EntityReference entity, out SoundHandle handle)
    {
        if (description.resource.length == 0 || nextVoice == 0)
            return AudioStatus.invalid;
        auto voice = new Voice;
        voice.domain = domain;
        voice.entity = entity;
        voice.description = description;
        voice.group = description.group;
        voice.looping = description.looping;
        sulfur_status status;
        bool committed;
        scope (exit)
            if (!committed)
                releaseVoice(voice);

        if (description.streaming)
        {
            ResourceHandle encoded;
            status = engine.resourceCache().acquireBytes(description.resource, encoded);
            if (status != SULFUR_STATUS_SUCCESS)
                return statusOf(status);
            auto bytes = encoded.bytes();
            status = sulfur_audio_load_memory(bytes.ptr, bytes.length, &voice.decoder);
            sulfur_audio_decoder_information info;
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_decoder_get_information(voice.decoder, &info);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_sound_create_stream(&info.format, streamCapacity, &voice.sound);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_sound_get_stream(voice.sound, &voice.stream);
        }
        else
        {
            ResourceHandle resource;
            status = engine.resourceCache().acquire(resourceClass, description.resource, resource);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_sound_create(cast(sulfur_audio_resource*) resource.object(), &voice.sound);
        }
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        sulfur_audio_format format;
        status = sulfur_audio_sound_get_format(voice.sound, &format);
        if (status == SULFUR_STATUS_SUCCESS && format.sample_rate != outputRate)
            status = sulfur_audio_sound_set_sample_rate(voice.sound, outputRate);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_sound_set_pitch(voice.sound, description.pitch);
        if (status == SULFUR_STATUS_SUCCESS)
            status = description.spatial ? sulfur_audio_element_create_object_based(voice.sound, &voice.element) :
                sulfur_audio_element_create_channel_based(voice.sound, &voice.element);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_sound_set_gain(voice.sound, description.gain);
        if (status == SULFUR_STATUS_SUCCESS && voice.decoder is null)
            status = sulfur_audio_sound_set_looping(voice.sound, description.looping);
        if (status == SULFUR_STATUS_SUCCESS && description.spatial)
        {
            sulfur_audio_sound_spatial spatial;
            status = sulfur_audio_sound_get_spatial(voice.sound, &spatial);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                spatial.position = [description.x, description.y, description.z];
                spatial.spatialize = true;
                status = sulfur_audio_sound_set_spatial(voice.sound, &spatial);
            }
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_element_set_follows_sound(voice.element, true);
        }
        if (status == SULFUR_STATUS_SUCCESS)
            status = groupRenderer(domain, voice.group, voice.renderer);
        if (status == SULFUR_STATUS_SUCCESS)
            status = addElement(voice);
        if (status == SULFUR_STATUS_SUCCESS)
            status = assignGroup(voice, voice.group);
        if (status == SULFUR_STATUS_SUCCESS && description.autoplay)
            status = startVoice(voice);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);

        handle = SoundHandle(nextVoice++);
        voices[handle.value] = voice;
        committed = true;
        return AudioStatus.success;
    }

    private void releaseVoice(Voice voice)
    {
        version (BlueLavaAudioScene)
            if (voice.bridge !is null)
                sulfur_scene_audio_destroy(voice.bridge);
        if (voice.element !is null)
        {
            cast(void) sulfur_audio_renderer_remove(voice.renderer, voice.element);
            sulfur_audio_element_destroy(voice.element);
        }
        if (voice.sound !is null)
            sulfur_audio_sound_destroy(voice.sound);
        if (voice.decoder !is null)
            sulfur_audio_decoder_destroy(voice.decoder);
    }

    AudioStatus destroySound(SoundHandle handle)
    {
        auto found = handle.value in voices;
        if (found is null)
            return AudioStatus.notFound;
        auto voice = *found;
        if (voice.entity.isValid())
            voice.domain.entitySounds.remove(voice.entity.entityIdentifier);
        releaseVoice(voice);
        voices.remove(handle.value);
        return AudioStatus.success;
    }

    AudioStatus soundFor(EntityReference entity, out SoundHandle handle)
    {
        auto domain = entity.domainName in domains;
        if (domain is null)
            return AudioStatus.notFound;
        auto id = entity.entityIdentifier in (*domain).entitySounds;
        if (id is null)
            return AudioStatus.notFound;
        auto voice = voiceFor(SoundHandle(*id));
        if (voice is null || voice.entity != entity)
            return AudioStatus.notFound;
        handle = SoundHandle(*id);
        return AudioStatus.success;
    }

    private sulfur_status currentVoiceFrame(Voice voice, out ulong frame)
    {
        // The shared output clock keeps advancing during silence between menu sounds.
        if (voice.domain is mediaRouteDomain && mediaRouteDomain.desk is null)
        {
            sulfur_audio_clock clock;
            auto status = sulfur_audio_stream_get_clock(mediaRouteDomain.playback, &clock);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return status;
            }
            frame = clock.write_frame;
            return SULFUR_STATUS_SUCCESS;
        }
        frame = voice.domain.frame;
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status startVoice(Voice voice)
    {
        if (voice.decoder !is null)
        {
            auto status = sulfur_audio_decoder_seek(voice.decoder, 0);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_source_stream_clear(voice.stream);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            voice.feed = true;
        }
        ulong frame;
        auto status = currentVoiceFrame(voice, frame);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        return sulfur_audio_sound_start(voice.sound, frame);
    }

    AudioStatus play(SoundHandle handle)
    {
        auto voice = voiceFor(handle);
        return voice is null ? AudioStatus.notFound : statusOf(startVoice(voice));
    }

    AudioStatus pause(SoundHandle handle)
    {
        auto voice = voiceFor(handle);
        if (voice is null)
            return AudioStatus.notFound;
        ulong frame;
        auto status = currentVoiceFrame(voice, frame);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        return statusOf(sulfur_audio_sound_pause(voice.sound, frame));
    }

    AudioStatus resume(SoundHandle handle)
    {
        auto voice = voiceFor(handle);
        if (voice is null)
            return AudioStatus.notFound;
        ulong frame;
        auto status = currentVoiceFrame(voice, frame);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        return statusOf(sulfur_audio_sound_resume(voice.sound, frame));
    }

    AudioStatus stop(SoundHandle handle)
    {
        auto voice = voiceFor(handle);
        if (voice is null)
            return AudioStatus.notFound;
        voice.feed = false;
        ulong frame;
        auto status = currentVoiceFrame(voice, frame);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        return statusOf(sulfur_audio_sound_stop(voice.sound, frame));
    }

    AudioStatus seek(SoundHandle handle, ulong frame)
    {
        auto voice = voiceFor(handle);
        if (voice is null)
            return AudioStatus.notFound;
        if (voice.decoder is null)
            return statusOf(sulfur_audio_sound_seek(voice.sound, frame));
        auto status = sulfur_audio_decoder_seek(voice.decoder, frame);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_source_stream_clear(voice.stream);
        return statusOf(status);
    }

    AudioStatus setLooping(SoundHandle handle, bool looping)
    {
        auto voice = voiceFor(handle);
        if (voice is null)
            return AudioStatus.notFound;
        auto status = voice.decoder is null ? sulfur_audio_sound_set_looping(voice.sound, looping) : SULFUR_STATUS_SUCCESS;
        if (status == SULFUR_STATUS_SUCCESS)
            voice.looping = looping;
        return statusOf(status);
    }

    AudioStatus setGain(SoundHandle handle, float gain)
    {
        auto voice = voiceFor(handle);
        if (voice is null) return AudioStatus.notFound;
        auto status = sulfur_audio_sound_set_gain(voice.sound, gain);
        if (status == SULFUR_STATUS_SUCCESS)
            voice.gain = gain;
        return statusOf(status);
    }

    AudioStatus setPitch(SoundHandle handle, float pitch)
    {
        auto voice = voiceFor(handle);
        return voice is null ? AudioStatus.notFound : statusOf(sulfur_audio_sound_set_pitch(voice.sound, pitch));
    }

    AudioStatus pitch(SoundHandle handle, out float pitch)
    {
        auto voice = voiceFor(handle);
        return voice is null ? AudioStatus.notFound : statusOf(sulfur_audio_sound_get_pitch(voice.sound, &pitch));
    }

    AudioStatus setPlaybackRate(SoundHandle handle, float rate)
    {
        auto voice = voiceFor(handle);
        return voice is null ? AudioStatus.notFound :
            statusOf(sulfur_audio_sound_set_playback_rate(voice.sound, rate));
    }

    AudioStatus state(SoundHandle handle, out SoundState state)
    {
        auto voice = voiceFor(handle);
        if (voice is null)
            return AudioStatus.notFound;
        sulfur_audio_sound_status nativeStatus;
        auto status = sulfur_audio_sound_get_status(voice.sound, &nativeStatus);
        if (status == SULFUR_STATUS_SUCCESS)
            state = SoundState(cast(PlaybackState) (nativeStatus.state - SULFUR_AUDIO_SOUND_STOPPED),
                nativeStatus.frame, nativeStatus.played_frames, nativeStatus.duration_frames,
                nativeStatus.starved_frames, nativeStatus.ended);
        return statusOf(status);
    }

    AudioStatus setGroupGain(string domain, string group, float gain)
    {
        import std.math : isFinite;
        auto found = domain in domains;
        if (found is null)
            return AudioStatus.notFound;
        if (group.length == 0 || !isFinite(gain) || gain < 0)
            return AudioStatus.invalid;
        auto audio = *found;
        if (group == "master")
        {
            float before = audio.groupGains.get(group, 1);
            audio.groupGains[group] = gain;
            auto st = applyMasterGain(audio);
            if (st != SULFUR_STATUS_SUCCESS)
                audio.groupGains[group] = before;
            return statusOf(st);
        }
        sulfur_audio_gain_bus* bus;
        auto status = groupBus(audio, group, bus);
        if (status == SULFUR_STATUS_SUCCESS)
            status = setBusGain(audio, group, gain);
        if (status == SULFUR_STATUS_SUCCESS)
            audio.groupGains[group] = gain;
        return statusOf(status);
    }

    AudioStatus groupGain(string domain, string group, out float gain)
    {
        gain = 1.0f;
        if (group.length == 0)
            return AudioStatus.invalid;
        DomainAudio audio;
        if (domain.length != 0)
        {
            auto found = domain in domains;
            if (found is null)
                return AudioStatus.notFound;
            audio = *found;
        }
        else if (mediaRouteDomain !is null)
        {
            audio = mediaRouteDomain;
        }
        else
        {
            foreach (d; domains.byValue)
            {
                audio = d;
                break;
            }
        }
        if (audio is null || audio.renderer is null)
        {
            if (group == "master")
            {
                gain = effectiveMasterGain();
                return AudioStatus.success;
            }
            if (auto g = group in globalGroupGains)
            {
                gain = *g;
                return AudioStatus.success;
            }
            return AudioStatus.success;
        }
        if (group == "master")
        {
            gain = domainMasterGain(audio);
            return AudioStatus.success;
        }
        auto busPtr = group in audio.groups;
        if (busPtr is null || !sulfur_audio_renderer_has_gain_bus(audio.renderer, *busPtr))
        {
            if (auto g = group in globalGroupGains)
            {
                gain = *g;
                return AudioStatus.success;
            }
            return AudioStatus.notFound;
        }
        gain = audio.busGains[group];
        return AudioStatus.success;
    }

    AudioStatus setGlobalGroupGain(string group, float gain)
    {
        import std.math : isFinite;
        if (group.length == 0 || !isFinite(gain) || gain < 0.0f)
            return AudioStatus.invalid;
        if (group == "master")
            return setMasterGain(gain);
        globalGroupGains[group] = gain;
        AudioStatus overall = AudioStatus.success;
        foreach (name, audio; domains)
        {
            if (audio is null || audio.renderer is null)
                continue;
            auto busPtr = group in audio.groups;
            if (busPtr !is null && sulfur_audio_renderer_has_gain_bus(audio.renderer, *busPtr))
            {
                auto st = setBusGain(audio, group, gain);
                if (st != SULFUR_STATUS_SUCCESS && overall == AudioStatus.success)
                    overall = statusOf(st);
            }
            audio.groupGains[group] = gain;
        }
        if (mediaRouteDomain !is null && mediaRouteDomain.renderer !is null)
        {
            if (auto busPtr = group in mediaRouteDomain.groups)
            {
                if (sulfur_audio_renderer_has_gain_bus(mediaRouteDomain.renderer, *busPtr))
                    cast(void) setBusGain(mediaRouteDomain, group, gain);
            }
            mediaRouteDomain.groupGains[group] = gain;
        }
        if (engine !is null && engine.configuration() !is null)
        {
            import bluelava.core.configuration : settingAudioGroupPrefix;
            PropertyValue eff;
            eff.kind = PropertyValueKind.floatingPoint;
            eff.floatingValue = gain;
            engine.configuration().setEffectiveValue(settingAudioGroupPrefix ~ group, eff);
        }
        return overall;
    }

    private float effectiveMasterGain() const
    {
        return masterMutedFlag ? 0.0f : masterVolumeLevel;
    }

    /// The master gain of `audio` that the player and scripts set, without the game's mix.
    private float domainMasterGain(DomainAudio audio) const
    {
        auto master = "master" in audio.groupGains;
        return master is null ? effectiveMasterGain() : effectiveMasterGain() * *master;
    }

    private sulfur_status setBusGain(DomainAudio audio, string group, float gain)
    {
        auto status = sulfur_audio_renderer_set_gain_bus_gain(audio.renderer, audio.groups[group], gain * mix.gain(group));
        if (status == SULFUR_STATUS_SUCCESS)
            audio.busGains[group] = gain;
        return status;
    }

    /// Sets the gain of the sounds that go straight to the output. A desk has a master of its own.
    private sulfur_status applyMasterGain(DomainAudio audio)
    {
        return sulfur_audio_renderer_set_output_gain(audio.renderer,
            audio.desk is null ? domainMasterGain(audio) * mix.master : 1);
    }

    /// Reads the game's saved mix, or reads it again when nothing plays any more. A game without one
    /// plays every group at full level.
    private void loadMix()
    {
        import bluelava.core.resource : ResourceId;

        if (domains.length)
            return;
        if (mediaRouteDomain !is null)
        {
            if (mediaRouteDomain.sceneLeases)
                return;
            foreach (voice; voices.byValue)
                if (voice.domain is mediaRouteDomain)
                    return;
        }
        string text, providerId;
        ResourceId id;
        auto resources = engine.resources();
        auto provider = resources is null ? null : resources.resolve(audioMixResource, providerId, id);
        if (provider !is null && provider.exists(id))
        {
            text = cast(string) provider.retrieve(id).bytes.idup;
            provider.release(id);
        }
        if (text == mixText)
            return;
        mixText = text;
        mix = AudioMix.init;
        if (text.length)
            if (string problem = parseAudioMix(text, mix))
                stderr.writeln(sulfurAudioModuleIdentifier, ": warning: ignoring invalid audio/mix.json: ", problem);
        foreach (group, chain; mix.effects)
            foreach (ref effect; chain)
                if (effect.unsupported.length)
                    stderr.writeln(sulfurAudioModuleIdentifier, ": warning: the effect '", effect.type, "' of ", group,
                        " in audio/mix.json is not supported and is left out");
        // The output for interfaces starts again with the new mix when it is next needed.
        if (mediaRouteDomain !is null)
            releaseDomainAudio(mediaRouteDomain);
        mediaRouteDomain = null;
        if (desk !is null)
            desk.release();
        desk = null;
        if (!mix.routed)
            return;
        desk = new Desk(mix, false);
        if (desk.effects.set(mix.effects.get("master", null)) != SULFUR_STATUS_SUCCESS)
            stderr.writeln(sulfurAudioModuleIdentifier, ": warning: the effects of the master cannot be played");
    }

    /// The renderer for the sounds of `group`.
    private sulfur_status groupRenderer(DomainAudio audio, string group, out sulfur_audio_renderer* renderer)
    {
        renderer = audio.renderer;
        if (audio.desk is null || !group.length || group == "master")
            return SULFUR_STATUS_SUCCESS;
        Strip strip;
        auto status = ensureStrip(audio, group, strip);
        if (status == SULFUR_STATUS_SUCCESS)
            renderer = strip.renderer;
        return status;
    }

    /// Makes the strip of `group` and of every group that it feeds.
    private sulfur_status ensureStrip(DomainAudio audio, string group, out Strip strip)
    {
        for (string name = group; name !is null; name = audio.desk.mix.parent(name))
        {
            Strip made;
            if (auto existing = name in audio.strips)
                made = *existing;
            else
            {
                made = new Strip;
                made.group = name;
                made.effects = new EffectChain(outputRate);
                auto status = sulfur_audio_renderer_create(&layout, outputRate, voiceCapacity, &made.renderer);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_audio_renderer_set_listener(made.renderer, &audio.listener);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = made.effects.set(audio.desk.mix.effects.get(name, null));
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    made.effects.destroy();
                    sulfur_audio_renderer_destroy(made.renderer);
                    return status;
                }
                audio.strips[name] = made;
                audio.order = null;
            }
            if (name == group)
                strip = made;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status addElement(Voice voice)
    {
        auto status = sulfur_audio_renderer_add(voice.renderer, voice.element);
        if (status == SULFUR_STATUS_SUCCESS && voice.description.spatial)
            status = enableMotion(voice.domain, voice.renderer);
        if (status == SULFUR_STATUS_SUCCESS && voice.description.spatial)
            status = sulfur_audio_renderer_set_element_motion(voice.renderer, voice.element, true);
        return status;
    }

    private static Strip[] stripOrder(DomainAudio audio)
    {
        import std.algorithm.sorting : sort;

        if (audio.order !is null)
            return audio.order;
        size_t depth(Strip strip)
        {
            size_t count;
            for (string name = strip.group; name !is null; name = audio.desk.mix.parent(name))
                ++count;
            return count;
        }
        audio.order = audio.strips.values;
        audio.order.sort!((a, b) => depth(a) > depth(b));
        return audio.order;
    }

    /// Mixes one block of a domain's groups into `samples`, up to the master.
    private sulfur_status renderStrips(DomainAudio audio, float[] samples)
    {
        sulfur_status render(sulfur_audio_renderer* renderer, float[] into)
        {
            sulfur_audio_buffer_view view;
            view.format = format;
            view.frames = into.length / 2;
            view.planes[0] = into.ptr;
            into[] = 0;
            return sulfur_audio_renderer_render(renderer, audio.frame, &view);
        }
        auto desk = audio.desk;
        auto status = render(audio.renderer, samples);
        if (!desk.hearsSounds("master"))
            samples[] = 0;
        auto order = stripOrder(audio);
        foreach (strip; order)
            strip.samples[] = 0;
        float[renderBlock * 2] block;
        auto own = block[0 .. samples.length];
        foreach (strip; order)
        {
            if (status == SULFUR_STATUS_SUCCESS)
                status = render(strip.renderer, own);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            auto mixed = strip.samples[0 .. samples.length];
            fade(own, strip.direct, desk.hearsSounds(strip.group) ? 1 : 0);
            mixed[] += own[];
            status = strip.effects.process(mixed);
            fade(mixed, strip.level, desk.passes(strip.group) ?
                desk.mix.gain(strip.group) * audio.busGains.get(strip.group, 1) : 0);
            desk.measure(strip.group, mixed);
            string parent = desk.mix.parent(strip.group);
            auto target = parent is null ? samples : audio.strips[parent].samples[0 .. samples.length];
            target[] += mixed[];
        }
        fade(samples, audio.level, audio.groupGains.get("master", 1));
        return status;
    }

    /// The end of the chain, after the domains were added together.
    private sulfur_status finishDesk(Desk desk, float[] samples)
    {
        fade(samples, desk.level, desk.mix.master);
        auto status = desk.effects.process(samples);
        desk.measure("master", samples);
        // The player's volume is not part of what an author balances.
        if (!desk.metered)
            fade(samples, desk.volume, effectiveMasterGain());
        return status;
    }

    private sulfur_status startDesk(Desk desk)
    {
        if (desk.playback !is null)
            return SULFUR_STATUS_SUCCESS;
        auto status = openPlayback(desk.playback);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_stream_start(desk.playback);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_audio_stream_destroy(desk.playback);
            desk.playback = null;
        }
        return status;
    }

    /// Keeps the output queue of `desk` full.
    private sulfur_status serviceDesk(Desk desk, DomainAudio[] playing)
    {
        foreach (_; 0 .. outputQueueFrames / renderBlock)
        {
            size_t writable, written;
            float[renderBlock * 2] samples = 0, block;
            auto status = sulfur_audio_stream_writable(desk.playback, &writable);
            if (status != SULFUR_STATUS_SUCCESS || writable < renderBlock)
                return status;
            foreach (audio; playing)
            {
                status = renderBlockInto(audio, block[]);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
                samples[] += block[];
            }
            status = finishDesk(desk, samples[]);
            sulfur_audio_buffer_view view;
            view.format = format;
            view.frames = renderBlock;
            view.planes[0] = samples.ptr;
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_stream_write(desk.playback, &view, &written);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static bool hasOutput(DomainAudio audio)
    {
        return audio.playback !is null || audio.deskOutput;
    }

    private static sulfur_audio_stream* outputStream(DomainAudio audio)
    {
        return audio.desk is null ? audio.playback : audio.desk.playback;
    }

    AudioStatus beginAudition(bool output = true)
    {
        if (contextRetired || !engine.isOwnerThread())
            return AudioStatus.invalid;
        endAudition();
        auto created = new DomainAudio;
        created.name = "__audition";
        created.listener = sulfur_audio_listener_default();
        created.desk = new Desk(AudioMix.init, true);
        auto status = sulfur_audio_renderer_create(&layout, outputRate, voiceCapacity, &created.renderer);
        if (status == SULFUR_STATUS_SUCCESS && output)
            status = startOutput(created);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            releaseDomainAudio(created);
            return statusOf(status);
        }
        audition = created;
        return AudioStatus.success;
    }

    void endAudition()
    {
        if (audition is null)
            return;
        foreach (id; voices.keys)
            if (voices[id].domain is audition)
                cast(void) destroySound(SoundHandle(id));
        releaseDomainAudio(audition);
        audition.desk.release();
        audition = null;
    }

    AudioStatus setAuditionMix(const AudioMix levels, const string[] muted, const string[] soloed)
    {
        if (audition is null)
            return AudioStatus.unavailable;
        if (levels.loop() !is null)
            return AudioStatus.invalid;
        auto desk = audition.desk;
        desk.mix = levels.dup;
        desk.muted = desk.soloed = null;
        foreach (group; muted)
            desk.muted[group] = true;
        foreach (group; soloed)
            desk.soloed[group] = true;
        audition.order = null;
        auto status = desk.effects.set(desk.mix.effects.get("master", null));
        foreach (group; audition.strips.keys)
        {
            Strip strip;
            if (status == SULFUR_STATUS_SUCCESS)
                status = ensureStrip(audition, group, strip);
            if (status == SULFUR_STATUS_SUCCESS)
                status = strip.effects.set(desk.mix.effects.get(group, null));
        }
        return statusOf(status);
    }

    AudioStatus createAuditionSound(SoundSourceComponent description, out SoundHandle sound)
    {
        if (audition is null)
            return AudioStatus.unavailable;
        description.spatial = description.autoplay = false;
        return createVoice(audition, description, EntityReference.init, sound);
    }

    AudioLevel auditionLevel(string group)
    {
        return audition is null ? AudioLevel.init : audition.desk.levels.get(group, AudioLevel.init);
    }

    void clearAuditionClips()
    {
        if (audition !is null)
            foreach (ref level; audition.desk.levels)
                level.clipped = false;
    }

    AudioStatus renderAudition(float[] stereo)
    {
        if (audition is null || hasOutput(audition))
            return AudioStatus.unavailable;
        if (stereo.length % 2)
            return AudioStatus.invalid;
        return statusOf(renderOffline(audition, stereo));
    }

    private sulfur_status renderOffline(DomainAudio audio, float[] stereo)
    {
        while (stereo.length)
        {
            auto block = stereo[0 .. stereo.length < 2 * renderBlock ? $ : 2 * renderBlock];
            auto status = renderBlockInto(audio, block);
            if (status == SULFUR_STATUS_SUCCESS && audio.desk !is null)
                status = finishDesk(audio.desk, block);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            stereo = stereo[block.length .. $];
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private AudioStatus applyEffectiveMasterGain()
    {
        float eff = effectiveMasterGain();
        AudioStatus overall = AudioStatus.success;
        foreach (audio; domains.byValue)
        {
            if (audio is null || audio.renderer is null)
                continue;
            auto st = applyMasterGain(audio);
            if (st == SULFUR_STATUS_SUCCESS && audio.playback !is null)
                st = sulfur_audio_playback_set_gain(audio.playback, masterMutedFlag ? 0.0f : 1.0f);
            if (st != SULFUR_STATUS_SUCCESS && overall == AudioStatus.success)
                overall = statusOf(st);
        }
        if (mediaRouteDomain !is null && mediaRouteDomain.renderer !is null)
        {
            cast(void) applyMasterGain(mediaRouteDomain);
            if (mediaRouteDomain.playback !is null)
                cast(void) sulfur_audio_playback_set_gain(mediaRouteDomain.playback, masterMutedFlag ? 0.0f : 1.0f);
        }
        if (engine !is null && engine.configuration() !is null)
        {
            import bluelava.core.configuration : settingAudioMasterMuted, settingAudioMasterVolume;
            PropertyValue effVol, effMute;
            effVol.kind = PropertyValueKind.floatingPoint;
            effVol.floatingValue = eff;
            effMute.kind = PropertyValueKind.boolean;
            effMute.booleanValue = masterMutedFlag;
            engine.configuration().setEffectiveValue(settingAudioMasterVolume, effVol);
            engine.configuration().setEffectiveValue(settingAudioMasterMuted, effMute);
        }
        return overall;
    }

    AudioStatus setMasterGain(float gain)
    {
        import std.math : isFinite;
        if (!isFinite(gain) || gain < 0.0f)
            return AudioStatus.invalid;
        masterVolumeLevel = gain;
        return applyEffectiveMasterGain();
    }

    AudioStatus masterGain(out float gain)
    {
        foreach (audio; domains.byValue)
        {
            if (audio !is null && audio.renderer !is null)
            {
                gain = domainMasterGain(audio);
                return AudioStatus.success;
            }
        }
        gain = effectiveMasterGain();
        return AudioStatus.success;
    }

    AudioStatus setMasterMuted(bool muted)
    {
        masterMutedFlag = muted;
        return applyEffectiveMasterGain();
    }

    bool isMasterMuted()
    {
        return masterMutedFlag;
    }

    private sulfur_status ensureMediaOutput()
    {
        if (mediaRouteDomain is null)
        {
            loadMix();
            auto created = new DomainAudio();
            created.name = "__media";
            created.desk = desk;
            created.listener = sulfur_audio_listener_default();
            auto st = sulfur_audio_renderer_create(&layout, outputRate, voiceCapacity, &created.renderer);
            if (st != SULFUR_STATUS_SUCCESS)
                return st;
            st = applyMasterGain(created);
            if (st == SULFUR_STATUS_SUCCESS)
                st = startOutput(created);
            if (st != SULFUR_STATUS_SUCCESS)
            {
                sulfur_audio_renderer_destroy(created.renderer);
                return st;
            }
            mediaRouteDomain = created;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private SoundHandle[] uiSounds;
    private ulong uiDrainFrame;

    bool uiSoundPending()
    {
        if (uiSounds.length)
            return true;
        if (!uiDrainFrame || mediaRouteDomain is null)
            return false;
        sulfur_audio_clock clock;
        return sulfur_audio_stream_get_clock(outputStream(mediaRouteDomain), &clock) == SULFUR_STATUS_SUCCESS &&
            clock.rendered_frames < uiDrainFrame;
    }

    AudioStatus playUiSound(string resource)
    {
        if (contextRetired || !engine.isOwnerThread() || !resource.length)
            return AudioStatus.invalid;
        auto status = ensureMediaOutput();
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        SoundSourceComponent description;
        description.resource = resource;
        description.group = "ui";
        description.autoplay = true;
        SoundHandle handle;
        auto result = createVoice(mediaRouteDomain, description, EntityReference.init, handle);
        if (result == AudioStatus.success)
            uiSounds ~= handle;
        return result;
    }

    AudioStatus createUiSound(string resource, out SoundHandle sound)
    {
        if (contextRetired || !engine.isOwnerThread() || !resource.length)
            return AudioStatus.invalid;
        auto status = ensureMediaOutput();
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        SoundSourceComponent description;
        description.resource = resource;
        description.group = "ui";
        description.spatial = false;
        description.looping = false;
        description.autoplay = false;
        return createVoice(mediaRouteDomain, description, EntityReference.init, sound);
    }

    private void releaseFinishedEffects()
    {
        size_t kept;
        foreach (handle; uiSounds)
        {
            SoundState current;
            if (state(handle, current) != AudioStatus.success || current.ended)
                cast(void) destroySound(handle);
            else
                uiSounds[kept++] = handle;
        }
        uiSounds.length = kept;
        if (!kept)
        {
            sulfur_audio_clock clock;
            if (sulfur_audio_stream_get_clock(outputStream(mediaRouteDomain), &clock) == SULFUR_STATUS_SUCCESS)
                uiDrainFrame = clock.write_frame;
        }
    }

    sulfur_status acquireAudioRoute(string domain, string group,
        out sulfur_audio_renderer* renderer, out sulfur_audio_gain_bus* bus, out void delegate() release)
    {
        renderer = null;
        bus = null;
        if (contextRetired || !engine.isOwnerThread())
            return SULFUR_STATUS_INVALID_ARGUMENT;

        DomainAudio target;
        if (domain.length != 0)
        {
            auto existing = domain in domains;
            if (existing !is null && hasOutput(*existing))
                target = *existing;
        }
        if (target is null)
        {
            auto status = ensureMediaOutput();
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            target = mediaRouteDomain;
        }

        string effectiveGroup = group.length != 0 ? group : "video";
        if (effectiveGroup != "master")
        {
            auto st = groupBus(target, effectiveGroup, bus);
            if (st != SULFUR_STATUS_SUCCESS)
                return st;
        }
        // The strip of a group applies its gain.
        if (target.desk !is null)
            bus = null;
        auto found = groupRenderer(target, effectiveGroup, renderer);
        if (found != SULFUR_STATUS_SUCCESS)
            return found;
        ++target.sceneLeases;
        engine.modules().retainDomainResource(sulfurAudioModuleIdentifier);
        release = () {
            --target.sceneLeases;
            engine.modules().releaseDomainResource(sulfurAudioModuleIdentifier);
            if (target !is mediaRouteDomain && target.sceneLeases == 0 && target.domain is null)
                releaseDomainAudio(target);
        };
        return SULFUR_STATUS_SUCCESS;
    }

    private void onAudioConfigurationChanged(const string[] changed)
    {
        import bluelava.core.configuration : settingAudioGroupPrefix,
            settingAudioMasterMuted, settingAudioMasterVolume;
        import std.algorithm.searching : canFind, startsWith;
        if (changed.canFind(settingAudioMasterVolume) || changed.canFind(settingAudioMasterMuted))
            applyConfiguredMasterSettings();
        foreach (id; changed)
        {
            if (id.startsWith(settingAudioGroupPrefix) && id.length > settingAudioGroupPrefix.length)
            {
                string group = id[settingAudioGroupPrefix.length .. $];
                PropertyValue val;
                if (engine.configuration().get(id, val) && val.kind == PropertyValueKind.floatingPoint)
                    cast(void) setGlobalGroupGain(group, cast(float) val.floatingValue);
            }
        }
    }

    private void applyConfiguredAudioSettings()
    {
        applyConfiguredMasterSettings();
        if (engine is null || engine.configuration() is null)
            return;
        import bluelava.core.configuration : settingAudioGroupPrefix;
        import std.algorithm.searching : startsWith;
        foreach (id; engine.configuration().settingIdentifiers("audio"))
        {
            if (id.startsWith(settingAudioGroupPrefix) && id.length > settingAudioGroupPrefix.length)
            {
                string group = id[settingAudioGroupPrefix.length .. $];
                PropertyValue val;
                if (engine.configuration().get(id, val) && val.kind == PropertyValueKind.floatingPoint)
                    cast(void) setGlobalGroupGain(group, cast(float) val.floatingValue);
            }
        }
    }

    private void applyConfiguredMasterSettings()
    {
        if (engine is null || engine.configuration() is null)
            return;
        import bluelava.core.configuration : settingAudioMasterMuted, settingAudioMasterVolume;
        PropertyValue val;
        if (engine.configuration().get(settingAudioMasterVolume, val) &&
            val.kind == PropertyValueKind.floatingPoint)
            masterVolumeLevel = cast(float) val.floatingValue;
        if (engine.configuration().get(settingAudioMasterMuted, val) &&
            val.kind == PropertyValueKind.boolean)
            masterMutedFlag = val.booleanValue;
        cast(void) applyEffectiveMasterGain();
    }

    AudioStatus setGroup(SoundHandle handle, string group)
    {
        auto voice = voiceFor(handle);
        return voice is null ? AudioStatus.notFound : statusOf(assignGroup(voice, group));
    }

    private sulfur_status configuredGroupGain(DomainAudio audio, string group, out float gain)
    {
        import bluelava.core.configuration : settingAudioGroupPrefix;
        PropertyValue value;
        auto setting = ".group." ~ group ~ ".gain";
        gain = 1;
        if (auto g = group in globalGroupGains)
        {
            gain = *g;
            return SULFUR_STATUS_SUCCESS;
        }
        if (engine.configuration().get(audioCapability ~ "." ~ audio.name ~ setting, value) ||
            engine.configuration().get(audioCapability ~ setting, value) ||
            engine.configuration().get(settingAudioGroupPrefix ~ group, value))
        {
            if (value.kind != PropertyValueKind.floatingPoint)
                return SULFUR_STATUS_INVALID_ARGUMENT;
            gain = cast(float) value.floatingValue;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status groupBus(DomainAudio audio, string group, out sulfur_audio_gain_bus* bus)
    {
        if (auto existing = group in audio.groups)
        {
            bus = *existing;
            return SULFUR_STATUS_SUCCESS;
        }
        float gain = 1;
        // An audition plays the mix alone, without the volumes of a player.
        auto status = audio is audition ? SULFUR_STATUS_SUCCESS : configuredGroupGain(audio, group, gain);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_renderer_create_gain_bus(audio.renderer, &bus);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        audio.groups[group] = bus;
        status = setBusGain(audio, group, gain);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            audio.groups.remove(group);
            cast(void) sulfur_audio_renderer_remove_gain_bus(audio.renderer, bus);
        }
        return status;
    }

    private sulfur_status assignGroup(Voice voice, string group)
    {
        sulfur_audio_gain_bus* bus;
        auto audio = voice.domain;
        if (group.length != 0 && group != "master")
        {
            auto status = groupBus(audio, group, bus);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        sulfur_audio_renderer* target;
        auto status = groupRenderer(audio, group, target);
        if (status == SULFUR_STATUS_SUCCESS && target !is voice.renderer)
        {
            bool attached;
            version (BlueLavaAudioScene)
                if (voice.bridge !is null)
                {
                    // The next update attaches the element to its scene again.
                    sulfur_scene_audio_destroy(voice.bridge);
                    voice.bridge = null;
                    voice.scene = SceneInstanceHandle.init;
                    attached = true;
                }
            if (!attached)
                status = sulfur_audio_renderer_remove(voice.renderer, voice.element);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                voice.renderer = target;
                status = addElement(voice);
            }
        }
        // The strip of a group applies its gain.
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_renderer_set_element_gain_bus(voice.renderer, voice.element,
                audio.desk is null ? bus : null);
        if (status == SULFUR_STATUS_SUCCESS)
            voice.group = group;
        return status;
    }

    AudioStatus setListener(string domain, AudioListenerComponent listener)
    {
        auto found = domain in domains;
        if (found is null)
            return AudioStatus.notFound;
        auto audio = *found;
        auto status = setLocation(audio, listener);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            audio.listenerEntity = EntityReference.init;
            audio.manualListener = true;
            version (BlueLavaAudioScene)
                audio.explicitListenerScene = SceneInstanceHandle.init;
        }
        return statusOf(status);
    }

    private sulfur_status setLocation(DomainAudio audio, AudioListenerComponent component)
    {
        auto listener = sulfur_audio_listener_default();
        listener.position = sulfur_vec3d(component.x, component.y, component.z);
        listener.orientation = sulfur_quatd(component.rotationX, component.rotationY,
            component.rotationZ, component.rotationW);
        version (BlueLavaAudioScene)
            clearListenerBridge(audio);
        return setLocation(audio, listener);
    }

    private sulfur_status setLocation(DomainAudio audio, sulfur_audio_listener listener)
    {
        auto status = sulfur_audio_renderer_set_listener(audio.renderer, &listener);
        foreach (strip; audio.strips.byValue)
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_renderer_set_listener(strip.renderer, &listener);
        if (status == SULFUR_STATUS_SUCCESS)
            audio.listener = listener;
        return status;
    }

    AudioStatus setListenerEntity(EntityReference entity)
    {
        auto found = entity.domainName in domains;
        if (found is null || (*found).domain is null)
            return AudioStatus.notFound;
        auto audio = *found;
        auto listener = audio.domain.components().get!AudioListenerComponent(entity);
        if (listener is null || !listener.enabled)
            return AudioStatus.notFound;
        auto status = setLocation(audio, *listener);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            audio.listenerEntity = entity;
            audio.manualListener = false;
            version (BlueLavaAudioScene)
                audio.explicitListenerScene = SceneInstanceHandle.init;
        }
        return statusOf(status);
    }

    AudioStatus setSceneListener(string domain, SceneInstanceHandle scene, SceneNode node, bool camera)
    {
        version (BlueLavaAudioScene)
        {
            import std.algorithm.searching : canFind;
            auto found = domain in domains;
            auto provider = engine.modules().capabilityProvider(sceneCapability);
            auto scenes = cast(SceneCapability) provider;
            auto access = cast(SulfurSceneAccess) provider;
            if (found is null || (*found).domain is null || scenes is null || access is null ||
                !scenes.instances(domain).canFind(scene))
                return AudioStatus.notFound;
            auto audio = *found;
            auto status = setSceneLocation(audio, scene, access.nativeInstance(scene), node, camera);
            if (status != SULFUR_STATUS_SUCCESS)
                return statusOf(status);
            audio.listenerEntity = EntityReference.init;
            audio.manualListener = true;
            audio.explicitListenerScene = scene;
            audio.explicitListenerNode = node;
            audio.explicitListenerCamera = camera;
            return AudioStatus.success;
        }
        else
            return AudioStatus.unavailable;
    }

    override bool usesComponent(string typeIdentifier)
    {
        return typeIdentifier == componentIdentifierOf!SoundSourceComponent ||
            typeIdentifier == componentIdentifierOf!AudioListenerComponent;
    }

    override string takeComponents(EntityReference entity)
    {
        auto audio = entity.domainName in domains;
        return audio is null || (*audio).domain is null || synchronize(*audio) ? null : "Audio cannot use this value.";
    }

    private bool synchronize(DomainAudio audio)
    {
        auto domain = audio.domain;
        foreach (id, handle; audio.entitySounds.dup)
            if (voiceFor(SoundHandle(handle)) is null)
                cast(void) destroySound(SoundHandle(handle));

        auto sources = domain.components().queryEntities([componentIdentifierOf!SoundSourceComponent]);
        foreach (entity; sources)
        {
            auto reference = entity.reference();
            auto description = *domain.components().get!SoundSourceComponent(reference);
            auto found = reference.entityIdentifier in audio.entitySounds;
            if (found !is null)
            {
                auto voice = voices[*found];
                if (voice.description == description)
                {
                    version (BlueLavaAudioScene)
                        if (!synchronizeScene(voice))
                            return false;
                    continue;
                }
                cast(void) destroySound(SoundHandle(*found));
            }
            if (description.resource.length == 0)
                continue;
            SoundHandle created;
            auto status = createVoice(audio, description, reference, created);
            if (status != AudioStatus.success)
            {
                stderr.writeln(sulfurAudioModuleIdentifier, ": cannot load ", description.resource, ": ", status);
                return false;
            }
            audio.entitySounds[reference.entityIdentifier] = created.value;
            version (BlueLavaAudioScene)
                if (!synchronizeScene(voices[created.value]))
                    return false;
        }
        return updateListener(audio);
    }

    private bool updateListener(DomainAudio audio)
    {
        version (BlueLavaAudioScene)
        {
            if (audio.explicitListenerScene.isValid())
            {
                auto access = cast(SulfurSceneAccess) engine.modules().capabilityProvider(sceneCapability);
                if (access is null)
                    return false;
                auto status = setSceneLocation(audio, audio.explicitListenerScene,
                    access.nativeInstance(audio.explicitListenerScene), audio.explicitListenerNode,
                    audio.explicitListenerCamera);
                return status == SULFUR_STATUS_SUCCESS || status == SULFUR_STATUS_RESOURCE_BUSY;
            }
        }
        auto components = audio.domain.components();
        if (!audio.listenerEntity.isValid() && !audio.manualListener)
        {
            foreach (candidate; components.queryEntities([componentIdentifierOf!AudioListenerComponent]))
            {
                if (components.get!AudioListenerComponent(candidate.reference()).enabled)
                {
                    audio.listenerEntity = candidate.reference();
                    break;
                }
            }
        }
        if (!audio.listenerEntity.isValid())
            return true;
        Entity live;
        auto component = components.get!AudioListenerComponent(audio.listenerEntity);
        if (component is null || !component.enabled ||
            !audio.domain.entities().lookup(audio.listenerEntity.entityIdentifier, live) ||
            live.state() != EntityLifecycleState.active)
        {
            audio.listenerEntity = EntityReference.init;
            return setLocation(audio, AudioListenerComponent.init) == SULFUR_STATUS_SUCCESS;
        }
        version (BlueLavaAudioScene)
            if (component.followScene)
            {
                SceneInstanceHandle scene;
                SceneNode node;
                auto instance = sceneOccurrence(audio.listenerEntity, scene, node);
                if (instance !is null && sulfur_scene_instance_is_evaluated(instance))
                    return setSceneLocation(audio, scene, instance, node, component.camera) == SULFUR_STATUS_SUCCESS;
            }
        return setLocation(audio, *component) == SULFUR_STATUS_SUCCESS;
    }

    version (BlueLavaAudioScene)
    {
        private sulfur_status setSceneLocation(DomainAudio audio, SceneInstanceHandle scene,
            sulfur_scene_instance* instance, SceneNode node, bool camera)
        {
            if (instance is null || !sulfur_scene_instance_is_evaluated(instance))
                return SULFUR_STATUS_RESOURCE_BUSY;
            if (audio.listenerScene != scene)
            {
                clearListenerBridge(audio);
                auto status = sulfur_scene_audio_create(instance, audio.renderer, 1, &audio.listenerBridge);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
                audio.listenerScene = scene;
            }
            sulfur_audio_listener listener;
            sulfur_status status;
            if (camera)
            {
                sulfur_scene_camera_pose pose;
                status = sulfur_scene_instance_camera_pose(instance, node.value, 1, &pose);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_scene_audio_listener(audio.listenerBridge, &pose, &listener);
            }
            else
                status = sulfur_scene_audio_occurrence_listener(audio.listenerBridge, node.value, &listener);
            return status == SULFUR_STATUS_SUCCESS ? setLocation(audio, listener) : status;
        }

        private static void clearListenerBridge(DomainAudio audio)
        {
            sulfur_scene_audio_destroy(audio.listenerBridge);
            audio.listenerBridge = null;
            audio.listenerScene = SceneInstanceHandle.init;
        }

        private sulfur_scene_instance* sceneOccurrence(EntityReference entity, out SceneInstanceHandle scene,
            out SceneNode node)
        {
            auto module_ = engine.modules().capabilityProvider(sceneCapability);
            auto association = cast(SceneEntityAssociation) module_;
            auto access = cast(SulfurSceneAccess) module_;
            if (association is null || access is null || !association.entityNode(entity, scene, node))
                return null;
            return access.nativeInstance(scene);
        }

        private extern(C) static sulfur_event_flow beforeSceneDestroyed(const(void)* payload, void* user)
        {
            auto event = cast(const(SceneInstanceDestroyingEvent)*) payload;
            auto module_ = cast(SulfurAudioModule) user;
            foreach (audio; module_.domains)
            {
                if (module_.engine.id() != event.contextIdentifier)
                    continue;
                if (audio.explicitListenerScene == event.instance)
                    audio.explicitListenerScene = SceneInstanceHandle.init;
                if (audio.listenerScene == event.instance)
                    clearListenerBridge(audio);
            }
            foreach (voice; module_.voices)
            {
                if (voice.bridge !is null && voice.entity.contextIdentifier == event.contextIdentifier &&
                    voice.scene == event.instance)
                {
                    sulfur_scene_audio_destroy(voice.bridge);
                    voice.bridge = null;
                    voice.scene = SceneInstanceHandle.init;
                    cast(void) sulfur_audio_renderer_add(voice.renderer, voice.element);
                    cast(void) module_.assignGroup(voice, voice.group);
                }
            }
            return SULFUR_EVENT_CONTINUE;
        }

        private bool synchronizeScene(Voice voice)
        {
            if (!voice.description.spatial || !voice.entity.isValid())
                return true;
            SceneInstanceHandle scene;
            SceneNode node;
            auto instance = sceneOccurrence(voice.entity, scene, node);
            if (voice.bridge !is null && (voice.scene != scene || voice.occurrence != node.value))
            {
                sulfur_scene_audio_destroy(voice.bridge);
                voice.bridge = null;
                if (sulfur_audio_renderer_add(voice.renderer, voice.element) != SULFUR_STATUS_SUCCESS)
                    return false;
                if (assignGroup(voice, voice.group) != SULFUR_STATUS_SUCCESS)
                    return false;
            }
            if (instance is null || !sulfur_scene_instance_is_evaluated(instance))
                return true;
            if (voice.bridge is null)
            {
                auto status = sulfur_scene_audio_create(instance, voice.renderer, 1, &voice.bridge);
                if (status != SULFUR_STATUS_SUCCESS)
                    return false;
                if (sulfur_audio_renderer_remove(voice.renderer, voice.element) != SULFUR_STATUS_SUCCESS)
                    return false;
                auto emitter = sulfur_scene_audio_emitter_default();
                emitter.location = sulfur_vec3d(voice.description.x, voice.description.y, voice.description.z);
                emitter.spatialize = true;
                status = sulfur_scene_audio_attach(voice.bridge, node.value, voice.element, &emitter);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_audio_renderer_set_element_motion(voice.renderer, voice.element, true);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = assignGroup(voice, voice.group);
                if (status != SULFUR_STATUS_SUCCESS)
                    return false;
                voice.scene = scene;
                voice.occurrence = node.value;
            }
            return sulfur_scene_audio_update(voice.bridge, &voice.domain.listener) == SULFUR_STATUS_SUCCESS;
        }
    }

    private sulfur_status emitEvents(ulong id, Voice voice)
    {
        for (;;)
        {
            sulfur_audio_sound_event event;
            bool available;
            auto status = sulfur_audio_sound_poll_event(voice.sound, &event, &available);
            if (status != SULFUR_STATUS_SUCCESS || !available)
                return status;
            if (event.type == SULFUR_AUDIO_SOUND_EVENT_ENDED)
                voice.feed = false;
            // UI and audition sounds belong to no domain, so nobody listens for their events.
            if (voice.domain.domain is null)
                continue;
            PlaybackEvent result = PlaybackEvent(voice.domain.domain.contextId(), voice.domain.domain.id(),
                voice.entity.entityIdentifier, voice.entity.isValid() ? voice.entity.generation : 0, SoundHandle(id),
                cast(PlaybackEventKind) (event.type - SULFUR_AUDIO_SOUND_EVENT_STARTED), event.frame);
            status = engine.enqueueEvent(&audioPlaybackEventType, &result);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
    }

    private sulfur_status renderBlockInto(DomainAudio audio, float[] samples)
    {
        if (audio.frame > ulong.max - samples.length / 2)
            return SULFUR_STATUS_INVALID_RANGE;
        auto status = feedStreams(audio);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        sulfur_audio_buffer_view view;
        view.format = format;
        view.frames = samples.length / 2;
        view.planes[0] = samples.ptr;
        status = audio.desk !is null ? renderStrips(audio, samples) :
            sulfur_audio_renderer_render(audio.renderer, audio.frame, &view);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        audio.frame += view.frames;
        return emitEvents(audio);
    }

    private sulfur_status feedStreams(DomainAudio audio)
    {
        foreach (voice; voices)
        {
            if (voice.domain is audio && voice.feed)
            {
                size_t fed;
                auto status = sulfur_audio_decoder_feed(voice.decoder, voice.stream, voice.looping, &fed);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status emitEvents(DomainAudio audio)
    {
        foreach (id, voice; voices)
        {
            if (voice.domain !is audio)
                continue;
            auto status = emitEvents(id, voice);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    AudioStatus render(string domain, size_t frames, out float[] samples)
    {
        auto found = domain in domains;
        if (found is null || (*found).domain is null)
            return AudioStatus.notFound;
        auto audio = *found;
        if (hasOutput(audio) || audio.domain.state() != DomainLifecycleState.running)
            return AudioStatus.unavailable;
        if (frames > size_t.max / (2 * float.sizeof))
            return AudioStatus.invalid;
        auto output = new float[2 * frames];
        auto status = renderOffline(audio, output);
        if (status != SULFUR_STATUS_SUCCESS)
            return statusOf(status);
        samples = output;
        return AudioStatus.success;
    }

    private bool movieActive;

    void movieMode(bool enabled) { movieActive = enabled; }

    bool mixMovieBlock(float[] stereo)
    {
        if (!movieActive || stereo.length > renderBlock * 2 || stereo.length % 2) return false;
        float[renderBlock * 2] block;
        stereo[] = 0;
        bool mix(DomainAudio audio)
        {
            block[] = 0;
            if (renderBlockInto(audio, block[0 .. stereo.length]) != SULFUR_STATUS_SUCCESS) return false;
            stereo[] += block[0 .. stereo.length];
            return true;
        }
        foreach (audio; domains)
            if (audio.domain !is null && audio.domain.state() == DomainLifecycleState.running &&
                (!updateListener(audio) || !mix(audio))) return false;
        if (mediaRouteDomain !is null && !mix(mediaRouteDomain)) return false;
        return desk is null || finishDesk(desk, stereo) == SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status serviceGameDesk()
    {
        if (desk.playback is null)
            return SULFUR_STATUS_SUCCESS;
        DomainAudio[] playing;
        foreach (audio; domains.byValue)
        {
            if (!audio.deskOutput || audio.domain.state() != DomainLifecycleState.running)
                continue;
            if (!updateListener(audio))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            playing ~= audio;
        }
        if (mediaRouteDomain !is null)
            playing ~= mediaRouteDomain;
        auto status = serviceDesk(desk, playing);
        if (status == SULFUR_STATUS_SUCCESS && uiSounds.length)
            releaseFinishedEffects();
        return status;
    }

    private extern(C) static sulfur_status serviceOutput(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick, void* user)
    {
        auto module_ = cast(SulfurAudioModule) user;
        if (module_.movieActive) return SULFUR_STATUS_SUCCESS;
        // A device that stops ends the audition, not Designer.
        if (module_.audition !is null && module_.audition.deskOutput &&
            module_.serviceDesk(module_.audition.desk, [module_.audition]) != SULFUR_STATUS_SUCCESS)
            module_.endAudition();
        if (module_.desk !is null)
            return module_.serviceGameDesk();
        if (module_.mediaRouteDomain !is null)
        {
            auto media = module_.mediaRouteDomain;
            size_t rendered;
            auto status = sulfur_audio_renderer_service_stream(media.renderer, media.destination,
                outputQueueFrames, &rendered);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            if (module_.uiSounds.length)
                module_.releaseFinishedEffects();
        }
        foreach (audio; module_.domains)
        {
            if (audio.playback is null || audio.domain.state() != DomainLifecycleState.running)
                continue;
            if (!module_.updateListener(audio))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            auto status = module_.feedStreams(audio);
            size_t rendered;
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_renderer_service_stream(audio.renderer, audio.destination,
                    outputQueueFrames, &rendered);
            sulfur_audio_clock clock;
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_audio_stream_get_clock(audio.playback, &clock);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            audio.frame = clock.write_frame;
            status = module_.emitEvents(audio);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return sulfurAudioModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreRelationshipsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        import std.conv : to;
        error = null;
        foreach (domName, audio; domains)
        {
            if (audio is null || !context.permitsDomain(domName)) continue;

            PropertyMapEntry[] gainEntries;
            foreach (grp, val; audio.groupGains)
            {
                gainEntries ~= PropertyMapEntry(grp, propFloat(val));
            }
            entries ~= PersistenceEntry(participantIdentifier(), "audio_domain:" ~ domName,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("domain", propString(domName)),
                    PropertyMapEntry("groupGains", propMap(gainEntries)),
                    PropertyMapEntry("manualListener", propBool(audio.manualListener)),
                    PropertyMapEntry("listenerEntityId", propUint(audio.listenerEntity.entityIdentifier)),
                    PropertyMapEntry("lx", propFloat(audio.listener.position.x)),
                    PropertyMapEntry("ly", propFloat(audio.listener.position.y)),
                    PropertyMapEntry("lz", propFloat(audio.listener.position.z)),
                    PropertyMapEntry("rx", propFloat(audio.listener.orientation.x)),
                    PropertyMapEntry("ry", propFloat(audio.listener.orientation.y)),
                    PropertyMapEntry("rz", propFloat(audio.listener.orientation.z)),
                    PropertyMapEntry("rw", propFloat(audio.listener.orientation.w)),
                ]));
        }

        foreach (vid, voice; voices)
        {
            if (voice is null || voice.domain is null || voice.domain is mediaRouteDomain ||
                voice.domain is audition) continue;
            string domName = voice.domain.name;
            if (!context.permitsDomain(domName)) continue;
            if (voice.entity.isValid() && voice.domain.domain !is null)
            {
                Entity ent;
                if (voice.domain.domain.entities().lookup(voice.entity.entityIdentifier, ent) &&
                    !context.permitsEntity(ent))
                {
                    continue;
                }
            }
            SoundState st;
            if (state(SoundHandle(vid), st) != AudioStatus.success) continue;
            context.recordRequiredResource(voice.description.resource);
            float actualGain = voice.gain;
            sulfur_audio_sound_get_gain(voice.sound, &actualGain);
            float actualPitch = voice.description.pitch;
            sulfur_audio_sound_get_pitch(voice.sound, &actualPitch);

            entries ~= PersistenceEntry(participantIdentifier(),
                "audio_voice:" ~ domName ~ ":" ~ vid.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("domain", propString(domName)),
                    PropertyMapEntry("entityId", propUint(voice.entity.entityIdentifier)),
                    PropertyMapEntry("resource", propString(voice.description.resource)),
                    PropertyMapEntry("group", propString(voice.group)),
                    PropertyMapEntry("gain", propFloat(actualGain)),
                    PropertyMapEntry("pitch", propFloat(actualPitch)),
                    PropertyMapEntry("looping", propBool(voice.looping)),
                    PropertyMapEntry("spatial", propBool(voice.description.spatial)),
                    PropertyMapEntry("streaming", propBool(voice.description.streaming)),
                    PropertyMapEntry("x", propFloat(voice.description.x)),
                    PropertyMapEntry("y", propFloat(voice.description.y)),
                    PropertyMapEntry("z", propFloat(voice.description.z)),
                    PropertyMapEntry("playbackState", propInt(cast(long) st.state)),
                    PropertyMapEntry("frame", propUint(st.frame)),
                ]));
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map ||
                propMapString(entry.payload, "domain").length == 0)
            {
                error = "Malformed audio persistence entry '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        pendingDomainRestores = null;
        pendingVoiceRestores = null;
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            string domName = propMapString(entry.payload, "domain");
            if (entry.recordKey.length > 13 && entry.recordKey[0 .. 13] == "audio_domain:")
            {
                PendingDomainAudioRestore dr;
                dr.domain = domName;
                dr.manualListener = propMapBool(entry.payload, "manualListener", false);
                dr.listenerEntityId = propMapUint(entry.payload, "listenerEntityId", 0);
                dr.lx = propMapFloat(entry.payload, "lx", 0.0);
                dr.ly = propMapFloat(entry.payload, "ly", 0.0);
                dr.lz = propMapFloat(entry.payload, "lz", 0.0);
                dr.rx = propMapFloat(entry.payload, "rx", 0.0);
                dr.ry = propMapFloat(entry.payload, "ry", 0.0);
                dr.rz = propMapFloat(entry.payload, "rz", 0.0);
                dr.rw = propMapFloat(entry.payload, "rw", 1.0);
                PropertyValue gainsMap;
                if (propMapGet(entry.payload, "groupGains", gainsMap) &&
                    gainsMap.kind == PropertyValueKind.map)
                {
                    foreach (ref g; gainsMap.mapValue)
                    {
                        dr.groupGains[g.key] = cast(float) g.value.floatingValue;
                    }
                }
                pendingDomainRestores ~= dr;
            }
            else if (entry.recordKey.length > 12 && entry.recordKey[0 .. 12] == "audio_voice:")
            {
                PendingVoiceRestore vr;
                vr.domain = domName;
                vr.entityId = propMapUint(entry.payload, "entityId", 0);
                vr.description.resource = propMapString(entry.payload, "resource");
                vr.description.group = propMapString(entry.payload, "group", "effects");
                vr.description.gain = cast(float) propMapFloat(entry.payload, "gain", 1.0);
                vr.description.pitch = cast(float) propMapFloat(entry.payload, "pitch", 1.0);
                vr.description.looping = propMapBool(entry.payload, "looping", false);
                vr.description.spatial = propMapBool(entry.payload, "spatial", false);
                vr.description.streaming = propMapBool(entry.payload, "streaming", false);
                vr.description.autoplay = false;
                vr.description.x = propMapFloat(entry.payload, "x", 0.0);
                vr.description.y = propMapFloat(entry.payload, "y", 0.0);
                vr.description.z = propMapFloat(entry.payload, "z", 0.0);
                vr.playbackState = cast(PlaybackState) propMapInt(entry.payload, "playbackState", 0);
                vr.frame = propMapUint(entry.payload, "frame", 0);
                pendingVoiceRestores ~= vr;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        foreach (ref dr; pendingDomainRestores)
        {
            foreach (grp, val; dr.groupGains)
            {
                cast(void) setGroupGain(dr.domain, grp, val);
            }
            if (dr.manualListener)
            {
                AudioListenerComponent lp;
                lp.enabled = true;
                lp.x = dr.lx; lp.y = dr.ly; lp.z = dr.lz;
                lp.rotationX = dr.rx; lp.rotationY = dr.ry; lp.rotationZ = dr.rz; lp.rotationW = dr.rw;
                cast(void) setListener(dr.domain, lp);
            }
            else if (dr.listenerEntityId != 0)
            {
                EntityReference liveRef;
                if (context.resolveEntityReference(PersistentEntityId(dr.domain, dr.listenerEntityId), liveRef))
                {
                    cast(void) setListenerEntity(liveRef);
                }
            }
        }

        foreach (ref vr; pendingVoiceRestores)
        {
            SoundHandle handle;
            if (vr.entityId != 0)
            {
                EntityReference liveRef;
                if (!context.resolveEntityReference(PersistentEntityId(vr.domain, vr.entityId), liveRef))
                    continue;
                if (soundFor(liveRef, handle) != AudioStatus.success)
                    continue;
            }
            else
            {
                if (createSound(vr.domain, vr.description, handle) != AudioStatus.success)
                    continue;
            }
            cast(void) setGain(handle, vr.description.gain);
            cast(void) setPitch(handle, vr.description.pitch);
            cast(void) setLooping(handle, vr.description.looping);
            if (vr.description.group.length != 0)
            {
                cast(void) setGroup(handle, vr.description.group);
            }
            if (vr.playbackState == PlaybackState.playing)
            {
                cast(void) play(handle);
                if (vr.frame > 0) cast(void) seek(handle, vr.frame);
            }
            else if (vr.playbackState == PlaybackState.paused)
            {
                cast(void) play(handle);
                if (vr.frame > 0) cast(void) seek(handle, vr.frame);
                cast(void) pause(handle);
            }
            else
            {
                cast(void) stop(handle);
            }
        }

        pendingDomainRestores = null;
        pendingVoiceRestores = null;
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        pendingDomainRestores = null;
        pendingVoiceRestores = null;
    }
}
