// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player_test;

version (Windows)
{
    private enum nativeFixtureName = "native_module_test.dll";
}
else
{
    private enum nativeFixtureName = "native_module_test.so";
}

import bluelava.core.context;
import bluelava.modules.graphics.api : graphicsCapability;
import bluelava.modules.scene.api : sceneCapability;
import bluelava.modules.scene.presentation_api : scenePresentationCapability;
import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleIdentifier;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleIdentifier;
import bluelava.modules.graphics.api : GraphicsCapability;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleIdentifier;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleIdentifier;
import bluelava.modules.ui.api : uiCapability;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleIdentifier;
import bluelava.modules.window.api : WindowRequest, windowCapability;
import bluelava.core.scripting : ScriptApiSurface, ScriptBindingProvider, ScriptBindings, ScriptCall,
    ScriptFunction, ScriptSignature, ScriptingConfig, scriptCallTrampoline, scriptingApiSettingPrefix;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleIdentifier;
import bluelava.application.host : restoreStartupSaves;
import bluelava.player.options;
import bluelava.player.headless_providers : registerHeadlessProviders;
import bluelava.player.providers : registerLinkedProviders;
import bluelava.player.player : adoptGameDatabase, applyGame, createPlayerContext,
    defaultWindowIcon, defaultWindowTitle, gameResourceProvider, locateBuiltinResources,
    registerBuiltinResources,
    playerTrustPolicy, registerNativeModules, runLocalAuthority, runPlayer, windowIcon, windowTitle;
import bluelava.core.builtin_resource : BuiltinResourceMode, BuiltinResourceRoot,
    builtinBrandingIcon, builtinBrandingLogo, builtinResourceProvider;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.core.entity_model : Entity;
import bluelava.core.trust : ExecutableKind, ExecutionAuthorization, ExecutionTrustPolicy,
    NativeModuleCandidate, NativeModuleSource, TrustTier, everyOrigin;
import bluelava.wardrobe;
import std.file : chdir, getcwd, mkdirRecurse, rmdirRecurse, tempDir;
import std.format : format;
import std.path : buildPath;
import std.string : indexOf;

/// Headless game manifest used by the game database tests.
private GameManifest testGameManifest()
{
    GameManifest manifest;
    manifest.identifier = "bluelava.test.player.game";
    manifest.title = "Player Test Game";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless,
        ModuleExecutionEnvironment.client];
    return manifest;
}

/// Writes a game database the way a builder would, then checkpoints it for read-only play.
private void writeGameDatabase(string location, void delegate(WardrobeResourceProvider) populate)
{
    mkdirRecurse(location);
    string error;
    WardrobeResourceProvider builder = WardrobeResourceProvider.open(location, WARDROBE_READ_WRITE, error);
    assert(builder !is null, error);
    populate(builder);
    builder.destroy();
    WardrobeNativeClient checkpoint = WardrobeNativeClient.open(location, WARDROBE_READ_WRITE);
    assert(checkpoint !is null);
    checkpoint.close();
}

private string testDatabaseLocation(string label)
{
    import std.process : environment, thisProcessID;
    static ulong sequence;
    string directory = environment.get("TEST_TMPDIR", tempDir());
    return buildPath(directory, format("bluelava-player-%s-%s-%s", thisProcessID, label, ++sequence));
}

unittest
{
    PlayerOptions options;
    string error;
    assert(parsePlayerOptions([], options, error));
    assert(!options.headless && options.frames == 0 && !options.sizeGiven);
    assert(requestedCapabilities(options) == defaultClientCapabilities);

    string[] movie = ["--project", ".", "--record", "clip.webm", "--record-fps", "30",
        "--record-frames", "120", "--size", "640x360"];
    assert(parsePlayerOptions!true(movie ~ "--record-audio", options, error), error);
    assert(options.movie == MovieOptions("clip.webm", 640, 360, 30, 120, true));
    assert(!parsePlayerOptions(movie, options, error));
    foreach (bad; [["--headless"], ["--size", "641x360"], ["--record-fps", "121"],
        ["--record-frames", "0"], ["--frames", "1"], ["--record", "invalid.mp4"]])
        assert(!parsePlayerOptions!true(movie ~ bad, options, error) && error.length);
    assert(!parsePlayerOptions!true(movie[0 .. $-2], options, error));

    assert(parsePlayerOptions(["--frames", "3", "--size", "800x600",
        "--provider", "bluelava.ui=bluelava.ui.sulfur"], options, error));
    assert(options.frames == 3);
    assert(options.sizeGiven && options.width == 800 && options.height == 600);
    assert(options.providers[uiCapability] == sulfurUiModuleIdentifier);

    assert(parsePlayerOptions(["--headless"], options, error));
    assert(requestedCapabilities(options) == defaultHeadlessCapabilities);
    assert(requestedCapabilities(options) == [sceneCapability]);

    assert(parsePlayerOptions(["--headless", "--capability", windowCapability], options, error));
    assert(requestedCapabilities(options) == [windowCapability]);

    assert(!parsePlayerOptions(["--frames"], options, error) && error.length != 0);
    assert(!parsePlayerOptions(["--frames", "0"], options, error));
    assert(!parsePlayerOptions(["--frames", "many"], options, error));
    assert(!parsePlayerOptions(["--size", "800"], options, error));
    assert(!parsePlayerOptions(["--size", "0x600"], options, error));
    assert(!parsePlayerOptions(["--provider", "bluelava.ui"], options, error));
    assert(!parsePlayerOptions(["--fullscreen"], options, error));
    assert(!parsePlayerOptions(["--title", "Game"], options, error));
    assert(!parsePlayerOptions(["--icon", "game://@asset:icon.png"], options, error));
}

// Remote play options: --connect selects the authority and needs a principal; it refuses local
// save selection and adds the network capability.
unittest
{
    import bluelava.modules.network.api : networkCapability;
    import std.algorithm.searching : canFind;

    PlayerOptions options;
    string error;
    assert(parsePlayerOptions(["--connect", "race.example:4433/lobby", "--principal", "alice",
        "--credential-file", "alice.token", "--display-name", "Alice"], options, error), error);
    assert(options.application.remote.requested());
    assert(options.application.remote.peer.host == "race.example" && options.application.remote.peer.port == 4433);
    assert(options.application.remote.peer.path == "/lobby");
    assert(options.application.remote.principal == "alice" && options.application.remote.credentialScheme == "token");
    assert(options.application.capabilities.canFind(networkCapability));
    options = PlayerOptions.init;
    assert(!parsePlayerOptions(["--connect", "race.example:4433"], options, error));
    options = PlayerOptions.init;
    assert(!parsePlayerOptions(["--principal", "alice"], options, error));
    options = PlayerOptions.init;
    assert(!parsePlayerOptions(["--connect", "race.example:4433", "--principal", "alice", "--new-game"],
        options, error));
}

unittest
{
    PlayerOptions options;
    EngineContext context = createPlayerContext(options, null, &registerLinkedProviders);
    assert(context !is null);
    scope (exit) context.destroy();

    ModuleResolution resolution = context.modules().resolve(sulfurUiModuleIdentifier);
    assert(resolution.status == ModuleActivationStatus.success);
    assert(resolution.initializationOrder ==
        [sulfurWindowModuleIdentifier, sulfurInputModuleIdentifier, sulfurUiModuleIdentifier]);
    resolution = context.modules().resolve(sulfurGraphicsModuleIdentifier);
    assert(resolution.status == ModuleActivationStatus.success);
    assert(resolution.initializationOrder ==
        [sulfurWindowModuleIdentifier, sulfurGraphicsModuleIdentifier]);
    ModuleDescriptor graphicsProvider;
    assert(context.modules().resolveCapabilityProvider(graphicsCapability, graphicsProvider) ==
        ModuleActivationStatus.success);
    assert(graphicsProvider.identifier == sulfurGraphicsModuleIdentifier);
    ModuleDescriptor sceneProvider;
    assert(context.modules().resolveCapabilityProvider(sceneCapability, sceneProvider) ==
        ModuleActivationStatus.success);
    assert(sceneProvider.identifier == sulfurSceneModuleIdentifier);

    ModuleDescriptor provider;
    assert(context.modules().resolveCapabilityProvider(windowCapability, provider) ==
        ModuleActivationStatus.success);
    assert(provider.identifier == sulfurWindowModuleIdentifier);
    assert(!context.modules().selectCapabilityProvider(windowCapability, sulfurUiModuleIdentifier));
}

unittest
{
    PlayerOptions options;
    options.headless = true;
    EngineContext context = createPlayerContext(options, null, &registerLinkedProviders);
    assert(context !is null);
    scope (exit) context.destroy();

    assert(context.modules().activateCapabilities(requestedCapabilities(options)) ==
        ModuleActivationStatus.success);
    assert(context.modules().activeModuleIdentifiers() == [sulfurSceneModuleIdentifier]);
    assert(context.modules().activateCapabilities([windowCapability]) ==
        ModuleActivationStatus.unsupportedExecutionEnvironment);
    assert(!context.modules().moduleIsActive(sulfurWindowModuleIdentifier));
}

// The headless Player's providers: scenes by default, and graphics for offscreen targets and scene
// presentation into them on request, with no window, input or UI provider registered.
unittest
{
    PlayerOptions options;
    options.headless = true;
    EngineContext context = createPlayerContext(options, null, &registerHeadlessProviders);
    assert(context !is null);
    scope (exit) context.destroy();

    assert(context.modules().findByCapability(windowCapability).length == 0);
    assert(context.modules().findByCapability(uiCapability).length == 0);
    assert(context.modules().activateCapabilities(requestedCapabilities(options)) ==
        ModuleActivationStatus.success);
    assert(context.modules().activeModuleIdentifiers() == [sulfurSceneModuleIdentifier]);

    assert(context.modules().activateCapabilities([graphicsCapability]) ==
        ModuleActivationStatus.success);
    GraphicsCapability graphics =
        cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
    assert(graphics !is null && !graphics.windowed());
    assert(context.modules().moduleIsActive(sulfurGraphicsModuleIdentifier));

    assert(context.modules().activateCapabilities([scenePresentationCapability]) ==
        ModuleActivationStatus.success);
    assert(context.modules().moduleIsActive(sulfurScenePresentationModuleIdentifier));
}

// P04: the Player opens a game database read-only, registers it, and fails clearly without one.
unittest
{
    string location = testDatabaseLocation("game");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertManifest(testGameManifest(), error), error);
    });
    scope (exit) rmdirRecurse(location);

    string error;
    {
        PlayerOptions options;
        options.headless = true;
        options.gamePath = location;
        GameDatabase game;
        assert(openGameDatabase(options.gamePath, null, game, error), error);
        assert(game.manifest.identifier == "bluelava.test.player.game");
        EngineContext context = createPlayerContext(options, game.manifest.title);
        assert(context !is null);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(context.resources().get(gameResourceProvider) !is null);
        assert(cast(CachedPrefabProvider) context.prefabs().currentProvider() !is null);
    }

    string[] arguments = ["--headless", "--frames", "2", "--game", location];
    PlayerOptions parsed;
    assert(parsePlayerOptions(arguments, parsed, error), error);
    assert(parsed.gamePath == location);
    assert(runPlayer(parsed) == 0);

    parsed.manifestIdentifier = "bluelava.test.player.absent";
    assert(runPlayer(parsed) == 1);
    parsed.manifestIdentifier = null;
    parsed.gamePath = buildPath(location, "missing");
    assert(runPlayer(parsed) == 1);
}

private ConfigurationSettingPolicy difficultyPolicy()
{
    ConfigurationSettingPolicy policy;
    policy.identifier = "game.difficulty";
    policy.displayName = "Difficulty";
    policy.description = "Test setting";
    policy.valueKind = PropertyValueKind.unsignedInteger;
    policy.defaultValue = PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 1, 0, null);
    policy.overridableScopes = [ConfigurationScope.officialContent, ConfigurationScope.userPreferences];
    return policy;
}

private ConfigurationLayer difficultyLayer(ConfigurationScope scopeLevel, string source, ulong value)
{
    ConfigurationLayer layer;
    layer.scopeLevel = scopeLevel;
    layer.sourceIdentifier = source;
    layer.entries = [ConfigurationEntry("game.difficulty",
        PropertyValue(PropertyValueKind.unsignedInteger, false, 0, value, 0, null))];
    return layer;
}

// P05: the manifest decides capabilities and settings; stored layers keep to their own scopes.
unittest
{
    assert(windowTitle(null) == defaultWindowTitle);
    assert(windowTitle("Game") == "Game");

    string content = testDatabaseLocation("configured");
    string preferences = testDatabaseLocation("preferences");
    string misplaced = testDatabaseLocation("misplaced");
    writeGameDatabase(content, (WardrobeResourceProvider builder) {
        string error;
        GameManifest manifest = testGameManifest();
        manifest.settings = [difficultyPolicy()];
        manifest.optionalCapabilities = [windowCapability];
        assert(builder.upsertManifest(manifest, error), error);
        assert(builder.upsertConfiguration(
            difficultyLayer(ConfigurationScope.officialContent, "official.balance", 2), error), error);
    });
    writeGameDatabase(preferences, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertConfiguration(
            difficultyLayer(ConfigurationScope.userPreferences, "user.profile", 3), error), error);
    });
    writeGameDatabase(misplaced, (WardrobeResourceProvider builder) {
        string error;
        GameManifest manifest = testGameManifest();
        manifest.settings = [difficultyPolicy()];
        assert(builder.upsertManifest(manifest, error), error);
        assert(builder.upsertConfiguration(
            difficultyLayer(ConfigurationScope.userPreferences, "user.smuggled", 3), error), error);
    });
    scope (exit)
    {
        rmdirRecurse(content);
        rmdirRecurse(preferences);
        rmdirRecurse(misplaced);
    }

    PlayerOptions options;
    options.headless = true;
    string error;
    {
        GameDatabase game;
        assert(openGameDatabase(content, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(applyGame(context, options, game, error), error);
        PropertyValue difficulty;
        ConfigurationScope winner;
        assert(context.configuration().resolve("game.difficulty", difficulty, winner));
        assert(difficulty.unsignedValue == 2 && winner == ConfigurationScope.officialContent);
        assert(context.modules().capabilityProvider(windowCapability) is null);
    }
    {
        options.userConfigPath = preferences;
        GameDatabase game;
        assert(openGameDatabase(content, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(applyGame(context, options, game, error), error);
        PropertyValue difficulty;
        ConfigurationScope winner;
        assert(context.configuration().resolve("game.difficulty", difficulty, winner));
        assert(difficulty.unsignedValue == 3 && winner == ConfigurationScope.userPreferences);
        options.userConfigPath = null;
    }
    {
        GameDatabase game;
        assert(openGameDatabase(misplaced, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(!applyGame(context, options, game, error));
        assert(error.indexOf("user.smuggled") >= 0, error);
    }

    string clientOnly = testDatabaseLocation("client-only");
    writeGameDatabase(clientOnly, (WardrobeResourceProvider builder) {
        string error;
        GameManifest manifest = testGameManifest();
        manifest.requiredCapabilities = [windowCapability];
        assert(builder.upsertManifest(manifest, error), error);
    });
    scope (exit) rmdirRecurse(clientOnly);
    PlayerOptions headlessGame;
    headlessGame.headless = true;
    headlessGame.frames = 1;
    headlessGame.gamePath = clientOnly;
    assert(runPlayer(headlessGame) == 1);
}

private Prefab beaconPrefab()
{
    PrefabEntityTemplate entity;
    entity.localId = "beacon";
    entity.name = "Beacon";
    entity.tags = ["startup"];
    Prefab prefab;
    prefab.identifier = "bluelava.test.player.beacon";
    prefab.displayName = "Beacon";
    prefab.entities = [entity];
    return prefab;
}

unittest
{
    import bluelava.core.configuration : settingWindowFullscreen, settingWindowWidth;
    import std.file : exists;
    import std.process : environment;

    version (Windows)
    {
        enum configVariable = "APPDATA";
    }
    else
    {
        enum configVariable = "XDG_CONFIG_HOME";
    }
    string configDirectory = testDatabaseLocation("automatic-user-config");
    string previousConfigDirectory = environment.get(configVariable, null);
    environment[configVariable] = configDirectory;
    scope (exit)
    {
        if (previousConfigDirectory is null)
        {
            environment.remove(configVariable);
        }
        else
        {
            environment[configVariable] = previousConfigDirectory;
        }
        if (exists(configDirectory))
        {
            rmdirRecurse(configDirectory);
        }
    }

    string content = testDatabaseLocation("automatic-user-config-game");
    scope (exit) rmdirRecurse(content);
    writeGameDatabase(content, (WardrobeResourceProvider builder) {
        string error;
        GameManifest manifest = testGameManifest();
        manifest.persistUserPreferences = true;
        manifest.requiredModules = ["bluelava.test.player.counting"];
        ConfigurationLayer defaults;
        defaults.sourceIdentifier = "game.window";
        defaults.entries = [ConfigurationEntry(settingWindowWidth,
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 960))];
        assert(builder.upsertConfiguration(defaults, error), error);
        manifest.settings = [difficultyPolicy()];
        assert(builder.upsertManifest(manifest, error), error);
    });

    PlayerOptions options;
    options.headless = true;
    foreach (restart; [false, true])
    {
        string error;
        GameDatabase game;
        assert(openGameDatabase(content, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        ulong widthAtActivation;
        auto probe = countingDescriptor(null);
        probe.instanceFactory = () {
            PropertyValue width;
            assert(context.configuration().get(settingWindowWidth, width));
            widthAtActivation = width.unsignedValue;
            return cast(EngineModule) new CountingDomainModule();
        };
        assert(context.modules().registerDescriptor(probe) == ModuleRegistrationStatus.success);
        assert(applyGame(context, options, game, error), error);
        assert(widthAtActivation == (restart ? 1440 : 960));
        auto configuration = context.configuration();
        assert(exists(buildPath(configDirectory, "bluelava", game.manifest.identifier, "preferences")));

        if (!restart)
        {
            auto difficulty = PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 5);
            auto fullscreen = PropertyValue(PropertyValueKind.boolean, true);
            assert(configuration.stageUserPreference("game.difficulty", difficulty) == ManifestStatus.success);
            assert(configuration.stageUserPreference(settingWindowFullscreen, fullscreen) == ManifestStatus.success);
            assert(configuration.stageUserPreference(settingWindowWidth,
                PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 1440)) == ManifestStatus.success);
            auto applied = configuration.applyPendingChanges();
            assert(applied.ok() && applied.persisted, applied.persistenceError);
        }
        else
        {
            PropertyValue difficulty, fullscreen;
            assert(configuration.get("game.difficulty", difficulty) && difficulty.unsignedValue == 5);
            assert(configuration.get(settingWindowFullscreen, fullscreen) && fullscreen.booleanValue);
        }
    }
}

private GameManifest startupGameManifest()
{
    GameManifest manifest = testGameManifest();
    DomainConfig world;
    world.identifier = "bluelava.test.player.world";
    world.name = "World";
    world.description = "Startup domain";
    world.stepMode = DomainStepMode.fixed;
    world.fixedDeltaNanoseconds = 16_666_667;
    manifest.startupDomains = [world];
    manifest.startupInstances = [StartupPrefabInstance(world.identifier, beaconPrefab().identifier)];
    return manifest;
}

// P08: startup domains and their prefab instances come from the game database.
unittest
{
    string location = testDatabaseLocation("startup");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertManifest(startupGameManifest(), error), error);
        assert(builder.upsertPrefab(beaconPrefab(), error), error);
    });
    scope (exit) rmdirRecurse(location);

    PlayerOptions options;
    options.headless = true;
    string error;
    GameDatabase game;
    assert(openGameDatabase(location, null, game, error), error);
    assert(game.manifest.startupInstances.length == 1);
    EngineContext context = createPlayerContext(options, game.manifest.title);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);

    Domain world;
    assert(context.domains().lookup("bluelava.test.player.world", world));
    Entity[] entities = world.entities().enumerate();
    assert(entities.length == 1 && entities[0].name() == "Beacon");

    string missing = testDatabaseLocation("startup-missing");
    writeGameDatabase(missing, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertManifest(startupGameManifest(), error), error);
    });
    scope (exit) rmdirRecurse(missing);
    PlayerOptions missingPrefab;
    missingPrefab.headless = true;
    missingPrefab.frames = 1;
    missingPrefab.gamePath = missing;
    assert(runPlayer(missingPrefab) == 1);

    // The failure names the domain, the prefab, its record in the game database and the cause.
    {
        GameDatabase missingGame;
        assert(openGameDatabase(missing, null, missingGame, error), error);
        EngineContext missingContext = createPlayerContext(missingPrefab, missingGame.manifest.title);
        scope (exit) missingContext.destroy();
        assert(adoptGameDatabase(missingContext, missingGame, error), error);
        assert(!applyGame(missingContext, missingPrefab, missingGame, error));
        assert(error.indexOf("'bluelava.test.player.world'") >= 0, error);
        assert(error.indexOf("'bluelava.test.player.beacon'") >= 0, error);
        assert(error.indexOf("'@prefab:bluelava.test.player.beacon'") >= 0, error);
        assert(error.indexOf(missing) >= 0, error);
        assert(error.indexOf("prefabNotFound") >= 0, error);
    }
}

/// The path of one of the test's data files, which a manifest lists on Windows PCs without symbolic links.
private string runfilePath(string relative)
{
    import core.stdc.stdlib : getenv;
    import std.file : exists, isFile, readText, thisExePath;
    import std.path : absolutePath;
    import std.process : environment;
    import std.string : fromStringz, lineSplitter, replace, strip;

    string candidate;
    const(char)* sourceDirectory = getenv("TEST_SRCDIR");
    const(char)* workspace = getenv("TEST_WORKSPACE");
    if (sourceDirectory !is null && workspace !is null)
        candidate = buildPath(sourceDirectory.fromStringz.idup, workspace.fromStringz.idup,
            relative);
    else
        candidate = "bazel-bin/" ~ relative;
    if (exists(candidate) && isFile(candidate))
        return absolutePath(candidate);

    string[] manifests;
    string envManifest = environment.get("RUNFILES_MANIFEST_FILE", "");
    if (envManifest.length != 0)
        manifests ~= envManifest;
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
                continue;
            foreach (line; readText(manifest).lineSplitter)
            {
                ptrdiff_t separator = line.indexOf(' ');
                if (separator <= 0)
                    continue;
                string key = line[0 .. separator].replace("\\", "/");
                string target = line[separator + 1 .. $].strip;
                if ((key == relative || key == "_main/" ~ relative) &&
                    exists(target) && isFile(target))
                    return absolutePath(target);
            }
        }
        catch (Exception)
        {
        }
    }
    return candidate;
}

