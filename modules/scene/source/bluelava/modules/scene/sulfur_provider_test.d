// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.sulfur_provider_test;

import bluelava.core.context;
import bluelava.core.component : ComponentStatus;
import bluelava.core.domain;
import bluelava.core.entity_model : Entity, EntityConfig, EntityReference, EntityStatus;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.resource;
import bluelava.modules.scene.api;
import bluelava.modules.scene.mesh_fixture : detailsGltf;
import bluelava.modules.scene.entity_api;
import bluelava.modules.scene.script;
import bluelava.modules.scene.sulfur_provider;
import bluelava.core.scripting : ScriptApiSurface, ScriptFunction;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.core.trust : ContentOrigin, ExecutableKind, ExecutionAuthorization, ExecutionTrustPolicy,
    NativeModuleSource, TrustTier;
import bluelava.sulfur : SulfurSceneAudioAccess;
import bluelava.sulfur.native;
import core.stdc.string : strlen;
import std.conv : to;
import std.math : abs;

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

/// One triangle, its buffer embedded as a data URI.
private enum triangleGltf = `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` ~
    `"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` ~
    `"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,` ~
    `AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],` ~
    `"bufferViews":[{"buffer":0,"byteLength":36}],` ~
    `"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",` ~
    `"min":[0,0,0],"max":[1,1,0]}]}`;

/// An X3D document that composes the glTF triangle through an Inline beside its own box.
private enum compositeX3d = `<?xml version="1.0" encoding="UTF-8"?>` ~
    `<X3D profile="Interchange" version="4.0"><Scene>` ~
    `<Transform DEF="Mount" translation="2 0 0"><Inline url='"triangle.gltf"'/></Transform>` ~
    `<Shape><Box/></Shape>` ~
    `</Scene></X3D>`;

/// A level whose nodes gameplay entities bind to by name. `Pillar` has two occurrences; a name binds
/// to its first.
private enum levelX3d = `<?xml version="1.0" encoding="UTF-8"?>` ~
    `<X3D profile="Interchange" version="4.0"><Scene>` ~
    `<Transform DEF="Door" translation="1 0 0"><Shape DEF="DoorPanel"><Box/></Shape></Transform>` ~
    `<Transform DEF="Pillar" translation="-1 0 0"><Shape><Box/></Shape></Transform>` ~
    `<Transform translation="0 0 -4"><Transform USE="Pillar"/></Transform>` ~
    `<Transform DEF="Lantern" translation="0 2 0"><PointLight color="1 1 1"/></Transform>` ~
    `</Scene></X3D>`;

/// One sphere with a light gray material, as the Designer writes it.
private enum pearlX3d = `<X3D profile="Interchange" version="4.0"><Scene><Shape>` ~
    `<Appearance><Material diffuseColor="0.8 0.8 0.8"/></Appearance><Sphere radius="0.5"/></Shape></Scene></X3D>`;

/// The same sphere with a color that ignores light.
private enum unlitX3d = `<X3D profile="Immersive" version="4.0"><Scene><Shape>` ~
    `<Appearance><UnlitMaterial emissiveColor="0.8 0.8 0.8"/></Appearance><Sphere radius="0.5"/></Shape></Scene></X3D>`;

/// A triangle node named `Slider` and an animation `Slide` moving it from x 0 to x 4 over one second.
private enum animatedGltf = `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` ~
    `"nodes":[{"name":"Slider","mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` ~
    `"animations":[{"name":"Slide","channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}],` ~
    `"samplers":[{"input":1,"output":2,"interpolation":"LINEAR"}]}],` ~
    `"buffers":[{"byteLength":68,"uri":"data:application/octet-stream;base64,` ~
    `AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAIBAAAAAAAAAAAA="}],` ~
    `"bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":8},` ~
    `{"buffer":0,"byteOffset":44,"byteLength":24}],` ~
    `"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]},` ~
    `{"bufferView":1,"componentType":5126,"count":2,"type":"SCALAR","min":[0],"max":[1]},` ~
    `{"bufferView":2,"componentType":5126,"count":2,"type":"VEC3"}]}`;

/// One OBJ triangle whose material library sits beside it, and an X3D document that inlines it.
private enum triangleObj = "mtllib triangle.mtl\nusemtl red\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n";
private enum triangleMtl = "newmtl red\nKd 1 0 0\n";
private enum objInlineX3d = `<?xml version="1.0" encoding="UTF-8"?>` ~
    `<X3D profile="Interchange" version="4.0"><Scene><Inline url='"triangle.obj"'/></Scene></X3D>`;

private enum deferredScene = `<X3D profile="Immersive" version="4.0"><Scene>` ~
    `<Viewpoint position="0 0 10"/><Group><TouchSensor DEF="Touch"/><Shape><Box/></Shape></Group>` ~
    `<KeySensor/>` ~
    `<Inline DEF="Child" load="false" url='"level.x3d"'/>` ~
    `<ROUTE fromNode="Touch" fromField="isActive" toNode="Child" toField="set_load"/>` ~
    `</Scene></X3D>`;

private enum scriptedScene = `<X3D profile="Immersive" version="4.0"><Scene>` ~
    `<Transform DEF="Target"><Shape><Box/></Shape></Transform>` ~
    `<Script DEF="Program" url='"blocked.js" "allowed.js"'>` ~
    `<field name="position" type="SFVec3f" accessType="outputOnly"/></Script>` ~
    `<ROUTE fromNode="Program" fromField="position" toNode="Target" toField="set_translation"/>` ~
    `</Scene></X3D>`;

private enum audioScene = `<X3D profile="Immersive" version="4.0"><Scene>` ~
    `<Viewpoint position="0 0 10"/><Sound><AudioClip loop="true" url='"tone.wav"'/></Sound></Scene></X3D>`;
private enum toneWave = "RIFF\x2c\x00\x00\x00WAVEfmt \x10\x00\x00\x00" ~
    "\x01\x00\x01\x00\x80\xbb\x00\x00\x00\x77\x01\x00\x02\x00\x10\x00" ~
    "data\x08\x00\x00\x00\x00\x40\x00\xc0\x00\x40\x00\xc0";

private final class TestAudio : EngineModule, SulfurSceneAudioAccess
{
    sulfur_audio_renderer* renderer;
    bool released;

    sulfur_status acquireSceneRenderer(string domain, out sulfur_audio_renderer* result, out uint sampleRate)
    {
        assert(domain == domainIdentifier);
        assert(renderer is null);
        sampleRate = 48000;
        sulfur_audio_layout layout;
        assert(sulfur_audio_layout_get_standard(sulfur_audio_standard_layout.SULFUR_AUDIO_LAYOUT_MONO,
            &layout) == SULFUR_STATUS_SUCCESS);
        auto status = sulfur_audio_renderer_create(&layout, sampleRate, 4, &renderer);
        result = renderer;
        return status;
    }

    void releaseSceneRenderer(sulfur_audio_renderer* result)
    {
        assert(result == renderer);
        size_t voices;
        assert(sulfur_audio_renderer_element_count(renderer, &voices) == SULFUR_STATUS_SUCCESS);
        assert(voices == 0);
        sulfur_audio_renderer_destroy(renderer);
        renderer = null;
        released = true;
    }
}

private enum domainIdentifier = "bluelava.test.scene";

