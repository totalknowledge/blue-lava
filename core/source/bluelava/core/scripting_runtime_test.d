// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_runtime_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.scripting;
import bluelava.core.scripting_runtime;
import bluelava.core.system : SystemDescriptor, SystemExecutionMode, SystemPhase, SystemStatus;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.sulfur.native;
import core.stdc.string : strlen;

@Component("bluelava.test.scriptrt.marker")
private struct ScriptMarker
{
    @Editable
    long value = 0;

    @Editable immutable(PropertyMapEntry)[] details;
    @Editable immutable(PropertyValue)[] rewards;
    @Editable immutable(ubyte)[] bytes;
}

@Component("bluelava.test.scriptrt.other")
private struct ScriptOther
{
    @Editable
    long value = 0;
}

private final class ScriptRuntimeTestModule : EngineModule {}

private extern(C) sulfur_status countMapEntries(sulfur_embed_context*, void*, const(sulfur_embed_value)* arguments,
    size_t count, sulfur_embed_value* result, sulfur_embed_diagnostic*, void*)
{
    if (count != 1 || arguments[0].kind != SULFUR_EMBED_MAP)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    result.kind = SULFUR_EMBED_I64;
    result.as.i64 = cast(long) arguments[0].as.map.count;
    return SULFUR_STATUS_SUCCESS;
}

// Sulfur has no sandbox worker for Windows yet, so sandboxed scripts are refused there.
version (Windows) unittest
{
    auto context = EngineContext.create();
    scope (exit) context.destroy();
    ScriptingConfig config;
    config.languages[ScriptLanguage.javascript] = true;
    config.mode = ScriptExecutionModeSelection.sandboxed;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, config, "javascript", sulfur_embed_configuration.init,
        null, runtime, diagnostic, null, "worker") == SULFUR_STATUS_UNSUPPORTED);
    assert(runtime is null && diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);
    assert(diagnosticMessage(diagnostic) == "Sandbox workers are unavailable on Windows");
}

version (Posix) unittest
{
    import std.array : replicate;
    import std.string : toStringz;

    auto context = EngineContext.create();
    scope (exit) context.destroy();
    ScriptingConfig config;
    config.languages[ScriptLanguage.javascript] = true;
    config.surfaces[ScriptApiSurface.core] = true;
    config.mode = ScriptExecutionModeSelection.sandboxed;
    auto worker = scriptWorkerPath("javascript");
    assert(worker.length != 0);
    auto signature = new ScriptSignature([SULFUR_EMBED_MAP, SULFUR_EMBED_I64], SULFUR_EMBED_I64, 1);
    auto functions = [ScriptFunction(ScriptApiSurface.core, "count_entries", signature, &countMapEntries)];
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, config, "javascript", sulfur_embed_configuration.init,
        functions, runtime, diagnostic, null, worker) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    scope (exit) runtime.destroy();
    auto source = "/*" ~ " ".replicate(96 * 1024) ~ "*/\n" ~
        "function count() { return bluelava.count_entries({left: 12, right: 34}); }";
    sulfur_embed_request request;
    request.operation = SULFUR_EMBED_EVALUATE;
    request.as.evaluate.source = source.ptr;
    request.as.evaluate.size = source.length;
    request.as.evaluate.filename = "large-source.js".toStringz;
    assert(runtime.execute(request, null, diagnostic) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    request = sulfur_embed_request.init;
    request.operation = SULFUR_EMBED_CALL;
    request.as.call.name = "count".toStringz;
    sulfur_embed_value result;
    scope (exit) sulfur_embed_value_release(&result);
    assert(runtime.execute(request, &result, diagnostic) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    assert(result.kind == SULFUR_EMBED_I64 && result.as.i64 == 2);
}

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

// Imports bluelava.time_utc and time_local_offset; exports utc() and offset(utcMilliseconds), which forward to them.
private static immutable ubyte[] clockModule = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0a, 0x02, 0x60,
    0x00, 0x01, 0x7e, 0x60, 0x01, 0x7e, 0x01, 0x7e, 0x02, 0x32, 0x02, 0x08,
    0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x08, 0x74, 0x69, 0x6d,
    0x65, 0x5f, 0x75, 0x74, 0x63, 0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65,
    0x6c, 0x61, 0x76, 0x61, 0x11, 0x74, 0x69, 0x6d, 0x65, 0x5f, 0x6c, 0x6f,
    0x63, 0x61, 0x6c, 0x5f, 0x6f, 0x66, 0x66, 0x73, 0x65, 0x74, 0x00, 0x01,
    0x03, 0x03, 0x02, 0x00, 0x01, 0x07, 0x10, 0x02, 0x03, 0x75, 0x74, 0x63,
    0x00, 0x02, 0x06, 0x6f, 0x66, 0x66, 0x73, 0x65, 0x74, 0x00, 0x03, 0x0a,
    0x0d, 0x02, 0x04, 0x00, 0x10, 0x00, 0x0b, 0x06, 0x00, 0x20, 0x00, 0x10,
    0x01, 0x0b,
];

