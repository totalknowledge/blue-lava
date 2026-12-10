// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.entity_control_test;

import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types;
import bluelava.core.entity_control;
import bluelava.core.entity_model;
import bluelava.core.membership;
import bluelava.core.membership_test : createTestDomain, joinRemote;
import bluelava.core.modules : ModuleExecutionEnvironment;
import bluelava.core.participant;
import bluelava.core.participant_test : TestAuthenticator;
import bluelava.core.persistence;
import bluelava.core.persistence_model : propInt;
import bluelava.core.types : PropertyValue;
import bluelava.sulfur.native;

private struct RecordedControlEvents
{
    EntityControlEvent[] events;
}

extern(C) private sulfur_event_flow recordControlEvent(const(void)* payload, void* user)
{
    (cast(RecordedControlEvents*) user).events ~= *cast(const(EntityControlEvent)*) payload;
    return SULFUR_EVENT_CONTINUE;
}

package EntityReference createTestEntity(Domain domain, ulong identifier)
{
    Entity entity;
    assert(domain.entities().create(EntityConfig(identifier, "entity"), entity) == EntityStatus.success);
    return entity.reference();
}

private EngineContext controlContext()
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    assert(ctx.participants().registerAuthenticator(new TestAuthenticator(["bluelava.domain.join.*"])) ==
        ParticipantStatus.success);
    return ctx;
}

// The authority assigns owners, owners transfer ownership and choose controllers, and every change
// is checked against membership and announced.
unittest
{
    auto ctx = controlContext();
    scope (exit) ctx.destroy();
    RecordedControlEvents recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&entityControlEventType, 0, &recordControlEvent, &recorded, &subscription) ==
        SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    Domain arena = createTestDomain(ctx, "arena");
    EntityReference crate = createTestEntity(arena, 1);
    ParticipantId alice = joinRemote(ctx, 1, "alice");
    ParticipantId bob = joinRemote(ctx, 2, "bob");
    ParticipantId outsider = joinRemote(ctx, 3, "carol");
    EntityControl control = ctx.entityControl();

    assert(control.assignOwner(crate, alice) == EntityControlStatus.notMember);
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    assert(ctx.membership().admit(bob, "arena") == MembershipStatus.success);
    assert(control.assignOwner(crate, alice) == EntityControlStatus.success);
    assert(control.owner(crate) == alice);
    assert(control.canControl(alice, crate));
    assert(!control.canControl(bob, crate));

    // Only the owner or the authority changes control.
    assert(control.assignController(crate, bob, bob) == EntityControlStatus.notPermitted);
    assert(control.assignController(crate, bob, alice) == EntityControlStatus.success);
    assert(control.canControl(bob, crate));
    assert(!control.canControl(alice, crate));
    assert(control.assignController(crate, outsider, alice) == EntityControlStatus.notMember);

    // Transferring ownership revokes the controller unless it is the new owner.
    assert(control.assignOwner(crate, outsider, alice) == EntityControlStatus.notMember);
    assert(control.assignOwner(crate, bob, alice) == EntityControlStatus.success);
    assert(control.owner(crate) == bob && control.controller(crate) == bob);
    assert(control.assignOwner(crate, alice, alice) == EntityControlStatus.notPermitted);
    assert(control.assignOwner(crate, alice) == EntityControlStatus.success);
    assert(!control.controller(crate).valid());
    EntityControlInfo info;
    assert(control.find(crate, info));
    assert(info.ownerPrincipal == "alice" && info.controllerPrincipal.length == 0);
    assert(control.ownedBy(alice) == [crate]);

    // Stale references and revocation.
    EntityReference stale = crate;
    stale.generation += 1;
    assert(control.assignOwner(stale, bob) == EntityControlStatus.entityNotFound);
    assert(control.assignOwner(crate, ParticipantId.init) == EntityControlStatus.success);
    assert(!control.find(crate, info));

    assert(recorded.events.length == 5);
    assert(recorded.events[0].owner == alice.value && recorded.events[0].previousOwner == 0);
    assert(recorded.events[1].controller == bob.value);
    assert(recorded.events[4].owner == 0 && recorded.events[4].previousOwner == alice.value);
}

