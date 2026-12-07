# Sulfur Native Integration

## Interoperability decision

Blue Lava uses D ImportC to consume the acquired SDK's public C headers. The shared [`sulfur_bindings.c`](../integrations/sulfur/source/bluelava/sulfur/native/sulfur_bindings.c) translation unit declares the Runtime, Event, Scheduler, Cache, Scene Document, Embed, and provider APIs used by D targets. Including a header exposes declarations. Each Bazel target links the libraries it calls. Sulfur selects the format loaders and language adapters available to the application. Their public APIs are documented in the [Sulfur C reference](https://totalknowledge.github.io/sulfur/api/).

The public package namespace remains `bluelava.sulfur`. Sulfur declarations are namespaced by the imported C headers and retain their native C names.

## rules_d ImportC support

rules_d 0.13.1 accepts only `.d` and `.di` sources and does not propagate CcInfo compilation contexts into D actions. Blue Lava applies two tracked unified-diff patches through a Bzlmod `single_version_override`:

- `tools/rules_d-providers.patch` extends DInfo with native header and include-directory propagation.
- `tools/rules_d-importc-compile.patch` permits `.c` sources, extracts CcInfo headers and include directories, passes `-P-I` to LDC for C preprocessing, declares native headers as action inputs, and sets `CC`/`CPP` for the sandboxed preprocessor.

The patch is intentionally limited to ImportC support. It does not replace rules_d linking or compilation behavior.

## SDK acquisition and linking

`tools/acquire-sulfur.sh` copies a Sulfur distribution (`../sulfur/dist/` by default, or `--source`) to `external/sulfur/` and generates `external/sulfur/BUILD.bazel` from the distribution's module manifest. Each Sulfur module becomes `@sulfur_sdk//:sulfur_<module>`, which links that library and every library it requires transitively, and `@sulfur_sdk//:sulfur_<module>_runfiles`, which ships them. `sulfur_headers` carries the public headers and `sulfur_embed_workers` the sandbox workers. Sulfur loads optional adapters, such as the X3D scene adapter and the Embed language adapters, from libraries the executable links: a target that needs one depends on it (for example `@sulfur_sdk//:sulfur_format_x3d` or `@sulfur_sdk//:sulfur_embed_javascript`), not only on its runfiles. Blue Lava never builds Sulfur implementation sources.

Headers and libraries come from the same acquired SDK distribution. Header changes participate in Bazel action dependencies and invalidate affected D targets.

The integration uses Sulfur SDK 0.26.1206 with the public interfaces from Sulfur commit
`9dc5469` and the subsequent Graphics and Scene changes. An older distribution with the same
version string may lack these interfaces.

## Resource resolution

Each `ResourceProviderRegistry` registers a Sulfur asset provider under a per-context URI scheme and unregisters it during destruction. `nativeLocation(identifier)` names a resource as `<scheme>://<provider>/<percent-encoded resource path>`. Sulfur resolves relative references using its URL rules and asks the registry's provider callback for the bytes. The callback checks the source document's scheme, provider, and drawer. Sulfur's location-based cache keeps resources from separate registries distinct.

Native callback-owned resource bytes are allocated outside the D GC and released exactly once through `sulfur_asset_resource.release`. Empty and oversized resources are refused using Sulfur's byte limit.

## Numbered integration status

### 011 Scene coordinate conventions

Scene passes each instance's convention to `sulfur_scene_instance_set_axes`. Native evaluation
applies the conversion beneath the gameplay placement and supplies presented matrices to Graphics,
the scene bridges, cameras, lights, and attached scenes. Top-level entity transforms can move
between scene and gameplay authority without applying the convention twice. Games can choose
axes and units on a `SceneInstanceComponent` and update an instance's convention in place. Mixed-convention
audio within a shared renderer has a further requirement under 019.

### 016 Math, Graphics, and shader resources