// P09: native modules load from the filesystem or from the game database, and failures stop the Player.
unittest
{
    import std.file : read;

    string modulePath = runfilePath(nativeFixtureName);
    string error;
    {
        PlayerOptions options;
        options.headless = true;
        options.modulePaths = [modulePath];
        EngineContext context = createPlayerContext(options);
        scope (exit) context.destroy();
        assert(registerNativeModules(context, options, null, ExecutionTrustPolicy.standard(), error),
            error);
        ModuleDescriptor descriptor;
        assert(context.modules().lookup("bluelava.test.native-c", descriptor));
        assert(descriptor.providedCapabilities == ["native-test"]);
    }

    PlayerOptions fromPath;
    fromPath.headless = true;
    fromPath.frames = 2;
    fromPath.modulePaths = [modulePath];
    fromPath.capabilities = ["native-test"];
    assert(runPlayer(fromPath) == 0);
    fromPath.modulePaths = [modulePath ~ ".missing"];
    assert(runPlayer(fromPath) == 1);

    immutable(ubyte)[] moduleBytes = cast(immutable(ubyte)[]) read(modulePath);
    string location = testDatabaseLocation("modules");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        GameManifest manifest = testGameManifest();
        manifest.requiredCapabilities = ["native-test"];
        assert(builder.upsertManifest(manifest, error), error);
        assert(builder.upsertNativeModule("bluelava.test.native-c", moduleBytes, error), error);
    });
    scope (exit) rmdirRecurse(location);
    {
        PlayerOptions options;
        options.headless = true;
        GameDatabase game;
        assert(openGameDatabase(location, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(registerNativeModules(context, options, &game, ExecutionTrustPolicy.standard(), error),
            error);
        assert(applyGame(context, options, game, error), error);
        assert(context.modules().moduleIsActive("bluelava.test.native-c"));
    }
    {
        // A policy that does not trust the game's content leaves its native module unloaded, so the
        // manifest's required capability has no provider.
        PlayerOptions options;
        options.headless = true;
        GameDatabase game;
        assert(openGameDatabase(location, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        ExecutionTrustPolicy untrusted;
        assert(registerNativeModules(context, options, &game, untrusted, error), error);
        ModuleDescriptor ignored;
        assert(!context.modules().lookup("bluelava.test.native-c", ignored));
        assert(!applyGame(context, options, game, error));

        PlayerOptions explicitModule;
        explicitModule.headless = true;
        explicitModule.modulePaths = [modulePath];
        assert(!registerNativeModules(context, explicitModule, null, untrusted, error));
        assert(error.indexOf("not permitted") >= 0, error);
    }
    PlayerOptions fromGame;
    fromGame.headless = true;
    fromGame.frames = 2;
    fromGame.gamePath = location;
    assert(runPlayer(fromGame) == 0);

    string corrupt = testDatabaseLocation("corrupt-module");
    writeGameDatabase(corrupt, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertManifest(testGameManifest(), error), error);
        assert(builder.upsertNativeModule("bluelava.test.corrupt", [1, 2, 3, 4], error), error);
    });
    scope (exit) rmdirRecurse(corrupt);
    {
        PlayerOptions options;
        options.headless = true;
        GameDatabase game;
        assert(openGameDatabase(corrupt, null, game, error), error);
        EngineContext context = createPlayerContext(options, game.manifest.title);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(!registerNativeModules(context, options, &game, ExecutionTrustPolicy.standard(), error));
        assert(error.indexOf("bluelava.test.corrupt") >= 0, error);
    }
}

private final class CountingDomainModule : EngineModule, DomainModule
{
    ulong fixedUpdates;
    ulong failAfter;
    bool stopped;

    bool initializeDomain(void* domain) { return true; }
    bool startDomain(void* domain) { return true; }
    bool pauseDomain(void* domain) { return true; }
    bool resumeDomain(void* domain) { return true; }
    bool stopDomain(void* domain) { stopped = true; return true; }
    void destroyDomain(void* domain) {}
    bool variableUpdateDomain(void* domain, ulong deltaNanoseconds) { return true; }

    bool fixedUpdateDomain(void* domain, ulong deltaNanoseconds)
    {
        ++fixedUpdates;
        return failAfter == 0 || fixedUpdates < failAfter;
    }
}

private ModuleDescriptor countingDescriptor(CountingDomainModule instance)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.player.counting";
    descriptor.displayName = "Counting";
    descriptor.description = "Counts authoritative fixed updates.";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.instanceFactory = () => cast(EngineModule) instance;
    return descriptor;
}

// P10: the Player starts startup domains, Sulfur's runtime advances them, and they stop on exit.
unittest
{
    PlayerOptions options;
    options.headless = true;
    options.frames = 4;
    GameManifest manifest = startupGameManifest();
    manifest.startupInstances = null;
    manifest.requiredModules = ["bluelava.test.player.counting"];

    {
        auto counting = new CountingDomainModule();
        EngineContext context = createPlayerContext(options);
        scope (exit) context.destroy();
        ModuleRegistrationStatus registered = context.modules().registerDescriptor(countingDescriptor(counting));
        assert(registered == ModuleRegistrationStatus.success);
        assert(context.applyManifest(manifest) == ManifestStatus.success);
        assert(runLocalAuthority(context, options, manifest) == 0);
        Domain world;
        assert(context.domains().lookup("bluelava.test.player.world", world));
        assert(counting.fixedUpdates >= 1);
        assert(world.elapsedSimulationNanoseconds() > 0);
        assert(world.state() == DomainLifecycleState.stopped && counting.stopped);
    }
    {
        auto failing = new CountingDomainModule();
        failing.failAfter = 1;
        options.frames = 8;
        EngineContext context = createPlayerContext(options);
        scope (exit) context.destroy();
        ModuleRegistrationStatus registered = context.modules().registerDescriptor(countingDescriptor(failing));
        assert(registered == ModuleRegistrationStatus.success);
        assert(context.applyManifest(manifest) == ManifestStatus.success);
        assert(runLocalAuthority(context, options, manifest) == 1);
        assert(failing.fixedUpdates >= 1);
    }

    string location = testDatabaseLocation("authority");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertManifest(startupGameManifest(), error), error);
        assert(builder.upsertPrefab(beaconPrefab(), error), error);
    });
    scope (exit) rmdirRecurse(location);
    PlayerOptions game;
    game.headless = true;
    game.frames = 3;
    game.gamePath = location;
    assert(runPlayer(game) == 0);
}

// Built-in resources: Blue Lava's icon is the default, the manifest supplies a game's icon, and the
// resources resolve from the Bazel runfiles whatever the working directory is.
unittest
{
    PlayerOptions options;
    string error;
    assert(parsePlayerOptions(["--resources", "/opt/res"], options, error), error);
    assert(options.resourceRoot == "/opt/res");
    assert(!parsePlayerOptions(["--resources"], options, error));

    assert(defaultWindowIcon == builtinBrandingIcon);
    assert(windowIcon(null) == builtinBrandingIcon);
    assert(windowIcon("game://@asset:icon.png") == "game://@asset:icon.png");

    string original = getcwd();
    chdir(tempDir());
    scope (exit) chdir(original);

    PlayerOptions headless;
    headless.headless = true;
    EngineContext context = createPlayerContext(headless);
    assert(context !is null);
    scope (exit) context.destroy();
    BuiltinResourceRoot root;
    assert(locateBuiltinResources(headless, root, error), error);
    assert(root.mode == BuiltinResourceMode.development);
    assert(root.isFound());
    assert(registerBuiltinResources(context, root, error), error);
    assert(context.resources().get(builtinResourceProvider) !is null);
    assert(!registerBuiltinResources(context, root, error));

    foreach (identifier; [builtinBrandingIcon, builtinBrandingLogo])
    {
        ResourceHandle encoded;
        assert(context.resourceCache().acquireBytes(identifier, encoded) == SULFUR_STATUS_SUCCESS,
            identifier);
        sulfur_image* image;
        assert(sulfur_image_decode_memory(encoded.bytes().ptr, encoded.bytes().length, 0, 0, &image) ==
            SULFUR_STATUS_SUCCESS, identifier);
        sulfur_image_information info;
        assert(sulfur_image_get_information(image, &info) == SULFUR_STATUS_SUCCESS);
        assert(info.width > 0 && info.height > 0);
        sulfur_image_destroy(image);
    }
}

// A resources directory given explicitly must exist; headless play never loads graphical resources.
unittest
{
    PlayerOptions missing;
    missing.headless = true;
    missing.frames = 1;
    missing.resourceRoot = buildPath(tempDir(), "bluelava-player-no-such-resources");
    assert(runPlayer(missing) == 1);

    string empty = testDatabaseLocation("empty-resources");
    mkdirRecurse(empty);
    scope (exit) rmdirRecurse(empty);
    PlayerOptions headless;
    headless.headless = true;
    headless.frames = 1;
    headless.resourceRoot = empty;
    assert(runPlayer(headless, &registerHeadlessProviders) == 0);
}

// Trust tiers: stored per-mod and per-document authorizations come from the user preferences
// database, and --allow-mod, --deny-mod and --no-scripts override them.
unittest
{
    PlayerOptions options;
    string error;
    assert(parsePlayerOptions(["--allow-mod", "example.mod", "--deny-mod", "other.mod", "--no-scripts"],
        options, error), error);
    assert(options.allowedMods == ["example.mod"] && options.deniedMods == ["other.mod"]);
    assert(options.noScripts);
    assert(!parsePlayerOptions(["--allow-mod", ""], options, error));

    string preferences = testDatabaseLocation("authorizations");
    writeGameDatabase(preferences, (WardrobeResourceProvider builder) {
        string error;
        assert(builder.upsertAuthorization(ExecutionAuthorization(TrustTier.publicMod,
            ExecutableKind.nativeModule, "stored.mod", true), error), error);
        assert(builder.upsertAuthorization(ExecutionAuthorization(TrustTier.embeddedDocument,
            ExecutableKind.script, everyOrigin, false), error), error);
        assert(!builder.upsertAuthorization(ExecutionAuthorization(TrustTier.firstParty,
            ExecutableKind.nativeModule, "game", true), error));
        assert(!builder.upsertAuthorization(ExecutionAuthorization(TrustTier.embeddedDocument,
            ExecutableKind.nativeModule, everyOrigin, true), error));
    });
    scope (exit) rmdirRecurse(preferences);

    NativeModuleCandidate storedMod = NativeModuleCandidate(NativeModuleSource.communityModification,
        "stored.mod", "@module:stored");
    NativeModuleCandidate cliMod = NativeModuleCandidate(NativeModuleSource.communityModification,
        "cli.mod", "@module:cli");
    string reason;
    {
        PlayerOptions withPreferences;
        withPreferences.userConfigPath = preferences;
        ExecutionTrustPolicy policy;
        assert(playerTrustPolicy(withPreferences, policy, error), error);
        assert(policy.permitsNativeModule(storedMod, reason), reason);
        assert(!policy.permitsModScripts("stored.mod", reason));
        assert(!policy.permitsNativeModule(cliMod, reason));
        assert(!policy.permitsDocumentScripts("@asset:scene.x3d", reason));
    }
    {
        PlayerOptions overridden;
        overridden.userConfigPath = preferences;
        overridden.allowedMods = ["cli.mod", "stored.mod"];
        overridden.deniedMods = ["stored.mod"];
        ExecutionTrustPolicy policy;
        assert(playerTrustPolicy(overridden, policy, error), error);
        assert(!policy.permitsNativeModule(storedMod, reason));
        assert(policy.permitsNativeModule(cliMod, reason), reason);
        assert(policy.permitsModScripts("cli.mod", reason), reason);
    }
    {
        PlayerOptions defaults;
        ExecutionTrustPolicy policy;
        assert(playerTrustPolicy(defaults, policy, error), error);
        assert(policy.permitsDocumentScripts("@asset:scene.x3d", reason), reason);
        defaults.noScripts = true;
        assert(playerTrustPolicy(defaults, policy, error), error);
        assert(!policy.permitsDocumentScripts("@asset:scene.x3d", reason));
    }
    {
        PlayerOptions missing;
        missing.userConfigPath = preferences ~ ".missing";
        ExecutionTrustPolicy policy;
        assert(!playerTrustPolicy(missing, policy, error));
        assert(error.indexOf(missing.userConfigPath) >= 0, error);
    }
}

private enum scriptFixtureSurface = "test.counter";

private final class ScriptFixtureProvider : EngineModule, ScriptBindingProvider
{
    ScriptBindings scriptBindings(const ScriptingConfig configuration)
    {
        ScriptFunction count = ScriptFunction(ScriptApiSurface.core, "fixture_count",
            new ScriptSignature([], SULFUR_EMBED_I64),
            &scriptCallTrampoline!(ScriptFixtureProvider, "count", "fixture_count"), cast(void*) this);
        count.namedSurface = scriptFixtureSurface;
        ScriptFunction report = ScriptFunction(ScriptApiSurface.core, "fixture_report",
            new ScriptSignature([SULFUR_EMBED_I64]),
            &scriptCallTrampoline!(ScriptFixtureProvider, "report", "fixture_report"), cast(void*) this);
        report.namedSurface = scriptFixtureSurface;
        return ScriptBindings([count, report]);
    }

    /// What scripts reported, always on the engine's thread.
    long[] reports;

