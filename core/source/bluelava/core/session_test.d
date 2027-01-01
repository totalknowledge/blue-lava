// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.session_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.domain_types : DomainAuthority;
import bluelava.core.entity;
import bluelava.core.manifest;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.prefab;
import bluelava.core.session;
import bluelava.core.types;
import std.algorithm.searching : canFind;

@Component("session.test.progress")
private struct SessionProgress
{
    @Editable int level = 1;
    @Editable int score = 0;
}

private final class SessionMemoryPrefabProvider : PrefabProvider
{
    Prefab[string] items;

    override bool prefabExists(string identifier)
    {
        return (identifier in items) !is null;
    }

    override bool loadPrefab(string identifier, out Prefab prefab, out string error)
    {
        if (auto found = identifier in items)
        {
            prefab = *found;
            error = null;
            return true;
        }
        error = "Prefab not found: " ~ identifier;
        return false;
    }
}

private final class RecordingSessionHandler : SessionLifecycleHandlerBase
{
    SessionTransitionKind[] beforeLog;
    SessionTransitionKind[] afterLog;
    ulong[] initializedGenerations;
    ulong[] restoredGenerations;
    uint cleanupCount;
    bool[] pauseLog;
    bool rejectNextBefore = false;

    this()
    {
        super("test.recording.handler", 10);
    }

