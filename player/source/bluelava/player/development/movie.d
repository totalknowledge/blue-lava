// SPDX-License-Identifier: MIT
module bluelava.player.development.movie;

import bluelava.core.context : EngineContext;
import bluelava.modules.graphics.api;
import bluelava.modules.audio.api : audioCapability, GameAudioCapture;
import bluelava.modules.video.recording_api;
import bluelava.modules.video.api : VideoStatus;
import bluelava.player.options : MovieOptions;
import std.conv : to;
import std.file : exists, isDir;
import std.path : dirName;

/// Supplied by the graphical development Player. The tools have a different UI context.
bool function(EngineContext, GraphicsFrame) drawMovieUi;

final class Movie
{
    private EngineContext engine;
    private VideoRecordingCapability recorder;
    private GraphicsCapability graphics;
    private GameFrameCapture canvas;
    private GameAudioCapture mixer;
    private RecordingHandle recording;
    private GraphicsHandle target;
    private bool hasUi;
    private MovieOptions options;
    private uint completed;
    private double previousLimit;
    private bool rendered;
    private string renderError;

    private void draw(GraphicsFrame frame)
    {
        rendered = true;
        try
        {
            bool delegate(GraphicsFrame) ui;
            if (hasUi) ui = (GraphicsFrame layer) => drawMovieUi(engine, layer);
            if (!canvas.drawGameFrame(frame.handle(), ui))
                renderError = "Cannot render the game for recording. Full-window gameplay panes are required.";
        }
        catch (Exception ex) { renderError = ex.msg; }
    }

    bool active() const { return recording.value != 0; }
    bool full() const { return completed == options.count; }
    string progress() const { return completed.to!string ~ " / " ~ options.count.to!string ~ " frames"; }
    string destination() const { return options.destination; }
    ulong nextTime() const { return (completed + 1) * 1_000_000_000UL / options.fps; }

    string start(EngineContext engine, MovieOptions settings)
    {
        if (active()) return "Already recording.";
        if (auto problem = settings.problem()) return problem;
        this.engine = engine;
        options = settings;
        completed = 0;
        import std.path : absolutePath;
        auto path = absolutePath(options.destination);
        options.destination = path;
        if (exists(path)) return "Destination already exists. Choose a new movie file: " ~ path;
        if (!exists(dirName(path)) || !isDir(dirName(path))) return "Missing movie folder: " ~ dirName(path);
        import bluelava.modules.ui.api : uiCapability;
        hasUi = engine.modules().capabilityProvider(uiCapability) !is null;
        graphics = cast(GraphicsCapability)engine.modules().capabilityProvider(graphicsCapability);
        canvas = cast(GameFrameCapture)graphics;
        recorder = cast(VideoRecordingCapability)engine.modules().capabilityProvider(videoRecordingCapability);
        if (graphics is null || !graphics.windowed() || canvas is null || recorder is null || drawMovieUi is null)
            return "Recording needs windowed graphics with game frame capture and a video recording provider.";
        mixer = options.audio ? cast(GameAudioCapture)engine.modules().capabilityProvider(audioCapability) : null;
        if (options.audio && mixer is null) return "Recording audio requires a game audio mixer.";
        auto extent = GraphicsExtent(options.width, options.height);
        rendered = false;
        renderError = null;
        target = graphics.createOffscreenTarget(OffscreenTargetDescription(extent, -1, true), &draw);
        if (!target.isValid()) return "Cannot allocate an offscreen rendering target for the movie.";
        auto status = recorder.create(RecordingDescription(path, extent, 1_000_000_000UL / options.fps,
            options.audio, options.fps), recording);
        if (status != VideoStatus.success)
        {
            graphics.destroy(target);
            return "Cannot create movie " ~ path ~ ". Check write access and encoder support (" ~ status.to!string ~ ").";
        }
        engine.frameRateLimit(previousLimit);
        engine.setFrameRateLimit(0);
        if (mixer !is null) mixer.movieMode(true);
        return null;
    }

    string capture()
    {
        if (renderError.length) return renderError;
        if (!rendered) return "The rendering provider did not supply a movie frame.";
        rendered = false;
        auto status = recorder.capture(recording, target);
        if (status != VideoStatus.success) return "Movie frame capture failed: " ~ status.to!string;
        if (mixer !is null)
        {
            // Difference of cumulative sample counts avoids drift at rates such as 59 Hz.
            ulong remaining = (completed + 1) * 48_000UL / options.fps - completed * 48_000UL / options.fps;
            float[1024] samples;
            while (remaining)
            {
                size_t frames = remaining > 512 ? 512 : cast(size_t)remaining;
                auto block = samples[0 .. 2 * frames];
                if (!mixer.mixMovieBlock(block)) return "Game audio mix failed.";
                status = recorder.submitAudio(recording, block);
                if (status != VideoStatus.success) return "Movie audio encoding failed: " ~ status.to!string;
                remaining -= frames;
            }
        }
        ++completed;
        return null;
    }

    string finish()
    {
        if (!active()) return null;
        engine.setFrameRateLimit(previousLimit);
        if (mixer !is null) mixer.movieMode(false);
        auto status = recorder.finalize(recording);
        recorder.destroy(recording);
        recording = RecordingHandle.init;
        graphics.destroy(target);
        return status == VideoStatus.success ? null :
            "Cannot finalize movie " ~ options.destination ~ ": " ~ status.to!string;
    }
}
