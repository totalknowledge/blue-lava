// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Representative Example 1: Single-player game with traditional named saves,
/// save slots, autosaves with retention, entity/component/relationship state,
/// and embedded Wardrobe storage.
module tests.integration.fixtures.persistence.single_player_saves;

import bluelava.core;
import bluelava.wardrobe;
import std.file : mkdirRecurse, rmdirRecurse, tempDir;
import std.path : buildPath;
import std.stdio : writeln;
import std.uuid : randomUUID;

@Component("example.rpg.character")
struct CharacterComponent
{
    @Editable @Persistent string characterName = "Traveler";
    @Editable @Persistent int level = 1;
    @Editable @Persistent int health = 100;
    @Editable @Transient int frameDamagePreview = 0;
}

bool runSinglePlayerSavesExample(string saveDir)
{
    string saveDb = buildPath(saveDir, "single_player_saves.wdb");
    string err;

    // Session 1: Create game world, progress hero, write named save + autosaves.
    {
        auto ctx = EngineContext.create();
        scope (exit) ctx.destroy();
        ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
        ctx.persistence().setLocalAuthority(true); // Single-player local authority.

        if (ctx.types().register!CharacterComponent("example.rpg") != TypeRegistrationStatus.success)
            return false;

        WardrobePersistenceStorageProvider store;
        if (!openPersistenceDatabase(saveDb, PersistenceAccessMode.readWrite, "saves", store, err))
            return false;
        if (ctx.persistence().registerStorageProvider("saves", store) != PersistenceStatus.success)
            return false;

        PersistencePolicy savePolicy;
        savePolicy.identifier = "campaign-policy";
        savePolicy.mode = PersistenceOperationMode.checkpoint;
        savePolicy.maxRetainedAutosaves = 2;
        if (ctx.persistence().registerPolicy(savePolicy) != PersistenceStatus.success)
            return false;

        PersistenceScopeDefinition campaignScope;
        campaignScope.identifier = "campaign";
        campaignScope.displayName = "Single-Player Campaign";
        campaignScope.providerIdentifier = "saves";
        campaignScope.authority = PersistenceAuthority.authoritativeServer;
        campaignScope.policyIdentifiers = ["campaign-policy"];
        if (ctx.persistence().registerScope(campaignScope) != PersistenceStatus.success)
            return false;
        if (ctx.persistence().activateScope("campaign", "hero-run-1") != PersistenceStatus.success)
            return false;

        DomainConfig worldCfg;
        worldCfg.identifier = "overworld";
        worldCfg.name = "Overworld";
        worldCfg.description = "Single-player campaign world";
        worldCfg.stepMode = DomainStepMode.fixed;
        worldCfg.fixedDeltaNanoseconds = 16_666_667;
        worldCfg.maxElapsedNanoseconds = 100_000_000;
        worldCfg.maxFixedSteps = 4;
        Domain world;
        if (ctx.domains().create(worldCfg, world) != DomainStatus.success)
            return false;

        Entity hero, companion;
        if (world.entities().create(EntityConfig(1, "Hero"), hero) != EntityStatus.success)
            return false;
        if (world.entities().create(EntityConfig(2, "Companion"), companion) != EntityStatus.success)
            return false;
        if (world.entities().addRelationship(1, "party_member", companion.reference()) != EntityStatus.success)
            return false;

        CharacterComponent heroData;
        heroData.characterName = "Aria";
        heroData.level = 5;
        heroData.health = 82;
        heroData.frameDamagePreview = 99;
        if (world.components().attach!CharacterComponent(1, heroData) != ComponentStatus.success)
            return false;

        if (ctx.persistence().setGameData("campaign", "currentQuest", propString("Cross the Caldera")) !=
            PersistenceStatus.success)
            return false;

        // Named manual save slot.
        if (!ctx.persistence().saveScope("campaign", "slot-1", "slot", "", "Before Boss").ok())
            return false;

        // Three autosaves -> retention policy keeps the latest 2!
        foreach (i; 1 .. 4)
        {
            world.components().get!CharacterComponent(1).level = 5 + i;
            if (!ctx.persistence().saveScope("campaign", "auto-" ~ cast(char)('0' + i), "autosave").ok())
                return false;
        }

        PersistenceRecordMetadata[] autosaves;
        if (ctx.persistence().listSaves("campaign", autosaves, err, "hero-run-1", "autosave") !=
            PersistenceStatus.success)
            return false;
        if (autosaves.length != 2)
            return false;
    }

    // Session 2: Fresh EngineContext restores named manual save "slot-1" from Wardrobe.
    {
        auto ctx = EngineContext.create();
        scope (exit) ctx.destroy();
        ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
        ctx.persistence().setLocalAuthority(true);

        if (ctx.types().register!CharacterComponent("example.rpg") != TypeRegistrationStatus.success)
            return false;

        WardrobePersistenceStorageProvider store;
        if (!openPersistenceDatabase(saveDb, PersistenceAccessMode.readWrite, "saves", store, err))
            return false;
        if (ctx.persistence().registerStorageProvider("saves", store) != PersistenceStatus.success)
            return false;

        PersistenceScopeDefinition campaignScope;
        campaignScope.identifier = "campaign";
        campaignScope.providerIdentifier = "saves";
        campaignScope.authority = PersistenceAuthority.authoritativeServer;
        if (ctx.persistence().registerScope(campaignScope) != PersistenceStatus.success)
            return false;
        if (ctx.persistence().activateScope("campaign", "hero-run-1") != PersistenceStatus.success)
            return false;

        if (!ctx.persistence().restoreScope("campaign", "slot-1").ok())
            return false;

        Domain world;
        if (!ctx.domains().lookup("overworld", world))
            return false;
        Entity hero;
        if (!world.entities().lookup(1, hero))
            return false;
        if (hero.related("party_member").length != 1)
            return false;
        auto restored = world.components().get!CharacterComponent(1);
        if (restored is null || restored.characterName != "Aria" ||
            restored.level != 5 || restored.health != 82 || restored.frameDamagePreview != 0)
            return false;

        PropertyValue quest;
        if (!ctx.persistence().getGameData("campaign", "currentQuest", quest) ||
            quest.stringValue != "Cross the Caldera")
            return false;
    }

    return true;
}

version (unittest)
{
    unittest
    {
        string dir = buildPath(tempDir(), "bluelava-ex-sp-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        scope (exit) rmdirRecurse(dir);
        assert(runSinglePlayerSavesExample(dir));
    }
}
else
{
    int main()
    {
        string dir = buildPath(tempDir(), "bluelava-ex-sp-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        scope (exit) rmdirRecurse(dir);
        bool ok = runSinglePlayerSavesExample(dir);
        writeln("single_player_saves: ", ok ? "PASS" : "FAIL");
        return ok ? 0 : 1;
    }
}
