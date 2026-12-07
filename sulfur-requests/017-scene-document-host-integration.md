# Sulfur request 017 — Scene document host integration

## Requested by

Blue Lava's `//modules/scene:scene_sulfur` and the windowed and offscreen Scene Presentation providers.

## Nonblocking CPU jobs

`sulfur_scheduler_run_native` joins its workers before it returns and may execute a single request on the caller. Slow resource providers or expensive decodes can therefore delay the Runtime thread. Blue Lava uses that scheduler to service one due load per instance per evaluation.

Please expose a native scheduler job API with submit, poll or Runtime-loop completion notification, cooperative cancellation, and join/release. A job should be able to execute `sulfur_scene_document_load_run` from any worker. The host must be able to finish or cancel, join, and release a job before destroying the borrowed instance, document, and resource resolver. The host would still call `sulfur_scene_document_runtime_complete_load` in deterministic order with the domain's simulation time.

## Pane input routing

Windowing publishes input for a window. A pane exposes bounds, visibility, and stacking but exposes no routed input stream or pane focus and capture notifications. Blue Lava can forward actions to a scene presentation when the host supplies the target.

Please expose a pane input subscription that provides the target pane, logical viewport and pointer coordinates, routed key and text events, and focus, capture-loss and cancellation notifications. The callback should be able to report consumption through the existing Input event dispatch. A generic scene document input entry point that takes the routed event would let hosts pass input directly, including focus, without interpreting device control indices or duplicating pointer phase mapping.

## Document wake-ups and capabilities

Please expose generic document runtime readiness and next-deadline queries or notifications for script progress, animations and deferred loads. Blue Lava evaluates documents in Runtime's prepare phase, so a render-on-demand host needs a way to request the next evaluation when document work becomes ready. Report the presence of retained scripts and audio so a host can diagnose missing workers and acquire audio renderers only for documents that need them.

## Audio attachment

The generic runtime accepts an audio renderer at construction. Please expose owner-thread audio attach and detach operations that preserve document state and release voices before returning, so hosts can activate or deactivate audio for live scene instances.
