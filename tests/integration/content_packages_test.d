// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.examples.content_packages_test;

version (Windows)
{
    private enum nativeFixtureName = "native_module_test.dll";
    private enum executableSuffix = ".exe";
}
else
{
    private enum nativeFixtureName = "native_module_test.so";
    private enum executableSuffix = "";
}

import bluelava.cooking;
import bluelava.core.manifest : ContentPackageKind;
import bluelava.modules.cutscene.api : CutsceneDefinition;
import bluelava.modules.input.api : InputDefinitionDocument;
import bluelava.modules.ui.api : UiDefinition;
import bluelava.wardrobe : WARDROBE_READ_ONLY, WardrobeResourceProvider;
import std.conv : to;
import std.digest : LetterCase, toHexString;
import std.file : copy, dirEntries, exists, isDir, isFile, mkdirRecurse, read, remove,
    rmdirRecurse, SpanMode, tempDir, write;
import std.json : JSONValue;
import std.path : absolutePath, buildPath, dirName, relativePath;
import std.process : execute;
import std.string : indexOf;
import std.uuid : randomUUID;

/// The path of one of the test's files or folders. Bazel links them into the working directory, except on
/// Windows PCs without symbolic links, where a manifest lists the files.
private string runfilePath(string relative)
{
    import std.algorithm.searching : startsWith;
    import std.file : readText;
    import std.process : environment;
    import std.string : lineSplitter;

    string manifest = environment.get("RUNFILES_MANIFEST_FILE", "");
    if (!exists(relative) && manifest.length != 0)
    {
        string entry = "_main/" ~ relative;
        foreach (line; readText(manifest).lineSplitter)
        {
            ptrdiff_t separator = line.indexOf(' ');
            if (separator < 0 || !line.startsWith(entry))
            {
                continue;
            }
            string inside = line[entry.length .. separator];
            if (inside.length == 0 || inside[0] == '/')
            {
                return line[separator + 1 .. $ - inside.length];
            }
        }
    }
    return relative;
}

private void copyTree(string srcDir, string dstDir)
{
    string absSrc = absolutePath(srcDir);
    mkdirRecurse(dstDir);
    foreach (entry; dirEntries(absSrc, SpanMode.depth))
    {
        string rel = relativePath(absolutePath(entry.name), absSrc);
        string dst = buildPath(dstDir, rel);
        if (entry.isDir)
            mkdirRecurse(dst);
        else if (entry.isFile)
        {
            mkdirRecurse(dirName(dst));
            copy(entry.name, dst);
        }
    }
}

private void safeRemove(string p)
{
    if (exists(p)) { try remove(p); catch (Exception) {} }
}

private struct ExampleSigner
{
    string dir;
    string privPem;
    ubyte[32] pubKey;

    static bool create(string root, out ExampleSigner s)
    {
        s.dir = buildPath(root, "signer");
        mkdirRecurse(s.dir);
        s.privPem = buildPath(s.dir, "priv.pem");
        string pubDer = buildPath(s.dir, "pub.der");
        if (execute(["openssl", "genpkey", "-algorithm", "ED25519", "-out", s.privPem]).status != 0)
            return false;
        if (execute(["openssl", "pkey", "-in", s.privPem, "-pubout", "-outform", "DER",
            "-out", pubDer]).status != 0)
            return false;
        auto der = cast(const(ubyte)[]) read(pubDer);
        if (der.length < 32) return false;
        s.pubKey[] = der[$ - 32 .. $];
        return true;
    }

    bool sign(const(ubyte)[] msg, out ubyte[64] sig, out string error)
    {
        string inPath = buildPath(dir, "in-" ~ randomUUID().toString() ~ ".bin");
        string outPath = buildPath(dir, "sig-" ~ randomUUID().toString() ~ ".bin");
        scope (exit) { safeRemove(inPath); safeRemove(outPath); }
        write(inPath, msg);
        auto res = execute(["openssl", "pkeyutl", "-sign", "-inkey", privPem,
            "-rawin", "-in", inPath, "-out", outPath]);
        if (res.status != 0) { error = res.output; return false; }
        auto bytes = cast(const(ubyte)[]) read(outPath);
        if (bytes.length != 64) { error = "bad sig length"; return false; }
        sig[] = bytes[0 .. 64];
        error = null;
        return true;
    }
}

