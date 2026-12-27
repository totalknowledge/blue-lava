// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.session;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainConfig, DomainLifecycleState, DomainStatus,
    DomainAuthority,
    validateDomainConfig;
import bluelava.core.manifest : GameManifest, SessionManifestConfig, StartupPrefabInstance,
    StartupUiInterface;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment;
import bluelava.core.persistence : PersistenceManager;
import bluelava.core.persistence_model : PersistenceAuthority, PersistenceRecordMetadata,
    PersistenceResult, PersistenceScopeDefinition, PersistenceStatus, PersistenceTriggerKind;
import bluelava.core.prefab : PrefabInstantiationResult, PrefabStatus;
import bluelava.core.types : validIdentifier;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind;
import std.algorithm.sorting : sort;
import std.conv : to;

/// Lifecycle state of the engine context's active game session coordinator.
enum SessionState : uint
{
    inactive = 0,
    mainMenu = 1,
    starting = 2,
    active = 3,
    paused = 4,
    transitioning = 5,
    ending = 6,
    exiting = 7,
}

/// Kind of session lifecycle transition or operation.
enum SessionTransitionKind : uint
{
    enterMainMenu = 0,
    startNewGame = 1,
    loadGame = 2,
    continueGame = 3,
    saveGame = 4,
    pauseGameplay = 5,
    resumeGameplay = 6,
    endSession = 7,
    returnToMainMenu = 8,
    exitApplication = 9,
}

/// Status codes returned by GameSessionManager operations.
enum SessionStatus : uint
{
    success = 0,
    invalidArgument,
    invalidState,
    notConfigured,
    authorityViolation,
    unauthorized,
    noSavedGame,
    domainError,
    prefabError,
    persistenceError,
    closeError,
    hookRejected,
    transitionInProgress,
    contextDestroyed,
}

/// Sulfur event payload emitted for session lifecycle transitions and operations.
struct SessionLifecycleEvent
{
    ulong contextIdentifier;
    SessionTransitionKind transition;
    SessionState previousState;
    SessionState currentState;
    SessionStatus status;
    ulong sessionGeneration;
    char[128] scopeIdentifier = '\0';
    char[128] saveIdentifier = '\0';
}

/// Sulfur event type for game session lifecycle notifications.
static immutable sulfur_event_type sessionLifecycleEventType = sulfur_event_type(
    SessionLifecycleEvent.sizeof, null, null, null, null);

/// Programmatic session configuration, populated either from a GameManifest or directly by code.
struct SessionConfig
{
    DomainConfig[] domains;
    StartupPrefabInstance[] startupInstances;
    StartupUiInterface[] startupInterfaces;
    SessionManifestConfig policy;
    string[] defaultPersistenceScopes;
}

/// Options for starting a new gameplay session.
struct SessionStartOptions
{
    /// Optional explicit save scope to bind as the active session scope.
    string scopeIdentifier;
    /// Optional explicit instance key for the active session scope.
    string instanceKey;
    /// Optional game-defined transition tag passed through to SessionLifecycleHandlers.
    string transitionTag;
    /// Allows a non-authoritative client to enter client-side presentation domains only.
    bool clientPresentationOnly = false;
    /// Joins a game whose state a remote authority decides. Allowed without local authority. The
    /// gameplay domains are created as replicas (`DomainAuthority.replica`) without startup
    /// prefabs, for replication to fill. Pausing such a session pauses presentation only, the
    /// replicas keep receiving state, and ending it saves nothing authoritative.
    bool remoteAuthority = false;
}

/// Options for saving the active gameplay session.
struct SessionSaveOptions
{
    /// Target persistence scope (defaults to the configured session default save scope).
    string scopeIdentifier;
    /// Optional persistence instance key override.
    string instanceKey;
    /// Save category metadata (default `"save"`).
    string category = "save";
    /// Optional user-facing save display name.
    string displayName;
    /// Optional persistence policy override.
    string policyIdentifier;
    /// Optional game-defined transition tag.
    string transitionTag;
    /// Permits saving a non-gameplay scope even when no gameplay session is active.
    bool allowOutsideGameplay = false;
}

/// Options for loading or continuing a saved game session.
struct SessionLoadOptions
{
    /// Persistence scope to load from (optional for continueLatestGame, defaults to session scopes).
    string scopeIdentifier;
    /// Optional persistence instance key override.
    string instanceKey;
    /// Optional category filter (used by continueLatestGame).
    string categoryFilter;
    /// Optional persistence policy override.
    string policyIdentifier;
    /// Optional game-defined transition tag.
    string transitionTag;
    /// When true, preserves a domain's saved paused state instead of resuming into active play.
    bool preservePausedState = false;
}

/// Options for ending a gameplay session or returning to the main menu.
struct SessionEndOptions
{
    /// When true, saves the active session before ending it.
    bool saveBeforeEnd = false;
    /// Save identifier to use when `saveBeforeEnd` (or `autoSaveOnSessionEnd`) is active.
    string saveIdentifier;
    /// Target scope for pre-end save (defaults to active/default scope).
    string scopeIdentifier;
    /// Save category for pre-end save.
    string category = "autosave";
    /// Optional display name for pre-end save.
    string displayName;
    /// When false (default), a failed pre-end save aborts teardown so progress is not discarded.
    bool forceOnSaveFailure = false;
    /// Optional game-defined transition tag.
    string transitionTag;
}

/// Options for clean application shutdown via `requestExit`.
struct SessionExitOptions
{
    /// When true and gameplay is active/paused, saves the active session before exiting.
    bool saveBeforeExit = false;
    /// Save identifier to use when `saveBeforeExit` is true.
    string saveIdentifier;
    /// Scope for pre-exit save.
    string scopeIdentifier;
    /// Save category for pre-exit save.
    string category = "autosave";
    /// Optional display name for pre-exit save.
    string displayName;
    /// When false (default), a failed explicit pre-exit save cancels exit so the game can handle it.
    bool forceOnSaveFailure = false;
    /// When true (default), closes manager-owned persistence stores with checked-close verification.
    bool closePersistenceStores = true;
    /// Optional game-defined transition tag.
    string transitionTag;
}

/// Structured result returned by every GameSessionManager operation.
struct SessionResult
{
    SessionStatus status = SessionStatus.success;
    SessionState state = SessionState.inactive;
    SessionTransitionKind transition = SessionTransitionKind.enterMainMenu;
    ulong sessionGeneration = 0;
    string scopeIdentifier;
    string saveIdentifier;
    PersistenceStatus persistenceStatus = PersistenceStatus.success;
    string error;

    bool ok() const
    {
        return status == SessionStatus.success;
    }
}

/// Snapshot of current session state and domain ownership.
struct SessionInfo
{
    SessionState state = SessionState.inactive;
    ulong sessionGeneration = 0;
    string activeScope;
    string activeSaveIdentifier;
    bool hasActiveGameplay = false;
    bool localAuthority = true;
    bool exitRequested = false;
    string[] menuDomains;
    string[] gameplayDomains;
}

/// Context passed to registered `SessionLifecycleHandler` callbacks.
struct SessionTransitionContext
{
    EngineContext engine;
    SessionTransitionKind transition;
    SessionState previousState;
    SessionState targetState;
    ulong sessionGeneration;
    string scopeIdentifier;
    string saveIdentifier;
    string transitionTag;
    string[] menuDomains;
    string[] gameplayDomains;
    const(StartupUiInterface)[] startupInterfaces;
}

/// Game- or capability-registered hook customizing session initialization, restoration,
/// cleanup, pause presentation, and menu/gameplay transitions without coupling Core to
/// optional presentation modules (UI, Audio, Video, Cutscene, Scene, Graphics).
interface SessionLifecycleHandler
{
    string handlerIdentifier() const;
    int handlerPriority() const;

    SessionStatus onBeforeTransition(ref SessionTransitionContext ctx, out string error);
    SessionStatus onInitializeNewSession(ref SessionTransitionContext ctx, out string error);
    SessionStatus onRestoreSession(ref SessionTransitionContext ctx, out string error);
    SessionStatus onAfterTransition(ref SessionTransitionContext ctx, out string error);
    SessionStatus onCleanupSession(ref SessionTransitionContext ctx, out string error);
    SessionStatus onPauseChanged(bool paused, ref SessionTransitionContext ctx, out string error);
}

/// Convenient base class providing no-op defaults for games implementing only a subset of hooks.
class SessionLifecycleHandlerBase : SessionLifecycleHandler
{
    private string id;
    private int prio;