private EngineContext sceneContext()
{
    import std.base64 : Base64;
    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    MemoryResourceProvider memory = new MemoryResourceProvider;
    memory.add("scenes/composite.x3d", compositeX3d);
    memory.add("scenes/triangle.gltf", triangleGltf);
    memory.add("scenes/attached.gltf", triangleGltf);
    memory.add("scenes/broken.x3d", "<X3D><Scene></X3D>");
    memory.add("scenes/level.x3d", levelX3d);
    memory.add("scenes/unlit.x3d", unlitX3d);
    memory.add("scenes/pearl.x3d", pearlX3d);
    memory.add("surface.json", `{"baseColor":[0,0.5,1],"roughness":0.3,"metallic":0.8}`);
    memory.add("scenes/camera.x3d", `<X3D profile="Interchange" version="4.0"><Scene>` ~
        `<Viewpoint position="0 0 0" description="Camera"/></Scene></X3D>`);
    memory.add("scenes/viewpoint.x3d", `<X3D profile="Interchange" version="4.0"><Scene>` ~
        `<Viewpoint position="1 2 5"/><Shape><Box/></Shape></Scene></X3D>`);
    memory.add("scenes/details.gltf", detailsGltf);
    memory.add("scenes/animated.gltf", animatedGltf);
    memory.add("scenes/triangle.obj", triangleObj);
    memory.add("scenes/triangle.mtl", triangleMtl);
    memory.add("scenes/obj-inline.x3d", objInlineX3d);
    memory.add("scenes/deferred.x3d", deferredScene);
    memory.add("scenes/scripted.x3d", scriptedScene);
    memory.add("scenes/blocked.js", "function initialize(){position=[-5,0,0];}");
    memory.add("scenes/allowed.js", "function initialize(){position=[7,0,0];}");
    memory.add("scenes/audio.x3d", audioScene);
    memory.add("scenes/tone.wav", toneWave);
    memory.add("scenes/panorama.png", cast(string) Base64.decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP06jn+n4GBgQEAD9sCnsz0HKMAAAAASUVORK5CYII="));
    assert(context.resources().add("memory", memory));
    assert(context.modules().registerDescriptor(sulfurSceneModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    return context;
}

private SceneCapability activeScene(EngineContext context)
{
    assert(context.modules().activateCapabilities([sceneCapability]) == ModuleActivationStatus.success);
    SceneCapability scene = cast(SceneCapability) context.modules().capabilityProvider(sceneCapability);
    assert(scene !is null);
    return scene;
}

private Domain manualDomain(EngineContext context, string identifier = domainIdentifier)
{
    DomainConfig config;
    config.identifier = identifier;
    config.name = identifier;
    config.description = "Scene test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);
    return domain;
}

private size_t acquiredScenes(EngineContext context)
{
    sulfur_cache_stats stats;
    assert(context.resourceCache().stats(stats) == SULFUR_STATUS_SUCCESS);
    return stats.acquired_entries;
}

private SceneInstanceHandle instantiate(SceneCapability scene, string resource,
    string domain = domainIdentifier)
{
    SceneInstanceHandle instance;
    SceneFailure failure;
    SceneStatus status = scene.createInstance(domain, resource, instance, failure);
    assert(status == SceneStatus.success, failure.describe());
    assert(instance.isValid());
    return instance;
}

unittest
{
    auto context = sceneContext();
    scope (exit) context.destroy();
    auto scene = activeScene(context);
    auto access = cast(SulfurSceneAccess) scene;
    auto association = cast(SceneEntityAssociation) scene;
    auto domain = manualDomain(context);
    auto world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    auto handle = association.entityInstance(world);
    auto entity = placedEntity(domain, 2, world);
    auto mount = SceneMountComponent("memory://scenes/details.gltf", "", "Slide", true,
        "Near", "Hip", "Smile=0.25, Blink=0.75", "Near,Far", "10");
    assert(domain.components().attach(entity, mount) == ComponentStatus.success);
    assert(domain.start() == DomainStatus.success);
    frame(context);
    assert(domain.advanceManual(250_000_000) == 250_000_000);
    frame(context);
    auto native = access.nativeInstance(handle);
    sulfur_mat4d hip;
    assert(sulfur_scene_instance_get_world_f64(native, occurrenceNamed(native, "Hip"), &hip, null)
        == SULFUR_STATUS_SUCCESS);
    assert(abs(hip.m[3] - 1) < 0.001);
    sulfur_scene_camera_pose pose;
    pose.origin = sulfur_vec3d(0, 0, 9);
    access.prepareDetails(handle, pose);
    assert(access.meshStatus(entity) == "LOD 0 · Near", access.meshStatus(entity));
    pose.origin.z = 10;
    access.prepareDetails(handle, pose);
    assert(access.meshStatus(entity) == "LOD 1 · Far", access.meshStatus(entity));
    foreach (name; ["Near", "Far"])
    {
        auto node = occurrenceNamed(native, name);
        assert(sulfur_scene_instance_is_evaluated(native));
        bool visible;
        assert(sulfur_scene_instance_get_visible(native, node, &visible) == SULFUR_STATUS_SUCCESS);
        assert(visible == (name == "Far"));
        sulfur_vec3f[3] vertices;
        assert(sulfur_scene_deform_cpu(native, node, vertices.ptr, null, null, 3) == SULFUR_STATUS_SUCCESS);
        assert(abs(vertices[0].x - 1.25) < 0.001 && abs(vertices[0].y - 0.75) < 0.001, vertices.to!string);
        float weight;
        foreach (uint i; 0 .. 2)
        {
            assert(sulfur_scene_instance_get_morph(native, node, i, &weight) == SULFUR_STATUS_SUCCESS);
            assert(weight == (i ? 0.75f : 0.25f));
        }
    }
    auto edited = domain.components().get!SceneMountComponent(entity);
    edited.lodThresholds = "-1";
    frame(context);
    assert(access.meshStatus(entity) == "LOD distances must be finite, positive and increasing");
    edited.lodThresholds = "10";
    edited.morphWeights = "Missing=1";
    frame(context);
    assert(access.meshStatus(entity) == "Missing morph: Missing");
    edited.morphWeights = "Smile=0.5";
    edited.skeletonRoot = "Lost";
    frame(context);
    assert(access.meshStatus(entity) == "Skeleton needs a skin and a unique root: Lost");
    edited.skeletonRoot = "Hip";
    edited.lodMeshes = "Near,Lost";
    frame(context);
    assert(access.meshStatus(entity) == "Missing or ambiguous LOD mesh: Lost");
    edited.lodMeshes = "Near,Far";
    frame(context);
    pose.origin.z = 4;
    access.prepareDetails(handle, pose);
    assert(access.meshStatus(entity) == "LOD 0 · Near");
    float smile;
    assert(sulfur_scene_instance_get_morph(native, occurrenceNamed(native, "Near"), 0, &smile)
        == SULFUR_STATUS_SUCCESS && smile == 0.5f);
}

unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    auto input = cast(SulfurSceneDocumentAccess) scene;
    auto access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);
    auto first = instantiate(scene, "memory://scenes/deferred.x3d");
    auto second = instantiate(scene, "memory://scenes/deferred.x3d");
    auto third = instantiate(scene, "memory://scenes/deferred.x3d");
    assert(domain.start() == DomainStatus.success);
    assert(domain.advanceManual(1_500_000_000) == 1_500_000_000);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);

    auto viewport = sulfur_scene_viewport(30, 40, 480, 240);
    auto center = sulfur_vec2d(270, 160);
    assert(input.setDocumentViewport(first, 480, 0) == SULFUR_STATUS_INVALID_ARGUMENT);
    const auto press = sulfur_scene_document_pointer_phase.SULFUR_SCENE_DOCUMENT_POINTER_PRESS;
    foreach (instance; [first, second, third])
    {
        bool captured;
        assert(input.forwardDocumentPointer(instance, viewport, center, press, captured) == SULFUR_STATUS_SUCCESS);
        assert(captured);
    }
    sulfur_input_event focusLost;
    focusLost.kind = sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED;
    bool consumed;
    sulfur_input_event key;
    key.kind = sulfur_input_event_kind.SULFUR_INPUT_KEY_PRESSED;
    key.control_index = 30;
    assert(input.forwardDocumentKey(third, key, consumed) == SULFUR_STATUS_SUCCESS);
    assert(consumed);
    assert(input.forwardDocumentKey(third, focusLost, consumed) == SULFUR_STATUS_SUCCESS);
    bool captured;
    assert(input.forwardDocumentPointer(third, viewport, sulfur_vec2d(31, 41),
        sulfur_scene_document_pointer_phase.SULFUR_SCENE_DOCUMENT_POINTER_RELEASE, captured) == SULFUR_STATUS_SUCCESS);
    assert(!captured);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    foreach (attempt; 0 .. 10)
    {
        if (sulfur_scene_instance_get_asset(access.nativeInstance(first)).mesh_count > 1 &&
            sulfur_scene_instance_get_asset(access.nativeInstance(second)).mesh_count > 1)
            break;
        assert(sulfur_event_loop_wait_timeout(context.eventLoop(), 100_000_000) == SULFUR_STATUS_SUCCESS);
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
    }
    assert(sulfur_scene_instance_get_asset(access.nativeInstance(first)).mesh_count > 1);
    assert(sulfur_scene_instance_get_asset(access.nativeInstance(second)).mesh_count > 1);
    assert(domain.elapsedSimulationNanoseconds() == 1_500_000_000);

    assert(input.cancelDocumentInput(first) == SULFUR_STATUS_SUCCESS);
    assert(scene.destroyInstance(first));
    assert(input.cancelDocumentInput(first) == SULFUR_STATUS_INVALID_ARGUMENT);
}

unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    auto access = cast(SulfurSceneAccess) scene;
    auto trust = context.contentTrust();
    trust.recordProviderOrigin("memory", ContentOrigin(NativeModuleSource.installedGame, "test", false));
    auto policy = ExecutionTrustPolicy.standard();
    policy.apply(ExecutionAuthorization(TrustTier.embeddedDocument, ExecutableKind.script,
        "memory://scenes/blocked.js", false));
    trust.setPolicy(policy);
    manualDomain(context);
    auto instance = instantiate(scene, "memory://scenes/scripted.x3d");
    auto native = access.nativeInstance(instance);
    sulfur_mat4d world;
    foreach (_; 0 .. 200)
    {
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
        assert(sulfur_scene_instance_get_world_f64(native, 0, &world, null) == SULFUR_STATUS_SUCCESS);
        if (world.m[3] != 0)
            break;
        assert(sulfur_event_loop_wait_timeout(context.eventLoop(), 10_000_000) == SULFUR_STATUS_SUCCESS);
    }
    // Sulfur has no sandbox worker for Windows yet, so document scripts do not run there.
    version (Windows)
        assert(world.m[3] == 0);
    else
        assert(world.m[3] == 7);

    policy.disableDocumentScripts();
    trust.setPolicy(policy);
    auto disabled = instantiate(scene, "memory://scenes/scripted.x3d");
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(sulfur_scene_instance_get_world_f64(access.nativeInstance(disabled), 0, &world, null) ==
        SULFUR_STATUS_SUCCESS);
    assert(world.m[3] == 0);
}

unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    auto audio = new TestAudio;
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.audio";
    descriptor.displayName = "Test Audio";
    descriptor.description = "Offline renderer for scene audio integration.";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.providedCapabilities = ["bluelava.audio"];
    descriptor.instanceFactory = () => cast(EngineModule) audio;
    assert(context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.modules().activateCapabilities(["bluelava.audio"]) == ModuleActivationStatus.success);
    SceneCapability scene = activeScene(context);
    manualDomain(context);
    auto instance = instantiate(scene, "memory://scenes/audio.x3d");
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    size_t voices;
    assert(sulfur_audio_renderer_element_count(audio.renderer, &voices) == SULFUR_STATUS_SUCCESS);
    assert(voices == 1);
    SceneFailure failure;
    assert(scene.setDocumentAudioEnabled(instance, false, failure) == SceneStatus.success, failure.describe());
    assert(audio.released && audio.renderer is null);
    assert(scene.setDocumentAudioEnabled(instance, true, failure) == SceneStatus.success, failure.describe());
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(sulfur_audio_renderer_element_count(audio.renderer, &voices) == SULFUR_STATUS_SUCCESS);
    assert(voices == 1);
    assert(scene.destroyInstance(instance));
    assert(audio.released);
}

// An X3D document composing a glTF Inline loads through Sulfur's X3D library with the Inline
// resolved through the context's resource providers. Instances of one resource share one cached
// Sulfur asset, belong to their domain and are evaluated in the runtime's prepare phase.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    assert(access !is null);
    Domain domain = manualDomain(context);

    SceneInstanceHandle first = instantiate(scene, "memory://scenes/composite.x3d");
    SceneInstanceHandle second = instantiate(scene, "memory://scenes/composite.x3d");
    assert(first != second);
    assert(scene.instances(domainIdentifier) == [first, second]);
    assert(acquiredScenes(context) == 1);

    sulfur_scene_instance* native = access.nativeInstance(first);
    assert(native !is null);
    assert(sulfur_scene_instance_get_source_asset(native) ==
        sulfur_scene_instance_get_source_asset(access.nativeInstance(second)));
    assert(sulfur_scene_instance_get_asset(native).mesh_count >= 2);

    sulfur_mat4f root;
    root.m[0] = root.m[5] = root.m[10] = root.m[15] = 1;
    root.m[3] = 10;
    assert(sulfur_scene_instance_set_root(native, root) == SULFUR_STATUS_SUCCESS);
    ulong revision = sulfur_scene_instance_revision(native);
    assert(domain.start() == DomainStatus.success);
    assert(domain.advanceManual(1_500_000_000) == 1_500_000_000);
    assert(context.requestRender() == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(sulfur_scene_instance_is_evaluated(native));
    assert(sulfur_scene_instance_revision(native) != revision);
    sulfur_aabbd bounds;
    bool found;
    assert(sulfur_scene_instance_visible_bounds(native, &bounds, &found) == SULFUR_STATUS_SUCCESS);
    assert(found && bounds.min.x >= 8.5 && bounds.max.x <= 13.5);

    assert(scene.destroyInstance(first));
    assert(!scene.destroyInstance(first));
    assert(access.nativeInstance(first) is null);
    assert(scene.instances(domainIdentifier) == [second]);
    assert(acquiredScenes(context) == 1);
    assert(context.resourceCache().invalidate("memory://scenes/triangle.gltf") == SULFUR_STATUS_SUCCESS);
    auto reloaded = instantiate(scene, "memory://scenes/composite.x3d");
    assert(sulfur_scene_instance_get_source_asset(access.nativeInstance(reloaded)) !=
        sulfur_scene_instance_get_source_asset(access.nativeInstance(second)));
}

// An OBJ scene resource loads with its material library resolved beside it through the resource
// providers, and an X3D document inlines the same OBJ.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    manualDomain(context);

    const(sulfur_scene_asset)* obj = sulfur_scene_instance_get_asset(
        access.nativeInstance(instantiate(scene, "memory://scenes/triangle.obj")));
    assert(obj.mesh_count == 1 && obj.meshes[0].geometry.material_count == 1);
    const(sulfur_mesh_material)* red = &obj.meshes[0].geometry.materials[0];
    assert(red.diffuse.x == 1 && red.diffuse.y == 0 && red.diffuse.z == 0);
    assert(sulfur_scene_instance_get_asset(
        access.nativeInstance(instantiate(scene, "memory://scenes/obj-inline.x3d"))).mesh_count >= 1);
}

