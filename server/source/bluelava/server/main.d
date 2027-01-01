// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.server.main;

import bluelava.application.host : adoptGameDatabase, applyApplicationManifest, configureApplication,
    createApplicationContext, discoverAndActivateContentPackages, gameResourceProvider,
    reportUnavailableOptionalModules, restoreStartupSaves,
    runApplicationRuntime, startStartupDomains;
import bluelava.application.multiplayer : AuthorityService, registerAuthenticationGrants, serveOnNetwork;
import bluelava.modules.network.participants : NetworkParticipantBridge;
import bluelava.server.administration : AdministrationService, administrationEnabled;
import bluelava.server.administration_network : AdminNetworkBridge, serveAdministration;
import bluelava.application.options : ApplicationOptions, applicationValueOptions, finalizeNetworkOptions,
    networkUsage, parseApplicationValue;
import bluelava.core.context;
import bluelava.core.scripting_runtime : GameplayScripting;
import bluelava.modules.math.sulfur_provider : sulfurMathModuleDescriptor;
import bluelava.modules.physics.sulfur_provider : sulfurPhysicsModuleDescriptor;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
import bluelava.wardrobe.game_database : GameDatabase, applyStoredConfiguration, openGameDatabase;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY;
import bluelava.wardrobe.package_backend : WardrobePackageBackend;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import core.atomic : MemoryOrder, atomicLoad, atomicStore;
import core.stdc.signal : SIGINT, SIGTERM;
version (Posix) import core.sys.posix.signal : SA_RESTART, sigaction, sigaction_t, sigemptyset;
import std.algorithm.searching : canFind, startsWith;
import std.array : join;
import std.conv : ConvException, to;
import std.path : buildPath, dirName;
import std.stdio : stderr, writeln;

version (BlueLavaWebTransport)
    import bluelava.modules.network.webtransport : sulfurWebTransportModuleDescriptor;

version (BlueLavaServerOffscreen)
{
    import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleDescriptor;
    import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
    import bluelava.modules.shader.sulfur_provider : sulfurShaderModuleDescriptor;
}

version (BlueLavaServerAudio)
    import bluelava.modules.audio.sulfur_provider : sulfurAudioModuleDescriptor;

version (BlueLavaServerVideo)
{
    import bluelava.modules.video.sulfur_provider : sulfurVideoModuleDescriptor;
    version (BlueLavaServerOffscreen)
    {
        import bluelava.modules.video.presentation_sulfur : sulfurVideoPresentationModuleDescriptor;
        import bluelava.modules.video.recording_sulfur : sulfurVideoRecordingModuleDescriptor;
    }
}

private enum applicationName = "bluelava-server";
private enum serverUsage = `Usage: bluelava-server (--game PATH | --content-root PATH) [options]

  --manifest ID              Select a game manifest.
  --deployment-config PATH   Apply deployment settings from a separate read-only Wardrobe database.
                             Administration is off until bluelava.server.admin.enabled is set there.
  --tick-rate HZ             Set the Sulfur Runtime tick rate (default approximately 60 Hz).
  --frames N                 Stop gracefully after N runtime ticks.
  --save-store ID=PATH       Mount a writable Wardrobe persistence store. Repeat for more.
  --load-save SCOPE=SAVE     Restore an exact scope and save before starting. Repeat for more.
  --continue-game            Restore the most recent applicable save.
  --new-game                 Start fresh from the manifest.
  --capability ID            Request an additional capability. Repeat for more.
  --provider CAPABILITY=ID   Select a provider for a capability.
  --module PATH              Register a trusted native module. Repeat for more.
  --no-scripts               Disable gameplay and document scripts.
  --publisher-key HEX        Trust an Ed25519 public key for package verification.
  --expansion ID             Enable an expansion. Use --disable-expansion to disable it.
  --mod ID                   Enable a mod. Use --disable-mod to disable it.
  --mod-dir PATH             Add a cooked mod directory. Repeat for more.
  --mod-order ID1,ID2,...     Set preferred package activation order.
  --allow-mod ID             Authorize executable content from a mod.
  --deny-mod ID              Refuse executable content from a mod.
  --help                     Show this help.

  A game that allows a remote authority is served to remote participants on --network-listen.
  They authenticate with the token grants stored in the deployment configuration database.` ~ networkUsage;

