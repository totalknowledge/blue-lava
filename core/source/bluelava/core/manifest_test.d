// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.manifest_test;

import bluelava.core.configuration;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainConfig, DomainStepMode;
import bluelava.core.entity_model : Entity;
import bluelava.core.prefab_model : Prefab, PrefabEntityTemplate, PrefabStatus;
import bluelava.core.module_descriptors : EngineModule, ModuleDescriptor, ModuleRegistrationStatus;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleEngineCompatibility,
    ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.types : PropertyValue, PropertyValueKind;

unittest
{
    GameManifest manifest;
    manifest.identifier = "bluelava.test.orbital";
    manifest.title = "Orbital Simulation";
    manifest.description = "Headless simulation manifest test";
    manifest.author = "Bryan Patrick Coleman";
    manifest.license = "MIT";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(
        ModuleVersion(0, 1, 0), ModuleVersion(1, 0, 0));
    manifest.supportedEnvironments = [
        ModuleExecutionEnvironment.headless,
        ModuleExecutionEnvironment.server,
        ModuleExecutionEnvironment.client,
    ];

    ConfigurationSettingPolicy tickRate;
    tickRate.identifier = "simulation.tickRate";
    tickRate.valueKind = PropertyValueKind.unsignedInteger;
    tickRate.defaultValue = PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 60, 0, null);
    tickRate.hasMinimum = true;
    tickRate.minimum = 10;
    tickRate.hasMaximum = true;
    tickRate.maximum = 240;
    tickRate.overridableScopes = [
        ConfigurationScope.officialContent,
        ConfigurationScope.modification,
        ConfigurationScope.deployment,
        ConfigurationScope.runtimeState,
    ];

    ConfigurationSettingPolicy volume;
    volume.identifier = "audio.volume";
    volume.valueKind = PropertyValueKind.floatingPoint;
    volume.defaultValue = PropertyValue(PropertyValueKind.floatingPoint, false, 0, 0, 0.8, null);
    volume.hasMinimum = true;
    volume.minimum = 0.0;
    volume.hasMaximum = true;
    volume.maximum = 1.0;
    volume.overridableScopes = [
        ConfigurationScope.userPreferences,
        ConfigurationScope.runtimeState,
    ];

    ConfigurationSettingPolicy modGravity;
    modGravity.identifier = "physics.gravityScale";
    modGravity.valueKind = PropertyValueKind.floatingPoint;
    modGravity.defaultValue = PropertyValue(PropertyValueKind.floatingPoint, false, 0, 0, 1.0, null);
    modGravity.overridableScopes = [ConfigurationScope.modification];
    modGravity.circumstance = ConfigurationCircumstance.offlineOnly;

    ConfigurationSettingPolicy serverToken;
    serverToken.identifier = "server.apiSecret";
    serverToken.valueKind = PropertyValueKind.string;
    serverToken.hasDefault = false;
    serverToken.confidential = true;
    serverToken.overridableScopes = [ConfigurationScope.deployment];
    serverToken.allowedEnvironments = [
        ModuleExecutionEnvironment.server,
        ModuleExecutionEnvironment.headless,
    ];

    manifest.settings = [tickRate, volume, modGravity, serverToken];
    assert(validateGameManifest(manifest) == ManifestStatus.success);

    GameManifest leakedSecret = manifest;
    ConfigurationSettingPolicy badSecret = serverToken;
    badSecret.hasDefault = true;
    badSecret.defaultValue = PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "embedded-secret");
    leakedSecret.settings = [badSecret];
    assert(validateGameManifest(leakedSecret) == ManifestStatus.confidentialSettingViolation);

    ConfigurationManager manager = new ConfigurationManager();
    assert(manager.bindManifest(manifest, ModuleVersion(0, 1, 0),
        ModuleExecutionEnvironment.server) == ManifestStatus.success);

    PropertyValue resolved;
    ConfigurationScope winner;
    assert(manager.resolve("simulation.tickRate", resolved, winner));
    assert(resolved.unsignedValue == 60);
    assert(winner == ConfigurationScope.gameDeveloper);

    ConfigurationLayer unauthorizedUserTick;
    unauthorizedUserTick.scopeLevel = ConfigurationScope.userPreferences;
    unauthorizedUserTick.sourceIdentifier = "user.local";
    unauthorizedUserTick.entries = [
        ConfigurationEntry("simulation.tickRate",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 120, 0, null)),
    ];
    assert(manager.applyLayer(unauthorizedUserTick, ModuleExecutionEnvironment.server) ==
        ManifestStatus.unauthorizedOverride);

    ConfigurationLayer officialLayer;
    officialLayer.scopeLevel = ConfigurationScope.officialContent;
    officialLayer.sourceIdentifier = "expansion.one";
    officialLayer.entries = [
        ConfigurationEntry("simulation.tickRate",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 90, 0, null)),
    ];
    assert(manager.applyLayer(officialLayer, ModuleExecutionEnvironment.server) ==
        ManifestStatus.success);

    // JSON content writes whole numbers as signed integers; an unsigned setting accepts them.
    ConfigurationLayer signedLayer;
    signedLayer.scopeLevel = ConfigurationScope.officialContent;
    signedLayer.sourceIdentifier = officialLayer.sourceIdentifier;
    signedLayer.entries = [
        ConfigurationEntry("simulation.tickRate",
            PropertyValue(PropertyValueKind.signedInteger, false, 75, 0, 0, null)),
    ];
    assert(manager.applyLayer(signedLayer, ModuleExecutionEnvironment.server) ==
        ManifestStatus.success);
    assert(manager.resolve("simulation.tickRate", resolved, winner));
    assert(resolved.kind == PropertyValueKind.unsignedInteger && resolved.unsignedValue == 75);
    signedLayer.entries[0].value = PropertyValue(PropertyValueKind.signedInteger, false, -1, 0, 0, null);
    assert(manager.applyLayer(signedLayer, ModuleExecutionEnvironment.server) ==
        ManifestStatus.invalidSettingValue);
    assert(manager.applyLayer(officialLayer, ModuleExecutionEnvironment.server) ==
        ManifestStatus.success);

    ConfigurationLayer modLayer;
    modLayer.scopeLevel = ConfigurationScope.modification;
    modLayer.sourceIdentifier = "mod.fast";
    modLayer.entries = [
        ConfigurationEntry("simulation.tickRate",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 120, 0, null)),
        ConfigurationEntry("physics.gravityScale",
            PropertyValue(PropertyValueKind.floatingPoint, false, 0, 0, 0.5, null)),
    ];
    assert(manager.applyLayer(modLayer, ModuleExecutionEnvironment.server, true) ==
        ManifestStatus.circumstanceViolation);
    assert(manager.applyLayer(modLayer, ModuleExecutionEnvironment.server, false) ==
        ManifestStatus.success);

    ConfigurationLayer deployLayer;
    deployLayer.scopeLevel = ConfigurationScope.deployment;
    deployLayer.sourceIdentifier = "server.env";
    deployLayer.entries = [
        ConfigurationEntry("simulation.tickRate",
            PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 144, 0, null)),
        ConfigurationEntry("server.apiSecret",
            PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "prod-key-99")),
    ];
    assert(manager.applyLayer(deployLayer, ModuleExecutionEnvironment.client) ==
        ManifestStatus.unauthorizedOverride);
    assert(manager.applyLayer(deployLayer, ModuleExecutionEnvironment.server) ==
        ManifestStatus.success);

    assert(manager.resolve("simulation.tickRate", resolved, winner));
    assert(resolved.unsignedValue == 144);
    assert(winner == ConfigurationScope.deployment);

    assert(manager.setRuntimeValue("simulation.tickRate",
        PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 200, 0, null),
        ModuleExecutionEnvironment.server) == ManifestStatus.success);
    assert(manager.resolve("simulation.tickRate", resolved, winner));
    assert(resolved.unsignedValue == 200);
    assert(winner == ConfigurationScope.runtimeState);

    manager.clearScope(ConfigurationScope.runtimeState);
    assert(manager.resolve("simulation.tickRate", resolved, winner));
    assert(resolved.unsignedValue == 144);
}

