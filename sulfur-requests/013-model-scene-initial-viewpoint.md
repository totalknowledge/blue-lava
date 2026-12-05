# Sulfur request 013: an initial viewpoint for model scenes

## Status

Partly met on Sulfur branch `claude/scene-document`: `sulfur_scene_document_instance_create` binds a model scene's first camera occurrence when the scene binds no viewpoint, so glTF, GLB and FBX scenes with cameras can be presented. Scenes without any camera still need item 1's generated default camera or item 2.

## Requested by

Blue Lava's scene presentation module (`bluelava.scene.presentation.sulfur`), which draws scene instances with `sulfur_graphics_scene_renderer` through the scene's own camera (ARCHITECTURE.md PD-8).

## Need

A presentation views a scene through the viewpoint the scene binds (`sulfur_scene_instance_binding(instance, SULFUR_SCENE_BIND_VIEWPOINT)`) unless the game selects a camera occurrence. Sulfur's X3D importer always binds an initial viewpoint (`sulfur_scene_set_initial_binding`), so every X3D scene can be presented. Scenes loaded by `sulfur_model_load_memory` (glTF, GLB, OBJ, FBX) bind none, so `sulfur_scene_instance_binding` returns `UINT32_MAX`:

- A glTF or FBX scene with cameras can be presented only after the game finds a camera occurrence itself.
- A scene with no camera at all, which is common for glTF, GLB and OBJ assets, cannot be presented. `sulfur_graphics_scene_camera_prepare` takes only a camera occurrence, and Sulfur's camera framing (`sulfur_scene_camera_frame`) works on a `sulfur_scene_camera_pose` that the renderer cannot take.

Blue Lava could pick a camera itself, or build a view and projection from a pose, but either would be a Blue Lava camera system beside Sulfur's. Until this ships, Blue Lava refuses such a presentation with `ScenePresentationStatus.invalidCamera` ("the scene binds no viewpoint; select a camera occurrence").

## Proposed capability

Either of these, preferably the first:

1. The model importer binds an initial viewpoint, as the X3D importer does: the format's default camera where the format defines one (the first camera of the glTF default scene, the FBX scene's active camera), otherwise a default camera occurrence that frames the scene's bounds when bound (`frame_on_bind`), added the way the X3D importer adds its default viewpoint. `sulfur_model_config` could make the generated camera optional.

2. A renderer camera from a pose, so a framed or navigated pose can be drawn without a camera occurrence:

   ```c
   sulfur_status sulfur_graphics_scene_camera_from_pose(const sulfur_scene_camera_pose *pose, float aspect,
       sulfur_graphics_scene_camera *camera);
   ```

## Blue Lava code waiting for it

`cameraProblem` in `modules/scene/source/bluelava/modules/scene/presentation_sulfur_provider.d`. With item 1 no Blue Lava change is needed: the bound viewpoint is found and the refusal no longer occurs. With item 2 the presentation description would gain a pose-based camera.

## Ownership

Cameras, default viewpoints, framing and the renderer camera stay in Sulfur. Blue Lava owns only which camera a presentation views through.
