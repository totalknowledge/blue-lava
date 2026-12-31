// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.cutscene.controller;

import bluelava.core.context;
import bluelava.core.component : ComponentStatus;
import bluelava.core.domain_types : DomainDestroyedEvent, domainDestroyedEventType, DomainStepMode;
import bluelava.core.entity : Entity, EntityStatus, EntityOperationOutcome;
import bluelava.core.system : SystemDescriptor, SystemStatus;
import bluelava.core.scripting;
import bluelava.core.scripting_runtime : integerPair, textPair;
import bluelava.modules.audio.api;
import bluelava.modules.cutscene.api;
import bluelava.modules.graphics.api;
import bluelava.modules.input.api;
import bluelava.modules.input.events : InputActionEventPayload, inputActionEventType;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api : gameplayAuthority, SceneAnimationOverride, SceneEntityAssociation, SceneTransformComponent;
import bluelava.modules.shader.api : shaderCapability, ShaderFailure, ShaderStatus;
import bluelava.modules.shader.entity_api : ShaderEntityAssociation;
import bluelava.modules.scene.presentation_api;
import bluelava.modules.ui.api;
import bluelava.modules.video.api;
import bluelava.modules.video.presentation_api;
import std.conv : to;
import std.algorithm : min;

enum cutsceneModuleIdentifier = "bluelava.cutscene.timeline";

/// Synchronous CutsceneEvent. Copy data needed beyond the callback.
immutable sulfur_event_type cutsceneEventType = sulfur_event_type(CutsceneEvent.sizeof, null, null, null, null);

ModuleDescriptor cutsceneModuleDescriptor(EngineContext engine)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = cutsceneModuleIdentifier;
    descriptor.displayName = "Cutscene Timeline";
    descriptor.description = "Coordinate game-defined cinematic sequences";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = [cutsceneCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new CutsceneController(engine);
    return descriptor;
}

private struct RunningCue
{
    ulong end;
    bool complete;
    bool delegate() cleanup;
    bool delegate(bool paused) pause;
    bool delegate() healthy;
    bool delegate(ulong delta) advance;
    bool delegate(float gain) gain;
}

private final class Sequence
{
    CutsceneHandle handle;
    CutsceneRequest request;
    CutsceneDefinition definition;
    CutsceneState state;
    Domain domain;
    size_t segment;
    ulong position, segmentStart, duration, pauseRevision;
    string error, queuedResource;
    bool[string] executed;
    RunningCue[string] cues;
    ScenePresentationHandle[string] sceneDisplays;
    SceneNode[string] cameras;
    bool delegate()[] restore;
}

private enum Navigation { none, skip, pause, resume, next }

private final class CutsceneController : EngineModule, ModuleLifecycle, CutsceneCapability, ScriptBindingProvider, PersistenceParticipant
{
    private EngineContext engine;
    private Sequence[ulong] sequences;
    private Sequence current;
    private ulong nextHandle = 1;
    private bool[string] completed;
    private bool[string][string] executedSignals;
    private sulfur_runtime_hook hook;
    private sulfur_event_timer wakeTimer;
    private sulfur_event_subscription inputSubscription, domainSubscription;
    private bool ready, updating;
    private Navigation navigation;
    private CutsceneRequest nextRequest;
    private string[] chain;
    private PropertyValue pendingRestore;
    private bool hasPendingRestore;
    private ulong configListener;

    this(EngineContext engine) { this.engine = engine; }

    ScriptBindings scriptBindings(const ScriptingConfig)
    {
        return (new CutsceneScript(this)).bindings();
    }

