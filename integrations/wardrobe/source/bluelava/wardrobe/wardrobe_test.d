// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.wardrobe_test;

version (Windows)
{
    private enum nativeFixtureName = "native_module_test.dll";
}
else
{
    private enum nativeFixtureName = "native_module_test.so";
}

import bluelava.core.context;
import bluelava.core.domain : Domain, DomainConfig, DomainStepMode;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleEngineCompatibility,
    ModuleExecutionEnvironment, ModuleRegistrationStatus, ModuleVersion;
import bluelava.core.module_registry : discoverModules;
import bluelava.core.trust : ExecutionTrustPolicy, NativeModuleSource;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.sulfur.native;
import bluelava.wardrobe;
import core.stdc.stdlib : getenv;
import std.algorithm.searching : startsWith;
import std.file : exists, mkdirRecurse, read, rmdirRecurse;
import std.format : format;
import std.path : buildPath;
import std.string : indexOf;

unittest
{
    assert(wardrobeVersion().length != 0);
    assert(wardrobeVersion().startsWith("wardrobe-cabi-"));

    immutable(ubyte)[] embeddedZeroes = [0x00, 0xFF, 0x00, 0x80, 0x42];
    BsonValue original = BsonValue.makeDocument();
    original.set("title", BsonValue.fromString("Blue Lava"));
    original.set("enabled", BsonValue.fromBool(true));
    original.set("count", BsonValue.fromInt64(99));
    original.set("scale", BsonValue.fromDouble(1.5));
    original.set("blob", BsonValue.fromBinary(embeddedZeroes, 0x80));
    original.set("emptyBlob", BsonValue.fromBinary([], 0x00));
    original.set("tags", BsonValue.fromArray([
        BsonValue.fromString("alpha"),
        BsonValue.fromInt32(7),
    ]));

    immutable(ubyte)[] wire;
    assert(encodeBsonDocument(original, wire));
    assert(wire.length > 5);

    BsonValue decoded;
    assert(decodeBsonDocument(wire, decoded));
    BsonValue blobVal;
    assert(decoded.tryGet("blob", blobVal));
    assert(blobVal.kind == BsonKind.binary);
    assert(blobVal.binarySubtype == 0x80);
    assert(blobVal.binaryValue == embeddedZeroes);

    BsonValue corrupted;
    assert(!decodeBsonDocument(wire[0 .. $ - 2], corrupted));
}

unittest
{
    static ulong testSequence;
    string target = buildPath("/tmp",
        format("bluelava-wardrobe-%s", ++testSequence));
    mkdirRecurse(target);
    scope (exit) rmdirRecurse(target);

    WardrobeNativeClient writer = WardrobeNativeClient.open(target, WARDROBE_READ_WRITE);
    assert(writer !is null);
    string statusResponse = writer.execute(`{"status":"Wardrobes"}`);
    assert(statusResponse !is null && statusResponse.indexOf(`"status"`) >= 0, statusResponse);

    immutable(ubyte)[] pngWithZeroes = [0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF, 0x00, 0x0A];
    BsonValue payload = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString("@image:sprite-1")),
        BsonEntry("type", BsonValue.fromString("image")),
        BsonEntry("mediaType", BsonValue.fromString("image/png")),
        BsonEntry("data", BsonValue.fromBinary(pngWithZeroes, 0x00)),
    ]);
    BsonValue upsertCommand = BsonValue.makeDocument([
        BsonEntry("upsert", BsonValue.makeDocument([
            BsonEntry("payload", payload),
            BsonEntry("filter", BsonValue.makeDocument([
                BsonEntry("Pointer", BsonValue.fromString("@image:sprite-1")),
            ])),
            BsonEntry("options", BsonValue.makeDocument()),
        ])),
    ]);

    BsonValue upsertResult;
    string bsonError;
    assert(writer.executeBsonDocument(upsertCommand, upsertResult, bsonError), bsonError);
    assert(upsertResult.hasKey("upsert"));

    BsonValue readCommand = BsonValue.makeDocument([
        BsonEntry("read", BsonValue.makeDocument([
            BsonEntry("filter", BsonValue.makeDocument([
                BsonEntry("Pointer", BsonValue.fromString("@image:sprite-1")),
            ])),
            BsonEntry("options", BsonValue.makeDocument()),
        ])),
    ]);

    BsonValue readResult;
    assert(writer.executeBsonDocument(readCommand, readResult, bsonError), bsonError);
    BsonValue readEnvelope;
    BsonValue record;
    BsonValue dataField;
    assert(readResult.tryGet("read", readEnvelope));
    assert(readEnvelope.tryGet("Record", record));
    assert(record.tryGet("data", dataField));
    assert(dataField.kind == BsonKind.binary);
    assert(dataField.binaryValue == pngWithZeroes);
    writer.close();

    WardrobeNativeClient recovery = WardrobeNativeClient.open(target, WARDROBE_READ_WRITE);
    assert(recovery !is null);
    recovery.close();

    string openError;
    WardrobeNativeClient reader = WardrobeNativeClient.open(target,
        WARDROBE_READ_ONLY, openError);
    assert(reader !is null, openError);
    assert(reader.executeBsonDocument(readCommand, readResult, bsonError), bsonError);

    BsonValue rejectedResult;
    assert(!reader.executeBsonDocument(upsertCommand, rejectedResult, bsonError));
    assert(bsonError !is null && bsonError.indexOf(`"error"`) >= 0);
    reader.close();
}

unittest
{
    static ulong resourceTestSequence;
    string baseDir = buildPath("/tmp",
        format("bluelava-wardrobe-dynamic-%s", ++resourceTestSequence));
    string contentDb = buildPath(baseDir, "content");
    string userPrefsDb = buildPath(baseDir, "user-prefs");
    mkdirRecurse(contentDb);
    mkdirRecurse(userPrefsDb);
    scope (exit) rmdirRecurse(baseDir);

    string soPath = nativeFixtureName;
    const(char)* testSrcdir = getenv("TEST_SRCDIR");
    const(char)* testWorkspace = getenv("TEST_WORKSPACE");
    if (testSrcdir !is null && testWorkspace !is null)
    {
        import core.stdc.string : strlen;
        string srcdir = testSrcdir[0 .. strlen(testSrcdir)].idup;
        string workspace = testWorkspace[0 .. strlen(testWorkspace)].idup;
        soPath = srcdir ~ "/" ~ workspace ~ "/" ~ nativeFixtureName;
    }
    if (!exists(soPath))
    {
        soPath = "bazel-bin/" ~ nativeFixtureName;
    }
    immutable(ubyte)[] soBytes = cast(immutable(ubyte)[]) read(soPath);
    assert(soBytes.length != 0);

    immutable float[3] point = [4.0f, 0.0f, 6.0f];
    const(ubyte)[] pointBytes = (cast(const(ubyte)*) point.ptr)[0 .. point.sizeof];

    enum string gltfJson = `{
        "asset": { "version": "2.0" },
        "buffers": [{ "uri": "point.bin", "byteLength": 12 }],
        "bufferViews": [{ "buffer": 0, "byteOffset": 0, "byteLength": 12 }],
        "accessors": [{
            "bufferView": 0,
            "componentType": 5126,
            "count": 1,
            "type": "VEC3"
        }]
    }`;

    GameManifest authoredManifest;
    authoredManifest.identifier = "bluelava.game.demo";
    authoredManifest.title = "Blue Lava Wardrobe Dynamic Demo";
    authoredManifest.icon = "game://@image:icon.png";
    authoredManifest.description = "Loads manifest, modules, config, and binary assets from Wardrobe BSON";
    authoredManifest.author = "Bryan Patrick Coleman";
    authoredManifest.license = "MIT";
    authoredManifest.gameVersion = ModuleVersion(0, 1, 0);
    authoredManifest.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    authoredManifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    authoredManifest.requiredModules = ["bluelava.test.native-c"];

    DomainConfig startupDom;
    startupDom.identifier = "bluelava.domain.primary";
    startupDom.name = "Primary Simulation Domain";
    startupDom.description = "Created from Wardrobe manifest";
    startupDom.stepMode = DomainStepMode.manual;
    authoredManifest.startupDomains = [startupDom];

    ConfigurationSettingPolicy qualityPolicy;
    qualityPolicy.identifier = "graphics.shadowQuality";
    qualityPolicy.displayName = "Shadow Quality";
    qualityPolicy.description = "User-adjustable shadow level";
    qualityPolicy.valueKind = PropertyValueKind.unsignedInteger;
    qualityPolicy.defaultValue = PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 2, 0, null);
    qualityPolicy.hasMinimum = true;
    qualityPolicy.minimum = 0;
    qualityPolicy.hasMaximum = true;
    qualityPolicy.maximum = 4;
    qualityPolicy.overridableScopes = [
        ConfigurationScope.userPreferences,
        ConfigurationScope.runtimeState,
    ];
    authoredManifest.settings = [qualityPolicy];

    string err;
    WardrobeResourceProvider builderStore = WardrobeResourceProvider.open(
        contentDb, WARDROBE_READ_WRITE, err);
    assert(builderStore !is null, err);

    ResourceMetadata binMeta;
    binMeta.typeName = "buffer";
    binMeta.mediaType = "application/octet-stream";
    binMeta.binarySubtype = 0x80;
    assert(builderStore.upsertResource(ResourceId("@asset:models/point.bin"),
        pointBytes, binMeta, err), err);

    ResourceMetadata gltfMeta;
    gltfMeta.typeName = "gltf";
    gltfMeta.mediaType = "model/gltf+json";
    gltfMeta.dependencies = ["@asset:models/point.bin"];
    assert(builderStore.upsertResource(ResourceId("@asset:models/point.gltf"),
        cast(const(ubyte)[]) gltfJson, gltfMeta, err), err);

    assert(builderStore.upsertNativeModule("bluelava.test.native-c", soBytes, err), err);
    assert(builderStore.upsertManifest(authoredManifest, err), err);
    builderStore.destroy();

    WardrobeResourceProvider userStoreWriter = WardrobeResourceProvider.open(
        userPrefsDb, WARDROBE_READ_WRITE, err);
    assert(userStoreWriter !is null, err);
    ConfigurationLayer userPrefsLayer;
    userPrefsLayer.scopeLevel = ConfigurationScope.userPreferences;
    userPrefsLayer.sourceIdentifier = "user.profile";
    userPrefsLayer.entries = [
        ConfigurationEntry("graphics.shadowQuality",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 4, 0, null)),
    ];
    assert(userStoreWriter.upsertConfiguration(userPrefsLayer, err), err);

    ConfigurationLayer illegalRuntimeLayer;
    illegalRuntimeLayer.scopeLevel = ConfigurationScope.runtimeState;
    illegalRuntimeLayer.sourceIdentifier = "live.tick";
    assert(!userStoreWriter.upsertConfiguration(illegalRuntimeLayer, err));
    userStoreWriter.destroy();

    WardrobeNativeClient contentCheckpoint = WardrobeNativeClient.open(contentDb, WARDROBE_READ_WRITE);
    assert(contentCheckpoint !is null);
    contentCheckpoint.close();
    WardrobeNativeClient prefsCheckpoint = WardrobeNativeClient.open(userPrefsDb, WARDROBE_READ_WRITE);
    assert(prefsCheckpoint !is null);
    prefsCheckpoint.close();

    WardrobeResourceProvider runtimeContent = WardrobeResourceProvider.open(
        contentDb, WARDROBE_READ_ONLY, err);
    assert(runtimeContent !is null, err);
    assert(runtimeContent.exists(ResourceId("@asset:models/point.gltf")));
    assert(!runtimeContent.exists(ResourceId("@asset:models/missing.gltf")));

    size_t assetCount;
    assert(runtimeContent.countDrawer("asset", assetCount, err), err);
    assert(assetCount == 2);

    ResourceMetadata projectedMeta = runtimeContent.metadata(ResourceId("@asset:models/point.gltf"));
    assert(projectedMeta.typeName == "gltf");
    assert(projectedMeta.mediaType == "model/gltf+json");
    assert(projectedMeta.dependencies.length == 1);
    assert(projectedMeta.dependencies[0] == "@asset:models/point.bin");
    assert(!runtimeContent.upsertManifest(authoredManifest, err));

    EngineContext context = EngineContext.create();
    assert(context !is null);
    assert(context.resources().add("asset", runtimeContent));

    // An untrusted source loads nothing until the policy permits it.
    ExecutionTrustPolicy untrusted;
    WardrobeModuleDiscovery deniedDiscovery = new WardrobeModuleDiscovery(runtimeContent,
        context.modules(), context.types(), NativeModuleSource.communityModification,
        contentDb, untrusted);
    assert(discoverModules(context.modules(), deniedDiscovery) == ModuleRegistrationStatus.success);
    assert(context.modules().count() == 0);
    assert(deniedDiscovery.libraries().length == 0);
    assert(deniedDiscovery.denials().length == 1);
    assert(deniedDiscovery.denials()[0].candidate.identifier == "@module:bluelava.test.native-c");

    ExecutionTrustPolicy authorized;
    authorized.authorize(deniedDiscovery.denials()[0].candidate);
    WardrobeModuleDiscovery moduleDiscovery = new WardrobeModuleDiscovery(runtimeContent,
        context.modules(), context.types(), NativeModuleSource.communityModification,
        contentDb, authorized);
    assert(discoverModules(context.modules(), moduleDiscovery) ==
        ModuleRegistrationStatus.success);
    assert(moduleDiscovery.denials().length == 0);
    assert(context.modules().count() == 1);

    GameManifest loadedManifest;
    assert(runtimeContent.readManifest("bluelava.game.demo", loadedManifest, err), err);
    assert(loadedManifest.icon == authoredManifest.icon);
    assert(context.applyManifest(loadedManifest) == ManifestStatus.success);
    assert(context.modules().moduleIsActive("bluelava.test.native-c"));

    Domain primaryDomain;
    assert(context.domains().lookup("bluelava.domain.primary", primaryDomain));

    WardrobeResourceProvider runtimeUserPrefs = WardrobeResourceProvider.open(
        userPrefsDb, WARDROBE_READ_ONLY, err);
    assert(runtimeUserPrefs !is null, err);
    scope (exit) runtimeUserPrefs.destroy();

    ConfigurationLayer[] userLayers;
    assert(runtimeUserPrefs.readAllConfigurations(userLayers, err), err);
    assert(userLayers.length == 1);
    assert(context.configuration().applyLayer(userLayers[0],
        context.modules().actualExecutionEnvironment()) == ManifestStatus.success);

    PropertyValue effectiveQuality;
    ConfigurationScope winningScope;
    assert(context.configuration().resolve("graphics.shadowQuality",
        effectiveQuality, winningScope));
    assert(effectiveQuality.unsignedValue == 4);
    assert(winningScope == ConfigurationScope.userPreferences);

    OwnedResource gltfOwned = runtimeContent.retrieve(ResourceId("@asset:models/point.gltf"));
    assert(gltfOwned.bytes.length == gltfJson.length);

    // Sulfur reads the document through the context's providers and resolves its buffer beside it.
    import std.string : toStringz;
    string document = context.resources().nativeLocation("@asset:models/point.gltf");
    assert(document.length != 0);
    sulfur_asset_resource buffer;
    sulfur_asset_location location;
    assert(sulfur_asset_resolve(document.toStringz, "point.bin", 64, null, &buffer, &location) ==
        SULFUR_STATUS_SUCCESS);
    float[3] values = (cast(const(float)*) buffer.data)[0 .. 3];
    sulfur_asset_resource_release(&buffer);
    assert(values[0] == 4.0f && values[1] == 0.0f && values[2] == 6.0f);
    context.destroy();
}

