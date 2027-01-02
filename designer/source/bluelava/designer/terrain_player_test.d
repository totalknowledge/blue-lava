// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// A hillside and a generated building that Designer saves, opens again and cooks, compared with what the Player
/// draws and collides with.
module bluelava.designer.terrain_player_test;

import bluelava.cooking.cooker : ContentCooker;
import bluelava.core.context : EngineContext, ModuleActivationStatus, ModuleRegistrationStatus;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainConfig, DomainStatus, DomainStepMode;
import bluelava.core.prefab_model : PrefabInstantiationResult, PrefabStatus;
import bluelava.core.terrain;
import bluelava.designer.build;
import bluelava.designer.build_edit;
import bluelava.designer.projects : readProjectComposition;
import bluelava.designer.room : Point;
import bluelava.designer.terrain : SculptMode, SculptStroke;
import bluelava.modules.physics.api;
import bluelava.modules.physics.sulfur_provider : sulfurPhysicsModuleDescriptor;
import bluelava.modules.scene.api : sceneCapability, SceneInstanceHandle, SceneNode;
import bluelava.modules.scene.entity_api : SceneEntityAssociation;
import bluelava.modules.scene.sulfur_provider : SulfurSceneAccess, sulfurSceneModuleDescriptor;
import bluelava.modules.window.api : WindowRequest;
import bluelava.player.options : PlayerOptions;
import bluelava.player.player : runPlayer;
import bluelava.sulfur.native;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.algorithm : canFind;
import std.conv : to;
import std.file : mkdirRecurse, readText, rmdirRecurse, tempDir, write;
import std.math : abs, acos, PI;
import std.path : buildPath;
import std.uuid : randomUUID;

private enum high = 1000.0;

unittest
{
    foreach (up; [1, 2])
        hillside(up);
}

