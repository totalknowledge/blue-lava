# Scripting

Blue Lava Core exposes a language-independent engine API to scripts. Every language runtime
is Sulfur's: Blue Lava never embeds an interpreter, registers a language, owns an execution
context implementation or marshals values itself.

## Ownership

| Owner | Responsibility |
| --- | --- |
| Sulfur Embed (`<sulfur/embed.h>`, `<sulfur/embed/*.h>`) | Language execution; the WebAssembly, JavaScript, Python and Java adapters; adapter registration and discovery (`sulfur_embed_registry`); execution contexts; native function binding (`sulfur_embed_register_bindings`, `sulfur_embed_webassembly_register_import`); value conversion; script event, timer and Runtime-hook registration. |
| Sulfur execution policy (`<sulfur/execution_policy.h>`) | The permission model: profiles, trusted/restricted/sandboxed modes, limits and grants. Sulfur enforces `SULFUR_EXECUTION_BINDING` grants when bindings are registered. |
| Blue Lava Core (`bluelava.core.scripting*`) | The engine API surface (domains, entities, components, systems, gameplay events, resources), the scripting configuration settings and their mapping onto Sulfur's execution policy, and ownership of the system and event registrations scripts make. |
| Player / Server | Linking and registering the Sulfur adapters they ship, selecting the language, creating the `ScriptRuntime`, and loading and calling scripts with `sulfur_embed_execute`. Core provides no launcher. |

## Modules and targets

| Module | Target | Contents |
| --- | --- | --- |
| `bluelava.core.scripting` | `//core:bluelava_core` | `ScriptLanguage`, `ScriptApiSurface`, `ScriptingConfig`, setting registration and resolution, `buildScriptExecutionPolicy`, `permittedScriptFunctions`, `ScriptFunction`, `ScriptCall`, `scriptCallTrampoline`, and `ScriptApi` (domain, entity and component functions). Links only `libsulfur-core` (execution policy); Embed types come from headers. |
| `bluelava.core.scripting_runtime` | `//core:bluelava_scripting_runtime` (manual) | `ScriptRuntime`: one Sulfur Embed context bound to an `EngineContext`, plus the system and event functions. Links `libsulfur-embed` and `libsulfur-embed-webassembly`. |
| `bluelava.core.scripting_resource` | `//core:bluelava_scripting_resource` (manual) | `ScriptResourceApi`: resource functions served through `ResourceCache`. |
| `bluelava.modules.ui.script` | `//modules/ui:ui_binding` | `ScriptUiApi`: UI functions served through the active `bluelava.ui` provider and `UiBindings` (ARCHITECTURE.md PD-7). |

`bluelava_scripting_runtime` and its test are `manual` until `external/sulfur` is re-acquired
with `tools/acquire-sulfur.sh`, which now generates `@sulfur_sdk//:sulfur_embed_shared` and
`sulfur_embed_{webassembly,javascript,python,java}_shared`. `bluelava_scripting_resource` is
additionally blocked on `<sulfur/cache.h>`, like `bluelava_resource_cache`.

## API surface

All functions are registered in the binding space `bluelava`. Sulfur qualifies each as
`bluelava.<name>`; that qualified name is what policy grants refer to. In JavaScript the
functions are available as `bluelava.<name>(...)` and as the `bluelava` native module; in
Python as the `bluelava` module; in WebAssembly as imports from module `bluelava`.

Domains are addressed by their numeric `Domain.id()`, entities by their in-domain identifier.
Predicates return `1` or `0` so the same result works as a WebAssembly integer. Failures are
reported through the Sulfur diagnostic as `<function>: <Blue Lava status>` and surface as script
errors (a trap in WebAssembly).

| Surface | Function | Arguments → result | WebAssembly signature |
| --- | --- | --- | --- |
| domain | `domain_count` | → count | `()I` |
| domain | `domain_at` | index → domain | `(I)I` |
| domain | `domain_find` | identifier → domain | — |
| domain | `domain_identifier` | domain → identifier | — |
| domain | `domain_state` | domain → `DomainLifecycleState` ordinal | `(I)I` |
| domain | `domain_simulation_time` | domain → nanoseconds | `(I)I` |
| domain | `domain_set_time_scale` | domain, scale | `(IF)` |
| domain | `domain_pause`, `domain_resume` | domain | `(I)` |
| entity | `entity_create` | domain → entity | `(I)I` |
| entity | `entity_destroy`, `entity_activate`, `entity_deactivate` | domain, entity | `(II)` |
| entity | `entity_exists` | domain, entity → 1/0 | `(II)I` |
| entity | `entity_count` | domain → count | `(I)I` |
| entity | `entity_name` | domain, entity → name | — |
| component | `component_attach`, `component_remove` | domain, entity, type | — |
| component | `component_has` | domain, entity, type → 1/0 | — |
| component | `component_get` | domain, entity, type, property → value | — |
| component | `component_set` | domain, entity, type, property, value | — |
| system | `system_register` | domain, identifier, phase, callback[, options] | — |
| system | `system_unregister` | domain, identifier | — |
| system | `system_set_enabled` | domain, identifier, enabled | — |
| event | `event_on` | kind, callback → registration | — |
| event | `event_off` | registration | — |
| resource | `resource_bytes` | identifier → bytes | — |
| resource | `resource_version` | identifier → version | — |
| ui | `ui_create` | parent (0 for a new interface), kind, identifier, text[, minimum, maximum, step] → control | — |
| ui | `ui_destroy` | control → 1/0 | `(I)I` |
| ui | `ui_find` | identifier → control or 0 | — |
| ui | `ui_set_text` | control, text | — |
| ui | `ui_set_value`, `ui_value` | control, number / control → number | `(IF)`, `(I)F` |
| ui | `ui_set_enabled`, `ui_set_visible` | control, 1/0 | `(II)` |
| ui | `ui_bind` | control, domain, entity, type, property, `display`/`edit`/`both`[, activation value] → binding | — |
| ui | `ui_unbind` | binding → 1/0 | `(I)I` |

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

