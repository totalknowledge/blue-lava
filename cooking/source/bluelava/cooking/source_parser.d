// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.source_parser;

import bluelava.core.domain : DomainConfig, DomainStepMode;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleDependency, ModuleEngineCompatibility,
    ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.persistence_model;
import bluelava.core.prefab_model;
import bluelava.core.scripting;
import bluelava.core.shader_model;
import bluelava.core.system : SystemExecutionMode, SystemPhase;
import bluelava.core.trust : ExecutableKind;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.modules.cutscene.api;
import bluelava.modules.graphics.api : PaneBounds;
import bluelava.modules.input.api;
import bluelava.modules.ui.api;
import bluelava.modules.video.presentation_api : VideoFit, VideoPlacement;
import bluelava.wardrobe.native.bson;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : replace, split;
import std.conv : ConvException, to;
import std.exception : enforce;
import std.json : JSONType, JSONValue, parseJSON;
import std.string : indexOf, toLower;

/// Infers a standard MIME media type from a native asset file path.
public string inferMediaType(string filePath)
{
    string lower = filePath.toLower();
    if (lower.endsWith(".png")) return "image/png";
    if (lower.endsWith(".jpg") || lower.endsWith(".jpeg")) return "image/jpeg";
    if (lower.endsWith(".svg")) return "image/svg+xml";
    if (lower.endsWith(".ktx2")) return "image/ktx2";
    if (lower.endsWith(".x3d")) return "model/x3d+xml";
    if (lower.endsWith(".gltf")) return "model/gltf+json";
    if (lower.endsWith(".glb")) return "model/gltf-binary";
    if (lower.endsWith(".wav")) return "audio/wav";
    if (lower.endsWith(".ogg")) return "audio/ogg";
    if (lower.endsWith(".flac")) return "audio/flac";
    if (lower.endsWith(".webm")) return "video/webm";
    if (lower.endsWith(".mp4")) return "video/mp4";
    if (lower.endsWith(".js") || lower.endsWith(".mjs")) return "text/javascript";
    if (lower.endsWith(".py")) return "text/x-python";
    if (lower.endsWith(".java")) return "text/x-java-source";
    if (lower.endsWith(".class")) return "application/java-vm";
    if (lower.endsWith(".jar")) return "application/java-archive";
    if (lower.endsWith(".wasm")) return "application/wasm";
    if (lower.endsWith(".spv")) return "application/x-spirv";
    if (lower.endsWith(".glsl") || lower.endsWith(".vert") ||
        lower.endsWith(".frag") || lower.endsWith(".comp")) return "text/x-glsl";
    if (lower.endsWith(".json")) return "application/json";
    if (lower.endsWith(".txt")) return "text/plain";
    if (lower.endsWith(".so")) return "application/x-sharedlib";
    return "application/octet-stream";
}

/// Converts any structured JSON value into a Wardrobe BsonValue (for generic component,
/// system, cutscene, and game-specific source definitions).
public BsonValue jsonToBson(const JSONValue val)
{
    final switch (val.type)
    {
        case JSONType.null_:
            return BsonValue.makeNull();
        case JSONType.true_:
            return BsonValue.fromBool(true);
        case JSONType.false_:
            return BsonValue.fromBool(false);
        case JSONType.integer:
            return BsonValue.fromInt64(val.integer);
        case JSONType.uinteger:
            return BsonValue.fromInt64(cast(long) val.uinteger);
        case JSONType.float_:
            return BsonValue.fromDouble(val.floating);
        case JSONType.string:
            return BsonValue.fromString(val.str);
        case JSONType.array:
            BsonValue[] items;
            foreach (ref item; val.array)
                items ~= jsonToBson(item);
            return BsonValue.fromArray(items);
        case JSONType.object:
            BsonEntry[] entries;
            foreach (k, ref v; val.object)
                entries ~= BsonEntry(k, jsonToBson(v));
            return BsonValue.makeDocument(entries);
    }
}

public PropertyValue jsonToPropertyValue(const JSONValue val)
{
    PropertyValue p;
    final switch (val.type)
    {
        case JSONType.true_:
            p.kind = PropertyValueKind.boolean;
            p.booleanValue = true;
            return p;
        case JSONType.false_:
            p.kind = PropertyValueKind.boolean;
            p.booleanValue = false;
            return p;
        case JSONType.integer:
            p.kind = PropertyValueKind.signedInteger;
            p.signedValue = val.integer;
            return p;
        case JSONType.uinteger:
            p.kind = PropertyValueKind.unsignedInteger;
            p.unsignedValue = val.uinteger;
            return p;
        case JSONType.float_:
            p.kind = PropertyValueKind.floatingPoint;
            p.floatingValue = val.floating;
            return p;
        case JSONType.string:
            p.kind = PropertyValueKind.string;
            p.stringValue = val.str;
            return p;
        case JSONType.array:
            p.kind = PropertyValueKind.array;
            PropertyValue[] arr;
            foreach (ref item; val.array)
                arr ~= jsonToPropertyValue(item);
            p.arrayValue = cast(immutable) arr;
            return p;
        case JSONType.object:
            p.kind = PropertyValueKind.map;
            PropertyMapEntry[] entries;
            foreach (k, ref v; val.object)
                entries ~= PropertyMapEntry(k, jsonToPropertyValue(v));
            p.mapValue = cast(immutable) entries;
            return p;
        case JSONType.null_:
            p.kind = PropertyValueKind.unsupported;
            return p;
    }
}

private string jStr(const JSONValue obj, string key, string fallback = "")
{
    if (obj.type != JSONType.object) return fallback;
    if (auto p = key in obj)
        if (p.type == JSONType.string) return p.str;
    return fallback;
}

private long jInt(const JSONValue obj, string key, long fallback = 0)
{
    if (obj.type != JSONType.object) return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.integer) return p.integer;
        if (p.type == JSONType.uinteger) return cast(long) p.uinteger;
    }
    return fallback;
}

private double jFloat(const JSONValue obj, string key, double fallback = 0.0)
{
    if (obj.type != JSONType.object) return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.float_) return p.floating;
        if (p.type == JSONType.integer) return cast(double) p.integer;
        if (p.type == JSONType.uinteger) return cast(double) p.uinteger;
    }
    return fallback;
}

private bool jBool(const JSONValue obj, string key, bool fallback = false)
{
    if (obj.type != JSONType.object) return fallback;
    if (auto p = key in obj)
    {
        if (p.type == JSONType.true_) return true;
        if (p.type == JSONType.false_) return false;
    }
    return fallback;
}

private string[] jStrList(const JSONValue obj, string key)
{
    string[] list;
    if (obj.type != JSONType.object) return list;
    if (auto p = key in obj)
        if (p.type == JSONType.array)
            foreach (ref item; p.array)
                if (item.type == JSONType.string) list ~= item.str;
    return list;
}

public ModuleVersion parseVersionJson(const JSONValue val)
{
    if (val.type == JSONType.string)
    {
        auto parts = val.str.split(".");
        ModuleVersion ver;
        if (parts.length >= 1) ver.major = parts[0].to!uint;
        if (parts.length >= 2) ver.minor = parts[1].to!uint;
        if (parts.length >= 3) ver.patch = parts[2].to!uint;
        return ver;
    }
    if (val.type == JSONType.object)
    {
        return ModuleVersion(
            cast(uint) jInt(val, "major", 0),
            cast(uint) jInt(val, "minor", 0),
            cast(uint) jInt(val, "patch", 0));
    }
    return ModuleVersion.init;
}

private ModuleExecutionEnvironment parseEnv(string name)
{
    switch (name.toLower())
    {
        case "client": return ModuleExecutionEnvironment.client;
        case "server": return ModuleExecutionEnvironment.server;
        case "headless": return ModuleExecutionEnvironment.headless;
        case "designer": return ModuleExecutionEnvironment.designer;
        case "shared":
        case "sharedenvironment": return ModuleExecutionEnvironment.sharedEnvironment;
        default: return ModuleExecutionEnvironment.headless;
    }
}

private ConfigurationScope parseConfigScope(string name)
{
    switch (name.toLower())
    {
        case "enginedefaults": return ConfigurationScope.engineDefaults;
        case "gamedeveloper": return ConfigurationScope.gameDeveloper;
        case "officialcontent": return ConfigurationScope.officialContent;
        case "modification": return ConfigurationScope.modification;
        case "userpreferences": return ConfigurationScope.userPreferences;
        case "deployment": return ConfigurationScope.deployment;
        case "runtimestate": return ConfigurationScope.runtimeState;
        default: return ConfigurationScope.gameDeveloper;
    }
}

private PropertyValueKind parsePropKind(string name)
{
    switch (name.toLower())
    {
        case "boolean": case "bool": return PropertyValueKind.boolean;
        case "signedinteger": case "int": case "integer": return PropertyValueKind.signedInteger;
        case "unsignedinteger": case "uint": return PropertyValueKind.unsignedInteger;
        case "floatingpoint": case "float": case "double": case "number": return PropertyValueKind.floatingPoint;
        case "string": return PropertyValueKind.string;
        case "array": return PropertyValueKind.array;
        case "map": return PropertyValueKind.map;
        case "bytes": return PropertyValueKind.bytes;
        default: return PropertyValueKind.string;
    }
}

private ContentPackageKind parsePackageKind(string name)
{
    switch (name.toLower())
    {
        case "expansion": return ContentPackageKind.expansion;
        case "mod": return ContentPackageKind.mod;
        default: return ContentPackageKind.game;
    }
}

private ExecutableKind parseExecutableKind(string name)
{
    switch (name.toLower())
    {
        case "nativemodule": case "native_module": return ExecutableKind.nativeModule;
        case "shader": return ExecutableKind.shader;
        default: return ExecutableKind.script;
    }
}

public DomainConfig parseDomainConfigJsonValue(const JSONValue obj)
{
    DomainConfig dom;
    dom.identifier = jStr(obj, "identifier");
    dom.name = jStr(obj, "name", dom.identifier);
    dom.description = jStr(obj, "description", dom.name);
    dom.timeScale = jFloat(obj, "timeScale", 1.0);
    dom.fixedDeltaNanoseconds = cast(ulong) jInt(obj, "fixedDeltaNanoseconds", 16_666_667);
    dom.updateIntervalNanoseconds = cast(ulong) jInt(obj, "updateIntervalNanoseconds", 0);
    if (auto p = "maxElapsedNanoseconds" in obj)
        dom.maxElapsedNanoseconds = cast(ulong) jInt(obj, "maxElapsedNanoseconds", 250_000_000);
    if (auto p = "maxFixedSteps" in obj)
        dom.maxFixedSteps = cast(uint) jInt(obj, "maxFixedSteps", 64);
    dom.scripts = jStrList(obj, "scripts");
    string mode = jStr(obj, "stepMode", "variable").toLower();
    if (mode == "fixed") dom.stepMode = DomainStepMode.fixed;
    else if (mode == "manual") dom.stepMode = DomainStepMode.manual;
    else dom.stepMode = DomainStepMode.variable;
    return dom;
}

