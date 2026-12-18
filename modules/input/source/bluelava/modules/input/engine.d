// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.engine;

import bluelava.core.configuration : ConfigurationManager;
import bluelava.core.context : EngineContext;
import bluelava.core.manifest : ConfigurationScope, ConfigurationSettingPolicy, ManifestStatus;
import bluelava.core.resource : ResourceId, ResourceProvider;
import bluelava.core.trust : ContentOrigin, ExecutableKind, NativeModuleCandidate, NativeModuleSource;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.input.api;
import bluelava.modules.input.events;
import bluelava.sulfur.native;
import std.algorithm.mutation : remove;
import std.algorithm.searching : canFind, countUntil;
import std.algorithm.sorting : sort;
import std.conv : to;
import std.math : abs, isFinite, sqrt;

enum inputAllowRebindingSetting = "input.allowRebinding";
enum inputDeadZoneScaleSetting = "input.deadZoneScale";
enum inputSensitivityScaleSetting = "input.sensitivityScale";

/// Registers input configuration defaults with `ConfigurationManager`.
ManifestStatus registerInputSettings(ConfigurationManager configuration)
{
    if (configuration is null)
        return ManifestStatus.invalidSettingPolicy;

    auto registerIfAbsent = (ConfigurationSettingPolicy policy) {
        ConfigurationSettingPolicy existing;
        if (configuration.lookupPolicy(policy.identifier, existing))
            return ManifestStatus.success;
        return configuration.registerEngineDefault(policy);
    };

    ConfigurationSettingPolicy allowRebind;
    allowRebind.identifier = inputAllowRebindingSetting;
    allowRebind.displayName = "Allow Input Rebinding";
    allowRebind.valueKind = PropertyValueKind.boolean;
    allowRebind.defaultValue = PropertyValue(PropertyValueKind.boolean, true);
    allowRebind.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent,
        ConfigurationScope.modification, ConfigurationScope.userPreferences];
    auto st = registerIfAbsent(allowRebind);
    if (st != ManifestStatus.success)
        return st;

    ConfigurationSettingPolicy deadZoneScale;
    deadZoneScale.identifier = inputDeadZoneScaleSetting;
    deadZoneScale.displayName = "Input Dead Zone Scale";
    deadZoneScale.valueKind = PropertyValueKind.floatingPoint;
    deadZoneScale.defaultValue.kind = PropertyValueKind.floatingPoint;
    deadZoneScale.defaultValue.floatingValue = 1.0;
    deadZoneScale.hasMinimum = true;
    deadZoneScale.minimum = 0.0;
    deadZoneScale.hasMaximum = true;
    deadZoneScale.maximum = 4.0;
    deadZoneScale.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent,
        ConfigurationScope.modification, ConfigurationScope.userPreferences];
    st = registerIfAbsent(deadZoneScale);
    if (st != ManifestStatus.success)
        return st;

    ConfigurationSettingPolicy sensitivityScale;
    sensitivityScale.identifier = inputSensitivityScaleSetting;
    sensitivityScale.displayName = "Input Sensitivity Scale";
    sensitivityScale.valueKind = PropertyValueKind.floatingPoint;
    sensitivityScale.defaultValue.kind = PropertyValueKind.floatingPoint;
    sensitivityScale.defaultValue.floatingValue = 1.0;
    sensitivityScale.hasMinimum = true;
    sensitivityScale.minimum = 0.05;
    sensitivityScale.hasMaximum = true;
    sensitivityScale.maximum = 10.0;
    sensitivityScale.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent,
        ConfigurationScope.modification, ConfigurationScope.userPreferences];
    return registerIfAbsent(sensitivityScale);
}

/// Library-neutral input action, binding, context, timing, preference, and domain-latch engine.
/// Used by `SulfurInputModule` and reusable by any alternative `bluelava.input` provider.
final class InputActionEngine
{
    private struct ActionOwnerKey
    {
        ulong owner;
        string action;
    }

    private struct BindingOwnerKey
    {
        ulong owner;
        string bindingId;
    }

    private struct BindingLiveState
    {
        bool active;
        double scalar = 0.0;
        double x = 0.0;
        double y = 0.0;
        double positiveVal = 0.0;
        double negativeVal = 0.0;
        double upVal = 0.0;
        double downVal = 0.0;
        double leftVal = 0.0;
        double rightVal = 0.0;
        bool[] chordActive;
        InputDeviceHandle device;
        ulong contactId;
        ulong pressedAtNs;
        ulong lastRepeatNs;
    }

    private struct DomainLatch
    {
        bool pressed;
        bool released;
        bool repeated;
        bool cancelled;
        double deltaScalar = 0.0;
        double deltaX = 0.0;
        double deltaY = 0.0;
        ulong timestampNs;
        InputDeviceHandle device;
        bool hasEvent;
    }

    private struct OwnerContexts
    {
        bool[string] active;
        bool[string] suppressed;
        ulong[string] revisions;
    }

    private EngineContext context;
    private InputContextDefinition[string] contextDefs;
    private string[] contextOrder;
    private InputActionDefinition[string] actionDefs;
    private string[] actionOrder;
    private InputBindingDefinition[] defaultBindings;
    private InputBindingOverride[string] overrides;
    private InputBindingDefinition[] effectiveBindings;
    private ulong nextGeneratedBindingId = 1;

    private OwnerContexts[ulong] ownerContexts;
    private ulong nextContextRevision = 1;
    private BindingLiveState[BindingOwnerKey] bindingStates;
    private InputActionState[ActionOwnerKey] actionStates;
    private DomainLatch[ActionOwnerKey][ulong] domainLatches;
    private bool[ulong] registeredDomains;

    private InputOwnerId[ulong] deviceOwners;
    private InputOwnerId[string] domainOwners;
    private uint[ulong] deviceModifiers;
    private uint currentModifiers;

    private bool textEntryActive;
    private bool modalBlockingActive;

    private InputUserPreferenceStore preferenceStore;
    private string preferenceGameId;
    private InputListener[] listeners;

    this(EngineContext context)
    {
        this.context = context;
        if (context !is null && context.configuration() !is null)
            cast(void) registerInputSettings(context.configuration());
    }

    void reset()
    {
        cancelAllActiveActions(0);
        bindingStates.clear();
        actionStates.clear();
        domainLatches.clear();
        registeredDomains.clear();
        deviceModifiers.clear();
        currentModifiers = 0;
        listeners = null;
    }

    // -------------------------------------------------------------------------
    // Ownership
    // -------------------------------------------------------------------------

    void setDeviceOwner(InputDeviceHandle device, InputOwnerId owner)
    {
        if (!device.isValid())
            return;
        if (owner.value == 0)
            deviceOwners.remove(device.value);
        else
            deviceOwners[device.value] = owner;
    }

    InputOwnerId deviceOwner(InputDeviceHandle device) const
    {
        const(InputOwnerId)* found = device.value in deviceOwners;
        return found is null ? InputOwnerId.init : *found;
    }

    void setDomainOwner(string domainIdentifier, InputOwnerId owner)
    {
        if (domainIdentifier.length == 0)
            return;
        if (owner.value == 0)
            domainOwners.remove(domainIdentifier);
        else
            domainOwners[domainIdentifier] = owner;
    }

    InputOwnerId domainOwner(string domainIdentifier) const
    {
        const(InputOwnerId)* found = domainIdentifier in domainOwners;
        return found is null ? InputOwnerId.init : *found;
    }

    // -------------------------------------------------------------------------
    // Definitions, contexts, actions, bindings
    // -------------------------------------------------------------------------

    InputStatus loadDefinition(const InputDefinitionDocument definition, out InputFailure failure)
    {
        InputStatus status = validateInputDefinition(definition, failure);
        if (status != InputStatus.success)
            return status;
        foreach (ctx; definition.contexts)
        {
            status = registerContext(ctx, failure);
            if (status != InputStatus.success)
                return status;
        }
        foreach (action; definition.actions)
        {
            status = registerAction(action, failure);
            if (status != InputStatus.success)
                return status;
        }
        foreach (binding; definition.bindings)
        {
            InputBindingDefinition copy = cloneBinding(binding);
            if (copy.sourceOrigin.length == 0)
                copy.sourceOrigin = definition.origin.length != 0 ? definition.origin : definition.identifier;
            status = registerBinding(copy, failure);
            if (status != InputStatus.success)
                return status;
        }
        return InputStatus.success;
    }

