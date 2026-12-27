// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.manifest;

import bluelava.core.domain : DomainConfig, DomainStepMode, validateDomainConfig;
import bluelava.core.entity_control : EntityDeparturePolicy;
import bluelava.core.participant : DuplicateLoginPolicy;
import bluelava.core.module_descriptors : BlueLavaEngineVersion,
    ModuleDependency, ModuleEngineCompatibility, ModuleExecutionEnvironment,
    ModuleVersion;
import bluelava.core.persistence_model : PersistenceManifestConfig,
    validatePersistenceManifestConfig;
import bluelava.core.resource : ResourceOverridePolicy;
import bluelava.core.trust : ExecutableKind;
import bluelava.core.types : PropertyValue, PropertyValueKind, validIdentifier;
import std.math : isInfinity, isNaN;

public alias ContentOverridePolicy = ResourceOverridePolicy;

/// Kind of content package described by a unified Blue Lava manifest.
enum ContentPackageKind : uint
{
    game = 0,
    expansion = 1,
    mod = 2,
}

/// Package-level dependency with optional semantic version bounds.
struct PackageDependency
{
    string identifier;
    ModuleVersion minimum;
    ModuleVersion maximum;
    bool required = true;
}

/// Declared conflict between two content packages.
struct PackageConflict
{
    string identifier;
    string reason;
}

/// Integrity and signature metadata carried by a content package manifest.
struct PackageSignatureMetadata
{
    string algorithm = "ed25519";
    string keyIdentifier;
    string manifestPointer = "@integrity:manifest";
    bool required = false;

    bool isDefault() const
    {
        return (algorithm.length == 0 || algorithm == "ed25519") &&
            keyIdentifier.length == 0 &&
            (manifestPointer.length == 0 || manifestPointer == "@integrity:manifest") &&
            !required;
    }
}

/// Configuration ownership layers ordered from lowest to highest precedence.
enum ConfigurationScope : uint
{
    engineDefaults = 0,
    gameDeveloper = 1,
    officialContent = 2,
    modification = 3,
    userPreferences = 4,
    deployment = 5,
    runtimeState = 6,
}

/// Conditional override constraint declared by a game setting policy.
enum ConfigurationCircumstance : uint
{
    any = 0,
    offlineOnly = 1,
    onlineOnly = 2,
    developmentOnly = 3,
}

/// Status codes for manifest validation and configuration resolution.
enum ManifestStatus
{
    success,
    invalidIdentifier,
    invalidMetadata,
    incompatibleEngineVersion,
    unsupportedExecutionEnvironment,
    invalidModuleRequirement,
    invalidDomainDeclaration,
    duplicateSettingPolicy,
    invalidSettingPolicy,
    unknownSetting,
    unauthorizedOverride,
    confidentialSettingViolation,
    circumstanceViolation,
    invalidSettingValue,
    invalidStartupInstance,
    startupInstantiationFailed,
    invalidInputDefinition,
    invalidStartupInterface,
    invalidPersistenceConfig,
    invalidStartupCutscene,
    invalidPackageMetadata,
    invalidPackageDependency,
    invalidPackageConflict,
    invalidSessionConfig,
    invalidMultiplayerConfig,
    invalidCommandBinding,
}

/// Authoritative schema and override policy for one configuration setting.
struct ConfigurationSettingPolicy
{
    string identifier;
    string displayName;
    string description;
    PropertyValueKind valueKind = PropertyValueKind.string;
    bool hasDefault = true;
    PropertyValue defaultValue;
    bool hasMinimum;
    double minimum;
    bool hasMaximum;
    double maximum;
    bool confidential;
    ConfigurationScope[] overridableScopes;
    ModuleExecutionEnvironment[] allowedEnvironments;
    ConfigurationCircumstance circumstance = ConfigurationCircumstance.any;
    /// Optional logical category (e.g. "window", "graphics", "audio", "ui", "accessibility").
    string category;
    /// Optional list of allowed string values when `valueKind == PropertyValueKind.string`.
    string[] allowedValues;
    /// True if changing this setting takes full effect only after restarting the application.
    bool requiresRestart;
    /// True if changing this setting requires recreating runtime resources (e.g. shadow atlas).
    bool requiresResourceRecreation;
}