    sulfur_status report(ref ScriptCall call)
    {
        import core.thread : thread_isMainThread;

        long value;
        if (!call.expectArguments(1) || !call.integer(0, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (!thread_isMainThread())
            return call.failRuntime("called away from the engine's thread");
        reports ~= value;
        return call.returnNothing();
    }

    sulfur_status count(ref ScriptCall call)
    {
        return call.expectArguments(0) ? call.returnInteger(17) : SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

private ModuleRegistrationStatus registerScriptingTestProviders(EngineContext context,
    const PlayerOptions options, WindowRequest window)
{
    auto linked = registerHeadlessProviders(context, options, window);
    if (linked != ModuleRegistrationStatus.success)
    {
        return linked;
    }
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.script-provider";
    descriptor.displayName = "Test gameplay binding";
    descriptor.description = "Exposes a separately granted scripting surface";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.providedCapabilities = ["bluelava.test.script-fixture"];
    descriptor.instanceFactory = () => new ScriptFixtureProvider();
    return context.modules().registerDescriptor(descriptor);
}

unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition, ScriptSystemDefinition;
    import bluelava.core.system : SystemExecutionMode;
    import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;

    string location = testDatabaseLocation("gameplay-scripts");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        auto manifest = startupGameManifest();
        manifest.scripts = ["@script:game"];
        manifest.requiredCapabilities = ["bluelava.test.script-fixture"];
        ConfigurationSettingPolicy fixtureGrant;
        fixtureGrant.identifier = scriptingApiSettingPrefix ~ scriptFixtureSurface;
        fixtureGrant.valueKind = PropertyValueKind.boolean;
        fixtureGrant.defaultValue = PropertyValue(PropertyValueKind.boolean, true);
        manifest.settings = [fixtureGrant];
        manifest.startupDomains[0].scripts = ["@script:world", "@script:wasm", "@script:wasm.event"];
        manifest.startupDomains[0].stepMode = DomainStepMode.manual;
        auto prefab = beaconPrefab();
        prefab.entities[0].scripts = ["@script:beacon"];
        assert(builder.upsertManifest(manifest, error), error);
        assert(builder.upsertPrefab(prefab, error), error);

        ConfigurationLayer settings;
        settings.sourceIdentifier = "scripts";
        foreach (setting; ["language.javascript", "language.webassembly", "api.core", "api.domain", "api.entity",
            "api.event", "api.system", "api.resource"])
        {
            settings.entries ~= ConfigurationEntry("scripting." ~ setting,
                PropertyValue(PropertyValueKind.boolean, true));
        }
        assert(builder.upsertConfiguration(settings, error), error);

        void addScript(string identifier, ScriptApiSurface[] surfaces, string code)
        {
            ScriptDefinition definition;
            definition.identifier = identifier;
            definition.resource = "@resource:" ~ identifier ~ ".js";
            definition.language = "javascript";
            definition.requiredSurfaces = surfaces;
            definition.entryPoints.initialize = "initialize";
            if (identifier == "game")
            {
                definition.requiredNamedSurfaces = [scriptFixtureSurface];
            }
            if (identifier == "world")
            {
                definition.resources = ["game://@resource:world.js"];
                definition.entryPoints.pause = "pause";
                definition.entryPoints.resume = "resume";
                definition.entryPoints.destroy = "destroy";
                definition.configuration = [ConfigurationEntry("name",
                    PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "world"))];
            }
            assert(builder.upsertScriptDefinition(definition, error), error);
            assert(builder.upsertResource(ResourceId(definition.resource), cast(const(ubyte)[]) code,
                ResourceMetadata.init, error), error);
        }

        addScript("game", [ScriptApiSurface.domain, ScriptApiSurface.entity], `
            function initialize() {
                bluelava.entity_create(bluelava.domain_at(0));
                return typeof bluelava.resource_bytes === "undefined" && bluelava.fixture_count() === 17;
            }
        `);
        addScript("world", [ScriptApiSurface.core, ScriptApiSurface.entity, ScriptApiSurface.event,
            ScriptApiSurface.system, ScriptApiSurface.resource], `
            let observed = 0;
            function onEntity(event) {
                if (event.kind === "created") ++observed;
            }
            function tick(domain, delta) {
                return typeof bluelava.system_register === "undefined" && delta > 0;
            }
            function initialize(domain) {
                if (bluelava.script_config("name") !== "world") return false;
                if (typeof bluelava.fixture_count !== "undefined") return false;
                if (bluelava.resource_version("game://@resource:world.js") <= 0) return false;
                try { bluelava.resource_bytes("game://@resource:game.js"); return false; }
                catch (error) {}
                bluelava.event_on("entity_lifecycle", "onEntity");
                bluelava.system_register(domain, "test.script.parallel", "update", "tick",
                    {parallel: true, workEstimate: 1048576});
            }
            function pause(domain) { bluelava.entity_create(domain); }
            function resume(domain) { return observed > 0; }
            function destroy(domain) { bluelava.entity_create(domain); }
        `);
        addScript("beacon", [ScriptApiSurface.entity], `
            function initialize(domain, entity) {
                return bluelava.entity_name(domain, entity) === "Beacon";
            }
        `);

        ScriptDefinition wasm;
        wasm.identifier = "wasm";
        wasm.language = "webassembly";
        wasm.compiled = true;
        wasm.resource = "@resource:spawn.wasm";
        wasm.requiredSurfaces = [ScriptApiSurface.entity, ScriptApiSurface.system];
        ScriptSystemDefinition system;
        system.descriptor.identifier = "test.script.wasm";
        system.descriptor.displayName = system.descriptor.identifier;
        system.descriptor.executionMode = SystemExecutionMode.parallel;
        system.descriptor.workEstimate = 1_048_576;
        system.entryPoint = "spawn";
        wasm.systems = [system];
        assert(builder.upsertScriptDefinition(wasm, error), error);
        immutable(ubyte)[] artifact = [
            0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0b, 0x02, 0x60,
            0x01, 0x7e, 0x01, 0x7e, 0x60, 0x02, 0x7e, 0x7e, 0x00, 0x02, 0x1a, 0x01,
            0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0d, 0x65, 0x6e,
            0x74, 0x69, 0x74, 0x79, 0x5f, 0x63, 0x72, 0x65, 0x61, 0x74, 0x65, 0x00,
            0x00, 0x03, 0x02, 0x01, 0x01, 0x07, 0x09, 0x01, 0x05, 0x73, 0x70, 0x61,
            0x77, 0x6e, 0x00, 0x01, 0x0a, 0x09, 0x01, 0x07, 0x00, 0x20, 0x00, 0x10,
            0x00, 0x1a, 0x0b,
        ];
        assert(builder.upsertResource(ResourceId(wasm.resource), artifact, ResourceMetadata.init, error), error);

        ScriptDefinition listener;
        listener.identifier = "wasm.event";
        listener.language = "webassembly";
        listener.compiled = true;
        listener.resource = "@resource:listener.wasm";
        listener.requiredSurfaces = [ScriptApiSurface.event];
        listener.entryPoints.initialize = "setup";
        listener.entryPoints.resume = "verify";
        assert(builder.upsertScriptDefinition(listener, error), error);
        immutable(ubyte)[] eventArtifact = [
            0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x1a, 0x04, 0x60,
            0x04, 0x7f, 0x7f, 0x7f, 0x7f, 0x01, 0x7e, 0x60, 0x03, 0x7e, 0x7f, 0x7f,
            0x01, 0x7e, 0x60, 0x03, 0x7e, 0x7e, 0x7e, 0x00, 0x60, 0x01, 0x7e, 0x00,
            0x02, 0x35, 0x02, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61,
            0x0f, 0x65, 0x76, 0x65, 0x6e, 0x74, 0x5f, 0x6f, 0x6e, 0x5f, 0x68, 0x61,
            0x6e, 0x64, 0x6c, 0x65, 0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c,
            0x61, 0x76, 0x61, 0x0d, 0x65, 0x76, 0x65, 0x6e, 0x74, 0x5f, 0x69, 0x6e,
            0x74, 0x65, 0x67, 0x65, 0x72, 0x00, 0x01, 0x03, 0x04, 0x03, 0x02, 0x03,
            0x02, 0x05, 0x03, 0x01, 0x00, 0x01, 0x06, 0x06, 0x01, 0x7e, 0x01, 0x42,
            0x00, 0x0b, 0x07, 0x1c, 0x03, 0x05, 0x73, 0x65, 0x74, 0x75, 0x70, 0x00,
            0x02, 0x07, 0x72, 0x65, 0x63, 0x65, 0x69, 0x76, 0x65, 0x00, 0x03, 0x06,
            0x76, 0x65, 0x72, 0x69, 0x66, 0x79, 0x00, 0x04, 0x0a, 0x26, 0x03, 0x0d,
            0x00, 0x41, 0x00, 0x41, 0x10, 0x41, 0x20, 0x41, 0x07, 0x10, 0x00, 0x1a,
            0x0b, 0x0c, 0x00, 0x20, 0x00, 0x41, 0x30, 0x41, 0x06, 0x10, 0x01, 0x24,
            0x00, 0x0b, 0x09, 0x00, 0x23, 0x00, 0x50, 0x04, 0x40, 0x00, 0x0b, 0x0b,
            0x0b, 0x2d, 0x03, 0x00, 0x41, 0x00, 0x0b, 0x10, 0x65, 0x6e, 0x74, 0x69,
            0x74, 0x79, 0x5f, 0x6c, 0x69, 0x66, 0x65, 0x63, 0x79, 0x63, 0x6c, 0x65,
            0x00, 0x41, 0x20, 0x0b, 0x07, 0x72, 0x65, 0x63, 0x65, 0x69, 0x76, 0x65,
            0x00, 0x41, 0x30, 0x0b, 0x06, 0x65, 0x6e, 0x74, 0x69, 0x74, 0x79,
        ];
        assert(builder.upsertResource(ResourceId(listener.resource), eventArtifact, ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    PlayerOptions options;
    options.headless = true;
    options.gamePath = location;
    options.frames = 2;
    assert(runPlayer(options, &registerScriptingTestProviders) == 0);

    string error;
    GameDatabase game;
    assert(openGameDatabase(location, null, game, error), error);
    auto context = createPlayerContext(options, null, &registerScriptingTestProviders);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);
    GameplayScripting scripting;
    assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
    Domain domain;
    assert(context.domains().lookup(game.manifest.startupDomains[0].identifier, domain));
    assert(domain.entities().count() == 2, format("entities %s scripts %s", domain.entities().count(), game.manifest.scripts));
    assert(domain.start() == DomainStatus.success, scripting.error());
    assert(domain.advanceManual(100) == 100);
    assert(domain.lastStatus() == DomainStatus.success, scripting.error());
    assert(domain.pause() == DomainStatus.success, scripting.error());
    assert(domain.advanceManual(100) == 0);
    assert(domain.resume() == DomainStatus.success, scripting.error());
    assert(domain.setStepMode(DomainStepMode.variable) == DomainStatus.success);
    assert(domain.advanceRealTime(16_666_667) == 16_666_667);
    assert(domain.lastStatus() == DomainStatus.success, scripting.error());
    assert(domain.stop() == DomainStatus.success, scripting.error());
    assert(domain.entities().count() == 6);
    assert(context.modules().deactivateModule(gameplayScriptingModuleIdentifier) == ModuleActivationStatus.success);
}

// A development run stops a starter callback at a breakpoint, steps through it and leaves its permissions alone.
unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.player.development.debugger : ScriptStep;
    import std.conv : to;
    import bluelava.player.development.session : developmentOverlayFactory, DevelopmentRequest, DevelopmentSession,
        DevelopmentView;

    static final class View : DevelopmentView
    {
        size_t stops;
        void delegate() held;
        void refresh() {}
        void scriptStopped() { ++stops; }
        void drawHeld() { held(); }
        void close() {}
    }
    static View view;
    view = new View;
    developmentOverlayFactory = (EngineContext, DevelopmentSession, out string) => cast(DevelopmentView) view;
    scope (exit) developmentOverlayFactory = null;

    string location = testDatabaseLocation("debugged-gameplay");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        auto manifest = startupGameManifest();
        manifest.startupDomains[0].scripts = ["@script:starter"];
        manifest.startupDomains[0].stepMode = DomainStepMode.manual;
        manifest.startupInstances = null;
        assert(builder.upsertManifest(manifest, error), error);
        ConfigurationLayer settings;
        settings.sourceIdentifier = "scripts";
        foreach (setting; ["language.javascript", "api.domain"])
            settings.entries ~= ConfigurationEntry("scripting." ~ setting,
                PropertyValue(PropertyValueKind.boolean, true));
        assert(builder.upsertConfiguration(settings, error), error);
        ScriptDefinition script;
        script.identifier = "starter";
        script.resource = "@resource:starter.js";
        script.language = "javascript";
        script.requiredSurfaces = [ScriptApiSurface.domain];
        script.entryPoints.update = "update";
        assert(builder.upsertScriptDefinition(script, error), error);
        assert(builder.upsertResource(ResourceId(script.resource), cast(immutable(ubyte)[]) (
            "let count = 0;\n" ~
            "function add(amount) {\n" ~
            "    const next = count + amount;\n" ~
            "    count = next;\n" ~
            "}\n" ~
            "function update() {\n" ~
            "    if (typeof bluelava.entity_create !== 'undefined') throw new Error('granted');\n" ~
            "    add(2);\n" ~
            "    return true;\n" ~
            "}\n"), ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    PlayerOptions options;
    options.headless = true;
    options.gamePath = location;
    DevelopmentRequest request;
    request.overlay = true;
    auto session = new DevelopmentSession(request);
    string error;
    GameDatabase game;
    assert(openGameDatabase(location, null, game, error), error);
    auto context = createPlayerContext(options, null, &registerScriptingTestProviders, null,
        BuiltinResourceMode.development, session);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);
    assert(session.attach(context, "debugged", error), error);
    scope (exit) session.finish();
    GameplayScripting scripting;
    assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
    Domain domain;
    assert(context.domains().lookup(game.manifest.startupDomains[0].identifier, domain));
    assert(domain.start() == DomainStatus.success, scripting.error());

    auto debugger = session.scripts();
    assert(debugger.loadedPrograms().length == 1 && debugger.loadedPrograms()[0].supported());
    const string program = debugger.loadedPrograms()[0].resource;
    assert(program == "game://@resource:starter.js", program);
    assert(debugger.setBreakpoint(program, 8, true) == 8);

    string[] visited;
    ScriptStep[] steps = [ScriptStep.into, ScriptStep.over, ScriptStep.over, ScriptStep.resume];
    view.held = {
        auto stop = &debugger.stop();
        string place = stop.line.to!string;
        foreach (frame; stop.stack)
            place ~= " " ~ frame.functionName;
        foreach (variable; stop.locals)
            place ~= " " ~ variable.name ~ "=" ~ variable.value;
        foreach (variable; stop.script)
            place ~= " " ~ variable.name ~ ":" ~ variable.value;
        visited ~= place;
        assert(!session.stepSimulation());
        session.continueScript(steps[0]);
        steps = steps[1 .. $];
    };
    assert(domain.advanceManual(100) == 100);
    assert(domain.lastStatus() == DomainStatus.success, scripting.error());
    assert(visited == ["8 update count:0", "3 add update amount=2 count:0", "4 add update amount=2 next=2 count:0",
        "9 update count:2"], visited.to!string);
    assert(view.stops == 4 && !debugger.stopped());

    // Without the breakpoint the script runs through, and closing at one lets it finish.
    assert(debugger.setBreakpoint(program, 8, false) == 8);
    assert(domain.advanceManual(100) == 100 && visited.length == 4);
    assert(debugger.setBreakpoint(program, 4, true) == 4);
    view.held = { session.letGo(); };
    assert(domain.advanceManual(100) == 100 && domain.lastStatus() == DomainStatus.success, scripting.error());
    assert(view.stops == 5 && !debugger.stopped());
}

unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition, ScriptSystemDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.core.system : SystemExecutionMode, SystemPhase;

    string location = testDatabaseLocation("sandboxed-gameplay");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        ScriptDefinition script;
        script.identifier = "mod";
        script.language = "javascript";
        script.resource = "@resource:mod.js";
        script.requiredSurfaces = [ScriptApiSurface.entity, ScriptApiSurface.domain, ScriptApiSurface.system];
        script.entryPoints.initialize = "initialize";
        ScriptSystemDefinition system;
        system.descriptor.identifier = "sandboxed.spawn";
        system.descriptor.displayName = system.descriptor.identifier;
        system.descriptor.phase = SystemPhase.fixedUpdate;
        system.descriptor.executionMode = SystemExecutionMode.parallel;
        system.descriptor.workEstimate = 1_048_576;
        system.entryPoint = "spawn";
        script.systems = [system];
        system.descriptor.identifier = "sandboxed.spawn.second";
        system.descriptor.displayName = system.descriptor.identifier;
        script.systems ~= system;
        assert(builder.upsertScriptDefinition(script, error), error);
        const string source = `
            function initialize() {
                return typeof bluelava.resource_bytes === "undefined";
            }
            function spawn(domain, delta) {
                bluelava.entity_create(domain);
            }
        `;
        assert(builder.upsertResource(ResourceId(script.resource), cast(const(ubyte)[]) source,
            ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    foreach (authorized; [false, true])
    {
        auto context = EngineContext.create();
        scope (exit) context.destroy();
        string error;
        auto provider = WardrobeResourceProvider.open(location, WARDROBE_READ_ONLY, error);
        assert(provider !is null, error);
        assert(context.resources().add("mod", provider));
        context.contentTrust().recordProviderOrigin("mod",
            ContentOrigin(NativeModuleSource.communityModification, "local.mod", false));
        if (authorized)
        {
            auto policy = ExecutionTrustPolicy.standard();
            policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.script, "local.mod", true));
            context.contentTrust().setPolicy(policy);
        }

        auto manifest = startupGameManifest();
        manifest.startupInstances = null;
        manifest.startupDomains[0].scripts = ["mod://@script:mod"];
        assert(context.applyManifest(manifest) == ManifestStatus.success);
        ConfigurationLayer settings;
        settings.sourceIdentifier = "installed";
        foreach (setting; ["language.javascript", "api.domain", "api.entity", "api.system"])
        {
            settings.entries ~= ConfigurationEntry("scripting." ~ setting,
                PropertyValue(PropertyValueKind.boolean, true));
        }
        assert(context.configuration().applyLayer(settings) == ManifestStatus.success);

        GameplayScripting scripting;
        bool started = GameplayScripting.start(context, manifest, gameResourceProvider, scripting, error);
        Domain domain;
        assert(context.domains().lookup(manifest.startupDomains[0].identifier, domain));
        assert(started, error);
        DomainStatus domainStarted = domain.start();
        // Sulfur has no sandbox worker for Windows yet, so an authorized mod is refused there too.
        version (Windows)
            enum canSandbox = false;
        else
            enum canSandbox = true;
        if (authorized && !canSandbox)
        {
            assert(domainStarted == DomainStatus.initializationFailed && scripting.error().indexOf("worker") >= 0,
                scripting.error());
            assert(domain.entities().count() == 0);
        }
        else if (authorized)
        {
            assert(domainStarted == DomainStatus.success, scripting.error());
            assert(domain.advanceRealTime(16_666_667) == 1);
            assert(domain.lastStatus() == DomainStatus.success, scripting.error());
            assert(domain.entities().count() == 2);
            assert(domain.stop() == DomainStatus.success, scripting.error());
        }
        else
        {
            assert(domainStarted == DomainStatus.initializationFailed && scripting.error().indexOf("not authorized") >= 0,
                scripting.error());
            assert(domain.entities().count() == 0);
        }
    }
}

/// Whether to sandbox the background scripts: also when Sulfur has a sandbox worker for the platform.
version (Windows)
    private enum backgroundScriptModes = [false];
else
    private enum backgroundScriptModes = [false, true];

/// A context that runs the script `thinker` of the database, from the installed game or from a public mod,
/// for the whole game or in the startup domain.
private EngineContext backgroundScriptContext(string location, bool sandboxed, bool inDomain, out ScriptFixtureProvider fixture,
    out imported!"bluelava.core.scripting_runtime".GameplayScripting scripting)
{
    import bluelava.core.scripting_runtime : GameplayScripting;

    auto context = EngineContext.create();
    string error;
    auto provider = WardrobeResourceProvider.open(location, WARDROBE_READ_ONLY, error);
    assert(provider !is null, error);
    assert(context.resources().add("scripts", provider));
    context.contentTrust().recordProviderOrigin("scripts", sandboxed
        ? ContentOrigin(NativeModuleSource.communityModification, "local.mod", false)
        : ContentOrigin(NativeModuleSource.installedGame, "local.game", true));
    auto policy = ExecutionTrustPolicy.standard();
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.script, "local.mod", true));
    context.contentTrust().setPolicy(policy);

    fixture = new ScriptFixtureProvider;
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.script-provider";
    descriptor.displayName = "Test gameplay binding";
    descriptor.description = "Records what scripts report";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    ScriptFixtureProvider provided = fixture;
    descriptor.instanceFactory = () => provided;
    assert(context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(descriptor.identifier) == ModuleActivationStatus.success);

    auto manifest = startupGameManifest();
    manifest.startupInstances = null;
    if (inDomain)
        manifest.startupDomains[0].scripts = ["scripts://@script:thinker"];
    else
        manifest.scripts = ["scripts://@script:thinker"];
    ConfigurationSettingPolicy grant;
    grant.identifier = scriptingApiSettingPrefix ~ scriptFixtureSurface;
    grant.valueKind = PropertyValueKind.boolean;
    grant.defaultValue = PropertyValue(PropertyValueKind.boolean, true);
    manifest.settings = [grant];
    assert(context.applyManifest(manifest) == ManifestStatus.success);
    ConfigurationLayer settings;
    settings.sourceIdentifier = "installed";
    foreach (setting; ["language.javascript", "language.webassembly", "api.core"])
        settings.entries ~= ConfigurationEntry("scripting." ~ setting,
            PropertyValue(PropertyValueKind.boolean, true));
    assert(context.configuration().applyLayer(settings) == ManifestStatus.success);
    assert(GameplayScripting.start(context, manifest, gameResourceProvider, scripting, error), error);

    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    return context;
}

/// Exports update(i64, i64, i64), which reports -1 and its third argument, counts to a million and reports -2.
private static immutable ubyte[] countingUpdate = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0b, 0x02, 0x60,
    0x01, 0x7e, 0x00, 0x60, 0x03, 0x7e, 0x7e, 0x7e, 0x00, 0x02, 0x1b, 0x01,
    0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0e, 0x66, 0x69,
    0x78, 0x74, 0x75, 0x72, 0x65, 0x5f, 0x72, 0x65, 0x70, 0x6f, 0x72, 0x74,
    0x00, 0x00, 0x03, 0x02, 0x01, 0x01, 0x07, 0x0a, 0x01, 0x06, 0x75, 0x70,
    0x64, 0x61, 0x74, 0x65, 0x00, 0x01, 0x0a, 0x24, 0x01, 0x22, 0x01, 0x01,
    0x7e, 0x42, 0x7f, 0x10, 0x00, 0x20, 0x02, 0x10, 0x00, 0x03, 0x40, 0x20,
    0x03, 0x42, 0x01, 0x7c, 0x22, 0x03, 0x42, 0xc0, 0x84, 0xbd, 0x00, 0x54,
    0x0d, 0x00, 0x0b, 0x42, 0x7e, 0x10, 0x00, 0x0b,
];

// A script with background updates computes for as long as it needs, in-process and in a sandbox worker,
// while frames go on. Its engine calls are made on the engine's thread, the time it missed reaches its next
// update, and its timers and handlers wait for the update to return.
unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;
    import core.time : Duration, MonoTime, msecs;
    import std.algorithm.searching : countUntil;

    enum updateStarted = -1, updateReturned = -2, timerElapsed = -3, handlerCalled = -4, destroyed = -5,
        paused = -6;
    string location = testDatabaseLocation("background-gameplay");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        ScriptDefinition script;
        script.identifier = "thinker";
        script.language = "javascript";
        script.resource = "@resource:thinker.js";
        script.backgroundUpdate = true;
        script.requiredSurfaces = [ScriptApiSurface.core];
        script.requiredNamedSurfaces = [scriptFixtureSurface];
        script.entryPoints.initialize = "initialize";
        script.entryPoints.update = "update";
        script.entryPoints.destroy = "destroy";
        script.entryPoints.pause = "pause";
        script.handlers = ["press", "hang"];
        assert(builder.upsertScriptDefinition(script, error), error);
        const string source = `
            let updating = false, endless = false;
            function report(value) {
                if (updating) throw new Error("called during an update");
                bluelava.fixture_report(value);
            }
            function initialize() { bluelava.timer_add(1000000, 1, "tick"); }
            function tick() { report(-3); }
            function press() { report(-4); }
            function hang() { endless = true; }
            function pause() { report(-6); }
            function destroy() { bluelava.fixture_report(-5); }
            function update(domain, entity, delta) {
                bluelava.fixture_report(-1);
                updating = true;
                bluelava.fixture_report(delta);
                const end = Date.now() + 300;
                while (endless || Date.now() < end) {}
                if (bluelava.fixture_count() !== 17) return false;
                bluelava.fixture_report(-2);
                updating = false;
            }
        `;
        assert(builder.upsertResource(ResourceId(script.resource), cast(const(ubyte)[]) source,
            ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    foreach (sandboxed; backgroundScriptModes)
    {
        ScriptFixtureProvider fixture;
        GameplayScripting scripting;
        string error;
        auto context = backgroundScriptContext(location, sandboxed, false, fixture, scripting);
        scope (exit) context.destroy();

        Duration longest;
        size_t frames;
        void frame()
        {
            import core.thread : Thread;

            const MonoTime start = MonoTime.currTime;
            assert(context.tick() == SULFUR_STATUS_SUCCESS, scripting.error());
            const Duration taken = MonoTime.currTime - start;
            if (taken > longest)
                longest = taken;
            ++frames;
            Thread.sleep(5.msecs);
        }
        size_t reported(long value)
        {
            size_t count;
            foreach (report; fixture.reports)
                count += report == value;
            return count;
        }

        while (reported(updateStarted) == 0)
            frame();
        fixture.reports = null;
        frames = 0;
        assert(scripting.callGameHandler("thinker", "press", error), error);
        assert(reported(handlerCalled) == 0);
        while (reported(updateReturned) == 0)
            frame();
        assert(frames >= 10, format("%s frames", frames));
        while (fixture.reports.countUntil(updateStarted) < 0 || fixture.reports[$ - 1] == updateStarted)
            frame();
        const size_t returned = fixture.reports.countUntil(updateReturned);
        const size_t next = fixture.reports.countUntil(updateStarted);
        foreach (waited; [timerElapsed, handlerCalled])
        {
            const size_t called = fixture.reports.countUntil(waited);
            assert(returned < called && called < next, format("%s", fixture.reports));
        }
        assert(fixture.reports[next + 1] >= 250_000_000, format("%s", fixture.reports));
        assert(longest < 150.msecs, longest.toString());

        // Removing the script during an update ends the update first.
        assert(context.modules().deactivateModule(gameplayScriptingModuleIdentifier) ==
            ModuleActivationStatus.success, scripting.error());
        assert(fixture.reports[$ - 1] == destroyed);
    }

    // An update that never returns is interrupted, and its script fails.
    {
        import core.thread : Thread;

        ScriptFixtureProvider fixture;
        GameplayScripting scripting;
        string error;
        auto context = backgroundScriptContext(location, false, false, fixture, scripting);
        scope (exit) context.destroy();
        assert(scripting.callGameHandler("thinker", "hang", error), error);
        const MonoTime start = MonoTime.currTime;
        while (context.tick() == SULFUR_STATUS_SUCCESS)
        {
            assert(MonoTime.currTime - start < 20_000.msecs);
            Thread.sleep(5.msecs);
        }
        assert(scripting.error().indexOf("computed for longer than 5 secs") >= 0, scripting.error());
    }

    // A domain's script: pausing the domain does not wait for the update, and stopping it ends the update.
    foreach (sandboxed; backgroundScriptModes)
    {
        ScriptFixtureProvider fixture;
        GameplayScripting scripting;
        auto context = backgroundScriptContext(location, sandboxed, true, fixture, scripting);
        scope (exit) context.destroy();
        Domain domain;
        assert(context.domains().lookup(startupGameManifest().startupDomains[0].identifier, domain));
        assert(domain.start() == DomainStatus.success, scripting.error());
        void startUpdate()
        {
            cast(void) domain.advanceRealTime(16_666_667);
            assert(domain.lastStatus() == DomainStatus.success, scripting.error());
            while (fixture.reports.countUntil(updateStarted) < 0)
                assert(context.tick() == SULFUR_STATUS_SUCCESS, scripting.error());
        }

        startUpdate();
        const MonoTime start = MonoTime.currTime;
        assert(domain.pause() == DomainStatus.success, scripting.error());
        assert(MonoTime.currTime - start < 150.msecs);
        while (fixture.reports.countUntil(paused) < 0)
            assert(context.tick() == SULFUR_STATUS_SUCCESS, scripting.error());
        const size_t returned = fixture.reports.countUntil(updateReturned);
        assert(returned >= 0 && returned < fixture.reports.countUntil(paused), format("%s", fixture.reports));

        assert(domain.resume() == DomainStatus.success, scripting.error());
        fixture.reports = null;
        startUpdate();
        assert(domain.stop() == DomainStatus.success, scripting.error());
        assert(fixture.reports[$ - 1] == destroyed, format("%s", fixture.reports));
    }
}

// WebAssembly updates run in the background in-process too.
unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;
    import std.algorithm.searching : canFind;

    string location = testDatabaseLocation("background-webassembly");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        ScriptDefinition script;
        script.identifier = "thinker";
        script.language = "webassembly";
        script.compiled = true;
        script.resource = "@resource:thinker.wasm";
        script.backgroundUpdate = true;
        script.requiredNamedSurfaces = [scriptFixtureSurface];
        script.entryPoints.update = "update";
        assert(builder.upsertScriptDefinition(script, error), error);
        assert(builder.upsertResource(ResourceId(script.resource), countingUpdate, ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    ScriptFixtureProvider fixture;
    GameplayScripting scripting;
    auto context = backgroundScriptContext(location, false, false, fixture, scripting);
    scope (exit) context.destroy();
    size_t frames;
    while (!fixture.reports.canFind(-2))
    {
        assert(context.tick() == SULFUR_STATUS_SUCCESS, scripting.error());
        ++frames;
    }
    assert(frames > 1 && fixture.reports[0] == -1 && fixture.reports[1] > 0, format("%s", fixture.reports));
    assert(context.modules().deactivateModule(gameplayScriptingModuleIdentifier) ==
        ModuleActivationStatus.success, scripting.error());
}

unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.modules.ui.api : UiCapability, UiControlKind, UiStatus;
    import std.process : environment;

    if (environment.get("BLUELAVA_TEST_WINDOWED", "") != "1")
        return;

    string location = testDatabaseLocation("windowed-gameplay");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        auto manifest = testGameManifest();
        manifest.requiredCapabilities = [uiCapability];
        manifest.scripts = ["@script:hud"];
        assert(builder.upsertManifest(manifest, error), error);

        ConfigurationLayer settings;
        settings.sourceIdentifier = "hud";
        foreach (key; ["scripting.language.javascript", "scripting.api.ui", "scripting.api.core"])
            settings.entries ~= ConfigurationEntry(key, PropertyValue(PropertyValueKind.boolean, true));
        assert(builder.upsertConfiguration(settings, error), error);

        ScriptDefinition definition;
        definition.identifier = "hud";
        definition.language = "javascript";
        definition.resource = "@resource:hud.js";
        definition.requiredSurfaces = [ScriptApiSurface.ui, ScriptApiSurface.core];
        definition.entryPoints.initialize = "initialize";
        definition.entryPoints.update = "update";
        assert(builder.upsertScriptDefinition(definition, error), error);
        const string source = `
            let timerRan = false;
            function ready() { timerRan = true; }
            function unexpected() { throw new Error("cancelled timer ran"); }
            function initialize() {
                let hud = bluelava.ui_create(0, "column", "script-hud", "");
                bluelava.ui_create(hud, "label", "script-status", "Starting");
                bluelava.timer_add(1, 0, "ready");
                bluelava.timer_cancel(bluelava.timer_add(1, 0, "unexpected"));
            }
            function update() {
                bluelava.ui_set_text(bluelava.ui_find("script-status"), "Running");
                return timerRan;
            }
        `;
        assert(builder.upsertResource(ResourceId(definition.resource), cast(const(ubyte)[]) source,
            ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    string error;
    GameDatabase game;
    assert(openGameDatabase(location, null, game, error), error);
    PlayerOptions options;
    options.gamePath = location;
    options.width = 320;
    options.height = 200;
    auto context = createPlayerContext(options, game.manifest.title, &registerLinkedProviders);
    assert(context !is null);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);

    GameplayScripting scripting;
    assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
    UiCapability ui = cast(UiCapability) context.modules().capabilityProvider(uiCapability);
    UiControlKind kind;
    assert(ui.controlKind(ui.findControl("script-status"), kind) == UiStatus.success);
    assert(kind == UiControlKind.label);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(sulfur_event_loop_poll(context.eventLoop()) == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS, scripting.error());
    assert(scripting.finish(), scripting.error());
    assert(!ui.findControl("script-status").isValid());
}

unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition, ScriptSystemDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.core.system : SystemExecutionMode, SystemPhase;
    import std.file : read;
    import std.process : environment;

    string javaArtifact = environment.get("BLUELAVA_TEST_JAVA_ARTIFACT", "");
    bool testPython = environment.get("BLUELAVA_TEST_PYTHON", "") == "1";
    if (!testPython && javaArtifact.length == 0)
    {
        return;
    }
    string adapter = testPython ? "python" : "java";
    string location = testDatabaseLocation(adapter ~ "-gameplay");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        auto manifest = startupGameManifest();
        manifest.startupInstances = null;
        manifest.startupDomains[0].scripts = ["@script:worker"];
        assert(builder.upsertManifest(manifest, error), error);

        ConfigurationLayer settings;
        settings.sourceIdentifier = "worker";
        foreach (key; ["scripting.language." ~ adapter, "scripting.api.entity", "scripting.api.system"])
        {
            settings.entries ~= ConfigurationEntry(key, PropertyValue(PropertyValueKind.boolean, true));
        }
        settings.entries ~= ConfigurationEntry("scripting.sandbox.memoryBytes",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 1_610_612_736));
        settings.entries ~= ConfigurationEntry("scripting.sandbox.startupCpuNanoseconds",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 2_000_000_000));
        settings.entries ~= ConfigurationEntry("scripting.sandbox.startupWallNanoseconds",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 4_000_000_000));
        settings.entries ~= ConfigurationEntry("scripting.sandbox.cpuBurstNanoseconds",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 2_000_000_000));
        assert(builder.upsertConfiguration(settings, error), error);

        ScriptDefinition script;
        script.identifier = "worker";
        script.language = adapter;
        script.resource = "@resource:worker";
        script.compiled = !testPython;
        script.requiredSurfaces = [ScriptApiSurface.entity, ScriptApiSurface.system];
        ScriptSystemDefinition system;
        system.descriptor.identifier = "test.worker.spawn";
        system.descriptor.displayName = system.descriptor.identifier;
        system.descriptor.phase = SystemPhase.fixedUpdate;
        system.descriptor.executionMode = SystemExecutionMode.parallel;
        system.descriptor.workEstimate = 1_048_576;
        system.entryPoint = "spawn";
        script.systems = [system];
        system.descriptor.identifier = "test.worker.spawn.second";
        system.descriptor.displayName = system.descriptor.identifier;
        script.systems ~= system;
        assert(builder.upsertScriptDefinition(script, error), error);
        const string source = "import bluelava\ndef spawn(domain, delta):\n    bluelava.entity_create(domain)\n";
        const(ubyte)[] program = testPython ? cast(const(ubyte)[]) source
            : cast(const(ubyte)[]) read(javaArtifact);
        assert(builder.upsertResource(ResourceId(script.resource), program, ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    string error;
    PlayerOptions options;
    options.headless = true;
    options.gamePath = location;
    GameDatabase game;
    assert(openGameDatabase(location, null, game, error), error);
    auto context = createPlayerContext(options);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);
    GameplayScripting scripting;
    assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
    Domain domain;
    assert(context.domains().lookup(game.manifest.startupDomains[0].identifier, domain));
    assert(domain.start() == DomainStatus.success, scripting.error());
    assert(domain.advanceRealTime(16_666_667) == 1);
    assert(domain.lastStatus() == DomainStatus.success, scripting.error());
    assert(domain.entities().count() == 2);
}

unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.modules.audio.api : AudioCapability, AudioStatus, PlaybackState, SoundHandle,
        SoundSourceComponent, SoundState, audioCapability;
    import bluelava.modules.math.api;
    import bluelava.modules.physics.api : ColliderComponent, PhysicsCapability, PhysicsState,
        PhysicsStatus, RigidBodyComponent, physicsCapability;
    import bluelava.modules.scene.entity_api : SceneInstanceComponent;
    import bluelava.modules.shader.api : shaderCapability;
    import bluelava.modules.shader.entity_api : ShaderMaterialComponent;
    import std.file : read;

    string location = testDatabaseLocation("gameplay-capabilities");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        auto manifest = startupGameManifest();
        manifest.requiredCapabilities = [audioCapability, computeCapability, physicsCapability,
            sceneCapability, shaderCapability];
        assert(builder.upsertManifest(manifest, error), error);

        ConfigurationLayer settings;
        settings.sourceIdentifier = "capabilities";
        foreach (key; ["language.javascript", "api.audio", "api.compute", "api.core", "api.physics", "api.scene", "api.shader"])
        {
            settings.entries ~= ConfigurationEntry("scripting." ~ key,
                PropertyValue(PropertyValueKind.boolean, true));
        }
        assert(builder.upsertConfiguration(settings, error), error);

        PrefabComponentTemplate resourceComponent(string type, string property, string resource)
        {
            PropertyValue value;
            value.kind = PropertyValueKind.string;
            value.stringValue = resource;
            return PrefabComponentTemplate(type, [PrefabPropertyValue(property, value)]);
        }
        auto prefab = beaconPrefab();
        prefab.entities[0].scripts = ["@script:capabilities"];
        prefab.entities[0].components = [
            resourceComponent(componentIdentifierOf!SceneInstanceComponent, "scene", "game://@resource:light.x3d"),
            resourceComponent(componentIdentifierOf!SoundSourceComponent, "resource", "game://@resource:beep.wav"),
            resourceComponent(componentIdentifierOf!ShaderMaterialComponent, "shader", "game://tint"),
            PrefabComponentTemplate(componentIdentifierOf!RigidBodyComponent),
            PrefabComponentTemplate(componentIdentifierOf!ColliderComponent),
        ];
        assert(builder.upsertPrefab(prefab, error), error);

        const string scene = "<X3D profile='Interchange' version='4.0'><Scene>" ~
            "<PointLight/><Shape><Box/></Shape></Scene></X3D>";
        assert(builder.upsertResource(ResourceId("light.x3d"), cast(const(ubyte)[]) scene,
            ResourceMetadata.init, error), error);
        immutable(ubyte)[] wav = [
            0x52, 0x49, 0x46, 0x46, 44, 0, 0, 0, 0x57, 0x41, 0x56, 0x45,
            0x66, 0x6d, 0x74, 0x20, 16, 0, 0, 0, 1, 0, 1, 0,
            0x80, 0xbb, 0, 0, 0, 0x77, 1, 0, 2, 0, 16, 0,
            0x64, 0x61, 0x74, 0x61, 8, 0, 0, 0, 0, 64, 0, 192, 0, 64, 0, 192,
        ];
        assert(builder.upsertResource(ResourceId("beep.wav"), wav, ResourceMetadata.init, error), error);

        ShaderDefinition tint;
        tint.identifier = "tint";
        tint.kind = ShaderKind.geometry;
        tint.stages = [ShaderStageProgram(ShaderStage.fragment, "game://@resource:tint.spv")];
        tint.parameterBlockSize = 16;
        tint.parameters = [ShaderParameter("color", ShaderParameterType.float32, 0, 4, [0, 1, 0, 1])];
        assert(builder.upsertShaderDefinition(tint, error), error);
        assert(builder.upsertResource(ResourceId("tint.spv"),
            cast(const(ubyte)[]) read(runfilePath("modules/shader/tests/tint.frag.spv")), ResourceMetadata.init, error), error);

        ShaderDefinition compute;
        compute.identifier = "scale";
        compute.kind = ShaderKind.compute;
        compute.stages = [ShaderStageProgram(ShaderStage.compute, "game://@resource:scale.spv")];
        compute.compute.localSize = [4, 1, 1];
        compute.compute.bindings = [ShaderBinding(0, ShaderBindingKind.storageBuffer, ShaderBindingAccess.readWrite)];
        compute.parameterBlockSize = 12;
        compute.parameters = [ShaderParameter("count", ShaderParameterType.uint32, 0, 1, [1]),
            ShaderParameter("scale", ShaderParameterType.float32, 4, 1, [1]),
            ShaderParameter("offset", ShaderParameterType.float32, 8, 1, [0])];
        assert(builder.upsertShaderDefinition(compute, error), error);
        assert(builder.upsertResource(ResourceId("scale.spv"),
            cast(const(ubyte)[]) read(runfilePath("modules/math/tests/scale_offset.spv")), ResourceMetadata.init, error), error);

        ScriptDefinition script;
        script.identifier = "capabilities";
        script.language = "javascript";
        script.resource = "@resource:capabilities.js";
        script.requiredSurfaces = [ScriptApiSurface.audio, ScriptApiSurface.compute, ScriptApiSurface.core,
            ScriptApiSurface.physics,
            ScriptApiSurface.scene, ScriptApiSurface.shader];
        script.entryPoints.initialize = "initialize";
        script.configuration = [ConfigurationEntry("workload",
            PropertyValue(PropertyValueKind.signedInteger, false, 2))];
        assert(builder.upsertScriptDefinition(script, error), error);
        const string source = `
            function initialize(domain, entity) {
                bluelava.scene_set_light_color(domain, entity, 0.2, 0.3, 0.4);
                bluelava.physics_impulse(domain, entity, 2, 0, 0, 0, 0, 0);
                let sound = bluelava.audio_source(domain, entity);
                bluelava.audio_play(sound);
                bluelava.shader_set_parameter(domain, entity, "color", 1, 0.5, 0, 1);
                let workload = Number(bluelava.script_config("workload"));
                bluelava.compute_set_parameter_element(workload, "scale", 0, 3);
                bluelava.compute_dispatch(workload);
                const values = bluelava.math_array("multiply", [2, 3], [4, 5]);
                if (values[0] !== 8 || values[1] !== 15)
                    throw new Error("unexpected Math output");
                const bodyState = bluelava.physics_body_state(domain, entity);
                bluelava.physics_restore_body_state(domain, entity, bodyState);
                const near = bluelava.physics_overlap_collider(domain, entity, 0, 0, 0, 0, 0, 0, 1);
                if (near.length !== 1 || Number(near[0]) !== Number(entity))
                    throw new Error("unexpected collider query result");
                bluelava.shader_set_parameter_element(domain, entity, "color", 1, 0.25);
                return bluelava.shader_parameter(domain, entity, "color", 1) === 0.25;
            }
        `;
        assert(builder.upsertResource(ResourceId(script.resource), cast(const(ubyte)[]) source,
            ResourceMetadata.init, error), error);
    });
    scope (exit) rmdirRecurse(location);

    string error;
    PlayerOptions options;
    options.headless = true;
    options.gamePath = location;
    GameDatabase game;
    assert(openGameDatabase(location, null, game, error), error);
    auto context = createPlayerContext(options, game.manifest.title, &registerHeadlessProviders);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);
    Domain domain;
    assert(context.domains().lookup(game.manifest.startupDomains[0].identifier, domain));
    auto beacon = domain.entities().enumerate()[0].reference();

    auto compute = cast(ComputeCapability) context.modules().capabilityProvider(computeCapability);
    ComputeFailure computeFailure;
    ComputeBufferHandle buffer;
    float[1] values = [2];
    ComputeBufferDescription bufferDefinition;
    bufferDefinition.byteSize = values.sizeof;
    assert(compute.createBuffer(bufferDefinition, buffer, computeFailure) == ComputeStatus.success,
        computeFailure.describe());
    assert(compute.writeBuffer(buffer, 0, cast(const(ubyte)[]) values[], computeFailure) == ComputeStatus.success,
        computeFailure.describe());
    ComputeWorkloadDescription workloadDefinition;
    workloadDefinition.program = "game://scale";
    workloadDefinition.bindings = [ComputeBufferBinding(0, buffer)];
    ComputeWorkloadHandle workload;
    assert(compute.createWorkload(workloadDefinition, workload, computeFailure) == ComputeStatus.success,
        computeFailure.describe());
    assert(workload.value == 2);

    GameplayScripting scripting;
    assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
    assert(domain.start() == DomainStatus.success, scripting.error());
    auto physics = cast(PhysicsCapability) context.modules().capabilityProvider(physicsCapability);
    PhysicsState body;
    assert(physics.state(beacon, body) == PhysicsStatus.success);
    assert(body.velocity.x > 0);
    auto audio = cast(AudioCapability) context.modules().capabilityProvider(audioCapability);
    SoundHandle sound;
    SoundState state;
    assert(audio.soundFor(beacon, sound) == AudioStatus.success);
    assert(audio.state(sound, state) == AudioStatus.success && state.state == PlaybackState.playing);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(compute.dispatchCount(workload) == 1);
    assert(compute.readBuffer(buffer, 0, cast(ubyte[]) values[], computeFailure) == ComputeStatus.success,
        computeFailure.describe());
    assert(values[0] == 6);
}

@Component("bluelava.test.demo_hero")
private struct DemoHeroComponent
{
    @Property("score") int score = 100;
    @Property("volume") double volume = 0.75;
}

private final class DemoHeroTypeModule : EngineModule
{
}

import bluelava.core.scripting : ScriptBindingProvider;
import bluelava.modules.ui.api : UiCapability, UiControlStacking;
import bluelava.modules.ui.manager : UiManagerAccess;

