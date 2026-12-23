// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.configuration;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.scripting;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.sulfur.native;
import core.stdc.string : strlen;
import std.algorithm.searching : canFind, countUntil;
import std.conv : to;

@Component("bluelava.test.script.health")
private struct ScriptHealth
{
    @Editable
    double points = 10.0;

    @Editable
    bool regenerating = false;

    @Editable
    long level = 1;
}

@Component("bluelava.test.script.armor")
private struct ScriptArmor
{
    @Editable
    long rating = 3;
}

private final class ScriptTestModule : EngineModule {}

private sulfur_embed_value integerValue(long value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_I64;
    result.as.i64 = value;
    return result;
}

private sulfur_embed_value textValue(string value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_STRING;
    result.as.string.data = value.ptr;
    result.as.string.size = value.length;
    return result;
}

private sulfur_embed_value floatingValue(double value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_F64;
    result.as.f64 = value;
    return result;
}

private struct ScriptCallResult
{
    sulfur_status status;
    sulfur_embed_value value;
    sulfur_embed_diagnostic diagnostic;

    string message() const
    {
        return diagnostic.message[0 .. strlen(diagnostic.message.ptr)].idup;
    }
}

private ScriptCallResult invoke(ScriptFunction[] functions, string name, sulfur_embed_value[] arguments...)
{
    foreach (function_; functions)
    {
        if (function_.name == name)
        {
            ScriptCallResult result;
            result.status = function_.call(null, null, arguments.ptr, arguments.length,
                &result.value, &result.diagnostic, function_.user);
            return result;
        }
    }
    assert(false, "unknown script function " ~ name);
}

private ConfigurationManager scriptingConfiguration()
{
    auto configuration = new ConfigurationManager();
    ManifestStatus registered = registerScriptingSettings(configuration);
    assert(registered == ManifestStatus.success);
    return configuration;
}

// Defaults: no script languages, no API surfaces, Sulfur engine profile.
unittest
{
    ScriptingConfig config;
    assert(resolveScriptingConfig(scriptingConfiguration(), config) == ManifestStatus.success);
    assert(!config.languageEnabled(ScriptLanguage.webassembly));
    assert(!config.languageEnabled(ScriptLanguage.javascript));
    assert(!config.languageEnabled(ScriptLanguage.python));
    assert(!config.languageEnabled(ScriptLanguage.java));
    foreach (surface; [ScriptApiSurface.domain, ScriptApiSurface.entity, ScriptApiSurface.component,
        ScriptApiSurface.system, ScriptApiSurface.event, ScriptApiSurface.resource])
    {
        assert(!config.surfaceEnabled(surface));
    }
    assert(config.profile == SULFUR_EXECUTION_ENGINE);
    assert(config.mode == ScriptExecutionModeSelection.profile);

    ScriptingConfig unresolved;
    assert(resolveScriptingConfig(new ConfigurationManager(), unresolved) == ManifestStatus.unknownSetting);
    assert(resolveScriptingConfig(null, unresolved) == ManifestStatus.unknownSetting);
    assert(registerScriptingSettings(null) == ManifestStatus.invalidSettingPolicy);
}

