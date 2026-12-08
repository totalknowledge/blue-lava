// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.integration_test;

import bluelava.core.context;
import bluelava.core.domain_types : DomainStepMode;
import bluelava.modules.cutscene.api;
import bluelava.modules.cutscene.controller : cutsceneEventType, cutsceneModuleDescriptor;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.modules.input.api;
import bluelava.modules.input.engine : InputActionEngine;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
import bluelava.modules.video.api;
import bluelava.modules.video.events : videoEventType;
import bluelava.modules.video.presentation_api;
import bluelava.modules.video.presentation_sulfur : sulfurVideoPresentationModuleDescriptor;
import bluelava.modules.video.recording_api;
import bluelava.modules.video.recording_sulfur : sulfurVideoRecordingModuleDescriptor;
import bluelava.modules.video.sulfur_provider : sulfurVideoModuleDescriptor;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY, WARDROBE_READ_WRITE;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.file : read;
import std.path : buildPath;
import std.process : environment;
import std.conv : to;

private void check(Status)(Status actual, Status expected = Status.init, size_t line = __LINE__)
{
    if (actual != expected)
        throw new Exception("line " ~ to!string(line) ~ ": " ~ to!string(actual) ~ " (expected " ~ to!string(expected) ~ ")");
}

private struct Trace
{
    size_t starts, failures, seeks, cueCount, skips;
}

extern(C) private sulfur_event_flow videoEvent(const(void)* payload, void* user)
{
    auto trace = cast(Trace*) user;
    auto event = cast(const(VideoEvent)*) payload;
    if (event.kind == VideoEventKind.started)
        ++trace.starts;
    if (event.kind == VideoEventKind.failed)
        ++trace.failures;
    if (event.kind == VideoEventKind.seeked)
        ++trace.seeks;
    return SULFUR_EVENT_CONTINUE;
}

extern(C) private sulfur_event_flow cutsceneEvent(const(void)* payload, void* user)
{
    auto trace = cast(Trace*) user;
    auto event = cast(const(CutsceneEvent)*) payload;
    if (event.kind == CutsceneEventKind.cue)
        ++trace.cueCount;
    if (event.kind == CutsceneEventKind.skipped)
        ++trace.skips;
    return SULFUR_EVENT_CONTINUE;
}

