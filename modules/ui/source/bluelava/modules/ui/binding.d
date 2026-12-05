// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.binding;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.ui.api;
import bluelava.sulfur.native;
import std.conv : to;
import std.math : isFinite, lround;
import std.stdio : stderr;

/// Runtime prepare-phase priority at which bound gameplay state is shown in controls: after the
/// domains' `prepareRender` systems (priority 0) have changed it, before the window frame draws.
enum int uiBindingPriority = -50;

/// A component property of one entity, addressed the way the script API addresses it.
struct UiPropertyTarget
{
    string domainIdentifier;
    ulong entity;
    string componentType;
    string property;
}

enum UiBindingDirection
{
    /// The control shows the property: a label or button shows it as text, a checkbox or
    /// slider as its value.
    display,
    /// User changes write the property: a checkbox or slider writes its value, a button writes
    /// `activationValue` each time it is activated.
    edit,
    /// Both.
    both,
}

struct UiBindingDescription
{
    UiControlHandle control;
    UiPropertyTarget target;
    UiBindingDirection direction;
    /// Written by an activated button. Its kind must be the property's kind.
    PropertyValue activationValue;
}

/// Identifies a binding of one `UiBindings`. Zero is never valid.
struct UiBindingHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

enum UiBindingStatus
{
    success,
    controlNotFound,
    domainNotFound,
    propertyNotFound,
    unsupportedDirection,
    invalidActivationValue,
    bindingNotFound,
}

/// Binds controls of any `UiCapability` provider to gameplay state held in components, so game
/// content and scripts connect interfaces to gameplay without per-frame code. Changes go through
/// the provider's listener and Core's component properties; this class draws nothing and runs no
/// loop. Displayed properties are pushed to their controls by one Sulfur Runtime prepare hook.
///
/// A binding ends when its control or its domain no longer exists. A property that cannot be read
/// or written is reported once on stderr and retried, because its component may be attached again.
final class UiBindings : UiControlListener
{
    private static struct Binding
    {
        UiBindingDescription description;
        UiControlKind controlKind;
        PropertyValueKind propertyKind;
        bool shown;
        PropertyValue lastShown;
        bool failing;
    }

    private EngineContext engine;
    private UiCapability ui;
    private Binding[ulong] bindings;
    private ulong nextBinding = 1;
    private sulfur_runtime_hook hook;
    private bool hookAdded;

