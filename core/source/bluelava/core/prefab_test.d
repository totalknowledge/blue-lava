// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.prefab_test;

import bluelava.core.component;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.prefab;
import bluelava.core.types;
import core.memory : GC;

@Component("bluelava.test.prefab.health")
private struct PrefabHealth
{
    @Editable
    @Minimum(0)
    @Maximum(500)
    int points = 100;

    @Editable
    string label = "default";
}

@Component("bluelava.test.prefab.marker")
private struct PrefabMarker
{
    @Editable
    bool flagged = false;
}

private final class PrefabTestModule : EngineModule {}

private PrefabPropertyValue intProperty(string identifier, long value)
{
    PrefabPropertyValue prop;
    prop.identifier = identifier;
    prop.value.kind = PropertyValueKind.signedInteger;
    prop.value.signedValue = value;
    return prop;
}

private PrefabPropertyValue stringProperty(string identifier, string value)
{
    PrefabPropertyValue prop;
    prop.identifier = identifier;
    prop.value.kind = PropertyValueKind.string;
    prop.value.stringValue = value;
    return prop;
}

private EngineContext makePrefabContext()
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    ModuleDescriptor modDesc;
    modDesc.identifier = "bluelava.test.prefab-module";
    modDesc.displayName = "Prefab Test Module";
    modDesc.description = "Owns prefab test component types";
    modDesc.semanticVersion = ModuleVersion(1, 0, 0);
    modDesc.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion.init);
    modDesc.executionEnvironments = [ModuleExecutionEnvironment.headless];
    modDesc.instanceFactory = () => cast(EngineModule) new PrefabTestModule();
    ModuleRegistrationStatus registered = context.modules().registerDescriptor(modDesc);
    assert(registered == ModuleRegistrationStatus.success);
    ModuleActivationStatus activated = context.modules().activateModule(modDesc.identifier);
    assert(activated == ModuleActivationStatus.success);
    TypeRegistrationStatus health = context.types().register!PrefabHealth(modDesc.identifier);
    assert(health == TypeRegistrationStatus.success);
    TypeRegistrationStatus marker = context.types().register!PrefabMarker(modDesc.identifier);
    assert(marker == TypeRegistrationStatus.success);
    return context;
}

private Domain makePrefabDomain(EngineContext context, string id)
{
    DomainConfig cfg;
    cfg.identifier = id;
    cfg.name = id;
    cfg.description = "Prefab test domain";
    cfg.stepMode = DomainStepMode.manual;
    Domain dom;
    DomainStatus created = context.domains().create(cfg, dom);
    assert(created == DomainStatus.success);
    return dom;
}

/// Two-entity prefab: a root with health and a child related back to the root.
private Prefab makeSquadPrefab()
{
    PrefabComponentTemplate health;
    health.typeIdentifier = "bluelava.test.prefab.health";
    health.properties = [intProperty("points", 250), stringProperty("label", "leader")];

    PrefabEntityTemplate leader;
    leader.localId = "leader";
    leader.name = "Leader";
    leader.tags = ["squad"];
    leader.components = [health];

    PrefabRelationshipTemplate follows;
    follows.name = "follows";
    follows.targetLocalId = "leader";

    PrefabEntityTemplate follower;
    follower.localId = "follower";
    follower.name = "Follower";
    follower.relationships = [follows];

    Prefab prefab;
    prefab.identifier = "bluelava.test.prefab.squad";
    prefab.displayName = "Squad";
    prefab.entities = [leader, follower];
    return prefab;
}

private final class MemoryPrefabProvider : PrefabProvider
{
    Prefab[string] stored;
    size_t loads;

    bool prefabExists(string identifier) { return (identifier in stored) !is null; }

    bool loadPrefab(string identifier, out Prefab prefab, out string error)
    {
        ++loads;
        if (auto found = identifier in stored)
        {
            prefab = *found;
            return true;
        }
        error = "missing " ~ identifier;
        return false;
    }
}

// Structural validation rejects malformed definitions before registration.
unittest
{
    string subject;
    Prefab empty;
    empty.identifier = "bluelava.test.prefab.empty";
    assert(validatePrefabStructure(empty, subject) == PrefabStatus.invalidPrefab);

    Prefab selfBase = makeSquadPrefab();
    selfBase.basePrefabIdentifier = selfBase.identifier;
    assert(validatePrefabStructure(selfBase, subject) == PrefabStatus.circularInheritance);

    Prefab dupLocal = makeSquadPrefab();
    dupLocal.entities[1].localId = "leader";
    assert(validatePrefabStructure(dupLocal, subject) == PrefabStatus.invalidPrefab);
    assert(subject == "leader");

    Prefab dupComponent = makeSquadPrefab();
    dupComponent.entities[0].components ~= dupComponent.entities[0].components[0];
    assert(validatePrefabStructure(dupComponent, subject) == PrefabStatus.duplicateComponent);

    Prefab badRelationship = makeSquadPrefab();
    badRelationship.entities[1].relationships[0].targetLocalId = null;
    assert(validatePrefabStructure(badRelationship, subject) ==
        PrefabStatus.invalidRelationshipTarget);

    Prefab valid = makeSquadPrefab();
    assert(validatePrefabStructure(valid, subject) == PrefabStatus.success);
}

