// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence_migration_test;

import bluelava.core.component;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.persistence;
import bluelava.core.types;
import std.algorithm.searching : canFind;
import std.conv : to;

private alias Op = PersistenceMigrationOperationKind;

private @Component("test.hull") @SchemaVersion(1)
struct HullV1
{
    @Editable int length = 1;
    @Editable string paint = "none";
    @Editable int rust = 0;
}

private @Component("test.cargo")
struct Cargo
{
    @Editable int crates = 0;
}

/// What became of `test.hull` two versions later.
private @Component("test.boat-body") @SchemaVersion(3)
struct HullV3
{
    @Editable double size = 0;
    @Editable string color = "none";
    @Editable int masts = 0;
}

/// One run of a game with its own engine, against a store that outlives it.
private struct GameRun
{
    EngineContext engine;
    MemoryPersistenceStorageProvider store;

    PersistenceManager saves() { return engine.persistence(); }

    Domain domain(string identifier)
    {
        Domain found;
        return engine.domains().lookup(identifier, found) ? found : null;
    }

    PropertyValue data(string key)
    {
        PropertyValue value;
        return saves().getGameData("campaign", key, value) ? value : PropertyValue(PropertyValueKind.unsupported);
    }
}

private GameRun startGame(MemoryPersistenceStorageProvider store, uint saveVersion,
    PersistenceSaveMigration[] migrations = null, bool currentTypes = false)
{
    auto run = GameRun(EngineContext.create(), store);
    run.engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    run.saves().setLocalAuthority(true);
    if (currentTypes)
    {
        assert(run.engine.types().register!HullV3("test.game") == TypeRegistrationStatus.success);
    }
    else
    {
        assert(run.engine.types().register!HullV1("test.game") == TypeRegistrationStatus.success);
        assert(run.engine.types().register!Cargo("test.game") == TypeRegistrationStatus.success);
    }
    assert(run.saves().registerStorageProvider("saves", store, PersistenceAuthority.authoritativeServer,
        false) == PersistenceStatus.success);

    PersistenceManifestConfig config;
    PersistencePolicy policy;
    policy.identifier = "everything";
    policy.triggers = [PersistenceTriggerKind.lifecycleShutdown];
    config.policies = [policy];
    PersistenceScopeDefinition campaign;
    campaign.identifier = "campaign";
    campaign.providerIdentifier = "saves";
    campaign.policyIdentifiers = ["everything"];
    PersistenceScopeDefinition other = campaign;
    other.identifier = "other";
    config.scopes = [campaign, other];
    config.defaultActiveScopes = ["campaign"];
    config.saveVersion = saveVersion;
    config.migrations = migrations;
    string error;
    assert(run.saves().applyManifestConfig(config, error) == PersistenceStatus.success, error);
    return run;
}

/// Plays version 1 of the game up to a point worth saving.
private void playVersion1(ref GameRun run)
{
    Domain harbor, cellar;
    assert(run.engine.domains().create(DomainConfig("harbor", "harbor", "Test domain"), harbor) == DomainStatus.success);
    assert(run.engine.domains().create(DomainConfig("cellar", "cellar", "Test domain"), cellar) == DomainStatus.success);
    Entity keeper, boat, barrel;
    assert(harbor.entities().create(EntityConfig(1, "Keeper"), keeper) == EntityStatus.success);
    assert(harbor.entities().create(EntityConfig(7, "Boat"), boat) == EntityStatus.success);
    assert(cellar.entities().create(EntityConfig(2, "Barrel"), barrel) == EntityStatus.success);
    assert(harbor.components().attach!HullV1(7, HullV1(450, "red", 9)) == ComponentStatus.success);
    assert(harbor.components().attach!Cargo(7, Cargo(3)) == ComponentStatus.success);
    assert(harbor.entities().addRelationship(1, "owns", boat.reference()) == EntityStatus.success);
    foreach (key, value; ["coins": propInt(120), "season": propString("winter"), "script.keeper.visits": propInt(3),
        "script.keeper.errand": propString("lamp")])
    {
        assert(run.saves().setGameData("campaign", key, value) == PersistenceStatus.success);
    }
}