// Game developer layers choose languages, surfaces and Sulfur policy; mods cannot.
unittest
{
    ConfigurationManager configuration = scriptingConfiguration();
    ConfigurationLayer developer;
    developer.scopeLevel = ConfigurationScope.gameDeveloper;
    developer.sourceIdentifier = "game";
    developer.entries = [
        ConfigurationEntry("scripting.language.webassembly",
            PropertyValue(PropertyValueKind.boolean, false)),
        ConfigurationEntry("scripting.language.javascript",
            PropertyValue(PropertyValueKind.boolean, true)),
        ConfigurationEntry("scripting.api.entity", PropertyValue(PropertyValueKind.boolean, true)),
        ConfigurationEntry("scripting.permissions.profile",
            PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "scientific")),
        ConfigurationEntry("scripting.permissions.mode",
            PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "restricted")),
    ];
    assert(configuration.applyLayer(developer) == ManifestStatus.success);

    ScriptingConfig config;
    assert(resolveScriptingConfig(configuration, config) == ManifestStatus.success);
    assert(!config.languageEnabled(ScriptLanguage.webassembly));
    assert(config.languageEnabled(ScriptLanguage.javascript));
    assert(config.surfaceEnabled(ScriptApiSurface.entity));
    assert(!config.surfaceEnabled(ScriptApiSurface.component));
    assert(config.profile == SULFUR_EXECUTION_SCIENTIFIC);
    assert(config.mode == ScriptExecutionModeSelection.restricted);

    ConfigurationLayer modification;
    modification.scopeLevel = ConfigurationScope.modification;
    modification.sourceIdentifier = "mod";
    modification.entries = [
        ConfigurationEntry("scripting.api.component", PropertyValue(PropertyValueKind.boolean, true)),
    ];
    assert(configuration.applyLayer(modification) == ManifestStatus.unauthorizedOverride);

    ConfigurationLayer invalid;
    invalid.scopeLevel = ConfigurationScope.gameDeveloper;
    invalid.sourceIdentifier = "invalid";
    invalid.entries = [
        ConfigurationEntry("scripting.permissions.profile",
            PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "everything")),
    ];
    assert(configuration.applyLayer(invalid) == ManifestStatus.success);
    assert(resolveScriptingConfig(configuration, config) == ManifestStatus.invalidSettingValue);
}

// The game's manifest or game-developer layer may set the WebAssembly instruction limit; without
// one it has no value, so Sulfur's default applies. No other scope may set it.
unittest
{
    enum setting = scriptingWebAssemblyInstructionLimitSetting;
    static PropertyValue limit(ulong value)
    {
        return PropertyValue(PropertyValueKind.unsignedInteger, false, 0, value);
    }
    static ConfigurationLayer layer(ConfigurationScope scopeLevel, PropertyValue value)
    {
        return ConfigurationLayer(scopeLevel, "limit", [ConfigurationEntry(setting, value)]);
    }

    ConfigurationManager configuration = scriptingConfiguration();
    PropertyValue value;
    assert(!configuration.get(setting, value));

    foreach (accepted; [1UL, 5_000UL, cast(ulong) int.max])
    {
        assert(configuration.applyLayer(layer(ConfigurationScope.gameDeveloper, limit(accepted))) ==
            ManifestStatus.success);
        assert(configuration.get(setting, value) && value.unsignedValue == accepted);
    }
    assert(configuration.applyLayer(layer(ConfigurationScope.gameDeveloper,
        PropertyValue(PropertyValueKind.signedInteger, false, 7_000))) == ManifestStatus.success);
    assert(configuration.get(setting, value) && value.unsignedValue == 7_000);

    foreach (invalid; [limit(0), limit(cast(ulong) int.max + 1), limit(ulong.max),
        PropertyValue(PropertyValueKind.signedInteger, false, -1),
        PropertyValue(PropertyValueKind.floatingPoint, false, 0, 0, 5_000.5),
        PropertyValue(PropertyValueKind.string, false, 0, 0, 0, "5000")])
    {
        assert(configuration.applyLayer(layer(ConfigurationScope.gameDeveloper, invalid)) ==
            ManifestStatus.invalidSettingValue);
        assert(configuration.rejectionReason() == "setting '" ~ setting ~
            "' requires a value of kind unsignedInteger, at least 1, at most 2147483647",
            configuration.rejectionReason());
    }

    foreach (scopeLevel; [ConfigurationScope.officialContent, ConfigurationScope.modification,
        ConfigurationScope.userPreferences, ConfigurationScope.deployment])
    {
        assert(configuration.applyLayer(layer(scopeLevel, limit(9_000))) == ManifestStatus.unauthorizedOverride);
        assert(configuration.rejectionReason() == "setting '" ~ setting ~ "' may not be set by the " ~
            scopeLevel.to!string ~ " scope", configuration.rejectionReason());
    }
    assert(configuration.setRuntimeValue(setting, limit(9_000)) == ManifestStatus.unauthorizedOverride);
    assert(configuration.setUserPreference(setting, limit(9_000)).status == ManifestStatus.unauthorizedOverride);
    assert(configuration.stageUserPreference(setting, limit(9_000)) == ManifestStatus.unauthorizedOverride);
    assert(configuration.get(setting, value) && value.unsignedValue == 7_000);
}