`parallel` is refused today. A context can only run on the thread that created it, and Sulfur
has no way to hand one to a scheduler worker yet (`sulfur-requests/004-embed-context-thread-handoff.md`).
When that ships, JavaScript and Python systems become eligible: their adapters already advertise
`SULFUR_EMBED_MULTIPLE_CONTEXTS` and `SULFUR_EMBED_CONCURRENT_CONTEXTS`. WebAssembly also needs
several contexts per process (`sulfur-requests/005-webassembly-multiple-contexts.md`). Java
stays serial because Sulfur runs one Java VM per process. Each parallel system costs one
interpreter: a few hundred KB for a JavaScript context, megabytes for a Python sub-interpreter.
Until then, a script can set component data and leave the heavy work to native parallel systems.

String results of the script API are kept in thread-local storage until the adapter converts
them, so contexts running on different threads never share a result slot.

`event_on` kinds are `entity_lifecycle` (map: `kind`, `domain`, `entity`, `generation`) and
`component_lifecycle` (map: `kind`, `domain`, `entity`, `generation`, `type`). Subscriptions use
`sulfur_embed_event_on` on the engine context's Sulfur Event Context.

Functions marked — take strings or callbacks, which Sulfur's WebAssembly imports cannot carry
yet (`sulfur-requests/001-webassembly-import-values.md`). WebAssembly scripts therefore see the
numeric subset.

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
| `scripting.api.domain` / `entity` / `component` / `system` / `event` / `resource` / `ui` | bool | `false` | Grant the surface's functions to scripts. |
| `scripting.permissions.profile` | string | `engine` | Sulfur execution profile: `engine`, `game_mod`, `scientific`, `x3d`. Supplies Sulfur's default mode and limits. |
| `scripting.permissions.mode` | string | `profile` | `profile` keeps the profile's mode; `trusted`, `restricted` or `sandboxed` replace it. |

Language names are the Sulfur adapter names. A language enabled in configuration also needs
its adapter registered in the `sulfur_embed_registry` passed to `ScriptRuntime.create`, so a
game links only the runtimes it uses.

`buildScriptExecutionPolicy` starts from `sulfur_execution_policy_default(profile)`, applies the
mode, and adds one `SULFUR_EXECUTION_BINDING` grant per function of every enabled surface.
`ScriptRuntime` registers only functions the policy allows, and Sulfur checks the same grants
again at registration. In-process contexts support trusted and restricted modes; sandboxed
policies (the `game_mod` default) require a Sulfur sandbox worker and are rejected by Sulfur
for in-process contexts. WebAssembly currently requires trusted mode in-process
(`sulfur-requests/002-webassembly-restricted-contexts.md`).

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

## Player and Server use

```d
registerScriptingSettings(engine.configuration());
// apply manifest and configuration layers
ScriptingConfig config;
resolveScriptingConfig(engine.configuration(), config);

sulfur_embed_registry* registry;
sulfur_embed_registry_create(&registry);
sulfur_embed_registry_register(registry, sulfur_embed_webassembly_adapter());

ScriptRuntime runtime;
sulfur_embed_diagnostic diagnostic;
ScriptRuntime.create(engine, registry, config, ScriptLanguage.webassembly,
    sulfur_embed_config.init, resourceApi.functions(), runtime, diagnostic);
// sulfur_embed_execute(runtime.context(), &loadArtifactRequest, null) ...
runtime.destroy();
sulfur_embed_registry_destroy(registry);
```

Create, use and destroy a `ScriptRuntime` on the engine Runtime's owner thread, and destroy it
explicitly before the engine context: `destroy` removes script event registrations and
systems, releases retained callbacks and destroys the Sulfur context and the contexts of
parallel systems. Sulfur allows one
initialized WebAssembly context per process at a time.