// Imports the typed settings_set_* and settings_stage_* functions; exports set_KIND(setting, value) and
// stage_KIND(setting, value), which forward to them and return 1. `setting` indexes settingsModuleSettings and a
// text value indexes settingsModuleTexts.
private static immutable ubyte[] settingsModule = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x2c, 0x07, 0x60,
    0x03, 0x7f, 0x7f, 0x7f, 0x00, 0x60, 0x03, 0x7f, 0x7f, 0x7e, 0x00, 0x60,
    0x03, 0x7f, 0x7f, 0x7c, 0x00, 0x60, 0x04, 0x7f, 0x7f, 0x7f, 0x7f, 0x00,
    0x60, 0x02, 0x7e, 0x7f, 0x01, 0x7e, 0x60, 0x02, 0x7e, 0x7e, 0x01, 0x7e,
    0x60, 0x02, 0x7e, 0x7c, 0x01, 0x7e, 0x02, 0x81, 0x02, 0x08, 0x08, 0x62,
    0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x14, 0x73, 0x65, 0x74, 0x74,
    0x69, 0x6e, 0x67, 0x73, 0x5f, 0x73, 0x65, 0x74, 0x5f, 0x62, 0x6f, 0x6f,
    0x6c, 0x65, 0x61, 0x6e, 0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c,
    0x61, 0x76, 0x61, 0x16, 0x73, 0x65, 0x74, 0x74, 0x69, 0x6e, 0x67, 0x73,
    0x5f, 0x73, 0x74, 0x61, 0x67, 0x65, 0x5f, 0x62, 0x6f, 0x6f, 0x6c, 0x65,
    0x61, 0x6e, 0x00, 0x00, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76,
    0x61, 0x14, 0x73, 0x65, 0x74, 0x74, 0x69, 0x6e, 0x67, 0x73, 0x5f, 0x73,
    0x65, 0x74, 0x5f, 0x69, 0x6e, 0x74, 0x65, 0x67, 0x65, 0x72, 0x00, 0x01,
    0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x16, 0x73, 0x65,
    0x74, 0x74, 0x69, 0x6e, 0x67, 0x73, 0x5f, 0x73, 0x74, 0x61, 0x67, 0x65,
    0x5f, 0x69, 0x6e, 0x74, 0x65, 0x67, 0x65, 0x72, 0x00, 0x01, 0x08, 0x62,
    0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x13, 0x73, 0x65, 0x74, 0x74,
    0x69, 0x6e, 0x67, 0x73, 0x5f, 0x73, 0x65, 0x74, 0x5f, 0x6e, 0x75, 0x6d,
    0x62, 0x65, 0x72, 0x00, 0x02, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61,
    0x76, 0x61, 0x15, 0x73, 0x65, 0x74, 0x74, 0x69, 0x6e, 0x67, 0x73, 0x5f,
    0x73, 0x74, 0x61, 0x67, 0x65, 0x5f, 0x6e, 0x75, 0x6d, 0x62, 0x65, 0x72,
    0x00, 0x02, 0x08, 0x62, 0x6c, 0x75, 0x65, 0x6c, 0x61, 0x76, 0x61, 0x11,
    0x73, 0x65, 0x74, 0x74, 0x69, 0x6e, 0x67, 0x73, 0x5f, 0x73, 0x65, 0x74,
    0x5f, 0x74, 0x65, 0x78, 0x74, 0x00, 0x03, 0x08, 0x62, 0x6c, 0x75, 0x65,
    0x6c, 0x61, 0x76, 0x61, 0x13, 0x73, 0x65, 0x74, 0x74, 0x69, 0x6e, 0x67,
    0x73, 0x5f, 0x73, 0x74, 0x61, 0x67, 0x65, 0x5f, 0x74, 0x65, 0x78, 0x74,
    0x00, 0x03, 0x03, 0x09, 0x08, 0x04, 0x04, 0x05, 0x05, 0x06, 0x06, 0x05,
    0x05, 0x04, 0x05, 0x01, 0x70, 0x01, 0x01, 0x01, 0x05, 0x03, 0x01, 0x00,
    0x01, 0x06, 0x07, 0x01, 0x7f, 0x01, 0x41, 0xd0, 0x11, 0x0b, 0x07, 0x7a,
    0x09, 0x06, 0x6d, 0x65, 0x6d, 0x6f, 0x72, 0x79, 0x02, 0x00, 0x0b, 0x73,
    0x65, 0x74, 0x5f, 0x62, 0x6f, 0x6f, 0x6c, 0x65, 0x61, 0x6e, 0x00, 0x08,
    0x0d, 0x73, 0x74, 0x61, 0x67, 0x65, 0x5f, 0x62, 0x6f, 0x6f, 0x6c, 0x65,
    0x61, 0x6e, 0x00, 0x09, 0x0b, 0x73, 0x65, 0x74, 0x5f, 0x69, 0x6e, 0x74,
    0x65, 0x67, 0x65, 0x72, 0x00, 0x0a, 0x0d, 0x73, 0x74, 0x61, 0x67, 0x65,
    0x5f, 0x69, 0x6e, 0x74, 0x65, 0x67, 0x65, 0x72, 0x00, 0x0b, 0x0a, 0x73,
    0x65, 0x74, 0x5f, 0x6e, 0x75, 0x6d, 0x62, 0x65, 0x72, 0x00, 0x0c, 0x0c,
    0x73, 0x74, 0x61, 0x67, 0x65, 0x5f, 0x6e, 0x75, 0x6d, 0x62, 0x65, 0x72,
    0x00, 0x0d, 0x08, 0x73, 0x65, 0x74, 0x5f, 0x74, 0x65, 0x78, 0x74, 0x00,
    0x0e, 0x0a, 0x73, 0x74, 0x61, 0x67, 0x65, 0x5f, 0x74, 0x65, 0x78, 0x74,
    0x00, 0x0f, 0x0a, 0xa1, 0x03, 0x08, 0x2c, 0x01, 0x01, 0x7f, 0x20, 0x00,
    0xa7, 0x41, 0x03, 0x74, 0x22, 0x02, 0x41, 0x80, 0x88, 0x80, 0x80, 0x00,
    0x6a, 0x28, 0x02, 0x00, 0x20, 0x02, 0x41, 0x84, 0x88, 0x80, 0x80, 0x00,
    0x6a, 0x28, 0x02, 0x00, 0x20, 0x01, 0x10, 0x80, 0x80, 0x80, 0x80, 0x00,
    0x42, 0x01, 0x0b, 0x2c, 0x01, 0x01, 0x7f, 0x20, 0x00, 0xa7, 0x41, 0x03,
    0x74, 0x22, 0x02, 0x41, 0x80, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02,
    0x00, 0x20, 0x02, 0x41, 0x84, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02,
    0x00, 0x20, 0x01, 0x10, 0x81, 0x80, 0x80, 0x80, 0x00, 0x42, 0x01, 0x0b,
    0x2c, 0x01, 0x01, 0x7f, 0x20, 0x00, 0xa7, 0x41, 0x03, 0x74, 0x22, 0x02,
    0x41, 0x80, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x02,
    0x41, 0x84, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x01,
    0x10, 0x82, 0x80, 0x80, 0x80, 0x00, 0x42, 0x01, 0x0b, 0x2c, 0x01, 0x01,
    0x7f, 0x20, 0x00, 0xa7, 0x41, 0x03, 0x74, 0x22, 0x02, 0x41, 0x80, 0x88,
    0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x02, 0x41, 0x84, 0x88,
    0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x01, 0x10, 0x83, 0x80,
    0x80, 0x80, 0x00, 0x42, 0x01, 0x0b, 0x2c, 0x01, 0x01, 0x7f, 0x20, 0x00,
    0xa7, 0x41, 0x03, 0x74, 0x22, 0x02, 0x41, 0x80, 0x88, 0x80, 0x80, 0x00,
    0x6a, 0x28, 0x02, 0x00, 0x20, 0x02, 0x41, 0x84, 0x88, 0x80, 0x80, 0x00,
    0x6a, 0x28, 0x02, 0x00, 0x20, 0x01, 0x10, 0x84, 0x80, 0x80, 0x80, 0x00,
    0x42, 0x01, 0x0b, 0x2c, 0x01, 0x01, 0x7f, 0x20, 0x00, 0xa7, 0x41, 0x03,
    0x74, 0x22, 0x02, 0x41, 0x80, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02,
    0x00, 0x20, 0x02, 0x41, 0x84, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02,
    0x00, 0x20, 0x01, 0x10, 0x85, 0x80, 0x80, 0x80, 0x00, 0x42, 0x01, 0x0b,
    0x48, 0x01, 0x01, 0x7f, 0x20, 0x00, 0xa7, 0x41, 0x03, 0x74, 0x22, 0x02,
    0x41, 0x80, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x02,
    0x41, 0x84, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x01,
    0xa7, 0x41, 0x03, 0x74, 0x22, 0x02, 0x41, 0xc0, 0x88, 0x80, 0x80, 0x00,
    0x6a, 0x28, 0x02, 0x00, 0x20, 0x02, 0x41, 0xc4, 0x88, 0x80, 0x80, 0x00,
    0x6a, 0x28, 0x02, 0x00, 0x10, 0x86, 0x80, 0x80, 0x80, 0x00, 0x42, 0x01,
    0x0b, 0x48, 0x01, 0x01, 0x7f, 0x20, 0x00, 0xa7, 0x41, 0x03, 0x74, 0x22,
    0x02, 0x41, 0x80, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20,
    0x02, 0x41, 0x84, 0x88, 0x80, 0x80, 0x00, 0x6a, 0x28, 0x02, 0x00, 0x20,
    0x01, 0xa7, 0x41, 0x03, 0x74, 0x22, 0x02, 0x41, 0xc0, 0x88, 0x80, 0x80,
    0x00, 0x6a, 0x28, 0x02, 0x00, 0x20, 0x02, 0x41, 0xc4, 0x88, 0x80, 0x80,
    0x00, 0x6a, 0x28, 0x02, 0x00, 0x10, 0x87, 0x80, 0x80, 0x80, 0x00, 0x42,
    0x01, 0x0b, 0x0b, 0xd2, 0x01, 0x01, 0x00, 0x41, 0x80, 0x08, 0x0b, 0xca,
    0x01, 0x9e, 0x04, 0x00, 0x00, 0x0c, 0x00, 0x00, 0x00, 0x78, 0x04, 0x00,
    0x00, 0x0c, 0x00, 0x00, 0x00, 0xb0, 0x04, 0x00, 0x00, 0x0d, 0x00, 0x00,
    0x00, 0x85, 0x04, 0x00, 0x00, 0x0b, 0x00, 0x00, 0x00, 0x5c, 0x04, 0x00,
    0x00, 0x09, 0x00, 0x00, 0x00, 0xbe, 0x04, 0x00, 0x00, 0x0b, 0x00, 0x00,
    0x00, 0x66, 0x04, 0x00, 0x00, 0x0b, 0x00, 0x00, 0x00, 0x91, 0x04, 0x00,
    0x00, 0x0c, 0x00, 0x00, 0x00, 0x58, 0x04, 0x00, 0x00, 0x03, 0x00, 0x00,
    0x00, 0xab, 0x04, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x72, 0x04, 0x00,
    0x00, 0x05, 0x00, 0x00, 0x00, 0x6c, 0x6f, 0x77, 0x00, 0x74, 0x65, 0x73,
    0x74, 0x2e, 0x74, 0x65, 0x78, 0x74, 0x00, 0x74, 0x65, 0x73, 0x74, 0x2e,
    0x73, 0x65, 0x63, 0x72, 0x65, 0x74, 0x00, 0x6f, 0x74, 0x68, 0x65, 0x72,
    0x00, 0x74, 0x65, 0x73, 0x74, 0x2e, 0x69, 0x6e, 0x74, 0x65, 0x67, 0x65,
    0x72, 0x00, 0x74, 0x65, 0x73, 0x74, 0x2e, 0x6e, 0x75, 0x6d, 0x62, 0x65,
    0x72, 0x00, 0x74, 0x65, 0x73, 0x74, 0x2e, 0x75, 0x6e, 0x6b, 0x6e, 0x6f,
    0x77, 0x6e, 0x00, 0x74, 0x65, 0x73, 0x74, 0x2e, 0x62, 0x6f, 0x6f, 0x6c,
    0x65, 0x61, 0x6e, 0x00, 0x68, 0x69, 0x67, 0x68, 0x00, 0x74, 0x65, 0x73,
    0x74, 0x2e, 0x75, 0x6e, 0x73, 0x69, 0x67, 0x6e, 0x65, 0x64, 0x00, 0x74,
    0x65, 0x73, 0x74, 0x2e, 0x6c, 0x6f, 0x63, 0x6b, 0x65, 0x64, 0x00,
];
private static immutable string[] settingsModuleSettings = ["test.boolean", "test.integer", "test.unsigned",
    "test.number", "test.text", "test.locked", "test.secret", "test.unknown"];