/// Game-defined preset mapping one named preset identifier to a bundle of setting values
/// (such as graphics quality tiers).
struct SettingsPresetDefinition
{
    string identifier;
    string displayName;
    string category = "graphics";
    ConfigurationEntry[] entries;
}

/// One typed key-value assignment inside a configuration layer.
struct ConfigurationEntry
{
    string identifier;
    PropertyValue value;
}

/// Independently owned configuration layer for a single ConfigurationScope.
struct ConfigurationLayer
{
    ConfigurationScope scopeLevel = ConfigurationScope.gameDeveloper;
    string sourceIdentifier;
    ConfigurationEntry[] entries;
}

/// Prefab instantiated into a startup domain when the manifest is applied.
struct StartupPrefabInstance
{
    string domainIdentifier;
    string prefabIdentifier;
}

/// Declarative UI interface instantiated at startup when a UI capability is active.
struct StartupUiInterface
{
    string interfaceIdentifier;
    string domainIdentifier;
    string instanceIdentifier;
    bool visible = true;
    bool enabled = true;
}

struct StartupCutscene
{
    string resource;
    string domain;
    bool allowGameplay;
}

/// Declarative game session layout and policies shared across Core, Player, and scripts.
struct SessionManifestConfig
{
    /// Startup domain identifiers representing persistent menu/shell environments kept alive
    /// across gameplay sessions and while gameplay is paused.
    string[] menuDomains;
    /// Startup domain identifiers owned by a gameplay session (recreated on new game, restored on
    /// load, paused/resumed together, and destroyed when ending a session or returning to menu).
    string[] gameplayDomains;
    /// Persistence scope identifiers belonging to the gameplay session.
    string[] sessionPersistenceScopes;
    /// Default persistence scope used when callers omit an explicit scope identifier.
    string defaultSaveScope;
    /// Optional save categories eligible when continuing the most recent saved game.
    /// Empty means all complete saves are eligible.
    string[] continueCategories;
    /// When true (and menuDomains is non-empty), Player enters the main menu instead of starting
    /// gameplay domains immediately at startup.
    bool startInMainMenu = false;
    /// When true, ending a session or returning to the main menu saves before teardown unless
    /// overridden by call options.
    bool autoSaveOnSessionEnd = false;
    /// When true, pausing gameplay runs lifecyclePause persistence triggers.
    bool autoSaveOnPause = false;
    /// Controls whether authorized scripts (`scripting.api.session`) may drive session operations.
    bool allowScriptSessionControl = true;

    bool isEmpty() const
    {
        return menuDomains.length == 0 &&
            gameplayDomains.length == 0 &&
            sessionPersistenceScopes.length == 0 &&
            defaultSaveScope.length == 0 &&
            continueCategories.length == 0 &&
            !startInMainMenu &&
            !autoSaveOnSessionEnd &&
            !autoSaveOnPause &&
            allowScriptSessionControl;
    }
}

/// Multiplayer participant policies declared by the game.
struct MultiplayerManifestConfig
{
    /// How long a remote participant whose connection was lost keeps its record, memberships and
    /// entity control while it may reconnect as the same principal. Zero disables reconnection.
    ulong reconnectionGraceNanoseconds = 0;
    /// What happens when a principal that is already joined logs in again.
    DuplicateLoginPolicy duplicateLogin = DuplicateLoginPolicy.replaceExisting;
    /// What happens to a participant's entities when it leaves a domain for good, including when
    /// its reconnection grace period ends.
    EntityDeparturePolicy entityDeparture = EntityDeparturePolicy.release;
    /// The Player may connect to a remote authority (a dedicated Server or another Player) instead
    /// of running the game itself.
    bool allowRemoteAuthority;
    /// A Player running the game itself may also serve it to remote participants.
    bool allowListenServer;
    /// Domains whose state the authority decides and replicates to remote participants, who are
    /// admitted to them when they join. Empty means the session's gameplay domains, or, without
    /// those, the startup domains that are not menu domains. Menu domains are never replicated.
    string[] replicatedDomains;