/// Parses an editable JSON source manifest (`manifest.json` or `manifest`) into a `GameManifest`.
public bool parseManifestJson(string jsonText, out GameManifest manifest, out string error)
{
    manifest = GameManifest.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Manifest source file must be a JSON object";
            return false;
        }
        manifest.identifier = jStr(root, "identifier");
        manifest.title = jStr(root, "title", jStr(root, "displayName"));
        manifest.icon = jStr(root, "icon");
        manifest.description = jStr(root, "description");
        manifest.author = jStr(root, "author");
        manifest.publisher = jStr(root, "publisher");
        manifest.license = jStr(root, "license", "MIT");
        if (!readOptBool(root, "persistUserPreferences", manifest.persistUserPreferences, error))
        {
            return false;
        }

        if (auto v = "version" in root) manifest.gameVersion = parseVersionJson(*v);
        else if (auto v2 = "gameVersion" in root) manifest.gameVersion = parseVersionJson(*v2);

        if (auto ec = "engineCompatibility" in root)
        {
            if (ec.type == JSONType.object)
            {
                if (auto mn = "minimum" in *ec) manifest.engineCompatibility.minimum = parseVersionJson(*mn);
                if (auto mx = "maximum" in *ec) manifest.engineCompatibility.maximum = parseVersionJson(*mx);
            }
        }
        else
        {
            manifest.engineCompatibility.minimum = ModuleVersion(0, 1, 0);
        }

        string[] envs = jStrList(root, "supportedEnvironments");
        if (envs.length == 0)
        {
            manifest.supportedEnvironments = [
                ModuleExecutionEnvironment.headless,
                ModuleExecutionEnvironment.client,
            ];
        }
        else
        {
            foreach (e; envs) manifest.supportedEnvironments ~= parseEnv(e);
        }

        manifest.requiredModules = jStrList(root, "requiredModules");
        manifest.optionalModules = jStrList(root, "optionalModules");
        manifest.requiredCapabilities = jStrList(root, "requiredCapabilities");
        manifest.optionalCapabilities = jStrList(root, "optionalCapabilities");
        manifest.scripts = jStrList(root, "scripts");
        manifest.inputDefinitions = jStrList(root, "inputDefinitions");
        manifest.resourceContributions = jStrList(root, "resourceContributions");

        manifest.packageKind = parsePackageKind(jStr(root, "packageKind", jStr(root, "packageType", "game")));
        manifest.targetGameIdentifier = jStr(root, "targetGameIdentifier", jStr(root, "targetGame"));
        manifest.autoActivate = jBool(root, "autoActivate", true);

        if (auto cg = "compatibleGameVersions" in root)
        {
            if (cg.type == JSONType.object)
            {
                if (auto mn = "minimum" in *cg) manifest.compatibleGameVersions.minimum = parseVersionJson(*mn);
                if (auto mx = "maximum" in *cg) manifest.compatibleGameVersions.maximum = parseVersionJson(*mx);
            }
        }

        if (auto deps = "packageDependencies" in root)
        {
            if (deps.type == JSONType.array)
            {
                foreach (ref item; deps.array)
                {
                    PackageDependency d;
                    d.identifier = jStr(item, "identifier");
                    d.required = jBool(item, "required", true);
                    if (auto mn = "minimum" in item) d.minimum = parseVersionJson(*mn);
                    if (auto mx = "maximum" in item) d.maximum = parseVersionJson(*mx);
                    manifest.packageDependencies ~= d;
                }
            }
        }
        if (auto confs = "conflictingPackages" in root)
        {
            if (confs.type == JSONType.array)
            {
                foreach (ref item; confs.array)
                {
                    if (item.type == JSONType.string)
                        manifest.conflictingPackages ~= PackageConflict(item.str, "");
                    else if (item.type == JSONType.object)
                        manifest.conflictingPackages ~= PackageConflict(
                            jStr(item, "identifier"), jStr(item, "reason"));
                }
            }
        }
        if (auto op = "overridePolicy" in root)
        {
            if (op.type == JSONType.object)
            {
                manifest.overridePolicy.allowOverrides = jBool(*op, "allowOverrides", true);
                manifest.overridePolicy.allowedCategories = jStrList(*op, "allowedCategories");
                manifest.overridePolicy.protectedResources = jStrList(*op, "protectedResources");
                manifest.overridePolicy.allowedPackages = jStrList(*op, "allowedPackages");
            }
        }
        if (auto ra = "requestedAuthorizations" in root)
        {
            if (ra.type == JSONType.array)
                foreach (ref item; ra.array)
                    if (item.type == JSONType.string)
                        manifest.requestedAuthorizations ~= parseExecutableKind(item.str);
        }
        if (auto sm = "signatureMetadata" in root)
        {
            if (sm.type == JSONType.object)
            {
                manifest.signatureMetadata.algorithm = jStr(*sm, "algorithm", "ed25519");
                manifest.signatureMetadata.keyIdentifier = jStr(*sm, "keyIdentifier");
                manifest.signatureMetadata.manifestPointer = jStr(*sm, "manifestPointer", "@integrity:manifest");
                manifest.signatureMetadata.required = jBool(*sm, "required", false);
            }
        }
        if (auto doms = "startupDomains" in root)
        {
            if (doms.type == JSONType.array)
                foreach (ref item; doms.array)
                    manifest.startupDomains ~= parseDomainConfigJsonValue(item);
        }
        if (auto insts = "startupInstances" in root)
        {
            if (insts.type == JSONType.array)
                foreach (ref item; insts.array)
                    manifest.startupInstances ~= StartupPrefabInstance(
                        jStr(item, "domainIdentifier"), jStr(item, "prefabIdentifier"));
        }
        if (auto uis = "startupInterfaces" in root)
        {
            if (uis.type == JSONType.array)
            {
                foreach (ref item; uis.array)
                {
                    StartupUiInterface u;
                    u.interfaceIdentifier = jStr(item, "interfaceIdentifier");
                    u.domainIdentifier = jStr(item, "domainIdentifier");
                    u.instanceIdentifier = jStr(item, "instanceIdentifier");
                    u.visible = jBool(item, "visible", true);
                    u.enabled = jBool(item, "enabled", true);
                    manifest.startupInterfaces ~= u;
                }
            }
        }
        if (auto cut = "startupCutscene" in root)
        {
            if (cut.type == JSONType.object)
            {
                manifest.startupCutscene.resource = jStr(*cut, "resource");
                manifest.startupCutscene.domain = jStr(*cut, "domain");
                manifest.startupCutscene.allowGameplay = jBool(*cut, "allowGameplay", false);
            }
        }
        if (auto settings = "settings" in root)
        {
            if (settings.type == JSONType.array)
            {
                foreach (ref item; settings.array)
                {
                    ConfigurationSettingPolicy sp;
                    sp.identifier = jStr(item, "identifier");
                    sp.displayName = jStr(item, "displayName", sp.identifier);
                    sp.description = jStr(item, "description");
                    sp.valueKind = parsePropKind(jStr(item, "valueKind", "string"));
                    sp.confidential = jBool(item, "confidential", false);
                    sp.category = jStr(item, "category");
                    sp.allowedValues = jStrList(item, "allowedValues");
                    sp.hasMinimum = ("minimum" in item) !is null;
                    sp.minimum = jFloat(item, "minimum");
                    sp.hasMaximum = ("maximum" in item) !is null;
                    sp.maximum = jFloat(item, "maximum");
                    sp.requiresRestart = jBool(item, "requiresRestart", false);
                    sp.requiresResourceRecreation = jBool(item, "requiresResourceRecreation", false);
                    sp.circumstance = to!ConfigurationCircumstance(
                        jStr(item, "circumstance", "any"));
                    if (auto dv = "defaultValue" in item)
                    {
                        sp.hasDefault = true;
                        sp.defaultValue = coercePropKind(jsonToPropertyValue(*dv), sp.valueKind);
                    }
                    else
                    {
                        sp.hasDefault = false;
                    }
                    foreach (scName; jStrList(item, "overridableScopes"))
                        sp.overridableScopes ~= parseConfigScope(scName);
                    foreach (envName; jStrList(item, "allowedEnvironments"))
                        sp.allowedEnvironments ~= parseEnv(envName);
                    manifest.settings ~= sp;
                }
            }
        }
        if (auto presets = "settingPresets" in root)
        {
            if (presets.type == JSONType.array)
            {
                foreach (ref item; presets.array)
                {
                    SettingsPresetDefinition preset;
                    preset.identifier = jStr(item, "identifier");
                    preset.displayName = jStr(item, "displayName", preset.identifier);
                    preset.category = jStr(item, "category", "graphics");
                    if (auto entries = "entries" in item)
                    {
                        if (entries.type != JSONType.object)
                        {
                            error = "Setting preset entries must be a JSON object.";
                            return false;
                        }
                        foreach (key, ref value; entries.object)
                            preset.entries ~= ConfigurationEntry(key, jsonToPropertyValue(value));
                    }
                    manifest.settingPresets ~= preset;
                }
            }
        }
        if (auto pCfg = "persistence" in root)
        {
            if (pCfg.type == JSONType.object)
            {
                manifest.persistence = parsePersistenceManifestJson(*pCfg);
            }
        }
        if (auto sCfg = "session" in root)
        {
            if (sCfg.type == JSONType.object)
            {
                manifest.session.menuDomains = jStrList(*sCfg, "menuDomains");
                manifest.session.gameplayDomains = jStrList(*sCfg, "gameplayDomains");
                manifest.session.sessionPersistenceScopes = jStrList(*sCfg, "sessionPersistenceScopes");
                manifest.session.defaultSaveScope = jStr(*sCfg, "defaultSaveScope");
                manifest.session.continueCategories = jStrList(*sCfg, "continueCategories");
                manifest.session.startInMainMenu = jBool(*sCfg, "startInMainMenu", false);
                manifest.session.autoSaveOnSessionEnd = jBool(*sCfg, "autoSaveOnSessionEnd", false);
                manifest.session.autoSaveOnPause = jBool(*sCfg, "autoSaveOnPause", false);
                manifest.session.allowScriptSessionControl = jBool(*sCfg, "allowScriptSessionControl", true);
            }
        }

        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse manifest JSON: " ~ ex.msg;
        return false;
    }
}

private PropertyValue coercePropKind(PropertyValue raw, PropertyValueKind target)
{
    if (raw.kind == target) return raw;
    if (target == PropertyValueKind.floatingPoint && raw.kind == PropertyValueKind.signedInteger)
    {
        PropertyValue v;
        v.kind = PropertyValueKind.floatingPoint;
        v.floatingValue = cast(double) raw.signedValue;
        return v;
    }
    if (target == PropertyValueKind.unsignedInteger && raw.kind == PropertyValueKind.signedInteger &&
        raw.signedValue >= 0)
    {
        PropertyValue v;
        v.kind = PropertyValueKind.unsignedInteger;
        v.unsignedValue = cast(ulong) raw.signedValue;
        return v;
    }
    return raw;
}

private PersistenceManifestConfig parsePersistenceManifestJson(const JSONValue obj)
{
    PersistenceManifestConfig cfg;
    if (auto scs = "scopes" in obj)
    {
        if (scs.type == JSONType.array)
        {
            foreach (ref item; scs.array)
            {
                PersistenceScopeDefinition s;
                s.identifier = jStr(item, "identifier");
                s.displayName = jStr(item, "displayName");
                s.providerIdentifier = jStr(item, "providerIdentifier");
                s.partitionKey = jStr(item, "partitionKey");
                s.instanceKey = jStr(item, "instanceKey");
                s.allowClientWrite = jBool(item, "allowClientWrite");
                s.allowScriptRead = jBool(item, "allowScriptRead");
                s.allowScriptWrite = jBool(item, "allowScriptWrite");
                s.allowScriptSave = jBool(item, "allowScriptSave");
                s.allowScriptRestore = jBool(item, "allowScriptRestore");
                s.policyIdentifiers = jStrList(item, "policyIdentifiers");
                s.relatedScopes = jStrList(item, "relatedScopes");
                s.requiredParticipants = jStrList(item, "requiredParticipants");
                string auth = jStr(item, "authority", "sharedLocal").toLower();
                if (auth == "authoritativeserver") s.authority = PersistenceAuthority.authoritativeServer;
                else if (auth == "localclient") s.authority = PersistenceAuthority.localClient;
                else if (auth == "userlocal") s.authority = PersistenceAuthority.userLocal;
                else if (auth == "readonly") s.authority = PersistenceAuthority.readOnly;
                else s.authority = PersistenceAuthority.sharedLocal;
                foreach (envName; jStrList(item, "allowedEnvironments"))
                    s.allowedEnvironments ~= parseEnv(envName);
                s.missingPolicy = jEnum(item, "missingPolicy", s.missingPolicy);
                s.missingPackagePolicy = jEnum(item, "missingPackagePolicy", s.missingPackagePolicy);
                cfg.scopes ~= s;
            }
        }
    }
    if (auto pols = "policies" in obj)
    {
        if (pols.type == JSONType.array)
        {
            foreach (ref item; pols.array)
            {
                PersistencePolicy p;
                p.identifier = jStr(item, "identifier");
                p.scopes = jStrList(item, "scopes");
                p.destinationProvider = jStr(item, "destinationProvider");
                p.maxRetainedSaves = cast(uint) jInt(item, "maxRetainedSaves", 0);
                p.maxRetainedAutosaves = cast(uint) jInt(item, "maxRetainedAutosaves", 0);
                p.maxRetainedCheckpoints = cast(uint) jInt(item, "maxRetainedCheckpoints", 0);
                foreach (envName; jStrList(item, "allowedEnvironments"))
                    p.allowedEnvironments ~= parseEnv(envName);
                p.requiredAuthority = jEnum(item, "requiredAuthority", p.requiredAuthority);
                foreach (trigger; jStrList(item, "triggers"))
                    p.triggers ~= trigger.to!PersistenceTriggerKind;
                p.periodicIntervalNanoseconds = cast(ulong) jInt(item, "periodicIntervalNanoseconds", 0);
                p.includeDomains = jBool(item, "includeDomains", p.includeDomains);
                p.includeEntities = jBool(item, "includeEntities", p.includeEntities);
                p.includeComponents = jBool(item, "includeComponents", p.includeComponents);
                p.includeSystems = jBool(item, "includeSystems", p.includeSystems);
                p.includeGameData = jBool(item, "includeGameData", p.includeGameData);
                p.includeCapabilities = jBool(item, "includeCapabilities", p.includeCapabilities);
                p.domainRules = parsePersistenceRules(item, "domainRules");
                p.entityTagRules = parsePersistenceRules(item, "entityTagRules");
                p.entityDefinitionRules = parsePersistenceRules(item, "entityDefinitionRules");
                p.componentRules = parsePersistenceRules(item, "componentRules");
                p.propertyRules = parsePersistenceRules(item, "propertyRules");
                p.participantRules = parsePersistenceRules(item, "participantRules");
                p.gameDataRules = parsePersistenceRules(item, "gameDataRules");
                string mode = jStr(item, "mode", "checkpoint").toLower();
                if (mode == "incremental") p.mode = PersistenceOperationMode.incremental;
                else if (mode == "selectiveupdate") p.mode = PersistenceOperationMode.selectiveUpdate;
                else p.mode = PersistenceOperationMode.checkpoint;
                cfg.policies ~= p;
            }
        }
    }
    cfg.defaultActiveScopes = jStrList(obj, "defaultActiveScopes");
    cfg.participants = jStrList(obj, "participants");
    cfg.defaultSaveCategory = jStr(obj, "defaultSaveCategory", "save");
    if (auto value = "saveVersion" in obj)
    {
        cfg.saveVersion = parseSaveVersion(*value, "persistence.saveVersion");
    }
    if (auto steps = "migrations" in obj)
    {
        enforce(steps.type == JSONType.array, "persistence.migrations must be a list");
        foreach (ref step; steps.array)
        {
            cfg.migrations ~= parseSaveMigration(step);
        }
    }
    return cfg;
}

private PersistenceRule[] parsePersistenceRules(const JSONValue policy, string key)
{
    PersistenceRule[] rules;
    if (auto list = key in policy)
    {
        enforce(list.type == JSONType.array, key ~ " must be a list");
        foreach (ref rule; list.array)
        {
            rules ~= PersistenceRule(jStr(rule, "target"), jBool(rule, "include", true),
                jBool(rule, "overrideMetadata"));
        }
    }
    return rules;
}

