// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module designer_window_test;

import core.thread : Thread;
import core.time : MonoTime, msecs;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, rmdirRecurse, tempDir, write;
import std.path : buildPath;
import std.process : environment;
import std.stdio : writefln;

import bluelava.core.builtin_resource;
import bluelava.core.context;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.designer.designer;
import bluelava.designer.interface_canvas : SulfurInterfaceCanvas;
import bluelava.designer.pages;
import bluelava.designer.projects : ProjectCatalog;
import bluelava.designer.viewport : ProjectSourceProvider, SulfurDomainViewport;
import bluelava.modules.graphics.api : GraphicsHandle, graphicsCapability;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, sulfurGraphicsModuleDescriptor;
import bluelava.modules.input.api : InputCapability, inputCapability;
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

/// The controls of `testPointer`, in the order Sulfur gives a pointer: two axes, then the buttons.
private enum size_t leftButton = 2;
private enum size_t rightButton = 3;
private enum uint idleTicks = 60;

private final class NoRunner : BuildRunner
{
    bool isRunning() const { return false; }

    bool start(const string[], out string error)
    {
        error = "This test runs no build.";
        return false;
    }
}

private extern (C) sulfur_status countFrame(sulfur_runtime*, const(sulfur_runtime_context)*, void* user)
{
    ++*cast(ulong*) user;
    return SULFUR_STATUS_SUCCESS;
}

private extern (C) sulfur_status pollInput(sulfur_runtime*, const(sulfur_runtime_context)*, void* user)
{
    (cast(DesignerController) user).pollInput();
    return SULFUR_STATUS_SUCCESS;
}

private sulfur_input_device_id testPointer(sulfur_input_context* input)
{
    sulfur_input_control[4] controls;
    controls[0 .. 2] = sulfur_input_control(sulfur_input_control_kind.SULFUR_INPUT_CONTROL_ABSOLUTE_AXIS);
    controls[0].maximum = controls[1].maximum = 10_000;
    controls[leftButton] = sulfur_input_control(sulfur_input_control_kind.SULFUR_INPUT_CONTROL_BUTTON, 1, 0x110, 0x110, 0, 1);
    controls[rightButton] = sulfur_input_control(sulfur_input_control_kind.SULFUR_INPUT_CONTROL_BUTTON, 1, 0x111, 0x111, 0, 1);
    sulfur_input_device_information pointer;
    pointer.backend = SULFUR_INPUT_BACKEND_APPLICATION;
    pointer.connection = SULFUR_INPUT_CONNECTION_VIRTUAL;
    pointer.classification = SULFUR_INPUT_CLASS_POINTER;
    pointer.name = "Test pointer";
    pointer.virtual_device = true;
    sulfur_input_device_id device;
    assert(sulfur_input_device_register(input, &pointer, controls.ptr, controls.length, &device) ==
        SULFUR_STATUS_SUCCESS);
    return device;
}

private string boxScene(string color)
{
    return `<?xml version="1.0" encoding="UTF-8"?><X3D profile="Interchange" version="4.0"><Scene>` ~
        `<Transform DEF="Box"><Shape><Appearance><Material diffuseColor="` ~ color ~
        `"/></Appearance><Box size="1 1 1"/></Shape></Transform></Scene></X3D>`;
}

/// A project with something to show on every page.
private void writeProject(string game)
{
    write(buildPath(game, "manifest.json"), `{"identifier":"idle","title":"Idle","version":"1.0.0",` ~
        `"packageKind":"game","license":"MIT","supportedEnvironments":["client"],` ~
        `"startupDomains":[{"identifier":"level","name":"Level","stepMode":"variable","description":"A room."}],` ~
        `"startupInstances":[{"domainIdentifier":"level","prefabIdentifier":"room"}],` ~
        `"startupInterfaces":[{"interfaceIdentifier":"content://@ui:hud","instanceIdentifier":"hud","visible":true}],` ~
        `"inputDefinitions":["content://@input:play"]}`);
    write(buildPath(game, "prefab", "room.json"), `{"identifier":"room","displayName":"Room","entities":[` ~
        `{"localId":"box","name":"Box","components":[{"typeIdentifier":"bluelava.scene.instance",` ~
        `"properties":{"scene":"content://@scene:box.x3d"}},{"typeIdentifier":"bluelava.scene.transform",` ~
        `"properties":{"authority":"gameplay"}}]}]}`);
    write(buildPath(game, "scene", "box.x3d"), boxScene("1 0 0"));
    write(buildPath(game, "ui", "hud.json"), `{"identifier":"hud","root":{"kind":"column","identifier":"hud-root",` ~
        `"children":[{"kind":"label","identifier":"score","text":"Score"},` ~
        `{"kind":"button","identifier":"free","text":"Free","minWidth":80,"maxWidth":400,` ~
        `"placement":{"absolute":true,"x":400,"y":200,"width":200,"height":100}},` ~
        `{"kind":"column","identifier":"menu","paneHorizontal":"center",` ~
        `"placement":{"width":600,"height":300},"children":[` ~
        `{"kind":"button","identifier":"centered","text":"Centered","placement":{"width":200,"height":60}},` ~
        `{"kind":"button","identifier":"start","text":"Start",` ~
        `"placement":{"width":200,"height":60,"horizontal":"start"}}]}]}}`);
    write(buildPath(game, "input", "play.json"), `{"identifier":"play","contexts":[{"identifier":"gameplay",` ~
        `"displayName":"Gameplay","activeByDefault":true}],"actions":[{"identifier":"jump","displayName":"Jump",` ~
        `"valueKind":"button","contextIdentifier":"gameplay"}],"bindings":[]}`);
    foreach (index; 0 .. 60)
        write(buildPath(game, "script", "script" ~ cast(char)('a' + index / 26) ~ cast(char)('a' + index % 26) ~ ".js"),
            "function start() {}\n");
    write(buildPath(game, "cutscene", "designer.timeline.json"), `{"identifier":"designer.timeline",` ~
        `"designerDomain":"level","segments":[{"identifier":"main","durationNanoseconds":400000000,"cues":[` ~
        `{"identifier":"track0","kind":"transform","authoritative":true,"retain":true,"prefab":"room",` ~
        `"localId":"box","target":"translationX","durationNanoseconds":400000000,"keys":[` ~
        `{"timeNanoseconds":0,"value":0,"interpolation":"linear"},` ~
        `{"timeNanoseconds":400000000,"value":2,"interpolation":"linear"}]}]}]}`);
}