private GameManifest minimalHeadlessManifest(string identifier)
{
    GameManifest manifest;
    manifest.identifier = identifier;
    manifest.title = "Game Database Test";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    return manifest;
}

// The game database opens read-only, selects its only manifest, and refuses to guess between several.
unittest
{
    import std.file : tempDir;

    static ulong gameDatabaseSequence;
    string baseDir = buildPath(tempDir(), format("bluelava-game-database-%s", ++gameDatabaseSequence));
    string single = buildPath(baseDir, "single");
    string several = buildPath(baseDir, "several");
    mkdirRecurse(single);
    mkdirRecurse(several);
    scope (exit) rmdirRecurse(baseDir);

    string err;
    WardrobeResourceProvider writer = WardrobeResourceProvider.open(single, WARDROBE_READ_WRITE, err);
    assert(writer !is null, err);
    assert(writer.upsertManifest(minimalHeadlessManifest("bluelava.test.game.single"), err), err);
    writer.destroy();

    writer = WardrobeResourceProvider.open(several, WARDROBE_READ_WRITE, err);
    assert(writer !is null, err);
    assert(writer.upsertManifest(minimalHeadlessManifest("bluelava.test.game.first"), err), err);
    assert(writer.upsertManifest(minimalHeadlessManifest("bluelava.test.game.second"), err), err);
    writer.destroy();

    foreach (database; [single, several])
    {
        WardrobeNativeClient checkpoint = WardrobeNativeClient.open(database, WARDROBE_READ_WRITE);
        assert(checkpoint !is null);
        checkpoint.close();
    }

    GameDatabase game;
    assert(openGameDatabase(single, null, game, err), err);
    assert(game.manifest.identifier == "bluelava.test.game.single");
    ResourceMetadata ignored;
    assert(!game.content.upsertResource(ResourceId("@asset:written-during-play"), [1, 2], ignored, err));
    game.content.destroy();

    assert(!openGameDatabase(several, null, game, err));
    assert(err.indexOf("2 manifests") >= 0, err);
    assert(game.content is null);

    assert(openGameDatabase(several, "bluelava.test.game.second", game, err), err);
    assert(game.manifest.identifier == "bluelava.test.game.second");
    game.content.destroy();

    assert(!openGameDatabase(several, "bluelava.test.game.absent", game, err));
    assert(!openGameDatabase(null, null, game, err));
    assert(!openGameDatabase(buildPath(baseDir, "missing"), null, game, err));
}

// P06: prefabs round-trip through Wardrobe and load on demand through the PrefabRegistry.
unittest
{
    import bluelava.core.prefab;
    import bluelava.core.entity_model : EntityReference;
    import bluelava.core.types : PropertyMapEntry;
    import std.file : tempDir;

    static ulong prefabSequence;
    string location = buildPath(tempDir(), format("bluelava-wardrobe-prefab-%s", ++prefabSequence));
    mkdirRecurse(location);
    scope (exit) rmdirRecurse(location);

    PrefabPropertyValue points;
    points.identifier = "points";
    points.value = PropertyValue(PropertyValueKind.signedInteger, false, 250, 0, 0, null);
    PrefabPropertyValue label;
    label.identifier = "label";
    label.value = PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "leader");
    label.untypedNumeric = false;
    PrefabPropertyValue payload;
    payload.identifier = "payload";
    payload.value.kind = PropertyValueKind.map;
    PropertyValue binary = PropertyValue(PropertyValueKind.bytes);
    binary.bytesValue = [4, 9, 27];
    PropertyValue items = PropertyValue(PropertyValueKind.array);
    items.arrayValue = [binary].idup;
    payload.value.mapValue = [PropertyMapEntry("items", items)].idup;
    PrefabComponentTemplate health;
    health.typeIdentifier = "bluelava.test.wardrobe.health";
    health.properties = [points, label, payload];

    PrefabEntityTemplate leader;
    leader.localId = "leader";
    leader.name = "Leader";
    leader.tags = ["squad", "command"];
    leader.components = [health];
    PrefabRelationshipTemplate follows;
    follows.name = "follows";
    follows.targetLocalId = "leader";
    PrefabEntityTemplate follower;
    follower.localId = "follower";
    follower.activation = PrefabActivation.inactive;
    follower.relationships = [follows];

    Prefab squad;
    squad.identifier = "bluelava.test.wardrobe.squad";
    squad.displayName = "Squad";
    squad.entities = [leader, follower];

    PrefabEntityTemplate eliteLeader;
    eliteLeader.localId = "leader";
    eliteLeader.tags = ["elite"];
    Prefab elite;
    elite.identifier = "bluelava.test.wardrobe.elite";
    elite.displayName = "Elite Squad";
    elite.basePrefabIdentifier = squad.identifier;
    elite.entities = [eliteLeader];

    string err;
    WardrobeResourceProvider writer = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, err);
    assert(writer !is null, err);
    assert(writer.upsertPrefab(squad, err), err);
    assert(writer.upsertPrefab(elite, err), err);

    Prefab external = squad;
    external.identifier = "bluelava.test.wardrobe.external";
    external.entities = squad.entities.dup;
    external.entities[1].relationships = [follows];
    external.entities[1].relationships[0].targetLocalId = null;
    external.entities[1].relationships[0].externalTarget = EntityReference("domain", 1, 7, 1, 1);
    assert(!writer.upsertPrefab(external, err));
    assert(err.indexOf("outside the prefab") >= 0, err);
    Prefab empty;
    empty.identifier = "bluelava.test.wardrobe.empty";
    assert(!writer.upsertPrefab(empty, err));
    writer.destroy();

    WardrobeNativeClient checkpoint = WardrobeNativeClient.open(location, WARDROBE_READ_WRITE);
    assert(checkpoint !is null);
    checkpoint.close();

    WardrobeResourceProvider content = WardrobeResourceProvider.open(location, WARDROBE_READ_ONLY, err);
    assert(content !is null, err);
    scope (exit) content.destroy();
    assert(content.prefabExists(squad.identifier));
    assert(!content.prefabExists("bluelava.test.wardrobe.external"));

    Prefab loaded;
    assert(content.loadPrefab(squad.identifier, loaded, err), err);
    assert(loaded.identifier == squad.identifier && loaded.displayName == "Squad");
    assert(loaded.entities.length == 2);
    assert(loaded.entities[0].tags == ["squad", "command"]);
    assert(loaded.entities[0].components[0].typeIdentifier == "bluelava.test.wardrobe.health");
    assert(loaded.entities[0].components[0].properties[0].value.signedValue == 250);
    assert(loaded.entities[0].components[0].properties[1].value.stringValue == "leader");
    auto loadedPayload = loaded.entities[0].components[0].properties[2].value;
    assert(loadedPayload.mapValue[0].key == "items");
    assert(loadedPayload.mapValue[0].value.arrayValue[0].bytesValue == [4, 9, 27]);
    assert(loaded.entities[1].activation == PrefabActivation.inactive);
    assert(loaded.entities[1].relationships[0].targetLocalId == "leader");
    assert(!content.loadPrefab("bluelava.test.wardrobe.absent", loaded, err));

    auto registry = new PrefabRegistry(null, content);
    assert(registry.has(elite.identifier));
    Prefab merged;
    string subject;
    assert(registry.resolveMerged(elite.identifier, merged, subject) == PrefabStatus.success, subject);
    assert(merged.entities.length == 2);
    assert(merged.entities[0].components.length == 1);
}

