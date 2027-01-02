// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.manifest_store;

import bluelava.core.content_package : PackageActivationPreferences;
import bluelava.core.content_verification : ContentDigest, SignedContentManifest;
import bluelava.core.domain : DomainConfig, DomainStepMode;
import bluelava.core.scripting : ScriptDefinition, ScriptApiSurface, ScriptEntryPoints,
    ScriptSystemDefinition, validateScriptDefinition;
import bluelava.core.system : SystemExecutionMode, SystemPhase;
import bluelava.core.manifest : CommandBindingTarget, CommandBindingTrigger, CommandInputBinding,
    ConfigurationCircumstance, ConfigurationEntry,
    ConfigurationLayer, ConfigurationScope, ConfigurationSettingPolicy,
    ContentOverridePolicy, ContentPackageKind, GameManifest, PackageConflict,
    PackageDependency, PackageSignatureMetadata, SessionManifestConfig,
    SettingsPresetDefinition, StartupPrefabInstance, StartupUiInterface;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.entity_control : EntityDeparturePolicy;
import bluelava.core.participant : DuplicateLoginPolicy;
import bluelava.core.prefab_model : Prefab, PrefabActivation, PrefabComponentTemplate,
    PrefabEntityTemplate, PrefabPropertyValue, PrefabRelationshipTemplate;
import bluelava.core.shader_model : ShaderBinding, ShaderDefinition, ShaderDrawBuffer, ShaderParameter, ShaderStageProgram,
    ShaderTextureBinding, validateShaderDefinition;
import bluelava.core.module_descriptors : ModuleDependency,
    ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.persistence_model : PersistenceAuthority, PersistenceContentDependencyPolicy,
    PersistenceManifestConfig, PersistenceMigrationOperation, PersistenceMigrationOperationKind,
    PersistenceMissingPolicy, PersistenceOperationMode, PersistencePolicy,
    PersistenceRule, PersistenceSaveMigration, PersistenceScopeDefinition, PersistenceTriggerKind;
import bluelava.core.trust : ExecutableKind, ExecutionAuthorization, TrustTier;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.wardrobe.native.bson;

private string bsonStr(const BsonValue doc, string key, string fallback = "")
{
    BsonValue f;
    return (doc.tryGet(key, f) && f.kind == BsonKind.stringValue) ? f.textValue : fallback;
}

private long bsonInt(const BsonValue doc, string key, long fallback = 0)
{
    BsonValue f;
    return doc.tryGet(key, f) ? f.intValue : fallback;
}

private double bsonFloat(const BsonValue doc, string key, double fallback = 0.0)
{
    BsonValue f;
    return doc.tryGet(key, f) ? f.floatValue : fallback;
}

private bool bsonBool(const BsonValue doc, string key, bool fallback = false)
{
    BsonValue f;
    return doc.tryGet(key, f) ? f.boolValue : fallback;
}

package BsonValue encodeStringList(const string[] items)
{
    BsonValue[] values;
    values.reserve(items.length);
    foreach (item; items)
    {
        values ~= BsonValue.fromString(item);
    }
    return BsonValue.fromArray(values);
}

package string[] decodeStringList(const BsonValue value)
{
    string[] result;
    if (value.kind != BsonKind.array)
    {
        return result;
    }
    foreach (item; value.arrayValues)
    {
        if (item.kind == BsonKind.stringValue)
        {
            result ~= item.textValue;
        }
    }
    return result;
}

package enum packagedWithField = "packagedWith";

package BsonValue encodeVersion(const ModuleVersion ver)
{
    return BsonValue.makeDocument([
        BsonEntry("major", BsonValue.fromInt64(ver.major)),
        BsonEntry("minor", BsonValue.fromInt64(ver.minor)),
        BsonEntry("patch", BsonValue.fromInt64(ver.patch)),
    ]);
}

private ModuleVersion decodeVersion(const BsonValue doc)
{
    return ModuleVersion(
        cast(uint) bsonInt(doc, "major"),
        cast(uint) bsonInt(doc, "minor"),
        cast(uint) bsonInt(doc, "patch"));
}

package BsonValue encodePropertyValue(const PropertyValue prop)
{
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("kind", BsonValue.fromInt32(cast(int) prop.kind)),
    ]);
    final switch (prop.kind)
    {
        case PropertyValueKind.boolean:
            doc.set("value", BsonValue.fromBool(prop.booleanValue));
            break;
        case PropertyValueKind.signedInteger:
            doc.set("value", BsonValue.fromInt64(prop.signedValue));
            break;
        case PropertyValueKind.enumeration:
            doc.set("value", BsonValue.fromInt64(prop.signedValue != 0 || prop.unsignedValue == 0
                ? prop.signedValue : cast(long) prop.unsignedValue));
            break;
        case PropertyValueKind.unsignedInteger:
            doc.set("value", BsonValue.fromInt64(cast(long) prop.unsignedValue));
            break;
        case PropertyValueKind.floatingPoint:
            doc.set("value", BsonValue.fromDouble(prop.floatingValue));
            break;
        case PropertyValueKind.string:
            doc.set("value", BsonValue.fromString(prop.stringValue));
            break;
        case PropertyValueKind.array:
            BsonValue[] items;
            foreach (ref item; prop.arrayValue)
                items ~= encodePropertyValue(item);
            doc.set("value", BsonValue.fromArray(items));
            break;
        case PropertyValueKind.map:
            BsonEntry[] fields;
            foreach (ref item; prop.mapValue)
                fields ~= BsonEntry(item.key, encodePropertyValue(item.value));
            doc.set("value", BsonValue.makeDocument(fields));
            break;
        case PropertyValueKind.bytes:
            doc.set("value", BsonValue.fromBinary(prop.bytesValue));
            break;
        case PropertyValueKind.unsupported:
            doc.set("value", BsonValue.makeNull());
            break;
    }
    return doc;
}

/// Whether a stored property value has a known kind and, at every level, a value of that kind.
package bool checkPropertyValue(const BsonValue doc)
{
    BsonValue kind, value;
    if (doc.kind != BsonKind.document || !doc.tryGet("kind", kind) || !doc.tryGet("value", value) ||
        (kind.kind != BsonKind.int32 && kind.kind != BsonKind.int64) ||
        kind.intValue < PropertyValueKind.min || kind.intValue > PropertyValueKind.max)
    {
        return false;
    }
    final switch (cast(PropertyValueKind) kind.intValue)
    {
    case PropertyValueKind.boolean:
        return value.kind == BsonKind.boolean;
    case PropertyValueKind.signedInteger:
    case PropertyValueKind.unsignedInteger:
    case PropertyValueKind.enumeration:
        return value.kind == BsonKind.int32 || value.kind == BsonKind.int64;
    case PropertyValueKind.floatingPoint:
        return value.kind == BsonKind.floatingPoint;
    case PropertyValueKind.string:
        return value.kind == BsonKind.stringValue;
    case PropertyValueKind.bytes:
        return value.kind == BsonKind.binary;
    case PropertyValueKind.array:
        if (value.kind != BsonKind.array)
        {
            return false;
        }
        foreach (ref item; value.arrayValues)
        {
            if (!checkPropertyValue(item))
            {
                return false;
            }
        }
        return true;
    case PropertyValueKind.map:
        if (value.kind != BsonKind.document)
        {
            return false;
        }
        foreach (ref item; value.entries)
        {
            if (!checkPropertyValue(item.value))
            {
                return false;
            }
        }
        return true;
    case PropertyValueKind.unsupported:
        return true;
    }
}

package PropertyValue decodePropertyValue(const BsonValue doc)
{
    PropertyValue prop;
    BsonValue kindField;
    if (!doc.tryGet("kind", kindField))
    {
        prop.kind = PropertyValueKind.unsupported;
        return prop;
    }
    prop.kind = cast(PropertyValueKind) kindField.intValue;
    BsonValue valField;
    if (!doc.tryGet("value", valField))
    {
        return prop;
    }
    switch (prop.kind)
    {
        case PropertyValueKind.boolean:
            prop.booleanValue = valField.boolValue;
            break;
        case PropertyValueKind.signedInteger:
            prop.signedValue = valField.intValue;
            break;
        case PropertyValueKind.enumeration:
            prop.signedValue = valField.intValue;
            prop.unsignedValue = cast(ulong) valField.intValue;
            break;
        case PropertyValueKind.unsignedInteger:
            prop.unsignedValue = cast(ulong) valField.intValue;
            break;
        case PropertyValueKind.floatingPoint:
            prop.floatingValue = valField.floatValue;
            break;
        case PropertyValueKind.string:
            prop.stringValue = valField.textValue;
            break;
        case PropertyValueKind.array:
            if (valField.kind != BsonKind.array)
            {
                prop.kind = PropertyValueKind.unsupported;
                break;
            }
            PropertyValue[] items;
            foreach (ref item; valField.arrayValues)
                items ~= decodePropertyValue(item);
            prop.arrayValue = cast(immutable) items;
            break;
        case PropertyValueKind.map:
            if (valField.kind != BsonKind.document)
            {
                prop.kind = PropertyValueKind.unsupported;
                break;
            }
            import bluelava.core.types : PropertyMapEntry;
            PropertyMapEntry[] fields;
            foreach (ref item; valField.entries)
                fields ~= PropertyMapEntry(item.key, decodePropertyValue(item.value));
            prop.mapValue = cast(immutable) fields;
            break;
        case PropertyValueKind.bytes:
            if (valField.kind == BsonKind.binary)
                prop.bytesValue = valField.binaryValue;
            else
                prop.kind = PropertyValueKind.unsupported;
            break;
        default:
            break;
    }
    return prop;
}

private BsonValue encodeEnvironments(const ModuleExecutionEnvironment[] envs)
{
    BsonValue[] items;
    foreach (env; envs)
    {
        items ~= BsonValue.fromInt32(cast(int) env);
    }
    return BsonValue.fromArray(items);
}

private ModuleExecutionEnvironment[] decodeEnvironments(const BsonValue arr)
{
    ModuleExecutionEnvironment[] envs;
    if (arr.kind == BsonKind.array)
    {
        foreach (item; arr.arrayValues)
        {
            envs ~= cast(ModuleExecutionEnvironment) item.intValue;
        }
    }
    return envs;
}

private BsonValue encodeScopes(const ConfigurationScope[] scopes)
{
    BsonValue[] items;
    foreach (sc; scopes)
    {
        items ~= BsonValue.fromInt32(cast(int) sc);
    }
    return BsonValue.fromArray(items);
}

private ConfigurationScope[] decodeScopes(const BsonValue arr)
{
    ConfigurationScope[] scopes;
    if (arr.kind == BsonKind.array)
    {
        foreach (item; arr.arrayValues)
        {
            scopes ~= cast(ConfigurationScope) item.intValue;
        }
    }
    return scopes;
}