    /// Listens to `capability` and, when `engine` has a runtime, registers the display hook.
    /// Call `destroy` before the capability's provider is deactivated.
    this(EngineContext engine, UiCapability capability)
    {
        this.engine = engine;
        ui = capability;
        ui.addListener(this);
        hookAdded = engine.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, uiBindingPriority,
            &synchronizeHook, cast(void*) this, &hook) == SULFUR_STATUS_SUCCESS;
    }

    void destroy()
    {
        if (ui is null)
            return;
        if (hookAdded)
            cast(void) engine.removeRuntimeHook(hook);
        hookAdded = false;
        ui.removeListener(this);
        ui = null;
        bindings = null;
    }

    UiBindingStatus bind(const UiBindingDescription description, out UiBindingHandle handle)
    {
        Binding binding;
        binding.description = description;
        if (ui is null || ui.controlKind(description.control, binding.controlKind) != UiStatus.success)
            return UiBindingStatus.controlNotFound;
        Domain domain;
        if (!engine.domains().lookup(description.target.domainIdentifier, domain))
            return UiBindingStatus.domainNotFound;
        PropertyValue current;
        if (domain.components().getProperty(description.target.entity, description.target.componentType,
            description.target.property, current) != ComponentStatus.success)
            return UiBindingStatus.propertyNotFound;
        binding.propertyKind = current.kind;

        const bool displays = description.direction != UiBindingDirection.edit;
        const bool edits = description.direction != UiBindingDirection.display;
        final switch (binding.controlKind)
        {
            case UiControlKind.column:
            case UiControlKind.row:
                return UiBindingStatus.unsupportedDirection;
            case UiControlKind.label:
                if (edits)
                    return UiBindingStatus.unsupportedDirection;
                break;
            case UiControlKind.button:
                if (edits && description.activationValue.kind != binding.propertyKind)
                    return UiBindingStatus.invalidActivationValue;
                break;
            case UiControlKind.checkbox:
            case UiControlKind.slider:
                if (!numeric(binding.propertyKind))
                    return UiBindingStatus.unsupportedDirection;
                break;
        }
        if (displays && current.kind == PropertyValueKind.unsupported)
            return UiBindingStatus.unsupportedDirection;
        handle = UiBindingHandle(nextBinding++);
        bindings[handle.value] = binding;
        return UiBindingStatus.success;
    }

    bool unbind(UiBindingHandle handle)
    {
        return bindings.remove(handle.value);
    }

    /// The live bindings of `control`.
    UiBindingHandle[] bindingsOf(UiControlHandle control)
    {
        UiBindingHandle[] handles;
        foreach (handle, binding; bindings)
        {
            if (binding.description.control == control)
                handles ~= UiBindingHandle(handle);
        }
        return handles;
    }

    /// Shows every displayed property whose value changed since it was last shown. The runtime
    /// hook calls this once per frame.
    void synchronize()
    {
        ulong[] ended;
        foreach (handle, ref binding; bindings)
        {
            if (binding.description.direction == UiBindingDirection.edit)
                continue;
            Domain domain;
            if (!engine.domains().lookup(binding.description.target.domainIdentifier, domain))
            {
                ended ~= handle;
                continue;
            }
            PropertyValue current;
            ComponentStatus read = domain.components().getProperty(binding.description.target.entity,
                binding.description.target.componentType, binding.description.target.property, current);
            if (read != ComponentStatus.success)
            {
                report(binding, "cannot read: " ~ to!string(read));
                continue;
            }
            if (binding.shown && sameValue(current, binding.lastShown))
                continue;
            UiStatus shown = show(binding, current);
            if (shown == UiStatus.controlNotFound)
            {
                ended ~= handle;
                continue;
            }
            if (shown != UiStatus.success)
            {
                report(binding, "cannot show: " ~ to!string(shown));
                continue;
            }
            binding.shown = true;
            binding.lastShown = current;
            binding.failing = false;
        }
        foreach (handle; ended)
            bindings.remove(handle);
    }

    void controlChanged(UiControlHandle control, UiControlChangeKind kind, double value)
    {
        foreach (handle, ref binding; bindings)
        {
            if (binding.description.control != control ||
                binding.description.direction == UiBindingDirection.display)
                continue;
            PropertyValue written;
            if (kind == UiControlChangeKind.activated)
            {
                if (binding.controlKind != UiControlKind.button)
                    continue;
                written = binding.description.activationValue;
            }
            else if (!fromNumber(binding.propertyKind, value, written))
            {
                report(binding, "value " ~ to!string(value) ~ " does not fit the property");
                continue;
            }
            Domain domain;
            if (!engine.domains().lookup(binding.description.target.domainIdentifier, domain))
                continue;
            ComponentStatus status = domain.components().setProperty(binding.description.target.entity,
                binding.description.target.componentType, binding.description.target.property, written);
            if (status != ComponentStatus.success)
            {
                report(binding, "cannot write: " ~ to!string(status));
                continue;
            }
            // The control already shows what the user chose; do not push it back.
            if (binding.description.direction == UiBindingDirection.both &&
                binding.controlKind != UiControlKind.button)
            {
                binding.shown = true;
                binding.lastShown = written;
            }
        }
    }

    private UiStatus show(ref Binding binding, const PropertyValue current)
    {
        UiControlHandle control = binding.description.control;
        if (binding.controlKind == UiControlKind.label || binding.controlKind == UiControlKind.button)
            return ui.setText(control, text(current));
        double number;
        if (!toNumber(current, number))
            return UiStatus.unsupportedOperation;
        return ui.setValue(control, number);
    }

    private static void report(ref Binding binding, string reason)
    {
        if (binding.failing)
            return;
        binding.failing = true;
        const UiPropertyTarget target = binding.description.target;
        stderr.writeln("bluelava.ui: warning: binding of ", target.componentType, ".", target.property,
            " on entity ", target.entity, " in domain '", target.domainIdentifier, "': ", reason, ".");
    }

    /// Compares only the field the kind uses: the others keep their defaults, and `double`'s is NaN.
    private static bool sameValue(const PropertyValue first, const PropertyValue second)
    {
        if (first.kind != second.kind)
            return false;
        final switch (first.kind)
        {
            case PropertyValueKind.boolean: return first.booleanValue == second.booleanValue;
            case PropertyValueKind.signedInteger: return first.signedValue == second.signedValue;
            case PropertyValueKind.unsignedInteger: return first.unsignedValue == second.unsignedValue;
            case PropertyValueKind.floatingPoint: return first.floatingValue == second.floatingValue;
            case PropertyValueKind.string:
            case PropertyValueKind.enumeration: return first.stringValue == second.stringValue;
            case PropertyValueKind.unsupported: return true;
        }
    }

    private static bool numeric(PropertyValueKind kind)
    {
        return kind == PropertyValueKind.boolean || kind == PropertyValueKind.signedInteger ||
            kind == PropertyValueKind.unsignedInteger || kind == PropertyValueKind.floatingPoint;
    }

    private static string text(const PropertyValue value)
    {
        final switch (value.kind)
        {
            case PropertyValueKind.boolean: return value.booleanValue ? "true" : "false";
            case PropertyValueKind.signedInteger: return to!string(value.signedValue);
            case PropertyValueKind.unsignedInteger: return to!string(value.unsignedValue);
            case PropertyValueKind.floatingPoint: return to!string(value.floatingValue);
            case PropertyValueKind.string:
            case PropertyValueKind.enumeration: return value.stringValue;
            case PropertyValueKind.unsupported: return "";
        }
    }

    private static bool toNumber(const PropertyValue value, out double number)
    {
        switch (value.kind)
        {
            case PropertyValueKind.boolean: number = value.booleanValue ? 1 : 0; return true;
            case PropertyValueKind.signedInteger: number = value.signedValue; return true;
            case PropertyValueKind.unsignedInteger: number = value.unsignedValue; return true;
            case PropertyValueKind.floatingPoint: number = value.floatingValue; return true;
            default: return false;
        }
    }

    private static bool fromNumber(PropertyValueKind kind, double number, out PropertyValue value)
    {
        if (!isFinite(number))
            return false;
        value.kind = kind;
        switch (kind)
        {
            case PropertyValueKind.boolean:
                value.booleanValue = number != 0;
                return true;
            case PropertyValueKind.signedInteger:
                if (number < long.min || number >= 0x1p63)
                    return false;
                value.signedValue = lround(number);
                return true;
            case PropertyValueKind.unsignedInteger:
                if (number < 0 || number >= 0x1p64)
                    return false;
                value.unsignedValue = cast(ulong) lround(number);
                return true;
            case PropertyValueKind.floatingPoint:
                value.floatingValue = number;
                return true;
            default:
                return false;
        }
    }

    private static extern(C) sulfur_status synchronizeHook(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            (cast(UiBindings) user).synchronize();
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }
}
