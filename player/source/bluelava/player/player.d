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
import bluelava.core.native_modules : NativeLibrary;
import bluelava.core.trust : ContentOrigin, ExecutableKind, ExecutionAuthorization, ExecutionTrustPolicy,
    NativeModuleCandidate, NativeModuleSource, TrustTier;
import bluelava.wardrobe.game_database : GameDatabase, applyStoredConfiguration,
    openGameDatabase, openPersistenceDatabase;
import bluelava.wardrobe.module_discovery : WardrobeModuleDiscovery;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY, WARDROBE_READ_WRITE;
import bluelava.wardrobe.package_backend : WardrobePackageBackend;
import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import core.memory : GC;
import std.algorithm.searching : canFind, startsWith;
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
/// The headless Player passes the scene and offscreen graphics providers.
alias LinkedProviderRegistration = ModuleRegistrationStatus function(EngineContext context,
    const PlayerOptions options, WindowRequest window);

/// Resource provider identifier under which the loaded game database is registered.
enum gameResourceProvider = "game";

/// Window title used when neither the options nor a game supply one.
enum defaultWindowTitle = "Blue Lava Player";

/// Window icon used when neither the options nor a game supply one.
enum defaultWindowIcon = builtinBrandingIcon;

private final class TickLimit
{
    EngineContext context;
    ulong remaining;
}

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
    BuiltinResourceMode resourceMode = BuiltinResourceMode.development)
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
    WindowRequest window;
    window.title = windowTitle(options, gameTitle);
    window.iconResource = windowIcon(options, gameIcon);
    window.width = options.width;
    window.height = options.height;
    window.developmentDiagnostics = resourceMode == BuiltinResourceMode.development;
    if (linkedProviders !is null &&
        linkedProviders(context, options, window) != ModuleRegistrationStatus.success)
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
    // The user chose to run the installed game, so its shader and compute programs are first-party.
    context.contentTrust().recordProviderOrigin(gameResourceProvider,
        ContentOrigin(NativeModuleSource.installedGame, game.manifest.identifier, false));
    return true;
}

private bool openUserConfigDatabase(string path, out WardrobeResourceProvider provider,
    out bool writable, out string error)
{
    writable = false;
    if (exists(path))
    {
        provider = WardrobeResourceProvider.open(path, WARDROBE_READ_WRITE, error);
        if (provider !is null)
        {
            writable = true;
            return true;
        }
    }
    provider = WardrobeResourceProvider.open(path, WARDROBE_READ_ONLY, error);
    return provider !is null;
}

/// Builds the Player's execution trust policy. It starts from `ExecutionTrustPolicy.standard()`
/// (first-party content and `--module` paths trusted, public mods refused, embedded document
/// scripts enabled and sandboxed), applies the authorizations stored in the `--user-config`
/// database, then `--allow-mod`, `--deny-mod` and `--no-scripts`, which override them.
bool playerTrustPolicy(const PlayerOptions options, out ExecutionTrustPolicy policy, out string error)
{
    policy = ExecutionTrustPolicy.standard();
    if (options.userConfigPath.length != 0)
    {
        WardrobeResourceProvider preferences;
        bool ignoredWritable;
        if (!openUserConfigDatabase(options.userConfigPath, preferences, ignoredWritable, error))
        {
            error = "unable to open the user configuration '" ~ options.userConfigPath ~ "': " ~ error;
            return false;
        }
        scope (exit) preferences.destroy();
        ExecutionAuthorization[] stored;
        if (!preferences.readAllAuthorizations(stored, error))
        {
            error = "unable to read authorizations from '" ~ options.userConfigPath ~ "': " ~ error;
            return false;
        }
        foreach (authorization; stored)
            policy.apply(authorization);
    }
    foreach (allowed; [true, false])
    {
        foreach (mod; allowed ? options.allowedMods : options.deniedMods)
        {
            policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.nativeModule, mod, allowed));
            policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.script, mod, allowed));
            policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.shader, mod, allowed));
        }
    }
    if (options.noScripts)
        policy.disableDocumentScripts();
    return true;
}

