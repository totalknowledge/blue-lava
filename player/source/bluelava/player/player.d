// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player;

import bluelava.core.builtin_resource : BuiltinResourceMode, BuiltinResourceProvider,
    BuiltinResourceRoot, BuiltinResourceRootStatus, BuiltinResourceSearch, builtinBrandingIcon,
    builtinResourceProvider, builtinResourceRootEnvironment, findBuiltinResourceRoot,
    playerApplicationId;
import bluelava.core.context;
import bluelava.modules.cutscene.api;
import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;
import bluelava.modules.input.api : InputCapability, InputFailure, InputStatus,
    InputUserPreferences, inputCapability;
import bluelava.modules.ui.api : UiCapability, UiFailure, UiInterfaceHandle, UiStatus, uiCapability;
import bluelava.modules.ui.manager : UiInstantiateOptions, UiInterfaceManager, UiManagerAccess;
import bluelava.modules.window.api : WindowRequest;
import bluelava.player.options;
import bluelava.application.multiplayer;
import bluelava.core.command : LocalCommandRoute;
import bluelava.core.protocol : ProtocolIdentity;
import bluelava.modules.input.commands : InputCommandBridge;
import bluelava.modules.network.authority_link : NetworkAuthorityLink;
import bluelava.modules.network.participants : NetworkParticipantBridge;
import bluelava.application.host : applyApplicationManifest, configureApplication,
    createApplicationContext, openUserConfigDatabase,
    reportUnavailableOptionalModules, restoreStartupSaves, runApplicationRuntime, startStartupDomains;
public import bluelava.application.host : activatePersistenceStores, adoptGameDatabase,
    discoverAndActivateContentPackages, gameResourceProvider, playerTrustPolicy, registerNativeModules;
import bluelava.wardrobe.game_database : GameDatabase, openGameDatabase, openPersistenceDatabase;
import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
import bluelava.wardrobe.package_backend : WardrobePackageBackend;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import core.memory : GC;
import std.algorithm.searching : canFind;
import std.array : join;
import std.conv : to;
import std.file : mkdirRecurse;
import std.path : buildPath, dirName, expandTilde, isAbsolute, isValidFilename;
import std.process : environment;
import std.stdio : stderr;

/// Library-neutral result of one development live update poll.
struct DevelopmentLiveUpdateResult
{
    bool checked;
    bool updated;
    bool ok = true;
    bool requiresRestart;
    string[] changedPackages;
    string[] reloadedPointers;
    string[] errors;
}

/// Library-neutral live update session injected ONLY by development Player builds.
/// Production Player binaries never link `bluelava.cooking`.
interface DevelopmentLiveSession
{
    DevelopmentLiveUpdateResult poll(EngineContext context);
}

/// The development Player can supply a one-shot entry point after the game has been loaded.
/// The normal manifest stays bound for future session transitions.
interface DevelopmentPlaytest
{
    bool start(EngineContext context, out string error);
}

/// Tools that development Player builds attach to a running game, such as the Designer overlay. Production
/// Player binaries never link them.
interface DevelopmentTools
{
    /// Adjusts the Runtime before it exists.
    void configure(ref EngineConfig config);
    /// The game's modules are active and no script has run.
    bool attach(EngineContext context, string gameIdentifier, out string error);
    /// The game is about to run.
    void started();
    /// The game ended, or could not start. The context is still alive.
    void finish();
}

/// Output produced by an injected development cooker hook (`bluelava-player-dev`).
/// Production Player never links the cooking library and leaves the hook null.
struct DevelopmentCookOutput
{
    string contentRoot;
    string modRoot;
    bool developmentTrustEnabled;
    DevelopmentLiveSession liveSession;
    DevelopmentPlaytest playtest;
    DevelopmentTools tools;
}

alias DevelopmentProjectCooker = bool function(const PlayerOptions options,
    out DevelopmentCookOutput cooked, out string error);

/// Registers the providers an executable links statically, such as the Sulfur client modules.
/// The headless Player passes the scene and offscreen graphics providers.
alias LinkedProviderRegistration = ModuleRegistrationStatus function(EngineContext context,
    const PlayerOptions options, WindowRequest window);

/// Window title when the Player runs without a game.
enum defaultWindowTitle = "Blue Lava Player";

/// Built-in window icon when no usable game icon is available.
enum defaultWindowIcon = builtinBrandingIcon;

private final class LiveUpdateMonitor
{
    EngineContext context;
    DevelopmentLiveSession session;
    ulong intervalNanoseconds;
    bool hasLastPoll;
    ulong lastPollElapsedNs;
    string lastErrorSummary;
}