// Shader definitions round-trip through the `shader` drawer; their compiled programs are binary
// resources beside them.
unittest
{
    import bluelava.core.shader_model;
    import std.file : tempDir;

    static ulong shaderSequence;
    string location = buildPath(tempDir(), format("bluelava-wardrobe-shader-%s", ++shaderSequence));
    mkdirRecurse(location);
    scope (exit) rmdirRecurse(location);

    ShaderDefinition glow;
    glow.identifier = "bluelava.test.wardrobe.glow";
    glow.displayName = "Glow";
    glow.kind = ShaderKind.postProcess;
    glow.stages = [ShaderStageProgram(ShaderStage.fragment, "game://@shaderprogram:glow.frag",
        "main", "game://@shadersource:glow.frag")];
    glow.parameterBlockSize = 8;
    glow.parameters = [ShaderParameter("strength", ShaderParameterType.float32, 0, 1, [0.5]),
        ShaderParameter("radius", ShaderParameterType.float32, 4, 1, [2])];
    glow.textures = [ShaderTextureBinding("frame", 0), ShaderTextureBinding("noise", 1, "game://noise.png")];

    ShaderDefinition blur;
    blur.identifier = "bluelava.test.wardrobe.blur";
    blur.kind = ShaderKind.compute;
    blur.stages = [ShaderStageProgram(ShaderStage.compute, "game://@shaderprogram:blur.comp")];
    blur.parameterBlockSize = 4;
    blur.parameters = [ShaderParameter("count", ShaderParameterType.uint32, 0)];
    blur.compute.localSize = [64, 1, 1];
    blur.compute.sharedMemoryBytes = 1024;
    blur.compute.bindings = [ShaderBinding(0, ShaderBindingKind.storageBuffer, ShaderBindingAccess.read),
        ShaderBinding(1, ShaderBindingKind.uniformBuffer)];
    blur.compute.requiredFeatures = ["float_64"];

    string err;
    WardrobeResourceProvider writer = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, err);
    assert(writer !is null, err);
    assert(writer.upsertShaderDefinition(glow, err), err);
    assert(writer.upsertShaderDefinition(blur, err), err);
    ResourceMetadata programMetadata;
    programMetadata.mediaType = "application/spirv";
    assert(writer.upsertResource(ResourceId("@shaderprogram:glow.frag"), [3, 2, 35, 7], programMetadata, err), err);

    ShaderDefinition invalid = glow;
    invalid.identifier = "bluelava.test.wardrobe.invalid";
    invalid.textures = [ShaderTextureBinding("noise", 1)];
    assert(!writer.upsertShaderDefinition(invalid, err));
    assert(err.indexOf("consecutive") >= 0, err);
    invalid = blur;
    invalid.identifier = "bluelava.test.wardrobe.invalid";
    invalid.stages = [ShaderStageProgram(ShaderStage.fragment, "game://x")];
    assert(!writer.upsertShaderDefinition(invalid, err));
    writer.destroy();

    WardrobeNativeClient checkpoint = WardrobeNativeClient.open(location, WARDROBE_READ_WRITE);
    assert(checkpoint !is null);
    checkpoint.close();

    WardrobeResourceProvider content = WardrobeResourceProvider.open(location, WARDROBE_READ_ONLY, err);
    assert(content !is null, err);
    scope (exit) content.destroy();
    ShaderDefinitionProvider definitions = content;
    assert(definitions.shaderExists(glow.identifier));
    assert(!definitions.shaderExists("bluelava.test.wardrobe.invalid"));

    ShaderDefinition loaded;
    assert(definitions.loadShaderDefinition(glow.identifier, loaded, err), err);
    assert(loaded == glow);
    assert(definitions.loadShaderDefinition(blur.identifier, loaded, err), err);
    assert(loaded == blur);
    assert(!definitions.loadShaderDefinition("bluelava.test.wardrobe.absent", loaded, err));
    assert(content.retrieve(ResourceId("@shaderprogram:glow.frag")).bytes == [3, 2, 35, 7]);

    auto bufferedLocation = buildPath(location, "buffered");
    mkdirRecurse(bufferedLocation);
    auto buffered = WardrobeResourceProvider.open(bufferedLocation, WARDROBE_READ_WRITE, err);
    assert(buffered !is null, err);
    scope (exit) buffered.destroy();
    glow.drawBuffers = [ShaderDrawBuffer(0, ShaderBindingKind.uniformBuffer, "game://@resource:blend")];
    assert(buffered.upsertShaderDefinition(glow, err), err);
    assert(buffered.loadShaderDefinition(glow.identifier, loaded, err), err);
    assert(loaded == glow);
}