private T jEnum(T)(const JSONValue obj, string key, T fallback)
{
    string name = jStr(obj, key);
    return name.length == 0 ? fallback : name.to!T;
}

private uint parseSaveVersion(const JSONValue value, string what)
{
    enforce(value.type == JSONType.integer && value.integer >= 1 && value.integer <= uint.max,
        what ~ " must be a whole number from 1");
    return cast(uint) value.integer;
}

/// Reads one step of `persistence.migrations`. A mistake here would damage players' saves, so nothing
/// that the step does not understand is skipped.
private PersistenceSaveMigration parseSaveMigration(const JSONValue obj)
{
    enforce(obj.type == JSONType.object && "from" in obj && "to" in obj,
        "a save migration is an object with 'from' and 'to' versions");
    PersistenceSaveMigration step;
    step.fromVersion = parseSaveVersion(obj["from"], "a save migration's 'from'");
    step.toVersion = parseSaveVersion(obj["to"], "a save migration's 'to'");
    string label = "save migration from version " ~ step.fromVersion.to!string;
    foreach (key, ref value; obj.object)
    {
        switch (key)
        {
        case "from":
        case "to":
        case "description":
            break;
        case "requiresCode":
            enforce(value.type == JSONType.true_ || value.type == JSONType.false_,
                label ~ ": 'requiresCode' must be true or false");
            step.requiresCode = value.boolean;
            break;
        case "operations":
            enforce(value.type == JSONType.array, label ~ ": 'operations' must be a list");
            foreach (i, ref item; value.array)
            {
                step.operations ~= parseMigrationOperation(item,
                    label ~ ", operation " ~ (i + 1).to!string);
            }
            break;
        default:
            throw new Exception(label ~ " has the unknown field '" ~ key ~ "'");
        }
    }
    return step;
}

private PersistenceMigrationOperation parseMigrationOperation(const JSONValue obj, string label)
{
    alias Kind = PersistenceMigrationOperationKind;
    enforce(obj.type == JSONType.object && jStr(obj, "op").length != 0, label ~ " needs an 'op'");
    PersistenceMigrationOperation op;
    string name = jStr(obj, "op");
    try
    {
        op.kind = name.to!Kind;
    }
    catch (ConvException)
    {
        throw new Exception(label ~ ": there is no operation '" ~ name ~ "'");
    }

    // The fields that the operation has, apart from `scope`, which every one accepts.
    string[] fields;
    final switch (op.kind)
    {
    case Kind.renameDomain:
    case Kind.renameResource:
    case Kind.renameScript:
    case Kind.renameComponent:
        fields = ["from", "to"];
        break;
    case Kind.removeDomain:
        fields = ["domain"];
        break;
    case Kind.removeResource:
        fields = ["resource"];
        break;
    case Kind.removeComponent:
        fields = ["component"];
        break;
    case Kind.upgradeComponent:
        fields = ["component", "version"];
        break;
    case Kind.renameProperty:
        fields = ["component", "from", "to"];
        break;
    case Kind.removeProperty:
        fields = ["component", "property"];
        break;
    case Kind.setProperty:
    case Kind.addProperty:
        fields = ["component", "property", "value"];
        break;
    case Kind.scaleProperty:
        fields = ["component", "property", "factor", "offset"];
        break;
    case Kind.renameData:
        fields = ["script", "from", "to"];
        break;
    case Kind.removeData:
        fields = ["script", "key"];
        break;
    case Kind.setData:
    case Kind.addData:
        fields = ["script", "key", "value"];
        break;
    case Kind.scaleData:
        fields = ["script", "key", "factor", "offset"];
        break;
    }
    // The component is what these two change, not where a property is.
    bool wholeComponent = op.kind == Kind.removeComponent || op.kind == Kind.upgradeComponent;
    foreach (key, ref value; obj.object)
    {
        if (key == "op")
        {
            continue;
        }
        enforce(key == "scope" || fields.canFind(key),
            label ~ ": " ~ name ~ " has the unknown field '" ~ key ~ "'");
        if (key == "value")
        {
            op.value = jsonToPropertyValue(value);
            continue;
        }
        if (key == "version")
        {
            op.schemaVersion = parseSaveVersion(value, label ~ ": 'version'");
            continue;
        }
        if (key == "factor" || key == "offset")
        {
            enforce(value.type == JSONType.integer || value.type == JSONType.uinteger ||
                value.type == JSONType.float_, label ~ ": '" ~ key ~ "' must be a number");
            (key == "factor" ? op.factor : op.offset) = jFloat(obj, key);
            continue;
        }
        enforce(value.type == JSONType.string && value.str.length != 0,
            label ~ ": '" ~ key ~ "' must be a name");
        switch (key)
        {
        case "scope":
            op.scopeIdentifier = value.str;
            break;
        case "from":
            op.from = value.str;
            break;
        case "to":
            op.to = value.str;
            break;
        case "script":
            op.script = value.str;
            break;
        case "component":
            (wholeComponent ? op.name : op.component) = value.str;
            break;
        default:
            op.name = value.str;
            break;
        }
    }
    string problem;
    enforce(validateMigrationOperation(op, problem), label ~ ": " ~ problem);
    return op;
}

/// Parses an editable configuration layer JSON file (`configuration/*.json`).
public bool parseConfigurationLayerJson(string jsonText, string fallbackSourceId,
    ConfigurationScope defaultScope, out ConfigurationLayer layer, out string error)
{
    layer = ConfigurationLayer.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Configuration source file must be a JSON object";
            return false;
        }
        layer.sourceIdentifier = jStr(root, "sourceIdentifier", fallbackSourceId);
        string scopeName = jStr(root, "scopeLevel", jStr(root, "scope"));
        layer.scopeLevel = scopeName.length != 0 ? parseConfigScope(scopeName) : defaultScope;
        if (auto entries = "entries" in root)
        {
            if (entries.type == JSONType.object)
            {
                foreach (k, ref v; entries.object)
                    layer.entries ~= ConfigurationEntry(k, jsonToPropertyValue(v));
            }
            else if (entries.type == JSONType.array)
            {
                foreach (ref item; entries.array)
                {
                    if (auto v = "value" in item)
                        layer.entries ~= ConfigurationEntry(jStr(item, "identifier"), jsonToPropertyValue(*v));
                }
            }
        }
        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse configuration JSON: " ~ ex.msg;
        return false;
    }
}

/// Parses an editable prefab/entity definition JSON file (`prefab/*.json` or `entity/*.json`).
public bool parsePrefabJson(string jsonText, string fallbackId, out Prefab prefab, out string error)
{
    prefab = Prefab.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Prefab source file must be a JSON object";
            return false;
        }
        prefab.identifier = jStr(root, "identifier", fallbackId);
        prefab.displayName = jStr(root, "displayName", prefab.identifier);
        prefab.description = jStr(root, "description");
        prefab.basePrefabIdentifier = jStr(root, "basePrefabIdentifier");
        if (auto ents = "entities" in root)
        {
            if (ents.type == JSONType.array)
            {
                foreach (ref item; ents.array)
                {
                    PrefabEntityTemplate ent;
                    ent.localId = jStr(item, "localId", "root");
                    ent.name = jStr(item, "name", ent.localId);
                    ent.description = jStr(item, "description");
                    ent.tags = jStrList(item, "tags");
                    ent.interfaces = jStrList(item, "interfaces");
                    ent.scripts = jStrList(item, "scripts");
                    string act = jStr(item, "activation", "inherit").toLower();
                    if (act == "active") ent.activation = PrefabActivation.active;
                    else if (act == "inactive") ent.activation = PrefabActivation.inactive;
                    if (auto comps = "components" in item)
                    {
                        if (comps.type == JSONType.array)
                        {
                            foreach (ref cItem; comps.array)
                            {
                                PrefabComponentTemplate ct;
                                ct.typeIdentifier = jStr(cItem, "typeIdentifier");
                                import bluelava.core.navigation : Navigation, navigationType;
                                if (ct.typeIdentifier == navigationType)
                                {
                                    auto grid = Navigation.paint(parseJSON(cItem["properties"]["surface"].str));
                                    cItem["properties"]["surface"] = grid.cook();
                                }
                                if (auto props = "properties" in cItem)
                                {
                                    if (props.type == JSONType.object)
                                    {
                                        foreach (pk, ref pv; props.object)
                                        {
                                            PrefabPropertyValue pp;
                                            pp.identifier = pk;
                                            pp.value = jsonToPropertyValue(pv);
                                            pp.untypedNumeric = (pv.type == JSONType.integer ||
                                                pv.type == JSONType.uinteger || pv.type == JSONType.float_);
                                            ct.properties ~= pp;
                                        }
                                    }
                                }
                                ent.components ~= ct;
                            }
                        }
                    }
                    if (auto rels = "relationships" in item)
                    {
                        if (rels.type == JSONType.array)
                        {
                            foreach (ref rItem; rels.array)
                            {
                                PrefabRelationshipTemplate rt;
                                rt.name = jStr(rItem, "name");
                                rt.targetLocalId = jStr(rItem, "targetLocalId");
                                ent.relationships ~= rt;
                            }
                        }
                    }
                    prefab.entities ~= ent;
                }
            }
        }
        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse prefab JSON: " ~ ex.msg;
        return false;
    }
}

/// Parses an editable script definition JSON file (`script/*.json`).
public bool parseScriptDefinitionJson(string jsonText, string fallbackId,
    out ScriptDefinition def, out string error)
{
    def = ScriptDefinition.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Script definition source file must be a JSON object";
            return false;
        }
        def.identifier = jStr(root, "identifier", fallbackId);
        def.resource = jStr(root, "resource");
        def.language = jStr(root, "language", "javascript");
        def.compiled = jBool(root, "compiled", false);
        def.backgroundUpdate = jBool(root, "backgroundUpdate", false);
        def.resources = jStrList(root, "resources");
        if (!readOptStrArray(root, "handlers", def.handlers, error))
        {
            return false;
        }
        if (auto eps = "entryPoints" in root)
        {
            if (eps.type == JSONType.object)
            {
                def.entryPoints.initialize = jStr(*eps, "initialize");
                def.entryPoints.activate = jStr(*eps, "activate");
                def.entryPoints.update = jStr(*eps, "update");
                def.entryPoints.pause = jStr(*eps, "pause");
                def.entryPoints.resume = jStr(*eps, "resume");
                def.entryPoints.deactivate = jStr(*eps, "deactivate");
                def.entryPoints.destroy = jStr(*eps, "destroy");
            }
        }
        foreach (sName; jStrList(root, "requiredSurfaces"))
        {
            foreach (member; __traits(allMembers, ScriptApiSurface))
            {
                if (member == sName)
                {
                    def.requiredSurfaces ~= __traits(getMember, ScriptApiSurface, member);
                    break;
                }
            }
        }
        def.requiredNamedSurfaces = jStrList(root, "requiredNamedSurfaces");
        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse script definition JSON: " ~ ex.msg;
        return false;
    }
}

/// One method of a compiled Java class that Sulfur's Java adapter can call: public, static and not native.
public struct JavaMethod
{
    string name;
    size_t parameterCount;
}

/// One class of a compiled Java artifact.
public struct JavaClass
{
    /// Binary name, such as `reef.Dive`.
    string name;
    bool isPublic;
    JavaMethod[] methods;
}

/// Reads the classes of a `.class` or `.jar` file with the limits of Sulfur's Java adapter.
/// `isArchive` is true for a JAR, whose entry points must name their class as `Class#method`.
public bool readJavaArtifact(const(ubyte)[] bytes, out JavaClass[] classes, out bool isArchive, out string error)
{
    import std.zip : ZipArchive;

    enum size_t maximumEntries = 1024;
    enum size_t maximumBytes = 8 * 1024 * 1024;
    if (bytes.startsWith(cast(const(ubyte)[]) [0xCA, 0xFE, 0xBA, 0xBE]))
    {
        JavaClass single;
        if (!readJavaClass(bytes, single, error))
        {
            return false;
        }
        classes = [single];
        return true;
    }
    if (!bytes.startsWith(cast(const(ubyte)[]) [0x50, 0x4B, 0x03, 0x04]))
    {
        error = "it is not a compiled Java class or JAR";
        return false;
    }
    isArchive = true;
    try
    {
        auto archive = new ZipArchive(bytes.dup);
        size_t expanded;
        foreach (path, entry; archive.directory)
        {
            expanded += entry.expandedSize;
            if (archive.directory.length > maximumEntries || expanded > maximumBytes)
            {
                error = "it is larger than the Java adapter accepts (1024 entries, 8 MiB unpacked)";
                return false;
            }
            if (!path.endsWith(".class") || path.startsWith("META-INF/") || path == "module-info.class")
            {
                continue;
            }
            JavaClass found;
            if (!readJavaClass(archive.expand(entry), found, error))
            {
                error = path ~ ": " ~ error;
                return false;
            }
            if (path != found.name.replace(".", "/") ~ ".class")
            {
                error = "class " ~ found.name ~ " is stored as " ~ path ~
                    ". Create the JAR from the folder that javac wrote its classes to";
                return false;
            }
            classes ~= found;
        }
    }
    catch (Exception ex)
    {
        error = "the JAR could not be read: " ~ ex.msg;
        return false;
    }
    if (classes.length == 0)
    {
        error = "the JAR contains no classes";
        return false;
    }
    classes.sort!((a, b) => a.name < b.name);
    return true;
}

