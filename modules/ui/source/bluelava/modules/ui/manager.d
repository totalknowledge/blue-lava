// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.manager;

import bluelava.core.configuration : ConfigurationManager;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.manifest : ConfigurationScope, ConfigurationSettingPolicy, ManifestStatus;
import bluelava.core.persistence;
import bluelava.core.resource : ResourceId, ResourceProvider;
import bluelava.core.trust : ContentOrigin, NativeModuleSource;
import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;
import std.stdio : stderr;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.modules.input.api : InputActionValue, InputCapability, InputOwnerId, inputCapability;
import bluelava.modules.ui.api;
import bluelava.modules.ui.binding;
import bluelava.modules.ui.events;
import bluelava.sulfur.native;
import std.conv : to;

enum uiThemeSetting = "ui.theme";
enum uiAnimationsEnabledSetting = "ui.animationsEnabled";

/// Registers UI user-preference configuration defaults with `ConfigurationManager`.
ManifestStatus registerUiSettings(ConfigurationManager configuration)
{
    if (configuration is null)
        return ManifestStatus.invalidSettingPolicy;

    auto registerIfAbsent = (ConfigurationSettingPolicy policy) {
        ConfigurationSettingPolicy existing;
        if (configuration.lookupPolicy(policy.identifier, existing))
            return ManifestStatus.success;
        return configuration.registerEngineDefault(policy);
    };

    ConfigurationSettingPolicy themePolicy;
    themePolicy.identifier = uiThemeSetting;
    themePolicy.displayName = "UI Theme";
    themePolicy.valueKind = PropertyValueKind.string;
    themePolicy.defaultValue.kind = PropertyValueKind.string;
    themePolicy.defaultValue.stringValue = "dark";
    themePolicy.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent,
        ConfigurationScope.modification, ConfigurationScope.userPreferences];
    auto st = registerIfAbsent(themePolicy);
    if (st != ManifestStatus.success)
        return st;

    ConfigurationSettingPolicy animPolicy;
    animPolicy.identifier = uiAnimationsEnabledSetting;
    animPolicy.displayName = "UI Animations Enabled";
    animPolicy.valueKind = PropertyValueKind.boolean;
    animPolicy.defaultValue = PropertyValue(PropertyValueKind.boolean, true);
    animPolicy.overridableScopes = [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent,
        ConfigurationScope.modification, ConfigurationScope.userPreferences];
    return registerIfAbsent(animPolicy);
}

struct UiInstantiateOptions
{
    string instanceIdentifier;
    string domainIdentifier;
    string presentationIdentifier;
    UiControlHandle parent;
    bool visible = true;
    bool enabled = true;
}

/// Optional provider interface exposing a shared library-neutral `UiInterfaceManager`.
interface UiManagerAccess
{
    UiInterfaceManager uiManager();
}

/// Library-neutral manager for Wardrobe-stored `UiDefinition`s and independent interface instances.
/// Coordinates `UiCapability`, `UiBindings`, `InputCapability` (for UI-generated gameplay actions),
/// `ResourceProviderRegistry`, `ContentTrust`, and domain destruction cleanup.
final class UiInterfaceManager : UiEventListener, PersistenceParticipant
{
    private static struct ActionWiring
    {
        UiControlHandle control;
        UiDefinitionAction action;
    }

    private static struct InterfaceInstance
    {
        UiInterfaceHandle handle;
        string definitionResource;
        string definitionIdentifier;
        string instanceIdentifier;
        string domainIdentifier;
        ulong domainId;
        string presentationIdentifier;
        UiControlHandle parent;
        UiControlHandle root;
        UiControlHandle[string] localControls;
        string[ulong] localIdByHandle;
        UiSelectionGroupHandle[] ownedGroups;
        UiBindingHandle[] ownedBindings;
        ActionWiring[] actionWirings;
        UiDefinitionHandler[] scriptHandlers;
        bool visible = true;
        bool enabled = true;
    }

    private EngineContext engine;
    private UiCapability ui;
    private UiBindings bindings;
    private bool ownsBindings;
    private InterfaceInstance[ulong] instances;
    private UiInterfaceHandle[string] instancesByName;
    private ulong nextInstance = 1;
    private UiDefinition[string] definitionCache;
    private sulfur_event_subscription domainDestroyedSub;
    private bool domainDestroyedSubscribed;
    private ulong configListenerHandle;
    private bool destroyed;

    this(EngineContext engine, UiCapability capability, UiBindings uiBindings = null)
    {
        this.engine = engine;
        this.ui = capability;
        if (uiBindings !is null)
        {
            this.bindings = uiBindings;
            this.ownsBindings = false;
        }
        else
        {
            this.bindings = new UiBindings(engine, capability);
            this.ownsBindings = true;
        }
        if (engine !is null && engine.configuration() !is null)
        {
            cast(void) registerUiSettings(engine.configuration());
            configListenerHandle = engine.configuration().addChangeListener(&onUiConfigurationChanged);
            applyConfiguredPreferences();
        }
        if (ui !is null)
            ui.addEventListener(this);
        if (engine !is null && !engine.isDestroyed())
        {
            domainDestroyedSubscribed = engine.registerEvent(&domainDestroyedEventType, 0,
                &onDomainDestroyed, cast(void*) this, &domainDestroyedSub) == SULFUR_STATUS_SUCCESS;
        }
    }

    UiBindings uiBindings() { return bindings; }

    private void onUiConfigurationChanged(const string[] changed)
    {
        import bluelava.core.configuration : settingUiAnimationsEnabled, settingUiReducedMotion,
            settingUiScale, settingUiTextScale, settingUiTheme;
        import std.algorithm.searching : canFind;
        if (changed.canFind(settingUiTheme) || changed.canFind(settingUiAnimationsEnabled) ||
            changed.canFind(settingUiReducedMotion) || changed.canFind(settingUiScale) ||
            changed.canFind(settingUiTextScale))
        {
            applyConfiguredPreferences();
        }
    }

