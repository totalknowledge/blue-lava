// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain_regression_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.domain_manager;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.sulfur.native;

private struct DeterministicClock
{
    ulong nowNs;
}

extern(C) private ulong readDeterministicClock(void* user)
{
    DeterministicClock* clock = cast(DeterministicClock*) user;
    return clock is null ? 0UL : clock.nowNs;
}

private final class ScriptedDomainModule : EngineModule, DomainModule
{
    bool failInit;
    bool failStart;
    bool failPause;
    bool failResume;
    bool failStop;
    bool failFixed;
    bool failVariable;
    bool attemptReentrantStopOnStart;

    uint initCalls;
    uint startCalls;
    uint pauseCalls;
    uint resumeCalls;
    uint stopCalls;
    uint destroyCalls;
    ulong[] fixedDeltas;
    ulong[] variableDeltas;
    DomainStatus reentrantStatus = DomainStatus.success;

    bool initializeDomain(void* rawDomain)
    {
        (cast(void) rawDomain);
        ++initCalls;
        return !failInit;
    }

    bool startDomain(void* rawDomain)
    {
        ++startCalls;
        if (attemptReentrantStopOnStart && rawDomain !is null)
        {
            Domain dom = cast(Domain) rawDomain;
            reentrantStatus = dom.stop();
        }
        return !failStart;
    }

    bool pauseDomain(void* rawDomain)
    {
        (cast(void) rawDomain);
        ++pauseCalls;
        return !failPause;
    }

    bool resumeDomain(void* rawDomain)
    {
        (cast(void) rawDomain);
        ++resumeCalls;
        return !failResume;
    }

    bool stopDomain(void* rawDomain)
    {
        (cast(void) rawDomain);
        ++stopCalls;
        return !failStop;
    }

    void destroyDomain(void* rawDomain)
    {
        (cast(void) rawDomain);
        ++destroyCalls;
    }

    bool fixedUpdateDomain(void* rawDomain, ulong deltaNanoseconds)
    {
        (cast(void) rawDomain);
        fixedDeltas ~= deltaNanoseconds;
        return !failFixed;
    }

    bool variableUpdateDomain(void* rawDomain, ulong deltaNanoseconds)
    {
        (cast(void) rawDomain);
        variableDeltas ~= deltaNanoseconds;
        return !failVariable;
    }
}

private void registerActiveScriptedModule(EngineContext context, string id,
    ScriptedDomainModule instance, string[] deps = null)
{
    ModuleDescriptor desc;
    desc.identifier = id;
    desc.displayName = id;
    desc.description = "Scripted regression test domain module";
    desc.semanticVersion = ModuleVersion(1, 0, 0);
    desc.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    desc.requiredDependencies = deps;
    desc.providedCapabilities = [id];
    desc.executionEnvironments = [ModuleExecutionEnvironment.headless];
    desc.instanceFactory = () => cast(EngineModule) instance;

    ModuleRegistrationStatus registered = context.modules().registerDescriptor(desc);
    assert(registered == ModuleRegistrationStatus.success);
    ModuleActivationStatus activated = context.modules().activateModule(id);
    assert(activated == ModuleActivationStatus.success);
}

private DomainConfig makeBaseConfig(string id, DomainStepMode mode)
{
    DomainConfig cfg;
    cfg.identifier = id;
    cfg.name = id;
    cfg.description = "Regression domain";
    cfg.stepMode = mode;
    cfg.timeScale = 1.0;
    cfg.fixedDeltaNanoseconds = 10;
    cfg.updateIntervalNanoseconds = 20;
    cfg.maxElapsedNanoseconds = 100;
    cfg.maxFixedSteps = 4;
    return cfg;
}