private static immutable string[] settingsModuleTexts = ["low", "high", "other"];

private Domain createScriptDomain(EngineContext context)
{
    DomainConfig config;
    config.identifier = "bluelava.test.scriptrt.domain";
    config.name = "Script Runtime Domain";
    config.description = "Script runtime test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    DomainStatus created = context.domains().create(config, domain);
    assert(created == DomainStatus.success);
    return domain;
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

private sulfur_status loadSettingsModule(ScriptRuntime runtime, ref sulfur_embed_diagnostic diagnostic)
{
    sulfur_embed_request load;
    load.operation = SULFUR_EMBED_LOAD_ARTIFACT;
    load.as.artifact.data = settingsModule.ptr;
    load.as.artifact.size = settingsModule.length;
    return runtime.execute(load, null, diagnostic);
}

// WebAssembly calls permitted engine functions through Sulfur imports.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    Domain domain = createScriptDomain(context);

    ScriptingConfig config;
    config.languages[ScriptLanguage.webassembly] = true;
    config.surfaces[ScriptApiSurface.entity] = true;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly,
        sulfur_embed_configuration.init, null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS,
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

// WebAssembly reads the wall clock and the local offset, in-process and through a sandbox worker.
version (Posix) unittest
{
    import core.sys.posix.time : tzset;
    import std.datetime.systime : Clock;
    import std.process : environment;
    import std.string : toStringz;

    string previousZone = environment.get("TZ");
    environment["TZ"] = "EST5EDT,M3.2.0,M11.1.0";
    tzset();
    scope (exit)
    {
        if (previousZone is null)
            environment.remove("TZ");
        else
            environment["TZ"] = previousZone;
        tzset();
    }

    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    foreach (mode; [ScriptExecutionModeSelection.restricted, ScriptExecutionModeSelection.sandboxed])
    {
        ScriptingConfig config;
        config.languages[ScriptLanguage.webassembly] = true;
        config.surfaces[ScriptApiSurface.core] = true;
        config.mode = mode;
        string worker;
        if (mode == ScriptExecutionModeSelection.sandboxed)
        {
            worker = scriptWorkerPath("webassembly");
            assert(worker.length != 0);
        }
        ScriptRuntime runtime;
        sulfur_embed_diagnostic diagnostic;
        sulfur_status created = ScriptRuntime.create(context, config, "webassembly",
            sulfur_embed_configuration.init, null, runtime, diagnostic, null, worker);
        assert(created == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        scope (exit) runtime.destroy();

        sulfur_embed_request load;
        load.operation = SULFUR_EMBED_LOAD_ARTIFACT;
        load.as.artifact.data = clockModule.ptr;
        load.as.artifact.size = clockModule.length;
        sulfur_status loaded = runtime.execute(load, null, diagnostic);
        assert(loaded == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));

        sulfur_status call(string name, sulfur_embed_value[] arguments, out long value)
        {
            sulfur_embed_request request;
            request.operation = SULFUR_EMBED_CALL;
            request.as.call.name = name.toStringz;
            request.as.call.arguments = arguments.ptr;
            request.as.call.count = arguments.length;
            sulfur_embed_value result;
            scope (exit) sulfur_embed_value_release(&result);
            sulfur_status status = runtime.execute(request, &result, diagnostic);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                assert(result.kind == SULFUR_EMBED_I64);
                value = result.as.i64;
            }
            return status;
        }

        sulfur_status offsetAt(long utcMilliseconds, out long value)
        {
            sulfur_embed_value argument;
            argument.kind = SULFUR_EMBED_I64;
            argument.as.i64 = utcMilliseconds;
            return call("offset", [argument], value);
        }

        long now;
        immutable long before = Clock.currTime().toUnixTime();
        sulfur_status status = call("utc", null, now);
        immutable long after = Clock.currTime().toUnixTime();
        assert(status == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        assert(now >= before * 1000 && now < (after + 1) * 1000);

        long offset;
        status = offsetAt(1_768_478_400_000, offset); // 2026-01-15T12:00:00Z
        assert(status == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        assert(offset == -5 * 3_600_000);
        status = offsetAt(1_784_116_800_000, offset); // 2026-07-15T12:00:00Z
        assert(status == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        assert(offset == -4 * 3_600_000);
        status = offsetAt(long.max, offset);
        assert(status != SULFUR_STATUS_SUCCESS);
    }
}

// WebAssembly sets and stages settings of every kind under the same policy and validation as the untyped
// functions the other languages call.
unittest
{
    import bluelava.core.configuration : SettingRuntimeState;
    import bluelava.core.manifest : ConfigurationScope, ConfigurationSettingPolicy, ManifestStatus;
    import bluelava.core.persistence_model : propBool, propFloat, propInt, propString, propUint;
    import std.algorithm.searching : canFind, countUntil, findSplitAfter;
    import std.string : toStringz;

    enum Setting : long { boolean, integer, unsigned, number, text, locked, secret, unknown }

    static bool same(PropertyValue left, PropertyValue right)
    {
        return left.kind == right.kind && left.booleanValue == right.booleanValue &&
            left.signedValue == right.signedValue && left.unsignedValue == right.unsignedValue &&
            left.floatingValue is right.floatingValue && left.stringValue == right.stringValue;
    }

    static sulfur_embed_value integer(long value)
    {
        sulfur_embed_value result;
        result.kind = SULFUR_EMBED_I64;
        result.as.i64 = value;
        return result;
    }

    static sulfur_embed_value number(double value)
    {
        sulfur_embed_value result;
        result.kind = SULFUR_EMBED_F64;
        result.as.f64 = value;
        return result;
    }

    static sulfur_embed_value text(string value)
    {
        sulfur_embed_value result;
        result.kind = SULFUR_EMBED_STRING;
        result.as.string.data = value.ptr;
        result.as.string.size = value.length;
        return result;
    }

    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    auto configuration = context.configuration();
    void register(Setting setting, PropertyValueKind kind,
        scope void delegate(ref ConfigurationSettingPolicy) adjust = null)
    {
        ConfigurationSettingPolicy policy;
        policy.identifier = settingsModuleSettings[setting];
        policy.valueKind = kind;
        policy.defaultValue.kind = kind;
        policy.overridableScopes = [ConfigurationScope.userPreferences];
        if (adjust !is null)
            adjust(policy);
        assert(configuration.registerEngineDefault(policy) == ManifestStatus.success, policy.identifier);
    }
    register(Setting.boolean, PropertyValueKind.boolean);
    register(Setting.integer, PropertyValueKind.signedInteger, (ref policy) {
        policy.hasMinimum = policy.hasMaximum = true;
        policy.minimum = -10;
        policy.maximum = 10;
    });
    register(Setting.unsigned, PropertyValueKind.unsignedInteger);
    register(Setting.number, PropertyValueKind.floatingPoint, (ref policy) {
        policy.defaultValue.floatingValue = 0;
        policy.hasMaximum = true;
        policy.maximum = 1;
    });
    register(Setting.text, PropertyValueKind.string, (ref policy) {
        policy.allowedValues = ["low", "high"];
        policy.defaultValue.stringValue = "low";
    });
    register(Setting.locked, PropertyValueKind.signedInteger, (ref policy) { policy.overridableScopes = null; });
    register(Setting.secret, PropertyValueKind.signedInteger, (ref policy) { policy.confidential = true; });

    ScriptingConfig config;
    config.languages[ScriptLanguage.webassembly] = true;
    config.surfaces[ScriptApiSurface.settings] = true;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    sulfur_status created = ScriptRuntime.create(context, config, "webassembly",
        sulfur_embed_configuration.init, null, runtime, diagnostic);
    assert(created == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    scope (exit) runtime.destroy();
    sulfur_status loaded = loadSettingsModule(runtime, diagnostic);
    assert(loaded == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));

    sulfur_status call(string name, Setting setting, sulfur_embed_value value)
    {
        sulfur_embed_value[2] arguments = [integer(setting), value];
        sulfur_embed_request request;
        request.operation = SULFUR_EMBED_CALL;
        request.as.call.name = name.toStringz;
        request.as.call.arguments = arguments.ptr;
        request.as.call.count = arguments.length;
        sulfur_embed_value result;
        scope (exit) sulfur_embed_value_release(&result);
        diagnostic = sulfur_embed_diagnostic.init;
        return runtime.execute(request, &result, diagnostic);
    }

    ScriptFunction[] settingsFunctions = new ScriptApi(context).settingsFunctions();
    string untypedRefusal(string name, Setting setting, sulfur_embed_value value)
    {
        auto function_ = settingsFunctions[settingsFunctions.countUntil!(candidate => candidate.name == name)];
        sulfur_embed_value[2] arguments = [text(settingsModuleSettings[setting]), value];
        sulfur_embed_diagnostic failure;
        sulfur_status status = function_.call(null, null, arguments.ptr, arguments.length, null, &failure,
            function_.user);
        assert(status != SULFUR_STATUS_SUCCESS);
        return diagnosticMessage(failure).findSplitAfter(": ")[1];
    }

    SettingRuntimeState state(Setting setting)
    {
        SettingRuntimeState result;
        assert(configuration.settingState(settingsModuleSettings[setting], result));
        return result;
    }

    void accepts(string kind, Setting setting, sulfur_embed_value value, PropertyValue expected)
    {
        immutable PropertyValue before = state(setting).effective;
        assert(!same(before, expected));
        sulfur_status status = call("stage_" ~ kind, setting, value);
        assert(status == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        assert(state(setting).hasPendingChange && same(state(setting).pendingValue, expected));
        assert(same(state(setting).effective, before));
        configuration.cancelPendingChanges();
        status = call("set_" ~ kind, setting, value);
        assert(status == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        assert(!state(setting).hasPendingChange && same(state(setting).effective, expected));
    }

    // `value` reaches the guest; `argument` is what the guest passes on.
    void refuses(string kind, Setting setting, sulfur_embed_value value, sulfur_embed_value argument,
        string reason)
    {
        foreach (action; ["set_", "stage_"])
        {
            immutable string expected = untypedRefusal("settings_" ~ action[0 .. $ - 1], setting, argument);
            assert(expected.canFind(reason), expected);
            assert(call(action ~ kind, setting, value) != SULFUR_STATUS_SUCCESS);
            assert(diagnosticMessage(diagnostic).canFind("settings_" ~ action ~ kind ~ ": " ~ expected),
                diagnosticMessage(diagnostic));
            assert(!configuration.hasPendingChanges());
        }
    }

    accepts("boolean", Setting.boolean, integer(1), propBool(true));
    accepts("boolean", Setting.boolean, integer(0), propBool(false));
    accepts("integer", Setting.integer, integer(-7), propInt(-7));
    accepts("integer", Setting.unsigned, integer(long.max), propUint(long.max));
    accepts("number", Setting.number, number(0.625), propFloat(0.625));
    accepts("text", Setting.text, integer(1), propString("high"));

    refuses("integer", Setting.integer, integer(11), integer(11), "invalidSettingValue");
    refuses("number", Setting.integer, number(1.5), number(1.5), "must be an integer");
    refuses("integer", Setting.unsigned, integer(-1), integer(-1), "must be a non-negative integer");
    refuses("number", Setting.number, number(1.5), number(1.5), "invalidSettingValue");
    refuses("text", Setting.text, integer(2), text("other"), "invalidSettingValue");
    refuses("text", Setting.boolean, integer(0), text("low"), "must be an integer");
    refuses("integer", Setting.locked, integer(1), integer(1), "unauthorizedOverride");
    refuses("integer", Setting.secret, integer(1), integer(1), "setting is unavailable");
    refuses("integer", Setting.unknown, integer(1), integer(1), "setting is unavailable");
}

// Sandboxed scripts and public mods get no settings functions in any language, so a WebAssembly module that
// imports the typed ones is refused.
version (Posix) unittest
{
    import std.algorithm.searching : canFind, startsWith;

    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    string worker = scriptWorkerPath("webassembly");
    assert(worker.length != 0);
    foreach (profile; [SULFUR_EXECUTION_ENGINE, SULFUR_EXECUTION_GAME_MOD])
    {
        ScriptingConfig config;
        config.languages[ScriptLanguage.webassembly] = true;
        config.surfaces[ScriptApiSurface.settings] = true;
        config.mode = ScriptExecutionModeSelection.sandboxed;
        config.profile = profile;
        ScriptRuntime runtime;
        sulfur_embed_diagnostic diagnostic;
        sulfur_status created = ScriptRuntime.create(context, config, "webassembly",
            sulfur_embed_configuration.init, null, runtime, diagnostic, null, worker);
        assert(created == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        scope (exit) runtime.destroy();
        assert(!runtime.functionsBound().canFind!(function_ => function_.name.startsWith("settings_")));
        assert(loadSettingsModule(runtime, diagnostic) != SULFUR_STATUS_SUCCESS);
        assert(diagnosticMessage(diagnostic).canFind("Unavailable WebAssembly imports"),
            diagnosticMessage(diagnostic));
    }
}

// Surfaces the designer did not enable are never bound, so the module's imports cannot resolve.
// WebAssembly runs restricted in-process; sandboxed policies need a sandbox worker.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();

    ScriptingConfig config;
    config.languages[ScriptLanguage.webassembly] = true;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly,
        sulfur_embed_configuration.init, null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS);
    assert(runtime.functionsBound().length == 0);
    assert(loadWebAssembly(runtime) != SULFUR_STATUS_SUCCESS);
    assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);

    ScriptRuntime disabled;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.javascript,
        sulfur_embed_configuration.init, null, disabled, diagnostic) == SULFUR_STATUS_UNSUPPORTED);
    assert(disabled is null);
    assert(diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);
    assert(diagnosticMessage(diagnostic) == "Script language disabled by configuration: javascript");


    config.mode = ScriptExecutionModeSelection.sandboxed;
    ScriptRuntime sandboxed;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly,
        sulfur_embed_configuration.init, null, sandboxed, diagnostic) == SULFUR_STATUS_UNSUPPORTED);
    assert(diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);

    config.mode = ScriptExecutionModeSelection.restricted;
    config.surfaces[ScriptApiSurface.entity] = true;
    ScriptRuntime restricted;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly,
        sulfur_embed_configuration.init, null, restricted, diagnostic) == SULFUR_STATUS_SUCCESS,
        diagnosticMessage(diagnostic));
    assert(loadWebAssembly(restricted) == SULFUR_STATUS_SUCCESS,
        diagnosticMessage(*sulfur_embed_last_diagnostic(restricted.context())));
    assert(restricted.destroy() == SULFUR_STATUS_SUCCESS);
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

    ScriptingConfig config;
    config.languages[ScriptLanguage.javascript] = true;
    foreach (ref enabled; config.surfaces)
    {
        enabled = true;
    }
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.javascript,
        sulfur_embed_configuration.init, null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS,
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
            const type = "bluelava.test.scriptrt.marker";
            const details = { inventory: ["coin", { count: 3 }], enabled: true };
            bluelava.component_set(domain, entity, type, "details", details);
            details.inventory[1].count = 9;
            const stored = bluelava.component_get_map(domain, entity, type, "details");
            if (!stored.enabled || stored.inventory[0] !== "coin" || Number(stored.inventory[1].count) !== 3)
                throw new Error("nested component values did not round-trip");
            bluelava.component_set_array(domain, entity, type, "rewards", [7, "medal"]);
            const rewards = bluelava.component_get(domain, entity, type, "rewards");
            if (Number(rewards[0]) !== 7 || rewards[1] !== "medal")
                throw new Error("array component property did not round-trip");
            bluelava.component_set(domain, entity, type, "bytes", new Uint8Array([3, 27]));
            const bytes = new Uint8Array(bluelava.component_get_bytes(domain, entity, type, "bytes"));
            if (bytes[0] !== 3 || bytes[1] !== 27)
                throw new Error("binary component property did not round-trip");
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