    void applyConfiguredPreferences()
    {
        import bluelava.core.configuration : settingUiReducedMotion, settingUiScale, settingUiTextScale;
        if (engine is null || engine.configuration() is null || ui is null)
            return;
        PropertyValue val;
        if (engine.configuration().get(uiThemeSetting, val) &&
            (val.kind == PropertyValueKind.string || val.kind == PropertyValueKind.enumeration))
        {
            if (val.stringValue == "light")
            {
                if (ui.setTheme(UiTheme.light) == UiStatus.success)
                    engine.configuration().setEffectiveValue(uiThemeSetting, val);
            }
            else if (val.stringValue == "dark")
            {
                if (ui.setTheme(UiTheme.dark) == UiStatus.success)
                    engine.configuration().setEffectiveValue(uiThemeSetting, val);
            }
        }

        bool animations = true;
        if (engine.configuration().get(uiAnimationsEnabledSetting, val) &&
            val.kind == PropertyValueKind.boolean)
            animations = val.booleanValue;
        bool reducedMotion = false;
        if (engine.configuration().get(settingUiReducedMotion, val) &&
            val.kind == PropertyValueKind.boolean)
            reducedMotion = val.booleanValue;
        bool effectiveAnimations = animations && !reducedMotion;
        if (ui.setAnimationsEnabled(effectiveAnimations) == UiStatus.success)
        {
            PropertyValue effAnim, effMotion;
            effAnim.kind = PropertyValueKind.boolean;
            effAnim.booleanValue = effectiveAnimations;
            effMotion.kind = PropertyValueKind.boolean;
            effMotion.booleanValue = reducedMotion;
            engine.configuration().setEffectiveValue(uiAnimationsEnabledSetting, effAnim);
            engine.configuration().setEffectiveValue(settingUiReducedMotion, effMotion);
        }

        if (auto scaleAccess = cast(UiScaleAccess) ui)
        {
            if (engine.configuration().get(settingUiScale, val) &&
                val.kind == PropertyValueKind.floatingPoint)
            {
                if (scaleAccess.setUiScale(val.floatingValue) == UiStatus.success)
                {
                    PropertyValue effScale;
                    effScale.kind = PropertyValueKind.floatingPoint;
                    effScale.floatingValue = scaleAccess.uiScale();
                    engine.configuration().setEffectiveValue(settingUiScale, effScale);
                }
            }
            if (engine.configuration().get(settingUiTextScale, val) &&
                val.kind == PropertyValueKind.floatingPoint)
            {
                if (scaleAccess.setTextScale(val.floatingValue) == UiStatus.success)
                {
                    PropertyValue effText;
                    effText.kind = PropertyValueKind.floatingPoint;
                    effText.floatingValue = scaleAccess.textScale();
                    engine.configuration().setEffectiveValue(settingUiTextScale, effText);
                }
            }
        }
    }

    void destroy()
    {
        if (destroyed)
            return;
        destroyed = true;
        if (configListenerHandle != 0 && engine !is null && engine.configuration() !is null)
        {
            engine.configuration().removeChangeListener(configListenerHandle);
            configListenerHandle = 0;
        }
        if (domainDestroyedSubscribed && engine !is null && !engine.isDestroyed())
            cast(void) engine.unregisterEvent(domainDestroyedSub);
        domainDestroyedSubscribed = false;
        if (ui !is null)
            ui.removeEventListener(this);
        ulong[] ids = instances.keys.dup;
        foreach (id; ids)
            destroyInterface(UiInterfaceHandle(id));
        instances.clear();
        instancesByName.clear();
        definitionCache.clear();
        if (ownsBindings && bindings !is null)
            bindings.destroy();
        bindings = null;
        ui = null;
    }

    void invalidateDefinitionCache(string resourceIdentifier = null)
    {
        if (resourceIdentifier.length == 0)
            definitionCache.clear();
        else
            definitionCache.remove(resourceIdentifier);
    }

    /// Loads a `UiDefinition` from a resource provider (e.g., `game://@ui:hud` or `@ui:hud`),
    /// enforcing `ContentTrust` for expansions/mods, and instantiates an independent instance.
    UiStatus instantiateResource(string resourceIdentifier, UiInstantiateOptions options,
        out UiInterfaceHandle handle, out UiFailure failure)
    {
        UiDefinition definition;
        UiStatus loaded = loadDefinitionResource(resourceIdentifier, definition, failure);
        if (loaded != UiStatus.success)
            return loaded;
        return instantiateDefinition(definition, resourceIdentifier, options, handle, failure);
    }