// Variable timestep accumulation, fixed-step remainder, catch-up bounds, and overflow safety.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    ScriptedDomainModule mod = new ScriptedDomainModule();
    registerActiveScriptedModule(context, "bluelava.reg.timing", mod);

    Domain varDom;
    assert(context.domains().create(
        makeBaseConfig("bluelava.reg.variable", DomainStepMode.variable), varDom) ==
        DomainStatus.success);
    assert(varDom.start() == DomainStatus.success);

    assert(varDom.advanceRealTime(12) == 0);
    assert(varDom.elapsedSimulationNanoseconds() == 0);
    assert(varDom.variableRemainderNanoseconds() == 12);
    assert(mod.variableDeltas.length == 0);

    assert(varDom.advanceRealTime(13) == 25);
    assert(varDom.elapsedSimulationNanoseconds() == 25);
    assert(varDom.variableRemainderNanoseconds() == 0);
    assert(mod.variableDeltas.length == 1 && mod.variableDeltas[0] == 25);

    assert(varDom.advanceRealTime(10) == 0);
    assert(varDom.variableRemainderNanoseconds() == 10);
    assert(varDom.advanceRealTime(10) == 20);
    assert(varDom.elapsedSimulationNanoseconds() == 45);
    assert(varDom.variableRemainderNanoseconds() == 0);
    assert(mod.variableDeltas.length == 2 && mod.variableDeltas[1] == 20);

    Domain fixedDom;
    assert(context.domains().create(
        makeBaseConfig("bluelava.reg.fixed", DomainStepMode.fixed), fixedDom) ==
        DomainStatus.success);
    assert(fixedDom.start() == DomainStatus.success);

    assert(fixedDom.advanceRealTime(27) == 2);
    assert(fixedDom.elapsedSimulationNanoseconds() == 20);
    assert(fixedDom.fixedRemainderNanoseconds() == 7);

    assert(fixedDom.advanceRealTime(3) == 1);
    assert(fixedDom.elapsedSimulationNanoseconds() == 30);
    assert(fixedDom.fixedRemainderNanoseconds() == 0);

    // Clamped by maxElapsedNanoseconds (100) and maxFixedSteps (4).
    assert(fixedDom.advanceRealTime(10_000_000) == 4);
    assert(fixedDom.elapsedSimulationNanoseconds() == 70);
    assert(fixedDom.fixedRemainderNanoseconds() == 0);

    // Overflow safety with huge scale and unclamped elapsed delta.
    DomainConfig hugeCfg = makeBaseConfig("bluelava.reg.overflow", DomainStepMode.fixed);
    hugeCfg.maxElapsedNanoseconds = 0;
    hugeCfg.timeScale = 1.0e15;
    Domain hugeDom;
    assert(context.domains().create(hugeCfg, hugeDom) == DomainStatus.success);
    assert(hugeDom.start() == DomainStatus.success);
    assert(hugeDom.advanceRealTime(ulong.max) == 4);
    assert(hugeDom.fixedRemainderNanoseconds() < hugeCfg.fixedDeltaNanoseconds);

    context.destroy();
}

// Independent domain time scales, update frequencies, and pause/resume via Sulfur clock.
unittest
{
    DeterministicClock clock = DeterministicClock(1_000);
    EngineConfig engineCfg;
    engineCfg.clock = &readDeterministicClock;
    engineCfg.clockUser = &clock;

    EngineContext context = EngineContext.create(engineCfg);
    assert(context !is null);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);

    DomainConfig zeroCfg = makeBaseConfig("bluelava.reg.zero", DomainStepMode.fixed);
    zeroCfg.timeScale = 0.0;
    zeroCfg.fixedDeltaNanoseconds = 10;

    DomainConfig slowVarCfg = makeBaseConfig("bluelava.reg.slow", DomainStepMode.variable);
    slowVarCfg.timeScale = 0.5;
    slowVarCfg.updateIntervalNanoseconds = 20;

    DomainConfig fastFixedCfg = makeBaseConfig("bluelava.reg.fast", DomainStepMode.fixed);
    fastFixedCfg.timeScale = 2.0;
    fastFixedCfg.fixedDeltaNanoseconds = 10;
    fastFixedCfg.maxFixedSteps = 16;

    Domain zeroDom;
    Domain slowDom;
    Domain fastDom;
    assert(context.domains().create(zeroCfg, zeroDom) == DomainStatus.success);
    assert(context.domains().create(slowVarCfg, slowDom) == DomainStatus.success);
    assert(context.domains().create(fastFixedCfg, fastDom) == DomainStatus.success);
    assert(zeroDom.start() == DomainStatus.success);
    assert(slowDom.start() == DomainStatus.success);
    assert(fastDom.start() == DomainStatus.success);

    // First Sulfur tick establishes baseline clock or advances 0 ns.
    assert(context.tick() == SULFUR_STATUS_SUCCESS);

    // Advance Sulfur clock by 20 ns: zero=0, slow=10 (<20 remainder), fast=40 (4 steps).
    clock.nowNs += 20;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(zeroDom.elapsedSimulationNanoseconds() == 0);
    assert(slowDom.elapsedSimulationNanoseconds() == 0);
    assert(slowDom.variableRemainderNanoseconds() == 10);
    assert(fastDom.elapsedSimulationNanoseconds() == 40);

    // Pause fastDom; advance Sulfur clock by 20 ns: slow reaches 20 ns, fast stays at 40 ns.
    assert(fastDom.pause() == DomainStatus.success);
    clock.nowNs += 20;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(slowDom.elapsedSimulationNanoseconds() == 20);
    assert(slowDom.variableRemainderNanoseconds() == 0);
    assert(fastDom.elapsedSimulationNanoseconds() == 40);
    assert(fastDom.elapsedRealNanosecondsValue() == 20);

    // Resume fastDom; advance Sulfur clock by 15 ns -> fast adds 30 ns (total 70 ns).
    assert(fastDom.resume() == DomainStatus.success);
    clock.nowNs += 15;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(fastDom.elapsedSimulationNanoseconds() == 70);
    assert(zeroDom.elapsedSimulationNanoseconds() == 0);

    context.destroy();
}

