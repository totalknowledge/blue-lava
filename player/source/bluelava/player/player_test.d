// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player_test;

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
import bluelava.modules.window.api : windowCapability;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleIdentifier;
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
    static ulong sequence;
    return buildPath(tempDir(), format("bluelava-player-%s-%s", label, ++sequence));
}

unittest
{
    PlayerOptions options;
    string error;
    assert(parsePlayerOptions([], options, error));
    assert(!options.headless && options.frames == 0);
    assert(requestedCapabilities(options) == defaultClientCapabilities);

    assert(parsePlayerOptions(["--frames", "3", "--size", "800x600", "--title", "Test",
        "--provider", "bluelava.ui=bluelava.ui.sulfur"], options, error));
    assert(options.frames == 3);
    assert(options.width == 800 && options.height == 600);
    assert(options.title == "Test");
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
    PlayerOptions titled;
    assert(windowTitle(titled, null) == defaultWindowTitle);
    assert(windowTitle(titled, "Game") == "Game");
    titled.title = "Chosen";
    assert(windowTitle(titled, "Game") == "Chosen");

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

private string nativeTestModulePath()
{
    import core.stdc.stdlib : getenv;
    import std.string : fromStringz;

    const(char)* sourceDirectory = getenv("TEST_SRCDIR");
    const(char)* workspace = getenv("TEST_WORKSPACE");
    if (sourceDirectory !is null && workspace !is null)
        return buildPath(sourceDirectory.fromStringz.idup, workspace.fromStringz.idup,
            "native_module_test.so");
    return "bazel-bin/native_module_test.so";
}

// P09: native modules load from the filesystem or from the game database, and failures stop the Player.
unittest
{
    import std.file : read;

    string modulePath = nativeTestModulePath();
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

// Built-in resources: Blue Lava's icon is the default, games and options override it, and the
// resources resolve from the Bazel runfiles whatever the working directory is.
unittest
{
    PlayerOptions options;
    string error;
    assert(parsePlayerOptions(["--icon", "game://@image:icon.png", "--resources", "/opt/res"],
        options, error), error);
    assert(options.iconResource == "game://@image:icon.png");
    assert(options.resourceRoot == "/opt/res");
    assert(!parsePlayerOptions(["--icon", ""], options, error));
    assert(!parsePlayerOptions(["--resources"], options, error));

    PlayerOptions iconed;
    assert(defaultWindowIcon == builtinBrandingIcon);
    assert(windowIcon(iconed, null) == builtinBrandingIcon);
    assert(windowIcon(iconed, "game://@image:icon.png") == "game://@image:icon.png");
    iconed.iconResource = "builtin://branding/logo.png";
    assert(windowIcon(iconed, "game://@image:icon.png") == "builtin://branding/logo.png");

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
        sulfur_image_info info;
        assert(sulfur_image_get_info(image, &info) == SULFUR_STATUS_SUCCESS);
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
    headless.iconResource = "builtin://branding/missing.png";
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
