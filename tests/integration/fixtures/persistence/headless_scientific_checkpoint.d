// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Representative Example 3: Headless scientific simulation with selective
/// checkpointing. Uses no Graphics, Window, Input, or UI modules; persists
/// DomainConfig (including maxElapsedNanoseconds and maxFixedSteps), selective
/// scientific field outputs as native BSON binary, and resumes deterministically.
module tests.integration.fixtures.persistence.headless_scientific_checkpoint;

import bluelava.core;
import bluelava.wardrobe;
import std.file : mkdirRecurse, rmdirRecurse, tempDir;
import std.math : abs;
import std.path : buildPath;
import std.stdio : writeln;
import std.uuid : randomUUID;

/// Custom scientific solver participant persisting selected double-precision grid state
/// in native binary form while excluding scratch buffers.
private final class ThermalGridParticipant : PersistenceParticipant
{
    double[] temperatures;
    double[] scratchBuffer; // Transient: never persisted.
    ulong stepIndex = 0;

    this(size_t cells)
    {
        temperatures = new double[cells];
        scratchBuffer = new double[cells];
        foreach (i; 0 .. cells)
        {
            temperatures[i] = i == 0 ? 100.0 : 20.0;
        }
    }

    void diffuseStep(double alpha)
    {
        scratchBuffer[] = temperatures[];
        for (size_t i = 1; i + 1 < temperatures.length; ++i)
        {
            scratchBuffer[i] = temperatures[i] +
                alpha * (temperatures[i - 1] - 2.0 * temperatures[i] + temperatures[i + 1]);
        }
        temperatures[] = scratchBuffer[];
        ++stepIndex;
    }

