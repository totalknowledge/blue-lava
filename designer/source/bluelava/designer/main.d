// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.main;

import bluelava.designer.build_command : CliSearch, findCliExecutable;
import bluelava.designer.build_process : BuildProcess, openFolder;
import bluelava.designer.designer : DesignerController, designerInterface, designerWindowTitle;
import bluelava.designer.options : DesignerOptions, designerUsage, parseDesignerOptions;
import bluelava.designer.projects : ProjectCatalog, adoptBuilderSettings, defaultDesignerSettingsPath, findBlueLavaRoot;
import bluelava.core.builtin_resource : BuiltinResourceProvider, BuiltinResourceRoot,
    BuiltinResourceRootStatus, BuiltinResourceSearch, builtinBrandingIcon, builtinResourceProvider,
    findBuiltinResourceRoot;
import bluelava.core.context;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, ModuleDescriptor,
    ModuleExecutionEnvironment, ModuleRegistrationStatus;
import bluelava.core.module_registry : ModuleActivationFailure;
import bluelava.core.standard_streams : connectStandardStreams;
import bluelava.designer.flow_canvas : SulfurFlowCanvas;
import bluelava.designer.interface_canvas : SulfurInterfaceCanvas;
import bluelava.designer.viewport : ButtonSkinPreviewProvider, ProjectSourceProvider, SulfurDomainViewport;
import bluelava.modules.audio.api : AudioCapability, audioCapability;
import bluelava.modules.audio.sulfur_provider : sulfurAudioModuleDescriptor;
import bluelava.modules.graphics.api : graphicsCapability;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleDescriptor;
import bluelava.modules.input.api : InputActionDefinition, InputActionPhase, InputActionState,
    InputBindingDefinition, InputCapability, InputContextDefinition, InputControlKind, InputDeviceClassification,
    InputDeviceEvent, InputFailure, InputListener, InputStatus, inputCapability;
import bluelava.modules.scene.api : sceneCapability;
import bluelava.modules.scene.presentation_api : scenePresentationCapability;
import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.api : UiCapability, UiControlHandle, UiFailure, UiStatus, uiCapability;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleDescriptor;
import bluelava.modules.window.api : WindowCapability, WindowRequest, windowCapability;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleDescriptor;
import bluelava.sulfur.native;
import std.conv : to;
import std.algorithm.searching : canFind;
import std.file : exists, getcwd, isDir, isFile, thisExePath;
import std.path : dirName;
import std.process : environment;
import std.stdio : stderr, writeln;

private enum applicationName = "bluelava-designer";

private string designerVersion()
{
    return BlueLavaEngineVersion.major.to!string ~ "." ~ BlueLavaEngineVersion.minor.to!string ~ "." ~
        BlueLavaEngineVersion.patch.to!string;
}