// Departure policies release, destroy or retain a participant's entities; retained ownership is
// reclaimed when the principal is admitted again; destroyed entities and domains drop their records.
unittest
{
    auto ctx = controlContext();
    scope (exit) ctx.destroy();
    Domain arena = createTestDomain(ctx, "arena");
    EntityReference released = createTestEntity(arena, 1);
    EntityReference destroyed = createTestEntity(arena, 2);
    EntityReference retained = createTestEntity(arena, 3);
    EntityControl control = ctx.entityControl();
    assert(control.departurePolicy() == EntityDeparturePolicy.release);

    ParticipantId alice = joinRemote(ctx, 1, "alice");
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    assert(control.assignOwner(released, alice) == EntityControlStatus.success);
    assert(ctx.membership().leave(alice, "arena") == MembershipStatus.success);
    assert(!control.owner(released).valid());

    ParticipantId bob = joinRemote(ctx, 2, "bob");
    assert(ctx.membership().admit(bob, "arena") == MembershipStatus.success);
    assert(control.assignOwner(destroyed, bob) == EntityControlStatus.success);
    control.setDeparturePolicy(EntityDeparturePolicy.destroy);
    assert(ctx.participants().completeDisconnect(bob, ParticipantDisconnectReason.transportClosed) ==
        ParticipantStatus.success);
    Entity gone;
    assert(arena.entities().resolve(destroyed, gone) != EntityStatus.success);

    ParticipantId carol = joinRemote(ctx, 3, "carol");
    assert(ctx.membership().admit(carol, "arena") == MembershipStatus.success);
    assert(control.assignOwner(retained, carol) == EntityControlStatus.success);
    assert(control.assignController(retained, carol, carol) == EntityControlStatus.success);
    control.setDeparturePolicy(EntityDeparturePolicy.retainForPrincipal);
    assert(ctx.participants().completeDisconnect(carol, ParticipantDisconnectReason.transportFailed) ==
        ParticipantStatus.success);
    EntityControlInfo info;
    assert(control.find(retained, info));
    assert(!info.owner.valid() && info.ownerPrincipal == "carol");
    assert(!control.canControl(carol, retained));

    ParticipantId carolAgain = joinRemote(ctx, 4, "carol");
    assert(ctx.membership().admit(carolAgain, "arena") == MembershipStatus.success);
    assert(control.owner(retained) == carolAgain);
    assert(!control.controller(retained).valid() && control.canControl(carolAgain, retained));

    assert(arena.entities().destroy(retained.entityIdentifier) == EntityStatus.success);
    assert(!control.find(retained, info));

    EntityReference other = createTestEntity(arena, 4);
    assert(control.assignOwner(other, carolAgain) == EntityControlStatus.success);
    assert(ctx.domains().destroy("arena") == DomainStatus.success);
    assert(!control.find(other, info));
}

