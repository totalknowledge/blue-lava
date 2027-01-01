// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.room_brush_test;

import bluelava.designer.room_brush;
import bluelava.player.options : PlayerOptions;
import bluelava.player.player : runPlayer;
import bluelava.modules.window.api : WindowRequest;
import bluelava.core.context : EngineContext, ModuleRegistrationStatus;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
import bluelava.modules.physics.sulfur_provider : sulfurPhysicsModuleDescriptor;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import bluelava.designer.projects : writeRoomStroke, readProjectComposition;
import bluelava.designer.edit_history;
import std.file : readText, write, tempDir, remove;
import std.path : buildPath;
import std.process : thisProcessID;
import std.conv : to;
import std.json : parseJSON;
import std.math : abs;

unittest
{
    auto diff = FileState.delta("room","a\nb\nc\nd\n","A\nb\nc\nD\n");
    assert(diff.changes.length == 2);
    RoomBrush b;
    b.direction = -1;
    b.normal = 2;
    b.level = 2;
    b.hit([0,0,5],[0,0,-1]);
    assert(b.hovering && b.cursor[2] == -2);
    b = RoomBrush.init;
    b.resource = "@scene:kit/wall.glb";
    b.size = [1, 2, 0.25];
    b.turns = 1;
    assert(b.extent == [0.25,2,1]);
    b.hit([0.1,8,0.2],[0,0,1]);
    assert(!b.hovering);
    auto file = buildPath(tempDir(),"room-brush-" ~ thisProcessID.to!string ~ ".json");
    write(file,`{"identifier":"rooms","entities":[{"localId":"world","components":[{"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:world.x3d","rightAxis":1,"upAxis":3,"frontAxis":5,"unitMeters":1.0}}]}]}`);
    scope(exit) remove(file);
    string error, label;
    foreach (level; [0,2])
    {
        b.level = level;
        b.stroke = null;
        b.hit([0.1,8,0.2],[0,-1,0]);
        b.sample();
        b.hit([0.1,8,3.2],[0,-1,0]);
        b.sample();
        assert(b.stroke.length == 4);
        assert(writeRoomStroke(file,"world",b,error),error);
        assert(writeRoomStroke(file,"world",b,error),error);
    }
    // Close the other three sides of each level. The upper room uses free spacing.
    foreach (level; [0,2])
    {
        b.snap = level == 0;
        b.level = level;
        foreach (side; 0..3)
        {
            b.turns = side == 0 ? 1 : 0;
            b.stroke = null;
            foreach (end; [0.0,3.0])
            {
                double x = side == 0 ? 3 : end;
                double z = side == 0 ? end : side == 1 ? 0 : 3;
                b.hit([x,8,z],[0,-1,0]);
                b.sample();
            }
            assert(writeRoomStroke(file,"world",b,error),error);
        }
    }
    b.turns = 1;
    auto saved = readText(file);
    auto entities = parseJSON(saved)["entities"].array;
    assert(entities.length == 25);
    auto components = entities[8]["components"].array;
    assert(components[0]["properties"]["scene"].str == "content://@scene:kit/wall.glb");
    assert(components[1]["properties"]["y"].integer == 2);
    assert(components[2]["properties"]["halfZ"].floating == 0.125);
    assert(components[3]["properties"]["translationZ"].integer == 3);
    assert(abs(components[3]["properties"]["rotationY"].floating - b.rotation[1]) < 1e-6);
    b.snap = false;
    b.action = RoomAction.replace;
    b.turns = 0;
    b.stroke = [cast(RoomPoint)[0,2,3]];
    assert(writeRoomStroke(file,"world",b,error),error);
    auto replaced = parseJSON(readText(file))["entities"].array[8]["components"].array;
    assert(replaced[1]["properties"]["rotationY"].integer == 0);
    assert(replaced[3]["properties"]["rotationW"].integer == 1);
    b.turns = 1;
    b.resource = "@scene:kit/door.glb";
    b.stroke = [cast(RoomPoint)[0.04,2,3]];
    assert(writeRoomStroke(file,"world",b,error),error);
    auto door = parseJSON(readText(file))["entities"].array[8];
    assert(door["localId"].str == entities[8]["localId"].str);
    assert(door["components"][0]["properties"]["scene"].str == "content://@scene:kit/door.glb");
    verifyCookedRoom(readText(file));
    auto history = new EditHistory;
    auto before = captureFiles([file]);
    b.action = RoomAction.erase;
    assert(writeRoomStroke(file,"world",b,error),error);
    assert(parseJSON(readText(file))["entities"].array.length == 24);
    assert(history.record("Erase",before,true));
    assert(history.undo(label,error),error);
    assert(readText(file) == before[0].text);
    assert(history.redo(label,error),error);
    assert(parseJSON(readText(file))["entities"].array.length == 24);
}

