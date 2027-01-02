// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence_participant;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : Entity, EntityReference, PersistentEntityId;
import bluelava.core.persistence_model;
import bluelava.core.types : PropertyDescriptor;
import std.conv : to;

/// Canonical coarse restoration stages ordered by engine dependency.
/// Within each stage, participants are further ordered by `restoreDependencies()`.
enum PersistenceRestoreStage : uint
{
    configuration = 10,
    entities = 20,
    components = 30,
    relationships = 40,
    systemsAndCapabilities = 50,
    scriptsAndGameData = 60,
    activation = 70,
}

/// Context passed to participants during state capture.
struct PersistenceCaptureContext
{
    EngineContext engine;
    PersistenceScopeDefinition scopeDef;
    PersistencePolicy policy;
    PersistenceOperationMode mode = PersistenceOperationMode.checkpoint;
    bool incremental = false;
    ulong lastCapturedSequence = 0;
    string[] requiredResources;
    private bool[string] seenResources;

    /// Records a resource reference required by the captured state (deduplicated).
    void recordRequiredResource(string resourceIdentifier)
    {
        if (resourceIdentifier.length == 0)
        {
            return;
        }
        if ((resourceIdentifier in seenResources) is null)
        {
            seenResources[resourceIdentifier] = true;
            requiredResources ~= resourceIdentifier;
        }
    }

    bool permitsDomain(string domainIdentifier) const
    {
        if (!policy.includeDomains)
        {
            return false;
        }
        return matchesPersistenceRules(policy.domainRules, domainIdentifier, true);
    }

    bool permitsEntity(const Entity entity) const
    {
        if (!policy.includeEntities || entity is null)
        {
            return false;
        }
        if (policy.entityDefinitionRules.length != 0)
        {
            if (!matchesPersistenceRules(policy.entityDefinitionRules, entity.definitionId(), true))
            {
                return false;
            }
        }
        if (policy.entityTagRules.length != 0)
        {
            bool hasInclude = false;
            foreach (ref rule; policy.entityTagRules)
            {
                if (rule.include)
                {
                    hasInclude = true;
                    break;
                }
            }
            bool matchedInclude = !hasInclude;
            foreach (tag; entity.tags())
            {
                foreach (ref rule; policy.entityTagRules)
                {
                    if (persistencePatternMatches(rule.target, tag))
                    {
                        if (!rule.include)
                        {
                            return false;
                        }
                        matchedInclude = true;
                    }
                }
            }
            if (!matchedInclude)
            {
                return false;
            }
        }
        return true;
    }

    bool permitsComponent(string componentTypeIdentifier) const
    {
        if (!policy.includeComponents)
        {
            return false;
        }
        return matchesPersistenceRules(policy.componentRules, componentTypeIdentifier, true);
    }

    bool permitsProperty(string componentTypeIdentifier, const PropertyDescriptor prop) const
    {
        return propertySelectedByPolicy(policy.propertyRules,
            componentTypeIdentifier, prop.identifier, prop.persistence);
    }

    bool permitsParticipant(string participantIdentifier) const
    {
        return matchesPersistenceRules(policy.participantRules, participantIdentifier, true);
    }

    bool permitsGameData(string key) const
    {
        if (!policy.includeGameData)
        {
            return false;
        }
        return matchesPersistenceRules(policy.gameDataRules, key, true);
    }
}

/// Context passed to participants during validation, restoration, and transient reconstruction.
struct PersistenceRestoreContext
{
    EngineContext engine;
    PersistenceScopeDefinition scopeDef;
    PersistencePolicy policy;
    PersistenceRecordMetadata metadata;
    bool stagedValidationOnly = false;
    bool incrementalRestore = false;
    ulong[string] remappedDomainIds;
    EntityReference[string] remappedEntities;
    string[] restoredDomains;
    private bool[string] restoredDomainSet;
    private bool[string] stagedDomainSet;
    private bool[string] stagedEntitySet;

    /// Notes that the save being validated contains a domain. Returns false when it already did.
    bool stageDomain(string domainIdentifier)
    {
        if (domainIdentifier in stagedDomainSet) return false;
        stagedDomainSet[domainIdentifier] = true;
        return true;
    }

