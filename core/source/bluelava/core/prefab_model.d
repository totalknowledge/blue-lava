// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.prefab_model;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : PropertyDescriptor, PropertyValue,
    PropertyValueKind, TypeCategory, TypeDescriptor, TypeDestructPlacement,
    TypeRegistrationStatus,
    validIdentifier;
import core.memory : GC;
import core.stdc.string : memcpy, memset;

/// Result codes for prefab validation, loading, registration, and instantiation.
enum PrefabStatus
{
    success,
    invalidIdentifier,
    invalidPrefab,
    duplicateIdentifier,
    prefabNotFound,
    providerFailure,
    circularInheritance,
    componentTypeNotRegistered,
    invalidComponentType,
    duplicateComponent,
    invalidProperty,
    readOnlyProperty,
    invalidPropertyValue,
    propertyValidationFailed,
    invalidRelationshipTarget,
    duplicateEntityIdentifier,
    entityCreationFailed,
    domainDestroyed,
}

/// Authored property assignment on a prefab component.
struct PrefabPropertyValue
{
    string identifier;
    PropertyValue value;
    bool untypedNumeric;
}

/// Authored component specification attached to a prefab entity template.
struct PrefabComponentTemplate
{
    string typeIdentifier;
    PrefabPropertyValue[] properties;
}

/// Authored logical relationship from a prefab entity to an intra-prefab or external target.
struct PrefabRelationshipTemplate
{
    string name;
    string targetLocalId;
    EntityReference externalTarget;
}

/// Authored activation of a prefab entity; `inherit` keeps the base prefab's value (active when none).
enum PrefabActivation
{
    inherit,
    active,
    inactive,
}

/// Authored entity blueprint within a single-entity or composite prefab.
struct PrefabEntityTemplate
{
    string localId;
    string name;
    string description;
    string[] tags;
    PrefabActivation activation = PrefabActivation.inherit;
    PrefabComponentTemplate[] components;
    PrefabRelationshipTemplate[] relationships;
    string[] scripts;
    /// Screens whose resources belong to this entity. Startup visibility stays in the manifest.
    string[] interfaces;
}

/// Reusable, database-independent game entity and hierarchy definition.
struct Prefab
{
    string identifier;
    string displayName;
    string description;
    string basePrefabIdentifier;
    PrefabEntityTemplate[] entities;
}

/// Instance-time component addition or property override targeting one localId.
struct PrefabComponentOverride
{
    string localId;
    string typeIdentifier;
    PrefabPropertyValue[] properties;
}

/// Instance-time overrides applied without mutating the authored Prefab definition.
struct PrefabInstantiationOptions
{
    ulong[string] explicitEntityIds;
    string[string] nameOverrides;
    string[][string] additionalTags;
    PrefabComponentOverride[] componentOverrides;
}

/// Runtime references produced when instantiating a Prefab into a Domain.
struct PrefabInstantiationResult
{
    PrefabStatus status = PrefabStatus.success;
    string failedSubject;
    EntityReference root;
    EntityReference[] entities;
    EntityReference[string] byLocalId;
    /// On failure: the prefab being resolved or instantiated when it failed. It differs from the
    /// requested prefab when one of its base prefabs failed.
    string failedPrefab;
    /// On a resolution failure: the requested prefab and each base prefab followed, ending with
    /// `failedPrefab`.
    string[] inheritanceChain;
    /// On failure: the local identifier of the entity template involved, if any.
    string failedEntity;
    /// On failure: the component type involved, if any.
    string failedComponent;
    /// On failure: the underlying error, such as the provider's message or an entity, component
    /// or relationship status.
    string reason;