    InputStatus loadDefinitionResource(string resourceIdentifier, out InputFailure failure)
    {
        if (context is null || context.resources() is null)
        {
            failure = InputFailure(InputStatus.unavailable, resourceIdentifier, "resource registry unavailable");
            return failure.status;
        }
        string providerId;
        ResourceId resId;
        ResourceProvider provider = context.resources().resolve(resourceIdentifier, providerId, resId);
        if (provider is null)
        {
            // Fallback: check default "game" provider if bare identifier or @input:id was passed.
            provider = context.resources().get("game");
            providerId = "game";
            resId = ResourceId(resourceIdentifier);
        }
        if (provider is null)
        {
            failure = InputFailure(InputStatus.notFound, resourceIdentifier, "no resource provider serves this input definition");
            return failure.status;
        }
        // Check ContentTrust for non-first-party origins (expansions / mods).
        if (context.contentTrust() !is null)
        {
            ContentOrigin origin;
            if (context.contentTrust().providerOrigin(providerId, origin))
            {
                if (origin.source == NativeModuleSource.communityModification ||
                    (origin.source == NativeModuleSource.officialExpansion && !origin.integrityVerified))
                {
                    string reason;
                    if (!context.contentTrust().policy().permitsGameplayScripts(origin, reason))
                    {
                        failure = InputFailure(InputStatus.unauthorized, resourceIdentifier,
                            "input definition from untrusted origin: " ~ reason);
                        return failure.status;
                    }
                }
            }
        }
        auto defProvider = cast(InputDefinitionProvider) provider;
        if (defProvider is null)
        {
            failure = InputFailure(InputStatus.unsupported, resourceIdentifier,
                "resource provider '" ~ providerId ~ "' does not supply input definitions");
            return failure.status;
        }
        string id = stripDrawerPrefix(resId.value, "input");
        InputDefinitionDocument doc;
        string error;
        if (!defProvider.loadInputDefinition(id, doc, error))
        {
            failure = InputFailure(InputStatus.notFound, resourceIdentifier, error);
            return failure.status;
        }
        if (doc.origin.length == 0)
            doc.origin = providerId;
        return loadDefinition(doc, failure);
    }

    InputStatus registerContext(const InputContextDefinition def, out InputFailure failure)
    {
        if (def.identifier.length == 0)
        {
            failure = InputFailure(InputStatus.invalidDefinition, "", "context requires an identifier");
            return failure.status;
        }
        if ((def.identifier in contextDefs) is null)
            contextOrder ~= def.identifier;
        contextDefs[def.identifier] = def;
        if (def.activeByDefault)
            activateContext(def.identifier, InputOwnerId.init);
        return InputStatus.success;
    }

    InputStatus registerAction(const InputActionDefinition def, out InputFailure failure)
    {
        if (def.identifier.length == 0)
        {
            failure = InputFailure(InputStatus.invalidDefinition, "", "action requires an identifier");
            return failure.status;
        }
        if ((def.identifier in actionDefs) is null)
            actionOrder ~= def.identifier;
        actionDefs[def.identifier] = def;
        return InputStatus.success;
    }

    InputStatus registerBinding(const InputBindingDefinition binding, out InputFailure failure)
    {
        InputStatus status = validateInputBinding(binding, failure);
        if (status != InputStatus.success)
            return status;
        InputBindingDefinition stored = cloneBinding(binding);
        if (stored.identifier.length == 0)
            stored.identifier = stored.action ~ "#" ~ to!string(nextGeneratedBindingId++);
        if (stored.context.length == 0)
        {
            if (auto act = stored.action in actionDefs)
                stored.context = act.contextIdentifier;
        }
        bool replaced = false;
        foreach (ref existing; defaultBindings)
        {
            if (existing.identifier == stored.identifier)
            {
                existing = stored;
                replaced = true;
                break;
            }
        }
        if (!replaced)
            defaultBindings ~= stored;
        rebuildEffectiveBindings();
        return InputStatus.success;
    }

    InputContextDefinition[] contexts() const
    {
        InputContextDefinition[] list;
        foreach (id; contextOrder)
        {
            if (auto found = id in contextDefs)
                list ~= *found;
        }
        return list;
    }

    InputActionDefinition[] actions() const
    {
        InputActionDefinition[] list;
        foreach (id; actionOrder)
        {
            if (auto found = id in actionDefs)
                list ~= *found;
        }
        return list;
    }

    InputBindingDefinition[] bindings(string actionIdentifier = null) const
    {
        InputBindingDefinition[] list;
        foreach (ref b; effectiveBindings)
        {
            if (actionIdentifier.length == 0 || b.action == actionIdentifier)
                list ~= cloneBinding(b);
        }
        return list;
    }

    InputStatus activateContext(string contextIdentifier, InputOwnerId owner = InputOwnerId.init)
    {
        if ((contextIdentifier in contextDefs) is null)
            return InputStatus.notFound;
        auto oc = owner.value in ownerContexts;
        if (oc is null)
        {
            ownerContexts[owner.value] = OwnerContexts.init;
            oc = owner.value in ownerContexts;
        }
        oc.revisions[contextIdentifier] = nextContextRevision++;
        oc.active[contextIdentifier] = true;
        oc.suppressed.remove(contextIdentifier);
        return InputStatus.success;
    }

    InputStatus deactivateContext(string contextIdentifier, InputOwnerId owner = InputOwnerId.init)
    {
        if ((contextIdentifier in contextDefs) is null)
            return InputStatus.notFound;
        auto oc = owner.value in ownerContexts;
        if (oc !is null)
        {
            oc.revisions[contextIdentifier] = nextContextRevision++;
            oc.active.remove(contextIdentifier);
            oc.suppressed.remove(contextIdentifier);
        }
        cancelContextActions(contextIdentifier, owner, 0);
        return InputStatus.success;
    }

    bool isContextActive(string contextIdentifier, InputOwnerId owner = InputOwnerId.init) const
    {
        auto oc = owner.value in ownerContexts;
        if (oc !is null)
        {
            if ((contextIdentifier in oc.suppressed) !is null)
                return false;
            if ((contextIdentifier in oc.active) !is null)
                return true;
        }
        if (owner.value != 0)
        {
            auto sharedOc = 0UL in ownerContexts;
            if (sharedOc !is null && (contextIdentifier in sharedOc.suppressed) is null &&
                (contextIdentifier in sharedOc.active) !is null)
                return true;
        }
        return false;
    }

    string[] activeContexts(InputOwnerId owner = InputOwnerId.init) const
    {
        string[] list;
        foreach (id; contextOrder)
        {
            if (isContextActive(id, owner))
                list ~= id;
        }
        list.sort!((a, b) {
            const pa = contextDefs[a].priority;
            const pb = contextDefs[b].priority;
            return pa != pb ? pa > pb : a < b;
        });
        return list;
    }

    InputStatus setContextPriority(string contextIdentifier, int priority)
    {
        auto found = contextIdentifier in contextDefs;
        if (found is null)
            return InputStatus.notFound;
        found.priority = priority;
        return InputStatus.success;
    }

    bool isContextSuppressed(string identifier, InputOwnerId owner)
    {
        auto contexts = owner.value in ownerContexts;
        return contexts !is null && (identifier in contexts.suppressed) !is null;
    }

    ulong contextRevision(string identifier, InputOwnerId owner) const
    {
        auto contexts = owner.value in ownerContexts;
        if (contexts is null)
            return 0;
        auto revision = identifier in contexts.revisions;
        return revision is null ? 0 : *revision;
    }

    InputStatus suppressContext(string contextIdentifier, bool suppressed, InputOwnerId owner = InputOwnerId.init)
    {
        if ((contextIdentifier in contextDefs) is null)
            return InputStatus.notFound;
        auto oc = owner.value in ownerContexts;
        if (oc is null)
        {
            ownerContexts[owner.value] = OwnerContexts.init;
            oc = owner.value in ownerContexts;
        }
        oc.revisions[contextIdentifier] = nextContextRevision++;
        if (suppressed)
        {
            oc.suppressed[contextIdentifier] = true;
            cancelContextActions(contextIdentifier, owner, 0);
        }
        else
        {
            oc.suppressed.remove(contextIdentifier);
        }
        return InputStatus.success;
    }

    InputStatus setActionEnabled(string actionIdentifier, bool enabled)
    {
        auto found = actionIdentifier in actionDefs;
        if (found is null)
            return InputStatus.notFound;
        found.enabled = enabled;
        if (!enabled)
            cancelActionForAllOwners(actionIdentifier, 0);
        return InputStatus.success;
    }

    bool isActionEnabled(string actionIdentifier) const
    {
        auto found = actionIdentifier in actionDefs;
        return found !is null && found.enabled;
    }

    // -------------------------------------------------------------------------
    // Rebinding, conflicts, preferences
    // -------------------------------------------------------------------------

    bool rebindingAllowed()
    {
        if (context is null || context.configuration() is null)
            return true;
        PropertyValue value;
        if (context.configuration().get(inputAllowRebindingSetting, value) &&
            value.kind == PropertyValueKind.boolean)
            return value.booleanValue;
        return true;
    }

    double deadZoneScale()
    {
        if (context is null || context.configuration() is null)
            return 1.0;
        PropertyValue value;
        if (context.configuration().get(inputDeadZoneScaleSetting, value) &&
            value.kind == PropertyValueKind.floatingPoint && isFinite(value.floatingValue))
            return value.floatingValue;
        return 1.0;
    }