// Input definitions, user input preferences, UI definitions, and extended manifest fields
// round-trip cleanly through singular Wardrobe drawers and survive read-only opens.
unittest
{
    import bluelava.modules.input.api;
    import bluelava.modules.ui.api;
    import std.file : tempDir;

    static ulong inputUiSequence;
    string gameLocation = buildPath(tempDir(), format("bluelava-wardrobe-input-ui-game-%s", ++inputUiSequence));
    string userLocation = buildPath(tempDir(), format("bluelava-wardrobe-input-ui-user-%s", inputUiSequence));
    mkdirRecurse(gameLocation);
    mkdirRecurse(userLocation);
    scope (exit) rmdirRecurse(gameLocation);
    scope (exit) rmdirRecurse(userLocation);

    // 1. Extended manifest with inputDefinitions and startupInterfaces
    GameManifest manifest;
    manifest.identifier = "bluelava.test.input_ui_game";
    manifest.title = "Input & UI Roundtrip";
    manifest.description = "Round-trip test for input and UI Wardrobe records";
    manifest.author = "Bryan Patrick Coleman";
    manifest.license = "MIT";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.headless];
    DomainConfig gameplayDom;
    gameplayDom.identifier = "gameplay";
    gameplayDom.name = "Gameplay";
    gameplayDom.description = "Gameplay domain";
    gameplayDom.stepMode = DomainStepMode.manual;
    manifest.startupDomains = [gameplayDom];
    manifest.inputDefinitions = ["game://@input:core_controls"];
    StartupUiInterface hudStartup;
    hudStartup.interfaceIdentifier = "game://@ui:main_hud";
    hudStartup.instanceIdentifier = "hud";
    hudStartup.domainIdentifier = "gameplay";
    hudStartup.visible = true;
    manifest.startupInterfaces = [hudStartup];

    // 2. InputDefinitionDocument with contexts, actions, and diverse bindings
    InputDefinitionDocument inputDoc;
    inputDoc.identifier = "core_controls";
    inputDoc.origin = "game";

    InputContextDefinition gameplayCtx;
    gameplayCtx.identifier = "gameplay";
    gameplayCtx.displayName = "Gameplay";
    gameplayCtx.priority = 10;
    gameplayCtx.consumesMatchedInputs = true;
    gameplayCtx.activeByDefault = true;

    InputContextDefinition globalCtx;
    globalCtx.identifier = "global";
    globalCtx.displayName = "Global";
    globalCtx.priority = 100;
    globalCtx.globalContext = true;
    globalCtx.activeByDefault = true;
    inputDoc.contexts = [gameplayCtx, globalCtx];

    InputActionDefinition moveAction;
    moveAction.identifier = "move";
    moveAction.displayName = "Move";
    moveAction.valueKind = InputActionValueKind.vector2;

    InputActionDefinition jumpAction;
    jumpAction.identifier = "jump";
    jumpAction.displayName = "Jump";
    jumpAction.valueKind = InputActionValueKind.digital;

    InputActionDefinition pauseAction;
    pauseAction.identifier = "pause";
    pauseAction.displayName = "Pause";
    pauseAction.valueKind = InputActionValueKind.digital;
    pauseAction.globalAction = true;
    inputDoc.actions = [moveAction, jumpAction, pauseAction];

    InputBindingDefinition wasd;
    wasd.identifier = "move_wasd";
    wasd.action = "move";
    wasd.context = "gameplay";
    wasd.kind = InputBindingKind.composite2D;
    wasd.up = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.w");
    wasd.down = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.s");
    wasd.left = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.a");
    wasd.right = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.d");

    InputBindingDefinition stickX;
    stickX.identifier = "move_stick_x";
    stickX.action = "move";
    stickX.context = "gameplay";
    stickX.kind = InputBindingKind.control;
    stickX.targetAxis = InputBindingAxis.x;
    stickX.primary = InputControlMatch(InputDeviceClassification.controller, "", InputControlKind.absoluteAxis, "controller.left_x");
    stickX.deadZone = 0.18;
    stickX.sensitivity = 1.25;
    stickX.invert = true;

    InputBindingDefinition jumpChord;
    jumpChord.identifier = "jump_space";
    jumpChord.action = "jump";
    jumpChord.context = "gameplay";
    jumpChord.kind = InputBindingKind.control;
    jumpChord.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");
    jumpChord.requiredModifiers = InputModifier.shift;
    jumpChord.repeatEnabled = true;
    jumpChord.repeatDelaySeconds = 0.3;
    jumpChord.repeatIntervalSeconds = 0.08;
    inputDoc.bindings = [wasd, stickX, jumpChord];

    // 3. UiDefinition spanning control families, selection groups, bindings, actions, and handlers
    UiControlDescription labelCtrl;
    labelCtrl.kind = UiControlKind.label;
    labelCtrl.identifier = "score_lbl";
    labelCtrl.text = "Score: 0";
    labelCtrl.textWrap = UiTextWrap.word;
    labelCtrl.icon = "content://@asset:coin.png";
    labelCtrl.iconWidth = 48;
    labelCtrl.iconHeight = 40;
    labelCtrl.hasStyle = true;
    UiStyleStateOverride shadowed;
    shadowed.fields = UiStyleField.textShadow;
    shadowed.textShadowColor = UiColor(0, 0, 0, 0.5);
    shadowed.textShadowOffsetX = 1;
    shadowed.textShadowOffsetY = 2;
    shadowed.textShadowBlur = 3;
    labelCtrl.style.states = [shadowed];

    UiControlDescription toggleBtn;
    toggleBtn.kind = UiControlKind.button;
    toggleBtn.identifier = "mute_btn";
    toggleBtn.text = "Mute";
    toggleBtn.toggle = true;
    toggleBtn.defaultAction = true;

    UiControlDescription triCheck;
    triCheck.kind = UiControlKind.checkbox;
    triCheck.identifier = "all_chk";
    triCheck.text = "Select All";
    triCheck.threeState = true;
    triCheck.value = 2;
    triCheck.hasIndicatorGeometry = true;
    triCheck.indicatorGeometry.width = 32;
    triCheck.indicatorGeometry.gap = 12;

    UiControlDescription radioA;
    radioA.kind = UiControlKind.radioButton;
    radioA.identifier = "diff_easy";
    radioA.text = "Easy";
    radioA.selectionGroup = "difficulty";

    UiControlDescription sw;
    sw.kind = UiControlKind.toggleSwitch;
    sw.identifier = "vsync_sw";
    sw.text = "V-Sync";
    sw.value = 1;

    UiControlDescription volSlider;
    volSlider.kind = UiControlKind.slider;
    volSlider.identifier = "vol_slider";
    volSlider.minimum = 0.0;
    volSlider.maximum = 1.0;
    volSlider.step = 0.05;
    volSlider.value = 0.7;
    volSlider.tickCount = 5;
    volSlider.showValueDisplay = true;
    volSlider.hasSliderGeometry = true;
    volSlider.sliderGeometry = UiSliderGeometry(32, 30, 28);

    UiControlDescription nameField;
    nameField.kind = UiControlKind.textField;
    nameField.identifier = "name_input";
    nameField.textField.placeholder = "Pilot name";
    nameField.textField.maxCharacters = 32;

    UiControlDescription searchDd;
    searchDd.kind = UiControlKind.dropdown;
    searchDd.identifier = "weapon_dd";
    searchDd.dropdownKind = UiDropdownKind.typeahead;
    UiDropdownItem ddItem;
    ddItem.id = 1;
    ddItem.label = "Plasma Cutter";
    searchDd.dropdownItems = [ddItem];

    UiControlDescription dlg;
    dlg.kind = UiControlKind.modal;
    dlg.identifier = "quit_dlg";
    dlg.modal.variant = UiModalVariant.dialog;
    dlg.modal.title = "Confirm Quit";
    dlg.modal.blocking = true;
    UiModalActionDescription okAct;
    okAct.id = 1;
    okAct.label = "OK";
    okAct.defaultAction = true;
    dlg.modalActions = [okAct];

    UiControlDescription tree;
    tree.kind = UiControlKind.collection;
    tree.identifier = "inv_tree";
    tree.collection.tree = true;
    tree.collection.multiple = true;
    UiCollectionItem rootItem;
    rootItem.id = 10;
    rootItem.text = "Equipment";
    tree.collectionItems = [rootItem];

    UiControlDescription prog;
    prog.kind = UiControlKind.progress;
    prog.identifier = "shield_prog";
    prog.progress.mode = UiProgressMode.determinate;
    prog.progress.state = UiProgressState.active;
    prog.progress.minimum = 0.0;
    prog.progress.maximum = 100.0;
    prog.progress.value = 85.0;

    UiControlDescription tabs;
    tabs.kind = UiControlKind.tabs;
    tabs.identifier = "hud_tabs";
    tabs.tabs.dragReorder = true;

    UiControlDescription split;
    split.kind = UiControlKind.splitter;
    split.identifier = "hud_split";
    split.splitter.collapsible = true;

    UiControlDescription scroll;
    scroll.kind = UiControlKind.scrollbar;
    scroll.identifier = "hud_scroll";
    scroll.scrollbar.visibility = UiScrollbarVisibility.always;

    UiDefinition uiDef;
    uiDef.identifier = "main_hud";
    uiDef.displayName = "Main HUD";
    uiDef.theme = "dark";
    uiDef.scaling = UiScaling(true, 1280, 720, UiScaleMode.height);
    uiDef.domainIdentifier = "gameplay";
    uiDef.root.kind = UiControlKind.column;
    uiDef.root.identifier = "hud_root";
    uiDef.root.children = [
        labelCtrl, toggleBtn, triCheck, radioA, sw, volSlider,
        nameField, searchDd, dlg, tree, prog, tabs, split, scroll
    ];

    UiSelectionGroupDescription diffGroup;
    diffGroup.identifier = "difficulty";
    diffGroup.policy = UiSelectionPolicy.required;
    uiDef.selectionGroups = [diffGroup];

    UiDefinitionBinding volBind;
    volBind.controlIdentifier = "vol_slider";
    volBind.targetKind = UiDefinitionBindingTargetKind.userPreference;
    volBind.settingIdentifier = "audio.masterVolume";
    volBind.direction = UiDefinitionBindingDirection.both;
    uiDef.bindings = [volBind];

    UiDefinitionAction actDef;
    actDef.controlIdentifier = "mute_btn";
    actDef.triggerEvent = UiEventKind.activated;
    actDef.actionIdentifier = "pause";
    uiDef.actions = [actDef];

    UiDefinitionHandler handlerDef;
    handlerDef.controlIdentifier = "quit_dlg";
    handlerDef.triggerEvent = UiEventKind.modalResult;
    handlerDef.scriptIdentifier = "game://@script:hud";
    handlerDef.handlerFunction = "onQuitResult";
    uiDef.scriptHandlers = [handlerDef];

    string err;
    WardrobeResourceProvider writer = WardrobeResourceProvider.open(gameLocation, WARDROBE_READ_WRITE, err);
    assert(writer !is null, err);
    assert(writer.upsertManifest(manifest, err), err);
    assert(writer.upsertInputDefinition(inputDoc, err), err);
    assert(writer.upsertUiDefinition(uiDef, err), err);
    writer.destroy();

    // Checkpoint before read-only open
    WardrobeNativeClient checkpoint = WardrobeNativeClient.open(gameLocation, WARDROBE_READ_WRITE);
    assert(checkpoint !is null);
    checkpoint.close();

    // Open game database READ-ONLY and verify every record round-trips accurately
    WardrobeResourceProvider reader = WardrobeResourceProvider.open(gameLocation, WARDROBE_READ_ONLY, err);
    assert(reader !is null, err);
    scope (exit) reader.destroy();

    GameManifest loadedManifest;
    assert(reader.readManifest(manifest.identifier, loadedManifest, err), err);
    assert(loadedManifest.inputDefinitions == ["game://@input:core_controls"]);
    assert(loadedManifest.startupInterfaces.length == 1);
    assert(loadedManifest.startupInterfaces[0].interfaceIdentifier == "game://@ui:main_hud");
    assert(loadedManifest.startupInterfaces[0].instanceIdentifier == "hud");

    InputDefinitionProvider inputProv = reader;
    assert(inputProv.inputDefinitionExists("core_controls"));
    InputDefinitionDocument loadedInput;
    assert(inputProv.loadInputDefinition("core_controls", loadedInput, err), err);
    assert(loadedInput.identifier == "core_controls");
    assert(loadedInput.contexts.length == 2);
    assert(loadedInput.contexts[1].globalContext);
    assert(loadedInput.actions.length == 3);
    assert(loadedInput.actions[0].valueKind == InputActionValueKind.vector2);
    assert(loadedInput.bindings.length == 3);
    assert(loadedInput.bindings[0].kind == InputBindingKind.composite2D);
    assert(loadedInput.bindings[0].down.control == "key.s");
    assert(loadedInput.bindings[1].deadZone == 0.18 && loadedInput.bindings[1].invert);
    assert(loadedInput.bindings[2].requiredModifiers == InputModifier.shift && loadedInput.bindings[2].repeatEnabled);

    UiDefinitionProvider uiProv = reader;
    assert(uiProv.uiDefinitionExists("main_hud"));
    UiDefinition loadedUi;
    assert(uiProv.loadUiDefinition("main_hud", loadedUi, err), err);
    assert(loadedUi.identifier == "main_hud");
    assert(loadedUi.theme == "dark");
    assert(loadedUi.root.children.length == 14);
    assert(loadedUi.root.children[1].toggle);
    assert(loadedUi.root.children[2].threeState && loadedUi.root.children[2].value == 2);
    assert(loadedUi.scaling.enabled && loadedUi.scaling.mode == UiScaleMode.height &&
        loadedUi.scaling.referenceWidth == 1280 && loadedUi.scaling.referenceHeight == 720);
    assert(loadedUi.root.children[0].icon == "content://@asset:coin.png" &&
        loadedUi.root.children[0].iconWidth == 48 && loadedUi.root.children[0].iconHeight == 40);
    const shadow = loadedUi.root.children[0].style.states[0];
    assert((shadow.fields & UiStyleField.textShadow) && shadow.textShadowColor.a == 0.5f &&
        shadow.textShadowOffsetX == 1 && shadow.textShadowOffsetY == 2 && shadow.textShadowBlur == 3);
    assert(loadedUi.root.children[2].hasIndicatorGeometry &&
        loadedUi.root.children[2].indicatorGeometry.width == 32 && loadedUi.root.children[2].indicatorGeometry.gap == 12);
    assert(loadedUi.root.children[5].hasSliderGeometry && loadedUi.root.children[5].sliderGeometry.trackThickness == 32 &&
        loadedUi.root.children[5].sliderGeometry.handleWidth == 30 && loadedUi.root.children[5].sliderGeometry.handleHeight == 28);
    assert(loadedUi.root.children[5].tickCount == 5 && loadedUi.root.children[5].showValueDisplay);
    assert(loadedUi.root.children[6].textField.placeholder == "Pilot name");
    assert(loadedUi.root.children[7].dropdownKind == UiDropdownKind.typeahead);
    assert(loadedUi.root.children[8].modal.variant == UiModalVariant.dialog && loadedUi.root.children[8].modalActions.length == 1);
    assert(loadedUi.root.children[9].collection.tree && loadedUi.root.children[9].collectionItems.length == 1);
    assert(loadedUi.root.children[10].progress.value == 85.0);
    assert(loadedUi.selectionGroups.length == 1 && loadedUi.selectionGroups[0].identifier == "difficulty");
    assert(loadedUi.bindings.length == 1 && loadedUi.bindings[0].settingIdentifier == "audio.masterVolume");
    assert(loadedUi.actions.length == 1 && loadedUi.actions[0].actionIdentifier == "pause");
    assert(loadedUi.scriptHandlers.length == 1 && loadedUi.scriptHandlers[0].handlerFunction == "onQuitResult");

    // 4. Separate user-config database for InputUserPreferences
    WardrobeResourceProvider userStore = WardrobeResourceProvider.open(userLocation, WARDROBE_READ_WRITE, err);
    assert(userStore !is null, err);
    InputUserPreferences prefs;
    prefs.gameIdentifier = manifest.identifier;
    InputBindingOverride ov;
    ov.bindingIdentifier = jumpChord.identifier;
    ov.action = "jump";
    ov.context = "gameplay";
    InputBindingDefinition reboundJump = jumpChord;
    reboundJump.primary.control = "key.e";
    reboundJump.requiredModifiers = 0;
    ov.binding = reboundJump;
    prefs.overrides = [ov];
    assert(userStore.saveInputUserPreferences(prefs, err), err);
    import bluelava.core.configuration : runtimeUserPreferenceSource;
    ConfigurationLayer legacy;
    legacy.scopeLevel = ConfigurationScope.userPreferences;
    legacy.sourceIdentifier = "legacy.preferences";
    PropertyValue enabled;
    enabled.kind = PropertyValueKind.boolean;
    enabled.booleanValue = true;
    legacy.entries = [ConfigurationEntry("accessibility.captions", enabled)];
    assert(userStore.upsertConfiguration(legacy, err), err);
    ConfigurationLayer loadedSettings;
    assert(userStore.loadUserPreferences(loadedSettings, err), err);
    assert(loadedSettings.sourceIdentifier == runtimeUserPreferenceSource);
    assert(loadedSettings.entries.length == 1 && loadedSettings.entries[0].value.booleanValue);
    loadedSettings.entries = [];
    assert(userStore.saveUserPreferences(loadedSettings, err), err);
    userStore.destroy();

    WardrobeResourceProvider userReader = WardrobeResourceProvider.open(userLocation, WARDROBE_READ_WRITE, err);
    assert(userReader !is null, err);
    scope (exit) userReader.destroy();
    InputUserPreferences loadedPrefs;
    assert(userReader.loadInputUserPreferences(manifest.identifier, loadedPrefs, err), err);
    assert(loadedPrefs.overrides.length == 1);
    assert(loadedPrefs.overrides[0].action == "jump");
    assert(userReader.loadUserPreferences(loadedSettings, err), err);
    assert(loadedSettings.entries.length == 0);
    assert(loadedPrefs.overrides[0].binding.primary.control == "key.e");
}

