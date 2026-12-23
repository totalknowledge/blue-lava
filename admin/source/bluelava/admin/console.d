// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.console;

import bluelava.admin.client : AdminClient, AdminClientState;
import bluelava.admin.output : formatAdminReply;
import bluelava.admin.protocol : AdminReply, AdminStatus, adminOperationRequiresConfirmation;
import bluelava.core.persistence_model : propBool, propMap;
import bluelava.core.types : PropertyMapEntry, PropertyValue;
import bluelava.sulfur.native;
import core.stdc.string : strlen;
import std.string : fromStringz, toStringz;

private void applyAdminIcon(sulfur_window* window)
{
    import bluelava.core.builtin_resource : BuiltinResourceRoot, BuiltinResourceRootStatus,
        BuiltinResourceSearch, findBuiltinResourceRoot;
    import std.path : buildPath;
    import std.stdio : stderr;

    BuiltinResourceRoot root;
    if (findBuiltinResourceRoot(BuiltinResourceSearch.fromProcess(null), root) != BuiltinResourceRootStatus.found ||
        root.directory.length == 0)
    {
        return;
    }
    string path = buildPath(root.directory, "branding", "icon.png");
    sulfur_image* icon;
    if (sulfur_image_load_file(path.toStringz, null, &icon) != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("Unable to load the administration icon: ", path);
        return;
    }
    scope (exit) sulfur_image_destroy(icon);
    foreach (result; [sulfur_window_set_application_icon(window, icon), sulfur_window_set_title_icon(window, icon)])
    {
        if (result != SULFUR_STATUS_SUCCESS && result != SULFUR_STATUS_UNSUPPORTED)
        {
            stderr.writeln("Unable to set the administration icon: ", result);
        }
    }
}

private struct ConsoleCommand
{
    string label;
    string operation;
    ulong controlId;
}

