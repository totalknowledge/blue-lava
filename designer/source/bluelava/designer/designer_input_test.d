// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.designer_input_test;

import bluelava.designer.designer;
import bluelava.designer.input_mapping;
import bluelava.designer.pages;
import bluelava.designer.projects;
import bluelava.designer.script_languages;
import bluelava.modules.input.api;
import bluelava.modules.ui.api;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, rmdirRecurse, tempDir, write;
import std.json : JSONValue, parseJSON;
import std.path : buildPath;
import std.process : environment;
import std.typecons : BlackHole;

private string scratchDirectory(string name)
{
    string root = environment.get("TEST_TMPDIR", tempDir());
    string directory = buildPath(root, "designer-input-test-" ~ name);
    mkdirRecurse(directory);
    return directory;
}

private void writeBareProject(string path, string identifier, string displayName)
{
    mkdirRecurse(buildPath(path, "project", "game"));
    write(buildPath(path, "project.json"),
        "{\n  \"projectIdentifier\": \"" ~ identifier ~ "\",\n  \"displayName\": \"" ~ displayName ~
        "\",\n  \"buildRoot\": \"build\",\n  \"bundleRoot\": \"bundle\"\n}\n");
    write(buildPath(path, "project", "game", "manifest.json"),
        "{\"identifier\":\"" ~ identifier ~ "\",\"title\":\"" ~ displayName ~ "\"}\n");
}

private UiEvent buttonEvent(string identifier)
{
    UiEvent event;
    event.kind = UiEventKind.activated;
    event.controlIdentifier = identifier;
    return event;
}

private class FakeUi : BlackHole!UiCapability, UiTextEditing
{
    uint[string] fieldEdits;
    size_t[2][string] textSelections;

    UiStatus textEdits(UiControlHandle control, out uint edits)
    {
        auto found = nameOf(control) in fieldEdits;
        edits = found is null ? 0 : *found;
        return found is null ? UiStatus.controlNotFound : UiStatus.success;
    }

    UiStatus editText(UiControlHandle control, UiTextEdit edit)
    {
        return (nameOf(control) in fieldEdits) is null ? UiStatus.controlNotFound : UiStatus.success;
    }