unittest
{
    // Section 8, 13, 17, 18: WardrobePersistenceStorageProvider (checkpoints, incremental tombstones,
    // binary payloads without Base64, interrupted-write crash safety, multi-scope isolation) +
    // DomainConfig (maxElapsedNanoseconds, maxFixedSteps) and GameManifest.persistence round-trip.
    import bluelava.core.context : EngineContext;
    import bluelava.core.domain : Domain, DomainConfig, DomainStatus, DomainStepMode;
    import bluelava.core.entity_model : Entity, EntityConfig, EntityStatus;
    import bluelava.core.persistence;
    import bluelava.wardrobe.game_database : openGameDatabase, openPersistenceDatabase;
    import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;
    import std.path : buildPath;
    import std.uuid : randomUUID;

    string root = buildPath(tempDir(), "bluelava-wardrobe-persist-" ~ randomUUID().toString());
    mkdirRecurse(root);
    scope (exit) rmdirRecurse(root);

    string gameDbPath = buildPath(root, "game.wdb");
    string saveDbPath = buildPath(root, "saves.wdb");
    string err;

    // 1. Round-trip DomainConfig (maxElapsedNanoseconds, maxFixedSteps) + GameManifest.persistence
    //    through a read-only installed game database!
    {
        auto writer = WardrobeResourceProvider.open(gameDbPath, WARDROBE_READ_WRITE, err);
        assert(writer !is null, err);
        GameManifest m;
        m.identifier = "persist-test-game";
        m.title = "Persistence Test Game";
        m.description = "Tests simulation config and persistence manifest storage";
        m.author = "Blue Lava";
        m.license = "MIT";
        m.gameVersion = ModuleVersion(1, 0, 0);
        m.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        m.supportedEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.client];

        DomainConfig dom;
        dom.identifier = "physics-sim";
        dom.name = "Physics Simulation";
        dom.description = "Custom clamped fixed-step domain";
        dom.stepMode = DomainStepMode.fixed;
        dom.fixedDeltaNanoseconds = 8_333_333;
        dom.maxElapsedNanoseconds = 50_000_000;
        dom.maxFixedSteps = 8;
        dom.timeScale = 1.25;
        m.startupDomains = [dom];

        PersistencePolicy pol;
        pol.identifier = "checkpoint-policy";
        pol.mode = PersistenceOperationMode.checkpoint;
        pol.maxRetainedSaves = 4;
        pol.triggers = [PersistenceTriggerKind.lifecycleShutdown];
        m.persistence.policies = [pol];

        PersistenceScopeDefinition sc;
        sc.identifier = "world";
        sc.providerIdentifier = "saves";
        sc.authority = PersistenceAuthority.authoritativeServer;
        sc.allowScriptRead = true;
        sc.allowScriptWrite = true;
        sc.allowScriptSave = true;
        sc.policyIdentifiers = ["checkpoint-policy"];
        m.persistence.scopes = [sc];
        m.persistence.defaultActiveScopes = ["world"];
        m.persistence.scopes[0].missingPackagePolicy = PersistenceContentDependencyPolicy.warnAndPreserve;
        m.persistence.saveVersion = 3;
        PersistenceMigrationOperation scaled;
        scaled.kind = PersistenceMigrationOperationKind.scaleProperty;
        scaled.scopeIdentifier = "world";
        scaled.component = "game.body";
        scaled.name = "mass";
        scaled.factor = 2;
        scaled.offset = 0.5;
        PersistenceMigrationOperation added;
        added.kind = PersistenceMigrationOperationKind.addData;
        added.script = "guide";
        added.name = "greeting";
        added.value = propArray([propString("hello"), propInt(2)]);
        PersistenceMigrationOperation renamed;
        renamed.kind = PersistenceMigrationOperationKind.renameDomain;
        renamed.from = "lab";
        renamed.to = "physics-sim";
        PersistenceMigrationOperation upgraded;
        upgraded.kind = PersistenceMigrationOperationKind.upgradeComponent;
        upgraded.name = "game.body";
        upgraded.schemaVersion = 4;
        m.persistence.migrations = [PersistenceSaveMigration(1, 2, [scaled, added]),
            PersistenceSaveMigration(2, 3, [renamed, upgraded], true)];

        assert(writer.upsertManifest(m, err), err);
        writer.destroy();

        // Checkpoint WAL for read-only open (wardrobe-requests/001).
        auto ck = WardrobeResourceProvider.open(gameDbPath, WARDROBE_READ_WRITE, err);
        assert(ck !is null, err);
        ck.destroy();
    }

    GameDatabase game;
    assert(openGameDatabase(gameDbPath, null, game, err), err);
    scope (exit) game.content.destroy();
    assert(game.manifest.startupDomains.length == 1);
    assert(game.manifest.startupDomains[0].maxElapsedNanoseconds == 50_000_000);
    assert(game.manifest.startupDomains[0].maxFixedSteps == 8);
    assert(game.manifest.startupDomains[0].fixedDeltaNanoseconds == 8_333_333);
    assert(game.manifest.persistence.scopes.length == 1);
    assert(game.manifest.persistence.scopes[0].identifier == "world");
    assert(game.manifest.persistence.policies.length == 1);
    assert(game.manifest.persistence.policies[0].maxRetainedSaves == 4);
    assert(game.manifest.persistence.scopes[0].missingPackagePolicy == PersistenceContentDependencyPolicy.warnAndPreserve);
    assert(game.manifest.persistence.saveVersion == 3);
    auto steps = game.manifest.persistence.migrations;
    assert(steps.length == 2 && steps[0].operations.length == 2 && steps[1].operations.length == 2);
    assert(steps[0].fromVersion == 1 && steps[0].toVersion == 2 && !steps[0].requiresCode);
    assert(steps[1].fromVersion == 2 && steps[1].toVersion == 3 && steps[1].requiresCode);
    auto scale = steps[0].operations[0];
    assert(scale.kind == PersistenceMigrationOperationKind.scaleProperty && scale.scopeIdentifier == "world" &&
        scale.component == "game.body" && scale.name == "mass" && scale.factor == 2 && scale.offset == 0.5);
    auto add = steps[0].operations[1];
    assert(add.kind == PersistenceMigrationOperationKind.addData && add.script == "guide" &&
        add.name == "greeting" && add.value.arrayValue[0].stringValue == "hello" &&
        add.value.arrayValue[1].signedValue == 2);
    assert(steps[1].operations[0].from == "lab" && steps[1].operations[0].to == "physics-sim");
    assert(steps[1].operations[1].name == "game.body" && steps[1].operations[1].schemaVersion == 4);

    // 2. WardrobePersistenceStorageProvider full checkpoint, binary BSON, incremental tombstone,
    //    and interrupted write preserving prior valid state!
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);

    WardrobePersistenceStorageProvider saveStore;
    assert(openPersistenceDatabase(saveDbPath, PersistenceAccessMode.readWrite, "saves", saveStore, err), err);
    assert(ctx.persistence().registerStorageProvider("saves", saveStore) == PersistenceStatus.success);
    assert(ctx.applyManifest(game.manifest) == ManifestStatus.success);

    // Store raw binary bytes with embedded NULs (native BSON binary, NO Base64).
    immutable ubyte[] rawBytes = [0x00, 0x01, 0xFE, 0x00, 0x7F, 0xFF];
    assert(ctx.persistence().setGameData("world", "blob", propBytes(rawBytes)) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("world", "stage", propString("level-1")) == PersistenceStatus.success);

    Domain dom;
    assert(ctx.domains().lookup("physics-sim", dom));
    Entity e1, e2;
    assert(dom.entities().create(EntityConfig(1, "Alpha"), e1) == EntityStatus.success);
    assert(dom.entities().create(EntityConfig(2, "Beta"), e2) == EntityStatus.success);

    assert(ctx.persistence().checkpointScope("world", "slot-a").ok());

    // Simulate interrupted overwrite of slot-a AFTER writing nextRev entries BEFORE manifest commit!
    assert(ctx.persistence().setGameData("world", "stage", propString("interrupted-level")) == PersistenceStatus.success);
    saveStore.failAfterEntriesBeforeManifestCommit = true;
    PersistenceResult interrupted = ctx.persistence().checkpointScope("world", "slot-a");
    assert(!interrupted.ok() && interrupted.status == PersistenceStatus.storageError);

    // Verify previous committed slot-a ("level-1") is 100% intact!
    assert(ctx.persistence().restoreScope("world", "slot-a").ok());
    PropertyValue stageVal, blobVal;
    assert(ctx.persistence().getGameData("world", "stage", stageVal) && stageVal.stringValue == "level-1");
    assert(ctx.persistence().getGameData("world", "blob", blobVal) && blobVal.bytesValue == rawBytes);

    // Verify incremental update + tombstone deletion persists cleanly across DB reopen!
    assert(ctx.persistence().updateScopeIncremental("world", "live").ok());
    assert(dom.entities().destroy(2) == EntityStatus.success);
    assert(ctx.persistence().deleteGameData("world", "blob") == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("world", "stage", propString("level-2")) == PersistenceStatus.success);
    assert(ctx.persistence().updateScopeIncremental("world", "live").ok());

    ctx.persistence().unregisterStorageProvider("saves");

    // Reopen saves.wdb in a fresh context and restore "live"!
    auto ctx2 = EngineContext.create();
    scope (exit) ctx2.destroy();
    ctx2.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx2.persistence().setLocalAuthority(true);

    WardrobePersistenceStorageProvider saveStore2;
    assert(openPersistenceDatabase(saveDbPath, PersistenceAccessMode.readWrite, "saves", saveStore2, err), err);
    assert(ctx2.persistence().registerStorageProvider("saves", saveStore2) == PersistenceStatus.success);
    assert(ctx2.persistence().applyManifestConfig(game.manifest.persistence, err) == PersistenceStatus.success);
    assert(ctx2.persistence().restoreScope("world", "live").ok());

    Domain dom2;
    assert(ctx2.domains().lookup("physics-sim", dom2));
    assert(dom2.maxElapsedNanoseconds() == 50_000_000);
    assert(dom2.maxFixedSteps() == 8);
    Entity r1, r2;
    assert(dom2.entities().lookup(1, r1));
    assert(!dom2.entities().lookup(2, r2)); // Deleted entity stayed deleted across Wardrobe reopen!
    PropertyValue s2, b2;
    assert(ctx2.persistence().getGameData("world", "stage", s2) && s2.stringValue == "level-2");
    assert(!ctx2.persistence().getGameData("world", "blob", b2)); // Deleted key stayed deleted!
}