// A manifest declares the limit within the engine's rules and cannot open it to other scopes.
unittest
{
    enum setting = scriptingWebAssemblyInstructionLimitSetting;
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    GameManifest manifest;
    manifest.identifier = "bluelava.test.limit";
    manifest.title = "Limit";
    manifest.gameVersion = ModuleVersion(1, 0, 0);
    manifest.supportedEnvironments = [ModuleExecutionEnvironment.headless];
    ConfigurationSettingPolicy declared;
    declared.identifier = setting;
    declared.valueKind = PropertyValueKind.unsignedInteger;
    declared.defaultValue = PropertyValue(PropertyValueKind.unsignedInteger, false, 0, 25_000_000);

    ManifestStatus bind(ConfigurationSettingPolicy policy, out ManifestFailure failure)
    {
        manifest.settings = [policy];
        return context.applyManifest(manifest, failure);
    }

    ManifestFailure failure;
    foreach (scopeLevel; [ConfigurationScope.modification, ConfigurationScope.userPreferences,
        ConfigurationScope.runtimeState])
    {
        ConfigurationSettingPolicy open = declared;
        open.overridableScopes = [scopeLevel];
        assert(bind(open, failure) == ManifestStatus.invalidSettingPolicy);
        assert(failure.describe().canFind(setting), failure.describe());
    }
    ConfigurationSettingPolicy confidential = declared;
    confidential.confidential = true;
    assert(bind(confidential, failure) == ManifestStatus.invalidSettingPolicy);
    foreach (invalid; [0UL, cast(ulong) int.max + 1])
    {
        ConfigurationSettingPolicy outside = declared;
        outside.defaultValue.unsignedValue = invalid;
        assert(bind(outside, failure) == ManifestStatus.invalidSettingValue);
        assert(failure.describe().canFind("at most 2147483647"), failure.describe());
    }
    ConfigurationSettingPolicy wrongKind = declared;
    wrongKind.valueKind = PropertyValueKind.floatingPoint;
    wrongKind.defaultValue = PropertyValue(PropertyValueKind.floatingPoint, false, 0, 0, 5_000);
    assert(bind(wrongKind, failure) == ManifestStatus.invalidSettingValue);

    ConfigurationManager configuration = context.configuration();
    PropertyValue value;
    assert(!configuration.get(setting, value));
    assert(bind(declared, failure) == ManifestStatus.success, failure.describe());
    assert(configuration.get(setting, value) && value.unsignedValue == 25_000_000);
    ConfigurationSettingPolicy bound;
    assert(configuration.lookupPolicy(setting, bound));
    assert(bound.minimum == 1 && bound.maximum == int.max);
    assert(configuration.setUserPreference(setting, value).status == ManifestStatus.unauthorizedOverride);
    assert(configuration.registerEngineDefault(declared) == ManifestStatus.invalidSettingPolicy);
}