private PersistenceMigrationOperation rename(Op kind, string from, string to, string component = null,
    string script = null)
{
    PersistenceMigrationOperation op;
    op.kind = kind;
    op.from = from;
    op.to = to;
    op.component = component;
    op.script = script;
    return op;
}

private PersistenceMigrationOperation change(Op kind, string name, string component = null,
    PropertyValue value = PropertyValue(PropertyValueKind.unsupported), string script = null)
{
    PersistenceMigrationOperation op;
    op.kind = kind;
    op.name = name;
    op.component = component;
    op.value = value;
    op.script = script;
    return op;
}

private PersistenceSaveMigration[] gameMigrations()
{
    auto larger = change(Op.scaleProperty, "length", "test.hull");
    larger.factor = 1.5;
    auto richer = change(Op.scaleData, "coins");
    richer.factor = 2;
    richer.offset = 1;
    auto upgrade = change(Op.upgradeComponent, "test.boat-body");
    upgrade.schemaVersion = 3;
    auto elsewhere = change(Op.removeData, "money");
    elsewhere.scopeIdentifier = "other";

    return [
        PersistenceSaveMigration(1, 2, [
            larger,
            change(Op.removeProperty, "rust", "test.hull"),
            rename(Op.renameProperty, "paint", "color", "test.hull"),
            change(Op.addProperty, "masts", "test.hull", propInt(1)),
            change(Op.setProperty, "color", "test.hull", propString("blue")),
            change(Op.removeComponent, "test.cargo"),
            richer,
            rename(Op.renameData, "coins", "money"),
            change(Op.removeData, "season"),
        ], true),
        PersistenceSaveMigration(2, 3, [
            rename(Op.renameComponent, "test.hull", "test.boat-body"),
            upgrade,
            rename(Op.renameDomain, "harbor", "bay"),
            change(Op.removeDomain, "cellar"),
            rename(Op.renameScript, "keeper", "harbormaster"),
            change(Op.setData, "errand", null, propString("rope"), "harbormaster"),
            change(Op.addData, "reputation", null, propInt(10)),
            change(Op.addData, "money", null, propInt(-1)),
            elsewhere,
        ]),
    ];
}

/// The part of the step to version 2 that needs code: metres, as a fraction.
private bool lengthInMetres(ref PersistenceSnapshot snapshot, out string error)
{
    foreach (ref entry; snapshot.entries)
    {
        if (propMapString(entry.payload, "typeIdentifier") != "test.hull")
        {
            continue;
        }
        PropertyMapEntry[] fields;
        foreach (ref field; entry.payload.mapValue)
        {
            PropertyValue value = clonePropertyValue(field.value);
            if (field.key == "properties")
            {
                PropertyMapEntry[] properties;
                foreach (ref property; value.mapValue)
                {
                    properties ~= property.key == "length"
                        ? PropertyMapEntry("size", propFloat(property.value.signedValue / 100.0)) : property;
                }
                value = propMap(properties);
            }
            fields ~= PropertyMapEntry(field.key, value);
        }
        entry.payload = propMap(fields);
    }
    return true;
}

private bool delegate(ref PersistenceSnapshot, out string) step(
    bool function(ref PersistenceSnapshot, out string) migrate)
{
    import std.functional : toDelegate;
    return toDelegate(migrate);
}

private PersistenceSnapshot stored(MemoryPersistenceStorageProvider store, string save)
{
    PersistenceSnapshot snapshot;
    string error;
    assert(store.readSnapshot("campaign", "", save, snapshot, error) == PersistenceStatus.success, error);
    return snapshot;
}