    double sensitivityScale()
    {
        if (context is null || context.configuration() is null)
            return 1.0;
        PropertyValue value;
        if (context.configuration().get(inputSensitivityScaleSetting, value) &&
            value.kind == PropertyValueKind.floatingPoint && isFinite(value.floatingValue))
            return value.floatingValue;
        return 1.0;
    }

    InputStatus setBindingOverride(const InputBindingOverride overrideEntry, out InputFailure failure)
    {
        if (!rebindingAllowed())
        {
            failure = InputFailure(InputStatus.unauthorized, overrideEntry.bindingIdentifier,
                "input rebinding is disabled by configuration");
            return failure.status;
        }
        string id = overrideEntry.bindingIdentifier.length != 0
            ? overrideEntry.bindingIdentifier : overrideEntry.binding.identifier;
        if (id.length == 0)
        {
            failure = InputFailure(InputStatus.invalidDefinition, "", "binding override requires a bindingIdentifier");
            return failure.status;
        }
        foreach (ref def; defaultBindings)
        {
            if (def.identifier == id && !def.allowRebind)
            {
                failure = InputFailure(InputStatus.unauthorized, id, "this binding does not allow rebinding");
                return failure.status;
            }
        }
        InputBindingOverride copy = cloneOverride(overrideEntry);
        copy.bindingIdentifier = id;
        if (!copy.removed)
        {
            copy.binding = cloneBinding(overrideEntry.binding);
            copy.binding.identifier = id;
            if (copy.binding.action.length == 0)
                copy.binding.action = copy.action;
            if (copy.binding.context.length == 0)
                copy.binding.context = copy.context;
            InputStatus valid = validateInputBinding(copy.binding, failure);
            if (valid != InputStatus.success)
                return valid;
        }
        auto previous = id in overrides;
        InputBindingOverride previousValue;
        if (previous !is null)
            previousValue = *previous;
        bool hadOverride = previous !is null;
        overrides[id] = copy;
        if (preferenceStore !is null && saveUserPreferences(failure) != InputStatus.success)
        {
            if (hadOverride)
                overrides[id] = previousValue;
            else
                overrides.remove(id);
            return failure.status;
        }
        cancelBindingForAllOwners(id, 0);
        rebuildEffectiveBindings();
        return InputStatus.success;
    }

    InputStatus restoreDefaultBindings(string actionIdentifier = null)
    {
        import std.algorithm.searching : any;
        if (!rebindingAllowed())
            return InputStatus.unauthorized;
        auto previous = overrides.dup;
        foreach (id, ref entry; previous)
        {
            if (actionIdentifier.length == 0 || entry.action == actionIdentifier ||
                entry.binding.action == actionIdentifier ||
                defaultBindings.any!(binding => binding.identifier == id && binding.action == actionIdentifier))
            {
                overrides.remove(id);
            }
        }
        if (previous.length == overrides.length)
            return InputStatus.success;
        InputFailure failure;
        if (preferenceStore !is null && saveUserPreferences(failure) != InputStatus.success)
        {
            overrides = previous;
            return failure.status;
        }
        foreach (id; previous.byKey)
        {
            if ((id in overrides) is null)
                cancelBindingForAllOwners(id, 0);
        }
        rebuildEffectiveBindings();
        return InputStatus.success;
    }

    InputBindingConflict[] detectBindingConflicts(string contextIdentifier = null) const
    {
        InputBindingConflict[] conflicts;
        for (size_t i = 0; i < effectiveBindings.length; ++i)
        {
            const a = effectiveBindings[i];
            if (contextIdentifier.length != 0 && a.context != contextIdentifier)
                continue;
            for (size_t j = i + 1; j < effectiveBindings.length; ++j)
            {
                const b = effectiveBindings[j];
                if (a.context != b.context)
                    continue;
                if (a.requiredModifiers != b.requiredModifiers)
                    continue;
                string sharedControl;
                if (bindingsOverlapControl(a, b, sharedControl))
                {
                    conflicts ~= InputBindingConflict(
                        a.context, a.identifier, a.action,
                        b.identifier, b.action, sharedControl,
                        "bindings share control '" ~ sharedControl ~ "' in context '" ~ a.context ~ "'"
                    );
                }
            }
        }
        return conflicts;
    }

    InputUserPreferences exportUserPreferences(string gameIdentifier) const
    {
        InputUserPreferences prefs;
        prefs.gameIdentifier = gameIdentifier.length != 0 ? gameIdentifier : preferenceGameId;
        foreach (id, ref ov; overrides)
            prefs.overrides ~= cloneOverride(ov);
        return prefs;
    }

    InputStatus applyUserPreferences(const InputUserPreferences preferences, out InputFailure failure)
    {
        auto attachedStore = preferenceStore;
        preferenceStore = null;
        scope (exit) preferenceStore = attachedStore;
        foreach (ov; preferences.overrides)
        {
            InputStatus st = setBindingOverride(ov, failure);
            if (st != InputStatus.success)
                return st;
        }
        return InputStatus.success;
    }

    void setUserPreferenceStore(InputUserPreferenceStore store, string gameIdentifier)
    {
        preferenceStore = store;
        preferenceGameId = gameIdentifier;
    }

    InputStatus saveUserPreferences(out InputFailure failure)
    {
        if (preferenceStore is null || preferenceGameId.length == 0)
        {
            failure = InputFailure(InputStatus.unavailable, preferenceGameId,
                "no writable user preferences store is configured");
            return failure.status;
        }
        string error;
        if (!preferenceStore.saveInputUserPreferences(exportUserPreferences(preferenceGameId), error))
        {
            failure = InputFailure(InputStatus.failed, preferenceGameId, error);
            return failure.status;
        }
        return InputStatus.success;
    }

    // -------------------------------------------------------------------------
    // UI / Text coordination state
    // -------------------------------------------------------------------------

    void setTextEntryActive(bool active)
    {
        if (textEntryActive == active)
            return;
        textEntryActive = active;
        if (active)
            cancelNonTextAllowedActions(0);
    }

    bool isTextEntryActive() const
    {
        return textEntryActive;
    }

    void setModalBlockingActive(bool active)
    {
        if (modalBlockingActive == active)
            return;
        modalBlockingActive = active;
        if (active)
            cancelNonGlobalActions(0);
    }

    bool isModalBlockingActive() const
    {
        return modalBlockingActive;
    }

    // -------------------------------------------------------------------------
    // Domain lifecycle & latches
    // -------------------------------------------------------------------------

    void registerDomain(ulong domainId)
    {
        if (domainId != 0)
            registeredDomains[domainId] = true;
    }

    void unregisterDomain(ulong domainId)
    {
        registeredDomains.remove(domainId);
        domainLatches.remove(domainId);
    }

    void consumeDomainStep(ulong domainId)
    {
        domainLatches.remove(domainId);
    }

    bool actionState(string actionIdentifier, out InputActionState state,
        InputOwnerId owner = InputOwnerId.init) const
    {
        auto act = actionIdentifier in actionDefs;
        if (act is null)
            return false;
        auto found = ActionOwnerKey(owner.value, actionIdentifier) in actionStates;
        if (found !is null)
        {
            state = *found;
            return true;
        }
        state = InputActionState.init;
        state.action = actionIdentifier;
        state.context = act.contextIdentifier;
        state.owner = owner;
        state.current.kind = act.valueKind;
        state.previous.kind = act.valueKind;
        return true;
    }

    bool domainActionState(ulong domainId, string actionIdentifier, out InputActionState state,
        InputOwnerId owner = InputOwnerId.init) const
    {
        if (!actionState(actionIdentifier, state, owner))
            return false;
        // Domain-step view: edge transitions and relative deltas come exclusively from that domain's latch
        // so fixed/variable/manual stepping never misses transitions or applies them twice!
        state.pressed = false;
        state.released = false;
        state.repeated = false;
        state.cancelled = false;
        state.deltaScalar = 0.0;
        state.deltaX = 0.0;
        state.deltaY = 0.0;
        if (auto perDomain = domainId in domainLatches)
        {
            if (auto latch = ActionOwnerKey(owner.value, actionIdentifier) in *perDomain)
            {
                state.pressed = latch.pressed;
                state.released = latch.released;
                state.repeated = latch.repeated;
                state.cancelled = latch.cancelled;
                state.deltaScalar = latch.deltaScalar;
                state.deltaX = latch.deltaX;
                state.deltaY = latch.deltaY;
                if (latch.hasEvent)
                {
                    state.timestampNanoseconds = latch.timestampNs;
                    state.originatingDevice = latch.device;
                }
                if (state.current.kind == InputActionValueKind.relative2)
                {
                    state.current.x = latch.deltaX;
                    state.current.y = latch.deltaY;
                    state.current.active = latch.deltaX != 0.0 || latch.deltaY != 0.0;
                    state.active = state.current.active;
                }
            }
        }
        state.held = state.active && !state.pressed && !state.released && !state.cancelled;
        if (state.cancelled)
            state.phase = InputActionPhase.cancelled;
        else if (state.pressed)
            state.phase = InputActionPhase.pressed;
        else if (state.released)
            state.phase = InputActionPhase.released;
        else if (state.repeated)
            state.phase = InputActionPhase.repeated;
        else if (state.active)
            state.phase = InputActionPhase.held;
        else
            state.phase = InputActionPhase.inactive;
        return true;
    }

