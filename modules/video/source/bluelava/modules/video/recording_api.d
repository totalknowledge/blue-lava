// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.recording_api;

import bluelava.modules.graphics.api : GraphicsExtent, GraphicsHandle;
import bluelava.modules.video.api : VideoStatus;

enum videoRecordingCapability = "bluelava.video.recording";

struct RecordingHandle
{
    ulong value;
}

struct RecordingDescription
{
    string destination;
    GraphicsExtent extent;
    ulong frameDurationNanoseconds = 16_666_667;
    bool includeAudio;
    /// Exact integer rate when the duration is a rounded number of nanoseconds.
    uint framesPerSecond;
}

/// Applications own destination authorization and submit completed frames on the engine owner thread.
interface VideoRecordingCapability
{
    VideoStatus create(RecordingDescription description, out RecordingHandle recording);
    VideoStatus capture(RecordingHandle recording, GraphicsHandle target);
    /// Stereo interleaved float samples from a 48 kHz recording source. Up to 960 frames per call.
    VideoStatus submitAudio(RecordingHandle recording, const(float)[] samples);
    VideoStatus finalize(RecordingHandle recording);
    VideoStatus destroy(RecordingHandle recording);
}