    this(string identifier, int priority = 0)
    {
        id = identifier;
        prio = priority;
    }

    override string handlerIdentifier() const { return id; }
    override int handlerPriority() const { return prio; }

    override SessionStatus onBeforeTransition(ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onInitializeNewSession(ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onRestoreSession(ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onAfterTransition(ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onCleanupSession(ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onPauseChanged(bool paused, ref SessionTransitionContext ctx, out string error)
    {
        error = null;
        return SessionStatus.success;
    }
}

private void copyFixedCString(size_t N)(ref char[N] dest, string src)
{
    dest[] = '\0';
    if (src.length == 0)
        return;
    size_t count = src.length < (N - 1) ? src.length : (N - 1);
    dest[0 .. count] = src[0 .. count];
}

private bool isSaveNewer(const ref PersistenceRecordMetadata a, const ref PersistenceRecordMetadata b)
{
    if (a.modifiedUnixSeconds != b.modifiedUnixSeconds)
        return a.modifiedUnixSeconds > b.modifiedUnixSeconds;
    if (a.sequenceNumber != b.sequenceNumber)
        return a.sequenceNumber > b.sequenceNumber;
    if (a.createdUnixSeconds != b.createdUnixSeconds)
        return a.createdUnixSeconds > b.createdUnixSeconds;
    return a.saveIdentifier > b.saveIdentifier;
}

private DomainConfig cloneDomainConfig(const ref DomainConfig src)
{
    DomainConfig copy;
    copy.identifier = src.identifier;
    copy.name = src.name;
    copy.description = src.description;
    copy.timeScale = src.timeScale;
    copy.fixedDeltaNanoseconds = src.fixedDeltaNanoseconds;
    copy.updateIntervalNanoseconds = src.updateIntervalNanoseconds;
    copy.maxElapsedNanoseconds = src.maxElapsedNanoseconds;
    copy.maxFixedSteps = src.maxFixedSteps;
    copy.stepMode = src.stepMode;
    copy.scripts = src.scripts.dup;
    return copy;
}

private SessionManifestConfig cloneSessionPolicy(const ref SessionManifestConfig src)
{
    SessionManifestConfig copy;
    copy.menuDomains = src.menuDomains.dup;
    copy.gameplayDomains = src.gameplayDomains.dup;
    copy.sessionPersistenceScopes = src.sessionPersistenceScopes.dup;
    copy.defaultSaveScope = src.defaultSaveScope;
    copy.continueCategories = src.continueCategories.dup;
    copy.startInMainMenu = src.startInMainMenu;
    copy.autoSaveOnSessionEnd = src.autoSaveOnSessionEnd;
    copy.autoSaveOnPause = src.autoSaveOnPause;
    copy.allowScriptSessionControl = src.allowScriptSessionControl;
    return copy;
}

/// Reusable context-owned coordinator for menu/gameplay transitions, new/continue/load/save
/// workflows, pause/resume, clean session teardown, and checked application shutdown.
///
/// Reuses existing Core `DomainManager`, `PrefabRegistry`, `PersistenceManager`, `ResourceCache`,
/// and Sulfur event infrastructure. Keeps Core independent of Wardrobe and optional presentation
/// modules while allowing games and Player bridges to customize behavior via `SessionLifecycleHandler`.
final class GameSessionManager
{
    private EngineContext engine;
    private SessionConfig config;
    private bool configured;
    private SessionState currentState = SessionState.inactive;
    private ulong generation = 0;
    private string activeScopeId;
    private bool remoteSession;
    private string activeSaveId;
    private bool inTransition = false;
    private bool exitRequestedFlag = false;
    private SessionResult lastExitOutcome;
    private SessionLifecycleHandler[] handlers;
    private Domain scriptRestartDomain;
    private bool destroyed = false;
    private bool[string] disabledDomains;

    package this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    /// Configures session domains, startup prefabs/interfaces, and policies directly from code.
    SessionStatus configure(SessionConfig sessionConfig, out string error)
    {
        error = null;
        if (destroyed || engine is null || engine.isDestroyed())
        {
            error = "Engine context is destroyed";
            return SessionStatus.contextDestroyed;
        }
        bool[string] knownDomains;
        foreach (ref dom; sessionConfig.domains)
        {
            if (!validateDomainConfig(dom) || (dom.identifier in knownDomains) !is null)
            {
                error = "Invalid or duplicate domain configuration '" ~ dom.identifier ~ "'";
                return SessionStatus.invalidArgument;
            }
            knownDomains[dom.identifier] = true;
        }
        bool[string] seenMenu;
        foreach (id; sessionConfig.policy.menuDomains)
        {
            if (!validIdentifier(id) || (id in seenMenu) !is null || (id in knownDomains) is null)
            {
                error = "Invalid menu domain '" ~ id ~ "' in session configuration";
                return SessionStatus.invalidArgument;
            }
            seenMenu[id] = true;
        }
        bool[string] seenGameplay;
        foreach (id; sessionConfig.policy.gameplayDomains)
        {
            if (!validIdentifier(id) || (id in seenGameplay) !is null ||
                (id in seenMenu) !is null || (id in knownDomains) is null)
            {
                error = "Invalid gameplay domain '" ~ id ~ "' in session configuration";
                return SessionStatus.invalidArgument;
            }
            seenGameplay[id] = true;
        }
        if (sessionConfig.policy.startInMainMenu && sessionConfig.policy.menuDomains.length == 0)
        {
            error = "startInMainMenu requires at least one declared menu domain";
            return SessionStatus.invalidArgument;
        }

        config.domains = sessionConfig.domains.dup;
        config.startupInstances = sessionConfig.startupInstances.dup;
        config.startupInterfaces = sessionConfig.startupInterfaces.dup;
        config.policy = sessionConfig.policy;
        config.policy.menuDomains = sessionConfig.policy.menuDomains.dup;
        config.policy.gameplayDomains = sessionConfig.policy.gameplayDomains.dup;
        config.policy.sessionPersistenceScopes = sessionConfig.policy.sessionPersistenceScopes.dup;
        config.policy.continueCategories = sessionConfig.policy.continueCategories.dup;
        config.defaultPersistenceScopes = sessionConfig.defaultPersistenceScopes.dup;
        disabledDomains = null;
        configured = true;
        return SessionStatus.success;
    }

    /// Binds a `GameManifest` into the session manager (called automatically by `EngineContext.applyManifest`).
    package void bindManifest(const GameManifest manifest)
    {
        SessionConfig sc;
        sc.domains.reserve(manifest.startupDomains.length);
        foreach (ref d; manifest.startupDomains)
            sc.domains ~= cloneDomainConfig(d);
        sc.startupInstances = manifest.startupInstances.dup;
        sc.startupInterfaces = manifest.startupInterfaces.dup;
        sc.policy = cloneSessionPolicy(manifest.session);
        sc.defaultPersistenceScopes = manifest.persistence.defaultActiveScopes.dup;
        string ignored;
        cast(void) configure(sc, ignored);
    }

    /// Registers a game- or capability-defined session lifecycle handler.
    SessionStatus registerHandler(SessionLifecycleHandler handler)
    {
        if (destroyed)
            return SessionStatus.contextDestroyed;
        if (handler is null || handler.handlerIdentifier().length == 0)
            return SessionStatus.invalidArgument;
        foreach (existing; handlers)
        {
            if (existing.handlerIdentifier() == handler.handlerIdentifier())
                return SessionStatus.invalidArgument;
        }
        handlers ~= handler;
        handlers.sort!((a, b) => a.handlerPriority() < b.handlerPriority());
        return SessionStatus.success;
    }

    /// Unregisters a previously registered session lifecycle handler.
    bool unregisterHandler(string identifier)
    {
        foreach (idx, existing; handlers)
        {
            if (existing.handlerIdentifier() == identifier)
            {
                handlers = handlers[0 .. idx] ~ handlers[idx + 1 .. $];
                return true;
            }
        }
        return false;
    }

    SessionState state() const { return currentState; }
    ulong sessionGeneration() const { return generation; }
    string activeScope() const { return activeScopeId; }

    /// Whether the active gameplay session was started with `SessionStartOptions.remoteAuthority`.
    bool remoteAuthoritySession() const { return remoteSession; }
    string activeSaveIdentifier() const { return activeSaveId; }
    bool exitRequested() const { return exitRequestedFlag; }
    SessionResult lastExitResult() const { return lastExitOutcome; }
    const(SessionConfig) configuration() const { return config; }
    bool isConfigured() const { return configured; }

    /// Synchronizes session state when a host (e.g. Player) starts startup domains directly.
    void syncActiveGameplayState(string scopeIdentifier = "", string saveIdentifier = "")
    {
        if (destroyed)
            return;
        if (currentState == SessionState.inactive || currentState == SessionState.mainMenu)
        {
            bool anyGameplayRunning = false;
            bool anyMenuRunning = false;
            foreach (id; effectiveGameplayDomains())
            {
                Domain dom;
                if (engine !is null && engine.domains().lookup(id, dom) &&
                    (dom.state() == DomainLifecycleState.running ||
                     dom.state() == DomainLifecycleState.paused))
                {
                    anyGameplayRunning = true;
                    break;
                }
            }
            foreach (id; effectiveMenuDomains())
            {
                Domain dom;
                if (engine !is null && engine.domains().lookup(id, dom) &&
                    dom.state() == DomainLifecycleState.running)
                {
                    anyMenuRunning = true;
                    break;
                }
            }
            if (anyGameplayRunning)
            {
                currentState = SessionState.active;
                if (generation == 0)
                    generation = 1;
                activeScopeId = scopeIdentifier.length != 0 ? scopeIdentifier : resolveDefaultSaveScope();
                activeSaveId = saveIdentifier;
            }
            else if (anyMenuRunning)
            {
                currentState = SessionState.mainMenu;
            }
        }
    }

    /// Returns a snapshot describing the current session state, authority, and domain layout.
    SessionInfo info()
    {
        SessionInfo result;
        result.state = currentState;
        result.sessionGeneration = generation;
        result.activeScope = activeScopeId;
        result.activeSaveIdentifier = activeSaveId;
        result.hasActiveGameplay = (currentState == SessionState.active ||
            currentState == SessionState.paused);
        result.localAuthority = hasAuthority();
        result.exitRequested = exitRequestedFlag;
        result.menuDomains = effectiveMenuDomains();
        result.gameplayDomains = effectiveGameplayDomains();
        return result;
    }

    /// Returns true if the current execution context holds authoritative session control
    /// (server environment or single-player local authority).
    bool hasAuthority()
    {
        if (engine is null || engine.isDestroyed())
            return false;
        return engine.persistence().hasLocalAuthority();
    }

    /// Returns true when authorized scripts are permitted to invoke session operations.
    bool scriptSessionControlAllowed() const
    {
        return !configured || config.policy.allowScriptSessionControl;
    }

    /// Returns the effective menu domain identifiers.
    string[] effectiveMenuDomains() const
    {
        return config.policy.menuDomains.dup;
    }

    /// Returns the effective gameplay domain identifiers (explicit list, or all non-menu configured domains).
    string[] effectiveGameplayDomains() const
    {
        if (config.policy.gameplayDomains.length != 0)
            return config.policy.gameplayDomains.dup;
        string[] inferred;
        foreach (ref dom; config.domains)
        {
            if (!config.policy.menuDomains.canFind(dom.identifier))
                inferred ~= dom.identifier;
        }
        return inferred;
    }

    /// Selects whether later new-game and load operations create a gameplay domain. Every gameplay
    /// domain starts enabled. A disabled domain still exists when a loaded save contains it. Live
    /// domains are not changed, and a session joined under remote authority creates every domain.
    SessionStatus setGameplayDomainEnabled(string identifier, bool enabled)
    {
        if (destroyed)
            return SessionStatus.contextDestroyed;
        if (!effectiveGameplayDomains().canFind(identifier))
            return SessionStatus.invalidArgument;
        if (enabled)
            disabledDomains.remove(identifier);
        else
            disabledDomains[identifier] = true;
        return SessionStatus.success;
    }

    /// Returns the gameplay domains that a new game creates.
    string[] enabledGameplayDomains() const
    {
        string[] enabled;
        foreach (id; effectiveGameplayDomains())
        {
            if ((id in disabledDomains) is null)
                enabled ~= id;
        }
        return enabled;
    }

    /// Returns the applicable persistence scopes for gameplay session saves and Continue discovery.
    string[] effectiveSessionScopes()
    {
        if (config.policy.sessionPersistenceScopes.length != 0)
            return config.policy.sessionPersistenceScopes.dup;
        if (config.policy.defaultSaveScope.length != 0)
            return [config.policy.defaultSaveScope];
        if (config.defaultPersistenceScopes.length != 0)
            return config.defaultPersistenceScopes.dup;
        if (engine !is null && !engine.isDestroyed())
            return engine.persistence().activeScopes();
        return null;
    }

    /// Resolves the default save scope identifier.
    string resolveDefaultSaveScope()
    {
        if (config.policy.defaultSaveScope.length != 0)
            return config.policy.defaultSaveScope;
        if (activeScopeId.length != 0)
            return activeScopeId;
        string[] scopes = effectiveSessionScopes();
        return scopes.length != 0 ? scopes[0] : null;
    }

    /// Enters or activates the main menu without starting gameplay domains.
    SessionResult enterMainMenu(string transitionTag = "")
    {
        SessionResult res;
        res.transition = SessionTransitionKind.enterMainMenu;
        if (!checkReady(res))
            return res;

        string[] menus = effectiveMenuDomains();
        if (menus.length == 0)
        {
            res.status = SessionStatus.notConfigured;
            res.state = currentState;
            res.error = "No menu domains are configured for this game";
            return res;
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        auto ctx = makeTransitionContext(SessionTransitionKind.enterMainMenu, prev,
            SessionState.mainMenu, "", "", transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        string domErr;
        if (!ensureMenuDomainsStarted(domErr))
        {
            res.status = SessionStatus.domainError;
            res.state = currentState;
            res.error = domErr;
            return finishResult(res, prev);
        }

        currentState = SessionState.mainMenu;
        ctx.targetState = currentState;
        if (!runAfterHandlers(ctx, res))
            return finishResult(res, prev);

        res.status = SessionStatus.success;
        res.state = currentState;
        return finishResult(res, prev);
    }

    /// Starts a fresh gameplay session. If a gameplay session is already active or paused,
    /// cleanly tears it down first while preserving menu domains, application resources, and
    /// user preferences (supporting repeated new-game operations safely).
    SessionResult startNewGame(SessionStartOptions opts = SessionStartOptions.init)
    {
        return startNewGame(opts, 0);
    }

    package SessionResult startNewGameFromScript(ulong scriptDomain)
    {
        return startNewGame(SessionStartOptions.init, scriptDomain);
    }

    package SessionResult completeScriptRestart()
    {
        auto source = scriptRestartDomain;
        scriptRestartDomain = null;
        if (source is null || exitRequestedFlag ||
            (source.state() != DomainLifecycleState.running && source.state() != DomainLifecycleState.paused))
        {
            return SessionResult.init;
        }
        return startNewGame();
    }

    private SessionResult startNewGame(SessionStartOptions opts, ulong scriptDomain)
    {
        SessionResult res;
        res.transition = SessionTransitionKind.startNewGame;
        if (!checkReady(res))
            return res;

        if (!hasAuthority() && !opts.clientPresentationOnly && !opts.remoteAuthority)
        {
            res.status = SessionStatus.authorityViolation;
            res.state = currentState;
            res.error = "Non-authoritative client cannot start an authoritative gameplay session";
            return finishResult(res, currentState);
        }

        string[] gameplayIds = effectiveGameplayDomains();
        if (gameplayIds.length == 0)
        {
            res.status = SessionStatus.notConfigured;
            res.state = currentState;
            res.error = "No gameplay domains are configured for starting a new game";
            return finishResult(res, currentState);
        }
        string[] newGameIds = opts.remoteAuthority ? gameplayIds : enabledGameplayDomains();
        if (newGameIds.length == 0)
        {
            res.status = SessionStatus.notConfigured;
            res.state = currentState;
            res.error = "Every gameplay domain is disabled for starting a new game";
            return finishResult(res, currentState);
        }

        if (scriptDomain != 0)
        {
            foreach (id; gameplayIds)
            {
                Domain source;
                if (engine.domains().lookup(id, source) && source.id() == scriptDomain)
                {
                    scriptRestartDomain = source;
                    res.state = currentState;
                    res.sessionGeneration = generation;
                    return res;
                }
            }
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        string scopeId = opts.scopeIdentifier.length != 0
            ? opts.scopeIdentifier : resolveDefaultSaveScope();
        auto ctx = makeTransitionContext(SessionTransitionKind.startNewGame, prev,
            SessionState.active, scopeId, "", opts.transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        currentState = SessionState.starting;

        // Cleanly tear down any existing gameplay session (supports repeated new-game operations).
        string teardownErr;
        SessionStatus tdStatus = teardownGameplaySession(ctx, teardownErr, res.persistenceStatus);
        if (tdStatus != SessionStatus.success)
        {
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.status = tdStatus;
            res.state = currentState;
            res.error = teardownErr;
            return finishResult(res, prev);
        }

        // Clear restored-domain markers so startup prefabs instantiate cleanly for the new session.
        foreach (domId; gameplayIds)
        {
            engine.persistence().clearDomainMetadata(domId);
        }

        string[] createdIds;
        string createErr;
        SessionStatus createSt = createAndPopulateGameplayDomains(newGameIds, createdIds, createErr,
            opts.remoteAuthority);
        if (createSt != SessionStatus.success)
        {
            rollbackDomains(createdIds);
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.status = createSt;
            res.state = currentState;
            res.error = createErr;
            return finishResult(res, prev);
        }

        // Bind instance key if explicitly requested.
        if (scopeId.length != 0 && opts.instanceKey.length != 0)
        {
            cast(void) engine.persistence().activateScope(scopeId, opts.instanceKey);
        }

        ctx.sessionGeneration = generation + 1;
        if (!runInitializeHandlers(ctx, res))
        {
            rollbackDomains(createdIds);
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.state = currentState;
            return finishResult(res, prev);
        }

        string startErr;
        if (!startDomains(newGameIds, startErr))
        {
            rollbackDomains(createdIds);
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.status = SessionStatus.domainError;
            res.state = currentState;
            res.error = startErr;
            return finishResult(res, prev);
        }

        ++generation;
        activeScopeId = scopeId;
        activeSaveId = null;
        remoteSession = opts.remoteAuthority;
        currentState = SessionState.active;
        ctx.sessionGeneration = generation;
        ctx.targetState = currentState;

        if (!runAfterHandlers(ctx, res))
        {
            res.state = currentState;
            return finishResult(res, prev);
        }

        res.status = SessionStatus.success;
        res.state = currentState;
        res.sessionGeneration = generation;
        res.scopeIdentifier = activeScopeId;
        res.saveIdentifier = null;
        return finishResult(res, prev);
    }

    /// Lists complete saved games for a scope (or the default session scope), ordered newest-first.
    SessionStatus listSavedGames(string scopeIdentifier, out PersistenceRecordMetadata[] saves,
        out string error, string instanceKey = "", string categoryFilter = "")
    {
        saves = null;
        error = null;
        if (destroyed || engine is null || engine.isDestroyed())
        {
            error = "Engine context is destroyed";
            return SessionStatus.contextDestroyed;
        }
        string targetScope = scopeIdentifier.length != 0 ? scopeIdentifier : resolveDefaultSaveScope();
        if (targetScope.length == 0)
        {
            error = "No persistence scope configured for listing saved games";
            return SessionStatus.notConfigured;
        }

        PersistenceRecordMetadata[] raw;
        PersistenceStatus st = engine.persistence().listSaves(targetScope, raw, error,
            instanceKey, categoryFilter);
        if (st != PersistenceStatus.success)
        {
            return st == PersistenceStatus.authorityViolation || st == PersistenceStatus.unauthorized
                ? SessionStatus.authorityViolation : SessionStatus.persistenceError;
        }
        foreach (ref meta; raw)
        {
            if (meta.complete)
                saves ~= meta;
        }
        saves.sort!((ref a, ref b) => isSaveNewer(a, b));
        return SessionStatus.success;
    }

    /// Finds the most recent complete applicable saved game across `scopeIdentifier` or all
    /// configured session persistence scopes.
    SessionStatus findLatestSavedGame(out PersistenceRecordMetadata latest, out string error,
        string scopeIdentifier = "", string instanceKey = "", string categoryFilter = "")
    {
        latest = PersistenceRecordMetadata.init;
        error = null;
        if (destroyed || engine is null || engine.isDestroyed())
        {
            error = "Engine context is destroyed";
            return SessionStatus.contextDestroyed;
        }

        string[] scopesToSearch = scopeIdentifier.length != 0
            ? [scopeIdentifier] : effectiveSessionScopes();
        if (scopesToSearch.length == 0)
        {
            error = "No session persistence scopes are configured";
            return SessionStatus.notConfigured;
        }

        bool foundAny = false;
        string lastErr;
        foreach (scId; scopesToSearch)
        {
            PersistenceRecordMetadata[] candidates;
            string listErr;
            PersistenceStatus st = engine.persistence().listSaves(scId, candidates, listErr,
                instanceKey, categoryFilter);
            if (st != PersistenceStatus.success)
            {
                lastErr = listErr;
                continue;
            }
            foreach (ref meta; candidates)
            {
                if (!meta.complete)
                    continue;
                if (categoryFilter.length == 0 && config.policy.continueCategories.length != 0 &&
                    !config.policy.continueCategories.canFind(meta.category))
                {
                    continue;
                }
                if (!foundAny || isSaveNewer(meta, latest))
                {
                    latest = meta;
                    foundAny = true;
                }
            }
        }
        if (!foundAny)
        {
            error = lastErr.length != 0 ? lastErr : "No applicable saved game found";
            return SessionStatus.noSavedGame;
        }
        return SessionStatus.success;
    }

    /// Continues the most recent applicable complete saved game.
    SessionResult continueLatestGame(SessionLoadOptions opts = SessionLoadOptions.init)
    {
        SessionResult res;
        res.transition = SessionTransitionKind.continueGame;
        if (!checkReady(res))
            return res;

        if (!hasAuthority())
        {
            res.status = SessionStatus.authorityViolation;
            res.state = currentState;
            res.error = "Non-authoritative client cannot continue an authoritative saved game";
            return finishResult(res, currentState);
        }

        PersistenceRecordMetadata latest;
        string findErr;
        SessionStatus findSt = findLatestSavedGame(latest, findErr, opts.scopeIdentifier,
            opts.instanceKey, opts.categoryFilter);
        if (findSt != SessionStatus.success)
        {
            res.status = findSt;
            res.state = currentState;
            res.error = findErr;
            return finishResult(res, currentState);
        }

        SessionLoadOptions resolvedOpts = opts;
        resolvedOpts.scopeIdentifier = latest.scopeIdentifier;
        if (resolvedOpts.instanceKey.length == 0)
            resolvedOpts.instanceKey = latest.instanceKey;
        return loadGameInternal(latest.saveIdentifier, resolvedOpts, SessionTransitionKind.continueGame);
    }

    /// Saves the active (or paused) gameplay session to the target scope and verifies the write/commit.
    SessionResult saveGame(string saveIdentifier, SessionSaveOptions opts = SessionSaveOptions.init)
    {
        SessionResult res;
        res.transition = SessionTransitionKind.saveGame;
        if (!checkReady(res))
            return res;
        inTransition = true;
        scope (exit) inTransition = false;
        return saveGameInternal(saveIdentifier, opts);
    }

    private SessionResult saveGameInternal(string saveIdentifier, SessionSaveOptions opts)
    {
        SessionResult res;
        res.transition = SessionTransitionKind.saveGame;
        if (destroyed || engine is null || engine.isDestroyed())
        {
            res.status = SessionStatus.contextDestroyed;
            res.state = currentState;
            res.error = "Engine context is destroyed";
            return res;
        }

        if (!opts.allowOutsideGameplay &&
            currentState != SessionState.active && currentState != SessionState.paused)
        {
            res.status = SessionStatus.invalidState;
            res.state = currentState;
            res.error = "Cannot save game when no gameplay session is active";
            return finishResult(res, currentState);
        }

        string effectiveSaveId = saveIdentifier.length != 0 ? saveIdentifier : activeSaveId;
        if (effectiveSaveId.length == 0)
        {
            res.status = SessionStatus.invalidArgument;
            res.state = currentState;
            res.error = "A non-empty save identifier is required";
            return finishResult(res, currentState);
        }

        string scopeId = opts.scopeIdentifier.length != 0
            ? opts.scopeIdentifier : resolveDefaultSaveScope();
        if (scopeId.length == 0)
        {
            res.status = SessionStatus.notConfigured;
            res.state = currentState;
            res.error = "No persistence scope configured for saving games";
            return finishResult(res, currentState);
        }

        PersistenceScopeDefinition scopeDef;
        if (engine.persistence().lookupScope(scopeId, scopeDef))
        {
            if (!hasAuthority() &&
                (scopeDef.authority == PersistenceAuthority.authoritativeServer ||
                 (scopeDef.authority == PersistenceAuthority.sharedLocal && !scopeDef.allowClientWrite)))
            {
                res.status = SessionStatus.authorityViolation;
                res.state = currentState;
                res.scopeIdentifier = scopeId;
                res.saveIdentifier = effectiveSaveId;
                res.persistenceStatus = PersistenceStatus.authorityViolation;
                res.error = "Non-authoritative client cannot save authoritative scope '" ~ scopeId ~ "'";
                return finishResult(res, currentState);
            }
        }

        SessionState prev = currentState;
        auto ctx = makeTransitionContext(SessionTransitionKind.saveGame, prev, prev,
            scopeId, effectiveSaveId, opts.transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        // Complete any prior outstanding async persistence operations before committing this save.
        string asyncErr;
        PersistenceStatus asyncSt = engine.persistence().waitPendingAsyncChecked(asyncErr);
        if (asyncSt != PersistenceStatus.success)
        {
            res.status = SessionStatus.persistenceError;
            res.state = currentState;
            res.scopeIdentifier = scopeId;
            res.saveIdentifier = effectiveSaveId;
            res.persistenceStatus = asyncSt;
            res.error = asyncErr;
            return finishResult(res, prev);
        }

        string cat = opts.category.length != 0 ? opts.category : "save";
        PersistenceResult pRes = engine.persistence().saveScope(scopeId, effectiveSaveId,
            cat, opts.instanceKey, opts.displayName, opts.policyIdentifier);
        res.scopeIdentifier = scopeId;
        res.saveIdentifier = effectiveSaveId;
        res.persistenceStatus = pRes.status;
        if (!pRes.ok())
        {
            res.status = (pRes.status == PersistenceStatus.authorityViolation ||
                pRes.status == PersistenceStatus.unauthorized)
                ? SessionStatus.authorityViolation
                : SessionStatus.persistenceError;
            res.state = currentState;
            res.error = pRes.error.length != 0 ? pRes.error : pRes.status.to!string;
            return finishResult(res, prev);
        }

        activeScopeId = scopeId;
        activeSaveId = effectiveSaveId;

        if (!runAfterHandlers(ctx, res))
        {
            res.state = currentState;
            return finishResult(res, prev);
        }

        res.status = SessionStatus.success;
        res.state = currentState;
        res.sessionGeneration = generation;
        return finishResult(res, prev);
    }

    /// Loads a specific saved game, cleanly replacing any active gameplay session while
    /// preserving menu domains, application resources, and user preferences.
    SessionResult loadGame(string saveIdentifier, SessionLoadOptions opts = SessionLoadOptions.init)
    {
        return loadGameInternal(saveIdentifier, opts, SessionTransitionKind.loadGame);
    }

    private SessionResult loadGameInternal(string saveIdentifier, SessionLoadOptions opts,
        SessionTransitionKind kind)
    {
        SessionResult res;
        res.transition = kind;
        res.saveIdentifier = saveIdentifier;
        if (!checkReady(res))
            return res;

        if (!hasAuthority())
        {
            res.status = SessionStatus.authorityViolation;
            res.state = currentState;
            res.error = "Non-authoritative client cannot load an authoritative saved game";
            return finishResult(res, currentState);
        }
        if (saveIdentifier.length == 0)
        {
            res.status = SessionStatus.invalidArgument;
            res.state = currentState;
            res.error = "A non-empty save identifier is required";
            return finishResult(res, currentState);
        }

        string scopeId = opts.scopeIdentifier.length != 0
            ? opts.scopeIdentifier : resolveDefaultSaveScope();
        if (scopeId.length == 0)
        {
            res.status = SessionStatus.notConfigured;
            res.state = currentState;
            res.error = "No persistence scope configured for loading saved games";
            return finishResult(res, currentState);
        }
        res.scopeIdentifier = scopeId;

        // Pre-flight inspection before tearing down the currently running gameplay session.
        PersistenceRecordMetadata meta;
        string inspectErr;
        PersistenceStatus inspectSt = engine.persistence().inspectSave(
            scopeId, saveIdentifier, meta, inspectErr, opts.instanceKey);
        if (inspectSt != PersistenceStatus.success)
        {
            res.status = inspectSt == PersistenceStatus.notFound
                ? SessionStatus.noSavedGame : SessionStatus.persistenceError;
            res.state = currentState;
            res.persistenceStatus = inspectSt;
            res.error = inspectErr.length != 0 ? inspectErr : inspectSt.to!string;
            return finishResult(res, currentState);
        }
        if (!meta.complete)
        {
            res.status = SessionStatus.persistenceError;
            res.state = currentState;
            res.persistenceStatus = PersistenceStatus.corruptedData;
            res.error = "Saved game '" ~ saveIdentifier ~ "' is incomplete";
            return finishResult(res, currentState);
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        auto ctx = makeTransitionContext(kind, prev, SessionState.active,
            scopeId, saveIdentifier, opts.transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        currentState = SessionState.transitioning;

        string teardownErr;
        SessionStatus tdSt = teardownGameplaySession(ctx, teardownErr, res.persistenceStatus);
        if (tdSt != SessionStatus.success)
        {
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.status = tdSt;
            res.state = currentState;
            res.error = teardownErr;
            return finishResult(res, prev);
        }

        // Restore persisted scope state (domains, entities, components, relationships, systems,
        // capabilities, and game data) through Core's existing PersistenceManager.
        PersistenceResult restoreRes = engine.persistence().restoreScope(
            scopeId, saveIdentifier, opts.instanceKey, opts.policyIdentifier);
        res.persistenceStatus = restoreRes.status;
        if (!restoreRes.ok())
        {
            cleanupAnyGameplayDomains();
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.status = (restoreRes.status == PersistenceStatus.authorityViolation ||
                restoreRes.status == PersistenceStatus.unauthorized)
                ? SessionStatus.authorityViolation
                : SessionStatus.persistenceError;
            res.state = currentState;
            res.error = restoreRes.error.length != 0 ? restoreRes.error : restoreRes.status.to!string;
            return finishResult(res, prev);
        }

        // Create any enabled gameplay domains not restored by persistence (without duplicating
        // startup prefabs in restored domains).
        string[] gameplayIds = effectiveGameplayDomains();
        string[] newlyCreated;
        foreach (domId; enabledGameplayDomains())
        {
            Domain existing;
            if (!engine.domains().lookup(domId, existing))
            {
                string[] single = [domId];
                string[] createdNow;
                string createErr;
                SessionStatus createSt = createAndPopulateGameplayDomains(single, createdNow, createErr);
                if (createSt != SessionStatus.success)
                {
                    cleanupAnyGameplayDomains();
                    currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
                    res.status = createSt;
                    res.state = currentState;
                    res.error = createErr;
                    return finishResult(res, prev);
                }
                newlyCreated ~= createdNow;
            }
        }

        // Ensure gameplay domains are started/running unless preservePausedState keeps a paused domain paused.
        bool anyPresent = false;
        bool allPaused = true;
        foreach (domId; gameplayIds)
        {
            Domain dom;
            if (!engine.domains().lookup(domId, dom))
                continue;
            anyPresent = true;
            if (dom.state() == DomainLifecycleState.created || dom.state() == DomainLifecycleState.stopped)
            {
                DomainStatus st = dom.start();
                if (st != DomainStatus.success)
                {
                    cleanupAnyGameplayDomains();
                    currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
                    res.status = SessionStatus.domainError;
                    res.state = currentState;
                    res.error = "Failed to start restored gameplay domain '" ~ domId ~ "': " ~ st.to!string;
                    return finishResult(res, prev);
                }
            }
            else if (dom.state() == DomainLifecycleState.paused && !opts.preservePausedState)
            {
                DomainStatus st = dom.resume();
                if (st != DomainStatus.success)
                {
                    cleanupAnyGameplayDomains();
                    currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
                    res.status = SessionStatus.domainError;
                    res.state = currentState;
                    res.error = "Failed to resume restored gameplay domain '" ~ domId ~ "': " ~ st.to!string;
                    return finishResult(res, prev);
                }
            }
            if (dom.state() != DomainLifecycleState.paused)
                allPaused = false;
        }

        ctx.sessionGeneration = generation + 1;
        ctx.targetState = (opts.preservePausedState && anyPresent && allPaused)
            ? SessionState.paused : SessionState.active;
        if (!runRestoreHandlers(ctx, res))
        {
            cleanupAnyGameplayDomains();
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.state = currentState;
            return finishResult(res, prev);
        }

        ++generation;
        activeScopeId = scopeId;
        activeSaveId = saveIdentifier;
        currentState = ctx.targetState;
        ctx.sessionGeneration = generation;

        if (!runAfterHandlers(ctx, res))
        {
            res.state = currentState;
            return finishResult(res, prev);
        }

        res.status = SessionStatus.success;
        res.state = currentState;
        res.sessionGeneration = generation;
        return finishResult(res, prev);
    }

    /// Pauses active gameplay domains while keeping menu domains running for pause menu UI/input.
    SessionResult pauseGameplay(string transitionTag = "")
    {
        SessionResult res;
        res.transition = SessionTransitionKind.pauseGameplay;
        if (!checkReady(res))
            return res;

        if (!hasAuthority() && !remoteSession)
        {
            res.status = SessionStatus.authorityViolation;
            res.state = currentState;
            res.error = "Non-authoritative client cannot pause authoritative gameplay";
            return finishResult(res, currentState);
        }
        if (currentState != SessionState.active)
        {
            res.status = SessionStatus.invalidState;
            res.state = currentState;
            res.error = "Gameplay is not active and cannot be paused";
            return finishResult(res, currentState);
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        auto ctx = makeTransitionContext(SessionTransitionKind.pauseGameplay, prev,
            SessionState.paused, activeScopeId, activeSaveId, transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        Domain[] pausedNow;
        foreach (domId; effectiveGameplayDomains())
        {
            Domain dom;
            if (engine.domains().lookup(domId, dom) && dom.state() == DomainLifecycleState.running &&
                dom.authority() != DomainAuthority.replica)
            {
                DomainStatus st = dom.pause();
                if (st != DomainStatus.success)
                {
                    foreach_reverse (p; pausedNow)
                        cast(void) p.resume();
                    res.status = SessionStatus.domainError;
                    res.state = currentState;
                    res.error = "Failed to pause gameplay domain '" ~ domId ~ "': " ~ st.to!string;
                    return finishResult(res, prev);
                }
                pausedNow ~= dom;
            }
        }

        if (config.policy.autoSaveOnPause && !remoteSession)
        {
            PersistenceResult pauseSave = engine.persistence().executeTrigger(
                PersistenceTriggerKind.lifecyclePause);
            if (!pauseSave.ok())
            {
                foreach_reverse (p; pausedNow)
                    cast(void) p.resume();
                res.status = SessionStatus.persistenceError;
                res.state = currentState;
                res.persistenceStatus = pauseSave.status;
                res.error = pauseSave.error;
                return finishResult(res, prev);
            }
        }

        currentState = SessionState.paused;
        if (!runPauseHandlers(true, ctx, res))
        {
            foreach_reverse (p; pausedNow)
                cast(void) p.resume();
            currentState = SessionState.active;
            res.state = currentState;
            return finishResult(res, prev);
        }

        res.status = SessionStatus.success;
        res.state = currentState;
        res.sessionGeneration = generation;
        res.scopeIdentifier = activeScopeId;
        res.saveIdentifier = activeSaveId;
        return finishResult(res, prev);
    }

    /// Resumes paused gameplay domains.
    SessionResult resumeGameplay(string transitionTag = "")
    {
        SessionResult res;
        res.transition = SessionTransitionKind.resumeGameplay;
        if (!checkReady(res))
            return res;

        if (!hasAuthority() && !remoteSession)
        {
            res.status = SessionStatus.authorityViolation;
            res.state = currentState;
            res.error = "Non-authoritative client cannot resume authoritative gameplay";
            return finishResult(res, currentState);
        }
        if (currentState != SessionState.paused)
        {
            res.status = SessionStatus.invalidState;
            res.state = currentState;
            res.error = "Gameplay is not paused and cannot be resumed";
            return finishResult(res, currentState);
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        auto ctx = makeTransitionContext(SessionTransitionKind.resumeGameplay, prev,
            SessionState.active, activeScopeId, activeSaveId, transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        Domain[] resumedNow;
        foreach (domId; effectiveGameplayDomains())
        {
            Domain dom;
            if (engine.domains().lookup(domId, dom) && dom.state() == DomainLifecycleState.paused)
            {
                DomainStatus st = dom.resume();
                if (st != DomainStatus.success)
                {
                    foreach_reverse (r; resumedNow)
                        cast(void) r.pause();
                    res.status = SessionStatus.domainError;
                    res.state = currentState;
                    res.error = "Failed to resume gameplay domain '" ~ domId ~ "': " ~ st.to!string;
                    return finishResult(res, prev);
                }
                resumedNow ~= dom;
            }
        }

        currentState = SessionState.active;
        if (!runPauseHandlers(false, ctx, res))
        {
            foreach_reverse (r; resumedNow)
                cast(void) r.pause();
            currentState = SessionState.paused;
            res.state = currentState;
            return finishResult(res, prev);
        }

        res.status = SessionStatus.success;
        res.state = currentState;
        res.sessionGeneration = generation;
        res.scopeIdentifier = activeScopeId;
        res.saveIdentifier = activeSaveId;
        return finishResult(res, prev);
    }

    /// Ends the current gameplay session cleanly, completing pending persistence operations,
    /// releasing session-owned domains and resources, and preserving application resources,
    /// menu domains, and user preferences.
    SessionResult endSession(SessionEndOptions opts = SessionEndOptions.init)
    {
        return endSessionInternal(opts, SessionTransitionKind.endSession, false);
    }

    /// Ends any active gameplay session and transitions cleanly to the main menu domains
    /// without restarting the executable.
    SessionResult returnToMainMenu(SessionEndOptions opts = SessionEndOptions.init)
    {
        return endSessionInternal(opts, SessionTransitionKind.returnToMainMenu, true);
    }

    private SessionResult endSessionInternal(SessionEndOptions opts, SessionTransitionKind kind,
        bool activateMainMenu)
    {
        SessionResult res;
        res.transition = kind;
        if (!checkReady(res))
            return res;

        bool hasGameplay = (currentState == SessionState.active || currentState == SessionState.paused);
        if (!hasGameplay && !activateMainMenu)
        {
            res.status = SessionStatus.invalidState;
            res.state = currentState;
            res.error = "No active gameplay session to end";
            return finishResult(res, currentState);
        }
        if (activateMainMenu && effectiveMenuDomains().length == 0)
        {
            res.status = SessionStatus.notConfigured;
            res.state = currentState;
            res.error = "No menu domains are configured for returning to the main menu";
            return finishResult(res, currentState);
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        bool shouldSave = hasGameplay && !remoteSession &&
            (opts.saveBeforeEnd || config.policy.autoSaveOnSessionEnd);
        if (shouldSave)
        {
            SessionSaveOptions saveOpts;
            saveOpts.scopeIdentifier = opts.scopeIdentifier.length != 0
                ? opts.scopeIdentifier : activeScopeId;
            saveOpts.category = opts.category.length != 0 ? opts.category : "autosave";
            saveOpts.displayName = opts.displayName;
            saveOpts.transitionTag = opts.transitionTag;
            string saveId = opts.saveIdentifier.length != 0
                ? opts.saveIdentifier
                : (activeSaveId.length != 0 ? activeSaveId : "session-end");
            SessionResult saveRes = saveGameInternal(saveId, saveOpts);
            if (!saveRes.ok() && !opts.forceOnSaveFailure)
            {
                res = saveRes;
                res.transition = kind;
                res.state = currentState;
                return finishResult(res, prev);
            }
        }

        SessionState targetState = activateMainMenu || hasRunningMenuDomains()
            ? SessionState.mainMenu : SessionState.inactive;
        auto ctx = makeTransitionContext(kind, prev, targetState, activeScopeId, activeSaveId,
            opts.transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        currentState = SessionState.ending;

        string teardownErr;
        SessionStatus tdSt = teardownGameplaySession(ctx, teardownErr, res.persistenceStatus);
        if (tdSt != SessionStatus.success)
        {
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
            res.status = tdSt;
            res.state = currentState;
            res.error = teardownErr;
            return finishResult(res, prev);
        }

        activeSaveId = null;

        if (activateMainMenu)
        {
            string menuErr;
            if (!ensureMenuDomainsStarted(menuErr))
            {
                currentState = SessionState.inactive;
                res.status = SessionStatus.domainError;
                res.state = currentState;
                res.error = menuErr;
                return finishResult(res, prev);
            }
            currentState = SessionState.mainMenu;
        }
        else
        {
            currentState = hasRunningMenuDomains() ? SessionState.mainMenu : SessionState.inactive;
        }

        ctx.targetState = currentState;
        if (!runAfterHandlers(ctx, res))
        {
            res.state = currentState;
            return finishResult(res, prev);
        }

        res.status = SessionStatus.success;
        res.state = currentState;
        res.sessionGeneration = generation;
        return finishResult(res, prev);
    }

    /// Cleanly exits the application: saves if requested, completes outstanding persistence
    /// operations, executes lifecycleShutdown triggers, tears down gameplay and menu domains,
    /// closes owned persistence stores with checked-close verification, and requests Sulfur
    /// Runtime stop.
    SessionResult requestExit(SessionExitOptions opts = SessionExitOptions.init)
    {
        SessionResult res;
        res.transition = SessionTransitionKind.exitApplication;
        if (destroyed || engine is null || engine.isDestroyed())
        {
            res.status = SessionStatus.contextDestroyed;
            res.state = currentState;
            res.error = "Engine context is destroyed";
            return res;
        }
        if (exitRequestedFlag)
        {
            return lastExitOutcome;
        }
        if (inTransition)
        {
            res.status = SessionStatus.transitionInProgress;
            res.state = currentState;
            res.error = "Another session transition is already in progress";
            return res;
        }

        inTransition = true;
        scope (exit) inTransition = false;

        SessionState prev = currentState;
        bool hasGameplay = (currentState == SessionState.active || currentState == SessionState.paused);
        if (hasGameplay && opts.saveBeforeExit && !remoteSession)
        {
            SessionSaveOptions saveOpts;
            saveOpts.scopeIdentifier = opts.scopeIdentifier.length != 0
                ? opts.scopeIdentifier : activeScopeId;
            saveOpts.category = opts.category.length != 0 ? opts.category : "autosave";
            saveOpts.displayName = opts.displayName;
            saveOpts.transitionTag = opts.transitionTag;
            string saveId = opts.saveIdentifier.length != 0
                ? opts.saveIdentifier
                : (activeSaveId.length != 0 ? activeSaveId : "exit");
            SessionResult saveRes = saveGameInternal(saveId, saveOpts);
            if (!saveRes.ok() && !opts.forceOnSaveFailure)
            {
                res = saveRes;
                res.transition = SessionTransitionKind.exitApplication;
                res.state = currentState;
                return finishResult(res, prev);
            }
        }

        auto ctx = makeTransitionContext(SessionTransitionKind.exitApplication, prev,
            SessionState.exiting, activeScopeId, activeSaveId, opts.transitionTag);
        if (!runBeforeHandlers(ctx, res))
            return finishResult(res, prev);

        SessionStatus firstErrorStatus = SessionStatus.success;
        PersistenceStatus firstPersistenceStatus = PersistenceStatus.success;
        string firstError;

        // Run lifecycleShutdown trigger before tearing down live domains so shutdown saves capture state.
        PersistenceResult shutdownSave = engine.persistence().executeTrigger(
            PersistenceTriggerKind.lifecycleShutdown);
        if (!shutdownSave.ok())
        {
            firstErrorStatus = SessionStatus.persistenceError;
            firstPersistenceStatus = shutdownSave.status;
            firstError = shutdownSave.error.length != 0
                ? shutdownSave.error : shutdownSave.status.to!string;
        }

        // Complete all outstanding async persistence writes and check for failures.
        string asyncErr;
        PersistenceStatus asyncSt = engine.persistence().waitPendingAsyncChecked(asyncErr);
        if (asyncSt != PersistenceStatus.success && firstErrorStatus == SessionStatus.success)
        {
            firstErrorStatus = SessionStatus.persistenceError;
            firstPersistenceStatus = asyncSt;
            firstError = asyncErr;
        }

        // Tear down active gameplay domains and stop menu domains.
        if (hasGameplay)
        {
            string tdErr;
            PersistenceStatus tdPSt;
            SessionStatus tdSt = teardownGameplaySession(ctx, tdErr, tdPSt);
            if (tdSt != SessionStatus.success && firstErrorStatus == SessionStatus.success)
            {
                firstErrorStatus = tdSt;
                firstPersistenceStatus = tdPSt;
                firstError = tdErr;
            }
        }
        foreach_reverse (menuId; effectiveMenuDomains())
        {
            Domain dom;
            if (engine.domains().lookup(menuId, dom) &&
                (dom.state() == DomainLifecycleState.running ||
                 dom.state() == DomainLifecycleState.paused))
            {
                cast(void) dom.stop();
            }
        }

        // Close manager-owned persistence stores with checked-close error propagation.
        if (opts.closePersistenceStores)
        {
            string closeErr;
            PersistenceStatus closeSt = engine.persistence().closeOwnedProviders(closeErr);
            if (closeSt != PersistenceStatus.success && firstErrorStatus == SessionStatus.success)
            {
                firstErrorStatus = SessionStatus.closeError;
                firstPersistenceStatus = closeSt;
                firstError = closeErr;
            }
        }

        currentState = SessionState.exiting;
        exitRequestedFlag = true;
        activeSaveId = null;

        res.status = firstErrorStatus;
        res.state = currentState;
        res.sessionGeneration = generation;
        res.persistenceStatus = firstPersistenceStatus;
        res.error = firstError;
        lastExitOutcome = res;

        ctx.targetState = currentState;
        SessionResult ignoredAfter;
        cast(void) runAfterHandlers(ctx, ignoredAfter);

        auto emitted = finishResult(res, prev);
        cast(void) engine.requestStop();
        return emitted;
    }

    package void destroy()
    {
        destroyed = true;
        scriptRestartDomain = null;
        handlers = null;
        currentState = SessionState.inactive;
    }

    // --- Internal helpers ---

    private bool checkReady(ref SessionResult res)
    {
        if (destroyed || engine is null || engine.isDestroyed())
        {
            res.status = SessionStatus.contextDestroyed;
            res.state = currentState;
            res.error = "Engine context is destroyed";
            return false;
        }
        if (inTransition)
        {
            res.status = SessionStatus.transitionInProgress;
            res.state = currentState;
            res.error = "Another session transition is already in progress";
            return false;
        }
        return true;
    }

    private SessionTransitionContext makeTransitionContext(SessionTransitionKind kind,
        SessionState prev, SessionState target, string scopeId, string saveId, string tag)
    {
        SessionTransitionContext ctx;
        ctx.engine = engine;
        ctx.transition = kind;
        ctx.previousState = prev;
        ctx.targetState = target;
        ctx.sessionGeneration = generation;
        ctx.scopeIdentifier = scopeId;
        ctx.saveIdentifier = saveId;
        ctx.transitionTag = tag;
        ctx.menuDomains = effectiveMenuDomains();
        ctx.gameplayDomains = effectiveGameplayDomains();
        ctx.startupInterfaces = config.startupInterfaces;
        return ctx;
    }

    private bool runBeforeHandlers(ref SessionTransitionContext ctx, ref SessionResult res)
    {
        foreach (h; handlers)
        {
            string err;
            SessionStatus st = h.onBeforeTransition(ctx, err);
            if (st != SessionStatus.success)
            {
                res.status = st == SessionStatus.success ? SessionStatus.hookRejected : st;
                res.state = currentState;
                res.error = err.length != 0
                    ? err : "Session transition rejected by handler '" ~ h.handlerIdentifier() ~ "'";
                return false;
            }
        }
        return true;
    }

    private bool runInitializeHandlers(ref SessionTransitionContext ctx, ref SessionResult res)
    {
        foreach (h; handlers)
        {
            string err;
            SessionStatus st = h.onInitializeNewSession(ctx, err);
            if (st != SessionStatus.success)
            {
                res.status = st;
                res.state = currentState;
                res.error = err.length != 0
                    ? err : "Session initialization failed in handler '" ~ h.handlerIdentifier() ~ "'";
                return false;
            }
        }
        return true;
    }

    private bool runRestoreHandlers(ref SessionTransitionContext ctx, ref SessionResult res)
    {
        foreach (h; handlers)
        {
            string err;
            SessionStatus st = h.onRestoreSession(ctx, err);
            if (st != SessionStatus.success)
            {
                res.status = st;
                res.state = currentState;
                res.error = err.length != 0
                    ? err : "Session restoration failed in handler '" ~ h.handlerIdentifier() ~ "'";
                return false;
            }
        }
        return true;
    }

    private bool runAfterHandlers(ref SessionTransitionContext ctx, ref SessionResult res)
    {
        foreach (h; handlers)
        {
            string err;
            SessionStatus st = h.onAfterTransition(ctx, err);
            if (st != SessionStatus.success)
            {
                res.status = st;
                res.state = currentState;
                res.error = err.length != 0
                    ? err : "Post-transition handler '" ~ h.handlerIdentifier() ~ "' failed";
                return false;
            }
        }
        return true;
    }

    private bool runPauseHandlers(bool paused, ref SessionTransitionContext ctx, ref SessionResult res)
    {
        foreach (h; handlers)
        {
            string err;
            SessionStatus st = h.onPauseChanged(paused, ctx, err);
            if (st != SessionStatus.success)
            {
                res.status = st;
                res.state = currentState;
                res.error = err.length != 0
                    ? err : "Pause transition handler '" ~ h.handlerIdentifier() ~ "' failed";
                return false;
            }
        }
        return true;
    }

    private SessionStatus teardownGameplaySession(ref SessionTransitionContext ctx,
        out string error, out PersistenceStatus persistenceStatus)
    {
        error = null;
        persistenceStatus = PersistenceStatus.success;

        // 1. Complete outstanding asynchronous persistence writes before mutating/destroying domains.
        string asyncErr;
        PersistenceStatus asyncSt = engine.persistence().waitPendingAsyncChecked(asyncErr);
        if (asyncSt != PersistenceStatus.success)
        {
            persistenceStatus = asyncSt;
            error = asyncErr;
            return SessionStatus.persistenceError;
        }

        // 2. Notify game/capability cleanup handlers in reverse priority order while domains still exist.
        SessionStatus cleanupErrStatus = SessionStatus.success;
        foreach_reverse (h; handlers)
        {
            string hErr;
            SessionStatus st = h.onCleanupSession(ctx, hErr);
            if (st != SessionStatus.success && cleanupErrStatus == SessionStatus.success)
            {
                cleanupErrStatus = st;
                error = hErr.length != 0
                    ? hErr : "Session cleanup failed in handler '" ~ h.handlerIdentifier() ~ "'";
            }
        }

        // 3. Stop and destroy every gameplay domain (triggers DomainModule teardown and
        //    domainDestroyedEventType across Scene, Physics, Audio, Video, Input, UI, Cutscene,
        //    Compute, and GameplayScripting). Menu domains remain completely untouched!
        cleanupAnyGameplayDomains();
        remoteSession = false;

        // 4. Reset session-scoped in-memory game data without touching non-session scopes
        //    (e.g. user preferences or application settings).
        foreach (scopeId; effectiveSessionScopes())
        {
            engine.persistence().clearScopeGameData(scopeId);
        }

        // 5. Release unreferenced session resources from the context's Sulfur resource cache.
        if (engine.resourceCache() !is null)
        {
            cast(void) engine.resourceCache().collect();
        }

        return cleanupErrStatus;
    }

    private void cleanupAnyGameplayDomains()
    {
        string[] gameplayIds = effectiveGameplayDomains();
        foreach_reverse (domId; gameplayIds)
        {
            Domain dom;
            if (engine.domains().lookup(domId, dom))
            {
                if (dom.state() == DomainLifecycleState.running ||
                    dom.state() == DomainLifecycleState.paused)
                {
                    cast(void) dom.stop();
                }
                cast(void) engine.domains().destroy(domId);
            }
            engine.persistence().clearDomainMetadata(domId);
        }
    }

    private bool findDomainConfig(string domId, out DomainConfig found) const
    {
        foreach (ref cfg; config.domains)
        {
            if (cfg.identifier == domId)
            {
                found = cloneDomainConfig(cfg);
                return true;
            }
        }
        return false;
    }

    private SessionStatus createAndPopulateGameplayDomains(const string[] domainIds,
        out string[] createdIds, out string error, bool replicas = false)
    {
        error = null;
        foreach (domId; domainIds)
        {
            DomainConfig domCfg;
            if (!findDomainConfig(domId, domCfg))
            {
                error = "Gameplay domain '" ~ domId ~ "' has no declared DomainConfig";
                return SessionStatus.domainError;
            }
            Domain created;
            DomainStatus st = engine.domains().create(domCfg, created);
            if (st != DomainStatus.success)
            {
                error = "Failed to create gameplay domain '" ~ domId ~ "': " ~ st.to!string;
                return SessionStatus.domainError;
            }
            createdIds ~= domId;
            if (replicas)
            {
                cast(void) created.setAuthority(DomainAuthority.replica);
            }
        }
        if (replicas)
        {
            return SessionStatus.success;
        }

        foreach (inst; config.startupInstances)
        {
            if (!domainIds.canFind(inst.domainIdentifier))
                continue;
            if (engine.persistence().isDomainRestored(inst.domainIdentifier))
                continue;
            Domain target;
            if (!engine.domains().lookup(inst.domainIdentifier, target))
                continue;
            PrefabInstantiationResult prefRes;
            if (engine.prefabs().instantiate(target, inst.prefabIdentifier, prefRes) != PrefabStatus.success)
            {
                error = "Failed to instantiate prefab '" ~ inst.prefabIdentifier ~
                    "' in domain '" ~ inst.domainIdentifier ~ "': " ~ prefRes.describe();
                return SessionStatus.prefabError;
            }
        }
        return SessionStatus.success;
    }

    private bool startDomains(const string[] domainIds, out string error)
    {
        error = null;
        foreach (domId; domainIds)
        {
            Domain dom;
            if (!engine.domains().lookup(domId, dom))
            {
                error = "Domain '" ~ domId ~ "' does not exist";
                return false;
            }
            if (dom.state() == DomainLifecycleState.running)
                continue;
            DomainStatus st = dom.state() == DomainLifecycleState.paused ? dom.resume() : dom.start();
            if (st != DomainStatus.success)
            {
                error = "Failed to start domain '" ~ domId ~ "': " ~ st.to!string;
                return false;
            }
        }
        return true;
    }

    private bool ensureMenuDomainsStarted(out string error)
    {
        error = null;
        string[] menuIds = effectiveMenuDomains();
        string[] newlyCreated;
        foreach (menuId; menuIds)
        {
            Domain dom;
            if (!engine.domains().lookup(menuId, dom))
            {
                DomainConfig cfg;
                if (!findDomainConfig(menuId, cfg))
                {
                    error = "Menu domain '" ~ menuId ~ "' has no declared DomainConfig";
                    return false;
                }
                DomainStatus st = engine.domains().create(cfg, dom);
                if (st != DomainStatus.success)
                {
                    error = "Failed to create menu domain '" ~ menuId ~ "': " ~ st.to!string;
                    return false;
                }
                newlyCreated ~= menuId;
            }
        }
        foreach (inst; config.startupInstances)
        {
            if (!newlyCreated.canFind(inst.domainIdentifier))
                continue;
            Domain target;
            if (!engine.domains().lookup(inst.domainIdentifier, target))
                continue;
            PrefabInstantiationResult prefRes;
            if (engine.prefabs().instantiate(target, inst.prefabIdentifier, prefRes) != PrefabStatus.success)
            {
                rollbackDomains(newlyCreated);
                error = "Failed to instantiate menu prefab '" ~ inst.prefabIdentifier ~
                    "' in domain '" ~ inst.domainIdentifier ~ "': " ~ prefRes.describe();
                return false;
            }
        }
        return startDomains(menuIds, error);
    }

    private bool hasRunningMenuDomains()
    {
        foreach (menuId; effectiveMenuDomains())
        {
            Domain dom;
            if (engine.domains().lookup(menuId, dom) &&
                dom.state() == DomainLifecycleState.running)
            {
                return true;
            }
        }
        return false;
    }

    private void rollbackDomains(const string[] domainIds)
    {
        foreach_reverse (domId; domainIds)
        {
            Domain dom;
            if (engine.domains().lookup(domId, dom))
            {
                if (dom.state() == DomainLifecycleState.running ||
                    dom.state() == DomainLifecycleState.paused)
                {
                    cast(void) dom.stop();
                }
                cast(void) engine.domains().destroy(domId);
            }
        }
    }

    private SessionResult finishResult(SessionResult res, SessionState prev)
    {
        if (engine !is null && !engine.isDestroyed())
        {
            SessionLifecycleEvent ev;
            ev.contextIdentifier = engine.id();
            ev.transition = res.transition;
            ev.previousState = prev;
            ev.currentState = currentState;
            ev.status = res.status;
            ev.sessionGeneration = generation;
            copyFixedCString(ev.scopeIdentifier, res.scopeIdentifier);
            copyFixedCString(ev.saveIdentifier, res.saveIdentifier);
            cast(void) engine.emitEvent(&sessionLifecycleEventType, &ev);
        }
        return res;
    }
}