    bool isEmpty() const
    {
        return reconnectionGraceNanoseconds == 0 &&
            duplicateLogin == DuplicateLoginPolicy.replaceExisting &&
            entityDeparture == EntityDeparturePolicy.release &&
            !allowRemoteAuthority && !allowListenServer && replicatedDomains.length == 0;
    }
}

/// When an input action submits its bound command.
enum CommandBindingTrigger : uint
{
    /// The action becomes active.
    pressed = 0,
    /// The action stops being active.
    released = 1,
    /// The action's value changes, for scalar and two-axis actions.
    changed = 2,
}

/// Which entity a bound command targets.
enum CommandBindingTarget : uint
{
    /// The command names no entity.
    none = 0,
    /// The first entity of the domain that the local participant controls.
    controlledEntity = 1,
}

/// Turns an input action into a registered gameplay command (`CommandProcessor`). The same binding
/// submits through the local authority or a remote one, so gameplay is defined once.
struct CommandInputBinding
{
    string action;
    string domain;
    string command;
    CommandBindingTrigger trigger = CommandBindingTrigger.pressed;
    CommandBindingTarget target = CommandBindingTarget.none;
    /// Payload property that receives the action's value: a boolean for digital actions, a number
    /// for scalar actions and a two-element array for two-axis actions. Empty sends no payload.
    string valueProperty;
}

/// Domains replicated to remote participants (`MultiplayerManifestConfig.replicatedDomains`).
string[] effectiveReplicatedDomains(const GameManifest manifest)
{
    import std.algorithm.searching : canFind;
    if (manifest.multiplayer.replicatedDomains.length != 0)
    {
        return manifest.multiplayer.replicatedDomains.dup;
    }
    if (manifest.session.gameplayDomains.length != 0)
    {
        return manifest.session.gameplayDomains.dup;
    }
    string[] result;
    foreach (ref config; manifest.startupDomains)
    {
        if (!manifest.session.menuDomains.canFind(config.identifier))
        {
            result ~= config.identifier;
        }
    }
    return result;
}

/// Declarative game or simulation manifest independent of storage transport.
struct GameManifest
{
    string identifier;
    string title;
    /// Resource identifier of the game's window and application icon. Empty uses Blue Lava's icon.
    string icon;
    string description;
    string author;
    string license;
    ModuleVersion gameVersion;
    ModuleEngineCompatibility engineCompatibility;
    ModuleExecutionEnvironment[] supportedEnvironments;
    string[] requiredModules;
    string[] optionalModules;
    ModuleDependency[] dependencyRequirements;
    string[] requiredCapabilities;
    string[] optionalCapabilities;
    DomainConfig[] startupDomains;
    StartupPrefabInstance[] startupInstances;
    ConfigurationSettingPolicy[] settings;
    SettingsPresetDefinition[] settingPresets;
    /// Opens a per-user settings store when the Player launches without a user-config override.
    bool persistUserPreferences;
    string[] scripts;
    string[] inputDefinitions;
    CommandInputBinding[] commandBindings;
    StartupUiInterface[] startupInterfaces;
    StartupCutscene startupCutscene;
    PersistenceManifestConfig persistence;
    SessionManifestConfig session;
    MultiplayerManifestConfig multiplayer;

    // Unified content package metadata (base game, official expansion, or community mod).
    ContentPackageKind packageKind = ContentPackageKind.game;
    string targetGameIdentifier;
    ModuleEngineCompatibility compatibleGameVersions;
    string publisher;
    PackageDependency[] packageDependencies;
    PackageConflict[] conflictingPackages;
    string[] resourceContributions;
    ContentOverridePolicy overridePolicy;
    ExecutableKind[] requestedAuthorizations;
    PackageSignatureMetadata signatureMetadata;
    bool autoActivate = true;

    /// Blue Lava version that cooked this package. Cooking writes it, and a source manifest cannot set it.
    /// Zero for packages cooked before Blue Lava recorded it.
    ModuleVersion builtWith;
    /// Blue Lava version that put this package in an installer or archive. Packaging writes it.
    /// Zero for packages that were never packaged.
    ModuleVersion packagedWith;
}

