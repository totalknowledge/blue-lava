// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.sulfur_provider_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity_model;
import bluelava.core.module_descriptors;
import bluelava.core.resource;
import bluelava.modules.physics.api;
import bluelava.modules.physics.sulfur_provider;
import bluelava.sulfur.native;

private final class CompoundColliderProvider : ResourceProvider
{
    bool exists(ResourceId id) { return id.value == "compound"; }
    ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
    OwnedResource retrieve(ResourceId id)
    {
        auto source = `{"shapes":[{"radius":0.25},{"radius":0.5,"x":3}]}`;
        return OwnedResource(id, metadata(id), cast(immutable(ubyte)[]) source);
    }
    void release(ResourceId id) {}
    void destroy() {}
}

version (BlueLavaPhysicsScene)
{
    private final class AuthoredColliderProvider : ResourceProvider
    {
        bool exists(ResourceId id) { return id.value == "physics.x3d"; }
        ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
        OwnedResource retrieve(ResourceId id)
        {
            enum source = "<X3D profile='Full' version='4.0'><Scene>" ~
                "<Shape><Box/></Shape>" ~
                "<RigidBodyCollection DEF='World'><RigidBody DEF='Ball' mass='2' position='0 2 0'>" ~
                "<CollidableShape><Shape><Sphere radius='0.5'/></Shape></CollidableShape>" ~
                "<CollidableShape><Shape><Box size='2 2 2'/></Shape></CollidableShape>" ~
                "</RigidBody></RigidBodyCollection></Scene></X3D>";
            return OwnedResource(id, metadata(id), cast(immutable(ubyte)[]) source);
        }
        void release(ResourceId id) {}
        void destroy() {}
    }

    unittest
    {
        import bluelava.modules.scene.api : sceneCapability;
        import bluelava.modules.scene.entity_api : SceneInstanceComponent;
        import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;

        auto engine = EngineContext.create(EngineConfig.init);
        scope (exit) engine.destroy();
        assert(engine.resources().add("physics-test", new AuthoredColliderProvider));
        assert(engine.modules().registerDescriptor(sulfurSceneModuleDescriptor(engine)) ==
            ModuleRegistrationStatus.success);
        assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) ==
            ModuleRegistrationStatus.success);
        assert(engine.modules().activateCapabilities([sceneCapability, physicsCapability]) ==
            ModuleActivationStatus.success);
        auto physics = cast(PhysicsCapability) engine.modules().capabilityProvider(physicsCapability);
        DomainConfig config;
        config.identifier = "authored";
        config.name = "Authored Physics";
        config.description = "Authored rigid body and compound collider";
        config.stepMode = DomainStepMode.manual;
        Domain domain;
        assert(engine.domains().create(config, domain) == DomainStatus.success);
        Entity level;
        assert(domain.entities().create(EntityConfig.init, level) == EntityStatus.success);
        auto reference = level.reference();
        assert(domain.components().attach(reference, SceneInstanceComponent("physics-test://physics.x3d")) ==
            ComponentStatus.success);
        auto selection = RigidBodyComponent.init;
        selection.authoredCollection = "World";
        selection.authoredBody = "Ball";
        assert(domain.components().attach(reference, selection) == ComponentStatus.success);
        assert(domain.start() == DomainStatus.success);
        PhysicsState state;
        assert(physics.state(reference, state) == PhysicsStatus.success);
        assert(state.pose.position.y == 2);
        PhysicsHit hit;
        assert(physics.raycast(domain.id(), PhysicsVector(0.75, 2, -2), PhysicsVector(0, 0, 4),
            PhysicsQuery.init, hit) == PhysicsStatus.success);
        assert(hit.entity == reference && hit.shape == 1);
        assert(physics.applyImpulse(reference, PhysicsVector(2, 0, 0), state.pose.position) ==
            PhysicsStatus.success);
        assert(physics.state(reference, state) == PhysicsStatus.success && state.velocity.x == 1);
        assert(domain.components().remove!SceneInstanceComponent(reference) == ComponentStatus.success);
        assert(physics.state(reference, state) == PhysicsStatus.notFound);
    }
}

unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    assert(engine !is null);
    scope (exit) engine.destroy();
    assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    engine.modules().activateCapabilities([physicsCapability]);
    auto physics = cast(PhysicsCapability) engine.modules().capabilityProvider(physicsCapability);
    assert(physics !is null);

    DomainConfig config;
    config.identifier = "manual";
    config.name = "Manual";
    config.description = "Manual test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    Entity entity;
    EntityConfig entityConfig;
    entityConfig.name = "Ball";
    assert(domain.entities().create(entityConfig, entity) == EntityStatus.success);
    domain.components().attach!RigidBodyComponent(entity.reference());
    domain.components().attach!ColliderComponent(entity.reference());
    assert(domain.start() == DomainStatus.success);
    PhysicsState before, after;
    assert(physics.state(entity.reference(), before) == PhysicsStatus.success);
    assert(physics.applyImpulse(entity.reference(), PhysicsVector(2, 0, 0), before.pose.position) ==
        PhysicsStatus.success);
    assert(domain.advanceManual(100_000_000) > 0);
    assert(physics.state(entity.reference(), after) == PhysicsStatus.success);
    assert(after.pose.position.x > before.pose.position.x);
    assert(after.pose.position.y < before.pose.position.y);
    auto collider = domain.components().get!ColliderComponent(entity.reference());
    collider.radius = 0.25;
    auto body = domain.components().get!RigidBodyComponent(entity.reference());
    body.mass = 2;
    assert(domain.advanceManual(100_000_000) > 0);
    assert(domain.lastStatus() == DomainStatus.success);
    assert(physics.state(entity.reference(), before) == PhysicsStatus.success);
    assert(before.pose.position.x > after.pose.position.x);
    assert(before.velocity.x == after.velocity.x);
    PhysicsPose from;
    from.position = before.pose.position;
    from.position.x -= 2;
    PhysicsHit swept;
    assert(physics.sweep(domain.id(), ColliderComponent.init, from, PhysicsVector(4, 0, 0),
        PhysicsQuery.init, swept) == PhysicsStatus.success);
    assert(swept.entity == entity.reference());
    assert(physics.applyAngularImpulse(entity.reference(), PhysicsVector(0, 1, 0)) == PhysicsStatus.success);
    assert(physics.restoreState(entity.reference(), after) == PhysicsStatus.success);
    assert(physics.state(entity.reference(), before) == PhysicsStatus.success);
    assert(before.pose == after.pose && before.velocity == after.velocity &&
        before.angularVelocity == after.angularVelocity);
    assert(engine.resources().add("physics-test", new CompoundColliderProvider));
    collider.resource = "physics-test://compound";
    assert(domain.advanceManual(10_000_000) > 0);
    assert(domain.lastStatus() == DomainStatus.success);
    auto target = before.pose.position;
    target.x += 3;
    target.z -= 2;
    assert(physics.raycast(domain.id(), target, PhysicsVector(0, 0, 4), PhysicsQuery.init, swept) ==
        PhysicsStatus.success);
    assert(swept.entity == entity.reference() && swept.shape == 1);
    PhysicsPose compoundQuery = before.pose;
    compoundQuery.position.x -= 3;
    EntityReference[] overlapped;
    assert(physics.overlap(domain.id(), *collider, compoundQuery, PhysicsQuery.init, overlapped) ==
        PhysicsStatus.success);
    assert(overlapped == [entity.reference()]);
    compoundQuery.position.z -= 2;
    assert(physics.sweep(domain.id(), *collider, compoundQuery, PhysicsVector(0, 0, 4),
        PhysicsQuery.init, swept) == PhysicsStatus.success);
    assert(swept.entity == entity.reference());
    assert(domain.stop() == DomainStatus.success);
    assert(physics.state(entity.reference(), after) == PhysicsStatus.notFound);
}

unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([physicsCapability]) == ModuleActivationStatus.success);
    auto physics = cast(PhysicsCapability) engine.modules().capabilityProvider(physicsCapability);
    DomainConfig config;
    config.identifier = "fixed";
    config.name = "Fixed";
    config.description = "Fixed physics";
    config.stepMode = DomainStepMode.fixed;
    config.fixedDeltaNanoseconds = 10_000_000;
    Domain fixed;
    assert(engine.domains().create(config, fixed) == DomainStatus.success);
    config.identifier = "variable";
    config.stepMode = DomainStepMode.variable;
    config.updateIntervalNanoseconds = 10_000_000;
    Domain variable;
    assert(engine.domains().create(config, variable) == DomainStatus.success);
    EntityReference[2] references;
    foreach (index, domain; [fixed, variable])
    {
        Entity body;
        EntityConfig identity;
        identity.identifier = 100;
        assert(domain.entities().create(identity, body) == EntityStatus.success);
        references[index] = body.reference();
        domain.components().attach!RigidBodyComponent(body.reference());
        domain.components().attach!ColliderComponent(body.reference());
        assert(domain.start() == DomainStatus.success);
    }
    assert(physics.setGravity(fixed.id(), PhysicsVector(0, -1, 0)) == PhysicsStatus.success);
    assert(physics.setGravity(variable.id(), PhysicsVector(0, 1, 0)) == PhysicsStatus.success);
    assert(fixed.advanceRealTime(10_000_000) == 1);
    assert(variable.advanceRealTime(10_000_000) == 10_000_000);
    PhysicsState fixedState, variableState;
    assert(physics.state(references[0], fixedState) == PhysicsStatus.success);
    assert(physics.state(references[1], variableState) == PhysicsStatus.success);
    assert(fixedState.velocity.y < 0 && variableState.velocity.y > 0);
    PhysicsHit hit;
    assert(physics.raycast(fixed.id(), PhysicsVector(-2, 0, 0), PhysicsVector(4, 0, 0),
        PhysicsQuery.init, hit) == PhysicsStatus.success);
    assert(hit.entity == references[0]);
    assert(fixed.pause() == DomainStatus.success);
    assert(fixed.advanceRealTime(10_000_000) == 0);
    assert(physics.state(references[0], variableState) == PhysicsStatus.success);
    assert(fixedState == variableState);
    assert(fixed.resume() == DomainStatus.success);
    assert(fixed.components().remove!ColliderComponent(references[0]) == ComponentStatus.success);
    assert(physics.raycast(fixed.id(), PhysicsVector(-2, 0, 0), PhysicsVector(4, 0, 0),
        PhysicsQuery.init, hit) == PhysicsStatus.success);
    assert(!hit.entity.isValid());
    assert(physics.state(references[1], variableState) == PhysicsStatus.success);
}