int main(string[] arguments)
{
    connectStandardStreams();
    DesignerOptions options;
    string error;
    if (!parseDesignerOptions(arguments[1 .. $], options, error))
    {
        stderr.writeln(applicationName, ": ", error);
        stderr.writeln(designerUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(designerUsage);
        return 0;
    }
    return runDesigner(options);
}

private int fail(string message)
{
    stderr.writeln(applicationName, ": ", message);
    return 1;
}

private int runDesigner(const DesignerOptions options)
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
    string settingsPath = defaultDesignerSettingsPath();
    adoptBuilderSettings(settingsPath);
    auto projects = new ProjectCatalog(settingsPath, findBlueLavaRoot(sdkStarts));

    version (linux)
    {
        // In Bazel, the optional backend lives in runfiles, separate from libsulfur-audio's $ORIGIN.
        // Packaged builds keep the two libraries together and Sulfur loads it on demand.
        import core.sys.posix.dlfcn : dlopen, dlclose, RTLD_NOW, RTLD_LOCAL;
        import std.path : buildPath;
        import std.string : toStringz;

        void* backend;
        foreach (root; search.runfilesRoots)
        {
            string path = buildPath(root, "+sulfur_release_repository+sulfur_sdk", "lib",
                "libsulfur-audio-pipewire.so.0");
            if (exists(path) && isFile(path) && (backend = dlopen(path.toStringz, RTLD_NOW | RTLD_LOCAL)) !is null)
                break;
        }
        scope (exit) if (backend !is null) dlclose(backend);
    }

    EngineConfig config;
    config.mode = EngineExecutionMode.fixedRate;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.tickIntervalNanoseconds = 16_666_667;
    config.render_on_demand = true;
    auto context = EngineContext.create(config);
    if (context is null)
    {
        return fail("unable to create the engine context.");
    }
    scope (exit) context.destroy();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.designer);

    WindowRequest window;
    window.title = designerWindowTitle;
    window.applicationId = "com.totalknowledge.BlueLava.Designer";
    window.width = options.width;
    window.height = options.height;
    WindowGeometry geometry;
    geometry.width = options.width;
    geometry.height = options.height;
    if (!options.sizeGiven)
    {
        uint savedWidth;
        uint savedHeight;
        bool savedMaximized;
        if (projects.windowGeometry(savedWidth, savedHeight, savedMaximized))
        {
            window.width = savedWidth;
            window.height = savedHeight;
            window.maximized = savedMaximized;
            geometry = WindowGeometry(savedWidth, savedHeight, savedMaximized);
        }
    }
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
        sulfurGraphicsModuleDescriptor(context),
        sulfurSceneModuleDescriptor(context),
        sulfurAudioModuleDescriptor(context),
        sulfurScenePresentationModuleDescriptor(context),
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

    if (context.modules().activateCapabilities([audioCapability], activation) != ModuleActivationStatus.success)
        stderr.writeln(applicationName, ": audio preview unavailable: ", activation.describe());

    // Save the window's size soon after it changes, not only on a clean close, so a resize survives
    // the Designer being stopped from a terminal. A drag reports many sizes; the save waits for a
    // quiet half second.
    // The window provider reports its size as effective configuration values, which do not reach
    // change listeners, so the saver reads the window each tick.
    GeometrySaver saver = new GeometrySaver(projects, geometry,
        cast(WindowCapability) context.modules().capabilityProvider(windowCapability));
    sulfur_runtime_hook geometryHook;
    bool geometryHooked = context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &GeometrySaver.onTick,
        cast(void*) saver, &geometryHook) == SULFUR_STATUS_SUCCESS;
    scope (exit)
    {
        if (geometryHooked)
        {
            cast(void) context.removeRuntimeHook(geometryHook);
        }
    }
    auto fullscreenKey = new FullscreenKey(context);
    fullscreenKey.attach(cast(InputCapability) context.modules().capabilityProvider(inputCapability));
    scope (exit) fullscreenKey.detach();

    auto ui = cast(UiCapability) context.modules().capabilityProvider(uiCapability);
    if (ui is null)
    {
        return fail("the UI capability is unavailable.");
    }
    UiControlHandle root;
    UiFailure uiFailure;
    if (ui.createControl(UiControlHandle.init,
            designerInterface(designerVersion(), projects.allSplitterSizes()), root, uiFailure) !=
        UiStatus.success)
    {
        return fail("unable to build the Designer interface: " ~ uiFailure.describe() ~ ".");
    }

    DesignerController controller;
    auto process = new BuildProcess(context.eventLoop(),
        (const(char)[] text) { controller.appendOutput(text); },
        (int status) { controller.buildFinished(status); });
    scope (exit) process.cancel();
    controller = new DesignerController(ui, process, cliExecutable, projects, context.types());
    controller.attachFolderOpener((string path, out string openError) => openFolder(path, openError));
    ProjectSourceProvider source;
    SulfurDomainViewport viewport = startViewport(context, ui, source);
    scope (exit)
    {
        if (viewport !is null)
        {
            viewport.close();
        }
    }
    controller.attachViewport(viewport);
    controller.attachAudio(cast(AudioCapability) context.modules().capabilityProvider(audioCapability));
    auto skinPreview = new ButtonSkinPreviewProvider();
    if (!context.resources().add("preview", skinPreview))
    {
        stderr.writeln(applicationName, ": warning: a 'preview' resource provider is already registered.");
    }
    controller.attachSkinPreview(skinPreview);
    auto canvas = new SulfurInterfaceCanvas(context, ui, source);
    scope (exit) canvas.close();
    if (canvas.available())
    {
        controller.attachCanvas(canvas);
    }
    else
    {
        stderr.writeln(applicationName, ": warning: the UI Designer has no live canvas.");
    }
    auto flowCanvas = new SulfurFlowCanvas(context, ui);
    scope (exit) flowCanvas.close();
    if (flowCanvas.available())
    {
        controller.attachFlowCanvas(flowCanvas);
    }
    scope (exit) controller.flow().stop();
    controller.attachEditKeys(cast(InputCapability) context.modules().capabilityProvider(inputCapability));
    scope (exit) controller.detachEditKeys();
    sulfur_runtime_hook inputHook;
    bool inputHooked = context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &pollDesignerInput,
        cast(void*) controller, &inputHook) == SULFUR_STATUS_SUCCESS;
    scope (exit)
    {
        if (inputHooked)
        {
            cast(void) context.removeRuntimeHook(inputHook);
        }
    }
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
    saver.save();
    if (projects.settingsWarning().length != 0)
    {
        stderr.writeln(applicationName, ": warning: ", projects.settingsWarning());
    }
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return fail("runtime stopped with " ~ sulfur_status_string(status).to!string ~ ".");
    }
    return 0;
}