package BsonValue encodeGameManifestRecord(string pointer, const GameManifest manifest)
{
    BsonValue[] depsArray;
    foreach (dep; manifest.dependencyRequirements)
    {
        depsArray ~= BsonValue.makeDocument([
            BsonEntry("identifier", BsonValue.fromString(dep.identifier)),
            BsonEntry("capability", BsonValue.fromString(dep.capability)),
            BsonEntry("minimum", encodeVersion(dep.minimum)),
            BsonEntry("maximum", encodeVersion(dep.maximum)),
            BsonEntry("required", BsonValue.fromBool(dep.required)),
        ]);
    }

    BsonValue[] domainsArray;
    foreach (dom; manifest.startupDomains)
    {
        BsonValue domDoc = BsonValue.makeDocument([
            BsonEntry("identifier", BsonValue.fromString(dom.identifier)),
            BsonEntry("name", BsonValue.fromString(dom.name)),
            BsonEntry("description", BsonValue.fromString(dom.description)),
            BsonEntry("timeScale", BsonValue.fromDouble(dom.timeScale)),
            BsonEntry("fixedDeltaNanoseconds", BsonValue.fromInt64(cast(long) dom.fixedDeltaNanoseconds)),
            BsonEntry("updateIntervalNanoseconds", BsonValue.fromInt64(cast(long) dom.updateIntervalNanoseconds)),
            BsonEntry("scripts", encodeStringList(dom.scripts)),
            BsonEntry("stepMode", BsonValue.fromInt32(cast(int) dom.stepMode)),
        ]);
        if (dom.maxElapsedNanoseconds != DomainConfig.init.maxElapsedNanoseconds)
        {
            domDoc.set("maxElapsedNanoseconds", BsonValue.fromInt64(cast(long) dom.maxElapsedNanoseconds));
        }
        if (dom.maxFixedSteps != DomainConfig.init.maxFixedSteps)
        {
            domDoc.set("maxFixedSteps", BsonValue.fromInt64(cast(long) dom.maxFixedSteps));
        }
        domainsArray ~= domDoc;
    }

    BsonValue[] instancesArray;
    foreach (instance; manifest.startupInstances)
    {
        instancesArray ~= BsonValue.makeDocument([
            BsonEntry("domainIdentifier", BsonValue.fromString(instance.domainIdentifier)),
            BsonEntry("prefabIdentifier", BsonValue.fromString(instance.prefabIdentifier)),
        ]);
    }

    BsonValue[] settingsArray;
    foreach (setting; manifest.settings)
    {
        BsonValue settingDoc = BsonValue.makeDocument([
            BsonEntry("identifier", BsonValue.fromString(setting.identifier)),
            BsonEntry("displayName", BsonValue.fromString(setting.displayName)),
            BsonEntry("description", BsonValue.fromString(setting.description)),
            BsonEntry("valueKind", BsonValue.fromInt32(cast(int) setting.valueKind)),
            BsonEntry("hasDefault", BsonValue.fromBool(setting.hasDefault)),
            BsonEntry("hasMinimum", BsonValue.fromBool(setting.hasMinimum)),
            BsonEntry("minimum", BsonValue.fromDouble(setting.hasMinimum ? setting.minimum : 0.0)),
            BsonEntry("hasMaximum", BsonValue.fromBool(setting.hasMaximum)),
            BsonEntry("maximum", BsonValue.fromDouble(setting.hasMaximum ? setting.maximum : 0.0)),
            BsonEntry("confidential", BsonValue.fromBool(setting.confidential)),
            BsonEntry("overridableScopes", encodeScopes(setting.overridableScopes)),
            BsonEntry("allowedEnvironments", encodeEnvironments(setting.allowedEnvironments)),
            BsonEntry("circumstance", BsonValue.fromInt32(cast(int) setting.circumstance)),
            BsonEntry("category", BsonValue.fromString(setting.category)),
            BsonEntry("allowedValues", encodeStringList(setting.allowedValues)),
            BsonEntry("requiresRestart", BsonValue.fromBool(setting.requiresRestart)),
            BsonEntry("requiresResourceRecreation", BsonValue.fromBool(setting.requiresResourceRecreation)),
        ]);
        if (setting.hasDefault && !setting.confidential)
        {
            settingDoc.set("defaultValue", encodePropertyValue(setting.defaultValue));
        }
        settingsArray ~= settingDoc;
    }

    BsonValue[] presets;
    foreach (ref preset; manifest.settingPresets)
    {
        BsonValue[] entries;
        foreach (ref entry; preset.entries)
            entries ~= BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(entry.identifier)),
                BsonEntry("value", encodePropertyValue(entry.value)),
            ]);
        presets ~= BsonValue.makeDocument([
            BsonEntry("identifier", BsonValue.fromString(preset.identifier)),
            BsonEntry("displayName", BsonValue.fromString(preset.displayName)),
            BsonEntry("category", BsonValue.fromString(preset.category)),
            BsonEntry("entries", BsonValue.fromArray(entries)),
        ]);
    }

    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("identifier", BsonValue.fromString(manifest.identifier)),
        BsonEntry("title", BsonValue.fromString(manifest.title)),
        BsonEntry("icon", BsonValue.fromString(manifest.icon)),
        BsonEntry("description", BsonValue.fromString(manifest.description)),
        BsonEntry("author", BsonValue.fromString(manifest.author)),
        BsonEntry("license", BsonValue.fromString(manifest.license)),
        BsonEntry("gameVersion", encodeVersion(manifest.gameVersion)),
        BsonEntry("engineMinimum", encodeVersion(manifest.engineCompatibility.minimum)),
        BsonEntry("engineMaximum", encodeVersion(manifest.engineCompatibility.maximum)),
        BsonEntry("supportedEnvironments", encodeEnvironments(manifest.supportedEnvironments)),
        BsonEntry("requiredModules", encodeStringList(manifest.requiredModules)),
        BsonEntry("optionalModules", encodeStringList(manifest.optionalModules)),
        BsonEntry("dependencyRequirements", BsonValue.fromArray(depsArray)),
        BsonEntry("requiredCapabilities", encodeStringList(manifest.requiredCapabilities)),
        BsonEntry("optionalCapabilities", encodeStringList(manifest.optionalCapabilities)),
        BsonEntry("scripts", encodeStringList(manifest.scripts)),
        BsonEntry("startupDomains", BsonValue.fromArray(domainsArray)),
        BsonEntry("startupInstances", BsonValue.fromArray(instancesArray)),
        BsonEntry("settings", BsonValue.fromArray(settingsArray)),
        BsonEntry("settingPresets", BsonValue.fromArray(presets)),
    ]);
    if (manifest.persistUserPreferences)
    {
        doc.set("persistUserPreferences", BsonValue.fromBool(true));
    }
    if (manifest.startupCutscene.resource.length != 0)
    {
        doc.set("startupCutscene", BsonValue.makeDocument([
            BsonEntry("resource", BsonValue.fromString(manifest.startupCutscene.resource)),
            BsonEntry("domain", BsonValue.fromString(manifest.startupCutscene.domain)),
            BsonEntry("allowGameplay", BsonValue.fromBool(manifest.startupCutscene.allowGameplay)),
        ]));
    }
    if (manifest.inputDefinitions.length != 0)
        doc.set("inputDefinitions", encodeStringList(manifest.inputDefinitions));
    if (manifest.startupInterfaces.length != 0)
    {
        BsonValue[] uiArray;
        foreach (uiDef; manifest.startupInterfaces)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("interfaceIdentifier", BsonValue.fromString(uiDef.interfaceIdentifier)),
            ]);
            if (uiDef.domainIdentifier.length != 0)
                item.set("domainIdentifier", BsonValue.fromString(uiDef.domainIdentifier));
            if (uiDef.instanceIdentifier.length != 0)
                item.set("instanceIdentifier", BsonValue.fromString(uiDef.instanceIdentifier));
            if (!uiDef.visible)
                item.set("visible", BsonValue.fromBool(false));
            if (!uiDef.enabled)
                item.set("enabled", BsonValue.fromBool(false));
            uiArray ~= item;
        }
        doc.set("startupInterfaces", BsonValue.fromArray(uiArray));
    }
    if (!manifest.persistence.isEmpty())
    {
        doc.set("persistence", encodePersistenceManifestConfig(manifest.persistence));
    }
    if (!manifest.session.isEmpty())
    {
        BsonValue sDoc = BsonValue.makeDocument(null);
        if (manifest.session.menuDomains.length != 0)
            sDoc.set("menuDomains", encodeStringList(manifest.session.menuDomains));
        if (manifest.session.gameplayDomains.length != 0)
            sDoc.set("gameplayDomains", encodeStringList(manifest.session.gameplayDomains));
        if (manifest.session.sessionPersistenceScopes.length != 0)
            sDoc.set("sessionPersistenceScopes", encodeStringList(manifest.session.sessionPersistenceScopes));
        if (manifest.session.defaultSaveScope.length != 0)
            sDoc.set("defaultSaveScope", BsonValue.fromString(manifest.session.defaultSaveScope));
        if (manifest.session.continueCategories.length != 0)
            sDoc.set("continueCategories", encodeStringList(manifest.session.continueCategories));
        if (manifest.session.startInMainMenu)
            sDoc.set("startInMainMenu", BsonValue.fromBool(true));
        if (manifest.session.autoSaveOnSessionEnd)
            sDoc.set("autoSaveOnSessionEnd", BsonValue.fromBool(true));
        if (manifest.session.autoSaveOnPause)
            sDoc.set("autoSaveOnPause", BsonValue.fromBool(true));
        if (!manifest.session.allowScriptSessionControl)
            sDoc.set("allowScriptSessionControl", BsonValue.fromBool(false));
        doc.set("session", sDoc);
    }
    if (!manifest.multiplayer.isEmpty())
    {
        BsonValue mDoc = BsonValue.makeDocument(null);
        if (manifest.multiplayer.reconnectionGraceNanoseconds != 0)
            mDoc.set("reconnectionGraceNanoseconds",
                BsonValue.fromInt64(cast(long) manifest.multiplayer.reconnectionGraceNanoseconds));
        if (manifest.multiplayer.duplicateLogin != DuplicateLoginPolicy.replaceExisting)
            mDoc.set("duplicateLogin", BsonValue.fromInt64(manifest.multiplayer.duplicateLogin));
        if (manifest.multiplayer.entityDeparture != EntityDeparturePolicy.release)
            mDoc.set("entityDeparture", BsonValue.fromInt64(manifest.multiplayer.entityDeparture));
        if (manifest.multiplayer.allowRemoteAuthority)
            mDoc.set("allowRemoteAuthority", BsonValue.fromBool(true));
        if (manifest.multiplayer.allowListenServer)
            mDoc.set("allowListenServer", BsonValue.fromBool(true));
        if (manifest.multiplayer.replicatedDomains.length != 0)
            mDoc.set("replicatedDomains", encodeStringList(manifest.multiplayer.replicatedDomains));
        doc.set("multiplayer", mDoc);
    }
    if (manifest.commandBindings.length != 0)
    {
        BsonValue[] bindings;
        foreach (ref binding; manifest.commandBindings)
        {
            BsonValue bDoc = BsonValue.makeDocument(null);
            bDoc.set("action", BsonValue.fromString(binding.action));
            bDoc.set("domain", BsonValue.fromString(binding.domain));
            bDoc.set("command", BsonValue.fromString(binding.command));
            bDoc.set("trigger", BsonValue.fromInt64(binding.trigger));
            bDoc.set("target", BsonValue.fromInt64(binding.target));
            if (binding.valueProperty.length != 0)
                bDoc.set("valueProperty", BsonValue.fromString(binding.valueProperty));
            bindings ~= bDoc;
        }
        doc.set("commandBindings", BsonValue.fromArray(bindings));
    }
    if (manifest.builtWith.isValid())
    {
        doc.set("builtWith", encodeVersion(manifest.builtWith));
    }
    if (manifest.packagedWith.isValid())
    {
        doc.set(packagedWithField, encodeVersion(manifest.packagedWith));
    }
    if (manifest.packageKind != ContentPackageKind.game)
    {
        doc.set("packageKind", BsonValue.fromInt32(cast(int) manifest.packageKind));
    }
    if (manifest.targetGameIdentifier.length != 0)
    {
        doc.set("targetGameIdentifier", BsonValue.fromString(manifest.targetGameIdentifier));
    }
    if (manifest.compatibleGameVersions.minimum.isValid())
    {
        doc.set("compatibleGameMinimum", encodeVersion(manifest.compatibleGameVersions.minimum));
    }
    if (manifest.compatibleGameVersions.maximum.isValid())
    {
        doc.set("compatibleGameMaximum", encodeVersion(manifest.compatibleGameVersions.maximum));
    }
    if (manifest.publisher.length != 0)
    {
        doc.set("publisher", BsonValue.fromString(manifest.publisher));
    }
    if (manifest.packageDependencies.length != 0)
    {
        BsonValue[] pkgDeps;
        foreach (dep; manifest.packageDependencies)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(dep.identifier)),
            ]);
            if (dep.minimum.isValid()) item.set("minimum", encodeVersion(dep.minimum));
            if (dep.maximum.isValid()) item.set("maximum", encodeVersion(dep.maximum));
            if (!dep.required) item.set("required", BsonValue.fromBool(false));
            pkgDeps ~= item;
        }
        doc.set("packageDependencies", BsonValue.fromArray(pkgDeps));
    }
    if (manifest.conflictingPackages.length != 0)
    {
        BsonValue[] pkgConflicts;
        foreach (conf; manifest.conflictingPackages)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(conf.identifier)),
            ]);
            if (conf.reason.length != 0) item.set("reason", BsonValue.fromString(conf.reason));
            pkgConflicts ~= item;
        }
        doc.set("conflictingPackages", BsonValue.fromArray(pkgConflicts));
    }
    if (manifest.resourceContributions.length != 0)
    {
        doc.set("resourceContributions", encodeStringList(manifest.resourceContributions));
    }
    if (!manifest.overridePolicy.isDefault())
    {
        BsonValue opDoc = BsonValue.makeDocument();
        if (!manifest.overridePolicy.allowOverrides)
            opDoc.set("allowOverrides", BsonValue.fromBool(false));
        if (manifest.overridePolicy.allowedCategories.length != 0)
            opDoc.set("allowedCategories", encodeStringList(manifest.overridePolicy.allowedCategories));
        if (manifest.overridePolicy.protectedResources.length != 0)
            opDoc.set("protectedResources", encodeStringList(manifest.overridePolicy.protectedResources));
        if (manifest.overridePolicy.allowedPackages.length != 0)
            opDoc.set("allowedPackages", encodeStringList(manifest.overridePolicy.allowedPackages));
        doc.set("overridePolicy", opDoc);
    }
    if (manifest.requestedAuthorizations.length != 0)
    {
        BsonValue[] authArr;
        foreach (kind; manifest.requestedAuthorizations)
            authArr ~= BsonValue.fromInt32(cast(int) kind);
        doc.set("requestedAuthorizations", BsonValue.fromArray(authArr));
    }
    if (!manifest.signatureMetadata.isDefault())
    {
        BsonValue sigDoc = BsonValue.makeDocument();
        if (manifest.signatureMetadata.algorithm.length != 0 &&
            manifest.signatureMetadata.algorithm != "ed25519")
            sigDoc.set("algorithm", BsonValue.fromString(manifest.signatureMetadata.algorithm));
        if (manifest.signatureMetadata.keyIdentifier.length != 0)
            sigDoc.set("keyIdentifier", BsonValue.fromString(manifest.signatureMetadata.keyIdentifier));
        if (manifest.signatureMetadata.manifestPointer.length != 0 &&
            manifest.signatureMetadata.manifestPointer != "@integrity:manifest")
            sigDoc.set("manifestPointer", BsonValue.fromString(manifest.signatureMetadata.manifestPointer));
        if (manifest.signatureMetadata.required)
            sigDoc.set("required", BsonValue.fromBool(true));
        doc.set("signatureMetadata", sigDoc);
    }
    if (!manifest.autoActivate)
    {
        doc.set("autoActivate", BsonValue.fromBool(false));
    }
    return doc;
}