unittest
{
    // New Wardrobe C API: dual BSON + UTF-8 JSON intake, atomic command batches,
    // interactive transactions (isolation, commit, rollback), checked close, shared
    // concurrent read-only readers, and WardrobePersistenceStorageProvider transactional
    // rollback & atomic multi-scope saves.
    import bluelava.core.context : EngineContext;
    import bluelava.core.persistence;
    import bluelava.wardrobe.game_database : openPersistenceDatabase;
    import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;
    import std.path : buildPath;
    import std.uuid : randomUUID;

    string root = buildPath(tempDir(), "bluelava-wardrobe-tx-api-" ~ randomUUID().toString());
    mkdirRecurse(root);
    scope (exit) rmdirRecurse(root);

    string apiDbPath = buildPath(root, "api.wdb");
    string persistDbPath = buildPath(root, "persist.wdb");
    string err;

    // 1. Dual BSON + JSON intake, atomic batches, interactive transactions, and checked close.
    {
        auto client = WardrobeNativeClient.open(apiDbPath, WARDROBE_READ_WRITE, err);
        assert(client !is null, err);

        // 1a. Direct RUDIC upsert with raw BSON payload + BSON filter (native binary with embedded NULs).
        immutable ubyte[] binPayload = [0x00, 0x7B, 0xFF, 0x00, 0x42];
        BsonValue docBson = BsonValue.makeDocument([
            BsonEntry("_id", BsonValue.fromString("rec-bson")),
            BsonEntry("kind", BsonValue.fromString("dual")),
            BsonEntry("blob", BsonValue.fromBinary(binPayload, 0x00)),
        ]);
        BsonValue drawerFilter = BsonValue.makeDocument([
            BsonEntry("Drawer", BsonValue.fromString("item")),
        ]);
        immutable(ubyte)[] docBytes, filterBytes;
        assert(encodeBsonDocument(docBson, docBytes));
        assert(encodeBsonDocument(drawerFilter, filterBytes));

        BsonValue res;
        assert(client.upsert(docBytes, filterBytes, null, res, err), err);
        assert(res.hasKey("upsert"));

        // 1b. Same receiving upsert API accepting UTF-8 JSON bytes for payload & filter!
        auto jsonPayload = cast(const(ubyte)[]) `{"_id":"rec-json","kind":"dual","value":42}`;
        auto jsonFilter = cast(const(ubyte)[]) `{"Drawer":"item"}`;
        assert(client.upsert(jsonPayload, jsonFilter, null, res, err), err);
        assert(res.hasKey("upsert"));

        // 1c. Count & read with both BSON and JSON filter bytes return identical counts.
        assert(client.count(filterBytes, null, res, err), err);
        BsonValue countVal;
        assert(res.tryGet("count", countVal) && countVal.intValue == 2);

        assert(client.count(jsonFilter, null, res, err), err);
        assert(res.tryGet("count", countVal) && countVal.intValue == 2);

        // executeJsonToBsonDocument feeds JSON into wardrobe_execute_bson and decodes BSON result.
        assert(client.executeJsonToBsonDocument(
            `{"count":{"filter":{"Drawer":"item"},"options":{}}}`, res, err), err);
        assert(res.tryGet("count", countVal) && countVal.intValue == 2);

        // Verify raw binary round-tripped cleanly via direct read with JSON pointer filter.
        assert(client.read(cast(const(ubyte)[]) `{"Pointer":"@item:rec-bson"}`, null, res, err), err);
        BsonValue readEnv, recDoc, blobField;
        assert(res.tryGet("read", readEnv) && readEnv.tryGet("Record", recDoc));
        assert(recDoc.tryGet("blob", blobField) && blobField.kind == BsonKind.binary);
        assert(blobField.binaryValue == binPayload);

        // 1d. Atomic command batch (BSON documents) commits multiple writes together.
        BsonValue[] batchCmds = [
            BsonValue.makeDocument([
                BsonEntry("upsert", BsonValue.makeDocument([
                    BsonEntry("payload", BsonValue.makeDocument([
                        BsonEntry("_id", BsonValue.fromString("b1")),
                        BsonEntry("tag", BsonValue.fromString("batch")),
                    ])),
                    BsonEntry("filter", BsonValue.makeDocument([
                        BsonEntry("Drawer", BsonValue.fromString("batch_drawer")),
                    ])),
                    BsonEntry("options", BsonValue.makeDocument()),
                ])),
            ]),
            BsonValue.makeDocument([
                BsonEntry("upsert", BsonValue.makeDocument([
                    BsonEntry("payload", BsonValue.makeDocument([
                        BsonEntry("_id", BsonValue.fromString("b2")),
                        BsonEntry("tag", BsonValue.fromString("batch")),
                    ])),
                    BsonEntry("filter", BsonValue.makeDocument([
                        BsonEntry("Drawer", BsonValue.fromString("batch_drawer")),
                    ])),
                    BsonEntry("options", BsonValue.makeDocument()),
                ])),
            ]),
        ];
        assert(client.executeBatchDocuments(batchCmds, res, err), err);
        assert(res.hasKey("batch"));

        // Atomic batch accepting UTF-8 JSON bytes!
        immutable(ubyte)[] batchJsonResBytes;
        assert(client.executeBatch(
            cast(const(ubyte)[]) `[{"count":{"filter":{"Drawer":"batch_drawer"},"options":{}}}]`,
            batchJsonResBytes, err), err);
        BsonValue batchJsonRes;
        assert(decodeBsonDocument(batchJsonResBytes, batchJsonRes));
        assert(batchJsonRes.hasKey("batch"));

        // 1e. Interactive transaction: isolation, commit, and rollback!
        string tx1;
        assert(client.beginTransaction(tx1, err), err);
        assert(tx1.length != 0);

        // Stage a write using JSON bytes via wardrobe_transaction_execute_bson!
        immutable(ubyte)[] txStageBytes;
        assert(client.executeInTransactionBson(tx1,
            cast(const(ubyte)[]) `{"upsert":{"payload":{"_id":"t1","name":"committed"},"filter":{"Drawer":"tx_drawer"},"options":{}}}`,
            txStageBytes, err), err);

        // Outside the transaction, count is 0 (isolated); inside, count is 1!
        assert(client.count(cast(const(ubyte)[]) `{"Drawer":"tx_drawer"}`, null, res, err), err);
        assert(res.tryGet("count", countVal) && countVal.intValue == 0);

        BsonValue txCountCmd = BsonValue.makeDocument([
            BsonEntry("count", BsonValue.makeDocument([
                BsonEntry("filter", BsonValue.makeDocument([
                    BsonEntry("Drawer", BsonValue.fromString("tx_drawer")),
                ])),
                BsonEntry("options", BsonValue.makeDocument()),
            ])),
        ]);
        assert(client.executeInTransactionDocument(tx1, txCountCmd, res, err), err);
        assert(res.tryGet("count", countVal) && countVal.intValue == 1);

        assert(client.commitTransaction(tx1, err), err);
        assert(client.count(cast(const(ubyte)[]) `{"Drawer":"tx_drawer"}`, null, res, err), err);
        assert(res.tryGet("count", countVal) && countVal.intValue == 1);

        // Rollback discards staged writes completely.
        string tx2;
        assert(client.beginTransaction(tx2, err), err);
        assert(client.executeInTransactionBson(tx2,
            cast(const(ubyte)[]) `{"upsert":{"payload":{"_id":"t2","name":"discarded"},"filter":{"Drawer":"tx_drawer"},"options":{}}}`,
            txStageBytes, err), err);
        assert(client.rollbackTransaction(tx2, err), err);
        assert(client.count(cast(const(ubyte)[]) `{"Drawer":"tx_drawer"}`, null, res, err), err);
        assert(res.tryGet("count", countVal) && countVal.intValue == 1);

        // 1f. Checked close syncs and checkpoints so read-only open succeeds immediately.
        assert(client.closeChecked(err), err);
    }

    // 2. Shared concurrent read-only readers open immediately WITHOUT any read-write reopen!
    {
        auto readerA = WardrobeNativeClient.open(apiDbPath, WARDROBE_READ_ONLY, err);
        assert(readerA !is null, err);
        scope (exit) readerA.close();

        auto readerB = WardrobeNativeClient.open(apiDbPath, WARDROBE_READ_ONLY, err);
        assert(readerB !is null, err);
        scope (exit) readerB.close();

        BsonValue resA, resB, countA, countB;
        assert(readerA.count(cast(const(ubyte)[]) `{"Drawer":"item"}`, null, resA, err), err);
        assert(readerB.count(cast(const(ubyte)[]) `{"Drawer":"tx_drawer"}`, null, resB, err), err);
        assert(resA.tryGet("count", countA) && countA.intValue == 2);
        assert(resB.tryGet("count", countB) && countB.intValue == 1);
    }

    // 3. WardrobePersistenceStorageProvider true transactional rollback (zero orphaned entries),
    //    atomic multi-scope saves (`saveScopesAtomic`), atomic batch delete, and checked close.
    {
        auto ctx = EngineContext.create();
        scope (exit) ctx.destroy();
        ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
        ctx.persistence().setLocalAuthority(true);

        WardrobePersistenceStorageProvider store;
        assert(openPersistenceDatabase(persistDbPath, PersistenceAccessMode.readWrite,
            "saves", store, err), err);
        auto caps = store.capabilities();
        assert(caps.multiRecordTransactions);
        assert(caps.atomicBatch);
        assert(caps.atomicSingleRecord);
        assert(caps.binaryPayloads);

        assert(ctx.persistence().registerStorageProvider("saves", store) == PersistenceStatus.success);

        PersistencePolicy cpPol;
        cpPol.identifier = "cp";
        cpPol.mode = PersistenceOperationMode.checkpoint;
        assert(ctx.persistence().registerPolicy(cpPol) == PersistenceStatus.success);

        PersistenceScopeDefinition worldScope;
        worldScope.identifier = "world";
        worldScope.providerIdentifier = "saves";
        worldScope.authority = PersistenceAuthority.authoritativeServer;
        worldScope.policyIdentifiers = ["cp"];
        assert(ctx.persistence().registerScope(worldScope) == PersistenceStatus.success);

        PersistenceScopeDefinition charScope;
        charScope.identifier = "character";
        charScope.providerIdentifier = "saves";
        charScope.authority = PersistenceAuthority.authoritativeServer;
        charScope.policyIdentifiers = ["cp"];
        assert(ctx.persistence().registerScope(charScope) == PersistenceStatus.success);

        assert(ctx.persistence().activateScope("world") == PersistenceStatus.success);
        assert(ctx.persistence().activateScope("character") == PersistenceStatus.success);

        assert(ctx.persistence().setGameData("world", "chapter", propInt(1)) == PersistenceStatus.success);
        assert(ctx.persistence().setGameData("character", "gold", propInt(100)) == PersistenceStatus.success);

        // Atomic multi-scope save commits BOTH world and character inside one Wardrobe transaction!
        PersistenceResult atomicOk = ctx.persistence().saveScopesAtomic(
            ["world", "character"], "joint-slot");
        assert(atomicOk.ok(), atomicOk.error);
        assert(atomicOk.scopeOutcomes.length == 2);

        // Capture exact `save_entry` count after commit.
        BsonValue countRes, countField;
        assert(store.nativeClient().count(
            cast(const(ubyte)[]) `{"Drawer":"save_entry"}`, null, countRes, err), err);
        assert(countRes.tryGet("count", countField));
        long committedEntryCount = countField.intValue;
        assert(committedEntryCount > 0);

        // Now mutate BOTH scopes and inject a failure AFTER entries are staged BEFORE commit:
        // Wardrobe rolls back the entire transaction -> NEITHER scope changes AND zero orphaned entries!
        assert(ctx.persistence().setGameData("world", "chapter", propInt(99)) == PersistenceStatus.success);
        assert(ctx.persistence().setGameData("character", "gold", propInt(9999)) == PersistenceStatus.success);
        store.failAfterEntriesBeforeManifestCommit = true;
        PersistenceResult atomicRolledBack = ctx.persistence().saveScopesAtomic(
            ["world", "character"], "joint-slot");
        assert(!atomicRolledBack.ok() && atomicRolledBack.status == PersistenceStatus.storageError);

        // Zero orphaned entries leaked into `save_entry` drawer!
        assert(store.nativeClient().count(
            cast(const(ubyte)[]) `{"Drawer":"save_entry"}`, null, countRes, err), err);
        assert(countRes.tryGet("count", countField));
        assert(countField.intValue == committedEntryCount);

        // Restoring both scopes recovers the exact pre-rollback state (1 and 100)!
        assert(ctx.persistence().restoreScope("world", "joint-slot").ok());
        assert(ctx.persistence().restoreScope("character", "joint-slot").ok());
        PropertyValue vChap, vGold;
        assert(ctx.persistence().getGameData("world", "chapter", vChap) && vChap.signedValue == 1);
        assert(ctx.persistence().getGameData("character", "gold", vGold) && vGold.signedValue == 100);

        // Atomic batch delete removes manifest + all entries cleanly.
        assert(ctx.persistence().deleteSave("character", "joint-slot", err) == PersistenceStatus.success, err);
        assert(ctx.persistence().deleteSave("world", "joint-slot", err) == PersistenceStatus.success, err);
        assert(store.nativeClient().count(
            cast(const(ubyte)[]) `{"Drawer":"save_manifest"}`, null, countRes, err), err);
        assert(countRes.tryGet("count", countField) && countField.intValue == 0);
        assert(store.nativeClient().count(
            cast(const(ubyte)[]) `{"Drawer":"save_entry"}`, null, countRes, err), err);
        assert(countRes.tryGet("count", countField) && countField.intValue == 0);

        // Save once more and close via checked close, then verify immediate concurrent read-only opens.
        assert(ctx.persistence().saveScopesAtomic(["world", "character"], "final-slot").ok());
        assert(store.close(err) == PersistenceStatus.success, err);
    }

    {
        WardrobePersistenceStorageProvider ro1, ro2;
        assert(openPersistenceDatabase(persistDbPath, PersistenceAccessMode.readOnly, "ro1", ro1, err), err);
        scope (exit) ro1.destroy();
        assert(openPersistenceDatabase(persistDbPath, PersistenceAccessMode.readOnly, "ro2", ro2, err), err);
        scope (exit) ro2.destroy();
        PersistenceRecordMetadata[] saves1, saves2;
        assert(ro1.listSaves("", "", "", saves1, err) == PersistenceStatus.success, err);
        assert(ro2.listSaves("", "", "", saves2, err) == PersistenceStatus.success, err);
        assert(saves1.length == 2 && saves2.length == 2);
    }

    // Verify Wardrobe provider durability capabilities (Strict per-commit durability + checked close,
    // no flush API), checked-close error propagation through PersistenceManager, and SessionManifestConfig round-trip.
    {
        import std.path : dirName;
        string durDbPath = buildPath(dirName(persistDbPath), "durability-checked-close.wdb");
        WardrobePersistenceStorageProvider store;
        assert(openPersistenceDatabase(durDbPath, PersistenceAccessMode.readWrite, "durable", store, err), err);
        auto caps = store.capabilities();
        assert(caps.durabilityPolicy == PersistenceDurabilityPolicy.strict);
        assert(caps.durableCommits);
        assert(caps.checkedClose);
        assert(caps.multiRecordTransactions);
        assert(caps.atomicBatch);

        auto ctx = EngineContext.create();
        scope (exit) ctx.destroy();
        ctx.persistence().setLocalAuthority(true);
        assert(ctx.persistence().registerStorageProvider("durable", store,
            PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);

        PersistenceScopeDefinition sc;
        sc.identifier = "campaign";
        sc.providerIdentifier = "durable";
        sc.authority = PersistenceAuthority.authoritativeServer;
        assert(ctx.persistence().registerScope(sc) == PersistenceStatus.success);
        assert(ctx.persistence().setGameData("campaign", "turn", propInt(42)) == PersistenceStatus.success);
        PersistenceResult saved = ctx.persistence().saveScope("campaign", "slot-durable");
        assert(saved.ok(), saved.error);

        // Inject checked-close failure and confirm PersistenceManager.closeOwnedProviders surfaces it.
        store.failNextClose = true;
        store.injectedError = "Injected Wardrobe checked-close failure";
        string closeErr;
        assert(ctx.persistence().closeOwnedProviders(closeErr) == PersistenceStatus.storageError);
        assert(closeErr.length != 0);

        // Even after close error injection (after underlying wardrobe_close_checked), committed data is durably recoverable!
        WardrobePersistenceStorageProvider reader;
        assert(openPersistenceDatabase(durDbPath, PersistenceAccessMode.readOnly, "durable-ro", reader, err), err);
        scope (exit) reader.destroy();
        PersistenceSnapshot restoredSnap;
        assert(reader.readSnapshot("campaign", "", "slot-durable", restoredSnap, err) ==
            PersistenceStatus.success, err);
        assert(restoredSnap.metadata.complete);
        assert(restoredSnap.entries.length > 0);
    }

    // Verify SessionManifestConfig Wardrobe round-trip (omitted when default/empty, preserved when populated).
    {
        import std.path : dirName;
        string sessManPath = buildPath(dirName(persistDbPath), "session-manifest.wdb");
        auto writer = WardrobeResourceProvider.open(sessManPath, WARDROBE_READ_WRITE, err);
        assert(writer !is null, err);

        GameManifest man;
        man.identifier = "session-manifest-game";
        man.title = "Session Manifest Game";
        man.gameVersion = ModuleVersion(1, 0, 0);
        man.supportedEnvironments = [ModuleExecutionEnvironment.headless];
        DomainConfig menuDom;
        menuDom.identifier = "menu";
        menuDom.name = "Menu";
        menuDom.description = "Menu shell domain";
        DomainConfig playDom;
        playDom.identifier = "play";
        playDom.name = "Play";
        playDom.description = "Gameplay domain";
        man.startupDomains = [menuDom, playDom];
        man.session.menuDomains = ["menu"];
        man.session.gameplayDomains = ["play"];
        man.session.sessionPersistenceScopes = ["campaign"];
        man.session.defaultSaveScope = "campaign";
        man.session.continueCategories = ["save", "autosave"];
        man.session.startInMainMenu = true;
        man.session.autoSaveOnSessionEnd = true;
        man.session.autoSaveOnPause = true;
        man.session.allowScriptSessionControl = false;
        man.multiplayer.reconnectionGraceNanoseconds = 30_000_000_000;
        man.multiplayer.duplicateLogin = DuplicateLoginPolicy.rejectNew;
        man.multiplayer.entityDeparture = EntityDeparturePolicy.retainForPrincipal;

        assert(validateGameManifest(man) == ManifestStatus.success);
        assert(writer.upsertManifest(man, err), err);
        assert(writer.closeChecked(err), err);

        auto reader = WardrobeResourceProvider.open(sessManPath, WARDROBE_READ_ONLY, err);
        assert(reader !is null, err);
        scope (exit) reader.destroy();
        GameManifest loaded;
        assert(reader.readManifest("session-manifest-game", loaded, err), err);
        assert(loaded.session.menuDomains == ["menu"]);
        assert(loaded.session.gameplayDomains == ["play"]);
        assert(loaded.session.sessionPersistenceScopes == ["campaign"]);
        assert(loaded.session.defaultSaveScope == "campaign");
        assert(loaded.session.continueCategories == ["save", "autosave"]);
        assert(loaded.session.startInMainMenu);
        assert(loaded.session.autoSaveOnSessionEnd);
        assert(loaded.session.autoSaveOnPause);
        assert(!loaded.session.allowScriptSessionControl);
        assert(loaded.multiplayer.reconnectionGraceNanoseconds == 30_000_000_000);
        assert(loaded.multiplayer.duplicateLogin == DuplicateLoginPolicy.rejectNew);
        assert(loaded.multiplayer.entityDeparture == EntityDeparturePolicy.retainForPrincipal);
    }
}

// Remote play settings, command bindings and deployment token grants round-trip through Wardrobe.
// Grants keep only the token digest.
unittest
{
    import bluelava.core.authentication : DeploymentTokenGrant;
    import std.process : thisProcessID;

    string location = buildPath("/tmp", format("bluelava-wardrobe-multiplayer-%s", thisProcessID()));
    mkdirRecurse(location);
    scope (exit) rmdirRecurse(location);

    GameManifest manifest = minimalHeadlessManifest("bluelava.test.game.remote");
    manifest.multiplayer.allowRemoteAuthority = true;
    manifest.multiplayer.allowListenServer = true;
    manifest.multiplayer.replicatedDomains = ["arena"];
    manifest.commandBindings = [
        CommandInputBinding("drive", "arena", "game.drive", CommandBindingTrigger.changed,
            CommandBindingTarget.controlledEntity, "amount"),
        CommandInputBinding("horn", "arena", "game.horn", CommandBindingTrigger.released),
    ];
    DeploymentTokenGrant alice;
    alice.principal = "alice";
    alice.tokenDigest[] = 7;
    alice.permissions = ["bluelava.domain.join.*", "game.drive"];

    string err;
    WardrobeResourceProvider writer = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, err);
    assert(writer !is null, err);
    assert(writer.upsertManifest(manifest, err), err);
    assert(writer.upsertAuthenticationGrant(alice, err), err);
    DeploymentTokenGrant invalid;
    invalid.principal = "not a principal";
    assert(!writer.upsertAuthenticationGrant(invalid, err));
    writer.destroy();

    WardrobeResourceProvider reader = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, err);
    assert(reader !is null, err);
    scope (exit) reader.destroy();
    GameManifest loaded;
    assert(reader.readManifest(manifest.identifier, loaded, err), err);
    assert(loaded.multiplayer.allowRemoteAuthority && loaded.multiplayer.allowListenServer);
    assert(loaded.multiplayer.replicatedDomains == ["arena"]);
    assert(loaded.commandBindings == manifest.commandBindings);
    DeploymentTokenGrant[] grants;
    assert(reader.readAllAuthenticationGrants(grants, err), err);
    assert(grants.length == 1 && grants[0].principal == "alice");
    assert(grants[0].tokenDigest == alice.tokenDigest && grants[0].permissions == alice.permissions);
}