/// Sulfur UI for a connected administration session. Buttons send the same operations as the
/// command line. Disruptive operations require the confirmation switch.
int runAdminConsole(AdminClient client, scope bool delegate() pump, uint requestTimeoutMs)
{
    sulfur_event_context* events;
    sulfur_event_loop* loop;
    sulfur_input_context* input;
    sulfur_window_context* windows;
    sulfur_window* window;
    sulfur_graphics_context* graphics;
    sulfur_ui_context* ui;
    sulfur_ui_control* resultLabel;
    sulfur_ui_switch* confirmation;
    ConsoleCommand[] commands;
    ulong pendingControl;
    bool havePending;
    int exitCode = 1;
    string failure;

    sulfur_status status = sulfur_event_context_create(null, &events);
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_event_loop_create(events, null, &loop);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_input_context_create(&input);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_window_context_create(&windows);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_window_attach_event_loop(windows, loop);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_window_attach_input(windows, input);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_window_context_get_graphics(windows, &graphics);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        sulfur_window_configuration config;
        sulfur_window_configuration_default(&config);
        config.title = "Blue Lava Administration".toStringz;
        config.app_id = "com.totalknowledge.BlueLava.Admin".toStringz;
        config.width = 960;
        config.height = 640;
        config.resizable = true;
        status = sulfur_window_create(windows, &config, &window);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            applyAdminIcon(window);
        }
    }
    sulfur_pane* pane;
    sulfur_window_information info;
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_window_get_default_pane(window, &pane);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_window_get_information(window, &info);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        sulfur_ui_configuration uiConfig;
        uiConfig.events = events;
        uiConfig.input = input;
        uiConfig.loop = loop;
        uiConfig.graphics = graphics;
        uiConfig.context_id = 1;
        uiConfig.window_id = info.id;
        uiConfig.input_priority = 100;
        uiConfig.width = info.logical_width;
        uiConfig.height = info.logical_height;
        status = sulfur_ui_context_create(&uiConfig, &ui);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        cast(void) sulfur_ui_set_theme(ui, SULFUR_UI_THEME_DARK);
        sulfur_pane_layout layout;
        layout.mode = SULFUR_PANE_LAYOUT_COLUMN;
        layout.horizontal = SULFUR_LAYOUT_STRETCH_X;
        layout.vertical = SULFUR_LAYOUT_TOP;
        layout.overflow = SULFUR_LAYOUT_SCROLL;
        layout.gap = 8;
        layout.padding = sulfur_layout_insets(16, 16, 16, 16);
        status = sulfur_pane_set_layout(pane, &layout);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = addLabel(ui, pane, "Blue Lava Server Administration", &resultLabel);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_ui_switch_create(ui, &confirmation);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        sulfur_ui_control* control = sulfur_ui_switch_control(confirmation);
        cast(void) sulfur_ui_control_set_text(control, "Confirm disruptive commands".toStringz);
        status = insertControl(pane, control);
    }
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = addCommands(ui, pane, commands);
    }
    extern(C) static sulfur_event_flow onUi(const(void)* payload, void* user)
    {
        auto command = cast(ConsoleState*) user;
        auto event = cast(const(sulfur_ui_event)*) payload;
        if (command is null || event is null || event.kind != SULFUR_UI_ACTIVATED)
        {
            return SULFUR_EVENT_CONTINUE;
        }
        command.pendingControl = event.control_id;
        command.havePending = true;
        return SULFUR_EVENT_CONTINUE;
    }
    ConsoleState state;
    sulfur_event_subscription subscription;
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = sulfur_event_on(events, &sulfur_ui_event_type, 0, &onUi, &state, &subscription);
    }
    if (status != SULFUR_STATUS_SUCCESS)
    {
        failure = sulfur_status_string(status).fromStringz.idup;
        destroyConsole(ui, window, windows, input, loop, events);
        import std.stdio : stderr;
        stderr.writeln("bluelava-admin: unable to open the Sulfur UI: ", failure);
        return 1;
    }

    state.commands = commands;
    while (client.state() == AdminClientState.ready)
    {
        if (!pump())
        {
            break;
        }
        cast(void) sulfur_event_loop_poll(loop);
        size_t dispatched;
        cast(void) sulfur_event_loop_dispatch(loop, 64, &dispatched);
        sulfur_window_information current;
        if (sulfur_window_get_information(window, &current) != SULFUR_STATUS_SUCCESS || current.close_requested)
        {
            exitCode = 0;
            break;
        }
        if (state.havePending)
        {
            state.havePending = false;
            string operation = operationFor(state.commands, state.pendingControl);
            if (operation.length != 0)
            {
                bool confirmed = sulfur_ui_switch_get_value(confirmation);
                if (adminOperationRequiresConfirmation(operation) && !confirmed)
                {
                    cast(void) sulfur_ui_control_set_text(resultLabel,
                        "Turn on confirmation before this command.".toStringz);
                }
                else
                {
                    PropertyMapEntry[] entries;
                    if (confirmed)
                    {
                        entries ~= PropertyMapEntry("confirm", propBool(true));
                    }
                    import std.datetime.systime : Clock;
                    long started = Clock.currStdTime();
                    AdminReply reply = client.request(operation, propMap(entries), {
                        cast(void) pump();
                        return (Clock.currStdTime() - started) / 10_000 < requestTimeoutMs;
                    });
                    cast(void) sulfur_ui_control_set_text(resultLabel,
                        formatAdminReply(reply, false).toStringz);
                    exitCode = reply.status == AdminStatus.success || reply.status == AdminStatus.accepted
                        ? 0 : 1;
                }
            }
        }
        render(window, pane, ui);
    }
    if (subscription != 0)
    {
        cast(void) sulfur_event_off(events, subscription);
    }
    destroyConsole(ui, window, windows, input, loop, events);
    return exitCode;
}

private struct ConsoleState
{
    ConsoleCommand[] commands;
    ulong pendingControl;
    bool havePending;
}