private struct Fixture
{
    EngineContext context;
    UiCapability ui;
    SulfurGraphicsAccess graphics;
    sulfur_pane* interfacePane;
    ulong windowId;
    sulfur_input_context* input;
    sulfur_input_device_id pointer;
    ulong* frames;

    /// How often the interface, and the panes of the 3D view and the interface canvas, were drawn again.
    ulong interfaceDraws, viewDraws;

    /// Sulfur counts a reused frame as rendered too, unless the pane is kept in a texture.
    static bool drawnSince(sulfur_pane* pane, ref sulfur_pane_render_stats last)
    {
        sulfur_pane_render_stats stats;
        assert(sulfur_pane_get_render_stats(pane, &stats) == SULFUR_STATUS_SUCCESS);
        scope (exit) last = stats;
        return stats.render_count != last.render_count && stats.reuse_count == last.reuse_count;
    }

    void run(uint ticks)
    {
        foreach (_; 0 .. ticks)
        {
            assert(context.tick() == SULFUR_STATUS_SUCCESS);
            interfaceDraws += drawnSince(interfacePane, stats[0]);
            foreach (value; 1 .. stats.length)
                if (sulfur_pane* pane = graphics.nativePane(GraphicsHandle(value)))
                    viewDraws += drawnSince(pane, stats[value]);
            Thread.sleep(2.msecs);
        }
    }

    /// Runs until nothing has been drawn for `idleTicks` in a row, so scenes that load in the background are in.
    void settle(string page)
    {
        immutable deadline = MonoTime.currTime + 20_000.msecs;
        while (MonoTime.currTime < deadline)
        {
            immutable before = *frames;
            run(idleTicks);
            if (*frames == before)
                return;
        }
        assert(false, page ~ " keeps being drawn");
    }

    /// Leaves the Designer alone for over a second. No frame may be drawn or presented.
    void expectIdle(string page)
    {
        settle(page);
        immutable before = *frames;
        run(500);
        assert(*frames == before, page ~ " is drawn again while nothing changes");
    }

    void expectInterface(string change, scope void delegate() act)
    {
        immutable before = interfaceDraws;
        act();
        run(5);
        assert(interfaceDraws != before, change ~ " does not draw the interface again");
        settle(change);
    }

    void expectView(string change, scope void delegate() act, uint ticks = 5)
    {
        immutable before = viewDraws;
        act();
        run(ticks);
        assert(viewDraws != before, change ~ " does not draw the view again");
        settle(change);
    }

    UiControlHandle find(string identifier)
    {
        UiControlHandle control = ui.findControl(identifier);
        assert(control.isValid(), identifier);
        return control;
    }

    bool shown(string identifier)
    {
        double x, y, width, height;
        return (cast(UiControlGeometry) ui).controlBounds(find(identifier), x, y, width, height) == UiStatus.success &&
            width > 0 && height > 0;
    }

    void send(sulfur_input_event event)
    {
        event.device_id = pointer;
        event.window_id = windowId;
        assert(sulfur_input_publish(input, &event) == SULFUR_STATUS_SUCCESS);
    }

    void point(string identifier, double offsetX = 0, double offsetY = 0)
    {
        double x, y, width, height;
        assert((cast(UiControlGeometry) ui).controlBounds(find(identifier), x, y, width, height) == UiStatus.success);
        assert(width > 0 && height > 0, identifier);
        sulfur_input_event event;
        event.kind = sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED;
        event.x = x + width / 2 + offsetX;
        event.y = y + height / 2 + offsetY;
        send(event);
        pointerX = event.x;
        pointerY = event.y;
    }

    void button(size_t index, bool pressed)
    {
        sulfur_input_event event;
        event.kind = pressed ? sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED :
            sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED;
        event.control_index = index;
        event.value = pressed ? 1 : 0;
        event.x = pointerX;
        event.y = pointerY;
        send(event);
    }

    void click(string identifier)
    {
        point(identifier);
        button(leftButton, true);
        button(leftButton, false);
    }

    /// Shows the script editor, which is behind a button of the Flow Editor unless the sources are older than that.
    void openScripts()
    {
        click(moduleScriptIdentifier);
        run(2);
        enum scripts = "designer.flow.scripts";
        if (ui.findControl(scripts).isValid())
        {
            click(scripts);
        }
    }

    void drag(string identifier, size_t index, double x, double y)
    {
        point(identifier);
        button(index, true);
        point(identifier, x, y);
        run(2);
        button(index, false);
    }

    /// Drags a step of the Flow Editor, or the dot below it, by a distance or to the middle of another step.
    void dragFlow(Canvas)(Canvas canvas, string from, bool dot, string to, double x = 0, double y = 0)
    {
        import std.traits : Parameters;
        double left, top, width, height;
        assert((cast(UiControlGeometry) ui).controlBounds(find(flowSurfaceIdentifier), left, top, width, height) ==
            UiStatus.success);
        Parameters!(Canvas.nodePlace)[1] place;
        assert(canvas.nodePlace(from, place), from);
        double startX = place.x + place.width / 2 - width / 2;
        double startY = place.y + (dot ? place.height : place.height / 2) - height / 2;
        double endX = startX + x, endY = startY + y;
        if (to.length != 0)
        {
            assert(canvas.nodePlace(to, place), to);
            endX = place.x + place.width / 2 - width / 2;
            endY = place.y + place.height / 2 - height / 2;
        }
        point(flowSurfaceIdentifier, startX, startY);
        button(leftButton, true);
        point(flowSurfaceIdentifier, (startX + endX) / 2, (startY + endY) / 2);
        run(2);
        point(flowSurfaceIdentifier, endX, endY);
        run(2);
        button(leftButton, false);
    }

