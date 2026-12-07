# Sulfur request 019 — Open Audio Render host integration

Blue Lava consumes Open Audio Render in `//modules/audio:audio_sulfur` and
`//modules/audio:audio_sulfur_scene`.

- **Voice seek.** Expose a sample-frame seek on `sulfur_audio_sound` that
  updates source position and clears pending resampler state, preserving the
  voice's playing or paused state. The decoder and source have seek APIs, but
  a decoded-resource sound does not expose its source. Blue Lava can reposition
  a decoder-backed stream and clear its queue today.
- **Renderer buses and device servicing.** Expose named or handle-based gain
  buses inside a renderer so multiple scene and gameplay elements can share one
  master output and be controlled together. The current renderer group writes
  separate destination buffers. Also provide a renderer-to-destination service
  operation analogous to `sulfur_audio_mixer_service_stream`, including
  bounded queue fill and recovery from short output writes. Blue Lava can set
  gameplay group gain on the individual elements now.
- **Occurrence listeners.** Expose a scene audio operation accepting an
  occurrence directly as a listener, using the scene's coordinate convention,
  units and evaluated orientation. The bridge accepts a camera pose. A general
  entity occurrence needs a counterpart that also handles parent transforms.
- **Late audio attachment.** Extend the scene document runtime with checked
  attach/detach of an audio renderer for an already-instantiated scene. This is
  also tracked in request 017. Existing documents borrow a renderer acquired
  at instantiation.