/// Applies one development live update result to active capability providers (UI and Input)
/// and logs diagnostics without terminating the running development session on cook failures.
void applyDevelopmentLiveUpdateResult(EngineContext context, const DevelopmentLiveUpdateResult result,
    ref string lastErrorSummary)
{
    if (!result.ok)
    {
        string errSummary = result.errors.length != 0
            ? result.errors.join("; ") : "unknown development cooking error";
        if (errSummary != lastErrorSummary)
        {
            stderr.writeln("bluelava-player: live cooking failed (keeping previous valid content): ",
                errSummary);
            lastErrorSummary = errSummary;
        }
    }
    else if (lastErrorSummary.length != 0)
    {
        stderr.writeln("bluelava-player: live cooking recovered.");
        lastErrorSummary = null;
    }

    if (!result.updated)
    {
        return;
    }

    auto uiProvider = context.modules().capabilityProvider(uiCapability);
    auto uiAccess = cast(UiManagerAccess) uiProvider;
    UiInterfaceManager uiManager = uiAccess !is null ? uiAccess.uiManager() : null;
    auto inputCap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);

    foreach (ptr; result.reloadedPointers)
    {
        if (uiManager !is null && ptr.length > 4 && ptr[0 .. 4] == "@ui:")
        {
            size_t reloadedCount;
            UiFailure uiFail;
            if (uiManager.reloadDefinitionPointer(ptr, reloadedCount, uiFail) != UiStatus.success)
            {
                stderr.writeln("bluelava-player: warning: unable to reload UI definition '", ptr,
                    "': ", uiFail.describe(), ".");
            }
        }
        else if (inputCap !is null && ptr.length > 7 && ptr[0 .. 7] == "@input:")
        {
            string provId;
            ResourceId resId;
            ResourceProvider resolved = context.resources().resolve("content://" ~ ptr, provId, resId);
            if (resolved !is null && resolved.exists(resId))
            {
                InputFailure inputFail;
                if (inputCap.loadDefinitionResource("content://" ~ ptr, inputFail) != InputStatus.success)
                {
                    stderr.writeln("bluelava-player: warning: unable to reload input definition '", ptr,
                        "': ", inputFail.describe(), ".");
                }
            }
        }
    }

    stderr.writeln("bluelava-player: live update applied (packages: ",
        result.changedPackages.join(", "), "; pointers: ", result.reloadedPointers.length, ").");
    if (result.requiresRestart)
    {
        stderr.writeln("bluelava-player: warning: live update modified manifest, domain, or native ",
            "module definitions; restart required to apply all changes.");
    }
}

private extern(C) sulfur_status pollDevelopmentLiveUpdates(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    try
    {
        LiveUpdateMonitor monitor = cast(LiveUpdateMonitor) user;
        if (monitor is null || monitor.session is null || monitor.context is null ||
            monitor.context.isDestroyed())
        {
            return SULFUR_STATUS_SUCCESS;
        }
        ulong nowNs = frame !is null ? frame.elapsed_ns : 0;
        if (monitor.intervalNanoseconds != 0)
        {
            if (!monitor.hasLastPoll)
            {
                monitor.hasLastPoll = true;
                monitor.lastPollElapsedNs = nowNs;
                return SULFUR_STATUS_SUCCESS;
            }
            if (nowNs < monitor.lastPollElapsedNs ||
                (nowNs - monitor.lastPollElapsedNs) < monitor.intervalNanoseconds)
            {
                return SULFUR_STATUS_SUCCESS;
            }
            monitor.lastPollElapsedNs = nowNs;
        }
        DevelopmentLiveUpdateResult res = monitor.session.poll(monitor.context);
        applyDevelopmentLiveUpdateResult(monitor.context, res, monitor.lastErrorSummary);
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception ex)
    {
        stderr.writeln("bluelava-player: live update poll error: ", ex.msg);
        return SULFUR_STATUS_SUCCESS;
    }
}

/// Window title from the game manifest, or the Player title when no game is loaded.
string windowTitle(string gameTitle)
{
    return gameTitle.length != 0 ? gameTitle : defaultWindowTitle;
}

/// Window icon resource from the game manifest, with a built-in default.
string windowIcon(string gameIcon)
{
    return gameIcon.length != 0 ? gameIcon : defaultWindowIcon;
}

/// Finds Blue Lava's built-in resources (see `findBuiltinResourceRoot` for the per-mode lookup
/// order) and logs the mode and the root once. A `--resources` or `BLUELAVA_RESOURCES` directory
/// that does not exist is an error. Finding none is an error in development, because it means the
/// executable's Bazel target lacks `//resources:builtin` in `data`; a bundle without them warns and
/// continues. Headless runs need no built-in resources in either mode.
bool locateBuiltinResources(const PlayerOptions options, out BuiltinResourceRoot root, out string error)
{
    BuiltinResourceSearch search = BuiltinResourceSearch.fromProcess(options.resourceRoot);
    BuiltinResourceRootStatus status = findBuiltinResourceRoot(search, root);
    string mode = root.mode == BuiltinResourceMode.bundled ? "bundled" : "development";
    if (root.bundleMarkerError.length != 0)
        stderr.writeln("bluelava-player: warning: ", root.bundleMarkerError, " (", root.bundleMarker,
            "); using the bundle's default resource directory.");
    final switch (status)
    {
    case BuiltinResourceRootStatus.found:
        stderr.writeln("bluelava-player: info: ", mode, " mode, built-in resources at ",
            root.directory.length != 0 ? root.directory : "the Bazel runfiles manifest", ".");
        return true;
    case BuiltinResourceRootStatus.notFound:
        if (options.headless)
        {
            stderr.writeln("bluelava-player: info: ", mode, " mode, no built-in resources.");
            return true;
        }
        if (root.mode == BuiltinResourceMode.bundled)
        {
            stderr.writeln("bluelava-player: warning: bundled mode, but the bundle has no built-in ",
                "resources; continuing without them.");
            return true;
        }
        error = "development mode, but no built-in resources were found in the Bazel runfiles. " ~
            "Add //resources:builtin to the executable's data, or pass --resources.";
        return false;
    case BuiltinResourceRootStatus.invalidExplicitRoot:
        error = "the resource directory '" ~ search.explicitRoot ~ "' does not exist.";
        return false;
    case BuiltinResourceRootStatus.invalidEnvironmentRoot:
        error = builtinResourceRootEnvironment ~ " names '" ~ search.environmentRoot ~
            "', which is not a directory.";
        return false;
    }
}