    /// Notes that the save being validated contains an entity. Returns false when it already did.
    bool stageEntity(string domainIdentifier, ulong entityIdentifier)
    {
        string key = entityMapKey(domainIdentifier, entityIdentifier);
        if (key in stagedEntitySet) return false;
        stagedEntitySet[key] = true;
        return true;
    }

    /// Whether a domain is in the save being validated or exists already.
    bool knowsDomain(string domainIdentifier)
    {
        Domain domain;
        return (domainIdentifier in stagedDomainSet) !is null ||
            (engine !is null && engine.domains().lookup(domainIdentifier, domain));
    }

    /// Whether an entity is in the save being validated or exists already.
    bool knowsEntity(string domainIdentifier, ulong entityIdentifier)
    {
        if (entityMapKey(domainIdentifier, entityIdentifier) in stagedEntitySet) return true;
        Domain domain;
        Entity entity;
        return engine !is null && engine.domains().lookup(domainIdentifier, domain) &&
            domain.entities().lookup(entityIdentifier, entity);
    }

    static string entityMapKey(string domainName, ulong persistentEntityId)
    {
        return domainName ~ ":" ~ persistentEntityId.to!string;
    }

    void registerRemappedEntity(string domainName, ulong savedEntityId, EntityReference liveRef)
    {
        remappedEntities[entityMapKey(domainName, savedEntityId)] = liveRef;
    }

    bool resolveEntityReference(PersistentEntityId persistentId, out EntityReference liveRef)
    {
        if (!persistentId.isValid())
        {
            return false;
        }
        string key = entityMapKey(persistentId.domainName, persistentId.entityIdentifier);
        if (auto found = key in remappedEntities)
        {
            liveRef = *found;
            return true;
        }
        if (engine !is null)
        {
            Domain domain;
            if (engine.domains().lookup(persistentId.domainName, domain))
            {
                Entity ent;
                if (domain.entities().lookup(persistentId.entityIdentifier, ent))
                {
                    liveRef = ent.reference();
                    return true;
                }
            }
        }
        return false;
    }

    void markDomainRestored(string domainIdentifier)
    {
        if (domainIdentifier.length != 0 && (domainIdentifier in restoredDomainSet) is null)
        {
            restoredDomainSet[domainIdentifier] = true;
            restoredDomains ~= domainIdentifier;
        }
    }

    bool isDomainRestored(string domainIdentifier) const
    {
        return (domainIdentifier in restoredDomainSet) !is null;
    }
}

/// Registered schema migration callback transforming entries from `fromVersion` to `toVersion`.
alias PersistenceMigrationFn = bool delegate(uint fromVersion, uint toVersion,
    ref PersistenceEntry[] entries, out string error);

/// Registered schema migration handler for a participant, or for a component type when
/// `participantIdentifier` is the type's identifier.
struct PersistenceMigrationHandler
{
    string participantIdentifier;
    uint fromVersion;
    uint toVersion;
    PersistenceMigrationFn migrate;
}

/// Library-neutral persistence participant interface implemented by Core subsystems,
/// capability modules, systems, and game-specific modules.
/// Active `EngineModule`s implementing this interface are discovered automatically.
interface PersistenceParticipant
{
    /// Stable unique participant identifier (e.g. `"bluelava.physics.sulfur"`).
    string participantIdentifier() const;

    /// Schema version emitted by this participant.
    uint persistenceSchemaVersion() const;

    /// Restoration stage ordering this participant relative to Core and other subsystems.
    PersistenceRestoreStage restoreStage() const;

    /// Scope identifiers this participant applies to; empty means all scopes permitted by policy.
    string[] applicableScopes() const;

    /// Participant identifiers that must restore before this participant.
    string[] restoreDependencies() const;

    /// Captures complete state selected by the active scope and policy.
    PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error);

    /// Captures incremental state changes and deletions since the previous capture.
    PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error);

    /// Validates incoming entries before mutating live runtime state.
    PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error);

    /// Restores persistent state from validated entries.
    PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error);

    /// Reconstructs transient native or derived resources after state restoration completes.
    PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error);

    /// Migrates entries from an older saved schema version to `toVersion`.
    PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error);

    /// Releases any persistence-specific caches or tracking state held by this participant.
    void releasePersistenceResources();
}
