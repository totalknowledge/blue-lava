// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_runtime_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.scripting;
import bluelava.core.scripting_runtime;
import bluelava.core.system : SystemPhase, SystemStatus;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.sulfur.native;
import core.stdc.string : strlen;

@Component("bluelava.test.scriptrt.marker")
private struct ScriptMarker
{
    @Editable
    long value = 0;
}

private final class ScriptRuntimeTestModule : EngineModule {}

// Imports bluelava.entity_create, entity_count and entity_exists; exports spawn(domain) -> entity count.
private static immutable ubyte[] spawnModule = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0c, 0x02, 0x60,
    0x01, 0x7e, 0x01, 0x7e, 0x60, 0x02, 0x7e, 0x7e, 0x01, 0x7e, 0x02, 0x4b,
    0x03, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0d, 0x65,
    0x6e, 0x74, 0x69, 0x74, 0x79, 0x5f, 0x63, 0x72, 0x65, 0x61, 0x74, 0x65,
    0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0c,
    0x65, 0x6e, 0x74, 0x69, 0x74, 0x79, 0x5f, 0x63, 0x6f, 0x75, 0x6e, 0x74,
    0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x0d,
    0x65, 0x6e, 0x74, 0x69, 0x74, 0x79, 0x5f, 0x65, 0x78, 0x69, 0x73, 0x74,
    0x73, 0x00, 0x01, 0x03, 0x02, 0x01, 0x00, 0x07, 0x09, 0x01, 0x05, 0x73,
    0x70, 0x61, 0x77, 0x6e, 0x00, 0x03, 0x0a, 0x1b, 0x01, 0x19, 0x01, 0x01,
    0x7e, 0x20, 0x00, 0x10, 0x00, 0x21, 0x01, 0x20, 0x00, 0x20, 0x01, 0x10,
    0x02, 0x50, 0x04, 0x40, 0x00, 0x0b, 0x20, 0x00, 0x10, 0x01, 0x0b,
];

private Domain createScriptDomain(EngineContext context)
{
    DomainConfig config;
    config.identifier = "bluelava.test.scriptrt.domain";
    config.name = "Script Runtime Domain";
    config.description = "Script runtime test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);
    return domain;
}

private sulfur_embed_registry* createRegistry()
{
    sulfur_embed_registry* registry;
    assert(sulfur_embed_registry_create(&registry) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_embed_registry_register(registry,
        cast(sulfur_embed_adapter*) sulfur_embed_webassembly_adapter()) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_embed_registry_register(registry,
        cast(sulfur_embed_adapter*) sulfur_embed_javascript_adapter()) == SULFUR_STATUS_SUCCESS);
    return registry;
}

private string diagnosticMessage(ref const sulfur_embed_diagnostic diagnostic)
{
    return diagnostic.message[0 .. strlen(diagnostic.message.ptr)].idup;
}

private sulfur_status loadWebAssembly(ScriptRuntime runtime)
{
    sulfur_embed_request load;
    load.operation = SULFUR_EMBED_LOAD_ARTIFACT;
    load.as.artifact.data = spawnModule.ptr;
    load.as.artifact.size = spawnModule.length;
    return sulfur_embed_execute(runtime.context(), &load, null);
}

