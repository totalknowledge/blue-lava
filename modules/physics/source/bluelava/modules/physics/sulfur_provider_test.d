// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.physics.sulfur_provider_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity_model;
import bluelava.core.module_descriptors;
import bluelava.modules.physics.api;
import bluelava.modules.physics.sulfur_provider;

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