    // -------------------------------------------------------------------------
    // Listeners
    // -------------------------------------------------------------------------

    void addListener(InputListener listener)
    {
        if (listener !is null && listeners.countUntil(listener) < 0)
            listeners ~= listener;
    }

    void removeListener(InputListener listener)
    {
        ptrdiff_t idx = listeners.countUntil(listener);
        if (idx >= 0)
            listeners = listeners.remove(idx);
    }

    // -------------------------------------------------------------------------
    // Programmatic / UI-generated gameplay action trigger
    // -------------------------------------------------------------------------

    InputStatus triggerAction(string actionIdentifier, InputActionValue value,
        InputOwnerId owner = InputOwnerId.init, ulong timestampNanoseconds = 0)
    {
        auto act = actionIdentifier in actionDefs;
        if (act is null)
            return InputStatus.notFound;
        if (!act.enabled)
            return InputStatus.success;

        const key = ActionOwnerKey(owner.value, actionIdentifier);
        InputActionState prev;
        if (auto existing = key in actionStates)
            prev = *existing;
        else
        {
            prev.action = actionIdentifier;
            prev.context = act.contextIdentifier;
            prev.owner = owner;
            prev.current.kind = act.valueKind;
            prev.previous.kind = act.valueKind;
        }

        InputActionValue normalized = value;
        normalized.kind = act.valueKind;
        InputActionState next = prev;
        next.previous = prev.current;
        next.current = normalized;
        next.active = normalized.active;
        next.pressed = normalized.active && !prev.active;
        next.released = !normalized.active && prev.active;
        next.repeated = false;
        next.held = normalized.active && prev.active;
        next.cancelled = false;
        next.deltaScalar = normalized.scalar - prev.current.scalar;
        next.deltaX = normalized.kind == InputActionValueKind.relative2 ? normalized.x : (normalized.x - prev.current.x);
        next.deltaY = normalized.kind == InputActionValueKind.relative2 ? normalized.y : (normalized.y - prev.current.y);
        next.timestampNanoseconds = timestampNanoseconds;
        next.originatingDevice = InputDeviceHandle.init;

        if (next.pressed)
            next.phase = InputActionPhase.pressed;
        else if (next.released)
            next.phase = InputActionPhase.released;
        else if (next.active)
            next.phase = InputActionPhase.changed;
        else
            next.phase = InputActionPhase.inactive;

        actionStates[key] = next;
        recordDomainLatch(key, next);
        emitActionState(next);
        return InputStatus.success;
    }

    // -------------------------------------------------------------------------
    // Physical & virtual event processing
    // -------------------------------------------------------------------------

    void notifyDeviceEvent(const InputDeviceEvent event)
    {
        if (event.kind == InputDeviceEventKind.disconnected)
            cancelDeviceActions(event.device, event.monotonicNanoseconds);
        else if (event.kind == InputDeviceEventKind.focusChanged && !event.focused)
            cancelDeviceActions(event.device, event.monotonicNanoseconds);
        else if (event.kind == InputDeviceEventKind.eventsLost)
            cancelAllActiveActions(event.monotonicNanoseconds);

        if (context !is null && !context.isDestroyed())
        {
            auto payload = InputDeviceEventPayload.fromEvent(context.id(), event);
            cast(void) context.emitEvent(&inputDeviceEventType, &payload);
        }
        foreach (listener; listeners.dup)
            listener.onInputDevice(event);
    }

    /// Processes a physical or injected control event.
    /// `globalOnly`: true during high-priority observation (handles global actions & safe releases).
    /// `textSessionActive`: true when Sulfur has an active text input session on this window.
    bool processControlEvent(
        const InputDeviceInfo device,
        const InputControlInfo control,
        InputControlEventKind kind,
        double value,
        double x,
        double y,
        uint modifiers,
        ulong contactId,
        ulong timestampNs,
        bool globalOnly,
        bool textSessionActive)
    {
        if (kind == InputControlEventKind.modifiersChanged)
        {
            deviceModifiers[device.handle.value] = modifiers;
            currentModifiers = modifiers;
            return false;
        }
        if (modifiers != 0)
        {
            deviceModifiers[device.handle.value] = modifiers;
            currentModifiers = modifiers;
        }
        else if (auto cachedMods = device.handle.value in deviceModifiers)
        {
            modifiers = *cachedMods;
        }

        if (kind == InputControlEventKind.contactCancelled)
        {
            cancelContactActions(device.handle, contactId, timestampNs);
            return false;
        }
        if (kind == InputControlEventKind.pointerLeft)
            return false;

        const bool isRelease = kind == InputControlEventKind.keyReleased ||
            kind == InputControlEventKind.buttonReleased ||
            kind == InputControlEventKind.contactEnded ||
            kind == InputControlEventKind.gestureEnded;
        const bool isRepeat = kind == InputControlEventKind.keyRepeated;
        const bool suppressForText = (textSessionActive || textEntryActive) &&
            (kind == InputControlEventKind.keyPressed || kind == InputControlEventKind.keyRepeated);

        const InputOwnerId owner = deviceOwner(device.handle);
        string[] orderedContexts = activeContexts(owner);

        // Also include global contexts if registered and active.
        bool consumedByContext = false;
        bool blockedLower = false;

        // First: if `globalOnly` is true and this is a release, silently release any held bindings
        // that match this device/control even if UI consumed the release, preventing stuck keys!
        if (globalOnly && isRelease)
        {
            foreach (ref binding; effectiveBindings)
            {
                const bKey = BindingOwnerKey(owner.value, binding.identifier);
                if (auto live = bKey in bindingStates)
                {
                    if (live.active && live.device == device.handle &&
                        bindingMatchesControl(binding, device, control, kind))
                    {
                        updateBindingFromEvent(binding, owner, device, control, kind, value, x, y,
                            modifiers, contactId, timestampNs, isRelease, isRepeat);
                    }
                }
            }
        }

        // Evaluate contexts in priority order (plus global actions).
        bool[string] visitedContexts;
        foreach (ctxId; orderedContexts)
        {
            visitedContexts[ctxId] = true;
            const ctxDef = contextDefs[ctxId];
            if (blockedLower && !ctxDef.globalContext)
                continue;
            if (modalBlockingActive && !ctxDef.globalContext)
                continue;

            bool matchedInContext = false;
            // Consumption hides the event from lower contexts only. Every binding of this context
            // still sees it, so two actions that read opposite halves of one axis both update.
            bool consumedHere = false;
            foreach (ref binding; effectiveBindings)
            {
                if (binding.context != ctxId)
                    continue;
                auto act = binding.action in actionDefs;
                if (act is null || !act.enabled)
                    continue;
                if (globalOnly && !act.globalAction && !ctxDef.globalContext)
                    continue;
                if (!globalOnly && (act.globalAction || ctxDef.globalContext))
                    continue;
                if (suppressForText && !act.allowDuringTextInput && !isRelease)
                    continue;
                if (consumedByContext && !isRelease)
                    continue;
                if (!bindingMatchesControl(binding, device, control, kind))
                    continue;

                bool changed = updateBindingFromEvent(binding, owner, device, control, kind, value, x, y,
                    modifiers, contactId, timestampNs, isRelease, isRepeat);
                if (changed)
                {
                    matchedInContext = true;
                    if (ctxDef.consumesMatchedInputs && act.consumeInput)
                        consumedHere = true;
                }
            }
            if (consumedHere)
                consumedByContext = true;
            if (ctxDef.blocksLowerContexts && !ctxDef.globalContext)
                blockedLower = true;
            (cast(void) matchedInContext);
        }

        // Also evaluate standalone global actions whose context is empty or global.
        if (globalOnly)
        {
            foreach (ref binding; effectiveBindings)
            {
                if (binding.context.length != 0 && (binding.context in visitedContexts) !is null)
                    continue;
                auto act = binding.action in actionDefs;
                if (act is null || !act.enabled || !act.globalAction)
                    continue;
                if (suppressForText && !act.allowDuringTextInput && !isRelease)
                    continue;
                if (!bindingMatchesControl(binding, device, control, kind))
                    continue;
                updateBindingFromEvent(binding, owner, device, control, kind, value, x, y,
                    modifiers, contactId, timestampNs, isRelease, isRepeat);
            }
        }

        return consumedByContext;
    }