    /// Instantiates an in-memory or loaded `UiDefinition` into an independent instance.
    UiStatus instantiateDefinition(const UiDefinition definition, string sourceResource,
        UiInstantiateOptions options, out UiInterfaceHandle handle, out UiFailure failure)
    {
        if (ui is null || destroyed)
        {
            failure = UiFailure(UiStatus.unavailable, definition.identifier, "UI capability is unavailable");
            return failure.status;
        }
        UiStatus valid = validateUiDefinition(definition, failure);
        if (valid != UiStatus.success)
            return valid;

        string instId = options.instanceIdentifier;
        if (instId.length == 0)
            instId = definition.identifier ~ "#" ~ to!string(nextInstance);
        if ((instId in instancesByName) !is null)
        {
            failure = UiFailure(UiStatus.duplicateIdentifier, instId,
                "an interface instance with this identifier already exists");
            return failure.status;
        }

        const ulong rawHandle = nextInstance++;
        const bool needsPrefix = hasIdentifierCollision(definition.root) ||
            options.instanceIdentifier.length != 0;
        string scopePrefix = needsPrefix ? (instId ~ "/") : "";

        // Apply optional theme from definition if requested.
        if (definition.theme == "light")
            cast(void) ui.setTheme(UiTheme.light);
        else if (definition.theme == "dark")
            cast(void) ui.setTheme(UiTheme.dark);

        if (definition.scaling.enabled)
        {
            auto scaleAccess = cast(UiScaleAccess) ui;
            const UiStatus scaled = scaleAccess is null ? UiStatus.unsupportedOperation
                : scaleAccess.setLayoutScaling(definition.scaling);
            if (scaled != UiStatus.success)
            {
                failure = UiFailure(scaled, definition.identifier, "the UI provider cannot apply the definition's scaling");
                return failure.status;
            }
        }

        // 1. Create scoped selection groups before controls so controls can join them.
        InterfaceInstance instance;
        instance.handle = UiInterfaceHandle(rawHandle);
        instance.definitionResource = sourceResource;
        instance.definitionIdentifier = definition.identifier;
        instance.instanceIdentifier = instId;
        instance.domainIdentifier = options.domainIdentifier.length != 0
            ? options.domainIdentifier : definition.domainIdentifier;
        instance.presentationIdentifier = options.presentationIdentifier.length != 0
            ? options.presentationIdentifier : definition.presentationIdentifier;
        instance.parent = options.parent;
        instance.visible = options.visible;
        instance.enabled = options.enabled;
        if (instance.domainIdentifier.length != 0 && engine !is null)
        {
            Domain dom;
            if (engine.domains().lookup(instance.domainIdentifier, dom))
                instance.domainId = dom.id();
        }

        string[string] groupNameMap;
        foreach (ref grp; definition.selectionGroups)
        {
            UiSelectionGroupDescription scopedGrp = grp;
            scopedGrp.identifier = scopePrefix ~ grp.identifier;
            UiSelectionGroupHandle grpHandle;
            UiStatus st = ui.createSelectionGroup(scopedGrp, grpHandle, failure);
            if (st != UiStatus.success)
            {
                rollbackInstance(instance);
                return st;
            }
            instance.ownedGroups ~= grpHandle;
            groupNameMap[grp.identifier] = scopedGrp.identifier;
        }

        // 2. Clone and scope control description identifiers so multiple instances stay independent.
        string[string] localToScoped;
        UiControlDescription scopedRoot = scopeDescription(definition.root, scopePrefix, groupNameMap, localToScoped);
        if (!options.visible)
            scopedRoot.visible = false;
        if (!options.enabled)
            scopedRoot.enabled = false;

        UiStatus built = ui.createControl(options.parent, scopedRoot, instance.root, failure);
        if (built != UiStatus.success)
        {
            rollbackInstance(instance);
            return built;
        }

        // 3. Record local identifier -> control handle mapping.
        foreach (localId, scopedId; localToScoped)
        {
            UiControlHandle found = ui.findControl(scopedId);
            if (found.isValid())
            {
                instance.localControls[localId] = found;
                instance.localIdByHandle[found.value] = localId;
            }
        }

        // 4. Wire declarative bindings (supporting deferred entity resolution!).
        foreach (ref defBind; definition.bindings)
        {
            auto ctrl = defBind.controlIdentifier in instance.localControls;
            if (ctrl is null)
                continue;
            UiBindingDescription desc;
            desc.control = *ctrl;
            desc.target.targetKind = defBind.targetKind;
            desc.target.domainIdentifier = defBind.domainIdentifier.length != 0
                ? defBind.domainIdentifier : instance.domainIdentifier;
            desc.target.entity = defBind.entity;
            desc.target.entityName = defBind.entityName;
            desc.target.componentType = defBind.componentType;
            desc.target.property = defBind.property;
            desc.target.settingIdentifier = defBind.settingIdentifier;
            desc.direction = cast(UiBindingDirection) defBind.direction;
            desc.controlProperty = defBind.controlProperty;
            desc.activationValue = UiBindings.toPropertyValue(defBind.activationValue);
            desc.deferTargetResolution = true;
            UiBindingHandle bh;
            if (bindings.bind(desc, bh) == UiBindingStatus.success)
                instance.ownedBindings ~= bh;
        }

        // 5. Wire declarative UI-to-Input gameplay actions.
        foreach (ref defAct; definition.actions)
        {
            auto ctrl = defAct.controlIdentifier in instance.localControls;
            if (ctrl !is null)
                instance.actionWirings ~= ActionWiring(*ctrl, defAct);
        }
        instance.scriptHandlers = definition.scriptHandlers.dup;

        instances[rawHandle] = instance;
        instancesByName[instId] = instance.handle;
        handle = instance.handle;
        return UiStatus.success;
    }

    bool destroyInterface(UiInterfaceHandle handle)
    {
        auto found = handle.value in instances;
        if (found is null)
            return false;
        InterfaceInstance copy = *found;
        instances.remove(handle.value);
        instancesByName.remove(copy.instanceIdentifier);
        rollbackInstance(copy);
        return true;
    }

    UiStatus reloadInterface(UiInterfaceHandle handle, out UiFailure failure)
    {
        auto found = handle.value in instances;
        if (found is null)
        {
            failure = UiFailure(UiStatus.controlNotFound, "", "interface instance not found");
            return failure.status;
        }
        if (found.definitionResource.length == 0)
        {
            failure = UiFailure(UiStatus.unsupportedOperation, found.instanceIdentifier,
                "interface was not loaded from a resource");
            return failure.status;
        }
        string resource = found.definitionResource;
        UiInstantiateOptions opts;
        opts.instanceIdentifier = found.instanceIdentifier;
        opts.domainIdentifier = found.domainIdentifier;
        opts.presentationIdentifier = found.presentationIdentifier;
        opts.parent = found.parent;
        opts.visible = found.visible;
        opts.enabled = found.enabled;

        invalidateDefinitionCache(resource);
        UiDefinition nextDefinition;
        UiStatus loadStatus = loadDefinitionResource(resource, nextDefinition, failure);
        if (loadStatus != UiStatus.success)
        {
            return loadStatus;
        }

        destroyInterface(handle);
        UiInterfaceHandle recreated;
        UiStatus st = instantiateDefinition(nextDefinition, resource, opts, recreated, failure);
        if (st == UiStatus.success && recreated != handle)
        {
            // Keep the caller's original handle stable across reload!
            InterfaceInstance moved = instances[recreated.value];
            instances.remove(recreated.value);
            moved.handle = handle;
            instances[handle.value] = moved;
            instancesByName[moved.instanceIdentifier] = handle;
        }
        return st;
    }

