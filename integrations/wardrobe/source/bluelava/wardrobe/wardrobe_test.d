// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.wardrobe_test;

import bluelava.core.context;
import bluelava.core.domain : Domain, DomainConfig, DomainStepMode;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleEngineCompatibility,
    ModuleExecutionEnvironment, ModuleRegistrationStatus, ModuleVersion;
import bluelava.core.module_registry : discoverModules;
import bluelava.core.trust : ExecutionTrustPolicy, NativeModuleSource;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata,
    nativeAssetResolveUser, nativeAssetResolver, nativeRelativeAssetResolver;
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
    assert(writer.execute(`{"status":"Databases"}`) != null);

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

    string soPath = "native_module_test.so";
    const(char)* testSrcdir = getenv("TEST_SRCDIR");
    const(char)* testWorkspace = getenv("TEST_WORKSPACE");
    if (testSrcdir !is null && testWorkspace !is null)
    {
        import core.stdc.string : strlen;
        string srcdir = testSrcdir[0 .. strlen(testSrcdir)].idup;
        string workspace = testWorkspace[0 .. strlen(testWorkspace)].idup;
        soPath = srcdir ~ "/" ~ workspace ~ "/native_module_test.so";
    }
    if (!exists(soPath))
    {
        soPath = "bazel-bin/native_module_test.so";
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

    sulfur_gltf_config config;
    sulfur_gltf_config_default(&config);
    config.resolve = nativeAssetResolver();
    config.resolve_relative = nativeRelativeAssetResolver();
    config.resolve_user = nativeAssetResolveUser(context.resources());

    sulfur_gltf_diagnostic diagnostic;
    sulfur_gltf_document* document;
    assert(sulfur_gltf_document_load_memory(gltfOwned.bytes.ptr, gltfOwned.bytes.length,
        "@asset:models/point.gltf\0".ptr, &config, &diagnostic, &document) == SULFUR_STATUS_SUCCESS);
    assert(document !is null);

    float[3] values;
    assert(sulfur_gltf_accessor_read_f32(document, 0, 0, 1, values.ptr, values.length) == SULFUR_STATUS_SUCCESS);
    assert(values[0] == 4.0f && values[1] == 0.0f && values[2] == 6.0f);

    sulfur_gltf_document_destroy(document);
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
    PrefabComponentTemplate health;
    health.typeIdentifier = "bluelava.test.wardrobe.health";
    health.properties = [points, label];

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
}