    /// Reconciles live state for a single control after Sulfur state synchronization.
    void reconcileControlState(const InputDeviceInfo device, const InputControlInfo control,
        double currentValue, ulong timestampNs)
    {
        const InputOwnerId owner = deviceOwner(device.handle);
        foreach (ref binding; effectiveBindings)
        {
            const bKey = BindingOwnerKey(owner.value, binding.identifier);
            auto live = bKey in bindingStates;
            if (live is null || !live.active || live.device != device.handle)
                continue;
            if (!matchControl(binding.primary, device, control))
                continue;
            if (abs(currentValue) < binding.activationThreshold)
            {
                live.active = false;
                live.scalar = 0.0;
                live.x = 0.0;
                live.y = 0.0;
                recomputeAction(binding.action, binding.context, owner, device.handle,
                    timestampNs, false, false, 0.0, 0.0);
            }
        }
    }

    /// Applies keyboard levels that never produced a press or release event.
    /// A dropped edge leaves the binding idle while the key is down, or stuck after it is up.
    void recoverKeyboardLevels(const InputDeviceInfo device, ulong timestampNs, bool textSessionActive,
        scope bool delegate(string logicalName, uint code, out InputControlInfo control, out double value) readKey)
    {
        string[64] names;
        uint[64] codes;
        size_t count;
        foreach (ref binding; effectiveBindings)
        {
            if (binding.kind != InputBindingKind.control)
                continue;
            const deviceClass = binding.primary.deviceClass;
            if (deviceClass != InputDeviceClassification.unknown &&
                deviceClass != InputDeviceClassification.keyboard)
                continue;
            const uint code = canonicalControlCode(binding.primary.control);
            if (code == 0 || binding.primary.control.length == 0)
                continue;
            bool seen;
            foreach (i; 0 .. count)
            {
                if (codes[i] == code)
                    seen = true;
            }
            if (seen || count >= names.length)
                continue;
            names[count] = binding.primary.control;
            codes[count] = code;
            ++count;
        }

        const InputOwnerId owner = deviceOwner(device.handle);
        foreach (sample; 0 .. count)
        {
            InputControlInfo control;
            double value;
            if (!readKey(names[sample], codes[sample], control, value))
                continue;
            InputControlMatch primary;
            bool named;
            foreach (ref binding; effectiveBindings)
            {
                if (binding.kind == InputBindingKind.control && binding.primary.control == names[sample])
                {
                    primary = binding.primary;
                    named = true;
                    break;
                }
            }
            if (!named || !matchControl(primary, device, control))
                continue;
            const bool down = value >= 0.5;
            bool held;
            foreach (ref binding; effectiveBindings)
            {
                if (binding.kind != InputBindingKind.control || binding.primary.control != names[sample])
                    continue;
                const bKey = BindingOwnerKey(owner.value, binding.identifier);
                if (auto live = bKey in bindingStates)
                    held = held || (live.active && live.device == device.handle);
            }
            if (down == held)
                continue;
            const kind = down ? InputControlEventKind.keyPressed : InputControlEventKind.keyReleased;
            const double level = down ? 1.0 : 0.0;
            processControlEvent(device, control, kind, level, 0, 0, 0, 0, timestampNs,
                true, textSessionActive);
            processControlEvent(device, control, kind, level, 0, 0, 0, 0, timestampNs,
                false, textSessionActive);
        }
    }

    /// Advances configured software repeat timers for held bindings.
    void advanceRepeats(ulong nowNs)
    {
        if (nowNs == 0)
            return;
        foreach (ref binding; effectiveBindings)
        {
            auto act = binding.action in actionDefs;
            if (act is null || !act.enabled)
                continue;
            const double delaySec = binding.repeatEnabled && binding.repeatDelaySeconds > 0.0
                ? binding.repeatDelaySeconds : act.repeatDelaySeconds;
            const double intervalSec = binding.repeatEnabled && binding.repeatIntervalSeconds > 0.0
                ? binding.repeatIntervalSeconds : act.repeatIntervalSeconds;
            if (intervalSec <= 0.0)
                continue;
            const ulong delayNs = cast(ulong)(delaySec * 1_000_000_000.0);
            const ulong intervalNs = cast(ulong)(intervalSec * 1_000_000_000.0);
            foreach (bKey, ref live; bindingStates)
            {
                if (bKey.bindingId != binding.identifier || !live.active)
                    continue;
                if (live.pressedAtNs == 0)
                    live.pressedAtNs = nowNs;
                const ulong referenceNs = live.lastRepeatNs != 0 ? live.lastRepeatNs : live.pressedAtNs;
                const ulong needed = live.lastRepeatNs != 0 ? intervalNs : delayNs;
                if (nowNs >= referenceNs && (nowNs - referenceNs) >= needed)
                {
                    live.lastRepeatNs = nowNs;
                    recomputeAction(binding.action, binding.context, InputOwnerId(bKey.owner),
                        live.device, nowNs, true, false, 0.0, 0.0);
                }
            }
        }
    }

    void cancelDeviceActions(InputDeviceHandle device, ulong timestampNs)
    {
        struct Affected { ulong owner; string action; string ctx; }
        Affected[] affected;
        foreach (bKey, ref live; bindingStates)
        {
            if (live.active && live.device == device)
            {
                live = BindingLiveState.init;
                foreach (ref b; effectiveBindings)
                {
                    if (b.identifier == bKey.bindingId)
                        affected ~= Affected(bKey.owner, b.action, b.context);
                }
            }
        }
        foreach (item; affected)
            recomputeAction(item.action, item.ctx, InputOwnerId(item.owner), device, timestampNs,
                false, true, 0.0, 0.0);
    }

    void cancelAllActiveActions(ulong timestampNs)
    {
        struct Affected { ulong owner; string action; string ctx; InputDeviceHandle device; }
        Affected[] affected;
        foreach (bKey, ref live; bindingStates)
        {
            if (live.active)
            {
                auto dev = live.device;
                live = BindingLiveState.init;
                foreach (ref b; effectiveBindings)
                {
                    if (b.identifier == bKey.bindingId)
                        affected ~= Affected(bKey.owner, b.action, b.context, dev);
                }
            }
        }
        foreach (item; affected)
            recomputeAction(item.action, item.ctx, InputOwnerId(item.owner), item.device, timestampNs,
                false, true, 0.0, 0.0);
    }

    // -------------------------------------------------------------------------
    // Internal helpers
    // -------------------------------------------------------------------------

    private void cancelContactActions(InputDeviceHandle device, ulong contactId, ulong timestampNs)
    {
        struct Affected { ulong owner; string action; string ctx; }
        Affected[] affected;
        foreach (bKey, ref live; bindingStates)
        {
            if (live.active && live.device == device && live.contactId == contactId)
            {
                live = BindingLiveState.init;
                foreach (ref b; effectiveBindings)
                {
                    if (b.identifier == bKey.bindingId)
                        affected ~= Affected(bKey.owner, b.action, b.context);
                }
            }
        }
        foreach (item; affected)
            recomputeAction(item.action, item.ctx, InputOwnerId(item.owner), device, timestampNs,
                false, true, 0.0, 0.0);
    }

    private void cancelContextActions(string contextIdentifier, InputOwnerId owner, ulong timestampNs)
    {
        string[] actionsToRecompute;
        foreach (ref b; effectiveBindings)
        {
            if (b.context != contextIdentifier)
                continue;
            const bKey = BindingOwnerKey(owner.value, b.identifier);
            if (auto live = bKey in bindingStates)
            {
                if (live.active)
                {
                    *live = BindingLiveState.init;
                    if (!actionsToRecompute.canFind(b.action))
                        actionsToRecompute ~= b.action;
                }
            }
        }
        foreach (actId; actionsToRecompute)
            recomputeAction(actId, contextIdentifier, owner, InputDeviceHandle.init, timestampNs,
                false, true, 0.0, 0.0);
    }

    private void cancelNonTextAllowedActions(ulong timestampNs)
    {
        struct Affected { ulong owner; string action; string ctx; }
        Affected[] affected;
        foreach (ref b; effectiveBindings)
        {
            auto act = b.action in actionDefs;
            if (act is null || act.allowDuringTextInput)
                continue;
            foreach (bKey, ref live; bindingStates)
            {
                if (bKey.bindingId == b.identifier && live.active)
                {
                    live = BindingLiveState.init;
                    affected ~= Affected(bKey.owner, b.action, b.context);
                }
            }
        }
        foreach (aKey, ref st; actionStates)
        {
            if (!st.active)
                continue;
            auto act = aKey.action in actionDefs;
            if (act is null || act.allowDuringTextInput)
                continue;
            affected ~= Affected(aKey.owner, aKey.action, st.context);
        }
        foreach (item; affected)
            recomputeAction(item.action, item.ctx, InputOwnerId(item.owner), InputDeviceHandle.init,
                timestampNs, false, true, 0.0, 0.0);
    }