private void hillside(int up)
{
    string root = buildPath(tempDir(), "hillside-" ~ randomUUID().toString()), game = buildPath(root, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    mkdirRecurse(buildPath(game, "scene"));
    scope (exit) rmdirRecurse(root);
    write(buildPath(root, "project.json"), `{"projectIdentifier":"hillside"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"hillside","title":"Hillside","version":"1.0.0",` ~
        `"license":"MIT","supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],` ~
        `"startupDomains":[{"identifier":"world","name":"World","stepMode":"manual"}],` ~
        `"startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"world"}]}`);
    auto prefab = buildPath(game, "prefab", "world.json");
    write(prefab, `{"identifier":"world","entities":[{"localId":"world","name":"World","components":[` ~
        `{"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:world.x3d","rightAxis":1,` ~
        `"upAxis":` ~ (up == 1 ? "3" : "5") ~ `,"frontAxis":` ~ (up == 1 ? "5" : "4") ~ `,"unitMeters":1.0}},` ~
        `{"typeIdentifier":"bluelava.scene.view","properties":{"enabled":true}}]}]}`);
    write(buildPath(game, "scene", "world.x3d"), `<X3D profile="Immersive" version="4.0"><Scene><Group/></Scene></X3D>`);

    int across = up == 1 ? 2 : 1;
    Point place(double right, double front, double height)
    {
        Point point;
        point[0] = right;
        point[across] = front;
        point[up] = height;
        return point;
    }
    auto target = BuildTarget(prefab, "world", up);
    auto hills = BuildDefinition.create(BuildTool.terrain, "hills");
    hills.numbers["height"] = 9;
    hills.numbers["feature"] = 12;
    hills.numbers["slope"] = 35;
    auto added = addTerrain(readProjectComposition(root), target, hills,
        generatedTerrain(hills, place(-20, -12, 0), place(20, 12, 0), up), place(5, 3, 1.5));
    assert(added.localId == "terrain-hills-1");
    auto house = BuildDefinition.create(BuildTool.building, "house");
    cast(void) placeBuild(readProjectComposition(root), target, house, place(40, 0, 0), place(56, 12, 0), null);

    // Sculpt what was saved, as a stroke in the viewport does.
    string file = buildPath(game, "terrain", "hills-1.json");
    auto terrain = Terrain.parse(readText(file));
    auto stroke = new SculptStroke(terrain.field, SculptMode.raise, 4, 3);
    stroke.moveTo(place(-6, 2, 0));
    stroke.moveTo(place(4, -3, 0));
    assert(stroke.changed());
    terrain.field = stroke.field;
    cast(void) changeTerrain(readProjectComposition(root), "hills-1", terrain, "Sculpted.");

    auto reopened = readProjectComposition(root);
    auto rows = terrainRows(reopened);
    assert(rows.length == 1 && terrainName(reopened, rows[0]) == "hills-1");
    assert(reopened.nodes[rows[0]].translation == place(5, 3, 1.5));
    auto saved = Terrain.parse(readText(file));
    assert(saved.field == terrain.field && saved.walkableSlope == 35);

    auto report = (new ContentCooker).cookProject(root);
    assert(report.ok, report.diagnostics.to!string);
    PlayerOptions options;
    options.headless = true;
    options.frames = 2;
    options.gamePath = report.packages[0].databasePath;
    assert(runPlayer(options, &registerProviders) == 0);
    comparePlayer(options.gamePath, saved, place(5, 3, 1.5), up);

    // Ground that is drawn from other heights than it collides with is never cooked.
    write(buildPath(game, "scene", "terrain", "hills-1.x3d"), hillScene(terrain));
    report = (new ContentCooker).cookProject(root);
    assert(!report.ok && report.diagnostics.to!string.canFind("Apply settings"), report.diagnostics.to!string);
    cast(void) updateTerrains(readProjectComposition(root), hills, ["hills-1"], true);
    // The largest terrain that the tools allow is one that Sulfur loads.
    if (up == 1)
        cast(void) addTerrain(readProjectComposition(root), target, hills, generatedTerrain(hills, place(100, 0, 0),
            place(100 + maxTerrainSide - 1, maxTerrainSide - 1, 0), up), place(300, 200, 0));
    report = (new ContentCooker).cookProject(root);
    assert(report.ok, report.diagnostics.to!string);
}

private string hillScene(Terrain terrain)
{
    terrain.field = terrain.field.dup;
    terrain.field.heights[7] += 1;
    return terrain.scene();
}

private void comparePlayer(string database, const Terrain terrain, Point center, int up)
{
    auto provider = WardrobeResourceProvider.open(database);
    assert(provider !is null);
    scope (exit) provider.destroy();
    auto engine = EngineContext.create();
    scope (exit) engine.destroy();
    assert(engine.resources().add("hillside", provider));
    engine.resources().setPackagePrecedence(["hillside"]);
    assert(engine.modules().registerDescriptor(sulfurSceneModuleDescriptor(engine)) == ModuleRegistrationStatus.success);
    assert(engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine)) == ModuleRegistrationStatus.success);
    assert(engine.initialize() == SULFUR_STATUS_SUCCESS);
    assert(engine.modules().activateCapabilities([sceneCapability, physicsCapability]) == ModuleActivationStatus.success);
    engine.prefabs().setProvider(provider);
    DomainConfig config;
    config.identifier = config.name = config.description = "world";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    PrefabInstantiationResult result;
    assert(engine.prefabs().instantiate(domain, "world", result) == PrefabStatus.success);
    assert(domain.start() == DomainStatus.success);
    foreach (_; 0 .. 3)
    {
        assert(engine.requestRender() == SULFUR_STATUS_SUCCESS);
        assert(engine.tick() == SULFUR_STATUS_SUCCESS);
    }
    auto association = cast(SceneEntityAssociation) engine.modules().capabilityProvider(sceneCapability);
    SceneInstanceHandle instance;
    SceneNode node;
    auto hill = result.byLocalId["terrain-hills-1"];
    assert(association.entityNode(hill, instance, node), association.associationFailure(hill).to!string);
    auto native = (cast(SulfurSceneAccess) association).nativeInstance(instance);
    auto physics = cast(PhysicsCapability) engine.modules().capabilityProvider(physicsCapability);

    bool collides(Point from, Point along, out PhysicsHit hit)
    {
        return physics.raycast(domain.id(), PhysicsVector(from[0], from[1], from[2]),
            PhysicsVector(along[0], along[1], along[2]), PhysicsQuery.init, hit) == PhysicsStatus.success;
    }
    const field = terrain.field;
    size_t walkable, steep;
    foreach (row; 0 .. 31)
        foreach (column; 0 .. 47)
        {
            // Spots between the samples, where triangles that were divided the other way would differ.
            Point local = [0, 0, 0], from = center, down = [0, 0, 0];
            local[field.columnAxis] = (column + 0.37) / 47 * field.width - field.width / 2;
            local[field.rowAxis] = (row + 0.61) / 31 * field.depth - field.depth / 2;
            double height;
            assert(field.heightAt(local, height));
            from[] += local[];
            from[up] = high;
            down[up] = -2 * high;
            PhysicsHit solid;
            assert(collides(from, down, solid) && solid.entity == hill);
            double[3] point = [solid.point.x, solid.point.y, solid.point.z];
            double[3] normal = [solid.normal.x, solid.normal.y, solid.normal.z];
            assert(abs(point[up] - (center[up] + height)) < 2e-3, text("collision ", point[up], " ", center[up] + height));

            sulfur_rayd ray;
            ray.origin = sulfur_vec3d(from[0], from[1], from[2]);
            ray.direction = sulfur_vec3d(0, up == 1 ? -1 : 0, up == 2 ? -1 : 0);
            sulfur_scene_ray_hit drawn;
            assert(sulfur_scene_instance_ray_cast(native, ray, 2 * high, false, &drawn) == SULFUR_STATUS_SUCCESS);
            assert(abs((high - drawn.distance) - (center[up] + height)) < 2e-3,
                text("surface ", high - drawn.distance, " ", center[up] + height));

            // The Player's ground is as steep as Designer says, so the same places are walkable.
            double slope = acos(normal[up] > 1 ? 1 : normal[up]) * 180 / PI;
            assert(abs(slope - field.slopeAt(local)) < 0.2, text("slope ", slope, " ", field.slopeAt(local)));
            if (abs(field.slopeAt(local) - terrain.walkableSlope) < 0.2)
                continue;
            assert((slope <= terrain.walkableSlope) == terrain.walkable(local));
            ++(slope <= terrain.walkableSlope ? walkable : steep);
        }
    assert(walkable > 100 && steep > 20, text(walkable, " ", steep));

    // The generated house has a floor to stand on and walls that stop.
    Point above = [50, 0, 0], drop = [0, 0, 0], side = [39, 0, 0], ahead = [2, 0, 0];
    int across = 3 - up;
    above[across] = 9;
    above[up] = 2.5;
    drop[up] = -5;
    side[across] = 0.4;
    side[up] = 2.9;
    PhysicsHit hit;
    assert(collides(above, drop, hit) && abs((up == 1 ? hit.point.y : hit.point.z)) < 1e-3, hit.to!string);
    assert(collides(side, ahead, hit) && abs(hit.point.x - 39.9) < 1e-3, hit.to!string);
}

private string text(T...)(T values)
{
    import std.conv : text;
    return text(values);
}

private ModuleRegistrationStatus registerProviders(EngineContext engine, const PlayerOptions options,
    WindowRequest window)
{
    auto status = engine.modules().registerDescriptor(sulfurSceneModuleDescriptor(engine));
    return status != ModuleRegistrationStatus.success ? status :
        engine.modules().registerDescriptor(sulfurPhysicsModuleDescriptor(engine));
}