private final class ManifestTestModule : EngineModule {}

private ModuleDescriptor manifestTestProvider(string identifier, string capability,
    ModuleExecutionEnvironment environment)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = identifier;
    descriptor.displayName = identifier;
    descriptor.description = "Manifest activation test provider.";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.providedCapabilities = [capability];
    descriptor.executionEnvironments = [environment];
    descriptor.instanceFactory = () => cast(EngineModule) new ManifestTestModule();
    return descriptor;
}

private GameManifest activationManifest()
{
    GameManifest manifest;
    manifest.identifier = "bluelava.test.manifest.activation";
    manifest.title = "Activation";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    return manifest;
}

private EngineContext activationContext()
{
    EngineContext context = EngineContext.create();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    foreach (descriptor; [
        manifestTestProvider("bluelava.test.manifest.simulation", "bluelava.test.simulation",
            ModuleExecutionEnvironment.headless),
        manifestTestProvider("bluelava.test.manifest.telemetry", "bluelava.test.telemetry",
            ModuleExecutionEnvironment.headless),
        manifestTestProvider("bluelava.test.manifest.window", "bluelava.test.window",
            ModuleExecutionEnvironment.client),
    ])
    {
        ModuleRegistrationStatus registered = context.modules().registerDescriptor(descriptor);
        assert(registered == ModuleRegistrationStatus.success);
    }
    return context;
}

