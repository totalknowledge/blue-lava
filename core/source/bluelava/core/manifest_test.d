// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.manifest_test;

import bluelava.core.configuration;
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
        ModuleVersion(0, 1, 0), ModuleVersion(0, 2, 0));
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