// Discovery opens each package once, however many resources its integrity manifest lists, and still
// refuses a package whose resources or signed manifest were changed.
unittest
{
    import bluelava.core.content_package : ContentPackageBackend,
        ContentPackageManager, ContentPackageRecord, ContentPackageState;
    import bluelava.core.content_verification : ContentDigest, ContentVerificationStatus,
        SignedContentManifest;
    import bluelava.core.resource : ResourceProvider;
    import std.conv : hexString;
    import std.file : tempDir;
    import std.uuid : randomUUID;

    static final class CountingBackend : ContentPackageBackend
    {
        WardrobePackageBackend inner;
        int opens, closes, reads;

        this() { inner = new WardrobePackageBackend(); }

        bool locateDatabase(string directory, out string path, out string name)
        {
            return inner.locateDatabase(directory, path, name);
        }

        bool inspectPackage(ResourceProvider provider, out GameManifest manifest,
            out bool hasIntegrity, out SignedContentManifest integrity, out string error)
        {
            return inner.inspectPackage(provider, manifest, hasIntegrity, integrity, error);
        }

        bool openPackageProvider(string path, out ResourceProvider provider, out string error)
        {
            ++opens;
            return inner.openPackageProvider(path, provider, error);
        }

        void closePackageProvider(ResourceProvider provider)
        {
            ++closes;
            inner.closePackageProvider(provider);
        }

        bool readPackageBytes(ResourceProvider provider, string pointer,
            out immutable(ubyte)[] bytes, out string error)
        {
            ++reads;
            return inner.readPackageBytes(provider, pointer, bytes, error);
        }

        bool readPackageConfigurations(ResourceProvider provider, out ConfigurationLayer[] layers,
            out string error)
        {
            return inner.readPackageConfigurations(provider, layers, error);
        }
    }

    string root = buildPath(tempDir(), "bluelava-wardrobe-verify-" ~ randomUUID().toString());
    mkdirRecurse(root);
    scope (exit) rmdirRecurse(root);

    // The key, signature and digests are those of Core's content_verification_test.
    ubyte[32] publicKey = cast(ubyte[32]) hexString!
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";
    immutable ubyte[] signature = cast(immutable(ubyte)[]) hexString!(
        "950c106e3ba20ac054fabb2a9e090ecb028576837a7991f82e3b114361d83e5f" ~
        "89ab2c8e6874d81ea04390ba5134f469d4b2a23c19a199e5304c29e233dff50c");
    ContentDigest first = ContentDigest("@asset:a");
    first.sha256 = cast(ubyte[32]) hexString!"1974d92bd968cd5723d7eafd3c5ed66642777c6119fbf81ef42e0cb6af6bc405";
    ContentDigest second = ContentDigest("@module:b");
    second.sha256 = cast(ubyte[32]) hexString!"c93670b73c75680dac14ae7e3a6220ac32af4c41c94ed97eb116a3c3a54037ef";

    // Writes a package, discovers it and returns its record. A null resource is left out.
    ContentPackageRecord discover(string name, const(ubyte)[] sig, string a, string b,
        string contentIdentifier, int expectedReads)
    {
        string location = buildPath(root, name);
        string err;
        auto writer = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, err);
        assert(writer !is null, err);
        GameManifest manifest;
        manifest.identifier = "example.expansion";
        manifest.title = "Example";
        manifest.description = "Integrity verification test package";
        manifest.author = "Blue Lava";
        manifest.license = "MIT";
        manifest.gameVersion = ModuleVersion(1, 0, 0);
        manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
        assert(writer.upsertManifest(manifest, err), err);
        ResourceMetadata meta;
        meta.typeName = "asset";
        if (a !is null)
            assert(writer.upsertResource(ResourceId("@asset:a"), cast(const(ubyte)[]) a, meta, err), err);
        if (b !is null)
            assert(writer.upsertResource(ResourceId("@module:b"), cast(const(ubyte)[]) b, meta, err), err);
        assert(writer.upsertSignedContentManifest(
            SignedContentManifest(contentIdentifier, [first, second], sig), err), err);
        writer.destroy();
        // Checkpoint the log so the database opens read-only.
        writer = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, err);
        assert(writer !is null, err);
        writer.destroy();

        auto context = EngineContext.create();
        scope (exit) context.destroy();
        ContentPackageManager packages = context.packages();
        packages.addPublisherPublicKey(publicKey);
        auto backend = new CountingBackend();
        ContentPackageRecord record;
        assert(packages.discoverPackage(location, ContentPackageKind.game, backend, false, record));
        assert(backend.opens == 1 && backend.closes == 1,
            format("%s: %s opens, %s closes", name, backend.opens, backend.closes));
        assert(backend.reads == expectedReads, format("%s: %s reads", name, backend.reads));
        return record;
    }

    enum a = "first resource";
    enum b = "second resource bytes";
    enum id = "example.expansion";

    auto record = discover("signed", signature, a, b, id, 2);
    assert(record.integrityVerified && record.verificationStatus == ContentVerificationStatus.verified);
    assert(record.state == ContentPackageState.available);
    record = discover("signed-changed", signature, a, "second resource bytez", id, 2);
    assert(!record.integrityVerified && record.state == ContentPackageState.unauthorized);
    assert(record.verificationStatus == ContentVerificationStatus.digestMismatch);
    record = discover("signed-missing", signature, a, null, id, 2);
    assert(!record.integrityVerified && record.state == ContentPackageState.unauthorized);
    assert(record.verificationStatus == ContentVerificationStatus.missingContent);
    record = discover("signed-renamed", signature, a, b, "example.other", 0);
    assert(!record.integrityVerified && record.state == ContentPackageState.unauthorized);
    assert(record.verificationStatus == ContentVerificationStatus.invalidSignature);

    record = discover("unsigned", null, a, b, id, 2);
    assert(!record.integrityVerified && record.state == ContentPackageState.available);
    assert(record.verificationStatus == ContentVerificationStatus.missingSignature);
    record = discover("unsigned-changed", null, a, "second resource bytez", id, 2);
    assert(!record.integrityVerified && record.state == ContentPackageState.invalid);
    assert(record.verificationStatus == ContentVerificationStatus.digestMismatch);
    record = discover("unsigned-missing", null, a, null, id, 2);
    assert(!record.integrityVerified && record.state == ContentPackageState.invalid);
    assert(record.verificationStatus == ContentVerificationStatus.missingContent);
}