/// Reads the name, access and callable methods of one class file.
private bool readJavaClass(const(ubyte)[] bytes, out JavaClass result, out string error)
{
    import std.bitmanip : bigEndianToNative;

    enum ushort newestMajorVersion = 69; // Java 25, the runtime of Sulfur's Java adapter.
    size_t offset;
    const(ubyte)[] take(size_t count)
    {
        if (count > bytes.length - offset)
        {
            throw new Exception("the class file is incomplete");
        }
        scope (exit) offset += count;
        return bytes[offset .. offset + count];
    }
    ushort u2()
    {
        ubyte[2] raw = take(2)[0 .. 2];
        return bigEndianToNative!ushort(raw);
    }
    uint u4()
    {
        ubyte[4] raw = take(4)[0 .. 4];
        return bigEndianToNative!uint(raw);
    }
    void skipAttributes()
    {
        foreach (_; 0 .. u2())
        {
            cast(void) take(2);
            cast(void) take(u4());
        }
    }

    try
    {
        if (u4() != 0xCAFEBABE)
        {
            throw new Exception("it is not a compiled Java class");
        }
        cast(void) take(2);
        ushort major = u2();
        if (major > newestMajorVersion)
        {
            throw new Exception("it was compiled for Java " ~ (major - 44).to!string ~
                ", but scripts run on Java 25. Compile it with javac --release 25");
        }
        string[ushort] texts;
        ushort[ushort] classNames;
        ushort count = u2();
        for (ushort index = 1; index < count; ++index)
        {
            ubyte tag = take(1)[0];
            switch (tag)
            {
                case 1:
                    texts[index] = (cast(const(char)[]) take(u2())).idup;
                    break;
                case 7:
                    classNames[index] = u2();
                    break;
                case 8, 16, 19, 20:
                    cast(void) take(2);
                    break;
                case 15:
                    cast(void) take(3);
                    break;
                case 3, 4, 9, 10, 11, 12, 17, 18:
                    cast(void) take(4);
                    break;
                case 5, 6:
                    cast(void) take(8);
                    ++index;
                    break;
                default:
                    throw new Exception("the class file is not valid");
            }
        }
        result.isPublic = (u2() & 0x0001) != 0;
        result.name = texts.get(classNames.get(u2(), 0), null).replace("/", ".");
        if (result.name.length == 0)
        {
            throw new Exception("the class file is not valid");
        }
        cast(void) take(2);
        cast(void) take(2 * u2());
        foreach (_; 0 .. u2())
        {
            cast(void) take(6);
            skipAttributes();
        }
        foreach (_; 0 .. u2())
        {
            ushort access = u2();
            string name = texts.get(u2(), null);
            string descriptor = texts.get(u2(), null);
            skipAttributes();
            enum ushort publicStatic = 0x0009;
            enum ushort native = 0x0100;
            size_t parameters;
            if ((access & (publicStatic | native)) == publicStatic && javaNumberParameters(descriptor, parameters))
            {
                result.methods ~= JavaMethod(name, parameters);
            }
        }
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

/// Counts the parameters of a method descriptor. False when one cannot receive the whole numbers
/// that Blue Lava passes to entry points.
private bool javaNumberParameters(string descriptor, out size_t count)
{
    if (!descriptor.startsWith("("))
    {
        return false;
    }
    descriptor = descriptor[1 .. $];
    while (!descriptor.startsWith(")"))
    {
        size_t length;
        foreach (accepted; ["J", "I", "S", "B", "C", "F", "D", "Ljava/lang/Long;", "Ljava/lang/Integer;",
            "Ljava/lang/Short;", "Ljava/lang/Byte;", "Ljava/lang/Character;", "Ljava/lang/Float;",
            "Ljava/lang/Double;", "Ljava/lang/Number;", "Ljava/lang/Object;"])
        {
            if (descriptor.startsWith(accepted))
            {
                length = accepted.length;
            }
        }
        if (length == 0)
        {
            return false;
        }
        descriptor = descriptor[length .. $];
        ++count;
    }
    return true;
}

/// Checks that `entry`, written as `method` or `Class#method`, names one method of the artifact that
/// Sulfur's Java adapter can call with `parameterCount` numbers.
public bool resolveJavaEntry(const JavaClass[] classes, bool isArchive, string entry, size_t parameterCount,
    out string error)
{
    ptrdiff_t separator = entry.indexOf('#');
    if (separator < 0 && isArchive)
    {
        error = "'" ~ entry ~ "' does not name its class. A JAR needs Class#" ~ entry;
        return false;
    }
    string method = entry[separator + 1 .. $];
    string className = separator < 0 ? classes[0].name : entry[0 .. separator];
    foreach (ref candidate; classes)
    {
        if (candidate.name != className)
        {
            continue;
        }
        if (!candidate.isPublic)
        {
            error = "class " ~ className ~ " is not public";
            return false;
        }
        size_t matches;
        foreach (found; candidate.methods)
        {
            matches += found.name == method && found.parameterCount == parameterCount;
        }
        if (matches == 1)
        {
            return true;
        }
        error = matches == 0
            ? "class " ~ className ~ " has no public static method " ~ method ~ " that takes " ~
                (parameterCount == 0 ? "no arguments" : parameterCount.to!string ~ " numbers")
            : "class " ~ className ~ " has more than one matching method " ~ method;
        return false;
    }
    error = "class " ~ className ~ " is not in the artifact";
    return false;
}

/// Parses an editable shader definition JSON file (`shader/*.json`).
public bool parseShaderDefinitionJson(string jsonText, string fallbackId,
    out ShaderDefinition def, out string error)
{
    def = ShaderDefinition.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Shader definition source file must be a JSON object";
            return false;
        }
        def.identifier = jStr(root, "identifier", fallbackId);
        string kindStr = jStr(root, "kind", "geometry").toLower();
        if (kindStr == "postprocess") def.kind = ShaderKind.postProcess;
        else if (kindStr == "compute") def.kind = ShaderKind.compute;
        else def.kind = ShaderKind.geometry;

        if (auto stages = "stages" in root)
        {
            if (stages.type == JSONType.array)
            {
                foreach (ref stItem; stages.array)
                {
                    ShaderStageProgram sp;
                    string stName = jStr(stItem, "stage", "fragment").toLower();
                    if (stName == "vertex") sp.stage = ShaderStage.vertex;
                    else if (stName == "compute") sp.stage = ShaderStage.compute;
                    else sp.stage = ShaderStage.fragment;
                    sp.program = jStr(stItem, "program");
                    sp.entryPoint = jStr(stItem, "entryPoint", "main");
                    sp.source = jStr(stItem, "source");
                    def.stages ~= sp;
                }
            }
        }
        def.parameterBlockSize = cast(uint) jInt(root, "parameterBlockSize", 0);
        if (auto textures = "textures" in root)
        {
            foreach (item; textures.array)
                def.textures ~= ShaderTextureBinding(jStr(item, "name"), cast(uint) jInt(item, "slot", 0),
                    jStr(item, "defaultTexture"));
        }
        if (auto parms = "parameters" in root)
        {
            if (parms.type == JSONType.array)
            {
                foreach (ref pItem; parms.array)
                {
                    ShaderParameter sp;
                    sp.name = jStr(pItem, "name");
                    string t = jStr(pItem, "type", "float32").toLower();
                    if (t == "int32") sp.type = ShaderParameterType.int32;
                    else if (t == "uint32") sp.type = ShaderParameterType.uint32;
                    else sp.type = ShaderParameterType.float32;
                    sp.offset = cast(uint) jInt(pItem, "offset", 0);
                    sp.count = cast(uint) jInt(pItem, "count", 1);
                    if (auto dvs = "defaultValues" in pItem)
                        if (dvs.type == JSONType.array)
                            foreach (ref d; dvs.array)
                                sp.defaultValues ~= (d.type == JSONType.float_
                                    ? d.floating : cast(double) d.integer);
                    def.parameters ~= sp;
                }
            }
        }
        if (auto comp = "compute" in root)
        {
            if (comp.type == JSONType.object)
            {
                if (auto ls = "localSize" in *comp)
                    if (ls.type == JSONType.array && ls.array.length == 3)
                        for (size_t i = 0; i < 3; ++i)
                            def.compute.localSize[i] = cast(uint) ls.array[i].integer;
                def.compute.sharedMemoryBytes = cast(uint) jInt(*comp, "sharedMemoryBytes", 0);
                def.compute.requiredFeatures = jStrList(*comp, "requiredFeatures");
                if (auto bs = "bindings" in *comp)
                {
                    if (bs.type == JSONType.array)
                    {
                        foreach (ref bItem; bs.array)
                        {
                            ShaderBinding sb;
                            sb.binding = cast(uint) jInt(bItem, "binding", 0);
                            sb.kind = jStr(bItem, "kind", "storageBuffer").toLower() == "uniformbuffer"
                                ? ShaderBindingKind.uniformBuffer : ShaderBindingKind.storageBuffer;
                            string acc = jStr(bItem, "access", "readWrite").toLower();
                            if (acc == "read") sb.access = ShaderBindingAccess.read;
                            else if (acc == "write") sb.access = ShaderBindingAccess.write;
                            else sb.access = ShaderBindingAccess.readWrite;
                            def.compute.bindings ~= sb;
                        }
                    }
                }
            }
        }
        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse shader definition JSON: " ~ ex.msg;
        return false;
    }
}

private bool parseStrictEnum(T)(string raw, out T value, string fieldName, out string error)
{
    string lower = raw.toLower();
    static foreach (member; __traits(allMembers, T))
    {
        if (raw == member || lower == member.toLower())
        {
            value = __traits(getMember, T, member);
            error = null;
            return true;
        }
    }
    error = "Invalid " ~ fieldName ~ " value '" ~ raw ~ "'";
    return false;
}

private const(JSONValue)* lookupAny(const ref JSONValue obj, string primary, string secondary = null)
{
    if (obj.type != JSONType.object)
    {
        return null;
    }
    if (auto p = primary in obj)
    {
        return p;
    }
    if (secondary.length != 0)
    {
        return secondary in obj;
    }
    return null;
}

private bool readOptStr(const ref JSONValue obj, string key, ref string dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type != JSONType.string)
    {
        error = "Field '" ~ key ~ "' must be a string";
        return false;
    }
    dest = p.str;
    return true;
}

private bool readOptBool(const ref JSONValue obj, string key, ref bool dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type == JSONType.true_)
    {
        dest = true;
        return true;
    }
    if (p.type == JSONType.false_)
    {
        dest = false;
        return true;
    }
    error = "Field '" ~ key ~ "' must be a boolean";
    return false;
}

private bool readOptDouble(const ref JSONValue obj, string key, ref double dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type == JSONType.float_)
    {
        dest = p.floating;
        return true;
    }
    if (p.type == JSONType.integer)
    {
        dest = cast(double) p.integer;
        return true;
    }
    if (p.type == JSONType.uinteger)
    {
        dest = cast(double) p.uinteger;
        return true;
    }
    error = "Field '" ~ key ~ "' must be a number";
    return false;
}

private bool readOptInt(const ref JSONValue obj, string key, ref long dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type == JSONType.integer)
    {
        dest = p.integer;
        return true;
    }
    if (p.type == JSONType.uinteger)
    {
        dest = cast(long) p.uinteger;
        return true;
    }
    error = "Field '" ~ key ~ "' must be an integer";
    return false;
}

private bool readOptUlong(const ref JSONValue obj, string key, ref ulong dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type == JSONType.uinteger)
    {
        dest = p.uinteger;
        return true;
    }
    if (p.type == JSONType.integer && p.integer >= 0)
    {
        dest = cast(ulong) p.integer;
        return true;
    }
    error = "Field '" ~ key ~ "' must be a non-negative integer";
    return false;
}

private bool readOptEnum(T)(const ref JSONValue obj, string key, ref T dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type != JSONType.string)
    {
        error = "Field '" ~ key ~ "' must be a string";
        return false;
    }
    return parseStrictEnum!T(p.str, dest, key, error);
}

private bool readOptStrArray(const ref JSONValue obj, string key, ref string[] dest, out string error,
    string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type != JSONType.array)
    {
        error = "Field '" ~ key ~ "' must be an array of strings";
        return false;
    }
    string[] items;
    foreach (ref item; p.array)
    {
        if (item.type != JSONType.string)
        {
            error = "Elements of '" ~ key ~ "' must be strings";
            return false;
        }
        items ~= item.str;
    }
    dest = items;
    return true;
}

private bool parseInputModifierMask(const ref JSONValue val, out uint mask, string fieldName,
    out string error)
{
    mask = 0;
    if (val.type == JSONType.uinteger)
    {
        mask = cast(uint) val.uinteger;
        return true;
    }
    if (val.type == JSONType.integer && val.integer >= 0)
    {
        mask = cast(uint) val.integer;
        return true;
    }
    if (val.type == JSONType.array)
    {
        foreach (ref item; val.array)
        {
            if (item.type != JSONType.string)
            {
                error = "Elements of '" ~ fieldName ~ "' must be modifier names";
                return false;
            }
            InputModifier mod;
            if (!parseStrictEnum!InputModifier(item.str, mod, fieldName, error))
            {
                return false;
            }
            mask |= cast(uint) mod;
        }
        return true;
    }
    error = "Field '" ~ fieldName ~ "' must be an unsigned integer or array of modifier names";
    return false;
}

private bool parseInputControlMatchJson(const ref JSONValue val, out InputControlMatch match,
    string fieldName, out string error)
{
    match = InputControlMatch.init;
    if (val.type == JSONType.string)
    {
        match.control = val.str;
        return true;
    }
    if (val.type != JSONType.object)
    {
        error = "Control match '" ~ fieldName ~ "' must be an object or control name string";
        return false;
    }
    if (!readOptEnum!InputDeviceClassification(val, "deviceClass", match.deviceClass, error) ||
        !readOptStr(val, "persistentDeviceId", match.persistentDeviceId, error) ||
        !readOptEnum!InputControlKind(val, "controlKind", match.controlKind, error) ||
        !readOptStr(val, "control", match.control, error))
    {
        return false;
    }
    ulong meaningVal = match.meaning;
    if (!readOptUlong(val, "meaning", meaningVal, error))
    {
        return false;
    }
    match.meaning = cast(uint) meaningVal;
    if (auto nc = "nativeCode" in val)
    {
        ulong nativeVal = 0;
        if (!readOptUlong(val, "nativeCode", nativeVal, error))
        {
            return false;
        }
        match.hasNativeCode = true;
        match.nativeCode = cast(uint) nativeVal;
    }
    return true;
}