    /// One-line account of a failure for diagnostics.
    string describe() const
    {
        import std.array : join;
        import std.conv : to;

        string text = "prefab '" ~ failedPrefab ~ "' failed with " ~ status.to!string;
        if (inheritanceChain.length > 1)
        {
            text ~= " while resolving " ~ inheritanceChain.join(" -> ");
        }
        if (failedEntity.length != 0)
        {
            text ~= ", entity '" ~ failedEntity ~ "'";
        }
        if (failedComponent.length != 0)
        {
            text ~= ", component '" ~ failedComponent ~ "'";
        }
        if (failedSubject.length != 0 && failedSubject != failedPrefab &&
            failedSubject != failedEntity && failedSubject != failedComponent)
        {
            text ~= ", at '" ~ failedSubject ~ "'";
        }
        if (reason.length != 0)
        {
            text ~= ": " ~ reason;
        }
        return text;
    }
}

/// Database-independent provider contract for loading Prefab definitions on demand.
interface PrefabProvider
{
    bool prefabExists(string identifier);
    bool loadPrefab(string identifier, out Prefab prefab, out string error);
}

/// Prepared, validated component value awaiting attachment. The bytes live in a
/// GC-scanned block so references held by the component stay reachable, and the
/// value is moved into the component pool on attachment.
package struct PreparedComponentPayload
{
    string typeIdentifier;
    const(ubyte)[] bytes;
    TypeDestructPlacement destructPlacement;
}

/// Runs the component destructor on a prepared payload that was never attached.
package void discardComponentPayload(ref PreparedComponentPayload payload)
{
    if (payload.bytes.length != 0 && payload.destructPlacement !is null)
    {
        payload.destructPlacement(cast(void*) payload.bytes.ptr);
    }
    payload.bytes = null;
}

package PrefabEntityTemplate cloneEntityTemplate(const ref PrefabEntityTemplate ent)
{
    PrefabEntityTemplate entCopy;
    entCopy.localId = ent.localId;
    entCopy.name = ent.name;
    entCopy.description = ent.description;
    entCopy.tags = ent.tags.dup;
    entCopy.activation = ent.activation;
    foreach (ref const comp; ent.components)
    {
        PrefabComponentTemplate compCopy;
        compCopy.typeIdentifier = comp.typeIdentifier;
        compCopy.properties = comp.properties.dup;
        entCopy.components ~= compCopy;
    }
    entCopy.relationships = ent.relationships.dup;
    entCopy.scripts = ent.scripts.dup;
    return entCopy;
}

package Prefab clonePrefab(const ref Prefab source)
{
    Prefab copy;
    copy.identifier = source.identifier;
    copy.displayName = source.displayName;
    copy.description = source.description;
    copy.basePrefabIdentifier = source.basePrefabIdentifier;
    foreach (ref const ent; source.entities)
    {
        copy.entities ~= cloneEntityTemplate(ent);
    }
    return copy;
}

public PrefabStatus validatePrefabStructure(const ref Prefab prefab, out string failedSubject)
{
    failedSubject = null;
    if (!validIdentifier(prefab.identifier))
    {
        failedSubject = prefab.identifier;
        return PrefabStatus.invalidIdentifier;
    }
    if (prefab.basePrefabIdentifier.length != 0)
    {
        if (!validIdentifier(prefab.basePrefabIdentifier))
        {
            failedSubject = prefab.basePrefabIdentifier;
            return PrefabStatus.invalidIdentifier;
        }
        if (prefab.basePrefabIdentifier == prefab.identifier)
        {
            failedSubject = prefab.identifier;
            return PrefabStatus.circularInheritance;
        }
    }
    else if (prefab.entities.length == 0)
    {
        failedSubject = prefab.identifier;
        return PrefabStatus.invalidPrefab;
    }

    bool[string] seenLocalIds;
    foreach (ref const ent; prefab.entities)
    {
        if (!validIdentifier(ent.localId) || (ent.localId in seenLocalIds) !is null)
        {
            failedSubject = ent.localId;
            return PrefabStatus.invalidPrefab;
        }
        seenLocalIds[ent.localId] = true;

        bool[string] seenComponents;
        foreach (ref const comp; ent.components)
        {
            if (!validIdentifier(comp.typeIdentifier))
            {
                failedSubject = comp.typeIdentifier;
                return PrefabStatus.invalidComponentType;
            }
            if ((comp.typeIdentifier in seenComponents) !is null)
            {
                failedSubject = comp.typeIdentifier;
                return PrefabStatus.duplicateComponent;
            }
            seenComponents[comp.typeIdentifier] = true;
            foreach (ref const prop; comp.properties)
            {
                if (!validIdentifier(prop.identifier))
                {
                    failedSubject = comp.typeIdentifier ~ "." ~ prop.identifier;
                    return PrefabStatus.invalidProperty;
                }
            }
        }

        foreach (ref const rel; ent.relationships)
        {
            bool hasLocal = rel.targetLocalId.length != 0 && validIdentifier(rel.targetLocalId);
            bool hasExt = rel.externalTarget.isValid();
            if (rel.name.length == 0 || (hasLocal == hasExt))
            {
                failedSubject = ent.localId ~ ":" ~ rel.name;
                return PrefabStatus.invalidRelationshipTarget;
            }
        }
    }
    return PrefabStatus.success;
}

