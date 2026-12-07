// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.audio.events;

import bluelava.modules.audio.api;
import bluelava.sulfur.native;

immutable sulfur_event_type audioPlaybackEventType =
    sulfur_event_type(PlaybackEvent.sizeof, null, null, null, null);
