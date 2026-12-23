// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.sulfur_provider;

import bluelava.core.context : EngineContext, EngineExecutionMode;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainDestroyedEvent, domainDestroyedEventType,
    DomainLifecycleState;
import bluelava.core.entity_model : Entity, EntityReference, EntityStatus, PersistentEntityId;
import bluelava.core.component_pool : ComponentStatus;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeRegistrationStatus;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.resource : ResourceId;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.video.script : VideoScript;
import bluelava.modules.video.api;
import bluelava.modules.video.events : videoEventType;
import bluelava.sulfur.native;
import std.math : isFinite;
import std.string : fromStringz;

enum sulfurVideoModuleIdentifier = "bluelava.video.sulfur";

interface SulfurVideoAccess
{
    /// Caller releases the retained frame with sulfur_video_frame_release.
    sulfur_video_frame* retainVideoFrame(VideoHandle handle);
}

ModuleDescriptor sulfurVideoModuleDescriptor(EngineContext engine)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurVideoModuleIdentifier;
    descriptor.displayName = "Sulfur Video";
    descriptor.description = "Independent resource-backed video playback";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = [videoCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new SulfurVideoModule(engine);
    return descriptor;
}

private final class Playback
{
    VideoHandle handle;
    VideoDescription description;
    VideoDescription componentDescription;
    Domain domain;
    sulfur_video_playback* native;
    sulfur_video_frame* frame;
    void delegate() releaseAudio;
    void delegate() releaseRoute;
    bool audioAllowed;
    ulong resourceVersion;
    ulong manualTime;
    bool pausedByDomain, restoredEnd, announcesStart;
    VideoEventKind pendingStart;
    sulfur_status failure = SULFUR_STATUS_SUCCESS;
}

private final class SulfurVideoModule : EngineModule, ModuleLifecycle, VideoCapability, SulfurVideoAccess, ScriptBindingProvider, PersistenceParticipant
{
    private EngineContext engine;
    private Playback[ulong] instances;
    private ulong[EntityReference] entityPlaybacks;
    private ulong nextHandle = 1;
    private sulfur_runtime_hook updateHook;
    private sulfur_event_timer wakeTimer;
    private sulfur_event_subscription domainDestroyed;
    private bool active;
    private bool deliveringEvent;
    private const(PropertyValue)[] pendingRestore;
    private bool hasPendingRestore;
    private ulong configListenerHandle;
    private float configuredVideoGain = 1.0f;
    private bool configuredVideoMuted = false;
    private float configuredCutsceneGain = 1.0f;
    private bool configuredCutsceneMuted = false;

    this(EngineContext engine) { this.engine = engine; }

    ScriptBindings scriptBindings(const ScriptingConfig)
    {
        return (new VideoScript(this)).bindings();
    }

    bool initializeModule()
    {
        if (engine.types().register!VideoComponent(sulfurVideoModuleIdentifier) != TypeRegistrationStatus.success ||
            engine.registerEvent(&domainDestroyedEventType, 0, &onDomainDestroyed, cast(void*) this,
                &domainDestroyed) != SULFUR_STATUS_SUCCESS)
            return false;
        if (engine.configuration() !is null)
        {
            configListenerHandle = engine.configuration().addChangeListener(&onVideoConfigurationChanged);
            applyConfiguredVideoSettings();
        }
        return true;
    }