// One menu in four languages reads the same from the source files and from a packaged game.
version (BlueLavaWebTransportLoopback) {} else unittest
{
    import bluelava.cooking.localization : extractCatalog, readCatalog, saveCatalog;
    import bluelava.cooking.source_parser : parseUiDefinitionJson;
    import bluelava.core.context : EngineConfig, EngineContext;
    import bluelava.designer.viewport : ProjectSourceProvider;
    import bluelava.modules.ui.api;
    import bluelava.modules.ui.manager : UiInstantiateOptions;
    import bluelava.modules.ui.sulfur_provider : SulfurUiModule;
    import std.file : readText;
    import std.json : parseJSON;

    string work = buildPath(tempDir(), "bluelava-language-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(work);
    string project = buildPath(work, "menu-game");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    write(buildPath(project, "project.json"), `{"projectIdentifier":"menu-game","displayName":"Menu Game"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"menu-game","title":"Menu Game","version":"1.0.0",
        "packageKind":"game","license":"MIT","supportedEnvironments":["client","headless"],
        "startupInterfaces":[{"interfaceIdentifier":"content://@ui:menu","visible":true}]}`);
    write(buildPath(game, "ui", "menu.json"), `{"identifier":"menu","root":{"kind":"column","identifier":"root",
        "children":[{"kind":"button","identifier":"new","text":"New game"},
        {"kind":"button","identifier":"load","text":"Load"},
        {"kind":"label","identifier":"lives","text":"Lives"},
        {"kind":"label","identifier":"literal","text":"v1.0"}]}}`);
    auto catalog = readCatalog(game);
    extractCatalog(game, catalog);
    foreach (id, key; ["menu.new": "menu.new_game", "menu.lives": "menu.lives"])
        catalog.data["bindings"][id]["key"] = key;
    catalog.data["bindings"]["menu.lives"]["arguments"] = parseJSON(`{"count":3,"cost":1234.5}`);
    catalog.data["locales"] = parseJSON(`{
        "en":{"messages":{"menu.new_game":"New game","menu.load":"Load","menu.literal":"v1.0",
            "menu.lives":{"one":"{count} life","other":"{count} lives for {cost, currency, USD}"}}},
        "fr":{"messages":{"menu.new_game":"Démarrer une nouvelle aventure extraordinaire",
            "menu.lives":{"one":"{count} vie","other":"{count} vies pour {cost, currency, USD}"}}},
        "ja":{"messages":{"menu.new_game":"新しいゲーム"}},
        "ar":{"rtl":true,"messages":{"menu.new_game":"لعبة جديدة",
            "menu.lives":{"few":"{count} أرواح","other":"{count} روح"}}}}`);
    saveCatalog(game, catalog);

    auto report = new ContentCooker().cookProject(project);
    assert(report.ok, report.to!string);
    string bundle = buildPath(work, "bundle"), error;
    assert(ContentCooker.assembleBundle(report, bundle, error), error);

    string[][string] shown(string root)
    {
        auto context = EngineContext.create(EngineConfig.init);
        scope (exit) context.destroy();
        if (root.length)
        {
            auto content = WardrobeResourceProvider.open(root, WARDROBE_READ_ONLY, error);
            assert(content !is null, error);
            assert(context.resources().add("game", content));
        }
        else
        {
            auto source = new ProjectSourceProvider();
            source.setSourceRoot(game);
            assert(context.resources().add("game", source));
        }
        auto provider = new SulfurUiModule(context);
        assert(provider.initializePreview(null, 800, 600));
        scope (exit) provider.shutdownModule();
        auto manager = provider.uiManager();
        UiInterfaceHandle open;
        UiFailure failure;
        UiStatus status;
        if (root.length)
            status = manager.instantiateResource("content://@ui:menu", UiInstantiateOptions.init, open, failure);
        else
        {
            UiDefinition menu;
            assert(parseUiDefinitionJson(readText(buildPath(game, "ui", "menu.json")), "menu.json", menu, error), error);
            status = manager.instantiateDefinition(menu, "", UiInstantiateOptions.init, open, failure);
        }
        assert(status == UiStatus.success, failure.describe());
        string[][string] texts;
        // The last locale is the first again: switching back restores the original text.
        foreach (i, locale; ["en", "fr-CA", "ja", "ar", "en"])
        {
            assert(manager.setLocale(locale));
            string[] screen;
            foreach (id; ["new", "load", "lives", "literal"])
            {
                string text;
                assert(provider.text(manager.findControlInInterface(open, id), text) == UiStatus.success);
                screen ~= text;
            }
            if (i == 4) assert(screen == texts["en"]);
            texts[locale] = screen;
        }
        return texts;
    }

    auto source = shown(null);
    assert(source["en"] == ["New game", "Load", "3 lives for $1,234.50", "v1.0"], source["en"].to!string);
    assert(source["fr-CA"][0 .. 2] == ["Démarrer une nouvelle aventure extraordinaire", "Load"]);
    assert(source["fr-CA"][2].indexOf("3 vies pour 1\u00a0234,50") == 0, source["fr-CA"][2]);
    assert(source["ja"] == ["新しいゲーム", "Load", "3 lives for $1,234.50", "v1.0"], source["ja"].to!string);
    assert(source["ar"][0] == "لعبة جديدة" && source["ar"][2].indexOf("أرواح") > 0, source["ar"].to!string);
    assert(shown(buildPath(project, "build", "content", "game", "menu-game")) == source);
    assert(shown(buildPath(bundle, "content", "game", "menu-game")) == source);
}

version (BlueLavaWebTransportLoopback) {} else unittest
{
    string work = buildPath(tempDir(), "bluelava-example-pkg-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);

    string srcProject = runfilePath("tests/integration/fixtures/frontier");
    assert(exists(srcProject) && isDir(srcProject));

    string devProject = buildPath(work, "frontier");
    copyTree(srcProject, devProject);

    // Add typed Input, UI, and Cutscene definitions to verify full development cooking in dev Player!
    string devGameDir = buildPath(devProject, "project", "game");
    mkdirRecurse(buildPath(devGameDir, "input"));
    mkdirRecurse(buildPath(devGameDir, "ui"));
    mkdirRecurse(buildPath(devGameDir, "cutscene"));
    write(buildPath(devGameDir, "input", "controls.json"), `{
        "identifier": "controls",
        "contexts": [{ "identifier": "gameplay", "activeByDefault": true }],
        "actions": [{ "identifier": "interact", "valueKind": "digital", "contextIdentifier": "gameplay" }],
        "bindings": [{ "identifier": "interact_e", "action": "interact", "kind": "control", "primary": "key.e" }]
    }`);
    write(buildPath(devGameDir, "ui", "hud.json"), `{
        "identifier": "hud",
        "displayName": "Frontier HUD",
        "root": {
            "kind": "column",
            "identifier": "hud_root",
            "children": [{ "kind": "label", "identifier": "title", "text": "Frontier" }]
        }
    }`);
    write(buildPath(devGameDir, "cutscene", "intro.json"), `{
        "identifier": "intro",
        "skip": "always",
        "seekable": true,
        "segments": [{
            "identifier": "seg1",
            "durationNanoseconds": 1000000000,
            "skippable": true,
            "cues": [{
                "identifier": "cap1",
                "kind": "caption",
                "startNanoseconds": 0,
                "durationNanoseconds": 1000000000,
                "captions": [{ "language": "en", "text": "Welcome" }]
            }]
        }]
    }`);

    string devPlayer = runfilePath("player/bluelava-player-dev-headless" ~ executableSuffix);
    string prodPlayer = runfilePath("player/bluelava-player-headless" ~ executableSuffix);
    assert(exists(devPlayer));
    assert(exists(prodPlayer));

    // 1. Launch Development Player directly from the editable file-based project!
    //    Performs initial just-in-time cooking into `build/` and runs with live updater active!
    auto devRun1 = execute([
        devPlayer,
        "--project", devProject,
        "--dev-trust",
        "--live-reload-interval-ms", "0",
        "--expansion", "northern-reaches",
        "--mod", "enhanced-weather",
        "--frames", "3",
    ]);
    assert(devRun1.status == 0, "devPlayer run 1 failed:\n" ~ devRun1.output);
    string cookedGameDb = buildPath(devProject, "build", "content", "game", "frontier");
    assert(exists(buildPath(cookedGameDb, ".catalog.drw")));
    assert(exists(buildPath(devProject, "build", "content", "expansion", "northern-reaches",
        "northern-reaches", ".catalog.drw")));
    assert(exists(buildPath(devProject, "build", "mod", "enhanced-weather",
        "enhanced-weather", ".catalog.drw")));

    // Verify typed Input, UI, and Cutscene records were cooked by bluelava-player-dev-headless!
    {
        string dbErr;
        auto reader = WardrobeResourceProvider.open(cookedGameDb, WARDROBE_READ_ONLY, dbErr);
        assert(reader !is null, dbErr);
        scope (exit) reader.destroy();
        InputDefinitionDocument inDoc;
        UiDefinition uiDoc;
        CutsceneDefinition cutDoc;
        assert(reader.loadInputDefinition("controls", inDoc, dbErr), dbErr);
        assert(inDoc.actions.length == 1 && inDoc.actions[0].identifier == "interact");
        assert(reader.loadUiDefinition("hud", uiDoc, dbErr), dbErr);
        assert(uiDoc.root.children.length == 1 && uiDoc.root.children[0].text == "Frontier");
        assert(reader.loadCutsceneDefinition("intro", cutDoc, dbErr), dbErr);
        assert(cutDoc.segments.length == 1 && cutDoc.segments[0].identifier == "seg1");
    }

    // 1b. Cooking failure recovery in Development Player: malformed cutscene fails startup cook
    //     while preserving the previously valid cooked Wardrobe database intact!
    write(buildPath(devGameDir, "cutscene", "broken.json"), `{ "identifier": "broken", "segments": [] }`);
    auto devFailedCook = execute([
        devPlayer,
        "--project", devProject,
        "--dev-trust",
        "--frames", "1",
    ]);
    assert(devFailedCook.status != 0);
    assert(exists(buildPath(cookedGameDb, ".catalog.drw")));
    remove(buildPath(devGameDir, "cutscene", "broken.json"));

    // 2. Second Development Player launch reuses unchanged cooked databases cleanly!
    auto devRun2 = execute([
        devPlayer,
        "--project", devProject,
        "--dev-trust",
        "--expansion", "northern-reaches",
        "--mod", "enhanced-weather",
        "--frames", "2",
    ]);
    assert(devRun2.status == 0, "devPlayer run 2 failed:\n" ~ devRun2.output);

    // 3. Cook with Ed25519 signature for official expansion and assemble a production bundle!
    ExampleSigner signer;
    assert(ExampleSigner.create(work, signer));
    CookOptions prodCookOpts;
    prodCookOpts.forceRecook = true;
    prodCookOpts.packageSigners["northern-reaches"] = &signer.sign;

    auto cooker = new ContentCooker();
    CookReport prodCook = cooker.cookProject(devProject, prodCookOpts);
    assert(prodCook.ok);

    string bundleDir = buildPath(work, "frontier-bundle");
    string err;
    assert(ContentCooker.assembleBundle(prodCook, bundleDir, err), err);

    // Delete the entire development source project to prove production bundle is 100% self-contained!
    rmdirRecurse(devProject);
    assert(!exists(devProject));
    assert(!exists(buildPath(bundleDir, "project")));

    // 4. Launch PRODUCTION Player (zero dependency on //cooking!) against the bundled distribution!
    string pubKeyHex = toHexString!(LetterCase.lower)(signer.pubKey)[].idup;
    auto prodRun = execute([
        prodPlayer,
        "--content-root", buildPath(bundleDir, "content"),
        "--publisher-key", pubKeyHex,
        "--expansion", "northern-reaches",
        "--mod", "enhanced-weather",
        "--frames", "2",
    ]);
    assert(prodRun.status == 0, "prodPlayer bundled run failed:\n" ~ prodRun.output);

    auto serverRun = execute([
        runfilePath("server/bluelava-server" ~ executableSuffix),
        "--content-root", buildPath(bundleDir, "content"),
        "--publisher-key", pubKeyHex,
        "--module", absolutePath(runfilePath(nativeFixtureName)),
        "--capability", "native-test",
        "--provider", "native-test=bluelava.test.native-c",
        "--frames", "2",
    ]);
    assert(serverRun.status == 0, "Server bundled run failed:\n" ~ serverRun.output);

    // 5. Production Player explicitly rejects `--project` and dev-only live reload flags!
    auto prodRejectsDev = execute([
        prodPlayer,
        "--project", bundleDir,
        "--frames", "1",
    ]);
    assert(prodRejectsDev.status != 0);
    assert(prodRejectsDev.output.indexOf("development Player") >= 0, prodRejectsDev.output);

    auto prodRejectsLiveReload = execute([
        prodPlayer,
        "--content-root", buildPath(bundleDir, "content"),
        "--no-live-reload",
        "--frames", "1",
    ]);
    assert(prodRejectsLiveReload.status != 0);
    assert(prodRejectsLiveReload.output.indexOf("development mode") >= 0, prodRejectsLiveReload.output);

    // 6. Standalone third-party mod project referencing an external base game!
    string standaloneModProj = buildPath(work, "standalone-mod");
    mkdirRecurse(buildPath(standaloneModProj, "project", "asset"));
    write(buildPath(standaloneModProj, "project.json"), `{
        "projectIdentifier": "custom-clouds",
        "displayName": "Custom Clouds Mod",
        "externalBaseGamePath": ` ~ JSONValue(buildPath(bundleDir, "content", "game", "frontier")).toString() ~ `
    }`);
    write(buildPath(standaloneModProj, "project", "manifest.json"), `{
        "identifier": "custom-clouds",
        "title": "Custom Clouds",
        "description": "Independently developed mod referencing installed Frontier",
        "author": "Independent Modder",
        "license": "MIT",
        "version": "1.0.0",
        "packageKind": "mod",
        "targetGameIdentifier": "frontier",
        "supportedEnvironments": ["headless", "client"]
    }`);
    write(buildPath(standaloneModProj, "project", "asset", "sky.txt"), "standalone-mod-clouds");

    CookReport modCook = cooker.cookProject(standaloneModProj);
    assert(modCook.ok);
    assert(modCook.packages.length == 1);
    assert(modCook.packages[0].kind == ContentPackageKind.mod);
    assert(exists(buildPath(standaloneModProj, "build", "mod", "custom-clouds",
        "custom-clouds", ".catalog.drw")));

    // Load the standalone cooked mod into production Player via `--mod-dir`!
    auto prodWithStandaloneMod = execute([
        prodPlayer,
        "--content-root", buildPath(bundleDir, "content"),
        "--publisher-key", pubKeyHex,
        "--mod-dir", buildPath(standaloneModProj, "build", "mod"),
        "--mod", "custom-clouds",
        "--frames", "2",
    ]);
    assert(prodWithStandaloneMod.status == 0,
        "prodPlayer with standalone mod failed:\n" ~ prodWithStandaloneMod.output);
}

version (BlueLavaWebTransportLoopback) {} else unittest
{
    import bluelava.application.host : adoptGameDatabase;
    import bluelava.core.context;
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.modules.physics.sulfur_provider : sulfurPhysicsModuleDescriptor;
    import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
    import bluelava.wardrobe : GameDatabase, WARDROBE_READ_WRITE, WardrobePersistenceStorageProvider,
        openGameDatabase, openPersistenceDatabase;
    import std.conv : to;

    string work = buildPath(tempDir(), "bluelava-server-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);
    string gamePath = buildPath(work, "game");
    string deploymentPath = buildPath(work, "deployment");
    string savePath = buildPath(work, "saves");
    string error;

    {
        auto writer = WardrobeResourceProvider.open(gamePath, WARDROBE_READ_WRITE, error);
        assert(writer !is null, error);
        scope (exit) writer.destroy();

        GameManifest manifest;
        manifest.identifier = "dedicated";
        manifest.title = "Dedicated Server";
        manifest.gameVersion = ModuleVersion(1, 0, 0);
        manifest.supportedEnvironments = [ModuleExecutionEnvironment.server];
        manifest.requiredCapabilities = ["bluelava.math", "bluelava.scene", "bluelava.physics"];
        manifest.scripts = ["@script:simulation"];
        manifest.session.menuDomains = ["menu"];
        manifest.session.gameplayDomains = ["world"];
        manifest.session.startInMainMenu = true;
        DomainConfig menu;
        menu.identifier = "menu";
        menu.name = "Menu";
        menu.description = "Client menu";
        DomainConfig world;
        world.identifier = "world";
        world.name = "World";
        world.description = "Authoritative world";
        world.stepMode = DomainStepMode.fixed;
        world.fixedDeltaNanoseconds = 1_000_000;
        manifest.startupDomains = [menu, world];
        manifest.startupInstances = [StartupPrefabInstance("menu", "client-menu"),
            StartupPrefabInstance("world", "hero")];

        PersistencePolicy policy;
        policy.identifier = "checkpoint";
        policy.mode = PersistenceOperationMode.checkpoint;
        policy.triggers = [PersistenceTriggerKind.lifecycleShutdown];
        manifest.persistence.policies = [policy];

        PersistenceScopeDefinition scopeDefinition;
        scopeDefinition.identifier = "campaign";
        scopeDefinition.providerIdentifier = "saves";
        scopeDefinition.authority = PersistenceAuthority.authoritativeServer;
        scopeDefinition.policyIdentifiers = [policy.identifier];
        scopeDefinition.allowScriptRead = true;
        scopeDefinition.allowScriptWrite = true;
        manifest.persistence.scopes = [scopeDefinition];
        manifest.persistence.defaultActiveScopes = [scopeDefinition.identifier];

        Prefab hero;
        hero.identifier = "hero";
        PrefabEntityTemplate entity;
        entity.localId = "hero";
        entity.name = "Hero";
        entity.components = [
            PrefabComponentTemplate("bluelava.scene.instance",
                [PrefabPropertyValue("scene", propString("game://simulation.gltf"))]),
            PrefabComponentTemplate("bluelava.physics.body", [PrefabPropertyValue("y", propFloat(2.0))]),
            PrefabComponentTemplate("bluelava.physics.collider"),
        ];
        hero.entities = [entity];
        assert(writer.upsertPrefab(hero, error), error);

        enum sceneSource = `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`
            ~ `"extensionsUsed":["KHR_lights_punctual"],"extensions":{"KHR_lights_punctual":`
            ~ `{"lights":[{"type":"directional","intensity":1}]}},`
            ~ `"nodes":[{"mesh":0,"extensions":{"KHR_lights_punctual":{"light":0}}}],`
            ~ `"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],`
            ~ `"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,`
            ~ `AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],`
            ~ `"bufferViews":[{"buffer":0,"byteLength":36}],`
            ~ `"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",`
            ~ `"min":[0,0,0],"max":[1,1,0]}]}`;
        assert(writer.upsertResource(ResourceId("simulation.gltf"), cast(const(ubyte)[]) sceneSource,
            ResourceMetadata.init, error), error);

        enum scriptSource = `
            let result;
            let initializedSave;
            function initialize() {
                if (!Number(bluelava.session_has_authority())) throw new Error("Server lacks authority");
                initializedSave = bluelava.session_active_save();
                result = bluelava.math_array("multiply", [2, 3, 4], [1, 5, 6]);
                if (result.join(",") !== "2,15,24") throw new Error("Unexpected Math result");
            }
            function update() {
                const domain = bluelava.domain_find("world");
                if (Number(bluelava.domain_count()) !== 1 || Number(bluelava.entity_count(domain)) !== 1) {
                    throw new Error("Expected exactly one authoritative simulation entity");
                }
                if (bluelava.session_active_save() !== initializedSave) {
                    throw new Error("Script initialized before the checkpoint was restored");
                }
                bluelava.scene_set_light_color(domain, 1, 1, 0.5, 0.25);
                const body = bluelava.physics_body_state(domain, 1);
                if (body[9] < 0 && body[2] < 2) {
                    bluelava.persistence_set_integer("campaign", "simulation-result", result[0] + result[1] + result[2]);
                }
            }
        `;
        ScriptDefinition script;
        script.identifier = "simulation";
        script.language = "javascript";
        script.resource = "game://simulation.js";
        script.entryPoints.initialize = "initialize";
        script.entryPoints.update = "update";
        script.requiredSurfaces = [ScriptApiSurface.compute, ScriptApiSurface.domain, ScriptApiSurface.entity,
            ScriptApiSurface.persistence, ScriptApiSurface.physics, ScriptApiSurface.scene, ScriptApiSurface.session];
        assert(writer.upsertScriptDefinition(script, error), error);
        assert(writer.upsertResource(ResourceId("simulation.js"), cast(const(ubyte)[]) scriptSource,
            ResourceMetadata.init, error), error);
        assert(validateGameManifest(manifest) == ManifestStatus.success,
            validateGameManifest(manifest).to!string);
        assert(writer.upsertManifest(manifest, error), error);
        ConfigurationLayer defaults;
        defaults.sourceIdentifier = "game-settings";
        defaults.scopeLevel = ConfigurationScope.gameDeveloper;
        defaults.entries = [ConfigurationEntry(persistenceShutdownSaveSetting, propBool(false))];
        defaults.entries ~= ConfigurationEntry("scripting.language.javascript", propBool(true));
        foreach (surface; ["compute", "domain", "entity", "persistence", "physics", "scene", "session"])
        {
            defaults.entries ~= ConfigurationEntry("scripting.api." ~ surface, propBool(true));
        }
        assert(writer.upsertConfiguration(defaults, error), error);
        assert(writer.closeChecked(error), error);
    }

    {
        auto writer = WardrobeResourceProvider.open(deploymentPath, WARDROBE_READ_WRITE, error);
        assert(writer !is null, error);
        scope (exit) writer.destroy();
        ConfigurationLayer layer;
        layer.sourceIdentifier = "production";
        layer.scopeLevel = ConfigurationScope.deployment;
        layer.entries = [ConfigurationEntry(persistenceShutdownSaveSetting, propBool(true))];
        assert(writer.upsertConfiguration(layer, error), error);
        assert(writer.closeChecked(error), error);
    }

    string[] command = [runfilePath("server/bluelava-server" ~ executableSuffix), "--game", gamePath, "--tick-rate", "250",
        "--frames", "3", "--deployment-config", deploymentPath, "--save-store", "saves=" ~ savePath];
    auto initial = execute(command);
    assert(initial.status == 0, initial.output);
    auto restored = execute(command ~ ["--load-save", "campaign=shutdown"]);
    assert(restored.status == 0, restored.output);
    auto continued = execute(command ~ ["--continue-game"]);
    assert(continued.status == 0, continued.output);
    string[] optionalProviders;
    version (BlueLavaServerOffscreen)
        optionalProviders ~= ["--capability", "bluelava.scene.presentation", "--capability", "bluelava.shader"];
    version (BlueLavaServerAudio)
        optionalProviders ~= ["--capability", "bluelava.audio"];
    version (BlueLavaServerVideo)
    {
        optionalProviders ~= ["--capability", "bluelava.video"];
        version (BlueLavaServerOffscreen)
            optionalProviders ~= ["--capability", "bluelava.video.presentation", "--capability",
                "bluelava.video.recording"];
    }
    if (optionalProviders.length != 0)
    {
        auto extended = execute(command ~ ["--continue-game"] ~ optionalProviders);
        assert(extended.status == 0, extended.output);
    }

    auto missingWindow = execute(command ~ ["--capability", "bluelava.window"]);
    assert(missingWindow.status == 1 && missingWindow.output.indexOf("bluelava.window") >= 0,
        missingWindow.output);
    version (BlueLavaWebTransport)
    {
        auto registeredNetwork = execute(command ~ ["--capability", "bluelava.network"]);
        assert(registeredNetwork.status == 0, registeredNetwork.output);
    }
    else
    {
        auto missingNetwork = execute(command ~ ["--capability", "bluelava.network"]);
        assert(missingNetwork.status == 1 && missingNetwork.output.indexOf("bluelava.network") >= 0,
            missingNetwork.output);
    }
    auto invalidScope = execute(command ~ ["--deployment-config", gamePath]);
    assert(invalidScope.status == 1 && invalidScope.output.indexOf("may not supply") >= 0,
        invalidScope.output);
    auto missingSave = execute(command ~ ["--load-save", "campaign=missing"]);
    assert(missingSave.status == 1 && missingSave.output.indexOf("unable to restore save") >= 0,
        missingSave.output);

    GameDatabase game;
    assert(openGameDatabase(gamePath, null, game, error), error);
    auto inspection = EngineContext.create();
    assert(inspection !is null);
    scope (exit) inspection.destroy();
    inspection.modules().setExecutionEnvironment(ModuleExecutionEnvironment.server);
    assert(adoptGameDatabase(inspection, game, error), error);
    assert(inspection.modules().registerDescriptor(sulfurSceneModuleDescriptor(inspection)) ==
        ModuleRegistrationStatus.success);
    assert(inspection.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(inspection)) ==
        ModuleRegistrationStatus.success);
    assert(inspection.modules().activateCapabilities(["bluelava.scene", "bluelava.physics"]) ==
        ModuleActivationStatus.success);
    assert(inspection.applyManifest(game.manifest, false, false) == ManifestStatus.success);
    WardrobePersistenceStorageProvider store;
    assert(openPersistenceDatabase(savePath, PersistenceAccessMode.readOnly, "saves", store, error), error);
    assert(inspection.persistence().registerStorageProvider("saves", store,
        PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);
    auto result = inspection.persistence().restoreScope("campaign", "shutdown");
    assert(result.ok(), result.error);
    Domain domain;
    assert(!inspection.domains().lookup("menu", domain));
    assert(inspection.domains().lookup("world", domain));
    assert(domain.entities().count() == 1);
    assert(domain.elapsedSimulationNanoseconds() > 0);
    PropertyValue computed;
    assert(inspection.persistence().getGameData("campaign", "simulation-result", computed));
    assert(computed.kind == PropertyValueKind.signedInteger && computed.signedValue == 41);
}

// Version 3 of a game opens a save that version 1 wrote with the released Blue Lava 0.26.1231 and plays on.
// Its script checks the migrated state and saves `morning`; fixtures/save_upgrade has both versions.
version (BlueLavaWebTransportLoopback) {} else unittest
{
    import bluelava.core.persistence;
    import bluelava.wardrobe.game_database : openPersistenceDatabase;
    import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
    import std.file : readText;
    import std.string : replace;

    string work = buildPath(tempDir(), "bluelava-save-upgrade-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(work);
    string fixtures = runfilePath("tests/integration/fixtures/save_upgrade");
    string player = runfilePath("player/bluelava-player-headless" ~ executableSuffix);
    string error;

    string cook(string source, string name, string removed = null)
    {
        string project = buildPath(work, name);
        copyTree(buildPath(fixtures, source), project);
        if (removed.length != 0)
        {
            string manifest = buildPath(project, "project", "game", "manifest.json");
            string text = readText(manifest);
            auto begin = text.indexOf(removed);
            auto end = text.indexOf(`"from": 2`);
            assert(begin >= 0 && end > begin);
            write(manifest, text[0 .. begin] ~ text[end .. $]);
        }
        auto report = new ContentCooker().cookProject(project);
        assert(report.ok, report.to!string);
        string bundle = buildPath(work, name ~ "-bundle");
        assert(ContentCooker.assembleBundle(report, bundle, error), error);
        return buildPath(bundle, "content");
    }
    string copySaves(string name)
    {
        string saves = buildPath(work, name);
        copyTree(buildPath(fixtures, "release", "save"), saves);
        // Wardrobe leaves this file beside every save on Windows and needs it for reading. The save comes from Linux.
        version (Windows)
        {
            write(buildPath(saves, ".wardrobe-shared.lock"), "");
        }
        return saves;
    }
    auto play(string content, string saves, string[] start...)
    {
        return execute([player, "--content-root", content, "--save-store", "saves=" ~ saves, "--frames", "3"] ~
            start);
    }
    PersistenceSnapshot stored(string saves, string save)
    {
        WardrobePersistenceStorageProvider store;
        assert(openPersistenceDatabase(saves, PersistenceAccessMode.readOnly, "saves", store, error), error);
        scope (exit) store.destroy();
        PersistenceSnapshot snapshot;
        assert(store.readSnapshot("campaign", "", save, snapshot, error) == PersistenceStatus.success, error);
        return snapshot;
    }
    long money(const PersistenceSnapshot snapshot, string key)
    {
        foreach (ref entry; snapshot.entries)
        {
            if (entry.recordKey == "data:" ~ key)
            {
                return entry.payload.signedValue;
            }
        }
        assert(false, key);
    }

    string current = cook("current", "current");
    foreach (i, start; [["--continue-game"], ["--load-save", "campaign=evening"]])
    {
        string saves = copySaves("saves-" ~ i.to!string);
        string original = stored(saves, "evening").to!string;
        auto upgraded = play(current, saves, start);
        assert(upgraded.status == 0, upgraded.output);

        auto evening = stored(saves, "evening");
        assert(evening.to!string == original);
        assert(evening.metadata.saveVersion == 1 && money(evening, "coins") == 120);
        auto morning = stored(saves, "morning");
        assert(morning.metadata.saveVersion == 3 && money(morning, "money") == 125);

        // The new save continues as well.
        auto continued = play(current, saves, i == 0 ? start : ["--load-save", "campaign=morning"]);
        assert(continued.status == 0, continued.output);
        assert(money(stored(saves, "morning"), "money") == 130);

        if (i == 0)
        {
            // Version 1 of the game refuses the save of version 3 and leaves it alone.
            string newer = stored(saves, "morning").to!string;
            auto refused = play(cook("release", "release"), saves, "--load-save", "campaign=morning");
            assert(refused.status != 0);
            assert(refused.output.indexOf("newer version of the game") >= 0, refused.output);
            assert(stored(saves, "morning").to!string == newer);
        }
    }

    // So does the dedicated server, whose real-time steps need more frames.
    string served = copySaves("saves-server");
    auto server = execute([runfilePath("server/bluelava-server" ~ executableSuffix), "--content-root", current,
        "--save-store", "saves=" ~ served, "--load-save", "campaign=evening", "--tick-rate", "250", "--frames", "60"]);
    assert(server.status == 0, server.output);
    assert(money(stored(served, "morning"), "money") == 125);

    // Without the first step there is no way to version 3. The Player names the gap and keeps the save.
    string saves = copySaves("saves-gap");
    string original = stored(saves, "evening").to!string;
    auto gap = play(cook("current", "gap", `"from": 1`), saves, "--load-save", "campaign=evening");
    assert(gap.status != 0);
    assert(gap.output.indexOf("migration from save version 1 to 2 is missing") >= 0, gap.output);
    assert(stored(saves, "evening").to!string == original);
}

version (BlueLavaWebTransportLoopback)
unittest
{
    import bluelava.core.context;
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.wardrobe : WARDROBE_READ_WRITE;
    import std.conv : to;
    import std.file : readText;
    import std.process : Pid, spawnProcess, wait;
    import std.socket : InternetAddress, UdpSocket;
    import std.stdio : File;

    string work = buildPath(tempDir(), "bluelava-webtransport-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);
    string gamePath = buildPath(work, "game");
    string certificate = buildPath(work, "server.pem");
    string key = buildPath(work, "server.key");
    auto tls = execute(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
        "-noenc", "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
        "-keyout", key, "-out", certificate]);
    assert(tls.status == 0, tls.output);

    string error;
    {
        auto writer = WardrobeResourceProvider.open(gamePath, WARDROBE_READ_WRITE, error);
        assert(writer !is null, error);
        scope (exit) writer.destroy();
        GameManifest manifest;
        manifest.identifier = "webtransport";
        manifest.title = "WebTransport Loopback";
        manifest.gameVersion = ModuleVersion(1, 0, 0);
        manifest.supportedEnvironments = [ModuleExecutionEnvironment.server, ModuleExecutionEnvironment.headless];
        manifest.requiredCapabilities = ["bluelava.network"];
        manifest.scripts = ["@script:exchange"];
        assert(writer.upsertManifest(manifest, error), error);

        ConfigurationLayer settings;
        settings.scopeLevel = ConfigurationScope.gameDeveloper;
        settings.sourceIdentifier = "network-test";
        foreach (setting; ["scripting.language.javascript", "scripting.api.network", "scripting.api.event",
            "scripting.api.session"])
        {
            settings.entries ~= ConfigurationEntry(setting, propBool(true));
        }
        assert(writer.upsertConfiguration(settings, error), error);

        ScriptDefinition definition;
        definition.identifier = "exchange";
        definition.language = "javascript";
        definition.resource = "game://exchange.js";
        definition.entryPoints.initialize = "initialize";
        definition.entryPoints.update = "update";
        definition.entryPoints.destroy = "destroy";
        definition.requiredSurfaces = [ScriptApiSurface.network, ScriptApiSurface.event, ScriptApiSurface.session];
        assert(writer.upsertScriptDefinition(definition, error), error);
        enum source = `
            const net = bluelava;
            const open = 1, closed = 3, failed = 4, writable = 5;
            const payload = new Uint8Array(40000);
            payload.fill(255);
            payload[0] = 0;
            const ping = new Uint8Array([0, 255, 17]).buffer;
            const pong = new Uint8Array([17, 255, 0]).buffer;
            let listener, session, stream, sent = 0;
            let receivedStream = false, streamEOF = false, sentDatagram = false, receivedDatagram = false;
            let writableEvent = false, closing = false, complete = false;
            let completedPeers = 0;
            const peers = new Map();

            function initialize() {
                listener = net.network_listener();
                net.event_on("network_event", event => {
                    if (event.kind === writable && event.stream === stream) writableEvent = true;
                });
                if (!listener) session = net.network_connect();
            }

            function server() {
                for (let accepted; (accepted = net.network_accept(listener)) !== 0;) {
                    peers.set(accepted, {stream: 0, received: 0, reply: null, replied: false});
                }
                for (const [handle, peer] of peers) {
                    const state = net.network_session_state(handle);
                    if (state === closed) {
                        if (!peer.replied || !peer.reply || net.network_session_close_code(handle) !== 19) {
                            throw new Error("Missing data or close code from peer");
                        }
                        net.network_session_release(handle);
                        peers.delete(handle);
                        completedPeers++;
                        continue;
                    }
                    if (state !== open) throw new Error("A peer failed");
                    if (!peer.stream) peer.stream = net.network_stream_accept(handle);
                    if (peer.stream && !peer.replied) {
                        let chunk;
                        while ((chunk = net.network_stream_read(peer.stream, 4096)) !== null) {
                            if (!chunk.byteLength) {
                                if (peer.received !== payload.length) throw new Error("Stream length mismatch");
                                if (net.network_stream_write(peer.stream, pong) !== pong.byteLength) {
                                    throw new Error("Unable to send stream reply");
                                }
                                net.network_stream_finish(peer.stream);
                                peer.replied = true;
                                break;
                            }
                            for (const byte of new Uint8Array(chunk)) {
                                if (byte !== payload[peer.received++]) throw new Error("Stream payload mismatch");
                            }
                        }
                    }
                    if (!peer.reply) {
                        const datagram = net.network_datagram_receive(handle);
                        if (datagram !== null) {
                            if (new Uint8Array(datagram).join(",") !== "0,255,17") {
                                throw new Error("Datagram payload mismatch");
                            }
                            peer.reply = pong;
                        }
                    }
                    if (peer.reply && !peer.sentDatagram) {
                        peer.sentDatagram = net.network_datagram_send(handle, peer.reply, 1000) === 1;
                    }
                }
                if (completedPeers === 2) {
                    complete = true;
                    net.session_exit(0);
                }
            }

            function client() {
                const state = net.network_session_state(session);
                if (state === failed && !closing) throw new Error("WebTransport handshake failed");
                if (closing) {
                    if (state === closed) {
                        net.network_session_release(session);
                        complete = true;
                        net.session_exit(0);
                    }
                    return;
                }
                if (state !== open) return;
                if (!stream) {
                    stream = net.network_stream_open(session, 0);
                    if (!stream) return;
                    sent = net.network_stream_write(stream, payload.buffer);
                    if (sent <= 0 || sent >= payload.length ||
                        net.network_stream_write(stream, payload.buffer.slice(sent)) !== 0) {
                        throw new Error("Expected a partial write followed by backpressure");
                    }
                } else if (sent < payload.length) {
                    sent += net.network_stream_write(stream, payload.buffer.slice(sent));
                    if (sent === payload.length) net.network_stream_finish(stream);
                }
                if (!sentDatagram && net.network_datagram_max_payload(session) >= ping.byteLength) {
                    sentDatagram = net.network_datagram_send(session, ping, 1000) === 1;
                }
                if (!streamEOF) {
                    const reply = net.network_stream_read(stream, 4);
                    if (reply !== null) {
                        if (reply.byteLength) {
                            if (new Uint8Array(reply).join(",") !== "17,255,0") throw new Error("Wrong stream reply");
                            receivedStream = true;
                        } else {
                            streamEOF = true;
                            net.network_stream_release(stream);
                        }
                    }
                }
                if (!receivedDatagram) {
                    const reply = net.network_datagram_receive(session);
                    if (reply !== null) {
                        if (new Uint8Array(reply).join(",") !== "17,255,0") throw new Error("Wrong datagram reply");
                        receivedDatagram = true;
                    }
                }
                if (receivedStream && streamEOF && receivedDatagram && writableEvent) {
                    net.network_session_close(session, 19, "exchange complete");
                    closing = true;
                }
            }

            function update() { if (listener) server(); else client(); }
            function destroy() { if (!complete) throw new Error("Incomplete WebTransport exchange"); }
        `;
        assert(writer.upsertResource(ResourceId("exchange.js"), cast(const(ubyte)[]) source,
            ResourceMetadata.init, error), error);
        assert(writer.closeChecked(error), error);
    }

    auto reservation = new UdpSocket;
    reservation.bind(new InternetAddress("127.0.0.1", 0));
    auto port = (cast(InternetAddress) reservation.localAddress).port.to!string;
    reservation.close();

    string[] logs = [buildPath(work, "server.log"), buildPath(work, "player-1.log"),
        buildPath(work, "player-2.log"), buildPath(work, "untrusted.log")];
    string[] serverCommand = [runfilePath("server/bluelava-server" ~ executableSuffix), "--game", gamePath, "--network-listen", "127.0.0.1:" ~ port,
        "--network-certificate", certificate, "--network-private-key", key, "--frames", "1500"];
    string[] playerCommand = [runfilePath("player/bluelava-player-headless" ~ executableSuffix), "--game", gamePath, "--network-connect",
        "localhost:" ~ port, "--frames", "1500"];
    string[][] commands = [serverCommand, playerCommand ~ ["--network-ca", certificate],
        playerCommand ~ ["--network-ca", certificate], playerCommand];
    Pid[] processes;
    foreach (index, command; commands)
    {
        File log = File(logs[index], "w");
        processes ~= spawnProcess(command, File("/dev/null", "r"), log, log);
    }
    int[] results;
    foreach (process; processes)
    {
        results ~= wait(process);
    }
    foreach (index, result; results[0 .. 3])
    {
        assert(result == 0, logs[index] ~ ":\n" ~ readText(logs[index]));
    }
    assert(results[3] == 1 && readText(logs[3]).indexOf("WebTransport handshake failed") >= 0, readText(logs[3]));
}
