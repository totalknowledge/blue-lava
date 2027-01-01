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
import bluelava.modules.audio.api : AudioCapability, AudioStatus, PlaybackState, SoundHandle,
    SoundState, audioCapability;
import core.time : MonoTime, msecs;
import std.random : uniform01;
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
    /// Replaces the stacking order of the definition's root control.
    bool hasStackingOrder;
    int stackingOrder;
}

/// Converts a randomized interval range `[minSeconds, maxSeconds]` and a `[0, 1]` sample into a
/// positive Sulfur event-loop delay in nanoseconds.
package ulong ambientDelayNanoseconds(double minSeconds, double maxSeconds, double unitSample)
{
    import std.algorithm.comparison : clamp;
    import std.math : isFinite, round;
    double sample = isFinite(unitSample) ? clamp(unitSample, 0.0, 1.0) : 0.0;
    double seconds = minSeconds + (maxSeconds - minSeconds) * sample;
    double nanoseconds = round(seconds * 1_000_000_000.0);
    if (!isFinite(nanoseconds) || nanoseconds < 1.0)
    {
        return 1;
    }
    return cast(ulong) nanoseconds;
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

    private static final class AmbientSoundState
    {
        UiInterfaceManager manager;
        UiInterfaceHandle iface;
        UiAmbientSound spec;
        sulfur_event_timer timer;
        SoundHandle activeSound;
        bool active;
        bool warnedLoadFailure;
    }

    private static struct InterfaceInstance
    {
        UiInterfaceHandle handle;
        /// A control whose text or artwork a translation can replace, as authored and as last shown.
        static struct Localized
        {
            UiControlDescription source;
            UiControlDescription shown;
        }
        Localized[] localized;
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
        AmbientSoundState[] ambientSounds;
        bool[string] controlVisibility;
        bool visible = true;
        bool enabled = true;
        /// An order set at run time, which reloading and saved state keep.
        bool hasStackingOrder;
        int stackingOrder;
        int definitionStackingOrder;
    }

    private EngineContext engine;
    private UiCapability ui;

    import bluelava.modules.ui.localization;
    import std.json : JSONValue;

    /// A message that a script showed in a control with `setMessage`.
    private static struct ShownMessage
    {
        string key;
        JSONValue[string] arguments;
        string text;
    }

    private UiCatalog catalog;
    private bool hasCatalog;
    private string catalogText;
    private string activeLocale;
    /// What `setLocale` chose for this run. The player's saved language applies while it is empty.
    private string sessionLocale;
    /// The player picked a language after the game started, which outranks a development override.
    private bool languageChosen;
    private ShownMessage[ulong] messages;
    private bool[string] reportedKeys;
    /// Every set of bindings that can show a value in an interface, including those of scripts.
    private UiBindings[] boundTexts;

    /// Reads `localization.json` again if it changed. Returns false when the project has none.
    private bool loadLanguage()
    {
        if (engine is null || engine.resources() is null) return false;
        string text;
        string providerId;
        ResourceId id;
        auto provider = engine.resources().resolve("game://@asset:localization.json", providerId, id);
        if (provider !is null && provider.exists(id))
        {
            text = cast(string) provider.retrieve(id).bytes.idup;
            provider.release(id);
        }
        if (text != catalogText)
        {
            catalogText = text;
            hasCatalog = false;
            reportedKeys = null;
            catalog = UiCatalog.init;
            if (text.length)
            {
                try
                {
                    catalog = UiCatalog(text);
                    catalog.missing = &reportMissing;
                    catalog.available = &assetAvailable;
                    hasCatalog = true;
                }
                catch (Exception ex)
                    stderr.writeln("bluelava.ui: warning: ignoring invalid localization.json: ", ex.msg);
            }
        }
        activeLocale = chooseLocale();
        return hasCatalog;
    }

    private void reportMissing(string key, string locale)
    {
        if (locale ~ " " ~ key in reportedKeys) return;
        reportedKeys[locale ~ " " ~ key] = true;
        stderr.writeln("bluelava.ui: warning: no translation of '", key, "' for ", locale,
            " or a locale it falls back to.");
    }

    private bool assetAvailable(string resource)
    {
        string providerId;
        ResourceId id;
        auto provider = engine.resources().resolve(resource, providerId, id);
        return provider !is null && provider.exists(id);
    }

    /// The language a script chose for this run, the player's own, the operating system's first choice
    /// that the project has, then the project's default.
    private string chooseLocale()
    {
        import bluelava.core.configuration : settingUiLanguage;
        import std.process : environment;
        if (sessionLocale.length) return sessionLocale;
        string development = environment.get("BLUE_LAVA_LOCALE", "");
        if (development.length && !languageChosen) return canonicalLocale(development);
        PropertyValue preference;
        if (engine !is null && engine.configuration() !is null &&
            engine.configuration().get(settingUiLanguage, preference) &&
            preference.kind == PropertyValueKind.string && preference.stringValue.length)
            return canonicalLocale(preference.stringValue);
        auto system = systemLocales();
        if (!hasCatalog) return system.length ? system[0] : "en";
        foreach (locale; system)
            if (catalog.matches(locale).length) return locale;
        return catalog.fallback;
    }

    /// The locale that text, numbers and dates are shown in.
    string locale()
    {
        if (!activeLocale.length) cast(void) loadLanguage();
        return activeLocale;
    }

    /// Shows open interfaces in `locale` until the game ends, without saving it as the player's
    /// language. An empty one returns to the player's language. Controls, focus, navigation and
    /// input state stay. Returns false when the project has no translations.
    bool setLocale(string locale)
    {
        sessionLocale = canonicalLocale(locale);
        return refreshLanguage();
    }

    private bool refreshLanguage()
    {
        if (!loadLanguage() || ui is null) return false;
        auto access = cast(UiLanguageAccess) ui;
        catalog.preferences(access, activeLocale);
        foreach (ref instance; instances)
            foreach (ref item; instance.localized)
                if (auto handle = item.source.identifier in instance.localControls)
                    showTranslation(instance, item, *handle, access);
        foreach (value; messages.keys)
        {
            auto handle = UiControlHandle(value);
            auto message = messages[value];
            string current;
            if (ui.text(handle, current) != UiStatus.success || current != message.text)
            {
                // The control is gone or shows something else now.
                messages.remove(value);
                continue;
            }
            message.text = localize(message.key, message.arguments);
            if (ui.setText(handle, message.text) == UiStatus.success) messages[value] = message;
        }
        foreach (set; boundTexts) set.showTextAgain();
        return true;
    }

    private void showTranslation(const ref InterfaceInstance instance, ref InterfaceInstance.Localized item,
        UiControlHandle handle, UiLanguageAccess access)
    {
        auto next = cloneControlDescription(item.source);
        catalog.apply(next, instance.definitionIdentifier, activeLocale, activeLocale == "pseudo");
        auto before = controlTexts(item.shown), after = controlTexts(next);
        UiLanguagePart[] parts;
        foreach (i, text; after)
        {
            if (*before[i].value == *text.value) continue;
            // A dialog shows its own text as the title only when it has no other.
            if (!text.part.length && next.kind == UiControlKind.modal && next.modal.title.length) continue;
            if (text.part.length || next.kind == UiControlKind.dropdown || next.kind == UiControlKind.modal)
            {
                parts ~= UiLanguagePart(text.part, text.id, *before[i].value, *text.value);
                continue;
            }
            // A binding, a script or the player may have replaced the text since.
            string current;
            if (ui.text(handle, current) == UiStatus.success && current == *before[i].value)
                cast(void) ui.setText(handle, *text.value);
        }
        if (access !is null)
        {
            if (parts.length) access.setLanguageParts(handle, parts);
            if (next.image != item.shown.image)
                access.setLanguageImage(handle, next.image, next.imageWidth, next.imageHeight);
            if (next.icon != item.shown.icon)
                access.setLanguageImage(handle, next.icon, next.iconWidth, next.iconHeight, true);
        }
        item.shown = next;
    }

    /// The message for `key` in the current language, or `[key]`.
    string localize(string key, const JSONValue[string] arguments = null)
    {
        if (!activeLocale.length) cast(void) loadLanguage();
        if (!hasCatalog)
        {
            reportMissing(key, activeLocale);
            return "[" ~ key ~ "]";
        }
        string origin;
        string text = catalog.resolve(activeLocale, key, null, origin, arguments);
        return activeLocale == "pseudo" ? expandedLabel(text) : text;
    }

    /// Shows a message in a control and keeps it in the current language.
    UiStatus setMessage(UiControlHandle control, string key, JSONValue[string] arguments)
    {
        auto message = ShownMessage(key, arguments, localize(key, arguments));
        auto status = ui.setText(control, message.text);
        if (status == UiStatus.success) messages[control.value] = message;
        return status;
    }

    /// The localized replacement of an asset, or the asset itself.
    string localizedResource(string resource)
    {
        if (!activeLocale.length) cast(void) loadLanguage();
        return hasCatalog ? catalog.asset(resource, activeLocale) : resource;
    }

    /// Lets the values that `set` shows appear in translated messages such as `Score: {value, number}`.
    void addBoundTexts(UiBindings set)
    {
        set.formatText = &formatBoundText;
        boundTexts ~= set;
    }

    void removeBoundTexts(UiBindings set)
    {
        import std.algorithm : remove;
        boundTexts = boundTexts.remove!(item => item is set);
    }

    private string formatBoundText(UiControlHandle control, const PropertyValue value, string plain)
    {
        if (!hasCatalog) return plain;
        foreach (ref instance; instances)
        {
            auto id = control.value in instance.localIdByHandle;
            if (!id) continue;
            string address = instance.definitionIdentifier ~ "." ~ *id;
            string key = catalog.keyFor(address);
            if (!key.length || (!catalog.uses(activeLocale, key, "value") && !catalog.uses(activeLocale, key, "count")))
                return plain;
            JSONValue shown;
            switch (value.kind)
            {
                case PropertyValueKind.signedInteger: shown = value.signedValue; break;
                case PropertyValueKind.unsignedInteger: shown = value.unsignedValue; break;
                case PropertyValueKind.floatingPoint: shown = value.floatingValue; break;
                default: shown = plain; break;
            }
            string origin;
            string text = catalog.label(address, activeLocale, plain, origin, ["value": shown, "count": shown]);
            return activeLocale == "pseudo" ? expandedLabel(text) : text;
        }
        return plain;
    }

    private UiBindings bindings;
    private bool ownsBindings;
    private InterfaceInstance[ulong] instances;
    private UiInterfaceHandle[string] instancesByName;
    private UiInterfaceHandle[] navigationStack;
    private UiInterfaceHandle[] overlayStack;
    private PropertyValue[string] initialStateValues;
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
        addBoundTexts(this.bindings);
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
        import bluelava.core.configuration : settingUiAnimationsEnabled, settingUiLanguage,
            settingUiReducedMotion, settingUiScale, settingUiTextScale, settingUiTheme;
        import std.algorithm.searching : canFind;
        if (changed.canFind(settingUiLanguage))
        {
            sessionLocale = null;
            languageChosen = true;
            cast(void) refreshLanguage();
        }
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
        foreach (set; boundTexts) set.formatText = null;
        boundTexts = null;
        messages = null;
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
        instance.hasStackingOrder = options.hasStackingOrder;
        instance.stackingOrder = options.stackingOrder;
        instance.definitionStackingOrder = definition.root.hasStackingOrder ? definition.root.stackingOrder : 0;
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
        if (loadLanguage())
        {
            void remember(const ref UiControlDescription item)
            {
                if (item.identifier.length)
                {
                    UiControlDescription own = cloneControlDescription(item);
                    own.children = own.modalHeader = own.modalBody = own.modalFooter = null;
                    bool visible = own.image.length || own.icon.length;
                    foreach (text; controlTexts(own)) visible |= text.value.length != 0;
                    if (visible)
                    {
                        auto shown = cloneControlDescription(own);
                        catalog.apply(shown, definition.identifier, activeLocale, activeLocale == "pseudo");
                        instance.localized ~= InterfaceInstance.Localized(own, shown);
                    }
                }
                foreach (group; [item.children, item.modalHeader, item.modalBody, item.modalFooter])
                    foreach (ref child; group) remember(child);
            }
            remember(definition.root);
            catalog.preferences(cast(UiLanguageAccess) ui, activeLocale);
            catalog.apply(scopedRoot, definition.identifier, activeLocale, activeLocale == "pseudo", scopePrefix);
        }
        if (!options.visible)
            scopedRoot.visible = false;
        if (!options.enabled)
            scopedRoot.enabled = false;
        if (options.hasStackingOrder)
        {
            scopedRoot.hasStackingOrder = true;
            scopedRoot.stackingOrder = options.stackingOrder;
        }

        UiStatus built = ui.createControl(options.parent, scopedRoot, instance.root, failure);
        if (built != UiStatus.success)
        {
            rollbackInstance(instance);
            return built;
        }

        // 3. Record local identifier -> control handle mapping and initial visibility.
        foreach (localId, scopedId; localToScoped)
        {
            UiControlHandle found = ui.findControl(scopedId);
            if (found.isValid())
            {
                instance.localControls[localId] = found;
                instance.localIdByHandle[found.value] = localId;
            }
        }
        recordInitialVisibility(definition.root, instance.controlVisibility);
        if (!options.visible && definition.root.identifier.length != 0)
        {
            instance.controlVisibility[definition.root.identifier] = false;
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
        foreach (ref ambient; definition.ambientSounds)
        {
            auto state = new AmbientSoundState();
            state.manager = this;
            state.iface = instance.handle;
            state.spec = ambient;
            instance.ambientSounds ~= state;
        }

        instances[rawHandle] = instance;
        instancesByName[instId] = instance.handle;
        handle = instance.handle;
        if (options.visible)
        {
            startAmbientSounds(handle);
        }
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
        removeFromStack(navigationStack, handle);
        removeFromStack(overlayStack, handle);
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
        opts.hasStackingOrder = found.hasStackingOrder;
        opts.stackingOrder = found.stackingOrder;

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
            foreach (ambient; moved.ambientSounds)
            {
                ambient.iface = handle;
            }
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
            bool wasVisible = found.visible;
            found.visible = visible;
            if (visible && !wasVisible)
            {
                startAmbientSounds(handle);
            }
            else if (!visible && wasVisible)
            {
                stopAmbientSounds(handle);
            }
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

    /// Places everything in the interface, including controls added later, above interfaces with a
    /// lower order. See `UiControlDescription.stackingOrder`.
    UiStatus setInterfaceStackingOrder(UiInterfaceHandle handle, int order)
    {
        auto found = handle.value in instances;
        if (found is null)
            return UiStatus.controlNotFound;
        auto stacking = cast(UiControlStacking) ui;
        if (stacking is null)
            return UiStatus.unsupportedOperation;
        auto status = stacking.setStackingOrder(found.root, order);
        if (status == UiStatus.success)
        {
            found.hasStackingOrder = true;
            found.stackingOrder = order;
        }
        return status;
    }

    private void restoreStackingOrder(UiInterfaceHandle handle, const PropertyValue payload)
    {
        PropertyValue saved;
        if (propMapGet(payload, "stackingOrder", saved))
        {
            const long order = propMapInt(payload, "stackingOrder", 0);
            if (validUiStackingOrder(order))
                cast(void) setInterfaceStackingOrder(handle, cast(int) order);
            return;
        }
        auto found = handle.value in instances;
        if (found.hasStackingOrder &&
            setInterfaceStackingOrder(handle, found.definitionStackingOrder) == UiStatus.success)
            found.hasStackingOrder = false;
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
        bool quit;
        foreach (ref wiring; actions)
        {
            if (wiring.control == ev.control && wiring.action.triggerEvent == ev.kind)
            {
                if (wiring.action.kind == UiActionKind.quit)
                    quit = true;
                else
                    triggerAction(wiring.action, stamped);
            }
        }
        foreach (ref handler; handlers)
        {
            if (handler.controlIdentifier == stamped.controlIdentifier && handler.triggerEvent == ev.kind &&
                engine !is null && !engine.isDestroyed())
            {
                callHandler(handler.scriptIdentifier, handler.handlerFunction);
            }
        }
        if (engine !is null && !engine.isDestroyed())
        {
            if (quit && !exitPending)
            {
                // Finish the activation even if Quit precedes Play sound. Never block the UI thread.
                exitPending = true;
                exitDeadline = MonoTime.currTime + msecs(750);
                updatePendingExit();
            }
            auto payload = UiEventPayload.fromEvent(engine.id(), stamped);
            cast(void) engine.emitEvent(&uiEventType, &payload);
        }
    }

    private static void removeFromStack(ref UiInterfaceHandle[] stack, UiInterfaceHandle handle)
    {
        import std.algorithm.mutation : remove;
        for (size_t i = stack.length; i-- > 0;)
        {
            if (stack[i] == handle)
            {
                stack = stack.remove(i);
            }
        }
    }

    private static void recordInitialVisibility(const UiControlDescription desc, ref bool[string] map)
    {
        if (desc.identifier.length != 0)
        {
            map[desc.identifier] = desc.visible;
        }
        foreach (ref child; desc.children)
        {
            recordInitialVisibility(child, map);
        }
        foreach (ref child; desc.modalHeader)
        {
            recordInitialVisibility(child, map);
        }
        foreach (ref child; desc.modalBody)
        {
            recordInitialVisibility(child, map);
        }
        foreach (ref child; desc.modalFooter)
        {
            recordInitialVisibility(child, map);
        }
    }

    private bool exitPending;
    private MonoTime exitDeadline;

    /// Let short UI sounds drain, with a deadline for long clips or stalled devices.
    void updatePendingExit()
    {
        if (!exitPending || engine is null || engine.isDestroyed())
            return;
        auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
        if (MonoTime.currTime < exitDeadline && audio !is null && audio.uiSoundPending())
            return;
        exitPending = false;
        if (engine.session() !is null)
        {
            auto result = engine.session().requestExit();
            if (!result.ok())
                stderr.writeln("UI quit failed: ", result.error);
        }
    }

    private void callHandler(string script, string name)
    {
        if (engine is null || engine.isDestroyed())
            return;
        auto scripting = cast(GameplayScripting) engine.modules().activeModule(gameplayScriptingModuleIdentifier);
        string error;
        if (scripting is null || !scripting.callGameHandler(script, name, error))
            stderr.writeln("UI handler ", script, ".", name, ": ",
                scripting is null ? "game scripting is inactive" : error);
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
                return; // Processed after the full activation.
            case UiActionKind.handler:
                callHandler(action.target, action.value);
                return;
            case UiActionKind.loadScene:
                loadScene(action.target);
                return;
            case UiActionKind.pushOverlay:
                pushOverlay(event.interfaceHandle, action.screen);
                return;
            case UiActionKind.popOverlay:
                popOverlay(event.interfaceHandle, action.screen);
                return;
            case UiActionKind.back:
                navigateBack(event.interfaceHandle);
                return;
            case UiActionKind.showControl:
                setControlVisibility(event.interfaceHandle, action.target, true);
                return;
            case UiActionKind.hideControl:
                setControlVisibility(event.interfaceHandle, action.target, false);
                return;
            case UiActionKind.toggleControl:
                toggleControlVisibility(event.interfaceHandle, action.target);
                return;
            case UiActionKind.enableControl:
                setControlEnabled(event.interfaceHandle, action.target, true);
                return;
            case UiActionKind.disableControl:
                setControlEnabled(event.interfaceHandle, action.target, false);
                return;
            case UiActionKind.playAnimation:
                runControlMotion(event.interfaceHandle, action.target, UiMotionCommand.play);
                return;
            case UiActionKind.stopAnimation:
                runControlMotion(event.interfaceHandle, action.target, UiMotionCommand.stop);
                return;
            case UiActionKind.resetAnimation:
                runControlMotion(event.interfaceHandle, action.target, UiMotionCommand.reset);
                return;
            case UiActionKind.playSound:
                playSoundEffect(action.target);
                return;
            case UiActionKind.setState:
                applyStateAction(action.target, action.value, UiActionKind.setState);
                return;
            case UiActionKind.toggleState:
                applyStateAction(action.target, null, UiActionKind.toggleState);
                return;
            case UiActionKind.resetState:
                applyStateAction(action.target, null, UiActionKind.resetState);
                return;
            case UiActionKind.newGame:
                startNewGameSession();
                return;
            case UiActionKind.continueGame:
                continueGameSession();
                return;
            case UiActionKind.returnToMainMenu:
                returnToMenuSession();
                return;
            case UiActionKind.pauseGame:
                setGameplayPaused(true);
                return;
            case UiActionKind.resumeGame:
                setGameplayPaused(false);
                return;
            case UiActionKind.togglePause:
                toggleGameplayPaused();
                return;
            case UiActionKind.applySettings:
                applyOptionChanges();
                return;
            case UiActionKind.discardSettings:
                discardOptionChanges();
                return;
            case UiActionKind.resetSettings:
                resetOptionDefaults(action.target);
                return;
        }
    }

    private void startNewGameSession()
    {
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            stderr.writeln("UI newGame failed: session manager unavailable");
            return;
        }
        auto session = engine.session();
        if (session.effectiveGameplayDomains().length == 0)
        {
            stderr.writeln("UI newGame failed: configure at least one gameplay domain in manifest.json");
            return;
        }
        auto result = session.startNewGame();
        if (!result.ok())
        {
            stderr.writeln("UI newGame failed: ", result.error);
        }
    }

    private void continueGameSession()
    {
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            stderr.writeln("UI continueGame failed: session manager unavailable");
            return;
        }
        auto result = engine.session().continueLatestGame();
        if (!result.ok())
        {
            stderr.writeln("UI continueGame failed: ", result.error);
        }
    }

    private void returnToMenuSession()
    {
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            stderr.writeln("UI returnToMainMenu failed: session manager unavailable");
            return;
        }
        auto session = engine.session();
        if (session.effectiveMenuDomains().length == 0)
        {
            stderr.writeln("UI returnToMainMenu failed: configure at least one menu domain in manifest.json session.menuDomains");
            return;
        }
        auto result = session.returnToMainMenu();
        if (!result.ok())
        {
            stderr.writeln("UI returnToMainMenu failed: ", result.error);
        }
    }

    private void setGameplayPaused(bool pause)
    {
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            stderr.writeln("UI ", pause ? "pauseGame" : "resumeGame", " failed: session manager unavailable");
            return;
        }
        auto result = pause ? engine.session().pauseGameplay() : engine.session().resumeGameplay();
        if (!result.ok())
        {
            stderr.writeln("UI ", pause ? "pauseGame" : "resumeGame", " failed: ", result.error);
        }
    }

    private void toggleGameplayPaused()
    {
        import bluelava.core.session : SessionState;
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            stderr.writeln("UI togglePause failed: session manager unavailable");
            return;
        }
        auto state = engine.session().state();
        if (state == SessionState.active)
        {
            setGameplayPaused(true);
        }
        else if (state == SessionState.paused)
        {
            setGameplayPaused(false);
        }
    }

    private void applyOptionChanges()
    {
        if (engine is null || engine.isDestroyed() || engine.configuration() is null)
        {
            return;
        }
        auto result = engine.configuration().applyPendingChanges(
            engine.modules().actualExecutionEnvironment());
        if (!result.ok())
        {
            stderr.writeln("UI applySettings failed for '", result.failedSetting, "': ", result.status);
        }
    }

    private void discardOptionChanges()
    {
        if (engine is null || engine.isDestroyed() || engine.configuration() is null)
        {
            return;
        }
        engine.configuration().cancelPendingChanges();
    }

    private void resetOptionDefaults(string category)
    {
        if (engine is null || engine.isDestroyed() || engine.configuration() is null)
        {
            return;
        }
        auto result = engine.configuration().restoreDefaults(category);
        if (!result.ok())
        {
            stderr.writeln("UI resetSettings failed for '", result.failedSetting, "': ", result.status);
        }
    }

    private UiInterfaceHandle resolveOrInstantiateScreen(string resource, out bool created)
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
        created = !target.isValid();
        if (created)
        {
            UiFailure failure;
            UiInstantiateOptions options;
            if (instantiateResource(resource, options, target, failure) != UiStatus.success)
            {
                stderr.writeln("Cannot show ", resource, ": ", failure.describe());
                created = false;
                return UiInterfaceHandle.init;
            }
        }
        return target;
    }

    private void showScreen(UiInterfaceHandle source, string resource)
    {
        bool created;
        UiInterfaceHandle target = resolveOrInstantiateScreen(resource, created);
        if (!target.isValid() || target == source)
        {
            return;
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
        if (source.isValid() && (navigationStack.length == 0 || navigationStack[$ - 1] != source))
        {
            navigationStack ~= source;
        }
        cast(void) ui.focusControl(UiControlHandle.init);
    }

    private void pushOverlay(UiInterfaceHandle source, string resource)
    {
        bool created;
        UiInterfaceHandle target = resolveOrInstantiateScreen(resource, created);
        if (!target.isValid() || target == source)
        {
            return;
        }
        if (setInterfaceVisible(target, true) != UiStatus.success)
        {
            if (created)
            {
                destroyInterface(target);
            }
            stderr.writeln("Cannot push overlay ", resource);
            return;
        }
        removeFromStack(overlayStack, target);
        overlayStack ~= target;
        cast(void) ui.focusControl(UiControlHandle.init);
    }

    private void popOverlay(UiInterfaceHandle source, string resource)
    {
        UiInterfaceHandle target;
        if (resource.length != 0)
        {
            foreach_reverse (i, candidate; overlayStack)
            {
                auto inst = candidate.value in instances;
                if (inst !is null && inst.definitionResource == resource)
                {
                    target = candidate;
                    break;
                }
            }
            if (!target.isValid())
            {
                foreach (ref inst; instances.byValue)
                {
                    if (inst.definitionResource == resource && !inst.parent.isValid())
                    {
                        target = inst.handle;
                        break;
                    }
                }
            }
        }
        else if (overlayStack.length != 0)
        {
            target = overlayStack[$ - 1];
        }
        else if (source.isValid())
        {
            target = source;
        }
        if (!target.isValid())
        {
            return;
        }
        removeFromStack(overlayStack, target);
        cast(void) setInterfaceVisible(target, false);
        cast(void) ui.focusControl(UiControlHandle.init);
    }

    private void navigateBack(UiInterfaceHandle source)
    {
        if (overlayStack.length != 0)
        {
            popOverlay(source, null);
            return;
        }
        while (navigationStack.length != 0)
        {
            UiInterfaceHandle previous = navigationStack[$ - 1];
            navigationStack = navigationStack[0 .. $ - 1];
            if ((previous.value in instances) is null || previous == source)
            {
                continue;
            }
            if (setInterfaceVisible(previous, true) == UiStatus.success)
            {
                if (source.isValid())
                {
                    cast(void) setInterfaceVisible(source, false);
                }
                cast(void) ui.focusControl(UiControlHandle.init);
            }
            return;
        }
    }

    private void loadScene(string target)
    {
        if (engine is null || engine.isDestroyed() || engine.session() is null)
        {
            stderr.writeln("UI loadScene failed: session manager unavailable");
            return;
        }
        import std.algorithm.searching : canFind;
        import bluelava.core.session : SessionState;
        auto session = engine.session();
        if (session.effectiveMenuDomains().canFind(target))
        {
            auto result = session.state() == SessionState.active || session.state() == SessionState.paused
                ? session.returnToMainMenu()
                : session.enterMainMenu();
            if (!result.ok())
            {
                stderr.writeln("UI loadScene('", target, "') failed: ", result.error);
            }
            return;
        }
        if (session.effectiveGameplayDomains().canFind(target))
        {
            auto result = session.startNewGame();
            if (!result.ok())
            {
                stderr.writeln("UI loadScene('", target, "') failed: ", result.error);
            }
            return;
        }
        stderr.writeln("UI loadScene failed: domain '", target, "' is not configured in session policy");
    }

    private void setControlVisibility(UiInterfaceHandle iface, string controlId, bool visible)
    {
        auto inst = iface.value in instances;
        if (inst is null)
        {
            return;
        }
        auto ctrl = controlId in inst.localControls;
        if (ctrl is null)
        {
            stderr.writeln("UI flow target control '", controlId, "' not found");
            return;
        }
        if (ui.setVisible(*ctrl, visible) == UiStatus.success)
        {
            inst.controlVisibility[controlId] = visible;
        }
    }

    private void toggleControlVisibility(UiInterfaceHandle iface, string controlId)
    {
        auto inst = iface.value in instances;
        if (inst is null)
        {
            return;
        }
        bool current = true;
        if (auto found = controlId in inst.controlVisibility)
        {
            current = *found;
        }
        setControlVisibility(iface, controlId, !current);
    }

    private void setControlEnabled(UiInterfaceHandle iface, string controlId, bool enabled)
    {
        UiControlHandle ctrl = findControlInInterface(iface, controlId);
        if (!ctrl.isValid())
        {
            stderr.writeln("UI flow target control '", controlId, "' not found");
            return;
        }
        cast(void) ui.setEnabled(ctrl, enabled);
    }

    private void runControlMotion(UiInterfaceHandle iface, string controlId, UiMotionCommand command)
    {
        UiControlHandle ctrl = findControlInInterface(iface, controlId);
        if (!ctrl.isValid())
        {
            stderr.writeln("UI animation target control '", controlId, "' not found");
            return;
        }
        auto motion = cast(UiControlMotion) ui;
        if (motion is null)
        {
            stderr.writeln("UI animation control unavailable on active UI provider");
            return;
        }
        UiStatus st = motion.controlMotion(ctrl, command);
        if (st != UiStatus.success)
        {
            stderr.writeln("UI animation action failed for '", controlId, "': ", st);
        }
    }

    private void playSoundEffect(string resource)
    {
        if (engine is null || engine.isDestroyed())
        {
            return;
        }
        auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
        if (audio is null)
        {
            stderr.writeln("UI playSound skipped: audio capability is inactive");
            return;
        }
        auto status = audio.playUiSound(resource);
        if (status != AudioStatus.success)
            stderr.writeln("UI playSound failed for '", resource, "': ", status);
    }

    private void startAmbientSounds(UiInterfaceHandle iface)
    {
        if (destroyed || engine is null || engine.isDestroyed())
        {
            return;
        }
        auto inst = iface.value in instances;
        if (inst is null || !inst.visible || inst.ambientSounds.length == 0)
        {
            return;
        }
        auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
        if (audio is null)
        {
            return;
        }
        foreach (state; inst.ambientSounds)
        {
            if (state.active)
            {
                continue;
            }
            state.active = true;
            state.warnedLoadFailure = false;
            scheduleAmbientSound(state);
        }
    }

    private void stopAmbientSounds(UiInterfaceHandle iface)
    {
        auto inst = iface.value in instances;
        if (inst is null)
        {
            return;
        }
        stopAmbientSoundList(inst.ambientSounds);
    }

    private void stopAmbientSoundList(AmbientSoundState[] states)
    {
        auto loop = (engine !is null && !engine.isDestroyed()) ? engine.eventLoop() : null;
        auto audio = (engine !is null && !engine.isDestroyed())
            ? cast(AudioCapability) engine.modules().capabilityProvider(audioCapability)
            : null;
        foreach (state; states)
        {
            state.active = false;
            if (state.timer != 0 && loop !is null)
            {
                cast(void) sulfur_event_loop_cancel_timer(loop, state.timer);
            }
            state.timer = 0;
            if (state.activeSound.value != 0 && audio !is null)
            {
                cast(void) audio.stop(state.activeSound);
                cast(void) audio.destroySound(state.activeSound);
            }
            state.activeSound = SoundHandle.init;
        }
    }

    private void scheduleAmbientSound(AmbientSoundState state)
    {
        if (destroyed || !state.active || engine is null || engine.isDestroyed())
        {
            return;
        }
        auto loop = engine.eventLoop();
        if (loop is null)
        {
            return;
        }
        if (state.timer != 0)
        {
            cast(void) sulfur_event_loop_cancel_timer(loop, state.timer);
            state.timer = 0;
        }
        ulong delayNs = ambientDelayNanoseconds(
            state.spec.minIntervalSeconds,
            state.spec.maxIntervalSeconds,
            uniform01());
        if (sulfur_event_loop_after(loop, delayNs, &onAmbientTimer, cast(void*) state,
            &state.timer) != SULFUR_STATUS_SUCCESS)
        {
            state.timer = 0;
            state.active = false;
            stderr.writeln("UI ambientSound failed to schedule '", state.spec.resource, "'");
        }
    }

    private void fireAmbientSound(AmbientSoundState state)
    {
        if (destroyed || !state.active || engine is null || engine.isDestroyed())
        {
            return;
        }
        auto inst = state.iface.value in instances;
        if (inst is null || !inst.visible)
        {
            stopAmbientSoundList([state]);
            return;
        }
        auto audio = cast(AudioCapability) engine.modules().capabilityProvider(audioCapability);
        if (audio is null)
        {
            state.active = false;
            return;
        }
        if (state.activeSound.value != 0)
        {
            SoundState current;
            AudioStatus st = audio.state(state.activeSound, current);
            if (st == AudioStatus.success &&
                (current.state == PlaybackState.playing ||
                 current.state == PlaybackState.scheduled ||
                 current.state == PlaybackState.paused))
            {
                scheduleAmbientSound(state);
                return;
            }
            cast(void) audio.destroySound(state.activeSound);
            state.activeSound = SoundHandle.init;
        }
        SoundHandle sound;
        AudioStatus created = audio.createUiSound(state.spec.resource, sound);
        if (created != AudioStatus.success)
        {
            if (!state.warnedLoadFailure)
            {
                state.warnedLoadFailure = true;
                stderr.writeln("UI ambientSound failed to load '", state.spec.resource, "': ", created);
            }
            state.active = false;
            return;
        }
        if (audio.play(sound) == AudioStatus.success)
        {
            state.activeSound = sound;
        }
        else
        {
            cast(void) audio.destroySound(sound);
        }
        scheduleAmbientSound(state);
    }

    private static extern(C) void onAmbientTimer(void* user)
    {
        try
        {
            auto state = cast(AmbientSoundState) user;
            if (state is null)
            {
                return;
            }
            state.timer = 0;
            if (state.manager is null)
            {
                return;
            }
            state.manager.fireAmbientSound(state);
        }
        catch (Exception)
        {
        }
    }

    private void applyStateAction(string target, string rawValue, UiActionKind kind)
    {
        import std.algorithm.searching : startsWith;
        import std.conv : ConvException, to;
        import std.string : split;

        if (target.length == 0)
        {
            return;
        }

        if (target.startsWith("setting:"))
        {
            string settingId = target["setting:".length .. $];
            if (engine is null || engine.configuration() is null)
            {
                return;
            }
            import bluelava.core.manifest : ConfigurationSettingPolicy;
            ConfigurationSettingPolicy policy;
            if (!engine.configuration().lookupPolicy(settingId, policy))
            {
                stderr.writeln("UI state action: unknown setting '", settingId, "'");
                return;
            }
            PropertyValue next;
            if (kind == UiActionKind.resetState)
            {
                next = policy.defaultValue;
            }
            else if (kind == UiActionKind.toggleState)
            {
                PropertyValue current;
                if (!engine.configuration().get(settingId, current) || current.kind != PropertyValueKind.boolean)
                {
                    stderr.writeln("UI toggleState requires a boolean setting '", settingId, "'");
                    return;
                }
                next = PropertyValue(PropertyValueKind.boolean, !current.booleanValue);
            }
            else
            {
                if (!parsePropertyLiteral(policy.valueKind, rawValue, next))
                {
                    stderr.writeln("UI setState invalid value '", rawValue, "' for setting '", settingId, "'");
                    return;
                }
            }
            cast(void) engine.configuration().setRuntimeValue(settingId, next);
            return;
        }

        if (target.startsWith("domain:"))
        {
            string[] parts = target["domain:".length .. $].split(':');
            if (parts.length != 2 || engine is null)
            {
                stderr.writeln("UI state action invalid domain target '", target, "'");
                return;
            }
            Domain domain;
            if (!engine.domains().lookup(parts[0], domain))
            {
                stderr.writeln("UI state action domain '", parts[0], "' not found");
                return;
            }
            string prop = parts[1];
            if (prop == "paused")
            {
                import bluelava.core.domain_types : DomainLifecycleState;
                bool current = domain.state() == DomainLifecycleState.paused;
                bool desired = kind == UiActionKind.resetState ? false
                    : kind == UiActionKind.toggleState ? !current
                    : (rawValue == "true" || rawValue == "1");
                if (desired && !current)
                {
                    cast(void) domain.pause();
                }
                else if (!desired && current)
                {
                    cast(void) domain.resume();
                }
                return;
            }
            if (prop == "timeScale")
            {
                double desired = 1.0;
                if (kind == UiActionKind.setState)
                {
                    try
                    {
                        desired = rawValue.to!double;
                    }
                    catch (ConvException)
                    {
                        stderr.writeln("UI setState invalid timeScale '", rawValue, "'");
                        return;
                    }
                }
                cast(void) domain.setTimeScale(desired);
                return;
            }
            stderr.writeln("UI state action unsupported domain property '", prop, "'");
            return;
        }

        if (target.startsWith("entity:"))
        {
            string[] parts = target["entity:".length .. $].split(':');
            if (parts.length != 4 || engine is null)
            {
                stderr.writeln("UI state action invalid entity target '", target, "'");
                return;
            }
            Domain domain;
            if (!engine.domains().lookup(parts[0], domain))
            {
                stderr.writeln("UI state action domain '", parts[0], "' not found");
                return;
            }
            ulong entId = 0;
            foreach (candidate; domain.entities().enumerate())
            {
                if (candidate.name() == parts[1])
                {
                    entId = candidate.id();
                    break;
                }
            }
            if (entId == 0)
            {
                stderr.writeln("UI state action entity '", parts[1], "' not found");
                return;
            }
            import bluelava.core.component : ComponentStatus;
            PropertyValue current;
            if (domain.components().getProperty(entId, parts[2], parts[3], current) != ComponentStatus.success)
            {
                stderr.writeln("UI state action property '", parts[2], ".", parts[3], "' not found");
                return;
            }
            if ((target in initialStateValues) is null)
            {
                initialStateValues[target] = current;
            }
            PropertyValue next;
            if (kind == UiActionKind.resetState)
            {
                next = initialStateValues[target];
            }
            else if (kind == UiActionKind.toggleState)
            {
                if (current.kind != PropertyValueKind.boolean)
                {
                    stderr.writeln("UI toggleState requires a boolean property '", target, "'");
                    return;
                }
                next = PropertyValue(PropertyValueKind.boolean, !current.booleanValue);
            }
            else if (!parsePropertyLiteral(current.kind, rawValue, next))
            {
                stderr.writeln("UI setState invalid value '", rawValue, "' for '", target, "'");
                return;
            }
            cast(void) domain.components().setProperty(entId, parts[2], parts[3], next);
            return;
        }

        if (bindings is null)
        {
            return;
        }
        string key = target.startsWith("state:") ? target["state:".length .. $] : target;
        PropertyValue current;
        bool exists = bindings.getScriptValue(key, current);
        if (exists && (key in initialStateValues) is null)
        {
            initialStateValues[key] = current;
        }
        PropertyValue next;
        if (kind == UiActionKind.resetState)
        {
            if (auto initial = key in initialStateValues)
            {
                next = *initial;
            }
            else
            {
                next = PropertyValue(PropertyValueKind.boolean, false);
            }
        }
        else if (kind == UiActionKind.toggleState)
        {
            bool flag = exists && current.kind == PropertyValueKind.boolean ? current.booleanValue : false;
            next = PropertyValue(PropertyValueKind.boolean, !flag);
            if (!exists && (key in initialStateValues) is null)
            {
                initialStateValues[key] = PropertyValue(PropertyValueKind.boolean, false);
            }
        }
        else
        {
            if (exists)
            {
                if (!parsePropertyLiteral(current.kind, rawValue, next))
                {
                    next = inferPropertyLiteral(rawValue);
                }
            }
            else
            {
                next = inferPropertyLiteral(rawValue);
                PropertyValue fallback;
                if (next.kind == PropertyValueKind.boolean)
                {
                    fallback.kind = PropertyValueKind.boolean;
                }
                else if (next.kind == PropertyValueKind.floatingPoint)
                {
                    fallback.kind = PropertyValueKind.floatingPoint;
                    fallback.floatingValue = 0.0;
                }
                else
                {
                    fallback.kind = PropertyValueKind.string;
                }
                initialStateValues[key] = fallback;
            }
        }
        bindings.setScriptValue(key, next);
    }

    private static PropertyValue inferPropertyLiteral(string raw)
    {
        import std.conv : ConvException, to;
        if (raw == "true")
        {
            return PropertyValue(PropertyValueKind.boolean, true);
        }
        if (raw == "false")
        {
            return PropertyValue(PropertyValueKind.boolean, false);
        }
        try
        {
            PropertyValue numeric;
            numeric.kind = PropertyValueKind.floatingPoint;
            numeric.floatingValue = raw.to!double;
            return numeric;
        }
        catch (ConvException)
        {
            PropertyValue text;
            text.kind = PropertyValueKind.string;
            text.stringValue = raw;
            return text;
        }
    }

    private static bool parsePropertyLiteral(PropertyValueKind kind, string raw, out PropertyValue value)
    {
        import std.conv : ConvException, to;
        value.kind = kind;
        try
        {
            switch (kind)
            {
                case PropertyValueKind.boolean:
                    if (raw == "true" || raw == "1")
                    {
                        value.booleanValue = true;
                        return true;
                    }
                    if (raw == "false" || raw == "0")
                    {
                        value.booleanValue = false;
                        return true;
                    }
                    return false;
                case PropertyValueKind.signedInteger:
                    value.signedValue = raw.to!long;
                    return true;
                case PropertyValueKind.unsignedInteger:
                    value.unsignedValue = raw.to!ulong;
                    return true;
                case PropertyValueKind.floatingPoint:
                    value.floatingValue = raw.to!double;
                    return true;
                case PropertyValueKind.string:
                case PropertyValueKind.enumeration:
                    value.stringValue = raw;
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

    /// Resolve and check the definition before creating controls, e.g. to start its bound domains.
    UiStatus loadDefinitionResource(string resourceIdentifier, out UiDefinition definition,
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
        stopAmbientSoundList(instance.ambientSounds);
        instance.ambientSounds = null;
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
            PropertyMapEntry[] state = [
                PropertyMapEntry("definitionResource", propString(inst.definitionResource)),
                PropertyMapEntry("definitionIdentifier", propString(inst.definitionIdentifier)),
                PropertyMapEntry("instanceIdentifier", propString(inst.instanceIdentifier)),
                PropertyMapEntry("domainIdentifier", propString(inst.domainIdentifier)),
                PropertyMapEntry("visible", propBool(inst.visible)),
                PropertyMapEntry("enabled", propBool(inst.enabled)),
                PropertyMapEntry("controls", propArray(controlStates)),
            ];
            if (inst.hasStackingOrder)
                state ~= PropertyMapEntry("stackingOrder", propInt(inst.stackingOrder));
            entries ~= PersistenceEntry(participantIdentifier(),
                "ui_interface:" ~ keyName,
                persistenceSchemaVersion(), false, propMap(state));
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
            restoreStackingOrder(handle, entry.payload);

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