/// Library-neutral in-memory `UiCapability` provider used in headless end-to-end Player tests
/// to exercise `UiInterfaceManager`, `UiBindings`, `ScriptUiApi`, `GameplayScripting`, and
/// UI-to-Input coordination without requiring a Wayland display server.
private final class DemoUiProviderModule : EngineModule, ModuleLifecycle, ScriptBindingProvider,
    UiManagerAccess, UiCapability, UiControlStacking
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptBindingProvider, ScriptBindings, ScriptingConfig;
    import bluelava.modules.input.api : InputCapability, inputCapability;
    import bluelava.modules.ui.api;
    import bluelava.modules.ui.binding : UiBindings;
    import bluelava.modules.ui.manager : UiInterfaceManager, UiManagerAccess;
    import bluelava.modules.ui.script : ScriptUiApi, uiScriptEvents;

    private static struct Ctrl
    {
        UiControlKind kind;
        string identifier;
        string text;
        double value = 0;
        bool enabled = true;
        bool visible = true;
        bool selected;
        int stackingOrder;
        bool open;
        bool modalBlocking;
        UiProgressConfig progress;
        UiDropdownItem[] dropdownItems;
        ulong selectedDropdownId;
        UiCollectionItem[] collectionItems;
        ulong[] selectedCollectionIds;
        string filterQuery;
        UiControlHandle[] tabPanes;
        UiControlHandle selectedTabPane;
        double scrollX = 0;
        double scrollY = 0;
        size_t selAnchor;
        size_t selCaret;
        UiControlHandle[] children;
    }

    private EngineContext ctx;
    private UiInterfaceManager mgr;
    private Ctrl[ulong] ctrls;
    private UiControlHandle[string] byId;
    private ulong nextId = 1;
    private UiSelectionGroupDescription[ulong] groups;
    private UiSelectionGroupHandle[string] groupById;
    private UiControlHandle[][ulong] groupMembers;
    private UiControlHandle[ulong] groupSelected;
    private ulong nextGroup = 1;
    private UiControlListener[] listeners;
    private UiEventListener[] eventListeners;
    private UiControlHandle focused;
    private size_t openBlockingModals;
    UiTheme activeTheme = UiTheme.dark;

    this(EngineContext context) { this.ctx = context; }

    bool initializeModule()
    {
        mgr = new UiInterfaceManager(ctx, this);
        return true;
    }

    bool startModule() { return true; }
    bool executeModule(ulong deltaNanoseconds) { return true; }

    void shutdownModule()
    {
        if (mgr !is null)
        {
            mgr.destroy();
            mgr = null;
        }
        ctrls.clear();
        byId.clear();
        listeners = null;
        eventListeners = null;
    }

    void destroyModule() { shutdownModule(); }

    UiInterfaceManager uiManager() { return mgr; }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        if (!config.surfaceEnabled(ScriptApiSurface.ui))
            return ScriptBindings.init;
        auto bindings = new UiBindings(ctx, this);
        auto api = new ScriptUiApi(ctx, this, bindings, mgr);
        return ScriptBindings(api.functions(), uiScriptEvents(), &api.release);
    }

    void emitTyped(UiEvent ev)
    {
        if (auto c = ev.control.value in ctrls)
        {
            if (ev.controlIdentifier.length == 0)
                ev.controlIdentifier = c.identifier;
            if (ev.kind == UiEventKind.focusGained && c.kind == UiControlKind.textField)
            {
                focused = ev.control;
                if (auto inp = cast(InputCapability) ctx.modules().capabilityProvider(inputCapability))
                    inp.setTextEntryActive(true);
            }
            else if (ev.kind == UiEventKind.focusLost && c.kind == UiControlKind.textField)
            {
                if (auto inp = cast(InputCapability) ctx.modules().capabilityProvider(inputCapability))
                    inp.setTextEntryActive(false);
            }
        }
        foreach (l; eventListeners.dup)
            l.onUiEvent(ev);
    }

    void userActivate(UiControlHandle handle)
    {
        foreach (l; listeners.dup)
            l.controlChanged(handle, UiControlChangeKind.activated, 0);
        UiEvent ev;
        ev.kind = UiEventKind.activated;
        ev.control = handle;
        emitTyped(ev);
    }

    void userChangeValue(UiControlHandle handle, double val)
    {
        if (auto c = handle.value in ctrls)
            c.value = val;
        foreach (l; listeners.dup)
            l.controlChanged(handle, UiControlChangeKind.valueChanged, val);
        UiEvent ev;
        ev.kind = UiEventKind.sliderValueCommitted;
        ev.control = handle;
        ev.value = val;
        emitTyped(ev);
    }

    UiStatus createControl(UiControlHandle parent, const UiControlDescription d,
        out UiControlHandle handle, out UiFailure failure)
    {
        if (validateUiDescription(d, failure) != UiStatus.success)
            return failure.status;
        if (d.identifier.length != 0 && (d.identifier in byId) !is null)
        {
            failure = UiFailure(UiStatus.duplicateIdentifier, d.identifier, "duplicate");
            return failure.status;
        }
        handle = UiControlHandle(nextId++);
        Ctrl c;
        c.kind = d.kind;
        c.identifier = d.identifier;
        c.text = d.text;
        c.value = d.value;
        c.enabled = d.enabled;
        c.visible = d.visible;
        c.selected = d.selected;
        c.progress = d.progress;
        c.modalBlocking = d.modal.blocking;
        foreach (item; d.dropdownItems) c.dropdownItems ~= item;
        foreach (item; d.collectionItems)
        {
            UiCollectionItem copy;
            copy.id = item.id;
            copy.parentId = item.parentId;
            copy.value = item.value;
            copy.text = item.text;
            copy.flags = item.flags;
            c.collectionItems ~= copy;
        }
        ctrls[handle.value] = c;
        if (d.identifier.length != 0)
            byId[d.identifier] = handle;
        if (parent.isValid())
        {
            if (auto p = parent.value in ctrls)
                p.children ~= handle;
        }
        foreach (child; d.children)
        {
            UiControlHandle ch;
            if (createControl(handle, child, ch, failure) != UiStatus.success)
                return failure.status;
        }
        return UiStatus.success;
    }

    bool destroyControl(UiControlHandle control)
    {
        auto c = control.value in ctrls;
        if (c is null) return false;
        if (c.kind == UiControlKind.modal && c.open && c.modalBlocking && openBlockingModals > 0)
        {
            --openBlockingModals;
            if (auto inp = cast(InputCapability) ctx.modules().capabilityProvider(inputCapability))
                inp.setModalBlockingActive(openBlockingModals > 0);
        }
        foreach (ch; c.children.dup)
            destroyControl(ch);
        if (c.identifier.length != 0)
            byId.remove(c.identifier);
        ctrls.remove(control.value);
        return true;
    }

    UiControlHandle findControl(string id) { auto p = id in byId; return p ? *p : UiControlHandle.init; }
    UiStatus controlKind(UiControlHandle h, out UiControlKind k) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; k = c.kind; return UiStatus.success; }
    UiStatus setText(UiControlHandle h, string t) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.text = t; return UiStatus.success; }
    UiStatus text(UiControlHandle h, out string t) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; t = c.text; return UiStatus.success; }
    UiStatus setValue(UiControlHandle h, double v) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.value = v; return UiStatus.success; }
    UiStatus value(UiControlHandle h, out double v) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; v = c.value; return UiStatus.success; }
    UiStatus setEnabled(UiControlHandle h, bool e) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.enabled = e; return UiStatus.success; }
    UiStatus setStackingOrder(UiControlHandle h, int order) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.stackingOrder = order; return UiStatus.success; }
    UiStatus setVisible(UiControlHandle h, bool v) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.visible = v; return UiStatus.success; }
    void addListener(UiControlListener l) { listeners ~= l; }
    void removeListener(UiControlListener l)
    {
        import std.algorithm.mutation : remove;
        listeners = listeners.remove!(x => x is l);
    }
    void addEventListener(UiEventListener l) { eventListeners ~= l; }
    void removeEventListener(UiEventListener l)
    {
        import std.algorithm.mutation : remove;
        eventListeners = eventListeners.remove!(x => x is l);
    }
    UiStatus setTheme(UiTheme t) { activeTheme = t; return UiStatus.success; }
    UiStatus setAnimationsEnabled(bool) { return UiStatus.success; }
    UiStatus setNaturalScrolling(bool) { return UiStatus.success; }
    UiStatus setSelected(UiControlHandle h, bool s) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.selected = s; return UiStatus.success; }
    UiStatus isSelected(UiControlHandle h, out bool s) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; s = c.selected; return UiStatus.success; }
    UiStatus focusControl(UiControlHandle h)
    {
        if (focused.isValid() && focused != h)
        {
            UiEvent lost;
            lost.kind = UiEventKind.focusLost;
            lost.control = focused;
            emitTyped(lost);
        }
        focused = h;
        UiEvent gained;
        gained.kind = UiEventKind.focusGained;
        gained.control = h;
        emitTyped(gained);
        return UiStatus.success;
    }
    UiStatus focusedControl(out UiControlHandle h) { h = focused; return UiStatus.success; }
    UiStatus setStyle(UiControlHandle h, const UiStyle) { return (h.value in ctrls) ? UiStatus.success : UiStatus.controlNotFound; }
    UiStatus setSkins(UiControlHandle h, const UiSkinDescription[]) { return (h.value in ctrls) ? UiStatus.success : UiStatus.controlNotFound; }
    UiStatus setAccessibility(UiControlHandle h, string, string) { return (h.value in ctrls) ? UiStatus.success : UiStatus.controlNotFound; }
    UiStatus getAccessibility(UiControlHandle h, out UiAccessibilityInfo) { return (h.value in ctrls) ? UiStatus.success : UiStatus.controlNotFound; }

    UiStatus createSelectionGroup(const UiSelectionGroupDescription d, out UiSelectionGroupHandle h, out UiFailure)
    {
        h = UiSelectionGroupHandle(nextGroup++);
        groups[h.value] = d;
        if (d.identifier.length != 0) groupById[d.identifier] = h;
        return UiStatus.success;
    }
    bool destroySelectionGroup(UiSelectionGroupHandle h) { return groups.remove(h.value); }
    UiSelectionGroupHandle findSelectionGroup(string id) { auto p = id in groupById; return p ? *p : UiSelectionGroupHandle.init; }
    UiStatus addToSelectionGroup(UiSelectionGroupHandle g, UiControlHandle c) { groupMembers[g.value] ~= c; return UiStatus.success; }
    UiStatus removeFromSelectionGroup(UiSelectionGroupHandle, UiControlHandle) { return UiStatus.success; }
    UiStatus selectInGroup(UiSelectionGroupHandle g, UiControlHandle c) { groupSelected[g.value] = c; return UiStatus.success; }
    UiStatus clearSelectionGroup(UiSelectionGroupHandle g) { groupSelected.remove(g.value); return UiStatus.success; }
    UiControlHandle groupSelectedControl(UiSelectionGroupHandle g) { auto p = g.value in groupSelected; return p ? *p : UiControlHandle.init; }
    UiControlHandle[] groupSelectedControls(UiSelectionGroupHandle g) { auto s = groupSelectedControl(g); return s.isValid() ? [s] : null; }

    UiStatus setTextRanges(UiControlHandle h, const UiTextRange[]) { return (h.value in ctrls) ? UiStatus.success : UiStatus.controlNotFound; }
    UiStatus setTextSelection(UiControlHandle h, size_t a, size_t b) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.selAnchor = a; c.selCaret = b; return UiStatus.success; }
    UiStatus getTextSelection(UiControlHandle h, out size_t a, out size_t b) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; a = c.selAnchor; b = c.selCaret; return UiStatus.success; }

    UiStatus setDropdownItems(UiControlHandle h, const UiDropdownItem[] items)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        c.dropdownItems = null;
        foreach (it; items) c.dropdownItems ~= it;
        return UiStatus.success;
    }
    UiStatus setDropdownItemChecked(UiControlHandle, ulong, bool) { return UiStatus.success; }
    UiStatus selectDropdownItem(UiControlHandle h, ulong id) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.selectedDropdownId = id; return UiStatus.success; }
    UiStatus dropdownSelection(UiControlHandle h, out UiDropdownChoice ch)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        ch.itemId = c.selectedDropdownId;
        foreach (it; c.dropdownItems) if (it.id == ch.itemId) ch.label = it.label;
        return UiStatus.success;
    }
    UiStatus openDropdown(UiControlHandle h) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.open = true; return UiStatus.success; }
    UiStatus closeDropdown(UiControlHandle h) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.open = false; return UiStatus.success; }
    bool isDropdownOpen(UiControlHandle h) { auto c = h.value in ctrls; return c ? c.open : false; }
    UiStatus setDropdownQuery(UiControlHandle h, string q) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.filterQuery = q; return UiStatus.success; }
    UiStatus dropdownQuery(UiControlHandle h, out string q) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; q = c.filterQuery; return UiStatus.success; }
    UiStatus supplyDropdownItems(UiControlHandle h, ulong, const UiDropdownItem[] items) { return setDropdownItems(h, items); }

    UiStatus openModal(UiControlHandle h)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        if (!c.open)
        {
            c.open = true;
            if (c.modalBlocking)
            {
                ++openBlockingModals;
                if (auto inp = cast(InputCapability) ctx.modules().capabilityProvider(inputCapability))
                    inp.setModalBlockingActive(true);
            }
            UiEvent ev;
            ev.kind = UiEventKind.modalOpened;
            ev.control = h;
            emitTyped(ev);
        }
        return UiStatus.success;
    }
    UiStatus closeModal(UiControlHandle h, UiModalCloseReason reason = UiModalCloseReason.programmatic)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        if (c.open)
        {
            c.open = false;
            if (c.modalBlocking && openBlockingModals > 0)
            {
                --openBlockingModals;
                if (auto inp = cast(InputCapability) ctx.modules().capabilityProvider(inputCapability))
                    inp.setModalBlockingActive(openBlockingModals > 0);
            }
            UiEvent ev;
            ev.kind = UiEventKind.modalClosed;
            ev.control = h;
            ev.closeReason = reason;
            emitTyped(ev);
        }
        return UiStatus.success;
    }
    bool isModalOpen(UiControlHandle h) { auto c = h.value in ctrls; return c ? c.open : false; }
    UiStatus addModalAction(UiControlHandle h, const UiModalActionDescription) { return (h.value in ctrls) ? UiStatus.success : UiStatus.controlNotFound; }

    UiStatus insertCollectionItem(UiControlHandle h, const UiCollectionItem item)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        UiCollectionItem copy;
        copy.id = item.id; copy.parentId = item.parentId; copy.value = item.value;
        copy.text = item.text; copy.flags = item.flags;
        c.collectionItems ~= copy;
        return UiStatus.success;
    }
    UiStatus updateCollectionItem(UiControlHandle h, const UiCollectionItem item)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        foreach (ref existing; c.collectionItems) if (existing.id == item.id) { existing.text = item.text; return UiStatus.success; }
        return UiStatus.controlNotFound;
    }
    UiStatus removeCollectionItem(UiControlHandle h, ulong id)
    {
        import std.algorithm.mutation : remove;
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        c.collectionItems = c.collectionItems.remove!(x => x.id == id);
        return UiStatus.success;
    }
    UiStatus moveCollectionItem(UiControlHandle, ulong, ulong, ulong) { return UiStatus.success; }
    UiStatus selectCollectionItem(UiControlHandle h, ulong id, bool sel)
    {
        import std.algorithm.searching : canFind;
        import std.algorithm.mutation : remove;
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        if (sel && !c.selectedCollectionIds.canFind(id)) c.selectedCollectionIds ~= id;
        if (!sel) c.selectedCollectionIds = c.selectedCollectionIds.remove!(x => x == id);
        return UiStatus.success;
    }
    bool isCollectionItemSelected(UiControlHandle h, ulong id)
    {
        import std.algorithm.searching : canFind;
        auto c = h.value in ctrls; return c ? c.selectedCollectionIds.canFind(id) : false;
    }
    ulong[] collectionSelectedItems(UiControlHandle h) { auto c = h.value in ctrls; return c ? c.selectedCollectionIds.dup : null; }
    UiStatus expandCollectionItem(UiControlHandle, ulong, bool) { return UiStatus.success; }
    UiStatus expandAllCollectionItems(UiControlHandle, bool) { return UiStatus.success; }
    UiStatus scrollCollectionToItem(UiControlHandle, ulong) { return UiStatus.success; }
    UiStatus filterCollection(UiControlHandle h, string q) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.filterQuery = q; return UiStatus.success; }
    UiStatus sortCollection(UiControlHandle, bool) { return UiStatus.success; }
    size_t collectionVisibleCount(UiControlHandle h)
    {
        import std.string : indexOf, toLower;
        auto c = h.value in ctrls; if (!c) return 0;
        if (c.filterQuery.length == 0) return c.collectionItems.length;
        size_t count;
        string needle = c.filterQuery.toLower();
        foreach (ref it; c.collectionItems)
            if (it.text.toLower().indexOf(needle) >= 0) ++count;
        return count;
    }

    UiStatus insertTab(UiControlHandle h, UiControlHandle pane, size_t, const UiTabItemConfig)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        c.tabPanes ~= pane;
        if (!c.selectedTabPane.isValid()) c.selectedTabPane = pane;
        return UiStatus.success;
    }
    UiStatus removeTab(UiControlHandle h, UiControlHandle pane)
    {
        import std.algorithm.mutation : remove;
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        c.tabPanes = c.tabPanes.remove!(x => x == pane);
        return UiStatus.success;
    }
    UiStatus moveTab(UiControlHandle, UiControlHandle, size_t) { return UiStatus.success; }
    UiStatus selectTab(UiControlHandle h, UiControlHandle pane) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.selectedTabPane = pane; return UiStatus.success; }
    UiControlHandle selectedTab(UiControlHandle h) { auto c = h.value in ctrls; return c ? c.selectedTabPane : UiControlHandle.init; }
    UiStatus resizeSplitter(UiControlHandle, double) { return UiStatus.success; }
    UiStatus collapseSplitter(UiControlHandle, bool) { return UiStatus.success; }
    UiStatus restoreSplitter(UiControlHandle) { return UiStatus.success; }
    UiStatus resetSplitter(UiControlHandle) { return UiStatus.success; }
    UiStatus setPaneScroll(UiControlHandle h, double x, double y) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.scrollX = x; c.scrollY = y; return UiStatus.success; }
    UiStatus getPaneScroll(UiControlHandle h, out double x, out double y, out double mx, out double my)
    {
        auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound;
        x = c.scrollX; y = c.scrollY; mx = 500; my = 500; return UiStatus.success;
    }
    UiStatus configureProgress(UiControlHandle h, const UiProgressConfig cfg) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; c.progress = cfg; return UiStatus.success; }
    UiStatus progressConfig(UiControlHandle h, out UiProgressConfig cfg) { auto c = h.value in ctrls; if (!c) return UiStatus.controlNotFound; cfg = c.progress; return UiStatus.success; }
}

