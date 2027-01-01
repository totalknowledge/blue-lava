// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.presentation_sulfur_provider_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.resource;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.core.component : ComponentStatus;
import bluelava.core.entity_model : Entity, EntityConfig, EntityReference, EntityStatus;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api;
import bluelava.modules.scene.presentation_api;
import bluelava.modules.scene.presentation_sulfur_provider;
import bluelava.modules.scene.sulfur_provider;
import bluelava.sulfur.native;

/// Serves synthetic scene documents from memory under `memory://`.
private final class MemoryResourceProvider : ResourceProvider
{
    private immutable(ubyte)[][string] documents;

    void add(string path, string text)
    {
        documents[path] = cast(immutable(ubyte)[]) text;
    }

    bool exists(ResourceId identifier)
    {
        return (identifier.value in documents) !is null;
    }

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

    void release(ResourceId identifier)
    {
    }

    void destroy()
    {
    }
}

/// A red, self-lit box seen through the first viewpoint, which the scene binds. The second viewpoint
/// stands at the same place and looks away from it.
private enum boxX3d = `<?xml version="1.0" encoding="UTF-8"?>` ~
    `<X3D profile="Interchange" version="4.0"><Scene>` ~
    `<Viewpoint position="0 0 5"/>` ~
    `<Viewpoint position="0 0 5" orientation="0 1 0 3.14159"/>` ~
    `<Group><TouchSensor/><Shape><Appearance><Material diffuseColor="0 0 0" emissiveColor="1 0 0"/></Appearance>` ~
    `<Box size="2 2 2"/></Shape></Group>` ~
    `</Scene></X3D>`;

/// One triangle and no camera, its buffer embedded as a data URI.
private enum triangleGltf = `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` ~
    `"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` ~
    `"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,` ~
    `AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],` ~
    `"bufferViews":[{"buffer":0,"byteLength":36}],` ~
    `"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",` ~
    `"min":[0,0,0],"max":[1,1,0]}]}`;

private enum domainIdentifier = "bluelava.test.presentation";
private enum uint targetSide = 16;

private struct Modules
{
    EngineContext context;
    SceneCapability scene;
    ScenePresentationCapability presentation;
    SulfurGraphicsAccess graphics;
}

