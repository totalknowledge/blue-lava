// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.application.host;

import bluelava.application.options : ApplicationOptions;
import bluelava.core.manifest : effectiveReplicatedDomains;
import bluelava.core.context;
import bluelava.core.native_modules : NativeLibrary;
import bluelava.core.scripting_runtime : GameplayScripting;
import bluelava.core.trust : ContentOrigin, ExecutableKind, ExecutionAuthorization, ExecutionTrustPolicy,
    NativeModuleCandidate, NativeModuleSource, TrustTier;
import bluelava.wardrobe.game_database : GameDatabase, applyStoredConfiguration, openPersistenceDatabase;
import bluelava.wardrobe.module_discovery : WardrobeModuleDiscovery;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY, WARDROBE_READ_WRITE;
import bluelava.wardrobe.package_backend : WardrobePackageBackend;
import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.algorithm.searching : canFind, startsWith;
import std.array : join;
import std.conv : to;
import std.file : exists;
import std.path : buildPath;
import std.stdio : stderr;

/// Resource provider identifier under which the loaded game database is registered.
enum gameResourceProvider = "game";

EngineContext createApplicationContext(ModuleExecutionEnvironment environment,
    ulong tickNanoseconds = 16_666_667)
{
    EngineConfig config;
    config.mode = EngineExecutionMode.fixedRate;
    config.fixedDeltaNanoseconds = tickNanoseconds;
    config.tickIntervalNanoseconds = tickNanoseconds;
    config.render_on_demand = environment == ModuleExecutionEnvironment.server;
    auto context = EngineContext.create(config);
    if (context !is null)
    {
        context.modules().setExecutionEnvironment(environment);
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
    context.contentTrust().recordProviderOrigin(gameResourceProvider,
        ContentOrigin(NativeModuleSource.installedGame, game.manifest.identifier, false));
    return true;
}

bool openUserConfigDatabase(string path, out WardrobeResourceProvider provider,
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
bool playerTrustPolicy(const ApplicationOptions options, out ExecutionTrustPolicy policy, out string error)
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
bool registerNativeModules(EngineContext context, const ApplicationOptions options, GameDatabase* game,
    ExecutionTrustPolicy policy, out string error, string applicationName = "bluelava-player")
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
        stderr.writeln(applicationName, ": native module '", denial.candidate.identifier,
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
bool activatePersistenceStores(EngineContext context, const ApplicationOptions options, out string error)
{
    // A Player connected to a remote authority never writes authoritative state.
    bool authority = options.localAuthority && !options.remote.requested();
    context.persistence().setLocalAuthority(authority);
    PersistenceAuthority maxAuth = authority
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

bool configureApplication(EngineContext context, const ApplicationOptions options,
    GameDatabase* game, out string error, string applicationName = "bluelava-player")
{
    ExecutionTrustPolicy trustPolicy;
    if (!playerTrustPolicy(options, trustPolicy, error) ||
        !registerNativeModules(context, options, game, trustPolicy, error, applicationName))
    {
        return false;
    }
    context.contentTrust().setPolicy(trustPolicy);
    foreach (capability, identifier; options.providers)
    {
        if (!context.modules().selectCapabilityProvider(capability, identifier))
        {
            error = "module '" ~ identifier ~ "' is not a registered provider of '" ~ capability ~ "'.";
            return false;
        }
    }
    return activatePersistenceStores(context, options, error);
}

bool applyApplicationManifest(EngineContext context, const ApplicationOptions options,
    GameDatabase game, out string error, bool createStartupDomains = true,
    scope ManifestStatus delegate() beforeActivation = null)
{
    bool restoreRequested = !options.newGame && options.loadSaves.length != 0;
    ManifestFailure failure;
    auto environment = context.modules().actualExecutionEnvironment();
    bool server = environment == ModuleExecutionEnvironment.server;
    // With a remote authority, restoreStartupSaves instantiates prefabs into client-local domains only.
    ManifestStatus status = context.applyManifest(game.manifest, failure, true, createStartupDomains,
        !restoreRequested && !options.remote.requested(), {
            if (server && !applyStoredConfiguration(context.configuration(), game.content,
                [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent], environment,
                error))
            {
                return ManifestStatus.invalidSettingValue;
            }
            if (!server)
            {
                applyWindowStartupConfiguration(context, game.content, options.userConfigPath, environment);
            }
            return beforeActivation is null ? ManifestStatus.success : beforeActivation();
        });
    if (status != ManifestStatus.success)
    {
        if (error.length == 0)
        {
            error = "unable to apply the manifest '" ~ game.manifest.identifier ~ "' from '" ~
                options.gamePath ~ "': " ~ failure.describe() ~ ".";
        }
        return false;
    }
    return server || applyStoredConfiguration(context.configuration(), game.content,
        [ConfigurationScope.gameDeveloper, ConfigurationScope.officialContent], environment, error);
}

private void applyWindowStartupConfiguration(EngineContext context, WardrobeResourceProvider store,
    string userConfigPath, ModuleExecutionEnvironment environment)
{
    if (context is null || context.configuration() is null || store is null)
        return;

    void applyFiltered(const ConfigurationLayer source)
    {
        ConfigurationLayer filtered;
        filtered.sourceIdentifier = source.sourceIdentifier;
        filtered.scopeLevel = source.scopeLevel;
        foreach (ref entry; source.entries)
        {
            if (entry.identifier.startsWith("window."))
                filtered.entries ~= entry;
        }
        if (filtered.entries.length != 0)
            cast(void) context.configuration().applyLayer(filtered, environment);
    }

    ConfigurationLayer[] layers;
    string ignoredErr;
    if (store.readAllConfigurations(layers, ignoredErr))
    {
        foreach (ref layer; layers)
        {
            if (layer.scopeLevel == ConfigurationScope.gameDeveloper ||
                layer.scopeLevel == ConfigurationScope.officialContent)
            {
                applyFiltered(layer);
            }
        }
    }
    if (userConfigPath.length != 0)
    {
        auto userReader = WardrobeResourceProvider.open(userConfigPath, WARDROBE_READ_ONLY, ignoredErr);
        if (userReader !is null)
        {
            scope (exit) userReader.destroy();
            ConfigurationLayer userLayer;
            if (userReader.loadUserPreferences(userLayer, ignoredErr))
                applyFiltered(userLayer);
        }
    }
}

void reportUnavailableOptionalModules(EngineContext context, const GameManifest manifest,
    string applicationName)
{
    foreach (capability; manifest.optionalCapabilities)
    {
        if (context.modules().capabilityProvider(capability) is null)
        {
            stderr.writeln(applicationName, ": optional capability '", capability,
                "' is not available in this environment.");
        }
    }
    foreach (moduleIdentifier; manifest.optionalModules)
    {
        if (context.modules().activeModule(moduleIdentifier) is null)
        {
            stderr.writeln(applicationName, ": optional module '", moduleIdentifier,
                "' is not available in this environment.");
        }
    }
}

bool restoreStartupSaves(EngineContext context, const ApplicationOptions options,
    const GameManifest manifest, out string error)
{
    if (!options.remote.requested() && (options.newGame || options.loadSaves.length == 0))
    {
        return true;
    }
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
    auto server = context.modules().actualExecutionEnvironment() == ModuleExecutionEnvironment.server;
    auto gameplayDomains = server ? context.session().effectiveGameplayDomains() : null;
    // The remote authority populates replicated domains; only client-local domains get startup prefabs.
    auto replicated = options.remote.requested() ? effectiveReplicatedDomains(manifest) : null;
    foreach (instance; manifest.startupInstances)
    {
        if ((server && !gameplayDomains.canFind(instance.domainIdentifier)) ||
            replicated.canFind(instance.domainIdentifier) ||
            context.persistence().isDomainRestored(instance.domainIdentifier))
        {
            continue;
        }
        Domain target;
        if (!context.domains().lookup(instance.domainIdentifier, target))
        {
            continue;
        }
        PrefabInstantiationResult prefRes;
        if (context.prefabs().instantiate(target, instance.prefabIdentifier, prefRes) !=
            PrefabStatus.success)
        {
            error = "unable to instantiate startup prefab '" ~ instance.prefabIdentifier ~
                "' in domain '" ~ instance.domainIdentifier ~ "': " ~ prefRes.describe();
            return false;
        }
    }
    return true;
}

bool startStartupDomains(EngineContext context, const ApplicationOptions options,
    const GameManifest manifest, string applicationName, GameplayScripting scripting)
{
    bool isServer = context.modules().actualExecutionEnvironment() == ModuleExecutionEnvironment.server;
    auto gameplayDomains = isServer ? context.session().effectiveGameplayDomains() : null;
    foreach (config; manifest.startupDomains)
    {
        if (isServer && !gameplayDomains.canFind(config.identifier))
        {
            continue;
        }
        Domain domain;
        if (!context.domains().lookup(config.identifier, domain))
        {
            stderr.writeln(applicationName, ": startup domain '", config.identifier, "' does not exist.");
            return false;
        }
        if (domain.state() == DomainLifecycleState.running ||
            domain.state() == DomainLifecycleState.paused)
        {
            continue;
        }
        DomainStatus startStatus = domain.start();
        if (startStatus != DomainStatus.success)
        {
            stderr.writeln(applicationName, ": unable to start the domain '", config.identifier, "': ",
                startStatus.to!string, " ", domain.lastFailedModule(), ".");
            if (scripting !is null && scripting.error().length != 0)
                stderr.writeln(applicationName, ": ", scripting.error(), ".");
            return false;
        }
    }
    string initialScope = options.loadSaves.length != 0 ? options.loadSaves[0].scopeIdentifier : "";
    string initialSave = options.loadSaves.length != 0 ? options.loadSaves[0].saveIdentifier : "";
    context.session().syncActiveGameplayState(initialScope, initialSave);
    return true;
}

private extern(C) sulfur_status stopAfterTicks(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    auto remaining = cast(ulong*) user;
    if (*remaining > 0 && --*remaining == 0)
    {
        return sulfur_runtime_request_stop(runtime);
    }
    return SULFUR_STATUS_SUCCESS;
}

int runApplicationRuntime(EngineContext context, ulong frames, string applicationName,
    GameplayScripting scripting, scope bool delegate() checkAfterRun = null)
{
    ulong remaining = frames;
    sulfur_runtime_hook limitHook;
    if (frames != 0 && context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0,
        &stopAfterTicks, &remaining, &limitHook) != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln(applicationName, ": unable to install the frame limit.");
        return 1;
    }
    scope (exit)
    {
        if (frames != 0)
        {
            cast(void) context.removeRuntimeHook(limitHook);
        }
    }

    sulfur_status status = context.run();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln(applicationName, ": runtime stopped with ",
            sulfur_status_string(status).to!string, ".");
        if (scripting !is null && scripting.error().length != 0)
            stderr.writeln(applicationName, ": ", scripting.error(), ".");
        return 1;
    }
    if (checkAfterRun !is null && !checkAfterRun())
    {
        return 1;
    }
    foreach (domain; context.domains().enumerate())
    {
        if (domain.lastStatus() != DomainStatus.success)
        {
            stderr.writeln(applicationName, ": the domain '", domain.identifier(), "' failed: ",
                domain.lastStatus().to!string, " ", domain.lastFailedModule(), ".");
            return 1;
        }
    }
    bool stopped = true;
    if (context.modules().actualExecutionEnvironment() == ModuleExecutionEnvironment.server &&
        !context.session().exitRequested())
    {
        SessionExitOptions exitOptions;
        exitOptions.closePersistenceStores = false;
        SessionResult exitResult = context.session().requestExit(exitOptions);
        if (!exitResult.ok() && !context.session().exitRequested())
        {
            stderr.writeln(applicationName, ": session exit failed (", exitResult.status.to!string,
                "): ", exitResult.error);
            stopped = false;
        }
    }
    if (context.session().exitRequested())
    {
        SessionResult exitRes = context.session().lastExitResult();
        if (!exitRes.ok())
        {
            stderr.writeln(applicationName, ": session exit failed (", exitRes.status.to!string,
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
            stderr.writeln(applicationName, ": shutdown persistence failed for scope '",
                shutdownSave.scopeIdentifier, "': ", shutdownSave.error);
            stopped = false;
        }
        string asyncErr;
        if (context.persistence().waitPendingAsyncChecked(asyncErr) != PersistenceStatus.success)
        {
            stderr.writeln(applicationName, ": pending persistence write failed during shutdown: ",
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
                stderr.writeln(applicationName, ": unable to stop the domain '", domain.identifier(),
                    "': ", stopStatus.to!string, ".");
                stopped = false;
            }
        }
    }
    if (scripting !is null)
    {
        stopped = scripting.finish() && stopped;
        if (!stopped && scripting.error().length != 0)
            stderr.writeln(applicationName, ": ", scripting.error(), ".");
    }
    string closeError;
    if (context.persistence().closeOwnedProviders(closeError) != PersistenceStatus.success)
    {
        stderr.writeln(applicationName, ": persistence store close failed during shutdown: ", closeError);
        stopped = false;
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
bool discoverAndActivateContentPackages(EngineContext context, const ApplicationOptions options,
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

