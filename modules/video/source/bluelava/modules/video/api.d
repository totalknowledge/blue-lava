// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.types : Component, Editable, Property;

enum videoCapability = "bluelava.video";

struct VideoHandle
{
    ulong value;
    bool isValid() const { return value != 0; }
}

enum VideoTiming { realTime, domain, manual }
enum VideoState { stopped, playing, paused, buffering, ended, failed }
enum VideoStatus { success, invalidArgument, notFound, unsupported, resourceUnavailable, backendFailure, busy }
enum VideoEventKind { started, paused, resumed, stopped, buffering, buffered, ended, seeked, failed }

struct VideoConfiguration
{
    VideoTiming timing;
    bool pauseWithDomain;
    bool muted;
    double speed = 1.0;
    bool looping;
    ulong loopStartNanoseconds, loopEndNanoseconds;
    float gain = 1.0f;
    string audioGroup = "video";
}

struct VideoDescription
{
    string resource;
    string domain;
    EntityReference entity;
    VideoConfiguration configuration;
    bool persistPlayback;
    string presentationTarget;
}

struct VideoPlayback
{
    VideoDescription description;
    VideoState state;
    ulong positionNanoseconds, durationNanoseconds;
    uint width, height;
    ulong resourceVersion;
    VideoStatus lastStatus;
    string diagnostic, backend;
}

struct VideoEvent
{
    VideoEventKind kind;
    VideoHandle handle;
    string resource;
    ulong domainIdentifier, entityIdentifier;
    ulong positionNanoseconds;
    VideoState state;
    VideoStatus status;
}

/// Calls are serialized on the engine owner thread. Time values are in nanoseconds.
interface VideoCapability
{
    bool resourceAvailable(string resource);
    VideoStatus create(VideoDescription description, out VideoHandle handle);
    VideoStatus destroy(VideoHandle handle);
    VideoStatus play(VideoHandle handle);
    VideoStatus pause(VideoHandle handle);
    VideoStatus resume(VideoHandle handle);
    VideoStatus stop(VideoHandle handle);
    VideoStatus restart(VideoHandle handle);
    VideoStatus seek(VideoHandle handle, ulong positionNanoseconds);
    VideoStatus step(VideoHandle handle);
    VideoStatus advance(VideoHandle handle, ulong deltaNanoseconds);
    VideoStatus setSpeed(VideoHandle handle, double speed);
    VideoStatus setLoop(VideoHandle handle, bool enabled, ulong startNanoseconds, ulong endNanoseconds);
    bool hasAudio(VideoHandle handle);
    VideoStatus setAudioGain(VideoHandle handle, float gain);
    VideoStatus audioGain(VideoHandle handle, out float gain);
    VideoStatus setMuted(VideoHandle handle, bool muted);
    VideoStatus isMuted(VideoHandle handle, out bool muted);
    VideoStatus inspect(VideoHandle handle, out VideoPlayback playback);
    VideoStatus forEntity(EntityReference entity, out VideoHandle handle);
}

@Component("bluelava.video.playback")
struct VideoComponent
{
    @Editable @Property("resource") string resource;
    @Editable @Property("autoplay") bool autoplay;
    @Editable @Property("muted") bool muted;
    @Editable @Property("speed") double speed = 1.0;
    @Editable @Property("looping") bool looping;
    @Editable @Property("loopStartNanoseconds") ulong loopStartNanoseconds;
    @Editable @Property("loopEndNanoseconds") ulong loopEndNanoseconds;
    @Editable @Property("domainTiming") bool domainTiming;
    @Editable @Property("pauseWithDomain") bool pauseWithDomain;
    @Editable @Property("persistPlayback") bool persistPlayback;
    @Editable @Property("presentationTarget") string presentationTarget;
}
