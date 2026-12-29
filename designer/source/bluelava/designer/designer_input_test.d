// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.designer_input_test;

import bluelava.designer.designer;
import bluelava.designer.input_mapping;
import bluelava.designer.pages;
import bluelava.designer.projects;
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
