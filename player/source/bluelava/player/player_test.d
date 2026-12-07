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
import bluelava.modules.window.api : WindowRequest, windowCapability;
import bluelava.core.scripting : ScriptApiSurface, ScriptBindingProvider, ScriptBindings, ScriptCall,
    ScriptFunction, ScriptSignature, ScriptingConfig, scriptCallTrampoline, scriptingApiSettingPrefix;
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

private enum scriptFixtureSurface = "test.counter";

private final class ScriptFixtureProvider : EngineModule, ScriptBindingProvider
{
    ScriptBindings scriptBindings(const ScriptingConfig configuration)
    {
        ScriptFunction count = ScriptFunction(ScriptApiSurface.core, "fixture_count",
            new ScriptSignature([], SULFUR_EMBED_I64),
            &scriptCallTrampoline!(ScriptFixtureProvider, "count", "fixture_count"), cast(void*) this);
        count.namedSurface = scriptFixtureSurface;
        return ScriptBindings([count]);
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
        foreach (setting; ["language.javascript", "api.core", "api.domain", "api.entity",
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
        if (authorized)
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
    import bluelava.modules.compute.api;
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
            cast(const(ubyte)[]) read("modules/shader/tests/tint.frag.spv"), ResourceMetadata.init, error), error);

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
            cast(const(ubyte)[]) read("modules/compute/tests/scale_offset.spv"), ResourceMetadata.init, error), error);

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