/// Parses an editable input definition JSON file (`input/*.json`) into an `InputDefinitionDocument`.
public bool parseInputDefinitionJson(string jsonText, string fallbackId,
    out InputDefinitionDocument def, out string error)
{
    def = InputDefinitionDocument.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Input definition source file must be a JSON object";
            return false;
        }
        def.identifier = fallbackId;
        if (!readOptStr(root, "identifier", def.identifier, error) ||
            !readOptStr(root, "origin", def.origin, error))
        {
            return false;
        }

        if (auto ctxs = "contexts" in root)
        {
            if (ctxs.type != JSONType.array)
            {
                error = "Field 'contexts' must be an array";
                return false;
            }
            foreach (ref item; ctxs.array)
            {
                if (item.type != JSONType.object)
                {
                    error = "Each entry in 'contexts' must be a JSON object";
                    return false;
                }
                InputContextDefinition ctx;
                long priority = ctx.priority;
                if (!readOptStr(item, "identifier", ctx.identifier, error) ||
                    !readOptStr(item, "displayName", ctx.displayName, error) ||
                    !readOptStr(item, "description", ctx.description, error) ||
                    !readOptInt(item, "priority", priority, error) ||
                    !readOptBool(item, "consumesMatchedInputs", ctx.consumesMatchedInputs, error) ||
                    !readOptBool(item, "blocksLowerContexts", ctx.blocksLowerContexts, error) ||
                    !readOptBool(item, "activeByDefault", ctx.activeByDefault, error) ||
                    !readOptBool(item, "globalContext", ctx.globalContext, error))
                {
                    return false;
                }
                ctx.priority = cast(int) priority;
                def.contexts ~= ctx;
            }
        }

        if (auto acts = "actions" in root)
        {
            if (acts.type != JSONType.array)
            {
                error = "Field 'actions' must be an array";
                return false;
            }
            foreach (ref item; acts.array)
            {
                if (item.type != JSONType.object)
                {
                    error = "Each entry in 'actions' must be a JSON object";
                    return false;
                }
                InputActionDefinition act;
                if (!readOptStr(item, "identifier", act.identifier, error) ||
                    !readOptStr(item, "displayName", act.displayName, error) ||
                    !readOptStr(item, "description", act.description, error) ||
                    !readOptEnum!InputActionValueKind(item, "valueKind", act.valueKind, error) ||
                    !readOptStr(item, "contextIdentifier", act.contextIdentifier, error, "context") ||
                    !readOptBool(item, "globalAction", act.globalAction, error) ||
                    !readOptBool(item, "allowDuringTextInput", act.allowDuringTextInput, error) ||
                    !readOptBool(item, "consumeInput", act.consumeInput, error) ||
                    !readOptBool(item, "enabled", act.enabled, error) ||
                    !readOptDouble(item, "repeatDelaySeconds", act.repeatDelaySeconds, error) ||
                    !readOptDouble(item, "repeatIntervalSeconds", act.repeatIntervalSeconds, error))
                {
                    return false;
                }
                def.actions ~= act;
            }
        }

        if (auto binds = "bindings" in root)
        {
            if (binds.type != JSONType.array)
            {
                error = "Field 'bindings' must be an array";
                return false;
            }
            foreach (ref item; binds.array)
            {
                if (item.type != JSONType.object)
                {
                    error = "Each entry in 'bindings' must be a JSON object";
                    return false;
                }
                InputBindingDefinition b;
                if (!readOptStr(item, "identifier", b.identifier, error) ||
                    !readOptStr(item, "action", b.action, error) ||
                    !readOptStr(item, "context", b.context, error) ||
                    !readOptEnum!InputBindingKind(item, "kind", b.kind, error) ||
                    !readOptEnum!InputBindingAxis(item, "targetAxis", b.targetAxis, error) ||
                    !readOptEnum!InputInterpretation(item, "interpretation", b.interpretation, error) ||
                    !readOptDouble(item, "deadZone", b.deadZone, error) ||
                    !readOptDouble(item, "sensitivity", b.sensitivity, error) ||
                    !readOptDouble(item, "scale", b.scale, error) ||
                    !readOptBool(item, "invert", b.invert, error) ||
                    !readOptDouble(item, "activationThreshold", b.activationThreshold, error) ||
                    !readOptBool(item, "repeatEnabled", b.repeatEnabled, error) ||
                    !readOptDouble(item, "repeatDelaySeconds", b.repeatDelaySeconds, error) ||
                    !readOptDouble(item, "repeatIntervalSeconds", b.repeatIntervalSeconds, error) ||
                    !readOptBool(item, "normalizeComposite", b.normalizeComposite, error) ||
                    !readOptBool(item, "allowRebind", b.allowRebind, error) ||
                    !readOptStr(item, "sourceOrigin", b.sourceOrigin, error))
                {
                    return false;
                }
                if (auto p = "primary" in item)
                {
                    if (!parseInputControlMatchJson(*p, b.primary, "primary", error))
                        return false;
                }
                if (auto p = "negative" in item)
                {
                    if (!parseInputControlMatchJson(*p, b.negative, "negative", error))
                        return false;
                }
                if (auto p = "up" in item)
                {
                    if (!parseInputControlMatchJson(*p, b.up, "up", error))
                        return false;
                }
                if (auto p = "down" in item)
                {
                    if (!parseInputControlMatchJson(*p, b.down, "down", error))
                        return false;
                }
                if (auto p = "left" in item)
                {
                    if (!parseInputControlMatchJson(*p, b.left, "left", error))
                        return false;
                }
                if (auto p = "right" in item)
                {
                    if (!parseInputControlMatchJson(*p, b.right, "right", error))
                        return false;
                }
                if (auto p = "chordControls" in item)
                {
                    if (p.type != JSONType.array)
                    {
                        error = "Field 'chordControls' must be an array";
                        return false;
                    }
                    foreach (ref ch; p.array)
                    {
                        InputControlMatch cm;
                        if (!parseInputControlMatchJson(ch, cm, "chordControls", error))
                            return false;
                        b.chordControls ~= cm;
                    }
                }
                if (auto p = "requiredModifiers" in item)
                {
                    if (!parseInputModifierMask(*p, b.requiredModifiers, "requiredModifiers", error))
                        return false;
                }
                if (auto p = "forbiddenModifiers" in item)
                {
                    if (!parseInputModifierMask(*p, b.forbiddenModifiers, "forbiddenModifiers", error))
                        return false;
                }
                def.bindings ~= b;
            }
        }

        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse input definition JSON: " ~ ex.msg;
        return false;
    }
}

private bool parseUiSizeJson(const ref JSONValue val, out UiSize size, string fieldName, out string error)
{
    size = UiSize.init;
    if (val.type == JSONType.float_ || val.type == JSONType.integer || val.type == JSONType.uinteger)
    {
        size.mode = UiSizeMode.fixed;
        size.value = val.type == JSONType.float_ ? val.floating
            : (val.type == JSONType.uinteger ? cast(double) val.uinteger : cast(double) val.integer);
        return true;
    }
    if (val.type != JSONType.object)
    {
        error = "Field '" ~ fieldName ~ "' must be a size object or number";
        return false;
    }
    return readOptEnum!UiSizeMode(val, "mode", size.mode, error) &&
        readOptDouble(val, "value", size.value, error);
}

private bool parseUiControlArrayJson(const ref JSONValue obj, string key, ref UiControlDescription[] dest,
    out string error, string aliasKey = null)
{
    auto p = lookupAny(obj, key, aliasKey);
    if (p is null)
    {
        return true;
    }
    if (p.type != JSONType.array)
    {
        error = "Field '" ~ key ~ "' must be an array of UI controls";
        return false;
    }
    foreach (ref childVal; p.array)
    {
        UiControlDescription child;
        if (!parseUiControlJson(childVal, child, error))
        {
            return false;
        }
        dest ~= child;
    }
    return true;
}

/// Parses a UI color written as `#rrggbb`, `#rrggbbaa` or an array of three or four components in [0, 1].
private bool parseUiColorJson(const ref JSONValue value, out UiColor color, string fieldName, out string error)
{
    import std.conv : ConvException, parse;

    if (value.type == JSONType.string)
    {
        string hex = value.str;
        if (hex.length > 0 && hex[0] == '#' && (hex.length == 7 || hex.length == 9))
        {
            try
            {
                float component(size_t index)
                {
                    string digits = hex[1 + 2 * index .. 3 + 2 * index];
                    return parse!ubyte(digits, 16) / 255.0f;
                }
                color = UiColor(component(0), component(1), component(2), hex.length == 9 ? component(3) : 1.0f);
                return true;
            }
            catch (ConvException)
            {
            }
        }
    }
    else if (value.type == JSONType.array && (value.array.length == 3 || value.array.length == 4))
    {
        float[4] components = [0, 0, 0, 1];
        foreach (index, ref item; value.array)
        {
            if (item.type == JSONType.float_)
                components[index] = cast(float) item.floating;
            else if (item.type == JSONType.integer)
                components[index] = cast(float) item.integer;
            else if (item.type == JSONType.uinteger)
                components[index] = cast(float) item.uinteger;
            else
                goto invalid;
        }
        color = UiColor(components[0], components[1], components[2], components[3]);
        return true;
    }
invalid:
    error = "Field '" ~ fieldName ~ "' must be a #rrggbb or #rrggbbaa color or an array of 3 or 4 numbers";
    return false;
}

/// Reads a control style: a variant and per-state background, text, font size, padding, font and text
/// shadow overrides.
private bool parseUiStyleJson(const ref JSONValue style, string field, ref UiStyle result, out string error)
{
    if (style.type != JSONType.object)
    {
        error = "Field '" ~ field ~ "' must be an object";
        return false;
    }
    if (!readOptEnum!UiStyleVariant(style, "variant", result.variant, error))
        return false;
    if (auto states = "states" in style)
    {
        if (states.type != JSONType.array)
        {
            error = "Field '" ~ field ~ ".states' must be an array";
            return false;
        }
        foreach (ref item; states.array)
        {
            if (item.type != JSONType.object)
            {
                error = "Each style state must be an object";
                return false;
            }
            UiStyleStateOverride state;
            if (!readOptEnum!UiVisualState(item, "state", state.state, error))
                return false;
            if (auto text = "text" in item)
            {
                if (!parseUiColorJson(*text, state.text, field ~ ".states.text", error))
                    return false;
                state.fields |= UiStyleField.text;
            }
            if (auto background = "background" in item)
            {
                if (!parseUiColorJson(*background, state.background, field ~ ".states.background", error))
                    return false;
                state.fields |= UiStyleField.background;
            }
            if (auto border = "border" in item)
            {
                if (!parseUiColorJson(*border, state.border, field ~ ".states.border", error))
                {
                    return false;
                }
                state.fields |= UiStyleField.border;
            }
            if (auto focus = "focus" in item)
            {
                if (!parseUiColorJson(*focus, state.focus, field ~ ".states.focus", error))
                {
                    return false;
                }
                state.fields |= UiStyleField.focus;
            }
            if ("fontSize" in item)
            {
                if (!readOptDouble(item, "fontSize", state.fontSize, error))
                    return false;
                state.fields |= UiStyleField.fontSize;
            }
            if ("paddingX" in item || "paddingY" in item)
            {
                if (!readOptDouble(item, "paddingX", state.paddingX, error) ||
                    !readOptDouble(item, "paddingY", state.paddingY, error))
                    return false;
                state.fields |= UiStyleField.padding;
            }
            if ("font" in item)
            {
                if (!readOptStr(item, "font", state.font, error))
                    return false;
                state.fields |= UiStyleField.font;
            }
            if (auto shadow = "textShadow" in item)
            {
                if (shadow.type != JSONType.object)
                {
                    error = "Field '" ~ field ~ ".states.textShadow' must be an object";
                    return false;
                }
                if (auto color = "color" in *shadow)
                {
                    if (!parseUiColorJson(*color, state.textShadowColor, field ~ ".states.textShadow.color", error))
                        return false;
                }
                if (!readOptDouble(*shadow, "offsetX", state.textShadowOffsetX, error) ||
                    !readOptDouble(*shadow, "offsetY", state.textShadowOffsetY, error) ||
                    !readOptDouble(*shadow, "blur", state.textShadowBlur, error))
                    return false;
                state.fields |= UiStyleField.textShadow;
            }
            result.states ~= state;
        }
    }
    return true;
}

private bool readUiStackingOrder(const ref JSONValue obj, ref UiControlDescription c, out string error)
{
    if (("stackingOrder" in obj) is null)
    {
        return true;
    }
    long order;
    if (!readOptInt(obj, "stackingOrder", order, error))
    {
        return false;
    }
    if (!validUiStackingOrder(order))
    {
        error = "Field 'stackingOrder' must be from " ~ to!string(-uiStackingOrderLimit) ~ " to " ~
            to!string(uiStackingOrderLimit);
        return false;
    }
    c.hasStackingOrder = true;
    c.stackingOrder = cast(int) order;
    return true;
}