    /// Invalidates cached UI definitions matching `pointer` (e.g. `@ui:hud` or `hud`)
    /// and reloads any live interface instances backed by that definition.
    UiStatus reloadDefinitionPointer(string pointer, out size_t reloadedCount, out UiFailure failure)
    {
        reloadedCount = 0;
        if (pointer.length == 0)
        {
            return UiStatus.success;
        }
        string uiId = pointer;
        enum prefix = "@ui:";
        if (uiId.length > prefix.length && uiId[0 .. prefix.length] == prefix)
        {
            uiId = uiId[prefix.length .. $];
        }
        string canonicalPtr = prefix ~ uiId;

        bool matchesUiTarget(string resourceName)
        {
            if (resourceName == uiId || resourceName == canonicalPtr)
            {
                return true;
            }
            import std.algorithm.searching : endsWith;
            return resourceName.endsWith("://" ~ canonicalPtr) ||
                resourceName.endsWith("://" ~ uiId);
        }

        string[] cachedKeys = definitionCache.keys.dup;
        foreach (key; cachedKeys)
        {
            if (matchesUiTarget(key))
            {
                definitionCache.remove(key);
            }
        }

        UiInterfaceHandle[] matching;
        foreach (ref inst; instances.byValue)
        {
            if (inst.definitionResource.length != 0 &&
                (inst.definitionIdentifier == uiId || matchesUiTarget(inst.definitionResource)))
            {
                matching ~= inst.handle;
            }
        }

        foreach (handle; matching)
        {
            UiStatus st = reloadInterface(handle, failure);
            if (st != UiStatus.success)
            {
                return st;
            }
            ++reloadedCount;
        }
        return UiStatus.success;
    }

    UiInterfaceHandle findInterface(string instanceIdentifier) const
    {
        auto found = instanceIdentifier in instancesByName;
        return found is null ? UiInterfaceHandle.init : *found;
    }

    UiInterfaceHandle[] listInterfaces() const
    {
        UiInterfaceHandle[] list;
        foreach (id; instances.byKey)
            list ~= UiInterfaceHandle(id);
        return list;
    }

    UiControlHandle interfaceRoot(UiInterfaceHandle handle) const
    {
        auto found = handle.value in instances;
        return found is null ? UiControlHandle.init : found.root;
    }

    UiControlHandle findControlInInterface(UiInterfaceHandle handle, string localIdentifier) const
    {
        auto found = handle.value in instances;
        if (found is null)
            return UiControlHandle.init;
        auto ctrl = localIdentifier in found.localControls;
        return ctrl is null ? UiControlHandle.init : *ctrl;
    }

    UiStatus setInterfaceVisible(UiInterfaceHandle handle, bool visible)
    {
        auto found = handle.value in instances;
        if (found is null)
            return UiStatus.controlNotFound;
        auto status = ui.setVisible(found.root, visible);
        if (status == UiStatus.success)
        {
            found.visible = visible;
        }
        return status;
    }

    UiStatus setInterfaceEnabled(UiInterfaceHandle handle, bool enabled)
    {
        auto found = handle.value in instances;
        if (found is null)
            return UiStatus.controlNotFound;
        found.enabled = enabled;
        return ui.setEnabled(found.root, enabled);
    }

    // -------------------------------------------------------------------------
    // Event routing: UI-generated gameplay actions & interface event publishing
    // -------------------------------------------------------------------------

    void onUiEvent(const UiEvent ev)
    {
        if (destroyed)
            return;
        UiEvent stamped = ev;
        ActionWiring[] actions;
        UiDefinitionHandler[] handlers;
        foreach (ref inst; instances.byValue)
        {
            if (auto localName = ev.control.value in inst.localIdByHandle)
            {
                stamped.interfaceHandle = inst.handle;
                stamped.controlIdentifier = *localName;
                if (inst.visible && inst.enabled)
                {
                    actions = inst.actionWirings;
                    handlers = inst.scriptHandlers;
                }
                break;
            }
        }
        foreach (ref wiring; actions)
        {
            if (wiring.control == ev.control && wiring.action.triggerEvent == ev.kind)
            {
                triggerAction(wiring.action, stamped);
            }
        }
        foreach (ref handler; handlers)
        {
            if (handler.controlIdentifier == stamped.controlIdentifier && handler.triggerEvent == ev.kind &&
                engine !is null && !engine.isDestroyed())
            {
                auto scripting = cast(GameplayScripting)
                    engine.modules().activeModule(gameplayScriptingModuleIdentifier);
                string error;
                if (scripting is null ||
                    !scripting.callGameHandler(handler.scriptIdentifier, handler.handlerFunction, error))
                {
                    stderr.writeln("UI handler ", handler.scriptIdentifier, ".", handler.handlerFunction, ": ",
                        scripting is null ? "game scripting is inactive" : error);
                }
            }
        }
        if (engine !is null && !engine.isDestroyed())
        {
            auto payload = UiEventPayload.fromEvent(engine.id(), stamped);
            cast(void) engine.emitEvent(&uiEventType, &payload);
        }
    }