/// Unused fields of a value are not numbers, which `==` never finds equal.
private bool same(const PersistenceSnapshot a, const PersistenceSnapshot b)
{
    return a.to!string == b.to!string;
}

/// The store with a version 1 save named `evening`.
private MemoryPersistenceStorageProvider version1Store()
{
    auto store = new MemoryPersistenceStorageProvider("saves");
    auto run = startGame(store, 0);
    scope (exit) run.engine.destroy();
    playVersion1(run);
    auto saved = run.saves().saveScope("campaign", "evening");
    assert(saved.ok(), saved.error);
    assert(stored(store, "evening").metadata.saveVersion == 1);
    return store;
}

unittest
{
    // A current save comes back in a new process with the same identifiers, relationships and script state.
    auto store = new MemoryPersistenceStorageProvider("saves");
    {
        auto run = startGame(store, 4);
        scope (exit) run.engine.destroy();
        playVersion1(run);
        assert(run.saves().saveScope("campaign", "evening").ok());
    }
    assert(stored(store, "evening").metadata.saveVersion == 4);

    auto run = startGame(store, 4);
    scope (exit) run.engine.destroy();
    auto restored = run.saves().restoreScope("campaign", "evening");
    assert(restored.ok(), restored.error);
    auto harbor = run.domain("harbor");
    assert(harbor.entities().count() == 2);
    Entity keeper, boat, barrel;
    assert(harbor.entities().lookup(1, keeper) && keeper.name() == "Keeper");
    assert(harbor.entities().lookup(7, boat) && boat.name() == "Boat");
    assert(run.domain("cellar").entities().lookup(2, barrel));
    assert(keeper.related("owns") == [boat.reference()]);
    assert(*harbor.components().get!HullV1(7) == HullV1(450, "red", 9));
    assert(harbor.components().get!Cargo(7).crates == 3);
    assert(run.data("script.keeper.visits").signedValue == 3);

    // An entity created after the load does not take the identifier of a saved one.
    Entity gull;
    assert(harbor.entities().create(EntityConfig(0, "Gull"), gull) == EntityStatus.success);
    assert(gull.id() != 1 && gull.id() != 7);
}

unittest
{
    // A save two versions old passes through both steps in order, and the stored save stays as it was.
    auto store = version1Store();
    auto original = stored(store, "evening");

    auto run = startGame(store, 3, gameMigrations(), true);
    scope (exit) run.engine.destroy();
    assert(run.saves().registerSaveMigration(1, step(&lengthInMetres)) == PersistenceStatus.success);
    assert(run.saves().registerSaveMigration(1, step(&lengthInMetres)) ==
        PersistenceStatus.invalidConfiguration);

    PreparedRestore prepared;
    assert(run.saves().prepareRestore("campaign", "evening", prepared).ok());
    assert(prepared.isMigrated() && prepared.storedSaveVersion() == 1);
    assert(run.domain("bay") is null, "preparing a save must not change the game");
    auto restored = run.saves().restorePrepared(prepared);
    assert(restored.ok(), restored.error);

    auto bay = run.domain("bay");
    assert(bay !is null && run.domain("harbor") is null && run.domain("cellar") is null);
    Entity keeper, boat;
    assert(bay.entities().lookup(1, keeper) && bay.entities().lookup(7, boat));
    assert(keeper.related("owns") == [boat.reference()]);
    assert(*bay.components().get!HullV3(7) == HullV3(6.75, "blue", 1));
    assert(run.data("money").signedValue == 241);
    assert(run.data("coins").kind == PropertyValueKind.unsupported);
    assert(run.data("season").kind == PropertyValueKind.unsupported);
    assert(run.data("reputation").signedValue == 10);
    assert(run.data("script.harbormaster.visits").signedValue == 3);
    assert(run.data("script.harbormaster.errand").stringValue == "rope");
    assert(run.data("script.keeper.visits").kind == PropertyValueKind.unsupported);
    assert(same(stored(store, "evening"), original));

    // The next save has the current version and loads without a migration.
    assert(run.saves().saveScope("campaign", "morning").ok());
    assert(stored(store, "morning").metadata.saveVersion == 3);
    assert(run.saves().prepareRestore("campaign", "morning", prepared).ok());
    assert(!prepared.isMigrated());

    // The game that wrote version 1 reports the newer save, and neither loads nor overwrites it.
    auto old = startGame(store, 0);
    scope (exit) old.engine.destroy();
    auto refused = old.saves().restoreScope("campaign", "morning");
    assert(refused.status == PersistenceStatus.incompatibleVersion);
    assert(refused.error.canFind("newer version of the game"), refused.error);
    auto newer = stored(store, "morning");
    assert(old.saves().saveScope("campaign", "morning").status == PersistenceStatus.incompatibleVersion);
    assert(old.saves().updateScopeIncremental("campaign", "morning").status ==
        PersistenceStatus.incompatibleVersion);
    assert(same(stored(store, "morning"), newer));
}

