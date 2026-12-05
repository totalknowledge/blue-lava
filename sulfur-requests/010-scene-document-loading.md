# Sulfur request 010: format-neutral scene document loading

## Status

Item 1 is implemented on Sulfur branch `claude/scene-document` as `<sulfur/format/scene_document.h>` (`//:sulfur_format_scene_document`, distributed in `libsulfur-format-x3d`), together with format-independent diagnostics, instance creation and a runtime for behavior, input and deferred loads. Blue Lava's scene module uses it. Items 2 and 3 are still open.

## Requested by

Blue Lava's scene module (`modules/scene`, `bluelava.scene.sulfur`), for scenes stored as game resources and composed from several formats (ARCHITECTURE.md AD-26).

## Need

Blue Lava loads scene resources by identifier, such as `game://@scene:castle.x3d`, and resolves everything they refer to through one `sulfur_asset_resolver` over its resource providers. A scene may be X3D, glTF, GLB, OBJ or FBX, and an X3D scene may compose documents of the other formats. Three gaps make Blue Lava either choose a loader itself or lose formats.

### 1. One entry point for every scene format

Sulfur has two loaders: `sulfur_x3d_document_load_memory` and `sulfur_x3d_document_convert` for X3D, and `sulfur_model_load_memory` for OBJ, FBX, glTF and GLB. `sulfur_model` identification treats any text that is not JSON or FBX as OBJ, so it cannot be tried first on an X3D document. Blue Lava therefore inspects the bytes itself: a document whose first character after an optional byte order mark and whitespace is `<` goes to the X3D loader, and everything else to `sulfur_model`. Format identification belongs in Sulfur.

Proposed API, in Formats:

```c
typedef struct sulfur_scene_document sulfur_scene_document;

typedef struct sulfur_scene_document_config {
    sulfur_asset_resolver resolver;
    const sulfur_x3d_config *x3d;     /* NULL for defaults; resolver fields are taken from resolver */
    const sulfur_model_config *model; /* NULL for defaults; resolver fields are taken from resolver */
} sulfur_scene_document_config;

typedef struct sulfur_scene_document_diagnostic {
    sulfur_model_format model_format;  /* or an X3D marker */
    sulfur_x3d_document_diagnostic x3d;
    sulfur_model_diagnostic model;
} sulfur_scene_document_diagnostic;

sulfur_status sulfur_scene_document_load_memory(const void *data, size_t size, const char *source,
    const sulfur_scene_document_config *config, sulfur_scene_document_diagnostic *diagnostic,
    sulfur_scene_document **document);
const sulfur_scene_asset *sulfur_scene_document_get_scene(const sulfur_scene_document *document);
/* NULL unless the document is X3D, for the X3D runtime, viewpoints and scene information. */
const sulfur_x3d *sulfur_scene_document_get_x3d(const sulfur_scene_document *document);
void sulfur_scene_document_destroy(sulfur_scene_document *document);
```

The scene asset keeps Sulfur's ownership rules: it is borrowed from the document, which must outlive its instances.

### 2. OBJ sources named by URL or resource identifier

With a resolver configured, the OBJ parser normalizes `source_name` as a relative path and rejects any name containing `:` ("expected a relative asset path", `normalized_path` in `src/format/obj/obj.c`). `sulfur_model_load_memory(data, size, "game://scenes/ship.obj", &config, ...)` with `config.resolve_relative` set therefore fails, while glTF and X3D accept the same kind of source name and resolve their dependencies relative to it. Blue Lava cannot load an OBJ scene resource at all.

Requested behaviour: when `resolve_relative` is configured, OBJ (and FBX, if it has the same restriction) passes `mtllib` and texture references unchanged to `resolve_relative` with `source_name` as the source, as glTF does, and does not require `source_name` to be a relative path.

### 3. X3D Inline of OBJ and FBX

`prepare_model_inline` in `src/format/x3d/x3d.c` accepts only X3D XML, glTF and GLB ("Unsupported Inline encoding (expected X3D XML, glTF or GLB)"). An X3D scene that inlines an OBJ or FBX model loses it, with only an Inline diagnostic. Requested behaviour: Inline loads every format `sulfur_model` identifies, through the same composition limits, resolver and cancellation it already applies to glTF.

## Blue Lava code waiting for it

- `SulfurSceneLoader` in `modules/scene/source/bluelava/modules/scene/sulfur_provider.d`: `startsAsXml`, `loadX3d` and `loadModel` collapse into one `sulfur_scene_document_load_memory` call once item 1 ships.
- OBJ scene resources and OBJ Inline content (items 2 and 3) are not loaded or tested until then. Blue Lava adds no OBJ-specific code meanwhile.

## Ownership

Format identification, parsing and composition stay in Sulfur Formats. Blue Lava owns resource identity, the resolver over its resource providers, and caching.
