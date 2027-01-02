// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.cooking_test;

import bluelava.cooking;
import bluelava.cooking.packaging : writeZip;
import bluelava.core.content_package;
import bluelava.core.content_verification : ContentVerificationStatus;
import bluelava.core.context : EngineContext, ModuleActivationStatus, ModuleRegistrationStatus;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.persistence;
import bluelava.core.resource : ResourceId, ResourceProvider;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
import bluelava.core.scripting_runtime : GameplayScripting;
import bluelava.core.trust : ContentOrigin, ExecutableKind, ExecutionAuthorization, ExecutionTrustPolicy, TrustTier;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import bluelava.modules.cutscene.api;
import bluelava.modules.cutscene.controller : cutsceneModuleDescriptor;
import bluelava.modules.input.api;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.api;
import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS;
import bluelava.wardrobe;
import std.algorithm.searching : canFind;
import std.bitmanip : bigEndianToNative;
import std.conv : to;
import std.file : copy, exists, isDir, isFile, mkdirRecurse, read, readText, remove, rmdirRecurse,
    tempDir, thisExePath, write;
import std.json : JSONValue, parseJSON;
import std.path : absolutePath, buildPath, dirName;
import std.process : environment, execute;
import std.string : indexOf, lineSplitter, replace, strip;
import std.uuid : randomUUID;

/// Resolves a Bazel runfile on Linux trees and Windows manifests.
private string runfilePath(string relative)
{
    if (exists(relative) && isFile(relative))
    {
        return absolutePath(relative);
    }
    string[] manifests;
    string envManifest = environment.get("RUNFILES_MANIFEST_FILE", "");
    if (envManifest.length != 0)
    {
        manifests ~= envManifest;
    }
    try
    {
        string exe = thisExePath();
        manifests ~= exe ~ ".runfiles_manifest";
        manifests ~= buildPath(exe ~ ".runfiles", "MANIFEST");
    }
    catch (Exception)
    {
    }
    foreach (manifest; manifests)
    {
        try
        {
            if (!exists(manifest) || !isFile(manifest))
            {
                continue;
            }
            foreach (line; readText(manifest).lineSplitter)
            {
                ptrdiff_t separator = line.indexOf(' ');
                if (separator <= 0)
                {
                    continue;
                }
                string key = line[0 .. separator].replace("\\", "/");
                string target = line[separator + 1 .. $].strip;
                if ((key == relative || key == "_main/" ~ relative) && exists(target) && isFile(target))
                {
                    return absolutePath(target);
                }
            }
        }
        catch (Exception)
        {
        }
    }
    return relative;
}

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