// Configuration validation during domain creation and subsequent mutations.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    Domain rejected;

    foreach (badScale; [-0.1, double.nan, double.infinity, -double.infinity])
    {
        DomainConfig cfg = makeBaseConfig("bluelava.reg.badscale", DomainStepMode.variable);
        cfg.timeScale = badScale;
        assert(context.domains().create(cfg, rejected) == DomainStatus.invalidConfiguration);
        assert(rejected is null);
    }

    DomainConfig badMode = makeBaseConfig("bluelava.reg.badmode", cast(DomainStepMode) 77);
    assert(context.domains().create(badMode, rejected) == DomainStatus.invalidConfiguration);

    DomainConfig zeroFixed = makeBaseConfig("bluelava.reg.zerofixed", DomainStepMode.fixed);
    zeroFixed.fixedDeltaNanoseconds = 0;
    assert(context.domains().create(zeroFixed, rejected) == DomainStatus.invalidConfiguration);

    DomainConfig zeroVar = makeBaseConfig("bluelava.reg.zerovar", DomainStepMode.variable);
    zeroVar.updateIntervalNanoseconds = 0;
    assert(context.domains().create(zeroVar, rejected) == DomainStatus.invalidConfiguration);
    assert(context.domains().count() == 0);

    Domain validDom;
    DomainConfig validCfg = makeBaseConfig("bluelava.reg.valid", DomainStepMode.manual);
    validCfg.fixedDeltaNanoseconds = 0;
    validCfg.updateIntervalNanoseconds = 0;
    validCfg.timeScale = 0.0;
    assert(context.domains().create(validCfg, validDom) == DomainStatus.success);

    assert(validDom.setTimeScale(-1.0) == DomainStatus.invalidConfiguration);
    assert(validDom.setTimeScale(double.nan) == DomainStatus.invalidConfiguration);
    assert(validDom.setTimeScale(double.infinity) == DomainStatus.invalidConfiguration);
    assert(validDom.setStepMode(DomainStepMode.fixed) == DomainStatus.invalidConfiguration);
    assert(validDom.setStepMode(DomainStepMode.variable) == DomainStatus.invalidConfiguration);
    assert(validDom.setFixedDeltaNanoseconds(10) == DomainStatus.success);
    assert(validDom.setStepMode(DomainStepMode.fixed) == DomainStatus.success);
    assert(validDom.setFixedDeltaNanoseconds(0) == DomainStatus.invalidConfiguration);

    context.destroy();
}

