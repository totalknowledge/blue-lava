# Physics, math, and audio

| Capability | Provider id | Module |
| --- | --- | --- |
| `bluelava.physics` | `bluelava.physics.sulfur` | `modules/physics` |
| `bluelava.math` | `bluelava.math.sulfur` | `modules/math` |
| `bluelava.compute` | `bluelava.math.sulfur` | `modules/math` |
| `bluelava.audio` | `bluelava.audio.sulfur` | `modules/audio` |

## Physics

Sulfur owns the world, colliders, constraints, and the solver. Blue Lava associates bodies with entities and domains, applies manifest settings, and participates in persistence. Do not write a collision system or integrator.

Physics runs without a scene and without a window. Keep its clock on the domain step, not the display rate. One transform authority is active at a time. A kinematic body may follow scene or gameplay authority. A `bluelava.physics.constraint-target` relationship names the other body.

Per-domain settings override globals under `bluelava.physics.<domain>.<name>`. `secondsPerUnit` is currently required to be `1`.

## Math and compute

Use `bluelava.math` and Sulfur Math for numerical work, including double-precision arrays. Sulfur Scheduler places that work. Use `bluelava.compute` only for a specialized SPIR-V program Math does not express. Do not pick a GPU from Blue Lava.

## Audio

Prefabs use `bluelava.audio.source` and `bluelava.audio.listener`. Sources resolve through the normal resource providers. Each playback owns its state and gain. Group gain is independent. `AudioCapability.render` produces interleaved 48 kHz stereo for offline mixing. System output is opt-in through `bluelava.audio.output` or `bluelava.audio.<domain>.output`.

Do not block the audio path on loading, scripts, or unrelated engine work. Spatial audio follows entity and scene transforms. Audio mixing is independent of the frame rate.