    private void triggerAction(const UiDefinitionAction action, const UiEvent event)
    {
        final switch (action.kind)
        {
            case UiActionKind.gameplay:
                triggerGameplayAction(action, event);
                return;
            case UiActionKind.showScreen:
                showScreen(event.interfaceHandle, action.screen);
                return;
            case UiActionKind.quit:
                if (engine !is null && !engine.isDestroyed() && engine.session() !is null)
                {
                    auto result = engine.session().requestExit();
                    if (!result.ok())
                    {
                        stderr.writeln("UI quit failed: ", result.error);
                    }
                }
                return;
        }
    }

    private void showScreen(UiInterfaceHandle source, string resource)
    {
        UiInterfaceHandle target;
        foreach (ref instance; instances.byValue)
        {
            if (instance.definitionResource == resource && !instance.parent.isValid())
            {
                target = instance.handle;
                break;
            }
        }
        if (target == source)
        {
            return;
        }
        bool created = !target.isValid();
        if (created)
        {
            UiFailure failure;
            UiInstantiateOptions options;
            if (instantiateResource(resource, options, target, failure) != UiStatus.success)
            {
                stderr.writeln("Cannot show ", resource, ": ", failure.describe());
                return;
            }
        }
        bool wasVisible = instances[target.value].visible;
        if (setInterfaceVisible(target, true) != UiStatus.success ||
            setInterfaceVisible(source, false) != UiStatus.success)
        {
            if (created)
            {
                destroyInterface(target);
            }
            else if (!wasVisible)
            {
                cast(void) setInterfaceVisible(target, false);
            }
            stderr.writeln("Cannot switch to interface ", resource);
            return;
        }
        cast(void) ui.focusControl(UiControlHandle.init);
    }

    private void triggerGameplayAction(const UiDefinitionAction wiring, const UiEvent ev)
    {
        if (engine is null)
            return;
        auto inputCap = cast(InputCapability) engine.modules().capabilityProvider(inputCapability);
        if (inputCap is null)
            return;
        double val = wiring.useControlValue ? ev.value : wiring.scalarValue;
        bool active = wiring.useControlValue ? (ev.flag || val != 0.0) : (val != 0.0);
        InputActionValue actionVal = InputActionValue.makeScalar(val, active);
        cast(void) inputCap.triggerAction(wiring.actionIdentifier, actionVal,
            InputOwnerId(wiring.owner), ev.timestampNanoseconds);
    }

    // -------------------------------------------------------------------------
    // Resource loading & trust enforcement
    // -------------------------------------------------------------------------

    private UiStatus loadDefinitionResource(string resourceIdentifier, out UiDefinition definition,
        out UiFailure failure)
    {
        if (auto cached = resourceIdentifier in definitionCache)
        {
            definition = *cached;
            return UiStatus.success;
        }
        if (engine is null || engine.resources() is null)
        {
            failure = UiFailure(UiStatus.unavailable, resourceIdentifier, "resource registry unavailable");
            return failure.status;
        }
        string providerId;
        ResourceId resId;
        ResourceProvider provider = engine.resources().resolve(resourceIdentifier, providerId, resId);
        if (provider is null)
        {
            provider = engine.resources().get("game");
            providerId = "game";
            resId = ResourceId(resourceIdentifier);
        }
        if (provider is null)
        {
            failure = UiFailure(UiStatus.controlNotFound, resourceIdentifier,
                "no resource provider serves this UI definition");
            return failure.status;
        }
        if (engine.contentTrust() !is null)
        {
            ContentOrigin origin;
            if (engine.contentTrust().providerOrigin(providerId, origin))
            {
                if (origin.source == NativeModuleSource.communityModification ||
                    (origin.source == NativeModuleSource.officialExpansion && !origin.integrityVerified))
                {
                    string reason;
                    if (!engine.contentTrust().policy().permitsGameplayScripts(origin, reason))
                    {
                        failure = UiFailure(UiStatus.unavailable, resourceIdentifier,
                            "UI definition from untrusted origin: " ~ reason);
                        return failure.status;
                    }
                }
            }
        }
        auto uiProvider = cast(UiDefinitionProvider) provider;
        if (uiProvider is null)
        {
            failure = UiFailure(UiStatus.unsupportedOperation, resourceIdentifier,
                "resource provider '" ~ providerId ~ "' does not supply UI definitions");
            return failure.status;
        }
        string id = stripDrawerPrefix(resId.value, "ui");
        string error;
        if (!uiProvider.loadUiDefinition(id, definition, error))
        {
            failure = UiFailure(UiStatus.controlNotFound, resourceIdentifier, error);
            return failure.status;
        }
        definitionCache[resourceIdentifier] = definition;
        return UiStatus.success;
    }

    private void rollbackInstance(ref InterfaceInstance instance)
    {
        if (bindings !is null)
        {
            foreach (bh; instance.ownedBindings)
                cast(void) bindings.unbind(bh);
        }
        instance.ownedBindings = null;
        if (ui !is null)
        {
            if (instance.root.isValid())
                cast(void) ui.destroyControl(instance.root);
            foreach_reverse (gh; instance.ownedGroups)
                cast(void) ui.destroySelectionGroup(gh);
        }
        instance.root = UiControlHandle.init;
        instance.ownedGroups = null;
        instance.localControls.clear();
        instance.localIdByHandle.clear();
        instance.actionWirings = null;
    }

    private bool hasIdentifierCollision(const UiControlDescription desc)
    {
        if (desc.identifier.length != 0 && ui.findControl(desc.identifier).isValid())
            return true;
        foreach (child; desc.children)
            if (hasIdentifierCollision(child))
                return true;
        foreach (child; desc.modalHeader)
            if (hasIdentifierCollision(child))
                return true;
        foreach (child; desc.modalBody)
            if (hasIdentifierCollision(child))
                return true;
        foreach (child; desc.modalFooter)
            if (hasIdentifierCollision(child))
                return true;
        return false;
    }

