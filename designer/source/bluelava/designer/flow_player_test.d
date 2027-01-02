// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// Assembles a game in the Flow Editor alone, cooks it and plays it in Player, which has to go where the graph
/// says.
module bluelava.designer.flow_player_test;

import bluelava.cooking.cooker : ContentCooker;
import bluelava.core.context : EngineContext;
import bluelava.core.manifest;
import bluelava.core.modules;
import bluelava.core.session : SessionState;
import bluelava.designer.build_command;
import bluelava.designer.designer;
import bluelava.designer.flow;
import bluelava.designer.flow_panel : FlowCanvas, FlowCanvasListener;
import bluelava.designer.options;
import bluelava.designer.pages;
import bluelava.designer.projects : ProjectCatalog;
import bluelava.modules.ui.api;
import bluelava.modules.ui.manager : UiInterfaceManager, UiManagerAccess;
import bluelava.modules.window.api : WindowRequest;
import bluelava.player.headless_providers : registerHeadlessProviders;
import bluelava.player.options : PlayerOptions;
import bluelava.sulfur.native;
import bluelava.player.player : adoptGameDatabase, applyGame, createPlayerContext, runLocalAuthority;
import bluelava.wardrobe;
import std.algorithm.searching : canFind, startsWith;
import std.conv : to;
import std.file : dirEntries, exists, mkdirRecurse, readText, rmdirRecurse, SpanMode, tempDir, write;
import std.path : buildPath;
import std.process : environment;
import std.typecons : BlackHole;

/// The controls of an interface without a window, for the Designer and for Player.
private class Controls : BlackHole!UiCapability
{
    string[ulong] names;
    ulong[string] handles;
    string[string] texts;
    bool[string] visible;
    string[][string] choices;
    ulong[string] chosen;
    UiEventListener[] listeners;

    final string nameOf(UiControlHandle control)
    {
        return names.get(control.value, null);
    }

    override UiControlHandle findControl(string identifier)
    {
        if (identifier !in handles)
        {
            handles[identifier] = handles.length + 1;
            names[handles[identifier]] = identifier;
        }
        return UiControlHandle(handles[identifier]);
    }

    override UiStatus createControl(UiControlHandle, const UiControlDescription description, out UiControlHandle control,
        out UiFailure failure)
    {
        void add(const UiControlDescription item)
        {
            cast(void) findControl(item.identifier);
            texts[item.identifier] = item.text;
            visible[item.identifier] = item.visible;
            foreach (child; item.children)
            {
                add(child);
            }
        }
        add(description);
        control = findControl(description.identifier);
        return UiStatus.success;
    }

    override bool destroyControl(UiControlHandle) { return true; }
    override void addEventListener(UiEventListener listener) { listeners ~= listener; }

    override UiStatus text(UiControlHandle control, out string text)
    {
        text = texts.get(nameOf(control), null);
        return UiStatus.success;
    }

    override UiStatus setText(UiControlHandle control, string text)
    {
        texts[nameOf(control)] = text;
        return UiStatus.success;
    }

    override UiStatus setVisible(UiControlHandle control, bool shown)
    {
        visible[nameOf(control)] = shown;
        return UiStatus.success;
    }

    override UiStatus setDropdownItems(UiControlHandle control, const UiDropdownItem[] items)
    {
        choices[nameOf(control)] = null;
        foreach (item; items)
        {
            choices[nameOf(control)] ~= item.label;
        }
        return UiStatus.success;
    }
}

private final class PlayerControls : Controls, EngineModule, ModuleLifecycle, UiManagerAccess, UiScaleAccess
{
    private UiScaling scaling;

    private EngineContext context;
    private UiInterfaceManager manager;

    this(EngineContext context) { this.context = context; }

    bool initializeModule()
    {
        manager = new UiInterfaceManager(context, this);
        return true;
    }

    bool startModule() { return true; }
    /// What the player does, one thing in each tick, and what went wrong.
    void delegate()[] doings;
    string failure;

    bool executeModule(ulong) { return true; }