/// Registers the located built-in resources under `builtin`. A root that was not found registers nothing.
bool registerBuiltinResources(EngineContext context, BuiltinResourceRoot root, out string error)
{
    if (!root.isFound())
        return true;
    if (!context.resources().add(builtinResourceProvider, new BuiltinResourceProvider(root)))
    {
        error = "A '" ~ builtinResourceProvider ~ "' resource provider is already registered.";
        return false;
    }
    return true;
}

EngineContext createPlayerContext(const PlayerOptions options, string gameTitle = null,
    LinkedProviderRegistration linkedProviders = null, string gameIcon = null,
    BuiltinResourceMode resourceMode = BuiltinResourceMode.development, DevelopmentTools tools = null)
{
    auto context = createApplicationContext(options.headless
        ? ModuleExecutionEnvironment.headless : ModuleExecutionEnvironment.client, 16_666_667,
        tools is null ? null : &tools.configure);
    if (context is null)
    {
        return null;
    }
    if (linkedProviders !is null &&
        registerPlayerProviders(context, options, linkedProviders, gameTitle, gameIcon, resourceMode) !=
            ModuleRegistrationStatus.success)
    {
        context.destroy();
        return null;
    }
    return context;
}

private ModuleRegistrationStatus registerPlayerProviders(EngineContext context, const PlayerOptions options,
    LinkedProviderRegistration linkedProviders, string gameTitle, string gameIcon,
    BuiltinResourceMode resourceMode, string gameId = null)
{
    WindowRequest window;
    window.title = windowTitle(gameTitle);
    window.applicationId = playerApplicationId(gameId);
    window.iconResource = windowIcon(gameIcon);
    window.width = options.width;
    window.height = options.height;
    window.useConfiguredSize = !options.sizeGiven && options.width == PlayerOptions.init.width &&
        options.height == PlayerOptions.init.height;
    window.developmentDiagnostics = resourceMode == BuiltinResourceMode.development;
    return linkedProviders(context, options, window);
}

private string defaultUserConfigPath(string gameIdentifier)
{
    if (!isValidFilename(gameIdentifier) || gameIdentifier == "." || gameIdentifier == "..")
    {
        return null;
    }

    version (Windows)
    {
        string configRoot = environment.get("APPDATA", "");
    }
    else
    {
        string configRoot = environment.get("XDG_CONFIG_HOME", "");
        if (!isAbsolute(configRoot))
        {
            configRoot = expandTilde("~/.config");
        }
    }
    return isAbsolute(configRoot) ? buildPath(configRoot, "bluelava", gameIdentifier, "preferences") : null;
}

private string defaultSaveStorePath(string gameIdentifier)
{
    if (!isValidFilename(gameIdentifier) || gameIdentifier == "." || gameIdentifier == "..")
    {
        return null;
    }
    version (Windows)
    {
        string dataRoot = environment.get("LOCALAPPDATA", "");
    }
    else
    {
        string dataRoot = environment.get("XDG_DATA_HOME", "");
        if (!isAbsolute(dataRoot))
        {
            dataRoot = expandTilde("~/.local/share");
        }
    }
    return isAbsolute(dataRoot) ? buildPath(dataRoot, "bluelava", gameIdentifier, "saves") : null;
}

private bool mountDefaultSaveStore(EngineContext context, const PlayerOptions options,
    const GameManifest manifest, out string error)
{
    if ("saves" in options.saveStores)
    {
        return true;
    }
    bool needed = false;
    foreach (scopeDef; manifest.persistence.scopes)
    {
        if (scopeDef.providerIdentifier == "saves")
        {
            needed = true;
        }
    }
    if (!needed)
    {
        return true;
    }
    string path = defaultSaveStorePath(manifest.identifier);
    if (path.length == 0)
    {
        error = "unable to resolve a save directory for '" ~ manifest.identifier ~ "'";
        return false;
    }
    try
    {
        mkdirRecurse(path);
    }
    catch (Exception ex)
    {
        error = "unable to create the save directory '" ~ path ~ "': " ~ ex.msg;
        return false;
    }
    WardrobePersistenceStorageProvider store;
    if (!openPersistenceDatabase(path, PersistenceAccessMode.readWrite, "saves", store, error))
    {
        error = "unable to open the save store at '" ~ path ~ "': " ~ error;
        return false;
    }
    bool authority = options.localAuthority && !options.remote.requested();
    PersistenceAuthority maxAuth = authority
        ? PersistenceAuthority.authoritativeServer
        : PersistenceAuthority.localClient;
    PersistenceStatus status = context.persistence().registerStorageProvider("saves", store, maxAuth, true);
    if (status != PersistenceStatus.success)
    {
        store.destroy();
        error = "unable to register the save store: " ~ status.to!string ~ ".";
        return false;
    }
    return true;
}

