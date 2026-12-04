// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity_regression_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.sulfur.native;

private Domain createTestDomain(EngineContext context, string id,
    DomainStepMode mode = DomainStepMode.manual)
{
    DomainConfig cfg;
    cfg.identifier = id;
    cfg.name = id;
    cfg.description = "Entity regression test domain";
    cfg.stepMode = mode;
    cfg.fixedDeltaNanoseconds = 10;
    cfg.updateIntervalNanoseconds = 10;
    Domain dom;
    DomainStatus created = context.domains().create(cfg, dom);
    assert(created == DomainStatus.success);
    return dom;
}

private final class MutatingDomainModule : EngineModule, DomainModule
{
    ulong fixedMutations;
    ulong variableMutations;

    private void mutateSafely(Domain dom)
    {
        size_t initialCount = dom.entities().count();
        size_t seen = 0;
        foreach (ent; dom.entities().enumerate())
        {
            ++seen;
            Entity spawned;
            EntityOperationOutcome createOut;
            EntityStatus createStatus = dom.entities().create(EntityConfig.init, spawned, createOut);
            assert(createStatus == EntityStatus.success);
            assert(createOut.state == EntityOperationState.pending);
            if (seen == 1)
            {
                EntityOperationOutcome destroyOut;
                EntityStatus destroyStatus = dom.entities().destroy(ent.id(), destroyOut);
                assert(destroyStatus == EntityStatus.success);
                assert(destroyOut.state == EntityOperationState.pending);
            }
        }
        assert(seen == initialCount);
        assert(dom.entities().count() == initialCount);
    }

    bool initializeDomain(void* d) { (cast(void) d); return true; }
    bool startDomain(void* d) { (cast(void) d); return true; }
    bool pauseDomain(void* d) { (cast(void) d); return true; }
    bool resumeDomain(void* d) { (cast(void) d); return true; }
    bool stopDomain(void* d) { (cast(void) d); return true; }
    void destroyDomain(void* d) { (cast(void) d); }

    bool fixedUpdateDomain(void* rawDomain, ulong deltaNs)
    {
        (cast(void) deltaNs);
        ++fixedMutations;
        mutateSafely(cast(Domain) rawDomain);
        return true;
    }

    bool variableUpdateDomain(void* rawDomain, ulong deltaNs)
    {
        (cast(void) deltaNs);
        ++variableMutations;
        mutateSafely(cast(Domain) rawDomain);
        return true;
    }
}

private struct EventRecorder
{
    Domain domain;
    EntityLifecycleEvent[] events;
    bool spawnOnCreate;
    bool unboundedSpawn;
    bool recursiveDestroyOnDestroy;
    bool lookupWasFalseOnDestroy = true;
    bool relationshipsCleanedOnDestroy = true;
    ulong observerEntityId;
    EntityOperationOutcome lastSpawnOutcome;
    EntityStatus recursiveDestroyStatus = EntityStatus.success;
}

extern(C) private sulfur_event_flow recordEntityLifecycleEvent(
    const(void)* rawEvent, void* user)
{
    if (rawEvent is null || user is null)
    {
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }
    EventRecorder* rec = cast(EventRecorder*) user;
    const(EntityLifecycleEvent)* ev = cast(const(EntityLifecycleEvent)*) rawEvent;
    rec.events ~= *ev;

    if (ev.kind == EntityLifecycleEventKind.created)
    {
        if (rec.unboundedSpawn || (rec.spawnOnCreate && rec.events.length == 1))
        {
            Entity child;
            rec.domain.entities().create(EntityConfig.init, child, rec.lastSpawnOutcome);
        }
    }
    else if (ev.kind == EntityLifecycleEventKind.destroyed)
    {
        Entity check;
        if (rec.domain.entities().lookup(ev.entityIdentifier, check))
        {
            rec.lookupWasFalseOnDestroy = false;
        }
        if (rec.observerEntityId != 0)
        {
            Entity observer;
            if (rec.domain.entities().lookup(rec.observerEntityId, observer) &&
                observer.related("watches").length != 0)
            {
                rec.relationshipsCleanedOnDestroy = false;
            }
        }
        if (rec.recursiveDestroyOnDestroy)
        {
            rec.recursiveDestroyStatus = rec.domain.entities().destroy(ev.entityIdentifier);
        }
    }
    return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
}

