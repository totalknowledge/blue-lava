// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.script;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.scripting;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.ui.api;
import bluelava.modules.ui.binding;
import bluelava.modules.ui.events;
import bluelava.modules.ui.manager : UiInstantiateOptions, UiInterfaceManager;
import bluelava.sulfur.native;
import std.conv : ConvException, to;
import std.json : JSONValue;
import std.math : trunc;

private enum stackingOrderError = "a stacking order must be a whole number from " ~
    to!string(-uiStackingOrderLimit) ~ " to " ~ to!string(uiStackingOrderLimit);

/// UI surface of the script API: scripts load stored UI definitions, build controls and nested
/// hierarchies dynamically, control selection groups, text fields, dropdowns, modals, collections,
/// pane decorations, progress, and bindings, and subscribe to typed UI events.
final class ScriptUiApi
{
    private EngineContext engine;
    private UiCapability ui;
    private UiBindings bindings;
    private UiInterfaceManager manager;
    private UiControlHandle[] ownedControls;
    private UiInterfaceHandle[] ownedInterfaces;
    private UiSelectionGroupHandle[] ownedGroups;

    this(EngineContext engine, UiCapability capability, UiBindings uiBindings,
        UiInterfaceManager uiManager = null)
    {
        this.engine = engine;
        ui = capability;
        bindings = uiBindings;
        manager = uiManager;
        if (manager !is null && bindings !is null)
            manager.addBoundTexts(bindings);
    }

    void release()
    {
        if (bindings !is null)
        {
            if (manager !is null)
                manager.removeBoundTexts(bindings);
            bindings.destroy();
        }
        if (manager !is null)
        {
            foreach_reverse (iface; ownedInterfaces)
                cast(void) manager.destroyInterface(iface);
        }
        ownedInterfaces = null;
        foreach_reverse (control; ownedControls)
            ui.destroyControl(control);
        ownedControls = null;
        foreach_reverse (group; ownedGroups)
            ui.destroySelectionGroup(group);
        ownedGroups = null;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        return [
            // Existing functions (100% preserved)
            ScriptFunction(ScriptApiSurface.ui, "ui_create", null,
                &scriptCallTrampoline!(ScriptUiApi, "create", "ui_create"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64],
                    SULFUR_EMBED_I64)),
            ScriptFunction(ScriptApiSurface.ui, "ui_create_with_range",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64],
                    SULFUR_EMBED_I64, 3),
                &scriptCallTrampoline!(ScriptUiApi, "create", "ui_create_with_range"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_destroy",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "destroy", "ui_destroy"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_find",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "find", "ui_find"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_locale",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "setLocale", "ui_set_locale"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_locale",
                new ScriptSignature([], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptUiApi, "locale", "ui_locale"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_localize",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_MAP], SULFUR_EMBED_STRING, 1),
                &scriptCallTrampoline!(ScriptUiApi, "localize", "ui_localize"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_message",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_MAP],
                    SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptUiApi, "setMessage", "ui_set_message"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_localized_resource",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptUiApi, "localizedResource", "ui_localized_resource"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_text",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "setText", "ui_set_text"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_value",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptUiApi, "setValue", "ui_set_value"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_value",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_F64),
                &scriptCallTrampoline!(ScriptUiApi, "value", "ui_value"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_enabled",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setEnabled", "ui_set_enabled"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_visible",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setVisible", "ui_set_visible"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_stacking_order",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setStackingOrder", "ui_set_stacking_order"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_bind", null,
                &scriptCallTrampoline!(ScriptUiApi, "bind", "ui_bind"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                null, [ScriptApiSurface.component]),
            ScriptFunction(ScriptApiSurface.ui, "ui_unbind",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "unbind", "ui_unbind"), self,
                null, null, [ScriptApiSurface.component]),

            // Nested tree creation from portable map
            ScriptFunction(ScriptApiSurface.ui, "ui_create_tree",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_MAP], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "createTree", "ui_create_tree"), self),

