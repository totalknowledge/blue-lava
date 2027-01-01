// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.script_api_catalog;

import std.array : split;
import std.exception : assumeUnique;
import std.string : endsWith, indexOf, lineSplitter, startsWith, strip;

struct ScriptApiParameter
{
    string name;
    /// What the engine accepts: integer, number, text, boolean, bytes, list, map, callback, or value for any.
    string type;
    bool optional;
}

/// One function of the `bluelava` script module.
struct ScriptApiFunction
{
    string name;
    /// The APIs a script must request to call it.
    string[] surfaces;
    ScriptApiParameter[] parameters;
    /// True when the last parameter can be given several times.
    bool repeats;
    /// Null when the function returns nothing.
    string result;
}

/// Every function that the engine registers for JavaScript and Python scripts.
/// `script_api_catalog_test.d` fails when this list and the engine differ.
immutable(ScriptApiFunction)[] scriptApiFunctions()
{
    static immutable(ScriptApiFunction)[] functions;
    if (functions.length == 0)
    {
        functions = assumeUnique(parseCatalog(catalogText));
    }
    return functions;
}

/// The engine function called `name`, or null.
immutable(ScriptApiFunction)* findScriptApiFunction(string name)
{
    static size_t[string] places;
    auto functions = scriptApiFunctions();
    if (places.length == 0)
    {
        foreach (index, ref function_; functions)
        {
            places[function_.name] = index;
        }
    }
    auto place = name in places;
    return place is null ? null : &functions[*place];
}

private ScriptApiFunction[] parseCatalog(string text)
{
    ScriptApiFunction[] functions;
    string surface;
    string entry;
    foreach (raw; text.lineSplitter)
    {
        string line = raw.strip;
        if (line.startsWith("["))
        {
            surface = line[1 .. $ - 1];
            continue;
        }
        entry ~= entry.length != 0 && line.length != 0 ? " " ~ line : line;
        if (entry.indexOf(')') < 0)
        {
            continue;
        }
        functions ~= parseFunction(entry, surface);
        entry = null;
    }
    return functions;
}

private ScriptApiFunction parseFunction(string entry, string surface)
{
    ScriptApiFunction result;
    size_t open = entry.indexOf('(');
    size_t close = entry.indexOf(')');
    result.name = entry[0 .. open];
    result.surfaces = [surface];
    foreach (parameter; entry[open + 1 .. close].split(","))
    {
        parameter = parameter.strip;
        if (parameter == "...")
        {
            result.repeats = true;
            continue;
        }
        size_t colon = parameter.indexOf(':');
        string name = parameter[0 .. colon];
        bool optional = name.endsWith("?");
        result.parameters ~= ScriptApiParameter(optional ? name[0 .. $ - 1] : name,
            parameter[colon + 1 .. $].strip, optional);
    }
    string rest = entry[close + 1 .. $].strip;
    ptrdiff_t also = rest.indexOf('+');
    if (also >= 0)
    {
        result.surfaces ~= rest[also + 1 .. $].strip;
        rest = rest[0 .. also].strip;
    }
    if (rest.startsWith("->"))
    {
        result.result = rest[2 .. $].strip;
    }
    return result;
}

// `[api]` names the API a script must request for the functions under it, and `+ api` one it needs as
// well. `name?` marks a parameter that can be left out, and `...` a last parameter that can repeat.
private enum catalogText = q"CATALOG
[domain]
domain_count() -> integer
domain_at(index: integer) -> integer
domain_find(identifier: text) -> integer
domain_identifier(domain: integer) -> text
domain_state(domain: integer) -> integer
domain_simulation_time(domain: integer) -> integer
domain_set_time_scale(domain: integer, scale: number)
domain_pause(domain: integer)
domain_resume(domain: integer)

[entity]
entity_create(domain: integer) -> integer
entity_destroy(domain: integer, entity: integer)
entity_exists(domain: integer, entity: integer) -> integer
entity_activate(domain: integer, entity: integer)
entity_deactivate(domain: integer, entity: integer)
entity_count(domain: integer) -> integer
entity_name(domain: integer, entity: integer) -> text

