// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.designer_test;

import bluelava.designer.build_command;
import bluelava.designer.build_process : BuildProcess;
import bluelava.designer.player_link : RunInput;
import bluelava.designer.designer;
import bluelava.designer.flow : FlowEdge, FlowGraph;
import bluelava.designer.flow_panel : FlowCanvas, FlowCanvasListener;
import bluelava.designer.input_mapping : inputKeyCaption, inputKeys;
import bluelava.designer.interface_designer;
import bluelava.designer.options;
import bluelava.designer.pages;
import bluelava.designer.projects;
import bluelava.designer.script_languages;
import bluelava.modules.input.api : InputActionPhase, InputActionState;
import bluelava.modules.ui.api;
import bluelava.sulfur.native;
import std.algorithm.iteration : filter;
import std.algorithm.searching : canFind, count, countUntil, startsWith;
import std.array : appender, array, join, replace;
import std.conv : to;
import std.math : abs;
import std.file : dirEntries, exists, isDir, isFile, mkdirRecurse, read, readText, remove, rename, rmdirRecurse, SpanMode,
    tempDir, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName, rootName;
import std.string : indexOf;
import std.process : environment;
import std.typecons : BlackHole;

private string scratchDirectory(string name)
{
    string root = environment.get("TEST_TMPDIR", tempDir());
    string directory = buildNormalizedPath(root, "designer-test-" ~ name);
    mkdirRecurse(directory);
    return directory;
}

/// The path of one of the test's data files. Bazel links them into the working directory, except on
/// Windows PCs without symbolic links, where a manifest lists them.
private string runfilePath(string relative)
{
    import std.string : lineSplitter;

    string manifest = environment.get("RUNFILES_MANIFEST_FILE", "");
    if (!exists(relative) && manifest.length != 0)
    {
        string entry = "_main/" ~ relative ~ " ";
        foreach (line; readText(manifest).lineSplitter)
        {
            if (line.startsWith(entry))
            {
                return line[entry.length .. $];
            }
        }
    }
    return relative;
}

// Resizing the pane horizontally moves its center but leaves vertical FOV and pixel scale intact.
unittest
{
    import bluelava.designer.modeling : ViewportProjection;
    import std.math : atan;

    foreach (width; [400, 600, 900])
    {
        auto camera = ViewportProjection(width, 600, 2 * atan(0.005));
        auto ship = camera.project([5.0, -6.0, -3000.0]);
        assert(abs(ship[0] - (width / 2 + 100)) < 1e-8);
        assert(abs(ship[1] - 420) < 1e-8);
        assert(abs(camera.unitsPerPixel(3000) * 100 - 5) < 1e-8);
    }
}

// Options
unittest
{
    DesignerOptions options;
    string error;
    assert(parseDesignerOptions([], options, error));
    assert(options.projectPath.length == 0);
    assert(options.width == 1152 && options.height == 768 && options.frames == 0);
    assert(!options.sizeGiven);

    assert(parseDesignerOptions(["examples/chess", "--cli", "/opt/bluelavacli", "--resources", "res",
        "--width", "800", "--height", "600", "--frames", "3"], options, error));
    assert(options.projectPath == "examples/chess");
    assert(options.cliExecutable == "/opt/bluelavacli");
    assert(options.resourceRoot == "res");
    assert(options.width == 800 && options.height == 600 && options.frames == 3);
    assert(options.sizeGiven);

    assert(parseDesignerOptions(["--project", "game"], options, error));
    assert(options.projectPath == "game");

    assert(parseDesignerOptions(["--help", "--bogus"], options, error));
    assert(options.showHelp);

    assert(!parseDesignerOptions(["one", "two"], options, error));
    assert(error.canFind("extra positional"));
    assert(!parseDesignerOptions(["one", "--project", "two"], options, error));
    assert(error.canFind("more than once"));
    assert(!parseDesignerOptions(["--bogus"], options, error));
    assert(error.canFind("unknown option"));
    assert(!parseDesignerOptions(["--cli"], options, error));
    assert(error.canFind("requires a value"));
    assert(!parseDesignerOptions(["--width", "0"], options, error));
    assert(error.canFind("--width"));
    assert(!parseDesignerOptions(["--height", "tall"], options, error));
    assert(error.canFind("--height"));
    assert(!parseDesignerOptions(["--frames", "-1"], options, error));
    assert(error.canFind("--frames"));
}

// Locating the CLI
unittest
{
    import std.file : chdir, getcwd;

    string directory = scratchDirectory("locate");
    scope (exit) rmdirRecurse(directory);
    // The search also walks up from the working directory, which on Windows is inside Bazel's build folder.
    string started = getcwd();
    chdir(directory);
    scope (exit) chdir(started);
    string runfiles = buildPath(directory, "bluelava-designer.runfiles");
    mkdirRecurse(buildPath(runfiles, "_main", "cli"));
    string runfilesCli = buildPath(runfiles, "_main", "cli", cliExecutableName);
    write(runfilesCli, "");

    CliSearch search;
    string path;
    string error;
    search.explicitPath = buildPath(directory, "missing");
    assert(!findCliExecutable(search, path, error));
    assert(error.canFind("does not exist"));

    search.explicitPath = runfilesCli;
    assert(findCliExecutable(search, path, error));
    assert(path == runfilesCli);

    search.explicitPath = null;
    search.runfilesRoots = [runfiles];
    assert(findCliExecutable(search, path, error));
    assert(path == runfilesCli);

    string installed = buildPath(directory, "install");
    mkdirRecurse(buildPath(installed, "bin"));
    mkdirRecurse(buildPath(installed, "designer"));
    write(buildPath(installed, "bin", cliExecutableName), "");
    search.runfilesRoots = null;
    search.executablePath = buildPath(installed, "designer", "bluelava-designer");
    assert(findCliExecutable(search, path, error));
    assert(path == buildNormalizedPath(installed, "bin", cliExecutableName));

    search.executablePath = buildPath(directory, "nowhere", "bluelava-designer");
    assert(!findCliExecutable(search, path, error));
    assert(error.canFind("--cli"));

    version (Windows)
    {
        string windowsRunfiles = buildPath(directory, "windows-builder.runfiles");
        mkdirRecurse(buildPath(windowsRunfiles, "_main", "cli"));
        string windowsCli = buildPath(windowsRunfiles, "_main", "cli", cliExecutableName ~ ".exe");
        write(windowsCli, "");
        search.explicitPath = null;
        search.runfilesRoots = [windowsRunfiles];
        search.runfilesManifests = null;
        search.executablePath = null;
        assert(findCliExecutable(search, path, error));
        assert(path == windowsCli);

        string manifestCli = buildPath(directory, "manifest-cli.exe");
        write(manifestCli, "");
        string manifest = buildPath(directory, "bluelava-builder.runfiles_manifest");
        write(manifest, "_main/cli/" ~ cliExecutableName ~ ".exe " ~ manifestCli ~ "\n");
        search.runfilesRoots = null;
        search.runfilesManifests = [manifest];
        assert(findCliExecutable(search, path, error));
        assert(path == absolutePath(manifestCli));

        search.explicitPath = buildPath(directory, "manifest-cli");
        search.runfilesManifests = null;
        assert(findCliExecutable(search, path, error));
        assert(path == absolutePath(manifestCli));
    }
}

// The command line that repeats `bluelavacli build`
unittest
{
    string[] arguments;
    string error;
    BundleBuildRequest request;
    request.projectPath = "  ";
    assert(!bundleBuildArguments("/bin/bluelavacli", request, arguments, error));
    assert(error.canFind("project"));

    request.projectPath = "game";
    assert(bundleBuildArguments("/bin/bluelavacli", request, arguments, error));
    assert(arguments == ["/bin/bluelavacli", "build", buildNormalizedPath(absolutePath("game"))]);

    request.outputPath = "out";
    request.headless = true;
    request.forceRecook = true;
    request.devTrust = true;
    assert(bundleBuildArguments("/bin/bluelavacli", request, arguments, error));
    assert(arguments == ["/bin/bluelavacli", "build", buildNormalizedPath(absolutePath("game")),
        "--output", buildNormalizedPath(absolutePath("out")), "--headless", "--force", "--dev-trust"]);
}

unittest
{
    assert(scrollWheelDelta(-3, false) == 84);
    assert(scrollWheelDelta(-3, true) == -84);
    assert(scrollWheelDelta(3, false) == -84);
    assert(scrollWheelDelta(3, true) == 84);
    foreach (wheel; [-3.0, 3.0])
    {
        foreach (natural; [false, true])
        {
            // Sulfur UI converts wheel input to an offset by negating it.
            assert(-controlWheelValue(wheel, natural) * 28 == scrollWheelDelta(wheel, natural));
        }
    }

    string[] arguments;
    string error;
    DesignerCommandRequest request;
    request.command = DesignerCommand.run;
    request.projectPath = "game";
    request.headless = true;
    request.forceRecook = true;
    request.devTrust = true;
    request.noScripts = true;
    request.allowMods = ["one"];
    request.denyMods = ["two"];
    assert(designerCommandArguments("/bin/bluelavacli", request, arguments, error), error);
    assert(arguments == ["/bin/bluelavacli", "run", buildNormalizedPath(absolutePath("game")),
        "--headless", "--force", "--dev-trust", "--no-scripts", "--allow-mod", "one",
        "--deny-mod", "two"]);

    request = DesignerCommandRequest.init;
    request.command = DesignerCommand.clean;
    request.projectPath = "game";
    request.outputPath = "out";
    assert(designerCommandArguments("/bin/bluelavacli", request, arguments, error), error);
    assert(arguments == ["/bin/bluelavacli", "clean", buildNormalizedPath(absolutePath("game")),
        "--output", buildNormalizedPath(absolutePath("out"))]);

    request.command = DesignerCommand.package_;
    request.packageFormats = ["deb", "tar.gz"];
    request.packageOutputPath = "dist";
    request.toolDirectories = ["/opt/nfpm"];
    request.packageWithoutBuild = true;
    assert(designerCommandArguments("/bin/bluelavacli", request, arguments, error), error);
    assert(arguments[0 .. 3] == ["/bin/bluelavacli", "package", buildNormalizedPath(absolutePath("game"))]);
    foreach (expected; [["--format", "deb", "--format", "tar.gz"],
        ["--output", buildNormalizedPath(absolutePath("dist"))],
        ["--bundle", buildNormalizedPath(absolutePath("out"))], ["--tool-path", "/opt/nfpm"], ["--no-build"]])
    {
        assert(arguments.canFind(expected), arguments.join(" "));
    }
}

unittest
{
    string root = scratchDirectory("project-details");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(!projects.naturalScrolling());
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    assert(!ui.naturalScrolling);

    UiEvent scrolling;
    scrolling.kind = UiEventKind.checkboxChanged;
    scrolling.controlIdentifier = naturalScrollingIdentifier;
    scrolling.value = 1;
    controller.onUiEvent(scrolling);
    assert(projects.naturalScrolling() && ui.naturalScrolling);
    auto restored = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(restored.naturalScrolling());

    uint windowWidth;
    uint windowHeight;
    bool windowMaximized;
    assert(!restored.windowGeometry(windowWidth, windowHeight, windowMaximized));
    restored.setWindowGeometry(1400, 900, true);
    restored.setWindowGeometry(0, 900, false);
    restored.setWindowGeometry(maximumWindowExtent + 1, 900, false);
    auto reopened = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(reopened.windowGeometry(windowWidth, windowHeight, windowMaximized));
    assert(windowWidth == 1400 && windowHeight == 900 && windowMaximized);
    assert(reopened.naturalScrolling());

    // Splitter positions persist across restarts and are applied to the rebuilt interface.
    UiEvent splitLeft;
    splitLeft.kind = UiEventKind.splitterResized;
    splitLeft.controlIdentifier = "designer.projects.splitter";
    splitLeft.firstBounds = UiRect(0, 0, 412.4, 700);
    splitLeft.secondBounds = UiRect(418, 0, 800, 700);
    controller.onUiEvent(splitLeft);
    UiEvent splitRight;
    splitRight.kind = UiEventKind.splitterResized;
    splitRight.controlIdentifier = "designer.ui.canvas-column.splitter";
    splitRight.firstBounds = UiRect(0, 0, 620, 700);
    splitRight.secondBounds = UiRect(626, 0, 310.6, 700);
    controller.onUiEvent(splitRight);
    UiEvent splitVertical;
    splitVertical.kind = UiEventKind.splitterResized;
    splitVertical.controlIdentifier = "designer.form.splitter";
    splitVertical.firstBounds = UiRect(0, 0, 800, 295.2);
    splitVertical.secondBounds = UiRect(0, 301, 800, 400);
    controller.onUiEvent(splitVertical);
    // Invalid sizes are ignored and do not overwrite saved positions.
    projects.setSplitterSize("designer.projects.splitter", 0);
    projects.setSplitterSize("designer.projects.splitter", double.nan);
    projects.setSplitterSize("designer.projects.splitter", maximumWindowExtent + 1);
    auto splitReloaded = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(splitReloaded.splitterSize("designer.projects.splitter") == 412);
    assert(splitReloaded.splitterSize("designer.ui.canvas-column.splitter") == 311);
    assert(splitReloaded.splitterSize("designer.form.splitter") == 295);
    UiControlDescription rebuilt = designerInterface("", splitReloaded.allSplitterSizes());
    assert(findDescription(rebuilt, "designer.projects").placement.width.mode == UiSizeMode.fixed);
    assert(findDescription(rebuilt, "designer.projects").placement.width.value == 412);
    assert(findDescription(rebuilt, "designer.ui.inspector").placement.width.mode == UiSizeMode.fixed);
    assert(findDescription(rebuilt, "designer.ui.inspector").placement.width.value == 311);
    assert(findDescription(rebuilt, "designer.ui.canvas-column").placement.width.mode == UiSizeMode.fill);
    assert(findDescription(rebuilt, "designer.project-details").placement.height.mode == UiSizeMode.fixed);
    assert(findDescription(rebuilt, "designer.project-details").placement.height.value == 295);
    assert(findDescription(rebuilt, "designer.output-pane").placement.height.mode == UiSizeMode.fill);

    string created;
    string error;
    assert(projects.createProject("Tide Pool", null, null, created, error), error);
    assert(!readIncludeReadme(created));
    write(buildPath(created, "README.md"), "Tide Pool");
    controller.startup(created);
    assert(ui.values[includeReadmeIdentifier] == 1);
    UiEvent readme;
    readme.kind = UiEventKind.checkboxChanged;
    readme.controlIdentifier = includeReadmeIdentifier;
    readme.value = 0;
    controller.onUiEvent(readme);
    assert(!readIncludeReadme(created));
    assert(ui.texts[projectNameIdentifier] == "tide-pool");
    assert(ui.texts[projectTitleIdentifier] == "Tide Pool");
    assert(ui.texts[projectVersionIdentifier] == "1.0.0");
    assert(ui.texts[projectLicenseIdentifier] == "MIT");

    ui.texts[projectNameIdentifier] = "lagoon";
    ui.texts[projectTitleIdentifier] = "Lagoon";
    ui.texts[projectAuthorIdentifier] = "Ada";
    UiEvent lost;
    lost.kind = UiEventKind.focusLost;
    lost.controlIdentifier = projectTitleIdentifier;
    controller.onUiEvent(lost);
    auto manifest = parseJSON(readText(buildPath(created, "project", "game", "manifest.json")));
    assert(manifest["identifier"].str == "lagoon");
    assert(manifest["title"].str == "Lagoon");
    assert(manifest["author"].str == "Ada");
    assert(manifest["supportedEnvironments"].array.length == 2);
    auto projectJson = parseJSON(readText(buildPath(created, "project.json")));
    assert(projectJson["projectIdentifier"].str == "lagoon");
    assert(projectJson["displayName"].str == "Lagoon");
    assert(!projectJson["includeReadme"].boolean);
    readme.value = 1;
    controller.onUiEvent(readme);
    assert(readIncludeReadme(created));
    assert(ui.texts[openProjectIdentifier].canFind("Lagoon"));
    assert(ui.texts[openProjectIdentifier].canFind("lagoon"));
    bool sawList;
    foreach (item; ui.items.byValue)
    {
        if (item.text.canFind("Lagoon") && item.text.canFind("lagoon"))
        {
            sawList = true;
        }
    }
    assert(sawList);

    string bundle = buildPath(root, "bundle-dest");
    string child = buildPath(bundle, "out");
    mkdirRecurse(child);
    ui.texts[outputFieldIdentifier] = bundle;
    controller.onUiEvent(buttonEvent(outputBrowseIdentifier));
    assert(ui.modals[browseDialogIdentifier]);
    assert(ui.created[browseDialogIdentifier].modal.fileSelector.initialDirectory == absolutePath(bundle));
    closeSelector(ui, controller, absolutePath(child));
    assert(ui.texts[outputFieldIdentifier] == absolutePath(child));
    assert(!ui.modals[browseDialogIdentifier]);
}

private bool descriptionContains(const ref UiControlDescription description, string text)
{
    if (description.text.canFind(text) || description.accessibilityDescription.canFind(text))
    {
        return true;
    }
    foreach (ref child; description.children)
    {
        if (descriptionContains(child, text))
        {
            return true;
        }
    }
    foreach (ref child; description.modalHeader)
    {
        if (descriptionContains(child, text))
        {
            return true;
        }
    }
    foreach (ref child; description.modalBody)
    {
        if (descriptionContains(child, text))
        {
            return true;
        }
    }
    foreach (ref child; description.modalFooter)
    {
        if (descriptionContains(child, text))
        {
            return true;
        }
    }
    foreach (item; description.dropdownItems)
    {
        if (item.label.canFind(text))
        {
            return true;
        }
    }
    return false;
}

private const(UiControlDescription)* findDescription(const ref UiControlDescription description,
    string identifier)
{
    if (description.identifier == identifier)
    {
        return &description;
    }
    foreach (ref child; description.children)
    {
        auto found = findDescription(child, identifier);
        if (found !is null)
        {
            return found;
        }
    }
    foreach (ref child; description.modalHeader)
    {
        auto found = findDescription(child, identifier);
        if (found !is null)
        {
            return found;
        }
    }
    foreach (ref child; description.modalBody)
    {
        auto found = findDescription(child, identifier);
        if (found !is null)
        {
            return found;
        }
    }
    foreach (ref child; description.modalFooter)
    {
        auto found = findDescription(child, identifier);
        if (found !is null)
        {
            return found;
        }
    }
    return null;
}

// The window's interface
unittest
{
    UiControlDescription root = designerInterface();
    UiFailure failure;
    assert(validateUiDescription(root, failure) == UiStatus.success, failure.describe());

    auto menu = findDescription(root, buildMenuIdentifier);
    assert(menu !is null);
    assert(menu.kind == UiControlKind.dropdown && menu.dropdownKind == UiDropdownKind.menu);
    assert(menu.dropdownItems.length == 8);
    string[] buildLabels = ["Run", "Run with Designer Overlay", "Build and Run", "Build", "Package...", "Clean", "Run local multiplayer", "Stop multiplayer"];
    ulong[] buildIds = [buildRunItem, buildRunOverlayItem, buildBuildAndRunItem, buildBuildItem, buildPackageItem,
        buildCleanItem, buildMultiplayerItem, stopMultiplayerItem];
    foreach (index, label; buildLabels)
    {
        assert(menu.dropdownItems[index].id == buildIds[index], label);
        assert(menu.dropdownItems[index].label == label, label);
    }

    auto projectMenu = findDescription(root, projectMenuIdentifier);
    assert(projectMenu !is null && projectMenu.dropdownItems.length == 9);
    string[] menuLabels = ["New", "Add", "Import", "Clone", "Export", "Move", "Remove from list",
        "Delete", "Projects directory"];
    foreach (index, label; menuLabels)
    {
        assert(projectMenu.dropdownItems[index].label == label, label);
    }
    assert((projectMenu.dropdownItems[3].flags & UiDropdownItemFlag.disabled) != 0);
    assert((projectMenu.dropdownItems[4].flags & UiDropdownItemFlag.disabled) != 0);
    auto edit = findDescription(root, editMenuIdentifier);
    assert(edit !is null && edit.dropdownItems.length == 6);
    foreach (index, label; ["Undo", "Redo", "Cut", "Copy", "Paste", "Select all"])
    {
        assert(edit.dropdownItems[index].label == label, label);
        assert(edit.dropdownItems[index].shortcut == ["Ctrl+Z", "Ctrl+Y", "Ctrl+X", "Ctrl+C", "Ctrl+V", "Ctrl+A"][index], label);
        assert((edit.dropdownItems[index].flags & UiDropdownItemFlag.disabled) != 0, label);
    }
    foreach (identifier; [statusIdentifier, inputStatusIdentifier, scriptHandlerStatusIdentifier,
        scriptAttachStatusIdentifier, scriptApiStatusIdentifier])
    {
        auto status = findDescription(root, identifier);
        assert(status !is null && status.kind == UiControlKind.textField && status.textField.readOnly, identifier);
    }
    auto settings = findDescription(root, settingsMenuIdentifier);
    assert(settings !is null && settings.maxWidth == 44 && settings.icon == designerIconSettings);
    assert(findDescription(root, exportButtonIdentifier) !is null);
    assert(!findDescription(root, exportButtonIdentifier).enabled);
    assert(findDescription(root, projectListIdentifier) !is null);
    assert(findDescription(root, openProjectIdentifier).text == noOpenProject);
    auto log = findDescription(root, logIdentifier);
    assert(log !is null && log.textField.multiline && log.textField.readOnly);
    foreach (identifier; [outputFieldIdentifier, outputBrowseIdentifier, headlessIdentifier,
        forceRecookIdentifier, projectNameIdentifier, projectTitleIdentifier, projectVersionIdentifier,
        projectAuthorIdentifier, projectDescriptionIdentifier, projectLicenseIdentifier,
        projectPackageIdentifier, projectIconIdentifier, statusIdentifier, newDialogIdentifier,
        importDialogIdentifier, cloneDialogIdentifier, exportDialogIdentifier, moveDialogIdentifier,
        deleteDialogIdentifier, directoryDialogIdentifier, deleteButtonIdentifier])
    {
        assert(findDescription(root, identifier) !is null, identifier);
    }
    assert(findDescription(root, forceRecookIdentifier).text == "Clean Before Build");
    assert(findDescription(root, includeReadmeIdentifier).text == "Include README.md");
    assert(findDescription(root, projectDescriptionIdentifier).textField.multiline);
    assert(findDescription(root, projectLicenseIdentifier).textField.multiline);
    assert(findDescription(root, projectPackageIdentifier).kind == UiControlKind.dropdown);
    assert(findDescription(root, projectPackageIdentifier).dropdownItems.length == 3);
    assert(findDescription(root, projectIconBrowseIdentifier).text == "Browse");
    assert(findDescription(root, "designer.project.heading") is null);
    assert(findDescription(root, outputBrowseIdentifier).text == "Browse");
    assert(findDescription(root, openProjectOnNewAddIdentifier).text == "Open Project on New/Add");
    assert(findDescription(root, openProjectOnNewAddIdentifier).value == 1);
    assert(findDescription(root, naturalScrollingIdentifier).text == "Natural scrolling");
    assert(findDescription(root, naturalScrollingIdentifier).value == 0);
    assert(findDescription(root, "designer.ui.inspector.title").text == "Property Inspector");
    foreach (identifier; [pagesIdentifier, projectsPageIdentifier, designerPageIdentifier,
        modelerPageIdentifier, scriptPageIdentifier, scriptEditorIdentifier, scriptTrustTabsIdentifier,
        scriptTrustGameTabIdentifier, scriptTrustModTabIdentifier, scriptTrustEmbeddedTabIdentifier,
        scriptListIdentifier, scriptPolicyIdentifier, designerSelectionIdentifier, designerUiRootIdentifier,
        modelerSelectionIdentifier, scriptGameSelectorIdentifier, scriptGameMatrixIdentifier,
        scriptGameMatrixEmptyIdentifier, scriptGameControl(scriptRuntimeWasm),
        scriptGameControl(scriptRuntimeJavaScript), scriptGameControl(scriptRuntimePython),
        scriptGameControl(scriptRuntimeJava), scriptGameControl(scriptRuntimeWasm, "compile"),
        scriptGameControl(scriptRuntimePython, "compile"), scriptGameHeaderControl(scriptRuntimeWasm),
        scriptGameCellControl(scriptRuntimeJava, "scene"), scriptModAccessIdentifier,
        scriptModFilesystemIdentifier, scriptModNetworkIdentifier, scriptModNativeIdentifier,
        scriptModShaderIdentifier, scriptModApiSceneIdentifier, scriptModApiUiIdentifier,
        scriptModApiInputIdentifier, scriptModApiPhysicsIdentifier, scriptModApiAudioIdentifier,
        scriptEmbeddedEnabledIdentifier, scriptEmbeddedNetworkIdentifier, scriptEmbeddedFilesIdentifier,
        scriptEmbeddedNativeIdentifier, scriptEmbeddedOriginIdentifier, scriptEmbeddedAllowIdentifier,
        scriptEmbeddedDenyIdentifier, scriptEmbeddedClearIdentifier])
    {
        assert(findDescription(root, identifier) !is null, identifier);
    }
    foreach (removed; ["designer.script.mod.id", "designer.script.mod.allow",
        "designer.script.mod.deny", "designer.script.mod.clear"])
    {
        assert(findDescription(root, removed) is null, removed);
    }
    assert(!findDescription(root, scriptGameControl(scriptRuntimePython, "compile")).enabled);
    assert(findDescription(root, scriptGameControl(scriptRuntimeWasm, "compile")).enabled);
    assert(findDescription(root, scriptGameControl(scriptRuntimeJava, "compile")).enabled);
    assert(findDescription(root, scriptGameControl(scriptRuntimeJavaScript)).text == "JS");
    assert(findDescription(root, scriptGameMatrixIdentifier).hasPaneAppearance);
    assert(findDescription(root, scriptGameMatrixIdentifier).gap == 1);
    assert(findDescription(root, "designer.script.game.matrix.capability-header").style.variant ==
        UiStyleVariant.flat);
    assert(findDescription(root, scriptGameHeaderControl(scriptRuntimeJavaScript)).children[0].text == "JS");
    assert(findDescription(root, scriptGameHeaderControl(scriptRuntimeJavaScript)).children[0].style.variant ==
        UiStyleVariant.flat);
    // Inputs under the script editor sit directly beside their buttons at matching 34px height.
    foreach (rowId; ["designer.script.handler.register-row", "designer.script.handler.list-row",
        "designer.script.attach.target-row", "designer.script.attach.list-row", "designer.script.api.row"])
    {
        auto row = findDescription(root, rowId);
        assert(row !is null && row.kind == UiControlKind.row && row.paneVertical == UiAlignment.center, rowId);
        assert(row.children.length >= 2, rowId);
        assert(row.children[0].kind == UiControlKind.textField || row.children[0].kind == UiControlKind.dropdown,
            rowId);
        assert(row.children[0].placement.height.value == 34, rowId);
        assert(row.children[1].kind == UiControlKind.button && row.children[1].placement.height.value == 34, rowId);
    }
    // Multi-pane pages have draggable splitters between adjacent panes.
    foreach (pair; [
        ["designer.projects.splitter", "designer.projects", "designer.form"],
        ["designer.form.splitter", "designer.project-details", "designer.output-pane"],
        ["designer.ui.palette.splitter", "designer.ui.palette", "designer.ui.canvas-column"],
        ["designer.ui.canvas-column.splitter", "designer.ui.canvas-column", "designer.ui.inspector"],
        ["designer.modeler.hierarchy-column.splitter", "designer.modeler.hierarchy-column",
            "designer.modeler.viewport"],
        ["designer.modeler.viewport.splitter", "designer.modeler.viewport", "designer.modeler.inspector"],
        ["designer.script.files.splitter", "designer.script.files", "designer.script.editor-column"],
        ["designer.script.editor-column.splitter", "designer.script.editor-column", "designer.script.trust"],
        ["designer.input.list.splitter", "designer.input.list", "designer.input.inspector"],
    ])
    {
        auto split = findDescription(root, pair[0]);
        assert(split !is null && split.kind == UiControlKind.splitter, pair[0]);
        assert(split.splitterFirst == pair[1] && split.splitterSecond == pair[2], pair[0]);
    }
    assert(findDescription(root, "designer.ui.canvas-column").padding == 0);
    assert(findDescription(root, "designer.ui.palette").padding == 6);
    assert(findDescription(root, "designer.ui.inspector").padding == 6);
    assert(findDescription(root, "designer.ui.inspector").gap == 4);
    // Every scrollable pane carries an automatic vertical scrollbar.
    foreach (paneId; ["designer.project-details", "designer.ui.inspector", modelerPropertiesIdentifier,
        scriptTrustGameTabIdentifier, scriptTrustModTabIdentifier, scriptTrustEmbeddedTabIdentifier,
        inputSettingsIdentifier])
    {
        auto pane = findDescription(root, paneId);
        assert(pane !is null && pane.overflow == UiOverflow.scroll, paneId);
        auto bar = findDescription(root, paneId ~ ".scrollbar");
        assert(bar !is null && bar.kind == UiControlKind.scrollbar && bar.scrollbarVertical &&
            bar.scrollbar.visibility == UiScrollbarVisibility.automatic, paneId ~ ".scrollbar");
    }
    assert(!descriptionContains(root, "Trust project scripts"));
    assert(!descriptionContains(root, "Force full recook"));
    assert(!descriptionContains(root, "moved"));
    assert(findDescription(root, "designer.script.language") is null);
    assert(findDescription(root, "designer.script.files.title") is null);
    assert(!descriptionContains(root, "src/build."));
    auto tiers = findDescription(root, scriptTrustTabsIdentifier);
    assert(tiers.kind == UiControlKind.tabs && tiers.children.length == 3);
    assert(tiers.children[0].text == "Project / Game" && tiers.children[1].text == "Mods" &&
        tiers.children[2].text == "Embedded / X3D");
    assert(findDescription(root, "designer.script.trust").placement.width.value > 280);
    assert(findDescription(root, scriptEditorIdentifier).textField.multiline);
    assert(findDescription(root, scriptEditorIdentifier).textField.documentHistory);

    auto created = findDescription(root, newDialogIdentifier);
    assert(created.kind == UiControlKind.modal);
    assert(created.modalActions.length == 2);
    assert(created.modalActions[0].id == dialogAcceptAction && !created.modalActions[0].closes);
    assert(created.placement.absolute);

    assert(findDescription(root, "designer.dialog.add") is null);
    assert(findDescription(root, browseDialogIdentifier) is null); // Created per request.
    assert(findDescription(root, exportBrowseIdentifier) !is null);
    assert(findDescription(root, moveBrowseIdentifier) !is null);
    assert(findDescription(root, directoryBrowseIdentifier) !is null);
}

private class FakeUi : BlackHole!UiCapability, UiTextEditing
{
    /// Text fields by identifier: the edits that apply, the selection and the edits performed.
    uint[string] fieldEdits;
    size_t[2][string] textSelections;
    string[] editsPerformed;

    UiStatus textEdits(UiControlHandle control, out uint edits)
    {
        auto found = nameOf(control) in fieldEdits;
        edits = found is null ? 0 : *found;
        return found is null ? UiStatus.controlNotFound : UiStatus.success;
    }

    UiStatus editText(UiControlHandle control, UiTextEdit edit)
    {
        if ((nameOf(control) in fieldEdits) is null)
        {
            return UiStatus.controlNotFound;
        }
        editsPerformed ~= nameOf(control) ~ " " ~ edit.to!string;
        return UiStatus.success;
    }

    override UiStatus controlKind(UiControlHandle control, out UiControlKind kind)
    {
        bool isField = (nameOf(control) in fieldEdits) !is null;
        kind = isField ? UiControlKind.textField : UiControlKind.button;
        return control.value in names ? UiStatus.success : UiStatus.controlNotFound;
    }

    override UiStatus getTextSelection(UiControlHandle control, out size_t anchor, out size_t caret)
    {
        size_t[2] selection = textSelections.get(nameOf(control), [0, 0]);
        anchor = selection[0];
        caret = selection[1];
        return UiStatus.success;
    }

    override UiStatus setTextSelection(UiControlHandle control, size_t anchor, size_t caret)
    {
        textSelections[nameOf(control)] = [anchor, caret];
        return UiStatus.success;
    }

    /// Replaces the control as a page does when it builds its fields again.
    void rebuild(string identifier)
    {
        names.remove(handles[identifier]);
        handles.remove(identifier);
        textSelections.remove(identifier);
    }

    string[string] texts;
    double[string] values;
    bool[string] enabled;
    bool[string] visible;
    bool[string] modals;
    string focused;
    bool naturalScrolling;
    string chosenTab;
    UiTextRange[][string] textRanges;
    UiCollectionItem[ulong] items;
    ulong[] itemOrder;
    ulong[][string] itemsByControl;
    ulong[] selected;

    private ulong nextHandle = 1;
    private ulong[string] handles;
    private string[ulong] names;

    override UiControlHandle findControl(string identifier)
    {
        if (auto found = identifier in handles)
        {
            return UiControlHandle(*found);
        }
        ulong id = nextHandle++;
        handles[identifier] = id;
        names[id] = identifier;
        return UiControlHandle(id);
    }

    private string nameOf(UiControlHandle control)
    {
        return names.get(control.value, null);
    }

    override UiStatus setText(UiControlHandle control, string text)
    {
        texts[nameOf(control)] = text;
        return UiStatus.success;
    }

    override UiStatus focusControl(UiControlHandle control)
    {
        focused = nameOf(control);
        return UiStatus.success;
    }

    override UiStatus focusedControl(out UiControlHandle control)
    {
        control = focused.length == 0 ? UiControlHandle.init : findControl(focused);
        return UiStatus.success;
    }

    /// Controls created at run time, by identifier, with the fields they hold.
    UiControlDescription[string] created;
    private string[][ulong] createdNames;

    override UiStatus createControl(UiControlHandle, const UiControlDescription description,
        out UiControlHandle control, out UiFailure)
    {
        string[] namesMade;
        void add(const UiControlDescription item)
        {
            if (item.identifier.length != 0)
            {
                created[item.identifier] = cast(UiControlDescription) item;
                UiControlHandle handle = findControl(item.identifier);
                if (item.kind == UiControlKind.textField)
                {
                    texts[item.identifier] = item.text;
                }
                if (item.kind == UiControlKind.checkbox)
                {
                    values[item.identifier] = item.value;
                }
                namesMade ~= item.identifier;
                cast(void) handle;
            }
            foreach (child; item.children)
            {
                add(child);
            }
        }
        add(description);
        control = findControl(description.identifier.length != 0 ? description.identifier : "created." ~
            nextHandle.to!string);
        createdNames[control.value] = namesMade;
        return UiStatus.success;
    }

    size_t destroyed;

    override bool destroyControl(UiControlHandle control)
    {
        ++destroyed;
        foreach (name; createdNames.get(control.value, null))
        {
            created.remove(name);
        }
        createdNames.remove(control.value);
        return true;
    }

    override UiStatus text(UiControlHandle control, out string text)
    {
        text = texts.get(nameOf(control), null);
        return UiStatus.success;
    }

    override UiStatus value(UiControlHandle control, out double value)
    {
        value = values.get(nameOf(control), 0);
        return UiStatus.success;
    }

    override UiStatus setValue(UiControlHandle control, double value)
    {
        values[nameOf(control)] = value;
        return UiStatus.success;
    }

    UiProgressConfig[string] meters;

    override UiStatus configureProgress(UiControlHandle control, const UiProgressConfig config)
    {
        meters[nameOf(control)] = config;
        return UiStatus.success;
    }

    bool[string] toggled;

    override UiStatus setSelected(UiControlHandle control, bool isSelected)
    {
        toggled[nameOf(control)] = isSelected;
        return UiStatus.success;
    }

    override UiStatus setNaturalScrolling(bool enabled)
    {
        naturalScrolling = enabled;
        return UiStatus.success;
    }

    override UiStatus setTextRanges(UiControlHandle control, const UiTextRange[] ranges)
    {
        textRanges[nameOf(control)] = ranges.dup;
        return UiStatus.success;
    }

    override UiStatus selectTab(UiControlHandle, UiControlHandle childPane)
    {
        chosenTab = nameOf(childPane);
        return UiStatus.success;
    }

    override UiStatus setVisible(UiControlHandle control, bool isVisible)
    {
        visible[nameOf(control)] = isVisible;
        return UiStatus.success;
    }

    override UiStatus setEnabled(UiControlHandle control, bool isEnabled)
    {
        enabled[nameOf(control)] = isEnabled;
        return UiStatus.success;
    }

    override UiStatus insertCollectionItem(UiControlHandle control, const UiCollectionItem item)
    {
        items[item.id] = cast(UiCollectionItem) item;
        if (!itemOrder.canFind(item.id))
        {
            itemOrder ~= item.id;
            itemsByControl[nameOf(control)] ~= item.id;
        }
        return UiStatus.success;
    }

    string[][string] dropdownLabels;
    string[][string] dropdownEnabled;
    string openDropdownIdentifier;

    override bool isDropdownOpen(UiControlHandle control)
    {
        return openDropdownIdentifier.length != 0 && nameOf(control) == openDropdownIdentifier;
    }

    ulong[string] dropdownChoice;

    override UiStatus setDropdownItems(UiControlHandle control, const UiDropdownItem[] entries)
    {
        string[] labels;
        string[] enabledLabels;
        foreach (entry; entries)
        {
            labels ~= entry.label;
            if ((entry.flags & UiDropdownItemFlag.disabled) == 0)
            {
                enabledLabels ~= entry.label;
            }
        }
        dropdownLabels[nameOf(control)] = labels;
        dropdownEnabled[nameOf(control)] = enabledLabels;
        return UiStatus.success;
    }

    override UiStatus selectDropdownItem(UiControlHandle control, ulong itemId)
    {
        dropdownChoice[nameOf(control)] = itemId;
        return UiStatus.success;
    }

    override UiStatus dropdownSelection(UiControlHandle control, out UiDropdownChoice choice)
    {
        choice.itemId = dropdownChoice.get(nameOf(control), 0);
        return choice.itemId == 0 ? UiStatus.controlNotFound : UiStatus.success;
    }

    UiStyle[string] styles;
    UiSkinDescription[][string] skins;

    override UiStatus setStyle(UiControlHandle control, const UiStyle style)
    {
        styles[nameOf(control)] = UiStyle(style.variant, style.states.dup);
        return UiStatus.success;
    }

    override UiStatus setSkins(UiControlHandle control, const UiSkinDescription[] next)
    {
        skins[nameOf(control)] = next.dup;
        return UiStatus.success;
    }

    ulong[string] chosenItem;

    override UiStatus selectCollectionItem(UiControlHandle control, ulong itemId, bool isSelected)
    {
        if (isSelected)
        {
            chosenItem[nameOf(control)] = itemId;
        }
        return UiStatus.success;
    }

    override UiStatus updateCollectionItem(UiControlHandle control, const UiCollectionItem item)
    {
        items[item.id] = cast(UiCollectionItem) item;
        return UiStatus.success;
    }

    override UiStatus removeCollectionItem(UiControlHandle control, ulong itemId)
    {
        items.remove(itemId);
        if (auto listed = nameOf(control) in itemsByControl)
        {
            ulong[] remaining;
            foreach (id; *listed)
            {
                if (id != itemId)
                {
                    remaining ~= id;
                }
            }
            *listed = remaining;
        }
        ulong[] kept;
        foreach (id; itemOrder)
        {
            if (id != itemId)
            {
                kept ~= id;
            }
        }
        itemOrder = kept;
        ulong[] stillSelected;
        foreach (id; selected)
        {
            if (id != itemId)
            {
                stillSelected ~= id;
            }
        }
        selected = stillSelected;
        return UiStatus.success;
    }

    override ulong[] collectionSelectedItems(UiControlHandle)
    {
        return selected.dup;
    }

    override UiStatus openModal(UiControlHandle modal)
    {
        modals[nameOf(modal)] = true;
        return UiStatus.success;
    }

    override UiStatus closeModal(UiControlHandle modal, UiModalCloseReason = UiModalCloseReason.programmatic)
    {
        modals[nameOf(modal)] = false;
        return UiStatus.success;
    }

    override bool isModalOpen(UiControlHandle modal)
    {
        return modals.get(nameOf(modal), false);
    }

    void selectProject(string projectPath)
    {
        foreach (id; itemOrder)
        {
            if (items[id].text.canFind(projectPath))
            {
                selected = [id];
                return;
            }
        }
        assert(false, projectPath);
    }
}

private class FakeRunner : BuildRunner, RunInput
{
    string[] sent;

    bool sendLine(string line)
    {
        sent ~= line;
        return true;
    }

    bool running;
    bool refuse;
    string[] started;

    bool isRunning() const
    {
        return running;
    }

    bool start(const string[] arguments, out string error)
    {
        if (refuse)
        {
            error = "no such program";
            return false;
        }
        started = arguments.dup;
        running = true;
        return true;
    }
}

private UiEvent menuEvent(ulong item)
{
    UiEvent event;
    event.kind = UiEventKind.dropdownAction;
    event.controlIdentifier = buildMenuIdentifier;
    event.itemId = item;
    return event;
}

// The Build menu runs the CLI for the open project and shows the result
unittest
{
    string root = scratchDirectory("build-ui");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new DesignerController(ui, runner, "/bin/bluelavacli", projects);
    controller.startup(null);

    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(runner.started.length == 0);
    assert(ui.texts[statusIdentifier].canFind("Open a project"));

    string created;
    string error;
    assert(projects.createProject("Game", null, null, created, error), error);
    assert(projects.open(created, error), error);
    controller.startup(null);

    UiEvent other = menuEvent(buildBuildItem);
    other.controlIdentifier = "elsewhere";
    controller.onUiEvent(other);
    controller.onUiEvent(menuEvent(99));
    assert(runner.started.length == 0);

    ui.values[headlessIdentifier] = 1;
    UiEvent trust;
    trust.kind = UiEventKind.checkboxChanged;
    trust.controlIdentifier = scriptGameControl(scriptRuntimeWasm);
    trust.value = 1;
    controller.onUiEvent(trust);
    trust.controlIdentifier = scriptGameControl(scriptRuntimeWasm, "compile");
    controller.onUiEvent(trust);
    ui.texts[outputFieldIdentifier] = "out";
    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(runner.started == ["/bin/bluelavacli", "build", created, "--output",
        buildNormalizedPath(absolutePath("out")), "--headless", "--dev-trust"]);
    assert(!ui.enabled[buildMenuIdentifier]);
    assert(ui.texts[statusIdentifier].canFind("Building Game"));

    runner.started = null;
    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(runner.started.length == 0);

    controller.appendOutput("Cooked 1 package(s)\n");
    assert(controller.buildLog().canFind("Cooked 1 package(s)"));
    assert(ui.texts[logIdentifier] == controller.buildLog());

    controller.buildFinished(0);
    assert(ui.enabled[buildMenuIdentifier]);
    assert(ui.texts[statusIdentifier] == "Bundle built.");
    controller.buildFinished(1);
    assert(ui.texts[statusIdentifier].canFind("exit status 1"));
    controller.buildFinished(-9);
    assert(ui.texts[statusIdentifier].canFind("signal 9"));

    runner.running = false;
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runner.started.length >= 2 && runner.started[1] == "run");
    assert(runner.started.canFind("--dev-trust"));
    assert(!runner.started.canFind("--no-script-build"));
    controller.buildFinished(0);
    assert(ui.texts[statusIdentifier] == "Run finished.");

    runner.running = false;
    runner.started = null;
    controller.onUiEvent(menuEvent(buildCleanItem));
    assert(runner.started[1] == "clean");
    assert(runner.started.canFind("--output"));
    controller.buildFinished(0);
    assert(ui.texts[statusIdentifier] == "Clean finished.");

    runner.running = false;
    runner.started = null;
    controller.onUiEvent(menuEvent(buildBuildAndRunItem));
    assert(runner.started[1] == "build");
    assert(!runner.started.canFind("--no-script-build"));
    controller.buildFinished(0);
    assert(runner.started[1] == "run");
    assert(runner.started.canFind("--no-script-build"));
    assert(ui.texts[statusIdentifier].canFind("Running"));
    controller.buildFinished(0);
    assert(ui.texts[statusIdentifier] == "Run finished.");

    runner.running = false;
    runner.refuse = true;
    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(ui.texts[statusIdentifier].canFind("no such program"));
}

// The development run follows the active editor. An asynchronous build keeps its original
// selection even if another editor is opened before the development Player launches.
unittest
{
    string root = scratchDirectory("run-selection");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "harbor");
    writeBareProject(project, "harbor", "Harbor");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    string manifest = `{"identifier":"harbor","startupDomains":[{"identifier":"menu"},
        {"identifier":"second","name":"Second level"}],"session":{"startInMainMenu":true,"menuDomains":["menu"]}}`;
    write(buildPath(game, "manifest.json"), manifest);
    write(buildPath(game, "ui", "settings.json"),
        `{"identifier":"options","root":{"kind":"column","identifier":"root"}}`);
    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new DesignerController(ui, runner, "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    UiEvent select;
    select.kind = UiEventKind.collectionSelectionChanged;
    select.controlIdentifier = modelerHierarchyIdentifier;
    foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        if (ui.items[id].text == "Domain: Second level")
            select.itemId = id;
    assert(select.itemId != 0);
    controller.onUiEvent(select);
    controller.onUiEvent(menuEvent(buildBuildAndRunItem));
    assert(runner.started[1] == "build" && !runner.started.canFind("--domain"));
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    runner.running = false;
    controller.buildFinished(0);
    assert(runner.started[1] == "run" && runner.started.canFind(["--domain", "second"]));
    assert(!runner.started.canFind("--interface") && runner.started.canFind("--no-script-build"));
    runner.running = false;
    controller.buildFinished(0);
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runner.started.canFind(["--interface", "options"]) && !runner.started.canFind("--domain"));
    runner.running = false;
    controller.buildFinished(0);
    controller.onUiEvent(buttonEvent(moduleProjectsIdentifier));
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(!runner.started.canFind("--interface") && !runner.started.canFind("--domain"));
    assert(readText(buildPath(game, "manifest.json")) == manifest);
}

// The menu and the run bar name what Run starts and what it leaves out, a project run keeps the
// selection, and failures show in the editor that started the run.
unittest
{
    string root = scratchDirectory("run-target");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "harbor");
    writeBareProject(project, "harbor", "Harbor");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    string manifest = `{"identifier":"harbor","startupDomains":[{"identifier":"trench","name":"Trench"},
        {"identifier":"reef"},{"identifier":"cave","name":"Cave"},{"identifier":"cave-2","name":"Cave"}],
        "startupInterfaces":[
        {"interfaceIdentifier":"content://@ui:hud","instanceIdentifier":"bluelava.designer.startup"},
        {"interfaceIdentifier":"content://@ui:score","domainIdentifier":"trench"},
        {"interfaceIdentifier":"content://@ui:hidden","domainIdentifier":"reef","visible":false}],
        "startupCutscene":{"resource":"game://@cutscene:designer.timeline","domain":"trench"}}`;
    write(buildPath(game, "manifest.json"), manifest);
    write(buildPath(game, "ui", "hud.json"),
        `{"identifier":"hud","root":{"kind":"column","identifier":"root"}}`);
    assert(startupSkippedByRun(project, null, null).length == 0);
    assert(startupSkippedByRun(project, "trench", null) == ["startup timeline", "startup screen hud"]);
    assert(startupSkippedByRun(project, "reef", null) ==
        ["startup timeline", "startup screen hud", "startup screen score"]);
    assert(startupSkippedByRun(project, null, "hud") == ["startup timeline", "startup screen score"]);

    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new DesignerController(ui, runner, "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    string[] labels()
    {
        return ui.dropdownLabels[buildMenuIdentifier];
    }
    void finish(int status)
    {
        runner.running = false;
        controller.buildFinished(status);
    }
    void selectRow(string text)
    {
        UiEvent select;
        select.kind = UiEventKind.collectionSelectionChanged;
        select.controlIdentifier = modelerHierarchyIdentifier;
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
            if (ui.items[id].text == text)
                select.itemId = id;
        assert(select.itemId != 0, text);
        controller.onUiEvent(select);
    }
    bool runsProject()
    {
        return runner.started[1] == "run" && !runner.started.canFind("--domain") &&
            !runner.started.canFind("--interface");
    }

    assert(labels() == ["Run project", "Run with Designer Overlay", "Build and Run project", "Build", "Package...", "Clean", "Run local multiplayer", "Stop multiplayer"]);
    assert(ui.texts[runTargetIdentifier] == "Run starts the whole project.");
    assert(!ui.visible[runProjectIdentifier] && !ui.visible[runLastIdentifier]);
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runsProject());
    finish(0);

    controller.onUiEvent(menuEvent(buildMultiplayerItem));
    assert(runsProject() && runner.started.canFind("--designer-multiplayer"));
    assert(ui.enabled[buildMenuIdentifier]);
    controller.onUiEvent(menuEvent(stopMultiplayerItem));
    assert(runner.sent[$ - 1] == "stop");
    finish(0);

    import bluelava.designer.modeling : DomainViewport;
    static final class ShownViewport : BlackHole!DomainViewport
    {
        bool shown;
        override void setVisible(bool visible) { shown = visible; }
    }
    auto viewport = new ShownViewport();
    controller.attachViewport(viewport);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    assert(viewport.shown);
    ui.openDropdownIdentifier = buildMenuIdentifier;
    controller.pollInput();
    assert(!viewport.shown);
    ui.openDropdownIdentifier = null;
    controller.pollInput();
    assert(viewport.shown);
    selectRow("Domain: Cave");
    assert(labels()[0].startsWith("Run from domain Cave (cave"));
    selectRow("Domain: Trench");
    assert(labels() == ["Run from domain Trench", "Run with Designer Overlay", "Build and Run from domain Trench", "Run project",
        "Build and Run project", "Build", "Package...", "Clean", "Run local multiplayer", "Stop multiplayer"], labels().to!string);
    assert(ui.texts[runTargetIdentifier] == "Run starts from domain Trench and skips: " ~
        "startup timeline, startup screen hud.", ui.texts[runTargetIdentifier]);
    assert(ui.visible[runProjectIdentifier]);
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runner.started.canFind(["--domain", "trench"]));
    assert(ui.texts[runResultIdentifier] == "Running Harbor from domain Trench...");
    assert(ui.visible[runLastIdentifier]);
    assert(!ui.enabled[runProjectIdentifier]);
    finish(1);
    assert(ui.enabled[runProjectIdentifier]);
    assert(ui.texts[runResultIdentifier] == "Run from domain Trench failed with exit status 1.");
    assert(ui.texts[statusIdentifier] == ui.texts[runResultIdentifier]);

    // A project run from the editor keeps the selection for the next run.
    controller.onUiEvent(buttonEvent(runProjectIdentifier));
    assert(runsProject());
    assert(ui.texts[runResultIdentifier] == "Running project Harbor...");
    finish(0);
    controller.onUiEvent(menuEvent(buildBuildAndRunProjectItem));
    assert(runner.started[1] == "build");
    finish(0);
    assert(runsProject());
    finish(0);
    assert(ui.texts[runTargetIdentifier].canFind("Run starts from domain Trench"));
    controller.onUiEvent(menuEvent(buildBuildAndRunItem));
    assert(ui.texts[runResultIdentifier] == "Building Harbor, then running from domain Trench...");
    finish(2);
    assert(ui.texts[runResultIdentifier] ==
        "Build failed with exit status 2. The run from domain Trench was not started.");

    // Show output opens the log on the Projects page, where Run starts the project.
    controller.onUiEvent(buttonEvent(runDetailsIdentifier));
    assert(ui.visible[projectsPageIdentifier] && !ui.visible[runLastIdentifier]);
    assert(labels()[0] == "Run project");
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runsProject());
    finish(0);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    assert(labels()[0] == "Run from domain Trench");

    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    assert(labels()[0] == "Run from screen hud");
    assert(ui.texts[runTargetIdentifier].canFind("screen hud and skips: startup timeline, startup screen score."));
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runner.started.canFind(["--interface", "hud"]));
    finish(0);
    assert(ui.texts[runResultIdentifier] == "Run from screen hud finished.");
    ui.values[headlessIdentifier] = 1;
    UiEvent headless;
    headless.kind = UiEventKind.checkboxChanged;
    headless.controlIdentifier = headlessIdentifier;
    controller.onUiEvent(headless);
    assert(ui.texts[runTargetIdentifier].canFind("Run cannot start from screen hud: Turn off Headless"));
    runner.started = null;
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(runner.started.length == 0 && ui.texts[runResultIdentifier].canFind("not started: Turn off Headless"));
    controller.onUiEvent(menuEvent(buildRunProjectItem));
    assert(runsProject());
    finish(0);

    runner.refuse = true;
    ui.values[headlessIdentifier] = 0;
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(ui.texts[runResultIdentifier] == "Run from screen hud not started: no such program");
    assert(readText(buildPath(game, "manifest.json")) == manifest);
}

// A run with the Designer overlay is connected: its state shows in the run bar, whose buttons control it, and the
// Script Editor sets its breakpoints.
unittest
{
    string root = scratchDirectory("overlay-run");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "reef");
    writeBareProject(project, "reef", "Reef");
    mkdirRecurse(buildPath(project, "project", "game", "script"));
    write(buildPath(project, "project", "game", "script", "fish.js"), "let depth = 0;\nfunction swim() {\n}\n");
    string manifest = readText(buildPath(project, "project", "game", "manifest.json"));
    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new DesignerController(ui, runner, "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    UiEvent open;
    open.kind = UiEventKind.collectionActivated;
    open.controlIdentifier = scriptListIdentifier;
    foreach (id; ui.itemsByControl[scriptListIdentifier])
        if (ui.items[id].text.canFind("fish.js"))
            open.itemId = id;
    assert(open.itemId != 0);
    controller.onUiEvent(open);
    assert(ui.enabled[scriptBreakpointIdentifier]);
    controller.onUiEvent(buttonEvent(scriptBreakpointIdentifier));
    assert(ui.texts[scriptBreakpointsIdentifier].startsWith("Breakpoint on line 1. Choose Build"));
    assert(runner.sent.length == 0);

    // An ordinary run connects to nothing.
    controller.onUiEvent(menuEvent(buildRunItem));
    assert(!runner.started.canFind("--designer-overlay") && !runner.started.canFind("--designer-link"));
    runner.running = false;
    controller.buildFinished(0);

    controller.onUiEvent(menuEvent(buildRunOverlayItem));
    assert(runner.started.canFind(["--designer-overlay", "--designer-link"]));
    assert(!ui.visible[runLiveIdentifier]);
    controller.appendOutput("cooked\n\x1e{\"kind\":\"started\",\"version\":1,\"overlay\":true,\"run\":\"one\"}\n");
    assert(ui.visible[runLiveIdentifier]);
    assert(ui.texts[logIdentifier].canFind("cooked") && !ui.texts[logIdentifier].canFind("started"));
    assert(runner.sent.length == 1 && runner.sent[0].canFind("fish.js"));
    controller.onUiEvent(buttonEvent(runPauseIdentifier));
    assert(runner.sent[1].canFind("\"pause\""));
    controller.appendOutput("\x1e{\"kind\":\"run\",\"paused\":true,\"stopped\":false,\"steps\":1,\"notice\":\"\"}\n");
    assert(ui.texts[runStateIdentifier] == "Paused, 1 step taken" && ui.texts[runPauseIdentifier] == "Resume");
    assert(ui.enabled[runStepIdentifier] && !ui.visible[runContinueIdentifier]);
    controller.appendOutput("\x1e{\"kind\":\"run\",\"paused\":false,\"stopped\":true,\"steps\":1,\"notice\":\"\"," ~
        "\"resource\":\"game://@script:fish.js\",\"line\":1}\n");
    assert(ui.texts[runStateIdentifier] == "Stopped at fish.js:1");
    assert(!ui.enabled[runStepIdentifier] && ui.visible[runContinueIdentifier]);
    controller.onUiEvent(buttonEvent(runStepOverIdentifier));
    assert(runner.sent[2].canFind("\"stepOver\""));
    controller.onUiEvent(buttonEvent(scriptBreakpointIdentifier));
    assert(runner.sent[3].canFind("\"set\":false"));
    controller.appendOutput("\x1e{\"kind\":\"breakpoints\",\"breakpoints\":[]}\n");
    assert(!ui.visible[scriptBreakpointsIdentifier]);

    controller.appendOutput("\x1e" ~ `{"kind":"capture","capturing":false,"frames":4,"frame":2,"selected":2,"breakdown":["level / move","Math #1"]}` ~ "\n");
    controller.onUiEvent(buttonEvent(runProfile ~ "toggle"));
    assert(ui.visible[runProfile ~ "panel"]);
    assert(ui.itemsByControl[runProfile ~ "rows"].canFind!(id => ui.items[id].text == "level / move"));
    controller.onUiEvent(buttonEvent(runProfile ~ "previous"));
    assert(runner.sent[$-1].canFind("framePrevious"));

    // Live instances are listed only while they are shown. An edit names the instance and the run it was chosen in.
    assert(!runner.sent.canFind!(line => line.canFind("inspect")));
    controller.onUiEvent(buttonEvent(runInspect ~ "toggle"));
    assert(ui.visible[runInspect ~ "panel"] && runner.sent[$ - 1].canFind(`"on":true`));
    controller.appendOutput("\x1e" ~ `{"kind":"instances","more":0,"domains":[{"domain":2,"text":"level  (2)",` ~
        `"instances":[{"entity":7,"generation":3,"text":"Crate  #7"},{"entity":8,"generation":1,"text":"Crate  #8"}]}]}` ~
        "\n");
    void choose(string list, string text)
    {
        UiEvent chosen;
        chosen.kind = UiEventKind.collectionSelectionChanged;
        chosen.controlIdentifier = runInspect ~ list;
        foreach (id; ui.itemsByControl[chosen.controlIdentifier])
            if (ui.items[id].text == text)
                chosen.itemId = id;
        assert(chosen.itemId != 0, text);
        controller.onUiEvent(chosen);
    }
    string inspection(ulong entity, string mass, string applied, string message)
    {
        return "\x1e" ~ `{"kind":"inspection","domain":2,"entity":` ~ entity.to!string ~ `,"generation":3,` ~
            `"title":"Crate  #7","clock":"level: fixed clock","rows":[{"id":900001,"parent":0,"text":"Body",` ~
            `"branch":true},{"id":900002,"parent":900001,"text":"mass: ` ~ mass ~ `","branch":false,` ~
            `"component":"body","property":"mass","title":"Body mass","hint":"Enter a number.","input":"` ~ mass ~
            `","editable":true},{"id":900003,"parent":900001,"text":"mesh: box","branch":false,"component":"body",` ~
            `"property":"mesh","title":"Body mesh","hint":"Read-only.","input":"box","editable":false}],` ~
            `"editedComponent":"body","editedProperty":"mass","editApplied":` ~ applied ~ `,"editMessage":"` ~
            message ~ "\"}\n";
    }
    choose("instances", "Crate  #7");
    assert(runner.sent[$ - 1].canFind(`"select"`) && runner.sent[$ - 1].canFind(`"entity":7`) &&
        runner.sent[$ - 1].canFind(`"run":"one"`));
    controller.appendOutput(inspection(7, "1", "false", ""));
    assert(ui.texts[runInspect ~ "clock"] == "level: fixed clock" && !ui.visible[runInspect ~ "edit"]);
    choose("values", "mesh: box");
    assert(!ui.visible[runInspect ~ "value"] && ui.texts[runInspect ~ "hint"] == "Read-only.");
    const size_t before = runner.sent.length;
    controller.onUiEvent(buttonEvent(runInspect ~ "apply"));
    assert(runner.sent.length == before);
    choose("values", "mass: 1");
    assert(ui.visible[runInspect ~ "value"] && ui.texts[runInspect ~ "value"] == "1");
    ui.texts[runInspect ~ "value"] = "-4";
    controller.onUiEvent(buttonEvent(runInspect ~ "apply"));
    assert(runner.sent[$ - 1].canFind(`"edit"`) && runner.sent[$ - 1].canFind(`"text":"-4"`) &&
        runner.sent[$ - 1].canFind(`"generation":3`));
    controller.appendOutput(inspection(7, "1", "false", "mass was not changed."));
    assert(ui.texts[runInspect ~ "result"] == "mass was not changed." && ui.texts[runInspect ~ "value"] == "-4");
    controller.appendOutput(inspection(7, "4", "true", "mass is now 4."));
    assert(ui.texts[runInspect ~ "value"] == "4");
    // A line without a value closes the editor, and so does another instance.
    choose("values", "Body");
    assert(!ui.visible[runInspect ~ "edit"]);
    choose("values", "mass: 4");
    assert(ui.visible[runInspect ~ "edit"]);
    controller.appendOutput(inspection(8, "1", "false", ""));
    assert(!ui.visible[runInspect ~ "edit"]);

    // The state goes with the run, and the project keeps its files.
    runner.running = false;
    controller.buildFinished(0);
    assert(!ui.visible[runLiveIdentifier]);
    assert(!ui.visible[runInspect ~ "panel"] && ui.itemsByControl[runInspect ~ "instances"].length == 0 &&
        ui.itemsByControl[runInspect ~ "values"].length == 0);
    ui.values[headlessIdentifier] = 1;
    runner.started = null;
    controller.onUiEvent(menuEvent(buildRunOverlayItem));
    assert(runner.started.length == 0 && ui.texts[runResultIdentifier].canFind("Turn off Headless"));
    assert(readText(buildPath(project, "project", "game", "manifest.json")) == manifest);
}

// The Edit menu offers the edits of the text field that had focus before it, and performs them there
unittest
{
    string root = scratchDirectory("edit-menu");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    ui.fieldEdits[logIdentifier] = UiTextEdit.copy | UiTextEdit.selectAll;
    ui.fieldEdits[scriptEditorIdentifier] = UiTextEdit.cut | UiTextEdit.copy | UiTextEdit.paste |
        UiTextEdit.selectAll;

    void send(UiEventKind kind, string identifier, ulong item = 0)
    {
        UiEvent event;
        event.kind = kind;
        event.control = ui.findControl(identifier);
        event.controlIdentifier = identifier;
        event.itemId = item;
        controller.onUiEvent(event);
    }

    void openMenuFrom(string identifier)
    {
        send(UiEventKind.focusLost, identifier);
        send(UiEventKind.focusGained, editMenuIdentifier);
    }

    send(UiEventKind.focusGained, logIdentifier);
    openMenuFrom(logIdentifier);
    assert(ui.dropdownEnabled[editMenuIdentifier] == ["Copy", "Select all"]);
    send(UiEventKind.dropdownAction, editMenuIdentifier, editCopyItem);
    assert(ui.editsPerformed == [logIdentifier ~ " copy"]);

    send(UiEventKind.focusGained, scriptEditorIdentifier);
    openMenuFrom(scriptEditorIdentifier);
    assert(ui.dropdownEnabled[editMenuIdentifier] == ["Cut", "Copy", "Paste", "Select all"]);
    foreach (item; [editCutItem, editPasteItem, editSelectAllItem])
    {
        send(UiEventKind.dropdownAction, editMenuIdentifier, item);
    }
    assert(ui.editsPerformed[1 .. $] == [scriptEditorIdentifier ~ " cut", scriptEditorIdentifier ~ " paste",
        scriptEditorIdentifier ~ " selectAll"]);

    // A field that is built again when it loses focus keeps its selection, within its new text.
    ui.texts[scriptEditorIdentifier] = "short";
    ui.textSelections[scriptEditorIdentifier] = [2, 40];
    send(UiEventKind.focusGained, scriptEditorIdentifier);
    send(UiEventKind.focusLost, scriptEditorIdentifier);
    ui.rebuild(scriptEditorIdentifier);
    send(UiEventKind.focusGained, editMenuIdentifier);
    assert(ui.textSelections[scriptEditorIdentifier] == [2, 5]);
    send(UiEventKind.dropdownAction, editMenuIdentifier, editCopyItem);
    assert(ui.editsPerformed[$ - 1] == scriptEditorIdentifier ~ " copy");

    // Nothing applies once another kind of control has focus.
    send(UiEventKind.focusGained, projectListIdentifier);
    send(UiEventKind.pointerEnter, editMenuIdentifier);
    assert(ui.dropdownEnabled[editMenuIdentifier].length == 0);
}

unittest
{
    string root = scratchDirectory("export-presets");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string created, error;
    assert(projects.createProject("Reef", null, null, created, error), error);
    assert(projects.open(created, error), error);
    auto runner = new FakeRunner();
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, runner, "bluelavacli", projects);
    void reopen()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, runner, "bluelavacli", projects);
        controller.startup(created);
        controller.onUiEvent(menuEvent(buildPackageItem));
        assert(ui.modals[packageDialogIdentifier]);
    }
    void action(string name)
    {
        controller.onUiEvent(buttonEvent(presetControl ~ "." ~ name));
    }
    reopen();
    ui.texts[presetControl ~ ".name"] = "Demo";
    action("new");
    ui.texts[packageOutputIdentifier] = "dist/demo";
    ui.texts[presetControl ~ ".exclude"] = "bonus, winter";
    ui.values[presetControl ~ ".headless"] = 1;
    version (Windows) enum format = "zip";
    else enum format = "tar.gz";
    ui.values[packageFormatControl(format)] = 1;
    action("save");
    ui.texts[presetControl ~ ".name"] = "Release";
    action("copy");
    ui.texts[presetControl ~ ".name"] = "Full";
    ui.texts[packageOutputIdentifier] = "dist/full";
    ui.texts[presetControl ~ ".exclude"] = "";
    action("rename");
    reopen();
    assert(ui.texts[presetControl ~ ".name"] == "Full");
    assert(ui.texts[packageOutputIdentifier] == "dist/full");
    assert(ui.values[presetControl ~ ".headless"] == 1);
    assert(ui.dropdownLabels[presetControl] == ["Default", "Demo", "Full"]);
    action("delete");
    reopen();
    assert(ui.dropdownLabels[presetControl] == ["Default", "Demo"]);
    UiEvent select;
    select.kind = UiEventKind.dropdownSelectionChanged;
    select.controlIdentifier = presetControl;
    select.itemId = 2;
    controller.onUiEvent(select);
    assert(ui.texts[packageOutputIdentifier] == "dist/demo");
    assert(ui.texts[presetControl ~ ".exclude"] == "bonus, winter");
    action("all");
    assert(runner.started.canFind("--all-presets") && !runner.started.canFind("--output"));
}

// The Package dialog shows what the checked formats need, saves it, packages, and offers the folder
version (linux) unittest
{
    import std.conv : octal;
    import std.file : setAttributes;

    string root = scratchDirectory("package-ui");
    scope (exit) rmdirRecurse(root);
    string tools = buildPath(root, "tools");
    mkdirRecurse(tools);
    foreach (tool; ["dpkg-deb", "tar", "gzip"])
    {
        write(buildPath(tools, tool), "");
        setAttributes(buildPath(tools, tool), octal!755);
    }
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new DesignerController(ui, runner, "/bin/bluelavacli", projects);
    string opened;
    controller.attachFolderOpener((string path, out string openError) { opened = path; return true; });
    controller.startup(null);
    controller.onUiEvent(menuEvent(buildPackageItem));
    assert(ui.texts[statusIdentifier].canFind("Open a project"));

    string created;
    string error;
    assert(projects.createProject("Reef", null, null, created, error), error);
    assert(projects.open(created, error), error);
    controller.startup(null);
    ui.texts[packagingToolsIdentifier] = tools;
    UiEvent toolsChanged;
    toolsChanged.kind = UiEventKind.focusLost;
    toolsChanged.controlIdentifier = packagingToolsIdentifier;
    controller.onUiEvent(toolsChanged);
    assert(new ProjectCatalog(buildPath(root, "settings.json"), root).packagingToolDirectories() == tools);

    controller.onUiEvent(menuEvent(buildPackageItem));
    assert(ui.modals[packageDialogIdentifier]);
    assert(ui.dropdownChoice[packagePlatformIdentifier] == packageLinuxItem);
    assert(ui.visible[packageFormatControl("deb") ~ ".row"] && !ui.visible[packageFormatControl("msix") ~ ".row"]);
    assert(ui.enabled[packageFormatControl("deb")] && !ui.enabled[packageFormatControl("msix")]);
    assert(!ui.visible[packageFieldsIdentifier]);
    assert(ui.values[packageRebuildIdentifier] == 1);

    UiEvent platform;
    platform.kind = UiEventKind.dropdownSelectionChanged;
    platform.controlIdentifier = packagePlatformIdentifier;
    ui.dropdownChoice[packagePlatformIdentifier] = packageWindowsItem;
    controller.onUiEvent(platform);
    assert(!ui.visible[packageFormatControl("deb") ~ ".row"] && ui.visible[packageFormatControl("msix") ~ ".row"]);
    assert(ui.texts[packageFormatControl("msix") ~ ".hint"] == "Needs Windows");
    string logo = buildPath(root, "resources", "Logo.PNG");
    controller.onUiEvent(buttonEvent(packageFieldControl("assets") ~ ".browse"));
    auto logoSelector = ui.created[browseDialogIdentifier].modal.fileSelector;
    assert(logoSelector.acceptsFile("Logo.PNG") && !logoSelector.acceptsFile("notes.txt"));
    closeSelector(ui, controller, logo);
    assert(ui.texts[packageFieldControl("assets")] == logo);
    ui.dropdownChoice[packagePlatformIdentifier] = packageLinuxItem;
    controller.onUiEvent(platform);

    controller.onUiEvent(dialogEvent(packageDialogIdentifier));
    assert(ui.texts[packageErrorIdentifier].canFind("Choose at least one"));
    foreach (format; ["deb", "tar.gz"])
    {
        ui.values[packageFormatControl(format)] = 1;
        UiEvent checked;
        checked.kind = UiEventKind.checkboxChanged;
        checked.controlIdentifier = packageFormatControl(format);
        checked.value = 1;
        controller.onUiEvent(checked);
    }
    assert(ui.visible[packageFieldControl("maintainer") ~ ".row"]);
    assert(!ui.visible[packageFieldControl("rpmRelease") ~ ".row"]);
    ui.texts[packageFieldControl("maintainer")] = "Reef Dev";
    ui.texts[packageVersionIdentifier] = "2.1";
    controller.onUiEvent(dialogEvent(packageDialogIdentifier));
    assert(ui.texts[packageErrorIdentifier].canFind("Maintainer must look like"));
    assert(runner.started.length == 0);

    ui.texts[packageFieldControl("maintainer")] = "Reef Dev <reef@example.com>";
    ui.values[packageRebuildIdentifier] = 0;
    controller.onUiEvent(dialogEvent(packageDialogIdentifier));
    assert(ui.texts[packageErrorIdentifier].canFind("not been built"));
    ui.values[packageRebuildIdentifier] = 1;
    controller.onUiEvent(dialogEvent(packageDialogIdentifier));
    assert(!ui.modals[packageDialogIdentifier]);
    string output = buildPath(created, "dist");
    assert(runner.started == ["/bin/bluelavacli", "package", created, "--format", "deb", "--format", "tar.gz",
        "--output", output, "--tool-path", tools], runner.started.join(" "));
    JSONValue saved = parseJSON(readText(buildPath(created, "project.json")))["packaging"];
    assert(saved["maintainer"].str == "Reef Dev <reef@example.com>" && saved["formats"].array.length == 2);
    assert(saved["upgradeCode"].str.length == 36);
    assert(readProjectDetails(created).versionName == "2.1.0");

    runner.running = false;
    controller.buildFinished(1);
    assert(!ui.modals.get(packageDoneDialogIdentifier, false));
    controller.onUiEvent(menuEvent(buildPackageItem));
    assert(ui.values[packageFormatControl("deb")] == 1);
    controller.onUiEvent(dialogEvent(packageDialogIdentifier));
    controller.buildFinished(0);
    assert(ui.modals[packageDoneDialogIdentifier]);
    assert(ui.texts[packageDoneMessageIdentifier].canFind(".tar.gz saved in " ~ output));
    controller.onUiEvent(dialogEvent(packageDoneDialogIdentifier));
    assert(opened == output);

    // Exported projects leave finished packages behind.
    mkdirRecurse(output);
    write(buildPath(output, "old.deb"), "package");
    string exported = buildPath(root, "exported");
    ui.selectProject(created);
    controller.onUiEvent(buttonEvent(exportButtonIdentifier));
    ui.texts[exportDestinationIdentifier] = exported;
    controller.onUiEvent(dialogEvent(exportDialogIdentifier));
    assert(isFile(buildPath(exported, "project.json")) && !exists(buildPath(exported, "dist")));
}

// A child process reports its combined output and exit status through the event loop
unittest
{
    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_context_destroy(events);
    sulfur_event_loop* loop;
    assert(sulfur_event_loop_create(events, null, &loop) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_loop_destroy(loop);

    string output;
    int finishedStatus = int.min;
    auto process = new BuildProcess(loop, (const(char)[] text) { output ~= text; },
        (int status) { finishedStatus = status; });

    version (Windows)
    {
        string[] printing = ["cmd.exe", "/c", "echo one& echo two 1>&2& exit 3"];
        string[] waiting = ["ping.exe", "-n", "30", "127.0.0.1"];
        enum newline = "\r\n";
    }
    else
    {
        string[] printing = ["/bin/sh", "-c", "echo one; echo two 1>&2; exit 3"];
        string[] waiting = ["/bin/sh", "-c", "sleep 30"];
        enum newline = "\n";
    }

    string error;
    assert(process.start(printing, error), error);
    assert(process.isRunning());
    assert(!process.start(waiting, error));
    assert(error.canFind("already running"));
    for (int attempt = 0; attempt < 500 && finishedStatus == int.min; ++attempt)
    {
        assert(sulfur_event_loop_wait_timeout(loop, 10_000_000) == SULFUR_STATUS_SUCCESS);
    }
    assert(finishedStatus == 3);
    assert(!process.isRunning());
    assert(output.canFind("one") && output.canFind("two") && output.canFind(newline));

    finishedStatus = int.min;
    assert(!process.start(["/nonexistent/bluelavacli"], error));
    assert(error.canFind("unable to start"));
    assert(!process.isRunning());

    assert(process.start(waiting, error), error);
    process.cancel();
    assert(!process.isRunning());
    assert(finishedStatus == int.min);

    // Only a run that the Designer connects to has an input. Writing to one that ended does no harm.
    version (Posix)
    {
        assert(!process.sendLine("early"));
        output = null;
        assert(process.start(["/bin/sh", "-c", "read line; echo got $line", "--designer-link"], error), error);
        assert(process.sendLine("this"));
        for (int attempt = 0; attempt < 500 && finishedStatus == int.min; ++attempt)
        {
            assert(sulfur_event_loop_wait_timeout(loop, 10_000_000) == SULFUR_STATUS_SUCCESS);
            if (output.length != 0)
            {
                cast(void) process.sendLine("late");
            }
        }
        assert(finishedStatus == 0 && output == "got this\n", output);
        assert(!process.sendLine("later"));
    }

    auto unattached = new BuildProcess(null, (const(char)[] text) {}, (int status) {});
    assert(!unattached.start(waiting, error));
}

private void writeBareProject(string path, string identifier, string displayName, string buildRoot = "build")
{
    mkdirRecurse(buildPath(path, "project", "game"));
    write(buildPath(path, "project.json"),
        "{\n  \"projectIdentifier\": \"" ~ identifier ~ "\",\n  \"displayName\": \"" ~ displayName ~
        "\",\n  \"buildRoot\": \"" ~ buildRoot ~ "\",\n  \"bundleRoot\": \"bundle\"\n}\n");
    write(buildPath(path, "project", "game", "manifest.json"),
        "{\"identifier\":\"" ~ identifier ~ "\",\"title\":\"" ~ displayName ~ "\"}\n");
    write(buildPath(path, "project", "game", "notes.txt"), "keep");
    mkdirRecurse(buildPath(path, buildRoot));
    write(buildPath(path, buildRoot, "secret.txt"), "generated");
    mkdirRecurse(buildPath(path, "bundle"));
    write(buildPath(path, "bundle", "secret.txt"), "bundled");
}

private UiEvent buttonEvent(string identifier)
{
    UiEvent event;
    event.kind = UiEventKind.activated;
    event.controlIdentifier = identifier;
    return event;
}

private void pickAttachment(DesignerController controller, FakeUi ui, string query,
    string relationship = "", string name = "")
{
    controller.onUiEvent(buttonEvent(entityAdd));
    ui.texts[attachSearch] = query;
    UiEvent search;
    search.controlIdentifier = attachSearch;
    search.kind = UiEventKind.textChanged;
    controller.onUiEvent(search);
    assert(ui.itemsByControl[attachList].length, query);
    ui.texts[attachRelation] = relationship;
    ui.texts[attachName] = name;
    controller.onUiEvent(dialogEvent(attachDialog));
}

private UiEvent dialogEvent(string identifier)
{
    UiEvent event;
    event.kind = UiEventKind.modalResult;
    event.controlIdentifier = identifier;
    event.actionId = dialogAcceptAction;
    return event;
}

private UiEvent projectMenuEvent(ulong item)
{
    UiEvent event;
    event.kind = UiEventKind.dropdownAction;
    event.controlIdentifier = projectMenuIdentifier;
    event.itemId = item;
    return event;
}

// The project list, its saved directory, and create, import, export, move, and delete
unittest
{
    string root = scratchDirectory("projects");
    scope (exit) rmdirRecurse(root);
    string sdk = buildPath(root, "sdk");
    mkdirRecurse(buildPath(sdk, "nested", "down"));
    mkdirRecurse(buildPath(sdk, "designer"));
    mkdirRecurse(buildPath(sdk, "cli"));
    write(buildPath(sdk, "designer", "BUILD.bazel"), "");
    write(buildPath(sdk, "cli", "BUILD.bazel"), "");
    write(buildPath(sdk, "MODULE.bazel"), "module(\n    name = \"blue-lava\",\n)\n");
    assert(findBlueLavaRoot([buildPath(sdk, "nested", "down")]) == sdk);
    assert(findBlueLavaRoot([buildPath(rootName(root), "missing")]) is null);
    string installed = buildPath(root, "installed");
    mkdirRecurse(buildPath(installed, "share", "bluelava"));
    write(buildPath(installed, "share", "bluelava", "VERSION"), "0.26.1231");
    assert(findBlueLavaRoot([buildPath(installed, "bin")]) == installed);

    string previousConfig = environment.get("XDG_CONFIG_HOME", null);
    environment["XDG_CONFIG_HOME"] = root;
    scope (exit)
    {
        if (previousConfig is null)
        {
            environment.remove("XDG_CONFIG_HOME");
        }
        else
        {
            environment["XDG_CONFIG_HOME"] = previousConfig;
        }
    }
    assert(defaultDesignerSettingsPath() == buildPath(root, "blue-lava", "designer.json"));
    version (Windows)
    {
        // Programs started from the Start menu have neither XDG_CONFIG_HOME nor HOME.
        string previousHome = environment.get("HOME", null);
        string previousProfile = environment.get("USERPROFILE", null);
        environment.remove("XDG_CONFIG_HOME");
        environment.remove("HOME");
        environment["USERPROFILE"] = root;
        scope (exit)
        {
            if (previousHome !is null)
                environment["HOME"] = previousHome;
            if (previousProfile is null)
                environment.remove("USERPROFILE");
            else
                environment["USERPROFILE"] = previousProfile;
        }
        assert(defaultDesignerSettingsPath() == buildPath(root, ".config", "blue-lava", "designer.json"));
    }
    // Settings saved under the Builder's old name carry over once, and never overwrite new ones.
    mkdirRecurse(buildPath(root, "legacy"));
    write(buildPath(root, "legacy", "builder.json"), `{"old": true}`);
    adoptBuilderSettings(buildPath(root, "legacy", "designer.json"));
    assert(readText(buildPath(root, "legacy", "designer.json")) == `{"old": true}`);
    write(buildPath(root, "legacy", "builder.json"), `{"older": true}`);
    adoptBuilderSettings(buildPath(root, "legacy", "designer.json"));
    assert(readText(buildPath(root, "legacy", "designer.json")) == `{"old": true}`);

    string settings = buildPath(root, "settings.json");
    write(settings, "{");
    auto broken = new ProjectCatalog(settings, sdk);
    assert(broken.loadError().canFind("JSON"));
    assert(broken.usingDefaultProjectsDirectory());
    assert(broken.projectsDirectory() == buildPath(sdk, "projects"));

    auto projects = new ProjectCatalog(settings, sdk);
    string error;
    string created;
    assert(!projects.createProject("   ", null, null, created, error));
    assert(error.canFind("display name"));
    assert(!projects.createProject("!!!", null, null, created, error));
    assert(error.canFind("letter or number"));

    assert(projects.createProject("Tide Pool", null, null, created, error), error);
    assert(created == buildPath(sdk, "projects", "tide-pool"));
    assert(isFile(buildPath(created, "project.json")));
    assert(isDir(buildPath(created, "project", "game", "script")));
    assert(isFile(buildPath(created, "project", "game", "manifest.json")));
    JSONValue projectJson = parseJSON(readText(buildPath(created, "project.json")));
    assert(projectJson["projectIdentifier"].str == "tide-pool");
    assert(projectJson["displayName"].str == "Tide Pool");
    assert(projectJson["developmentTrustEnabled"].type == JSONType.false_);
    assert(!projects.openProjectPath().length);
    string listError;
    ProjectRecord[] listed = projects.listProjects(listError);
    assert(listError.length == 0);
    assert(listed.length == 1);
    assert(listed[0].displayName == "Tide Pool" && !listed[0].external && !listed[0].open);

    assert(!projects.createProject("Other", "tide-pool", null, created, error));
    assert(error.canFind("already exists"));

    string outside = buildPath(root, "outside");
    writeBareProject(outside, "outside", "Outside", "cooked");
    assert(projects.addProject(outside, error), error);
    assert(projects.isListed(outside));
    assert(!projects.addProject(outside, error));
    assert(error.canFind("already"));

    string otherRoot = buildPath(root, "other-projects");
    assert(projects.setProjectsDirectory(otherRoot, error), error);
    assert(projects.projectsDirectory() == otherRoot);
    assert(!projects.usingDefaultProjectsDirectory());
    assert(projects.isListed(outside));
    assert(!projects.isListed(created));

    string imported;
    assert(projects.importProject(outside, "copied", true, imported, error), error);
    assert(imported == buildPath(otherRoot, "copied"));
    assert(readText(buildPath(imported, "project", "game", "notes.txt")) == "keep");
    assert(!exists(buildPath(imported, "cooked")));
    assert(!exists(buildPath(imported, "bundle")));
    assert(projects.isListed(imported));

    string exported = buildPath(root, "exported");
    string exportResult;
    assert(projects.exportProject(imported, exported, exportResult, error), error);
    assert(exportResult == exported);
    assert(isFile(buildPath(exported, "project.json")));
    assert(!exists(buildPath(exported, "cooked")));
    assert(!projects.isListed(exported));

    assert(projects.open(imported, error), error);
    string moved = buildPath(root, "moved-copy");
    string moveResult;
    assert(projects.moveProject(imported, moved, moveResult, error), error);
    assert(moveResult == moved);
    assert(!exists(imported));
    assert(isProjectDirectory(moved));
    assert(projects.openProjectPath() == moved);
    assert(projects.isListed(moved));
    assert(projects.isListed(outside));

    assert(!projects.removeFromList(buildPath(otherRoot, "not-here"), error));
    assert(error.canFind("not in the list"));
    assert(projects.removeFromList(outside, error), error);
    assert(isProjectDirectory(outside));
    assert(!projects.isListed(outside));

    assert(projects.deleteProject(moved, error), error);
    assert(!exists(moved));
    assert(!projects.isListed(moved));
    assert(projects.openProjectPath().length == 0);

    auto restored = new ProjectCatalog(settings, sdk);
    assert(restored.loadError().length == 0);
    assert(restored.projectsDirectory() == otherRoot);
    assert(!restored.isListed(outside));
    assert(restored.openProjectPath().length == 0);

    assert(restored.setProjectsDirectory("", error), error);
    assert(restored.usingDefaultProjectsDirectory());
    assert(restored.projectsDirectory() == buildPath(sdk, "projects"));
    assert(restored.isListed(buildPath(sdk, "projects", "tide-pool")));
}

unittest
{
    string root = scratchDirectory("open-new-add");
    scope (exit) rmdirRecurse(root);
    string settings = buildPath(root, "settings.json");
    write(settings, "{}");
    auto projects = new ProjectCatalog(settings, root);
    assert(projects.openProjectOnNewAdd());
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(projectMenuEvent(projectNewItem));
    ui.texts[newNameIdentifier] = "First";
    controller.onUiEvent(dialogEvent(newDialogIdentifier));
    string first = projects.openProjectPath();
    assert(first.length);
    UiEvent toggle;
    toggle.kind = UiEventKind.checkboxChanged;
    toggle.controlIdentifier = openProjectOnNewAddIdentifier;
    toggle.value = 0;
    controller.onUiEvent(toggle);
    assert(!(new ProjectCatalog(settings, root)).openProjectOnNewAdd());

    controller.onUiEvent(projectMenuEvent(projectNewItem));
    ui.texts[newNameIdentifier] = "Second";
    controller.onUiEvent(dialogEvent(newDialogIdentifier));
    assert(projects.isListed(buildPath(root, "projects", "second")));
    assert(projects.openProjectPath() == first);
    string outside = buildPath(root, "dock");
    writeBareProject(outside, "dock", "Dock", "cooked");
    controller.onUiEvent(projectMenuEvent(projectAddItem));
    closeSelector(ui, controller, outside);
    assert(projects.isListed(outside));
    assert(projects.openProjectPath() == first);
    toggle.value = 1;
    controller.onUiEvent(toggle);
    assert((new ProjectCatalog(settings, root)).openProjectOnNewAdd());
}

// Project commands in the window update the list and the open project used by Build bundle
unittest
{
    string root = scratchDirectory("project-ui");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new DesignerController(ui, runner, "/bin/bluelavacli", projects);
    controller.startup(null);
    assert(ui.texts[projectsDirectoryIdentifier].canFind(buildPath(root, "projects")));
    assert(ui.texts[openProjectIdentifier] == noOpenProject);
    assert(ui.itemOrder.length == 0);

    controller.onUiEvent(projectMenuEvent(projectNewItem));
    assert(ui.modals[newDialogIdentifier]);
    ui.texts[newNameIdentifier] = "Harbor";
    controller.onUiEvent(dialogEvent(newDialogIdentifier));
    assert(!ui.modals[newDialogIdentifier]);
    string created = buildPath(root, "projects", "harbor");
    assert(isFile(buildPath(created, "project", "game", "manifest.json")));
    assert(ui.itemsByControl[projectListIdentifier].length == 1);
    assert(ui.texts[statusIdentifier].canFind("Created harbor and opened it."));
    assert(projects.openProjectPath() == created);

    ui.selectProject(created);
    UiEvent opened;
    opened.kind = UiEventKind.collectionActivated;
    opened.controlIdentifier = projectListIdentifier;
    opened.itemId = ui.selected[0];
    controller.onUiEvent(opened);
    assert(projects.openProjectPath() == created);
    assert(ui.texts[openProjectIdentifier].canFind("Harbor"));
    assert(ui.items[ui.itemsByControl[projectListIdentifier][0]].text.canFind("(open)"));
    ulong[] composed = ui.itemsByControl[modelerHierarchyIdentifier];
    assert(composed.length != 0 && ui.items[composed[0]].text == "Manifest: Harbor");
    UiEvent modelerSelection;
    modelerSelection.kind = UiEventKind.collectionSelectionChanged;
    modelerSelection.controlIdentifier = modelerHierarchyIdentifier;
    modelerSelection.itemId = composed[0];
    controller.onUiEvent(modelerSelection);
    assert(ui.texts[modelerSelectionIdentifier] == "Manifest: Harbor");
    assert(ui.texts[modelerDetailsIdentifier].canFind("Identifier: harbor"));

    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(runner.started.length >= 3 && runner.started[2] == created);
    runner.running = false;
    runner.started = null;

    string outside = buildPath(root, "dock");
    writeBareProject(outside, "dock", "Dock", "cooked");
    controller.onUiEvent(projectMenuEvent(projectAddItem));
    assert(ui.modals[browseDialogIdentifier]);
    auto add = ui.created[browseDialogIdentifier].modal.fileSelector;
    assert(add.mode == UiFileSelectorMode.directory);
    assert(add.initialDirectory == projects.projectsDirectory());
    closeSelector(ui, controller, null);
    assert(!projects.isListed(outside));
    assert(projects.openProjectPath() == created);

    controller.onUiEvent(projectMenuEvent(projectAddItem));
    closeSelector(ui, controller, root);
    assert(ui.texts[statusIdentifier].canFind("not a Blue Lava project"));
    assert(!projects.isListed(root));

    controller.onUiEvent(projectMenuEvent(projectAddItem));
    closeSelector(ui, controller, outside);
    assert(projects.isListed(outside));
    assert(projects.openProjectPath() == outside);
    assert(ui.texts[statusIdentifier].canFind("Added dock and opened it."));
    ui.selectProject(created);
    opened.itemId = ui.selected[0];
    controller.onUiEvent(opened);
    controller.onUiEvent(projectMenuEvent(projectAddItem));
    closeSelector(ui, controller, outside);
    assert(ui.texts[statusIdentifier].canFind("already in the list"));
    assert(ui.itemsByControl[projectListIdentifier].length == 2);

    string otherRoot = buildPath(root, "elsewhere");
    controller.onUiEvent(projectMenuEvent(projectDirectoryItem));
    ui.texts[directoryPathIdentifier] = otherRoot;
    controller.onUiEvent(dialogEvent(directoryDialogIdentifier));
    assert(projects.projectsDirectory() == otherRoot);
    assert(projects.isListed(outside));
    assert(projects.isListed(created));
    assert(ui.texts[projectsDirectoryIdentifier].canFind(otherRoot));

    controller.onUiEvent(projectMenuEvent(projectImportItem));
    ui.texts[importSourceIdentifier] = outside;
    ui.texts[importDirectoryIdentifier] = "dock-copy";
    controller.onUiEvent(dialogEvent(importDialogIdentifier));
    string imported = buildPath(otherRoot, "dock-copy");
    assert(readText(buildPath(imported, "project", "game", "notes.txt")) == "keep");
    assert(!exists(buildPath(imported, "cooked")));
    assert(projects.isListed(imported));

    ui.selectProject(imported);
    string exported = buildPath(root, "dock-export");
    controller.onUiEvent(buttonEvent(exportButtonIdentifier));
    ui.texts[exportDestinationIdentifier] = exported;
    controller.onUiEvent(dialogEvent(exportDialogIdentifier));
    assert(isFile(buildPath(exported, "project.json")));
    assert(!exists(buildPath(exported, "cooked")));
    assert(!projects.isListed(exported));

    ui.selectProject(outside);
    string moved = buildPath(root, "dock-moved");
    controller.onUiEvent(buttonEvent(moveButtonIdentifier));
    ui.texts[moveDestinationIdentifier] = moved;
    controller.onUiEvent(dialogEvent(moveDialogIdentifier));
    assert(!exists(outside));
    assert(isProjectDirectory(moved));
    assert(projects.isListed(moved));
    assert(projects.openProjectPath() == created);

    runner.running = true;
    ui.selectProject(moved);
    controller.onUiEvent(buttonEvent(deleteButtonIdentifier));
    assert(ui.texts[statusIdentifier].canFind("Wait for the build"));
    assert(exists(moved));
    runner.running = false;

    controller.onUiEvent(buttonEvent(deleteButtonIdentifier));
    assert(ui.modals[deleteDialogIdentifier]);
    assert(ui.texts[deleteMessageIdentifier].canFind(moved));
    controller.onUiEvent(dialogEvent(deleteDialogIdentifier));
    assert(!exists(moved));
    assert(!projects.isListed(moved));

    controller.onUiEvent(projectMenuEvent(projectAddItem));
    closeSelector(ui, controller, exported);
    ui.selectProject(exported);
    controller.onUiEvent(buttonEvent(removeButtonIdentifier));
    assert(isProjectDirectory(exported));
    assert(!projects.isListed(exported));

    ui.selectProject(imported);
    controller.onUiEvent(buttonEvent(removeButtonIdentifier));
    assert(ui.texts[statusIdentifier].canFind("projects directory"));
    assert(projects.isListed(imported));

    ui.selectProject(imported);
    UiEvent activated;
    activated.kind = UiEventKind.collectionActivated;
    activated.controlIdentifier = projectListIdentifier;
    activated.itemId = ui.selected[0];
    controller.onUiEvent(activated);
    assert(projects.openProjectPath() == imported);
    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(runner.started[2] == imported);

    string commandLine = buildPath(root, "cli-project");
    writeBareProject(commandLine, "cli", "From CLI");
    auto ui2 = new FakeUi();
    auto catalog = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto controller2 = new DesignerController(ui2, new FakeRunner(), "/bin/bluelavacli", catalog);
    controller2.startup(commandLine);
    assert(catalog.openProjectPath() == commandLine);
    assert(catalog.isListed(commandLine));
    assert(ui2.texts[openProjectIdentifier].canFind("From CLI"));

    controller2.startup(buildPath(root, "not-a-project"));
    assert(ui2.texts[statusIdentifier].canFind("not a Blue Lava project"));
}

// Clone starts a fresh project from a project's artwork and audio, which its pickers then use in place
unittest
{
    string root = scratchDirectory("clone");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    string source;
    assert(projects.createProject("Trench", null, null, source, error), error);
    string game = buildPath(source, "project", "game");
    string clone;
    size_t copied;
    assert(!projects.cloneProject(source, "Empty", null, null, clone, copied, error));
    assert(error.canFind("no artwork"));
    assert(!exists(buildPath(root, "projects", "empty")));

    string[] kept = ["asset/icon.png", "asset/backgrounds/sea floor.svg", "asset/licenses/art.txt",
        "audio/sonar.wav", "audio/creatures/whale.wav", "font/ocean.ttf", "video/intro.webm"];
    foreach (index, file; kept)
    {
        mkdirRecurse(dirName(buildPath(game, file)));
        write(buildPath(game, file), [ubyte(0), ubyte(255), ubyte(13), ubyte(10), cast(ubyte) index]);
    }
    string artwork = `<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><circle r="4"/></svg>`;
    write(buildPath(game, "asset", "backgrounds", "sea floor.svg"), artwork);
    write(buildPath(game, "manifest.json"), `{"identifier":"trench","title":"Trench","version":"3.1.0",
        "icon":"content://@asset:icon.png","scripts":["@script:game"],"startupDomains":[{"identifier":"sea"}],
        "startupInterfaces":[{"interfaceIdentifier":"content://@ui:menu"}]}`);
    string[] dropped = ["ui/menu.json", "script/game.js", "script/game.json", "scene/sub.glb", "prefab/sub.json",
        "input/keys.json", "configuration/game-defaults.json"];
    foreach (file; dropped)
    {
        write(buildPath(game, file), "{}");
    }
    mkdirRecurse(buildPath(source, "build"));
    write(buildPath(source, "build", "cooked.bin"), "generated");
    mkdirRecurse(buildPath(source, "bundle"));
    write(buildPath(source, "bundle", "trench"), "bundled");

    ubyte[][string] contents(string directory)
    {
        ubyte[][string] files;
        foreach (entry; dirEntries(directory, SpanMode.depth))
        {
            if (entry.isFile)
            {
                files[entry.name[directory.length + 1 .. $].replace("\\", "/")] = cast(ubyte[]) read(entry.name);
            }
        }
        return files;
    }

    auto original = contents(source);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    assert(!ui.enabled[cloneButtonIdentifier]);
    ui.selectProject(source);
    controller.onUiEvent(buttonEvent(cloneButtonIdentifier));
    assert(ui.modals[cloneDialogIdentifier]);
    assert(ui.texts[cloneMessageIdentifier].canFind("video of Trench"));
    assert(ui.texts[cloneNameIdentifier] == "Trench clone");
    ui.texts[cloneNameIdentifier] = "Trench";
    controller.onUiEvent(dialogEvent(cloneDialogIdentifier));
    assert(ui.modals[cloneDialogIdentifier] && ui.texts[cloneErrorIdentifier].canFind("already exists"));
    ui.texts[cloneNameIdentifier] = "Reef";
    ui.texts[cloneLocationIdentifier] = game;
    controller.onUiEvent(dialogEvent(cloneDialogIdentifier));
    assert(ui.modals[cloneDialogIdentifier] && ui.texts[cloneErrorIdentifier].canFind("inside the project"));
    ui.texts[cloneLocationIdentifier] = "";
    controller.onUiEvent(dialogEvent(cloneDialogIdentifier));
    assert(!ui.modals[cloneDialogIdentifier], ui.texts[cloneErrorIdentifier]);
    assert(ui.texts[statusIdentifier] == "Cloned Trench to reef with 7 files.");
    clone = buildPath(root, "projects", "reef");
    assert(projects.isListed(clone) && projects.openProjectPath().length == 0);
    assert(contents(source) == original);

    auto files = contents(clone);
    assert(files.length == kept.length + 2);
    foreach (file; kept)
    {
        assert(files["project/game/" ~ file] == original["project/game/" ~ file], file);
    }
    string clonedGame = buildPath(clone, "project", "game");
    auto manifest = parseJSON(readText(buildPath(clonedGame, "manifest.json")));
    assert(manifest["identifier"].str == "reef" && manifest["title"].str == "Reef");
    assert(manifest["version"].str == "1.0.0");
    foreach (key; ["icon", "scripts", "startupDomains", "startupInterfaces"])
    {
        assert(key !in manifest, key);
    }
    assert(manifest["optionalCapabilities"].array == [JSONValue("bluelava.audio")]);

    auto menu = InterfaceDocument.create(clonedGame, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1, error);
    assert(menu.save(error), error);
    files = contents(clone);
    assert(projects.open(clone, error), error);
    ui = new FakeUi();
    controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(projectIconBrowseIdentifier));
    closeSelector(ui, controller, buildPath(clonedGame, "asset", "icon.png"));
    assert(ui.texts[projectIconIdentifier] == "content://@asset:icon.png");
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    controller.onUiEvent(buttonEvent(designerChooseBackgroundIdentifier));
    auto picker = ui.created[browseDialogIdentifier].modal.fileSelector;
    assert(picker.initialDirectory == buildPath(clonedGame, "asset"));
    closeSelector(ui, controller, buildPath(clonedGame, "asset", "backgrounds", "sea floor.svg"));
    assert(controller.openInterface().background() == "content://@asset:backgrounds/sea floor.svg");
    // Saving the previously unowned screen adds its prefab, without duplicating the artwork.
    assert(contents(clone).length == files.length + 1);
    controller.canvasSelected(1);
    size_t playSound = ui.dropdownLabels[buttonActionField].countUntil("Play sound…");
    UiEvent action;
    action.kind = UiEventKind.dropdownSelectionChanged;
    action.controlIdentifier = buttonActionField;
    action.itemId = playSound + 1;
    controller.onUiEvent(action);
    assert(ui.dropdownLabels[buttonActionTargetField] == ["creatures/whale.wav", "sonar.wav"]);

    version (Posix)
    {
        import std.file : symlink;

        symlink(buildPath(game, "video"), buildPath(game, "asset", "linked"));
        assert(!projects.cloneProject(source, "Linked", null, null, clone, copied, error));
        assert(error.canFind("linked folder"));
        assert(!exists(buildPath(root, "projects", "linked")));
    }
}

// Script languages and the Script Editor page
unittest
{
    ScriptSyntax typescript;
    assert(languageForPath("widget.tsx", typescript) && typescript.id == "typescript");
    assert(typescript.compilesToWasm && typescript.embedAdapter.length == 0);
    ScriptSyntax javascript;
    assert(languageForPath("game.js", javascript) && javascript.embedAdapter == "javascript");
    ScriptSyntax python;
    assert(languageForPath("ai.py", python) && python.embedAdapter == "python" && !python.compilesToWasm);
    ScriptSyntax webassembly;
    assert(languageById("webassembly", webassembly) && webassembly.embedAdapter == "webassembly");
    ScriptSyntax shell;
    assert(languageForPath("project/game/script/src/build.sh", shell) && shell.id == "shell");
    ScriptSyntax batch;
    assert(languageForPath("project/game/script/src/build.bat", batch) && batch.id == "batch");
    ScriptSyntax powershell;
    assert(languageForPath("project/game/script/src/build.ps1", powershell) && powershell.id == "powershell");
    ScriptSyntax x3d;
    assert(languageForPath("scene/Room.X3D", x3d) && x3d.id == "x3d");
    ScriptSyntax java;
    assert(languageForPath("Rules.java", java) && java.id == "java");
    ScriptSyntax unknown;
    assert(!languageForPath("notes.txt", unknown));
    assert(scriptLanguageSummary(typescript, null) == "Language: TypeScript. Line comment: //.");
    assert(scriptLanguageSummary(typescript, scriptBuildScript).canFind(scriptBuildScript));
    assert(!scriptLanguageSummary(python, scriptBuildScript).canFind(scriptBuildScript));
    assert(scriptLanguageSummary(x3d, null).canFind("<!-- -->"));

    ScriptSyntax dlanguage;
    assert(languageById("d", dlanguage));
    ScriptToken[] tokens = tokenize(dlanguage, "void start() // note\n{ return \"go\"; }\n");
    bool sawKeyword;
    bool sawComment;
    bool sawString;
    foreach (token; tokens)
    {
        if (token.kind == ScriptToken.Kind.keyword && token.text == "return")
        {
            sawKeyword = true;
        }
        if (token.kind == ScriptToken.Kind.comment && token.text.canFind("note"))
        {
            sawComment = true;
        }
        if (token.kind == ScriptToken.Kind.stringLiteral && token.text == "\"go\"")
        {
            sawString = true;
        }
    }
    assert(sawKeyword && sawComment && sawString);
    ScriptToken[] typed = tokenize(dlanguage, "int count = 42; Vector3 v;");
    assert(typed[0].kind == ScriptToken.Kind.typeName && typed[0].text == "int");
    bool sawNumber;
    bool sawUserType;
    size_t covered;
    foreach (token; typed)
    {
        sawNumber |= token.kind == ScriptToken.Kind.number && token.text == "42";
        sawUserType |= token.kind == ScriptToken.Kind.typeName && token.text == "Vector3";
        covered += token.text.length;
    }
    assert(sawNumber && sawUserType && covered == "int count = 42; Vector3 v;".length);
    ScriptToken[] shellTokens = tokenize(shell, "PATH=1");
    assert(shellTokens[0].kind == ScriptToken.Kind.other);
    UiColor keywordColor;
    assert(scriptTokenColor(ScriptToken.Kind.keyword, keywordColor));
    assert(!scriptTokenColor(ScriptToken.Kind.other, keywordColor));

    string root = scratchDirectory("scripts");
    string project = buildPath(root, "demo");
    writeBareProject(project, "demo", "Demo");
    mkdirRecurse(buildPath(project, "project", "game", "script", "src"));
    write(buildPath(project, scriptBuildScript), "#!/bin/bash\n");
    write(buildPath(project, "project", "game", "script", "src", "start.d"), "module start;\nvoid start() {}\n");
    mkdirRecurse(buildPath(project, "project", "game", "scene"));
    write(buildPath(project, "project", "game", "scene", "room.x3d"), "<X3D></X3D>\n");
    write(buildPath(project, "project", "game", "script", "src", "out.wasm"), "\0\0");

    FoundScript[] found = findProjectScripts(project);
    bool sawBuild;
    bool sawD;
    bool sawScene;
    bool sawWasm;
    foreach (script; found)
    {
        if (script.buildScript)
        {
            sawBuild = true;
        }
        if (script.languageId == "d")
        {
            sawD = true;
        }
        if (script.embeddedDocument)
        {
            sawScene = true;
        }
        if (script.languageId == "webassembly")
        {
            sawWasm = true;
        }
    }
    assert(sawBuild && sawD && sawScene && sawWasm);

    auto ui = new FakeUi();
    auto catalog = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", catalog);
    controller.startup(project);
    assert(scriptDetailsIdentifier !in ui.texts);
    assert(scriptEditorIdentifier !in ui.texts);
    assert(ui.texts[scriptPolicyIdentifier].canFind("sandboxed"));

    ulong scriptId;
    ulong sceneId;
    foreach (id, item; ui.items)
    {
        if (item.text.canFind("start.d"))
        {
            scriptId = id;
        }
        if (item.text.canFind("room.x3d"))
        {
            sceneId = id;
        }
    }
    assert(scriptId != 0 && sceneId != 0);
    UiEvent opened;
    opened.kind = UiEventKind.collectionActivated;
    opened.controlIdentifier = scriptListIdentifier;
    opened.itemId = scriptId;
    controller.onUiEvent(opened);
    assert(ui.texts[scriptEditorIdentifier].canFind("module start"));
    auto highlighted = ui.textRanges[scriptEditorIdentifier];
    assert(highlighted.length != 0);
    assert(highlighted[0].offset == 0 && highlighted[0].length == "module".length);
    ui.texts[scriptEditorIdentifier] = "// edited\n";
    UiEvent edited;
    edited.kind = UiEventKind.textChanged;
    edited.controlIdentifier = scriptEditorIdentifier;
    controller.onUiEvent(edited);
    assert(ui.textRanges[scriptEditorIdentifier].length == 1 &&
        ui.textRanges[scriptEditorIdentifier][0].length == "// edited".length);
    assert(ui.texts[scriptDetailsIdentifier].canFind("Language: D."));
    assert(ui.texts[scriptDetailsIdentifier].canFind(scriptBuildScript));
    assert(ui.chosenTab == scriptTrustGameTabIdentifier);
    assert(ui.texts[scriptTrustContextIdentifier].canFind("WASM"));

    opened.itemId = sceneId;
    controller.onUiEvent(opened);
    assert(ui.texts[scriptDetailsIdentifier].canFind("Language: X3D."));
    assert(ui.chosenTab == scriptTrustEmbeddedTabIdentifier);
    assert(ui.texts[scriptTrustContextIdentifier].canFind("Embedded / X3D"));

    // Switching back restores the unsaved buffer. Selection motion alone adds no edit.
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));
    opened.itemId = scriptId;
    controller.onUiEvent(opened);
    assert(ui.texts[scriptEditorIdentifier] == "// edited\n");
    ui.fieldEdits[scriptEditorIdentifier] = UiTextEdit.paste;
    void sendScriptEvent(UiEventKind kind, string identifier, ulong item = 0)
    {
        UiEvent event;
        event.kind = kind;
        event.controlIdentifier = identifier;
        event.control = ui.findControl(identifier);
        event.itemId = item;
        controller.onUiEvent(event);
    }
    sendScriptEvent(UiEventKind.focusGained, scriptEditorIdentifier);
    void changeText(string text, size_t anchor, size_t caret)
    {
        ui.texts[scriptEditorIdentifier] = text;
        ui.textSelections[scriptEditorIdentifier] = [anchor, caret];
        controller.onUiEvent(edited);
    }
    changeText("abc", 3, 3);
    ui.textSelections[scriptEditorIdentifier] = [3, 1];
    sendScriptEvent(UiEventKind.textSelectionChanged, scriptEditorIdentifier);
    changeText("aPasted", 7, 7);
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));
    assert(!ui.enabled[scriptSaveIdentifier]);
    changeText("a", 1, 1);
    sendScriptEvent(UiEventKind.focusLost, scriptEditorIdentifier);
    sendScriptEvent(UiEventKind.focusGained, editMenuIdentifier);
    assert(ui.dropdownEnabled[editMenuIdentifier] == ["Undo", "Paste"]);
    sendScriptEvent(UiEventKind.dropdownAction, editMenuIdentifier, editUndoItem);
    assert(ui.texts[scriptEditorIdentifier] == "aPasted" && !ui.enabled[scriptSaveIdentifier]);
    assert(ui.textSelections[scriptEditorIdentifier] == [7, 7]);
    InputActionState key;
    key.phase = InputActionPhase.pressed;
    key.action = "designer.edit.undo";
    sendScriptEvent(UiEventKind.focusGained, scriptEditorIdentifier);
    controller.onInputAction(key);
    assert(ui.texts[scriptEditorIdentifier] == "abc" && ui.enabled[scriptSaveIdentifier]);
    assert(ui.textSelections[scriptEditorIdentifier] == [3, 1]);
    assert(readText(buildPath(project, "project", "game", "script", "src", "start.d")) == "aPasted");
    sendScriptEvent(UiEventKind.focusGained, editMenuIdentifier);
    assert(ui.dropdownEnabled[editMenuIdentifier] == ["Undo", "Redo", "Paste"]);
    sendScriptEvent(UiEventKind.dropdownAction, editMenuIdentifier, editRedoItem);
    assert(!ui.enabled[scriptSaveIdentifier]);
    changeText("branch", 6, 6);
    assert(!controller.redo());
    opened.itemId = sceneId;
    controller.onUiEvent(opened);
    assert(!controller.undo());
    opened.itemId = scriptId;
    controller.onUiEvent(opened);
    assert(ui.texts[scriptEditorIdentifier] == "branch" && controller.undo());
    assert(ui.texts[scriptEditorIdentifier] == "aPasted");
    ui.fieldEdits[scriptHandlerNameIdentifier] = UiTextEdit.paste;
    sendScriptEvent(UiEventKind.focusGained, scriptHandlerNameIdentifier);
    key.action = "designer.edit.redo";
    controller.onInputAction(key);
    assert(ui.texts[scriptEditorIdentifier] == "aPasted");

    sendScriptEvent(UiEventKind.focusGained, scriptEditorIdentifier);
    controller.onInputAction(key);
    assert(ui.texts[scriptEditorIdentifier] == "branch");

    // New Script flow from an empty project: validate, refuse overwrite, create, edit, save, reopen.
    string emptyRoot = scratchDirectory("empty-script-project");
    scope (exit) rmdirRecurse(emptyRoot);
    string emptyProject = buildPath(emptyRoot, "fresh");
    writeBareProject(emptyProject, "fresh", "Fresh");
    auto emptyCatalog = new ProjectCatalog(buildPath(emptyRoot, "settings.json"), emptyRoot);
    auto emptyUi = new FakeUi();
    auto emptyController = new DesignerController(emptyUi, new FakeRunner(), "/bin/bluelavacli", emptyCatalog);
    emptyController.startup(emptyProject);
    emptyController.onUiEvent(buttonEvent(moduleScriptIdentifier));
    emptyController.onUiEvent(buttonEvent(flowScriptsIdentifier));
    assert(emptyUi.enabled[scriptNewIdentifier]);
    assert(!emptyUi.enabled.get(scriptSaveIdentifier, false));
    auto rootDesc = designerInterface();
    assert(findDescription(rootDesc, scriptListIdentifier).collection.emptyText.canFind("New script"));

    // Open New Script dialog and test validation failures.
    emptyController.onUiEvent(buttonEvent(scriptNewIdentifier));
    assert(emptyUi.modals[scriptNewDialogIdentifier]);
    assert(emptyUi.texts[scriptNewLocationIdentifier] == defaultScriptFolder);
    emptyUi.dropdownChoice[scriptNewLanguageIdentifier] = 1; // JavaScript

    void tryInvalidScript(string badName, string badLocation)
    {
        emptyUi.texts[scriptNewNameIdentifier] = badName;
        emptyUi.texts[scriptNewLocationIdentifier] = badLocation;
        emptyController.onUiEvent(dialogEvent(scriptNewDialogIdentifier));
        assert(emptyUi.modals[scriptNewDialogIdentifier]);
        assert(emptyUi.texts[scriptNewErrorIdentifier].length != 0);
    }

    tryInvalidScript("", defaultScriptFolder);
    tryInvalidScript("../escape", defaultScriptFolder);
    tryInvalidScript("bad name!", defaultScriptFolder);
    tryInvalidScript("player.py", defaultScriptFolder);
    tryInvalidScript("player", "project/game/ui");
    tryInvalidScript("player", "../outside");

    // Create player.js in project/game/script.
    emptyUi.texts[scriptNewNameIdentifier] = "player";
    emptyUi.texts[scriptNewLocationIdentifier] = defaultScriptFolder;
    emptyController.onUiEvent(dialogEvent(scriptNewDialogIdentifier));
    assert(!emptyUi.modals[scriptNewDialogIdentifier]);
    string playerPath = buildPath(emptyProject, "project", "game", "script", "player.js");
    assert(exists(playerPath) && readText(playerPath).canFind("function on_init(domain, entity, deltaNs)"));
    assert(emptyUi.texts[scriptEditorIdentifier].canFind("function on_init(domain, entity, deltaNs)"));
    assert(!emptyUi.enabled[scriptSaveIdentifier]);
    assert(emptyUi.texts[scriptRegistrationIdentifier].canFind("player.json"));
    assert(emptyUi.texts[scriptRegistrationIdentifier].canFind("manifest.json"));
    assert(emptyUi.texts[scriptRegistrationIdentifier].canFind("JavaScript"));

    // Refuse overwriting an existing file.
    emptyController.onUiEvent(buttonEvent(scriptNewIdentifier));
    emptyUi.texts[scriptNewNameIdentifier] = "player";
    emptyUi.texts[scriptNewLocationIdentifier] = defaultScriptFolder;
    emptyController.onUiEvent(dialogEvent(scriptNewDialogIdentifier));
    assert(emptyUi.modals[scriptNewDialogIdentifier]);
    assert(emptyUi.texts[scriptNewErrorIdentifier].canFind("already exists"));
    assert(readText(playerPath).canFind("function on_init(domain, entity, deltaNs)"));
    emptyUi.modals[scriptNewDialogIdentifier] = false;

    // Edit and save the script.
    emptyUi.texts[scriptEditorIdentifier] = "// saved edit\nfunction on_init() { return 1; }\n";
    UiEvent scriptEdit;
    scriptEdit.kind = UiEventKind.textChanged;
    scriptEdit.controlIdentifier = scriptEditorIdentifier;
    emptyController.onUiEvent(scriptEdit);
    assert(emptyUi.enabled[scriptSaveIdentifier]);
    emptyController.onUiEvent(buttonEvent(scriptSaveIdentifier));
    assert(!emptyUi.enabled[scriptSaveIdentifier]);
    assert(readText(playerPath) == "// saved edit\nfunction on_init() { return 1; }\n");

    // Create a Python script in a subfolder and a D script (Wasm guidance).
    FoundScript pyScript;
    string createError;
    assert(createProjectScript(emptyProject, "enemy", "project/game/script/actors", "python",
        pyScript, createError), createError);
    assert(exists(pyScript.path) && readText(pyScript.path).canFind("def on_init(domain, entity, delta_ns):"));
    assert(readText(pyScript.path).canFind("def on_update(domain, entity, delta_ns):"));
    ScriptSyntax javaTemplateLang;
    assert(languageById("java", javaTemplateLang));
    FoundScript javaScript;
    assert(createProjectScript(emptyProject, "my-fish", "project/game/script/src", "java",
        javaScript, createError), createError);
    import std.path : baseName;
    assert(baseName(javaScript.path) == "MyFish.java");
    string javaSource = readText(javaScript.path);
    assert(javaSource.canFind("public class MyFish"));
    assert(javaSource.canFind("public static void on_init(long domain, long entity, long deltaNs)"));
    assert(javaSource.canFind("public static void on_update(long domain, long entity, long deltaNs)"));
    assert(javaSource.canFind("double dt = deltaNs / 1e9;"));
    assert(javaSource.canFind("Descriptor entryPoints:"));
    ScriptSyntax tsTemplateLang;
    assert(languageById("typescript", tsTemplateLang));
    assert(scriptTemplate(tsTemplateLang, "dive").canFind("on_update(domain: number | bigint, entity: number | bigint, deltaNs: number | bigint)"));
    ScriptSyntax dLang;
    assert(languageById("d", dLang));
    FoundScript dScript;
    assert(createProjectScript(emptyProject, "physics", "project/game/script/src", "d",
        dScript, createError), createError);
    assert(readText(dScript.path).canFind("void on_init(long domain, long entity, long deltaNs)"));
    assert(readText(dScript.path).canFind("void on_update(long domain, long entity, long deltaNs)"));
    assert(scriptRegistrationGuidance(dScript, dLang).canFind("WebAssembly"));

    // Reopen the project and verify the edited script reopens with its saved contents.
    auto reopenedUi = new FakeUi();
    auto reopenedCatalog = new ProjectCatalog(buildPath(emptyRoot, "settings.json"), emptyRoot);
    auto reopenedController = new DesignerController(reopenedUi, new FakeRunner(), "/bin/bluelavacli",
        reopenedCatalog);
    reopenedController.startup(emptyProject);
    ulong playerId;
    foreach (id, item; reopenedUi.items)
    {
        if (item.text.canFind("player.js"))
        {
            playerId = id;
        }
    }
    assert(playerId != 0);
    UiEvent reopenEv;
    reopenEv.kind = UiEventKind.collectionActivated;
    reopenEv.controlIdentifier = scriptListIdentifier;
    reopenEv.itemId = playerId;
    reopenedController.onUiEvent(reopenEv);
    assert(reopenedUi.texts[scriptEditorIdentifier] == "// saved edit\nfunction on_init() { return 1; }\n");

    // Without an interface file the palette only explains what is missing.
    controller.onUiEvent(buttonEvent(designerToolPrefix ~ "button"));
    assert(controller.openInterface() is null);
    assert(ui.texts[designerCanvasStatusIdentifier].canFind("New"));

    // Mods tab exposes sandbox tier, filesystem, network, native modules, shaders, and host APIs
    // (no per-mod override controls), and persists them in user settings.
    UiEvent modFilesystem;
    modFilesystem.kind = UiEventKind.dropdownSelectionChanged;
    modFilesystem.controlIdentifier = scriptModFilesystemIdentifier;
    modFilesystem.itemId = scriptModFilesystemDataDir;
    controller.onUiEvent(modFilesystem);
    assert(ui.texts[scriptPolicyIdentifier].canFind("filesystem: mod data dir"));
    modFilesystem.itemId = scriptModFilesystemReadOnly;
    controller.onUiEvent(modFilesystem);
    assert(ui.texts[scriptPolicyIdentifier].canFind("filesystem: read-only"));

    UiEvent modToggle;
    modToggle.kind = UiEventKind.checkboxChanged;
    modToggle.value = 1;
    modToggle.controlIdentifier = scriptModNetworkIdentifier;
    controller.onUiEvent(modToggle);
    modToggle.controlIdentifier = scriptModApiSceneIdentifier;
    controller.onUiEvent(modToggle);
    modToggle.controlIdentifier = scriptModApiAudioIdentifier;
    controller.onUiEvent(modToggle);
    assert(ui.texts[scriptPolicyIdentifier].canFind("network allowed"));
    assert(ui.texts[scriptPolicyIdentifier].canFind("APIs: Scene, Audio"));

    auto reloadedModsCatalog = new ProjectCatalog(buildPath(root, "settings.json"), root);
    ProjectScriptPolicy reloadedPolicy;
    reloadedModsCatalog.loadUserScriptTrust(project, reloadedPolicy);
    assert(reloadedPolicy.modFilesystem == ModFilesystemAccess.readOnly);
    assert(reloadedPolicy.modNetwork);
    assert(reloadedPolicy.modApis.scene && reloadedPolicy.modApis.audio && !reloadedPolicy.modApis.ui);

    // Embedded / X3D per-origin override controls remain functional.
    ui.texts[scriptEmbeddedOriginIdentifier] = "https://scene.example";
    controller.onUiEvent(buttonEvent(scriptEmbeddedAllowIdentifier));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Allowed origins: https://scene.example"));
    controller.onUiEvent(buttonEvent(scriptEmbeddedDenyIdentifier));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Denied origins: https://scene.example"));
    assert(!ui.texts[scriptPolicyIdentifier].canFind("Allowed origins: https://scene.example"));
    controller.onUiEvent(buttonEvent(scriptEmbeddedClearIdentifier));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Allowed origins: none"));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Denied origins: none"));

    // Enabling a language reveals its matrix column; disabling all hides the matrix and shows empty state.
    UiEvent enablePython;
    enablePython.kind = UiEventKind.checkboxChanged;
    enablePython.controlIdentifier = scriptGameControl(scriptRuntimePython);
    enablePython.value = 1;
    controller.onUiEvent(enablePython);
    assert(ui.visible[scriptGameMatrixIdentifier]);
    assert(!ui.visible[scriptGameMatrixEmptyIdentifier]);
    assert(ui.visible[scriptGameHeaderControl(scriptRuntimePython)]);
    assert(ui.visible[scriptGameCellControl(scriptRuntimePython, "compile")]);
    assert(!ui.enabled[scriptGameControl(scriptRuntimePython, "compile")]);
    UiEvent pythonCompile;
    pythonCompile.kind = UiEventKind.checkboxChanged;
    pythonCompile.controlIdentifier = scriptGameControl(scriptRuntimePython, "compile");
    pythonCompile.value = 1;
    controller.onUiEvent(pythonCompile);
    assert(!readScriptPolicy(project).python.compile);

    foreach (runtime; [scriptRuntimeWasm, scriptRuntimeJavaScript, scriptRuntimePython, scriptRuntimeJava])
    {
        UiEvent disableRuntime;
        disableRuntime.kind = UiEventKind.checkboxChanged;
        disableRuntime.controlIdentifier = scriptGameControl(runtime);
        disableRuntime.value = 0;
        controller.onUiEvent(disableRuntime);
        assert(!ui.visible[scriptGameHeaderControl(runtime)]);
    }
    assert(!ui.visible[scriptGameMatrixIdentifier]);
    assert(ui.visible[scriptGameMatrixEmptyIdentifier]);
    UiEvent disableEmbedded;
    disableEmbedded.kind = UiEventKind.checkboxChanged;
    disableEmbedded.controlIdentifier = scriptEmbeddedEnabledIdentifier;
    disableEmbedded.value = 0;
    controller.onUiEvent(disableEmbedded);
    assert(ui.texts[scriptPolicyIdentifier].canFind("--no-scripts is on"));
    assert(ui.texts[designerUiRootIdentifier] == "No interface files in ui/ yet.");
}

private void closeSelector(FakeUi ui, DesignerController controller, string path)
{
    UiEvent event;
    event.kind = UiEventKind.modalClosed;
    event.controlIdentifier = browseDialogIdentifier;
    event.control = ui.findControl(browseDialogIdentifier);
    event.text = path;
    ui.modals[browseDialogIdentifier] = false;
    controller.onUiEvent(event);
    assert(browseDialogIdentifier !in ui.created);
}

unittest
{
    string root = scratchDirectory("selector");
    scope (exit) rmdirRecurse(root);
    string folder = buildPath(root, "folder with spaces");
    mkdirRecurse(folder);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);

    foreach (pair; [
        [newBrowseIdentifier, newLocationIdentifier],
        [cloneBrowseIdentifier, cloneLocationIdentifier],
        [importBrowseIdentifier, importSourceIdentifier],
        [exportBrowseIdentifier, exportDestinationIdentifier],
        [moveBrowseIdentifier, moveDestinationIdentifier],
        [directoryBrowseIdentifier, directoryPathIdentifier],
        [outputBrowseIdentifier, outputFieldIdentifier],
    ])
    {
        string original = buildPath(root, "missing");
        ui.texts[pair[1]] = original;
        controller.onUiEvent(buttonEvent(pair[0]));
        assert(ui.modals[browseDialogIdentifier]);
        auto request = ui.created[browseDialogIdentifier].modal.fileSelector;
        assert(request.mode == UiFileSelectorMode.directory);
        assert(request.initialDirectory == absolutePath(root));
        closeSelector(ui, controller, null);
        assert(ui.texts[pair[1]] == original);
        controller.onUiEvent(buttonEvent(pair[0]));
        closeSelector(ui, controller, folder);
        assert(ui.texts[pair[1]] == folder);
    }

    string icon = buildPath(folder, "icon.PNG");
    write(icon, "image");
    ui.texts[projectIconIdentifier] = icon;
    controller.onUiEvent(buttonEvent(projectIconBrowseIdentifier));
    auto request = ui.created[browseDialogIdentifier].modal.fileSelector;
    assert(request.mode == UiFileSelectorMode.file && request.initialDirectory == folder);
    assert(request.acceptsFile("icon.PNG") && request.acceptsFile("picture.JpEg"));
    assert(!request.acceptsFile("icon.png.txt") && !request.acceptsFile("rock.glb"));
    closeSelector(ui, controller, null);
    assert(ui.texts[projectIconIdentifier] == icon);
}

unittest
{
    string root = scratchDirectory("composition");
    string project = buildPath(root, "forest");
    writeBareProject(project, "forest", "Forest");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{
        "identifier": "forest", "title": "Forest", "version": "1.0.0",
        "requiredCapabilities": ["bluelava.audio"],
        "startupDomains": [{"identifier": "world", "name": "Forest", "stepMode": "fixed"},
                           {"identifier": "empty", "name": "Empty"}],
        "startupInstances": [{"domainIdentifier": "world", "prefabIdentifier": "grove"},
                             {"domainIdentifier": "empty", "prefabIdentifier": "missing"}]
    }`);
    write(buildPath(game, "prefab", "grove.json"), `{
        "identifier": "grove", "displayName": "Grove",
        "entities": [{"localId": "player", "name": "Player", "scripts": ["@script:controller"],
            "components": [
                {"typeIdentifier": "bluelava.scene.instance", "properties": {"scene": "content://@scene:player.glb"}},
                {"typeIdentifier": "bluelava.scene.transform", "properties": {"translationX": 2, "translationY": 1.5}}],
            "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]}]
    }`);

    ProjectComposition composition = readProjectComposition(project);
    string[] labels;
    size_t[] parents;
    foreach (node; composition.nodes)
    {
        labels ~= compositionLabel(node);
        parents ~= node.parent;
    }
    assert(labels == ["Manifest: Forest", "Domain: Forest", "Prefab: Grove", "Player", "scene.instance",
        "scene.transform", "Script: @script:controller", "Domain: Empty", "Prefab: missing"], labels.to!string);
    assert(parents == [size_t.max, 0, 1, 2, 3, 3, 3, 0, 7]);
    assert(composition.nodes[0].details.canFind("Required capabilities: bluelava.audio"));
    assert(composition.nodes[3].hasTransform && composition.nodes[3].translation == [2.0, 1.5, 0.0]);
    assert(composition.nodes[3].rotation == [0.0, 0.0, 0.0, 1.0] && composition.nodes[3].scale == [1.0, 1.0, 1.0]);
    assert(composition.nodes[3].prefabPath == buildPath(game, "prefab", "grove.json") && composition.nodes[3].localId == "player");
    assert(compositionDomain(composition, 5) == 1 && compositionEntity(composition, 5) == 3);
    assert(composition.nodes[3].details.canFind("bluelava.scene.host → world"));
    assert(composition.nodes[4].details == ["scene: content://@scene:player.glb"]);
    assert(composition.problems == ["Prefab 'missing' was not found."]);

    ProjectComposition empty = readProjectComposition(buildPath(root, "absent"));
    assert(empty.nodes.length == 0 && empty.problems.length == 1);
}

// Entity preview is opt-in and temporary, including when the model is selected from the viewport.
unittest
{
    import bluelava.designer.modeling : DomainViewport, EntityPreview, PreviewAudio, PreviewMaterial;

    import bluelava.designer.particles;
    static final class PreviewViewport : BlackHole!DomainViewport, EntityPreview, ParticlePreview
    {
        ParticleAction[] commands;
        ParticleEffect lastEffect;
        string particles(ParticleAction action, ParticleEffect effect)
        {
            commands ~= action;
            lastEffect = effect;
            return null;
        }
        size_t selected;
        bool open, visible, grid, isolate, loop;
        string clip;
        PreviewAudio sound;
        PreviewMaterial material;
        override void setVisible(bool value) { visible = value; }
        override void select(size_t row, size_t[] rows = null) { selected = row; }
        bool hidden;
        void showPreviewPart(size_t part, bool visible) { hidden = part == 0 && !visible; }
        bool beginPreview(out string[] clips, out string[] parts)
        {
            parts = ["Collar"];
            open = true;
            clips = ["Idle", "Run"];
            return true;
        }
        void previewOptions(bool alone, bool showGrid, bool audio)
        {
            isolate = alone;
            grid = showGrid;
        }
        string playPreview(string name, bool repeat, PreviewAudio audio)
        {
            clip = name;
            loop = repeat;
            sound = audio;
            return name;
        }
        void stopPreview() { clip = null; }
        size_t previewSectionCount() { return 2; }
        string previewMaterial(const(PreviewMaterial)* surface)
        {
            material = surface is null ? PreviewMaterial.init : *surface;
            return null;
        }
        void endPreview(const ProjectComposition composition) { open = false; }
    }

    string root = scratchDirectory("entity-preview");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "yard");
    writeBareProject(project, "yard", "Yard");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"yard","startupDomains":[{"identifier":"level"}],
        "startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"yard"}]}`);
    auto path = buildPath(game, "prefab", "yard.json");
    string prefab = `{"identifier":"yard","entities":[{"localId":"dog","name":"Dog","components":[
        {"typeIdentifier":"bluelava.audio.source","properties":{"resource":"content://@audio:run.wav",
        "gain":0.5,"pitch":1.25,"looping":true}},
        {"typeIdentifier":"bluelava.scene.transform","properties":{"translationX":3}}]}]}`;
    write(path, prefab);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto viewport = new PreviewViewport();
    controller.attachViewport(viewport);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    UiEvent selection;
    selection.controlIdentifier = modelerHierarchyIdentifier;
    selection.kind = UiEventKind.collectionSelectionChanged;
    foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        if (ui.items[id].text == "Dog")
            selection.itemId = id;
    assert(selection.itemId != 0);
    controller.onUiEvent(selection);
    assert(!viewport.open && ui.enabled[previewEntity]);
    controller.viewportSelected(viewport.selected);
    assert(!viewport.open);
    controller.onUiEvent(buttonEvent(previewEntity));
    assert(viewport.open && ui.modals[previewDialog] && ui.texts[previewName].canFind("Dog"));
    assert(ui.itemsByControl[previewFields].canFind!(id => ui.items[id].text.canFind("Translation X")));
    assert(ui.dropdownLabels[previewClip] == ["Idle", "Run", "Sound only"]);
    UiEvent modal;
    modal.controlIdentifier = previewDialog;
    modal.kind = UiEventKind.modalOpened;
    controller.onUiEvent(modal);
    assert(viewport.visible);
    UiEvent choice;
    choice.controlIdentifier = previewFields;
    choice.kind = UiEventKind.collectionCheckChanged;
    choice.integerValue = 1;
    controller.onUiEvent(choice);
    assert(viewport.hidden);
    choice.controlIdentifier = previewClip;
    choice.kind = UiEventKind.dropdownSelectionChanged;
    choice.itemId = 2;
    controller.onUiEvent(choice);
    controller.onUiEvent(buttonEvent(previewPlay));
    assert(viewport.clip == "Run" && viewport.loop && viewport.sound.resource == "content://@audio:run.wav");
    assert(viewport.sound.gain == 0.5f && viewport.sound.pitch == 1.25f);
    controller.onUiEvent(buttonEvent(previewStop));
    assert(viewport.clip.length == 0);
    choice.itemId = 3;
    controller.onUiEvent(choice);
    controller.onUiEvent(buttonEvent(previewPlay));
    assert(viewport.clip.length == 0 && viewport.sound.resource.length != 0);
    ui.values[previewGrid] = 1;
    choice.kind = UiEventKind.checkboxChanged;
    choice.controlIdentifier = previewGrid;
    controller.onUiEvent(choice);
    assert(viewport.grid && viewport.isolate);
    string file = buildPath(root, "brass.json");
    write(file, `{"baseColor":[1,0.5,0.25],"metallic":1,"roughness":0.2}`);
    controller.onUiEvent(buttonEvent(previewLoad));
    modal.controlIdentifier = browseDialogIdentifier;
    controller.onUiEvent(modal);
    assert(!viewport.visible);
    closeSelector(ui, controller, file);
    assert(viewport.visible && viewport.open && viewport.material.metallic == 1);
    assert(viewport.material.color[1] == 0.5f && viewport.material.roughness == 0.2f);
    UiEvent change;
    change.kind = UiEventKind.sliderPreviewChanged;
    change.controlIdentifier = surfaceRoughness;
    change.value = 83;
    controller.onUiEvent(change);
    assert(viewport.material.roughness == 0.83f && readText(path) == prefab);
    change.kind = UiEventKind.dropdownSelectionChanged;
    change.controlIdentifier = surfaceSection;
    change.itemId = 3;
    controller.onUiEvent(change);
    assert(viewport.material.section == 1);
    change.kind = UiEventKind.dropdownSelectionChanged;
    change.controlIdentifier = surfaceOutput;
    change.itemId = 3;
    controller.onUiEvent(change);
    assert(ui.texts[previewStatus].canFind("requires a texture"));
    write(file, `{"baseColor":[0,2,0]}`);
    controller.onUiEvent(buttonEvent(previewLoad));
    closeSelector(ui, controller, file);
    assert(viewport.material.metallic == 1 && ui.texts[previewStatus].canFind("between"));
    controller.onUiEvent(buttonEvent(previewReset));
    assert(viewport.material.metallic == 0);
    choice.kind = UiEventKind.dropdownSelectionChanged;
    choice.controlIdentifier = previewMode;
    choice.itemId = 2;
    controller.onUiEvent(choice);
    assert(ui.visible[particlePanel] && !ui.visible[previewMainPanel]);
    assert(!viewport.commands.length);
    ui.texts[fx ~ "lifetime"] = "0";
    controller.onUiEvent(buttonEvent(fx ~ "restart"));
    assert(!viewport.commands.length && ui.texts[previewStatus].canFind("Lifetime"));
    ui.texts[fx ~ "lifetime"] = "1.5";
    ui.texts[fx ~ "velocity"] = "-1 2 0";
    ui.texts[fx ~ "scale"] = "1 0.8 0";
    ui.texts[fx ~ "colorEnd"] = "#12345600";
    controller.onUiEvent(buttonEvent(fx ~ "restart"));
    assert(viewport.commands == [ParticleAction.restart], ui.texts[previewStatus]);
    controller.onUiEvent(buttonEvent(fx ~ "pause"));
    assert(viewport.commands[$-1] == ParticleAction.pause);
    ui.texts[fx ~ "rate"] = "44";
    choice.kind = UiEventKind.textChanged;
    choice.controlIdentifier = fx ~ "rate";
    controller.onUiEvent(choice);
    assert(viewport.commands[$-1] == ParticleAction.change && viewport.lastEffect.number("rate", 0) == 44);
    controller.onUiEvent(buttonEvent(fx ~ "pause"));
    assert(viewport.commands[$-1] == ParticleAction.resume);
    ui.texts[fx ~ "name"] = "pickup";
    controller.onUiEvent(buttonEvent(fx ~ "save"));
    auto preset = ParticleEffect.load(game, buildPath(game, ".bluelava", "effects", "pickup.json"));
    assert(preset.number("velocityX", 0) == -1 && preset.number("sizeMiddle", 0) == 0.8);
    assert(preset.field("colorEnd") == "#12345600" && !("paused" in preset.properties));
    choice.kind = UiEventKind.dropdownSelectionChanged;
    choice.controlIdentifier = previewMode;
    choice.itemId = 1;
    controller.onUiEvent(choice);
    assert(viewport.commands[$-1] == ParticleAction.stop && !ui.visible[particlePanel]);
    modal.controlIdentifier = previewDialog;
    modal.kind = UiEventKind.modalDismissed;
    controller.onUiEvent(modal);
    assert(!viewport.open);
    selection.kind = UiEventKind.collectionActivated;
    controller.onUiEvent(selection);
    assert(viewport.open);
    modal.kind = UiEventKind.modalClosed;
    controller.onUiEvent(modal);
    assert(!viewport.open && readText(path) == prefab);

    import bluelava.designer.modeling : saveSurface, readPreviewMaterial, SurfaceOutput;
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.cooking.source_parser : parseShaderDefinitionJson;
    import bluelava.core.shader_model : ShaderDefinition, validateShaderDefinition;
    auto composition = readProjectComposition(project);
    size_t entity = size_t.max;
    foreach (i, node; composition.nodes)
        if (node.name == "Dog") entity = i;
    assert(entity < composition.nodes.length);
    import bluelava.designer.edit_history : FileState;
    FileState[] before;
    write(path, prefab[0 .. $-2] ~ `,{"localId":"cat","name":"Cat"}]}`);
    foreach (name; ["Dog", "Cat"])
    {
        auto current = readProjectComposition(project);
        foreach (i, node; current.nodes)
            if (node.name == name) preset.attach(current, i, before);
    }
    auto pair = readProjectComposition(project);
    size_t checked;
    foreach (i, node; pair.nodes)
        if (node.name == "Dog" || node.name == "Cat")
        {
            auto reopened = ParticleEffect.forEntity(pair, i);
            assert(reopened.properties == preset.properties);
            if (node.name == "Dog")
            {
                reopened.setField("burst", "7");
                reopened.attach(pair, i, before);
            }
            ++checked;
        }
    assert(checked == 2);
    auto saved = parseJSON(readText(path))["entities"];
    assert(saved[0]["components"].array[$-1]["properties"]["burst"].integer == 7);
    assert(saved[1]["components"][0]["properties"]["burst"].integer == 16);
    write(path, prefab);
    PreviewMaterial graph;
    graph.roughness = 0.3f;
    graph.metallic = 0.9f;
    graph.color = [1f, 0.8f, 0.4f];
    string sharedName = saveSurface(composition, entity, graph, "gold", false);
    assert(parseJSON(readText(path))["entities"][0]["components"].array[$-1]["properties"]["surface"].str == sharedName);
    string asset = buildPath(game, "asset", "materials", "gold.json");
    string error;
    PreviewMaterial loaded;
    assert(readPreviewMaterial(asset, loaded, error) && graph == loaded, error);
    composition = readProjectComposition(project);
    graph.metallic = 0;
    assert(saveSurface(composition, entity, graph, "gold", true) != sharedName);
    assert(readPreviewMaterial(asset, loaded, error) && loaded.metallic == 0.9f);
    graph.texture = "content://@asset:gold.png";
    graph.output = SurfaceOutput.multiply;
    composition = readProjectComposition(project);
    saveSurface(composition, entity, graph, "paint", false);
    assert(parseJSON(readText(path))["entities"][0]["components"].array[$-1]["properties"]["shader"].str == "game://surface-paint");
    string definition = buildPath(game, "shader", "surface-paint.json");
    assert(readPreviewMaterial(definition, loaded, error) && loaded == graph, error);
    ShaderDefinition shader;
    assert(parseShaderDefinitionJson(readText(definition), "", shader, error), error);
    assert(shader.textures[0].defaultTexture == graph.texture && shader.parameterBlockSize == 16);
    shader.stages[0].program = "content://@shader:surface-paint.spv";
    assert(validateShaderDefinition(shader, error), error);
    immutable(ubyte)[] code;
    assert(ContentCooker.previewFragment(loaded.fragment(), code, error), error);
    assert(code.length && readText(buildPath(game, "shader", "surface-paint.frag")) == loaded.fragment());
    assert(readText(buildPath(game, "manifest.json")).canFind("bluelava.shader"));
    composition = readProjectComposition(project);
    graph.output = SurfaceOutput.pbr;
    graph.texture = null;
    graph.roughness = 0.7f;
    saveSurface(composition, entity, graph, "gold", false, asset);
    assert(readPreviewMaterial(asset, loaded, error) && loaded.roughness == 0.7f);
    foreach (entry; parseJSON(readText(path))["entities"][0]["components"].array)
        if (entry["typeIdentifier"].str == "bluelava.shader.material")
            assert(entry["properties"]["shader"].str == "");
}

unittest
{
    import bluelava.designer.modeling : EntityTransform, GizmoTool, groupTransform, selectionRoot;
    import std.math : PI, isClose;
    EntityTransform pose;
    pose.translation = [1.125, 2.25, -3.75];
    double[3] pivot = [0.125, 2.25, -3.75];
    auto moved = groupTransform(pose, pose.translation, pivot, GizmoTool.move, 0, 0.03125);
    assert(moved.translation == [1.15625, 2.25, -3.75]);
    auto flat = groupTransform(pose, pose.translation, pivot, GizmoTool.rotate, 2, PI / 2);
    assert(isClose(flat.translation[0], 0.125) && isClose(flat.translation[1], 3.25));
    assert(flat.translation[2] == pose.translation[2]);
    auto turned = groupTransform(pose, pose.translation, pivot, GizmoTool.rotate, 1, PI / 2);
    assert(isClose(turned.translation[2], -4.75));
    auto scaled = groupTransform(turned, turned.translation, pivot, GizmoTool.scale, 2, 0.375);
    assert(isClose(scaled.translation[2], -5.125) && scaled.scale[2] == 1.375);
    bool[uint] nodes = [1u: true, 3u: true];
    uint parent(uint node) { return node == 1 ? uint.max : node - 1; }
    assert(selectionRoot(1, nodes, &parent) && !selectionRoot(3, nodes, &parent));
}

// A snapped Move brings the selection pivot to the grid, and a snapped Rotate turns in whole steps. Each can be
// off on its own, which leaves that drag continuous.
unittest
{
    import bluelava.designer.modeling : EntityTransform, GizmoTool, SnapSettings, groupTransform;
    import std.math : PI, isClose;

    SnapSettings snap;
    assert(!snap.grid && !snap.angle);
    assert(snap.apply(GizmoTool.move, 0.3, 0.123) == 0.123 && snap.apply(GizmoTool.rotate, 0, 0.123) == 0.123);

    snap.grid = true;
    snap.gridSize = 0.25;
    assert(isClose(0.3 + snap.apply(GizmoTool.move, 0.3, 0.3), 0.5));
    assert(isClose(0.3 + snap.apply(GizmoTool.move, 0.3, -1.0), -0.75));
    assert(isClose(-0.3 + snap.apply(GizmoTool.move, -0.3, -0.1), -0.5));
    assert(snap.apply(GizmoTool.move, 0.3, 0) == 0);
    assert(snap.apply(GizmoTool.rotate, 0.3, 0.123) == 0.123 && snap.apply(GizmoTool.scale, 0.3, 0.123) == 0.123);

    snap.grid = false;
    snap.angle = true;
    snap.angleStep = 22.5;
    assert(isClose(snap.apply(GizmoTool.rotate, 7, 0.5), PI / 8));
    assert(isClose(snap.apply(GizmoTool.rotate, 7, -0.7), -PI / 4));
    assert(snap.apply(GizmoTool.rotate, 7, 0.1) == 0);
    assert(snap.apply(GizmoTool.move, 0.3, 0.123) == 0.123);

    // A step too small to count in does not lose the entity.
    snap.grid = true;
    snap.gridSize = double.min_normal;
    assert(snap.apply(GizmoTool.move, 0.3, 0.123) == 0.123);
    foreach (step; [0.0, -1, double.nan, double.infinity])
        assert(!SnapSettings.validStep(step));

    // A group keeps its arrangement, and only the dragged axis of the pivot lands on the grid.
    snap.gridSize = 0.5;
    EntityTransform[2] group;
    group[0].translation = [0.3, 0.1, 0];
    group[1].translation = [1.5, 0.7, 2];
    double[3] pivot = [0.9, 0.4, 1];
    double amount = snap.apply(GizmoTool.move, pivot[0], -1.2);
    double[3][2] moved;
    foreach (index, pose; group)
        moved[index] = groupTransform(pose, pose.translation, pivot, GizmoTool.move, 0, amount).translation;
    assert(isClose((moved[0][0] + moved[1][0]) / 2, -0.5) && isClose(moved[1][0] - moved[0][0], 1.2));
    foreach (index, pose; group)
        assert(moved[index][1 .. 3] == pose.translation[1 .. 3]);
}

// The snapping toggles and steps reach the viewport and survive a restart. Setting them, or typing something that
// is not a step, changes neither the project nor its edit history.
unittest
{
    import bluelava.designer.modeling : DomainViewport, SnapSettings;

    static final class SnapViewport : BlackHole!DomainViewport
    {
        SnapSettings settings;

        override void setSnapping(SnapSettings value)
        {
            settings = value;
        }
    }

    string root = scratchDirectory("modeler-snapping");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "trench");
    writeBareProject(project, "trench", "Trench");
    string game = buildPath(project, "project", "game");
    string prefabPath = buildPath(game, "prefab", "trench.json");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier": "trench", "title": "Trench",
        "startupDomains": [{"identifier": "deep", "name": "Deep"}],
        "startupInstances": [{"domainIdentifier": "deep", "prefabIdentifier": "trench"}]}`);
    write(prefabPath, `{"identifier": "trench", "entities": [{"localId": "rock", "name": "Rock", "components": [
        {"typeIdentifier": "bluelava.scene.transform", "properties": {"translationX": 0.3}}]}]}`);
    immutable before = readText(prefabPath);
    immutable settingsPath = buildPath(root, "settings.json");

    FakeUi ui;
    DesignerController controller;
    SnapViewport viewport;
    void open()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
            new ProjectCatalog(settingsPath, root));
        viewport = new SnapViewport;
        controller.attachViewport(viewport);
        controller.startup(project);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void toggle(string identifier, bool on)
    {
        UiEvent event;
        event.kind = UiEventKind.checkboxChanged;
        event.controlIdentifier = identifier;
        event.value = on ? 1 : 0;
        controller.onUiEvent(event);
    }
    void enter(string identifier, string text)
    {
        ui.texts[identifier] = text;
        UiEvent left;
        left.kind = UiEventKind.focusLost;
        left.controlIdentifier = identifier;
        controller.onUiEvent(left);
    }

    open();
    assert(viewport.settings == SnapSettings.init);
    assert(ui.values[modelerSnapGridIdentifier] == 0 && ui.values[modelerSnapAngleIdentifier] == 0);
    assert(ui.texts[modelerSnapGridSizeIdentifier] == "1" && ui.texts[modelerSnapAngleStepIdentifier] == "15");

    toggle(modelerSnapGridIdentifier, true);
    assert(viewport.settings == SnapSettings(true, false, 1, 15));
    enter(modelerSnapGridSizeIdentifier, " 0.125 ");
    enter(modelerSnapAngleStepIdentifier, "22.5");
    assert(viewport.settings == SnapSettings(true, false, 0.125, 22.5));
    assert(ui.texts[modelerSnapGridSizeIdentifier] == "0.125");
    foreach (text; ["", "0", "-2", "nan", "inf", "1e999", "wide", "1 2"])
    {
        enter(modelerSnapGridSizeIdentifier, text);
        assert(ui.texts[modelerSnapGridSizeIdentifier] == "0.125", text);
        assert(ui.texts[statusIdentifier].canFind("grid size must be"), text);
        enter(modelerSnapAngleStepIdentifier, text);
        assert(ui.texts[modelerSnapAngleStepIdentifier] == "22.5", text);
        assert(ui.texts[statusIdentifier].canFind("angle increment must be"), text);
    }
    assert(viewport.settings == SnapSettings(true, false, 0.125, 22.5));
    toggle(modelerSnapAngleIdentifier, true);
    toggle(modelerSnapGridIdentifier, false);
    assert(viewport.settings == SnapSettings(false, true, 0.125, 22.5));
    assert(readText(prefabPath) == before && !controller.undo());

    open();
    assert(viewport.settings == SnapSettings(false, true, 0.125, 22.5));
    assert(ui.values[modelerSnapGridIdentifier] == 0 && ui.values[modelerSnapAngleIdentifier] == 1);
    assert(ui.texts[modelerSnapGridSizeIdentifier] == "0.125" && ui.texts[modelerSnapAngleStepIdentifier] == "22.5");

    // Steps that cannot be used are read as the usual ones.
    write(settingsPath, `{"snapping": {"grid": true, "gridSize": 0, "angle": "yes", "angleStep": 30}}`);
    assert(new ProjectCatalog(settingsPath, root).snapping() == SnapSettings(true, false, 1, 30));
}

// Color in the Property Inspector gives one of several identical objects a color of its own. It is a
// component of that entity alone, survives reopening, can be undone, and is removed again to show the
// shared material.
unittest
{
    import std.json : parseJSON;

    string root = scratchDirectory("object-color");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "trench");
    writeBareProject(project, "trench", "Trench");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "scene", "designer"));
    write(buildPath(game, "manifest.json"), `{"identifier": "trench",
        "startupDomains": [{"identifier": "sea"}],
        "startupInstances": [{"domainIdentifier": "sea", "prefabIdentifier": "trench"}]}`);
    string spherePath = buildPath(game, "scene", "designer", "sphere.x3d");
    write(spherePath, "shared sphere");
    string prefabPath = buildPath(game, "prefab", "trench.json");
    string entity(string id, string name, string type, string scene)
    {
        return `{"localId": "` ~ id ~ `", "name": "` ~ name ~ `", "components": [{"typeIdentifier": "` ~ type ~
            `", "properties": {"scene": "content://@scene:designer/` ~ scene ~ `"}}]}`;
    }
    write(prefabPath, `{"identifier": "trench", "entities": [` ~
        entity("world", "World", "bluelava.scene.instance", "world-3d.x3d") ~ "," ~
        entity("pearl", "Pearl", "bluelava.scene.mount", "sphere.x3d") ~ "," ~
        entity("glow", "Glow Pearl", "bluelava.scene.mount", "sphere.x3d") ~ "," ~
        entity("other", "Other Pearl", "bluelava.scene.mount", "sphere.x3d") ~ "," ~
        entity("sun", "Sun", "bluelava.scene.mount", "directional-light.x3d") ~ `]}`);
    string original = readText(prefabPath);

    FakeUi ui;
    DesignerController controller;
    void openProject()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
            new ProjectCatalog(buildPath(root, "settings.json"), root));
        controller.startup(project);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void selectRow(string text)
    {
        UiEvent selection;
        selection.kind = UiEventKind.collectionSelectionChanged;
        selection.controlIdentifier = modelerHierarchyIdentifier;
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                selection.itemId = id;
            }
        }
        assert(selection.itemId != 0, text);
        controller.onUiEvent(selection);
    }
    void enterColor(string text)
    {
        ui.texts[modelerColorFieldIdentifier] = text;
        UiEvent left;
        left.kind = UiEventKind.focusLost;
        left.controlIdentifier = modelerColorFieldIdentifier;
        controller.onUiEvent(left);
    }

    openProject();
    foreach (name; ["World", "Sun"])
    {
        selectRow(name);
        assert(!ui.visible[modelerColorIdentifier], name ~ " has no surface to color");
    }
    selectRow("Glow Pearl");
    assert(ui.visible[modelerColorIdentifier] && !ui.visible[modelerColorClearIdentifier]);
    assert(ui.texts[modelerColorFieldIdentifier].length == 0);
    assert(ui.texts[modelerColorNoteIdentifier].canFind("shared material"));
    enterColor("");
    enterColor("cyan");
    assert(ui.texts[statusIdentifier].canFind("#RRGGBB") && ui.texts[modelerColorFieldIdentifier].length == 0);
    enterColor("#00ffff80");
    assert(readText(prefabPath) == original);

    enterColor("#00ffff");
    assert(ui.texts[statusIdentifier].canFind("Glow Pearl only"), ui.texts[statusIdentifier]);
    auto saved = parseJSON(readText(prefabPath))["entities"].array;
    auto before = parseJSON(original)["entities"].array;
    foreach (index; [0, 1, 3, 4])
    {
        assert(saved[index] == before[index]);
    }
    auto color = saved[2]["components"].array[1];
    assert(color["typeIdentifier"].str == "bluelava.scene.material");
    assert(color["properties"].toString() == `{"baseColorBlue":1,"baseColorGreen":1,"baseColorRed":0}`,
        color["properties"].toString());
    assert(readText(spherePath) == "shared sphere");
    assert(ui.texts[modelerEntityIdentifier] == "Glow Pearl");
    string cyan = readText(prefabPath);
    enterColor(ui.texts[modelerColorFieldIdentifier]);
    assert(readText(prefabPath) == cyan);

    openProject();
    selectRow("Pearl");
    assert(ui.visible[modelerColorIdentifier] && ui.texts[modelerColorFieldIdentifier].length == 0);
    selectRow("Glow Pearl");
    assert(ui.texts[modelerColorFieldIdentifier] == "#00FFFF" && ui.visible[modelerColorClearIdentifier]);
    auto sample = ui.styles[modelerColorSampleIdentifier].states[0].background;
    assert(sample.r == 0 && sample.g == 1 && sample.b == 1);
    enterColor("#1E90FF");
    assert(ui.texts[modelerColorFieldIdentifier] == "#1E90FF");
    assert(parseJSON(readText(prefabPath))["entities"].array[2]["components"].array.length == 2);
    assert(controller.undo() && readText(prefabPath) == cyan);

    // The component's own editors refuse a channel that no surface can show.
    selectRow("scene.material");
    assert(ui.texts[modelerPropertyPrefix ~ "0"] == "0");
    ui.texts[modelerPropertyPrefix ~ "0"] = "2";
    UiEvent left;
    left.kind = UiEventKind.focusLost;
    left.controlIdentifier = modelerPropertyPrefix ~ "0";
    controller.onUiEvent(left);
    assert(ui.texts[statusIdentifier].canFind("0 to 1") && readText(prefabPath) == cyan);

    selectRow("Glow Pearl");
    controller.onUiEvent(buttonEvent(modelerColorClearIdentifier));
    assert(parseJSON(readText(prefabPath)) == parseJSON(original));
    assert(ui.texts[modelerColorFieldIdentifier].length == 0 && !ui.visible[modelerColorClearIdentifier]);
    assert(controller.undo() && readText(prefabPath) == cyan);
    selectRow("Glow Pearl");
    enterColor("");
    assert(parseJSON(readText(prefabPath)) == parseJSON(original));
}

// The Domain Modeler writes Property Inspector edits, duplicates, deletions and additions back to
// the prefab file the entity comes from, keeping the file's other content and order.
unittest
{
    import std.json : JSONValue, parseJSON;
    import std.math : isClose;

    string root = scratchDirectory("modeler-edit");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "meadow");
    writeBareProject(project, "meadow", "Meadow");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "scene", "models"));
    write(buildPath(game, "scene", "models", "rock.glb"), "glTF");
    write(buildPath(game, "manifest.json"), `{"identifier": "meadow", "title": "Meadow",
        "startupDomains": [{"identifier": "field", "name": "Field"}],
        "startupInstances": [{"domainIdentifier": "field", "prefabIdentifier": "meadow"}]}`);
    string prefabPath = buildPath(game, "prefab", "meadow.json");
    write(prefabPath, `{"identifier": "meadow", "displayName": "Meadow", "entities": [
        {"localId": "world", "name": "World", "components": [
            {"typeIdentifier": "bluelava.scene.instance", "properties": {"scene": "content://@scene:world.x3d"}}]},
        {"localId": "rock", "name": "Rock", "scripts": ["@script:rock"], "components": [
            {"typeIdentifier": "bluelava.scene.mount", "properties": {"scene": "content://@scene:models/rock.glb"}},
            {"typeIdentifier": "bluelava.scene.transform", "properties": {"authority": "gameplay", "translationX": 1}}],
         "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]}]}`);

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);

    ulong rowNamed(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                return id;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    void selectRow(ulong id)
    {
        UiEvent selection;
        selection.kind = UiEventKind.collectionSelectionChanged;
        selection.controlIdentifier = modelerHierarchyIdentifier;
        selection.itemId = id;
        controller.onUiEvent(selection);
    }
    JSONValue[] entities()
    {
        return parseJSON(readText(prefabPath))["entities"].array;
    }

    import bluelava.designer.modeling : editingText, EntityTransform, TransformEdit;
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    auto original = readText(prefabPath);
    size_t worldRow = cast(size_t)(rowNamed("World") - 400_001);
    size_t rockRow = cast(size_t)(rowNamed("Rock") - 400_001);
    controller.viewportPick([worldRow, rockRow], false, false, true);
    controller.viewportPick([rockRow], true, false);
    assert(ui.texts[modelerEntityIdentifier] == "World");
    controller.viewportPick([rockRow], false, true);
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    UiEvent promote;
    promote.kind = UiEventKind.collectionSelectionChanged;
    promote.controlIdentifier = modelerAddKindsIdentifier;
    promote.itemId = 900_000 + modelerAddSelection;
    controller.onUiEvent(promote);
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    auto assembly = buildPath(game, "prefab", "assembly.json");
    assert(exists(assembly), ui.texts[statusIdentifier]);
    auto copies = parseJSON(readText(assembly))["entities"].array;
    assert(copies.length == 2 && copies[1]["scripts"].array[0].str == "@script:rock");
    assert(copies[1]["relationships"].array[0]["targetLocalId"].str == "world");
    assert(controller.undo() && !exists(assembly) && readText(prefabPath) == original);

    EntityTransform a, b;
    a.translation[0] = 0.125;
    b.translation[0] = 1.125;
    controller.viewportTransformChanged(worldRow, a, false);
    controller.viewportTransformChanged(rockRow, b, false);
    assert(readText(prefabPath) == original);
    controller.viewportCommit([TransformEdit(worldRow, a), TransformEdit(rockRow, b)]);
    assert(readText(prefabPath).canFind("0.125") && readText(prefabPath).canFind("1.125"));
    assert(controller.undo() && readText(prefabPath) == original);
    assert(!controller.undo());

    ulong rock = rowNamed("Rock");
    selectRow(rock);
    assert(ui.texts[modelerEntityIdentifier] == "Rock");
    assert(ui.texts[modelerXIdentifier] == "1" && ui.texts[modelerYIdentifier] == "0");
    assert(ui.texts[modelerRotationYIdentifier] == "0" && ui.texts[modelerScaleXIdentifier] == "1");

    ui.texts[modelerEntityIdentifier] = "Boulder";
    ui.texts[modelerYIdentifier] = "2.5";
    ui.texts[modelerRotationYIdentifier] = "90";
    UiEvent left;
    left.kind = UiEventKind.focusLost;
    left.controlIdentifier = modelerRotationYIdentifier;
    controller.onUiEvent(left);
    JSONValue saved = entities()[1];
    assert(saved["localId"].str == "rock" && saved["name"].str == "Boulder");
    assert(saved["scripts"].array[0].str == "@script:rock");
    JSONValue properties = saved["components"].array[1]["properties"];
    assert(properties["authority"].str == "gameplay");
    assert(properties["translationX"].integer == 1 && isClose(properties["translationY"].floating, 2.5));
    assert(isClose(properties["rotationY"].floating, 0.7071067811865476));
    assert(isClose(properties["rotationW"].floating, 0.7071067811865476));
    assert(("scaleX" in properties.object) is null);
    assert(entities()[0]["name"].str == "World");
    assert(ui.items[rock].text == "Boulder");
    assert(ui.texts[modelerRotationYIdentifier] == "90");
    assert(readText(prefabPath).canFind(`"identifier": "meadow"`));
    assert(readText(prefabPath).canFind(`"scene":"content://@scene:models/rock.glb"`));
    assert(readText(prefabPath).canFind(`"translationX":1,"translationY":2.5,`), readText(prefabPath));

    // A field shows its complete number while it is edited. Leaving it shortens what it shows, and
    // neither that nor selecting something else changes what is saved.
    void transformField(UiEventKind kind, string identifier)
    {
        UiEvent event;
        event.kind = kind;
        event.control = ui.findControl(identifier);
        event.controlIdentifier = identifier;
        controller.onUiEvent(event);
    }
    void enterNumber(string identifier, string text)
    {
        transformField(UiEventKind.focusGained, identifier);
        ui.texts[identifier] = text;
        transformField(UiEventKind.textChanged, identifier);
        transformField(UiEventKind.focusLost, identifier);
    }
    double savedNumber(string key)
    {
        return entities()[1]["components"].array[1]["properties"][key].get!double;
    }
    string plain = readText(prefabPath);
    enterNumber(modelerXIdentifier, "-12345.678901234");
    enterNumber(modelerYIdentifier, "1.23456789");
    enterNumber(modelerScaleXIdentifier, "180.25");
    enterNumber(modelerScaleYIdentifier, "1.05");
    enterNumber(modelerRotationXIdentifier, "-1.05");
    enterNumber(modelerRotationZIdentifier, "180.25");
    assert(ui.texts[modelerXIdentifier] == "-123…" && ui.texts[modelerYIdentifier] == "1.2346");
    string precise = readText(prefabPath);
    selectRow(rowNamed("World"));
    selectRow(rock);
    foreach (identifier; [modelerXIdentifier, modelerYIdentifier, modelerRotationXIdentifier, modelerScaleXIdentifier])
    {
        transformField(UiEventKind.focusGained, identifier);
        transformField(UiEventKind.focusLost, identifier);
    }
    assert(readText(prefabPath) == precise);
    assert(savedNumber("translationX") == -12345.678901234 && savedNumber("translationY") == 1.23456789);
    assert(ui.texts[modelerRotationXIdentifier] == "-1.05" &&
        ui.texts[modelerRotationYIdentifier] == "90" && ui.texts[modelerRotationZIdentifier] == "180.25");
    assert(ui.texts[modelerScaleYIdentifier] == "1.05" &&
        ui.texts[modelerScaleXIdentifier] == "180.25");

    transformField(UiEventKind.focusGained, modelerXIdentifier);
    assert(ui.texts[modelerXIdentifier] == "-12345.678901234");
    assert(ui.texts[modelerSelectionIdentifier] == "Position X: -12345.678901234");

    // The Edit menu takes the focus, but works on the complete number and what was selected in it.
    ui.fieldEdits[modelerXIdentifier] = UiTextEdit.copy;
    transformField(UiEventKind.focusGained, modelerXIdentifier);
    ui.textSelections[modelerXIdentifier] = [0, 16];
    transformField(UiEventKind.focusLost, modelerXIdentifier);
    assert(ui.texts[modelerXIdentifier] == "-123…" && ui.texts[modelerSelectionIdentifier] == "Boulder");
    transformField(UiEventKind.focusGained, editMenuIdentifier);
    assert(ui.texts[modelerXIdentifier] == "-12345.678901234");
    assert(ui.textSelections[modelerXIdentifier] == [0, 16]);
    ui.fieldEdits.remove(modelerXIdentifier);
    transformField(UiEventKind.focusLost, modelerXIdentifier);

    // Text typed in the next field before the last one is left stays.
    ui.texts[modelerZIdentifier] = "4";
    transformField(UiEventKind.focusLost, modelerYIdentifier);
    transformField(UiEventKind.focusGained, modelerZIdentifier);
    assert(ui.texts[modelerZIdentifier] == "4");
    enterNumber(modelerZIdentifier, "-1.05");

    // Typing the short form of a longer number is a change.
    enterNumber(modelerYIdentifier, "1.2346");
    assert(savedNumber("translationY") == 1.2346);
    foreach (_; 0 .. 9)
    {
        assert(controller.undo());
    }
    assert(readText(prefabPath) == plain);
    selectRow(rowNamed("Boulder"));

    ui.texts[modelerXIdentifier] = "east";
    controller.onUiEvent(left);
    assert(ui.texts[modelerXIdentifier] == "1");
    assert(ui.texts[statusIdentifier].canFind("must be numbers"));

    // Pressing the viewport saves a typed value while its field still has the focus.
    ui.fieldEdits[modelerXIdentifier] = UiTextEdit.selectAll;
    UiEvent entered;
    entered.kind = UiEventKind.focusGained;
    entered.control = ui.findControl(modelerXIdentifier);
    entered.controlIdentifier = modelerXIdentifier;
    controller.onUiEvent(entered);
    string beforeTyping = readText(prefabPath);
    ui.texts[modelerXIdentifier] = "7";
    ui.focused = modelerXIdentifier;
    // Keys go to the focused field and are viewport shortcuts again after the press.
    assert(editingText(ui));
    import bluelava.designer.modeling : ViewportCommand;
    controller.viewportCommand(ViewportCommand.deleteSelection);
    controller.viewportCommand(ViewportCommand.duplicateSelection);
    InputActionState shortcut;
    shortcut.phase = InputActionPhase.pressed;
    shortcut.action = "designer.edit.copy";
    controller.onInputAction(shortcut);
    shortcut.action = "designer.edit.paste";
    controller.onInputAction(shortcut);
    assert(readText(prefabPath) == beforeTyping);
    controller.viewportPressed();
    assert(ui.focused.length == 0 && !editingText(ui));
    ui.focused = modelerDuplicateIdentifier;
    assert(!editingText(ui));
    ui.focused = null;
    controller.viewportPick([worldRow], false, false);
    assert(ui.texts[modelerEntityIdentifier] == "World" && ui.texts[modelerXIdentifier] == "0");
    assert(entities()[1]["components"].array[1]["properties"]["translationX"].integer == 7);
    string afterTyping = readText(prefabPath);
    controller.viewportPressed();
    entered.kind = UiEventKind.focusLost;
    controller.onUiEvent(entered);
    assert(readText(prefabPath) == afterTyping);
    assert(controller.undo() && readText(prefabPath) == beforeTyping);
    selectRow(rowNamed("Boulder"));

    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    assert(entities().length == 3);
    assert(entities()[2]["localId"].str == "rock-2" && entities()[2]["name"].str == "Boulder copy");
    assert(entities()[2]["relationships"].array[0]["targetLocalId"].str == "world");
    assert(ui.texts[modelerEntityIdentifier] == "Boulder copy");

    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assert(entities().length == 2 && entities()[1]["localId"].str == "rock");

    // "+ Add" opens one dialog: pick a kind, adjust its name and position, confirm.
    selectRow(rowNamed("Boulder"));
    void chooseKind(ulong kind)
    {
        UiEvent choice;
        choice.kind = UiEventKind.collectionSelectionChanged;
        choice.controlIdentifier = modelerAddKindsIdentifier;
        choice.itemId = 900_000 + kind;
        controller.onUiEvent(choice);
    }
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    assert(ui.modals[modelerAddDialogIdentifier]);
    assert(ui.texts[modelerAddNameIdentifier] == "Entity");
    assert(ui.texts[modelerAddXIdentifier] == "2" && ui.texts[modelerAddYIdentifier] == "2.5");
    assert(!ui.enabled[modelerAddFileIdentifier]);
    string[] kindRows;
    foreach (id; ui.itemsByControl[modelerAddKindsIdentifier])
    {
        kindRows ~= ui.items[id].text;
    }
    assert(kindRows.canFind("Box") && kindRows.canFind("Directional Light") && kindRows.canFind("meadow"));
    chooseKind(modelerAddBox);
    assert(ui.texts[modelerAddNameIdentifier] == "Box");
    ui.texts[modelerAddYIdentifier] = "0";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(!ui.modals[modelerAddDialogIdentifier]);
    assert(entities().length == 3);
    JSONValue box = entities()[2];
    assert(box["localId"].str == "box" && box["name"].str == "Box");
    assert(box["components"].array[0]["properties"]["scene"].str == "content://@scene:designer/box.x3d");
    assert(box["components"].array[1]["properties"]["translationX"].integer == 2);
    assert(("translationY" in box["components"].array[1]["properties"].object) is null);
    assert(box["relationships"].array[0]["targetLocalId"].str == "world");
    assert(readText(buildPath(game, "scene", "designer", "box.x3d")).canFind("<Box"));
    assert(ui.texts[modelerEntityIdentifier] == "Box");

    // A typed name survives choosing another kind; a bad position keeps the dialog open.
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    ui.texts[modelerAddNameIdentifier] = "Sun";
    chooseKind(modelerAddDirectionalLight);
    assert(ui.texts[modelerAddNameIdentifier] == "Sun");
    ui.texts[modelerAddZIdentifier] = "north";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(ui.modals[modelerAddDialogIdentifier]);
    assert(ui.texts[modelerAddErrorIdentifier].canFind("must be numbers"));
    UiEvent cancelled;
    cancelled.kind = UiEventKind.modalClosed;
    cancelled.controlIdentifier = modelerAddDialogIdentifier;
    ui.modals[modelerAddDialogIdentifier] = false;
    controller.onUiEvent(cancelled);
    assert(entities().length == 3);

    // "Mesh / 3D Asset" takes a model file; Browse starts in the scene folder, and a model already
    // there is mounted where it is.
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    chooseKind(modelerAddAssetFile);
    assert(ui.enabled[modelerAddFileIdentifier] && ui.enabled[modelerAddBrowseIdentifier]);
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(ui.texts[modelerAddErrorIdentifier] == "Choose a model file.");
    controller.onUiEvent(buttonEvent(modelerAddBrowseIdentifier));
    assert(ui.modals[browseDialogIdentifier]);
    auto selector = ui.created[browseDialogIdentifier].modal.fileSelector;
    assert(selector.mode == UiFileSelectorMode.file);
    assert(selector.initialDirectory == buildPath(game, "scene"));
    assert(selector.acceptsFile("rock.GLB") && !selector.acceptsFile("icon.png"));
    closeSelector(ui, controller, buildPath(game, "scene", "models", "rock.glb"));
    assert(!ui.modals[browseDialogIdentifier] && ui.modals[modelerAddDialogIdentifier]);
    assert(ui.texts[modelerAddFileIdentifier] == buildPath(game, "scene", "models", "rock.glb"));
    ui.texts[modelerAddNameIdentifier] = "Rock";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(!ui.modals[modelerAddDialogIdentifier]);
    assert(entities().length == 4 && entities()[3]["name"].str == "Rock");
    assert(entities()[3]["components"].array[0]["properties"]["scene"].str == "content://@scene:models/rock.glb");

    // A model from outside the project is copied into scene/models, with the files a glTF names.
    string outside = buildPath(root, "downloads");
    mkdirRecurse(outside);
    string crate = buildPath(outside, "crate.gltf");
    enum triangle = `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` ~
        `"nodes":[{"name":"Crate","mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` ~
        `"buffers":[{"byteLength":36,"uri":"crate.bin"}],"bufferViews":[{"buffer":0,"byteLength":36}],` ~
        `"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",` ~
        `"min":[0,0,0],"max":[1,1,0]}]}`;
    write(crate, triangle);
    float[9] vertices = [0, 0, 0, 1, 0, 0, 0, 1, 0];
    write(buildPath(outside, "crate.bin"), vertices[]);
    write(buildPath(game, "scene", "models", "rock.gltf"), "another rock");
    write(buildPath(outside, "rock.gltf"), triangle);
    ProjectComposition composition = readProjectComposition(project);
    string icon = buildPath(outside, "star.png");
    write(icon, "star");
    assert(importProjectIcon(composition, icon, error) == "content://@asset:icons/star.png", error);
    string imported = buildPath(game, "asset", "icons", "star.png");
    assert(readText(imported) == "star");
    assert(importProjectIcon(composition, imported, error) == "content://@asset:icons/star.png", error);
    write(icon, "new star");
    assert(importProjectIcon(composition, icon, error) == "content://@asset:icons/star-2.png", error);
    assert(readText(imported) == "star");
    string placed = buildPath(game, "scene", "models", "crate.gltf");
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    chooseKind(modelerAddAssetFile);
    ui.texts[modelerAddFileIdentifier] = crate;
    ui.texts[modelerAddNameIdentifier] = "Crate";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(ui.modals[modelImportDialog] && !exists(placed));
    assert(ui.texts[modelImportDialog ~ ".status"].canFind("Ready"), ui.texts[modelImportDialog ~ ".status"]);
    assert(ui.itemsByControl[modelImportDialog ~ ".tree"].canFind!(id => ui.items[id].text == "Crate"));
    controller.onUiEvent(buttonEvent(modelImportDialog ~ ".apply"));
    assert(!ui.modals[modelImportDialog] && readText(placed) == triangle);
    assert(read(buildPath(game, "scene", "models", "crate.bin")) == cast(void[])vertices[]);
    auto beforeReimport = readText(prefabPath);
    selectRow(rowNamed("Crate"));
    assert(ui.enabled[reimportModel]);
    write(crate, triangle.replace("Crate", "Updated"));
    controller.onUiEvent(buttonEvent(reimportModel));
    assert(ui.modals[modelImportDialog] && readText(placed) == triangle);
    controller.onUiEvent(buttonEvent(modelImportDialog ~ ".apply"));
    assert(readText(placed).canFind("Updated") && readText(prefabPath) == beforeReimport);

    // A built-in shape has no source, so Reimport is off and the inspector says why, unless one was linked.
    selectRow(rowNamed("Box"));
    assert(!ui.enabled[reimportModel] && ui.visible[reimportNote]);
    string linkedBox = buildPath(game, ".bluelava", "imports", "designer", "box.x3d.json");
    mkdirRecurse(dirName(linkedBox));
    write(linkedBox, `{"source":"../../box.x3d","refreshDependencies":true,"dependencies":[]}`);
    selectRow(rowNamed("Crate"));
    selectRow(rowNamed("Box"));
    assert(ui.enabled[reimportModel] && !ui.visible[reimportNote]);
    remove(linkedBox);

    // The dialog lists every placement. Cancel changes nothing, and an import keeps each override.
    selectRow(rowNamed("Crate"));
    assert(ui.enabled[reimportModel] && !ui.visible[reimportNote]);
    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    ui.texts[modelerXIdentifier] = "7";
    UiEvent moved;
    moved.kind = UiEventKind.focusLost;
    moved.controlIdentifier = modelerXIdentifier;
    controller.onUiEvent(moved);
    assert(entities()[$ - 1]["components"].array[1]["properties"]["translationX"].integer == 7);
    string twoPlacements = readText(prefabPath);
    string lastGood = readText(placed);
    string record = readText(buildPath(game, ".bluelava", "imports", "models", "crate.gltf.json"));
    bool listed(string text)
    {
        return ui.itemsByControl[modelImportDialog ~ ".tree"].canFind!(id => ui.items[id].text == text);
    }
    void cancelImport()
    {
        cancelled.controlIdentifier = modelImportDialog;
        ui.modals[modelImportDialog] = false;
        controller.onUiEvent(cancelled);
        assert(readText(placed) == lastGood && readText(prefabPath) == twoPlacements);
        assert(readText(buildPath(game, ".bluelava", "imports", "models", "crate.gltf.json")) == record);
    }
    write(crate, triangle.replace("Crate", "Third"));
    controller.onUiEvent(buttonEvent(reimportModel));
    assert(ui.enabled[modelImportDialog ~ ".apply"]);
    assert(ui.texts[modelImportDialog ~ ".target"].canFind("Updates 2 placements"));
    assert(listed("Placements to update (2)") && listed("Crate (crate) in prefab meadow") &&
        listed("Crate copy (crate-2) in prefab meadow"));
    cancelImport();

    // A missing source keeps Apply off until the author picks a file that loads.
    string found = buildPath(outside, "moved", "crate.gltf");
    mkdirRecurse(dirName(found));
    rename(crate, found);
    controller.onUiEvent(buttonEvent(reimportModel));
    assert(ui.modals[modelImportDialog] && !ui.enabled[modelImportDialog ~ ".apply"]);
    assert(ui.texts[modelImportDialog ~ ".source"] == "Source missing: " ~ crate);
    assert(listed("Placements to update (2)"));
    controller.onUiEvent(buttonEvent(modelImportDialog ~ ".apply"));
    assert(ui.modals[modelImportDialog]);
    cancelImport();
    controller.onUiEvent(buttonEvent(reimportModel));
    controller.onUiEvent(buttonEvent(modelImportDialog ~ ".choose"));
    closeSelector(ui, controller, found);
    assert(!ui.enabled[modelImportDialog ~ ".apply"] && ui.texts[modelImportDialog ~ ".source"] == found);
    write(buildPath(dirName(found), "crate.bin"), vertices[]);
    controller.onUiEvent(buttonEvent(modelImportDialog ~ ".reload"));
    assert(ui.enabled[modelImportDialog ~ ".apply"], ui.texts[modelImportDialog ~ ".status"]);
    controller.onUiEvent(buttonEvent(modelImportDialog ~ ".apply"));
    assert(!ui.modals[modelImportDialog] && readText(placed).canFind("Third"));
    assert(readText(prefabPath) == twoPlacements);
    rename(found, crate);
    write(buildPath(game, ".bluelava", "imports", "models", "crate.gltf.json"), record);
    assert(importSceneAsset(composition, crate, error) == "@scene:models/crate.gltf", error);
    assert(importSceneAsset(composition, buildPath(outside, "rock.gltf"), error) == "@scene:models/rock-2.gltf", error);
    assert(readText(buildPath(game, "scene", "models", "rock.gltf")) == "another rock");
    assert(importSceneAsset(composition, buildPath(outside, "rock.gltf"), error) == "@scene:models/rock-2.gltf", error);
    assert(importSceneAsset(composition, buildPath(outside, "missing.obj"), error) is null && error.length != 0);
}

// The edit history keeps each file's text before and after an edit, so undo and redo write the
// files back byte for byte, drop edits that changed nothing, and clear redo on a new edit.
unittest
{
    import bluelava.designer.edit_history : EditHistory, FileState, captureFiles;

    string root = scratchDirectory("edit-history");
    scope (exit) rmdirRecurse(root);
    string a = buildPath(root, "a.json");
    string b = buildPath(root, "b.json");
    write(a, "{\n  \"z\": 1,\n  \"a\": 2\n}\n");
    auto history = new EditHistory();
    assert(!history.canUndo && !history.canRedo);

    FileState[] before = captureFiles([a, b, a]);
    assert(before.length == 2 && before[0].exists && !before[1].exists);
    write(a, "{\n  \"z\": 5,\n  \"a\": 2\n}\n");
    write(b, "new");
    assert(history.record("First", before));
    assert(!history.record("Nothing", captureFiles([a, b])));
    assert(history.undoLabel == "First");

    string label;
    string error;
    assert(history.undo(label, error) && label == "First", error);
    assert(readText(a) == "{\n  \"z\": 1,\n  \"a\": 2\n}\n" && !exists(b));
    assert(history.canRedo && !history.canUndo);
    assert(history.redo(label, error), error);
    assert(readText(a) == "{\n  \"z\": 5,\n  \"a\": 2\n}\n" && readText(b) == "new");

    assert(history.undo(label, error));
    before = captureFiles([a]);
    write(a, "other");
    assert(history.record("Second", before));
    assert(!history.canRedo && !history.redo(label, error) && error == "Nothing to redo.");

    foreach (step; 0 .. EditHistory.limit + 5)
    {
        before = captureFiles([a]);
        write(a, step.to!string);
        history.record("Step", before);
    }
    size_t undone;
    while (history.undo(label, error))
    {
        undone++;
    }
    assert(undone == EditHistory.limit);
}

// The Property Inspector edits a component's own properties with an input of each kind, writes
// them to the prefab, and Ctrl+Z / Ctrl+Y undo and redo Modeler and UI Designer edits.
unittest
{
    import bluelava.designer.edit_history : EditHistory;
    import bluelava.designer.projects : PropertyEditor, propertyEditor, writeComponentProperty;
    import std.json : JSONValue, parseJSON;

    assert(propertyEditor(JSONValue(true)) == PropertyEditor.checkbox);
    assert(propertyEditor(JSONValue(2.5)) == PropertyEditor.number);
    assert(propertyEditor(JSONValue("x")) == PropertyEditor.text);
    assert(propertyEditor(parseJSON("[1, 0.5, 0]")) == PropertyEditor.vector);
    assert(propertyEditor(parseJSON("[1]")) == PropertyEditor.json);
    assert(propertyEditor(parseJSON(`{"a": 1}`)) == PropertyEditor.json);

    string root = scratchDirectory("modeler-properties");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "harbor");
    writeBareProject(project, "harbor", "Harbor");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "ui"));
    write(buildPath(game, "manifest.json"), `{"identifier": "harbor", "title": "Harbor",
        "startupDomains": [{"identifier": "dock", "name": "Dock"}],
        "startupInstances": [{"domainIdentifier": "dock", "prefabIdentifier": "harbor"}]}`);
    string prefabPath = buildPath(game, "prefab", "harbor.json");
    write(prefabPath, `{"identifier": "harbor", "displayName": "Harbor", "entities": [
        {"localId": "lamp", "name": "Lamp", "components": [
            {"typeIdentifier": "bluelava.scene.mount", "properties": {"scene": "content://@scene:lamp.x3d"}},
            {"typeIdentifier": "bluelava.light.point", "properties": {"on": true, "intensity": 2,
                "color": [1, 0.5, 0], "label": "Dock lamp"}},
            {"typeIdentifier": "bluelava.scene.transform", "properties": {"translationX": 1}}]}]}`);
    string hud = buildPath(game, "ui", "hud.json");
    write(hud, "{\n  \"identifier\": \"hud\",\n  \"root\": {\n    \"kind\": \"column\",\n" ~
        "    \"identifier\": \"root\",\n    \"children\": []\n  }\n}\n");
    string original = readText(prefabPath);

    // The writer keeps the other properties and the file's member order.
    string error;
    string copyPath = buildPath(root, "copy.json");
    write(copyPath, original);
    assert(writeComponentProperty(copyPath, "lamp", 1, "intensity", JSONValue(3), error), error);
    JSONValue copied = parseJSON(readText(copyPath));
    assert(copied["entities"].array[0]["components"].array[1]["properties"]["intensity"].integer == 3);
    assert(copied["entities"].array[0]["components"].array[1]["properties"]["label"].str == "Dock lamp");
    assert(readText(copyPath).indexOf(`"on":true,"intensity":3,"color":[1,0.5,0],"label":"Dock lamp"`) >= 0,
        readText(copyPath));
    assert(!writeComponentProperty(copyPath, "lamp", 9, "x", JSONValue(1), error) && error.length != 0);
    assert(!writeComponentProperty(copyPath, "nobody", 0, "x", JSONValue(1), error) && error.length != 0);

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    UiEvent page;
    page.kind = UiEventKind.activated;
    page.controlIdentifier = moduleModelerIdentifier;
    controller.onUiEvent(page);

    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    JSONValue lightProperties()
    {
        return parseJSON(readText(prefabPath))["entities"].array[0]["components"].array[1]["properties"];
    }
    string field(size_t index, size_t element = size_t.max)
    {
        return DesignerController.propertyFieldIdentifier(index, element);
    }
    void commit(string identifier)
    {
        UiEvent left;
        left.kind = UiEventKind.focusLost;
        left.controlIdentifier = identifier;
        controller.onUiEvent(left);
    }

    // Properties show sorted by name: color, intensity, label, on.
    selectRow("light.point");
    assert(ui.created[field(0, 0)].kind == UiControlKind.textField);
    assert(ui.texts[field(0, 0)] == "1" && ui.texts[field(0, 1)] == "0.5" && ui.texts[field(0, 2)] == "0");
    assert(field(0, 3) !in ui.created);
    assert(ui.texts[field(1)] == "2" && ui.texts[field(2)] == "Dock lamp");
    assert(ui.created[field(3)].kind == UiControlKind.checkbox && ui.values[field(3)] == 1);
    assert(ui.texts[modelerDetailsIdentifier] == "");

    ui.texts[field(1)] = "4.5";
    commit(field(1));
    assert(lightProperties()["intensity"].floating == 4.5);
    assert(lightProperties()["label"].str == "Dock lamp");
    string afterIntensity = readText(prefabPath);

    // The component stays selected and its editors show the saved value.
    assert(ui.texts[field(1)] == "4.5");
    ui.texts[field(0, 1)] = "0.25";
    commit(field(0, 1));
    assert(lightProperties()["color"].array[1].floating == 0.25);
    UiEvent toggled;
    toggled.kind = UiEventKind.checkboxChanged;
    toggled.controlIdentifier = field(3);
    toggled.value = 0;
    controller.onUiEvent(toggled);
    assert(lightProperties()["on"].type == JSONType.false_);
    ui.texts[field(2)] = "Pier lamp";
    commit(field(2));
    assert(lightProperties()["label"].str == "Pier lamp");

    // A bad number is put back and writes nothing; an unchanged field records no step.
    string saved = readText(prefabPath);
    ui.texts[field(1)] = "bright";
    commit(field(1));
    assert(readText(prefabPath) == saved && ui.texts[field(1)] == "4.5");
    assert(ui.texts[statusIdentifier].canFind("must be a number"));
    commit(field(1));

    // Pressing the viewport saves a typed property, or puts back a bad one. The scene loads again only
    // on the release, because loading replaces the pane that is handling the press.
    import bluelava.designer.modeling : DomainViewport;

    static final class LoadCounter : BlackHole!DomainViewport
    {
        size_t loads;
        size_t domain = size_t.max;
        size_t selected;

        override void load(const ProjectComposition composition, size_t row)
        {
            ++loads;
            domain = row;
        }

        override void select(size_t node, size_t[] rows = null)
        {
            selected = node;
        }

        override size_t loadedDomain()
        {
            return domain;
        }
    }
    auto scene = new LoadCounter;
    controller.attachViewport(scene);
    selectRow("light.point");
    size_t lamp = scene.selected;
    ui.fieldEdits[field(1)] = UiTextEdit.selectAll;
    void pressWhileTyping(string text)
    {
        UiEvent entered;
        entered.kind = UiEventKind.focusGained;
        entered.control = ui.findControl(field(1));
        entered.controlIdentifier = field(1);
        controller.onUiEvent(entered);
        ui.texts[field(1)] = text;
        size_t destroyed = ui.destroyed;
        size_t loads = scene.loads;
        controller.viewportPressed();
        assert(ui.destroyed == destroyed && scene.loads == loads);
        // The field's own event follows, and records nothing more.
        entered.kind = UiEventKind.focusLost;
        controller.onUiEvent(entered);
    }
    size_t loaded = scene.loads;
    pressWhileTyping("dim");
    controller.viewportReleased();
    assert(readText(prefabPath) == saved && ui.texts[field(1)] == "4.5" && scene.loads == loaded);
    pressWhileTyping("9");
    assert(lightProperties()["intensity"].integer == 9 && ui.texts[field(1)] == "9");
    controller.viewportPick([lamp], false, false);
    assert(ui.texts[modelerEntityIdentifier] == "Lamp" && scene.loads == loaded);
    controller.viewportReleased();
    assert(scene.loads == loaded + 1 && scene.selected == lamp);
    controller.viewportReleased();
    assert(scene.loads == loaded + 1);
    selectRow("light.point");
    assert(controller.undo() && readText(prefabPath) == saved && ui.texts[field(1)] == "4.5");

    // Each commit is one undo step, back to the file as it was byte for byte.
    assert(controller.undo() && lightProperties()["label"].str == "Dock lamp");
    assert(ui.texts[statusIdentifier] == "Undid Edit label.");
    assert(ui.texts[field(2)] == "Dock lamp");
    assert(controller.undo() && lightProperties()["on"].type == JSONType.true_);
    assert(ui.values[field(3)] == 1);
    assert(controller.undo() && readText(prefabPath) == afterIntensity);
    assert(controller.undo() && readText(prefabPath) == original);
    assert(ui.texts[field(1)] == "2");
    assert(!controller.undo() && ui.texts[statusIdentifier] == "Nothing to undo.");
    assert(controller.redo() && readText(prefabPath) == afterIntensity);
    assert(controller.redo() && lightProperties()["color"].array[1].floating == 0.25);

    // Existing mounts gain the mesh controls without rewriting their prefab until edited.
    selectRow("scene.mount");
    string beforeMesh = readText(prefabPath);
    foreach (index, value; ["Near", "Hip", "Smile=0.25, Blink=0.75", "Near,Far", "10"])
    {
        ui.texts[field(index)] = value;
        commit(field(index));
        assert(ui.texts[field(index)] == value);
    }
    auto mesh = parseJSON(readText(prefabPath))["entities"][0]["components"][0]["properties"];
    assert(mesh["scene"].str == "content://@scene:lamp.x3d");
    assert(mesh["skinNode"].str == "Near" && mesh["skeletonRoot"].str == "Hip");
    assert(mesh["morphWeights"].str == "Smile=0.25, Blink=0.75");
    assert(mesh["lodMeshes"].str == "Near,Far" && mesh["lodThresholds"].str == "10");
    assert(controller.undo() && ui.texts[field(4)] == "");
    assert(controller.redo() && ui.texts[field(4)] == "10");
    foreach (_; 0 .. 5)
        assert(controller.undo());
    assert(readText(prefabPath) == beforeMesh);
    selectRow("light.point");

    // Ctrl+Z and Ctrl+Y arrive as input actions; entity edits are undone the same way.
    InputActionState pressed;
    pressed.phase = InputActionPhase.pressed;
    pressed.action = "designer.edit.undo";
    controller.onInputAction(pressed);
    assert(readText(prefabPath) == afterIntensity);
    pressed.action = "designer.edit.redo";
    controller.onInputAction(pressed);
    assert(lightProperties()["color"].array[1].floating == 0.25);

    selectRow("Lamp");
    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    assert(parseJSON(readText(prefabPath))["entities"].array.length == 2);
    assert(controller.undo() && parseJSON(readText(prefabPath))["entities"].array.length == 1);
    assert(controller.redo() && parseJSON(readText(prefabPath))["entities"].array.length == 2);
    selectRow("Lamp copy");
    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assert(parseJSON(readText(prefabPath))["entities"].array.length == 1);
    assert(controller.undo() && parseJSON(readText(prefabPath))["entities"].array.length == 2);

    // The transform component points at Position, Rotation and Scale instead.
    selectRow("scene.transform");
    assert(ui.texts[modelerDetailsIdentifier].canFind("Position"));
    assert(field(0) !in ui.created && field(0, 0) !in ui.created);

    // The UI Designer has a history for each interface file.
    page.controlIdentifier = moduleDesignerIdentifier;
    controller.onUiEvent(page);
    string hudOriginal = readText(hud);
    controller.onUiEvent(buttonEvent(designerToolPrefix ~ "label"));
    assert(controller.openInterface().nodes.length == 2);
    ui.texts[designerTextField] = "Score";
    UiEvent left;
    left.kind = UiEventKind.focusLost;
    left.controlIdentifier = designerTextField;
    controller.onUiEvent(left);
    assert(readText(hud).canFind("Score"));
    assert(controller.undo() && !readText(hud).canFind("Score"));
    assert(controller.openInterface().nodes.length == 2 && ui.texts[designerTextField] == "Label");
    assert(controller.undo() && readText(hud) == hudOriginal);
    assert(controller.openInterface().nodes.length == 1);
    assert(controller.redo() && controller.openInterface().nodes.length == 2);
    assert(controller.redo() && readText(hud).canFind("Score"));
}

// The Property Inspector's captions: readable names, on as many lines as they need, with the key
// from the file in each control's description.
unittest
{
    import bluelava.designer.projects : PropertyEditor;
    import std.algorithm.iteration : map;
    import std.array : array, join;
    import std.json : JSONValue, parseJSON;

    assert(propertyDisplayName("intensity") == "Intensity");
    assert(propertyDisplayName("fixedDeltaNanoseconds") == "Fixed delta nanoseconds");
    assert(propertyDisplayName("translationX") == "Translation X");
    assert(propertyDisplayName("max_angular-speed") == "Max angular speed");
    assert(propertyDisplayName("meshURL") == "Mesh URL");
    assert(propertyDisplayName("URLPath") == "URL path");
    assert(propertyDisplayName("world2D") == "World 2D");
    assert(propertyDisplayName("x") == "X" && propertyDisplayName("_") == "_");

    // Every letter stays, words stay whole while they fit, and each line fits.
    enum key = "enableContinuousCollisionDetectionForFastMovingBodies";
    string name = propertyDisplayName(key);
    string[] lines = propertyNameLines(name, 212);
    assert(lines.length > 1 && lines.join(" ") == name, lines.to!string);
    assert(propertyNameLines("Volume", 212) == ["Volume"] && propertyNameLines("", 212) == [""]);
    string unbroken = "supercalifragilisticexpialidocioussupercalifragilistic";
    assert(propertyNameLines(unbroken, 212).length > 1 && propertyNameLines(unbroken, 212).join == unbroken);
    assert(propertyNameLines("ééééééééééé", 30).join == "ééééééééééé");

    const(string)[] shownLines(const UiControlDescription row, string identifier)
    {
        const(UiControlDescription)* found = findDescription(row, identifier);
        assert(found !is null, identifier);
        return found.children.map!(child => child.text).array;
    }
    // A long name is above its input, in a column, so the two cannot overlap.
    UiControlDescription number = componentPropertyEditor(3, key, JSONValue(2), PropertyEditor.number);
    assert(number.kind == UiControlKind.column && number.children.length == 2);
    assert(shownLines(number, "designer.modeler.property.3.name") == lines);
    assert(number.children[1].children[0].identifier == "designer.modeler.property.3");
    assert(number.children[1].children[0].accessibilityName == name);
    assert(number.children[1].children[0].accessibilityDescription.canFind(key));
    assert(number.children[0].children[0].accessibilityDescription.canFind(key));

    // A short checkbox name is the checkbox's own text; a long one stands beside it on lines.
    UiControlDescription box = componentPropertyEditor(0, "allowSleep", JSONValue(true), PropertyEditor.checkbox);
    assert(box.children[0].text == "Allow sleep" && box.children[0].value == 1);
    box = componentPropertyEditor(0, key, JSONValue(false), PropertyEditor.checkbox);
    const(UiControlDescription)* control = findDescription(box, "designer.modeler.property.0");
    assert(control.kind == UiControlKind.checkbox && control.text.length == 0 && control.accessibilityName == name);
    assert(shownLines(box, "designer.modeler.property.0.name").join(" ") == name);

    // The editors scroll in the height the inspector has left.
    UiControlDescription root = designerInterface();
    assert(findDescription(root, modelerPropertiesIdentifier).overflow == UiOverflow.scroll);
}

// Audio sources in the Domain Modeler: added to the selected entity or to a new one, edited with
// the project's sounds and the runtime's defaults, removed, undone, and kept when reopened.
unittest
{
    import bluelava.designer.projects : audioSourceProblem;
    import std.array : replace;
    import std.json : JSONValue, parseJSON;

    assert(audioSourceProblem("gain", JSONValue(0)) is null && audioSourceProblem("gain", JSONValue(-1)) !is null);
    assert(audioSourceProblem("gain", JSONValue(double.nan)) !is null);
    assert(audioSourceProblem("pitch", JSONValue(4)) is null && audioSourceProblem("pitch", JSONValue(0)) !is null);
    assert(audioSourceProblem("pitch", JSONValue(4.5)) !is null);
    assert(audioSourceProblem("group", JSONValue(" ")) !is null);

    string root = scratchDirectory("modeler-audio");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "harbor");
    writeBareProject(project, "harbor", "Harbor");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "audio", "sea"));
    write(buildPath(game, "audio", "bell.wav"), "RIFF");
    write(buildPath(game, "audio", "sea", "waves.ogg"), "OggS");
    string manifestPath = buildPath(game, "manifest.json");
    write(manifestPath, `{"identifier": "harbor", "title": "Harbor", "custom": {"keep": [1, 2]},
        "requiredCapabilities": ["bluelava.scene.presentation"],
        "startupDomains": [{"identifier": "dock", "name": "Dock"}],
        "startupInstances": [{"domainIdentifier": "dock", "prefabIdentifier": "harbor"}]}`);
    string prefabPath = buildPath(game, "prefab", "harbor.json");
    write(prefabPath, `{"identifier": "harbor", "displayName": "Harbor", "note": "mine", "entities": [
        {"localId": "buoy", "name": "Buoy", "components": [
            {"typeIdentifier": "bluelava.scene.mount", "properties": {"scene": "content://@scene:buoy.x3d"}}]}]}`);
    string original = readText(prefabPath);
    string originalManifest = readText(manifestPath);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    FakeUi ui;
    DesignerController controller;
    void openDesigner()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
        controller.startup(null);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    JSONValue component(size_t entity)
    {
        return parseJSON(readText(prefabPath))["entities"].array[entity]["components"].array[$ - 1];
    }
    // The settings in the order the inspector shows them.
    enum { sound, volume, loop, autoplay, spatial, x, y, z, group, pitch, streaming }
    string field(size_t index)
    {
        return DesignerController.propertyFieldIdentifier(index);
    }
    void commit(size_t index, string text)
    {
        ui.texts[field(index)] = text;
        UiEvent left;
        left.kind = UiEventKind.focusLost;
        left.controlIdentifier = field(index);
        controller.onUiEvent(left);
    }
    void check(size_t index, bool on)
    {
        UiEvent toggled;
        toggled.kind = UiEventKind.checkboxChanged;
        toggled.controlIdentifier = field(index);
        toggled.value = on ? 1 : 0;
        controller.onUiEvent(toggled);
    }
    void choose(ulong item)
    {
        UiEvent chosen;
        chosen.kind = UiEventKind.dropdownSelectionChanged;
        chosen.controlIdentifier = field(sound);
        chosen.itemId = item;
        controller.onUiEvent(chosen);
    }

    openDesigner();
    selectRow("Buoy");
    assert(ui.visible[entityAdd]);
    pickAttachment(controller, ui, "Audio source");
    assert(component(0)["typeIdentifier"].str == "bluelava.audio.source");
    JSONValue manifest = parseJSON(readText(manifestPath));
    assert(manifest["optionalCapabilities"].array.canFind(JSONValue("bluelava.audio")));
    // Without this setting the Player renders a domain's sounds but sends them nowhere.
    JSONValue output = manifest["settings"].array[0];
    assert(output["identifier"].str == "bluelava.audio.output" && output["defaultValue"].boolean);
    assert(manifest["requiredCapabilities"].array.length == 1 && manifest["custom"]["keep"].array.length == 2);

    // The new source is selected and shows every setting, with the runtime's defaults.
    assert(ui.visible[entityRemove]);
    assert(ui.created[field(sound)].kind == UiControlKind.dropdown);
    assert(ui.created[field(sound)].dropdownItems.length == 3);
    assert(ui.created[field(sound)].dropdownItems[0].label == "None");
    assert(ui.created[field(sound)].dropdownItems[2].label == "sea/waves.ogg");
    assert(ui.dropdownChoice[field(sound)] == 1);
    assert(ui.texts[field(volume)] == "1" && ui.texts[field(pitch)] == "1" && ui.texts[field(group)] == "effects");
    foreach (index; [loop, autoplay, spatial, streaming])
    {
        assert(ui.created[field(index)].kind == UiControlKind.checkbox && ui.values[field(index)] == 0);
    }

    // A project that turned the output off keeps its choice.
    string silent = readText(manifestPath).replace(`"defaultValue": true`, `"defaultValue": false`);
    write(manifestPath, silent);
    choose(3);
    assert(readText(manifestPath) == silent && silent.canFind("false"));
    commit(volume, "0.4");
    check(loop, true);
    check(autoplay, true);
    check(spatial, true);
    commit(x, "2.5");
    commit(group, "ambient");
    JSONValue saved = component(0)["properties"];
    assert(saved["resource"].str == "content://@audio:sea/waves.ogg" && saved["gain"].floating == 0.4);
    assert(saved["looping"].boolean && saved["autoplay"].boolean && saved["spatial"].boolean);
    assert(saved["x"].floating == 2.5 && saved["group"].str == "ambient");
    assert("streaming" !in saved.object, "an untouched setting is not written");

    // Values the Player would stop at are refused and put back.
    string good = readText(prefabPath);
    commit(volume, "-1");
    assert(ui.texts[statusIdentifier] == "Volume must be 0 or more." && ui.texts[field(volume)] == "0.4");
    assert(ui.created[modelerNoticeIdentifier].children[0].text == "Volume must be 0 or more.");
    commit(volume, "inf");
    commit(pitch, "0");
    commit(group, "");
    assert(readText(prefabPath) == good && ui.texts[field(group)] == "ambient");
    selectRow("Buoy");
    assert(modelerNoticeIdentifier !in ui.created);

    // One source for each entity: adding again selects it.
    selectRow("Buoy");
    pickAttachment(controller, ui, "Audio source");
    assert(readText(prefabPath) == good && ui.texts[statusIdentifier] == "Buoy already has an audio source.");
    assert(ui.visible[entityRemove]);

    // Everything is there after reopening, and a sound whose file is gone is named.
    openDesigner();
    selectRow("audio.source");
    assert(ui.dropdownChoice[field(sound)] == 3 && ui.texts[field(volume)] == "0.4");
    assert(ui.values[field(loop)] == 1 && ui.values[field(autoplay)] == 1 && ui.values[field(spatial)] == 1);
    remove(buildPath(game, "audio", "sea", "waves.ogg"));
    selectRow("audio.source");
    assert(ui.created[field(sound)].dropdownItems[$ - 1].label == "Missing: sea/waves.ogg");
    assert(readText(prefabPath) == good);

    // Removing leaves the entity's other components, and undo brings the source back.
    controller.onUiEvent(buttonEvent(entityRemove));
    assert(component(0)["typeIdentifier"].str == "bluelava.scene.mount");
    assert(controller.undo() && readText(prefabPath) == good);

    // With a domain selected the source goes on an entity of its own, also from the Add dialog.
    selectRow("Domain: Dock");
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    UiEvent soundChoice;
    soundChoice.kind = UiEventKind.collectionSelectionChanged;
    soundChoice.controlIdentifier = modelerAddKindsIdentifier;
    soundChoice.itemId = 900_000 + modelerAddAudioSource;
    controller.onUiEvent(soundChoice);
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    JSONValue entity = parseJSON(readText(prefabPath))["entities"].array[1];
    assert(entity["name"].str == "Sound" && entity["localId"].str == "sound");
    assert(entity["components"].array[0]["typeIdentifier"].str == "bluelava.audio.source");
    assert(ui.visible[entityRemove]);
    assert(controller.undo() && readText(prefabPath) == good);
    assert(parseJSON(readText(prefabPath))["note"].str == "mine");

    // The first undo step of adding also takes the capability back out of the manifest.
    write(prefabPath, original);
    write(manifestPath, originalManifest);
    openDesigner();
    selectRow("Buoy");
    pickAttachment(controller, ui, "Audio source");
    assert(controller.undo() && readText(prefabPath) == original && readText(manifestPath) == originalManifest);
}

// Physics bodies and colliders can be attached in the Domain Modeler, keep transform authority,
// undo, and report invalid combinations before running.
unittest
{
    import bluelava.modules.physics.api : ColliderComponent, PhysicsMotion, PhysicsShape;

    assert(physicsColliderProblem(compatibleCollider(ProjectComposition.init, 0)) is null);
    ColliderComponent flat;
    flat.shape = PhysicsShape.box;
    flat.halfY = 0;
    assert(physicsColliderProblem(flat).canFind("half extents"));

    string root = scratchDirectory("modeler-physics");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "yard");
    writeBareProject(project, "yard", "Yard");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    string manifestPath = buildPath(game, "manifest.json");
    write(manifestPath, `{"identifier": "yard", "title": "Yard",
        "requiredCapabilities": ["bluelava.scene.presentation"],
        "startupDomains": [{"identifier": "yard", "name": "Yard"}],
        "startupInstances": [{"domainIdentifier": "yard", "prefabIdentifier": "yard"}]}`);
    string prefabPath = buildPath(game, "prefab", "yard.json");
    write(prefabPath, `{"identifier": "yard", "displayName": "Yard", "entities": [
        {"localId": "world", "name": "World", "components": [
            {"typeIdentifier": "bluelava.scene.instance", "properties": {"scene": "content://@scene:world.x3d"}}]},
        {"localId": "crate", "name": "Crate", "components": [
            {"typeIdentifier": "bluelava.scene.mount", "properties": {"scene": "content://@scene:designer/box.x3d"}},
            {"typeIdentifier": "bluelava.scene.transform", "properties": {"authority": "gameplay", "translationY": 3}}],
            "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]},
        {"localId": "walker", "name": "Walker", "components": [
            {"typeIdentifier": "bluelava.physics.body", "properties": {"motion": 1, "y": 0.5}},
            {"typeIdentifier": "bluelava.physics.collider", "properties": {"shape": 0, "radius": 0.5}}]}]}`);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    FakeUi ui;
    DesignerController controller;
    void openDesigner()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
        controller.startup(null);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text &&
                (!text.startsWith("physics.") || ui.items[ui.items[id].parentId].text == "Crate"))
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    JSONValue entity(string localId)
    {
        foreach (item; parseJSON(readText(prefabPath))["entities"].array)
        {
            if (item["localId"].str == localId)
            {
                return item;
            }
        }
        assert(false, localId);
    }
    JSONValue component(string localId, string type)
    {
        foreach (item; entity(localId)["components"].array)
        {
            if (item["typeIdentifier"].str == type)
            {
                return item;
            }
        }
        assert(false, type);
    }
    bool hasComponent(string localId, string type)
    {
        foreach (item; entity(localId)["components"].array)
        {
            if (item["typeIdentifier"].str == type)
            {
                return true;
            }
        }
        return false;
    }
    void addKind(ulong kind, string name = null)
    {
        controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
        UiEvent pick;
        pick.kind = UiEventKind.collectionSelectionChanged;
        pick.controlIdentifier = modelerAddKindsIdentifier;
        pick.itemId = 900_000 + kind;
        controller.onUiEvent(pick);
        if (name.length != 0)
        {
            ui.texts[modelerAddNameIdentifier] = name;
        }
        controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
        assert(!ui.modals[modelerAddDialogIdentifier], ui.texts[modelerAddErrorIdentifier]);
    }

    openDesigner();
    selectRow("Crate");
    pickAttachment(controller, ui, "Dynamic body");
    assert(hasComponent("crate", physicsBodyComponentType) && hasComponent("crate", physicsColliderComponentType));
    assert(component("crate", physicsBodyComponentType)["properties"]["motion"].integer ==
        cast(long) PhysicsMotion.dynamicBody);
    assert(component("crate", physicsColliderComponentType)["properties"]["shape"].integer ==
        cast(long) PhysicsShape.box);
    assert(component("crate", transformComponentType)["properties"]["authority"].str == "physics");
    assert(component("crate", physicsBodyComponentType)["properties"]["y"].integer == 3);
    assert(parseJSON(readText(manifestPath))["optionalCapabilities"].array.canFind(JSONValue("bluelava.physics")));
    assert(ui.texts[entityRemove] == "Remove body and collider");
    selectRow("physics.collider");
    controller.onUiEvent(buttonEvent(entityRemove));
    assert(hasComponent("crate", physicsColliderComponentType));
    assert(ui.texts[statusIdentifier].canFind("together"));
    selectRow("physics.body");
    controller.onUiEvent(buttonEvent(entityRemove));
    assert(!hasComponent("crate", physicsColliderComponentType));
    assert(!hasComponent("crate", physicsBodyComponentType));
    assert(component("crate", transformComponentType)["properties"]["authority"].str == "gameplay");
    assert(controller.undo() && hasComponent("crate", physicsBodyComponentType));
    assert(controller.redo() && !hasComponent("crate", physicsBodyComponentType));
    assert(controller.undo());

    selectRow("Crate");
    addKind(modelerAddStaticFloor);
    addKind(modelerAddFallingCrate, "Falling Crate");
    assert(hasComponent("floor", physicsBodyComponentType) && hasComponent("floor", physicsColliderComponentType));
    assert(component("floor", physicsBodyComponentType)["properties"]["motion"].integer == 0);
    assert(component("floor", transformComponentType)["properties"]["authority"].str == "gameplay");
    assert(hasComponent("falling-crate", physicsBodyComponentType));
    assert(component("falling-crate", physicsBodyComponentType)["properties"]["motion"].integer == 1);
    assert(component("falling-crate", transformComponentType)["properties"]["authority"].str == "physics");
    assert(component("falling-crate", transformComponentType)["properties"]["translationY"].integer == 3);

    // Reopen and confirm the authored bodies survived.
    openDesigner();
    auto composition = readProjectComposition(project);
    assert(physicsProblems(composition).length == 0, physicsProblems(composition).to!string);

    // Walker, a dynamic body without a transform, runs as it is. With a transform it needs physics authority.
    assert(writeTransformAuthority(prefabPath, "crate", "gameplay", error), error);
    assert(physicsProblems(readProjectComposition(project)).canFind!(problem =>
        problem.canFind("Crate is a dynamic body")));
    assert(writeTransformAuthority(prefabPath, "crate", "physics", error), error);

    // A collider with no body is reported before Run.
    selectRow("Crate");
    // Simulate a prefab edited outside the Inspector. The Inspector removes the pair together.
    import bluelava.designer.projects : removeComponent;
    size_t bodyIndex;
    foreach (i, c; parseJSON(readText(prefabPath))["entities"][1]["components"].array)
        if (c["typeIdentifier"].str == physicsBodyComponentType) bodyIndex = i;
    assert(removeComponent(prefabPath, "crate", bodyIndex, error), error);
    openDesigner();
    assert(!hasComponent("crate", physicsBodyComponentType) && hasComponent("crate", physicsColliderComponentType));
    controller.startDesignerCommand(DesignerCommand.run);
    assert(ui.texts[statusIdentifier].canFind("collider without a physics body"), ui.texts[statusIdentifier]);
}

// Reading a project with many entities takes time in proportion to its size, and still finds the game
// camera and the entities that are in no scene.
unittest
{
    import core.time : MonoTime, seconds;

    string root = scratchDirectory("large-project");
    scope (exit) rmdirRecurse(root);
    string game = buildPath(root, "large", "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier": "large", "title": "Large",
        "startupDomains": [{"identifier": "field", "name": "Field"}],
        "startupInstances": [{"domainIdentifier": "field", "prefabIdentifier": "field"}]}`);
    enum placed = 2000;
    auto entities = appender!string;
    entities.put(`{"localId": "world", "name": "World", "components": [
        {"typeIdentifier": "bluelava.scene.instance", "properties": {"scene": "content://@scene:world.x3d"}},
        {"typeIdentifier": "bluelava.scene.view"}],
        "relationships": [{"name": "bluelava.scene.camera", "targetLocalId": "item-7"}]}`);
    foreach (index; 0 .. placed)
    {
        entities.put(`, {"localId": "item-` ~ index.to!string ~ `", "name": "Item ` ~ index.to!string ~
            `", "components": [{"typeIdentifier": "bluelava.scene.transform", "properties": {}},
            {"typeIdentifier": "bluelava.scene.mount", "properties": {}},
            {"typeIdentifier": "bluelava.physics.body", "properties": {}},
            {"typeIdentifier": "bluelava.physics.collider", "properties": {}}]`);
        // The last one is in no scene.
        if (index != placed - 1)
            entities.put(`, "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]`);
        entities.put("}");
    }
    write(buildPath(game, "prefab", "field.json"),
        `{"identifier": "field", "displayName": "Field", "entities": [` ~ entities[] ~ `]}`);

    immutable started = MonoTime.currTime;
    ProjectComposition composition = readProjectComposition(buildPath(root, "large"));
    immutable elapsed = MonoTime.currTime - started;
    assert(composition.nodes.count!(node => node.kind == CompositionNodeKind.entity) == placed + 1);
    auto cameras = composition.nodes.filter!(node => node.gameCamera).array;
    assert(cameras.length == 1 && cameras[0].localId == "item-7");
    assert(composition.problems.count!(problem => problem.canFind("in no scene")) == 1);
    // This takes well under a second. Searching the project again for each entity takes about a minute.
    assert(elapsed < 10.seconds, elapsed.toString());
}

// An added camera is used by the game once the author chooses it. One camera at a time is used in a scene,
// the hierarchy marks it, and deleting it or copying the scene leaves no stale choice.
unittest
{
    string root = scratchDirectory("modeler-game-camera");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "trench");
    string game = buildPath(project, "project", "game");
    string prefabPath = buildPath(game, "prefab", "trench.json");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(project, "project.json"), `{"projectIdentifier": "trench"}`);
    write(buildPath(game, "manifest.json"), `{"identifier": "trench", "title": "Trench",
        "startupDomains": [{"identifier": "deep", "name": "Deep"}],
        "startupInstances": [{"domainIdentifier": "deep", "prefabIdentifier": "trench"}]}`);
    write(prefabPath, `{"identifier": "trench", "displayName": "Trench", "entities": [
        {"localId": "world", "name": "World", "components": [{"typeIdentifier": "bluelava.scene.instance",
            "properties": {"scene": "content://@scene:world.x3d"}}, {"typeIdentifier": "bluelava.scene.view"}],
         "relationships": [{"name": "game.owner", "targetLocalId": "pearl"}]},
        {"localId": "pearl", "name": "Pearl", "components": [{"typeIdentifier": "bluelava.scene.mount",
            "properties": {"scene": "content://@scene:designer/sphere.x3d"}}],
         "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]}]}`);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    void addCamera(string name)
    {
        controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
        UiEvent pick;
        pick.kind = UiEventKind.collectionSelectionChanged;
        pick.controlIdentifier = modelerAddKindsIdentifier;
        pick.itemId = 900_000 + modelerAddCamera;
        controller.onUiEvent(pick);
        ui.texts[modelerAddNameIdentifier] = name;
        controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
        assert(!ui.modals[modelerAddDialogIdentifier], ui.texts[modelerAddErrorIdentifier]);
    }
    string gameCamera(string localId = "world")
    {
        foreach (node; readProjectComposition(project).nodes)
        {
            if (node.kind == CompositionNodeKind.entity && node.localId == localId)
            {
                return node.sceneCamera;
            }
        }
        assert(false, localId);
    }

    selectRow("Pearl");
    assert(!ui.visible[modelerCameraIdentifier]);
    addCamera("Lookout");
    assert(ui.texts[statusIdentifier].canFind("Use in game"));
    assert(ui.visible[modelerCameraIdentifier] && ui.texts[modelerCameraUseIdentifier] == "Use in game");
    assert(ui.texts[modelerCameraNoteIdentifier].canFind("does not use this camera. It uses the view of World."));
    assert(gameCamera() is null);

    string before = readText(prefabPath);
    controller.onUiEvent(buttonEvent(modelerCameraUseIdentifier));
    assert(gameCamera() == "lookout", ui.texts[statusIdentifier]);
    assert(ui.texts[modelerCameraNoteIdentifier] == "The game uses this camera.");
    assert(ui.texts[modelerCameraUseIdentifier] == "Stop using in game");
    assert(controller.undo() && readText(prefabPath) == before);
    assert(controller.redo() && gameCamera() == "lookout");

    // A second camera takes over, and the scene keeps its other relationships.
    addCamera("Side");
    assert(ui.texts[modelerCameraNoteIdentifier].canFind("It uses Lookout."));
    controller.onUiEvent(buttonEvent(modelerCameraUseIdentifier));
    assert(gameCamera() == "side");
    selectRow("Lookout");
    assert(ui.texts[modelerCameraNoteIdentifier].canFind("It uses Side."));
    assert(parseJSON(readText(prefabPath))["entities"][0]["relationships"].array.length == 2);

    // A copy of the scene does not name a camera that is in the original.
    selectRow("World");
    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    assert(gameCamera() == "side" && gameCamera("world-2") is null);
    assert(controller.undo());

    selectRow("Game camera: Side");
    controller.onUiEvent(buttonEvent(modelerCameraUseIdentifier));
    assert(gameCamera() is null);
    controller.onUiEvent(buttonEvent(modelerCameraUseIdentifier));
    assert(gameCamera() == "side");
    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assert(gameCamera() is null);
    selectRow("Lookout");
    assert(ui.texts[modelerCameraNoteIdentifier].canFind("It uses the view of World."));
}

// The game shows a 2D scene behind its screens once the scene has a view, and the Designer names what
// still keeps a scene, or a game started from a menu, from being seen.
unittest
{
    import bluelava.designer.interface_designer : ButtonAction;
    import bluelava.designer.modeling : NewEntity, builtinSceneText;

    string root = scratchDirectory("modeler-scene-view");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "dive");
    writeBareProject(project, "dive", "Dive");
    string game = buildPath(project, "project", "game");
    string manifestPath = buildPath(game, "manifest.json");
    string prefabPath = buildPath(game, "prefab", "ocean.json");
    string worldPath = buildPath(game, "scene", "designer", "world-2d.x3d");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "scene", "designer"));
    write(manifestPath, `{"identifier": "dive", "title": "Dive",
        "startupDomains": [{"identifier": "ocean", "name": "Ocean"}],
        "startupInstances": [{"domainIdentifier": "ocean", "prefabIdentifier": "ocean"}],
        "session": {"gameplayDomains": ["ocean"]}}`);
    enum mounted = `"components": [{"typeIdentifier": "bluelava.scene.mount",
        "properties": {"scene": "content://@scene:designer/quad-2d.x3d"}}]`;
    enum world = `{"localId": "world", "name": "World 2D", "components": [{"typeIdentifier": "bluelava.scene.instance",
        "properties": {"scene": "content://@scene:designer/world-2d.x3d"}}]}`;
    write(prefabPath, `{"identifier": "ocean", "displayName": "Ocean", "entities": [` ~ world ~ `,
        {"localId": "diver", "name": "Diver", ` ~ mounted ~ `,
            "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]},
        {"localId": "crab", "name": "Crab", ` ~ mounted ~ `}]}`);
    string lit = builtinSceneText(NewEntity.world2D);
    assert(lit.canFind(`headlight="true"`));
    write(worldPath, lit.replace(`headlight="true"`, `headlight="false"`));

    string[] problems = readProjectComposition(project).problems;
    assert(problems.length == 2, problems.join("\n"));
    assert(problems[0].canFind("'World 2D'") && problems[0].canFind("Show in game"));
    assert(problems[1].canFind("'Crab'") && problems[1].canFind("in no scene"));

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }

    controller.startDesignerCommand(DesignerCommand.build);
    assert(ui.texts[logIdentifier].canFind("warning: " ~ problems[0]), ui.texts[logIdentifier]);
    controller.buildFinished(1);

    selectRow("Diver");
    assert(!ui.visible[modelerSceneViewIdentifier], "only an entity with a scene of its own can show it");
    selectRow("World 2D");
    assert(ui.visible[modelerSceneViewIdentifier] && ui.texts[modelerSceneViewIdentifier] == "Show in game");
    string before = readText(prefabPath);
    string beforeManifest = readText(manifestPath);

    // Showing the scene adds its view and the capability, takes in the stray entity and lights the scene.
    controller.onUiEvent(buttonEvent(modelerSceneViewIdentifier));
    assert(ui.texts[modelerSceneViewIdentifier] == "Hide from game", ui.texts[statusIdentifier]);
    JSONValue prefab = parseJSON(readText(prefabPath));
    JSONValue view = prefab["entities"][0]["components"][1];
    assert(view["typeIdentifier"].str == "bluelava.scene.view");
    assert(view["properties"]["enabled"].boolean && view["properties"]["stackingOrder"].integer == -10);
    assert(prefab["entities"][1]["relationships"].array.length == 1);
    assert(prefab["entities"][2]["relationships"][0]["targetLocalId"].str == "world");
    assert(readText(manifestPath).canFind("bluelava.scene.presentation"));
    assert(readText(worldPath) == lit);
    assert(readProjectComposition(project).problems.length == 0);

    controller.onUiEvent(buttonEvent(modelerSceneViewIdentifier));
    assert(ui.texts[modelerSceneViewIdentifier] == "Show in game");
    assert(readProjectComposition(project).problems.length == 1);
    assert(controller.undo() && controller.undo());
    assert(readText(prefabPath) == before && readText(manifestPath) == beforeManifest);
    assert(readText(worldPath) != lit);

    // A button that starts the game must also leave its screen, and the game must have a scene to show.
    auto start = ButtonAction("newGame");
    auto show = ButtonAction("showScreen", "content://@ui:hud");
    assert(gameStartGuidance(game, [show]).length == 0);
    assert(gameStartGuidance(game, [start]).canFind("leaves this screen on top"));
    assert(gameStartGuidance(game, [start, show]) == problems[0]);
    controller.onUiEvent(buttonEvent(modelerSceneViewIdentifier));
    assert(gameStartGuidance(game, [start, show]).canFind("add a menu domain"));
    assert(appendStartupDomain(manifestPath, "menu", "Menu", false, error), error);
    assert(gameStartGuidance(game, [start, show]).canFind("startInMainMenu"));
    write(manifestPath, readText(manifestPath).replace(`"gameplayDomains"`, `"startInMainMenu": true, "gameplayDomains"`));
    assert(gameStartGuidance(game, [start, show]).length == 0);

    // A cutscene that shows a scene stands in for a view, and a scene without its capability is named.
    write(prefabPath, before.replace(`"name": "Crab"`, `"name": "Crab", "relationships": [{"name":
        "bluelava.scene.host", "targetLocalId": "world"}]`));
    assert(readProjectComposition(project).problems.length == 1);
    mkdirRecurse(buildPath(game, "cutscene"));
    write(buildPath(game, "cutscene", "view.json"), `{"identifier": "view", "segments": [{"identifier": "view",
        "cues": [{"identifier": "scene", "kind": "scene", "entity": 1}]}]}`);
    assert(readProjectComposition(project).problems.length == 0);
    write(prefabPath, before.replace(`"components": [{"typeIdentifier": "bluelava.scene.instance"`,
        `"components": [{"typeIdentifier": "bluelava.scene.view"}, {"typeIdentifier": "bluelava.scene.instance"`)
        .replace(`"name": "Crab"`, `"name": "Crab", "relationships": [{"name":
        "bluelava.scene.host", "targetLocalId": "world"}]`));
    write(manifestPath, beforeManifest);
    problems = readProjectComposition(project).problems;
    assert(problems.length == 1 && problems[0].canFind("bluelava.scene.presentation"), problems.join("\n"));
}

// The first object of a prefab without a scene: the Domain Modeler offers a scene for it by name, keeps the
// object, the view and the selection, and reuses the prefab's own scenes instead of adding another (issue #222).
unittest
{
    import bluelava.designer.modeling : DomainViewport, NewEntity, builtinSceneText;

    static final class DomainShown : BlackHole!DomainViewport
    {
        size_t domain = size_t.max;

        override void load(const ProjectComposition composition, size_t row)
        {
            domain = row;
        }

        override void unload()
        {
            domain = size_t.max;
        }

        override size_t loadedDomain()
        {
            return domain;
        }
    }

    string root = scratchDirectory("modeler-first-object");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "trench");
    writeBareProject(project, "trench", "Trench");
    string game = buildPath(project, "project", "game");
    string manifestPath = buildPath(game, "manifest.json");
    string prefabPath = buildPath(game, "prefab", "trench.json");
    mkdirRecurse(buildPath(game, "prefab"));
    write(manifestPath, `{"identifier": "trench", "title": "Trench",
        "startupDomains": [{"identifier": "deep", "name": "Deep"}],
        "startupInstances": [{"domainIdentifier": "deep", "prefabIdentifier": "trench"}],
        "session": {"gameplayDomains": ["deep"]}}`);
    write(prefabPath, `{"identifier": "trench", "displayName": "Trench", "entities": []}`);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    FakeUi ui;
    DesignerController controller;
    void open()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
        controller.attachViewport(new DomainShown);
        controller.startup(null);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    void view(double value)
    {
        UiEvent slide;
        slide.kind = UiEventKind.sliderValueChanged;
        slide.controlIdentifier = modelerDimensionIdentifier;
        slide.value = value;
        controller.onUiEvent(slide);
    }
    JSONValue[] entities()
    {
        return parseJSON(readText(prefabPath))["entities"].array;
    }
    string hostOf(JSONValue entity)
    {
        auto relationships = "relationships" in entity;
        if (relationships is null)
        {
            return null;
        }
        assert(relationships.array.length == 1);
        return relationships.array[0]["targetLocalId"].str;
    }

    // An empty prefab has nothing to show, so nothing is offered until it holds the sphere.
    open();
    assert(!ui.visible[modelerEmptyIdentifier] && !ui.visible[modelerPlaceIdentifier]);
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    UiEvent pick;
    pick.kind = UiEventKind.collectionSelectionChanged;
    pick.controlIdentifier = modelerAddKindsIdentifier;
    pick.itemId = 900_000 + modelerAddSphere;
    controller.onUiEvent(pick);
    ui.texts[modelerAddYIdentifier] = "2";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(ui.visible[modelerEmptyIdentifier] && ui.visible[modelerPlaceIdentifier]);
    assert(!ui.visible[modelerPlaceChoiceIdentifier]);
    assert(ui.texts[modelerEmptyButtonIdentifier] == "Add 3D scene" &&
        ui.texts[modelerPlaceButtonIdentifier] == "Add 3D scene");
    assert(ui.texts[modelerPlaceTextIdentifier].canFind("Sphere needs a scene") &&
        ui.texts[modelerPlaceTextIdentifier].canFind("World 3D to the prefab Trench"));
    view(0);
    assert(ui.texts[modelerEmptyButtonIdentifier] == "Add 2D scene");
    view(100);
    string alone = readText(prefabPath);
    string sphere = entities()[0]["components"].toString;

    controller.onUiEvent(buttonEvent(modelerEmptyButtonIdentifier));
    auto placed = entities();
    assert(placed.length == 2 && placed[0]["components"].toString == sphere, ui.texts[statusIdentifier]);
    assert(hostOf(placed[0]) == placed[1]["localId"].str && placed[1]["name"].str == "World 3D");
    assert(placed[1]["components"][0]["typeIdentifier"].str == "bluelava.scene.instance");
    assert(placed[1]["components"][0]["properties"]["scene"].str == "content://@scene:designer/world-3d.x3d");
    assert(placed[1]["components"][1]["typeIdentifier"].str == "bluelava.scene.view");
    string world = readText(buildPath(game, "scene", "designer", "world-3d.x3d"));
    assert(world == builtinSceneText(NewEntity.world3D) && world.canFind("<Viewpoint ") && !world.canFind("Ortho"));
    assert(readText(manifestPath).canFind("bluelava.scene.presentation"));
    assert(ui.texts[modelerSelectionIdentifier] == "Sphere" && ui.texts[modelerYIdentifier] == "2");
    assert(ui.values[modelerDimensionIdentifier] == 100 && ui.texts[modelerDimensionLabelIdentifier] == "3D");
    assert(!ui.visible[modelerEmptyIdentifier] && !ui.visible[modelerPlaceIdentifier]);
    assert(readProjectComposition(project).problems.length == 0);
    controller.onUiEvent(buttonEvent(modelerEmptyButtonIdentifier));
    assert(entities().length == 2, "a second press adds nothing");

    open();
    selectRow("Sphere");
    assert(!ui.visible[modelerEmptyIdentifier] && !ui.visible[modelerPlaceIdentifier] && entities().length == 2);

    // An object that names a scene which is gone joins the one the prefab has.
    string whole = readText(prefabPath);
    write(prefabPath, whole.replace(`"targetLocalId":"world-3d"`, `"targetLocalId":"gone"`));
    assert(readText(prefabPath) != whole);
    open();
    selectRow("Sphere");
    assert(!ui.visible[modelerEmptyIdentifier] && ui.visible[modelerPlaceIdentifier]);
    assert(ui.texts[modelerPlaceButtonIdentifier] == "Show in World 3D");
    controller.onUiEvent(buttonEvent(modelerPlaceButtonIdentifier));
    assert(readText(prefabPath) == whole && ui.texts[modelerSelectionIdentifier] == "Sphere");
    assert(controller.undo() && readText(prefabPath) != whole);

    // With several scenes the author chooses, and the one the game shows is offered first.
    enum scene = `"components": [{"typeIdentifier": "bluelava.scene.instance",
        "properties": {"scene": "content://@scene:designer/world-3d.x3d"}}`;
    string several = alone.replace(`"entities": [`, `"entities": [{"localId": "hall", "name": "Hall", ` ~ scene ~ `]},
        {"localId": "cave", "name": "Cave", ` ~ scene ~ `, {"typeIdentifier": "bluelava.scene.view"}]},`);
    assert(several != alone);
    write(prefabPath, several);
    open();
    selectRow("Sphere");
    assert(ui.visible[modelerPlaceChoiceIdentifier] && !ui.visible[modelerEmptyIdentifier]);
    assert(ui.dropdownLabels[modelerPlaceChoiceIdentifier] == ["Hall", "Cave (shown in game)"]);
    assert(ui.dropdownChoice[modelerPlaceChoiceIdentifier] == 2);
    controller.onUiEvent(buttonEvent(modelerPlaceButtonIdentifier));
    assert(entities().length == 3 && hostOf(entities()[2]) == "cave", ui.texts[statusIdentifier]);
    assert(controller.undo() && readText(prefabPath) == several);
    ui.dropdownChoice[modelerPlaceChoiceIdentifier] = 1;
    controller.onUiEvent(buttonEvent(modelerPlaceButtonIdentifier));
    assert(hostOf(entities()[2]) == "hall" && ui.texts[statusIdentifier].canFind("the game does not show"));

    // A scene the game does not show yet is shown once an object is put in it.
    write(prefabPath, several.replace(`, {"typeIdentifier": "bluelava.scene.view"}`, ""));
    open();
    selectRow("Sphere");
    ui.dropdownChoice[modelerPlaceChoiceIdentifier] = 1;
    controller.onUiEvent(buttonEvent(modelerPlaceButtonIdentifier));
    assert(hostOf(entities()[2]) == "hall" &&
        entities()[0]["components"][1]["typeIdentifier"].str == "bluelava.scene.view");

    // A second scene in the domain would stay hidden, so another prefab's scene is named instead.
    write(prefabPath, alone);
    write(buildPath(game, "prefab", "cave.json"), `{"identifier": "cave", "entities": [{"localId": "cave",
        "name": "Cave", ` ~ scene ~ `, {"typeIdentifier": "bluelava.scene.view"}]}]}`);
    assert(appendStartupInstance(manifestPath, "deep", "cave", error), error);
    open();
    selectRow("Sphere");
    assert(ui.visible[modelerPlaceIdentifier] && !ui.visible[modelerPlaceButtonIdentifier]);
    assert(ui.texts[modelerPlaceTextIdentifier].canFind("another prefab") && !ui.visible[modelerEmptyIdentifier]);
}

// The Domain Modeler's view is saved in each project, and its 2D end is a mode of its own.
unittest
{
    string root = scratchDirectory("modeler-view");
    scope (exit) rmdirRecurse(root);
    string flat = buildPath(root, "flat");
    string deep = buildPath(root, "deep");
    writeBareProject(flat, "flat", "Flat");
    writeBareProject(deep, "deep", "Deep");
    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    void slide(double value, UiEventKind kind = UiEventKind.sliderValueChanged)
    {
        UiEvent view;
        view.kind = kind;
        view.controlIdentifier = modelerDimensionIdentifier;
        view.value = value;
        controller.onUiEvent(view);
    }
    bool offers(ulong kind)
    {
        controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
        return ui.itemsByControl[modelerAddKindsIdentifier].canFind(900_000 + kind);
    }

    controller.startup(flat);
    string untouched = readText(buildPath(flat, "project.json"));
    assert(ui.values[modelerDimensionIdentifier] == 100 && ui.texts[modelerDimensionLabelIdentifier] == "3D");
    assert(offers(modelerAddBox) && offers(modelerAddCamera) && ui.enabled[modelerRotationXIdentifier]);
    slide(100.0 / 3);
    assert(ui.texts[modelerDimensionLabelIdentifier] == "Mostly 2D" && offers(modelerAddBox));
    assert(abs(readModelerDimension(flat) - 1.0 / 3) < 1e-9);
    slide(70);
    assert(ui.texts[modelerDimensionLabelIdentifier] == "Mostly 3D");
    string saved = readText(buildPath(flat, "project.json"));
    slide(0, UiEventKind.sliderPreviewChanged);
    assert(ui.texts[modelerDimensionLabelIdentifier] == "2D");
    assert(readText(buildPath(flat, "project.json")) == saved, "dragging does not write the project");
    slide(0);
    assert(readModelerDimension(flat) == 0);
    assert(readText(buildPath(flat, "project.json")).startsWith(untouched[0 .. untouched.indexOf("\n}")]));

    assert(!offers(modelerAddBox) && !offers(modelerAddPointLight) && !offers(modelerAddCamera));
    assert(!offers(modelerAddWorld3D));
    assert(offers(modelerAddQuad2D) && offers(modelerAddWorld2D) && offers(modelerAddAssetFile));
    assert(!ui.enabled[modelerRotationXIdentifier] && !ui.enabled[modelerRotationYIdentifier]);
    assert(!ui.enabled[modelerScaleZIdentifier]);
    assert(modelerDimensionName(0.1) == "2D" && modelerDimensionName(0.9) == "3D");

    // Another project keeps its own view, and the first one opens in 2D again.
    ui = new FakeUi();
    controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(deep);
    assert(ui.values[modelerDimensionIdentifier] == 100 && ui.enabled[modelerRotationXIdentifier]);
    ui = new FakeUi();
    controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(flat);
    assert(ui.values[modelerDimensionIdentifier] == 0 && ui.texts[modelerDimensionLabelIdentifier] == "2D");
    assert(!ui.enabled[modelerRotationXIdentifier] && !offers(modelerAddBox));
}

// Artwork on a 2D entity: chosen, previewed, replaced, cleared, undone and kept when reopened, without
// touching the entity's other components or its identity.
unittest
{
    import bluelava.designer.modeling : DomainViewport;
    import std.file : copy;

    static final class DrawingViewport : BlackHole!DomainViewport
    {
        uint[2][] drawn;
        string[] refreshed;

        override bool drawSvg(string source, string destination, uint width, uint height, out string error)
        {
            drawn ~= [width, height];
            copy(runfilePath("resources/branding/icon.png"), destination);
            return true;
        }

        override void refreshResources(const(string)[] resources)
        {
            refreshed = resources.dup;
        }
    }

    string root = scratchDirectory("modeler-artwork");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "reef");
    writeBareProject(project, "reef", "Reef");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "asset", "sea life"));
    copy(runfilePath("resources/branding/icon.png"), buildPath(game, "asset", "sea life", "lantern & fish.png"));
    write(buildPath(root, "fish.svg"), `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100">` ~
        `<rect width="200" height="100" fill="red"/></svg>`);
    write(buildPath(game, "manifest.json"), `{"identifier": "reef", "title": "Reef",
        "startupDomains": [{"identifier": "sea", "name": "Sea"}],
        "startupInstances": [{"domainIdentifier": "sea", "prefabIdentifier": "reef"}]}`);
    string prefabPath = buildPath(game, "prefab", "reef.json");
    write(prefabPath, `{"identifier": "reef", "entities": [
        {"localId": "fish", "name": "Fish", "scripts": ["@script:swim"], "components": [
            {"typeIdentifier": "bluelava.scene.mount", "properties": {"scene": "content://@scene:designer/quad-2d.x3d"}},
            {"typeIdentifier": "bluelava.audio.source", "properties": {"resource": "content://@audio:blub.wav"}},
            {"typeIdentifier": "bluelava.scene.transform", "properties": {"authority": "gameplay", "translationX": 3}}]},
        {"localId": "crate", "name": "Crate", "components": [
            {"typeIdentifier": "bluelava.scene.mount", "properties": {"scene": "content://@scene:designer/box.x3d"}}]}]}`);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    FakeUi ui;
    DesignerController controller;
    DrawingViewport viewport;
    void openDesigner(bool withViewport = true)
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
        viewport = withViewport ? new DrawingViewport() : null;
        if (withViewport)
        {
            controller.attachViewport(viewport);
        }
        controller.startup(null);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = modelerHierarchyIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no hierarchy row " ~ text);
    }
    string mounted()
    {
        return parseJSON(readText(prefabPath))["entities"][0]["components"][0]["properties"]["scene"].str;
    }
    void choose(string path)
    {
        controller.onUiEvent(buttonEvent(modelerArtworkChooseIdentifier));
        closeSelector(ui, controller, path);
    }

    openDesigner();
    selectRow("Crate");
    assert(!ui.visible[modelerArtworkIdentifier], "a 3D shape has no artwork");
    selectRow("Fish");
    assert(ui.visible[modelerArtworkIdentifier] && ui.texts[modelerArtworkNameIdentifier] == "None");
    assert(!ui.enabled[modelerArtworkClearIdentifier] && modelerArtworkImageIdentifier !in ui.created);

    choose(buildPath(game, "asset", "sea life", "lantern & fish.png"));
    string withPng = readText(prefabPath);
    string pngScene = "content://@asset:sprites/sea life/lantern & fish.png.x3d";
    assert(mounted() == pngScene, ui.texts.get(statusIdentifier, ""));
    string document = readText(buildPath(game, "asset", "sprites", "sea life", "lantern & fish.png.x3d"));
    assert(document.canFind(`url="&quot;/@asset:sea%20life/lantern%20%26%20fish.png&quot;"`), document);
    assert(ui.texts[modelerArtworkNameIdentifier] == "sea life/lantern & fish.png");
    assert(ui.created[modelerArtworkImageIdentifier].icon == "content://@asset:sea life/lantern & fish.png");
    assert(ui.texts[modelerArtworkChooseIdentifier] == "Replace" && ui.enabled[modelerArtworkClearIdentifier]);
    assert(viewport.refreshed.canFind(pngScene));

    // Only the mounted scene changed.
    JSONValue fish = parseJSON(withPng)["entities"][0];
    assert(fish["localId"].str == "fish" && fish["name"].str == "Fish");
    assert(fish["scripts"][0].str == "@script:swim");
    assert(fish["components"].array.length == 3);
    assert(fish["components"][1]["properties"]["resource"].str == "content://@audio:blub.wav");
    assert(fish["components"][2]["properties"]["translationX"].integer == 3);

    // An SVG from elsewhere is copied into the project, drawn with its proportions and replaces the PNG.
    choose(buildPath(root, "fish.svg"));
    assert(exists(buildPath(game, "asset", "artwork", "fish.svg")));
    assert(viewport.drawn == [[1024, 512]]);
    assert(mounted() == "content://@asset:sprites/artwork/fish.svg.x3d");
    document = readText(buildPath(game, "asset", "sprites", "artwork", "fish.svg.x3d"));
    assert(document.canFind("/@asset:sprites/artwork/fish.svg.png&quot;"));
    assert(document.canFind(`point="-0.5 -0.25 0 0.5 -0.25 0 0.5 0.25 0 -0.5 0.25 0"`), document);
    assert(ui.created[modelerArtworkImageIdentifier].iconHeight == 48);
    string withSvg = readText(prefabPath);
    assert(controller.undo() && readText(prefabPath) == withPng);
    assert(controller.redo() && readText(prefabPath) == withSvg);

    // It is there when the project opens again, also from the entity's component rows.
    openDesigner(false);
    selectRow("audio.source");
    assert(ui.visible[modelerArtworkIdentifier]);
    assert(ui.texts[modelerArtworkNameIdentifier] == "artwork/fish.svg");

    // A file that is no image, or an SVG that cannot be drawn, changes nothing.
    write(buildPath(root, "broken.png"), "not a picture");
    choose(buildPath(root, "broken.png"));
    assert(readText(prefabPath) == withSvg && ui.texts[statusIdentifier].canFind("broken.png"));
    write(buildPath(root, "other.svg"), readText(buildPath(root, "fish.svg")) ~ "\n");
    choose(buildPath(root, "other.svg"));
    assert(readText(prefabPath) == withSvg && ui.texts[statusIdentifier].canFind("viewport"));

    // Clearing removes only the last project copy. Undo restores it alongside the binding.
    controller.onUiEvent(buttonEvent(modelerArtworkClearIdentifier));
    assert(mounted() == "content://@scene:designer/quad-2d.x3d");
    assert(exists(buildPath(game, "scene", "designer", "quad-2d.x3d")));
    assert(!exists(buildPath(game, "asset", "artwork", "fish.svg")));
    assert(exists(buildPath(root, "fish.svg")) && !exists(buildPath(game, "asset", "artwork", "other.svg")));
    assert(ui.texts[modelerArtworkNameIdentifier] == "None" && modelerArtworkImageIdentifier !in ui.created);
    assert(controller.undo() && readText(prefabPath) == withSvg);
}

// The Input page: contexts, actions and keyboard bindings are created, edited and deleted in the
// project's input definitions, checked for duplicates and conflicts, and kept when reopened.
unittest
{
    import bluelava.modules.input.api : canonicalControlCode;
    import std.array : replace;
    import std.json : JSONValue, parseJSON;

    // Every key is named the way the game's input names it, once.
    bool[string] seen;
    foreach (key; inputKeys())
    {
        assert(key.control.startsWith("key.") && key.control !in seen, key.control);
        assert(canonicalControlCode(key.control) != 0 || key.control["key.".length .. $].to!uint != 0);
        seen[key.control] = true;
    }
    assert(inputKeyCaption("key.space") == "Space" && inputKeyCaption("key.a") == "A" &&
        inputKeyCaption("key.0") == "0" && inputKeyCaption("key.f12") == "F12" &&
        inputKeyCaption("key.78") == "Keypad +");

    string root = scratchDirectory("input-page");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "harbor");
    writeBareProject(project, "harbor", "Harbor");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(game);
    string manifestPath = buildPath(game, "manifest.json");
    write(manifestPath, `{"identifier": "harbor", "title": "Harbor", "custom": {"keep": [1, 2]}}`);
    string path = buildPath(game, "input", "controls.json");

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    FakeUi ui;
    DesignerController controller;
    void openDesigner()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
        controller.startup(null);
        controller.onUiEvent(buttonEvent(moduleInputIdentifier));
    }
    JSONValue file()
    {
        return parseJSON(readText(path));
    }
    string[] rows()
    {
        string[] result;
        foreach (id; ui.itemsByControl.get(inputTreeIdentifier, null))
        {
            result ~= ui.items[id].text;
        }
        return result;
    }
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[inputTreeIdentifier])
        {
            if (ui.items[id].text == text)
            {
                UiEvent selection;
                selection.kind = UiEventKind.collectionSelectionChanged;
                selection.controlIdentifier = inputTreeIdentifier;
                selection.itemId = id;
                controller.onUiEvent(selection);
                return;
            }
        }
        assert(false, "no row " ~ text ~ " in " ~ rows().to!string);
    }
    // The editor whose control describes property `key`.
    string field(string key)
    {
        foreach (index; 0 .. 20)
        {
            string identifier = inputSettingPrefix ~ index.to!string;
            if (auto found = identifier in ui.created)
            {
                if (found.accessibilityDescription == "Property " ~ key)
                {
                    return identifier;
                }
            }
        }
        assert(false, "no setting " ~ key);
    }
    void type(string key, string text)
    {
        string identifier = field(key);
        ui.texts[identifier] = text;
        UiEvent left;
        left.kind = UiEventKind.focusLost;
        left.controlIdentifier = identifier;
        controller.onUiEvent(left);
    }
    void check(string key, bool on)
    {
        UiEvent toggled;
        toggled.kind = UiEventKind.checkboxChanged;
        toggled.controlIdentifier = field(key);
        toggled.value = on ? 1 : 0;
        controller.onUiEvent(toggled);
    }
    void choose(string key, string caption)
    {
        string identifier = field(key);
        foreach (item; ui.created[identifier].dropdownItems)
        {
            if (item.label == caption)
            {
                UiEvent chosen;
                chosen.kind = UiEventKind.dropdownSelectionChanged;
                chosen.controlIdentifier = identifier;
                chosen.itemId = item.id;
                controller.onUiEvent(chosen);
                return;
            }
        }
        assert(false, "no choice " ~ caption);
    }
    string note()
    {
        string text;
        for (size_t index; ; ++index)
        {
            auto lines = (inputNotePrefix ~ index.to!string) in ui.created;
            if (lines is null)
            {
                return text;
            }
            foreach (line; lines.children)
            {
                text ~= line.text ~ " ";
            }
        }
    }

    // The first context creates the file and lists it in the manifest with the input capability.
    openDesigner();
    assert(rows().length == 0 && !exists(path));
    controller.onUiEvent(buttonEvent(inputAddContextIdentifier));
    JSONValue manifest = parseJSON(readText(manifestPath));
    assert(manifest["inputDefinitions"].array == [JSONValue("content://@input:controls")]);
    assert(manifest["optionalCapabilities"].array.canFind(JSONValue("bluelava.input")));
    assert(manifest["custom"]["keep"].array.length == 2);
    assert(file()["contexts"].array[0]["identifier"].str == "gameplay");
    assert(file()["contexts"].array[0]["activeByDefault"].boolean);

    controller.onUiEvent(buttonEvent(inputAddActionIdentifier));
    type("identifier", "jump");
    type("displayName", "Jump");
    controller.onUiEvent(buttonEvent(inputAddBindingIdentifier));
    choose("primary", "Space");
    assert(rows() == ["Context: Gameplay (gameplay)", "Jump (jump)", "Key: Space"], rows().to!string);
    JSONValue binding = file()["bindings"].array[0];
    assert(binding["identifier"].str == "jump-key" && binding["action"].str == "jump");
    assert(binding["context"].str == "gameplay" && binding["primary"]["control"].str == "key.space");
    assert(binding["primary"]["deviceClass"].str == "keyboard" && binding["primary"]["controlKind"].str == "key");
    check("requiredModifiers.control", true);
    check("requiredModifiers.superKey", true);
    assert(file()["bindings"].array[0]["requiredModifiers"].array ==
        [JSONValue("control"), JSONValue("superKey")]);
    assert(rows()[2] == "Key: Ctrl+Super+Space");
    check("requiredModifiers.control", false);
    check("requiredModifiers.superKey", false);
    assert("requiredModifiers" !in file()["bindings"].array[0].object);

    // A new key is one the context does not use; sharing a key with the same modifiers is a conflict.
    selectRow("Context: Gameplay (gameplay)");
    controller.onUiEvent(buttonEvent(inputAddActionIdentifier));
    controller.onUiEvent(buttonEvent(inputAddBindingIdentifier));
    assert(file()["bindings"].array[1]["primary"]["control"].str == "key.a" && note().length == 0);
    choose("primary", "Space");
    assert(note().canFind("Conflict: Space also triggers jump"), note());
    assert(rows().canFind("Key: Space  (conflict)"));
    check("requiredModifiers.shift", true);
    assert(note().length == 0 && !rows().canFind("Key: Space  (conflict)"));

    // Duplicate and empty identifiers are refused and put back.
    string good = readText(path);
    type("identifier", "jump-key");
    assert(ui.texts[inputStatusIdentifier] == "Another binding is already called 'jump-key'.");
    assert(ui.texts[field("identifier")] == "action-key" && readText(path) == good);
    selectRow("Action (action)");
    type("identifier", "jump");
    type("identifier", " ");
    assert(readText(path) == good && ui.texts[field("identifier")] == "action");

    // Two and four keys, and the value they need.
    type("identifier", "walk");
    selectRow("Key: Shift+Space");
    choose("kind", "Four controls (directions)");
    assert(note().canFind("Direction (2D)"));
    selectRow("Action (walk)");
    choose("valueKind", "Direction (2D)");
    selectRow("Key: Shift+W / S / A / D");
    assert(note().length == 0);
    binding = file()["bindings"].array[1];
    assert(binding["kind"].str == "composite2D" && binding["left"]["control"].str == "key.a");
    assert("primary" !in binding.object && binding["action"].str == "walk");
    choose("up", "None");
    choose("down", "None");
    choose("left", "None");
    choose("right", "None");
    assert(ui.texts[statusIdentifier] == "A binding needs at least one control.");
    assert(file()["bindings"].array[1]["right"]["control"].str == "key.d");
    choose("kind", "Two controls (less and more)");
    binding = file()["bindings"].array[1];
    assert(binding["negative"]["control"].str != binding["primary"]["control"].str && "right" !in binding.object);

    // Renaming a context follows into its actions and bindings.
    selectRow("Context: Gameplay (gameplay)");
    type("identifier", "field");
    type("priority", "7");
    check("globalContext", true);
    JSONValue saved = file();
    assert(saved["contexts"].array[0]["priority"].integer == 7 && saved["contexts"].array[0]["globalContext"].boolean);
    foreach (section, key; ["actions": "contextIdentifier", "bindings": "context"])
    {
        foreach (item; saved[section].array)
        {
            assert(item[key].str == "field");
        }
    }
    string beforePriority = readText(path);
    type("priority", "high");
    assert(ui.texts[statusIdentifier] == "Priority must be a number.");
    type("priority", "1.5");
    assert(readText(path) == beforePriority && ui.texts[field("priority")] == "7");

    // Undo in the Domain Modeler puts back an older manifest but keeps the input definitions in it.
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    UiEvent soundChoice;
    soundChoice.kind = UiEventKind.collectionSelectionChanged;
    soundChoice.controlIdentifier = modelerAddKindsIdentifier;
    soundChoice.itemId = 900_000 + modelerAddAudioSource;
    controller.onUiEvent(soundChoice);
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(readText(manifestPath).canFind("bluelava.audio"));
    assert(controller.undo() && !readText(manifestPath).canFind("bluelava.audio"));
    assert(readText(manifestPath).canFind("content://@input:controls"));
    controller.onUiEvent(buttonEvent(moduleInputIdentifier));

    // Reopening shows the same rows.
    string[] before = rows();
    openDesigner();
    assert(rows() == before && before.length == 5, rows().to!string);

    // Deleting an action takes its keys, deleting a context takes both, and undo brings them back.
    string full = readText(path);
    selectRow("Jump (jump)");
    controller.onUiEvent(buttonEvent(inputDeleteIdentifier));
    assert(ui.texts[statusIdentifier].startsWith("Deleted the action jump with 1 binding."));
    assert(file()["actions"].array.length == 1 && file()["bindings"].array.length == 1);
    selectRow("Context: Gameplay (field)");
    controller.onUiEvent(buttonEvent(inputDeleteIdentifier));
    assert(rows().length == 0 && file()["bindings"].array.length == 0);
    assert(controller.undo() && controller.undo() && readText(path) == full && rows() == before);
    assert(controller.redo() && file()["actions"].array.length == 1);
    assert(controller.undo() && readText(path) == full);

    // Mixed-device bindings stay editable. Changing one binding leaves the others as they are.
    string hand = `{
  "identifier": "controls", "origin": "mine",
  "contexts": [
    { "identifier": "play", "activeByDefault": true, "extra": 1 }
  ],
  "actions": [
    { "identifier": "go", "valueKind": "scalar", "context": "play", "repeatDelaySeconds": 0.25 }
  ],
  "bindings": [
    { "identifier": "go-pad", "action": "go", "primary": { "deviceClass": "controller", "controlKind": "absoluteAxis", "control": "controller.left_x" }, "deadZone": 0.20 },
    { "identifier": "go-key", "action": "go", "primary": "key.d", "scale": 0.5, "requiredModifiers": ["numLock"] },
    { "identifier": "go-code", "action": "go", "primary": { "nativeCode": 78 } }
  ]
}
`;
    write(path, hand);
    openDesigner();
    assert(rows() == ["Context: play", "go", "Controller: Left stick X", "Key: D", "Key: Keypad +"],
        rows().to!string);
    selectRow("Controller: Left stick X");
    assert(field("deadZone").length != 0 && field("invert").length != 0);
    type("deadZone", "0.25");
    assert(file()["bindings"].array[0]["deadZone"].floating == 0.25);
    string afterDeadZone = readText(path);
    selectRow("Key: D");
    choose("primary", "Right");
    check("requiredModifiers.alt", true);
    string written = readText(path);
    foreach (line; [`{ "identifier": "play", "activeByDefault": true, "extra": 1 }`,
        `{ "identifier": "go", "valueKind": "scalar", "context": "play", "repeatDelaySeconds": 0.25 }`,
        `"control": "controller.left_x" }, "deadZone": 0.25 }`, `{ "nativeCode": 78 }`])
    {
        assert(written.canFind(line), written);
    }
    binding = file()["bindings"].array[1];
    assert(binding["primary"].str == "key.right" && binding["scale"].floating == 0.5);
    assert(binding["requiredModifiers"].array == [JSONValue("alt"), JSONValue("numLock")]);
    assert(file()["origin"].str == "mine");
    selectRow("Context: play");
    type("identifier", "run");
    assert(file()["actions"].array[0]["context"].str == "run" &&
        "contextIdentifier" !in file()["actions"].array[0].object);
    // Undo the context rename, modifier and key choice before undoing the dead-zone edit.
    assert(controller.undo() && controller.undo() && controller.undo() && readText(path) == afterDeadZone);
    assert(controller.undo() && readText(path) == hand);

    // A file changed elsewhere is read again before anything is written over it.
    string outside = hand.replace("mine", "theirs");
    write(path, outside);
    controller.onUiEvent(buttonEvent(inputAddContextIdentifier));
    assert(readText(path) == outside && ui.texts[statusIdentifier].canFind("changed outside the Designer"));
    controller.onUiEvent(buttonEvent(inputAddContextIdentifier));
    assert(file()["contexts"].array.length == 2 && file()["origin"].str == "theirs");

    // A file that is not an input definition is named and left alone.
    write(path, `{"contexts": {}}`);
    openDesigner();
    assert(rows().length == 0 && note().canFind("Expected contexts in controls.json to be an array"), note());
    controller.onUiEvent(buttonEvent(inputAddContextIdentifier));
    assert(readText(path) == `{"contexts": {}}`);
}

// The Add dialog groups what can be added and lists the project's prefabs under "Prefab".
unittest
{
    UiCollectionItem[] items = modelerAddKinds(["crate", "tree"]);
    string[] groups;
    string[][ulong] children;
    foreach (item; items)
    {
        if (item.parentId == 0)
        {
            groups ~= item.text;
            assert(item.value == 0);
        }
        else
        {
            children[item.parentId] ~= item.text;
        }
    }
    assert(groups == ["Domain", "Prefab", "Entity", "Shape / Primitive", "Light", "Physics", "Mesh / 3D Asset"],
        groups.to!string);
    assert(children[modelerAddDomainGroup] == ["Gameplay Domain", "Menu Domain"]);
    assert(children[modelerAddPrefabGroup] == ["Prefab from Selection", "New Prefab", "crate", "tree"]);
    assert(children[modelerAddBasicGroup] == ["Empty Entity", "Camera", "3D Scene", "2D Scene", "2D Tile Map", "2D Quad",
        "Audio Source"]);
    assert(children[modelerAddShapeGroup] == ["Box", "Sphere", "Cylinder", "Plane"]);
    assert(children[modelerAddLightGroup] == ["Directional Light", "Point Light"]);
    assert(children[modelerAddPhysicsGroup] == ["Static Body", "Dynamic Body", "Static Floor", "Falling Crate"]);
    UiCollectionItem[] none = modelerAddKinds(null);
    string[] emptyPrefabChildren;
    foreach (item; none)
    {
        if (item.parentId == modelerAddPrefabGroup)
        {
            emptyPrefabChildren ~= item.text;
        }
    }
    assert(emptyPrefabChildren == ["Prefab from Selection", "New Prefab"]);
    assert(modelerAddDefaultName(modelerAddGameplayDomain) == "World");
    assert(modelerAddDefaultName(modelerAddMenuDomain) == "Menu");
    assert(modelerAddDefaultName(modelerAddNewPrefab) == "Scene");
    assert(modelerAddDefaultName(modelerAddWorld2D) == "World 2D");
    assert(modelerAddDefaultName(modelerAddWorld3D) == "World 3D");
    assert(modelerAddDefaultName(modelerAddQuad2D) == "Quad");
    assert(modelerAddDefaultName(modelerAddPointLight) == "Point Light");
    assert(modelerAddDefaultName(modelerAddStaticFloor) == "Floor");
    assert(modelerAddDefaultName(modelerAddFallingCrate) == "Crate");
    assert(modelerAddDefaultName(modelerAddShapeGroup) is null);
    assert(modelerAssetExtensions == [".glb", ".gltf", ".x3d", ".obj", ".fbx"]);
}

// Euler angles in the Property Inspector round-trip through the stored quaternion.
unittest
{
    import bluelava.designer.modeling : eulerDegreesToQuaternion, formatNumber, quaternionToEulerDegrees;
    import std.math : isClose;

    double[3] angles = [30, -45, 120];
    double[3] back = quaternionToEulerDegrees(eulerDegreesToQuaternion(angles));
    foreach (axis; 0 .. 3)
    {
        assert(isClose(back[axis], angles[axis], 1e-9), back.to!string);
    }
    assert(formatNumber(2.50) == "2.5" && formatNumber(-0.00001) == "0" && formatNumber(3) == "3");
}

// Transform fields keep an axis letter beside them and show numbers from their first digit on.
unittest
{
    import bluelava.designer.modeling : completeNumber, fieldNumber;

    UiControlDescription root = designerInterface();
    const(UiControlDescription)* inspector = findDescription(root, "designer.modeler.inspector");
    string[][] groups = [
        [modelerXIdentifier, modelerYIdentifier, modelerZIdentifier],
        [modelerRotationXIdentifier, modelerRotationYIdentifier, modelerRotationZIdentifier],
        [modelerScaleXIdentifier, modelerScaleYIdentifier, modelerScaleZIdentifier],
    ];
    foreach (group, label; ["Position", "Rotation°", "Scale"])
    {
        size_t found = inspector.children.countUntil!(child => child.children.length != 0 &&
            child.children[0].text == label);
        assert(found < inspector.children.length, label);
        const fields = inspector.children[found].children[1 .. $];
        assert(fields.length == 6);
        foreach (axis, letter; ["X", "Y", "Z"])
        {
            assert(fields[axis * 2].kind == UiControlKind.label && fields[axis * 2].text == letter);
            assert(fields[axis * 2 + 1].identifier == groups[group][axis]);
        }
    }

    assert(fieldNumber(1.05) == "1.05" && fieldNumber(-1.05) == "-1.05" && fieldNumber(180.25) == "180.25");
    assert(fieldNumber(-180.25) == "-180.25" && fieldNumber(1.23456789) == "1.2346");
    assert(fieldNumber(12345.6789) == "1234…" && fieldNumber(-12345.6789) == "-123…");
    assert(completeNumber(1.05) == "1.05" && completeNumber(-0.0) == "0" && completeNumber(180.25) == "180.25");
    foreach (value; [1.0 / 3, 0.1 + 0.2, -12345.6789, 1e-12, 123456789012345.67])
    {
        assert(completeNumber(value).to!double == value, completeNumber(value));
    }
}

// The Domain Modeler's view slider and tool buttons sit at the bottom of the Property Inspector, below
// its fields and details. The optional timeline takes no space until opened.
unittest
{
    UiControlDescription root = designerInterface();
    const(UiControlDescription)* inspector = findDescription(root, "designer.modeler.inspector");
    assert(inspector !is null);
    string[] order;
    foreach (child; inspector.children)
    {
        order ~= child.identifier;
    }
    assert(order[$ - 9 .. $] == [modelerDetailsIdentifier, modelerPropertiesIdentifier,
        "designer.modeler.inspector.spacer",
        "designer.modeler.dimension.row", "designer.modeler.dimension.stage",
        "designer.modeler.game-camera.row", "designer.modeler.game-frame.row", "designer.modeler.tools",
        "designer.modeler.actions"], order.to!string);
    const(UiControlDescription)* viewport = findDescription(root, "designer.modeler.viewport");
    assert(viewport.children.length == 3 && viewport.children[1].identifier == modelerSurfaceIdentifier);
    assert(viewport.children[2].identifier == timelinePanel && !viewport.children[2].visible);
    // Snapping is above the viewport, where a long Property Inspector cannot push it out of the window.
    assert(findDescription(viewport.children[0], modelerSnapGridIdentifier) !is null &&
        findDescription(viewport.children[0], modelerSnapAngleStepIdentifier) !is null);
}

// The UI Designer's model of an interface file: edits keep every other member and its place.
unittest
{
    string root = scratchDirectory("interface-model");
    scope (exit) rmdirRecurse(root);
    string game = buildPath(root, "game");
    mkdirRecurse(buildPath(game, "ui"));
    string original = `{
  "identifier": "menu",
  "scaling": {
    "referenceWidth": 1280,
    "referenceHeight": 720,
    "mode": "height"
  },
  "root": {
    "kind": "column",
    "identifier": "root",
    "padding": 20,
    "gap": 10,
    "placement": {
      "width": {
        "mode": "percent",
        "value": 100
      },
      "height": {
        "mode": "percent",
        "value": 100
      }
    },
    "children": [
      {
        "kind": "label",
        "identifier": "title",
        "text": "Café / Menu",
        "style": {
          "states": [
            {
              "state": "normal",
              "fontSize": 26,
              "text": "#ffcc00"
            }
          ]
        },
        "placement": {
          "horizontal": "center"
        }
      },
      {
        "kind": "row",
        "identifier": "buttons",
        "gap": 8,
        "placement": {
          "width": 400,
          "height": 40.5
        },
        "children": [
          {
            "kind": "button",
            "identifier": "play",
            "text": "Play",
            "placement": {
              "width": {
                "mode": "fill",
                "value": 1
              }
            }
          },
          {
            "kind": "button",
            "identifier": "quit",
            "text": "Quit",
            "visible": false
          }
        ]
      }
    ]
  },
  "bindings": [
    {
      "controlIdentifier": "play",
      "targetKind": "configuration",
      "settingIdentifier": "game.mode",
      "direction": "toControl"
    }
  ]
}
`;
    string path = buildPath(game, "ui", "menu.json");
    write(path, original);
    string error;
    InterfaceDocument document = InterfaceDocument.load(path, error);
    assert(document !is null, error);
    // Written back untouched, the file is the same text.
    assert(document.source() == original, document.source());
    assert(projectInterfaceFiles(game) == ["ui/menu.json"]);
    string[] labels;
    foreach (node; document.nodes)
    {
        labels ~= interfaceNodeLabel(node);
    }
    assert(labels == ["Column: root", "Label: title", "Row: buttons", "Button: play", "Button: quit (hidden)"], labels.to!string);
    assert(document.binding(3) == "setting:game.mode");

    // The palette inserts into the selected container, after a selected control, or into the root.
    size_t added = document.insert(2, "checkbox", error);
    assert(added == 5 && document.nodes[added].parent == 2 && document.nodes[added].identifier == "checkbox", error);
    added = document.insert(1, "button", error);
    assert(document.nodes[added].parent == 0 && document.nodes[added].path == [1], document.nodes[added].path.to!string);
    assert(document.nodes[added].identifier == "button");
    size_t field = document.insert(size_t.max, "textField", error);
    assert(document.nodes[field].kind == "textField" && document.text(field) == "Text");
    assert(document.insert(0, "slider", error) == size_t.max && error.length != 0);

    // Text, identifier and binding edits.
    size_t play = document.findIdentifier("play");
    assert(document.setIdentifier(play, "start", error) && document.binding(play) == "setting:game.mode");
    assert(!document.setIdentifier(play, "title", error) && error.canFind("already"));
    document.setText(play, "Start");
    document.setText(field, "Your name");
    assert(document.text(field) == "Your name");
    assert(document.setBinding(play, "bluelava.game.score:points", error));
    assert(document.binding(play) == "bluelava.game.score:points");
    assert(!document.setBinding(play, "nonsense", error));
    assert(document.setBinding(field, "script:onName", error) && document.binding(field) == "script:onName");

    // Duplicate, move and delete.
    size_t copy = document.duplicate(document.findIdentifier("buttons"), error);
    assert(document.nodes[copy].identifier == "buttons-copy", error);
    assert(document.findIdentifier("start-copy") != size_t.max && document.findIdentifier("quit-copy") != size_t.max);
    size_t moved = document.move(document.findIdentifier("title"), 1, error);
    assert(document.nodes[moved].path == [1], error);
    assert(document.move(document.findIdentifier("checkbox"), 1, error) == document.findIdentifier("checkbox") &&
        error.canFind("last"));
    size_t into = document.moveInto(document.findIdentifier("title"), document.findIdentifier("buttons-copy"), error);
    assert(document.nodes[into].identifier == "title" &&
        document.nodes[document.nodes[into].parent].identifier == "buttons-copy", error);
    error = null;
    assert(document.moveInto(document.findIdentifier("buttons-copy"), document.findIdentifier("start-copy"), error) ==
        document.findIdentifier("buttons-copy") && error.length != 0);
    size_t after = document.remove(document.findIdentifier("start"), error);
    assert(document.findIdentifier("start") == size_t.max && document.nodes[after].identifier == "quit", error);
    assert(document.remove(0, error) == size_t.max);
    assert(document.binding(document.findIdentifier("checkbox")) is null);

    assert(document.save(error), error);
    string saved = readText(path);
    JSONValue parsed = parseJSON(saved);
    assert(saved.canFind(`"text": "Café / Menu"`), saved);
    assert(saved.canFind(`"height": 40.5`) && saved.canFind(`"referenceWidth": 1280,`));
    // Removing the bound control removed its binding; the text field's binding remains.
    assert(parsed["bindings"].array.length == 1 && parsed["bindings"][0]["controlIdentifier"].str == "text-field");
    assert(parsed["root"]["children"][0]["kind"].str == "button");
    assert(parsed["root"]["children"][3]["textField"]["placeholder"].str == "Your name");
    // Members the Designer never touched keep their order.
    assert(saved.indexOf(`"identifier": "menu"`) < saved.indexOf(`"scaling"`) &&
        saved.indexOf(`"scaling"`) < saved.indexOf(`"root"`) && saved.indexOf(`"root"`) < saved.indexOf(`"bindings"`));

    InterfaceDocument created = InterfaceDocument.create(game, "Main Menu", error);
    assert(created !is null && created.path == buildPath(game, "ui", "main-menu.json"), error);
    assert(created.nodes.length == 1 && created.nodes[0].container);
    assert(InterfaceDocument.create(game, "main-menu", error) is null && error.canFind("exists"));
    assert(InterfaceDocument.create(game, "../evil", error) is null);
    assert(projectInterfaceFiles(game) == ["ui/main-menu.json", "ui/menu.json"]);
}

// The preview lays rows and columns out the way the UI module stacks them.
unittest
{
    string root = scratchDirectory("interface-layout");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "hud.json");
    write(path, `{"scaling": {"referenceWidth": 1000, "referenceHeight": 500},
        "root": {"kind": "row", "identifier": "root", "padding": 10, "gap": 20,
          "placement": {"width": {"mode": "percent", "value": 100}, "height": {"mode": "percent", "value": 100}},
          "children": [
            {"kind": "button", "identifier": "a", "text": "A", "placement": {"width": 100, "height": 40}},
            {"kind": "pane", "identifier": "gap", "placement": {"width": {"mode": "fill", "value": 1}, "height": 1}},
            {"kind": "column", "identifier": "side", "visible": false, "placement": {"width": 200},
              "children": [{"kind": "label", "identifier": "hint", "text": "Hint"}]},
            {"kind": "label", "identifier": "b", "text": "B", "placement": {"width": 50, "height": 30,
              "vertical": "center"}}]}}`);
    string error;
    InterfaceDocument document = InterfaceDocument.load(path, error);
    assert(document !is null, error);
    double measure(string text, double size, string font)
    {
        return text.length * 10.0;
    }
    PreviewBox[] boxes = layoutInterface(document, 0, &measure);
    size_t a = document.findIdentifier("a"), gap = document.findIdentifier("gap");
    size_t side = document.findIdentifier("side"), b = document.findIdentifier("b");
    assert(boxes[0].width == 1000 && boxes[0].height == 500);
    assert(boxes[a].x == 10 && boxes[a].y == 10 && boxes[a].width == 100 && boxes[a].height == 40);
    // The hidden column takes no space, so the fill pane takes what the button and label leave.
    assert(!boxes[side].shown && boxes[gap].width == 980 - 100 - 50 - 40, boxes[gap].width.to!string);
    assert(boxes[b].x == 1000 - 10 - 50 && boxes[b].y == 10 + (480 - 30) / 2.0);
    assert(previewHit(boxes, 50, 30) == a && previewHit(boxes, 500, 250) == 0);

    // Hierarchy selection never overrides visibility. Show hidden reveals the subtree.
    size_t hint = document.findIdentifier("hint");
    boxes = layoutInterface(document, hint, &measure);
    assert(!boxes[side].shown && !boxes[hint].shown);
    boxes = layoutInterface(document, hint, &measure, true);
    assert(boxes[side].shown && boxes[side].revealed && boxes[hint].shown && boxes[side].width == 200);
    assert(boxes[hint].width == 64 && boxes[hint].x == boxes[side].x);
    assert(previewHit(boxes, boxes[hint].x + 1, boxes[hint].y + 1) == hint);

    // Even the last drawn control can be hidden without enabling Show hidden.
    string menus = buildPath(root, "menus.json");
    write(menus, `{"root": {"kind": "row", "identifier": "viewport", "children": [
        {"kind": "column", "identifier": "hud", "visible": false, "children": [
            {"kind": "label", "identifier": "score", "text": "0"}]},
        {"kind": "pane", "identifier": "margin"},
        {"kind": "column", "identifier": "panel", "visible": false, "children": [
            {"kind": "button", "identifier": "play", "text": "Play"},
            {"kind": "button", "identifier": "quit", "text": "Quit", "visible": false}]}]}}`);
    InterfaceDocument hidden = InterfaceDocument.load(menus, error);
    assert(hidden !is null, error);
    boxes = layoutInterface(hidden, 0, &measure);
    foreach (name; ["hud", "score", "panel", "play", "quit"])
        assert(!boxes[hidden.findIdentifier(name)].shown, name);
    boxes = layoutInterface(hidden, 0, &measure, true);
    foreach (name; ["hud", "score", "panel", "play", "quit"])
    {
        size_t row = hidden.findIdentifier(name);
        // Only what the file itself hides is marked hidden.
        assert(boxes[row].shown && boxes[row].width > 0, name);
        assert(boxes[row].revealed == ["hud", "panel", "quit"].canFind(name), name);
    }
    assert(boxes[hidden.findIdentifier("margin")].shown && !boxes[hidden.findIdentifier("margin")].revealed);

    // Skins, fonts and images resolve the way the game's content references do.
    assert(contentPath("/p/game", "content://@asset:ui-skins.svg") == buildNormalizedPath("/p/game/asset/ui-skins.svg"));
    assert(contentPath("/p/game", "content://@font:a.ttf") == buildNormalizedPath("/p/game/font/a.ttf"));
    assert(contentPath("/p/game", "content://@asset:../secret") is null);
    assert(contentPath("/p/game", "https://example.com/a.svg") is null);
    string skinned = buildPath(root, "ui", "skinned.json");
    mkdirRecurse(buildPath(root, "ui"));
    write(skinned, `{"root": {"kind": "column", "identifier": "root", "children": [
        {"kind": "button", "identifier": "go", "text": "Go",
         "style": {"states": [{"state": "normal", "font": "content://@font:a.ttf", "fontSize": 20,
           "textShadow": {"color": "#00000080", "offsetY": 2}}]},
         "skins": [
           {"resource": "content://@asset:s.svg", "elementId": "normal", "sizing": "nineSlice",
            "nineSlice": {"left": 18, "right": 18, "top": 14, "bottom": 16}},
           {"resource": "content://@asset:s.svg", "elementId": "hovered", "appearance": "hovered"},
           {"resource": "content://@asset:s.svg", "elementId": "focus", "layer": "focus"}]},
        {"kind": "label", "identifier": "logo", "image": "content://@asset:logo.png"}]}}`);
    InterfaceDocument skinnedDocument = InterfaceDocument.load(skinned, error);
    assert(skinnedDocument !is null && skinnedDocument.sourceRoot() == root, error);
    boxes = layoutInterface(skinnedDocument, 0, &measure);
    PreviewBox go = boxes[skinnedDocument.findIdentifier("go")];
    assert(go.skins.length == 1 && go.skins[0].elementId == "normal" && go.skins[0].sizing == "nineSlice");
    assert(go.skins[0].nineSlice == [18.0, 14, 18, 16]);
    auto hovered = layoutInterface(skinnedDocument, 1, &measure, false, 1)[1];
    assert(skinnedDocument.hasButtonArtwork(1));
    assert(hovered.skins.length == 1 && hovered.skins[0].elementId == "hovered");
    auto focused = layoutInterface(skinnedDocument, 1, &measure, false, 2)[1];
    assert(focused.skins[0].elementId == "normal" && focused.focusSkin.elementId == "focus");
    assert(skinnedDocument.buttonSkin(1, "hovered") == "content://@asset:s.svg");
    assert(skinnedDocument.setButtonSkin(1, "hovered", "content://@asset:hover.svg"));
    auto replacement = layoutInterface(skinnedDocument, 1, &measure, false, 1)[1];
    assert(replacement.skins[0].resource == "content://@asset:hover.svg");
    assert(skinnedDocument.setButtonSkin(1, "hovered", null));
    auto fallback = layoutInterface(skinnedDocument, 1, &measure, false, 1)[1];
    assert(fallback.skins[0].elementId == "normal" && fallback.skins[0].nineSlice == go.skins[0].nineSlice);
    assert(skinnedDocument.setButtonSkin(1, "normal", "content://@asset:new.svg"));
    focused = layoutInterface(skinnedDocument, 1, &measure, false, 2)[1];
    assert(focused.skins[0].resource == "content://@asset:new.svg" && focused.focusSkin.elementId == "focus");
    PreviewSkin[buttonStates.length] assigned;
    foreach (index, state; buttonStates)
    {
        assigned[index] = skinnedDocument.buttonSkinArtwork(1, state);
    }
    PreviewSkin background;
    PreviewSkin focusArt;
    buttonSampleArtwork(assigned, 1, background, focusArt);
    assert(background.resource == "content://@asset:new.svg" && focusArt.resource.length == 0);
    buttonSampleArtwork(assigned, 2, background, focusArt);
    assert(background.resource == "content://@asset:new.svg" && focusArt.elementId == "focus");
    buttonSampleArtwork(assigned, 3, background, focusArt);
    assert(background.resource == "content://@asset:new.svg");
    assert(go.font == "content://@font:a.ttf" && go.hasTextShadow && go.shadowY == 2 && go.shadowColor[3] > 0.49);
    PreviewBox logo = boxes[skinnedDocument.findIdentifier("logo")];
    assert(logo.image && logo.iconResource == "content://@asset:logo.png");
}

unittest
{
    string root = scratchDirectory("button-action");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    write(buildPath(game, "manifest.json"), `{"identifier":"arcade","scripts":["@script:game"]}`);
    mkdirRecurse(buildPath(game, "script"));
    write(buildPath(game, "script", "game.js"), "function start() {}");
    write(buildPath(game, "script", "events.json"),
        `{"identifier":"game","resource":"game://@script:game.js","handlers":["start"]}`);
    write(buildPath(game, "script", "inactive.json"),
        `{"resource":"game://@script:other.js","handlers":["ignored"]}`);
    mkdirRecurse(buildPath(game, "ui"));
    string path = buildPath(game, "ui", "menu.json");
    string target = buildPath(game, "ui", "options.json");
    write(target, `{"identifier":"settings","root":{"kind":"column"}}`);
    write(path, `{"identifier":"main","root":{"kind":"column","identifier":"root","children":[
        {"kind":"button","identifier":"play","text":"Play"}]},
        "bindings":[{"controlIdentifier":"play","targetKind":"userPreference","settingIdentifier":"music"}],
        "actions":[{"control":"play","action":"jump"},{"control":"play","event":"pressed","action":"hold"}],
        "scriptHandlers":[{"control":"play","event":"released","script":"game","handler":"up"}]}`);
    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    assert(!ui.visible[buttonActionField ~ ".group"]);
    assert(!ui.visible[buttonActionTargetField ~ ".group"]);
    assert(!ui.visible[buttonActionValueField ~ ".group"]);
    controller.canvasSelected(1);
    assert(ui.visible[buttonActionField ~ ".group"]);
    assert(!ui.visible[buttonActionTargetField ~ ".group"]);
    assert(!ui.visible[buttonActionValueField ~ ".group"]);
    assert(ui.dropdownLabels[buttonActionField] == [
        "None", "Show settings", "Call game.start", "Quit game",
        "New game", "Continue game", "Return to menu",
        "Pause game", "Resume game", "Toggle pause",
        "Load scene…", "Push overlay…", "Pop overlay", "Back",
        "Show element…", "Hide element…", "Toggle element…",
        "Enable control…", "Disable control…",
        "Play animation…", "Stop animation…", "Reset animation…",
        "Play sound…", "Set state…", "Toggle state…", "Reset state…",
        "Apply options", "Discard options", "Reset options…",
    ]);
    assert(ui.dropdownChoice[buttonActionField] == 1);
    auto original = parseJSON(readText(path));

    void choose(ulong id)
    {
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = buttonActionField;
        event.itemId = id;
        controller.onUiEvent(event);
        assert(parseJSON(readText(path))["bindings"] == original["bindings"]);
    }

    choose(2);
    auto loaded = InterfaceDocument.load(path, error);
    assert(loaded.buttonAction(1) == ButtonAction("showScreen", "content://@ui:settings"));
    assert(controller.undo() && parseJSON(readText(path)) == original);
    assert(controller.redo() && ui.dropdownChoice[buttonActionField] == 2);
    choose(3);
    loaded = InterfaceDocument.load(path, error);
    assert(loaded.buttonAction(1) == ButtonAction("handler", "game", "start"));
    assert(parseJSON(readText(path))["actions"] == original["actions"]);
    choose(4);
    assert(InterfaceDocument.load(path, error).buttonAction(1).kind == "quit");

    // Context-appropriate target and value fields appear for declarative UI Flow actions.
    choose(23); // A missing sound must not overwrite Quit with a broken action.
    assert(InterfaceDocument.load(path, error).buttonAction(1).kind == "quit");
    controller.onUiEvent(buttonEvent(soundsButton));
    assert(ui.modals[soundDialog] && ui.texts[soundName] == "bubbly-click");
    controller.onUiEvent(dialogEvent(soundDialog));
    assert(!ui.modals[soundDialog], ui.texts[soundError]);
    choose(23);
    assert(InterfaceDocument.load(path, error).buttonAction(1) ==
        ButtonAction("playSound", "content://@audio:bubbly-click.wav"));
    controller.onUiEvent(buttonEvent(soundsButton));
    controller.onUiEvent(dialogEvent(soundDialog));
    assert(ui.modals[soundDialog] && ui.texts[soundError].canFind("already exists"));
    controller.onUiEvent(buttonEvent(soundWhale));
    controller.onUiEvent(dialogEvent(soundDialog));
    assert(ui.dropdownLabels[buttonActionTargetField] == ["bubbly-click.wav", "whale-call.wav"]);
    string click = buildPath(game, "audio", "bubbly-click.wav");
    string call = buildPath(game, "audio", "whale-call.wav");
    import std.file : getSize;
    assert(getSize(click) == 44 + 24000 && getSize(call) == 44 + 192000);
    controller.onUiEvent(buttonEvent(soundsButton));
    controller.onUiEvent(buttonEvent(soundImport));
    closeSelector(ui, controller, call);
    ui.texts[soundName] = "imported";
    controller.onUiEvent(dialogEvent(soundDialog));
    assert(!ui.modals[soundDialog], ui.texts[soundError]);
    assert(projectAudioResources(game).length == 3);
    string invalid = buildPath(root, "bad.wav");
    write(invalid, "bad audio");
    assert(!saveProjectSound(game, "bad", invalid, false, error).length && error.length);
    assert(!saveProjectSound(game, "../escape", "", false, error).length && error.length);
    assert(projectAudioResources(game).length == 3);
    assert(parseJSON(readText(buildPath(game, "manifest.json")))["optionalCapabilities"].array
        .canFind(JSONValue("bluelava.audio")));
    // Add and reorder around an existing action, then edit and remove only the selected step.
    auto press = (string control) { controller.onUiEvent(buttonEvent(control)); };
    press(actionAdd);
    assert(ui.texts[actionCaption] == "New click action");
    choose(2);
    auto sequence = InterfaceDocument.load(path, error);
    assert(sequence.buttonActionCount(1) == 2 && sequence.buttonAction(1).kind == "playSound");
    assert(sequence.buttonAction(1, 1) == ButtonAction("showScreen", "content://@ui:settings"));
    press(actionEarlier);
    assert(ui.texts[actionCaption] == "Click action 1 of 2");
    assert(controller.openInterface().buttonAction(1).kind == "showScreen");
    press(actionNext);
    assert(ui.dropdownChoice[buttonActionField] == 23);
    UiEvent pick;
    pick.kind = UiEventKind.dropdownSelectionChanged;
    pick.controlIdentifier = buttonActionTargetField;
    pick.itemId = 3;
    controller.onUiEvent(pick);
    assert(controller.openInterface().buttonAction(1, 1).target == "content://@audio:whale-call.wav");
    press(actionPrevious);
    choose(3);
    sequence = InterfaceDocument.load(path, error);
    assert(sequence.buttonAction(1) == ButtonAction("handler", "game", "start"));
    assert(sequence.buttonAction(1, 1).target == "content://@audio:whale-call.wav");
    assert(sequence.binding(1) == "setting:music");
    press(actionLater);
    assert(controller.openInterface().buttonAction(1).kind == "playSound");
    choose(1);
    assert(controller.openInterface().buttonActionCount(1) == 1);
    assert(controller.openInterface().buttonAction(1).target == "content://@audio:whale-call.wav");
    assert(controller.undo() && controller.openInterface().buttonActionCount(1) == 2);
    assert(controller.redo() && controller.openInterface().buttonActionCount(1) == 1);

    choose(14); // Back
    assert(!ui.visible[buttonActionTargetField ~ ".group"]);
    assert(!ui.visible[buttonActionValueField ~ ".group"]);
    assert(InterfaceDocument.load(path, error).buttonAction(1).kind == "back");
    choose(15); // Show element…
    assert(ui.visible[buttonActionTargetField ~ ".group"]);
    assert(!ui.visible[buttonActionValueField ~ ".group"]);
    assert(InterfaceDocument.load(path, error).buttonAction(1).kind == "showControl");
    choose(24); // Set state…
    assert(ui.visible[buttonActionTargetField ~ ".group"]);
    assert(ui.visible[buttonActionValueField ~ ".group"]);
    assert(InterfaceDocument.load(path, error).buttonAction(1).kind == "setState");

    // Rename keeps control-targeted flow actions synchronized, and missing targets are flagged.
    auto liveDoc = controller.openInterface();
    assert(liveDoc.setButtonAction(1, ButtonAction("showControl", "play"), error), error);
    assert(liveDoc.setIdentifier(1, "go", error), error);
    assert(liveDoc.buttonAction(1) == ButtonAction("showControl", "go"));
    assert(liveDoc.setButtonAction(1, ButtonAction("showControl", "deleted-control"), error), error);
    controller.canvasSelected(0);
    controller.canvasSelected(1);
    assert(ui.texts[designerProblemIdentifier].canFind("missing or renamed"),
        ui.texts[designerProblemIdentifier]);

    // Restore original button action state for the remaining assertions.
    assert(liveDoc.setIdentifier(1, "play", error), error);
    assert(liveDoc.setButtonAction(1, ButtonAction.init, error), error);
    assert(liveDoc.save(error), error);
    controller.canvasSelected(0);
    controller.canvasSelected(1);
    choose(1);
    assert(parseJSON(readText(path)) == original);
    write(target, `{"identifier":"settings"}`);
    choose(2);
    assert(ui.texts[designerProblemIdentifier].canFind("no longer available"));
    assert(parseJSON(readText(path)) == original);

    assert(loaded.setIdentifier(1, "start-game", error), error);
    assert(loaded.buttonAction(1).handler == "start");
    auto copy = loaded.duplicate(1, error);
    assert(loaded.buttonAction(copy) == loaded.buttonAction(1));
    assert(loaded.binding(copy) is null && loaded.binding(1) == "setting:music");
    assert(loaded.remove(copy, error) != size_t.max);
    assert(loaded.remove(1, error) != size_t.max);
    auto empty = parseJSON(loaded.source());
    foreach (group; ["bindings", "actions", "scriptHandlers"])
    {
        assert((group in empty.object) is null);
    }
}

unittest
{
    string root = scratchDirectory("button-appearance");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1);
    assert(menu.insert(0, "button", error) == 2);
    menu.setText(1, "Start dive");
    assert(menu.setTypography(1, Typography(boldFont, 22, null), error), error);
    assert(menu.setBinding(1, "script:play", error), error);
    assert(menu.save(error), error);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    assert(!ui.modals.get(buttonStyleDialog, false));
    controller.canvasSelected(1);
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    assert(ui.modals[buttonStyleDialog]);
    string original = readText(menu.path);
    controller.onUiEvent(dialogEvent(buttonStyleDialog));
    assert(readText(menu.path) == original);
    UiEvent preview;
    preview.kind = UiEventKind.dropdownSelectionChanged;
    preview.controlIdentifier = buttonStatePreview;
    preview.itemId = 3;
    controller.onUiEvent(preview);
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    assert(ui.dropdownChoice[buttonStatePreview] == 3 && readText(menu.path) == original);
    ui.dropdownChoice[buttonStyleVariant] = 2;
    ui.texts[buttonStylePrefix ~ "normal.background"] = "#00726c";
    ui.texts[buttonStylePrefix ~ "normal.border"] = "#70fff0";
    ui.texts[buttonStylePrefix ~ "hovered.background"] = "#098984";
    ui.texts[buttonStylePrefix ~ "pressed.background"] = "#083860";
    ui.texts[buttonStylePrefix ~ "disabled.text"] = "#b0c6cb";
    foreach (bad; ["#ff000000", "wrong", "#12gg34"])
    {
        ui.texts[buttonStylePrefix ~ "focus.border"] = bad;
        controller.onUiEvent(dialogEvent(buttonStyleDialog));
        assert(ui.modals[buttonStyleDialog] && ui.texts[buttonStyleError].length && readText(menu.path) == original);
    }
    ui.texts[buttonStylePrefix ~ "focus.border"] = "#ffdb55";
    UiEvent changed;
    changed.kind = UiEventKind.textChanged;
    changed.controlIdentifier = buttonStylePrefix ~ "focus.border";
    controller.onUiEvent(changed);
    assert(ui.styles[buttonStylePrefix ~ "focus.sample"].states[0].border == UiColor(1, 0xdb / 255.0f, 0x55 / 255.0f, 1));
    assert(readText(menu.path) == original);
    controller.onUiEvent(dialogEvent(buttonStyleDialog));
    auto saved = InterfaceDocument.load(menu.path, error);
    assert(saved !is null && saved.buttonAppearance(1).variant == "suggested", error);
    assert(saved.buttonAppearance(2) == ButtonAppearance.init && !saved.hasButtonArtwork(1));
    assert(saved.typography(1).font == boldFont && saved.typography(1).size == 22 && saved.binding(1) == "script:play");
    auto normal = layoutInterface(saved, 1, null)[1].button;
    assert(normal.fill[1] == 0x72 / 255.0f && normal.edge[1] == 1);
    auto hover = layoutInterface(saved, 1, null, false, 1)[1].button;
    assert(hover.fill[1] == 0x89 / 255.0f && hover.edge == normal.edge);
    auto focus = layoutInterface(saved, 1, null, false, 2)[1].button;
    assert(focus.focused && focus.fill == normal.fill && focus.edge[1] == 0xdb / 255.0f);
    auto pressed = layoutInterface(saved, 1, null, false, 3)[1].button;
    assert(pressed.fill[2] == 0x60 / 255.0f);
    assert(focus.unfocusedBorder == normal.edge);
    auto disabled = layoutInterface(saved, 1, null, false, 4);
    assert(disabled[1].button.disabled && disabled[1].textColor[3] == 0.48f && !disabled[2].button.disabled);
    string styled = readText(menu.path);
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    assert(ui.texts[buttonStylePrefix ~ "focus.border"] == "#ffdb55" && ui.dropdownChoice[buttonStyleVariant] == 2);
    controller.onUiEvent(buttonEvent(buttonStyleReset));
    assert(readText(menu.path) == styled);
    controller.onUiEvent(dialogEvent(buttonStyleDialog));
    assert(readText(menu.path) == original);
    assert(controller.undo() && readText(menu.path) == styled);
    assert(controller.redo() && readText(menu.path) == original);

    controller.canvasSelected(1);
    string external = buildPath(root, "dive.svg");
    string imported = buildPath(game, "asset", "backgrounds", "dive.svg");
    string reference = "content://@asset:backgrounds/dive.svg";
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "normal.skin"));
    auto picker = ui.created[browseDialogIdentifier].modal.fileSelector;
    assert(picker.acceptsFile("dive.svg") && !picker.acceptsFile("dive.png"));
    closeSelector(ui, controller, null);
    assert(!ui.enabled[buttonStylePrefix ~ "normal.clear"]);
    write(external, "broken");
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "normal.skin"));
    closeSelector(ui, controller, external);
    assert(ui.texts[buttonStyleError].length && ui.texts[buttonStylePrefix ~ "normal.sample"] == "Invalid SVG" &&
        ui.skins[buttonStylePrefix ~ "normal.sample"].length == 0 && !exists(imported));
    controller.onUiEvent(dialogEvent(buttonStyleDialog));
    assert(ui.modals[buttonStyleDialog] && ui.texts[buttonStyleError].length && !exists(imported));
    write(external, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="8"><circle r="4"/></svg>`);
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "normal.skin"));
    closeSelector(ui, controller, external);
    assert(ui.texts[buttonStylePrefix ~ "normal.skin"] == "dive.svg" && !exists(imported));
    assert(ui.skins[buttonStylePrefix ~ "normal.sample"].length == 1 &&
        ui.skins[buttonStylePrefix ~ "normal.sample"][0].resource == "preview://normal");
    assert(ui.skins[buttonStylePrefix ~ "hovered.sample"][0].resource == "preview://normal");
    assert(ui.texts[buttonStylePrefix ~ "normal.sample"] == "Start dive");
    string hoverSvg = buildPath(root, "hover.svg");
    string pressedSvg = buildPath(root, "pressed.svg");
    write(hoverSvg, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="8"><rect width="16" height="8" fill="#0f0"/></svg>`);
    write(pressedSvg, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="8"><rect width="16" height="8" fill="#00f"/></svg>`);
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "hovered.skin"));
    closeSelector(ui, controller, hoverSvg);
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "pressed.skin"));
    closeSelector(ui, controller, pressedSvg);
    assert(ui.skins[buttonStylePrefix ~ "hovered.sample"][0].resource == "preview://hovered");
    assert(ui.skins[buttonStylePrefix ~ "pressed.sample"][0].resource == "preview://pressed");
    assert(ui.skins[buttonStylePrefix ~ "focus.sample"][0].resource == "preview://normal");
    string focusSvg = buildPath(root, "focus.svg");
    write(focusSvg, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="8"><rect width="16" height="8" fill="#ff0"/></svg>`);
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "focus.skin"));
    closeSelector(ui, controller, focusSvg);
    assert(ui.skins[buttonStylePrefix ~ "focus.sample"].length == 2 &&
        ui.skins[buttonStylePrefix ~ "focus.sample"][0].resource == "preview://normal" &&
        ui.skins[buttonStylePrefix ~ "focus.sample"][1].resource == "preview://focus" &&
        ui.skins[buttonStylePrefix ~ "focus.sample"][1].layer == UiArtworkLayer.overlay);
    assert(!exists(imported) && readText(menu.path) == original);
    UiEvent cancelled;
    cancelled.kind = UiEventKind.modalClosed;
    cancelled.controlIdentifier = buttonStyleDialog;
    controller.onUiEvent(cancelled);
    ui.modals[buttonStyleDialog] = false;
    assert(readText(menu.path) == original && !exists(imported));
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "normal.skin"));
    closeSelector(ui, controller, external);
    controller.onUiEvent(dialogEvent(buttonStyleDialog));
    auto reopened = InterfaceDocument.load(menu.path, error);
    assert(readText(external) == readText(imported));
    assert(reopened.buttonSkin(1, "normal") == reference && !reopened.buttonSkin(2, "normal").length);
    assert(reopened.binding(1) == "script:play" && reopened.typography(1).size == 22);
    assert(layoutInterface(reopened, 1, null)[1].skins[0].resource == reference);
    controller.onUiEvent(buttonEvent(buttonStyleEdit));
    controller.onUiEvent(buttonEvent(buttonStylePrefix ~ "normal.clear"));
    controller.onUiEvent(dialogEvent(buttonStyleDialog));
    assert(readText(menu.path) == original && !exists(imported) && exists(external));
    assert(controller.undo() && controller.openInterface().buttonSkin(1, "normal") == reference && exists(imported));
}

unittest
{
    string root = scratchDirectory("button-preservation");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "ui.json");
    write(path, `{"root":{"kind":"button","style":{"variant":"pill","states":[
        {"background":[0,0,1],"paddingX":8},{"state":"selected","background":"#ff0000"},
        {"state":"hovered","text":"#eeeeee"}]}}}`);
    string error;
    auto document = InterfaceDocument.load(path, error);
    assert(document !is null, error);
    auto appearance = document.buttonAppearance(0);
    assert(appearance.colors[0][0] == "#0000FF" && appearance.colors[1][2] == "#eeeeee");
    appearance.colors[1][1] = "#123456";
    assert(document.setButtonAppearance(0, appearance, error), error);
    assert(document.save(error), error);
    auto states = parseJSON(readText(path))["root"]["style"]["states"];
    assert(states[0]["background"].type == JSONType.array && states[0]["paddingX"].integer == 8);
    assert(states[1]["state"].str == "selected" && states[1]["background"].str == "#ff0000");
    assert(states[2]["text"].str == "#eeeeee" && states[2]["border"].str == "#123456");
}

unittest
{
    string root = scratchDirectory("motion-fields");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1);
    assert(menu.insert(0, "label", error, "content://@asset:fish.svg") == 2);
    assert(menu.save(error), error);
    string original = readText(menu.path);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    controller.canvasSelected(0);
    assert(!ui.enabled[motionButton] && !ui.enabled[motionPreview]);
    controller.canvasSelected(2);
    assert(ui.enabled[motionButton]);
    controller.onUiEvent(buttonEvent(motionButton));
    assert(ui.modals[motionDialog]);
    foreach (invalid; ["0", "-2", "nan", "", "bad"])
    {
        ui.texts[motionDuration] = invalid;
        controller.onUiEvent(dialogEvent(motionDialog));
        assert(ui.modals[motionDialog] && ui.texts[motionError].length && readText(menu.path) == original);
    }
    ui.texts[motionStartX] = "-40";
    ui.texts[motionStartY] = "20";
    ui.texts[motionEndX] = "80";
    ui.texts[motionEndY] = "-10";
    ui.texts[motionDuration] = "2.5";
    ui.dropdownChoice[motionRepeat] = 2;
    controller.onUiEvent(dialogEvent(motionDialog));
    assert(!ui.modals[motionDialog] && ui.enabled[motionPreview]);
    auto reopened = InterfaceDocument.load(menu.path, error);
    auto boxes = layoutInterface(reopened, 2, null);
    assert(boxes[2].iconResource == "content://@asset:fish.svg");
    assert(interfaceNodeLabel(reopened.nodes[2]) == "Image: fish");
    auto size = reopened.controlLayout(2);
    size.width = PreviewSize(UiSizeKind.fixed, 120);
    size.height = PreviewSize(UiSizeKind.fixed, 80);
    assert(reopened.setLayout(2, size, error), error);
    boxes = layoutInterface(reopened, 2, null);
    assert(boxes[2].iconWidth == 120 && boxes[2].iconHeight == 80);
    auto path = reopened.motion(2);
    assert(path.enabled && path.repeat == UiMotionRepeat.loop && path.duration == 2.5);
    assert(path.offset(3.75) == [20.0, 5.0]);
    assert(path.offset(5) == [-40.0, 20.0]);
    path.repeat = UiMotionRepeat.once;
    assert(path.offset(5) == [80.0, -10.0]);
    assert(!reopened.motion(1).enabled);
    controller.onUiEvent(buttonEvent(motionButton));
    assert(ui.dropdownChoice[motionRepeat] == 2 && ui.texts[motionStartX] == "-40");
    ui.dropdownChoice[motionRepeat] = 4;
    controller.onUiEvent(dialogEvent(motionDialog));
    assert(!ui.enabled[motionPreview] && readText(menu.path) == original);
}

unittest
{
    string root = scratchDirectory("layout-fields");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1);
    assert(menu.insert(0, "button", error) == 2);
    menu.setText(1, "Start dive");
    menu.setText(2, "Quit");
    assert(menu.save(error), error);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));

    void openLayout(size_t row)
    {
        controller.canvasSelected(row);
        assert(ui.enabled[layoutButton]);
        controller.onUiEvent(buttonEvent(layoutButton));
        assert(ui.modals[layoutDialog]);
    }

    string original = readText(menu.path);
    openLayout(0);
    assert(ui.texts[layoutWidth ~ ".value"] == "100" && ui.texts[layoutPadding] == "24");
    controller.onUiEvent(dialogEvent(layoutDialog));
    assert(readText(menu.path) == original);
    openLayout(0);
    ui.dropdownChoice[layoutHorizontal] = 2;
    ui.dropdownChoice[layoutVertical] = 2;
    ui.texts[layoutPadding] = "32";
    foreach (invalid; ["-1", "nan", "invalid", "2147483648"])
    {
        ui.texts[layoutGap] = invalid;
        controller.onUiEvent(dialogEvent(layoutDialog));
        assert(ui.modals[layoutDialog] && ui.texts[layoutError].length && readText(menu.path) == original);
    }
    ui.texts[layoutGap] = "20";
    ui.texts[layoutWidth ~ ".value"] = "101";
    controller.onUiEvent(dialogEvent(layoutDialog));
    assert(ui.modals[layoutDialog] && readText(menu.path) == original);
    ui.texts[layoutWidth ~ ".value"] = "100";
    controller.onUiEvent(dialogEvent(layoutDialog));
    assert(!ui.modals[layoutDialog]);
    auto reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened.controlLayout(0).padding == 32 && reopened.controlLayout(0).gap == 20);
    auto boxes = layoutInterface(reopened, 0, null);
    assert(boxes[1].text == "Start dive" && boxes[2].text == "Quit");
    assert(boxes[1].x + boxes[1].width / 2 == 640 && boxes[2].x + boxes[2].width / 2 == 640);
    assert(abs(boxes[1].y + boxes[2].y + boxes[2].height - 720) < 0.001);
    assert(abs(boxes[2].y - boxes[1].y - boxes[1].height - 20) < 0.001);
    string centered = readText(menu.path);
    assert(controller.undo() && readText(menu.path) == original);
    assert(controller.redo() && readText(menu.path) == centered);

    openLayout(1);
    assert(ui.dropdownChoice[layoutInParent] == 5 && !ui.enabled[layoutWidth ~ ".value"]);
    ui.dropdownChoice[layoutWidth] = 4;
    ui.texts[layoutWidth ~ ".value"] = "0";
    controller.onUiEvent(dialogEvent(layoutDialog));
    assert(ui.modals[layoutDialog] && readText(menu.path) == centered);
    ui.dropdownChoice[layoutWidth] = 3;
    ui.texts[layoutWidth ~ ".value"] = "50";
    ui.dropdownChoice[layoutHeight] = 2;
    ui.texts[layoutHeight ~ ".value"] = "56";
    ui.dropdownChoice[layoutInParent] = 3;
    controller.onUiEvent(dialogEvent(layoutDialog));
    reopened = InterfaceDocument.load(menu.path, error);
    boxes = layoutInterface(reopened, 1, null);
    assert(boxes[1].height == 56 && boxes[1].width == 608 && boxes[1].x == 640);
    assert(boxes[2].x + boxes[2].width / 2 == 640);
    openLayout(1);
    assert(ui.dropdownChoice[layoutInParent] == 3 && ui.texts[layoutHeight ~ ".value"] == "56");
    ui.dropdownChoice[layoutInParent] = 5;
    ui.dropdownChoice[layoutWidth] = 1;
    ui.dropdownChoice[layoutHeight] = 1;
    controller.onUiEvent(dialogEvent(layoutDialog));
    assert(readText(menu.path) == centered);
}

unittest
{
    string root = scratchDirectory("row-placement");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "row.json");
    write(path, `{"root":{"kind":"row","gap":20,"padding":10,"paneHorizontal":"end","paneVertical":"center",
        "placement":{"width":1000,"height":300},"children":[
        {"kind":"button","text":"Play","placement":{"w":{"mode":"percent","value":50},"h":60,"av":"end","shrink":1}},
        {"kind":"button","text":"Quit","placement":{"width":120,"height":40}}]}}`);
    string error;
    auto document = InterfaceDocument.load(path, error);
    assert(document !is null, error);
    auto boxes = layoutInterface(document, 0, null);
    assert(boxes[1].width == 480 && boxes[1].x == 370 && boxes[1].y == 230);
    assert(boxes[2].x == 870 && boxes[2].y == 130);
    auto change = document.controlLayout(1);
    change.width = PreviewSize(UiSizeKind.fill, 2);
    change.vertical = null;
    assert(document.setLayout(1, change, error), error);
    assert(document.save(error), error);
    auto place = parseJSON(readText(path))["root"]["children"][0]["placement"];
    assert("w" !in place && "av" !in place && place["h"].integer == 60 && place["shrink"].integer == 1);
    auto saved = InterfaceDocument.load(path, error);
    assert(saved.controlLayout(1) == change);
    boxes = layoutInterface(saved, 1, null);
    assert(boxes[1].x == 10 && boxes[1].width == 840 && boxes[1].y == 120);
    auto row = saved.controlLayout(0);
    row.paneVertical = "stretch";
    change.height = PreviewSize.init;
    assert(saved.setLayout(0, row, error), error);
    assert(saved.setLayout(1, change, error), error);
    boxes = layoutInterface(saved, 1, null);
    assert(boxes[1].y == 10 && boxes[1].height == 280);
    assert(boxes[2].y == 10 && boxes[2].height == 40);
}

// The same centered stack is arranged by Sulfur in the provider test.
unittest
{
    string root = scratchDirectory("label-layout");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "menu.json");
    write(path, `{"scaling":{"referenceWidth":1280,"referenceHeight":720},
        "root":{"kind":"column","identifier":"menu","padding":24,"gap":12,
          "paneHorizontal":"center","paneVertical":"center",
          "placement":{"width":{"mode":"percent","value":100},"height":{"mode":"percent","value":100}},
          "children":[
            {"kind":"label","identifier":"title","text":"Title","style":{"states":[{"fontSize":39}]}},
            {"kind":"label","identifier":"name","text":"Name","style":{"states":[{"fontSize":82}]}},
            {"kind":"label","identifier":"tag","text":"Tag","style":{"states":[{"fontSize":20}]}},
            {"kind":"button","identifier":"play","text":"Play","placement":{"width":320,"height":64}},
            {"kind":"button","identifier":"help","text":"Help","placement":{"width":320,"height":64}},
            {"kind":"button","identifier":"quit","text":"Quit","placement":{"width":320,"height":64}}
          ]}}`);
    string error;
    auto document = InterfaceDocument.load(path, error);
    assert(document !is null, error);
    auto boxes = layoutInterface(document, 0, (string text, double size, string font) => 300.0);
    foreach (i, top; [124.35, 199.05, 329.65, 379.65, 455.65, 531.65])
    {
        auto box = boxes[i + 1];
        assert(abs(box.y - top) < 0.01 && box.x + box.width / 2 == 640);
        if (i < 3)
            assert(!box.hasBackground && box.width == 324);
    }
}

// Typography edits the normal state and respects unrelated fields, explicit variants and state overrides.
unittest
{
    string root = scratchDirectory("text-style");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"label","identifier":"title","text":"Menu",
        "style":{"variant":"flat","states":[{"text":[1,0,0.5],"paddingX":10,"background":[0,0.5,1,0.75]},
        {"state":"hovered","fontSize":28,"text":"#ffffff"}]}}}`);
    string error;
    auto document = InterfaceDocument.load(path, error);
    assert(document !is null, error);
    auto style = document.typography(0);
    assert(style.color == "#FF0080" && style.background == "#0080FFBF");
    style.size = 24.5;
    style.font = regularFont;
    assert(document.setTypography(0, style, error), error);
    assert(document.save(error), error);
    document = InterfaceDocument.load(path, error);
    assert(document.typography(0) == style);
    auto state = parseJSON(readText(path))["root"]["style"]["states"][0];
    assert(state["text"].type == JSONType.array && state["background"].type == JSONType.array);
    auto box = layoutInterface(document, 0, (string text, double size, string font) => 80.0)[0];
    assert(box.paddingX == 10 && box.paddingY == 0);
    assert(box.hasBackground && abs(box.background[3] - 0.75f) < 0.002);
    assert(document.setTypography(0, Typography.init, error), error);
    assert(document.save(error), error);
    auto saved = parseJSON(readText(path))["root"]["style"];
    assert(saved["variant"].str == "flat");
    assert(saved["states"][0].object.length == 1 && saved["states"][0]["paddingX"].integer == 10);
    assert(saved["states"][1]["fontSize"].integer == 28 && saved["states"][1]["text"].str == "#ffffff");
}

unittest
{
    import std.file : copy;

    string root = scratchDirectory("typography");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1);
    assert(menu.insert(0, "label", error) == 2);
    string caption = "Start a new dive into the Mariana Trench";
    menu.setText(1, caption);
    assert(menu.save(error), error);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    assert(!ui.enabled[typographyButton]);
    controller.canvasSelected(1);
    assert(ui.enabled[typographyButton]);
    string original = readText(menu.path);
    controller.onUiEvent(buttonEvent(typographyButton));
    assert(ui.modals[typographyDialog]);
    assert(!ui.visible[typographySurface]);
    ui.texts[typographySize] = "nan";
    controller.onUiEvent(dialogEvent(typographyDialog));
    assert(ui.modals[typographyDialog] && readText(menu.path) == original);
    ui.texts[typographySize] = "38";
    ui.texts[typographyColor] = "#0g0000";
    controller.onUiEvent(dialogEvent(typographyDialog));
    assert(ui.modals[typographyDialog] && readText(menu.path) == original);
    ui.texts[typographyColor] = "#ffd65bcc";
    UiEvent bold;
    bold.kind = UiEventKind.dropdownSelectionChanged;
    bold.controlIdentifier = typographyWeight;
    bold.itemId = 2;
    controller.onUiEvent(bold);
    controller.onUiEvent(dialogEvent(typographyDialog));
    auto reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened.typography(1) == Typography(boldFont, 38, "#ffd65bcc"));
    auto box = layoutInterface(reopened, 1, (string text, double size, string font) => 720.0)[1];
    assert(box.text == caption && box.font == boldFont && box.fontSize == 38 && box.width >= 720);
    assert(box.hasTextColor && abs(box.textColor[3] - 0.8f) < 0.001);
    controller.onUiEvent(buttonEvent(typographyButton));
    assert(ui.dropdownChoice[typographyWeight] == 2 && ui.texts[typographyColor] == "#ffd65bcc");
    controller.onUiEvent(buttonEvent(typographyReset));
    controller.onUiEvent(dialogEvent(typographyDialog));
    assert(readText(menu.path) == original);
    assert(controller.undo() && controller.openInterface().typography(1).font == boldFont);
    assert(controller.redo() && readText(menu.path) == original);

    controller.canvasSelected(2);
    controller.onUiEvent(buttonEvent(typographyButton));
    assert(ui.visible[typographySurface] && !ui.texts[typographyBackground].length);
    ui.texts[typographyBackground] = "#bad";
    controller.onUiEvent(dialogEvent(typographyDialog));
    assert(ui.modals[typographyDialog] && readText(menu.path) == original);
    controller.onUiEvent(buttonEvent(typographyMidnight));
    controller.onUiEvent(dialogEvent(typographyDialog));
    reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened.typography(2).background == "#191970");
    controller.onUiEvent(buttonEvent(typographyButton));
    controller.onUiEvent(buttonEvent(typographyReset));
    assert(ui.texts[typographyBackground] == "#191970");
    ui.texts[typographyBackground] = "";
    controller.onUiEvent(dialogEvent(typographyDialog));
    assert(readText(menu.path) == original);

    controller.canvasSelected(1);
    controller.onUiEvent(buttonEvent(typographyButton));
    controller.onUiEvent(buttonEvent(typographyBrowse));
    assert(ui.created[browseDialogIdentifier].modal.fileSelector.acceptsFile("Face.TTF"));
    string bad = buildPath(root, "invalid.ttf");
    write(bad, "broken");
    closeSelector(ui, controller, bad);
    controller.onUiEvent(dialogEvent(typographyDialog));
    assert(ui.modals[typographyDialog] && readText(menu.path) == original);
    assert(!exists(buildPath(game, "asset", "fonts", "invalid.ttf")));
    string regular = buildPath(root, "Test-Regular.ttf");
    copy(runfilePath("resources/fonts/LiberationSans-Regular.ttf"), regular);
    copy(runfilePath("resources/fonts/LiberationSans-Bold.ttf"), buildPath(root, "Test-Bold.ttf"));
    controller.onUiEvent(buttonEvent(typographyBrowse));
    closeSelector(ui, controller, regular);
    assert(ui.dropdownLabels[typographyWeight] == ["Regular", "Bold"]);
    controller.onUiEvent(bold);
    assert(!exists(buildPath(game, "asset", "fonts", "Test-Bold.ttf")));
    controller.onUiEvent(dialogEvent(typographyDialog));
    reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened.typography(1).font == "content://@asset:fonts/Test-Bold.ttf");
    assert(exists(buildPath(game, "asset", "fonts", "Test-Bold.ttf")));
    assert(!exists(buildPath(game, "asset", "fonts", "Test-Regular.ttf")));
}

// Screen artwork uses a root skin and leaves controls, bindings and selection in place.
unittest
{
    string root = scratchDirectory("screen-art");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string assets = buildPath(game, "asset");
    mkdirRecurse(assets);
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1);
    assert(menu.setBinding(1, "script:go", error));
    assert(menu.save(error), error);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    controller.canvasSelected(1);

    void choose(string file)
    {
        controller.onUiEvent(buttonEvent(designerChooseBackgroundIdentifier));
        auto picker = ui.created[browseDialogIdentifier].modal.fileSelector;
        assert(picker.mode == UiFileSelectorMode.file);
        assert(picker.acceptsFile("a.PNG") && picker.acceptsFile("a.jpg") && picker.acceptsFile("a.jpeg") &&
            picker.acceptsFile("a.webp") && picker.acceptsFile("a.bmp") && picker.acceptsFile("a.ppm") &&
            picker.acceptsFile("a.hdr") && picker.acceptsFile("a.ktx2") && picker.acceptsFile("a.svg") &&
            !picker.acceptsFile("a.txt"));
        closeSelector(ui, controller, file);
    }

    assert(ui.enabled[designerChooseBackgroundIdentifier] && !ui.enabled[designerClearBackgroundIdentifier]);
    string original = readText(menu.path);
    choose(null);
    assert(readText(menu.path) == original);
    string svg = buildPath(root, "sea floor.SVG");
    string artwork = `<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><circle r="4"/></svg>`;
    write(svg, artwork);
    choose(svg);
    string reference = "content://@asset:backgrounds/sea floor.SVG";
    string imported = buildPath(assets, "backgrounds", "sea floor.SVG");
    assert(readText(imported) == artwork);
    assert(controller.openInterface().background() == reference);
    assert(ui.enabled[designerClearBackgroundIdentifier] && ui.texts[designerIdentifierField] == "button");
    string saved = readText(menu.path);
    auto reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened.background() == reference && reopened.binding(1) == "script:go");
    auto boxes = layoutInterface(reopened, 1, (string text, double size, string font) => 20.0);
    assert(boxes.length == 2 && boxes[0].skins[0].resource == reference);
    assert(boxes[0].width == 1280 && boxes[0].height == 720 && previewHit(boxes, 25, 25) == 1);

    choose(null);
    assert(readText(menu.path) == saved);
    string broken = buildPath(root, "broken.png");
    write(broken, "invalid");
    choose(broken);
    assert(ui.texts[designerProblemIdentifier].length != 0 && readText(menu.path) == saved);
    write(broken, artwork);
    choose(broken);
    assert(ui.texts[designerProblemIdentifier].length != 0 && readText(menu.path) == saved);
    assert(!exists(buildPath(assets, "backgrounds", "broken.png")));
    write(svg, artwork ~ "\n");
    choose(svg);
    assert(controller.openInterface().background() == "content://@asset:backgrounds/sea floor-2.SVG");
    assert(!exists(imported) && exists(svg));
    assert(controller.undo() && readText(imported) == artwork);
    assert(controller.redo() && !exists(imported));

    import std.file : copy;
    string png = buildPath(assets, "fish.png");
    copy(runfilePath("resources/branding/icon.png"), png);
    choose(png);
    assert(controller.openInterface().background() == "content://@asset:fish.png");
    assert(!exists(buildPath(assets, "backgrounds", "fish.png")));
    controller.onUiEvent(buttonEvent(designerClearBackgroundIdentifier));
    assert(readText(menu.path) == original && exists(png));
    assert(controller.undo() && controller.openInterface().background() == "content://@asset:fish.png");
    assert(controller.redo() && readText(menu.path) == original);
}

// Replacing an image control updates only its source, separate from the screen background.
unittest
{
    import std.file : copy;
    import std.json : JSONOptions;

    string root = scratchDirectory("replace-image");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string assets = buildPath(game, "asset");
    mkdirRecurse(assets);
    string bgPath = buildPath(assets, "backdrop.png");
    copy(runfilePath("resources/branding/icon.png"), bgPath);
    string originalPng = buildPath(assets, "hero.png");
    copy(runfilePath("resources/branding/icon.png"), originalPng);
    string replacementSvg = buildPath(root, "hero next.svg");
    string svgMarkup = `<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><circle cx="32" cy="32" r="24"/></svg>`;
    write(replacementSvg, svgMarkup);
    string replacementPng = buildPath(root, "hero-v2.png");
    copy(runfilePath("resources/branding/icon.png"), replacementPng);

    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    menu.setBackground("content://@asset:backdrop.png");
    assert(menu.insert(0, "button", error) == 1);
    assert(menu.insert(0, "column", error) == 2);
    assert(menu.insert(2, "label", error, "content://@asset:hero.png") == 3);
    assert(menu.setIdentifier(3, "hero-art", error), error);
    assert(menu.insert(2, "label", error) == 4);
    menu.setText(4, "Caption");
    // Place an image-backed label too, as existing project menus author them.
    assert(menu.insert(0, "button", error) == 5);
    assert(menu.save(error), error);

    auto docJson = parseJSON(readText(menu.path), JSONOptions.preserveObjectOrder);
    auto children = docJson["root"]["children"].array;
    auto panelChildren = children[1]["children"].array;
    panelChildren[0]["placement"] = parseJSON(`{"absolute":true,"x":40,"y":60,"width":180,"height":120}`,
        JSONOptions.preserveObjectOrder);
    panelChildren[0]["iconWidth"] = JSONValue(180);
    panelChildren[0]["iconHeight"] = JSONValue(120);
    panelChildren[0]["motion"] = parseJSON(
        `{"startX":-10,"startY":5,"endX":30,"endY":-15,"duration":2.5,"repeat":"loop"}`,
        JSONOptions.preserveObjectOrder);
    children[2] = parseJSON(`{"kind":"label","identifier":"wordmark","image":"content://@asset:hero.png",` ~
        `"placement":{"width":200,"height":80}}`, JSONOptions.preserveObjectOrder);
    write(menu.path, docJson.toPrettyString() ~ "\n");

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));

    // Selecting a button shows Text/Typography/Binding and hides the image source section.
    controller.canvasSelected(1);
    assert(!ui.visible[designerImageGroupIdentifier]);
    assert(ui.visible[designerTextField ~ ".group"]);
    assert(ui.visible[designerBindingField ~ ".group"]);
    assert(ui.visible[typographyButton]);

    // Selecting the Image control shows its source and dedicated replacement picker.
    controller.canvasSelected(3);
    assert(ui.texts[designerSelectionIdentifier] == "Image");
    assert(ui.visible[designerImageGroupIdentifier]);
    assert(ui.texts[designerImageSourceIdentifier] == "Source: hero.png");
    assert(!ui.visible[designerTextField ~ ".group"]);
    assert(!ui.visible[designerBindingField ~ ".group"]);
    assert(!ui.visible[typographyButton]);
    assert(!ui.enabled[typographyButton]);
    assert(ui.enabled[layoutButton] && ui.enabled[motionButton]);

    void pickReplacement(string file)
    {
        controller.onUiEvent(buttonEvent(designerReplaceImageIdentifier));
        auto picker = ui.created[browseDialogIdentifier].modal.fileSelector;
        assert(picker.mode == UiFileSelectorMode.file);
        assert(picker.acceptsFile("a.PNG") && picker.acceptsFile("a.jpg") && picker.acceptsFile("a.jpeg") &&
            picker.acceptsFile("a.webp") && picker.acceptsFile("a.bmp") && picker.acceptsFile("a.ppm") &&
            picker.acceptsFile("a.hdr") && picker.acceptsFile("a.ktx2") && picker.acceptsFile("a.svg") &&
            !picker.acceptsFile("a.txt"));
        closeSelector(ui, controller, file);
    }

    string before = readText(menu.path);
    pickReplacement(null);
    assert(readText(menu.path) == before);
    assert(!controller.undo());

    // Invalid artwork is refused without modifying the document or copying files.
    string broken = buildPath(root, "broken.svg");
    write(broken, "not-an-svg");
    pickReplacement(broken);
    assert(ui.texts[designerProblemIdentifier].length != 0);
    assert(readText(menu.path) == before);
    assert(!exists(buildPath(assets, "backgrounds", "broken.svg")));

    // Picking the same image leaves the file and undo history untouched.
    pickReplacement(originalPng);
    assert(readText(menu.path) == before);
    assert(!controller.undo());

    // Replace with SVG: preserves identifier, parent, position, size, motion, ordering, and background.
    pickReplacement(replacementSvg);
    string expectedSvg = "content://@asset:backgrounds/hero next.svg";
    assert(readText(buildPath(assets, "backgrounds", "hero next.svg")) == svgMarkup);
    assert(controller.openInterface().imageSource(3) == expectedSvg);
    assert(ui.texts[designerImageSourceIdentifier] == "Source: backgrounds/hero next.svg");
    assert(controller.openInterface().background() == "content://@asset:backdrop.png");
    assert(controller.openInterface().nodes[3].identifier == "hero-art");
    assert(controller.openInterface().nodes[3].parent == 2);
    assert(controller.openInterface().nodes[3].path == [1, 0]);
    assert(controller.openInterface().nodes[4].identifier == "label");

    auto reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened !is null, error);
    assert(reopened.imageSource(3) == expectedSvg);
    assert(reopened.background() == "content://@asset:backdrop.png");
    assert(reopened.nodes[3].identifier == "hero-art" && reopened.nodes[3].parent == 2);
    assert(reopened.nodes[3].path == [1, 0]);
    auto layout = reopened.controlLayout(3);
    assert(layout.width.kind == UiSizeKind.fixed && layout.width.value == 180);
    assert(layout.height.kind == UiSizeKind.fixed && layout.height.value == 120);
    auto motion = reopened.motion(3);
    assert(motion.enabled && motion.startX == -10 && motion.startY == 5 &&
        motion.endX == 30 && motion.endY == -15 && motion.duration == 2.5 &&
        motion.repeat == UiMotionRepeat.loop);
    auto boxes = layoutInterface(reopened, 3, (string text, double size, string font) => 20.0);
    assert(boxes[3].iconResource == expectedSvg && boxes[3].iconWidth == 180 && boxes[3].iconHeight == 120);
    auto savedJson = parseJSON(readText(menu.path));
    auto savedPlacement = savedJson["root"]["children"][1]["children"][0]["placement"];
    assert(savedPlacement["absolute"].boolean && savedPlacement["x"].integer == 40 &&
        savedPlacement["y"].integer == 60);

    // Undo restores the original image source; redo reapplies the replacement.
    assert(controller.undo());
    assert(controller.openInterface().imageSource(3) == "content://@asset:hero.png");
    assert(ui.texts[designerImageSourceIdentifier] == "Source: hero.png");
    assert(controller.redo());
    assert(controller.openInterface().imageSource(3) == expectedSvg);
    assert(ui.texts[designerImageSourceIdentifier] == "Source: backgrounds/hero next.svg");

    // Existing image-backed labels are also recognized and keep using their "image" member.
    controller.canvasSelected(5);
    assert(ui.texts[designerSelectionIdentifier] == "Image");
    assert(ui.visible[designerImageGroupIdentifier]);
    assert(ui.texts[designerImageSourceIdentifier] == "Source: hero.png");
    pickReplacement(replacementPng);
    auto wordmarkJson = parseJSON(readText(menu.path))["root"]["children"][2];
    assert(wordmarkJson["image"].str == "content://@asset:backgrounds/hero-v2.png");
    assert(("icon" in wordmarkJson.object) is null);
    assert(wordmarkJson["identifier"].str == "wordmark");
    assert(wordmarkJson["placement"]["width"].integer == 200 &&
        wordmarkJson["placement"]["height"].integer == 80);
    assert(controller.openInterface().background() == "content://@asset:backdrop.png");

    // Non-PNG/SVG Sulfur formats (e.g. BMP) are accepted and validated through Sulfur too.
    string bmpPath = buildPath(root, "dot.bmp");
    immutable ubyte[58] bmp = [
        'B', 'M', 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0,
        40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0,
        0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 255, 0,
    ];
    write(bmpPath, bmp);
    pickReplacement(bmpPath);
    assert(parseJSON(readText(menu.path))["root"]["children"][2]["image"].str ==
        "content://@asset:backgrounds/dot.bmp");
}

// Position images without reparenting or shifting siblings, edit motion endpoints (including offscreen),
// and keep two independent images separated across Stop, undo, save, and reopen.
unittest
{
    string root = scratchDirectory("position-motion-canvas");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "button", error) == 1);
    menu.setText(1, "Play");
    assert(menu.insert(0, "label", error, "content://@asset:fish.svg") == 2);
    assert(menu.setIdentifier(2, "fish", error), error);
    assert(menu.insert(0, "label", error, "content://@asset:star.svg") == 3);
    assert(menu.setIdentifier(3, "star", error), error);
    assert(menu.save(error), error);

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));

    auto beforeBoxes = layoutInterface(controller.openInterface(), 1, null);
    auto buttonBefore = beforeBoxes[1];

    // Layout hides X/Y for flow controls and shows them for absolute images.
    controller.canvasSelected(1);
    controller.onUiEvent(buttonEvent(layoutButton));
    assert(!ui.visible[layoutPosition]);
    controller.onUiEvent(dialogEvent(layoutDialog));

    controller.canvasSelected(2);
    assert(ui.texts[designerImagePositionIdentifier] == "Position: 0, 0 px");
    controller.onUiEvent(buttonEvent(layoutButton));
    assert(ui.visible[layoutPosition]);
    assert(ui.texts[layoutX] == "0" && ui.texts[layoutY] == "0");
    ui.texts[layoutX] = "140";
    ui.texts[layoutY] = "220";
    controller.onUiEvent(dialogEvent(layoutDialog));
    assert(!ui.modals[layoutDialog]);
    assert(ui.texts[designerImagePositionIdentifier] == "Position: 140, 220 px");

    // Dragging/moving the second image via canvasMove updates only its own X/Y, with no reparenting.
    controller.canvasSelected(3);
    controller.canvasMove(3, 640, -20);
    assert(ui.texts[designerImagePositionIdentifier] == "Position: 640, -20 px");
    auto afterMove = controller.openInterface();
    assert(afterMove.nodes[2].parent == 0 && afterMove.nodes[3].parent == 0);
    assert(afterMove.controlLayout(2).x == 140 && afterMove.controlLayout(2).y == 220);
    assert(afterMove.controlLayout(3).x == 640 && afterMove.controlLayout(3).y == -20);
    auto afterBoxes = layoutInterface(afterMove, 3, null);
    // Sibling flow button stayed exactly where it was (root padding = 24).
    assert(afterBoxes[1].x == buttonBefore.x && afterBoxes[1].y == buttonBefore.y &&
        afterBoxes[1].width == buttonBefore.width && afterBoxes[1].height == buttonBefore.height);
    assert(afterBoxes[2].x == 164 && afterBoxes[2].y == 244);
    assert(afterBoxes[3].x == 664 && afterBoxes[3].y == 4);

    // No-op move does not push an undo step; undo restores previous position.
    controller.canvasMove(3, 640, -20);
    assert(controller.undo());
    assert(controller.openInterface().controlLayout(3).x == 0 &&
        controller.openInterface().controlLayout(3).y == 0);
    assert(controller.redo());
    assert(controller.openInterface().controlLayout(3).x == 640 &&
        controller.openInterface().controlLayout(3).y == -20);

    // Motion dialog clarifies base position and live resulting Start/End coordinates.
    controller.canvasSelected(2);
    controller.onUiEvent(buttonEvent(motionButton));
    assert(ui.texts[motionBase] == "Base position: (164, 244) px.");
    assert(ui.texts[motionRange] == "Start at (164, 244) px · End at (264, 244) px");
    ui.texts[motionStartX] = "-220";
    UiEvent edited;
    edited.kind = UiEventKind.textChanged;
    edited.controlIdentifier = motionStartX;
    controller.onUiEvent(edited);
    assert(ui.texts[motionRange] == "Start at (-56, 244) px · End at (264, 244) px");
    ui.texts[motionStartY] = "10";
    ui.texts[motionEndX] = "320";
    ui.texts[motionEndY] = "-30";
    ui.texts[motionDuration] = "4";
    ui.dropdownChoice[motionRepeat] = 2;
    controller.onUiEvent(dialogEvent(motionDialog));
    assert(!ui.modals[motionDialog]);

    // Canvas endpoint helpers expose partially offscreen Start and End handles and hit-test them.
    auto fishBox = layoutInterface(controller.openInterface(), 2, null)[2];
    auto fishMotion = controller.openInterface().motion(2);
    auto endpoints = motionEndpoints(fishBox, fishMotion, 1.0);
    assert(endpoints[0].handle == MotionHandle.start && endpoints[0].x == -56 && endpoints[0].y == 254);
    assert(endpoints[1].handle == MotionHandle.end && endpoints[1].x == 484 && endpoints[1].y == 214);
    assert(hitMotionHandle(endpoints, fishBox, -40, 270) == MotionHandle.start);
    assert(hitMotionHandle(endpoints, fishBox, 500, 240) == MotionHandle.end);
    assert(hitMotionHandle(endpoints, fishBox, fishBox.x + 10, fishBox.y + 10) == MotionHandle.none);
    // Tag hit-testing stays reachable even when Start and End sit at offset (0, 0).
    auto zeroEndpoints = motionEndpoints(fishBox, UiMotion(true, 0, 0, 0, 0, 1, UiMotionRepeat.loop), 1.0);
    assert(hitMotionHandle(zeroEndpoints, fishBox, zeroEndpoints[0].tagX + 5, zeroEndpoints[0].tagY + 5) ==
        MotionHandle.start);
    assert(hitMotionHandle(zeroEndpoints, fishBox, zeroEndpoints[1].tagX + 5, zeroEndpoints[1].tagY + 5) ==
        MotionHandle.end);

    // Canvas endpoint drag commits one undo step and leaves the second image untouched.
    fishMotion.endX = 400;
    fishMotion.endY = -40;
    controller.canvasMotionChanged(2, fishMotion);
    assert(controller.openInterface().motion(2).endX == 400);
    assert(controller.openInterface().controlLayout(2).x == 140 &&
        controller.openInterface().controlLayout(2).y == 220);
    assert(controller.undo() && controller.openInterface().motion(2).endX == 320);
    assert(controller.redo() && controller.openInterface().motion(2).endX == 400);

    // Independent motion on the second image; Stop/reopen keeps both images at their own base X/Y.
    UiMotion starMotion = UiMotion(true, 0, -100, 0, 500, 3, UiMotionRepeat.loop);
    controller.canvasMotionChanged(3, starMotion);

    auto reopened = InterfaceDocument.load(menu.path, error);
    assert(reopened !is null, error);
    assert(reopened.controlLayout(2).x == 140 && reopened.controlLayout(2).y == 220);
    assert(reopened.controlLayout(3).x == 640 && reopened.controlLayout(3).y == -20);
    assert(reopened.motion(2).startX == -220 && reopened.motion(2).endX == 400);
    assert(reopened.motion(3).startY == -100 && reopened.motion(3).endY == 500);
    auto reopenedBoxes = layoutInterface(reopened, 2, null);
    assert(reopenedBoxes[2].x == 164 && reopenedBoxes[2].y == 244);
    assert(reopenedBoxes[3].x == 664 && reopenedBoxes[3].y == 4);
}

// Canvas shortcuts are bound as Input actions with logical key names and only active on the UI Designer page.
unittest
{
    import bluelava.modules.input.api : InputActionDefinition, InputBindingDefinition, InputCapability,
        InputContextDefinition, InputControlKind, InputDeviceClassification, InputFailure, InputListener,
        InputModifier, InputOwnerId, InputStatus;
    import std.typecons : BlackHole;

    final class FakeInput : BlackHole!InputCapability
    {
        InputContextDefinition[string] registeredContexts;
        InputActionDefinition[string] registeredActions;
        InputBindingDefinition[string] registeredBindings;
        bool[string] active;
        InputListener[] listeners;

        override InputStatus registerContext(const InputContextDefinition context, out InputFailure)
        {
            registeredContexts[context.identifier] = context;
            return InputStatus.success;
        }

        override InputStatus registerAction(const InputActionDefinition action, out InputFailure)
        {
            registeredActions[action.identifier] = action;
            return InputStatus.success;
        }

        override InputStatus registerBinding(const InputBindingDefinition binding, out InputFailure)
        {
            InputBindingDefinition copy;
            copy.identifier = binding.identifier;
            copy.action = binding.action;
            copy.context = binding.context;
            copy.primary = binding.primary;
            copy.requiredModifiers = binding.requiredModifiers;
            copy.forbiddenModifiers = binding.forbiddenModifiers;
            registeredBindings[copy.identifier] = copy;
            return InputStatus.success;
        }

        override InputStatus activateContext(string contextIdentifier, InputOwnerId = InputOwnerId.init)
        {
            active[contextIdentifier] = true;
            return InputStatus.success;
        }

        override InputStatus deactivateContext(string contextIdentifier, InputOwnerId = InputOwnerId.init)
        {
            active[contextIdentifier] = false;
            return InputStatus.success;
        }

        override void addListener(InputListener listener)
        {
            listeners ~= listener;
        }

        override void removeListener(InputListener listener)
        {
            import std.algorithm.mutation : remove;
            listeners = listeners.remove!(entry => entry is listener);
        }

        void dispatch(string action, InputActionPhase phase = InputActionPhase.pressed)
        {
            InputActionState state;
            state.action = action;
            state.phase = phase;
            foreach (listener; listeners)
            {
                listener.onInputAction(state);
            }
        }
    }

    string root = scratchDirectory("canvas-input-actions");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    string error;
    auto menu = InterfaceDocument.create(game, "menu", error);
    assert(menu !is null, error);
    assert(menu.insert(0, "label", error) == 1);
    assert(menu.setIdentifier(1, "first", error), error);
    assert(menu.insert(0, "label", error) == 2);
    assert(menu.setIdentifier(2, "second", error), error);
    assert(menu.save(error), error);

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto input = new FakeInput();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.attachEditKeys(input);
    scope (exit) controller.detachEditKeys();

    // Global edit context is active immediately; canvas context stays inactive until UI Designer is shown.
    assert(input.active.get("designer.edit", false));
    assert(!input.active.get("designer.canvas", false));
    assert(!input.registeredContexts["designer.canvas"].activeByDefault);
    foreach (id; ["designer.canvas.delete", "designer.canvas.duplicate",
        "designer.canvas.move-up", "designer.canvas.move-down"])
    {
        auto action = input.registeredActions[id];
        assert(action.contextIdentifier == "designer.canvas");
        assert(!action.allowDuringTextInput && action.consumeInput);
    }
    auto del = input.registeredBindings["designer.canvas.delete.key"];
    assert(del.primary.deviceClass == InputDeviceClassification.keyboard &&
        del.primary.controlKind == InputControlKind.key && del.primary.control == "key.delete" &&
        del.requiredModifiers == InputModifier.none &&
        del.forbiddenModifiers == (InputModifier.shift | InputModifier.control | InputModifier.alt));
    auto dup = input.registeredBindings["designer.canvas.duplicate.ctrl-d"];
    assert(dup.primary.control == "key.d" && dup.requiredModifiers == InputModifier.control &&
        dup.forbiddenModifiers == (InputModifier.shift | InputModifier.alt));
    auto up = input.registeredBindings["designer.canvas.move-up.alt-up"];
    assert(up.primary.control == "key.up" && up.requiredModifiers == InputModifier.alt &&
        up.forbiddenModifiers == (InputModifier.shift | InputModifier.control));
    auto down = input.registeredBindings["designer.canvas.move-down.alt-down"];
    assert(down.primary.control == "key.down" && down.requiredModifiers == InputModifier.alt &&
        down.forbiddenModifiers == (InputModifier.shift | InputModifier.control));

    // Ignored when not on the UI Designer page.
    input.dispatch("designer.canvas.delete");
    assert(controller.openInterface().nodes.length == 3);

    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    assert(input.active.get("designer.canvas", false));
    controller.canvasSelected(2);

    // Non-pressed phases and open modals are ignored.
    input.dispatch("designer.canvas.delete", InputActionPhase.held);
    input.dispatch("designer.canvas.delete", InputActionPhase.released);
    assert(controller.openInterface().nodes.length == 3);
    controller.onUiEvent(buttonEvent(layoutButton));
    input.dispatch("designer.canvas.delete");
    assert(controller.openInterface().nodes.length == 3);
    controller.onUiEvent(dialogEvent(layoutDialog));

    // Duplicate, move up, move down, and delete all dispatch through Input actions.
    input.dispatch("designer.canvas.duplicate");
    assert(controller.openInterface().nodes.length == 4);
    assert(controller.openInterface().nodes[3].identifier == "second-copy");
    input.dispatch("designer.canvas.move-up");
    assert(controller.openInterface().nodes[2].identifier == "second-copy");
    input.dispatch("designer.canvas.move-down");
    assert(controller.openInterface().nodes[3].identifier == "second-copy");
    input.dispatch("designer.canvas.delete");
    assert(controller.openInterface().nodes.length == 3);
    assert(controller.openInterface().findIdentifier("second-copy") == size_t.max);

    // Script commands with no active document leave the canvas deletion on its own stack.
    assert(input.registeredActions["designer.edit.undo"].allowDuringTextInput);
    assert(input.registeredActions["designer.edit.redo"].allowDuringTextInput);
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));
    input.dispatch("designer.edit.undo");
    assert(controller.openInterface().nodes.length == 3);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    input.dispatch("designer.edit.undo");
    assert(controller.openInterface().nodes.length == 4);
    input.dispatch("designer.edit.redo");
    assert(controller.openInterface().nodes.length == 3);

    foreach (key; ["c", "v"])
    {
        string name = key == "c" ? "designer.edit.copy" : "designer.edit.paste";
        auto binding = input.registeredBindings[name ~ ".ctrl-" ~ key];
        assert(binding.primary.control == "key." ~ key && binding.requiredModifiers == InputModifier.control);
        assert(!input.registeredActions[name].allowDuringTextInput);
    }
    controller.canvasSelected(2);
    ui.selected = ui.itemsByControl[designerTreeIdentifier][1 .. 3].dup;
    input.dispatch("designer.edit.copy");
    input.dispatch("designer.edit.paste");
    assert(controller.openInterface().nodes.length == 5);
    input.dispatch("designer.edit.paste");
    assert(controller.openInterface().nodes.length == 7);
    input.dispatch("designer.edit.undo");
    assert(controller.openInterface().nodes.length == 5);
    input.dispatch("designer.edit.redo");
    assert(InterfaceDocument.load(menu.path, error).nodes.length == 7);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    input.dispatch("designer.edit.paste");
    assert(ui.texts[statusIdentifier].canFind("compatible"));
    // Switching away deactivates the canvas context.
    controller.onUiEvent(buttonEvent(moduleProjectsIdentifier));
    assert(!input.active.get("designer.canvas", false));
    controller.detachEditKeys();
    assert(input.listeners.length == 0);
}

unittest
{
    string root = scratchDirectory("startup-interface");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    string project;
    assert(projects.createProject("Arcade", "arcade", root, project, error), error);
    assert(projects.open(project, error), error);
    string game = buildPath(project, "project", "game");
    string path = buildPath(game, "manifest.json");
    string menu = buildPath(game, "ui", "menu.json");
    write(menu, `{"identifier":"main","root":{"kind":"column"}}`);
    mkdirRecurse(buildPath(game, "ui", "panels"));
    write(buildPath(game, "ui", "panels", "pause.json"), `{"root":{"kind":"row"}}`);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    assert(ui.dropdownLabels[designerFileIdentifier] == ["ui/menu.json", "ui/panels/pause.json"]);
    assert(ui.enabled[designerStartupIdentifier] && ui.values[designerStartupIdentifier] == 0);
    assert(!ui.visible[designerClearMissingStartup]);

    void openFile(ulong id)
    {
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = designerFileIdentifier;
        event.itemId = id;
        controller.onUiEvent(event);
    }

    void showAtStartup(bool checked)
    {
        UiEvent event;
        event.kind = UiEventKind.checkboxChanged;
        event.controlIdentifier = designerStartupIdentifier;
        event.value = checked ? 1 : 0;
        controller.onUiEvent(event);
    }

    showAtStartup(true);
    auto manifest = parseJSON(readText(path));
    assert(ui.values[designerStartupIdentifier] == 1, readText(path));
    assert(manifest["optionalCapabilities"].array == [JSONValue(uiCapability)]);
    assert(manifest["startupInterfaces"].array.length == 1);
    auto startup = manifest["startupInterfaces"][0];
    assert(startup["visible"].type == JSONType.true_);
    assert(startup["interfaceIdentifier"].str == "content://@ui:main");
    openFile(2);
    assert(ui.values[designerStartupIdentifier] == 0 && parseJSON(readText(path)) == manifest);
    openFile(1);
    assert(ui.values[designerStartupIdentifier] == 1);
    openFile(2);
    showAtStartup(true);
    assert(ui.values[designerStartupIdentifier] == 1);
    assert(readStartupInterface(project, error) == "content://@ui:panels/pause", error);
    assert(parseJSON(readText(path))["startupInterfaces"].array.length == 1);
    assert(parseJSON(readText(path))["optionalCapabilities"].array == [JSONValue(uiCapability)]);
    ui = new FakeUi();
    controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    assert(controller.openInterface().path == menu && ui.values[designerStartupIdentifier] == 0);
    openFile(2);
    assert(ui.values[designerStartupIdentifier] == 1);
    showAtStartup(false);
    assert(ui.values[designerStartupIdentifier] == 0);
    assert(readStartupInterface(project, error) is null && error.length == 0);
    assert(("startupInterfaces" in parseJSON(readText(path)).object) is null);

    string original = `{"identifier":"arcade","requiredCapabilities":["bluelava.ui"],
        "startupInterfaces":[{"interfaceIdentifier":"content://@ui:hud","instanceIdentifier":"hud"},
        {"interfaceIdentifier":"content://@ui:main","visible":false,"enabled":false,"domainIdentifier":"game"}],
        "startupDomains":[{"identifier":"game"}],"settings":[{"name":"custom","value":42}]}`;
    write(path, original);
    openFile(1);
    showAtStartup(true);
    manifest = parseJSON(readText(path));
    assert(manifest["startupInterfaces"].array.length == 3);
    assert(("optionalCapabilities" in manifest.object) is null);
    assert(!writeStartupInterface(project, "content://@ui:hud", error) && error.length != 0);
    assert(parseJSON(readText(path)) == manifest);
    openFile(2);
    showAtStartup(true);
    assert(ui.values[designerStartupIdentifier] == 1);
    showAtStartup(false);
    assert(parseJSON(readText(path)) == parseJSON(original));

    write(menu, `{"id":"title","root":{"kind":"column"}}`);
    openFile(1);
    showAtStartup(true);
    assert(readStartupInterface(project, error) == "content://@ui:title", error);
    write(menu, `{"identifier":"broken"}`);
    showAtStartup(true);
    assert(ui.visible[designerClearMissingStartup]);
    assert(ui.texts[designerProblemIdentifier].canFind("Invalid interface"));
    assert(readStartupInterface(project, error) == "content://@ui:title", error);
    controller.onUiEvent(buttonEvent(designerClearMissingStartup));
    assert(!ui.visible[designerClearMissingStartup]);
    assert(parseJSON(readText(path)) == parseJSON(original));

    write(path, `{"startupInterfaces":{}}`);
    openFile(2);
    showAtStartup(true);
    assert(readText(path) == `{"startupInterfaces":{}}`);
    assert(!ui.enabled[designerStartupIdentifier]);
}

// The UI Designer page: file switcher, palette, Property Inspector write-back and New.
unittest
{
    string root = scratchDirectory("ui-designer");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "arcade");
    writeBareProject(project, "arcade", "Arcade");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    string hud = buildPath(game, "ui", "hud.json");
    write(hud, "{\n  \"identifier\": \"hud\",\n  \"root\": {\n    \"kind\": \"column\",\n" ~
        "    \"identifier\": \"root\",\n    \"children\": []\n  }\n}\n");
    write(buildPath(game, "ui", "pause.json"), `{"identifier": "pause", "root": {"kind": "row", "identifier": "bar"}}`);

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);

    assert(ui.dropdownLabels[designerFileIdentifier] == ["ui/hud.json", "ui/pause.json"]);
    assert(ui.dropdownChoice[designerFileIdentifier] == 1);
    assert(ui.texts[designerUiRootIdentifier] == "File: ui/hud.json");
    assert(controller.openInterface().nodes.length == 1);
    assert(ui.texts[designerSelectionIdentifier] == "Column (root)");

    // A palette button adds to the root and selects the new control.
    controller.onUiEvent(buttonEvent(designerToolPrefix ~ "row"));
    controller.onUiEvent(buttonEvent(designerToolPrefix ~ "label"));
    InterfaceDocument document = controller.openInterface();
    assert(document.nodes.length == 3 && document.nodes[2].parent == 1, document.nodes.to!string);
    assert(ui.texts[designerIdentifierField] == "label" && ui.texts[designerTextField] == "Label");
    assert(ui.chosenItem[designerTreeIdentifier] == 500_000 + 3);
    assert(parseJSON(readText(hud))["root"]["children"][0]["children"][0]["kind"].str == "label");

    string source = readText(hud);
    controller.onUiEvent(buttonEvent(languageExtract));
    assert(ui.texts[languageKey] == "hud.label", ui.texts[languageKey]);
    ui.texts[languageName] = "fr";
    ui.texts[languageValue] = "Étiquette";
    controller.onUiEvent(buttonEvent(languageSave));
    assert(document.previewLocale == "fr");
    assert(ui.dropdownLabels[languageSelector] == ["Source", "Pseudo (+30%)", "en", "fr"]);
    assert(ui.texts[languageStatus].canFind("Étiquette"));
    UiEvent original;
    original.kind = UiEventKind.dropdownSelectionChanged;
    original.controlIdentifier = languageSelector;
    original.itemId = 1;
    controller.onUiEvent(original);
    assert(!document.previewLocale.length && document.text(2) == "Label" && readText(hud) == source);
    assert(parseJSON(document.previewCatalog)["default"].str == "en");

    // The language manager lists every message and edits a locale that the canvas does not show.
    string catalogFile = buildPath(game, "asset", "localization.json");
    JSONValue entry(string locale) { return parseJSON(readText(catalogFile))["locales"][locale]; }
    UiEvent choose(string control, ulong item, UiEventKind kind)
    {
        UiEvent event;
        event.kind = kind;
        event.controlIdentifier = control;
        event.itemId = item;
        return event;
    }
    string[] rows()
    {
        string[] shown;
        foreach (id; ui.itemsByControl[languageMessages]) shown ~= ui.items[id].text;
        return shown;
    }
    controller.onUiEvent(buttonEvent(languageFind));
    assert(ui.modals[languageDialog] && ui.texts[languageMessageKey] == "hud.label");
    assert(ui.texts[languageMessage].canFind("Controls: hud.label"), ui.texts[languageMessage]);
    ui.texts[languageNew] = "fr_ca";
    controller.onUiEvent(buttonEvent(languageAdd));
    assert(ui.dropdownLabels[languageLocale] == ["en", "fr", "fr-CA"]);
    assert(ui.dropdownLabels[languageSelector] == ["Source", "Pseudo (+30%)", "en", "fr", "fr-CA"]);
    assert(rows() == ["hud.label    Étiquette    (Missing, shows fr)"], rows().to!string);
    assert(ui.texts[languageText].length == 0 && ui.texts[languageSummary].canFind("1 missing"));
    controller.onUiEvent(buttonEvent(languageAdd));
    ui.texts[languageNew] = "fr-CA";
    controller.onUiEvent(buttonEvent(languageAdd));
    assert(ui.texts[languageError].canFind("already"));

    // A message that only scripts use, with plural forms, next to fonts, built-in labels and direction.
    ui.texts[languageMessageKey] = "lives";
    ui.texts[languageText] = `{"one":"{count} vie","other":"{count} vies"}`;
    ui.texts[languageFontChain] = `["content://@asset:menu.ttf"]`;
    ui.texts[languageAssetMap] = `{"content://@asset:en.png":"content://@asset:fr.png"}`;
    ui.texts[languageWidgets] = `{"Cancel":"Annuler"}`;
    ui.values[languageRtl] = 1;
    controller.onUiEvent(dialogEvent(languageDialog));
    auto translated = entry("fr-CA");
    assert(translated["messages"]["lives"]["one"].str == "{count} vie" && translated["rtl"].boolean);
    assert(translated["fonts"][0].str == "content://@asset:menu.ttf" && translated["widgets"]["Cancel"].str == "Annuler");
    assert(translated["assets"]["content://@asset:en.png"].str == "content://@asset:fr.png");
    assert(ui.modals[languageDialog] && rows().length == 2);

    // Another row saves what was typed. A broken edit stays in the fields and on its row.
    ui.texts[languageText] = `{"one":`;
    controller.onUiEvent(choose(languageMessages, ui.itemsByControl[languageMessages][0],
        UiEventKind.collectionSelectionChanged));
    assert(ui.texts[languageError].length && ui.texts[languageMessageKey] == "lives");
    ui.texts[languageText] = "{wrong} vies";
    controller.onUiEvent(choose(languageMessages, ui.itemsByControl[languageMessages][0],
        UiEventKind.collectionSelectionChanged));
    assert(ui.texts[languageMessageKey] == "hud.label" && !ui.texts[languageError].length);
    assert(entry("fr-CA")["messages"]["lives"].str == "{wrong} vies");
    controller.onUiEvent(choose(languageLocale, 1, UiEventKind.dropdownSelectionChanged));
    assert(rows() == ["hud.label    Label", "lives        (Missing, shows source)"], rows().to!string);
    ui.texts[languageMessageKey] = "lives";
    ui.texts[languageText] = "{count} lives";
    controller.onUiEvent(dialogEvent(languageDialog));
    controller.onUiEvent(choose(languageLocale, 3, UiEventKind.dropdownSelectionChanged));
    assert(rows()[1].canFind("placeholder mismatch"), rows().to!string);

    // The filters, the project default and the way back to the control.
    ui.texts[languageFilter] = "ÉTIQ";
    controller.onUiEvent(choose(languageMessages, 0, UiEventKind.collectionSelectionChanged));
    UiEvent filtered;
    filtered.kind = UiEventKind.textChanged;
    filtered.controlIdentifier = languageFilter;
    controller.onUiEvent(filtered);
    assert(rows().length == 2, "the message being edited stays listed");
    controller.onUiEvent(choose(languageMessages, ui.itemsByControl[languageMessages][0],
        UiEventKind.collectionSelectionChanged));
    assert(rows().length == 1);
    controller.onUiEvent(choose(languageProjectDefault, 2, UiEventKind.dropdownSelectionChanged));
    assert(parseJSON(readText(catalogFile))["default"].str == "fr");
    controller.onUiEvent(choose(languageProjectDefault, 1, UiEventKind.dropdownSelectionChanged));
    controller.onUiEvent(buttonEvent(languageGo));
    assert(!ui.modals[languageDialog] && ui.texts[designerIdentifierField] == "label");
    assert(document.previewLocale == "fr-CA" && readText(hud) == source);
    controller.onUiEvent(buttonEvent(languageManage));
    controller.onUiEvent(buttonEvent(languageRemove));
    assert(ui.dropdownLabels[languageLocale] == ["en", "fr"] && !document.previewLocale.length);
    controller.onUiEvent(buttonEvent(languageRemove));
    assert(ui.texts[languageError].canFind("default") && ui.dropdownLabels[languageLocale].length == 2);
    ui.modals[languageDialog] = false;

    // Typing in Text previews at once; the file changes on Enter.
    ui.texts[designerTextField] = "Score";
    UiEvent typed;
    typed.kind = UiEventKind.textChanged;
    typed.controlIdentifier = designerTextField;
    controller.onUiEvent(typed);
    assert(document.text(2) == "Score" && !readText(hud).canFind("Score"));
    ui.texts[designerIdentifierField] = "score";
    ui.texts[designerBindingField] = "bluelava.game.stats:score";
    controller.onUiEvent(buttonEvent(designerBindingField));
    string saved = readText(hud);
    assert(saved.canFind(`"text": "Score"`) && saved.canFind(`"identifier": "score"`), saved);
    assert(parseJSON(saved)["bindings"][0]["componentType"].str == "bluelava.game.stats");
    assert(saved.startsWith("{\n  \"identifier\": \"hud\",\n  \"root\": {"), saved);
    assert(ui.items[500_000 + 3].text == "Label: score");

    // A refused identifier is explained and the file keeps the old one.
    ui.texts[designerIdentifierField] = "root";
    UiEvent left;
    left.kind = UiEventKind.focusLost;
    left.controlIdentifier = designerIdentifierField;
    controller.onUiEvent(left);
    assert(ui.texts[designerProblemIdentifier].canFind("already") && ui.texts[designerIdentifierField] == "score");

    // Duplicate, move and delete through the Property Inspector's buttons.
    controller.onUiEvent(buttonEvent(designerDuplicateIdentifier));
    assert(controller.openInterface().nodes.length == 4 && ui.texts[designerIdentifierField] == "score-copy");
    controller.onUiEvent(buttonEvent(designerMoveUpIdentifier));
    assert(controller.openInterface().nodes[2].identifier == "score-copy");
    controller.onUiEvent(buttonEvent(designerDeleteIdentifier));
    assert(controller.openInterface().findIdentifier("score-copy") == size_t.max);
    assert(!readText(hud).canFind("score-copy"));

    // Choosing a tree row selects it; switching files opens the other one.
    UiEvent chosen;
    chosen.kind = UiEventKind.collectionSelectionChanged;
    chosen.controlIdentifier = designerTreeIdentifier;
    chosen.itemId = 500_000 + 2;
    controller.onUiEvent(chosen);
    assert(ui.texts[designerSelectionIdentifier] == "Row");
    UiEvent switched;
    switched.kind = UiEventKind.dropdownSelectionChanged;
    switched.controlIdentifier = designerFileIdentifier;
    switched.itemId = 2;
    controller.onUiEvent(switched);
    assert(ui.texts[designerUiRootIdentifier] == "File: ui/pause.json");
    assert(controller.openInterface().nodes[0].identifier == "bar");

    // New asks for a name and opens the file it writes.
    controller.onUiEvent(buttonEvent(designerNewIdentifier));
    assert(ui.modals[designerNewDialogIdentifier]);
    ui.texts[designerNewNameIdentifier] = "pause";
    controller.onUiEvent(dialogEvent(designerNewDialogIdentifier));
    assert(ui.modals[designerNewDialogIdentifier] && ui.texts[designerNewErrorIdentifier].canFind("exists"));
    ui.texts[designerNewNameIdentifier] = "inventory";
    controller.onUiEvent(dialogEvent(designerNewDialogIdentifier));
    assert(!ui.modals[designerNewDialogIdentifier]);
    assert(exists(buildPath(game, "ui", "inventory.json")));
    assert(ui.dropdownLabels[designerFileIdentifier] == ["ui/hud.json", "ui/inventory.json", "ui/pause.json"]);
    assert(ui.texts[designerUiRootIdentifier] == "File: ui/inventory.json");

    // The page: a compact palette and inspector, and the canvas between them takes the rest.
    UiControlDescription interfaceRoot = designerInterface();
    // Allow space for nested labels such as "Button: how-to-play".
    assert(findDescription(interfaceRoot, "designer.ui.palette").placement.width.value == 264);
    auto inspector = findDescription(interfaceRoot, "designer.ui.inspector");
    assert(inspector.placement.width.value == 252);
    string[] labels;
    foreach (group; inspector.children)
    {
        if (group.kind == UiControlKind.column && group.children.length == 2 &&
            group.children[1].kind == UiControlKind.textField)
        {
            assert(group.children[0].placement.width.mode == UiSizeMode.fill);
            assert(group.children[1].placement.width.mode == UiSizeMode.fill);
            labels ~= group.children[0].text;
        }
    }
    assert(labels == ["Identifier", "Text", "Locale", "Default", "Message key", "Translation",
        "Arguments", "Fonts", "Assets", "Value", "Binding"]);
    assert(findDescription(interfaceRoot, languageSelector).kind == UiControlKind.dropdown);
    auto height = findDescription(interfaceRoot, designerNewIdentifier).placement.height;
    assert(height.mode == UiSizeMode.fixed && height.value == 34);
    auto startup = findDescription(interfaceRoot, designerStartupIdentifier);
    assert(startup.kind == UiControlKind.checkbox && startup.text == "Show at startup");
    assert(findDescription(interfaceRoot, "designer.ui.startup-row") is null);
    foreach (id; [designerFileIdentifier, designerIdentifierField, designerTextField, designerBindingField,
        typographyButton, layoutButton, buttonStyleEdit, buttonStatePreview, buttonActionField,
        buttonActionTargetField, buttonActionValueField,
        designerReplaceImageIdentifier,
        designerChooseBackgroundIdentifier,
        designerClearBackgroundIdentifier,
        designerMoveUpIdentifier,
        designerMoveDownIdentifier, designerDuplicateIdentifier, designerDeleteIdentifier, designerToolPrefix ~ "button"])
    {
        assert(findDescription(interfaceRoot, id).placement.height == height, id);
    }
    foreach (state; buttonStates)
    {
        auto sample = findDescription(interfaceRoot, buttonStylePrefix ~ state ~ ".sample");
        assert(sample.hasFocusable && !sample.focusable && sample.placement.height == height);
        foreach (field; buttonColors)
        {
            assert(findDescription(interfaceRoot, buttonStylePrefix ~ state ~ "." ~ field).placement.height == height);
        }
    }
    assert(findDescription(interfaceRoot, "designer.ui.canvas-column").placement.width.mode == UiSizeMode.fill);
    assert(findDescription(interfaceRoot, designerCanvasIdentifier).placement.height.mode == UiSizeMode.fill);
    // The canvas is drawn into a label of the interface, so dropdown lists open over it.
    const(UiControlDescription)* viewSlider = findDescription(interfaceRoot, modelerDimensionIdentifier);
    assert(viewSlider.kind == UiControlKind.slider && viewSlider.minimum == 0 && viewSlider.maximum == 100 &&
        viewSlider.tickCount == 4);
    const(UiControlDescription)* canvasImage = findDescription(interfaceRoot, designerCanvasImageIdentifier);
    assert(canvasImage.kind == UiControlKind.label && canvasImage.placement.absolute && !canvasImage.acceptsInput);
    // Sulfur labels draw only their text by default; the canvas label must draw its image.
    assert(canvasImage.hasContentLayout && canvasImage.contentLayout == UiContentLayout.imageOnly);
}

unittest
{
    import std.algorithm.searching : canFind;
    import std.file : exists, mkdirRecurse, readText, rmdirRecurse, tempDir, write;
    import std.json : JSONValue, parseJSON;
    import std.path : buildPath;

    // Function discovery across JS, Python, Java, and D ignores comments, strings, and nested helpers.
    ScriptSyntax js, py, javaLang, dLang;
    assert(languageById("javascript", js));
    assert(languageById("python", py));
    assert(languageById("java", javaLang));
    assert(languageById("d", dLang));

    auto jsFns = discoverScriptFunctions(js, `
        // function commentedOut() {}
        /* function blockComment() {} */
        const text = "function inString() {}";
        function startDive() {
            function innerHelper() {}
        }
        function on_update(dt) {}
        const resetDive = () => {};
        const withArg = (x) => x;
    `);
    assert(jsFns.length == 4);
    assert(jsFns[0] == ScriptFunctionInfo("startDive", 0, true));
    assert(jsFns[1] == ScriptFunctionInfo("on_update", 1, false));
    assert(jsFns[2] == ScriptFunctionInfo("resetDive", 0, true));
    assert(jsFns[3] == ScriptFunctionInfo("withArg", 1, false));

    auto pyFns = discoverScriptFunctions(py, "# def ignored(): pass\ndef start_dive():\n    def nested():\n        pass\ndef tick(dt):\n    pass\n");
    assert(pyFns.length == 2);
    assert(pyFns[0] == ScriptFunctionInfo("start_dive", 0, true));
    assert(pyFns[1] == ScriptFunctionInfo("tick", 1, false));

    auto javaFns = discoverScriptFunctions(javaLang, "public class Dive { public static void startDive() {} public static void tick(double dt) {} }");
    assert(javaFns.length == 2);
    assert(javaFns[0] == ScriptFunctionInfo("startDive", 0, true));
    assert(javaFns[1] == ScriptFunctionInfo("tick", 1, false));

    assert(validHandlerName("startDive"));
    assert(validHandlerName("_ready_1"));
    assert(!validHandlerName(""));
    assert(!validHandlerName("1bad"));
    assert(!validHandlerName("bad-name"));
    assert(!validHandlerName("bad name"));

    // End-to-end fresh project workflow without editing manifest.json by hand.
    string root = buildPath(tempDir(), "bluelava-handler-test-57");
    if (exists(root))
    {
        rmdirRecurse(root);
    }
    mkdirRecurse(root);
    scope (exit)
    {
        if (exists(root))
        {
            rmdirRecurse(root);
        }
    }

    string error;
    string project = buildPath(root, "dive");
    writeBareProject(project, "dive", "Dive Test");
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    // Add an unrelated custom field to manifest.json to verify preservation.
    string manifestPath = buildPath(project, "project", "game", "manifest.json");
    auto manifestJson = parseJSON(readText(manifestPath));
    manifestJson["description"] = JSONValue("Keep me intact");
    manifestJson["author"] = JSONValue("Author Name");
    write(manifestPath, manifestJson.toPrettyString() ~ "\n");

    // Add a Start Dive button UI screen.
    string uiDir = buildPath(project, "project", "game", "ui");
    mkdirRecurse(uiDir);
    string menuPath = buildPath(uiDir, "menu.json");
    write(menuPath, `{"identifier":"menu","root":{"kind":"column","identifier":"root","children":[` ~
        `{"kind":"button","identifier":"start_dive","text":"Start Dive"}]}}`);

    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);

    // Create a JavaScript script with a zero-arg handler and a parameterized function via #42 dialog.
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));
    controller.onUiEvent(buttonEvent(scriptNewIdentifier));
    ui.dropdownChoice[scriptNewLanguageIdentifier] = 1; // JavaScript
    ui.texts[scriptNewNameIdentifier] = "dive";
    ui.texts[scriptNewLocationIdentifier] = defaultScriptFolder;
    controller.onUiEvent(dialogEvent(scriptNewDialogIdentifier));
    assert(readScriptPolicy(project).javascript.enabled && !readScriptPolicy(project).python.enabled);
    assert(ui.enabled[scriptHandlerNameIdentifier]);
    assert(ui.enabled[scriptHandlerRegisterIdentifier]);
    assert(!ui.enabled[scriptHandlerUnregisterIdentifier]);
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("JavaScript and UI access are enabled"),
        ui.texts[scriptHandlerStatusIdentifier]);

    // Type a compatible handler and a parameterized function (without clicking Save first — Register saves).
    ui.texts[scriptEditorIdentifier] = "function startDive() {\n}\nfunction on_update(dt) {\n}\n";
    UiEvent textEv;
    textEv.kind = UiEventKind.textChanged;
    textEv.controlIdentifier = scriptEditorIdentifier;
    controller.onUiEvent(textEv);

    // Reject invalid name, missing function, and parameterized function.
    ui.texts[scriptHandlerNameIdentifier] = "1bad";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("valid function name"));

    ui.texts[scriptHandlerNameIdentifier] = "nonexistent";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("was not found"));

    ui.texts[scriptHandlerNameIdentifier] = "on_update";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("zero arguments"));

    // Register compatible zero-argument handler startDive.
    ui.texts[scriptHandlerNameIdentifier] = "startDive";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(ui.enabled[scriptHandlerUnregisterIdentifier]);
    assert(ui.dropdownLabels[scriptHandlerListIdentifier] == ["startDive"]);

    // Reject duplicate registration.
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("already registered"));

    // Verify descriptor and manifest were created/updated while preserving other manifest fields.
    string descriptorPath = buildPath(project, "project", "game", "script", "dive.json");
    assert(exists(descriptorPath));
    auto descriptor = parseJSON(readText(descriptorPath));
    assert(descriptor["identifier"].str == "dive");
    assert(descriptor["resource"].str == "game://@script:dive.js");
    assert(descriptor["language"].str == "javascript");
    assert(descriptor["handlers"].array.length == 1 && descriptor["handlers"][0].str == "startDive");
    auto updatedManifest = parseJSON(readText(manifestPath));
    assert(updatedManifest["description"].str == "Keep me intact");
    assert(updatedManifest["author"].str == "Author Name");
    assert(updatedManifest["scripts"].array.length == 1 && updatedManifest["scripts"][0].str == "@script:dive");

    // Permission feedback updates immediately when Execution trust toggles change.
    UiEvent toggle;
    toggle.kind = UiEventKind.checkboxChanged;
    toggle.controlIdentifier = scriptGameControl(scriptRuntimeJavaScript, "ui");
    toggle.value = 0;
    controller.onUiEvent(toggle);
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("UI access is turned off"));
    toggle.controlIdentifier = scriptGameControl(scriptRuntimeJavaScript);
    toggle.value = 0;
    controller.onUiEvent(toggle);
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("disabled in Execution trust"));
    toggle.value = 1;
    controller.onUiEvent(toggle);
    toggle.controlIdentifier = scriptGameControl(scriptRuntimeJavaScript, "ui");
    toggle.value = 1;
    controller.onUiEvent(toggle);
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("JavaScript and UI access are enabled"));

    // D scripts give clear compile-to-WASM feedback instead of silently registering.
    controller.onUiEvent(buttonEvent(scriptNewIdentifier));
    ui.texts[scriptNewNameIdentifier] = "native_dive";
    ui.texts[scriptNewLocationIdentifier] = defaultScriptFolder;
    ui.dropdownChoice[scriptNewLanguageIdentifier] = 4; // D
    controller.onUiEvent(dialogEvent(scriptNewDialogIdentifier));
    assert(!ui.enabled[scriptHandlerRegisterIdentifier]);
    assert(ui.texts[scriptHandlerStatusIdentifier].canFind("WebAssembly"));

    // Reopen the project and verify Click action lists Call dive.startDive and saves it on Start Dive.
    auto reopenedProjects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(reopenedProjects.open(project, error), error);
    auto reopenedUi = new FakeUi();
    auto reopened = new DesignerController(reopenedUi, new FakeRunner(), "/bin/bluelavacli", reopenedProjects);
    reopened.startup(null);
    reopened.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    reopened.canvasSelected(1);
    assert(reopenedUi.dropdownLabels[buttonActionField].canFind("Call dive.startDive"));
    size_t diveChoice = 0;
    foreach (idx, label; reopenedUi.dropdownLabels[buttonActionField])
    {
        if (label == "Call dive.startDive")
        {
            diveChoice = idx + 1;
            break;
        }
    }
    assert(diveChoice != 0);
    UiEvent actionPick;
    actionPick.kind = UiEventKind.dropdownSelectionChanged;
    actionPick.controlIdentifier = buttonActionField;
    actionPick.itemId = diveChoice;
    reopened.onUiEvent(actionPick);
    auto savedMenu = InterfaceDocument.load(menuPath, error);
    assert(savedMenu.buttonAction(1) == ButtonAction("handler", "dive", "startDive"));

    // Renaming the function flags it as missing in both Script Editor and Click action.
    reopened.onUiEvent(buttonEvent(moduleScriptIdentifier));
    reopened.onUiEvent(buttonEvent(flowScriptsIdentifier));
    ulong diveScriptId = 0;
    foreach (id, item; reopenedUi.items)
    {
        if (item.text.canFind("dive.js"))
        {
            diveScriptId = id;
            break;
        }
    }
    assert(diveScriptId != 0);
    UiEvent openDive;
    openDive.kind = UiEventKind.collectionActivated;
    openDive.controlIdentifier = scriptListIdentifier;
    openDive.itemId = diveScriptId;
    reopened.onUiEvent(openDive);
    reopenedUi.texts[scriptEditorIdentifier] = "function beginDive() {\n}\n";
    reopened.onUiEvent(buttonEvent(scriptSaveIdentifier));
    assert(reopenedUi.dropdownLabels[scriptHandlerListIdentifier] == ["startDive (missing or renamed)"]);
    assert(reopenedUi.texts[scriptHandlerStatusIdentifier].canFind("missing or renamed"));

    reopened.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    reopened.canvasSelected(1);
    assert(reopenedUi.dropdownLabels[buttonActionField].canFind("Missing: Call dive.startDive"));
    assert(reopenedUi.texts[designerProblemIdentifier].canFind("missing or renamed"));

    // Unregistering removes the handler while preserving other manifest fields.
    reopened.onUiEvent(buttonEvent(moduleScriptIdentifier));
    reopened.onUiEvent(buttonEvent(flowScriptsIdentifier));
    reopenedUi.texts[scriptHandlerNameIdentifier] = "startDive";
    reopened.onUiEvent(buttonEvent(scriptHandlerUnregisterIdentifier));
    assert(!reopenedUi.enabled[scriptHandlerUnregisterIdentifier]);
    auto afterUnregDescriptor = parseJSON(readText(descriptorPath));
    assert(("handlers" in afterUnregDescriptor) is null);
    auto afterUnregManifest = parseJSON(readText(manifestPath));
    assert(afterUnregManifest["description"].str == "Keep me intact");
    assert(afterUnregManifest["author"].str == "Author Name");
    assert(afterUnregManifest["scripts"].array.length == 1);
}

// Screen ambient sound editing validates intervals, saves cleanly, clears when empty, and preserves extra entries.
unittest
{
    import bluelava.modules.ui.api : UiAmbientSound;

    string root = scratchDirectory("ambient-sound-doc");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"column","identifier":"root"}}`);
    string error;
    auto doc = InterfaceDocument.load(path, error);
    assert(doc !is null, error);
    assert(doc.ambientSound().resource.length == 0);

    // Rejects invalid resource and inverted interval.
    assert(!doc.setAmbientSound(UiAmbientSound("whale.wav", 5, 10), error));
    assert(!doc.setAmbientSound(UiAmbientSound("content://@audio:whale.wav", 10, 5), error));
    assert(!doc.setAmbientSound(UiAmbientSound("content://@audio:whale.wav", 0, 0), error));

    // Saves valid ambient sound and reloads accurately.
    assert(doc.setAmbientSound(UiAmbientSound("content://@audio:whale-call.wav", 4, 12), error), error);
    assert(doc.save(error), error);
    doc = InterfaceDocument.load(path, error);
    auto saved = doc.ambientSound();
    assert(saved.resource == "content://@audio:whale-call.wav");
    assert(saved.minIntervalSeconds == 4 && saved.maxIntervalSeconds == 12);

    // Preserves extra entries when updating or clearing the primary ambient sound.
    write(path, `{"identifier":"menu","ambientSounds":[` ~
        `{"resource":"content://@audio:whale-call.wav","minIntervalSeconds":5,"maxIntervalSeconds":15},` ~
        `{"resource":"content://@audio:waves.wav","minIntervalSeconds":2,"maxIntervalSeconds":6}],` ~
        `"root":{"kind":"column","identifier":"root"}}`);
    doc = InterfaceDocument.load(path, error);
    assert(doc.setAmbientSound(UiAmbientSound.init, error), error);
    assert(doc.ambientSound().resource == "content://@audio:waves.wav");
    assert(doc.setAmbientSound(UiAmbientSound.init, error), error);
    assert(doc.save(error), error);
    auto json = parseJSON(readText(path));
    assert(("ambientSounds" in json) is null);
}

// Common UI Flow actions expose session/option controls, built-in option targets, and manifest prerequisite guidance.
unittest
{
    import std.algorithm.searching : canFind;

    string root = scratchDirectory("common-ui-flow");
    scope (exit) rmdirRecurse(root);
    string sourceRoot = buildPath(root, "game");
    mkdirRecurse(buildPath(sourceRoot, "ui"));

    auto actions = projectButtonActions(sourceRoot, "ui/menu.json", ["ui/menu.json"]);
    foreach (expected; [
        "newGame", "continueGame", "returnToMainMenu",
        "pauseGame", "resumeGame", "togglePause",
        "applySettings", "discardSettings", "resetSettings", "quit",
    ])
    {
        assert(actions.canFind!(a => a.kind == expected), expected);
    }

    auto stateTargets = projectStateTargets(sourceRoot);
    foreach (expected; [
        "setting:audio.masterVolume", "setting:audio.masterMuted",
        "setting:window.fullscreen", "setting:graphics.vsync",
        "setting:ui.theme", "setting:accessibility.subtitles",
    ])
    {
        assert(stateTargets.canFind(expected), expected);
    }

    // Missing manifest guides author.
    assert(sessionActionPrerequisite(sourceRoot, "newGame").canFind("manifest.json"));

    // Menu-only domains warn for newGame but satisfy returnToMainMenu.
    string manifestPath = buildPath(sourceRoot, "manifest.json");
    write(manifestPath, `{
        "domains": [{ "identifier": "menu" }],
        "session": { "menuDomains": ["menu"] }
    }`);
    assert(sessionActionPrerequisite(sourceRoot, "newGame").canFind("gameplay domain"));
    assert(sessionActionPrerequisite(sourceRoot, "returnToMainMenu").length == 0);

    // Both menu and gameplay domains configured satisfy all session actions.
    write(manifestPath, `{
        "domains": [{ "identifier": "menu" }, { "identifier": "world" }],
        "session": { "menuDomains": ["menu"], "gameplayDomains": ["world"] }
    }`);
    assert(sessionActionPrerequisite(sourceRoot, "newGame").length == 0);
    assert(sessionActionPrerequisite(sourceRoot, "pauseGame").length == 0);
    assert(sessionActionPrerequisite(sourceRoot, "returnToMainMenu").length == 0);

    // Unknown domain reference in session.gameplayDomains is flagged specifically.
    write(manifestPath, `{
        "domains": [{ "identifier": "menu" }],
        "session": { "menuDomains": ["menu"], "gameplayDomains": ["missing"] }
    }`);
    assert(sessionActionPrerequisite(sourceRoot, "newGame").canFind("missing"));

    // Parameterless actions save without stray target fields; resetSettings keeps its category target.
    string uiPath = buildPath(sourceRoot, "ui", "menu.json");
    write(uiPath, `{"identifier":"menu","root":{"kind":"button","identifier":"start"}}`);
    string error;
    auto doc = InterfaceDocument.load(uiPath, error);
    assert(doc !is null, error);
    assert(doc.setButtonAction(0, ButtonAction("newGame", "ignored"), error), error);
    assert(doc.save(error), error);
    auto saved = parseJSON(readText(uiPath));
    assert(saved["actions"][0]["kind"].str == "newGame");
    assert(("target" in saved["actions"][0]) is null);
    assert(doc.setButtonAction(0, ButtonAction("resetSettings", "audio"), error), error);
    assert(doc.save(error), error);
    saved = parseJSON(readText(uiPath));
    assert(saved["actions"][0]["kind"].str == "resetSettings");
    assert(saved["actions"][0]["target"].str == "audio");
}

// Creating domains, prefabs, 2D starting points, and imported model entities works even from a
// manifest-only project, preserving unrelated manifest fields and unlocking Load scene / New game.
unittest
{
    import std.algorithm.searching : canFind;

    string root = scratchDirectory("first-domain-prefab");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "ocean");
    writeBareProject(project, "ocean", "Ocean");
    string game = buildPath(project, "project", "game");
    string manifestPath = buildPath(game, "manifest.json");
    write(manifestPath, `{
  "identifier": "ocean",
  "title": "Ocean",
  "description": "Preserve this description",
  "author": "Test Author",
  "version": "1.0.0",
  "packageKind": "game",
  "license": "MIT",
  "supportedEnvironments": ["client"]
}
`);
    string error;
    assert(projectSceneDomains(game).length == 0);
    assert(sessionActionPrerequisite(game, "newGame").canFind("gameplay domain"));

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));

    void chooseKind(ulong kind)
    {
        UiEvent choice;
        choice.kind = UiEventKind.collectionSelectionChanged;
        choice.controlIdentifier = modelerAddKindsIdentifier;
        choice.itemId = 900_000 + kind;
        controller.onUiEvent(choice);
    }

    // Add dialog opens even when only the manifest exists, defaulting to Gameplay Domain.
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    assert(ui.modals[modelerAddDialogIdentifier]);
    assert(ui.texts[modelerAddNameIdentifier] == "World");
    ui.texts[modelerAddNameIdentifier] = "Deep Dive";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(!ui.modals[modelerAddDialogIdentifier], ui.texts[modelerAddErrorIdentifier]);

    // Manifest preserves unrelated fields and registers the new domain for Load scene & New game.
    auto manifest = parseJSON(readText(manifestPath));
    assert(manifest["description"].str == "Preserve this description");
    assert(manifest["author"].str == "Test Author");
    assert(manifest["startupDomains"][0]["identifier"].str == "deep-dive");
    assert(manifest["startupDomains"][0]["name"].str == "Deep Dive");
    assert(manifest["session"]["gameplayDomains"][0].str == "deep-dive");
    assert(projectSceneDomains(game) == ["deep-dive"]);
    assert(sessionActionPrerequisite(game, "newGame").length == 0);

    // Duplicate domain names are rejected cleanly.
    assert(!appendStartupDomain(manifestPath, "deep-dive", "Deep Dive", true, error));

    // Adding a Menu Domain satisfies returnToMainMenu.
    controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    chooseKind(modelerAddMenuDomain);
    ui.texts[modelerAddNameIdentifier] = "Title Menu";
    controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(!ui.modals[modelerAddDialogIdentifier], ui.texts[modelerAddErrorIdentifier]);
    assert(sessionActionPrerequisite(game, "returnToMainMenu").length == 0);

    // Adding a 2D Scene directly on a manifest-only project creates the first domain, prefab,
    // X3D 2D scene, startupInstance, and enables bluelava.scene.presentation automatically.
    string bareProject = buildPath(root, "bare2d");
    writeBareProject(bareProject, "bare2d", "Bare 2D");
    string bareGame = buildPath(bareProject, "project", "game");
    assert(projects.open(bareProject, error), error);
    auto bareUi = new FakeUi();
    auto bareController = new DesignerController(bareUi, new FakeRunner(), "/bin/bluelavacli", projects);
    bareController.startup(null);
    bareController.onUiEvent(buttonEvent(moduleModelerIdentifier));
    bareController.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    UiEvent pick2D;
    pick2D.kind = UiEventKind.collectionSelectionChanged;
    pick2D.controlIdentifier = modelerAddKindsIdentifier;
    pick2D.itemId = 900_000 + modelerAddWorld2D;
    bareController.onUiEvent(pick2D);
    bareController.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(!bareUi.modals[modelerAddDialogIdentifier], bareUi.texts[modelerAddErrorIdentifier]);
    auto bareManifest = parseJSON(readText(buildPath(bareGame, "manifest.json")));
    assert(bareManifest["startupDomains"][0]["identifier"].str == "world");
    assert(bareManifest["startupInstances"][0]["domainIdentifier"].str == "world");
    assert(bareManifest["startupInstances"][0]["prefabIdentifier"].str == "world");
    assert(bareManifest["optionalCapabilities"].array.canFind(JSONValue("bluelava.scene.presentation")));
    assert(exists(buildPath(bareGame, "scene", "designer", "world-2d.x3d")));
    auto prefab = parseJSON(readText(buildPath(bareGame, "prefab", "world.json")));
    assert(prefab["entities"][0]["components"][0]["typeIdentifier"].str == "bluelava.scene.instance");
    assert(prefab["entities"][0]["components"][1]["typeIdentifier"].str == "bluelava.scene.view");

    // Importing a model file from a manifest-only project creates the domain/prefab and imports it as an entity.
    string modelProject = buildPath(root, "baremodel");
    writeBareProject(modelProject, "baremodel", "Bare Model");
    string modelGame = buildPath(modelProject, "project", "game");
    string modelFile = buildPath(root, "sub.obj");
    write(modelFile, "invalid");
    assert(projects.open(modelProject, error), error);
    auto modelUi = new FakeUi();
    auto modelController = new DesignerController(modelUi, new FakeRunner(), "/bin/bluelavacli", projects);
    modelController.startup(null);
    modelController.onUiEvent(buttonEvent(moduleModelerIdentifier));
    modelController.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
    UiEvent pickModel;
    pickModel.kind = UiEventKind.collectionSelectionChanged;
    pickModel.controlIdentifier = modelerAddKindsIdentifier;
    pickModel.itemId = 900_000 + modelerAddAssetFile;
    modelController.onUiEvent(pickModel);
    modelUi.texts[modelerAddNameIdentifier] = "Submarine";
    modelUi.texts[modelerAddFileIdentifier] = modelFile;
    modelController.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
    assert(modelUi.modals[modelImportDialog]);
    assert(!exists(buildPath(modelGame, "scene", "models", "sub.obj")));
    write(modelFile, "o Hull\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n");
    modelController.onUiEvent(buttonEvent(modelImportDialog ~ ".reload"));
    modelController.onUiEvent(buttonEvent(modelImportDialog ~ ".apply"));
    assert(!modelUi.modals[modelerAddDialogIdentifier], modelUi.texts[modelImportDialog ~ ".status"]);
    assert(exists(buildPath(modelGame, "scene", "models", "sub.obj")));
    auto modelPrefab = parseJSON(readText(buildPath(modelGame, "prefab", "world.json")));
    assert(modelPrefab["entities"][0]["name"].str == "Submarine");
    assert(modelPrefab["entities"][0]["components"][0]["typeIdentifier"].str == "bluelava.scene.mount");
    assert(projectSceneDomains(modelGame) == ["world"]);
}

// Canvas transforms align selection outlines, overlays, hit testing, and dragging with rendered UI
// across window sizes, display densities, and non-zero Sulfur presentation offsets (issue #81).
unittest
{
    import std.math : abs;

    static void checkClose(double actual, double expected, double tolerance = 1e-6)
    {
        assert(abs(actual - expected) <= tolerance,
            "expected " ~ expected.to!string ~ ", got " ~ actual.to!string);
    }

    // Reported case: 1480x900 Designer window (~992x800 canvas) with a 1280x720 interface.
    auto t1480 = computeCanvasTransform(992, 800, 1280, 720, 24, 20);
    checkClose(t1480.frameX, 24);
    checkClose(t1480.frameY, 144);
    checkClose(t1480.frameWidth, 944);
    checkClose(t1480.frameHeight, 531);
    assert(t1480.targetWidth == 944 && t1480.targetHeight == 531);

    // Positioned image ("fish") and button map consistently in both directions and into uiImage.
    double[4] fish = [200, 100, 160, 80];
    double[4] button = [500, 300, 200, 60];
    foreach (rect; [fish, button])
    {
        auto topLeft = t1480.toScreen(rect[0], rect[1]);
        auto bottomRight = t1480.toScreen(rect[0] + rect[2], rect[1] + rect[3]);
        auto backTL = t1480.toReference(topLeft[0], topLeft[1]);
        auto backBR = t1480.toReference(bottomRight[0], bottomRight[1]);
        checkClose(backTL[0], rect[0]);
        checkClose(backTL[1], rect[1]);
        checkClose(backBR[0], rect[0] + rect[2]);
        checkClose(backBR[1], rect[1] + rect[3]);
        auto uiTL = t1480.toUiTarget(topLeft[0], topLeft[1]);
        checkClose(uiTL[0], rect[0] * t1480.scaleX);
        checkClose(uiTL[1], rect[1] * t1480.scaleY);
        // Dragging by 74x37 screen px shifts reference coords by 74/scaleX x 37/scaleY.
        auto moved = t1480.toReference(topLeft[0] + 74, topLeft[1] + 37);
        checkClose(moved[0] - backTL[0], 74 / t1480.scaleX);
        checkClose(moved[1] - backTL[1], 37 / t1480.scaleY);
    }

    // Multiple window sizes and HiDPI densities match Sulfur's presentation metrics (including
    // sub-pixel rounding offsets when frameWidth/frameHeight are not whole pixels).
    struct Case
    {
        double paneW, paneH, density, presScale, presOffsetX, presOffsetY;
    }
    immutable Case[] cases = [
        Case(792, 620, 1.0, 0.58125, 0.0, 0.25),   // 1280x720 window
        Case(992, 800, 1.0, 0.7375, 0.0, 0.0),     // 1480x900 window at 1x
        Case(992, 800, 1.5, 1.10625, 0.0, 0.25),   // 1480x900 window at 1.5x
        Case(992, 800, 2.0, 1.475, 0.0, 0.0),      // 1480x900 window at 2x
        Case(1432, 980, 1.0, 1.08125, 0.0, 0.25),  // 1920x1080 window
        Case(1200, 400, 1.0, 0.48889, 0.111, 0.0), // wide canvas
        Case(680, 680, 1.0, 0.49375, 0.0, 0.25),   // square canvas
    ];
    foreach (c; cases)
    {
        auto t = computeCanvasTransform(c.paneW, c.paneH, 1280, 720, 24, 20, c.density, c.density,
            true, c.presScale, c.presScale, c.presOffsetX, c.presOffsetY);
        auto screen = t.toScreen(fish[0], fish[1]);
        auto uiPoint = t.toUiTarget(screen[0], screen[1]);
        // Exact match with Sulfur's rendered pixel inside the frame-sized target.
        checkClose(uiPoint[0], c.presOffsetX + fish[0] * c.presScale, 1e-4);
        checkClose(uiPoint[1], c.presOffsetY + fish[1] * c.presScale, 1e-4);
        auto back = t.toReference(screen[0], screen[1]);
        checkClose(back[0], fish[0], 1e-4);
        checkClose(back[1], fish[1], 1e-4);
    }

    // Transform is independent of any authored background skin (#67): only frame & presentation apply.
    auto withOffset = computeCanvasTransform(688, 548, 1280, 720, 24, 20, 1.0, 1.0,
        true, 0.5, 0.5, 0.0, 60.0);
    auto playerLike = computeCanvasTransform(640, 480, 1280, 720, 0, 0, 1.0, 1.0,
        true, 0.5, 0.5, 0.0, 60.0);
    auto designerPt = withOffset.toScreen(280, 140);
    auto playerPt = playerLike.toScreen(280, 140);
    checkClose(designerPt[0] - withOffset.frameX, playerPt[0] - playerLike.frameX);
    checkClose(designerPt[1] - withOffset.frameY, playerPt[1] - playerLike.frameY);
}

// New interface dialog focuses the name input, previews the exact destination, preserves typed
// names, and supports safe rename and delete with reference updates/flagging (issue #82).
unittest
{
    string root = scratchDirectory("interface-lifecycle");
    scope (exit) rmdirRecurse(root);

    string project = buildPath(root, "reef");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    write(buildPath(project, "project.json"), `{"identifier":"reef","title":"Reef"}`);
    write(buildPath(game, "manifest.json"), `{
  "identifier": "reef",
  "startupInterfaces": [
    {
      "instanceIdentifier": "bluelava.designer.startup",
      "interfaceIdentifier": "content://@ui:w-dive",
      "visible": true
    },
    {
      "instanceIdentifier": "overlay-copy",
      "interfaceIdentifier": "content://@ui:w-dive",
      "visible": false
    }
  ],
  "optionalCapabilities": ["bluelava.ui"]
}
`);
    write(buildPath(game, "ui", "w-dive.json"), `{
  "identifier": "w-dive",
  "root": {
    "kind": "column",
    "identifier": "root",
    "children": []
  }
}
`);
    write(buildPath(game, "ui", "menu.json"), `{
  "identifier": "menu",
  "actions": [
    {"controlIdentifier": "play", "kind": "showScreen", "screen": "content://@ui:w-dive"},
    {"controlIdentifier": "help", "kind": "pushOverlay", "screen": "content://@ui:w-dive"}
  ],
  "root": {
    "kind": "column",
    "identifier": "root",
    "children": [
      {"kind": "button", "identifier": "play", "text": "Play"},
      {"kind": "button", "identifier": "help", "text": "Help"}
    ]
  }
}
`);

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));

    // New interface dialog focuses the name field, previews destination live, and preserves "new-dive".
    controller.onUiEvent(buttonEvent(designerNewIdentifier));
    assert(ui.modals[designerNewDialogIdentifier]);
    assert(ui.focused == designerNewNameIdentifier);
    assert(ui.texts[designerNewPreviewIdentifier] == "Destination: ui/<name>.json");

    ui.texts[designerNewNameIdentifier] = "new-dive";
    UiEvent typed;
    typed.kind = UiEventKind.textChanged;
    typed.controlIdentifier = designerNewNameIdentifier;
    typed.text = "new-dive";
    controller.onUiEvent(typed);
    assert(ui.texts[designerNewPreviewIdentifier] ==
        "Destination: ui/new-dive.json (content://@ui:new-dive)");

    // Rejects invalid path and existing file collision in preview and on confirm.
    ui.texts[designerNewNameIdentifier] = "w-dive";
    controller.onUiEvent(typed);
    assert(ui.texts[designerNewPreviewIdentifier].canFind("already exists"));
    controller.onUiEvent(dialogEvent(designerNewDialogIdentifier));
    assert(ui.modals[designerNewDialogIdentifier] &&
        ui.texts[designerNewErrorIdentifier].canFind("already exists"));

    ui.texts[designerNewNameIdentifier] = "sub/bad";
    controller.onUiEvent(typed);
    assert(ui.texts[designerNewPreviewIdentifier].canFind("without folders"));

    ui.texts[designerNewNameIdentifier] = "new-dive";
    controller.onUiEvent(dialogEvent(designerNewDialogIdentifier));
    assert(!ui.modals[designerNewDialogIdentifier]);
    assert(exists(buildPath(game, "ui", "new-dive.json")));
    assert(InterfaceDocument.load(buildPath(game, "ui", "new-dive.json"), error).identifier() == "new-dive");

    // Rename w-dive -> dive-scene: refuses collision with new-dive first.
    UiEvent selectWDive;
    selectWDive.kind = UiEventKind.dropdownSelectionChanged;
    selectWDive.controlIdentifier = designerFileIdentifier;
    selectWDive.itemId = 3; // sorted: menu.json, new-dive.json, w-dive.json
    controller.onUiEvent(selectWDive);
    assert(ui.texts[designerUiRootIdentifier] == "File: ui/w-dive.json");

    controller.onUiEvent(buttonEvent(designerRenameIdentifier));
    assert(ui.modals[designerRenameDialogIdentifier]);
    assert(ui.focused == designerRenameNameIdentifier);
    assert(ui.texts[designerRenameNameIdentifier] == "w-dive");
    assert(ui.texts[designerRenamePreviewIdentifier].canFind("Will update 4 references"));

    ui.texts[designerRenameNameIdentifier] = "new-dive";
    controller.onUiEvent(dialogEvent(designerRenameDialogIdentifier));
    assert(ui.modals[designerRenameDialogIdentifier] &&
        ui.texts[designerRenameErrorIdentifier].canFind("already exists"));
    assert(exists(buildPath(game, "ui", "w-dive.json")));

    // Rename succeeds and updates filename, identifier, manifest startupInterfaces, and nav actions.
    ui.texts[designerRenameNameIdentifier] = "dive-scene";
    UiEvent renameTyped;
    renameTyped.kind = UiEventKind.textChanged;
    renameTyped.controlIdentifier = designerRenameNameIdentifier;
    controller.onUiEvent(renameTyped);
    assert(ui.texts[designerRenamePreviewIdentifier].canFind("ui/dive-scene.json"));
    controller.onUiEvent(dialogEvent(designerRenameDialogIdentifier));
    assert(!ui.modals[designerRenameDialogIdentifier]);
    assert(!exists(buildPath(game, "ui", "w-dive.json")));
    assert(exists(buildPath(game, "ui", "dive-scene.json")));
    assert(InterfaceDocument.load(buildPath(game, "ui", "dive-scene.json"), error).identifier() == "dive-scene");

    // Verify all startup and navigation references survived on disk.
    auto manifest = parseJSON(readText(buildPath(game, "manifest.json")));
    assert(manifest["startupInterfaces"][0]["interfaceIdentifier"].str == "content://@ui:dive-scene");
    assert(manifest["startupInterfaces"][1]["interfaceIdentifier"].str == "content://@ui:dive-scene");
    assert(manifest["startupInterfaces"][1]["visible"].boolean == false);
    auto menuJson = parseJSON(readText(buildPath(game, "ui", "menu.json")));
    assert(menuJson["actions"][0]["screen"].str == "content://@ui:dive-scene");
    assert(menuJson["actions"][1]["screen"].str == "content://@ui:dive-scene");
    assert(readStartupInterface(project, error) == "content://@ui:dive-scene");

    // Delete asks for confirmation, flags affected startup and navigation references, and clears view.
    controller.onUiEvent(buttonEvent(designerDeleteInterfaceIdentifier));
    assert(ui.modals[designerDeleteDialogIdentifier]);
    assert(ui.texts[designerDeleteMessageIdentifier].canFind("manifest.json startupInterfaces"));
    assert(ui.texts[designerDeleteMessageIdentifier].canFind("ui/menu.json"));

    controller.onUiEvent(dialogEvent(designerDeleteDialogIdentifier));
    assert(!ui.modals[designerDeleteDialogIdentifier]);
    assert(!exists(buildPath(game, "ui", "dive-scene.json")));
    assert(ui.visible[designerClearMissingStartup]);
    assert(ui.texts[designerProblemIdentifier].canFind("content://@ui:dive-scene"));
    assert(ui.texts[designerProblemIdentifier].canFind("ui/menu.json"));
    assert(projectInterfaceFiles(game) == ["ui/menu.json", "ui/new-dive.json"]);
}

// Designer accounts for the script build script across compiled languages (including Java
// bytecode and WebAssembly): creation, discovery, guidance, and dev-trust compile toggles.
unittest
{
    UiControlDescription rootUi = designerInterface();
    assert(findDescription(rootUi, scriptGameControl(scriptRuntimeJava, "compile")) !is null);
    assert(findDescription(rootUi, scriptBuildCreateIdentifier) !is null);

    ScriptSyntax javaLang;
    ScriptSyntax pyLang;
    assert(languageById("java", javaLang) && javaLang.compilesToBytecode && usesScriptBuildScript(javaLang));
    assert(languageById("python", pyLang) && !usesScriptBuildScript(pyLang));
    assert(scriptLanguageSummary(javaLang, scriptBuildScript).canFind(scriptBuildScript));
    assert(!scriptLanguageSummary(pyLang, scriptBuildScript).canFind(scriptBuildScript));

    string root = scratchDirectory("script-build-accounting");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "reef");
    writeBareProject(project, "reef", "Reef");
    mkdirRecurse(buildPath(project, "project", "game", "script"));
    string diveJava = buildPath(project, "project", "game", "script", "Dive.java");
    write(diveJava, "public class Dive { public static void on_init() {} }\n");

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));

    // Create build script is enabled when the project has no build script for this platform.
    assert(ui.enabled[scriptBuildCreateIdentifier]);

    // Selecting Dive.java flags the missing build script in both details and registration guidance.
    ulong diveId;
    foreach (id, item; ui.items)
    {
        if (item.text.canFind("Dive.java"))
        {
            diveId = id;
        }
    }
    assert(diveId != 0);
    UiEvent pickDive;
    pickDive.kind = UiEventKind.collectionActivated;
    pickDive.controlIdentifier = scriptListIdentifier;
    pickDive.itemId = diveId;
    controller.onUiEvent(pickDive);
    assert(ui.texts[scriptDetailsIdentifier].canFind("Missing " ~ scriptBuildScript));
    assert(ui.texts[scriptRegistrationIdentifier].canFind("bytecode"));
    assert(ui.texts[scriptRegistrationIdentifier].canFind(scriptBuildScript ~ " is missing"));

    // Create build script writes scriptBuildScript, opens it, disables the button, refuses overwrite.
    controller.onUiEvent(buttonEvent(scriptBuildCreateIdentifier));
    string buildPathFull = buildPath(project, scriptBuildScript);
    assert(exists(buildPathFull));
    assert(!ui.enabled[scriptBuildCreateIdentifier]);
    assert(ui.texts[scriptEditorIdentifier].canFind("javac"));
    assert(ui.texts[scriptDetailsIdentifier].canFind("Compile during cook and build"));
    assert(projectBuildScript(project) == scriptBuildScript);
    FoundScript duplicate;
    assert(!createScriptBuildScript(project, duplicate, error) && error.canFind("already exists"));

    bool sawGenericLabel;
    foreach (script; findProjectScripts(project))
    {
        if (script.buildScript)
        {
            sawGenericLabel = script.label == scriptBuildScript ~ " - Script build";
        }
    }
    assert(sawGenericLabel);

    // Every platform's build script is listed, but only this platform's counts as the project's.
    string other = buildPath(root, "other");
    writeBareProject(other, "other", "Other");
    string otherSource = buildPath(other, "project", "game", "script", "src");
    mkdirRecurse(otherSource);
    version (Windows)
    {
        enum foreignName = "build.sh";
        enum foreignLanguage = "shell";
    }
    else
    {
        enum foreignName = "build.ps1";
        enum foreignLanguage = "powershell";
    }
    write(buildPath(otherSource, foreignName), "exit 0\n");
    FoundScript[] listed = findProjectScripts(other);
    assert(listed.length == 1 && listed[0].buildScript && listed[0].languageId == foreignLanguage);
    assert(projectBuildScript(other) is null);
    ScriptSyntax foreignSyntax;
    assert(languageById(foreignLanguage, foreignSyntax));
    assert(scriptRegistrationGuidance(listed[0], foreignSyntax, null, true).canFind("do not run this build script"));
    version (Windows)
    {
        // A PowerShell build script counts, so Create build script does not add a build.bat that would replace it.
        write(buildPath(otherSource, "build.ps1"), "exit 0\r\n");
        assert(projectBuildScript(other) == "project/game/script/src/build.ps1");
        assert(!createScriptBuildScript(other, duplicate, error) && error.canFind("build.ps1 already exists"));
        assert(!exists(buildPath(otherSource, "build.bat")));
    }

    // Enabling Java "Compile during cook and build" sets scriptsNeedDevTrust and persists.
    UiEvent enableJavaCompile;
    enableJavaCompile.kind = UiEventKind.checkboxChanged;
    enableJavaCompile.controlIdentifier = scriptGameControl(scriptRuntimeJava);
    enableJavaCompile.value = 1;
    controller.onUiEvent(enableJavaCompile);
    enableJavaCompile.controlIdentifier = scriptGameControl(scriptRuntimeJava, "compile");
    controller.onUiEvent(enableJavaCompile);
    ProjectScriptPolicy saved = readScriptPolicy(project);
    assert(saved.java.enabled && !saved.python.enabled && !saved.javascript.enabled && !saved.wasm.enabled);
    assert(saved.java.compile && scriptsNeedDevTrust(saved));
    assert(parseJSON(readText(buildPath(project, "project.json")))["developmentTrustEnabled"].boolean);
    assert(scriptRegistrationGuidance(FoundScript(diveJava, "project/game/script/Dive.java", "", "java",
        false, false), javaLang, scriptBuildScript, true).canFind("is present and enabled"));
}

// Attaching and detaching gameplay scripts on Game, Domains, and Entities/Prefabs creates or
// updates script descriptors (with detected entryPoints), preserves unrelated fields, and
// surfaces Execution trust warnings (issue #93).
unittest
{
    UiControlDescription rootUi = designerInterface();
    foreach (id; [scriptAttachTargetIdentifier, scriptAttachIdentifier,
        scriptAttachedListIdentifier, scriptDetachIdentifier, scriptAttachStatusIdentifier])
    {
        assert(findDescription(rootUi, id) !is null, id);
    }

    string root = scratchDirectory("attach-gameplay-scripts");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "reef");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "script"));
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(project, "project.json"), `{"identifier":"reef","title":"Reef"}`);
    write(buildPath(game, "manifest.json"), `{
  "identifier": "reef",
  "description": "Keep this description",
  "startupDomains": [
    {"identifier": "world", "title": "World", "keepField": 42}
  ]
}
`);
    write(buildPath(game, "prefab", "world.json"), `{
  "identifier": "world",
  "extraPrefabField": true,
  "entities": [
    {"localId": "fish", "name": "HeroFish", "extraEntityField": "ok", "components": []}
  ]
}
`);
    string playerJs = buildPath(game, "script", "player.js");
    write(playerJs,
        "function on_init(domain, entity, deltaNs) {}\n" ~
        "function on_update(domain, entity, deltaNs) {}\n" ~
        "function jump() {}\n");

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));

    ulong jsId;
    foreach (id, item; ui.items)
    {
        if (item.text.canFind("player.js"))
        {
            jsId = id;
        }
    }
    assert(jsId != 0);
    UiEvent pickJs;
    pickJs.kind = UiEventKind.collectionActivated;
    pickJs.controlIdentifier = scriptListIdentifier;
    pickJs.itemId = jsId;
    controller.onUiEvent(pickJs);

    assert(ui.enabled[scriptAttachIdentifier]);
    assert(ui.dropdownLabels[scriptAttachTargetIdentifier] == [
        "Game (manifest.json)",
        "Domain: world",
        "Entity: world / HeroFish",
    ]);

    // Attach to Game (creates descriptor with detected entryPoints and preserves manifest description).
    ui.dropdownChoice[scriptAttachTargetIdentifier] = 1;
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    string descPath = buildPath(game, "script", "player.json");
    assert(exists(descPath));
    auto desc = parseJSON(readText(descPath));
    assert(desc["identifier"].str == "player");
    assert(desc["resource"].str == "game://@script:player.js");
    assert(desc["language"].str == "javascript");
    assert(desc["entryPoints"]["initialize"].str == "on_init");
    assert(desc["entryPoints"]["update"].str == "on_update");

    // Register a handler, then attach to Domain and Entity: existing handlers & unrelated fields stay intact.
    ui.texts[scriptHandlerNameIdentifier] = "jump";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    ui.dropdownChoice[scriptAttachTargetIdentifier] = 2;
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    ui.dropdownChoice[scriptAttachTargetIdentifier] = 3;
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    // Re-attaching to the same entity does not duplicate the entry.
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));

    desc = parseJSON(readText(descPath));
    assert(desc["handlers"].array == [JSONValue("jump")]);
    assert(desc["entryPoints"]["initialize"].str == "on_init");

    auto manifest = parseJSON(readText(buildPath(game, "manifest.json")));
    assert(manifest["description"].str == "Keep this description");
    assert(manifest["scripts"].array == [JSONValue("@script:player")]);
    assert(manifest["startupDomains"][0]["keepField"].integer == 42);
    assert(manifest["startupDomains"][0]["scripts"].array == [JSONValue("@script:player")]);

    auto prefab = parseJSON(readText(buildPath(game, "prefab", "world.json")));
    assert(prefab["extraPrefabField"].boolean == true);
    assert(prefab["entities"][0]["extraEntityField"].str == "ok");
    assert(prefab["entities"][0]["scripts"].array == [JSONValue("@script:player")]);

    // Attached list shows all 3 targets; detaching from Game removes only Game attachment.
    assert(ui.dropdownLabels[scriptAttachedListIdentifier] == [
        "Game (manifest.json)",
        "Domain: world",
        "Entity: world / HeroFish",
    ]);
    ui.dropdownChoice[scriptAttachedListIdentifier] = 1;
    controller.onUiEvent(buttonEvent(scriptDetachIdentifier));
    manifest = parseJSON(readText(buildPath(game, "manifest.json")));
    assert(("scripts" in manifest.object) is null);
    assert(manifest["startupDomains"][0]["scripts"].array == [JSONValue("@script:player")]);
    assert(ui.dropdownLabels[scriptAttachedListIdentifier] == [
        "Domain: world",
        "Entity: world / HeroFish",
    ]);

    // Disabling JavaScript in Execution trust warns in the attach status line.
    UiEvent disableJs;
    disableJs.kind = UiEventKind.checkboxChanged;
    disableJs.controlIdentifier = scriptGameControl(scriptRuntimeJavaScript);
    disableJs.value = 0;
    controller.onUiEvent(disableJs);
    assert(ui.texts[scriptAttachStatusIdentifier].canFind("disabled in Execution trust"));
}

// javac -g:none output of public classes in the default package. Dive has on_init and on_update, which
// take three longs, and jump, which takes nothing. Food has only on_init.
private enum diveClass = "yv66vgAAAEEADgoAAgADBwAEDAAFAAYBABBqYXZhL2xhbmcvT2JqZWN0AQAGPGluaXQ+AQADKClWBwAIAQAERGl2ZQEABENv" ~
    "ZGUBAAdvbl9pbml0AQAGKEpKSilWAQAJb25fdXBkYXRlAQAEanVtcAAhAAcAAgAAAAAABAABAAUABgABAAkAAAARAAEAAQAA" ~
    "AAUqtwABsQAAAAAACQAKAAsAAQAJAAAADQAAAAYAAAABsQAAAAAACQAMAAsAAQAJAAAADQAAAAYAAAABsQAAAAAACQANAAYA" ~
    "AQAJAAAADQAAAAAAAAABsQAAAAAAAA==";
private enum foodClass = "yv66vgAAAEEADAoAAgADBwAEDAAFAAYBABBqYXZhL2xhbmcvT2JqZWN0AQAGPGluaXQ+AQADKClWBwAIAQAERm9vZAEABENv" ~
    "ZGUBAAdvbl9pbml0AQAGKEpKSilWACEABwACAAAAAAACAAEABQAGAAEACQAAABEAAQABAAAABSq3AAGxAAAAAAAJAAoACwAB" ~
    "AAkAAAANAAAABgAAAAGxAAAAAAAA";

private ubyte[] classBytes(string encoded)
{
    import std.base64 : Base64;

    return Base64.decode(encoded);
}

private ubyte[] jarBytes(string[string] classes, string folder = "")
{
    import std.zip : ArchiveMember, ZipArchive;

    auto archive = new ZipArchive();
    foreach (name, encoded; classes)
    {
        auto entry = new ArchiveMember();
        entry.name = folder ~ name ~ ".class";
        entry.expandedData(classBytes(encoded));
        archive.addMember(entry);
    }
    return cast(ubyte[]) archive.build();
}

// A Java script stays tied to its source, runs from a chosen class or JAR and entry class, requests
// APIs from a list, and the project's settings follow what the designer allows (issues #104 to #106).
unittest
{
    string root = scratchDirectory("attach-java");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "reef");
    writeBareProject(project, "reef", "Reef");
    string game = buildPath(project, "project", "game");
    string scripts = buildPath(game, "script");
    mkdirRecurse(scripts);
    write(buildPath(game, "manifest.json"),
        `{"identifier":"reef","title":"Reef","startupDomains":[{"identifier":"world"}]}`);
    write(buildPath(scripts, "Dive.java"), "public class Dive {\n" ~
        "    public static void on_init(long domain, long entity, long deltaNs) {}\n" ~
        "    public static void on_update(long domain, long entity, long deltaNs) {}\n" ~
        "    public static void jump() {}\n}\n");

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string error;
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));
    void toggle(string control, bool on)
    {
        UiEvent event;
        event.kind = UiEventKind.checkboxChanged;
        event.controlIdentifier = control;
        event.value = on;
        controller.onUiEvent(event);
    }
    void choose(string control, string label)
    {
        size_t index = ui.dropdownLabels[control].countUntil(label);
        assert(index < ui.dropdownLabels[control].length, ui.dropdownLabels[control].to!string);
        ui.dropdownChoice[control] = index + 1;
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = control;
        event.itemId = index + 1;
        controller.onUiEvent(event);
    }
    string descriptorPath = buildPath(scripts, "Dive.json");
    JSONValue descriptor()
    {
        return parseJSON(readText(descriptorPath));
    }
    JSONValue settings()
    {
        return parseJSON(readText(buildPath(game, "configuration", "game-defaults.json")))["entries"];
    }

    toggle(scriptGameControl(scriptRuntimeJava), true);
    toggle(scriptGameControl(scriptRuntimeJava, "compile"), true);
    foreach (id, item; ui.items)
    {
        if (item.text.canFind("Dive.java"))
        {
            UiEvent pick;
            pick.kind = UiEventKind.collectionActivated;
            pick.controlIdentifier = scriptListIdentifier;
            pick.itemId = id;
            controller.onUiEvent(pick);
            break;
        }
    }

    // Nothing is compiled yet, so there is nothing to attach. The finished build offers its artifacts.
    assert(!ui.enabled[scriptAttachIdentifier] && !ui.enabled[scriptArtifactIdentifier]);
    assert(ui.texts[scriptAttachStatusIdentifier].canFind("No compiled class or JAR"));
    mkdirRecurse(buildPath(scripts, "src"));
    write(buildPath(scripts, "src", "Input.class"), classBytes(foodClass));
    write(buildPath(scripts, "Food.class"), classBytes(foodClass));
    write(buildPath(scripts, "Dive.jar"), jarBytes(["Dive": diveClass, "Food": foodClass]));
    controller.buildFinished(0);
    assert(ui.enabled[scriptAttachIdentifier]);
    assert(ui.dropdownLabels[scriptArtifactIdentifier] == ["Dive.jar", "Food.class"]);
    assert(ui.dropdownLabels[scriptEntryClassIdentifier] == ["Dive", "Food"]);
    assert(ui.dropdownChoice[scriptEntryClassIdentifier] == 1);

    // An entry class without the script's callbacks is refused before anything is written.
    choose(scriptEntryClassIdentifier, "Food");
    choose(scriptAttachTargetIdentifier, "Domain: world");
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    assert(!exists(descriptorPath));
    assert(ui.texts[scriptAttachStatusIdentifier].canFind("no public static method on_update"),
        ui.texts[scriptAttachStatusIdentifier]);

    choose(scriptEntryClassIdentifier, "Dive");
    choose(scriptAttachTargetIdentifier, "Domain: world");
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    JSONValue saved = descriptor();
    assert(saved["source"].str == "game://@script:Dive.java" && saved["resource"].str == "game://@script:Dive.jar");
    assert(saved["compiled"].boolean && saved["entryClass"].str == "Dive");
    assert(saved["entryPoints"]["initialize"].str == "Dive#on_init");
    assert(saved["entryPoints"]["update"].str == "Dive#on_update");
    // Attaching allows what the project already trusts, and nothing else.
    foreach (api; ["domain", "entity", "input", "scene"])
    {
        assert(settings()["scripting.api." ~ api].boolean);
    }
    assert(settings().object.length == 4);
    assert(readScriptPolicy(project).java.enabled);

    // Requesting an API the project has not allowed shows the conflict until it is allowed.
    assert(ui.dropdownLabels[scriptApiListIdentifier].canFind("domain (requested)"));
    choose(scriptApiListIdentifier, "audio");
    controller.onUiEvent(buttonEvent(scriptApiRequestIdentifier));
    choose(scriptApiListIdentifier, "component");
    controller.onUiEvent(buttonEvent(scriptApiRequestIdentifier));
    assert(ui.dropdownLabels[scriptApiListIdentifier].canFind("audio (requested, not allowed)"));
    assert(ui.texts[scriptApiStatusIdentifier].canFind("Not allowed in this project: component, audio."),
        ui.texts[scriptApiStatusIdentifier]);
    assert("scripting.api.audio" !in settings().object);
    controller.onUiEvent(buttonEvent(scriptApiAllowIdentifier));
    assert(settings()["scripting.api.audio"].boolean && settings()["scripting.api.component"].boolean);
    assert(!ui.texts[scriptApiStatusIdentifier].canFind("Not allowed"));

    // A UI handler in a JAR names its class, is found in the source, and unregisters by its own name.
    ui.texts[scriptHandlerNameIdentifier] = "jump";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(descriptor()["handlers"].array == [JSONValue("Dive#jump")]);
    assert(ui.dropdownLabels[scriptHandlerListIdentifier] == ["Dive#jump"]);

    // Attaching again keeps the requests, and moving to a class file drops the class from the callbacks.
    write(buildPath(scripts, "Dive.class"), classBytes(diveClass));
    controller.buildFinished(0);
    assert(ui.dropdownChoice[scriptArtifactIdentifier] == 1);
    choose(scriptArtifactIdentifier, "Dive.class");
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    saved = descriptor();
    assert(saved["resource"].str == "game://@script:Dive.class");
    assert(saved["entryPoints"]["update"].str == "on_update" && saved["handlers"].array == [JSONValue("jump")]);
    assert(saved["requiredSurfaces"].array.length == 6);
    controller.onUiEvent(buttonEvent(scriptHandlerUnregisterIdentifier));
    assert("handlers" !in descriptor().object);

    choose(scriptApiListIdentifier, "audio (requested)");
    controller.onUiEvent(buttonEvent(scriptApiRemoveIdentifier));
    assert(!descriptor()["requiredSurfaces"].array.canFind(JSONValue("audio")));

    // Execution trust changes the permission the Player reads, and an explicit refusal is kept.
    toggle(scriptGameControl(scriptRuntimeJava, "input"), false);
    assert(!settings()["scripting.api.input"].boolean && !readScriptPolicy(project).java.input);
    assert(ui.texts[scriptApiStatusIdentifier].canFind("Not allowed in this project: input."));
    controller.onUiEvent(buttonEvent(scriptAttachIdentifier));
    assert(!settings()["scripting.api.input"].boolean);
}

// Layer edits, palette reuse and the exact scene/physics records handed to the cooker.
unittest
{
    import bluelava.designer.tiles;
    import bluelava.designer.modeling : DomainViewport;
    import std.exception : assertThrown;
    import std.file : copy;

    auto sample = new TileMap(TileSet("atlas.png", 37, 37, 16, 2, 1));
    assert(sample.atlas.count == 4 && sample.atlas.left(4) == 19 && sample.atlas.top(4) == 19);
    assertThrown(new TileMap(TileSet("bad.png", 10, 10, 0, 1, 1)));
    sample.tool = TileTool.fill;
    sample.begin(0);
    assert(sample.state.layers[0].cells[$-1] == 1);
    sample.layer = 1;
    sample.choose(4);
    sample.toggleSolid();
    sample.begin(1);
    sample.paint(2);
    sample.paint(3);
    assert(sample.runs() == [SolidRun(-15, 8, 3)]);
    sample.undo();
    assert(!sample.blocked(1) && !sample.blocked(3) && sample.state.layers[0].cells[1] == 1);
    sample.begin(1);
    sample.tool = TileTool.select;
    sample.begin(1);
    sample.paint(2);
    sample.finish();
    sample.begin(4);
    assert(sample.blocked(4) && !sample.blocked(5));
    sample.tool = TileTool.erase;
    sample.begin(4);
    assert(!sample.blocked(4) && sample.state.layers[0].cells[4] == 1);
    auto decoded = TileMap.decode(sample.encode());
    assert(decoded.scene() == sample.scene() && decoded.runs() == sample.runs());
    auto palette = TileMap.decode(sample.encode(), true);
    assert(palette.state.solid[4] && !palette.runs().length);
    auto invalid = parseJSON(sample.encode());
    invalid["layers"].array[0]["cells"].array[0] = 9;
    assertThrown(TileMap.decode(invalid.toString()));

    static final class Painter : BlackHole!DomainViewport, TilePainter
    {
        TileMap active;
        bool delegate() save;
        void delegate() settings;
        int changes;
        bool openTiles(TileMap map, string path, bool delegate() commit, void delegate() edit)
        {
            active = map;
            save = commit;
            settings = edit;
            return exists(path);
        }
        void tilesChanged() { ++changes; }
        bool undoTileStroke() { return active !is null && active.undo(); }
        bool redoTileStroke() { return active !is null && active.redo(); }
        override size_t loadedDomain() { return size_t.max; }
    }
    string root = scratchDirectory("tile-level");
    scope (exit) rmdirRecurse(root);
    auto project = buildPath(root, "garden");
    writeBareProject(project, "garden", "Garden");
    auto game = buildPath(project, "project", "game");
    write(buildPath(game, "manifest.json"), `{"identifier":"garden","title":"Garden","version":"1.0.0",
        "packageKind":"game","supportedEnvironments":["client","headless"]}`);
    auto atlas = buildPath(root, "garden.png");
    copy(runfilePath("resources/branding/icon.png"), atlas);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto painter = new Painter();
    controller.attachViewport(painter);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    void openMap(string file)
    {
        controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
        UiEvent pick;
        pick.kind = UiEventKind.collectionSelectionChanged;
        pick.controlIdentifier = modelerAddKindsIdentifier;
        pick.itemId = 900_000 + modelerAddTiles;
        controller.onUiEvent(pick);
        ui.texts[modelerAddFileIdentifier] = file;
        ui.texts[modelerAddNameIdentifier] = "Garden";
        ui.texts[modelerAddXIdentifier] = "64";
        controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
        assert(painter.active !is null, ui.texts.get(modelerAddErrorIdentifier, "Tile painter did not open"));
    }
    openMap(atlas);
    auto map = painter.active;
    map.choose(6);
    map.tool = TileTool.fill;
    map.begin(0);
    map.layer = 1;
    map.choose(11);
    map.toggleSolid();
    map.begin(272);
    map.paint(273);
    assert(painter.save(), ui.texts.get(statusIdentifier, ""));
    auto prefab = buildPath(game, "prefab", "world.json");
    auto entities = parseJSON(readText(prefab))["entities"].array;
    assert(entities.length == 2);
    auto run = entities[1]["components"].array;
    assert(run[1]["properties"]["halfX"].integer == 1);
    assert(run[0]["properties"]["x"].integer == 1);
    assert(run[0]["properties"]["y"].floating == 0.5);
    auto scene = buildPath(game, "asset", "tiles", "tiles-garden.x3d");
    assert(readText(scene).canFind("OrthoViewpoint") && readText(scene).canFind("/@asset:atlases/garden.png"));
    painter.active = null;
    openMap("");
    assert(painter.active.state == map.state && painter.active.runs() == map.runs() && painter.active.scene() == map.scene());
    painter.active.layer = 1;
    painter.active.tool = TileTool.erase;
    painter.active.begin(273);
    assert(painter.save());
    assert(parseJSON(readText(prefab))["entities"].array.length == 2);
    painter.active = null;
    assert(controller.undo());
    assert(parseJSON(readText(prefab))["entities"].array == entities);

    // The map's dialog: size, layers, the warning before painted cells go, and one undo for all of it.
    openMap("");
    map = painter.active;
    void press(string key) { controller.onUiEvent(buttonEvent(tileMapDialog ~ "." ~ key)); }
    void accept() { controller.onUiEvent(dialogEvent(tileMapDialog)); }
    void choose(ulong item)
    {
        UiEvent pick;
        pick.kind = UiEventKind.collectionSelectionChanged;
        pick.controlIdentifier = tileMapLayers;
        pick.itemId = item;
        controller.onUiEvent(pick);
    }
    void anchor(TileAnchor part)
    {
        UiEvent pick;
        pick.kind = UiEventKind.dropdownSelectionChanged;
        pick.controlIdentifier = tileMapAnchor;
        pick.itemId = part + 1;
        controller.onUiEvent(pick);
    }
    auto original = map.state.dup;
    painter.settings();
    assert(ui.modals[tileMapDialog] && ui.texts[tileMapWidth] == "32" && ui.texts[tileMapHeight] == "18");
    foreach (bad; ["0", "-4", "1.5", "wide", "", "5000", "99999999999999999999"])
    {
        ui.texts[tileMapWidth] = bad;
        accept();
        assert(ui.modals[tileMapDialog] && ui.texts[tileMapStatus].length && map.state == original, bad);
    }
    ui.texts[tileMapWidth] = "4096";
    ui.texts[tileMapHeight] = "4096";
    accept();
    assert(ui.modals[tileMapDialog] && ui.texts[tileMapStatus].canFind("262144") && map.state == original);
    ui.texts[tileMapWidth] = "101";
    ui.texts[tileMapHeight] = "37";
    anchor(TileAnchor.topLeft);
    press("add");
    ui.texts[tileMapName] = "Walls";
    press("add");
    assert(ui.texts[tileMapStatus].canFind("already named"));
    ui.texts[tileMapName] = "Sky";
    press("back");
    press("back");
    press("back");
    choose(3);
    assert(ui.texts[tileMapName] == "Walls");
    press("add");
    accept();
    assert(!ui.modals[tileMapDialog] && map.state.width == 101 && map.state.height == 37);
    string[] names;
    foreach (layer; map.state.layers)
        names ~= layer.name;
    assert(names == ["Sky", "Floor", "Walls", "Decor", "Layer 5"] && map.layer == 4);
    assert(map.state.layers[1].painted == 32 * 18 && map.runs() == [SolidRun(0, 0, 2)]);
    auto large = map.state.dup;
    // Reopening after this starts from the map as it is, and Cancel leaves it alone.
    painter.settings();
    choose(2);
    press("delete");
    UiEvent closed;
    closed.kind = UiEventKind.modalClosed;
    closed.controlIdentifier = tileMapDialog;
    controller.onUiEvent(closed);
    accept();
    assert(map.state == large);
    painter.settings();
    choose(2);
    press("delete");
    ui.texts[tileMapWidth] = "16";
    anchor(TileAnchor.topLeft);
    accept();
    assert(ui.modals[tileMapDialog] && map.state == large);
    assert(ui.texts[tileMapStatus].canFind("2 painted outside the new size and 576 painted in deleted layers"),
        ui.texts[tileMapStatus]);
    // While the dialog is open, undo belongs to neither the map nor the project's files.
    assert(controller.undo() && map.state == large);
    accept();
    assert(!ui.modals[tileMapDialog] && map.state.width == 16 && map.state.layers.length == 4);
    auto cut = map.state.dup;
    assert(controller.undo() && map.state == large);
    assert(controller.undo() && map.state == original);
    assert(controller.redo() && map.state == large);
    assert(controller.redo() && map.state == cut);
    assert(controller.undo() && map.state == large);
    assert(painter.save(), ui.texts.get(statusIdentifier, ""));
    painter.active = null;
    openMap("");
    assert(painter.active.state == large);

    // A level that a game package cannot hold is refused before any file changes, and stays open.
    map = painter.active;
    auto files = [buildPath(game, "asset", "tiles", "tiles-garden.json"), scene, prefab];
    string[] contents;
    foreach (file; files)
        contents ~= readText(file);
    map.apply(map.state.resized(220, 220, TileAnchor.center), 0);
    foreach (layer; 0 .. 3)
    {
        map.layer = layer;
        map.choose(1);
        map.state.layers[layer].cells[] = 1;
    }
    assert(!painter.save() && ui.texts[statusIdentifier].canFind("split the level"), ui.texts[statusIdentifier]);
    foreach (i, file; files)
        assert(readText(file) == contents[i], file);
}

// Map sizes, layers and anchors, and that the generated scene and the colliders describe the same cells.
unittest
{
    import bluelava.designer.tiles;
    import std.algorithm.iteration : map;
    import std.array : split;
    import std.exception : assertThrown, collectExceptionMsg;

    /// The solid cells by world position, from the scene's quads and from the collision runs.
    static void checkAlignment(TileMap tiles)
    {
        bool[int[2]] drawn, hit;
        auto state = tiles.state;
        string scene = tiles.scene();
        size_t layer;
        foreach (part; scene.split(`<Coordinate point="`)[1 .. $])
        {
            while (!state.layers[layer].painted)
                ++layer;
            auto points = part.split(`"`)[0].split().map!(to!int).array;
            size_t quad;
            foreach (i, id; state.layers[layer].cells)
            {
                if (!id)
                    continue;
                int[2] corner = [points[quad * 12], points[quad * 12 + 1]];
                assert(points[quad * 12 + 6] == corner[0] + 1 && points[quad * 12 + 7] == corner[1] + 1);
                assert(corner == [state.left + cast(int) i % state.width, state.top - 1 - cast(int) i / state.width]);
                if (state.solid[id])
                    drawn[corner] = true;
                ++quad;
            }
            assert(quad * 12 == points.length);
            ++layer;
        }
        foreach (run; tiles.runs())
            foreach (x; run.x .. run.x + run.length)
            {
                assert([x, run.y] !in hit);
                hit[[x, run.y]] = true;
            }
        assert(drawn == hit);
    }

    auto atlas = TileSet("atlas.png", 64, 64, 16, 0, 0);

    // A map as Designer saved it before sizes and layers could change.
    JSONValue legacy;
    legacy["version"] = 1;
    legacy["image"] = atlas.image;
    legacy["grid"] = [64, 64, 16, 0, 0];
    legacy["solid"] = [2];
    foreach (name; ["Floor", "Walls", "Decor"])
    {
        auto cells = new int[576];
        cells[0] = name == "Floor" ? 1 : 0;
        cells[31] = name == "Walls" ? 2 : 0;
        cells[544] = name == "Walls" ? 2 : 0;
        cells[575] = name == "Decor" ? 3 : 0;
        legacy[name] = cells;
    }
    auto old = TileMap.decode(legacy.toString());
    assert(old.state.width == 32 && old.state.height == 18 && old.state.left == -16 && old.state.top == 9);
    assert(old.runs() == [SolidRun(15, 8, 1), SolidRun(-16, -9, 1)]);
    assert(old.scene().canFind(`<Coordinate point="-16 8 0 -15 8 0 -15 9 0 -16 9 0 "/>`));
    assert(old.scene().canFind(`<Transform translation="0 0 0.020">`));
    checkAlignment(old);
    auto resaved = TileMap.decode(old.encode());
    assert(resaved.state == old.state && resaved.scene() == old.scene());

    auto dot = new TileMap(atlas, 1, 1);
    dot.choose(2);
    dot.toggleSolid();
    dot.tool = TileTool.fill;
    dot.begin(0);
    assert(dot.runs() == [SolidRun(0, -1, 1)]);
    checkAlignment(dot);
    assert(TileMap.decode(dot.encode()).state == dot.state);

    // Fill stays inside narrow maps.
    foreach (size; [[1, 5], [2, 5], [5, 1]])
    {
        auto narrow = new TileMap(atlas, size[0], size[1]);
        int middle = size[0] == 2 ? 4 : 2;
        narrow.begin(middle);
        narrow.tool = TileTool.fill;
        narrow.begin(0);
        assert(narrow.state.layers[0].painted == size[0] * size[1] - (size[0] == 2 ? 0 : 2));
    }

    auto big = new TileMap(atlas, 101, 37);
    auto five = big.state.dup;
    five.addLayer("Roof");
    five.addLayer("Sky");
    big.apply(five, 1);
    int[4] corners = [0, 100, 36 * 101, 37 * 101 - 1];
    big.choose(2);
    big.toggleSolid();
    foreach (corner; corners)
        big.begin(corner);
    // A solid run over the old right edge, with its parts in different layers.
    foreach (column; 28 .. 40)
    {
        big.layer = column % 5;
        big.begin(5 * 101 + column);
    }
    assert(big.runs() == [SolidRun(-50, 17, 1), SolidRun(50, 17, 1), SolidRun(-22, 12, 12), SolidRun(-50, -19, 1),
        SolidRun(50, -19, 1)]);
    checkAlignment(big);
    assert(TileMap.decode(big.encode()).state == big.state);

    // What a resize keeps stays at its place in the world, whichever part is anchored.
    foreach (anchor; 0 .. TileAnchor.max + 1)
        foreach (size; [[150, 60], [64, 20], [102, 36], [1, 1], [100, 38]])
        {
            auto next = big.state.resized(size[0], size[1], cast(TileAnchor) anchor);
            auto moved = new TileMap(atlas);
            moved.apply(next, 0);
            checkAlignment(moved);
            foreach (layer, ref kept; next.layers)
                foreach (row; 0 .. next.height)
                    foreach (column; 0 .. next.width)
                    {
                        int x = next.left + column - big.state.left, y = big.state.top - next.top + row;
                        bool inside = x >= 0 && x < 101 && y >= 0 && y < 37;
                        assert(kept.cells[row * next.width + column] ==
                            (inside ? big.state.layers[layer].cells[y * 101 + x] : 0));
                    }
            int edge = anchor % 3 == 0 ? next.left - big.state.left : anchor % 3 == 2 ?
                next.left + next.width - big.state.left - 101 : 0;
            assert(edge == 0);
        }

    // Later changes never reach the snapshots that undo and redo return to.
    auto before = big.state.dup;
    big.apply(big.state.resized(40, 37, TileAnchor.topLeft), 4);
    auto shrunk = big.state.dup;
    auto reordered = big.state.dup;
    assert(reordered.moveLayer(4, -4) == 0 && reordered.layers[0].name == "Sky" && reordered.layers[1].name == "Floor");
    big.apply(reordered, 0);
    big.choose(3);
    big.begin(7);
    big.paint(8);
    big.toggleSolid();
    auto last = big.state.dup;
    foreach (_; 0 .. 2)
    {
        assert(big.undo() && big.undo() && big.undo() && big.state == shrunk && big.layer == 4);
        assert(big.undo() && big.state == before);
        assert(big.redo() && big.state == shrunk && big.redo() && big.redo() && big.redo() && big.state == last);
        assert(!big.redo());
    }
    assert(big.undo());
    big.begin(9);
    assert(!big.redo());
    checkAlignment(big);

    // A copied rectangle stops at the edges of any map.
    auto stamped = new TileMap(atlas, 7, 3);
    stamped.choose(2);
    stamped.begin(0);
    stamped.begin(8);
    stamped.tool = TileTool.select;
    stamped.begin(0);
    stamped.paint(8);
    stamped.finish();
    stamped.begin(20);
    assert(stamped.state.layers[0].cells == [2, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]);

    // Sizes and layers are checked before anything is allocated.
    foreach (size; [[0, 1], [1, 0], [-1, 5], [maxMapSide + 1, 1], [maxMapSide, maxMapSide]])
    {
        assertThrown(TileState.create(size[0], size[1]));
        assertThrown(big.state.resized(size[0], size[1], TileAnchor.center));
    }
    auto layers = TileState.create(2, 2, ["Only"]);
    assertThrown(layers.removeLayer(0));
    assertThrown(layers.addLayer(" Only "));
    assertThrown(layers.addLayer("  "));
    assertThrown(layers.addLayer("two\nlines"));
    assertThrown(layers.renameLayer(0, ""));
    while (layers.layers.length < maxMapLayers)
        layers.addLayer("Layer " ~ layers.layers.length.to!string);
    assertThrown(layers.addLayer("One more"));

    // What is wrong with a file is named, along with what would be right.
    string problem(scope void delegate(ref JSONValue) damage, bool first = false)
    {
        auto doc = first ? parseJSON(legacy.toString()) : parseJSON(dot.encode());
        damage(doc);
        return collectExceptionMsg(TileMap.decode(doc.toString()));
    }
    void expect(string message, string[] parts...)
    {
        foreach (part; parts)
            assert(message.canFind(part), message);
    }
    expect(collectExceptionMsg(TileMap.decode("{")), "not valid JSON");
    expect(collectExceptionMsg(TileMap.decode("[]")), "JSON object");
    expect(problem((ref doc) { doc["version"] = 3; }), "version 3", "versions 1 and 2");
    expect(problem((ref doc) { doc.object.remove("size"); }), `no "size"`);
    expect(problem((ref doc) { doc["size"] = [0, 4]; }), "1 to 4096", "0 × 4");
    expect(problem((ref doc) { doc["size"] = [4096, 4096]; }), "at most 262144");
    expect(problem((ref doc) { doc["size"] = [1.5, 2.0]; }), `"size"`, "whole numbers");
    expect(problem((ref doc) { doc["size"] = [1, 2]; }), `"Floor" has 1 cells`, "1 × 2 map needs 2");
    expect(problem((ref doc) { doc["origin"] = [1]; }), `"origin" must hold 2 numbers`);
    expect(problem((ref doc) { doc["layers"] = JSONValue.emptyArray; }), "at least one layer");
    expect(problem((ref doc) { doc["layers"].array[1]["name"] = "Floor"; }), "layers[1]", "already named");
    expect(problem((ref doc) { doc["layers"].array[1].object.remove("cells"); }), "layers[1]", `"cells"`);
    expect(problem((ref doc) { doc["layers"].array[2]["cells"] = [17]; }), `"Decor", column 1, row 1`, "17", "1 to 16");
    expect(problem((ref doc) { doc["solid"] = [0]; }), `"solid"`, "1 to 16");
    expect(problem((ref doc) { doc["Walls"] = [1, 2]; }, true), `"Walls" has 2 cells`, "32 × 18", "576");
    expect(problem((ref doc) { doc.object.remove("Decor"); }, true), `no "Decor"`);
}

// Every cell of a map can be brought into sight and is the one picked there, whatever the map's size.
unittest
{
    import bluelava.designer.tiles;
    enum double width = 640, height = 420;
    enum bottom = height - TileView.footerHeight;
    foreach (size; [[32, 18], [1, 1], [101, 37], [maxMapSide, 1], [1, maxMapSide], [500, 130]])
        foreach (steps; [0, 6, -40])
        {
            auto state = TileState.create(size[0], size[1]);
            TileView view;
            view.update(width, height, state);
            if (steps)
                view.zoom(steps, width / 2, height / 2);
            foreach (index; [0, size[0] - 1, size[0] * (size[1] - 1), size[0] * size[1] - 1, size[0] * size[1] / 2])
            {
                int column = index % size[0], row = index / size[0];
                view.pan(width / 2 - (view.x + (column + 0.5) * view.size),
                    height / 2 - (view.y + (row + 0.5) * view.size));
                double x = view.x + (column + 0.5) * view.size, y = view.y + (row + 0.5) * view.size;
                assert(x > 0 && x < width && y > TileView.headerHeight && y < bottom);
                assert(view.cell(x, y) == index);
                assert(view.columns[0] <= column && column < view.columns[1]);
                assert(view.rows[0] <= row && row < view.rows[1]);
            }
            // Nothing is picked beneath the rows of buttons or past the map.
            assert(view.cell(width / 2, TileView.headerHeight - 1) == -1 && view.cell(width / 2, bottom) == -1);
            assert(view.cell(-1, height / 2) == -1);
        }
    // Zooming keeps the cell at the pointer.
    auto state = TileState.create(500, 130);
    TileView view;
    view.update(width, height, state);
    view.zoom(8, 200, 200);
    int at = view.cell(300, 250);
    view.zoom(3, 300, 250);
    assert(at >= 0 && view.cell(300, 250) == at);

    // Every layer has a tab in some position of the row.
    foreach (count; [1, 3, 5, maxMapLayers])
        foreach (pane; [200f, 640f, 1400f])
        {
            auto tabs = TileTabs(pane, count, int.max);
            assert(tabs.first + tabs.shown == count && tabs.shown >= 1);
            assert(tabs.x * 2 + tabs.width * tabs.shown <= pane + 1);
            assert(TileTabs(pane, count, 0).first == 0);
        }
}

unittest
{
    import bluelava.designer.sprites;
    import bluelava.designer.modeling : builtinSceneText, NewEntity;
    import std.exception : assertThrown;
    import std.file : copy;

    auto book = new SpriteBook;
    book.width = 256;
    book.height = 128;
    book.rows = 2;
    book.columns = 4;
    book.images = ["sheet.png"];
    book.clips = [SpriteClip("Idle", [0,1], 125), SpriteClip("Walk", [4,6,5], 75, false)];
    assert(book.region(5) == SpriteRegion(0,64,64,64,64));
    assert(book.clip.frameAt(124) == 0 && book.clip.frameAt(125) == 1 && book.clip.frameAt(250) == 0);
    book.active = 1;
    assert(book.clip.frameAt(150) == 2 && book.clip.frameAt(300) == 2);
    book.insert(7);
    book.move(1);
    assert(book.clip.frames == [4,6,7,5]);
    book.removeFrame();
    assert(book.clip.frames == [4,6,5]);
    book.primary = 1;
    auto document = parseJSON(book.gltf());
    auto reopened = SpriteBook.decode(document["extras"]);
    assert(reopened.clips == book.clips && reopened.active == 1);
    assert(document["animations"][1]["samplers"][0]["interpolation"].str == "STEP");
    book.rows = 1;
    assertThrown(book.validate());
    book.columns = 1;
    book.images = ["a.png","b.png"];
    book.clips = [SpriteClip("Cycle", [1,0])];
    book.primary = 0;
    assert(book.region(1).image == 1 && parseJSON(book.gltf())["images"].array.length == 2);

    string root = scratchDirectory("sprite-clips");
    scope (exit) rmdirRecurse(root);
    auto project = buildPath(root, "sample");
    writeBareProject(project, "sample", "Sample");
    auto game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "scene"));
    mkdirRecurse(buildPath(game, "asset"));
    auto sheet = buildPath(game, "asset", "sheet.png");
    copy(runfilePath("resources/branding/icon.png"), sheet);
    write(buildPath(game, "scene", "world.x3d"), builtinSceneText(NewEntity.world2D));
    write(buildPath(game, "manifest.json"), `{"identifier":"sample","title":"Sample","version":"1.0.0",
        "packageKind":"game","supportedEnvironments":["client","headless"],
        "optionalCapabilities":["bluelava.scene.presentation"],
        "startupDomains":[{"identifier":"world","name":"World","stepMode":"fixed","fixedDeltaNanoseconds":16666667}],
        "startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"sample"}]}`);
    string path = buildPath(game, "prefab", "sample.json");
    write(path, `{"identifier":"sample","entities":[
        {"localId":"world","name":"World","components":[
            {"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:world.x3d"}},
            {"typeIdentifier":"bluelava.scene.view","properties":{"enabled":true}}]},
        {"localId":"actor","name":"Actor","relationships":[{"name":"bluelava.scene.host","targetLocalId":"world"}],
        "components":[{"typeIdentifier":"bluelava.scene.mount","properties":{"scene":"content://@scene:designer/quad-2d.x3d"}},
            {"typeIdentifier":"bluelava.scene.transform","properties":{"authority":"gameplay","scaleX":8,"scaleY":8}}]}]}`);
    string original = readText(path);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root,"settings.json"),root));
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        if (ui.items[id].text == "Actor")
        {
            UiEvent event;
            event.kind = UiEventKind.collectionSelectionChanged;
            event.controlIdentifier = modelerHierarchyIdentifier;
            event.itemId = id;
            controller.onUiEvent(event);
            break;
        }
    void press(string key) { controller.onUiEvent(buttonEvent(spriteDialog ~ "." ~ key)); }
    controller.onUiEvent(buttonEvent(spriteButton));
    press("sheet");
    closeSelector(ui,controller,sheet);
    ui.texts[spriteDialog ~ ".rows"] = "2";
    ui.texts[spriteDialog ~ ".columns"] = "2";
    press("slice");
    press("new");
    ui.texts[spriteDialog ~ ".name"] = "Walk";
    ui.texts[spriteDialog ~ ".ms"] = "250";
    ui.texts[spriteDialog ~ ".x"] = "0.25";
    press("all");
    press("right");
    press("default");
    controller.onUiEvent(dialogEvent(spriteDialog));
    auto props = parseJSON(readText(path))["entities"][1]["components"][0]["properties"];
    assert("defaultAnimation" in props, ui.texts[spriteStatus]);
    assert(props["defaultAnimation"].str == "Walk" && props["loopAnimation"].boolean);
    auto file = contentPath(game, props["scene"].str);
    auto saved = SpriteBook.decode(parseJSON(readText(file))["extras"]);
    assert(saved.primary == 1 && saved.clip.frames == [1,0,2,3] && saved.clip.milliseconds == 250);
    assert(saved.originX == 0.25);
    assert(controller.undo() && !exists(file) && readText(path) == original);
    assert(controller.redo() && exists(file));
    remove(sheet);
    controller.onUiEvent(buttonEvent(spriteButton));
    assert(ui.texts[spriteStatus].canFind("Missing frame"), ui.texts[spriteStatus]);
    copy(runfilePath("resources/branding/icon.png"), sheet);
    string folder = buildPath(root, "sequence");
    mkdirRecurse(folder);
    copy(sheet, buildPath(folder,"02.png"));
    copy(sheet, buildPath(folder,"01.png"));
    press("sequence");
    closeSelector(ui, controller, folder);
    assert(ui.texts[spriteStatus].canFind("Missing frame"), ui.texts[spriteStatus]);
    press("all");
    press("previous");
    press("all");
    controller.onUiEvent(dialogEvent(spriteDialog));
    auto sequence = SpriteBook.decode(parseJSON(readText(file))["extras"]);
    assert(sequence.images == ["sprites/01.png","sprites/02.png"]);
    assert(sequence.clip.frames == [0,1]);
    assert(controller.undo() && SpriteBook.decode(parseJSON(readText(file))["extras"]).clip.frames == [1,0,2,3]);
}

// A saved track uses the same cutscene parser and timebase as the packaged Player.
unittest
{
    import bluelava.designer.timeline;
    import bluelava.modules.cutscene.api;
    import bluelava.designer.edit_history;
    import std.exception : collectException;
    CompositionNode entity;
    entity.kind = CompositionNodeKind.entity;
    entity.domainIdentifier = "world";
    entity.prefabIdentifier = "hero";
    entity.localId = "camera";
    entity.translation = [42, 3, 1];
    CompositionNode component;
    component.kind = CompositionNodeKind.component;
    component.name = transformComponentType;
    component.parent = 0;
    component.properties = parseJSON(`{"authority":"gameplay"}`);
    ProjectComposition scene;
    scene.nodes = [entity, component];
    SceneTimeline timeline = SceneTimeline("world");
    timeline.put(entity, "translationX", TransformKey(1000 * ms, 8));
    timeline.put(entity, "translationX", TransformKey(0, 0));
    timeline.put(entity, "translationX", TransformKey(500 * ms, 6, KeyInterpolation.step));
    timeline.sound(500 * ms, "content://@audio:click.wav", 250 * ms);
    auto saved = timeline.encode();
    auto loaded = SceneTimeline.decode(saved);
    assert(loaded.pose(scene, 250 * ms)[0].translation[0] == 3);
    assert(loaded.pose(scene, 750 * ms)[0].translation[0] == 6);
    assert(loaded.pose(scene, 1000 * ms)[0].translation[0] == 8);
    assert(scene.nodes[0].translation[0] == 42);
    assert(loaded.cues[1].startNanoseconds == loaded.cues[0].keys[1].timeNanoseconds);
    loaded.put(entity, "translationX", TransformKey(600 * ms, 5, KeyInterpolation.smooth), 500 * ms);
    assert(loaded.pose(scene, 800 * ms)[0].translation[0] == 6.5);
    loaded.erase(0, 600 * ms);
    assert(loaded.cues[0].keys.length == 2);
    auto folder = scratchDirectory("timeline");
    scope (exit) rmdirRecurse(folder);
    auto path = buildPath(folder, "timeline.json");
    write(path, saved);
    auto before = captureFiles([path]);
    write(path, loaded.encode());
    auto history = new EditHistory;
    assert(history.record("Move and delete", before));
    string label, error;
    assert(history.undo(label, error) && readText(path) == saved);
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;
    auto game = buildPath(folder, "project", "game");
    foreach (name; ["prefab", "audio", "cutscene"])
        mkdirRecurse(buildPath(game, name));
    write(buildPath(folder, "project.json"), `{"projectIdentifier":"demo"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"demo","title":"Demo","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],
        "startupDomains":[{"identifier":"world","stepMode":"fixed"}],
        "startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"hero"}]}`);
    auto prefab = buildPath(game, "prefab", "hero.json");
    write(prefab, `{"identifier":"hero","entities":[{"localId":"camera","name":"Camera","components":[
        {"typeIdentifier":"bluelava.scene.transform","properties":{"authority":"gameplay"}}]}]}`);
    write(buildPath(game, "cutscene", timelineId ~ ".json"), saved);
    write(buildPath(game, "audio", "click.wav"), "sound fixture");
    string issue;
    assert(assignTimeline(buildPath(game, "manifest.json"), timelineResource, "world", issue), issue);
    assert(enableManifestAudio(buildPath(game, "manifest.json"), issue), issue);
    auto cooker = new ContentCooker;
    auto report = cooker.cookProject(folder);
    assert(report.ok, report.diagnostics.to!string);
    {
        auto db = WardrobeResourceProvider.open(report.packages[0].databasePath);
        assert(db !is null);
        scope (exit) db.destroy();
        CutsceneDefinition packaged;
        assert(db.loadCutsceneDefinition(timelineId, packaged, error), error);
        auto cues = packaged.segments[0].cues;
        assert(cues[0].keys == timeline.cues[0].keys);
        assert(cues[1].resource == "@audio:click.wav" && cues[1].startNanoseconds == 500 * ms);
        foreach (time; [0, 250, 500, 750, 1000])
            assert(sampleKeys(cues[0].keys, time * ms) == timeline.pose(scene, time * ms)[0].translation[0]);
    }
    remove(prefab);
    foreach (broken; [cooker.validateProject(folder), cooker.cookProject(folder)])
        assert(!broken.ok && broken.diagnostics.to!string.canFind("hero/camera.translationX at 0 ms"));
    scene.nodes[0].localId = "missing";
    auto failure = collectException(loaded.pose(scene, 0));
    assert(failure.msg.canFind("hero/camera.translationX at 0 ms"));
}

unittest
{
    import bluelava.designer.timeline;
    import bluelava.designer.modeling : DomainViewport, EntityTransform;

    static class TimelineViewport : BlackHole!DomainViewport, TimelinePreview
    {
        double x = -1;
        void showPose(size_t row, EntityTransform pose) { x = pose.translation[0]; }
        void clearPose() { x = -1; }
        bool playCue(string resource, ulong duration) { return true; }
        void stopCues() {}
        void tickCues(ulong delta) {}
    }

    string root = scratchDirectory("timeline-panel");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "yard");
    writeBareProject(project, "yard", "Yard");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"yard","startupDomains":[{"identifier":"level"}],
        "startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"yard"}]}`);
    auto path = buildPath(game, "prefab", "yard.json");
    string prefab = `{"identifier":"yard","entities":[{"localId":"dog","name":"Dog","components":[
        {"typeIdentifier":"bluelava.scene.transform","properties":{"authority":"gameplay","translationX":3}}]}]}`;
    write(path, prefab);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto viewport = new TimelineViewport;
    controller.attachViewport(viewport);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    UiEvent selection;
    selection.controlIdentifier = modelerHierarchyIdentifier;
    selection.kind = UiEventKind.collectionSelectionChanged;
    foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        if (ui.items[id].text == "Dog")
            selection.itemId = id;
    controller.onUiEvent(selection);
    void press(string id) { controller.onUiEvent(buttonEvent(tl ~ id)); }
    press("toggle");
    press("put");
    assert(viewport.x == 3, ui.texts[statusIdentifier]);
    ui.texts[tl ~ "time"] = "1000";
    ui.texts[tl ~ "value"] = "9";
    press("put");
    UiEvent scrub;
    scrub.controlIdentifier = tl ~ "scrub";
    scrub.kind = UiEventKind.sliderPreviewChanged;
    scrub.value = 500;
    controller.onUiEvent(scrub);
    assert(viewport.x == 6);
    press("reset");
    assert(viewport.x == -1 && readText(path) == prefab);
    press("startup");
    auto manifest = parseJSON(readText(buildPath(game, "manifest.json")));
    assert(manifest["startupCutscene"]["resource"].str == timelineResource);
    press("undo");
    assert(!("startupCutscene" in parseJSON(readText(buildPath(game, "manifest.json")))));
}

// The timeline names a track by display name and property and saves it by stable ID.
unittest
{
    import bluelava.designer.timeline;
    import bluelava.designer.modeling : DomainViewport, EntityTransform;
    import bluelava.modules.cutscene.api : transformProperties;

    static class TimelineViewport : BlackHole!DomainViewport, TimelinePreview
    {
        double[size_t] y;
        void showPose(size_t row, EntityTransform pose) { y[row] = pose.translation[1]; }
        void clearPose() { y = null; }
        bool playCue(string resource, ulong duration) { return true; }
        void stopCues() {}
        void tickCues(ulong delta) {}
    }

    string root = scratchDirectory("timeline-names");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "trench");
    writeBareProject(project, "trench", "Trench");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"trench","startupDomains":[{"identifier":"level"}],
        "startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"trench"}]}`);
    string prefab = buildPath(game, "prefab", "trench.json");
    write(prefab, `{"identifier":"trench","entities":[
        {"localId":"lanternfish","name":"Lanternfish","components":[
            {"typeIdentifier":"bluelava.scene.transform","properties":{"authority":"gameplay"}}]},
        {"localId":"lanternfish-2","name":"Glow Pearl","components":[
            {"typeIdentifier":"bluelava.scene.transform","properties":{"authority":"gameplay"}}]}]}`);
    string saved = buildPath(game, "cutscene", timelineId ~ ".json");

    FakeUi ui;
    DesignerController controller;
    TimelineViewport viewport;
    void open()
    {
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
            new ProjectCatalog(buildPath(root, "settings.json"), root));
        viewport = new TimelineViewport;
        controller.attachViewport(viewport);
        controller.startup(project);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    }
    void select(string name, size_t skip = 0)
    {
        UiEvent selection;
        selection.controlIdentifier = modelerHierarchyIdentifier;
        selection.kind = UiEventKind.collectionSelectionChanged;
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
            if (ui.items[id].text == name && skip-- == 0)
            {
                selection.itemId = id;
                break;
            }
        assert(selection.itemId != 0, name);
        controller.onUiEvent(selection);
    }
    void press(string id) { controller.onUiEvent(buttonEvent(tl ~ id)); }
    void choose(string property) { press("property." ~ property); }
    void enter(string field, string text)
    {
        ui.texts[tl ~ field] = text;
        UiEvent typed;
        typed.controlIdentifier = tl ~ field;
        typed.kind = UiEventKind.textChanged;
        controller.onUiEvent(typed);
    }
    void rename(string name)
    {
        ui.texts[modelerEntityIdentifier] = name;
        UiEvent done;
        done.controlIdentifier = modelerEntityIdentifier;
        done.kind = UiEventKind.focusLost;
        controller.onUiEvent(done);
    }
    double[] sampled()
    {
        double[] result;
        foreach (value; [0, 500, 1000])
        {
            UiEvent scrub;
            scrub.controlIdentifier = tl ~ "scrub";
            scrub.kind = UiEventKind.sliderPreviewChanged;
            scrub.value = value;
            controller.onUiEvent(scrub);
            assert(viewport.y.length == 1);
            result ~= viewport.y.byValue.front;
        }
        return result;
    }
    void expectTrack(string name)
    {
        assert(ui.texts[tl ~ "tracks"].canFind("   " ~ name ~ " → Position → Y"), ui.texts[tl ~ "tracks"]);
        assert(ui.texts[tl ~ "binding"] == "Stable ID: trench/lanternfish-2.translationY");
        foreach (property; transformProperties)
            assert(ui.toggled[timelineProperty ~ property] == (property == "translationY"));
    }

    open();
    select("Glow Pearl");
    press("toggle");
    choose("translationY");
    expectTrack("Glow Pearl");
    assert(ui.texts[tl ~ "put"] == "Set key at 0 ms");
    enter("value", "6");
    press("put");
    assert(ui.texts[tl ~ "put"] == "Replace key at 0 ms");

    // A typed time stays while other choices change, and going past the end does not lose it.
    enter("time", "6000");
    assert(ui.texts[tl ~ "put"] == "Set key at 6000 ms");
    choose("scaleX");
    choose("translationY");
    press("sound");
    assert(ui.texts[tl ~ "time"] == "6000" && ui.texts[tl ~ "put"] == "Set key at 6000 ms");
    press("go");
    assert(ui.texts[tl ~ "time"] == "6000" && ui.texts[tl ~ "put"] == "Set key at 6000 ms");
    enter("time", "soon");
    assert(ui.texts[tl ~ "put"] == "Set key");
    string before = readText(saved);
    press("put");
    assert(readText(saved) == before && ui.texts[statusIdentifier] == "Enter the time in whole milliseconds.");
    enter("time", "6000");
    enter("value", "-5");
    press("put");
    assert(ui.texts[tl ~ "put"] == "Replace key at 6000 ms");
    assert(sampled() == [6.0, 0.5, -5.0]);
    before = readText(saved);

    // Undo keeps the time shown instead of returning to the first key.
    enter("value", "-7");
    press("put");
    press("undo");
    assert(readText(saved) == before);
    assert(ui.texts[tl ~ "time"] == "6000" && ui.texts[tl ~ "put"] == "Replace key at 6000 ms");

    rename("Abyss Pearl");
    expectTrack("Abyss Pearl");
    press("toggleClose");
    select("Lanternfish");
    rename("Abyss Pearl");

    open();
    select("Abyss Pearl", 1);
    press("toggle");
    choose("translationY");
    expectTrack("Abyss Pearl (lanternfish-2)");
    assert(readText(saved) == before);
    assert(sampled() == [6.0, 0.5, -5.0]);
    size_t moved = viewport.y.byKey.front;
    select("Abyss Pearl");
    assert(ui.texts[tl ~ "tracks"].canFind("Abyss Pearl (lanternfish) → Position → Y"));
    assert(ui.texts[tl ~ "put"] == "Set key at 6000 ms");
    press("track");
    expectTrack("Abyss Pearl (lanternfish-2)");
    assert(viewport.y.byKey.front == moved);
    auto cue = SceneTimeline.decode(readText(saved)).cues[0];
    assert(cue.prefab == "trench" && cue.localId == "lanternfish-2" && cue.keys.length == 2);
}

// Entities that share a display name and a local ID are told apart by prefab.
unittest
{
    import bluelava.designer.timeline;

    CompositionNode entity(string prefab, string localId, string name, string domain = "level")
    {
        CompositionNode node;
        node.kind = CompositionNodeKind.entity;
        node.domainIdentifier = domain;
        node.prefabIdentifier = prefab;
        node.localId = localId;
        node.name = name;
        return node;
    }
    ProjectComposition scene;
    scene.nodes = [entity("reef", "pearl", "Pearl"), entity("cave", "pearl", "Pearl"),
        entity("reef", "fish", "Fish"), entity("reef", "fish", "Fish", "menu")];
    assert(trackEntityLabel(scene, scene.nodes[0]) == "Pearl (reef/pearl)");
    assert(trackEntityLabel(scene, scene.nodes[1]) == "Pearl (cave/pearl)");
    assert(trackEntityLabel(scene, scene.nodes[2]) == "Fish");
    assert(transformPropertyLabel("scaleZ") == "Scale → Z");
}

/// Keeps the Domain Modeler hierarchy the way Sulfur's tree does: removing an item forgets its
/// expansion and selection, and selecting or scrolling to an item in view does not scroll.
private class HierarchyUi : FakeUi
{
    enum size_t viewRows = 8;
    ulong[] order;
    ulong[] chosen;
    bool[ulong] expanded;
    size_t scroll;

    private bool isHierarchy(UiControlHandle control)
    {
        return control == findControl(modelerHierarchyIdentifier);
    }

    ulong[] visibleRows()
    {
        ulong[] rows;
        void add(ulong parent)
        {
            foreach (id; order)
            {
                if (items[id].parentId == parent)
                {
                    rows ~= id;
                    if (expanded.get(id, false))
                    {
                        add(id);
                    }
                }
            }
        }
        add(0);
        return rows;
    }

    string[] visibleTexts()
    {
        string[] texts;
        foreach (id; visibleRows())
        {
            texts ~= items[id].text;
        }
        return texts;
    }

    bool inView(string text)
    {
        auto at = visibleTexts().countUntil(text);
        return at >= 0 && at >= scroll && at < scroll + viewRows;
    }

    string[] chosenTexts()
    {
        string[] texts;
        foreach (id; chosen)
        {
            texts ~= items[id].text;
        }
        return texts;
    }

    override UiStatus insertCollectionItem(UiControlHandle control, const UiCollectionItem item)
    {
        if (isHierarchy(control))
        {
            assert(item.id !in items && (item.parentId == 0 || order.canFind(item.parentId)));
            order ~= item.id;
        }
        return super.insertCollectionItem(control, item);
    }

    override UiStatus removeCollectionItem(UiControlHandle control, ulong itemId)
    {
        import std.algorithm.iteration : filter;
        import std.array : array;

        if (isHierarchy(control))
        {
            order = order.filter!(id => id != itemId).array;
            chosen = chosen.filter!(id => id != itemId).array;
            expanded.remove(itemId);
            size_t rows = visibleRows().length;
            scroll = rows <= viewRows ? 0 : scroll > rows - viewRows ? rows - viewRows : scroll;
        }
        return super.removeCollectionItem(control, itemId);
    }

    override UiStatus moveCollectionItem(UiControlHandle control, ulong itemId, ulong parentId, ulong beforeId)
    {
        import std.algorithm.iteration : filter;
        import std.array : array;

        assert(isHierarchy(control) && items[itemId].parentId == parentId && beforeId == 0);
        order = order.filter!(id => id != itemId).array ~ itemId;
        return UiStatus.success;
    }

    override UiStatus expandCollectionItem(UiControlHandle control, ulong itemId, bool expand)
    {
        if (isHierarchy(control))
        {
            expanded[itemId] = expand;
        }
        return UiStatus.success;
    }

    override UiStatus scrollCollectionToItem(UiControlHandle control, ulong itemId)
    {
        auto at = isHierarchy(control) ? visibleRows().countUntil(itemId) : -1;
        if (at >= 0)
        {
            scroll = at < scroll ? at : at >= scroll + viewRows ? at + 1 - viewRows : scroll;
        }
        return UiStatus.success;
    }

    override UiStatus selectCollectionItem(UiControlHandle control, ulong itemId, bool isSelected)
    {
        import std.algorithm.iteration : filter;
        import std.array : array;

        if (isHierarchy(control))
        {
            chosen = chosen.filter!(id => id != itemId).array;
            if (isSelected)
            {
                chosen ~= itemId;
                return scrollCollectionToItem(control, itemId);
            }
        }
        return super.selectCollectionItem(control, itemId, isSelected);
    }

    override bool isCollectionItemSelected(UiControlHandle control, ulong itemId)
    {
        return isHierarchy(control) && chosen.canFind(itemId);
    }

    override ulong[] collectionSelectedItems(UiControlHandle control)
    {
        return isHierarchy(control) ? chosen.dup : super.collectionSelectedItems(control);
    }
}

unittest
{
    string root = scratchDirectory("clipboard-controls");
    scope (exit) rmdirRecurse(root);
    string path = buildPath(root, "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"column","children":[
        {"kind":"row","identifier":"group","children":[{"kind":"button","identifier":"play",
        "placement":{"width":122},"text":"Go"}]},{"kind":"label","identifier":"title"}]},
        "bindings":[{"controlIdentifier":"play","targetKind":"configuration","settingIdentifier":"game.mode"}],
        "actions":[{"controlIdentifier":"play","kind":"showControl","target":"title"},
        {"controlIdentifier":"play","kind":"hideControl","target":"absent"}],
        "handlers":[{"control":"play","handler":"start"}]}`);
    string error;
    auto source = InterfaceDocument.load(path, error);
    auto clip = source.copyControls([1, 2, 3]);
    assert(clip.roots.length == 2);
    source.setText(2, "Changed after copy");
    string destination = buildPath(root, "destination.json");
    write(destination, `{"identifier":"dest","root":{"kind":"column","identifier":"root"}}`);
    auto screen = InterfaceDocument.load(destination, error);
    foreach (suffix; ["", "-2"])
    {
        assert(screen.pasteControls(clip, 0, error) != size_t.max && error.canFind("absent"), error);
        auto button = screen.findIdentifier("play-copy" ~ suffix);
        assert(screen.text(button) == "Go" && screen.binding(button) == "setting:game.mode");
        assert(screen.nodes[button].parent == screen.findIdentifier("group-copy" ~ suffix));
        auto json = parseJSON(screen.source());
        assert(json["actions"].array[$-1]["target"].str == "title-copy" ~ suffix);
        assert(json["handlers"].array[$-1]["control"].str == "play-copy" ~ suffix);
        assert(json["root"]["children"].array[$-2]["children"][0]["placement"]["width"].integer == 122);
    }
    assert(screen.save(error), error);
    assert(InterfaceDocument.load(destination, error).nodes.length == 7);
    write(destination, `{"identifier":"leaf","root":{"kind":"label"}}`);
    auto leaf = InterfaceDocument.load(destination, error);
    assert(leaf.pasteControls(clip, 0, error) == size_t.max && error.length);
}

unittest
{
    string root = scratchDirectory("clipboard-entities");
    scope (exit) rmdirRecurse(root);
    auto project = buildPath(root, "yard");
    writeBareProject(project, "yard", "Yard");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"yard","startupDomains":[{"identifier":"a"},
        {"identifier":"b"}],"startupInstances":[{"domainIdentifier":"a","prefabIdentifier":"yard"},
        {"domainIdentifier":"b","prefabIdentifier":"other"}]}`);
    write(buildPath(game, "prefab", "yard.json"), `{"identifier":"yard","entities":[
        {"localId":"room","name":"Room","components":[{"typeIdentifier":"bluelava.scene.instance",
        "properties":{"scene":"content://@scene:room.x3d"}}]},
        {"localId":"lamp","name":"Lamp","components":[{"typeIdentifier":"bluelava.scene.mount",
        "properties":{"parent":"Shelf","scene":"content://@scene:lamp.x3d"}}],
        "relationships":[{"name":"bluelava.scene.host","targetLocalId":"room"},
        {"name":"linked","targetLocalId":"peer"}]},
        {"localId":"peer","name":"Peer","scripts":["@script:game"]}]}`);
    string path = buildPath(game, "prefab", "other.json");
    string original = `{"identifier":"other","entities":[{"localId":"target","name":"Target",
        "components":[{"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:two.x3d"}}]}]}`;
    write(path, original);
    auto ui = new HierarchyUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    auto composition = readProjectComposition(project);
    size_t[string] rows;
    foreach (i, node; composition.nodes) rows[node.name] = i;
    string first, error;
    auto lamp = EntityClipboard.capture(composition, [rows["Lamp"]], error);
    assert(!lamp.paste(path, null, first, error) && error.canFind("room") && readText(path) == original);
    assert(lamp.paste(path, "target", first, error) && error.canFind("Shelf") && error.canFind("peer"), error);
    auto placed = parseJSON(readText(path))["entities"][1];
    assert(placed["relationships"][0]["targetLocalId"].str == "target");
    assert(!("parent" in placed["components"][0]["properties"]));
    write(path, original);
    auto group = EntityClipboard.capture(composition, [rows["Room"], rows["Peer"]], error);
    assert(group.entries.length == 3, error);
    controller.viewportPick([rows["Room"], rows["Lamp"], rows["Peer"]], false, false);
    UiEvent menu;
    menu.controlIdentifier = editMenuIdentifier;
    menu.kind = UiEventKind.dropdownAction;
    menu.itemId = editCopyItem;
    controller.onUiEvent(menu);
    controller.viewportSelected(rows["Target"]);
    menu.itemId = editPasteItem;
    controller.onUiEvent(menu);
    auto saved = parseJSON(readText(path))["entities"];
    assert(saved.array.length == 4, readText(path));
    assert(saved[1]["components"][0]["properties"]["scene"].str == "content://@scene:room.x3d");
    assert(saved[2]["relationships"][0]["targetLocalId"].str == "room-copy");
    assert(saved[2]["relationships"][1]["targetLocalId"].str == "peer-copy");
    assert(saved[2]["components"][0]["properties"]["parent"].str == "Shelf");
    assert(saved[3]["scripts"][0].str == "@script:game");
    InputActionState press;
    press.phase = InputActionPhase.pressed;
    press.action = "designer.edit.paste";
    controller.onInputAction(press);
    auto twice = readText(path);
    assert(parseJSON(twice)["entities"][5]["relationships"][0]["targetLocalId"].str == "room-copy-2", twice);
    press.action = "designer.edit.undo";
    controller.onInputAction(press);
    assert(parseJSON(readText(path))["entities"] == saved);
    press.action = "designer.edit.redo";
    controller.onInputAction(press);
    assert(readText(path) == twice);
    assert(readProjectComposition(project).nodes.length > composition.nodes.length);
}

unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.cooking.source_parser : parseUiDefinitionJson, projectThemePath;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;
    string root = scratchDirectory("shared-theme");
    scope (exit) rmdirRecurse(root);
    auto folder = buildPath(root, "demo");
    auto game = buildPath(folder, "project", "game");
    mkdirRecurse(buildPath(game, "ui", "nested"));
    write(buildPath(folder, "project.json"), `{"projectIdentifier":"demo"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"demo","title":"Demo","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["headless"]}`);
    auto menu = buildPath(game, "ui", "menu.json");
    auto pause = buildPath(game, "ui", "nested", "pause.json");
    write(menu, `{"identifier":"menu","root":{"kind":"column","children":[
        {"kind":"button","identifier":"play","text":"Play","padding":7,"style":{"states":[
        {"state":"normal","text":"#00FF00","fontSize":18},{"state":"hovered","background":"#661122"},
        {"state":"focus","focus":"#FFFFFF"},{"state":"pressed","background":"#335577"},
        {"state":"disabled","text":"#999999"}]},
        "skins":[{"appearance":"hovered","resource":"content://@ui:hover.svg"}]}]}}`);
    write(pause, `{"identifier":"pause","root":{"kind":"column","children":[
        {"kind":"button","identifier":"resume","text":"Resume","style":{"states":[{"state":"normal","text":"#FF0000"}]}},
        {"kind":"button","identifier":"quit","text":"Quit","style":{"states":[{"state":"normal","background":"#0000FF"}]}}]}}`);
    write(buildPath(game, "ui", "hover.svg"), `<svg xmlns="http://www.w3.org/2000/svg" width="12" height="12"/>`);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(folder);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    controller.canvasSelected(1);
    ui.texts[themeNameField] = "Ocean";
    controller.onUiEvent(buttonEvent(themePublish));
    auto theme = projectThemePath(menu, "Ocean");
    assert(exists(theme), ui.texts.get(designerProblemIdentifier, "Theme was not created"));
    assert(ui.texts[themeSummary].canFind("Inherited normal fontSize"), ui.texts[themeSummary]);
    foreach (i; 1 .. 6)
    {
        UiEvent ev;
        ev.kind = UiEventKind.dropdownSelectionChanged;
        ev.controlIdentifier = buttonStatePreview;
        ev.itemId = i;
        controller.onUiEvent(ev);
    }
    assert(controller.undo() && !exists(theme));
    assert(controller.redo() && exists(theme));
    string error;
    auto other = InterfaceDocument.load(pause, error);
    other.applyTheme(1, "Ocean", "", false);
    other.applyTheme(2, "Ocean", "Danger", true);
    assert(other.save(error), error);
    assert(other.appearanceSummary(1).canFind("Local normal text"));
    assert(other.appearanceSummary(2).canFind("Inherited normal background"));
    auto cooker = new ContentCooker;
    void verify(double size)
    {
        auto report = cooker.cookProject(folder);
        assert(report.ok, report.diagnostics.to!string);
        auto db = WardrobeResourceProvider.open(report.packages[0].databasePath);
        scope (exit) db.destroy();
        foreach (path; [menu, pause])
        {
            UiDefinition preview, cooked;
            assert(parseUiDefinitionJson(readText(path), "", preview, error, path), error);
            assert(db.loadUiDefinition(preview.identifier, cooked, error), error);
            auto button = cooked.root.children[0];
            assert(button.style.states == preview.root.children[0].style.states);
            assert(button.padding == 7 && button.style.states.length == 5 && button.style.states[0].fontSize == size);
            assert(button.skins.length == 1 && button.skins[0].appearance == UiArtworkAppearance.hovered);
            if (size == 24) assert(button.style.states[0].paddingX == 12 && button.style.states[0].paddingY == 6);
            if (path == pause)
            {
                assert(button.style.states[0].text.r == 1);
                assert(cooked.root.children[1].style.states[0].background.b == 1);
                assert(cooked.root.children[1].style.states[0].text.g == 1);
            }
            else assert(button.style.states[0].text.g == 1);
        }
    }
    verify(18);
    auto original = readText(pause);
    auto doc = InterfaceDocument.load(menu, error);
    Typography value;
    value.size = 24;
    assert(doc.setTypography(1, value, error), error);
    assert(doc.setStylePadding(1, "12", "6"));
    doc.applyTheme(1, "Ocean", "", true);
    assert(doc.save(error), error);
    verify(24);
    assert(readText(pause) == original);
    other.resetAppearance(1);
    assert(other.save(error), error);
    UiDefinition reset;
    assert(parseUiDefinitionJson(readText(pause), "", reset, error, pause), error);
    assert(reset.root.children[0].style.states[0].text.g == 1);
    assert(!parseUiDefinitionJson(readText(pause).replace("Ocean", "../outside"), "", reset, error, pause));
}

// Both input surfaces must see the same set, including range events from the native tree.
unittest
{
    static final class GroupCanvas : InterfaceCanvas
    {
        size_t[] rows;
        size_t active;
        void setListener(InterfaceCanvasListener listener) {}
        void show(InterfaceDocument document, size_t selected, bool hidden, size_t preview, size_t[] selection)
        {
            rows = selection.dup;
            active = selected;
        }
        void setVisible(bool value) {}
        void previewMotion(bool value) {}
        bool cancelDrag() { return false; }
        bool controlBounds(size_t row, out double x, out double y, out double w, out double h) { return false; }
    }
    static final class GroupUi : FakeUi
    {
        override UiStatus selectCollectionItem(UiControlHandle control, ulong id, bool state)
        {
            if (nameOf(control) == designerTreeIdentifier)
            {
                if (state && !selected.canFind(id)) selected ~= id;
                if (!state)
                {
                    import std.algorithm.mutation : remove;
                    selected = selected.remove!(item => item == id);
                }
            }
            return super.selectCollectionItem(control, id, state);
        }
    }
    auto root = scratchDirectory("control-group");
    scope (exit) rmdirRecurse(root);
    auto project = buildPath(root, "demo");
    writeBareProject(project, "demo", "Demo");
    auto folder = buildPath(project, "project", "game", "ui");
    mkdirRecurse(folder);
    auto path = buildPath(folder, "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"column","identifier":"screen","children":[
        {"kind":"row","identifier":"panel","placement":{"absolute":true,"x":15,"y":30},"children":[
            {"kind":"label","identifier":"a","text":"One","placement":{"absolute":true,"x":2,"y":5}}]},
        {"kind":"button","identifier":"b","text":"Two","visible":false,
            "placement":{"absolute":true,"x":40,"y":10}},
        {"kind":"label","identifier":"flow","text":"Three","enabled":false}]},
        "actions":[{"controlIdentifier":"b","kind":"showControl","target":"a"}]}`);
    auto ui = new GroupUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto canvas = new GroupCanvas();
    controller.attachCanvas(canvas);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    controller.canvasSelected(2);
    controller.canvasSelected(3, false, true);
    assert(canvas.rows == [2, 3] && canvas.active == 3);
    assert(ui.selected.canFind(500003UL) && ui.selected.canFind(500004UL));
    assert(ui.texts[designerSelectionIdentifier].canFind("Mixed text"));
    assert(!ui.visible[designerVisibleIdentifier]);
    assert(ui.dropdownChoice[groupVisible] == 1 && ui.dropdownChoice[groupEnabled] == 2);
    controller.canvasSelected(3, true);
    assert(canvas.rows == [2] && ui.selected == [500003UL]);
    controller.canvasSelected(2, true);
    assert(!canvas.rows.length && !ui.selected.length);
    assert(!ui.visible[designerVisibleIdentifier]);
    void range(size_t first, size_t last)
    {
        ui.selected = null;
        foreach (i; first .. last + 1) ui.selected ~= 500001UL + i;
        UiEvent event;
        event.kind = UiEventKind.collectionSelectionChanged;
        event.controlIdentifier = designerTreeIdentifier;
        event.itemId = ui.selected[$-1];
        controller.onUiEvent(event);
        assert(canvas.rows.length == last - first + 1 && canvas.active == last);
    }
    void key(string name)
    {
        InputActionState action;
        action.action = name;
        action.phase = InputActionPhase.pressed;
        controller.onInputAction(action);
    }
    void roundTrip(string before)
    {
        string after = readText(path);
        assert(after != before);
        key("designer.edit.undo");
        assert(readText(path) == before);
        key("designer.edit.redo");
        assert(readText(path) == after);
        string error;
        auto reopened = InterfaceDocument.load(path, error);
        assert(reopened !is null && reopened.source() == controller.openInterface().source(), error);
    }
    range(1, 4);
    string before = readText(path);
    controller.canvasMove(1, 20, 18);
    auto doc = controller.openInterface();
    assert(doc.controlLayout(3).x == 45 && doc.controlLayout(3).y == -2);
    assert(doc.controlLayout(2).x == 2 && doc.controlLayout(2).y == 5 && !doc.isAbsolute(4));
    assert(canvas.rows == [1, 2, 3, 4]);
    roundTrip(before);
    assert(canvas.rows == [1, 2, 3, 4]);
    range(2, 4);
    assert(ui.dropdownChoice[groupEnabled] == 1);
    before = readText(path);
    UiEvent change;
    change.kind = UiEventKind.dropdownSelectionChanged;
    change.controlIdentifier = groupEnabled;
    change.itemId = 3;
    controller.onUiEvent(change);
    doc = controller.openInterface();
    foreach (row; 2 .. 5) assert(!doc.controlFlag(row, "enabled"));
    assert(doc.text(2) == "One" && doc.text(3) == "Two" && doc.nodes[3].hidden);
    roundTrip(before);
    range(2, 4);
    before = readText(path);
    ui.texts[designerTextField] = "Shared";
    change.kind = UiEventKind.focusLost;
    change.controlIdentifier = designerTextField;
    controller.onUiEvent(change);
    foreach (row; 2 .. 5) assert(controller.openInterface().text(row) == "Shared");
    roundTrip(before);
    range(1, 3);
    before = readText(path);
    key("designer.canvas.duplicate");
    doc = controller.openInterface();
    assert(doc.nodes.length == 8 && canvas.rows.length == 2);
    auto copied = doc.findIdentifier("b-copy");
    assert(doc.buttonAction(copied).target == "a-copy");
    roundTrip(before);
    controller.canvasSelected(controller.openInterface().findIdentifier("panel-copy"));
    controller.canvasSelected(controller.openInterface().findIdentifier("a-copy"), true);
    controller.canvasSelected(controller.openInterface().findIdentifier("b-copy"), true);
    before = readText(path);
    key("designer.canvas.delete");
    assert(controller.openInterface().nodes.length == 5);
    roundTrip(before);
    range(2, 3);
    before = readText(path);
    key("designer.canvas.move-up");
    doc = controller.openInterface();
    assert(canvas.rows.canFind(doc.findIdentifier("a")) && canvas.rows.canFind(doc.findIdentifier("b")));
    key("designer.edit.undo");
    assert(readText(path) == before && canvas.rows.canFind(size_t(2)) && canvas.rows.canFind(size_t(3)));
    range(3, 4);
    before = readText(path);
    key("designer.canvas.move-up");
    assert(controller.openInterface().nodes[1].identifier == "b");
    assert(controller.openInterface().nodes[2].identifier == "flow");
    roundTrip(before);
    key("designer.canvas.clear");
    assert(!canvas.rows.length && !ui.selected.length);
}

unittest
{
    string root = scratchDirectory("appearance");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "room");
    writeBareProject(project, "room", "Room");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"room","startupDomains":[{"identifier":"world"}],
        "startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"room"}]}`);
    string path = buildPath(game, "prefab", "room.json");
    string original = `{"identifier":"room","entities":[{"localId":"room","name":"Room","components":[
        {"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:room.x3d"}}]},
        {"localId":"sun","name":"Sun","components":[{"typeIdentifier":"bluelava.scene.mount",
        "properties":{"scene":"content://@scene:designer/directional-light.x3d"}}]}]}`;
    write(path, original);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    void select(string name)
    {
        auto projectData = readProjectComposition(project);
        foreach (i, node; projectData.nodes)
            if (node.kind == CompositionNodeKind.entity && node.name == name)
            {
                controller.viewportSelected(i);
                return;
            }
        assert(false);
    }
    string field(string type, string key)
    {
        foreach (i, property; componentProperties(type, JSONValue.init, false))
            if (property.key == key) return DesignerController.propertyFieldIdentifier(i);
        assert(false, key);
    }
    select("Room");
    assert(readText(path) == original && !ui.visible[editEffects]);
    pickAttachment(controller, ui, "Fog and post-processing");
    assert(ui.visible[editEffects]);
    UiEvent change;
    change.controlIdentifier = field(effectsType, "fogMode");
    assert(ui.created[change.controlIdentifier].kind == UiControlKind.dropdown);
    change.kind = UiEventKind.dropdownSelectionChanged;
    change.itemId = 4;
    controller.onUiEvent(change);
    auto saved = readText(path);
    assert(parseJSON(saved)["entities"][0]["components"][1]["properties"]["fogMode"].str == "exponential", saved);
    change.kind = UiEventKind.focusLost;
    change.controlIdentifier = field(effectsType, "occlusionSamples");
    ui.texts[change.controlIdentifier] = "3.5";
    controller.onUiEvent(change);
    assert(readText(path) == saved);
    ui.texts[change.controlIdentifier] = "12";
    controller.onUiEvent(change);
    auto updated = readText(path);
    assert(parseJSON(updated)["entities"][0]["components"][1]["properties"]["occlusionSamples"].integer == 12);
    InputActionState action;
    action.phase = InputActionPhase.pressed;
    action.action = "designer.edit.undo";
    controller.onInputAction(action);
    assert(readText(path) == saved);
    action.action = "designer.edit.redo";
    controller.onInputAction(action);
    assert(readText(path) == updated);
    select("Sun");
    assert(!ui.visible[editLight]);
    pickAttachment(controller, ui, "Light settings");
    assert(ui.visible[editLight]);
    change.controlIdentifier = field(lightType, "lightType");
    change.kind = UiEventKind.dropdownSelectionChanged;
    change.itemId = 3;
    controller.onUiEvent(change);
    auto reopened = readProjectComposition(project);
    bool found;
    foreach (node; reopened.nodes)
        if (node.name == lightType)
        {
            assert(node.properties["lightType"].str == "spot");
            found = true;
        }
    assert(found);
    foreach (invalid; [`{"innerCone":1,"outerCone":0.5}`, `{"directionZ":0}`, `{"red":2}`])
        assert(appearanceProblem(lightType, parseJSON(invalid)).length);
    foreach (invalid; [`{"visibilityRange":0}`, `{"bloomSpread":8}`, `{"occlusionSamples":33}`])
        assert(appearanceProblem(effectsType, parseJSON(invalid)).length);
}

// Edits keep the hierarchy's expanded branches, scroll position and selection, and new objects come
// into view with the least scrolling.
unittest
{
    string root = scratchDirectory("hierarchy");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "trench"), game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(project, "project.json"), `{"projectIdentifier":"trench","sourceRoot":"project"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"trench","version":"1","title":"Trench",
        "startupDomains":[{"identifier":"deep","name":"Deep"}],"startupInstances":[
        {"domainIdentifier":"deep","prefabIdentifier":"cave"},{"domainIdentifier":"deep","prefabIdentifier":"reef"},
        {"domainIdentifier":"deep","prefabIdentifier":"cave"}]}`);
    foreach (prefab; ["cave", "reef"])
    {
        string entities;
        foreach (index; 1 .. 7)
        {
            entities ~= (index == 1 ? "" : ",") ~ `{"localId":"e` ~ index.to!string ~ `","name":"` ~ prefab ~ " " ~
                index.to!string ~ `","components":[{"typeIdentifier":"bluelava.scene.transform","properties":{}}]}`;
        }
        write(buildPath(game, "prefab", prefab ~ ".json"),
            `{"identifier":"` ~ prefab ~ `","entities":[` ~ entities ~ `]}`);
    }
    auto ui = new HierarchyUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));

    ulong row(string text, size_t occurrence = 0)
    {
        foreach (id; ui.visibleRows())
        {
            if (ui.items[id].text == text && occurrence-- == 0)
            {
                return id;
            }
        }
        assert(false, "No visible row " ~ text ~ " in " ~ ui.visibleTexts().to!string);
    }
    void send(UiEventKind kind, ulong id, bool selected = false)
    {
        UiEvent event;
        event.kind = kind;
        event.control = ui.findControl(modelerHierarchyIdentifier);
        event.controlIdentifier = modelerHierarchyIdentifier;
        event.itemId = id;
        event.flag = selected;
        controller.onUiEvent(event);
    }
    void toggle(ulong id)
    {
        bool expand = !ui.expanded.get(id, false);
        ui.expanded[id] = expand;
        send(expand ? UiEventKind.collectionExpanded : UiEventKind.collectionCollapsed, id);
    }
    // As in Sulfur's tree with multiple selection, a click toggles the row.
    void click(ulong id)
    {
        bool select = !ui.chosen.canFind(id);
        cast(void) ui.selectCollectionItem(ui.findControl(modelerHierarchyIdentifier), id, select);
        send(UiEventKind.collectionSelectionChanged, id, select);
    }
    void assertActive(string text)
    {
        assert(ui.chosenTexts() == [text], ui.chosenTexts().to!string);
        assert(ui.texts[modelerSelectionIdentifier] == text, ui.texts[modelerSelectionIdentifier]);
    }

    assertActive("Manifest: Trench");
    toggle(row("Manifest: Trench"));
    toggle(row("Domain: Deep"));
    toggle(row("Prefab: cave", 1));
    toggle(row("Prefab: reef"));
    assertActive("Manifest: Trench");
    assert(ui.visibleTexts() == ["Manifest: Trench", "Domain: Deep", "Prefab: cave", "Prefab: reef", "reef 1",
        "reef 2", "reef 3", "reef 4", "reef 5", "reef 6", "Prefab: cave", "cave 1", "cave 2", "cave 3", "cave 4",
        "cave 5", "cave 6"]);

    // The copy comes after its original, in view already.
    ui.scroll = 3;
    click(row("reef 5"));
    ulong secondCave = row("Prefab: cave", 1);
    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    assertActive("reef 5 copy");
    assert(ui.visibleTexts()[9 .. 12] == ["reef 5 copy", "reef 6", "Prefab: cave"], ui.visibleTexts().to!string);
    assert(row("Prefab: cave", 1) == secondCave && ui.scroll == 3 && ui.inView("reef 5 copy"));

    // An edit in a prefab placed twice stays in the placement it was made in.
    ui.scroll = 10;
    click(row("cave 6"));
    assert(ui.chosenTexts() == ["reef 5 copy", "cave 6"]);
    ui.chosen = [row("cave 6")];
    send(UiEventKind.collectionSelectionChanged, row("cave 6"), true);
    assertActive("cave 6");
    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    assertActive("cave 6 copy");
    assert(ui.items[ui.chosen[0]].parentId == secondCave && ui.scroll == 11);
    assert(ui.visibleTexts().canFind("reef 1") && ui.visibleTexts()[2 .. 4] == ["Prefab: cave", "Prefab: reef"]);

    // A new component is selected under its entity, and both are in view.
    pickAttachment(controller, ui, "Audio source");
    assertActive("audio.source");
    assert(ui.inView("audio.source") && ui.inView("cave 6 copy"));

    // Undo selects the entity that lost the component, then the neighbor of the entity that is gone.
    assert(controller.undo());
    assertActive("cave 6 copy");
    assert(controller.undo());
    assertActive("cave 6");
    assert(ui.items[ui.chosen[0]].parentId == secondCave);

    // An edit while the selection is scrolled out of view does not scroll.
    ui.scroll = 2;
    ui.texts[modelerEntityIdentifier] = "Glow Pearl";
    controller.onUiEvent(buttonEvent(modelerEntityIdentifier));
    assertActive("Glow Pearl");
    assert(controller.undo() && ui.scroll == 2);
    assertActive("cave 6");

    // Delete selects the entity next to the deleted one, and a click keeps the only selected row.
    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assertActive("cave 5");
    assert(controller.undo());
    assert(ui.visibleTexts()[$ - 2 .. $] == ["cave 5", "cave 6"]);
    click(row("cave 5"));
    assertActive("cave 5");

    // Expanding keeps the selection. Collapsing over the selection takes it.
    toggle(row("cave 5"));
    assertActive("cave 5");
    toggle(row("cave 4"));
    assertActive("cave 5");
    toggle(row("Prefab: reef"));
    assertActive("cave 5");
    toggle(row("Prefab: cave", 1));
    assertActive("Prefab: cave");
    assert(ui.chosen == [row("Prefab: cave", 1)]);

    // With nothing selected, the expanded row fills the inspector.
    controller.viewportSelected(size_t.max);
    assert(ui.chosen.length == 0);
    toggle(row("Prefab: reef"));
    assertActive("Prefab: reef");
}

// The game camera preview keeps the window's proportions inside any viewport, below its caption.
unittest
{
    import bluelava.designer.modeling : GameFrame, fitGameFrame, gameFrameCaptionHeight, gameFrames;

    foreach (frame; gameFrames(1280, 720))
    {
        foreach (size; [[900, 600], [400, 900], [1600, 300]])
        {
            auto area = fitGameFrame(frame, size[0], size[1]);
            assert(area.x >= 0 && area.x + area.width <= size[0], frame.name);
            assert(area.y >= gameFrameCaptionHeight && area.y + area.height <= size[1], frame.name);
            // Rounding to whole pixels moves each edge by at most half a pixel.
            assert(abs(cast(double) area.width * frame.height - cast(double) area.height * frame.width) <=
                (frame.width + frame.height) / 2.0, frame.name);
            assert(area.width >= size[0] - 17 || area.height >= size[1] - gameFrameCaptionHeight - 9, frame.name);
        }
    }
    assert(!GameFrame.init.shown());
    auto tiny = fitGameFrame(GameFrame("16:9", 16, 9), 2, 2);
    assert(tiny.width >= 1 && tiny.height >= 1);
}

// The Domain Modeler previews the game's camera in the project's window shape or another one, and goes back
// to the editor view without changing the project (issue #228).
unittest
{
    import bluelava.designer.modeling : DomainViewport, GameFrame, ViewportCommand;

    static final class FramedViewport : BlackHole!DomainViewport
    {
        GameFrame frame;
        size_t framed;

        override void showGameFrame(GameFrame next)
        {
            frame = next;
        }

        override void frameSelection()
        {
            assert(!frame.shown(), "Frame works on the editor view");
            ++framed;
        }
    }

    string root = scratchDirectory("modeler-game-camera");
    scope (exit) rmdirRecurse(root);
    string wide = buildPath(root, "wide");
    string plain = buildPath(root, "plain");
    writeBareProject(wide, "wide", "Wide");
    writeBareProject(plain, "plain", "Plain");
    string configuration = buildPath(wide, "project", "game", "configuration");
    mkdirRecurse(configuration);
    write(buildPath(configuration, "game-defaults.json"), `{"scopeLevel": "gameDeveloper",
        "sourceIdentifier": "wide", "entries": {"window.width": 1024, "window.height": 768}}`);
    write(buildPath(configuration, "server.json"), `{"scopeLevel": "deployment",
        "sourceIdentifier": "server", "entries": {"window.width": 640, "window.height": 480}}`);
    uint width, height;
    readGameWindowSize(wide, width, height);
    assert(width == 1024 && height == 768);
    readGameWindowSize(plain, width, height);
    assert(width == 1280 && height == 720);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto viewport = new FramedViewport;
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.attachViewport(viewport);
    controller.startup(wide);
    string saved = readText(buildPath(wide, "project.json"));
    assert(ui.dropdownLabels[modelerGameFrameIdentifier][0] == "Game 1024 x 768");
    assert(!viewport.frame.shown() && ui.texts[modelerGameCameraIdentifier] == "Game camera");

    controller.onUiEvent(buttonEvent(modelerGameCameraIdentifier));
    assert(viewport.frame.width == 1024 && viewport.frame.height == 768);
    assert(ui.texts[modelerGameCameraIdentifier] == "Editor view");
    UiEvent shape;
    shape.kind = UiEventKind.dropdownSelectionChanged;
    shape.controlIdentifier = modelerGameFrameIdentifier;
    shape.itemId = 2;
    controller.onUiEvent(shape);
    assert(viewport.frame == GameFrame("16:9", 16, 9));
    controller.onUiEvent(buttonEvent(modelerGameCameraIdentifier));
    assert(!viewport.frame.shown() && ui.texts[modelerGameCameraIdentifier] == "Game camera");

    // Choosing a window shape shows it, and everything that moves the editor camera leaves the preview.
    controller.onUiEvent(shape);
    assert(viewport.frame.shown());
    controller.viewportCommand(ViewportCommand.reloadScene);
    assert(viewport.frame.shown(), "a changed scene file keeps the preview");
    controller.onUiEvent(buttonEvent(modelerFrameIdentifier));
    assert(!viewport.frame.shown() && viewport.framed == 1);
    controller.onUiEvent(shape);
    UiEvent slide;
    slide.kind = UiEventKind.sliderPreviewChanged;
    slide.controlIdentifier = modelerDimensionIdentifier;
    slide.value = 50;
    controller.onUiEvent(slide);
    assert(!viewport.frame.shown());
    assert(readText(buildPath(wide, "project.json")) == saved && !controller.undo());

    // Another project starts in the editor view with its own window.
    controller.onUiEvent(shape);
    controller.startup(plain);
    assert(!viewport.frame.shown());
    assert(ui.dropdownLabels[modelerGameFrameIdentifier][0] == "Game 1280 x 720");
}

// Script Editor: suggestions, argument hints, definitions and search in a new project. Nothing changes the
// project's permissions, and no project code runs.
unittest
{
    import bluelava.modules.input.api : InputActionDefinition, InputCapability, InputFailure, InputOwnerId,
        InputStatus;

    final class FakeInput : BlackHole!InputCapability
    {
        InputActionDefinition[string] registeredActions;
        bool[string] active;

        override InputStatus registerAction(const InputActionDefinition action, out InputFailure)
        {
            registeredActions[action.identifier] = action;
            return InputStatus.success;
        }

        override InputStatus activateContext(string contextIdentifier, InputOwnerId = InputOwnerId.init)
        {
            active[contextIdentifier] = true;
            return InputStatus.success;
        }

        override InputStatus deactivateContext(string contextIdentifier, InputOwnerId = InputOwnerId.init)
        {
            active[contextIdentifier] = false;
            return InputStatus.success;
        }
    }

    string root = scratchDirectory("script-assist");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    string created;
    string error;
    assert(projects.createProject("Reef", null, null, created, error), error);
    string folder = buildPath(created, "project", "game", "script");
    mkdirRecurse(folder);
    string main = buildPath(folder, "main.js");
    write(main, "function startDive() {\n    surface(3);\n}\n");
    write(buildPath(folder, "helpers.js"), "// helpers\nexport function surface(speed) {\n}\n");
    // Any run of this file would leave a trace.
    string trace = buildPath(root, "ran");
    write(buildPath(folder, "trap.py"), "open('" ~ trace.replace("\\", "/") ~ "', 'w')\ndef surface_trap():\n    pass\n");

    auto ui = new FakeUi();
    auto input = new FakeInput();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(created);
    controller.attachEditKeys(input);
    scope (exit) controller.detachEditKeys();

    UiEvent opened;
    opened.kind = UiEventKind.collectionActivated;
    opened.controlIdentifier = scriptListIdentifier;
    foreach (id, item; ui.items)
    {
        if (item.text.canFind("main.js"))
        {
            opened.itemId = id;
        }
    }
    controller.onUiEvent(opened);

    void type(string marked)
    {
        size_t caret = marked.indexOf('|');
        ui.texts[scriptEditorIdentifier] = marked[0 .. caret] ~ marked[caret + 1 .. $];
        ui.textSelections[scriptEditorIdentifier] = [caret, caret];
        UiEvent event;
        event.kind = UiEventKind.textChanged;
        event.controlIdentifier = scriptEditorIdentifier;
        controller.onUiEvent(event);
        event.kind = UiEventKind.textSelectionChanged;
        event.selectionAnchor = event.selectionCaret = caret;
        controller.onUiEvent(event);
    }

    string[] listed(string identifier)
    {
        string[] labels;
        foreach (id; ui.itemsByControl.get(identifier, null))
        {
            labels ~= ui.items[id].text;
        }
        return labels;
    }

    void choose(string identifier, string text)
    {
        UiEvent event;
        event.kind = UiEventKind.collectionActivated;
        event.controlIdentifier = identifier;
        foreach (id; ui.itemsByControl[identifier])
        {
            event.itemId = event.itemId == 0 && ui.items[id].text.canFind(text) ? id : event.itemId;
        }
        assert(event.itemId != 0, text);
        controller.onUiEvent(event);
    }

    string selectedLine()
    {
        auto range = ui.textSelections[scriptEditorIdentifier];
        return ui.texts[scriptEditorIdentifier][range[0] .. range[1]];
    }

    // Register the handler, then complete an engine call in it.
    ui.texts[scriptHandlerNameIdentifier] = "startDive";
    controller.onUiEvent(buttonEvent(scriptHandlerRegisterIdentifier));
    assert(ui.enabled[scriptHandlerDefinitionIdentifier]);
    string[string] before;
    foreach (file; dirEntries(buildPath(created, "project"), "*.json", SpanMode.depth))
    {
        before[file.name] = readText(file.name);
    }

    type("function startDive() {\n    bluelava.physics_torq|\n}\n");
    assert(listed(scriptSuggestionsIdentifier).length == 1);
    assert(listed(scriptSuggestionsIdentifier)[0].canFind("physics_torque [needs physics] (domain, entity, x, y, z)"), listed(scriptSuggestionsIdentifier)[0]);
    choose(scriptSuggestionsIdentifier, "physics_torque");
    assert(ui.texts[scriptEditorIdentifier] == "function startDive() {\n    bluelava.physics_torque()\n}\n");
    assert(ui.focused == scriptEditorIdentifier && ui.enabled[scriptSaveIdentifier]);
    string hint = ui.texts[scriptHintIdentifier];
    assert(hint.canFind("Argument 1: domain: integer") && hint.canFind("This script does not request physics."), hint);
    assert(listed(scriptSuggestionsIdentifier).length == 0);
    type("function startDive() {\n    bluelava.ui_set_text(|)\n}\n");
    assert(ui.texts[scriptHintIdentifier].canFind("Needs the ui API. Requested"), ui.texts[scriptHintIdentifier]);

    void press(string action)
    {
        InputActionState state;
        state.phase = InputActionPhase.pressed;
        state.action = action;
        controller.onInputAction(state);
    }

    // The keys work only while the Script page is shown.
    type("function startDive() {\n    surf|\n}\n");
    assert(!input.active.get("designer.script", false));
    press("designer.script.complete");
    assert(!ui.texts[scriptEditorIdentifier].canFind("surface("));
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));
    assert(input.active.get("designer.script", false));
    assert(input.registeredActions["designer.script.complete"].allowDuringTextInput);
    press("designer.script.complete");
    assert(ui.texts[scriptEditorIdentifier].canFind("    surface()\n"), ui.texts[scriptEditorIdentifier]);
    assert(ui.texts[scriptHintIdentifier].canFind("Argument 1: speed"));

    // Unsaved edits keep another file from opening. After saving, F12 opens the definition.
    press("designer.script.definition");
    assert(ui.texts[scriptEditorIdentifier].canFind("startDive"));
    type("function startDive() {\n    surf|ace(4);\n}\n");
    press("designer.script.definition");
    assert(ui.texts[statusIdentifier].canFind("unsaved"), ui.texts[statusIdentifier]);
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));
    press("designer.script.definition");
    assert(ui.texts[statusIdentifier].canFind("script/helpers.js:2"), ui.texts[statusIdentifier]);
    assert(selectedLine() == "export function surface(speed) {");

    // Find in project lists the definition and the caller by file and line, and a result opens its line.
    type("// helpers\nexport function surf|ace(speed) {\n}\n");
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));
    controller.onUiEvent(buttonEvent(scriptUsesIdentifier));
    assert(listed(scriptSearchListIdentifier) == ["helpers.js:2  export function surface(speed) {",
        "main.js:2  surface(4);", "trap.py:2  def surface_trap():"]);
    assert(ui.texts[scriptSearchStatusIdentifier] == "3 lines in 3 files.");
    choose(scriptSearchListIdentifier, "main.js:2");
    assert(selectedLine() == "    surface(4);");

    // The registered handler leads to its function. A new function is found after saving.
    ui.dropdownChoice[scriptHandlerListIdentifier] = 1;
    controller.onUiEvent(buttonEvent(scriptHandlerDefinitionIdentifier));
    assert(selectedLine() == "function startDive() {");
    type("function startDive() {\n    surface(3);\n}\nfunction brandNew(depth) {\n}\n|");
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));
    choose(scriptSearchListIdentifier, "helpers.js:2");
    type("// helpers\nexport function surface(speed) {\n    brandN|\n}\n");
    assert(listed(scriptSuggestionsIdentifier).length == 1);
    choose(scriptSuggestionsIdentifier, "brandNew(depth)");
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));
    controller.onUiEvent(buttonEvent(scriptDefinitionIdentifier));
    assert(ui.texts[statusIdentifier].canFind("brandNew"), ui.texts[statusIdentifier]);

    type("nothingHere|");
    press("designer.script.definition");
    assert(ui.texts[statusIdentifier].canFind("No project function is called nothingHere"));

    foreach (path, text; before)
    {
        assert(readText(path) == text, path);
    }
    assert(!exists(trace));
}

unittest
{
    import bluelava.designer.modeling : DomainViewport, NavigationPainter, NavigationOverlay;
    import bluelava.modules.scene.entity_api : SceneNavigationComponent;
    import bluelava.core.navigation : Navigation;
    import bluelava.core.prefab_model : Prefab;
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;

    static final class View : BlackHole!DomainViewport, NavigationPainter
    {
        NavigationOverlay overlay;
        void navigation(NavigationOverlay value) { overlay = value; }
    }

    string root = scratchDirectory("navigation");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "yard");
    writeBareProject(project, "yard", "Yard");
    auto game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"yard","title":"Yard","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],
        "startupDomains":[{"identifier":"level","stepMode":"fixed"}],
        "startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"yard"}]}`);
    auto file = buildPath(game, "prefab", "yard.json");
    write(file, `{"identifier":"yard","entities":[{"localId":"floor","name":"Floor","components":[
        {"typeIdentifier":"bluelava.scene.mount","properties":{"scene":"content://@scene:floor.x3d"}},
        {"typeIdentifier":"bluelava.scene.transform","properties":{"translationX":3}}]}]}`);
    mkdirRecurse(buildPath(game, "scene"));
    write(buildPath(game, "scene", "floor.x3d"), `<X3D profile="Interchange" version="3.3"><Scene><Shape><Box size="10 1 10"/></Shape></Scene></X3D>`);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto viewport = new View;
    controller.attachViewport(viewport);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    UiEvent selection;
    selection.controlIdentifier = modelerHierarchyIdentifier;
    selection.kind = UiEventKind.collectionSelectionChanged;
    foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        if (ui.items[id].text == "Floor") selection.itemId = id;
    controller.onUiEvent(selection);
    void press(string action) { controller.onUiEvent(buttonEvent(navPrefix ~ action)); }
    press("toggle");
    assert(viewport.overlay !is null);
    ui.texts[navPrefix ~ "basis"] = "xyz";
    ui.texts[navPrefix ~ "unitMeters"] = "0.5";
    viewport.overlay.stroke([-4,-3], [4,3]);
    press("Block");
    viewport.overlay.stroke([0,-3], [0,3]);
    press("Walk");
    viewport.overlay.stroke([0,0], [0,0]);
    press("Ceiling");
    viewport.overlay.stroke([0,0], [0,0]);
    press("Start");
    viewport.overlay.stroke([-2,0], [-2,0]);
    press("End");
    viewport.overlay.stroke([2,0], [2,0]);
    assert(!viewport.overlay.cooked);
    press("Cook & save");
    assert(viewport.overlay !is null && viewport.overlay.route.status == "ok", ui.texts[navPrefix ~ "status"]);
    auto preview = viewport.overlay.route.waypoints;
    assert(preview.length == 5);
    press("toggle");
    press("toggle");
    assert(viewport.overlay.route.waypoints == preview);
    ui.texts[navPrefix ~ "radius"] = "0.6";
    press("Cook & save");
    assert(viewport.overlay.route.status == "unreachable", ui.texts[navPrefix ~ "status"]);
    press("Link");
    viewport.overlay.stroke([-2,0], [2,0]);
    assert(!viewport.overlay.cooked && !viewport.overlay.route.waypoints.length);
    auto grid = viewport.overlay.grid;
    assert(grid.path(grid.start, grid.goal, 0.6, 1).waypoints.length == 2);
    assert(grid.path(grid.goal, grid.start, 0.6, 1).status == "unreachable");
    press("Undo stroke");
    press("Cook & save");
    press("toggle");
    write(buildPath(game, "scene", "floor.x3d"), readText(buildPath(game, "scene", "floor.x3d")).replace("10 1 10", "9 1 9"));
    press("toggle");
    assert(!viewport.overlay.cooked && !viewport.overlay.route.waypoints.length);
    press("Cook & save");
    auto report = (new ContentCooker).cookProject(project);
    assert(report.ok, report.diagnostics.to!string);
    auto db = WardrobeResourceProvider.open(report.packages[0].databasePath);
    assert(db !is null);
    scope (exit) db.destroy();
    Prefab prefab;
    string error;
    assert(db.loadPrefab("yard", prefab, error), error);
    auto surface = prefab.entities[0].components[2].properties[0].value.stringValue;
    assert(!surface.canFind("strokes"));
    auto cooked = Navigation.load(surface);
    assert(cooked.basis == "xyz" && cooked.unitMeters == 0.5);
    auto weighted = Navigation.paint(parseJSON(`{"basis":"xzy","unitMeters":1,"step":1,"elevation":0,
        "strokes":[["Walk",[0,0],[2,1],1],["Cost",[1,0],[1,0],9]]}`));
    assert(Navigation.load(weighted.cook()).path([0,0], [2,0], 0.25, 1).waypoints.length == 5);
    auto component = SceneNavigationComponent(surface);
    auto a = preview[0], b = preview[$-1];
    assert(component.query(a, b, 0.25, 1.8).waypoints == preview);
    assert(component.query(a, b, 0.6, 1.8).status == "unreachable");
    assert(component.query(a, b, 0.25, 2.1).status == "unreachable");
    assert(component.query(a, b, -1, 1).status == "invalid");
    assert(parseJSON(component.query(a, b, 0.25, 1).json())["waypoints"].array.length == 5);
}


// The dragged edge follows the pointer and the opposite one stays, within the size limits.
unittest
{
    double size, shift;
    ResizeAxis axis = {enabled: true, positioned: true, size: 100, minimum: 40, maximum: 150};
    axis.drag(false, 20.4, size, shift);
    assert(size == 120 && shift == 0);
    axis.drag(true, 20.4, size, shift);
    assert(size == 80 && shift == 20);
    axis.drag(true, 500, size, shift);
    assert(size == 40 && shift == 60);
    axis.drag(true, -500, size, shift);
    assert(size == 150 && shift == -50);
    axis.drag(false, 0, size, shift);
    assert(size == 100 && shift == 0);
    // A fraction of a unit on the other side stays where it is too.
    axis.size = 100.5;
    axis.drag(true, 10, size, shift);
    assert(shift + size == 100.5);

    // The container places these: at its start, at its end, and in its center.
    ResizeAxis flow = {enabled: true, size: 100};
    assert(!flow.start() && flow.end());
    flow.drag(true, 30, size, shift);
    assert(size == 100 && shift == 0);
    flow.startRate = -1;
    flow.endRate = 0;
    assert(flow.start() && !flow.end());
    flow.drag(true, 30, size, shift);
    assert(size == 70 && shift == 0);
    flow.startRate = -0.5;
    flow.endRate = 0.5;
    assert(flow.start() && flow.end());
    flow.drag(false, 15, size, shift);
    assert(size == 130 && shift == 0);

    ResizeAxis[2] both = [axis, axis];
    assert(resizeHandles(50, 60, 200, 100, both).length == 8);
    // A small control keeps its corners, which leave the control itself free for moving.
    auto small = resizeHandles(50, 60, 10, 10, both);
    assert(small.length == 4);
    foreach (x; 50 .. 61)
        foreach (y; 60 .. 71)
            assert(hitResizeHandle(small, x, y).edges == ResizeEdge.none);
    assert(hitResizeHandle(small, 46, 56).edges == (ResizeEdge.left | ResizeEdge.top));
    // The corners stay clear of the Start and End tags of a control with motion.
    PreviewBox box = {shown: true, x: 50, y: 60, width: 200, height: 100};
    auto motion = motionEndpoints(box, UiMotion(true), 1);
    foreach (handle; resizeHandles(box.x, box.y, box.width, box.height, both))
        assert(hitMotionHandle(motion, box, handle.x, handle.y) == MotionHandle.none);
    both[1].enabled = false;
    auto wide = resizeHandles(50, 60, 200, 10, both);
    assert(wide.length == 2 && wide[0].edges == ResizeEdge.left && wide[1].edges == ResizeEdge.right);
    both[0].enabled = false;
    assert(!resizeHandles(50, 60, 200, 100, both).length);
    assert(ResizeHandle(ResizeEdge.left).direction() == [1.0, 0.0]);
    assert(ResizeHandle(ResizeEdge.bottom).direction() == [0.0, 1.0]);
    auto falling = ResizeHandle(ResizeEdge.right | ResizeEdge.bottom).direction();
    auto rising = ResizeHandle(ResizeEdge.right | ResizeEdge.top).direction();
    assert(falling[0] == falling[1] && rising[0] == -rising[1]);
}

// A resize is one edit that can be undone, redone and read back. The layout keeps the dimensions it owns.
unittest
{
    static final class SizeCanvas : InterfaceCanvas
    {
        InterfaceCanvasListener listener;
        bool dragging;
        size_t active;
        void setListener(InterfaceCanvasListener value) { listener = value; }
        void show(InterfaceDocument document, size_t selected, bool, size_t, size_t[]) { active = selected; }
        void setVisible(bool) {}
        void previewMotion(bool) {}
        bool cancelDrag()
        {
            scope (exit) dragging = false;
            return dragging;
        }
        bool controlBounds(size_t, out double x, out double y, out double w, out double h) { return false; }
    }
    auto root = scratchDirectory("control-resize");
    scope (exit) rmdirRecurse(root);
    auto project = buildPath(root, "demo");
    writeBareProject(project, "demo", "Demo");
    auto folder = buildPath(project, "project", "game", "ui");
    mkdirRecurse(folder);
    auto path = buildPath(folder, "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"column","identifier":"screen","paneHorizontal":"stretch",
        "children":[
        {"kind":"button","identifier":"free","text":"Free","minWidth":60,"maxWidth":300,
            "placement":{"absolute":true,"x":40,"y":10,"width":120,"height":50}},
        {"kind":"button","identifier":"stretched","text":"Stretched"},
        {"kind":"button","identifier":"managed","text":"Managed","placement":{"width":200,"horizontal":"start"}},
        {"kind":"button","identifier":"shared","text":"Shared",
            "placement":{"width":{"mode":"percent","value":50},"height":{"mode":"fill","value":1}}},
        {"kind":"button","identifier":"fixed","text":"Fixed","minHeight":30,"maxHeight":30,
            "placement":{"width":90}}]}}`);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto canvas = new SizeCanvas();
    controller.attachCanvas(canvas);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));
    auto doc = controller.openInterface();
    bool[2] resizable(size_t row)
    {
        auto axes = doc.resizeAxes(row);
        return [axes[0].enabled, axes[1].enabled];
    }
    assert(resizable(0) == [false, false] && resizable(1) == [true, true] && resizable(2) == [false, true]);
    assert(resizable(3) == [true, true] && resizable(4) == [false, false] && resizable(5) == [true, false]);
    auto limits = doc.resizeAxes(1);
    assert(limits[0].positioned && limits[0].minimum == 60 && limits[0].maximum == 300 && limits[1].minimum == 1);
    assert(!doc.resizeAxes(3)[0].positioned);

    void key(string name)
    {
        InputActionState action;
        action.action = name;
        action.phase = InputActionPhase.pressed;
        controller.onInputAction(action);
    }
    void resize(size_t row, PreviewPlacement next, string live)
    {
        controller.canvasSelected(row);
        string shown = ui.texts[designerSizeIdentifier], before = readText(path);
        auto original = controller.openInterface().controlLayout(row);
        // Nothing is written during the drag, and Escape gives it up without losing the selection.
        canvas.dragging = true;
        canvas.listener.canvasResizing(row, next, next.width.value, next.height.value);
        assert(ui.texts[designerSizeIdentifier].startsWith(live), ui.texts[designerSizeIdentifier]);
        assert(readText(path) == before);
        key("designer.canvas.clear");
        assert(!canvas.dragging && canvas.active == row && readText(path) == before);
        canvas.listener.canvasResizing(row, original, original.width.value, original.height.value);
        canvas.listener.canvasResized(row, original);
        assert(readText(path) == before);

        canvas.listener.canvasResizing(row, next, next.width.value, next.height.value);
        canvas.listener.canvasResized(row, next);
        string after = readText(path), error;
        assert(after != before && canvas.active == row);
        auto reopened = InterfaceDocument.load(path, error);
        assert(reopened !is null && reopened.controlLayout(row) == next, error);
        key("designer.edit.undo");
        assert(readText(path) == before && ui.texts[designerSizeIdentifier] == shown);
        key("designer.edit.redo");
        assert(readText(path) == after && controller.openInterface().controlLayout(row) == next);
    }
    auto next = doc.controlLayout(1);
    next.x = 20;
    next.width.value = 140;
    next.height.value = 70;
    resize(1, next, "Size: 140 × 70 px\nPosition: 20, 10 px");
    next = doc.controlLayout(3);
    next.width.value = 240;
    next.height = PreviewSize(UiSizeKind.fixed, 44);
    resize(3, next, "Size: 240 × 44 px");
    controller.canvasSelected(2);
    assert(ui.texts[designerSizeIdentifier].canFind("Layout sets the width"));

    // The cooker keeps the limits, and refuses ones that contradict each other.
    import bluelava.cooking.source_parser : parseUiDefinitionJson;
    UiDefinition definition;
    string error;
    assert(parseUiDefinitionJson(readText(path), "", definition, error, path), error);
    assert(definition.root.children[0].minWidth == 60 && definition.root.children[0].maxWidth == 300);
    UiFailure failure;
    assert(validateUiDefinition(definition, failure) == UiStatus.success, failure.describe());
    definition.root.children[0].maxWidth = 50;
    assert(validateUiDefinition(definition, failure) == UiStatus.invalidDescription);
}

// The Flow Editor: choose a step, open what leads on from it in the script editor, and come back.
unittest
{
    string root = scratchDirectory("flow");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "project");
    writeBareProject(project, "flow", "Flow");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    mkdirRecurse(buildPath(game, "script"));
    write(buildPath(game, "manifest.json"), `{"identifier":"flow","title":"Flow","startupInterfaces":[` ~
        `{"interfaceIdentifier":"content://@ui:title"}],"scripts":["content://@script:tour"]}`);
    write(buildPath(game, "ui", "title.json"), `{"identifier":"title","root":{"kind":"column","identifier":"root",` ~
        `"children":[{"kind":"button","identifier":"help","text":"Help"},` ~
        `{"kind":"button","identifier":"tour","text":"Tour"}]},"actions":[` ~
        `{"controlIdentifier":"help","kind":"showScreen","screen":"content://@ui:help"},` ~
        `{"controlIdentifier":"tour","kind":"handler","target":"tour","value":"start"}]}`);
    write(buildPath(game, "ui", "help.json"), `{"identifier":"help","root":{"kind":"column","identifier":"root"}}`);
    write(buildPath(game, "script", "tour.json"),
        `{"identifier":"tour","resource":"game://@script:tour.js","language":"javascript","handlers":["start"]}`);
    string script = buildPath(game, "script", "tour.js");
    write(script, "// The tour\n\nfunction start() {\n    bluelava.session_pause();\n}\n");
    write(buildPath(game, "script", "spare.js"), "// Not used\n");

    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    controller.startup(project);
    scope (exit) controller.flow().stop();

    ulong rowOf(string list, string text)
    {
        foreach (id; ui.itemsByControl.get(list, null))
        {
            if (ui.items[id].text.canFind(text))
            {
                return id;
            }
        }
        return 0;
    }
    void choose(string list, string text)
    {
        UiEvent event;
        event.kind = UiEventKind.collectionActivated;
        event.controlIdentifier = list;
        event.itemId = rowOf(list, text);
        assert(event.itemId != 0, text);
        controller.onUiEvent(event);
    }

    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    assert(ui.visible[flowPageIdentifier] && !ui.visible[scriptPageIdentifier]);
    controller.flow().finish();
    assert(rowOf(flowStepsIdentifier, "Paused") != 0 && !ui.enabled[flowOpenIdentifier]);
    choose(flowStepsIdentifier, "Title - Screen");
    assert(ui.texts[flowTitleIdentifier] == "Title" && ui.enabled[flowOpenIdentifier]);
    assert(rowOf(flowLinksIdentifier, "Help") != 0);

    // The way opens in the script at the line that says so.
    choose(flowLinksIdentifier, "Tour");
    assert(ui.visible[scriptPageIdentifier] && !ui.visible[flowPageIdentifier]);
    assert(ui.texts[scriptEditorIdentifier].canFind("// The tour"));
    size_t[2] selection = ui.textSelections[scriptEditorIdentifier];
    assert(ui.texts[scriptEditorIdentifier][selection[0] .. selection[1]].canFind("session_pause"));

    // Unsaved edits are still there after a look at the graph, where the same step is chosen.
    ui.texts[scriptEditorIdentifier] = "function start() {\n    bluelava.session_exit();\n}\n";
    UiEvent edited;
    edited.kind = UiEventKind.textChanged;
    edited.controlIdentifier = scriptEditorIdentifier;
    controller.onUiEvent(edited);
    controller.onUiEvent(buttonEvent(scriptFlowIdentifier));
    assert(ui.visible[flowPageIdentifier] && ui.texts[flowTitleIdentifier] == "Title");
    controller.flow().finish();
    assert(rowOf(flowStepsIdentifier, "Paused") != 0 && rowOf(flowStepsIdentifier, "Quit") == 0);
    controller.onUiEvent(buttonEvent(flowScriptsIdentifier));
    assert(ui.visible[scriptPageIdentifier] && ui.texts[scriptEditorIdentifier].canFind("session_exit"));
    assert(rowOf(scriptListIdentifier, "spare.js") != 0, "scripts without a place in the flow are listed too");

    // Saving brings the graph up to date.
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));
    assert(readText(script).canFind("session_exit"));
    controller.flow().finish();
    controller.onUiEvent(buttonEvent(scriptFlowIdentifier));
    assert(rowOf(flowStepsIdentifier, "Quit") != 0 && rowOf(flowStepsIdentifier, "Paused") == 0);

    // A way from JSON shows its button, which opens in the UI Designer.
    choose(flowLinksIdentifier, "Help");
    assert(ui.visible[flowPageIdentifier] && ui.texts[flowTextIdentifier] == "Help");
    controller.onUiEvent(buttonEvent(flowOpenIdentifier));
    assert(ui.visible[designerPageIdentifier] && !ui.visible[flowPageIdentifier]);
    assert(controller.openInterface().path.canFind("title.json"));

    // A search leaves the steps that match.
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    ui.texts[flowSearchIdentifier] = "help";
    edited.controlIdentifier = flowSearchIdentifier;
    controller.onUiEvent(edited);
    assert(rowOf(flowStepsIdentifier, "Help") != 0 && rowOf(flowStepsIdentifier, "Quit") == 0);
}

// A file that was read and not changed is written back as it was, whatever its layout.
unittest
{
    import bluelava.designer.json_text : JsonLayout, prettyJson, setMember;
    import std.json : JSONOptions, JSONValue, parseJSON;

    string text = "{\n  \"b\": { \"x\" : 1.50, \"path\": \"a\\/b \\u00e9\" },\n  \"a\": [1,  2e3, [ ], {}, [true ,null, -0.25]],\n" ~
        "  \"c\": {\"k\\\"ey\":   {\"deep\" : [ \"one\",\"two\" ]}}\n}";
    auto layout = JsonLayout.of(text);
    auto value = parseJSON(text, JSONOptions.preserveObjectOrder);
    assert(prettyJson(value, "", &layout) == text, prettyJson(value, "", &layout));
    setMember(value, "a", JSONValue(1));
    string changed = prettyJson(value, "", &layout);
    assert(changed[0 .. 20] == text[0 .. 20]);
}

/// Keeps what the Flow Editor draws, and plays the pointer.
private final class FakeFlowCanvas : FlowCanvas
{
    FlowCanvasListener listener;
    FlowGraph graph;
    FlowEdge[] edges;
    size_t node;
    size_t edge;

    void setListener(FlowCanvasListener listener) { this.listener = listener; }
    void show(FlowGraph graph, FlowEdge[] edges, size_t node, size_t edge, const bool[] found)
    {
        this.graph = graph;
        this.edges = edges;
        this.node = node;
        this.edge = edge;
    }
    void setVisible(bool visible) {}
    void fit() {}
    void restart() {}
    void reveal(size_t node) {}

    size_t at(string id)
    {
        size_t found = graph.find(id);
        string known;
        foreach (ref node; graph.nodes)
        {
            known ~= node.id ~ " ";
        }
        assert(found != size_t.max, id ~ " is not among " ~ known);
        return found;
    }

    void connect(string from, string to) { listener.flowConnected(at(from), at(to)); }

    size_t line(string from, string to)
    {
        foreach (index, ref line; edges)
        {
            if (graph.nodes[line.from].id == from && graph.nodes[line.to].id == to)
            {
                return index;
            }
        }
        return size_t.max;
    }

    string labelOf(string from, string to)
    {
        size_t index = line(from, to);
        return index == size_t.max ? null : edges[index].label;
    }
}

// The Flow Editor: make a game's screens, connect them, change and remove the links, and undo all of it.
unittest
{
    import bluelava.designer.flow_notes : FlowNotes;

    string root = scratchDirectory("flow-assemble");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "project");
    writeBareProject(project, "flow", "Flow");
    string game = buildPath(project, "project", "game");
    string manifest = buildPath(game, "manifest.json");
    write(manifest, "{\n  \"identifier\": \"flow\",\n  \"title\": \"Flow\",\n  \"kept\": [1,   2],\n" ~
        "  \"scripts\": [\"content://@script:tour\"]\n}\n");
    mkdirRecurse(buildPath(game, "script"));
    write(buildPath(game, "script", "tour.json"),
        `{"identifier":"tour","resource":"game://@script:tour.js","language":"javascript","handlers":["start"]}`);
    write(buildPath(game, "script", "tour.js"), "function start() {\n    bluelava.session_pause();\n}\n");
    const untouched = readText(manifest);

    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto canvas = new FakeFlowCanvas;
    controller.attachFlowCanvas(canvas);
    controller.startup(project);
    scope (exit) controller.flow().stop();

    void pick(string list, string label)
    {
        ulong found;
        foreach (index, known; ui.dropdownLabels.get(list, null))
        {
            found = known == label ? index + 1 : found;
        }
        assert(found != 0, label ~ " is not in " ~ ui.dropdownLabels.get(list, null).to!string);
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = list;
        event.itemId = found;
        ui.dropdownChoice[list] = found;
        controller.onUiEvent(event);
    }
    string picked(string list)
    {
        size_t item = cast(size_t) ui.dropdownChoice.get(list, 0);
        return item == 0 ? null : ui.dropdownLabels[list][item - 1];
    }
    void addScreen(string name)
    {
        controller.onUiEvent(buttonEvent(flowAddScreenIdentifier));
        ui.texts[designerNewNameIdentifier] = name;
        controller.onUiEvent(dialogEvent(designerNewDialogIdentifier));
        assert(exists(buildPath(game, "ui", name ~ ".json")), ui.texts.get(designerNewErrorIdentifier, null));
    }
    string file(string name)
    {
        return readText(buildPath(game, "ui", name ~ ".json"));
    }

    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.flow().finish();
    addScreen("title");
    addScreen("help");
    assert(ui.texts[flowTitleIdentifier] == "Help" && canvas.node == canvas.at("screen/help"));

    // The startup screen, by a line from the start, and by the checkbox of the screen.
    canvas.connect("start", "screen/title");
    assert(canvas.line("session/active", "screen/title") != size_t.max);
    assert(readText(manifest).canFind("content://@ui:title") && readText(manifest).canFind(`"kept": [1,   2]`));
    assert(ui.values[flowStartupIdentifier] == 1);
    canvas.listener.flowEdgeMoved(canvas.line("session/active", "screen/title"), canvas.at("screen/help"));
    assert(readText(manifest).canFind("@ui:help") && !readText(manifest).canFind("@ui:title"));
    assert(controller.undo());
    assert(readText(manifest).canFind("@ui:title") && canvas.line("session/active", "screen/title") != size_t.max);

    // A screen without buttons gets one for its first line.
    canvas.connect("screen/title", "screen/help");
    assert(canvas.labelOf("screen/title", "screen/help") == "Help", file("title"));
    assert(file("title").canFind(`"showScreen"`) && file("title").canFind("content://@ui:help"));
    assert(picked(flowButtonIdentifier) == "Help (help)" && picked(flowActionIdentifier) == "Show help");
    assert(canvas.edge == canvas.line("screen/title", "screen/help"));
    const connected = file("title");

    // The next line asks for the button, which can be a new one.
    canvas.connect("screen/title", "session/active");
    assert(file("title") == connected && ui.texts[flowDetailsIdentifier].canFind("Playing"));
    pick(flowButtonIdentifier, "New button: Playing");
    assert(canvas.labelOf("screen/title", "session/active") == "New game", file("title"));
    assert(ui.visible[flowAdviceIdentifier] && ui.texts[flowAdviceIdentifier].length != 0);

    // The text of a button is changed beside it, and a step back undoes one edit at a time.
    ui.texts[flowTextIdentifier] = "Play";
    UiEvent left;
    left.kind = UiEventKind.focusLost;
    left.controlIdentifier = flowTextIdentifier;
    controller.onUiEvent(left);
    assert(canvas.labelOf("screen/title", "session/active") == "Play");
    assert(controller.undo() && canvas.labelOf("screen/title", "session/active") == "New game");
    assert(controller.undo() && file("title") == connected && canvas.line("screen/title", "session/active") == size_t.max);
    assert(controller.redo() && controller.redo() && canvas.labelOf("screen/title", "session/active") == "Play");

    // The end of a line moves to another step. The file changes, and the button stays.
    addScreen("credits");
    canvas.listener.flowEdgeChosen(canvas.line("screen/title", "screen/help"));
    assert(picked(flowButtonIdentifier) == "Help (help)");
    canvas.listener.flowEdgeMoved(canvas.line("screen/title", "screen/help"), canvas.at("screen/credits"));
    assert(canvas.line("screen/title", "screen/help") == size_t.max);
    assert(canvas.labelOf("screen/title", "screen/credits") == "Help");

    // Any built-in action can be chosen, with its target, and removed.
    pick(flowActionIdentifier, "Push overlay…");
    pick(flowTargetIdentifier, "help");
    assert(file("title").canFind(`"pushOverlay"`) && canvas.labelOf("screen/title", "screen/help") == "Help");
    pick(flowActionStepIdentifier, "Add an action");
    pick(flowActionIdentifier, "Call tour.start");
    assert(file("title").canFind(`"start"`));
    controller.flow().finish();
    size_t scripted = canvas.line("screen/title", "session/paused");
    assert(scripted != size_t.max && !canvas.edges[scripted].movable);

    // A line from a script stays where it is and opens its code.
    string before = file("title");
    canvas.listener.flowEdgeMoved(scripted, canvas.at("screen/credits"));
    assert(file("title") == before);
    canvas.listener.flowEdgeChosen(scripted);
    assert(ui.visible[scriptPageIdentifier] && ui.texts[scriptEditorIdentifier].canFind("session_pause"));
    controller.onUiEvent(buttonEvent(scriptFlowIdentifier));

    canvas.listener.flowNodeChosen(canvas.at("screen/title"));
    pick(flowButtonIdentifier, "Help (help)");
    controller.onUiEvent(buttonEvent(flowRemoveIdentifier));
    assert(canvas.line("screen/title", "screen/help") == size_t.max && !file("title").canFind("pushOverlay"));
    controller.onUiEvent(buttonEvent(flowRemoveIdentifier));
    assert(canvas.line("screen/title", "session/paused") == size_t.max && !file("title").canFind("handler"));
    assert(canvas.labelOf("screen/title", "session/active") == "Play");

    // The UI Designer has the same file open, and what it changes is in the graph.
    controller.onUiEvent(buttonEvent(flowOpenIdentifier));
    assert(ui.visible[designerPageIdentifier] && controller.openInterface().path.canFind("title.json"));
    size_t play = controller.openInterface().findIdentifier("new-game");
    assert(play != size_t.max && controller.openInterface().text(play) == "Play");
    controller.canvasSelected(play);
    ui.texts[designerTextField] = "Start";
    left.controlIdentifier = designerTextField;
    controller.onUiEvent(left);
    assert(file("title").canFind("Start"));
    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    assert(canvas.labelOf("screen/title", "session/active") == "Start");

    // Moved steps stay, new ones find free ground, and nothing of the game changes.
    string[string] sources;
    foreach (entry; dirEntries(game, SpanMode.depth))
    {
        if (entry.isFile && !entry.name.canFind(".bluelava"))
        {
            sources[entry.name] = readText(entry.name);
        }
    }
    canvas.listener.flowNodeMoved(canvas.at("screen/help"), 900, -300);
    foreach (name, text; sources)
    {
        assert(readText(name) == text, name);
    }
    assert(canvas.graph.nodes[canvas.at("screen/help")].x == 900 && ui.enabled[flowArrangeIdentifier]);
    assert(FlowNotes.load(game).places["screen/help"] == [900.0, -300.0]);
    addScreen("extra");
    assert(canvas.graph.nodes[canvas.at("screen/help")].y == -300);
    foreach (index, ref node; canvas.graph.nodes)
    {
        foreach (ref other; canvas.graph.nodes[index + 1 .. $])
        {
            assert(node.x + 184 <= other.x || other.x + 184 <= node.x || node.y + 56 <= other.y ||
                other.y + 56 <= node.y, node.id ~ " lies on " ~ other.id);
        }
    }
    {
        auto again = new DesignerController(new FakeUi, new FakeRunner(), "/bin/bluelavacli",
            new ProjectCatalog(buildPath(root, "settings.json"), root));
        auto second = new FakeFlowCanvas;
        again.attachFlowCanvas(second);
        again.startup(project);
        again.onUiEvent(buttonEvent(moduleScriptIdentifier));
        again.flow().finish();
        assert(second.graph.nodes[second.at("screen/help")].x == 900);
    }
    controller.onUiEvent(buttonEvent(flowArrangeIdentifier));
    assert(canvas.graph.nodes[canvas.at("screen/help")].x != 900 && !ui.enabled[flowArrangeIdentifier]);
    assert(controller.undo() && canvas.graph.nodes[canvas.at("screen/help")].x == 900);

    // Undoing everything leaves the files as they were. Edits of the UI Designer stay its own.
    while (controller.undo())
    {
    }
    assert(file("title").canFind("Start"), "an edit of the UI Designer is undone there");
    assert(!exists(buildPath(game, "ui", "extra.json")));
}

// The Flow Editor: pages are switched by lines between them, and the author corrects what was concluded.
unittest
{
    string root = scratchDirectory("flow-pages");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "project");
    writeBareProject(project, "flow", "Flow");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "ui"));
    write(buildPath(game, "manifest.json"), `{"identifier":"flow","title":"Flow"}`);
    string path = buildPath(game, "ui", "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"column","identifier":"root","children":[` ~
        `{"kind":"column","identifier":"main","children":[{"kind":"button","identifier":"go","text":"Go"}]},` ~
        `{"kind":"column","identifier":"more","visible":false,"children":[` ~
        `{"kind":"button","identifier":"return","text":"Return"}]},` ~
        `{"kind":"modal","identifier":"ask","modal":{"title":"Sure?"},"children":[` ~
        `{"kind":"button","identifier":"yes","text":"Yes"}]}]}}`);

    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto canvas = new FakeFlowCanvas;
    controller.attachFlowCanvas(canvas);
    controller.startup(project);
    scope (exit) controller.flow().stop();
    void pick(string list, size_t item)
    {
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = list;
        event.itemId = item;
        controller.onUiEvent(event);
    }
    string[] steps(string button)
    {
        string error;
        auto document = InterfaceDocument.load(path, error);
        string[] found;
        foreach (index; 0 .. document.buttonActionCount(document.findIdentifier(button)))
        {
            found ~= document.buttonAction(document.findIdentifier(button), index).label();
        }
        return found;
    }

    controller.onUiEvent(buttonEvent(moduleScriptIdentifier));
    controller.flow().finish();
    enum main = "page/menu/main";
    enum more = "page/menu/more";
    enum ask = "dialog/menu/ask";
    canvas.connect(main, more);
    pick(flowButtonIdentifier, 2);
    assert(steps("go") == ["Show element: more", "Hide element: main"], steps("go").to!string);
    assert(canvas.labelOf(main, more) == "Go");

    // The page stays open behind a dialog, so it is no longer closed.
    canvas.listener.flowEdgeMoved(canvas.line(main, more), canvas.at(ask));
    assert(steps("go") == ["Show element: ask"], steps("go").to!string);
    assert(canvas.labelOf(main, ask) == "Go" && canvas.line(main, more) == size_t.max);
    canvas.connect(ask, more);
    pick(flowButtonIdentifier, 2);
    assert(steps("yes") == ["Show element: more", "Hide element: ask"], steps("yes").to!string);
    assert(canvas.labelOf(ask, more) == "Yes");

    // No page after all: its button belongs to the screen, and the graph says so until it is undone.
    canvas.listener.flowNodeChosen(canvas.at(more));
    assert(ui.texts[flowDetailsIdentifier].canFind("concluded"));
    size_t item;
    foreach (index, label; ui.dropdownLabels[flowPagesIdentifier])
    {
        item = label.canFind("more is a page") ? index + 1 : item;
    }
    pick(flowPagesIdentifier, item);
    assert(canvas.graph.find(more) == size_t.max && canvas.graph.find(main) != size_t.max);
    assert(readText(buildPath(game, ".bluelava", "flow.json")).canFind(`"more": false`));
    assert(controller.undo() && canvas.graph.find(more) != size_t.max);
}


// Visibility is authored per control. Show hidden affects only the editor canvas.
unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;
    import bluelava.modules.ui.manager : UiInterfaceManager, UiInstantiateOptions;

    static final class VisibilityCanvas : InterfaceCanvas
    {
        bool shown, reveal;
        size_t active;
        void setListener(InterfaceCanvasListener listener) {}
        void show(InterfaceDocument document, size_t selected, bool hidden, size_t preview, size_t[] selection)
        {
            active = selected;
            reveal = hidden;
            if (document !is null && document.nodes.length > 1)
                shown = layoutInterface(document, selected, null, hidden)[1].shown;
        }
        void setVisible(bool value) {}
        void previewMotion(bool value) {}
        bool cancelDrag() { return false; }
        bool controlBounds(size_t row, out double x, out double y, out double w, out double h) { return false; }
    }

    auto root = scratchDirectory("control-visibility");
    scope(exit) rmdirRecurse(root);
    auto project = buildPath(root, "demo");
    writeBareProject(project, "demo", "Demo");
    auto game = buildPath(project, "project", "game");
    write(buildPath(game,"manifest.json"), `{"identifier":"demo","title":"Demo","version":"1.0.0",` ~
        `"license":"MIT","engineCompatibility":{"minimum":"0.1.0"},"supportedEnvironments":["client"]}`);
    mkdirRecurse(buildPath(game, "ui"));
    auto path = buildPath(game, "ui", "menu.json");
    write(path, `{"identifier":"menu","root":{"kind":"column","identifier":"screen","children":[` ~
        `{"kind":"button","identifier":"play","text":"Play"}]}}`);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto canvas = new VisibilityCanvas;
    controller.attachCanvas(canvas);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleDesignerIdentifier));

    void toggle(string id, bool checked)
    {
        UiEvent event;
        event.controlIdentifier = id;
        event.kind = UiEventKind.checkboxChanged;
        event.value = checked ? 1 : 0;
        controller.onUiEvent(event);
    }
    void verify(bool visible)
    {
        string error;
        auto reopened = InterfaceDocument.load(path, error);
        assert(reopened !is null, error);
        assert(reopened.controlFlag(1, "visible") == visible);
        assert(canvas.shown == (visible || canvas.reveal));
        assert(ui.values[designerVisibleIdentifier] == (visible ? 1 : 0));
        // Instantiate the cooked definition through Player's UI manager, without a window.
        auto report = (new ContentCooker).cookProject(project);
        assert(report.ok, report.diagnostics.to!string);
        auto db = WardrobeResourceProvider.open(report.packages[0].databasePath);
        assert(db !is null);
        scope(exit) db.destroy();
        UiDefinition definition;
        assert(db.loadUiDefinition("menu", definition, error), error);
        auto player = new FakeUi;
        import bluelava.core.context : EngineContext;
        auto engine = EngineContext.create();
        scope(exit) engine.destroy();
        auto manager = new UiInterfaceManager(engine, player);
        scope(exit) manager.destroy();
        UiInstantiateOptions options;
        options.instanceIdentifier = "runtime";
        UiInterfaceHandle handle;
        UiFailure failure;
        assert(manager.instantiateDefinition(definition, "", options, handle, failure) == UiStatus.success,
            failure.describe());
        assert(player.created["runtime/play"].visible == visible);
    }
    controller.canvasSelected(1);
    assert(ui.visible[designerVisibleIdentifier]);
    auto original = readText(path);
    verify(true);
    toggle(designerVisibleIdentifier, true);
    assert(readText(path) == original);
    toggle(designerVisibleIdentifier, false);
    assert(canvas.active == 1 && !canvas.shown);
    assert(ui.items[500002].text.canFind("(hidden)"));
    verify(false);
    assert(controller.undo() && readText(path) == original);
    verify(true);
    assert(controller.redo());
    verify(false);
    auto saved = readText(path);
    toggle(designerShowHiddenIdentifier, true);
    assert(canvas.reveal && readText(path) == saved);
    verify(false);
    toggle(designerVisibleIdentifier, true);
    verify(true);
    assert(controller.undo());
    verify(false);
    assert(controller.redo());
    verify(true);
    toggle(designerVisibleIdentifier, false);
    verify(false);
    toggle(designerShowHiddenIdentifier, false);
    assert(!canvas.reveal && !canvas.shown);
    controller.canvasSelected(0);
    UiEvent select;
    select.kind = UiEventKind.collectionSelectionChanged;
    select.controlIdentifier = designerTreeIdentifier;
    select.itemId = 500002;
    select.flag = true;
    controller.onUiEvent(select);
    assert(canvas.active == 1 && !canvas.shown && ui.values[designerVisibleIdentifier] == 0);
    toggle(designerVisibleIdentifier, true);
    verify(true);
}

// The audio mixer opens from an audio source, plays its groups together and saves only the mix.
unittest
{
    import bluelava.designer.mixer : mixPath;
    import bluelava.modules.audio.api;
    import std.algorithm.iteration : map;
    import std.array : array;
    import std.file : mkdirRecurse, rmdirRecurse, write;
    import std.json : JSONValue, parseJSON;

    final class FakeAudio : BlackHole!AudioCapability, AudioMixAudition
    {
        bool running;
        AudioMix mix;
        string[] muted, soloed;
        SoundSourceComponent[ulong] sounds;
        AudioLevel[string] levels;
        PlaybackState sounding = PlaybackState.playing;
        private ulong next;

        AudioStatus beginAudition(bool) { running = true; return AudioStatus.success; }
        void endAudition() { running = false; sounds = null; }
        AudioStatus setAuditionMix(const AudioMix next, const string[] mutedNow, const string[] soloedNow)
        {
            assert(next.loop() is null);
            mix = next.dup;
            muted = mutedNow.dup;
            soloed = soloedNow.dup;
            return AudioStatus.success;
        }
        AudioStatus createAuditionSound(SoundSourceComponent description, out SoundHandle sound)
        {
            sound = SoundHandle(++next);
            sounds[sound.value] = description;
            return AudioStatus.success;
        }
        AudioLevel auditionLevel(string group) { return levels.get(group, AudioLevel.init); }
        void clearAuditionClips() { foreach (ref level; levels) level.clipped = false; }
        AudioStatus renderAudition(float[]) { return AudioStatus.success; }
        override AudioStatus play(SoundHandle) { return AudioStatus.success; }
        override AudioStatus state(SoundHandle, out SoundState state)
        {
            state.state = sounding;
            return AudioStatus.success;
        }
        override AudioStatus destroySound(SoundHandle sound) { sounds.remove(sound.value); return AudioStatus.success; }
    }

    string folder = scratchDirectory("mixer");
    scope (exit) rmdirRecurse(folder);
    string project = buildPath(folder, "sea");
    writeBareProject(project, "sea", "Sea");
    string game = buildPath(project, "project", "game");
    foreach (name; ["audio", "prefab"])
        mkdirRecurse(buildPath(game, name));
    write(buildPath(game, "audio", "click.wav"), "RIFF");
    write(buildPath(game, "audio", "theme.ogg"), "OggS");
    string manifestPath = buildPath(game, "manifest.json");
    write(manifestPath, `{"identifier": "sea", "title": "Sea",
        "startupDomains": [{"identifier": "dock", "name": "Dock"}],
        "startupInstances": [{"domainIdentifier": "dock", "prefabIdentifier": "bay"}]}`);
    string prefab = `{"identifier": "bay", "entities": [
        {"localId": "radio", "name": "Radio", "components": [{"typeIdentifier": "bluelava.audio.source",
            "properties": {"resource": "content://@audio:theme.ogg", "group": "music", "gain": 0.5,
                "looping": true, "streaming": true, "spatial": true}}]},
        {"localId": "buoy", "name": "Buoy", "components": []}]}`;
    write(buildPath(game, "prefab", "bay.json"), prefab);

    string mix = mixPath(game);
    auto ui = new FakeUi();
    auto projects = new ProjectCatalog(buildPath(folder, "settings.json"), null);
    string error;
    assert(projects.open(project, error), error);
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    auto audio = new FakeAudio;
    controller.attachAudio(audio);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));

    void send(UiEventKind kind, string control, double value = 0, ulong item = 0)
    {
        UiEvent event;
        event.kind = kind;
        event.controlIdentifier = control;
        event.value = value;
        event.itemId = item;
        controller.onUiEvent(event);
    }
    void selectRow(string text)
    {
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
            if (ui.items[id].text == text)
                return send(UiEventKind.collectionSelectionChanged, modelerHierarchyIdentifier, 0, id);
        assert(false, "no hierarchy row " ~ text);
    }
    void open()
    {
        selectRow("Radio");
        controller.onUiEvent(buttonEvent(modelerMixerIdentifier));
        assert(ui.modals[mixerDialog] && audio.running);
        send(UiEventKind.modalOpened, mixerDialog);
    }
    void save()
    {
        UiEvent accepted;
        accepted.kind = UiEventKind.modalResult;
        accepted.controlIdentifier = mixerDialog;
        accepted.actionId = 1;
        controller.onUiEvent(accepted);
        send(UiEventKind.modalClosed, mixerDialog);
        assert(!ui.modals[mixerDialog] && !audio.running, ui.texts[mixerStatus]);
    }
    enum { music, click }

    // It belongs to audio sources: the entity that has one, and the source itself.
    selectRow("Buoy");
    assert(!ui.visible[modelerMixerIdentifier]);
    selectRow("audio.source");
    assert(ui.visible[modelerMixerIdentifier]);
    open();
    assert(ui.created[mixerControl(music, "name")].text == "music" && ui.created[mixerControl(click, "name")].text == "ui");
    assert(ui.focused == mixerControl(music, "level") && ui.texts[mixerStatus].canFind("no saved mix"));
    assert(ui.created[mixerControl(music, "sound")].dropdownItems.map!(item => item.label).array ==
        ["Radio: theme.ogg"]);
    assert(ui.created[mixerControl(click, "sound")].dropdownItems.length == 2);

    // The music loop and a UI sound play together, each with its own settings.
    controller.onUiEvent(buttonEvent(mixerControl(music, "play")));
    controller.onUiEvent(buttonEvent(mixerControl(click, "play")));
    assert(audio.sounds.length == 2 && ui.texts[mixerControl(music, "play")] == "Stop");
    assert(audio.sounds[1].group == "music" && audio.sounds[1].looping && audio.sounds[1].streaming &&
        audio.sounds[1].gain == 0.5);
    assert(audio.sounds[2].group == "ui" && audio.sounds[2].resource == "content://@audio:click.wav");
    send(UiEventKind.dropdownSelectionChanged, mixerControl(click, "sound"), 0, 2);
    assert(audio.sounds.length == 2 && audio.sounds[3].resource == "content://@audio:theme.ogg");

    audio.levels["music"] = AudioLevel(0.5);
    audio.levels["master"] = AudioLevel(1.2, true);
    controller.pollInput();
    assert(ui.meters[mixerControl(music, "meter")].value == 89 && ui.texts[mixerControl(size_t.max, "clip")] == "Clip");
    controller.onUiEvent(buttonEvent(mixerClearClips));
    controller.pollInput();
    assert(ui.texts[mixerControl(size_t.max, "clip")] == "");

    send(UiEventKind.sliderPreviewChanged, mixerControl(music, "level"), 70);
    assert(audio.mix.gain("music") == 0.7f && ui.texts[mixerControl(music, "percent")] == "70%");
    send(UiEventKind.sliderValueChanged, mixerControl(size_t.max, "level"), 80);
    send(UiEventKind.checkboxChanged, mixerControl(music, "mute"), 1);
    send(UiEventKind.checkboxChanged, mixerControl(click, "solo"), 1);
    assert(audio.mix.master == 0.8f && audio.muted == ["music"] && audio.soloed == ["ui"]);

    // A sound that ends gives Play back.
    audio.sounding = PlaybackState.stopped;
    controller.pollInput();
    assert(!audio.sounds.length && ui.texts[mixerControl(music, "play")] == "Play");

    // Cancel leaves the game without a mix.
    send(UiEventKind.modalDismissed, mixerDialog);
    assert(!audio.running && !exists(mix));
    open();
    assert(audio.mix == AudioMix.init && !audio.muted.length && !audio.soloed.length);

    // Saving writes the levels and nothing of the audition, and can be undone.
    send(UiEventKind.sliderValueChanged, mixerControl(music, "level"), 70);
    send(UiEventKind.checkboxChanged, mixerControl(music, "mute"), 1);
    ui.texts[mixerNewGroup] = "music";
    controller.onUiEvent(buttonEvent(mixerAddGroup));
    assert(ui.texts[mixerStatus].canFind("already"));
    ui.texts[mixerNewGroup] = " voice ";
    controller.onUiEvent(buttonEvent(mixerAddGroup));
    assert(ui.created[mixerControl(2, "name")].text == "voice");
    save();
    string saved = readText(mix);
    assert(parseJSON(saved) == parseJSON(
        `{"formatVersion":1,"master":1.0,"groups":{"music":{"gain":0.7},"ui":{"gain":1.0},"voice":{"gain":1.0}}}`), saved);
    assert(readText(buildPath(game, "prefab", "bay.json")) == prefab);
    assert(controller.undo() && !exists(mix));
    assert(controller.redo() && readText(mix) == saved);

    open();
    assert(audio.mix.gain("music") == 0.7f && ui.created[mixerControl(music, "level")].value.to!int == 70);
    assert(ui.created[mixerControl(2, "name")].text == "voice");
    send(UiEventKind.modalDismissed, mixerDialog);

    // A group feeds another one, and what would go round in a loop cannot be chosen.
    open();
    string[] listed(string control) { return ui.dropdownLabels[control]; }
    string[] chain()
    {
        import std.algorithm.iteration : filter;
        return ui.itemsByControl.get(mixerEffects, null).map!(id => ui.items[id].text).array;
    }
    assert(listed(mixerChannel) == ["music → Master", "ui → Master", "voice → Master", "Master"]);
    assert(ui.dropdownChoice[mixerChannel] == 1 && listed(mixerParent) == ["Master", "ui", "voice"]);
    send(UiEventKind.dropdownSelectionChanged, mixerParent, 0, 3);
    assert(audio.mix.parent("music") == "ui" && listed(mixerChannel)[0] == "music → ui");
    send(UiEventKind.dropdownSelectionChanged, mixerChannel, 0, 2);
    assert(listed(mixerParent) == ["Master", "music (would loop)", "voice"]);
    send(UiEventKind.dropdownSelectionChanged, mixerParent, 0, 2);
    assert(audio.mix.parent("ui") is null && ui.texts[mixerStatus].canFind("loop"));

    // Effects are added, ordered, set and turned off, and every change is heard at once.
    assert(!chain().length && ui.texts[mixerSettingsNote].canFind("No effects"));
    foreach (kind; [1, 2])
    {
        ui.dropdownChoice[mixerEffectKind] = kind;
        controller.onUiEvent(buttonEvent(mixerEffectAdd));
    }
    assert(chain() == ["1.  Equalizer", "2.  Compressor"]);
    controller.onUiEvent(buttonEvent(mixerEffectUp));
    assert(chain() == ["1.  Compressor", "2.  Equalizer"]);
    send(UiEventKind.sliderPreviewChanged, mixerSetting(0, "value"), -30);
    assert(audio.mix.effects["ui"].map!(item => item.type).array == ["compressor", "eq"]);
    assert(audio.mix.effects["ui"][0].setting("threshold") == -30);
    send(UiEventKind.collectionSelectionChanged, mixerEffects, 0, mixerEffectRow + 1);
    controller.onUiEvent(buttonEvent(mixerEffectSwitch));
    assert(chain()[1] == "2.  Equalizer (off)" && !audio.mix.effects["ui"][1].enabled);
    send(UiEventKind.dropdownSelectionChanged, mixerChannel, 0, 4);
    assert(!chain().length && listed(mixerParent) == ["The speakers"]);
    ui.dropdownChoice[mixerEffectKind] = 4;
    controller.onUiEvent(buttonEvent(mixerEffectAdd));
    save();
    AudioMix kept;
    assert(parseAudioMix(readText(mix), kept) is null, readText(mix));
    assert(kept.effects["ui"][0].type == "compressor" && kept.effects["ui"][0].setting("threshold") == -30);
    assert(kept.effects["ui"][1].type == "eq" && !kept.effects["ui"][1].enabled);
    assert(kept.parents == ["music": "ui"] && kept.effects["master"][0].type == "limiter");

    // An effect from a newer version is named and kept.
    write(mix, `{"formatVersion":1,"groups":{"music":{"gain":1,"effects":[{"type":"chorus","depth":3}]}}}`);
    open();
    assert(ui.texts[mixerStatus].canFind("chorus on music") && chain()[0].canFind("not supported"));
    assert(ui.texts[mixerSettingsNote].canFind("cannot play chorus"));
    save();
    assert(parseJSON(readText(mix))["groups"]["music"]["effects"][0]["depth"].integer == 3);

    // A damaged file is named, and stays until the person saves over it.
    write(mix, "{");
    open();
    assert(ui.texts[mixerStatus].canFind("cannot be used") && readText(mix) == "{");
    save();
    assert(parseJSON(readText(mix))["master"].floating == 1);
}

// Every Build tool saves its definition, is one step to undo, and can generate its result again.
unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.core.navigation : Navigation;
    import bluelava.core.terrain : Terrain;
    import bluelava.designer.build;
    import bluelava.designer.build_edit;
    import bluelava.designer.modeling : DomainViewport, NavigationOverlay, NavigationPainter, ViewportCommand;
    import bluelava.designer.room : Point, RoomMode, RoomStroke;
    import bluelava.designer.terrain : SculptMode, SculptStroke;

    static final class View : BlackHole!DomainViewport, NavigationPainter, BuildPainter
    {
        NavigationOverlay overlay;
        BuildState state;
        string[] refreshed;
        size_t shown = size_t.max;

        void navigation(NavigationOverlay value) { overlay = value; }
        BuildState buildState() { return state; }
        bool build(BuildState next) { state = next; return true; }
        override void load(const ProjectComposition, size_t row) { shown = row; }
        override size_t loadedDomain() { return shown; }
        override void refreshResources(const(string)[] resources) { refreshed ~= resources; }
    }

    string root = scratchDirectory("build-tools");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "hills"), game = buildPath(project, "project", "game");
    writeBareProject(project, "hills", "Hills");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "scene"));
    string manifest = buildPath(game, "manifest.json"), file = buildPath(game, "prefab", "world.json");
    write(manifest, `{"identifier":"hills","title":"Hills","version":"1.0.0","license":"MIT",
        "supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],
        "startupDomains":[{"identifier":"level","stepMode":"fixed"}],
        "startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"world"}]}`);
    write(file, `{"identifier":"world","entities":[{"localId":"world","name":"World","components":[
        {"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:world.x3d","rightAxis":1,
        "upAxis":3,"frontAxis":5,"unitMeters":1.0}},
        {"typeIdentifier":"bluelava.scene.view","properties":{"enabled":true}}]}]}`);
    write(buildPath(game, "scene", "world.x3d"), `<X3D profile="Immersive" version="4.0"><Scene><Group/></Scene></X3D>`);
    string authored = readText(file), authoredManifest = readText(manifest);

    auto ui = new FakeUi();
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    auto view = new View;
    controller.attachViewport(view);
    controller.startup(project);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    void press(string action) { controller.onUiEvent(buttonEvent(buildPrefix ~ action)); }
    void choose(string name, ulong item)
    {
        ui.dropdownChoice[buildPrefix ~ name] = item;
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = buildPrefix ~ name;
        event.itemId = item;
        controller.onUiEvent(event);
    }
    void type(string name, string text)
    {
        ui.texts[buildPrefix ~ name] = text;
        UiEvent event;
        event.kind = UiEventKind.textChanged;
        event.controlIdentifier = buildPrefix ~ name;
        controller.onUiEvent(event);
    }
    string status() { return ui.texts[buildPrefix ~ "status"]; }
    JSONValue[] entities() { return parseJSON(readText(file))["entities"].array; }
    size_t tagged(string prefix)
    {
        size_t found;
        foreach (entity; entities())
            if (auto tags = "tags" in entity)
                found += tags.array.canFind!(tag => tag.str.startsWith(prefix));
        return found;
    }

    // Without a mesh of its own the project starts with a tool that makes them.
    controller.onUiEvent(buttonEvent(modelerRoomToolIdentifier));
    assert(view.state.open && view.state.tool == BuildTool.room && view.state.cell == 2);
    assert(ui.visible[buildPrefix ~ "panel"] && !ui.visible["designer.modeler.inspector"]);
    assert(ui.dropdownLabels[buildPrefix ~ "tool"] == ["Pieces", "Wall", "Room", "Building", "Terrain"]);
    assert(ui.visible[buildPrefix ~ "row.number.doors"] && !ui.visible[buildPrefix ~ "row.number.storeys"]);

    // A bad setting says why, and nothing is placed.
    type("number.cell", "wide");
    assert(status() == "Cell must be a number.", status());
    controller.placeBuild([0, 0, 0], [8, 0, 6]);
    assert(readText(file) == authored && status() == "Cell must be a number.");
    type("number.cell", "2");
    type("name", "hall");
    assert(status() == "" && view.state.definition == "hall");
    auto preview = controller.buildPreview([0, 0, 0], [8, 0, 6]);
    controller.placeBuild([0, 0, 0], [8, 0, 6]);
    assert(tagged("build:hall#1@") == preview.pieces.length && preview.pieces.length == 12 + 14 + 4, status());
    string definition = buildPath(project, "project", "definitions", "hall.json");
    assert(exists(definition) && readText(manifest).canFind("bluelava.physics"));
    assert(ui.dropdownLabels[buildPrefix ~ "definition"] == ["hall", "New definition"]);
    assert(view.refreshed.canFind("content://@scene:generated/hall/wall.x3d"));
    string placed = readText(file);
    assert(controller.undo() && readText(file) == authored && readText(manifest) == authoredManifest);
    assert(!exists(definition) && !exists(buildPath(game, "scene", "generated", "hall", "wall.x3d")));
    assert(controller.redo() && readText(file) == placed && exists(definition));

    // A piece that was replaced by hand stays when the hall is generated with other settings, and so does what was
    // added to a generated one.
    auto mesh = controller.roomPalette().filter!(piece => piece.scene == "content://@scene:generated/hall/door.x3d").front;
    assert(mesh.size == [2.0, 3, 0.2] && mesh.collision == "content://@collision:generated/hall/door.json");
    RoomStroke stroke;
    stroke.scene = mesh.scene;
    stroke.size = mesh.size;
    stroke.collision = mesh.collision;
    stroke.mode = RoomMode.replace;
    stroke.points = [[0, 0, 3]];
    controller.commitRoom(stroke);
    assert(tagged("build:hall#1@") == 29);
    JSONValue replaced = entities().filter!(entity => entity["localId"].str == "build-hall-1-s0-v-0-1").front;
    assert(replaced["components"][0]["properties"]["scene"].str == mesh.scene);
    assert(replaced["components"][2]["properties"]["resource"].str == mesh.collision);
    assert(replaced["components"][3]["properties"]["rotationY"].floating > 0.7);
    auto edited = parseJSON(readText(file));
    foreach (ref entity; edited["entities"].array)
        if (entity["localId"].str == "build-hall-1-s0-post-1")
        {
            entity["tags"] = entity["tags"].array ~ JSONValue("mine");
            entity["components"] = entity["components"].array ~
                parseJSON(`{"typeIdentifier":"bluelava.scene.light","properties":{"intensity":3}}`);
        }
    write(file, edited.toString());
    type("number.height", "4");
    type("number.seed", "99");
    press("again");
    assert(status() == "Generated hall again in 1 place, 30 pieces.", status());
    assert(tagged("build:hall#1@") == 29);
    assert(entities().canFind(replaced));
    JSONValue post = entities().filter!(entity => entity["localId"].str == "build-hall-1-s0-post-1").front;
    assert(post["components"][3]["properties"]["translationY"].integer == 2);
    assert(post["tags"].array.canFind(JSONValue("mine")) && post["components"].array.length == 5);
    assert(readText(buildPath(game, "scene", "generated", "hall", "wall.x3d")).canFind(`size="2 4 0.2"`));
    string again = readText(file);
    press("again");
    assert(readText(file) == again, "the same settings gave another result");

    // A hall that was moved as a whole is generated again where it is now.
    auto moved = parseJSON(again);
    foreach (ref entity; moved["entities"].array)
        foreach (ref component; "tags" in entity ? entity["components"].array : null)
            if (component["typeIdentifier"].str == "bluelava.scene.transform")
            {
                auto x = "translationX" in component["properties"];
                double value = x is null ? 0 : x.type == JSONType.integer ? x.integer : x.floating;
                component["properties"]["translationX"] = value + 20;
            }
    write(file, moved.toString());
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    controller.viewportCommand(ViewportCommand.reloadScene);
    auto areas = controller.buildAreas();
    assert(areas.length == 1 && areas[0].area.from == [20.0, 0, 0] && areas[0].area.to == [28.0, 0, 6]);
    press("again");
    assert(controller.buildAreas()[0].area.from == [20.0, 0, 0]);
    choose("mode", 3);
    string standing = readText(file);
    controller.pickBuild(controller.buildAreas()[0]);
    assert(tagged("build:") == 0 && entities().length == 2);
    assert(controller.undo() && readText(file) == standing);

    // Terrain: placed, painted with navigation, sculpted.
    choose("tool", BuildTool.terrain + 1);
    assert(view.state.tool == BuildTool.terrain && view.state.mode == 0 && view.state.cell == 1);
    assert(ui.visible[buildPrefix ~ "row.terrain"] && !ui.visible[buildPrefix ~ "row.mesh.wall"]);
    type("number.height", "6");
    type("number.feature", "8");
    type("number.slope", "30");
    controller.placeBuild([-12, 0, -40], [12, 0, -20]);
    string heights = buildPath(game, "terrain", "terrain-1.json");
    string surface = buildPath(game, "scene", "terrain", "terrain-1.x3d");
    auto ground = Terrain.parse(readText(heights));
    assert(ground.field.columns == 25 && ground.field.rows == 21 && ground.walkableSlope == 30, status());
    assert(readText(surface) == ground.scene());
    controller.onUiEvent(buttonEvent(navPrefix ~ "toggle"));
    assert(!view.state.open && view.overlay !is null, ui.texts[statusIdentifier]);
    assert(view.overlay.ground == ground.field);
    view.overlay.stroke([-10, -12], [10, 12]);
    controller.onUiEvent(buttonEvent(navPrefix ~ "Cook & save"));
    assert(view.overlay.cooked, ui.texts[navPrefix ~ "status"]);
    size_t tiles = view.overlay.grid.tiles.length;
    assert(tiles > 20 && tiles < 19 * 21, tiles.to!string);
    foreach (cell; view.overlay.grid.tiles.byKey)
    {
        double height;
        auto point = view.overlay.grid.point(cell);
        assert(ground.field.heightAt(point, height) && point[1] == height && ground.walkable(point, 0.5));
    }
    auto report = (new ContentCooker).cookProject(project);
    assert(report.ok && !report.diagnostics.length, report.diagnostics.to!string);

    string navigated = readText(file);
    controller.onUiEvent(buttonEvent(modelerRoomToolIdentifier));
    assert(view.state.open && view.overlay is null && view.state.tool == BuildTool.terrain);
    auto shown = controller.buildTerrains();
    assert(shown.length == 1 && shown[0].name == "terrain-1" && shown[0].terrain == ground);
    auto sculpture = new SculptStroke(shown[0].terrain.field, SculptMode.raise, 3, 2);
    sculpture.moveTo([0, 0, 0]);
    shown[0].terrain.field = sculpture.field;
    controller.sculptTerrain(shown[0], "Raise");
    assert(status().canFind("navigation is out of date"), status());
    assert(readText(file).canFind(`\"stale\":true`));
    auto raised = Terrain.parse(readText(heights));
    assert(raised.field == sculpture.field && readText(surface) == raised.scene());
    foreach (reused; [false, true])
    {
        report = (new ContentCooker).cookProject(project);
        assert(report.ok && report.diagnostics.length == 1 && !report.diagnostics[0].isError &&
            report.diagnostics[0].message.canFind("terrain-1"), report.diagnostics.to!string);
    }
    controller.onUiEvent(buttonEvent(navPrefix ~ "toggle"));
    assert(view.overlay !is null && !view.overlay.cooked);
    controller.onUiEvent(buttonEvent(navPrefix ~ "Cook & save"));
    assert(!readText(file).canFind("stale"));
    controller.onUiEvent(buttonEvent(navPrefix ~ "toggle"));
    assert(controller.undo() && readText(file).canFind("stale"));
    assert(controller.undo() && readText(file) == navigated && readText(heights) == ground.json());
    assert(readText(surface) == ground.scene());
    assert(controller.redo() && Terrain.parse(readText(heights)) == raised);

    // A new look keeps the sculpted heights and the navigation as they are, and another height stretches them.
    controller.onUiEvent(buttonEvent(modelerRoomToolIdentifier));
    string marked = readText(file);
    type("color", "#FF0000");
    press("apply");
    auto red = Terrain.parse(readText(heights));
    assert(red.field == raised.field && red.material.color == [1.0, 0, 0] && readText(file) == marked, status());
    type("number.height", "12");
    press("apply");
    auto tall = Terrain.parse(readText(heights));
    foreach (index, height; tall.field.heights)
        assert(height == raised.field.heights[index] * 2);
    press("again");
    assert(Terrain.parse(readText(heights)).field != tall.field);

    // A heightmap takes the place of the selected terrain's heights.
    string picture = buildPath(root, "slope.r16");
    write(picture, cast(const(ubyte)[]) [0, 0, 0, 0, 255, 255, 255, 255]);
    press("import");
    assert(ui.created[browseDialogIdentifier].modal.fileSelector.acceptsFile("slope.r16"));
    closeSelector(ui, controller, picture);
    assert(Terrain.parse(readText(heights)).field.heights == [0.0, 0, 12, 12], status());
    assert(controller.undo());
    choose("mode", buildModes(BuildTool.terrain).length);
    controller.pickTerrain(controller.buildTerrains()[0]);
    assert(!exists(heights) && !exists(surface) && !controller.buildTerrains().length, status());
    assert(controller.undo() && exists(heights) && exists(surface));

    // Deleting the terrain's entity takes its heights along with its surface, so that the project still cooks.
    press("close");
    {
        import bluelava.designer.assets : EntityResources;
        auto textured = Terrain.parse(readText(heights));
        textured.material.texture = "grass.png";
        string plain = readText(heights);
        write(heights, textured.json());
        scope (exit) write(heights, plain);
        assert(EntityResources.scan(game).owners["asset/grass.png"].length == 1);
    }
    controller.viewportPick([controller.buildTerrains()[0].row], false, false);
    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assert(!controller.buildTerrains().length && !exists(heights) && !exists(surface));
    assert((new ContentCooker).cookProject(project).ok);
    assert(controller.undo() && exists(heights) && exists(surface) && controller.buildTerrains().length == 1);
    controller.onUiEvent(buttonEvent(modelerRoomToolIdentifier));

    // The tools turn with the scene, and closing them gives the inspector back.
    press("close");
    assert(!view.state.open && ui.visible["designer.modeler.inspector"] && !ui.visible[buildPrefix ~ "panel"]);
}

// A registered component that has no Designer helper.
unittest
{
    import bluelava.core.type_registry : TypeRegistry;
    import bluelava.core.types : Component, Editable, TypeRegistrationStatus;
    @Component("example.health")
    static struct Health
    {
        @Editable int points = 75;
        int runtimeCounter;
    }
    auto registry = new TypeRegistry;
    assert(registry.register!Health("example") == TypeRegistrationStatus.success);
    auto root = scratchDirectory("attach");
    scope (exit) rmdirRecurse(root);
    auto project = buildPath(root, "yard");
    writeBareProject(project, "yard", "Yard");
    auto game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    write(buildPath(game, "manifest.json"), `{"identifier":"yard","title":"Yard",
        "startupDomains":[{"identifier":"yard","name":"Yard"}],
        "startupInstances":[{"domainIdentifier":"yard","prefabIdentifier":"yard"}]}`);
    auto path = buildPath(game, "prefab", "yard.json");
    write(path, `{"identifier":"yard","custom":42,"entities":[
        {"localId":"hero","name":"Hero","components":[]},
        {"localId":"base","name":"Base","components":[],"extra":"keep"}]}`);
    string original = readText(path);
    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    FakeUi ui;
    DesignerController controller;
    void reopen()
    {
        assert(projects.open(project, error), error);
        ui = new FakeUi();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects, registry);
        controller.startup(null);
        controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
        foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
            if (ui.items[id].text == "Hero")
            {
                UiEvent event;
                event.kind = UiEventKind.collectionSelectionChanged;
                event.controlIdentifier = modelerHierarchyIdentifier;
                event.itemId = id;
                controller.onUiEvent(event);
                return;
            }
        assert(false);
    }
    JSONValue hero() { return parseJSON(readText(path))["entities"][0]; }
    reopen();
    pickAttachment(controller, ui, "HEALTH");
    auto field = DesignerController.propertyFieldIdentifier(0);
    assert(ui.texts[field] == "75");
    assert(hero()["components"][0]["properties"].object.length == 1);
    string attached = readText(path);
    assert(controller.undo() && readText(path) == original);
    assert(controller.redo() && readText(path) == attached);
    reopen();
    pickAttachment(controller, ui, "health");
    assert(ui.texts[attachError].canFind("already") && readText(path) == attached);
    reopen();
    foreach (id; ui.itemsByControl[modelerHierarchyIdentifier])
        if (ui.items[id].text.canFind("health"))
        {
            UiEvent event;
            event.kind = UiEventKind.collectionSelectionChanged;
            event.controlIdentifier = modelerHierarchyIdentifier;
            event.itemId = id;
            controller.onUiEvent(event);
            break;
        }
    controller.onUiEvent(buttonEvent(entityRemove));
    assert(hero()["components"].array.length == 0);
    assert(controller.undo() && readText(path) == attached);
    assert(controller.redo() && hero()["components"].array.length == 0);
    pickAttachment(controller, ui, "Link Base", "home");
    assert(hero()["relationships"][0]["targetLocalId"].str == "base");
    pickAttachment(controller, ui, "Create and link", "companion", "Buddy");
    assert(hero()["relationships"][1]["targetLocalId"].str == "buddy");
    assert(controller.undo() && parseJSON(readText(path))["entities"].array.length == 2);
    assert(controller.redo() && parseJSON(readText(path))["entities"].array.length == 3);
    auto file = buildPath(root, "sample.wav");
    write(file, "invalid audio");
    pickAttachment(controller, ui, "Load file");
    closeSelector(ui, controller, file);
    auto imported = buildPath(game, "audio", "imports", "sample.wav");
    assert(!exists(imported) && !hero()["components"].array.length);
    write(file, "RIFF\x2c\x00\x00\x00WAVEfmt \x10\x00\x00\x00" ~
        "\x01\x00\x01\x00\x80\xbb\x00\x00\x00\x77\x01\x00\x02\x00\x10\x00" ~
        "data\x08\x00\x00\x00\x00\x00\x00\x40\x00\xc0\x00\x00");
    pickAttachment(controller, ui, "Load file");
    closeSelector(ui, controller, file);
    auto sound = hero()["components"][0];
    assert(sound["typeIdentifier"].str == audioSourceComponentType);
    assert(sound["properties"]["resource"].str == "content://@audio:imports/sample.wav");
    assert(controller.undo() && !hero()["components"].array.length);
    assert(controller.redo());
    reopen();
    auto saved = parseJSON(readText(path));
    assert(saved["custom"].integer == 42 && saved["entities"][1]["extra"].str == "keep");
    assert(hero()["relationships"].array.length == 2 && hero()["components"][0] == sound);
    ui.texts[resourceSearch] = "sample.wav";
    controller.onUiEvent(buttonEvent(resourceNext));
    assert(ui.dropdownLabels[resourceList].length && ui.dropdownLabels[resourceList][0].canFind("Audio"));
    controller.onUiEvent(buttonEvent(resourceInspect));
    assert(ui.texts[assetReport].canFind("Hero"), ui.texts[assetReport]);
    reopen();
    controller.onUiEvent(buttonEvent(modelerDuplicateIdentifier));
    assert(parseJSON(readText(path))["entities"].array.length == 4);
    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assert(exists(imported) && exists(file));
    reopen();
    controller.onUiEvent(buttonEvent(modelerDeleteIdentifier));
    assert(!exists(imported) && exists(file));
    assert(controller.undo() && exists(imported));
    assert(controller.redo() && !exists(imported));
}
