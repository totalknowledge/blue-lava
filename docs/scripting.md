# Scripting

Blue Lava Core exposes a language-independent engine API to scripts. Sulfur Embed provides the
interpreters, language adapters, execution contexts, and value conversion.

## Ownership

| Owner | Responsibility |
| --- | --- |
| Sulfur Embed (`<sulfur/embed.h>`, `<sulfur/embed/*.h>`) | Language execution; the WebAssembly, JavaScript, Python and Java adapters; adapter discovery; execution contexts (`sulfur_embed_context_open`) and their thread handoff; native function binding (`sulfur_embed_register_typed_binding`, `sulfur_embed_register_bindings`); value conversion; script event, timer and Runtime-hook registration. |
| Sulfur execution policy (`<sulfur/execution_policy.h>`) | The permission model: profiles, trusted/restricted/sandboxed modes, limits and grants. Sulfur enforces `SULFUR_EXECUTION_BINDING` grants when bindings are registered. |
| Blue Lava Core (`bluelava.core.scripting*`) | The engine API surface (domains, entities, components, systems, gameplay events, resources), the scripting configuration settings and their mapping onto Sulfur's execution policy, and ownership of the system and event registrations scripts make. |
| Application host | Link the Sulfur adapters, select a language, create a `ScriptRuntime`, and load or call scripts with `sulfur_embed_execute`. |

## Modules and targets

| Module | Target | Contents |
| --- | --- | --- |
| `bluelava.core.scripting` | `//core:bluelava_core` | `ScriptLanguage`, `ScriptApiSurface`, `ScriptingConfig`, setting registration and resolution, `buildScriptExecutionPolicy`, `permittedScriptFunctions`, `ScriptFunction`, `ScriptCall`, `scriptCallTrampoline`, and `ScriptApi` (domain, entity and component functions). Links only `libsulfur-core` (execution policy); Embed types come from headers. |
| `bluelava.core.scripting_runtime` | `//core:bluelava_scripting_runtime` | `ScriptRuntime`: one Sulfur Embed context bound to an `EngineContext`, plus the system and event functions. Links `libsulfur-embed` only; Sulfur finds each language adapter the executable links. |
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
| physics | `physics_force`, `physics_impulse`, `physics_torque`, `physics_raycast` | Apply physical actions and query a domain world. | See `ScriptPhysicsApi.functions`. |
| audio | `audio_source`, `audio_listener`, `audio_play`, `audio_pause`, `audio_resume`, `audio_stop`, `audio_gain`, `audio_looping`, `audio_seek`, `audio_state` | Resolve a source or listener and control playback using identifiers. | See `ScriptAudioApi.functions`. |

`I` is a 64-bit integer, `F` a 64-bit float, `S` a string and `B` bytes. — marks an untyped function.

Component properties use the `TypeRegistry` metadata of the component type, so scripts see the
same properties, validation and limits as the designer and serialization.

`system_register` phases are the `SystemPhase` member names (`preUpdate`, `fixedUpdate`,
`update`, `postUpdate`, `prepareRender`). The callback is a script function or the name of a
global/exported function; it receives `(domain, deltaNanoseconds)` and returning `false` reports a
failed system. Scripts can only unregister or toggle systems they registered.

The optional options map takes `parallel` (boolean, default `false`) and the component type
lists `read`, `write` and `exclude`, which become the system descriptor's declarations.

- A serial system runs in the `ScriptRuntime` context on the Runtime owner thread and is never
  placed in a parallel wave.
- A `parallel` system is planned into parallel waves like a native system, using its declared
  lists. It runs in a context of its own. Core creates that context with the runtime's adapter
  and execution policy, binds the domain, entity and component functions, and calls the
  `ScriptContextLoader` set with `ScriptRuntime.setParallelContextLoader` to load the game's
  scripts into it. The callback must therefore be a function name that those scripts define,
  not a function value. Script state is not shared between contexts.
- In a parallel system's context, the component functions accept only declared types.
  `component_has` and `component_get` need a `read` or `write` declaration. `component_attach`,
  `component_remove` and `component_set` need a `write` declaration. `domain_pause`,
  `domain_resume` and `domain_set_time_scale` are refused, and the system and event functions
  are not bound. Entity creation and destruction are deferred to the end of the wave, as they
  are for native systems. A failed check is a script error with the
  `SULFUR_EMBED_ERROR_POLICY` diagnostic kind.