[component]
component_attach(domain: integer, entity: integer, type: text)
component_remove(domain: integer, entity: integer, type: text)
component_has(domain: integer, entity: integer, type: text) -> integer
component_get_integer(domain: integer, entity: integer, type: text, property: text) -> integer
component_get_number(domain: integer, entity: integer, type: text, property: text) -> number
component_get_text(domain: integer, entity: integer, type: text, property: text) -> text
component_set_integer(domain: integer, entity: integer, type: text, property: text, value: integer)
component_set_number(domain: integer, entity: integer, type: text, property: text, value: number)
component_set_text(domain: integer, entity: integer, type: text, property: text, value: text)
component_get(domain: integer, entity: integer, type: text, property: text) -> value
component_set(domain: integer, entity: integer, type: text, property: text, value: value)
component_get_array(domain: integer, entity: integer, type: text, property: text) -> list
component_set_array(domain: integer, entity: integer, type: text, property: text, value: list)
component_get_map(domain: integer, entity: integer, type: text, property: text) -> map
component_set_map(domain: integer, entity: integer, type: text, property: text, value: map)
component_get_bytes(domain: integer, entity: integer, type: text, property: text) -> bytes
component_set_bytes(domain: integer, entity: integer, type: text, property: text, value: bytes)

[settings]
settings_list() -> list
settings_get(setting: text) -> map
settings_set(setting: text, value: value)
settings_stage(setting: text, value: value)
settings_apply()
settings_cancel()
settings_restore(setting: text)
settings_presets() -> list
settings_preset(preset: text, stage?: integer)
settings_set_boolean(setting: text, value: boolean)
settings_stage_boolean(setting: text, value: boolean)
settings_set_integer(setting: text, value: integer)
settings_stage_integer(setting: text, value: integer)
settings_set_number(setting: text, value: number)
settings_stage_number(setting: text, value: number)
settings_set_text(setting: text, value: text)
settings_stage_text(setting: text, value: text)

[system]
system_register(domain: integer, identifier: text, phase: text, callback: callback, options?: map)
system_unregister(domain: integer, identifier: text)
system_set_enabled(domain: integer, identifier: text, enabled: integer)

[event]
event_on(kind: text, callback: callback) -> integer
event_off(registration: integer)

[core]
timer_add(delayNanoseconds: integer, repeat: integer, callback: callback) -> integer
timer_cancel(timer: integer)
time_utc() -> integer
time_local_offset(utcMilliseconds: integer) -> integer
script_config(key: text) -> text

[packages]
package_count() -> integer
package_at(index: integer) -> text
package_kind(package: text) -> text
package_version(package: text) -> text
package_state(package: text) -> text
package_is_active(package: text) -> integer
package_is_verified(package: text) -> integer
package_active_count() -> integer
package_active_at(index: integer) -> text
package_request_activate(package: text) -> integer
package_request_deactivate(package: text) -> integer
package_set_order(packages: text) -> integer
package_save_preferences() -> integer

[persistence]
persistence_scope_count() -> integer
persistence_scope_at(index: integer) -> text
persistence_has(scope: text, key: text) -> integer
persistence_get_integer(scope: text, key: text) -> integer
persistence_get_number(scope: text, key: text) -> number
persistence_get_text(scope: text, key: text) -> text
persistence_set_integer(scope: text, key: text, value: integer) -> integer
persistence_set_number(scope: text, key: text, value: number) -> integer
persistence_set_text(scope: text, key: text, value: text) -> integer
persistence_delete(scope: text, key: text) -> integer
persistence_script_get_integer(scope: text, key: text) -> integer
persistence_script_set_integer(scope: text, key: text, value: integer) -> integer
persistence_script_get_text(scope: text, key: text) -> text
persistence_script_set_text(scope: text, key: text, value: text) -> integer
persistence_save(scope: text, save: text, category: text) -> integer
persistence_checkpoint(scope: text, save: text) -> integer
persistence_restore(scope: text, save: text) -> integer
persistence_save_count(scope: text, category: text) -> integer
persistence_save_at(scope: text, category: text, index: integer) -> text
persistence_delete_save(scope: text, save: text) -> integer
persistence_status(scope: text) -> integer
persistence_pending_count() -> integer

[session]
session_state() -> text
session_generation() -> integer
session_active_save() -> text
session_active_scope() -> text
session_has_authority() -> integer
session_start_new_game() -> integer
session_enable_domain(domain: text, enabled: integer) -> integer
session_continue_game(scope: text) -> integer
session_save_count(scope: text, category: text) -> integer
session_save_at(scope: text, category: text, index: integer) -> text
session_save_game(scope: text, save: text, displayName: text) -> integer
session_load_game(scope: text, save: text) -> integer
session_pause() -> integer
session_resume() -> integer
session_end(saveFirst: integer) -> integer
session_return_to_menu(saveFirst: integer) -> integer
session_exit(saveFirst: integer) -> integer

