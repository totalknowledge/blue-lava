// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.system_test;

import bluelava.core.component;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.domain_types : DomainAuthority;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.system;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.sulfur.native;
import core.atomic : atomicOp;

@Component("bluelava.test.sys.pos")
private struct SysPos
{
    @Editable
    long x = 0;
}

@Component("bluelava.test.sys.vel")
private struct SysVel
{
    @Editable
    long dx = 1;
}

@Component("bluelava.test.sys.energy")
private struct SysEnergy
{
    @Editable
    long amount = 0;
}

private final class LifecycleOrderSystem : DomainSystem, SystemLifecycle
{
    string tag;
    string[]* log;
    bool failInit;
    bool failExec;

    this(string label, string[]* targetLog, bool initFails = false, bool execFails = false)
    {
        tag = label;
        log = targetLog;
        failInit = initFails;
        failExec = execFails;
    }

    bool initializeSystem(Domain domain)
    {
        (cast(void) domain);
        *log ~= "init:" ~ tag;
        return !failInit;
    }

    bool executeSystem(ref SystemExecutionContext ctx)
    {
        (cast(void) ctx);
        *log ~= "exec:" ~ tag;
        return !failExec;
    }

    void shutdownSystem(Domain domain)
    {
        (cast(void) domain);
        *log ~= "shutdown:" ~ tag;
    }
}

extern(C) private bool nativeSystemTick(void* rawDomain, ulong deltaNs,
    uint workerIdx, void* userData)
{
    (cast(void) rawDomain);
    (cast(void) workerIdx);
    if (userData is null) { return false; }
    ulong* acc = cast(ulong*) userData;
    *acc += deltaNs;
    return true;
}

private struct SysClock
{
    ulong nowNs;
}

extern(C) private ulong readSysClock(void* user)
{
    SysClock* c = cast(SysClock*) user;
    return c is null ? 0UL : c.nowNs;
}

private Domain makeSystemTestDomain(EngineContext context, string id,
    DomainStepMode mode = DomainStepMode.manual)
{
    DomainConfig cfg;
    cfg.identifier = id;
    cfg.name = id;
    cfg.description = "System management test domain";
    cfg.stepMode = mode;
    cfg.fixedDeltaNanoseconds = 10;
    cfg.updateIntervalNanoseconds = 10;
    Domain dom;
    DomainStatus created = context.domains().create(cfg, dom);
    assert(created == DomainStatus.success);
    return dom;
}

// Validation, explicit runBefore/runAfter ordering, priority, missing dependencies, and cycles.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    Domain dom = makeSystemTestDomain(context, "bluelava.test.sys.order");

    SystemDescriptor bad;
    assert(dom.systems().register(bad, (ref SystemExecutionContext c) => true) ==
        SystemStatus.invalidDescriptor);

    SystemDescriptor selfDep;
    selfDep.identifier = "sys.self";
    selfDep.displayName = "Self Dep";
    selfDep.runAfter = ["sys.self"];
    assert(dom.systems().register(selfDep, (ref SystemExecutionContext c) => true) ==
        SystemStatus.invalidDependency);

    string[] order;
    SystemDescriptor sysC;
    sysC.identifier = "sys.c";
    sysC.displayName = "System C";
    sysC.phase = SystemPhase.update;
    sysC.runAfter = ["sys.b"];

    SystemDescriptor sysA;
    sysA.identifier = "sys.a";
    sysA.displayName = "System A";
    sysA.phase = SystemPhase.update;
    sysA.priority = 10;
    sysA.runBefore = ["sys.b"];

    SystemDescriptor sysB;
    sysB.identifier = "sys.b";
    sysB.displayName = "System B";
    sysB.phase = SystemPhase.update;
    sysB.requiredSystems = ["sys.a"];

    assert(dom.systems().register(sysC, (ref SystemExecutionContext c) {
        (cast(void) c); order ~= "C"; return true;
    }) == SystemStatus.success);
    assert(dom.systems().register(sysB, (ref SystemExecutionContext c) {
        (cast(void) c); order ~= "B"; return true;
    }) == SystemStatus.success);

    // Missing required dependency sys.a fails planning until sys.a is registered.
    SystemExecutionPlan plan;
    assert(dom.systems().buildPlan(SystemPhase.update, plan) == SystemStatus.missingDependency);

    assert(dom.systems().register(sysA, (ref SystemExecutionContext c) {
        (cast(void) c); order ~= "A"; return true;
    }) == SystemStatus.success);
    assert(dom.systems().register(sysA, (ref SystemExecutionContext c) => true) ==
        SystemStatus.duplicateIdentifier);

    assert(dom.systems().executePhase(SystemPhase.update, 10) == SystemStatus.success);
    assert(order == ["A", "B", "C"]);

    // Cycle detection (C -> A creates A -> B -> C -> A).
    SystemDescriptor cyc;
    cyc.identifier = "sys.cycle";
    cyc.displayName = "Cycle Node";
    cyc.phase = SystemPhase.update;
    cyc.runAfter = ["sys.c"];
    cyc.runBefore = ["sys.a"];
    assert(dom.systems().register(cyc, (ref SystemExecutionContext c) => true) ==
        SystemStatus.success);
    assert(dom.systems().executePhase(SystemPhase.update, 10) == SystemStatus.circularDependency);
    assert(dom.systems().setEnabled("sys.cycle", false) == SystemStatus.success);
    assert(dom.systems().executePhase(SystemPhase.update, 10) == SystemStatus.success);

    context.destroy();
}