private sulfur_status evaluateScript(sulfur_embed_context* scriptContext, string source)
{
    sulfur_embed_request evaluate;
    evaluate.operation = SULFUR_EMBED_EVALUATE;
    evaluate.as.evaluate.source = source.ptr;
    evaluate.as.evaluate.size = source.length;
    evaluate.as.evaluate.filename = "parallel_systems.js";
    return sulfur_embed_execute(scriptContext, &evaluate, null);
}

private string callForText(sulfur_embed_context* scriptContext, string name, sulfur_embed_value[] arguments...)
{
    sulfur_embed_request call;
    call.operation = SULFUR_EMBED_CALL;
    call.as.call.name = name.ptr;
    call.as.call.arguments = arguments.ptr;
    call.as.call.count = arguments.length;
    sulfur_embed_value result;
    sulfur_status status = sulfur_embed_execute(scriptContext, &call, &result);
    assert(status == SULFUR_STATUS_SUCCESS, diagnosticMessage(*sulfur_embed_last_diagnostic(scriptContext)));
    assert(result.kind == SULFUR_EMBED_STRING);
    string text = result.as.string.data[0 .. result.as.string.size].idup;
    sulfur_embed_value_release(&result);
    return text;
}

// Parallel script systems declare their components, run in their own loader-filled context
// with only that access, and are refused until Sulfur can hand a context to a worker.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();

    ModuleDescriptor moduleDescriptor;
    moduleDescriptor.identifier = "bluelava.test.scriptrt-parallel";
    moduleDescriptor.displayName = "Parallel Script Test Module";
    moduleDescriptor.description = "Owns parallel script test component types";
    moduleDescriptor.semanticVersion = ModuleVersion(1, 0, 0);
    moduleDescriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    moduleDescriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    moduleDescriptor.instanceFactory = () => cast(EngineModule) new ScriptRuntimeTestModule();
    ModuleRegistrationStatus moduleRegistered = context.modules().registerDescriptor(moduleDescriptor);
    assert(moduleRegistered == ModuleRegistrationStatus.success);
    ModuleActivationStatus moduleActivated = context.modules().activateModule(moduleDescriptor.identifier);
    assert(moduleActivated == ModuleActivationStatus.success);
    TypeRegistrationStatus markerRegistered = context.types().register!ScriptMarker(moduleDescriptor.identifier);
    assert(markerRegistered == TypeRegistrationStatus.success);
    TypeRegistrationStatus otherRegistered = context.types().register!ScriptOther(moduleDescriptor.identifier);
    assert(otherRegistered == TypeRegistrationStatus.success);
    Domain domain = createScriptDomain(context);

    ScriptingConfig config;
    config.languages[ScriptLanguage.javascript] = true;
    foreach (ref enabled; config.surfaces)
    {
        enabled = true;
    }
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    sulfur_status runtimeCreated = ScriptRuntime.create(context, config, ScriptLanguage.javascript,
        sulfur_embed_configuration.init, null, runtime, diagnostic);
    assert(runtimeCreated == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));

    string script = `
        var marker = "bluelava.test.scriptrt.marker";
        var other = "bluelava.test.scriptrt.other";
        var target = 0;
        function attempt(action) {
            try { action(); return "accepted"; }
            catch (error) { return String(error.message || error); }
        }
        function prepare(domain) {
            target = bluelava.entity_create(domain);
            bluelava.component_attach(domain, target, marker);
            bluelava.component_attach(domain, target, other);
            return target;
        }
        function parallelTick(domain, delta) {
            if (typeof bluelava.system_register !== "undefined" || typeof bluelava.event_on !== "undefined") {
                return false;
            }
            bluelava.component_set(domain, target, marker, "value", Number(delta));
            return attempt(function () { bluelava.component_get(domain, target, other, "value"); }) ===
                    "component_get: bluelava.test.scriptrt.other is not declared for reading by this system" &&
                attempt(function () { bluelava.domain_pause(domain); }) ===
                    "domain_pause: not available to parallel systems" &&
                attempt(function () { bluelava.entity_deactivate(domain, target); }) ===
                    "entity_deactivate: not available to parallel systems" &&
                attempt(function () { bluelava.entity_create(Number(domain) + 1); }) ===
                    "entity_create: parallel systems can only access their own domain";
        }
        function register(domain, options) {
            return attempt(function () {
                bluelava.system_register(domain, "script.parallel", "update", "parallelTick", options);
            });
        }
        function registerParallel(domain) {
            return register(domain, { parallel: true, write: [marker] });
        }
        function refusals(domain) {
            return [
                register(domain, { parallel: true, write: [marker] }),
                register(domain, { parallel: true, sideways: true }),
                register(domain, { parallel: true, read: marker }),
                attempt(function () {
                    bluelava.system_register(domain, "script.inline", "update", parallelTick, { parallel: true });
                }),
            ].join("|");
        }
    `;
    sulfur_status evaluated = evaluateScript(runtime.context(), script);
    assert(evaluated == SULFUR_STATUS_SUCCESS, diagnosticMessage(*sulfur_embed_last_diagnostic(runtime.context())));
    sulfur_embed_value domainId;
    domainId.kind = SULFUR_EMBED_I64;
    domainId.as.i64 = cast(long) domain.id();

    string refused = callForText(runtime.context(), "refusals", domainId);
    assert(refused ==
        "system_register: no parallel context loader was supplied|" ~
        "system_register: unknown system option sideways|" ~
        "system_register: option read must be a list of component types|" ~
        "system_register: a parallel system's callback must be a function name", refused);
    assert(domain.systems().count() == 0);

    string withoutLoader = callForText(runtime.context(), "registerParallel", domainId);
    assert(withoutLoader == "system_register: no parallel context loader was supplied");

    sulfur_embed_request prepare;
    prepare.operation = SULFUR_EMBED_CALL;
    prepare.as.call.name = "prepare";
    prepare.as.call.arguments = &domainId;
    prepare.as.call.count = 1;
    sulfur_embed_value prepared;
    sulfur_status preparedStatus = sulfur_embed_execute(runtime.context(), &prepare, &prepared);
    assert(preparedStatus == SULFUR_STATUS_SUCCESS);
    long targetEntity;
    sulfur_status targetRead = sulfur_embed_value_to_i64(&prepared, &targetEntity);
    assert(targetRead == SULFUR_STATUS_SUCCESS);
    sulfur_embed_value_release(&prepared);

    string[] loadedSystems;
    runtime.setParallelContextLoader((sulfur_embed_context* systemContext, ScriptLanguage language,
        string systemIdentifier, ref sulfur_embed_diagnostic loadDiagnostic) {
        loadedSystems ~= systemIdentifier;
        assert(language == ScriptLanguage.javascript);
        import std.conv : to;
        return evaluateScript(systemContext, script ~ "target = " ~ to!string(targetEntity) ~ ";");
    });

    string markerType = "bluelava.test.scriptrt.marker";
    string accepted = callForText(runtime.context(), "registerParallel", domainId);
    assert(accepted == "accepted", accepted);
    assert(loadedSystems == ["script.parallel"]);

    SystemDescriptor registered;
    assert(domain.systems().lookup("script.parallel", registered));
    assert(registered.executionMode == SystemExecutionMode.parallel);
    assert(registered.writeComponents == [markerType]);
    assert(registered.readComponents.length == 0);

    SystemStatus executed = domain.systems().executePhase(SystemPhase.update, 11);
    assert(executed == SystemStatus.success, domain.systems().lastFailedSystem());
    Entity entity;
    assert(domain.entities().lookup(cast(ulong) targetEntity, entity));
    PropertyValue value;
    ComponentStatus readBack = domain.components().getProperty(cast(ulong) targetEntity, markerType, "value", value);
    assert(readBack == ComponentStatus.success);
    assert(value.signedValue == 11);

    sulfur_status destroyed = runtime.destroy();
    assert(destroyed == SULFUR_STATUS_SUCCESS);
    assert(domain.systems().count() == 0);
}

