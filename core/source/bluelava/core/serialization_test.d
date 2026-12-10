// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.serialization_test;

import bluelava.core.configuration;
import bluelava.core.context;
import bluelava.core.manifest;
import bluelava.core.module_descriptors : ModuleEngineCompatibility, ModuleExecutionEnvironment, ModuleVersion;
import bluelava.core.persistence_model : propArray, propInt, propMap, propString, propUint;
import bluelava.core.serialization;
import bluelava.core.types;
import bluelava.sulfur.native;

private ConfigurationLayer layer(ConfigurationScope scopeLevel, string source, ConfigurationEntry[] entries)
{
    ConfigurationLayer result;
    result.scopeLevel = scopeLevel;
    result.sourceIdentifier = source;
    result.entries = entries;
    return result;
}

// Without configuration every workload uses Sulfur's default limits, and remote input is not
// limited further.
unittest
{
    SerializationBudget defaults;
    assert(defaults.maxNodes == SULFUR_EMBED_PORTABLE_MAX_NODES);
    assert(defaults.maxDecodedBytes == SULFUR_EMBED_PORTABLE_MAX_DECODED_BYTES);
    assert(defaults.valid());

    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    SerializationBudgets budgets = resolveSerializationBudgets(ctx.configuration());
    foreach (workload; [SerializationWorkload.messages, SerializationWorkload.replication,
        SerializationWorkload.scripting, SerializationWorkload.data])
    {
        assert(budgets.local(workload) == defaults);
        assert(budgets.remote(workload) == defaults);
    }
    PropertyValue value;
    assert(ctx.configuration().get("serialization.replication.maxNodes", value));
    assert(value.unsignedValue == SULFUR_EMBED_PORTABLE_MAX_NODES);
    assert(ctx.configuration().get(replicationMaxMessageBytesSetting, value) && value.unsignedValue == 0);
}

// A game sets the budgets of each workload separately, in its game-developer configuration or as
// manifest setting defaults; official content may adjust them too.
unittest
{
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ConfigurationManager configuration = ctx.configuration();
    assert(configuration.applyLayer(layer(ConfigurationScope.gameDeveloper, "game", [
        ConfigurationEntry("serialization.replication.maxNodes", propUint(250_000)),
        ConfigurationEntry("serialization.replication.maxEncodedBytes", propInt(8 * 1024 * 1024)),
        ConfigurationEntry("serialization.messages.maxDepth", propUint(8)),
    ])) == ManifestStatus.success);
    SerializationBudgets budgets = resolveSerializationBudgets(configuration);
    assert(budgets.local(SerializationWorkload.replication).maxNodes == 250_000);
    assert(budgets.local(SerializationWorkload.replication).maxEncodedBytes == 8 * 1024 * 1024);
    assert(budgets.local(SerializationWorkload.replication).maxDepth == SULFUR_EMBED_PORTABLE_MAX_DEPTH);
    assert(budgets.local(SerializationWorkload.messages).maxDepth == 8);
    assert(budgets.local(SerializationWorkload.scripting) == SerializationBudget.init);

    assert(configuration.applyLayer(layer(ConfigurationScope.officialContent, "expansion", [
        ConfigurationEntry("serialization.data.maxDecodedBytes", propUint(1024 * 1024)),
    ])) == ManifestStatus.success);
    assert(resolveSerializationBudgets(configuration).local(SerializationWorkload.data).maxDecodedBytes ==
        1024 * 1024);

    // Zero is not a budget.
    assert(configuration.applyLayer(layer(ConfigurationScope.gameDeveloper, "zero", [
        ConfigurationEntry("serialization.scripting.maxNodes", propUint(0)),
    ])) == ManifestStatus.invalidSettingValue);

    // A manifest's setting policy supplies the game's value as its default.
    GameManifest manifest;
    manifest.identifier = "bluelava.test.budgets";
    manifest.title = "Budgets";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion(0, 2, 0));
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    ConfigurationSettingPolicy policy;
    assert(configuration.lookupPolicy("serialization.scripting.maxNodes", policy));
    policy.defaultValue = propUint(20_000);
    manifest.settings = [policy];
    auto fresh = EngineContext.create();
    scope (exit) fresh.destroy();
    assert(fresh.configuration().bindManifest(manifest, ModuleVersion(0, 1, 0),
        ModuleExecutionEnvironment.headless) == ManifestStatus.success);
    assert(resolveSerializationBudgets(fresh.configuration()).local(SerializationWorkload.scripting).maxNodes ==
        20_000);
}

