# Sulfur request 015: scene support for entity representations

## Requested by

Blue Lava's Scene module (`bluelava.scene.sulfur`), which represents gameplay entities by scene occurrences, moves them, hides them and plays their animations (ARCHITECTURE.md PD-9).

## Need

Three gaps in public Sulfur APIs force approximations in Blue Lava today.

### 1. Double-precision TRS decomposition

`SceneTransformComponent` with scene authority reports the evaluated transform of an occurrence, relative to its parent, as translation, rotation and scale. Sulfur evaluates transforms in double precision (`sulfur_scene_instance_get_world_f64`) but decomposes only `sulfur_mat4f` (`sulfur_transform_decompose_trs_f32`). The provider narrows the matrix to single precision to decompose it, losing precision far from the origin, which is what the double-precision path exists to avoid.

Proposed, in `<sulfur/math/transform.h>`:

```c
sulfur_status sulfur_transform_decompose_trs_f64(sulfur_mat4d transform,
    sulfur_vec3d *translation, sulfur_quatd *rotation, sulfur_vec3d *scale);
```

### 2. Hiding an occurrence without overriding its authored visibility

An inactive entity's representation is hidden with `sulfur_scene_instance_set_visible(instance, occurrence, false)`. Re-activating the entity calls `set_visible(true)`, which also shows an occurrence its scene authored as hidden (an X3D `Switch` choice, a hidden glTF node, `sulfur_scene_instance_set_definition_visible`). Blue Lava cannot restore "whatever the scene says" because `set_visible` is a single override, not a layer.

Proposed: an independent hide flag that combines with authored and animated visibility rather than replacing it.

```c
/* Hides the occurrence and its descendants while `hidden` is true, regardless of authored or
 * animated visibility; clearing it restores whatever visibility the scene evaluates. */
sulfur_status sulfur_scene_instance_set_hidden(sulfur_scene_instance *instance, uint32_t occurrence, bool hidden);
sulfur_status sulfur_scene_instance_get_hidden(const sulfur_scene_instance *instance, uint32_t occurrence, bool *hidden);
```

Alternatively, a way to clear the `set_visible` override back to the scene's value.

### 3. Document runtime playback of composed scenes and concurrent clips

A placed scene (`sulfur_scene_instance_replace_subscene` into a world instance) brings its clips into the host asset, but `sulfur_scene_document_runtime` is created per document and plays one clip at a time (`sulfur_scene_document_runtime_play_animation` replaces the current clip). Blue Lava therefore refuses `playAnimation` on placed scenes (`SceneStatus.unsupported`), and two entities in one scene cannot animate at the same time: a door opening while an enemy walks.

Proposed:

- Document runtime playback of the clips a subscene mapping brought in, addressed through the mapping or the subscene's root occurrence.
- Concurrent clip playback with independent per-clip handles (play, stop, loop, speed), so separate entities drive separate clips of one instance.

## Blue Lava code waiting for it

`modules/scene/source/bluelava/modules/scene/sulfur_provider.d`:

- `pullTransform` replaces its narrowing with `sulfur_transform_decompose_trs_f64`.
- `refreshVisibility`, `reveal` and the visibility handling of entity activation use the hide flag.
- `playAnimation` and `stopAnimation` accept placed scenes and stop replacing another entity's clip.

## Ownership

Transform mathematics, scene visibility evaluation and animation playback belong to Sulfur Math, Sulfur Scene and Sulfur Animation. Blue Lava owns only which entity drives which occurrence and when.
