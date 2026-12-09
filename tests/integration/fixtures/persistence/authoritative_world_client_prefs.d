// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Representative Example 2: Authoritative world persistence with independent
/// client preferences. Demonstrates server-owned authoritative world state,
/// client-owned local presentation preferences, enforcement preventing clients
/// from overwriting authoritative state, and single-player local authority.
module tests.integration.fixtures.persistence.authoritative_world_client_prefs;

import bluelava.core;
import bluelava.wardrobe;
import std.file : mkdirRecurse, rmdirRecurse, tempDir;
import std.path : buildPath;
import std.stdio : writeln;
import std.uuid : randomUUID;

bool runAuthoritativeWorldAndClientPrefsExample(string dir)
{
    string serverDb = buildPath(dir, "server_world.wdb");
    string clientDb = buildPath(dir, "client_prefs.wdb");
    string err;

    PersistenceScopeDefinition worldScope;
    worldScope.identifier = "world-state";
    worldScope.providerIdentifier = "server-store";
    worldScope.authority = PersistenceAuthority.authoritativeServer;
    worldScope.allowClientWrite = false;

    PersistenceScopeDefinition prefsScope;
    prefsScope.identifier = "client-preferences";
    prefsScope.providerIdentifier = "client-store";
    prefsScope.authority = PersistenceAuthority.localClient;

    // 1. Dedicated server writes authoritative persistent world state incrementally.
    {
        auto serverCtx = EngineContext.create();
        scope (exit) serverCtx.destroy();
        serverCtx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.server);

        WardrobePersistenceStorageProvider srvStore;
        if (!openPersistenceDatabase(serverDb, PersistenceAccessMode.readWrite, "server-store", srvStore, err))
            return false;
        if (serverCtx.persistence().registerStorageProvider("server-store", srvStore,
                PersistenceAuthority.authoritativeServer) != PersistenceStatus.success)
            return false;

        PersistencePolicy serverPolicy;
        serverPolicy.identifier = "server-incremental";
        serverPolicy.mode = PersistenceOperationMode.incremental;
        if (serverCtx.persistence().registerPolicy(serverPolicy) != PersistenceStatus.success)
            return false;

        worldScope.policyIdentifiers = ["server-incremental"];
        if (serverCtx.persistence().registerScope(worldScope) != PersistenceStatus.success)
            return false;
        if (serverCtx.persistence().activateScope("world-state", "shard-01") != PersistenceStatus.success)
            return false;

        if (serverCtx.persistence().setGameData("world-state", "economyGoldSupply", propInt(1_500_000)) !=
            PersistenceStatus.success)
            return false;
        if (!serverCtx.persistence().updateScopeIncremental("world-state", "live").ok())
            return false;
    }

    // 2. Multiplayer client (localAuthority = false) can persist local presentation preferences,
    //    but is strictly blocked from modifying authoritative server state!
    {
        auto clientCtx = EngineContext.create();
        scope (exit) clientCtx.destroy();
        clientCtx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
        clientCtx.persistence().setLocalAuthority(false);

        WardrobePersistenceStorageProvider cliStore;
        if (!openPersistenceDatabase(clientDb, PersistenceAccessMode.readWrite, "client-store", cliStore, err))
            return false;
        if (clientCtx.persistence().registerStorageProvider("client-store", cliStore,
                PersistenceAuthority.localClient) != PersistenceStatus.success)
            return false;

        if (clientCtx.persistence().registerScope(worldScope) != PersistenceStatus.success)
            return false;
        if (clientCtx.persistence().registerScope(prefsScope) != PersistenceStatus.success)
            return false;
        if (clientCtx.persistence().activateScope("client-preferences", "user-42") != PersistenceStatus.success)
            return false;

        // Client attempt to mutate authoritative scope MUST fail!
        if (clientCtx.persistence().setGameData("world-state", "economyGoldSupply", propInt(999_999_999)) !=
            PersistenceStatus.authorityViolation)
            return false;
        if (clientCtx.persistence().saveScope("world-state", "live").status !=
            PersistenceStatus.authorityViolation)
            return false;

        // Client local preferences succeed independently.
        if (clientCtx.persistence().setGameData("client-preferences", "hudScale", propFloat(1.25)) !=
            PersistenceStatus.success)
            return false;
        if (clientCtx.persistence().setGameData("client-preferences", "subtitleLanguage", propString("en")) !=
            PersistenceStatus.success)
            return false;
        if (!clientCtx.persistence().saveScope("client-preferences", "local").ok())
            return false;
    }

    // 3. Single-player context (client + localAuthority = true) can restore and manage BOTH scopes.
    {
        auto spCtx = EngineContext.create();
        scope (exit) spCtx.destroy();
        spCtx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
        spCtx.persistence().setLocalAuthority(true);

        WardrobePersistenceStorageProvider srvStore, cliStore;
        if (!openPersistenceDatabase(serverDb, PersistenceAccessMode.readWrite, "server-store", srvStore, err))
            return false;
        if (!openPersistenceDatabase(clientDb, PersistenceAccessMode.readWrite, "client-store", cliStore, err))
            return false;
        if (spCtx.persistence().registerStorageProvider("server-store", srvStore,
                PersistenceAuthority.authoritativeServer) != PersistenceStatus.success)
            return false;
        if (spCtx.persistence().registerStorageProvider("client-store", cliStore,
                PersistenceAuthority.localClient) != PersistenceStatus.success)
            return false;

        if (spCtx.persistence().registerScope(worldScope) != PersistenceStatus.success)
            return false;
        if (spCtx.persistence().registerScope(prefsScope) != PersistenceStatus.success)
            return false;
        if (spCtx.persistence().activateScope("world-state", "shard-01") != PersistenceStatus.success)
            return false;
        if (spCtx.persistence().activateScope("client-preferences", "user-42") != PersistenceStatus.success)
            return false;

        if (!spCtx.persistence().restoreScope("world-state", "live").ok())
            return false;
        if (!spCtx.persistence().restoreScope("client-preferences", "local").ok())
            return false;

        PropertyValue gold, hud;
        if (!spCtx.persistence().getGameData("world-state", "economyGoldSupply", gold) ||
            gold.signedValue != 1_500_000)
            return false;
        if (!spCtx.persistence().getGameData("client-preferences", "hudScale", hud) ||
            hud.floatingValue != 1.25)
            return false;
    }

    return true;
}

version (unittest)
{
    unittest
    {
        string dir = buildPath(tempDir(), "bluelava-ex-auth-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        scope (exit) rmdirRecurse(dir);
        assert(runAuthoritativeWorldAndClientPrefsExample(dir));
    }
}
else
{
    int main()
    {
        string dir = buildPath(tempDir(), "bluelava-ex-auth-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        scope (exit) rmdirRecurse(dir);
        bool ok = runAuthoritativeWorldAndClientPrefsExample(dir);
        writeln("authoritative_world_client_prefs: ", ok ? "PASS" : "FAIL");
        return ok ? 0 : 1;
    }
}
