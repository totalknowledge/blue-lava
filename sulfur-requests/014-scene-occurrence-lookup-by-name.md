# Sulfur request 014: format-independent occurrence lookup by name

## Requested by

Blue Lava's Scene module (`bluelava.scene.sulfur`), which binds gameplay entities to authored scene nodes by name (ARCHITECTURE.md PD-9).

## Need

Games author levels in X3D, glTF, GLB, OBJ or FBX and connect gameplay to them by node name: an entity holding `SceneNodeComponent { node = "Door" }` is represented by the `Door` node of its host's scene instance. Names are the only identity that survives re-exporting a scene, so they are what prefabs and the designer store.

Sulfur exposes each occurrence's name through `sulfur_scene_asset.nodes[i].name`, but defines no lookup and no rules for it:

- Which formats publish which names (X3D `DEF`, glTF and FBX node names, OBJ object and group names), and whether names of shared definitions are repeated on every occurrence.
- How names inside composed documents (X3D `Inline`, `sulfur_scene_instance_replace_subscene`) are scoped. X3D gives each Inline its own `DEF` namespace, and glTF names are not unique at all.
- Which occurrences are live after hierarchy edits.

Until Sulfur defines this, the provider scans the published occurrences of the instance's current asset for an exact name match, skipping occurrences that `sulfur_scene_occurrence_exists` reports as removed. It accepts exactly one match and refuses none or several with `SceneStatus.invalidNode`, and scans again when `sulfur_scene_instance_structure_revision` changes. That scan is a stopgap over public data, not a Blue Lava naming policy.

## Proposed capability

In `<sulfur/scene.h>`, beside `sulfur_scene_next_occurrence`:

```c
/* Returns the next live occurrence after `previous` (UINT32_MAX to start) whose name equals `name`,
 * or UINT32_MAX. Names of composed documents are matched within their own scope unless `scope` is
 * UINT32_MAX, in which case every occurrence of the asset is searched. */
uint32_t sulfur_scene_find_occurrence(const sulfur_scene_asset *asset, uint32_t scope,
    const char *name, uint32_t previous);

/* The composed document (subscene root occurrence) that scopes `occurrence`'s name, or UINT32_MAX
 * for the top-level document. */
uint32_t sulfur_scene_name_scope(const sulfur_scene_asset *asset, uint32_t occurrence);
```

- Documented, format-independent rules for which source names become occurrence names, applied by every loader behind `sulfur_scene_document_load_memory`.
- An optional path form (`"Building/Door"`, or an Inline-qualified name) may follow; the scoped lookup above is enough to resolve one.

## Blue Lava code waiting for it

`SulfurSceneModule.bindNode` in `modules/scene/source/bluelava/modules/scene/sulfur_provider.d` replaces its scan with `sulfur_scene_find_occurrence`, searching the top-level scope by default. `SceneNodeComponent` may then gain a scope (a host-relative path) without changing how bindings are stored.

## Ownership

Scene naming, its per-format rules and its scoping across composed documents belong to Sulfur Scene and its format loaders. Blue Lava owns only which entity a name is bound to.
