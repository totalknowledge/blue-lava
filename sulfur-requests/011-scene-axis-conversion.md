# Sulfur request 011: presenting a scene instance in another axis convention

## Status

Partly resolved. Sulfur now provides:

- `sulfur_coordinate_axes_transform_f64`, the basis change and unit scale between two conventions;
- conversion of a subscene's axes and unit when `sulfur_scene_instance_replace_subscene` mounts it (scale 0 takes the unit ratio);
- the X3D convention recorded in `sulfur_scene_asset.axes` by the X3D importer.

Blue Lava now presents an instance in its domain's or its own convention instead of refusing it. It computes the basis change with `sulfur_coordinate_axes_transform_f64` and composes it into the instance root beneath the gameplay transform. It refuses only a scene that records no axes or unit. What remains is below.

## Requested by

Blue Lava's scene module (`bluelava.scene.sulfur`), whose scenes and domains choose their own coordinate conventions (ARCHITECTURE.md AD-26).

## Remaining need

### Presentation convention on the instance, beneath its root

The instance root is gameplay's placement of the instance. Blue Lava has to compose the convention change into it, so the root Sulfur reports is the composition, not the placement gameplay set. Requested: a per-instance target convention, applied beneath the root, so the root keeps its gameplay meaning.

```c
sulfur_status sulfur_scene_instance_set_axes(sulfur_scene_instance *instance,
    sulfur_scene_axes axes, double unit_meters);
```

### Reflections

A handedness change makes the basis change a reflection (negative determinant). Checked on 2026-12-06 against Sulfur main `4e7d419`: the scene renderer sign-corrects tangents for a negative determinant, but it reverses triangle winding only for a flipped orthographic camera (`reverse_winding` in `src/graphics/scene.c`), not for a reflected instance or occurrence transform. A left-handed scene presented in a right-handed domain therefore culls its front faces. `set_axes`, or the renderer itself, should reverse the winding for reflected transforms.

## Blue Lava code waiting for it

`presentationTransform` and the root composition in `modules/scene/source/bluelava/modules/scene/sulfur_provider.d`. Both are replaced by one `sulfur_scene_instance_set_axes` call.

## Ownership

Coordinate conventions, their conversion and rendering corrections stay in Sulfur. Blue Lava owns only which convention each domain and instance uses.