// Enabled surfaces become Sulfur binding grants, enforced by sulfur_execution_policy_allows.
unittest
{
    auto api = new ScriptApi(null);
    ScriptFunction[] functions = api.functions();

    ScriptingConfig config;
    config.surfaces[ScriptApiSurface.entity] = true;
    ScriptExecutionPolicy policy;
    assert(buildScriptExecutionPolicy(config, functions, policy) == SULFUR_STATUS_SUCCESS);
    assert(policy.policy.mode == SULFUR_EXECUTION_TRUSTED);
    assert(sulfur_execution_policy_allows(&policy.policy, SULFUR_EXECUTION_BINDING,
        "bluelava.entity_create", 0));
    assert(!sulfur_execution_policy_allows(&policy.policy, SULFUR_EXECUTION_BINDING,
        "bluelava.component_attach", 0));
    assert(!sulfur_execution_policy_allows(&policy.policy, SULFUR_EXECUTION_BINDING,
        "bluelava.entity", 0));

    ScriptFunction[] permitted = permittedScriptFunctions(policy, functions);
    assert(permitted.length != 0);
    foreach (function_; permitted)
    {
        assert(function_.surface == ScriptApiSurface.entity);
    }

    ScriptingConfig none;
    ScriptExecutionPolicy denied;
    assert(buildScriptExecutionPolicy(none, functions, denied) == SULFUR_STATUS_SUCCESS);
    assert(permittedScriptFunctions(denied, functions).length == 0);

    ScriptingConfig restricted;
    restricted.mode = ScriptExecutionModeSelection.restricted;
    ScriptExecutionPolicy restrictedPolicy;
    assert(buildScriptExecutionPolicy(restricted, functions, restrictedPolicy) == SULFUR_STATUS_SUCCESS);
    assert(restrictedPolicy.policy.mode == SULFUR_EXECUTION_RESTRICTED);
    assert(!restrictedPolicy.policy.unrestricted_module_imports);

    ScriptingConfig modProfile;
    modProfile.profile = SULFUR_EXECUTION_GAME_MOD;
    ScriptExecutionPolicy modPolicy;
    assert(buildScriptExecutionPolicy(modProfile, functions, modPolicy) == SULFUR_STATUS_SUCCESS);
    assert(modPolicy.policy.mode == SULFUR_EXECUTION_SANDBOXED);
    assert(modPolicy.policy.limits.memory_bytes != 0);

    // Java starts with its own limits. The other languages keep Sulfur's, and a game's own limits always apply.
    ScriptExecutionPolicy scriptPolicy, javaPolicy, limitedPolicy;
    assert(buildScriptExecutionPolicy(modProfile, functions, scriptPolicy, SULFUR_EXECUTION_PERSISTENT,
        "javascript") == SULFUR_STATUS_SUCCESS);
    assert(buildScriptExecutionPolicy(modProfile, functions, javaPolicy, SULFUR_EXECUTION_PERSISTENT,
        "java") == SULFUR_STATUS_SUCCESS);
    assert(scriptPolicy.policy.limits.memory_bytes == modPolicy.policy.limits.memory_bytes);
    assert(javaPolicy.policy.limits.memory_bytes == javaSandboxLimits.memoryBytes);
    assert(javaPolicy.policy.session.startup_cpu_ns == javaSandboxLimits.startupCpuNanoseconds);
    assert(javaPolicy.policy.session.request_cpu_ns == scriptPolicy.policy.session.request_cpu_ns);
    modProfile.sandboxLimits.memoryBytes = 1_073_741_824;
    assert(buildScriptExecutionPolicy(modProfile, functions, limitedPolicy, SULFUR_EXECUTION_PERSISTENT,
        "java") == SULFUR_STATUS_SUCCESS);
    assert(limitedPolicy.policy.limits.memory_bytes == 1_073_741_824);
    assert(limitedPolicy.policy.session.startup_cpu_ns == javaSandboxLimits.startupCpuNanoseconds);
}

// Function table: unique qualified names. Fixed-arity functions are typed so every language,
// WebAssembly included, can call them; variadic and dynamically typed ones are not.
unittest
{
    ScriptFunction[] functions = new ScriptApi(null).functions();
    bool[string] seen;
    foreach (function_; functions)
    {
        assert(function_.call !is null);
        assert(function_.user !is null);
        assert((function_.name in seen) is null);
        seen[function_.name] = true;
        assert(qualifiedScriptBindingName(function_.name) == "bluelava." ~ function_.name);
        immutable bool dynamic = function_.name == "component_get" || function_.name == "component_set";
        assert((function_.signature is null) == dynamic, function_.name);
    }
    ScriptFunction find = functions[functions.countUntil!(function_ => function_.name == "domain_find")];
    assert(find.signature.parameters == [SULFUR_EMBED_STRING] && find.signature.result == SULFUR_EMBED_I64);
    assert(("entity_create" in seen) !is null);
    assert(("component_set" in seen) !is null);
    assert(("domain_find" in seen) !is null);
}

