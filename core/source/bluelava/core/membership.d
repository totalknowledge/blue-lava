// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.membership;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.participant;
import bluelava.core.types : validIdentifier;
import bluelava.sulfur.native;
import std.stdio : stderr;

/// Prefix of the default admission permission. A domain without an explicit policy admits
/// participants holding `bluelava.domain.join.<domain identifier>`, so granting
/// `bluelava.domain.join.*` admits a participant to every domain.
enum domainJoinPermissionPrefix = "bluelava.domain.join.";

/// Admission rules for one domain.
struct DomainMembershipPolicy
{
    string domainIdentifier;
    /// Permission a participant needs to be admitted. Empty uses
    /// `bluelava.domain.join.<domainIdentifier>`.
    string admissionPermission;
    /// Largest number of members at once. 0 means unlimited.
    uint maximumParticipants;
}

enum MembershipStatus : uint
{
    success = 0,
    invalidArgument,
    participantNotFound,
    participantNotJoined,
    domainNotFound,
    permissionDenied,
    domainFull,
    alreadyMember,
    notMember,
    contextDestroyed,
}

enum DomainMembershipChange : uint
{
    admitted = 0,
    left = 1,
}

/// Why a membership ended.
enum DomainMembershipEndReason : uint
{
    none = 0,
    /// The participant left.
    requested = 1,
    /// The authority removed the participant from the domain.
    removed = 2,
    /// The participant disconnected.
    participantDisconnected = 3,
    /// The domain was destroyed.
    domainDestroyed = 4,
}

/// Sulfur event payload for every admission and departure. `domainIdentifier` is the domain's
/// stable `id()`.
struct DomainMembershipEvent
{
    ulong contextIdentifier;
    ulong participant;
    ulong domainIdentifier;
    DomainMembershipChange change;
    DomainMembershipEndReason reason;
}

/// Sulfur event type for domain membership notifications.
static immutable sulfur_event_type domainMembershipEventType = sulfur_event_type(
    DomainMembershipEvent.sizeof, null, null, null, null);

private struct DomainMembers
{
    ulong stableIdentifier;
    ulong[] participants;
}

/// Context-owned record of which participants are admitted to which domains. Admission requires a
/// `joined` participant, an existing domain, the domain's admission permission and room under its
/// participant limit. Membership ends when the participant leaves or is removed, when it
/// disconnects, and when the domain is destroyed. Owner-thread only, like the context.
final class DomainMembership
{
    private EngineContext engine;
    private DomainMembershipPolicy[string] policies;
    private DomainMembers[string] membersByDomain;
    private string[ulong] domainByStableIdentifier;
    private sulfur_event_subscription participantSubscription;
    private sulfur_event_subscription domainSubscription;
    private bool destroyed;

    package this(EngineContext owningContext)
    {
        engine = owningContext;
    }

    /// Subscribes to participant and domain lifecycle events. Called once by `EngineContext.create`.
    package sulfur_status attach()
    {
        sulfur_status status = engine.registerEvent(&participantLifecycleEventType, 0,
            &onParticipantLifecycle, cast(void*) this, &participantSubscription);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        return engine.registerEvent(&domainDestroyedEventType, 0, &onDomainDestroyed,
            cast(void*) this, &domainSubscription);
    }

    /// Sets the admission policy of a domain, replacing any earlier policy for it.
    MembershipStatus setPolicy(DomainMembershipPolicy policy)
    {
        if (!validIdentifier(policy.domainIdentifier))
        {
            return MembershipStatus.invalidArgument;
        }
        policies[policy.domainIdentifier.idup] = DomainMembershipPolicy(policy.domainIdentifier.idup,
            policy.admissionPermission.idup, policy.maximumParticipants);
        return MembershipStatus.success;
    }

    /// The domain's policy; a domain without one gets the default permission and no limit.
    DomainMembershipPolicy policy(string domainIdentifier) const
    {
        if (const(DomainMembershipPolicy)* found = domainIdentifier in policies)
        {
            DomainMembershipPolicy copy = *found;
            if (copy.admissionPermission.length == 0)
            {
                copy.admissionPermission = domainJoinPermissionPrefix ~ domainIdentifier;
            }
            return copy;
        }
        return DomainMembershipPolicy(domainIdentifier, domainJoinPermissionPrefix ~ domainIdentifier, 0);
    }

    /// Admits a `joined` participant to a domain after checking its admission permission and limit.
    MembershipStatus admit(ParticipantId participant, string domainIdentifier)
    {
        if (!ready())
        {
            return MembershipStatus.contextDestroyed;
        }
        ParticipantInfo info;
        if (!engine.participants().find(participant, info))
        {
            return MembershipStatus.participantNotFound;
        }
        if (info.state != ParticipantState.joined)
        {
            return MembershipStatus.participantNotJoined;
        }
        Domain domain;
        if (!engine.domains().lookup(domainIdentifier, domain))
        {
            return MembershipStatus.domainNotFound;
        }
        if (isMember(participant, domainIdentifier))
        {
            return MembershipStatus.alreadyMember;
        }
        DomainMembershipPolicy rules = policy(domainIdentifier);
        if (!engine.participants().permits(participant, rules.admissionPermission))
        {
            return MembershipStatus.permissionDenied;
        }
        DomainMembers* members = domainIdentifier in membersByDomain;
        if (rules.maximumParticipants != 0 && members !is null &&
            (*members).participants.length >= rules.maximumParticipants)
        {
            return MembershipStatus.domainFull;
        }
        if (members is null)
        {
            membersByDomain[domainIdentifier.idup] = DomainMembers(domain.id(), null);
            domainByStableIdentifier[domain.id()] = domainIdentifier.idup;
            members = domainIdentifier in membersByDomain;
        }
        (*members).participants ~= participant.value;
        notify(participant, (*members).stableIdentifier, DomainMembershipChange.admitted,
            DomainMembershipEndReason.none);
        return MembershipStatus.success;
    }