private void verifyCookedRoom(string source)
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.core.prefab_model : Prefab;
    import std.algorithm : canFind;
    import std.file : mkdirRecurse, rmdirRecurse;
    import std.uuid : randomUUID;
    import std.array : replace;
    string root = buildPath(tempDir(), "room-kit-" ~ randomUUID().toString());
    auto game = buildPath(root,"project","game");
    mkdirRecurse(buildPath(game,"prefab"));
    scope(exit) rmdirRecurse(root);
    mkdirRecurse(buildPath(game,"scene","kit"));
    auto metadata = buildPath(game,".bluelava","room-kit","kit");
    mkdirRecurse(metadata);
    write(buildPath(metadata,"wall.x3d.json"),`{"size":[1,2,0.25]}`);
    auto wall = RoomKitItem.read(game,"kit/wall.x3d");
    assert(wall.size == [1,2,0.25]);
    assert(wall.thumbnail() != RoomKitItem.init.thumbnail());
    write(buildPath(root,"project.json"),`{"projectIdentifier":"rooms"}`);
    write(buildPath(game,"manifest.json"),`{"identifier":"rooms","title":"Rooms","version":"1.0.0",` ~
        `"license":"MIT","engineCompatibility":{"minimum":"0.1.0"},"supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene","bluelava.physics"],` ~
        `"startupDomains":[{"identifier":"rooms","name":"Rooms","stepMode":"manual"}],` ~
        `"startupInstances":[{"domainIdentifier":"rooms","prefabIdentifier":"rooms"}]}`);
    write(buildPath(game,"prefab","rooms.json"),source.replace(".glb",".x3d"));
    write(buildPath(game,"scene","world.x3d"),`<X3D profile="Full" version="4.0"><Scene><Group/></Scene></X3D>`);
    auto cooker = new ContentCooker;
    foreach (color; ["1 0 0","0 0 1"])
    {
        foreach (mesh; ["wall","door"])
            write(buildPath(game,"scene","kit",mesh ~ ".x3d"),
                `<X3D profile="Interchange" version="3.3"><Scene><Shape><Appearance><Material diffuseColor="` ~
                color ~ `"/></Appearance><Box size="1 2 0.25"/></Shape></Scene></X3D>`);
        auto reopened = readProjectComposition(root);
        assert(reopened.nodes.canFind!(n => n.localId == "room-kit-8" &&
            n.hasTransform && n.translation == [0,2,3]),reopened.problems.to!string);
        auto report = cooker.cookProject(root);
        assert(report.ok,report.diagnostics.to!string);
        PlayerOptions options;
        options.headless = true;
        options.frames = 2;
        options.gamePath = report.packages[0].databasePath;
        assert(runPlayer(options,&registerRoomProviders) == 0);
        auto provider = WardrobeResourceProvider.open(report.packages[0].databasePath);
        assert(provider !is null);
        scope(exit) provider.destroy();
        Prefab loaded;
        string error;
        assert(provider.loadPrefab("rooms",loaded,error),error);
        assert(loaded.entities.length == 25);
        auto host = loaded.entities[0].components[0];
        assert(host.properties.canFind!(p => p.identifier == "unitMeters" && p.value.floatingValue == 1));
        assert(host.properties.canFind!(p => p.identifier == "upAxis" && p.value.signedValue == 3));
        checkPhysics(provider);
        auto piece = loaded.entities[8];
        assert(piece.tags.canFind("room-kit") && piece.tags.canFind("plane-normal-y"));
        assert(piece.components[0].properties.canFind!(p => p.value.stringValue == "content://@scene:kit/door.x3d"));
        assert(piece.components[1].properties.canFind!(p => p.identifier == "y" && p.value.signedValue == 2));
        assert(piece.components[2].properties.canFind!(p => p.identifier == "halfZ" && p.value.floatingValue == 0.125));
    }
}