    /// Prints the processor time of a frame, which on a software Vulkan driver includes the drawing. Every tick
    /// draws a frame here, and unlike the time a frame takes, this does not include waiting for the display.
    void measure()
    {
        void time(string name, scope void delegate(uint) act)
        {
            enum uint count = 40;
            run(30);
            immutable before = processorTime();
            foreach (index; 0 .. count)
            {
                act(index);
                assert(context.tick() == SULFUR_STATUS_SUCCESS);
            }
            writefln("designer %s_ms=%.3f", name, (processorTime() - before) / (count * 1e6));
        }
        void wheel(uint index)
        {
            sulfur_input_event event;
            event.kind = sulfur_input_event_kind.SULFUR_INPUT_SCROLLED;
            event.value = index % 20 < 10 ? -1 : 1;
            send(event);
        }
        openScripts();
        time("unchanged", (uint) {});
        time("hovering", (uint index) { point(index % 2 ? moduleInputIdentifier : moduleModelerIdentifier); });
        point(scriptListIdentifier);
        time("scrolling", &wheel);
        click(moduleModelerIdentifier);
        run(200);
        point(modelerSurfaceIdentifier);
        button(rightButton, true);
        time("orbiting", (uint index) { point(modelerSurfaceIdentifier, index * 3, index); });
        button(rightButton, false);
    }

    static long processorTime()
    {
        version (Posix)
        {
            import core.sys.posix.time : CLOCK_PROCESS_CPUTIME_ID, clock_gettime, timespec;
            timespec now;
            assert(clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &now) == 0);
            return now.tv_sec * 1_000_000_000L + now.tv_nsec;
        }
        else
            assert(false, "frame times are measured on Linux");
    }

    double pointerX = 0, pointerY = 0;
    sulfur_pane_render_stats[64] stats;
}

private string testDirectory(string name)
{
    string directory = buildPath(environment.get("TEST_TMPDIR", tempDir()), name);
    if (exists(directory))
        rmdirRecurse(directory);
    mkdirRecurse(directory);
    return directory;
}

/// Paints a map of 101 × 37 cells in five layers with the pointer, and reopens what was saved. The names of the
/// controls are text here because tools/designer_frame_times.py builds this file against older sources too.
private void paintLargeMap(ref Fixture fixture, DesignerController controller, string game)
{
    import std.file : copy, readText;
    import std.json : JSONValue, parseJSON;
    enum int columns = 101, rows = 37;
    enum header = 110, footer = 34, buttons = 11;
    enum dialog = "designer.dialog.tile-map";
    string atlas = buildPath(game, "asset", "tiles.png");
    mkdirRecurse(buildPath(game, "asset"));
    copy(buildPath(environment["TEST_SRCDIR"], "_main", "resources", "branding", "icon.png"), atlas);
    string text;

    void accept(string identifier)
    {
        UiEvent event;
        event.kind = UiEventKind.modalResult;
        event.controlIdentifier = identifier;
        event.actionId = 1;
        controller.onUiEvent(event);
        fixture.run(5);
    }
    void set(string identifier, string value)
    {
        assert(fixture.ui.setText(fixture.find(identifier), value) == UiStatus.success, identifier);
    }
    void open(string file)
    {
        fixture.click(modelerAddButtonIdentifier);
        fixture.run(5);
        assert(fixture.ui.isModalOpen(fixture.find(modelerAddDialogIdentifier)));
        UiEvent pick;
        pick.kind = UiEventKind.collectionSelectionChanged;
        pick.controlIdentifier = modelerAddKindsIdentifier;
        pick.itemId = 900_000 + modelerAddTiles;
        controller.onUiEvent(pick);
        set(modelerAddNameIdentifier, "Large");
        set(modelerAddFileIdentifier, file);
        if (file.length)
        {
            set(modelerAddXIdentifier, "64");
            set("designer.dialog.modeler-add.width", columns.to!string);
            set("designer.dialog.modeler-add.height", rows.to!string);
        }
        fixture.run(5);
        accept(modelerAddDialogIdentifier);
        cast(void) fixture.ui.text(fixture.find(modelerAddErrorIdentifier), text);
        assert(!fixture.ui.isModalOpen(fixture.find(modelerAddDialogIdentifier)), text);
        fixture.run(10);
    }
    double left, top, width, height;
    /// Presses `index` at a point of the painter, and releases it at another.
    void stroke(size_t index, double x, double y, double toX, double toY)
    {
        fixture.point(modelerSurfaceIdentifier, x - width / 2, y - height / 2);
        fixture.button(index, true);
        fixture.point(modelerSurfaceIdentifier, toX - width / 2, toY - height / 2);
        fixture.button(index, false);
        fixture.run(3);
    }
    void press(size_t index)
    {
        immutable x = (index + 0.5) * width / buttons;
        stroke(leftButton, x, 15, x, 15);
    }
    // Where the painter shows all of the map: as large as fits, in the middle.
    double size, mapX, mapY;
    void paint(int column, int row, int toColumn, int toRow)
    {
        stroke(leftButton, mapX + (column + 0.5) * size, mapY + (row + 0.5) * size,
            mapX + (toColumn + 0.5) * size, mapY + (toRow + 0.5) * size);
    }

    open(atlas);
    assert((cast(UiControlGeometry) fixture.ui).controlBounds(fixture.find(modelerSurfaceIdentifier), left, top, width,
        height) == UiStatus.success);
    width = cast(int) width;
    height = cast(int) height;
    immutable double wide = (width - 12) / columns, high = (height - header - footer - 12) / rows;
    size = wide < high ? wide : high;
    assert(size > 4, "the painter is too small to show the whole map");
    mapX = (width - size * columns) / 2;
    mapY = header + (height - header - footer - size * rows) / 2;

    press(8);
    assert(fixture.ui.isModalOpen(fixture.find(dialog)), "Map… does not open the map's dialog");
    fixture.click(dialog ~ ".add");
    fixture.run(3);
    fixture.click(dialog ~ ".add");
    fixture.run(3);
    accept(dialog);
    assert(!fixture.ui.isModalOpen(fixture.find(dialog)));
    fixture.run(10);

    fixture.expectView("painting a map", {
        stroke(leftButton, 32 + 36 * 1.5, 80, 32 + 36 * 1.5, 80);
        press(4);
        foreach (corner; [[0, 0], [columns - 1, 0], [0, rows - 1], [columns - 1, rows - 1]])
            paint(corner[0], corner[1], corner[0], corner[1]);
        paint(28, 20, 40, 20);
    });
    // Zoomed in and moved, a click still paints the cell under the pointer. Fit then shows all of the map.
    fixture.point(modelerSurfaceIdentifier, mapX + 50.5 * size - width / 2, mapY + 18.5 * size - height / 2);
    sulfur_input_event wheel;
    wheel.kind = sulfur_input_event_kind.SULFUR_INPUT_SCROLLED;
    wheel.value = 12;
    fixture.send(wheel);
    fixture.run(3);
    immutable double x = mapX + 50.5 * size, y = mapY + 18.5 * size;
    stroke(rightButton, x, y, x + 60, y + 40);
    stroke(leftButton, x + 60, y + 40, x + 60, y + 40);
    press(7);
    paint(50, 30, 50, 30);
    press(5);
    press(6);
    press(5);
    fixture.expectIdle("The tile painter");
    press(9);
    fixture.run(30);
    JSONValue saved = parseJSON(readText(buildPath(game, "asset", "tiles", "tiles-large.json")));
    assert(saved["size"].array[0].integer == columns && saved["size"].array[1].integer == rows);
    assert(saved["layers"].array.length == 5);
    int[] painted;
    foreach (layer, entry; saved["layers"].array)
        foreach (cell, tile; entry["cells"].array)
            if (tile.integer)
            {
                assert(layer == 4 && tile.integer == 2);
                painted ~= cast(int) cell;
            }
    int[] expected = [0, columns - 1, 18 * columns + 50];
    foreach (column; 28 .. 41)
        expected ~= 20 * columns + column;
    expected ~= [(rows - 1) * columns, rows * columns - 1];
    assert(painted == expected, painted.to!string);

    open(null);
    assert(fixture.ui.text(fixture.find(statusIdentifier), text) == UiStatus.success);
    assert(text.length >= 5 && text[0 .. 5] == "Large", text);
    press(10);
    fixture.run(10);
}