// Explicit identifier reuse, stale reference rejection,ulong.max safety, and cross-context isolation.
unittest
{
    EngineContext ctxA = EngineContext.create(EngineConfig.init);
    EngineContext ctxB = EngineContext.create(EngineConfig.init);
    Domain domA = createTestDomain(ctxA, "bluelava.reg.shared");
    Domain domB = createTestDomain(ctxB, "bluelava.reg.shared");
    assert(domA.id() == domB.id());
    assert(domA.contextId() != domB.contextId());

    EntityConfig explicit77;
    explicit77.identifier = 77;
    explicit77.name = "First-77";

    Entity firstA;
    assert(domA.entities().create(explicit77, firstA) == EntityStatus.success);
    assert(firstA.generation() == 1);
    EntityReference refGen1 = firstA.reference();
    PersistentEntityId persistent77 = firstA.persistentId();
    assert(persistent77.isValid());

    assert(domA.entities().destroy(77) == EntityStatus.success);
    Entity resolved;
    assert(domA.entities().resolve(refGen1, resolved) == EntityStatus.entityNotFound);

    EntityOperationOutcome staleDestroyOut;
    assert(domA.entities().destroy(refGen1, staleDestroyOut) == EntityStatus.staleReference);
    assert(staleDestroyOut.state == EntityOperationState.failed);

    // Recreate explicit ID 77 for persistence reload: new generation prevents stale resolution.
    explicit77.name = "Replacement-77";
    Entity secondA;
    assert(domA.entities().create(explicit77, secondA) == EntityStatus.success);
    assert(secondA.id() == 77);
    assert(secondA.generation() == 2);
    assert(secondA.persistentId() == persistent77);
    assert(domA.entities().resolve(refGen1, resolved) == EntityStatus.staleReference);
    assert(domA.entities().resolve(secondA.reference(), resolved) == EntityStatus.success);
    assert(resolved is secondA);

    // Cross-context entity with identical domainName, domainId, entityId, and generation.
    Entity firstB;
    assert(domB.entities().create(explicit77, firstB) == EntityStatus.success);
    assert(firstB.id() == 77 && firstB.generation() == 1);
    assert(firstB.persistentId() == persistent77);
    assert(domB.entities().resolve(refGen1, resolved) == EntityStatus.entityNotFound);
    assert(domA.entities().resolve(firstB.reference(), resolved) == EntityStatus.entityNotFound);
    assert(domA.entities().addRelationship(77, "peer", firstB.reference()) ==
        EntityStatus.invalidRelationship);

    // Explicit ulong.max does not wrap subsequent generated identifiers into 0 or 77.
    EntityConfig maxCfg;
    maxCfg.identifier = ulong.max;
    Entity maxEnt;
    assert(domA.entities().create(maxCfg, maxEnt) == EntityStatus.success);
    Entity autoEnt;
    assert(domA.entities().create(EntityConfig.init, autoEnt) == EntityStatus.success);
    assert(autoEnt.id() != 0 && autoEnt.id() != 77 && autoEnt.id() != ulong.max);

    ctxA.destroy();
    ctxB.destroy();
}