    private void cancelNonGlobalActions(ulong timestampNs)
    {
        struct Affected { ulong owner; string action; string ctx; }
        Affected[] affected;
        foreach (ref b; effectiveBindings)
        {
            auto act = b.action in actionDefs;
            auto ctx = b.context in contextDefs;
            if ((act !is null && act.globalAction) || (ctx !is null && ctx.globalContext))
                continue;
            foreach (bKey, ref live; bindingStates)
            {
                if (bKey.bindingId == b.identifier && live.active)
                {
                    live = BindingLiveState.init;
                    affected ~= Affected(bKey.owner, b.action, b.context);
                }
            }
        }
        foreach (aKey, ref st; actionStates)
        {
            if (!st.active)
                continue;
            auto act = aKey.action in actionDefs;
            auto ctx = st.context in contextDefs;
            if ((act !is null && act.globalAction) || (ctx !is null && ctx.globalContext))
                continue;
            affected ~= Affected(aKey.owner, aKey.action, st.context);
        }
        foreach (item; affected)
            recomputeAction(item.action, item.ctx, InputOwnerId(item.owner), InputDeviceHandle.init,
                timestampNs, false, true, 0.0, 0.0);
    }

    private void cancelActionForAllOwners(string actionIdentifier, ulong timestampNs)
    {
        ulong[] owners;
        foreach (key, ref st; actionStates)
        {
            if (key.action == actionIdentifier && st.active)
                owners ~= key.owner;
        }
        foreach (ref b; effectiveBindings)
        {
            if (b.action != actionIdentifier)
                continue;
            foreach (bKey, ref live; bindingStates)
            {
                if (bKey.bindingId == b.identifier)
                    live = BindingLiveState.init;
            }
        }
        auto act = actionIdentifier in actionDefs;
        string ctx = act !is null ? act.contextIdentifier : null;
        foreach (ownerId; owners)
            recomputeAction(actionIdentifier, ctx, InputOwnerId(ownerId), InputDeviceHandle.init,
                timestampNs, false, true, 0.0, 0.0);
    }

    private void cancelBindingForAllOwners(string bindingId, ulong timestampNs)
    {
        foreach (bKey, ref live; bindingStates)
        {
            if (bKey.bindingId == bindingId && live.active)
            {
                live = BindingLiveState.init;
                foreach (ref b; effectiveBindings)
                {
                    if (b.identifier == bindingId)
                        recomputeAction(b.action, b.context, InputOwnerId(bKey.owner),
                            InputDeviceHandle.init, timestampNs, false, true, 0.0, 0.0);
                }
            }
        }
    }

    private void rebuildEffectiveBindings()
    {
        effectiveBindings = null;
        bool[string] seen;
        foreach (ref def; defaultBindings)
        {
            seen[def.identifier] = true;
            if (auto ov = def.identifier in overrides)
            {
                if (!ov.removed)
                {
                    InputBindingDefinition merged = cloneBinding(ov.binding);
                    if (merged.action.length == 0)
                        merged.action = def.action;
                    if (merged.context.length == 0)
                        merged.context = def.context;
                    effectiveBindings ~= merged;
                }
            }
            else
            {
                effectiveBindings ~= cloneBinding(def);
            }
        }
        foreach (id, ref ov; overrides)
        {
            if ((id in seen) is null && !ov.removed)
                effectiveBindings ~= cloneBinding(ov.binding);
        }
    }

    private bool updateBindingFromEvent(
        const ref InputBindingDefinition binding,
        InputOwnerId owner,
        const InputDeviceInfo device,
        const InputControlInfo control,
        InputControlEventKind kind,
        double rawValue,
        double x,
        double y,
        uint modifiers,
        ulong contactId,
        ulong timestampNs,
        bool isRelease,
        bool isRepeat)
    {
        if (!isRelease)
        {
            if ((modifiers & binding.requiredModifiers) != binding.requiredModifiers)
                return false;
            if ((modifiers & binding.forbiddenModifiers) != 0)
                return false;
        }

        const bKey = BindingOwnerKey(owner.value, binding.identifier);
        auto livePtr = bKey in bindingStates;
        if (livePtr is null)
        {
            bindingStates[bKey] = BindingLiveState.init;
            livePtr = bKey in bindingStates;
        }

        const double dzScale = deadZoneScale();
        const double sensScale = sensitivityScale();
        double relDx = 0.0;
        double relDy = 0.0;

        double normScalar(double v)
        {
            double normalized = v;
            if (control.kind == InputControlKind.absoluteAxis ||
                control.kind == InputControlKind.trigger ||
                control.kind == InputControlKind.pressure ||
                control.kind == InputControlKind.tilt)
            {
                if (control.maximum > control.minimum)
                {
                    if (control.minimum < 0.0)
                    {
                        const double mid = (control.minimum + control.maximum) * 0.5;
                        const double half = (control.maximum - control.minimum) * 0.5;
                        normalized = (v - mid) / half;
                    }
                    else
                    {
                        normalized = (v - control.minimum) / (control.maximum - control.minimum);
                    }
                }
            }
            double dz = binding.deadZone * dzScale;
            if (dz >= 0.99) dz = 0.99;
            if (dz < 0.0) dz = 0.0;
            if (abs(normalized) <= dz)
                normalized = 0.0;
            else if (dz > 0.0 && abs(normalized) <= 1.0)
            {
                const double sign = normalized < 0.0 ? -1.0 : 1.0;
                normalized = sign * ((abs(normalized) - dz) / (1.0 - dz));
            }
            if (binding.invert)
                normalized = -normalized;
            return normalized * binding.scale * binding.sensitivity * sensScale;
        }

        final switch (binding.kind)
        {
        case InputBindingKind.control:
            if (kind == InputControlEventKind.pointerMoved || kind == InputControlEventKind.relativeChanged ||
                kind == InputControlEventKind.scrolled)
            {
                if (kind == InputControlEventKind.pointerMoved)
                {
                    const double factor = (binding.invert ? -1.0 : 1.0) * binding.scale * binding.sensitivity * sensScale;
                    if (binding.interpretation == InputInterpretation.absolute)
                    {
                        livePtr.x = x * factor;
                        livePtr.y = y * factor;
                        livePtr.active = true;
                        livePtr.device = device.handle;
                    }
                    else
                    {
                        relDx = x * factor;
                        relDy = y * factor;
                        livePtr.device = device.handle;
                    }
                }
                else if (kind == InputControlEventKind.scrolled)
                {
                    const double shaped = normScalar(rawValue);
                    if (binding.targetAxis == InputBindingAxis.x)
                        relDx = shaped;
                    else
                        relDy = shaped;
                    livePtr.scalar = shaped;
                    livePtr.device = device.handle;
                }
                else
                {
                    const double shaped = normScalar(rawValue);
                    if (binding.targetAxis == InputBindingAxis.x ||
                        control.logicalName == "pointer.delta_x")
                        relDx = shaped;
                    else if (binding.targetAxis == InputBindingAxis.y ||
                        control.logicalName == "pointer.delta_y")
                        relDy = shaped;
                    livePtr.scalar = shaped;
                    livePtr.device = device.handle;
                }
                recomputeAction(binding.action, binding.context, owner, device.handle, timestampNs,
                    false, false, relDx, relDy);
                return true;
            }
            if (kind == InputControlEventKind.keyPressed || kind == InputControlEventKind.keyRepeated ||
                kind == InputControlEventKind.buttonPressed)
            {
                // A repeat is not a new press. After release it must not turn the binding back on.
                if (kind == InputControlEventKind.keyRepeated && !livePtr.active)
                    return false;
                const double shaped = normScalar(rawValue != 0.0 ? rawValue : 1.0);
                livePtr.active = true;
                livePtr.scalar = shaped;
                if (kind == InputControlEventKind.buttonPressed && binding.interpretation == InputInterpretation.absolute &&
                    device.classification == InputDeviceClassification.pointer)
                {
                    const double factor = (binding.invert ? -1.0 : 1.0) * binding.scale * binding.sensitivity * sensScale;
                    livePtr.x = x * factor;
                    livePtr.y = y * factor;
                }
                else
                    applyTargetAxis(*livePtr, binding.targetAxis, shaped);
                livePtr.device = device.handle;
                if (!isRepeat)
                {
                    livePtr.pressedAtNs = timestampNs;
                    livePtr.lastRepeatNs = 0;
                }
            }
            else if (kind == InputControlEventKind.keyReleased || kind == InputControlEventKind.buttonReleased)
            {
                livePtr.active = false;
                livePtr.scalar = 0.0;
                livePtr.x = 0.0;
                livePtr.y = 0.0;
                livePtr.pressedAtNs = 0;
                livePtr.lastRepeatNs = 0;
            }
            else if (kind == InputControlEventKind.absoluteChanged || kind == InputControlEventKind.switchChanged)
            {
                if (control.kind == InputControlKind.hat)
                {
                    double hx = 0.0, hy = 0.0;
                    decodeHatValue(rawValue, hx, hy);
                    const double factor = (binding.invert ? -1.0 : 1.0) * binding.scale * binding.sensitivity * sensScale;
                    livePtr.x = hx * factor;
                    livePtr.y = hy * factor;
                    livePtr.scalar = (hx != 0.0 || hy != 0.0) ? 1.0 : 0.0;
                    livePtr.active = hx != 0.0 || hy != 0.0;
                    livePtr.device = device.handle;
                }
                else
                {
                    const double shaped = normScalar(rawValue);
                    livePtr.scalar = shaped;
                    applyTargetAxis(*livePtr, binding.targetAxis, shaped);
                    livePtr.active = abs(shaped) >= binding.activationThreshold ||
                        (binding.activationThreshold == 0.0 && shaped != 0.0);
                    livePtr.device = device.handle;
                }
            }
            else
            {
                return false;
            }
            break;

        case InputBindingKind.axis1D:
            const double sample = isRelease ? 0.0 : (rawValue != 0.0 ? abs(rawValue) : 1.0);
            if (matchControl(binding.primary, device, control))
                livePtr.positiveVal = sample;
            else if (matchControl(binding.negative, device, control))
                livePtr.negativeVal = sample;
            else
                return false;
            const double combined = normScalar(livePtr.positiveVal - livePtr.negativeVal);
            livePtr.scalar = combined;
            applyTargetAxis(*livePtr, binding.targetAxis, combined);
            livePtr.active = abs(combined) >= binding.activationThreshold || combined != 0.0;
            livePtr.device = device.handle;
            break;

        case InputBindingKind.composite2D:
            const double mag = isRelease ? 0.0 : (rawValue != 0.0 ? abs(rawValue) : 1.0);
            bool hitDir = false;
            if (!binding.up.isEmpty() && matchControl(binding.up, device, control))
            {
                livePtr.upVal = mag;
                hitDir = true;
            }
            if (!binding.down.isEmpty() && matchControl(binding.down, device, control))
            {
                livePtr.downVal = mag;
                hitDir = true;
            }
            if (!binding.left.isEmpty() && matchControl(binding.left, device, control))
            {
                livePtr.leftVal = mag;
                hitDir = true;
            }
            if (!binding.right.isEmpty() && matchControl(binding.right, device, control))
            {
                livePtr.rightVal = mag;
                hitDir = true;
            }
            if (!hitDir)
                return false;
            double vx = livePtr.rightVal - livePtr.leftVal;
            double vy = livePtr.upVal - livePtr.downVal;
            if (binding.normalizeComposite)
            {
                const double len = sqrt(vx * vx + vy * vy);
                if (len > 1.0)
                {
                    vx /= len;
                    vy /= len;
                }
            }
            const double factor = (binding.invert ? -1.0 : 1.0) * binding.scale * binding.sensitivity * sensScale;
            livePtr.x = vx * factor;
            livePtr.y = vy * factor;
            livePtr.scalar = sqrt(livePtr.x * livePtr.x + livePtr.y * livePtr.y);
            livePtr.active = livePtr.x != 0.0 || livePtr.y != 0.0;
            livePtr.device = device.handle;
            break;

        case InputBindingKind.chord:
            if (livePtr.chordActive.length != binding.chordControls.length)
                livePtr.chordActive = new bool[binding.chordControls.length];
            bool hitChord = false;
            foreach (idx, ref part; binding.chordControls)
            {
                if (matchControl(part, device, control))
                {
                    livePtr.chordActive[idx] = !isRelease;
                    hitChord = true;
                }
            }
            if (!hitChord)
                return false;
            bool allDown = true;
            foreach (flag; livePtr.chordActive)
                allDown &= flag;
            livePtr.active = allDown;
            livePtr.scalar = allDown ? 1.0 : 0.0;
            livePtr.device = device.handle;
            break;

        case InputBindingKind.touch:
            if (kind == InputControlEventKind.contactBegan || kind == InputControlEventKind.contactMoved)
            {
                livePtr.active = true;
                livePtr.x = x;
                livePtr.y = y;
                livePtr.scalar = 1.0;
                livePtr.contactId = contactId;
                livePtr.device = device.handle;
            }
            else if (kind == InputControlEventKind.contactEnded)
            {
                livePtr.active = false;
                livePtr.scalar = 0.0;
                livePtr.contactId = 0;
            }
            else
            {
                return false;
            }
            break;

        case InputBindingKind.gesture:
            if (kind == InputControlEventKind.gestureBegan || kind == InputControlEventKind.gestureUpdated)
            {
                livePtr.active = true;
                livePtr.scalar = normScalar(rawValue);
                livePtr.x = x;
                livePtr.y = y;
                livePtr.device = device.handle;
            }
            else if (kind == InputControlEventKind.gestureEnded)
            {
                livePtr.active = false;
                livePtr.scalar = 0.0;
            }
            else
            {
                return false;
            }
            break;
        }

        recomputeAction(binding.action, binding.context, owner, device.handle, timestampNs,
            isRepeat, false, relDx, relDy);
        return true;
    }

