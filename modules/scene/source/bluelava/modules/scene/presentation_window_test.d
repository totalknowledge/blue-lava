// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.presentation_window_test;

import std.base64 : Base64;
import std.conv : to;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity_model : Entity, EntityConfig, EntityReference, EntityStatus;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.persistence_participant;
import bluelava.core.resource;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api;
import bluelava.modules.scene.presentation_api;
import bluelava.modules.scene.presentation_sulfur_provider;
import bluelava.modules.scene.sulfur_provider;
import bluelava.modules.window.api : WindowRequest;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleDescriptor;
import bluelava.sulfur.native;

/// Serves the test's scene documents from memory under `memory://`.
private final class MemoryResourceProvider : ResourceProvider
{
    private immutable(ubyte)[][string] documents;

    void add(string path, const(void)[] bytes) { documents[path] = cast(immutable(ubyte)[]) bytes.idup; }
    bool exists(ResourceId identifier) { return (identifier.value in documents) !is null; }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata result;
        result.identifier = identifier;
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        if (auto found = identifier.value in documents)
            result.bytes = *found;
        return result;
    }

    void release(ResourceId identifier) {}
    void destroy() {}
}

private string document(string animation)
{
    return `<?xml version="1.0" encoding="UTF-8"?><X3D profile="Immersive" version="4.0"><Scene>` ~
        `<Viewpoint position="0 0 5"/><Viewpoint position="3 0 5"/><PointLight location="0 0 4"/>` ~
        `<Transform DEF="Box"><Shape><Appearance><Material diffuseColor="1 0 0"/></Appearance>` ~
        `<Box size="2 2 2"/></Shape></Transform>` ~ animation ~ `</Scene></X3D>`;
}

private enum spin = `<TimeSensor DEF="Clock" cycleInterval="2" loop="true"/>` ~
    `<PositionInterpolator DEF="Path" key="0 0.5 1" keyValue="0 0 0 1 0 0 0 0 0"/>` ~
    `<ROUTE fromNode="Clock" fromField="fraction_changed" toNode="Path" toField="set_fraction"/>` ~
    `<ROUTE fromNode="Path" fromField="value_changed" toNode="Box" toField="set_translation"/>`;

private enum uint quietTicks = 10;

private struct Fixture
{
    EngineContext context;
    GraphicsCapability graphics;
    SulfurGraphicsAccess access;
    ScenePresentationCapability presentation;
    SceneEntityAssociation association;
    SulfurSceneAccess scenes;
    Domain domain;

    /// How often the pane was drawn. Sulfur counts a visible pane's reused frames as rendered too.
    ulong draws(GraphicsHandle pane)
    {
        sulfur_pane_render_stats stats;
        assert(sulfur_pane_get_render_stats(access.nativePane(pane), &stats) == SULFUR_STATUS_SUCCESS);
        return stats.render_count - stats.reuse_count;
    }

    /// Runs `ticks` frames and returns how many of them drew the pane again.
    ulong drawnIn(GraphicsHandle pane, uint ticks)
    {
        ulong before = draws(pane);
        foreach (_; 0 .. ticks)
            assert(context.tick() == SULFUR_STATUS_SUCCESS);
        return draws(pane) - before;
    }

    /// Runs frames until the pane's last frame is reused for `quietTicks` in a row.
    void settle(GraphicsHandle pane)
    {
        foreach (_; 0 .. 20)
            if (drawnIn(pane, quietTicks) == 0)
                return;
        assert(false, "the pane of an unchanged scene keeps being drawn");
    }

    /// The change made just before this call draws the pane again, and then it is still.
    void expectRedraw(GraphicsHandle pane, string change)
    {
        assert(drawnIn(pane, 3) != 0, change ~ " does not draw the pane again");
        settle(pane);
    }

    EntityReference entity(ulong identifier, string scene)
    {
        EntityConfig config;
        config.identifier = identifier;
        config.name = scene;
        Entity created;
        assert(domain.entities().create(config, created) == EntityStatus.success);
        assert(domain.components().attach(created.reference(), SceneInstanceComponent(scene)) ==
            ComponentStatus.success);
        return created.reference();
    }
}