unittest
{
    // A migration that is missing or fails names the step. The game and the stored save keep their state.
    auto store = version1Store();
    auto original = stored(store, "evening");

    void rejects(PersistenceSaveMigration[] migrations, PersistenceSaveMigrationFn code,
        PersistenceStatus status, string[] reasons...)
    {
        auto run = startGame(store, 3, migrations, true);
        scope (exit) run.engine.destroy();
        if (code !is null)
        {
            assert(run.saves().registerSaveMigration(1, code) == PersistenceStatus.success);
        }
        Domain lobby;
        assert(run.engine.domains().create(DomainConfig("lobby", "lobby", "Test domain"), lobby) == DomainStatus.success);
        assert(run.saves().setGameData("campaign", "money", propInt(5)) == PersistenceStatus.success);
        foreach (result; [run.saves().restoreScope("campaign", "evening"),
            run.saves().upgradeSave("campaign", "evening")])
        {
            assert(result.status == status, result.error);
            foreach (reason; reasons)
            {
                assert(result.error.canFind(reason), result.error);
            }
        }
        assert(run.engine.domains().count() == 1 && run.domain("lobby") is lobby);
        assert(run.data("money").signedValue == 5);
        assert(same(stored(store, "evening"), original));
    }

    auto complete = gameMigrations();
    rejects(complete[1 .. $], null, PersistenceStatus.missingMigration, "save version 1 to 2 is missing");
    rejects(complete, null, PersistenceStatus.missingMigration, "save version 1 to 2 needs code");
    rejects(complete, (ref PersistenceSnapshot snapshot, out string error) {
        snapshot.entries = null;
        error = "the hull is gone";
        return false;
    }, PersistenceStatus.migrationFailed, "save version 1 to 2", "the hull is gone");
    rejects(complete, delegate bool(ref PersistenceSnapshot snapshot, out string error) {
        throw new Exception("out of paint");
    }, PersistenceStatus.migrationFailed, "save version 1 to 2", "out of paint");

    // An operation that does not fit the saved state.
    auto clash = gameMigrations();
    clash[1].operations ~= rename(Op.renameData, "money", "reputation");
    rejects(clash, step(&lengthInMetres), PersistenceStatus.migrationFailed, "save version 2 to 3",
        "operation 10", "already has that data");
    auto text = gameMigrations();
    text[0].operations = [change(Op.scaleData, "season")];
    rejects(text, step(&lengthInMetres), PersistenceStatus.migrationFailed, "not a number");

    // A result that the current game cannot hold.
    auto broken = gameMigrations();
    broken[1].operations ~= change(Op.setProperty, "masts", "test.boat-body", propString("two"));
    rejects(broken, step(&lengthInMetres), PersistenceStatus.validationFailed, "masts");
}

