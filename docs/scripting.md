# Scripting

Blue Lava Core exposes a language-independent engine API to scripts. Sulfur Embed provides the
interpreters, language adapters, execution contexts, and value conversion.

## Ownership

| Owner | Responsibility |
| --- | --- |
| Sulfur Embed (`<sulfur/embed.h>`, `<sulfur/embed/*.h>`) | Language execution; the WebAssembly, JavaScript, Python and Java adapters; adapter discovery; execution contexts (`sulfur_embed_context_open`) and their thread handoff; native function binding (`sulfur_embed_register_typed_binding`, `sulfur_embed_register_bindings`); value conversion; script event, timer and Runtime-hook registration. |
| Sulfur execution policy (`<sulfur/execution_policy.h>`) | The permission model: profiles, trusted/restricted/sandboxed modes, limits and grants. Sulfur enforces `SULFUR_EXECUTION_BINDING` grants when bindings are registered. |
| Blue Lava Core (`bluelava.core.scripting*`) | The engine API surface (domains, entities, components, systems, gameplay events, resources), the scripting configuration settings and their mapping onto Sulfur's execution policy, and ownership of the system and event registrations scripts make. |
| Application host | Register content providers and trust origins, activate the game capabilities, and start `GameplayScripting`. |

## Modules and targets

| Module | Target | Contents |
| --- | --- | --- |
| `bluelava.core.scripting` | `//core:bluelava_core` | `ScriptLanguage`, `ScriptApiSurface`, `ScriptingConfig`, setting registration and resolution, `buildScriptExecutionPolicy`, `permittedScriptFunctions`, `ScriptFunction`, `ScriptCall`, `scriptCallTrampoline`, and `ScriptApi` (domain, entity and component functions). Links only `libsulfur-core` (execution policy); Embed types come from headers. |
| `bluelava.core.scripting_runtime` | `//core:bluelava_scripting_runtime` | `ScriptRuntime`: one Sulfur Embed context bound to an `EngineContext`, plus the system and event functions. Also hosts Wardrobe-backed gameplay orchestration through Core interfaces. Sulfur finds the linked language adapters and runs sandbox workers. |
| `bluelava.core.scripting_resource` | `//core:bluelava_scripting_resource` | `ScriptResourceApi`: resource functions served through `ResourceCache`. |
| `bluelava.modules.ui.script` | `//modules/ui:ui_binding` | `ScriptUiApi`: UI functions served through the active `bluelava.ui` provider and `UiBindings`. |
| `bluelava.modules.scene.script`, `bluelava.modules.shader.script` | `//modules/scene:scene_script`, `//modules/shader:shader_script` | Entity animation, scene lights, and shader or compute parameters. |
| `bluelava.modules.physics.script`, `bluelava.modules.audio.script` | `//modules/physics:physics_script`, `//modules/audio:audio_script` | Entity-based physics and sound operations, including optional event subscriptions, in current development sources. |

## API surface

All functions are registered in the binding space `bluelava`. Sulfur qualifies each as
`bluelava.<name>`; that qualified name is what policy grants refer to. In JavaScript the
functions are available as `bluelava.<name>(...)` and as the `bluelava` native module; in
Python as the `bluelava` module; in WebAssembly as imports from module `bluelava`.

Domains are addressed by their numeric `Domain.id()`, entities by their in-domain identifier.
Predicates return `1` or `0` so the same result works as a WebAssembly integer. Functions with
a fixed list of parameter types are registered with `sulfur_embed_register_typed_binding`, so
Sulfur marshals them the same way for every language, WebAssembly included. Functions that take
optional arguments or values of any type are registered untyped and are available only in
languages whose adapter accepts untyped bindings (JavaScript, Python and Java). Failures are
reported through the Sulfur diagnostic as `<function>: <Blue Lava status>` and surface as script
errors (a trap in WebAssembly).