// Script calls manipulate domains, entities and components through the engine.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();

    ModuleDescriptor moduleDescriptor;
    moduleDescriptor.identifier = "bluelava.test.script-module";
    moduleDescriptor.displayName = "Script Test Module";
    moduleDescriptor.description = "Owns script test component types";
    moduleDescriptor.semanticVersion = ModuleVersion(1, 0, 0);
    moduleDescriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    moduleDescriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    moduleDescriptor.instanceFactory = () => cast(EngineModule) new ScriptTestModule();
    assert(context.modules().registerDescriptor(moduleDescriptor) == ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(moduleDescriptor.identifier) == ModuleActivationStatus.success);
    assert(context.types().register!ScriptHealth(moduleDescriptor.identifier) == TypeRegistrationStatus.success);

    DomainConfig domainConfig;
    domainConfig.identifier = "bluelava.test.script.domain";
    domainConfig.name = "Script Domain";
    domainConfig.description = "Scripting API test domain";
    domainConfig.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(domainConfig, domain) == DomainStatus.success);

    ScriptFunction[] functions = new ScriptApi(context).functions();

    ScriptCallResult count = invoke(functions, "domain_count");
    assert(count.status == SULFUR_STATUS_SUCCESS && count.value.as.i64 == 1);
    ScriptCallResult found = invoke(functions, "domain_find", textValue(domainConfig.identifier));
    assert(found.status == SULFUR_STATUS_SUCCESS);
    assert(found.value.kind == SULFUR_EMBED_I64 && found.value.as.i64 == cast(long) domain.id());
    ScriptCallResult first = invoke(functions, "domain_at", integerValue(0));
    assert(first.value.as.i64 == cast(long) domain.id());
    assert(invoke(functions, "domain_at", integerValue(1)).status == SULFUR_STATUS_INVALID_RANGE);
    sulfur_embed_value domainId = found.value;

    ScriptCallResult identifier = invoke(functions, "domain_identifier", domainId);
    assert(identifier.value.kind == SULFUR_EMBED_STRING);
    assert(identifier.value.as.string.data[0 .. identifier.value.as.string.size] == domainConfig.identifier);
    assert(invoke(functions, "domain_state", domainId).value.as.i64 == cast(long) DomainLifecycleState.created);
    assert(invoke(functions, "domain_set_time_scale", domainId, floatingValue(0.5)).status == SULFUR_STATUS_SUCCESS);
    assert(domain.timeScale() == 0.5);
    ScriptCallResult pause = invoke(functions, "domain_pause", domainId);
    assert(pause.status != SULFUR_STATUS_SUCCESS);
    assert(pause.message() == "domain_pause: invalidLifecycleTransition");

    ScriptCallResult created = invoke(functions, "entity_create", domainId);
    assert(created.status == SULFUR_STATUS_SUCCESS && created.value.as.i64 > 0);
    sulfur_embed_value entityId = created.value;
    assert(invoke(functions, "entity_exists", domainId, entityId).value.as.i64 == 1);
    assert(invoke(functions, "entity_count", domainId).value.as.i64 == 1);
    assert(invoke(functions, "entity_deactivate", domainId, entityId).status == SULFUR_STATUS_SUCCESS);
    Entity entity;
    assert(domain.entities().lookup(cast(ulong) entityId.as.i64, entity));
    assert(entity.state() == EntityLifecycleState.inactive);
    assert(invoke(functions, "entity_activate", domainId, entityId).status == SULFUR_STATUS_SUCCESS);
    assert(entity.state() == EntityLifecycleState.active);
    ScriptCallResult name = invoke(functions, "entity_name", domainId, entityId);
    assert(name.status == SULFUR_STATUS_SUCCESS && name.value.kind == SULFUR_EMBED_STRING);

    string healthType = "bluelava.test.script.health";
    assert(invoke(functions, "component_has", domainId, entityId, textValue(healthType)).value.as.i64 == 0);
    assert(invoke(functions, "component_attach", domainId, entityId, textValue(healthType)).status ==
        SULFUR_STATUS_SUCCESS);
    assert(invoke(functions, "component_has", domainId, entityId, textValue(healthType)).value.as.i64 == 1);
    ScriptCallResult points = invoke(functions, "component_get", domainId, entityId,
        textValue(healthType), textValue("points"));
    assert(points.status == SULFUR_STATUS_SUCCESS);
    assert(points.value.kind == SULFUR_EMBED_F64 && points.value.as.f64 == 10.0);
    assert(invoke(functions, "component_set", domainId, entityId, textValue(healthType),
        textValue("points"), integerValue(25)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(functions, "component_get", domainId, entityId, textValue(healthType),
        textValue("points")).value.as.f64 == 25.0);
    assert(invoke(functions, "component_set", domainId, entityId, textValue(healthType),
        textValue("regenerating"), integerValue(1)).status == SULFUR_STATUS_SUCCESS);
    ScriptCallResult regenerating = invoke(functions, "component_get", domainId, entityId,
        textValue(healthType), textValue("regenerating"));
    assert(regenerating.value.kind == SULFUR_EMBED_BOOL && regenerating.value.as.boolean);
    assert(invoke(functions, "component_set", domainId, entityId, textValue(healthType),
        textValue("level"), integerValue(7)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(functions, "component_get", domainId, entityId, textValue(healthType),
        textValue("level")).value.as.i64 == 7);
    ScriptCallResult wrongKind = invoke(functions, "component_set", domainId, entityId,
        textValue(healthType), textValue("level"), textValue("seven"));
    assert(wrongKind.status == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(wrongKind.diagnostic.kind == SULFUR_EMBED_ERROR_CONVERSION);
    ScriptCallResult unknownProperty = invoke(functions, "component_set", domainId, entityId,
        textValue(healthType), textValue("missing"), integerValue(1));
    assert(unknownProperty.message() == "component_set: unknown property missing");
    assert(invoke(functions, "component_remove", domainId, entityId, textValue(healthType)).status ==
        SULFUR_STATUS_SUCCESS);
    ScriptCallResult removedAgain = invoke(functions, "component_remove", domainId, entityId,
        textValue(healthType));
    assert(removedAgain.message() == "component_remove: componentNotFound");

    assert(invoke(functions, "entity_destroy", domainId, entityId).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(functions, "entity_exists", domainId, entityId).value.as.i64 == 0);
    assert(invoke(functions, "entity_destroy", domainId, entityId).message() ==
        "entity_destroy: entityNotFound");
}

// Malformed arguments fail with Sulfur diagnostics instead of D exceptions.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    ScriptFunction[] functions = new ScriptApi(context).functions();

    ScriptCallResult unknownDomain = invoke(functions, "entity_create", integerValue(99));
    assert(unknownDomain.status == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(unknownDomain.diagnostic.kind == SULFUR_EMBED_ERROR_RUNTIME);
    assert(unknownDomain.message() == "entity_create: unknown domain 99");

    ScriptCallResult arity = invoke(functions, "entity_create");
    assert(arity.status == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(arity.message() == "entity_create: expects 1 arguments");

    ScriptCallResult notIdentifier = invoke(functions, "entity_count", integerValue(0));
    assert(notIdentifier.diagnostic.kind == SULFUR_EMBED_ERROR_CONVERSION);
    ScriptCallResult fractional = invoke(functions, "entity_count", floatingValue(1.5));
    assert(fractional.message() == "entity_count: argument 0 must be an integer");
    ScriptCallResult notText = invoke(functions, "domain_find", integerValue(1));
    assert(notText.message() == "domain_find: argument 0 must be a string");
    assert(invoke(functions, "domain_find", textValue("missing")).message() ==
        "domain_find: unknown domain missing");

    ScriptFunction create;
    foreach (function_; functions)
    {
        if (function_.name == "entity_create")
        {
            create = function_;
        }
    }
    sulfur_embed_value result;
    assert(create.call(null, null, null, 1, &result, null, create.user) == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(create.call(null, null, null, 0, &result, null, null) == SULFUR_STATUS_INVALID_ARGUMENT);

    context.destroy();
    assert(invoke(functions, "domain_count").message() == "domain_count: engine context destroyed");
}

// A parallel system's API reaches only the components it declared and cannot control domains.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();

    ModuleDescriptor moduleDescriptor;
    moduleDescriptor.identifier = "bluelava.test.script-access-module";
    moduleDescriptor.displayName = "Script Access Test Module";
    moduleDescriptor.description = "Owns script access test component types";
    moduleDescriptor.semanticVersion = ModuleVersion(1, 0, 0);
    moduleDescriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    moduleDescriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    moduleDescriptor.instanceFactory = () => cast(EngineModule) new ScriptTestModule();
    ModuleRegistrationStatus moduleRegistered = context.modules().registerDescriptor(moduleDescriptor);
    assert(moduleRegistered == ModuleRegistrationStatus.success);
    ModuleActivationStatus moduleActivated = context.modules().activateModule(moduleDescriptor.identifier);
    assert(moduleActivated == ModuleActivationStatus.success);
    TypeRegistrationStatus healthRegistered = context.types().register!ScriptHealth(moduleDescriptor.identifier);
    assert(healthRegistered == TypeRegistrationStatus.success);
    TypeRegistrationStatus armorRegistered = context.types().register!ScriptArmor(moduleDescriptor.identifier);
    assert(armorRegistered == TypeRegistrationStatus.success);

    DomainConfig domainConfig;
    domainConfig.identifier = "bluelava.test.script.access";
    domainConfig.name = "Script Access Domain";
    domainConfig.description = "Declared component access test domain";
    domainConfig.stepMode = DomainStepMode.manual;
    Domain domain;
    DomainStatus domainCreated = context.domains().create(domainConfig, domain);
    assert(domainCreated == DomainStatus.success);
    string healthType = "bluelava.test.script.health";
    string armorType = "bluelava.test.script.armor";
    Entity entity;
    EntityStatus entityCreated = domain.entities().create(EntityConfig.init, entity);
    assert(entityCreated == EntityStatus.success);
    ComponentStatus healthAttached = domain.components().attachRaw(entity.id(), healthType);
    assert(healthAttached == ComponentStatus.success);
    ComponentStatus armorAttached = domain.components().attachRaw(entity.id(), armorType);
    assert(armorAttached == ComponentStatus.success);

    ScriptFunction[] functions = new ScriptApi(context, [armorType], [healthType]).functions();
    sulfur_embed_value domainId = integerValue(cast(long) domain.id());
    sulfur_embed_value entityId = integerValue(cast(long) entity.id());

    assert(invoke(functions, "component_set", domainId, entityId, textValue(healthType),
        textValue("level"), integerValue(4)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(functions, "component_get", domainId, entityId, textValue(healthType),
        textValue("level")).value.as.i64 == 4);
    assert(invoke(functions, "component_get", domainId, entityId, textValue(armorType),
        textValue("rating")).value.as.i64 == 3);
    assert(invoke(functions, "component_has", domainId, entityId, textValue(armorType)).value.as.i64 == 1);

    ScriptCallResult readOnly = invoke(functions, "component_set", domainId, entityId,
        textValue(armorType), textValue("rating"), integerValue(9));
    assert(readOnly.status == SULFUR_STATUS_INVALID_ARGUMENT);
    assert(readOnly.diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);
    assert(readOnly.message() == "component_set: bluelava.test.script.armor is not declared for writing by this system");
    assert(invoke(functions, "component_remove", domainId, entityId, textValue(armorType)).message() ==
        "component_remove: bluelava.test.script.armor is not declared for writing by this system");
    assert(invoke(functions, "component_has", domainId, entityId, textValue("bluelava.test.script.other")).message() ==
        "component_has: bluelava.test.script.other is not declared for reading by this system");
    assert(invoke(functions, "domain_pause", domainId).message() ==
        "domain_pause: not available to parallel systems");
    assert(invoke(functions, "domain_set_time_scale", domainId, floatingValue(2.0)).message() ==
        "domain_set_time_scale: not available to parallel systems");
    assert(domain.timeScale() == 1.0);

    ScriptCallResult name = invoke(functions, "domain_identifier", domainId);
    assert(name.status == SULFUR_STATUS_SUCCESS);
    assert(name.value.as.string.data[0 .. name.value.as.string.size] == domainConfig.identifier);
    assert(invoke(functions, "entity_count", domainId).value.as.i64 == 1);

    ScriptFunction[] undeclared = new ScriptApi(context, null, null).functions();
    assert(invoke(undeclared, "component_get", domainId, entityId, textValue(healthType),
        textValue("level")).message() ==
        "component_get: bluelava.test.script.health is not declared for reading by this system");
}