private final class DummySystemModule : EngineModule {}

// Phase routing, Sulfur Runtime PREPARE hook, module retention, and reverse lifecycle teardown.
unittest
{
    SysClock clock = SysClock(1_000);
    EngineConfig engCfg;
    engCfg.clock = &readSysClock;
    engCfg.clockUser = &clock;

    EngineContext context = EngineContext.create(engCfg);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);

    ModuleDescriptor mod;
    mod.identifier = "bluelava.test.sys-owner";
    mod.displayName = "System Owner";
    mod.description = "Owns domain systems";
    mod.semanticVersion = ModuleVersion(1, 0, 0);
    mod.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    mod.providedCapabilities = ["sys-owner"];
    mod.executionEnvironments = [ModuleExecutionEnvironment.headless];
    mod.instanceFactory = () => cast(EngineModule) new DummySystemModule();
    assert(context.modules().registerDescriptor(mod) == ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(mod.identifier) == ModuleActivationStatus.success);

    Domain varDom = makeSystemTestDomain(context, "bluelava.test.sys.phases", DomainStepMode.variable);
    string[] trace;

    foreach (idx, ph; [SystemPhase.preUpdate, SystemPhase.update,
                       SystemPhase.postUpdate, SystemPhase.prepareRender])
    {
        SystemDescriptor d;
        static immutable string[4] names = ["pre", "upd", "post", "prep"];
        d.identifier = "sys." ~ names[idx];
        d.displayName = names[idx];
        d.owningModule = mod.identifier;
        d.phase = ph;
        assert(varDom.systems().register(d,
            new LifecycleOrderSystem(names[idx], &trace)) == SystemStatus.success);
    }

    ulong nativeAccum = 0;
    SystemDescriptor natDesc;
    natDesc.identifier = "sys.native";
    natDesc.displayName = "Native C Callback System";
    natDesc.phase = SystemPhase.fixedUpdate;
    Domain fixedDom = makeSystemTestDomain(context, "bluelava.test.sys.fixed", DomainStepMode.fixed);
    assert(fixedDom.systems().registerNative(natDesc, &nativeSystemTick, &nativeAccum) ==
        SystemStatus.success);

    assert(context.modules().deactivateModule(mod.identifier) ==
        ModuleActivationStatus.domainDependenciesActive);

    assert(varDom.start() == DomainStatus.success);
    assert(fixedDom.start() == DomainStatus.success);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);

    trace = null;
    clock.nowNs += 20;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(trace == ["exec:pre", "exec:upd", "exec:post", "exec:prep"]);
    assert(nativeAccum == 20);

    // System failure propagates to DomainStatus.updateFailed and SULFUR_STATUS_COMPUTE_FAILED.
    SystemDescriptor failDesc;
    failDesc.identifier = "sys.fail";
    failDesc.displayName = "Failing System";
    failDesc.phase = SystemPhase.update;
    assert(varDom.systems().register(failDesc,
        new LifecycleOrderSystem("fail", &trace, false, true)) == SystemStatus.success);

    clock.nowNs += 10;
    assert(context.tick() == SULFUR_STATUS_COMPUTE_FAILED);
    assert(varDom.lastStatus() == DomainStatus.updateFailed);
    assert(varDom.lastFailedModule() == "sys.fail");

    trace = null;
    assert(varDom.destroy() == DomainStatus.success);
    assert(trace == ["shutdown:fail", "shutdown:prep", "shutdown:post",
                     "shutdown:upd", "shutdown:pre"]);
    assert(fixedDom.destroy() == DomainStatus.success);
    assert(context.modules().deactivateModule(mod.identifier) == ModuleActivationStatus.success);
    context.destroy();
}