// One cooker, as live reload uses, sees every edit but does not read files whose size and times are unchanged.
unittest
{
    import core.time : hours;
    import std.datetime : Clock, SysTime;
    import std.file : setTimes;

    string root = buildPath(tempDir(), "bluelava-unchanged-" ~ randomUUID().toString());
    string game = buildPath(root, "project", "game");
    string asset = buildPath(game, "asset", "tide.txt");
    mkdirRecurse(buildPath(game, "asset"));
    scope (exit) rmdirRecurse(root);
    write(buildPath(root, "project.json"), `{"projectIdentifier":"reef"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"reef","title":"Reef","version":"1.0.0",` ~
        `"license":"MIT","engineCompatibility":{"minimum":"0.1.0"},"supportedEnvironments":["headless"]}`);

    auto cooker = new ContentCooker();
    string database;
    size_t cooked()
    {
        CookReport report = cooker.cookProject(root);
        assert(report.ok && report.packages.length == 1, report.diagnostics.to!string);
        database = report.packages[0].databasePath;
        return report.packages[0].cookedCount;
    }

    SysTime old = Clock.currTime - 1.hours;
    write(asset, "high");
    setTimes(asset, old, old);
    assert(cooked() == 1 && cooked() == 0);

    // The same size with a new time, then two writes in quick succession that share a time.
    write(asset, "ebbs");
    assert(cooked() == 1 && cooked() == 0);
    SysTime recent = Clock.currTime;
    write(asset, "rise");
    setTimes(asset, recent, recent);
    assert(cooked() == 1);
    write(asset, "fall");
    setTimes(asset, recent, recent);
    assert(cooked() == 1);

    // A new size with an old time.
    write(asset, "slack water");
    setTimes(asset, old, old);
    assert(cooked() == 1 && cooked() == 0);

    // The saved audio mix reaches the package like any other file of the game.
    mkdirRecurse(buildPath(game, "audio"));
    write(buildPath(game, "audio", "mix.json"), `{"formatVersion":1,"master":0.5}`);
    rmdirRecurse(buildPath(root, "build"));
    assert(cooked() == 2);
    {
        string error;
        auto reader = WardrobeResourceProvider.open(database, WARDROBE_READ_ONLY, error);
        assert(reader !is null, error);
        scope (exit) reader.destroy();
        assert(cast(const(char)[]) reader.retrieve(ResourceId("@audio:mix.json")).bytes ==
            `{"formatVersion":1,"master":0.5}`);
    }
    version (Windows)
    {
        // Linux also records when a file's times were set, so only Windows can hide this edit.
        write(asset, "SLACK WATER");
        setTimes(asset, old, old);
        assert(cooked() == 0);
        assert(new ContentCooker().cookProject(root).packages[0].cookedCount == 1);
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
    mkdirRecurse(buildPath(gameDir, "input"));
    mkdirRecurse(buildPath(gameDir, "ui"));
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
        "persistUserPreferences": true,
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
    write(buildPath(gameDir, "input", "controls.json"), `{
        "identifier": "controls",
        "contexts": [
            {
                "identifier": "gameplay",
                "displayName": "Gameplay",
                "priority": 10,
                "activeByDefault": true
            }
        ],
        "actions": [
            {
                "identifier": "jump",
                "displayName": "Jump",
                "valueKind": "digital",
                "contextIdentifier": "gameplay"
            },
            {
                "identifier": "move",
                "displayName": "Move",
                "valueKind": "vector2",
                "contextIdentifier": "gameplay"
            }
        ],
        "bindings": [
            {
                "identifier": "jump_space",
                "action": "jump",
                "context": "gameplay",
                "kind": "control",
                "primary": { "deviceClass": "keyboard", "controlKind": "key", "control": "key.space" }
            },
            {
                "identifier": "move_wasd",
                "action": "move",
                "context": "gameplay",
                "kind": "composite2D",
                "up": "key.w",
                "down": "key.s",
                "left": "key.a",
                "right": "key.d"
            }
        ]
    }`);
    write(buildPath(gameDir, "ui", "hud.json"), `{
        "identifier": "hud",
        "displayName": "Main HUD",
        "theme": "dark",
        "domainIdentifier": "world",
        "stackingOrder": -5,
        "scaling": { "referenceWidth": 1280, "referenceHeight": 720, "mode": "height" },
        "ambientSounds": [{ "resource": "content://@audio:whale-call.wav", "minIntervalSeconds": 5, "maxIntervalSeconds": 15 }],
        "root": {
            "kind": "column",
            "identifier": "hud_root",
            "paneHorizontal": "center",
            "paneVertical": "end",
            "gap": 8,
            "padding": 12,
            "children": [
                { "kind": "label", "identifier": "status_label", "text": "Frontier Ready",
                  "icon": "content://@asset:badge.png", "iconWidth": 64, "iconHeight": 32,
                  "style": { "states": [ { "state": "normal", "font": "content://@font:title.ttf",
                    "fontSize": 48, "text": "#ffffff80",
                    "textShadow": { "color": "#00000060", "offsetX": 2, "offsetY": 3, "blur": 4 } } ] } },
                { "kind": "button", "identifier": "jump_btn", "text": "Jump", "defaultAction": true, "stackingOrder": 3,
                  "minWidth": 40, "minHeight": 20, "maxWidth": 400, "maxHeight": 60,
                  "motion": { "startX": -30, "startY": 5, "endX": 40, "endY": -20,
                              "duration": 1.5, "repeat": "pingPong" },
                  "style": { "variant": "suggested", "states": [
                    { "background": "#00726c", "border": "#70fff0" },
                    { "state": "hovered", "border": "#ff000080" },
                    { "state": "focus", "focus": "#ffdb55" },
                    { "state": "pressed", "background": "#083860" },
                    { "state": "disabled", "text": "#b0c6cb" }
                  ] },
                  "skins": [
                    { "resource": "content://@asset:button.svg", "appearance": "hovered",
                      "layer": "focus", "selected": true, "elementId": "highlight",
                      "sizing": "nineSlice", "nineSlice": { "left": 6, "top": 4 } }
                  ] },
                { "kind": "slider", "identifier": "volume_slider", "minimum": 0, "maximum": 100, "value": 75,
                  "slider": { "trackThickness": 14, "handleWidth": 32, "handleHeight": 30 } },
                { "kind": "checkbox", "identifier": "fullscreen_box", "text": "Fullscreen",
                  "checkbox": { "indicatorWidth": 32, "indicatorHeight": 30, "indicatorGap": 12 } },
                { "kind": "dropdown", "identifier": "size_list",
                  "skins": [ { "resource": "content://@asset:list.svg", "layer": "popup",
                    "sizing": "nineSlice", "nineSlice": { "left": 10, "top": 10, "right": 10, "bottom": 10 } } ],
                  "dropdown": { "items": [ { "id": 1, "label": "Small" } ],
                    "itemStyle": { "states": [
                      { "state": "normal", "text": "#fff4d6", "fontSize": 20, "paddingX": 14, "paddingY": 6 },
                      { "state": "hovered", "background": "#986634" } ] } } },
                { "kind": "label", "identifier": "panel", "text": "Panel",
                  "style": { "variant": "standard", "states": [
                    { "background": "#191970", "paddingX": 8, "paddingY": 2 }
                  ] } }
            ]
        },
        "actions": [
            { "controlIdentifier": "jump_btn", "actionIdentifier": "jump", "triggerEvent": "activated", "scalarValue": 1.0 },
            { "control": "jump_btn", "kind": "showScreen", "screen": "content://@ui:menu" },
            { "control": "jump_btn", "kind": "quit" }
        ]
    }`);
    write(buildPath(gameDir, "ui", "badge.txt"), "non-json-ui-asset");
    write(buildPath(gameDir, "cutscene", "intro.json"), `{
        "identifier": "intro",
        "skip": "afterPosition",
        "skipAfterNanoseconds": 500000000,
        "seekable": true,
        "fullWindow": true,
        "stackingOrder": 120,
        "videoPlacement": { "fit": "contain", "horizontalAlignment": 0.5, "verticalAlignment": 0.5, "opacity": 1.0 },
        "segments": [
            {
                "identifier": "opening",
                "durationNanoseconds": 2000000000,
                "skippable": true,
                "cues": [
                    {
                        "identifier": "cap_welcome",
                        "kind": "caption",
                        "startNanoseconds": 0,
                        "durationNanoseconds": 1500000000,
                        "captions": [
                            { "language": "en", "speaker": "Narrator", "text": "Welcome to Frontier." }
                        ]
                    }
                ]
            }
        ],
        "completion": [
            { "identifier": "sig_done", "kind": "signal", "target": "intro.finished" }
        ]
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
        function show_count() { return arguments.length === 0 && bluelava.package_count() >= 3; }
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
        "handlers": ["show_count"],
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

    // Legacy state used the raw source hash. Upgrade the cached definition once, without a clean build.
    {
        import std.json : JSONValue, parseJSON;
        import std.file : readText;
        import bluelava.cooking.cooker : sha256HexString;

        string statePath = buildPath(projRoot, "build", ".cook-state", "frontier.json");
        auto state = parseJSON(readText(statePath));
        auto source = cast(const(ubyte)[]) read(buildPath(gameDir, "ui", "hud.json"));
        state["fileHashes"]["ui/hud.json"] = JSONValue(sha256HexString(source));
        write(statePath, state.toString());
        auto upgrade = cooker.cookProject(projRoot, cookOpts);
        assert(upgrade.ok);
        foreach (ref pkg; upgrade.packages)
            assert(pkg.cookedCount == (pkg.packageIdentifier == "frontier" ? 1 : 0));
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

    // 4. Cooking failure recovery -> malformed JSON and invalid typed Input/UI/Cutscene
    //    definitions fail cook while prior cooked DB remains 100% intact!
    write(buildPath(gameDir, "prefab", "broken.json"), `{ "identifier": "broken", NOT_JSON `);
    CookReport broken = cooker.cookProject(projRoot, cookOpts);
    assert(!broken.ok);
    assert(exists(buildPath(projRoot, "build", "content", "game", "resources", ".catalog.drw")));
    remove(buildPath(gameDir, "prefab", "broken.json"));

    write(buildPath(gameDir, "input", "bad_input.json"), `{
        "identifier": "bad_input",
        "bindings": [{ "identifier": "missing_action", "kind": "control", "primary": "key.a" }]
    }`);
    CookReport badInput = cooker.cookProject(projRoot, cookOpts);
    assert(!badInput.ok);
    remove(buildPath(gameDir, "input", "bad_input.json"));

    write(buildPath(gameDir, "ui", "bad_ui.json"), `{
        "identifier": "bad_ui",
        "root": { "kind": "slider", "identifier": "s", "minimum": 100, "maximum": 10, "value": 50 }
    }`);
    CookReport badUi = cooker.cookProject(projRoot, cookOpts);
    assert(!badUi.ok);
    write(buildPath(gameDir, "ui", "bad_ui.json"), `{
        "identifier": "bad_ui",
        "root": {
            "kind": "textField",
            "identifier": "api-key",
            "textField": { "password": true, "multiline": true }
        }
    }`);
    CookReport multilinePassword = cooker.cookProject(projRoot, cookOpts);
    assert(!multilinePassword.ok);
    assert(multilinePassword.diagnostics.canFind!(d => d.message.canFind("a password text field cannot be multiline")));
    foreach (invalid; [
        [`"stackingOrder": 10001, "root": { "kind": "column" }`, "Field 'stackingOrder' must be from -10000 to 10000"],
        [`"root": { "kind": "column", "stackingOrder": 1.5 }`, "Field 'stackingOrder' must be an integer"],
        [`"stackingOrder": 1, "root": { "kind": "column", "stackingOrder": 2 }`,
            "Set 'stackingOrder' on the UI definition or on its root control, not both"],
    ])
    {
        write(buildPath(gameDir, "ui", "bad_ui.json"), `{ "identifier": "bad_ui", ` ~ invalid[0] ~ ` }`);
        CookReport badOrder = cooker.cookProject(projRoot, cookOpts);
        assert(!badOrder.ok);
        assert(badOrder.diagnostics.canFind!(d => d.message.canFind(invalid[1])));
    }
    remove(buildPath(gameDir, "ui", "bad_ui.json"));

    write(buildPath(gameDir, "cutscene", "bad_cutscene.json"), `{
        "identifier": "bad_cutscene",
        "segments": []
    }`);
    CookReport badCutscene = cooker.cookProject(projRoot, cookOpts);
    assert(!badCutscene.ok);
    remove(buildPath(gameDir, "cutscene", "bad_cutscene.json"));

    // Verify previously valid cooked typed Input, UI, and Cutscene definitions survived all failed cooks!
    {
        string readErr;
        auto reader = WardrobeResourceProvider.open(
            buildPath(projRoot, "build", "content", "game", "resources"), WARDROBE_READ_ONLY, readErr);
        assert(reader !is null, readErr);
        scope (exit) reader.destroy();

        GameManifest cookedManifest;
        assert(reader.readManifest("frontier", cookedManifest, readErr), readErr);
        assert(cookedManifest.persistUserPreferences);

        InputDefinitionDocument cookedInput;
        assert(reader.loadInputDefinition("controls", cookedInput, readErr), readErr);
        assert(cookedInput.identifier == "controls");
        assert(cookedInput.contexts.length == 1 && cookedInput.contexts[0].identifier == "gameplay");
        assert(cookedInput.actions.length == 2 && cookedInput.bindings.length == 2);
        assert(cookedInput.bindings[1].kind == InputBindingKind.composite2D);
        assert(cookedInput.bindings[1].up.control == "key.w");

        UiDefinition cookedUi;
        assert(reader.loadUiDefinition("hud", cookedUi, readErr), readErr);
        assert(cookedUi.identifier == "hud" && cookedUi.theme == "dark");
        assert(cookedUi.root.kind == UiControlKind.column && cookedUi.root.children.length == 6);
        assert(cookedUi.scaling.enabled && cookedUi.scaling.referenceWidth == 1280 &&
            cookedUi.scaling.referenceHeight == 720 && cookedUi.scaling.mode == UiScaleMode.height);
        assert(cookedUi.ambientSounds.length == 1 &&
            cookedUi.ambientSounds[0].resource == "content://@audio:whale-call.wav" &&
            cookedUi.ambientSounds[0].minIntervalSeconds == 5 &&
            cookedUi.ambientSounds[0].maxIntervalSeconds == 15);
        assert(cookedUi.root.paneHorizontal == UiAlignment.center && cookedUi.root.paneVertical == UiAlignment.end);
        assert(cookedUi.root.padding == 12 && cookedUi.root.gap == 8);
        assert(cookedUi.root.children[0].text == "Frontier Ready");
        assert(cookedUi.root.hasStackingOrder && cookedUi.root.stackingOrder == -5);
        assert(cookedUi.root.children[1].hasStackingOrder && cookedUi.root.children[1].stackingOrder == 3);
        assert(cookedUi.root.children[1].minWidth == 40 && cookedUi.root.children[1].minHeight == 20 &&
            cookedUi.root.children[1].maxWidth == 400 && cookedUi.root.children[1].maxHeight == 60);
        assert(!cookedUi.root.children[0].hasStackingOrder);
        auto labelStyle = cookedUi.root.children[0];
        assert(labelStyle.hasStyle && labelStyle.style.states.length == 1);
        assert(labelStyle.style.states[0].fields ==
            (UiStyleField.font | UiStyleField.fontSize | UiStyleField.text | UiStyleField.textShadow));
        assert(labelStyle.style.variant == UiStyleVariant.flat);
        auto panel = cookedUi.root.children[5].style;
        assert(panel.variant == UiStyleVariant.standard);
        assert(panel.states[0].background == UiColor(25 / 255.0f, 25 / 255.0f, 112 / 255.0f, 1));
        assert(panel.states[0].paddingX == 8 && panel.states[0].paddingY == 2);
        assert(labelStyle.style.states[0].textShadowColor == UiColor(0.0f, 0.0f, 0.0f, 0x60 / 255.0f));
        assert(labelStyle.style.states[0].textShadowOffsetX == 2 && labelStyle.style.states[0].textShadowOffsetY == 3 &&
            labelStyle.style.states[0].textShadowBlur == 4);
        assert(labelStyle.icon == "content://@asset:badge.png" && labelStyle.iconWidth == 64 &&
            labelStyle.iconHeight == 32);
        auto motion = cookedUi.root.children[1].motion;
        assert(motion.enabled && motion.duration == 1.5);
        assert(motion.offset(0) == [-30.0, 5.0]);
        assert(motion.offset(1.5) == [40.0, -20.0]);
        assert(motion.offset(2.25) == [5.0, -7.5]);
        auto buttonStyle = cookedUi.root.children[1].style;
        assert(buttonStyle.variant == UiStyleVariant.suggested && buttonStyle.states.length == 5);
        assert(buttonStyle.states[0].fields == (UiStyleField.background | UiStyleField.border));
        assert(buttonStyle.states[0].border == UiColor(0x70 / 255.0f, 1, 0xf0 / 255.0f, 1));
        assert(buttonStyle.states[1].state == UiVisualState.hovered &&
            buttonStyle.states[1].border == UiColor(1, 0, 0, 0x80 / 255.0f));
        assert(buttonStyle.states[2].state == UiVisualState.focus && buttonStyle.states[2].fields == UiStyleField.focus);
        assert(buttonStyle.states[2].focus == UiColor(1, 0xdb / 255.0f, 0x55 / 255.0f, 1));
        assert(buttonStyle.states[3].state == UiVisualState.pressed && buttonStyle.states[4].state == UiVisualState.disabled);
        auto slider = cookedUi.root.children[2];
        assert(slider.hasSliderGeometry && slider.sliderGeometry.trackThickness == 14 &&
            slider.sliderGeometry.handleWidth == 32 && slider.sliderGeometry.handleHeight == 30);
        auto list = cookedUi.root.children[4];
        assert(list.skins.length == 1 && list.skins[0].layer == UiArtworkLayer.popup &&
            list.skins[0].sizing == UiSkinSizing.nineSlice && list.skins[0].nineSlice.left == 10);
        assert(list.hasDropdownItemStyle && list.dropdownItemStyle.states.length == 2);
        assert(list.dropdownItemStyle.states[0].fields ==
            (UiStyleField.text | UiStyleField.fontSize | UiStyleField.padding));
        assert(list.dropdownItemStyle.states[0].paddingX == 14 && list.dropdownItemStyle.states[0].paddingY == 6);
        assert(list.dropdownItemStyle.states[1].state == UiVisualState.hovered &&
            list.dropdownItemStyle.states[1].fields == UiStyleField.background &&
            list.dropdownItemStyle.states[1].background == UiColor(0x98 / 255.0f, 0x66 / 255.0f, 0x34 / 255.0f, 1.0f));
        auto box = cookedUi.root.children[3];
        assert(box.hasIndicatorGeometry && box.indicatorGeometry.width == 32 && box.indicatorGeometry.height == 30 &&
            box.indicatorGeometry.gap == 12 && box.indicatorGeometry.radius == 4 &&
            box.indicatorGeometry.markWidth == 2);
        assert(labelStyle.style.states[0].font == "content://@font:title.ttf" &&
            labelStyle.style.states[0].fontSize == 48);
        assert(labelStyle.style.states[0].text == UiColor(1.0f, 1.0f, 1.0f, 128 / 255.0f));
        auto skins = cookedUi.root.children[1].skins;
        assert(skins.length == 1 && skins[0].resource == "content://@asset:button.svg");
        assert(skins[0].selected && skins[0].elementId == "highlight");
        assert(skins[0].appearance == UiArtworkAppearance.hovered && skins[0].layer == UiArtworkLayer.focus);
        assert(skins[0].sizing == UiSkinSizing.nineSlice);
        assert(skins[0].nineSlice.left == 6 && skins[0].nineSlice.top == 4 &&
            skins[0].nineSlice.right == 0 && skins[0].nineSlice.bottom == 0);
        assert(cookedUi.actions.length == 3 && cookedUi.actions[0].actionIdentifier == "jump");
        assert(cookedUi.actions[1].kind == UiActionKind.showScreen &&
            cookedUi.actions[1].screen == "content://@ui:menu");
        assert(cookedUi.actions[2].kind == UiActionKind.quit);

        CutsceneDefinition cookedCutscene;
        assert(reader.loadCutsceneDefinition("intro", cookedCutscene, readErr), readErr);
        assert(cookedCutscene.identifier == "intro" && cookedCutscene.seekable);
        assert(cookedCutscene.skip == CutsceneSkip.afterPosition);
        assert(cookedCutscene.segments.length == 1 && cookedCutscene.segments[0].cues.length == 1);
        assert(cookedCutscene.segments[0].cues[0].captions[0].text == "Welcome to Frontier.");
        assert(cookedCutscene.completion.length == 1 && cookedCutscene.completion[0].target == "intro.finished");
    }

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
    assert(gs.callGameHandler("pkg_query", "show_count", gsErr), gsErr);
    assert(!gs.callGameHandler("pkg_query", "on_init", gsErr));
    assert(!gs.callGameHandler("other", "show_count", gsErr));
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

    // Non-JSON UI asset stays a binary resource!
    assert(ctx.resourceCache().acquireBytes("content://@ui:badge.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "non-json-ui-asset");
    h.release();

    // Verify cooked typed Cutscene and Input definitions load directly into runtime capabilities!
    assert(ctx.modules().registerDescriptor(cutsceneModuleDescriptor(ctx)) == ModuleRegistrationStatus.success);
    assert(ctx.modules().registerDescriptor(sulfurInputModuleDescriptor(ctx)) == ModuleRegistrationStatus.success);
    assert(ctx.modules().activateCapabilities([cutsceneCapability, inputCapability]) ==
        ModuleActivationStatus.success);
    auto cutsceneCap = cast(CutsceneCapability) ctx.modules().capabilityProvider(cutsceneCapability);
    assert(cutsceneCap !is null);
    CutsceneDefinition loadedCutscene;
    assert(cutsceneCap.describe("content://@cutscene:intro", loadedCutscene, err) == CutsceneStatus.success, err);
    assert(loadedCutscene.identifier == "intro" && loadedCutscene.segments.length == 1);
    auto inputCap = cast(InputCapability) ctx.modules().capabilityProvider(inputCapability);
    assert(inputCap !is null);
    InputFailure inputFailure;
    assert(inputCap.loadDefinitionResource("content://@input:controls", inputFailure) == InputStatus.success,
        inputFailure.describe());
    assert(inputCap.actions().length == 2 && inputCap.bindings().length == 2);

    // 6. Interactive development live update (`DevelopmentLiveUpdater`)!
    auto devCtx = EngineContext.create();
    scope (exit) devCtx.destroy();
    devCtx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    assert(devCtx.modules().registerDescriptor(cutsceneModuleDescriptor(devCtx)) == ModuleRegistrationStatus.success);
    assert(devCtx.modules().registerDescriptor(sulfurInputModuleDescriptor(devCtx)) == ModuleRegistrationStatus.success);
    assert(devCtx.modules().activateCapabilities([cutsceneCapability, inputCapability]) ==
        ModuleActivationStatus.success);
    devCtx.packages().addPublisherPublicKey(pubKey.publicKey);
    devCtx.packages().setDevelopmentTrustEnabled(true);
    assert(devCtx.packages().discoverBundledLayout(
        buildPath(projRoot, "build", "content"), buildPath(projRoot, "build", "mod"), backend, true) == 3);
    assert(devCtx.packages().activatePackages(["frontier", "northern-reaches"], backend, actRes));

    // Install CachedPrefabProvider over LayeredPrefabProvider (matching Player) so we verify
    // prefab reload refreshes layered providers and invalidates cached prefabs!
    import bluelava.core.prefab_model : Prefab;
    import bluelava.core.resource_cache : CachedPrefabProvider;
    CachedPrefabProvider devCachedPrefabs;
    assert(CachedPrefabProvider.create(devCtx.resourceCache(),
        devCtx.packages().prefabProvider(), devCachedPrefabs) == SULFUR_STATUS_SUCCESS);
    devCtx.prefabs().setProvider(devCachedPrefabs);
    Prefab loadedHero;
    assert(devCachedPrefabs.loadPrefab("hero", loadedHero, err), err);
    assert(loadedHero.displayName == "Northern Hero");

    assert(devCtx.resourceCache().acquireBytes("content://@asset:glacier.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "northern-glacier");
    h.release();

    // Edit source asset, prefab, input, UI, and cutscene -> live updater recooks incrementally,
    // swaps read-only DBs, refreshes layered providers, and invalidates caches!
    write(buildPath(expDir, "asset", "glacier.txt"), "northern-glacier-live-v2");
    write(buildPath(expDir, "prefab", "hero.json"), `{
        "identifier": "hero",
        "displayName": "Northern Hero Reloaded",
        "entities": [{ "localId": "root", "name": "NorthernHeroV2" }]
    }`);
    write(buildPath(gameDir, "input", "controls.json"), `{
        "identifier": "controls",
        "contexts": [{ "identifier": "gameplay", "priority": 10, "activeByDefault": true }],
        "actions": [{ "identifier": "dash", "valueKind": "digital", "contextIdentifier": "gameplay" }],
        "bindings": [{ "identifier": "dash_shift", "action": "dash", "kind": "control", "primary": "key.left_shift" }]
    }`);
    write(buildPath(gameDir, "ui", "hud.json"), `{
        "identifier": "hud",
        "displayName": "Main HUD v2",
        "theme": "light",
        "root": {
            "kind": "column",
            "identifier": "hud_root",
            "children": [{ "kind": "label", "identifier": "status_label", "text": "Frontier Live Reloaded" }]
        }
    }`);
    write(buildPath(gameDir, "cutscene", "intro.json"), `{
        "identifier": "intro",
        "skip": "always",
        "seekable": true,
        "segments": [
            {
                "identifier": "opening_v2",
                "durationNanoseconds": 3000000000,
                "skippable": true,
                "cues": [
                    {
                        "identifier": "cap_v2",
                        "kind": "caption",
                        "startNanoseconds": 0,
                        "durationNanoseconds": 2000000000,
                        "captions": [{ "language": "en", "text": "Reloaded Cutscene!" }]
                    }
                ]
            }
        ]
    }`);

    auto updater = new DevelopmentLiveUpdater(projRoot, cookOpts);
    DevelopmentUpdateReport liveRep = updater.pollAndApply(devCtx, backend);
    assert(liveRep.ok && liveRep.updated && !liveRep.requiresRestart);
    assert(liveRep.changedPackages.canFind("northern-reaches"));
    assert(liveRep.changedPackages.canFind("frontier"));

    assert(devCtx.resourceCache().acquireBytes("content://@asset:glacier.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "northern-glacier-live-v2");
    h.release();

    // Prefab reloaded via CachedPrefabProvider + refreshed LayeredPrefabProvider!
    assert(devCachedPrefabs.loadPrefab("hero", loadedHero, err), err);
    assert(loadedHero.displayName == "Northern Hero Reloaded");

    // Input, UI, and Cutscene reloaded in active Wardrobe provider and runtime capabilities!
    auto devGameProv = cast(WardrobeResourceProvider) devCtx.packages().activeProvider("frontier");
    assert(devGameProv !is null);
    InputDefinitionDocument reloadedInput;
    assert(devGameProv.loadInputDefinition("controls", reloadedInput, err), err);
    assert(reloadedInput.actions.length == 1 && reloadedInput.actions[0].identifier == "dash");
    auto devInputCap = cast(InputCapability) devCtx.modules().capabilityProvider(inputCapability);
    assert(devInputCap !is null);
    assert(devInputCap.loadDefinitionResource("content://@input:controls", inputFailure) == InputStatus.success,
        inputFailure.describe());
    assert(devInputCap.actions().length == 1 && devInputCap.actions()[0].identifier == "dash");
    UiDefinition reloadedUi;
    assert(devGameProv.loadUiDefinition("hud", reloadedUi, err), err);
    assert(reloadedUi.theme == "light" && reloadedUi.root.children[0].text == "Frontier Live Reloaded");
    auto devCutsceneCap = cast(CutsceneCapability) devCtx.modules().capabilityProvider(cutsceneCapability);
    CutsceneDefinition reloadedCutscene;
    assert(devCutsceneCap.describe("content://@cutscene:intro", reloadedCutscene, err) == CutsceneStatus.success, err);
    assert(reloadedCutscene.segments[0].identifier == "opening_v2");
    assert(reloadedCutscene.segments[0].cues[0].captions[0].text == "Reloaded Cutscene!");

    // Live cooking failure recovery + partial failure isolation:
    // Break frontier's UI definition while cleanly updating northern-reaches's glacier asset!
    write(buildPath(gameDir, "ui", "hud.json"), `{ "identifier": "hud", "root": { "kind": "not_a_real_kind" } }`);
    write(buildPath(expDir, "asset", "glacier.txt"), "northern-glacier-live-v3");
    DevelopmentUpdateReport partialFailRep = updater.pollAndApply(devCtx, backend);
    assert(!partialFailRep.ok && partialFailRep.errors.length > 0);
    assert(partialFailRep.updated && partialFailRep.changedPackages.canFind("northern-reaches"));
    // Valid expansion update still applied!
    assert(devCtx.resourceCache().acquireBytes("content://@asset:glacier.txt", h) == SULFUR_STATUS_SUCCESS);
    assert(cast(string) h.bytes() == "northern-glacier-live-v3");
    h.release();
    // Broken base game retained its previous valid UI definition!
    devGameProv = cast(WardrobeResourceProvider) devCtx.packages().activeProvider("frontier");
    assert(devGameProv.loadUiDefinition("hud", reloadedUi, err), err);
    assert(reloadedUi.root.children[0].text == "Frontier Live Reloaded");

    // Fix UI definition -> live updater recovers cleanly and serves v3 UI!
    write(buildPath(gameDir, "ui", "hud.json"), `{
        "identifier": "hud",
        "displayName": "Main HUD v3",
        "root": {
            "kind": "column",
            "identifier": "hud_root",
            "children": [{ "kind": "label", "identifier": "status_label", "text": "Frontier Recovered" }]
        }
    }`);
    DevelopmentUpdateReport recoveredRep = updater.pollAndApply(devCtx, backend);
    assert(recoveredRep.ok && recoveredRep.updated && recoveredRep.changedPackages.canFind("frontier"));
    devGameProv = cast(WardrobeResourceProvider) devCtx.packages().activeProvider("frontier");
    assert(devGameProv.loadUiDefinition("hud", reloadedUi, err), err);
    assert(reloadedUi.root.children[0].text == "Frontier Recovered");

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

unittest
{
    import bluelava.cooking.desktop : desktopIcons, iconSizes;
    import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS, sulfur_image, sulfur_image_information,
        sulfur_image_decode_memory, sulfur_image_get_information, sulfur_image_destroy;

    assert(desktopIcons([0, 1, 2], true).length == 0);
    auto icons = desktopIcons(cast(ubyte[]) read(runfilePath("resources/branding/icon.png")), true);
    assert(icons.length == iconSizes.length);
    foreach (i, bytes; icons)
    {
        sulfur_image* image;
        auto result = sulfur_image_decode_memory(bytes.ptr, bytes.length, 256, 65536, &image);
        assert(result == SULFUR_STATUS_SUCCESS);
        scope (exit) sulfur_image_destroy(image);
        sulfur_image_information info;
        assert(sulfur_image_get_information(image, &info) == SULFUR_STATUS_SUCCESS);
        assert(info.width == iconSizes[i] && info.height == iconSizes[i]);
    }
}

unittest
{
    version (Windows)
    {
        import bluelava.cooking.desktop : clearWindowsReadOnly;
        import std.file : getAttributes, setAttributes, tempDir, write;
        import std.path : buildPath;
        import std.uuid : randomUUID;
        import core.sys.windows.windows : FILE_ATTRIBUTE_READONLY;

        string root = buildPath(tempDir(), "bluelava-readonly-" ~ randomUUID().toString());
        mkdirRecurse(root);
        scope (exit)
        {
            if (exists(root))
            {
                removeGeneratedDirectory(root);
            }
        }
        string file = buildPath(root, "causal-horizon.exe");
        write(file, "mz");
        setAttributes(file, getAttributes(file) | FILE_ATTRIBUTE_READONLY);
        bool denied = false;
        try
        {
            remove(file);
        }
        catch (Exception)
        {
            denied = true;
        }
        assert(denied && exists(file));
        clearWindowsReadOnly(file);
        write(file, "rewritten");
        setAttributes(file, getAttributes(file) | FILE_ATTRIBUTE_READONLY);
        removeGeneratedDirectory(root);
        assert(!exists(root));
    }
}

unittest
{
    assert(inferMediaType("scripts/Dive.java") == "text/x-java-source");
    assert(inferMediaType("scripts/Dive.class") == "application/java-vm");
    assert(inferMediaType("scripts/game.jar") == "application/java-archive");
    assert(inferMediaType("scripts/game.wasm") == "application/wasm");
}

// The documented ways for a game to set the WebAssembly instruction limit parse and apply.
unittest
{
    import bluelava.core.context : ManifestFailure;

    enum setting = "scripting.webassembly.instructionLimit";
    GameManifest manifest;
    string error;
    assert(parseManifestJson(`{
        "identifier": "bluelava.test.limit",
        "title": "Limit",
        "version": "1.0.0",
        "supportedEnvironments": ["headless"],
        "settings": [
            {
                "identifier": "scripting.webassembly.instructionLimit",
                "valueKind": "unsignedInteger",
                "defaultValue": 25000000
            }
        ]
    }`, manifest, error), error);
    ConfigurationLayer layer;
    assert(parseConfigurationLayerJson(`{
        "scopeLevel": "gameDeveloper",
        "sourceIdentifier": "my-game-defaults",
        "entries": { "scripting.webassembly.instructionLimit": 30000000 }
    }`, "game-defaults", ConfigurationScope.gameDeveloper, layer, error), error);

    auto context = EngineContext.create();
    scope (exit) context.destroy();
    ManifestFailure failure;
    assert(context.applyManifest(manifest, failure) == ManifestStatus.success, failure.describe());
    PropertyValue value;
    assert(context.configuration().get(setting, value) && value.unsignedValue == 25_000_000);
    assert(context.configuration().applyLayer(layer) == ManifestStatus.success,
        context.configuration().rejectionReason());
    assert(context.configuration().get(setting, value) && value.unsignedValue == 30_000_000);
}

// javac -g:none output of public classes in the default package. Dive has on_init and on_update, which
// take three longs, and jump, which takes nothing. Food has only on_init.
private enum diveClass = "yv66vgAAAEEADgoAAgADBwAEDAAFAAYBABBqYXZhL2xhbmcvT2JqZWN0AQAGPGluaXQ+AQADKClWBwAIAQAERGl2ZQEABENv" ~
    "ZGUBAAdvbl9pbml0AQAGKEpKSilWAQAJb25fdXBkYXRlAQAEanVtcAAhAAcAAgAAAAAABAABAAUABgABAAkAAAARAAEAAQAA" ~
    "AAUqtwABsQAAAAAACQAKAAsAAQAJAAAADQAAAAYAAAABsQAAAAAACQAMAAsAAQAJAAAADQAAAAYAAAABsQAAAAAACQANAAYA" ~
    "AQAJAAAADQAAAAAAAAABsQAAAAAAAA==";
private enum foodClass = "yv66vgAAAEEADAoAAgADBwAEDAAFAAYBABBqYXZhL2xhbmcvT2JqZWN0AQAGPGluaXQ+AQADKClWBwAIAQAERm9vZAEABENv" ~
    "ZGUBAAdvbl9pbml0AQAGKEpKSilWACEABwACAAAAAAACAAEABQAGAAEACQAAABEAAQABAAAABSq3AAGxAAAAAAAJAAoACwAB" ~
    "AAkAAAANAAAABgAAAAGxAAAAAAAA";

private ubyte[] classBytes(string encoded)
{
    import std.base64 : Base64;

    return Base64.decode(encoded);
}

private ubyte[] jarBytes(string[string] classes, string folder = "")
{
    import std.zip : ArchiveMember, ZipArchive;

    auto archive = new ZipArchive();
    foreach (name, encoded; classes)
    {
        auto entry = new ArchiveMember();
        entry.name = folder ~ name ~ ".class";
        entry.expandedData(classBytes(encoded));
        archive.addMember(entry);
    }
    return cast(ubyte[]) archive.build();
}

// A Java artifact is read the way Sulfur's Java adapter loads it, and its callbacks resolve before launch.
unittest
{
    JavaClass[] classes;
    bool isArchive;
    string error;
    assert(readJavaArtifact(classBytes(diveClass), classes, isArchive, error), error);
    assert(!isArchive && classes.length == 1 && classes[0].name == "Dive" && classes[0].isPublic);
    assert(resolveJavaEntry(classes, isArchive, "on_update", 3, error), error);
    assert(resolveJavaEntry(classes, isArchive, "Dive#jump", 0, error), error);
    assert(!resolveJavaEntry(classes, isArchive, "jump", 3, error) && error.canFind("takes 3 numbers"), error);
    assert(!resolveJavaEntry(classes, isArchive, "Food#on_init", 3, error) && error.canFind("not in the artifact"));

    assert(readJavaArtifact(jarBytes(["Dive": diveClass, "Food": foodClass]), classes, isArchive, error), error);
    assert(isArchive && classes.length == 2 && classes[0].name == "Dive" && classes[1].name == "Food");
    assert(resolveJavaEntry(classes, isArchive, "Food#on_init", 3, error), error);
    assert(!resolveJavaEntry(classes, isArchive, "on_init", 3, error) && error.canFind("Class#on_init"), error);
    assert(!resolveJavaEntry(classes, isArchive, "Food#on_update", 3, error));

    assert(!readJavaArtifact(jarBytes(["Dive": diveClass], "build/"), classes, isArchive, error) &&
        error.canFind("stored as build/Dive.class"), error);
    assert(!readJavaArtifact(classBytes(diveClass)[0 .. 60], classes, isArchive, error) &&
        error.canFind("incomplete"), error);
    ubyte[] newer = classBytes(diveClass);
    newer[7] = 70;
    assert(!readJavaArtifact(newer, classes, isArchive, error) && error.canFind("--release 25"), error);
    assert(!readJavaArtifact(cast(const(ubyte)[]) "public class Dive {}", classes, isArchive, error));
}

// Cooking stops at a Java script whose artifact is missing, is source, or lost a callback, and names
// the APIs that the project's settings would refuse.
unittest
{
    string root = buildPath(tempDir(), "bluelava-java-cook-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(root);
    string game = buildPath(root, "project", "game");
    mkdirRecurse(buildPath(game, "script"));
    mkdirRecurse(buildPath(game, "configuration"));
    write(buildPath(root, "project.json"), `{"projectIdentifier":"reef","scriptPolicy":{"java":{"enabled":true}}}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"reef","title":"Reef","version":"1.0.0",` ~
        `"license":"MIT","supportedEnvironments":["headless"]}`);
    string definition = buildPath(game, "script", "Dive.json");
    string jar = buildPath(game, "script", "Dive.jar");
    write(definition, `{"identifier":"Dive","resource":"game://@script:Dive.java","language":"java",` ~
        `"entryPoints":{"update":"on_update"}}`);
    write(buildPath(game, "script", "Dive.java"), "public class Dive {}");

    auto cooker = new ContentCooker();
    void refused(string reason)
    {
        CookReport report = cooker.cookProject(root);
        assert(!report.ok && report.diagnostics[0].message.canFind(reason), report.diagnostics[0].message);
    }
    refused("compiled class or JAR");
    assert(!cooker.validateProject(root).ok);

    write(definition, `{"identifier":"Dive","source":"game://@script:Dive.java",` ~
        `"resource":"game://@script:Dive.jar","entryClass":"Dive","language":"java","compiled":true,` ~
        `"entryPoints":{"update":"Dive#on_update"},"requiredSurfaces":["domain","audio","component"]}`);
    refused("script/Dive.jar does not exist");
    // Validation does not run the script build, so the artifact can be absent.
    assert(cooker.validateProject(root).ok);

    write(jar, jarBytes(["Dive": diveClass, "Food": foodClass]));
    CookReport cooked = cooker.cookProject(root);
    assert(cooked.ok, cooked.diagnostics.length != 0 ? cooked.diagnostics[0].message : "cook failed");

    // Only the artifact changes: the definition would be reused.
    write(jar, jarBytes(["Food": foodClass]));
    refused("class Dive is not in the artifact");
    assert(!cooker.validateProject(root).ok);

    write(buildPath(game, "configuration", "game.json"),
        `{"scopeLevel":"gameDeveloper","entries":{"scripting.api.domain":true,"scripting.api.audio":false}}`);
    ProjectConfig config;
    string error;
    assert(loadProjectConfig(root, config, error), error);
    string[] problems = ContentCooker.scriptApiProblems(root, config);
    assert(problems.length == 2 && problems[0].canFind("audio") && problems[1].canFind("component"),
        problems.length != 0 ? problems[0] : "none");
}

private PackageProject samplePackageProject(string root)
{
    PackageProject project = {projectRoot: root, bundleDirectory: buildPath(root, "bundle"), executableName: "tide",
        identifier: "Tide Pool", title: "Tide & Pool", versionText: "1.2", description: "Swim.\n\nEat 50% of <fish>.",
        author: "Reef Dev", license: "MIT"};
    project.settings.fields = ["maintainer": "Reef Dev <reef@example.com>", "identityName": "Reef.TidePool",
        "publisher": "CN=Reef", "assets": "logos", "upgradeCode": "{048E6FD3-40E7-46DD-A771-E0FBB3A7021D}",
        "productName": "Tide: $(Pool)"];
    return project;
}

unittest
{
    // One version, written the way each format needs it.
    uint[3] parts;
    assert(parsePackageVersion("1.2", parts) && parts == [1, 2, 0]);
    foreach (text; ["", "1.", "1.2.3.4", "1.2.3-beta", "v1", "99999999999"])
    {
        assert(!parsePackageVersion(text, parts), text);
    }
    assert(packageVersion(PackageFormat.deb, "1.2") == "1.2.0");
    assert(packageVersion(PackageFormat.msix, "1.2.3") == "1.2.3.0");

    // Saved choices keep only what differs from the project's own details.
    PackageProject project = samplePackageProject("/work");
    project.settings.formats = ["deb", "msi"];
    project.settings.rebuild = false;
    project.settings.outputDirectory = "out";
    project.settings.fields["manufacturer"] = "Reef Dev";
    JSONValue saved = JSONValue(["packaging": packagingSettingsJson(project.settings, project)]);
    assert("manufacturer" !in saved["packaging"] && "summary" !in saved["packaging"]);
    PackagingSettings read = parsePackagingSettings(saved);
    assert(read.formats == ["deb", "msi"] && read.rebuild && read.outputDirectory == "out");
    assert(read.fields["publisher"] == "CN=Reef");
    assert(parsePackagingSettings(parseJSON(`{"packaging":{"rebuild":false}}`)).rebuild);
    assert(parsePackagingSettings(parseJSON(`{"packaging":{"formats":["deb","floppy",3]}}`)).formats == ["deb"]);
    assert(packageFieldValue(project, "packageName") == "tide-pool");

    assert(packageFormatUnavailable(PackageFormat.zip, null, PackagePlatform.linux) == "Needs Windows");
    assert(packageFormatUnavailable(PackageFormat.tarGz, null, PackagePlatform.windows) == "Needs Linux");
    assert(packageFormatUnavailable(PackageFormat.zip, null, PackagePlatform.windows).length == 0);
}

unittest
{
    string root = buildPath(tempDir(), "bluelava-package-check-" ~ randomUUID().toString());
    mkdirRecurse(buildPath(root, "logos"));
    scope (exit) rmdirRecurse(root);
    PackageProject project = samplePackageProject(root);

    void refused(PackageFormat format, string key, string value, string reason)
    {
        PackageProject changed = project;
        changed.settings.fields = project.settings.fields.dup;
        changed.settings.fields[key] = value;
        string problem = packageProblem(format, changed);
        assert(problem.canFind(reason), key ~ ": " ~ problem);
    }
    assert(packageProblem(PackageFormat.deb, project) is null);
    assert(packageProblem(PackageFormat.rpm, project) is null);
    assert(packageProblem(PackageFormat.msi, project) is null);
    refused(PackageFormat.deb, "maintainer", "Reef Dev", "Maintainer must look like");
    refused(PackageFormat.deb, "packageName", "Tide", "Package ID");
    refused(PackageFormat.deb, "summary", "a\nPriority: x", "one line");
    refused(PackageFormat.rpm, "rpmRelease", "1-2", "RPM release");
    refused(PackageFormat.msi, "upgradeCode", "123", "GUID");
    refused(PackageFormat.exe, "productName", "???", "Product name");

    // One image becomes every logo, each at its own size.
    write(buildPath(root, "not-an-image.png"), "png");
    refused(PackageFormat.msix, "assets", "not-an-image.png", "must be a PNG");
    refused(PackageFormat.msix, "assets", "missing.png", "does not exist");
    copy(runfilePath("resources/branding/logo.png"), buildPath(root, "logo.png"));
    PackageProject fromImage = project;
    fromImage.settings.fields = project.settings.fields.dup;
    fromImage.settings.fields["assets"] = "logo.png";
    assert(packageProblem(PackageFormat.msix, fromImage) is null);
    stageStoreLogos(fromImage, buildPath(root, "Assets"));
    foreach (index, logo; msixLogos)
    {
        auto png = cast(ubyte[]) read(buildPath(root, "Assets", logo));
        ubyte[4] width = png[16 .. 20];
        ubyte[4] height = png[20 .. 24];
        assert(bigEndianToNative!uint(width) == msixLogoSizes[index] &&
            bigEndianToNative!uint(height) == msixLogoSizes[index], logo);
    }

    assert(packageProblem(PackageFormat.msix, project).canFind("StoreLogo.png"));
    foreach (logo; msixLogos)
    {
        write(buildPath(root, "logos", logo), "png");
    }
    assert(packageProblem(PackageFormat.msix, project) is null);
    stageStoreLogos(project, buildPath(root, "Finished"));
    assert(readText(buildPath(root, "Finished", "StoreLogo.png")) == "png");
    refused(PackageFormat.msix, "publisher", "Reef", "CN=");
    refused(PackageFormat.msix, "identityName", "a_b", "Identity name");
    project.versionText = "0.9.0";
    assert(packageProblem(PackageFormat.msix, project).canFind("1.0.0"));
    assert(packageProblem(PackageFormat.deb, project) is null);
    project.versionText = "300.0.0";
    assert(packageProblem(PackageFormat.msi, project).canFind("255"));
    project.versionText = "one";
    assert(packageProblem(PackageFormat.zip, project).canFind("major.minor.patch"));
}

unittest
{
    // Package descriptions escape the project's text for each tool.
    string root = buildPath(tempDir(), "bluelava-package-files-" ~ randomUUID().toString());
    mkdirRecurse(buildPath(root, "lib"));
    scope (exit) rmdirRecurse(root);
    write(buildPath(root, "tide.exe"), "game");
    write(buildPath(root, "lib", ".cost$.dll"), "library");
    PackageProject project = samplePackageProject(root);

    string control = debianControl(project, 12);
    assert(control.canFind("Package: tide-pool\nVersion: 1.2.0\n") && control.canFind("Installed-Size: 12\n"));
    assert(control.canFind("Description: Tide & Pool\n Swim.\n .\n Eat 50% of <fish>.\n"), control);

    string spec = rpmSpec(project, "/stage/it's");
    assert(spec.canFind("Eat 50%% of <fish>.") && spec.canFind(`cp -a '/stage/it'\''s/.'`), spec);
    JSONValue nfpm = parseJSON(nfpmConfiguration(PackageFormat.rpm, project, root));
    assert(nfpm["version"].str == "1.2.0" && nfpm["license"].str == "MIT");

    string manifest = appxManifest(project, "tide.exe");
    assert(manifest.canFind(`<Identity Name="Reef.TidePool" Publisher="CN=Reef" Version="1.2.0.0"`), manifest);
    assert(manifest.canFind("Tide &amp; Pool") && manifest.canFind(`<rescap:Capability Name="runFullTrust"/>`));

    string wix = wixSource(project, root, "tide.exe");
    assert(wix.canFind(`Name="Tide: $$(Pool)"`) && wix.canFind(`Name="Tide $$(Pool)"`), wix);
    assert(wix.canFind(`UpgradeCode="048E6FD3-40E7-46DD-A771-E0FBB3A7021D"`) && wix.canFind(".cost$.dll"));

    string inno = innoScript(project, root, "tide.exe", "/out/setup.exe");
    assert(inno.canFind("AppId={{048E6FD3-40E7-46DD-A771-E0FBB3A7021D}\n"), inno);
    assert(inno.canFind(".cost$.dll\"; DestDir: \"{app}\\lib\""), inno);
    string nsis = nsisScript(project, root, "tide.exe", "/out/setup.exe");
    assert(nsis.canFind(`Delete "$INSTDIR\lib\.cost$$.dll"`) && !nsis.canFind("RMDir /r"), nsis);
}

unittest
{
    import std.zip : ZipArchive;

    string root = buildPath(tempDir(), "bluelava-package-zip-" ~ randomUUID().toString());
    mkdirRecurse(buildPath(root, "bundle", "lib"));
    scope (exit) rmdirRecurse(root);
    write(buildPath(root, "bundle", "tide.exe"), "game");
    write(buildPath(root, "bundle", "lib", "a.dll"), "library");
    string archive = buildPath(root, "tide.zip");
    writeZip(buildPath(root, "bundle"), "tide-1.0.0", archive);
    auto zip = new ZipArchive(read(archive));
    assert(zip.directory.length == 2);
    assert(zip.expand(zip.directory["tide-1.0.0/lib/a.dll"]) == cast(ubyte[]) "library".dup);
}

// Cooking and packaging each record the Blue Lava version that did the work, whatever the source manifest says.
version (linux) unittest
{
    import bluelava.core.module_descriptors : BlueLavaEngineVersion;

    enum current = ModuleVersion(BlueLavaEngineVersion.major, BlueLavaEngineVersion.minor,
        BlueLavaEngineVersion.patch);
    string root = buildPath(tempDir(), "bluelava-package-stamp-" ~ randomUUID().toString());
    string source = buildPath(root, "project");
    mkdirRecurse(buildPath(source, "game"));
    mkdirRecurse(buildPath(source, "mod", "waves"));
    scope (exit) rmdirRecurse(root);
    write(buildPath(root, "project.json"), `{"projectIdentifier": "tide", "displayName": "Tide"}`);
    write(buildPath(source, "game", "manifest.json"), `{"identifier": "tide", "title": "Tide", "version": "1.2.0",
        "supportedEnvironments": ["client"], "builtWith": "9.9.9", "packagedWith": "9.9.9"}`);
    write(buildPath(source, "mod", "waves", "manifest.json"), `{"identifier": "waves", "title": "Waves",
        "version": "1.0.0", "packageKind": "mod", "targetGameIdentifier": "tide",
        "supportedEnvironments": ["client"]}`);

    CookReport report = new ContentCooker().cookProject(root);
    assert(report.ok && report.packages.length == 2, report.diagnostics.to!string);
    PackageProject project = samplePackageProject(root);
    string error;
    assert(ContentCooker.assembleBundle(report, project.bundleDirectory, error), error);
    write(buildPath(project.bundleDirectory, "tide"), "game");

    GameManifest stored(string bundle, ref CookPackageReport cooked)
    {
        string database = cooked.kind == ContentPackageKind.game
            ? buildPath(bundle, "content", "game", cooked.databaseName)
            : buildPath(bundle, "mod", cooked.packageIdentifier, cooked.databaseName);
        auto provider = WardrobeResourceProvider.open(database);
        assert(provider !is null, database);
        scope (exit) provider.destroy();
        GameManifest manifest;
        assert(provider.readManifest(cooked.packageIdentifier, manifest, error), error);
        return manifest;
    }

    string output = buildPath(root, "dist");
    assert(createPackages(project, [PackageFormat.tarGz], output, null, error), error);
    auto extracted = execute(["tar", "-xzf", buildPath(output, packageFileName(PackageFormat.tarGz, project)),
        "-C", output]);
    assert(extracted.status == 0, extracted.output);
    foreach (ref cooked; report.packages)
    {
        GameManifest built = stored(project.bundleDirectory, cooked);
        assert(built.builtWith == current && built.packagedWith == ModuleVersion.init, cooked.packageIdentifier);
        GameManifest packaged = stored(buildPath(output, "tide-pool-1.2.0"), cooked);
        assert(packaged.packagedWith == current, cooked.packageIdentifier);
        packaged.packagedWith = ModuleVersion.init;
        assert(packaged == built, cooked.packageIdentifier);
    }
}

// A script definition chooses background updates, which need an update entry point and no serial systems.
unittest
{
    import bluelava.cooking.source_parser : parseScriptDefinitionJson;
    import bluelava.core.scripting : ScriptSystemDefinition, validateScriptDefinition;

    ScriptDefinition script;
    string error;
    assert(parseScriptDefinitionJson(`{"resource": "game://@script:ai.js", "entryPoints": {"update": "think"}}`,
        "ai", script, error), error);
    assert(!script.backgroundUpdate && validateScriptDefinition(script, error), error);
    assert(parseScriptDefinitionJson(`{"resource": "game://@script:ai.js", "backgroundUpdate": true,
        "entryPoints": {"update": "think"}}`, "ai", script, error), error);
    assert(script.backgroundUpdate && validateScriptDefinition(script, error), error);

    ScriptSystemDefinition system;
    system.descriptor.identifier = system.descriptor.displayName = "ai.move";
    system.entryPoint = "move";
    script.systems = [system];
    assert(!validateScriptDefinition(script, error) && error.canFind("must be parallel"), error);
    script.systems = null;
    script.entryPoints.update = null;
    assert(!validateScriptDefinition(script, error) && error.canFind("update entry point"), error);
}

unittest
{
    import std.exception : assertThrown;
    enum fixture = "examples/platformer/project/game/scene/models/";
    enum image = "Textures/colormap.png";
    enum placements = `{"identifier":"pair","entities":[
        {"localId":"first","components":[{"typeIdentifier":"bluelava.scene.mount",
            "properties":{"scene":"content://@scene:models/character.glb","defaultAnimation":"Lost"}},
            {"typeIdentifier":"bluelava.scene.transform","properties":{"scaleX":2}}]},
        {"localId":"second","components":[{"typeIdentifier":"bluelava.scene.mount",
            "properties":{"scene":"content://@scene:models/character.glb"}},
            {"typeIdentifier":"bluelava.scene.transform","properties":{"scaleX":4}}]},
        {"localId":"marker","components":[{"typeIdentifier":"bluelava.scene.node","properties":{"node":"Gone"}}],
            "relationships":[{"name":"bluelava.scene.host","targetLocalId":"second"}]}]}`;
    string root = buildPath(tempDir(), "bluelava-reimport-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(root);
    string game = buildPath(root, "project", "game");
    string art = buildPath(root, "art");
    string source = buildPath(art, "character.glb");
    string texture = buildPath(art, image);
    mkdirRecurse(dirName(texture));
    mkdirRecurse(buildPath(game, "prefab"));
    string prefab = buildPath(game, "prefab", "pair.json");
    write(prefab, placements);
    auto original = read(runfilePath(fixture ~ "character.glb"));
    auto png = read(runfilePath(fixture ~ image));
    write(source, original);
    write(texture, png);

    foreach (folder; ["models/", ""])
    {
        string id = "@scene:" ~ folder ~ "character.glb";
        string target = buildPath(game, "scene", folder ~ "character.glb");
        string copied = buildPath(dirName(target), image);
        if (!folder.length)
        {
            write(target, original);
        }
        auto model = folder.length ? ModelImport.forSource(game, source) : ModelImport.forResource(game, id);
        model.source = source;
        model.prepare();
        assert(model.resource() == id && model.dependencies.canFind(image));
        assert(model.inventory.nodes.length && model.inventory.meshes.length && model.inventory.clips.length);
        if (folder.length)
        {
            assert(model.warnings.canFind!(line => line.canFind("first") && line.canFind("Lost")));
            assert(model.warnings.canFind!(line => line.canFind("marker") && line.canFind("Gone")));
        }
        model.apply();
        assert(read(target) == original && read(copied) == png);
        auto changed = read(runfilePath("resources/branding/icon.png"));
        write(texture, changed);
        if (folder.length)
        {
            string other = buildPath(root, "other", "alien.glb");
            mkdirRecurse(buildPath(dirName(other), "Textures"));
            write(other, original);
            write(buildPath(dirName(other), image), changed);
            auto collision = ModelImport.forSource(game, other);
            assertThrown!Exception(collision.prepare());
            assert(read(copied) == png && !exists(buildPath(dirName(target), "alien.glb")));
        }
        if (folder.length)
        {
            // A prefab that inherits a placement shows the model too, unless it changes the scene.
            string heir = buildPath(game, "prefab", "heir.json");
            write(heir, `{"identifier":"heir","basePrefabIdentifier":"pair","entities":[{"localId":"second",` ~
                `"components":[{"typeIdentifier":"bluelava.scene.mount",` ~
                `"properties":{"scene":"content://@scene:other.glb"}}]}]}`);
            auto placed = model.placements();
            remove(heir);
            assert(placed.length == 3 && placed[0].prefab == "heir" && placed[0].localId == "first" &&
                placed[1].prefab == "pair" && placed[1].localId == "first" && placed[2].localId == "second");
        }
        assert(ModelImport.linked(game, id) && !ModelImport.linked(game, "@scene:designer/sphere.x3d"));
        auto again = ModelImport.forResource(game, id);
        assert(again.source == source && again.refreshDependencies);
        again.prepare();
        again.apply();
        assert(read(copied) == changed && read(target) == original);
        assert(readText(prefab) == placements);
        write(texture, png);
        again.refreshDependencies = false;
        again.prepare();
        again.apply();
        assert(!ModelImport.forResource(game, id).refreshDependencies && read(copied) == changed);
        again.refreshDependencies = true;
        remove(texture);
        assertThrown!Exception(again.prepare());
        assertThrown!Exception(again.apply());
        write(texture, png);
        write(source, "invalid model");
        assertThrown!Exception(again.prepare());
        assert(read(copied) == changed && read(target) == original && readText(prefab) == placements);
        write(source, original);
    }
    assertThrown!Exception(ModelImport.forResource(game, "@scene:../escape.glb"));
    import std.file : rename;
    string moved = root ~ "-moved";
    rename(root, moved);
    root = moved;
    auto portable = ModelImport.forResource(buildPath(root, "project", "game"), "@scene:character.glb");
    assert(portable.source == buildPath(root, "art", "character.glb") && !portable.refreshDependencies);
    portable.prepare();
    portable.apply();
}

// Validation and cooking refuse a scene that Sulfur does not load, and check scenes again when a file they
// refer to changes. Other files in the scene folder are not scenes.
unittest
{
    string root = buildPath(tempDir(), "bluelava-scene-check-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(root);
    string game = buildPath(root, "project", "game");
    string models = buildPath(game, "scene", "models");
    mkdirRecurse(models);
    write(buildPath(root, "project.json"), `{"projectIdentifier":"reef"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"reef","title":"Reef","version":"1.0.0",` ~
        `"license":"MIT","supportedEnvironments":["headless"]}`);
    write(buildPath(game, "scene", "collision.json"), `{"shape":"box"}`);
    write(buildPath(game, "scene", "artwork.svg"), `<svg xmlns="http://www.w3.org/2000/svg"/>`);
    write(buildPath(models, "triangle.gltf"), `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` ~
        `"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` ~
        `"buffers":[{"byteLength":36,"uri":"triangle.bin"}],"bufferViews":[{"buffer":0,"byteLength":36}],` ~
        `"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",` ~
        `"min":[0,0,0],"max":[1,1,0]}]}`);
    string buffer = buildPath(models, "triangle.bin");
    float[9] positions = [0, 0, 0, 1, 0, 0, 0, 1, 0];
    write(buffer, positions[]);
    string world = buildPath(game, "scene", "world.x3d");
    enum valid = "<X3D profile=\"Full\" version=\"4.0\"><Scene>\n<Group DEF=\"Same\"/>\n</Scene></X3D>";
    enum duplicate = "<X3D profile=\"Full\" version=\"4.0\"><Scene>\n<Group DEF=\"Same\"/>\n" ~
        "<Group DEF=\"Same\"/>\n</Scene></X3D>";
    write(world, valid);

    auto cooker = new ContentCooker();
    void accepted()
    {
        CookReport validated = cooker.validateProject(root);
        assert(validated.ok, validated.diagnostics.to!string);
        CookReport cooked = cooker.cookProject(root);
        assert(cooked.ok, cooked.diagnostics.to!string);
    }
    void refused(string scene, string reason)
    {
        foreach (report; [cooker.validateProject(root), cooker.cookProject(root), cooker.cookProject(root)])
        {
            assert(!report.ok && report.diagnostics.length == 1, report.diagnostics.to!string);
            assert(report.diagnostics[0].isError && report.diagnostics[0].sourcePath == scene &&
                report.diagnostics[0].message.canFind(reason), report.diagnostics.to!string);
        }
    }
    accepted();

    write(world, duplicate);
    refused("scene/world.x3d", "Invalid or duplicate DEF name (line 3)");
    write(world, "not a scene");
    refused("scene/world.x3d", "unrecognized scene format");
    write(world, valid);
    accepted();

    // Only the buffer is removed: the glTF file itself would be reused.
    remove(buffer);
    refused("scene/models/triangle.gltf", "invalid scene");
    write(buffer, positions[]);
    accepted();
}

// Translation catalogs: what extraction finds, and what validation reports about it.
unittest
{
    import bluelava.cooking.localization;

    string root = buildPath(environment.get("TEST_TMPDIR", "."), "catalog-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(root);
    mkdirRecurse(buildPath(root, "ui"));
    write(buildPath(root, "ui", "options.json"), `{"identifier":"options","root":{"kind":"column","identifier":"root",
        "children":[{"kind":"textField","identifier":"name","accessibilityName":"Pilot name",
            "textField":{"placeholder":"Your name"}},
        {"kind":"dropdown","identifier":"size","dropdown":{"items":[{"id":4,"label":"Small"},{"id":7,"label":"Big"}]}},
        {"kind":"modal","identifier":"ask","modal":{"title":"Quit?","text":"Progress is lost",
            "actions":[{"id":1,"label":"Yes"}]}},
        {"kind":"label","identifier":"score","text":"0"}]}}`);
    auto catalog = readCatalog(root);
    extractCatalog(root, catalog);
    string[string] sources;
    foreach (id, binding; catalog.data["bindings"].object) sources[id] = binding["source"].str;
    assert(sources == ["options.name#placeholder": "Your name", "options.name#name": "Pilot name",
        "options.size#item.4": "Small", "options.size#item.7": "Big", "options.ask#title": "Quit?",
        "options.ask#message": "Progress is lost", "options.ask#action.1": "Yes", "options.score": "0"],
        sources.to!string);
    assert(!catalogProblems(root, catalog).length);

    // A plural form may leave out an argument, but not invent one. Messages of scripts are checked too.
    JSONValue* english = &catalog.data["locales"]["en"]["messages"];
    (*english)["options.score"] = "Score: {value, number}";
    (*english)["lives"] = parseJSON(`{"one":"Last life","other":"{count} lives"}`);
    assert(!catalogProblems(root, catalog).length, catalogProblems(root, catalog).to!string);
    (*english)["lives"] = parseJSON(`{"one":"{wrong} life","other":"{count, volume} lives"}`);
    auto problems = catalogProblems(root, catalog).to!string;
    assert(problems.canFind("one placeholder mismatch") && problems.canFind("unknown format {count, volume}"), problems);
    (*english)["lives"] = "Lives";

    catalog.data["locales"]["fr"] = parseJSON(`{"messages":{"options.ask#title":"Quitter ?"}}`);
    saveCatalog(root, catalog);
    foreach (row; catalogRows(readCatalog(root), "fr"))
    {
        bool translated = row.key == "options.ask#title";
        assert(row.origin == (translated ? "fr" : "en"), row.to!string);
        string shown = translated ? "Quitter ?" : row.key == "lives" ? "Lives" :
            row.key == "options.score" ? "Score: {value, number}" : row.source;
        assert(row.shown == shown, row.to!string);
        string[] bindings = row.key == "lives" ? null : [row.key];
        assert(row.bindings == bindings);
        if (row.key != "lives") assert(row.location.canFind("ui/options.json#/root/children/"), row.location);
    }
}

// A manifest states its save version and migrations. A mistake in them stops cooking, because they change
// players' saves, and the message says which step is wrong.
unittest
{
    import bluelava.core.persistence_model;
    import std.format : format;

    GameManifest manifest;
    string error;
    bool parse(string persistence)
    {
        return parseManifestJson(`{"identifier": "harbor", "title": "Harbor", "persistence": {%s}}`
            .format(persistence), manifest, error);
    }
    bool parseOperation(string operation)
    {
        return parse(`"saveVersion": 2, "migrations": [{"from": 1, "to": 2, "operations": [%s]}]`
            .format(operation));
    }

    assert(parse(`"saveVersion": 3, "migrations": [
        {"from": 1, "to": 2, "description": "Metres", "operations": [
            {"op": "scaleProperty", "component": "game.hull", "property": "length", "factor": 0.01},
            {"op": "renameData", "from": "coins", "to": "money", "scope": "campaign"}]},
        {"from": 2, "to": 3, "requiresCode": true, "operations": [
            {"op": "upgradeComponent", "component": "game.hull", "version": 4},
            {"op": "addData", "script": "keeper", "key": "visits", "value": 0}]}]`), error);
    assert(manifest.persistence.saveVersion == 3);
    auto steps = manifest.persistence.migrations;
    assert(steps.length == 2 && steps[1].requiresCode && !steps[0].requiresCode);
    auto scale = steps[0].operations[0];
    assert(scale.component == "game.hull" && scale.name == "length" && scale.factor == 0.01 && scale.offset == 0);
    assert(steps[0].operations[1].scopeIdentifier == "campaign" && steps[0].operations[1].to == "money");
    assert(steps[1].operations[0].name == "game.hull" && steps[1].operations[0].schemaVersion == 4);
    assert(steps[1].operations[1].script == "keeper" &&
        steps[1].operations[1].value.kind == PropertyValueKind.signedInteger);

    foreach (version_; ["0", "-1", "1.5", `"2"`])
    {
        assert(!parse(`"saveVersion": ` ~ version_) && error.canFind("saveVersion"), error);
    }
    assert(!parse(`"migrations": {}`) && error.canFind("must be a list"), error);
    assert(!parse(`"migrations": [{"from": 1}]`) && error.canFind("'from' and 'to'"), error);
    assert(!parse(`"migrations": [{"from": 1, "to": 2, "operation": []}]`) && error.canFind("'operation'"), error);
    foreach (operation, reason; [
        `{"op": "renameCoins", "from": "a", "to": "b"}`: "there is no operation 'renameCoins'",
        `{"from": "a", "to": "b"}`: "operation 1 needs an 'op'",
        `{"op": "renameDomain", "from": "a"}`: "operation 1",
        `{"op": "removeData", "key": "a", "sript": "b"}`: "unknown field 'sript'",
        `{"op": "scaleData", "key": "a", "factor": "2"}`: "'factor' must be a number",
        `{"op": "setData", "key": "a"}`: "operation 1",
    ])
    {
        assert(!parseOperation(operation) && error.canFind(reason), operation ~ ": " ~ error);
    }

    // The policy and scope fields that decide what a save holds and when it is written.
    assert(parse(`"policies": [{"identifier": "p", "triggers": ["lifecycleShutdown"], "includeEntities": false,
        "maxRetainedAutosaves": 2, "periodicIntervalNanoseconds": 5000000000, "allowedEnvironments": ["server"],
        "propertyRules": [{"target": "game.hull.rust", "include": false}]}],
        "scopes": [{"identifier": "s", "missingPolicy": "ignore", "missingPackagePolicy": "warnAndPreserve"}]`), error);
    auto policy = manifest.persistence.policies[0];
    assert(policy.triggers == [PersistenceTriggerKind.lifecycleShutdown] && !policy.includeEntities &&
        policy.includeComponents && policy.maxRetainedAutosaves == 2 &&
        policy.periodicIntervalNanoseconds == 5_000_000_000 && policy.allowedEnvironments.length == 1);
    assert(policy.propertyRules.length == 1 && !policy.propertyRules[0].include);
    assert(manifest.persistence.scopes[0].missingPolicy == PersistenceMissingPolicy.ignore);
    assert(manifest.persistence.scopes[0].missingPackagePolicy == PersistenceContentDependencyPolicy.warnAndPreserve);
    assert(!parse(`"policies": [{"identifier": "p", "triggers": ["sometimes"]}]`), "an unknown trigger");
}