private bool parseUiControlJson(const ref JSONValue obj, out UiControlDescription c, out string error)
{
    c = UiControlDescription.init;
    if (obj.type != JSONType.object)
    {
        error = "UI control description must be a JSON object";
        return false;
    }
    auto kindPtr = "kind" in obj;
    if (kindPtr is null || kindPtr.type != JSONType.string)
    {
        error = "UI control requires a string 'kind' field";
        return false;
    }
    if (!parseStrictEnum!UiControlKind(kindPtr.str, c.kind, "kind", error))
    {
        return false;
    }

    if (!readOptStr(obj, "identifier", c.identifier, error, "id") ||
        !readOptStr(obj, "text", c.text, error) ||
        !readOptStr(obj, "icon", c.icon, error) ||
        !readOptDouble(obj, "iconWidth", c.iconWidth, error) ||
        !readOptDouble(obj, "iconHeight", c.iconHeight, error) ||
        !readOptStr(obj, "image", c.image, error) ||
        !readOptStr(obj, "skin", c.skin, error) ||
        !readOptBool(obj, "enabled", c.enabled, error) ||
        !readOptBool(obj, "visible", c.visible, error) ||
        !readOptBool(obj, "selected", c.selected, error) ||
        !readUiStackingOrder(obj, c, error) ||
        !readOptDouble(obj, "gap", c.gap, error) ||
        !readOptDouble(obj, "padding", c.padding, error) ||
        !readOptDouble(obj, "minWidth", c.minWidth, error) ||
        !readOptDouble(obj, "minHeight", c.minHeight, error) ||
        !readOptDouble(obj, "maxWidth", c.maxWidth, error) ||
        !readOptDouble(obj, "maxHeight", c.maxHeight, error) ||
        !readOptEnum!UiAlignment(obj, "paneHorizontal", c.paneHorizontal, error) ||
        !readOptEnum!UiAlignment(obj, "paneVertical", c.paneVertical, error) ||
        !readOptDouble(obj, "minimum", c.minimum, error, "min") ||
        !readOptDouble(obj, "maximum", c.maximum, error, "max") ||
        !readOptDouble(obj, "step", c.step, error) ||
        !readOptDouble(obj, "value", c.value, error, "val") ||
        !readOptBool(obj, "connectedButtons", c.connectedButtons, error, "connected") ||
        !readOptBool(obj, "isCard", c.isCard, error, "card") ||
        !readOptEnum!UiOverflow(obj, "overflow", c.overflow, error) ||
        !readOptBool(obj, "toggle", c.toggle, error) ||
        !readOptBool(obj, "defaultAction", c.defaultAction, error) ||
        !readOptStr(obj, "selectionGroup", c.selectionGroup, error, "group") ||
        !readOptBool(obj, "threeState", c.threeState, error) ||
        !readOptStr(obj, "accessibilityName", c.accessibilityName, error, "a11yName") ||
        !readOptStr(obj, "accessibilityDescription", c.accessibilityDescription, error, "a11yDesc"))
    {
        return false;
    }

    if (auto skins = "skins" in obj)
    {
        if (skins.type != JSONType.array)
        {
            error = "Field 'skins' must be an array";
            return false;
        }
        foreach (ref item; skins.array)
        {
            if (item.type != JSONType.object)
            {
                error = "Each skin must be an object";
                return false;
            }
            UiSkinDescription skin;
            if (!readOptEnum!UiArtworkLayer(item, "layer", skin.layer, error) ||
                !readOptEnum!UiArtworkAppearance(item, "appearance", skin.appearance, error) ||
                !readOptBool(item, "selected", skin.selected, error) ||
                !readOptStr(item, "resource", skin.resource, error) ||
                !readOptStr(item, "elementId", skin.elementId, error) ||
                !readOptEnum!UiSkinSizing(item, "sizing", skin.sizing, error))
                return false;
            if (skin.resource.length == 0)
            {
                error = "Each skin requires a resource reference";
                return false;
            }
            if (auto insets = "nineSlice" in item)
            {
                if (insets.type != JSONType.object)
                {
                    error = "Field 'nineSlice' must be an object";
                    return false;
                }
                if (!readOptDouble(*insets, "left", skin.nineSlice.left, error) ||
                    !readOptDouble(*insets, "top", skin.nineSlice.top, error) ||
                    !readOptDouble(*insets, "right", skin.nineSlice.right, error) ||
                    !readOptDouble(*insets, "bottom", skin.nineSlice.bottom, error))
                    return false;
            }
            c.skins ~= skin;
        }
    }

    if (auto style = "style" in obj)
    {
        // A style with just text overrides must retain Sulfur's default label variant.
        if (c.kind == UiControlKind.label)
            c.style.variant = UiStyleVariant.flat;
        if (!parseUiStyleJson(*style, "style", c.style, error))
            return false;
        c.hasStyle = true;
    }

    if (auto motion = "motion" in obj)
    {
        if (motion.type != JSONType.object)
        {
            error = "Field 'motion' must be a JSON object";
            return false;
        }
        c.motion.enabled = true;
        if (!readOptDouble(*motion, "startX", c.motion.startX, error) ||
            !readOptDouble(*motion, "startY", c.motion.startY, error) ||
            !readOptDouble(*motion, "endX", c.motion.endX, error) ||
            !readOptDouble(*motion, "endY", c.motion.endY, error) ||
            !readOptDouble(*motion, "duration", c.motion.duration, error) ||
            !readOptEnum!UiMotionRepeat(*motion, "repeat", c.motion.repeat, error))
        {
            return false;
        }
        if (!c.motion.valid())
        {
            error = "Motion needs finite positions and a positive duration in seconds";
            return false;
        }
    }

    if (auto p = "placement" in obj)
    {
        if (p.type != JSONType.object)
        {
            error = "Field 'placement' must be a JSON object";
            return false;
        }
        if (auto w = lookupAny(*p, "width", "w"))
        {
            if (!parseUiSizeJson(*w, c.placement.width, "placement.width", error))
                return false;
        }
        if (auto h = lookupAny(*p, "height", "h"))
        {
            if (!parseUiSizeJson(*h, c.placement.height, "placement.height", error))
                return false;
        }
        if (!readOptBool(*p, "absolute", c.placement.absolute, error, "abs") ||
            !readOptDouble(*p, "x", c.placement.x, error) ||
            !readOptDouble(*p, "y", c.placement.y, error) ||
            !readOptDouble(*p, "shrink", c.placement.shrink, error) ||
            !readOptBool(*p, "reserveHidden", c.placement.reserveHidden, error))
        {
            return false;
        }
        if (auto ah = lookupAny(*p, "horizontal", "ah"))
        {
            if (ah.type != JSONType.string)
            {
                error = "Field 'placement.horizontal' must be a string";
                return false;
            }
            if (!parseStrictEnum!UiAlignment(ah.str, c.placement.horizontal, "placement.horizontal", error))
                return false;
            c.placement.alignHorizontal = true;
        }
        if (auto av = lookupAny(*p, "vertical", "av"))
        {
            if (av.type != JSONType.string)
            {
                error = "Field 'placement.vertical' must be a string";
                return false;
            }
            if (!parseStrictEnum!UiAlignment(av.str, c.placement.vertical, "placement.vertical", error))
                return false;
            c.placement.alignVertical = true;
        }
    }

    if (auto sl = "slider" in obj)
    {
        if (sl.type != JSONType.object)
        {
            error = "Field 'slider' must be a JSON object";
            return false;
        }
        ulong ticks = c.tickCount;
        if (!readOptEnum!UiSliderOrientation(*sl, "orientation", c.sliderOrientation, error, "sliderOrientation") ||
            !readOptBool(*sl, "reversed", c.reversed, error) ||
            !readOptEnum!UiSliderUpdateMode(*sl, "updateMode", c.sliderUpdateMode, error, "sliderUpdateMode") ||
            !readOptEnum!UiSliderTrackClick(*sl, "trackClick", c.sliderTrackClick, error, "sliderTrackClick") ||
            !readOptUlong(*sl, "tickCount", ticks, error, "ticks") ||
            !readOptBool(*sl, "tickLabels", c.tickLabels, error) ||
            !readOptBool(*sl, "showValueDisplay", c.showValueDisplay, error, "showValue"))
        {
            return false;
        }
        c.tickCount = cast(uint) ticks;
        if ("trackThickness" in *sl || "handleWidth" in *sl || "handleHeight" in *sl)
        {
            if (!readOptDouble(*sl, "trackThickness", c.sliderGeometry.trackThickness, error) ||
                !readOptDouble(*sl, "handleWidth", c.sliderGeometry.handleWidth, error) ||
                !readOptDouble(*sl, "handleHeight", c.sliderGeometry.handleHeight, error))
                return false;
            c.hasSliderGeometry = true;
        }
    }

    if (auto cb = "checkbox" in obj)
    {
        if (cb.type != JSONType.object)
        {
            error = "Field 'checkbox' must be a JSON object";
            return false;
        }
        if (!readOptDouble(*cb, "indicatorWidth", c.indicatorGeometry.width, error) ||
            !readOptDouble(*cb, "indicatorHeight", c.indicatorGeometry.height, error) ||
            !readOptDouble(*cb, "indicatorRadius", c.indicatorGeometry.radius, error) ||
            !readOptDouble(*cb, "indicatorBorderWidth", c.indicatorGeometry.borderWidth, error) ||
            !readOptDouble(*cb, "indicatorGap", c.indicatorGeometry.gap, error) ||
            !readOptDouble(*cb, "markWidth", c.indicatorGeometry.markWidth, error))
            return false;
        c.hasIndicatorGeometry = true;
    }

    if (auto tf = "textField" in obj)
    {
        if (tf.type != JSONType.object)
        {
            error = "Field 'textField' must be a JSON object";
            return false;
        }
        ulong maxChars = c.textField.maxCharacters;
        if (!readOptBool(*tf, "multiline", c.textField.multiline, error) ||
            !readOptBool(*tf, "readOnly", c.textField.readOnly, error) ||
            !readOptUlong(*tf, "maxCharacters", maxChars, error, "maxChars") ||
            !readOptStr(*tf, "placeholder", c.textField.placeholder, error) ||
            !readOptEnum!UiTextWrap(*tf, "wrap", c.textField.wrap, error) ||
            !readOptEnum!UiTextPurpose(*tf, "purpose", c.textField.purpose, error) ||
            !readOptBool(*tf, "password", c.textField.password, error))
        {
            return false;
        }
        c.textField.maxCharacters = cast(size_t) maxChars;
    }

    if (auto dd = "dropdown" in obj)
    {
        if (dd.type != JSONType.object)
        {
            error = "Field 'dropdown' must be a JSON object";
            return false;
        }
        if (!readOptEnum!UiDropdownKind(*dd, "kind", c.dropdownKind, error, "dropdownKind") ||
            !readOptBool(*dd, "allowEmptySelection", c.allowEmptySelection, error, "allowEmpty") ||
            !readOptBool(*dd, "allowCustomValue", c.allowCustomValue, error, "allowCustom") ||
            !readOptBool(*dd, "asyncItems", c.asyncItems, error, "async") ||
            !readOptUlong(*dd, "selectedItemId", c.selectedItemId, error, "selected"))
        {
            return false;
        }
        if (auto itemStyle = "itemStyle" in *dd)
        {
            if (!parseUiStyleJson(*itemStyle, "dropdown.itemStyle", c.dropdownItemStyle, error))
                return false;
            c.hasDropdownItemStyle = true;
        }
        if (auto items = lookupAny(*dd, "items", "dropdownItems"))
        {
            if (items.type != JSONType.array)
            {
                error = "Field 'dropdown.items' must be an array";
                return false;
            }
            foreach (ref it; items.array)
            {
                if (it.type != JSONType.object)
                {
                    error = "Each dropdown item must be a JSON object";
                    return false;
                }
                UiDropdownItem di;
                ulong flags = 0;
                if (!readOptUlong(it, "id", di.id, error) ||
                    !readOptUlong(it, "parentId", di.parentId, error, "parent") ||
                    !readOptUlong(it, "value", di.value, error) ||
                    !readOptStr(it, "label", di.label, error) ||
                    !readOptStr(it, "shortcut", di.shortcut, error) ||
                    !readOptStr(it, "icon", di.icon, error) ||
                    !readOptUlong(it, "flags", flags, error))
                {
                    return false;
                }
                di.flags = cast(uint) flags;
                c.dropdownItems ~= di;
            }
        }
    }

    if (auto md = "modal" in obj)
    {
        if (md.type != JSONType.object)
        {
            error = "Field 'modal' must be a JSON object";
            return false;
        }
        if (!readOptEnum!UiModalVariant(*md, "variant", c.modal.variant, error) ||
            !readOptStr(*md, "title", c.modal.title, error) ||
            !readOptStr(*md, "text", c.modal.text, error) ||
            !readOptBool(*md, "blocking", c.modal.blocking, error) ||
            !readOptBool(*md, "passive", c.modal.passive, error) ||
            !readOptBool(*md, "dimBackground", c.modal.dimBackground, error, "dim") ||
            !readOptBool(*md, "openInitially", c.modal.openInitially, error, "open") ||
            !readOptEnum!UiModalPosition(*md, "position", c.modal.position, error, "pos") ||
            !readOptStr(*md, "anchor", c.modalAnchorControl, error, "modalAnchorControl"))
        {
            return false;
        }
        if (auto acts = lookupAny(*md, "actions", "modalActions"))
        {
            if (acts.type != JSONType.array)
            {
                error = "Field 'modal.actions' must be an array";
                return false;
            }
            foreach (ref a; acts.array)
            {
                if (a.type != JSONType.object)
                {
                    error = "Each modal action must be a JSON object";
                    return false;
                }
                UiModalActionDescription ma;
                if (!readOptUlong(a, "id", ma.id, error) ||
                    !readOptStr(a, "label", ma.label, error) ||
                    !readOptBool(a, "defaultAction", ma.defaultAction, error, "default") ||
                    !readOptBool(a, "cancel", ma.cancel, error) ||
                    !readOptBool(a, "closes", ma.closes, error))
                {
                    return false;
                }
                c.modalActions ~= ma;
            }
        }
    }

    if (auto col = "collection" in obj)
    {
        if (col.type != JSONType.object)
        {
            error = "Field 'collection' must be a JSON object";
            return false;
        }
        if (!readOptBool(*col, "tree", c.collection.tree, error) ||
            !readOptBool(*col, "horizontal", c.collection.horizontal, error) ||
            !readOptBool(*col, "multiple", c.collection.multiple, error) ||
            !readOptBool(*col, "allowEmpty", c.collection.allowEmpty, error) ||
            !readOptBool(*col, "dragReorder", c.collection.dragReorder, error))
        {
            return false;
        }
        if (auto items = lookupAny(*col, "items", "collectionItems"))
        {
            if (items.type != JSONType.array)
            {
                error = "Field 'collection.items' must be an array";
                return false;
            }
            foreach (ref it; items.array)
            {
                if (it.type != JSONType.object)
                {
                    error = "Each collection item must be a JSON object";
                    return false;
                }
                UiCollectionItem ci;
                ulong flags = 0;
                if (!readOptUlong(it, "id", ci.id, error) ||
                    !readOptUlong(it, "parentId", ci.parentId, error, "parent") ||
                    !readOptStr(it, "text", ci.text, error) ||
                    !readOptUlong(it, "flags", flags, error))
                {
                    return false;
                }
                ci.flags = cast(uint) flags;
                c.collectionItems ~= ci;
            }
        }
    }

    if (auto pr = "progress" in obj)
    {
        if (pr.type != JSONType.object)
        {
            error = "Field 'progress' must be a JSON object";
            return false;
        }
        if (!readOptEnum!UiProgressMode(*pr, "mode", c.progress.mode, error) ||
            !readOptEnum!UiProgressState(*pr, "state", c.progress.state, error) ||
            !readOptDouble(*pr, "minimum", c.progress.minimum, error, "min") ||
            !readOptDouble(*pr, "maximum", c.progress.maximum, error, "max") ||
            !readOptDouble(*pr, "value", c.progress.value, error, "val") ||
            !readOptBool(*pr, "running", c.progress.running, error))
        {
            return false;
        }
    }

    if (auto tb = "tabs" in obj)
    {
        if (tb.type != JSONType.object)
        {
            error = "Field 'tabs' must be a JSON object";
            return false;
        }
        if (!readOptEnum!UiPaneEdge(*tb, "edge", c.tabs.edge, error))
        {
            return false;
        }
        if (auto items = lookupAny(*tb, "items", "tabItems"))
        {
            if (items.type != JSONType.array)
            {
                error = "Field 'tabs.items' must be an array";
                return false;
            }
            foreach (ref it; items.array)
            {
                if (it.type != JSONType.object)
                {
                    error = "Each tab item must be a JSON object";
                    return false;
                }
                UiTabItemConfig ti;
                if (!readOptStr(it, "label", ti.label, error) ||
                    !readOptStr(it, "icon", ti.icon, error) ||
                    !readOptBool(it, "disabled", ti.disabled, error) ||
                    !readOptBool(it, "closable", ti.closable, error))
                {
                    return false;
                }
                c.tabItems ~= ti;
            }
        }
    }

    if (auto sp = "splitter" in obj)
    {
        if (sp.type != JSONType.object)
        {
            error = "Field 'splitter' must be a JSON object";
            return false;
        }
        if (!readOptStr(*sp, "first", c.splitterFirst, error, "splitterFirst") ||
            !readOptStr(*sp, "second", c.splitterSecond, error, "splitterSecond") ||
            !readOptBool(*sp, "collapsible", c.splitter.collapsible, error))
        {
            return false;
        }
    }

    if (auto sb = "scrollbar" in obj)
    {
        if (sb.type != JSONType.object)
        {
            error = "Field 'scrollbar' must be a JSON object";
            return false;
        }
        if (!readOptBool(*sb, "vertical", c.scrollbarVertical, error, "scrollbarVertical") ||
            !readOptStr(*sb, "target", c.scrollbarTarget, error, "scrollbarTarget"))
        {
            return false;
        }
    }

    return parseUiControlArrayJson(obj, "children", c.children, error) &&
        parseUiControlArrayJson(obj, "modalHeader", c.modalHeader, error, "header") &&
        parseUiControlArrayJson(obj, "modalBody", c.modalBody, error, "body") &&
        parseUiControlArrayJson(obj, "modalFooter", c.modalFooter, error, "footer");
}