/// A headless context with the offscreen-only Sulfur graphics provider, as in the headless Player.
private Modules presentationModules()
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    MemoryResourceProvider memory = new MemoryResourceProvider;
    memory.add("scenes/box.x3d", boxX3d);
    import std.string : replace;
    memory.add("scenes/effects.x3d", boxX3d.replace("<Scene>", "<Scene><PointLight/>"));
    memory.add("scenes/triangle.gltf", triangleGltf);
    assert(context.resources().add("memory", memory));
    assert(context.modules().registerDescriptor(sulfurSceneModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().registerDescriptor(sulfurGraphicsModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().registerDescriptor(sulfurScenePresentationModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(context.modules().activateCapabilities([scenePresentationCapability]) ==
        ModuleActivationStatus.success);

    Modules modules;
    modules.context = context;
    modules.scene = cast(SceneCapability) context.modules().capabilityProvider(sceneCapability);
    modules.presentation =
        cast(ScenePresentationCapability) context.modules().capabilityProvider(scenePresentationCapability);
    modules.graphics = cast(SulfurGraphicsAccess) context.modules().capabilityProvider(graphicsCapability);
    assert(modules.scene !is null && modules.presentation !is null && modules.graphics !is null);
    return modules;
}

private Domain manualDomain(EngineContext context)
{
    DomainConfig config;
    config.identifier = domainIdentifier;
    config.name = domainIdentifier;
    config.description = "Scene presentation test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);
    return domain;
}

private SceneInstanceHandle instantiate(SceneCapability scene, string resource)
{
    SceneInstanceHandle instance;
    SceneFailure failure;
    assert(scene.createInstance(domainIdentifier, resource, instance, failure) == SceneStatus.success,
        failure.describe());
    return instance;
}

private OffscreenTargetDescription offscreenTarget()
{
    OffscreenTargetDescription description;
    description.extent = GraphicsExtent(targetSide, targetSide);
    return description;
}

private ScenePresentationDescription blueBackground()
{
    ScenePresentationDescription description;
    description.clearColor = [0, 0, 1, 1];
    description.drawBackground = false;
    return description;
}

private ubyte[4] pixel(SulfurGraphicsAccess graphics, GraphicsHandle surface, uint x, uint y)
{
    ubyte[targetSide * targetSide * 4] pixels;
    assert(sulfur_graphics_target_read_rgba8(graphics.nativeTarget(surface), pixels.ptr, pixels.length) ==
        SULFUR_STATUS_SUCCESS);
    size_t offset = (y * targetSide + x) * 4;
    ubyte[4] result = pixels[offset .. offset + 4];
    return result;
}

private uint[] cameraOccurrences(sulfur_scene_instance* instance)
{
    uint[] cameras;
    const(sulfur_scene_asset)* asset = sulfur_scene_instance_get_asset(instance);
    foreach (uint occurrence; 0 .. asset.node_count)
    {
        uint camera = uint.max;
        if (sulfur_scene_instance_get_associations(instance, occurrence, null, &camera, null) ==
            SULFUR_STATUS_SUCCESS && camera != uint.max)
            cameras ~= occurrence;
    }
    return cameras;
}

// Activating presentation activates the Sulfur scene and graphics modules it requires. An offscreen
// presentation draws the evaluated scene through its bound viewpoint at the target's aspect ratio
// over the clear color, and is drawn again when another camera is selected or the camera moves.
unittest
{
    Modules modules = presentationModules();
    scope (exit) modules.context.destroy();
    assert(modules.context.modules().moduleIsActive(sulfurSceneModuleIdentifier));
    assert(modules.context.modules().moduleIsActive(sulfurGraphicsModuleIdentifier));
    manualDomain(modules.context);
    SceneInstanceHandle instance = instantiate(modules.scene, "memory://scenes/box.x3d");

    ScenePresentationHandle presentation;
    GraphicsHandle surface;
    ScenePresentationFailure failure;
    assert(modules.presentation.presentOffscreen(instance, offscreenTarget(), blueBackground(), presentation,
        surface, failure) == ScenePresentationStatus.success, failure.describe());
    assert(presentation.isValid() && surface.isValid());
    assert(modules.graphics.nativeTarget(surface) !is null);

    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    ubyte[4] center = pixel(modules.graphics, surface, targetSide / 2, targetSide / 2);
    assert(center[0] > 200 && center[1] < 60 && center[2] < 60, "the box is not drawn in the center");
    assert(pixel(modules.graphics, surface, 0, 0) == [0, 0, 255, 255]);
    auto picking = cast(ScenePresentationPicking) modules.presentation;
    assert(picking !is null);
    ScenePresentationHit hit;
    bool found;
    assert(picking.pick(presentation, targetSide / 2, targetSide / 2, found, hit, failure) ==
        ScenePresentationStatus.success && found, failure.describe());
    assert(picking.pick(presentation, 0, 0, found, hit, failure) ==
        ScenePresentationStatus.success && !found, failure.describe());

    auto configuration = modules.context.configuration();
    PropertyValue scale;
    scale.kind = PropertyValueKind.floatingPoint;
    scale.floatingValue = 0.5;
    assert(configuration.setUserPreference(settingGraphicsRenderScale, scale).ok());
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    center = pixel(modules.graphics, surface, targetSide / 2, targetSide / 2);
    assert(center[0] > 200 && center[1] < 60 && center[2] < 60);
    assert(pixel(modules.graphics, surface, 0, 0) == [0, 0, 255, 255]);
    PropertyValue effective;
    assert(configuration.effectiveValue(settingGraphicsRenderScale, effective) &&
        effective.floatingValue == 0.5);
    assert(configuration.restoreDefault(settingGraphicsRenderScale).ok());

    auto input = cast(SulfurScenePresentationInput) modules.presentation;
    auto graphics = cast(GraphicsCapability) modules.graphics;
    assert(graphics.resizeOffscreenTarget(surface, GraphicsExtent(4 * targetSide, targetSide)));
    bool captured;
    assert(input.forwardPointer(presentation, sulfur_vec2d(2 * targetSide, targetSide / 2),
        sulfur_scene_document_pointer_phase.SULFUR_SCENE_DOCUMENT_POINTER_PRESS, captured) == SULFUR_STATUS_SUCCESS);
    assert(captured);
    assert(input.cancelInput(presentation) == SULFUR_STATUS_SUCCESS);
    assert(graphics.resizeOffscreenTarget(surface, GraphicsExtent(targetSide, targetSide)));

    uint[] cameras = cameraOccurrences((cast(SulfurSceneAccess) modules.scene).nativeInstance(instance));
    assert(cameras.length == 2);
    assert(modules.presentation.selectCamera(presentation, SceneNode(cameras[1]), failure) ==
        ScenePresentationStatus.success, failure.describe());
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(pixel(modules.graphics, surface, targetSide / 2, targetSide / 2) == [0, 0, 255, 255]);
    assert(picking.pick(presentation, targetSide / 2, targetSide / 2, found, hit, failure) ==
        ScenePresentationStatus.success && !found, failure.describe());

    assert(modules.presentation.selectCamera(presentation, boundViewpoint, failure) ==
        ScenePresentationStatus.success);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    center = pixel(modules.graphics, surface, targetSide / 2, targetSide / 2);
    assert(center[0] > 200 && center[1] < 60 && center[2] < 60);

    auto native = (cast(SulfurSceneAccess) modules.scene).nativeInstance(instance);
    sulfur_scene_camera_pose authored;
    assert(sulfur_scene_instance_camera_pose(native, cameras[0], 1, &authored) == SULFUR_STATUS_SUCCESS);
    auto moved = authored;
    moved.origin.x += 100;
    assert(sulfur_scene_instance_set_camera_pose(native, cameras[0], 1, &moved) == SULFUR_STATUS_SUCCESS);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(pixel(modules.graphics, surface, targetSide / 2, targetSide / 2) == [0, 0, 255, 255],
        "the surface does not follow the camera");
    assert(sulfur_scene_instance_set_camera_pose(native, cameras[0], 1, null) == SULFUR_STATUS_SUCCESS);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    center = pixel(modules.graphics, surface, targetSide / 2, targetSide / 2);
    assert(center[0] > 200 && center[1] < 60 && center[2] < 60);

    auto source = sulfur_scene_instance_mesh_resource(native, 0, null);
    assert(source !is null);
    auto mesh = &source.geometry;
    SceneMeshBuffers replacement;
    replacement.vertexCount = mesh.vertex_count;
    replacement.indexCount = mesh.index_count;
    replacement.hasNormals = mesh.normals !is null;
    replacement.hasTextureCoordinates = mesh.texcoords !is null;
    replacement.boundsMinimum = [98, -2, -2];
    replacement.boundsMaximum = [102, 2, 2];
    size_t stride = replacement.hasNormals ? 12 : 9;
    float[] packed = new float[mesh.vertex_count * stride];
    foreach (index; 0 .. mesh.vertex_count)
    {
        auto position = mesh.positions[index];
        auto vertex = packed[index * stride .. (index + 1) * stride];
        vertex[0 .. 3] = [position.x + 100, position.y, position.z];
        vertex[3 .. 7] = 1;
        if (replacement.hasTextureCoordinates)
            vertex[7 .. 9] = [mesh.texcoords[index].x, mesh.texcoords[index].y];
        if (replacement.hasNormals)
            vertex[9 .. 12] = [mesh.normals[index].x, mesh.normals[index].y, mesh.normals[index].z];
    }
    auto vertices = cast(const(ubyte)[]) packed;
    auto indices = cast(const(ubyte)[]) mesh.indices[0 .. mesh.index_count];
    replacement.vertices = graphics.createBuffer(vertices.length, GraphicsBufferUsage.vertex);
    replacement.indices = graphics.createBuffer(indices.length, GraphicsBufferUsage.index);
    assert(graphics.writeBuffer(replacement.vertices, 0, vertices));
    assert(graphics.writeBuffer(replacement.indices, 0, indices));
    assert(modules.presentation.replaceMeshBuffers(presentation, 0, replacement, failure) ==
        ScenePresentationStatus.success, failure.describe());
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(pixel(modules.graphics, surface, targetSide / 2, targetSide / 2) == [0, 0, 255, 255]);
    assert(modules.presentation.destroyPresentation(presentation));
    assert(graphics.destroyBuffer(replacement.vertices));
    assert(graphics.destroyBuffer(replacement.indices));
}

// The same presentation draws the scene in a Designer pane and on a Player surface.
unittest
{
    import std.conv : to;
    Modules modules = presentationModules();
    scope (exit) modules.context.destroy();
    Domain domain = manualDomain(modules.context);
    EntityConfig config;
    config.identifier = 1;
    config.name = "effects";
    Entity world;
    assert(domain.entities().create(config, world) == EntityStatus.success);
    auto entity = world.reference();
    auto pool = domain.components();
    assert(pool.attach(entity, SceneInstanceComponent("memory://scenes/effects.x3d")) == ComponentStatus.success);
    auto instance = (cast(SceneEntityAssociation) modules.scene).entityInstance(entity);
    auto access = cast(SulfurSceneAccess) modules.scene;
    ScenePresentationHandle presentation;
    GraphicsHandle surface;
    ScenePresentationFailure failure;
    assert(modules.presentation.presentOffscreen(instance, offscreenTarget(), blueBackground(), presentation,
        surface, failure) == ScenePresentationStatus.success, failure.describe());
    ubyte[4] draw()
    {
        assert(modules.context.requestRender() == SULFUR_STATUS_SUCCESS);
        auto status = modules.context.tick();
        assert(status == SULFUR_STATUS_SUCCESS, status.to!string);
        return pixel(modules.graphics, surface, targetSide / 2, targetSide / 2);
    }
    auto original = draw();
    assert(original[0] > 200);
    SceneEffectsComponent fx;
    fx.fogMode = "linear";
    fx.visibilityRange = 2;
    fx.fogRed = fx.fogBlue = 0;
    assert(pool.attach(entity, fx) == ComponentStatus.success);
    auto green = draw();
    assert(green[1] > 200 && green[0] < 50, green.to!string);
    fx.fogMode = "exponential";
    fx.visibilityRange = 6;
    *pool.get!SceneEffectsComponent(entity) = fx;
    auto haze = draw();
    assert(haze != original && haze != green, haze.to!string);
    fx.fogMode = "off";
    *pool.get!SceneEffectsComponent(entity) = fx;
    assert(draw() == original);
    fx.colorAdjustment = true;
    fx.brightness = 0;
    *pool.get!SceneEffectsComponent(entity) = fx;
    auto black = draw();
    assert(black[0] < 10, black.to!string);
    fx.colorAdjustment = false;
    fx.ambientOcclusion = fx.bloom = true;
    fx.toneMap = "aces";
    *pool.get!SceneEffectsComponent(entity) = fx;
    draw();
    sulfur_post_process post;
    sulfur_graphics_texture* lut;
    assert(sulfur_graphics_target_get_post_process(modules.graphics.nativeTarget(surface), &post, &lut) ==
        SULFUR_STATUS_SUCCESS && post.bloom.enabled && post.ambient_occlusion.enabled);
    assert(pool.remove!SceneEffectsComponent(entity) == ComponentStatus.success);
    assert(draw() == original);
    assert(pool.attach(entity, SceneLightComponent.init) == ComponentStatus.success);
    foreach (kind; ["point", "directional", "spot", "ambient", "area"])
    {
        auto light = pool.get!SceneLightComponent(entity);
        light.lightType = kind;
        light.intensity = 2;
        light.shadows = kind == "directional";
        light.blue = 0.25f;
        draw();
        assert(access.requestsShadows(instance) == light.shadows);
        auto native = access.nativeInstance(instance);
        auto asset = sulfur_scene_instance_get_asset(native);
        bool found;
        foreach (uint i; 0 .. asset.node_count)
        {
            sulfur_scene_light* current;
            if (sulfur_scene_instance_get_occurrence_light_description(native, i, &current) ==
                SULFUR_STATUS_SUCCESS && current !is null)
            {
                assert(current.intensity == 2 && current.color.z == 0.25f);
                found = true;
            }
        }
        assert(found);
    }
    assert(pool.remove!SceneLightComponent(entity) == ComponentStatus.success);
    assert(draw() == original);
    assert(modules.presentation.destroyPresentation(presentation));
}

// A scene view needs a window. Without one a prefab that holds a view still works, and draws nothing.
unittest
{
    Modules modules = presentationModules();
    scope (exit) modules.context.destroy();
    Domain domain = manualDomain(modules.context);
    EntityConfig config;
    config.identifier = 1;
    config.name = "world";
    Entity world;
    assert(domain.entities().create(config, world) == EntityStatus.success);
    assert(domain.components().attach(world.reference(), SceneInstanceComponent("memory://scenes/box.x3d")) ==
        ComponentStatus.success);
    assert(domain.components().attach(world.reference(), SceneViewComponent.init) == ComponentStatus.success);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(domain.components().remove!SceneViewComponent(world.reference()) == ComponentStatus.success);
    assert(domain.components().attach(world.reference(), SceneViewComponent.init) == ComponentStatus.success);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
}

// Particles of an entity's emitter are drawn by the presentation of its scene, and the surface is
// drawn again once they are gone.
unittest
{
    Modules modules = presentationModules();
    scope (exit) modules.context.destroy();
    Domain domain = manualDomain(modules.context);
    EntityConfig config;
    config.identifier = 1;
    config.name = "sparks";
    Entity created;
    assert(domain.entities().create(config, created) == EntityStatus.success);
    EntityReference entity = created.reference();
    assert(domain.components().attach(entity, SceneInstanceComponent("memory://scenes/box.x3d")) ==
        ComponentStatus.success);
    SceneParticlesComponent particles;
    particles.emitting = false;
    particles.rate = 0;
    particles.lifetime = 100;
    particles.size = 0.8;
    particles.offsetX = 1.6;
    particles.offsetY = 1.6;
    assert(domain.components().attach(entity, particles) == ComponentStatus.success);
    auto association = cast(SceneEntityAssociation) modules.scene;
    SceneInstanceHandle instance = association.entityInstance(entity);

    ScenePresentationHandle presentation;
    GraphicsHandle surface;
    ScenePresentationFailure failure;
    assert(modules.presentation.presentOffscreen(instance, offscreenTarget(), blueBackground(), presentation,
        surface, failure) == ScenePresentationStatus.success, failure.describe());
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    enum uint sparkX = 14, sparkY = 2;
    assert(pixel(modules.graphics, surface, sparkX, sparkY) == [0, 0, 255, 255]);

    uint emitted;
    SceneFailure sceneFailure;
    assert(association.emitParticles(entity, 1, emitted, sceneFailure) == SceneStatus.success && emitted == 1,
        sceneFailure.describe());
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    ubyte[4] spark = pixel(modules.graphics, surface, sparkX, sparkY);
    assert(spark[0] > 200 && spark[1] > 200 && spark[2] > 200, "the particle is not drawn");
    ubyte[4] center = pixel(modules.graphics, surface, targetSide / 2, targetSide / 2);
    assert(center[0] > 200 && center[1] < 60 && center[2] < 60);

    assert(association.restartParticles(entity, sceneFailure) == SceneStatus.success);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(pixel(modules.graphics, surface, sparkX, sparkY) == [0, 0, 255, 255]);
    assert(modules.presentation.destroyPresentation(presentation));
}

// A presentation needs a camera. A scene that authors none is viewed through the framed viewpoint
// Sulfur generates for it; an occurrence without a camera and an unknown instance are refused with the
// reason, and nothing is created. Post-processing shaders are refused without an active Sulfur shader
// provider.
unittest
{
    Modules modules = presentationModules();
    scope (exit) modules.context.destroy();
    manualDomain(modules.context);
    SceneInstanceHandle triangle = instantiate(modules.scene, "memory://scenes/triangle.gltf");
    SceneInstanceHandle box = instantiate(modules.scene, "memory://scenes/box.x3d");

    ScenePresentationHandle presentation;
    GraphicsHandle surface;
    ScenePresentationFailure failure;
    assert(modules.presentation.presentOffscreen(triangle, offscreenTarget(), ScenePresentationDescription.init,
        presentation, surface, failure) == ScenePresentationStatus.success, failure.describe());
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
    assert(modules.presentation.destroyPresentation(presentation));

    ScenePresentationDescription description;
    description.camera = SceneNode(0);
    assert(modules.presentation.presentOffscreen(triangle, offscreenTarget(), description, presentation, surface,
        failure) == ScenePresentationStatus.invalidCamera);
    assert(failure.reason == "occurrence 0 has no camera");

    assert(modules.presentation.presentOffscreen(SceneInstanceHandle(9999), offscreenTarget(),
        ScenePresentationDescription.init, presentation, surface, failure) ==
        ScenePresentationStatus.instanceNotFound);

    ScenePresentationDescription postProcessed;
    postProcessed.postProcessShaders = ["memory://bloom"];
    assert(modules.presentation.presentOffscreen(box, offscreenTarget(), postProcessed, presentation, surface,
        failure) == ScenePresentationStatus.unsupported);
    assert(failure.reason == "post-processing shaders need an active bluelava.shader provider for Sulfur");
    assert(!presentation.isValid() && !surface.isValid());

    assert(modules.presentation.presentOffscreen(box, offscreenTarget(), ScenePresentationDescription.init,
        presentation, surface, failure) == ScenePresentationStatus.success);
    assert(modules.presentation.selectCamera(presentation, SceneNode(uint.max - 1), failure) ==
        ScenePresentationStatus.invalidCamera);
    assert(modules.presentation.selectCamera(ScenePresentationHandle(9999), boundViewpoint, failure) ==
        ScenePresentationStatus.presentationNotFound);
}

// A presentation ends before its instance: destroying it, destroying the instance or destroying the
// instance's domain releases the renderer and destroys the surface. The graphics and scene modules
// stay usable, and a context destroyed with live presentations releases them first.
unittest
{
    Modules modules = presentationModules();
    scope (exit) modules.context.destroy();
    manualDomain(modules.context);
    SceneInstanceHandle first = instantiate(modules.scene, "memory://scenes/box.x3d");
    SceneInstanceHandle second = instantiate(modules.scene, "memory://scenes/box.x3d");

    ScenePresentationHandle[3] presentations;
    GraphicsHandle[3] surfaces;
    ScenePresentationFailure failure;
    foreach (index, instance; [first, first, second])
        assert(modules.presentation.presentOffscreen(instance, offscreenTarget(), ScenePresentationDescription.init,
            presentations[index], surfaces[index], failure) == ScenePresentationStatus.success);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);

    assert(modules.presentation.destroyPresentation(presentations[0]));
    assert(modules.graphics.nativeTarget(surfaces[0]) is null);
    assert(!modules.presentation.destroyPresentation(presentations[0]));

    assert(modules.scene.destroyInstance(first));
    assert(modules.graphics.nativeTarget(surfaces[1]) is null);
    assert(!modules.presentation.destroyPresentation(presentations[1]));
    assert(modules.graphics.nativeTarget(surfaces[2]) !is null);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);

    assert(modules.context.domains().destroy(domainIdentifier) == DomainStatus.success);
    assert(modules.graphics.nativeTarget(surfaces[2]) is null);
    assert(!modules.presentation.destroyPresentation(presentations[2]));
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);

    manualDomain(modules.context);
    SceneInstanceHandle third = instantiate(modules.scene, "memory://scenes/box.x3d");
    ScenePresentationHandle live;
    GraphicsHandle liveSurface;
    assert(modules.presentation.presentOffscreen(third, offscreenTarget(), ScenePresentationDescription.init,
        live, liveSurface, failure) == ScenePresentationStatus.success);
    assert(modules.context.tick() == SULFUR_STATUS_SUCCESS);
}