    /// Ends a membership. `reason` is `requested` when the participant leaves and `removed` when
    /// the authority removes it.
    MembershipStatus leave(ParticipantId participant, string domainIdentifier,
        DomainMembershipEndReason reason = DomainMembershipEndReason.requested)
    {
        if (!ready())
        {
            return MembershipStatus.contextDestroyed;
        }
        if (reason == DomainMembershipEndReason.none)
        {
            return MembershipStatus.invalidArgument;
        }
        return removeMember(participant, domainIdentifier, reason)
            ? MembershipStatus.success : MembershipStatus.notMember;
    }

    bool isMember(ParticipantId participant, string domainIdentifier) const
    {
        if (const(DomainMembers)* members = domainIdentifier in membersByDomain)
        {
            foreach (member; (*members).participants)
            {
                if (member == participant.value)
                {
                    return true;
                }
            }
        }
        return false;
    }

    /// Members of a domain in the order they were admitted.
    ParticipantId[] members(string domainIdentifier) const
    {
        ParticipantId[] result;
        if (const(DomainMembers)* members = domainIdentifier in membersByDomain)
        {
            foreach (member; (*members).participants)
            {
                result ~= ParticipantId(member);
            }
        }
        return result;
    }

    /// Domains a participant is a member of.
    string[] domainsOf(ParticipantId participant) const
    {
        string[] result;
        foreach (domainIdentifier, ref members; membersByDomain)
        {
            foreach (member; members.participants)
            {
                if (member == participant.value)
                {
                    result ~= domainIdentifier;
                    break;
                }
            }
        }
        return result;
    }

    /// Unsubscribes. Called by `EngineContext.destroy` after participants are disconnected.
    package void destroy()
    {
        if (destroyed)
        {
            return;
        }
        destroyed = true;
        foreach (subscription; [participantSubscription, domainSubscription])
        {
            if (subscription != 0)
            {
                cast(void) engine.unregisterEvent(subscription);
            }
        }
        participantSubscription = 0;
        domainSubscription = 0;
    }

    /// Ends every membership of a participant.
    package void removeParticipant(ParticipantId participant, DomainMembershipEndReason reason)
    {
        foreach (domainIdentifier; domainsOf(participant))
        {
            cast(void) removeMember(participant, domainIdentifier, reason);
        }
    }

    private bool removeMember(ParticipantId participant, string domainIdentifier,
        DomainMembershipEndReason reason)
    {
        DomainMembers* members = domainIdentifier in membersByDomain;
        if (members is null)
        {
            return false;
        }
        foreach (index, member; (*members).participants)
        {
            if (member == participant.value)
            {
                (*members).participants = (*members).participants[0 .. index] ~
                    (*members).participants[index + 1 .. $];
                notify(participant, (*members).stableIdentifier, DomainMembershipChange.left, reason);
                return true;
            }
        }
        return false;
    }

    private void removeDomain(ulong stableIdentifier)
    {
        string* domainIdentifier = stableIdentifier in domainByStableIdentifier;
        if (domainIdentifier is null)
        {
            return;
        }
        string identifier = *domainIdentifier;
        domainByStableIdentifier.remove(stableIdentifier);
        DomainMembers* members = identifier in membersByDomain;
        if (members is null || (*members).stableIdentifier != stableIdentifier)
        {
            return;
        }
        ulong[] departing = (*members).participants;
        membersByDomain.remove(identifier);
        foreach (member; departing)
        {
            notify(ParticipantId(member), stableIdentifier, DomainMembershipChange.left,
                DomainMembershipEndReason.domainDestroyed);
        }
    }

    private bool ready() const
    {
        return !destroyed && engine !is null && !engine.isDestroyed();
    }

    private void notify(ParticipantId participant, ulong domainStableIdentifier,
        DomainMembershipChange change, DomainMembershipEndReason reason)
    {
        if (engine is null || engine.isDestroyed())
        {
            return;
        }
        DomainMembershipEvent event;
        event.contextIdentifier = engine.id();
        event.participant = participant.value;
        event.domainIdentifier = domainStableIdentifier;
        event.change = change;
        event.reason = reason;
        cast(void) engine.emitEvent(&domainMembershipEventType, &event);
    }

    private extern(C) static sulfur_event_flow onParticipantLifecycle(const(void)* payload, void* user)
    {
        try
        {
            auto membership = cast(DomainMembership) user;
            auto event = cast(const(ParticipantLifecycleEvent)*) payload;
            if (event.contextIdentifier == membership.engine.id() &&
                event.currentState == ParticipantState.disconnected &&
                !event.awaitingReconnection)
            {
                membership.removeParticipant(ParticipantId(event.participant),
                    DomainMembershipEndReason.participantDisconnected);
            }
        }
        catch (Exception error)
        {
            reportHandlerFailure(error);
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private extern(C) static sulfur_event_flow onDomainDestroyed(const(void)* payload, void* user)
    {
        try
        {
            auto membership = cast(DomainMembership) user;
            auto event = cast(const(DomainDestroyedEvent)*) payload;
            if (event.contextIdentifier == membership.engine.id())
            {
                membership.removeDomain(event.domainIdentifier);
            }
        }
        catch (Exception error)
        {
            reportHandlerFailure(error);
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

private void reportHandlerFailure(Exception error)
{
    try
    {
        stderr.writeln("bluelava.core.membership: ", error.msg);
    }
    catch (Exception)
    {
    }
}