private bool parseUiDefinitionValueJson(const ref JSONValue val, out UiDefinitionValue outVal,
    out string error)
{
    outVal = UiDefinitionValue.init;
    if (val.type == JSONType.true_ || val.type == JSONType.false_)
    {
        outVal.kind = UiDefinitionValueKind.boolean;
        outVal.booleanValue = val.type == JSONType.true_;
        return true;
    }
    if (val.type == JSONType.integer)
    {
        outVal.kind = UiDefinitionValueKind.signedInteger;
        outVal.signedValue = val.integer;
        return true;
    }
    if (val.type == JSONType.uinteger)
    {
        outVal.kind = UiDefinitionValueKind.unsignedInteger;
        outVal.unsignedValue = val.uinteger;
        return true;
    }
    if (val.type == JSONType.float_)
    {
        outVal.kind = UiDefinitionValueKind.floatingPoint;
        outVal.floatingValue = val.floating;
        return true;
    }
    if (val.type == JSONType.string)
    {
        outVal.kind = UiDefinitionValueKind.stringValue;
        outVal.stringValue = val.str;
        return true;
    }
    if (val.type != JSONType.object)
    {
        error = "Field 'activationValue' must be a primitive value or typed {kind, value} object";
        return false;
    }
    if (!readOptEnum!UiDefinitionValueKind(val, "kind", outVal.kind, error))
    {
        return false;
    }
    final switch (outVal.kind)
    {
        case UiDefinitionValueKind.none:
            return true;
        case UiDefinitionValueKind.boolean:
            return readOptBool(val, "value", outVal.booleanValue, error, "val");
        case UiDefinitionValueKind.signedInteger:
            return readOptInt(val, "value", outVal.signedValue, error, "val");
        case UiDefinitionValueKind.unsignedInteger:
            return readOptUlong(val, "value", outVal.unsignedValue, error, "val");
        case UiDefinitionValueKind.floatingPoint:
            return readOptDouble(val, "value", outVal.floatingValue, error, "val");
        case UiDefinitionValueKind.stringValue:
        case UiDefinitionValueKind.enumeration:
            return readOptStr(val, "value", outVal.stringValue, error, "val");
    }
}

/// Project themes are authoring inputs. Resolve them before parsing a screen so the same
/// ordinary UiDefinition, including its asset references, works in every Player.
public string projectThemePath(string screen, string name)
{
    import std.ascii : isAlphaNum;
    import std.exception : enforce;
    import std.path : baseName, buildPath, dirName;
    enforce(name.length && name.length <= 80, "Enter a theme name of 1 to 80 characters.");
    foreach (c; name) enforce(isAlphaNum(c) || c == '-' || c == '_', "Use letters, numbers, - or _ in theme names.");
    auto folder = dirName(screen);
    while (baseName(folder) != "ui" && folder != dirName(folder)) folder = dirName(folder);
    enforce(baseName(folder) == "ui", "A project theme needs a screen in ui/.");
    return buildPath(dirName(folder), ".bluelava", "themes", name ~ ".json");
}

public enum themeKeys = ["style", "padding", "gap", "skin", "skins"];

private string slot(JSONValue item, bool artwork)
{
    if (!artwork) return "state" in item ? item["state"].str : "normal";
    return ("layer" in item ? item["layer"].str : "background") ~ "/" ~
        ("appearance" in item ? item["appearance"].str : "normal") ~
        ("selected" in item && item["selected"].boolean ? "/selected" : "");
}

private JSONValue mergeSlots(JSONValue[] base, JSONValue[] edits, bool artwork)
{
    JSONValue[] result;
    foreach (item; base ~ edits)
    {
        string id = slot(item, artwork);
        bool replaced;
        foreach (ref prior; result)
        {
            if (slot(prior, artwork) != id) continue;
            if (artwork) prior = item;
            else foreach (key, value; item.object) prior.object[key] = value;
            replaced = true;
            break;
        }
        if (!replaced) result ~= item;
    }
    return JSONValue(result);
}

/// Merge only visual fields. Never share identity, layout coordinates, text, actions or children.
public void overlayAppearance(ref JSONValue target, JSONValue layer)
{
    import std.exception : enforce;
    enforce(layer.type == JSONType.object, "A theme rule must be an object.");
    foreach (key; themeKeys)
    {
        auto source = key in layer;
        if (source is null) continue;
        // Copy before mutation so one control's local overrides cannot change another's defaults.
        auto value = parseJSON(source.toString());
        if (key == "style")
        {
            if (!("style" in target)) target.object["style"] = parseJSON("{}");
            foreach (field, setting; value.object)
            {
                auto style = &target["style"];
                if (field == "states")
                    setting = mergeSlots("states" in *style ? (*style)["states"].array : null, setting.array, false);
                style.object[field] = setting;
            }
        }
        else if (key == "skins")
            target.object[key] = mergeSlots(key in target ? target[key].array : null, value.array, true);
        else target.object[key] = value;
    }
}

public JSONValue inheritedAppearance(JSONValue theme, string kind, string variant)
{
    auto result = parseJSON("{}");
    if (auto rule = kind in theme)
    {
        if (auto defaults = "defaults" in *rule) overlayAppearance(result, *defaults);
        if (variant.length && "variants" in *rule)
            if (auto style = variant in (*rule)["variants"]) overlayAppearance(result, *style);
    }
    return result;
}

private void resolveAppearance(ref JSONValue control, JSONValue theme)
{
    string variant = "themeVariant" in control ? control["themeVariant"].str : "";
    auto appearance = inheritedAppearance(theme, control["kind"].str, variant);
    if (appearance.object.length)
    {
        overlayAppearance(appearance, control);
        foreach (key, value; appearance.object) control.object[key] = value;
    }
    if (auto children = "children" in control)
        foreach (ref child; children.array) resolveAppearance(child, theme);
}

public string screenThemeSource(string path, JSONValue screen)
{
    import std.file : readText;
    if (auto name = "projectTheme" in screen)
        return readText(projectThemePath(path, name.str));
    return null;
}