private BsonValue encodePersistenceRules(const PersistenceRule[] rules)
{
    BsonValue[] arr;
    foreach (ref r; rules)
    {
        BsonValue item = BsonValue.makeDocument([
            BsonEntry("target", BsonValue.fromString(r.target)),
        ]);
        if (!r.include) item.set("include", BsonValue.fromBool(false));
        if (r.overrideMetadata) item.set("overrideMetadata", BsonValue.fromBool(true));
        arr ~= item;
    }
    return BsonValue.fromArray(arr);
}

private PersistenceRule[] decodePersistenceRules(const BsonValue val)
{
    PersistenceRule[] rules;
    if (val.kind != BsonKind.array) return rules;
    foreach (ref item; val.arrayValues)
    {
        PersistenceRule r;
        r.target = bsonStr(item, "target");
        r.include = bsonBool(item, "include", true);
        r.overrideMetadata = bsonBool(item, "overrideMetadata", false);
        rules ~= r;
    }
    return rules;
}

private BsonValue encodePersistenceManifestConfig(const PersistenceManifestConfig cfg)
{
    BsonValue doc = BsonValue.makeDocument();
    if (cfg.scopes.length != 0)
    {
        BsonValue[] scopeArr;
        foreach (ref s; cfg.scopes)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(s.identifier)),
            ]);
            if (s.displayName.length != 0) item.set("displayName", BsonValue.fromString(s.displayName));
            if (s.providerIdentifier.length != 0) item.set("providerIdentifier", BsonValue.fromString(s.providerIdentifier));
            if (s.partitionKey.length != 0) item.set("partitionKey", BsonValue.fromString(s.partitionKey));
            if (s.instanceKey.length != 0) item.set("instanceKey", BsonValue.fromString(s.instanceKey));
            if (s.allowedEnvironments.length != 0) item.set("allowedEnvironments", encodeEnvironments(s.allowedEnvironments));
            if (s.authority != PersistenceAuthority.sharedLocal) item.set("authority", BsonValue.fromInt32(cast(int) s.authority));
            if (s.allowClientWrite) item.set("allowClientWrite", BsonValue.fromBool(true));
            if (s.allowScriptRead) item.set("allowScriptRead", BsonValue.fromBool(true));
            if (s.allowScriptWrite) item.set("allowScriptWrite", BsonValue.fromBool(true));
            if (s.allowScriptSave) item.set("allowScriptSave", BsonValue.fromBool(true));
            if (s.allowScriptRestore) item.set("allowScriptRestore", BsonValue.fromBool(true));
            if (s.policyIdentifiers.length != 0) item.set("policyIdentifiers", encodeStringList(s.policyIdentifiers));
            if (s.relatedScopes.length != 0) item.set("relatedScopes", encodeStringList(s.relatedScopes));
            if (s.requiredParticipants.length != 0) item.set("requiredParticipants", encodeStringList(s.requiredParticipants));
            if (s.missingPolicy != PersistenceMissingPolicy.fail) item.set("missingPolicy", BsonValue.fromInt32(cast(int) s.missingPolicy));
            if (s.missingPackagePolicy != PersistenceContentDependencyPolicy.fail)
                item.set("missingPackagePolicy", BsonValue.fromInt32(cast(int) s.missingPackagePolicy));
            scopeArr ~= item;
        }
        doc.set("scopes", BsonValue.fromArray(scopeArr));
    }
    if (cfg.policies.length != 0)
    {
        BsonValue[] polArr;
        foreach (ref p; cfg.policies)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(p.identifier)),
            ]);
            if (p.scopes.length != 0) item.set("scopes", encodeStringList(p.scopes));
            if (p.destinationProvider.length != 0) item.set("destinationProvider", BsonValue.fromString(p.destinationProvider));
            if (p.requiredAuthority != PersistenceAuthority.sharedLocal) item.set("requiredAuthority", BsonValue.fromInt32(cast(int) p.requiredAuthority));
            if (p.allowedEnvironments.length != 0) item.set("allowedEnvironments", encodeEnvironments(p.allowedEnvironments));
            if (p.mode != PersistenceOperationMode.checkpoint) item.set("mode", BsonValue.fromInt32(cast(int) p.mode));
            if (p.triggers.length != 0)
            {
                BsonValue[] tArr;
                foreach (t; p.triggers) tArr ~= BsonValue.fromInt32(cast(int) t);
                item.set("triggers", BsonValue.fromArray(tArr));
            }
            if (p.periodicIntervalNanoseconds != 0) item.set("periodicIntervalNanoseconds", BsonValue.fromInt64(cast(long) p.periodicIntervalNanoseconds));
            if (p.domainRules.length != 0) item.set("domainRules", encodePersistenceRules(p.domainRules));
            if (p.entityTagRules.length != 0) item.set("entityTagRules", encodePersistenceRules(p.entityTagRules));
            if (p.entityDefinitionRules.length != 0) item.set("entityDefinitionRules", encodePersistenceRules(p.entityDefinitionRules));
            if (p.componentRules.length != 0) item.set("componentRules", encodePersistenceRules(p.componentRules));
            if (p.propertyRules.length != 0) item.set("propertyRules", encodePersistenceRules(p.propertyRules));
            if (p.participantRules.length != 0) item.set("participantRules", encodePersistenceRules(p.participantRules));
            if (p.gameDataRules.length != 0) item.set("gameDataRules", encodePersistenceRules(p.gameDataRules));
            if (!p.includeDomains) item.set("includeDomains", BsonValue.fromBool(false));
            if (!p.includeEntities) item.set("includeEntities", BsonValue.fromBool(false));
            if (!p.includeComponents) item.set("includeComponents", BsonValue.fromBool(false));
            if (!p.includeSystems) item.set("includeSystems", BsonValue.fromBool(false));
            if (!p.includeGameData) item.set("includeGameData", BsonValue.fromBool(false));
            if (!p.includeCapabilities) item.set("includeCapabilities", BsonValue.fromBool(false));
            if (p.maxRetainedSaves != 0) item.set("maxRetainedSaves", BsonValue.fromInt64(p.maxRetainedSaves));
            if (p.maxRetainedAutosaves != 0) item.set("maxRetainedAutosaves", BsonValue.fromInt64(p.maxRetainedAutosaves));
            if (p.maxRetainedCheckpoints != 0) item.set("maxRetainedCheckpoints", BsonValue.fromInt64(p.maxRetainedCheckpoints));
            polArr ~= item;
        }
        doc.set("policies", BsonValue.fromArray(polArr));
    }
    if (cfg.defaultActiveScopes.length != 0)
        doc.set("defaultActiveScopes", encodeStringList(cfg.defaultActiveScopes));
    if (cfg.participants.length != 0)
        doc.set("participants", encodeStringList(cfg.participants));
    if (cfg.defaultSaveCategory.length != 0 && cfg.defaultSaveCategory != "save")
        doc.set("defaultSaveCategory", BsonValue.fromString(cfg.defaultSaveCategory));
    if (cfg.saveVersion != 0)
        doc.set("saveVersion", BsonValue.fromInt64(cfg.saveVersion));
    if (cfg.migrations.length != 0)
    {
        BsonValue[] steps;
        foreach (ref step; cfg.migrations)
            steps ~= encodeSaveMigration(step);
        doc.set("migrations", BsonValue.fromArray(steps));
    }
    return doc;
}

