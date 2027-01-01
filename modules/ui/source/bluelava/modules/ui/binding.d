// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.binding;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainLifecycleState, DomainStepMode;
import bluelava.core.entity : Entity;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope,
    ConfigurationSettingPolicy, ManifestStatus, validateSettingValue;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.ui.api;
import bluelava.sulfur.native;
import std.conv : ConvException, to;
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
    /// Optional target kind; defaults to componentProperty so existing callers work unchanged.
    UiDefinitionBindingTargetKind targetKind = UiDefinitionBindingTargetKind.componentProperty;
    /// Optional entity name for deferred resolution when the entity is created after the UI.
    string entityName;
    /// Configuration or user preference setting identifier, or script value key.
    string settingIdentifier;
}

enum UiBindingDirection
{
    /// The control shows the property.
    display,
    /// User changes write the property.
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
    /// Which property of the control is bound; `automatic` preserves existing defaults.
    UiDefinitionBindingProperty controlProperty = UiDefinitionBindingProperty.automatic;
    /// Allows creating a binding before its target entity or component exists (resolved on sync).
    bool deferTargetResolution;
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
    unauthorizedOverride,
    invalidValue,
}

/// Binds controls of any `UiCapability` provider to gameplay state (entity component properties,
/// domain state, game configuration, authorized user preferences, and script-provided values and
/// collection models). Prevents update loops and removes bindings when controls or domains end.
final class UiBindings : UiControlListener, UiEventListener
{
    private static struct Binding
    {
        UiBindingDescription description;
        UiControlKind controlKind;
        PropertyValueKind propertyKind;
        bool targetResolved;
        bool shown;
        PropertyValue lastShown;
        ulong[] lastShownMulti;
        size_t lastCollectionVersion;
        bool failing;
    }

    private EngineContext engine;
    private UiCapability ui;
    private Binding[ulong] bindings;
    private ulong nextBinding = 1;
    private sulfur_runtime_hook hook;
    private bool hookAdded;
    private bool applyingProgrammaticWrite;

    // Script-provided values and collection models
    private PropertyValue[string] scriptValues;
    private ulong[][string] scriptMultiSelections;
    private UiCollectionItem[][string] scriptCollections;
    private size_t[string] scriptCollectionVersions;

    /// Listens to `capability` and, when `engine` has a runtime, registers the display hook.
    /// Call `destroy` before the capability's provider is deactivated.
    this(EngineContext engine, UiCapability capability)
    {
        this.engine = engine;
        ui = capability;
        ui.addListener(this);
        ui.addEventListener(this);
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
        ui.removeEventListener(this);
        ui = null;
        bindings = null;
        scriptValues.clear();
        scriptMultiSelections.clear();
        scriptCollections.clear();
        scriptCollectionVersions.clear();
    }

    // -------------------------------------------------------------------------
    // Script-provided values & collection models
    // -------------------------------------------------------------------------

    void setScriptValue(string key, PropertyValue value)
    {
        if (key.length != 0)
            scriptValues[key] = value;
    }

    bool getScriptValue(string key, out PropertyValue value) const
    {
        if (auto found = key in scriptValues)
        {
            value = *found;
            return true;
        }
        return false;
    }

    void setScriptMultiSelection(string key, const ulong[] items)
    {
        if (key.length != 0)
            scriptMultiSelections[key] = items.dup;
    }

    ulong[] getScriptMultiSelection(string key) const
    {
        if (auto found = key in scriptMultiSelections)
            return (*found).dup;
        return null;
    }

    void setScriptCollection(string key, const UiCollectionItem[] items)
    {
        if (key.length == 0)
            return;
        UiCollectionItem[] copied;
        copied.length = items.length;
        foreach (i, ref item; items)
        {
            copied[i].id = item.id;
            copied[i].parentId = item.parentId;
            copied[i].value = item.value;
            copied[i].text = item.text;
            copied[i].icon = item.icon;
            copied[i].image = item.image;
            copied[i].extent = item.extent;
            copied[i].flags = item.flags;
        }
        scriptCollections[key] = copied;
        if (auto ver = key in scriptCollectionVersions)
            ++(*ver);
        else
            scriptCollectionVersions[key] = 1;
    }

    // -------------------------------------------------------------------------
    // Binding management
    // -------------------------------------------------------------------------

