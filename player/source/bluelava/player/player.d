// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player;

import bluelava.core.builtin_resource : BuiltinResourceMode, BuiltinResourceProvider,
    BuiltinResourceRoot, BuiltinResourceRootStatus, BuiltinResourceSearch, builtinBrandingIcon,
    builtinResourceProvider, builtinResourceRootEnvironment, findBuiltinResourceRoot;
import bluelava.core.context;
import bluelava.modules.cutscene.api;
import bluelava.core.scripting_runtime : GameplayScripting, gameplayScriptingModuleIdentifier;
import bluelava.modules.input.api : InputCapability, InputFailure, InputStatus,
    InputUserPreferences, inputCapability;
import bluelava.modules.ui.api : UiCapability, UiFailure, UiInterfaceHandle, UiStatus, uiCapability;
import bluelava.modules.ui.manager : UiInstantiateOptions, UiInterfaceManager, UiManagerAccess;
import bluelava.modules.window.api : WindowRequest;
import bluelava.player.options;
import bluelava.application.host : applyApplicationManifest, configureApplication,
    createApplicationContext, openUserConfigDatabase,
    reportUnavailableOptionalModules, restoreStartupSaves, runApplicationRuntime, startStartupDomains;
public import bluelava.application.host : activatePersistenceStores, adoptGameDatabase,
    discoverAndActivateContentPackages, gameResourceProvider, playerTrustPolicy, registerNativeModules;
import bluelava.wardrobe.game_database : GameDatabase, openGameDatabase;
import bluelava.wardrobe.package_backend : WardrobePackageBackend;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import core.memory : GC;
import std.algorithm.searching : canFind;
import std.array : join;
import std.conv : to;
import std.file : exists, isDir, thisExePath;
import std.path : buildPath, dirName;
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

/// Output produced by an injected development cooker hook (`bluelava-player-dev`).
/// Production Player never links the cooking library and leaves the hook null.
struct DevelopmentCookOutput
{
    string contentRoot;
    string modRoot;
    bool developmentTrustEnabled;
    DevelopmentLiveSession liveSession;
}

alias DevelopmentProjectCooker = bool function(const PlayerOptions options,
    out DevelopmentCookOutput cooked, out string error);

/// Registers the providers an executable links statically, such as the Sulfur client modules.
/// The headless Player passes the scene and offscreen graphics providers. `window` gives the
/// window request when the window module is activated.
alias LinkedProviderRegistration = ModuleRegistrationStatus function(EngineContext context,
    const PlayerOptions options, WindowRequest delegate() window);

/// The window request of one Player run. A packaged or cooked game is only discovered after the
/// engine context exists, so `runPlayer` fills in its title and icon here before the window opens.
final class PlayerWindowRequest
{
    WindowRequest request;

    WindowRequest current()
    {
        return request;
    }

    /// Takes the title and icon from `manifest` unless the options chose them.
    void adoptGame(const PlayerOptions options, const GameManifest manifest)
    {
        request.title = windowTitle(options, manifest.title);
        request.iconResource = windowIcon(options, manifest.icon);
    }
}

/// Window title used when neither the options nor a game supply one.
enum defaultWindowTitle = "Blue Lava Player";

/// Window icon used when neither the options nor a game supply one.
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

/// Window title chosen by `--title`, then by the game's manifest, then the Player default.
string windowTitle(const PlayerOptions options, string gameTitle)
{
    if (options.title.length != 0)
        return options.title;
    return gameTitle.length != 0 ? gameTitle : defaultWindowTitle;
}

/// Window icon resource chosen by `--icon`, then by the game's manifest, then Blue Lava's icon.
string windowIcon(const PlayerOptions options, string gameIcon)
{
    if (options.iconResource.length != 0)
        return options.iconResource;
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
    BuiltinResourceMode resourceMode = BuiltinResourceMode.development,
    PlayerWindowRequest windowRequest = null)
{
    auto context = createApplicationContext(options.headless
        ? ModuleExecutionEnvironment.headless : ModuleExecutionEnvironment.client);
    if (context is null)
    {
        return null;
    }
    if (windowRequest is null)
        windowRequest = new PlayerWindowRequest();
    WindowRequest window;
    window.title = windowTitle(options, gameTitle);
    window.iconResource = windowIcon(options, gameIcon);
    window.width = options.width;
    window.height = options.height;
    window.developmentDiagnostics = resourceMode == BuiltinResourceMode.development;
    windowRequest.request = window;
    if (linkedProviders !is null &&
        linkedProviders(context, options, &windowRequest.current) != ModuleRegistrationStatus.success)
    {
        context.destroy();
        return null;
    }
    return context;
}