// Deferred creation success/failure, deferred destruction, and domain destruction cancellation.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    Domain dom = createTestDomain(context, "bluelava.reg.deferred");

    Entity live10;
    EntityConfig cfg10;
    cfg10.identifier = 10;
    assert(dom.entities().create(cfg10, live10) == EntityStatus.success);
    EntityReference ref10Gen1 = live10.reference();
    assert(dom.entities().destroy(10) == EntityStatus.success);
    Entity live10Gen2;
    assert(dom.entities().create(cfg10, live10Gen2) == EntityStatus.success);
    assert(live10Gen2.generation() == 2);

    dom.entities().beginMutationBoundary();

    Entity pendingEnt;
    EntityOperationOutcome createOut;
    EntityConfig cfg20;
    cfg20.identifier = 20;
    assert(dom.entities().create(cfg20, pendingEnt, createOut) == EntityStatus.success);
    assert(pendingEnt is null);
    assert(createOut.state == EntityOperationState.pending);
    assert(createOut.reference.isValid() && createOut.reference.entityIdentifier == 20);

    // Duplicate against live entity (10) and reserved pending entity (20).
    Entity dupEnt;
    EntityOperationOutcome dupLiveOut;
    EntityOperationOutcome dupPendingOut;
    assert(dom.entities().create(cfg10, dupEnt, dupLiveOut) == EntityStatus.duplicateIdentifier);
    assert(dupLiveOut.state == EntityOperationState.failed);
    assert(dom.entities().create(cfg20, dupEnt, dupPendingOut) == EntityStatus.duplicateIdentifier);
    assert(dupPendingOut.state == EntityOperationState.failed);

    // Stale reference deferred destroy cannot target live10Gen2.
    EntityOperationOutcome staleDefDestroy;
    assert(dom.entities().destroy(ref10Gen1, staleDefDestroy) == EntityStatus.staleReference);
    assert(staleDefDestroy.state == EntityOperationState.failed);

    // Queue duplicate deferred destroys for live10Gen2.
    EntityOperationOutcome destroyFirst;
    EntityOperationOutcome destroySecond;
    assert(dom.entities().destroy(10, destroyFirst) == EntityStatus.success);
    assert(dom.entities().destroy(10, destroySecond) == EntityStatus.success);
    assert(destroyFirst.state == EntityOperationState.pending);
    assert(destroySecond.state == EntityOperationState.pending);

    dom.entities().endMutationBoundary();

    assert(dom.entities().operationOutcome(createOut.operationId, createOut));
    assert(createOut.state == EntityOperationState.completed);
    assert(dom.entities().resolve(createOut.reference, pendingEnt) == EntityStatus.success);

    assert(dom.entities().operationOutcome(destroyFirst.operationId, destroyFirst));
    assert(destroyFirst.state == EntityOperationState.completed);
    assert(dom.entities().operationOutcome(destroySecond.operationId, destroySecond));
    assert(destroySecond.state == EntityOperationState.failed);
    assert(destroySecond.status == EntityStatus.entityNotFound);

    // Domain destruction cancels pending operations.
    dom.entities().beginMutationBoundary();
    Entity cancelledEnt;
    EntityOperationOutcome cancelCreate;
    EntityOperationOutcome cancelDestroy;
    assert(dom.entities().create(EntityConfig.init, cancelledEnt, cancelCreate) ==
        EntityStatus.success);
    assert(dom.entities().destroy(20, cancelDestroy) == EntityStatus.success);
    assert(dom.destroy() == DomainStatus.success);

    assert(dom.entities().operationOutcome(cancelCreate.operationId, cancelCreate));
    assert(cancelCreate.state == EntityOperationState.cancelled);
    assert(cancelCreate.status == EntityStatus.domainDestroyed);
    assert(dom.entities().operationOutcome(cancelDestroy.operationId, cancelDestroy));
    assert(cancelDestroy.state == EntityOperationState.cancelled);
    assert(cancelDestroy.status == EntityStatus.domainDestroyed);

    context.destroy();
}

// Safe structural mutations across fixed, variable, and manual updates.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    MutatingDomainModule mod = new MutatingDomainModule();

    ModuleDescriptor desc;
    desc.identifier = "bluelava.reg.entity-mutator";
    desc.displayName = "Entity Mutator";
    desc.description = "Mutates entities inside domain update callbacks";
    desc.semanticVersion = ModuleVersion(1, 0, 0);
    desc.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    desc.providedCapabilities = ["entity-mutator"];
    desc.executionEnvironments = [ModuleExecutionEnvironment.headless];
    desc.instanceFactory = () => cast(EngineModule) mod;
    assert(context.modules().registerDescriptor(desc) == ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(desc.identifier) == ModuleActivationStatus.success);

    foreach (mode; [DomainStepMode.fixed, DomainStepMode.variable, DomainStepMode.manual])
    {
        string domId = mode == DomainStepMode.fixed ? "bluelava.reg.mut.fixed"
            : (mode == DomainStepMode.variable ? "bluelava.reg.mut.var" : "bluelava.reg.mut.man");
        Domain dom = createTestDomain(context, domId, mode);
        Entity seedA;
        Entity seedB;
        assert(dom.entities().create(EntityConfig.init, seedA) == EntityStatus.success);
        assert(dom.entities().create(EntityConfig.init, seedB) == EntityStatus.success);
        assert(dom.start() == DomainStatus.success);

        if (mode == DomainStepMode.manual)
        {
            assert(dom.advanceManual(10) == 10);
        }
        else
        {
            assert(dom.advanceRealTime(10) > 0);
        }
        // 2 initial + 2 spawned - 1 destroyed = 3 entities.
        assert(dom.entities().count() == 3);
        assert(dom.destroy() == DomainStatus.success);
    }

    assert(mod.fixedMutations == 1);
    assert(mod.variableMutations == 2);
    context.destroy();
}

