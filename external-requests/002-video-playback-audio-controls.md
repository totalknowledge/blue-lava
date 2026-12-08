# 002 Video playback audio controls

Blue Lava can pass an existing `sulfur_audio_context` to `sulfur_video_load_memory_with_options`. Sulfur Video creates and owns a playback stream, synchronizes that stream with frames, and can replace it after a seek, pause or speed change. Sulfur Audio's `sulfur_audio_renderer_set_element_gain_bus` accepts an element owned by an Audio renderer. The video stream has no such element and the generic playback API exposes no routing or gain controls.

Expose playback-owned audio through a public configuration that can join the application's audio renderer and an optional gain bus. Preserve Sulfur's synchronization and stream ownership across playback operations. The game needs persistent per-playback gain and mute controls, group routing, and a public query for whether a loaded resource has an embedded audio track. The query would permit unmuted requests on manual or domain clocks for video-only resources. It would also allow the host to distinguish a video with no audio from one whose audio output is disabled.

## Proposed playback entry points

- `sulfur_video_playback_audio_info` queries whether the source contains embedded audio, including when it was loaded muted.
- `sulfur_video_playback_set_audio_route` selects a compatible Audio renderer and optional gain bus for a playback handle.
- `sulfur_video_playback_set_audio_gain` and `sulfur_video_playback_set_muted` update a playback handle while preserving its synchronization.

Blue Lava's Sulfur Video provider is waiting for these controls. It can already mute at load time, share the application's Audio context and respect the configured output setting. The packaged SDK also predates the public `sulfur_video_playback_backend` query present in the sibling Sulfur checkout. Blue Lava reports the backend when built against a distribution that declares the query.
