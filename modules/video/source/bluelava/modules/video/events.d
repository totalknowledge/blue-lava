// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.events;

import bluelava.modules.video.api : VideoEvent;
import bluelava.sulfur.native : sulfur_event_type;

/// Synchronous event carrying a VideoEvent. The payload is valid during delivery.
immutable sulfur_event_type videoEventType = sulfur_event_type(VideoEvent.sizeof, null, null, null, null);