// Lifecycle event reentrancy, recursive destruction, bounded flush, and relationship cleanup.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    Domain dom = createTestDomain(context, "bluelava.reg.events");
    Domain otherDom = createTestDomain(context, "bluelava.reg.other");

    EventRecorder rec;
    rec.domain = dom;
    rec.spawnOnCreate = true;
    rec.recursiveDestroyOnDestroy = true;
    sulfur_event_subscription subscription;
    assert(context.registerEvent(&entityLifecycleEventType, 0,
        &recordEntityLifecycleEvent, &rec, &subscription) == SULFUR_STATUS_SUCCESS);

    // Creating primary triggers a deferred child spawn inside the created listener.
    Entity primary;
    assert(dom.entities().create(EntityConfig.init, primary) == EntityStatus.success);
    assert(dom.entities().count() == 2);
    assert(rec.events.length == 2);
    assert(rec.events[0].contextIdentifier == context.id());
    assert(rec.events[0].domainIdentifier == dom.id());
    assert(rec.events[0].entityIdentifier == primary.id());
    assert(rec.events[0].generation == 1);
    assert(rec.events[0].kind == EntityLifecycleEventKind.created);

    rec.spawnOnCreate = false;
    Entity watcher;
    Entity otherEnt;
    assert(dom.entities().create(EntityConfig.init, watcher) == EntityStatus.success);
    assert(otherDom.entities().create(EntityConfig.init, otherEnt) == EntityStatus.success);
    rec.observerEntityId = watcher.id();

    // Relationship validation: cross-domain rejected, duplicate idempotent, bidirectional cleanup.
    assert(dom.entities().addRelationship(watcher.id(), "", primary.reference()) ==
        EntityStatus.invalidRelationship);
    assert(dom.entities().addRelationship(watcher.id(), "watches", otherEnt.reference()) ==
        EntityStatus.invalidRelationship);
    assert(dom.entities().addRelationship(watcher.id(), "watches", primary.reference()) ==
        EntityStatus.success);
    assert(dom.entities().addRelationship(watcher.id(), "watches", primary.reference()) ==
        EntityStatus.success);
    assert(watcher.related("watches").length == 1);
    assert(dom.entities().addRelationship(primary.id(), "watched_by", watcher.reference()) ==
        EntityStatus.success);

    assert(dom.entities().deactivate(primary.id()) == EntityStatus.success);
    assert(dom.entities().activate(primary.id()) == EntityStatus.success);

    size_t eventsBeforeDestroy = rec.events.length;
    EntityReference destroyedRef = primary.reference();
    assert(dom.entities().destroy(primary.id()) == EntityStatus.success);

    // Only one destroyed event emitted; storage and relationships were already consistent.
    assert(rec.events.length == eventsBeforeDestroy + 1);
    assert(rec.events[$ - 1].kind == EntityLifecycleEventKind.destroyed);
    assert(rec.lookupWasFalseOnDestroy);
    assert(rec.relationshipsCleanedOnDestroy);
    assert(rec.recursiveDestroyStatus == EntityStatus.entityNotFound);
    assert(watcher.state() == EntityLifecycleState.active);
    assert(watcher.related("watches").length == 0);
    assert(dom.entities().addRelationship(watcher.id(), "watches", destroyedRef) ==
        EntityStatus.invalidRelationship);

    // Unbounded event-driven spawn is capped deterministically and marks excess ops failed.
    rec.unboundedSpawn = true;
    Entity catalyst;
    assert(dom.entities().create(EntityConfig.init, catalyst) == EntityStatus.success);
    rec.unboundedSpawn = false;
    EntityOperationOutcome cappedOutcome;
    assert(dom.entities().operationOutcome(rec.lastSpawnOutcome.operationId, cappedOutcome));
    assert(cappedOutcome.state == EntityOperationState.failed);

    assert(context.unregisterEvent(subscription) == SULFUR_STATUS_SUCCESS);
    context.destroy();
}
