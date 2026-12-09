// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.network.events;

import bluelava.modules.network.api : NetworkEvent;
import bluelava.sulfur.native : sulfur_event_type;

immutable sulfur_event_type networkEventType = sulfur_event_type(NetworkEvent.sizeof, null, null, null, null);