    override string participantIdentifier() const { return "science.thermal-grid"; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return ["experiment"]; }
    override string[] restoreDependencies() const { return [coreDomainsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        auto rawBytes = cast(const(ubyte)[]) temperatures;
        entries = [
            PersistenceEntry(participantIdentifier(), "grid:state", persistenceSchemaVersion(), false,
                propMap([
                    PropertyMapEntry("stepIndex", propUint(stepIndex)),
                    PropertyMapEntry("cellCount", propUint(temperatures.length)),
                    PropertyMapEntry("fieldBytes", propBytes(rawBytes)),
                ])),
        ];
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
        foreach (ref e; entries)
        {
            if (e.recordKey == "grid:state")
            {
                ulong count = propMapUint(e.payload, "cellCount", 0);
                PropertyValue bytes;
                if (count == 0 || !propMapGet(e.payload, "fieldBytes", bytes) ||
                    bytes.kind != PropertyValueKind.bytes ||
                    bytes.bytesValue.length != count * double.sizeof)
                {
                    error = "Corrupted thermal grid checkpoint";
                    return PersistenceStatus.corruptedData;
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref e; entries)
        {
            if (e.recordKey == "grid:state")
            {
                stepIndex = propMapUint(e.payload, "stepIndex", 0);
                size_t count = cast(size_t) propMapUint(e.payload, "cellCount", 0);
                PropertyValue bytes;
                propMapGet(e.payload, "fieldBytes", bytes);
                temperatures = new double[count];
                scratchBuffer = new double[count];
                (cast(ubyte[]) temperatures)[] = bytes.bytesValue[];
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context, out string error)
    {
        scratchBuffer[] = 0.0;
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources() {}
}

bool runHeadlessScientificCheckpointExample(string dir)
{
    string checkpointDb = buildPath(dir, "thermal_run.wdb");
    string err;
    double[] expectedAfter10;

    // 1. Run headless simulation for 5 steps, checkpoint to Wardrobe, continue 5 more steps as reference.
    {
        auto ctx = EngineContext.create();
        scope (exit) ctx.destroy();
        ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
        ctx.persistence().setLocalAuthority(true);

        WardrobePersistenceStorageProvider store;
        if (!openPersistenceDatabase(checkpointDb, PersistenceAccessMode.readWrite, "checkpoints", store, err))
            return false;
        if (ctx.persistence().registerStorageProvider("checkpoints", store) != PersistenceStatus.success)
            return false;

        PersistencePolicy sciPolicy;
        sciPolicy.identifier = "selective-checkpoint";
        sciPolicy.mode = PersistenceOperationMode.checkpoint;
        sciPolicy.includeEntities = false;   // Scientific run selects domain + solver participant + metadata only.
        sciPolicy.includeComponents = false;
        sciPolicy.includeSystems = false;
        if (ctx.persistence().registerPolicy(sciPolicy) != PersistenceStatus.success)
            return false;

        PersistenceScopeDefinition expScope;
        expScope.identifier = "experiment";
        expScope.providerIdentifier = "checkpoints";
        expScope.allowedEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.server];
        expScope.policyIdentifiers = ["selective-checkpoint"];
        if (ctx.persistence().registerScope(expScope) != PersistenceStatus.success)
            return false;
        if (ctx.persistence().activateScope("experiment", "run-2026-01") != PersistenceStatus.success)
            return false;

        auto solver = new ThermalGridParticipant(16);
        if (ctx.persistence().registerParticipant(solver) != PersistenceStatus.success)
            return false;

        DomainConfig simCfg;
        simCfg.identifier = "thermal";
        simCfg.name = "Thermal Diffusion";
        simCfg.description = "1D finite-difference diffusion solver";
        simCfg.stepMode = DomainStepMode.fixed;
        simCfg.fixedDeltaNanoseconds = 5_000_000;
        simCfg.maxElapsedNanoseconds = 25_000_000;
        simCfg.maxFixedSteps = 5;
        Domain thermal;
        if (ctx.domains().create(simCfg, thermal) != DomainStatus.success)
            return false;

        SystemDescriptor stepSys;
        stepSys.identifier = "science.diffuse";
        stepSys.displayName = "Thermal Diffuse";
        stepSys.phase = SystemPhase.fixedUpdate;
        if (thermal.systems().register(stepSys, (ref SystemExecutionContext c) {
            solver.diffuseStep(0.25);
            return true;
        }) != SystemStatus.success)
            return false;

        if (thermal.start() != DomainStatus.success)
            return false;

        // Run 5 fixed steps and checkpoint!
        thermal.advanceRealTime(25_000_000);
        if (solver.stepIndex != 5)
            return false;
        if (!ctx.persistence().checkpointScope("experiment", "step-0005").ok())
            return false;

        // Continue 5 more steps to obtain the continuous reference solution.
        thermal.advanceRealTime(25_000_000);
        if (solver.stepIndex != 10)
            return false;
        expectedAfter10 = solver.temperatures.dup;
    }

    // 2. Resume in a fresh headless context from "step-0005", advance 5 steps, and verify bit-exact match!
    {
        auto ctx = EngineContext.create();
        scope (exit) ctx.destroy();
        ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
        ctx.persistence().setLocalAuthority(true);

        WardrobePersistenceStorageProvider store;
        if (!openPersistenceDatabase(checkpointDb, PersistenceAccessMode.readWrite, "checkpoints", store, err))
            return false;
        if (ctx.persistence().registerStorageProvider("checkpoints", store) != PersistenceStatus.success)
            return false;

        PersistenceScopeDefinition expScope;
        expScope.identifier = "experiment";
        expScope.providerIdentifier = "checkpoints";
        expScope.allowedEnvironments = [ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.server];
        if (ctx.persistence().registerScope(expScope) != PersistenceStatus.success)
            return false;
        if (ctx.persistence().activateScope("experiment", "run-2026-01") != PersistenceStatus.success)
            return false;

        auto solver = new ThermalGridParticipant(1);
        if (ctx.persistence().registerParticipant(solver) != PersistenceStatus.success)
            return false;

        if (!ctx.persistence().restoreScope("experiment", "step-0005").ok())
            return false;

        Domain thermal;
        if (!ctx.domains().lookup("thermal", thermal))
            return false;
        if (thermal.maxElapsedNanoseconds() != 25_000_000 || thermal.maxFixedSteps() != 5)
            return false;
        if (solver.stepIndex != 5)
            return false;

        SystemDescriptor stepSys;
        stepSys.identifier = "science.diffuse";
        stepSys.displayName = "Thermal Diffuse";
        stepSys.phase = SystemPhase.fixedUpdate;
        if (thermal.systems().register(stepSys, (ref SystemExecutionContext c) {
            solver.diffuseStep(0.25);
            return true;
        }) != SystemStatus.success)
            return false;

        // Domain restored as running; advance 5 more steps!
        thermal.advanceRealTime(25_000_000);
        if (solver.stepIndex != 10 || solver.temperatures.length != expectedAfter10.length)
            return false;
        foreach (i; 0 .. expectedAfter10.length)
        {
            if (abs(solver.temperatures[i] - expectedAfter10[i]) > 1e-12)
                return false;
        }
    }

    return true;
}

version (unittest)
{
    unittest
    {
        string dir = buildPath(tempDir(), "bluelava-ex-sci-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        scope (exit) rmdirRecurse(dir);
        assert(runHeadlessScientificCheckpointExample(dir));
    }
}
else
{
    int main()
    {
        string dir = buildPath(tempDir(), "bluelava-ex-sci-" ~ randomUUID().toString());
        mkdirRecurse(dir);
        scope (exit) rmdirRecurse(dir);
        bool ok = runHeadlessScientificCheckpointExample(dir);
        writeln("headless_scientific_checkpoint: ", ok ? "PASS" : "FAIL");
        return ok ? 0 : 1;
    }
}
