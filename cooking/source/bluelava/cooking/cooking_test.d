// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.cooking_test;

import bluelava.cooking;
import bluelava.core.content_package;
import bluelava.core.content_verification : ContentVerificationStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.persistence;
import bluelava.core.resource : ResourceId, ResourceProvider;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
import bluelava.core.scripting_runtime : GameplayScripting;
import bluelava.core.trust : ContentOrigin, ExecutableKind, ExecutionAuthorization, ExecutionTrustPolicy, TrustTier;
import bluelava.core.types : PropertyValue;
import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS;
import bluelava.wardrobe;
import std.algorithm.searching : canFind;
import std.file : exists, mkdirRecurse, read, remove, rmdirRecurse, tempDir, write;
import std.path : buildPath;
import std.process : execute;
import std.uuid : randomUUID;

/// Test-only helper generating an ephemeral Ed25519 keypair via OpenSSL and signing canonical bytes.
private struct TestEd25519Key
{
    string keyDir;
    string privPem;
    ubyte[32] publicKey;

    static bool generate(string root, out TestEd25519Key key)
    {
        key.keyDir = buildPath(root, "ed25519-test-key");
        mkdirRecurse(key.keyDir);
        key.privPem = buildPath(key.keyDir, "priv.pem");
        string pubDer = buildPath(key.keyDir, "pub.der");
        auto g = execute(["openssl", "genpkey", "-algorithm", "ED25519", "-out", key.privPem]);
        if (g.status != 0) return false;
        auto p = execute(["openssl", "pkey", "-in", key.privPem, "-pubout", "-outform", "DER", "-out", pubDer]);
        if (p.status != 0) return false;
        auto derBytes = cast(const(ubyte)[]) read(pubDer);
        // Ed25519 SubjectPublicKeyInfo DER is 44 bytes: 12-byte header + 32-byte raw public key.
        if (derBytes.length < 32) return false;
        key.publicKey[] = derBytes[$ - 32 .. $];
        return true;
    }

    private static void safeRemoveFile(string p)
    {
        if (exists(p)) { try remove(p); catch (Exception) {} }
    }

    bool sign(const(ubyte)[] canonicalBytes, out ubyte[64] signature, out string error)
    {
        string inPath = buildPath(keyDir, "msg-" ~ randomUUID().toString() ~ ".bin");
        string sigPath = buildPath(keyDir, "sig-" ~ randomUUID().toString() ~ ".bin");
        scope (exit)
        {
            safeRemoveFile(inPath);
            safeRemoveFile(sigPath);
        }
        write(inPath, canonicalBytes);
        auto res = execute(["openssl", "pkeyutl", "-sign", "-inkey", privPem,
            "-rawin", "-in", inPath, "-out", sigPath]);
        if (res.status != 0)
        {
            error = "openssl Ed25519 sign failed: " ~ res.output;
            return false;
        }
        auto raw = cast(const(ubyte)[]) read(sigPath);
        if (raw.length != 64)
        {
            error = "unexpected Ed25519 signature length";
            return false;
        }
        signature[] = raw[0 .. 64];
        error = null;
        return true;
    }
}