// WebAssembly is enabled by default and calls permitted engine functions through Sulfur imports.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    Domain domain = createScriptDomain(context);
    sulfur_embed_registry* registry = createRegistry();
    scope (exit) sulfur_embed_registry_destroy(registry);

    ScriptingConfig config;
    config.surfaces[ScriptApiSurface.entity] = true;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, registry, config, ScriptLanguage.webassembly,
        sulfur_embed_config.init, null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS,
        diagnosticMessage(diagnostic));
    foreach (function_; runtime.functionsBound())
    {
        assert(function_.surface == ScriptApiSurface.entity);
    }
    assert(loadWebAssembly(runtime) == SULFUR_STATUS_SUCCESS);

    sulfur_embed_value domainId;
    domainId.kind = SULFUR_EMBED_I64;
    domainId.as.i64 = cast(long) domain.id();
    sulfur_embed_request spawn;
    spawn.operation = SULFUR_EMBED_CALL;
    spawn.as.call.name = "spawn";
    spawn.as.call.arguments = &domainId;
    spawn.as.call.count = 1;
    sulfur_embed_value result;
    assert(sulfur_embed_execute(runtime.context(), &spawn, &result) == SULFUR_STATUS_SUCCESS);
    assert(result.kind == SULFUR_EMBED_I64 && result.as.i64 == 1);
    sulfur_embed_value_release(&result);
    assert(sulfur_embed_execute(runtime.context(), &spawn, &result) == SULFUR_STATUS_SUCCESS);
    assert(result.as.i64 == 2);
    sulfur_embed_value_release(&result);
    assert(domain.entities().count() == 2);

    domainId.as.i64 = 999;
    assert(sulfur_embed_execute(runtime.context(), &spawn, &result) != SULFUR_STATUS_SUCCESS);
    assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);
    assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);
}

// Surfaces the designer did not enable are never bound, so the module's imports cannot resolve.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    sulfur_embed_registry* registry = createRegistry();
    scope (exit) sulfur_embed_registry_destroy(registry);

    ScriptingConfig config;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, registry, config, ScriptLanguage.webassembly,
        sulfur_embed_config.init, null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS);
    assert(runtime.functionsBound().length == 0);
    assert(loadWebAssembly(runtime) != SULFUR_STATUS_SUCCESS);
    assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);

    ScriptRuntime disabled;
    assert(ScriptRuntime.create(context, registry, config, ScriptLanguage.javascript,
        sulfur_embed_config.init, null, disabled, diagnostic) == SULFUR_STATUS_UNSUPPORTED);
    assert(disabled is null);
    assert(diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);
    assert(diagnosticMessage(diagnostic) == "Script language disabled by configuration: javascript");

    config.languages[ScriptLanguage.python] = true;
    ScriptRuntime unregistered;
    assert(ScriptRuntime.create(context, registry, config, ScriptLanguage.python,
        sulfur_embed_config.init, null, unregistered, diagnostic) == SULFUR_STATUS_UNSUPPORTED);
    assert(diagnosticMessage(diagnostic) == "No Sulfur Embed adapter registered for python");

    config.mode = ScriptExecutionModeSelection.sandboxed;
    ScriptRuntime sandboxed;
    assert(ScriptRuntime.create(context, registry, config, ScriptLanguage.webassembly,
        sulfur_embed_config.init, null, sandboxed, diagnostic) == SULFUR_STATUS_UNSUPPORTED);
    assert(diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);
}