private BsonValue encodeSaveMigration(const PersistenceSaveMigration step)
{
    import std.conv : to;

    BsonValue[] operations;
    foreach (ref op; step.operations)
    {
        BsonValue item = BsonValue.makeDocument([
            BsonEntry("op", BsonValue.fromString(op.kind.to!string)),
        ]);
        foreach (field; [["scope", op.scopeIdentifier], ["component", op.component], ["script", op.script],
            ["name", op.name], ["from", op.from], ["to", op.to]])
        {
            if (field[1].length != 0)
                item.set(field[0], BsonValue.fromString(field[1]));
        }
        if (op.value.kind != PropertyValueKind.unsupported)
            item.set("value", encodePropertyValue(op.value));
        if (op.factor != 1)
            item.set("factor", BsonValue.fromDouble(op.factor));
        if (op.offset != 0)
            item.set("offset", BsonValue.fromDouble(op.offset));
        if (op.schemaVersion != 0)
            item.set("version", BsonValue.fromInt64(op.schemaVersion));
        operations ~= item;
    }
    return BsonValue.makeDocument([
        BsonEntry("from", BsonValue.fromInt64(step.fromVersion)),
        BsonEntry("to", BsonValue.fromInt64(step.toVersion)),
        BsonEntry("requiresCode", BsonValue.fromBool(step.requiresCode)),
        BsonEntry("operations", BsonValue.fromArray(operations)),
    ]);
}

/// An operation that this version of the engine does not know fails the manifest's validation.
private PersistenceSaveMigration decodeSaveMigration(const BsonValue doc)
{
    import std.conv : to;

    PersistenceSaveMigration step;
    step.fromVersion = cast(uint) bsonInt(doc, "from");
    step.toVersion = cast(uint) bsonInt(doc, "to");
    step.requiresCode = bsonBool(doc, "requiresCode");
    BsonValue operations;
    if (!doc.tryGet("operations", operations) || operations.kind != BsonKind.array) return step;
    foreach (ref item; operations.arrayValues)
    {
        PersistenceMigrationOperation op;
        try
        {
            op.kind = bsonStr(item, "op").to!PersistenceMigrationOperationKind;
        }
        catch (Exception)
        {
            op.kind = cast(PersistenceMigrationOperationKind) uint.max;
        }
        op.scopeIdentifier = bsonStr(item, "scope");
        op.component = bsonStr(item, "component");
        op.script = bsonStr(item, "script");
        op.name = bsonStr(item, "name");
        op.from = bsonStr(item, "from");
        op.to = bsonStr(item, "to");
        BsonValue field;
        if (item.tryGet("value", field)) op.value = decodePropertyValue(field);
        if (item.tryGet("factor", field)) op.factor = field.floatValue;
        if (item.tryGet("offset", field)) op.offset = field.floatValue;
        op.schemaVersion = cast(uint) bsonInt(item, "version");
        step.operations ~= op;
    }
    return step;
}

private PersistenceManifestConfig decodePersistenceManifestConfig(const BsonValue doc)
{
    PersistenceManifestConfig cfg;
    if (doc.kind != BsonKind.document) return cfg;
    BsonValue f;
    if (doc.tryGet("scopes", f) && f.kind == BsonKind.array)
    {
        foreach (ref item; f.arrayValues)
        {
            PersistenceScopeDefinition s;
            s.identifier = bsonStr(item, "identifier");
            s.displayName = bsonStr(item, "displayName");
            s.providerIdentifier = bsonStr(item, "providerIdentifier");
            s.partitionKey = bsonStr(item, "partitionKey");
            s.instanceKey = bsonStr(item, "instanceKey");
            BsonValue sub;
            if (item.tryGet("allowedEnvironments", sub)) s.allowedEnvironments = decodeEnvironments(sub);
            s.authority = cast(PersistenceAuthority) bsonInt(item, "authority", cast(long) PersistenceAuthority.sharedLocal);
            s.allowClientWrite = bsonBool(item, "allowClientWrite");
            s.allowScriptRead = bsonBool(item, "allowScriptRead");
            s.allowScriptWrite = bsonBool(item, "allowScriptWrite");
            s.allowScriptSave = bsonBool(item, "allowScriptSave");
            s.allowScriptRestore = bsonBool(item, "allowScriptRestore");
            if (item.tryGet("policyIdentifiers", sub)) s.policyIdentifiers = decodeStringList(sub);
            if (item.tryGet("relatedScopes", sub)) s.relatedScopes = decodeStringList(sub);
            if (item.tryGet("requiredParticipants", sub)) s.requiredParticipants = decodeStringList(sub);
            s.missingPolicy = cast(PersistenceMissingPolicy) bsonInt(item, "missingPolicy", cast(long) PersistenceMissingPolicy.fail);
            s.missingPackagePolicy = cast(PersistenceContentDependencyPolicy) bsonInt(item,
                "missingPackagePolicy", cast(long) PersistenceContentDependencyPolicy.fail);
            cfg.scopes ~= s;
        }
    }
    if (doc.tryGet("policies", f) && f.kind == BsonKind.array)
    {
        foreach (ref item; f.arrayValues)
        {
            PersistencePolicy p;
            p.identifier = bsonStr(item, "identifier");
            BsonValue sub;
            if (item.tryGet("scopes", sub)) p.scopes = decodeStringList(sub);
            p.destinationProvider = bsonStr(item, "destinationProvider");
            p.requiredAuthority = cast(PersistenceAuthority) bsonInt(item, "requiredAuthority", cast(long) PersistenceAuthority.sharedLocal);
            if (item.tryGet("allowedEnvironments", sub)) p.allowedEnvironments = decodeEnvironments(sub);
            p.mode = cast(PersistenceOperationMode) bsonInt(item, "mode", cast(long) PersistenceOperationMode.checkpoint);
            if (item.tryGet("triggers", sub) && sub.kind == BsonKind.array)
            {
                foreach (ref t; sub.arrayValues)
                    p.triggers ~= cast(PersistenceTriggerKind) t.intValue;
            }
            p.periodicIntervalNanoseconds = cast(ulong) bsonInt(item, "periodicIntervalNanoseconds", 0);
            if (item.tryGet("domainRules", sub)) p.domainRules = decodePersistenceRules(sub);
            if (item.tryGet("entityTagRules", sub)) p.entityTagRules = decodePersistenceRules(sub);
            if (item.tryGet("entityDefinitionRules", sub)) p.entityDefinitionRules = decodePersistenceRules(sub);
            if (item.tryGet("componentRules", sub)) p.componentRules = decodePersistenceRules(sub);
            if (item.tryGet("propertyRules", sub)) p.propertyRules = decodePersistenceRules(sub);
            if (item.tryGet("participantRules", sub)) p.participantRules = decodePersistenceRules(sub);
            if (item.tryGet("gameDataRules", sub)) p.gameDataRules = decodePersistenceRules(sub);
            p.includeDomains = bsonBool(item, "includeDomains", true);
            p.includeEntities = bsonBool(item, "includeEntities", true);
            p.includeComponents = bsonBool(item, "includeComponents", true);
            p.includeSystems = bsonBool(item, "includeSystems", true);
            p.includeGameData = bsonBool(item, "includeGameData", true);
            p.includeCapabilities = bsonBool(item, "includeCapabilities", true);
            p.maxRetainedSaves = cast(uint) bsonInt(item, "maxRetainedSaves", 0);
            p.maxRetainedAutosaves = cast(uint) bsonInt(item, "maxRetainedAutosaves", 0);
            p.maxRetainedCheckpoints = cast(uint) bsonInt(item, "maxRetainedCheckpoints", 0);
            cfg.policies ~= p;
        }
    }
    if (doc.tryGet("defaultActiveScopes", f)) cfg.defaultActiveScopes = decodeStringList(f);
    if (doc.tryGet("participants", f)) cfg.participants = decodeStringList(f);
    cfg.defaultSaveCategory = bsonStr(doc, "defaultSaveCategory", "save");
    cfg.saveVersion = cast(uint) bsonInt(doc, "saveVersion");
    if (doc.tryGet("migrations", f) && f.kind == BsonKind.array)
    {
        foreach (ref item; f.arrayValues) cfg.migrations ~= decodeSaveMigration(item);
    }
    return cfg;
}