    private void recomputeAction(string actionId, string contextId, InputOwnerId owner,
        InputDeviceHandle originatingDevice, ulong timestampNs, bool isRepeat, bool isCancel,
        double relDx, double relDy)
    {
        auto act = actionId in actionDefs;
        if (act is null)
            return;

        const key = ActionOwnerKey(owner.value, actionId);
        InputActionState prev;
        if (auto existing = key in actionStates)
            prev = *existing;
        else
        {
            prev.action = actionId;
            prev.context = contextId.length != 0 ? contextId : act.contextIdentifier;
            prev.owner = owner;
            prev.current.kind = act.valueKind;
            prev.previous.kind = act.valueKind;
        }

        bool anyActive = false;
        double sumScalar = 0.0;
        double sumX = 0.0;
        double sumY = 0.0;
        foreach (ref b; effectiveBindings)
        {
            if (b.action != actionId)
                continue;
            const bKey = BindingOwnerKey(owner.value, b.identifier);
            if (auto live = bKey in bindingStates)
            {
                if (live.active)
                {
                    anyActive = true;
                    sumScalar += live.scalar;
                    sumX += live.x;
                    sumY += live.y;
                }
            }
        }

        InputActionValue nextVal;
        nextVal.kind = act.valueKind;
        final switch (act.valueKind)
        {
        case InputActionValueKind.digital:
            nextVal.active = anyActive;
            nextVal.scalar = anyActive ? 1.0 : 0.0;
            break;
        case InputActionValueKind.scalar:
            nextVal.active = anyActive || sumScalar != 0.0;
            nextVal.scalar = sumScalar;
            break;
        case InputActionValueKind.vector2:
            nextVal.active = anyActive || sumX != 0.0 || sumY != 0.0;
            nextVal.x = sumX;
            nextVal.y = sumY;
            nextVal.scalar = sqrt(sumX * sumX + sumY * sumY);
            break;
        case InputActionValueKind.relative2:
            nextVal.active = relDx != 0.0 || relDy != 0.0;
            nextVal.x = relDx;
            nextVal.y = relDy;
            nextVal.scalar = sqrt(relDx * relDx + relDy * relDy);
            break;
        }

        const bool changed = nextVal.active != prev.current.active ||
            nextVal.scalar != prev.current.scalar ||
            nextVal.x != prev.current.x || nextVal.y != prev.current.y ||
            isRepeat || (isCancel && prev.active) ||
            (act.valueKind == InputActionValueKind.relative2 && (relDx != 0.0 || relDy != 0.0));
        if (!changed)
            return;

        InputActionState next = prev;
        next.context = contextId.length != 0 ? contextId : prev.context;
        next.previous = prev.current;
        next.current = nextVal;
        next.active = nextVal.active;
        next.pressed = nextVal.active && !prev.active && act.valueKind != InputActionValueKind.relative2;
        next.released = !nextVal.active && prev.active && !isCancel && act.valueKind != InputActionValueKind.relative2;
        next.cancelled = isCancel && prev.active && !nextVal.active;
        next.repeated = isRepeat && nextVal.active;
        next.held = nextVal.active && prev.active && !next.pressed;
        next.deltaScalar = act.valueKind == InputActionValueKind.relative2
            ? nextVal.scalar : (nextVal.scalar - prev.current.scalar);
        next.deltaX = act.valueKind == InputActionValueKind.relative2
            ? relDx : (nextVal.x - prev.current.x);
        next.deltaY = act.valueKind == InputActionValueKind.relative2
            ? relDy : (nextVal.y - prev.current.y);
        next.timestampNanoseconds = timestampNs;
        next.originatingDevice = originatingDevice;

        if (next.cancelled)
            next.phase = InputActionPhase.cancelled;
        else if (next.pressed)
            next.phase = InputActionPhase.pressed;
        else if (next.released)
            next.phase = InputActionPhase.released;
        else if (next.repeated)
            next.phase = InputActionPhase.repeated;
        else if (next.active)
            next.phase = InputActionPhase.changed;
        else
            next.phase = InputActionPhase.inactive;

        actionStates[key] = next;
        recordDomainLatch(key, next);
        emitActionState(next);
    }