[resource]
resource_bytes(resource: text) -> bytes
resource_version(resource: text) -> integer

[ui]
ui_create(parent: integer, kind: text, identifier: text, text: text, minimum?: number, maximum?: number, step?:
    number) -> integer
ui_create_with_range(parent: integer, kind: text, identifier: text, text: text, minimum?: number, maximum?:
    number, step?: number) -> integer
ui_destroy(control: integer) -> integer
ui_find(identifier: text) -> integer
ui_set_locale(locale: text) -> integer
ui_locale() -> text
ui_localize(key: text, arguments?: map) -> text
ui_set_message(control: integer, key: text, arguments?: map)
ui_localized_resource(resource: text) -> text
ui_set_text(control: integer, text: text)
ui_set_value(control: integer, value: number)
ui_value(control: integer) -> number
ui_set_enabled(control: integer, enabled: integer)
ui_set_visible(control: integer, visible: integer)
ui_set_stacking_order(control: integer, order: integer)
ui_bind(control: integer, domain: integer, entity: integer, type: text, property: text, direction: text,
    activation?: value) -> integer + component
ui_unbind(binding: integer) -> integer + component
ui_create_tree(parent: integer, description: map) -> integer
ui_load_interface(definition: text, domain?: text, instance?: text, parent?: integer) -> integer
ui_destroy_interface(interface: integer) -> integer
ui_find_interface(instance: text) -> integer
ui_interface_find(interface: integer, identifier: text) -> integer
ui_interface_set_visible(interface: integer, visible: integer)
ui_interface_set_enabled(interface: integer, enabled: integer)
ui_interface_set_stacking_order(interface: integer, order: integer)
ui_interface_reload(interface: integer)
ui_text(control: integer) -> text
ui_set_selected(control: integer, selected: integer)
ui_is_selected(control: integer) -> integer
ui_set_theme(theme: text)
ui_set_animations(enabled: integer)
ui_focus(control: integer)
ui_set_accessibility(control: integer, name: text, description: text)
ui_group_create(identifier: text, policy?: text, multiple?: integer) -> integer
ui_group_add(group: integer, control: integer)
ui_group_select(group: integer, control: integer)
ui_group_selected(group: integer) -> integer
ui_group_clear(group: integer)
ui_text_set_selection(control: integer, anchor: integer, caret: integer)
ui_dropdown_set_items(control: integer, items: list)
ui_dropdown_supply(control: integer, request: integer, items: list)
ui_dropdown_select(control: integer, item: integer)
ui_dropdown_open(control: integer)
ui_dropdown_close(control: integer)
ui_dropdown_is_open(control: integer) -> integer
ui_dropdown_set_query(control: integer, query: text)
ui_modal_open(modal: integer)
ui_modal_close(modal: integer, reason?: text)
ui_modal_is_open(modal: integer) -> integer
ui_modal_add_action(modal: integer, action: integer, label: text, isDefault?: integer, isCancel?: integer,
    closes?: integer)
ui_collection_insert(control: integer, item: integer, parentItem: integer, text: text, flags?: integer)
ui_collection_update(control: integer, item: integer, parentItem: integer, text: text, flags?: integer)
ui_collection_remove(control: integer, item: integer)
ui_collection_move(control: integer, item: integer, parentItem: integer, beforeItem: integer)
ui_collection_select(control: integer, item: integer, selected: integer)
ui_collection_expand(control: integer, item: integer, expanded: integer)
ui_collection_expand_all(control: integer, expanded: integer)
ui_collection_scroll_to(control: integer, item: integer)
ui_collection_filter(control: integer, query: text)
ui_collection_sort(control: integer, ascending: integer)
ui_tabs_insert(tabs: integer, pane: integer, position: integer, label: text)
ui_tabs_remove(tabs: integer, pane: integer)
ui_tabs_move(tabs: integer, pane: integer, position: integer)
ui_tabs_select(tabs: integer, pane: integer)
ui_splitter_resize(splitter: integer, size: number)
ui_splitter_collapse(splitter: integer, first: integer)
ui_splitter_restore(splitter: integer)
ui_splitter_reset(splitter: integer)
ui_pane_set_scroll(pane: integer, x: number, y: number)
ui_progress_configure(control: integer, mode: text, state: text, value?: number, minimum?: number, maximum?:
    number, running?: integer)