package bool decodeGameManifestRecord(const BsonValue record, out GameManifest manifest, out string error)
{
    manifest = GameManifest.init;
    manifest.identifier = bsonStr(record, "identifier");
    manifest.title = bsonStr(record, "title");
    manifest.icon = bsonStr(record, "icon");
    manifest.description = bsonStr(record, "description");
    manifest.author = bsonStr(record, "author");
    manifest.license = bsonStr(record, "license");
    manifest.persistUserPreferences = bsonBool(record, "persistUserPreferences");

    BsonValue field;
    if (record.tryGet("gameVersion", field))
    {
        manifest.gameVersion = decodeVersion(field);
    }
    if (record.tryGet("engineMinimum", field))
    {
        manifest.engineCompatibility.minimum = decodeVersion(field);
    }
    if (record.tryGet("engineMaximum", field))
    {
        manifest.engineCompatibility.maximum = decodeVersion(field);
    }
    if (record.tryGet("builtWith", field))
    {
        manifest.builtWith = decodeVersion(field);
    }
    if (record.tryGet(packagedWithField, field))
    {
        manifest.packagedWith = decodeVersion(field);
    }
    if (record.tryGet("supportedEnvironments", field))
    {
        manifest.supportedEnvironments = decodeEnvironments(field);
    }
    if (record.tryGet("requiredModules", field))
    {
        manifest.requiredModules = decodeStringList(field);
    }
    if (record.tryGet("optionalModules", field))
    {
        manifest.optionalModules = decodeStringList(field);
    }
    if (record.tryGet("requiredCapabilities", field))
    {
        manifest.requiredCapabilities = decodeStringList(field);
    }
    if (record.tryGet("optionalCapabilities", field))
    {
        manifest.optionalCapabilities = decodeStringList(field);
    }

    if (record.tryGet("dependencyRequirements", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            ModuleDependency dep;
            dep.identifier = bsonStr(item, "identifier");
            dep.capability = bsonStr(item, "capability");
            dep.required = bsonBool(item, "required", true);
            BsonValue sub;
            if (item.tryGet("minimum", sub))
            {
                dep.minimum = decodeVersion(sub);
            }
            if (item.tryGet("maximum", sub))
            {
                dep.maximum = decodeVersion(sub);
            }
            manifest.dependencyRequirements ~= dep;
        }
    }

    if (!decodeScriptReferences(record, manifest.scripts, error))
    {
        return false;
    }
    if (record.tryGet("startupDomains", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            DomainConfig dom;
            dom.identifier = bsonStr(item, "identifier");
            if (!decodeScriptReferences(item, dom.scripts, error))
            {
                error = "startup domain '" ~ dom.identifier ~ "': " ~ error;
                return false;
            }
            dom.name = bsonStr(item, "name");
            dom.description = bsonStr(item, "description");
            dom.timeScale = bsonFloat(item, "timeScale", 1.0);
            dom.fixedDeltaNanoseconds = cast(ulong) bsonInt(item, "fixedDeltaNanoseconds", 16_666_667);
            dom.updateIntervalNanoseconds = cast(ulong) bsonInt(item, "updateIntervalNanoseconds", 16_666_667);
            dom.maxElapsedNanoseconds = cast(ulong) bsonInt(item, "maxElapsedNanoseconds",
                cast(long) DomainConfig.init.maxElapsedNanoseconds);
            dom.maxFixedSteps = cast(uint) bsonInt(item, "maxFixedSteps",
                cast(long) DomainConfig.init.maxFixedSteps);
            dom.stepMode = cast(DomainStepMode) bsonInt(item, "stepMode");
            manifest.startupDomains ~= dom;
        }
    }

    if (record.tryGet("startupInstances", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            StartupPrefabInstance instance;
            instance.domainIdentifier = bsonStr(item, "domainIdentifier");
            instance.prefabIdentifier = bsonStr(item, "prefabIdentifier");
            manifest.startupInstances ~= instance;
        }
    }

    if (record.tryGet("startupCutscene", field))
    {
        if (field.kind != BsonKind.document || bsonStr(field, "resource").length == 0)
        {
            error = "invalid startup cutscene";
            return false;
        }
        manifest.startupCutscene.resource = bsonStr(field, "resource");
        manifest.startupCutscene.domain = bsonStr(field, "domain");
        manifest.startupCutscene.allowGameplay = bsonBool(field, "allowGameplay");
    }

    if (record.tryGet("inputDefinitions", field) && field.kind == BsonKind.array)
    {
        manifest.inputDefinitions = decodeStringList(field);
    }

    if (record.tryGet("startupInterfaces", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            StartupUiInterface uiDef;
            uiDef.interfaceIdentifier = bsonStr(item, "interfaceIdentifier");
            uiDef.domainIdentifier = bsonStr(item, "domainIdentifier");
            uiDef.instanceIdentifier = bsonStr(item, "instanceIdentifier");
            uiDef.visible = bsonBool(item, "visible", true);
            uiDef.enabled = bsonBool(item, "enabled", true);
            manifest.startupInterfaces ~= uiDef;
        }
    }

    if (record.tryGet("settings", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            ConfigurationSettingPolicy setting;
            setting.identifier = bsonStr(item, "identifier");
            setting.displayName = bsonStr(item, "displayName");
            setting.description = bsonStr(item, "description");
            setting.valueKind = cast(PropertyValueKind) bsonInt(item, "valueKind");
            setting.hasDefault = bsonBool(item, "hasDefault", true);
            setting.hasMinimum = bsonBool(item, "hasMinimum");
            setting.minimum = bsonFloat(item, "minimum");
            setting.hasMaximum = bsonBool(item, "hasMaximum");
            setting.maximum = bsonFloat(item, "maximum");
            setting.confidential = bsonBool(item, "confidential");
            setting.category = bsonStr(item, "category");
            setting.requiresRestart = bsonBool(item, "requiresRestart");
            setting.requiresResourceRecreation = bsonBool(item, "requiresResourceRecreation");
            setting.circumstance = cast(ConfigurationCircumstance) bsonInt(item, "circumstance");
            BsonValue sub;
            if (item.tryGet("defaultValue", sub))
            {
                setting.defaultValue = decodePropertyValue(sub);
            }
            if (item.tryGet("overridableScopes", sub))
            {
                setting.overridableScopes = decodeScopes(sub);
            }
            if (item.tryGet("allowedEnvironments", sub))
            {
                setting.allowedEnvironments = decodeEnvironments(sub);
            }
            if (item.tryGet("allowedValues", sub))
                setting.allowedValues = decodeStringList(sub);
            manifest.settings ~= setting;
        }
    }
    if (record.tryGet("settingPresets", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            SettingsPresetDefinition preset;
            preset.identifier = bsonStr(item, "identifier");
            preset.displayName = bsonStr(item, "displayName");
            preset.category = bsonStr(item, "category", "graphics");
            BsonValue entries;
            if (item.tryGet("entries", entries) && entries.kind == BsonKind.array)
            {
                foreach (ref entry; entries.arrayValues)
                {
                    BsonValue value;
                    if (entry.tryGet("value", value))
                        preset.entries ~= ConfigurationEntry(bsonStr(entry, "identifier"), decodePropertyValue(value));
                }
            }
            manifest.settingPresets ~= preset;
        }
    }
    if (record.tryGet("persistence", field) && field.kind == BsonKind.document)
    {
        manifest.persistence = decodePersistenceManifestConfig(field);
    }
    if (record.tryGet("session", field) && field.kind == BsonKind.document)
    {
        BsonValue sub;
        if (field.tryGet("menuDomains", sub))
            manifest.session.menuDomains = decodeStringList(sub);
        if (field.tryGet("gameplayDomains", sub))
            manifest.session.gameplayDomains = decodeStringList(sub);
        if (field.tryGet("sessionPersistenceScopes", sub))
            manifest.session.sessionPersistenceScopes = decodeStringList(sub);
        manifest.session.defaultSaveScope = bsonStr(field, "defaultSaveScope");
        if (field.tryGet("continueCategories", sub))
            manifest.session.continueCategories = decodeStringList(sub);
        manifest.session.startInMainMenu = bsonBool(field, "startInMainMenu", false);
        manifest.session.autoSaveOnSessionEnd = bsonBool(field, "autoSaveOnSessionEnd", false);
        manifest.session.autoSaveOnPause = bsonBool(field, "autoSaveOnPause", false);
        manifest.session.allowScriptSessionControl = bsonBool(field, "allowScriptSessionControl", true);
    }
    if (record.tryGet("multiplayer", field) && field.kind == BsonKind.document)
    {
        manifest.multiplayer.reconnectionGraceNanoseconds = cast(ulong) bsonInt(field,
            "reconnectionGraceNanoseconds");
        manifest.multiplayer.duplicateLogin = cast(DuplicateLoginPolicy) bsonInt(field, "duplicateLogin");
        manifest.multiplayer.entityDeparture = cast(EntityDeparturePolicy) bsonInt(field, "entityDeparture");
        manifest.multiplayer.allowRemoteAuthority = bsonBool(field, "allowRemoteAuthority", false);
        manifest.multiplayer.allowListenServer = bsonBool(field, "allowListenServer", false);
        BsonValue sub;
        if (field.tryGet("replicatedDomains", sub))
            manifest.multiplayer.replicatedDomains = decodeStringList(sub);
    }
    if (record.tryGet("commandBindings", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            if (item.kind != BsonKind.document)
                continue;
            CommandInputBinding binding;
            binding.action = bsonStr(item, "action");
            binding.domain = bsonStr(item, "domain");
            binding.command = bsonStr(item, "command");
            binding.trigger = cast(CommandBindingTrigger) bsonInt(item, "trigger");
            binding.target = cast(CommandBindingTarget) bsonInt(item, "target");
            binding.valueProperty = bsonStr(item, "valueProperty");
            manifest.commandBindings ~= binding;
        }
    }
    if (record.tryGet("packageKind", field))
    {
        manifest.packageKind = cast(ContentPackageKind) field.intValue;
    }
    manifest.targetGameIdentifier = bsonStr(record, "targetGameIdentifier");
    if (record.tryGet("compatibleGameMinimum", field))
    {
        manifest.compatibleGameVersions.minimum = decodeVersion(field);
    }
    if (record.tryGet("compatibleGameMaximum", field))
    {
        manifest.compatibleGameVersions.maximum = decodeVersion(field);
    }
    manifest.publisher = bsonStr(record, "publisher");
    if (record.tryGet("packageDependencies", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            PackageDependency dep;
            dep.identifier = bsonStr(item, "identifier");
            dep.required = bsonBool(item, "required", true);
            BsonValue sub;
            if (item.tryGet("minimum", sub)) dep.minimum = decodeVersion(sub);
            if (item.tryGet("maximum", sub)) dep.maximum = decodeVersion(sub);
            manifest.packageDependencies ~= dep;
        }
    }
    if (record.tryGet("conflictingPackages", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            PackageConflict conf;
            conf.identifier = bsonStr(item, "identifier");
            conf.reason = bsonStr(item, "reason");
            manifest.conflictingPackages ~= conf;
        }
    }
    if (record.tryGet("resourceContributions", field))
    {
        manifest.resourceContributions = decodeStringList(field);
    }
    if (record.tryGet("overridePolicy", field) && field.kind == BsonKind.document)
    {
        manifest.overridePolicy.allowOverrides = bsonBool(field, "allowOverrides", true);
        BsonValue sub;
        if (field.tryGet("allowedCategories", sub))
            manifest.overridePolicy.allowedCategories = decodeStringList(sub);
        if (field.tryGet("protectedResources", sub))
            manifest.overridePolicy.protectedResources = decodeStringList(sub);
        if (field.tryGet("allowedPackages", sub))
            manifest.overridePolicy.allowedPackages = decodeStringList(sub);
    }
    if (record.tryGet("requestedAuthorizations", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
            manifest.requestedAuthorizations ~= cast(ExecutableKind) item.intValue;
    }
    if (record.tryGet("signatureMetadata", field) && field.kind == BsonKind.document)
    {
        manifest.signatureMetadata.algorithm = bsonStr(field, "algorithm", "ed25519");
        manifest.signatureMetadata.keyIdentifier = bsonStr(field, "keyIdentifier");
        manifest.signatureMetadata.manifestPointer = bsonStr(field, "manifestPointer", "@integrity:manifest");
        manifest.signatureMetadata.required = bsonBool(field, "required", false);
    }
    manifest.autoActivate = bsonBool(record, "autoActivate", true);
    return true;
}

package BsonValue encodeSignedContentManifestRecord(string pointer, const SignedContentManifest manifest)
{
    BsonValue[] digestArr;
    digestArr.reserve(manifest.digests.length);
    foreach (ref d; manifest.digests)
    {
        digestArr ~= BsonValue.makeDocument([
            BsonEntry("pointer", BsonValue.fromString(d.pointer)),
            BsonEntry("sha256", BsonValue.fromBinary(d.sha256[], 0x00)),
        ]);
    }
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("contentIdentifier", BsonValue.fromString(manifest.contentIdentifier)),
        BsonEntry("digests", BsonValue.fromArray(digestArr)),
    ]);
    if (manifest.signature.length != 0)
    {
        doc.set("signature", BsonValue.fromBinary(manifest.signature, 0x00));
    }
    return doc;
}