    private static UiControlDescription scopeDescription(const UiControlDescription src, string prefix,
        const string[string] groupMap, ref string[string] localToScoped)
    {
        UiControlDescription copy = cloneControlDescription(src);
        if (copy.identifier.length != 0)
        {
            string scoped = prefix ~ copy.identifier;
            localToScoped[copy.identifier] = scoped;
            copy.identifier = scoped;
        }
        if (copy.selectionGroup.length != 0)
        {
            if (auto mapped = copy.selectionGroup in groupMap)
                copy.selectionGroup = *mapped;
            else
                copy.selectionGroup = prefix ~ copy.selectionGroup;
        }
        if (copy.modalAnchorControl.length != 0)
            copy.modalAnchorControl = prefix ~ copy.modalAnchorControl;
        if (copy.modalAnchorPane.length != 0)
            copy.modalAnchorPane = prefix ~ copy.modalAnchorPane;
        if (copy.splitterFirst.length != 0)
            copy.splitterFirst = prefix ~ copy.splitterFirst;
        if (copy.splitterSecond.length != 0)
            copy.splitterSecond = prefix ~ copy.splitterSecond;
        if (copy.scrollbarTarget.length != 0)
            copy.scrollbarTarget = prefix ~ copy.scrollbarTarget;

        UiControlDescription[] scopedChildren;
        foreach (ref child; src.children)
            scopedChildren ~= scopeDescription(child, prefix, groupMap, localToScoped);
        copy.children = scopedChildren;

        UiControlDescription[] scopedHeader;
        foreach (ref child; src.modalHeader)
            scopedHeader ~= scopeDescription(child, prefix, groupMap, localToScoped);
        copy.modalHeader = scopedHeader;

        UiControlDescription[] scopedBody;
        foreach (ref child; src.modalBody)
            scopedBody ~= scopeDescription(child, prefix, groupMap, localToScoped);
        copy.modalBody = scopedBody;

        UiControlDescription[] scopedFooter;
        foreach (ref child; src.modalFooter)
            scopedFooter ~= scopeDescription(child, prefix, groupMap, localToScoped);
        copy.modalFooter = scopedFooter;

        return copy;
    }

    private static UiControlDescription cloneControlDescription(const UiControlDescription src)
    {
        UiControlDescription copy;
        copy.kind = src.kind;
        copy.identifier = src.identifier;
        copy.text = src.text;
        copy.icon = src.icon;
        copy.skin = src.skin;
        copy.placement = src.placement;
        copy.motion = src.motion;
        copy.gap = src.gap;
        copy.padding = src.padding;
        copy.minimum = src.minimum;
        copy.maximum = src.maximum;
        copy.step = src.step;
        copy.value = src.value;
        copy.enabled = src.enabled;
        copy.visible = src.visible;
        copy.image = src.image;
        copy.iconWidth = src.iconWidth;
        copy.iconHeight = src.iconHeight;
        copy.imageWidth = src.imageWidth;
        copy.imageHeight = src.imageHeight;
        copy.hasContentLayout = src.hasContentLayout;
        copy.contentLayout = src.contentLayout;
        copy.hasContentAlignment = src.hasContentAlignment;
        copy.contentHorizontal = src.contentHorizontal;
        copy.contentVertical = src.contentVertical;
        copy.hasIndicatorPlacement = src.hasIndicatorPlacement;
        copy.indicatorPlacement = src.indicatorPlacement;
        copy.textWrap = src.textWrap;
        copy.selected = src.selected;
        copy.hasFocusable = src.hasFocusable;
        copy.focusable = src.focusable;
        copy.hasAcceptsInput = src.hasAcceptsInput;
        copy.acceptsInput = src.acceptsInput;
        copy.hasHitTestable = src.hasHitTestable;
        copy.hitTestable = src.hitTestable;
        copy.hitShape = src.hitShape;
        copy.hitRadius = src.hitRadius;
        copy.hitSvg = src.hitSvg;
        copy.hitSvgElement = src.hitSvgElement;
        copy.hitSvgAlphaThreshold = src.hitSvgAlphaThreshold;
        copy.hasNavigationOrder = src.hasNavigationOrder;
        copy.navigationOrder = src.navigationOrder;
        copy.hasStackingOrder = src.hasStackingOrder;
        copy.stackingOrder = src.stackingOrder;
        copy.minWidth = src.minWidth;
        copy.minHeight = src.minHeight;
        copy.maxWidth = src.maxWidth;
        copy.maxHeight = src.maxHeight;
        copy.preferredWidth = src.preferredWidth;
        copy.preferredHeight = src.preferredHeight;
        copy.hasPaddingInsets = src.hasPaddingInsets;
        copy.paddingInsets = src.paddingInsets;
        copy.hasMarginInsets = src.hasMarginInsets;
        copy.marginInsets = src.marginInsets;
        copy.hasBorder = src.hasBorder;
        copy.borderInsets = src.borderInsets;
        copy.borderColor = src.borderColor;
        copy.lineGap = src.lineGap;
        copy.wrap = src.wrap;
        copy.overflow = src.overflow;
        copy.paneHorizontal = src.paneHorizontal;
        copy.paneVertical = src.paneVertical;
        copy.connectedButtons = src.connectedButtons;
        copy.hasPaneAppearance = src.hasPaneAppearance;
        copy.paneAppearance = src.paneAppearance;
        copy.isCard = src.isCard;
        copy.hasStyle = src.hasStyle;
        copy.style.variant = src.style.variant;
        copy.style.states = src.style.states.dup;
        copy.skins = src.skins.dup;
        copy.accessibilityName = src.accessibilityName;
        copy.accessibilityDescription = src.accessibilityDescription;
        copy.toggle = src.toggle;
        copy.defaultAction = src.defaultAction;
        copy.selectionGroup = src.selectionGroup;
        copy.repeatDelayNanoseconds = src.repeatDelayNanoseconds;
        copy.repeatIntervalNanoseconds = src.repeatIntervalNanoseconds;
        copy.threeState = src.threeState;
        copy.checkboxState = src.checkboxState;
        copy.trackTextOff = src.trackTextOff;
        copy.trackTextOn = src.trackTextOn;
        copy.transitionNanoseconds = src.transitionNanoseconds;
        copy.hasIndicatorGeometry = src.hasIndicatorGeometry;
        copy.indicatorGeometry = src.indicatorGeometry;
        copy.sliderOrientation = src.sliderOrientation;
        copy.reversed = src.reversed;
        copy.sliderUpdateMode = src.sliderUpdateMode;
        copy.sliderTrackClick = src.sliderTrackClick;
        copy.keyboardIncrement = src.keyboardIncrement;
        copy.pageIncrement = src.pageIncrement;
        copy.wheelIncrement = src.wheelIncrement;
        copy.tickCount = src.tickCount;
        copy.tickLabels = src.tickLabels;
        copy.showValueDisplay = src.showValueDisplay;
        copy.hasSliderGeometry = src.hasSliderGeometry;
        copy.sliderGeometry = src.sliderGeometry;
        copy.textField = src.textField;
        copy.dropdownKind = src.dropdownKind;
        copy.dropdownItems = src.dropdownItems.dup;
        copy.allowEmptySelection = src.allowEmptySelection;
        copy.allowCustomValue = src.allowCustomValue;
        copy.asyncItems = src.asyncItems;
        copy.popupMaxHeight = src.popupMaxHeight;
        copy.hasDropdownItemStyle = src.hasDropdownItemStyle;
        copy.dropdownItemStyle.variant = src.dropdownItemStyle.variant;
        copy.dropdownItemStyle.states = src.dropdownItemStyle.states.dup;
        copy.selectedItemId = src.selectedItemId;
        copy.modal = src.modal;
        copy.modalAnchorControl = src.modalAnchorControl;
        copy.modalAnchorPane = src.modalAnchorPane;
        copy.modalActions = src.modalActions.dup;
        copy.collection = src.collection;
        copy.collectionItems.length = src.collectionItems.length;
        foreach (i, ref item; src.collectionItems)
        {
            copy.collectionItems[i].id = item.id;
            copy.collectionItems[i].parentId = item.parentId;
            copy.collectionItems[i].value = item.value;
            copy.collectionItems[i].text = item.text;
            copy.collectionItems[i].icon = item.icon;
            copy.collectionItems[i].image = item.image;
            copy.collectionItems[i].extent = item.extent;
            copy.collectionItems[i].flags = item.flags;
            foreach (ref sub; item.content)
                copy.collectionItems[i].content ~= cloneControlDescription(sub);
        }
        copy.progress = src.progress;
        copy.tabs = src.tabs;
        copy.tabItems = src.tabItems.dup;
        copy.splitter = src.splitter;
        copy.splitterFirst = src.splitterFirst;
        copy.splitterSecond = src.splitterSecond;
        copy.scrollbar = src.scrollbar;
        copy.scrollbarVertical = src.scrollbarVertical;
        copy.scrollbarTarget = src.scrollbarTarget;
        return copy;
    }