// Registration, component property validation, instantiation and relationship resolution.
unittest
{
    EngineContext context = makePrefabContext();
    scope (exit) context.destroy();
    Domain dom = makePrefabDomain(context, "bluelava.test.prefab.domain");
    PrefabRegistry prefabs = context.prefabs();

    assert(prefabs.register(makeSquadPrefab()) == PrefabStatus.success);
    assert(prefabs.register(makeSquadPrefab()) == PrefabStatus.duplicateIdentifier);
    assert(prefabs.count() == 1);

    string subject;
    assert(prefabs.validate("bluelava.test.prefab.squad", subject) == PrefabStatus.success);

    PrefabInstantiationResult result;
    assert(prefabs.instantiate(dom, "bluelava.test.prefab.squad", result) == PrefabStatus.success);
    assert(result.entities.length == 2);
    assert(result.root == result.byLocalId["leader"]);

    Entity leader;
    assert(dom.entities().resolve(result.byLocalId["leader"], leader) == EntityStatus.success);
    assert(leader.name() == "Leader");
    assert(leader.hasTag("squad"));
    assert(leader.definitionId() == "bluelava.test.prefab.squad");

    // Collect between preparation and reading back: the string must survive in the pool.
    GC.collect();
    PrefabHealth health;
    assert(dom.components().read!PrefabHealth(result.byLocalId["leader"], health) ==
        ComponentStatus.success);
    assert(health.points == 250);
    assert(health.label == "leader");

    Entity follower;
    assert(dom.entities().resolve(result.byLocalId["follower"], follower) == EntityStatus.success);
    EntityReference[] followed = follower.related("follows");
    assert(followed.length == 1 && followed[0] == result.byLocalId["leader"]);

    // A second instance gets distinct entities with its own relationships.
    PrefabInstantiationResult second;
    assert(prefabs.instantiate(dom, "bluelava.test.prefab.squad", second) == PrefabStatus.success);
    assert(second.root != result.root);
}

// Invalid component types and property values fail without creating entities.
unittest
{
    EngineContext context = makePrefabContext();
    scope (exit) context.destroy();
    Domain dom = makePrefabDomain(context, "bluelava.test.prefab.invalid");
    PrefabRegistry prefabs = context.prefabs();
    PrefabInstantiationResult result;

    Prefab unknownType = makeSquadPrefab();
    unknownType.identifier = "bluelava.test.prefab.unknown";
    unknownType.entities[0].components[0].typeIdentifier = "bluelava.test.prefab.missing";
    assert(prefabs.instantiateDefinition(dom, unknownType, PrefabInstantiationOptions.init, result) ==
        PrefabStatus.componentTypeNotRegistered);

    Prefab outOfRange = makeSquadPrefab();
    outOfRange.identifier = "bluelava.test.prefab.range";
    outOfRange.entities[0].components[0].properties = [intProperty("points", 900)];
    assert(prefabs.instantiateDefinition(dom, outOfRange, PrefabInstantiationOptions.init, result) !=
        PrefabStatus.success);

    Prefab unknownProperty = makeSquadPrefab();
    unknownProperty.identifier = "bluelava.test.prefab.property";
    unknownProperty.entities[0].components[0].properties = [intProperty("armor", 1)];
    assert(prefabs.instantiateDefinition(dom, unknownProperty, PrefabInstantiationOptions.init, result) ==
        PrefabStatus.invalidProperty);

    assert(dom.entities().enumerate().length == 0);
}