package bool decodeSignedContentManifestRecord(const BsonValue record,
    out SignedContentManifest manifest, out string error)
{
    if (record.kind != BsonKind.document)
    {
        error = "Integrity manifest record is not a BSON document";
        return false;
    }
    manifest = SignedContentManifest.init;
    manifest.contentIdentifier = bsonStr(record, "contentIdentifier");
    if (manifest.contentIdentifier.length == 0)
    {
        error = "Integrity manifest missing contentIdentifier";
        return false;
    }
    BsonValue field;
    if (record.tryGet("digests", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            ContentDigest d;
            d.pointer = bsonStr(item, "pointer");
            BsonValue hashField;
            if (!item.tryGet("sha256", hashField) || hashField.kind != BsonKind.binary ||
                hashField.binaryValue.length != 32)
            {
                error = "Integrity manifest contains malformed SHA-256 digest for '" ~ d.pointer ~ "'";
                return false;
            }
            d.sha256[] = hashField.binaryValue[0 .. 32];
            manifest.digests ~= d;
        }
    }
    if (record.tryGet("signature", field) && field.kind == BsonKind.binary)
    {
        manifest.signature = field.binaryValue;
    }
    error = null;
    return true;
}

package BsonValue encodePackagePreferencesRecord(string pointer,
    const PackageActivationPreferences prefs)
{
    return BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("gameIdentifier", BsonValue.fromString(prefs.gameIdentifier)),
        BsonEntry("enabledExpansions", encodeStringList(prefs.enabledExpansions)),
        BsonEntry("disabledExpansions", encodeStringList(prefs.disabledExpansions)),
        BsonEntry("enabledMods", encodeStringList(prefs.enabledMods)),
        BsonEntry("disabledMods", encodeStringList(prefs.disabledMods)),
        BsonEntry("activationOrder", encodeStringList(prefs.activationOrder)),
    ]);
}

package bool decodePackagePreferencesRecord(const BsonValue record,
    out PackageActivationPreferences prefs, out string error)
{
    if (record.kind != BsonKind.document)
    {
        error = "Package preferences record is not a BSON document";
        return false;
    }
    prefs = PackageActivationPreferences.init;
    prefs.gameIdentifier = bsonStr(record, "gameIdentifier");
    BsonValue f;
    if (record.tryGet("enabledExpansions", f)) prefs.enabledExpansions = decodeStringList(f);
    if (record.tryGet("disabledExpansions", f)) prefs.disabledExpansions = decodeStringList(f);
    if (record.tryGet("enabledMods", f)) prefs.enabledMods = decodeStringList(f);
    if (record.tryGet("disabledMods", f)) prefs.disabledMods = decodeStringList(f);
    if (record.tryGet("activationOrder", f)) prefs.activationOrder = decodeStringList(f);
    error = null;
    return true;
}

package BsonValue encodeConfigurationRecord(string pointer, const ConfigurationLayer layer)
{
    BsonValue[] encodedEntries;
    foreach (entry; layer.entries)
    {
        encodedEntries ~= BsonValue.makeDocument([
            BsonEntry("identifier", BsonValue.fromString(entry.identifier)),
            BsonEntry("value", encodePropertyValue(entry.value)),
        ]);
    }

    return BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("scopeLevel", BsonValue.fromInt32(cast(int) layer.scopeLevel)),
        BsonEntry("sourceIdentifier", BsonValue.fromString(layer.sourceIdentifier)),
        BsonEntry("entries", BsonValue.fromArray(encodedEntries)),
    ]);
}

package bool decodeConfigurationRecord(const BsonValue record,
    out ConfigurationLayer layer, out string error)
{
    layer = ConfigurationLayer.init;
    if (record.kind != BsonKind.document)
    {
        error = "Invalid configuration BSON document";
        return false;
    }
    layer.scopeLevel = cast(ConfigurationScope) bsonInt(record, "scopeLevel");
    if (layer.scopeLevel == ConfigurationScope.runtimeState)
    {
        error = "Invalid persisted runtimeState configuration scope";
        return false;
    }
    layer.sourceIdentifier = bsonStr(record, "sourceIdentifier");

    BsonValue field;
    if (record.tryGet("entries", field) && field.kind == BsonKind.array)
    {
        foreach (item; field.arrayValues)
        {
            ConfigurationEntry entry;
            entry.identifier = bsonStr(item, "identifier");
            BsonValue valSub;
            if (item.tryGet("value", valSub))
            {
                entry.value = decodePropertyValue(valSub);
            }
            layer.entries ~= entry;
        }
    }
    return true;
}

/// Pointer of the stored authorization for one tier, kind and origin. Origins may contain any
/// character, including the `:` that Wardrobe pointers reserve, so the origin is hex-encoded.
package string authorizationPointer(const ExecutionAuthorization authorization)
{
    import std.conv : to;
    import std.digest : toHexString;

    return "@authorization:" ~ authorization.tier.to!string ~ "-" ~ authorization.kind.to!string ~
        "-" ~ toHexString(cast(const(ubyte)[]) authorization.origin);
}

/// Checks that an authorization configures a tier that takes authorizations: public mods (native
/// modules or scripts) or embedded document scripts, for a named origin or every origin.
package bool validAuthorization(const ExecutionAuthorization authorization, out string error)
{
    if (authorization.tier == TrustTier.firstParty)
    {
        error = "First-party content is trusted through verification, not stored authorizations";
        return false;
    }
    if (authorization.tier == TrustTier.embeddedDocument &&
        authorization.kind != ExecutableKind.script)
    {
        error = "Embedded document authorizations apply only to scripts";
        return false;
    }
    if (authorization.origin.length == 0)
    {
        error = "An authorization requires an origin";
        return false;
    }
    return true;
}

package BsonValue encodeAuthorizationRecord(string pointer, const ExecutionAuthorization authorization)
{
    return BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("tier", BsonValue.fromInt32(cast(int) authorization.tier)),
        BsonEntry("kind", BsonValue.fromInt32(cast(int) authorization.kind)),
        BsonEntry("origin", BsonValue.fromString(authorization.origin)),
        BsonEntry("allowed", BsonValue.fromBool(authorization.allowed)),
    ]);
}

package bool decodeAuthorizationRecord(const BsonValue record,
    out ExecutionAuthorization authorization, out string error)
{
    if (record.kind != BsonKind.document)
    {
        error = "Invalid authorization BSON document";
        return false;
    }
    long tier = bsonInt(record, "tier", -1);
    long kind = bsonInt(record, "kind", -1);
    BsonValue allowed;
    if (tier < TrustTier.min || tier > TrustTier.max || kind < ExecutableKind.min ||
        kind > ExecutableKind.max || !record.tryGet("allowed", allowed) ||
        allowed.kind != BsonKind.boolean)
    {
        error = "Invalid authorization record";
        return false;
    }
    authorization.tier = cast(TrustTier) tier;
    authorization.kind = cast(ExecutableKind) kind;
    authorization.origin = bsonStr(record, "origin");
    authorization.allowed = allowed.boolValue;
    return validAuthorization(authorization, error);
}

/// Encodes an authored Prefab. Relationships to entities outside the prefab hold runtime
/// references, which have no meaning in stored content, so they are rejected.
package bool encodePrefabRecord(string pointer, const ref Prefab prefab, out BsonValue record,
    out string error)
{
    BsonValue[] entitiesArray;
    foreach (ref const entity; prefab.entities)
    {
        BsonValue[] componentsArray;
        foreach (ref const component; entity.components)
        {
            BsonValue[] propertiesArray;
            foreach (ref const property; component.properties)
            {
                propertiesArray ~= BsonValue.makeDocument([
                    BsonEntry("identifier", BsonValue.fromString(property.identifier)),
                    BsonEntry("value", encodePropertyValue(property.value)),
                    BsonEntry("untypedNumeric", BsonValue.fromBool(property.untypedNumeric)),
                ]);
            }
            componentsArray ~= BsonValue.makeDocument([
                BsonEntry("typeIdentifier", BsonValue.fromString(component.typeIdentifier)),
                BsonEntry("properties", BsonValue.fromArray(propertiesArray)),
            ]);
        }

        BsonValue[] relationshipsArray;
        foreach (ref const relationship; entity.relationships)
        {
            if (relationship.externalTarget != EntityReference.init)
            {
                error = "Prefab entity '" ~ entity.localId ~ "' relates to an entity outside the prefab; " ~
                    "stored prefabs may only relate to their own entities.";
                return false;
            }
            relationshipsArray ~= BsonValue.makeDocument([
                BsonEntry("name", BsonValue.fromString(relationship.name)),
                BsonEntry("targetLocalId", BsonValue.fromString(relationship.targetLocalId)),
            ]);
        }

        entitiesArray ~= BsonValue.makeDocument([
            BsonEntry("localId", BsonValue.fromString(entity.localId)),
            BsonEntry("name", BsonValue.fromString(entity.name)),
            BsonEntry("description", BsonValue.fromString(entity.description)),
            BsonEntry("tags", encodeStringList(entity.tags)),
            BsonEntry("interfaces", encodeStringList(entity.interfaces)),
            BsonEntry("scripts", encodeStringList(entity.scripts)),
            BsonEntry("activation", BsonValue.fromInt32(cast(int) entity.activation)),
            BsonEntry("components", BsonValue.fromArray(componentsArray)),
            BsonEntry("relationships", BsonValue.fromArray(relationshipsArray)),
        ]);
    }

    record = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("identifier", BsonValue.fromString(prefab.identifier)),
        BsonEntry("displayName", BsonValue.fromString(prefab.displayName)),
        BsonEntry("description", BsonValue.fromString(prefab.description)),
        BsonEntry("basePrefabIdentifier", BsonValue.fromString(prefab.basePrefabIdentifier)),
        BsonEntry("entities", BsonValue.fromArray(entitiesArray)),
    ]);
    return true;
}