    private static string stripDrawerPrefix(string value, string drawer)
    {
        string prefix = "@" ~ drawer ~ ":";
        if (value.length > prefix.length && value[0 .. prefix.length] == prefix)
            return value[prefix.length .. $];
        return value;
    }

    private static extern(C) sulfur_event_flow onDomainDestroyed(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(UiInterfaceManager) user;
            auto ev = cast(const(DomainDestroyedEvent)*) payload;
            if (ev is null || self.destroyed || ev.contextIdentifier != self.engine.id())
                return SULFUR_EVENT_CONTINUE;
            UiInterfaceHandle[] toDestroy;
            foreach (ref inst; self.instances.byValue)
            {
                if (inst.domainId != 0 && inst.domainId == ev.domainIdentifier)
                    toDestroy ~= inst.handle;
            }
            foreach (h; toDestroy)
                self.destroyInterface(h);
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }

    // --- PersistenceParticipant ---
    // Persists explicitly selected game-relevant UI state (selected options, tabs, values,
    // scroll/pane preferences, expanded/selected collection items) and reconstructs interfaces
    // through existing UI definitions rather than serializing native control hierarchies.

    override string participantIdentifier() const { return "bluelava.ui.state"; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreComponentsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (destroyed || ui is null) return PersistenceStatus.success;

        foreach (ref inst; instances.byValue)
        {
            if (inst.domainIdentifier.length != 0 && !context.permitsDomain(inst.domainIdentifier))
                continue;
            if (inst.definitionResource.length != 0)
            {
                context.recordRequiredResource(inst.definitionResource);
            }

            PropertyValue[] controlStates;
            foreach (localId, ctrlHandle; inst.localControls)
            {
                UiControlKind kind;
                if (ui.controlKind(ctrlHandle, kind) != UiStatus.success) continue;

                PropertyMapEntry[] fields;
                fields ~= PropertyMapEntry("localId", propString(localId));
                fields ~= PropertyMapEntry("kind", propInt(cast(long) kind));

                double numVal = 0.0;
                if (kind == UiControlKind.checkbox || kind == UiControlKind.slider ||
                    kind == UiControlKind.toggleSwitch || kind == UiControlKind.radioButton ||
                    kind == UiControlKind.progress)
                {
                    if (ui.value(ctrlHandle, numVal) == UiStatus.success)
                    {
                        fields ~= PropertyMapEntry("value", propFloat(numVal));
                    }
                }
                else if (kind == UiControlKind.textField)
                {
                    string txt;
                    if (ui.text(ctrlHandle, txt) == UiStatus.success)
                    {
                        fields ~= PropertyMapEntry("text", propString(txt));
                    }
                }
                else if (kind == UiControlKind.tabs)
                {
                    UiControlHandle selTab = ui.selectedTab(ctrlHandle);
                    if (auto tabLocalId = selTab.value in inst.localIdByHandle)
                    {
                        fields ~= PropertyMapEntry("selectedTab", propString(*tabLocalId));
                    }
                }
                else if (kind == UiControlKind.dropdown)
                {
                    UiDropdownChoice choice;
                    if (ui.dropdownSelection(ctrlHandle, choice) == UiStatus.success)
                    {
                        fields ~= PropertyMapEntry("selectedItem", propUint(choice.itemId));
                    }
                }
                else if (kind == UiControlKind.collection)
                {
                    PropertyValue[] selIds;
                    foreach (sid; ui.collectionSelectedItems(ctrlHandle))
                    {
                        selIds ~= propUint(sid);
                    }
                    fields ~= PropertyMapEntry("selectedItems", propArray(selIds));
                }
                else if (kind == UiControlKind.column || kind == UiControlKind.row)
                {
                    double sx = 0, sy = 0, mx = 0, my = 0;
                    if (ui.getPaneScroll(ctrlHandle, sx, sy, mx, my) == UiStatus.success &&
                        (sx != 0 || sy != 0))
                    {
                        fields ~= PropertyMapEntry("scrollX", propFloat(sx));
                        fields ~= PropertyMapEntry("scrollY", propFloat(sy));
                    }
                }

                if (fields.length > 2)
                {
                    controlStates ~= propMap(fields);
                }
            }

            string keyName = inst.instanceIdentifier.length != 0
                ? inst.instanceIdentifier : inst.definitionIdentifier;
            entries ~= PersistenceEntry(participantIdentifier(),
                "ui_interface:" ~ keyName,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("definitionResource", propString(inst.definitionResource)),
                    PropertyMapEntry("definitionIdentifier", propString(inst.definitionIdentifier)),
                    PropertyMapEntry("instanceIdentifier", propString(inst.instanceIdentifier)),
                    PropertyMapEntry("domainIdentifier", propString(inst.domainIdentifier)),
                    PropertyMapEntry("visible", propBool(inst.visible)),
                    PropertyMapEntry("enabled", propBool(inst.enabled)),
                    PropertyMapEntry("controls", propArray(controlStates)),
                ]));
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed UI persistence entry";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        if (destroyed || ui is null)
        {
            error = null;
            return PersistenceStatus.success;
        }
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            string instId = propMapString(entry.payload, "instanceIdentifier");
            string defRes = propMapString(entry.payload, "definitionResource");
            string domId = propMapString(entry.payload, "domainIdentifier");
            bool vis = propMapBool(entry.payload, "visible", true);
            bool en = propMapBool(entry.payload, "enabled", true);

