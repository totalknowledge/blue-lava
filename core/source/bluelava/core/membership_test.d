// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.membership_test;

import bluelava.core.authentication;
import bluelava.core.context;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types;
import bluelava.core.membership;
import bluelava.core.participant;
import bluelava.core.participant_test : TestAuthenticator, testCredential;
import bluelava.sulfur.native;

private struct RecordedMembershipEvents
{
    DomainMembershipEvent[] events;
}

extern(C) private sulfur_event_flow recordMembershipEvent(const(void)* payload, void* user)
{
    (cast(RecordedMembershipEvents*) user).events ~= *cast(const(DomainMembershipEvent)*) payload;
    return SULFUR_EVENT_CONTINUE;
}

package Domain createTestDomain(EngineContext ctx, string identifier)
{
    DomainConfig config;
    config.identifier = identifier;
    config.name = identifier;
    config.description = "membership test domain";
    Domain domain;
    assert(ctx.domains().create(config, domain) == DomainStatus.success);
    return domain;
}

/// Adds a remote participant that has authenticated as `principal` with `permissions`.
package ParticipantId joinRemote(EngineContext ctx, ulong handle, string principal)
{
    ParticipantId participant;
    assert(ctx.participants().addRemote(ParticipantConnection("bluelava.network", handle), participant) ==
        ParticipantStatus.success);
    assert(ctx.participants().beginAuthentication(participant) == ParticipantStatus.success);
    AuthenticationResult result;
    assert(ctx.participants().authenticate(participant, testCredential(principal), result) ==
        ParticipantStatus.success);
    return participant;
}

// Admission checks the participant's state, the domain, the admission permission and the limit,
// and every admission and departure is announced.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(
        new TestAuthenticator(["bluelava.domain.join.arena", "bluelava.domain.join.lobby"])) ==
        ParticipantStatus.success);

    RecordedMembershipEvents recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&domainMembershipEventType, 0, &recordMembershipEvent, &recorded,
        &subscription) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    Domain arena = createTestDomain(ctx, "arena");
    createTestDomain(ctx, "vault");
    DomainMembership membership = ctx.membership();
    assert(membership.setPolicy(DomainMembershipPolicy("arena", null, 2)) == MembershipStatus.success);
    assert(membership.policy("vault").admissionPermission == "bluelava.domain.join.vault");

    ParticipantId first = joinRemote(ctx, 1, "alice");
    ParticipantId second = joinRemote(ctx, 2, "bob");
    ParticipantId third = joinRemote(ctx, 3, "carol");
    ParticipantId pending;
    assert(ctx.participants().addRemote(ParticipantConnection("bluelava.network", 4), pending) ==
        ParticipantStatus.success);

    assert(membership.admit(pending, "arena") == MembershipStatus.participantNotJoined);
    assert(membership.admit(ParticipantId(999), "arena") == MembershipStatus.participantNotFound);
    assert(membership.admit(first, "missing") == MembershipStatus.domainNotFound);
    assert(membership.admit(first, "vault") == MembershipStatus.permissionDenied);
    assert(membership.admit(first, "arena") == MembershipStatus.success);
    assert(membership.admit(first, "arena") == MembershipStatus.alreadyMember);
    assert(membership.admit(second, "arena") == MembershipStatus.success);
    assert(membership.admit(third, "arena") == MembershipStatus.domainFull);
    assert(membership.members("arena") == [first, second]);
    assert(membership.isMember(second, "arena"));

    assert(membership.leave(second, "arena") == MembershipStatus.success);
    assert(membership.leave(second, "arena") == MembershipStatus.notMember);
    assert(membership.admit(third, "arena") == MembershipStatus.success);
    assert(membership.leave(third, "arena", DomainMembershipEndReason.removed) == MembershipStatus.success);

    assert(recorded.events.length == 5);
    assert(recorded.events[0].participant == first.value);
    assert(recorded.events[0].domainIdentifier == arena.id());
    assert(recorded.events[0].change == DomainMembershipChange.admitted);
    assert(recorded.events[2].change == DomainMembershipChange.left);
    assert(recorded.events[2].reason == DomainMembershipEndReason.requested);
    assert(recorded.events[4].reason == DomainMembershipEndReason.removed);
}

// Memberships end when the participant disconnects and when the domain is destroyed; local
// participants are admitted through the same checks.
unittest
{
    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    assert(ctx.participants().registerAuthenticator(new TestAuthenticator(["bluelava.domain.join.*"])) ==
        ParticipantStatus.success);

    RecordedMembershipEvents recorded;
    sulfur_event_subscription subscription;
    assert(ctx.registerEvent(&domainMembershipEventType, 0, &recordMembershipEvent, &recorded,
        &subscription) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) ctx.unregisterEvent(subscription);

    createTestDomain(ctx, "arena");
    Domain lobby = createTestDomain(ctx, "lobby");
    DomainMembership membership = ctx.membership();

    ParticipantId remote = joinRemote(ctx, 1, "alice");
    ParticipantId local;
    assert(ctx.participants().addLocal("host", "Host", ["bluelava.domain.join.lobby"], local) ==
        ParticipantStatus.success);
    assert(membership.admit(remote, "arena") == MembershipStatus.success);
    assert(membership.admit(remote, "lobby") == MembershipStatus.success);
    assert(membership.admit(local, "lobby") == MembershipStatus.success);
    assert(membership.admit(local, "arena") == MembershipStatus.permissionDenied);

    recorded.events = null;
    assert(ctx.participants().completeDisconnect(remote, ParticipantDisconnectReason.transportClosed) ==
        ParticipantStatus.success);
    assert(membership.domainsOf(remote).length == 0);
    assert(recorded.events.length == 2);
    foreach (event; recorded.events)
    {
        assert(event.reason == DomainMembershipEndReason.participantDisconnected);
    }

    recorded.events = null;
    assert(ctx.domains().destroy("lobby") == DomainStatus.success);
    assert(membership.members("lobby").length == 0);
    assert(recorded.events.length == 1);
    assert(recorded.events[0].participant == local.value);
    assert(recorded.events[0].domainIdentifier == lobby.id());
    assert(recorded.events[0].reason == DomainMembershipEndReason.domainDestroyed);

    // A domain recreated under the same identifier starts without members.
    createTestDomain(ctx, "lobby");
    assert(membership.members("lobby").length == 0);
    assert(membership.admit(local, "lobby") == MembershipStatus.success);
}
