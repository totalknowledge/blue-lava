// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.resource;

public import bluelava.wardrobe.module_discovery : WardrobeModuleDiscovery;
import bluelava.core.manifest : ConfigurationLayer, ConfigurationScope,
    GameManifest, ManifestStatus, validateGameManifest;
import bluelava.core.prefab_model : Prefab, PrefabProvider, PrefabStatus, validatePrefabStructure;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata,
    ResourceProvider;
import bluelava.core.scripting : ScriptDefinition, ScriptDefinitionProvider, validateScriptDefinition;
import bluelava.core.shader_model : ShaderDefinition, ShaderDefinitionProvider, validateShaderDefinition;
import bluelava.core.trust : ExecutionAuthorization;
import bluelava.core.types : validIdentifier;
import bluelava.wardrobe.manifest_store : authorizationPointer, decodeAuthorizationRecord,
    encodeAuthorizationRecord, validAuthorization, decodeConfigurationRecord,
    decodeGameManifestRecord, decodePrefabRecord, decodeShaderRecord, decodeStringList,
    encodeConfigurationRecord, encodeGameManifestRecord, encodePrefabRecord, encodeShaderRecord,
    encodeStringList, decodeScriptRecord, encodeScriptRecord;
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

/// Wardrobe-backed BSON resource, dynamic module, manifest, configuration, and prefab store.
final class WardrobeResourceProvider : ResourceProvider, PrefabProvider, ShaderDefinitionProvider, ScriptDefinitionProvider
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

    void release(ResourceId identifier)
    {
        (cast(void) identifier);
    }

    void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        if (client !is null)
        {
            client.close();
            client = null;
        }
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