private bool loadPlayerPreferences(EngineContext context, const PlayerOptions options,
    GameDatabase game, out WardrobeResourceProvider preferences, out string error)
{
    auto environment = context.modules().actualExecutionEnvironment();

    string userConfigPath = options.userConfigPath;
    if (userConfigPath.length == 0 && game.manifest.persistUserPreferences)
    {
        userConfigPath = defaultUserConfigPath(game.manifest.identifier);
        if (userConfigPath.length == 0)
        {
            error = "unable to resolve a user configuration directory for '" ~ game.manifest.identifier ~ "'";
            return false;
        }
        try
        {
            mkdirRecurse(userConfigPath);
        }
        catch (Exception ex)
        {
            error = "unable to create the user configuration directory '" ~ userConfigPath ~ "': " ~ ex.msg;
            return false;
        }
    }

    if (userConfigPath.length != 0)
    {
        bool writable;
        if (!openUserConfigDatabase(userConfigPath, preferences, writable, error))
        {
            error = "unable to open the user configuration '" ~ userConfigPath ~ "': " ~ error;
            return false;
        }
        if (!context.resources().add("user-config", preferences))
        {
            preferences.destroy();
            error = "unable to register the user configuration provider";
            return false;
        }
        ConfigurationLayer layer;
        if (!preferences.loadUserPreferences(layer, error))
            return false;
        ManifestStatus applied = context.configuration().applyLayer(layer, environment);
        if (applied != ManifestStatus.success)
        {
            error = "unable to apply user preferences: " ~ applied.to!string ~ ": " ~
                context.configuration().rejectionReason();
            return false;
        }
        context.configuration().setUserPreferenceStore(preferences);
    }

    return true;
}

/// Bind manifest policies and resolve game, package and user settings before module activation.
bool applyGame(EngineContext context, const PlayerOptions options, GameDatabase game,
    out string error, bool normalStartup = true, bool usePackageLayout = false)
{
    WardrobeResourceProvider preferences;
    // Resolve every layer after manifest policies bind and before any module opens a window.
    if (!applyApplicationManifest(context, options, game, error, normalStartup, {
        if (usePackageLayout)
        {
            auto backend = new WardrobePackageBackend();
            PackageResolutionResult result;
            cast(void) context.packages().activatePackages(
                context.packages().activePackageOrder(), backend, result);
        }
        return loadPlayerPreferences(context, options, game, preferences, error)
            ? ManifestStatus.success : ManifestStatus.invalidSettingValue;
    }))
        return false;

    reportUnavailableOptionalModules(context, game.manifest, "bluelava-player");

    if (!applyGameInputDefinitions(context, options, game, error, preferences))
        return false;
    return !normalStartup || applyGameStartupInterfaces(context, game, error);
}

/// Loads game-defined input definitions and user-specific binding overrides before gameplay
/// scripts start. Headless runs without an active input capability skip cleanly.
bool applyGameInputDefinitions(EngineContext context, const PlayerOptions options,
    GameDatabase game, out string error, WardrobeResourceProvider preferences = null)
{
    auto inputCap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);
    if (inputCap is null)
        return true;

    foreach (defId; game.manifest.inputDefinitions)
    {
        InputFailure failure;
        if (inputCap.loadDefinitionResource(defId, failure) != InputStatus.success)
        {
            error = "unable to load input definition '" ~ defId ~ "': " ~ failure.describe() ~ ".";
            return false;
        }
    }

    if (preferences !is null)
    {
        InputUserPreferences userPrefs;
        if (!preferences.loadInputUserPreferences(game.manifest.identifier, userPrefs, error))
        {
            error = "unable to read user input preferences for '" ~ game.manifest.identifier ~ "': " ~ error;
            return false;
        }
        if (userPrefs.overrides.length != 0)
        {
            InputFailure failure;
            if (inputCap.applyUserPreferences(userPrefs, failure) != InputStatus.success)
            {
                error = "unable to apply user input preferences: " ~ failure.describe() ~ ".";
                return false;
            }
        }
        inputCap.setUserPreferenceStore(preferences, game.manifest.identifier);
    }
    return true;
}

/// Applies configured UI preferences and instantiates manifest startup interfaces before gameplay
/// scripts start. Headless runs without an active UI capability skip cleanly.
bool applyGameStartupInterfaces(EngineContext context, GameDatabase game, out string error)
{
    return startInterfaces(context, game.manifest.startupInterfaces, error);
}

package bool startInterfaces(EngineContext context, const(StartupUiInterface)[] interfaces, out string error)
{
    auto uiProvider = context.modules().capabilityProvider(uiCapability);
    if (uiProvider is null)
        return true;

    auto access = cast(UiManagerAccess) uiProvider;
    UiInterfaceManager manager = access !is null ? access.uiManager() : null;
    if (manager is null)
        return true;

    manager.applyConfiguredPreferences();
    foreach (uiDef; interfaces)
    {
        if (uiDef.domainIdentifier.length != 0)
        {
            Domain boundDomain;
            if (!context.domains().lookup(uiDef.domainIdentifier, boundDomain))
                continue;
        }
        UiInstantiateOptions opts;
        opts.domainIdentifier = uiDef.domainIdentifier;
        opts.instanceIdentifier = uiDef.instanceIdentifier;
        opts.visible = uiDef.visible;
        opts.enabled = uiDef.enabled;
        UiInterfaceHandle handle;
        UiFailure failure;
        if (manager.instantiateResource(uiDef.interfaceIdentifier, opts, handle, failure) != UiStatus.success)
        {
            error = "unable to instantiate startup UI '" ~ uiDef.interfaceIdentifier ~ "': " ~
                failure.describe() ~ ".";
            return false;
        }
    }
    return true;
}

/// Coordinates optional Player capabilities (UI interfaces and Cutscenes) with Core's
/// `GameSessionManager` across menu/gameplay transitions without coupling Core to optional modules.
private final class PlayerSessionPresentationHandler : SessionLifecycleHandlerBase
{
    this()
    {
        super("bluelava.player.presentation", 50);
    }