// End-to-End Milestone 10 + 11 Verification (Section 22):
// A complete Wardrobe-stored game exercising game-defined input definitions, keyboard + controller
// bindings, multiple contexts, runtime rebinding persisted in a separate --user-config Wardrobe
// database, UI consumption (text focus + blocking modal) with global actions, declarative startup
// UI + dynamically loaded Wardrobe UI spanning all control families, component + preference
// bindings, UI-generated gameplay actions, JavaScript script subscriptions to input_action and
// ui_event, domain destruction cleanup, AND headless execution of the same game without Input/UI.
unittest
{
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;
    import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;
    import bluelava.modules.input.api;
    import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
    import bluelava.modules.ui.api;
    import bluelava.modules.ui.manager : UiInterfaceManager, UiManagerAccess;

    string gameLocation = testDatabaseLocation("e2e-input-ui-game");
    string userConfigLocation = testDatabaseLocation("e2e-input-ui-user");
    mkdirRecurse(userConfigLocation);
    scope (exit) rmdirRecurse(gameLocation);
    scope (exit) rmdirRecurse(userConfigLocation);

    // Initialize an empty user-config Wardrobe database
    writeGameDatabase(userConfigLocation, (WardrobeResourceProvider userBuilder) {
        // Empty user preferences DB ready for runtime persistence
    });

    // Build the read-only game Wardrobe database containing manifest, input definitions,
    // two UI definitions (startup HUD + dynamic settings modal), prefab, and JS gameplay script.
    writeGameDatabase(gameLocation, (WardrobeResourceProvider builder) {
        string err;
        GameManifest manifest = startupGameManifest();
        manifest.identifier = "bluelava.demo.input_ui";
        manifest.scripts = ["@script:button-handler"];
        manifest.title = "Input & UI Complete Verification";
        manifest.optionalCapabilities = [inputCapability, uiCapability];
        manifest.inputDefinitions = ["game://@input:controls"];

        StartupUiInterface hudStartup;
        hudStartup.interfaceIdentifier = "game://@ui:hud";
        hudStartup.instanceIdentifier = "hud";
        hudStartup.domainIdentifier = manifest.startupDomains[0].identifier;
        manifest.startupInterfaces = [hudStartup];

        ConfigurationSettingPolicy volPolicy;
        volPolicy.identifier = "audio.masterVolume";
        volPolicy.displayName = "Master Volume";
        volPolicy.valueKind = PropertyValueKind.floatingPoint;
        volPolicy.hasDefault = true;
        volPolicy.defaultValue = PropertyValue(PropertyValueKind.floatingPoint, false, 0, 0, 0.75);
        volPolicy.hasMinimum = true;
        volPolicy.minimum = 0.0;
        volPolicy.hasMaximum = true;
        volPolicy.maximum = 1.0;
        volPolicy.overridableScopes = [ConfigurationScope.userPreferences, ConfigurationScope.runtimeState];
        manifest.settings = [volPolicy];
        assert(builder.upsertManifest(manifest, err), err);

        ConfigurationLayer scriptSettings;
        scriptSettings.sourceIdentifier = "demo_scripting";
        foreach (key; ["language.javascript", "api.core", "api.component", "api.event", "api.input", "api.ui"])
            scriptSettings.entries ~= ConfigurationEntry("scripting." ~ key,
                PropertyValue(PropertyValueKind.boolean, true));
        assert(builder.upsertConfiguration(scriptSettings, err), err);

        // Input definition: keyboard + controller bindings, multiple contexts, global action
        InputDefinitionDocument inputDoc;
        inputDoc.identifier = "controls";
        inputDoc.origin = "game";

        InputContextDefinition gameplayCtx;
        gameplayCtx.identifier = "gameplay";
        gameplayCtx.priority = 10;
        gameplayCtx.consumesMatchedInputs = true;
        gameplayCtx.activeByDefault = true;

        InputContextDefinition menuCtx;
        menuCtx.identifier = "menu";
        menuCtx.priority = 50;
        menuCtx.blocksLowerContexts = true;

        InputContextDefinition globalCtx;
        globalCtx.identifier = "global";
        globalCtx.priority = 100;
        globalCtx.globalContext = true;
        globalCtx.activeByDefault = true;
        inputDoc.contexts = [gameplayCtx, menuCtx, globalCtx];

        InputActionDefinition moveAct;
        moveAct.identifier = "move";
        moveAct.valueKind = InputActionValueKind.vector2;
        InputActionDefinition fireAct;
        fireAct.identifier = "fire";
        fireAct.valueKind = InputActionValueKind.digital;
        InputActionDefinition pauseAct;
        pauseAct.identifier = "pause";
        pauseAct.valueKind = InputActionValueKind.digital;
        pauseAct.globalAction = true;
        pauseAct.allowDuringTextInput = true;
        inputDoc.actions = [moveAct, fireAct, pauseAct];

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
        stickX.deadZone = 0.15;

        InputBindingDefinition fireKey;
        fireKey.identifier = "fire_key";
        fireKey.action = "fire";
        fireKey.context = "gameplay";
        fireKey.kind = InputBindingKind.control;
        fireKey.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.space");

        InputBindingDefinition firePad;
        firePad.identifier = "fire_pad";
        firePad.action = "fire";
        firePad.context = "gameplay";
        firePad.kind = InputBindingKind.control;
        firePad.primary = InputControlMatch(InputDeviceClassification.controller, "", InputControlKind.button, "controller.south");

        InputBindingDefinition pauseKey;
        pauseKey.identifier = "pause_esc";
        pauseKey.action = "pause";
        pauseKey.context = "global";
        pauseKey.kind = InputBindingKind.control;
        pauseKey.primary = InputControlMatch(InputDeviceClassification.keyboard, "", InputControlKind.key, "key.escape");
        inputDoc.bindings = [wasd, stickX, fireKey, firePad, pauseKey];
        assert(builder.upsertInputDefinition(inputDoc, err), err);

        // Startup UI definition (@ui:hud) spanning control families + bindings + actions
        UiControlDescription scoreLbl;
        scoreLbl.kind = UiControlKind.label;
        scoreLbl.identifier = "score_lbl";
        scoreLbl.text = "0";

        UiControlDescription fireBtn;
        fireBtn.kind = UiControlKind.button;
        fireBtn.identifier = "fire_btn";
        fireBtn.text = "Fire";

        UiControlDescription triChk;
        triChk.kind = UiControlKind.checkbox;
        triChk.identifier = "all_chk";
        triChk.value = 1;

        UiControlDescription radA;
        radA.kind = UiControlKind.radioButton;
        radA.identifier = "mode_sim";
        radA.selectionGroup = "mode_grp";

        UiControlDescription sw;
        sw.kind = UiControlKind.toggleSwitch;
        sw.identifier = "assist_sw";
        sw.value = 1;

        UiControlDescription volSlider;
        volSlider.kind = UiControlKind.slider;
        volSlider.identifier = "vol_slider";
        volSlider.minimum = 0.0;
        volSlider.maximum = 1.0;
        volSlider.step = 0.05;
        volSlider.value = 0.75;

        UiControlDescription chatInput;
        chatInput.kind = UiControlKind.textField;
        chatInput.identifier = "chat_input";

        UiControlDescription searchDd;
        searchDd.kind = UiControlKind.dropdown;
        searchDd.identifier = "item_dd";

        UiControlDescription invTree;
        invTree.kind = UiControlKind.collection;
        invTree.identifier = "inv_tree";
        invTree.collection.tree = true;
        UiCollectionItem rItem;
        rItem.id = 1;
        rItem.text = "Primary Gear";
        invTree.collectionItems = [rItem];

        UiControlDescription prog;
        prog.kind = UiControlKind.progress;
        prog.identifier = "load_prog";

        UiControlDescription tabs;
        tabs.kind = UiControlKind.tabs;
        tabs.identifier = "hud_tabs";

        UiControlDescription split;
        split.kind = UiControlKind.splitter;
        split.identifier = "hud_split";

        UiControlDescription scroll;
        scroll.kind = UiControlKind.scrollbar;
        scroll.identifier = "hud_scroll";

        UiControlDescription dlg;
        dlg.kind = UiControlKind.modal;
        dlg.identifier = "settings_dlg";
        dlg.modal.variant = UiModalVariant.dialog;
        dlg.modal.title = "Settings";
        dlg.modal.blocking = true;
        UiModalActionDescription okAct;
        okAct.id = 1;
        okAct.label = "OK";
        okAct.defaultAction = true;
        dlg.modalActions = [okAct];

        UiDefinition hudUi;
        hudUi.identifier = "hud";
        hudUi.theme = "dark";
        hudUi.domainIdentifier = manifest.startupDomains[0].identifier;
        hudUi.root.kind = UiControlKind.column;
        hudUi.root.identifier = "hud_root";
        hudUi.root.children = [scoreLbl, fireBtn, triChk, radA, sw, volSlider,
            chatInput, searchDd, invTree, prog, tabs, split, scroll, dlg];

        UiSelectionGroupDescription modeGrp;
        modeGrp.identifier = "mode_grp";
        modeGrp.policy = UiSelectionPolicy.required;
        hudUi.selectionGroups = [modeGrp];

        UiDefinitionBinding scoreBind;
        scoreBind.controlIdentifier = "score_lbl";
        scoreBind.targetKind = UiDefinitionBindingTargetKind.componentProperty;
        scoreBind.domainIdentifier = manifest.startupDomains[0].identifier;
        scoreBind.entityName = "Beacon";
        scoreBind.componentType = componentIdentifierOf!DemoHeroComponent;
        scoreBind.property = "score";
        scoreBind.direction = UiDefinitionBindingDirection.display;

        UiDefinitionBinding volBind;
        volBind.controlIdentifier = "vol_slider";
        volBind.targetKind = UiDefinitionBindingTargetKind.userPreference;
        volBind.settingIdentifier = "audio.masterVolume";
        volBind.direction = UiDefinitionBindingDirection.both;
        hudUi.bindings = [scoreBind, volBind];

        UiDefinitionAction uiFireAct;
        uiFireAct.controlIdentifier = "fire_btn";
        uiFireAct.triggerEvent = UiEventKind.activated;
        uiFireAct.actionIdentifier = "fire";
        hudUi.actions = [uiFireAct];
        hudUi.scriptHandlers = [UiDefinitionHandler("fire_btn", UiEventKind.activated, "button-handler", "clicked")];
        ScriptDefinition handler;
        handler.identifier = "button-handler";
        handler.language = "javascript";
        handler.resource = "@resource:button-handler.js";
        handler.requiredSurfaces = [ScriptApiSurface.ui];
        handler.handlers = ["clicked"];
        assert(builder.upsertScriptDefinition(handler, err), err);
        const string handlerSource = `
            let clicks = 0;
            function clicked() {
                bluelava.ui_set_text(bluelava.ui_find("hud/fire_btn"), "Fired " + (++clicks));
            }
        `;
        assert(builder.upsertResource(ResourceId(handler.resource), cast(const(ubyte)[]) handlerSource,
            ResourceMetadata.init, err), err);
        assert(builder.upsertUiDefinition(hudUi, err), err);

        // Prefab with DemoHeroComponent + JavaScript gameplay script
        auto prefab = beaconPrefab();
        prefab.entities[0].name = "Beacon";
        prefab.entities[0].scripts = ["@script:demo"];
        prefab.entities[0].components = [
            PrefabComponentTemplate(componentIdentifierOf!DemoHeroComponent),
        ];
        assert(builder.upsertPrefab(prefab, err), err);

        ScriptDefinition script;
        script.identifier = "demo";
        script.language = "javascript";
        script.resource = "@resource:demo.js";
        script.requiredSurfaces = [ScriptApiSurface.core, ScriptApiSurface.component,
            ScriptApiSurface.event, ScriptApiSurface.input, ScriptApiSurface.ui];
        script.entryPoints.initialize = "initialize";
        assert(builder.upsertScriptDefinition(script, err), err);

        const string jsSource = `
            let heroEntity = 0;
            let heroDomain = 0;
            let fireCount = 0;
            let pauseCount = 0;
            let uiEventsSeen = 0;
            function onInputAction(ev) {
                if (ev.action === "fire" && ev.pressed) {
                    fireCount += 1;
                    bluelava.component_set_integer(heroDomain, heroEntity, "bluelava.test.demo_hero", "score", 100 + fireCount * 10);
                }
                if (ev.action === "pause" && ev.pressed) {
                    pauseCount += 1;
                    let lbl = bluelava.ui_find("hud/score_lbl");
                    if (lbl > 0) bluelava.ui_set_text(lbl, "PAUSED:" + pauseCount);
                }
            }
            function onUiEvent(ev) {
                uiEventsSeen += 1;
            }
            function initialize(domain, entity) {
                heroDomain = domain;
                heroEntity = entity;
                bluelava.event_on("input_action", onInputAction);
                bluelava.event_on("ui_event", onUiEvent);
                // Dynamically load a second independent instance of @ui:hud from Wardrobe!
                let settingsInst = bluelava.ui_load_interface("game://@ui:hud", "bluelava.test.player.world", "settings_inst");
                if (settingsInst <= 0) return false;
                let dlg = bluelava.ui_find("settings_inst/settings_dlg");
                if (dlg <= 0) return false;
                // Exercise collection insert + filter and progress update from JS
                let tree = bluelava.ui_find("hud/inv_tree");
                bluelava.ui_collection_insert(tree, 2, 1, "Plasma Torch", 0);
                bluelava.ui_collection_filter(tree, "plasma");
                let prog = bluelava.ui_find("hud/load_prog");
                bluelava.ui_progress_configure(prog, "spinner", "active", 75.0);
                // Rebind fire_key from key.space to key.f via scripting API!
                bluelava.input_rebind("fire_key", "keyboard", "key", "key.f");
                return true;
            }
        `;
        assert(builder.upsertResource(ResourceId(script.resource), cast(const(ubyte)[]) jsSource,
            ResourceMetadata.init, err), err);
    });

    // Pass 1: Full Input (SulfurInputModule) + UI (DemoUiProviderModule) + JS scripting + --user-config
    {
        string err;
        PlayerOptions options;
        options.headless = true;
        options.gamePath = gameLocation;
        options.userConfigPath = userConfigLocation;

        GameDatabase game;
        assert(openGameDatabase(gameLocation, null, game, err), err);
        EngineContext context = createPlayerContext(options, game.manifest.title,
            (EngineContext ctx, const PlayerOptions, WindowRequest) {
                ModuleDescriptor typeMod;
                typeMod.identifier = "bluelava.test.demo_hero_types";
                typeMod.displayName = "Demo Hero Types";
                typeMod.description = "Demo hero component type";
                typeMod.semanticVersion = ModuleVersion(1, 0, 0);
                typeMod.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
                typeMod.executionEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.client];
                typeMod.instanceFactory = () => cast(EngineModule) new DemoHeroTypeModule();
                assert(ctx.modules().registerDescriptor(typeMod) == ModuleRegistrationStatus.success);
                assert(ctx.modules().activateModule(typeMod.identifier) == ModuleActivationStatus.success);
                assert(ctx.types().register!DemoHeroComponent(typeMod.identifier) == TypeRegistrationStatus.success);

                assert(ctx.modules().registerDescriptor(sulfurInputModuleDescriptor(ctx)) == ModuleRegistrationStatus.success);

                ModuleDescriptor uiDesc;
                uiDesc.identifier = "bluelava.ui.demo";
                uiDesc.displayName = "Demo UI";
                uiDesc.description = "Library-neutral in-memory UI test provider";
                uiDesc.semanticVersion = ModuleVersion(1, 0, 0);
                uiDesc.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
                uiDesc.providedCapabilities = [uiCapability];
                uiDesc.executionEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.client];
                uiDesc.instanceFactory = () => cast(EngineModule) new DemoUiProviderModule(ctx);
                assert(ctx.modules().registerDescriptor(uiDesc) == ModuleRegistrationStatus.success);
                return ModuleRegistrationStatus.success;
            });
        scope (exit) context.destroy();

        assert(adoptGameDatabase(context, game, err), err);
        assert(applyGame(context, options, game, err), err);

        auto inputCap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);
        auto demoUi = cast(DemoUiProviderModule) context.modules().capabilityProvider(uiCapability);
        assert(inputCap !is null && demoUi !is null);

        // Startup UI instantiated from Wardrobe BEFORE scripts start!
        auto scoreLbl = demoUi.findControl("hud/score_lbl");
        auto fireBtn = demoUi.findControl("hud/fire_btn");
        auto chatInput = demoUi.findControl("hud/chat_input");
        auto volSlider = demoUi.findControl("hud/vol_slider");
        auto invTree = demoUi.findControl("hud/inv_tree");
        assert(scoreLbl.isValid() && fireBtn.isValid() && chatInput.isValid() && volSlider.isValid());

        // Start real JS gameplay scripts!
        GameplayScripting scripting;
        assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, err), err);
        scope (exit) cast(void) context.modules().deactivateModule(gameplayScriptingModuleIdentifier);

        Domain domain;
        assert(context.domains().lookup(game.manifest.startupDomains[0].identifier, domain));
        assert(domain.start() == DomainStatus.success, scripting.error());

        // Script dynamically loaded @ui:settings, inserted & filtered collection, reconfigured progress, and rebound fire_key -> key.f!
        auto settingsDlg = demoUi.findControl("settings_inst/settings_dlg");
        assert(settingsDlg.isValid());
        assert(demoUi.collectionVisibleCount(invTree) == 1);

        // Component binding synchronizes initial DemoHeroComponent.score (100) to HUD label!
        demoUi.uiManager().uiBindings().synchronize();
        string scoreText;
        assert(demoUi.text(scoreLbl, scoreText) == UiStatus.success && scoreText == "100");

        // Register virtual Keyboard + Controller via real Sulfur Input!
        InputDeviceInfo kbdInfo;
        kbdInfo.name = "Demo Keyboard";
        kbdInfo.classification = InputDeviceClassification.keyboard;
        kbdInfo.persistentId = "kbd-demo";
        InputControlInfo[] kbdControls = [
            InputControlInfo(0, InputControlKind.key, 1, canonicalControlCode("key.space"), 0, "key.space"),
            InputControlInfo(1, InputControlKind.key, 1, canonicalControlCode("key.f"), 0, "key.f"),
            InputControlInfo(2, InputControlKind.key, 1, canonicalControlCode("key.escape"), 0, "key.escape"),
        ];
        InputDeviceHandle kbd;
        InputFailure inFail;
        assert(inputCap.registerVirtualDevice(kbdInfo, kbdControls, kbd) == InputStatus.success);

        InputDeviceInfo padInfo;
        padInfo.name = "Demo Controller";
        padInfo.classification = InputDeviceClassification.controller;
        padInfo.persistentId = "pad-demo";
        InputControlInfo[] padControls = [
            InputControlInfo(0, InputControlKind.button, 1, canonicalControlCode("controller.south"), 0, "controller.south"),
        ];
        InputDeviceHandle pad;
        assert(inputCap.registerVirtualDevice(padInfo, padControls, pad) == InputStatus.success);

        // Keyboard rebound key.f (control index 1) activates "fire" and increments DemoHeroComponent.score via JS onInputAction!
        assert(inputCap.injectControlEvent(kbd, 1, InputControlEventKind.keyPressed, 1.0) == InputStatus.success);
        assert(inputCap.injectControlEvent(kbd, 1, InputControlEventKind.keyReleased, 0.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);

        // Controller button (control index 0) ALSO activates "fire"!
        assert(inputCap.injectControlEvent(pad, 0, InputControlEventKind.buttonPressed, 1.0) == InputStatus.success);
        assert(inputCap.injectControlEvent(pad, 0, InputControlEventKind.buttonReleased, 0.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);

        // UI button fires gameplay action "fire" AND delivers ui_event!
        demoUi.userActivate(fireBtn);
        string caption;
        assert(demoUi.text(fireBtn, caption) == UiStatus.success && caption == "Fired 1", caption);

        // Sync UI bindings -> score should now be 100 + 3*10 = 130!
        demoUi.uiManager().uiBindings().synchronize();
        assert(demoUi.text(scoreLbl, scoreText) == UiStatus.success && scoreText == "130", scoreText);

        // UI userPreference slider updates audio.masterVolume!
        demoUi.userChangeValue(volSlider, 0.45);
        PropertyValue volNow;
        assert(context.configuration().get("audio.masterVolume", volNow) && volNow.floatingValue == 0.45);

        // Text field focus + blocking modal suppress gameplay bindings while keeping global "pause" active!
        assert(demoUi.focusControl(chatInput) == UiStatus.success);
        assert(inputCap.isTextEntryActive());
        assert(inputCap.injectControlEvent(kbd, 1, InputControlEventKind.keyPressed, 1.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
        InputActionState fireSt;
        assert(inputCap.actionState("fire", fireSt) && !fireSt.active);

        // Global action "pause" (key.escape = control index 2) STILL fires during text entry!
        assert(inputCap.injectControlEvent(kbd, 2, InputControlEventKind.keyPressed, 1.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
        assert(demoUi.text(scoreLbl, scoreText) == UiStatus.success && scoreText == "PAUSED:1", scoreText);

        // Open blocking modal -> suppresses gameplay too
        assert(demoUi.openModal(settingsDlg) == UiStatus.success);
        assert(inputCap.isModalBlockingActive());
        assert(demoUi.closeModal(settingsDlg, UiModalCloseReason.escape) == UiStatus.success);
        assert(!inputCap.isModalBlockingActive());

        // Persist user rebinding override to separate --user-config Wardrobe DB!
        assert(inputCap.saveUserPreferences(inFail) == InputStatus.success, inFail.describe());

        // Destroying the domain automatically cleans up all associated UI interfaces!
        assert(domain.destroy() == DomainStatus.success);
        assert(demoUi.uiManager().listInterfaces().length == 0);
    }

    // Pass 2: Re-open the SAME read-only game DB + --user-config DB and verify persisted rebinding (key.f)!
    {
        string err;
        PlayerOptions options;
        options.headless = true;
        options.gamePath = gameLocation;
        options.userConfigPath = userConfigLocation;

        GameDatabase game;
        assert(openGameDatabase(gameLocation, null, game, err), err);
        EngineContext context = createPlayerContext(options, game.manifest.title,
            (EngineContext ctx, const PlayerOptions, WindowRequest) {
                ModuleDescriptor typeMod;
                typeMod.identifier = "bluelava.test.demo_hero_types";
                typeMod.displayName = "Demo Hero Types";
                typeMod.description = "Demo hero component type";
                typeMod.semanticVersion = ModuleVersion(1, 0, 0);
                typeMod.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
                typeMod.executionEnvironments = [ModuleExecutionEnvironment.headless];
                typeMod.instanceFactory = () => cast(EngineModule) new DemoHeroTypeModule();
                assert(ctx.modules().registerDescriptor(typeMod) == ModuleRegistrationStatus.success);
                assert(ctx.modules().activateModule(typeMod.identifier) == ModuleActivationStatus.success);
                assert(ctx.types().register!DemoHeroComponent(typeMod.identifier) == TypeRegistrationStatus.success);
                return ctx.modules().registerDescriptor(sulfurInputModuleDescriptor(ctx));
            });
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, err), err);
        assert(applyGame(context, options, game, err), err);

        auto inputCap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);
        assert(inputCap !is null);
        InputDeviceInfo kbdInfo;
        kbdInfo.name = "Demo Keyboard";
        kbdInfo.classification = InputDeviceClassification.keyboard;
        InputControlInfo[] kbdControls = [
            InputControlInfo(0, InputControlKind.key, 1, canonicalControlCode("key.space"), 0, "key.space"),
            InputControlInfo(1, InputControlKind.key, 1, canonicalControlCode("key.f"), 0, "key.f"),
        ];
        InputDeviceHandle kbd;
        assert(inputCap.registerVirtualDevice(kbdInfo, kbdControls, kbd) == InputStatus.success);

        // Old default key.space (index 0) no longer fires; persisted rebound key.f (index 1) DOES fire!
        assert(inputCap.injectControlEvent(kbd, 0, InputControlEventKind.keyPressed, 1.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
        InputActionState st;
        assert(inputCap.actionState("fire", st) && !st.active);

        assert(inputCap.injectControlEvent(kbd, 1, InputControlEventKind.keyPressed, 1.0) == InputStatus.success);
        assert(context.dispatchEvents() == SULFUR_STATUS_SUCCESS);
        assert(inputCap.actionState("fire", st) && st.active);
    }

    // Pass 3: Headless execution of the EXACT SAME game DB via registerHeadlessProviders (NO Input, NO UI)!
    {
        string err;
        PlayerOptions options;
        options.headless = true;
        options.gamePath = gameLocation;
        GameDatabase game;
        assert(openGameDatabase(gameLocation, null, game, err), err);
        EngineContext context = createPlayerContext(options, game.manifest.title,
            (EngineContext ctx, const PlayerOptions opts, WindowRequest win) {
                ModuleDescriptor typeMod;
                typeMod.identifier = "bluelava.test.demo_hero_types";
                typeMod.displayName = "Demo Hero Types";
                typeMod.description = "Demo hero component type";
                typeMod.semanticVersion = ModuleVersion(1, 0, 0);
                typeMod.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
                typeMod.executionEnvironments = [ModuleExecutionEnvironment.headless];
                typeMod.instanceFactory = () => cast(EngineModule) new DemoHeroTypeModule();
                assert(ctx.modules().registerDescriptor(typeMod) == ModuleRegistrationStatus.success);
                assert(ctx.modules().activateModule(typeMod.identifier) == ModuleActivationStatus.success);
                assert(ctx.types().register!DemoHeroComponent(typeMod.identifier) == TypeRegistrationStatus.success);
                return registerHeadlessProviders(ctx, opts, win);
            });
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, err), err);
        assert(applyGame(context, options, game, err), err);
        assert(context.modules().capabilityProvider(inputCapability) is null);
        assert(context.modules().capabilityProvider(uiCapability) is null);
    }
}

unittest
{
    // Section 19 & 21: End-to-end Player persistence activation (CLI options, Wardrobe save store,
    // single-player local authority, shutdown persistence, and --load-save restoring without
    // duplicating startup prefabs, in headless mode).
    import bluelava.core.persistence;
    import bluelava.player.player : activatePersistenceStores;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;
    import std.path : buildPath;
    import std.uuid : randomUUID;

    // 1. Verify Player CLI option parsing for persistence flags.
    PlayerOptions parsed;
    string parseErr;
    assert(parsePlayerOptions([
        "--headless",
        "--save-store", "saves=/tmp/s.wdb",
        "--load-save", "world=slot-1",
        "--no-local-authority",
        "--new-game",
    ], parsed, parseErr), parseErr);
    assert(parsed.saveStores["saves"] == "/tmp/s.wdb");
    assert(parsed.loadSaves.length == 1);
    assert(parsed.loadSaves[0].scopeIdentifier == "world");
    assert(parsed.loadSaves[0].saveIdentifier == "slot-1");
    assert(!parsed.localAuthority);
    assert(parsed.newGame);

    // 2. Build a real Wardrobe game database with startup prefab, persistence scope, and
    //    lifecycleShutdown trigger, then run headless Player for Session 1 (save on shutdown)
    //    and Session 2 (--load-save restoring persisted state without duplicating startup prefab!).
    string root = buildPath(tempDir(), "bluelava-player-persist-" ~ randomUUID().toString());
    mkdirRecurse(root);
    scope (exit) rmdirRecurse(root);
    string gamePath = buildPath(root, "game.wdb");
    string savePath = buildPath(root, "saves.wdb");

    string err;
    {
        auto writer = WardrobeResourceProvider.open(gamePath, WARDROBE_READ_WRITE, err);
        assert(writer !is null, err);

        Prefab heroPrefab;
        heroPrefab.identifier = "hero";
        heroPrefab.displayName = "Hero";
        PrefabEntityTemplate heroTmpl;
        heroTmpl.localId = "hero";
        heroTmpl.name = "Hero";
        heroTmpl.tags = ["player"];
        heroPrefab.entities = [heroTmpl];
        assert(writer.upsertPrefab(heroPrefab, err), err);

        GameManifest manifest;
        manifest.identifier = "player-persist-demo";
        manifest.title = "Player Persistence Demo";
        manifest.description = "Headless player persistence round-trip";
        manifest.author = "Blue Lava";
        manifest.license = "MIT";
        manifest.gameVersion = ModuleVersion(1, 0, 0);
        manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.client];

        DomainConfig domCfg;
        domCfg.identifier = "world";
        domCfg.name = "World";
        domCfg.description = "Main game world";
        domCfg.stepMode = DomainStepMode.fixed;
        domCfg.fixedDeltaNanoseconds = 10_000_000;
        domCfg.maxElapsedNanoseconds = 80_000_000;
        domCfg.maxFixedSteps = 4;
        manifest.startupDomains = [domCfg];
        manifest.startupInstances = [StartupPrefabInstance("world", "hero")];

        PersistencePolicy shutPolicy;
        shutPolicy.identifier = "shutdown-policy";
        shutPolicy.mode = PersistenceOperationMode.checkpoint;
        shutPolicy.triggers = [PersistenceTriggerKind.lifecycleShutdown];
        manifest.persistence.policies = [shutPolicy];

        PersistenceScopeDefinition worldScope;
        worldScope.identifier = "campaign";
        worldScope.providerIdentifier = "saves";
        worldScope.authority = PersistenceAuthority.authoritativeServer;
        worldScope.policyIdentifiers = ["shutdown-policy"];
        manifest.persistence.scopes = [worldScope];
        manifest.persistence.defaultActiveScopes = ["campaign"];

        assert(writer.upsertManifest(manifest, err), err);
        writer.destroy();

        auto ck = WardrobeResourceProvider.open(gamePath, WARDROBE_READ_WRITE, err);
        assert(ck !is null, err);
        ck.destroy();
    }

    // Session 1: Run headless Player (2 frames) -> instantiates startup prefab, advances simulation,
    //            and triggers shutdown save to saves.wdb!
    PlayerOptions run1;
    run1.headless = true;
    run1.gamePath = gamePath;
    run1.saveStores["saves"] = savePath;
    run1.frames = 2;
    assert(runPlayer(run1, &registerHeadlessProviders) == 0);

    // Session 2: Restore the "shutdown" save through applyGame with --load-save!
    // Verify restored domain has exactly 1 hero entity (startup prefab NOT duplicated!),
    // preserved simulation time > 0, and preserved DomainConfig (maxElapsedNanoseconds/maxFixedSteps).
    GameDatabase game;
    assert(openGameDatabase(gamePath, null, game, err), err);
    PlayerOptions run2;
    run2.headless = true;
    run2.gamePath = gamePath;
    run2.saveStores["saves"] = savePath;
    run2.loadSaves = [PlayerSaveSelection("campaign", "shutdown")];

    auto ctx2 = createPlayerContext(run2, game.manifest.title, &registerHeadlessProviders);
    assert(ctx2 !is null);
    scope (exit) ctx2.destroy();
    assert(adoptGameDatabase(ctx2, game, err), err);
    assert(activatePersistenceStores(ctx2, run2, err), err);
    assert(applyGame(ctx2, run2, game, err), err);
    assert(restoreStartupSaves(ctx2, run2, game.manifest, err), err);

    Domain worldDom;
    assert(ctx2.domains().lookup("world", worldDom));
    assert(worldDom.maxElapsedNanoseconds() == 80_000_000);
    assert(worldDom.maxFixedSteps() == 4);
    assert(worldDom.elapsedSimulationNanoseconds() > 0);
    assert(worldDom.entities().count() == 1); // No duplicate startup hero entity!
}

// Development Player live updater options, production rejection, and runtime live update + failure recovery.
unittest
{
    import bluelava.player.player : DevelopmentCookOutput, DevelopmentLiveSession,
        DevelopmentLiveUpdateResult;

    PlayerOptions opts;
    string err;
    assert(parsePlayerOptions(["--project", "/tmp/proj", "--live-reload-interval-ms", "0"], opts, err), err);
    assert(opts.projectPath == "/tmp/proj");
    assert(opts.hasLiveReloadInterval && opts.liveReloadIntervalMs == 0);
    assert(!opts.noLiveReload);

    assert(parsePlayerOptions(["--project", "/tmp/proj", "--no-live-reload"], opts, err), err);
    assert(opts.noLiveReload);

    assert(!parsePlayerOptions(["--live-reload-interval-ms", "notanumber"], opts, err));

    // Production Player (no --project) rejects dev-only live-reload flags.
    PlayerOptions prodBad;
    prodBad.headless = true;
    prodBad.noLiveReload = true;
    prodBad.frames = 1;
    assert(runPlayer(prodBad, &registerHeadlessProviders) == 1);

    PlayerOptions prodBadInterval;
    prodBadInterval.headless = true;
    prodBadInterval.hasLiveReloadInterval = true;
    prodBadInterval.liveReloadIntervalMs = 100;
    prodBadInterval.frames = 1;
    assert(runPlayer(prodBadInterval, &registerHeadlessProviders) == 1);

    // Verify runLocalAuthority polls an injected DevelopmentLiveSession on SULFUR_RUNTIME_BEGIN_TICK,
    // survives a live cooking error without terminating the runtime, and recovers on a subsequent tick!
    static final class ScriptedLiveSession : DevelopmentLiveSession
    {
        size_t pollCount;
        bool sawFailure;
        bool sawRecovery;

        DevelopmentLiveUpdateResult poll(EngineContext ctx)
        {
            ++pollCount;
            DevelopmentLiveUpdateResult res;
            res.checked = true;
            if (pollCount == 1)
            {
                res.ok = false;
                res.errors = ["frontier: ui/hud.json: simulated syntax error"];
                sawFailure = true;
            }
            else if (pollCount == 2)
            {
                res.ok = true;
                res.updated = true;
                res.changedPackages = ["frontier"];
                res.reloadedPointers = ["@asset:sky.txt"];
                sawRecovery = true;
            }
            return res;
        }
    }

    PlayerOptions devOpts;
    devOpts.headless = true;
    devOpts.frames = 3;
    devOpts.liveReloadIntervalMs = 0;
    devOpts.hasLiveReloadInterval = true;

    EngineContext ctx = createPlayerContext(devOpts, "Live Test", &registerHeadlessProviders);
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    GameManifest man = testGameManifest();
    auto session = new ScriptedLiveSession();
    assert(runLocalAuthority(ctx, devOpts, man, null, session) == 0);
    assert(session.pollCount == 3);
    assert(session.sawFailure && session.sawRecovery);

    // --no-live-reload suppresses polling even when a live session is supplied.
    devOpts.noLiveReload = true;
    EngineContext ctxNoLive = createPlayerContext(devOpts, "No Live Test", &registerHeadlessProviders);
    assert(ctxNoLive !is null);
    scope (exit) ctxNoLive.destroy();
    auto skippedSession = new ScriptedLiveSession();
    assert(runLocalAuthority(ctxNoLive, devOpts, man, null, skippedSession) == 0);
    assert(skippedSession.pollCount == 0);
}