unittest
{
    // End-to-end test covering:
    // - Development project structure (`project/game`, `project/expansion`, `project/mod`)
    // - Configurable cooked Wardrobe database base name (`resources` instead of `wardrobe`)
    // - Real GLSL->SPIR-V shader compilation (`glslc` + `spirv-val`)
    // - Initial cooking, unchanged reuse, incremental modify/add/delete, cook failure recovery
    // - Interactive live reload with ResourceCache invalidation and manifest restart reporting
    // - Cryptographic Ed25519 expansion verification & tamper detection
    // - Bundled distribution assembly (zero source files) & production discovery/activation
    // - Resource precedence, protected resources, explicit package-qualified references
    // - Configuration scopes, user package activation preferences, persistence compatibility
    // - Gameplay scripting `scripting.api.packages` surface & unauthorized mod script rejection
    string root = buildPath(tempDir(), "bluelava-cook-e2e-" ~ randomUUID().toString());
    mkdirRecurse(root);
    scope (exit) rmdirRecurse(root);

    string projRoot = buildPath(root, "frontier-game");
    string gameDir = buildPath(projRoot, "project", "game");
    string expDir = buildPath(projRoot, "project", "expansion", "northern-reaches");
    string modDir = buildPath(projRoot, "project", "mod", "enhanced-weather");
    mkdirRecurse(buildPath(gameDir, "asset"));
    mkdirRecurse(buildPath(gameDir, "prefab"));
    mkdirRecurse(buildPath(gameDir, "script"));
    mkdirRecurse(buildPath(gameDir, "shader"));
    mkdirRecurse(buildPath(gameDir, "configuration"));
    mkdirRecurse(buildPath(gameDir, "domain"));
    mkdirRecurse(buildPath(gameDir, "component"));
    mkdirRecurse(buildPath(gameDir, "system"));
    mkdirRecurse(buildPath(gameDir, "cutscene"));
    mkdirRecurse(buildPath(expDir, "asset"));
    mkdirRecurse(buildPath(expDir, "prefab"));
    mkdirRecurse(buildPath(expDir, "configuration"));
    mkdirRecurse(buildPath(modDir, "asset"));
    mkdirRecurse(buildPath(modDir, "script"));
    mkdirRecurse(buildPath(modDir, "configuration"));

    // project.json with configurable base game database name ("resources", NOT "wardrobe"!)
    write(buildPath(projRoot, "project.json"), `{
        "projectIdentifier": "frontier",
        "displayName": "Frontier",
        "sourceRoot": "project",
        "buildRoot": "build",
        "bundleRoot": "bundle",
        "gameDatabaseName": "resources",
        "developmentTrustEnabled": false
    }`);

    // Base game manifest with override policy (protecting @asset:core-seal.txt) and settings.
    write(buildPath(gameDir, "manifest.json"), `{
        "identifier": "frontier",
        "title": "Frontier",
        "description": "Base game for project/cooking/expansion/mod end-to-end verification",
        "author": "Blue Lava",
        "publisher": "Blue Lava Studio",
        "license": "MIT",
        "version": "1.2.0",
        "packageKind": "game",
        "supportedEnvironments": ["headless", "client"],
        "overridePolicy": {
            "allowOverrides": true,
            "protectedResources": ["@asset:core-seal.txt"]
        },
        "settings": [
            {
                "identifier": "game.weatherIntensity",
                "valueKind": "floatingPoint",
                "defaultValue": 1.0,
                "overridableScopes": ["officialContent", "modification", "userPreferences"]
            },
            {
                "identifier": "game.coreRule",
                "valueKind": "string",
                "defaultValue": "strict",
                "overridableScopes": ["officialContent"]
            }
        ],
        "startupDomains": [
            {
                "identifier": "world",
                "name": "World",
                "stepMode": "fixed",
                "fixedDeltaNanoseconds": 16666667
            }
        ]
    }`);

    write(buildPath(gameDir, "asset", "sky.txt"), "base-sky-v1");
    write(buildPath(gameDir, "asset", "core-seal.txt"), "immutable-core-seal");
    write(buildPath(gameDir, "asset", "obsolete.txt"), "to-be-deleted");
    write(buildPath(gameDir, "prefab", "hero.json"), `{
        "identifier": "hero",
        "displayName": "Base Hero",
        "entities": [{ "localId": "root", "name": "Hero" }]
    }`);
    write(buildPath(gameDir, "domain", "world.json"), `{
        "identifier": "world",
        "name": "World",
        "stepMode": "fixed",
        "fixedDeltaNanoseconds": 16666667
    }`);
    write(buildPath(gameDir, "component", "weather.json"), `{
        "identifier": "weather",
        "fields": ["intensity"]
    }`);
    write(buildPath(gameDir, "system", "weather_sim.json"), `{
        "identifier": "weather_sim",
        "phase": "fixedUpdate"
    }`);
    write(buildPath(gameDir, "cutscene", "intro.json"), `{
        "identifier": "intro",
        "durationSeconds": 2.0
    }`);
    write(buildPath(gameDir, "shader", "pulse.comp"), `#version 450
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
layout(set = 0, binding = 0) buffer OutBuf { float values[]; };
void main() { values[gl_GlobalInvocationID.x] = 1.0; }
`);
    write(buildPath(gameDir, "shader", "pulse.json"), `{
        "identifier": "pulse",
        "kind": "compute",
        "stages": [{ "stage": "compute", "source": "pulse.comp", "entryPoint": "main" }],
        "compute": {
            "localSize": [1, 1, 1],
            "bindings": [{ "binding": 0, "kind": "storageBuffer", "access": "write" }]
        }
    }`);
    write(buildPath(gameDir, "script", "pkg_query.js"), `
        function on_init() {
            var count = bluelava.package_count();
            var active = bluelava.package_active_count();
            if (count < 3 || active < 3) { throw new Error("expected 3 packages"); }
            if (bluelava.package_kind("northern-reaches") !== "expansion") {
                throw new Error("wrong expansion kind");
            }
            if (bluelava.package_is_verified("northern-reaches") !== 1) {
                throw new Error("expansion must be verified");
            }
        }
    `);
    write(buildPath(gameDir, "script", "pkg_query.json"), `{
        "identifier": "pkg_query",
        "resource": "game://@script:pkg_query.js",
        "language": "javascript",
        "compiled": false,
        "entryPoints": { "initialize": "on_init" },
        "requiredSurfaces": ["packages"]
    }`);

    // Official Expansion: northern-reaches
    write(buildPath(expDir, "manifest.json"), `{
        "identifier": "northern-reaches",
        "title": "Northern Reaches",
        "description": "Official winter expansion",
        "author": "Blue Lava",
        "publisher": "Blue Lava Studio",
        "license": "MIT",
        "version": "1.0.0",
        "packageKind": "expansion",
        "targetGameIdentifier": "frontier",
        "compatibleGameVersions": { "minimum": "1.0.0", "maximum": "1.9.9" },
        "supportedEnvironments": ["headless", "client"],
        "signatureMetadata": { "required": true }
    }`);
    write(buildPath(expDir, "asset", "sky.txt"), "expansion-aurora-sky");
    write(buildPath(expDir, "asset", "glacier.txt"), "northern-glacier");
    write(buildPath(expDir, "prefab", "hero.json"), `{
        "identifier": "hero",
        "displayName": "Northern Hero",
        "entities": [{ "localId": "root", "name": "NorthernHero" }]
    }`);
    write(buildPath(expDir, "configuration", "expansion_defaults.json"), `{
        "sourceIdentifier": "northern-reaches-cfg",
        "scopeLevel": "officialContent",
        "entries": {
            "game.weatherIntensity": 1.5,
            "game.coreRule": "arctic"
        }
    }`);

    // Community Mod: enhanced-weather (depends on northern-reaches, overrides sky, tries to override protected core-seal)
    write(buildPath(modDir, "manifest.json"), `{
        "identifier": "enhanced-weather",
        "title": "Enhanced Weather",
        "description": "Community weather mod",
        "author": "Community Modder",
        "license": "MIT",
        "version": "0.5.0",
        "packageKind": "mod",
        "targetGameIdentifier": "frontier",
        "compatibleGameVersions": { "minimum": "1.0.0", "maximum": "2.0.0" },
        "packageDependencies": [
            { "identifier": "northern-reaches", "minimum": "1.0.0", "required": true }
        ],
        "supportedEnvironments": ["headless", "client"],
        "requestedAuthorizations": ["script"]
    }`);
    write(buildPath(modDir, "asset", "sky.txt"), "mod-storm-sky");
    write(buildPath(modDir, "asset", "core-seal.txt"), "mod-attempted-tamper-override");
    write(buildPath(modDir, "configuration", "mod_cfg.json"), `{
        "sourceIdentifier": "enhanced-weather-cfg",
        "scopeLevel": "modification",
        "entries": {
            "game.weatherIntensity": 2.25
        }
    }`);
    // Mod also tries to sneak in an unauthorized officialContent layer (must be rejected!).
    write(buildPath(modDir, "configuration", "sneaky.json"), `{
        "sourceIdentifier": "mod-sneaky-official",
        "scopeLevel": "officialContent",
        "entries": {
            "game.coreRule": "hacked"
        }
    }`);
    write(buildPath(modDir, "script", "storm.js"), `function on_init() {}`);
    write(buildPath(modDir, "script", "storm.json"), `{
        "identifier": "storm",
        "resource": "enhanced-weather://@script:storm.js",
        "language": "javascript",
        "entryPoints": { "initialize": "on_init" }
    }`);

    // Generate ephemeral Ed25519 publisher key and sign the official expansion!
    TestEd25519Key pubKey;
    assert(TestEd25519Key.generate(root, pubKey), "openssl Ed25519 keygen failed");

    CookOptions cookOpts;
    cookOpts.packageSigners["northern-reaches"] = &pubKey.sign;

    auto cooker = new ContentCooker();

    // 1. Initial cook -> builds all 3 packages with configurable database names!
    CookReport initial = cooker.cookProject(projRoot, cookOpts);
    assert(initial.ok, initial.diagnostics.length > 0 ? initial.diagnostics[0].message : "cook failed");
    assert(initial.packages.length == 3);
    assert(exists(buildPath(projRoot, "build", "content", "game", "resources", ".catalog.drw")));
    assert(exists(buildPath(projRoot, "build", "content", "expansion", "northern-reaches",
        "northern-reaches", ".catalog.drw")));
    assert(exists(buildPath(projRoot, "build", "mod", "enhanced-weather",
        "enhanced-weather", ".catalog.drw")));

    // 2. Second cook with NO changes -> reuses 100% of cooked databases!
    CookReport second = cooker.cookProject(projRoot, cookOpts);
    assert(second.ok);
    foreach (ref p; second.packages)
    {
        assert(p.reused && p.cookedCount == 0 && p.deletedCount == 0);
    }

    // 3. Incremental edit + addition + deletion -> cooks ONLY changed files!
    write(buildPath(gameDir, "asset", "sky.txt"), "base-sky-v2");
    write(buildPath(gameDir, "asset", "added.txt"), "newly-added");
    remove(buildPath(gameDir, "asset", "obsolete.txt"));
    CookReport inc = cooker.cookProject(projRoot, cookOpts);
    assert(inc.ok);
    foreach (ref p; inc.packages)
    {
        if (p.packageIdentifier == "frontier")
        {
            assert(!p.reused && p.cookedCount == 2 && p.deletedCount == 1);
            assert(p.unchangedCount > 0);
        }
        else
        {
            assert(p.reused);
        }
    }

    // 4. Cooking failure recovery -> malformed JSON fails cook, prior cooked DB remains 100% intact!
    write(buildPath(gameDir, "prefab", "broken.json"), `{ "identifier": "broken", NOT_JSON `);
    CookReport broken = cooker.cookProject(projRoot, cookOpts);
    assert(!broken.ok);
    assert(exists(buildPath(projRoot, "build", "content", "game", "resources", ".catalog.drw")));
    remove(buildPath(gameDir, "prefab", "broken.json"));

    // 5. Assemble production bundle (zero source files!) and run discovery/activation/verification!
    string bundleDir = buildPath(root, "dist-bundle");
    string err;
    assert(ContentCooker.assembleBundle(inc, bundleDir, err), err);
    assert(!exists(buildPath(bundleDir, "project")));
    assert(!exists(buildPath(bundleDir, ".cook-state")));
    assert(exists(buildPath(bundleDir, "content", "game", "resources", ".catalog.drw")));

    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.packages().addPublisherPublicKey(pubKey.publicKey);
    ctx.packages().setDevelopmentTrustEnabled(false); // Production trust!

    auto backend = new WardrobePackageBackend();
    size_t found = ctx.packages().discoverBundledLayout(
        buildPath(bundleDir, "content"), buildPath(bundleDir, "mod"), backend, false);
    assert(found == 3);

    PackageResolutionResult actRes;
    assert(ctx.packages().activatePackages(
        ["frontier", "northern-reaches", "enhanced-weather"], backend, actRes),
        actRes.errors.length > 0 ? actRes.errors[0] : "activation failed");
    assert(actRes.activationOrder == ["frontier", "northern-reaches", "enhanced-weather"]);

    // Verify official expansion passed Ed25519 signature verification!
    ContentPackageRecord expRec;
    assert(ctx.packages().lookupPackage("northern-reaches", expRec));
    assert(expRec.integrityVerified);
    assert(expRec.verificationStatus == ContentVerificationStatus.verified);

    // Apply base game manifest so configuration settings exist, then re-verify layers!
    ContentPackageRecord gameRec;
    assert(ctx.packages().lookupPackage("frontier", gameRec));
    assert(ctx.applyManifest(gameRec.manifest) == ManifestStatus.success);
    // Re-activate to apply expansion & mod configuration layers against bound manifest settings.
    assert(ctx.packages().activatePackages(
        ["frontier", "northern-reaches", "enhanced-weather"], backend, actRes));

    // Verify configuration precedence: mod overrode weatherIntensity (2.25), while mod's sneaky
    // officialContent attempt was rejected so expansion's coreRule ("arctic") stayed intact!
    PropertyValue weatherVal, ruleVal;
    assert(ctx.configuration().get("game.weatherIntensity", weatherVal));
    assert(weatherVal.floatingValue == 2.25);
    assert(ctx.configuration().get("game.coreRule", ruleVal));
    assert(ruleVal.stringValue == "arctic");

    // Verify resource precedence & protected resources & explicit package-qualified references!
    ResourceHandle h;
    assert(ctx.resourceCache().acquireBytes("content://@asset:sky.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "mod-storm-sky"); // Mod wins overridable logical reference!
    h.release();

    assert(ctx.resourceCache().acquireBytes("frontier://@asset:sky.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "base-sky-v2"); // Explicit base package reference never overridden!
    h.release();

    assert(ctx.resourceCache().acquireBytes("northern-reaches://@asset:sky.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "expansion-aurora-sky");
    h.release();

    // Protected resource CANNOT be overridden by the mod!
    assert(ctx.resourceCache().acquireBytes("content://@asset:core-seal.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "immutable-core-seal");
    h.release();

    // Deleted asset stays deleted!
    assert(ctx.resourceCache().acquireBytes("content://@asset:obsolete.txt", h) != SULFUR_STATUS_SUCCESS);

    // LayeredPrefabProvider resolves expansion's hero override over base game!
    assert(ctx.packages().prefabProvider().resolvingPackage("hero") == "northern-reaches");

    // Verify compiled SPIR-V shader was produced by glslc and stored as native binary!
    assert(ctx.resourceCache().acquireBytes("content://@shader:pulse.spv", h) == SULFUR_STATUS_SUCCESS);
    assert(h.bytes().length >= 4 && h.bytes()[0] == 0x03 && h.bytes()[1] == 0x02 &&
        h.bytes()[2] == 0x23 && h.bytes()[3] == 0x07); // SPIR-V magic number 0x07230203!
    h.release();

    // Verify ExecutionTrustPolicy denies unauthorized mod script while trusting verified expansion!
    string trustReason;
    assert(!ctx.contentTrust().policy().permitsModScripts("enhanced-weather", trustReason));
    ContentOrigin expOrigin;
    assert(ctx.contentTrust().providerOrigin("northern-reaches", expOrigin));
    assert(ctx.contentTrust().policy().permitsGameplayScripts(expOrigin, trustReason));

    // Verify ScriptPackageApi (`scripting.api.packages`) from a real JavaScript script!
    ConfigurationLayer scriptLayer;
    scriptLayer.scopeLevel = ConfigurationScope.gameDeveloper;
    scriptLayer.sourceIdentifier = "enable-js-pkg-api";
    scriptLayer.entries = [
        ConfigurationEntry("scripting.language.javascript", propBool(true)),
        ConfigurationEntry("scripting.api.packages", propBool(true)),
    ];
    assert(ctx.configuration().applyLayer(scriptLayer, ModuleExecutionEnvironment.headless) == ManifestStatus.success);
    GameManifest scriptMan = gameRec.manifest;
    scriptMan.scripts = ["@script:pkg_query"];
    GameplayScripting gs;
    string gsErr;
    assert(GameplayScripting.start(ctx, scriptMan, "game", gs, gsErr), gsErr);
    gs.finish();

    // Verify GameplayScripting rejects an unauthorized mod script ("enhanced-weather://@script:storm")!
    GameManifest unauthorizedModScriptMan = gameRec.manifest;
    unauthorizedModScriptMan.scripts = ["enhanced-weather://@script:storm"];
    GameplayScripting blockedGs;
    assert(!GameplayScripting.start(ctx, unauthorizedModScriptMan, "game", blockedGs, gsErr));

    // Verify Persistence integration: active packages & activation order stamped into save!
    auto memStore = new MemoryPersistenceStorageProvider("saves");
    assert(ctx.persistence().registerStorageProvider("saves", memStore) == PersistenceStatus.success);
    PersistencePolicy pPol;
    pPol.identifier = "cp";
    assert(ctx.persistence().registerPolicy(pPol) == PersistenceStatus.success);
    PersistenceScopeDefinition pSc;
    pSc.identifier = "world";
    pSc.providerIdentifier = "saves";
    pSc.policyIdentifiers = ["cp"];
    assert(ctx.persistence().registerScope(pSc) == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("world") == PersistenceStatus.success);
    assert(ctx.persistence().checkpointScope("world", "slot-1").ok());

    PersistenceRecordMetadata savedMeta;
    assert(memStore.readMetadata("world", "", "slot-1", savedMeta, err) == PersistenceStatus.success);
    assert(savedMeta.packageActivationOrder == ["frontier", "northern-reaches", "enhanced-weather"]);
    assert(savedMeta.contentDependencies.length == 3);

    // If an active expansion is removed, restoring fails cleanly without discarding saved state!
    ctx.persistence().setContentDependencies([
        PersistedContentDependency("frontier", "game", ModuleVersion(1, 2, 0), true),
    ]);
    PersistenceResult missingPkgRestore = ctx.persistence().restoreScope("world", "slot-1");
    assert(missingPkgRestore.status == PersistenceStatus.missingDependency);
    // Saved record is still intact in storage!
    assert(memStore.readMetadata("world", "", "slot-1", savedMeta, err) == PersistenceStatus.success);

    // 6. Interactive development live update (`DevelopmentLiveUpdater`)!
    auto devCtx = EngineContext.create();
    scope (exit) devCtx.destroy();
    devCtx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    devCtx.packages().addPublisherPublicKey(pubKey.publicKey);
    devCtx.packages().setDevelopmentTrustEnabled(true);
    assert(devCtx.packages().discoverBundledLayout(
        buildPath(projRoot, "build", "content"), buildPath(projRoot, "build", "mod"), backend, true) == 3);
    assert(devCtx.packages().activatePackages(["frontier", "northern-reaches"], backend, actRes));

    assert(devCtx.resourceCache().acquireBytes("content://@asset:glacier.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "northern-glacier");
    h.release();

    // Edit source asset -> live updater recooks incrementally, swaps read-only DB, invalidates cache!
    write(buildPath(expDir, "asset", "glacier.txt"), "northern-glacier-live-v2");
    auto updater = new DevelopmentLiveUpdater(projRoot, cookOpts);
    DevelopmentUpdateReport liveRep = updater.pollAndApply(devCtx, backend);
    assert(liveRep.ok && liveRep.updated && !liveRep.requiresRestart);
    assert(liveRep.changedPackages.canFind("northern-reaches"));

    assert(devCtx.resourceCache().acquireBytes("content://@asset:glacier.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "northern-glacier-live-v2");
    h.release();

    // Edit manifest -> live updater reports requiresRestart = true!
    write(buildPath(expDir, "manifest.json"), `{
        "identifier": "northern-reaches",
        "title": "Northern Reaches Revised",
        "description": "Official winter expansion v1.0.1",
        "author": "Blue Lava",
        "publisher": "Blue Lava Studio",
        "license": "MIT",
        "version": "1.0.1",
        "packageKind": "expansion",
        "targetGameIdentifier": "frontier",
        "compatibleGameVersions": { "minimum": "1.0.0", "maximum": "1.9.9" },
        "supportedEnvironments": ["headless", "client"],
        "signatureMetadata": { "required": true }
    }`);
    DevelopmentUpdateReport manifestRep = updater.pollAndApply(devCtx, backend);
    assert(manifestRep.ok && manifestRep.updated && manifestRep.requiresRestart);
}

unittest
{
    // Dependency resolution edge cases: missing dep, incompatible version, conflict, cycle,
    // plus user PackageActivationPreferences persistence in a separate user preferences DB.
    ContentPackageRecord makeRec(string id, ContentPackageKind kind, ModuleVersion ver,
        string targetGame = "")
    {
        ContentPackageRecord r;
        r.manifest.identifier = id;
        r.manifest.title = id;
        r.manifest.gameVersion = ver;
        r.manifest.engineCompatibility.minimum = ModuleVersion(0, 1, 0);
        r.manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
        r.manifest.packageKind = kind;
        r.manifest.targetGameIdentifier = targetGame;
        r.state = ContentPackageState.available;
        return r;
    }

    auto base = makeRec("demo", ContentPackageKind.game, ModuleVersion(1, 0, 0));
    auto expA = makeRec("exp-a", ContentPackageKind.expansion, ModuleVersion(1, 0, 0), "demo");
    auto modConflict = makeRec("mod-c", ContentPackageKind.mod, ModuleVersion(1, 0, 0), "demo");
    modConflict.manifest.conflictingPackages = [PackageConflict("exp-a", "mutually exclusive")];

    auto confRes = resolveContentPackages([base, expA, modConflict], ["demo", "exp-a", "mod-c"]);
    assert(!confRes.ok);
    assert(confRes.errors.length > 0);

    // Incompatible base game version
    auto futureExp = makeRec("exp-future", ContentPackageKind.expansion, ModuleVersion(1, 0, 0), "demo");
    futureExp.manifest.compatibleGameVersions.minimum = ModuleVersion(2, 0, 0);
    auto incompatRes = resolveContentPackages([base, futureExp], ["demo", "exp-future"]);
    assert(!incompatRes.ok);

    // Circular dependency between two mods
    auto cyc1 = makeRec("mod-1", ContentPackageKind.mod, ModuleVersion(1, 0, 0), "demo");
    cyc1.manifest.packageDependencies = [PackageDependency("mod-2", ModuleVersion.init, ModuleVersion.init, true)];
    auto cyc2 = makeRec("mod-2", ContentPackageKind.mod, ModuleVersion(1, 0, 0), "demo");
    cyc2.manifest.packageDependencies = [PackageDependency("mod-1", ModuleVersion.init, ModuleVersion.init, true)];
    auto cycRes = resolveContentPackages([base, cyc1, cyc2], ["demo", "mod-1", "mod-2"]);
    assert(!cycRes.ok);

    // Persistent PackageActivationPreferences in user preferences Wardrobe DB
    string userDb = buildPath(tempDir(), "bluelava-pkg-prefs-" ~ randomUUID().toString());
    mkdirRecurse(userDb);
    scope (exit) rmdirRecurse(userDb);
    string err;
    {
        auto w = WardrobeResourceProvider.open(userDb, WARDROBE_READ_WRITE, err);
        assert(w !is null, err);
        PackageActivationPreferences p;
        p.gameIdentifier = "demo";
        p.enabledExpansions = ["exp-a"];
        p.enabledMods = ["mod-x", "mod-y"];
        p.activationOrder = ["demo", "exp-a", "mod-y", "mod-x"];
        assert(w.savePackageActivationPreferences(p, err), err);
        assert(w.closeChecked(err), err);
    }
    {
        auto r = WardrobeResourceProvider.open(userDb, WARDROBE_READ_ONLY, err);
        assert(r !is null, err);
        scope (exit) r.destroy();
        PackageActivationPreferences loaded;
        assert(r.loadPackageActivationPreferences("demo", loaded, err), err);
        assert(loaded.enabledExpansions == ["exp-a"]);
        assert(loaded.enabledMods == ["mod-x", "mod-y"]);
        assert(loaded.activationOrder == ["demo", "exp-a", "mod-y", "mod-x"]);
    }
}