    private void recordDomainLatch(ActionOwnerKey key, const InputActionState state)
    {
        foreach (domainId; registeredDomains.byKey)
        {
            auto perDomain = domainId in domainLatches;
            if (perDomain is null)
            {
                domainLatches[domainId] = (DomainLatch[ActionOwnerKey]).init;
                perDomain = domainId in domainLatches;
            }
            auto latch = key in *perDomain;
            if (latch is null)
            {
                (*perDomain)[key] = DomainLatch.init;
                latch = key in *perDomain;
            }
            latch.pressed |= state.pressed;
            latch.released |= state.released;
            latch.repeated |= state.repeated;
            latch.cancelled |= state.cancelled;
            latch.deltaScalar += state.deltaScalar;
            latch.deltaX += state.deltaX;
            latch.deltaY += state.deltaY;
            latch.timestampNs = state.timestampNanoseconds;
            latch.device = state.originatingDevice;
            latch.hasEvent = true;
        }
    }

    private void emitActionState(const InputActionState state)
    {
        if (context !is null && !context.isDestroyed())
        {
            auto payload = InputActionEventPayload.fromState(context.id(), state);
            cast(void) context.emitEvent(&inputActionEventType, &payload);
        }
        foreach (listener; listeners.dup)
            listener.onInputAction(state);
    }

    private static void applyTargetAxis(ref BindingLiveState live, InputBindingAxis axis, double value)
    {
        final switch (axis)
        {
        case InputBindingAxis.scalar:
            live.scalar = value;
            break;
        case InputBindingAxis.x:
        case InputBindingAxis.positiveX:
            live.x = value;
            break;
        case InputBindingAxis.negativeX:
            live.x = -value;
            break;
        case InputBindingAxis.y:
        case InputBindingAxis.positiveY:
            live.y = value;
            break;
        case InputBindingAxis.negativeY:
            live.y = -value;
            break;
        }
    }

    private static void decodeHatValue(double raw, out double x, out double y)
    {
        // Standard 8-way HID hat encoding (0=center, 1..8 clockwise from N) or signed axis.
        int code = cast(int) raw;
        switch (code)
        {
        case 1: x = 0; y = 1; break;
        case 2: x = 0.70710678; y = 0.70710678; break;
        case 3: x = 1; y = 0; break;
        case 4: x = 0.70710678; y = -0.70710678; break;
        case 5: x = 0; y = -1; break;
        case 6: x = -0.70710678; y = -0.70710678; break;
        case 7: x = -1; y = 0; break;
        case 8: x = -0.70710678; y = 0.70710678; break;
        default: x = 0; y = 0; break;
        }
    }

    private static bool bindingMatchesControl(const ref InputBindingDefinition binding,
        const InputDeviceInfo device, const InputControlInfo control, InputControlEventKind kind)
    {
        final switch (binding.kind)
        {
        case InputBindingKind.control:
            return matchControl(binding.primary, device, control);
        case InputBindingKind.axis1D:
            return matchControl(binding.primary, device, control) ||
                matchControl(binding.negative, device, control);
        case InputBindingKind.composite2D:
            return (!binding.up.isEmpty() && matchControl(binding.up, device, control)) ||
                (!binding.down.isEmpty() && matchControl(binding.down, device, control)) ||
                (!binding.left.isEmpty() && matchControl(binding.left, device, control)) ||
                (!binding.right.isEmpty() && matchControl(binding.right, device, control));
        case InputBindingKind.chord:
            foreach (ref part; binding.chordControls)
                if (matchControl(part, device, control))
                    return true;
            return false;
        case InputBindingKind.touch:
            return (kind == InputControlEventKind.contactBegan ||
                kind == InputControlEventKind.contactMoved ||
                kind == InputControlEventKind.contactEnded) &&
                matchControl(binding.primary, device, control);
        case InputBindingKind.gesture:
            return (kind == InputControlEventKind.gestureBegan ||
                kind == InputControlEventKind.gestureUpdated ||
                kind == InputControlEventKind.gestureEnded) &&
                matchControl(binding.primary, device, control);
        }
    }

    private static bool matchControl(const ref InputControlMatch matcher,
        const InputDeviceInfo device, const InputControlInfo control)
    {
        if (matcher.isEmpty())
            return false;
        if (matcher.deviceClass != InputDeviceClassification.unknown &&
            matcher.deviceClass != device.classification)
            return false;
        if (matcher.persistentDeviceId.length != 0 &&
            matcher.persistentDeviceId != device.persistentId)
            return false;
        if (matcher.meaning != 0 && control.meaning != 0)
            return matcher.meaning == control.meaning;
        if (matcher.control.length != 0)
        {
            if (control.logicalName.length != 0 && matcher.control == control.logicalName)
                return true;
            // Named controls share evdev codes (key.7 and scroll.vertical are both 8). A control that
            // already has its own logical name must match that name, not the shared code.
            if (control.logicalName.length == 0)
            {
                const uint expectedCode = canonicalControlCode(matcher.control);
                const uint actualCode = control.meaning != 0 ? control.meaning : control.nativeCode;
                if (expectedCode != 0 && actualCode == expectedCode)
                {
                    return true;
                }
            }
            if (matcher.control == "pointer.move" && device.classification == InputDeviceClassification.pointer)
                return true;
            if (matcher.control == "touch.contact" && control.kind == InputControlKind.contact)
                return true;
            if (matcher.control == "tablet.pressure" && control.kind == InputControlKind.pressure)
                return true;
        }
        if (matcher.hasNativeCode)
            return matcher.nativeCode == control.nativeCode;
        return false;
    }

    private static string[] bindingControlKeys(const ref InputBindingDefinition binding)
    {
        string[] keys;
        static void appendKey(ref string[] list, const ref InputControlMatch m)
        {
            if (m.isEmpty())
                return;
            string k = m.control.length != 0 ? m.control :
                (m.meaning != 0 ? "meaning:" ~ to!string(m.meaning) : "code:" ~ to!string(m.nativeCode));
            if (m.persistentDeviceId.length != 0)
                k = m.persistentDeviceId ~ ":" ~ k;
            list ~= k;
        }
        final switch (binding.kind)
        {
        case InputBindingKind.control:
        case InputBindingKind.gesture:
        case InputBindingKind.touch:
            appendKey(keys, binding.primary);
            break;
        case InputBindingKind.axis1D:
            appendKey(keys, binding.primary);
            appendKey(keys, binding.negative);
            break;
        case InputBindingKind.composite2D:
            appendKey(keys, binding.up);
            appendKey(keys, binding.down);
            appendKey(keys, binding.left);
            appendKey(keys, binding.right);
            break;
        case InputBindingKind.chord:
            foreach (ref part; binding.chordControls)
                appendKey(keys, part);
            break;
        }
        return keys;
    }

    private static bool bindingsOverlapControl(const ref InputBindingDefinition a,
        const ref InputBindingDefinition b, out string sharedControl)
    {
        const aKeys = bindingControlKeys(a);
        const bKeys = bindingControlKeys(b);
        foreach (ka; aKeys)
        {
            foreach (kb; bKeys)
            {
                if (ka == kb)
                {
                    sharedControl = ka;
                    return true;
                }
            }
        }
        return false;
    }

    private static InputBindingDefinition cloneBinding(const InputBindingDefinition b)
    {
        InputBindingDefinition copy;
        copy.identifier = b.identifier;
        copy.action = b.action;
        copy.context = b.context;
        copy.kind = b.kind;
        copy.primary = b.primary;
        copy.negative = b.negative;
        copy.up = b.up;
        copy.down = b.down;
        copy.left = b.left;
        copy.right = b.right;
        copy.chordControls = b.chordControls.dup;
        copy.requiredModifiers = b.requiredModifiers;
        copy.forbiddenModifiers = b.forbiddenModifiers;
        copy.targetAxis = b.targetAxis;
        copy.interpretation = b.interpretation;
        copy.deadZone = b.deadZone;
        copy.sensitivity = b.sensitivity;
        copy.scale = b.scale;
        copy.invert = b.invert;
        copy.activationThreshold = b.activationThreshold;
        copy.repeatEnabled = b.repeatEnabled;
        copy.repeatDelaySeconds = b.repeatDelaySeconds;
        copy.repeatIntervalSeconds = b.repeatIntervalSeconds;
        copy.normalizeComposite = b.normalizeComposite;
        copy.allowRebind = b.allowRebind;
        copy.sourceOrigin = b.sourceOrigin;
        return copy;
    }

    private static InputBindingOverride cloneOverride(const InputBindingOverride ov)
    {
        InputBindingOverride copy;
        copy.bindingIdentifier = ov.bindingIdentifier;
        copy.action = ov.action;
        copy.context = ov.context;
        copy.removed = ov.removed;
        copy.binding = cloneBinding(ov.binding);
        return copy;
    }

    private static string stripDrawerPrefix(string value, string drawer)
    {
        string prefix = "@" ~ drawer ~ ":";
        if (value.length > prefix.length && value[0 .. prefix.length] == prefix)
            return value[prefix.length .. $];
        return value;
    }
}