| Surface | Function | Arguments → result | Typed signature |
| --- | --- | --- | --- |
| domain | `domain_count` | → count | `()I` |
| domain | `domain_at` | index → domain | `(I)I` |
| domain | `domain_find` | identifier → domain | `(S)I` |
| domain | `domain_identifier` | domain → identifier | `(I)S` |
| domain | `domain_state` | domain → `DomainLifecycleState` ordinal | `(I)I` |
| domain | `domain_simulation_time` | domain → nanoseconds | `(I)I` |
| domain | `domain_set_time_scale` | domain, scale | `(IF)` |
| domain | `domain_pause`, `domain_resume` | domain | `(I)` |
| entity | `entity_create` | domain → entity | `(I)I` |
| entity | `entity_destroy`, `entity_activate`, `entity_deactivate` | domain, entity | `(II)` |
| entity | `entity_exists` | domain, entity → 1/0 | `(II)I` |
| entity | `entity_count` | domain → count | `(I)I` |
| entity | `entity_name` | domain, entity → name | `(II)S` |
| component | `component_attach`, `component_remove` | domain, entity, type | `(IIS)` |
| component | `component_has` | domain, entity, type → 1/0 | `(IIS)I` |
| component | `component_get` | domain, entity, type, property → value | — |
| component | `component_set` | domain, entity, type, property, value | — |
| system | `system_register` | domain, identifier, phase, callback[, options] | — |
| system | `system_unregister` | domain, identifier | — |
| system | `system_set_enabled` | domain, identifier, enabled | — |
| event | `event_on` | kind, callback → registration | — |
| event | `event_off` | registration | — |
| resource | `resource_bytes` | identifier → bytes | `(S)B` |
| resource | `resource_version` | identifier → version | `(S)I` |
| ui | `ui_create` | parent (0 for a new interface), kind, identifier, text[, minimum, maximum, step] → control | — |
| ui | `ui_destroy` | control → 1/0 | `(I)I` |
| ui | `ui_find` | identifier → control or 0 | `(S)I` |
| ui | `ui_set_text` | control, text | `(IS)` |
| ui | `ui_set_value`, `ui_value` | control, number / control → number | `(IF)`, `(I)F` |
| ui | `ui_set_enabled`, `ui_set_visible` | control, 1/0 | `(II)` |
| ui | `ui_bind` | control, domain, entity, type, property, `display`/`edit`/`both`[, activation value] → binding | — |
| ui | `ui_unbind` | binding → 1/0 | `(I)I` |
| scene | `scene_play_animation`, `scene_stop_animation`, `scene_set_light_color` | Animate or light an entity's scene representation. | See `ScriptSceneApi.functions`. |
| shader | `shader_set_parameter`, `shader_parameter`, `compute_set_parameter`, `compute_parameter` | Read or write an entity shader parameter or compute parameter. | See `ScriptShaderApi.functions`. |
| compute | `math_array` | Operation (`add`, `subtract`, `multiply`, or `divide`), left array, right array → result array. | Typed structured binding. |
| physics | `physics_force`, `physics_impulse`, `physics_torque`, `physics_raycast`, `physics_body_state`, `physics_restore_body_state` | Apply physical actions, query a domain world, and save or restore body state. | See `ScriptPhysicsApi.functions`. |
| audio | `audio_source`, `audio_listener`, `audio_play`, `audio_pause`, `audio_resume`, `audio_stop`, `audio_gain`, `audio_looping`, `audio_seek`, `audio_state` | Resolve a source or listener and control playback using identifiers. | See `ScriptAudioApi.functions`. |

`I` is a 64-bit integer, `F` a 64-bit float, `S` a string and `B` bytes. — marks an untyped function.

Component properties use the `TypeRegistry` metadata of the component type, so scripts see the
same properties, validation and limits as the designer and serialization.
The typed `component_get_array`, `component_get_map`, `component_get_bytes` and matching
`component_set_*` imports use structured binding adapters. The untyped `component_get` and
`component_set` also accept those values on adapters with dynamic bindings. D components declare
these fields as `immutable(PropertyValue)[]`, `immutable(PropertyMapEntry)[]`, or
`immutable(ubyte)[]`. Arrays and maps may nest, and binary fields serialize as BSON binary.

