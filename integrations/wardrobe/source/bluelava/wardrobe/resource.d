// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.resource;

public import bluelava.wardrobe.module_discovery : WardrobeModuleDiscovery;
import bluelava.core.authentication : DeploymentTokenGrant;
import bluelava.core.configuration : UserPreferenceStore, runtimeUserPreferenceSource;
import bluelava.core.content_package : PackageActivationPreferences;
import bluelava.core.content_verification : SignedContentManifest;
import bluelava.core.manifest : ConfigurationLayer, ConfigurationScope,
    GameManifest, ManifestStatus, validateGameManifest;
import bluelava.core.module_descriptors : ModuleVersion;
import bluelava.core.prefab_model : Prefab, PrefabProvider, PrefabStatus, validatePrefabStructure;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata,
    ResourceProvider;
import bluelava.core.scripting : ScriptDefinition, ScriptDefinitionProvider, validateScriptDefinition;
import bluelava.core.shader_model : ShaderDefinition, ShaderDefinitionProvider, validateShaderDefinition;
import bluelava.core.trust : ExecutionAuthorization;
import bluelava.core.types : validIdentifier;
import bluelava.modules.cutscene.api : CutsceneDefinition, CutsceneDefinitionProvider;
import bluelava.wardrobe.cutscene_store : decodeCutsceneRecord, encodeCutsceneRecord;
import bluelava.modules.input.api : InputDefinitionDocument, InputDefinitionProvider,
    InputFailure, InputStatus, InputUserPreferenceStore, InputUserPreferences,
    validateInputDefinition;
import bluelava.modules.ui.api : UiDefinition, UiDefinitionProvider, UiFailure, UiStatus,
    validateUiDefinition;
import bluelava.wardrobe.input_ui_store : decodeInputDefinitionRecord,
    decodeInputUserPreferencesRecord, decodeUiDefinitionRecord,
    encodeInputDefinitionRecord, encodeInputUserPreferencesRecord,
    encodeUiDefinitionRecord;
import bluelava.wardrobe.manifest_store : authorizationPointer, decodeAuthorizationRecord,
    encodeAuthorizationRecord, validAuthorization, decodeConfigurationRecord,
    decodeGameManifestRecord, decodePackagePreferencesRecord, decodePrefabRecord,
    decodeShaderRecord, decodeSignedContentManifestRecord, decodeStringList,
    encodeConfigurationRecord, encodeGameManifestRecord, encodePackagePreferencesRecord,
    encodePrefabRecord, encodeShaderRecord, encodeSignedContentManifestRecord,
    encodeStringList, decodeScriptRecord, encodeScriptRecord, encodeVersion, packagedWithField;
import bluelava.wardrobe.native;
import std.string : indexOf;

private string normalizePointer(string identifier, string defaultDrawer = "resource")
{
    if (identifier.length == 0)
    {
        return null;
    }
    if (identifier[0] == '@')
    {
        return identifier.indexOf(':') > 1 ? identifier : null;
    }
    return "@" ~ defaultDrawer ~ ":" ~ identifier;
}

private BsonValue makeFilterCommand(string op, string filterKind,
    string filterTarget, BsonValue options)
{
    return BsonValue.makeDocument([
        BsonEntry(op, BsonValue.makeDocument([
            BsonEntry("filter", BsonValue.makeDocument([
                BsonEntry(filterKind, BsonValue.fromString(filterTarget)),
            ])),
            BsonEntry("options", options),
        ])),
    ]);
}