// The deployment limits remote input below the game's budgets but cannot raise them, and cannot
// change the budgets this side uses for itself.
unittest
{
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ConfigurationManager configuration = ctx.configuration();
    assert(configuration.applyLayer(layer(ConfigurationScope.gameDeveloper, "game", [
        ConfigurationEntry("serialization.messages.maxNodes", propUint(10_000)),
    ])) == ManifestStatus.success);
    assert(configuration.applyLayer(layer(ConfigurationScope.deployment, "server", [
        ConfigurationEntry("serialization.remote.maxNodes", propUint(500)),
        ConfigurationEntry("serialization.remote.maxEncodedBytes", propUint(1 << 30)),
    ]), ModuleExecutionEnvironment.server) == ManifestStatus.success);
    SerializationBudgets budgets = resolveSerializationBudgets(configuration);
    assert(budgets.local(SerializationWorkload.messages).maxNodes == 10_000);
    assert(budgets.remote(SerializationWorkload.messages).maxNodes == 500);
    assert(budgets.remote(SerializationWorkload.replication).maxNodes == 500);
    assert(budgets.remote(SerializationWorkload.messages).maxEncodedBytes == SULFUR_EMBED_PORTABLE_MAX_BYTES);
    assert(budgets.remote(SerializationWorkload.messages).maxDepth == SULFUR_EMBED_PORTABLE_MAX_DEPTH);

    assert(configuration.applyLayer(layer(ConfigurationScope.deployment, "raise", [
        ConfigurationEntry("serialization.messages.maxNodes", propUint(1_000_000)),
    ]), ModuleExecutionEnvironment.server) == ManifestStatus.unauthorizedOverride);
    // A client never applies deployment configuration.
    assert(configuration.applyLayer(layer(ConfigurationScope.deployment, "client", [
        ConfigurationEntry("serialization.remote.maxNodes", propUint(100)),
    ]), ModuleExecutionEnvironment.client) == ManifestStatus.unauthorizedOverride);
    // The bandwidth limit on replication messages is the deployment's to set too.
    assert(configuration.applyLayer(layer(ConfigurationScope.deployment, "bandwidth", [
        ConfigurationEntry(replicationMaxMessageBytesSetting, propUint(16 * 1024)),
    ]), ModuleExecutionEnvironment.server) == ManifestStatus.success);
}

// Players, modifications and scripts cannot change any budget: user preferences, modification
// configuration and runtime overrides are refused.
unittest
{
    auto ctx = EngineContext.create();
    scope (exit) ctx.destroy();
    ConfigurationManager configuration = ctx.configuration();
    foreach (identifier; ["serialization.messages.maxNodes", "serialization.scripting.maxDecodedBytes",
        "serialization.remote.maxEncodedBytes", replicationMaxMessageBytesSetting])
    {
        foreach (scopeLevel; [ConfigurationScope.userPreferences, ConfigurationScope.modification])
        {
            assert(configuration.applyLayer(layer(scopeLevel, "untrusted", [
                ConfigurationEntry(identifier, propUint(1 << 30)),
            ])) == ManifestStatus.unauthorizedOverride);
        }
        assert(configuration.applyLayer(layer(ConfigurationScope.runtimeState, "script", [
            ConfigurationEntry(identifier, propUint(1 << 30)),
        ])) != ManifestStatus.success);
    }
    // Scripts change settings as user preferences, which the budgets do not accept.
    assert(!configuration.setUserPreference("serialization.scripting.maxNodes", propUint(1 << 30),
        ModuleExecutionEnvironment.client).ok());
    assert(resolveSerializationBudgets(configuration) == SerializationBudgets.init);
}

// Values are measured as Sulfur counts nodes and nesting.
unittest
{
    PropertyValue nested = propMap([
        PropertyMapEntry("name", propString("crate")),
        PropertyMapEntry("items", propArray([propUint(1), propArray([propUint(2)])])),
    ]);
    PortableValueSize size = portableValueSize(nested);
    assert(size.nodes == 6);
    assert(size.depth == 4);
    SerializationBudget budget;
    assert(size.fits(budget));
    budget.maxDepth = 3;
    assert(!size.fits(budget));
    budget = SerializationBudget.init;
    budget.maxNodes = 5;
    assert(!size.fits(budget));

    SerializationBudget cap = SerializationBudget(100, 0, 0, 64);
    SerializationBudget limited = SerializationBudget.init.constrainedBy(cap);
    assert(limited.maxNodes == 100 && limited.maxDecodedBytes == 64);
    assert(limited.maxDepth == SULFUR_EMBED_PORTABLE_MAX_DEPTH);
    assert(limited.maxEncodedBytes == SULFUR_EMBED_PORTABLE_MAX_BYTES);
}