/// Resizes controls of `hud.json` by their handles with the pointer.
private void resizeControls(ref Fixture fixture, DesignerController controller, SulfurInterfaceCanvas canvas,
    string game)
{
    import bluelava.designer.interface_designer : CanvasTransform, computeCanvasTransform;
    import bluelava.modules.input.api : InputActionPhase, InputActionState;
    import std.algorithm.searching : canFind;
    import std.file : readText;
    import std.math : abs;
    enum size_t free = 2, centered = 4, start = 5;
    immutable file = buildPath(game, "ui", "hud.json");
    double left, top, width, height;
    assert((cast(UiControlGeometry) fixture.ui).controlBounds(fixture.find(designerCanvasIdentifier), left, top,
        width, height) == UiStatus.success);
    CanvasTransform view = computeCanvasTransform(cast(int) width, cast(int) height, 1280, 720, 24, 20);

    double[4] bounds(size_t row)
    {
        double[4] box;
        assert(canvas.controlBounds(row, box[0], box[1], box[2], box[3]));
        return box;
    }
    void expect(size_t row, double[4] wanted)
    {
        auto box = bounds(row);
        foreach (index; 0 .. 4)
            assert(abs(box[index] - wanted[index]) < 1.5, box.to!string ~ " instead of " ~ wanted.to!string);
    }
    void move(double x, double y)
    {
        fixture.point(designerCanvasIdentifier, x - width / 2, y - height / 2);
        fixture.run(2);
    }
    /// Presses the handle on a side of the control (-1, 0 or 1 on each axis) and drags it this far in design units.
    void grab(size_t row, int sideX, int sideY, double x, double y)
    {
        auto box = bounds(row);
        auto corner = view.toScreen(box[0] + box[2] * (sideX + 1) / 2, box[1] + box[3] * (sideY + 1) / 2);
        corner[0] += 5 * sideX;
        corner[1] += 5 * sideY;
        move(corner[0], corner[1]);
        fixture.button(leftButton, true);
        fixture.run(2);
        move(corner[0] + x * view.scaleX, corner[1] + y * view.scaleY);
    }
    void release()
    {
        fixture.button(leftButton, false);
        fixture.run(3);
    }
    string label(string identifier)
    {
        string text;
        assert(fixture.ui.text(fixture.find(identifier), text) == UiStatus.success);
        return text;
    }
    void escape()
    {
        InputActionState key;
        key.action = "designer.canvas.clear";
        key.phase = InputActionPhase.pressed;
        controller.onInputAction(key);
        fixture.run(3);
    }

    controller.canvasSelected(free);
    fixture.run(5);
    string before = readText(file);
    immutable double[4] original = bounds(free);
    immutable double[4] larger = [original[0] - 60, original[1] - 40, original[2] + 60, original[3] + 40];
    fixture.expectInterface("hovering a resize handle", {
        auto edge = view.toScreen(original[0] + original[2], original[1] + original[3] / 2);
        move(edge[0] + 5, edge[1]);
    });

    // The opposite corner stays, and the inspector follows before anything is saved.
    grab(free, -1, -1, -60, -40);
    expect(free, larger);
    assert(label("designer.ui.size").canFind("Size: 2"), label("designer.ui.size"));
    assert(label("designer.ui.size") != "Size: 200 × 100 px\nPosition: 400, 200 px");
    assert(readText(file) == before);
    escape();
    expect(free, original);
    assert(label("designer.ui.size") == "Size: 200 × 100 px\nPosition: 400, 200 px", label("designer.ui.size"));
    release();
    assert(readText(file) == before, "a cancelled drag was saved");
    assert(controlSelected(fixture), "a cancelled drag lost the selection");

    // Losing the window cancels too.
    grab(free, 1, 1, 50, 50);
    sulfur_input_event away;
    away.kind = sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED;
    fixture.send(away);
    fixture.run(3);
    release();
    expect(free, original);
    assert(readText(file) == before);

    grab(free, -1, -1, -60, -40);
    release();
    expect(free, larger);
    string after = readText(file);
    assert(after != before);
    assert(controller.undo() && readText(file) == before);
    fixture.run(3);
    expect(free, original);
    assert(controller.redo() && readText(file) == after);
    fixture.run(3);
    expect(free, larger);
    assert(controller.undo());

    // The size limits hold, also with the other edge in place.
    grab(free, -1, 0, 250, 30);
    expect(free, [original[0] + 120, original[1], 80, 100]);
    escape();
    release();
    grab(free, 1, 0, 300, 30);
    expect(free, [original[0], original[1], 400, 100]);
    escape();
    release();

    // A press inside the control still moves it.
    auto middle = view.toScreen(original[0] + 20, original[1] + 20);
    move(middle[0], middle[1]);
    fixture.button(leftButton, true);
    move(middle[0] + 30 * view.scaleX, middle[1]);
    release();
    expect(free, [original[0] + 30, original[1], 200, 100]);
    assert(controller.undo());

    // At the start of its container only the far edge moves. In the center, both do.
    controller.canvasSelected(start);
    fixture.run(3);
    immutable double[4] managed = bounds(start);
    before = readText(file);
    grab(start, 1, 1, 50, 20);
    release();
    expect(start, [managed[0], managed[1], 250, 80]);
    after = readText(file);
    assert(controller.undo() && readText(file) == before && controller.redo() && readText(file) == after);
    assert(controller.undo());
    fixture.run(3);
    controller.canvasSelected(centered);
    fixture.run(3);
    immutable double[4] middleOfMenu = bounds(centered);
    grab(centered, 1, 0, 30, 0);
    expect(centered, [middleOfMenu[0] - 30, middleOfMenu[1], 260, 60]);
    release();
    assert(readText(file) != before && controller.undo() && readText(file) == before);
    fixture.settle("resizing controls");
}