public bool isDistributableScope(ConfigurationScope scopeLevel)
{
    return scopeLevel == ConfigurationScope.gameDeveloper ||
        scopeLevel == ConfigurationScope.officialContent ||
        scopeLevel == ConfigurationScope.modification;
}

public bool environmentMatchesList(const ModuleExecutionEnvironment[] allowed,
    ModuleExecutionEnvironment actual)
{
    if (allowed.length == 0)
    {
        return true;
    }
    foreach (candidate; allowed)
    {
        if (candidate == actual ||
            candidate == ModuleExecutionEnvironment.sharedEnvironment)
        {
            return true;
        }
    }
    return false;
}

private bool containsStringItem(const string[] list, string target)
{
    foreach (item; list)
    {
        if (item == target)
        {
            return true;
        }
    }
    return false;
}

public bool validateSettingValue(const ConfigurationSettingPolicy policy,
    const PropertyValue value)
{
    if (policy.valueKind == PropertyValueKind.unsupported ||
        value.kind != policy.valueKind)
    {
        return false;
    }
    if (value.kind == PropertyValueKind.floatingPoint &&
        (isNaN(value.floatingValue) || isInfinity(value.floatingValue)))
    {
        return false;
    }
    if (value.kind == PropertyValueKind.string && policy.allowedValues.length != 0 &&
        !containsStringItem(policy.allowedValues, value.stringValue))
    {
        return false;
    }

    if (policy.hasMinimum || policy.hasMaximum)
    {
        double numeric = 0.0;
        if (value.kind == PropertyValueKind.floatingPoint)
        {
            numeric = value.floatingValue;
        }
        else if (value.kind == PropertyValueKind.signedInteger)
        {
            numeric = cast(double) value.signedValue;
        }
        else if (value.kind == PropertyValueKind.unsignedInteger)
        {
            numeric = cast(double) value.unsignedValue;
        }
        else
        {
            return false;
        }

        if (policy.hasMinimum && numeric < policy.minimum)
        {
            return false;
        }
        if (policy.hasMaximum && numeric > policy.maximum)
        {
            return false;
        }
    }
    return true;
}