// A scene of another format composes into an instance beneath one of its nodes and stays loaded
// until the instance is destroyed. Destroying a domain destroys its instances and releases their scenes.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    manualDomain(context);
    manualDomain(context, "bluelava.test.scene.other");

    SceneInstanceHandle host = instantiate(scene, "memory://scenes/composite.x3d");
    SceneInstanceHandle other = instantiate(scene, "memory://scenes/triangle.gltf", "bluelava.test.scene.other");
    sulfur_scene_instance* native = access.nativeInstance(host);
    sulfur_scene_asset* source = sulfur_scene_instance_get_source_asset(native);
    uint mount;
    assert(sulfur_scene_get_occurrence_definition(source, 0, &mount) == SULFUR_STATUS_SUCCESS);
    uint nodesBefore = sulfur_scene_instance_get_asset(native).node_count;

    SceneFailure failure;
    assert(scene.attachScene(host, SceneNode(mount), "memory://scenes/attached.gltf", failure) ==
        SceneStatus.success, failure.describe());
    sulfur_scene_asset* published = sulfur_scene_instance_get_asset(native);
    sulfur_scene_asset* attached;
    sulfur_scene_subscene_mapping mapping;
    assert(sulfur_scene_get_subscene(published, mount, &attached, &mapping) == SULFUR_STATUS_SUCCESS);
    assert(attached !is null);
    assert(published.node_count > nodesBefore);
    assert(acquiredScenes(context) == 3);

    assert(scene.attachScene(host, SceneNode(uint.max - 1), "memory://scenes/attached.gltf", failure) ==
        SceneStatus.invalidNode);
    assert(failure.resource == "memory://scenes/attached.gltf");
    assert(acquiredScenes(context) == 3);

    assert(context.domains().destroy(domainIdentifier) == DomainStatus.success);
    assert(access.nativeInstance(host) is null);
    assert(scene.instances(domainIdentifier) is null);
    assert(scene.instances("bluelava.test.scene.other") == [other]);
    assert(acquiredScenes(context) == 1);
}

// Failures carry the status, the resource and the scene library's diagnostic.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    manualDomain(context);

    SceneInstanceHandle instance;
    SceneFailure failure;
    assert(scene.createInstance("bluelava.test.missing", "memory://scenes/composite.x3d", instance,
        failure) == SceneStatus.domainNotFound);
    assert(!instance.isValid());

    assert(scene.createInstance(domainIdentifier, "memory://scenes/absent.x3d", instance, failure) ==
        SceneStatus.resourceUnavailable);
    assert(failure.resource == "memory://scenes/absent.x3d");
    assert(failure.reason.length != 0);

    assert(scene.createInstance(domainIdentifier, "memory://scenes/broken.x3d", instance, failure) ==
        SceneStatus.invalidScene);
    assert(failure.reason.length != 0);
    assert(failure.describe() == "scene 'memory://scenes/broken.x3d': invalid scene: " ~ failure.reason);

    assert(scene.attachScene(SceneInstanceHandle(99), SceneNode(0), "memory://scenes/attached.gltf",
        failure) == SceneStatus.instanceNotFound);
    assert(scene.instances(domainIdentifier) is null);
    assert(acquiredScenes(context) == 0);
}

// Deactivating the provider destroys its instances; it can be activated again in the same context.
// Destroying the context with live instances releases them before the resource cache.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    manualDomain(context);
    instantiate(scene, "memory://scenes/triangle.gltf");
    assert(acquiredScenes(context) == 1);

    assert(context.modules().deactivateModule(sulfurSceneModuleIdentifier) == ModuleActivationStatus.success);
    assert(acquiredScenes(context) == 0);

    scene = activeScene(context);
    assert(scene.instances(domainIdentifier) is null);
    instantiate(scene, "memory://scenes/attached.gltf");
    instantiate(scene, "memory://scenes/composite.x3d");
    assert(acquiredScenes(context) == 2);
}

// Conventions are chosen per instance and per domain. None is imposed: without one an instance keeps
// its authored coordinates, and a scene authored in another convention is presented in the chosen one
// through Sulfur's axis and unit conversion.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    manualDomain(context);

    SceneConvention gltfConvention = SceneConvention(
        SceneAxes(SceneAxis.negativeX, SceneAxis.positiveY, SceneAxis.positiveZ), 1.0);
    SceneConvention zUp = SceneConvention(SceneAxes(SceneAxis.positiveX, SceneAxis.positiveZ, SceneAxis.negativeY), 1.0);
    assert(zUp.isSpecified() && zUp.isValid());
    assert(SceneConvention.init.isValid() && !SceneConvention.init.isSpecified());
    assert(!SceneConvention(SceneAxes(SceneAxis.positiveX, SceneAxis.negativeX, SceneAxis.positiveZ)).isValid());
    assert(!SceneConvention(SceneAxes(SceneAxis.positiveX, SceneAxis.unspecified, SceneAxis.positiveZ)).isValid());
    assert(!SceneConvention(SceneAxes.init, -1).isValid());

    SceneInstanceHandle authored = instantiate(scene, "memory://scenes/triangle.gltf");
    assert(scene.authoredConvention(authored) == gltfConvention);
    assert(scene.domainConvention(domainIdentifier) == SceneConvention.init);

    SceneInstanceHandle instance;
    SceneFailure failure;
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", gltfConvention, instance,
        failure) == SceneStatus.success, failure.describe());
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", zUp, instance, failure) ==
        SceneStatus.success, failure.describe());
    // glTF up (+Y) becomes the convention's up (+Z), and a centimeter convention scales meters by 100.
    sulfur_mat4d world, geometryWorld;
    auto access = cast(SulfurSceneAccess) scene;
    sulfur_scene_instance* converted = access.nativeInstance(instance);
    assert(sulfur_scene_instance_update_at(converted, 0) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_scene_instance_get_world_f64(converted, 0, &world, &geometryWorld) == SULFUR_STATUS_SUCCESS);
    assert(world.m[4 * 2 + 1] == 1 && world.m[4 * 1 + 1] == 0);
    SceneConvention zUpCentimeters = SceneConvention(zUp.axes, 0.01);
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", zUpCentimeters, instance,
        failure) == SceneStatus.success, failure.describe());
    converted = access.nativeInstance(instance);
    sulfur_mat4d root;
    assert(sulfur_scene_instance_get_root_f64(converted, &root) == SULFUR_STATUS_SUCCESS);
    assert(root == sulfur_transform_translation_f64(sulfur_vec3d(0, 0, 0)));
    auto placement = sulfur_transform_translation_f64(sulfur_vec3d(3, 5, 7));
    assert(sulfur_scene_instance_set_root_f64(converted, placement) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_scene_instance_update_at(converted, 0) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_scene_instance_get_root_f64(converted, &root) == SULFUR_STATUS_SUCCESS);
    assert(root == placement);
    assert(sulfur_scene_instance_get_world_f64(converted, 0, &world, &geometryWorld) == SULFUR_STATUS_SUCCESS);
    assert(world.m[4 * 2 + 1] > 99.99 && world.m[4 * 2 + 1] < 100.01);
    assert(scene.setInstanceConvention(instance, SceneConvention.init, failure) ==
        SceneStatus.success, failure.describe());
    assert(access.nativeInstance(instance) is converted);
    assert(sulfur_scene_instance_get_root_f64(converted, &root) == SULFUR_STATUS_SUCCESS);
    assert(root == placement);
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf",
        SceneConvention(SceneAxes(SceneAxis.positiveX, SceneAxis.positiveX, SceneAxis.positiveZ)), instance,
        failure) == SceneStatus.invalidConvention);

    assert(scene.setDomainConvention(domainIdentifier, zUp, failure) == SceneStatus.success);
    assert(scene.domainConvention(domainIdentifier) == zUp);
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", instance, failure) ==
        SceneStatus.success, failure.describe());
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", gltfConvention, instance,
        failure) == SceneStatus.success);
    assert(scene.setDomainConvention("bluelava.test.missing", zUp, failure) == SceneStatus.domainNotFound);
    assert(scene.setDomainConvention(domainIdentifier, SceneConvention.init, failure) == SceneStatus.success);
    instantiate(scene, "memory://scenes/composite.x3d");
    assert(scene.instances(domainIdentifier).length == 7);
}

private EntityReference createEntity(Domain domain, ulong identifier)
{
    EntityConfig config;
    config.identifier = identifier;
    config.name = "entity";
    Entity entity;
    assert(domain.entities().create(config, entity) == EntityStatus.success);
    return entity.reference();
}