    override SessionStatus onAfterTransition(ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        if (ctx.engine is null || ctx.engine.isDestroyed())
            return SessionStatus.success;

        if (ctx.transition != SessionTransitionKind.startNewGame &&
            ctx.transition != SessionTransitionKind.loadGame &&
            ctx.transition != SessionTransitionKind.continueGame &&
            ctx.transition != SessionTransitionKind.enterMainMenu &&
            ctx.transition != SessionTransitionKind.returnToMainMenu)
        {
            return SessionStatus.success;
        }

        auto uiProvider = ctx.engine.modules().capabilityProvider(uiCapability);
        auto access = cast(UiManagerAccess) uiProvider;
        UiInterfaceManager uiManager = access !is null ? access.uiManager() : null;
        if (uiManager is null)
            return SessionStatus.success;

        string[] targetDomains = (ctx.transition == SessionTransitionKind.enterMainMenu ||
            ctx.transition == SessionTransitionKind.returnToMainMenu)
            ? ctx.menuDomains
            : ctx.gameplayDomains;

        foreach (uiDef; ctx.startupInterfaces)
        {
            if (uiDef.domainIdentifier.length == 0 || !targetDomains.canFind(uiDef.domainIdentifier))
                continue;
            Domain dom;
            if (!ctx.engine.domains().lookup(uiDef.domainIdentifier, dom))
                continue;
            if (uiDef.instanceIdentifier.length != 0 &&
                uiManager.findInterface(uiDef.instanceIdentifier).isValid())
            {
                continue;
            }
            UiInstantiateOptions opts;
            opts.domainIdentifier = uiDef.domainIdentifier;
            opts.instanceIdentifier = uiDef.instanceIdentifier;
            opts.visible = uiDef.visible;
            opts.enabled = uiDef.enabled;
            UiInterfaceHandle handle;
            UiFailure failure;
            if (uiManager.instantiateResource(uiDef.interfaceIdentifier, opts, handle, failure) != UiStatus.success)
            {
                error = "unable to instantiate session UI '" ~ uiDef.interfaceIdentifier ~ "': " ~
                    failure.describe();
                return SessionStatus.hookRejected;
            }
        }
        return SessionStatus.success;
    }
}

/// Principal of the participant that plays a game this Player runs itself.
enum localPlayerPrincipal = "local";

/// Starts the manifest's command bindings (`GameManifest.commandBindings`) on `route`. Returns null
/// when the game has none.
private InputCommandBridge startCommandBindings(EngineContext context, const GameManifest manifest,
    CommandRoute route)
{
    if (manifest.commandBindings.length == 0)
    {
        return null;
    }
    auto bridge = new InputCommandBridge(context, manifest.commandBindings, route);
    if (bridge.open() != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: unable to listen for input actions; command bindings are off.");
        return null;
    }
    return bridge;
}

