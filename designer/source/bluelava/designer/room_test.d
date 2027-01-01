// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.room_test;

import bluelava.designer.room;
import bluelava.designer.projects : applyRoomStroke;
import bluelava.designer.edit_history : captureFiles, EditHistory;
import std.file : readText, write, remove, tempDir;
import std.path : buildPath;
import std.json : parseJSON;
import std.uuid : randomUUID;
import std.conv : to;

unittest
{
    auto path = buildPath(tempDir, randomUUID().to!string ~ ".json");
    write(path, `{"identifier":"rooms","entities":[{"localId":"world","name":"World"}]}`);
    scope(exit) remove(path);
    RoomStroke stroke;
    stroke.scene = "content://@scene:floor.glb";
    stroke.size = [1,0.1,1];
    string error, label;
    auto history = new EditHistory;
    auto initial = readText(path);
    foreach (level; 0 .. 2)
    {
        stroke.level = level * 3;
        stroke.snap = level == 0;
        stroke.points = null;
        stroke.sample([0,0,0]);
        stroke.sample([2,0,0]);
        auto prior = captureFiles([path]);
        assert(applyRoomStroke(path, "world", stroke, error), error);
        history.recordStroke("paint", prior);
    }
    auto original = readText(path);
    auto saved = parseJSON(original)["entities"].array;
    assert(saved.length == 7);
    assert(saved[4]["components"][1]["properties"]["y"].integer == 3);
    assert(saved[4]["components"][2]["properties"]["halfY"].floating == 0.05);
    auto before = captureFiles([path]);
    stroke.mode = RoomMode.replace;
    stroke.size = [2,0.1,1];
    assert(!applyRoomStroke(path, "world", stroke, error));
    assert(readText(path) == original);
    stroke.size = [1,0.1,1];
    stroke.turns = 1;
    stroke.scene = "content://@scene:corner.glb";
    assert(applyRoomStroke(path, "world", stroke, error), error);
    auto after = readText(path);
    auto changed = parseJSON(after)["entities"].array;
    assert(changed.length == 7 && changed[4]["localId"] == saved[4]["localId"]);
    assert(changed[4]["components"][0]["properties"]["scene"].str == stroke.scene);
    assert(changed[4]["components"][1]["properties"]["rotationY"] ==
        changed[4]["components"][3]["properties"]["rotationY"]);
    history.recordStroke("replace", before);
    assert(history.undo(label, error) && readText(path) == original);
    assert(history.redo(label, error) && readText(path) == after);
    before = captureFiles([path]);
    stroke.mode = RoomMode.erase;
    assert(applyRoomStroke(path, "world", stroke, error), error);
    history.recordStroke("erase", before);
    auto erased = readText(path);
    assert(parseJSON(erased)["entities"].array.length == 4);
    foreach (_; 0 .. 4)
        assert(history.undo(label, error), error);
    assert(readText(path) == initial);
    foreach (_; 0 .. 4)
        assert(history.redo(label, error), error);
    assert(readText(path) == erased);
}

unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;
    import bluelava.core.prefab_model : Prefab;
    import bluelava.designer.projects : enableManifestPhysics, readProjectComposition, CompositionNodeKind;
    import std.file : mkdirRecurse, rmdirRecurse;

    auto folder = buildPath(tempDir, randomUUID().to!string);
    auto game = buildPath(folder, "project", "game");
    foreach (name; ["prefab", "scene"])
        mkdirRecurse(buildPath(game, name));
    scope(exit) rmdirRecurse(folder);
    write(buildPath(folder, "project.json"), `{"projectIdentifier":"kit"}`);
    auto manifest = buildPath(game, "manifest.json");
    write(manifest, `{"identifier":"kit","title":"Kit","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],
        "startupDomains":[{"identifier":"world","stepMode":"fixed"}],
        "startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"rooms"}]}`);
    auto path = buildPath(game, "prefab", "rooms.json");
    write(path, `{"identifier":"rooms","entities":[{"localId":"world","name":"World",
        "components":[{"typeIdentifier":"bluelava.scene.instance","properties":{
        "scene":"content://@scene:world.x3d","rightAxis":1,"upAxis":5,"frontAxis":4,"unitMeters":0.01}}]}]}`);
    write(buildPath(game, "scene", "world.x3d"), "<X3D profile='Full' version='4.0'><Scene/></X3D>");
    auto mesh = buildPath(game, "scene", "block.x3d");
    write(mesh, "<X3D profile='Full' version='4.0'><Scene><Shape><Box size='0.01 0.01 0.01'/></Shape></Scene></X3D>");
    string error;
    assert(enableManifestPhysics(manifest, error), error);
    foreach (floor; 0 .. 2)
    {
        RoomStroke s;
        s.scene = "content://@scene:block.x3d";
        s.normal = 2;
        s.level = floor * 3;
        s.snap = floor == 0;
        double offset = floor * 0.25;
        foreach (y; 0 .. 3)
        {
            s.points = null;
            s.sample([offset, y, 0]);
            s.sample([offset + 2, y, 0]);
            assert(applyRoomStroke(path, "world", s, error), error);
        }
        foreach (z; 1 .. 3)
        {
            s.level = floor * 3 + z;
            s.points = null;
            Point[] corners = [[0,0,0], [2,0,0], [2,2,0], [0,2,0], [0,0,0]];
            foreach (corner; corners)
            {
                corner[0] += offset;
                s.sample(corner);
            }
            assert(applyRoomStroke(path, "world", s, error), error);
        }
    }
    auto saved = readText(path);
    auto cooker = new ContentCooker;
    foreach (revision; 0 .. 2)
    {
        if (revision)
            write(mesh, "<X3D profile='Full' version='4.0'><Scene><Shape><Appearance><Material/></Appearance><Box size='0.01 0.01 0.01'/></Shape></Scene></X3D>");
        auto reopened = readProjectComposition(folder);
        size_t pieces;
        foreach (node; reopened.nodes)
        {
            if (node.kind != CompositionNodeKind.entity || node.sceneHost != "world")
                continue;
            auto p = node.translation;
            double offset = p[2] >= 3 ? 0.25 : 0;
            assert(p[0] == offset || p[0] == 1 + offset || p[0] == 2 + offset);
            ++pieces;
        }
        assert(pieces == 50);
        auto report = cooker.cookProject(folder);
        assert(report.ok, report.diagnostics.to!string);
        auto db = WardrobeResourceProvider.open(report.packages[0].databasePath);
        assert(db !is null);
        scope(exit) db.destroy();
        Prefab prefab;
        assert(db.loadPrefab("rooms", prefab, error), error);
        assert(prefab.entities.length == 51);
        bool units, up;
        foreach (prop; prefab.entities[0].components[0].properties)
        {
            if (prop.identifier == "unitMeters") units = prop.value.floatingValue == 0.01;
            if (prop.identifier == "upAxis") up = prop.value.signedValue == 5;
        }
        assert(units && up);
        foreach (entity; prefab.entities[1..$])
        {
            assert(entity.relationships[0].targetLocalId == "world");
            assert(entity.components[0].properties[0].value.stringValue == "content://@scene:block.x3d");
            assert(entity.components[2].typeIdentifier == "bluelava.physics.collider");
        }
        assert(readText(path) == saved);
        version (RoomPlayerTest)
            verifyRoomPlayer(report.packages[0].databasePath);
    }
}

version (RoomPlayerTest)
private void verifyRoomPlayer(string database)
{
    import bluelava.player.options : PlayerOptions;
    import bluelava.player.headless_providers : registerHeadlessProviders;
    import bluelava.player.player : adoptGameDatabase, applyGame, createPlayerContext;
    import bluelava.wardrobe;
    import bluelava.core.domain : Domain;
    import bluelava.core.domain_types : DomainStatus;
    import bluelava.modules.physics.api;
    import std.math : abs;

    PlayerOptions options;
    options.headless = true;
    options.gamePath = database;
    string error;
    GameDatabase game;
    assert(openGameDatabase(database, null, game, error), error);
    auto context = createPlayerContext(options, game.manifest.title, &registerHeadlessProviders);
    scope(exit) context.destroy();
    assert(adoptGameDatabase(context, game, error), error);
    assert(applyGame(context, options, game, error), error);
    Domain domain;
    assert(context.domains().lookup("world", domain));
    assert(domain.start() == DomainStatus.success);
    auto physics = cast(PhysicsCapability) context.modules().capabilityProvider(physicsCapability);
    foreach (floor; 0 .. 2)
    {
        PhysicsHit hit;
        double z = 3 * floor + 1;
        double x = 1 + floor * 0.25;
        assert(physics.raycast(domain.id(), PhysicsVector(x,1,z), PhysicsVector(0,0,-2),
            PhysicsQuery.init, hit) == PhysicsStatus.success);
        assert(abs(hit.point.z - (z - 0.5)) < 1e-5);
        assert(physics.raycast(domain.id(), PhysicsVector(x,1,z), PhysicsVector(2,0,0),
            PhysicsQuery.init, hit) == PhysicsStatus.success);
        assert(abs(hit.point.x - (x + 0.5)) < 1e-5);
    }
}
