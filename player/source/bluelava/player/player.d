// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player;

import bluelava.core.context;
import bluelava.player.options;
import bluelava.core.native_modules : NativeLibrary;
import bluelava.wardrobe.game_database : GameDatabase, applyStoredConfiguration, openGameDatabase;
import bluelava.wardrobe.module_discovery : WardrobeModuleDiscovery;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.conv : to;
import std.stdio : stderr;

/// Registers the providers an executable links statically, such as the Sulfur client modules.
/// The headless Player passes none.
alias LinkedProviderRegistration = ModuleRegistrationStatus function(EngineContext context,
    const PlayerOptions options, string windowTitle);

/// Resource provider identifier under which the loaded game database is registered.
enum gameResourceProvider = "game";

/// Window title used when neither the options nor a game supply one.
enum defaultWindowTitle = "Blue Lava Player";

private final class TickLimit
{
    EngineContext context;
    ulong remaining;
}

private extern(C) sulfur_status stopAfterTicks(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    try
    {
        TickLimit limit = cast(TickLimit) user;
        if (limit.remaining > 0 && --limit.remaining == 0)
            return limit.context.requestStop();
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

/// Window title chosen by `--title`, then by the game's manifest, then the Player default.
string windowTitle(const PlayerOptions options, string gameTitle)
{
    if (options.title.length != 0)
        return options.title;
    return gameTitle.length != 0 ? gameTitle : defaultWindowTitle;
}

EngineContext createPlayerContext(const PlayerOptions options, string gameTitle = null,
    LinkedProviderRegistration linkedProviders = null)
{
    EngineConfig config;
    config.mode = EngineExecutionMode.fixedRate;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.tickIntervalNanoseconds = 16_666_667;
    EngineContext context = EngineContext.create(config);
    if (context is null)
        return null;

    context.modules().setExecutionEnvironment(options.headless
        ? ModuleExecutionEnvironment.headless : ModuleExecutionEnvironment.client);
    if (linkedProviders !is null &&
        linkedProviders(context, options, windowTitle(options, gameTitle)) !=
        ModuleRegistrationStatus.success)
    {
        context.destroy();
        return null;
    }
    return context;
}

/// Hands an opened game database to the context, which owns and closes it from then on,
/// and loads prefab definitions from it through the context's resource cache.
bool adoptGameDatabase(EngineContext context, GameDatabase game, out string error)
{
    if (!context.resources().add(gameResourceProvider, game.content))
    {
        game.content.destroy();
        error = "A '" ~ gameResourceProvider ~ "' resource provider is already registered.";
        return false;
    }
    CachedPrefabProvider cached;
    sulfur_status status = CachedPrefabProvider.create(context.resourceCache(), game.content, cached);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        error = "unable to cache prefab definitions: " ~ sulfur_status_string(status).to!string ~ ".";
        return false;
    }
    context.prefabs().setProvider(cached);
    return true;
}

/// Registers the native modules named by `--module`, then every module stored in the game
/// database's `module` drawer. Registration only describes them; the manifest and the requested
/// capabilities decide which ones activate.
bool registerNativeModules(EngineContext context, const PlayerOptions options, GameDatabase* game,
    out string error)
{
    foreach (path; options.modulePaths)
    {
        NativeLibrary library = new NativeLibrary(path);
        if (!library.load(error))
        {
            error = "unable to load the module '" ~ path ~ "': " ~ error;
            return false;
        }
        ModuleRegistrationStatus status = library.registerWith(context.modules(), context.types(), true);
        if (status != ModuleRegistrationStatus.success)
        {
            error = "unable to register the module '" ~ path ~ "': " ~ status.to!string ~ ".";
            return false;
        }
    }

    if (game is null)
        return true;
    auto discovery = new WardrobeModuleDiscovery(game.content, context.modules(), context.types());
    ModuleDescriptor[] descriptors = discovery.discoverDescriptors();
    if (discovery.error().length != 0)
    {
        error = discovery.error() ~ ".";
        return false;
    }
    foreach (descriptor; descriptors)
    {
        ModuleRegistrationStatus status = context.modules().registerDescriptor(descriptor);
        if (status != ModuleRegistrationStatus.success)
        {
            error = "unable to register the game module '" ~ descriptor.identifier ~ "': " ~
                status.to!string ~ ".";
            return false;
        }
    }
    return true;
}

/// Binds the game's manifest, activates its modules and capabilities, and applies configuration
/// from the game database and then from the user's preferences database.
bool applyGame(EngineContext context, const PlayerOptions options, GameDatabase game,
    out string error)
{
    ManifestStatus bound = context.applyManifest(game.manifest);
    if (bound != ManifestStatus.success)
    {
        error = "unable to apply the manifest '" ~ game.manifest.identifier ~ "': " ~
            bound.to!string ~ ".";
        return false;
    }

    ModuleExecutionEnvironment environment = context.modules().actualExecutionEnvironment();
    if (!applyStoredConfiguration(context.configuration(), game.content,
        [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent], environment, error))
        return false;

    if (options.userConfigPath.length != 0)
    {
        WardrobeResourceProvider preferences = WardrobeResourceProvider.open(options.userConfigPath,
            WARDROBE_READ_ONLY, error);
        if (preferences is null)
        {
            error = "unable to open the user configuration '" ~ options.userConfigPath ~ "': " ~ error;
            return false;
        }
        scope (exit) preferences.destroy();
        if (!applyStoredConfiguration(context.configuration(), preferences,
            [ConfigurationScope.userPreferences], environment, error))
            return false;
    }

    foreach (capability; game.manifest.optionalCapabilities)
    {
        if (context.modules().capabilityProvider(capability) is null)
            stderr.writeln("bluelava-player: optional capability '", capability,
                "' is not available in this environment.");
    }
    return true;
}

/// Runs the game as its only authority in this process: starts the startup domains, lets the
/// Sulfur Runtime advance them each tick, then stops them in reverse order and shuts the runtime
/// down. Returns the process exit status.
int runLocalAuthority(EngineContext context, const PlayerOptions options, const GameManifest manifest)
{
    Domain[] started;
    scope (exit)
    {
        foreach_reverse (domain; started)
        {
            if (domain.state() == DomainLifecycleState.running ||
                domain.state() == DomainLifecycleState.paused)
                cast(void) domain.stop();
        }
    }
    foreach (config; manifest.startupDomains)
    {
        Domain domain;
        if (!context.domains().lookup(config.identifier, domain))
        {
            stderr.writeln("bluelava-player: startup domain '", config.identifier, "' does not exist.");
            return 1;
        }
        DomainStatus startStatus = domain.start();
        if (startStatus != DomainStatus.success)
        {
            stderr.writeln("bluelava-player: unable to start the domain '", config.identifier, "': ",
                startStatus.to!string, " ", domain.lastFailedModule(), ".");
            return 1;
        }
        started ~= domain;
    }

    TickLimit limit = new TickLimit();
    limit.context = context;
    limit.remaining = options.frames;
    sulfur_runtime_hook limitHook;
    if (options.frames != 0 && context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0,
        &stopAfterTicks, cast(void*) limit, &limitHook) != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: unable to install the frame limit.");
        return 1;
    }

    sulfur_status status = context.run();
    cast(void) context.shutdown();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: runtime stopped with ",
            sulfur_status_string(status).to!string, ".");
        return 1;
    }
    foreach (domain; started)
    {
        if (domain.lastStatus() != DomainStatus.success)
        {
            stderr.writeln("bluelava-player: the domain '", domain.identifier(), "' failed: ",
                domain.lastStatus().to!string, " ", domain.lastFailedModule(), ".");
            return 1;
        }
    }
    return 0;
}