/// Discovers the native modules named by `--module` and those stored in the game database's
/// `module` drawer, loads the ones `policy` permits and registers them. A candidate the policy
/// does not permit is reported and left unloaded. Registration only describes modules; the
/// manifest and the requested capabilities decide which ones activate.
bool registerNativeModules(EngineContext context, const PlayerOptions options, GameDatabase* game,
    ExecutionTrustPolicy policy, out string error)
{
    foreach (path; options.modulePaths)
    {
        NativeModuleCandidate candidate = NativeModuleCandidate(NativeModuleSource.explicitArgument,
            "--module", path);
        string reason;
        if (!policy.permitsNativeModule(candidate, reason))
        {
            error = "the module '" ~ path ~ "' is not permitted: " ~ reason ~ ".";
            return false;
        }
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
    auto discovery = new WardrobeModuleDiscovery(game.content, context.modules(), context.types(),
        NativeModuleSource.installedGame, options.gamePath, policy);
    ModuleDescriptor[] descriptors = discovery.discoverDescriptors();
    if (discovery.error().length != 0)
    {
        error = discovery.error() ~ ".";
        return false;
    }
    foreach (denial; discovery.denials())
        stderr.writeln("bluelava-player: native module '", denial.candidate.identifier,
            "' was not loaded: ", denial.reason, ".");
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

/// Opens and registers host-configured Wardrobe persistence stores and sets execution authority.
bool activatePersistenceStores(EngineContext context, const PlayerOptions options, out string error)
{
    context.persistence().setLocalAuthority(options.localAuthority);
    PersistenceAuthority maxAuth = options.localAuthority
        ? PersistenceAuthority.authoritativeServer
        : PersistenceAuthority.localClient;
    foreach (destId, path; options.saveStores)
    {
        WardrobePersistenceStorageProvider store;
        if (!openPersistenceDatabase(path, PersistenceAccessMode.readWrite, destId, store, error))
        {
            error = "unable to open persistence store '" ~ destId ~ "' at '" ~ path ~ "': " ~ error;
            return false;
        }
        PersistenceStatus st = context.persistence().registerStorageProvider(destId, store, maxAuth, true);
        if (st != PersistenceStatus.success)
        {
            store.destroy();
            error = "unable to register persistence store '" ~ destId ~ "': " ~ st.to!string ~ ".";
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
    bool restoreRequested = !options.newGame && options.loadSaves.length != 0;
    ManifestFailure failure;
    if (context.applyManifest(game.manifest, failure, true, true, !restoreRequested) != ManifestStatus.success)
    {
        error = "unable to apply the manifest '" ~ game.manifest.identifier ~ "' from '" ~
            options.gamePath ~ "': " ~ failure.describe() ~ ".";
        return false;
    }

    ModuleExecutionEnvironment environment = context.modules().actualExecutionEnvironment();
    if (!applyStoredConfiguration(context.configuration(), game.content,
        [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent], environment, error))
        return false;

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

    foreach (capability; game.manifest.optionalCapabilities)
    {
        if (context.modules().capabilityProvider(capability) is null)
            stderr.writeln("bluelava-player: optional capability '", capability,
                "' is not available in this environment.");
    }

    if (!applyGameInputDefinitions(context, options, game, error, preferences))
        return false;
    if (!applyGameStartupInterfaces(context, game, error))
        return false;

    if (restoreRequested)
    {
        foreach (sel; options.loadSaves)
        {
            PersistenceResult res = context.persistence().restoreScope(
                sel.scopeIdentifier, sel.saveIdentifier);
            if (!res.ok())
            {
                error = "unable to restore save '" ~ sel.saveIdentifier ~ "' for scope '" ~
                    sel.scopeIdentifier ~ "': " ~ res.error;
                return false;
            }
        }
        // Instantiate startup prefabs only for domains that were not restored from saved state.
        foreach (instance; game.manifest.startupInstances)
        {
            if (context.persistence().isDomainRestored(instance.domainIdentifier))
                continue;
            Domain target;
            if (!context.domains().lookup(instance.domainIdentifier, target))
                continue;
            PrefabInstantiationResult prefRes;
            if (context.prefabs().instantiate(target, instance.prefabIdentifier, prefRes) !=
                PrefabStatus.success)
            {
                error = "unable to instantiate startup prefab '" ~ instance.prefabIdentifier ~
                    "' in domain '" ~ instance.domainIdentifier ~ "': " ~ prefRes.describe();
                return false;
            }
        }
    }
    return true;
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
        foreach (config; manifest.startupDomains)
        {
            Domain domain;
            if (!context.domains().lookup(config.identifier, domain))
            {
                stderr.writeln("bluelava-player: startup domain '", config.identifier, "' does not exist.");
                return 1;
            }
            if (domain.state() == DomainLifecycleState.running ||
                domain.state() == DomainLifecycleState.paused)
            {
                continue;
            }
            DomainStatus startStatus = domain.start();
            if (startStatus != DomainStatus.success)
            {
                stderr.writeln("bluelava-player: unable to start the domain '", config.identifier, "': ",
                    startStatus.to!string, " ", domain.lastFailedModule(), ".");
                if (scripting !is null && scripting.error().length != 0)
                    stderr.writeln("bluelava-player: ", scripting.error(), ".");
                return 1;
            }
        }
        string initialScope = options.loadSaves.length != 0 ? options.loadSaves[0].scopeIdentifier : "";
        string initialSave = options.loadSaves.length != 0 ? options.loadSaves[0].saveIdentifier : "";
        context.session().syncActiveGameplayState(initialScope, initialSave);
    }

    CutsceneCapability startupCinematic;
    CutsceneHandle cinematicHandle;
    if (manifest.startupCutscene.resource.length != 0 && (options.newGame || options.loadSaves.length == 0))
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

    TickLimit limit = new TickLimit();
    limit.context = context;
    limit.remaining = options.frames;
    sulfur_runtime_hook limitHook;
    bool limitHookInstalled = false;
    if (options.frames != 0)
    {
        GC.addRoot(cast(void*) limit);
        if (context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0,
            &stopAfterTicks, cast(void*) limit, &limitHook) != SULFUR_STATUS_SUCCESS)
        {
            GC.removeRoot(cast(void*) limit);
            stderr.writeln("bluelava-player: unable to install the frame limit.");
            return 1;
        }
        limitHookInstalled = true;
    }
    scope (exit)
    {
        if (limitHookInstalled)
        {
            cast(void) context.removeRuntimeHook(limitHook);
            GC.removeRoot(cast(void*) limit);
        }
    }

    sulfur_status status = context.run();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: runtime stopped with ",
            sulfur_status_string(status).to!string, ".");
        if (scripting !is null && scripting.error().length != 0)
            stderr.writeln("bluelava-player: ", scripting.error(), ".");
        return 1;
    }
    CutsceneProgress progress;
    if (startupCinematic !is null &&
        startupCinematic.inspect(cinematicHandle, progress) == CutsceneStatus.success &&
        progress.state == CutsceneState.failed)
    {
        stderr.writeln("bluelava-player: cutscene '", progress.resource, "' failed: ", progress.error, ".");
        return 1;
    }
    foreach (domain; context.domains().enumerate())
    {
        if (domain.lastStatus() != DomainStatus.success)
        {
            stderr.writeln("bluelava-player: the domain '", domain.identifier(), "' failed: ",
                domain.lastStatus().to!string, " ", domain.lastFailedModule(), ".");
            return 1;
        }
    }
    bool stopped = true;
    if (context.session().exitRequested())
    {
        SessionResult exitRes = context.session().lastExitResult();
        if (!exitRes.ok())
        {
            stderr.writeln("bluelava-player: session exit failed (", exitRes.status.to!string,
                "): ", exitRes.error);
            stopped = false;
        }
    }
    else
    {
        PersistenceResult shutdownSave = context.persistence().executeTrigger(
            PersistenceTriggerKind.lifecycleShutdown);
        if (!shutdownSave.ok())
        {
            stderr.writeln("bluelava-player: shutdown persistence failed for scope '",
                shutdownSave.scopeIdentifier, "': ", shutdownSave.error);
            stopped = false;
        }
        string asyncErr;
        if (context.persistence().waitPendingAsyncChecked(asyncErr) != PersistenceStatus.success)
        {
            stderr.writeln("bluelava-player: pending persistence write failed during shutdown: ",
                asyncErr);
            stopped = false;
        }
    }
    foreach_reverse (domain; context.domains().enumerate())
    {
        if (domain.state() == DomainLifecycleState.running || domain.state() == DomainLifecycleState.paused)
        {
            DomainStatus stopStatus = domain.stop();
            if (stopStatus != DomainStatus.success)
            {
                stderr.writeln("bluelava-player: unable to stop the domain '", domain.identifier(),
                    "': ", stopStatus.to!string, ".");
                stopped = false;
            }
        }
    }
    if (scripting !is null)
    {
        stopped = scripting.finish() && stopped;
        if (!stopped && scripting.error().length != 0)
            stderr.writeln("bluelava-player: ", scripting.error(), ".");
    }
    if (!context.session().exitRequested())
    {
        string closeErr;
        if (context.persistence().closeOwnedProviders(closeErr) != PersistenceStatus.success)
        {
            stderr.writeln("bluelava-player: persistence store close failed during shutdown: ",
                closeErr);
            stopped = false;
        }
    }
    return stopped ? 0 : 1;
}