unittest
{
    // Section 11 & 20: Script persistence API (authorized scope discovery, explicit script data,
    // save/restore, lifecycle event notification, and unauthorized scope denial).
    import bluelava.core.persistence;
    import bluelava.core.scripting_persistence : persistenceScriptEvents, ScriptPersistenceApi;

    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ctx.persistence().setLocalAuthority(true);

    auto store = new MemoryPersistenceStorageProvider("script-saves");
    assert(ctx.persistence().registerStorageProvider("script-saves", store) == PersistenceStatus.success);

    PersistenceScopeDefinition allowedScope;
    allowedScope.identifier = "player-data";
    allowedScope.providerIdentifier = "script-saves";
    allowedScope.allowScriptRead = true;
    allowedScope.allowScriptWrite = true;
    allowedScope.allowScriptSave = true;
    allowedScope.allowScriptRestore = true;
    assert(ctx.persistence().registerScope(allowedScope) == PersistenceStatus.success);

    PersistenceScopeDefinition secretScope;
    secretScope.identifier = "server-secret";
    secretScope.providerIdentifier = "script-saves";
    secretScope.authority = PersistenceAuthority.authoritativeServer;
    secretScope.allowScriptRead = false;
    secretScope.allowScriptWrite = false;
    secretScope.allowScriptSave = false;
    secretScope.allowScriptRestore = false;
    assert(ctx.persistence().registerScope(secretScope) == PersistenceStatus.success);
    assert(ctx.persistence().setGameData("server-secret", "token", propString("classified")) == PersistenceStatus.success);

    ScriptingConfig cfg;
    cfg.languages[ScriptLanguage.javascript] = true;
    cfg.surfaces[ScriptApiSurface.persistence] = true;
    cfg.surfaces[ScriptApiSurface.event] = true;

    auto persistApi = new ScriptPersistenceApi(ctx, "quest-script");
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(ctx, cfg, ScriptLanguage.javascript, sulfur_embed_configuration.init,
        persistApi.functions(), runtime, diagnostic, persistenceScriptEvents()) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) runtime.destroy();

    enum string js = `
        var eventsSeen = 0;
        function onPersistEvent(ev) { eventsSeen += 1; }
        function runPersistenceTest() {
            if (bluelava.persistence_scope_count() !== 1) return "bad-scope-count";
            if (bluelava.persistence_scope_at(0) !== "player-data") return "bad-scope-name";
            bluelava.event_on("persistence_lifecycle", onPersistEvent);

            bluelava.persistence_set_integer("player-data", "coins", 75);
            bluelava.persistence_script_set_text("player-data", "questStage", "bridge-crossed");
            var seq = bluelava.persistence_checkpoint("player-data", "cp-1");
            if (seq < 1) return "bad-seq";

            // Mutate then restore!
            bluelava.persistence_set_integer("player-data", "coins", 0);
            bluelava.persistence_script_set_text("player-data", "questStage", "reset");
            bluelava.persistence_restore("player-data", "cp-1");

            if (bluelava.persistence_get_integer("player-data", "coins") !== 75) return "coins-not-restored";
            if (bluelava.persistence_script_get_text("player-data", "questStage") !== "bridge-crossed")
                return "script-state-not-restored";
            if (bluelava.persistence_save_count("player-data", "checkpoint") !== 1) return "bad-save-count";
            if (bluelava.persistence_save_at("player-data", "checkpoint", 0) !== "cp-1") return "bad-save-name";

            // Unauthorized scope MUST be rejected!
            var denied = false;
            try {
                bluelava.persistence_get_text("server-secret", "token");
            } catch (e) {
                denied = true;
            }
            if (!denied) return "secret-read-allowed";

            var saveDenied = false;
            try {
                bluelava.persistence_save("server-secret", "hack", "save");
            } catch (e) {
                saveDenied = true;
            }
            if (!saveDenied) return "secret-save-allowed";

            return eventsSeen > 0 ? "ok" : "no-events";
        }
    `;
    assert(evaluateScript(runtime.context(), js) == SULFUR_STATUS_SUCCESS);

    sulfur_embed_request callReq;
    callReq.operation = SULFUR_EMBED_CALL;
    callReq.as.call.name = "runPersistenceTest";
    sulfur_embed_value resVal;
    assert(sulfur_embed_execute(runtime.context(), &callReq, &resVal) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_embed_value_release(&resVal);
    assert(resVal.kind == SULFUR_EMBED_STRING);
    string outcome = resVal.as.string.data[0 .. resVal.as.string.size].idup;
    assert(outcome == "ok", outcome);
}