private Fixture windowed()
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    Fixture result;
    EngineContext context = result.context = EngineContext.create(config);
    assert(context !is null);
    auto modules = context.modules();
    modules.setExecutionEnvironment(ModuleExecutionEnvironment.client);
    auto memory = new MemoryResourceProvider;
    memory.add("still.x3d", document(null));
    memory.add("moving.x3d", document(spin));
    memory.add("panorama.png", Base64.decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP06jn+n4GBgQEAD9sCnsz0HKMAAAAASUVORK5CYII="));
    assert(context.resources().add("memory", memory));
    WindowRequest request;
    request.title = "Blue Lava scene pane test";
    request.width = 320;
    request.height = 200;
    foreach (descriptor; [sulfurWindowModuleDescriptor(context, request), sulfurGraphicsModuleDescriptor(context),
        sulfurSceneModuleDescriptor(context), sulfurScenePresentationModuleDescriptor(context)])
        assert(modules.registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(modules.activateCapabilities([scenePresentationCapability]) == ModuleActivationStatus.success);
    result.graphics = cast(GraphicsCapability) modules.capabilityProvider(graphicsCapability);
    result.access = cast(SulfurGraphicsAccess) result.graphics;
    result.presentation = cast(ScenePresentationCapability) modules.capabilityProvider(scenePresentationCapability);
    auto scene = modules.capabilityProvider(sceneCapability);
    result.association = cast(SceneEntityAssociation) scene;
    result.scenes = cast(SulfurSceneAccess) scene;
    assert(result.graphics.windowed());

    DomainConfig domain;
    domain.identifier = domain.name = "bluelava.test.panes";
    domain.description = "Scene pane test domain";
    domain.stepMode = DomainStepMode.variable;
    assert(context.domains().create(domain, result.domain) == DomainStatus.success);
    assert(result.domain.start() == DomainStatus.success);
    return result;
}

// The pane of a scene that does not change is drawn once and then reused. Every change to the scene,
// its lighting, its surroundings, its camera or the pane's size draws it again.
unittest
{
    Fixture fixture = windowed();
    scope (exit) fixture.context.destroy();
    auto components = fixture.domain.components();
    EntityReference world = fixture.entity(1, "memory://still.x3d");
    assert(fixture.context.tick() == SULFUR_STATUS_SUCCESS);
    SceneInstanceHandle instance = fixture.association.entityInstance(world);

    PaneDescription description;
    description.bounds = PaneBounds(0, 0, 160, 120);
    description.redrawEveryFrame = false;
    ScenePresentationHandle shown;
    GraphicsHandle pane;
    ScenePresentationFailure failure;
    assert(fixture.presentation.presentInPane(instance, description, ScenePresentationDescription.init, shown,
        pane, failure) == ScenePresentationStatus.success, failure.describe());
    fixture.expectRedraw(pane, "creating the pane");

    SceneTransformComponent transform;
    transform.authority = gameplayAuthority;
    assert(components.attach(world, transform) == ComponentStatus.success);
    fixture.settle(pane);
    components.get!SceneTransformComponent(world).translationX = 0.5;
    fixture.expectRedraw(pane, "moving an entity");

    SceneFailure sceneFailure;
    assert(fixture.association.setLightColor(world, 0, 1, 0, sceneFailure) == SceneStatus.success,
        sceneFailure.describe());
    fixture.expectRedraw(pane, "changing a light");

    SceneEnvironmentComponent panorama;
    panorama.texture = "memory://panorama.png";
    assert(components.attach(world, panorama) == ComponentStatus.success);
    fixture.expectRedraw(pane, "adding an environment");
    components.get!SceneEnvironmentComponent(world).intensity = 0.5f;
    fixture.expectRedraw(pane, "changing the environment");
    assert(components.remove!SceneEnvironmentComponent(world) == ComponentStatus.success);
    fixture.expectRedraw(pane, "removing the environment");

    SceneParticlesComponent particles;
    particles.rate = 60;
    assert(components.attach(world, particles) == ComponentStatus.success);
    assert(fixture.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(fixture.drawnIn(pane, quietTicks) == quietTicks, "live particles do not draw every frame");
    assert(fixture.association.destroyParticles(world, sceneFailure) == SceneStatus.success);
    fixture.settle(pane);

    auto native = fixture.scenes.nativeInstance(instance);
    uint[] cameras;
    const(sulfur_scene_asset)* asset = sulfur_scene_instance_get_asset(native);
    foreach (uint occurrence; 0 .. asset.node_count)
    {
        uint camera = uint.max;
        if (sulfur_scene_instance_get_associations(native, occurrence, null, &camera, null) ==
            SULFUR_STATUS_SUCCESS && camera != uint.max)
            cameras ~= occurrence;
    }
    assert(cameras.length == 2);
    sulfur_scene_camera_pose pose;
    assert(sulfur_scene_instance_camera_pose(native, cameras[0], 1, &pose) == SULFUR_STATUS_SUCCESS);
    pose.origin.x += 1;
    assert(sulfur_scene_instance_set_camera_pose(native, cameras[0], 1, &pose) == SULFUR_STATUS_SUCCESS);
    fixture.expectRedraw(pane, "moving the camera");
    assert(fixture.presentation.selectCamera(shown, SceneNode(cameras[1]), failure) ==
        ScenePresentationStatus.success);
    fixture.expectRedraw(pane, "selecting another camera");

    assert(fixture.graphics.setPaneBounds(pane, PaneBounds(0, 0, 200, 150)));
    fixture.expectRedraw(pane, "resizing the pane");

    // A restored save never changes how an existing pane is drawn, whichever pane had its handle.
    auto participant = cast(PersistenceParticipant) fixture.graphics;
    PersistenceEntry entry = PersistenceEntry(participant.participantIdentifier(),
        "graphics_surface:" ~ pane.value.to!string, participant.persistenceSchemaVersion(), false, propMap([
            PropertyMapEntry("handle", propUint(pane.value)),
            PropertyMapEntry("redrawEveryFrame", propBool(true)),
        ]));
    string error;
    PersistenceRestoreContext restore;
    assert(participant.restoreState(restore, [entry], error) == PersistenceStatus.success);
    fixture.settle(pane);

    // The owner of a mesh's buffers can write them at any time, so such a pane is drawn every frame.
    auto source = sulfur_scene_instance_mesh_resource(native, 0, null);
    assert(source !is null);
    auto mesh = &source.geometry;
    SceneMeshBuffers buffers;
    buffers.vertexCount = mesh.vertex_count;
    buffers.indexCount = mesh.index_count;
    buffers.hasNormals = mesh.normals !is null;
    buffers.hasTextureCoordinates = mesh.texcoords !is null;
    buffers.boundsMinimum = [-1, -1, -1];
    buffers.boundsMaximum = [1, 1, 1];
    auto vertices = new ubyte[mesh.vertex_count * (buffers.hasNormals ? 12 : 9) * float.sizeof];
    auto indices = cast(const(ubyte)[]) mesh.indices[0 .. mesh.index_count];
    buffers.vertices = fixture.graphics.createBuffer(vertices.length, GraphicsBufferUsage.vertex);
    buffers.indices = fixture.graphics.createBuffer(indices.length, GraphicsBufferUsage.index);
    assert(fixture.graphics.writeBuffer(buffers.vertices, 0, vertices));
    assert(fixture.graphics.writeBuffer(buffers.indices, 0, indices));
    assert(fixture.presentation.replaceMeshBuffers(shown, 0, buffers, failure) == ScenePresentationStatus.success,
        failure.describe());
    assert(fixture.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(fixture.drawnIn(pane, quietTicks) == quietTicks, "live mesh buffers do not draw every frame");
    assert(fixture.presentation.destroyPresentation(shown));
    assert(fixture.graphics.destroyBuffer(buffers.vertices));
    assert(fixture.graphics.destroyBuffer(buffers.indices));
}

// The pane that a `SceneViewComponent` creates reuses the frame of a still scene and draws an animated
// one each time the animation advances.
unittest
{
    foreach (moving; [false, true])
    {
        Fixture fixture = windowed();
        scope (exit) fixture.context.destroy();
        EntityReference world = fixture.entity(1, moving ? "memory://moving.x3d" : "memory://still.x3d");
        assert(fixture.domain.components().attach(world, SceneViewComponent.init) == ComponentStatus.success);
        foreach (_; 0 .. 3)
            assert(fixture.context.tick() == SULFUR_STATUS_SUCCESS);
        GraphicsHandle pane;
        foreach (ulong value; 1 .. 16)
            if (fixture.access.nativePane(GraphicsHandle(value)) !is null)
                pane = GraphicsHandle(value);
        assert(pane.isValid());
        if (!moving)
        {
            fixture.settle(pane);
            continue;
        }
        auto native = fixture.scenes.nativeInstance(fixture.association.entityInstance(world));
        ulong drawn;
        foreach (_; 0 .. 4 * quietTicks)
        {
            ulong revision = sulfur_scene_instance_revision(native);
            ulong redraws = fixture.drawnIn(pane, 1);
            assert(redraws == (sulfur_scene_instance_revision(native) != revision),
                "the pane does not follow the animation");
            drawn += redraws;
        }
        assert(drawn != 0, "the animation does not advance");
    }
}