    static extern(C) sulfur_status onTick(sulfur_runtime*, const(sulfur_runtime_context)*, void* user)
    {
        try
        {
            (cast(PlayerControls) user).tick();
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void tick()
    {
        manager.updatePendingExit();
        if (doings.length != 0)
        {
            auto next = doings[0];
            doings = doings[1 .. $];
            try
            {
                next();
            }
            catch (Throwable thrown)
            {
                failure = thrown.msg;
                doings = null;
                cast(void) context.session().requestExit();
            }
        }
    }

    void shutdownModule()
    {
        if (manager !is null)
        {
            manager.destroy();
            manager = null;
        }
    }

    void destroyModule() { shutdownModule(); }
    UiInterfaceManager uiManager() { return manager; }
    UiStatus setUiScale(double) { return UiStatus.success; }
    double uiScale() { return 1; }
    UiStatus setTextScale(double) { return UiStatus.success; }
    double textScale() { return 1; }
    UiStatus setLayoutScaling(const UiScaling wanted)
    {
        scaling = wanted;
        return UiStatus.success;
    }
    UiScaling layoutScaling() { return scaling; }

    void click(UiControlHandle control)
    {
        UiEvent event;
        event.kind = UiEventKind.activated;
        event.control = control;
        event.controlIdentifier = nameOf(control);
        foreach (listener; listeners.dup)
        {
            listener.onUiEvent(event);
        }
    }
}

private final class Pointer : FlowCanvas
{
    FlowCanvasListener listener;
    FlowGraph graph;
    FlowEdge[] edges;

    void setListener(FlowCanvasListener listener) { this.listener = listener; }
    void show(FlowGraph graph, FlowEdge[] edges, size_t, size_t, const bool[])
    {
        this.graph = graph;
        this.edges = edges;
    }
    void setVisible(bool) {}
    void fit() {}
    void restart() {}
    void reveal(size_t) {}

    void connect(string from, string to)
    {
        assert(graph.find(from) != size_t.max && graph.find(to) != size_t.max, from ~ " " ~ to);
        listener.flowConnected(graph.find(from), graph.find(to));
    }
}

private final class NoRunner : BlackHole!BuildRunner
{
}

private ModuleRegistrationStatus registerProviders(EngineContext context, const PlayerOptions options,
    WindowRequest window)
{
    auto status = registerHeadlessProviders(context, options, window);
    if (status != ModuleRegistrationStatus.success)
    {
        return status;
    }
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.ui.flow-test";
    descriptor.displayName = "Flow test UI";
    descriptor.description = "Controls without a window";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.providedCapabilities = [uiCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.instanceFactory = () => cast(EngineModule) new PlayerControls(context);
    return context.modules().registerDescriptor(descriptor);
}

unittest
{
    string root = buildPath(environment.get("TEST_TMPDIR", tempDir()), "flow-player");
    if (exists(root))
    {
        rmdirRecurse(root);
    }
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "assembled");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(game);
    write(buildPath(project, "project.json"), `{"projectIdentifier":"assembled","displayName":"Assembled",` ~
        `"buildRoot":"build","bundleRoot":"bundle"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"assembled","title":"Assembled","version":"1.0.0",` ~
        `"license":"MIT","engineCompatibility":{"minimum":"0.1.0"},"supportedEnvironments":["client","headless"],` ~
        `"startupDomains":[{"identifier":"menu","name":"Menu","stepMode":"fixed","fixedDeltaNanoseconds":16666667},` ~
        `{"identifier":"world","name":"World","stepMode":"fixed","fixedDeltaNanoseconds":16666667}],` ~
        `"session":{"startInMainMenu":true,` ~
        `"menuDomains":["menu"],"gameplayDomains":["world"]}}`);

    auto ui = new Controls;
    auto controller = new DesignerController(ui, new NoRunner, "/bin/bluelavacli",
        new ProjectCatalog(buildPath(root, "settings.json"), root));
    auto pointer = new Pointer;
    controller.attachFlowCanvas(pointer);
    controller.startup(project);
    scope (exit) controller.flow().stop();

    void press(string identifier)
    {
        UiEvent event;
        event.kind = UiEventKind.activated;
        event.controlIdentifier = identifier;
        controller.onUiEvent(event);
    }
    void addScreen(string name)
    {
        press(flowAddScreenIdentifier);
        ui.texts[designerNewNameIdentifier] = name;
        UiEvent accepted;
        accepted.kind = UiEventKind.modalResult;
        accepted.controlIdentifier = designerNewDialogIdentifier;
        accepted.actionId = dialogAcceptAction;
        controller.onUiEvent(accepted);
        assert(pointer.graph.find("screen/" ~ name) != size_t.max, name);
    }
    void pick(string list, string label)
    {
        UiEvent event;
        event.kind = UiEventKind.dropdownSelectionChanged;
        event.controlIdentifier = list;
        foreach (index, known; ui.choices.get(list, null))
        {
            event.itemId = known == label ? index + 1 : event.itemId;
        }
        assert(event.itemId != 0, label ~ " is not in " ~ ui.choices.get(list, null).to!string);
        controller.onUiEvent(event);
    }

    press(moduleScriptIdentifier);
    controller.flow().finish();
    foreach (name; ["title", "help", "board", "pause"])
    {
        addScreen(name);
    }
    pointer.connect("start", "screen/title");
    pointer.connect("screen/title", "screen/help");
    pointer.connect("screen/help", "screen/title");
    pick(flowActionIdentifier, "Back");
    pointer.connect("screen/title", "session/active");
    pick(flowButtonIdentifier, "New button: Playing");
    // The game's own screen takes the place of the title when it starts.
    pick(flowActionStepIdentifier, "Add an action");
    pick(flowActionIdentifier, "Show board");
    pointer.connect("screen/board", "screen/pause");
    pick(flowActionIdentifier, "Push overlay…");
    pick(flowTargetIdentifier, "pause");
    press(flowAddButtonIdentifier);
    ui.texts[flowTextIdentifier] = "Quit";
    pick(flowActionIdentifier, "Quit game");
    pointer.connect("screen/pause", "screen/help");
    pick(flowActionIdentifier, "Pop overlay");
    pointer.listener.flowNodeMoved(pointer.graph.find("screen/help"), 500, 500);

    // What the cooked game has does not depend on where the steps are.
    auto cooker = new ContentCooker;
    auto report = cooker.cookProject(project);
    assert(report.ok, report.diagnostics.to!string);

    PlayerOptions options;
    options.headless = true;
    options.gamePath = report.packages[0].databasePath;
    string error;
    GameDatabase database;
    assert(openGameDatabase(options.gamePath, null, database, error), error);
    auto context = createPlayerContext(options, database.manifest.title, &registerProviders);
    scope (exit) context.destroy();
    assert(adoptGameDatabase(context, database, error), error);
    context.persistence().setLocalAuthority(true);
    assert(applyGame(context, options, database, error), error);
    auto player = cast(PlayerControls) context.modules().capabilityProvider(uiCapability);
    assert(player !is null);

    // Each screen has a button that the others do not have.
    enum marks = ["new-game": "title", "title": "help", "pause": "board", "help": "pause"];
    UiInterfaceHandle[string] shown()
    {
        UiInterfaceHandle[string] found;
        foreach (handle; player.uiManager().listInterfaces())
        {
            if (!player.visible[player.nameOf(player.uiManager().interfaceRoot(handle))])
            {
                continue;
            }
            foreach (mark; ["new-game", "title", "pause", "help"])
            {
                if (player.uiManager().findControlInInterface(handle, mark).isValid())
                {
                    found[marks[mark]] = handle;
                    break;
                }
            }
        }
        return found;
    }
    // Clicks a button and goes the way that the graph has for it.
    void follow(string screen, string button, string to, string[] visible)
    {
        bool drawn;
        foreach (link; pointer.graph.links)
        {
            drawn = drawn || (pointer.graph.nodes[link.from].id == "screen/" ~ screen && link.control == button &&
                pointer.graph.nodes[link.to].id == to);
        }
        assert(drawn, screen ~ " " ~ button ~ " " ~ to);
        player.click(player.uiManager().findControlInInterface(shown()[screen], button));
        auto now = shown();
        assert(now.length == visible.length, now.keys.to!string);
        foreach (name; visible)
        {
            assert(name in now, name ~ " is not in " ~ now.keys.to!string);
        }
    }

    bool played;
    player.doings = [
        {
            assert(shown().keys == ["title"], shown().keys.to!string);
            assert(context.session().state == SessionState.mainMenu, context.session().state.to!string);
            follow("title", "help", "screen/help", ["help"]);
        },
        { follow("help", "title", "screen/title", ["title"]); },
        { follow("title", "new-game", "session/active", ["board"]); },
        {
            assert(context.session().state == SessionState.active, context.session().state.to!string);
            follow("board", "pause", "screen/pause", ["board", "pause"]);
        },
        { follow("pause", "help", "screen/board", ["board"]); },
        {
            played = true;
            follow("board", "button", "session/exit", ["board"]);
        },
    ];
    sulfur_runtime_hook hook;
    assert(context.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, 0, &PlayerControls.onTick, cast(void*) player,
        &hook) == SULFUR_STATUS_SUCCESS);
    assert(runLocalAuthority(context, options, database.manifest) == 0);
    assert(player.failure.length == 0, player.failure);
    assert(played);
}
