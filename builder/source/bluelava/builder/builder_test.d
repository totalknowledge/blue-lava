// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.builder.builder_test;

import bluelava.builder.build_command;
import bluelava.builder.build_process : BuildProcess;
import bluelava.builder.builder;
import bluelava.builder.filesystem_browser;
import bluelava.builder.options;
import bluelava.builder.pages;
import bluelava.builder.projects;
import bluelava.builder.script_languages;
import bluelava.modules.ui.api;
import bluelava.sulfur.native;
version (Posix) import core.sys.posix.unistd : geteuid;
version (Posix) import std.file : symlink;
import std.algorithm.searching : canFind;
import std.conv : octal;
import std.datetime : DateTime, SysTime, UTC;
import std.file : exists, isDir, isFile, mkdirRecurse, readText, rmdirRecurse, setAttributes,
    tempDir, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, buildNormalizedPath, buildPath;
import std.string : indexOf;
import std.process : environment;
import std.typecons : BlackHole;

private string scratchDirectory(string name)
{
    string root = environment.get("TEST_TMPDIR", tempDir());
    string directory = buildPath(root, "builder-test-" ~ name);
    mkdirRecurse(directory);
    return directory;
}

// Options
unittest
{
    BuilderOptions options;
    string error;
    assert(parseBuilderOptions([], options, error));
    assert(options.projectPath.length == 0);
    assert(options.width == 1152 && options.height == 768 && options.frames == 0);

    assert(parseBuilderOptions(["examples/chess", "--cli", "/opt/bluelavacli", "--resources", "res",
        "--width", "800", "--height", "600", "--frames", "3"], options, error));
    assert(options.projectPath == "examples/chess");
    assert(options.cliExecutable == "/opt/bluelavacli");
    assert(options.resourceRoot == "res");
    assert(options.width == 800 && options.height == 600 && options.frames == 3);

    assert(parseBuilderOptions(["--project", "game"], options, error));
    assert(options.projectPath == "game");

    assert(parseBuilderOptions(["--help", "--bogus"], options, error));
    assert(options.showHelp);

    assert(!parseBuilderOptions(["one", "two"], options, error));
    assert(error.canFind("extra positional"));
    assert(!parseBuilderOptions(["one", "--project", "two"], options, error));
    assert(error.canFind("more than once"));
    assert(!parseBuilderOptions(["--bogus"], options, error));
    assert(error.canFind("unknown option"));
    assert(!parseBuilderOptions(["--cli"], options, error));
    assert(error.canFind("requires a value"));
    assert(!parseBuilderOptions(["--width", "0"], options, error));
    assert(error.canFind("--width"));
    assert(!parseBuilderOptions(["--height", "tall"], options, error));
    assert(error.canFind("--height"));
    assert(!parseBuilderOptions(["--frames", "-1"], options, error));
    assert(error.canFind("--frames"));
}

// Locating the CLI
unittest
{
    string directory = scratchDirectory("locate");
    scope (exit) rmdirRecurse(directory);
    string runfiles = buildPath(directory, "bluelava-builder.runfiles");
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
    mkdirRecurse(buildPath(installed, "builder"));
    write(buildPath(installed, "bin", cliExecutableName), "");
    search.runfilesRoots = null;
    search.executablePath = buildPath(installed, "builder", "bluelava-builder");
    assert(findCliExecutable(search, path, error));
    assert(path == buildNormalizedPath(installed, "bin", cliExecutableName));

    search.executablePath = buildPath(directory, "nowhere", "bluelava-builder");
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
}

