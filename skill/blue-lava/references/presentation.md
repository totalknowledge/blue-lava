# Scene, graphics, shaders, and windows

| Capability | Provider id | Module |
| --- | --- | --- |
| `bluelava.scene` | `bluelava.scene.sulfur` | `modules/scene` |
| `bluelava.scene.presentation` | `bluelava.scene.presentation.sulfur` | `modules/scene` |
| `bluelava.graphics` | `bluelava.graphics.sulfur` | `modules/graphics` |
| `bluelava.shader` | `bluelava.shader.sulfur` | `modules/shader` |
| `bluelava.window` | `bluelava.window.sulfur` | `modules/window` |

Scene loads and evaluates documents through Sulfur. It must work without Graphics. Presentation is the optional capability that draws a scene through Graphics. Graphics is a thin integration over Sulfur panes, targets, and scene rendering. Windowed Graphics borrows the window context. Offscreen Graphics can run without a window. Offscreen rendering is on demand unless continuous rendering is requested.

## Coordinates, instances, and frame updates

Sulfur identifies the format, resolves dependencies, evaluates the scene, runs animation, and converts coordinates. Blue Lava associates entities with occurrences and owns domain lifetime. A domain or instance may select its own axis convention and unit scale. One authority owns a transform at a time. Inactive entities are hidden without destroying their scene representation. Shared assets may have many runtime instances.

- Do not implement format-specific scene evaluation, mounted-scene animation, or a second coordinate system that disagrees with Sulfur.
- Scene caches resolved components per entity using Core revision counters, reapplies entities only when data/activation/associations change, and reads evaluated transforms only when an instance's revision advances. Scene documents continue stepping while hidden or minimized.
- Entities gaining or losing a scene mount during a frame are composed away from the host and applied in batched hierarchy commits per parent (each entity queued at most once per placement batch). On domain destruction, release instances before removing children.
- Scene views and cutscene panes use `redrawEveryFrame = false` so unchanged 3D panes reuse their last frame. Camera moves/transitions and handle-bound textures or buffers still trigger redraws. Restoring a save must not override how a window pane redraws.

## Shaders

Shader definitions are Wardrobe records that reference program resources and parameters. Runtime builds consume precompiled SPIR-V. Cooking and other development tools may compile shaders. Do not link a shader compiler into `bluelava-player` or `bluelava-player-headless`.

Sulfur creates pipelines, runs them, and picks the device. Blue Lava stores definitions, trust, parameters, and entity associations in the shared resource cache. Math remains the API for numerical work. Graphics owns rendering shaders. Low-level compute is a separate, optional path.