private void checkPhysics(WardrobeResourceProvider provider)
{
    import bluelava.core.context;
    import bluelava.core.domain;
    import bluelava.core.prefab;
    import bluelava.core.prefab_model;
    import bluelava.modules.physics.api;
    import bluelava.modules.physics.sulfur_provider;
    import bluelava.modules.scene.api : sceneCapability;
    import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;

    auto engine = EngineContext.create();
    scope(exit) engine.destroy();
    assert(engine.resources().add("rooms",provider));
    engine.resources().setPackagePrecedence(["rooms"]);
    assert(engine.resources().nativeLocation("content://@scene:world.x3d").length);
    assert(engine.modules().registerDescriptor(sulfurSceneModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS;
    assert(engine.initialize() == SULFUR_STATUS_SUCCESS);
    assert(engine.modules().activateCapabilities([sceneCapability,physicsCapability]) ==
        ModuleActivationStatus.success);
    engine.prefabs().setProvider(provider);
    DomainConfig config;
    config.identifier = "rooms";
    config.name = "Rooms";
    config.description = "Stacked rooms";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(engine.domains().create(config,domain) == DomainStatus.success);
    PrefabInstantiationResult result;
    auto status = engine.prefabs().instantiate(domain,"rooms",result);
    assert(status == PrefabStatus.success,status.to!string);
    assert(domain.start() == DomainStatus.success);
    import bluelava.modules.scene.entity_api : SceneEntityAssociation;
    import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode;
    auto association = cast(SceneEntityAssociation)engine.modules().capabilityProvider(sceneCapability);
    import bluelava.modules.scene.sulfur_provider : SulfurSceneAccess;
    import bluelava.sulfur.native : sulfur_mat4d, sulfur_vec3d, sulfur_scene_instance_get_world_f64,
        sulfur_transform_point_f64;
    assert(engine.requestRender() == SULFUR_STATUS_SUCCESS);
    assert(engine.tick() == SULFUR_STATUS_SUCCESS);
    auto access = cast(SulfurSceneAccess)association;
    foreach (i,entity; result.entities[1..$])
    {
        SceneInstanceHandle instance;
        SceneNode node;
        assert(association.entityNode(entity,instance,node),association.associationFailure(entity).to!string);
        sulfur_mat4d world, geometry;
        assert(sulfur_scene_instance_get_world_f64(access.nativeInstance(instance),node.value,
            &world,&geometry) == SULFUR_STATUS_SUCCESS);
        sulfur_vec3d center;
        assert(sulfur_transform_point_f64(world,sulfur_vec3d(0,0,0),&center) == SULFUR_STATUS_SUCCESS);
        // Both runs of four rotated walls meet at their half-unit endpoints.
        if (i < 8)
        {
            assert(abs(center.x) < 1e-6 && abs(center.y - (i/4)*2) < 1e-6 && abs(center.z - i%4) < 1e-6);
            sulfur_vec3d edge;
            assert(sulfur_transform_point_f64(world,sulfur_vec3d(0.5,0,0),&edge) == SULFUR_STATUS_SUCCESS);
            assert(abs(edge.z - (center.z-0.5)) < 1e-6);
        }
        else
        {
            auto side = (i-8)%8;
            double x = side < 4 ? 3 : 1+side%2;
            double z = side < 4 ? side : side < 6 ? 0 : 3;
            assert(abs(center.x-x) < 1e-6 && abs(center.z-z) < 1e-6);
            assert(abs(center.y-(i < 16 ? 0 : 2)) < 1e-6);
        }
    }
    auto physics = cast(PhysicsCapability)engine.modules().capabilityProvider(physicsCapability);
    foreach (level; [0,2])
    {
        PhysicsHit hit;
        assert(physics.raycast(domain.id(),PhysicsVector(-1,level,1),PhysicsVector(2,0,0),
            PhysicsQuery.init,hit) == PhysicsStatus.success);
        assert(abs(hit.point.x + 0.125) < 1e-4);
    }
}

private ModuleRegistrationStatus registerRoomProviders(EngineContext engine, const PlayerOptions options,
    WindowRequest window)
{
    auto status = engine.modules().registerDescriptor(sulfurSceneModuleDescriptor(engine));
    if (status != ModuleRegistrationStatus.success) return status;
    return engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine));
}
