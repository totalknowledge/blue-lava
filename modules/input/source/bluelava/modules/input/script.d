// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.script;

import bluelava.core.context : EngineContext;
import bluelava.core.scripting;
import bluelava.modules.input.api;
import bluelava.modules.input.events;
import bluelava.sulfur.native;
import std.conv : ConvException, to;

/// Scripting API for the `bluelava.input` capability (`ScriptApiSurface.input`).
/// Enforces execution policy so untrusted/sandboxed scripts cannot bypass rebinding policy,
/// restricted contexts, or input ownership boundaries.
final class ScriptInputApi
{
    private EngineContext engine;
    private InputCapability input;
    private bool untrusted;

    this(EngineContext engine, InputCapability capability, const ScriptingConfig config)
    {
        this.engine = engine;
        input = capability;
        untrusted = config.profile == SULFUR_EXECUTION_GAME_MOD ||
            config.mode == ScriptExecutionModeSelection.sandboxed;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        return [
            // Discovery (both structured arrays and portable count/index accessors)
            ScriptFunction(ScriptApiSurface.input, "input_actions",
                new ScriptSignature(null, SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptInputApi, "actionsList", "input_actions"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_count",
                new ScriptSignature(null, SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptInputApi, "actionCount", "input_action_count"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_at",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptInputApi, "actionAt", "input_action_at"), self),
            ScriptFunction(ScriptApiSurface.input, "input_contexts",
                new ScriptSignature(null, SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptInputApi, "contextsList", "input_contexts"), self),
            ScriptFunction(ScriptApiSurface.input, "input_context_count",
                new ScriptSignature(null, SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptInputApi, "contextCount", "input_context_count"), self),
            ScriptFunction(ScriptApiSurface.input, "input_context_at",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptInputApi, "contextAt", "input_context_at"), self),

            // Action queries
            ScriptFunction(ScriptApiSurface.input, "input_action_active",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_I64, 1),
                &scriptCallTrampoline!(ScriptInputApi, "actionActive", "input_action_active"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_pressed",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64, 2),
                &scriptCallTrampoline!(ScriptInputApi, "actionPressed", "input_action_pressed"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_released",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64, 2),
                &scriptCallTrampoline!(ScriptInputApi, "actionReleased", "input_action_released"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_value",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_F64, 1),
                &scriptCallTrampoline!(ScriptInputApi, "actionValue", "input_action_value"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_x",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_F64, 1),
                &scriptCallTrampoline!(ScriptInputApi, "actionX", "input_action_x"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_y",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_F64, 1),
                &scriptCallTrampoline!(ScriptInputApi, "actionY", "input_action_y"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_state",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_MAP, 2),
                &scriptCallTrampoline!(ScriptInputApi, "actionStateMap", "input_action_state"), self),

            // Context activation & enablement
            ScriptFunction(ScriptApiSurface.input, "input_context_activate",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptInputApi, "activateContext", "input_context_activate"), self),
            ScriptFunction(ScriptApiSurface.input, "input_context_deactivate",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptInputApi, "deactivateContext", "input_context_deactivate"), self),
            ScriptFunction(ScriptApiSurface.input, "input_context_is_active",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_I64, 1),
                &scriptCallTrampoline!(ScriptInputApi, "isContextActive", "input_context_is_active"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_set_enabled",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptInputApi, "setActionEnabled", "input_action_set_enabled"), self),
            ScriptFunction(ScriptApiSurface.input, "input_action_is_enabled",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptInputApi, "isActionEnabled", "input_action_is_enabled"), self),

            // Bindings & rebinding
            ScriptFunction(ScriptApiSurface.input, "input_bindings",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_ARRAY, 1),
                &scriptCallTrampoline!(ScriptInputApi, "bindingsList", "input_bindings"), self),
            ScriptFunction(ScriptApiSurface.input, "input_binding_count",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64, 1),
                &scriptCallTrampoline!(ScriptInputApi, "bindingCount", "input_binding_count"), self),
            ScriptFunction(ScriptApiSurface.input, "input_rebind",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptInputApi, "rebind", "input_rebind"), self),
            ScriptFunction(ScriptApiSurface.input, "input_restore_defaults",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptInputApi, "restoreDefaults", "input_restore_defaults"), self),

            ScriptFunction(ScriptApiSurface.input, "input_add_binding",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptInputApi, "addBinding", "input_add_binding"), self),
            ScriptFunction(ScriptApiSurface.input, "input_tune_binding",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_F64, SULFUR_EMBED_F64,
                    SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptInputApi, "tuneBinding", "input_tune_binding"), self),
            ScriptFunction(ScriptApiSurface.input, "input_binding_conflicts",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_ARRAY, 1),
                &scriptCallTrampoline!(ScriptInputApi, "bindingConflicts", "input_binding_conflicts"), self),
            ScriptFunction(ScriptApiSurface.input, "input_remove_binding",
                new ScriptSignature([SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptInputApi, "removeBinding", "input_remove_binding"), self),
            ScriptFunction(ScriptApiSurface.input, "input_capture_begin",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64, SULFUR_EMBED_I64],
                    SULFUR_EMBED_NULL, 2),
                &scriptCallTrampoline!(ScriptInputApi, "captureBegin", "input_capture_begin"), self),
            ScriptFunction(ScriptApiSurface.input, "input_capture_cancel", new ScriptSignature(),
                &scriptCallTrampoline!(ScriptInputApi, "captureCancel", "input_capture_cancel"), self),
            ScriptFunction(ScriptApiSurface.input, "input_capture_state",
                new ScriptSignature([], SULFUR_EMBED_MAP),
                &scriptCallTrampoline!(ScriptInputApi, "captureState", "input_capture_state"), self),

            // Device & control discovery
            ScriptFunction(ScriptApiSurface.input, "input_devices",
                new ScriptSignature(null, SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptInputApi, "devicesList", "input_devices"), self),
            ScriptFunction(ScriptApiSurface.input, "input_device_count",
                new ScriptSignature(null, SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptInputApi, "deviceCount", "input_device_count"), self),
            ScriptFunction(ScriptApiSurface.input, "input_device_controls",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptInputApi, "deviceControlsList", "input_device_controls"), self),
            ScriptFunction(ScriptApiSurface.input, "input_device_control_count",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptInputApi, "deviceControlCount", "input_device_control_count"), self),

            // Programmatic action trigger
            ScriptFunction(ScriptApiSurface.input, "input_trigger_action",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_F64, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 2),
                &scriptCallTrampoline!(ScriptInputApi, "triggerAction", "input_trigger_action"), self),
        ];
    }

    // -------------------------------------------------------------------------
    // Discovery
    // -------------------------------------------------------------------------

    sulfur_status actionsList(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto defs = input.actions();
        string[] names;
        foreach (ref d; defs)
            names ~= d.identifier;
        return returnStringArray(call, names);
    }

    sulfur_status actionCount(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) input.actions().length);
    }

    sulfur_status actionAt(ref ScriptCall call)
    {
        long index;
        if (!call.expectArguments(1) || !call.integer(0, index))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto defs = input.actions();
        if (index < 0 || cast(size_t) index >= defs.length)
            return call.failRuntime("action index out of range");
        return returnString(call, defs[cast(size_t) index].identifier);
    }

    sulfur_status contextsList(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto defs = input.contexts();
        string[] names;
        foreach (ref d; defs)
            names ~= d.identifier;
        return returnStringArray(call, names);
    }

    sulfur_status contextCount(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) input.contexts().length);
    }

    sulfur_status contextAt(ref ScriptCall call)
    {
        long index;
        if (!call.expectArguments(1) || !call.integer(0, index))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto defs = input.contexts();
        if (index < 0 || cast(size_t) index >= defs.length)
            return call.failRuntime("context index out of range");
        return returnString(call, defs[cast(size_t) index].identifier);
    }

    // -------------------------------------------------------------------------
    // Action state queries
    // -------------------------------------------------------------------------

    private bool resolveState(ref ScriptCall call, size_t domainIndex, size_t ownerIndex,
        out InputActionState state)
    {
        string action;
        if (call.arguments.length < 1 || !call.text(0, action))
            return false;
        long domainId = 0;
        long ownerId = 0;
        if (domainIndex != size_t.max && call.arguments.length > domainIndex &&
            call.arguments[domainIndex].kind != SULFUR_EMBED_NULL)
        {
            if (!call.integer(domainIndex, domainId) || domainId < 0)
            {
                call.failRuntime("domain must be non-negative");
                return false;
            }
        }
        if (ownerIndex != size_t.max && call.arguments.length > ownerIndex &&
            call.arguments[ownerIndex].kind != SULFUR_EMBED_NULL)
        {
            if (!call.integer(ownerIndex, ownerId) || ownerId < 0)
            {
                call.failRuntime("owner must be non-negative");
                return false;
            }
            if (untrusted && ownerId != 0)
            {
                call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot query another input owner");
                return false;
            }
        }
        bool ok = domainId > 0
            ? input.domainActionState(cast(ulong) domainId, action, state, InputOwnerId(cast(ulong) ownerId))
            : input.actionState(action, state, InputOwnerId(cast(ulong) ownerId));
        if (!ok)
        {
            call.failRuntime("unknown input action '" ~ action ~ "'");
            return false;
        }
        return true;
    }

    sulfur_status actionActive(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        InputActionState state;
        if (!resolveState(call, size_t.max, 1, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(state.active ? 1 : 0);
    }

    sulfur_status actionPressed(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 3)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 to 3 arguments");
        InputActionState state;
        if (!resolveState(call, 1, 2, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(state.pressed ? 1 : 0);
    }

    sulfur_status actionReleased(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 3)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 to 3 arguments");
        InputActionState state;
        if (!resolveState(call, 1, 2, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(state.released ? 1 : 0);
    }

    sulfur_status actionValue(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        InputActionState state;
        if (!resolveState(call, size_t.max, 1, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnFloat(state.current.scalar);
    }

    sulfur_status actionX(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        InputActionState state;
        if (!resolveState(call, size_t.max, 1, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnFloat(state.current.x);
    }

    sulfur_status actionY(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        InputActionState state;
        if (!resolveState(call, size_t.max, 1, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnFloat(state.current.y);
    }

    sulfur_status actionStateMap(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 3)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 to 3 arguments");
        InputActionState state;
        if (!resolveState(call, 1, 2, state))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        string phaseName = to!string(state.phase);
        sulfur_embed_pair[14] pairs = [
            makeStrPair("action", state.action),
            makeStrPair("context", state.context),
            makeStrPair("phase", phaseName),
            makeIntPair("owner", cast(long) state.owner.value),
            makeIntPair("device", cast(long) state.originatingDevice.value),
            makeIntPair("active", state.active ? 1 : 0),
            makeIntPair("pressed", state.pressed ? 1 : 0),
            makeIntPair("released", state.released ? 1 : 0),
            makeIntPair("repeated", state.repeated ? 1 : 0),
            makeIntPair("held", state.held ? 1 : 0),
            makeIntPair("cancelled", state.cancelled ? 1 : 0),
            makeFloatPair("scalar", state.current.scalar),
            makeFloatPair("x", state.current.x),
            makeFloatPair("y", state.current.y),
        ];
        return retainMap(call, pairs[]);
    }

    // -------------------------------------------------------------------------
    // Contexts & enablement
    // -------------------------------------------------------------------------

    sulfur_status activateContext(ref ScriptCall call)
    {
        return changeContext(call, true);
    }

    sulfur_status deactivateContext(ref ScriptCall call)
    {
        return changeContext(call, false);
    }

    private sulfur_status changeContext(ref ScriptCall call, bool activate)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        string contextId;
        if (!call.text(0, contextId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        long ownerId = 0;
        if (call.arguments.length == 2 && call.arguments[1].kind != SULFUR_EMBED_NULL)
        {
            if (!call.integer(1, ownerId) || ownerId < 0)
                return call.failRuntime("owner must be non-negative");
            if (untrusted && ownerId != 0)
                return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot modify another input owner");
        }
        if (untrusted)
        {
            foreach (ctx; input.contexts())
            {
                if (ctx.identifier == contextId && ctx.globalContext)
                    return call.fail(SULFUR_EMBED_ERROR_POLICY,
                        "untrusted scripts cannot modify global input contexts");
            }
        }
        auto status = activate
            ? input.activateContext(contextId, InputOwnerId(cast(ulong) ownerId))
            : input.deactivateContext(contextId, InputOwnerId(cast(ulong) ownerId));
        return status == InputStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status isContextActive(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 2)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 or 2 arguments");
        string contextId;
        if (!call.text(0, contextId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        long ownerId = 0;
        if (call.arguments.length == 2 && call.arguments[1].kind != SULFUR_EMBED_NULL &&
            (!call.integer(1, ownerId) || ownerId < 0))
            return call.failRuntime("owner must be non-negative");
        return call.returnInteger(input.isContextActive(contextId, InputOwnerId(cast(ulong) ownerId)) ? 1 : 0);
    }

    sulfur_status setActionEnabled(ref ScriptCall call)
    {
        string action;
        long enabled;
        if (!call.expectArguments(2) || !call.text(0, action) || !call.integer(1, enabled))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (untrusted)
        {
            foreach (act; input.actions())
            {
                if (act.identifier == action && act.globalAction)
                    return call.fail(SULFUR_EMBED_ERROR_POLICY,
                        "untrusted scripts cannot disable global actions");
            }
        }
        auto status = input.setActionEnabled(action, enabled != 0);
        return status == InputStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status isActionEnabled(ref ScriptCall call)
    {
        string action;
        if (!call.expectArguments(1) || !call.text(0, action))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(input.isActionEnabled(action) ? 1 : 0);
    }

    // -------------------------------------------------------------------------
    // Bindings & rebinding
    // -------------------------------------------------------------------------

    sulfur_status bindingsList(ref ScriptCall call)
    {
        if (call.arguments.length > 1)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 0 or 1 arguments");
        string action;
        if (call.arguments.length == 1 && call.arguments[0].kind != SULFUR_EMBED_NULL &&
            !call.text(0, action))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto list = input.bindings(action);
        sulfur_embed_value[] items;
        foreach (ref b; list)
        {
            string kindStr = to!string(b.kind);
            string classStr = to!string(b.primary.deviceClass);
            sulfur_embed_pair[11] pairs = [
                makeStrPair("identifier", b.identifier),
                makeStrPair("action", b.action),
                makeStrPair("context", b.context),
                makeStrPair("kind", kindStr),
                makeStrPair("device_class", classStr),
                makeStrPair("control", b.primary.control),
                makeIntPair("required_modifiers", b.requiredModifiers),
                makeIntPair("forbidden_modifiers", b.forbiddenModifiers),
                makeIntPair("invert", b.invert),
                makeFloatPair("sensitivity", b.sensitivity),
                makeFloatPair("dead_zone", b.deadZone),
            ];
            sulfur_embed_value map;
            map.kind = SULFUR_EMBED_MAP;
            map.as.map.items = pairs.ptr;
            map.as.map.count = pairs.length;
            sulfur_embed_value retained;
            if (sulfur_embed_value_retain(&map, &retained) != SULFUR_STATUS_SUCCESS)
            {
                foreach (ref item; items)
                    sulfur_embed_value_release(&item);
                return call.failRuntime("failed to retain binding map");
            }
            items ~= retained;
        }
        scope (exit)
        {
            foreach (ref item; items)
                sulfur_embed_value_release(&item);
        }
        return retainArray(call, items);
    }

    sulfur_status bindingCount(ref ScriptCall call)
    {
        if (call.arguments.length > 1)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 0 or 1 arguments");
        string action;
        if (call.arguments.length == 1 && call.arguments[0].kind != SULFUR_EMBED_NULL &&
            !call.text(0, action))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) input.bindings(action).length);
    }

    sulfur_status rebind(ref ScriptCall call)
    {
        return configureControl(call, false);
    }

    sulfur_status addBinding(ref ScriptCall call)
    {
        return configureControl(call, true);
    }

    private sulfur_status configureControl(ref ScriptCall call, bool add)
    {
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot modify input bindings");
        const size_t controlIndex = add ? 3 : 1;
        string id, deviceClass, controlKind, controlName;
        if (call.arguments.length < controlIndex + 3 || call.arguments.length > controlIndex + 4 ||
            !call.text(0, id) || !call.text(controlIndex, deviceClass) ||
            !call.text(controlIndex + 1, controlKind) || !call.text(controlIndex + 2, controlName))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        InputBindingDefinition binding;
        bool exists = findBinding(id, binding);
        if (add)
        {
            if (exists)
                return call.failRuntime("binding already exists: " ~ id);
            binding.identifier = id;
            if (!call.text(1, binding.action) || !call.text(2, binding.context))
                return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        else if (!exists)
        {
            return call.failRuntime("unknown binding: " ~ id);
        }
        try
        {
            binding.primary.deviceClass = to!InputDeviceClassification(deviceClass);
            binding.primary.controlKind = to!InputControlKind(controlKind);
        }
        catch (ConvException)
        {
            return call.failRuntime("unknown device class or control kind");
        }
        binding.primary.control = controlName;
        binding.primary.meaning = canonicalControlCode(controlName);
        binding.primary.hasNativeCode = false;
        if (call.arguments.length == controlIndex + 4 &&
            call.arguments[controlIndex + 3].kind != SULFUR_EMBED_NULL)
        {
            long modifiers;
            if (!call.integer(controlIndex + 3, modifiers) || modifiers < 0 || modifiers > uint.max)
                return call.failRuntime("invalid modifier mask");
            binding.requiredModifiers = cast(uint) modifiers;
        }
        return saveBinding(call, binding);
    }

    sulfur_status tuneBinding(ref ScriptCall call)
    {
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot modify input bindings");
        string id;
        double sensitivity, deadZone;
        long invert, required, forbidden;
        if (!call.expectArguments(6) || !call.text(0, id) || !call.floating(1, sensitivity) ||
            !call.floating(2, deadZone) || !call.integer(3, invert) || !call.integer(4, required) ||
            !call.integer(5, forbidden))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (sensitivity < 0 || required < 0 || required > uint.max || forbidden < 0 ||
            forbidden > uint.max || (required & forbidden) != 0)
            return call.failRuntime("invalid sensitivity or modifier mask");
        InputBindingDefinition binding;
        if (!findBinding(id, binding))
            return call.failRuntime("unknown binding: " ~ id);
        binding.sensitivity = sensitivity;
        binding.deadZone = deadZone;
        binding.invert = invert != 0;
        binding.requiredModifiers = cast(uint) required;
        binding.forbiddenModifiers = cast(uint) forbidden;
        return saveBinding(call, binding);
    }

    sulfur_status bindingConflicts(ref ScriptCall call)
    {
        string contextId;
        if (call.arguments.length > 1 || (call.arguments.length == 1 &&
            call.arguments[0].kind != SULFUR_EMBED_NULL && !call.text(0, contextId)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto conflicts = input.detectBindingConflicts(contextId);
        auto items = new sulfur_embed_value[conflicts.length];
        auto pairs = new sulfur_embed_pair[6][](conflicts.length);
        foreach (i, ref conflict; conflicts)
        {
            pairs[i] = [
                makeStrPair("context", conflict.context),
                makeStrPair("first_binding", conflict.firstBinding),
                makeStrPair("first_action", conflict.firstAction),
                makeStrPair("second_binding", conflict.secondBinding),
                makeStrPair("second_action", conflict.secondAction),
                makeStrPair("control", conflict.control),
            ];
            items[i].kind = SULFUR_EMBED_MAP;
            items[i].as.map.items = pairs[i].ptr;
            items[i].as.map.count = pairs[i].length;
        }
        return retainArray(call, items);
    }

    sulfur_status removeBinding(ref ScriptCall call)
    {
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot modify input bindings");
        string id;
        if (!call.expectArguments(1) || !call.text(0, id))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        InputBindingDefinition binding;
        if (!findBinding(id, binding))
            return call.failRuntime("unknown binding: " ~ id);
        return saveBinding(call, binding, true);
    }

    private bool findBinding(string id, out InputBindingDefinition binding)
    {
        foreach (ref existing; input.bindings())
        {
            if (existing.identifier == id)
            {
                binding = existing;
                return true;
            }
        }
        return false;
    }

    private sulfur_status saveBinding(ref ScriptCall call, InputBindingDefinition binding,
        bool removed = false)
    {
        InputBindingOverride entry;
        entry.bindingIdentifier = binding.identifier;
        entry.action = binding.action;
        entry.context = binding.context;
        entry.removed = removed;
        entry.binding = binding;
        InputFailure failure;
        if (input.setBindingOverride(entry, failure) != InputStatus.success)
            return call.failRuntime(failure.describe());
        return call.returnNothing();
    }

    sulfur_status captureBegin(ref ScriptCall call)
    {
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot capture binding input");
        InputCaptureRequest request;
        if (call.arguments.length == 0 || call.arguments.length > 3 ||
            !call.text(0, request.bindingIdentifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (request.bindingIdentifier.length != 0)
        {
            InputBindingDefinition binding;
            if (!findBinding(request.bindingIdentifier, binding) || !binding.allowRebind)
                return call.failRuntime("binding cannot be captured: " ~ request.bindingIdentifier);
            request.action = binding.action;
            request.context = binding.context;
        }
        if (call.arguments.length >= 2 && call.arguments[1].kind != SULFUR_EMBED_NULL)
        {
            long timeoutMs;
            if (!call.integer(1, timeoutMs) || timeoutMs < 0 || cast(ulong) timeoutMs > ulong.max / 1_000_000)
                return call.failRuntime("invalid capture timeout");
            request.timeoutNanoseconds = cast(ulong) timeoutMs * 1_000_000;
        }
        if (call.arguments.length == 3 && call.arguments[2].kind != SULFUR_EMBED_NULL)
        {
            long applyImmediately;
            if (!call.integer(2, applyImmediately))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            request.applyImmediately = applyImmediately != 0;
        }
        InputFailure failure;
        auto status = input.beginBindingCapture(request, failure);
        return status == InputStatus.success ? call.returnNothing() : call.failRuntime(failure.describe());
    }

    sulfur_status captureCancel(ref ScriptCall call)
    {
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot cancel binding capture");
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        input.cancelBindingCapture();
        return call.returnNothing();
    }

    sulfur_status captureState(ref ScriptCall call)
    {
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot read binding capture");
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto capture = input.bindingCaptureState();
        sulfur_embed_pair[8] pairs = [
            makeStrPair("state", to!string(capture.state)),
            makeStrPair("binding", capture.bindingIdentifier),
            makeStrPair("device_class", to!string(capture.capturedControl.deviceClass)),
            makeStrPair("control_kind", to!string(capture.capturedControl.controlKind)),
            makeStrPair("control", capture.capturedControl.control),
            makeIntPair("native_code", capture.capturedControl.hasNativeCode ? capture.capturedControl.nativeCode : -1L),
            makeIntPair("modifiers", capture.modifiers),
            makeStrPair("application_status", to!string(capture.applicationStatus)),
        ];
        return retainMap(call, pairs);
    }

    sulfur_status restoreDefaults(ref ScriptCall call)
    {
        if (call.arguments.length > 1)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 0 or 1 arguments");
        if (untrusted)
            return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot reset input bindings");
        string action;
        if (call.arguments.length == 1 && call.arguments[0].kind != SULFUR_EMBED_NULL &&
            !call.text(0, action))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto status = input.restoreDefaultBindings(action);
        return status == InputStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    // -------------------------------------------------------------------------
    // Device & control discovery
    // -------------------------------------------------------------------------

    sulfur_status devicesList(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto devs = input.devices();
        sulfur_embed_value[] items;
        foreach (ref d; devs)
        {
            string classStr = to!string(d.classification);
            sulfur_embed_pair[7] pairs = [
                makeIntPair("id", cast(long) d.handle.value),
                makeStrPair("classification", classStr),
                makeStrPair("name", d.name),
                makeStrPair("persistent_id", d.persistentId),
                makeIntPair("virtual", d.virtualDevice ? 1 : 0),
                makeIntPair("focused", d.focused ? 1 : 0),
                makeIntPair("control_count", cast(long) d.controlCount),
            ];
            sulfur_embed_value map;
            map.kind = SULFUR_EMBED_MAP;
            map.as.map.items = pairs.ptr;
            map.as.map.count = pairs.length;
            sulfur_embed_value retained;
            if (sulfur_embed_value_retain(&map, &retained) != SULFUR_STATUS_SUCCESS)
            {
                foreach (ref item; items)
                    sulfur_embed_value_release(&item);
                return call.failRuntime("failed to retain device map");
            }
            items ~= retained;
        }
        scope (exit)
        {
            foreach (ref item; items)
                sulfur_embed_value_release(&item);
        }
        return retainArray(call, items);
    }

    sulfur_status deviceCount(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) input.devices().length);
    }

    sulfur_status deviceControlsList(ref ScriptCall call)
    {
        ulong deviceId;
        if (!call.expectArguments(1) || !call.identifier(0, deviceId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto ctrls = input.deviceControls(InputDeviceHandle(deviceId));
        sulfur_embed_value[] items;
        foreach (ref c; ctrls)
        {
            string kindStr = to!string(c.kind);
            sulfur_embed_pair[6] pairs = [
                makeIntPair("index", cast(long) c.index),
                makeStrPair("kind", kindStr),
                makeStrPair("name", c.logicalName),
                makeIntPair("meaning", cast(long) c.meaning),
                makeFloatPair("minimum", c.minimum),
                makeFloatPair("maximum", c.maximum),
            ];
            sulfur_embed_value map;
            map.kind = SULFUR_EMBED_MAP;
            map.as.map.items = pairs.ptr;
            map.as.map.count = pairs.length;
            sulfur_embed_value retained;
            if (sulfur_embed_value_retain(&map, &retained) != SULFUR_STATUS_SUCCESS)
            {
                foreach (ref item; items)
                    sulfur_embed_value_release(&item);
                return call.failRuntime("failed to retain control map");
            }
            items ~= retained;
        }
        scope (exit)
        {
            foreach (ref item; items)
                sulfur_embed_value_release(&item);
        }
        return retainArray(call, items);
    }

    sulfur_status deviceControlCount(ref ScriptCall call)
    {
        ulong deviceId;
        if (!call.expectArguments(1) || !call.identifier(0, deviceId))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) input.deviceControls(InputDeviceHandle(deviceId)).length);
    }

    sulfur_status triggerAction(ref ScriptCall call)
    {
        if (call.arguments.length < 1 || call.arguments.length > 3)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 1 to 3 arguments");
        string action;
        if (!call.text(0, action))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        double val = 1.0;
        if (call.arguments.length >= 2 && call.arguments[1].kind != SULFUR_EMBED_NULL &&
            !call.floating(1, val))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        long ownerId = 0;
        if (call.arguments.length == 3 && call.arguments[2].kind != SULFUR_EMBED_NULL)
        {
            if (!call.integer(2, ownerId) || ownerId < 0)
                return call.failRuntime("owner must be non-negative");
            if (untrusted && ownerId != 0)
                return call.fail(SULFUR_EMBED_ERROR_POLICY, "untrusted scripts cannot trigger for another owner");
        }
        auto status = input.triggerAction(action, InputActionValue.makeScalar(val, val != 0.0),
            InputOwnerId(cast(ulong) ownerId));
        return status == InputStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    // -------------------------------------------------------------------------
    // Value marshalling helpers
    // -------------------------------------------------------------------------

    private static sulfur_embed_pair makeStrPair(string key, string val)
    {
        sulfur_embed_pair pair;
        pair.key = key.ptr;
        pair.key_size = key.length;
        pair.value.kind = SULFUR_EMBED_STRING;
        pair.value.as.string.data = val.ptr;
        pair.value.as.string.size = val.length;
        return pair;
    }

    private static sulfur_embed_pair makeIntPair(string key, long val)
    {
        sulfur_embed_pair pair;
        pair.key = key.ptr;
        pair.key_size = key.length;
        pair.value.kind = SULFUR_EMBED_I64;
        pair.value.as.i64 = val;
        return pair;
    }

    private static sulfur_embed_pair makeFloatPair(string key, double val)
    {
        sulfur_embed_pair pair;
        pair.key = key.ptr;
        pair.key_size = key.length;
        pair.value.kind = SULFUR_EMBED_F64;
        pair.value.as.f64 = val;
        return pair;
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

    private static sulfur_status returnStringArray(ref ScriptCall call, const string[] values)
    {
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value[] items;
        items.length = values.length;
        foreach (i, text; values)
        {
            items[i].kind = SULFUR_EMBED_STRING;
            items[i].as.string.data = text.ptr;
            items[i].as.string.size = text.length;
        }
        return retainArray(call, items);
    }

    private static sulfur_status retainArray(ref ScriptCall call, const sulfur_embed_value[] items)
    {
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value array;
        array.kind = SULFUR_EMBED_ARRAY;
        array.as.array.items = cast(sulfur_embed_value*) items.ptr;
        array.as.array.count = items.length;
        return sulfur_embed_value_retain(&array, call.result);
    }

    private static sulfur_status retainMap(ref ScriptCall call, const sulfur_embed_pair[] pairs)
    {
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value map;
        map.kind = SULFUR_EMBED_MAP;
        map.as.map.items = cast(sulfur_embed_pair*) pairs.ptr;
        map.as.map.count = pairs.length;
        return sulfur_embed_value_retain(&map, call.result);
    }
}

/// Script event declarations exposed when `ScriptApiSurface.input` is granted.
ScriptEvent[] inputScriptEvents()
{
    return [
        ScriptEvent(ScriptApiSurface.input, "input_action", &inputActionEventType, &convertInputActionEvent),
        ScriptEvent(ScriptApiSurface.input, "input_device", &inputDeviceEventType, &convertInputDeviceEvent),
    ];
}

private extern(C) sulfur_status convertInputActionEvent(const(void)* payload, void*,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    try
    {
        const event = cast(const(InputActionEventPayload)*) payload;
        const size_t actLen = event.actionLength <= event.actionBuffer.length
            ? event.actionLength : event.actionBuffer.length;
        const size_t ctxLen = event.contextLength <= event.contextBuffer.length
            ? event.contextLength : event.contextBuffer.length;
        string actionStr = cast(string) event.actionBuffer[0 .. actLen];
        string contextStr = cast(string) event.contextBuffer[0 .. ctxLen];
        string phaseStr = to!string(event.phase);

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

        sulfur_embed_pair[16] pairs = [
            strP("action", actionStr),
            strP("context", contextStr),
            strP("phase", phaseStr),
            intP("owner", cast(long) event.owner),
            intP("device", cast(long) event.device),
            intP("active", event.active ? 1 : 0),
            intP("pressed", event.pressed ? 1 : 0),
            intP("released", event.released ? 1 : 0),
            intP("repeated", event.repeated ? 1 : 0),
            intP("held", event.held ? 1 : 0),
            intP("cancelled", event.cancelled ? 1 : 0),
            fltP("scalar", event.scalar),
            fltP("x", event.x),
            fltP("y", event.y),
            fltP("delta_x", event.deltaX),
            fltP("delta_y", event.deltaY),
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

private extern(C) sulfur_status convertInputDeviceEvent(const(void)* payload, void*,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    try
    {
        const event = cast(const(InputDeviceEventPayload)*) payload;
        const size_t pidLen = event.persistentIdLength <= event.persistentIdBuffer.length
            ? event.persistentIdLength : event.persistentIdBuffer.length;
        string kindStr = to!string(event.kind);
        string classStr = to!string(event.classification);
        string pidStr = cast(string) event.persistentIdBuffer[0 .. pidLen];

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

        sulfur_embed_pair[6] pairs = [
            strP("kind", kindStr),
            intP("device", cast(long) event.device),
            strP("classification", classStr),
            strP("persistent_id", pidStr),
            intP("focused", event.focused ? 1 : 0),
            intP("lost_count", cast(long) event.lostCount),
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
