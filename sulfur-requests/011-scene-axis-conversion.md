# Sulfur request 011: presenting a scene instance in another axis convention

## Requested by

Blue Lava's scene module (`bluelava.scene.sulfur`), whose scenes and domains choose their own coordinate conventions (ARCHITECTURE.md AD-26).

## Need

Blue Lava imposes no coordinate convention. A game chooses one per domain, and an instance may choose its own: right-handed or left-handed, Y-up or Z-up, and a length unit. A scene authored in one convention, such as a glTF scene (right `-X`, up `+Y`, front `+Z`, 1 m), must be presentable in a domain that uses another, such as right `+X`, up `+Z`, front `-Y`.

Sulfur already records each scene's convention: `sulfur_scene_asset.axes` (`sulfur_scene_axes`) and `unit_meters`, set by `sulfur_scene_set_axes` and by the glTF importer. FBX can convert at import (`sulfur_fbx_config.target_axes`, `target_unit_meters`). Nothing converts an asset or an instance afterwards, and the X3D importer records no axes, although the X3D specification fixes a right-handed system with `+Y` up and the default view looking along `-Z`.

Blue Lava could compute the signed permutation and scale itself and set it as an instance's root, but that would duplicate coordinate mathematics that belongs to Sulfur and would occupy the instance root, which gameplay uses to place the instance. Until this ships, Blue Lava refuses an instance whose chosen convention differs from its authored one (`SceneStatus.unsupportedConvention`).

## Proposed capability

1. A basis-change transform between two conventions, in Math or Scene:

   ```c
   /* Maps coordinates authored in `from` to `to`, including the unit scale. Handedness changes
    * produce a reflection; callers that need it can detect it from the determinant. */
   sulfur_status sulfur_scene_axes_transform_f64(sulfur_scene_axes from, double from_unit_meters,
       sulfur_scene_axes to, double to_unit_meters, sulfur_mat4d *transform);
   ```

2. Presentation of an instance in a target convention, applied beneath the instance root so the root keeps its gameplay meaning, with winding and normals corrected for reflections when rendered:

   ```c
   sulfur_status sulfur_scene_instance_set_axes(sulfur_scene_instance *instance,
       sulfur_scene_axes axes, double unit_meters);
   ```

   Subscenes mounted with `sulfur_scene_instance_replace_subscene` would be converted from their own convention the same way.

3. The X3D importer records the X3D convention in `sulfur_scene_asset.axes`, so X3D scenes take part.

## Blue Lava code waiting for it

`presentsIn` and the `unsupportedConvention` refusal in `modules/scene/source/bluelava/modules/scene/sulfur_provider.d`. With item 2, the provider calls `sulfur_scene_instance_set_axes` with the instance's or domain's convention instead of refusing.

## Ownership

Coordinate conventions, their conversion and rendering corrections stay in Sulfur. Blue Lava owns only which convention each domain and instance uses.