package bool decodePrefabRecord(const BsonValue record, out Prefab prefab, out string error)
{
    prefab = Prefab.init;
    if (record.kind != BsonKind.document)
    {
        error = "Invalid prefab BSON document";
        return false;
    }
    prefab.identifier = bsonStr(record, "identifier");
    prefab.displayName = bsonStr(record, "displayName");
    prefab.description = bsonStr(record, "description");
    prefab.basePrefabIdentifier = bsonStr(record, "basePrefabIdentifier");

    BsonValue entities;
    if (!record.tryGet("entities", entities) || entities.kind != BsonKind.array)
    {
        return true;
    }
    foreach (entityDoc; entities.arrayValues)
    {
        PrefabEntityTemplate entity;
        entity.localId = bsonStr(entityDoc, "localId");
        entity.name = bsonStr(entityDoc, "name");
        entity.description = bsonStr(entityDoc, "description");
        long activation = bsonInt(entityDoc, "activation");
        if (activation < PrefabActivation.min || activation > PrefabActivation.max)
        {
            error = "Prefab entity '" ~ entity.localId ~ "' has an unknown activation value";
            return false;
        }
        entity.activation = cast(PrefabActivation) activation;

        BsonValue field;
        if (!decodeScriptReferences(entityDoc, entity.scripts, error))
        {
            error = "prefab entity '" ~ entity.localId ~ "': " ~ error;
            return false;
        }
        if (entityDoc.tryGet("interfaces", field))
            entity.interfaces = decodeStringList(field);
        if (entityDoc.tryGet("tags", field))
        {
            entity.tags = decodeStringList(field);
        }
        if (entityDoc.tryGet("components", field) && field.kind == BsonKind.array)
        {
            foreach (componentDoc; field.arrayValues)
            {
                PrefabComponentTemplate component;
                component.typeIdentifier = bsonStr(componentDoc, "typeIdentifier");
                BsonValue properties;
                if (componentDoc.tryGet("properties", properties) && properties.kind == BsonKind.array)
                {
                    foreach (propertyDoc; properties.arrayValues)
                    {
                        PrefabPropertyValue property;
                        property.identifier = bsonStr(propertyDoc, "identifier");
                        property.untypedNumeric = bsonBool(propertyDoc, "untypedNumeric");
                        BsonValue value;
                        if (propertyDoc.tryGet("value", value))
                        {
                            property.value = decodePropertyValue(value);
                        }
                        component.properties ~= property;
                    }
                }
                entity.components ~= component;
            }
        }
        if (entityDoc.tryGet("relationships", field) && field.kind == BsonKind.array)
        {
            foreach (relationshipDoc; field.arrayValues)
            {
                PrefabRelationshipTemplate relationship;
                relationship.name = bsonStr(relationshipDoc, "name");
                relationship.targetLocalId = bsonStr(relationshipDoc, "targetLocalId");
                entity.relationships ~= relationship;
            }
        }
        prefab.entities ~= entity;
    }
    return true;
}

/// Encodes an authored shader definition. Enumerations are stored by name.
package BsonValue encodeShaderRecord(string pointer, const ref ShaderDefinition definition)
{
    import std.conv : to;

    BsonValue[] stages;
    foreach (ref const stage; definition.stages)
    {
        stages ~= BsonValue.makeDocument([
            BsonEntry("stage", BsonValue.fromString(stage.stage.to!string)),
            BsonEntry("program", BsonValue.fromString(stage.program)),
            BsonEntry("entryPoint", BsonValue.fromString(stage.entryPoint)),
            BsonEntry("source", BsonValue.fromString(stage.source)),
        ]);
    }
    BsonValue[] parameters;
    foreach (ref const parameter; definition.parameters)
    {
        BsonValue[] defaults;
        foreach (value; parameter.defaultValues)
            defaults ~= BsonValue.fromDouble(value);
        parameters ~= BsonValue.makeDocument([
            BsonEntry("name", BsonValue.fromString(parameter.name)),
            BsonEntry("type", BsonValue.fromString(parameter.type.to!string)),
            BsonEntry("offset", BsonValue.fromInt64(parameter.offset)),
            BsonEntry("count", BsonValue.fromInt64(parameter.count)),
            BsonEntry("defaultValues", BsonValue.fromArray(defaults)),
        ]);
    }
    BsonValue[] textures;
    foreach (ref const texture; definition.textures)
    {
        textures ~= BsonValue.makeDocument([
            BsonEntry("name", BsonValue.fromString(texture.name)),
            BsonEntry("slot", BsonValue.fromInt64(texture.slot)),
            BsonEntry("defaultTexture", BsonValue.fromString(texture.defaultTexture)),
        ]);
    }
    BsonValue[] bindings;
    foreach (ref const binding; definition.compute.bindings)
    {
        bindings ~= BsonValue.makeDocument([
            BsonEntry("binding", BsonValue.fromInt64(binding.binding)),
            BsonEntry("kind", BsonValue.fromString(binding.kind.to!string)),
            BsonEntry("access", BsonValue.fromString(binding.access.to!string)),
        ]);
    }
    BsonValue[] localSize;
    foreach (size; definition.compute.localSize)
        localSize ~= BsonValue.fromInt64(size);
    BsonValue[] drawBuffers;
    foreach (ref buffer; definition.drawBuffers)
        drawBuffers ~= BsonValue.makeDocument([
            BsonEntry("binding", BsonValue.fromInt64(buffer.binding)),
            BsonEntry("kind", BsonValue.fromString(buffer.kind.to!string)),
            BsonEntry("defaultResource", BsonValue.fromString(buffer.defaultResource)),
        ]);

    auto record = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("identifier", BsonValue.fromString(definition.identifier)),
        BsonEntry("displayName", BsonValue.fromString(definition.displayName)),
        BsonEntry("description", BsonValue.fromString(definition.description)),
        BsonEntry("kind", BsonValue.fromString(definition.kind.to!string)),
        BsonEntry("stages", BsonValue.fromArray(stages)),
        BsonEntry("parameterBlockSize", BsonValue.fromInt64(definition.parameterBlockSize)),
        BsonEntry("parameters", BsonValue.fromArray(parameters)),
        BsonEntry("textures", BsonValue.fromArray(textures)),
        BsonEntry("compute", BsonValue.makeDocument([
            BsonEntry("localSize", BsonValue.fromArray(localSize)),
            BsonEntry("sharedMemoryBytes", BsonValue.fromInt64(definition.compute.sharedMemoryBytes)),
            BsonEntry("bindings", BsonValue.fromArray(bindings)),
            BsonEntry("requiredFeatures", encodeStringList(definition.compute.requiredFeatures)),
        ])),
    ]);
    if (drawBuffers.length != 0)
        record.set("drawBuffers", BsonValue.fromArray(drawBuffers));
    return record;
}

/// Decodes a stored shader definition and validates its structure.
package bool decodeShaderRecord(const BsonValue record, out ShaderDefinition definition, out string error)
{
    definition = ShaderDefinition.init;
    if (record.kind != BsonKind.document)
    {
        error = "Invalid shader BSON document";
        return false;
    }
    definition.identifier = bsonStr(record, "identifier");
    definition.displayName = bsonStr(record, "displayName");
    definition.description = bsonStr(record, "description");
    string subject = "Shader '" ~ definition.identifier ~ "'";
    if (!enumByName(bsonStr(record, "kind"), definition.kind))
    {
        error = subject ~ " has an unknown kind";
        return false;
    }
    if (!unsignedField(record, "parameterBlockSize", definition.parameterBlockSize))
    {
        error = subject ~ " has an invalid parameter block size";
        return false;
    }

    BsonValue field;
    if (record.tryGet("stages", field) && field.kind == BsonKind.array)
    {
        foreach (stageDoc; field.arrayValues)
        {
            ShaderStageProgram stage;
            if (!enumByName(bsonStr(stageDoc, "stage"), stage.stage))
            {
                error = subject ~ " has a stage of unknown kind";
                return false;
            }
            stage.program = bsonStr(stageDoc, "program");
            stage.entryPoint = bsonStr(stageDoc, "entryPoint", "main");
            stage.source = bsonStr(stageDoc, "source");
            definition.stages ~= stage;
        }
    }
    if (record.tryGet("parameters", field) && field.kind == BsonKind.array)
    {
        foreach (parameterDoc; field.arrayValues)
        {
            ShaderParameter parameter;
            parameter.name = bsonStr(parameterDoc, "name");
            if (!enumByName(bsonStr(parameterDoc, "type"), parameter.type) ||
                !unsignedField(parameterDoc, "offset", parameter.offset) ||
                !unsignedField(parameterDoc, "count", parameter.count))
            {
                error = subject ~ " has an invalid declaration of parameter '" ~ parameter.name ~ "'";
                return false;
            }
            BsonValue defaults;
            if (parameterDoc.tryGet("defaultValues", defaults) && defaults.kind == BsonKind.array)
                foreach (value; defaults.arrayValues)
                {
                    if (value.kind != BsonKind.floatingPoint && value.kind != BsonKind.int32 &&
                        value.kind != BsonKind.int64)
                    {
                        error = subject ~ " has a non-numeric default for parameter '" ~ parameter.name ~ "'";
                        return false;
                    }
                    parameter.defaultValues ~= value.kind == BsonKind.floatingPoint ? value.floatValue : value.intValue;
                }
            definition.parameters ~= parameter;
        }
    }
    if (record.tryGet("textures", field) && field.kind == BsonKind.array)
    {
        foreach (textureDoc; field.arrayValues)
        {
            ShaderTextureBinding texture;
            texture.name = bsonStr(textureDoc, "name");
            texture.defaultTexture = bsonStr(textureDoc, "defaultTexture");
            if (!unsignedField(textureDoc, "slot", texture.slot))
            {
                error = subject ~ " has an invalid slot for texture '" ~ texture.name ~ "'";
                return false;
            }
            definition.textures ~= texture;
        }
    }
    if (record.tryGet("drawBuffers", field))
    {
        if (field.kind != BsonKind.array)
        {
            error = subject ~ " has an invalid draw buffer layout";
            return false;
        }
        foreach (bufferDoc; field.arrayValues)
        {
            ShaderDrawBuffer buffer;
            buffer.defaultResource = bsonStr(bufferDoc, "defaultResource");
            if (!unsignedField(bufferDoc, "binding", buffer.binding) ||
                !enumByName(bsonStr(bufferDoc, "kind"), buffer.kind))
            {
                error = subject ~ " has an invalid draw buffer binding";
                return false;
            }
            definition.drawBuffers ~= buffer;
        }
    }
    BsonValue compute;
    if (record.tryGet("compute", compute) && compute.kind == BsonKind.document)
    {
        if (compute.tryGet("localSize", field) && field.kind == BsonKind.array)
        {
            if (field.arrayValues.length != 3)
            {
                error = subject ~ " has a local size without three values";
                return false;
            }
            foreach (index, value; field.arrayValues)
            {
                if ((value.kind != BsonKind.int32 && value.kind != BsonKind.int64) || value.intValue < 0 ||
                    value.intValue > uint.max)
                {
                    error = subject ~ " has an invalid local size";
                    return false;
                }
                definition.compute.localSize[index] = cast(uint) value.intValue;
            }
        }
        if (!unsignedField(compute, "sharedMemoryBytes", definition.compute.sharedMemoryBytes))
        {
            error = subject ~ " has an invalid shared memory size";
            return false;
        }
        if (compute.tryGet("bindings", field) && field.kind == BsonKind.array)
        {
            foreach (bindingDoc; field.arrayValues)
            {
                ShaderBinding binding;
                if (!unsignedField(bindingDoc, "binding", binding.binding) ||
                    !enumByName(bsonStr(bindingDoc, "kind"), binding.kind) ||
                    !enumByName(bsonStr(bindingDoc, "access", "readWrite"), binding.access))
                {
                    error = subject ~ " has an invalid buffer binding";
                    return false;
                }
                definition.compute.bindings ~= binding;
            }
        }
        if (compute.tryGet("requiredFeatures", field))
            definition.compute.requiredFeatures = decodeStringList(field);
    }
    if (!validateShaderDefinition(definition, error))
    {
        error = subject ~ ": " ~ error;
        return false;
    }
    return true;
}