private bool parseHexPublicKey32(string hex, out ubyte[32] outKey)
{
    if (hex.length != 64) return false;
    static int nibble(char c)
    {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    }
    for (size_t i = 0; i < 32; ++i)
    {
        int hi = nibble(hex[i * 2]);
        int lo = nibble(hex[i * 2 + 1]);
        if (hi < 0 || lo < 0) return false;
        outKey[i] = cast(ubyte) ((hi << 4) | lo);
    }
    return true;
}

/// Discovers and activates bundled or development-cooked content packages (base game,
/// expansions, and mods) using the shared Core `ContentPackageManager` and `WardrobePackageBackend`.
bool discoverAndActivateContentPackages(EngineContext context, const PlayerOptions options,
    string contentRoot, string modRoot, bool isDevelopment, bool devTrust,
    out GameDatabase primaryGame, out string error)
{
    primaryGame = GameDatabase.init;
    auto backend = new WardrobePackageBackend();

    foreach (hexKey; options.publisherKeysHex)
    {
        ubyte[32] keyBytes;
        if (!parseHexPublicKey32(hexKey, keyBytes))
        {
            error = "Invalid --publisher-key hex string.";
            return false;
        }
        context.packages().addPublisherPublicKey(keyBytes);
    }
    // Development trust applies ONLY to development packages when explicitly enabled.
    context.packages().setDevelopmentTrustEnabled(isDevelopment && devTrust);

    // Build activation preferences: start from user-config DB if supplied, then apply CLI overrides.
    PackageActivationPreferences prefs;
    if (options.userConfigPath.length != 0)
    {
        string prefErr;
        auto userReader = WardrobeResourceProvider.open(options.userConfigPath,
            WARDROBE_READ_ONLY, prefErr);
        if (userReader !is null)
        {
            scope (exit) userReader.destroy();
            string[] prefPtrs;
            if (userReader.listPointers("package_preference", prefPtrs, prefErr) &&
                prefPtrs.length > 0)
            {
                string gameId = prefPtrs[0];
                enum pfx = "@package_preference:";
                if (gameId.length > pfx.length && gameId[0 .. pfx.length] == pfx)
                    gameId = gameId[pfx.length .. $];
                cast(void) userReader.loadPackageActivationPreferences(gameId, prefs, prefErr);
            }

            ConfigurationLayer userLayer;
            if (userReader.loadUserPreferences(userLayer, prefErr))
            {
                ConfigurationLayer packageLayer;
                packageLayer.sourceIdentifier = userLayer.sourceIdentifier;
                packageLayer.scopeLevel = ConfigurationScope.userPreferences;
                foreach (ref entry; userLayer.entries)
                {
                    if (entry.identifier.startsWith("package."))
                    {
                        packageLayer.entries ~= entry;
                    }
                }

                auto environment = context.modules().actualExecutionEnvironment();
                if (packageLayer.entries.length != 0 &&
                    context.configuration().applyLayer(packageLayer, environment) == ManifestStatus.success)
                {
                    context.packages().setPreferences(prefs);
                    context.packages().loadPreferencesFromConfiguration();
                    const loaded = context.packages().preferences();
                    prefs.enabledExpansions = loaded.enabledExpansions.dup;
                    prefs.disabledExpansions = loaded.disabledExpansions.dup;
                    prefs.enabledMods = loaded.enabledMods.dup;
                    prefs.disabledMods = loaded.disabledMods.dup;
                    prefs.activationOrder = loaded.activationOrder.dup;
                }
            }
        }
    }
    foreach (id; options.enabledExpansions)
        if (!prefs.enabledExpansions.canFind(id)) prefs.enabledExpansions ~= id;
    foreach (id; options.disabledExpansions)
        if (!prefs.disabledExpansions.canFind(id)) prefs.disabledExpansions ~= id;
    foreach (id; options.enabledMods)
        if (!prefs.enabledMods.canFind(id)) prefs.enabledMods ~= id;
    foreach (id; options.disabledMods)
        if (!prefs.disabledMods.canFind(id)) prefs.disabledMods ~= id;
    if (options.activationOrder.length != 0)
        prefs.activationOrder = options.activationOrder.dup;
    context.packages().setPreferences(prefs);

    size_t discovered = context.packages().discoverBundledLayout(
        contentRoot, modRoot, backend, isDevelopment, options.modDirs);
    if (discovered == 0)
    {
        error = "No valid content packages discovered under '" ~ contentRoot ~ "'.";
        return false;
    }

    // Collect requested package IDs: base game + enabled expansions + enabled mods.
    string[] requested;
    string baseGameId;
    foreach (rec; context.packages().discoveredPackages())
    {
        if (rec.manifest.packageKind == ContentPackageKind.game)
        {
            if (options.manifestIdentifier.length == 0 ||
                rec.manifest.identifier == options.manifestIdentifier)
            {
                baseGameId = rec.manifest.identifier;
                requested ~= baseGameId;
            }
        }
        else if (rec.enabled)
        {
            requested ~= rec.manifest.identifier;
        }
    }
    if (baseGameId.length == 0)
    {
        error = "No base game package found under '" ~ buildPath(contentRoot, "game") ~ "'.";
        return false;
    }

    PackageResolutionResult res;
    if (!context.packages().activatePackages(requested, backend, res))
    {
        error = "Content package resolution/activation failed: " ~ res.errors.join("; ");
        return false;
    }

    ContentPackageRecord baseRec;
    if (!context.packages().lookupPackage(baseGameId, baseRec))
    {
        error = "Activated base game record '" ~ baseGameId ~ "' could not be retrieved.";
        return false;
    }
    primaryGame.manifest = baseRec.manifest;
    primaryGame.content = cast(WardrobeResourceProvider) context.packages().activeProvider(baseGameId);
    if (primaryGame.content is null)
    {
        error = "Base game package provider is not a WardrobeResourceProvider.";
        return false;
    }

    // Wire LayeredPrefabProvider through CachedPrefabProvider so prefabs honor package overrides!
    CachedPrefabProvider cachedPrefabs;
    sulfur_status cacheSt = CachedPrefabProvider.create(context.resourceCache(),
        context.packages().prefabProvider(), cachedPrefabs);
    if (cacheSt != SULFUR_STATUS_SUCCESS)
    {
        error = "Unable to install layered prefab cache: " ~ cacheSt.to!string;
        return false;
    }
    context.prefabs().setProvider(cachedPrefabs);
    error = null;
    return true;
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

    EngineContext context = createPlayerContext(options, game.manifest.title, linkedProviders,
        game.manifest.icon, builtinResources.mode);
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

    ExecutionTrustPolicy trustPolicy;
    if (!playerTrustPolicy(options, trustPolicy, error) ||
        !registerNativeModules(context, options, hasGame ? &game : null, trustPolicy, error))
    {
        stderr.writeln("bluelava-player: ", error);
        return 1;
    }
    context.contentTrust().setPolicy(trustPolicy);

    foreach (capability, identifier; options.providers)
    {
        if (!context.modules().selectCapabilityProvider(capability, identifier))
        {
            stderr.writeln("bluelava-player: module '", identifier,
                "' is not a registered provider of '", capability, "'.");
            return 1;
        }
    }

    if (!activatePersistenceStores(context, options, error))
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
    if (hasGame && !options.noScripts &&
        !GameplayScripting.start(context, game.manifest, gameResourceProvider, scripting, error))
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
