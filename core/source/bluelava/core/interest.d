// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.interest;

import bluelava.core.domain : Domain;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.participant : ParticipantId;

/// Decides which entities of a domain a participant receives. Games supply policies; a spatial
/// policy evaluates positions through Sulfur's scene and math APIs rather than a Blue Lava spatial
/// index. Replication asks once per participant, domain and replication pass, and always adds the
/// entities the participant owns or controls.
interface InterestPolicy
{
    /// Sets `interested[i]` for each of `candidates`, which are the domain's replicated entities.
    /// `interested` has the same length as `candidates` and starts false.
    void select(ParticipantId participant, Domain domain, const(EntityReference)[] candidates,
        bool[] interested);
}

/// The default policy: a member of a domain receives every replicated entity in it.
final class EverythingInterestPolicy : InterestPolicy
{
    override void select(ParticipantId participant, Domain domain, const(EntityReference)[] candidates,
        bool[] interested)
    {
        interested[] = true;
    }
}