private void mergeProperties(ref PrefabPropertyValue[] target, const PrefabPropertyValue[] incoming)
{
    foreach (prop; incoming)
    {
        bool updated = false;
        foreach (ref existing; target)
        {
            if (existing.identifier == prop.identifier)
            {
                existing = prop;
                updated = true;
                break;
            }
        }
        if (!updated)
        {
            target ~= prop;
        }
    }
}

package Prefab mergeInheritedPrefab(const ref Prefab basePrefab, const ref Prefab derivedPrefab)
{
    Prefab merged = clonePrefab(basePrefab);
    merged.identifier = derivedPrefab.identifier;
    merged.displayName = derivedPrefab.displayName.length != 0
        ? derivedPrefab.displayName : basePrefab.displayName;
    merged.description = derivedPrefab.description.length != 0
        ? derivedPrefab.description : basePrefab.description;
    merged.basePrefabIdentifier = null;

    foreach (ref const dEnt; derivedPrefab.entities)
    {
        ptrdiff_t foundIdx = -1;
        foreach (idx, ref mEnt; merged.entities)
        {
            if (mEnt.localId == dEnt.localId)
            {
                foundIdx = cast(ptrdiff_t) idx;
                break;
            }
        }
        if (foundIdx < 0)
        {
            merged.entities ~= cloneEntityTemplate(dEnt);
            continue;
        }

        PrefabEntityTemplate* target = &merged.entities[cast(size_t) foundIdx];
        if (dEnt.name.length != 0) { target.name = dEnt.name; }
        if (dEnt.description.length != 0) { target.description = dEnt.description; }
        if (dEnt.activation != PrefabActivation.inherit) { target.activation = dEnt.activation; }
        foreach (script; dEnt.scripts)
        {
            import std.algorithm.searching : canFind;
            if (!target.scripts.canFind(script))
                target.scripts ~= script;
        }
        foreach (tag; dEnt.tags)
        {
            bool hasTag = false;
            foreach (existingTag; target.tags)
            {
                if (existingTag == tag) { hasTag = true; break; }
            }
            if (!hasTag) { target.tags ~= tag; }
        }
        foreach (ref const dComp; dEnt.components)
        {
            bool compFound = false;
            foreach (ref mComp; target.components)
            {
                if (mComp.typeIdentifier == dComp.typeIdentifier)
                {
                    mergeProperties(mComp.properties, dComp.properties);
                    compFound = true;
                    break;
                }
            }
            if (!compFound)
            {
                PrefabComponentTemplate cCopy;
                cCopy.typeIdentifier = dComp.typeIdentifier;
                cCopy.properties = dComp.properties.dup;
                target.components ~= cCopy;
            }
        }
        foreach (rel; dEnt.relationships)
        {
            bool hasRelationship = false;
            foreach (ref existingRel; target.relationships)
            {
                if (existingRel.name == rel.name && existingRel.targetLocalId == rel.targetLocalId &&
                    existingRel.externalTarget == rel.externalTarget)
                {
                    hasRelationship = true;
                    break;
                }
            }
            if (!hasRelationship) { target.relationships ~= rel; }
        }
    }
    return merged;
}

