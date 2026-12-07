// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.configuration;

public import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.types : PropertyValue, validIdentifier;

/// Per-context configuration coordinator enforcing ownership, policy, and precedence.
final class ConfigurationManager
{
    private GameManifest activeManifest;
    private bool hasActiveManifest;
    private ConfigurationSettingPolicy[string] policies;
    private string[] policyOrder;
    private PropertyValue[string] engineDefaultValues;
    private ConfigurationLayer[][uint] scopedLayers;
    private PropertyValue[string] runtimeOverrides;

    bool hasManifest() const
    {
        return hasActiveManifest;
    }

    const(GameManifest) manifest() const
    {
        return activeManifest;
    }

    ManifestStatus registerEngineDefault(ConfigurationSettingPolicy policy)
    {
        if (!validIdentifier(policy.identifier) || !policy.hasDefault ||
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

    ManifestStatus bindManifest(GameManifest candidate,
        ModuleVersion engineVersion,
        ModuleExecutionEnvironment activeEnvironment)
    {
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
        foreach (setting; candidate.settings)
        {
            if ((setting.identifier in policies) is null)
            {
                policyOrder ~= setting.identifier;
            }
            policies[setting.identifier] = setting;
        }
        return ManifestStatus.success;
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

        foreach (entry; layer.entries)
        {
            const(ConfigurationSettingPolicy)* policy = entry.identifier in policies;
            if (policy is null)
            {
                return ManifestStatus.unknownSetting;
            }
            ManifestStatus status = checkOverrideAllowed(*policy,
                layer.scopeLevel, entry.value, activeEnvironment, onlineSession);
            if (status != ManifestStatus.success)
            {
                return status;
            }
        }

        ConfigurationLayer copied;
        copied.scopeLevel = layer.scopeLevel;
        copied.sourceIdentifier = layer.sourceIdentifier;
        copied.entries = layer.entries.dup;

        uint key = cast(uint) layer.scopeLevel;
        ConfigurationLayer[] existing = (key in scopedLayers) !is null
            ? scopedLayers[key] : null;
        bool replaced = false;
        if (copied.sourceIdentifier.length != 0)
        {
            foreach (ref slot; existing)
            {
                if (slot.sourceIdentifier == copied.sourceIdentifier)
                {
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
        return ManifestStatus.success;
    }

    void clearScope(ConfigurationScope scopeLevel)
    {
        if (scopeLevel == ConfigurationScope.runtimeState)
        {
            runtimeOverrides.clear();
            return;
        }
        scopedLayers.remove(cast(uint) scopeLevel);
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
        runtimeOverrides[identifier] = value;
        return ManifestStatus.success;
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
}