private struct ServerOptions
{
    ApplicationOptions application;
    string deploymentConfigPath;
    ulong tickNanoseconds = 16_666_667;
    bool showHelp;
}

private bool parseServerOptions(const string[] arguments, out ServerOptions options, out string error)
{
    for (size_t index = 0; index < arguments.length; ++index)
    {
        string argument = arguments[index];
        switch (argument)
        {
        case "--help":
            options.showHelp = true;
            continue;
        case "--no-scripts":
            options.application.noScripts = true;
            continue;
        case "--new-game":
            options.application.newGame = true;
            continue;
        case "--continue-game":
            options.application.continueGame = true;
            continue;
        default:
            break;
        }

        if (argument == "--user-config" ||
            (!applicationValueOptions.canFind(argument) && argument != "--deployment-config" &&
                argument != "--tick-rate"))
        {
            error = "unknown option '" ~ argument ~ "'.";
            return false;
        }
        if (++index == arguments.length || arguments[index].length == 0 ||
            arguments[index].startsWith("--"))
        {
            error = "option '" ~ argument ~ "' requires a value.";
            return false;
        }
        string value = arguments[index];
        switch (argument)
        {
        case "--deployment-config":
            options.deploymentConfigPath = value;
            break;
        case "--tick-rate":
            uint tickRate;
            try
            {
                tickRate = value.to!uint;
            }
            catch (ConvException)
            {
                tickRate = 0;
            }
            if (tickRate == 0 || tickRate > 1_000_000_000)
            {
                error = "--tick-rate must be a positive rate with an interval of at least one nanosecond.";
                return false;
            }
            options.tickNanoseconds = 1_000_000_000UL / tickRate;
            break;
        default:
            if (!parseApplicationValue(argument, value, options.application, error))
            {
                return false;
            }
            break;
        }
    }

    if (!options.showHelp)
    {
        const app = options.application;
        if ((app.gamePath.length == 0) == (app.contentRoot.length == 0))
        {
            error = "specify exactly one of --game and --content-root.";
            return false;
        }
        if ((app.continueGame && app.newGame) ||
            ((app.continueGame || app.newGame) && app.loadSaves.length != 0))
        {
            error = "choose one startup mode from --continue-game, --new-game, and --load-save.";
            return false;
        }
    }
    return options.showHelp || finalizeNetworkOptions(options.application, error);
}

private shared int terminationRequested;

private extern(C) void requestTermination(int signal) nothrow @nogc
{
    atomicStore!(MemoryOrder.raw)(terminationRequested, 1);
}

private extern(C) sulfur_status stopOnTermination(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    if (atomicLoad!(MemoryOrder.raw)(terminationRequested) != 0)
    {
        return sulfur_runtime_request_stop(runtime);
    }
    return SULFUR_STATUS_SUCCESS;
}

