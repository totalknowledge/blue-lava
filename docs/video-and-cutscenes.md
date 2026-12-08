# Video and cutscenes

Request `bluelava.video` for playback, `bluelava.video.presentation` to present frames through Graphics, `bluelava.cutscene` to run timelines, and `bluelava.video.recording` to capture Graphics output. Both Players register these providers. Activate `bluelava.scene.presentation`, `bluelava.input`, `bluelava.ui`, or `bluelava.audio` when content uses those capabilities.

## Video resources and playback

Store the encoded bytes in `@resource:<id>` as native Wardrobe binary, with media type `video/webm`. Sulfur loads the resource through its generic Video API and selects its backend. The supported content is AV1 in WebM, optionally with Opus. A reference such as `game://@resource:intro-film` resolves through the context's resource providers and cache. Each create operation opens an independent playback instance over the cached bytes. Resource invalidation affects new instances. Existing instances retain their loaded content.

Use `VideoCapability.inspect` for position, duration, decoded dimensions when available, resource revision, and playback state. Real-time playback with audio uses Sulfur's audio clock. Manual and domain playback require muted input. Manual playback advances with an explicit delta or by stepping a frame. A domain can also govern whether an associated real-time playback pauses. Audio output settings `bluelava.audio.<domain>.output` and `bluelava.audio.output` can force mute. Keep all playback operations on the context owner thread.

Subscribe to the Sulfur Event payload declared by `videoEventType`. Started and resumed events follow successful entry into playing. The buffering event precedes that transition. Seek completion follows successful seeking. Native operation errors are reflected in return statuses and in failure events for existing playback handles.

An entity can hold `bluelava.video.playback`. Use `forEntity` to get its live handle after the next Runtime update. The component can carry a game-defined `presentationTarget` reference for placement and tools. Set `persistPlayback` on the component or playback description and include the Video participant in the persistence policy to save playback position and configuration.

## Presentation and recording

Attach playback to `VideoPresentationCapability` for a persistent Graphics texture. Draw it in a Graphics frame from a pane or offscreen target with `contain`, `cover` or `stretch`, horizontal and vertical alignment and opacity. Use `showInUi` to create an image label inside a game interface. Bind the published texture to a compatible scene shader or post-process texture slot. Query the handle again after resolution changes. Existing texture consumers keep their old texture until they release it.

```bash
bazel run //examples/video:wardrobe_video -- /path/to/game '@resource:intro-film'
bazel run //examples/video:wardrobe_video -- /path/to/game '@resource:intro-film' --pane --muted --frames 120
bazel run //examples/video:wardrobe_video -- /path/to/game '@resource:intro-film' --ui --muted --frames 120
```

The example opens a native window and stays open until closed, or until the frame limit is reached. Recording runs separately through `VideoRecordingCapability`. Create a recording with an authorized output path, dimensions, frame duration and audio choice. Capture completed Graphics targets and, when enabled, submit interleaved stereo samples from an Audio source at 48 kHz. Finalize before destroying a recording whose output should be retained. Recording is available through the native application interface.

## Authoring a cutscene

Write a structured object to `@cutscene:<id>` through `WardrobeResourceProvider.upsertCutsceneDefinition`. The JSON below shows Wardrobe fields for a video clip with timed dialogue. Omitted fields use the defaults in `CutsceneDefinition`.

```json
{
  "_id": "@cutscene:intro",
  "identifier": "intro",
  "skip": "afterCompletion",
  "skipAction": "skip-cinematic",
  "fullWindow": true,
  "bounds": { "width": 1280, "height": 720 },
  "captionParent": "cinematic-captions",
  "segments": [
    {
      "identifier": "arrival",
      "durationNanoseconds": 4000000000,
      "cues": [
        {
          "identifier": "film",
          "kind": "video",
          "resource": "@resource:intro-film",
          "durationNanoseconds": 4000000000,
          "fadeInNanoseconds": 250000000,
          "fadeOutNanoseconds": 250000000
        },
        {
          "identifier": "greeting",
          "kind": "caption",
          "startNanoseconds": 1000000000,
          "durationNanoseconds": 2000000000,
          "captions": [
            { "language": "en", "speaker": "Pilot", "text": "We've arrived." },
            { "language": "fr", "speaker": "Pilote", "text": "Nous sommes arrivés." },
            { "language": "en", "accessibility": true, "text": "[Engines winding down]" }
          ]
        }
      ]
    }
  ]
}
```

Use `after` to depend on earlier cues in the same segment. Cues can overlap. Scene cues open a scene resource and its optional presentation. Camera cues target a scene cue's identifier. Audio cues can select an Audio group. Animation and shader cues target an existing entity by its stable ID. UI cues show or hide a named control. A prefab cue creates cinematic entities through Core. Transform cues apply a translation, quaternion, and scale to an entity already under gameplay transform authority. Transform cues refuse entities with a Physics body. Use a game-authored signal to coordinate changes through the authority that owns those bodies.

A `signal` cue emits a named `cutscene_event` on the existing event bus. Games can use signals to coordinate application-specific behavior, including transitions and gameplay changes. Use `once` on a signal to prevent repeat delivery when restarting the same cutscene instance. Authoritative one-time signals are also remembered across new playback instances and persisted with the cinematic history. Completion signals run on normal end or permitted skip. Use `nextCutscene` to chain authored sequences or queue the next sequence from an authorized script.