// Lifecycle failure rollback, reentrancy guard, and failed module update propagation.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    ScriptedDomainModule modA = new ScriptedDomainModule();
    ScriptedDomainModule modB = new ScriptedDomainModule();
    registerActiveScriptedModule(context, "bluelava.reg.modA", modA);
    registerActiveScriptedModule(context, "bluelava.reg.modB", modB, ["bluelava.reg.modA"]);

    Domain dom;
    assert(context.domains().create(
        makeBaseConfig("bluelava.reg.lifecycle", DomainStepMode.fixed), dom) ==
        DomainStatus.success);

    // 1. Fail modB.initializeDomain: modA destroys without stopping; modB neither stops nor destroys.
    modB.failInit = true;
    assert(dom.start() == DomainStatus.initializationFailed);
    assert(dom.lastFailedModule() == "bluelava.reg.modB");
    assert(dom.state() == DomainLifecycleState.stopped);
    assert(modA.initCalls == 1 && modA.stopCalls == 0 && modA.destroyCalls == 1);
    assert(modB.initCalls == 1 && modB.stopCalls == 0 && modB.destroyCalls == 0);

    // 2. Fail modB.startDomain: modA stops and destroys; modB destroys without stopping.
    modB.failInit = false;
    modB.failStart = true;
    assert(dom.start() == DomainStatus.initializationFailed);
    assert(dom.lastFailedModule() == "bluelava.reg.modB");
    assert(dom.state() == DomainLifecycleState.stopped);
    assert(modA.startCalls == 1 && modA.stopCalls == 1 && modA.destroyCalls == 2);
    assert(modB.startCalls == 1 && modB.stopCalls == 0 && modB.destroyCalls == 1);

    // 3. Succeed start with reentrant stop attempt rejected.
    modB.failStart = false;
    modB.attemptReentrantStopOnStart = true;
    assert(dom.start() == DomainStatus.success);
    assert(modB.reentrantStatus == DomainStatus.invalidLifecycleTransition);
    modB.attemptReentrantStopOnStart = false;

    // 4. Pause failure on modA rolls back modB via resumeDomain.
    modA.failPause = true;
    assert(dom.pause() == DomainStatus.initializationFailed);
    assert(dom.lastFailedModule() == "bluelava.reg.modA");
    assert(dom.state() == DomainLifecycleState.running);
    assert(modB.pauseCalls == 1 && modB.resumeCalls == 1);
    modA.failPause = false;

    // 5. Resume failure on modB rolls back modA via pauseDomain.
    assert(dom.pause() == DomainStatus.success);
    modB.failResume = true;
    assert(dom.resume() == DomainStatus.initializationFailed);
    assert(dom.lastFailedModule() == "bluelava.reg.modB");
    assert(dom.state() == DomainLifecycleState.paused);
    modB.failResume = false;
    assert(dom.resume() == DomainStatus.success);

    // 6. Failed module update propagates to DomainStatus.updateFailed and context.tick().
    modB.failFixed = true;
    assert(dom.advanceRealTime(25) == 1);
    assert(dom.lastStatus() == DomainStatus.updateFailed);
    assert(dom.lastFailedModule() == "bluelava.reg.modB");

    // 7. Failed stopDomain reports DomainStatus.stopFailed while completing teardown.
    modA.failStop = true;
    assert(dom.stop() == DomainStatus.stopFailed);
    assert(dom.lastFailedModule() == "bluelava.reg.modA");
    assert(dom.state() == DomainLifecycleState.stopped);

    context.destroy();
}

// Retained DomainManager references, runtime hook lifecycle, and repeated destruction.
unittest
{
    DeterministicClock clock = DeterministicClock(100);
    EngineConfig engineCfg;
    engineCfg.clock = &readDeterministicClock;
    engineCfg.clockUser = &clock;

    EngineContext context = EngineContext.create(engineCfg);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    ScriptedDomainModule mod = new ScriptedDomainModule();
    registerActiveScriptedModule(context, "bluelava.reg.hookmod", mod);

    DomainManager retainedManager = context.domains();
    assert(!retainedManager.hasRuntimeHook());

    Domain first;
    assert(retainedManager.create(
        makeBaseConfig("bluelava.reg.hook1", DomainStepMode.fixed), first) ==
        DomainStatus.success);
    assert(retainedManager.hasRuntimeHook());
    assert(first.start() == DomainStatus.success);

    // Destroying the last domain detaches the Sulfur runtime hook and removes from manager.
    assert(first.destroy() == DomainStatus.success);
    assert(first.destroy() == DomainStatus.success);
    assert(retainedManager.count() == 0);
    assert(!retainedManager.hasRuntimeHook());
    assert(first.start() == DomainStatus.invalidLifecycleTransition);
    assert(first.advanceRealTime(50) == 0);
    Entity rejectedEntity;
    assert(first.entities().create(EntityConfig.init, rejectedEntity) ==
        EntityStatus.domainDestroyed);

    // Create another running domain whose stopDomain fails, then destroy context.
    Domain second;
    assert(retainedManager.create(
        makeBaseConfig("bluelava.reg.hook2", DomainStepMode.fixed), second) ==
        DomainStatus.success);
    assert(second.start() == DomainStatus.success);
    mod.failStop = true;

    clock.nowNs += 10;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);

    mod.failFixed = true;
    clock.nowNs += 10;
    assert(context.tick() == SULFUR_STATUS_COMPUTE_FAILED);

    context.destroy();
    context.destroy();
    assert(retainedManager.isDestroyed());
    assert(!retainedManager.hasRuntimeHook());
    assert(retainedManager.count() == 0);

    Domain afterContextDestroy;
    assert(retainedManager.create(
        makeBaseConfig("bluelava.reg.after", DomainStepMode.manual), afterContextDestroy) ==
        DomainStatus.contextDestroyed);
    assert(afterContextDestroy is null);
}