/// Drags one and two boxes by the Move and Rotate handles with snapping on and off. The names of the snapping
/// controls are text here because tools/designer_frame_times.py builds this file against older sources too.
private void snapDrags(ref Fixture fixture, DesignerController controller, string game)
{
    import bluelava.designer.modeling : ViewportCommand;
    import std.algorithm.searching : canFind;
    import std.file : readText;
    import std.json : JSONType, JSONValue, parseJSON;
    import std.math : PI, abs, round, sin, tan;
    enum snapGrid = "designer.modeler.snap.grid", gridSize = "designer.modeler.snap.grid-size";
    enum snapAngle = "designer.modeler.snap.angle", angleStep = "designer.modeler.snap.angle-step";
    immutable file = buildPath(game, "prefab", "room.json");
    immutable room = readText(file);

    string box(string id, string place)
    {
        return `{"localId":"` ~ id ~ `","name":"` ~ id ~ `","components":[{"typeIdentifier":"bluelava.scene.mount",` ~
            `"properties":{"scene":"content://@scene:box.x3d"}},{"typeIdentifier":"bluelava.scene.transform",` ~
            `"properties":{"authority":"gameplay",` ~ place ~ `}}],` ~
            `"relationships":[{"name":"bluelava.scene.host","targetLocalId":"box"}]}`;
    }
    void setView(double value)
    {
        UiEvent slide;
        slide.kind = UiEventKind.sliderValueChanged;
        slide.controlIdentifier = modelerDimensionIdentifier;
        slide.value = value;
        controller.onUiEvent(slide);
        fixture.run(5);
    }
    string label(string identifier)
    {
        string text;
        assert(fixture.ui.text(fixture.find(identifier), text) == UiStatus.success);
        return text;
    }
    size_t rowOf(string name)
    {
        foreach (row; 0 .. 40)
        {
            controller.viewportPick([row], false, false);
            if (label(modelerEntityIdentifier) == name)
                return row;
        }
        assert(false, name);
    }
    /// A saved transform property of each box.
    double[2] saved(string property, double unset = 0)
    {
        double[2] values;
        foreach (index, entity; parseJSON(readText(file))["entities"].array[1 .. 3])
        {
            auto value = property in entity["components"].array[1]["properties"];
            values[index] = value is null ? unset :
                value.type == JSONType.integer ? value.integer : value.floating;
        }
        return values;
    }
    bool near(double a, double b)
    {
        return abs(a - b) < 1e-9;
    }
    bool onGrid(double value, double step)
    {
        return near(value, round(value / step) * step);
    }
    /// Presses this far right of the center of the view, where the pivot is, and drags.
    void drag(double from, double x)
    {
        fixture.point(modelerSurfaceIdentifier, from, 0);
        fixture.button(leftButton, true);
        foreach (step; 1 .. 5)
        {
            fixture.point(modelerSurfaceIdentifier, from + x * step / 4, 0);
            fixture.run(2);
        }
        fixture.button(leftButton, false);
        fixture.run(5);
    }
    void toggle(string identifier)
    {
        fixture.click(identifier);
        fixture.run(3);
    }
    void type(string identifier, string text)
    {
        fixture.click(identifier);
        fixture.run(3);
        assert(fixture.ui.setText(fixture.find(identifier), text) == UiStatus.success);
        fixture.run(3);
    }
    void expectOneStep(string before)
    {
        immutable after = readText(file);
        assert(after != before, "the drag was not saved: " ~ label(statusIdentifier));
        assert(controller.undo() && readText(file) == before, "the drag took more than one undo");
        assert(controller.redo() && readText(file) == after);
        fixture.run(5);
    }

    write(file, `{"identifier":"room","displayName":"Room","entities":[` ~
        `{"localId":"box","name":"Box","components":[{"typeIdentifier":"bluelava.scene.instance",` ~
        `"properties":{"scene":"content://@scene:box.x3d"}}]},` ~
        box("left", `"translationX":0.3,"translationY":-0.4`) ~ "," ~
        box("right", `"translationX":1.5,"translationY":0.7,"translationZ":0.25`) ~ `]}`);
    controller.viewportCommand(ViewportCommand.reloadScene);
    fixture.settle("loading the boxes");
    setView(0);
    immutable left = rowOf("left"), right = rowOf("right");
    controller.viewportPick([left, right], false, false);
    fixture.run(5);
    fixture.click(modelerFrameIdentifier);
    fixture.click(modelerMoveToolIdentifier);
    fixture.run(5);

    // Without snapping, a drag goes wherever the pointer does.
    string before = readText(file);
    drag(60, 97);
    auto x = saved("translationX");
    assert(near(x[1] - x[0], 1.2) && !onGrid((x[0] + x[1]) / 2, 0.25), x.to!string);
    expectOneStep(before);

    // Turning snapping on moves nothing. Pressing the handle takes the size that is still being typed.
    before = readText(file);
    toggle(snapGrid);
    type(gridSize, "0.25");
    assert(readText(file) == before);
    immutable y = saved("translationY"), z = saved("translationZ");
    controller.viewportPick([left, right], false, false);
    fixture.click(modelerFrameIdentifier);
    fixture.run(5);
    type(gridSize, "0.75");
    drag(60, 80);
    x = saved("translationX");
    assert(near(x[1] - x[0], 1.2) && onGrid((x[0] + x[1]) / 2, 0.75), x.to!string);
    assert(saved("translationY") == y && saved("translationZ") == z);
    expectOneStep(before);

    // One entity, to the negative side.
    controller.viewportPick([left], false, false);
    fixture.click(modelerFrameIdentifier);
    fixture.run(5);
    immutable rightBefore = saved("translationX")[1];
    drag(60, -400);
    fixture.click(modelerFrameIdentifier);
    fixture.run(5);
    before = readText(file);
    drag(60, -400);
    x = saved("translationX");
    assert(x[0] < 0 && onGrid(x[0], 0.75) && x[1] == rightBefore, x.to!string);
    expectOneStep(before);

    // Rotation turns in its own steps, around the pivot, while the grid does not apply to it.
    controller.viewportPick([left, right], false, false);
    fixture.click(modelerFrameIdentifier);
    fixture.click(modelerRotateToolIdentifier);
    toggle(snapAngle);
    type(angleStep, "22.5");
    double paneX, paneY, width, height;
    assert((cast(UiControlGeometry) fixture.ui).controlBounds(fixture.find(modelerSurfaceIdentifier), paneX, paneY,
        width, height) == UiStatus.success);
    immutable ring = height * 0.18 / (2 * tan(PI / 8));
    before = readText(file);
    immutable start = saved("translationX");
    drag(ring, 70);
    foreach (turn; saved("rotationZ"))
        assert(near(turn, sin(PI / 8)), turn.to!string);
    x = saved("translationX");
    assert(near(x[0] + x[1], start[0] + start[1]) && x != start);
    expectOneStep(before);

    // Off again, the rotation is continuous while the grid stays on.
    assert(controller.undo());
    fixture.run(5);
    toggle(snapAngle);
    controller.viewportPick([left, right], false, false);
    fixture.run(5);
    drag(ring, 70);
    foreach (turn; saved("rotationZ"))
        assert(near(turn, sin(0.35)), turn.to!string);

    toggle(snapGrid);
    fixture.click(modelerSelectToolIdentifier);
    write(file, room);
    controller.viewportCommand(ViewportCommand.reloadScene);
    setView(100);
    fixture.settle("snapped drags");
}