    UiBindingStatus bind(const UiBindingDescription description, out UiBindingHandle handle)
    {
        Binding binding;
        binding.description = description;
        if (ui is null || ui.controlKind(description.control, binding.controlKind) != UiStatus.success)
            return UiBindingStatus.controlNotFound;

        const bool displays = description.direction != UiBindingDirection.edit;
        const bool edits = description.direction != UiBindingDirection.display;
        const prop = description.controlProperty;

        if (prop == UiDefinitionBindingProperty.collectionItems)
        {
            if (binding.controlKind != UiControlKind.collection || edits)
                return UiBindingStatus.unsupportedDirection;
            if (description.target.targetKind != UiDefinitionBindingTargetKind.scriptValue)
                return UiBindingStatus.unsupportedDirection;
            binding.targetResolved = true;
            handle = UiBindingHandle(nextBinding++);
            bindings[handle.value] = binding;
            return UiBindingStatus.success;
        }

        if (prop == UiDefinitionBindingProperty.multiSelection)
        {
            if (binding.controlKind != UiControlKind.collection)
                return UiBindingStatus.unsupportedDirection;
            if (description.target.targetKind != UiDefinitionBindingTargetKind.scriptValue)
                return UiBindingStatus.unsupportedDirection;
            binding.targetResolved = true;
            handle = UiBindingHandle(nextBinding++);
            bindings[handle.value] = binding;
            return UiBindingStatus.success;
        }

        // Resolve target metadata / current value unless deferred
        PropertyValue current;
        UiBindingStatus probeStatus = readTarget(binding.description.target, current, binding.description.target.entity);
        if (probeStatus == UiBindingStatus.success)
        {
            binding.propertyKind = current.kind;
            binding.targetResolved = true;
        }
        else if (description.deferTargetResolution &&
            description.target.targetKind == UiDefinitionBindingTargetKind.componentProperty)
        {
            binding.propertyKind = description.activationValue.kind != PropertyValueKind.unsupported
                ? description.activationValue.kind : PropertyValueKind.unsupported;
            binding.targetResolved = false;
        }
        else
        {
            return probeStatus;
        }

        // Validate configuration/userPreference write permissions up front
        if (edits && description.target.targetKind == UiDefinitionBindingTargetKind.effectiveSetting)
            return UiBindingStatus.unsupportedDirection;
        if (edits && (description.target.targetKind == UiDefinitionBindingTargetKind.configuration ||
            description.target.targetKind == UiDefinitionBindingTargetKind.userPreference ||
            description.target.targetKind == UiDefinitionBindingTargetKind.pendingPreference))
        {
            ConfigurationSettingPolicy policy;
            if (engine.configuration() is null ||
                !engine.configuration().lookupPolicy(description.target.settingIdentifier, policy))
                return UiBindingStatus.propertyNotFound;
            if (description.target.targetKind != UiDefinitionBindingTargetKind.configuration)
            {
                bool allowed = false;
                foreach (sc; policy.overridableScopes)
                    if (sc == ConfigurationScope.userPreferences)
                        allowed = true;
                if (!allowed)
                    return UiBindingStatus.unauthorizedOverride;
            }
        }

        // Validate control + direction + property kind compatibility
        if (prop == UiDefinitionBindingProperty.visible || prop == UiDefinitionBindingProperty.enabled)
        {
            if (edits)
                return UiBindingStatus.unsupportedDirection;
            if (binding.targetResolved && binding.propertyKind != PropertyValueKind.boolean &&
                !numeric(binding.propertyKind))
                return UiBindingStatus.unsupportedDirection;
        }
        else if (prop == UiDefinitionBindingProperty.automatic || prop == UiDefinitionBindingProperty.value ||
            prop == UiDefinitionBindingProperty.text || prop == UiDefinitionBindingProperty.selected ||
            prop == UiDefinitionBindingProperty.progress || prop == UiDefinitionBindingProperty.selection)
        {
            if (binding.targetResolved)
            {
                UiBindingStatus compat = validateControlCompatibility(binding.controlKind, prop,
                    binding.propertyKind, displays, edits, description.activationValue);
                if (compat != UiBindingStatus.success)
                    return compat;
            }
        }

        handle = UiBindingHandle(nextBinding++);
        bindings[handle.value] = binding;
        return UiBindingStatus.success;
    }

    bool unbind(UiBindingHandle handle)
    {
        return bindings.remove(handle.value);
    }