private bool enumByName(E)(string name, out E value)
{
    static foreach (member; __traits(allMembers, E))
    {
        if (name == member)
        {
            value = __traits(getMember, E, member);
            return true;
        }
    }
    return false;
}

/// Reads an optional unsigned 32-bit field; an absent field keeps `value`.
private bool unsignedField(const BsonValue doc, string key, ref uint value)
{
    BsonValue found;
    if (!doc.tryGet(key, found))
        return true;
    if (found.kind != BsonKind.int32 && found.kind != BsonKind.int64)
        return false;
    long number = found.intValue;
    if (number < 0 || number > uint.max)
        return false;
    value = cast(uint) number;
    return true;
}


private bool decodeScriptReferences(const BsonValue record, out string[] references, out string error)
{
    BsonValue field;
    if (!record.tryGet("scripts", field))
    {
        return true;
    }
    references = decodeStringList(field);
    if (field.kind != BsonKind.array || references.length != field.arrayValues.length)
    {
        error = "scripts must be an array of definition references";
        return false;
    }
    return true;
}

package BsonValue encodeScriptRecord(string pointer, const ref ScriptDefinition script)
{
    import std.conv : to;
    BsonValue entryPoints = BsonValue.makeDocument();
    foreach (member; __traits(allMembers, ScriptEntryPoints))
    {
        string entryPoint = __traits(getMember, script.entryPoints, member);
        if (entryPoint.length != 0)
        {
            entryPoints.set(member, BsonValue.fromString(entryPoint));
        }
    }

    BsonValue configuration = BsonValue.makeDocument();
    foreach (ref entry; script.configuration)
        configuration.set(entry.identifier, encodePropertyValue(entry.value));

    string[] surfaces;
    foreach (surface; script.requiredSurfaces)
        surfaces ~= surface.to!string;
    surfaces ~= script.requiredNamedSurfaces;
    BsonValue[] systems;
    foreach (ref system; script.systems)
    {
        const auto descriptor = system.descriptor;
        BsonValue authored = BsonValue.makeDocument([
            BsonEntry("identifier", BsonValue.fromString(descriptor.identifier)),
            BsonEntry("entryPoint", BsonValue.fromString(system.entryPoint)),
        ]);
        if (descriptor.displayName != descriptor.identifier)
        {
            authored.set("displayName", BsonValue.fromString(descriptor.displayName));
        }
        if (descriptor.phase != SystemPhase.update)
        {
            authored.set("phase", BsonValue.fromString(descriptor.phase.to!string));
        }
        if (descriptor.executionMode == SystemExecutionMode.parallel)
        {
            authored.set("parallel", BsonValue.fromBool(true));
        }
        if (descriptor.readComponents.length != 0)
        {
            authored.set("read", encodeStringList(descriptor.readComponents));
        }
        if (descriptor.writeComponents.length != 0)
        {
            authored.set("write", encodeStringList(descriptor.writeComponents));
        }
        if (descriptor.excludedComponents.length != 0)
        {
            authored.set("exclude", encodeStringList(descriptor.excludedComponents));
        }
        if (descriptor.requiredSystems.length != 0)
        {
            authored.set("requiredSystems", encodeStringList(descriptor.requiredSystems));
        }
        if (descriptor.runAfter.length != 0)
        {
            authored.set("runAfter", encodeStringList(descriptor.runAfter));
        }
        if (descriptor.runBefore.length != 0)
        {
            authored.set("runBefore", encodeStringList(descriptor.runBefore));
        }
        if (descriptor.priority != 0)
        {
            authored.set("priority", BsonValue.fromInt32(descriptor.priority));
        }
        if (descriptor.workEstimate != 1)
        {
            authored.set("workEstimate", BsonValue.fromDouble(descriptor.workEstimate));
        }
        if (!descriptor.enabled)
        {
            authored.set("enabled", BsonValue.fromBool(false));
        }
        systems ~= authored;
    }
    return BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("identifier", BsonValue.fromString(script.identifier)),
        BsonEntry("resource", BsonValue.fromString(script.resource)),
        BsonEntry("language", BsonValue.fromString(script.language)),
        BsonEntry("compiled", BsonValue.fromBool(script.compiled)),
        BsonEntry("backgroundUpdate", BsonValue.fromBool(script.backgroundUpdate)),
        BsonEntry("entryPoints", entryPoints),
        BsonEntry("handlers", encodeStringList(script.handlers)),
        BsonEntry("configuration", configuration),
        BsonEntry("requiredSurfaces", encodeStringList(surfaces)),
        BsonEntry("resources", encodeStringList(script.resources)),
        BsonEntry("systems", BsonValue.fromArray(systems)),
    ]);
}

package bool decodeScriptRecord(const ref BsonValue record, out ScriptDefinition script, out string error)
{
    script.identifier = bsonStr(record, "identifier");
    script.resource = bsonStr(record, "resource");
    script.language = bsonStr(record, "language");

    BsonValue field;
    if (record.tryGet("compiled", field))
    {
        if (field.kind != BsonKind.boolean)
        {
            error = "compiled must be a boolean";
            return false;
        }
        script.compiled = field.boolValue;
    }
    if (record.tryGet("backgroundUpdate", field))
    {
        if (field.kind != BsonKind.boolean)
        {
            error = "backgroundUpdate must be a boolean";
            return false;
        }
        script.backgroundUpdate = field.boolValue;
    }
    if (record.tryGet("handlers", field))
    {
        script.handlers = decodeStringList(field);
        if (field.kind != BsonKind.array || script.handlers.length != field.arrayValues.length)
        {
            error = "handlers must be an array of names";
            return false;
        }
    }
    if (record.tryGet("entryPoints", field))
    {
        if (field.kind != BsonKind.document)
        {
            error = "entryPoints must be a document";
            return false;
        }
        foreach (ref entry; field.entries)
        {
            bool known;
            foreach (member; __traits(allMembers, ScriptEntryPoints))
            {
                if (entry.key == member && entry.value.kind == BsonKind.stringValue)
                {
                    __traits(getMember, script.entryPoints, member) = entry.value.textValue;
                    known = true;
                    break;
                }
            }
            if (!known)
            {
                error = "invalid script entry point '" ~ entry.key ~ "'";
                return false;
            }
        }
    }
    if (record.tryGet("configuration", field))
    {
        if (field.kind != BsonKind.document)
        {
            error = "configuration must be a document";
            return false;
        }
        foreach (ref entry; field.entries)
            script.configuration ~= ConfigurationEntry(entry.key, decodePropertyValue(entry.value));
    }
    if (record.tryGet("requiredSurfaces", field))
    {
        string[] names = decodeStringList(field);
        if (field.kind != BsonKind.array || names.length != field.arrayValues.length)
        {
            error = "requiredSurfaces must be an array of surface names";
            return false;
        }
        foreach (name; names)
        {
            bool known;
            foreach (member; __traits(allMembers, ScriptApiSurface))
            {
                if (name == member)
                {
                    script.requiredSurfaces ~= __traits(getMember, ScriptApiSurface, member);
                    known = true;
                    break;
                }
            }
            if (!known)
            {
                script.requiredNamedSurfaces ~= name;
            }
        }
    }
    if (record.tryGet("resources", field))
    {
        script.resources = decodeStringList(field);
        if (field.kind != BsonKind.array || script.resources.length != field.arrayValues.length)
        {
            error = "resources must be an array of resource references";
            return false;
        }
    }
    if (record.tryGet("systems", field))
    {
        if (field.kind != BsonKind.array)
        {
            error = "systems must be an array";
            return false;
        }
        foreach (ref item; field.arrayValues)
        {
            if (item.kind != BsonKind.document)
            {
                error = "system entries must be documents";
                return false;
            }
            ScriptSystemDefinition system;
            system.descriptor.identifier = bsonStr(item, "identifier");
            system.descriptor.displayName = bsonStr(item, "displayName", system.descriptor.identifier);
            system.entryPoint = bsonStr(item, "entryPoint");
            try
            {
                import std.conv : to;
                system.descriptor.phase = to!SystemPhase(bsonStr(item, "phase", "update"));
            }
            catch (Exception)
            {
                error = "unknown phase for '" ~ system.descriptor.identifier ~ "'";
                return false;
            }
            long priority = bsonInt(item, "priority");
            if (priority < int.min || priority > int.max)
            {
                error = "invalid priority for '" ~ system.descriptor.identifier ~ "'";
                return false;
            }
            system.descriptor.priority = cast(int) priority;
            system.descriptor.workEstimate = bsonFloat(item, "workEstimate", 1);
            system.descriptor.enabled = bsonBool(item, "enabled", true);
            system.descriptor.executionMode = bsonBool(item, "parallel")
                ? SystemExecutionMode.parallel : SystemExecutionMode.serial;
            BsonValue data;
            foreach (name; ["read", "write", "exclude", "requiredSystems", "runAfter", "runBefore"])
            {
                if (!item.tryGet(name, data))
                    continue;
                string[] components = decodeStringList(data);
                if (data.kind != BsonKind.array || components.length != data.arrayValues.length)
                {
                    error = "system field '" ~ name ~ "' must be an array of component names";
                    return false;
                }
                switch (name)
                {
                case "read": system.descriptor.readComponents = components; break;
                case "write": system.descriptor.writeComponents = components; break;
                case "exclude": system.descriptor.excludedComponents = components; break;
                case "requiredSystems": system.descriptor.requiredSystems = components; break;
                case "runAfter": system.descriptor.runAfter = components; break;
                default: system.descriptor.runBefore = components; break;
                }
            }
            script.systems ~= system;
        }
    }
    return validateScriptDefinition(script, error);
}
