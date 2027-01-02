// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.designer_physics_test;

import bluelava.designer.build_command : DesignerCommand;
import bluelava.designer.designer;
import bluelava.designer.pages;
import bluelava.designer.projects;
import bluelava.modules.physics.api : ColliderComponent, PhysicsMotion, PhysicsShape;
import bluelava.modules.ui.api;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, rmdirRecurse, tempDir, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath;
import std.process : environment;
import std.typecons : BlackHole;

private string scratchDirectory(string name)
{
    string root = environment.get("TEST_TMPDIR", tempDir());
    string directory = buildPath(root, "designer-physics-test-" ~ name);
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

private long jsonLong(JSONValue value)
{
    if (value.type == JSONType.integer)
    {
        return value.integer;
    }
    if (value.type == JSONType.uinteger)
    {
        return cast(long) value.uinteger;
    }
    return cast(long) value.floating;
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

unittest
{
    UiCollectionItem[] items = modelerAddKinds(["crate"]);
    string[] groups;
    string[] physics;
    foreach (item; items)
    {
        if (item.parentId == 0)
        {
            groups ~= item.text;
        }
        else if (item.parentId == modelerAddPhysicsGroup)
        {
            physics ~= item.text;
        }
    }
    assert(groups.canFind("Physics"));
    assert(physics == ["Static Body", "Dynamic Body", "Static Floor", "Falling Crate"]);
    assert(modelerAddDefaultName(modelerAddStaticFloor) == "Floor");
    assert(modelerAddDefaultName(modelerAddFallingCrate) == "Crate");

    ColliderComponent flat;
    flat.shape = PhysicsShape.box;
    flat.halfY = 0;
    assert(physicsColliderProblem(flat).canFind("half extents"));

    string root = scratchDirectory("modeler");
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
            "relationships": [{"name": "bluelava.scene.host", "targetLocalId": "world"}]}]}`);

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
        string[] rows;
        foreach (id; ui.itemsByControl.get(modelerHierarchyIdentifier, null))
        {
            rows ~= ui.items[id].text;
        }
        assert(false, "no hierarchy row " ~ text ~ " in " ~ rows.to!string);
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
        assert(!ui.modals[modelerAddDialogIdentifier], ui.texts.get(modelerAddErrorIdentifier, ""));
    }

    openDesigner();
    selectRow("Crate");
    pickAttachment(controller, ui, "Dynamic body");
    assert(hasComponent("crate", physicsBodyComponentType) && hasComponent("crate", physicsColliderComponentType));
    assert(jsonLong(component("crate", physicsBodyComponentType)["properties"]["motion"]) ==
        cast(long) PhysicsMotion.dynamicBody);
    assert(jsonLong(component("crate", physicsColliderComponentType)["properties"]["shape"]) ==
        cast(long) PhysicsShape.box);
    assert(component("crate", transformComponentType)["properties"]["authority"].str == "physics");
    assert(jsonLong(component("crate", physicsBodyComponentType)["properties"]["y"]) == 3);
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
    assert(jsonLong(component("floor", physicsBodyComponentType)["properties"]["motion"]) == 0);
    assert(component("floor", transformComponentType)["properties"]["authority"].str == "gameplay");
    assert(hasComponent("falling-crate", physicsBodyComponentType));
    assert(jsonLong(component("falling-crate", physicsBodyComponentType)["properties"]["motion"]) == 1);
    assert(component("falling-crate", transformComponentType)["properties"]["authority"].str == "physics");
    assert(jsonLong(component("falling-crate", transformComponentType)["properties"]["translationY"]) == 3);

    openDesigner();
    auto composition = readProjectComposition(project);
    assert(physicsProblems(composition).length == 0, physicsProblems(composition).to!string);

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
    assert(exists(prefabPath));
}

// When BLUE_LAVA_SETTLE_PROJECT names a starter project, author a floor and a falling crate in Designer.
unittest
{
    string project = environment.get("BLUE_LAVA_SETTLE_PROJECT", "");
    if (project.length == 0)
    {
        return;
    }
    string error;
    auto projects = new ProjectCatalog(buildPath(project, "settings.json"), project);
    assert(projects.open(project, error), error);
    auto ui = new FakeUi();
    auto controller = new DesignerController(ui, new FakeRunner(), "/bin/bluelavacli", projects);
    controller.startup(null);
    controller.onUiEvent(buttonEvent(moduleModelerIdentifier));
    void addKind(ulong kind, string name)
    {
        controller.onUiEvent(buttonEvent(modelerAddButtonIdentifier));
        UiEvent pick;
        pick.kind = UiEventKind.collectionSelectionChanged;
        pick.controlIdentifier = modelerAddKindsIdentifier;
        pick.itemId = 900_000 + kind;
        controller.onUiEvent(pick);
        ui.texts[modelerAddNameIdentifier] = name;
        controller.onUiEvent(dialogEvent(modelerAddDialogIdentifier));
        assert(!ui.modals[modelerAddDialogIdentifier], ui.texts.get(modelerAddErrorIdentifier, ""));
    }
    addKind(modelerAddStaticFloor, "Floor");
    addKind(modelerAddFallingCrate, "Crate");
    auto composition = readProjectComposition(project);
    assert(physicsProblems(composition).length == 0, physicsProblems(composition).to!string);
}