`physics_body_state(domain, entity)` returns the motion kind, position (XYZ), orientation (XYZW),
linear velocity (XYZ), angular velocity (XYZ), and the sleeping flag as one array. Pass that
array as the third argument to `physics_restore_body_state` for the same body motion kind.
`physics_overlap_collider` and `physics_sweep_collider` use the named entity's collider component.
Pass the domain, entity, position (XYZ), and orientation (XYZW). A sweep also takes a displacement
(XYZ).

`system_register` phases are the `SystemPhase` member names (`preUpdate`, `fixedUpdate`,
`update`, `postUpdate`, `prepareRender`). The callback is a script function or the name of a
global/exported function; it receives `(domain, deltaNanoseconds)` and returning `false` reports a
failed system. Scripts can only unregister or toggle systems they registered.

The options map accepts `parallel` (boolean, default `false`), the scheduler's
`workEstimate`, and the component type lists `read`, `write` and `exclude`. Sulfur uses
the estimate and load to choose how many workers to use.

- A serial system runs in the `ScriptRuntime` context on the Runtime owner thread and is never
  placed in a parallel wave.
- A `parallel` system is planned into parallel waves like a native system, using its declared
  lists. It runs in a context of its own. Core creates that context with the runtime's adapter
  and execution policy, binds the domain, entity and component functions, and calls the
  `ScriptContextLoader` set with `ScriptRuntime.setParallelContextLoader` to load the game's
  scripts into it. The callback must therefore be a function name that those scripts define,
  not a function value. Script state is not shared between contexts.
- In a parallel system's context, the component functions accept only declared types.
  `component_has` and the component getters need a `read` or `write` declaration. Attach, remove
  and property setters need a `write` declaration. The context can act only on its own domain.
  Pause, resume, time scaling, and entity activation changes are refused. The system and event
  functions are unavailable inside a parallel context. Entity creation and destruction are deferred
  to the end of the wave, as they
  are for native systems. A failed check is a script error with the
  `SULFUR_EMBED_ERROR_POLICY` diagnostic kind.

`parallel` needs an adapter that advertises `SULFUR_EMBED_MULTIPLE_CONTEXTS`,
`SULFUR_EMBED_CONCURRENT_CONTEXTS` and `SULFUR_EMBED_THREAD_HANDOFF`. Blue Lava checks these flags on the selected adapter. Sandboxed systems use separate Sulfur
workers, each executing on its assigned scheduler task. Core opens each parallel
system's context with `sulfur_embed_context_open`, releases it from the owner thread with
`sulfur_embed_context_release_thread` once the loader has filled it, and the worker that runs the
system acquires it for the call and releases it afterwards. Each parallel system costs one
interpreter: a few hundred KB for a JavaScript context, megabytes for a Python sub-interpreter.

String results of the script API are kept in thread-local storage until the adapter converts
them, so contexts running on different threads never share a result slot.

`event_on` kinds are `entity_lifecycle` (map: `kind`, `domain`, `entity`, `generation`) and
`component_lifecycle` (map: `kind`, `domain`, `entity`, `generation`, `type`). Subscriptions use
the engine context's Sulfur Event Context. In managed gameplay, `event_on_handle(kind, callbackName)`
passes an integer valid only during that callback. `event_integer(handle, field)` and
`event_text(handle, field)` read its payload. The handle form works with WebAssembly exports.
Events raised while a sandbox worker is processing a request are delivered after that request
returns through the Sulfur event loop.

Active providers advertise `physics_collision`, `physics_contact`, `physics_trigger`, `audio_playback`,
`input_action`, `input_device`, and `ui_event`. Enable the `event` surface and the corresponding
provider surface.

## Configuration

