// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.network_identity_test;

import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types;
import bluelava.core.entity_control_test : createTestEntity;
import bluelava.core.entity_model;
import bluelava.core.membership_test : createTestDomain;
import bluelava.core.network_identity;

// The authority allocates stable identifiers that are never reused; replicas bind identifiers to
// their own entities; destroyed entities and domains release their identifiers.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    NetworkEntityRegistry registry = ctx.networkEntities();
    Domain arena = createTestDomain(ctx, "arena");
    EntityReference first = createTestEntity(arena, 10);
    EntityReference second = createTestEntity(arena, 20);

    NetworkEntityId firstId, again, secondId;
    assert(registry.identify(first, firstId) == NetworkIdentityStatus.success && firstId.value == 1);
    assert(registry.identify(first, again) == NetworkIdentityStatus.success && again == firstId);
    assert(registry.identify(second, secondId) == NetworkIdentityStatus.success && secondId.value == 2);
    EntityReference resolved;
    assert(registry.resolve(firstId, resolved) && resolved == first);
    PersistentEntityId persistent;
    assert(registry.persistentId(secondId, persistent) && persistent == PersistentEntityId("arena", 20));

    EntityReference stale = first;
    stale.generation += 1;
    NetworkEntityId none;
    assert(registry.identify(stale, none) == NetworkIdentityStatus.entityNotFound);
    assert(!registry.find(stale, none));

    assert(arena.entities().destroy(10) == EntityStatus.success);
    assert(!registry.resolve(firstId, resolved));
    EntityReference recreated = createTestEntity(arena, 10);
    NetworkEntityId recreatedId;
    assert(registry.identify(recreated, recreatedId) == NetworkIdentityStatus.success && recreatedId.value == 3);

    // Replica binding.
    EntityReference replica = createTestEntity(arena, 30);
    assert(registry.bind(NetworkEntityId(40), replica) == NetworkIdentityStatus.success);
    assert(registry.bind(NetworkEntityId(40), second) == NetworkIdentityStatus.alreadyBound);
    assert(registry.bind(NetworkEntityId(0), replica) == NetworkIdentityStatus.invalidArgument);
    NetworkEntityId bound;
    assert(registry.identify(replica, bound) == NetworkIdentityStatus.success && bound.value == 40);
    registry.unbind(NetworkEntityId(40));
    assert(!registry.resolve(NetworkEntityId(40), resolved));

    assert(ctx.domains().destroy("arena") == DomainStatus.success);
    assert(registry.count() == 0);
}