// Ownership is saved by principal and persistent entity identity and restored to the principal,
// who reclaims it when admitted to the domain.
unittest
{
    auto ctx = controlContext();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);
    auto store = new MemoryPersistenceStorageProvider("world-store");
    assert(ctx.persistence().registerStorageProvider("world-store", store) == PersistenceStatus.success);
    PersistenceScopeDefinition worldScope;
    worldScope.identifier = "world";
    worldScope.providerIdentifier = "world-store";
    worldScope.authority = PersistenceAuthority.authoritativeServer;
    assert(ctx.persistence().registerScope(worldScope) == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("world", "realm") == PersistenceStatus.success);

    Domain arena = createTestDomain(ctx, "arena");
    EntityReference crate = createTestEntity(arena, 7);
    ParticipantId alice = joinRemote(ctx, 1, "alice");
    assert(ctx.membership().admit(alice, "arena") == MembershipStatus.success);
    assert(ctx.entityControl().assignOwner(crate, alice) == EntityControlStatus.success);

    PersistenceResult saved = ctx.persistence().checkpointScope("world", "slot");
    assert(saved.ok(), saved.error);

    assert(ctx.entityControl().assignOwner(crate, ParticipantId.init) == EntityControlStatus.success);
    assert(ctx.participants().completeDisconnect(alice, ParticipantDisconnectReason.requested) ==
        ParticipantStatus.success);

    PersistenceResult restored = ctx.persistence().restoreScope("world", "slot");
    assert(restored.ok(), restored.error);
    Domain restoredArena;
    assert(ctx.domains().lookup("arena", restoredArena));
    Entity restoredCrate;
    assert(restoredArena.entities().lookup(7, restoredCrate));
    EntityControlInfo info;
    assert(ctx.entityControl().find(restoredCrate.reference(), info));
    assert(!info.owner.valid() && info.ownerPrincipal == "alice");

    ParticipantId aliceAgain = joinRemote(ctx, 2, "alice");
    assert(ctx.membership().admit(aliceAgain, "arena") == MembershipStatus.success);
    assert(ctx.entityControl().owner(restoredCrate.reference()) == aliceAgain);
}

// Participant data is keyed by principal in a server-owned scope: it is saved and restored with the
// world, and a context without local authority cannot write it.
unittest
{
    auto ctx = controlContext();
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);
    auto store = new MemoryPersistenceStorageProvider("world-store");
    assert(ctx.persistence().registerStorageProvider("world-store", store) == PersistenceStatus.success);
    PersistenceScopeDefinition worldScope;
    worldScope.identifier = "world";
    worldScope.providerIdentifier = "world-store";
    worldScope.authority = PersistenceAuthority.authoritativeServer;
    assert(ctx.persistence().registerScope(worldScope) == PersistenceStatus.success);
    PersistenceScopeDefinition prefsScope;
    prefsScope.identifier = "prefs";
    prefsScope.providerIdentifier = "world-store";
    prefsScope.authority = PersistenceAuthority.userLocal;
    assert(ctx.persistence().registerScope(prefsScope) == PersistenceStatus.success);
    assert(ctx.persistence().activateScope("world", "realm") == PersistenceStatus.success);

    PersistenceManager persistence = ctx.persistence();
    assert(persistence.setParticipantData("world", "alice", "gold", propInt(30)) == PersistenceStatus.success);
    assert(persistence.setParticipantData("world", "bob", "gold", propInt(5)) == PersistenceStatus.success);
    assert(persistence.setParticipantData("prefs", "alice", "gold", propInt(1)) ==
        PersistenceStatus.invalidConfiguration);
    assert(persistence.setParticipantData("world", "not a principal", "gold", propInt(1)) ==
        PersistenceStatus.invalidConfiguration);
    PersistenceResult saved = persistence.checkpointScope("world", "slot");
    assert(saved.ok(), saved.error);

    assert(persistence.setParticipantData("world", "alice", "gold", propInt(0)) == PersistenceStatus.success);
    PersistenceResult restored = persistence.restoreScope("world", "slot");
    assert(restored.ok(), restored.error);
    PropertyValue gold;
    assert(persistence.getParticipantData("world", "alice", "gold", gold) && gold.signedValue == 30);
    assert(persistence.getParticipantData("world", "bob", "gold", gold) && gold.signedValue == 5);

    persistence.setLocalAuthority(false);
    assert(persistence.setParticipantData("world", "alice", "gold", propInt(99)) != PersistenceStatus.success);
    assert(persistence.deleteParticipantData("world", "alice", "gold") != PersistenceStatus.success);
    assert(persistence.getParticipantData("world", "alice", "gold", gold) && gold.signedValue == 30);
}
