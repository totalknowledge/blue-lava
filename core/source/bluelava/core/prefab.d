// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.prefab;

public import bluelava.core.prefab_model : Prefab, PrefabActivation, PrefabComponentOverride,
    PrefabComponentTemplate, PrefabEntityTemplate, PrefabInstantiationOptions,
    PrefabInstantiationResult, PrefabPropertyValue, PrefabProvider,
    PrefabRelationshipTemplate, PrefabStatus, validatePrefabStructure;
import bluelava.core.component : ComponentStatus;
import bluelava.core.domain : Domain, DomainLifecycleState;
import bluelava.core.entity : Entity, EntityConfig, EntityOperationOutcome,
    EntityReference, EntityStatus;
import bluelava.core.prefab_model : buildValidatedComponentPayload, clonePrefab,
    discardComponentPayload, mergeInheritedPrefab, PreparedComponentPayload;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : validIdentifier;
import std.conv : to;

private void discardAll(PreparedComponentPayload[][] entityPayloads)
{
    foreach (ref perEntity; entityPayloads)
    {
        foreach (ref payload; perEntity)
        {
            discardComponentPayload(payload);
        }
    }
}

/// Engine-context-owned registry and instantiator for reusable Prefab definitions.
final class PrefabRegistry
{
    private TypeRegistry typeRegistry;
    private PrefabProvider provider;
    private Prefab[string] definitions;
    private string[] identifiers;

    this(TypeRegistry types, PrefabProvider prefabProvider = null)
    {
        typeRegistry = types;
        provider = prefabProvider;
    }

    void setProvider(PrefabProvider prefabProvider) { provider = prefabProvider; }
    PrefabProvider currentProvider() { return provider; }
    size_t count() const { return identifiers.length; }

    PrefabStatus register(Prefab prefab)
    {
        string ignored;
        return register(prefab, ignored);
    }

    PrefabStatus register(Prefab prefab, out string failedSubject)
    {
        PrefabStatus st = validatePrefabStructure(prefab, failedSubject);
        if (st != PrefabStatus.success)
        {
            return st;
        }
        if ((prefab.identifier in definitions) !is null)
        {
            failedSubject = prefab.identifier;
            return PrefabStatus.duplicateIdentifier;
        }
        definitions[prefab.identifier] = clonePrefab(prefab);
        identifiers ~= prefab.identifier;
        return PrefabStatus.success;
    }

    bool unregister(string identifier)
    {
        if ((identifier in definitions) is null)
        {
            return false;
        }
        definitions.remove(identifier);
        foreach (idx, existing; identifiers)
        {
            if (existing == identifier)
            {
                identifiers = identifiers[0 .. idx] ~ identifiers[idx + 1 .. $];
                break;
            }
        }
        return true;
    }

    bool has(string identifier)
    {
        if ((identifier in definitions) !is null)
        {
            return true;
        }
        return provider !is null && provider.prefabExists(identifier);
    }

    bool lookup(string identifier, out Prefab prefab)
    {
        string ignoredSubject;
        string ignoredReason;
        return loadOrLookupRaw(identifier, prefab, ignoredSubject, ignoredReason) == PrefabStatus.success;
    }

    Prefab[] enumerate()
    {
        Prefab[] result;
        foreach (id; identifiers)
        {
            if (auto found = id in definitions)
            {
                result ~= clonePrefab(*found);
            }
        }
        return result;
    }

    private PrefabStatus loadOrLookupRaw(string identifier, out Prefab prefab,
        out string failedSubject, out string reason)
    {
        failedSubject = null;
        if (!validIdentifier(identifier))
        {
            failedSubject = identifier;
            return PrefabStatus.invalidIdentifier;
        }
        if (auto cached = identifier in definitions)
        {
            prefab = clonePrefab(*cached);
            return PrefabStatus.success;
        }
        if (provider is null)
        {
            failedSubject = identifier;
            return PrefabStatus.prefabNotFound;
        }
        string loadError;
        Prefab loaded;
        if (!provider.loadPrefab(identifier, loaded, loadError))
        {
            failedSubject = identifier;
            reason = loadError;
            return provider.prefabExists(identifier)
                ? PrefabStatus.providerFailure : PrefabStatus.prefabNotFound;
        }
        PrefabStatus valid = validatePrefabStructure(loaded, failedSubject);
        if (valid != PrefabStatus.success)
        {
            return valid;
        }
        // Provider definitions are not retained here: caching and invalidation belong to the
        // provider (see bluelava.core.resource_cache.CachedPrefabProvider).
        prefab = loaded;
        return PrefabStatus.success;
    }