private int runServer(const ServerOptions options, out string error)
{
    const app = options.application;
    auto context = createApplicationContext(ModuleExecutionEnvironment.server, options.tickNanoseconds);
    if (context is null)
    {
        error = "unable to create the server engine context.";
        return 1;
    }
    scope (exit) context.destroy();

    sulfur_runtime_hook terminationHook;
    auto status = context.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, int.max,
        &stopOnTermination, null, &terminationHook);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        error = "unable to register the termination hook: " ~ sulfur_status_string(status).to!string;
        return 1;
    }

    auto descriptors = [sulfurSceneModuleDescriptor(context), sulfurPhysicsModuleDescriptor(context),
        sulfurMathModuleDescriptor(context)];
    version (BlueLavaWebTransport)
        descriptors ~= sulfurWebTransportModuleDescriptor(context, app.network);
    version (BlueLavaServerOffscreen)
        descriptors ~= [sulfurGraphicsModuleDescriptor(context), sulfurScenePresentationModuleDescriptor(context),
            sulfurShaderModuleDescriptor(context)];
    version (BlueLavaServerAudio)
        descriptors ~= sulfurAudioModuleDescriptor(context);
    version (BlueLavaServerVideo)
    {
        descriptors ~= sulfurVideoModuleDescriptor(context);
        version (BlueLavaServerOffscreen)
            descriptors ~= [sulfurVideoPresentationModuleDescriptor(context),
                sulfurVideoRecordingModuleDescriptor(context)];
    }

    foreach (descriptor; descriptors)
    {
        auto registered = context.modules().registerDescriptor(descriptor);
        if (registered != ModuleRegistrationStatus.success)
        {
            error = "unable to register provider '" ~ descriptor.identifier ~ "': " ~ registered.to!string;
            return 1;
        }
    }

    GameDatabase game;
    bool bundled = app.contentRoot.length != 0;
    if (bundled)
    {
        if (!discoverAndActivateContentPackages(context, app, app.contentRoot,
            buildPath(dirName(app.contentRoot), "mod"), false, false, game, error))
        {
            return 1;
        }
    }
    else if (!openGameDatabase(app.gamePath, app.manifestIdentifier, game, error) ||
        !adoptGameDatabase(context, game, error))
    {
        return 1;
    }

    if (!configureApplication(context, app, &game, error, applicationName))
    {
        return 1;
    }

    if (!applyApplicationManifest(context, app, game, error, app.loadSaves.length != 0, {
        if (bundled)
        {
            PackageResolutionResult result;
            if (!context.packages().activatePackages(context.packages().activePackageOrder(),
                new WardrobePackageBackend(), result))
            {
                error = "unable to activate content packages: " ~ result.errors.join("; ");
                return ManifestStatus.invalidPackageMetadata;
            }
            foreach (warning; result.warnings)
            {
                stderr.writeln(applicationName, ": ", warning);
            }
        }

        if (options.deploymentConfigPath.length != 0)
        {
            auto deployment = WardrobeResourceProvider.open(options.deploymentConfigPath,
                WARDROBE_READ_ONLY, error);
            if (deployment is null)
            {
                error = "unable to open deployment configuration: " ~ error;
                return ManifestStatus.invalidSettingValue;
            }
            scope (exit) deployment.destroy();
            if (!applyStoredConfiguration(context.configuration(), deployment,
                [ConfigurationScope.deployment], ModuleExecutionEnvironment.server, error))
            {
                return ManifestStatus.invalidSettingValue;
            }
        }

        ModuleActivationFailure failure;
        if (context.modules().activateCapabilities(app.capabilities, failure) != ModuleActivationStatus.success)
        {
            error = "unable to activate requested capabilities: " ~ failure.describe();
            return ManifestStatus.invalidModuleRequirement;
        }
        return ManifestStatus.success;
    }))
    {
        return 1;
    }

    reportUnavailableOptionalModules(context, game.manifest, applicationName);

    AuthorityService authority;
    NetworkParticipantBridge bridge;
    AdministrationService administration;
    AdminNetworkBridge administrationBridge;
    scope (exit)
    {
        if (administrationBridge !is null)
        {
            administrationBridge.close();
        }
        if (administration !is null)
        {
            administration.close();
        }
        if (bridge !is null)
        {
            bridge.close();
        }
        if (authority !is null)
        {
            authority.close();
        }
    }
    bool serveAdministrationNow = administrationEnabled(context);
    // Gameplay and administration claim their routes before scripts start, so scripts cannot
    // take them (AD-21). Administration stays available when remote gameplay is disabled.
    if (game.manifest.multiplayer.allowRemoteAuthority || serveAdministrationNow)
    {
        size_t grants;
        if (options.deploymentConfigPath.length != 0)
        {
            auto deployment = WardrobeResourceProvider.open(options.deploymentConfigPath,
                WARDROBE_READ_ONLY, error);
            if (deployment is null)
            {
                error = "unable to open deployment configuration: " ~ error;
                return 1;
            }
            scope (exit) deployment.destroy();
            if (!registerAuthenticationGrants(context, deployment, grants, error))
            {
                return 1;
            }
        }
        if (grants == 0 && (app.network.listener.bindAddress.length != 0 || serveAdministrationNow))
        {
            stderr.writeln(applicationName, ": warning: no authentication grants are configured; ",
                "remote participants and administrators cannot sign in.");
        }
    }
    if (game.manifest.multiplayer.allowRemoteAuthority)
    {
        authority = new AuthorityService(context, game.manifest);
        authority.admitParticipants();
        if (app.network.listener.bindAddress.length != 0 &&
            !serveOnNetwork(context, authority, app.network.listener.serverPath, bridge, error))
        {
            return 1;
        }
    }
    if (serveAdministrationNow)
    {
        version (BlueLavaWebTransport)
        {
            if (!serveAdministration(context, bridge, app.network.listener.certificateFile,
                app.network.listener.privateKeyFile, options.tickNanoseconds,
                () { atomicStore!(MemoryOrder.raw)(terminationRequested, 1); },
                administration, administrationBridge, error))
            {
                return 1;
            }
        }
        else
        {
            error = "administration is enabled, but this server was built without WebTransport.";
            return 1;
        }
    }

    GameplayScripting scripting;
    bool restoring = app.continueGame || app.loadSaves.length != 0;
    if (!app.noScripts &&
        !GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error, restoring))
    {
        return 1;
    }

    // Restoring starts the domains that ran when the game was saved, so scripting must be active.
    if (!restoreStartupSaves(context, app, game.manifest, error))
    {
        return 1;
    }

    if (app.loadSaves.length != 0)
    {
        if (!startStartupDomains(context, app, game.manifest, applicationName, scripting))
        {
            return 1;
        }
    }
    else if (app.continueGame || context.session().effectiveGameplayDomains().length != 0)
    {
        SessionResult session;
        if (app.continueGame)
        {
            session = context.session().continueLatestGame();
        }
        else
        {
            session = context.session().startNewGame();
        }
        if (!session.ok())
        {
            error = "unable to start the authoritative session: " ~ session.error;
            if (scripting !is null && scripting.error().length != 0)
            {
                error ~= ". " ~ scripting.error();
            }
            return 1;
        }
    }

    if (scripting !is null && !scripting.startGameScripts())
    {
        error = scripting.error();
        return 1;
    }

    return runApplicationRuntime(context, app.frames, applicationName, scripting);
}

