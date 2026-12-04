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
        string ignored;
        return loadOrLookupRaw(identifier, prefab, ignored) == PrefabStatus.success;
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
        out string failedSubject)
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
            failedSubject = loadError.length != 0 ? loadError : identifier;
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
        bool[string] visiting;
        return resolveMergedChain(identifier, visiting, resolved, failedSubject);
    }

    private PrefabStatus resolveMergedChain(string identifier, ref bool[string] visiting,
        out Prefab resolved, out string failedSubject)
    {
        if ((identifier in visiting) !is null)
        {
            failedSubject = identifier;
            return PrefabStatus.circularInheritance;
        }
        visiting[identifier] = true;
        scope (exit) visiting.remove(identifier);

        Prefab current;
        PrefabStatus st = loadOrLookupRaw(identifier, current, failedSubject);
        if (st != PrefabStatus.success)
        {
            return st;
        }
        if (current.basePrefabIdentifier.length == 0)
        {
            resolved = current;
            return PrefabStatus.success;
        }

        Prefab baseResolved;
        PrefabStatus baseSt = resolveMergedChain(
            current.basePrefabIdentifier, visiting, baseResolved, failedSubject);
        if (baseSt != PrefabStatus.success)
        {
            return baseSt;
        }
        resolved = mergeInheritedPrefab(baseResolved, current);
        if (resolved.entities.length == 0)
        {
            failedSubject = identifier;
            return PrefabStatus.invalidPrefab;
        }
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
        st = prepareValidatedEntities(null, merged, noOptions, preparedPayloads, failedSubject);
        discardAll(preparedPayloads);
        return st;
    }

    private PrefabStatus prepareValidatedEntities(Domain domain, const ref Prefab merged,
        const ref PrefabInstantiationOptions options,
        out PreparedComponentPayload[][] entityPayloads, out string failedSubject)
    {
        failedSubject = null;
        if (merged.entities.length == 0)
        {
            failedSubject = merged.identifier;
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
                failedSubject = localKey;
                return PrefabStatus.invalidPrefab;
            }
            if (expId == 0 || (expId in seenExplicitIds) !is null)
            {
                failedSubject = localKey;
                return PrefabStatus.duplicateEntityIdentifier;
            }
            if (domain !is null)
            {
                Entity existing;
                uint resGen;
                if (domain.entities().lookup(expId, existing) ||
                    domain.entities().lookupReservedGeneration(expId, resGen))
                {
                    failedSubject = localKey;
                    return PrefabStatus.duplicateEntityIdentifier;
                }
            }
            seenExplicitIds[expId] = true;
        }

        foreach (ref const ov; options.componentOverrides)
        {
            if ((ov.localId in localIndex) is null || !validIdentifier(ov.typeIdentifier))
            {
                failedSubject = ov.localId ~ ":" ~ ov.typeIdentifier;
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
                    typeRegistry, comp, matchingOverrides, payload, failedSubject);
                if (compSt != PrefabStatus.success)
                {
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
                    typeRegistry, addedComp, ov.properties, payload, failedSubject);
                if (compSt != PrefabStatus.success)
                {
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
                        failedSubject = ent.localId ~ "->" ~ rel.targetLocalId;
                        return PrefabStatus.invalidRelationshipTarget;
                    }
                }
                else if (domain !is null &&
                    domain.entities().validateLiveOrReserved(rel.externalTarget) != EntityStatus.success)
                {
                    failedSubject = ent.localId ~ "->" ~ rel.name;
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
        PrefabStatus resSt = resolveMerged(identifier, merged, result.failedSubject);
        if (resSt != PrefabStatus.success)
        {
            result.status = resSt;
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
            return valid;
        }
        Prefab effective = prefab;
        if (prefab.basePrefabIdentifier.length != 0)
        {
            Prefab baseMerged;
            PrefabStatus baseSt = resolveMerged(
                prefab.basePrefabIdentifier, baseMerged, result.failedSubject);
            if (baseSt != PrefabStatus.success)
            {
                result.status = baseSt;
                return baseSt;
            }
            effective = mergeInheritedPrefab(baseMerged, prefab);
        }
        return instantiateResolved(domain, effective, options, result);
    }

    private PrefabStatus instantiateResolved(Domain domain, const ref Prefab merged,
        const ref PrefabInstantiationOptions options, ref PrefabInstantiationResult result)
    {
        PreparedComponentPayload[][] payloads;
        PrefabStatus prepSt = prepareValidatedEntities(
            domain, merged, options, payloads, result.failedSubject);
        if (prepSt != PrefabStatus.success)
        {
            result.status = prepSt;
            return prepSt;
        }
        // Payloads not yet moved into a component pool are destroyed on every failure path.
        scope (exit) discardAll(payloads);

        PrefabStatus rollBack(PrefabStatus status, string subject)
        {
            foreach (alreadyCreated; result.entities)
            {
                domain.entities().destroy(alreadyCreated.entityIdentifier);
            }
            result = PrefabInstantiationResult.init;
            result.failedSubject = subject;
            result.status = status;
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
                    entSpec.localId);
            }
            EntityReference createdRef = entOut.reference;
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
                    return rollBack(PrefabStatus.entityCreationFailed, compPayload.typeIdentifier);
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
                        entSpec.localId ~ ":" ~ rel.name);
                }
            }
        }
        result.status = PrefabStatus.success;
        return PrefabStatus.success;
    }
}