int runPlayer(const PlayerOptions options, LinkedProviderRegistration linkedProviders = null)
{
    string error;
    GameDatabase game;
    bool hasGame = options.gamePath.length != 0;
    if (hasGame && !openGameDatabase(options.gamePath, options.manifestIdentifier, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    EngineContext context = createPlayerContext(options, game.manifest.title, linkedProviders);
    if (context is null)
    {
        if (hasGame)
            game.content.destroy();
        stderr.writeln("bluelava-player: unable to create the engine context.");
        return 1;
    }
    scope (exit) context.destroy();
    if (hasGame && !adoptGameDatabase(context, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    if (!registerNativeModules(context, options, hasGame ? &game : null, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    foreach (capability, identifier; options.providers)
    {
        if (!context.modules().selectCapabilityProvider(capability, identifier))
        {
            stderr.writeln("bluelava-player: module '", identifier,
                "' is not a registered provider of '", capability, "'.");
            return 1;
        }
    }

    if (hasGame && !applyGame(context, options, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    const(string)[] capabilities = hasGame ? options.capabilities : requestedCapabilities(options);
    ModuleActivationStatus activation = context.modules().activateCapabilities(capabilities);
    if (activation != ModuleActivationStatus.success)
    {
        stderr.writeln("bluelava-player: unable to activate capabilities ",
            capabilities, ": ", activation.to!string, ".");
        return 1;
    }

    return runLocalAuthority(context, options, game.manifest);
}