int main(string[] arguments)
{
    ServerOptions options;
    string error;
    if (!parseServerOptions(arguments[1 .. $], options, error))
    {
        stderr.writeln(applicationName, ": ", error);
        stderr.writeln(serverUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(serverUsage);
        return 0;
    }

    version (Windows)
    {
        import core.stdc.signal : signal, SIG_ERR;
        if (signal(SIGINT, &requestTermination) == SIG_ERR ||
            signal(SIGTERM, &requestTermination) == SIG_ERR)
        {
            stderr.writeln(applicationName, ": unable to install termination signal handlers.");
            return 1;
        }
    }
    else
    {
        sigaction_t action;
        action.sa_handler = &requestTermination;
        action.sa_flags = SA_RESTART;
        if (sigemptyset(&action.sa_mask) != 0 ||
            sigaction(SIGINT, &action, null) != 0 || sigaction(SIGTERM, &action, null) != 0)
        {
            stderr.writeln(applicationName, ": unable to install termination signal handlers.");
            return 1;
        }
    }

    try
    {
        int result = runServer(options, error);
        if (error.length != 0)
        {
            stderr.writeln(applicationName, ": ", error);
        }
        return result;
    }
    catch (Exception failure)
    {
        stderr.writeln(applicationName, ": ", failure.msg);
        return 1;
    }
}
