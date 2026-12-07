// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.events;

import bluelava.modules.physics.api;
import bluelava.sulfur.native;

immutable sulfur_event_type physicsCollisionEventType = sulfur_event_type(PhysicsEvent.sizeof, null, null, null, null);
immutable sulfur_event_type physicsContactEventType = sulfur_event_type(PhysicsEvent.sizeof, null, null, null, null);
immutable sulfur_event_type physicsTriggerEventType = sulfur_event_type(PhysicsEvent.sizeof, null, null, null, null);