// Inheritance merges components and keeps the base's activation unless the derived prefab sets it.
unittest
{
    EngineContext context = makePrefabContext();
    scope (exit) context.destroy();
    Domain dom = makePrefabDomain(context, "bluelava.test.prefab.inherit");
    PrefabRegistry prefabs = context.prefabs();

    Prefab base = makeSquadPrefab();
    base.entities[1].activation = PrefabActivation.inactive;
    assert(prefabs.register(base) == PrefabStatus.success);

    PrefabComponentTemplate marker;
    marker.typeIdentifier = "bluelava.test.prefab.marker";
    PrefabComponentTemplate healthOverride;
    healthOverride.typeIdentifier = "bluelava.test.prefab.health";
    healthOverride.properties = [intProperty("points", 300)];

    PrefabEntityTemplate leaderOverride;
    leaderOverride.localId = "leader";
    leaderOverride.components = [healthOverride, marker];

    PrefabRelationshipTemplate follows;
    follows.name = "follows";
    follows.targetLocalId = "leader";
    PrefabEntityTemplate followerOverride;
    followerOverride.localId = "follower";
    followerOverride.relationships = [follows];

    Prefab derived;
    derived.identifier = "bluelava.test.prefab.elite";
    derived.basePrefabIdentifier = base.identifier;
    derived.entities = [leaderOverride, followerOverride];
    assert(prefabs.register(derived) == PrefabStatus.success);

    Prefab merged;
    string subject;
    assert(prefabs.resolveMerged(derived.identifier, merged, subject) == PrefabStatus.success);
    assert(merged.entities.length == 2);
    assert(merged.entities[0].components.length == 2);
    assert(merged.entities[1].activation == PrefabActivation.inactive);
    assert(merged.entities[1].relationships.length == 1);

    PrefabInstantiationResult result;
    assert(prefabs.instantiate(dom, derived.identifier, result) == PrefabStatus.success);
    PrefabHealth health;
    assert(dom.components().read!PrefabHealth(result.root, health) == ComponentStatus.success);
    assert(health.points == 300);
    assert(health.label == "leader");
    Entity follower;
    assert(dom.entities().resolve(result.byLocalId["follower"], follower) == EntityStatus.success);
    assert(follower.state() == EntityLifecycleState.inactive);

    // Cycles through the provider are rejected.
    Prefab loopA = makeSquadPrefab();
    loopA.identifier = "bluelava.test.prefab.loop-a";
    loopA.basePrefabIdentifier = "bluelava.test.prefab.loop-b";
    Prefab loopB = makeSquadPrefab();
    loopB.identifier = "bluelava.test.prefab.loop-b";
    loopB.basePrefabIdentifier = "bluelava.test.prefab.loop-a";
    assert(prefabs.register(loopA) == PrefabStatus.success);
    assert(prefabs.register(loopB) == PrefabStatus.success);
    assert(prefabs.resolveMerged(loopA.identifier, merged, subject) == PrefabStatus.circularInheritance);
}

// Instance options: explicit identifiers, name overrides, extra tags and component overrides.
unittest
{
    EngineContext context = makePrefabContext();
    scope (exit) context.destroy();
    Domain dom = makePrefabDomain(context, "bluelava.test.prefab.options");
    PrefabRegistry prefabs = context.prefabs();
    assert(prefabs.register(makeSquadPrefab()) == PrefabStatus.success);

    PrefabComponentOverride addMarker;
    addMarker.localId = "follower";
    addMarker.typeIdentifier = "bluelava.test.prefab.marker";
    PrefabPropertyValue flagged;
    flagged.identifier = "flagged";
    flagged.value.kind = PropertyValueKind.boolean;
    flagged.value.booleanValue = true;
    addMarker.properties = [flagged];

    PrefabInstantiationOptions options;
    options.explicitEntityIds["leader"] = 9000;
    options.nameOverrides["follower"] = "Scout";
    options.additionalTags["follower"] = ["recon"];
    options.componentOverrides = [addMarker];

    PrefabInstantiationResult result;
    assert(prefabs.instantiate(dom, "bluelava.test.prefab.squad", options, result) == PrefabStatus.success);
    assert(result.root.entityIdentifier == 9000);
    Entity follower;
    assert(dom.entities().resolve(result.byLocalId["follower"], follower) == EntityStatus.success);
    assert(follower.name() == "Scout");
    assert(follower.hasTag("recon"));
    PrefabMarker marker;
    assert(dom.components().read!PrefabMarker(result.byLocalId["follower"], marker) == ComponentStatus.success);
    assert(marker.flagged);

    // Reusing the explicit identifier is rejected before any entity is created.
    size_t before = dom.entities().enumerate().length;
    PrefabInstantiationResult again;
    assert(prefabs.instantiate(dom, "bluelava.test.prefab.squad", options, again) ==
        PrefabStatus.duplicateEntityIdentifier);
    assert(dom.entities().enumerate().length == before);
}

// Provider-backed definitions load on demand and are validated before use.
unittest
{
    EngineContext context = makePrefabContext();
    scope (exit) context.destroy();
    Domain dom = makePrefabDomain(context, "bluelava.test.prefab.provider");
    auto provider = new MemoryPrefabProvider();
    provider.stored["bluelava.test.prefab.squad"] = makeSquadPrefab();
    PrefabRegistry prefabs = context.prefabs();
    prefabs.setProvider(provider);

    assert(prefabs.has("bluelava.test.prefab.squad"));
    assert(!prefabs.has("bluelava.test.prefab.absent"));

    PrefabInstantiationResult result;
    assert(prefabs.instantiate(dom, "bluelava.test.prefab.squad", result) == PrefabStatus.success);
    assert(prefabs.instantiate(dom, "bluelava.test.prefab.absent", result) == PrefabStatus.prefabNotFound);
    assert(provider.loads == 2);
}