unittest
{
    string root = scratchDirectory("project-details");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(!projects.naturalScrolling());
    auto ui = new FakeUi();
    auto controller = new BuilderController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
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

    string created;
    string error;
    assert(projects.createProject("Tide Pool", null, null, created, error), error);
    controller.startup(created);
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
    assert(ui.texts[browseAcceptIdentifier] == "Select Folder");
    controller.onUiEvent(browseListEvent(UiEventKind.collectionSelectionChanged, browseRow(ui, "out")));
    controller.onUiEvent(buttonEvent(browseAcceptIdentifier));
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
    UiControlDescription root = builderInterface();
    UiFailure failure;
    assert(validateUiDescription(root, failure) == UiStatus.success, failure.describe());

    auto menu = findDescription(root, buildMenuIdentifier);
    assert(menu !is null);
    assert(menu.kind == UiControlKind.dropdown && menu.dropdownKind == UiDropdownKind.menu);
    assert(menu.dropdownItems.length == 4);
    string[] buildLabels = ["Run", "Build and Run", "Build", "Clean"];
    ulong[] buildIds = [buildRunItem, buildBuildAndRunItem, buildBuildItem, buildCleanItem];
    foreach (index, label; buildLabels)
    {
        assert(menu.dropdownItems[index].id == buildIds[index], label);
        assert(menu.dropdownItems[index].label == label, label);
    }

    auto projectMenu = findDescription(root, projectMenuIdentifier);
    assert(projectMenu !is null && projectMenu.dropdownItems.length == 8);
    string[] menuLabels = ["New", "Add", "Import", "Export", "Move", "Remove from list", "Delete",
        "Projects directory"];
    foreach (index, label; menuLabels)
    {
        assert(projectMenu.dropdownItems[index].label == label, label);
    }
    assert((projectMenu.dropdownItems[3].flags & UiDropdownItemFlag.disabled) != 0);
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
        addDialogIdentifier, importDialogIdentifier, exportDialogIdentifier, moveDialogIdentifier,
        deleteDialogIdentifier, directoryDialogIdentifier, deleteButtonIdentifier])
    {
        assert(findDescription(root, identifier) !is null, identifier);
    }
    assert(findDescription(root, forceRecookIdentifier).text == "Clean Before Build");
    assert(findDescription(root, projectDescriptionIdentifier).textField.multiline);
    assert(findDescription(root, projectLicenseIdentifier).textField.multiline);
    assert(findDescription(root, projectPackageIdentifier).kind == UiControlKind.dropdown);
    assert(findDescription(root, projectPackageIdentifier).dropdownItems.length == 3);
    assert(findDescription(root, projectIconBrowseIdentifier).text == "Browse");
    assert(findDescription(root, "builder.project.heading") is null);
    assert(findDescription(root, outputBrowseIdentifier).text == "Browse");
    assert(findDescription(root, naturalScrollingIdentifier).text == "Natural scrolling");
    assert(findDescription(root, naturalScrollingIdentifier).value == 0);
    assert(findDescription(root, "builder.designer.inspector.title").text == "UI options");
    foreach (identifier; [pagesIdentifier, projectsPageIdentifier, designerPageIdentifier,
        scenePageIdentifier, scriptPageIdentifier, scriptLanguageIdentifier, scriptEditorIdentifier,
        scriptListIdentifier, scriptPolicyIdentifier, designerSelectionIdentifier, designerUiRootIdentifier,
        sceneSelectionIdentifier, scriptGameControl(scriptRuntimeWasm), scriptGameControl(scriptRuntimeJavaScript),
        scriptGameControl(scriptRuntimePython), scriptGameControl(scriptRuntimeJava),
        scriptGameControl(scriptRuntimeWasm, "compile"), scriptModAccessIdentifier,
        scriptEmbeddedEnabledIdentifier])
    {
        assert(findDescription(root, identifier) !is null, identifier);
    }
    assert(!descriptionContains(root, "Trust project scripts"));
    assert(!descriptionContains(root, "Force full recook"));
    assert(!descriptionContains(root, "moved"));
    auto language = findDescription(root, scriptLanguageIdentifier);
    assert(language.dropdownItems.length == scriptLanguages().length);
    assert(findDescription(root, scriptEditorIdentifier).textField.multiline);

    auto created = findDescription(root, newDialogIdentifier);
    assert(created.kind == UiControlKind.modal);
    assert(created.modalActions.length == 2);
    assert(created.modalActions[0].id == dialogAcceptAction && !created.modalActions[0].closes);
    assert(created.placement.absolute);

    auto browser = findDescription(root, browseDialogIdentifier);
    assert(browser !is null && browser.kind == UiControlKind.modal && browser.modalActions.length == 0);
    assert(findDescription(root, browseListIdentifier).collection.activation == UiCollectionActivation.doubleClick);
    assert(findDescription(root, browseSidebarIdentifier).collection.activation ==
        UiCollectionActivation.singleClick);
    assert(!findDescription(root, browseAcceptIdentifier).enabled);
    assert(findDescription(root, browseHiddenIdentifier).kind == UiControlKind.checkbox);
    assert(findDescription(root, exportBrowseIdentifier) !is null);
    assert(findDescription(root, moveBrowseIdentifier) !is null);
    assert(findDescription(root, directoryBrowseIdentifier) !is null);
}