ui_bind_config(control: integer, setting: text, direction: text, userPreference?: integer) -> integer
ui_set_script_value(key: text, value: number)
ui_bind_script_value(control: integer, key: text, direction: text) -> integer

[scene]
scene_path(domain: integer, entity: integer, x: number, y: number, z: number, endX: number, endY: number, endZ: number, radius: number, height: number) -> text
scene_play_animation(domain: integer, entity: integer, animation: text, loop?: integer, speed?: number)
scene_set_animation_speed(domain: integer, entity: integer, speed: number)
scene_animation_speed(domain: integer, entity: integer) -> number
scene_stop_animation(domain: integer, entity: integer)
scene_set_light_color(domain: integer, entity: integer, red: number, green: number, blue: number)
scene_particles_emit(domain: integer, entity: integer, count: integer) -> integer
scene_particles_restart(domain: integer, entity: integer)
scene_particles_clear(domain: integer, entity: integer)
scene_particles_destroy(domain: integer, entity: integer)
scene_particles_count(domain: integer, entity: integer) -> integer

[physics]
physics_force(domain: integer, entity: integer, x: number, y: number, z: number, atX: number, atY: number, atZ:
    number)
physics_impulse(domain: integer, entity: integer, x: number, y: number, z: number, atX: number, atY: number,
    atZ: number)
physics_torque(domain: integer, entity: integer, x: number, y: number, z: number)
physics_angular_impulse(domain: integer, entity: integer, x: number, y: number, z: number)
physics_raycast(domain: integer, originX: number, originY: number, originZ: number, displacementX: number,
    displacementY: number, displacementZ: number) -> integer
physics_overlap_sphere(domain: integer, x: number, y: number, z: number, radius: number) -> list
physics_sweep_sphere(domain: integer, x: number, y: number, z: number, radius: number, displacementX: number,
    displacementY: number, displacementZ: number) -> integer
physics_overlap_collider(domain: integer, entity: integer, x: number, y: number, z: number, rotationX: number,
    rotationY: number, rotationZ: number, rotationW: number) -> list
physics_sweep_collider(domain: integer, entity: integer, x: number, y: number, z: number, rotationX: number,
    rotationY: number, rotationZ: number, rotationW: number, displacementX: number, displacementY: number,
    displacementZ: number) -> integer
physics_body_state(domain: integer, entity: integer) -> list
physics_restore_body_state(domain: integer, entity: integer, state: list)

[audio]
audio_source(domain: integer, entity: integer) -> integer
audio_listener(domain: integer, entity: integer)
audio_play(source: integer)
audio_pause(source: integer)
audio_resume(source: integer)
audio_stop(source: integer)
audio_gain(source: integer, gain: number)
audio_set_pitch(source: integer, pitch: number)
audio_pitch(source: integer) -> number
audio_set_playback_rate(source: integer, rate: number)
audio_group(source: integer, group: text)
audio_group_gain(domain: integer, group: text, gain: number)
audio_looping(source: integer, looping: integer)
audio_seek(source: integer, frame: integer)
audio_state(source: integer) -> integer

[input]
input_actions() -> list
input_action_count() -> integer
input_action_at(index: integer) -> text
input_contexts() -> list
input_context_count() -> integer
input_context_at(index: integer) -> text
input_action_active(action: text, owner?: integer) -> integer
input_action_pressed(action: text, domain?: integer, owner?: integer) -> integer
input_action_released(action: text, domain?: integer, owner?: integer) -> integer
input_action_value(action: text, owner?: integer) -> number
input_action_x(action: text, owner?: integer) -> number
input_action_y(action: text, owner?: integer) -> number
input_action_state(action: text, domain?: integer, owner?: integer) -> map
input_context_activate(context: text, owner?: integer)
input_context_deactivate(context: text, owner?: integer)
input_context_is_active(context: text, owner?: integer) -> integer
input_action_set_enabled(action: text, enabled: integer)
input_action_is_enabled(action: text) -> integer
input_bindings(action?: text) -> list
input_binding_count(action?: text) -> integer
input_rebind(binding: text, deviceClass: text, controlKind: text, control: text, modifiers?: integer)
input_restore_defaults(action?: text)
input_add_binding(binding: text, action: text, context: text, deviceClass: text, controlKind: text, control:
    text, modifiers?: integer)