unittest
{
    // Authorized scripting session API (`scripting.api.session`), lifecycle events, and policy enforcement.
    import bluelava.core.scripting_persistence : persistenceScriptEvents, ScriptPersistenceApi;
    import bluelava.core.scripting_session : ScriptSessionApi, sessionScriptEvents;
    import bluelava.core.session;

    auto ctx = EngineContext.create();
    assert(ctx !is null);
    scope (exit) ctx.destroy();
    ctx.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ctx.persistence().setLocalAuthority(true);

    auto store = new MemoryPersistenceStorageProvider("script-session-saves");
    assert(ctx.persistence().registerStorageProvider("script-session-saves", store) ==
        PersistenceStatus.success);

    PersistenceScopeDefinition worldScope;
    worldScope.identifier = "world";
    worldScope.providerIdentifier = "script-session-saves";
    worldScope.authority = PersistenceAuthority.authoritativeServer;
    worldScope.allowScriptRead = true;
    worldScope.allowScriptWrite = true;
    worldScope.allowScriptSave = true;
    worldScope.allowScriptRestore = true;
    assert(ctx.persistence().registerScope(worldScope) == PersistenceStatus.success);

    PersistenceScopeDefinition lockedScope;
    lockedScope.identifier = "locked";
    lockedScope.providerIdentifier = "script-session-saves";
    lockedScope.authority = PersistenceAuthority.authoritativeServer;
    lockedScope.allowScriptRead = false;
    lockedScope.allowScriptSave = false;
    lockedScope.allowScriptRestore = false;
    assert(ctx.persistence().registerScope(lockedScope) == PersistenceStatus.success);

    SessionConfig sCfg;
    DomainConfig menuDom;
    menuDom.identifier = "menu";
    menuDom.name = "Menu";
    menuDom.description = "Menu domain";
    menuDom.stepMode = DomainStepMode.manual;
    DomainConfig worldDom;
    worldDom.identifier = "world";
    worldDom.name = "World";
    worldDom.description = "Gameplay world domain";
    worldDom.stepMode = DomainStepMode.manual;
    sCfg.domains = [menuDom, worldDom];
    sCfg.policy.menuDomains = ["menu"];
    sCfg.policy.gameplayDomains = ["world"];
    sCfg.policy.sessionPersistenceScopes = ["world"];
    sCfg.policy.defaultSaveScope = "world";
    sCfg.policy.startInMainMenu = true;
    string cfgErr;
    assert(ctx.session().configure(sCfg, cfgErr) == SessionStatus.success, cfgErr);
    assert(ctx.session().enterMainMenu().ok());

    ScriptingConfig cfg;
    cfg.languages[ScriptLanguage.javascript] = true;
    cfg.surfaces[ScriptApiSurface.session] = true;
    cfg.surfaces[ScriptApiSurface.persistence] = true;
    cfg.surfaces[ScriptApiSurface.event] = true;

    auto sessionApi = new ScriptSessionApi(ctx);
    auto persistApi = new ScriptPersistenceApi(ctx, "menu-controller");
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(ctx, cfg, ScriptLanguage.javascript, sulfur_embed_configuration.init,
        sessionApi.functions() ~ persistApi.functions(), runtime, diagnostic,
        sessionScriptEvents() ~ persistenceScriptEvents()) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) runtime.destroy();

    enum string js = `
        var sessionEvents = 0;
        function onSessionEvent(ev) { sessionEvents += 1; }
        function runSessionTest() {
            bluelava.event_on("session_lifecycle", onSessionEvent);
            if (bluelava.session_state() !== "mainMenu") return "not-in-menu";
            if (bluelava.session_has_authority() !== 1) return "no-authority";

            bluelava.session_enable_domain("world", 0);
            var refused = false;
            try { bluelava.session_start_new_game(); } catch (e) { refused = true; }
            if (!refused || bluelava.session_state() !== "mainMenu") return "disabled-domain-started";
            bluelava.session_enable_domain("world", 1);
            var unknown = false;
            try { bluelava.session_enable_domain("menu", 0); } catch (e) { unknown = true; }
            if (!unknown) return "menu-domain-disabled";

            bluelava.session_start_new_game();
            if (bluelava.session_state() !== "active") return "not-active";
            if (bluelava.session_generation() !== 1) return "bad-gen-1";

            bluelava.persistence_set_integer("world", "score", 321);
            bluelava.session_save_game("world", "js-slot-1", "JS Save");
            if (bluelava.session_active_save() !== "js-slot-1") return "bad-active-save";
            if (bluelava.session_save_count("world", "") !== 1) return "bad-save-count";
            if (bluelava.session_save_at("world", "", 0) !== "js-slot-1") return "bad-save-at";

            bluelava.session_pause();
            if (bluelava.session_state() !== "paused") return "not-paused";
            bluelava.session_resume();
            if (bluelava.session_state() !== "active") return "not-resumed";

            bluelava.session_return_to_menu(0);
            if (bluelava.session_state() !== "mainMenu") return "not-returned-menu";

            bluelava.session_continue_game("world");
            if (bluelava.session_state() !== "active") return "not-continued";
            if (bluelava.session_generation() !== 2) return "bad-gen-2";
            if (bluelava.persistence_get_integer("world", "score") !== 321) return "score-not-restored";

            // Unauthorized scope save must fail policy check.
            var denied = false;
            try {
                bluelava.session_save_game("locked", "bad", "Nope");
            } catch (e) {
                denied = true;
            }
            if (!denied) return "locked-scope-allowed";

            bluelava.session_exit(0);
            if (bluelava.session_state() !== "exiting") return "not-exiting";
            return sessionEvents >= 6 ? "ok" : "too-few-events:" + sessionEvents;
        }
    `;
    assert(evaluateScript(runtime.context(), js) == SULFUR_STATUS_SUCCESS);

    sulfur_embed_request callReq;
    callReq.operation = SULFUR_EMBED_CALL;
    callReq.as.call.name = "runSessionTest";
    sulfur_embed_value resVal;
    assert(sulfur_embed_execute(runtime.context(), &callReq, &resVal) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_embed_value_release(&resVal);
    assert(resVal.kind == SULFUR_EMBED_STRING);
    string outcome = resVal.as.string.data[0 .. resVal.as.string.size].idup;
    assert(outcome == "ok", outcome);
    assert(ctx.session().exitRequested());
    assert(ctx.session().lastExitResult().ok());
}