/// Binds the game's manifest, activates its modules and capabilities, and applies configuration
/// from the game database and then from the user's preferences database.
bool applyGame(EngineContext context, const PlayerOptions options, GameDatabase game,
    out string error)
{
    if (!applyApplicationManifest(context, options, game, error))
    {
        return false;
    }
    auto environment = context.modules().actualExecutionEnvironment();

    WardrobeResourceProvider preferences;
    if (options.userConfigPath.length != 0)
    {
        bool writable;
        if (!openUserConfigDatabase(options.userConfigPath, preferences, writable, error))
        {
            error = "unable to open the user configuration '" ~ options.userConfigPath ~ "': " ~ error;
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
            error = "unable to apply user preferences: " ~ applied.to!string;
            return false;
        }
        context.configuration().setUserPreferenceStore(preferences);
    }

    reportUnavailableOptionalModules(context, game.manifest, "bluelava-player");

    if (!applyGameInputDefinitions(context, options, game, error, preferences))
        return false;
    if (!applyGameStartupInterfaces(context, game, error))
        return false;

    return restoreStartupSaves(context, options, game.manifest, error);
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
            error = "unable to read user input preferences from '" ~ options.userConfigPath ~ "': " ~ error;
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
    auto uiProvider = context.modules().capabilityProvider(uiCapability);
    if (uiProvider is null)
        return true;

    auto access = cast(UiManagerAccess) uiProvider;
    UiInterfaceManager manager = access !is null ? access.uiManager() : null;
    if (manager is null)
        return true;

    manager.applyConfiguredPreferences();
    foreach (uiDef; game.manifest.startupInterfaces)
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

/// Runs the game as its only authority in this process: starts the startup or session domains,
/// lets the Sulfur Runtime advance them each tick, then completes persistence, stops domains,
/// performs checked persistence close, and shuts the runtime down. Returns the process exit status.
int runLocalAuthority(EngineContext context, const PlayerOptions options, const GameManifest manifest,
    GameplayScripting scripting = null, DevelopmentLiveSession liveSession = null)
{
    auto sessionPresentation = new PlayerSessionPresentationHandler();
    bool presentationRegistered = context.session().registerHandler(sessionPresentation) == SessionStatus.success;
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

    if (useMainMenuStartup)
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

    if (scripting !is null && !scripting.startGameScripts())
    {
        stderr.writeln("bluelava-player: ", scripting.error(), ".");
        return 1;
    }

    CutsceneCapability startupCinematic;
    CutsceneHandle cinematicHandle;
    if (manifest.startupCutscene.resource.length != 0 &&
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
        if (effectiveContentRoot.length != 0)
        {
            effectiveModRoot = buildPath(dirName(effectiveContentRoot), "mod");
        }
        else if (options.gamePath.length == 0)
        {
            // Auto-discover bundled layout `<exeDir>/content` when launched as a bundled game!
            string exeDir = dirName(thisExePath());
            string bundledContent = buildPath(exeDir, "content");
            if (exists(buildPath(bundledContent, "game")) && isDir(buildPath(bundledContent, "game")))
            {
                effectiveContentRoot = bundledContent;
                effectiveModRoot = buildPath(exeDir, "mod");
            }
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

    auto windowRequest = new PlayerWindowRequest();
    EngineContext context = createPlayerContext(options, game.manifest.title, linkedProviders,
        game.manifest.icon, builtinResources.mode, windowRequest);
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
        // The game was found only now; its window opens when applyGame activates the modules.
        windowRequest.adoptGame(options, game.manifest);
    }
    else if (hasGame && !adoptGameDatabase(context, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    if (!configureApplication(context, options, hasGame ? &game : null, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    if (hasGame && !applyGame(context, options, game, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }

    // Re-apply active expansion & mod configuration layers once the game manifest's setting
    // policies have been bound into ConfigurationManager!
    if (usePackageLayout)
    {
        auto backend = new WardrobePackageBackend();
        PackageResolutionResult reapplyRes;
        cast(void) context.packages().activatePackages(
            context.packages().activePackageOrder(), backend, reapplyRes);
    }

    const(string)[] capabilities = hasGame ? options.capabilities : requestedCapabilities(options);
    ModuleActivationStatus activation = context.modules().activateCapabilities(capabilities);
    if (activation != ModuleActivationStatus.success)
    {
        stderr.writeln("bluelava-player: unable to activate capabilities ",
            capabilities, ": ", activation.to!string, ".");
        return 1;
    }

    GameplayScripting scripting;
    bool restoreRequested = !options.newGame && (options.continueGame || options.loadSaves.length != 0);
    if (hasGame && !options.noScripts &&
        !GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error, restoreRequested))
    {
        stderr.writeln("bluelava-player: ", error, ".");
        return 1;
    }
    scope (exit)
    {
        if (scripting !is null)
            cast(void) context.modules().deactivateModule(gameplayScriptingModuleIdentifier);
    }
    return runLocalAuthority(context, options, game.manifest, scripting, liveSession);
}
