// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.builder.main;

import bluelava.builder.build_command : CliSearch, findCliExecutable;
import bluelava.builder.build_process : BuildProcess;
import bluelava.builder.builder : BuilderController, builderInterface, builderWindowTitle;
import bluelava.builder.options : BuilderOptions, builderUsage, parseBuilderOptions;
import bluelava.builder.projects : ProjectCatalog, defaultBuilderSettingsPath, findBlueLavaRoot;
import bluelava.core.builtin_resource : BuiltinResourceProvider, BuiltinResourceRoot,
    BuiltinResourceRootStatus, BuiltinResourceSearch, builtinBrandingIcon, builtinResourceProvider,
    findBuiltinResourceRoot;
import bluelava.core.context;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, ModuleDescriptor,
    ModuleExecutionEnvironment, ModuleRegistrationStatus;
import bluelava.core.module_registry : ModuleActivationFailure;
import bluelava.modules.input.api : InputCapability, inputCapability;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.api : UiCapability, UiControlHandle, UiFailure, UiStatus, uiCapability;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleDescriptor;
import bluelava.modules.window.api : WindowRequest, windowCapability;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleDescriptor;
import std.conv : to;
import std.algorithm.searching : canFind;
import std.file : exists, getcwd, isDir, isFile, thisExePath;
import std.path : dirName;
import std.process : environment;
import std.stdio : stderr, writeln;

private enum applicationName = "bluelava-builder";

private string designerVersion()
{
    return BlueLavaEngineVersion.major.to!string ~ "." ~ BlueLavaEngineVersion.minor.to!string ~ "." ~
        BlueLavaEngineVersion.patch.to!string;
}

