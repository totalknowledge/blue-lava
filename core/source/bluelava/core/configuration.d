// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.configuration;

public import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.types : PropertyValue, PropertyValueKind, validIdentifier;
import bluelava.sulfur.native : sulfur_event_type;
import std.algorithm.searching : canFind;

/// Standard runtime setting identifiers registered by Core.
/// GPU and compute device selection is intentionally omitted.
enum string settingWindowWidth = "window.width";
enum string settingWindowHeight = "window.height";
enum string settingWindowFullscreen = "window.fullscreen";
enum string settingWindowMode = "window.mode";
enum string settingWindowDecoration = "window.decoration";
enum string settingWindowMaximized = "window.maximized";
enum string settingWindowDisplay = "window.display";
/// Whether the window's size, maximized and fullscreen state are saved as user preferences when it closes.
enum string settingRememberWindow = "window.rememberState";

enum string settingGraphicsVsync = "graphics.vsync";
enum string settingGraphicsPresentationMode = "graphics.presentationMode";
enum string settingGraphicsRenderScale = "graphics.renderScale";
enum string settingGraphicsShadowsEnabled = "graphics.shadowsEnabled";
enum string settingGraphicsShadowAtlasSize = "graphics.shadowAtlasSize";
enum string settingGraphicsQualityPreset = "graphics.qualityPreset";

enum string settingRuntimeFrameRateLimit = "runtime.frameRateLimit";

enum string settingAudioMasterVolume = "audio.masterVolume";
enum string settingAudioMasterMuted = "audio.masterMuted";
enum string settingAudioGroupPrefix = "audio.group.";
enum string settingAudioGroupMusic = "audio.group.music";
enum string settingAudioGroupEffects = "audio.group.effects";
enum string settingAudioGroupVoice = "audio.group.voice";
enum string settingAudioGroupAmbient = "audio.group.ambient";
enum string settingAudioGroupUi = "audio.group.ui";
enum string settingAudioGroupVideo = "audio.group.video";
enum string settingAudioGroupCutscene = "audio.group.cutscene";

enum string settingVideoGain = "video.gain";
enum string settingVideoMuted = "video.muted";
enum string settingCutsceneGain = "cutscene.gain";
enum string settingCutsceneMuted = "cutscene.muted";

enum string settingUiLanguage = "ui.language";
enum string settingUiScale = "ui.scale";
enum string settingUiTextScale = "ui.textScale";
enum string settingUiTheme = "ui.theme";
enum string settingUiReducedMotion = "ui.reducedMotion";
enum string settingUiAnimationsEnabled = "ui.animationsEnabled";

enum string settingSubtitlesEnabled = "accessibility.subtitles";
enum string settingCaptionsEnabled = "accessibility.captions";
enum string settingSubtitleLanguage = "accessibility.subtitleLanguage";
enum string settingSubtitleScale = "accessibility.subtitleScale";

/// Administration is off until a deployment configuration sets this.
enum string settingAdminEnabled = "bluelava.server.admin.enabled";
/// WebTransport route of the administration service. Game scripts cannot claim it once the
/// server has registered it.
enum string settingAdminRoute = "bluelava.server.admin.route";
/// Optional `HOST:PORT` for an administration endpoint separate from gameplay. Required when the
/// gameplay endpoint cannot serve a second route.
enum string settingAdminListen = "bluelava.server.admin.listen";

/// Sulfur event emitted when one or more configuration settings change.
struct ConfigurationChangedEvent
{
    ulong contextIdentifier;
    ulong revision;
    uint changedCount;
    bool requiresRestart;
    bool requiresResourceRecreation;
    char[128] firstSetting = '\0';
}

static immutable sulfur_event_type configurationChangedEventType = sulfur_event_type(
    ConfigurationChangedEvent.sizeof, null, null, null, null);

/// Runtime state of one setting distinguishing requested and effective values.
struct SettingRuntimeState
{
    string identifier;
    PropertyValue requested;
    PropertyValue effective;
    ConfigurationScope winningScope = ConfigurationScope.engineDefaults;
    bool hasEffectiveOverride;
    bool hasPendingChange;
    PropertyValue pendingValue;
    bool requiresRestart;
    bool requiresResourceRecreation;
    bool pendingRestart;
    bool pendingResourceRecreation;
}

/// Summary of applying staged setting changes or restoring defaults.
struct SettingsApplyResult
{
    ManifestStatus status = ManifestStatus.success;
    string failedSetting;
    string[] appliedSettings;
    bool requiresRestart;
    bool requiresResourceRecreation;
    bool persisted;
    string persistenceError;

    bool ok() const
    {
        return status == ManifestStatus.success;
    }
}

/// Callback invoked whenever configuration values are updated, applied, or restored.
alias ConfigurationChangeListener = void delegate(const string[] changedIdentifiers);

/// Library-neutral storage boundary for loading and persisting `ConfigurationScope.userPreferences`
/// independently of installed game databases and gameplay saves.
enum runtimeUserPreferenceSource = "bluelava.user";

interface UserPreferenceStore
{
    bool loadUserPreferences(out ConfigurationLayer layer, out string error);
    bool saveUserPreferences(const ConfigurationLayer layer, out string error);
}

package PropertyValue makeBool(bool v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.boolean;
    p.booleanValue = v;
    return p;
}

private PropertyValue makeUint(ulong v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.unsignedInteger;
    p.unsignedValue = v;
    return p;
}

package PropertyValue makeFloat(double v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.floatingPoint;
    p.floatingValue = v;
    return p;
}

package PropertyValue makeString(string v)
{
    PropertyValue p;
    p.kind = PropertyValueKind.string;
    p.stringValue = v;
    return p;
}