// End-to-end Player session management: menu <-> gameplay transitions without restarting,
// Wardrobe strict durability across runs via --continue-game, and checked-close failure exit code.
unittest
{
    import std.conv : to;
    import std.file : exists, mkdirRecurse, rmdirRecurse, tempDir;
    import std.path : buildPath;
    import std.process : thisProcessID;
    import bluelava.core.scripting : ScriptApiSurface, ScriptDefinition;

    PlayerOptions parsed;
    string err;
    assert(parsePlayerOptions(["--continue-game", "--headless"], parsed, err), err);
    assert(parsed.continueGame && parsed.headless);

    string root = buildPath(tempDir(), "bluelava-player-session-" ~ thisProcessID().to!string);
    if (exists(root)) rmdirRecurse(root);
    mkdirRecurse(root);
    scope (exit) { if (exists(root)) rmdirRecurse(root); }

    string gamePath = buildPath(root, "session-game.wdb");
    string savePath = buildPath(root, "session-saves.wdb");

    {
        auto writer = WardrobeResourceProvider.open(gamePath, WARDROBE_READ_WRITE, err);
        assert(writer !is null, err);

        Prefab menuRoot;
        menuRoot.identifier = "menu-root";
        menuRoot.displayName = "Menu Root";
        PrefabEntityTemplate menuTmpl;
        menuTmpl.localId = "menu";
        menuTmpl.name = "MenuEntity";
        menuRoot.entities = [menuTmpl];
        assert(writer.upsertPrefab(menuRoot, err), err);

        Prefab heroPrefab;
        heroPrefab.identifier = "hero";
        heroPrefab.displayName = "Hero";
        PrefabEntityTemplate heroTmpl;
        heroTmpl.localId = "hero";
        heroTmpl.name = "Hero";
        heroTmpl.scripts = ["@script:session-restart"];
        heroPrefab.entities = [heroTmpl];
        assert(writer.upsertPrefab(heroPrefab, err), err);

        enum string restartSource = `
            function update() {
                const generation = bluelava.session_generation();
                if (generation >= 4) return;
                bluelava.session_start_new_game();
                bluelava.session_start_new_game();
                if (bluelava.session_generation() !== generation) {
                    throw new Error("Restart occurred while the gameplay script was still running");
                }
            }
        `;
        ResourceMetadata scriptMeta;
        scriptMeta.mediaType = "application/javascript";
        assert(writer.upsertResource(ResourceId("@resource:session_restart"),
            cast(const(ubyte)[]) restartSource, scriptMeta, err), err);
        ScriptDefinition restartDefinition;
        restartDefinition.identifier = "session-restart";
        restartDefinition.language = "javascript";
        restartDefinition.resource = "@resource:session_restart";
        restartDefinition.entryPoints.update = "update";
        restartDefinition.requiredSurfaces = [ScriptApiSurface.session];
        assert(writer.upsertScriptDefinition(restartDefinition, err), err);

        enum string scriptSource = `
            let startupState;
            function initialize() {
                startupState = bluelava.session_state();
            }
            function update() {
                if (bluelava.session_active_save() === "slot-alpha") {
                    if (startupState !== "active" || bluelava.persistence_get_integer("campaign", "chapter") !== 5) {
                        throw new Error("Startup scripts ran before checkpoint restoration");
                    }
                    return;
                }
                if (bluelava.session_generation() === 0) {
                    if (bluelava.session_state() !== "mainMenu") throw new Error("Expected mainMenu at startup");
                    bluelava.session_start_new_game();
                    if (bluelava.session_generation() !== 1) throw new Error("Expected synchronous start from menu");
                    return;
                }
                if (bluelava.session_generation() === 4) {
                    bluelava.persistence_set_integer("campaign", "chapter", 5);
                    bluelava.session_save_game("campaign", "slot-alpha", "Chapter 5");
                    bluelava.session_pause();
                    if (bluelava.session_state() !== "paused") {
                        throw new Error("Expected paused");
                    }
                    bluelava.session_resume();
                    bluelava.session_return_to_menu(0);
                    if (bluelava.session_state() !== "mainMenu") {
                        throw new Error("Expected mainMenu after return");
                    }
                    bluelava.session_continue_game("campaign");
                    if (bluelava.persistence_get_integer("campaign", "chapter") !== 5) {
                        throw new Error("Expected chapter 5 after continue");
                    }
                    bluelava.session_exit(0);
                }
            }
        `;
        assert(writer.upsertResource(ResourceId("@resource:session_driver"),
            cast(const(ubyte)[]) scriptSource, scriptMeta, err), err);

        ScriptDefinition sDef;
        sDef.identifier = "session-driver";
        sDef.language = "javascript";
        sDef.resource = "@resource:session_driver";
        sDef.entryPoints.initialize = "initialize";
        sDef.entryPoints.update = "update";
        sDef.requiredSurfaces = [ScriptApiSurface.session, ScriptApiSurface.persistence];
        assert(writer.upsertScriptDefinition(sDef, err), err);

        GameManifest manifest;
        manifest.identifier = "player-session-demo";
        manifest.title = "Player Session Demo";
        manifest.description = "Headless session lifecycle test";
        manifest.author = "Blue Lava";
        manifest.license = "MIT";
        manifest.gameVersion = ModuleVersion(1, 0, 0);
        manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.client];
        manifest.scripts = ["@script:session-driver"];

        DomainConfig menuDom;
        menuDom.identifier = "menu";
        menuDom.name = "Main Menu";
        menuDom.description = "Main menu domain";
        menuDom.stepMode = DomainStepMode.fixed;
        menuDom.fixedDeltaNanoseconds = 16_666_667;

        DomainConfig worldDom;
        worldDom.identifier = "world";
        worldDom.name = "World";
        worldDom.description = "Gameplay world domain";
        worldDom.stepMode = DomainStepMode.fixed;
        worldDom.fixedDeltaNanoseconds = 16_666_667;

        manifest.startupDomains = [menuDom, worldDom];
        manifest.startupInstances = [
            StartupPrefabInstance("menu", "menu-root"),
            StartupPrefabInstance("world", "hero"),
        ];

        PersistencePolicy campaignPolicy;
        campaignPolicy.identifier = "campaign-policy";
        campaignPolicy.mode = PersistenceOperationMode.checkpoint;
        campaignPolicy.domainRules = [PersistenceRule("world", true)];
        campaignPolicy.triggers = [PersistenceTriggerKind.explicitOnly];
        manifest.persistence.policies = [campaignPolicy];

        PersistenceScopeDefinition campaignScope;
        campaignScope.identifier = "campaign";
        campaignScope.providerIdentifier = "saves";
        campaignScope.authority = PersistenceAuthority.authoritativeServer;
        campaignScope.policyIdentifiers = ["campaign-policy"];
        campaignScope.allowScriptRead = true;
        campaignScope.allowScriptWrite = true;
        campaignScope.allowScriptSave = true;
        campaignScope.allowScriptRestore = true;
        manifest.persistence.scopes = [campaignScope];
        manifest.persistence.defaultActiveScopes = ["campaign"];

        manifest.session.menuDomains = ["menu"];
        manifest.session.gameplayDomains = ["world"];
        manifest.session.sessionPersistenceScopes = ["campaign"];
        manifest.session.defaultSaveScope = "campaign";
        manifest.session.startInMainMenu = true;

        assert(validateGameManifest(manifest) == ManifestStatus.success);
        assert(writer.upsertManifest(manifest, err), err);

        ConfigurationLayer devCfg;
        devCfg.scopeLevel = ConfigurationScope.gameDeveloper;
        devCfg.sourceIdentifier = "game";
        devCfg.entries = [
            ConfigurationEntry("scripting.language.javascript", propBool(true)),
            ConfigurationEntry("scripting.api.session", propBool(true)),
            ConfigurationEntry("scripting.api.persistence", propBool(true)),
        ];
        assert(writer.upsertConfiguration(devCfg, err), err);
        assert(writer.closeChecked(err), err);
    }

    // Run 1: Launches in mainMenu, script exercises new game -> save -> pause -> resume ->
    // return to menu -> continue -> clean exit (with checked close of Wardrobe save store).
    PlayerOptions run1;
    run1.headless = true;
    run1.gamePath = gamePath;
    run1.saveStores["saves"] = savePath;
    assert(runPlayer(run1, &registerHeadlessProviders) == 0);

    // Run 2: Launches with --continue-game against the same Wardrobe save store
    // and verifies the durably persisted save restores cleanly!
    PlayerOptions run2;
    run2.headless = true;
    run2.gamePath = gamePath;
    run2.saveStores["saves"] = savePath;
    run2.continueGame = true;
    run2.frames = 2;
    assert(runPlayer(run2, &registerHeadlessProviders) == 0);

    run2.continueGame = false;
    run2.loadSaves = [PlayerSaveSelection("campaign", "slot-alpha")];
    assert(runPlayer(run2, &registerHeadlessProviders) == 0);

    // Verify checked-close failure during runLocalAuthority shutdown returns non-zero exit code.
    PlayerOptions closeFailOpts;
    closeFailOpts.headless = true;
    closeFailOpts.frames = 1;
    auto closeCtx = createPlayerContext(closeFailOpts, "Close Fail Test", &registerHeadlessProviders);
    assert(closeCtx !is null);
    scope (exit) closeCtx.destroy();
    auto failStore = new MemoryPersistenceStorageProvider("saves");
    failStore.failNextClose = true;
    failStore.injectedError = "Simulated shutdown close failure";
    assert(closeCtx.persistence().registerStorageProvider("saves", failStore,
        PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);
    GameManifest minimalMan = testGameManifest();
    assert(runLocalAuthority(closeCtx, closeFailOpts, minimalMan) == 1);
}

/// WebAssembly module whose `initialize(domain, entity, delta)` and `tick(domain, delta)` exports
/// loop the given numbers of times.
private immutable(ubyte)[] loopingModule(long initializeLoops, long tickLoops)
{
    static immutable(ubyte)[] function_(ubyte counter, long loops)
    {
        immutable(ubyte)[] code = [0x01, 0x01, 0x7e, 0x03, 0x40, 0x20, counter, 0x42, 0x01, 0x7c, 0x22,
            counter, 0x42];
        while (loops >= 0x40)
        {
            code ~= cast(ubyte)(0x80 | (loops & 0x7f));
            loops >>= 7;
        }
        code ~= [cast(ubyte) loops, cast(ubyte) 0x54, cast(ubyte) 0x0d, cast(ubyte) 0x00, cast(ubyte) 0x0b,
            cast(ubyte) 0x0b];
        return cast(ubyte) code.length ~ code;
    }
    immutable(ubyte)[] bodies = cast(ubyte) 2 ~ function_(3, initializeLoops) ~ function_(2, tickLoops);
    immutable(ubyte)[] header = [
        0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0c, 0x02, 0x60,
        0x03, 0x7e, 0x7e, 0x7e, 0x00, 0x60, 0x02, 0x7e, 0x7e, 0x00, 0x03, 0x03,
        0x02, 0x00, 0x01, 0x07, 0x15, 0x02, 0x0a, 0x69, 0x6e, 0x69, 0x74, 0x69,
        0x61, 0x6c, 0x69, 0x7a, 0x65, 0x00, 0x00, 0x04, 0x74, 0x69, 0x63, 0x6b,
        0x00, 0x01, 0x0a,
    ];
    return header ~ cast(ubyte) bodies.length ~ bodies;
}

// A game sets the WebAssembly instruction limit in its manifest or its game-developer layer, and
// the Player and the Server enforce it for entry points and parallel systems alike.
unittest
{
    import bluelava.application.host : applyApplicationManifest, createApplicationContext;
    import bluelava.core.scripting : ScriptDefinition, ScriptSystemDefinition,
        scriptingModeSetting, scriptingWebAssemblyInstructionLimitSetting;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.core.system : SystemExecutionMode, SystemPhase;
    import std.algorithm.searching : canFind;

    enum setting = scriptingWebAssemblyInstructionLimitSetting;
    enum Source { none, manifest, layer }
    enum Outcome { runs, initializeFails, tickFails }

    string play(string name, Source source, ulong limit, bool sandboxed, long initializeLoops,
        long tickLoops, ModuleExecutionEnvironment environment, out Outcome outcome)
    {
        string location = testDatabaseLocation("instruction-limit-" ~ name);
        writeGameDatabase(location, (WardrobeResourceProvider builder) {
            string error;
            auto manifest = startupGameManifest();
            manifest.supportedEnvironments ~= ModuleExecutionEnvironment.server;
            manifest.startupInstances = null;
            manifest.startupDomains[0].scripts = ["@script:loops"];
            auto value = PropertyValue(PropertyValueKind.unsignedInteger, false, 0, limit);
            if (source == Source.manifest)
            {
                ConfigurationSettingPolicy declared;
                declared.identifier = setting;
                declared.valueKind = PropertyValueKind.unsignedInteger;
                declared.defaultValue = value;
                manifest.settings = [declared];
            }
            assert(builder.upsertManifest(manifest, error), error);
            ConfigurationLayer settings;
            settings.sourceIdentifier = "game";
            foreach (enabled; ["scripting.language.webassembly", "scripting.api.system"])
                settings.entries ~= ConfigurationEntry(enabled, PropertyValue(PropertyValueKind.boolean, true));
            if (source == Source.layer)
                settings.entries ~= ConfigurationEntry(setting, value);
            if (sandboxed)
                settings.entries ~= ConfigurationEntry(scriptingModeSetting,
                    PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "sandboxed"));
            assert(builder.upsertConfiguration(settings, error), error);

            ScriptDefinition script;
            script.identifier = "loops";
            script.language = "webassembly";
            script.compiled = true;
            script.resource = "@resource:loops.wasm";
            script.requiredSurfaces = [ScriptApiSurface.system];
            script.entryPoints.initialize = "initialize";
            ScriptSystemDefinition system;
            system.descriptor.identifier = "test.loops.tick";
            system.descriptor.displayName = system.descriptor.identifier;
            system.descriptor.phase = SystemPhase.fixedUpdate;
            system.descriptor.executionMode = SystemExecutionMode.parallel;
            system.descriptor.workEstimate = 1_048_576;
            system.entryPoint = "tick";
            script.systems = [system];
            assert(builder.upsertScriptDefinition(script, error), error);
            assert(builder.upsertResource(ResourceId(script.resource),
                loopingModule(initializeLoops, tickLoops), ResourceMetadata.init, error), error);
        });
        scope (exit) rmdirRecurse(location);

        string error;
        PlayerOptions options;
        options.headless = true;
        options.gamePath = location;
        GameDatabase game;
        assert(openGameDatabase(location, null, game, error), error);
        auto context = createApplicationContext(environment);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        if (environment == ModuleExecutionEnvironment.server)
        {
            assert(applyApplicationManifest(context, options, game, error), error);
        }
        else
        {
            assert(applyGame(context, options, game, error), error);
        }
        GameplayScripting scripting;
        if (!GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error))
        {
            outcome = Outcome.initializeFails;
            return error;
        }
        Domain domain;
        assert(context.domains().lookup(game.manifest.startupDomains[0].identifier, domain));
        if (domain.start() != DomainStatus.success)
        {
            outcome = Outcome.initializeFails;
            return scripting.error();
        }
        cast(void) domain.advanceRealTime(16_666_667);
        outcome = domain.lastStatus() == DomainStatus.success ? Outcome.runs : Outcome.tickFails;
        return outcome == Outcome.runs ? null : scripting.error();
    }

    foreach (environment; [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.server])
    {
        Outcome outcome;
        string message = play("default", Source.none, 0, false, 1_000, 1_000, environment, outcome);
        assert(outcome == Outcome.runs, message);

        foreach (source; [Source.manifest, Source.layer])
        {
            message = play("low", source, 2_000, false, 1_000, 10, environment, outcome);
            assert(outcome == Outcome.initializeFails && message.canFind("instruction limit"), message);
            message = play("low-system", source, 2_000, false, 10, 1_000, environment, outcome);
            assert(outcome == Outcome.tickFails, message);
            message = play("high", source, int.max, false, 2_000_000, 2_000_000, environment, outcome);
            assert(outcome == Outcome.runs, message);
        }

        version (Posix)
        {
            message = play("sandbox", Source.none, 0, true, 1_000, 1_000, environment, outcome);
            assert(outcome == Outcome.runs, message);
            message = play("sandbox-limit", Source.layer, 2_000, true, 10, 10, environment, outcome);
            assert(outcome == Outcome.initializeFails && message.canFind(setting), message);
        }
    }
}

/// WebAssembly game script that stops a playing cutscene in its first update and destroys one in
/// its second. It traps unless each `stopped` event arrives between two updates, never during one.
private immutable(ubyte)[] cutsceneModule = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x1e, 0x05, 0x60,
    0x04, 0x7f, 0x7f, 0x7f, 0x7f, 0x01, 0x7e, 0x60, 0x03, 0x7e, 0x7f, 0x7f,
    0x01, 0x7e, 0x60, 0x01, 0x7e, 0x00, 0x60, 0x03, 0x7e, 0x7e, 0x7e, 0x00,
    0x60, 0x00, 0x01, 0x7e, 0x02, 0x84, 0x01, 0x05, 0x08, 0x62, 0x6c, 0x75,
    0x65, 0x6c, 0x61, 0x76, 0x61, 0x0f, 0x65, 0x76, 0x65, 0x6e, 0x74, 0x5f,
    0x6f, 0x6e, 0x5f, 0x68, 0x61, 0x6e, 0x64, 0x6c, 0x65, 0x00, 0x00, 0x08,
    0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0d, 0x65, 0x76, 0x65,
    0x6e, 0x74, 0x5f, 0x69, 0x6e, 0x74, 0x65, 0x67, 0x65, 0x72, 0x00, 0x01,
    0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0e, 0x63, 0x75,
    0x74, 0x73, 0x63, 0x65, 0x6e, 0x65, 0x5f, 0x73, 0x74, 0x61, 0x72, 0x74,
    0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0d,
    0x63, 0x75, 0x74, 0x73, 0x63, 0x65, 0x6e, 0x65, 0x5f, 0x73, 0x74, 0x6f,
    0x70, 0x00, 0x02, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61,
    0x10, 0x63, 0x75, 0x74, 0x73, 0x63, 0x65, 0x6e, 0x65, 0x5f, 0x64, 0x65,
    0x73, 0x74, 0x72, 0x6f, 0x79, 0x00, 0x02, 0x03, 0x07, 0x06, 0x03, 0x02,
    0x02, 0x04, 0x03, 0x03, 0x05, 0x03, 0x01, 0x00, 0x01, 0x06, 0x0b, 0x02,
    0x7e, 0x01, 0x42, 0x00, 0x0b, 0x7e, 0x01, 0x42, 0x00, 0x0b, 0x07, 0x2f,
    0x05, 0x06, 0x6d, 0x65, 0x6d, 0x6f, 0x72, 0x79, 0x02, 0x00, 0x05, 0x73,
    0x65, 0x74, 0x75, 0x70, 0x00, 0x05, 0x08, 0x72, 0x65, 0x63, 0x65, 0x69,
    0x76, 0x65, 0x64, 0x00, 0x06, 0x06, 0x75, 0x70, 0x64, 0x61, 0x74, 0x65,
    0x00, 0x09, 0x06, 0x76, 0x65, 0x72, 0x69, 0x66, 0x79, 0x00, 0x0a, 0x0a,
    0x78, 0x06, 0x0d, 0x00, 0x41, 0x00, 0x41, 0x0e, 0x41, 0x10, 0x41, 0x08,
    0x10, 0x00, 0x1a, 0x0b, 0x18, 0x00, 0x20, 0x00, 0x41, 0x18, 0x41, 0x04,
    0x10, 0x01, 0x42, 0x03, 0x52, 0x04, 0x40, 0x00, 0x0b, 0x23, 0x00, 0x42,
    0x01, 0x7c, 0x24, 0x00, 0x0b, 0x0b, 0x00, 0x23, 0x00, 0x20, 0x00, 0x52,
    0x04, 0x40, 0x00, 0x0b, 0x0b, 0x0c, 0x00, 0x41, 0x20, 0x41, 0x16, 0x41,
    0x00, 0x41, 0x00, 0x10, 0x02, 0x0b, 0x2f, 0x00, 0x23, 0x01, 0x10, 0x07,
    0x23, 0x01, 0x50, 0x04, 0x40, 0x10, 0x08, 0x10, 0x03, 0x0b, 0x23, 0x01,
    0x42, 0x01, 0x51, 0x04, 0x40, 0x10, 0x08, 0x10, 0x04, 0x0b, 0x23, 0x01,
    0x10, 0x07, 0x23, 0x01, 0x42, 0x02, 0x54, 0x04, 0x40, 0x23, 0x01, 0x42,
    0x01, 0x7c, 0x24, 0x01, 0x0b, 0x0b, 0x06, 0x00, 0x42, 0x02, 0x10, 0x07,
    0x0b, 0x0b, 0x45, 0x04, 0x00, 0x41, 0x00, 0x0b, 0x0e, 0x63, 0x75, 0x74,
    0x73, 0x63, 0x65, 0x6e, 0x65, 0x5f, 0x65, 0x76, 0x65, 0x6e, 0x74, 0x00,
    0x41, 0x10, 0x0b, 0x08, 0x72, 0x65, 0x63, 0x65, 0x69, 0x76, 0x65, 0x64,
    0x00, 0x41, 0x18, 0x0b, 0x04, 0x6b, 0x69, 0x6e, 0x64, 0x00, 0x41, 0x20,
    0x0b, 0x16, 0x67, 0x61, 0x6d, 0x65, 0x3a, 0x2f, 0x2f, 0x40, 0x63, 0x75,
    0x74, 0x73, 0x63, 0x65, 0x6e, 0x65, 0x3a, 0x69, 0x6e, 0x74, 0x72, 0x6f,
];

// A WebAssembly script subscribed to `cutscene_event` stops and destroys playing cutscenes, in-process
// and through a sandbox worker, and receives each event after its call returns.
unittest
{
    import bluelava.core.scripting : ScriptDefinition, scriptingModeSetting;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.modules.cutscene.api : CutsceneDefinition, CutsceneSegment, cutsceneCapability;

    void play(string mode)
    {
        string location = testDatabaseLocation("cutscene-events-" ~ mode);
        writeGameDatabase(location, (WardrobeResourceProvider builder) {
            string error;
            auto manifest = testGameManifest();
            manifest.requiredCapabilities = [cutsceneCapability];
            manifest.scripts = ["@script:cinematics"];
            assert(builder.upsertManifest(manifest, error), error);

            ConfigurationLayer settings;
            settings.sourceIdentifier = "cinematics";
            foreach (key; ["scripting.language.webassembly", "scripting.api.event", "scripting.api.cutscene"])
                settings.entries ~= ConfigurationEntry(key, PropertyValue(PropertyValueKind.boolean, true));
            settings.entries ~= ConfigurationEntry(scriptingModeSetting,
                PropertyValue(PropertyValueKind.string, false, 0, 0, 0, mode));
            assert(builder.upsertConfiguration(settings, error), error);

            CutsceneDefinition cutscene;
            cutscene.identifier = "intro";
            cutscene.segments = [CutsceneSegment("only", 60_000_000_000)];
            assert(builder.upsertCutsceneDefinition(cutscene, error), error);

            ScriptDefinition script;
            script.identifier = "cinematics";
            script.language = "webassembly";
            script.compiled = true;
            script.resource = "@resource:cinematics.wasm";
            script.requiredSurfaces = [ScriptApiSurface.event, ScriptApiSurface.cutscene];
            script.entryPoints.initialize = "setup";
            script.entryPoints.update = "update";
            script.entryPoints.destroy = "verify";
            assert(builder.upsertScriptDefinition(script, error), error);
            assert(builder.upsertResource(ResourceId(script.resource), cutsceneModule,
                ResourceMetadata.init, error), error);
        });
        scope (exit) rmdirRecurse(location);

        string error;
        PlayerOptions options;
        options.headless = true;
        options.gamePath = location;
        GameDatabase game;
        assert(openGameDatabase(location, null, game, error), error);
        auto context = createPlayerContext(options, game.manifest.title, &registerHeadlessProviders);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(applyGame(context, options, game, error), error);
        GameplayScripting scripting;
        assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
        assert(context.initialize() == SULFUR_STATUS_SUCCESS);
        foreach (update; 0 .. 3)
        {
            assert(context.tick() == SULFUR_STATUS_SUCCESS, mode ~ ": " ~ scripting.error());
            assert(sulfur_event_loop_poll(context.eventLoop()) == SULFUR_STATUS_SUCCESS);
        }
        assert(scripting.finish(), mode ~ ": " ~ scripting.error());
    }

    play("restricted");
    version (Posix)
        play("sandboxed");
}