// Wave structural mutation boundaries, conflict-aware parallel waves, and Sulfur parallel ranges.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context.types().register!SysPos("mod") == TypeRegistrationStatus.success);
    assert(context.types().register!SysVel("mod") == TypeRegistrationStatus.success);
    assert(context.types().register!SysEnergy("mod") == TypeRegistrationStatus.success);

    Domain dom = makeSystemTestDomain(context, "bluelava.test.sys.parallel", DomainStepMode.manual);
    assert(dom.start() == DomainStatus.success);

    // Wave 0 spawns 128 entities with SysPos + SysVel + SysEnergy; Wave 1 processes them in parallel!
    bool spawnedOnce = false;
    SystemDescriptor spawner;
    spawner.identifier = "sys.spawner";
    spawner.displayName = "Wave 0 Spawner";
    spawner.phase = SystemPhase.update;
    spawner.writeComponents = ["bluelava.test.sys.pos", "bluelava.test.sys.vel",
                               "bluelava.test.sys.energy"];
    assert(dom.systems().register(spawner, (ref SystemExecutionContext ctx) {
        if (spawnedOnce) { return true; }
        spawnedOnce = true;
        foreach (idx; 0 .. 128)
        {
            Entity ent;
            EntityOperationOutcome entOut;
            assert(ctx.entities.create(EntityConfig.init, ent, entOut) == EntityStatus.success);
            assert(ctx.components.attach!SysPos(entOut.reference, SysPos(10)) ==
                ComponentStatus.success);
            assert(ctx.components.attach!SysVel(entOut.reference, SysVel(2)) ==
                ComponentStatus.success);
            assert(ctx.components.attach!SysEnergy(entOut.reference, SysEnergy(5)) ==
                ComponentStatus.success);
        }
        return true;
    }) == SystemStatus.success);

    // Two non-conflicting parallel systems (move writes SysPos/reads SysVel; energy writes SysEnergy).
    SystemDescriptor moveSys;
    moveSys.identifier = "sys.move";
    moveSys.displayName = "Parallel Move";
    moveSys.phase = SystemPhase.update;
    moveSys.executionMode = SystemExecutionMode.parallel;
    moveSys.workEstimate = 16.0;
    moveSys.runAfter = ["sys.spawner"];
    moveSys.readComponents = ["bluelava.test.sys.vel"];
    moveSys.writeComponents = ["bluelava.test.sys.pos"];

    SystemDescriptor energySys;
    energySys.identifier = "sys.energy";
    energySys.displayName = "Parallel Energy";
    energySys.phase = SystemPhase.update;
    energySys.executionMode = SystemExecutionMode.parallel;
    energySys.workEstimate = 16.0;
    energySys.runAfter = ["sys.spawner"];
    energySys.writeComponents = ["bluelava.test.sys.energy"];

    // Conflicting parallel system reading SysPos must automatically be placed into a later wave!
    SystemDescriptor auditPosSys;
    auditPosSys.identifier = "sys.audit-pos";
    auditPosSys.displayName = "Conflicting Reader";
    auditPosSys.phase = SystemPhase.update;
    auditPosSys.executionMode = SystemExecutionMode.parallel;
    auditPosSys.priority = -1;
    auditPosSys.runAfter = ["sys.spawner"];
    auditPosSys.readComponents = ["bluelava.test.sys.pos"];

    shared long auditedPosTotal = 0;
    assert(dom.systems().register(moveSys, (ref SystemExecutionContext ctx) {
        size_t n = ctx.forEachParallel!(SysPos, SysVel)(8.0,
            (Entity e, uint worker, ref SysPos p, ref SysVel v) {
                (cast(void) e);
                (cast(void) worker);
                p.x += v.dx;
            });
        return n == 128;
    }) == SystemStatus.success);

    assert(dom.systems().register(energySys, (ref SystemExecutionContext ctx) {
        ctx.forEach!SysEnergy((Entity e, ref SysEnergy en) {
            en.amount += 3;
            if (e.id() == 1)
            {
                // Thread-safe deferred entity spawn inside a parallel wave!
                Entity extra;
                assert(ctx.entities.create(EntityConfig.init, extra) == EntityStatus.success);
            }
        });
        return true;
    }) == SystemStatus.success);

    assert(dom.systems().register(auditPosSys, (ref SystemExecutionContext ctx) {
        ctx.forEach!SysPos((Entity e, ref SysPos p) {
            (cast(void) e);
            atomicOp!"+="(auditedPosTotal, p.x);
        });
        return true;
    }) == SystemStatus.success);

    SystemExecutionPlan plan;
    assert(dom.systems().buildPlan(SystemPhase.update, plan) == SystemStatus.success);
    assert(plan.waves.length == 3);
    assert(!plan.waves[0].parallel && plan.waves[0].systemIdentifiers == ["sys.spawner"]);
    assert(plan.waves[1].parallel && plan.waves[1].systemIdentifiers == ["sys.move", "sys.energy"]);
    assert(!plan.waves[2].parallel && plan.waves[2].systemIdentifiers == ["sys.audit-pos"]);

    assert(dom.advanceManual(10) == 10);
    assert(dom.lastStatus() == DomainStatus.success);
    assert(auditedPosTotal == 128 * 12);
    assert(dom.entities().count() == 129);

    context.destroy();
}