    bool initializeModule()
    {
        if (engine.registerEvent(&inputActionEventType, 0, &onInput, cast(void*) this, &inputSubscription) !=
            SULFUR_STATUS_SUCCESS ||
            engine.registerEvent(&domainDestroyedEventType, 0, &onDomainDestroyed, cast(void*) this,
                &domainSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        configListener = engine.configuration().addChangeListener(&updatePreferences);
        return configListener != 0;
    }

    private void updatePreferences(const string[] changed)
    {
        import std.algorithm.searching : canFind;
        if (current is null || current.cues.length == 0)
            return;
        bool audioChanged = changed.canFind(settingCutsceneGain) || changed.canFind(settingCutsceneMuted);
        bool captionChanged = changed.canFind(settingSubtitlesEnabled) || changed.canFind(settingCaptionsEnabled) ||
            changed.canFind(settingSubtitleLanguage) || changed.canFind(settingSubtitleScale);
        if (!audioChanged && !captionChanged)
            return;
        auto sequence = current;
        foreach (ref cue; sequence.definition.segments[sequence.segment].cues)
        {
            auto running = cue.identifier in sequence.cues;
            if (running is null || running.complete)
                continue;
            if (audioChanged && running.gain !is null && !running.gain(configuredCutsceneGain()))
            {
                fail(sequence, "unable to update audio preferences for cue " ~ cue.identifier);
                return;
            }
            if (captionChanged && cue.kind == CutsceneCueKind.caption)
            {
                if (running.cleanup !is null && !running.cleanup())
                {
                    fail(sequence, "unable to update caption preferences for cue " ~ cue.identifier);
                    return;
                }
                running.cleanup = null;
                if (!beginCaption(sequence, cue, *running))
                {
                    fail(sequence, "unable to update caption preferences for cue " ~ cue.identifier);
                    return;
                }
            }
        }
    }

    bool startModule()
    {
        ready = engine.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, -50, &onPrepare, cast(void*) this, &hook) ==
            SULFUR_STATUS_SUCCESS;
        return ready;
    }

    bool executeModule(ulong deltaNanoseconds) { return true; }
    void shutdownModule()
    {
        ready = false;
        if (wakeTimer != 0)
        {
            cast(void) sulfur_event_loop_cancel_timer(engine.eventLoop(), wakeTimer);
            wakeTimer = 0;
        }
        if (current !is null)
            finish(current, CutsceneState.stopped, CutsceneEventKind.stopped);
    }

    void destroyModule()
    {
        if (configListener != 0)
            engine.configuration().removeChangeListener(configListener);
        if (hook != 0)
            cast(void) engine.removeRuntimeHook(hook);
        if (inputSubscription != 0)
            cast(void) engine.unregisterEvent(inputSubscription);
        if (domainSubscription != 0)
            cast(void) engine.unregisterEvent(domainSubscription);
        sequences = null;
    }

    private T provider(T)(string capability)
    {
        return cast(T) engine.modules().capabilityProvider(capability);
    }

    CutsceneStatus describe(string resource, out CutsceneDefinition definition, out string error)
    {
        string providerName;
        return loadDefinition(resource, definition, providerName, error);
    }

    private CutsceneStatus loadDefinition(string resource, out CutsceneDefinition definition, out string providerName,
        out string error)
    {
        if (!engine.isOwnerThread() || resource.length == 0)
            return CutsceneStatus.invalidOperation;
        ResourceId identifier;
        auto definitions = cast(CutsceneDefinitionProvider) engine.resources().resolve(resource, providerName, identifier);
        if (definitions is null)
        {
            error = "no cutscene definition provider for " ~ resource;
            return CutsceneStatus.notFound;
        }
        if (!definitions.loadCutsceneDefinition(identifier.value, definition, error))
            return CutsceneStatus.notFound;
        return validateCutsceneDefinition(definition, error) ? CutsceneStatus.success : CutsceneStatus.invalidDefinition;
    }

    CutsceneStatus start(CutsceneRequest request, out CutsceneHandle handle, out string error)
    {
        if (!canControl || current !is null || nextHandle == 0)
            return CutsceneStatus.invalidOperation;
        chain = [request.resource];
        return startSequence(request, handle, error);
    }

    private CutsceneStatus startSequence(CutsceneRequest request, out CutsceneHandle handle, out string error,
        bool restoring = false)
    {
        bool previous = updating;
        updating = true;
        scope (exit) updating = previous;
        string providerName;
        auto sequence = new Sequence;
        auto loaded = loadDefinition(request.resource, sequence.definition, providerName, error);
        if (loaded != CutsceneStatus.success)
            return loaded;
        if (restoring && !sequence.definition.persistProgress)
        {
            error = "cutscene does not permit progress restoration";
            return CutsceneStatus.forbidden;
        }
        if (request.domain.length != 0 && !engine.domains().lookup(request.domain, sequence.domain))
        {
            error = "unknown cinematic domain " ~ request.domain;
            return CutsceneStatus.notFound;
        }
        if ((sequence.definition.pauseCinematicDomain && sequence.domain is null) ||
            (sequence.definition.driveManualDomain && (!request.manual || sequence.domain is null ||
                sequence.domain.stepMode() != DomainStepMode.manual)))
        {
            error = "cutscene timing policy requires a compatible cinematic domain";
            return CutsceneStatus.invalidDefinition;
        }
        bool authority = sequence.definition.pausedDomains.length != 0 || sequence.definition.suspendedSystems.length != 0 ||
            sequence.definition.pauseCinematicDomain || sequence.definition.driveManualDomain;
        foreach (segment; sequence.definition.segments)
        {
            sequence.duration += segment.durationNanoseconds;
            foreach (cue; segment.cues)
                authority = authority || cue.authoritative;
        }
        foreach (cue; sequence.definition.completion)
            authority = authority || cue.authoritative;
        if (authority && (!request.allowGameplay || providerName != "game"))
        {
            error = "cutscene is not authorized to change gameplay";
            return CutsceneStatus.forbidden;
        }

        sequence.request = request;
        if (auto executed = request.resource in executedSignals)
            sequence.executed = *executed;
        sequence.handle = CutsceneHandle(nextHandle++);
        sequence.state = CutsceneState.playing;
        handle = sequence.handle;
        sequences[handle.value] = sequence;
        current = sequence;
        if (!restoring && engine.executionMode() == EngineExecutionMode.eventDriven && !request.manual &&
            wakeTimer == 0 && sulfur_event_loop_every(engine.eventLoop(), 16_666_667, &wake, null, &wakeTimer) !=
                SULFUR_STATUS_SUCCESS)
        {
            error = "could not schedule cinematic playback";
            return fail(sequence, error);
        }
        PropertyValue preference;
        if (!restoring && (request.resource in completed) !is null &&
            (sequence.definition.skip == CutsceneSkip.always || sequence.definition.skip == CutsceneSkip.afterCompletion) &&
            engine.configuration().get("bluelava.cutscene.skipPreviouslyCompleted", preference) &&
            preference.kind == PropertyValueKind.boolean && preference.booleanValue)
            return complete(sequence, CutsceneEventKind.skipped);
        if (!enterPolicies(sequence))
        {
            error = sequence.error;
            return fail(sequence, error);
        }
        auto status = restoring ? CutsceneStatus.success : update(sequence, 0);
        if (status == CutsceneStatus.success)
            cast(void) engine.requestRender();
        error = sequence.error;
        return status;
    }

    CutsceneStatus inspect(CutsceneHandle handle, out CutsceneProgress progress)
    {
        auto sequence = find(handle);
        if (sequence is null)
            return CutsceneStatus.notFound;
        progress = CutsceneProgress(sequence.state, sequence.request.resource,
            sequence.definition.segments[sequence.segment].identifier, sequence.position, sequence.duration, sequence.error);
        return CutsceneStatus.success;
    }

    ScenePresentationStatus pickScene(CutsceneHandle handle, string cue, double x, double y,
        out bool found, out ScenePresentationHit hit, out ScenePresentationFailure failure)
    {
        auto sequence = find(handle);
        auto display = sequence is null ? null : cue in sequence.sceneDisplays;
        if (display is null)
        {
            failure.status = ScenePresentationStatus.presentationNotFound;
            return failure.status;
        }
        auto picking = provider!ScenePresentationPicking(scenePresentationCapability);
        if (picking is null)
        {
            failure.status = ScenePresentationStatus.unsupported;
            return failure.status;
        }
        return picking.pick(*display, x, y, found, hit, failure);
    }

    CutsceneStatus queue(CutsceneHandle handle, string resource)
    {
        auto sequence = find(handle);
        if (!ready || sequence is null || sequence !is current || resource.length == 0)
            return CutsceneStatus.invalidOperation;
        sequence.queuedResource = scopedResource(sequence, resource);
        return CutsceneStatus.success;
    }

    CutsceneStatus pause(CutsceneHandle handle) { return setPaused(handle, true); }
    CutsceneStatus resume(CutsceneHandle handle) { return setPaused(handle, false); }

    private CutsceneStatus setPaused(CutsceneHandle handle, bool paused)
    {
        auto sequence = controlled(handle);
        if (sequence is null)
            return CutsceneStatus.invalidOperation;
        auto nextState = paused ? CutsceneState.paused : CutsceneState.playing;
        if (sequence.state == nextState)
            return CutsceneStatus.success;
        if (sequence.definition.pauseCinematicDomain)
        {
            if (paused && sequence.domain.state() == DomainLifecycleState.running)
            {
                if (sequence.domain.pause() != DomainStatus.success)
                    return fail(sequence, "unable to pause the cinematic domain");
                sequence.pauseRevision = sequence.domain.stateRevision();
            }
            if (!paused && !restoreCinematicDomain(sequence))
                return fail(sequence, "unable to resume the cinematic domain");
        }
        foreach (ref cue; sequence.cues)
            if (!cue.complete && cue.pause !is null && !cue.pause(paused))
                return fail(sequence, "could not change cue playback state");
        sequence.state = nextState;
        return CutsceneStatus.success;
    }

    private static bool restoreCinematicDomain(Sequence sequence)
    {
        bool resume = sequence.pauseRevision != 0 && sequence.domain.stateRevision() == sequence.pauseRevision;
        sequence.pauseRevision = 0;
        return !resume || sequence.domain.resume() == DomainStatus.success;
    }

    CutsceneStatus stop(CutsceneHandle handle)
    {
        auto sequence = controlled(handle);
        if (sequence is null)
            return CutsceneStatus.invalidOperation;
        return finish(sequence, CutsceneState.stopped, CutsceneEventKind.stopped);
    }

    CutsceneStatus restart(CutsceneHandle handle)
    {
        auto sequence = find(handle);
        if (!canControl || sequence is null || (current !is null && current !is sequence) ||
            (sequence.domain !is null && sequence.domain.state() == DomainLifecycleState.destroyed))
            return CutsceneStatus.invalidOperation;
        if (!clearCues(sequence) || !restoreCinematicDomain(sequence))
            return fail(sequence, "could not release cinematic cues");
        bool shouldEnter = current is null;
        sequence.segment = 0;
        sequence.segmentStart = 0;
        sequence.position = 0;
        sequence.error = null;
        sequence.queuedResource = null;
        sequence.state = CutsceneState.playing;
        current = sequence;
        nextRequest = CutsceneRequest.init;
        chain = [sequence.request.resource];
        if (shouldEnter && !enterPolicies(sequence))
            return fail(sequence, sequence.error);
        return update(sequence, 0);
    }

    CutsceneStatus skip(CutsceneHandle handle)
    {
        auto sequence = controlled(handle);
        if (sequence is null)
            return CutsceneStatus.invalidOperation;
        final switch (sequence.definition.skip)
        {
            case CutsceneSkip.never: return CutsceneStatus.forbidden;
            case CutsceneSkip.segment: return next(handle);
            case CutsceneSkip.afterPosition:
                if (sequence.position < sequence.definition.skipAfterNanoseconds)
                    return CutsceneStatus.forbidden;
                break;
            case CutsceneSkip.afterCompletion:
                if ((sequence.request.resource in completed) is null)
                    return CutsceneStatus.forbidden;
                break;
            case CutsceneSkip.always: break;
        }
        return complete(sequence, CutsceneEventKind.skipped);
    }

    CutsceneStatus next(CutsceneHandle handle)
    {
        auto sequence = controlled(handle);
        if (sequence is null)
            return CutsceneStatus.invalidOperation;
        if (!sequence.definition.segments[sequence.segment].skippable || sequence.definition.skip == CutsceneSkip.never ||
            (sequence.definition.skip == CutsceneSkip.afterPosition && sequence.position < sequence.definition.skipAfterNanoseconds) ||
            (sequence.definition.skip == CutsceneSkip.afterCompletion && (sequence.request.resource in completed) is null))
            return CutsceneStatus.forbidden;
        auto status = moveToNextSegment(sequence, CutsceneEventKind.skipped);
        return status == CutsceneStatus.success && current is sequence ? update(sequence, 0) : status;
    }

    CutsceneStatus seek(CutsceneHandle handle, ulong position)
    {
        auto sequence = controlled(handle);
        if (sequence is null || !sequence.definition.seekable || position >= sequence.duration)
            return CutsceneStatus.invalidOperation;
        if (!clearCues(sequence))
            return fail(sequence, "could not release cinematic cues");
        sequence.segment = 0;
        sequence.segmentStart = 0;
        while (position - sequence.segmentStart >= sequence.definition.segments[sequence.segment].durationNanoseconds)
            sequence.segmentStart += sequence.definition.segments[sequence.segment++].durationNanoseconds;
        sequence.position = position;
        return reconcile(sequence, position - sequence.segmentStart, true);
    }

    CutsceneStatus advance(CutsceneHandle handle, ulong deltaNanoseconds)
    {
        auto sequence = controlled(handle);
        if (sequence is null || !sequence.request.manual || sequence.state != CutsceneState.playing)
            return CutsceneStatus.invalidOperation;
        return update(sequence, deltaNanoseconds);
    }

    CutsceneStatus destroy(CutsceneHandle handle)
    {
        auto sequence = find(handle);
        if (!canControl || sequence is null)
            return CutsceneStatus.notFound;
        if (sequence is current)
        {
            auto status = stop(handle);
            if (status != CutsceneStatus.success)
                return status;
        }
        sequences.remove(handle.value);
        return CutsceneStatus.success;
    }

    private bool canControl() { return ready && engine.isOwnerThread() && !updating; }

    private Sequence find(CutsceneHandle handle)
    {
        if (!engine.isOwnerThread())
            return null;
        auto found = handle.value in sequences;
        return found is null ? null : *found;
    }

    private Sequence controlled(CutsceneHandle handle)
    {
        auto sequence = find(handle);
        return canControl && sequence is current ? sequence : null;
    }

    private bool enterPolicies(Sequence sequence)
    {
        foreach (identifier; sequence.definition.pausedDomains)
        {
            Domain target;
            if (!engine.domains().lookup(identifier, target))
            {
                sequence.error = "unknown domain " ~ identifier;
                return false;
            }
            if (target.state() != DomainLifecycleState.running)
                continue;
            if (target.pause() != DomainStatus.success)
            {
                sequence.error = "unable to suspend domain " ~ identifier;
                return false;
            }
            auto domain = target;
            ulong revision = domain.stateRevision();
            sequence.restore ~= () => domain.stateRevision() != revision ||
                domain.resume() == DomainStatus.success;
        }
        foreach (identifier; sequence.definition.suspendedSystems)
        {
            if (sequence.domain is null)
            {
                sequence.error = "system suspension requires a cinematic domain reference";
                return false;
            }
            auto systems = sequence.domain.systems();
            SystemDescriptor system;
            if (!systems.lookup(identifier, system))
            {
                sequence.error = "unknown system " ~ identifier;
                return false;
            }
            if (!system.enabled)
                continue;
            if (systems.setEnabled(identifier, false) != SystemStatus.success)
            {
                sequence.error = "unable to suspend system " ~ identifier;
                return false;
            }
            auto systemName = identifier;
            ulong revision = systems.activationRevision(identifier);
            sequence.restore ~= () => systems.activationRevision(systemName) != revision ||
                systems.setEnabled(systemName, true) == SystemStatus.success;
        }
        return enterInputPolicy(sequence);
    }

    private bool enterInputPolicy(Sequence sequence)
    {
        auto definition = sequence.definition;
        if (definition.activeInputContexts.length == 0 && definition.suppressedInputContexts.length == 0)
            return true;
        auto input = provider!InputCapability(inputCapability);
        auto contextState = cast(InputContextStatus) input;
        if (input is null || (definition.suppressedInputContexts.length != 0 && contextState is null))
        {
            sequence.error = "cinematic input policies require Input";
            return false;
        }
        auto owner = sequence.domain is null ? InputOwnerId.init : input.domainOwner(sequence.domain.identifier());
        foreach (identifier; definition.activeInputContexts)
        {
            if (input.isContextActive(identifier, owner))
                continue;
            if (input.activateContext(identifier, owner) != InputStatus.success)
            {
                sequence.error = "unable to activate input context " ~ identifier;
                return false;
            }
            auto context = identifier;
            ulong revision = contextState is null ? 0 : contextState.contextRevision(context, owner);
            sequence.restore ~= () => (contextState !is null && contextState.contextRevision(context, owner) != revision) ||
                !input.isContextActive(context, owner) || input.deactivateContext(context, owner) == InputStatus.success;
        }
        foreach (identifier; definition.suppressedInputContexts)
        {
            if (contextState.isContextSuppressed(identifier, owner))
                continue;
            if (input.suppressContext(identifier, true, owner) != InputStatus.success)
            {
                sequence.error = "unable to suppress input context " ~ identifier;
                return false;
            }
            auto context = identifier;
            ulong revision = contextState.contextRevision(context, owner);
            sequence.restore ~= () => contextState.contextRevision(context, owner) != revision ||
                !contextState.isContextSuppressed(context, owner) ||
                input.suppressContext(context, false, owner) == InputStatus.success;
        }
        return true;
    }

    private CutsceneStatus update(Sequence sequence, ulong delta)
    {
        auto previous = updating;
        updating = true;
        scope (exit) updating = previous;
        do
        {
            auto segment = sequence.definition.segments[sequence.segment];
            ulong available = segment.durationNanoseconds - (sequence.position - sequence.segmentStart);
            ulong increment = min(available, delta);
            if (increment != 0 && sequence.definition.driveManualDomain)
            {
                cast(void) sequence.domain.advanceManual(increment);
                if (sequence.domain.lastStatus() != DomainStatus.success)
                    return fail(sequence, "could not advance the cinematic domain");
            }
            foreach (ref cue; sequence.cues)
                if (!cue.complete && cue.advance !is null && !cue.advance(increment))
                    return fail(sequence, "unable to step cinematic media");
            sequence.position += increment;
            delta -= increment;
            auto status = reconcile(sequence, sequence.position - sequence.segmentStart, false);
            if (status != CutsceneStatus.success)
                return status;
            if (increment != available)
                return CutsceneStatus.success;
            status = moveToNextSegment(sequence, CutsceneEventKind.completed);
            if (status != CutsceneStatus.success || current !is sequence)
                return status;
        }
        while (true);
    }

    private CutsceneStatus reconcile(Sequence sequence, ulong localTime, bool seeking)
    {
        auto segment = sequence.definition.segments[sequence.segment];
        foreach (cue; segment.cues)
        {
            auto running = cue.identifier in sequence.cues;
            if (running !is null)
            {
                if (running.complete)
                    continue;
                if (running.healthy !is null && !running.healthy())
                    return fail(sequence, "cue failed " ~ cue.identifier);
                if (localTime >= running.end)
                {
                    if (running.cleanup !is null && !running.cleanup())
                        return fail(sequence, "unable to release cue " ~ cue.identifier);
                    *running = RunningCue(running.end, true);
                }
                continue;
            }
            ulong start = cue.startNanoseconds;
            bool eligible = true;
            foreach (dependency; cue.after)
            {
                auto earlier = dependency in sequence.cues;
                if (earlier is null || !earlier.complete)
                {
                    eligible = false;
                    break;
                }
                if (earlier.end > start)
                    start = earlier.end;
            }
            if (!eligible || localTime < start)
                continue;
            ulong end = start + cue.durationNanoseconds;
            RunningCue entry;
            entry.end = end;
            entry.complete = localTime >= end;
            if (cue.kind == CutsceneCueKind.signal)
            {
                if (!signal(sequence, cue))
                    return fail(sequence, "unable to publish cue " ~ cue.identifier);
            }
            else if (!entry.complete && !beginCue(sequence, cue, seeking || sequence.request.manual || cue.keys.length ? localTime - start : 0, entry))
            {
                return fail(sequence, "unable to start cue " ~ cue.identifier ~
                    (cue.keys.length ? " (" ~ cue.prefab ~ "/" ~ cue.localId ~ "." ~ cue.target ~
                        " at " ~ localTime.to!string ~ " ns)" : ""));
            }
            sequence.cues[cue.identifier] = entry;
        }
        return CutsceneStatus.success;
    }

    private bool beginCue(Sequence sequence, const(CutsceneCue) cue, ulong offset, ref RunningCue running)
    {
        final switch (cue.kind)
        {
            case CutsceneCueKind.video: return beginVideo(sequence, cue, offset, running);
            case CutsceneCueKind.audio: return beginAudio(sequence, cue, running);
            case CutsceneCueKind.scene: return beginScene(sequence, cue, running);
            case CutsceneCueKind.animation: return beginAnimation(sequence, cue, running);
            case CutsceneCueKind.caption: return beginCaption(sequence, cue, running);
            case CutsceneCueKind.camera: return selectCamera(sequence, cue, running);
            case CutsceneCueKind.shader: return changeShader(sequence, cue, running);
            case CutsceneCueKind.ui: return changeVisibility(cue, running);
            case CutsceneCueKind.prefab: return spawnPrefab(sequence, cue, running);
            case CutsceneCueKind.transform:
                return cue.keys.length ? startTrack(sequence, cue, offset, running)
                    : changeTransform(sequence, cue, running);
            case CutsceneCueKind.signal: return false;
        }
    }

    private static bool surfaceBounds(GraphicsCapability graphics, const CutsceneDefinition definition,
        out PaneBounds bounds)
    {
        bounds = definition.bounds;
        if (!definition.fullWindow || !graphics.windowed())
            return bounds.width != 0;
        auto window = cast(GraphicsWindowExtent) graphics;
        GraphicsExtent extent;
        if (window is null || !window.windowExtent(extent))
            return false;
        bounds = PaneBounds(0, 0, extent.width, extent.height);
        return true;
    }

    private bool selectCamera(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        auto presentation = provider!ScenePresentationCapability(scenePresentationCapability);
        auto display = cue.target in sequence.sceneDisplays;
        auto priorCamera = cue.target in sequence.cameras;
        if (presentation is null || display is null || priorCamera is null)
            return false;
        auto camera = SceneNode(cue.camera);
        auto previous = *priorCamera;
        auto selectedDisplay = *display;
        ScenePresentationFailure failure;
        if (presentation.selectCamera(selectedDisplay, camera, failure) != ScenePresentationStatus.success)
            return false;
        string target = cue.target;
        sequence.cameras[target] = camera;
        running.cleanup = () {
            auto currentCamera = target in sequence.cameras;
            if (currentCamera is null || *currentCamera != camera)
                return true;
            ScenePresentationFailure ignored;
            if (presentation.selectCamera(selectedDisplay, previous, ignored) != ScenePresentationStatus.success)
                return false;
            *currentCamera = previous;
            return true;
        };
        return true;
    }

    private static Entity entityFor(Sequence sequence, ulong id)
    {
        Entity entity;
        if (sequence.domain !is null)
            cast(void) sequence.domain.entities().lookup(id, entity);
        return entity;
    }

    private bool changeShader(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        auto shader = provider!ShaderEntityAssociation(shaderCapability);
        auto entity = entityFor(sequence, cue.entity);
        if (shader is null || entity is null)
            return false;
        auto reference = entity.reference();
        auto parameter = cue.target;
        double[] previous;
        ShaderFailure failure;
        if (shader.parameter(reference, parameter, previous, failure) != ShaderStatus.success ||
            shader.setParameter(reference, parameter, cue.values, failure) != ShaderStatus.success)
            return false;
        if (!cue.retain)
        {
            auto program = shader.entityShader(reference);
            double[] applied;
            if (shader.parameter(reference, parameter, applied, failure) != ShaderStatus.success)
            {
                cast(void) shader.setParameter(reference, parameter, previous, failure);
                return false;
            }
            running.cleanup = () {
                double[] current;
                ShaderFailure ignored;
                if (shader.entityShader(reference) != program ||
                    shader.parameter(reference, parameter, current, ignored) != ShaderStatus.success || current != applied)
                    return true;
                return shader.setParameter(reference, parameter, previous, ignored) == ShaderStatus.success;
            };
        }
        return true;
    }

    private bool changeVisibility(const(CutsceneCue) cue, ref RunningCue running)
    {
        auto ui = provider!UiCapability(uiCapability);
        if (ui is null || (cue.resource != "show" && cue.resource != "hide"))
            return false;
        auto control = ui.findControl(cue.target);
        UiAccessibilityInfo previous;
        bool visible = cue.resource == "show";
        if (ui.getAccessibility(control, previous) != UiStatus.success || ui.setVisible(control, visible) != UiStatus.success)
            return false;
        if (!cue.retain)
            running.cleanup = () {
                UiAccessibilityInfo current;
                return ui.getAccessibility(control, current) != UiStatus.success || current.visible != visible ||
                    ui.setVisible(control, previous.visible) == UiStatus.success;
            };
        return true;
    }

    private bool spawnPrefab(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        if (sequence.domain is null)
            return false;
        PrefabInstantiationResult result;
        if (engine.prefabs().instantiate(sequence.domain, cue.resource, result) != PrefabStatus.success)
            return false;
        if (!cue.retain)
        {
            auto entities = result.entities;
            running.cleanup = () {
                bool success = true;
                foreach_reverse (reference; entities)
                {
                    Entity live;
                    auto manager = sequence.domain.entities();
                    if (manager.resolve(reference, live) != EntityStatus.success)
                        continue;
                    EntityOperationOutcome outcome;
                    success = (manager.destroy(reference, outcome) == EntityStatus.success) && success;
                }
                return success;
            };
        }
        return true;
    }

    private bool startTrack(Sequence sequence, const(CutsceneCue) cue, ulong offset, ref RunningCue running)
    {
        if (sequence.domain is null)
            return false;
        Entity entity;
        foreach (candidate; sequence.domain.entities().enumerate())
        {
            if (candidate.definitionId() != cue.prefab || candidate.localId() != cue.localId)
                continue;
            if (entity !is null)
                return false;
            entity = candidate;
        }
        if (entity is null)
            return false;
        auto reference = entity.reference();
        auto components = sequence.domain.components();
        SceneTransformComponent original;
        if (components.has(reference, "bluelava.physics.body") ||
            components.read(reference, original) != ComponentStatus.success || original.authority != gameplayAuthority)
            return false;

        static foreach (property; transformProperties)
        {
            if (cue.target == property)
            {
                ulong elapsed = offset;
                double last = __traits(getMember, original, property);
                bool apply(double value)
                {
                    // Merge independent tracks without overwriting another property's latest sample.
                    SceneTransformComponent current;
                    if (components.read(reference, current) != ComponentStatus.success ||
                        current.authority != gameplayAuthority)
                        return false;
                    __traits(getMember, current, property) = last = value;
                    return components.set(reference, current) == ComponentStatus.success;
                }
                running.advance = (delta) {
                    elapsed += min(delta, cue.durationNanoseconds - elapsed);
                    return apply(sampleKeys(cue.keys, elapsed));
                };
                if (!cue.retain)
                    running.cleanup = () {
                        SceneTransformComponent latest;
                        return components.read(reference, latest) != ComponentStatus.success ||
                            __traits(getMember, latest, property) != last ||
                            apply(__traits(getMember, original, property));
                    };
                return running.advance(0);
            }
        }
        return false;
    }

    private bool changeTransform(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        auto entity = entityFor(sequence, cue.entity);
        if (entity is null)
            return false;
        auto reference = entity.reference();
        auto components = sequence.domain.components();
        SceneTransformComponent previous;
        if (components.has(reference, "bluelava.physics.body") ||
            components.read(reference, previous) != ComponentStatus.success || previous.authority != gameplayAuthority)
            return false;
        auto values = cue.values;
        auto applied = SceneTransformComponent(gameplayAuthority, values[0], values[1], values[2],
            values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
        if (components.set(reference, applied) != ComponentStatus.success)
            return false;
        if (!cue.retain)
            running.cleanup = () {
                SceneTransformComponent latest;
                return components.read(reference, latest) != ComponentStatus.success || latest != applied ||
                    components.set(reference, previous) == ComponentStatus.success;
            };
        return true;
    }

    private bool beginVideo(Sequence sequence, const(CutsceneCue) cue, ulong offset, ref RunningCue running)
    {
        auto video = provider!VideoCapability(videoCapability);
        if (video is null)
            return false;
        VideoDescription description;
        description.resource = scopedResource(sequence, cue.resource);
        description.domain = sequence.request.domain;
        description.configuration.muted = cue.muted;
        description.configuration.audioGroup = "cutscene";
        description.configuration.timing = sequence.request.manual ? VideoTiming.manual : VideoTiming.realTime;
        VideoHandle handle;
        if (video.create(description, handle) != VideoStatus.success)
            return false;
        bool keep;
        scope (exit) if (!keep) cast(void) video.destroy(handle);
        if (offset != 0 && video.seek(handle, offset) != VideoStatus.success)
            return false;
        auto presentation = provider!VideoPresentationCapability(videoPresentationCapability);
        auto graphics = provider!GraphicsCapability(graphicsCapability);
        GraphicsHandle surface;
        auto definition = sequence.definition;
        VideoStatus drawStatus;
        auto placement = definition.videoPlacement;
        auto cueStart = running.end - cue.durationNanoseconds + sequence.segmentStart;
        auto duration = cue.durationNanoseconds;
        auto fadeIn = cue.fadeInNanoseconds;
        auto fadeOut = cue.fadeOutNanoseconds;
        if (definition.bounds.width != 0 || definition.fullWindow)
        {
            PaneBounds bounds;
            if (presentation is null || graphics is null || !surfaceBounds(graphics, definition, bounds) ||
                presentation.attach(handle) != VideoStatus.success)
                return false;
            GraphicsRenderer render = (frame) {
                auto placed = placement;
                ulong elapsed = sequence.position - cueStart;
                if (fadeIn != 0 && elapsed < fadeIn)
                    placed.opacity *= cast(float) elapsed / fadeIn;
                if (fadeOut != 0 && elapsed < duration && duration - elapsed < fadeOut)
                    placed.opacity *= cast(float) (duration - elapsed) / fadeOut;
                drawStatus = presentation.draw(handle, frame, placed);
            };
            auto pane = PaneDescription(bounds, definition.stackingOrder);
            pane.redrawEveryFrame = true;
            surface = graphics.windowed() ? graphics.createPane(pane, render) :
                graphics.createOffscreenTarget(OffscreenTargetDescription(
                    GraphicsExtent(bounds.width, bounds.height), defaultOffscreenRenderPriority, true), render);
            if (!surface.isValid())
            {
                cast(void) presentation.detach(handle);
                return false;
            }
        }
        if (video.play(handle) != VideoStatus.success ||
            (sequence.state == CutsceneState.paused && video.pause(handle) != VideoStatus.success))
        {
            if (surface.isValid())
            {
                cast(void) graphics.destroy(surface);
                cast(void) presentation.detach(handle);
            }
            return false;
        }
        running.cleanup = () {
            if (surface.isValid())
            {
                cast(void) graphics.destroy(surface);
                cast(void) presentation.detach(handle);
            }
            auto status = video.destroy(handle);
            return status == VideoStatus.success || status == VideoStatus.notFound;
        };
        running.pause = (paused) {
            VideoPlayback state;
            if (video.inspect(handle, state) != VideoStatus.success)
                return false;
            if (state.state == VideoState.ended)
                return true;
            return (paused ? video.pause(handle) : video.resume(handle)) == VideoStatus.success;
        };
        running.healthy = () {
            VideoPlayback state;
            return video.inspect(handle, state) == VideoStatus.success && state.state != VideoState.failed &&
                (drawStatus == VideoStatus.success || drawStatus == VideoStatus.busy);
        };
        auto manual = sequence.request.manual;
        bool followWindow = surface.isValid() && graphics.windowed() && definition.fullWindow;
        PaneBounds previousBounds;
        if (followWindow)
            cast(void) surfaceBounds(graphics, definition, previousBounds);
        if (manual || followWindow)
            running.advance = (delta) {
                if (followWindow)
                {
                    PaneBounds bounds;
                    if (surfaceBounds(graphics, definition, bounds) && bounds != previousBounds)
                    {
                        if (!graphics.setPaneBounds(surface, bounds))
                            return false;
                        previousBounds = bounds;
                    }
                }
                return !manual || video.advance(handle, delta) == VideoStatus.success;
            };
        keep = true;
        return true;
    }

    private bool beginScene(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        auto scene = provider!SceneCapability(sceneCapability);
        if (scene is null || sequence.domain is null)
            return false;
        SceneInstanceHandle instance;
        const bool ownsInstance = cue.entity == 0;
        if (ownsInstance)
        {
            SceneFailure failure;
            if (scene.createInstance(sequence.request.domain, scopedResource(sequence, cue.resource),
                instance, failure) != SceneStatus.success)
                return false;
        }
        else
        {
            auto association = cast(SceneEntityAssociation) scene;
            auto entity = entityFor(sequence, cue.entity);
            if (association is null || entity is null)
                return false;
            instance = association.entityInstance(entity.reference());
            if (!instance.isValid())
                return false;
        }
        bool started;
        scope (exit)
            if (!started && ownsInstance) cast(void) scene.destroyInstance(instance);

        auto presentation = provider!ScenePresentationCapability(scenePresentationCapability);
        auto graphics = provider!GraphicsCapability(graphicsCapability);
        ScenePresentationHandle display;
        ScenePresentationDescription description;
        auto definition = sequence.definition;
        if (definition.bounds.width != 0 || definition.fullWindow)
        {
            PaneBounds bounds;
            if (presentation is null || graphics is null || !surfaceBounds(graphics, definition, bounds))
                return false;
            GraphicsHandle surface;
            ScenePresentationFailure presentationFailure;
            if (cue.target.length != 0)
            {
                uint camera;
                try { camera = to!uint(cue.target); }
                catch (Exception) { return false; }
                description.camera = SceneNode(camera);
            }
            auto pane = PaneDescription(bounds, definition.stackingOrder - 1);
            auto status = graphics.windowed() ?
                presentation.presentInPane(instance, pane, description, display, surface, presentationFailure) :
                presentation.presentOffscreen(instance, OffscreenTargetDescription(GraphicsExtent(
                    bounds.width, bounds.height)), description, display, surface, presentationFailure);
            if (status != ScenePresentationStatus.success)
                return false;
            if (graphics.windowed() && definition.fullWindow)
            {
                auto previousBounds = bounds;
                running.advance = (delta) {
                    PaneBounds currentBounds;
                    if (!surfaceBounds(graphics, definition, currentBounds) || currentBounds == previousBounds)
                        return true;
                    if (!graphics.setPaneBounds(surface, currentBounds))
                        return false;
                    previousBounds = currentBounds;
                    return true;
                };
            }
        }
        string identifier = cue.identifier;
        if (display.isValid())
        {
            sequence.sceneDisplays[identifier] = display;
            sequence.cameras[identifier] = description.camera;
        }
        running.cleanup = () {
            sequence.sceneDisplays.remove(identifier);
            sequence.cameras.remove(identifier);
            if (display.isValid())
                cast(void) presentation.destroyPresentation(display);
            return !ownsInstance || scene.destroyInstance(instance) ||
                sequence.domain.state() == DomainLifecycleState.destroyed;
        };
        started = true;
        return true;
    }

    private bool beginAnimation(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        auto scene = provider!SceneEntityAssociation(sceneCapability);
        Entity entity;
        if (scene is null || sequence.domain is null || !sequence.domain.entities().lookup(cue.entity, entity))
            return false;
        auto reference = entity.reference();
        SceneFailure failure;
        if (cue.retain)
            return scene.playAnimation(reference, cue.target, false, failure) == SceneStatus.success;
        auto temporary = cast(SceneAnimationOverride) scene;
        return temporary !is null && temporary.playTemporaryAnimation(reference, cue.target, false,
            running.cleanup, failure) == SceneStatus.success;
    }

    private bool beginAudio(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        auto audio = provider!AudioCapability(audioCapability);
        if (audio is null || sequence.domain is null || sequence.request.manual)
            return false;
        SoundSourceComponent description;
        description.resource = scopedResource(sequence, cue.resource);
        description.group = cue.target.length != 0 ? cue.target : "cutscene";
        description.gain = configuredCutsceneGain();
        SoundHandle sound;
        if (audio.createSound(sequence.request.domain, description, sound) != AudioStatus.success)
            return false;
        if (audio.play(sound) != AudioStatus.success)
        {
            cast(void) audio.destroySound(sound);
            return false;
        }
        running.cleanup = () {
            auto status = audio.destroySound(sound);
            return status == AudioStatus.success || status == AudioStatus.notFound;
        };
        running.pause = (paused) => (paused ? audio.pause(sound) : audio.resume(sound)) == AudioStatus.success;
        running.gain = (gain) => audio.setGain(sound, gain) == AudioStatus.success;
        return true;
    }

    private float configuredCutsceneGain()
    {
        PropertyValue value;
        if (engine.configuration().get(settingCutsceneMuted, value) &&
            value.kind == PropertyValueKind.boolean && value.booleanValue)
            return 0.0f;
        if (engine.configuration().get(settingCutsceneGain, value) && value.kind == PropertyValueKind.floatingPoint)
            return cast(float) value.floatingValue;
        return 1.0f;
    }

    private bool beginCaption(Sequence sequence, const(CutsceneCue) cue, ref RunningCue running)
    {
        import bluelava.core.configuration : settingCaptionsEnabled, settingSubtitleLanguage,
            settingSubtitleScale, settingSubtitlesEnabled;
        PropertyValue preference;
        bool subtitles = true;
        if ((engine.configuration().get("bluelava.cutscene.subtitles", preference) ||
            engine.configuration().get(settingSubtitlesEnabled, preference)) &&
            preference.kind == PropertyValueKind.boolean)
            subtitles = preference.booleanValue;
        string language = "en";
        if (engine.configuration().get("bluelava.cutscene.language", preference) &&
            preference.kind == PropertyValueKind.string && preference.stringValue.length != 0)
            language = preference.stringValue;
        else if (engine.configuration().get(settingSubtitleLanguage, preference) &&
            preference.kind == PropertyValueKind.string && preference.stringValue.length != 0)
            language = preference.stringValue;
        bool accessibility = (engine.configuration().get("bluelava.cutscene.captions", preference) &&
            preference.kind == PropertyValueKind.boolean && preference.booleanValue) ||
            (engine.configuration().get(settingCaptionsEnabled, preference) &&
            preference.kind == PropertyValueKind.boolean && preference.booleanValue);
        string text;
        int quality = -1;
        foreach (localized; cue.captions)
        {
            if (localized.accessibility ? !accessibility : !subtitles)
                continue;
            int rank = (localized.language == language ? 2 : 0) + (localized.accessibility ? 1 : 0);
            if (rank > quality)
            {
                quality = rank;
                text = localized.speaker.length == 0 ? localized.text : localized.speaker ~ ": " ~ localized.text;
            }
        }
        if (quality < 0)
            return true;
        auto ui = provider!UiCapability(uiCapability);
        if (ui is null)
            return engine.modules().actualExecutionEnvironment() == ModuleExecutionEnvironment.headless ||
                engine.modules().actualExecutionEnvironment() == ModuleExecutionEnvironment.server;
        UiControlHandle parent;
        if (sequence.definition.captionParent.length != 0)
        {
            parent = ui.findControl(sequence.definition.captionParent);
            if (parent.value == 0)
                return false;
        }
        UiControlDescription description;
        description.kind = UiControlKind.label;
        description.text = text;
        if (engine.configuration().get(settingSubtitleScale, preference) &&
            preference.kind == PropertyValueKind.floatingPoint && preference.floatingValue != 1.0)
        {
            UiStyleStateOverride style;
            style.fields = UiStyleField.fontSize;
            style.fontSize *= preference.floatingValue;
            description.hasStyle = true;
            description.style.states = [style];
        }
        UiControlHandle control;
        UiFailure failure;
        if (ui.createControl(parent, description, control, failure) != UiStatus.success)
            return false;
        running.cleanup = () => ui.destroyControl(control);
        return true;
    }

    private static string scopedResource(Sequence sequence, string resource)
    {
        import std.string : indexOf;
        if (resource.indexOf("://") >= 0)
            return resource;
        ptrdiff_t scheme = sequence.request.resource.indexOf("://");
        return scheme < 0 ? resource : sequence.request.resource[0 .. scheme + 3] ~ resource;
    }

    private bool signal(Sequence sequence, const(CutsceneCue) cue)
    {
        if (cue.once && cue.identifier in sequence.executed)
            return true;
        if (cue.once)
        {
            sequence.executed[cue.identifier] = true;
            if (cue.authoritative)
                executedSignals[sequence.request.resource][cue.identifier] = true;
        }
        return emit(sequence, CutsceneEventKind.cue, cue.identifier, cue.target, cue.authoritative);
    }

    private bool emit(Sequence sequence, CutsceneEventKind kind, string cue = null, string signalName = null,
        bool authoritative = false)
    {
        bool previous = updating;
        updating = true;
        scope (exit) updating = previous;
        CutsceneEvent event = CutsceneEvent(kind, sequence.handle, sequence.request.resource,
            sequence.definition.segments[sequence.segment].identifier, cue, signalName, sequence.position, authoritative);
        return engine.emitEvent(&cutsceneEventType, &event) == SULFUR_STATUS_SUCCESS;
    }

    private CutsceneStatus moveToNextSegment(Sequence sequence, CutsceneEventKind kind)
    {
        if (sequence.segment + 1 == sequence.definition.segments.length)
            return complete(sequence, kind);
        if (!clearCues(sequence))
            return fail(sequence, "could not release segment resources");
        sequence.segmentStart += sequence.definition.segments[sequence.segment++].durationNanoseconds;
        sequence.position = sequence.segmentStart;
        return CutsceneStatus.success;
    }

    private CutsceneStatus complete(Sequence sequence, CutsceneEventKind kind)
    {
        if (!clearCues(sequence))
            return fail(sequence, "could not release cinematic cues");
        foreach (cue; sequence.definition.completion)
            if (!signal(sequence, cue))
                return fail(sequence, "unable to publish completion cue " ~ cue.identifier);
        completed[sequence.request.resource] = true;
        auto status = finish(sequence, CutsceneState.completed, kind);
        string resource = sequence.queuedResource.length != 0 ? sequence.queuedResource : sequence.definition.nextCutscene;
        if (status == CutsceneStatus.success && resource.length != 0)
        {
            nextRequest = sequence.request;
            nextRequest.resource = scopedResource(sequence, resource);
            if (sequence.queuedResource.length != 0)
                nextRequest.allowGameplay = false;
            cast(void) engine.requestRender();
        }
        return status;
    }

    private CutsceneStatus fail(Sequence sequence, string error)
    {
        sequence.error = error;
        cast(void) finish(sequence, CutsceneState.failed, CutsceneEventKind.failed);
        return CutsceneStatus.failed;
    }

    private CutsceneStatus finish(Sequence sequence, CutsceneState state, CutsceneEventKind kind)
    {
        bool previous = updating;
        updating = true;
        scope (exit) updating = previous;
        bool restored = clearCues(sequence);
        restored = restoreCinematicDomain(sequence) && restored;
        foreach_reverse (restore; sequence.restore)
            restored = restore() && restored;
        sequence.restore = null;
        current = null;
        navigation = Navigation.none;
        if (wakeTimer != 0)
        {
            restored = (sulfur_event_loop_cancel_timer(engine.eventLoop(), wakeTimer) == SULFUR_STATUS_SUCCESS) && restored;
            wakeTimer = 0;
        }
        if (!restored)
        {
            if (sequence.error.length == 0)
                sequence.error = "could not fully restore cinematic state";
            state = CutsceneState.failed;
            kind = CutsceneEventKind.failed;
        }
        sequence.state = state;
        bool delivered = emit(sequence, kind);
        return restored && delivered ? CutsceneStatus.success : CutsceneStatus.failed;
    }

    private static bool clearCues(Sequence sequence)
    {
        bool success = true;
        foreach_reverse (cue; sequence.definition.segments[sequence.segment].cues)
        {
            auto running = cue.identifier in sequence.cues;
            if (running !is null && running.cleanup !is null)
                success = running.cleanup() && success;
        }
        sequence.cues = null;
        return success;
    }

    string participantIdentifier() const { return cutsceneModuleIdentifier; }
    uint persistenceSchemaVersion() const { return 1; }
    PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.activation; }
    string[] applicableScopes() const { return null; }
    string[] restoreDependencies() const { return [coreRelationshipsParticipantId]; }

    PersistenceStatus captureState(ref PersistenceCaptureContext context, out PersistenceEntry[] entries,
        out string error)
    {
        PropertyValue[] history;
        foreach (resource; completed.keys)
            history ~= propString(resource);
        PropertyMapEntry[] delivered;
        foreach (resource, signals; executedSignals)
        {
            PropertyValue[] cues;
            foreach (cue; signals.keys)
                cues ~= propString(cue);
            delivered ~= PropertyMapEntry(resource, propArray(cues));
        }
        PropertyMapEntry[] payload = [
            PropertyMapEntry("completed", propArray(history)),
            PropertyMapEntry("signals", propMap(delivered)),
        ];
        if (current !is null && current.definition.persistProgress &&
            (current.request.domain.length == 0 || context.permitsDomain(current.request.domain)))
        {
            context.recordRequiredResource(current.request.resource);
            PropertyValue[] executed;
            foreach (cue; current.executed.keys)
                executed ~= propString(cue);
            payload ~= [
                PropertyMapEntry("resource", propString(current.request.resource)),
                PropertyMapEntry("domain", propString(current.request.domain)),
                PropertyMapEntry("manual", propBool(current.request.manual)),
                PropertyMapEntry("paused", propBool(current.state == CutsceneState.paused)),
                PropertyMapEntry("position", propUint(current.position)),
                PropertyMapEntry("executed", propArray(executed)),
            ];
        }
        entries = [PersistenceEntry(participantIdentifier(), "cinematics", 1, false, propMap(payload))];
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
        PropertyValue history;
        if (entries.length != 1 || entries[0].recordKey != "cinematics" ||
            !propMapGet(entries[0].payload, "completed", history) || history.kind != PropertyValueKind.array)
        {
            error = "invalid cinematic persistence entry";
            return PersistenceStatus.corruptedData;
        }
        foreach (entry; history.arrayValue)
            if (entry.kind != PropertyValueKind.string || entry.stringValue.length == 0)
            {
                error = "invalid completed cutscene identifier";
                return PersistenceStatus.corruptedData;
            }
        return PersistenceStatus.success;
    }

    PersistenceStatus restoreState(ref PersistenceRestoreContext context, const PersistenceEntry[] entries,
        out string error)
    {
        pendingRestore = entries[0].payload;
        hasPendingRestore = true;
        return PersistenceStatus.success;
    }

    PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context, out string error)
    {
        if (!hasPendingRestore)
            return PersistenceStatus.success;
        scope (exit) releasePersistenceResources();
        if (current !is null)
        {
            error = "stop the active cutscene before restoring a checkpoint";
            return PersistenceStatus.busy;
        }
        bool[string][string] restoredSignals;
        PropertyValue delivered;
        if (propMapGet(pendingRestore, "signals", delivered) && delivered.kind == PropertyValueKind.map)
            foreach (entry; delivered.mapValue)
                if (entry.value.kind == PropertyValueKind.array)
                    foreach (cue; entry.value.arrayValue)
                        if (cue.kind == PropertyValueKind.string)
                            restoredSignals[entry.key][cue.stringValue] = true;
        string resource = propMapString(pendingRestore, "resource");
        if (resource.length != 0)
        {
            CutsceneRequest request = CutsceneRequest(resource, propMapString(pendingRestore, "domain"),
                propMapBool(pendingRestore, "manual", false));
            CutsceneHandle handle;
            auto status = startSequence(request, handle, error, true);
            if (status == CutsceneStatus.success)
            {
                PropertyValue executed;
                if (propMapGet(pendingRestore, "executed", executed) && executed.kind == PropertyValueKind.array)
                    foreach (item; executed.arrayValue)
                        if (item.kind == PropertyValueKind.string)
                            current.executed[item.stringValue] = true;
                if (propMapBool(pendingRestore, "paused", false))
                    current.state = CutsceneState.paused;
                status = seek(handle, propMapUint(pendingRestore, "position", 0));
            }
            if (status != CutsceneStatus.success)
            {
                if (current !is null)
                    cast(void) stop(handle);
                error = "unable to restore cutscene " ~ resource ~ " " ~ error;
                return PersistenceStatus.restoreFailed;
            }
            chain = [resource];
        }
        PropertyValue history;
        cast(void) propMapGet(pendingRestore, "completed", history);
        executedSignals = restoredSignals;
        completed = null;
        foreach (entry; history.arrayValue)
            completed[entry.stringValue] = true;
        return PersistenceStatus.success;
    }