    PrefabStatus resolveMerged(string identifier, out Prefab resolved, out string failedSubject)
    {
        PrefabInstantiationResult detail;
        PrefabStatus status = resolveMergedDetailed(identifier, resolved, detail);
        failedSubject = detail.failedSubject;
        return status;
    }

    /// Resolves `identifier` through its base prefabs, recording in `detail` which prefab in the
    /// inheritance chain failed and why.
    private PrefabStatus resolveMergedDetailed(string identifier, out Prefab resolved,
        ref PrefabInstantiationResult detail)
    {
        bool[string] visiting;
        PrefabStatus status = resolveMergedChain(identifier, visiting, resolved, detail);
        if (status != PrefabStatus.success)
        {
            detail.status = status;
        }
        return status;
    }

    private PrefabStatus resolveMergedChain(string identifier, ref bool[string] visiting,
        out Prefab resolved, ref PrefabInstantiationResult detail)
    {
        detail.inheritanceChain ~= identifier;
        if ((identifier in visiting) !is null)
        {
            detail.failedSubject = identifier;
            detail.failedPrefab = identifier;
            detail.reason = "the prefab inherits from itself";
            return PrefabStatus.circularInheritance;
        }
        visiting[identifier] = true;
        scope (exit) visiting.remove(identifier);

        Prefab current;
        PrefabStatus st = loadOrLookupRaw(identifier, current, detail.failedSubject, detail.reason);
        if (st != PrefabStatus.success)
        {
            detail.failedPrefab = identifier;
            return st;
        }
        if (current.basePrefabIdentifier.length != 0)
        {
            Prefab baseResolved;
            PrefabStatus baseSt = resolveMergedChain(
                current.basePrefabIdentifier, visiting, baseResolved, detail);
            if (baseSt != PrefabStatus.success)
            {
                return baseSt;
            }
            resolved = mergeInheritedPrefab(baseResolved, current);
            if (resolved.entities.length == 0)
            {
                detail.failedSubject = identifier;
                detail.failedPrefab = identifier;
                detail.reason = "the merged prefab has no entities";
                return PrefabStatus.invalidPrefab;
            }
        }
        else
        {
            resolved = current;
        }
        detail.inheritanceChain = detail.inheritanceChain[0 .. $ - 1];
        return PrefabStatus.success;
    }

    PrefabStatus validate(string identifier, out string failedSubject)
    {
        Prefab merged;
        PrefabStatus st = resolveMerged(identifier, merged, failedSubject);
        if (st != PrefabStatus.success)
        {
            return st;
        }
        PreparedComponentPayload[][] preparedPayloads;
        PrefabInstantiationOptions noOptions;
        PrefabInstantiationResult detail;
        st = prepareValidatedEntities(null, merged, noOptions, preparedPayloads, detail);
        failedSubject = detail.failedSubject;
        discardAll(preparedPayloads);
        return st;
    }