/// Resolve JSON integer literals against the target field for both prefab and editor assignments.
PropertyValue coerceUntypedNumeric(const ref PrefabPropertyValue prop,
    const ref TypeDescriptor desc)
{
    if (!prop.untypedNumeric)
    {
        return prop.value;
    }
    PropertyValue adjusted = prop.value;
    foreach (ref const pd; desc.properties)
    {
        if (pd.identifier != prop.identifier)
        {
            continue;
        }
        if (adjusted.kind == PropertyValueKind.signedInteger)
        {
            if (pd.valueKind == PropertyValueKind.unsignedInteger && adjusted.signedValue >= 0)
            {
                adjusted.kind = PropertyValueKind.unsignedInteger;
                adjusted.unsignedValue = cast(ulong) adjusted.signedValue;
            }
            else if (pd.valueKind == PropertyValueKind.floatingPoint)
            {
                adjusted.kind = PropertyValueKind.floatingPoint;
                adjusted.floatingValue = cast(double) adjusted.signedValue;
            }
            else if (pd.valueKind == PropertyValueKind.enumeration)
            {
                adjusted.kind = PropertyValueKind.enumeration;
            }
        }
        break;
    }
    return adjusted;
}

package PrefabStatus buildValidatedComponentPayload(TypeRegistry typeRegistry,
    const ref PrefabComponentTemplate comp, const PrefabPropertyValue[] overrides,
    out PreparedComponentPayload payload, out string failedSubject)
{
    payload = PreparedComponentPayload.init;
    failedSubject = null;
    TypeDescriptor desc;
    if (typeRegistry is null || !typeRegistry.lookup(comp.typeIdentifier, desc))
    {
        failedSubject = comp.typeIdentifier;
        return PrefabStatus.componentTypeNotRegistered;
    }
    if (desc.category != TypeCategory.component)
    {
        failedSubject = comp.typeIdentifier;
        return PrefabStatus.invalidComponentType;
    }

    // Attribute 0 keeps the block GC-scanned: components may hold strings and other references.
    size_t alignBytes = desc.alignment > (void*).alignof ? desc.alignment : (void*).alignof;
    void* raw = GC.malloc(desc.size + alignBytes, 0);
    memset(raw, 0, desc.size + alignBytes);
    size_t addr = cast(size_t) raw;
    size_t rem = addr % alignBytes;
    ubyte* slot = cast(ubyte*) (rem == 0 ? addr : (addr + alignBytes - rem));

    if (desc.initPlacement !is null)
    {
        desc.initPlacement(slot);
    }
    else if (desc.construct !is null)
    {
        void* tmp = desc.construct();
        if (tmp !is null)
        {
            memcpy(slot, tmp, desc.size);
            if (desc.destroy !is null) { desc.destroy(tmp); }
        }
    }

    PrefabPropertyValue[] combined = comp.properties.dup;
    mergeProperties(combined, overrides);

    foreach (ref const prop; combined)
    {
        PropertyValue val = coerceUntypedNumeric(prop, desc);
        TypeRegistrationStatus st = typeRegistry.setProperty(
            comp.typeIdentifier, slot, prop.identifier, val);
        if (st != TypeRegistrationStatus.success)
        {
            if (desc.destructPlacement !is null) { desc.destructPlacement(slot); }
            failedSubject = comp.typeIdentifier ~ "." ~ prop.identifier;
            if (st == TypeRegistrationStatus.propertyNotFound) { return PrefabStatus.invalidProperty; }
            if (st == TypeRegistrationStatus.readOnlyProperty) { return PrefabStatus.readOnlyProperty; }
            if (st == TypeRegistrationStatus.invalidValue) { return PrefabStatus.invalidPropertyValue; }
            return PrefabStatus.propertyValidationFailed;
        }
    }

    payload.typeIdentifier = comp.typeIdentifier;
    payload.bytes = slot[0 .. desc.size];
    payload.destructPlacement = desc.destructPlacement;
    return PrefabStatus.success;
}
