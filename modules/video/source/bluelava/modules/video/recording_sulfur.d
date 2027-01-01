// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.recording_sulfur;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.modules.graphics.api : GraphicsHandle;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleIdentifier, SulfurGraphicsAccess;
import bluelava.modules.video.api : VideoStatus;
import bluelava.modules.video.recording_api;
import bluelava.modules.video.sulfur_provider : mapStatus;
import bluelava.sulfur.native;
import std.string : indexOf, toStringz;

enum sulfurVideoRecordingModuleIdentifier = "bluelava.video.recording.sulfur";

ModuleDescriptor sulfurVideoRecordingModuleDescriptor(EngineContext engine)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurVideoRecordingModuleIdentifier;
    descriptor.displayName = "Sulfur Video Recording";
    descriptor.description = "Capture completed Graphics frames to video";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.requiredDependencies = [sulfurGraphicsModuleIdentifier];
    descriptor.providedCapabilities = [videoRecordingCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    descriptor.instanceFactory = () => new SulfurRecording(engine);
    return descriptor;
}

private struct Recording
{
    sulfur_video_recording* native;
    sulfur_graphics_video* bridge;
    sulfur_audio_format audio;
    ulong position, duration, frames;
    uint fps;
    bool finalized;
}

private final class SulfurRecording : EngineModule, ModuleLifecycle, VideoRecordingCapability
{
    private EngineContext engine;
    private SulfurGraphicsAccess graphics;
    private Recording[ulong] recordings;
    private ulong next = 1;

    this(EngineContext engine) { this.engine = engine; }

    bool initializeModule()
    {
        graphics = cast(SulfurGraphicsAccess) engine.modules().activeModule(sulfurGraphicsModuleIdentifier);
        return graphics !is null;
    }

    bool startModule() { return true; }
    bool executeModule(ulong deltaNanoseconds) { return true; }
    void shutdownModule() {}
    void destroyModule()
    {
        foreach (ref recording; recordings)
            release(recording);
        recordings = null;
    }

    VideoStatus create(RecordingDescription description, out RecordingHandle handle)
    {
        if (!engine.isOwnerThread() || graphics is null || next == 0 ||
            description.destination.length == 0 || description.destination.indexOf('\0') >= 0 ||
            description.extent.width == 0 || description.extent.height == 0 ||
            description.frameDurationNanoseconds == 0 || description.frameDurationNanoseconds > long.max)
            return VideoStatus.invalidArgument;
        sulfur_video_recording_configuration config;
        sulfur_video_recording_configuration_default(&config);
        config.video.frame.width = description.extent.width;
        config.video.frame.height = description.extent.height;
        config.video.frame.duration_ns = description.frameDurationNanoseconds;
        ulong divisor = 1_000_000_000, remainder = description.frameDurationNanoseconds;
        while (remainder != 0)
        {
            ulong nextRemainder = divisor % remainder;
            divisor = remainder;
            remainder = nextRemainder;
        }
        ulong denominator = description.frameDurationNanoseconds / divisor;
        if (denominator > uint.max)
            return VideoStatus.unsupported;
        config.video.fps_numerator = cast(uint) (1_000_000_000 / divisor);
        config.video.fps_denominator = cast(uint) denominator;
        Recording recording;
        recording.duration = description.frameDurationNanoseconds;
        if (description.framesPerSecond)
        {
            recording.fps = config.video.fps_numerator = description.framesPerSecond;
            config.video.fps_denominator = 1;
        }
        if (description.includeAudio)
        {
            // At 1 fps the muxer can hold a full second of 20 ms Opus packets
            // before the next video timestamp lets it drain the audio queue.
            if (description.frameDurationNanoseconds >= 500_000_000)
                config.queue_packets = 128;
            sulfur_audio_layout stereo;
            auto status = sulfur_audio_layout_get_standard(SULFUR_AUDIO_LAYOUT_STEREO, &stereo);
            if (status != SULFUR_STATUS_SUCCESS)
                return mapStatus(status);
            config.audio.sample_type = SULFUR_AUDIO_SAMPLE_F32;
            config.audio.layout = SULFUR_AUDIO_INTERLEAVED;
            config.audio.sample_rate = 48_000;
            status = sulfur_audio_layout_fill_format(&stereo, &config.audio);
            if (status != SULFUR_STATUS_SUCCESS)
                return mapStatus(status);
            recording.audio = config.audio;
        }
        auto status = sulfur_graphics_video_create(graphics.nativeGraphics(), description.extent.width,
            description.extent.height, &recording.bridge);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_video_recording_create(&config, null, toStringz(description.destination), &recording.native);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            release(recording);
            return mapStatus(status);
        }
        handle.value = next++;
        recordings[handle.value] = recording;
        return VideoStatus.success;
    }

    VideoStatus capture(RecordingHandle handle, GraphicsHandle source)
    {
        auto recording = find(handle);
        if (recording is null)
            return VideoStatus.notFound;
        if (recording.finalized || recording.duration > long.max - recording.position)
            return VideoStatus.invalidArgument;
        auto target = graphics.nativeTarget(source);
        if (target is null)
            return VideoStatus.notFound;
        auto status = sulfur_graphics_target_wait(target);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            auto capture = sulfur_graphics_video_capture_source(recording.bridge, target);
            if (recording.fps)
                recording.duration = (recording.frames + 1) * 1_000_000_000UL / recording.fps - recording.position;
            status = sulfur_video_recording_capture(recording.native, capture, recording.position, recording.duration);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            recording.position += recording.duration;
            ++recording.frames;
        }
        return mapStatus(status);
    }

    VideoStatus submitAudio(RecordingHandle handle, const(float)[] samples)
    {
        auto recording = find(handle);
        if (recording is null)
            return VideoStatus.notFound;
        if (recording.audio.channel_count == 0 || recording.finalized || samples.length == 0 ||
            samples.length % 2 != 0 || samples.length > 1_920)
            return VideoStatus.invalidArgument;
        sulfur_audio_buffer_view buffer;
        buffer.format = recording.audio;
        buffer.frames = samples.length / 2;
        buffer.planes[0] = cast(void*) samples.ptr;
        return mapStatus(sulfur_video_recording_submit_audio(recording.native, &buffer));
    }

    VideoStatus finalize(RecordingHandle handle)
    {
        auto recording = find(handle);
        if (recording is null)
            return VideoStatus.notFound;
        auto status = sulfur_video_recording_finalize(recording.native);
        if (status == SULFUR_STATUS_SUCCESS)
            recording.finalized = true;
        return mapStatus(status);
    }

    VideoStatus destroy(RecordingHandle handle)
    {
        auto recording = find(handle);
        if (recording is null)
            return VideoStatus.notFound;
        release(*recording);
        recordings.remove(handle.value);
        return VideoStatus.success;
    }

    private Recording* find(RecordingHandle handle)
    {
        return engine.isOwnerThread() ? handle.value in recordings : null;
    }

    private static void release(ref Recording recording)
    {
        sulfur_video_recording_destroy(recording.native);
        sulfur_graphics_video_destroy(recording.bridge);
    }
}