    private PrefabStatus prepareValidatedEntities(Domain domain, const ref Prefab merged,
        const ref PrefabInstantiationOptions options,
        out PreparedComponentPayload[][] entityPayloads, ref PrefabInstantiationResult detail)
    {
        detail.failedSubject = null;
        if (merged.entities.length == 0)
        {
            detail.failedSubject = merged.identifier;
            detail.reason = "the prefab has no entities";
            return PrefabStatus.invalidPrefab;
        }

        size_t[string] localIndex;
        foreach (idx, ref const ent; merged.entities)
        {
            localIndex[ent.localId] = idx;
        }

        bool[ulong] seenExplicitIds;
        foreach (localKey, expId; options.explicitEntityIds)
        {
            if ((localKey in localIndex) is null)
            {
                detail.failedSubject = localKey;
                detail.failedEntity = localKey;
                detail.reason = "an explicit entity identifier names an entity template the prefab does not have";
                return PrefabStatus.invalidPrefab;
            }
            if (expId == 0 || (expId in seenExplicitIds) !is null)
            {
                detail.failedSubject = localKey;
                detail.failedEntity = localKey;
                detail.reason = "the explicit entity identifier is zero or repeated";
                return PrefabStatus.duplicateEntityIdentifier;
            }
            if (domain !is null)
            {
                Entity existing;
                uint resGen;
                if (domain.entities().lookup(expId, existing) ||
                    domain.entities().lookupReservedGeneration(expId, resGen))
                {
                    detail.failedSubject = localKey;
                    detail.failedEntity = localKey;
                    detail.reason = "the explicit entity identifier is already in use in the domain";
                    return PrefabStatus.duplicateEntityIdentifier;
                }
            }
            seenExplicitIds[expId] = true;
        }

        foreach (ref const ov; options.componentOverrides)
        {
            if ((ov.localId in localIndex) is null || !validIdentifier(ov.typeIdentifier))
            {
                detail.failedSubject = ov.localId ~ ":" ~ ov.typeIdentifier;
                detail.failedEntity = ov.localId;
                detail.failedComponent = ov.typeIdentifier;
                detail.reason = "the component override names an unknown entity template or an invalid type";
                return PrefabStatus.invalidPrefab;
            }
        }

        entityPayloads = new PreparedComponentPayload[][](merged.entities.length);
        bool prepared = false;
        scope (exit)
        {
            if (!prepared) { discardAll(entityPayloads); entityPayloads = null; }
        }
        foreach (entIdx, ref const ent; merged.entities)
        {
            bool[string] handledTypes;
            foreach (ref const comp; ent.components)
            {
                PrefabPropertyValue[] matchingOverrides;
                foreach (ref const ov; options.componentOverrides)
                {
                    if (ov.localId == ent.localId && ov.typeIdentifier == comp.typeIdentifier)
                    {
                        matchingOverrides ~= ov.properties;
                    }
                }
                PreparedComponentPayload payload;
                PrefabStatus compSt = buildValidatedComponentPayload(
                    typeRegistry, comp, matchingOverrides, payload, detail.failedSubject);
                if (compSt != PrefabStatus.success)
                {
                    detail.failedEntity = ent.localId;
                    detail.failedComponent = comp.typeIdentifier;
                    return compSt;
                }
                handledTypes[comp.typeIdentifier] = true;
                entityPayloads[entIdx] ~= payload;
            }

            foreach (ref const ov; options.componentOverrides)
            {
                if (ov.localId != ent.localId || (ov.typeIdentifier in handledTypes) !is null)
                {
                    continue;
                }
                PrefabComponentTemplate addedComp;
                addedComp.typeIdentifier = ov.typeIdentifier;
                PreparedComponentPayload payload;
                PrefabStatus compSt = buildValidatedComponentPayload(
                    typeRegistry, addedComp, ov.properties, payload, detail.failedSubject);
                if (compSt != PrefabStatus.success)
                {
                    detail.failedEntity = ent.localId;
                    detail.failedComponent = ov.typeIdentifier;
                    return compSt;
                }
                handledTypes[ov.typeIdentifier] = true;
                entityPayloads[entIdx] ~= payload;
            }

            foreach (ref const rel; ent.relationships)
            {
                if (rel.targetLocalId.length != 0)
                {
                    if ((rel.targetLocalId in localIndex) is null)
                    {
                        detail.failedSubject = ent.localId ~ "->" ~ rel.targetLocalId;
                        detail.failedEntity = ent.localId;
                        detail.reason = "the relationship '" ~ rel.name ~ "' targets an unknown entity template";
                        return PrefabStatus.invalidRelationshipTarget;
                    }
                }
                else if (domain !is null &&
                    domain.entities().validateLiveOrReserved(rel.externalTarget) != EntityStatus.success)
                {
                    detail.failedSubject = ent.localId ~ "->" ~ rel.name;
                    detail.failedEntity = ent.localId;
                    detail.reason = "the relationship '" ~ rel.name ~ "' targets an entity that is not live or reserved";
                    return PrefabStatus.invalidRelationshipTarget;
                }
            }
        }
        prepared = true;
        return PrefabStatus.success;
    }

    PrefabStatus instantiate(Domain domain, string identifier,
        out PrefabInstantiationResult result)
    {
        return instantiate(domain, identifier, PrefabInstantiationOptions.init, result);
    }

    PrefabStatus instantiate(Domain domain, string identifier,
        PrefabInstantiationOptions options, out PrefabInstantiationResult result)
    {
        result = PrefabInstantiationResult.init;
        if (domain is null || domain.state() == DomainLifecycleState.destroyed)
        {
            result.status = PrefabStatus.domainDestroyed;
            return result.status;
        }

        Prefab merged;
        PrefabStatus resSt = resolveMergedDetailed(identifier, merged, result);
        if (resSt != PrefabStatus.success)
        {
            return resSt;
        }
        return instantiateResolved(domain, merged, options, result);
    }

    PrefabStatus instantiateDefinition(Domain domain, Prefab prefab,
        PrefabInstantiationOptions options, out PrefabInstantiationResult result)
    {
        result = PrefabInstantiationResult.init;
        if (domain is null || domain.state() == DomainLifecycleState.destroyed)
        {
            result.status = PrefabStatus.domainDestroyed;
            return result.status;
        }
        PrefabStatus valid = validatePrefabStructure(prefab, result.failedSubject);
        if (valid != PrefabStatus.success)
        {
            result.status = valid;
            result.failedPrefab = prefab.identifier;
            return valid;
        }
        Prefab effective = prefab;
        if (prefab.basePrefabIdentifier.length != 0)
        {
            Prefab baseMerged;
            result.inheritanceChain = [prefab.identifier];
            PrefabStatus baseSt = resolveMergedDetailed(prefab.basePrefabIdentifier, baseMerged, result);
            if (baseSt != PrefabStatus.success)
            {
                return baseSt;
            }
            result.inheritanceChain = null;
            effective = mergeInheritedPrefab(baseMerged, prefab);
        }
        return instantiateResolved(domain, effective, options, result);
    }

