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
import bluelava.sulfur.native;
import std.conv : ConvException, to;

/// UI surface of the script API: scripts build interfaces through the active `bluelava.ui`
/// provider and bind controls to component properties through `UiBindings`. Works with any
/// provider of the capability. Pass `functions()` to `ScriptRuntime.create` as additional
/// functions; the object, the capability and the bindings must outlive that runtime.
///
/// Controls and bindings are numeric handles; 0 is never valid. Domains are numeric `Domain.id()`
/// values, as in the rest of the script API.
final class ScriptUiApi
{
    private EngineContext engine;
    private UiCapability ui;
    private UiBindings bindings;
    private UiControlHandle[] ownedControls;

    this(EngineContext engine, UiCapability capability, UiBindings uiBindings)
    {
        this.engine = engine;
        ui = capability;
        bindings = uiBindings;
    }

    void release()
    {
        bindings.destroy();
        foreach_reverse (control; ownedControls)
            ui.destroyControl(control);
        ownedControls = null;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        return [
            ScriptFunction(ScriptApiSurface.ui, "ui_create", null,
                &scriptCallTrampoline!(ScriptUiApi, "create", "ui_create"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_F64, SULFUR_EMBED_F64, SULFUR_EMBED_F64],
                    SULFUR_EMBED_I64)),
            ScriptFunction(ScriptApiSurface.ui, "ui_destroy",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "destroy", "ui_destroy"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_find", new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "find", "ui_find"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_text", new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptUiApi, "setText", "ui_set_text"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_value",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptUiApi, "setValue", "ui_set_value"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_value", new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_F64),
                &scriptCallTrampoline!(ScriptUiApi, "value", "ui_value"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_enabled",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setEnabled", "ui_set_enabled"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_set_visible",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptUiApi, "setVisible", "ui_set_visible"), self),
            ScriptFunction(ScriptApiSurface.ui, "ui_bind", null,
                &scriptCallTrampoline!(ScriptUiApi, "bind", "ui_bind"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                null, [ScriptApiSurface.component]),
            ScriptFunction(ScriptApiSurface.ui, "ui_unbind",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptUiApi, "unbind", "ui_unbind"), self,
                null, null, [ScriptApiSurface.component]),
        ];
    }

    /// ui_create(parent, kind, identifier, text[, minimum, maximum, step]): builds a control in
    /// the container `parent`, or a new top-level interface when `parent` is 0. `kind` is a
    /// `UiControlKind` member name. The numbers set a slider's range and step.
    sulfur_status create(ref ScriptCall call)
    {
        if (call.arguments.length != 4 && call.arguments.length != 7)
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects 4 or 7 arguments");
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
        if (call.arguments.length == 7)
        {
            if (!call.floating(4, description.minimum) || !call.floating(5, description.maximum) ||
                !call.floating(6, description.step))
                return SULFUR_STATUS_INVALID_ARGUMENT;
            description.value = description.minimum;
        }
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

    /// ui_destroy(control): destroys the control and its children; 1 when it existed.
    sulfur_status destroy(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        foreach (binding; bindings.bindingsOf(control))
            bindings.unbind(binding);
        return call.returnInteger(ui.destroyControl(control) ? 1 : 0);
    }

    /// ui_find(identifier): the live control with that identifier, or 0.
    sulfur_status find(ref ScriptCall call)
    {
        string identifier;
        if (!call.expectArguments(1) || !call.text(0, identifier))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(cast(long) ui.findControl(identifier).value);
    }

    /// ui_set_text(control, text)
    sulfur_status setText(ref ScriptCall call)
    {
        UiControlHandle control;
        string text;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !call.text(1, text))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setText(control, text));
    }

    /// ui_set_value(control, value): a checkbox takes 0 or 1, a slider a value in its range.
    sulfur_status setValue(ref ScriptCall call)
    {
        UiControlHandle control;
        double number;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !call.floating(1, number))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setValue(control, number));
    }

    /// ui_value(control) → number
    sulfur_status value(ref ScriptCall call)
    {
        UiControlHandle control;
        if (!call.expectArguments(1) || !controlArgument(call, 0, control))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        double number;
        UiStatus status = ui.value(control, number);
        if (status != UiStatus.success)
            return uiResult(call, status);
        if (call.result !is null)
        {
            *call.result = sulfur_embed_value.init;
            call.result.kind = SULFUR_EMBED_F64;
            call.result.as.f64 = number;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// ui_set_enabled(control, enabled)
    sulfur_status setEnabled(ref ScriptCall call)
    {
        UiControlHandle control;
        long enabled;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !flag(call, 1, enabled))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setEnabled(control, enabled != 0));
    }

    /// ui_set_visible(control, visible)
    sulfur_status setVisible(ref ScriptCall call)
    {
        UiControlHandle control;
        long visible;
        if (!call.expectArguments(2) || !controlArgument(call, 0, control) || !flag(call, 1, visible))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return uiResult(call, ui.setVisible(control, visible != 0));
    }

    /// ui_bind(control, domain, entity, type, property, direction[, activation value]) → binding.
    /// `direction` is `display`, `edit` or `both`. A button bound for editing writes the
    /// activation value, converted to the property's kind, each time it is activated.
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

    /// ui_unbind(binding): 1 when the binding existed.
    sulfur_status unbind(ref ScriptCall call)
    {
        ulong binding;
        if (!call.expectArguments(1) || !call.identifier(0, binding))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger(bindings.unbind(UiBindingHandle(binding)) ? 1 : 0);
    }

    private static bool controlArgument(ref ScriptCall call, size_t index, out UiControlHandle control)
    {
        ulong value;
        if (!call.identifier(index, value))
            return false;
        control = UiControlHandle(value);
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

    /// Reads the activation value in the kind of the bound property.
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
