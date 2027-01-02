// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Uses every Build tool of the Domain Modeler with the pointer and the keyboard in a real window.
module build_window_test;

import core.thread : Thread;
import core.time : msecs;
import std.algorithm : canFind;
import std.file : exists, mkdirRecurse, readText, rmdirRecurse, tempDir, write;
import std.json : parseJSON;
import std.path : buildPath;
import std.process : environment;

import bluelava.core.builtin_resource;
import bluelava.core.context;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.terrain : Terrain;
import bluelava.designer.build;
import bluelava.designer.designer;
import bluelava.designer.pages;
import bluelava.designer.projects : ProjectCatalog;
import bluelava.designer.viewport : ProjectSourceProvider, SulfurDomainViewport;
import bluelava.modules.graphics.api : graphicsCapability;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleDescriptor;
import bluelava.modules.input.api : inputCapability;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleDescriptor;
import bluelava.modules.scene.api : sceneCapability;
import bluelava.modules.scene.presentation_api : scenePresentationCapability;
import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
import bluelava.modules.ui.api;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleDescriptor;
import bluelava.modules.window.api : WindowRequest;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleDescriptor,
    sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;

/// Linux key codes, which the test keyboard's controls are numbered by.
private enum : size_t { keyEscape = 1, keyMinus = 12, keyEqual = 13, keyT = 20, keyM = 50 }

private final class NoRunner : BuildRunner
{
    bool isRunning() const { return false; }

    bool start(const string[], out string error)
    {
        error = "This test runs no build.";
        return false;
    }
}

private sulfur_input_device_id testDevice(sulfur_input_context* input, bool keyboard)
{
    auto controls = new sulfur_input_control[keyboard ? 128 : 4];
    foreach (index, ref control; controls)
    {
        uint code = cast(uint) (keyboard ? index : 0x110 + index - 2);
        control = keyboard || index >= 2 ? sulfur_input_control(
            sulfur_input_control_kind.SULFUR_INPUT_CONTROL_BUTTON, 1, code, code, 0, 1) :
            sulfur_input_control(sulfur_input_control_kind.SULFUR_INPUT_CONTROL_ABSOLUTE_AXIS);
        if (!keyboard && index < 2)
            control.maximum = 10_000;
    }
    sulfur_input_device_information device;
    device.backend = SULFUR_INPUT_BACKEND_APPLICATION;
    device.connection = SULFUR_INPUT_CONNECTION_VIRTUAL;
    device.classification = keyboard ? SULFUR_INPUT_CLASS_KEYBOARD : SULFUR_INPUT_CLASS_POINTER;
    device.name = keyboard ? "Test keyboard" : "Test pointer";
    device.virtual_device = true;
    sulfur_input_device_id identifier;
    assert(sulfur_input_device_register(input, &device, controls.ptr, controls.length, &identifier) ==
        SULFUR_STATUS_SUCCESS);
    return identifier;
}

private extern (C) sulfur_status pollInput(sulfur_runtime*, const(sulfur_runtime_context)*, void* user)
{
    (cast(DesignerController) user).pollInput();
    return SULFUR_STATUS_SUCCESS;
}

private struct Fixture
{
    EngineContext context;
    UiCapability ui;
    DesignerController controller;
    sulfur_input_context* input;
    sulfur_input_device_id pointer, keyboard;
    ulong windowId;
    double pointerX = 0, pointerY = 0;

    void run(uint ticks)
    {
        foreach (_; 0 .. ticks)
        {
            assert(context.tick() == SULFUR_STATUS_SUCCESS);
            Thread.sleep(2.msecs);
        }
    }

    UiControlHandle find(string identifier)
    {
        auto control = ui.findControl(identifier);
        assert(control.isValid(), identifier);
        return control;
    }

    bool shown(string identifier)
    {
        double x, y, width, height;
        return (cast(UiControlGeometry) ui).controlBounds(find(identifier), x, y, width, height) == UiStatus.success &&
            width > 0 && height > 0;
    }