// Every kind of value reads back unchanged, the save version is kept, and damage is reported instead of restored.
unittest
{
    import bluelava.core.persistence;
    import bluelava.core.types : PropertyMapEntry;
    import bluelava.wardrobe.game_database : openPersistenceDatabase;
    import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
    import std.conv : to;
    import std.file : tempDir;
    import std.uuid : randomUUID;

    string path = buildPath(tempDir(), "bluelava-save-damage-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(path);
    string error;
    WardrobePersistenceStorageProvider store;
    assert(openPersistenceDatabase(path, PersistenceAccessMode.readWrite, "saves", store, error), error);
    scope (exit) store.destroy();

    PersistenceSnapshot snapshot;
    snapshot.metadata.scopeIdentifier = "s";
    snapshot.metadata.saveIdentifier = "a";
    snapshot.metadata.saveVersion = 7;
    snapshot.metadata.persistenceSchemaVersion = currentPersistenceSchemaVersion;
    PropertyValue[] values = [propBool(true), propInt(-5), propInt(long.min), propUint(ulong.max), propFloat(1.0),
        propFloat(-0.1), propString("h\u00e4fen"), propBytes([0, 255]), propArray([propInt(1), propFloat(2)]),
        // A database may order the fields of a map itself.
        propMap([PropertyMapEntry("z", propInt(1)), PropertyMapEntry("a", propFloat(3.0))])];
    foreach (i, value; values)
    {
        snapshot.entries ~= PersistenceEntry("game", "value-" ~ i.to!string, 2, false, value);
    }
    void save()
    {
        assert(store.writeSnapshot(snapshot, error) == PersistenceStatus.success, error);
    }
    save();

    PersistenceSnapshot loaded;
    assert(store.readSnapshot("s", "", "a", loaded, error) == PersistenceStatus.success, error);
    assert(loaded.metadata.saveVersion == 7);
    assert(loaded.entries.length == values.length);
    foreach (i, ref entry; loaded.entries)
    {
        assert(entry.recordKey == "value-" ~ i.to!string && entry.schemaVersion == 2);
        assert(entry.payload.kind == values[i].kind, entry.recordKey);
    }
    assert(loaded.entries[2].payload.signedValue == long.min);
    assert(loaded.entries[3].payload.unsignedValue == ulong.max);
    assert(loaded.entries[5].payload.floatingValue == -0.1);

    BsonValue execute(string operation, BsonEntry[] arguments)
    {
        BsonValue response;
        assert(store.nativeClient().executeBsonDocument(BsonValue.makeDocument([
            BsonEntry(operation, BsonValue.makeDocument(arguments))]), response, error), error);
        return response;
    }
    BsonEntry[] at(string pointer)
    {
        return [BsonEntry("filter", BsonValue.makeDocument([BsonEntry("Pointer", BsonValue.fromString(pointer))])),
            BsonEntry("options", BsonValue.makeDocument([BsonEntry("hydrate", BsonValue.fromBool(false))]))];
    }
    BsonValue field(const BsonValue document, string name)
    {
        BsonValue found;
        assert(document.tryGet(name, found), name);
        return found;
    }
    BsonValue record(string pointer)
    {
        return field(field(execute("read", at(pointer)), "read"), "Record");
    }
    void damages(string pointer, void delegate(ref BsonValue) change, string reason)
    {
        BsonValue document = record(pointer);
        change(document);
        cast(void) execute("upsert", BsonEntry("payload", document) ~ at(pointer));
        PersistenceSnapshot unread;
        auto status = store.readSnapshot("s", "", "a", unread, error);
        assert(status == PersistenceStatus.corruptedData, status.to!string ~ " " ~ error);
        assert(error.indexOf(reason) >= 0, error);
        assert(unread.entries.length == 0);
        save();
    }

    enum string manifest = "@save_manifest:73--61";
    string firstRecord()
    {
        return field(field(record(manifest), "entryIndex").arrayValues[0], "p").textValue;
    }
    damages(firstRecord(), (ref BsonValue document) {
        BsonValue payload = field(document, "payload").clone();
        payload.set("value", BsonValue.fromBool(false));
        document.set("payload", payload);
    }, "value-0");
    damages(firstRecord(), (ref BsonValue document) {
        document.set("payload", BsonValue.fromString("nonsense"));
    }, "value-0");
    damages(firstRecord(), (ref BsonValue document) {
        document.set("recordKey", BsonValue.fromString("value-1"));
    }, "value-0");
    damages(manifest, (ref BsonValue document) {
        document.set("saveVersion", BsonValue.fromInt64(3));
    }, "damaged");
    damages(manifest, (ref BsonValue document) {
        document.set("entryIndex", BsonValue.fromArray(field(document, "entryIndex").arrayValues[1 .. $].dup));
    }, "damaged");
    cast(void) execute("delete", at(firstRecord()));
    PersistenceSnapshot incomplete;
    assert(store.readSnapshot("s", "", "a", incomplete, error) == PersistenceStatus.corruptedData, error);
    assert(error.indexOf("value-0") >= 0, error);

    // A write cut off before its last step leaves the save before it.
    save();
    auto next = snapshot;
    next.entries = [PersistenceEntry("game", "value-0", 2, false, propInt(9))];
    store.failAfterEntriesBeforeManifestCommit = true;
    assert(store.writeSnapshot(next, error) == PersistenceStatus.storageError);
    assert(store.readSnapshot("s", "", "a", loaded, error) == PersistenceStatus.success, error);
    assert(loaded.entries.length == values.length && loaded.entries[0].payload.booleanValue);
}