`registerScriptingSettings(ConfigurationManager)` registers the settings as engine defaults;
`resolveScriptingConfig` reads them with the normal precedence. Only the engine defaults and
the game developer (manifest or game-developer layer) may set them unless a manifest declares a
policy allowing other scopes, so mods and user preferences cannot enable languages or grant
API surfaces to themselves.

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `scripting.language.webassembly` | bool | `true` | Allow WebAssembly contexts. |
| `scripting.language.javascript` | bool | `false` | Allow JavaScript contexts. |
| `scripting.language.python` | bool | `false` | Allow Python contexts. |
| `scripting.language.java` | bool | `false` | Allow Java contexts. |
| `scripting.api.<surface>` | bool | `false` | Grant a surface independently. Available surfaces are `domain`, `entity`, `component`, `system`, `event`, `resource`, `input`, `ui`, `scene`, `shader`, `compute`, `physics`, `audio`, and `core`. |
| `scripting.permissions.profile` | string | `engine` | Sulfur execution profile: `engine`, `game_mod`, `scientific`, `x3d`. Supplies Sulfur's default mode and limits. |
| `scripting.permissions.mode` | string | `profile` | `profile` keeps the profile's mode; `trusted`, `restricted` or `sandboxed` replace it. |

Language names are Sulfur adapter names. The host supplies each enabled adapter as a linked
Sulfur library or a compatible sandbox worker. The Player links JavaScript and WebAssembly by default.

`buildScriptExecutionPolicy` starts from `sulfur_execution_policy_default(profile)`, applies the
mode, and adds one `SULFUR_EXECUTION_BINDING` grant per function of every enabled surface. Sulfur
checks the same grants at registration. The gameplay host selects bounded restricted in-process execution
by default and uses the Sulfur worker for public mods and sandboxed profiles. When a linked
adapter cannot enforce the requested in-process policy, the host can use the installed worker
for that language. Trusted in-process execution remains available to native hosts using
`ScriptRuntime` directly.

Example game-developer layer enabling JavaScript next to WebAssembly and giving scripts the
entity, component and event surfaces:

```d
ConfigurationLayer layer;
layer.scopeLevel = ConfigurationScope.gameDeveloper;
layer.sourceIdentifier = "game";
layer.entries = [
    ConfigurationEntry("scripting.language.javascript", PropertyValue(PropertyValueKind.boolean, true)),
    ConfigurationEntry("scripting.api.entity", PropertyValue(PropertyValueKind.boolean, true)),
    ConfigurationEntry("scripting.api.component", PropertyValue(PropertyValueKind.boolean, true)),
    ConfigurationEntry("scripting.api.event", PropertyValue(PropertyValueKind.boolean, true)),
];
configuration.applyLayer(layer);
```

## Authoring gameplay scripts

Store the program bytes as a binary resource and store its definition in the singular `script`
drawer. For example, this record calls JavaScript functions in the owning domain.

```json
{
  "_id": "@script:guard",
  "identifier": "guard",
  "resource": "@resource:guard.js",
  "language": "javascript",
  "compiled": false,
  "entryPoints": {
    "initialize": "initialize",
    "update": "update",
    "destroy": "destroy"
  },
  "configuration": {},
  "requiredSurfaces": ["entity", "physics"],
  "resources": []
}
```

`compiled` selects Sulfur's artifact loader. Source is evaluated from memory. Use the artifact format
required by the selected Sulfur adapter. With the current SDK, use source for JavaScript and
Python, WebAssembly artifacts for WebAssembly, and class or JAR artifacts for Java. An unqualified `@resource:...` program pointer uses the
provider that supplied the definition. A qualified pointer can name another authorized provider.

List script pointers in the manifest's `scripts`, a startup domain's `scripts`, or a prefab entity's
`scripts`. `@script:guard` uses the installed game's provider. A qualified reference such as
`expansion://@script:guard` uses the named provider and its recorded trust origin. Enable every
declared surface and language in the game's configuration. The gameplay host reports a startup
error if a required surface or adapter is unavailable. Providers can advertise their own surface
names through `ScriptBindingProvider`. Declare a matching boolean `scripting.api.<name>`
setting in the game manifest and name that surface in the definition's `requiredSurfaces`.
The `ui_bind` and `ui_unbind` functions require both the UI and Component grants.