/// Registers standard engine-default runtime settings on `configuration`.
public void registerRuntimeSettings(ConfigurationManager configuration)
{
    if (configuration is null)
        return;

    static immutable ConfigurationScope[] userWritable = [
        ConfigurationScope.gameDeveloper,
        ConfigurationScope.officialContent,
        ConfigurationScope.modification,
        ConfigurationScope.userPreferences,
        ConfigurationScope.deployment,
        ConfigurationScope.runtimeState,
    ];

    void add(string id, string displayName, string category, PropertyValue def,
        bool hasMin = false, double minVal = 0.0, bool hasMax = false, double maxVal = 0.0,
        string[] allowed = null, bool needsRestart = false, bool needsRecreate = false)
    {
        ConfigurationSettingPolicy existing;
        if (configuration.lookupPolicy(id, existing))
            return;
        ConfigurationSettingPolicy p;
        p.identifier = id;
        p.displayName = displayName;
        p.category = category;
        p.valueKind = def.kind;
        p.hasDefault = true;
        p.defaultValue = def;
        p.hasMinimum = hasMin;
        p.minimum = minVal;
        p.hasMaximum = hasMax;
        p.maximum = maxVal;
        p.overridableScopes = userWritable.dup;
        p.allowedValues = allowed;
        p.requiresRestart = needsRestart;
        p.requiresResourceRecreation = needsRecreate;
        cast(void) configuration.registerEngineDefault(p);
    }

    // Window & Display
    add(settingRememberWindow, "Remember Window State", "window", makeBool(false));
    add(settingWindowWidth, "Window Width", "window", makeUint(1280), true, 64, true, 16384);
    add(settingWindowHeight, "Window Height", "window", makeUint(720), true, 64, true, 16384);
    add(settingWindowFullscreen, "Fullscreen", "window", makeBool(false));
    add(settingWindowMode, "Window Mode", "window", makeString("windowed"),
        false, 0, false, 0, ["windowed", "borderless", "fullscreen"]);
    add(settingWindowDecoration, "Window Decorations", "window", makeString("auto"),
        false, 0, false, 0, ["auto", "native", "sulfur", "none"], true);
    add(settingWindowMaximized, "Maximized", "window", makeBool(false));
    add(settingWindowDisplay, "Display", "window", makeUint(0), true, 0);

    // Presentation & Runtime Frame Rate
    add(settingGraphicsVsync, "Vertical Sync", "graphics", makeBool(true));
    add(settingGraphicsPresentationMode, "Presentation Mode", "graphics", makeString("vsync"),
        false, 0, false, 0, ["vsync", "low_latency", "allow_tearing"]);
    add(settingRuntimeFrameRateLimit, "Frame Rate Limit", "graphics", makeFloat(0.0), true, 0.0, true, 1000.0);

    // Graphics Quality (GPU / compute device selection intentionally omitted)
    add(settingGraphicsRenderScale, "Render Scale", "graphics", makeFloat(1.0), true, 0.25, true, 2.0);
    add(settingGraphicsShadowsEnabled, "Shadows", "graphics", makeBool(true));
    add(settingGraphicsShadowAtlasSize, "Shadow Atlas Size", "graphics", makeUint(1024), true, 0, true, 8192,
        null, false, true);
    add(settingGraphicsQualityPreset, "Quality Preset", "graphics", makeString("medium"));

    // Audio
    add(settingAudioMasterVolume, "Master Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioMasterMuted, "Master Mute", "audio", makeBool(false));
    add(settingAudioGroupMusic, "Music Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioGroupEffects, "Effects Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioGroupVoice, "Voice Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioGroupAmbient, "Ambient Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioGroupUi, "UI Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioGroupVideo, "Video Audio Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingAudioGroupCutscene, "Cutscene Audio Volume", "audio", makeFloat(1.0), true, 0.0, true, 2.0);

    // Video & Cutscene
    add(settingVideoGain, "Video Gain", "video", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingVideoMuted, "Video Mute", "video", makeBool(false));
    add(settingCutsceneGain, "Cutscene Gain", "cutscene", makeFloat(1.0), true, 0.0, true, 2.0);
    add(settingCutsceneMuted, "Cutscene Mute", "cutscene", makeBool(false));

    // UI
    // A locale such as "fr-CA". Empty follows the operating system.
    add(settingUiLanguage, "Language", "ui", makeString(""));
    add(settingUiScale, "UI Scale", "ui", makeFloat(1.0), true, 0.5, true, 3.0);
    add(settingUiTextScale, "Text Scale", "ui", makeFloat(1.0), true, 0.5, true, 3.0);
    add(settingUiTheme, "UI Theme", "ui", makeString("dark"), false, 0, false, 0, ["dark", "light"]);
    add(settingUiReducedMotion, "Reduced Motion", "ui", makeBool(false));
    add(settingUiAnimationsEnabled, "UI Animations", "ui", makeBool(true));

    // Accessibility / Subtitles & Captions
    add(settingSubtitlesEnabled, "Subtitles", "accessibility", makeBool(true));
    add(settingCaptionsEnabled, "Accessibility Captions", "accessibility", makeBool(false));
    add(settingSubtitleLanguage, "Subtitle Language", "accessibility", makeString(""));
    add(settingSubtitleScale, "Subtitle Scale", "accessibility", makeFloat(1.0), true, 0.5, true, 3.0);

    add(settingAdminEnabled, "Administration", "administration", makeBool(false), false, 0, false, 0,
        null, true);
    add(settingAdminRoute, "Administration Route", "administration", makeString("/admin"), false, 0,
        false, 0, null, true);
    add(settingAdminListen, "Administration Listen", "administration", makeString(""), false, 0, false,
        0, null, true);
}

/// Per-context configuration coordinator enforcing ownership, policy, precedence,
/// requested/effective separation, staged apply/cancel/restore, presets, and persistence.
final class ConfigurationManager
{
    private static struct RegisteredListener
    {
        ulong id;
        ConfigurationChangeListener callback;
    }

    private GameManifest activeManifest;
    private bool hasActiveManifest;
    private ConfigurationSettingPolicy[string] policies;
    private string[] policyOrder;
    private ConfigurationSettingPolicy[string] gameControlledPolicies;
    private string rejection;
    private PropertyValue[string] engineDefaultValues;
    private ConfigurationLayer[][uint] scopedLayers;
    private PropertyValue[string] runtimeOverrides;

    private PropertyValue[string] effectiveValues;
    private PropertyValue[string] pendingUserChanges;
    private string[] pendingChangeOrder;
    private bool[string] pendingRestartSet;
    private bool[string] pendingRecreationSet;
    private SettingsPresetDefinition[string] registeredPresets;
    private string[] presetOrder;

    private RegisteredListener[] listeners;
    private ulong nextListenerId = 1;
    private ulong changeRevision = 0;
    private bool notifyingProviders;
    private void delegate(const ref ConfigurationChangedEvent) eventEmitter;

    private UserPreferenceStore prefStore;
    private string prefSourceIdentifier = runtimeUserPreferenceSource;

    package void setEventEmitter(void delegate(const ref ConfigurationChangedEvent) emitter)
    {
        eventEmitter = emitter;
    }

    bool hasManifest() const
    {
        return hasActiveManifest;
    }

    const(GameManifest) manifest() const
    {
        return activeManifest;
    }

    ulong revision() const
    {
        return changeRevision;
    }

    /// Registers a listener invoked whenever settings change. Returns a handle for `removeChangeListener`.
    ulong addChangeListener(ConfigurationChangeListener callback)
    {
        if (callback is null)
            return 0;
        ulong handle = nextListenerId++;
        listeners ~= RegisteredListener(handle, callback);
        return handle;
    }

    void removeChangeListener(ulong handle)
    {
        foreach (idx, ref item; listeners)
        {
            if (item.id == handle)
            {
                listeners = listeners[0 .. idx] ~ listeners[idx + 1 .. $];
                return;
            }
        }
    }

    /// Attaches a neutral user preference store for persisting `ConfigurationScope.userPreferences`.
    void setUserPreferenceStore(UserPreferenceStore store, string sourceIdentifier = runtimeUserPreferenceSource)
    {
        prefStore = store;
        prefSourceIdentifier = sourceIdentifier.length != 0 ? sourceIdentifier : runtimeUserPreferenceSource;
    }

    UserPreferenceStore userPreferenceStore()
    {
        return prefStore;
    }

    /// Saves the current `ConfigurationScope.userPreferences` entries through the attached store.
    bool saveUserPreferences(out string error)
    {
        error = null;
        if (prefStore is null)
        {
            error = "No user preference store is configured";
            return false;
        }
        ConfigurationLayer layer;
        layer.scopeLevel = ConfigurationScope.userPreferences;
        layer.sourceIdentifier = prefSourceIdentifier;
        layer.entries = scopeEntries(ConfigurationScope.userPreferences);
        return prefStore.saveUserPreferences(layer, error);
    }

    /// Enumerates all registered setting identifiers in registration order.
    string[] settingIdentifiers(string categoryFilter = "") const
    {
        if (categoryFilter.length == 0)
            return policyOrder.dup;
        string[] filtered;
        foreach (id; policyOrder)
        {
            if (auto p = id in policies)
            {
                if (p.category == categoryFilter)
                    filtered ~= id;
            }
        }
        return filtered;
    }

    /// Registers a game-defined settings preset (e.g. graphics quality tier).
    ManifestStatus registerPreset(const SettingsPresetDefinition preset)
    {
        if (!validIdentifier(preset.identifier))
            return ManifestStatus.invalidSettingPolicy;
        SettingsPresetDefinition copy;
        copy.identifier = preset.identifier;
        copy.displayName = preset.displayName;
        copy.category = preset.category.length != 0 ? preset.category : "graphics";
        bool[string] seen;
        foreach (ref entry; preset.entries)
        {
            auto policy = entry.identifier in policies;
            if (policy is null)
                return ManifestStatus.unknownSetting;
            if ((entry.identifier in seen) !is null || entry.identifier == settingGraphicsQualityPreset ||
                policy.confidential)
                return ManifestStatus.invalidSettingPolicy;
            PropertyValue value = coerceToPolicyKind(*policy, entry.value);
            if (!validateSettingValue(*policy, value))
                return ManifestStatus.invalidSettingValue;
            seen[entry.identifier] = true;
            copy.entries ~= ConfigurationEntry(entry.identifier, value);
        }
        if ((preset.identifier in registeredPresets) is null)
            presetOrder ~= preset.identifier;
        registeredPresets[preset.identifier] = copy;
        return ManifestStatus.success;
    }

    SettingsPresetDefinition[] presets(string categoryFilter = "") const
    {
        SettingsPresetDefinition[] result;
        foreach (id; presetOrder)
        {
            if (auto found = id in registeredPresets)
            {
                if (categoryFilter.length == 0 || found.category == categoryFilter)
                {
                    SettingsPresetDefinition copy;
                    copy.identifier = found.identifier;
                    copy.displayName = found.displayName;
                    copy.category = found.category;
                    copy.entries = found.entries.dup;
                    result ~= copy;
                }
            }
        }
        return result;
    }

    bool lookupPreset(string identifier, out SettingsPresetDefinition preset) const
    {
        if (auto found = identifier in registeredPresets)
        {
            preset.identifier = found.identifier;
            preset.displayName = found.displayName;
            preset.category = found.category;
            preset.entries = found.entries.dup;
            return true;
        }
        return false;
    }

    /// Applies (or stages) all entries of a registered game-defined preset.
    SettingsApplyResult applyPreset(string presetIdentifier,
        ModuleExecutionEnvironment activeEnvironment = ModuleExecutionEnvironment.headless,
        bool stageOnly = false, bool onlineSession = false, bool persist = true)
    {
        SettingsApplyResult result;
        SettingsPresetDefinition preset;
        if (!lookupPreset(presetIdentifier, preset))
        {
            result.status = ManifestStatus.unknownSetting;
            result.failedSetting = presetIdentifier;
            return result;
        }
        auto entries = preset.entries;
        if (preset.category == "graphics")
            entries = entries ~ ConfigurationEntry(settingGraphicsQualityPreset, makeString(preset.identifier));
        foreach (ref entry; entries)
        {
            auto policy = entry.identifier in policies;
            result.status = policy is null ? ManifestStatus.unknownSetting :
                checkOverrideAllowed(*policy, ConfigurationScope.userPreferences,
                    entry.value, activeEnvironment, onlineSession);
            if (result.status != ManifestStatus.success)
            {
                result.failedSetting = entry.identifier;
                return result;
            }
        }
        string[] changed;
        foreach (ref entry; entries)
        {
            changed ~= entry.identifier;
            if (stageOnly)
            {
                setPendingEntry(entry.identifier, entry.value);
            }
            else
            {
                rememberDeferredValue(entry.identifier);
                upsertUserPreferenceEntry(entry.identifier, entry.value);
                runtimeOverrides.remove(entry.identifier);
                removePendingEntry(entry.identifier);
                trackLifecycleFlags(entry.identifier, result.requiresRestart, result.requiresResourceRecreation);
            }
        }
        if (stageOnly)
        {
            result.appliedSettings = changed;
            return result;
        }
        result.appliedSettings = changed;
        notifyChanged(changed, result.requiresRestart, result.requiresResourceRecreation);
        if (persist)
            persistIfAttached(result);
        return result;
    }

    ManifestStatus registerEngineDefault(ConfigurationSettingPolicy policy)
    {
        if (!validIdentifier(policy.identifier) || !policy.hasDefault ||
            (policy.identifier in gameControlledPolicies) !is null ||
            !validateSettingValue(policy, policy.defaultValue))
        {
            return ManifestStatus.invalidSettingPolicy;
        }
        if ((policy.identifier in policies) is null)
        {
            policyOrder ~= policy.identifier;
        }
        policies[policy.identifier] = policy;
        engineDefaultValues[policy.identifier] = policy.defaultValue;
        return ManifestStatus.success;
    }

    /// Registers an optional engine setting that only the game may set, in its manifest or its
    /// game-developer layer. It has no engine default, so `get` finds no value until the game sets
    /// one. A manifest may declare the setting to give it a value or a narrower range, but cannot
    /// change its kind, widen its range or let another scope override it.
    ManifestStatus registerGameControlledSetting(ConfigurationSettingPolicy policy)
    {
        if (!validIdentifier(policy.identifier) || policy.hasDefault || policy.confidential ||
            policy.overridableScopes.length != 0 || (policy.identifier in policies) !is null)
        {
            return ManifestStatus.invalidSettingPolicy;
        }
        policyOrder ~= policy.identifier;
        policies[policy.identifier] = policy;
        gameControlledPolicies[policy.identifier] = policy;
        return ManifestStatus.success;
    }

    /// Why the last `bindManifest` or `applyLayer` refused a setting, or null when it did not.
    string rejectionReason() const
    {
        return rejection;
    }

    private static string describeRejection(const ConfigurationSettingPolicy policy, ManifestStatus status,
        ConfigurationScope scopeLevel)
    {
        import std.conv : to;
        import std.format : format;

        string setting = "setting '" ~ policy.identifier ~ "' ";
        if (status == ManifestStatus.unauthorizedOverride)
        {
            return setting ~ "may not be set by the " ~ scopeLevel.to!string ~ " scope";
        }
        if (status != ManifestStatus.invalidSettingValue)
        {
            return setting ~ "was refused: " ~ status.to!string;
        }
        string expected = setting ~ "requires a value of kind " ~ policy.valueKind.to!string;
        if (policy.hasMinimum)
        {
            expected ~= format(", at least %.15g", policy.minimum);
        }
        if (policy.hasMaximum)
        {
            expected ~= format(", at most %.15g", policy.maximum);
        }
        if (policy.allowedValues.length != 0)
        {
            expected ~= format(", one of %-(%s, %)", policy.allowedValues);
        }
        return expected;
    }

    private ManifestStatus constrainGameControlledSetting(ref ConfigurationSettingPolicy setting)
    {
        import std.algorithm.comparison : max, min;

        const(ConfigurationSettingPolicy)* reserved = setting.identifier in gameControlledPolicies;
        if (reserved is null)
        {
            return ManifestStatus.success;
        }
        if (setting.overridableScopes.length != 0 || setting.confidential)
        {
            rejection = "setting '" ~ setting.identifier ~
                "' is controlled by the game and may not be confidential or overridable by other scopes";
            return ManifestStatus.invalidSettingPolicy;
        }
        if (setting.valueKind != reserved.valueKind ||
            (setting.hasDefault && !validateSettingValue(*reserved, setting.defaultValue)))
        {
            rejection = describeRejection(*reserved, ManifestStatus.invalidSettingValue,
                ConfigurationScope.gameDeveloper);
            return ManifestStatus.invalidSettingValue;
        }
        if (reserved.hasMinimum)
        {
            setting.minimum = setting.hasMinimum ? max(setting.minimum, reserved.minimum) : reserved.minimum;
            setting.hasMinimum = true;
        }
        if (reserved.hasMaximum)
        {
            setting.maximum = setting.hasMaximum ? min(setting.maximum, reserved.maximum) : reserved.maximum;
            setting.hasMaximum = true;
        }
        return ManifestStatus.success;
    }

    ManifestStatus bindManifest(GameManifest candidate,
        ModuleVersion engineVersion,
        ModuleExecutionEnvironment activeEnvironment)
    {
        rejection = null;
        candidate.settings = candidate.settings.dup;
        foreach (ref setting; candidate.settings)
        {
            ManifestStatus constrained = constrainGameControlledSetting(setting);
            if (constrained != ManifestStatus.success)
            {
                return constrained;
            }
        }
        ManifestStatus valid = validateGameManifest(candidate, engineVersion);
        if (valid != ManifestStatus.success)
        {
            return valid;
        }
        if (!environmentMatchesList(candidate.supportedEnvironments, activeEnvironment))
        {
            return ManifestStatus.unsupportedExecutionEnvironment;
        }

        activeManifest = candidate;
        hasActiveManifest = true;
        string[] changed;
        foreach (setting; candidate.settings)
        {
            if ((setting.identifier in policies) is null)
            {
                policyOrder ~= setting.identifier;
            }
            policies[setting.identifier] = setting;
            changed ~= setting.identifier;
        }
        foreach (ref preset; candidate.settingPresets)
        {
            auto status = registerPreset(preset);
            if (status != ManifestStatus.success)
                return status;
        }
        if (changed.length != 0)
            notifyChanged(changed, false, false);
        return ManifestStatus.success;
    }

    /// Converts a non-negative signed integer to an unsigned one, and any integer to a float, when
    /// the setting's policy asks for that kind. Other values are returned unchanged.
    private static PropertyValue coerceToPolicyKind(const ConfigurationSettingPolicy policy, PropertyValue value)
    {
        if (value.kind == PropertyValueKind.signedInteger && policy.valueKind == PropertyValueKind.unsignedInteger &&
            value.signedValue >= 0)
        {
            value.kind = PropertyValueKind.unsignedInteger;
            value.unsignedValue = cast(ulong) value.signedValue;
        }
        if (policy.valueKind == PropertyValueKind.floatingPoint)
        {
            if (value.kind == PropertyValueKind.signedInteger)
                value = makeFloat(cast(double) value.signedValue);
            else if (value.kind == PropertyValueKind.unsignedInteger)
                value = makeFloat(cast(double) value.unsignedValue);
        }
        return value;
    }

    private ManifestStatus checkOverrideAllowed(
        const ConfigurationSettingPolicy policy,
        ConfigurationScope scopeLevel,
        const PropertyValue value,
        ModuleExecutionEnvironment activeEnvironment,
        bool onlineSession) const
    {
        if (!validateSettingValue(policy, value))
        {
            return ManifestStatus.invalidSettingValue;
        }

        if (policy.confidential)
        {
            if (isDistributableScope(scopeLevel) ||
                scopeLevel == ConfigurationScope.userPreferences ||
                activeEnvironment == ModuleExecutionEnvironment.client)
            {
                return ManifestStatus.confidentialSettingViolation;
            }
        }

        if (scopeLevel == ConfigurationScope.deployment &&
            activeEnvironment == ModuleExecutionEnvironment.client)
        {
            return ManifestStatus.unauthorizedOverride;
        }

        if (!environmentMatchesList(policy.allowedEnvironments, activeEnvironment))
        {
            return ManifestStatus.unsupportedExecutionEnvironment;
        }

        if (policy.circumstance == ConfigurationCircumstance.offlineOnly && onlineSession)
        {
            return ManifestStatus.circumstanceViolation;
        }
        if (policy.circumstance == ConfigurationCircumstance.onlineOnly && !onlineSession)
        {
            return ManifestStatus.circumstanceViolation;
        }
        if (policy.circumstance == ConfigurationCircumstance.developmentOnly &&
            activeEnvironment != ModuleExecutionEnvironment.designer)
        {
            return ManifestStatus.circumstanceViolation;
        }

        if (scopeLevel == ConfigurationScope.engineDefaults ||
            scopeLevel == ConfigurationScope.gameDeveloper)
        {
            return ManifestStatus.success;
        }

        foreach (allowed; policy.overridableScopes)
        {
            if (allowed == scopeLevel)
            {
                return ManifestStatus.success;
            }
        }
        return ManifestStatus.unauthorizedOverride;
    }

    ManifestStatus applyLayer(const ConfigurationLayer layer,
        ModuleExecutionEnvironment activeEnvironment = ModuleExecutionEnvironment.headless,
        bool onlineSession = false)
    {
        rejection = null;
        if (layer.scopeLevel == ConfigurationScope.runtimeState)
        {
            foreach (entry; layer.entries)
            {
                ManifestStatus st = setRuntimeValue(entry.identifier,
                    entry.value, activeEnvironment, onlineSession);
                if (st != ManifestStatus.success)
                {
                    return st;
                }
            }
            return ManifestStatus.success;
        }

        // JSON numbers arrive as signed integers, so a layer such as a game's defaults may write
        // `"window.width": 1440` for an unsigned setting. Convert them to the policy's kind first.
        ConfigurationLayer copied;
        copied.scopeLevel = layer.scopeLevel;
        copied.sourceIdentifier = layer.sourceIdentifier;
        copied.entries = layer.entries.dup;
        foreach (ref entry; copied.entries)
        {
            const(ConfigurationSettingPolicy)* policy = entry.identifier in policies;
            if (policy is null)
            {
                rejection = "setting '" ~ entry.identifier ~ "' is unknown";
                return ManifestStatus.unknownSetting;
            }
            entry.value = coerceToPolicyKind(*policy, entry.value);
            ManifestStatus status = checkOverrideAllowed(*policy,
                layer.scopeLevel, entry.value, activeEnvironment, onlineSession);
            if (status != ManifestStatus.success)
            {
                rejection = describeRejection(*policy, status, layer.scopeLevel);
                return status;
            }
        }

        uint key = cast(uint) layer.scopeLevel;
        ConfigurationLayer[] existing = (key in scopedLayers) !is null
            ? scopedLayers[key] : null;
        bool replaced = false;
        string[] changed;
        if (copied.sourceIdentifier.length != 0)
        {
            foreach (ref slot; existing)
            {
                if (slot.sourceIdentifier == copied.sourceIdentifier)
                {
                    import std.algorithm.searching : any;
                    foreach (ref entry; slot.entries)
                    {
                        if (!copied.entries.any!(current => current.identifier == entry.identifier))
                            changed ~= entry.identifier;
                    }
                    slot = copied;
                    replaced = true;
                    break;
                }
            }
        }
        if (!replaced)
        {
            existing ~= copied;
        }
        scopedLayers[key] = existing;

        bool restartNeeded, recreateNeeded;
        foreach (ref entry; copied.entries)
            changed ~= entry.identifier;
        foreach (identifier; changed)
            trackLifecycleFlags(identifier, restartNeeded, recreateNeeded);
        if (changed.length != 0)
            notifyChanged(changed, restartNeeded, recreateNeeded);
        return ManifestStatus.success;
    }

    void clearScope(ConfigurationScope scopeLevel)
    {
        string[] changed;
        if (scopeLevel == ConfigurationScope.runtimeState)
        {
            foreach (k; runtimeOverrides.byKey)
                changed ~= k;
            runtimeOverrides.clear();
        }
        else
        {
            foreach (entry; scopeEntries(scopeLevel))
                changed ~= entry.identifier;
            scopedLayers.remove(cast(uint) scopeLevel);
        }
        if (changed.length != 0)
            notifyChanged(changed, false, false);
    }

    ManifestStatus setRuntimeValue(string identifier, PropertyValue value,
        ModuleExecutionEnvironment activeEnvironment = ModuleExecutionEnvironment.headless,
        bool onlineSession = false)
    {
        const(ConfigurationSettingPolicy)* policy = identifier in policies;
        if (policy is null)
        {
            return ManifestStatus.unknownSetting;
        }
        ManifestStatus status = checkOverrideAllowed(*policy,
            ConfigurationScope.runtimeState, value, activeEnvironment, onlineSession);
        if (status != ManifestStatus.success)
        {
            return status;
        }
        rememberDeferredValue(identifier);
        runtimeOverrides[identifier] = value;
        bool restartNeeded, recreateNeeded;
        trackLifecycleFlags(identifier, restartNeeded, recreateNeeded);
        notifyChanged([identifier], restartNeeded, recreateNeeded);
        return ManifestStatus.success;
    }

    /// Immediately updates one user preference, notifies runtime listeners, and persists if a store is attached.
    SettingsApplyResult setUserPreference(string identifier, PropertyValue value,
        ModuleExecutionEnvironment activeEnvironment = ModuleExecutionEnvironment.headless,
        bool onlineSession = false, bool persist = true)
    {
        if (identifier == settingGraphicsQualityPreset && value.kind == PropertyValueKind.string)
        {
            auto preset = value.stringValue in registeredPresets;
            if (preset !is null && preset.category == "graphics")
                return applyPreset(value.stringValue, activeEnvironment, false, onlineSession, persist);
        }
        SettingsApplyResult result;
        const(ConfigurationSettingPolicy)* policy = identifier in policies;
        if (policy is null)
        {
            result.status = ManifestStatus.unknownSetting;
            result.failedSetting = identifier;
            return result;
        }
        ManifestStatus status = checkOverrideAllowed(*policy,
            ConfigurationScope.userPreferences, value, activeEnvironment, onlineSession);
        if (status != ManifestStatus.success)
        {
            result.status = status;
            result.failedSetting = identifier;
            return result;
        }
        rememberDeferredValue(identifier);
        upsertUserPreferenceEntry(identifier, value);
        runtimeOverrides.remove(identifier);
        removePendingEntry(identifier);
        trackLifecycleFlags(identifier, result.requiresRestart, result.requiresResourceRecreation);
        result.appliedSettings = [identifier];
        notifyChanged(result.appliedSettings, result.requiresRestart, result.requiresResourceRecreation);
        if (persist)
            persistIfAttached(result);
        return result;
    }

    /// Stages a user preference change without applying it until `applyPendingChanges()` is called.
    ManifestStatus stageUserPreference(string identifier, PropertyValue value,
        ModuleExecutionEnvironment activeEnvironment = ModuleExecutionEnvironment.headless,
        bool onlineSession = false)
    {
        if (identifier == settingGraphicsQualityPreset && value.kind == PropertyValueKind.string)
        {
            auto preset = value.stringValue in registeredPresets;
            if (preset !is null && preset.category == "graphics")
                return applyPreset(value.stringValue, activeEnvironment, true, onlineSession).status;
        }
        const(ConfigurationSettingPolicy)* policy = identifier in policies;
        if (policy is null)
            return ManifestStatus.unknownSetting;
        ManifestStatus status = checkOverrideAllowed(*policy,
            ConfigurationScope.userPreferences, value, activeEnvironment, onlineSession);
        if (status != ManifestStatus.success)
            return status;
        setPendingEntry(identifier, value);
        return ManifestStatus.success;
    }

    private void setPendingEntry(string identifier, PropertyValue value)
    {
        if ((identifier in pendingUserChanges) is null)
            pendingChangeOrder ~= identifier;
        pendingUserChanges[identifier] = value;
    }

    bool hasPendingChanges() const
    {
        return pendingChangeOrder.length != 0;
    }

    string[] pendingChangeIdentifiers() const
    {
        return pendingChangeOrder.dup;
    }

    /// Discards all staged user preference edits without modifying live settings.
    void cancelPendingChanges()
    {
        pendingUserChanges.clear();
        pendingChangeOrder = null;
    }

    /// Validates and applies all staged user preference changes atomically, notifies listeners,
    /// and persists via the attached `UserPreferenceStore` if configured.
    SettingsApplyResult applyPendingChanges(
        ModuleExecutionEnvironment activeEnvironment = ModuleExecutionEnvironment.headless,
        bool onlineSession = false, bool persist = true)
    {
        SettingsApplyResult result;
        if (pendingChangeOrder.length == 0)
            return result;

        // Validate every staged entry first.
        foreach (id; pendingChangeOrder)
        {
            auto val = id in pendingUserChanges;
            if (val is null) continue;
            const(ConfigurationSettingPolicy)* policy = id in policies;
            if (policy is null)
            {
                result.status = ManifestStatus.unknownSetting;
                result.failedSetting = id;
                return result;
            }
            ManifestStatus st = checkOverrideAllowed(*policy,
                ConfigurationScope.userPreferences, *val, activeEnvironment, onlineSession);
            if (st != ManifestStatus.success)
            {
                result.status = st;
                result.failedSetting = id;
                return result;
            }
        }

        string[] changed;
        foreach (id; pendingChangeOrder)
        {
            auto val = id in pendingUserChanges;
            if (val is null) continue;
            rememberDeferredValue(id);
            upsertUserPreferenceEntry(id, *val);
            runtimeOverrides.remove(id);
            changed ~= id;
            trackLifecycleFlags(id, result.requiresRestart, result.requiresResourceRecreation);
        }
        pendingUserChanges.clear();
        pendingChangeOrder = null;
        result.appliedSettings = changed;
        notifyChanged(changed, result.requiresRestart, result.requiresResourceRecreation);
        if (persist)
            persistIfAttached(result);
        return result;
    }

    /// Restores one setting to its non-user default by clearing user preference and runtime overrides.
    SettingsApplyResult restoreDefault(string identifier, bool persist = true)
    {
        SettingsApplyResult result;
        if ((identifier in policies) is null)
        {
            result.status = ManifestStatus.unknownSetting;
            result.failedSetting = identifier;
            return result;
        }
        auto userValue = scopeEntries(ConfigurationScope.userPreferences);
        import std.algorithm.searching : any;
        if ((identifier in runtimeOverrides) !is null ||
            userValue.any!(entry => entry.identifier == identifier))
            rememberDeferredValue(identifier);
        bool removed = removeUserPreferenceEntry(identifier);
        if ((identifier in runtimeOverrides) !is null)
        {
            runtimeOverrides.remove(identifier);
            removed = true;
        }
        removePendingEntry(identifier);
        if (removed)
        {
            trackLifecycleFlags(identifier, result.requiresRestart, result.requiresResourceRecreation);
            result.appliedSettings = [identifier];
            notifyChanged(result.appliedSettings, result.requiresRestart, result.requiresResourceRecreation);
            if (persist)
                persistIfAttached(result);
        }
        return result;
    }

    /// Restores defaults for all settings in `categoryFilter` (or all settings if empty).
    SettingsApplyResult restoreDefaults(string categoryFilter = "", bool persist = true)
    {
        SettingsApplyResult result;
        string[] targetIds = settingIdentifiers(categoryFilter);
        string[] changed;
        auto userValues = scopeEntries(ConfigurationScope.userPreferences);
        import std.algorithm.searching : any;
        foreach (id; targetIds)
        {
            if ((id in runtimeOverrides) !is null || userValues.any!(entry => entry.identifier == id))
                rememberDeferredValue(id);
            bool removed = removeUserPreferenceEntry(id);
            if ((id in runtimeOverrides) !is null)
            {
                runtimeOverrides.remove(id);
                removed = true;
            }
            removePendingEntry(id);
            if (removed)
            {
                changed ~= id;
                trackLifecycleFlags(id, result.requiresRestart, result.requiresResourceRecreation);
            }
        }
        result.appliedSettings = changed;
        if (changed.length != 0)
        {
            notifyChanged(changed, result.requiresRestart, result.requiresResourceRecreation);
            if (persist)
                persistIfAttached(result);
        }
        return result;
    }

    /// Records the effective runtime value reported by a capability provider (e.g. actual
    /// presentation mode, window dimensions, or clamped gain) without altering the requested value.
    void setEffectiveValue(string identifier, PropertyValue value)
    {
        if (identifier.length == 0)
            return;
        if (auto previous = identifier in effectiveValues)
        {
            if (*previous == value)
                return;
        }
        effectiveValues[identifier] = value;
        if (!notifyingProviders)
            emitChange([identifier], false, false);
    }

    void clearEffectiveValue(string identifier)
    {
        effectiveValues.remove(identifier);
    }

    /// Returns the effective value reported by the runtime provider, or falls back to the
    /// requested resolved value when no separate effective value was recorded.
    bool effectiveValue(string identifier, out PropertyValue value) const
    {
        if (auto eff = identifier in effectiveValues)
        {
            value = *eff;
            return value.kind != PropertyValueKind.unsupported;
        }
        return get(identifier, value);
    }

    /// Clears pending restart / resource-recreation markers once a provider applies them.
    void clearPendingResourceRecreation(string identifier)
    {
        pendingRecreationSet.remove(identifier);
    }

    bool requiresRestart(string identifier = "") const
    {
        if (identifier.length != 0)
            return (identifier in pendingRestartSet) !is null;
        return pendingRestartSet.length != 0;
    }

    bool requiresResourceRecreation(string identifier = "") const
    {
        if (identifier.length != 0)
            return (identifier in pendingRecreationSet) !is null;
        return pendingRecreationSet.length != 0;
    }

    /// Returns combined requested, effective, staged, and lifecycle state for one setting.
    bool settingState(string identifier, out SettingRuntimeState state) const
    {
        const(ConfigurationSettingPolicy)* policy = identifier in policies;
        if (policy is null)
            return false;
        state.identifier = identifier;
        if (!resolve(identifier, state.requested, state.winningScope))
            state.requested.kind = PropertyValueKind.unsupported;
        if (auto eff = identifier in effectiveValues)
        {
            state.effective = *eff;
            state.hasEffectiveOverride = true;
        }
        else
        {
            state.effective = state.requested;
            state.hasEffectiveOverride = false;
        }
        if (auto pending = identifier in pendingUserChanges)
        {
            state.hasPendingChange = true;
            state.pendingValue = *pending;
        }
        state.requiresRestart = policy.requiresRestart;
        state.requiresResourceRecreation = policy.requiresResourceRecreation;
        state.pendingRestart = (identifier in pendingRestartSet) !is null;
        state.pendingResourceRecreation = (identifier in pendingRecreationSet) !is null;
        return true;
    }

    bool resolve(string identifier, out PropertyValue resolved,
        out ConfigurationScope winningScope) const
    {
        const(ConfigurationSettingPolicy)* policy = identifier in policies;
        if (policy is null)
        {
            resolved = PropertyValue.init;
            winningScope = ConfigurationScope.engineDefaults;
            return false;
        }

        bool found = false;
        if (auto eng = identifier in engineDefaultValues)
        {
            resolved = *eng;
            winningScope = ConfigurationScope.engineDefaults;
            found = true;
        }
        if (policy.hasDefault && !policy.confidential)
        {
            resolved = policy.defaultValue;
            winningScope = ConfigurationScope.gameDeveloper;
            found = true;
        }

        static immutable ConfigurationScope[6] orderedScopes = [
            ConfigurationScope.engineDefaults,
            ConfigurationScope.gameDeveloper,
            ConfigurationScope.officialContent,
            ConfigurationScope.modification,
            ConfigurationScope.userPreferences,
            ConfigurationScope.deployment,
        ];

        foreach (scopeLevel; orderedScopes)
        {
            if (auto layers = (cast(uint) scopeLevel) in scopedLayers)
            {
                foreach (ref const layer; *layers)
                {
                    foreach (ref const entry; layer.entries)
                    {
                        if (entry.identifier == identifier)
                        {
                            resolved = entry.value;
                            winningScope = scopeLevel;
                            found = true;
                        }
                    }
                }
            }
        }

        if (auto rt = identifier in runtimeOverrides)
        {
            resolved = *rt;
            winningScope = ConfigurationScope.runtimeState;
            found = true;
        }

        return found;
    }

    bool get(string identifier, out PropertyValue resolved) const
    {
        ConfigurationScope ignored;
        return resolve(identifier, resolved, ignored);
    }

    bool lookupPolicy(string identifier, out ConfigurationSettingPolicy result) const
    {
        const(ConfigurationSettingPolicy)* found = identifier in policies;
        if (found is null)
        {
            result = ConfigurationSettingPolicy.init;
            return false;
        }
        result = ConfigurationSettingPolicy(
            found.identifier,
            found.displayName,
            found.description,
            found.valueKind,
            found.hasDefault,
            found.defaultValue,
            found.hasMinimum,
            found.minimum,
            found.hasMaximum,
            found.maximum,
            found.confidential,
            found.overridableScopes.dup,
            found.allowedEnvironments.dup,
            found.circumstance,
            found.category,
            found.allowedValues.dup,
            found.requiresRestart,
            found.requiresResourceRecreation,
        );
        return true;
    }

    ConfigurationEntry[] scopeEntries(ConfigurationScope scopeLevel) const
    {
        ConfigurationEntry[] result;
        if (auto layers = (cast(uint) scopeLevel) in scopedLayers)
        {
            foreach (ref const layer; *layers)
            {
                foreach (ref const entry; layer.entries)
                {
                    bool updated = false;
                    foreach (ref existing; result)
                    {
                        if (existing.identifier == entry.identifier)
                        {
                            existing.value = entry.value;
                            updated = true;
                            break;
                        }
                    }
                    if (!updated)
                    {
                        result ~= entry;
                    }
                }
            }
        }
        return result;
    }

    // --- Internal helpers ---

    private void upsertUserPreferenceEntry(string identifier, PropertyValue value)
    {
        uint key = cast(uint) ConfigurationScope.userPreferences;
        ConfigurationLayer[] layers = (key in scopedLayers) !is null ? scopedLayers[key] : null;
        size_t targetIdx = size_t.max;
        foreach (idx, ref layer; layers)
        {
            if (layer.sourceIdentifier == prefSourceIdentifier)
            {
                targetIdx = idx;
                break;
            }
        }
        if (targetIdx == size_t.max)
        {
            ConfigurationLayer created;
            created.scopeLevel = ConfigurationScope.userPreferences;
            created.sourceIdentifier = prefSourceIdentifier;
            created.entries = [ConfigurationEntry(identifier, value)];
            layers ~= created;
            scopedLayers[key] = layers;
            return;
        }
        bool updated = false;
        foreach (ref entry; layers[targetIdx].entries)
        {
            if (entry.identifier == identifier)
            {
                entry.value = value;
                updated = true;
                break;
            }
        }
        if (!updated)
            layers[targetIdx].entries ~= ConfigurationEntry(identifier, value);
        scopedLayers[key] = layers;
    }

    private bool removeUserPreferenceEntry(string identifier)
    {
        uint key = cast(uint) ConfigurationScope.userPreferences;
        auto layers = key in scopedLayers;
        if (layers is null)
            return false;
        bool removed = false;
        foreach (ref layer; *layers)
        {
            ConfigurationEntry[] kept;
            foreach (ref entry; layer.entries)
            {
                if (entry.identifier == identifier)
                    removed = true;
                else
                    kept ~= entry;
            }
            layer.entries = kept;
        }
        return removed;
    }

    private void removePendingEntry(string identifier)
    {
        pendingUserChanges.remove(identifier);
        foreach (idx, id; pendingChangeOrder)
        {
            if (id == identifier)
            {
                pendingChangeOrder = pendingChangeOrder[0 .. idx] ~ pendingChangeOrder[idx + 1 .. $];
                return;
            }
        }
    }

    private void rememberDeferredValue(string identifier)
    {
        auto policy = identifier in policies;
        if (policy is null || (!policy.requiresRestart && !policy.requiresResourceRecreation) ||
            (identifier in effectiveValues) !is null)
            return;
        PropertyValue previous;
        if (!get(identifier, previous))
            previous.kind = PropertyValueKind.unsupported;
        effectiveValues[identifier] = previous;
    }

    private void trackLifecycleFlags(string identifier, ref bool restartNeeded, ref bool recreateNeeded)
    {
        if (auto p = identifier in policies)
        {
            if (p.requiresRestart)
            {
                pendingRestartSet[identifier] = true;
                restartNeeded = true;
            }
            if (p.requiresResourceRecreation)
            {
                pendingRecreationSet[identifier] = true;
                recreateNeeded = true;
            }
        }
    }

    private void persistIfAttached(ref SettingsApplyResult result)
    {
        if (prefStore is null)
            return;
        string err;
        if (saveUserPreferences(err))
        {
            result.persisted = true;
        }
        else
        {
            result.persisted = false;
            result.persistenceError = err;
        }
    }

    private void notifyChanged(const string[] changed, bool restartNeeded, bool recreateNeeded)
    {
        bool nested = notifyingProviders;
        notifyingProviders = true;
        scope (exit) notifyingProviders = nested;
        auto snapshot = listeners.dup;
        foreach (ref item; snapshot)
        {
            if (item.callback !is null)
                item.callback(changed);
        }
        emitChange(changed, restartNeeded, recreateNeeded);
    }

    private void emitChange(const string[] changed, bool restartNeeded, bool recreateNeeded)
    {
        ++changeRevision;
        if (eventEmitter !is null)
        {
            ConfigurationChangedEvent ev;
            ev.revision = changeRevision;
            ev.changedCount = cast(uint) changed.length;
            ev.requiresRestart = restartNeeded;
            ev.requiresResourceRecreation = recreateNeeded;
            if (changed.length != 0)
            {
                size_t n = changed[0].length < 127 ? changed[0].length : 127;
                ev.firstSetting[0 .. n] = changed[0][0 .. n];
            }
            eventEmitter(ev);
        }
    }
}
