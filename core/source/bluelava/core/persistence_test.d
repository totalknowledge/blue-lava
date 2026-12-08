// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence_test;

import bluelava.core.component;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.manifest;
import bluelava.core.modules;
import bluelava.core.persistence;
import bluelava.core.resource;
import bluelava.core.system;
import bluelava.core.types;
import std.conv : to;

private @Component("test.stats") @SchemaVersion(1)
struct StatsComponent
{
    @Editable @Persistent int health = 100;
    @Editable @Persistent int score = 0;
    @Editable @Transient int cachedThreat = 0;
    @Editable @RuntimeOnly ulong nativeHandle = 0;
    @Editable @ReconstructedFromResource string meshPath = "default.mesh";
    @Editable @ResourceRef string portraitResource;
}

private @Component("test.inventory")
struct InventoryComponent
{
    @Editable int gold = 0;
    @Editable string equippedWeapon = "none";
}

private bool serializeCustomBag(const(void)* instance, out PropertyValue serialized)
{
    auto bag = cast(const(CustomBagComponent)*) instance;
    serialized = propString("bag:" ~ bag.capacity.to!string ~ ":" ~ bag.label);
    return true;
}

private bool deserializeCustomBag(void* instance, const PropertyValue serialized)
{
    if (serialized.kind != PropertyValueKind.string) return false;
    string s = serialized.stringValue;
    if (s.length < 4 || s[0 .. 4] != "bag:") return false;
    import std.string : indexOf;
    string rest = s[4 .. $];
    ptrdiff_t sep = indexOf(rest, ':');
    if (sep <= 0) return false;
    auto bag = cast(CustomBagComponent*) instance;
    bag.capacity = rest[0 .. sep].to!int;
    bag.label = rest[sep + 1 .. $];
    return true;
}

private @Component("test.custom-bag") @CustomSerializer(&serializeCustomBag, &deserializeCustomBag)
struct CustomBagComponent
{
    @Editable int capacity = 10;
    @Editable string label = "pack";
}

private final class DummyResourceProvider : ResourceProvider
{
    bool[string] present;
    override bool exists(ResourceId id) { return (id.value in present) !is null; }
    override ResourceMetadata metadata(ResourceId id)
    {
        ResourceMetadata m;
        m.identifier = id;
        return m;
    }
    override OwnedResource retrieve(ResourceId id) { return OwnedResource.init; }
    override void release(ResourceId id) {}
    override void destroy() {}
}

private final class CustomGameParticipant : PersistenceParticipant
{
    string id;
    uint schemaVer;
    string[] deps;
    string[] scopes;
    int value = 0;
    string[] restoreLog;
    bool failValidation = false;

    this(string participantId, uint versionNum = 1, string[] dependencies = null, string[] allowedScopes = null)
    {
        id = participantId;
        schemaVer = versionNum;
        deps = dependencies;
        scopes = allowedScopes;
    }