unittest
{
    // Section 10 & 21: Physics PersistenceParticipant captures and restores live body pose,
    // velocity, sleeping state, and domain gravity without serializing native solver memory.
    import bluelava.core.persistence;
    import std.math : abs;

    auto engine = EngineContext.create();
    scope (exit) engine.destroy();
    engine.persistence().setLocalAuthority(true);

    assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([physicsCapability]) == ModuleActivationStatus.success);
    auto physics = cast(PhysicsCapability) engine.modules().capabilityProvider(physicsCapability);

    auto store = new MemoryPersistenceStorageProvider("phys-saves");
    assert(engine.persistence().registerStorageProvider("phys-saves", store) == PersistenceStatus.success);

    PersistenceScopeDefinition sc;
    sc.identifier = "phys-world";
    sc.providerIdentifier = "phys-saves";
    assert(engine.persistence().registerScope(sc) == PersistenceStatus.success);

    DomainConfig cfg;
    cfg.identifier = "phys";
    cfg.name = "Physics";
    cfg.description = "Physics persistence domain";
    cfg.stepMode = DomainStepMode.fixed;
    cfg.fixedDeltaNanoseconds = 10_000_000;
    Domain dom;
    assert(engine.domains().create(cfg, dom) == DomainStatus.success);

    Entity e;
    assert(dom.entities().create(EntityConfig(42, "Ball"), e) == EntityStatus.success);
    RigidBodyComponent rb;
    rb.motion = PhysicsMotion.dynamicBody;
    rb.mass = 2.0;
    rb.y = 5.0;
    dom.components().attach!RigidBodyComponent(e.reference(), rb);
    dom.components().attach!ColliderComponent(e.reference());
    assert(dom.start() == DomainStatus.success);

    assert(physics.setGravity(dom.id(), PhysicsVector(0, -4.0, 0)) == PhysicsStatus.success);
    assert(dom.advanceRealTime(50_000_000) == 5);

    PhysicsState captured;
    assert(physics.state(e.reference(), captured) == PhysicsStatus.success);
    assert(captured.velocity.y < 0);

    // Save checkpoint via Core PersistenceManager (auto-discovers SulfurPhysicsModule participant!).
    PersistenceResult saved = engine.persistence().checkpointScope("phys-world", "cp-phys");
    assert(saved.ok(), saved.error);

    // Advance further & alter gravity, then restore checkpoint!
    assert(physics.setGravity(dom.id(), PhysicsVector(0, 10.0, 0)) == PhysicsStatus.success);
    assert(dom.advanceRealTime(50_000_000) == 5);
    PhysicsState diverged;
    assert(physics.state(e.reference(), diverged) == PhysicsStatus.success);
    assert(abs(diverged.pose.position.y - captured.pose.position.y) > 1e-4);

    PersistenceResult restored = engine.persistence().restoreScope("phys-world", "cp-phys");
    assert(restored.ok(), restored.error);

    PhysicsState afterRestore;
    assert(physics.state(e.reference(), afterRestore) == PhysicsStatus.success);
    assert(abs(afterRestore.pose.position.y - captured.pose.position.y) < 1e-6);
    assert(abs(afterRestore.velocity.y - captured.velocity.y) < 1e-6);
}

unittest
{
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().activateCapabilities([physicsCapability]) == ModuleActivationStatus.success);

    DomainConfig config;
    config.identifier = "contacts";
    config.name = "Contacts";
    config.description = "Contact events with a full runtime queue";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    foreach (index; 0 .. 2)
    {
        Entity body;
        EntityConfig identity;
        identity.name = index == 0 ? "Left" : "Right";
        assert(domain.entities().create(identity, body) == EntityStatus.success);
        auto rigid = RigidBodyComponent.init;
        rigid.x = index == 0 ? -0.2 : 0.2;
        assert(domain.components().attach(body.reference(), rigid) == ComponentStatus.success);
        assert(domain.components().attach!ColliderComponent(body.reference()) == ComponentStatus.success);
    }
    assert(domain.start() == DomainStatus.success);

    sulfur_event_type filler = sulfur_event_type(0, null, null, null, null);
    size_t pending, capacity;
    assert(sulfur_event_pending(engine.eventContext(), &pending, &capacity) == SULFUR_STATUS_SUCCESS);
    while (pending < capacity)
    {
        assert(engine.enqueueEvent(&filler, null) == SULFUR_STATUS_SUCCESS);
        assert(sulfur_event_pending(engine.eventContext(), &pending, &capacity) == SULFUR_STATUS_SUCCESS);
    }
    assert(domain.advanceManual(20_000_000) > 0);
    assert(domain.lastStatus() == DomainStatus.success);
}