// Required capabilities activate together or not at all; optional ones activate where they can run.
unittest
{
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        GameManifest manifest = activationManifest();
        manifest.requiredModules = ["bluelava.test.manifest.simulation"];
        manifest.requiredCapabilities = ["bluelava.test.missing"];
        assert(context.applyManifest(manifest) == ManifestStatus.invalidModuleRequirement);
        assert(context.modules().activeModuleIdentifiers().length == 0);
    }
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        GameManifest manifest = activationManifest();
        manifest.requiredCapabilities = ["bluelava.test.window"];
        assert(context.applyManifest(manifest) == ManifestStatus.invalidModuleRequirement);
        assert(context.modules().activeModuleIdentifiers().length == 0);
    }
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        GameManifest manifest = activationManifest();
        manifest.requiredCapabilities = ["bluelava.test.simulation"];
        manifest.optionalCapabilities = ["bluelava.test.telemetry", "bluelava.test.window",
            "bluelava.test.absent"];
        assert(context.applyManifest(manifest) == ManifestStatus.success);
        assert(context.modules().moduleIsActive("bluelava.test.manifest.simulation"));
        assert(context.modules().moduleIsActive("bluelava.test.manifest.telemetry"));
        assert(!context.modules().moduleIsActive("bluelava.test.manifest.window"));
        assert(context.modules().capabilityProvider("bluelava.test.window") is null);
    }
}

private GameManifest startupManifest()
{
    GameManifest manifest = activationManifest();
    DomainConfig world;
    world.identifier = "bluelava.test.manifest.world";
    world.name = "World";
    world.description = "Startup domain";
    world.stepMode = DomainStepMode.manual;
    manifest.startupDomains = [world];
    manifest.startupInstances = [StartupPrefabInstance(world.identifier, "bluelava.test.manifest.beacon")];
    return manifest;
}

// P08: startup instances name a startup domain and are instantiated once, after the domains exist.
unittest
{
    GameManifest unknownDomain = startupManifest();
    unknownDomain.startupInstances[0].domainIdentifier = "bluelava.test.manifest.elsewhere";
    assert(validateGameManifest(unknownDomain) == ManifestStatus.invalidStartupInstance);
    GameManifest unnamedPrefab = startupManifest();
    unnamedPrefab.startupInstances[0].prefabIdentifier = null;
    assert(validateGameManifest(unnamedPrefab) == ManifestStatus.invalidStartupInstance);

    PrefabEntityTemplate beaconEntity;
    beaconEntity.localId = "beacon";
    beaconEntity.name = "Beacon";
    beaconEntity.tags = ["startup"];
    Prefab beacon;
    beacon.identifier = "bluelava.test.manifest.beacon";
    beacon.entities = [beaconEntity];

    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        PrefabStatus registered = context.prefabs().register(beacon);
        assert(registered == PrefabStatus.success);
        assert(context.applyManifest(startupManifest()) == ManifestStatus.success);
        Domain world;
        assert(context.domains().lookup("bluelava.test.manifest.world", world));
        Entity[] entities = world.entities().enumerate();
        assert(entities.length == 1);
        assert(entities[0].name() == "Beacon" && entities[0].hasTag("startup"));
        assert(entities[0].definitionId() == "bluelava.test.manifest.beacon");

        assert(context.applyManifest(startupManifest()) == ManifestStatus.success);
        assert(world.entities().enumerate().length == 1);
    }
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        assert(context.applyManifest(startupManifest()) == ManifestStatus.startupInstantiationFailed);
    }
}

