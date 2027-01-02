// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.persistence_core_participants;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainConfig, DomainLifecycleState, DomainStatus,
    DomainStepMode, validateDomainConfig;
import bluelava.core.entity_model : Entity, EntityConfig, EntityLifecycleState,
    EntityReference, EntityStatus, PersistentEntityId;
import bluelava.core.persistence_migration : convertNumber;
import bluelava.core.persistence_model;
import bluelava.core.persistence_participant;
import bluelava.core.persistence_storage : persistenceEntryCompositeKey;
import bluelava.core.resource : ResourceId, ResourceProvider;
import bluelava.core.system : SystemDescriptor, SystemStatus;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : PropertyDescriptor, PropertyMapEntry, PropertyPersistence,
    PropertyReferenceKind, PropertyValue, PropertyValueKind, TypeDescriptor,
    TypeRegistrationStatus;
import std.conv : to;
import std.string : indexOf;

enum string coreDomainsParticipantId = "bluelava.core.domains";
enum string coreEntitiesParticipantId = "bluelava.core.entities";
enum string coreComponentsParticipantId = "bluelava.core.components";
enum string coreRelationshipsParticipantId = "bluelava.core.relationships";
enum string coreSystemsParticipantId = "bluelava.core.systems";
enum string coreGameDataParticipantId = "bluelava.core.game-data";

private PropertyValue encodeStringArray(const string[] values)
{
    PropertyValue[] items;
    items.reserve(values.length);
    foreach (v; values)
    {
        items ~= propString(v);
    }
    return propArray(items);
}

private string[] decodeStringArray(const PropertyValue val)
{
    string[] result;
    if (val.kind != PropertyValueKind.array)
    {
        return result;
    }
    foreach (ref item; val.arrayValue)
    {
        if (item.kind == PropertyValueKind.string)
        {
            result ~= item.stringValue;
        }
    }
    return result;
}

/// Core participant persisting Domain configuration (including `maxElapsedNanoseconds`
/// and `maxFixedSteps`), lifecycle state, simulation time, accumulators, and domain data.
final class CoreDomainPersistenceParticipant : PersistenceParticipant
{
    private PropertyValue[string][string] domainData;
    private bool[string][string] lastCapturedKeysByScope;
    private DomainLifecycleState[string] pendingLifecycleRestore;

    void setDomainData(string domainIdentifier, string key, PropertyValue value)
    {
        if (domainIdentifier.length == 0 || key.length == 0)
        {
            return;
        }
        domainData[domainIdentifier][key] = clonePropertyValue(value);
    }

    bool getDomainData(string domainIdentifier, string key, out PropertyValue value) const
    {
        auto domMap = domainIdentifier in domainData;
        if (domMap is null) return false;
        auto found = key in *domMap;
        if (found is null) return false;
        value = clonePropertyValue(*found);
        return true;
    }

    bool deleteDomainData(string domainIdentifier, string key)
    {
        auto domMap = domainIdentifier in domainData;
        if (domMap is null) return false;
        if ((key in *domMap) is null) return false;
        (*domMap).remove(key);
        return true;
    }

    void clearDomainData(string domainIdentifier)
    {
        domainData.remove(domainIdentifier);
        pendingLifecycleRestore.remove(domainIdentifier);
    }