// JavaScript reaches every enabled surface: entities, components, systems and events.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();

    ModuleDescriptor moduleDescriptor;
    moduleDescriptor.identifier = "bluelava.test.scriptrt-module";
    moduleDescriptor.displayName = "Script Runtime Test Module";
    moduleDescriptor.description = "Owns script runtime test component types";
    moduleDescriptor.semanticVersion = ModuleVersion(1, 0, 0);
    moduleDescriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    moduleDescriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    moduleDescriptor.instanceFactory = () => cast(EngineModule) new ScriptRuntimeTestModule();
    assert(context.modules().registerDescriptor(moduleDescriptor) == ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(moduleDescriptor.identifier) == ModuleActivationStatus.success);
    assert(context.types().register!ScriptMarker(moduleDescriptor.identifier) == TypeRegistrationStatus.success);
    Domain domain = createScriptDomain(context);

    sulfur_embed_registry* registry = createRegistry();
    scope (exit) sulfur_embed_registry_destroy(registry);
    ScriptingConfig config;
    config.languages[ScriptLanguage.javascript] = true;
    foreach (ref enabled; config.surfaces)
    {
        enabled = true;
    }
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, registry, config, ScriptLanguage.javascript,
        sulfur_embed_config.init, null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS,
        diagnosticMessage(diagnostic));

    string script = `
        var log = [];
        var ticks = 0;
        function onEntity(event) { log.push(event.kind + ":" + event.entity); }
        function onComponent(event) { log.push(event.kind + ":" + event.type); }
        function tick(domain, delta) { ticks += Number(delta); bluelava.entity_create(domain); return true; }
        function setup(name) {
            var domain = bluelava.domain_find(name);
            bluelava.event_on("entity_lifecycle", onEntity);
            bluelava.event_on("component_lifecycle", onComponent);
            bluelava.system_register(domain, "script.spawner", "update", tick);
            var entity = bluelava.entity_create(domain);
            bluelava.component_attach(domain, entity, "bluelava.test.scriptrt.marker");
            bluelava.component_set(domain, entity, "bluelava.test.scriptrt.marker", "value", 5);
            return bluelava.component_get(domain, entity, "bluelava.test.scriptrt.marker", "value");
        }
        function denied() {
            try { bluelava.system_register(1, "x", "sometime", tick); return "accepted"; }
            catch (error) { return String(error.message || error); }
        }
        function summary() { return log.join(",") + "|" + ticks; }
    `;
    sulfur_embed_request evaluate;
    evaluate.operation = SULFUR_EMBED_EVALUATE;
    evaluate.as.evaluate.source = script.ptr;
    evaluate.as.evaluate.size = script.length;
    evaluate.as.evaluate.filename = "scripting_runtime_test.js";
    assert(sulfur_embed_execute(runtime.context(), &evaluate, null) == SULFUR_STATUS_SUCCESS,
        diagnosticMessage(*sulfur_embed_last_diagnostic(runtime.context())));

    string domainName = "bluelava.test.scriptrt.domain";
    sulfur_embed_value nameArgument;
    nameArgument.kind = SULFUR_EMBED_STRING;
    nameArgument.as.string.data = domainName.ptr;
    nameArgument.as.string.size = domainName.length;
    sulfur_embed_request setup;
    setup.operation = SULFUR_EMBED_CALL;
    setup.as.call.name = "setup";
    setup.as.call.arguments = &nameArgument;
    setup.as.call.count = 1;
    sulfur_embed_value result;
    assert(sulfur_embed_execute(runtime.context(), &setup, &result) == SULFUR_STATUS_SUCCESS,
        diagnosticMessage(*sulfur_embed_last_diagnostic(runtime.context())));
    long markerValue;
    assert(sulfur_embed_value_to_i64(&result, &markerValue) == SULFUR_STATUS_SUCCESS);
    assert(markerValue == 5);
    sulfur_embed_value_release(&result);
    assert(domain.entities().count() == 1);
    assert(domain.systems().count() == 1);

    assert(domain.systems().executePhase(SystemPhase.update, 7) == SystemStatus.success);
    assert(domain.entities().count() == 2);

    sulfur_embed_request call;
    call.operation = SULFUR_EMBED_CALL;
    call.as.call.name = "denied";
    assert(sulfur_embed_execute(runtime.context(), &call, &result) == SULFUR_STATUS_SUCCESS);
    assert(result.kind == SULFUR_EMBED_STRING);
    assert(result.as.string.data[0 .. result.as.string.size] == "system_register: unknown system phase sometime");
    sulfur_embed_value_release(&result);

    call.as.call.name = "summary";
    assert(sulfur_embed_execute(runtime.context(), &call, &result) == SULFUR_STATUS_SUCCESS);
    assert(result.kind == SULFUR_EMBED_STRING);
    assert(result.as.string.data[0 .. result.as.string.size] ==
        "created:1,added:bluelava.test.scriptrt.marker,created:2|7");
    sulfur_embed_value_release(&result);

    assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);
    assert(domain.systems().count() == 0);
    Entity spawned;
    assert(domain.entities().create(EntityConfig.init, spawned) == EntityStatus.success);
}
