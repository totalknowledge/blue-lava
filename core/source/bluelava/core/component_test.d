// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.component_test;

import bluelava.core.component;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.native_modules : NativeLibrary;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.sulfur.native;
import core.stdc.stdlib : getenv;
import core.stdc.string : strlen;

@Component("bluelava.test.comp.position")
private struct Position
{
    @Editable
    double x = 0.0;

    @Editable
    double y = 0.0;

    string tag = "origin";
}

@Component("bluelava.test.comp.velocity")
private struct Velocity
{
    @Editable
    double dx = 1.0;

    @Editable
    double dy = 2.0;
}

@Component("bluelava.test.comp.shield")
private struct Shield
{
    @Editable
    @Minimum(0)
    @Maximum(200)
    float points = 100.0f;

    @Editable
    @ReadOnly
    bool permanent = true;
}

@Configuration("bluelava.test.comp.not-a-component")
private struct NonComponentConfig
{
    @Editable
    int limit = 5;
}

private Domain makeComponentTestDomain(EngineContext context, string id,
    DomainStepMode mode = DomainStepMode.manual)
{
    DomainConfig cfg;
    cfg.identifier = id;
    cfg.name = id;
    cfg.description = "Component management test domain";
    cfg.stepMode = mode;
    cfg.fixedDeltaNanoseconds = 10;
    cfg.updateIntervalNanoseconds = 10;
    Domain dom;
    DomainStatus created = context.domains().create(cfg, dom);
    assert(created == DomainStatus.success);
    return dom;
}

private struct ComponentEventCapture
{
    Domain domain;
    ComponentLifecycleEvent[] events;
    bool presentDuringRemove = false;
    bool spawnBonusOnFirstAdd = false;
}

extern(C) private sulfur_event_flow captureComponentEvent(
    const(void)* rawPayload, void* user)
{
    if (rawPayload is null || user is null)
    {
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }
    ComponentEventCapture* cap = cast(ComponentEventCapture*) user;
    const(ComponentLifecycleEvent)* ev = cast(const(ComponentLifecycleEvent)*) rawPayload;
    cap.events ~= *ev;

    if (ev.kind == ComponentLifecycleEventKind.added &&
        cap.spawnBonusOnFirstAdd && cap.events.length == 1)
    {
        cap.domain.components().attach!Velocity(ev.entityIdentifier, Velocity(3.0, 4.0));
    }
    else if (ev.kind == ComponentLifecycleEventKind.removed)
    {
        if (cap.domain.components().has(ev.entityIdentifier, ev.typeIdentifier()))
        {
            cap.presentDuringRemove = true;
        }
    }
    return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
}

private final class DummyComponentModule : EngineModule {}