Pass `allowGameplay` only from a host with gameplay authority, such as the local authoritative Player. The controller requires it when content suspends domains or systems or marks a cue as authoritative. These operations require an installed game definition in the `game` provider. Mod and expansion providers can contribute presentation-only timelines.

Add `startupCutscene` to a manifest with `resource`, optional `domain`, and optional `allowGameplay`. A sequence containing only video is a startup video. Set `pauseCinematicDomain` to pause the selected domain with the timeline, or `driveManualDomain` to advance a manual domain along with a manually stepped cutscene. Both policies require gameplay authority. Player launches the sequence after domain startup for a new game. Use declarations in the manifest to allow user-preference overrides for `bluelava.cutscene.language`, `bluelava.cutscene.subtitles`, `bluelava.cutscene.captions`, and `bluelava.cutscene.skipPreviouslyCompleted`.

## Scripts and saves

Enable `scripting.api.video` or `scripting.api.cutscene` and grant the surface to the script definition. Existing access policies apply. Use the `video_*` and `cutscene_*` bindings for playback and control. Subscribe to `video_playback` and `cutscene_event` for typed events. `cutscene_queue` can choose a presentation-only sequence from a cue handler.

Set `seekable` for timelines made of video and caption cues whose position can be reconstructed. Set `persistProgress` to save an active seekable sequence and enable the cutscene participant in the persistence policy. The participant captures completion history, the current timeline position, pause state and the recorded one-time cue IDs. Saved media is reopened through its provider. Checkpoints hold resource identity and portable state.


## Completion audit

| Section | Status | Result |
| --- | --- | --- |
| 1. Architecture | Implemented | Neutral APIs, independent capabilities and provider targets. Sulfur owns codec, container, audio synchronization, and GPU conversion. |
| 2. Resources | Implemented | Provider references, Wardrobe binary, shared cached bytes, resource revisions, and independent mutable playback. |
| 3. Playback | Blocked by the acquired Sulfur SDK for backend reporting | The transport operations and state queries are implemented. The sibling checkout exposes `sulfur_video_playback_backend` and the acquired SDK predates it. |
| 4. Timing | Implemented | Real-time, domain, and manual timing with explicit rejection of non-real-time embedded audio. The domain pause option is independent of runtime playback. |
| 5. Audio | Blocked by missing Sulfur playback routing and gain controls | Synchronized embedded audio, muted and video-only playback, and Audio context leases are implemented. See [Sulfur request 002](../sulfur-requests/002-video-playback-audio-controls.md). |
| 6. Graphics | Implemented | Window panes, UI image labels, offscreen rendering, and published textures for compatible scene shader bindings. Textures retain their identity across compatible frames. |
| 7. Components | Implemented | Entities describe resources, playback configuration, a game-defined presentation association, and persistence selection. Applications resolve the live playback handle through the entity. |
| 8. Events | Implemented | Typed playback transitions and operation failure events carry instance, resource, position, state, entity, and domain identity. |
| 9. Cutscene definitions | Implemented | Structured Wardrobe objects cover video, scene, mixed, and signal-driven sequences with authored policies. |
| 10. Timeline | Implemented | Timed and overlapping cues, prerequisites, cameras, authored animations, transforms, audio, shader values, UI visibility, captions, and gameplay or script signals. |
| 11. Real-time cinematics | Incomplete | Scene and entity cues, cameras, animation and Audio work through existing providers. Changing physics-owned transforms requires a game-defined authority handoff. |
| 12. Cutscene presentation | Incomplete | Panes, full-window placement, overlays, offscreen output, aspect fit, subtitles, and video fades are implemented. Authored scene-wide transitions are coordinated through game cues. |
| 13. Captions | Implemented | Timed language variants, multiline text, speaker labels, accessibility variants, preference settings, and authored UI parents. |
| 14. Controller | Implemented | Start, pause, resume, stop, restart, skip, next, queue, inspect, explicit seekability, and manual advance. |
| 15. Input | Implemented | Game-defined Input actions and scoped activation or suppression. Restoration checks context revisions. |
| 16. Domains | Implemented | Domain pause, selected system suspension, optional manual cinematic domain operation, and a local authority guard. |
| 17. Completion and restoration | Implemented | Required completion signals, one-time guards, chaining, temporary state cleanup, and previous animation restoration. |
| 18. Scripting | Implemented | Authorized Video and Cutscene script surfaces provide discovery by reference, transport, texture access, queued sequence selection, and structured events. |
| 19. Persistence | Incomplete | Playback and seekable cutscene progress reconstruct from portable records. Completion history and authoritative one-time signals are saved. Active non-seekable cinematic progress is outstanding. |
| 20. Manifest and configuration | Implemented | Startup cutscenes including video-only sequences, preferences, provider restrictions, and Player activation. |
| 21. Lifecycle | Implemented | Playback release on domain destruction and context teardown, UI and Graphics cleanup, Audio leases, subscription cleanup, and owner-thread serialization. |
| 22. Recording | Implemented | Application-authorized destinations, fixed frame timing, Graphics capture, submitted Audio samples, and explicit finalization through Sulfur. |
| 23. Tests and examples | Incomplete | Automated coverage includes Wardrobe, independent playback, pause, seek, looping, frame stepping, rendered pixels, Input-driven skip, mixed scene and video cues, checkpoint reconstruction, and failure cleanup. The native example shows full-window video, a pane, or a UI image label. Automated assertions for rendered scene materials and subtitles and script-driven cinematics are outstanding. |
| 24. Completion | Incomplete | Build and verification cover the implemented layers. The remaining dependency and implementation items are listed above. |