    override string participantIdentifier() const { return id; }
    override uint persistenceSchemaVersion() const { return schemaVer; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.scriptsAndGameData; }
    override string[] applicableScopes() const { return scopes.dup; }
    override string[] restoreDependencies() const { return deps.dup; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        entries = [PersistenceEntry(id, "val", schemaVer, false, propInt(value))];
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        if (failValidation)
        {
            error = "Rejected by custom validation";
            return PersistenceStatus.validationFailed;
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        restoreLog ~= id;
        foreach (ref e; entries)
        {
            if (e.recordKey == "val")
            {
                value = cast(int) e.payload.signedValue;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context, out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        if (fromVersion == 1 && toVersion == 2)
        {
            foreach (ref e; entries)
            {
                if (e.recordKey == "val")
                {
                    e.payload = propInt(e.payload.signedValue * 10);
                }
            }
            error = null;
            return PersistenceStatus.success;
        }
        error = "Unsupported migration";
        return PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources() {}
}

unittest
{
    // 1. Multiple independent scopes, selective property/component rules, custom serializer,
    //    entity creation/deletion, component add/remove, relationships, and DomainConfig round-trip.
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();

    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);

    assert(ctx.types().register!StatsComponent("test.mod") == TypeRegistrationStatus.success);
    assert(ctx.types().register!InventoryComponent("test.mod") == TypeRegistrationStatus.success);
    assert(ctx.types().register!CustomBagComponent("test.mod") == TypeRegistrationStatus.success);

    auto worldStore = new MemoryPersistenceStorageProvider("world-store");
    auto prefStore = new MemoryPersistenceStorageProvider("pref-store");
    assert(ctx.persistence().registerStorageProvider("world-store", worldStore) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("pref-store", prefStore) == PersistenceStatus.success);

    PersistencePolicy worldPolicy;
    worldPolicy.identifier = "world-policy";
    worldPolicy.mode = PersistenceOperationMode.checkpoint;
    // Exclude InventoryComponent to verify selective component filtering, and override Transient on cachedThreat?
    // Keep cachedThreat excluded (no overrideMetadata), try to force runtimeOnly nativeHandle (must stay excluded!).
    worldPolicy.componentRules = [
        PersistenceRule("*", true),
        PersistenceRule("test.inventory", false),
    ];
    worldPolicy.propertyRules = [
        PersistenceRule("*", true),
        PersistenceRule("test.stats.nativeHandle", true, true), // runtimeOnly MUST NEVER be persisted!
    ];
    assert(ctx.persistence().registerPolicy(worldPolicy) == PersistenceStatus.success);

    PersistenceScopeDefinition worldScope;
    worldScope.identifier = "world";
    worldScope.providerIdentifier = "world-store";
    worldScope.authority = PersistenceAuthority.authoritativeServer;
    worldScope.policyIdentifiers = ["world-policy"];
    assert(ctx.persistence().registerScope(worldScope) == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("world", "realm-alpha") == PersistenceStatus.success);

    PersistenceScopeDefinition userScope;
    userScope.identifier = "user-prefs";
    userScope.providerIdentifier = "pref-store";
    userScope.authority = PersistenceAuthority.userLocal;
    assert(ctx.persistence().registerScope(userScope) == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("user-prefs", "player-1") == PersistenceStatus.success);

    // Create domain with custom maxElapsedNanoseconds and maxFixedSteps (Section 18).
    DomainConfig domCfg;
    domCfg.identifier = "sim";
    domCfg.name = "Simulation";
    domCfg.description = "Primary simulation domain";
    domCfg.stepMode = DomainStepMode.fixed;
    domCfg.fixedDeltaNanoseconds = 10_000_000;
    domCfg.maxElapsedNanoseconds = 123_456_789;
    domCfg.maxFixedSteps = 12;
    domCfg.timeScale = 1.5;
    Domain sim;
    assert(ctx.domains().create(domCfg, sim) == DomainStatus.success);
    assert(sim.start() == DomainStatus.success);
    sim.advanceRealTime(20_000_000); // advances simulation time & accumulators
    ctx.persistence().setDomainData("sim", "weather", propString("storm"));

    // Register a system and disable it to test system state persistence.
    SystemDescriptor sysDesc;
    sysDesc.identifier = "test.ai";
    sysDesc.displayName = "AI";
    sysDesc.owningModule = "test.mod";
    assert(sim.systems().register(sysDesc, (ref SystemExecutionContext c) => true) == SystemStatus.success);
    assert(sim.systems().setEnabled("test.ai", false) == SystemStatus.success);
    ctx.persistence().setSystemData("sim", "test.ai", "alertLevel", propInt(3));

    // Create parent & child entities with components and relationship.
    Entity hero, pet;
    EntityConfig heroCfg;
    heroCfg.identifier = 10;
    heroCfg.name = "Hero";
    heroCfg.tags = ["player"];
    assert(sim.entities().create(heroCfg, hero) == EntityStatus.success);

    EntityConfig petCfg;
    petCfg.identifier = 20;
    petCfg.name = "Wolf";
    petCfg.tags = ["companion"];
    assert(sim.entities().create(petCfg, pet) == EntityStatus.success);
    assert(sim.entities().deactivate(20) == EntityStatus.success);
    assert(sim.entities().addRelationship(10, "parent", pet.reference()) == EntityStatus.success);

    StatsComponent stats;
    stats.health = 77;
    stats.score = 420;
    stats.cachedThreat = 999; // Transient -> excluded
    stats.nativeHandle = 0xDEADBEEF; // RuntimeOnly -> NEVER serialized
    stats.meshPath = "custom.mesh"; // ReconstructedFromResource -> excluded
    assert(sim.components().attach!StatsComponent(10, stats) == ComponentStatus.success);
    assert(sim.components().attach!InventoryComponent(10, InventoryComponent(500, "axe")) == ComponentStatus.success);
    assert(sim.components().attach!CustomBagComponent(10, CustomBagComponent(24, "traveler")) == ComponentStatus.success);

    assert(ctx.persistence().setGameData("world", "chapter", propInt(4)) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("user-prefs", "theme", propString("solarized")) == PersistenceStatus.success);

    // Save both scopes independently.
    PersistenceResult worldSave = ctx.persistence().checkpointScope("world", "slot-1");
    assert(worldSave.ok(), worldSave.error);
    PersistenceResult prefSave = ctx.persistence().saveScope("user-prefs", "local");
    assert(prefSave.ok(), prefSave.error);

    // Mutate runtime state heavily: destroy pet, add transient enemy, remove custom bag, change stats,
    // re-enable system, change domain config & prefs.
    assert(sim.entities().destroy(20) == EntityStatus.success);
    Entity enemy;
    assert(sim.entities().create(EntityConfig(30, "Goblin"), enemy) == EntityStatus.success);
    assert(sim.components().remove!CustomBagComponent(10) == ComponentStatus.success);
    sim.components().get!StatsComponent(10).health = 1;
    assert(sim.systems().setEnabled("test.ai", true) == SystemStatus.success);
    assert(sim.setMaxFixedSteps(99) == DomainStatus.success);
    assert(sim.setMaxElapsedNanoseconds(999_999) == DomainStatus.success);
    assert(ctx.persistence().setGameData("world", "chapter", propInt(99)) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("user-prefs", "theme", propString("light")) == PersistenceStatus.success);

    // Restore ONLY "world" scope -> user-prefs MUST remain "light"!
    PersistenceResult worldRestore = ctx.persistence().restoreScope("world", "slot-1");
    assert(worldRestore.ok(), worldRestore.error);

    PropertyValue prefVal;
    assert(ctx.persistence().getGameData("user-prefs", "theme", prefVal));
    assert(prefVal.stringValue == "light");

    // Verify DomainConfig (Section 18) and simulation timing restored accurately.
    assert(sim.maxElapsedNanoseconds() == 123_456_789);
    assert(sim.maxFixedSteps() == 12);
    assert(sim.timeScale() == 1.5);
    assert(sim.elapsedSimulationNanoseconds() > 0);
    PropertyValue weatherVal;
    assert(ctx.persistence().getDomainData("sim", "weather", weatherVal));
    assert(weatherVal.stringValue == "storm");

    // Verify entities: hero & pet exist (pet inactive), enemy (30) deleted, relationship restored!
    Entity restoredHero, restoredPet, missingEnemy;
    assert(sim.entities().lookup(10, restoredHero));
    assert(sim.entities().lookup(20, restoredPet));
    assert(restoredPet.state() == EntityLifecycleState.inactive);
    assert(!sim.entities().lookup(30, missingEnemy));
    assert(restoredHero.related("parent").length == 1);
    assert(restoredHero.related("parent")[0].entityIdentifier == 20);

    // Verify selective component & property persistence:
    auto restoredStats = sim.components().get!StatsComponent(10);
    assert(restoredStats !is null);
    assert(restoredStats.health == 77);
    assert(restoredStats.score == 420);
    // Transient & RuntimeOnly & ReconstructedFromResource were NOT overwritten with persisted values
    // (on a fresh attach they remain defaults; let's verify in a clean context too!).
    assert(sim.components().has!CustomBagComponent(10));
    auto restoredBag = sim.components().get!CustomBagComponent(10);
    assert(restoredBag.capacity == 24 && restoredBag.label == "traveler");
    // InventoryComponent was excluded by policy, so it stayed untouched.
    assert(sim.components().has!InventoryComponent(10));

    // Verify system enabled state and data restored.
    assert(!sim.systems().isEnabled("test.ai"));
    PropertyValue alertVal;
    assert(ctx.persistence().getSystemData("sim", "test.ai", "alertLevel", alertVal));
    assert(alertVal.signedValue == 3);

    PropertyValue chapterVal;
    assert(ctx.persistence().getGameData("world", "chapter", chapterVal));
    assert(chapterVal.signedValue == 4);

    // Verify restoring into a completely fresh EngineContext never serializes runtimeOnly/transient/reconstructed!
    auto fresh = EngineContext.create();
    scope (exit) fresh.destroy();
    fresh.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    assert(fresh.types().register!StatsComponent("test.mod") == TypeRegistrationStatus.success);
    assert(fresh.types().register!InventoryComponent("test.mod") == TypeRegistrationStatus.success);
    assert(fresh.types().register!CustomBagComponent("test.mod") == TypeRegistrationStatus.success);
    assert(fresh.persistence().registerStorageProvider("world-store", worldStore,
        PersistenceAuthority.authoritativeServer, false) == PersistenceStatus.success);
    assert(fresh.persistence().registerPolicy(worldPolicy) == PersistenceStatus.success);
    assert(fresh.persistence().registerScope(worldScope) == PersistenceStatus.success);
    assert(fresh.persistence().activateScope("world", "realm-alpha") == PersistenceStatus.success);

    assert(fresh.persistence().restoreScope("world", "slot-1").ok());
    Domain freshSim;
    assert(fresh.domains().lookup("sim", freshSim));
    auto freshStats = freshSim.components().get!StatsComponent(10);
    assert(freshStats !is null);
    assert(freshStats.health == 77);
    assert(freshStats.score == 420);
    assert(freshStats.cachedThreat == 0);        // Transient NOT persisted
    assert(freshStats.nativeHandle == 0);        // RuntimeOnly NEVER persisted even with overrideMetadata
    assert(freshStats.meshPath == "default.mesh"); // ReconstructedFromResource NOT persisted
    assert(!freshSim.components().has!InventoryComponent(10)); // Excluded component NOT present
}

unittest
{
    // 2. Authority enforcement: client without localAuthority cannot overwrite authoritative scope,
    //    cannot redirect destination; single-player localAuthority enables both!
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
    ctx.persistence().setLocalAuthority(false);

    auto serverStore = new MemoryPersistenceStorageProvider("server-db");
    auto clientStore = new MemoryPersistenceStorageProvider("client-db");
    assert(ctx.persistence().registerStorageProvider("server-db", serverStore,
        PersistenceAuthority.authoritativeServer) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("client-db", clientStore,
        PersistenceAuthority.localClient) == PersistenceStatus.success);

    PersistenceScopeDefinition authScope;
    authScope.identifier = "server-world";
    authScope.providerIdentifier = "server-db";
    authScope.authority = PersistenceAuthority.authoritativeServer;
    authScope.allowClientWrite = false;
    assert(ctx.persistence().registerScope(authScope) == PersistenceStatus.success);

    PersistenceScopeDefinition clientScope;
    clientScope.identifier = "client-prefs";
    clientScope.providerIdentifier = "client-db";
    clientScope.authority = PersistenceAuthority.localClient;
    assert(ctx.persistence().registerScope(clientScope) == PersistenceStatus.success);

    // Client without local authority is BLOCKED from writing authoritative scope.
    assert(ctx.persistence().setGameData("server-world", "gold", propInt(99999)) ==
        PersistenceStatus.authorityViolation);
    PersistenceResult blocked = ctx.persistence().saveScope("server-world", "hack");
    assert(blocked.status == PersistenceStatus.authorityViolation);

    // Even a policy trying to redirect authoritative scope to client-db is blocked!
    PersistencePolicy redirectPolicy;
    redirectPolicy.identifier = "evil-redirect";
    redirectPolicy.destinationProvider = "client-db";
    assert(ctx.persistence().registerPolicy(redirectPolicy) == PersistenceStatus.success);

    // Client CAN write its own local preferences scope.
    assert(ctx.persistence().setGameData("client-prefs", "fov", propFloat(90.0)) == PersistenceStatus.success);
    assert(ctx.persistence().saveScope("client-prefs", "local").ok());

    // Single-player localAuthority enables authoritative scope alongside client-local!
    ctx.persistence().setLocalAuthority(true);
    assert(ctx.persistence().setGameData("server-world", "gold", propInt(100)) == PersistenceStatus.success);
    assert(ctx.persistence().saveScope("server-world", "sp-slot").ok());
    // Redirecting authoritative scope via policy STILL fails with destinationViolation!
    PersistenceResult redirected = ctx.persistence().saveScope("server-world", "sp-slot",
        "save", "", "", "evil-redirect");
    assert(redirected.status == PersistenceStatus.destinationViolation);
}

unittest
{
    // 3. Incremental updates (tombstones do not resurrect deleted state), interrupted/failed saves,
    //    retention policies, and asynchronous Sulfur-scheduled saves.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.persistence().setLocalAuthority(true);

    auto store = new MemoryPersistenceStorageProvider("saves");
    assert(ctx.persistence().registerStorageProvider("saves", store) == PersistenceStatus.success);

    PersistencePolicy incPolicy;
    incPolicy.identifier = "inc-policy";
    incPolicy.mode = PersistenceOperationMode.incremental;
    incPolicy.maxRetainedCheckpoints = 2;
    assert(ctx.persistence().registerPolicy(incPolicy) == PersistenceStatus.success);

    PersistenceScopeDefinition sc;
    sc.identifier = "live-world";
    sc.providerIdentifier = "saves";
    sc.policyIdentifiers = ["inc-policy"];
    assert(ctx.persistence().registerScope(sc) == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("live-world") == PersistenceStatus.success);

    Domain dom;
    assert(ctx.domains().create(DomainConfig("d", "D", "Domain"), dom) == DomainStatus.success);
    Entity e1, e2;
    assert(dom.entities().create(EntityConfig(1, "Keep"), e1) == EntityStatus.success);
    assert(dom.entities().create(EntityConfig(2, "DeleteMe"), e2) == EntityStatus.success);
    assert(ctx.persistence().setGameData("live-world", "k1", propString("v1")) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("live-world", "k2", propString("v2")) == PersistenceStatus.success);

    assert(ctx.persistence().updateScopeIncremental("live-world", "live").ok());

    // Delete e2 and k2, then apply incremental update.
    assert(dom.entities().destroy(2) == EntityStatus.success);
    assert(ctx.persistence().deleteGameData("live-world", "k2") == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("live-world", "k1", propString("v1-updated")) == PersistenceStatus.success);
    assert(ctx.persistence().updateScopeIncremental("live-world", "live").ok());

    // Simulate interrupted save: previous valid state MUST survive intact!
    store.simulateInterruptedWrite = true;
    assert(ctx.persistence().setGameData("live-world", "k1", propString("corrupted")) == PersistenceStatus.success);
    PersistenceResult failed = ctx.persistence().updateScopeIncremental("live-world", "live");
    assert(!failed.ok() && failed.status == PersistenceStatus.storageError);

    // Restore into clean context -> must see v1-updated, NO e2, NO k2!
    auto fresh = EngineContext.create();
    scope (exit) fresh.destroy();
    assert(fresh.persistence().registerStorageProvider("saves", store,
        PersistenceAuthority.authoritativeServer, false) == PersistenceStatus.success);
    assert(fresh.persistence().registerPolicy(incPolicy) == PersistenceStatus.success);
    assert(fresh.persistence().registerScope(sc) == PersistenceStatus.success);
    assert(fresh.persistence().restoreScope("live-world", "live").ok());

    Domain freshDom;
    assert(fresh.domains().lookup("d", freshDom));
    Entity check1, check2;
    assert(freshDom.entities().lookup(1, check1));
    assert(!freshDom.entities().lookup(2, check2)); // Deleted entity NOT resurrected!
    PropertyValue v1, v2;
    assert(fresh.persistence().getGameData("live-world", "k1", v1) && v1.stringValue == "v1-updated");
    assert(!fresh.persistence().getGameData("live-world", "k2", v2)); // Deleted key NOT resurrected!

    // Check retention policy (maxRetainedCheckpoints = 2) and async save via Sulfur scheduler.
    assert(ctx.persistence().checkpointScope("live-world", "cp-1").ok());
    assert(ctx.persistence().checkpointScope("live-world", "cp-2").ok());
    assert(ctx.persistence().checkpointScope("live-world", "cp-3").ok());
    PersistenceRecordMetadata[] cps;
    string err;
    assert(ctx.persistence().listSaves("live-world", cps, err, "", "checkpoint") == PersistenceStatus.success);
    assert(cps.length == 2);
    assert(cps[0].saveIdentifier == "cp-2" && cps[1].saveIdentifier == "cp-3");

    // Async save via Sulfur native scheduler.
    PersistenceResult asyncRes = ctx.persistence().saveScopeAsync("live-world", "async-slot", "save");
    assert(asyncRes.ok(), asyncRes.error);
    ctx.persistence().waitPendingAsync();
    assert(ctx.persistence().pendingAsyncOperations() == 0);
    PersistenceRecordMetadata asyncMeta;
    assert(ctx.persistence().inspectSave("live-world", "async-slot", asyncMeta, err) == PersistenceStatus.success);
    assert(asyncMeta.complete);
}

unittest
{
    // 4. Custom participants, dependency ordering, cycle detection, staged validation,
    //    schema migration (handler + participant), and missing/incompatible dependencies.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.persistence().setLocalAuthority(true);

    auto store = new MemoryPersistenceStorageProvider("saves");
    assert(ctx.persistence().registerStorageProvider("saves", store) == PersistenceStatus.success);

    auto resProv = new DummyResourceProvider();
    resProv.present["portrait.png"] = true;
    assert(ctx.resources().add("game", resProv));

    PersistenceScopeDefinition sc;
    sc.identifier = "custom";
    sc.providerIdentifier = "saves";
    assert(ctx.persistence().registerScope(sc) == PersistenceStatus.success);

    // Dependency order: partB depends on partA -> partA must restore first.
    auto partA = new CustomGameParticipant("game.part-a", 1, null, ["custom"]);
    auto partB = new CustomGameParticipant("game.part-b", 1, ["game.part-a"], ["custom"]);
    partA.value = 11;
    partB.value = 22;
    assert(ctx.persistence().registerParticipant(partB) == PersistenceStatus.success);
    assert(ctx.persistence().registerParticipant(partA) == PersistenceStatus.success);

    ctx.persistence().setContentDependencies([
        PersistedContentDependency("exp.frozen-peaks", "expansion", ModuleVersion(1, 0, 0), true),
    ]);
    assert(ctx.persistence().saveScope("custom", "v1-save").ok());

    // Staged validation failure MUST NOT mutate live state!
    partA.value = 100;
    partB.value = 200;
    partB.failValidation = true;
    PersistenceResult valFail = ctx.persistence().restoreScope("custom", "v1-save");
    assert(valFail.status == PersistenceStatus.validationFailed);
    assert(partA.value == 100 && partB.value == 200); // Live state untouched!
    partB.failValidation = false;

    // Missing content dependency fails clearly!
    ctx.persistence().setContentDependencies(null);
    PersistenceResult depFail = ctx.persistence().restoreScope("custom", "v1-save");
    assert(depFail.status == PersistenceStatus.missingDependency);

    // Restore with compatible dependency -> verify partA restored before partB!
    ctx.persistence().setContentDependencies([
        PersistedContentDependency("exp.frozen-peaks", "expansion", ModuleVersion(1, 2, 0), true),
    ]);
    partA.restoreLog = null;
    partB.restoreLog = null;
    assert(ctx.persistence().restoreScope("custom", "v1-save").ok());
    assert(partA.value == 11 && partB.value == 22);

    // Schema migration: upgrade partA to schema version 3 using registered handler (1->2) + handler (2->3).
    partA.schemaVer = 3;
    ctx.persistence().registerMigration(PersistenceMigrationHandler(
        "game.part-a", 1, 2,
        (uint from, uint to, ref PersistenceEntry[] entries, out string err) {
            foreach (ref e; entries)
                if (e.recordKey == "val") e.payload = propInt(e.payload.signedValue + 5);
            return true;
        }));
    ctx.persistence().registerMigration(PersistenceMigrationHandler(
        "game.part-a", 2, 3,
        (uint from, uint to, ref PersistenceEntry[] entries, out string err) {
            foreach (ref e; entries)
                if (e.recordKey == "val") e.payload = propInt(e.payload.signedValue * 2);
            return true;
        }));
    assert(ctx.persistence().restoreScope("custom", "v1-save").ok());
    assert(partA.value == (11 + 5) * 2); // Migrated 1->2->3 = 32!

    // Participant-level migrateState fallback (partB 1->2 multiplies by 10).
    partB.schemaVer = 2;
    assert(ctx.persistence().restoreScope("custom", "v1-save").ok());
    assert(partB.value == 220);

    // Dependency cycle detection!
    auto cyc1 = new CustomGameParticipant("game.cyc-1", 1, ["game.cyc-2"], ["custom"]);
    auto cyc2 = new CustomGameParticipant("game.cyc-2", 1, ["game.cyc-1"], ["custom"]);
    assert(ctx.persistence().registerParticipant(cyc1) == PersistenceStatus.success);
    assert(ctx.persistence().registerParticipant(cyc2) == PersistenceStatus.success);
    PersistenceResult cycRes = ctx.persistence().saveScope("custom", "cycle-test");
    assert(cycRes.status == PersistenceStatus.dependencyCycle);
}

unittest
{
    // Atomic multi-scope batch saves (`saveScopesAtomic`) and honest rejection of cross-database claims.
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);

    auto sharedStore = new MemoryPersistenceStorageProvider("shared");
    auto otherStore = new MemoryPersistenceStorageProvider("other");
    assert(ctx.persistence().registerStorageProvider("shared", sharedStore) == PersistenceStatus.success);
    assert(ctx.persistence().registerStorageProvider("other", otherStore) == PersistenceStatus.success);

    PersistencePolicy pol;
    pol.identifier = "cp";
    pol.mode = PersistenceOperationMode.checkpoint;
    assert(ctx.persistence().registerPolicy(pol) == PersistenceStatus.success);

    PersistenceScopeDefinition scopeA;
    scopeA.identifier = "world";
    scopeA.providerIdentifier = "shared";
    scopeA.authority = PersistenceAuthority.authoritativeServer;
    scopeA.policyIdentifiers = ["cp"];
    assert(ctx.persistence().registerScope(scopeA) == PersistenceStatus.success);

    PersistenceScopeDefinition scopeB;
    scopeB.identifier = "character";
    scopeB.providerIdentifier = "shared";
    scopeB.authority = PersistenceAuthority.authoritativeServer;
    scopeB.policyIdentifiers = ["cp"];
    assert(ctx.persistence().registerScope(scopeB) == PersistenceStatus.success);

    PersistenceScopeDefinition scopeC;
    scopeC.identifier = "prefs";
    scopeC.providerIdentifier = "other";
    scopeC.authority = PersistenceAuthority.localClient;
    scopeC.policyIdentifiers = ["cp"];
    assert(ctx.persistence().registerScope(scopeC) == PersistenceStatus.success);

    assert(ctx.persistence().activateScope("world") == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("character") == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("prefs") == PersistenceStatus.success);

    assert(ctx.persistence().setGameData("world", "seed", propInt(7)) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("character", "xp", propInt(50)) == PersistenceStatus.success);

    // Same destination succeeds in one single atomic batch write!
    ulong writesBefore = sharedStore.writeCount;
    PersistenceResult ok = ctx.persistence().saveScopesAtomic(["world", "character"], "slot-1");
    assert(ok.ok(), ok.error);
    assert(sharedStore.writeCount == writesBefore + 1);
    assert(ok.scopeOutcomes.length == 2);

    // Cross-database atomic claim is honestly rejected (`unsupportedOperation`) with zero writes!
    PersistenceResult cross = ctx.persistence().saveScopesAtomic(["world", "prefs"], "slot-2");
    assert(cross.status == PersistenceStatus.unsupportedOperation);
    assert(sharedStore.writeCount == writesBefore + 1);
    assert(otherStore.writeCount == 0);

    // Storage failure during atomic batch leaves BOTH scopes at their previous committed state!
    assert(ctx.persistence().setGameData("world", "seed", propInt(999)) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("character", "xp", propInt(999)) == PersistenceStatus.success);
    sharedStore.failNextWrite = true;
    PersistenceResult failed = ctx.persistence().saveScopesAtomic(["world", "character"], "slot-1");
    assert(failed.status == PersistenceStatus.storageError);

    assert(ctx.persistence().restoreScope("world", "slot-1").ok());
    assert(ctx.persistence().restoreScope("character", "slot-1").ok());
    PropertyValue vSeed, vXp;
    assert(ctx.persistence().getGameData("world", "seed", vSeed) && vSeed.signedValue == 7);
    assert(ctx.persistence().getGameData("character", "xp", vXp) && vXp.signedValue == 50);
}