    string text(string identifier)
    {
        string value;
        assert(ui.text(find(identifier), value) == UiStatus.success, identifier);
        return value;
    }

    void send(sulfur_input_event event, sulfur_input_device_id device)
    {
        event.device_id = device;
        event.window_id = windowId;
        assert(sulfur_input_publish(input, &event) == SULFUR_STATUS_SUCCESS);
    }

    void point(string identifier, double x = 0, double y = 0)
    {
        double left, top, width, height;
        assert((cast(UiControlGeometry) ui).controlBounds(find(identifier), left, top, width, height) ==
            UiStatus.success && width > 0 && height > 0, identifier);
        sulfur_input_event event;
        event.kind = sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED;
        event.x = pointerX = left + width / 2 + x;
        event.y = pointerY = top + height / 2 + y;
        send(event, pointer);
    }

    void button(bool pressed)
    {
        sulfur_input_event event;
        event.kind = pressed ? sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED :
            sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED;
        event.control_index = 2;
        event.value = pressed ? 1 : 0;
        event.x = pointerX;
        event.y = pointerY;
        send(event, pointer);
    }

    void click(string identifier, double x = 0, double y = 0)
    {
        point(identifier, x, y);
        button(true);
        button(false);
        run(5);
    }

    void key(size_t code)
    {
        sulfur_input_event event;
        event.control_index = code;
        event.kind = sulfur_input_event_kind.SULFUR_INPUT_KEY_PRESSED;
        event.value = 1;
        send(event, keyboard);
        event.kind = sulfur_input_event_kind.SULFUR_INPUT_KEY_RELEASED;
        event.value = 0;
        send(event, keyboard);
        run(3);
    }

    /// Drags over the scene from one offset of its center to another.
    void drag(double x, double y, double toX, double toY, scope void delegate() before = null)
    {
        point(modelerSurfaceIdentifier, x, y);
        button(true);
        foreach (step; 1 .. 9)
        {
            point(modelerSurfaceIdentifier, x + (toX - x) * step / 8, y + (toY - y) * step / 8);
            run(1);
        }
        if (before !is null)
            before();
        button(false);
        run(20);
    }

    void tool(BuildTool wanted)
    {
        foreach (_; 0 .. buildToolNames.length)
        {
            if (shownChoice("tool") == buildToolNames[wanted])
                return;
            key(keyT);
        }
        assert(false, buildToolNames[wanted]);
    }

    void mode(string wanted)
    {
        foreach (_; 0 .. 8)
        {
            if (shownChoice("mode") == wanted)
                return;
            key(keyM);
        }
        assert(false, wanted);
    }

    string shownChoice(string name)
    {
        UiDropdownChoice choice;
        assert(ui.dropdownSelection(find(buildPrefix ~ name), choice) == UiStatus.success, name);
        return choice.label;
    }

    void set(string name, string value)
    {
        assert(ui.setText(find(buildPrefix ~ name), value) == UiStatus.success, name);
        UiEvent event;
        event.kind = UiEventKind.textChanged;
        event.controlIdentifier = buildPrefix ~ name;
        controller.onUiEvent(event);
        run(2);
    }
}