private class FakeUi : BlackHole!UiCapability
{
    string[string] texts;
    double[string] values;
    bool[string] enabled;
    bool[string] modals;
    bool naturalScrolling;
    UiCollectionItem[ulong] items;
    ulong[] itemOrder;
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

    override UiStatus setNaturalScrolling(bool enabled)
    {
        naturalScrolling = enabled;
        return UiStatus.success;
    }

    override UiStatus setEnabled(UiControlHandle control, bool isEnabled)
    {
        enabled[nameOf(control)] = isEnabled;
        return UiStatus.success;
    }

    override UiStatus insertCollectionItem(UiControlHandle, const UiCollectionItem item)
    {
        items[item.id] = cast(UiCollectionItem) item;
        if (!itemOrder.canFind(item.id))
        {
            itemOrder ~= item.id;
        }
        return UiStatus.success;
    }

    override UiStatus removeCollectionItem(UiControlHandle, ulong itemId)
    {
        items.remove(itemId);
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

private class FakeRunner : BuildRunner
{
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
    auto controller = new BuilderController(ui, runner, "/bin/bluelavacli", projects);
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
    trust.controlIdentifier = scriptGameControl(scriptRuntimeWasm, "compile");
    trust.value = 1;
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
    controller.buildFinished(0);
    assert(runner.started[1] == "run");
    assert(ui.texts[statusIdentifier].canFind("Running"));
    controller.buildFinished(0);
    assert(ui.texts[statusIdentifier] == "Run finished.");

    runner.running = false;
    runner.refuse = true;
    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(ui.texts[statusIdentifier].canFind("no such program"));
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

    string error;
    assert(process.start(["/bin/sh", "-c", "echo one; echo two 1>&2; exit 3"], error), error);
    assert(process.isRunning());
    assert(!process.start(["/bin/true"], error));
    assert(error.canFind("already running"));
    for (int attempt = 0; attempt < 500 && finishedStatus == int.min; ++attempt)
    {
        assert(sulfur_event_loop_wait_timeout(loop, 10_000_000) == SULFUR_STATUS_SUCCESS);
    }
    assert(finishedStatus == 3);
    assert(!process.isRunning());
    assert(output.canFind("one\n") && output.canFind("two\n"));

    finishedStatus = int.min;
    assert(!process.start(["/nonexistent/bluelavacli"], error));
    assert(error.canFind("unable to start"));
    assert(!process.isRunning());

    assert(process.start(["/bin/sh", "-c", "sleep 30"], error), error);
    process.cancel();
    assert(!process.isRunning());
    assert(finishedStatus == int.min);

    auto unattached = new BuildProcess(null, (const(char)[] text) {}, (int status) {});
    assert(!unattached.start(["/bin/true"], error));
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
    mkdirRecurse(buildPath(sdk, "builder"));
    mkdirRecurse(buildPath(sdk, "cli"));
    write(buildPath(sdk, "builder", "BUILD.bazel"), "");
    write(buildPath(sdk, "cli", "BUILD.bazel"), "");
    write(buildPath(sdk, "MODULE.bazel"), "module(\n    name = \"blue-lava\",\n)\n");
    assert(findBlueLavaRoot([buildPath(sdk, "nested", "down")]) == sdk);
    assert(findBlueLavaRoot([buildPath(root, "missing")]) is null);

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
    assert(defaultBuilderSettingsPath() == buildPath(root, "blue-lava", "builder.json"));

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

// Project commands in the window update the list and the open project used by Build bundle
unittest
{
    string root = scratchDirectory("project-ui");
    scope (exit) rmdirRecurse(root);
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto runner = new FakeRunner();
    auto controller = new BuilderController(ui, runner, "/bin/bluelavacli", projects);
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
    assert(ui.itemOrder.length == 1);
    assert(ui.texts[statusIdentifier].canFind("Created harbor"));
    assert(projects.openProjectPath().length == 0);

    ui.selectProject(created);
    UiEvent opened;
    opened.kind = UiEventKind.collectionActivated;
    opened.controlIdentifier = projectListIdentifier;
    opened.itemId = ui.selected[0];
    controller.onUiEvent(opened);
    assert(projects.openProjectPath() == created);
    assert(ui.texts[openProjectIdentifier].canFind("Harbor"));
    assert(ui.items[ui.itemOrder[0]].text.canFind("(open)"));

    controller.onUiEvent(menuEvent(buildBuildItem));
    assert(runner.started.length >= 3 && runner.started[2] == created);
    runner.running = false;
    runner.started = null;

    string outside = buildPath(root, "dock");
    writeBareProject(outside, "dock", "Dock", "cooked");
    controller.onUiEvent(projectMenuEvent(projectAddItem));
    ui.texts[addPathIdentifier] = outside;
    controller.onUiEvent(dialogEvent(addDialogIdentifier));
    assert(projects.isListed(outside));
    assert(ui.itemOrder.length == 2);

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
    ui.texts[addPathIdentifier] = exported;
    controller.onUiEvent(dialogEvent(addDialogIdentifier));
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
    auto controller2 = new BuilderController(ui2, new FakeRunner(), "/bin/bluelavacli", catalog);
    controller2.startup(commandLine);
    assert(catalog.openProjectPath() == commandLine);
    assert(catalog.isListed(commandLine));
    assert(ui2.texts[openProjectIdentifier].canFind("From CLI"));

    controller2.startup(buildPath(root, "not-a-project"));
    assert(ui2.texts[statusIdentifier].canFind("not a Blue Lava project"));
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

    ScriptSyntax dlanguage;
    assert(languageById("d", dlanguage));
    ScriptToken[] tokens = tokenize(dlanguage, "void start() // note\n{ return \"go\"; }\n");
    bool sawKeyword;
    bool sawComment;
    bool sawString;
    foreach (token; tokens)
    {
        if (token.kind == ScriptToken.Kind.keyword && token.text == "void")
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
    auto controller = new BuilderController(ui, new FakeRunner(), "/bin/bluelavacli", catalog);
    controller.startup(project);
    assert(ui.texts[scriptBuildIdentifier].canFind(scriptBuildScript));
    assert(ui.texts[scriptDetailsIdentifier].canFind("WebAssembly"));
    assert(ui.texts[scriptEditorIdentifier].canFind("void start()"));
    assert(ui.texts[scriptPolicyIdentifier].canFind("sandboxed"));

    ulong scriptId;
    foreach (id, item; ui.items)
    {
        if (item.text.canFind("start.d"))
        {
            scriptId = id;
        }
    }
    assert(scriptId != 0);
    UiEvent opened;
    opened.kind = UiEventKind.collectionActivated;
    opened.controlIdentifier = scriptListIdentifier;
    opened.itemId = scriptId;
    controller.onUiEvent(opened);
    assert(ui.texts[scriptEditorIdentifier].canFind("module start"));

    controller.onUiEvent(buttonEvent("builder.designer.tool.button"));
    assert(ui.texts[designerSelectionIdentifier].canFind("button"));

    ui.texts[scriptModIdIdentifier] = "mod.example";
    controller.onUiEvent(buttonEvent(scriptModAllowIdentifier));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Allowed mods: mod.example"));
    controller.onUiEvent(buttonEvent(scriptModDenyIdentifier));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Denied mods: mod.example"));
    assert(!ui.texts[scriptPolicyIdentifier].canFind("Allowed mods: mod.example"));
    controller.onUiEvent(buttonEvent(scriptModClearIdentifier));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Allowed mods: none"));
    assert(ui.texts[scriptPolicyIdentifier].canFind("Denied mods: none"));

    foreach (runtime; [scriptRuntimeWasm, scriptRuntimeJavaScript, scriptRuntimePython, scriptRuntimeJava])
    {
        UiEvent disableRuntime;
        disableRuntime.kind = UiEventKind.checkboxChanged;
        disableRuntime.controlIdentifier = scriptGameControl(runtime);
        disableRuntime.value = 0;
        controller.onUiEvent(disableRuntime);
    }
    UiEvent disableEmbedded;
    disableEmbedded.kind = UiEventKind.checkboxChanged;
    disableEmbedded.controlIdentifier = scriptEmbeddedEnabledIdentifier;
    disableEmbedded.value = 0;
    controller.onUiEvent(disableEmbedded);
    assert(ui.texts[scriptPolicyIdentifier].canFind("--no-scripts is on"));
    assert(ui.texts[designerUiRootIdentifier].canFind("project/game/ui"));
}

private string[] browseFileNames(FakeUi ui)
{
    string[] names;
    foreach (id; ui.itemOrder)
    {
        string text = ui.items[id].text;
        ptrdiff_t marker = indexOf(text, "  ·  ");
        if (marker > 0)
        {
            names ~= text[0 .. marker];
        }
    }
    return names;
}

private ulong browseRow(FakeUi ui, string name)
{
    string prefix = name ~ "  ·  ";
    foreach (id; ui.itemOrder)
    {
        string text = ui.items[id].text;
        if (text == name || (text.length >= prefix.length && text[0 .. prefix.length] == prefix))
        {
            return id;
        }
    }
    assert(false, name);
}

private UiEvent browseListEvent(UiEventKind kind, ulong itemId)
{
    UiEvent event;
    event.kind = kind;
    event.controlIdentifier = browseListIdentifier;
    event.itemId = itemId;
    return event;
}

// Directory listing, sorting, filters, and path selection use the real filesystem
unittest
{
    string root = scratchDirectory("browser-model");
    scope (exit) rmdirRecurse(root);
    string notes = buildPath(root, "notes");
    mkdirRecurse(notes);
    write(buildPath(root, "a.txt"), "hello");
    write(buildPath(root, "b.txt"), "xy");
    write(buildPath(root, ".secret"), "hide");
    version (Posix)
    {
        symlink(buildPath(root, "missing-target"), buildPath(root, "broken"));
    }
    else
    {
        write(buildPath(root, "broken"), "not a directory");
    }

    DirectorySnapshot listing = readDirectoryListing(root, false);
    assert(listing.error.length == 0, listing.error);
    assert(listing.directory == absolutePath(root));
    auto sorted = sortBrowseEntries(listing.entries, BrowseSortColumn.name, true);
    assert(sorted[0].name == "notes" && sorted[0].directory && sorted[0].typeLabel == "Folder");
    assert(!sorted[0].hasSize);
    assert(browseRowText(sorted[0]).canFind("—"));
    string[] names;
    foreach (entry; sorted)
    {
        names ~= entry.name;
    }
    assert(names.canFind("a.txt") && names.canFind("b.txt") && names.canFind("broken"));
    assert(!names.canFind(".secret"));
    bool sawA;
    foreach (entry; sorted)
    {
        if (entry.name == "a.txt")
        {
            sawA = true;
            assert(entry.typeLabel == ".txt" && entry.hasSize && entry.size == 5);
            assert(browseRowText(entry).canFind("5 B"));
            assert(entry.path == buildNormalizedPath(absolutePath(root), "a.txt"));
        }
    }
    assert(sawA);

    DirectorySnapshot hidden = readDirectoryListing(root, true);
    bool sawSecret;
    foreach (entry; hidden.entries)
    {
        if (entry.name == ".secret")
        {
            sawSecret = true;
        }
    }
    assert(sawSecret);

    DirectorySnapshot missing = readDirectoryListing(buildPath(root, "nope"), false);
    assert(missing.error.length != 0 && missing.entries.length == 0);
    DirectorySnapshot broken = readDirectoryListing(buildPath(root, "broken"), false);
    assert(broken.error.length != 0);
    string locked = buildPath(root, "locked");
    mkdirRecurse(locked);
    bool lockedDown;
    version (Posix)
    {
        if (geteuid() != 0)
    {
        try
        {
            setAttributes(locked, 0);
            lockedDown = true;
        }
        catch (Exception)
        {
        }
    }
    }
    scope (exit)
    {
        if (lockedDown)
        {
            setAttributes(locked, octal!755);
        }
    }
    if (lockedDown)
    {
        DirectorySnapshot denied = readDirectoryListing(locked, false);
        assert(denied.error.length != 0, denied.directory);
        assert(denied.entries.length == 0);
    }

    BrowseEntry folderEntry;
    folderEntry.name = "m";
    folderEntry.directory = true;
    folderEntry.typeLabel = "Folder";
    BrowseEntry small;
    small.name = "a.txt";
    small.typeLabel = ".txt";
    small.size = 10;
    small.modified = SysTime(DateTime(2020, 1, 1), UTC());
    BrowseEntry large;
    large.name = "b.txt";
    large.typeLabel = ".txt";
    large.size = 2;
    large.modified = SysTime(DateTime(2024, 1, 1), UTC());
    auto byName = sortBrowseEntries([large, folderEntry, small], BrowseSortColumn.name, true);
    assert(byName[0].name == "m" && byName[1].name == "a.txt" && byName[2].name == "b.txt");
    auto byNameDesc = sortBrowseEntries([small, folderEntry, large], BrowseSortColumn.name, false);
    assert(byNameDesc[0].name == "m" && byNameDesc[1].name == "b.txt" && byNameDesc[2].name == "a.txt");
    auto bySize = sortBrowseEntries([small, folderEntry, large], BrowseSortColumn.size, true);
    assert(bySize[0].name == "m" && bySize[1].name == "b.txt" && bySize[2].name == "a.txt");
    auto byDate = sortBrowseEntries([large, folderEntry, small], BrowseSortColumn.modified, true);
    assert(byDate[1].name == "a.txt" && byDate[2].name == "b.txt");

    assert(isFilesystemRoot("/") && parentDirectory("/").length == 0);
    assert(parentDirectory(root) == dirNameOf(root));
    string start = browseStartDirectory(buildPath(root, "a.txt"), null);
    assert(start == absolutePath(root));
    assert(browseStartDirectory(buildPath(root, "missing-child"), null) == absolutePath(root));
    string fallen = browseStartDirectory(buildPath(root, "missing", "child"), null);
    string home = homeDirectory();
    if (home.length != 0 && isDir(home))
    {
        assert(fallen == absolutePath(home));
    }
    else
    {
        assert(isFilesystemRoot(fallen));
    }
    assert(browseStartDirectory(null, root) == absolutePath(root));

    BrowseChoice current = chooseBrowseTarget(BrowseMode.selectDirectory, root, null, null);
    assert(current.valid && current.path == absolutePath(root));
    BrowseChoice created = chooseBrowseTarget(BrowseMode.selectDirectory, root, "brand-new", null);
    assert(created.valid && created.path == buildNormalizedPath(absolutePath(root), "brand-new"));
    BrowseChoice fileAsFolder = chooseBrowseTarget(BrowseMode.selectDirectory, root, "a.txt", null);
    assert(!fileAsFolder.valid);
    BrowseChoice opened = chooseBrowseTarget(BrowseMode.selectFile, root, "a.txt", [".txt"]);
    assert(opened.valid && opened.path == buildNormalizedPath(absolutePath(root), "a.txt"));
    BrowseChoice filtered = chooseBrowseTarget(BrowseMode.selectFile, root, "a.txt", [".json"]);
    assert(!filtered.valid);
    BrowseChoice saved = chooseBrowseTarget(BrowseMode.saveFile, root, "map", [".blproj"]);
    assert(saved.valid && !saved.overwrite);
    assert(saved.path == buildNormalizedPath(absolutePath(root), "map.blproj"));
    BrowseChoice replace = chooseBrowseTarget(BrowseMode.saveFile, root, "a.txt", null);
    assert(replace.valid && replace.overwrite && replace.path.canFind("a.txt"));

    BrowseHistory history;
    history.record("/projects", "/projects/notes");
    assert(history.previous() == "/projects");
    assert(history.retreat("/projects/notes") == "/projects");
    assert(history.next() == "/projects/notes");
    assert(history.advance("/projects") == "/projects/notes");

    string error;
    string first = createChildDirectory(root, error);
    assert(first == buildNormalizedPath(absolutePath(root), "New Folder"), error);
    assert(isDir(first));
    string second = createChildDirectory(root, error);
    assert(second == buildNormalizedPath(absolutePath(root), "New Folder 2"), error);

    foreach (shortcut; browseShortcuts(root))
    {
        assert(isDir(shortcut.path), shortcut.path);
    }
}

private string dirNameOf(string path)
{
    import std.path : dirName;

    return dirName(absolutePath(path));
}

// Browse opens on the caller path, navigates the real filesystem, and writes a path only on confirm
unittest
{
    string root = scratchDirectory("browser-ui");
    scope (exit) rmdirRecurse(root);
    string tree = buildPath(root, "tree");
    string notes = buildPath(tree, "notes");
    mkdirRecurse(notes);
    write(buildPath(notes, "inside.txt"), "in");
    write(buildPath(tree, "a.txt"), "hello");
    write(buildPath(tree, "b.txt"), "xy");
    write(buildPath(tree, ".secret"), "hide");

    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    auto ui = new FakeUi();
    auto controller = new BuilderController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);

    ui.texts[newLocationIdentifier] = "";
    controller.onUiEvent(buttonEvent(newBrowseIdentifier));
    assert(ui.modals[browseDialogIdentifier]);
    assert(ui.texts[browsePathIdentifier] == browseStartDirectory("", projects.projectsDirectory()));
    assert(isDir(ui.texts[browsePathIdentifier]));
    controller.onUiEvent(buttonEvent(browseCancelIdentifier));
    assert(!ui.modals[browseDialogIdentifier]);
    assert(ui.texts[newLocationIdentifier] == "");

    ui.texts[newLocationIdentifier] = tree;
    controller.onUiEvent(buttonEvent(newBrowseIdentifier));
    assert(ui.texts[browsePathIdentifier] == absolutePath(tree));
    assert(ui.enabled[browseAcceptIdentifier]);
    assert(ui.enabled[browseUpIdentifier]);
    string[] names = browseFileNames(ui);
    assert(names == ["notes", "a.txt", "b.txt"]);
    assert(!names.canFind(".secret"));
    ulong notesId = browseRow(ui, "notes");
    ulong fileId = browseRow(ui, "a.txt");
    assert(ui.items[notesId].icon == browseFolderIcon);
    assert(ui.items[fileId].icon == browseFileIcon);

    ui.texts[browsePathIdentifier] = buildPath(tree, "nope");
    controller.onUiEvent(buttonEvent(browsePathIdentifier));
    assert(ui.modals[browseDialogIdentifier]);
    assert(ui.texts[browseErrorIdentifier].length != 0);
    assert(ui.texts[browsePathIdentifier] == absolutePath(tree));
    assert(ui.texts[newLocationIdentifier] == tree);

    controller.onUiEvent(browseListEvent(UiEventKind.collectionActivated, notesId));
    assert(ui.texts[browsePathIdentifier] == absolutePath(notes));
    assert(browseFileNames(ui) == ["inside.txt"]);
    controller.onUiEvent(buttonEvent(browseUpIdentifier));
    assert(ui.texts[browsePathIdentifier] == absolutePath(tree));
    controller.onUiEvent(buttonEvent(browseBackIdentifier));
    assert(ui.texts[browsePathIdentifier] == absolutePath(notes));
    controller.onUiEvent(buttonEvent(browseForwardIdentifier));
    assert(ui.texts[browsePathIdentifier] == absolutePath(tree));

    UiEvent showHidden;
    showHidden.kind = UiEventKind.checkboxChanged;
    showHidden.controlIdentifier = browseHiddenIdentifier;
    showHidden.value = 1;
    controller.onUiEvent(showHidden);
    assert(browseFileNames(ui).canFind(".secret"));
    controller.onUiEvent(buttonEvent(browseNameHeaderIdentifier));
    string[] descending = browseFileNames(ui);
    assert(descending[0] == "notes");
    assert(descending[$ - 1] == ".secret");

    controller.onUiEvent(browseListEvent(UiEventKind.collectionSelectionChanged, browseRow(ui, "a.txt")));
    assert(!ui.enabled[browseAcceptIdentifier]);
    controller.onUiEvent(browseListEvent(UiEventKind.collectionSelectionChanged, browseRow(ui, "notes")));
    assert(ui.texts[browseSelectionIdentifier] == absolutePath(notes));
    assert(ui.enabled[browseAcceptIdentifier]);
    controller.onUiEvent(buttonEvent(browseCancelIdentifier));
    assert(ui.texts[newLocationIdentifier] == tree);
    assert(!ui.modals[browseDialogIdentifier]);

    ui.texts[newLocationIdentifier] = tree;
    controller.onUiEvent(buttonEvent(newBrowseIdentifier));
    UiEvent dismissed;
    dismissed.kind = UiEventKind.modalClosed;
    dismissed.controlIdentifier = browseDialogIdentifier;
    dismissed.closeReason = UiModalCloseReason.escape;
    controller.onUiEvent(dismissed);
    assert(ui.texts[newLocationIdentifier] == tree);
    assert(!ui.modals[browseDialogIdentifier]);

    controller.onUiEvent(buttonEvent(newBrowseIdentifier));
    controller.onUiEvent(browseListEvent(UiEventKind.collectionSelectionChanged, browseRow(ui, "notes")));
    controller.onUiEvent(buttonEvent(browseAcceptIdentifier));
    assert(ui.texts[newLocationIdentifier] == absolutePath(notes));
    assert(!ui.modals[browseDialogIdentifier]);

    ui.texts[newLocationIdentifier] = tree;
    controller.onUiEvent(buttonEvent(newBrowseIdentifier));
    controller.onUiEvent(buttonEvent(browseNewFolderIdentifier));
    string created = buildNormalizedPath(absolutePath(tree), "New Folder");
    assert(isDir(created));
    assert(browseFileNames(ui).canFind("New Folder"));
    assert(ui.texts[browseSelectionIdentifier] == created);
    controller.onUiEvent(buttonEvent(browseCancelIdentifier));
    assert(ui.texts[newLocationIdentifier] == tree);

    controller.onUiEvent(buttonEvent(newBrowseIdentifier));
    ulong shortcut;
    foreach (id; ui.itemOrder)
    {
        if (ui.items[id].text == "Computer" || ui.items[id].text == "Home")
        {
            shortcut = id;
        }
    }
    if (shortcut != 0)
    {
        UiEvent jump;
        jump.kind = UiEventKind.collectionActivated;
        jump.controlIdentifier = browseSidebarIdentifier;
        jump.itemId = shortcut;
        string before = ui.texts[browsePathIdentifier];
        controller.onUiEvent(jump);
        assert(isDir(ui.texts[browsePathIdentifier]));
        assert(ui.texts[browsePathIdentifier] != before);
        controller.onUiEvent(buttonEvent(browseBackIdentifier));
        assert(ui.texts[browsePathIdentifier] == before);
    }
    controller.onUiEvent(buttonEvent(browseCancelIdentifier));

    ui.texts[addPathIdentifier] = tree;
    controller.openBrowser(addPathIdentifier, BrowseMode.selectFile, "Open", [".txt"]);
    assert(ui.texts[browseAcceptIdentifier] == "Open");
    assert(!ui.enabled[browseAcceptIdentifier]);
    controller.onUiEvent(browseListEvent(UiEventKind.collectionActivated, browseRow(ui, "a.txt")));
    assert(ui.texts[addPathIdentifier] == buildNormalizedPath(absolutePath(tree), "a.txt"));
    assert(!ui.modals[browseDialogIdentifier]);

    ui.texts[exportDestinationIdentifier] = tree;
    controller.openBrowser(exportDestinationIdentifier, BrowseMode.saveFile, "Save", [".txt"]);
    assert(ui.texts[browseAcceptIdentifier] == "Save");
    ui.texts[browseSelectionIdentifier] = "a.txt";
    UiEvent typed;
    typed.kind = UiEventKind.textChanged;
    typed.controlIdentifier = browseSelectionIdentifier;
    typed.text = "a.txt";
    controller.onUiEvent(typed);
    controller.onUiEvent(buttonEvent(browseAcceptIdentifier));
    assert(ui.modals[browseDialogIdentifier]);
    assert(ui.texts[browseErrorIdentifier].canFind("already exists"));
    assert(ui.texts[exportDestinationIdentifier] == tree);
    controller.onUiEvent(buttonEvent(browseAcceptIdentifier));
    assert(ui.texts[exportDestinationIdentifier] == buildNormalizedPath(absolutePath(tree), "a.txt"));
    assert(!ui.modals[browseDialogIdentifier]);
}

// A directory read is delivered on the event loop instead of blocking the caller
unittest
{
    string root = scratchDirectory("browser-async");
    scope (exit) rmdirRecurse(root);
    write(buildPath(root, "visible.txt"), "x");
    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_context_destroy(events);
    sulfur_event_loop* loop;
    assert(sulfur_event_loop_create(events, null, &loop) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_loop_destroy(loop);

    bool done;
    ulong generation;
    DirectorySnapshot snapshot;
    auto session = new DirectoryReadSession(loop, (BrowseRead read) {
        done = true;
        generation = read.generation;
        snapshot = read.snapshot;
    });
    scope (exit) session.stop();
    BrowseRead read;
    read.generation = 7;
    read.requested = root;
    session.request(read);
    assert(!done);
    for (int attempt = 0; attempt < 500 && !done; ++attempt)
    {
        assert(sulfur_event_loop_wait_timeout(loop, 10_000_000) == SULFUR_STATUS_SUCCESS);
    }
    assert(done);
    assert(generation == 7);
    assert(snapshot.error.length == 0, snapshot.error);
    bool found;
    foreach (entry; snapshot.entries)
    {
        if (entry.name == "visible.txt")
        {
            found = true;
        }
    }
    assert(found);
}