`parallel` needs an adapter that advertises `SULFUR_EMBED_MULTIPLE_CONTEXTS`,
`SULFUR_EMBED_CONCURRENT_CONTEXTS` and `SULFUR_EMBED_THREAD_HANDOFF`. WebAssembly, JavaScript and
Python do. Java stays serial because Sulfur runs one Java VM per process. Core opens each parallel
system's context with `sulfur_embed_context_open`, releases it from the owner thread with
`sulfur_embed_context_release_thread` once the loader has filled it, and the worker that runs the
system acquires it for the call and releases it afterwards. Each parallel system costs one
interpreter: a few hundred KB for a JavaScript context, megabytes for a Python sub-interpreter.

String results of the script API are kept in thread-local storage until the adapter converts
them, so contexts running on different threads never share a result slot.

`event_on` kinds are `entity_lifecycle` (map: `kind`, `domain`, `entity`, `generation`) and
`component_lifecycle` (map: `kind`, `domain`, `entity`, `generation`, `type`). Subscriptions use
`sulfur_embed_event_on` on the engine context's Sulfur Event Context.

Hosts can supply `physicsScriptEvents()` or `audioScriptEvents()` to `ScriptRuntime.create` to
expose `physics_collision`, `physics_contact`, `physics_trigger`, and `audio_playback`. Enable the
event surface and the corresponding provider surface.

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
| `scripting.api.<surface>` | bool | `false` | Grant a surface independently. Available surfaces are `domain`, `entity`, `component`, `system`, `event`, `resource`, `ui`, `scene`, `shader`, `physics`, and `audio` in current development sources. |
| `scripting.permissions.profile` | string | `engine` | Sulfur execution profile: `engine`, `game_mod`, `scientific`, `x3d`. Supplies Sulfur's default mode and limits. |
| `scripting.permissions.mode` | string | `profile` | `profile` keeps the profile's mode; `trusted`, `restricted` or `sandboxed` replace it. |

Language names are the Sulfur adapter names. A language enabled in configuration also needs
its adapter linked into the executable (`@sulfur_sdk//:sulfur_embed_<language>`), where Sulfur
finds it, so a game links only the runtimes it uses.

`buildScriptExecutionPolicy` starts from `sulfur_execution_policy_default(profile)`, applies the
mode, and adds one `SULFUR_EXECUTION_BINDING` grant per function of every enabled surface.
`ScriptRuntime` registers only functions the policy allows, and Sulfur checks the same grants
again at registration. In-process contexts support trusted and restricted modes; sandboxed
policies (the `game_mod` default) require a Sulfur sandbox worker and are rejected by Sulfur
for in-process contexts. WebAssembly runs in-process in trusted and restricted modes.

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

## Application host integration

The Player runs supported document scripts through its Scene provider. An application that runs
gameplay scripts creates the `ScriptRuntime` explicitly, supplies the optional bindings it needs, and
loads its scripts. The example assumes the engine and the resource script API have been created.

```d
registerScriptingSettings(engine.configuration());
// apply manifest and configuration layers
ScriptingConfig config;
resolveScriptingConfig(engine.configuration(), config);

ScriptRuntime runtime;
sulfur_embed_diagnostic diagnostic;
ScriptRuntime.create(engine, config, ScriptLanguage.webassembly,
    sulfur_embed_config.init, resourceApi.functions(), runtime, diagnostic);
// sulfur_embed_execute(runtime.context(), &loadArtifactRequest, null) ...
runtime.destroy();
```

Create, use and destroy a `ScriptRuntime` on the engine Runtime's owner thread, and destroy it
explicitly before the engine context: `destroy` removes script event registrations and
systems, releases retained callbacks and destroys the Sulfur context and the contexts of
parallel systems.

## Document-authored scripts

Scene documents use Sulfur's sandbox worker. Blue Lava checks each document origin and external script
origin against the context trust policy. Community mod content also requires script authorization.
Use the Player's `--no-scripts` flag to disable document-authored script execution for the session.
