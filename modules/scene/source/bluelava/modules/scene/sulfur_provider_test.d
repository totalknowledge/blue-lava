// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.sulfur_provider_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.resource;
import bluelava.modules.scene.api;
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

private enum domainIdentifier = "bluelava.test.scene";

private EngineContext sceneContext()
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    MemoryResourceProvider memory = new MemoryResourceProvider;
    memory.add("scenes/composite.x3d", compositeX3d);
    memory.add("scenes/triangle.gltf", triangleGltf);
    memory.add("scenes/attached.gltf", triangleGltf);
    memory.add("scenes/broken.x3d", "<X3D><Scene></X3D>");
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
// its authored coordinates, and a convention the scene is already in is accepted. Sulfur offers no
// conversion yet, so a different convention is refused rather than ignored.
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
        SceneStatus.unsupportedConvention);
    assert(failure.reason.length != 0);
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf",
        SceneConvention(SceneAxes(SceneAxis.positiveX, SceneAxis.positiveX, SceneAxis.positiveZ)), instance,
        failure) == SceneStatus.invalidConvention);

    assert(scene.setDomainConvention(domainIdentifier, zUp, failure) == SceneStatus.success);
    assert(scene.domainConvention(domainIdentifier) == zUp);
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", instance, failure) ==
        SceneStatus.unsupportedConvention);
    assert(scene.createInstance(domainIdentifier, "memory://scenes/triangle.gltf", gltfConvention, instance,
        failure) == SceneStatus.success);
    assert(scene.setDomainConvention("bluelava.test.missing", zUp, failure) == SceneStatus.domainNotFound);
    assert(scene.setDomainConvention(domainIdentifier, SceneConvention.init, failure) == SceneStatus.success);
    instantiate(scene, "memory://scenes/composite.x3d");
    assert(scene.instances(domainIdentifier).length == 4);
}