public ManifestStatus validateGameManifest(const GameManifest manifest,
    ModuleVersion engineVersion = ModuleVersion(BlueLavaEngineVersion.major,
        BlueLavaEngineVersion.minor, BlueLavaEngineVersion.patch))
{
    if (!validIdentifier(manifest.identifier))
    {
        return ManifestStatus.invalidIdentifier;
    }
    if (manifest.title.length == 0 || !manifest.gameVersion.isValid() ||
        manifest.supportedEnvironments.length == 0)
    {
        return ManifestStatus.invalidMetadata;
    }
    if (!manifest.engineCompatibility.accepts(engineVersion))
    {
        return ManifestStatus.incompatibleEngineVersion;
    }

    foreach (env; manifest.supportedEnvironments)
    {
        if (env < ModuleExecutionEnvironment.client ||
            env > ModuleExecutionEnvironment.sharedEnvironment)
        {
            return ManifestStatus.unsupportedExecutionEnvironment;
        }
    }

    foreach (modId; manifest.requiredModules)
    {
        if (!validIdentifier(modId) ||
            containsStringItem(manifest.optionalModules, modId))
        {
            return ManifestStatus.invalidModuleRequirement;
        }
    }
    foreach (modId; manifest.optionalModules)
    {
        if (!validIdentifier(modId))
        {
            return ManifestStatus.invalidModuleRequirement;
        }
    }
    foreach (dep; manifest.dependencyRequirements)
    {
        if (!validIdentifier(dep.identifier) && dep.capability.length == 0)
        {
            return ManifestStatus.invalidModuleRequirement;
        }
        if (dep.minimum.isValid() && dep.maximum.isValid() &&
            dep.maximum.isLessThan(dep.minimum))
        {
            return ManifestStatus.invalidModuleRequirement;
        }
    }
    foreach (cap; manifest.requiredCapabilities)
    {
        if (cap.length == 0 ||
            containsStringItem(manifest.optionalCapabilities, cap))
        {
            return ManifestStatus.invalidModuleRequirement;
        }
    }
    foreach (cap; manifest.optionalCapabilities)
    {
        if (cap.length == 0)
        {
            return ManifestStatus.invalidModuleRequirement;
        }
    }

    bool[string] seenDomains;
    foreach (dom; manifest.startupDomains)
    {
        if (!validateDomainConfig(dom) || (dom.identifier in seenDomains) !is null)
        {
            return ManifestStatus.invalidDomainDeclaration;
        }
        seenDomains[dom.identifier] = true;
    }

    foreach (instance; manifest.startupInstances)
    {
        if (!validIdentifier(instance.prefabIdentifier) ||
            (instance.domainIdentifier in seenDomains) is null)
        {
            return ManifestStatus.invalidStartupInstance;
        }
    }

    if ((manifest.startupCutscene.resource.length == 0 &&
        (manifest.startupCutscene.domain.length != 0 || manifest.startupCutscene.allowGameplay)) ||
        (manifest.startupCutscene.domain.length != 0 && (manifest.startupCutscene.domain in seenDomains) is null))
    {
        return ManifestStatus.invalidStartupCutscene;
    }

    foreach (inputDef; manifest.inputDefinitions)
    {
        if (inputDef.length == 0)
        {
            return ManifestStatus.invalidInputDefinition;
        }
    }

    bool[string] seenUiInstances;
    foreach (uiDef; manifest.startupInterfaces)
    {
        if (uiDef.interfaceIdentifier.length == 0)
        {
            return ManifestStatus.invalidStartupInterface;
        }
        if (uiDef.domainIdentifier.length != 0 &&
            (uiDef.domainIdentifier in seenDomains) is null)
        {
            return ManifestStatus.invalidStartupInterface;
        }
        if (uiDef.instanceIdentifier.length != 0)
        {
            if ((uiDef.instanceIdentifier in seenUiInstances) !is null)
            {
                return ManifestStatus.invalidStartupInterface;
            }
            seenUiInstances[uiDef.instanceIdentifier] = true;
        }
    }

    bool[string] seenSettings;
    foreach (setting; manifest.settings)
    {
        if (!validIdentifier(setting.identifier) ||
            setting.valueKind == PropertyValueKind.unsupported)
        {
            return ManifestStatus.invalidSettingPolicy;
        }
        if ((setting.identifier in seenSettings) !is null)
        {
            return ManifestStatus.duplicateSettingPolicy;
        }
        if (setting.hasMinimum && setting.hasMaximum &&
            setting.maximum < setting.minimum)
        {
            return ManifestStatus.invalidSettingPolicy;
        }
        if (setting.confidential)
        {
            if (setting.hasDefault &&
                setting.valueKind == PropertyValueKind.string &&
                setting.defaultValue.stringValue.length != 0)
            {
                return ManifestStatus.confidentialSettingViolation;
            }
            foreach (allowedScope; setting.overridableScopes)
            {
                if (isDistributableScope(allowedScope) ||
                    allowedScope == ConfigurationScope.userPreferences)
                {
                    return ManifestStatus.confidentialSettingViolation;
                }
            }
            foreach (env; setting.allowedEnvironments)
            {
                if (env == ModuleExecutionEnvironment.client)
                {
                    return ManifestStatus.confidentialSettingViolation;
                }
            }
        }
        else if (setting.hasDefault && !validateSettingValue(setting, setting.defaultValue))
        {
            return ManifestStatus.invalidSettingValue;
        }
        seenSettings[setting.identifier] = true;
    }

    if (!manifest.persistence.isEmpty())
    {
        string persistenceErr;
        if (!validatePersistenceManifestConfig(manifest.persistence, persistenceErr))
        {
            return ManifestStatus.invalidPersistenceConfig;
        }
    }

    if (manifest.multiplayer.duplicateLogin > DuplicateLoginPolicy.max ||
        manifest.multiplayer.entityDeparture > EntityDeparturePolicy.max ||
        (manifest.multiplayer.allowListenServer && !manifest.multiplayer.allowRemoteAuthority))
    {
        return ManifestStatus.invalidMultiplayerConfig;
    }
    bool[string] seenReplicated;
    foreach (domainIdentifier; manifest.multiplayer.replicatedDomains)
    {
        import std.algorithm.searching : canFind;
        if (!validIdentifier(domainIdentifier) || (domainIdentifier in seenReplicated) !is null ||
            manifest.session.menuDomains.canFind(domainIdentifier))
        {
            return ManifestStatus.invalidMultiplayerConfig;
        }
        seenReplicated[domainIdentifier] = true;
    }
    foreach (ref binding; manifest.commandBindings)
    {
        if (!validIdentifier(binding.action) || !validIdentifier(binding.domain) ||
            !validIdentifier(binding.command) || binding.trigger > CommandBindingTrigger.max ||
            binding.target > CommandBindingTarget.max ||
            (binding.valueProperty.length != 0 && !validIdentifier(binding.valueProperty)))
        {
            return ManifestStatus.invalidCommandBinding;
        }
    }

    if (!manifest.session.isEmpty())
    {
        bool[string] seenMenuDomains;
        foreach (domId; manifest.session.menuDomains)
        {
            if (!validIdentifier(domId) || (domId in seenMenuDomains) !is null ||
                (domId in seenDomains) is null)
            {
                return ManifestStatus.invalidSessionConfig;
            }
            seenMenuDomains[domId] = true;
        }
        bool[string] seenGameplayDomains;
        foreach (domId; manifest.session.gameplayDomains)
        {
            if (!validIdentifier(domId) || (domId in seenGameplayDomains) !is null ||
                (domId in seenMenuDomains) !is null || (domId in seenDomains) is null)
            {
                return ManifestStatus.invalidSessionConfig;
            }
            seenGameplayDomains[domId] = true;
        }
        bool[string] seenSessionScopes;
        foreach (scopeId; manifest.session.sessionPersistenceScopes)
        {
            if (!validIdentifier(scopeId) || (scopeId in seenSessionScopes) !is null)
            {
                return ManifestStatus.invalidSessionConfig;
            }
            seenSessionScopes[scopeId] = true;
        }
        if (manifest.session.defaultSaveScope.length != 0 &&
            !validIdentifier(manifest.session.defaultSaveScope))
        {
            return ManifestStatus.invalidSessionConfig;
        }
        if (manifest.session.startInMainMenu && manifest.session.menuDomains.length == 0)
        {
            return ManifestStatus.invalidSessionConfig;
        }
    }

    if (manifest.packageKind < ContentPackageKind.game ||
        manifest.packageKind > ContentPackageKind.mod)
    {
        return ManifestStatus.invalidPackageMetadata;
    }
    if (manifest.packageKind != ContentPackageKind.game)
    {
        if (!validIdentifier(manifest.targetGameIdentifier) ||
            manifest.targetGameIdentifier == manifest.identifier)
        {
            return ManifestStatus.invalidPackageMetadata;
        }
        if (manifest.compatibleGameVersions.minimum.isValid() &&
            manifest.compatibleGameVersions.maximum.isValid() &&
            manifest.compatibleGameVersions.maximum.isLessThan(manifest.compatibleGameVersions.minimum))
        {
            return ManifestStatus.invalidPackageMetadata;
        }
    }
    bool[string] seenPackageDeps;
    foreach (dep; manifest.packageDependencies)
    {
        if (!validIdentifier(dep.identifier) || dep.identifier == manifest.identifier ||
            (dep.identifier in seenPackageDeps) !is null)
        {
            return ManifestStatus.invalidPackageDependency;
        }
        if (dep.minimum.isValid() && dep.maximum.isValid() &&
            dep.maximum.isLessThan(dep.minimum))
        {
            return ManifestStatus.invalidPackageDependency;
        }
        seenPackageDeps[dep.identifier] = true;
    }
    bool[string] seenPackageConflicts;
    foreach (conflict; manifest.conflictingPackages)
    {
        if (!validIdentifier(conflict.identifier) || conflict.identifier == manifest.identifier ||
            (conflict.identifier in seenPackageConflicts) !is null ||
            (conflict.identifier in seenPackageDeps) !is null)
        {
            return ManifestStatus.invalidPackageConflict;
        }
        seenPackageConflicts[conflict.identifier] = true;
    }

    return ManifestStatus.success;
}