/// Writes the window geometry to Designer preferences once it has stopped changing.
private final class GeometrySaver
{
    WindowGeometry geometry;
    private ProjectCatalog projects;
    private WindowGeometry saved;
    private WindowGeometry pending;
    private ulong quietTicks;

    private WindowCapability window;

    this(ProjectCatalog projects, WindowGeometry geometry, WindowCapability window)
    {
        this.projects = projects;
        this.window = window;
        this.geometry = geometry;
        saved = geometry;
        pending = geometry;
    }

    /// Takes the window's current state. A maximized or fullscreen size is not the restored size,
    /// so only the maximized flag follows it; fullscreen changes nothing.
    void follow()
    {
        uint width;
        uint height;
        bool fullscreen;
        bool maximized;
        double scale;
        if (window is null || !window.windowInfo(width, height, fullscreen, maximized, scale) || fullscreen)
        {
            return;
        }
        followWindow(geometry, width, height, maximized);
    }

    void save()
    {
        projects.setWindowGeometry(geometry.width, geometry.height, geometry.maximized);
        saved = geometry;
        pending = geometry;
    }

    private static extern(C) sulfur_status onTick(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* frame, void* user)
    {
        try
        {
            auto self = cast(GeometrySaver) user;
            self.follow();
            if (self.geometry == self.saved)
            {
                return SULFUR_STATUS_SUCCESS;
            }
            if (self.geometry != self.pending)
            {
                self.pending = self.geometry;
                self.quietTicks = 0;
                return SULFUR_STATUS_SUCCESS;
            }
            // About half a second at 60 Hz.
            if (++self.quietTicks >= 30)
            {
                self.save();
            }
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }
}

/// F11 toggles the Designer window between fullscreen and its previous state.
private final class FullscreenKey : InputListener
{
    private enum contextIdentifier = "designer.window";
    private enum actionIdentifier = "designer.window.fullscreen";
    private EngineContext context;
    private InputCapability input;

    this(EngineContext context)
    {
        this.context = context;
    }