    bool startModule()
    {
        active = engine.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, -100, &onUpdate, cast(void*) this,
            &updateHook) == SULFUR_STATUS_SUCCESS;
        return active;
    }

    bool executeModule(ulong deltaNanoseconds) { return true; }
    void shutdownModule()
    {
        active = false;
        if (wakeTimer != 0)
        {
            cast(void) sulfur_event_loop_cancel_timer(engine.eventLoop(), wakeTimer);
            wakeTimer = 0;
        }
        if (updateHook != 0)
        {
            cast(void) engine.removeRuntimeHook(updateHook);
            updateHook = 0;
        }
    }

    void destroyModule()
    {
        if (configListenerHandle != 0 && engine !is null && engine.configuration() !is null)
        {
            engine.configuration().removeChangeListener(configListenerHandle);
            configListenerHandle = 0;
        }
        shutdownModule();
        if (domainDestroyed != 0)
            cast(void) engine.unregisterEvent(domainDestroyed);
        foreach (playback; instances)
            release(playback);
        instances = null;
        entityPlaybacks = null;
    }

    bool resourceAvailable(string resource)
    {
        if (!engine.isOwnerThread())
            return false;
        string providerName;
        ResourceId identifier;
        auto provider = engine.resources().resolve(resource, providerName, identifier);
        return provider !is null && provider.exists(identifier);
    }

    VideoStatus create(VideoDescription description, out VideoHandle handle)
    {
        if (!canMutate || description.resource.length == 0 || nextHandle == 0)
            return VideoStatus.invalidArgument;
        auto config = description.configuration;
        if (config.timing < VideoTiming.min || config.timing > VideoTiming.max ||
            !isFinite(config.speed) || config.speed <= 0.0 || !isFinite(config.gain) || config.gain < 0.0f)
            return VideoStatus.invalidArgument;

        Domain domain;
        if (description.entity.isValid())
        {
            if (description.domain.length == 0)
                description.domain = description.entity.domainName;
            if (description.domain != description.entity.domainName ||
                description.entity.contextIdentifier != engine.id())
                return VideoStatus.invalidArgument;
        }
        if (description.domain.length != 0)
        {
            if (!engine.domains().lookup(description.domain, domain))
                return VideoStatus.notFound;
            Entity entity;
            if (description.entity.isValid() && domain.entities().resolve(description.entity, entity) != EntityStatus.success)
                return VideoStatus.notFound;
        }
        if (domain is null && (config.pauseWithDomain || config.timing == VideoTiming.domain))
            return VideoStatus.invalidArgument;

        ResourceHandle source;
        auto status = engine.resourceCache().acquireBytes(description.resource, source);
        if (status != SULFUR_STATUS_SUCCESS)
            return VideoStatus.resourceUnavailable;
        auto bytes = source.bytes();
        sulfur_video_load_options options;
        PropertyValue output;
        bool outputEnabled = engine.modules().actualExecutionEnvironment() != ModuleExecutionEnvironment.server;
        if ((description.domain.length != 0 &&
            engine.configuration().get("bluelava.audio." ~ description.domain ~ ".output", output)) ||
            engine.configuration().get("bluelava.audio.output", output))
        {
            if (output.kind != PropertyValueKind.boolean)
                return VideoStatus.invalidArgument;
            outputEnabled = output.booleanValue;
        }
        config.muted = config.muted || !outputEnabled;
        if (!config.muted && (config.timing != VideoTiming.realTime || !engine.usesSystemClock()))
            return VideoStatus.unsupported;
        bool audioAllowed = outputEnabled && config.timing == VideoTiming.realTime && engine.usesSystemClock();
        options.muted = !audioAllowed;
        options.events = engine.eventContext();
        options.event_id = nextHandle;
        void delegate() releaseAudio;
        scope (exit)
            if (releaseAudio !is null)
                releaseAudio();
        if (audioAllowed)
        {
            auto audio = cast(SulfurAudioContextAccess) engine.modules().capabilityProvider("bluelava.audio");
            if (audio !is null)
            {
                status = audio.acquireAudioContext(options.audio, releaseAudio);
                if (status != SULFUR_STATUS_SUCCESS)
                    return mapStatus(status);
            }
        }
        sulfur_video_playback* native;
        status = sulfur_video_load_memory_with_options(bytes.ptr, bytes.length, &options, &native);
        if (status != SULFUR_STATUS_SUCCESS)
            return mapStatus(status);
        scope (exit)
            sulfur_video_playback_destroy(native);

        status = sulfur_video_playback_speed(native, config.speed);
        if (status == SULFUR_STATUS_SUCCESS && config.looping)
        {
            ulong end = config.loopEndNanoseconds == 0 ? sulfur_video_playback_duration(native) :
                config.loopEndNanoseconds;
            status = sulfur_video_playback_loop(native, true, config.loopStartNanoseconds, end);
        }
        if (status != SULFUR_STATUS_SUCCESS)
            return mapStatus(status);

        void delegate() releaseRoute;
        string effectiveGroup = config.audioGroup.length != 0 ? config.audioGroup : "video";
        if (audioAllowed && sulfur_video_playback_has_audio(native))
        {
            if (auto audioRoute = cast(SulfurAudioRouteAccess) engine.modules().capabilityProvider("bluelava.audio"))
            {
                sulfur_audio_renderer* renderer;
                sulfur_audio_gain_bus* bus;
                status = audioRoute.acquireAudioRoute(description.domain, effectiveGroup, renderer, bus, releaseRoute);
                if (status != SULFUR_STATUS_SUCCESS)
                    return mapStatus(status);
                status = sulfur_video_playback_set_audio_route(native, renderer, bus);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    releaseRoute();
                    return mapStatus(status);
                }
            }
        }

        float baseGain = config.gain;
        bool isCutscene = effectiveGroup == "cutscene";
        float effGain = baseGain * (isCutscene ? configuredCutsceneGain : configuredVideoGain);
        bool effMuted = config.muted || (isCutscene ? configuredCutsceneMuted : configuredVideoMuted);
        status = sulfur_video_playback_set_audio_gain(native, effGain);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_video_playback_set_muted(native, effMuted);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_video_playback_destroy(native);
            native = null;
            if (releaseRoute !is null)
                releaseRoute();
            return mapStatus(status);
        }

        auto playback = new Playback;
        playback.handle = VideoHandle(nextHandle++);
        playback.description = description;
        playback.domain = domain;
        playback.resourceVersion = source.resourceVersion();
        playback.native = native;
        playback.releaseAudio = releaseAudio;
        playback.releaseRoute = releaseRoute;
        playback.audioAllowed = audioAllowed;
        releaseAudio = null;
        instances[playback.handle.value] = playback;
        handle = playback.handle;
        native = null;
        return VideoStatus.success;
    }

    VideoStatus destroy(VideoHandle handle)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        instances.remove(handle.value);
        release(playback);
        return VideoStatus.success;
    }

    bool hasAudio(VideoHandle handle)
    {
        auto found = handle.value in instances;
        if (found is null || (*found).native is null)
            return false;
        return sulfur_video_playback_has_audio((*found).native);
    }

    VideoStatus setAudioGain(VideoHandle handle, float gain)
    {
        if (!isFinite(gain) || gain < 0.0f)
            return VideoStatus.invalidArgument;
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        bool isCutscene = playback.description.configuration.audioGroup == "cutscene";
        float effGain = gain * (isCutscene ? configuredCutsceneGain : configuredVideoGain);
        auto status = sulfur_video_playback_set_audio_gain(playback.native, effGain);
        if (status == SULFUR_STATUS_SUCCESS)
            playback.description.configuration.gain = gain;
        return mapStatus(status);
    }

    VideoStatus audioGain(VideoHandle handle, out float gain)
    {
        gain = 1.0f;
        auto found = handle.value in instances;
        if (found is null || (*found).native is null)
            return VideoStatus.notFound;
        return mapStatus(sulfur_video_playback_get_audio_gain((*found).native, &gain));
    }

    VideoStatus setMuted(VideoHandle handle, bool muted)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        bool isCutscene = playback.description.configuration.audioGroup == "cutscene";
        bool effMuted = !playback.audioAllowed || muted || (isCutscene ? configuredCutsceneMuted : configuredVideoMuted);
        auto status = sulfur_video_playback_set_muted(playback.native, effMuted);
        if (status == SULFUR_STATUS_SUCCESS)
            playback.description.configuration.muted = muted;
        return mapStatus(status);
    }

    VideoStatus isMuted(VideoHandle handle, out bool muted)
    {
        muted = false;
        auto found = handle.value in instances;
        if (found is null || (*found).native is null)
            return VideoStatus.notFound;
        return mapStatus(sulfur_video_playback_get_muted((*found).native, &muted));
    }

    private void onVideoConfigurationChanged(const string[] changed)
    {
        import bluelava.core.configuration : settingCutsceneGain, settingCutsceneMuted,
            settingVideoGain, settingVideoMuted;
        import std.algorithm.searching : canFind;
        if (changed.canFind(settingVideoGain) || changed.canFind(settingVideoMuted) ||
            changed.canFind(settingCutsceneGain) || changed.canFind(settingCutsceneMuted))
        {
            applyConfiguredVideoSettings();
        }
    }

    private void applyConfiguredVideoSettings()
    {
        import bluelava.core.configuration : settingCutsceneGain, settingCutsceneMuted,
            settingVideoGain, settingVideoMuted;
        if (engine is null || engine.configuration() is null)
            return;
        PropertyValue val;
        if (engine.configuration().get(settingVideoGain, val) && val.kind == PropertyValueKind.floatingPoint)
        {
            configuredVideoGain = cast(float) val.floatingValue;
            engine.configuration().setEffectiveValue(settingVideoGain, val);
        }
        if (engine.configuration().get(settingVideoMuted, val) && val.kind == PropertyValueKind.boolean)
        {
            configuredVideoMuted = val.booleanValue;
            engine.configuration().setEffectiveValue(settingVideoMuted, val);
        }
        if (engine.configuration().get(settingCutsceneGain, val) && val.kind == PropertyValueKind.floatingPoint)
        {
            configuredCutsceneGain = cast(float) val.floatingValue;
            engine.configuration().setEffectiveValue(settingCutsceneGain, val);
        }
        if (engine.configuration().get(settingCutsceneMuted, val) && val.kind == PropertyValueKind.boolean)
        {
            configuredCutsceneMuted = val.booleanValue;
            engine.configuration().setEffectiveValue(settingCutsceneMuted, val);
        }
        foreach (playback; instances.byValue)
        {
            if (playback is null || playback.native is null)
                continue;
            bool isCutscene = playback.description.configuration.audioGroup == "cutscene";
            float baseGain = playback.description.configuration.gain;
            float effGain = baseGain * (isCutscene ? configuredCutsceneGain : configuredVideoGain);
            bool effMuted = !playback.audioAllowed || playback.description.configuration.muted ||
                (isCutscene ? configuredCutsceneMuted : configuredVideoMuted);
            cast(void) sulfur_video_playback_set_audio_gain(playback.native, effGain);
            cast(void) sulfur_video_playback_set_muted(playback.native, effMuted);
        }
    }

    private static void release(Playback playback)
    {
        sulfur_video_frame_release(playback.frame);
        sulfur_video_playback_destroy(playback.native);
        if (playback.releaseRoute !is null)
            playback.releaseRoute();
        if (playback.releaseAudio !is null)
            playback.releaseAudio();
    }

    VideoStatus play(VideoHandle handle)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        auto previous = state(playback);
        if (previous == VideoState.failed)
            return mapStatus(playback.failure);
        if (previous == VideoState.ended)
            return VideoStatus.invalidArgument;
        auto result = sulfur_video_playback_play(playback.native, time(playback));
        if (result != SULFUR_STATUS_SUCCESS)
            return fail(playback, result);
        if (previous != state(playback))
        {
            playback.pendingStart = previous == VideoState.paused ? VideoEventKind.resumed : VideoEventKind.started;
            playback.announcesStart = true;
            notify(playback, VideoEventKind.buffering);
            cast(void) engine.requestRender();
            if (playback.description.configuration.timing == VideoTiming.manual)
                return update(playback);
        }
        return VideoStatus.success;
    }

    VideoStatus pause(VideoHandle handle)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        playback.pausedByDomain = false;
        return pauseNative(playback);
    }

    private VideoStatus pauseNative(Playback playback)
    {
        auto previous = state(playback);
        if (previous == VideoState.failed)
            return mapStatus(playback.failure);
        auto status = finish(playback, sulfur_video_playback_pause(playback.native), previous, VideoEventKind.paused);
        if (status == VideoStatus.success)
            playback.announcesStart = false;
        return status;
    }

    VideoStatus resume(VideoHandle handle)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        return state(playback) == VideoState.paused ? play(handle) : VideoStatus.invalidArgument;
    }

    VideoStatus stop(VideoHandle handle)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        auto previous = state(playback);
        auto result = sulfur_video_playback_stop(playback.native);
        if (result == SULFUR_STATUS_SUCCESS)
        {
            playback.failure = SULFUR_STATUS_SUCCESS;
            playback.restoredEnd = false;
            playback.pausedByDomain = false;
            playback.announcesStart = false;
            clearFrame(playback);
        }
        return finish(playback, result, previous, VideoEventKind.stopped);
    }

    VideoStatus restart(VideoHandle handle)
    {
        auto result = stop(handle);
        return result == VideoStatus.success ? play(handle) : result;
    }

    VideoStatus seek(VideoHandle handle, ulong positionNanoseconds)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        auto previous = state(playback);
        auto result = sulfur_video_playback_seek(playback.native, positionNanoseconds);
        if (result != SULFUR_STATUS_SUCCESS)
            return fail(playback, result);
        playback.restoredEnd = false;
        clearFrame(playback);
        notify(playback, VideoEventKind.seeked);
        if (previous != VideoState.buffering && state(playback) == VideoState.buffering)
            notify(playback, VideoEventKind.buffering);
        return VideoStatus.success;
    }

    VideoStatus step(VideoHandle handle)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        auto previous = state(playback);
        if (previous == VideoState.failed || previous == VideoState.playing || previous == VideoState.buffering)
            return VideoStatus.invalidArgument;
        sulfur_video_frame* frame;
        auto result = sulfur_video_playback_step(playback.native, &frame);
        if (result == SULFUR_STATUS_SUCCESS)
            playback.restoredEnd = false;
        present(playback, frame);
        return finish(playback, result, previous, state(playback) == VideoState.ended ?
            VideoEventKind.ended : VideoEventKind.paused);
    }

    VideoStatus advance(VideoHandle handle, ulong deltaNanoseconds)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        if (playback.description.configuration.timing != VideoTiming.manual)
            return VideoStatus.unsupported;
        if (deltaNanoseconds > ulong.max - playback.manualTime)
            return VideoStatus.invalidArgument;
        playback.manualTime += deltaNanoseconds;
        return update(playback);
    }

    VideoStatus setSpeed(VideoHandle handle, double speed)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        auto previous = state(playback);
        auto result = sulfur_video_playback_speed(playback.native, speed);
        if (result != SULFUR_STATUS_SUCCESS)
            return fail(playback, result);
        playback.description.configuration.speed = speed;
        if (previous != VideoState.buffering && state(playback) == VideoState.buffering)
            notify(playback, VideoEventKind.buffering);
        return VideoStatus.success;
    }

    VideoStatus setLoop(VideoHandle handle, bool enabled, ulong startNanoseconds, ulong endNanoseconds)
    {
        auto playback = mutablePlayback(handle);
        if (playback is null)
            return VideoStatus.notFound;
        ulong end = enabled && endNanoseconds == 0 ? sulfur_video_playback_duration(playback.native) : endNanoseconds;
        auto previous = state(playback);
        auto result = sulfur_video_playback_loop(playback.native, enabled, startNanoseconds, end);
        if (result != SULFUR_STATUS_SUCCESS)
            return fail(playback, result);
        playback.description.configuration.looping = enabled;
        playback.description.configuration.loopStartNanoseconds = startNanoseconds;
        playback.description.configuration.loopEndNanoseconds = endNanoseconds;
        if (previous != VideoState.buffering && state(playback) == VideoState.buffering)
            notify(playback, VideoEventKind.buffering);
        return VideoStatus.success;
    }

    VideoStatus inspect(VideoHandle handle, out VideoPlayback snapshot)
    {
        auto playback = find(handle);
        if (playback is null)
            return VideoStatus.notFound;
        snapshot.description = playback.description;
        snapshot.state = state(playback);
        snapshot.positionNanoseconds = sulfur_video_playback_position(playback.native);
        snapshot.durationNanoseconds = sulfur_video_playback_duration(playback.native);
        snapshot.resourceVersion = playback.resourceVersion;
        snapshot.lastStatus = mapStatus(playback.failure);
        static if (__traits(compiles, sulfur_video_playback_backend(playback.native)))
            snapshot.backend = fromStringz(sulfur_video_playback_backend(playback.native)).idup;
        if (playback.failure != SULFUR_STATUS_SUCCESS)
            snapshot.diagnostic = fromStringz(sulfur_status_string(playback.failure)).idup;
        if (playback.frame !is null)
        {
            auto description = sulfur_video_frame_get_description(playback.frame);
            snapshot.width = description.width;
            snapshot.height = description.height;
        }
        return VideoStatus.success;
    }

    VideoStatus forEntity(EntityReference entity, out VideoHandle handle)
    {
        if (!engine.isOwnerThread())
            return VideoStatus.invalidArgument;
        auto found = entity in entityPlaybacks;
        if (found is null || find(VideoHandle(*found)) is null)
            return VideoStatus.notFound;
        handle = VideoHandle(*found);
        return VideoStatus.success;
    }

    sulfur_video_frame* retainVideoFrame(VideoHandle handle)
    {
        auto playback = find(handle);
        if (playback is null || playback.frame is null)
            return null;
        return sulfur_video_frame_retain(playback.frame) ? playback.frame : null;
    }

    private bool canMutate() { return active && engine.isOwnerThread() && !deliveringEvent; }

    private Playback find(VideoHandle handle)
    {
        if (!engine.isOwnerThread())
            return null;
        auto entry = handle.value in instances;
        return entry is null ? null : *entry;
    }

    private Playback mutablePlayback(VideoHandle handle)
    {
        return canMutate ? find(handle) : null;
    }

    private static VideoState state(Playback playback)
    {
        if (playback.failure != SULFUR_STATUS_SUCCESS)
            return VideoState.failed;
        if (playback.restoredEnd)
            return VideoState.ended;
        switch (sulfur_video_playback_get_state(playback.native))
        {
            case SULFUR_VIDEO_PLAYING: return VideoState.playing;
            case SULFUR_VIDEO_PAUSED: return VideoState.paused;
            case SULFUR_VIDEO_BUFFERING: return VideoState.buffering;
            case SULFUR_VIDEO_ENDED: return VideoState.ended;
            default: return VideoState.stopped;
        }
    }

    private ulong time(Playback playback)
    {
        final switch (playback.description.configuration.timing)
        {
            case VideoTiming.realTime: return sulfur_event_loop_now_nanoseconds(engine.eventLoop());
            case VideoTiming.domain: return playback.domain.elapsedSimulationNanoseconds();
            case VideoTiming.manual: return playback.manualTime;
        }
    }

    private void clearFrame(Playback playback)
    {
        sulfur_video_frame_release(playback.frame);
        playback.frame = null;
        cast(void) engine.requestRender();
    }

    private void present(Playback playback, sulfur_video_frame* frame)
    {
        if (frame is null)
            return;
        clearFrame(playback);
        playback.frame = frame;
    }

    private void notify(Playback playback, VideoEventKind kind, VideoStatus status = VideoStatus.success)
    {
        VideoEvent event;
        event.kind = kind;
        event.handle = playback.handle;
        event.resource = playback.description.resource;
        event.domainIdentifier = playback.domain is null ? 0 : playback.domain.id();
        event.entityIdentifier = playback.description.entity.entityIdentifier;
        event.positionNanoseconds = sulfur_video_playback_position(playback.native);
        event.state = state(playback);
        event.status = status;
        deliveringEvent = true;
        scope (exit) deliveringEvent = false;
        cast(void) engine.emitEvent(&videoEventType, &event);
    }

    private VideoStatus fail(Playback playback, sulfur_status result, bool terminal = false)
    {
        auto status = mapStatus(result);
        if (terminal)
        {
            cast(void) sulfur_video_playback_pause(playback.native);
            playback.failure = result;
        }
        notify(playback, VideoEventKind.failed, status);
        return status;
    }

    private VideoStatus finish(Playback playback, sulfur_status result, VideoState previous, VideoEventKind kind)
    {
        if (result != SULFUR_STATUS_SUCCESS)
            return fail(playback, result);
        if (previous != state(playback))
            notify(playback, kind);
        return VideoStatus.success;
    }

    private VideoStatus update(Playback playback)
    {
        auto previous = state(playback);
        if (previous == VideoState.failed)
            return mapStatus(playback.failure);
        auto configuration = playback.description.configuration;
        if (configuration.pauseWithDomain)
        {
            auto domainState = playback.domain.state();
            if (domainState != DomainLifecycleState.running)
            {
                if (previous == VideoState.playing || previous == VideoState.buffering)
                {
                    playback.pausedByDomain = true;
                    return pauseNative(playback);
                }
                return VideoStatus.success;
            }
            if (playback.pausedByDomain)
            {
                playback.pausedByDomain = false;
                return play(playback.handle);
            }
        }
        if (previous != VideoState.playing && previous != VideoState.buffering)
            return VideoStatus.success;

        sulfur_video_frame* frame;
        auto result = sulfur_video_playback_update(playback.native, time(playback), null, &frame);
        if (result != SULFUR_STATUS_SUCCESS)
        {
            sulfur_video_frame_release(frame);
            return fail(playback, result, true);
        }
        present(playback, frame);
        auto current = state(playback);
        if (current != previous)
        {
            if (current == VideoState.buffering)
                notify(playback, VideoEventKind.buffering);
            else if (current == VideoState.ended)
                notify(playback, VideoEventKind.ended);
            else if (previous == VideoState.buffering && current == VideoState.playing)
            {
                notify(playback, VideoEventKind.buffered);
                if (playback.announcesStart)
                {
                    playback.announcesStart = false;
                    notify(playback, playback.pendingStart);
                }
            }
        }
        return VideoStatus.success;
    }

    private void refreshComponents()
    {
        ulong[EntityReference] current;
        foreach (domain; engine.domains().enumerate())
        {
            foreach (entity; domain.components().queryEntities(["bluelava.video.playback"]))
            {
                VideoComponent component;
                if (domain.components().read(entity.reference, component) != ComponentStatus.success || component.resource.length == 0)
                    continue;
                VideoDescription description = VideoDescription(component.resource, domain.identifier(), entity.reference,
                    VideoConfiguration(component.domainTiming ? VideoTiming.domain : VideoTiming.realTime,
                        component.pauseWithDomain, component.muted, component.speed, component.looping,
                        component.loopStartNanoseconds, component.loopEndNanoseconds), component.persistPlayback,
                    component.presentationTarget);
                auto existing = entity.reference in entityPlaybacks;
                auto playback = existing is null ? null : find(VideoHandle(*existing));
                if (playback !is null && playback.componentDescription == description)
                {
                    current[entity.reference] = playback.handle.value;
                    continue;
                }
                VideoHandle handle;
                if (create(description, handle) == VideoStatus.success)
                {
                    current[entity.reference] = handle.value;
                    instances[handle.value].componentDescription = description;
                    if (component.autoplay)
                        cast(void) play(handle);
                }
            }
        }
        foreach (entity, handle; entityPlaybacks)
        {
            auto kept = entity in current;
            if (kept is null || *kept != handle)
                cast(void) destroy(VideoHandle(handle));
        }
        entityPlaybacks = current;
    }

    string participantIdentifier() const { return sulfurVideoModuleIdentifier; }
    uint persistenceSchemaVersion() const { return 1; }
    PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    string[] applicableScopes() const { return null; }
    string[] restoreDependencies() const { return [coreRelationshipsParticipantId]; }

    PersistenceStatus captureState(ref PersistenceCaptureContext context, out PersistenceEntry[] entries,
        out string error)
    {
        PropertyValue[] saved;
        foreach (playback; instances)
        {
            const description = playback.description;
            if (!description.persistPlayback ||
                (description.domain.length != 0 && !context.permitsDomain(description.domain)) ||
                state(playback) == VideoState.failed)
                continue;
            if (description.entity.isValid())
            {
                Entity entity;
                if (playback.domain.entities().resolve(description.entity, entity) != EntityStatus.success ||
                    !context.permitsEntity(entity))
                    continue;
            }
            const config = description.configuration;
            context.recordRequiredResource(description.resource);
            saved ~= propMap([
                PropertyMapEntry("resource", propString(description.resource)),
                PropertyMapEntry("domain", propString(description.domain)),
                PropertyMapEntry("entity", propUint(description.entity.entityIdentifier)),
                PropertyMapEntry("presentationTarget", propString(description.presentationTarget)),
                PropertyMapEntry("state", propUint(state(playback))),
                PropertyMapEntry("position", propUint(sulfur_video_playback_position(playback.native))),
                PropertyMapEntry("timing", propUint(config.timing)),
                PropertyMapEntry("pauseWithDomain", propBool(config.pauseWithDomain)),
                PropertyMapEntry("muted", propBool(config.muted)),
                PropertyMapEntry("speed", propFloat(config.speed)),
                PropertyMapEntry("looping", propBool(config.looping)),
                PropertyMapEntry("loopStart", propUint(config.loopStartNanoseconds)),
                PropertyMapEntry("loopEnd", propUint(config.loopEndNanoseconds)),
            ]);
        }
        entries = [PersistenceEntry(participantIdentifier(), "playbacks", 1, false, propArray(saved))];
        return PersistenceStatus.success;
    }

    PersistenceStatus captureIncremental(ref PersistenceCaptureContext context, out PersistenceEntry[] entries,
        out string[] deletedKeys, out string error)
    {
        return captureState(context, entries, error);
    }

    PersistenceStatus validateState(ref PersistenceRestoreContext context, const PersistenceEntry[] entries,
        out string error)
    {
        if (entries.length == 1 && entries[0].recordKey == "playbacks" &&
            entries[0].payload.kind == PropertyValueKind.array)
        {
            foreach (item; entries[0].payload.arrayValue)
                if (propMapString(item, "resource").length == 0 ||
                    propMapUint(item, "state", ulong.max) > VideoState.ended ||
                    propMapUint(item, "timing", ulong.max) > VideoTiming.manual)
                {
                    error = "invalid saved Video playback";
                    return PersistenceStatus.corruptedData;
                }
            return PersistenceStatus.success;
        }
        error = "invalid Video persistence entry";
        return PersistenceStatus.corruptedData;
    }

    PersistenceStatus restoreState(ref PersistenceRestoreContext context, const PersistenceEntry[] entries,
        out string error)
    {
        pendingRestore = entries[0].payload.arrayValue;
        hasPendingRestore = true;
        return PersistenceStatus.success;
    }

    PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context, out string error)
    {
        if (!hasPendingRestore)
            return PersistenceStatus.success;
        VideoHandle[] created;
        bool committed;
        scope (exit)
        {
            releasePersistenceResources();
            if (!committed)
                foreach (handle; created)
                    cast(void) destroy(handle);
        }
        foreach (item; pendingRestore)
        {
            VideoDescription description;
            description.resource = propMapString(item, "resource");
            description.domain = propMapString(item, "domain");
            description.persistPlayback = true;
            description.presentationTarget = propMapString(item, "presentationTarget");
            const entityId = propMapUint(item, "entity", 0);
            if (entityId != 0 &&
                !context.resolveEntityReference(PersistentEntityId(description.domain, entityId), description.entity))
            {
                error = "Video playback refers to an entity that was not restored";
                return PersistenceStatus.restoreFailed;
            }
            description.configuration = VideoConfiguration(cast(VideoTiming) propMapUint(item, "timing", 0),
                propMapBool(item, "pauseWithDomain", false), propMapBool(item, "muted", false),
                propMapFloat(item, "speed", 1), propMapBool(item, "looping", false),
                propMapUint(item, "loopStart", 0), propMapUint(item, "loopEnd", 0));
            VideoHandle handle;
            auto status = create(description, handle);
            if (status == VideoStatus.success)
            {
                created ~= handle;
                auto playback = instances[handle.value];
                auto savedState = cast(VideoState) propMapUint(item, "state", 0);
                ulong position = propMapUint(item, "position", 0);
                if (position != 0)
                    status = mapStatus(sulfur_video_playback_seek(playback.native, position));
                if (status == VideoStatus.success && savedState != VideoState.stopped && savedState != VideoState.ended)
                    status = mapStatus(sulfur_video_playback_play(playback.native, time(playback)));
                if (status == VideoStatus.success && savedState == VideoState.paused)
                    status = mapStatus(sulfur_video_playback_pause(playback.native));
                playback.restoredEnd = savedState == VideoState.ended;
            }
            if (status != VideoStatus.success)
            {
                error = "unable to restore Video resource " ~ description.resource;
                return PersistenceStatus.restoreFailed;
            }
        }
        foreach (handle; instances.keys)
        {
            auto playback = instances[handle];
            auto description = playback.description;
            import std.algorithm : canFind;
            if (description.persistPlayback && !created.canFind(playback.handle) &&
                (description.domain.length == 0 || matchesPersistenceRules(
                    context.policy.domainRules, description.domain, true)))
                cast(void) destroy(playback.handle);
        }
        foreach (handle; created)
        {
            auto playback = instances[handle.value];
            if (playback.description.entity.isValid())
            {
                auto entity = playback.description.entity;
                VideoComponent component;
                if (playback.domain.components().read(entity, component) == ComponentStatus.success)
                {
                    playback.componentDescription = VideoDescription(component.resource, playback.domain.identifier(),
                        entity, VideoConfiguration(component.domainTiming ? VideoTiming.domain : VideoTiming.realTime,
                            component.pauseWithDomain, component.muted, component.speed, component.looping,
                            component.loopStartNanoseconds, component.loopEndNanoseconds), component.persistPlayback,
                        component.presentationTarget);
                    entityPlaybacks[entity] = handle.value;
                }
            }
        }
        committed = true;
        return PersistenceStatus.success;
    }

    PersistenceStatus migrateState(uint fromVersion, uint toVersion, ref PersistenceEntry[] entries, out string error)
    {
        return PersistenceStatus.incompatibleVersion;
    }

    void releasePersistenceResources() { pendingRestore = null; hasPendingRestore = false; }

    private sulfur_status updateWakeTimer()
    {
        if (engine.executionMode() != EngineExecutionMode.eventDriven)
            return SULFUR_STATUS_SUCCESS;
        bool pending;
        foreach (playback; instances)
        {
            auto config = playback.description.configuration;
            auto current = state(playback);
            if (config.timing != VideoTiming.manual &&
                (current == VideoState.playing || current == VideoState.buffering))
            {
                pending = true;
                break;
            }
        }
        if (pending && wakeTimer == 0)
            return sulfur_event_loop_every(engine.eventLoop(), 16_666_667, &wake, null, &wakeTimer);
        if (!pending && wakeTimer != 0)
        {
            auto result = sulfur_event_loop_cancel_timer(engine.eventLoop(), wakeTimer);
            if (result == SULFUR_STATUS_SUCCESS)
                wakeTimer = 0;
            return result;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private extern(C) static void wake(void*) {}

    private extern(C) static sulfur_status onUpdate(sulfur_runtime*, const(sulfur_runtime_context)*, void* user)
    {
        try
        {
            auto provider = cast(SulfurVideoModule) user;
            provider.refreshComponents();
            foreach (handle; provider.instances.keys)
            {
                auto playback = provider.find(VideoHandle(handle));
                if (playback is null)
                    continue;
                if (playback.description.entity.isValid())
                {
                    Entity entity;
                    if (playback.domain.entities().resolve(playback.description.entity, entity) != EntityStatus.success)
                    {
                        cast(void) provider.destroy(playback.handle);
                        continue;
                    }
                }
                if (playback.description.configuration.timing != VideoTiming.manual ||
                    playback.description.configuration.pauseWithDomain)
                    cast(void) provider.update(playback);
            }
            return provider.updateWakeTimer();
        }
        catch (Exception)
        {
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }

    private extern(C) static sulfur_event_flow onDomainDestroyed(const(void)* data, void* user)
    {
        try
        {
            auto provider = cast(SulfurVideoModule) user;
            auto event = cast(const(DomainDestroyedEvent)*) data;
            foreach (handle; provider.instances.keys)
            {
                auto playback = provider.instances[handle];
                if (playback.domain !is null && playback.domain.id() == event.domainIdentifier)
                {
                    provider.instances.remove(handle);
                    release(playback);
                }
            }
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

package VideoStatus mapStatus(sulfur_status status)
{
    switch (status)
    {
        case SULFUR_STATUS_SUCCESS: return VideoStatus.success;
        case SULFUR_STATUS_INVALID_ARGUMENT:
        case SULFUR_STATUS_INVALID_RANGE: return VideoStatus.invalidArgument;
        case SULFUR_STATUS_UNSUPPORTED: return VideoStatus.unsupported;
        case SULFUR_STATUS_RESOURCE_BUSY: return VideoStatus.busy;
        default: return VideoStatus.backendFailure;
    }
}
