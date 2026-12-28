# Video and cutscenes

| Capability | Module |
| --- | --- |
| `bluelava.video` | `modules/video` |
| `bluelava.video.presentation` | `modules/video` |
| `bluelava.video.recording` | `modules/video` |
| `bluelava.cutscene` | `modules/cutscene` |

Playback, presentation, and recording are separate. A game can play a clip without drawing it, draw it through Graphics or UI, or capture Graphics without playing a file. None of these require a window unless the chosen presentation uses one.

## Playback

Store encoded bytes as a Wardrobe resource, typically `video/webm`. The supported combination is AV1 video and Opus audio in WebM. Sulfur selects hardware decode when it is available and falls back in software. Do not add VP8 or VP9 unless a real application or an already supported container requires them. Another container around those same codecs is preferable to a new codec.

Each create opens an independent playback over cached bytes. Invalidating the resource affects new instances only. Real-time playback with audio follows Sulfur's audio clock. Manual and domain-driven playback require muted input. Keep playback calls on the context owner thread. An entity may hold `bluelava.video.playback`. Persist position only when the component asks for it and the video persistence participant is included.

Audio output settings can force mute. Do not start a second clock to synchronize audio and video.

## Presentation and recording

Presentation publishes a Graphics texture. Consumers must query the handle again after a resolution change and release the previous texture. Recording writes an authorized path from completed Graphics targets and, when enabled, interleaved 48 kHz stereo. Finalize a recording before destroying it if the file should be kept.

## Cutscenes

Cutscenes are game timelines over the existing video, UI, audio, and scene capabilities. Author them as Wardrobe `@cutscene:` records. Do not build a second media runtime inside the cutscene module.