The optional `bluelava.math` interface submits double-precision array operations through Sulfur
Math and Scheduler without initializing Graphics. Compute exposes ordered asynchronous batches.
Graphics creates shared storage, uniform, vertex, index, and indirect buffers and writable textures.
Scene presentations can replace a mesh's geometry buffers in place. The shader provider resolves
compiled shader resources and default images through the cache, supports entity texture overrides and
post-processing textures and parameters, and dispatches Graphics-owned compute shaders. Draw shaders
declare uniform or storage buffers and can use cached bytes from a default resource. Hosts can
override the bindings per entity presentation or per post-processing pass. Sulfur retains the
buffers across draws and orders Graphics compute writes before a consuming frame. Games can select
shader definitions with `ShaderMaterialComponent.shader`, including through the authorized
component scripting API.

- High-level Math accepts host arrays. A Sulfur workload API that binds `sulfur_buffer` and
  `sulfur_graphics_texture` and supplies completion dependencies to Graphics is still required.
  This also blocks direct Math outputs to scene instance transforms, textures, and materials.
- Standalone Graphics geometry accepts vertex, index, and indirect buffers.
  `sulfur_graphics_scene_renderer_set_mesh_buffers` accepts vertex and index buffers. It rejects
  indirect commands, and Sulfur does not expose a buffer-driven scene instance transform stream.
- `sulfur_graphics_shader_inputs` has no draw-time storage or uniform buffer fields. Blue Lava uses
  `sulfur_graphics_shader_create_with_buffers` to create a new native variant when the bound buffers
  change. Buffer contents can change while the binding stays in place.
- Writable Graphics texture creation, live Graphics buffer assignment, and scheduling Graphics
  dispatches still use host APIs. The Blue Lava manifest has no declarative workload graph or
  script resource grants for those handles.
- The installed Wardrobe SDK can write and read the new buffer declarations, but read-only open
  of a shader drawer with multiple records and the additional fields reproduced Wardrobe request
  002. Installed databases that hit the defect need the upstream Wardrobe fix.
- The modular SDK exports scheduled Math through `libsulfur-compute`. Sulfur's logical Compute
  submission currently calls the internal Scheduler placement service. Separating the dependency
  direction across those two Sulfur libraries belongs upstream.

### 017 Scene document runtime

Deferred jobs complete in request order on the owning Runtime. Scene registers nested resource
dependencies with Core's cache. The Runtime uses document readiness and deadlines to schedule
evaluation and rendering. Scene also queries whether the document uses scripting or audio and
attaches audio while the document runs.

- The native pane router forwards pointer, keyboard, and text. `sulfur_pane_route_input` does not
  dispatch touch contact events, and `sulfur_scene_document_runtime_input` has no touch-contact
  mapping. Sulfur also folds capture cancellation into a focus-loss notification. Dedicated capture
  loss and touch cancellation remain upstream.

### 018 Physics

Physics steps one world per running domain from the domain clock. The provider uses seconds-based
stepping, mutates mass, inertia, motion, material, collision filters, and collider sets in place,
and supports native body queries, sweeps, and impulses. Collider resources may contain multiple
shapes and explicit convex hull or triangle mesh data. A convex hull or mesh without a resource
can be created from an associated scene occurrence. Physics can bind an occurrence or the entire
instance and sample a document at the simulation timestamp. A `RigidBodyComponent` with
`authoredBody` and optional `authoredCollection` imports a named body through the entity's scene
association. It uses Sulfur's returned motion, pose, mass, colliders, and material fields. The
domain remains the owner of world settings such as gravity. The collection's axes and spatial
and mass units must match the domain world, and authored velocities use seconds. Native and
script callers can save and restore pose, velocity, and sleep state.

- `sulfur_scene_document_physics_visitor` needs a joint callback and a stable occurrence identifier
  on the body record to import authored constraints and automatically associate bodies. The X3D
  adapter currently visits only its supported subset of rigid bodies and Box or Sphere colliders.
  It does not expose authored material parameters or local collider transformations through the
  visitor. A native conversion or import API is also needed to convert an authored body description
  and its shape data to a differently configured physics world.