            UiInterfaceHandle handle = instId.length != 0 ? findInterface(instId) : UiInterfaceHandle.init;
            if (!handle.isValid() && defRes.length != 0)
            {
                UiInstantiateOptions opts;
                opts.instanceIdentifier = instId;
                opts.domainIdentifier = domId;
                opts.visible = vis;
                opts.enabled = en;
                UiFailure failure;
                cast(void) instantiateResource(defRes, opts, handle, failure);
            }
            if (!handle.isValid()) continue;

            cast(void) setInterfaceVisible(handle, vis);
            cast(void) setInterfaceEnabled(handle, en);

            PropertyValue ctrls;
            if (!propMapGet(entry.payload, "controls", ctrls) || ctrls.kind != PropertyValueKind.array)
                continue;
            foreach (ref item; ctrls.arrayValue)
            {
                string localId = propMapString(item, "localId");
                if (localId.length == 0) continue;
                UiControlHandle ctrl = findControlInInterface(handle, localId);
                if (!ctrl.isValid()) continue;
                auto kind = cast(UiControlKind) propMapInt(item, "kind", 0);
                PropertyValue f;
                if ((kind == UiControlKind.checkbox || kind == UiControlKind.slider ||
                     kind == UiControlKind.toggleSwitch || kind == UiControlKind.radioButton ||
                     kind == UiControlKind.progress) && propMapGet(item, "value", f))
                {
                    cast(void) ui.setValue(ctrl, propMapFloat(item, "value", 0.0));
                }
                else if (kind == UiControlKind.textField && propMapGet(item, "text", f))
                {
                    cast(void) ui.setText(ctrl, propMapString(item, "text"));
                }
                else if (kind == UiControlKind.tabs && propMapGet(item, "selectedTab", f))
                {
                    string tabLocalId = propMapString(item, "selectedTab");
                    if (tabLocalId.length != 0)
                    {
                        UiControlHandle tabPane = findControlInInterface(handle, tabLocalId);
                        if (tabPane.isValid())
                            cast(void) ui.selectTab(ctrl, tabPane);
                    }
                }
                else if (kind == UiControlKind.dropdown && propMapGet(item, "selectedItem", f))
                {
                    cast(void) ui.selectDropdownItem(ctrl, propMapUint(item, "selectedItem", 0));
                }
                else if (kind == UiControlKind.collection && propMapGet(item, "selectedItems", f) &&
                         f.kind == PropertyValueKind.array)
                {
                    foreach (existingSel; ui.collectionSelectedItems(ctrl))
                        cast(void) ui.selectCollectionItem(ctrl, existingSel, false);
                    foreach (ref sid; f.arrayValue)
                        cast(void) ui.selectCollectionItem(ctrl, sid.unsignedValue, true);
                }
                else if ((kind == UiControlKind.column || kind == UiControlKind.row) &&
                         (propMapGet(item, "scrollX", f) || propMapGet(item, "scrollY", f)))
                {
                    cast(void) ui.setPaneScroll(ctrl,
                        propMapFloat(item, "scrollX", 0.0),
                        propMapFloat(item, "scrollY", 0.0));
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
    }
}