Entry points take `(domain, entity, deltaNanoseconds)`. The owner identifiers are zero where the
scope has no domain or entity. Game scripts update on Sulfur Runtime ticks. Domain and entity
scripts update on the domain's fixed, variable or manual simulation step. Entity scripts are
initialized at a lifecycle boundary after the prefab's components and relationships are installed.
Owned systems, event subscriptions, timers, UI controls and program references are released during
owner teardown. Optional `activate`, `pause`, `resume` and `deactivate` entry points follow the
corresponding owner transitions. Returning Boolean `false` from an entry point signals failure.

For a domain or entity script, a `systems` array can specify `identifier`, `entryPoint`, `phase`,
`parallel`, `read`, `write` and `exclude`. It also accepts the system descriptor's
`displayName`, `priority`, `requiredSystems`, `runAfter`, `runBefore`, `workEstimate` and
`enabled` fields. The declaration uses the `system` grant and registers
with the existing domain scheduler. Each system takes `(domain, deltaNanoseconds)`. A parallel
system reloads the program into its own context and exposes only the permitted domain, entity and
declared component operations.

Sandbox limits follow the Sulfur profile. The game can set the unsigned integer settings
`scripting.sandbox.memoryBytes`, `scripting.sandbox.startupCpuNanoseconds`,
`scripting.sandbox.startupWallNanoseconds`, and `scripting.sandbox.cpuBurstNanoseconds`.
A zero value keeps the Sulfur default for the limit.

The `core` grant exposes `script_config(key)`, `timer_add(delayNanoseconds, repeating, callback)`
and `timer_cancel(registration)`. Configuration values are read as text. Timers use the Sulfur
event loop. The `resource` grant also requires exact provider-qualified identifiers listed in the
definition's `resources`. A public mod can list only its own provider's resources.

Both standard Players link JavaScript and WebAssembly. Other Sulfur adapters can be supplied by
the host or as compatible SDK workers. Install their native runtime dependencies alongside the
deployment. `SULFUR_EMBED_WORKER_LIBRARY_DIRECTORY` can select an absolute runtime library directory
for the Sulfur worker. Workers use named callbacks and support typed arrays, maps, buffers,
and optional arguments where the adapter can marshal them. Use
`component_get_integer`, `component_get_number`, `component_get_text` and the matching setters
for portable component property access. `shader_set_parameters` and
`compute_set_parameters` take an array of values. The indexed setters remain available.
`compute_dispatch` schedules an on-demand workload. `ui_create_with_range` takes optional minimum,
maximum, and step values after the text. The `ui` surface also
exposes Wardrobe interface instantiation (`ui_load_interface`, `ui_destroy_interface`,
`ui_find_interface`, `ui_interface_*`), nested tree creation (`ui_create_tree`), selection groups,
text selection, dropdowns (including async supply), modals, collections, pane decorations
(tabs/splitters/scroll), progress configuration, and configuration/script value bindings. The
`input` surface exposes action/context/device discovery (`input_actions`, `input_contexts`,
`input_devices`), action state queries (immediate and domain-latched), context activation and
suppression, action enablement, and authorized rebinding/reset (`input_rebind`,
`input_restore_defaults`) subject to execution trust policy.
Gameplay loads source and compiled programs through Sulfur Embed. Large worker requests use
Sulfur's payload transport and remain subject to the worker's execution limits. When the adapter
requires a worker for a compiled artifact, Blue Lava grants the digest of the program selected by
the authorized definition. See [Sulfur integration request 020](sulfur-integration.md#020-portable-gameplay-scripting)
for the remaining adapter and component gaps.

`GameplayScripting.start` is shared by windowed and headless Player. Server and Designer hosts can
call it after registering content and activating capabilities. Call `finish` after stopping domains
for cleanup diagnostics. `EngineContext.destroy()` also releases the module and its contexts.

## Document-authored scripts

Scene documents use Sulfur's sandbox worker. Blue Lava checks each document origin and external script
origin against the context trust policy. Community mod content also requires script authorization.
Use the Player's `--no-scripts` flag to disable document and gameplay scripts for the session.