private void frame(EngineContext context)
{
    assert(context.requestRender() == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
}

private uint occurrenceNamed(sulfur_scene_instance* native, string name)
{
    import std.string : toStringz;
    uint occurrence;
    assert(sulfur_scene_instance_find_occurrence(native, uint.max, name.toStringz, &occurrence) ==
        SULFUR_STATUS_SUCCESS, "no occurrence named " ~ name);
    return occurrence;
}

// An entity holding SceneInstanceComponent owns an instance of its scene in its domain. Changing the
// scene replaces the instance before evaluation; removing the component or destroying the entity
// destroys it. A scene that cannot be instantiated is reported as the entity's association failure.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    assert(association !is null);
    Domain domain = manualDomain(context);

    EntityReference level = createEntity(domain, 1);
    assert(!association.entityInstance(level).isValid());
    assert(domain.components().attach(level, SceneInstanceComponent("memory://scenes/composite.x3d")) ==
        ComponentStatus.success);
    SceneInstanceHandle first = association.entityInstance(level);
    assert(first.isValid());
    assert(scene.instances(domainIdentifier) == [first]);
    assert(association.associationFailure(level).status == SceneStatus.success);
    EntityReference owner;
    assert(association.nodeEntity(first, SceneNode(0), owner) && owner == level);

    domain.components().get!SceneInstanceComponent(level).scene = "memory://scenes/triangle.gltf";
    frame(context);
    SceneInstanceHandle second = association.entityInstance(level);
    assert(second.isValid() && second != first);
    assert(access.nativeInstance(first) is null);
    assert(scene.instances(domainIdentifier) == [second]);
    assert(sulfur_scene_instance_is_evaluated(access.nativeInstance(second)));

    domain.components().get!SceneInstanceComponent(level).scene = "memory://scenes/broken.x3d";
    frame(context);
    assert(!association.entityInstance(level).isValid());
    assert(association.associationFailure(level).status == SceneStatus.invalidScene);
    assert(scene.instances(domainIdentifier) is null);

    domain.components().get!SceneInstanceComponent(level).scene = "memory://scenes/triangle.gltf";
    frame(context);
    assert(association.entityInstance(level).isValid());
    assert(domain.components().remove!SceneInstanceComponent(level) == ComponentStatus.success);
    assert(!association.entityInstance(level).isValid());
    assert(scene.instances(domainIdentifier) is null);

    EntityReference prop = createEntity(domain, 2);
    assert(domain.components().attach(prop, SceneInstanceComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    assert(scene.instances(domainIdentifier).length == 1);
    assert(domain.entities().destroy(prop.entityIdentifier) == EntityStatus.success);
    assert(scene.instances(domainIdentifier) is null);
    assert(acquiredScenes(context) == 0);

    EntityReference empty = createEntity(domain, 3);
    assert(domain.components().attach(empty, SceneInstanceComponent.init) == ComponentStatus.success);
    assert(!association.entityInstance(empty).isValid());
    assert(association.associationFailure(empty).status == SceneStatus.success);
}

// An entity holding SceneNodeComponent is bound to the one occurrence of that name in the instance of
// its host entity. A node, or any node beneath it, answers with the bound entity; the rest of the
// scene answers with the host. Bindings wait for the host relationship and the host's instance.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);

    EntityReference level = createEntity(domain, 1);
    EntityReference door = createEntity(domain, 2);
    assert(domain.components().attach(door, SceneNodeComponent("Door")) == ComponentStatus.success);
    SceneInstanceHandle instance;
    SceneNode node;
    assert(!association.entityNode(door, instance, node));
    assert(association.associationFailure(door).status == SceneStatus.instanceNotFound);

    assert(domain.entities().addRelationship(door.entityIdentifier, sceneHostRelationship, level) ==
        EntityStatus.success);
    frame(context);
    assert(association.associationFailure(door).status == SceneStatus.instanceNotFound);

    assert(domain.components().attach(level, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    SceneInstanceHandle levelInstance = association.entityInstance(level);
    frame(context);
    assert(association.entityNode(door, instance, node));
    assert(instance == levelInstance);
    sulfur_scene_instance* native = access.nativeInstance(levelInstance);
    assert(node.value == occurrenceNamed(native, "Door"));
    assert(association.associationFailure(door).status == SceneStatus.success);

    EntityReference found;
    assert(association.nodeEntity(levelInstance, node, found) && found == door);
    uint panel = occurrenceNamed(native, "DoorPanel");
    assert(sulfur_scene_instance_parent(native, panel) == node.value);
    assert(association.nodeEntity(levelInstance, SceneNode(panel), found) && found == door);
    assert(association.nodeEntity(levelInstance, SceneNode(occurrenceNamed(native, "Pillar")), found) &&
        found == level);

    EntityReference pillar = createEntity(domain, 3);
    assert(domain.entities().addRelationship(pillar.entityIdentifier, sceneHostRelationship, level) ==
        EntityStatus.success);
    assert(domain.components().attach(pillar, SceneNodeComponent("Pillar")) == ComponentStatus.success);
    frame(context);
    assert(association.entityNode(pillar, instance, node) && node.value == occurrenceNamed(native, "Pillar"));
    domain.components().get!SceneNodeComponent(pillar).node = "Missing";
    frame(context);
    assert(association.associationFailure(pillar).status == SceneStatus.invalidNode);
    assert(!association.entityNode(pillar, instance, node));

    domain.components().get!SceneNodeComponent(door).node = "DoorPanel";
    frame(context);
    assert(association.entityNode(door, instance, node) && node.value == panel);

    assert(domain.components().remove!SceneInstanceComponent(level) == ComponentStatus.success);
    assert(!association.entityNode(door, instance, node));
    assert(association.associationFailure(door).status == SceneStatus.instanceNotFound);
    assert(domain.components().attach(level, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    frame(context);
    assert(association.entityNode(door, instance, node) && instance == association.entityInstance(level));

    SceneInstanceHandle rebound = instance;
    SceneNode doorPanel = node;
    assert(domain.components().remove!SceneNodeComponent(door) == ComponentStatus.success);
    assert(!association.entityNode(door, instance, node));
    assert(association.nodeEntity(rebound, doorPanel, found) && found == level);

    assert(domain.destroy() == DomainStatus.success);
    assert(acquiredScenes(context) == 0);
}

// The provider owns the scene component types: Core refuses to deactivate it while entities hold
// them, and it registers them again when it is activated again.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    activeScene(context);
    Domain domain = manualDomain(context);
    EntityReference level = createEntity(domain, 1);
    assert(domain.components().attach(level, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);

    assert(context.modules().deactivateModule(sulfurSceneModuleIdentifier) ==
        ModuleActivationStatus.domainDependenciesActive);
    assert(acquiredScenes(context) == 1);
    assert(domain.components().remove!SceneInstanceComponent(level) == ComponentStatus.success);
    assert(context.modules().deactivateModule(sulfurSceneModuleIdentifier) == ModuleActivationStatus.success);
    assert(acquiredScenes(context) == 0);

    SceneEntityAssociation association = cast(SceneEntityAssociation) activeScene(context);
    assert(domain.components().attach(level, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    assert(association.entityInstance(level).isValid());
}

private EntityReference placedEntity(Domain domain, ulong identifier, EntityReference host)
{
    EntityReference entity = createEntity(domain, identifier);
    assert(domain.entities().addRelationship(entity.entityIdentifier, sceneHostRelationship, host) ==
        EntityStatus.success);
    return entity;
}

private bool resolvedVisible(sulfur_scene_instance* native, uint occurrence)
{
    bool visible;
    assert(sulfur_scene_instance_get_visible(native, occurrence, &visible) == SULFUR_STATUS_SUCCESS);
    return visible;
}

/// The node a mounted scene was mounted beneath. The node between them holds every scene mounted there.
private uint mountParent(sulfur_scene_instance* native, uint occurrence)
{
    const uint group = sulfur_scene_instance_parent(native, occurrence);
    assert(group != uint.max);
    return sulfur_scene_instance_parent(native, group);
}

/// The x translation of a top-level occurrence of an instance whose root is not moved.
private double worldTranslationX(sulfur_scene_instance* native, uint occurrence)
{
    sulfur_mat4d world, geometryWorld;
    assert(sulfur_scene_instance_get_world_f64(native, occurrence, &world, &geometryWorld) == SULFUR_STATUS_SUCCESS);
    return world.m[3];
}

// Many entities share one world instance: each SceneMountComponent places its scene in the host's
// instance as a node of its own, beneath a named node or at the top. Changing the scene swaps it in
// place, and removing the component or destroying the entity removes it, so scenes such as the floors
// of a castle can be appended, swapped and removed while one presentation draws the whole world.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);

    EntityReference world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    SceneInstanceHandle worldInstance = association.entityInstance(world);
    sulfur_scene_instance* native = access.nativeInstance(worldInstance);

    EntityReference first = placedEntity(domain, 2, world);
    EntityReference second = placedEntity(domain, 3, world);
    assert(domain.components().attach(first, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    assert(domain.components().attach(second, SceneMountComponent("memory://scenes/triangle.gltf", "Door")) ==
        ComponentStatus.success);
    assert(scene.instances(domainIdentifier) == [worldInstance]);

    // Mounts wait for the frame, or for the first question about a placement, and are then applied together.
    SceneInstanceHandle instance;
    SceneNode firstNode, secondNode;
    assert(association.entityNode(first, instance, firstNode) && instance == worldInstance);
    assert(association.entityNode(second, instance, secondNode) && instance == worldInstance);
    assert(acquiredScenes(context) == 2);
    assert(firstNode != secondNode);
    assert(mountParent(native, firstNode.value) == uint.max);
    assert(mountParent(native, secondNode.value) == occurrenceNamed(native, "Door"));
    EntityReference found;
    assert(association.nodeEntity(worldInstance, firstNode, found) && found == first);
    frame(context);
    assert(sulfur_scene_instance_is_evaluated(native));
    uint placedChild = sulfur_scene_next_child(sulfur_scene_instance_get_asset(native), firstNode.value, uint.max);
    assert(placedChild != uint.max);
    assert(association.nodeEntity(worldInstance, SceneNode(placedChild), found) && found == first);

    domain.components().get!SceneMountComponent(first).scene = "memory://scenes/attached.gltf";
    frame(context);
    assert(association.entityNode(first, instance, firstNode));
    assert(association.associationFailure(first).status == SceneStatus.success);
    assert(acquiredScenes(context) == 3);

    assert(domain.components().remove!SceneMountComponent(first) == ComponentStatus.success);
    assert(!association.entityNode(first, instance, firstNode));
    assert(acquiredScenes(context) == 2);
    frame(context);
    assert(association.entityNode(second, instance, secondNode));
    assert(mountParent(native, secondNode.value) == occurrenceNamed(native, "Door"));

    EntityReference missing = placedEntity(domain, 4, world);
    assert(domain.components().attach(missing, SceneMountComponent("memory://scenes/triangle.gltf", "Missing")) ==
        ComponentStatus.success);
    assert(association.associationFailure(missing).status == SceneStatus.invalidNode);
    EntityReference both = placedEntity(domain, 5, world);
    assert(domain.components().attach(both, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    assert(domain.components().attach(both, SceneNodeComponent("Door")) == ComponentStatus.success);
    assert(association.associationFailure(both).status == SceneStatus.unsupported);

    assert(domain.entities().destroy(second.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(acquiredScenes(context) == 1);
    assert(domain.destroy() == DomainStatus.success);
    assert(acquiredScenes(context) == 0);
}

/// The base color of the first mesh in the representation of `entity`.
private sulfur_vec3f baseColor(SceneEntityAssociation association, sulfur_scene_instance* native, EntityReference entity)
{
    SceneInstanceHandle instance;
    SceneNode node;
    uint root = association.entityNode(entity, instance, node) ? node.value : uint.max;
    foreach (uint occurrence; 0 .. sulfur_scene_instance_get_asset(native).node_count)
    {
        if (sulfur_scene_node_mesh(native, occurrence) is null ||
            (root != uint.max && !sulfur_scene_instance_within(native, occurrence, root)))
            continue;
        uint shared_;
        sulfur_mesh_material* material;
        assert(sulfur_scene_instance_resolve_material(native, occurrence, 0, &shared_, &material) ==
            SULFUR_STATUS_SUCCESS);
        return material.unlit_emission_base ? material.emissive : material.diffuse;
    }
    assert(false, "the entity shows no mesh");
}

// SceneMaterialComponent colors one placement of a scene. The other placements of the scene, entities
// placed beneath the colored one and the scene's shared material keep theirs, through changes to the
// host's hierarchy, and removing the component shows the shared material again.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);

    EntityReference world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    EntityReference[3] pearls;
    foreach (index, ref pearl; pearls)
    {
        pearl = placedEntity(domain, 2 + index, world);
        assert(domain.components().attach(pearl, SceneMountComponent("memory://scenes/pearl.x3d")) ==
            ComponentStatus.success);
    }
    assert(domain.components().attach(pearls[1], SceneMaterialComponent(0, 1, 1)) == ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    const white = sulfur_vec3f(0.8f, 0.8f, 0.8f);
    const cyan = sulfur_vec3f(0, 1, 1);
    // Sulfur keeps this material's colors linear.
    const halfway = sulfur_vec3f(0, 0.21404114f, 1);
    frame(context);
    assert(baseColor(association, native, pearls[0]) == white);
    assert(baseColor(association, native, pearls[1]) == cyan);
    assert(baseColor(association, native, pearls[2]) == white);

    // Removing one placement and adding another changes the hierarchy, and the color stays with its entity.
    assert(domain.entities().destroy(pearls[0].entityIdentifier) == EntityStatus.success);
    EntityReference late = placedEntity(domain, 9, world);
    assert(domain.components().attach(late, SceneMountComponent("memory://scenes/pearl.x3d")) ==
        ComponentStatus.success);
    frame(context);
    assert(baseColor(association, native, pearls[1]) == cyan);
    assert(baseColor(association, native, pearls[2]) == white);
    assert(baseColor(association, native, late) == white);

    // The host's own color reaches its own meshes, not the entities placed in it.
    EntityReference box = createEntity(domain, 10);
    assert(domain.components().attach(box, SceneInstanceComponent("memory://scenes/pearl.x3d")) ==
        ComponentStatus.success);
    assert(domain.components().attach(box, SceneMaterialComponent(1, 0, 0)) == ComponentStatus.success);
    assert(domain.components().attach(world, SceneMaterialComponent(1, 0, 0)) == ComponentStatus.success);
    frame(context);
    assert(baseColor(association, access.nativeInstance(association.entityInstance(box)), box) ==
        sulfur_vec3f(1, 0, 0));
    assert(baseColor(association, native, pearls[2]) == white);

    auto material = domain.components().get!SceneMaterialComponent(pearls[1]);
    material.surface = "memory://surface.json";
    material.section = 0;
    frame(context);
    assert(baseColor(association, native, pearls[1]) == halfway);
    material.section = 100;
    frame(context);
    assert(baseColor(association, native, pearls[1]) == white);
    material.surface = null;
    material.section = -1;
    domain.components().get!SceneMaterialComponent(pearls[1]).baseColorGreen = 0.5;
    frame(context);
    assert(baseColor(association, native, pearls[1]) == halfway);

    EntityReference unlit = placedEntity(domain, 11, world);
    assert(domain.components().attach(unlit, SceneMountComponent("memory://scenes/unlit.x3d")) ==
        ComponentStatus.success);
    frame(context);
    assert(baseColor(association, native, unlit) == white);
    assert(domain.components().attach(unlit, SceneMaterialComponent(0, 1, 1)) == ComponentStatus.success);
    frame(context);
    assert(baseColor(association, native, unlit) == cyan);

    // A preview may replace the material for a while; asking for it back restores the saved color.
    foreach (uint occurrence; 0 .. sulfur_scene_instance_get_asset(native).node_count)
        if (sulfur_scene_node_mesh(native, occurrence) !is null)
            assert(sulfur_scene_instance_set_occurrence_material(native, occurrence, 0, null) ==
                SULFUR_STATUS_SUCCESS);
    assert(baseColor(association, native, pearls[1]) == white);
    access.restoreMaterials(association.entityInstance(world));
    frame(context);
    assert(baseColor(association, native, pearls[1]) == halfway);

    domain.components().get!SceneMaterialComponent(pearls[1]).baseColorGreen = 2;
    frame(context);
    assert(association.associationFailure(pearls[1]).status == SceneStatus.failed);
    assert(baseColor(association, native, pearls[1]) == white);
    domain.components().get!SceneMaterialComponent(pearls[1]).baseColorGreen = 1;
    frame(context);
    assert(association.associationFailure(pearls[1]).status == SceneStatus.success);
    assert(baseColor(association, native, pearls[1]) == cyan);

    assert(domain.components().remove!SceneMaterialComponent(pearls[1]) == ComponentStatus.success);
    frame(context);
    assert(baseColor(association, native, pearls[1]) == white);
}

// A scene is seen through the camera entity its host relates to, in a scene with or without a viewpoint
// of its own, until the choice is changed or withdrawn, the camera is destroyed, or the scene binds another.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;

    foreach (resource; ["memory://scenes/pearl.x3d", "memory://scenes/viewpoint.x3d"])
    {
        Domain domain = manualDomain(context);
        scope (exit) assert(context.domains().destroy(domainIdentifier) == DomainStatus.success);
        EntityReference world = createEntity(domain, 1);
        assert(domain.components().attach(world, SceneInstanceComponent(resource)) == ComponentStatus.success);
        EntityReference[2] cameras;
        foreach (index, ref camera; cameras)
        {
            camera = placedEntity(domain, 2 + index, world);
            SceneTransformComponent transform;
            transform.authority = gameplayAuthority;
            transform.translationX = 10 * (index + 1);
            assert(domain.components().attach(camera, transform) == ComponentStatus.success);
            assert(domain.components().attach(camera, SceneMountComponent("memory://scenes/camera.x3d")) ==
                ComponentStatus.success);
        }
        sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));

        uint bound()
        {
            return sulfur_scene_instance_binding(native,
                sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_VIEWPOINT).occurrence;
        }

        double viewX()
        {
            sulfur_scene_camera_pose pose;
            assert(sulfur_scene_instance_camera_pose(native, bound(), 1, &pose) == SULFUR_STATUS_SUCCESS);
            return pose.origin.x;
        }

        void choose(EntityReference camera)
        {
            assert(domain.entities().addRelationship(world.entityIdentifier, sceneCameraRelationship, camera) ==
                EntityStatus.success);
        }

        void withdraw(EntityReference camera)
        {
            assert(domain.entities().removeRelationship(world.entityIdentifier, sceneCameraRelationship, camera) ==
                EntityStatus.success);
        }

        frame(context);
        const uint own = bound();
        assert(viewX() < 9);

        choose(cameras[0]);
        frame(context);
        assert(viewX() == 10);
        domain.components().get!SceneTransformComponent(cameras[0]).translationX = 12;
        frame(context);
        assert(viewX() == 12);

        // Changes to the scene's hierarchy keep the camera.
        EntityReference pearl = placedEntity(domain, 9, world);
        assert(domain.components().attach(pearl, SceneMountComponent("memory://scenes/pearl.x3d")) ==
            ComponentStatus.success);
        frame(context);
        assert(viewX() == 12);
        assert(domain.entities().destroy(pearl.entityIdentifier) == EntityStatus.success);
        frame(context);
        assert(viewX() == 12);

        withdraw(cameras[0]);
        choose(cameras[1]);
        frame(context);
        assert(viewX() == 20);
        withdraw(cameras[1]);
        frame(context);
        assert(bound() == own);

        // A viewpoint the scene binds later stays bound.
        choose(cameras[0]);
        frame(context);
        assert(sulfur_scene_instance_bind(native, sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_VIEWPOINT, own, true,
            0) == SULFUR_STATUS_SUCCESS);
        frame(context);
        assert(bound() == own);
        withdraw(cameras[0]);
        choose(cameras[1]);
        frame(context);
        assert(viewX() == 20);

        assert(domain.entities().destroy(cameras[1].entityIdentifier) == EntityStatus.success);
        frame(context);
        assert(viewX() < 9);
        assert(association.associationFailure(world).status == SceneStatus.success);

        // An entity without a viewpoint is reported and changes nothing.
        EntityReference blind = placedEntity(domain, 10, world);
        assert(domain.components().attach(blind, SceneMountComponent("memory://scenes/pearl.x3d")) ==
            ComponentStatus.success);
        choose(blind);
        frame(context);
        assert(association.associationFailure(world).status == SceneStatus.invalidNode);
        assert(viewX() < 9);
        withdraw(blind);
        frame(context);
        assert(association.associationFailure(world).status == SceneStatus.success);
    }
}

// However many entities are mounted or removed in one frame, the host's hierarchy is committed a small,
// fixed number of times. One entity's failure is its own, and a mount can wait for a node that another
// mount of the same frame brings.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);
    auto components = domain.components();
    EntityReference world = createEntity(domain, 1);
    assert(components.attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) == ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    frame(context);

    ulong nextIdentifier = 2;
    EntityReference[] mountMany(size_t count)
    {
        EntityReference[] mounted;
        foreach (index; 0 .. count)
        {
            EntityReference entity = placedEntity(domain, nextIdentifier++, world);
            assert(components.attach(entity, SceneMountComponent(index % 3 == 0 ? "memory://scenes/animated.gltf"
                : "memory://scenes/triangle.gltf", index % 2 == 0 ? "" : "Door")) == ComponentStatus.success);
            SceneTransformComponent transform;
            transform.authority = gameplayAuthority;
            transform.translationX = index + 1;
            assert(components.attach(entity, transform) == ComponentStatus.success);
            mounted ~= entity;
        }
        return mounted;
    }
    ulong commitsOfFrame()
    {
        const ulong before = sulfur_scene_instance_structure_revision(native);
        frame(context);
        return sulfur_scene_instance_structure_revision(native) - before;
    }
    void remove(EntityReference[] entities)
    {
        foreach (entity; entities)
            assert(domain.entities().destroy(entity.entityIdentifier) == EntityStatus.success);
    }

    // The first batch also makes the nodes that hold the mounts of the two parents.
    EntityReference[] few = mountMany(4);
    const ulong first = commitsOfFrame();
    assert(first <= 10, first.to!string);
    EntityReference[] many = mountMany(200);
    const ulong mounting = commitsOfFrame();
    assert(mounting <= 5, mounting.to!string);

    bool[uint] nodes;
    SceneInstanceHandle instance;
    SceneNode node;
    foreach (index, entity; many)
    {
        assert(association.entityNode(entity, instance, node));
        assert(node.value !in nodes);
        nodes[node.value] = true;
        assert(mountParent(native, node.value) == (index % 2 == 0 ? uint.max : occurrenceNamed(native, "Door")));
        assert(components.get!SceneTransformComponent(entity).translationX == index + 1);
        assert(sulfur_scene_next_child(sulfur_scene_instance_get_asset(native), node.value, uint.max) != uint.max);
        if (index % 2 == 0)
            assert(worldTranslationX(native, node.value) == index + 1);
    }
    SceneFailure failure;
    assert(association.playAnimation(many[3], "Slide", false, failure) == SceneStatus.success, failure.describe());

    // Mounted beneath another node, together.
    foreach (entity; many[0 .. 100])
    {
        SceneMountComponent* mount = components.get!SceneMountComponent(entity);
        mount.parent = mount.parent.length == 0 ? "Pillar" : "";
    }
    const ulong moving = commitsOfFrame();
    assert(moving <= 9, moving.to!string);
    foreach (index, entity; many[0 .. 100])
    {
        assert(association.entityNode(entity, instance, node));
        assert(mountParent(native, node.value) == (index % 2 == 0 ? occurrenceNamed(native, "Pillar") : uint.max));
    }

    // Mounts of both batches leave together, one commit for each parent, and the others stay.
    remove(few[0 .. 2] ~ many[0 .. 150]);
    const ulong removal = commitsOfFrame();
    assert(removal <= 3, removal.to!string);
    foreach (entity; few[2 .. $] ~ many[150 .. $])
        assert(association.entityNode(entity, instance, node));
    remove(few[2 .. $] ~ many[150 .. $]);
    assert(commitsOfFrame() <= 3);
    assert(acquiredScenes(context) == 1);

    // Removed and mounted in the same frame.
    few = mountMany(20);
    frame(context);
    remove(few);
    many = mountMany(20);
    assert(commitsOfFrame() <= 7);
    foreach (entity; many)
        assert(association.entityNode(entity, instance, node));

    // A scene that cannot be loaded, and scenes mounted beneath a node that another mount brings.
    remove(many);
    frame(context);
    assert(acquiredScenes(context) == 1);
    EntityReference broken = placedEntity(domain, nextIdentifier++, world);
    assert(components.attach(broken, SceneMountComponent("memory://scenes/broken.x3d")) == ComponentStatus.success);
    EntityReference early = placedEntity(domain, nextIdentifier++, world);
    assert(components.attach(early, SceneMountComponent("memory://scenes/triangle.gltf", "Slider")) ==
        ComponentStatus.success);
    EntityReference carrier = placedEntity(domain, nextIdentifier++, world);
    assert(components.attach(carrier, SceneMountComponent("memory://scenes/animated.gltf")) ==
        ComponentStatus.success);
    EntityReference late = placedEntity(domain, nextIdentifier++, world);
    assert(components.attach(late, SceneMountComponent("memory://scenes/triangle.gltf", "Slider")) ==
        ComponentStatus.success);
    frame(context);
    assert(association.associationFailure(broken).status != SceneStatus.success);
    assert(!association.entityNode(broken, instance, node));
    assert(association.entityNode(carrier, instance, node));
    foreach (entity; [early, late])
    {
        assert(association.entityNode(entity, instance, node));
        assert(mountParent(native, node.value) == occurrenceNamed(native, "Slider"));
    }
    const ulong settled = sulfur_scene_instance_structure_revision(native);
    foreach (_; 0 .. 3)
        frame(context);
    assert(sulfur_scene_instance_structure_revision(native) == settled);

    assert(domain.destroy() == DomainStatus.success);
    assert(acquiredScenes(context) == 0);
}

// An entity that gains several scene components before something asks for its placement is mounted once.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);
    auto components = domain.components();
    EntityReference world = createEntity(domain, 1);
    assert(components.attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) == ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));

    EntityReference[2] mounted;
    foreach (index, ref entity; mounted)
    {
        entity = placedEntity(domain, index + 2, world);
        assert(components.attach(entity, SceneMountComponent("memory://scenes/triangle.gltf")) ==
            ComponentStatus.success);
        SceneTransformComponent transform;
        transform.authority = gameplayAuthority;
        assert(components.attach(entity, transform) == ComponentStatus.success);
    }
    SceneInstanceHandle instance;
    SceneNode node;
    foreach (_; 0 .. 2)
    {
        assert(association.entityNode(mounted[0], instance, node));
        const uint group = sulfur_scene_instance_parent(native, node.value);
        size_t mounts;
        for (uint child = uint.max; (child = sulfur_scene_next_child(sulfur_scene_instance_get_asset(native), group,
                child)) != uint.max;)
            ++mounts;
        assert(mounts == mounted.length, mounts.to!string);
        frame(context);
    }
}

// Entities that did not change are left alone, and everything that can change one is still noticed on
// the next frame: an edited component, a node the scene moved, activation, a host or a relationship
// that arrives later, and components that other entities' components moved in storage.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);
    auto components = domain.components();
    void idle()
    {
        foreach (_; 0 .. 3)
            frame(context);
    }

    EntityReference level = createEntity(domain, 1);
    EntityReference door = createEntity(domain, 2);
    EntityReference pillar = placedEntity(domain, 3, level);
    foreach (entity; [door, pillar])
        assert(components.attach(entity, SceneTransformComponent.init) == ComponentStatus.success);
    assert(components.attach(door, SceneNodeComponent("Door")) == ComponentStatus.success);
    assert(components.attach(pillar, SceneNodeComponent("Pillar")) == ComponentStatus.success);
    SceneInstanceHandle instance;
    SceneNode node;

    // A host that gains its scene, and a relationship added, while the entities wait for them.
    assert(components.attach(level, SceneInstanceComponent.init) == ComponentStatus.success);
    idle();
    assert(!association.entityNode(pillar, instance, node));
    components.get!SceneInstanceComponent(level).scene = "memory://scenes/level.x3d";
    frame(context);
    assert(association.entityNode(pillar, instance, node));
    assert(components.get!SceneTransformComponent(pillar).translationX == -1);
    idle();
    assert(!association.entityNode(door, instance, node));
    assert(domain.entities().addRelationship(door.entityIdentifier, sceneHostRelationship, level) ==
        EntityStatus.success);
    frame(context);
    assert(association.entityNode(door, instance, node));
    assert(components.get!SceneTransformComponent(door).translationX == 1);
    sulfur_scene_instance* native = access.nativeInstance(instance);

    // The scene drives: it overwrites an edit, and what moves the node is reported.
    idle();
    components.get!SceneTransformComponent(door).translationX = 50;
    frame(context);
    assert(components.get!SceneTransformComponent(door).translationX == 1);
    idle();
    assert(sulfur_scene_instance_set_local_f64(native, node.value,
        sulfur_transform_translation_f64(sulfur_vec3d(6, 0, 0))) == SULFUR_STATUS_SUCCESS);
    frame(context);
    assert(components.get!SceneTransformComponent(door).translationX == 7);
    assert(components.get!SceneTransformComponent(pillar).translationX == -1);

    // Gameplay drives, from the last reported transform.
    idle();
    components.get!SceneTransformComponent(door).authority = gameplayAuthority;
    frame(context);
    assert(worldTranslationX(native, node.value) == 7);
    idle();
    components.get!SceneTransformComponent(door).translationX = 3;
    frame(context);
    assert(worldTranslationX(native, node.value) == 3);
    components.get!SceneTransformComponent(door).authority = "nobody";
    frame(context);
    assert(association.associationFailure(door).status == SceneStatus.failed);
    components.get!SceneTransformComponent(door).authority = gameplayAuthority;
    frame(context);
    assert(association.associationFailure(door).status == SceneStatus.success);

    // Activation, and an edit made while inactive.
    idle();
    assert(domain.entities().deactivate(door.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(!resolvedVisible(native, node.value));
    idle();
    components.get!SceneTransformComponent(door).translationX = 4;
    assert(domain.entities().activate(door.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(resolvedVisible(native, node.value));
    assert(worldTranslationX(native, node.value) == 4);

    // Components move in storage as others are added and removed.
    foreach (ulong identifier; 10 .. 60)
        assert(components.attach(createEntity(domain, identifier), SceneTransformComponent.init) ==
            ComponentStatus.success);
    idle();
    components.get!SceneTransformComponent(door).translationX = 8;
    frame(context);
    assert(worldTranslationX(native, node.value) == 8);
    assert(components.remove!SceneTransformComponent(pillar) == ComponentStatus.success);
    foreach (ulong identifier; 10 .. 60)
        assert(domain.entities().destroy(identifier) == EntityStatus.success);
    idle();
    components.get!SceneTransformComponent(door).translationX = 9;
    frame(context);
    assert(worldTranslationX(native, node.value) == 9);

    // Another node, and another scene for the host.
    components.get!SceneNodeComponent(door).node = "Lantern";
    components.get!SceneTransformComponent(door).authority = sceneAuthority;
    frame(context);
    assert(components.get!SceneTransformComponent(door).translationY == 2);
    idle();
    components.get!SceneInstanceComponent(level).scene = "memory://scenes/triangle.gltf";
    frame(context);
    assert(!association.entityNode(door, instance, node));
    assert(access.nativeInstance(instance) is null);
    components.get!SceneInstanceComponent(level).scene = "memory://scenes/level.x3d";
    frame(context);
    assert(association.entityNode(door, instance, node));
    assert(scene.instances(domainIdentifier) == [instance]);
}

// An idle entity's transform follows a clip that starts later, from its first frame to its last.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    Domain domain = manualDomain(context);
    EntityReference level = createEntity(domain, 1);
    EntityReference slider = placedEntity(domain, 2, level);
    assert(domain.components().attach(level, SceneInstanceComponent("memory://scenes/animated.gltf")) ==
        ComponentStatus.success);
    assert(domain.components().attach(slider, SceneNodeComponent("Slider")) == ComponentStatus.success);
    assert(domain.components().attach(slider, SceneTransformComponent.init) == ComponentStatus.success);
    assert(domain.start() == DomainStatus.success);
    double advance(ulong nanoseconds)
    {
        assert(domain.advanceManual(nanoseconds) == nanoseconds);
        frame(context);
        return domain.components().get!SceneTransformComponent(slider).translationX;
    }
    foreach (_; 0 .. 20)
        assert(advance(250_000_000) == 0);
    SceneFailure failure;
    assert(association.playAnimation(slider, "Slide", false, failure) == SceneStatus.success, failure.describe());
    assert(advance(250_000_000) == 1);
    assert(advance(500_000_000) == 3);
    assert(advance(250_000_000) == 4);
    foreach (_; 0 .. 4)
        assert(advance(250_000_000) == 4);
    assert(association.playAnimation(slider, "Slide", false, failure) == SceneStatus.success, failure.describe());
    assert(advance(500_000_000) == 2);
}

// A particle component makes a Sulfur emitter on an anchor at its offset beneath the entity's node,
// drawing a mesh of a scene placed hidden beside it. Bursts reach it, and removing the component
// removes the emitter, the anchor and the mesh scene.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);

    EntityReference world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    EntityReference sparks = placedEntity(domain, 2, world);
    assert(domain.components().attach(sparks, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    SceneParticlesComponent particles;
    particles.rate = 0;
    particles.emitting = false;
    particles.maxParticles = 4;
    particles.offsetY = 0.5;
    particles.meshScene = "memory://scenes/attached.gltf";
    assert(domain.components().attach(sparks, particles) == ComponentStatus.success);
    uint emitted;
    SceneFailure failure;
    assert(association.emitParticles(sparks, 1, emitted, failure) == SceneStatus.instanceNotFound);
    frame(context);

    auto emitter = sulfur_scene_instance_next_particle_emitter(native, null);
    assert(emitter !is null && sulfur_scene_instance_next_particle_emitter(native, emitter) is null);
    SceneNode node;
    SceneInstanceHandle host;
    assert(association.entityNode(sparks, host, node));
    uint anchor = sulfur_scene_particle_emitter_occurrence(emitter);
    assert(sulfur_scene_instance_parent(native, anchor) == node.value);
    sulfur_mat4d local;
    assert(sulfur_scene_instance_get_local_f64(native, anchor, &local) == SULFUR_STATUS_SUCCESS);
    assert(local.m[7] == 0.5);
    bool visible;
    assert(sulfur_scene_instance_get_visible(native, anchor, &visible) == SULFUR_STATUS_SUCCESS && visible);
    uint meshNode = sulfur_scene_next_child(sulfur_scene_instance_get_asset(native), anchor, uint.max);
    assert(meshNode != uint.max);
    assert(sulfur_scene_instance_get_visible(native, meshNode, &visible) == SULFUR_STATUS_SUCCESS && !visible);
    assert(sulfur_scene_particle_emitter_presentation(emitter).mesh != uint.max);

    assert(association.emitParticles(sparks, 6, emitted, failure) == SceneStatus.success && emitted == 4);
    assert(sulfur_scene_particle_emitter_count(emitter) == 4);
    assert(association.restartParticles(sparks, failure) == SceneStatus.success);
    assert(sulfur_scene_particle_emitter_count(emitter) == 0);

    domain.components().get!SceneParticlesComponent(sparks).mesh = 99;
    frame(context);
    assert(sulfur_scene_instance_next_particle_emitter(native, null) is null);
    assert(association.associationFailure(sparks).status == SceneStatus.invalidScene);
    domain.components().get!SceneParticlesComponent(sparks).mesh = 0;
    frame(context);
    emitter = sulfur_scene_instance_next_particle_emitter(native, null);
    assert(emitter !is null);
    anchor = sulfur_scene_particle_emitter_occurrence(emitter);

    assert(domain.components().remove!SceneParticlesComponent(sparks) == ComponentStatus.success);
    frame(context);
    assert(sulfur_scene_instance_next_particle_emitter(native, null) is null);
    assert(!sulfur_scene_occurrence_exists(sulfur_scene_instance_get_asset(native), anchor));
    assert(association.emitParticles(sparks, 1, emitted, failure) == SceneStatus.instanceNotFound);
}

private immutable(PropertyValue) curveNumber(double value)
{
    PropertyValue number;
    number.kind = PropertyValueKind.floatingPoint;
    number.floatingValue = value;
    return cast(immutable) number;
}

private immutable(PropertyValue) curvePoint(double time, immutable(PropertyValue) value, string interpolation = "linear",
    double incoming = 0, double outgoing = 0)
{
    PropertyValue text;
    text.kind = PropertyValueKind.string;
    text.stringValue = interpolation;
    PropertyValue point;
    point.kind = PropertyValueKind.map;
    point.mapValue = [immutable PropertyMapEntry("time", curveNumber(time)), immutable PropertyMapEntry("value", value),
        immutable PropertyMapEntry("interpolation", cast(immutable) text)];
    if (incoming != 0)
        point.mapValue ~= immutable PropertyMapEntry("incoming", curveNumber(incoming));
    if (outgoing != 0)
        point.mapValue ~= immutable PropertyMapEntry("outgoing", curveNumber(outgoing));
    return cast(immutable) point;
}

private immutable(PropertyValue) curveColor(double red, double green, double blue, double alpha)
{
    PropertyValue color;
    color.kind = PropertyValueKind.array;
    color.arrayValue = [curveNumber(red), curveNumber(green), curveNumber(blue), curveNumber(alpha)];
    return cast(immutable) color;
}

// The component's curves, damping, timing and planar emission reach Sulfur. A restart in the frame its
// entity is deactivated still bursts where the entity was; the existing particles then finish and the
// emitter is released once they expire. Paused components hold their particles still, and scripts
// count, clear and destroy particles.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);
    assert(domain.start() == DomainStatus.success);

    EntityReference world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    EntityReference brick = placedEntity(domain, 2, world);
    assert(domain.components().attach(brick, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    SceneParticlesComponent debris;
    debris.rate = 0;
    debris.emitting = false;
    debris.maxParticles = 5;
    debris.burst = 5;
    debris.timeScale = 1.25;
    debris.warmup = 0.1;
    debris.space = "local";
    debris.planar = true;
    debris.shape = "sphere";
    debris.dimensionX = 0.6;
    debris.directionY = 10;
    debris.angularSpread = 0.698132;
    debris.speed = 5;
    debris.speedVariation = 1;
    debris.gravityY = -9.8;
    debris.damping = 1.5;
    debris.dampingVariation = 0.5;
    debris.seeded = true;
    debris.seed = 3;
    debris.presentation = "mesh";
    debris.alignVelocity = true;
    debris.meshScene = "memory://scenes/attached.gltf";
    debris.sizeCurve = [curvePoint(0.0075757504, curveNumber(0.8651686), "cubic", 0, 0.018773995),
        curvePoint(0.9924243, curveNumber(0), "linear", -3.356592, 0)];
    debris.colorCurve = [curvePoint(0, curveColor(0.996094, 0.910156, 0.351563, 1)), curvePoint(1, curveColor(1, 1, 1, 1))];
    assert(domain.components().attach(brick, debris) == ComponentStatus.success);
    frame(context);
    auto emitter = sulfur_scene_instance_next_particle_emitter(native, null);
    assert(emitter !is null && sulfur_scene_particle_emitter_count(emitter) == 0);
    assert(sulfur_scene_particle_emitter_presentation(emitter).align_velocity);

    SceneFailure failure;
    assert(association.restartParticles(brick, failure) == SceneStatus.success);
    assert(domain.components().get!SceneParticlesComponent(brick).emitting);
    assert(domain.entities().deactivate(brick.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(sulfur_scene_instance_next_particle_emitter(native, null) is emitter);
    assert(sulfur_scene_particle_emitter_occurrence(emitter) == uint.max);
    assert(sulfur_scene_particle_emitter_count(emitter) == 5);
    sulfur_scene_particle_sample sample;
    foreach (uint i; 0 .. 5)
    {
        assert(sulfur_scene_particle_emitter_sample(emitter, i, &sample) == SULFUR_STATUS_SUCCESS);
        assert(abs(sample.age - 0.125) < 1e-9 && sample.velocity.z == 0);
        assert(abs(sample.color.y - (0.910156 + (1 - 0.910156) * 0.125)) < 1e-5 && sample.size > 0);
    }
    assert(sulfur_scene_instance_particles_pending(native));
    assert(domain.advanceManual(400_000_000) == 400_000_000);
    frame(context);
    assert(sulfur_scene_particle_emitter_count(emitter) == 5);
    assert(sulfur_scene_particle_emitter_sample(emitter, 0, &sample) == SULFUR_STATUS_SUCCESS);
    assert(abs(sample.age - 0.625) < 1e-9);
    assert(domain.advanceManual(400_000_000) == 400_000_000);
    frame(context);
    assert(sulfur_scene_instance_next_particle_emitter(native, null) is null);
    assert(!sulfur_scene_instance_particles_pending(native));

    EntityReference coin = placedEntity(domain, 3, world);
    assert(domain.components().attach(coin, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    SceneParticlesComponent stars;
    stars.rate = 10;
    stars.maxParticles = 8;
    stars.damping = 0.5;
    stars.speed = 0.5;
    stars.speedVariation = 0.5;
    stars.sizeCurve = [curvePoint(0, curveNumber(1), "constant"), curvePoint(0.5, curveNumber(2), "smooth"),
        curvePoint(0.75, curveNumber(0.5)), curvePoint(1, curveNumber(0))];
    assert(domain.components().attach(coin, stars) == ComponentStatus.success);
    frame(context);
    assert(domain.advanceManual(500_000_000) == 500_000_000);
    frame(context);
    emitter = sulfur_scene_instance_next_particle_emitter(native, null);
    uint count;
    assert(association.particleCount(coin, count, failure) == SceneStatus.success && count == 5);
    domain.components().get!SceneParticlesComponent(coin).paused = true;
    frame(context);
    assert(sulfur_scene_particle_emitter_sample(emitter, 0, &sample) == SULFUR_STATUS_SUCCESS);
    const double age = sample.age;
    assert(domain.advanceManual(2_000_000_000) == 2_000_000_000);
    frame(context);
    assert(association.particleCount(coin, count, failure) == SceneStatus.success && count == 5);
    assert(sulfur_scene_particle_emitter_sample(emitter, 0, &sample) == SULFUR_STATUS_SUCCESS && sample.age == age);
    domain.components().get!SceneParticlesComponent(coin).paused = false;
    domain.components().get!SceneParticlesComponent(coin).emitting = false;
    frame(context);
    assert(domain.advanceManual(200_000_000) == 200_000_000);
    frame(context);
    assert(association.particleCount(coin, count, failure) == SceneStatus.success && count == 5);
    assert(association.clearParticles(coin, failure) == SceneStatus.success);
    assert(association.particleCount(coin, count, failure) == SceneStatus.success && count == 0);

    domain.components().get!SceneParticlesComponent(coin).sizeCurve = [curvePoint(0.5, curveNumber(1)),
        curvePoint(0.25, curveNumber(1))];
    frame(context);
    assert(association.associationFailure(coin).status == SceneStatus.failed);
    domain.components().get!SceneParticlesComponent(coin).sizeCurve = null;
    domain.components().get!SceneParticlesComponent(coin).emitting = true;
    frame(context);
    assert(domain.advanceManual(350_000_000) == 350_000_000);
    frame(context);
    assert(association.particleCount(coin, count, failure) == SceneStatus.success && count == 3);
    assert(association.destroyParticles(coin, failure) == SceneStatus.success);
    assert(domain.components().get!SceneParticlesComponent(coin) is null);
    assert(sulfur_scene_instance_next_particle_emitter(native, null) is null);
}

// An inactive entity's representation is hidden, not destroyed, and shown again when the entity is
// activated: a bound node, a placed scene, or the top of the entity's own instance.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);

    EntityReference world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    EntityReference door = placedEntity(domain, 2, world);
    assert(domain.components().attach(door, SceneNodeComponent("Door")) == ComponentStatus.success);
    EntityReference floor = placedEntity(domain, 3, world);
    assert(domain.components().attach(floor, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    frame(context);
    uint doorNode = occurrenceNamed(native, "Door");
    SceneInstanceHandle instance;
    SceneNode floorNode;
    assert(association.entityNode(floor, instance, floorNode));
    assert(resolvedVisible(native, doorNode) && resolvedVisible(native, floorNode.value));

    assert(domain.entities().deactivate(door.entityIdentifier) == EntityStatus.success);
    assert(domain.entities().deactivate(floor.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(!resolvedVisible(native, doorNode) && !resolvedVisible(native, floorNode.value));
    assert(resolvedVisible(native, occurrenceNamed(native, "Lantern")));
    assert(association.entityNode(floor, instance, floorNode));

    assert(domain.entities().activate(door.entityIdentifier) == EntityStatus.success);
    assert(domain.entities().activate(floor.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(resolvedVisible(native, doorNode) && resolvedVisible(native, floorNode.value));

    assert(domain.entities().deactivate(world.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(!resolvedVisible(native, doorNode) && !resolvedVisible(native, occurrenceNamed(native, "Lantern")));
    assert(association.entityInstance(world).isValid());
    assert(domain.entities().activate(world.entityIdentifier) == EntityStatus.success);
    frame(context);
    assert(resolvedVisible(native, doorNode) && resolvedVisible(native, occurrenceNamed(native, "Lantern")));
}

// One side drives a transform. With scene authority the component reports the node's transform, so
// attaching it moves nothing; with gameplay authority the component's values are written to the node.
// Switching hands over the current transform without a jump.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);

    EntityReference world = createEntity(domain, 1);
    assert(domain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    EntityReference door = placedEntity(domain, 2, world);
    assert(domain.components().attach(door, SceneNodeComponent("Door")) == ComponentStatus.success);
    assert(domain.components().attach(door, SceneTransformComponent.init) == ComponentStatus.success);
    uint doorNode = occurrenceNamed(native, "Door");
    frame(context);
    SceneTransformComponent* doorTransform = domain.components().get!SceneTransformComponent(door);
    assert(abs(doorTransform.translationX - 1) < 1e-6);
    assert(abs(worldTranslationX(native, doorNode) - 1) < 1e-9);

    doorTransform.authority = gameplayAuthority;
    frame(context);
    assert(abs(worldTranslationX(native, doorNode) - 1) < 1e-6);
    doorTransform.translationX = 3;
    frame(context);
    assert(worldTranslationX(native, doorNode) == 3);

    EntityReference enemy = placedEntity(domain, 3, world);
    SceneTransformComponent spawn;
    spawn.authority = gameplayAuthority;
    spawn.translationX = 5;
    assert(domain.components().attach(enemy, spawn) == ComponentStatus.success);
    assert(domain.components().attach(enemy, SceneMountComponent("memory://scenes/triangle.gltf")) ==
        ComponentStatus.success);
    SceneInstanceHandle instance;
    SceneNode enemyNode;
    assert(association.entityNode(enemy, instance, enemyNode));
    sulfur_mat4d enemyLocal;
    assert(sulfur_scene_instance_get_local_f64(native, enemyNode.value, &enemyLocal) == SULFUR_STATUS_SUCCESS);
    assert(enemyLocal.m[3] == 5);
    domain.components().get!SceneTransformComponent(enemy).translationX = 7;
    frame(context);
    assert(worldTranslationX(native, enemyNode.value) == 7);

    auto enemyTransform = domain.components().get!SceneTransformComponent(enemy);
    enemyTransform.authority = physicsAuthority;
    enemyTransform.translationX = 9;
    frame(context);
    assert(association.associationFailure(enemy).status == SceneStatus.success);
    assert(worldTranslationX(native, enemyNode.value) == 7);

    enemyTransform.authority = "unknown";
    frame(context);
    assert(association.associationFailure(enemy).status == SceneStatus.failed);
}

// Animations and lights of an entity's representation are driven through the association and the
// scene surface of the script API. A bound node animated by its scene reports the animated transform,
// and an entity placed with a mounted scene plays that scene's own clips.
unittest
{
    EngineContext context = sceneContext();
    scope (exit) context.destroy();
    SceneCapability scene = activeScene(context);
    SceneEntityAssociation association = cast(SceneEntityAssociation) scene;
    SulfurSceneAccess access = cast(SulfurSceneAccess) scene;
    Domain domain = manualDomain(context);
    assert(domain.start() == DomainStatus.success);

    EntityReference model = createEntity(domain, 1);
    assert(domain.components().attach(model, SceneInstanceComponent("memory://scenes/animated.gltf")) ==
        ComponentStatus.success);
    SceneEnvironmentComponent panorama;
    panorama.texture = "memory://scenes/panorama.png";
    panorama.specularIntensity = 0.25f;
    assert(domain.components().attach(model, panorama) == ComponentStatus.success);
    frame(context);
    assert(access.animationNames(model) == ["Slide"]);
    auto nativeModel = access.nativeInstance(association.entityInstance(model));
    auto environment = sulfur_scene_instance_get_environment(nativeModel);
    assert(environment !is null && environment.source.type == SULFUR_ENVIRONMENT_PANORAMA);
    assert(environment.settings.background_visible && environment.settings.specular_intensity == 0.25f);
    auto source = environment.source;
    domain.components().get!SceneEnvironmentComponent(model).backgroundVisible = false;
    frame(context);
    environment = sulfur_scene_instance_get_environment(nativeModel);
    assert(environment.source == source && !environment.settings.background_visible);
    assert(environment.settings.specular_intensity == 0.25f);
    assert(domain.components().remove!SceneEnvironmentComponent(model) == ComponentStatus.success);
    frame(context);
    assert(sulfur_scene_instance_get_environment(nativeModel) is null);

    // Physics applies a gameplay transform between frames, which must not hide the removal.
    assert(domain.components().attach(model, SceneTransformComponent(gameplayAuthority)) == ComponentStatus.success);
    assert(domain.components().attach(model, panorama) == ComponentStatus.success);
    frame(context);
    assert(sulfur_scene_instance_get_environment(nativeModel) !is null);
    assert(domain.components().remove!SceneEnvironmentComponent(model) == ComponentStatus.success);
    access.applyGameplayTransform(model);
    frame(context);
    assert(sulfur_scene_instance_get_environment(nativeModel) is null);
    EntityReference slider = placedEntity(domain, 2, model);
    assert(domain.components().attach(slider, SceneNodeComponent("Slider")) == ComponentStatus.success);
    assert(domain.components().attach(slider, SceneTransformComponent.init) == ComponentStatus.success);

    ScriptFunction[] functions = new ScriptSceneApi(context, association).functions();
    foreach (function_; functions)
        assert(function_.surface == ScriptApiSurface.scene);
    sulfur_embed_value domainId = integerValue(cast(long) domain.id());
    ScriptCallResult played = invoke(functions, "scene_play_animation", domainId,
        integerValue(cast(long) slider.entityIdentifier), textValue("Slide"));
    assert(played.status == SULFUR_STATUS_SUCCESS, played.message);
    assert(domain.advanceManual(500_000_000) == 500_000_000);
    frame(context);
    assert(abs(domain.components().get!SceneTransformComponent(slider).translationX - 2) < 1e-3);

    auto overrides = cast(SceneAnimationOverride) scene;
    bool delegate() restoreClip;
    SceneFailure temporaryFailure;
    auto overrideStatus = overrides.playTemporaryAnimation(slider, "Slide", false, restoreClip, temporaryFailure);
    if (overrideStatus != SceneStatus.success)
        throw new Exception(temporaryFailure.describe());
    cast(void) domain.advanceManual(250_000_000);
    frame(context);
    if (abs(domain.components().get!SceneTransformComponent(slider).translationX - 1) >= 1e-3)
        throw new Exception("temporary document animation did not restart at the beginning");
    if (!restoreClip())
        throw new Exception("unable to restore the prior document animation");
    frame(context);
    if (abs(domain.components().get!SceneTransformComponent(slider).translationX - 2) >= 1e-3)
        throw new Exception("the prior document animation lost its saved position");

    SceneFailure speedFailure;
    assert(association.setAnimationSpeed(slider, 0.5, speedFailure) == SceneStatus.success, speedFailure.describe());
    double speed;
    assert(association.animationSpeed(slider, speed, speedFailure) == SceneStatus.success && speed == 0.5);
    assert(domain.advanceManual(250_000_000) == 250_000_000);
    frame(context);
    assert(abs(domain.components().get!SceneTransformComponent(slider).translationX - 2.5) < 1e-3);

    ScriptCallResult unknown = invoke(functions, "scene_play_animation", domainId,
        integerValue(cast(long) slider.entityIdentifier), textValue("Jump"));
    assert(unknown.status != SULFUR_STATUS_SUCCESS);
    assert(unknown.message == "scene_play_animation: scene: animation not found: no animation named 'Jump'");
    assert(invoke(functions, "scene_stop_animation", domainId,
        integerValue(cast(long) model.entityIdentifier)).status == SULFUR_STATUS_SUCCESS);

    Domain levelDomain = manualDomain(context, "bluelava.test.scene.level");
    EntityReference world = createEntity(levelDomain, 1);
    assert(levelDomain.components().attach(world, SceneInstanceComponent("memory://scenes/level.x3d")) ==
        ComponentStatus.success);
    EntityReference lantern = placedEntity(levelDomain, 2, world);
    assert(levelDomain.components().attach(lantern, SceneNodeComponent("Lantern")) == ComponentStatus.success);
    sulfur_embed_value levelId = integerValue(cast(long) levelDomain.id());
    ScriptCallResult colored = invoke(functions, "scene_set_light_color", levelId,
        integerValue(cast(long) lantern.entityIdentifier), floatValue(0), floatValue(1), floatValue(0));
    assert(colored.status == SULFUR_STATUS_SUCCESS, colored.message);
    sulfur_scene_instance* native = access.nativeInstance(association.entityInstance(world));
    bool checked;
    sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(native);
    foreach (uint occurrence; 0 .. asset.node_count)
    {
        sulfur_scene_light* light;
        if (sulfur_scene_instance_get_occurrence_light_description(native, occurrence, &light) ==
            SULFUR_STATUS_SUCCESS && light !is null)
        {
            if (sulfur_scene_instance_within(native, occurrence, occurrenceNamed(native, "Lantern")))
            {
                assert(light.color.x == 0 && light.color.y == 1 && light.color.z == 0);
                checked = true;
            }
            else
                assert(light.color.x == 1 && light.color.y == 1 && light.color.z == 1);
        }
    }
    assert(checked);

    EntityReference door = placedEntity(levelDomain, 3, world);
    assert(levelDomain.components().attach(door, SceneNodeComponent("Door")) == ComponentStatus.success);
    ScriptCallResult dark = invoke(functions, "scene_set_light_color", levelId,
        integerValue(cast(long) door.entityIdentifier), floatValue(1), floatValue(0), floatValue(0));
    assert(dark.message == "scene_set_light_color: scene: light not found: the entity's representation holds no light");
    EntityReference placed = placedEntity(levelDomain, 4, world);
    assert(levelDomain.components().attach(placed, SceneMountComponent("memory://scenes/animated.gltf", null, "Slide", false)) ==
        ComponentStatus.success);
    assert(levelDomain.start() == DomainStatus.success);
    frame(context);
    SceneFailure failure;
    assert(access.animationNames(placed) == ["Slide"]);
    assert(access.animationNames(door).length == 0);
    assert(association.playAnimation(placed, "Jump", true, failure) == SceneStatus.animationNotFound);
    // The mount starts Slide without a script asking for playback.
    assert(levelDomain.advanceManual(500_000_000) == 500_000_000);
    frame(context);
    sulfur_mat4d local;
    uint mountedSlider = occurrenceNamed(native, "Slider");
    assert(sulfur_scene_instance_get_local_f64(native, mountedSlider, &local) == SULFUR_STATUS_SUCCESS);
    assert(abs(local.m[3] - 2) < 1e-3, "mounted clip did not advance");
    assert(levelDomain.advanceManual(1_000_000_000) == 1_000_000_000);
    frame(context);
    assert(sulfur_scene_instance_get_local_f64(native, mountedSlider, &local) == SULFUR_STATUS_SUCCESS);
    assert(abs(local.m[3] - 4) < 1e-3, "a clip that does not loop holds its last pose");
    assert(association.stopAnimation(placed, failure) == SceneStatus.success);
    ScriptCallResult stranger = invoke(functions, "scene_stop_animation", levelId, integerValue(99));
    assert(stranger.message == "scene_stop_animation: unknown entity 99");
}

private sulfur_embed_value integerValue(long value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_I64;
    result.as.i64 = value;
    return result;
}

private sulfur_embed_value floatValue(double value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_F64;
    result.as.f64 = value;
    return result;
}

private sulfur_embed_value textValue(string value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_STRING;
    result.as.string.data = value.ptr;
    result.as.string.size = value.length;
    return result;
}

private struct ScriptCallResult
{
    sulfur_status status;
    sulfur_embed_value value;
    sulfur_embed_diagnostic diagnostic;

    string message() const
    {
        return diagnostic.message[0 .. strlen(diagnostic.message.ptr)].idup;
    }
}

private ScriptCallResult invoke(ScriptFunction[] functions, string name, sulfur_embed_value[] arguments...)
{
    foreach (function_; functions)
    {
        if (function_.name == name)
        {
            ScriptCallResult result;
            result.status = function_.call(null, null, arguments.ptr, arguments.length,
                &result.value, &result.diagnostic, function_.user);
            return result;
        }
    }
    assert(false, "unknown script function " ~ name);
}