            // Stored UI definitions & interface lifecycle
            ScriptFunction(ScriptApiSurface.ui, "ui_load_interface",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_I64], SULFUR_EMBED_I64, 3),
                &scriptCallTrampoline!(ScriptUiApi, "loadInterface", "ui_load_interface"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_destroy_interface",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "destroyInterface", "ui_destroy_interface"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_find_interface",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "findInterface", "ui_find_interface"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_interface_find",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "interfaceFind", "ui_interface_find"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_interface_set_visible",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "interfaceSetVisible", "ui_interface_set_visible"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_interface_set_enabled",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "interfaceSetEnabled", "ui_interface_set_enabled"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_interface_set_stacking_order",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "interfaceSetStackingOrder",
                    "ui_interface_set_stacking_order"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_interface_reload",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "interfaceReload", "ui_interface_reload"), self),

            // Common properties, theme, focus, selection
            ScriptFunction(ScriptApiSurface.ui, "ui_text",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptUiApi, "getText", "ui_text"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_selected",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setSelected", "ui_set_selected"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_is_selected",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "getSelected", "ui_is_selected"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_theme",
                new ScriptSignature([SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "setTheme", "ui_set_theme"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_animations",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setAnimations", "ui_set_animations"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_focus",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "focus", "ui_focus"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_accessibility",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "setAccessibility", "ui_set_accessibility"), self),

            // Selection groups
            ScriptFunction(ScriptApiSurface.ui, "ui_group_create",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_I64],
                    SULFUR_EMBED_I64, 2),
                &scriptCallTrampoline!(ScriptUiApi, "groupCreate", "ui_group_create"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_group_add",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "groupAdd", "ui_group_add"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_group_select",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "groupSelect", "ui_group_select"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_group_selected",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "groupSelected", "ui_group_selected"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_group_clear",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "groupClear", "ui_group_clear"), self),

            // Text fields
            ScriptFunction(ScriptApiSurface.ui, "ui_text_set_selection",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "textSetSelection", "ui_text_set_selection"), self),

            // Dropdowns & async typeahead
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_set_items",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_ARRAY]),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownSetItems", "ui_dropdown_set_items"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_supply",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_ARRAY]),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownSupply", "ui_dropdown_supply"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_select",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownSelect", "ui_dropdown_select"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_open",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownOpen", "ui_dropdown_open"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_close",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownClose", "ui_dropdown_close"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_is_open",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownIsOpen", "ui_dropdown_is_open"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_dropdown_set_query",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "dropdownSetQuery", "ui_dropdown_set_query"), self),

            // Modals
            ScriptFunction(ScriptApiSurface.ui, "ui_modal_open",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "modalOpen", "ui_modal_open"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_modal_close",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptUiApi, "modalClose", "ui_modal_close"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_modal_is_open",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "modalIsOpen", "ui_modal_is_open"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_modal_add_action",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 3),
                &scriptCallTrampoline!(ScriptUiApi, "modalAddAction", "ui_modal_add_action"), self),

            // Collections (lists & lazy trees)
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_insert",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptUiApi, "collectionInsert", "ui_collection_insert"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_update",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptUiApi, "collectionUpdate", "ui_collection_update"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_remove",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionRemove", "ui_collection_remove"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_move",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionMove", "ui_collection_move"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_select",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionSelect", "ui_collection_select"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_expand",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionExpand", "ui_collection_expand"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_expand_all",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionExpandAll", "ui_collection_expand_all"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_scroll_to",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionScrollTo", "ui_collection_scroll_to"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_filter",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionFilter", "ui_collection_filter"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_collection_sort",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "collectionSort", "ui_collection_sort"), self),

            // Pane decorations (tabs, splitters, scrollbars)
            ScriptFunction(ScriptApiSurface.ui, "ui_tabs_insert",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "tabsInsert", "ui_tabs_insert"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_tabs_remove",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "tabsRemove", "ui_tabs_remove"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_tabs_move",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "tabsMove", "ui_tabs_move"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_tabs_select",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "tabsSelect", "ui_tabs_select"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_splitter_resize",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptUiApi, "splitterResize", "ui_splitter_resize"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_splitter_collapse",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "splitterCollapse", "ui_splitter_collapse"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_splitter_restore",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "splitterRestore", "ui_splitter_restore"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_splitter_reset",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "splitterReset", "ui_splitter_reset"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_pane_set_scroll",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptUiApi, "paneSetScroll", "ui_pane_set_scroll"), self),

            // Progress & config/script bindings
            ScriptFunction(ScriptApiSurface.ui, "ui_progress_configure",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_I64],
                    SULFUR_EMBED_NULL, 4),
                &scriptCallTrampoline!(ScriptUiApi, "progressConfigure", "ui_progress_configure"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_bind_config",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_I64], SULFUR_EMBED_I64, 1),
                &scriptCallTrampoline!(ScriptUiApi, "bindConfig", "ui_bind_config"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_script_value",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptUiApi, "setScriptValue", "ui_set_script_value"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_bind_script_value",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING],
                    SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "bindScriptValue", "ui_bind_script_value"), self),
        ];
    }

    // -------------------------------------------------------------------------
    // Preserved original methods
    // -------------------------------------------------------------------------

    sulfur_status create(ref ScriptCall call)
    {
        if (call.arguments.length < 4 || call.arguments.length > 7)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 4 to 7 arguments");
        long parent;
        string kindName;
        UiControlDescription description;
        if (!call.integer(0, parent) || !call.text(1, kindName) || !call.text(2, description.identifier) ||
            !call.text(3, description.text))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        try
            description.kind = to!UiControlKind(kindName);
        catch (ConvException)
            return call.failRuntime("unknown control kind " ~ kindName);
        if ((call.arguments.length > 4 && call.arguments[4].kind != SULFUR_EMBED_NULL &&
                !call.floating(4, description.minimum)) ||
            (call.arguments.length > 5 && call.arguments[5].kind != SULFUR_EMBED_NULL &&
                !call.floating(5, description.maximum)) ||
            (call.arguments.length > 6 && call.arguments[6].kind != SULFUR_EMBED_NULL &&
                !call.floating(6, description.step)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length > 4)
            description.value = description.minimum;
        if (parent < 0)
            return call.failRuntime("parent must be 0 or a control");
        UiControlHandle control;
        UiFailure failure;
        if (ui.createControl(UiControlHandle(cast(ulong) parent), description, control, failure) !=
            UiStatus.success)
            return call.failRuntime(failure.describe());
        ownedControls ~= control;
        return call.returnInteger(cast(long) control.value);
    }

    sulfur_status destroy(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        foreach (binding; bindings.bindingsOf(control))
            bindings.unbind(binding);
        return call.returnInteger(ui.destroyControl(control) ? 1 : 0);
    }

    sulfur_status find(ref ScriptCall call)
    {
        string identifier;
        if (!call.expectArguments(1) || !call.text(0, identifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) ui.findControl(identifier).value);
    }

    sulfur_status setLocale(ref ScriptCall call)
    {
        string locale;
        if (!call.expectArguments(1) || !call.text(0, locale))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(manager !is null && manager.setLocale(locale) ? 1 : 0);
    }

    sulfur_status locale(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return returnString(call, manager !is null ? manager.locale() : "");
    }

    sulfur_status localize(ref ScriptCall call)
    {
        string key;
        JSONValue[string] arguments;
        if (!messageArguments(call, 0, key, arguments))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return returnString(call, manager.localize(key, arguments));
    }

    sulfur_status setMessage(ref ScriptCall call)
    {
        UiControlHandle control;
        string key;
        JSONValue[string] arguments;
        if (!messageArguments(call, 1, key, arguments) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return uiResult(call, manager.setMessage(control, key, arguments));
    }

    sulfur_status localizedResource(ref ScriptCall call)
    {
        string resource;
        if (!call.expectArguments(1) || !call.text(0, resource))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return returnString(call, manager !is null ? manager.localizedResource(resource) : resource);
    }

    /// Reads a message key at `first` and an optional map of text and numbers after it.
    private static bool messageArguments(ref ScriptCall call, size_t first, out string key,
        out JSONValue[string] arguments)
    {
        if (call.arguments.length != first + 1 && !call.expectArguments(first + 2))
            return false;
        if (!call.text(first, key))
            return false;
        if (call.arguments.length == first + 1 || call.arguments[first + 1].kind == SULFUR_EMBED_NULL)
            return true;
        const values = call.arguments[first + 1];
        if (values.kind != SULFUR_EMBED_MAP)
        {
            cast(void) call.fail(SULFUR_EMBED_ERROR_CONVERSION, "message arguments must be a map");
            return false;
        }
        foreach (i; 0 .. values.as.map.count)
        {
            const pair = values.as.map.items[i];
            string name = pair.key !is null ? pair.key[0 .. pair.key_size].idup : "";
            const value = pair.value;
            switch (value.kind)
            {
            case SULFUR_EMBED_STRING:
                arguments[name] = value.as.string.data !is null
                    ? value.as.string.data[0 .. value.as.string.size].idup : "";
                break;
            case SULFUR_EMBED_I64: arguments[name] = cast(long) value.as.i64; break;
            case SULFUR_EMBED_U64: arguments[name] = cast(ulong) value.as.u64; break;
            case SULFUR_EMBED_F64: arguments[name] = cast(double) value.as.f64; break;
            default:
                cast(void) call.fail(SULFUR_EMBED_ERROR_CONVERSION,
                    "message argument '" ~ name ~ "' must be text or a number");
                return false;
            }
        }
        return true;
    }

    sulfur_status setText(ref ScriptCall call)
    {
        UiControlHandle control;
        string text;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !call.text(1, text))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setText(control, text));
    }

    sulfur_status setValue(ref ScriptCall call)
    {
        UiControlHandle control;
        double number;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !call.floating(1, number))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setValue(control, number));
    }

    sulfur_status value(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        double number;
        UiStatus status = ui.value(control, number);
        if (status != UiStatus.success)
            return uiResult(call, status);
        return call.returnFloat(number);
    }

    sulfur_status setEnabled(ref ScriptCall call)
    {
        UiControlHandle control;
        long enabled;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !flag(call, 1, enabled))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setEnabled(control, enabled != 0));
    }

    sulfur_status setVisible(ref ScriptCall call)
    {
        UiControlHandle control;
        long visible;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !flag(call, 1, visible))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setVisible(control, visible != 0));
    }

    sulfur_status setStackingOrder(ref ScriptCall call)
    {
        UiControlHandle control;
        int order;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !stackingArgument(call, 1, order))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto stacking = cast(UiControlStacking) ui;
        return uiResult(call, stacking is null ? UiStatus.unsupportedOperation
            : stacking.setStackingOrder(control, order));
    }

    sulfur_status bind(ref ScriptCall call)
    {
        if (call.arguments.length != 6 && call.arguments.length != 7)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 6 or 7 arguments");
        UiBindingDescription description;
        ulong domainId;
        long entity;
        string direction;
        if (!controlArgument(call, 0, description.control) || !call.identifier(1, domainId) ||
            !call.integer(2, entity) || !call.text(3, description.target.componentType) ||
            !call.text(4, description.target.property) || !call.text(5, direction))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        try
            description.direction = to!UiBindingDirection(direction);
        catch (ConvException)
            return call.failRuntime("unknown binding direction " ~ direction);
        if (entity <= 0)
            return call.failRuntime("entity must be a positive identifier");
        description.target.entity = cast(ulong) entity;
        if (!domainIdentifier(call, domainId, description.target.domainIdentifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length == 7 &&
            !activationArgument(call, 6, description.target, description.activationValue))
            return SULFUR_STATUS_INVALID_ARGUMENT;

        UiBindingHandle binding;
        UiBindingStatus status = bindings.bind(description, binding);
        if (status != UiBindingStatus.success)
            return call.failRuntime(to!string(status));
        return call.returnInteger(cast(long) binding.value);
    }

    sulfur_status unbind(ref ScriptCall call)
    {
        ulong binding;
        if (!call.expectArguments(1) || !call.identifier(0, binding))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(bindings.unbind(UiBindingHandle(binding)) ? 1 : 0);
    }

    // -------------------------------------------------------------------------
    // Nested tree creation from portable map
    // -------------------------------------------------------------------------

    sulfur_status createTree(ref ScriptCall call)
    {
        long parent;
        if (!call.expectArguments(2) || !call.integer(0, parent))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (parent < 0)
            return call.failRuntime("parent must be 0 or a control");
        UiControlDescription desc;
        string err;
        if (!parseControlMap(call.arguments[1], desc, err))
            return call.failRuntime(err);
        UiControlHandle control;
        UiFailure failure;
        if (ui.createControl(UiControlHandle(cast(ulong) parent), desc, control, failure) != UiStatus.success)
            return call.failRuntime(failure.describe());
        ownedControls ~= control;
        return call.returnInteger(cast(long) control.value);
    }

    // -------------------------------------------------------------------------
    // Stored UI definitions & interface instances
    // -------------------------------------------------------------------------

    sulfur_status loadInterface(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 4)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 to 4 arguments");
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        string defRes;
        if (!call.text(0, defRes))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        UiInstantiateOptions opts;
        if (call.arguments.length >= 2 && call.arguments[1].kind != SULFUR_EMBED_NULL &&
            !call.text(1, opts.domainIdentifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length >= 3 && call.arguments[2].kind != SULFUR_EMBED_NULL &&
            !call.text(2, opts.instanceIdentifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length >= 4 && call.arguments[3].kind != SULFUR_EMBED_NULL)
        {
            long parentId;
            if (!call.integer(3, parentId) || parentId < 0)
                return call.failRuntime("parent must be 0 or a control");
            opts.parent = UiControlHandle(cast(ulong) parentId);
        }
        UiInterfaceHandle iface;
        UiFailure failure;
        if (manager.instantiateResource(defRes, opts, iface, failure) != UiStatus.success)
            return call.failRuntime(failure.describe());
        ownedInterfaces ~= iface;
        return call.returnInteger(cast(long) iface.value);
    }

    sulfur_status destroyInterface(ref ScriptCall call)
    {
        ulong iface;
        if (!call.expectArguments(1) || !call.identifier(0, iface))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return call.returnInteger(manager.destroyInterface(UiInterfaceHandle(iface)) ? 1 : 0);
    }

    sulfur_status findInterface(ref ScriptCall call)
    {
        string instanceId;
        if (!call.expectArguments(1) || !call.text(0, instanceId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return call.returnInteger(cast(long) manager.findInterface(instanceId).value);
    }

    sulfur_status interfaceFind(ref ScriptCall call)
    {
        ulong iface;
        string localId;
        if (!call.expectArguments(2) || !call.identifier(0, iface) || !call.text(1, localId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return call.returnInteger(
            cast(long) manager.findControlInInterface(UiInterfaceHandle(iface), localId).value);
    }

    sulfur_status interfaceSetVisible(ref ScriptCall call)
    {
        ulong iface;
        long vis;
        if (!call.expectArguments(2) || !call.identifier(0, iface) || !flag(call, 1, vis))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return uiResult(call, manager.setInterfaceVisible(UiInterfaceHandle(iface), vis != 0));
    }

    sulfur_status interfaceSetStackingOrder(ref ScriptCall call)
    {
        ulong iface;
        int order;
        if (!call.expectArguments(2) || !call.identifier(0, iface) || !stackingArgument(call, 1, order))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return uiResult(call, manager.setInterfaceStackingOrder(UiInterfaceHandle(iface), order));
    }

    sulfur_status interfaceSetEnabled(ref ScriptCall call)
    {
        ulong iface;
        long en;
        if (!call.expectArguments(2) || !call.identifier(0, iface) || !flag(call, 1, en))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        return uiResult(call, manager.setInterfaceEnabled(UiInterfaceHandle(iface), en != 0));
    }

    sulfur_status interfaceReload(ref ScriptCall call)
    {
        ulong iface;
        if (!call.expectArguments(1) || !call.identifier(0, iface))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (manager is null)
            return call.failRuntime("UI interface manager is unavailable");
        UiFailure failure;
        if (manager.reloadInterface(UiInterfaceHandle(iface), failure) != UiStatus.success)
            return call.failRuntime(failure.describe());
        return call.returnNothing();
    }

    // -------------------------------------------------------------------------
    // Common properties, selection groups, text fields, dropdowns, modals, collections, panes, progress
    // -------------------------------------------------------------------------

    sulfur_status getText(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        string outText;
        auto st = ui.text(control, outText);
        if (st != UiStatus.success)
            return uiResult(call, st);
        return returnString(call, outText);
    }

    sulfur_status setSelected(ref ScriptCall call)
    {
        UiControlHandle control;
        long sel;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !flag(call, 1, sel))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setSelected(control, sel != 0));
    }

    sulfur_status getSelected(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        bool sel;
        auto st = ui.isSelected(control, sel);
        if (st != UiStatus.success)
            return uiResult(call, st);
        return call.returnInteger(sel ? 1 : 0);
    }

    sulfur_status setTheme(ref ScriptCall call)
    {
        string themeStr;
        if (!call.expectArguments(1) || !call.text(0, themeStr))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        UiTheme theme;
        try
            theme = to!UiTheme(themeStr);
        catch (ConvException)
            return call.failRuntime("unknown theme '" ~ themeStr ~ "'");
        return uiResult(call, ui.setTheme(theme));
    }

    sulfur_status setAnimations(ref ScriptCall call)
    {
        long en;
        if (!call.expectArguments(1) || !flag(call, 0, en))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setAnimationsEnabled(en != 0));
    }

    sulfur_status focus(ref ScriptCall call)
    {
        long raw;
        if (!call.expectArguments(1) || !call.integer(0, raw) || raw < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.focusControl(UiControlHandle(cast(ulong) raw)));
    }

    sulfur_status setAccessibility(ref ScriptCall call)
    {
        UiControlHandle control;
        string name, desc;
        if (!call.expectArguments(3) || !controlArgument(call, 0, control) ||
            !call.text(1, name) || !call.text(2, desc))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setAccessibility(control, name, desc));
    }

    sulfur_status groupCreate(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 3)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 to 3 arguments");
        UiSelectionGroupDescription desc;
        if (!call.text(0, desc.identifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length >= 2 && call.arguments[1].kind != SULFUR_EMBED_NULL)
        {
            string policyStr;
            if (!call.text(1, policyStr))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            try
                desc.policy = to!UiSelectionPolicy(policyStr);
            catch (ConvException)
                return call.failRuntime("unknown selection policy '" ~ policyStr ~ "'");
        }
        if (call.arguments.length >= 3 && call.arguments[2].kind != SULFUR_EMBED_NULL)
        {
            long mult;
            if (!flag(call, 2, mult))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            desc.multiple = mult != 0;
        }
        UiSelectionGroupHandle handle;
        UiFailure failure;
        if (ui.createSelectionGroup(desc, handle, failure) != UiStatus.success)
            return call.failRuntime(failure.describe());
        ownedGroups ~= handle;
        return call.returnInteger(cast(long) handle.value);
    }

    sulfur_status groupAdd(ref ScriptCall call)
    {
        ulong groupId;
        UiControlHandle control;
        if (!call.expectArguments(2) || !call.identifier(0, groupId) || !controlArgument(call, 1, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.addToSelectionGroup(UiSelectionGroupHandle(groupId), control));
    }

    sulfur_status groupSelect(ref ScriptCall call)
    {
        ulong groupId;
        UiControlHandle control;
        if (!call.expectArguments(2) || !call.identifier(0, groupId) || !controlArgument(call, 1, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.selectInGroup(UiSelectionGroupHandle(groupId), control));
    }

    sulfur_status groupSelected(ref ScriptCall call)
    {
        ulong groupId;
        if (!call.expectArguments(1) || !call.identifier(0, groupId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) ui.groupSelectedControl(UiSelectionGroupHandle(groupId)).value);
    }

    sulfur_status groupClear(ref ScriptCall call)
    {
        ulong groupId;
        if (!call.expectArguments(1) || !call.identifier(0, groupId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.clearSelectionGroup(UiSelectionGroupHandle(groupId)));
    }

    sulfur_status textSetSelection(ref ScriptCall call)
    {
        UiControlHandle control;
        long anchor, caret;
        if (!call.expectArguments(3) || !controlArgument(call, 0, control) ||
            !call.integer(1, anchor) || !call.integer(2, caret) || anchor < 0 || caret < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setTextSelection(control, cast(size_t) anchor, cast(size_t) caret));
    }

    sulfur_status dropdownSetItems(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        UiDropdownItem[] items;
        string err;
        if (!parseDropdownItems(call.arguments[1], items, err))
            return call.failRuntime(err);
        return uiResult(call, ui.setDropdownItems(control, items));
    }

    sulfur_status dropdownSupply(ref ScriptCall call)
    {
        UiControlHandle control;
        ulong requestId;
        if (!call.expectArguments(3) || !controlArgument(call, 0, control) ||
            !call.identifier(1, requestId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        UiDropdownItem[] items;
        string err;
        if (!parseDropdownItems(call.arguments[2], items, err))
            return call.failRuntime(err);
        return uiResult(call, ui.supplyDropdownItems(control, requestId, items));
    }

    sulfur_status dropdownSelect(ref ScriptCall call)
    {
        UiControlHandle control;
        long itemId;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) ||
            !call.integer(1, itemId) || itemId < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.selectDropdownItem(control, cast(ulong) itemId));
    }

    sulfur_status dropdownOpen(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.openDropdown(control));
    }

    sulfur_status dropdownClose(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.closeDropdown(control));
    }

    sulfur_status dropdownIsOpen(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(ui.isDropdownOpen(control) ? 1 : 0);
    }

    sulfur_status dropdownSetQuery(ref ScriptCall call)
    {
        UiControlHandle control;
        string query;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !call.text(1, query))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setDropdownQuery(control, query));
    }

    sulfur_status modalOpen(ref ScriptCall call)
    {
        UiControlHandle modal;
        if (!call.expectArguments(1) || !controlArgument(call, 0, modal))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.openModal(modal));
    }

    sulfur_status modalClose(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        UiControlHandle modal;
        if (!controlArgument(call, 0, modal))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        UiModalCloseReason reason = UiModalCloseReason.programmatic;
        if (call.arguments.length == 2 && call.arguments[1].kind != SULFUR_EMBED_NULL)
        {
            string reasonStr;
            if (!call.text(1, reasonStr))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            try
                reason = to!UiModalCloseReason(reasonStr);
            catch (ConvException)
                return call.failRuntime("unknown modal close reason '" ~ reasonStr ~ "'");
        }
        return uiResult(call, ui.closeModal(modal, reason));
    }

    sulfur_status modalIsOpen(ref ScriptCall call)
    {
        UiControlHandle modal;
        if (!call.expectArguments(1) || !controlArgument(call, 0, modal))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(ui.isModalOpen(modal) ? 1 : 0);
    }

    sulfur_status modalAddAction(ref ScriptCall call)
    {
        if (call.arguments.length < 3 || call.arguments.length > 6)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 3 to 6 arguments");
        UiControlHandle modal;
        ulong actionId;
        UiModalActionDescription desc;
        if (!controlArgument(call, 0, modal) || !call.identifier(1, actionId) || !call.text(2, desc.label))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        desc.id = actionId;
        long f;
        if (call.arguments.length >= 4 && call.arguments[3].kind != SULFUR_EMBED_NULL && flag(call, 3, f))
            desc.defaultAction = f != 0;
        if (call.arguments.length >= 5 && call.arguments[4].kind != SULFUR_EMBED_NULL && flag(call, 4, f))
            desc.cancel = f != 0;
        if (call.arguments.length >= 6 && call.arguments[5].kind != SULFUR_EMBED_NULL && flag(call, 5, f))
            desc.closes = f != 0;
        return uiResult(call, ui.addModalAction(modal, desc));
    }

    sulfur_status collectionInsert(ref ScriptCall call) { return collectionMutate(call, true); }
    sulfur_status collectionUpdate(ref ScriptCall call) { return collectionMutate(call, false); }

    private sulfur_status collectionMutate(ref ScriptCall call, bool insert)
    {
        if (call.arguments.length < 4 || call.arguments.length > 5)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 4 or 5 arguments");
        UiControlHandle col;
        ulong itemId;
        long parentId;
        UiCollectionItem item;
        if (!controlArgument(call, 0, col) || !call.identifier(1, itemId) ||
            !call.integer(2, parentId) || parentId < 0 || !call.text(3, item.text))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        item.id = itemId;
        item.parentId = cast(ulong) parentId;
        if (call.arguments.length == 5 && call.arguments[4].kind != SULFUR_EMBED_NULL)
        {
            long flags;
            if (!call.integer(4, flags) || flags < 0)
                return SULFUR_STATUS_INVALID_ARGUMENT;
            item.flags = cast(uint) flags;
        }
        return uiResult(call, insert ? ui.insertCollectionItem(col, item) : ui.updateCollectionItem(col, item));
    }

    sulfur_status collectionRemove(ref ScriptCall call)
    {
        UiControlHandle col;
        ulong itemId;
        if (!call.expectArguments(2) || !controlArgument(call, 0, col) || !call.identifier(1, itemId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.removeCollectionItem(col, itemId));
    }

    sulfur_status collectionMove(ref ScriptCall call)
    {
        UiControlHandle col;
        ulong itemId;
        long parentId, beforeId;
        if (!call.expectArguments(4) || !controlArgument(call, 0, col) || !call.identifier(1, itemId) ||
            !call.integer(2, parentId) || !call.integer(3, beforeId) || parentId < 0 || beforeId < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.moveCollectionItem(col, itemId, cast(ulong) parentId, cast(ulong) beforeId));
    }

    sulfur_status collectionSelect(ref ScriptCall call)
    {
        UiControlHandle col;
        ulong itemId;
        long sel;
        if (!call.expectArguments(3) || !controlArgument(call, 0, col) || !call.identifier(1, itemId) ||
            !flag(call, 2, sel))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.selectCollectionItem(col, itemId, sel != 0));
    }

    sulfur_status collectionExpand(ref ScriptCall call)
    {
        UiControlHandle col;
        ulong itemId;
        long exp;
        if (!call.expectArguments(3) || !controlArgument(call, 0, col) || !call.identifier(1, itemId) ||
            !flag(call, 2, exp))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.expandCollectionItem(col, itemId, exp != 0));
    }

    sulfur_status collectionExpandAll(ref ScriptCall call)
    {
        UiControlHandle col;
        long exp;
        if (!call.expectArguments(2) || !controlArgument(call, 0, col) || !flag(call, 1, exp))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.expandAllCollectionItems(col, exp != 0));
    }

    sulfur_status collectionScrollTo(ref ScriptCall call)
    {
        UiControlHandle col;
        ulong itemId;
        if (!call.expectArguments(2) || !controlArgument(call, 0, col) || !call.identifier(1, itemId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.scrollCollectionToItem(col, itemId));
    }

    sulfur_status collectionFilter(ref ScriptCall call)
    {
        UiControlHandle col;
        string query;
        if (!call.expectArguments(2) || !controlArgument(call, 0, col) || !call.text(1, query))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.filterCollection(col, query));
    }

    sulfur_status collectionSort(ref ScriptCall call)
    {
        UiControlHandle col;
        long asc;
        if (!call.expectArguments(2) || !controlArgument(call, 0, col) || !flag(call, 1, asc))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.sortCollection(col, asc != 0));
    }

    sulfur_status tabsInsert(ref ScriptCall call)
    {
        UiControlHandle tabs, childPane;
        long pos;
        UiTabItemConfig cfg;
        if (!call.expectArguments(4) || !controlArgument(call, 0, tabs) || !controlArgument(call, 1, childPane) ||
            !call.integer(2, pos) || pos < 0 || !call.text(3, cfg.label))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.insertTab(tabs, childPane, cast(size_t) pos, cfg));
    }

    sulfur_status tabsRemove(ref ScriptCall call)
    {
        UiControlHandle tabs, childPane;
        if (!call.expectArguments(2) || !controlArgument(call, 0, tabs) || !controlArgument(call, 1, childPane))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.removeTab(tabs, childPane));
    }

    sulfur_status tabsMove(ref ScriptCall call)
    {
        UiControlHandle tabs, childPane;
        long pos;
        if (!call.expectArguments(3) || !controlArgument(call, 0, tabs) || !controlArgument(call, 1, childPane) ||
            !call.integer(2, pos) || pos < 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.moveTab(tabs, childPane, cast(size_t) pos));
    }

    sulfur_status tabsSelect(ref ScriptCall call)
    {
        UiControlHandle tabs, childPane;
        if (!call.expectArguments(2) || !controlArgument(call, 0, tabs) || !controlArgument(call, 1, childPane))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.selectTab(tabs, childPane));
    }

    sulfur_status splitterResize(ref ScriptCall call)
    {
        UiControlHandle splitter;
        double size;
        if (!call.expectArguments(2) || !controlArgument(call, 0, splitter) || !call.floating(1, size))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.resizeSplitter(splitter, size));
    }

    sulfur_status splitterCollapse(ref ScriptCall call)
    {
        UiControlHandle splitter;
        long first;
        if (!call.expectArguments(2) || !controlArgument(call, 0, splitter) || !flag(call, 1, first))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.collapseSplitter(splitter, first != 0));
    }

    sulfur_status splitterRestore(ref ScriptCall call)
    {
        UiControlHandle splitter;
        if (!call.expectArguments(1) || !controlArgument(call, 0, splitter))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.restoreSplitter(splitter));
    }

    sulfur_status splitterReset(ref ScriptCall call)
    {
        UiControlHandle splitter;
        if (!call.expectArguments(1) || !controlArgument(call, 0, splitter))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.resetSplitter(splitter));
    }

    sulfur_status paneSetScroll(ref ScriptCall call)
    {
        UiControlHandle pane;
        double x, y;
        if (!call.expectArguments(3) || !controlArgument(call, 0, pane) ||
            !call.floating(1, x) || !call.floating(2, y))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setPaneScroll(pane, x, y));
    }

    sulfur_status progressConfigure(ref ScriptCall call)
    {
        if (call.arguments.length < 3 || call.arguments.length > 7)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 3 to 7 arguments");
        UiControlHandle control;
        string modeStr, stateStr;
        if (!controlArgument(call, 0, control) || !call.text(1, modeStr) || !call.text(2, stateStr))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        UiProgressConfig cfg;
        cast(void) ui.progressConfig(control, cfg);
        try
        {
            cfg.mode = to!UiProgressMode(modeStr);
            cfg.state = to!UiProgressState(stateStr);
        }
        catch (ConvException)
        {
            return call.failRuntime("unknown progress mode or state");
        }
        if (call.arguments.length >= 4 && call.arguments[3].kind != SULFUR_EMBED_NULL && !call.floating(3, cfg.value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length >= 5 && call.arguments[4].kind != SULFUR_EMBED_NULL && !call.floating(4, cfg.minimum))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length >= 6 && call.arguments[5].kind != SULFUR_EMBED_NULL && !call.floating(5, cfg.maximum))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (call.arguments.length >= 7 && call.arguments[6].kind != SULFUR_EMBED_NULL)
        {
            long run;
            if (!flag(call, 6, run))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            cfg.running = run != 0;
        }
        return uiResult(call, ui.configureProgress(control, cfg));
    }

    sulfur_status bindConfig(ref ScriptCall call)
    {
        if (call.arguments.length < 3 || call.arguments.length > 4)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 3 or 4 arguments");
        UiBindingDescription desc;
        string dirStr;
        if (!controlArgument(call, 0, desc.control) || !call.text(1, desc.target.settingIdentifier) ||
            !call.text(2, dirStr))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        try
            desc.direction = to!UiBindingDirection(dirStr);
        catch (ConvException)
            return call.failRuntime("unknown binding direction " ~ dirStr);
        long isUserPref = 0;
        if (call.arguments.length == 4 && call.arguments[3].kind != SULFUR_EMBED_NULL && !flag(call, 3, isUserPref))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        desc.target.targetKind = isUserPref != 0
            ? UiDefinitionBindingTargetKind.userPreference : UiDefinitionBindingTargetKind.configuration;
        UiBindingHandle handle;
        auto st = bindings.bind(desc, handle);
        if (st != UiBindingStatus.success)
            return call.failRuntime(to!string(st));
        return call.returnInteger(cast(long) handle.value);
    }

    sulfur_status setScriptValue(ref ScriptCall call)
    {
        string key;
        double val;
        if (!call.expectArguments(2) || !call.text(0, key) || !call.floating(1, val))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue pv;
        pv.kind = PropertyValueKind.floatingPoint;
        pv.floatingValue = val;
        bindings.setScriptValue(key, pv);
        return call.returnNothing();
    }

    sulfur_status bindScriptValue(ref ScriptCall call)
    {
        UiBindingDescription desc;
        string dirStr;
        if (!call.expectArguments(3) || !controlArgument(call, 0, desc.control) ||
            !call.text(1, desc.target.settingIdentifier) || !call.text(2, dirStr))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        try
            desc.direction = to!UiBindingDirection(dirStr);
        catch (ConvException)
            return call.failRuntime("unknown binding direction " ~ dirStr);
        desc.target.targetKind = UiDefinitionBindingTargetKind.scriptValue;
        UiBindingHandle handle;
        auto st = bindings.bind(desc, handle);
        if (st != UiBindingStatus.success)
            return call.failRuntime(to!string(st));
        return call.returnInteger(cast(long) handle.value);
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    private static bool parseControlMap(const ref sulfur_embed_value value, out UiControlDescription desc,
        out string error)
    {
        if (value.kind != SULFUR_EMBED_MAP)
        {
            error = "control specification must be a map";
            return false;
        }
        bool hasKind = false;
        foreach (i; 0 .. value.as.map.count)
        {
            const pair = value.as.map.items[i];
            string key = pair.key !is null ? pair.key[0 .. pair.key_size].idup : "";
            const v = pair.value;
            string strVal() { return v.kind == SULFUR_EMBED_STRING && v.as.string.data !is null
                ? v.as.string.data[0 .. v.as.string.size].idup : ""; }
            double numVal() { return v.kind == SULFUR_EMBED_F64 ? v.as.f64
                : (v.kind == SULFUR_EMBED_I64 ? cast(double) v.as.i64
                : (v.kind == SULFUR_EMBED_U64 ? cast(double) v.as.u64 : 0.0)); }
            bool boolVal() { return v.kind == SULFUR_EMBED_BOOL ? v.as.boolean : (numVal() != 0.0); }

            switch (key)
            {
            case "kind":
                try { desc.kind = to!UiControlKind(strVal()); hasKind = true; }
                catch (ConvException) { error = "unknown control kind '" ~ strVal() ~ "'"; return false; }
                break;
            case "identifier": desc.identifier = strVal(); break;
            case "text": desc.text = strVal(); break;
            case "icon": desc.icon = strVal(); break;
            case "image": desc.image = strVal(); break;
            case "skin": desc.skin = strVal(); break;
            case "gap": desc.gap = numVal(); break;
            case "padding": desc.padding = numVal(); break;
            case "minimum": desc.minimum = numVal(); break;
            case "maximum": desc.maximum = numVal(); break;
            case "step": desc.step = numVal(); break;
            case "value": desc.value = numVal(); break;
            case "enabled": desc.enabled = boolVal(); break;
            case "visible": desc.visible = boolVal(); break;
            case "selected": desc.selected = boolVal(); break;
            case "stackingOrder":
                const double order = numVal();
                const bool numeric = v.kind == SULFUR_EMBED_F64 || v.kind == SULFUR_EMBED_I64 ||
                    v.kind == SULFUR_EMBED_U64;
                if (!numeric || order != trunc(order) || !(order >= -uiStackingOrderLimit && order <= uiStackingOrderLimit))
                {
                    error = stackingOrderError;
                    return false;
                }
                desc.hasStackingOrder = true;
                desc.stackingOrder = cast(int) order;
                break;
            case "toggle": desc.toggle = boolVal(); break;
            case "threeState": desc.threeState = boolVal(); break;
            case "selectionGroup": desc.selectionGroup = strVal(); break;
            case "connectedButtons": desc.connectedButtons = boolVal(); break;
            case "placeholder": desc.textField.placeholder = strVal(); break;
            case "multiline": desc.textField.multiline = boolVal(); break;
            case "readOnly": desc.textField.readOnly = boolVal(); break;
            case "dropdownKind":
                try { desc.dropdownKind = to!UiDropdownKind(strVal()); } catch (ConvException) {}
                break;
            case "asyncItems": desc.asyncItems = boolVal(); break;
            case "tree": desc.collection.tree = boolVal(); break;
            case "multiple": desc.collection.multiple = boolVal(); break;
            case "modalVariant":
                try { desc.modal.variant = to!UiModalVariant(strVal()); } catch (ConvException) {}
                break;
            case "title": desc.modal.title = strVal(); break;
            case "blocking": desc.modal.blocking = boolVal(); break;
            case "children":
                if (v.kind == SULFUR_EMBED_ARRAY)
                {
                    foreach (ci; 0 .. v.as.array.count)
                    {
                        UiControlDescription child;
                        if (!parseControlMap(v.as.array.items[ci], child, error))
                            return false;
                        desc.children ~= child;
                    }
                }
                break;
            default:
                break;
            }
        }
        if (!hasKind)
        {
            error = "control map requires a 'kind' field";
            return false;
        }
        return true;
    }

    private static bool parseDropdownItems(const ref sulfur_embed_value value, out UiDropdownItem[] items,
        out string error)
    {
        if (value.kind != SULFUR_EMBED_ARRAY)
        {
            error = "dropdown items must be an array of maps";
            return false;
        }
        foreach (i; 0 .. value.as.array.count)
        {
            const elem = value.as.array.items[i];
            if (elem.kind != SULFUR_EMBED_MAP)
            {
                error = "each dropdown item must be a map";
                return false;
            }
            UiDropdownItem item;
            foreach (pi; 0 .. elem.as.map.count)
            {
                const pair = elem.as.map.items[pi];
                string key = pair.key !is null ? pair.key[0 .. pair.key_size].idup : "";
                const v = pair.value;
                long iv = v.kind == SULFUR_EMBED_I64 ? v.as.i64
                    : (v.kind == SULFUR_EMBED_F64 ? cast(long) v.as.f64 : 0);
                string sv = v.kind == SULFUR_EMBED_STRING && v.as.string.data !is null
                    ? v.as.string.data[0 .. v.as.string.size].idup : "";
                switch (key)
                {
                case "id": if (iv > 0) item.id = cast(ulong) iv; break;
                case "parent_id": case "parentId": if (iv > 0) item.parentId = cast(ulong) iv; break;
                case "value": if (iv >= 0) item.value = cast(ulong) iv; break;
                case "label": item.label = sv; break;
                case "shortcut": item.shortcut = sv; break;
                case "icon": item.icon = sv; break;
                case "flags": if (iv >= 0) item.flags = cast(uint) iv; break;
                default: break;
                }
            }
            items ~= item;
        }
        return true;
    }

    private static sulfur_status returnString(ref ScriptCall call, string text)
    {
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value value;
        value.kind = SULFUR_EMBED_STRING;
        value.as.string.data = text.ptr;
        value.as.string.size = text.length;
        return sulfur_embed_value_retain(&value, call.result);
    }

    private static bool controlArgument(ref ScriptCall call, size_t index, out UiControlHandle control)
    {
        ulong value;
        if (!call.identifier(index, value))
            return false;
        control = UiControlHandle(value);
        return true;
    }

    private static bool stackingArgument(ref ScriptCall call, size_t index, out int order)
    {
        long value;
        if (!call.integer(index, value))
            return false;
        if (!validUiStackingOrder(value))
        {
            call.failRuntime(stackingOrderError);
            return false;
        }
        order = cast(int) value;
        return true;
    }

    private static bool flag(ref ScriptCall call, size_t index, out long value)
    {
        if (call.arguments[index].kind == SULFUR_EMBED_BOOL)
        {
            value = call.arguments[index].as.boolean ? 1 : 0;
            return true;
        }
        return call.integer(index, value);
    }

    private bool domainIdentifier(ref ScriptCall call, ulong domainId, out string identifier)
    {
        foreach (domain; engine.domains().enumerate())
        {
            if (domain.id() == domainId)
            {
                identifier = domain.identifier();
                return true;
            }
        }
        call.failRuntime("unknown domain " ~ to!string(domainId));
        return false;
    }

    private bool activationArgument(ref ScriptCall call, size_t index, const UiPropertyTarget target,
        out PropertyValue value)
    {
        Domain domain;
        PropertyValue current;
        if (!engine.domains().lookup(target.domainIdentifier, domain) ||
            domain.components().getProperty(target.entity, target.componentType, target.property, current) !=
                ComponentStatus.success)
        {
            call.failRuntime(to!string(UiBindingStatus.propertyNotFound));
            return false;
        }
        value.kind = current.kind;
        switch (current.kind)
        {
            case PropertyValueKind.boolean:
                long truth;
                if (!flag(call, index, truth))
                    return false;
                value.booleanValue = truth != 0;
                return true;
            case PropertyValueKind.signedInteger:
                return call.integer(index, value.signedValue);
            case PropertyValueKind.unsignedInteger:
                long unsigned;
                if (!call.integer(index, unsigned))
                    return false;
                if (unsigned < 0)
                {
                    call.failRuntime("activation value must not be negative");
                    return false;
                }
                value.unsignedValue = cast(ulong) unsigned;
                return true;
            case PropertyValueKind.floatingPoint:
                return call.floating(index, value.floatingValue);
            case PropertyValueKind.string:
            case PropertyValueKind.enumeration:
                return call.text(index, value.stringValue);
            default:
                call.failRuntime("the property cannot take an activation value");
                return false;
        }
    }

    private static sulfur_status uiResult(ref ScriptCall call, UiStatus status)
    {
        if (status == UiStatus.success)
            return call.returnNothing();
        return call.failRuntime(UiFailure(status).describe());
    }
}

