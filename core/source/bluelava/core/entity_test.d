// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity_test;

import bluelava.core.context;
import bluelava.core.entity;
import bluelava.core.domain;

private Domain createEntityTestDomain(EngineContext context, string identifier)
{
    DomainConfig config;
    config.identifier = identifier;
    config.name = identifier;
    config.description = "Headless entity test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    DomainStatus created = context.domains().create(config, domain);
    assert(created == DomainStatus.success);
    return domain;
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    Domain domain = createEntityTestDomain(context, "bluelava.test.entities.one");
    Entity first;
    EntityConfig generated;
    generated.name = "Generated";
    generated.tags = ["test", "shared"];
    assert(domain.entities().create(generated, first) == EntityStatus.success);
    assert(first.id() != 0);
    assert(domain.entities().lookup(first.id(), first));

    Entity second;
    generated.identifier = 42;
    generated.name = "Explicit";
    generated.definitionIdentifier = "definition.shared";
    assert(domain.entities().create(generated, second) == EntityStatus.success);
    assert(second.id() == 42);

    Entity duplicate;
    assert(domain.entities().create(generated, duplicate) == EntityStatus.duplicateIdentifier);

    Entity other;
    assert(domain.entities().lookup(999, other) == false);

    assert(domain.entities().addRelationship(first.id(), "owns", second.reference()) == EntityStatus.success);
    assert(first.related("owns").length == 1);
    assert(domain.entities().removeRelationship(first.id(), "owns", second.reference()) == EntityStatus.success);

    assert(domain.entities().deactivate(first.id()) == EntityStatus.success);
    assert(first.state() == EntityLifecycleState.inactive);
    assert(domain.entities().activate(first.id()) == EntityStatus.success);
    assert(first.state() == EntityLifecycleState.active);

    assert(domain.entities().destroy(first.id()) == EntityStatus.success);
    Entity stale;
    assert(domain.entities().lookup(first.id(), stale) == false);
    assert(domain.entities().resolve(first.reference(), stale) == EntityStatus.entityNotFound);

    assert(domain.entities().count() == 1);
    assert(domain.destroy() == DomainStatus.success);
    assert(domain.state() == DomainLifecycleState.destroyed);
    assert(domain.entities().count() == 0);
    assert(domain.entities().create(EntityConfig.init, first) == EntityStatus.domainDestroyed);
    context.destroy();
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    Domain domain = createEntityTestDomain(context, "bluelava.test.entities.two");
    EntityConfig config;
    config.definitionIdentifier = "definition.shared";
    Entity one;
    Entity two;
    assert(domain.entities().create(config, one) == EntityStatus.success);
    assert(domain.entities().create(config, two) == EntityStatus.success);
    assert(one.id() != two.id());
    assert(one.definitionId() == two.definitionId());

    domain.entities().beginMutationBoundary();
    Entity deferred;
    assert(domain.entities().create(EntityConfig.init, deferred) == EntityStatus.success);
    assert(domain.entities().destroy(one.id()) == EntityStatus.success);
    assert(domain.entities().lookup(one.id(), one) == true);
    domain.entities().endMutationBoundary();
    assert(domain.entities().lookup(one.id(), one) == false);
    assert(domain.entities().count() == 2);

    context.domains().destroy(domain.identifier());
    context.destroy();
}

unittest
{
    EngineContext firstContext = EngineContext.create(EngineConfig.init);
    EngineContext secondContext = EngineContext.create(EngineConfig.init);
    Domain first = createEntityTestDomain(firstContext, "bluelava.test.entities.independent");
    Domain second = createEntityTestDomain(secondContext, "bluelava.test.entities.other");
    Entity firstEntity;
    Entity secondEntity;
    assert(first.entities().create(EntityConfig.init, firstEntity) == EntityStatus.success);
    assert(second.entities().create(EntityConfig.init, secondEntity) == EntityStatus.success);
    Entity stale;
    assert(first.entities().resolve(secondEntity.reference(), stale) == EntityStatus.entityNotFound);
    assert(first.entities().count() == 1);
    assert(second.entities().count() == 1);
    firstContext.destroy();
    secondContext.destroy();
}