/// Runs the game as its authority in this process: starts the startup or session domains,
/// lets the Sulfur Runtime advance them each tick, then completes persistence, stops domains,
/// performs checked persistence close, and shuts the runtime down. Returns the process exit status.
/// The local player is a participant like any remote one: it is admitted to the replicated
/// domains, and input command bindings submit its commands through the `CommandProcessor`. In
/// `AuthorityMode.listen` the game is also served to remote participants on the configured
/// listening endpoint, authenticated with the token grants in the user configuration database.
int runLocalAuthority(EngineContext context, const PlayerOptions options, const GameManifest manifest,
    GameplayScripting scripting = null, DevelopmentLiveSession liveSession = null,
    AuthorityMode mode = AuthorityMode.local, DevelopmentPlaytest playtest = null)
{
    auto authority = new AuthorityService(context, manifest);
    scope (exit) authority.close();
    ParticipantId localPlayer;
    string multiplayerError;
    if (!addLocalPlayer(context, localPlayerPrincipal, "Local player", localPlayer, multiplayerError))
    {
        stderr.writeln("bluelava-player: ", multiplayerError);
        return 1;
    }
    InputCommandBridge commandBindings = startCommandBindings(context, manifest,
        new LocalCommandRoute(context, localPlayer));
    scope (exit)
    {
        if (commandBindings !is null)
        {
            commandBindings.close();
        }
    }
    NetworkParticipantBridge listenBridge;
    scope (exit)
    {
        if (listenBridge !is null)
        {
            listenBridge.close();
        }
    }
    if (mode == AuthorityMode.listen)
    {
        auto userConfig = cast(WardrobeResourceProvider) context.resources().get("user-config");
        size_t grants;
        if (userConfig !is null &&
            !registerAuthenticationGrants(context, userConfig, grants, multiplayerError))
        {
            stderr.writeln("bluelava-player: ", multiplayerError);
            return 1;
        }
        if (grants == 0)
        {
            stderr.writeln("bluelava-player: warning: no authentication grants in the user configuration; ",
                "remote participants cannot join.");
        }
        if (!serveOnNetwork(context, authority, options.application.network.listener.serverPath, listenBridge,
            multiplayerError))
        {
            stderr.writeln("bluelava-player: ", multiplayerError);
            return 1;
        }
    }

    auto sessionPresentation = new PlayerSessionPresentationHandler();
    bool presentationRegistered = playtest is null &&
        context.session().registerHandler(sessionPresentation) == SessionStatus.success;
    scope (exit)
    {
        if (presentationRegistered && !context.isDestroyed() && context.session() !is null)
            context.session().unregisterHandler(sessionPresentation.handlerIdentifier());
    }

    scope (exit) cast(void) context.shutdown();
    scope (exit)
    {
        if (!context.isDestroyed())
        {
            foreach_reverse (domain; context.domains().enumerate())
            {
                if (domain.state() == DomainLifecycleState.running ||
                    domain.state() == DomainLifecycleState.paused)
                    cast(void) domain.stop();
            }
        }
    }

    bool useMainMenuStartup = manifest.session.startInMainMenu &&
        manifest.session.menuDomains.length != 0 &&
        !options.newGame && !options.continueGame && options.loadSaves.length == 0;

    if (playtest !is null)
    {
        string error;
        if (!playtest.start(context, error))
        {
            stderr.writeln("bluelava-player: cannot start playtest: ", error);
            return 1;
        }
        // The selection has already opened its own screens. Resume normal UI on later transitions.
        presentationRegistered = context.session().registerHandler(sessionPresentation) == SessionStatus.success;
    }
    else if (useMainMenuStartup)
    {
        SessionResult menuRes = context.session().enterMainMenu();
        if (!menuRes.ok())
        {
            stderr.writeln("bluelava-player: unable to enter main menu: ", menuRes.error, ".");
            if (scripting !is null && scripting.error().length != 0)
                stderr.writeln("bluelava-player: ", scripting.error(), ".");
            return 1;
        }
    }
    else if (options.continueGame && !options.newGame && options.loadSaves.length == 0)
    {
        if (manifest.session.menuDomains.length != 0)
        {
            SessionResult menuRes = context.session().enterMainMenu();
            if (!menuRes.ok())
            {
                stderr.writeln("bluelava-player: unable to start menu domains: ", menuRes.error, ".");
                return 1;
            }
        }
        SessionResult contRes = context.session().continueLatestGame();
        if (!contRes.ok())
        {
            stderr.writeln("bluelava-player: unable to continue saved game: ", contRes.error, ".");
            if (scripting !is null && scripting.error().length != 0)
                stderr.writeln("bluelava-player: ", scripting.error(), ".");
            return 1;
        }
    }
    else if (manifest.session.startInMainMenu && options.newGame)
    {
        if (manifest.session.menuDomains.length != 0)
        {
            SessionResult menuRes = context.session().enterMainMenu();
            if (!menuRes.ok())
            {
                stderr.writeln("bluelava-player: unable to start menu domains: ", menuRes.error, ".");
                return 1;
            }
        }
        SessionResult newRes = context.session().startNewGame();
        if (!newRes.ok())
        {
            stderr.writeln("bluelava-player: unable to start new game: ", newRes.error, ".");
            if (scripting !is null && scripting.error().length != 0)
                stderr.writeln("bluelava-player: ", scripting.error(), ".");
            return 1;
        }
    }
    else
    {
        if (!startStartupDomains(context, options, manifest, "bluelava-player", scripting))
        {
            return 1;
        }
    }

    authority.admitParticipants();
    if (scripting !is null && !scripting.startGameScripts())
    {
        stderr.writeln("bluelava-player: ", scripting.error(), ".");
        return 1;
    }

    CutsceneCapability startupCinematic;
    CutsceneHandle cinematicHandle;
    if (playtest is null && manifest.startupCutscene.resource.length != 0 &&
        (options.newGame || (!options.continueGame && options.loadSaves.length == 0)))
    {
        startupCinematic = cast(CutsceneCapability) context.modules().capabilityProvider(cutsceneCapability);
        if (startupCinematic is null)
        {
            stderr.writeln("bluelava-player: startup cutscene requires ", cutsceneCapability, ".");
            return 1;
        }
        string error;
        auto status = startupCinematic.start(CutsceneRequest(manifest.startupCutscene.resource,
            manifest.startupCutscene.domain, false, manifest.startupCutscene.allowGameplay && options.localAuthority),
            cinematicHandle, error);
        if (status != CutsceneStatus.success)
        {
            stderr.writeln("bluelava-player: unable to start cutscene '", manifest.startupCutscene.resource,
                "': ", status.to!string, " ", error, ".");
            return 1;
        }
    }

    LiveUpdateMonitor liveMonitor;
    sulfur_runtime_hook liveUpdateHook;
    bool liveUpdateHookInstalled = false;
    if (liveSession !is null && !options.noLiveReload)
    {
        liveMonitor = new LiveUpdateMonitor();
        liveMonitor.context = context;
        liveMonitor.session = liveSession;
        liveMonitor.intervalNanoseconds = options.liveReloadIntervalMs * 1_000_000UL;
        GC.addRoot(cast(void*) liveMonitor);
        if (context.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 0,
            &pollDevelopmentLiveUpdates, cast(void*) liveMonitor, &liveUpdateHook) != SULFUR_STATUS_SUCCESS)
        {
            GC.removeRoot(cast(void*) liveMonitor);
            stderr.writeln("bluelava-player: unable to install the development live updater hook.");
            return 1;
        }
        liveUpdateHookInstalled = true;
    }
    scope (exit)
    {
        if (liveUpdateHookInstalled)
        {
            cast(void) context.removeRuntimeHook(liveUpdateHook);
            GC.removeRoot(cast(void*) liveMonitor);
        }
    }

    return runApplicationRuntime(context, options.frames, "bluelava-player", scripting, {
        CutsceneProgress progress;
        if (startupCinematic !is null &&
            startupCinematic.inspect(cinematicHandle, progress) == CutsceneStatus.success &&
            progress.state == CutsceneState.failed)
        {
            stderr.writeln("bluelava-player: cutscene '", progress.resource, "' failed: ", progress.error, ".");
            return false;
        }
        return true;
    });
}

