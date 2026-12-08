// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module wardrobe_video;

import bluelava.core.context;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleDescriptor;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.api : UiControlHandle, uiCapability;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleDescriptor;
import bluelava.modules.video.api;
import bluelava.modules.video.presentation_api;
import bluelava.modules.video.presentation_sulfur : sulfurVideoPresentationModuleDescriptor;
import bluelava.modules.video.sulfur_provider : sulfurVideoModuleDescriptor;
import bluelava.modules.window.api : WindowRequest, windowCapability;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleDescriptor;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.conv : to;
import std.getopt : getopt;
import std.stdio : stderr;

private void require(Status)(Status status, string operation)
{
    if (status != Status.init)
        throw new Exception(operation ~ " failed with " ~ to!string(status));
}

int main(string[] args)
{
    try
    {
        uint frames;
        bool pane, muted, ui;
        auto flags = getopt(args, "frames", &frames, "pane", &pane, "ui", &ui, "muted", &muted);
        if (args.length != 3 || flags.helpWanted || (pane && ui))
        {
            stderr.writeln("Usage: wardrobe_video DATABASE RESOURCE [--pane|--ui] [--muted] [--frames N]");
            return flags.helpWanted ? 0 : 2;
        }

        WindowRequest window;
        window.title = "Wardrobe Video";
        window.width = 960;
        window.height = 540;
        EngineConfig config;
        config.mode = EngineExecutionMode.continuous;
        config.frameIntervalNanoseconds = 16_666_667;
        config.tickIntervalNanoseconds = 16_666_667;
        auto engine = EngineContext.create(config);
        if (engine is null)
            throw new Exception("unable to create the engine");
        scope (exit) engine.destroy();
        engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);

        string error;
        auto game = WardrobeResourceProvider.open(args[1], WARDROBE_READ_ONLY, error);
        if (game is null)
            throw new Exception(error);
        if (!engine.resources().add("game", game))
        {
            game.destroy();
            throw new Exception("unable to register the Wardrobe game database");
        }
        foreach (descriptor; [sulfurWindowModuleDescriptor(engine, window), sulfurGraphicsModuleDescriptor(engine),
            sulfurVideoModuleDescriptor(engine), sulfurVideoPresentationModuleDescriptor(engine),
            sulfurInputModuleDescriptor(engine), sulfurUiModuleDescriptor(engine)])
            require(engine.modules().registerDescriptor(descriptor), descriptor.identifier);
        string[] capabilities = [windowCapability, videoPresentationCapability];
        if (ui)
            capabilities ~= uiCapability;
        require(engine.modules().activateCapabilities(capabilities), "activate");

        auto graphics = cast(GraphicsCapability) engine.modules().capabilityProvider(graphicsCapability);
        auto windowExtent = cast(GraphicsWindowExtent) graphics;
        auto video = cast(VideoCapability) engine.modules().capabilityProvider(videoCapability);
        auto presentation = cast(VideoPresentationCapability) engine.modules().capabilityProvider(videoPresentationCapability);
        VideoDescription description;
        description.resource = "game://" ~ args[2];
        description.configuration.muted = muted;
        description.configuration.looping = true;
        VideoHandle playback;
        require(video.create(description, playback), "load " ~ description.resource);
        require(presentation.attach(playback), "attach playback");

        auto bounds = pane ? PaneBounds(32, 32, 480, 270) : PaneBounds(0, 0, window.width, window.height);
        VideoStatus drawStatus;
        GraphicsHandle surface;
        if (ui)
        {
            UiControlHandle control;
            require(presentation.showInUi(playback, UiControlHandle.init, GraphicsExtent(480, 270), control), "UI video");
        }
        else
        {
            surface = graphics.createPane(PaneDescription(bounds, 10), (frame) {
                drawStatus = presentation.draw(playback, frame);
            });
            if (!surface.isValid())
                throw new Exception("unable to create the video pane");
        }
        require(video.play(playback), "play");

        sulfur_runtime_hook hook;
        auto monitor = new ExampleMonitor(engine, frames, pane || ui, graphics, windowExtent, surface, bounds, video, playback);
        require(engine.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &afterFrame, cast(void*) monitor, &hook),
            "register frame monitor");
        scope (exit) cast(void) engine.removeRuntimeHook(hook);
        require(engine.run(), "run");
        require(drawStatus, "draw");
        return 0;
    }
    catch (Exception error)
    {
        stderr.writeln(error.msg);
        return 1;
    }
}

private final class ExampleMonitor
{
    EngineContext engine;
    uint limit;
    bool fixedPane;
    GraphicsCapability graphics;
    GraphicsWindowExtent window;
    GraphicsHandle surface;
    PaneBounds bounds;
    VideoCapability video;
    VideoHandle playback;

    this(EngineContext engine, uint limit, bool fixedPane, GraphicsCapability graphics, GraphicsWindowExtent window,
        GraphicsHandle surface, PaneBounds bounds, VideoCapability video, VideoHandle playback)
    {
        this.engine = engine;
        this.limit = limit;
        this.fixedPane = fixedPane;
        this.graphics = graphics;
        this.window = window;
        this.surface = surface;
        this.bounds = bounds;
        this.video = video;
        this.playback = playback;
    }
}

private extern(C) sulfur_status afterFrame(sulfur_runtime*, const(sulfur_runtime_context)* tick, void* user)
{
    try
    {
        auto monitor = cast(ExampleMonitor) user;
        VideoPlayback state;
        if (monitor.video.inspect(monitor.playback, state) != VideoStatus.success || state.state == VideoState.failed)
        {
            stderr.writeln("Video playback failed: ", state.diagnostic);
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
        GraphicsExtent extent;
        if (!monitor.fixedPane && monitor.window.windowExtent(extent) &&
            (extent.width != monitor.bounds.width || extent.height != monitor.bounds.height))
        {
            monitor.bounds = PaneBounds(0, 0, extent.width, extent.height);
            if (!monitor.graphics.setPaneBounds(monitor.surface, monitor.bounds))
                return SULFUR_STATUS_COMPUTE_FAILED;
        }
        if (monitor.limit != 0 && tick.frame >= monitor.limit)
            return monitor.engine.requestStop();
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}