// Startup failures identify the domain, the prefab and the cause, including a failing base
// prefab, an unregistered component type and a missing module dependency.
unittest
{
    import bluelava.core.context : ManifestFailure;
    import bluelava.core.module_registry : ModuleActivationStatus;
    import bluelava.core.prefab_model : PrefabComponentTemplate;
    import std.string : indexOf;

    PrefabEntityTemplate beaconEntity;
    beaconEntity.localId = "beacon";
    beaconEntity.name = "Beacon";
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        ManifestFailure failure;
        ManifestStatus applied = context.applyManifest(startupManifest(), failure);
        assert(applied == ManifestStatus.startupInstantiationFailed);
        assert(failure.status == ManifestStatus.startupInstantiationFailed);
        assert(failure.domainIdentifier == "bluelava.test.manifest.world");
        assert(failure.prefabIdentifier == "bluelava.test.manifest.beacon");
        assert(failure.prefab.status == PrefabStatus.prefabNotFound);
        assert(failure.prefab.failedPrefab == "bluelava.test.manifest.beacon");
        string text = failure.describe();
        assert(text.indexOf("'bluelava.test.manifest.world'") >= 0, text);
        assert(text.indexOf("'bluelava.test.manifest.beacon'") >= 0, text);
        assert(text.indexOf("prefabNotFound") >= 0, text);
    }
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        Prefab beacon;
        beacon.identifier = "bluelava.test.manifest.beacon";
        beacon.basePrefabIdentifier = "bluelava.test.manifest.lamp";
        beacon.entities = [beaconEntity];
        PrefabStatus registered = context.prefabs().register(beacon);
        assert(registered == PrefabStatus.success);
        ManifestFailure failure;
        ManifestStatus applied = context.applyManifest(startupManifest(), failure);
        assert(applied == ManifestStatus.startupInstantiationFailed);
        assert(failure.prefab.status == PrefabStatus.prefabNotFound);
        assert(failure.prefab.failedPrefab == "bluelava.test.manifest.lamp");
        assert(failure.prefab.inheritanceChain ==
            ["bluelava.test.manifest.beacon", "bluelava.test.manifest.lamp"]);
        string text = failure.describe();
        assert(text.indexOf("bluelava.test.manifest.beacon -> bluelava.test.manifest.lamp") >= 0, text);
    }
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        PrefabComponentTemplate unregistered;
        unregistered.typeIdentifier = "bluelava.test.manifest.unregistered";
        PrefabEntityTemplate lit = beaconEntity;
        lit.components = [unregistered];
        Prefab beacon;
        beacon.identifier = "bluelava.test.manifest.beacon";
        beacon.entities = [lit];
        PrefabStatus registered = context.prefabs().register(beacon);
        assert(registered == PrefabStatus.success);
        ManifestFailure failure;
        ManifestStatus applied = context.applyManifest(startupManifest(), failure);
        assert(applied == ManifestStatus.startupInstantiationFailed);
        assert(failure.prefab.status == PrefabStatus.componentTypeNotRegistered);
        assert(failure.prefab.failedPrefab == "bluelava.test.manifest.beacon");
        assert(failure.prefab.failedEntity == "beacon");
        assert(failure.prefab.failedComponent == "bluelava.test.manifest.unregistered");
        Domain world;
        assert(context.domains().lookup("bluelava.test.manifest.world", world));
        assert(world.entities().enumerate().length == 0);
    }
    {
        EngineContext context = activationContext();
        scope (exit) context.destroy();
        ModuleDescriptor needy = manifestTestProvider("bluelava.test.manifest.needy",
            "bluelava.test.needy", ModuleExecutionEnvironment.headless);
        needy.requiredDependencies = ["bluelava.test.manifest.absent"];
        ModuleRegistrationStatus registered = context.modules().registerDescriptor(needy);
        assert(registered == ModuleRegistrationStatus.success);
        GameManifest manifest = activationManifest();
        manifest.requiredCapabilities = ["bluelava.test.needy"];
        ManifestFailure failure;
        ManifestStatus applied = context.applyManifest(manifest, failure);
        assert(applied == ManifestStatus.invalidModuleRequirement);
        assert(failure.moduleActivation.status == ModuleActivationStatus.missingRequiredDependency);
        assert(failure.moduleActivation.dependencyPath == ["capability bluelava.test.needy",
            "bluelava.test.manifest.needy", "bluelava.test.manifest.absent"]);
        string text = failure.describe();
        assert(text.indexOf("bluelava.test.manifest.needy -> bluelava.test.manifest.absent") >= 0, text);
    }
}