// Typed attachment, TypeRegistry validation/properties, swap-and-pop pool integrity, and module retention.
// The layout revision changes with every component added or removed, and with nothing else, so pointers
// kept while it is unchanged still point at their components.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    assert(context.types().register!Position("bluelava.test") == TypeRegistrationStatus.success);
    assert(context.types().register!Velocity("bluelava.test") == TypeRegistrationStatus.success);
    Domain domain = makeComponentTestDomain(context, "bluelava.test.comp.layout");
    foreach (id; 1 .. 4)
    {
        EntityConfig config;
        config.identifier = id;
        Entity entity;
        assert(domain.entities().create(config, entity) == EntityStatus.success);
    }
    auto components = domain.components();
    ulong layout = components.layoutRevision();
    assert(layout != 0);
    void expectChange()
    {
        assert(components.layoutRevision() != layout);
        layout = components.layoutRevision();
    }

    foreach (id; 1 .. 4)
    {
        assert(components.attach(id, Position(id)) == ComponentStatus.success);
        expectChange();
    }
    Position* third = components.get!Position(3);
    assert(components.set(3, Position(30)) == ComponentStatus.success);
    assert(domain.entities().deactivate(2) == EntityStatus.success);
    assert(components.attach(3, Position.init) == ComponentStatus.duplicateComponent);
    assert(components.remove!Velocity(3) == ComponentStatus.componentNotFound);
    assert(components.layoutRevision() == layout);
    assert(components.get!Position(3) is third && third.x == 30);

    assert(components.remove!Position(1) == ComponentStatus.success);
    expectChange();
    assert(components.get!Position(3) !is third && components.get!Position(3).x == 30);
    assert(domain.entities().destroy(2) == EntityStatus.success);
    expectChange();
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    ModuleDescriptor modDesc;
    modDesc.identifier = "bluelava.test.comp-module";
    modDesc.displayName = "Component Owner Module";
    modDesc.description = "Owns registered component types";
    modDesc.semanticVersion = ModuleVersion(1, 0, 0);
    modDesc.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    modDesc.providedCapabilities = ["comp-owner"];
    modDesc.executionEnvironments = [ModuleExecutionEnvironment.headless];
    modDesc.instanceFactory = () => cast(EngineModule) new DummyComponentModule();
    assert(context.modules().registerDescriptor(modDesc) == ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(modDesc.identifier) == ModuleActivationStatus.success);

    Domain dom = makeComponentTestDomain(context, "bluelava.test.comp.domain");
    Entity e1;
    assert(dom.entities().create(EntityConfig.init, e1) == EntityStatus.success);

    // Unregistered and non-component types are rejected.
    assert(dom.components().attach!Position(e1.id(), Position(1.0, 2.0, "p1")) ==
        ComponentStatus.typeNotRegistered);
    assert(context.types().register!NonComponentConfig(modDesc.identifier) ==
        TypeRegistrationStatus.success);
    ubyte[NonComponentConfig.sizeof] badBytes;
    assert(dom.components().attachRaw(e1.id(), "bluelava.test.comp.not-a-component", badBytes[]) ==
        ComponentStatus.invalidComponentType);

    assert(context.types().register!Position(modDesc.identifier) == TypeRegistrationStatus.success);
    assert(context.types().register!Velocity(modDesc.identifier) == TypeRegistrationStatus.success);
    assert(context.types().register!Shield(modDesc.identifier) == TypeRegistrationStatus.success);

    ubyte[1] wrongSize = [1];
    assert(dom.components().attachRaw(e1.id(), "bluelava.test.comp.position", wrongSize[]) ==
        ComponentStatus.invalidPayloadSize);

    assert(dom.components().attach!Position(e1.id(), Position(10.0, 20.0, "alpha")) ==
        ComponentStatus.success);
    assert(dom.components().attach!Position(e1.id(), Position(0.0, 0.0, "dup")) ==
        ComponentStatus.duplicateComponent);
    assert(dom.components().attach!Shield(e1.id(), Shield(150.0f, true)) ==
        ComponentStatus.success);
    assert(dom.components().componentTypes(e1.id()).length == 2);

    // Active component instances block type unregistration and module deactivation.
    assert(!context.types().canUnregister("bluelava.test.comp.position"));
    assert(context.modules().deactivateModule(modDesc.identifier) ==
        ModuleActivationStatus.domainDependenciesActive);

    // Authoritative TypeRegistry property read/write/validation on live component storage.
    PropertyValue prop;
    assert(dom.components().getProperty(e1.id(), "bluelava.test.comp.shield", "points", prop) ==
        ComponentStatus.success);
    assert(prop.floatingValue == 150.0);

    prop.floatingValue = 250.0;
    assert(dom.components().setProperty(e1.id(), "bluelava.test.comp.shield", "points", prop) ==
        ComponentStatus.propertyError);
    prop.floatingValue = 75.0;
    assert(dom.components().setProperty(e1.id(), "bluelava.test.comp.shield", "points", prop) ==
        ComponentStatus.success);
    Shield shieldCopy;
    assert(dom.components().read!Shield(e1.id(), shieldCopy) == ComponentStatus.success);
    assert(shieldCopy.points == 75.0f);

    PropertyValue roProp;
    roProp.kind = PropertyValueKind.boolean;
    roProp.booleanValue = false;
    assert(dom.components().setProperty(e1.id(), "bluelava.test.comp.shield", "permanent", roProp) ==
        ComponentStatus.propertyError);

    // Dense contiguous swap-and-pop integrity across 16 entities.
    ulong[] ids;
    foreach (idx; 0 .. 16)
    {
        Entity ent;
        assert(dom.entities().create(EntityConfig.init, ent) == EntityStatus.success);
        ids ~= ent.id();
        assert(dom.components().attach!Position(ent.id(),
            Position(cast(double) idx, cast(double) (idx * 10), "row")) == ComponentStatus.success);
    }
    assert(dom.components().remove!Position(ids[0]) == ComponentStatus.success);
    assert(dom.components().remove!Position(ids[7]) == ComponentStatus.success);
    assert(dom.components().remove!Position(ids[15]) == ComponentStatus.success);
    foreach (idx, id; ids)
    {
        if (idx == 0 || idx == 7 || idx == 15)
        {
            assert(!dom.components().has!Position(id));
        }
        else
        {
            Position pos;
            assert(dom.components().read!Position(id, pos) == ComponentStatus.success);
            assert(pos.x == cast(double) idx && pos.y == cast(double) (idx * 10));
            assert(pos.tag == "row");
        }
    }

    assert(dom.destroy() == DomainStatus.success);
    assert(context.types().canUnregister("bluelava.test.comp.position"));
    assert(context.modules().deactivateModule(modDesc.identifier) == ModuleActivationStatus.success);
    context.destroy();
}