// A replica domain (DomainAuthority.replica) skips authority-only systems and still runs the rest;
// its authority is fixed once it starts.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    Domain replica = makeSystemTestDomain(context, "bluelava.test.sys.replica");
    Domain authoritative = makeSystemTestDomain(context, "bluelava.test.sys.authoritative");
    assert(replica.authority() == DomainAuthority.authoritative);
    assert(replica.setAuthority(DomainAuthority.replica) == DomainStatus.success);

    string[] ran;
    foreach (domain; [replica, authoritative])
    {
        SystemDescriptor simulate;
        simulate.identifier = "sys.simulate";
        simulate.displayName = "Simulate";
        simulate.authorityOnly = true;
        SystemDescriptor present;
        present.identifier = "sys.present";
        present.displayName = "Present";
        string name = domain.identifier();
        assert(domain.systems().register(simulate, (ref SystemExecutionContext c) {
            ran ~= name ~ ":simulate";
            return true;
        }) == SystemStatus.success);
        assert(domain.systems().register(present, (ref SystemExecutionContext c) {
            ran ~= name ~ ":present";
            return true;
        }) == SystemStatus.success);
        assert(domain.systems().executePhase(SystemPhase.update, 10) == SystemStatus.success);
    }
    assert(ran == ["bluelava.test.sys.replica:present", "bluelava.test.sys.authoritative:simulate",
        "bluelava.test.sys.authoritative:present"]);

    assert(replica.start() == DomainStatus.success);
    assert(replica.setAuthority(DomainAuthority.authoritative) == DomainStatus.invalidLifecycleTransition);
    assert(replica.authority() == DomainAuthority.replica);
}
