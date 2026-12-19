// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

#include <sulfur/status.h>
#include <sulfur/event.h>
// MSVC emits diagnostic __pragma statements inside its atomic inline functions.
// ImportC parses the preprocessed header but does not implement that extension.
#if defined(_WIN32) && defined(_MSC_VER)
#define __pragma(...)
#include <stdatomic.h>
#undef __pragma
#endif
#include <sulfur/runtime.h>
#include <sulfur/scheduler_native.h>
#include <sulfur/input.h>
#include <sulfur/window.h>
#include <sulfur/graphics_scene.h>
#include <sulfur/ui.h>
#include <sulfur/format.h>
#include <sulfur/format/asset.h>
#include <sulfur/scene.h>
#include <sulfur/math/transform.h>
#include <sulfur/math/hash.h>
#include <sulfur/format/scene_document.h>
#include <sulfur/execution_policy.h>
#include <sulfur/embed.h>
#include <sulfur/embed/binding.h>
#include <sulfur/embed/runtime.h>
#include <sulfur/embed/sandbox.h>
#include <sulfur/cache.h>
#include <sulfur/compute.h>
#include <sulfur/math.h>
#include <sulfur/physics.h>
#include <sulfur/scene_physics.h>
#include <sulfur/scene_audio.h>
#include <sulfur/format/audio.h>
#include <sulfur/video_playback.h>
#include <sulfur/graphics_video.h>
#include <sulfur/format/video/recording.h>
#if __has_include(<sulfur/webtransport.h>)
#include <sulfur/webtransport.h>
#endif