// Stale EntityReference rejection, cross-context isolation, deferred spawn+attach, and events.
unittest
{
    EngineContext ctxA = EngineContext.create(EngineConfig.init);
    EngineContext ctxB = EngineContext.create(EngineConfig.init);
    assert(ctxA.types().register!Position("mod") == TypeRegistrationStatus.success);
    assert(ctxA.types().register!Velocity("mod") == TypeRegistrationStatus.success);
    assert(ctxA.types().register!Shield("mod") == TypeRegistrationStatus.success);
    assert(ctxB.types().register!Position("mod") == TypeRegistrationStatus.success);

    Domain domA = makeComponentTestDomain(ctxA, "bluelava.test.comp.shared");
    Domain domB = makeComponentTestDomain(ctxB, "bluelava.test.comp.shared");

    ComponentEventCapture cap;
    cap.domain = domA;
    cap.spawnBonusOnFirstAdd = true;
    sulfur_event_subscription sub;
    assert(ctxA.registerEvent(&componentLifecycleEventType, 0,
        &captureComponentEvent, &cap, &sub) == SULFUR_STATUS_SUCCESS);

    EntityConfig explicit55;
    explicit55.identifier = 55;
    Entity first55;
    Entity other55;
    assert(domA.entities().create(explicit55, first55) == EntityStatus.success);
    assert(domB.entities().create(explicit55, other55) == EntityStatus.success);
    EntityReference refGen1 = first55.reference();

    // Attaching Position triggers deferred Velocity attachment inside added event listener.
    assert(domA.components().attach!Position(refGen1, Position(5.0, 6.0, "v1")) ==
        ComponentStatus.success);
    assert(domA.components().has!Velocity(55));
    assert(cap.events.length == 2);
    assert(cap.events[0].contextIdentifier == ctxA.id());
    assert(cap.events[0].domainIdentifier == domA.id());
    assert(cap.events[0].entityIdentifier == 55);
    assert(cap.events[0].entityGeneration == 1);
    assert(cap.events[0].typeIdentifier() == "bluelava.test.comp.position");
    assert(cap.events[0].kind == ComponentLifecycleEventKind.added);

    // Cross-context reference with identical domain and entity IDs is rejected.
    Position ignoredPos;
    assert(domA.components().read!Position(other55.reference(), ignoredPos) ==
        ComponentStatus.entityNotFound);
    assert(domB.components().attach!Position(refGen1, Position.init) ==
        ComponentStatus.entityNotFound);

    // Destroying entity 55 cleans up all components before entity teardown; gen 2 starts clean.
    assert(domA.entities().destroy(55) == EntityStatus.success);
    assert(!cap.presentDuringRemove);
    assert(domA.components().componentCount("bluelava.test.comp.position") == 0);

    Entity second55;
    assert(domA.entities().create(explicit55, second55) == EntityStatus.success);
    assert(second55.generation() == 2);
    assert(!domA.components().has!Position(55));
    assert(domA.components().attach!Position(refGen1, Position.init) ==
        ComponentStatus.staleReference);
    assert(domA.components().attach!Position(second55.reference(), Position(9.0, 9.0, "v2")) ==
        ComponentStatus.success);
    assert(domA.components().read!Position(refGen1, ignoredPos) == ComponentStatus.staleReference);
    assert(domA.components().set!Position(refGen1, Position.init) == ComponentStatus.staleReference);
    assert(domA.components().remove!Position(refGen1) == ComponentStatus.staleReference);

    // Coordinated deferred entity creation + deferred component attachment in one boundary.
    domA.entities().beginMutationBoundary();
    Entity spawned;
    EntityOperationOutcome entOut;
    assert(domA.entities().create(EntityConfig.init, spawned, entOut) == EntityStatus.success);
    ComponentOperationOutcome compOut;
    ComponentOperationOutcome dupCompOut;
    assert(domA.components().attach!Position(entOut.reference, Position(3.0, 7.0, "def"), compOut) ==
        ComponentStatus.success);
    assert(compOut.state == ComponentOperationState.pending);
    assert(domA.components().attach!Position(entOut.reference, Position.init, dupCompOut) ==
        ComponentStatus.duplicateComponent);
    assert(dupCompOut.state == ComponentOperationState.failed);
    domA.entities().endMutationBoundary();

    assert(domA.components().operationOutcome(compOut.operationId, compOut));
    assert(compOut.state == ComponentOperationState.completed);
    Position spawnedPos;
    assert(domA.components().read!Position(entOut.reference, spawnedPos) == ComponentStatus.success);
    assert(spawnedPos.x == 3.0 && spawnedPos.y == 7.0);

    assert(ctxA.unregisterEvent(sub) == SULFUR_STATUS_SUCCESS);
    ctxA.destroy();
    ctxB.destroy();
}