    /// Turns a value into the text that a control shows. `plain` is the value as it would otherwise appear.
    string delegate(UiControlHandle control, const PropertyValue value, string plain) formatText;

    /// Shows each displayed text again at the next `synchronize`, such as after a change of language.
    void showTextAgain()
    {
        foreach (ref binding; bindings)
            if (binding.description.direction != UiBindingDirection.edit && showsText(binding))
                binding.shown = false;
    }

    private static bool showsText(const ref Binding binding)
    {
        return (binding.controlKind == UiControlKind.label || binding.controlKind == UiControlKind.button) &&
            (binding.description.controlProperty == UiDefinitionBindingProperty.text ||
            binding.description.controlProperty == UiDefinitionBindingProperty.automatic);
    }

    private string shownText(const ref Binding binding, const PropertyValue value)
    {
        string plain = text(value);
        return formatText !is null && showsText(binding)
            ? formatText(binding.description.control, value, plain) : plain;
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
        if (ui is null)
            return;
        applyingProgrammaticWrite = true;
        scope (exit) applyingProgrammaticWrite = false;

        ulong[] ended;
        foreach (handle, ref binding; bindings)
        {
            // Check control still exists even for edit-only bindings so stale bindings clean up.
            UiControlKind kindCheck;
            if (ui.controlKind(binding.description.control, kindCheck) == UiStatus.controlNotFound)
            {
                ended ~= handle;
                continue;
            }
            if (binding.description.direction == UiBindingDirection.edit)
                continue;

            if (binding.description.controlProperty == UiDefinitionBindingProperty.collectionItems)
            {
                string key = scriptKey(binding.description.target);
                size_t* ver = key in scriptCollectionVersions;
                if (ver !is null && *ver != binding.lastCollectionVersion)
                {
                    if (auto items = key in scriptCollections)
                    {
                        foreach (item; *items)
                            cast(void) ui.insertCollectionItem(binding.description.control, item);
                    }
                    binding.lastCollectionVersion = *ver;
                }
                continue;
            }

            if (binding.description.controlProperty == UiDefinitionBindingProperty.multiSelection)
            {
                string key = scriptKey(binding.description.target);
                if (auto desired = key in scriptMultiSelections)
                {
                    if (!binding.shown || *desired != binding.lastShownMulti)
                    {
                        foreach (oldId; binding.lastShownMulti)
                            cast(void) ui.selectCollectionItem(binding.description.control, oldId, false);
                        foreach (newId; *desired)
                            cast(void) ui.selectCollectionItem(binding.description.control, newId, true);
                        binding.lastShownMulti = (*desired).dup;
                        binding.shown = true;
                    }
                }
                continue;
            }

            PropertyValue current;
            UiBindingStatus readStatus = readTarget(binding.description.target, current,
                binding.description.target.entity);
            if (readStatus == UiBindingStatus.domainNotFound)
            {
                if (!binding.description.deferTargetResolution)
                {
                    ended ~= handle;
                    continue;
                }
                continue;
            }
            if (readStatus != UiBindingStatus.success)
            {
                if (!binding.description.deferTargetResolution)
                    report(binding, "cannot read: " ~ to!string(readStatus));
                continue;
            }
            if (!binding.targetResolved)
            {
                binding.propertyKind = current.kind;
                binding.targetResolved = true;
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

    // Legacy listener: preserves existing behavior for tests/providers that emit UiControlListener.
    void controlChanged(UiControlHandle control, UiControlChangeKind kind, double value)
    {
        if (applyingProgrammaticWrite)
            return;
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
                if (!binding.targetResolved)
                {
                    PropertyValue probed;
                    if (readTarget(binding.description.target, probed, binding.description.target.entity) ==
                        UiBindingStatus.success)
                    {
                        binding.propertyKind = probed.kind;
                        binding.targetResolved = true;
                    }
                }
                written = binding.description.activationValue;
            }
            else if (!fromNumber(binding.propertyKind, value, written))
            {
                report(binding, "value " ~ to!string(value) ~ " does not fit the property");
                continue;
            }
            writeBack(binding, written);
        }
    }

    // Typed event listener: handles text fields, switches, radio buttons, dropdowns, collections,
    // toggle buttons, checkboxes, and slider commits without update loops!
    void onUiEvent(const UiEvent ev)
    {
        if (applyingProgrammaticWrite)
            return;
        foreach (handle, ref binding; bindings)
        {
            if (binding.description.control != ev.control ||
                binding.description.direction == UiBindingDirection.display)
                continue;

            if (binding.description.controlProperty == UiDefinitionBindingProperty.multiSelection &&
                ev.kind == UiEventKind.collectionSelectionChanged)
            {
                string key = binding.description.target.settingIdentifier;
                auto selected = ui.collectionSelectedItems(ev.control);
                scriptMultiSelections[key] = selected;
                binding.lastShownMulti = selected.dup;
                binding.shown = true;
                continue;
            }

            if (!binding.targetResolved)
            {
                PropertyValue probed;
                if (readTarget(binding.description.target, probed, binding.description.target.entity) ==
                    UiBindingStatus.success)
                {
                    binding.propertyKind = probed.kind;
                    binding.targetResolved = true;
                }
                else
                {
                    continue;
                }
            }

            PropertyValue written;
            bool shouldWrite = false;
            switch (ev.kind)
            {
            case UiEventKind.textChanged:
                if (binding.controlKind == UiControlKind.textField)
                {
                    shouldWrite = fromString(binding.propertyKind, ev.text, written);
                }
                break;
            case UiEventKind.switchChanged:
                if (binding.controlKind == UiControlKind.toggleSwitch)
                {
                    shouldWrite = fromNumber(binding.propertyKind, ev.flag ? 1.0 : 0.0, written);
                }
                break;
            case UiEventKind.selectedChanged:
                if (binding.controlKind == UiControlKind.button ||
                    binding.controlKind == UiControlKind.radioButton)
                {
                    shouldWrite = fromNumber(binding.propertyKind, ev.flag ? 1.0 : 0.0, written);
                }
                break;
            case UiEventKind.dropdownSelectionChanged:
                if (binding.controlKind == UiControlKind.dropdown)
                {
                    if (binding.propertyKind == PropertyValueKind.string ||
                        binding.propertyKind == PropertyValueKind.enumeration)
                    {
                        written.kind = binding.propertyKind;
                        written.stringValue = ev.text;
                        shouldWrite = true;
                    }
                    else
                    {
                        shouldWrite = fromNumber(binding.propertyKind, cast(double) ev.itemId, written);
                    }
                }
                break;
            case UiEventKind.collectionSelectionChanged:
                if (binding.controlKind == UiControlKind.collection && ev.flag)
                {
                    if (binding.propertyKind == PropertyValueKind.string ||
                        binding.propertyKind == PropertyValueKind.enumeration)
                    {
                        written.kind = binding.propertyKind;
                        written.stringValue = ev.text.length != 0 ? ev.text : to!string(ev.itemId);
                        shouldWrite = true;
                    }
                    else
                    {
                        shouldWrite = fromNumber(binding.propertyKind, cast(double) ev.itemId, written);
                    }
                }
                break;
            default:
                break;
            }
            if (shouldWrite)
                writeBack(binding, written);
        }
    }

    // -------------------------------------------------------------------------
    // Target read / write / validation
    // -------------------------------------------------------------------------

    private UiBindingStatus readTarget(const ref UiPropertyTarget target, out PropertyValue value,
        ref ulong resolvedEntity)
    {
        final switch (target.targetKind)
        {
        case UiDefinitionBindingTargetKind.componentProperty:
            Domain domain;
            if (!engine.domains().lookup(target.domainIdentifier, domain))
                return UiBindingStatus.domainNotFound;
            ulong entId = resolvedEntity != 0 ? resolvedEntity : target.entity;
            if (entId == 0 && target.entityName.length != 0)
            {
                foreach (candidate; domain.entities().enumerate())
                {
                    if (candidate.name() == target.entityName)
                    {
                        entId = candidate.id();
                        resolvedEntity = entId;
                        break;
                    }
                }
            }
            if (entId == 0)
                return UiBindingStatus.propertyNotFound;
            if (domain.components().getProperty(entId, target.componentType, target.property, value) !=
                ComponentStatus.success)
                return UiBindingStatus.propertyNotFound;
            return UiBindingStatus.success;

        case UiDefinitionBindingTargetKind.domainState:
            Domain domain;
            if (!engine.domains().lookup(target.domainIdentifier, domain))
                return UiBindingStatus.domainNotFound;
            switch (target.property)
            {
            case "timeScale":
                value.kind = PropertyValueKind.floatingPoint;
                value.floatingValue = domain.timeScale();
                return UiBindingStatus.success;
            case "elapsedSimulationSeconds":
                value.kind = PropertyValueKind.floatingPoint;
                value.floatingValue = cast(double) domain.elapsedSimulationNanoseconds() / 1_000_000_000.0;
                return UiBindingStatus.success;
            case "paused":
                value.kind = PropertyValueKind.boolean;
                value.booleanValue = domain.state() == DomainLifecycleState.paused;
                return UiBindingStatus.success;
            case "stepMode":
                value.kind = PropertyValueKind.enumeration;
                value.stringValue = to!string(domain.stepMode());
                return UiBindingStatus.success;
            case "entityCount":
                value.kind = PropertyValueKind.unsignedInteger;
                value.unsignedValue = domain.entities().count();
                return UiBindingStatus.success;
            default:
                return UiBindingStatus.propertyNotFound;
            }

        case UiDefinitionBindingTargetKind.configuration:
        case UiDefinitionBindingTargetKind.userPreference:
            if (engine.configuration() is null ||
                !engine.configuration().get(target.settingIdentifier, value))
                return UiBindingStatus.propertyNotFound;
            return UiBindingStatus.success;

        case UiDefinitionBindingTargetKind.pendingPreference:
            import bluelava.core.configuration : SettingRuntimeState;
            SettingRuntimeState state;
            if (!engine.configuration().settingState(target.settingIdentifier, state))
                return UiBindingStatus.propertyNotFound;
            value = state.hasPendingChange ? state.pendingValue : state.requested;
            return value.kind == PropertyValueKind.unsupported
                ? UiBindingStatus.propertyNotFound : UiBindingStatus.success;

        case UiDefinitionBindingTargetKind.effectiveSetting:
            return engine.configuration().effectiveValue(target.settingIdentifier, value)
                ? UiBindingStatus.success : UiBindingStatus.propertyNotFound;

        case UiDefinitionBindingTargetKind.scriptValue:
            if (auto found = scriptKey(target) in scriptValues)
            {
                value = *found;
                return UiBindingStatus.success;
            }
            return UiBindingStatus.propertyNotFound;
        }
    }

    private static string scriptKey(const UiPropertyTarget target)
    {
        return target.settingIdentifier.length != 0 ? target.settingIdentifier : target.property;
    }

    private void writeBack(ref Binding binding, const PropertyValue written)
    {
        const target = binding.description.target;
        final switch (target.targetKind)
        {
        case UiDefinitionBindingTargetKind.componentProperty:
            Domain domain;
            if (!engine.domains().lookup(target.domainIdentifier, domain))
                return;
            ComponentStatus status = domain.components().setProperty(target.entity,
                target.componentType, target.property, written);
            if (status != ComponentStatus.success)
            {
                report(binding, "cannot write: " ~ to!string(status));
                return;
            }
            break;

        case UiDefinitionBindingTargetKind.domainState:
            Domain domain;
            if (!engine.domains().lookup(target.domainIdentifier, domain))
                return;
            if (target.property == "timeScale" && written.kind == PropertyValueKind.floatingPoint)
                cast(void) domain.setTimeScale(written.floatingValue);
            else if (target.property == "paused" && written.kind == PropertyValueKind.boolean)
            {
                if (written.booleanValue)
                    cast(void) domain.pause();
                else
                    cast(void) domain.resume();
            }
            else
            {
                report(binding, "domain state property '" ~ target.property ~ "' is read-only");
                return;
            }
            break;

        case UiDefinitionBindingTargetKind.configuration:
        case UiDefinitionBindingTargetKind.userPreference:
        case UiDefinitionBindingTargetKind.pendingPreference:
            if (engine.configuration() is null)
                return;
            ConfigurationSettingPolicy policy;
            if (!engine.configuration().lookupPolicy(target.settingIdentifier, policy) ||
                !validateSettingValue(policy, written))
            {
                report(binding, "value rejected by configuration policy");
                return;
            }
            auto env = engine.modules().actualExecutionEnvironment();
            if (target.targetKind == UiDefinitionBindingTargetKind.pendingPreference)
            {
                auto status = engine.configuration().stageUserPreference(target.settingIdentifier, written, env);
                if (status != ManifestStatus.success)
                {
                    report(binding, "configuration rejected override: " ~ to!string(status));
                    return;
                }
            }
            else if (target.targetKind == UiDefinitionBindingTargetKind.userPreference)
            {
                auto applyRes = engine.configuration().setUserPreference(
                    target.settingIdentifier, written, env, false, true);
                if (!applyRes.ok())
                {
                    report(binding, "configuration rejected override: " ~ to!string(applyRes.status));
                    return;
                }
                if (applyRes.persistenceError.length != 0)
                    report(binding, "user preference persistence failed: " ~ applyRes.persistenceError);
            }
            else
            {
                ManifestStatus st = engine.configuration().setRuntimeValue(
                    target.settingIdentifier, written, env);
                if (st != ManifestStatus.success)
                {
                    report(binding, "configuration rejected override: " ~ to!string(st));
                    return;
                }
            }
            break;

        case UiDefinitionBindingTargetKind.effectiveSetting:
            return;

        case UiDefinitionBindingTargetKind.scriptValue:
            scriptValues[scriptKey(target)] = written;
            break;
        }

        if (binding.description.direction == UiBindingDirection.both &&
            binding.controlKind != UiControlKind.button)
        {
            binding.shown = true;
            binding.lastShown = written;
        }
    }

    private UiStatus show(ref Binding binding, const PropertyValue current)
    {
        UiControlHandle control = binding.description.control;
        final switch (binding.description.controlProperty)
        {
        case UiDefinitionBindingProperty.visible:
            double v;
            if (!toNumber(current, v))
                return UiStatus.unsupportedOperation;
            return ui.setVisible(control, v != 0.0);
        case UiDefinitionBindingProperty.enabled:
            double v;
            if (!toNumber(current, v))
                return UiStatus.unsupportedOperation;
            return ui.setEnabled(control, v != 0.0);
        case UiDefinitionBindingProperty.text:
            return ui.setText(control, shownText(binding, current));
        case UiDefinitionBindingProperty.selected:
            double v;
            if (!toNumber(current, v))
                return UiStatus.unsupportedOperation;
            return ui.setSelected(control, v != 0.0);
        case UiDefinitionBindingProperty.progress:
        case UiDefinitionBindingProperty.value:
            double number;
            if (!toNumber(current, number))
                return UiStatus.unsupportedOperation;
            return ui.setValue(control, number);
        case UiDefinitionBindingProperty.selection:
            if (binding.controlKind == UiControlKind.dropdown)
            {
                double itemId;
                if (toNumber(current, itemId) && itemId >= 0)
                    return ui.selectDropdownItem(control, cast(ulong) lround(itemId));
                return ui.setDropdownQuery(control, text(current));
            }
            if (binding.controlKind == UiControlKind.collection)
            {
                double itemId;
                if (toNumber(current, itemId) && itemId >= 0)
                    return ui.selectCollectionItem(control, cast(ulong) lround(itemId), true);
            }
            return UiStatus.unsupportedOperation;
        case UiDefinitionBindingProperty.multiSelection:
        case UiDefinitionBindingProperty.collectionItems:
            return UiStatus.success;
        case UiDefinitionBindingProperty.automatic:
            if (binding.controlKind == UiControlKind.label ||
                binding.controlKind == UiControlKind.button ||
                binding.controlKind == UiControlKind.textField)
                return ui.setText(control, shownText(binding, current));
            if (binding.controlKind == UiControlKind.radioButton)
            {
                double v;
                if (!toNumber(current, v))
                    return UiStatus.unsupportedOperation;
                return ui.setSelected(control, v != 0.0);
            }
            if (binding.controlKind == UiControlKind.dropdown)
            {
                double itemId;
                if (toNumber(current, itemId) && itemId >= 0)
                    return ui.selectDropdownItem(control, cast(ulong) lround(itemId));
                return ui.setDropdownQuery(control, text(current));
            }
            double number;
            if (!toNumber(current, number))
                return UiStatus.unsupportedOperation;
            return ui.setValue(control, number);
        }
    }

    private static UiBindingStatus validateControlCompatibility(UiControlKind controlKind,
        UiDefinitionBindingProperty prop, PropertyValueKind propertyKind, bool displays, bool edits,
        const PropertyValue activationValue)
    {
        if (displays && propertyKind == PropertyValueKind.unsupported)
            return UiBindingStatus.unsupportedDirection;
        if (prop == UiDefinitionBindingProperty.text)
            return UiBindingStatus.success;
        if (prop == UiDefinitionBindingProperty.selected)
            return numeric(propertyKind) ? UiBindingStatus.success : UiBindingStatus.unsupportedDirection;
        if (prop == UiDefinitionBindingProperty.progress || prop == UiDefinitionBindingProperty.value)
            return numeric(propertyKind) ? UiBindingStatus.success : UiBindingStatus.unsupportedDirection;
        if (prop == UiDefinitionBindingProperty.selection)
            return UiBindingStatus.success;

        final switch (controlKind)
        {
        case UiControlKind.column:
        case UiControlKind.row:
        case UiControlKind.pane:
        case UiControlKind.modal:
        case UiControlKind.tabs:
        case UiControlKind.splitter:
        case UiControlKind.scrollbar:
            return UiBindingStatus.unsupportedDirection;
        case UiControlKind.label:
            return edits ? UiBindingStatus.unsupportedDirection : UiBindingStatus.success;
        case UiControlKind.button:
            if (edits && activationValue.kind != propertyKind &&
                !(propertyKind == PropertyValueKind.boolean && activationValue.kind == PropertyValueKind.unsupported))
                return UiBindingStatus.invalidActivationValue;
            return UiBindingStatus.success;
        case UiControlKind.checkbox:
        case UiControlKind.toggleSwitch:
        case UiControlKind.radioButton:
        case UiControlKind.slider:
            return numeric(propertyKind) ? UiBindingStatus.success : UiBindingStatus.unsupportedDirection;
        case UiControlKind.progress:
            return (!edits && numeric(propertyKind)) ? UiBindingStatus.success : UiBindingStatus.unsupportedDirection;
        case UiControlKind.textField:
        case UiControlKind.dropdown:
        case UiControlKind.collection:
            return UiBindingStatus.success;
        }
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
            case PropertyValueKind.array: return first.arrayValue is second.arrayValue;
            case PropertyValueKind.map: return first.mapValue is second.mapValue;
            case PropertyValueKind.bytes: return first.bytesValue == second.bytesValue;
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
            case PropertyValueKind.array:
            case PropertyValueKind.map:
            case PropertyValueKind.bytes:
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

    private static bool fromString(PropertyValueKind kind, string textVal, out PropertyValue value)
    {
        value.kind = kind;
        try
        {
            switch (kind)
            {
            case PropertyValueKind.string:
            case PropertyValueKind.enumeration:
                value.stringValue = textVal;
                return true;
            case PropertyValueKind.boolean:
                value.booleanValue = textVal == "true" || textVal == "1";
                return true;
            case PropertyValueKind.signedInteger:
                value.signedValue = to!long(textVal);
                return true;
            case PropertyValueKind.unsignedInteger:
                value.unsignedValue = to!ulong(textVal);
                return true;
            case PropertyValueKind.floatingPoint:
                double d = to!double(textVal);
                if (!isFinite(d))
                    return false;
                value.floatingValue = d;
                return true;
            default:
                return false;
            }
        }
        catch (ConvException)
        {
            return false;
        }
    }

    /// Converts a declarative `UiDefinitionValue` (from Wardrobe) into a Core `PropertyValue`.
    static PropertyValue toPropertyValue(const UiDefinitionValue val)
    {
        PropertyValue result;
        final switch (val.kind)
        {
        case UiDefinitionValueKind.none:
            result.kind = PropertyValueKind.unsupported;
            break;
        case UiDefinitionValueKind.boolean:
            result.kind = PropertyValueKind.boolean;
            result.booleanValue = val.booleanValue;
            break;
        case UiDefinitionValueKind.signedInteger:
            result.kind = PropertyValueKind.signedInteger;
            result.signedValue = val.signedValue;
            break;
        case UiDefinitionValueKind.unsignedInteger:
            result.kind = PropertyValueKind.unsignedInteger;
            result.unsignedValue = val.unsignedValue;
            break;
        case UiDefinitionValueKind.floatingPoint:
            result.kind = PropertyValueKind.floatingPoint;
            result.floatingValue = val.floatingValue;
            break;
        case UiDefinitionValueKind.stringValue:
            result.kind = PropertyValueKind.string;
            result.stringValue = val.stringValue;
            break;
        case UiDefinitionValueKind.enumeration:
            result.kind = PropertyValueKind.enumeration;
            result.stringValue = val.stringValue;
            break;
        }
        return result;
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