/// Wardrobe-backed BSON resource, dynamic module, manifest, configuration, prefab, input, and UI store.
final class WardrobeResourceProvider : ResourceProvider, PrefabProvider, ShaderDefinitionProvider,
    ScriptDefinitionProvider, InputDefinitionProvider, InputUserPreferenceStore, UserPreferenceStore, UiDefinitionProvider, CutsceneDefinitionProvider
{
    private WardrobeNativeClient client;
    private bool destroyed;

    static WardrobeResourceProvider open(string target, int accessMode = WARDROBE_READ_ONLY)
    {
        WardrobeNativeClient nativeClient = WardrobeNativeClient.open(target, accessMode);
        return nativeClient is null ? null : new WardrobeResourceProvider(nativeClient);
    }

    static WardrobeResourceProvider open(string target, int accessMode, out string error)
    {
        WardrobeNativeClient nativeClient = WardrobeNativeClient.open(target, accessMode, error);
        return nativeClient is null ? null : new WardrobeResourceProvider(nativeClient);
    }

    private this(WardrobeNativeClient nativeClient)
    {
        client = nativeClient;
    }

    WardrobeNativeClient nativeClient()
    {
        return client;
    }

    bool exists(ResourceId identifier)
    {
        string pointer = normalizePointer(identifier.value);
        if (destroyed || client is null || pointer is null)
        {
            return false;
        }
        BsonValue command = makeFilterCommand("read", "Pointer", pointer,
            BsonValue.makeDocument([
                BsonEntry("return_shape", BsonValue.fromString("Exists")),
            ]));
        BsonValue response;
        string error;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue readEnv;
        BsonValue existsField;
        if (response.tryGet("read", readEnv) &&
            readEnv.tryGet("Exists", existsField) &&
            existsField.kind == BsonKind.boolean)
        {
            return existsField.boolValue;
        }
        return false;
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata result;
        result.identifier = identifier;
        string pointer = normalizePointer(identifier.value);
        if (destroyed || client is null || pointer is null)
        {
            return result;
        }
        BsonValue options = BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
            BsonEntry("projection", encodeStringList([
                "type", "mediaType", "byteSize", "binarySubtype", "dependencies",
            ])),
        ]);
        BsonValue record = readPointerRecord(pointer, options);
        if (record.kind == BsonKind.document)
        {
            populateMetadataFromRecord(record, identifier, result);
        }
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        string pointer = normalizePointer(identifier.value);
        if (destroyed || client is null || pointer is null)
        {
            return result;
        }
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            return result;
        }
        populateMetadataFromRecord(record, identifier, result.metadata);
        BsonValue dataField;
        if (record.tryGet("data", dataField) && dataField.kind == BsonKind.binary)
        {
            result.bytes = dataField.binaryValue;
            result.metadata.byteSize = dataField.binaryValue.length;
            result.metadata.binarySubtype = dataField.binarySubtype;
        }
        return result;
    }

    bool upsertResource(ResourceId identifier, const(ubyte)[] bytes,
        ResourceMetadata meta, out string error)
    {
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        string pointer = normalizePointer(identifier.value);
        if (pointer is null)
        {
            error = "Invalid resource identifier";
            return false;
        }
        BsonValue payload = BsonValue.makeDocument([
            BsonEntry("_id", BsonValue.fromString(pointer)),
            BsonEntry("type", BsonValue.fromString(meta.typeName)),
            BsonEntry("mediaType", BsonValue.fromString(meta.mediaType)),
            BsonEntry("byteSize", BsonValue.fromInt64(cast(long) bytes.length)),
            BsonEntry("binarySubtype", BsonValue.fromInt32(meta.binarySubtype)),
            BsonEntry("dependencies", encodeStringList(meta.dependencies)),
            BsonEntry("data", BsonValue.fromBinary(bytes, meta.binarySubtype)),
        ]);
        return upsertPointerRecord(pointer, payload, error);
    }

    bool deleteResource(ResourceId identifier, out size_t deletedCount, out string error)
    {
        deletedCount = 0;
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        string pointer = normalizePointer(identifier.value);
        if (pointer is null)
        {
            error = "Invalid resource identifier";
            return false;
        }
        BsonValue command = makeFilterCommand("delete", "Pointer", pointer,
            BsonValue.makeDocument());
        BsonValue response;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue delObj;
        BsonValue countVal;
        if (response.tryGet("delete", delObj) && delObj.tryGet("deleted", countVal))
        {
            deletedCount = cast(size_t) countVal.intValue;
        }
        return true;
    }

    bool countDrawer(string drawerName, out size_t recordCount, out string error)
    {
        recordCount = 0;
        if (destroyed || client is null || drawerName.length == 0)
        {
            error = "Invalid Wardrobe drawer or closed provider";
            return false;
        }
        BsonValue command = makeFilterCommand("count", "Drawer", drawerName,
            BsonValue.makeDocument());
        BsonValue response;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue countField;
        if (response.tryGet("count", countField))
        {
            recordCount = cast(size_t) countField.intValue;
        }
        return true;
    }

    bool listPointers(string drawerName, out string[] pointers, out string error)
    {
        pointers = null;
        if (destroyed || client is null || drawerName.length == 0)
        {
            error = "Invalid Wardrobe drawer or closed provider";
            return false;
        }
        BsonValue command = makeFilterCommand("read", "Drawer", drawerName,
            BsonValue.makeDocument([
                BsonEntry("return_shape", BsonValue.fromString("Pointers")),
            ]));
        BsonValue response;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue readEnv;
        BsonValue ptrsField;
        if (response.tryGet("read", readEnv) && readEnv.tryGet("Pointers", ptrsField))
        {
            pointers = decodeStringList(ptrsField);
        }
        return true;
    }

    bool upsertNativeModule(string moduleIdentifier,
        const(ubyte)[] sharedLibraryBytes, out string error)
    {
        if (!validIdentifier(moduleIdentifier) || sharedLibraryBytes.length == 0)
        {
            error = "Invalid module identifier or empty shared library payload";
            return false;
        }
        ResourceId id = ResourceId("@module:" ~ moduleIdentifier);
        ResourceMetadata meta;
        meta.identifier = id;
        meta.typeName = "native-module";
        meta.mediaType = "application/x-sharedlib";
        meta.byteSize = sharedLibraryBytes.length;
        return upsertResource(id, sharedLibraryBytes, meta, error);
    }

    bool upsertManifest(const GameManifest manifest, out string error)
    {
        if (validateGameManifest(manifest) != ManifestStatus.success)
        {
            error = "GameManifest failed validation prior to Wardrobe upsert";
            return false;
        }
        string pointer = "@manifest:" ~ manifest.identifier;
        return upsertPointerRecord(pointer, encodeGameManifestRecord(pointer, manifest), error);
    }

    bool readManifest(string manifestIdentifier, out GameManifest manifest, out string error)
    {
        manifest = GameManifest.init;
        if (!validIdentifier(manifestIdentifier))
        {
            error = "Invalid manifest identifier";
            return false;
        }
        string pointer = manifestIdentifier[0] == '@'
            ? manifestIdentifier : "@manifest:" ~ manifestIdentifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "Manifest record not found";
            return false;
        }
        return decodeGameManifestRecord(record, manifest, error);
    }

    /// Records the Blue Lava version that packaged this database. Everything else in its manifest record
    /// stays as it is, including fields written by a newer Blue Lava.
    bool stampPackagedWith(ModuleVersion packagedWith, out string error)
    {
        string[] pointers;
        if (!listPointers("manifest", pointers, error))
        {
            return false;
        }
        if (pointers.length != 1)
        {
            error = "Package database must hold exactly one manifest record";
            return false;
        }
        BsonValue record = readPointerRecord(pointers[0], BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "Manifest record not found";
            return false;
        }
        record.set(packagedWithField, encodeVersion(packagedWith));
        return upsertPointerRecord(pointers[0], record, error);
    }

    /// Stores a content package's SHA-256 integrity manifest and optional Ed25519 signature
    /// in the singular `integrity` drawer at `@integrity:manifest` using native BSON binary.
    bool upsertSignedContentManifest(const SignedContentManifest manifest, out string error,
        string pointer = "@integrity:manifest")
    {
        if (manifest.contentIdentifier.length == 0)
        {
            error = "Integrity manifest requires contentIdentifier";
            return false;
        }
        return upsertPointerRecord(pointer, encodeSignedContentManifestRecord(pointer, manifest), error);
    }

    /// Reads the package's integrity manifest from `@integrity:manifest`.
    bool readSignedContentManifest(out SignedContentManifest manifest, out string error,
        string pointer = "@integrity:manifest")
    {
        manifest = SignedContentManifest.init;
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "No integrity manifest at '" ~ pointer ~ "'";
            return false;
        }
        return decodeSignedContentManifestRecord(record, manifest, error);
    }

    /// Saves user expansion/mod activation preferences into the user preferences database
    /// (`@package_preference:<gameId>`). Never stored inside read-only game databases.
    bool savePackageActivationPreferences(const PackageActivationPreferences prefs, out string error)
    {
        if (destroyed || client is null || !validIdentifier(prefs.gameIdentifier))
        {
            error = "Invalid game identifier or closed provider";
            return false;
        }
        string pointer = "@package_preference:" ~ prefs.gameIdentifier;
        return upsertPointerRecord(pointer, encodePackagePreferencesRecord(pointer, prefs), error);
    }

    /// Loads user expansion/mod activation preferences from the user preferences database.
    bool loadPackageActivationPreferences(string gameIdentifier,
        out PackageActivationPreferences prefs, out string error)
    {
        prefs = PackageActivationPreferences.init;
        prefs.gameIdentifier = gameIdentifier;
        if (destroyed || client is null || !validIdentifier(gameIdentifier))
        {
            error = "Invalid game identifier or closed provider";
            return false;
        }
        string pointer = "@package_preference:" ~ gameIdentifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = null;
            return true;
        }
        return decodePackagePreferencesRecord(record, prefs, error);
    }

    /// Stores an arbitrary cooked structured BSON document in `drawer` at `@<drawer>:<identifier>`.
    bool upsertStructuredDocument(string drawer, string identifier, BsonValue payload, out string error)
    {
        if (destroyed || client is null || drawer.length == 0 || !validIdentifier(identifier))
        {
            error = "Invalid drawer/identifier or closed provider";
            return false;
        }
        string pointer = "@" ~ drawer ~ ":" ~ identifier;
        BsonValue doc = payload.kind == BsonKind.document ? payload.clone() : BsonValue.makeDocument();
        doc.set("_id", BsonValue.fromString(pointer));
        return upsertPointerRecord(pointer, doc, error);
    }

    /// Reads a cooked structured BSON document from `@<drawer>:<identifier>`.
    bool readStructuredDocument(string drawer, string identifier, out BsonValue payload, out string error)
    {
        payload = BsonValue.makeNull();
        if (destroyed || client is null || drawer.length == 0 || !validIdentifier(identifier))
        {
            error = "Invalid drawer/identifier or closed provider";
            return false;
        }
        string pointer = "@" ~ drawer ~ ":" ~ identifier;
        BsonValue rec = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (rec.kind != BsonKind.document)
        {
            error = "No structured record at '" ~ pointer ~ "'";
            return false;
        }
        payload = rec;
        error = null;
        return true;
    }

    /// Stores an authored prefab at `@prefab:<identifier>` after structural validation.
    bool upsertPrefab(const Prefab prefab, out string error)
    {
        string failedSubject;
        PrefabStatus status = validatePrefabStructure(prefab, failedSubject);
        if (status != PrefabStatus.success)
        {
            error = "Prefab failed validation prior to Wardrobe upsert: " ~ failedSubject;
            return false;
        }
        string pointer = "@prefab:" ~ prefab.identifier;
        BsonValue record;
        if (!encodePrefabRecord(pointer, prefab, record, error))
        {
            return false;
        }
        return upsertPointerRecord(pointer, record, error);
    }

    bool prefabExists(string identifier)
    {
        return validIdentifier(identifier) && exists(ResourceId("@prefab:" ~ identifier));
    }

    bool loadPrefab(string identifier, out Prefab prefab, out string error)
    {
        if (destroyed || client is null || !validIdentifier(identifier))
        {
            error = "Invalid prefab identifier or closed provider";
            return false;
        }
        BsonValue record = readPointerRecord("@prefab:" ~ identifier, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "no prefab record at '@prefab:" ~ identifier ~ "'";
            return false;
        }
        return decodePrefabRecord(record, prefab, error);
    }

    /// Stores an authored shader definition at `@shader:<identifier>`, in the `shader` drawer,
    /// after structural validation. The stage programs and any retained source are separate
    /// binary resources the definition names.
    bool upsertShaderDefinition(const ShaderDefinition definition, out string error)
    {
        if (!validIdentifier(definition.identifier))
        {
            error = "Invalid shader identifier";
            return false;
        }
        if (!validateShaderDefinition(definition, error))
        {
            error = "Shader '" ~ definition.identifier ~ "' failed validation prior to Wardrobe upsert: " ~ error;
            return false;
        }
        string pointer = "@shader:" ~ definition.identifier;
        return upsertPointerRecord(pointer, encodeShaderRecord(pointer, definition), error);
    }

    bool shaderExists(string identifier)
    {
        return validIdentifier(identifier) && exists(ResourceId("@shader:" ~ identifier));
    }

    bool loadCutsceneDefinition(string identifier, out CutsceneDefinition definition, out string error)
    {
        auto pointer = normalizePointer(identifier, "cutscene");
        if (destroyed || client is null || pointer is null || pointer.indexOf("@cutscene:") != 0)
        {
            error = "invalid cutscene resource";
            return false;
        }
        auto record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "cutscene record is unavailable " ~ pointer;
            return false;
        }
        if (!decodeCutsceneRecord(record, definition, error))
            return false;
        if (pointer != "@cutscene:" ~ definition.identifier)
        {
            error = "cutscene record identity does not match " ~ pointer;
            return false;
        }
        return true;
    }

    bool upsertCutsceneDefinition(const CutsceneDefinition definition, out string error)
    {
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        BsonValue record;
        return encodeCutsceneRecord(definition, record, error) &&
            upsertPointerRecord("@cutscene:" ~ definition.identifier, record, error);
    }

    bool loadShaderDefinition(string identifier, out ShaderDefinition definition, out string error)
    {
        if (destroyed || client is null || !validIdentifier(identifier))
        {
            error = "Invalid shader identifier or closed provider";
            return false;
        }
        BsonValue record = readPointerRecord("@shader:" ~ identifier, BsonValue.makeDocument());
        if (record.kind != BsonKind.document)
        {
            error = "no shader record at '@shader:" ~ identifier ~ "'";
            return false;
        }
        return decodeShaderRecord(record, definition, error);
    }

    bool upsertScriptDefinition(const ref ScriptDefinition script, out string error)
    {
        if (!validateScriptDefinition(script, error))
            return false;
        string pointer = "@script:" ~ script.identifier;
        return upsertPointerRecord(pointer, encodeScriptRecord(pointer, script), error);
    }

    bool loadScriptDefinition(string identifier, out ScriptDefinition script, out string error)
    {
        if (destroyed || client is null || !validIdentifier(identifier))
        {
            error = "invalid script identifier or closed provider";
            return false;
        }
        string pointer = "@script:" ~ identifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "no script record at '" ~ pointer ~ "'";
            return false;
        }
        if (!decodeScriptRecord(record, script, error))
            return false;
        if (script.identifier != identifier)
        {
            error = "script record identifier does not match '" ~ pointer ~ "'";
            return false;
        }
        return true;
    }

    bool loadUserPreferences(out ConfigurationLayer layer, out string error)
    {
        import std.algorithm.sorting : sort;

        ConfigurationLayer[] layers;
        if (!readAllConfigurations(layers, error))
            return false;
        foreach (ref stored; layers)
        {
            if (stored.scopeLevel != ConfigurationScope.userPreferences)
            {
                error = "Configuration layer '" ~ stored.sourceIdentifier ~
                    "' does not belong in the user preferences database.";
                return false;
            }
        }
        foreach (ref stored; layers)
        {
            if (stored.sourceIdentifier == runtimeUserPreferenceSource)
            {
                layer = stored;
                return true;
            }
        }

        layer.scopeLevel = ConfigurationScope.userPreferences;
        layer.sourceIdentifier = runtimeUserPreferenceSource;
        size_t[string] entryIndices;
        layers.sort!((left, right) => left.sourceIdentifier < right.sourceIdentifier);
        foreach (ref stored; layers)
        {
            foreach (ref entry; stored.entries)
            {
                if (auto index = entry.identifier in entryIndices)
                    layer.entries[*index] = entry;
                else
                {
                    entryIndices[entry.identifier] = layer.entries.length;
                    layer.entries ~= entry;
                }
            }
        }
        return true;
    }

    bool saveUserPreferences(const ConfigurationLayer layer, out string error)
    {
        if (layer.scopeLevel != ConfigurationScope.userPreferences ||
            layer.sourceIdentifier != runtimeUserPreferenceSource)
        {
            error = "Invalid runtime user preference layer.";
            return false;
        }
        return upsertConfiguration(layer, error);
    }

    bool upsertConfiguration(const ConfigurationLayer layer, out string error)
    {
        if (layer.scopeLevel == ConfigurationScope.runtimeState)
        {
            error = "Runtime configuration state must remain in memory, not Wardrobe";
            return false;
        }
        if (!validIdentifier(layer.sourceIdentifier))
        {
            error = "Configuration layer requires a valid sourceIdentifier";
            return false;
        }
        string pointer = "@configuration:" ~ layer.sourceIdentifier;
        return upsertPointerRecord(pointer, encodeConfigurationRecord(pointer, layer), error);
    }

    bool readConfiguration(string sourceIdentifier, out ConfigurationLayer layer,
        out string error)
    {
        layer = ConfigurationLayer.init;
        if (!validIdentifier(sourceIdentifier))
        {
            error = "Invalid configuration sourceIdentifier";
            return false;
        }
        string pointer = sourceIdentifier[0] == '@'
            ? sourceIdentifier : "@configuration:" ~ sourceIdentifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument());
        if (record.kind != BsonKind.document)
        {
            error = "Configuration record not found";
            return false;
        }
        return decodeConfigurationRecord(record, layer, error);
    }

    bool readAllConfigurations(out ConfigurationLayer[] layers, out string error)
    {
        layers = null;
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        BsonValue command = makeFilterCommand("read", "Drawer", "configuration",
            BsonValue.makeDocument());
        BsonValue response;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue readEnv;
        BsonValue records;
        if (response.tryGet("read", readEnv) &&
            readEnv.tryGet("Records", records) &&
            records.kind == BsonKind.array)
        {
            foreach (rec; records.arrayValues)
            {
                ConfigurationLayer decoded;
                if (!decodeConfigurationRecord(rec, decoded, error))
                {
                    return false;
                }
                layers ~= decoded;
            }
        }
        return true;
    }

    /// Stores an execution authorization for a public mod or embedded document origin in the
    /// `authorization` drawer. Authorizations belong in the user's preferences database, never in
    /// distributed game content.
    bool upsertAuthorization(const ExecutionAuthorization authorization, out string error)
    {
        if (!validAuthorization(authorization, error))
        {
            return false;
        }
        string pointer = authorizationPointer(authorization);
        return upsertPointerRecord(pointer, encodeAuthorizationRecord(pointer, authorization), error);
    }

    /// Reads every execution authorization stored in this database.
    bool readAllAuthorizations(out ExecutionAuthorization[] authorizations, out string error)
    {
        authorizations = null;
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        BsonValue command = makeFilterCommand("read", "Drawer", "authorization",
            BsonValue.makeDocument());
        BsonValue response;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue readEnv;
        BsonValue records;
        if (response.tryGet("read", readEnv) &&
            readEnv.tryGet("Records", records) &&
            records.kind == BsonKind.array)
        {
            foreach (rec; records.arrayValues)
            {
                ExecutionAuthorization decoded;
                if (!decodeAuthorizationRecord(rec, decoded, error))
                {
                    return false;
                }
                authorizations ~= decoded;
            }
        }
        return true;
    }

    /// Stores a principal's token grant (`DeploymentTokenAuthenticator`) in the
    /// `authentication_grant` drawer. Only the SHA-256 digest of the token is stored. Grants belong
    /// in deployment or user configuration databases, never in distributed game content.
    bool upsertAuthenticationGrant(const DeploymentTokenGrant grant, out string error)
    {
        if (!validIdentifier(grant.principal))
        {
            error = "An authentication grant needs a valid principal identifier";
            return false;
        }
        string pointer = "@authentication_grant:" ~ grant.principal;
        return upsertPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("_id", BsonValue.fromString(pointer)),
            BsonEntry("principal", BsonValue.fromString(grant.principal)),
            BsonEntry("tokenDigest", BsonValue.fromBinary(grant.tokenDigest[])),
            BsonEntry("permissions", encodeStringList(grant.permissions)),
        ]), error);
    }

    /// Reads every token grant stored in this database. A record without a principal or a
    /// 32-byte digest is an error rather than being skipped.
    bool readAllAuthenticationGrants(out DeploymentTokenGrant[] grants, out string error)
    {
        grants = null;
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        BsonValue command = makeFilterCommand("read", "Drawer", "authentication_grant",
            BsonValue.makeDocument());
        BsonValue response;
        if (!client.executeBsonDocument(command, response, error))
        {
            return false;
        }
        BsonValue readEnv;
        BsonValue records;
        if (response.tryGet("read", readEnv) && readEnv.tryGet("Records", records) &&
            records.kind == BsonKind.array)
        {
            foreach (record; records.arrayValues)
            {
                BsonValue principal;
                BsonValue digest;
                if (!record.tryGet("principal", principal) || principal.kind != BsonKind.stringValue ||
                    !record.tryGet("tokenDigest", digest) || digest.kind != BsonKind.binary ||
                    digest.binaryValue.length != 32)
                {
                    error = "Invalid authentication grant record";
                    return false;
                }
                DeploymentTokenGrant grant;
                grant.principal = principal.textValue;
                grant.tokenDigest[] = digest.binaryValue[];
                BsonValue permissions;
                if (record.tryGet("permissions", permissions))
                {
                    grant.permissions = decodeStringList(permissions);
                }
                grants ~= grant;
            }
        }
        return true;
    }

    // -------------------------------------------------------------------------
    // Input definitions (`input` drawer) & user preferences (`input_preference` drawer)
    // -------------------------------------------------------------------------

    bool upsertInputDefinition(const InputDefinitionDocument definition, out string error)
    {
        InputFailure failure;
        if (validateInputDefinition(definition, failure) != InputStatus.success)
        {
            error = "Input definition failed validation prior to Wardrobe upsert: " ~ failure.describe();
            return false;
        }
        string pointer = "@input:" ~ definition.identifier;
        return upsertPointerRecord(pointer, encodeInputDefinitionRecord(pointer, definition), error);
    }

    bool inputDefinitionExists(string identifier)
    {
        return validIdentifier(identifier) && exists(ResourceId("@input:" ~ identifier));
    }

    bool loadInputDefinition(string identifier, out InputDefinitionDocument definition, out string error)
    {
        if (destroyed || client is null || !validIdentifier(identifier))
        {
            error = "Invalid input definition identifier or closed provider";
            return false;
        }
        string pointer = "@input:" ~ identifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "no input definition record at '" ~ pointer ~ "'";
            return false;
        }
        return decodeInputDefinitionRecord(record, definition, error);
    }

    bool listInputDefinitions(out string[] identifiers, out string error)
    {
        string[] pointers;
        if (!listPointers("input", pointers, error))
            return false;
        foreach (ptr; pointers)
        {
            enum prefix = "@input:";
            identifiers ~= (ptr.length > prefix.length && ptr[0 .. prefix.length] == prefix)
                ? ptr[prefix.length .. $] : ptr;
        }
        return true;
    }

    bool loadInputUserPreferences(string gameIdentifier, out InputUserPreferences preferences, out string error)
    {
        preferences = InputUserPreferences.init;
        preferences.gameIdentifier = gameIdentifier;
        if (destroyed || client is null || !validIdentifier(gameIdentifier))
        {
            error = "Invalid game identifier or closed provider";
            return false;
        }
        string pointer = "@input_preference:" ~ gameIdentifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
            return true;
        return decodeInputUserPreferencesRecord(record, preferences, error);
    }

    bool saveInputUserPreferences(const InputUserPreferences preferences, out string error)
    {
        if (destroyed || client is null || !validIdentifier(preferences.gameIdentifier))
        {
            error = "Invalid game identifier or closed provider";
            return false;
        }
        string pointer = "@input_preference:" ~ preferences.gameIdentifier;
        return upsertPointerRecord(pointer, encodeInputUserPreferencesRecord(pointer, preferences), error);
    }

    // -------------------------------------------------------------------------
    // UI definitions (`ui` drawer)
    // -------------------------------------------------------------------------

    bool upsertUiDefinition(const UiDefinition definition, out string error)
    {
        UiFailure failure;
        if (validateUiDefinition(definition, failure) != UiStatus.success)
        {
            error = "UI definition failed validation prior to Wardrobe upsert: " ~ failure.describe();
            return false;
        }
        string pointer = "@ui:" ~ definition.identifier;
        return upsertPointerRecord(pointer, encodeUiDefinitionRecord(pointer, definition), error);
    }

    bool uiDefinitionExists(string identifier)
    {
        return validIdentifier(identifier) && exists(ResourceId("@ui:" ~ identifier));
    }

    bool loadUiDefinition(string identifier, out UiDefinition definition, out string error)
    {
        if (destroyed || client is null || !validIdentifier(identifier))
        {
            error = "Invalid UI definition identifier or closed provider";
            return false;
        }
        string pointer = "@ui:" ~ identifier;
        BsonValue record = readPointerRecord(pointer, BsonValue.makeDocument([
            BsonEntry("hydrate", BsonValue.fromBool(false)),
        ]));
        if (record.kind != BsonKind.document)
        {
            error = "no UI definition record at '" ~ pointer ~ "'";
            return false;
        }
        return decodeUiDefinitionRecord(record, definition, error);
    }

    bool listUiDefinitions(out string[] identifiers, out string error)
    {
        string[] pointers;
        if (!listPointers("ui", pointers, error))
            return false;
        foreach (ptr; pointers)
        {
            enum prefix = "@ui:";
            identifiers ~= (ptr.length > prefix.length && ptr[0 .. prefix.length] == prefix)
                ? ptr[prefix.length .. $] : ptr;
        }
        return true;
    }

    void release(ResourceId identifier)
    {
        (cast(void) identifier);
    }

    bool closeChecked(out string error)
    {
        if (destroyed)
        {
            error = null;
            return true;
        }
        destroyed = true;
        if (client !is null)
        {
            WardrobeNativeClient closing = client;
            client = null;
            return closing.closeChecked(error);
        }
        error = null;
        return true;
    }

    void destroy()
    {
        string ignored;
        cast(void) closeChecked(ignored);
    }

    private bool upsertPointerRecord(string pointer, BsonValue payload, out string error)
    {
        if (destroyed || client is null)
        {
            error = "Wardrobe resource provider is closed";
            return false;
        }
        BsonValue command = BsonValue.makeDocument([
            BsonEntry("upsert", BsonValue.makeDocument([
                BsonEntry("payload", payload),
                BsonEntry("filter", BsonValue.makeDocument([
                    BsonEntry("Pointer", BsonValue.fromString(pointer)),
                ])),
                BsonEntry("options", BsonValue.makeDocument()),
            ])),
        ]);
        BsonValue response;
        return client.executeBsonDocument(command, response, error);
    }

    private BsonValue readPointerRecord(string pointer, BsonValue options)
    {
        BsonValue command = makeFilterCommand("read", "Pointer", pointer, options);
        BsonValue response;
        string error;
        if (!client.executeBsonDocument(command, response, error))
        {
            return BsonValue.makeNull();
        }
        BsonValue readValue;
        if (!response.tryGet("read", readValue) || readValue.kind != BsonKind.document)
        {
            return BsonValue.makeNull();
        }
        BsonValue record;
        if (readValue.tryGet("Record", record) && record.kind == BsonKind.document)
        {
            return record;
        }
        BsonValue records;
        if (readValue.tryGet("Records", records) &&
            records.kind == BsonKind.array &&
            records.arrayValues.length != 0)
        {
            return records.arrayValues[0];
        }
        return BsonValue.makeNull();
    }

    private static void populateMetadataFromRecord(const BsonValue record,
        ResourceId identifier, ref ResourceMetadata meta)
    {
        meta.identifier = identifier;
        BsonValue field;
        if (record.tryGet("type", field) && field.kind == BsonKind.stringValue)
        {
            meta.typeName = field.textValue;
        }
        if (record.tryGet("mediaType", field) && field.kind == BsonKind.stringValue)
        {
            meta.mediaType = field.textValue;
        }
        if (record.tryGet("byteSize", field) &&
            (field.kind == BsonKind.int64 || field.kind == BsonKind.int32))
        {
            meta.byteSize = cast(size_t) field.intValue;
        }
        if (record.tryGet("binarySubtype", field) &&
            (field.kind == BsonKind.int32 || field.kind == BsonKind.int64))
        {
            meta.binarySubtype = cast(ubyte) field.intValue;
        }
        if (record.tryGet("dependencies", field))
        {
            meta.dependencies = decodeStringList(field);
        }
    }
}