unittest
{
    string directory = buildPath(environment.get("TEST_TMPDIR", tempDir()), "build-window");
    if (exists(directory))
        rmdirRecurse(directory);
    mkdirRecurse(directory);
    scope (exit) rmdirRecurse(directory);
    auto projects = new ProjectCatalog(buildPath(directory, "settings.json"), null);
    string project, error;
    assert(projects.createProject("Hills", "hills", directory, project, error), error);
    string game = buildPath(project, "project", "game"), prefab = buildPath(game, "prefab", "world.json");
    write(buildPath(game, "manifest.json"), `{"identifier":"hills","title":"Hills","version":"1.0.0",` ~
        `"license":"MIT","supportedEnvironments":["client"],"requiredCapabilities":["bluelava.scene"],` ~
        `"startupDomains":[{"identifier":"level","name":"Level","stepMode":"fixed"}],` ~
        `"startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"world"}]}`);
    write(prefab, `{"identifier":"world","displayName":"World","entities":[{"localId":"world","name":"World",` ~
        `"components":[{"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:world.x3d",` ~
        `"rightAxis":1,"upAxis":3,"frontAxis":5,"unitMeters":1.0}}]}]}`);
    write(buildPath(game, "scene", "world.x3d"), `<X3D profile="Immersive" version="4.0"><Scene>` ~
        `<DirectionalLight direction="-0.4 -1 -0.6" ambientIntensity="0.3"/><Group/></Scene></X3D>`);

    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    config.render_on_demand = true;
    auto context = EngineContext.create(config);
    assert(context !is null);
    scope (exit) context.destroy();
    auto modules = context.modules();
    modules.setExecutionEnvironment(ModuleExecutionEnvironment.designer);
    BuiltinResourceRoot resources;
    assert(findBuiltinResourceRoot(BuiltinResourceSearch.fromProcess(null), resources) ==
        BuiltinResourceRootStatus.found);
    assert(context.resources().add(builtinResourceProvider, new BuiltinResourceProvider(resources)));
    WindowRequest request;
    request.title = "Blue Lava Build tools test";
    request.width = 1440;
    request.height = 900;
    foreach (descriptor; [sulfurWindowModuleDescriptor(context, request), sulfurInputModuleDescriptor(context),
        sulfurUiModuleDescriptor(context), sulfurGraphicsModuleDescriptor(context),
        sulfurSceneModuleDescriptor(context), sulfurScenePresentationModuleDescriptor(context)])
        assert(modules.registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(modules.activateCapabilities([inputCapability, uiCapability, graphicsCapability, sceneCapability,
        scenePresentationCapability]) == ModuleActivationStatus.success);

    Fixture at;
    at.context = context;
    at.ui = cast(UiCapability) modules.capabilityProvider(uiCapability);
    auto window = (cast(SulfurWindowAccess) modules.activeModule(sulfurWindowModuleIdentifier)).nativeWindow();
    sulfur_window_information information;
    assert(sulfur_window_get_information(window, &information) == SULFUR_STATUS_SUCCESS);
    at.windowId = information.id;
    at.input = (cast(SulfurInputAccess) modules.capabilityProvider(inputCapability)).nativeInput();
    at.pointer = testDevice(at.input, false);
    at.keyboard = testDevice(at.input, true);
    UiControlHandle root;
    UiFailure failure;
    assert(at.ui.createControl(UiControlHandle.init, designerInterface("test"), root, failure) == UiStatus.success,
        failure.describe());
    auto source = new ProjectSourceProvider();
    assert(context.resources().add("game", source));
    auto controller = new DesignerController(at.ui, new NoRunner(), "bluelavacli", projects);
    at.controller = controller;
    auto viewport = new SulfurDomainViewport(context, at.ui, source);
    assert(viewport.available());
    scope (exit) viewport.close();
    controller.attachViewport(viewport);
    at.ui.addEventListener(controller);
    scope (exit) at.ui.removeEventListener(controller);
    sulfur_runtime_hook hook;
    assert(context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &pollInput, cast(void*) controller, &hook) ==
        SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) context.removeRuntimeHook(hook);
    controller.startup(project);
    at.run(10);
    at.click(moduleModelerIdentifier);
    at.run(60);

    at.click(modelerRoomToolIdentifier);
    assert(at.shown(buildPrefix ~ "panel"), at.text(statusIdentifier));
    // The project has no mesh, so the tool that makes its own opens first. Snapping comes on with the tools.
    assert(at.shownChoice("tool") == "Room");
    assert(projects.snapping().grid);
    at.point(modelerSurfaceIdentifier);
    foreach (_; 0 .. 8)
    {
        sulfur_input_event wheel;
        wheel.kind = sulfur_input_event_kind.SULFUR_INPUT_SCROLLED;
        wheel.value = -2;
        at.send(wheel, at.pointer);
    }
    at.run(10);
    immutable empty = readText(prefab);
    size_t pieces(string definition)
    {
        size_t found;
        foreach (entity; parseJSON(readText(prefab))["entities"].array)
            if (auto tags = "tags" in entity)
                found += tags.array.canFind!(tag => tag.str.canFind("build:" ~ definition ~ "#"));
        return found;
    }

    // Esc ends a drag without placing anything, and the release after it does nothing either.
    at.drag(-160, -60, 100, 60, { at.key(keyEscape); });
    assert(readText(prefab) == empty && viewport.buildState().open);
    at.drag(-160, -60, -40, 20);
    assert(pieces("room") > 10, at.text(statusIdentifier));
    // The keys go on working after an edit, which replaces the view that had them.
    at.key(keyT);
    assert(at.shownChoice("tool") == "Building");
    at.drag(60, -60, 230, 40);
    assert(pieces("building") > 20, at.text(buildPrefix ~ "status"));
    at.tool(BuildTool.wall);
    at.drag(-200, 110, 20, 150);
    assert(pieces("wall") > 2, at.text(buildPrefix ~ "status"));

    // Generating again with another height, and erasing, act on what is under the pointer.
    immutable standing = readText(prefab);
    at.tool(BuildTool.building);
    at.set("number.storeys", "1");
    at.mode("Generate again");
    at.click(modelerSurfaceIdentifier, 130, 0);
    at.run(20);
    assert(readText(prefab) != standing, at.text(modelerViewportIdentifier));
    at.mode("Erase");
    at.click(modelerSurfaceIdentifier, 130, 0);
    at.run(20);
    assert(pieces("building") == 0 && pieces("room") > 10 && pieces("wall") > 2, at.text(modelerViewportIdentifier));
    assert(controller.undo() && controller.undo() && readText(prefab) == standing);
    at.run(20);

    // A hillside in front, which the brush raises where the pointer goes.
    at.tool(BuildTool.terrain);
    at.key(keyEqual);
    assert(projects.snapping().gridSize == 2);
    at.key(keyMinus);
    at.drag(-300, 190, 320, 150);
    string heights = buildPath(game, "terrain", "terrain-1.json");
    string surface = buildPath(game, "scene", "terrain", "terrain-1.x3d");
    assert(exists(heights), at.text(buildPrefix ~ "status"));
    auto before = Terrain.parse(readText(heights));
    at.mode("Raise");
    at.key(keyEqual);
    assert(at.text(buildPrefix ~ "strength") == "2");
    at.drag(-60, 185, 60, 165);
    auto after = Terrain.parse(readText(heights));
    assert(after.field != before.field, at.text(modelerViewportIdentifier));
    foreach (index, height; after.field.heights)
        assert(height >= before.field.heights[index] && height <= before.field.heights[index] + 2.001);
    assert(readText(surface) == after.scene());
    assert(controller.undo() && readText(heights) == before.json() && readText(surface) == before.scene());
    at.run(20);

    // Esc gives the snapping back.
    at.key(keyEscape);
    assert(!viewport.buildState().open && !projects.snapping().grid);

    // Navigation is painted on the ground under the pointer, and cells lie on it.
    controller.viewportPick([hillRow(controller)], false, false);
    at.run(5);
    at.click(navPrefix ~ "toggle");
    at.drag(-60, 185, 60, 165);
    at.click(navPrefix ~ "Cook & save");
    immutable walked = readText(prefab);
    assert(walked.canFind("bluelava.scene.navigation") && walked.canFind(`\"ground\":[[`), at.text(navPrefix ~ "status"));
    assert(at.text(navPrefix ~ "status").canFind("Cooked"), at.text(navPrefix ~ "status"));
}

/// The row of the terrain in the viewport.
private size_t hillRow(DesignerController controller)
{
    auto hills = controller.buildTerrains();
    assert(hills.length == 1 && hills[0].name == "terrain-1");
    return hills[0].row;
}