    void attach(InputCapability input)
    {
        if (input is null)
        {
            return;
        }
        InputFailure failure;
        InputContextDefinition windowContext;
        windowContext.identifier = contextIdentifier;
        windowContext.displayName = "Designer window";
        windowContext.priority = 300;
        windowContext.consumesMatchedInputs = true;
        windowContext.activeByDefault = true;
        windowContext.globalContext = true;
        InputStatus status = input.registerContext(windowContext, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        InputActionDefinition action;
        action.identifier = actionIdentifier;
        action.displayName = "Toggle fullscreen";
        action.contextIdentifier = contextIdentifier;
        action.globalAction = true;
        action.allowDuringTextInput = true;
        action.consumeInput = true;
        status = input.registerAction(action, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        InputBindingDefinition binding;
        binding.identifier = "designer.window.fullscreen.f11";
        binding.action = actionIdentifier;
        binding.context = contextIdentifier;
        binding.primary.deviceClass = InputDeviceClassification.keyboard;
        binding.primary.controlKind = InputControlKind.key;
        binding.primary.control = "key.f11";
        status = input.registerBinding(binding, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        cast(void) input.activateContext(contextIdentifier);
        this.input = input;
        input.addListener(this);
    }

    void detach()
    {
        if (input !is null)
        {
            input.removeListener(this);
            input = null;
        }
    }

    void onInputAction(const InputActionState state)
    {
        if (state.action != actionIdentifier || state.phase != InputActionPhase.pressed)
        {
            return;
        }
        auto access = cast(SulfurWindowAccess) context.modules().capabilityProvider(windowCapability);
        sulfur_window* window = access is null ? null : access.nativeWindow();
        if (window is null)
        {
            return;
        }
        // The requested state already includes a toggle the compositor has not applied yet, so a
        // quick second press undoes the first instead of asking for the same state again.
        sulfur_window_information info;
        if (sulfur_window_get_requested_information(window, &info) != SULFUR_STATUS_SUCCESS &&
            sulfur_window_get_information(window, &info) != SULFUR_STATUS_SUCCESS)
        {
            return;
        }
        sulfur_status status = sulfur_window_set_fullscreen(window, !info.fullscreen);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            stderr.writeln(applicationName, ": warning: fullscreen could not be ",
                info.fullscreen ? "left" : "entered", ": ", sulfur_status_string(status).to!string, ".");
        }
    }

    void onInputDevice(const InputDeviceEvent)
    {
    }
}

/// The Designer window's restored size and maximized state, saved with Designer preferences on close.
private struct WindowGeometry
{
    uint width;
    uint height;
    bool maximized;
}

/// Follows a reported, non-fullscreen window state. A maximized size is not the restored size, so
/// only the maximized flag changes then.
package void followWindow(ref WindowGeometry geometry, uint width, uint height, bool maximized)
{
    geometry.maximized = maximized;
    if (!maximized && width != 0 && height != 0)
    {
        geometry.width = width;
        geometry.height = height;
    }
}

/// Activates scene presentation for the Domain Modeler's viewport and serves the open project's
/// source content to it. Returns null with a warning when the providers cannot start, and the
/// Designer runs without the live viewport.
private SulfurDomainViewport startViewport(EngineContext context, UiCapability ui,
    out ProjectSourceProvider source)
{
    ModuleActivationFailure activation;
    if (context.modules().activateCapabilities([graphicsCapability, sceneCapability, scenePresentationCapability],
        activation) != ModuleActivationStatus.success)
    {
        stderr.writeln(applicationName, ": warning: the Domain Modeler has no live viewport: ",
            activation.describe(), ".");
        return null;
    }
    source = new ProjectSourceProvider();
    if (!context.resources().add("game", source))
    {
        stderr.writeln(applicationName, ": warning: a 'game' resource provider is already registered.");
    }
    auto viewport = new SulfurDomainViewport(context, ui, source);
    if (!viewport.available())
    {
        stderr.writeln(applicationName, ": warning: the Domain Modeler has no live viewport.");
        return null;
    }
    return viewport;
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

private extern (C) sulfur_status pollDesignerInput(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    auto controller = cast(DesignerController) user;
    if (controller !is null)
    {
        controller.pollInput();
    }
    return SULFUR_STATUS_SUCCESS;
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