unittest
{
    // `upgradeSave` replaces the stored save in one write, and an interrupted one leaves the original.
    auto store = version1Store();
    auto original = stored(store, "evening");
    auto run = startGame(store, 3, gameMigrations(), true);
    scope (exit) run.engine.destroy();
    assert(run.saves().registerSaveMigration(1, step(&lengthInMetres)) == PersistenceStatus.success);

    store.simulateInterruptedWrite = true;
    assert(run.saves().upgradeSave("campaign", "evening").status == PersistenceStatus.storageError);
    store.simulateInterruptedWrite = false;
    assert(same(stored(store, "evening"), original));

    auto upgraded = run.saves().upgradeSave("campaign", "evening");
    assert(upgraded.ok(), upgraded.error);
    assert(run.engine.domains().count() == 0);
    auto snapshot = stored(store, "evening");
    assert(snapshot.metadata.saveVersion == 3);
    assert(snapshot.metadata.createdUnixSeconds == original.metadata.createdUnixSeconds);
    assert(run.saves().restoreScope("campaign", "evening").ok());
    assert(run.data("money").signedValue == 241);

    // An interrupted save keeps the previous one.
    assert(run.saves().setGameData("campaign", "money", propInt(1)) == PersistenceStatus.success);
    store.simulateInterruptedWrite = true;
    assert(!run.saves().saveScope("campaign", "evening").ok());
    store.simulateInterruptedWrite = false;
    assert(same(stored(store, "evening"), snapshot));
    assert(run.saves().restoreScope("campaign", "evening").ok());
    assert(run.data("money").signedValue == 241);
}

unittest
{
    // Changes added to an older save migrate it as a whole, and changes of a failed write are not lost.
    auto store = version1Store();
    auto original = stored(store, "evening");
    auto run = startGame(store, 3, gameMigrations(), true);
    scope (exit) run.engine.destroy();
    assert(run.saves().registerSaveMigration(1, step(&lengthInMetres)) == PersistenceStatus.success);
    assert(run.saves().restoreScope("campaign", "evening").ok());

    assert(run.saves().setGameData("campaign", "weather", propString("fog")) == PersistenceStatus.success);
    store.simulateInterruptedWrite = true;
    assert(!run.saves().updateScopeIncremental("campaign", "evening").ok());
    store.simulateInterruptedWrite = false;
    assert(same(stored(store, "evening"), original));

    auto updated = run.saves().updateScopeIncremental("campaign", "evening");
    assert(updated.ok(), updated.error);
    assert(stored(store, "evening").metadata.saveVersion == 3);

    // The same once the save is current, when only the changes are written.
    assert(run.saves().setGameData("campaign", "tide", propString("low")) == PersistenceStatus.success);
    store.simulateInterruptedWrite = true;
    assert(!run.saves().updateScopeIncremental("campaign", "evening").ok());
    store.simulateInterruptedWrite = false;
    assert(run.saves().updateScopeIncremental("campaign", "evening").ok());

    auto next = startGame(store, 3, gameMigrations(), true);
    scope (exit) next.engine.destroy();
    auto restored = next.saves().restoreScope("campaign", "evening");
    assert(restored.ok(), restored.error);
    assert(next.data("weather").stringValue == "fog");
    assert(next.data("tide").stringValue == "low");
    assert(next.data("money").signedValue == 241);
    assert(next.domain("bay").components().get!HullV3(7).size == 6.75);
}

unittest
{
    // Saves written on shutdown do not replace one that a newer game wrote under the same name.
    auto store = new MemoryPersistenceStorageProvider("saves");
    {
        auto current = startGame(store, 2);
        scope (exit) current.engine.destroy();
        assert(current.saves().executeTrigger(PersistenceTriggerKind.lifecycleShutdown).ok());
    }
    auto newer = stored(store, "shutdown");
    auto old = startGame(store, 1);
    scope (exit) old.engine.destroy();
    auto saved = old.saves().executeTrigger(PersistenceTriggerKind.lifecycleShutdown);
    assert(saved.ok(), saved.error);
    assert(same(stored(store, "shutdown"), newer));
    assert(stored(store, "shutdown-2").metadata.saveVersion == 1);
}