unittest
{
    EngineConfig config;
    config.render_on_demand = true;
    auto engine = EngineContext.create(config);
    if (engine is null)
        throw new Exception("engine");
    scope (exit) engine.destroy();
    engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    foreach (descriptor; [sulfurGraphicsModuleDescriptor(engine), sulfurVideoModuleDescriptor(engine),
        sulfurVideoPresentationModuleDescriptor(engine), sulfurVideoRecordingModuleDescriptor(engine),
        sulfurSceneModuleDescriptor(engine), sulfurScenePresentationModuleDescriptor(engine), cutsceneModuleDescriptor(engine)])
        check(engine.modules().registerDescriptor(descriptor));
    check(engine.initialize());
    check(engine.modules().activateCapabilities([
        videoPresentationCapability, videoRecordingCapability, cutsceneCapability, "bluelava.scene.presentation",
    ]));

    auto record = cast(VideoRecordingCapability) engine.modules().capabilityProvider(videoRecordingCapability);
    auto video = cast(VideoCapability) engine.modules().capabilityProvider(videoCapability);
    auto presentation = cast(VideoPresentationCapability) engine.modules().capabilityProvider(videoPresentationCapability);
    auto cutscenes = cast(CutsceneCapability) engine.modules().capabilityProvider(cutsceneCapability);
    auto graphicsModule = engine.modules().capabilityProvider(graphicsCapability);
    auto graphics = cast(GraphicsCapability) graphicsModule;
    auto nativeGraphics = cast(SulfurGraphicsAccess) graphicsModule;

    auto extent = GraphicsExtent(32, 24);
    auto output = graphics.createOffscreenTarget(OffscreenTargetDescription(extent),
        (frame) => check(sulfur_graphics_fill_rect((cast(SulfurGraphicsFrame) frame).nativeTarget(),
            0, 0, extent.width, extent.height, sulfur_graphics_color(0.9, 0.1, 0.05, 1))));

    if (!output.isValid())
        throw new Exception("offscreen target");
    check(engine.tick());
    ubyte[32 * 24 * 4] sourcePixels;
    auto sourceTarget = nativeGraphics.nativeTarget(output);
    check(sulfur_graphics_target_wait(sourceTarget));
    check(sulfur_graphics_target_read_rgba8(sourceTarget, sourcePixels.ptr, sourcePixels.length));
    if (sourcePixels[0] < 150)
        throw new Exception("unexpected capture source pixel " ~ to!string(sourcePixels[0 .. 4]));
    auto location = buildPath(environment["TEST_TMPDIR"], "test-capture.webm");
    RecordingHandle recording;
    check(record.create(RecordingDescription(location, extent, 20_000_000, true), recording));
    float[1920] silence = 0;
    foreach (index; 0 .. 8)
    {
        check(record.capture(recording, output));
        check(record.submitAudio(recording, silence[]));
    }
    check(record.finalize(recording));
    check(record.destroy(recording));

    auto database = buildPath(environment["TEST_TMPDIR"], "test-game");
    string error;
    auto store = WardrobeResourceProvider.open(database, WARDROBE_READ_WRITE, error);
    if (store is null)
        throw new Exception(error);
    scope (exit) if (store !is null) store.destroy();
    ResourceMetadata metadata;
    metadata.typeName = "video";
    metadata.mediaType = "video/webm";
    if (!store.upsertResource(ResourceId("clip"), cast(ubyte[]) read(location), metadata, error))
        throw new Exception(error);

    ResourceMetadata sceneMetadata;
    sceneMetadata.typeName = "scene";
    sceneMetadata.mediaType = "model/x3d+xml";
    immutable sceneSource = `<X3D profile="Immersive" version="4.0"><Scene>
<Viewpoint position="0 0 5"/><Shape><Appearance><Material diffuseColor="0 0.8 0.1"/></Appearance>
<Box/></Shape></Scene></X3D>`;
    if (!store.upsertResource(ResourceId("scene.x3d"), cast(const(ubyte)[]) sceneSource, sceneMetadata, error))
        throw new Exception(error);

    CutsceneDefinition persistentDefinition;
    persistentDefinition.identifier = "review";
    persistentDefinition.seekable = true;
    persistentDefinition.persistProgress = true;
    persistentDefinition.skipAction = "skip-cinematic";
    persistentDefinition.segments = [CutsceneSegment("video", 140_000_000, true, [
        CutsceneCue("review-video", CutsceneCueKind.video, 0, 140_000_000, null, "@resource:clip", null, 0, true),
    ])];
    if (!store.upsertCutsceneDefinition(persistentDefinition, error))
        throw new Exception(error);

    CutsceneDefinition definition;
    definition.identifier = "intro";
    definition.pausedDomains = ["gameplay"];
    definition.bounds = PaneBounds(0, 0, extent.width, extent.height);
    definition.segments = [CutsceneSegment("first", 140_000_000, true, [
        CutsceneCue("scene", CutsceneCueKind.scene, 0, 140_000_000, null, "@resource:scene.x3d"),
        CutsceneCue("first-video", CutsceneCueKind.video, 0, 140_000_000, null, "@resource:clip", null, 0, true),
        CutsceneCue("checkpoint", CutsceneCueKind.signal, 20_000_000, 0, null, null, "checkpoint", 0, false, true, true),
    ])];
    definition.completion = [CutsceneCue("finish", CutsceneCueKind.signal, 0, 0, null, null, "finish", 0,
        false, true, true)];
    if (!store.upsertCutsceneDefinition(definition, error))
        throw new Exception(error);
    auto failingDefinition = definition;
    failingDefinition.identifier = "broken";
    failingDefinition.segments = definition.segments.dup;
    failingDefinition.segments[0].cues = definition.segments[0].cues.dup;
    failingDefinition.segments[0].cues[1].resource = "@resource:missing";
    if (!store.upsertCutsceneDefinition(failingDefinition, error))
        throw new Exception(error);
    GameManifest manifest;
    manifest.identifier = "video-demo";
    manifest.title = "Video Demo";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    manifest.requiredCapabilities = [cutsceneCapability, videoCapability, videoPresentationCapability,
        "bluelava.scene.presentation"];
    DomainConfig startupDomain;
    startupDomain.identifier = "gameplay";
    startupDomain.name = "Gameplay";
    startupDomain.description = "Startup cinematic gameplay domain";
    manifest.startupDomains = [startupDomain];
    manifest.startupCutscene = StartupCutscene("game://@cutscene:intro", "gameplay", true);
    if (!store.upsertManifest(manifest, error))
        throw new Exception(error);
    store.destroy();
    store = null;
    auto game = WardrobeResourceProvider.open(database, WARDROBE_READ_ONLY, error);
    if (game is null)
        throw new Exception(error);
    if (!engine.resources().add("game", game))
        throw new Exception("game resource provider");

    auto videoParticipant = cast(PersistenceParticipant) engine.modules().capabilityProvider(videoCapability);
    auto cutsceneParticipant = cast(PersistenceParticipant) engine.modules().capabilityProvider(cutsceneCapability);
    PersistenceCaptureContext capture;
    capture.policy.includeDomains = true;
    PersistenceRestoreContext restore;
    restore.engine = engine;

    Trace trace;
    sulfur_event_subscription videoSubscription, cutsceneSubscription;
    check(engine.registerEvent(&videoEventType, 0, &videoEvent, &trace, &videoSubscription));
    check(engine.registerEvent(&cutsceneEventType, 0, &cutsceneEvent, &trace, &cutsceneSubscription));
    scope (exit)
    {
        check(engine.unregisterEvent(cutsceneSubscription));
        check(engine.unregisterEvent(videoSubscription));
    }

    VideoDescription description;
    description.resource = "game://@resource:clip";
    description.configuration.timing = VideoTiming.manual;
    description.configuration.muted = true;
    VideoHandle first, second;
    check(video.create(description, first));
    check(video.create(description, second));
    PropertyValue videoGain;
    videoGain.kind = PropertyValueKind.floatingPoint;
    videoGain.floatingValue = 0.5;
    assert(engine.configuration().setUserPreference(settingVideoGain, videoGain).ok());
    check(video.setAudioGain(first, 0.5f));
    float effectiveGain;
    check(video.audioGain(first, effectiveGain));
    assert(effectiveGain == 0.25f);
    check(video.audioGain(second, effectiveGain));
    assert(effectiveGain == 0.5f);
    bool muted;
    check(video.isMuted(first, muted));
    assert(muted);
    assert(engine.configuration().restoreDefault(settingVideoGain).ok());
    check(video.setAudioGain(first, 1.0f));
    check(video.play(first));
    check(video.advance(first, 40_000_000));
    VideoPlayback firstState, secondState;
    check(video.inspect(first, firstState));
    check(video.inspect(second, secondState));
    if (firstState.positionNanoseconds == 0 || secondState.positionNanoseconds != 0 ||
        firstState.durationNanoseconds != 160_000_000 || firstState.resourceVersion != secondState.resourceVersion ||
        trace.starts != 1)
        throw new Exception("independent playback state and resource version");
    check(video.seek(first, 40_000_000));
    check(video.advance(first, 20_000_000));
    if (trace.starts != 1)
        throw new Exception("seeking during playback repeated the started event");
    check(video.pause(first));
    check(video.seek(first, 20_000_000));
    check(video.seek(first, 1_000_000_000), VideoStatus.invalidArgument);
    if (trace.seeks != 2 || trace.failures != 1)
        throw new Exception("successful and failed seeks");
    check(video.step(second));
    check(presentation.attach(second));
    VideoStatus drawStatus;
    auto display = graphics.createOffscreenTarget(OffscreenTargetDescription(extent),
        (frame) { drawStatus = presentation.draw(second, frame); });
    if (!display.isValid())
        throw new Exception("display target");
    check(engine.tick());
    check(drawStatus);
    GraphicsTextureHandle texture, nextTexture;
    check(presentation.texture(second, texture));
    if (texture.value == 0)
        throw new Exception("video texture");
    check(video.step(second));
    check(graphics.invalidate(display) ? VideoStatus.success : VideoStatus.backendFailure);
    check(engine.tick());
    check(presentation.texture(second, nextTexture));
    if (texture != nextTexture)
        throw new Exception("frame replaced a compatible texture");
    ubyte[32 * 24 * 4] pixels;
    auto target = nativeGraphics.nativeTarget(display);
    check(sulfur_graphics_target_wait(target));
    check(sulfur_graphics_target_read_rgba8(target, pixels.ptr, pixels.length));
    if (pixels[0] < 150 || pixels[1] > 85 || pixels[2] > 85)
        throw new Exception("unexpected rendered video pixel " ~ to!string(pixels[0 .. 4]));
    check(video.setLoop(first, true, 20_000_000, 100_000_000));
    check(video.resume(first));
    check(video.advance(first, 110_000_000));
    check(video.inspect(first, firstState));
    if (firstState.positionNanoseconds >= 100_000_000)
        throw new Exception("video did not loop");

    description.persistPlayback = true;
    VideoHandle saved;
    check(video.create(description, saved));
    check(video.seek(saved, 40_000_000));
    check(video.play(saved));
    check(video.pause(saved));
    PersistenceEntry[] videoCheckpoint;
    check(videoParticipant.captureState(capture, videoCheckpoint, error));
    check(video.destroy(saved));
    check(videoParticipant.validateState(restore, videoCheckpoint, error));
    check(videoParticipant.restoreState(restore, videoCheckpoint, error));
    check(videoParticipant.reconstructTransient(restore, error));
    PersistenceEntry[] reconstructed;
    check(videoParticipant.captureState(capture, reconstructed, error));
    if (reconstructed.length != 1 || reconstructed[0].payload.arrayValue.length != 1 ||
        propMapUint(reconstructed[0].payload.arrayValue[0], "position", 0) != 40_000_000 ||
        propMapUint(reconstructed[0].payload.arrayValue[0], "state", 0) != VideoState.paused)
        throw new Exception("Video checkpoint did not reconstruct a paused native instance");

    DomainConfig domainConfig;
    domainConfig.identifier = "gameplay";
    domainConfig.name = "Gameplay";
    domainConfig.description = "Manual gameplay test domain";
    domainConfig.stepMode = DomainStepMode.manual;
    Domain domain;
    check(engine.domains().create(domainConfig, domain));
    check(domain.start());
    CutsceneRequest request = CutsceneRequest("game://@cutscene:intro", "gameplay", true, true);
    CutsceneHandle cinematic;
    auto missing = request;
    missing.resource = "game://@cutscene:broken";
    check(cutscenes.start(missing, cinematic, error), CutsceneStatus.failed);
    check(domain.state(), DomainLifecycleState.running);
    check(cutscenes.destroy(cinematic));
    check(cutscenes.start(request, cinematic, error));
    check(domain.state(), DomainLifecycleState.paused);
    check(cutscenes.advance(cinematic, 45_000_000));
    check(cutscenes.restart(cinematic));
    check(cutscenes.advance(cinematic, 45_000_000));
    check(cutscenes.skip(cinematic));
    if (trace.cueCount != 2 || trace.skips != 1)
        throw new Exception("cinematic cues were replayed or completion did not run");
    check(domain.state(), DomainLifecycleState.running);
    check(cutscenes.restart(cinematic));
    check(cutscenes.stop(cinematic));
    check(domain.state(), DomainLifecycleState.running);
    check(cutscenes.destroy(cinematic));
    check(cutscenes.start(request, cinematic, error));
    check(cutscenes.skip(cinematic));
    if (trace.cueCount != 2)
        throw new Exception("authoritative completion replayed in another playback");
    check(cutscenes.destroy(cinematic));

    check(cutscenes.start(CutsceneRequest("game://@cutscene:review", "gameplay", true), cinematic, error));
    check(cutscenes.advance(cinematic, 60_000_000));
    check(cutscenes.pause(cinematic));
    PersistenceEntry[] checkpoint;
    check(cutsceneParticipant.captureState(capture, checkpoint, error));
    check(cutscenes.destroy(cinematic));
    check(cutsceneParticipant.validateState(restore, checkpoint, error));
    check(cutsceneParticipant.restoreState(restore, checkpoint, error));
    check(cutsceneParticipant.reconstructTransient(restore, error));
    check(cutsceneParticipant.captureState(capture, reconstructed, error));
    if (propMapUint(reconstructed[0].payload, "position", 0) != 60_000_000 ||
        !propMapBool(reconstructed[0].payload, "paused", false))
        throw new Exception("cutscene checkpoint did not reconstruct paused playback");

    auto restoredCinematic = CutsceneHandle(cinematic.value + 1);
    check(cutscenes.destroy(restoredCinematic));
    auto input = new InputActionEngine(engine);
    InputFailure inputFailure;
    InputActionDefinition skipAction;
    skipAction.identifier = "skip-cinematic";
    skipAction.globalAction = true;
    check(input.registerAction(skipAction, inputFailure));
    check(cutscenes.start(CutsceneRequest("game://@cutscene:review", null, true), cinematic, error));
    check(input.triggerAction("skip-cinematic", InputActionValue.makeDigital(true)));
    check(engine.tick());
    CutsceneProgress skipped;
    check(cutscenes.inspect(cinematic, skipped));
    check(skipped.state, CutsceneState.completed);


}