/// WebAssembly game script whose `setup` gives the control `tooltip` order -3 and the interface
/// `pause` order 20.
private immutable(ubyte)[] stackingModule = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x12, 0x03, 0x60,
    0x02, 0x7f, 0x7f, 0x01, 0x7e, 0x60, 0x02, 0x7e, 0x7e, 0x00, 0x60, 0x03,
    0x7e, 0x7e, 0x7e, 0x00, 0x02, 0x7d, 0x04, 0x08, 0x62, 0x6c, 0x75, 0x65,
    0x6c, 0x61, 0x76, 0x61, 0x07, 0x75, 0x69, 0x5f, 0x66, 0x69, 0x6e, 0x64,
    0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x11,
    0x75, 0x69, 0x5f, 0x66, 0x69, 0x6e, 0x64, 0x5f, 0x69, 0x6e, 0x74, 0x65,
    0x72, 0x66, 0x61, 0x63, 0x65, 0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65,
    0x6c, 0x61, 0x76, 0x61, 0x15, 0x75, 0x69, 0x5f, 0x73, 0x65, 0x74, 0x5f,
    0x73, 0x74, 0x61, 0x63, 0x6b, 0x69, 0x6e, 0x67, 0x5f, 0x6f, 0x72, 0x64,
    0x65, 0x72, 0x00, 0x01, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76,
    0x61, 0x1f, 0x75, 0x69, 0x5f, 0x69, 0x6e, 0x74, 0x65, 0x72, 0x66, 0x61,
    0x63, 0x65, 0x5f, 0x73, 0x65, 0x74, 0x5f, 0x73, 0x74, 0x61, 0x63, 0x6b,
    0x69, 0x6e, 0x67, 0x5f, 0x6f, 0x72, 0x64, 0x65, 0x72, 0x00, 0x01, 0x03,
    0x02, 0x01, 0x02, 0x05, 0x03, 0x01, 0x00, 0x01, 0x07, 0x12, 0x02, 0x06,
    0x6d, 0x65, 0x6d, 0x6f, 0x72, 0x79, 0x02, 0x00, 0x05, 0x73, 0x65, 0x74,
    0x75, 0x70, 0x00, 0x04, 0x0a, 0x18, 0x01, 0x16, 0x00, 0x41, 0x00, 0x41,
    0x07, 0x10, 0x00, 0x42, 0x7d, 0x10, 0x02, 0x41, 0x10, 0x41, 0x05, 0x10,
    0x01, 0x42, 0x14, 0x10, 0x03, 0x0b, 0x0b, 0x17, 0x02, 0x00, 0x41, 0x00,
    0x0b, 0x07, 0x74, 0x6f, 0x6f, 0x6c, 0x74, 0x69, 0x70, 0x00, 0x41, 0x10,
    0x0b, 0x05, 0x70, 0x61, 0x75, 0x73, 0x65,
];

// A WebAssembly script sets stacking orders, in-process and through a sandbox worker.
unittest
{
    import bluelava.core.scripting : ScriptDefinition, scriptingModeSetting;
    import bluelava.core.scripting_runtime : GameplayScripting;
    import bluelava.modules.ui.api;
    import bluelava.modules.ui.manager : UiInstantiateOptions;

    void play(string mode)
    {
        string location = testDatabaseLocation("stacking-order-" ~ mode);
        writeGameDatabase(location, (WardrobeResourceProvider builder) {
            string error;
            auto manifest = testGameManifest();
            manifest.requiredCapabilities = [uiCapability];
            manifest.scripts = ["@script:stacking"];
            assert(builder.upsertManifest(manifest, error), error);

            ConfigurationLayer settings;
            settings.sourceIdentifier = "stacking";
            foreach (key; ["scripting.language.webassembly", "scripting.api.ui"])
                settings.entries ~= ConfigurationEntry(key, PropertyValue(PropertyValueKind.boolean, true));
            settings.entries ~= ConfigurationEntry(scriptingModeSetting,
                PropertyValue(PropertyValueKind.string, false, 0, 0, 0, mode));
            assert(builder.upsertConfiguration(settings, error), error);

            ScriptDefinition script;
            script.identifier = "stacking";
            script.language = "webassembly";
            script.compiled = true;
            script.resource = "@resource:stacking.wasm";
            script.requiredSurfaces = [ScriptApiSurface.ui];
            script.entryPoints.initialize = "setup";
            assert(builder.upsertScriptDefinition(script, error), error);
            assert(builder.upsertResource(ResourceId(script.resource), stackingModule,
                ResourceMetadata.init, error), error);
        });
        scope (exit) rmdirRecurse(location);

        string error;
        PlayerOptions options;
        options.headless = true;
        options.gamePath = location;
        GameDatabase game;
        assert(openGameDatabase(location, null, game, error), error);
        auto context = createPlayerContext(options, game.manifest.title,
            &registerDemoUi);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        assert(applyGame(context, options, game, error), error);

        auto ui = cast(DemoUiProviderModule) context.modules().capabilityProvider(uiCapability);
        assert(ui !is null);
        UiControlDescription tooltip;
        tooltip.kind = UiControlKind.label;
        tooltip.identifier = "tooltip";
        UiControlHandle control;
        UiFailure failure;
        assert(ui.createControl(UiControlHandle.init, tooltip, control, failure) == UiStatus.success);
        UiDefinition definition;
        definition.identifier = "menu";
        definition.root.kind = UiControlKind.column;
        UiInstantiateOptions instance;
        instance.instanceIdentifier = "pause";
        UiInterfaceHandle menu;
        assert(ui.uiManager().instantiateDefinition(definition, "", instance, menu, failure) == UiStatus.success,
            failure.describe());

        GameplayScripting scripting;
        assert(GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error), error);
        assert(context.initialize() == SULFUR_STATUS_SUCCESS);
        assert(context.tick() == SULFUR_STATUS_SUCCESS, mode ~ ": " ~ scripting.error());
        assert(ui.ctrls[control.value].stackingOrder == -3);
        assert(ui.ctrls[ui.uiManager().interfaceRoot(menu).value].stackingOrder == 20);
        assert(scripting.finish(), mode ~ ": " ~ scripting.error());
    }

    play("restricted");
    version (Posix)
        play("sandboxed");
}

private ModuleRegistrationStatus registerDemoUi(EngineContext engine, const PlayerOptions, WindowRequest)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.ui.demo";
    descriptor.displayName = "Demo UI";
    descriptor.description = "Library-neutral in-memory UI test provider";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.providedCapabilities = [uiCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.instanceFactory = () => cast(EngineModule) new DemoUiProviderModule(engine);
    return engine.modules().registerDescriptor(descriptor);
}

unittest
{
    import bluelava.player.dev_selection : SelectionPlaytest;
    import bluelava.modules.ui.api : UiDefinition, UiControlKind;

    PlayerOptions options;
    string error;
    assert(!parsePlayerOptions(["--project", "game", "--domain", "two"], options, error));
    assert(!parsePlayerOptions(["--interface", "hud"], options, error));
    assert(!parsePlayerOptions!true(["--domain", "two"], options, error));
    foreach (conflict; [["--interface", "hud"], ["--domain", "one"], ["--continue-game"],
        ["--new-game"], ["--load-save", "slot=1"]])
        assert(!parsePlayerOptions!true(["--project", "game", "--domain", "two"] ~ conflict, options, error));
    assert(!parsePlayerOptions!true(["--project", "game", "--interface", "hud", "--headless"], options, error));
    assert(parsePlayerOptions!true(["--project", "game", "--interface", "hud"], options, error), error);

    import bluelava.modules.ui.manager : UiInterfaceManager;

    static final class ScreenWatch : SessionLifecycleHandlerBase
    {
        UiInterfaceManager manager;
        size_t transitions;
        bool openedFirst = true;

        this(UiInterfaceManager manager)
        {
            super("test.screen-watch");
            this.manager = manager;
        }

        override SessionStatus onBeforeTransition(ref SessionTransitionContext, out string)
        {
            ++transitions;
            openedFirst = openedFirst && manager.findInterface("overlay").isValid();
            return SessionStatus.success;
        }
    }

    string location = testDatabaseLocation("playtest");
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string err;
        auto manifest = testGameManifest();
        manifest.requiredCapabilities = [uiCapability];
        foreach (name; ["menu", "one", "two"])
            manifest.startupDomains ~= DomainConfig(name, name, name);
        manifest.session.menuDomains = ["menu"];
        manifest.session.gameplayDomains = ["one", "two"];
        manifest.session.startInMainMenu = true;
        manifest.startupInstances = [StartupPrefabInstance("two", beaconPrefab().identifier)];
        manifest.startupInterfaces = [StartupUiInterface("content://@ui:title", "menu", "title"),
            StartupUiInterface("game://@ui:hud", "two", "score"),
            StartupUiInterface("content://@ui:duplicate", "one", "first"),
            StartupUiInterface("content://@ui:duplicate", "two", "second", false),
            StartupUiInterface("content://@ui:overlay", null, "overlay")];
        assert(builder.upsertManifest(manifest, err), err);
        assert(builder.upsertPrefab(beaconPrefab(), err), err);
        foreach (name; ["title", "hud", "options", "duplicate", "broken", "overlay"])
        {
            UiDefinition definition;
            definition.identifier = name;
            definition.root.identifier = "root";
            definition.root.kind = UiControlKind.column;
            if (name == "options") definition.domainIdentifier = "menu";
            if (name == "broken") definition.domainIdentifier = "absent";
            assert(builder.upsertUiDefinition(definition, err), err);
        }
    });
    scope (exit) rmdirRecurse(location);

    options = PlayerOptions.init;
    options.headless = true;
    foreach (choice; ["two", "hud", "options", "duplicate", "broken", "missing", "normal"])
    {
        GameDatabase game;
        assert(openGameDatabase(location, null, game, error), error);
        auto context = createPlayerContext(options, game.manifest.title, &registerDemoUi);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, game, error), error);
        import bluelava.application.host : configureApplication;
        assert(configureApplication(context, options, &game, error), error);
        assert(applyGame(context, options, game, error, choice == "normal"), error);
        auto ui = cast(DemoUiProviderModule) context.modules().capabilityProvider(uiCapability);
        auto manager = ui.uiManager();
        Domain domain;
        if (choice == "normal")
        {
            assert(context.session().enterMainMenu().ok());
            assert(context.session().state() == SessionState.mainMenu);
            assert(manager.findInterface("title").isValid());
            assert(!context.domains().lookup("two", domain));
            continue;
        }
        auto selection = choice == "two" ? new SelectionPlaytest("two", null) :
            new SelectionPlaytest(null, choice);
        if (choice == "duplicate" || choice == "broken" || choice == "missing")
        {
            assert(!selection.start(context, error) && error.length);
            assert(context.domains().enumerate().length == 0);
            continue;
        }
        // A level's scripts look up the global screens as they start, so those are open by then.
        auto watch = new ScreenWatch(manager);
        assert(context.session().registerHandler(watch) == SessionStatus.success);
        assert(selection.start(context, error), error);
        assert(watch.transitions != 0 && watch.openedFirst == (choice == "two"));
        assert(context.domains().lookup("menu", domain));
        assert(!manager.findInterface("title").isValid());
        assert(!context.domains().lookup("one", domain));
        if (choice == "options")
        {
            assert(context.session().state() == SessionState.mainMenu);
            assert(manager.findInterface("options").isValid());
            assert(!context.domains().lookup("two", domain));
        }
        else
        {
            assert(context.session().state() == SessionState.active);
            assert(context.domains().lookup("two", domain) && domain.entities().count() == 1);
            assert(manager.findInterface("score").isValid());
            assert(context.session().enabledGameplayDomains() == ["one", "two"]);
        }
    }
}

// Reopen a packaged timeline in the headless Player. Observe the pose at the audio call
// rather than depending on an audio device or a particular frame rate.
unittest
{
    import bluelava.modules.cutscene.api;
    import bluelava.modules.audio.api;
    import bluelava.modules.scene.entity_api : SceneTransformComponent;
    import std.typecons : BlackHole;
    import core.thread : Thread;
    import core.time : msecs;

    static class Probe : BlackHole!AudioCapability, EngineModule
    {
        Domain world;
        string resource;
        double atPlay = -1;
        override AudioStatus createSound(string domain, SoundSourceComponent source, out SoundHandle handle)
        {
            resource = source.resource;
            handle = SoundHandle(1);
            return AudioStatus.success;
        }
        override AudioStatus play(SoundHandle handle)
        {
            auto entity = world.entities().enumerate()[0];
            atPlay = world.components().get!SceneTransformComponent(entity.reference()).translationX;
            return AudioStatus.success;
        }
        override AudioStatus destroySound(SoundHandle handle) { return AudioStatus.success; }
    }

    string location = testDatabaseLocation("timeline");
    scope (exit) rmdirRecurse(location);
    enum middle = 50_000_000UL;
    enum end = 1_000_000_000UL;
    writeGameDatabase(location, (WardrobeResourceProvider builder) {
        string error;
        auto manifest = startupGameManifest();
        manifest.requiredCapabilities = [sceneCapability, cutsceneCapability, audioCapability];
        assert(builder.upsertManifest(manifest, error), error);
        auto prefab = beaconPrefab();
        PropertyValue authority;
        authority.kind = PropertyValueKind.string;
        authority.stringValue = "gameplay";
        prefab.entities[0].components = [PrefabComponentTemplate("bluelava.scene.transform",
            [PrefabPropertyValue("authority", authority)])];
        assert(builder.upsertPrefab(prefab, error), error);
        CutsceneCue track;
        track.identifier = "move";
        track.kind = CutsceneCueKind.transform;
        track.prefab = prefab.identifier;
        track.localId = "beacon";
        track.authoritative = track.retain = true;
        track.target = "translationX";
        track.durationNanoseconds = end;
        track.keys = [TransformKey(0, 0), TransformKey(middle, 6, KeyInterpolation.step), TransformKey(end, 8)];
        CutsceneCue sound;
        sound.identifier = "click";
        sound.kind = CutsceneCueKind.audio;
        sound.resource = "@audio:click.wav";
        sound.startNanoseconds = middle;
        sound.durationNanoseconds = end - middle;
        CutsceneDefinition def;
        def.identifier = "timeline";
        def.segments = [CutsceneSegment("main", end, false, [track, sound])];
        assert(builder.upsertCutsceneDefinition(def, error), error);
    });
    PlayerOptions options;
    options.headless = true;
    auto context = createPlayerContext(options, "Timeline", &registerHeadlessProviders);
    scope (exit) context.destroy();
    auto probe = new Probe;
    auto descriptor = countingDescriptor(null);
    descriptor.identifier = "test.timeline.audio";
    descriptor.providedCapabilities = [audioCapability];
    descriptor.instanceFactory = () => cast(EngineModule)probe;
    assert(context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.modules().selectCapabilityProvider(audioCapability, descriptor.identifier));
    GameDatabase game;
    string error;
    assert(openGameDatabase(location, null, game, error), error);
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);
    assert(context.domains().lookup("bluelava.test.player.world", probe.world));
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    auto player = cast(CutsceneCapability)context.modules().capabilityProvider(cutsceneCapability);
    CutsceneHandle handle;
    assert(player.start(CutsceneRequest("game://@cutscene:timeline", probe.world.identifier(), false, true),
        handle, error) == CutsceneStatus.success, error);
    foreach (i; 0 .. 200)
    {
        Thread.sleep(2.msecs);
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
        CutsceneProgress progress;
        assert(player.inspect(handle, progress) == CutsceneStatus.success);
        assert(progress.state != CutsceneState.failed, progress.error);
        if (progress.positionNanoseconds < middle)
            assert(probe.atPlay == -1);
        else
            break;
    }
    assert(probe.atPlay == 6 && probe.resource == "game://@audio:click.wav");
}

// A music loop and a UI sound in a packaged game, which has no saved mix at first.
unittest
{
    import bluelava.modules.audio.api;
    import std.algorithm.iteration : map;
    import std.algorithm.searching : maxElement;
    import std.math : abs, isClose;

    float loudness(string mix)
    {
        string location = testDatabaseLocation("audio-mix");
        scope (exit) rmdirRecurse(location);
        writeGameDatabase(location, (WardrobeResourceProvider builder) {
            string error;
            auto manifest = startupGameManifest();
            manifest.requiredCapabilities = [audioCapability];
            assert(builder.upsertManifest(manifest, error), error);
            assert(builder.upsertPrefab(beaconPrefab(), error), error);
            immutable(ubyte)[] tone = [
                0x52, 0x49, 0x46, 0x46, 0x24, 0x10, 0, 0, 0x57, 0x41, 0x56, 0x45,
                0x66, 0x6d, 0x74, 0x20, 16, 0, 0, 0, 1, 0, 1, 0,
                0x80, 0xbb, 0, 0, 0, 0x77, 1, 0, 2, 0, 16, 0, 0x64, 0x61, 0x74, 0x61, 0, 0x10, 0, 0];
            foreach (_; 0 .. 2048)
                tone ~= [0x00, 0x20];
            assert(builder.upsertResource(ResourceId("@audio:tone.wav"), tone, ResourceMetadata.init, error), error);
            if (mix.length)
                assert(builder.upsertResource(ResourceId("@audio:mix.json"), cast(const(ubyte)[]) mix,
                    ResourceMetadata.init, error), error);
        });
        PlayerOptions options;
        options.headless = true;
        auto context = createPlayerContext(options, "Mix", &registerHeadlessProviders);
        scope (exit) context.destroy();
        GameDatabase game;
        string error;
        assert(openGameDatabase(location, null, game, error), error);
        assert(adoptGameDatabase(context, game, error), error);
        assert(applyGame(context, options, game, error), error);
        Domain domain;
        assert(context.domains().lookup("bluelava.test.player.world", domain));
        assert(domain.start() == DomainStatus.success);
        auto audio = cast(AudioCapability) context.modules().capabilityProvider(audioCapability);
        foreach (group; ["music", "ui"])
        {
            SoundSourceComponent source;
            source.resource = "game://@audio:tone.wav";
            source.group = group;
            source.looping = group == "music";
            source.autoplay = true;
            SoundHandle sound;
            assert(audio.createSound(domain.identifier(), source, sound) == AudioStatus.success);
            assert(audio.play(sound) == AudioStatus.success);
        }
        float[] samples;
        assert(audio.render(domain.identifier(), 1024, samples) == AudioStatus.success);
        return samples.map!(sample => abs(sample)).maxElement;
    }

    float full = loudness(null);
    assert(full > 0.1);
    assert(isClose(loudness(`{"formatVersion":1,"master":0.5,"groups":{"music":{"gain":0.5}}}`), full * 3 / 8, 1e-3));
    // Music goes through another group, and a limiter holds both sounds.
    assert(isClose(loudness(`{"formatVersion":1,"groups":{"music":{"gain":0.5,"parent":"world"},
        "world":{"gain":0.5}}}`), full * 5 / 8, 1e-3));
    float limited = loudness(`{"formatVersion":1,"masterEffects":[{"type":"limiter","ceiling":-20}]}`);
    assert(limited > 0.05 && limited <= 0.1003);
}

// A headless system hands work to Sulfur and collects it on a later tick.
// Profiling must neither consume the job nor change the result.
unittest
{
    import bluelava.core.system : SystemDescriptor, SystemPhase, SystemStatus, SystemExecutionContext;
    import bluelava.modules.math.api;
    import bluelava.player.development.profile : FrameCapture, ProfileCounters;
    import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS;
    import std.json : parseJSON, JSONType;

    PlayerOptions options;
    options.headless = true;
    auto context = createPlayerContext(options, null, &registerHeadlessProviders);
    scope (exit) context.destroy();
    assert(context.modules().activateCapabilities([mathCapability]) == ModuleActivationStatus.success);
    auto math = cast(MathCapability) context.modules().capabilityProvider(mathCapability);
    DomainConfig config;
    config.name = config.identifier = config.description = "jobs";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);
    SystemDescriptor producer;
    producer.identifier = producer.displayName = "sum";
    MathWorkloadHandle job;
    ComputeFailure failure;
    assert(domain.systems().register(producer, (ref SystemExecutionContext state) {
        return math.submitArrayOperation(MathArrayOperation.add, [1.0, 2.0], [10.0, 20.0], job, failure)
            == ComputeStatus.success;
    }) == SystemStatus.success);
    assert(domain.start() == DomainStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    auto capture = new FrameCapture(ProfileCounters.init);
    double[] baseline;
    foreach (enabled; [false, true])
    {
        context.development().profiler = enabled ? capture : null;
        if (enabled) capture.frame(0, 7);
        assert(domain.systems().executePhase(SystemPhase.update, 1000) == SystemStatus.success);
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
        if (enabled) capture.frame(1000, 8);
        double[] values;
        assert(math.waitArrayOperation(job, values, failure) == ComputeStatus.success);
        assert(values == [11.0, 22.0]);
        if (!enabled) baseline = values;
        else assert(values == baseline);
    }
    capture.frame(2000, 9);
    auto frames = parseJSON(capture.toJson("jobs", true, false))["frames"].array;
    auto submission = frames[0]["workloads"][0], result = frames[1]["workloads"][0];
    assert(submission["status"].str == "submitted" && submission["id"] == result["id"]);
    assert(result["domain"].str == "jobs" && result["system"].str == "sum");
    assert(result["submittedTick"].integer == 7 && result["completionObservedTick"].integer == 8);
    assert(result["elapsed"].type != JSONType.null_);
    context.development().profiler = null;
}
