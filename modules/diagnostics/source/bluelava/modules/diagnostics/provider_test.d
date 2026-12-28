// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.diagnostics.provider_test;

import bluelava.core.context : EngineContext;
import bluelava.core.module_registry : ModuleActivationStatus;
import bluelava.modules.diagnostics.api;
import bluelava.modules.diagnostics.provider;
import std.json : parseJSON;

unittest
{
    auto context = EngineContext.create();
    assert(context !is null);
    scope (exit) context.destroy();
    assert(context.modules().registerDescriptor(diagnosticsModuleDescriptor(context)) ==
        typeof(context.modules().registerDescriptor(diagnosticsModuleDescriptor(context))).success);
    assert(context.modules().activateCapabilities([diagnosticsCapability]) ==
        ModuleActivationStatus.success);
    auto diagnostics = cast(DiagnosticsCapability) context.modules().capabilityProvider(
        diagnosticsCapability);
    assert(diagnostics !is null);
    auto info = parseJSON(diagnostics.systemInfo());
    assert(info["host"]["os"].str.length != 0);
    assert(info["cpu"]["logicalThreads"].integer > 0);
    assert(info["memory"]["totalBytes"].integer > 0);
}

unittest
{
    auto info = parseJSON(collectSystemInfoJson());
    assert(info["host"]["arch"].str.length != 0);
    assert("vulkanDevices" in info);
}