    override string participantIdentifier() const { return coreDomainsParticipantId; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.configuration; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return null; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.policy.includeDomains || context.engine is null)
        {
            return PersistenceStatus.success;
        }
        bool[string] currentKeys;
        foreach (domain; context.engine.domains().enumerate())
        {
            if (domain is null || domain.state() == DomainLifecycleState.destroyed)
            {
                continue;
            }
            if (!context.permitsDomain(domain.identifier()))
            {
                continue;
            }
            DomainConfig cfg = domain.config();
            foreach (scriptId; cfg.scripts)
            {
                context.recordRequiredResource(scriptId);
            }
            PropertyMapEntry[] extraData;
            if (auto dMap = cfg.identifier in domainData)
            {
                foreach (k, ref v; *dMap)
                {
                    extraData ~= PropertyMapEntry(k, clonePropertyValue(v));
                }
            }
            PropertyValue payload = propMap([
                PropertyMapEntry("identifier", propString(cfg.identifier)),
                PropertyMapEntry("name", propString(cfg.name)),
                PropertyMapEntry("description", propString(cfg.description)),
                PropertyMapEntry("timeScale", propFloat(cfg.timeScale)),
                PropertyMapEntry("fixedDeltaNanoseconds", propUint(cfg.fixedDeltaNanoseconds)),
                PropertyMapEntry("updateIntervalNanoseconds", propUint(cfg.updateIntervalNanoseconds)),
                PropertyMapEntry("maxElapsedNanoseconds", propUint(cfg.maxElapsedNanoseconds)),
                PropertyMapEntry("maxFixedSteps", propUint(cfg.maxFixedSteps)),
                PropertyMapEntry("stepMode", propInt(cast(long) cfg.stepMode)),
                PropertyMapEntry("scripts", encodeStringArray(cfg.scripts)),
                PropertyMapEntry("lifecycleState", propInt(cast(long) domain.state())),
                PropertyMapEntry("elapsedRealNanoseconds", propUint(domain.elapsedRealNanosecondsValue())),
                PropertyMapEntry("elapsedSimulationNanoseconds", propUint(domain.elapsedSimulationNanoseconds())),
                PropertyMapEntry("fixedRemainderNanoseconds", propUint(domain.fixedRemainderNanoseconds())),
                PropertyMapEntry("variableRemainderNanoseconds", propUint(domain.variableRemainderNanoseconds())),
                PropertyMapEntry("domainData", propMap(extraData)),
            ]);
            string key = "domain:" ~ cfg.identifier;
            currentKeys[key] = true;
            entries ~= PersistenceEntry(participantIdentifier(), key, persistenceSchemaVersion(), false, payload);
        }
        lastCapturedKeysByScope[context.scopeDef.identifier] = currentKeys;
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        bool[string] previous;
        if (auto prev = context.scopeDef.identifier in lastCapturedKeysByScope)
        {
            foreach (k, v; *prev)
            {
                previous[k] = v;
            }
        }
        PersistenceStatus status = captureState(context, entries, error);
        if (status != PersistenceStatus.success)
        {
            return status;
        }
        auto current = context.scopeDef.identifier in lastCapturedKeysByScope;
        foreach (oldKey; previous.byKey)
        {
            if (current is null || (oldKey in *current) is null)
            {
                deletedKeys ~= persistenceEntryCompositeKey(participantIdentifier(), oldKey);
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed domain persistence record '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
            DomainConfig cfg;
            if (!decodeDomainConfig(entry.payload, cfg, error))
            {
                return PersistenceStatus.validationFailed;
            }
            if (!validateDomainConfig(cfg))
            {
                error = "Invalid persisted DomainConfig for domain '" ~ cfg.identifier ~ "'";
                return PersistenceStatus.validationFailed;
            }
            if (!context.stageDomain(cfg.identifier))
            {
                error = "Domain '" ~ cfg.identifier ~ "' is saved twice";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        pendingLifecycleRestore.clear();
        foreach (ref entry; entries)
        {
            if (entry.deleted)
            {
                if (entry.recordKey.length > 7 && entry.recordKey[0 .. 7] == "domain:")
                {
                    string domId = entry.recordKey[7 .. $];
                    Domain existing;
                    if (context.engine.domains().lookup(domId, existing))
                    {
                        cast(void) context.engine.domains().destroy(domId);
                    }
                    domainData.remove(domId);
                }
                continue;
            }
            DomainConfig cfg;
            if (!decodeDomainConfig(entry.payload, cfg, error))
            {
                return PersistenceStatus.corruptedData;
            }
            Domain domain;
            if (!context.engine.domains().lookup(cfg.identifier, domain))
            {
                DomainStatus st = context.engine.domains().create(cfg, domain);
                if (st != DomainStatus.success)
                {
                    error = "Failed to create persisted domain '" ~ cfg.identifier ~ "': " ~ st.to!string;
                    return PersistenceStatus.restoreFailed;
                }
            }
            else
            {
                DomainStatus st = domain.applyRestoredConfig(cfg);
                if (st != DomainStatus.success)
                {
                    error = "Failed to apply config to domain '" ~ cfg.identifier ~ "': " ~ st.to!string;
                    return PersistenceStatus.restoreFailed;
                }
            }

            ulong elapsedReal = propMapUint(entry.payload, "elapsedRealNanoseconds", 0);
            ulong simNs = propMapUint(entry.payload, "elapsedSimulationNanoseconds", 0);
            ulong fixedRem = propMapUint(entry.payload, "fixedRemainderNanoseconds", 0);
            ulong varRem = propMapUint(entry.payload, "variableRemainderNanoseconds", 0);
            cast(void) domain.restoreTimingState(elapsedReal, simNs, fixedRem, varRem);

            PropertyValue dataVal;
            if (propMapGet(entry.payload, "domainData", dataVal) && dataVal.kind == PropertyValueKind.map)
            {
                PropertyValue[string] restoredMap;
                foreach (ref item; dataVal.mapValue)
                {
                    restoredMap[item.key] = clonePropertyValue(item.value);
                }
                domainData[cfg.identifier] = restoredMap;
            }
            else
            {
                domainData.remove(cfg.identifier);
            }

            long rawState = propMapInt(entry.payload, "lifecycleState", cast(long) DomainLifecycleState.created);
            if (rawState >= cast(long) DomainLifecycleState.created &&
                rawState <= cast(long) DomainLifecycleState.stopped)
            {
                pendingLifecycleRestore[cfg.identifier] = cast(DomainLifecycleState) rawState;
            }
            context.remappedDomainIds[cfg.identifier] = domain.id();
            context.markDomainRestored(cfg.identifier);
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        foreach (domId, targetState; pendingLifecycleRestore)
        {
            Domain domain;
            if (!context.engine.domains().lookup(domId, domain))
            {
                continue;
            }
            if (targetState == DomainLifecycleState.running)
            {
                if (domain.state() == DomainLifecycleState.created ||
                    domain.state() == DomainLifecycleState.stopped)
                {
                    cast(void) domain.start();
                }
                else if (domain.state() == DomainLifecycleState.paused)
                {
                    cast(void) domain.resume();
                }
            }
            else if (targetState == DomainLifecycleState.paused)
            {
                if (domain.state() == DomainLifecycleState.created ||
                    domain.state() == DomainLifecycleState.stopped)
                {
                    if (domain.start() == DomainStatus.success)
                    {
                        cast(void) domain.pause();
                    }
                }
                else if (domain.state() == DomainLifecycleState.running)
                {
                    cast(void) domain.pause();
                }
            }
            else if (targetState == DomainLifecycleState.stopped)
            {
                if (domain.state() == DomainLifecycleState.running ||
                    domain.state() == DomainLifecycleState.paused)
                {
                    cast(void) domain.stop();
                }
            }
        }
        pendingLifecycleRestore.clear();
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        domainData.clear();
        lastCapturedKeysByScope.clear();
        pendingLifecycleRestore.clear();
    }

    private static bool decodeDomainConfig(const PropertyValue mapVal, out DomainConfig cfg, out string error)
    {
        cfg.identifier = propMapString(mapVal, "identifier");
        cfg.name = propMapString(mapVal, "name");
        cfg.description = propMapString(mapVal, "description");
        cfg.timeScale = propMapFloat(mapVal, "timeScale", 1.0);
        cfg.fixedDeltaNanoseconds = propMapUint(mapVal, "fixedDeltaNanoseconds", 16_666_667);
        cfg.updateIntervalNanoseconds = propMapUint(mapVal, "updateIntervalNanoseconds", 16_666_667);
        cfg.maxElapsedNanoseconds = propMapUint(mapVal, "maxElapsedNanoseconds", 250_000_000);
        ulong maxSteps = propMapUint(mapVal, "maxFixedSteps", 64);
        if (maxSteps > uint.max)
        {
            error = "Persisted maxFixedSteps exceeds uint range";
            return false;
        }
        cfg.maxFixedSteps = cast(uint) maxSteps;
        long rawMode = propMapInt(mapVal, "stepMode", cast(long) DomainStepMode.variable);
        if (rawMode < cast(long) DomainStepMode.fixed || rawMode > cast(long) DomainStepMode.manual)
        {
            error = "Invalid persisted DomainStepMode";
            return false;
        }
        cfg.stepMode = cast(DomainStepMode) rawMode;
        PropertyValue scriptsVal;
        if (propMapGet(mapVal, "scripts", scriptsVal))
        {
            cfg.scripts = decodeStringArray(scriptsVal);
        }
        error = null;
        return true;
    }
}

/// Core participant persisting entities: stable ID, metadata, activation state,
/// prefab/resource references, runtime-created entities, and deletion tracking.
final class CoreEntityPersistenceParticipant : PersistenceParticipant
{
    private bool[string][string] capturedEntitiesByScope;

    override string participantIdentifier() const { return coreEntitiesParticipantId; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.entities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreDomainsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.policy.includeEntities || context.engine is null)
        {
            return PersistenceStatus.success;
        }
        bool[string] currentKeys;
        foreach (domain; context.engine.domains().enumerate())
        {
            if (domain is null || domain.state() == DomainLifecycleState.destroyed)
            {
                continue;
            }
            if (!context.permitsDomain(domain.identifier()))
            {
                continue;
            }
            foreach (entity; domain.entities().enumerate())
            {
                if (entity is null || entity.state() == EntityLifecycleState.destroyed)
                {
                    continue;
                }
                if (!context.permitsEntity(entity))
                {
                    continue;
                }
                if (entity.definitionId().length != 0)
                {
                    context.recordRequiredResource(entity.definitionId());
                }
                foreach (scriptId; entity.scripts())
                {
                    context.recordRequiredResource(scriptId);
                }
                string key = "entity:" ~ domain.identifier() ~ ":" ~ entity.id().to!string;
                currentKeys[key] = true;
                PropertyValue payload = propMap([
                    PropertyMapEntry("domain", propString(domain.identifier())),
                    PropertyMapEntry("entityId", propUint(entity.id())),
                    PropertyMapEntry("name", propString(entity.name())),
                    PropertyMapEntry("description", propString(entity.description())),
                    PropertyMapEntry("definitionId", propString(entity.definitionId())),
                    PropertyMapEntry("localId", propString(entity.localId())),
                    PropertyMapEntry("active", propBool(entity.state() == EntityLifecycleState.active)),
                    PropertyMapEntry("tags", encodeStringArray(entity.tags())),
                    PropertyMapEntry("scripts", encodeStringArray(entity.scripts())),
                ]);
                entries ~= PersistenceEntry(participantIdentifier(), key, persistenceSchemaVersion(), false, payload);
            }
        }
        capturedEntitiesByScope[context.scopeDef.identifier] = currentKeys;
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        bool[string] previous;
        if (auto prev = context.scopeDef.identifier in capturedEntitiesByScope)
        {
            foreach (k, v; *prev) previous[k] = v;
        }
        PersistenceStatus status = captureState(context, entries, error);
        if (status != PersistenceStatus.success) return status;
        auto current = context.scopeDef.identifier in capturedEntitiesByScope;
        foreach (oldKey; previous.byKey)
        {
            if (current is null || (oldKey in *current) is null)
            {
                deletedKeys ~= persistenceEntryCompositeKey(participantIdentifier(), oldKey);
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed entity persistence record '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
            string dom = propMapString(entry.payload, "domain");
            ulong entityId = propMapUint(entry.payload, "entityId", 0);
            if (dom.length == 0 || entityId == 0)
            {
                error = "Persisted entity record missing domain or entityId";
                return PersistenceStatus.corruptedData;
            }
            if (!context.knowsDomain(dom))
            {
                error = "Saved entity " ~ entityId.to!string ~ " belongs to domain '" ~ dom ~
                    "', which is not in the save";
                return PersistenceStatus.missingDependency;
            }
            if (!context.stageEntity(dom, entityId))
            {
                error = "Entity " ~ dom ~ ":" ~ entityId.to!string ~ " is saved twice";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        bool[ulong][string] persistedIdsByDomain;
        bool[string] touchedDomains;

        foreach (ref entry; entries)
        {
            if (entry.deleted)
            {
                string dom;
                ulong eid;
                if (parseEntityRecordKey(entry.recordKey, dom, eid))
                {
                    Domain domain;
                    if (context.engine.domains().lookup(dom, domain))
                    {
                        Entity existing;
                        if (domain.entities().lookup(eid, existing))
                        {
                            cast(void) domain.entities().destroy(eid);
                        }
                    }
                }
                continue;
            }

            string domName = propMapString(entry.payload, "domain");
            ulong entityId = propMapUint(entry.payload, "entityId", 0);
            touchedDomains[domName] = true;
            persistedIdsByDomain[domName][entityId] = true;

            Domain domain;
            if (!context.engine.domains().lookup(domName, domain))
            {
                error = "Target domain '" ~ domName ~ "' not found while restoring entity " ~ entityId.to!string;
                return PersistenceStatus.missingDependency;
            }

            Entity entity;
            PropertyValue savedScripts;
            cast(void) propMapGet(entry.payload, "scripts", savedScripts);
            if (domain.entities().lookup(entityId, entity) &&
                (entity.definitionId() != propMapString(entry.payload, "definitionId") ||
                entity.scripts() != decodeStringArray(savedScripts)))
            {
                // Another entity got this identifier after the save. The saved one has other scripts, which
                // an entity only gets when it is created.
                cast(void) domain.entities().destroy(entityId);
            }
            if (!domain.entities().lookup(entityId, entity))
            {
                EntityConfig cfg;
                cfg.identifier = entityId;
                cfg.name = propMapString(entry.payload, "name");
                cfg.description = propMapString(entry.payload, "description");
                cfg.definitionIdentifier = propMapString(entry.payload, "definitionId");
                PropertyValue tagsVal;
                if (propMapGet(entry.payload, "tags", tagsVal))
                {
                    cfg.tags = decodeStringArray(tagsVal);
                }
                PropertyValue scriptsVal;
                if (propMapGet(entry.payload, "scripts", scriptsVal))
                {
                    cfg.scripts = decodeStringArray(scriptsVal);
                }
                EntityStatus st = domain.entities().create(cfg, entity);
                if (st != EntityStatus.success || entity is null)
                {
                    error = "Failed to restore entity " ~ entityId.to!string ~ ": " ~ st.to!string;
                    return PersistenceStatus.restoreFailed;
                }
            }
            else
            {
                entity.setName(propMapString(entry.payload, "name"));
                entity.setDescription(propMapString(entry.payload, "description"));
                foreach (existingTag; entity.tags())
                {
                    entity.removeTag(existingTag);
                }
                PropertyValue tagsVal;
                if (propMapGet(entry.payload, "tags", tagsVal))
                {
                    foreach (tag; decodeStringArray(tagsVal))
                    {
                        entity.addTag(tag);
                    }
                }
            }

            // Older saves do not have it.
            entity.prefabLocalId = propMapString(entry.payload, "localId", entity.prefabLocalId);

            bool active = propMapBool(entry.payload, "active", true);
            if (active && entity.state() == EntityLifecycleState.inactive)
            {
                cast(void) domain.entities().activate(entityId);
            }
            else if (!active && entity.state() == EntityLifecycleState.active)
            {
                cast(void) domain.entities().deactivate(entityId);
            }

            context.registerRemappedEntity(domName, entityId, entity.reference());
        }

        // For full checkpoints, remove entities in participating restored domains that are
        // no longer present in the saved snapshot so deleted entities stay deleted.
        if (!context.incrementalRestore)
        {
            foreach (domName; context.restoredDomains)
            {
                touchedDomains[domName] = true;
            }
            foreach (domName; touchedDomains.byKey)
            {
                Domain domain;
                if (!context.engine.domains().lookup(domName, domain)) continue;
                auto keepSet = domName in persistedIdsByDomain;
                Entity[] current = domain.entities().enumerate();
                foreach (ent; current)
                {
                    if (ent is null) continue;
                    // Only remove entities that match the policy scope
                    PersistenceCaptureContext fakeCap;
                    fakeCap.policy = context.policy;
                    if (!fakeCap.permitsEntity(ent)) continue;
                    if (keepSet is null || (ent.id() in *keepSet) is null)
                    {
                        cast(void) domain.entities().destroy(ent.id());
                    }
                }
            }
        }

        // Rebuild tracking table for future incremental captures.
        bool[string] restoredKeys;
        foreach (ref entry; entries)
        {
            if (!entry.deleted)
            {
                restoredKeys[entry.recordKey] = true;
            }
        }
        capturedEntitiesByScope[context.scopeDef.identifier] = restoredKeys;
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        capturedEntitiesByScope.clear();
    }

    private static bool parseEntityRecordKey(string key, out string domainName, out ulong entityId)
    {
        if (key.length <= 7 || key[0 .. 7] != "entity:") return false;
        string rest = key[7 .. $];
        ptrdiff_t sep = indexOf(rest, ':');
        if (sep <= 0 || sep + 1 >= rest.length) return false;
        domainName = rest[0 .. sep];
        try
        {
            entityId = rest[sep + 1 .. $].to!ulong;
            return entityId != 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

/// Core participant persisting entity components using TypeRegistry metadata,
/// PropertyPersistence eligibility, custom serializers, and active policy rules.
final class CoreComponentPersistenceParticipant : PersistenceParticipant
{
    private bool[string][string] capturedComponentsByScope;

    override string participantIdentifier() const { return coreComponentsParticipantId; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.components; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreEntitiesParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.policy.includeComponents || context.engine is null)
        {
            return PersistenceStatus.success;
        }
        bool[string] currentKeys;
        foreach (domain; context.engine.domains().enumerate())
        {
            if (domain is null || domain.state() == DomainLifecycleState.destroyed) continue;
            if (!context.permitsDomain(domain.identifier())) continue;

            foreach (entity; domain.entities().enumerate())
            {
                if (entity is null || entity.state() == EntityLifecycleState.destroyed) continue;
                if (!context.permitsEntity(entity)) continue;

                foreach (typeId; domain.components().componentTypes(entity.id()))
                {
                    if (!context.permitsComponent(typeId)) continue;

                    TypeDescriptor desc;
                    if (!context.engine.types().lookup(typeId, desc)) continue;

                    void* raw = domain.components().getRaw(entity.id(), typeId);
                    if (raw is null) continue;

                    PropertyMapEntry[] fields;
                    fields ~= PropertyMapEntry("domain", propString(domain.identifier()));
                    fields ~= PropertyMapEntry("entityId", propUint(entity.id()));
                    fields ~= PropertyMapEntry("typeIdentifier", propString(typeId));
                    fields ~= PropertyMapEntry("schemaVersion", propUint(desc.schemaVersion));

                    if (desc.serialize !is null)
                    {
                        PropertyValue customVal;
                        if (!desc.serialize(raw, customVal))
                        {
                            error = "Custom serializer failed for component '" ~ typeId ~ "'";
                            return PersistenceStatus.captureFailed;
                        }
                        fields ~= PropertyMapEntry("customPayload", clonePropertyValue(customVal));
                    }
                    else
                    {
                        PropertyMapEntry[] propEntries;
                        foreach (prop; desc.properties)
                        {
                            if (!prop.readable) continue;
                            if (prop.persistence == PropertyPersistence.runtimeOnly) continue;
                            if (prop.valueKind == PropertyValueKind.unsupported) continue;
                            if (!context.permitsProperty(typeId, prop)) continue;

                            PropertyValue val;
                            if (domain.components().getProperty(entity.id(), typeId, prop.identifier, val) !=
                                ComponentStatus.success)
                            {
                                continue;
                            }
                            if (prop.referenceKind == PropertyReferenceKind.resource &&
                                val.kind == PropertyValueKind.string &&
                                val.stringValue.length != 0)
                            {
                                context.recordRequiredResource(val.stringValue);
                            }
                            propEntries ~= PropertyMapEntry(prop.identifier, clonePropertyValue(val));
                        }
                        fields ~= PropertyMapEntry("properties", propMap(propEntries));
                    }

                    string key = "comp:" ~ domain.identifier() ~ ":" ~ entity.id().to!string ~ ":" ~ typeId;
                    currentKeys[key] = true;
                    entries ~= PersistenceEntry(participantIdentifier(), key,
                        desc.schemaVersion, false, propMap(fields));
                }
            }
        }
        capturedComponentsByScope[context.scopeDef.identifier] = currentKeys;
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        bool[string] previous;
        if (auto prev = context.scopeDef.identifier in capturedComponentsByScope)
        {
            foreach (k, v; *prev) previous[k] = v;
        }
        PersistenceStatus status = captureState(context, entries, error);
        if (status != PersistenceStatus.success) return status;
        auto current = context.scopeDef.identifier in capturedComponentsByScope;
        foreach (oldKey; previous.byKey)
        {
            if (current is null || (oldKey in *current) is null)
            {
                deletedKeys ~= persistenceEntryCompositeKey(participantIdentifier(), oldKey);
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed component persistence record '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
            string typeId = propMapString(entry.payload, "typeIdentifier");
            string domName = propMapString(entry.payload, "domain");
            ulong entityId = propMapUint(entry.payload, "entityId", 0);
            if (typeId.length == 0 || domName.length == 0 || entityId == 0)
            {
                error = "Persisted component missing domain, entityId, or typeIdentifier";
                return PersistenceStatus.corruptedData;
            }
            TypeDescriptor desc;
            if (!context.engine.types().lookup(typeId, desc))
            {
                error = "Component type '" ~ typeId ~ "' is not registered";
                return PersistenceStatus.missingDependency;
            }
            if (!context.knowsEntity(domName, entityId))
            {
                error = "Entity " ~ domName ~ ":" ~ entityId.to!string ~ " of the saved component '" ~
                    typeId ~ "' is not in the save";
                return PersistenceStatus.missingDependency;
            }
            PropertyValue custom;
            if (propMapGet(entry.payload, "customPayload", custom) &&
                !validateCustomPayload(desc, custom, error))
            {
                return PersistenceStatus.validationFailed;
            }
            PropertyValue propsMap;
            if (propMapGet(entry.payload, "properties", propsMap) && propsMap.kind == PropertyValueKind.map)
            {
                foreach (ref pe; propsMap.mapValue)
                {
                    foreach (ref prop; desc.properties)
                    {
                        if (prop.identifier == pe.key && !validateProperty(typeId, prop, pe.value, error))
                        {
                            return PersistenceStatus.validationFailed;
                        }
                    }
                    foreach (prop; desc.properties)
                    {
                        if (prop.identifier == pe.key &&
                            prop.referenceKind == PropertyReferenceKind.resource &&
                            pe.value.kind == PropertyValueKind.string &&
                            pe.value.stringValue.length != 0)
                        {
                            string provId;
                            ResourceId resId;
                            ResourceProvider prov = context.engine.resources().resolve(
                                pe.value.stringValue, provId, resId);
                            if (prov !is null && !prov.exists(resId))
                            {
                                error = "Persisted resource reference '" ~ pe.value.stringValue ~
                                    "' does not exist";
                                return PersistenceStatus.missingDependency;
                            }
                        }
                    }
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        bool[string][string] persistedTypesByEntity;

        foreach (ref entry; entries)
        {
            if (entry.deleted)
            {
                string dom;
                ulong eid;
                string typeId;
                if (parseComponentRecordKey(entry.recordKey, dom, eid, typeId))
                {
                    Domain domain;
                    if (context.engine.domains().lookup(dom, domain) &&
                        domain.components().has(eid, typeId))
                    {
                        cast(void) domain.components().remove(eid, typeId);
                    }
                }
                continue;
            }

            string domName = propMapString(entry.payload, "domain");
            ulong savedEntityId = propMapUint(entry.payload, "entityId", 0);
            string typeId = propMapString(entry.payload, "typeIdentifier");

            EntityReference liveRef;
            if (!context.resolveEntityReference(PersistentEntityId(domName, savedEntityId), liveRef))
            {
                error = "Entity " ~ domName ~ ":" ~ savedEntityId.to!string ~
                    " not found while restoring component '" ~ typeId ~ "'";
                return PersistenceStatus.missingDependency;
            }

            Domain domain;
            if (!context.engine.domains().lookup(liveRef.domainName, domain))
            {
                error = "Domain '" ~ liveRef.domainName ~ "' not found";
                return PersistenceStatus.missingDependency;
            }

            TypeDescriptor desc;
            if (!context.engine.types().lookup(typeId, desc))
            {
                error = "Component type '" ~ typeId ~ "' is not registered";
                return PersistenceStatus.missingDependency;
            }

            string entityKey = liveRef.domainName ~ ":" ~ liveRef.entityIdentifier.to!string;
            persistedTypesByEntity[entityKey][typeId] = true;

            if (!domain.components().has(liveRef.entityIdentifier, typeId))
            {
                ComponentStatus attachStatus = domain.components().attachRaw(liveRef.entityIdentifier, typeId);
                if (attachStatus != ComponentStatus.success)
                {
                    error = "Failed to attach component '" ~ typeId ~ "': " ~ attachStatus.to!string;
                    return PersistenceStatus.restoreFailed;
                }
            }

            void* raw = domain.components().getRaw(liveRef.entityIdentifier, typeId);
            if (raw is null)
            {
                error = "Component storage unavailable for '" ~ typeId ~ "'";
                return PersistenceStatus.restoreFailed;
            }

            PropertyValue customPayload;
            if (propMapGet(entry.payload, "customPayload", customPayload))
            {
                if (desc.deserialize is null)
                {
                    error = "Component '" ~ typeId ~ "' has custom payload but no deserializer";
                    return PersistenceStatus.restoreFailed;
                }
                if (!desc.deserialize(raw, customPayload))
                {
                    error = "Custom deserializer failed for component '" ~ typeId ~ "'";
                    return PersistenceStatus.restoreFailed;
                }
            }
            else
            {
                PropertyValue propsMap;
                if (propMapGet(entry.payload, "properties", propsMap) &&
                    propsMap.kind == PropertyValueKind.map)
                {
                    foreach (ref propEntry; propsMap.mapValue)
                    {
                        bool isRuntimeOnly = false;
                        bool foundProp = false;
                        bool isWritable = false;
                        foreach (prop; desc.properties)
                        {
                            if (prop.identifier == propEntry.key)
                            {
                                foundProp = true;
                                isRuntimeOnly = (prop.persistence == PropertyPersistence.runtimeOnly);
                                isWritable = prop.writable;
                                break;
                            }
                        }
                        if (!foundProp || isRuntimeOnly || !isWritable)
                        {
                            continue;
                        }
                        ComponentStatus setStatus = domain.components().setProperty(
                            liveRef.entityIdentifier, typeId, propEntry.key, propEntry.value);
                        if (setStatus != ComponentStatus.success)
                        {
                            error = "Failed to restore property '" ~ typeId ~ "." ~ propEntry.key ~
                                "': " ~ setStatus.to!string;
                            return PersistenceStatus.restoreFailed;
                        }
                    }
                }
            }
        }

        // For full checkpoints, remove components on restored entities that match policy
        // but were absent from the saved snapshot.
        if (!context.incrementalRestore)
        {
            foreach (key, liveRef; context.remappedEntities)
            {
                Domain domain;
                if (!context.engine.domains().lookup(liveRef.domainName, domain)) continue;
                string entityKey = liveRef.domainName ~ ":" ~ liveRef.entityIdentifier.to!string;
                auto keepTypes = entityKey in persistedTypesByEntity;
                foreach (existingType; domain.components().componentTypes(liveRef.entityIdentifier))
                {
                    if (!matchesPersistenceRules(context.policy.componentRules, existingType, true))
                    {
                        continue;
                    }
                    if (keepTypes is null || (existingType in *keepTypes) is null)
                    {
                        cast(void) domain.components().remove(liveRef.entityIdentifier, existingType);
                    }
                }
            }
        }

        bool[string] restoredKeys;
        foreach (ref entry; entries)
        {
            if (!entry.deleted) restoredKeys[entry.recordKey] = true;
        }
        capturedComponentsByScope[context.scopeDef.identifier] = restoredKeys;
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        capturedComponentsByScope.clear();
    }

    /// Checks without a component what setting the property on one would refuse.
    private static bool validateProperty(string type, const ref PropertyDescriptor property,
        const PropertyValue value, out string error)
    {
        if (!property.writable || property.persistence == PropertyPersistence.runtimeOnly)
        {
            return true;
        }
        string name = "Saved property '" ~ type ~ "." ~ property.identifier ~ "'";
        if (value.kind != property.valueKind)
        {
            error = name ~ " is " ~ value.kind.to!string ~ ", and the component needs " ~
                property.valueKind.to!string;
            return false;
        }
        double number = value.floatingValue;
        if (value.kind == PropertyValueKind.signedInteger)
        {
            number = value.signedValue;
        }
        else if (value.kind == PropertyValueKind.unsignedInteger)
        {
            number = value.unsignedValue;
        }
        if ((property.hasMinimum && number < property.minimum) ||
            (property.hasMaximum && number > property.maximum))
        {
            error = name ~ " is out of range";
            return false;
        }
        return true;
    }

    /// Tries a custom deserializer on a component that no entity has.
    private static bool validateCustomPayload(const ref TypeDescriptor type, const PropertyValue payload,
        out string error)
    {
        if (type.deserialize is null)
        {
            error = "Component '" ~ type.identifier ~ "' has custom payload but no deserializer";
            return false;
        }
        if (type.construct is null || type.destroy is null)
        {
            return true;
        }
        void* trial = type.construct();
        if (trial is null)
        {
            return true;
        }
        scope (exit) type.destroy(trial);
        if (!type.deserialize(trial, payload))
        {
            error = "Custom deserializer failed for component '" ~ type.identifier ~ "'";
            return false;
        }
        return true;
    }

    /// Gives migrated numbers the kind that the component's property has now, where nothing is lost.
    package void convertProperties(TypeRegistry types, ref PersistenceEntry[] entries)
    {
        foreach (ref entry; entries)
        {
            TypeDescriptor type;
            PropertyValue saved;
            if (entry.participantIdentifier != coreComponentsParticipantId || entry.deleted ||
                !types.lookup(propMapString(entry.payload, "typeIdentifier"), type) ||
                !propMapGet(entry.payload, "properties", saved) || saved.kind != PropertyValueKind.map)
            {
                continue;
            }
            PropertyMapEntry[] values;
            foreach (ref value; saved.mapValue)
            {
                PropertyValueKind kind = value.value.kind;
                foreach (ref property; type.properties)
                {
                    if (property.identifier == value.key)
                    {
                        kind = property.valueKind;
                    }
                }
                values ~= PropertyMapEntry(value.key, convertNumber(value.value, kind));
            }
            PropertyMapEntry[] fields;
            foreach (ref field; entry.payload.mapValue)
            {
                fields ~= PropertyMapEntry(field.key,
                    field.key == "properties" ? propMap(values) : clonePropertyValue(field.value));
            }
            entry.payload = propMap(fields);
        }
    }

    private static bool parseComponentRecordKey(string key, out string domainName,
        out ulong entityId, out string typeId)
    {
        if (key.length <= 5 || key[0 .. 5] != "comp:") return false;
        string rest = key[5 .. $];
        ptrdiff_t first = indexOf(rest, ':');
        if (first <= 0 || first + 1 >= rest.length) return false;
        domainName = rest[0 .. first];
        string afterDom = rest[first + 1 .. $];
        ptrdiff_t second = indexOf(afterDom, ':');
        if (second <= 0 || second + 1 >= afterDom.length) return false;
        try
        {
            entityId = afterDom[0 .. second].to!ulong;
            typeId = afterDom[second + 1 .. $];
            return entityId != 0 && typeId.length != 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

/// Core participant persisting entity relationships using stable PersistentEntityIds.
final class CoreRelationshipPersistenceParticipant : PersistenceParticipant
{
    private bool[string][string] capturedByScope;

    override string participantIdentifier() const { return coreRelationshipsParticipantId; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.relationships; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreComponentsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.policy.includeEntities || context.engine is null)
        {
            return PersistenceStatus.success;
        }
        bool[string] currentKeys;
        foreach (domain; context.engine.domains().enumerate())
        {
            if (domain is null || domain.state() == DomainLifecycleState.destroyed) continue;
            if (!context.permitsDomain(domain.identifier())) continue;

            foreach (entity; domain.entities().enumerate())
            {
                if (entity is null || entity.state() == EntityLifecycleState.destroyed) continue;
                if (!context.permitsEntity(entity)) continue;

                string[] relNames = entity.relationshipNames();
                if (relNames.length == 0) continue;

                PropertyValue[] relEntries;
                foreach (relName; relNames)
                {
                    foreach (target; entity.related(relName))
                    {
                        relEntries ~= propMap([
                            PropertyMapEntry("name", propString(relName)),
                            PropertyMapEntry("targetDomain", propString(target.domainName)),
                            PropertyMapEntry("targetEntityId", propUint(target.entityIdentifier)),
                        ]);
                    }
                }
                if (relEntries.length == 0) continue;

                string key = "rel:" ~ domain.identifier() ~ ":" ~ entity.id().to!string;
                currentKeys[key] = true;
                entries ~= PersistenceEntry(participantIdentifier(), key, persistenceSchemaVersion(), false,
                    propMap([
                        PropertyMapEntry("domain", propString(domain.identifier())),
                        PropertyMapEntry("entityId", propUint(entity.id())),
                        PropertyMapEntry("relationships", propArray(relEntries)),
                    ]));
            }
        }
        capturedByScope[context.scopeDef.identifier] = currentKeys;
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        bool[string] previous;
        if (auto prev = context.scopeDef.identifier in capturedByScope)
        {
            foreach (k, v; *prev) previous[k] = v;
        }
        PersistenceStatus status = captureState(context, entries, error);
        if (status != PersistenceStatus.success) return status;
        auto current = context.scopeDef.identifier in capturedByScope;
        foreach (oldKey; previous.byKey)
        {
            if (current is null || (oldKey in *current) is null)
            {
                deletedKeys ~= persistenceEntryCompositeKey(participantIdentifier(), oldKey);
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed relationship record";
                return PersistenceStatus.corruptedData;
            }
            string domName = propMapString(entry.payload, "domain");
            ulong entityId = propMapUint(entry.payload, "entityId", 0);
            if (!context.knowsEntity(domName, entityId))
            {
                error = "Source entity " ~ domName ~ ":" ~ entityId.to!string ~
                    " of saved relationships is not in the save";
                return PersistenceStatus.missingDependency;
            }
            PropertyValue rels;
            if (!propMapGet(entry.payload, "relationships", rels) || rels.kind != PropertyValueKind.array)
            {
                error = "Relationship record missing relationships array";
                return PersistenceStatus.corruptedData;
            }
            foreach (ref item; rels.arrayValue)
            {
                if (propMapString(item, "name").length == 0 ||
                    propMapString(item, "targetDomain").length == 0 ||
                    propMapUint(item, "targetEntityId", 0) == 0)
                {
                    error = "Malformed relationship entry";
                    return PersistenceStatus.corruptedData;
                }
                if (!context.knowsEntity(propMapString(item, "targetDomain"),
                    propMapUint(item, "targetEntityId", 0)))
                {
                    error = "Relationship '" ~ propMapString(item, "name") ~ "' of entity " ~ domName ~ ":" ~
                        entityId.to!string ~ " leads to an entity that is not in the save";
                    return PersistenceStatus.missingDependency;
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        // Clear existing relationships on restored entities for full checkpoints.
        if (!context.incrementalRestore)
        {
            foreach (key, liveRef; context.remappedEntities)
            {
                Domain domain;
                if (!context.engine.domains().lookup(liveRef.domainName, domain)) continue;
                Entity ent;
                if (!domain.entities().lookup(liveRef.entityIdentifier, ent)) continue;
                foreach (relName; ent.relationshipNames())
                {
                    foreach (target; ent.related(relName))
                    {
                        cast(void) domain.entities().removeRelationship(ent.id(), relName, target);
                    }
                }
            }
        }

        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            string domName = propMapString(entry.payload, "domain");
            ulong entityId = propMapUint(entry.payload, "entityId", 0);

            EntityReference sourceRef;
            if (!context.resolveEntityReference(PersistentEntityId(domName, entityId), sourceRef))
            {
                error = "Source entity " ~ domName ~ ":" ~ entityId.to!string ~
                    " missing when restoring relationships";
                return PersistenceStatus.missingDependency;
            }
            Domain domain;
            if (!context.engine.domains().lookup(sourceRef.domainName, domain))
            {
                error = "Domain '" ~ sourceRef.domainName ~ "' not found";
                return PersistenceStatus.missingDependency;
            }

            PropertyValue rels;
            if (!propMapGet(entry.payload, "relationships", rels) || rels.kind != PropertyValueKind.array)
            {
                continue;
            }
            foreach (ref item; rels.arrayValue)
            {
                string relName = propMapString(item, "name");
                string targetDom = propMapString(item, "targetDomain");
                ulong targetId = propMapUint(item, "targetEntityId", 0);
                EntityReference targetRef;
                if (!context.resolveEntityReference(PersistentEntityId(targetDom, targetId), targetRef))
                {
                    error = "Relationship '" ~ relName ~ "' target " ~ targetDom ~ ":" ~
                        targetId.to!string ~ " does not exist";
                    return PersistenceStatus.missingDependency;
                }
                EntityStatus st = domain.entities().addRelationship(
                    sourceRef.entityIdentifier, relName, targetRef);
                if (st != EntityStatus.success)
                {
                    error = "Failed to restore relationship '" ~ relName ~ "': " ~ st.to!string;
                    return PersistenceStatus.restoreFailed;
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        capturedByScope.clear();
    }
}

/// Core participant persisting system enabled/disabled state and explicitly registered system data.
/// Never serializes system implementations or executable code.
final class CoreSystemPersistenceParticipant : PersistenceParticipant
{
    private PropertyValue[string][string] systemData;

    void setSystemData(string domainIdentifier, string systemIdentifier, string key, PropertyValue value)
    {
        if (domainIdentifier.length == 0 || systemIdentifier.length == 0 || key.length == 0)
        {
            return;
        }
        string composite = domainIdentifier ~ ":" ~ systemIdentifier;
        systemData[composite][key] = clonePropertyValue(value);
    }

    bool getSystemData(string domainIdentifier, string systemIdentifier, string key, out PropertyValue value) const
    {
        string composite = domainIdentifier ~ ":" ~ systemIdentifier;
        auto foundMap = composite in systemData;
        if (foundMap is null) return false;
        auto found = key in *foundMap;
        if (found is null) return false;
        value = clonePropertyValue(*found);
        return true;
    }

    bool deleteSystemData(string domainIdentifier, string systemIdentifier, string key)
    {
        string composite = domainIdentifier ~ ":" ~ systemIdentifier;
        auto foundMap = composite in systemData;
        if (foundMap is null) return false;
        if ((key in *foundMap) is null) return false;
        (*foundMap).remove(key);
        return true;
    }

    override string participantIdentifier() const { return coreSystemsParticipantId; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreDomainsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.policy.includeSystems || context.engine is null)
        {
            return PersistenceStatus.success;
        }
        foreach (domain; context.engine.domains().enumerate())
        {
            if (domain is null || domain.state() == DomainLifecycleState.destroyed) continue;
            if (!context.permitsDomain(domain.identifier())) continue;

            foreach (sysDesc; domain.systems().enumerate())
            {
                if (!context.permitsParticipant(sysDesc.identifier)) continue;
                string composite = domain.identifier() ~ ":" ~ sysDesc.identifier;
                PropertyMapEntry[] extra;
                if (auto foundMap = composite in systemData)
                {
                    foreach (k, ref v; *foundMap)
                    {
                        extra ~= PropertyMapEntry(k, clonePropertyValue(v));
                    }
                }
                string key = "system:" ~ composite;
                entries ~= PersistenceEntry(participantIdentifier(), key, persistenceSchemaVersion(), false,
                    propMap([
                        PropertyMapEntry("domain", propString(domain.identifier())),
                        PropertyMapEntry("system", propString(sysDesc.identifier)),
                        PropertyMapEntry("enabled", propBool(domain.systems().isEnabled(sysDesc.identifier))),
                        PropertyMapEntry("data", propMap(extra)),
                    ]));
            }
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map ||
                propMapString(entry.payload, "domain").length == 0 ||
                propMapString(entry.payload, "system").length == 0)
            {
                error = "Malformed system persistence entry";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            string domName = propMapString(entry.payload, "domain");
            string sysId = propMapString(entry.payload, "system");
            bool enabled = propMapBool(entry.payload, "enabled", true);

            Domain domain;
            if (context.engine.domains().lookup(domName, domain))
            {
                SystemDescriptor desc;
                if (domain.systems().lookup(sysId, desc))
                {
                    SystemStatus st = domain.systems().setEnabled(sysId, enabled);
                    if (st != SystemStatus.success)
                    {
                        error = "Failed to restore enabled state for system '" ~ sysId ~ "'";
                        return PersistenceStatus.restoreFailed;
                    }
                }
            }

            string composite = domName ~ ":" ~ sysId;
            PropertyValue dataVal;
            if (propMapGet(entry.payload, "data", dataVal) && dataVal.kind == PropertyValueKind.map)
            {
                PropertyValue[string] restored;
                foreach (ref item; dataVal.mapValue)
                {
                    restored[item.key] = clonePropertyValue(item.value);
                }
                systemData[composite] = restored;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        systemData.clear();
    }
}

/// Core participant persisting explicitly registered game data and persistent script state
/// independently of entities and components, partitioned by scope with incremental tracking.
final class GameDataPersistenceParticipant : PersistenceParticipant
{
    private PropertyValue[string][string] dataByScope;
    private bool[string][string] dirtyByScope;
    private bool[string][string] deletedByScope;

    void setValue(string scopeIdentifier, string key, PropertyValue value)
    {
        if (scopeIdentifier.length == 0 || key.length == 0) return;
        dataByScope[scopeIdentifier][key] = clonePropertyValue(value);
        dirtyByScope[scopeIdentifier][key] = true;
        if (auto del = scopeIdentifier in deletedByScope)
        {
            (*del).remove(key);
        }
    }

    bool getValue(string scopeIdentifier, string key, out PropertyValue value) const
    {
        auto scopeMap = scopeIdentifier in dataByScope;
        if (scopeMap is null) return false;
        auto found = key in *scopeMap;
        if (found is null) return false;
        value = clonePropertyValue(*found);
        return true;
    }

    bool deleteValue(string scopeIdentifier, string key)
    {
        auto scopeMap = scopeIdentifier in dataByScope;
        if (scopeMap is null || (key in *scopeMap) is null)
        {
            return false;
        }
        (*scopeMap).remove(key);
        if (auto dirty = scopeIdentifier in dirtyByScope)
        {
            (*dirty).remove(key);
        }
        deletedByScope[scopeIdentifier][key] = true;
        return true;
    }

    string[] keys(string scopeIdentifier) const
    {
        string[] result;
        if (auto scopeMap = scopeIdentifier in dataByScope)
        {
            foreach (k; (*scopeMap).byKey)
            {
                result ~= k;
            }
        }
        return result;
    }

    void clearScope(string scopeIdentifier)
    {
        dataByScope.remove(scopeIdentifier);
        dirtyByScope.remove(scopeIdentifier);
        deletedByScope.remove(scopeIdentifier);
    }

    override string participantIdentifier() const { return coreGameDataParticipantId; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.scriptsAndGameData; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreRelationshipsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        if (!context.policy.includeGameData)
        {
            return PersistenceStatus.success;
        }
        if (auto scopeMap = context.scopeDef.identifier in dataByScope)
        {
            foreach (k, ref v; *scopeMap)
            {
                if (!context.permitsGameData(k)) continue;
                entries ~= PersistenceEntry(participantIdentifier(), "data:" ~ k,
                    persistenceSchemaVersion(), false, clonePropertyValue(v));
            }
        }
        dirtyByScope.remove(context.scopeDef.identifier);
        deletedByScope.remove(context.scopeDef.identifier);
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        error = null;
        if (!context.policy.includeGameData)
        {
            return PersistenceStatus.success;
        }
        auto scopeMap = context.scopeDef.identifier in dataByScope;
        if (auto dirty = context.scopeDef.identifier in dirtyByScope)
        {
            foreach (k; (*dirty).byKey)
            {
                if (!context.permitsGameData(k)) continue;
                if (scopeMap !is null)
                {
                    if (auto found = k in *scopeMap)
                    {
                        entries ~= PersistenceEntry(participantIdentifier(), "data:" ~ k,
                            persistenceSchemaVersion(), false, clonePropertyValue(*found));
                    }
                }
            }
        }
        if (auto del = context.scopeDef.identifier in deletedByScope)
        {
            foreach (k; (*del).byKey)
            {
                if (!context.permitsGameData(k)) continue;
                deletedKeys ~= persistenceEntryCompositeKey(participantIdentifier(), "data:" ~ k);
            }
        }
        dirtyByScope.remove(context.scopeDef.identifier);
        deletedByScope.remove(context.scopeDef.identifier);
        return PersistenceStatus.success;
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.recordKey.length <= 5 || entry.recordKey[0 .. 5] != "data:")
            {
                error = "Malformed game data key '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        string scopeId = context.scopeDef.identifier;
        if (!context.incrementalRestore)
        {
            dataByScope.remove(scopeId);
        }
        foreach (ref entry; entries)
        {
            string key = entry.recordKey[5 .. $];
            if (entry.deleted)
            {
                if (auto m = scopeId in dataByScope)
                {
                    (*m).remove(key);
                }
                continue;
            }
            dataByScope[scopeId][key] = clonePropertyValue(entry.payload);
        }
        dirtyByScope.remove(scopeId);
        deletedByScope.remove(scopeId);
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        dataByScope.clear();
        dirtyByScope.clear();
        deletedByScope.clear();
    }
}