    override UiStatus controlKind(UiControlHandle control, out UiControlKind kind)
    {
        kind = (nameOf(control) in fieldEdits) !is null ? UiControlKind.textField : UiControlKind.button;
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

    string[string] texts;
    double[string] values;
    bool[string] enabled;
    bool[string] visible;
    bool[string] modals;
    UiCollectionItem[ulong] items;
    ulong[] itemOrder;
    ulong[][string] itemsByControl;
    ulong[] selected;
    UiControlDescription[string] created;
    ulong[string] dropdownChoice;
    string[][string] dropdownLabels;
    ulong[string] chosenItem;

    private ulong nextHandle = 1;
    private ulong[string] handles;
    private string[ulong] names;
    private string[][ulong] createdNames;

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

    override UiStatus createControl(UiControlHandle, const UiControlDescription description,
        out UiControlHandle control, out UiFailure)
    {
        string[] namesMade;
        void add(const UiControlDescription item)
        {
            if (item.identifier.length != 0)
            {
                created[item.identifier] = cast(UiControlDescription) item;
                findControl(item.identifier);
                if (item.kind == UiControlKind.textField)
                {
                    texts[item.identifier] = item.text;
                }
                namesMade ~= item.identifier;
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

    override bool destroyControl(UiControlHandle control)
    {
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

    override UiStatus setDropdownItems(UiControlHandle control, const UiDropdownItem[] items)
    {
        string[] labels;
        foreach (item; items)
        {
            labels ~= item.label;
        }
        dropdownLabels[nameOf(control)] = labels;
        dropdownChoice.remove(nameOf(control));
        return UiStatus.success;
    }

    override UiStatus dropdownSelection(UiControlHandle control, out UiDropdownChoice choice)
    {
        choice.itemId = dropdownChoice.get(nameOf(control), 0);
        return UiStatus.success;
    }

    override UiStatus selectDropdownItem(UiControlHandle control, ulong itemId)
    {
        dropdownChoice[nameOf(control)] = itemId;
        return UiStatus.success;
    }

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
}

private class FakeRunner : BuildRunner
{
    bool running;
    string[] started;

    bool isRunning() const
    {
        return running;
    }

    bool start(const string[] arguments, out string error)
    {
        started = arguments.dup;
        running = true;
        return true;
    }
}

private final class FakeInput : BlackHole!InputCapability
{
    InputCaptureRequest lastRequest;
    InputCaptureResult capture;
    InputDeviceInfo[] connected;
    InputControlInfo[][ulong] controls;
    double[ulong][ulong] values;
    bool capturing;

    override InputStatus registerContext(const InputContextDefinition, out InputFailure)
    {
        return InputStatus.success;
    }

    override InputStatus registerAction(const InputActionDefinition, out InputFailure)
    {
        return InputStatus.success;
    }

    override InputStatus registerBinding(const InputBindingDefinition, out InputFailure)
    {
        return InputStatus.success;
    }

    override InputStatus activateContext(string, InputOwnerId = InputOwnerId.init)
    {
        return InputStatus.success;
    }

    override InputStatus deactivateContext(string, InputOwnerId = InputOwnerId.init)
    {
        return InputStatus.success;
    }

    override void addListener(InputListener)
    {
    }

    override void removeListener(InputListener)
    {
    }

    override InputStatus beginBindingCapture(const InputCaptureRequest request, out InputFailure)
    {
        lastRequest = request;
        capturing = true;
        capture = InputCaptureResult.init;
        capture.state = InputCaptureState.capturing;
        capture.action = request.action;
        capture.bindingIdentifier = request.bindingIdentifier;
        return InputStatus.success;
    }

    override void cancelBindingCapture()
    {
        if (!capturing)
        {
            return;
        }
        capturing = false;
        capture.state = InputCaptureState.cancelled;
    }

    override InputCaptureResult bindingCaptureState()
    {
        return capture;
    }

    void finish(string control, InputDeviceClassification device, InputControlKind kind, uint modifiers = 0)
    {
        capturing = false;
        capture.state = InputCaptureState.captured;
        capture.capturedControl.control = control;
        capture.capturedControl.deviceClass = device;
        capture.capturedControl.controlKind = kind;
        capture.modifiers = modifiers;
    }

    override InputDeviceInfo[] devices()
    {
        return connected.dup;
    }

    override InputControlInfo[] deviceControls(InputDeviceHandle device)
    {
        return controls.get(device.value, null).dup;
    }

    override bool controlState(InputDeviceHandle device, size_t controlIndex, out double value)
    {
        if (auto found = device.value in values)
        {
            if (auto level = controlIndex in *found)
            {
                value = *level;
                return true;
            }
        }
        return false;
    }

    void connectPad()
    {
        InputDeviceInfo pad;
        pad.handle = InputDeviceHandle(7);
        pad.classification = InputDeviceClassification.controller;
        pad.name = "Test Pad";
        connected = [pad];
        controls[7] = [
            InputControlInfo(0, InputControlKind.button, 0, 305, 305, "controller.east", 0, 1),
            InputControlInfo(1, InputControlKind.absoluteAxis, 0, 0, 0, "controller.left_x", -1, 1),
        ];
        values[7][0] = 0;
        values[7][1] = 0;
    }
}

unittest
{
    bool[string] seen;
    bool mouse;
    bool padButton;
    bool padAxis;
    foreach (choice; inputControls())
    {
        assert(choice.control !in seen, choice.control);
        seen[choice.control] = true;
        mouse = mouse || choice.control == "mouse.left";
        padButton = padButton || choice.control == "controller.east";
        padAxis = padAxis || choice.control == "controller.left_x";
    }
    assert(mouse && padButton && padAxis);
    assert(inputControlCaption("mouse.left") == "Left mouse");
    assert(inputControlCaption("controller.east") == "East (B)");
    assert(inputControlAnalog("controller.left_x") && inputControlAnalog("controller.left_trigger"));
    assert(!inputControlAnalog("key.space") && !inputControlAnalog("controller.south"));

    string root = scratchDirectory("mixed");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "harbor");
    writeBareProject(project, "harbor", "Harbor");
    string game = buildPath(project, "project", "game");
    mkdirRecurse(buildPath(game, "input"));
    string path = buildPath(game, "input", "controls.json");
    string mixed = `{
  "identifier": "controls",
  "contexts": [
    { "identifier": "play", "activeByDefault": true }
  ],
  "actions": [
    { "identifier": "jump", "displayName": "Jump", "valueKind": "digital", "contextIdentifier": "play" },
    { "identifier": "move", "displayName": "Move", "valueKind": "scalar", "contextIdentifier": "play" }
  ],
  "bindings": [
    { "identifier": "jump-key", "action": "jump", "context": "play", "kind": "control", "primary": { "deviceClass": "keyboard", "controlKind": "key", "control": "key.space" } },
    { "identifier": "jump-pad", "action": "jump", "context": "play", "kind": "control", "primary": { "deviceClass": "controller", "controlKind": "button", "control": "controller.east" } },
    { "identifier": "move-pad", "action": "move", "context": "play", "kind": "control", "primary": { "deviceClass": "controller", "controlKind": "absoluteAxis", "control": "controller.left_x" }, "deadZone": 0.2 },
    { "identifier": "move-left", "action": "move", "context": "play", "kind": "control", "primary": { "deviceClass": "controller", "controlKind": "absoluteAxis", "control": "controller.left_x" }, "deadZone": 0.2, "invert": true }
  ]
}
`;
    write(path, mixed);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    FakeUi ui;
    FakeInput input;
    DesignerController controller;
    void openDesigner()
    {
        ui = new FakeUi();
        input = new FakeInput();
        controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
        controller.startup(null);
        controller.attachEditKeys(input);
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
    string field(string key)
    {
        foreach (index; 0 .. 30)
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

    openDesigner();
    scope (exit) controller.detachEditKeys();
    assert(rows().canFind("Key: Space") && rows().canFind("Controller: East (B)") &&
        rows().canFind("Controller: Left stick X"), rows().to!string);
    assert(ui.texts[inputControllerTestIdentifier].canFind("No controller is connected"),
        ui.texts.get(inputControllerTestIdentifier, ""));

    // Opposite stick directions are not a conflict; sharing a button with the same invert is.
    selectRow("Controller: Left stick X");
    assert(note().length == 0, note());
    assert(field("deadZone").length != 0 && field("invert").length != 0);
    type("deadZone", "0.35");
    assert(file()["bindings"].array[2]["deadZone"].floating == 0.35);
    assert(file()["bindings"].array[0]["primary"]["control"].str == "key.space");
    assert(file()["bindings"].array[1]["primary"]["control"].str == "controller.east");

    selectRow("Jump (jump)");
    controller.onUiEvent(buttonEvent(inputAddBindingIdentifier));
    choose("primary", "East (B)");
    assert(note().canFind("Conflict: East (B) also triggers jump"), note());
    assert(rows().canFind("Controller: East (B)  (conflict)"));
    choose("primary", "Left mouse");
    assert(file()["bindings"].array[$ - 1]["primary"]["control"].str == "mouse.left");
    assert(file()["bindings"].array[$ - 1]["primary"]["deviceClass"].str == "pointer");
    assert(note().length == 0, note());

    // Listen writes the captured control. Cancel leaves the binding alone.
    selectRow("Key: Space");
    controller.onUiEvent(buttonEvent(inputListenIdentifier));
    assert(input.capturing && input.lastRequest.allowKeyboard && input.lastRequest.allowMouse &&
        input.lastRequest.allowController && input.lastRequest.cancelControl == "key.escape");
    assert(ui.texts[inputStatusIdentifier].canFind("Press a key, mouse button or controller"));
    controller.onUiEvent(buttonEvent(inputCancelListenIdentifier));
    assert(!input.capturing && file()["bindings"].array[0]["primary"]["control"].str == "key.space");
    assert(ui.texts[inputStatusIdentifier] == "Stopped listening.");

    controller.onUiEvent(buttonEvent(inputListenIdentifier));
    input.finish("controller.south", InputDeviceClassification.controller, InputControlKind.button);
    controller.pollInput();
    assert(file()["bindings"].array[0]["primary"]["control"].str == "controller.south");
    assert(file()["bindings"].array[1]["primary"]["control"].str == "controller.east");
    assert(ui.texts[inputStatusIdentifier] == "Bound South (A).");

    // Reopening keeps the mixed mapping, including the binding that was not edited.
    string[] before = rows();
    string saved = readText(path);
    openDesigner();
    controller.attachEditKeys(input);
    assert(rows() == before, rows().to!string);
    assert(readText(path) == saved);
    assert(file()["bindings"].array[1]["primary"]["control"].str == "controller.east");
    assert(file()["bindings"].array[2]["deadZone"].floating == 0.35);

    input.connectPad();
    input.values[7][0] = 1;
    input.values[7][1] = -0.75;
    controller.pollInput();
    string test = ui.texts[inputControllerTestIdentifier];
    assert(test.canFind("Test Pad") && test.canFind("controller.east") && test.canFind("1.00") &&
        test.canFind("controller.left_x") && test.canFind("-0.75"), test);
}

// Reads of input actions are found through constants, helper functions and events. A name that the
// source does not fix counts as computed.
unittest
{
    static ScriptInputUse use(string language, string text)
    {
        ScriptSyntax syntax;
        assert(languageById(language, syntax));
        return findScriptInputUse([ScriptSource("script", syntax, text)]);
    }
    static string[] names(const ScriptInputUse found)
    {
        string[] result;
        foreach (read; found.named)
        {
            result ~= read.action ~ ":" ~ read.line.to!string;
        }
        return result;
    }

    auto direct = use("javascript", "// input_action_active(\"old\")\nconst jump = \"jump\";\n" ~
        "const down = api.input_action_active(\"dive\");\napi.input_action_pressed(jump, 0);\n");
    assert(names(direct) == ["dive:3", "jump:4"] && direct.computed.length == 0, names(direct).to!string);

    // Helpers pass their parameter on, also through each other, and a parameter hides a constant.
    string helpers = "function value(action) {\n    return Number(api.input_action_value(action));\n}\n" ~
        "const axis = (less, more) => value(more) - value(less);\n" ~
        "function on_update() {\n    move(axis(\"left\", \"right\"), value(\"thrust\"));\n}\n";
    auto helped = use("javascript", helpers);
    assert(helped.computed.length == 0, helped.computed.to!string);
    assert(names(helped).canFind("left:6") && names(helped).canFind("right:6") && names(helped).canFind("thrust:6") &&
        helped.named.length == 3, names(helped).to!string);

    foreach (source; [
        "api.input_action_active(\"swim_\" + side);",
        "for (const name of names) api.input_action_active(name);",
        "names.some(name => api.input_action_active(name));",
        "const read = api.input_action_active; read(\"jump\");",
        "api[\"input_action_active\"](\"jump\");",
        "const api = bluelava; api[query](\"jump\");",
        "api.input_action_active(`jump`);",
        "let name = \"jump\"; name = other; api.input_action_active(name);",
        "export function held(name) { return api.input_action_active(name); }",
        "function held(name) { return api.input_action_active(name); }\nnames.filter(held);",
        "api.event_on(\"input_action\", event => run(event));",
        "api.event_on(\"input_action\", event => handlers[event.action]());",
        "api.event_on(\"input_action\", ({ action }) => run(action));",
        "api.event_on(kind, event => run(event));",
    ])
    {
        assert(use("javascript", source).computed.length != 0, source);
    }

    auto events = use("javascript", "api.event_on(\"input_action\", event => {\n" ~
        "    if (event.context !== \"menus\") return;\n    if (event.action === \"confirm\") start();\n" ~
        "    if (\"back\" == event[\"action\"]) stop();\n" ~
        "    switch (event.action) {\n        case \"up\": case \"down\": move();\n    }\n});\n");
    assert(names(events) == ["confirm:3", "back:4", "up:5", "down:5"] && events.contexts == ["menus"] &&
        events.computed.length == 0, names(events).to!string ~ events.computed.to!string);
    // Another event's action is not an input action.
    auto other = use("javascript", "api.event_on(\"ui\", event => run(event.action));");
    assert(other.named.length == 0 && other.computed.length == 0);

    auto python = use("python", "from bluelava import input_action_active\n" ~
        "def held(name):\n    return input_action_active(name)\n\n" ~
        "def on_update(domain, entity, delta):\n    if held(\"dive\"):\n        pass\n");
    assert(names(python) == ["dive:6"] && python.computed.length == 0, python.computed.to!string);
    auto compiled = use("d", "extern(C) long input_action_active(const(char)* text, size_t length);\n" ~
        "void on_update(long domain, long entity, long delta)\n{\n" ~
        "    if (input_action_active(\"dive\".ptr, 4)) {}\n}\n");
    assert(names(compiled) == ["dive:4"] && compiled.computed.length == 0, compiled.computed.to!string);
    auto java = use("java", "public class Fish {\n    static void on_input(long event) {\n" ~
        "        if (host.event_text(event, \"action\").equals(\"dive\")) {}\n    }\n" ~
        "    static void on_init(long a, long b, long c) { host.event_on_handle(\"input_action\", \"on_input\"); }\n}\n");
    assert(names(java) == ["dive:3"] && java.computed.length == 0, java.computed.to!string);
}

// The Input page shows what reacts to the selected action, links to it, and tells an unused action
// from one whose use depends on what a script computes.
unittest
{
    string root = scratchDirectory("consumers");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "reef");
    writeBareProject(project, "reef", "Reef");
    string game = buildPath(project, "project", "game");
    foreach (folder; ["input", "script", "prefab", "configuration", "cutscene"])
    {
        mkdirRecurse(buildPath(game, folder));
    }
    string manifest = `{"identifier":"reef","title":"Reef","startupDomains":[{"identifier":"sea"}],` ~
        `"startupInstances":[{"domainIdentifier":"sea","prefabIdentifier":"reef"}],"scripts":["@script:menu"]}`;
    write(buildPath(game, "manifest.json"), manifest);
    write(buildPath(game, "configuration", "game-defaults.json"),
        `{"scopeLevel":"gameDeveloper","entries":{"scripting.api.input":true,"scripting.api.event":true}}`);
    write(buildPath(game, "prefab", "reef.json"), `{"identifier":"reef","entities":[` ~
        `{"localId":"rock","name":"Rock"},{"localId":"fish","name":"Fish","scripts":["@script:swim"]},` ~
        `{"localId":"minnow","name":"Minnow","scripts":["@script:swim"]}]}`);
    void script(string name, string source, string surfaces = `"event","input"`)
    {
        write(buildPath(game, "script", name ~ ".js"), source);
        write(buildPath(game, "script", name ~ ".json"), `{"identifier":"` ~ name ~ `","resource":"game://@script:` ~
            name ~ `.js","language":"javascript","requiredSurfaces":[` ~ surfaces ~ `]}`);
    }
    script("swim", "const api = bluelava;\nfunction held(action) {\n    return api.input_action_active(action);\n}\n" ~
        "function on_update() {\n    if (held(\"swim_right\")) go();\n    if (held(\"confirm\")) dash();\n}\n");
    script("menu", "bluelava.event_on(\"input_action\", event => {\n    if (event.context !== \"menus\") return;\n" ~
        "    if (event.action === \"confirm\") start();\n});\n" ~
        "function on_update() { bluelava.input_action_active(\"swim_right\"); }\n");
    write(buildPath(game, "cutscene", "intro.json"), `{"identifier":"intro","skipAction":"skip"}`);
    string controls = buildPath(game, "input", "controls.json");
    string menus = buildPath(game, "input", "menus.json");
    static string binding(string action, string context, string key)
    {
        return `{"identifier":"` ~ action ~ `-key","action":"` ~ action ~ `","context":"` ~ context ~
            `","kind":"control","primary":{"deviceClass":"keyboard","controlKind":"key","control":"` ~ key ~ `"}}`;
    }
    static string action(string name, string context)
    {
        return `{"identifier":"` ~ name ~ `","valueKind":"digital","contextIdentifier":"` ~ context ~ `"}`;
    }
    write(controls, `{"identifier":"controls","contexts":[{"identifier":"gameplay"}],"actions":[` ~
        action("swim_left", "gameplay") ~ "," ~ action("swim_right", "gameplay") ~ "," ~
        action("confirm", "gameplay") ~ "," ~ action("skip", "gameplay") ~ `],"bindings":[` ~
        binding("swim_left", "gameplay", "key.left") ~ "," ~ binding("swim_right", "gameplay", "key.right") ~ "," ~
        binding("confirm", "gameplay", "key.space") ~ `]}`);
    write(menus, `{"identifier":"menus","contexts":[{"identifier":"menus"}],"actions":[` ~
        action("confirm", "menus") ~ `],"bindings":[{"identifier":"menu-confirm","action":"confirm","context":"menus",` ~
        `"kind":"control","primary":{"deviceClass":"keyboard","controlKind":"key","control":"key.enter"}}]}`);
    string savedControls = readText(controls);
    string savedMenus = readText(menus);

    string error;
    auto projects = new ProjectCatalog(buildPath(root, "settings.json"), root);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    void press(string identifier)
    {
        assert(identifier in ui.created || !identifier.canFind("consumer") && !identifier.canFind("connect"), identifier);
        controller.onUiEvent(buttonEvent(identifier));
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
        assert(false, "no row " ~ text);
    }
    void openFile(string file)
    {
        foreach (index, label; ui.dropdownLabels[inputFileIdentifier])
        {
            if (label == file)
            {
                UiEvent chosen;
                chosen.kind = UiEventKind.dropdownSelectionChanged;
                chosen.controlIdentifier = inputFileIdentifier;
                chosen.itemId = index + 1;
                controller.onUiEvent(chosen);
            }
        }
    }
    string group(string name)
    {
        string text;
        void read(const UiControlDescription item)
        {
            text ~= item.text ~ " ";
            foreach (child; item.children)
            {
                read(child);
            }
        }
        if (auto found = "designer.input." ~ name in ui.created)
        {
            read(*found);
        }
        return text;
    }
    string rowOf(string label)
    {
        foreach (index; 0 .. 10)
        {
            string identifier = inputConsumerPrefix ~ index.to!string;
            if (auto card = identifier in ui.created)
            {
                if (card.children[0].text == label)
                {
                    return identifier;
                }
            }
        }
        assert(false, "no consumer " ~ label);
    }
    void choose(string identifier, string label)
    {
        foreach (item; ui.created[identifier].dropdownItems)
        {
            if (item.label.canFind(label))
            {
                ui.dropdownChoice[identifier] = item.id;
                return;
            }
        }
        assert(false, "no choice " ~ label);
    }
    string selectedEntity()
    {
        return ui.texts[modelerSelectionIdentifier];
    }

    // An action that nothing reads has its key, and says that nothing happens.
    press(moduleInputIdentifier);
    selectRow("swim_left");
    assert(group("triggers").canFind("Key: Left"), group("triggers"));
    assert(group("unused").canFind("Not used") && group("used").length == 0 && group("unclear").length == 0);
    assert(group("connect").canFind(`input_action_active("swim_left")`), group("connect"));

    // Its key leads to the same answer.
    selectRow("Key: Left");
    assert(group("unused").canFind("Not used"));

    // The target opens in the Domain Modeler. An existing script opens with it chosen for Attach.
    choose(inputConnectTargetIdentifier, "Fish");
    press(inputConnectShowIdentifier);
    assert(ui.visible[modelerPageIdentifier] && !ui.visible[inputPageIdentifier]);
    assert(selectedEntity().canFind("Fish"), selectedEntity());
    press(moduleInputIdentifier);
    selectRow("swim_left");
    choose(inputConnectTargetIdentifier, "Rock");
    choose(inputConnectScriptIdentifier, "swim.js");
    press(inputConnectOpenIdentifier);
    assert(ui.visible[scriptPageIdentifier] && ui.texts[scriptEditorIdentifier].canFind("swim_right"));
    assert(ui.dropdownLabels[scriptAttachTargetIdentifier][ui.dropdownChoice[scriptAttachTargetIdentifier] - 1] ==
        "Entity: reef / Rock");
    // A new script keeps the target too.
    press(moduleInputIdentifier);
    selectRow("swim_left");
    choose(inputConnectTargetIdentifier, "Minnow");
    choose(inputConnectScriptIdentifier, "New script");
    press(inputConnectOpenIdentifier);
    assert(ui.isModalOpen(ui.findControl(scriptNewDialogIdentifier)));
    ui.texts[scriptNewNameIdentifier] = "left";
    UiEvent accepted;
    accepted.kind = UiEventKind.modalResult;
    accepted.controlIdentifier = scriptNewDialogIdentifier;
    accepted.actionId = dialogAcceptAction;
    controller.onUiEvent(accepted);
    assert(ui.texts[scriptEditorIdentifier].canFind("// left"));
    assert(ui.dropdownLabels[scriptAttachTargetIdentifier][ui.dropdownChoice[scriptAttachTargetIdentifier] - 1] ==
        "Entity: reef / Minnow");
    assert(ui.texts[scriptAttachStatusIdentifier].canFind(`input_action_active("swim_left")`));
    // A script that names the action and is attached to nothing is known, and does not count as working.
    write(buildPath(game, "script", "left.js"), "bluelava.input_action_active(\"swim_left\");\n");
    press(moduleInputIdentifier);
    selectRow("swim_left");
    assert(group("used").canFind("nothing receives it yet") && group("used").canFind("not attached") &&
        group("connect").length != 0, group("used"));
    write(buildPath(game, "script", "left.js"), "\n");

    // Two scripts read one action, one of them on two entities. Each link leads to its own place.
    press(moduleInputIdentifier);
    selectRow("swim_right");
    assert(group("used").canFind("swim.js") && group("used").canFind("Reads this action on line 6.") &&
        group("used").canFind("menu.js") && group("used").canFind("line 5"), group("used"));
    assert(group("connect").length == 0 && group("unused").length == 0 && group("unclear").length == 0);
    press(rowOf("swim.js") ~ ".target.1");
    assert(ui.visible[modelerPageIdentifier] && selectedEntity().canFind("Minnow"), selectedEntity());
    press(moduleInputIdentifier);
    assert(group("used").canFind("swim.js"), "the action stays selected");
    press(rowOf("menu.js") ~ ".open");
    assert(ui.visible[scriptPageIdentifier] && ui.texts[scriptEditorIdentifier].canFind("event_on"));
    size_t[2] selection = ui.textSelections[scriptEditorIdentifier];
    assert(ui.texts[scriptEditorIdentifier][selection[0] .. selection[1]].canFind("swim_right"));

    // A link never drops edits of another script. Text that only came from the file is no edit.
    UiEvent edited;
    edited.kind = UiEventKind.textChanged;
    edited.controlIdentifier = scriptEditorIdentifier;
    controller.onUiEvent(edited);
    press(moduleInputIdentifier);
    press(rowOf("swim.js") ~ ".open");
    assert(ui.texts[scriptEditorIdentifier].canFind("held"));
    ui.texts[scriptEditorIdentifier] ~= "// mine\n";
    controller.onUiEvent(edited);
    press(moduleInputIdentifier);
    press(rowOf("menu.js") ~ ".open");
    assert(ui.visible[inputPageIdentifier] && ui.texts[scriptEditorIdentifier].canFind("// mine") &&
        ui.texts[inputStatusIdentifier].canFind("unsaved changes"));
    press(rowOf("swim.js") ~ ".open");
    assert(ui.visible[scriptPageIdentifier] && ui.texts[scriptEditorIdentifier].canFind("// mine"));
    controller.onUiEvent(buttonEvent(scriptSaveIdentifier));

    // The cutscene that an action skips is a consumer without a script.
    press(moduleInputIdentifier);
    selectRow("skip");
    assert(group("used").canFind("Cutscene intro") && group("used").canFind("Skips the cutscene"), group("used"));
    assert(group("triggers").canFind("No key"));

    // One name in two contexts: a query reads both, a handler that checks the context only its own.
    selectRow("confirm");
    assert(group("triggers").canFind("Key: Space") && !group("triggers").canFind("Enter"));
    assert(group("used").canFind("swim.js") && !group("used").canFind("menu.js"), group("used"));
    assert(group("unclear").canFind("checks for the context menus"), group("unclear"));
    assert(group("same-name").canFind("the context menus (input/menus.json)"), group("same-name"));
    openFile("input/menus.json");
    selectRow("confirm");
    assert(group("triggers").canFind("Key: Enter") && !group("triggers").canFind("Space"));
    assert(group("used").canFind("swim.js") && group("used").canFind("menu.js"), group("used"));
    assert(group("same-name").canFind("the context gameplay (input/controls.json)"));
    press(rowOf("menu.js") ~ ".open");
    selection = ui.textSelections[scriptEditorIdentifier];
    assert(ui.texts[scriptEditorIdentifier][selection[0] .. selection[1]].canFind(`"confirm"`));
    press(moduleInputIdentifier);
    assert(group("triggers").canFind("Key: Enter"), "the menus context stays open");
    assert(ui.dropdownLabels[inputFileIdentifier][ui.dropdownChoice[inputFileIdentifier] - 1] == "input/menus.json");

    // A script that works out the name leaves the use open, also for an action that another script reads.
    script("remote", "const side = \"swim_left\";\nbluelava.input_action_active(names[turn]);\n");
    write(buildPath(game, "manifest.json"), `{"identifier":"reef","title":"Reef","startupDomains":[{"identifier":"sea"}],` ~
        `"startupInstances":[{"domainIdentifier":"sea","prefabIdentifier":"reef"}],` ~
        `"scripts":["@script:menu","@script:remote"]}`);
    press(moduleInputIdentifier);
    openFile("input/controls.json");
    selectRow("swim_left");
    assert(group("unused").length == 0 && group("used").length == 0);
    assert(group("unclear").canFind("Use cannot be determined") && group("unclear").canFind("on line 2") &&
        group("unclear").canFind(`"swim_left" on line 1`), group("unclear"));
    assert(group("connect").length != 0);
    selectRow("swim_right");
    assert(group("used").canFind("swim.js") && group("unclear").canFind("remote.js"));

    // Without the input API a script cannot read actions, so its computed names do not matter.
    script("remote", "bluelava.input_action_active(names[turn]);\n", `"event"`);
    press(moduleInputIdentifier);
    selectRow("swim_left");
    assert(group("unused").canFind("Not used"));

    // A compiled script and a native module cannot be read.
    write(buildPath(game, "script", "remote.json"), `{"identifier":"remote","resource":"game://@script:remote.wasm",` ~
        `"language":"webassembly","requiredSurfaces":["input"]}`);
    write(buildPath(game, "script", "remote.wasm"), "wasm");
    press(moduleInputIdentifier);
    selectRow("swim_left");
    assert(group("unclear").canFind("remote.wasm"), group("unclear"));

    // Looking, following links and coming back changed no binding.
    assert(readText(controls) == savedControls && readText(menus) == savedMenus);
}
