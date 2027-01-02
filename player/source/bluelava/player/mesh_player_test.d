// SPDX-License-Identifier: MIT
module bluelava.player.mesh_player_test;

unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.core.domain : Domain;
    import bluelava.core.domain_types : DomainStatus;
    import bluelava.modules.scene.api;
    import bluelava.modules.scene.mesh_fixture : detailsGltf;
    import bluelava.modules.scene.sulfur_provider : SulfurSceneAccess;
    import bluelava.player.headless_providers : registerHeadlessProviders;
    import bluelava.player.options : PlayerOptions;
    import bluelava.player.player : adoptGameDatabase, applyGame, createPlayerContext;
    import bluelava.sulfur.native;
    import bluelava.wardrobe;
    import std.conv : to;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
    import std.path : buildPath;
    import std.string : replace, toStringz;
    import std.uuid : randomUUID;

    auto folder = buildPath(tempDir, randomUUID().to!string);
    auto game = buildPath(folder, "project", "game");
    foreach (name; ["prefab", "scene"])
        mkdirRecurse(buildPath(game, name));
    scope (exit) rmdirRecurse(folder);
    write(buildPath(folder, "project.json"), `{"projectIdentifier":"mesh"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"mesh","title":"Mesh","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],
        "startupDomains":[{"identifier":"world","stepMode":"fixed"}],
        "startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"actor"}]}`);
    write(buildPath(game, "scene", "world.x3d"), "<X3D profile='Full' version='4.0'><Scene/></X3D>");
    write(buildPath(game, "prefab", "actor.json"), `{"identifier":"actor","entities":[
        {"localId":"world","components":[{"typeIdentifier":"bluelava.scene.instance",
            "properties":{"scene":"content://@scene:world.x3d"}}]},
        {"localId":"actor","relationships":[{"name":"bluelava.scene.host","targetLocalId":"world"}],
        "components":[{"typeIdentifier":"bluelava.scene.mount","properties":{
            "scene":"content://@scene:actor.gltf","defaultAnimation":"Slide","loopAnimation":true,
            "skinNode":"Near","skeletonRoot":"Hip","morphWeights":"Smile=0.25,Blink=0.75",
            "lodMeshes":"Near,Far","lodThresholds":"10"}}]}]}`);
    auto cooker = new ContentCooker;
    foreach (revision; 0 .. 2)
    {
        // Reimport with the channels reordered. Weights follow names, not array positions.
        auto data = revision ? detailsGltf.replace("Smile", "Temp").replace("Blink", "Smile")
            .replace("Temp", "Blink") : detailsGltf;
        write(buildPath(game, "scene", "actor.gltf"), data);
        auto report = cooker.cookProject(folder);
        assert(report.ok, report.diagnostics.to!string);
        PlayerOptions options;
        options.headless = true;
        options.gamePath = report.packages[0].databasePath;
        string error;
        GameDatabase database;
        assert(openGameDatabase(options.gamePath, null, database, error), error);
        auto context = createPlayerContext(options, database.manifest.title, &registerHeadlessProviders);
        scope (exit) context.destroy();
        assert(adoptGameDatabase(context, database, error), error);
        assert(applyGame(context, options, database, error), error);
        Domain domain;
        assert(context.domains().lookup("world", domain));
        assert(domain.start() == DomainStatus.success);

        assert(context.initialize() == SULFUR_STATUS_SUCCESS);
        assert(context.requestRender() == SULFUR_STATUS_SUCCESS);
        auto status = context.tick();
        assert(status == SULFUR_STATUS_SUCCESS, status.to!string);
        auto scene = cast(SceneCapability) context.modules().capabilityProvider(sceneCapability);
        auto access = cast(SulfurSceneAccess) scene;
        auto handle = scene.instances("world")[0];
        auto native = access.nativeInstance(handle);
        foreach (i, name; ["Near", "Far"])
        {
            uint node;
            assert(sulfur_scene_instance_find_occurrence(native, uint.max, name.toStringz, &node)
                == SULFUR_STATUS_SUCCESS);
            sulfur_scene_camera_pose pose;
            pose.origin = sulfur_vec3d(0, 0, i ? 12 : 8);
            access.prepareDetails(handle, pose);
            bool visible;
            assert(sulfur_scene_instance_get_visible(native, node, &visible) == SULFUR_STATUS_SUCCESS && visible);
            uint other;
            assert(sulfur_scene_instance_find_occurrence(native, uint.max, (i ? "Near" : "Far").toStringz,
                &other) == SULFUR_STATUS_SUCCESS);
            assert(sulfur_scene_instance_get_visible(native, other, &visible) == SULFUR_STATUS_SUCCESS && !visible);
            foreach (uint channel; 0 .. 2)
            {
                float weight;
                assert(sulfur_scene_instance_get_morph(native, node, channel, &weight) == SULFUR_STATUS_SUCCESS);
                assert(weight == (channel == revision ? 0.25f : 0.75f), weight.to!string);
            }
        }
    }
}