// Multi-component queries, parallel Sulfur scheduler iteration, and native C module components.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context.types().register!Position("mod") == TypeRegistrationStatus.success);
    assert(context.types().register!Velocity("mod") == TypeRegistrationStatus.success);
    assert(context.types().register!Shield("mod") == TypeRegistrationStatus.success);

    Domain dom = makeComponentTestDomain(context, "bluelava.test.comp.query", DomainStepMode.fixed);
    foreach (idx; 0 .. 64)
    {
        Entity ent;
        EntityConfig cfg;
        cfg.identifier = idx + 1;
        assert(dom.entities().create(cfg, ent) == EntityStatus.success);
        assert(dom.components().attach!Position(ent.id(), Position(cast(double) idx, 0.0, "q")) ==
            ComponentStatus.success);
        if ((idx % 2) == 0)
        {
            assert(dom.components().attach!Velocity(ent.id(), Velocity(2.0, 3.0)) ==
                ComponentStatus.success);
        }
        if (idx == 0)
        {
            assert(dom.components().attach!Shield(ent.id(), Shield(50.0f, true)) ==
                ComponentStatus.success);
        }
    }

    assert(dom.entities().deactivate(3) == EntityStatus.success);
    assert(dom.components().queryEntities(
        ["bluelava.test.comp.position", "bluelava.test.comp.velocity"]).length == 31);
    assert(dom.components().queryEntities(
        ["bluelava.test.comp.position", "bluelava.test.comp.velocity"], true).length == 32);
    assert(dom.components().queryEntities(
        ["bluelava.test.comp.position", "bluelava.test.comp.velocity"],
        ["bluelava.test.comp.shield"]).length == 30);

    size_t serialCount = dom.components().forEach!(Position, Velocity)((Entity e, ref Position p, ref Velocity v) {
        p.x += v.dx;
        if (e.id() == 1)
        {
            // Structural mutation inside forEach is safely deferred until iteration ends.
            assert(dom.components().remove!Shield(e.id()) == ComponentStatus.success);
        }
    });
    assert(serialCount == 31);
    assert(!dom.components().has!Shield(1));

    double[64] partialSums = 0.0;
    uint workers = 0;
    size_t parallelVisited = dom.components().forEachParallel!(Position, Velocity)(
        8.0, (Entity e, uint workerIdx, ref Position p, ref Velocity v) {
            (cast(void) e);
            p.y += v.dy;
            partialSums[workerIdx] += p.y;
        }, workers);
    assert(parallelVisited == 31 && workers >= 1);
    double totalY = 0.0;
    foreach (w; 0 .. workers) { totalY += partialSums[w]; }
    assert(totalY == 31.0 * 3.0);

    // Native C module component integration via bluelava_module_host.
    string soPath = "./native_module_test.so";
    const(char)* srcDir = getenv("TEST_SRCDIR");
    const(char)* wsName = getenv("TEST_WORKSPACE");
    if (srcDir !is null && wsName !is null)
    {
        soPath = srcDir[0 .. strlen(srcDir)].idup ~ "/" ~
            wsName[0 .. strlen(wsName)].idup ~ "/native_module_test.so";
    }
    NativeLibrary lib = new NativeLibrary(soPath);
    string loadErr;
    assert(lib.load(loadErr), loadErr);
    assert(lib.registerWith(context.modules(), context.types(), true) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().activateModule("bluelava.test.native-c") ==
        ModuleActivationStatus.success);

    assert(dom.components().attachRaw(1, "bluelava.test.native-c.counter") ==
        ComponentStatus.success);
    PropertyValue cVal;
    cVal.kind = PropertyValueKind.signedInteger;
    cVal.signedValue = 100;
    assert(dom.components().setProperty(1, "bluelava.test.native-c.counter", "counter", cVal) ==
        ComponentStatus.success);

    assert(dom.start() == DomainStatus.success);
    assert(dom.advanceRealTime(20) == 2);
    assert(dom.components().getProperty(1, "bluelava.test.native-c.counter", "counter", cVal) ==
        ComponentStatus.success);
    assert(cVal.signedValue == 120);

    context.destroy();
}