private string operationFor(const ConsoleCommand[] commands, ulong controlId)
{
    foreach (ref command; commands)
    {
        if (command.controlId == controlId)
        {
            return command.operation;
        }
    }
    return null;
}

private sulfur_status addCommands(sulfur_ui_context* ui, sulfur_pane* pane, ref ConsoleCommand[] commands)
{
    static immutable string[] labels = [
        "Status", "Participants", "Admission", "Domains", "Session", "Saves", "Configuration",
        "Modules", "Packages",
    ];
    static immutable string[] operations = [
        "status", "participant.list", "admission.status", "domain.list", "session.status",
        "save.list", "configuration.list", "module.list", "package.list",
    ];
    foreach (index, label; labels)
    {
        sulfur_ui_button* button;
        sulfur_status status = sulfur_ui_button_create(ui, &button);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        status = sulfur_ui_button_set_text(button, label.toStringz);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        sulfur_ui_control* control = sulfur_ui_button_control(button);
        status = insertControl(pane, control);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        commands ~= ConsoleCommand(label, operations[index], sulfur_ui_control_id(control));
    }
    return SULFUR_STATUS_SUCCESS;
}

private sulfur_status addLabel(sulfur_ui_context* ui, sulfur_pane* pane, string text,
    sulfur_ui_control** label)
{
    sulfur_status status = sulfur_ui_label_create(ui, label);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return status;
    }
    status = sulfur_ui_control_set_text(*label, text.toStringz);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return status;
    }
    return insertControl(pane, *label);
}

private sulfur_status insertControl(sulfur_pane* pane, sulfur_ui_control* control)
{
    sulfur_layout_item item;
    item.width.mode = SULFUR_LAYOUT_SIZE_FILL;
    item.width.value = 1;
    item.height.mode = SULFUR_LAYOUT_SIZE_CONTENT;
    return sulfur_pane_insert_control(pane, control, size_t.max, &item);
}

private void render(sulfur_window* window, sulfur_pane* pane, sulfur_ui_context* ui)
{
    sulfur_window_information info;
    if (sulfur_window_get_information(window, &info) != SULFUR_STATUS_SUCCESS || info.minimized)
    {
        return;
    }
    sulfur_graphics_target* target;
    if (sulfur_window_frame_begin(window, &target) != SULFUR_STATUS_SUCCESS)
    {
        return;
    }
    if (sulfur_pane_frame_begin(pane, &target) == SULFUR_STATUS_SUCCESS)
    {
        cast(void) sulfur_graphics_clear(target, sulfur_graphics_color(0.08f, 0.1f, 0.14f, 1.0f));
        cast(void) sulfur_graphics_set_orthographic(target, 0, cast(float) info.logical_width, 0,
            cast(float) info.logical_height);
        cast(void) sulfur_ui_render(ui, target, info.display_scale);
        cast(void) sulfur_pane_frame_end(pane);
    }
    bool presented;
    cast(void) sulfur_window_frame_present(window, &presented);
}

private void destroyConsole(sulfur_ui_context* ui, sulfur_window* window, sulfur_window_context* windows,
    sulfur_input_context* input, sulfur_event_loop* loop, sulfur_event_context* events)
{
    if (ui !is null)
    {
        sulfur_ui_context_destroy(ui);
    }
    if (window !is null)
    {
        sulfur_window_destroy(window);
    }
    if (windows !is null)
    {
        if (input !is null)
        {
            cast(void) sulfur_window_detach_input(windows);
        }
        if (loop !is null)
        {
            cast(void) sulfur_window_detach_event_loop(windows);
        }
        sulfur_window_context_destroy(windows);
    }
    if (input !is null)
    {
        sulfur_input_context_destroy(input);
    }
    if (loop !is null)
    {
        sulfur_event_loop_destroy(loop);
    }
    if (events !is null)
    {
        sulfur_event_context_destroy(events);
    }
}