int main(string[] arguments)
{
    BuilderOptions options;
    string error;
    if (!parseBuilderOptions(arguments[1 .. $], options, error))
    {
        stderr.writeln(applicationName, ": ", error);
        stderr.writeln(builderUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(builderUsage);
        return 0;
    }
    return runBuilder(options);
}

private int fail(string message)
{
    stderr.writeln(applicationName, ": ", message);
    return 1;
}

private int runBuilder(const BuilderOptions options)
{
    string executablePath;
    try
    {
        executablePath = thisExePath();
    }
    catch (Exception)
    {
    }
    CliSearch search;
    search.explicitPath = options.cliExecutable;
    search.executablePath = executablePath;
    string runfilesDirectory = environment.get("RUNFILES_DIR", null);
    if (runfilesDirectory.length != 0)
    {
        search.runfilesRoots ~= runfilesDirectory;
    }
    if (executablePath.length != 0 && exists(executablePath ~ ".runfiles") && isDir(executablePath ~ ".runfiles"))
    {
        search.runfilesRoots ~= executablePath ~ ".runfiles";
    }
    string runfilesManifest = environment.get("RUNFILES_MANIFEST_FILE", null);
    if (runfilesManifest.length != 0 && exists(runfilesManifest) && isFile(runfilesManifest))
    {
        search.runfilesManifests ~= runfilesManifest;
    }
    if (executablePath.length != 0)
    {
        foreach (candidate; [executablePath ~ ".runfiles_manifest", executablePath ~ ".runfiles\\MANIFEST",
            executablePath ~ ".runfiles/MANIFEST"])
        {
            if (exists(candidate) && isFile(candidate) && !search.runfilesManifests.canFind(candidate))
            {
                search.runfilesManifests ~= candidate;
            }
        }
    }
    string cliExecutable;
    string error;
    if (!findCliExecutable(search, cliExecutable, error))
    {
        return fail(error);
    }

    EngineConfig config;
    config.mode = EngineExecutionMode.fixedRate;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.tickIntervalNanoseconds = 16_666_667;
    auto context = EngineContext.create(config);
    if (context is null)
    {
        return fail("unable to create the engine context.");
    }
    scope (exit) context.destroy();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.designer);

    WindowRequest window;
    window.title = builderWindowTitle;
    window.width = options.width;
    window.height = options.height;
    window.developmentDiagnostics = true;
    if (registerBuiltinResources(context, options.resourceRoot, error))
    {
        window.iconResource = builtinBrandingIcon;
    }
    else if (error.length != 0)
    {
        return fail(error);
    }

    foreach (ModuleDescriptor descriptor; [
        sulfurWindowModuleDescriptor(context, window),
        sulfurInputModuleDescriptor(context),
        sulfurUiModuleDescriptor(context),
    ])
    {
        ModuleRegistrationStatus registration = context.modules().registerDescriptor(descriptor);
        if (registration != ModuleRegistrationStatus.success)
        {
            return fail("unable to register '" ~ descriptor.identifier ~ "': " ~ registration.to!string ~ ".");
        }
    }
    ModuleActivationFailure activation;
    if (context.modules().activateCapabilities([windowCapability, inputCapability, uiCapability],
        activation) != ModuleActivationStatus.success)
    {
        return fail("unable to open the Designer window: " ~ activation.describe() ~ ".");
    }

    auto ui = cast(UiCapability) context.modules().capabilityProvider(uiCapability);
    if (ui is null)
    {
        return fail("the UI capability is unavailable.");
    }
    UiControlHandle root;
    UiFailure uiFailure;
    if (ui.createControl(UiControlHandle.init, builderInterface(designerVersion()), root, uiFailure) !=
        UiStatus.success)
    {
        return fail("unable to build the Designer interface: " ~ uiFailure.describe() ~ ".");
    }

    string[] sdkStarts;
    try
    {
        sdkStarts ~= getcwd();
    }
    catch (Exception)
    {
    }
    if (executablePath.length != 0)
    {
        sdkStarts ~= dirName(executablePath);
    }
    auto projects = new ProjectCatalog(defaultBuilderSettingsPath(), findBlueLavaRoot(sdkStarts));

    BuilderController controller;
    auto process = new BuildProcess(context.eventLoop(),
        (const(char)[] text) { controller.appendOutput(text); },
        (int status) { controller.buildFinished(status); });
    scope (exit) process.cancel();
    controller = new BuilderController(ui, process, cliExecutable, projects);
    controller.watchDirectories(context.eventLoop());
    scope (exit) controller.stopDirectoryWatch();
    controller.attachBrowserKeys(cast(InputCapability) context.modules().capabilityProvider(inputCapability));
    scope (exit) controller.detachBrowserKeys();
    ui.addEventListener(controller);
    scope (exit) ui.removeEventListener(controller);
    controller.startup(options.projectPath);

    ulong remaining = options.frames;
    sulfur_runtime_hook frameLimit;
    if (options.frames != 0 && context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &stopAfterTicks,
        &remaining, &frameLimit) != SULFUR_STATUS_SUCCESS)
    {
        return fail("unable to install the frame limit.");
    }
    scope (exit)
    {
        if (options.frames != 0)
        {
            cast(void) context.removeRuntimeHook(frameLimit);
        }
    }
    sulfur_status status = context.run();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return fail("runtime stopped with " ~ sulfur_status_string(status).to!string ~ ".");
    }
    return 0;
}

/// Registers Blue Lava's built-in resources for the window icon. Returns false with no error when
/// none are found, so the window opens without an icon.
private bool registerBuiltinResources(EngineContext context, string explicitRoot, out string error)
{
    BuiltinResourceSearch search = BuiltinResourceSearch.fromProcess(explicitRoot);
    BuiltinResourceRoot root;
    final switch (findBuiltinResourceRoot(search, root))
    {
        case BuiltinResourceRootStatus.found:
            break;
        case BuiltinResourceRootStatus.notFound:
            stderr.writeln(applicationName, ": warning: no built-in resources were found; ",
                "the window has no icon.");
            return false;
        case BuiltinResourceRootStatus.invalidExplicitRoot:
            error = "the resource directory '" ~ explicitRoot ~ "' does not exist.";
            return false;
        case BuiltinResourceRootStatus.invalidEnvironmentRoot:
            error = "BLUELAVA_RESOURCES names '" ~ search.environmentRoot ~ "', which is not a directory.";
            return false;
    }
    if (!context.resources().add(builtinResourceProvider, new BuiltinResourceProvider(root)))
    {
        error = "a '" ~ builtinResourceProvider ~ "' resource provider is already registered.";
        return false;
    }
    return true;
}

private extern (C) sulfur_status stopAfterTicks(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    auto remaining = cast(ulong*) user;
    if (*remaining > 0 && --*remaining == 0)
    {
        return sulfur_runtime_request_stop(runtime);
    }
    return SULFUR_STATUS_SUCCESS;
}
