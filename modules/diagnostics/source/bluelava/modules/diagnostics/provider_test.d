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

version (linux) unittest
{
    import std.conv : octal;
    import std.file : exists, mkdir, readText, remove, rmdirRecurse, setAttributes, tempDir, write;
    import std.path : buildPath;
    import std.process : environment;
    import std.uuid : randomUUID;

    string root = buildPath(tempDir(), "bluelava-dialog-" ~ randomUUID().toString());
    mkdir(root);
    scope (exit) rmdirRecurse(root);
    auto oldPath = environment.get("PATH");
    auto oldHome = environment.get("HOME");
    scope (exit)
    {
        environment["PATH"] = oldPath;
        environment["HOME"] = oldHome;
    }
    environment["PATH"] = root;
    environment["HOME"] = root;

    string zenity = buildPath(root, "zenity");
    string kdialog = buildPath(root, "kdialog");
    foreach (dialog; [zenity, kdialog])
    {
        write(dialog, `#!/bin/sh
echo "$HOME/Warning: dialog diagnostic" >&2
echo "$0 report.json"
`);
        setAttributes(dialog, octal!700);
    }

    auto diagnostics = new DiagnosticsModule(null);
    string saved = diagnostics.exportReportAs("profile.json", "first");
    assert(saved == zenity ~ " report.json");
    assert(readText(saved) == "first");
    assert(!exists(buildPath(root, "Warning: dialog diagnostic\n")));

    write(zenity, "#!/bin/sh\nexit 1\n");
    string cancelled = diagnostics.exportReportAs("profile.json", "cancelled");
    assert(cancelled.length == 0);
    assert(!exists(kdialog ~ " report.json"));

    write(zenity, "#!/bin/sh\necho \"$HOME/warning\" >&2\n");
    saved = diagnostics.exportReportAs("profile.json", "fallback");
    assert(saved == kdialog ~ " report.json");
    assert(!exists(buildPath(root, "warning")));

    remove(zenity);
    saved = diagnostics.exportReportAs("profile.json", "second");
    assert(saved == kdialog ~ " report.json");
    assert(readText(saved) == "second");
}