/// Whether a control is still selected in the UI Designer.
private bool controlSelected(ref Fixture fixture)
{
    string text;
    return fixture.ui.text(fixture.find(designerSelectionIdentifier), text) == UiStatus.success &&
        text != "No control selected.";
}

// Left alone, the Designer draws and presents nothing on any page. Each kind of input and change still
// shows, and then the Designer is idle again.
unittest
{
    immutable measuring = environment.get("BLUELAVA_FRAME_TIMES").length != 0;
    string directory = testDirectory("designer-window");
    scope (exit) rmdirRecurse(directory);
    auto projects = new ProjectCatalog(buildPath(directory, "settings.json"), null);
    string project, error;
    assert(projects.createProject("Idle", "idle", directory, project, error), error);
    string game = buildPath(project, "project", "game");
    writeProject(game);

    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    config.render_on_demand = !measuring;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    scope (exit) context.destroy();
    auto modules = context.modules();
    modules.setExecutionEnvironment(ModuleExecutionEnvironment.designer);
    BuiltinResourceRoot resources;
    assert(findBuiltinResourceRoot(BuiltinResourceSearch.fromProcess(null), resources) ==
        BuiltinResourceRootStatus.found);
    assert(context.resources().add(builtinResourceProvider, new BuiltinResourceProvider(resources)));
    WindowRequest request;
    request.title = "Blue Lava Designer test";
    request.width = 1440;
    request.height = 900;
    foreach (descriptor; [sulfurWindowModuleDescriptor(context, request), sulfurInputModuleDescriptor(context),
        sulfurUiModuleDescriptor(context), sulfurGraphicsModuleDescriptor(context),
        sulfurSceneModuleDescriptor(context), sulfurScenePresentationModuleDescriptor(context)])
        assert(modules.registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(modules.activateCapabilities([inputCapability, uiCapability, graphicsCapability, sceneCapability,
        scenePresentationCapability]) == ModuleActivationStatus.success);

    ulong frames;
    Fixture fixture;
    fixture.context = context;
    fixture.frames = &frames;
    fixture.ui = cast(UiCapability) modules.capabilityProvider(uiCapability);
    fixture.graphics = cast(SulfurGraphicsAccess) modules.capabilityProvider(graphicsCapability);
    auto window = (cast(SulfurWindowAccess) modules.activeModule(sulfurWindowModuleIdentifier)).nativeWindow();
    assert(sulfur_window_get_default_pane(window, &fixture.interfacePane) == SULFUR_STATUS_SUCCESS);
    sulfur_window_information information;
    assert(sulfur_window_get_information(window, &information) == SULFUR_STATUS_SUCCESS);
    fixture.windowId = information.id;
    fixture.input = (cast(SulfurInputAccess) modules.capabilityProvider(inputCapability)).nativeInput();
    fixture.pointer = testPointer(fixture.input);

    UiControlHandle root;
    UiFailure failure;
    assert(fixture.ui.createControl(UiControlHandle.init, designerInterface("test"), root, failure) ==
        UiStatus.success, failure.describe());
    auto source = new ProjectSourceProvider();
    assert(context.resources().add("game", source));
    auto controller = new DesignerController(fixture.ui, new NoRunner(), "bluelavacli", projects);
    auto viewport = new SulfurDomainViewport(context, fixture.ui, source);
    assert(viewport.available());
    scope (exit) viewport.close();
    controller.attachViewport(viewport);
    auto canvas = new SulfurInterfaceCanvas(context, fixture.ui, source);
    scope (exit) canvas.close();
    assert(canvas.available());
    controller.attachCanvas(canvas);
    // tools/designer_frame_times.py also builds this file against older sources, which lack the Flow Editor.
    enum hasFlow = __traits(hasMember, DesignerController, "attachFlowCanvas");
    static if (hasFlow)
    {
        import bluelava.designer.flow_canvas : SulfurFlowCanvas;
        auto flowCanvas = new SulfurFlowCanvas(context, fixture.ui);
        scope (exit) flowCanvas.close();
        assert(flowCanvas.available());
        controller.attachFlowCanvas(flowCanvas);
        scope (exit) controller.flow().stop();
    }
    controller.attachEditKeys(cast(InputCapability) modules.capabilityProvider(inputCapability));
    scope (exit) controller.detachEditKeys();
    fixture.ui.addEventListener(controller);
    scope (exit) fixture.ui.removeEventListener(controller);
    sulfur_runtime_hook inputHook, frameHook;
    assert(context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &pollInput, cast(void*) controller,
        &inputHook) == SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) context.removeRuntimeHook(inputHook);
    assert(context.registerRuntimeHook(SULFUR_RUNTIME_RENDER, 0, &countFrame, &frames, &frameHook) ==
        SULFUR_STATUS_SUCCESS);
    scope (exit) cast(void) context.removeRuntimeHook(frameHook);
    controller.startup(project);
    fixture.run(5);
    assert(frames != 0 && fixture.interfaceDraws != 0);

    if (measuring)
    {
        fixture.measure();
        return;
    }

    fixture.expectIdle("The Projects page");
    fixture.expectInterface("hovering a button", { fixture.point(moduleScriptIdentifier); });
    fixture.expectInterface("opening a menu", { fixture.click(buildMenuIdentifier); });
    assert(fixture.ui.isDropdownOpen(fixture.find(buildMenuIdentifier)));
    fixture.expectInterface("closing a menu", { fixture.click(buildMenuIdentifier); });
    assert(!fixture.ui.isDropdownOpen(fixture.find(buildMenuIdentifier)));
    fixture.expectInterface("dragging a splitter", {
        fixture.drag("designer.projects.splitter", leftButton, 60, 0);
    });

    static if (hasFlow)
    {
        fixture.expectInterface("opening the Flow Editor", { fixture.click(moduleScriptIdentifier); });
        fixture.expectIdle("The Flow Editor");
        fixture.expectInterface("moving the flow", { fixture.drag(flowSurfaceIdentifier, leftButton, 90, 40); });
        fixture.expectInterface("zooming the flow", {
            fixture.point(flowSurfaceIdentifier);
            sulfur_input_event wheel;
            wheel.kind = sulfur_input_event_kind.SULFUR_INPUT_SCROLLED;
            wheel.value = 2;
            fixture.send(wheel);
        });
        fixture.expectInterface("fitting the flow", { fixture.click(flowFitIdentifier); });
        fixture.expectIdle("The moved flow");
        static if (__traits(hasMember, SulfurFlowCanvas, "nodePlace"))
        {
            import std.algorithm.searching : canFind;
            controller.flow().finish();
            fixture.click(flowFitIdentifier);
            fixture.settle("the whole flow");
            string manifest = buildPath(game, "manifest.json");
            string notes = buildPath(game, ".bluelava", "flow.json");
            immutable authored = readText(manifest);
            fixture.expectInterface("moving a step", { fixture.dragFlow(flowCanvas, "screen/hud", false, null, 60, 30); });
            assert(readText(notes).canFind("screen/hud"), readText(notes));
            assert(readText(manifest) == authored);
            fixture.expectInterface("connecting a screen with a step", {
                fixture.dragFlow(flowCanvas, "screen/hud", true, "session/active");
            });
            string asked;
            assert(fixture.ui.text(fixture.find("designer.flow.details"), asked) == UiStatus.success);
            assert(asked.canFind("leads to Playing"), asked);
            assert(controller.undo() && !exists(notes) && readText(manifest) == authored);
            fixture.expectIdle("The undone flow");
        }
    }
    fixture.expectInterface("opening the script editor", { fixture.openScripts(); });
    fixture.expectIdle("The Script Editor");
    fixture.expectInterface("scrolling a list", {
        fixture.point(scriptListIdentifier);
        sulfur_input_event wheel;
        wheel.kind = sulfur_input_event_kind.SULFUR_INPUT_SCROLLED;
        wheel.value = -3;
        fixture.send(wheel);
    });
    fixture.expectInterface("choosing a script", { fixture.click(scriptListIdentifier); });
    fixture.expectInterface("focusing the text field", { fixture.click(scriptEditorIdentifier); });
    fixture.expectInterface("typing", {
        sulfur_input_event typed;
        typed.kind = sulfur_input_event_kind.SULFUR_INPUT_TEXT_COMMITTED;
        typed.text = "x";
        fixture.send(typed);
    });
    string text;
    assert(fixture.ui.text(fixture.find(scriptEditorIdentifier), text) == UiStatus.success);
    assert(text.length == "function start() {}\nx".length, text);
    fixture.expectIdle("A focused text field");
    // tools/designer_frame_times.py also builds this file against older sources, which lack names for these controls.
    enum suggestions = "designer.script.suggestions";
    fixture.expectInterface("a suggestion for an engine call", {
        sulfur_input_event typed;
        typed.kind = sulfur_input_event_kind.SULFUR_INPUT_TEXT_COMMITTED;
        typed.text = "\nbluelava.entity_cr";
        fixture.send(typed);
    });
    fixture.expectInterface("choosing the suggestion", {
        double x, y, width, height;
        assert((cast(UiControlGeometry) fixture.ui).controlBounds(fixture.find(suggestions),
            x, y, width, height) == UiStatus.success);
        fixture.point(suggestions, 0, 15 - height / 2);
        fixture.button(leftButton, true);
        fixture.button(leftButton, false);
    });
    assert(fixture.ui.text(fixture.find(scriptEditorIdentifier), text) == UiStatus.success);
    assert(text == "function start() {}\nx\nbluelava.entity_create()", text);
    size_t anchor, caret;
    assert(fixture.ui.getTextSelection(fixture.find(scriptEditorIdentifier), anchor, caret) == UiStatus.success);
    assert(caret == text.length - 1);
    assert(fixture.ui.text(fixture.find("designer.script.hint"), text) == UiStatus.success);
    assert(text.length != 0 && text[0 .. 11] == "Argument 1:", text);
    fixture.expectIdle("The hint for a call");
    fixture.expectInterface("choosing a tab", {
        assert(fixture.ui.selectTab(fixture.find(scriptTrustTabsIdentifier),
            fixture.find(scriptTrustModTabIdentifier)) == UiStatus.success);
    });

    fixture.expectView("opening the UI Designer", { fixture.click(moduleDesignerIdentifier); });
    fixture.expectIdle("The UI Designer");
    resizeControls(fixture, controller, canvas, game);
    fixture.expectIdle("The UI Designer after resizing");
    fixture.expectInterface("opening the Input page", { fixture.click(moduleInputIdentifier); });
    fixture.expectIdle("The Input page");

    fixture.expectView("opening the Domain Modeler", { fixture.click(moduleModelerIdentifier); });
    fixture.expectIdle("The Domain Modeler");
    fixture.expectView("orbiting the 3D view", { fixture.drag(modelerSurfaceIdentifier, rightButton, 80, 30); });
    fixture.expectView("zooming the 3D view", {
        fixture.point(modelerSurfaceIdentifier);
        sulfur_input_event wheel;
        wheel.kind = sulfur_input_event_kind.SULFUR_INPUT_SCROLLED;
        wheel.value = 2;
        fixture.send(wheel);
    });
    fixture.expectView("resizing the 3D view", {
        fixture.drag("designer.modeler.hierarchy-column.splitter", leftButton, 60, 0);
    });
    fixture.expectView("choosing an entity", { fixture.click(modelerSurfaceIdentifier); });
    fixture.expectInterface("opening the timeline", { fixture.click(tl ~ "toggle"); });
    assert(fixture.ui.text(fixture.find(statusIdentifier), text) == UiStatus.success);
    assert(fixture.shown(timelinePanel), text);
    fixture.expectIdle("A timeline that is not playing");
    immutable drawn = fixture.viewDraws;
    fixture.click(tl ~ "play");
    fixture.run(60);
    assert(fixture.viewDraws > drawn + 5, "timeline playback does not move the 3D view");
    fixture.expectIdle("A timeline that has finished");
    fixture.click(tl ~ "toggleClose");
    fixture.expectView("looking through the game camera", { fixture.click(modelerGameCameraIdentifier); });
    fixture.expectIdle("The game camera");
    fixture.expectView("saving a scene file", { write(buildPath(game, "scene", "box.x3d"), boxScene("0 1 0")); }, 400);
    fixture.click(modelerGameCameraIdentifier);
    static if (__traits(compiles, modelerSnapGridIdentifier))
        snapDrags(fixture, controller, game);
    paintLargeMap(fixture, controller, game);
}

// The program itself leaves its window alone too, once the project is open.
version (linux) unittest
{
    import std.algorithm.searching : count;
    import std.process : Config, execute;

    if (environment.get("BLUELAVA_FRAME_TIMES").length != 0)
        return;
    string directory = testDirectory("designer-program");
    scope (exit) rmdirRecurse(directory);
    auto projects = new ProjectCatalog(buildPath(directory, "settings.json"), null);
    string project, error;
    assert(projects.createProject("Idle", "idle", directory, project, error), error);
    writeProject(buildPath(project, "project", "game"));
    enum ticks = 400;
    auto program = execute([buildPath(environment["TEST_SRCDIR"], "_main", "designer", "bluelava-designer"),
        project, "--frames", ticks.to!string],
        ["WAYLAND_DEBUG": "client", "XDG_CONFIG_HOME": directory], Config.none);
    assert(program.status == 0, program.output);
    immutable presented = program.output.count(".commit()");
    assert(presented > 0 && presented < ticks / 8, "an idle Designer presented " ~ presented.to!string ~ " frames");
}