// Script contexts serialize values within the game's scripting budget; a caller may supply other
// limits explicitly.
unittest
{
    import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope, ManifestStatus;
    import bluelava.core.persistence_model : propUint;

    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    ConfigurationLayer layer;
    layer.scopeLevel = ConfigurationScope.gameDeveloper;
    layer.sourceIdentifier = "game";
    layer.entries = [ConfigurationEntry("serialization.scripting.maxNodes", propUint(65_536)),
        ConfigurationEntry("serialization.scripting.maxDepth", propUint(48))];
    assert(context.configuration().applyLayer(layer) == ManifestStatus.success);

    ScriptingConfig config;
    config.languages[ScriptLanguage.webassembly] = true;
    config.surfaces[ScriptApiSurface.core] = true;
    ScriptRuntime runtime;
    sulfur_embed_diagnostic diagnostic;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly, sulfur_embed_configuration.init, null,
        runtime, diagnostic) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    sulfur_embed_value_limits limits = runtime.serializationLimits();
    runtime.destroy();
    assert(limits.max_nodes == 65_536 && limits.max_depth == 48);
    assert(limits.max_encoded_bytes == SULFUR_EMBED_PORTABLE_MAX_BYTES);

    sulfur_embed_value_limits explicit = limits;
    explicit.max_nodes = 100;
    sulfur_embed_configuration embed;
    embed.value_limits = &explicit;
    assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly, embed, null,
        runtime, diagnostic) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    scope (exit) runtime.destroy();
    assert(runtime.serializationLimits().max_nodes == 100);
}

// Exports count(n: i64) -> i64, which loops n times.
private static immutable ubyte[] countModule = [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x06, 0x01, 0x60,
    0x01, 0x7e, 0x01, 0x7e, 0x03, 0x02, 0x01, 0x00, 0x07, 0x09, 0x01, 0x05,
    0x63, 0x6f, 0x75, 0x6e, 0x74, 0x00, 0x00, 0x0a, 0x17, 0x01, 0x15, 0x01,
    0x01, 0x7e, 0x03, 0x40, 0x20, 0x01, 0x42, 0x01, 0x7c, 0x22, 0x01, 0x20,
    0x00, 0x54, 0x0d, 0x00, 0x0b, 0x20, 0x01, 0x0b,
];

private alias WebAssemblyExecutor = sulfur_status delegate(ref sulfur_embed_request request,
    sulfur_embed_value* result, ref sulfur_embed_diagnostic diagnostic);