    private PrefabStatus instantiateResolved(Domain domain, const ref Prefab merged,
        const ref PrefabInstantiationOptions options, ref PrefabInstantiationResult result)
    {
        PreparedComponentPayload[][] payloads;
        PrefabStatus prepSt = prepareValidatedEntities(domain, merged, options, payloads, result);
        if (prepSt != PrefabStatus.success)
        {
            result.status = prepSt;
            result.failedPrefab = merged.identifier;
            return prepSt;
        }
        // Payloads not yet moved into a component pool are destroyed on every failure path.
        scope (exit) discardAll(payloads);

        PrefabStatus rollBack(PrefabStatus status, string subject, string entityLocalId,
            string componentType, string reason)
        {
            foreach (alreadyCreated; result.entities)
            {
                domain.entities().destroy(alreadyCreated.entityIdentifier);
            }
            result = PrefabInstantiationResult.init;
            result.failedSubject = subject;
            result.status = status;
            result.failedPrefab = merged.identifier;
            result.failedEntity = entityLocalId;
            result.failedComponent = componentType;
            result.reason = reason;
            return status;
        }

        foreach (idx, ref const entSpec; merged.entities)
        {
            EntityConfig cfg;
            if (auto expId = entSpec.localId in options.explicitEntityIds)
            {
                cfg.identifier = *expId;
            }
            if (auto nameOv = entSpec.localId in options.nameOverrides)
            {
                cfg.name = *nameOv;
            }
            else
            {
                cfg.name = entSpec.name;
            }
            cfg.description = entSpec.description;
            cfg.definitionIdentifier = merged.identifier;
            cfg.tags = entSpec.tags.dup;
            cfg.scripts = entSpec.scripts.dup;
            if (auto extraTags = entSpec.localId in options.additionalTags)
            {
                foreach (tag; *extraTags) { cfg.tags ~= tag; }
            }

            Entity liveEnt;
            EntityOperationOutcome entOut;
            EntityStatus createSt = domain.entities().create(cfg, liveEnt, entOut);
            if (createSt != EntityStatus.success)
            {
                return rollBack(createSt == EntityStatus.duplicateIdentifier
                    ? PrefabStatus.duplicateEntityIdentifier : PrefabStatus.entityCreationFailed,
                    entSpec.localId, entSpec.localId, null,
                    "creating the entity failed with " ~ createSt.to!string);
            }
            EntityReference createdRef = entOut.reference;
            liveEnt.prefabLocalId = entSpec.localId;
            result.entities ~= createdRef;
            result.byLocalId[entSpec.localId] = createdRef;

            if (entSpec.activation == PrefabActivation.inactive)
            {
                domain.components().deferOrApplyDeactivate(createdRef);
            }
            foreach (ref compPayload; payloads[idx])
            {
                ComponentStatus cSt = domain.components().attachRaw(
                    createdRef, compPayload.typeIdentifier, compPayload.bytes);
                if (cSt != ComponentStatus.success)
                {
                    return rollBack(PrefabStatus.entityCreationFailed, compPayload.typeIdentifier,
                        entSpec.localId, compPayload.typeIdentifier,
                        "attaching the component failed with " ~ cSt.to!string);
                }
                // The pool (or its deferred queue) now owns the moved value.
                compPayload.bytes = null;
            }
        }

        result.root = result.entities[0];
        foreach (ref const entSpec; merged.entities)
        {
            EntityReference sourceRef = result.byLocalId[entSpec.localId];
            foreach (ref const rel; entSpec.relationships)
            {
                EntityReference targetRef = rel.targetLocalId.length != 0
                    ? result.byLocalId[rel.targetLocalId] : rel.externalTarget;
                EntityStatus relSt = domain.components().deferOrAddRelationship(
                    sourceRef, rel.name, targetRef);
                if (relSt != EntityStatus.success)
                {
                    return rollBack(PrefabStatus.invalidRelationshipTarget,
                        entSpec.localId ~ ":" ~ rel.name, entSpec.localId, null,
                        "adding the relationship '" ~ rel.name ~ "' failed with " ~ relSt.to!string);
                }
            }
        }
        result.status = PrefabStatus.success;
        return PrefabStatus.success;
    }
}