/// Script event declarations exposed when `ScriptApiSurface.ui` is granted.
ScriptEvent[] uiScriptEvents()
{
    return [
        ScriptEvent(ScriptApiSurface.ui, "ui_event", &uiEventType, &convertUiEvent),
    ];
}

private extern(C) sulfur_status convertUiEvent(const(void)* payload, void*,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    try
    {
        const ev = cast(const(UiEventPayload)*) payload;
        string kindStr = to!string(ev.kind);
        string ctrlIdStr = ev.controlIdentifier();
        string textStr = ev.text();
        string queryStr = ev.query();
        string reasonStr = to!string(ev.closeReason);
        string sourceStr = to!string(ev.source);

        static sulfur_embed_pair strP(string k, string v)
        {
            sulfur_embed_pair p;
            p.key = k.ptr;
            p.key_size = k.length;
            p.value.kind = SULFUR_EMBED_STRING;
            p.value.as.string.data = v.ptr;
            p.value.as.string.size = v.length;
            return p;
        }
        static sulfur_embed_pair intP(string k, long v)
        {
            sulfur_embed_pair p;
            p.key = k.ptr;
            p.key_size = k.length;
            p.value.kind = SULFUR_EMBED_I64;
            p.value.as.i64 = v;
            return p;
        }
        static sulfur_embed_pair fltP(string k, double v)
        {
            sulfur_embed_pair p;
            p.key = k.ptr;
            p.key_size = k.length;
            p.value.kind = SULFUR_EMBED_F64;
            p.value.as.f64 = v;
            return p;
        }

        sulfur_embed_pair[17] pairs = [
            strP("kind", kindStr),
            intP("control", cast(long) ev.control),
            intP("interface", cast(long) ev.interfaceHandle),
            strP("control_id", ctrlIdStr),
            strP("source", sourceStr),
            fltP("value", ev.value),
            fltP("previous_value", ev.previousValue),
            intP("flag", ev.flag ? 1 : 0),
            strP("text", textStr),
            strP("query", queryStr),
            intP("group_id", cast(long) ev.groupId),
            intP("item_id", cast(long) ev.itemId),
            intP("parent_item_id", cast(long) ev.parentItemId),
            intP("action_id", cast(long) ev.actionId),
            intP("request_id", cast(long) ev.requestId),
            strP("close_reason", reasonStr),
            intP("pane_id", cast(long) ev.paneId),
        ];
        sulfur_embed_value map;
        map.kind = SULFUR_EMBED_MAP;
        map.as.map.items = pairs.ptr;
        map.as.map.count = pairs.length;
        return sulfur_embed_value_retain(&map, argument);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}