/// Parses an editable UI definition, resolving project styles relative to the source screen.
public bool parseUiDefinitionJson(string jsonText, string fallbackId,
    out UiDefinition def, out string error, string screenPath = null)
{
    def = UiDefinition.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "UI definition source file must be a JSON object";
            return false;
        }
        if ("projectTheme" in root)
        {
            auto theme = parseJSON(screenThemeSource(screenPath, root));
            resolveAppearance(root["root"], theme);
        }
        def.identifier = fallbackId;
        if (!readOptStr(root, "identifier", def.identifier, error, "id") ||
            !readOptStr(root, "displayName", def.displayName, error) ||
            !readOptStr(root, "description", def.description, error) ||
            !readOptStr(root, "theme", def.theme, error) ||
            !readOptStr(root, "domainIdentifier", def.domainIdentifier, error, "domain") ||
            !readOptStr(root, "presentationIdentifier", def.presentationIdentifier, error, "presentation") ||
            !readOptStrArray(root, "scripts", def.scripts, error))
        {
            return false;
        }

        if (auto scaling = "scaling" in root)
        {
            if (scaling.type != JSONType.object)
            {
                error = "Field 'scaling' must be an object";
                return false;
            }
            if (!readOptDouble(*scaling, "referenceWidth", def.scaling.referenceWidth, error) ||
                !readOptDouble(*scaling, "referenceHeight", def.scaling.referenceHeight, error) ||
                !readOptEnum!UiScaleMode(*scaling, "mode", def.scaling.mode, error))
                return false;
            def.scaling.enabled = true;
            if (!validUiScaling(def.scaling))
            {
                error = "Field 'scaling' needs a positive referenceWidth and referenceHeight";
                return false;
            }
        }

        if (auto ambientSounds = "ambientSounds" in root)
        {
            if (ambientSounds.type != JSONType.array)
            {
                error = "Field 'ambientSounds' must be an array";
                return false;
            }
            foreach (ref item; ambientSounds.array)
            {
                if (item.type != JSONType.object)
                {
                    error = "Each ambient sound must be a JSON object";
                    return false;
                }
                UiAmbientSound sound;
                if (!readOptStr(item, "resource", sound.resource, error) ||
                    !readOptDouble(item, "minIntervalSeconds", sound.minIntervalSeconds, error) ||
                    !readOptDouble(item, "maxIntervalSeconds", sound.maxIntervalSeconds, error))
                {
                    return false;
                }
                if (!validUiAmbientSound(sound))
                {
                    error = "Each ambient sound requires a valid @audio: resource and finite interval with 0 <= min <= max and max > 0";
                    return false;
                }
                def.ambientSounds ~= sound;
            }
        }

        auto rootCtrl = "root" in root;
        if (rootCtrl is null)
        {
            error = "UI definition requires a 'root' control object";
            return false;
        }
        if (!parseUiControlJson(*rootCtrl, def.root, error))
        {
            return false;
        }
        if (def.root.hasStackingOrder && ("stackingOrder" in root) !is null)
        {
            error = "Set 'stackingOrder' on the UI definition or on its root control, not both";
            return false;
        }
        if (!readUiStackingOrder(root, def.root, error))
        {
            return false;
        }

        if (auto grps = lookupAny(root, "selectionGroups", "groups"))
        {
            if (grps.type != JSONType.array)
            {
                error = "Field 'selectionGroups' must be an array";
                return false;
            }
            foreach (ref gd; grps.array)
            {
                if (gd.type != JSONType.object)
                {
                    error = "Each selection group must be a JSON object";
                    return false;
                }
                UiSelectionGroupDescription g;
                if (!readOptStr(gd, "identifier", g.identifier, error, "id") ||
                    !readOptEnum!UiSelectionPolicy(gd, "policy", g.policy, error) ||
                    !readOptBool(gd, "multiple", g.multiple, error) ||
                    !readOptEnum!UiSelectionArrows(gd, "navigationArrows", g.navigationArrows, error) ||
                    !readOptBool(gd, "wrapNavigation", g.wrapNavigation, error))
                {
                    return false;
                }
                def.selectionGroups ~= g;
            }
        }

        if (auto binds = "bindings" in root)
        {
            if (binds.type != JSONType.array)
            {
                error = "Field 'bindings' must be an array";
                return false;
            }
            foreach (ref bd; binds.array)
            {
                if (bd.type != JSONType.object)
                {
                    error = "Each UI binding must be a JSON object";
                    return false;
                }
                UiDefinitionBinding b;
                if (!readOptStr(bd, "controlIdentifier", b.controlIdentifier, error, "control") ||
                    !readOptEnum!UiDefinitionBindingTargetKind(bd, "targetKind", b.targetKind, error) ||
                    !readOptStr(bd, "domainIdentifier", b.domainIdentifier, error, "domain") ||
                    !readOptUlong(bd, "entity", b.entity, error) ||
                    !readOptStr(bd, "entityName", b.entityName, error) ||
                    !readOptStr(bd, "componentType", b.componentType, error, "component") ||
                    !readOptStr(bd, "property", b.property, error) ||
                    !readOptStr(bd, "settingIdentifier", b.settingIdentifier, error, "setting") ||
                    !readOptEnum!UiDefinitionBindingDirection(bd, "direction", b.direction, error) ||
                    !readOptEnum!UiDefinitionBindingProperty(bd, "controlProperty", b.controlProperty, error, "controlProp"))
                {
                    return false;
                }
                if (auto av = lookupAny(bd, "activationValue", "activation"))
                {
                    if (!parseUiDefinitionValueJson(*av, b.activationValue, error))
                        return false;
                }
                def.bindings ~= b;
            }
        }

        if (auto acts = "actions" in root)
        {
            if (acts.type != JSONType.array)
            {
                error = "Field 'actions' must be an array";
                return false;
            }
            foreach (ref ad; acts.array)
            {
                if (ad.type != JSONType.object)
                {
                    error = "Each UI action wiring must be a JSON object";
                    return false;
                }
                UiDefinitionAction a;
                if (!readOptStr(ad, "controlIdentifier", a.controlIdentifier, error, "control") ||
                    !readOptStr(ad, "actionIdentifier", a.actionIdentifier, error, "action") ||
                    !readOptEnum!UiActionKind(ad, "kind", a.kind, error) ||
                    !readOptStr(ad, "screen", a.screen, error) ||
                    !readOptStr(ad, "target", a.target, error) ||
                    !readOptStr(ad, "value", a.value, error) ||
                    !readOptEnum!UiEventKind(ad, "triggerEvent", a.triggerEvent, error, "event") ||
                    !readOptDouble(ad, "scalarValue", a.scalarValue, error, "val") ||
                    !readOptUlong(ad, "owner", a.owner, error) ||
                    !readOptBool(ad, "useControlValue", a.useControlValue, error, "useValue"))
                {
                    return false;
                }
                def.actions ~= a;
            }
        }

        if (auto hds = lookupAny(root, "scriptHandlers", "handlers"))
        {
            if (hds.type != JSONType.array)
            {
                error = "Field 'scriptHandlers' must be an array";
                return false;
            }
            foreach (ref hd; hds.array)
            {
                if (hd.type != JSONType.object)
                {
                    error = "Each UI script handler must be a JSON object";
                    return false;
                }
                UiDefinitionHandler h;
                if (!readOptStr(hd, "controlIdentifier", h.controlIdentifier, error, "control") ||
                    !readOptStr(hd, "handlerFunction", h.handlerFunction, error, "handler") ||
                    !readOptEnum!UiEventKind(hd, "triggerEvent", h.triggerEvent, error, "event") ||
                    !readOptStr(hd, "scriptIdentifier", h.scriptIdentifier, error, "script"))
                {
                    return false;
                }
                def.scriptHandlers ~= h;
            }
        }

        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse UI definition JSON: " ~ ex.msg;
        return false;
    }
}

private bool parseCutsceneCueJson(const ref JSONValue obj, out CutsceneCue cue, out string error)
{
    cue = CutsceneCue.init;
    if (obj.type != JSONType.object)
    {
        error = "Cutscene cue must be a JSON object";
        return false;
    }
    auto kindPtr = "kind" in obj;
    if (kindPtr is null || kindPtr.type != JSONType.string)
    {
        error = "Cutscene cue requires a string 'kind' field";
        return false;
    }
    if (!parseStrictEnum!CutsceneCueKind(kindPtr.str, cue.kind, "kind", error))
    {
        return false;
    }
    ulong cameraVal = cue.camera;
    if (!readOptStr(obj, "identifier", cue.identifier, error) ||
        !readOptUlong(obj, "startNanoseconds", cue.startNanoseconds, error) ||
        !readOptUlong(obj, "durationNanoseconds", cue.durationNanoseconds, error) ||
        !readOptStrArray(obj, "after", cue.after, error) ||
        !readOptStr(obj, "resource", cue.resource, error) ||
        !readOptStr(obj, "target", cue.target, error) ||
        !readOptUlong(obj, "entity", cue.entity, error) ||
        !readOptBool(obj, "muted", cue.muted, error) ||
        !readOptBool(obj, "authoritative", cue.authoritative, error) ||
        !readOptBool(obj, "once", cue.once, error) ||
        !readOptBool(obj, "retain", cue.retain, error) ||
        !readOptUlong(obj, "camera", cameraVal, error) ||
        !readOptUlong(obj, "fadeInNanoseconds", cue.fadeInNanoseconds, error) ||
        !readOptUlong(obj, "fadeOutNanoseconds", cue.fadeOutNanoseconds, error))
    {
        return false;
    }
    cue.camera = cast(uint) cameraVal;
    if (auto keys = "keys" in obj)
    {
        if (keys.type != JSONType.array || !keys.array.length ||
            !readOptStr(obj, "prefab", cue.prefab, error) ||
            !readOptStr(obj, "localId", cue.localId, error))
        {
            error = "Invalid transform track " ~ cue.identifier;
            return false;
        }
        foreach (ref item; keys.array)
        {
            TransformKey key;
            if (item.type != JSONType.object || !("timeNanoseconds" in item) || !("value" in item) ||
                !readOptUlong(item, "timeNanoseconds", key.timeNanoseconds, error) ||
                !readOptDouble(item, "value", key.value, error) ||
                !readOptEnum!KeyInterpolation(item, "interpolation", key.interpolation, error))
            {
                error = "Invalid key on " ~ cue.identifier ~ ": " ~ error;
                return false;
            }
            cue.keys ~= key;
        }
    }

    if (auto caps = "captions" in obj)
    {
        if (caps.type != JSONType.array)
        {
            error = "Field 'captions' must be an array";
            return false;
        }
        foreach (ref item; caps.array)
        {
            if (item.type != JSONType.object)
            {
                error = "Each caption entry must be a JSON object";
                return false;
            }
            CaptionText cap;
            if (!readOptStr(item, "language", cap.language, error) ||
                !readOptStr(item, "text", cap.text, error) ||
                !readOptStr(item, "speaker", cap.speaker, error) ||
                !readOptBool(item, "accessibility", cap.accessibility, error))
            {
                return false;
            }
            cue.captions ~= cap;
        }
    }

    if (auto vals = "values" in obj)
    {
        if (vals.type != JSONType.array)
        {
            error = "Field 'values' must be an array of numbers";
            return false;
        }
        foreach (ref v; vals.array)
        {
            if (v.type == JSONType.float_)
            {
                cue.values ~= v.floating;
            }
            else if (v.type == JSONType.integer)
            {
                cue.values ~= cast(double) v.integer;
            }
            else if (v.type == JSONType.uinteger)
            {
                cue.values ~= cast(double) v.uinteger;
            }
            else
            {
                error = "Elements of 'values' must be numbers";
                return false;
            }
        }
    }

    return true;
}

/// Parses an editable cutscene definition JSON file (`cutscene/*.json`) into a `CutsceneDefinition`.
public bool parseCutsceneDefinitionJson(string jsonText, string fallbackId,
    out CutsceneDefinition def, out string error)
{
    def = CutsceneDefinition.init;
    try
    {
        JSONValue root = parseJSON(jsonText);
        if (root.type != JSONType.object)
        {
            error = "Cutscene definition source file must be a JSON object";
            return false;
        }
        def.identifier = fallbackId;
        long stacking = def.stackingOrder;
        if (!readOptStr(root, "identifier", def.identifier, error) ||
            !readOptEnum!CutsceneSkip(root, "skip", def.skip, error) ||
            !readOptUlong(root, "skipAfterNanoseconds", def.skipAfterNanoseconds, error) ||
            !readOptBool(root, "seekable", def.seekable, error) ||
            !readOptBool(root, "persistProgress", def.persistProgress, error) ||
            !readOptBool(root, "pauseCinematicDomain", def.pauseCinematicDomain, error) ||
            !readOptBool(root, "driveManualDomain", def.driveManualDomain, error) ||
            !readOptStrArray(root, "pausedDomains", def.pausedDomains, error) ||
            !readOptStrArray(root, "suspendedSystems", def.suspendedSystems, error) ||
            !readOptStrArray(root, "activeInputContexts", def.activeInputContexts, error) ||
            !readOptStrArray(root, "suppressedInputContexts", def.suppressedInputContexts, error) ||
            !readOptStr(root, "skipAction", def.skipAction, error) ||
            !readOptStr(root, "pauseAction", def.pauseAction, error) ||
            !readOptStr(root, "resumeAction", def.resumeAction, error) ||
            !readOptStr(root, "nextAction", def.nextAction, error) ||
            !readOptBool(root, "fullWindow", def.fullWindow, error) ||
            !readOptInt(root, "stackingOrder", stacking, error) ||
            !readOptStr(root, "captionParent", def.captionParent, error) ||
            !readOptStr(root, "nextCutscene", def.nextCutscene, error))
        {
            return false;
        }
        def.stackingOrder = cast(int) stacking;

        if (auto segs = "segments" in root)
        {
            if (segs.type != JSONType.array)
            {
                error = "Field 'segments' must be an array";
                return false;
            }
            foreach (ref item; segs.array)
            {
                if (item.type != JSONType.object)
                {
                    error = "Each cutscene segment must be a JSON object";
                    return false;
                }
                CutsceneSegment seg;
                if (!readOptStr(item, "identifier", seg.identifier, error) ||
                    !readOptUlong(item, "durationNanoseconds", seg.durationNanoseconds, error) ||
                    !readOptBool(item, "skippable", seg.skippable, error))
                {
                    return false;
                }
                if (auto cues = "cues" in item)
                {
                    if (cues.type != JSONType.array)
                    {
                        error = "Field 'cues' must be an array";
                        return false;
                    }
                    foreach (ref cueVal; cues.array)
                    {
                        CutsceneCue cue;
                        if (!parseCutsceneCueJson(cueVal, cue, error))
                            return false;
                        seg.cues ~= cue;
                    }
                }
                def.segments ~= seg;
            }
        }

        if (auto comp = "completion" in root)
        {
            if (comp.type != JSONType.array)
            {
                error = "Field 'completion' must be an array";
                return false;
            }
            foreach (ref cueVal; comp.array)
            {
                CutsceneCue cue;
                if (!parseCutsceneCueJson(cueVal, cue, error))
                    return false;
                def.completion ~= cue;
            }
        }

        if (auto boundsVal = "bounds" in root)
        {
            if (boundsVal.type != JSONType.object)
            {
                error = "Field 'bounds' must be a JSON object";
                return false;
            }
            long bx = def.bounds.x;
            long by = def.bounds.y;
            ulong bw = def.bounds.width;
            ulong bh = def.bounds.height;
            if (!readOptInt(*boundsVal, "x", bx, error) ||
                !readOptInt(*boundsVal, "y", by, error) ||
                !readOptUlong(*boundsVal, "width", bw, error) ||
                !readOptUlong(*boundsVal, "height", bh, error))
            {
                return false;
            }
            def.bounds = PaneBounds(cast(int) bx, cast(int) by, cast(uint) bw, cast(uint) bh);
        }

        if (auto vpVal = "videoPlacement" in root)
        {
            if (vpVal.type != JSONType.object)
            {
                error = "Field 'videoPlacement' must be a JSON object";
                return false;
            }
            double hAlign = def.videoPlacement.horizontalAlignment;
            double vAlign = def.videoPlacement.verticalAlignment;
            double opacity = def.videoPlacement.opacity;
            if (!readOptEnum!VideoFit(*vpVal, "fit", def.videoPlacement.fit, error) ||
                !readOptDouble(*vpVal, "horizontalAlignment", hAlign, error) ||
                !readOptDouble(*vpVal, "verticalAlignment", vAlign, error) ||
                !readOptDouble(*vpVal, "opacity", opacity, error))
            {
                return false;
            }
            def.videoPlacement.horizontalAlignment = cast(float) hAlign;
            def.videoPlacement.verticalAlignment = cast(float) vAlign;
            def.videoPlacement.opacity = cast(float) opacity;
        }

        error = null;
        return true;
    }
    catch (Exception ex)
    {
        error = "Failed to parse cutscene definition JSON: " ~ ex.msg;
        return false;
    }
}