input_tune_binding(binding: text, sensitivity: number, deadZone: number, invert: integer, requiredModifiers:
    integer, forbiddenModifiers: integer)
input_binding_conflicts(context?: text) -> list
input_remove_binding(binding: text)
input_capture_begin(binding: text, timeoutMilliseconds?: integer, applyImmediately?: integer)
input_capture_cancel()
input_capture_state() -> map
input_devices() -> list
input_device_count() -> integer
input_device_controls(device: integer) -> list
input_device_control_count(device: integer) -> integer
input_trigger_action(action: text, value?: number, owner?: integer)

[video]
video_exists(resource: text) -> integer
video_create_timed(resource: text, domain: text, muted: integer, timing: integer) -> integer
video_speed(video: integer, speed: number)
video_loop(video: integer, enabled: integer, startNanoseconds: integer, endNanoseconds: integer)
video_create(resource: text, domain: text, muted: integer) -> integer
video_play(video: integer)
video_pause(video: integer)
video_resume(video: integer)
video_stop(video: integer)
video_restart(video: integer)
video_step(video: integer)
video_destroy(video: integer)
video_seek(video: integer, positionNanoseconds: integer)
video_advance(video: integer, nanoseconds: integer)
video_state(video: integer) -> integer
video_positionNanoseconds(video: integer) -> integer
video_durationNanoseconds(video: integer) -> integer
video_attach_texture(video: integer)
video_detach_texture(video: integer)
video_texture(video: integer) -> integer

[cutscene]
cutscene_exists(resource: text) -> integer
cutscene_start(resource: text, domain: text) -> integer
cutscene_queue(cutscene: integer, resource: text)
cutscene_pick_scene(cutscene: integer, cue: text, x: number, y: number) -> map
cutscene_pause(cutscene: integer)
cutscene_resume(cutscene: integer)
cutscene_stop(cutscene: integer)
cutscene_restart(cutscene: integer)
cutscene_skip(cutscene: integer)
cutscene_next(cutscene: integer)
cutscene_destroy(cutscene: integer)
cutscene_state(cutscene: integer) -> integer
cutscene_positionNanoseconds(cutscene: integer) -> integer
cutscene_durationNanoseconds(cutscene: integer) -> integer

[network]
network_listener() -> integer
network_service(path: text) -> integer
network_connect() -> integer
network_accept(service: integer) -> integer
network_stream_accept(session: integer) -> integer
network_session_state(session: integer) -> integer
network_session_close_code(session: integer) -> integer
network_session_close(session: integer, code: integer, reason: text) -> integer
network_stream_open(session: integer, direction: integer) -> integer
network_stream_read(stream: integer, capacity: integer) -> bytes
network_datagram_receive(session: integer) -> bytes
network_stream_write(stream: integer, bytes: bytes) -> integer
network_datagram_send(session: integer, bytes: bytes, lifetimeMilliseconds: integer) -> integer
network_session_release(session: integer) -> integer
network_stream_release(stream: integer) -> integer
network_stream_finish(stream: integer) -> integer
network_datagram_discard(session: integer) -> integer
network_datagram_max_payload(session: integer) -> integer
network_stream_reset(stream: integer, code: integer) -> integer
network_stream_cancel(stream: integer, code: integer) -> integer

[shader]
shader_set_parameter(domain: integer, entity: integer, name: text, value: number, ...)
shader_set_parameters(domain: integer, entity: integer, name: text, values: list)
shader_parameter(domain: integer, entity: integer, name: text, index?: integer) -> number
shader_set_parameter_element(domain: integer, entity: integer, name: text, index: integer, value: number)

[compute]
compute_set_parameter(workload: integer, name: text, value: number, ...)
compute_set_parameters(workload: integer, name: text, values: list)
compute_parameter(workload: integer, name: text, index?: integer) -> number
compute_dispatch(workload: integer)
math_array(operation: text, left: list, right: list) -> list
compute_set_parameter_element(workload: integer, name: text, index: integer, value: number)

[diagnostics]
diagnostics_system_info() -> text
diagnostics_export_report_as(suggestedName: text, contents: text) -> text
CATALOG";