unittest
{
    // A component type that changes its own version brings its own migration, or the save reports it.
    auto store = version1Store();
    PersistenceSaveMigration[] migrations = [PersistenceSaveMigration(1, 2, [
        rename(Op.renameComponent, "test.hull", "test.boat-body"),
        change(Op.removeComponent, "test.cargo"),
        change(Op.removeProperty, "length", "test.boat-body"),
        change(Op.removeProperty, "rust", "test.boat-body"),
    ])];
    auto run = startGame(store, 2, migrations, true);
    scope (exit) run.engine.destroy();
    auto refused = run.saves().restoreScope("campaign", "evening");
    assert(refused.status == PersistenceStatus.missingMigration, refused.error);
    assert(refused.error.canFind("test.boat-body"), refused.error);

    run.saves().registerMigration(PersistenceMigrationHandler("test.boat-body", 1, 3,
        (uint from, uint to, ref PersistenceEntry[] entries, out string error) {
            foreach (ref entry; entries)
            {
                PersistenceSnapshot one;
                one.entries = [entry];
                if (!applyMigrationOperation(one, rename(Op.renameProperty, "paint", "color", "test.boat-body"),
                    error))
                {
                    return false;
                }
                entry = one.entries[0];
            }
            return true;
        }));
    auto restored = run.saves().restoreScope("campaign", "evening");
    assert(restored.ok(), restored.error);
    assert(run.domain("harbor").components().get!HullV3(7).color == "red");
}

unittest
{
    // Resources that were renamed or removed, in entities, scripts and the list of requirements.
    PersistenceSnapshot snapshot;
    snapshot.metadata.requiredResources = ["pier", "game://@script:keeper", "crate"];
    snapshot.entries = [
        PersistenceEntry(coreEntitiesParticipantId, "entity:harbor:1", 1, false, propMap([
            PropertyMapEntry("definitionId", propString("pier")),
            PropertyMapEntry("name", propString("pier")),
            PropertyMapEntry("scripts", propArray([propString("game://@script:keeper")])),
        ])),
        PersistenceEntry(coreEntitiesParticipantId, "entity:harbor:2", 1, false, propMap([
            PropertyMapEntry("definitionId", propString("crate")),
        ])),
    ];
    string error;
    foreach (op; [rename(Op.renameResource, "pier", "quay"),
        rename(Op.renameResource, "game://@script:keeper", "game://@script:master"),
        change(Op.removeResource, "crate")])
    {
        assert(applyMigrationOperation(snapshot, op, error), error);
    }
    assert(snapshot.metadata.requiredResources == ["quay", "game://@script:master"]);
    assert(propMapString(snapshot.entries[0].payload, "definitionId") == "quay");
    assert(propMapString(snapshot.entries[0].payload, "name") == "pier");
    assert(propMapString(snapshot.entries[1].payload, "definitionId") == "");
    PropertyValue scripts;
    assert(propMapGet(snapshot.entries[0].payload, "scripts", scripts));
    assert(scripts.arrayValue[0].stringValue == "game://@script:master");

    // Migrations must be ordered, without gaps, and lead to the declared version.
    assert(validateSaveMigrations(3, gameMigrations(), error), error);
    assert(!validateSaveMigrations(4, gameMigrations(), error) && error.canFind("saveVersion is 4"));
    auto gap = gameMigrations();
    gap[1].fromVersion = 3;
    gap[1].toVersion = 4;
    assert(!validateSaveMigrations(4, gap, error) && error.canFind("does not follow"));
    assert(!validateSaveMigrations(3, [PersistenceSaveMigration(1, 3)], error));
    assert(!validateSaveMigrations(2, [PersistenceSaveMigration(1, 2, [change(Op.setData, "")])], error));
}