    override SessionStatus onBeforeTransition(ref SessionTransitionContext ctx, out string error)
    {
        beforeLog ~= ctx.transition;
        if (rejectNextBefore)
        {
            rejectNextBefore = false;
            error = "Rejected by test handler";
            return SessionStatus.hookRejected;
        }
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onInitializeNewSession(ref SessionTransitionContext ctx, out string error)
    {
        initializedGenerations ~= ctx.sessionGeneration;
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onRestoreSession(ref SessionTransitionContext ctx, out string error)
    {
        restoredGenerations ~= ctx.sessionGeneration;
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onAfterTransition(ref SessionTransitionContext ctx, out string error)
    {
        afterLog ~= ctx.transition;
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onCleanupSession(ref SessionTransitionContext ctx, out string error)
    {
        ++cleanupCount;
        error = null;
        return SessionStatus.success;
    }

    override SessionStatus onPauseChanged(bool paused, ref SessionTransitionContext ctx, out string error)
    {
        pauseLog ~= paused;
        error = null;
        return SessionStatus.success;
    }
}

private GameManifest buildSessionTestManifest(bool startInMainMenu = true)
{
    GameManifest m;
    m.identifier = "test.session.game";
    m.title = "Session Test Game";
    m.gameVersion = ModuleVersion(1, 0, 0);
    m.supportedEnvironments = [
        ModuleExecutionEnvironment.headless,
        ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.server,
    ];

    DomainConfig menuDom;
    menuDom.identifier = "menu";
    menuDom.name = "Main Menu";
    menuDom.description = "Main menu shell domain";
    menuDom.stepMode = DomainStepMode.manual;

    DomainConfig worldDom;
    worldDom.identifier = "world";
    worldDom.name = "Gameplay World";
    worldDom.description = "Primary gameplay world domain";
    worldDom.stepMode = DomainStepMode.manual;

    m.startupDomains = [menuDom, worldDom];
    m.startupInstances = [
        StartupPrefabInstance("menu", "menu-root"),
        StartupPrefabInstance("world", "hero"),
    ];

    ConfigurationSettingPolicy audioVol;
    audioVol.identifier = "user.audio.volume";
    audioVol.displayName = "Audio Volume";
    audioVol.valueKind = PropertyValueKind.floatingPoint;
    audioVol.hasDefault = true;
    audioVol.defaultValue = propFloat(1.0);
    audioVol.overridableScopes = [ConfigurationScope.userPreferences];
    m.settings = [audioVol];

    PersistenceScopeDefinition worldScope;
    worldScope.identifier = "world";
    worldScope.providerIdentifier = "saves";
    worldScope.authority = PersistenceAuthority.authoritativeServer;
    worldScope.policyIdentifiers = ["world-policy"];
    worldScope.allowScriptRead = true;
    worldScope.allowScriptSave = true;
    worldScope.allowScriptRestore = true;

    PersistenceScopeDefinition userScope;
    userScope.identifier = "user-prefs";
    userScope.providerIdentifier = "prefs";
    userScope.authority = PersistenceAuthority.userLocal;
    userScope.policyIdentifiers = ["prefs-policy"];

    PersistencePolicy worldPolicy;
    worldPolicy.identifier = "world-policy";
    worldPolicy.scopes = ["world"];
    worldPolicy.destinationProvider = "saves";
    worldPolicy.requiredAuthority = PersistenceAuthority.authoritativeServer;
    worldPolicy.mode = PersistenceOperationMode.checkpoint;
    worldPolicy.domainRules = [PersistenceRule("world", true)];
    worldPolicy.triggers = [PersistenceTriggerKind.explicitOnly];

    PersistencePolicy prefsPolicy;
    prefsPolicy.identifier = "prefs-policy";
    prefsPolicy.scopes = ["user-prefs"];
    prefsPolicy.destinationProvider = "prefs";
    prefsPolicy.requiredAuthority = PersistenceAuthority.userLocal;
    prefsPolicy.mode = PersistenceOperationMode.checkpoint;
    prefsPolicy.includeDomains = false;
    prefsPolicy.includeEntities = false;
    prefsPolicy.includeComponents = false;
    prefsPolicy.includeSystems = false;
    prefsPolicy.includeCapabilities = false;
    prefsPolicy.includeGameData = true;
    prefsPolicy.triggers = [PersistenceTriggerKind.lifecycleShutdown];

    m.persistence.scopes = [worldScope, userScope];
    m.persistence.policies = [worldPolicy, prefsPolicy];
    m.persistence.defaultActiveScopes = ["world", "user-prefs"];

    m.session.menuDomains = ["menu"];
    m.session.gameplayDomains = ["world"];
    m.session.sessionPersistenceScopes = ["world"];
    m.session.defaultSaveScope = "world";
    m.session.startInMainMenu = startInMainMenu;
    return m;
}

private void registerSessionTestPrefabs(EngineContext ctx)
{
    assert(ctx.types().register!SessionProgress("test.session") == TypeRegistrationStatus.success);
    auto provider = new SessionMemoryPrefabProvider();

    Prefab menuPrefab;
    menuPrefab.identifier = "menu-root";
    PrefabEntityTemplate menuRoot;
    menuRoot.localId = "root";
    menuRoot.name = "MainMenuRoot";
    menuPrefab.entities = [menuRoot];
    provider.items["menu-root"] = menuPrefab;

    Prefab heroPrefab;
    heroPrefab.identifier = "hero";
    PrefabEntityTemplate heroRoot;
    heroRoot.localId = "hero";
    heroRoot.name = "Hero";
    PrefabComponentTemplate progComp;
    progComp.typeIdentifier = "session.test.progress";
    progComp.properties = [
        PrefabPropertyValue("level", propInt(1)),
        PrefabPropertyValue("score", propInt(100)),
    ];
    heroRoot.components = [progComp];
    heroPrefab.entities = [heroRoot];
    provider.items["hero"] = heroPrefab;

    ctx.prefabs().setProvider(provider);
}

private Entity findEntityByName(Domain domain, string name)
{
    foreach (e; domain.entities().enumerate())
    {
        if (e.name() == name)
            return e;
    }
    return null;
}

unittest
{
    // 1. Persistence durability model and checked-close error propagation (no flush API).
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();

    auto memStore = new MemoryPersistenceStorageProvider("saves");
    auto caps = memStore.capabilities();
    assert(caps.durabilityPolicy == PersistenceDurabilityPolicy.none);
    assert(!caps.durableCommits);
    assert(caps.checkedClose);

    assert(ctx.persistence().registerStorageProvider("saves", memStore,
        PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);

    // Checked close propagates injected close error instead of silently ignoring it.
    memStore.failNextClose = true;
    memStore.injectedError = "Simulated checked-close failure";
    string closeErr;
    PersistenceStatus closeSt = ctx.persistence().closeOwnedProviders(closeErr);
    assert(closeSt == PersistenceStatus.storageError);
    assert(closeErr.canFind("Simulated checked-close failure"));
    assert(!memStore.isOpen());
}

unittest
{
    // 2. Full menu <-> gameplay session transitions, save/list/load/continue, pause/resume,
    // repeated new-game operations, failed saves, and clean exit with resource/pref preservation.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);

    registerSessionTestPrefabs(ctx);

    auto saveStore = new MemoryPersistenceStorageProvider("saves");
    auto prefStore = new MemoryPersistenceStorageProvider("prefs");
    assert(ctx.persistence().registerStorageProvider("saves", saveStore,
        PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("prefs", prefStore,
        PersistenceAuthority.userLocal, true) == PersistenceStatus.success);

    GameManifest manifest = buildSessionTestManifest(true);
    assert(validateGameManifest(manifest) == ManifestStatus.success);
    ManifestFailure mf;
    assert(ctx.applyManifest(manifest, mf) == ManifestStatus.success);

    // Apply a user preference and non-session persisted data; both must survive gameplay resets.
    ConfigurationLayer userPrefsLayer;
    userPrefsLayer.scopeLevel = ConfigurationScope.userPreferences;
    userPrefsLayer.sourceIdentifier = "user";
    userPrefsLayer.entries = [ConfigurationEntry("user.audio.volume", propFloat(0.42))];
    assert(ctx.configuration().applyLayer(userPrefsLayer, ModuleExecutionEnvironment.headless) ==
        ManifestStatus.success);
    assert(ctx.persistence().setGameData("user-prefs", "theme", propString("dark")) ==
        PersistenceStatus.success);

    // startInMainMenu defers gameplay domain creation until startNewGame/loadGame.
    Domain menuDom;
    Domain worldDom;
    assert(ctx.domains().lookup("menu", menuDom));
    assert(!ctx.domains().lookup("world", worldDom));

    auto handler = new RecordingSessionHandler();
    assert(ctx.session().registerHandler(handler) == SessionStatus.success);

    static uint destroyedDomainEvents = 0;
    static uint sessionEvents = 0;
    destroyedDomainEvents = 0;
    sessionEvents = 0;
    extern(C) static sulfur_event_flow countDestroyed(const(void)*, void*)
    {
        ++destroyedDomainEvents;
        return SULFUR_EVENT_CONTINUE;
    }
    extern(C) static sulfur_event_flow countSessionEvents(const(void)*, void*)
    {
        ++sessionEvents;
        return SULFUR_EVENT_CONTINUE;
    }
    sulfur_event_subscription domSub, sesSub;
    assert(ctx.registerEvent(&domainDestroyedEventType, 0, &countDestroyed, null, &domSub) ==
        SULFUR_STATUS_SUCCESS);
    assert(ctx.registerEvent(&sessionLifecycleEventType, 0, &countSessionEvents, null, &sesSub) ==
        SULFUR_STATUS_SUCCESS);
    scope (exit)
    {
        cast(void) ctx.unregisterEvent(domSub);
        cast(void) ctx.unregisterEvent(sesSub);
    }

    // Enter main menu.
    SessionResult menuRes = ctx.session().enterMainMenu();
    assert(menuRes.ok());
    assert(ctx.session().state() == SessionState.mainMenu);
    assert(menuDom.state() == DomainLifecycleState.running);
    assert(menuDom.entities().count() == 1);

    // Continue before any save exists fails cleanly with noSavedGame.
    SessionResult noCont = ctx.session().continueLatestGame();
    assert(noCont.status == SessionStatus.noSavedGame);
    assert(ctx.session().state() == SessionState.mainMenu);

    // Start new game #1.
    SessionResult new1 = ctx.session().startNewGame();
    assert(new1.ok(), new1.error);
    assert(ctx.session().state() == SessionState.active);
    assert(ctx.session().sessionGeneration() == 1);
    assert(handler.initializedGenerations == [1]);
    assert(ctx.domains().lookup("world", worldDom));
    assert(worldDom.state() == DomainLifecycleState.running);
    assert(worldDom.entities().count() == 1);
    Entity hero = findEntityByName(worldDom, "Hero");
    assert(hero !is null);
    SessionProgress* prog = worldDom.components().get!SessionProgress(hero.id());
    assert(prog !is null && prog.level == 1 && prog.score == 100);

    // Pause and resume gameplay while menu domain stays running!
    SessionResult pauseRes = ctx.session().pauseGameplay();
    assert(pauseRes.ok());
    assert(ctx.session().state() == SessionState.paused);
    assert(worldDom.state() == DomainLifecycleState.paused);
    assert(menuDom.state() == DomainLifecycleState.running);
    assert(handler.pauseLog == [true]);

    SessionResult resumeRes = ctx.session().resumeGameplay();
    assert(resumeRes.ok());
    assert(ctx.session().state() == SessionState.active);
    assert(worldDom.state() == DomainLifecycleState.running);
    assert(handler.pauseLog == [true, false]);

    // Mutate state and save slot-1.
    prog.level = 3;
    prog.score = 750;
    assert(ctx.persistence().setGameData("world", "chapter", propString("caverns")) ==
        PersistenceStatus.success);
    SessionSaveOptions saveOpts;
    saveOpts.displayName = "Caverns Checkpoint";
    SessionResult save1 = ctx.session().saveGame("slot-1", saveOpts);
    assert(save1.ok());
    assert(ctx.session().activeSaveIdentifier() == "slot-1");

    // Mutate state further and save slot-2.
    prog.level = 7;
    prog.score = 2400;
    assert(ctx.persistence().setGameData("world", "chapter", propString("citadel")) ==
        PersistenceStatus.success);
    saveOpts.displayName = "Citadel Gate";
    SessionResult save2 = ctx.session().saveGame("slot-2", saveOpts);
    assert(save2.ok());
    assert(ctx.session().activeSaveIdentifier() == "slot-2");

    // Listing returns newest-first.
    PersistenceRecordMetadata[] listed;
    string listErr;
    assert(ctx.session().listSavedGames("world", listed, listErr) == SessionStatus.success);
    assert(listed.length == 2);
    assert(listed[0].saveIdentifier == "slot-2");
    assert(listed[1].saveIdentifier == "slot-1");

    // Failed save leaves live gameplay state and prior saves uncorrupted.
    saveStore.failNextWrite = true;
    saveStore.injectedError = "Disk full during save";
    SessionResult failedSave = ctx.session().saveGame("slot-3");
    assert(failedSave.status == SessionStatus.persistenceError);
    assert(failedSave.error.canFind("Disk full during save"));
    assert(ctx.session().state() == SessionState.active);
    assert(ctx.session().activeSaveIdentifier() == "slot-2");

    // Failed pre-end save aborts returnToMainMenu cleanly without discarding active gameplay.
    saveStore.failNextWrite = true;
    saveStore.injectedError = "Save failed before menu return";
    SessionEndOptions saveEndOpts;
    saveEndOpts.saveBeforeEnd = true;
    saveEndOpts.saveIdentifier = "exit-slot";
    SessionResult abortedMenu = ctx.session().returnToMainMenu(saveEndOpts);
    assert(abortedMenu.status == SessionStatus.persistenceError);
    assert(ctx.session().state() == SessionState.active);
    assert(ctx.domains().lookup("world", worldDom));

    // Loading a nonexistent save fails cleanly without destroying the active session.
    SessionResult missingLoad = ctx.session().loadGame("does-not-exist");
    assert(missingLoad.status == SessionStatus.noSavedGame);
    assert(ctx.session().state() == SessionState.active);
    assert(worldDom.entities().count() == 1);

    // Return to main menu cleanly: gameplay domain destroyed, menu domain + prefs preserved!
    SessionResult backMenu = ctx.session().returnToMainMenu();
    assert(backMenu.ok());
    assert(ctx.session().state() == SessionState.mainMenu);
    assert(!ctx.domains().lookup("world", worldDom));
    assert(destroyedDomainEvents == 1);
    assert(ctx.domains().lookup("menu", menuDom));
    assert(menuDom.state() == DomainLifecycleState.running);
    assert(menuDom.entities().count() == 1);

    PropertyValue volVal;
    assert(ctx.configuration().get("user.audio.volume", volVal));
    assert(volVal.floatingValue == 0.42);
    PropertyValue themeVal;
    assert(ctx.persistence().getGameData("user-prefs", "theme", themeVal));
    assert(themeVal.stringValue == "dark");
    PropertyValue clearedChapter;
    assert(!ctx.persistence().getGameData("world", "chapter", clearedChapter));

    // Continue most recent saved game (slot-2) without restarting executable.
    SessionResult contRes = ctx.session().continueLatestGame();
    assert(contRes.ok());
    assert(ctx.session().state() == SessionState.active);
    assert(ctx.session().activeSaveIdentifier() == "slot-2");
    assert(ctx.session().sessionGeneration() == 2);
    assert(handler.restoredGenerations == [2]);
    assert(ctx.domains().lookup("world", worldDom));
    assert(worldDom.state() == DomainLifecycleState.running);
    assert(worldDom.entities().count() == 1); // No duplicate startup prefab!
    hero = findEntityByName(worldDom, "Hero");
    assert(hero !is null);
    prog = worldDom.components().get!SessionProgress(hero.id());
    assert(prog !is null && prog.level == 7 && prog.score == 2400);
    PropertyValue restoredChapter;
    assert(ctx.persistence().getGameData("world", "chapter", restoredChapter));
    assert(restoredChapter.stringValue == "citadel");

    // A save that cannot be read is refused before the running game closes.
    PersistenceSnapshot future;
    string storeError;
    assert(saveStore.readSnapshot("world", "", "slot-1", future, storeError) == PersistenceStatus.success,
        storeError);
    future.metadata.saveIdentifier = "slot-future";
    future.metadata.saveVersion = 9;
    assert(saveStore.writeSnapshot(future, storeError) == PersistenceStatus.success, storeError);
    SessionResult newer = ctx.session().loadGame("slot-future");
    assert(newer.status == SessionStatus.persistenceError);
    assert(newer.error.canFind("newer version of the game"), newer.error);
    assert(ctx.session().sessionGeneration() == 2);
    assert(worldDom.state() == DomainLifecycleState.running && worldDom.entities().count() == 1);
    assert(ctx.persistence().getGameData("world", "chapter", restoredChapter));
    assert(restoredChapter.stringValue == "citadel");
    assert(ctx.persistence().deleteSave("world", "slot-future", storeError) == PersistenceStatus.success,
        storeError);

    // Load older save (slot-1) directly from active gameplay.
    SessionResult load1 = ctx.session().loadGame("slot-1");
    assert(load1.ok());
    assert(ctx.session().activeSaveIdentifier() == "slot-1");
    assert(ctx.session().sessionGeneration() == 3);
    assert(ctx.domains().lookup("world", worldDom));
    assert(worldDom.entities().count() == 1);
    hero = findEntityByName(worldDom, "Hero");
    prog = worldDom.components().get!SessionProgress(hero.id());
    assert(prog !is null && prog.level == 3 && prog.score == 750);
    assert(ctx.persistence().getGameData("world", "chapter", restoredChapter));
    assert(restoredChapter.stringValue == "caverns");

    // Repeated new-game operations release previous sessions cleanly with zero duplicates.
    foreach (idx; 0 .. 3)
    {
        SessionResult rep = ctx.session().startNewGame();
        assert(rep.ok());
        assert(ctx.session().sessionGeneration() == cast(ulong) (4 + idx));
        assert(ctx.session().activeSaveIdentifier().length == 0);
        assert(ctx.domains().lookup("world", worldDom));
        assert(worldDom.entities().count() == 1);
        hero = findEntityByName(worldDom, "Hero");
        prog = worldDom.components().get!SessionProgress(hero.id());
        assert(prog !is null && prog.level == 1 && prog.score == 100);
        prog.score = 9999; // Mutate to confirm next iteration resets cleanly.
        assert(ctx.persistence().setGameData("world", "chapter", propString("temp")) ==
            PersistenceStatus.success);
    }
    assert(menuDom.state() == DomainLifecycleState.running);
    assert(menuDom.entities().count() == 1);
    assert(handler.cleanupCount >= 5);
    assert(sessionEvents >= 10);

    // Clean application exit: runs lifecycleShutdown (saving user-prefs), tears down gameplay,
    // closes owned persistence providers with checked-close verification, and requests stop.
    SessionResult exitRes = ctx.session().requestExit();
    assert(exitRes.ok());
    assert(ctx.session().exitRequested());
    assert(ctx.session().state() == SessionState.exiting);
    assert(!saveStore.isOpen());
    assert(!prefStore.isOpen());

    // Confirm user-prefs shutdown save was written before prefStore closed cleanly.
    assert(prefStore.writeCount == 1);
}

unittest
{
    // 3. Client vs. authoritative execution boundary enforcement and checked-close failure on exit.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
    ctx.persistence().setLocalAuthority(false);

    registerSessionTestPrefabs(ctx);

    auto saveStore = new MemoryPersistenceStorageProvider("saves");
    auto prefStore = new MemoryPersistenceStorageProvider("prefs");
    assert(ctx.persistence().registerStorageProvider("saves", saveStore,
        PersistenceAuthority.localClient, true) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("prefs", prefStore,
        PersistenceAuthority.userLocal, true) == PersistenceStatus.success);

    GameManifest manifest = buildSessionTestManifest(true);
    ManifestFailure mf;
    assert(ctx.applyManifest(manifest, mf) == ManifestStatus.success);
    assert(ctx.session().enterMainMenu().ok());

    // Non-authoritative client cannot start authoritative game, continue, load, pause, or save authoritative scope.
    assert(ctx.session().startNewGame().status == SessionStatus.authorityViolation);
    assert(ctx.session().continueLatestGame().status == SessionStatus.authorityViolation);
    assert(ctx.session().loadGame("slot-1").status == SessionStatus.authorityViolation);

    // Client presentation-only entry is permitted, but authoritative pause/save remain blocked.
    SessionStartOptions clientOpts;
    clientOpts.clientPresentationOnly = true;
    assert(ctx.session().startNewGame(clientOpts).ok());
    assert(ctx.session().pauseGameplay().status == SessionStatus.authorityViolation);
    assert(ctx.session().saveGame("client-hack").status == SessionStatus.authorityViolation);

    // Returning to main menu without authoritative save is permitted for disconnecting clients.
    assert(ctx.session().returnToMainMenu().ok());
    assert(ctx.session().state() == SessionState.mainMenu);

    // Checked-close failure on exit is explicitly reported in SessionResult and lastExitResult().
    prefStore.failNextClose = true;
    prefStore.injectedError = "Close failed on prefs store";
    SessionResult exitFail = ctx.session().requestExit();
    assert(exitFail.status == SessionStatus.closeError);
    assert(exitFail.error.canFind("Close failed on prefs store"));
    assert(ctx.session().lastExitResult().status == SessionStatus.closeError);
}

unittest
{
    // Remote-authority session: without local persistence authority the gameplay domains are
    // created as empty replicas, the client-local menu keeps running, pause and resume work while
    // connected, nothing authoritative is saved, and returning to the menu removes the replicas.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
    ctx.persistence().setLocalAuthority(false);
    registerSessionTestPrefabs(ctx);
    auto saveStore = new MemoryPersistenceStorageProvider("saves");
    auto prefStore = new MemoryPersistenceStorageProvider("prefs");
    assert(ctx.persistence().registerStorageProvider("saves", saveStore,
        PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("prefs", prefStore,
        PersistenceAuthority.userLocal, true) == PersistenceStatus.success);
    GameManifest manifest = buildSessionTestManifest(true);
    ManifestFailure mf;
    assert(ctx.applyManifest(manifest, mf) == ManifestStatus.success);
    assert(ctx.session().enterMainMenu().ok());
    assert(ctx.session().setGameplayDomainEnabled("world", false) == SessionStatus.success);

    // A local game needs local authority; a remote one does not, and creates every domain.
    assert(!ctx.session().startNewGame().ok());
    SessionStartOptions remote;
    remote.remoteAuthority = true;
    SessionResult joined = ctx.session().startNewGame(remote);
    assert(joined.ok(), joined.error);
    assert(ctx.session().remoteAuthoritySession());
    Domain world;
    Domain menu;
    assert(ctx.domains().lookup("world", world) && ctx.domains().lookup("menu", menu));
    assert(world.authority() == DomainAuthority.replica);
    assert(menu.authority() == DomainAuthority.authoritative);
    assert(world.entities().count() == 0);

    assert(ctx.session().pauseGameplay().ok());
    assert(ctx.session().state() == SessionState.paused);
    assert(world.state() == DomainLifecycleState.running);
    assert(ctx.session().resumeGameplay().ok());
    assert(!ctx.session().saveGame("manual").ok());

    assert(ctx.session().returnToMainMenu().ok());
    assert(ctx.session().state() == SessionState.mainMenu);
    assert(!ctx.session().remoteAuthoritySession());
    assert(!ctx.domains().lookup("world", world));
    assert(menu.state() == DomainLifecycleState.running);
    PersistenceRecordMetadata[] saves;
    string listError;
    cast(void) saveStore.listSaves("world", "", "", saves, listError);
    assert(saves.length == 0);
}

unittest
{
    // A game names the gameplay domains it needs: the others are never created by a new game or a
    // load, a save restores the domain it contains, and a new configuration enables everything.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);
    registerSessionTestPrefabs(ctx);
    auto saveStore = new MemoryPersistenceStorageProvider("saves");
    auto prefStore = new MemoryPersistenceStorageProvider("prefs");
    assert(ctx.persistence().registerStorageProvider("saves", saveStore,
        PersistenceAuthority.authoritativeServer, true) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("prefs", prefStore,
        PersistenceAuthority.userLocal, true) == PersistenceStatus.success);

    GameManifest manifest = buildSessionTestManifest(true);
    DomainConfig arena;
    arena.identifier = "arena";
    arena.name = "Arena";
    arena.description = "Second gameplay domain";
    arena.stepMode = DomainStepMode.manual;
    manifest.startupDomains ~= arena;
    manifest.startupInstances ~= StartupPrefabInstance("arena", "hero");
    manifest.session.gameplayDomains ~= "arena";
    manifest.persistence.policies[0].domainRules ~= PersistenceRule("arena", true);
    ManifestFailure mf;
    assert(ctx.applyManifest(manifest, mf) == ManifestStatus.success);
    auto session = ctx.session();
    assert(session.enterMainMenu().ok());

    Domain world;
    Domain other;
    assert(session.enabledGameplayDomains() == ["world", "arena"]);
    assert(session.startNewGame().ok());
    assert(ctx.domains().lookup("world", world) && ctx.domains().lookup("arena", other));
    assert(session.saveGame("both").ok());

    assert(session.setGameplayDomainEnabled("menu", false) == SessionStatus.invalidArgument);
    assert(session.setGameplayDomainEnabled("missing", false) == SessionStatus.invalidArgument);
    assert(session.setGameplayDomainEnabled("arena", false) == SessionStatus.success);
    assert(ctx.domains().lookup("arena", other));
    assert(session.effectiveGameplayDomains() == ["world", "arena"]);
    assert(session.enabledGameplayDomains() == ["world"]);

    SessionResult started = session.startNewGame();
    assert(started.ok(), started.error);
    assert(ctx.domains().lookup("world", world) && world.entities().count() == 1);
    assert(!ctx.domains().lookup("arena", other));
    assert(session.pauseGameplay().ok());
    assert(session.resumeGameplay().ok());
    assert(session.saveGame("world-only").ok());

    // Switching: the next new game replaces one domain with the other.
    assert(session.setGameplayDomainEnabled("world", false) == SessionStatus.success);
    assert(session.setGameplayDomainEnabled("arena", true) == SessionStatus.success);
    assert(session.startNewGame().ok());
    assert(!ctx.domains().lookup("world", world));
    assert(ctx.domains().lookup("arena", other) && other.entities().count() == 1);

    // With every domain disabled, a new game leaves the current one running.
    assert(session.setGameplayDomainEnabled("arena", false) == SessionStatus.success);
    assert(session.startNewGame().status == SessionStatus.notConfigured);
    assert(session.state() == SessionState.active);
    assert(ctx.domains().lookup("arena", other));

    // Loading then creates exactly the domains in the save.
    SessionResult loaded = session.loadGame("world-only");
    assert(loaded.ok(), loaded.error);
    assert(ctx.domains().lookup("world", world) && world.entities().count() == 1);
    assert(world.state() == DomainLifecycleState.running);
    assert(!ctx.domains().lookup("arena", other));
    assert(session.loadGame("both").ok());
    assert(ctx.domains().lookup("world", world) && ctx.domains().lookup("arena", other));

    // An enabled domain missing from the save is created, as before.
    assert(session.setGameplayDomainEnabled("arena", true) == SessionStatus.success);
    assert(session.loadGame("world-only").ok());
    assert(ctx.domains().lookup("arena", other) && other.entities().count() == 1);

    SessionConfig same = cast(SessionConfig) session.configuration();
    assert(session.setGameplayDomainEnabled("world", false) == SessionStatus.success);
    string error;
    assert(session.configure(same, error) == SessionStatus.success, error);
    assert(session.enabledGameplayDomains() == ["world", "arena"]);
}
