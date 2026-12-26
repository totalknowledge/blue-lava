# Gameplay scripts

## Definition and program

A script is a JSON definition and a program in `project/game/script/`.

```json
{
  "identifier": "player",
  "resource": "game://@script:player.js",
  "language": "javascript",
  "entryPoints": { "initialize": "on_init", "update": "on_update" },
  "requiredSurfaces": ["component", "domain", "entity", "input"]
}
```

```javascript
let domain = 0;
let self = 0;
let x = 0;

function on_init(domainId, entityId) {
    domain = Number(domainId);
    self = Number(entityId);
}

function on_update(domainId, entityId, deltaNanoseconds) {
    const seconds = Number(deltaNanoseconds) / 1e9;
    if (Number(bluelava.input_action_active("move_right"))) x += 4 * seconds;
    bluelava.component_set_number(domain, self, "bluelava.scene.transform", "translationX", x);
}
```

- Entry points receive `(domain, entity, deltaNanoseconds)`. Domain and entity are zero when the script does not belong to one.
- `initialize`, `update` and `destroy` are the common entry points. `activate`, `pause`, `resume` and `deactivate` are optional.
- Returning `false` from an entry point reports a failure.
- List the definition in the manifest's `scripts`, a startup domain's `scripts` or a prefab entity's `scripts`. Entity scripts update with their domain's clock.
- Predicates return `1` or `0`. In JavaScript, wrap returned numbers and identifiers in `Number()` before arithmetic or comparison.
- One definition loads one program file. Package-backed JavaScript imports are not available.

## Languages

| Language | `resource` | `compiled` |
| --- | --- | --- |
| `javascript`, `python` | Source file | `false` |
| `webassembly` | `.wasm` file, importing functions from module `bluelava` | `true` |
| `java` | Class or JAR, with entry points written as `Class#method` in a JAR | `true` |

Java and Python run on Linux only. WebAssembly can call only functions with fixed types. Use forms such as `component_get_number`, `settings_set_boolean` and `event_on_handle` instead of `component_get`, `settings_set` and `event_on`.

## Script build hook

To compile sources, put them in `project/game/script/src/` with `build.sh` for Linux, `build.bat` for Windows, or both. Write the results to the parent `script/` folder. The hook runs before cooking when `run`, `cook` or `build` has `--dev-trust`. If a hook exists and the flag is missing, the command stops.

On Windows, `build.sh` is ignored without a message. If compiled scripts are missing or out of date there, check that `build.bat` exists.

Live reload does not run the hook. Rebuild the outputs yourself and the running game picks them up.

## Functions by surface

Each row needs `scripting.api.<surface>` in the configuration and the surface in `requiredSurfaces`.

| Surface | Functions |
| --- | --- |
| `domain` | `domain_count`, `domain_at`, `domain_find`, `domain_identifier`, `domain_state`, `domain_simulation_time`, `domain_set_time_scale`, `domain_pause`, `domain_resume` |
| `entity` | `entity_create`, `entity_destroy`, `entity_exists`, `entity_activate`, `entity_deactivate`, `entity_count`, `entity_name` |
| `component` | `component_attach`, `component_remove`, `component_has`, `component_get`, `component_set`, and typed `component_get_number`, `component_set_number`, `component_get_integer`, `component_set_integer`, `component_get_text`, `component_set_text` |
| `system` | `system_register`, `system_unregister`, `system_set_enabled` |
| `event` | `event_on`, `event_off`, `event_on_handle`, `event_integer`, `event_text` |
| `core` | `timer_add`, `timer_cancel`, `time_utc`, `time_local_offset`, `script_config` |
| `input` | `input_action_active`, `input_action_pressed`, `input_action_released`, `input_action_value`, `input_action_x`, `input_action_y`, `input_context_activate`, `input_context_deactivate`, `input_rebind` and more |
| `ui` | `ui_find_interface`, `ui_interface_find`, `ui_set_text`, `ui_text`, `ui_set_value`, `ui_value`, `ui_set_visible`, `ui_set_enabled`, `ui_focus`, `ui_bind`, `ui_set_stacking_order`, `ui_interface_set_stacking_order`, plus dropdown, modal, collection, tab and splitter functions |
| `scene` | `scene_play_animation`, `scene_stop_animation`, `scene_set_animation_speed`, `scene_set_light_color`, `scene_particles_emit`, `scene_particles_restart`, `scene_particles_clear` |
| `physics` | `physics_force`, `physics_impulse`, `physics_torque`, `physics_raycast`, `physics_overlap_sphere`, `physics_sweep_sphere`, `physics_body_state`, `physics_restore_body_state` |
| `audio` | `audio_source`, `audio_play`, `audio_pause`, `audio_resume`, `audio_stop`, `audio_gain`, `audio_set_pitch`, `audio_state`, `audio_group_gain` |
| `session` | `session_start_new_game`, `session_continue_game`, `session_save_game`, `session_load_game`, `session_pause`, `session_resume`, `session_return_to_menu`, `session_exit`, `session_state` |
| `persistence` | `persistence_set_number`, `persistence_get_number`, `persistence_set_text`, `persistence_get_text`, `persistence_save`, `persistence_restore`, `persistence_status` and more |
| `settings` | `settings_get`, `settings_set`, `settings_stage`, `settings_apply`, `settings_cancel`, `settings_restore`, and typed forms such as `settings_set_boolean` and `settings_stage_text` |
| `shader`, `compute`, `video`, `cutscene`, `resource`, `packages`, `network` | See the [scripting guide](https://totalknowledge.github.io/blue-lava/scripting.html) and the `script` modules in the [API reference](https://totalknowledge.github.io/blue-lava/api/) |

Common call shapes, taken from the examples:

```javascript
const source = bluelava.audio_source(domain, entity);
bluelava.audio_play(source);

const menu = bluelava.ui_find_interface("main-menu");
bluelava.ui_set_text(bluelava.ui_interface_find(menu, "score"), "100");

bluelava.event_on("ui_event", event => { /* event fields arrive as a map */ });
bluelava.session_exit(0);
```

Event kinds include `entity_lifecycle`, `component_lifecycle`, `ui_event`, `input_action`, `input_device`, `physics_collision`, `physics_contact`, `physics_trigger`, `audio_playback` and `network_event`. The provider for the kind must be active, and its surface must be enabled along with `event`.

## Fixing errors

| Symptom | Check |
| --- | --- |
| A function is missing or refused | `requiredSurfaces` and `scripting.api.<surface>` |
| The build says a language is not selected | `scriptPolicy` in `project.json` |
| On Linux, the build names a missing language package | Install the named `bluelava-<language>-linux-x86_64` package, or pass its folder with `--script-sdk`. The complete download already has them |
| `instruction limit exceeded` in WebAssembly | Do less work per call, or set `scripting.webassembly.instructionLimit` in the game's settings |
| `session_*` calls are refused | `session.allowScriptSessionControl` in the manifest |