// Creates a context with one running domain and keeps only the domain. The context's address is
// returned with its bits inverted so that the caller's stack holds no reference the garbage
// collector could find.
private Domain createDomainAndReleaseContext(DeterministicClock* clock,
    ScriptedDomainModule mod, out size_t hiddenContextAddress)
{
    EngineConfig engineCfg;
    engineCfg.clock = &readDeterministicClock;
    engineCfg.clockUser = clock;
    EngineContext context = EngineContext.create(engineCfg);
    assert(context !is null);
    sulfur_status initialized = context.initialize();
    assert(initialized == SULFUR_STATUS_SUCCESS);
    registerActiveScriptedModule(context, "bluelava.reg.ownership", mod);

    Domain domain;
    DomainStatus created = context.domains().create(
        makeBaseConfig("bluelava.reg.ownership", DomainStepMode.fixed), domain);
    assert(created == DomainStatus.success);
    DomainStatus started = domain.start();
    assert(started == DomainStatus.success);
    hiddenContextAddress = ~cast(size_t) cast(void*) context;
    return domain;
}

// A domain keeps its context and Sulfur Runtime usable after the caller releases the context and
// garbage collection runs; only an explicit destroy releases them.
unittest
{
    import core.memory : GC;

    DeterministicClock* clock = new DeterministicClock(100);
    ScriptedDomainModule mod = new ScriptedDomainModule();
    size_t hiddenContextAddress;
    Domain domain = createDomainAndReleaseContext(clock, mod, hiddenContextAddress);

    foreach (collection; 0 .. 3)
    {
        GC.collect();
        GC.minimize();
    }

    void* contextAddress = cast(void*) ~hiddenContextAddress;
    assert(GC.addrOf(contextAddress) is contextAddress);
    EngineContext context = domain.owningContext();
    assert(cast(void*) context is contextAddress);
    assert(!context.isDestroyed());
    assert(context.state() == sulfur_runtime_state.SULFUR_RUNTIME_RUNNING);
    context = null;

    // Entity lifecycle events go through the context's Sulfur event context.
    Entity entity;
    EntityStatus createdEntity = domain.entities().create(EntityConfig.init, entity);
    assert(createdEntity == EntityStatus.success);
    assert(domain.entities().lastEventStatus() == SULFUR_STATUS_SUCCESS);

    // Ticking the runtime through the retained context still drives the domain.
    clock.nowNs += 10;
    sulfur_status firstTick = domain.owningContext().tick();
    assert(firstTick == SULFUR_STATUS_SUCCESS);
    clock.nowNs += 20;
    sulfur_status secondTick = domain.owningContext().tick();
    assert(secondTick == SULFUR_STATUS_SUCCESS);
    assert(mod.fixedDeltas.length != 0);
    assert(domain.elapsedSimulationNanoseconds() != 0);

    domain.owningContext().destroy();
    assert(domain.owningContext().isDestroyed());
    assert(domain.state() == DomainLifecycleState.destroyed);
    assert(mod.stopCalls == 1);
    assert(mod.destroyCalls == 1);
}

// Destroying a context while one of its domains is running destroys the domain first, while the
// runtime still exists; the retained domain then refuses work instead of reaching freed native state.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    sulfur_status initialized = context.initialize();
    assert(initialized == SULFUR_STATUS_SUCCESS);
    ScriptedDomainModule mod = new ScriptedDomainModule();
    registerActiveScriptedModule(context, "bluelava.reg.prematuredispose", mod);

    Domain domain;
    DomainStatus created = context.domains().create(
        makeBaseConfig("bluelava.reg.prematuredispose", DomainStepMode.fixed), domain);
    assert(created == DomainStatus.success);
    DomainStatus started = domain.start();
    assert(started == DomainStatus.success);
    Entity entity;
    EntityStatus createdEntity = domain.entities().create(EntityConfig.init, entity);
    assert(createdEntity == EntityStatus.success);

    context.destroy();
    assert(domain.state() == DomainLifecycleState.destroyed);
    assert(mod.stopCalls == 1);
    assert(mod.destroyCalls == 1);
    assert(domain.entities().lastEventStatus() == SULFUR_STATUS_SUCCESS);
    assert(domain.owningContext() is context);

    Entity rejected;
    assert(domain.entities().create(EntityConfig.init, rejected) == EntityStatus.domainDestroyed);
    assert(domain.start() == DomainStatus.invalidLifecycleTransition);
    assert(domain.advanceRealTime(50) == 0);
    assert(domain.owningContext().tick() == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(domain.destroy() == DomainStatus.success);
}