- Sulfur has in-place setters for mass, motion, material, filters, and shapes. It has no live setters
  for `sulfur_physics_body_desc.continuous` or `allow_sleep`, and no atomic update covering multiple
  body properties. `sulfur_scene_physics_body_add` derives a scene mesh at creation. A corresponding
  operation that derives colliders for an existing body is needed.
- Full native world snapshots and restore, including joint and solver state, are unavailable.
  `sulfur_physics_joint_add` and `sulfur_physics_joint_remove` have no matching live joint setter.
  Gameplay scripts can query sphere overlaps and sweeps or use an entity's `ColliderComponent`.
  The provider queries each shape of a compound collider with Sulfur and combines the results.
  The native `sulfur_physics_world_overlap` and `sulfur_physics_world_sweep` require supported
  dynamic query shapes. In particular, Sulfur rejects casts from planes or triangle meshes.

### 019 Audio

Audio uses native decoded-sound seek, gain buses, and renderer-to-output servicing. The master group
uses the renderer's output gain. Gameplay scripts can assign group membership and set group gain.
Audio can follow an entity, occurrence, or camera, or use an independent listener, and Scene
documents can attach and detach Audio while running.

- `sulfur_audio_sound_seek` returns `UNSUPPORTED` for streamed sounds. Streamed sounds retain the
  existing decoder seek and source-queue clear path. A native streamed-sound seek that also
  resets resampler state remains needed.
- Document audio attachment takes a renderer and sample rate only. Assigning authored document
  sources to a native bus requires an additional document API. The scene audio bridge needs a
  common listener/output convention to mix emitters from differently presented instances in the
  same renderer.

### 020 Portable gameplay scripting

Blue Lava keeps the existing gameplay activation and sandbox policy. Typed registrations use
adapter capability reporting for local contexts and typed broker registration for workers.
Programs use the Sulfur payload transport, including requests larger than a sandbox packet.
Compiled artifacts use a digest grant tied to the already-authorized program. Portable vector
setters, array Math, and optional UI ranges supplement the existing gameplay calls. D components
can declare array, map, and binary properties. Gameplay and Wardrobe prefab serialization use the
same property representation.

- The WebAssembly adapter accepts structured import values through its encoded-span ABI.
  `SULFUR_EMBED_CALL` on WebAssembly still accepts numeric operands only, so gameplay events
  continue to offer `event_on_handle`. A generic structured export-call ABI is needed for
  direct payloads. The worker protocol also has no remote query equivalent to
  `sulfur_embed_get_binding_capabilities`.
- `sulfur_embed_sandbox_submit_request` transports programs larger than a packet. Source from a
  resource provider is still passed as one contiguous span to `SULFUR_EMBED_EVALUATE` or
  `SULFUR_EMBED_LOAD_ARTIFACT`. The SDK has no reader-backed variant of either operation for
  incremental loading directly from a provider.
- The Blue Lava third-party C module property ABI remains scalar. Extending it to expose the new
  D property types requires a versioned Blue Lava ABI decision. Binary component properties store
  bytes. Typed multidimensional buffer metadata and native array strides are outside that property
  representation.

## Wardrobe

Wardrobe remains optional. Its public `wardrobe-client.h` is consumed through `wardrobe_bindings.c` and the precompiled Wardrobe client library. `WardrobeResourceProvider` executes canonical BSON commands (`wardrobe_cabi_execute_bson`) using native BSON binary (`0x05`) payloads for resources and dynamic native modules, existence queries (`ReturnShape::Exists`), metadata projections, and structured `GameManifest` and `ConfigurationLayer` records.

## Build and test

```bash
bazel build //...
bazel test //...
bazel build --config=release //...
bazel test --config=release //...
```