int runPlayer(const PlayerOptions options, LinkedProviderRegistration linkedProviders = null,
    DevelopmentProjectCooker devCooker = null)
{
    string error;
    BuiltinResourceRoot builtinResources;
    if (!locateBuiltinResources(options, builtinResources, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    // Explicit development vs production distinction (Section 11).
    bool isDevMode = options.projectPath.length != 0;
    string effectiveContentRoot = options.contentRoot;
    string effectiveModRoot;
    bool effectiveDevTrust = false;
    DevelopmentLiveSession liveSession;
    DevelopmentPlaytest playtest;
    DevelopmentTools tools;

    if (isDevMode)
    {
        if (devCooker is null)
        {
            stderr.writeln("bluelava-player: --project requires the development Player build; ",
                "production Player does not include cooking capabilities.");
            return 1;
        }
        DevelopmentCookOutput cooked;
        if (!devCooker(options, cooked, error))
        {
            stderr.writeln("bluelava-player: development cooking failed: ", error);
            return 1;
        }
        effectiveContentRoot = cooked.contentRoot;
        effectiveModRoot = cooked.modRoot;
        effectiveDevTrust = cooked.developmentTrustEnabled || options.devTrust;
        liveSession = cooked.liveSession;
        playtest = cooked.playtest;
        tools = cooked.tools;
    }
    else
    {
        if (options.devTrust)
        {
            stderr.writeln("bluelava-player: --dev-trust is only permitted in development mode (--project).");
            return 1;
        }
        if (options.noLiveReload || options.hasLiveReloadInterval ||
            options.buildDirOverride.length != 0 || options.gameDatabaseNameOverride.length != 0)
        {
            stderr.writeln("bluelava-player: development cooking/live-reload options are only permitted in development mode (--project).");
            return 1;
        }
        if (effectiveContentRoot.length == 0 && options.gamePath.length == 0)
        {
            effectiveContentRoot = builtinResources.bundledContentRoot;
        }
        if (effectiveContentRoot.length != 0)
        {
            effectiveModRoot = buildPath(dirName(effectiveContentRoot), "mod");
        }
    }

    bool usePackageLayout = effectiveContentRoot.length != 0;
    GameDatabase game;
    bool hasGame = !usePackageLayout && options.gamePath.length != 0;
    if (hasGame && !openGameDatabase(options.gamePath, options.manifestIdentifier, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    EngineContext context = createPlayerContext(options, null, null, null, BuiltinResourceMode.development, tools);
    if (context is null)
    {
        if (hasGame)
            game.content.destroy();
        stderr.writeln("bluelava-player: unable to create the engine context.");
        return 1;
    }
    scope (exit) context.destroy();
    if (!registerBuiltinResources(context, builtinResources, error))
    {
        if (hasGame)
            game.content.destroy();
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    if (usePackageLayout)
    {
        if (!discoverAndActivateContentPackages(context, options, effectiveContentRoot,
            effectiveModRoot, isDevMode, effectiveDevTrust, game, error))
        {
            stderr.writeln("bluelava-player: ", error);
            return 1;
        }
        hasGame = true;
    }
    else if (hasGame && !adoptGameDatabase(context, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    if (linkedProviders !is null)
    {
        auto registration = registerPlayerProviders(context, options, linkedProviders,
            game.manifest.title, game.manifest.icon, builtinResources.mode, game.manifest.identifier);
        if (registration != ModuleRegistrationStatus.success)
        {
            stderr.writeln("bluelava-player: unable to register providers: ", registration.to!string, ".");
            return 1;
        }
    }

    if (!configureApplication(context, options, hasGame ? &game : null, error) ||
        (hasGame && !mountDefaultSaveStore(context, options, game.manifest, error)))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    if (hasGame && !applyGame(context, options, game, error, playtest is null, usePackageLayout))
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

    if (tools !is null)
    {
        GC.addRoot(cast(void*) tools);
        if (!tools.attach(context, hasGame ? game.manifest.identifier : null, error))
        {
            tools.finish();
            stderr.writeln("bluelava-player: ", error, ".");
            return 1;
        }
    }
    GameplayScripting scripting;
    scope (exit)
    {
        if (tools !is null)
            tools.finish();
    }
    bool restoreRequested = !options.newGame && (options.continueGame || options.loadSaves.length != 0);
    bool deferScripts = restoreRequested || playtest !is null;
    if (hasGame && !options.noScripts &&
        !GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error, deferScripts))
    {
        stderr.writeln("bluelava-player: ", error, ".");
        return 1;
    }
    scope (exit)
    {
        if (scripting !is null)
            cast(void) context.modules().deactivateModule(gameplayScriptingModuleIdentifier);
    }
    // Restoring starts the domains that ran when the game was saved, so scripting must be active.
    if (hasGame && !restoreStartupSaves(context, options, game.manifest, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }
    AuthorityMode mode;
    if (!selectAuthorityMode(options.application, game.manifest, hasGame, mode, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }
    if (tools !is null)
        tools.started();
    if (mode == AuthorityMode.remote)
        return runRemoteAuthority(context, options, game.manifest, scripting);
    return runLocalAuthority(context, options, game.manifest, scripting, liveSession, mode, playtest);
}

private final class RemoteSessionWatch
{
    RemoteAuthorityClient client;
    EngineContext context;
    bool hasMenu;
    bool ended;
    bool handled;
    bool failed;
}

private extern(C) sulfur_event_flow onRemoteSession(const(void)* payload, void* user)
{
    auto event = cast(const(RemoteSessionEvent)*) payload;
    auto watch = cast(RemoteSessionWatch) user;
    if (event.currentState == RemoteSessionState.ended)
    {
        watch.ended = true;
    }
    else if (event.currentState == RemoteSessionState.reconnecting)
    {
        try
        {
            stderr.writeln("bluelava-player: connection to the authority lost; reconnecting.");
        }
        catch (Exception)
        {
        }
    }
    return SULFUR_EVENT_CONTINUE;
}

/// After the remote session ends: report why, remove the replicas, and return to the main menu
/// with that reason, or stop the Player when the game has no menu.
private extern(C) sulfur_status finishRemoteSession(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    auto watch = cast(RemoteSessionWatch) user;
    if (!watch.ended || watch.handled)
    {
        return SULFUR_STATUS_SUCCESS;
    }
    watch.handled = true;
    try
    {
        RemoteSessionFailure failure = watch.client.failure();
        watch.client.close();
        if (failure.reason == ParticipantDisconnectReason.requested)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        stderr.writeln("bluelava-player: ", failure.describe(), ".");
        if (watch.hasMenu)
        {
            SessionResult menu = watch.context.session().returnToMainMenu();
            if (menu.ok())
            {
                return SULFUR_STATUS_SUCCESS;
            }
            stderr.writeln("bluelava-player: unable to return to the main menu: ", menu.error, ".");
        }
        watch.failed = true;
        return sulfur_runtime_request_stop(runtime);
    }
    catch (Exception error)
    {
        watch.failed = true;
        return sulfur_runtime_request_stop(runtime);
    }
}

/// Plays a game whose authority is remote (`--connect`). Client-local domains, such as menus, run
/// here as usual. The replicated domains are replicas (`DomainAuthority.replica`): replication
/// fills them, and their domain scripts and authority-only systems do not run. Input command
/// bindings submit through the replication client, which sends and predicts them. When the
/// session ends for any reason but the player's own leaving, the Player returns to the main menu
/// with the reason, or exits with status 1 when the game has no menu.
int runRemoteAuthority(EngineContext context, const PlayerOptions options, const GameManifest manifest,
    GameplayScripting scripting = null)
{
    auto sessionPresentation = new PlayerSessionPresentationHandler();
    bool presentationRegistered = context.session().registerHandler(sessionPresentation) == SessionStatus.success;
    scope (exit)
    {
        if (presentationRegistered && !context.isDestroyed() && context.session() !is null)
        {
            context.session().unregisterHandler(sessionPresentation.handlerIdentifier());
        }
    }
    scope (exit) cast(void) context.shutdown();

    auto client = new RemoteAuthorityClient(context, ProtocolIdentity.fromContext(context),
        manifest.multiplayer.reconnectionGraceNanoseconds);
    auto watch = new RemoteSessionWatch();
    watch.client = client;
    watch.context = context;
    watch.hasMenu = manifest.session.menuDomains.length != 0;
    GC.addRoot(cast(void*) watch);
    scope (exit) GC.removeRoot(cast(void*) watch);
    scope (exit) client.close();

    sulfur_event_subscription subscription;
    sulfur_runtime_hook finishHook;
    if (context.registerEvent(&remoteSessionEventType, 0, &onRemoteSession, cast(void*) watch,
        &subscription) != SULFUR_STATUS_SUCCESS ||
        context.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 40, &finishRemoteSession, cast(void*) watch,
        &finishHook) != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: unable to follow the remote session.");
        return 1;
    }
    scope (exit)
    {
        if (!context.isDestroyed())
        {
            cast(void) context.removeRuntimeHook(finishHook);
            cast(void) context.unregisterEvent(subscription);
        }
    }

    string[] replicated = effectiveReplicatedDomains(manifest);
    foreach (identifier; replicated)
    {
        Domain domain;
        if (context.domains().lookup(identifier, domain))
        {
            cast(void) domain.setAuthority(DomainAuthority.replica);
        }
    }
    if (manifest.session.gameplayDomains.length != 0)
    {
        if (watch.hasMenu)
        {
            SessionResult menu = context.session().enterMainMenu();
            if (!menu.ok())
            {
                stderr.writeln("bluelava-player: unable to start menu domains: ", menu.error, ".");
                return 1;
            }
        }
        SessionStartOptions start;
        start.remoteAuthority = true;
        SessionResult joined = context.session().startNewGame(start);
        if (!joined.ok())
        {
            stderr.writeln("bluelava-player: unable to prepare the replicated domains: ", joined.error, ".");
            return 1;
        }
    }
    else if (!startStartupDomains(context, options, manifest, "bluelava-player", scripting))
    {
        return 1;
    }
    if (scripting !is null && !scripting.startGameScripts())
    {
        stderr.writeln("bluelava-player: ", scripting.error(), ".");
        return 1;
    }

    NetworkAuthorityLink link;
    string error;
    if (!connectOverNetwork(context, client, options.application, link, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }
    InputCommandBridge commandBindings = startCommandBindings(context, manifest, client.commands());
    scope (exit)
    {
        if (commandBindings !is null)
        {
            commandBindings.close();
        }
    }
    return runApplicationRuntime(context, options.frames, "bluelava-player", scripting, {
        return !watch.failed;
    });
}
