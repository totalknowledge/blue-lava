// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player_test;

import bluelava.core.context;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleIdentifier;
import bluelava.modules.ui.api : uiCapability;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleIdentifier;
import bluelava.modules.window.api : windowCapability;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleIdentifier;
import bluelava.player.options;
import bluelava.player.providers : registerLinkedProviders;
import bluelava.player.player : adoptGameDatabase, applyGame, createPlayerContext,
    defaultWindowTitle, gameResourceProvider, registerNativeModules, runLocalAuthority, runPlayer,
    windowTitle;
import bluelava.core.entity_model : Entity;
import bluelava.wardrobe;
import std.file : mkdirRecurse, rmdirRecurse, tempDir;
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
    assert(requestedCapabilities(options).length == 0);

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
    assert(context.modules().activeModuleIdentifiers().length == 0);
    assert(context.modules().activateCapabilities([windowCapability]) ==
        ModuleActivationStatus.unsupportedExecutionEnvironment);
    assert(!context.modules().moduleIsActive(sulfurWindowModuleIdentifier));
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
        assert(registerNativeModules(context, options, null, error), error);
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
        assert(registerNativeModules(context, options, &game, error), error);
        assert(applyGame(context, options, game, error), error);
        assert(context.modules().moduleIsActive("bluelava.test.native-c"));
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
        assert(!registerNativeModules(context, options, &game, error));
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