    PersistenceStatus migrateState(uint fromVersion, uint toVersion, ref PersistenceEntry[] entries, out string error)
    {
        return PersistenceStatus.incompatibleVersion;
    }

    void releasePersistenceResources()
    {
        pendingRestore = PropertyValue.init;
        hasPendingRestore = false;
    }

    private extern(C) static void wake(void*) {}

    private extern(C) static sulfur_status onPrepare(sulfur_runtime*, const(sulfur_runtime_context)* frame, void* user)
    {
        auto controller = cast(CutsceneController) user;
        try
        {
            if (controller.current is null && controller.nextRequest.resource.length != 0)
            {
                auto request = controller.nextRequest;
                controller.nextRequest = CutsceneRequest.init;
                foreach (resource; controller.chain)
                    if (resource == request.resource)
                        return SULFUR_STATUS_INVALID_PROGRAM;
                controller.chain ~= request.resource;
                CutsceneHandle handle;
                string error;
                if (controller.startSequence(request, handle, error) != CutsceneStatus.success)
                    return SULFUR_STATUS_INVALID_PROGRAM;
            }
            auto sequence = controller.current;
            if (sequence is null)
                return SULFUR_STATUS_SUCCESS;
            auto navigation = controller.navigation;
            controller.navigation = Navigation.none;
            final switch (navigation)
            {
                case Navigation.none: break;
                case Navigation.skip: cast(void) controller.skip(sequence.handle); break;
                case Navigation.pause: cast(void) controller.pause(sequence.handle); break;
                case Navigation.resume: cast(void) controller.resume(sequence.handle); break;
                case Navigation.next: cast(void) controller.next(sequence.handle); break;
            }
            if (controller.current is sequence && !sequence.request.manual && sequence.state == CutsceneState.playing)
            {
                if (controller.engine.executionMode() == EngineExecutionMode.eventDriven && controller.wakeTimer == 0)
                {
                    auto result = sulfur_event_loop_every(controller.engine.eventLoop(), 16_666_667, &wake, null,
                        &controller.wakeTimer);
                    if (result != SULFUR_STATUS_SUCCESS)
                        return result;
                }
                cast(void) controller.update(sequence, frame.delta_ns);
            }
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception error)
        {
            if (controller.current !is null)
                cast(void) controller.fail(controller.current, error.msg);
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }

    private extern(C) static sulfur_event_flow onInput(const(void)* payload, void* user)
    {
        try
        {
            auto controller = cast(CutsceneController) user;
            auto input = cast(const(InputActionEventPayload)*) payload;
            auto sequence = controller.current;
            if (sequence is null || !input.pressed)
                return SULFUR_EVENT_CONTINUE;
            if (sequence.domain !is null)
            {
                auto provider = controller.provider!InputCapability(inputCapability);
                if (provider is null || input.owner != provider.domainOwner(sequence.domain.identifier()).value)
                    return SULFUR_EVENT_CONTINUE;
            }
            auto action = input.actionName();
            auto definition = sequence.definition;
            if (action == definition.skipAction)
                controller.navigation = Navigation.skip;
            else if (action == definition.pauseAction && sequence.state == CutsceneState.playing)
                controller.navigation = Navigation.pause;
            else if (action == definition.resumeAction && sequence.state == CutsceneState.paused)
                controller.navigation = Navigation.resume;
            else if (action == definition.nextAction)
                controller.navigation = Navigation.next;
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onDomainDestroyed(const(void)* payload, void* user)
    {
        try
        {
            auto controller = cast(CutsceneController) user;
            auto event = cast(const(DomainDestroyedEvent)*) payload;
            auto sequence = controller.current;
            if (sequence !is null && sequence.domain !is null && sequence.domain.id() == event.domainIdentifier)
                cast(void) controller.finish(sequence, CutsceneState.stopped, CutsceneEventKind.stopped);
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

private final class CutsceneScript
{
    private CutsceneController cutscenes;

    this(CutsceneController cutscenes) { this.cutscenes = cutscenes; }

    ScriptBindings bindings()
    {
        void* self = cast(void*) this;
        ScriptFunction[] functions = [
            ScriptFunction(ScriptApiSurface.cutscene, "cutscene_exists",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(CutsceneScript, "exists", "cutscene_exists"), self),
            ScriptFunction(ScriptApiSurface.cutscene, "cutscene_start",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(CutsceneScript, "start", "cutscene_start"), self),
            ScriptFunction(ScriptApiSurface.cutscene, "cutscene_queue",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(CutsceneScript, "queue", "cutscene_queue"), self),
            ScriptFunction(ScriptApiSurface.cutscene, "cutscene_pick_scene", null,
                &scriptCallTrampoline!(CutsceneScript, "pickScene", "cutscene_pick_scene"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_F64,
                    SULFUR_EMBED_F64], SULFUR_EMBED_MAP)),
        ];
        static foreach (name; ["pause", "resume", "stop", "restart", "skip", "next", "destroy"])
            functions ~= ScriptFunction(ScriptApiSurface.cutscene, "cutscene_" ~ name,
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(CutsceneScript, "command!\"" ~ name ~ "\"", "cutscene_" ~ name), self);
        static foreach (name; ["state", "positionNanoseconds", "durationNanoseconds"])
            functions ~= ScriptFunction(ScriptApiSurface.cutscene, "cutscene_" ~ name,
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(CutsceneScript, "progress!\"" ~ name ~ "\"", "cutscene_" ~ name), self);
        return ScriptBindings(functions, [ScriptEvent(ScriptApiSurface.cutscene, "cutscene_event",
            &cutsceneEventType, &convertCutsceneEvent)]);
    }

    sulfur_status exists(ref ScriptCall call)
    {
        string resource, error;
        CutsceneDefinition definition;
        if (!call.expectArguments(1) || !call.text(0, resource))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cutscenes.describe(resource, definition, error) == CutsceneStatus.success ? 1 : 0);
    }

    sulfur_status start(ref ScriptCall call)
    {
        CutsceneRequest request;
        if (!call.expectArguments(2) || !call.text(0, request.resource) || !call.text(1, request.domain))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        CutsceneHandle handle;
        string error;
        auto status = cutscenes.start(request, handle, error);
        return status == CutsceneStatus.success ? call.returnInteger(cast(long) handle.value) :
            call.failRuntime(error.length != 0 ? error : to!string(status));
    }

    sulfur_status queue(ref ScriptCall call)
    {
        CutsceneHandle handle;
        string resource;
        if (!call.expectArguments(2) || !call.identifier(0, handle.value) || !call.text(1, resource))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return result(call, cutscenes.queue(handle, resource));
    }

    sulfur_status pickScene(ref ScriptCall call)
    {
        CutsceneHandle handle;
        string cue;
        double x, y;
        if (!call.expectArguments(4) || !call.identifier(0, handle.value) || !call.text(1, cue) ||
            !call.floating(2, x) || !call.floating(3, y))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        ScenePresentationHit hit;
        ScenePresentationFailure failure;
        bool found;
        if (cutscenes.pickScene(handle, cue, x, y, found, hit, failure) != ScenePresentationStatus.success)
            return call.failRuntime(failure.describe());
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        static sulfur_embed_pair coordinate(string key, double number)
        {
            sulfur_embed_pair pair;
            pair.key = key.ptr;
            pair.key_size = key.length;
            pair.value.kind = SULFUR_EMBED_F64;
            pair.value.as.f64 = number;
            return pair;
        }
        sulfur_embed_pair[5] fields = [
            integerPair("found", found ? 1 : 0),
            integerPair("entity", hit.entity.entityIdentifier),
            coordinate("x", hit.x), coordinate("y", hit.y), coordinate("z", hit.z),
        ];
        sulfur_embed_value map;
        map.kind = SULFUR_EMBED_MAP;
        map.as.map.items = fields.ptr;
        map.as.map.count = fields.length;
        return sulfur_embed_value_retain(&map, call.result);
    }

    sulfur_status command(string name)(ref ScriptCall call)
    {
        CutsceneHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return result(call, __traits(getMember, cutscenes, name)(handle));
    }

    sulfur_status progress(string field)(ref ScriptCall call)
    {
        CutsceneHandle handle;
        if (!call.expectArguments(1) || !call.identifier(0, handle.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        CutsceneProgress snapshot;
        auto status = cutscenes.inspect(handle, snapshot);
        return status == CutsceneStatus.success ? call.returnInteger(to!long(__traits(getMember, snapshot, field))) :
            result(call, status);
    }

    private static sulfur_status result(ref ScriptCall call, CutsceneStatus status)
    {
        return status == CutsceneStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }
}

private extern(C) sulfur_status convertCutsceneEvent(const(void)* payload, void*, sulfur_embed_value* argument) nothrow
{
    if (payload is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    auto event = cast(const(CutsceneEvent)*) payload;
    sulfur_embed_pair[8] fields = [
        integerPair("kind", event.kind),
        integerPair("handle", event.handle.value),
        textPair("resource", event.resource),
        textPair("segment", event.segment),
        textPair("cue", event.cue),
        textPair("signal", event.signal),
        integerPair("position", event.positionNanoseconds),
        integerPair("authoritative", event.authoritative ? 1 : 0),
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
