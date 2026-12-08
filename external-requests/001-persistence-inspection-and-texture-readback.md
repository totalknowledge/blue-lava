# 001. Capability state inspection and writable texture readback for persistence

## Missing capabilities

While integrating Blue Lava's capability modules as `PersistenceParticipant`s over Sulfur's public C API (`external/sulfur/include/sulfur/`), the following generic inspection and readback capabilities were not present in the acquired Sulfur SDK:

1. **Graphics — Writable / storage texture readback and metadata (`<sulfur/graphics.h>`)**:
   - Sulfur provides `sulfur_graphics_target_read_rgba8` and `sulfur_graphics_target_read_rgba32f` for render targets, and `sulfur_graphics_texture_update` (RGBA8) for uploading texture data, but no direct readback API (`sulfur_graphics_texture_read_rgba8` / `sulfur_graphics_texture_read_rgba32f`) and no `sulfur_graphics_texture_get_info` for storage/writable textures created via `sulfur_graphics_storage_texture_create`.
   - Impact: `SulfurGraphicsModule` persists readable `sulfur_buffer` contents and surface configuration metadata, while generated writable texture contents require an upstream texture readback API (or explicit rendering into an offscreen target).

2. **UI — Splitter size, tab order, dropdown check state, and collection tree expansion inspection (`<sulfur/ui/*.h>`)**:
   - `sulfur_ui_splitter` provides resize/collapse/restore setters and resize events, but no getters for current split size or collapsed state.
   - `sulfur_ui_tabs` provides `sulfur_ui_tabs_selected` and `sulfur_ui_tabs_count`, but no `sulfur_ui_tabs_at` to inspect user-reordered tab sequences.
   - `sulfur_ui_dropdown` has `set_item_checked` without `is_item_checked`.
   - `sulfur_ui_collection` has no item-order enumeration or checked-item query.

3. **Audio — Streaming decoder position and paused-at-frame start (`<sulfur/audio.h>`, `<sulfur/format/audio/codec.h>`)**:
   - `sulfur_audio_decoder` has `sulfur_audio_decoder_seek` but no `sulfur_audio_decoder_tell` to report exact decoder frame position independently of ring-buffered stream frames.
   - `sulfur_audio_renderer` has no `get_output_gain` or `get_gain_bus_gain` getter (Blue Lava tracks bus gains explicitly in `SulfurAudioModule`).

4. **Scene — Document runtime interactive state snapshot (`<sulfur/format/scene_document.h>`, `<sulfur/scene.h>`)**:
   - `sulfur_scene_instance` has no getters for `set_hidden`, `set_switch`, or `set_collision_enabled`, and `sulfur_scene_document_runtime` has no snapshot/restore API for internal X3D script variables or active route/interpolator state beyond animation clip playback (`sulfur_scene_document_runtime_get_animation`).

## Proposed public APIs

- `sulfur_status sulfur_graphics_texture_get_info(const sulfur_graphics_texture *texture, sulfur_graphics_texture_info *info);`
- `sulfur_status sulfur_graphics_texture_read_rgba8(sulfur_graphics_context *ctx, sulfur_graphics_texture *texture, uint8_t *out_pixels, size_t byte_size);`
- `sulfur_status sulfur_graphics_texture_read_rgba32f(sulfur_graphics_context *ctx, sulfur_graphics_texture *texture, float *out_pixels, size_t float_count);`
- `sulfur_status sulfur_ui_splitter_get_state(const sulfur_ui_splitter *splitter, double *first_size, bool *collapsed);`
- `sulfur_status sulfur_ui_tabs_at(const sulfur_ui_tabs *tabs, size_t index, sulfur_pane **out_pane);`
- `sulfur_status sulfur_audio_decoder_tell(const sulfur_audio_decoder *decoder, uint64_t *out_frame);`

## Blue Lava code waiting for it

- `modules/graphics/source/bluelava/modules/graphics/sulfur_provider.d` (`SulfurGraphicsModule.captureState` / `restoreState`).
- `modules/ui/source/bluelava/modules/ui/manager.d` (`UiInterfaceManager.captureState` / `restoreState`).
- `modules/audio/source/bluelava/modules/audio/sulfur_provider.d` (`SulfurAudioModule.captureState` / `restoreState`).
- `modules/scene/source/bluelava/modules/scene/sulfur_provider.d` (`SulfurSceneModule.captureState` / `restoreState`).
