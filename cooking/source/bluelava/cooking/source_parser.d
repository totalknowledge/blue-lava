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
import bluelava.modules.input.api;
import bluelava.modules.ui.api;
import bluelava.wardrobe.native.bson;
import std.algorithm.searching : endsWith;
import std.array : split;
import std.conv : to;
import std.json : JSONType, JSONValue, parseJSON;
import std.string : toLower;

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
        if (auto pCfg = "persistence" in root)
        {
            if (pCfg.type == JSONType.object)
            {
                manifest.persistence = parsePersistenceManifestJson(*pCfg);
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
    return cfg;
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
        def.resources = jStrList(root, "resources");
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