private void loadCount(scope WebAssemblyExecutor execute)
{
    sulfur_embed_diagnostic diagnostic;
    sulfur_embed_request request;
    request.operation = SULFUR_EMBED_LOAD_ARTIFACT;
    request.as.artifact.data = countModule.ptr;
    request.as.artifact.size = countModule.length;
    assert(execute(request, null, diagnostic) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
}

/// Whether `count(iterations)` completes; the only accepted failure is Sulfur's instruction limit.
private bool countCompletes(scope WebAssemblyExecutor execute, long iterations)
{
    import std.algorithm.searching : canFind;

    sulfur_embed_value argument;
    argument.kind = SULFUR_EMBED_I64;
    argument.as.i64 = iterations;
    sulfur_embed_request request;
    request.operation = SULFUR_EMBED_CALL;
    request.as.call.name = "count";
    request.as.call.arguments = &argument;
    request.as.call.count = 1;
    sulfur_embed_value result;
    scope (exit) sulfur_embed_value_release(&result);
    sulfur_embed_diagnostic diagnostic;
    if (execute(request, &result, diagnostic) == SULFUR_STATUS_SUCCESS)
    {
        assert(result.as.i64 == iterations);
        return true;
    }
    assert(diagnosticMessage(diagnostic).canFind("instruction limit"), diagnosticMessage(diagnostic));
    return false;
}

private void setInstructionLimit(EngineContext context, ulong limit)
{
    import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope, ManifestStatus;
    import bluelava.core.persistence_model : propUint;

    auto layer = ConfigurationLayer(ConfigurationScope.gameDeveloper, "game",
        [ConfigurationEntry(scriptingWebAssemblyInstructionLimitSetting, propUint(limit))]);
    assert(context.configuration().applyLayer(layer) == ManifestStatus.success);
}

// Sulfur's default WebAssembly instruction limit applies until the game sets one. An override
// lowers or raises it in trusted and restricted contexts, and each call gets the whole budget.
unittest
{
    import std.string : toStringz;

    sulfur_embed_context* reference;
    sulfur_embed_diagnostic diagnostic;
    sulfur_embed_configuration defaults;
    assert(sulfur_embed_context_open("webassembly".toStringz, &defaults, &reference, &diagnostic) ==
        SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
    scope (exit) sulfur_embed_context_destroy(reference);
    WebAssemblyExecutor sulfur = (ref request, result, ref failure) {
        sulfur_status status = sulfur_embed_execute(reference, &request, result);
        if (status != SULFUR_STATUS_SUCCESS)
            failure = *sulfur_embed_last_diagnostic(reference);
        return status;
    };
    loadCount(sulfur);
    long beyondDefault = 1_000;
    while (countCompletes(sulfur, beyondDefault))
        beyondDefault *= 2;
    immutable long withinDefault = beyondDefault / 2;

    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    foreach (mode; [ScriptExecutionModeSelection.trusted, ScriptExecutionModeSelection.restricted])
    {
        ScriptingConfig config;
        config.languages[ScriptLanguage.webassembly] = true;
        config.mode = mode;
        void check(bool runsWithin, bool runsBeyond)
        {
            ScriptRuntime runtime;
            assert(ScriptRuntime.create(context, config, ScriptLanguage.webassembly, sulfur_embed_configuration.init,
                null, runtime, diagnostic) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
            scope (exit) runtime.destroy();
            loadCount(&runtime.execute);
            foreach (repeat; 0 .. 3)
            {
                assert(countCompletes(&runtime.execute, withinDefault) == runsWithin);
                assert(countCompletes(&runtime.execute, beyondDefault) == runsBeyond);
            }
            assert(countCompletes(&runtime.execute, 10));
        }

        check(true, false);
        setInstructionLimit(context, 1_000);
        check(false, false);
        setInstructionLimit(context, int.max);
        check(true, true);
        context.configuration().clearScope(ConfigurationScope.gameDeveloper);
        check(true, false);
    }
}

// The range Blue Lava accepts is the range of the acquired Sulfur SDK.
unittest
{
    import std.string : toStringz;

    foreach (limit, accepted; [cast(uint) int.max: true, cast(uint) int.max + 1: false])
    {
        sulfur_embed_webassembly_configuration webAssembly;
        webAssembly.instruction_limit = limit;
        sulfur_embed_configuration config;
        config.adapter_config = &webAssembly;
        sulfur_embed_context* context;
        sulfur_embed_diagnostic diagnostic;
        sulfur_status status = sulfur_embed_context_open("webassembly".toStringz, &config, &context, &diagnostic);
        assert((status == SULFUR_STATUS_SUCCESS) == accepted);
        if (accepted)
            sulfur_embed_context_destroy(context);
    }
}

version (Posix)
{
    // Sulfur's WebAssembly worker always runs with Sulfur's default, so an override is refused
    // there instead of being ignored. Other languages' workers are unaffected.
    unittest
    {
        import std.algorithm.searching : canFind;

        EngineContext context = EngineContext.create(EngineConfig.init);
        scope (exit) context.destroy();
        ScriptingConfig config;
        config.mode = ScriptExecutionModeSelection.sandboxed;
        sulfur_embed_diagnostic diagnostic;

        sulfur_status open(string language, out ScriptRuntime runtime)
        {
            string worker = scriptWorkerPath(language);
            assert(worker.length != 0);
            return ScriptRuntime.create(context, config, language, sulfur_embed_configuration.init, null,
                runtime, diagnostic, null, worker);
        }

        ScriptRuntime runtime;
        assert(open("webassembly", runtime) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        loadCount(&runtime.execute);
        assert(countCompletes(&runtime.execute, 1_000));
        assert(!countCompletes(&runtime.execute, long.max));
        assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);

        setInstructionLimit(context, 5_000);
        assert(open("webassembly", runtime) == SULFUR_STATUS_UNSUPPORTED);
        assert(runtime is null);
        assert(diagnostic.kind == SULFUR_EMBED_ERROR_POLICY);
        assert(diagnosticMessage(diagnostic).canFind(scriptingWebAssemblyInstructionLimitSetting),
            diagnosticMessage(diagnostic));

        assert(open("javascript", runtime) == SULFUR_STATUS_SUCCESS, diagnosticMessage(diagnostic));
        assert(runtime.destroy() == SULFUR_STATUS_SUCCESS);
    }
}

version (linux)
{
    // A Java 25 on PATH is found through its links when JAVA_HOME is not set. JAVA_HOME still wins,
    // and another Java version is passed over.
    unittest
    {
        import std.file : mkdirRecurse, rmdirRecurse, symlink, tempDir, write;
        import std.path : buildPath;
        import std.process : environment;
        import std.uuid : randomUUID;

        string root = buildPath(tempDir(), "bluelava-java-path-" ~ randomUUID().toString());
        scope (exit) rmdirRecurse(root);
        foreach (release; ["21", "25", "home"])
        {
            string home = buildPath(root, release);
            mkdirRecurse(buildPath(home, "bin"));
            mkdirRecurse(buildPath(home, "lib", "server"));
            write(buildPath(home, "bin", "java"), "");
            write(buildPath(home, "lib", "server", "libjvm.so"), "");
            write(buildPath(home, "release"), "JAVA_VERSION=\"" ~ (release == "home" ? "25" : release) ~ ".0.1\"\n");
        }
        string links = buildPath(root, "links");
        mkdirRecurse(links);
        symlink(buildPath(root, "25", "bin", "java"), buildPath(links, "java"));

        string[string] saved;
        foreach (name; ["PATH", "JAVA_HOME", "SULFUR_EMBED_WORKER_LIBRARY_DIRECTORY"])
        {
            saved[name] = environment.get(name, null);
            environment.remove(name);
        }
        scope (exit)
        {
            foreach (name, value; saved)
            {
                environment[name] = value;
            }
        }
        string worker = buildPath(root, "libexec", "sulfur-embed-java-worker");
        assert(scriptRuntimeLibraryDirectory("java", worker) is null);

        environment["PATH"] = buildPath(root, "21", "bin");
        assert(scriptRuntimeLibraryDirectory("java", worker) is null);

        environment["PATH"] = buildPath(root, "21", "bin") ~ ":" ~ links;
        assert(scriptRuntimeLibraryDirectory("java", worker) == buildPath(root, "25", "lib", "server"));

        environment["JAVA_HOME"] = buildPath(root, "home");
        assert(scriptRuntimeLibraryDirectory("java", worker) == buildPath(root, "home", "lib", "server"));
    }
}
