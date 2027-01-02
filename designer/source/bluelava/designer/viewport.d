// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.viewport;

import bluelava.designer.designer : DesignerController;
import bluelava.designer.modeling;
import bluelava.designer.particles;
import bluelava.modules.scene.entity_api : SceneParticlesComponent;
import bluelava.designer.build;
import bluelava.designer.build_edit;
import bluelava.designer.room;
import bluelava.designer.terrain : SculptMode, SculptStroke;
import bluelava.designer.tiles;
import bluelava.designer.sprites;
import core.time : MonoTime, msecs;
import bluelava.designer.timeline : TimelinePreview;
import bluelava.designer.pages : modelerSurfaceIdentifier, previewSurface, spriteSurface;
import bluelava.modules.audio.api : AudioCapability, audioCapability, SoundHandle, AudioStatus;
import bluelava.designer.recorded_layer : RecordedLayer;
import bluelava.designer.projects : CompositionNode, CompositionNodeKind, ProjectComposition,
    entityComponent, physicsColliderComponentType, sceneShown;
import bluelava.cooking.desktop : pngFile;
import bluelava.core.component_pool : ComponentStatus;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainConfig, DomainStatus;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.prefab_model : Prefab, PrefabComponentTemplate, PrefabEntityTemplate,
    PrefabInstantiationOptions, PrefabInstantiationResult, PrefabPropertyValue, PrefabRelationshipTemplate,
    PrefabStatus;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata, ResourceProvider;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, SulfurGraphicsFrame,
    sulfurGraphicsModuleIdentifier;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleIdentifier;
import bluelava.modules.scene.api : SceneFailure, SceneStatus, SceneInstanceHandle, SceneNode, sceneCapability;
import bluelava.modules.scene.entity_api : SceneEntityAssociation, SceneTransformComponent;
import bluelava.modules.scene.presentation_api;
import bluelava.modules.scene.sulfur_provider : SulfurSceneAccess, SulfurSceneDocumentAccess,
    sulfurSceneModuleIdentifier;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.modules.ui.api : UiCapability, UiControlGeometry, UiControlHandle, UiStatus;
import bluelava.sulfur.native;
import std.algorithm.searching : canFind, startsWith;
import std.conv : to;
import std.exception : assumeUnique;
import std.datetime.systime : SysTime;
import std.file : exists, isFile, read, timeLastModified, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.math : abs, atan, cos, isFinite, PI, pow, sin, sqrt, tan;
import std.path : baseName, buildNormalizedPath, buildPath;
import std.string : fromStringz, indexOf, toStringz;

/// Identifier of the domain the viewport builds from the project's source. Only one is shown at a time.
private enum viewDomainIdentifier = "designer.view";

/// Stacking order of the viewport's panes, above the Designer interface they cover.
private enum int sceneStackingOrder = 40;
private enum int overlayStackingOrder = 41;

/// Linux input codes of the pointer buttons and keys the viewport answers.
private enum : size_t
{
    leftButton = 2,
    rightButton = 3,
    middleButton = 4,
}

private enum : uint
{
    keyEscape = 1,
    keyQ = 16,
    keyW = 17,
    keyE = 18,
    keyR = 19,
    keyD = 32,
    keyF = 33,
    keyDelete = 111,
}

/// Scene components the viewport keeps when it builds a domain: everything that places or draws
/// something. Physics, audio, particles and scripts stay out, so nothing moves on its own.
private immutable string[] presentedComponents = [
    "bluelava.scene.instance",
    "bluelava.scene.node",
    "bluelava.scene.mount",
    "bluelava.scene.transform",
    "bluelava.scene.environment",
    "bluelava.scene.effects",
    "bluelava.scene.light",
    "bluelava.scene.material",
];

/// Serves the open project's source content as the `game` provider, which `content://` references
/// resolve to, so `@scene:environment/world.x3d` reads `<source>/scene/environment/world.x3d`.
final class ProjectSourceProvider : ResourceProvider
{
    private string sourceRoot;
    // The unsaved billboard is only available for the duration of a particle preview.
    private string particleId, particleDocument;

    void setSourceRoot(string root)
    {
        sourceRoot = root;
    }

    private string filePath(ResourceId identifier)
    {
        if (sourceRoot.length == 0)
            return null;
        string value = identifier.value;
        string category = "scene";
        if (value.length > 1 && value[0] == '@')
        {
            ptrdiff_t colon = value.indexOf(':');
            if (colon <= 1)
                return null;
            category = value[1 .. colon];
            value = value[colon + 1 .. $];
        }
        if (value.length == 0 || value.canFind("..") || value[0] == '/')
            return null;
        return buildNormalizedPath(sourceRoot, category, value);
    }

    bool exists(ResourceId identifier)
    {
        if (particleId.length && identifier.value == particleId) return true;
        string path = filePath(identifier);
        try
        {
            return path !is null && .exists(path) && isFile(path);
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// When the file of `resource`, a `content://` reference, last changed, or `SysTime.init` without one.
    SysTime modified(string resource)
    {
        enum scheme = "content://";
        string path = resource.startsWith(scheme) ? filePath(ResourceId(resource[scheme.length .. $])) : null;
        return path is null ? SysTime.init : timeLastModified(path, SysTime.init);
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata result;
        result.identifier = identifier;
        if (exists(identifier))
            result.typeName = "binary";
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        result.metadata = metadata(identifier);
        if (result.metadata.typeName.length == 0)
            return result;
        try
        {
            result.bytes = particleId.length && identifier.value == particleId ?
                cast(immutable(ubyte)[]) particleDocument : assumeUnique(cast(ubyte[]) read(filePath(identifier)));
        }
        catch (Exception)
        {
            return OwnedResource(identifier, ResourceMetadata(identifier));
        }
        result.metadata.byteSize = result.bytes.length;
        return result;
    }

    void release(ResourceId identifier)
    {
        cast(void) identifier;
    }

    void destroy()
    {
    }
}

// Exercise the modal's emitter lifecycle on a real scene, without a window or any
// gameplay modules. In particular the texture must work before the first save.
unittest
{
    import bluelava.core.context : EngineConfig;
    import bluelava.core.domain_types : DomainStepMode;
    import bluelava.core.entity_model : Entity, EntityConfig, EntityStatus;
    import bluelava.core.module_descriptors;
    import bluelava.core.module_registry;
    import bluelava.modules.scene.entity_api : SceneInstanceComponent;
    import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;
    import std.uuid : randomUUID;
    import std.base64 : Base64;

    auto root = buildPath(tempDir(), randomUUID().to!string);
    mkdirRecurse(buildPath(root, "scene"));
    scope (exit) rmdirRecurse(root);
    mkdirRecurse(buildPath(root, "asset"));
    write(buildPath(root, "scene", "box.x3d"),
        `<X3D profile="Interchange" version="4.0"><Scene><Shape><Box/></Shape></Scene></X3D>`);
    write(buildPath(root, "asset", "spark.png"), Base64.decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP06jn+n4GBgQEAD9sCnsz0HKMAAAAASUVORK5CYII="));
    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    auto source = new ProjectSourceProvider();
    source.setSourceRoot(root);
    assert(engine.resources().add("game", source));
    assert(engine.modules().registerDescriptor(sulfurSceneModuleDescriptor(engine)) ==
        ModuleRegistrationStatus.success);
    assert(engine.initialize() == SULFUR_STATUS_SUCCESS);
    assert(engine.modules().activateCapabilities([sceneCapability]) == ModuleActivationStatus.success);
    auto viewport = new SulfurDomainViewport(engine, null, source);
    DomainConfig config;
    config.identifier = "effect";
    config.name = "Effect";
    config.description = "Isolated particle preview";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(engine.domains().create(config, domain) == DomainStatus.success);
    assert(domain.start() == DomainStatus.success);
    EntityConfig description;
    description.name = "Box";
    description.identifier = 1;
    Entity box;
    assert(domain.entities().create(description, box) == EntityStatus.success);
    auto entity = box.reference();
    assert(domain.components().attach(entity, SceneInstanceComponent("game://@scene:box.x3d")) == ComponentStatus.success);
    viewport.domain = domain;
    viewport.selected = 0;
    viewport.entities[0] = entity;
    viewport.previewVisual = true;
    void tick(ulong delta = 0)
    {
        if (delta) assert(domain.advanceManual(delta) == delta);
        assert(engine.requestRender() == SULFUR_STATUS_SUCCESS);
        assert(engine.tick() == SULFUR_STATUS_SUCCESS);
    }
    uint count()
    {
        SceneFailure failure;
        uint result;
        assert(viewport.association.particleCount(entity, result, failure) == SceneStatus.success, failure.describe());
        return result;
    }
    auto effect = ParticleEffect.sparks();
    effect.setField("texture", "content://@asset:spark.png");
    effect.setField("rate", "0");
    effect.setField("burst", "7");
    tick();
    assert(domain.components().get!SceneParticlesComponent(entity) is null);
    void play(ParticleAction action)
    {
        string problem = viewport.particles(action, effect);
        assert(!problem.length, problem);
        tick();
    }
    play(ParticleAction.restart);
    assert(count() == 7);
    auto native = viewport.sceneAccess.nativeInstance(viewport.association.entityInstance(entity));
    auto asset = sulfur_scene_instance_get_asset(native);
    bool textured;
    foreach (uint i; 0 .. asset.node_count)
    {
        auto mesh = sulfur_scene_node_mesh(native, i);
        if (mesh !is null && mesh.geometry.image_count) textured = true;
    }
    assert(textured, "The unsaved billboard must resolve its game texture.");
    play(ParticleAction.pause);
    tick(2_000_000_000);
    assert(count() == 7);
    play(ParticleAction.resume);
    tick(2_000_000_000);
    assert(count() == 0);
    effect.setField("burst", "3");
    play(ParticleAction.restart);
    assert(count() == 3);
    effect.setField("rate", "20");
    play(ParticleAction.change);
    tick(500_000_000);
    assert(count() > 3);
    play(ParticleAction.stop);
    assert(domain.components().get!SceneParticlesComponent(entity) is null);
    assert(source.particleId.length == 0 && !exists(buildPath(root, "asset", "designer")));
}

// Exercise both content paths through the same offscreen presentation, including a mounted light.
unittest
{
    import bluelava.cooking.cooker : ContentCooker;
    import bluelava.wardrobe.resource : WardrobeResourceProvider;
    import bluelava.core.context : EngineConfig, EngineExecutionMode;
    import bluelava.core.domain_types : DomainStepMode;
    import bluelava.core.module_descriptors;
    import bluelava.core.module_registry;
    import bluelava.modules.scene.entity_api : SceneEffectsComponent, SceneLightComponent;
    import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleDescriptor;
    import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
    import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    auto folder = buildPath(tempDir(), randomUUID().to!string);
    auto game = buildPath(folder, "project", "game");
    mkdirRecurse(buildPath(game, "prefab"));
    scope (exit) rmdirRecurse(folder);
    mkdirRecurse(buildPath(game, "scene"));
    write(buildPath(folder, "project.json"), `{"projectIdentifier":"demo"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"demo","title":"Demo","version":"1.0.0",
        "license":"MIT","supportedEnvironments":["headless"],"requiredCapabilities":["bluelava.scene"],
        "startupDomains":[{"identifier":"world","stepMode":"fixed"}],
        "startupInstances":[{"domainIdentifier":"world","prefabIdentifier":"room"}]}`);
    write(buildPath(game, "scene", "box.x3d"), `<X3D profile="Interchange" version="4.0"><Scene>
        <Viewpoint position="0 0 5"/><Shape><Appearance><PhysicalMaterial baseColor="1 0.5 0.1"
        metallic="0" roughness="0.6"/></Appearance><Box/></Shape>
        <Transform translation="0 -1.1 0"><Shape><Box size="8 0.2 8"/></Shape></Transform></Scene></X3D>`);
    write(buildPath(game, "scene", "lamp.x3d"), `<X3D profile="Interchange" version="4.0"><Scene>
        <DirectionalLight global="true"/></Scene></X3D>`);
    string path = buildPath(game, "prefab", "room.json");
    write(path, `{"identifier":"room","entities":[{"localId":"world","name":"Room","components":[
        {"typeIdentifier":"bluelava.scene.instance","properties":{"scene":"content://@scene:box.x3d"}},
        {"typeIdentifier":"bluelava.scene.effects","properties":{"fogMode":"linear","visibilityRange":2,
        "fogRed":0.25,"fogBlue":0.3,"ambientOcclusion":true,"occlusionSamples":8,"bloom":true,"bloomPasses":3,
        "bloomThreshold":0.1,"colorAdjustment":true,"brightness":0.6,"toneMap":"reinhard"}}]},
        {"localId":"light","name":"Light","components":[
        {"typeIdentifier":"bluelava.scene.mount","properties":{"scene":"content://@scene:lamp.x3d"}},
        {"typeIdentifier":"bluelava.scene.light","properties":{"lightType":"directional","intensity":2}}],
        "relationships":[{"name":"bluelava.scene.host","targetLocalId":"world"}]}]}`);
    string error;
    ubyte[][] frames(ResourceProvider resources, Prefab prefab)
    {
        EngineConfig config;
        config.mode = EngineExecutionMode.manual;
        auto engine = EngineContext.create(config);
        scope (exit) engine.destroy();
        engine.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
        assert(engine.resources().add("game", resources));
        foreach (descriptor; [sulfurSceneModuleDescriptor(engine), sulfurGraphicsModuleDescriptor(engine),
            sulfurScenePresentationModuleDescriptor(engine)])
            assert(engine.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
        assert(engine.initialize() == SULFUR_STATUS_SUCCESS);
        assert(engine.modules().activateCapabilities([scenePresentationCapability]) == ModuleActivationStatus.success);
        DomainConfig dc;
        dc.identifier = dc.name = dc.description = "world";
        dc.stepMode = DomainStepMode.manual;
        Domain domain;
        assert(engine.domains().create(dc, domain) == DomainStatus.success);
        assert(domain.start() == DomainStatus.success);
        PrefabInstantiationResult result;
        auto status = engine.prefabs().instantiateDefinition(domain, prefab, PrefabInstantiationOptions.init, result);
        assert(status == PrefabStatus.success, status.to!string ~ " " ~ result.failedSubject);
        auto scene = cast(SceneEntityAssociation) engine.modules().capabilityProvider(sceneCapability);
        auto graphics = cast(SulfurGraphicsAccess) engine.modules().capabilityProvider(graphicsCapability);
        auto presenter = cast(ScenePresentationCapability) engine.modules().capabilityProvider(scenePresentationCapability);
        auto entity = result.byLocalId["world"];
        OffscreenTargetDescription target;
        target.extent = GraphicsExtent(32, 32);
        ScenePresentationHandle presentation;
        GraphicsHandle surface;
        ScenePresentationFailure failure;
        assert(presenter.presentOffscreen(scene.entityInstance(entity), target, ScenePresentationDescription.init,
            presentation, surface, failure) == ScenePresentationStatus.success, failure.describe());
        auto effects = domain.components().get!SceneEffectsComponent(entity);
        auto light = domain.components().get!SceneLightComponent(result.byLocalId["light"]);
        assert(effects.occlusionSamples == 8 && effects.bloomPasses == 3 && light.intensity == 2);
        ubyte[][] images;
        foreach (step; 0 .. 7)
        {
            switch (step)
            {
                case 1: effects.fogMode = "off"; break;
                case 2: effects.bloom = false; break;
                case 3: effects.ambientOcclusion = false; break;
                case 4: effects.colorAdjustment = false; break;
                case 5: effects.toneMap = "none"; break;
                case 6: light.enabled = false; break;
                default: break;
            }
            assert(engine.requestRender() == SULFUR_STATUS_SUCCESS);
            assert(engine.tick() == SULFUR_STATUS_SUCCESS);
            auto image = new ubyte[32 * 32 * 4];
            assert(sulfur_graphics_target_read_rgba8(graphics.nativeTarget(surface), image.ptr, image.length)
                == SULFUR_STATUS_SUCCESS);
            auto access = cast(SulfurSceneAccess) scene;
            auto native = access.nativeInstance(scene.entityInstance(entity));
            sulfur_fog* fog;
            sulfur_mat4d worldToFog;
            assert(sulfur_scene_instance_fog(native, uint.max, &fog, &worldToFog) == SULFUR_STATUS_SUCCESS);
            assert((step == 0) == (fog !is null), step.to!string);
            images ~= image;
        }
        assert(presenter.destroyPresentation(presentation));
        return images;
    }
    auto source = new ProjectSourceProvider();
    source.setSourceRoot(game);
    Prefab preview;
    assert(SulfurDomainViewport.readPresentedPrefab(path, preview, error), error);
    auto expected = frames(source, preview);
    foreach (i; 1 .. expected.length)
        assert(expected[i - 1] != expected[i], "No change at step " ~ i.to!string);
    auto report = (new ContentCooker).cookProject(folder);
    assert(report.ok, report.diagnostics.to!string);
    auto packageData = WardrobeResourceProvider.open(report.packages[0].databasePath);
    Prefab cooked;
    assert(packageData.loadPrefab("room", cooked, error), error);
    assert(frames(packageData, cooked) == expected);
}

/// Serves SVGs chosen in Button style before they are copied into the project.
final class ButtonSkinPreviewProvider : ResourceProvider, DesignerController.ButtonSkinPreviewFiles
{

    private string[string] files;

    void setPreviewFile(string key, string path)
    {
        if (key.length == 0)
        {
            return;
        }
        if (path.length == 0)
        {
            files.remove(key);
            return;
        }
        files[key] = path;
    }

    private string filePath(ResourceId identifier)
    {
        return files.get(identifier.value, null);
    }

    bool exists(ResourceId identifier)
    {
        string path = filePath(identifier);
        try
        {
            return path.length != 0 && .exists(path) && isFile(path);
        }
        catch (Exception)
        {
            return false;
        }
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata result;
        result.identifier = identifier;
        if (exists(identifier))
            result.typeName = "binary";
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        result.metadata = metadata(identifier);
        if (result.metadata.typeName.length == 0)
            return result;
        try
        {
            result.bytes = assumeUnique(cast(ubyte[]) read(filePath(identifier)));
        }
        catch (Exception)
        {
            return OwnedResource(identifier, ResourceMetadata(identifier));
        }
        result.metadata.byteSize = result.bytes.length;
        return result;
    }

    void release(ResourceId identifier)
    {
        cast(void) identifier;
    }

    void destroy()
    {
        files = null;
    }
}

/// The Domain Modeler's live viewport over Sulfur. It builds the shown domain from the project's
/// prefab files with their scene components only, presents the entity holding the domain's
/// scene through `bluelava.scene.presentation` in a pane over the Modeler's center column, and
/// draws the ground grid, axes, selection and gizmos in a transparent pane above it, which also
/// takes the pointer and keyboard while the pointer is over the viewport.
final class SulfurDomainViewport : DomainViewport, NavigationPainter, BuildPainter, EntityPreview, ParticlePreview, TilePainter, SpritePreview, TimelinePreview
{
    private EngineContext context;
    private UiCapability ui;
    private UiControlGeometry geometry;
    private DomainViewportListener listener;
    private ProjectSourceProvider source;
    private GraphicsCapability graphics;
    private SulfurGraphicsAccess graphicsAccess;
    private ScenePresentationCapability presentation;
    private ScenePresentationPicking picking;
    private SceneEntityAssociation association;
    private SulfurSceneAccess sceneAccess;
    private sulfur_input_context* nativeInput;
    private sulfur_runtime_hook frameHook;
    private bool hooked;

    private Domain domain;
    private size_t domainRow = size_t.max;
    private EntityReference[size_t] entities;
    private size_t[ulong] nodesByEntity;
    private EntityTransform[size_t] transforms;
    private string[size_t] names;
    private ViewportCollider[size_t] colliders;
    private EntityReference host;
    private bool hasHost;
    private string problem;

    private ScenePresentationHandle presented;
    private GraphicsHandle sceneSurface;
    private GraphicsHandle overlay;

    private struct GridKey
    {
        double[3] target;
        double distance, yaw, pitch, dimension;
        PaneBounds bounds;
        GraphicsExtent extent;
        double scale;
    }

    private RecordedLayer!GridKey grid;
    private sulfur_scene_instance* instance;
    private uint viewpoint = uint.max;
    /// The editor camera is not placed yet: a new viewpoint takes a pose only once the scene is evaluated.
    private bool cameraPending;
    private SceneInstanceHandle presentedInstance;
    /// The window shape shown through the game's camera, or none for the editor view.
    private GameFrame gameFrame;
    /// The camera occurrence the scene pane is drawn through, and the pane's place in the window.
    private uint shownCamera = uint.max;
    private PaneBounds sceneBoundsShown;
    private string gameCameraName;
    /// The scene that holds the game's camera, and its file's time when it was loaded and last checked.
    private string hostScene;
    private SysTime hostSceneTime;
    private MonoTime hostSceneChecked;
    private enum noGameCamera = "none, this scene has no camera";
    private PaneBounds bounds;
    private bool wantVisible;
    private bool panesVisible;
    private bool naturalScrolling;

    private size_t selected = size_t.max;
    private GizmoTool tool;
    private SnapSettings snapping, dragSnapping;

    private double[3] target = [0, 0, 0];
    private double distance = 10;
    private double yaw = 0.7;
    private double pitch = -0.45;
    /// The editor camera's field of view at 3D: that of Sulfur's default viewpoint.
    private double fieldOfView = PI / 4;
    /// How 2D or 3D the view is, from 0 (2D) to 1 (3D). Toward 2D the view narrows to a flat,
    /// front-on look at the XY plane and the camera may turn less, while the framed size stays put.
    private double dimension = 1;
    private double sceneRadius = 10;
    /// The project and domain the camera was last framed for; reloading the same domain keeps the camera.
    private string loadedKey;
    private string framedKey;

    private enum Drag { none, brush, orbit, pan, gizmo, collider, pick, room }
    private Drag drag;
    private double lastX, lastY, pressX, pressY;
    private int gizmoAxis = -1;
    private int colliderHandle = -1;
    private size_t[] selection;
    private struct DragPose
    {
        size_t row;
        EntityTransform start;
        double[3] position;
        double[4] rotation = [0, 0, 0, 1];
        double[3] scale = [1, 1, 1];
    }
    private DragPose[] poses;
    private double[3] pivot;
    private double paneX, paneY;
    private bool additivePick, rangePick;
    private ViewportCollider colliderStart;
    private double dragAmount = 0;

    private struct ViewportCollider
    {
        int shape;
        double radius = 0.5;
        double halfX = 0.5, halfY = 0.5, halfZ = 0.5;
        double x, y, z;
        double normalX, normalY = 1, normalZ, planeOffset;
    }

    this(EngineContext context, UiCapability ui, ProjectSourceProvider source)
    {
        this.context = context;
        this.ui = ui;
        this.source = source;
        geometry = cast(UiControlGeometry) ui;
        graphics = cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
        graphicsAccess = cast(SulfurGraphicsAccess) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        presentation = cast(ScenePresentationCapability)
            context.modules().capabilityProvider(scenePresentationCapability);
        picking = cast(ScenePresentationPicking) presentation;
        association = cast(SceneEntityAssociation) context.modules().capabilityProvider(sceneCapability);
        sceneAccess = cast(SulfurSceneAccess) context.modules().activeModule(sulfurSceneModuleIdentifier);
        auto input = cast(SulfurInputAccess) context.modules().activeModule(sulfurInputModuleIdentifier);
        nativeInput = input is null ? null : input.nativeInput();
        if (available())
            hooked = context.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 0, &onFrame, cast(void*) this,
                &frameHook) == SULFUR_STATUS_SUCCESS;
    }

    /// True when every provider the viewport needs is active.
    bool available()
    {
        return geometry !is null && graphics !is null && graphicsAccess !is null && presentation !is null &&
            picking !is null && association !is null && sceneAccess !is null && graphics.windowed();
    }

    void close()
    {
        unload();
        if (hooked)
            cast(void) context.removeRuntimeHook(frameHook);
        hooked = false;
    }

    void setListener(DomainViewportListener listener)
    {
        this.listener = listener;
    }

    size_t loadedDomain()
    {
        return domainRow;
    }

    void setVisible(bool visible)
    {
        if (!visible)
            focusNext = false;
        wantVisible = visible;
        updatePanes();
    }

    void setNaturalScrolling(bool natural)
    {
        naturalScrolling = natural;
    }

    void setDimension(double dimension)
    {
        if (!isFinite(dimension))
            return;
        if (roomActive && twoDimensionalView(dimension))
            setTool(tool);
        this.dimension = twoDimensionalView(dimension) ? 0 : dimension > 1 ? 1 : dimension;
        constrainOrbit();
        applyCamera();
    }

    bool drawSvg(string source, string destination, uint width, uint height, out string error)
    {
        sulfur_svg* svg;
        if (sulfur_svg_load_file(source.toStringz, &svg) != SULFUR_STATUS_SUCCESS)
        {
            error = "Cannot decode " ~ baseName(source) ~ ".";
            return false;
        }
        scope (exit) sulfur_svg_destroy(svg);
        sulfur_svg_raster_options options;
        options.width = width;
        options.height = height;
        sulfur_image* image;
        sulfur_status status = graphicsAccess is null ? SULFUR_STATUS_UNSUPPORTED :
            sulfur_graphics_svg_rasterize(graphicsAccess.nativeGraphics(), svg, &options, &image);
        scope (exit) sulfur_image_destroy(image);
        sulfur_image_information info;
        const(ubyte)* pixels;
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_image_get_information(image, &info);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_image_get_pixels(image, &pixels);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            error = "Cannot draw " ~ baseName(source) ~ ": " ~ sulfur_status_string(status).fromStringz.idup ~ ".";
            return false;
        }
        ubyte[] rows;
        rows.reserve(info.height * (1 + 4 * cast(size_t) info.width));
        foreach (row; 0 .. info.height)
        {
            rows ~= 0;
            rows ~= pixels[row * info.stride .. row * info.stride + 4 * cast(size_t) info.width];
        }
        try
        {
            write(destination, pngFile(info.width, info.height, rows));
        }
        catch (Exception ex)
        {
            error = ex.msg;
            return false;
        }
        return true;
    }

    void refreshResources(const(string)[] resources)
    {
        // Documents name what they depend on by provider, and everything else by `content://`.
        foreach (resource; resources)
        {
            cast(void) context.resourceCache().invalidate(resource);
            if (resource.startsWith("content://"))
                cast(void) context.resourceCache().invalidate("game://" ~ resource["content://".length .. $]);
        }
    }

    // --- Build tools ---
    // All of them open with B, place on the same plane, snap with the toolbar's grid, show what a press would do and
    // leave one step to undo. `build` is what the panel shows too.

    private BuildState build_;
    private RoomStroke brush;
    private bool hovering;
    private Point roomCursor;
    /// Where a drag of a wall, room, building or terrain began, and where it is.
    private Point areaFrom, areaTo;
    private bool areaDragged;
    private BuildPlan areaPlan;
    private string areaProblem;
    private BuiltArea[] areas;
    private TerrainSurface[] surfaces;
    /// Whether `areas` and `surfaces` are of the scene shown.
    private bool targetsRead;
    private size_t hoveredArea = size_t.max, hoveredSurface = size_t.max;
    private SculptStroke sculpture;
    private Point sculptCursor;
    private bool sculptHover;
    /// The grid was turned on by opening the tools, and closing them turns it off again.
    private bool lentGrid;

    private bool roomActive() const { return build_.open; }
    private bool brushing() const { return build_.open && build_.tool == BuildTool.pieces; }
    private bool sculpting() const { return build_.open && sculpts(build_.tool, build_.mode); }
    /// The mode drags an area out, rather than acting on what is under the pointer.
    private bool placing() const { return build_.open && build_.tool != BuildTool.pieces && build_.mode == 0; }

    BuildState buildState()
    {
        return build_;
    }

    bool build(BuildState state)
    {
        if (state.open && (flat() || previewing || instance is null))
        {
            report("Open a 3D domain to build.");
            return false;
        }
        auto editor = cast(RoomEditor) listener;
        if (state.open && editor is null)
            return false;
        if (!state.open)
        {
            closeBuild();
            redrawOverlay();
            return true;
        }
        bool opened = !build_.open, changed = opened || state.tool != build_.tool;
        if (changed)
        {
            cancelBuild();
            targetsRead = false;
            brush.normal = editor.roomUpAxis();
            brush.turns = 0;
        }
        build_ = state;
        brush.mode = state.tool == BuildTool.pieces ? cast(RoomMode) state.mode : RoomMode.paint;
        hoveredArea = hoveredSurface = size_t.max;
        sculptHover = false;
        if (opened)
        {
            try
                palette = editor.roomPalette();
            catch (Exception ex)
            {
                palette = null;
                report(ex.msg);
            }
            piece = piece < palette.length ? piece : 0;
            if (palette.length)
                selectRoomPiece(piece);
            if (!snapping.grid)
            {
                lentGrid = true;
                auto settings = snapping;
                settings.grid = true;
                shareSnapping(settings);
            }
        }
        useSnapping();
        grid.release();
        redrawOverlay();
        describeBrush();
        return true;
    }

    private void cancelBuild()
    {
        brush.points = null;
        areaDragged = false;
        areaPlan = BuildPlan.init;
        areaProblem = null;
        sculpture = null;
        if (drag == Drag.room)
            drag = Drag.none;
    }

    private void closeBuild()
    {
        if (!build_.open)
            return;
        cancelBuild();
        releaseThumb();
        build_.open = hovering = false;
        grid.release();
        if (lentGrid)
        {
            lentGrid = false;
            auto settings = snapping;
            settings.grid = false;
            shareSnapping(settings);
        }
    }

    /// Changes the toolbar's snapping, which every tool of the viewport follows.
    private void shareSnapping(SnapSettings settings)
    {
        snapping = settings;
        useSnapping();
        if (auto editor = cast(BuildEditor) listener)
            editor.buildSnapping(settings);
    }

    private void useSnapping()
    {
        import std.math : round;
        bool changed = brush.snap != snapping.grid || brush.step != snapping.gridSize;
        brush.snap = snapping.grid;
        brush.step = snapping.gridSize;
        if (brush.snap)
            brush.level = round(brush.level / brush.step) * brush.step;
        if (changed)
        {
            grid.release();
            redrawOverlay();
        }
    }

    /// Reads what can be picked, once for each scene shown.
    private void readTargets()
    {
        if (targetsRead)
            return;
        targetsRead = true;
        areas = null;
        surfaces = null;
        auto editor = cast(BuildEditor) listener;
        if (editor is null)
            return;
        try
        {
            if (build_.tool == BuildTool.terrain)
                surfaces = editor.buildTerrains();
            else
                areas = editor.buildAreas();
        }
        catch (Exception ex)
            report(ex.msg);
    }

    private string[2] buildCaption()
    {
        string modeName = buildModes(build_.tool)[build_.mode];
        string title = buildToolNames[build_.tool] ~ "   " ~ modeName;
        if (brushing())
            title ~= palette.length ? "   " ~ (piece + 1).to!string ~ "/" ~ palette.length.to!string ~ "  " ~
                brush.scene["content://@scene:".length .. $] : "   Add a model file to the project's scene folder first";
        else if (placing())
            title ~= "   " ~ build_.definition;
        string plane = (brush.snap ? "Grid " : "Free ") ~ brush.step.to!string ~ "   " ~
            ["YZ","XZ","XY"][brush.normal] ~ "   Level " ~ brush.level.to!string;
        if (brushing())
        {
            if (!brush.snap && brush.mode == RoomMode.paint && brush.alignEdges)
                plane = "Edge aligned   " ~ ["YZ","XZ","XY"][brush.normal] ~ "   Level " ~ brush.level.to!string;
            return [title, plane ~ "   " ~ (brush.turns * 90).to!string ~ " deg"];
        }
        if (sculpting())
            return [title, "Radius " ~ build_.radius.to!string ~ "   Strength " ~ build_.strength.to!string ~
                (!surfaces.length ? "   Place a terrain first" : "")];
        if (placing())
        {
            if (areaProblem.length)
                return [title, areaProblem];
            if (!areaDragged)
                return [title, plane ~ "   Drag over the floor"];
            return [title, areaSize()];
        }
        if (build_.tool == BuildTool.terrain)
            return [title, hoveredSurface < surfaces.length ? surfaces[hoveredSurface].name : "Click a terrain"];
        return [title, hoveredArea < areas.length ? areas[hoveredArea].area.definition ~ " " ~
            areas[hoveredArea].area.number.to!string : "Click something that was generated"];
    }

    private string buildKeys() const
    {
        if (brushing())
            return "B next   M mode   T tool   R rotate   P plane   G grid   E edges   +/- step   [ ] level   Esc exit";
        if (sculpting())
            return "M mode   T tool   [ ] radius   +/- strength   Esc cancel or exit";
        return "B next definition   M mode   T tool   G grid   +/- step   [ ] level   Esc cancel or exit";
    }

    private string areaSize()
    {
        import std.format : format;
        int a = alongAxis(brush.normal), b = acrossAxis(brush.normal);
        double wide = abs(areaTo[a] - areaFrom[a]), deep = abs(areaTo[b] - areaFrom[b]);
        if (build_.tool == BuildTool.wall)
            return format("%.9g units   %s pieces", wide > deep ? wide : deep, areaPlan.pieces.length);
        if (build_.tool == BuildTool.terrain)
            return format("%.9g by %.9g units   %.0f by %.0f heights", wide, deep, wide / build_.cell + 1,
                deep / build_.cell + 1);
        return format("%.9g by %.9g units   %s pieces", wide, deep, areaPlan.pieces.length);
    }

    private size_t piece;

    private void describeBrush()
    {
        auto caption = buildCaption();
        report(caption[0] ~ " | " ~ caption[1] ~ " | " ~ buildKeys());
    }

    private bool roomKey(uint code)
    {
        import std.math : round;
        if (flat() || (!roomActive && code != 48))
            return false;
        auto editor = cast(BuildEditor) listener;
        if (drag != Drag.none && (!roomActive || code != keyEscape))
            return roomActive;
        if (!roomActive)
        {
            if (editor is null)
                return false;
            editor.openBuild();
            return true;
        }
        bool state;
        auto steps = snapping;
        switch (code)
        {
            case 48: // B
                if (!brushing())
                {
                    editor.nextDefinition();
                    return true;
                }
                if (palette.length)
                    selectRoomPiece((piece + 1) % palette.length);
                return true;
            case 20: // T
                auto next = build_;
                next.tool = cast(BuildTool) ((next.tool + 1) % (BuildTool.max + 1));
                next.mode = 0;
                build(next);
                editor.buildChanged(build_);
                return true;
            case 50: // M
                auto turned = build_;
                turned.mode = (turned.mode + 1) % cast(int) buildModes(turned.tool).length;
                build(turned);
                editor.buildChanged(build_);
                return true;
            case keyE:
                if (!brushing() || brush.snap || brush.mode != RoomMode.paint)
                    return false;
                brush.alignEdges = !brush.alignEdges;
                break;
            case 34: // G
                lentGrid = false;
                steps.grid = !steps.grid;
                shareSnapping(steps);
                break;
            case 25: // P
                if (!brushing())
                    return false;
                brush.normal = (brush.normal + 1) % 3;
                break;
            case 12, 13:
                if (sculpting())
                {
                    build_.strength = resized(build_.strength, code == 13);
                    state = true;
                    break;
                }
                if (code == 12 ? steps.gridSize > 0.001 : steps.gridSize < 1024)
                {
                    steps.gridSize = code == 12 ? steps.gridSize / 2 : steps.gridSize * 2;
                    shareSnapping(steps);
                }
                break;
            case 26, 27:
                if (sculpting())
                {
                    build_.radius = resized(build_.radius, code == 27);
                    state = true;
                    break;
                }
                brush.level += code == 27 ? brush.step : -brush.step;
                break;
            case keyR:
                if (!brushing())
                    return false;
                brush.turns = (brush.turns + 1) % 4;
                break;
            case keyEscape:
                if (drag == Drag.room)
                {
                    cancelBuild();
                    redrawOverlay();
                    describeBrush();
                    return true;
                }
                drag = Drag.none;
                closeBuild();
                redrawOverlay();
                editor.buildChanged(build_);
                report("Build tools closed.");
                return true;
            default: return false;
        }
        if (brush.snap)
            brush.level = round(brush.level / brush.step) * brush.step;
        hovering = false;
        grid.release();
        redrawOverlay();
        if (state)
            editor.buildChanged(build_);
        describeBrush();
        return true;
    }

    /// The next of 1, 2, 5, 10 and so on, in either direction.
    private static double resized(double value, bool larger)
    {
        import std.math : floor, log10;
        double power = pow(10.0, floor(log10(value) + 1e-9));
        double digit = value / power;
        double next = larger ? (digit < 1.99 ? 2 : digit < 4.99 ? 5 : 10) : (digit > 5.01 ? 5 : digit > 2.01 ? 2 :
            digit > 1.01 ? 1 : 0.5);
        next *= power;
        return next < 0.01 || next > 100_000 ? value : next;
    }

    private void pointerRay(double x, double y, out Point eye, out Point ray)
    {
        Point right, up, back;
        cameraBasis(eye, right, up, back);
        double scale = projection().unitsPerPixel(1);
        double dx = (x - bounds.width * 0.5) * scale;
        double dy = (bounds.height * 0.5 - y) * scale;
        foreach (i, ref v; ray)
            v = dx*right[i] + dy*up[i] - back[i];
    }

    private void roomPointer(double x, double y)
    {
        Point eye, ray;
        pointerRay(x, y, eye, ray);
        scope (exit) redrawOverlay();
        if (!brushing())
            readTargets();
        if (build_.tool == BuildTool.terrain && build_.mode != 0)
        {
            terrainPointer(eye, ray);
            return;
        }
        int n = brush.normal;
        double t = (brush.level - eye[n]) / ray[n];
        hovering = isFinite(t) && t > 0 && t < distance * 100;
        if (!hovering)
            return;
        foreach (i, ref v; roomCursor)
            v = eye[i] + t * ray[i];
        if (brushing())
        {
            if (drag == Drag.room)
                brush.sample(roomCursor);
        }
        else if (!placing())
            hoveredArea = areaUnder(eye, ray);
        else if (drag == Drag.room)
            stretchArea();
    }

    /// The generated area that a ray meets first, on the floor that each of them has.
    private size_t areaUnder(const Point eye, const Point ray)
    {
        size_t best = size_t.max;
        double nearest = double.infinity;
        foreach (index, built; areas)
        {
            int up = built.area.up;
            double t = (built.area.from[up] - eye[up]) / ray[up];
            if (!isFinite(t) || t <= 0 || t >= nearest)
                continue;
            Point at;
            foreach (i, ref v; at)
                v = eye[i] + t * ray[i];
            if (!built.area.contains(at, 0.5))
                continue;
            nearest = t;
            best = index;
        }
        return best;
    }

    /// Brings the far corner of the area to a whole number of cells from the first one.
    private void stretchArea()
    {
        import std.math : round;
        auto end = brush.anchor(roomCursor);
        int a = alongAxis(brush.normal), b = acrossAxis(brush.normal);
        double cell = build_.cell > 0 ? build_.cell : brush.step;
        double wide = (end[a] - areaFrom[a]) / cell, deep = (end[b] - areaFrom[b]) / cell;
        double whole(double count)
        {
            double cells = round(abs(count));
            return (count < 0 ? -1 : 1) * (cells < 1 ? 1 : cells);
        }
        Point to = areaFrom;
        if (build_.tool == BuildTool.wall)
        {
            if (abs(wide) >= abs(deep))
                to[a] += whole(wide) * cell;
            else
                to[b] += whole(deep) * cell;
        }
        else
        {
            to[a] += whole(wide) * cell;
            to[b] += whole(deep) * cell;
        }
        if (!areaDragged && abs(lastX - pressX) < 4 && abs(lastY - pressY) < 4)
            return;
        if (areaDragged && to == areaTo)
            return;
        areaDragged = true;
        areaTo = to;
        areaProblem = null;
        areaPlan = BuildPlan.init;
        try
            areaPlan = (cast(BuildEditor) listener).buildPreview(areaFrom, areaTo);
        catch (Exception ex)
            areaProblem = ex.msg;
    }

    /// The matrix from a terrain's own axes to the scene, and back.
    private bool terrainFrame(size_t index, out sulfur_mat4d world, out sulfur_mat4d local)
    {
        return index < surfaces.length && entityFrame(surfaces[index].row, world, local);
    }

    private bool entityFrame(size_t row, out sulfur_mat4d world, out sulfur_mat4d local)
    {
        auto reference = row in entities;
        SceneInstanceHandle owner;
        SceneNode node;
        sulfur_mat4d geometry;
        return reference !is null && instance !is null && association.entityNode(*reference, owner, node) &&
            sceneAccess.nativeInstance(owner) is instance &&
            sulfur_scene_instance_get_world_f64(instance, node.value, &world, &geometry) == SULFUR_STATUS_SUCCESS &&
            sulfur_mat4d_inverse(world, &local) == SULFUR_STATUS_SUCCESS;
    }

    private static bool moved(const sulfur_mat4d matrix, const Point point, out Point result)
    {
        sulfur_vec3d value;
        if (sulfur_transform_point_f64(matrix, sulfur_vec3d(point[0], point[1], point[2]), &value) !=
            SULFUR_STATUS_SUCCESS)
            return false;
        result = [value.x, value.y, value.z];
        return true;
    }

    private void terrainPointer(const Point eye, const Point ray)
    {
        sculptHover = false;
        size_t held = drag == Drag.room ? hoveredSurface : size_t.max;
        if (drag != Drag.room)
            hoveredSurface = size_t.max;
        double nearest = double.infinity;
        Point ahead;
        ahead[] = eye[] + ray[];
        foreach (index, ref surface; surfaces)
        {
            sulfur_mat4d world, local;
            Point from, to, direction, hit;
            double t;
            if ((held != size_t.max && index != held) || !terrainFrame(index, world, local) ||
                !moved(local, eye, from) || !moved(local, ahead, to))
                continue;
            direction[] = to[] - from[];
            // The stroke moves over the ground as it was, so that it does not climb what it raises.
            if (!surface.terrain.field.raycast(from, direction, hit, t) || t >= nearest)
                continue;
            nearest = t;
            sculptHover = true;
            sculptCursor = hit;
            hoveredSurface = index;
        }
        if (drag == Drag.room && sculpture !is null && sculptHover)
            sculpture.moveTo(sculptCursor);
    }

    /// A press with a Build tool over the scene.
    private void pressBuild(double x, double y)
    {
        cancelBuild();
        if (brushing() && !palette.length)
        {
            describeBrush();
            return;
        }
        drag = Drag.room;
        roomPointer(x, y);
        if (placing())
        {
            if (!hovering)
            {
                drag = Drag.none;
                return;
            }
            areaFrom = areaTo = brush.anchor(roomCursor);
        }
        else if (sculpting())
        {
            if (!sculptHover)
            {
                drag = Drag.none;
                report(surfaces.length ? "Press on a terrain to sculpt it." : "Place a terrain first. Press M for Place.");
                return;
            }
            try
            {
                sculpture = new SculptStroke(surfaces[hoveredSurface].terrain.field,
                    cast(SculptMode) (build_.mode - 1), build_.radius, build_.strength);
                sculpture.moveTo(sculptCursor);
            }
            catch (Exception ex)
            {
                cancelBuild();
                report(ex.msg);
            }
        }
        redrawOverlay();
    }

    /// Ends a press. Everything it changes is one step to undo.
    private void releaseBuild(double x, double y)
    {
        roomPointer(x, y);
        drag = Drag.none;
        auto editor = cast(BuildEditor) listener;
        auto stroke = brush;
        auto sculpted = sculpture;
        bool dragged = areaDragged;
        auto from = areaFrom, to = areaTo;
        auto problem = areaProblem;
        cancelBuild();
        scope (exit)
        {
            targetsRead = false;
            redrawOverlay();
        }
        if (brushing())
        {
            if (stroke.points.length)
                (cast(RoomEditor) listener).commitRoom(stroke);
        }
        else if (placing())
        {
            if (problem.length)
                report(problem);
            else if (dragged)
                editor.placeBuild(from, to);
            else
                report("Drag over the floor to choose the size.");
        }
        else if (sculpting())
        {
            if (sculpted is null || !sculpted.changed() || hoveredSurface >= surfaces.length)
                return;
            auto surface = surfaces[hoveredSurface];
            surface.terrain.field = sculpted.field;
            editor.sculptTerrain(surface, buildModes(build_.tool)[build_.mode]);
        }
        else if (build_.tool == BuildTool.terrain)
        {
            if (sculptHover && hoveredSurface < surfaces.length)
                editor.pickTerrain(surfaces[hoveredSurface]);
            else
                report("Click a terrain.");
        }
        else if (hovering && hoveredArea < areas.length)
            editor.pickBuild(areas[hoveredArea]);
        else
            report("Click something that was generated.");
    }

    private void drawBuild(sulfur_graphics_target* surface)
    {
        auto good = sulfur_graphics_color(0.2f, 1, 0.85f, 1);
        auto bad = sulfur_graphics_color(1, 0.3f, 0.25f, 1);
        auto door = sulfur_graphics_color(1, 0.75f, 0.2f, 1), window = sulfur_graphics_color(0.45f, 0.7f, 1, 1);
        if (brushing())
        {
            if (!palette.length)
                return;
            foreach (p; brush.points)
                roomOutline(surface, p);
            if (hovering && (!brush.points.length || brush.snap || !brush.alignEdges || brush.mode != RoomMode.paint))
                roomOutline(surface, brush.anchor(roomCursor));
            return;
        }
        void rectangle(Point from, Point to, int up, sulfur_graphics_color color, float thickness)
        {
            int a = alongAxis(up);
            Point second = from, fourth = to;
            second[a] = to[a];
            fourth[a] = from[a];
            to[up] = second[up] = fourth[up] = from[up];
            line(surface, from, second, thickness, color);
            line(surface, second, to, thickness, color);
            line(surface, to, fourth, thickness, color);
            line(surface, fourth, from, thickness, color);
        }
        if (build_.tool == BuildTool.terrain && build_.mode != 0)
        {
            drawTerrainBrush(surface, build_.mode == buildModes(build_.tool).length - 1 ? bad : good);
            return;
        }
        if (!placing())
        {
            if (hovering && hoveredArea < areas.length)
                rectangle(areas[hoveredArea].area.from, areas[hoveredArea].area.to, areas[hoveredArea].area.up,
                    build_.mode == 1 ? good : bad, 3);
            return;
        }
        if (!areaDragged)
        {
            if (hovering)
            {
                auto center = brush.anchor(roomCursor);
                foreach (axis; [alongAxis(brush.normal), acrossAxis(brush.normal)])
                {
                    Point from = center, to = center;
                    from[axis] -= 0.3 * brush.step;
                    to[axis] += 0.3 * brush.step;
                    line(surface, from, to, 3, good);
                }
            }
            return;
        }
        if (build_.tool == BuildTool.wall)
            line(surface, areaFrom, areaTo, 2, areaProblem.length ? bad : good);
        else
            rectangle(areaFrom, areaTo, brush.normal, areaProblem.length ? bad : good, 2);
        foreach (piece; areaPlan.pieces)
        {
            bool isWall = piece.part == "wall", isDoor = piece.part == "door", isWindow = piece.part == "window";
            if (!isWall && !isDoor && !isWindow)
                continue;
            // A wall runs along its first axis, or across it after a quarter turn.
            int axis = piece.rotation[3] > 0.9 ? alongAxis(brush.normal) : acrossAxis(brush.normal);
            Point from = piece.position, to = piece.position;
            from[brush.normal] = to[brush.normal] = piece.position[brush.normal] - areaPlan.definition["height"] / 2;
            from[axis] -= areaPlan.definition["cell"] / 2;
            to[axis] += areaPlan.definition["cell"] / 2;
            auto color = isDoor ? door : isWindow ? window : good;
            line(surface, from, to, isWall ? 2 : 5, color);
            if (areaPlan.pieces.length <= 400)
            {
                Point top = from, end = to;
                top[brush.normal] += areaPlan.definition["height"];
                end[brush.normal] = top[brush.normal];
                line(surface, from, top, 1, color);
                line(surface, top, end, 1, color);
                line(surface, to, end, 1, color);
            }
        }
    }

    /// The brush on the ground, and the heights that the stroke has changed so far.
    private void drawTerrainBrush(sulfur_graphics_target* surface, sulfur_graphics_color color)
    {
        import std.algorithm.comparison : max, min;
        sulfur_mat4d world, local;
        if (hoveredSurface >= surfaces.length || !terrainFrame(hoveredSurface, world, local))
            return;
        const field = sculpture is null ? surfaces[hoveredSurface].terrain.field : sculpture.field;
        void connect(const Point from, const Point to, float thickness, sulfur_graphics_color tint)
        {
            Point a, b;
            if (moved(world, from, a) && moved(world, to, b))
                line(surface, a, b, thickness, tint);
        }
        if (sculpture !is null && sculpture.changed())
        {
            auto mesh = sulfur_graphics_color(1, 0.75f, 0.2f, 0.8f);
            int wide = sculpture.lastColumn - sculpture.firstColumn, deep = sculpture.lastRow - sculpture.firstRow;
            int step = max(1, (max(wide, deep) + 47) / 48);
            for (int row = sculpture.firstRow; row <= sculpture.lastRow; row += step)
                for (int column = sculpture.firstColumn; column <= sculpture.lastColumn; column += step)
                {
                    auto corner = field.vertex(column, row);
                    if (column + step < field.columns)
                        connect(corner, field.vertex(column + step, row), 1, mesh);
                    if (row + step < field.rows)
                        connect(corner, field.vertex(column, row + step), 1, mesh);
                }
        }
        if (!sculptHover && sculpture is null)
            return;
        if (!sculpting())
        {
            // The whole terrain is what a click takes.
            foreach (row; [0, field.rows - 1])
                foreach (column; 1 .. field.columns)
                    connect(field.vertex(column - 1, row), field.vertex(column, row), 3, color);
            foreach (column; [0, field.columns - 1])
                foreach (row; 1 .. field.rows)
                    connect(field.vertex(column, row - 1), field.vertex(column, row), 3, color);
            return;
        }
        Point last;
        bool known;
        foreach (index; 0 .. 49)
        {
            Point at = sculptCursor;
            at[field.columnAxis] += build_.radius * cos(index * PI / 24);
            at[field.rowAxis] += build_.radius * sin(index * PI / 24);
            double height;
            bool inside = field.heightAt(at, height);
            at[field.up] = height;
            if (inside && known)
                connect(last, at, 2, color);
            known = inside;
            last = at;
        }
    }

    private void drawBuildBand(sulfur_graphics_target* surface)
    {
        alias Color = sulfur_graphics_color;
        import std.algorithm.comparison : max;
        float width = cast(float)bounds.width - 16;
        if (width <= 0)
            return;
        cast(void) sulfur_graphics_fill_rect(surface, 8, 8, width, 64, Color(0.05f,0.07f,0.1f,0.96f));
        if (brushing() && palette.length)
            loadThumb();
        else
            releaseThumb();
        foreach (i, thumb; thumbnails)
        {
            size_t index = firstPiece + i;
            float left = 12 + 60 * cast(float)i;
            auto accent = index == piece ? Color(0.3f,1,0.85f,1) : Color(0.55f,0.62f,0.72f,1);
            cast(void) sulfur_graphics_fill_rect(surface, left, 12, 56, 56, accent);
            cast(void) sulfur_graphics_fill_rect(surface, left+2, 14, 52, 52, Color(0.09f,0.12f,0.17f,1));
            if (thumb.texture !is null && imageQuad !is null)
                drawRegion(surface, thumb.texture, thumb.region, left+3, 15, 50, 50);
            else
            {
                // No sidecar image: show the reference footprint on the active plane.
                auto size = palette[index].size;
                double a = size[(brush.normal + 1) % 3], b = size[(brush.normal + 2) % 3];
                float w = max(2f, cast(float)(a / max(a,b) * 38));
                float h = max(2f, cast(float)(b / max(a,b) * 30));
                cast(void) sulfur_graphics_fill_rect(surface, left+28-w/2, 32-h/2, w, h, accent);
                cast(void) sulfur_graphics_draw_text(surface, baseName(palette[index].scene).toStringz,
                    left+4, 61, 10, 48, Color(1,1,1,1));
            }
        }
        float x = 16 + 60 * cast(float)thumbnails.length;
        if (width <= x)
            return;
        auto caption = buildCaption();
        cast(void) sulfur_graphics_draw_text(surface, caption[0].toStringz, x, 27, 13, width-x, Color(1,1,1,1));
        cast(void) sulfur_graphics_draw_text(surface, caption[1].toStringz, x, 46, 12, width-x,
            areaProblem.length ? Color(1,0.55f,0.45f,1) : Color(0.3f,1,0.85f,1));
        cast(void) sulfur_graphics_draw_text(surface, buildKeys().toStringz, x, 63, 11, width-x,
            Color(0.82f,0.85f,0.9f,1));
    }

    private RoomPiece[] palette;
    private struct RoomThumbnail
    {
        sulfur_graphics_texture* texture;
        sulfur_graphics_image_region region;
    }

    // Only retain the visible page, even for large scene libraries.
    private RoomThumbnail[] thumbnails;
    private size_t firstPiece;

    private void releaseThumb()
    {
        foreach (thumb; thumbnails)
            if (thumb.texture !is null)
                sulfur_graphics_texture_release(thumb.texture);
        thumbnails = null;
    }

    private void loadThumb()
    {
        import std.algorithm.comparison : min, max;
        size_t slots = cast(size_t)max(1.0, min(6.0, (cast(double)bounds.width - 320) / 60));
        size_t first = piece / slots * slots;
        size_t count = min(slots, palette.length - first);
        if (firstPiece == first && thumbnails.length == count)
            return;
        releaseThumb();
        firstPiece = first;
        thumbnails.length = count;
        foreach (i, ref thumb; thumbnails)
        {
            auto path = palette[first + i].thumbnail;
            if (!exists(path) || !ensureImageQuad())
                continue;
            sulfur_image* image;
            if (sulfur_image_load_file(path.toStringz, null, &image) != SULFUR_STATUS_SUCCESS)
                continue;
            scope(exit) sulfur_image_destroy(image);
            sulfur_image_information info;
            if (sulfur_image_get_information(image, &info) == SULFUR_STATUS_SUCCESS &&
                sulfur_graphics_texture_create_from_image(graphicsAccess.nativeGraphics(), image,
                    &thumb.texture) == SULFUR_STATUS_SUCCESS)
                thumb.region = sulfur_graphics_image_region(0, 0, info.width, info.height);
        }
    }

    private void selectRoomPiece(size_t index)
    {
        piece = index;
        brush.scene = palette[piece].scene;
        brush.size = palette[piece].size;
        brush.collision = palette[piece].collision;
        loadThumb();
        hovering = false;
        redrawOverlay();
        describeBrush();
    }

    private void roomOutline(sulfur_graphics_target* surface, Point center)
    {
        int a = (brush.normal + 1) % 3, b = (brush.normal + 2) % 3;
        auto color = brush.mode == RoomMode.erase ? sulfur_graphics_color(1,0.2f,0.2f,1) :
            sulfur_graphics_color(0.2f,1,0.85f,1);
        auto size = brush.extent();
        Point[4] corners;
        foreach (i, ref p; corners)
        {
            p = center;
            p[a] += (i == 0 || i == 3 ? -0.5 : 0.5) * size[a];
            p[b] += (i < 2 ? -0.5 : 0.5) * size[b];
        }
        foreach (i, p; corners)
            line(surface, p, corners[(i+1)%4], 2, color);
        Point tip = center;
        tip[brush.turns % 2 ? b : a] += (brush.turns < 2 ? 0.5 : -0.5) * size[brush.turns % 2 ? b : a];
        line(surface, center, tip, 4, color);
    }

    void setTool(GizmoTool tool)
    {
        if (roomActive)
        {
            closeBuild();
            if (auto editor = cast(BuildEditor) listener)
                editor.buildChanged(build_);
        }
        this.tool = tool;
        redrawOverlay();
    }

    void setSnapping(SnapSettings settings)
    {
        if (settings.grid != snapping.grid)
            lentGrid = false;
        snapping = settings;
        useSnapping();
    }

    void load(const ProjectComposition composition, size_t row)
    {
        unload();
        if (!available() || row >= composition.nodes.length ||
            composition.nodes[row].kind != CompositionNodeKind.domain)
            return;
        if (roomActive && loadedKey != composition.sourceRoot ~ "\n" ~ composition.nodes[row].domainIdentifier)
            setTool(tool);
        targetsRead = false;
        domainRow = row;
        loadedKey = composition.sourceRoot ~ "\n" ~ composition.nodes[row].domainIdentifier;
        source.setSourceRoot(composition.sourceRoot);
        DomainConfig config;
        config.identifier = viewDomainIdentifier;
        config.name = composition.nodes[row].name;
        config.description = "The Domain Modeler's view of " ~ composition.nodes[row].domainIdentifier ~ ".";
        if (context.domains().create(config, domain) != DomainStatus.success || domain is null)
        {
            report("Could not create a view of " ~ config.name ~ ".");
            domain = null;
            return;
        }
        cast(void) domain.start();
        string[] problems;
        bool hostShown;
        foreach (prefabRow, node; composition.nodes)
        {
            if (node.kind != CompositionNodeKind.prefab || node.parent != row || node.prefabPath.length == 0)
                continue;
            Prefab prefab;
            string error;
            if (!readPresentedPrefab(node.prefabPath, prefab, error))
            {
                problems ~= error;
                continue;
            }
            PrefabInstantiationResult result;
            PrefabStatus status = context.prefabs().instantiateDefinition(domain, prefab,
                PrefabInstantiationOptions.init, result);
            if (status != PrefabStatus.success)
            {
                problems ~= "Could not place prefab " ~ node.name ~ ": " ~ status.to!string ~
                    (result.failedEntity.length != 0 ? " at entity " ~ result.failedEntity : "") ~
                    (result.failedSubject.length != 0 ? " (" ~ result.failedSubject ~ ")" : "") ~ ".";
                continue;
            }
            foreach (entityRow, entity; composition.nodes)
            {
                if (entity.kind != CompositionNodeKind.entity || entity.parent != prefabRow)
                    continue;
                auto reference = entity.localId in result.byLocalId;
                if (reference is null)
                    continue;
                entities[entityRow] = *reference;
                nodesByEntity[reference.entityIdentifier] = entityRow;
                EntityTransform transform;
                transform.translation = entity.translation;
                transform.rotation = entity.rotation;
                transform.scale = entity.scale;
                transforms[entityRow] = transform;
                names[entityRow] = entity.name;
                size_t collider;
                // A collider with a resource has a shape of its own that handles cannot change.
                if (entityComponent(composition, entityRow, physicsColliderComponentType, collider) &&
                    !text(composition.nodes[collider].properties, "resource").length)
                    colliders[entityRow] = readViewportCollider(composition.nodes[collider].properties);
                // The scene the game shows comes first, so both show the same one.
                if (!hasHost || (!hostShown && sceneShown(composition, entityRow)))
                {
                    foreach (component; composition.nodes)
                    {
                        if (component.kind == CompositionNodeKind.component && component.parent == entityRow &&
                            component.name == "bluelava.scene.instance")
                        {
                            host = *reference;
                            hasHost = true;
                            hostShown = sceneShown(composition, entityRow);
                            hostScene = text(component.properties, "scene");
                        }
                    }
                }
            }
        }
        hostSceneTime = source.modified(hostScene);
        foreach (index, line; problems)
            problem ~= (index == 0 ? "" : "\n") ~ line;
        if (!hasHost)
            report(problem.length != 0 ? problem :
                composition.nodes[row].name ~ " has no scene to show.");
        else
            report("Loading " ~ composition.nodes[row].name ~ "…" ~ (problem.length != 0 ? "\n" ~ problem : ""));
    }

    /// Whether the viewport's pane has the keyboard, and whether the next pane takes it over. Every edit replaces
    /// the pane, and its keys would otherwise stop until the next click.
    private bool focused, focusNext;

    private void takeFocus()
    {
        auto windows = cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
        auto native = overlay.isValid() ? graphicsAccess.nativePane(overlay) : null;
        sulfur_pane* root;
        if (windows is null || native is null || editingText(ui) ||
            sulfur_window_get_default_pane(windows.nativeWindow(), &root) != SULFUR_STATUS_SUCCESS)
            return;
        cast(void) sulfur_pane_focus_input(root, native);
    }

    private void releasePresentation()
    {
        focusNext = focusNext || focused;
        focused = false;
        drag = Drag.none;
        if (presented.isValid())
            cast(void) presentation.destroyPresentation(presented);
        presented = ScenePresentationHandle.init;
        sceneSurface = GraphicsHandle.init;
        if (overlay.isValid())
            cast(void) graphics.destroy(overlay);
        overlay = GraphicsHandle.init;
        grid.release();
        panesVisible = false;
        instance = null;
        viewpoint = uint.max;
        shownCamera = uint.max;
        presentedInstance = SceneInstanceHandle.init;
        cameraPending = false;
    }

    void unload()
    {
        releaseThumb();
        stopCues();
        posed = null;
        closeSprites();
        closeTiles();
        stopParticles();
        stopPreview();
        previewing = previewVisual = false;
        releasePresentation();
        if (domain !is null)
            cast(void) context.domains().destroy(viewDomainIdentifier);
        domain = null;
        domainRow = size_t.max;
        entities = null;
        nodesByEntity = null;
        transforms = null;
        names = null;
        colliders = null;
        hasHost = false;
        hostScene = null;
        selected = size_t.max;
        selection = null;
        poses = null;
        problem = null;
    }

    void select(size_t node, size_t[] rows = null)
    {
        selection = null;
        foreach (row; rows.length ? rows : [node])
            if (row in transforms)
                selection ~= row;
        selected = (node in entities) is null ? size_t.max : node;
        redrawOverlay();
    }

    void setTransform(size_t node, EntityTransform transform)
    {
        if ((node in entities) is null)
            return;
        transforms[node] = transform;
        applyTransform(node);
    }

    void setName(size_t node, string name)
    {
        names[node] = name;
        shownCamera = uint.max;
        updateGameCamera();
    }

    void showGameFrame(GameFrame frame)
    {
        gameFrame = frame;
        drag = Drag.none;
        updateGameCamera();
        updatePanes();
        redrawOverlay();
    }

    /// True while the viewport shows what the game's camera sees rather than the editor view.
    private bool showsGame()
    {
        return gameFrame.shown() && !previewing;
    }

    private PaneBounds gameBounds()
    {
        auto area = fitGameFrame(gameFrame, bounds.width, bounds.height);
        return PaneBounds(bounds.x + area.x, bounds.y + area.y, area.width, area.height);
    }

    /// Draws the scene through the viewpoint it binds, as the Player does, or through the editor camera.
    private void updateGameCamera()
    {
        if (!presented.isValid() || instance is null)
            return;
        uint camera = viewpoint;
        if (showsGame())
        {
            uint bound = sulfur_scene_instance_binding(instance,
                sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_VIEWPOINT).occurrence;
            if (bound != uint.max)
                camera = bound;
            // Viewpoint-dependent content, such as billboards, is evaluated for the game's window shape.
            if (auto document = cast(SulfurSceneDocumentAccess) sceneAccess)
                cast(void) document.setDocumentViewport(presentedInstance, gameFrame.width, gameFrame.height);
        }
        if (camera == shownCamera)
            return;
        ScenePresentationFailure failure;
        if (presentation.selectCamera(presented, SceneNode(camera), failure) != ScenePresentationStatus.success)
        {
            report("Could not show the game camera: " ~ failure.describe());
            return;
        }
        shownCamera = camera;
        gameCameraName = cameraName(camera);
        redrawOverlay();
    }

    /// The game's camera is part of its scene file, which authors edit in other programs. Returns true when
    /// a changed file was loaded again.
    private bool reloadChangedScene()
    {
        if (!showsGame() || hostScene.length == 0 || listener is null ||
            MonoTime.currTime - hostSceneChecked < 500.msecs)
            return false;
        hostSceneChecked = MonoTime.currTime;
        if (source.modified(hostScene) == hostSceneTime)
            return false;
        refreshResources([hostScene]);
        listener.viewportCommand(ViewportCommand.reloadScene);
        return true;
    }

    /// The name of the camera's entity, or the name the scene gives a camera of its own. Without one, a
    /// scene is seen through a default view.
    private string cameraName(uint camera)
    {
        if (camera == viewpoint)
            return noGameCamera;
        EntityReference entity;
        if (association.nodeEntity(presentedInstance, SceneNode(camera), entity) && entity != host)
        {
            if (auto row = entity.entityIdentifier in nodesByEntity)
                return names[*row];
        }
        uint index = uint.max;
        const asset = sulfur_scene_instance_get_asset(instance);
        if (sulfur_scene_instance_get_associations(instance, camera, null, &index, null) != SULFUR_STATUS_SUCCESS ||
            index >= asset.camera_count)
            return "unnamed";
        if (asset.cameras[index].frame_on_bind)
            return "default view, fits every object";
        string authored = asset.cameras[index].name is null ? null : asset.cameras[index].name.fromStringz.idup;
        return authored.length != 0 ? authored : "unnamed";
    }

    string meshStatus(size_t entity)
    {
        auto reference = entity in entities;
        return reference is null || sceneAccess is null ? null : sceneAccess.meshStatus(*reference);
    }

    void frameSelection()
    {
        if (instance is null)
            return;
        double[3] center;
        double radius;
        if (!selectionBounds(center, radius) && !sceneBounds(center, radius))
            return;
        target = center;
        distance = frameDistance(radius);
        applyCamera();
    }

    // --- Selected entity preview ---

    private bool previewing, previewVisual, showPreviewGrid, rebuildAfterPreview, playingClip;
    private double[3] savedTarget;
    private double savedDistance, savedYaw, savedPitch;
    private uint[] surroundingMeshes, previewMeshes;
    private SceneInstanceHandle previewInstance;
    private AudioCapability audio;
    private SoundHandle voice;
    private float sourceGain;
    private bool changedMaterial;

    bool beginPreview(out string[] clips, out string[] parts)
    {
        if (previewing)
            return false;
        savedTarget = target;
        savedDistance = distance;
        savedYaw = yaw;
        savedPitch = pitch;
        drag = Drag.none;
        previewing = true;
        previewVisual = false;
        showPreviewGrid = rebuildAfterPreview = changedMaterial = false;
        previewMeshes = surroundingMeshes = null;
        if ((selected in entities) is null)
            return false;
        auto reference = entities[selected];
        SceneInstanceHandle owner;
        SceneNode node;
        bool placed = association.entityNode(reference, owner, node);
        if (!placed)
            owner = association.entityInstance(reference);
        if (!owner.isValid())
            return false;
        if (sceneAccess.nativeInstance(owner) !is instance)
        {
            // A domain can contain more than the one instance shown by the Modeler.
            rebuildAfterPreview = true;
            releasePresentation();
            present(owner);
        }
        if (instance is null || !presented.isValid())
            return false;
        clips = sceneAccess.animationNames(reference);
        previewVisual = true;
        previewInstance = owner;
        auto asset = sulfur_scene_instance_get_asset(instance);
        foreach (uint i; 0 .. asset.node_count)
        {
            if (!sulfur_scene_occurrence_exists(asset, i))
                continue;
            auto mesh = sulfur_scene_node_mesh(instance, i);
            sulfur_scene_occurrence_state state;
            if (mesh is null ||
                sulfur_scene_instance_get_occurrence_state(instance, i, &state) != SULFUR_STATUS_SUCCESS ||
                state.hidden)
                continue;
            if (!placed || below(i, node.value))
            {
                previewMeshes ~= i;
                string name = mesh.name is null ? null : mesh.name.fromStringz.idup;
                parts ~= name.length ? name : "Mesh " ~ previewMeshes.length.to!string;
            }
            else if (!below(node.value, i))
                surroundingMeshes ~= i;
        }
        frameSelection();
        previewOptions(true, false, true);
        return true;
    }

    private bool below(uint occurrence, uint root)
    {
        for (uint i = occurrence; i != uint.max; i = sulfur_scene_instance_parent(instance, i))
            if (i == root)
                return true;
        return false;
    }

    void showPreviewPart(size_t part, bool visible)
    {
        if (previewVisual && part < previewMeshes.length)
        {
            cast(void) sulfur_scene_instance_set_hidden(instance, previewMeshes[part], !visible);
            applyCamera();
        }
    }

    void previewOptions(bool isolate, bool grid, bool sound)
    {
        if (voice.value)
            cast(void) audio.setGain(voice, sound ? sourceGain : 0);
        if (!previewVisual)
            return;
        showPreviewGrid = grid;
        foreach (mesh; surroundingMeshes)
            cast(void) sulfur_scene_instance_set_hidden(instance, mesh, isolate);
        applyCamera();
    }

    private bool emittingPreview, pausedPreview;
    private EntityReference emittingEntity;

    private void stopParticles()
    {
        if (!emittingPreview) return;
        SceneFailure ignored;
        if (association.destroyParticles(emittingEntity, ignored) != SceneStatus.success)
            cast(void) domain.components().remove!SceneParticlesComponent(emittingEntity);
        emittingPreview = pausedPreview = false;
        if (source.particleId.length)
        {
            refreshResources(["content://" ~ source.particleId]);
            source.particleId = source.particleDocument = null;
        }
        cast(void) context.requestRender();
    }

    string particles(ParticleAction action, ParticleEffect effect)
    {
        import bluelava.core.types : TypeRegistrationStatus;
        if (action == ParticleAction.stop)
        {
            stopParticles();
            return null;
        }
        if (!previewVisual || domain is null || !(selected in entities))
            return "Select an entity with a scene representation.";
        import bluelava.core.prefab_model : coerceUntypedNumeric;
        import bluelava.core.types : TypeDescriptor;
        TypeDescriptor descriptor;
        if (!context.types().lookup(emitterType, descriptor)) return "Particle emitters are unavailable.";
        SceneParticlesComponent component;
        foreach (key, value; effect.properties.object)
        {
            PrefabPropertyValue property;
            property.identifier = key;
            property.value = propertyValue(value);
            property.untypedNumeric = true;
            if (context.types().setProperty(emitterType, &component, key, coerceUntypedNumeric(property, descriptor)) !=
                TypeRegistrationStatus.success) return "Invalid particle property: " ~ key;
        }
        component.emitting = true;
        component.paused = action == ParticleAction.pause || (action == ParticleAction.change && pausedPreview);
        auto entity = entities[selected];
        auto pool = domain.components();
        if (emittingPreview)
        {
            auto current = pool.get!SceneParticlesComponent(emittingEntity);
            if (action == ParticleAction.restart || current is null || current.meshScene != component.meshScene)
                stopParticles();
        }
        if (!emittingPreview)
        {
            string quad = effect.billboard();
            if (quad.length)
            {
                source.particleId = component.meshScene["content://".length .. $];
                source.particleDocument = quad;
                refreshResources([component.meshScene]);
            }
            if (pool.attach(entity, component) != ComponentStatus.success)
            {
                source.particleId = source.particleDocument = null;
                return "Could not attach the preview emitter.";
            }
            emittingEntity = entity;
            emittingPreview = true;
        }
        else if (pool.set(entity, component) != ComponentStatus.success)
            return "Could not update the preview emitter.";
        pausedPreview = component.paused;
        cast(void) context.requestRender();
        return null;
    }

    private immutable(ubyte)[][string] previewPrograms;
    private string previewTexture;
    private SysTime previewTimestamp;
    private immutable(ubyte)[] previewPixels;

    size_t previewSectionCount()
    {
        size_t maximum;
        foreach (index; previewMeshes)
        {
            auto mesh = sulfur_scene_node_mesh(instance, index);
            if (mesh !is null && mesh.geometry.section_count > maximum)
                maximum = mesh.geometry.section_count;
        }
        return maximum;
    }

    string previewMaterial(const(PreviewMaterial)* material)
    {
        import bluelava.modules.scene.presentation_sulfur_provider : SulfurScenePresentationModule;
        import bluelava.modules.scene.sulfur_provider : SulfurSceneModule;
        import bluelava.modules.scene.entity_api : SceneMaterialComponent;
        import bluelava.cooking.cooker : ContentCooker;
        if (!previewVisual || !previewMeshes.length)
            return "This entity has no mesh surfaces.";
        int section = material is null ? -1 : material.section;
        bool exists;
        foreach (index; previewMeshes)
        {
            auto mesh = sulfur_scene_node_mesh(instance, index);
            if (mesh !is null && (section < 0 || section < mesh.geometry.section_count)) exists = true;
        }
        if (!exists) return "No mesh has that section.";
        immutable(ubyte)[] code, pixels;
        float[4] parameters = 0;
        if (material !is null && material.output != SurfaceOutput.pbr)
        {
            auto fragment = material.fragment();
            if (auto compiled = fragment in previewPrograms) code = *compiled;
            else
            {
                string error;
                if (!ContentCooker.previewFragment(fragment, code, error))
                    return "Fragment output: " ~ error;
                previewPrograms[fragment] = code;
            }
            if (material.texture.length)
            {
                auto id = ResourceId(material.texture["content://".length .. $]);
                if (!source.exists(id)) return "Texture input not found: " ~ material.texture;
                auto modified = source.modified(material.texture);
                if (material.texture != previewTexture || modified != previewTimestamp)
                {
                    previewPixels = source.retrieve(id).bytes;
                    previewTimestamp = modified;
                    previewTexture = material.texture;
                }
                pixels = previewPixels;
                if (!pixels.length) return "Empty texture input.";
            }
            parameters = [material.color[0], material.color[1], material.color[2], material.gain];
        }
        auto provider = cast(SulfurScenePresentationModule) presentation;
        if (provider is null || !provider.previewFragment(presented, previewMeshes, section, code, pixels, parameters))
            return "Could not bind the fragment output. Check the texture and shader support.";
        bool failed;
        foreach (index; previewMeshes)
        {
            auto mesh = sulfur_scene_node_mesh(instance, index);
            if (mesh is null) continue;
            foreach (uint i; 0 .. mesh.geometry.section_count)
            {
                if (changedMaterial)
                    sulfur_scene_instance_set_occurrence_material(instance, index, i, null);
                if (material is null || code.length || (section >= 0 && section != i)) continue;
                auto color = SceneMaterialComponent(material.color[0], material.color[1], material.color[2]);
                if (SulfurSceneModule.colorSection(instance, index, i, color, material.roughness,
                    material.metallic) != SULFUR_STATUS_SUCCESS) failed = true;
            }
        }
        if (material is null) sceneAccess.restoreMaterials(previewInstance);
        changedMaterial = material !is null || failed;
        applyCamera();
        if (failed) return "Some surfaces could not be changed.";
        return null;
    }

    string playPreview(string clip, bool loop, PreviewAudio source)
    {
        stopPreview();
        if (!previewing)
            return "No entity to preview.";
        if (clip.length)
        {
            SceneFailure failure;
            if (association.playAnimation(entities[selected], clip, loop, failure) != SceneStatus.success)
                return failure.describe();
            playingClip = rebuildAfterPreview = true;
        }
        if (source.resource.length)
        {
            sourceGain = source.gain;
            // Source identifiers can be reused across projects and files can change between auditions.
            refreshResources([source.resource]);
            audio = cast(AudioCapability) context.modules().capabilityProvider(audioCapability);
            if (audio is null || audio.createUiSound(source.resource, voice) != AudioStatus.success ||
                audio.setGain(voice, source.gain) != AudioStatus.success ||
                audio.setPitch(voice, source.pitch) != AudioStatus.success ||
                audio.setLooping(voice, loop) != AudioStatus.success || audio.play(voice) != AudioStatus.success)
            {
                stopSound();
                return "Unable to play " ~ source.resource ~ ". Check the source and audio output.";
            }
        }
        if (!clip.length && !source.resource.length)
            return "Enable Sound to hear this entity.";
        return "Playing " ~ (clip.length ? clip : source.resource) ~ (loop ? " on repeat." : ".");
    }

    private void stopSound()
    {
        if (voice.value)
        {
            cast(void) audio.stop(voice);
            cast(void) audio.destroySound(voice);
            voice = SoundHandle.init;
        }
    }

    void stopPreview()
    {
        stopSound();
        if (playingClip)
        {
            SceneFailure ignored;
            cast(void) association.stopAnimation(entities[selected], ignored);
            playingClip = false;
        }
    }

    void endPreview(const ProjectComposition composition)
    {
        if (!previewing)
            return;
        stopParticles();
        stopPreview();
        target = savedTarget;
        distance = savedDistance;
        yaw = savedYaw;
        pitch = savedPitch;
        if (previewVisual && !rebuildAfterPreview)
        {
            foreach (mesh; previewMeshes)
                cast(void) sulfur_scene_instance_set_hidden(instance, mesh, false);
            previewOptions(false, true, false);
            if (changedMaterial)
                previewMaterial(null);
        }
        previewTexture = null;
        previewPixels = null;
        previewing = previewVisual = false;
        previewMeshes = surroundingMeshes = null;
        if (rebuildAfterPreview)
        {
            // A stopped mounted animation can leave the last sampled pose in the instance.
            auto row = selected;
            auto rows = selection;
            load(composition, domainRow);
            select(row, rows);
        }
        applyCamera();
    }

    // --- Loading and presentation ---

    /// Reads a prefab file keeping only the components the viewport presents. Transforms take
    /// gameplay authority, so the authored values place every entity.
    private static bool readPresentedPrefab(string path, out Prefab prefab, out string error)
    {
        JSONValue root;
        try
        {
            root = parseJSON(cast(string) read(path));
        }
        catch (Exception ex)
        {
            error = "Could not read " ~ path ~ ": " ~ ex.msg;
            return false;
        }
        if (root.type != JSONType.object)
        {
            error = "Expected a JSON object in " ~ path ~ ".";
            return false;
        }
        prefab.identifier = text(root, "identifier");
        auto entities = "entities" in root;
        if (entities is null || entities.type != JSONType.array)
            return true;
        foreach (JSONValue entityValue; entities.array)
        {
            if (entityValue.type != JSONType.object)
                continue;
            PrefabEntityTemplate entity;
            entity.localId = text(entityValue, "localId", "root");
            entity.name = text(entityValue, "name", entity.localId);
            if (auto components = "components" in entityValue)
            {
                if (components.type == JSONType.array)
                {
                    foreach (JSONValue componentValue; components.array)
                    {
                        if (componentValue.type != JSONType.object)
                            continue;
                        PrefabComponentTemplate component;
                        component.typeIdentifier = text(componentValue, "typeIdentifier");
                        if (!presentedComponents.canFind(component.typeIdentifier))
                            continue;
                        bool transform = component.typeIdentifier == "bluelava.scene.transform";
                        if (auto properties = "properties" in componentValue)
                        {
                            if (properties.type == JSONType.object)
                            {
                                foreach (key, value; properties.object)
                                {
                                    if (transform && key == "authority")
                                        continue;
                                    PrefabPropertyValue property;
                                    property.identifier = key;
                                    property.value = propertyValue(value);
                                    property.untypedNumeric = value.type == JSONType.integer ||
                                        value.type == JSONType.uinteger || value.type == JSONType.float_;
                                    component.properties ~= property;
                                }
                            }
                        }
                        if (transform)
                        {
                            PrefabPropertyValue authority;
                            authority.identifier = "authority";
                            authority.value.kind = PropertyValueKind.string;
                            authority.value.stringValue = "gameplay";
                            component.properties ~= authority;
                        }
                        entity.components ~= component;
                    }
                }
            }
            if (auto relationships = "relationships" in entityValue)
            {
                if (relationships.type == JSONType.array)
                {
                    foreach (JSONValue relationship; relationships.array)
                    {
                        if (relationship.type == JSONType.object)
                            entity.relationships ~= PrefabRelationshipTemplate(text(relationship, "name"),
                                text(relationship, "targetLocalId"));
                    }
                }
            }
            prefab.entities ~= entity;
        }
        return true;
    }

    private static string text(JSONValue root, string key, string fallback = null)
    {
        auto value = key in root;
        return value !is null && value.type == JSONType.string ? value.str : fallback;
    }

    private static PropertyValue propertyValue(JSONValue value)
    {
        PropertyValue result;
        final switch (value.type)
        {
            case JSONType.true_, JSONType.false_:
                result.kind = PropertyValueKind.boolean;
                result.booleanValue = value.type == JSONType.true_;
                break;
            case JSONType.integer:
                result.kind = PropertyValueKind.signedInteger;
                result.signedValue = value.integer;
                break;
            case JSONType.uinteger:
                result.kind = PropertyValueKind.unsignedInteger;
                result.unsignedValue = value.uinteger;
                break;
            case JSONType.float_:
                result.kind = PropertyValueKind.floatingPoint;
                result.floatingValue = value.floating;
                break;
            case JSONType.string:
                result.kind = PropertyValueKind.string;
                result.stringValue = value.str;
                break;
            case JSONType.array:
                result.kind = PropertyValueKind.array;
                PropertyValue[] items;
                foreach (item; value.array)
                    items ~= propertyValue(item);
                result.arrayValue = cast(immutable) items;
                break;
            case JSONType.object:
                result.kind = PropertyValueKind.map;
                PropertyMapEntry[] entries;
                foreach (key, item; value.object)
                    entries ~= PropertyMapEntry(key, propertyValue(item));
                result.mapValue = cast(immutable) entries;
                break;
            case JSONType.null_:
                result.kind = PropertyValueKind.unsupported;
                break;
        }
        return result;
    }

    private static extern(C) sulfur_status onFrame(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick,
        void* user)
    {
        try
        {
            (cast(SulfurDomainViewport) user).update();
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    // The painter also works before the first domain has been created.
    private GraphicsHandle tilePane;
    private sulfur_graphics_geometry* imageQuad;
    private sulfur_graphics_texture* atlasTexture;
    private TileMap tiles;
    private bool delegate() saveTiles;
    private void delegate() tileSettings;
    private TileView tileView;
    private int cursor = -1, previousCell = -1, paletteOffset, firstTab;
    private bool painting, panning, savePending, cancelPending, settingsPending;
    private double panX, panY;
    private PaneBounds tileBounds;

    private bool ensureImageQuad()
    {
        if (imageQuad !is null)
        {
            return true;
        }
        sulfur_graphics_context* native = graphicsAccess is null ? null : graphicsAccess.nativeGraphics();
        if (native is null)
        {
            return false;
        }
        immutable float[8] corners = [0, 0, 1, 0, 1, 1, 0, 1];
        immutable uint[6] indices = [0, 1, 2, 0, 2, 3];
        sulfur_graphics_geometry_description quad;
        quad.positions = corners.ptr;
        quad.position_components = 2;
        quad.vertex_count = 4;
        quad.texcoords = corners.ptr;
        quad.indices = indices.ptr;
        quad.index_count = 6;
        quad.topology = SULFUR_GRAPHICS_TRIANGLES;
        return sulfur_graphics_geometry_create(native, &quad, &imageQuad) == SULFUR_STATUS_SUCCESS;
    }

    private GraphicsHandle spritePane;
    private SpriteBook book;
    private sulfur_graphics_texture*[] spriteTextures;
    private PaneBounds spriteBounds;
    private bool spriteVisible, wasPlaying, scrubbing;
    private MonoTime started;
    /// A hash of what the sprite pane last drew.
    private size_t spritesShown;
    private int sourceOffset;

    bool displaySprites(SpriteBook next, string[] paths)
    {
        if (!available() || !ensureImageQuad())
            return false;
        closeSprites();
        scope (failure) closeSprites();
        foreach (path; paths)
        {
            sulfur_image* image;
            if (sulfur_image_load_file(path.toStringz, null, &image) != SULFUR_STATUS_SUCCESS)
            {
                closeSprites();
                return false;
            }
            scope (exit) sulfur_image_destroy(image);
            sulfur_graphics_texture* texture;
            if (sulfur_graphics_texture_create_from_image(graphicsAccess.nativeGraphics(), image,
                &texture) != SULFUR_STATUS_SUCCESS)
            {
                closeSprites();
                return false;
            }
            spriteTextures ~= texture;
        }
        PaneDescription pane;
        pane.stackingOrder = overlayStackingOrder + 2;
        pane.bounds = PaneBounds(0, 0, 1, 1);
        pane.visible = false;
        pane.buffered = false;
        spritePane = graphics.createPane(pane, &drawSprites);
        auto native = spritePane.isValid() ? graphicsAccess.nativePane(spritePane) : null;
        if (native is null || sulfur_pane_set_input_handler(native, &spriteInput, cast(void*)this) != SULFUR_STATUS_SUCCESS)
        {
            closeSprites();
            return false;
        }
        book = next;
        sourceOffset = 0;
        spritesShown = 0;
        return true;
    }

    void closeSprites()
    {
        if (spritePane.isValid())
            cast(void) graphics.destroy(spritePane);
        spritePane = GraphicsHandle.init;
        foreach (texture; spriteTextures)
            sulfur_graphics_texture_release(texture);
        spriteTextures = null;
        book = null;
        wasPlaying = scrubbing = false;
        spriteBounds = PaneBounds.init;
    }

    void showSprites(bool visible)
    {
        spriteVisible = visible;
        if (spritePane.isValid())
            cast(void) graphics.setPaneVisible(spritePane, visible);
    }

    private void updateSprites()
    {
        if (book is null || !spriteVisible)
            return;
        double x,y,w,h;
        if (geometry.controlBounds(ui.findControl(spriteSurface),x,y,w,h) != UiStatus.success || w < 1 || h < 1)
            return;
        auto bounds = PaneBounds(cast(int)x, cast(int)y, cast(uint)w, cast(uint)h);
        if (bounds != spriteBounds)
        {
            spriteBounds = bounds;
            cast(void) graphics.setPaneBounds(spritePane, bounds);
            cast(void) graphics.setPaneVisible(spritePane, true);
        }
        if (book.playing && book.clip.frames.length)
        {
            import core.time : dur;
            if (!wasPlaying)
            {
                if (book.cursor + 1 == book.clip.frames.length)
                    book.cursor = 0;
                started = MonoTime.currTime - dur!"msecs"(book.cursor * book.clip.milliseconds);
            }
            long elapsed = (MonoTime.currTime - started).total!"msecs";
            book.cursor = book.clip.frameAt(elapsed);
            if (!book.clip.loop && elapsed >= book.clip.frames.length * book.clip.milliseconds)
                book.playing = false;
        }
        wasPlaying = book.playing;
        size_t shown = hashOf(book.clip.frames, hashOf(book.cursor, hashOf(book.playing, hashOf(sourceOffset,
            hashOf(book.rows, hashOf(book.columns, hashOf(book.originX, hashOf(book.originY))))))));
        if (shown != spritesShown)
        {
            spritesShown = shown;
            cast(void) graphics.invalidate(spritePane);
        }
    }

    private int spriteColumns()
    {
        import std.algorithm.comparison : max;
        return max(1, (cast(int)spriteBounds.width - 220) / 54);
    }

    private static extern(C) sulfur_status spriteInput(sulfur_pane* pane, const(sulfur_input_event)* event,
        sulfur_layout_rect area, sulfur_pane_input_result* result, void* user)
    {
        import std.algorithm.comparison : min, max;
        alias Kind = sulfur_input_event_kind;
        auto view = cast(SulfurDomainViewport)user;
        auto model = view.book;
        if (model is null)
            return SULFUR_STATUS_SUCCESS;
        double x = event.x - area.x, y = event.y - area.y;
        int cols = view.spriteColumns();
        if (event.kind == Kind.SULFUR_INPUT_BUTTON_RELEASED)
            view.scrubbing = false;
        if (event.kind == Kind.SULFUR_INPUT_BUTTON_PRESSED && event.control_index == leftButton)
        {
            result.consumed = true;
            if (y >= 178)
                view.scrubbing = result.capture = true;
            else if (x >= 210 && y < 30)
            {
                int page = cols * 2;
                if (x < 265)
                    view.sourceOffset = max(0, view.sourceOffset-page);
                else if (view.sourceOffset+page < model.count)
                    view.sourceOffset += page;
            }
            else if (x >= 210 && x < 210+cols*54 && y >= 32 && y < 168)
            {
                int id = view.sourceOffset + cast(int)((y-32)/68)*cols + cast(int)((x-210)/54);
                if (id < model.count && model.clip.frames.length < 4096)
                    model.insert(id);
            }
        }
        if (view.scrubbing && model.clip.frames.length)
        {
            model.playing = false;
            result.consumed = true;
            model.cursor = min(model.clip.frames.length-1,
                cast(size_t)(max(0.0,x) / view.spriteBounds.width * model.clip.frames.length));
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void drawSprites(GraphicsFrame frame)
    {
        import std.algorithm.comparison : min, max;
        auto sf = cast(SulfurGraphicsFrame)frame;
        auto surface = sf is null ? null : sf.nativeTarget();
        if (surface is null || book is null)
            return;
        alias Color = sulfur_graphics_color;
        auto ink = Color(0.94f,0.96f,1,1);
        auto accent = Color(0.04f,0.55f,0.60f,1);
        float w = spriteBounds.width, h = spriteBounds.height;
        void rect(float x, float y, float width, float height, Color color)
        {
            cast(void) sulfur_graphics_fill_rect(surface,x,y,width,height,color);
        }
        void label(string value, float x, float y)
        {
            cast(void) sulfur_graphics_draw_text(surface,value.toStringz,x,y,12,w-x,ink);
        }
        void picture(int id, float x, float y, float size, bool pivot = false)
        {
            if (id < 0 || id >= book.count)
            {
                rect(x,y,size,size,Color(0.9f,0.2f,0.2f,1));
                return;
            }
            auto cell = book.region(id);
            float factor = size / max(cell.width,cell.height);
            float width = cell.width*factor, height = cell.height*factor;
            x += (size-width)/2;
            y += (size-height)/2;
            auto region = sulfur_graphics_image_region(cell.x,cell.y,cell.width,cell.height);
            drawRegion(surface, spriteTextures[cell.image],region,x,y,width,height);
            if (pivot)
            {
                float ox = x + width*cast(float)book.originX, oy = y + height*cast(float)book.originY;
                rect(ox-5,oy,11,1,accent);
                rect(ox,oy-5,1,11,accent);
            }
        }
        cast(void) sulfur_graphics_set_orthographic(surface,0,w,0,h);
        rect(0,0,w,h,Color(0.07f,0.09f,0.12f,1));
        rect(6,6,192,164,Color(0.17f,0.19f,0.23f,1));
        auto frames = book.clip.frames;
        if (frames.length)
        {
            picture(frames[book.cursor],34,10,136,true);
            label((book.cursor+1).to!string ~ " / " ~ frames.length.to!string ~
                (book.playing ? "  Playing" : "  Paused"),20,163);
        }
        int cols = spriteColumns();
        label("< Prev      Next >      Source frames  " ~ (sourceOffset+1).to!string ~ "–" ~
            min(sourceOffset+cols*2,book.count).to!string ~ " of " ~ book.count.to!string,210,21);
        foreach (i; 0 .. min(cols*2, book.count-sourceOffset))
        {
            float x = 210 + i%cols*54, y = 32 + i/cols*68;
            picture(sourceOffset+i,x,y,46);
            label((sourceOffset+i+1).to!string,x+2,y+60);
        }
        if (!frames.length)
        {
            label("Click a source frame to begin.",12,210);
            return;
        }
        float step = w/frames.length;
        foreach (i, id; frames)
        {
            float x = i*step;
            rect(x,180,max(1.0f,step-1),54,i == book.cursor ? accent : Color(0.16f,0.19f,0.24f,1));
            if (step >= 12)
                picture(id,x+2,184,min(44.0f,step-5));
            if (step >= 76)
                label((id+1).to!string,x+49,211);
        }
    }

    private void drawRegion(sulfur_graphics_target* surface, sulfur_graphics_texture* texture,
        sulfur_graphics_image_region region, float x, float y, float w, float h)
    {
        if (sulfur_graphics_push_state(surface) != SULFUR_STATUS_SUCCESS)
            return;
        auto matrix = sulfur_transform_2d_to_mat4f(sulfur_transform_2d_matrix_f64(w,0,0,h,x,y));
        if (sulfur_graphics_apply_transform(surface, matrix) == SULFUR_STATUS_SUCCESS)
            cast(void) sulfur_graphics_draw_textured(surface, imageQuad, texture, &region,
                SULFUR_GRAPHICS_FILTER_NEAREST, sulfur_graphics_color(1,1,1,1));
        cast(void) sulfur_graphics_pop_state(surface);
    }

    bool openTiles(TileMap map, string path, bool delegate() save, void delegate() settings)
    {
        if (!available() || tiles !is null || !ensureImageQuad())
            return false;
        sulfur_image* image;
        if (sulfur_image_load_file(path.toStringz, null, &image) != SULFUR_STATUS_SUCCESS)
            return false;
        scope (exit) sulfur_image_destroy(image);
        if (sulfur_graphics_texture_create_from_image(graphicsAccess.nativeGraphics(), image,
            &atlasTexture) != SULFUR_STATUS_SUCCESS)
            return false;
        PaneDescription pane;
        pane.stackingOrder = overlayStackingOrder + 1;
        pane.bounds = PaneBounds(0, 0, 1, 1);
        pane.visible = false;
        pane.buffered = false;
        tilePane = graphics.createPane(pane, &drawTiles);
        auto native = tilePane.isValid() ? graphicsAccess.nativePane(tilePane) : null;
        if (native is null || sulfur_pane_set_input_handler(native, &onTileInput, cast(void*)this) != SULFUR_STATUS_SUCCESS)
        {
            closeTiles();
            return false;
        }
        tiles = map;
        saveTiles = save;
        tileSettings = settings;
        tileView = TileView.init;
        paletteOffset = firstTab = 0;
        cursor = previousCell = -1;
        tileBounds = PaneBounds.init;
        return true;
    }

    private void closeTiles()
    {
        if (tilePane.isValid())
            cast(void) graphics.destroy(tilePane);
        tilePane = GraphicsHandle.init;
        if (atlasTexture !is null)
            sulfur_graphics_texture_release(atlasTexture);
        if (imageQuad !is null)
            sulfur_graphics_geometry_release(imageQuad);
        atlasTexture = null;
        imageQuad = null;
        tiles = null;
        saveTiles = null;
        tileSettings = null;
        painting = panning = savePending = cancelPending = settingsPending = false;
    }

    bool undoTileStroke()
    {
        if (tiles is null)
            return false;
        stepTiles(true);
        return true;
    }

    bool redoTileStroke()
    {
        if (tiles is null)
            return false;
        stepTiles(false);
        return true;
    }

    private void stepTiles(bool backward)
    {
        if (!(backward ? tiles.undo() : tiles.redo()))
            report(backward ? "Nothing to undo." : "Nothing to redo.");
        tilesChanged();
    }

    void tilesChanged()
    {
        if (tiles is null)
            return;
        painting = panning = false;
        // These were cells of the map as it was.
        cursor = previousCell = -1;
        tileView.update(tileBounds.width, tileBounds.height, tiles.state);
        showTab(tiles.layer);
        cast(void) graphics.invalidate(tilePane);
    }

    /// Scrolls the layer tabs until the one of `layer` is in sight.
    private void showTab(int layer)
    {
        import std.algorithm.comparison : max, min;
        auto tabs = TileTabs(tileBounds.width, cast(int) tiles.state.layers.length, firstTab);
        firstTab = max(layer - tabs.shown + 1, min(tabs.first, layer));
    }

    private enum tileButtons = ["Paint", "Fill", "Select", "Erase", "Solid", "Undo", "Redo", "Fit", "Map…", "Save",
        "Cancel"];

    private static int paletteSlots(float width)
    {
        import std.algorithm.comparison : max;
        return max(1, cast(int)((width - 132) / 36));
    }

    private static extern(C) sulfur_status onTileInput(sulfur_pane* pane, const(sulfur_input_event)* event,
        sulfur_layout_rect area, sulfur_pane_input_result* result, void* user)
    {
        auto view = cast(SulfurDomainViewport) user;
        try
        {
            if (view.tiles !is null)
                view.tileInput(*event, event.x - area.x, event.y - area.y, *result);
        }
        catch (Exception ex)
        {
            view.report(ex.msg);
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void tileInput(const sulfur_input_event event, double x, double y, ref sulfur_pane_input_result result)
    {
        import std.algorithm.comparison : min, max;
        import std.math : round;
        alias Kind = sulfur_input_event_kind;
        immutable float width = tileBounds.width;
        immutable int columns = tiles.state.width;
        tileView.update(width, tileBounds.height, tiles.state);
        cursor = tileView.cell(x, y);
        result.consumed = true;
        scope (exit) cast(void) graphics.invalidate(tilePane);
        if (event.kind == Kind.SULFUR_INPUT_BUTTON_RELEASED)
        {
            if (painting && event.control_index == leftButton)
            {
                tiles.finish();
                painting = false;
            }
            else if (event.control_index != leftButton)
                panning = false;
        }
        else if (event.kind == Kind.SULFUR_INPUT_FOCUS_CHANGED && !event.focused)
            painting = panning = false;
        else if (event.kind == Kind.SULFUR_INPUT_POINTER_MOVED && panning)
        {
            tileView.pan(x - panX, y - panY);
            panX = x;
            panY = y;
            cursor = tileView.cell(x, y);
        }
        else if (event.kind == Kind.SULFUR_INPUT_POINTER_MOVED && painting)
        {
            if (cursor < 0 || previousCell < 0)
            {
                previousCell = cursor;
                if (cursor >= 0)
                    tiles.paint(cursor);
                return;
            }
            int a = previousCell % columns, b = previousCell / columns;
            int dx = cursor % columns - a, dy = cursor / columns - b;
            int steps = max(abs(dx), abs(dy));
            foreach (i; 1 .. steps + 1)
            {
                int cx = a + cast(int)round(dx * i / cast(double)steps);
                int cy = b + cast(int)round(dy * i / cast(double)steps);
                tiles.paint(cy * columns + cx);
            }
            previousCell = cursor;
        }
        else if (event.kind == Kind.SULFUR_INPUT_SCROLLED)
        {
            if (event.control_index != 0 || !isFinite(event.value) || painting || y < TileView.headerHeight)
                return;
            tileView.zoom(naturalScrolling ? -event.value : event.value, x, y);
            cursor = tileView.cell(x, y);
        }
        else if (event.kind == Kind.SULFUR_INPUT_BUTTON_PRESSED && !painting &&
            (event.control_index == rightButton || event.control_index == middleButton))
        {
            result.capture = panning = true;
            panX = x;
            panY = y;
        }
        else if (event.kind == Kind.SULFUR_INPUT_BUTTON_PRESSED && event.control_index == leftButton && !panning &&
            x >= 0 && x < width && y >= 0)
        {
            if (y < 32)
            {
                int button = cast(int)(x * tileButtons.length / width);
                if (button < 4)
                {
                    tiles.choose(tiles.brush);
                    tiles.tool = cast(TileTool)button;
                }
                else switch (tileButtons[button])
                {
                    case "Solid": tiles.toggleSolid(); break;
                    case "Undo": stepTiles(true); break;
                    case "Redo": stepTiles(false); break;
                    case "Fit": tileView.fit(); break;
                    case "Map…": settingsPending = true; break;
                    case "Save": savePending = true; break;
                    default: cancelPending = true; break;
                }
            }
            else if (y < 64)
            {
                int count = cast(int) tiles.state.layers.length;
                auto tabs = TileTabs(width, count, firstTab);
                if (x < tabs.x)
                    firstTab = max(0, tabs.first - 1);
                else if (x >= width - tabs.x)
                    firstTab = min(count - tabs.shown, tabs.first + 1);
                else
                    tiles.layer = min(count - 1, tabs.first + cast(int)((x - tabs.x) / tabs.width));
            }
            else if (y < TileView.headerHeight)
            {
                immutable slots = paletteSlots(width);
                if (x < 32)
                    paletteOffset = max(0, paletteOffset - slots);
                else if (x >= width - 96)
                {
                    if (paletteOffset + slots < tiles.atlas.count)
                        paletteOffset += slots;
                }
                else
                {
                    int slot = cast(int)((x - 32) / 36);
                    int id = paletteOffset + slot + 1;
                    if (slot < slots && id <= tiles.atlas.count)
                        tiles.choose(id);
                }
            }
            else if (cursor >= 0)
            {
                result.capture = true;
                painting = true;
                previousCell = cursor;
                tiles.begin(cursor);
            }
        }
        else if (event.kind == Kind.SULFUR_INPUT_KEY_PRESSED)
            result.consumed = false;
    }

    private void drawTiles(GraphicsFrame frame)
    {
        import std.algorithm.comparison : min, max;
        auto sf = cast(SulfurGraphicsFrame)frame;
        auto surface = sf is null ? null : sf.nativeTarget();
        if (surface is null || tiles is null)
            return;
        float w = tileBounds.width, h = tileBounds.height;
        tileView.update(w, h, tiles.state);
        alias Color = sulfur_graphics_color;
        auto ink = Color(0.95f, 0.97f, 1, 1);
        auto panel = Color(0.15f, 0.18f, 0.23f, 1);
        auto back = Color(0.07f, 0.09f, 0.12f, 1);
        auto accent = Color(0.05f, 0.48f, 0.50f, 1);
        auto solid = Color(1, 0.52f, 0.16f, 1);
        void rect(float x, float y, float width, float height, Color color)
        {
            cast(void) sulfur_graphics_fill_rect(surface, x, y, width, height, color);
        }
        void label(string text, float x, float y, float width)
        {
            cast(void) sulfur_graphics_draw_text(surface, text.toStringz, x+4, y+20, 12, width-6, ink);
        }
        void tile(int id, float x, float y, float size)
        {
            auto atlas = tiles.atlas;
            auto region = sulfur_graphics_image_region(atlas.left(id), atlas.top(id), atlas.cell, atlas.cell);
            drawRegion(surface, atlasTexture, region, x, y, size, size);
        }
        cast(void) sulfur_graphics_set_orthographic(surface, 0, w, 0, h);
        rect(0, 0, w, h, back);
        drawMap(surface, panel, back, solid);
        // The map is drawn first, so these rows cover what reaches beyond its area.
        rect(0, 0, w, TileView.headerHeight, back);
        rect(0, h - TileView.footerHeight, w, TileView.footerHeight, back);
        immutable float button = w / tileButtons.length;
        foreach (i, text; tileButtons)
        {
            rect(i*button, 0, button-1, 30, i == 4 && tiles.state.solid[tiles.brush] ? solid :
                i == tiles.tool ? accent : panel);
            label(text, i*button, 0, button);
        }
        auto tabs = TileTabs(w, cast(int) tiles.state.layers.length, firstTab);
        foreach (i; 0 .. tabs.shown)
        {
            int index = tabs.first + i;
            float x = tabs.x + i * tabs.width;
            rect(x, 32, tabs.width-1, 30, index == tiles.layer ? accent : panel);
            label((index+1).to!string ~ "  " ~ tiles.state.layers[index].name, x, 32, tabs.width);
        }
        if (tabs.x > 0)
        {
            label(tabs.first > 0 ? "<" : "", 6, 32, 24);
            label(tabs.first + tabs.shown < tiles.state.layers.length ? ">" : "", w - tabs.x + 4, 32, 24);
        }
        label("<", 6, 70, 24);
        label(">", w-96, 70, 24);
        foreach (i; 0 .. paletteSlots(w))
        {
            int id = paletteOffset+i+1;
            if (id > tiles.atlas.count)
                break;
            float x = 32 + i*36;
            rect(x, 67, 34, 36, tiles.brush == id ? accent : panel);
            tile(id, x+3, 70, 28);
            if (tiles.state.solid[id])
                rect(x, 100, 34, 3, solid);
        }
        tile(tiles.brush, w-66, 66, 38);
        auto state = &tiles.state;
        string position = cursor < 0 ? state.width.to!string ~ " × " ~ state.height.to!string :
            "X " ~ (state.left + cursor % state.width).to!string ~
            "   Y " ~ (state.top - 1 - cursor / state.width).to!string;
        label(position ~ "     Tile " ~ tiles.brush.to!string ~ "/" ~ tiles.atlas.count.to!string ~
            "     Orange = solid     Select to copy     Scroll to zoom, right-drag to move", 4, h-30, w);
    }

    /// The cells in sight. Each layer is one mesh, so a large map is drawn about as fast as a small one.
    private void drawMap(sulfur_graphics_target* surface, sulfur_graphics_color panel, sulfur_graphics_color line,
        sulfur_graphics_color solid)
    {
        import std.algorithm.comparison : min, max;
        alias Color = sulfur_graphics_color;
        immutable columns = tileView.columns(), rows = tileView.rows();
        immutable stride = tiles.state.width;
        float left(int column) { return tileView.x + column * tileView.size; }
        float top(int row) { return tileView.y + row * tileView.size; }
        void rect(float x, float y, float width, float height, Color color)
        {
            cast(void) sulfur_graphics_fill_rect(surface, x, y, width, height, color);
        }
        if (columns[0] == columns[1] || rows[0] == rows[1])
            return;
        rect(left(columns[0]), top(rows[0]), left(columns[1]) - left(columns[0]), top(rows[1]) - top(rows[0]), panel);
        foreach (column; columns[0] .. columns[1])
            rect(left(column + 1) - 1, top(rows[0]), 1, top(rows[1]) - top(rows[0]), line);
        foreach (row; rows[0] .. rows[1])
            rect(left(columns[0]), top(row + 1) - 1, left(columns[1]) - left(columns[0]), 1, line);

        auto atlas = tiles.atlas;
        foreach (ref layer; tiles.state.layers)
        {
            float[] points, texture;
            uint[] indices;
            foreach (row; rows[0] .. rows[1])
                foreach (column; columns[0] .. columns[1])
                {
                    int id = layer.cells[row * stride + column];
                    if (!id)
                        continue;
                    // Slightly inside the tile, so that its edge never shows a neighbor in the atlas.
                    enum inset = 0.02f;
                    immutable float u = (atlas.left(id) + inset) / atlas.width, v = (atlas.top(id) + inset) / atlas.height;
                    immutable float r = (atlas.left(id) + atlas.cell - inset) / atlas.width;
                    immutable float b = (atlas.top(id) + atlas.cell - inset) / atlas.height;
                    immutable float x = left(column), y = top(row), right = left(column + 1), bottom = top(row + 1);
                    immutable first = cast(uint)(points.length / 2);
                    points ~= [x, y, right, y, right, bottom, x, bottom];
                    texture ~= [u, v, r, v, r, b, u, b];
                    indices ~= [first, first + 1, first + 2, first, first + 2, first + 3];
                }
            if (!indices.length)
                continue;
            sulfur_graphics_geometry_description mesh;
            mesh.positions = points.ptr;
            mesh.position_components = 2;
            mesh.vertex_count = cast(uint)(points.length / 2);
            mesh.texcoords = texture.ptr;
            mesh.indices = indices.ptr;
            mesh.index_count = cast(uint) indices.length;
            mesh.topology = SULFUR_GRAPHICS_TRIANGLES;
            sulfur_graphics_geometry* geometry;
            if (sulfur_graphics_geometry_create(graphicsAccess.nativeGraphics(), &mesh, &geometry) != SULFUR_STATUS_SUCCESS)
                continue;
            scope (exit) sulfur_graphics_geometry_release(geometry);
            auto whole = sulfur_graphics_image_region(0, 0, atlas.width, atlas.height);
            cast(void) sulfur_graphics_draw_textured(surface, geometry, atlasTexture, &whole,
                SULFUR_GRAPHICS_FILTER_NEAREST, Color(1, 1, 1, 1));
        }

        foreach (row; rows[0] .. rows[1])
            for (int column = columns[0]; column < columns[1];)
            {
                int start = column;
                while (column < columns[1] && tiles.blocked(row * stride + column))
                    ++column;
                if (column == start)
                    ++column;
                else
                    rect(left(start), top(row + 1) - 2, left(column) - left(start), 2, solid);
            }
        if (tiles.first >= 0)
        {
            int a = min(tiles.first % stride, tiles.last % stride), b = max(tiles.first % stride, tiles.last % stride);
            int c = min(tiles.first, tiles.last) / stride, d = max(tiles.first, tiles.last) / stride;
            rect(left(a), top(c), left(b + 1) - left(a), top(d + 1) - top(c), Color(0.2f, 0.8f, 1, 0.35f));
        }
        if (cursor >= 0)
            rect(left(cursor % stride), top(cursor / stride), tileView.size, tileView.size, Color(1, 1, 1, 0.4f));
    }

    /// Presents the domain and keeps the panes over the center column.
    private void update()
    {
        if (emittingPreview && !pausedPreview && wantVisible) cast(void) context.requestRender();
        if (reloadChangedScene())
            return;
        updateSprites();
        if (tiles !is null)
        {
            if (savePending || cancelPending)
            {
                savePending = false;
                if (cancelPending || saveTiles())
                    closeTiles();
            }
            else if (settingsPending)
            {
                settingsPending = false;
                tileSettings();
            }
            else
            {
                double x, y, w, h;
                bool visible = wantVisible && geometry.controlBounds(ui.findControl(modelerSurfaceIdentifier),
                    x, y, w, h) == UiStatus.success && w > 0 && h > 0;
                if (visible)
                {
                    auto next = PaneBounds(cast(int)x, cast(int)y, cast(uint)w, cast(uint)h);
                    if (next != tileBounds)
                    {
                        tileBounds = next;
                        cast(void) graphics.setPaneBounds(tilePane, next);
                    }
                }
                cast(void) graphics.setPaneVisible(tilePane, visible);
            }
        }
        if (domain !is null && hasHost && !presented.isValid())
            present(association.entityInstance(host));
        if (cameraPending)
            applyCamera();
        updateGameCamera();
        updatePanes();
    }

    private void present(SceneInstanceHandle handle)
    {
        if (!handle.isValid())
            return;
        sulfur_scene_instance* native = sceneAccess.nativeInstance(handle);
        if (native is null || !sulfur_scene_instance_is_evaluated(native))
            return;
        uint occurrence;
        if (sulfur_scene_instance_add_default_viewpoint(native, &occurrence) != SULFUR_STATUS_SUCCESS)
        {
            report("Could not add the editor camera to the scene.");
            hasHost = false;
            return;
        }
        instance = native;
        viewpoint = occurrence;
        if (loadedKey != framedKey)
        {
            framedKey = loadedKey;
            target = [0, 0, 0];
            distance = 10;
            yaw = 0.7;
            pitch = -0.45;
            constrainOrbit();
            double[3] center;
            double radius;
            if (sceneBounds(center, radius))
            {
                target = center;
                sceneRadius = radius;
                distance = frameDistance(radius) * 0.8;
            }
        }
        if (!refreshBounds())
            bounds = PaneBounds(0, 0, 1, 1);
        PaneDescription pane;
        pane.bounds = bounds;
        pane.stackingOrder = sceneStackingOrder;
        pane.visible = false;
        pane.buffered = true;
        ScenePresentationDescription description;
        description.camera = SceneNode(viewpoint);
        description.clearColor = [0.17f, 0.18f, 0.21f, 1];
        description.drawBackground = true;
        description.shadowAtlasSize = 1024;
        ScenePresentationFailure failure;
        if (presentation.presentInPane(handle, pane, description, presented, sceneSurface, failure) !=
            ScenePresentationStatus.success)
        {
            report("Could not present the domain: " ~ failure.status.to!string ~ " " ~ failure.reason);
            presented = ScenePresentationHandle.init;
            hasHost = false;
            return;
        }
        presentedInstance = handle;
        shownCamera = viewpoint;
        gameCameraName = noGameCamera;
        sceneBoundsShown = bounds;
        PaneDescription overlayPane = pane;
        overlayPane.stackingOrder = overlayStackingOrder;
        overlayPane.buffered = false;
        overlay = graphics.createPane(overlayPane, &drawOverlay);
        sulfur_pane* overlayPaneNative = overlay.isValid() ? graphicsAccess.nativePane(overlay) : null;
        if (overlayPaneNative is null || sulfur_pane_set_input_handler(overlayPaneNative, &onPaneInput, cast(void*) this) !=
            SULFUR_STATUS_SUCCESS)
        {
            report("Could not create the viewport's overlay.");
        }
        applyCamera();
        updateGameCamera();
        report(problem);
        if (selected != size_t.max)
            redrawOverlay();
    }

    private bool refreshBounds()
    {
        UiControlHandle surface = ui.findControl(previewing ? previewSurface : modelerSurfaceIdentifier);
        double x, y, width, height;
        if (!surface.isValid() || geometry.controlBounds(surface, x, y, width, height) != UiStatus.success ||
            width < 2 || height < 2)
            return false;
        bounds = PaneBounds(cast(int) x, cast(int) y, cast(uint) width, cast(uint) height);
        return true;
    }

    private void updatePanes()
    {
        if (!presented.isValid())
            return;
        PaneBounds previous = bounds;
        bool laidOut = refreshBounds();
        bool visible = wantVisible && laidOut && (!previewing || previewVisual);
        PaneBounds sceneArea = showsGame() ? gameBounds() : bounds;
        if (laidOut && sceneArea != sceneBoundsShown && graphics.setPaneBounds(sceneSurface, sceneArea))
            sceneBoundsShown = sceneArea;
        if (laidOut && bounds != previous)
        {
            if (overlay.isValid())
                cast(void) graphics.setPaneBounds(overlay, bounds);
            applyCamera();
        }
        if (visible != panesVisible)
        {
            panesVisible = visible;
            cast(void) graphics.setPaneVisible(sceneSurface, visible);
            if (overlay.isValid())
                cast(void) graphics.setPaneVisible(overlay, visible);
            if (!visible)
                drag = Drag.none;
            else if (focusNext)
                takeFocus();
            focusNext = false;
            cast(void) context.requestRender();
        }
    }

    private void report(string text)
    {
        if (listener !is null)
            listener.viewportStatus(text);
    }

    // --- Camera ---

    private double aspect()
    {
        return bounds.height == 0 ? 1 : cast(double) bounds.width / bounds.height;
    }

    private double verticalFov = PI / 4;

    private ViewportProjection projection()
    {
        return ViewportProjection(bounds.width, bounds.height, verticalFov);
    }

    /// The camera's vertical field of view: the editor's at 3D, narrowing to nearly parallel at 2D.
    private double viewAngle()
    {
        return 0.01 + (fieldOfView - 0.01) * dimension * dimension;
    }

    /// How far the camera is from its target. `distance` is the distance at the full field of
    /// view; a narrower view backs the camera off so the target keeps its size on screen.
    private double cameraDistance()
    {
        return distance * tan(fieldOfView / 2) / tan(viewAngle() / 2);
    }

    /// True when the view is at its 2D stage: flat, front-on, and editing only in the XY plane.
    private bool flat()
    {
        return twoDimensionalView(dimension);
    }

    /// Keeps the camera within the turn the view allows: none at 2D, a little at Mostly 2D, and
    /// all the way round at 3D.
    private void constrainOrbit()
    {
        double freedom = dimension * dimension;
        double pitchLimit = 1.55 * freedom;
        pitch = pitch < -pitchLimit ? -pitchLimit : pitch > pitchLimit ? pitchLimit : pitch;
        if (dimension >= 1)
            return;
        while (yaw > PI)
            yaw -= 2 * PI;
        while (yaw < -PI)
            yaw += 2 * PI;
        double yawLimit = PI * freedom;
        yaw = yaw < -yawLimit ? -yawLimit : yaw > yawLimit ? yawLimit : yaw;
    }

    private double frameDistance(double radius)
    {
        return (radius < 0.01 ? 1 : radius) / sin(fieldOfView / 2) * 1.1;
    }

    /// The camera's position and its right, up and backward axes, from the orbit around `target`.
    private void cameraBasis(out double[3] origin, out double[3] right, out double[3] up, out double[3] back)
    {
        right = [cos(yaw), 0, -sin(yaw)];
        back = [sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch)];
        up = cross(back, right);
        double away = cameraDistance();
        foreach (axis; 0 .. 3)
            origin[axis] = target[axis] + back[axis] * away;
    }

    private void applyCamera()
    {
        if (instance is null || viewpoint == uint.max)
            return;
        cameraPending = true;
        sulfur_scene_camera_pose pose;
        float ratio = cast(float) aspect();
        // Resolve the angle after updating the definition. Only some cameras use the smaller axis.
        uint definition;
        if (sulfur_scene_get_occurrence_definition(sulfur_scene_instance_get_asset(instance), viewpoint, &definition) ==
            SULFUR_STATUS_SUCCESS)
            cast(void) sulfur_scene_instance_set_definition_camera_fov(instance, definition, cast(float) viewAngle());
        if (sulfur_scene_instance_camera_pose(instance, viewpoint, ratio, &pose) != SULFUR_STATUS_SUCCESS)
            return;
        verticalFov = pose.vertical_fov;
        double[3] origin, right, up, back;
        cameraBasis(origin, right, up, back);
        pose.origin = sulfur_vec3d(origin[0], origin[1], origin[2]);
        pose.pivot = sulfur_vec3d(target[0], target[1], target[2]);
        double[4] yawTurn = [0, sin(yaw / 2), 0, cos(yaw / 2)];
        double[4] pitchTurn = [sin(pitch / 2), 0, 0, cos(pitch / 2)];
        double[4] orientation = multiply(yawTurn, pitchTurn);
        pose.orientation = sulfur_quatd(orientation[0], orientation[1], orientation[2], orientation[3]);
        pose.orthographic = false;
        pose.aspect = ratio;
        double away = cameraDistance();
        pose.near_plane = cast(float)(away * 0.002 > 0.01 ? away * 0.002 : 0.01);
        pose.far_plane = cast(float)(away * 20 + sceneRadius * 20);
        cameraPending = sulfur_scene_instance_set_camera_pose(instance, viewpoint, ratio, &pose) != SULFUR_STATUS_SUCCESS;
        if (sceneSurface.isValid())
            cast(void) graphics.invalidate(sceneSurface);
        redrawOverlay();
    }

    private void redrawOverlay()
    {
        if (overlay.isValid())
            cast(void) graphics.invalidate(overlay);
        cast(void) context.requestRender();
    }

    private bool sceneBounds(out double[3] center, out double radius)
    {
        sulfur_aabbd box;
        bool found;
        if (instance is null && hasHost)
        {
            SceneInstanceHandle handle = association.entityInstance(host);
            auto native = handle.isValid() ? sceneAccess.nativeInstance(handle) : null;
            if (native is null || sulfur_scene_instance_visible_bounds(native, &box, &found) != SULFUR_STATUS_SUCCESS)
                return false;
        }
        else if (instance is null || sulfur_scene_instance_visible_bounds(instance, &box, &found) != SULFUR_STATUS_SUCCESS)
            return false;
        return found && boxSphere(box, center, radius);
    }

    private bool selectionBounds(out double[3] center, out double radius)
    {
        uint node;
        if (selection.length > 1 && selectionPivot(center))
        {
            radius = 0;
            foreach (row; selection)
            {
                double[3] point;
                double extent;
                sulfur_aabbd bounds;
                if (!(sceneNodeFor(row, node) && subtreeBounds(node, bounds) && boxSphere(bounds, point, extent)))
                {
                    if (!entityOrigin(row, point))
                        continue;
                    extent = 1;
                }
                double squared = 0;
                foreach (i; 0 .. 3)
                    squared += (point[i] - center[i]) ^^ 2;
                double reach = sqrt(squared) + extent;
                if (reach > radius)
                    radius = reach;
            }
            return radius > 0;
        }
        if (!sceneNodeFor(selected, node))
            return false;
        sulfur_aabbd box;
        if (subtreeBounds(node, box) && boxSphere(box, center, radius))
            return true;
        if (!entityOrigin(selected, center))
            return false;
        radius = 1;
        return true;
    }

    /// The bounds in scene coordinates of every mesh at `node` or beneath it.
    private bool subtreeBounds(uint node, out sulfur_aabbd bounds)
    {
        sulfur_scene_asset* asset = cast(sulfur_scene_asset*) sulfur_scene_instance_get_asset(instance);
        bool found;
        for (uint occurrence = 0; asset !is null && occurrence < 1_000_000 &&
            sulfur_scene_occurrence_exists(asset, occurrence); ++occurrence)
        {
            uint ancestor = occurrence;
            foreach (depth; 0 .. 256)
            {
                if (ancestor == node || ancestor == uint.max)
                    break;
                ancestor = sulfur_scene_instance_parent(instance, ancestor);
            }
            sulfur_aabbd box;
            if (ancestor != node || sulfur_scene_instance_get_bounds(instance, occurrence, &box) != SULFUR_STATUS_SUCCESS)
                continue;
            if (!found)
                bounds = box;
            else
            {
                bounds.min = sulfur_vec3d(box.min.x < bounds.min.x ? box.min.x : bounds.min.x,
                    box.min.y < bounds.min.y ? box.min.y : bounds.min.y, box.min.z < bounds.min.z ? box.min.z : bounds.min.z);
                bounds.max = sulfur_vec3d(box.max.x > bounds.max.x ? box.max.x : bounds.max.x,
                    box.max.y > bounds.max.y ? box.max.y : bounds.max.y, box.max.z > bounds.max.z ? box.max.z : bounds.max.z);
            }
            found = true;
        }
        return found;
    }

    private static bool boxSphere(sulfur_aabbd box, out double[3] center, out double radius)
    {
        double[3] low = [box.min.x, box.min.y, box.min.z];
        double[3] high = [box.max.x, box.max.y, box.max.z];
        double squared = 0;
        foreach (axis; 0 .. 3)
        {
            if (!isFinite(low[axis]) || !isFinite(high[axis]) || high[axis] < low[axis])
                return false;
            center[axis] = (low[axis] + high[axis]) / 2;
            squared += (high[axis] - low[axis]) * (high[axis] - low[axis]);
        }
        radius = sqrt(squared) / 2;
        return true;
    }

    // --- Entities ---

    /// The scene node of this row in the presented instance.
    private bool sceneNodeFor(size_t row, out uint node)
    {
        if (instance is null || row == size_t.max)
            return false;
        auto reference = row in entities;
        if (reference is null)
            return false;
        SceneInstanceHandle owner;
        SceneNode sceneNode;
        if (!association.entityNode(*reference, owner, sceneNode) || sceneAccess.nativeInstance(owner) !is instance)
            return false;
        node = sceneNode.value;
        return true;
    }

    /// Where the entity's node is in the scene's coordinates.
    private bool entityOrigin(size_t row, out double[3] origin)
    {
        auto reference = row in entities;
        if (reference is null)
            return false;
        SceneInstanceHandle owner;
        SceneNode node;
        if (instance !is null && association.entityNode(*reference, owner, node) &&
            sceneAccess.nativeInstance(owner) is instance)
        {
            sulfur_mat4d world, geometryWorld;
            if (sulfur_scene_instance_get_world_f64(instance, node.value, &world, &geometryWorld) ==
                SULFUR_STATUS_SUCCESS)
            {
                sulfur_vec3d point;
                if (sulfur_transform_point_f64(world, sulfur_vec3d(0, 0, 0), &point) == SULFUR_STATUS_SUCCESS)
                {
                    origin = [point.x, point.y, point.z];
                    return true;
                }
            }
        }
        auto transform = row in transforms;
        if (transform is null)
            return false;
        origin = transform.translation;
        return true;
    }

    private bool[size_t] posed;

    void showPose(size_t row, EntityTransform pose)
    {
        if (row !in transforms)
            return;
        posed[row] = true;
        applyTransform(row, &pose);
    }

    void clearPose()
    {
        foreach (row; posed.byKey)
            applyTransform(row);
        posed = null;
    }

    private struct Voice
    {
        SoundHandle handle;
        ulong remaining;
    }
    private Voice[] voices;

    bool playCue(string resource, ulong duration)
    {
        SoundHandle sound;
        audio = cast(AudioCapability) context.modules().capabilityProvider(audioCapability);
        if (audio is null || audio.createUiSound(resource, sound) != AudioStatus.success)
            return false;
        if (audio.play(sound) != AudioStatus.success)
        {
            cast(void) audio.destroySound(sound);
            return false;
        }
        voices ~= Voice(sound, duration);
        return true;
    }

    void stopCues() { tickCues(ulong.max); }

    void tickCues(ulong delta)
    {
        import std.algorithm : remove;
        foreach_reverse (i; 0 .. voices.length)
        {
            if (voices[i].remaining > delta)
                voices[i].remaining -= delta;
            else
            {
                cast(void) audio.destroySound(voices[i].handle);
                voices = voices.remove(i);
            }
        }
    }

    private void applyTransform(size_t row, EntityTransform* preview = null)
    {
        auto reference = row in entities;
        auto transform = preview is null ? row in transforms : preview;
        if (domain is null || reference is null || transform is null)
            return;
        SceneTransformComponent value;
        bool existing = domain.components().read!SceneTransformComponent(*reference, value) == ComponentStatus.success;
        value.authority = "gameplay";
        value.translationX = transform.translation[0];
        value.translationY = transform.translation[1];
        value.translationZ = transform.translation[2];
        value.rotationX = transform.rotation[0];
        value.rotationY = transform.rotation[1];
        value.rotationZ = transform.rotation[2];
        value.rotationW = transform.rotation[3];
        value.scaleX = transform.scale[0];
        value.scaleY = transform.scale[1];
        value.scaleZ = transform.scale[2];
        if (existing)
            cast(void) domain.components().set(*reference, value);
        else
            cast(void) domain.components().attach(*reference, value);
        if (sceneSurface.isValid())
            cast(void) graphics.invalidate(sceneSurface);
        redrawOverlay();
    }

    // --- Input ---

    private static extern(C) sulfur_status onPaneInput(sulfur_pane* pane, const(sulfur_input_event)* event,
        sulfur_layout_rect area, sulfur_pane_input_result* result, void* user)
    {
        try
        {
            auto self = cast(SulfurDomainViewport) user;
            if (event.kind == sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED)
                self.focused = event.focused;
            self.handleInput(*event, area, *result);
            // Losing the focus ends a press without a release.
            if (self.listener !is null && (event.kind == sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED ||
                (event.kind == sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED && !event.focused)))
                self.listener.viewportReleased();
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void handleInput(const sulfur_input_event event, sulfur_layout_rect area,
        ref sulfur_pane_input_result result)
    {
        bool shift = (event.modifiers & SULFUR_INPUT_MOD_SHIFT) != 0;
        bool alt = (event.modifiers & SULFUR_INPUT_MOD_ALT) != 0;
        bool control = (event.modifiers & SULFUR_INPUT_MOD_CONTROL) != 0;
        if (showsGame())
        {
            handleGameInput(event, area, control, shift, result);
            return;
        }
        switch (event.kind)
        {
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
                result.consumed = true;
                result.capture = true;
                lastX = pressX = event.x;
                lastY = pressY = event.y;
                if (listener !is null && !previewing)
                    listener.viewportPressed();
                if (event.control_index == middleButton || (event.control_index == leftButton && (alt || previewing)))
                    drag = shift || flat() ? Drag.pan : Drag.orbit;
                else if (event.control_index == leftButton)
                {
                    paneX = area.x;
                    paneY = area.y;
                    if (navOverlay !is null && !showsGame())
                    {
                        drag = Drag.brush;
                        return;
                    }
                    if (roomActive && !flat() && !showsGame())
                    {
                        if (event.y - area.y < 72)
                        {
                            double x = event.x - area.x - 12;
                            if (brushing() && x >= 0 && x < thumbnails.length * 60)
                                selectRoomPiece(firstPiece + cast(size_t)(x / 60));
                            return;
                        }
                        pressBuild(event.x - area.x, event.y - area.y);
                        return;
                    }
                    additivePick = control;
                    rangePick = shift;
                    gizmoAxis = tool == GizmoTool.select ? -1 : gizmoHandleAt(event.x - area.x, event.y - area.y);
                    colliderHandle = selection.length == 1 && tool == GizmoTool.select ? colliderHandleAt(event.x - area.x, event.y - area.y) : -1;
                    if (gizmoAxis >= 0)
                    {
                        drag = Drag.gizmo;
                        beginGesture();
                        dragAmount = 0;
                    }
                    else if (colliderHandle >= 0)
                    {
                        drag = Drag.collider;
                        colliderStart = colliders[selected];
                        dragAmount = 0;
                    }
                    else
                        drag = Drag.pick;
                }
                else if (event.control_index == rightButton)
                    drag = flat() ? Drag.pan : Drag.orbit;
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED:
                if (roomActive && !flat() && !previewing && (drag == Drag.room || drag == Drag.none))
                {
                    lastX = event.x;
                    lastY = event.y;
                    roomPointer(event.x - area.x, event.y - area.y);
                    return;
                }
                if (drag == Drag.none)
                    return;
                result.consumed = true;
                double dx = event.x - lastX;
                double dy = event.y - lastY;
                lastX = event.x;
                lastY = event.y;
                if (drag == Drag.orbit)
                {
                    yaw -= dx * 0.008;
                    pitch -= dy * 0.008;
                    constrainOrbit();
                    applyCamera();
                }
                else if (drag == Drag.pan)
                {
                    double[3] origin, right, up, back;
                    cameraBasis(origin, right, up, back);
                    double perPixel = projection().unitsPerPixel(cameraDistance());
                    foreach (axis; 0 .. 3)
                        target[axis] += (-dx * right[axis] + dy * up[axis]) * perPixel;
                    applyCamera();
                }
                else if (drag == Drag.pick)
                    redrawOverlay();
                else if (drag == Drag.gizmo)
                    dragGizmo(dx, dy);
                else if (drag == Drag.collider)
                    dragCollider(dx, dy);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED:
                if (drag == Drag.none)
                    return;
                result.consumed = true;
                if (drag == Drag.brush && navOverlay !is null)
                {
                    Cell a, b;
                    if (gridHit(pressX - paneX, pressY - paneY, a) && gridHit(event.x - paneX, event.y - paneY, b))
                        navOverlay.stroke(a, b);
                    else report("Invalid grid hit. Tilt the view toward the painted plane.");
                }
                else if (drag == Drag.room)
                {
                    releaseBuild(event.x - area.x, event.y - area.y);
                    return;
                }
                else if (drag == Drag.pick && abs(event.x - pressX) < 4 && abs(event.y - pressY) < 4)
                    pickAt(event.x, event.y);
                else if (drag == Drag.gizmo && selected != size_t.max && listener !is null)
                {
                    TransformEdit[] edits;
                    foreach (pose; poses)
                        if (pose.start != transforms[pose.row])
                            edits ~= TransformEdit(pose.row, transforms[pose.row]);
                    listener.viewportCommit(edits);
                }
                else if (drag == Drag.pick && listener !is null)
                {
                    import std.algorithm.comparison : min, max;
                    import std.algorithm.sorting : sort;
                    size_t[] hits;
                    foreach (row, _; transforms)
                    {
                        double[3] origin;
                        double[2] point;
                        if (entityOrigin(row, origin) && project(origin, point) &&
                            point[0] + paneX >= min(pressX, event.x) && point[0] + paneX <= max(pressX, event.x) &&
                            point[1] + paneY >= min(pressY, event.y) && point[1] + paneY <= max(pressY, event.y))
                            hits ~= row;
                    }
                    hits.sort();
                    listener.viewportPick(hits, additivePick || rangePick, false, true);
                }
                else if (drag == Drag.collider && selected != size_t.max && listener !is null)
                    listener.viewportColliderChanged(selected, colliderEdit(colliders[selected]), true);
                drag = Drag.none;
                redrawOverlay();
                colliderHandle = -1;
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_SCROLLED:
                if (event.control_index != 0 || !isFinite(event.value))
                    return;
                result.consumed = true;
                double steps = naturalScrolling ? -event.value : event.value;
                distance *= pow(0.88, steps);
                distance = distance < 0.05 ? 0.05 : distance;
                applyCamera();
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_KEY_PRESSED:
                // The pane keeps the keyboard after a click, so it also gets keys typed in a text field.
                if (!previewing && !editingText(ui))
                    handleKey(event, control, result);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_POINTER_LEFT:
                if (hovering)
                {
                    hovering = false;
                    redrawOverlay();
                }
                return;
            default:
                return;
        }
    }

    /// The game's camera cannot be moved here. A click still selects the object under the pointer. Keys do
    /// nothing, because the pane keeps the keyboard after a click while the author types in the inspector.
    private void handleGameInput(const sulfur_input_event event, sulfur_layout_rect area, bool control, bool shift,
        ref sulfur_pane_input_result result)
    {
        switch (event.kind)
        {
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
                result.consumed = true;
                result.capture = true;
                if (event.control_index != leftButton)
                    return;
                if (listener !is null)
                    listener.viewportPressed();
                paneX = area.x;
                paneY = area.y;
                pressX = event.x;
                pressY = event.y;
                additivePick = control;
                rangePick = shift;
                drag = Drag.pick;
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED:
                if (drag == Drag.none)
                    return;
                result.consumed = true;
                drag = Drag.none;
                auto frame = fitGameFrame(gameFrame, bounds.width, bounds.height);
                double x = event.x - paneX - frame.x, y = event.y - paneY - frame.y;
                if (abs(event.x - pressX) < 4 && abs(event.y - pressY) < 4 && x >= 0 && y >= 0 &&
                    x < frame.width && y < frame.height)
                    pickAt(event.x, event.y);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_SCROLLED:
                result.consumed = true;
                return;
            default:
                return;
        }
    }

    private void handleKey(const sulfur_input_event event, bool control, ref sulfur_pane_input_result result)
    {
        if (nativeInput is null)
            return;
        sulfur_input_control key;
        if (sulfur_input_control_get(nativeInput, event.device_id, event.control_index, &key) != SULFUR_STATUS_SUCCESS)
            return;
        uint code = key.meaning != 0 ? key.meaning : key.native_code;
        if (!control && roomKey(code))
        {
            result.consumed = true;
            return;
        }
        GizmoTool chosen;
        bool choose;
        switch (code)
        {
            case keyQ: chosen = GizmoTool.select; choose = !control; break;
            case keyW: chosen = GizmoTool.move; choose = !control; break;
            case keyE: chosen = GizmoTool.rotate; choose = !control; break;
            case keyR: chosen = GizmoTool.scale; choose = !control; break;
            case keyF:
                if (control)
                    return;
                result.consumed = true;
                frameSelection();
                return;
            case keyD:
                if (!control)
                    return;
                result.consumed = true;
                if (listener !is null)
                    listener.viewportCommand(ViewportCommand.duplicateSelection);
                return;
            case keyDelete:
                result.consumed = true;
                if (listener !is null)
                    listener.viewportCommand(ViewportCommand.deleteSelection);
                return;
            case keyEscape:
                result.consumed = true;
                if (drag == Drag.gizmo && selected != size_t.max)
                {
                    foreach (pose; poses)
                    {
                        setTransform(pose.row, pose.start);
                        if (listener !is null)
                            listener.viewportTransformChanged(pose.row, pose.start, false);
                    }
                }
                else if (drag == Drag.collider && selected != size_t.max)
                {
                    colliders[selected] = colliderStart;
                    if (listener !is null)
                        listener.viewportColliderChanged(selected, colliderEdit(colliderStart), false);
                }
                drag = Drag.none;
                redrawOverlay();
                colliderHandle = -1;
                return;
            default:
                return;
        }
        if (!choose)
            return;
        result.consumed = true;
        setTool(chosen);
        if (listener !is null)
            listener.viewportToolChanged(chosen);
    }

    private void pickAt(double x, double y)
    {
        size_t row = showsGame() ? size_t.max : colliderAt(x - paneX, y - paneY);
        if (row == size_t.max && presented.isValid())
        {
            bool found;
            ScenePresentationHit hit;
            ScenePresentationFailure failure;
            // Pane input is relative to the pane, and picking uses window coordinates.
            const double windowX = x - paneX + bounds.x;
            const double windowY = y - paneY + bounds.y;
            if (picking.pick(presented, windowX, windowY, found, hit, failure) != ScenePresentationStatus.success)
                return;
            if (found)
            {
                if (auto entry = hit.entity.entityIdentifier in nodesByEntity)
                    row = *entry;
            }
        }
        if (listener !is null)
            listener.viewportPick(row == size_t.max ? null : [row], additivePick, rangePick);
    }

    private bool selectionPivot(out double[3] center)
    {
        center = [0, 0, 0];
        size_t count;
        foreach (row; selection)
        {
            double[3] point;
            if (!entityOrigin(row, point))
                continue;
            ++count;
            foreach (i; 0 .. 3)
                center[i] += (point[i] - center[i]) / count;
        }
        return count != 0;
    }

    private void beginGesture()
    {
        poses = null;
        dragSnapping = snapping;
        if (!selectionPivot(pivot))
            return;
        bool[uint] nodes;
        foreach (row; selection)
        {
            uint node;
            if (sceneNodeFor(row, node))
                nodes[node] = true;
        }
        foreach (row; selection)
        {
            DragPose pose;
            pose.row = row;
            pose.start = transforms[row];
            if (!entityOrigin(row, pose.position))
                continue;
            uint node;
            if (sceneNodeFor(row, node))
            {
                if (!selectionRoot(node, nodes, p => sulfur_scene_instance_parent(instance, p)))
                    continue;
                uint parent = sulfur_scene_instance_parent(instance, node);
                if (parent != uint.max)
                {
                    sulfur_mat4d world, geometryWorld;
                    sulfur_vec3d offset, scale;
                    sulfur_quatd rotation;
                    if (sulfur_scene_instance_get_world_f64(instance, parent, &world, &geometryWorld) != SULFUR_STATUS_SUCCESS ||
                        sulfur_transform_decompose_trs_f64(world, &offset, &rotation, &scale) != SULFUR_STATUS_SUCCESS ||
                        scale.x == 0 || scale.y == 0 || scale.z == 0)
                    {
                        poses = null;
                        report("Cannot edit this parent transform.");
                        return;
                    }
                    pose.rotation = [rotation.x, rotation.y, rotation.z, rotation.w];
                    pose.scale = [scale.x, scale.y, scale.z];
                }
            }
            poses ~= pose;
        }
    }

    // --- Gizmos ---

    /// World length of the gizmo's handles, so they keep about the same size on screen.
    private double gizmoLength()
    {
        return distance * 0.18;
    }

    private static immutable double[3][3] worldAxes = [[1, 0, 0], [0, 1, 0], [0, 0, 1]];

    /// The handle of the active gizmo within 8 pixels of the pane point, or -1.
    private int gizmoHandleAt(double x, double y)
    {
        double[3] origin;
        if (selected == size_t.max || (selected in transforms) is null || !selectionPivot(origin))
            return -1;
        double best = 8;
        int axisFound = -1;
        foreach (int axis; 0 .. 3)
        {
            if (!axisEditable(axis))
                continue;
            double[2][] polyline = handlePolyline(origin, axis);
            foreach (index; 1 .. polyline.length)
            {
                double gap = segmentDistance(x, y, polyline[index - 1], polyline[index]);
                if (gap < best)
                {
                    best = gap;
                    axisFound = axis;
                }
            }
        }
        return axisFound;
    }

    /// False for the handles a 2D view leaves out: depth for Move and Scale, and turning out of
    /// the XY plane for Rotate.
    private bool axisEditable(int axis)
    {
        if (!flat())
            return true;
        return tool == GizmoTool.rotate ? axis == 2 : axis != 2;
    }

    /// The handle of `axis` on screen: a line for Move and Scale, a ring for Rotate.
    private double[2][] handlePolyline(double[3] origin, int axis)
    {
        double[2][] points;
        double length = gizmoLength();
        if (tool == GizmoTool.rotate)
        {
            int first = (axis + 1) % 3;
            int second = (axis + 2) % 3;
            foreach (step; 0 .. 49)
            {
                double angle = step * 2 * PI / 48;
                double[3] point = origin;
                point[first] += cos(angle) * length;
                point[second] += sin(angle) * length;
                double[2] screen;
                if (project(point, screen))
                    points ~= screen;
            }
            return points;
        }
        double[3] end = origin;
        end[axis] += length;
        double[2] from, to;
        if (project(origin, from) && project(end, to))
            points = [from, to];
        return points;
    }

    private void dragGizmo(double dx, double dy)
    {
        if (!poses.length || gizmoAxis < 0)
            return;
        double length = gizmoLength();
        double[3] origin = pivot, end = pivot;
        end[gizmoAxis] += length;
        double[2] from, to;
        if (tool == GizmoTool.rotate)
            dragAmount += (dx - dy) * 0.01;
        else if (project(origin, from) && project(end, to))
        {
            double ax = to[0] - from[0], ay = to[1] - from[1];
            double squared = ax * ax + ay * ay;
            if (squared < 1)
                return;
            double along = (dx * ax + dy * ay) / squared * length;
            dragAmount += tool == GizmoTool.move ? along : along / length;
        }
        double amount = dragSnapping.apply(tool, pivot[gizmoAxis], dragAmount);
        foreach (pose; poses)
        {
            auto value = groupTransform(pose.start, pose.position, pivot, tool, gizmoAxis, amount,
                pose.rotation, pose.scale);
            setTransform(pose.row, value);
            if (listener !is null)
                listener.viewportTransformChanged(pose.row, value, false);
        }
    }

    private NavigationOverlay navOverlay;

    void navigation(NavigationOverlay value)
    {
        navOverlay = value;
        redrawOverlay();
    }

    /// A point of the painting plane in the selection's own coordinates.
    private NavPoint flatPoint(double a, double b)
    {
        NavPoint p;
        p[navOverlay.grid.axis(0)] = a * navOverlay.grid.step;
        p[navOverlay.grid.axis(1)] = b * navOverlay.grid.step;
        p[navOverlay.grid.axis(2)] = navOverlay.grid.elevation;
        return p;
    }

    // Transform the local painting plane by the same evaluated node matrix as the selection.
    private bool navigationFrame(out NavPoint origin, out NavPoint u, out NavPoint v)
    {
        auto reference = selected in entities;
        SceneInstanceHandle owner;
        SceneNode node;
        sulfur_mat4d world, geometry;
        if (!reference || instance is null) return false;
        if (!association.entityNode(*reference, owner, node))
        {
            owner = association.entityInstance(*reference);
            if (!owner.isValid() || sceneAccess.nativeInstance(owner) !is instance) return false;
            origin = flatPoint(0, 0);
            u[] = 0;
            v[] = 0;
            u[navOverlay.grid.axis(0)] = navOverlay.grid.step;
            v[navOverlay.grid.axis(1)] = navOverlay.grid.step;
            return true;
        }
        if (sceneAccess.nativeInstance(owner) !is instance ||
            sulfur_scene_instance_get_world_f64(instance, node.value, &world, &geometry) != SULFUR_STATUS_SUCCESS)
            return false;
        NavPoint[3] points;
        Cell[3] axes = [[0,0], [1,0], [0,1]];
        foreach (i, c; axes)
        {
            auto p = flatPoint(c[0], c[1]);
            sulfur_vec3d q;
            if (sulfur_transform_point_f64(world, sulfur_vec3d(p[0], p[1], p[2]), &q) != SULFUR_STATUS_SUCCESS)
                return false;
            points[i] = [q.x, q.y, q.z];
        }
        origin = points[0];
        u[] = points[1][] - origin[];
        v[] = points[2][] - origin[];
        return true;
    }

    private bool gridHit(double x, double y, out Cell c)
    {
        import std.math : round;
        if (navOverlay.ground.columns)
            return groundHit(x, y, c);
        NavPoint origin, u, v, eye, right, up, back, ray, offset;
        if (!navigationFrame(origin, u, v)) return false;
        cameraBasis(eye, right, up, back);
        double scale = projection().unitsPerPixel(1);
        foreach (i; 0 .. 3)
            ray[i] = right[i] * (x - bounds.width * 0.5) * scale +
                up[i] * (bounds.height * 0.5 - y) * scale - back[i];
        offset[] = eye[] - origin[];
        auto normal = cross(u, v);
        double denom = dot(normal, ray);
        if (denom == 0 || -dot(normal, offset) / denom <= 0) return false;
        double a = round(dot(cross(offset, v), ray) / denom);
        double b = round(dot(cross(u, offset), ray) / denom);
        if (!(abs(a) <= 1000000 && abs(b) <= 1000000)) return false;
        c = [cast(int)a, cast(int)b];
        return true;
    }

    /// The cell of the terrain under the pointer.
    private bool groundHit(double x, double y, out Cell c)
    {
        sulfur_mat4d world, local;
        Point eye, ray, ahead, from, to, hit;
        double t;
        pointerRay(x, y, eye, ray);
        ahead[] = eye[] + ray[];
        if (!entityFrame(selected, world, local) || !moved(local, eye, from) || !moved(local, ahead, to))
            return false;
        to[] -= from[];
        if (!navOverlay.ground.raycast(from, to, hit, t))
            return false;
        c = navOverlay.grid.snap(hit);
        return true;
    }

    private void drawNavigation(sulfur_graphics_target* target)
    {
        NavPoint origin, u, v;
        if (!navigationFrame(origin, u, v)) return;
        sulfur_mat4d world, local;
        bool follows = navOverlay.ground.columns && entityFrame(selected, world, local);
        NavPoint at(double a, double b)
        {
            NavPoint p;
            if (follows)
            {
                // A little above the ground, which would cover it in places.
                auto place = flatPoint(a, b);
                double height;
                if (navOverlay.ground.heightAt(place, height))
                    place[navOverlay.ground.up] = height + 0.03 * navOverlay.grid.step;
                if (moved(world, place, p))
                    return p;
            }
            p[] = origin[] + u[] * a + v[] * b;
            return p;
        }
        auto green = sulfur_graphics_color(0.15f, 1, 0.5f, 0.8f);
        auto red = sulfur_graphics_color(1, 0.2f, 0.1f, 0.85f);
        auto amber = sulfur_graphics_color(1, 0.7f, 0.1f, 0.85f);
        auto cyan = sulfur_graphics_color(0.1f, 0.85f, 1, 1);
        auto grid = navOverlay.grid;
        foreach (c, tile; grid.tiles)
        {
            double x = c[0], y = c[1];
            auto tint = !navOverlay.cooked ? amber : c !in navOverlay.allowed ? red : green;
            line(target, at(x-0.44,y-0.44), at(x+0.44,y-0.44), 1, tint);
            line(target, at(x+0.44,y-0.44), at(x+0.44,y+0.44), 1, tint);
            line(target, at(x+0.44,y+0.44), at(x-0.44,y+0.44), 1, tint);
            line(target, at(x-0.44,y+0.44), at(x-0.44,y-0.44), 1, tint);
            if (tile.cost != 1 || tile.headroom > 0)
                line(target, at(x-0.3,y-0.3), at(x+0.3,y+0.3), 2, amber);
        }
        foreach (c; grid.blocked.byKey)
        {
            line(target, at(c[0]-0.4,c[1]-0.4), at(c[0]+0.4,c[1]+0.4), 2, red);
            line(target, at(c[0]-0.4,c[1]+0.4), at(c[0]+0.4,c[1]-0.4), 2, red);
        }
        foreach (a, b; grid.links)
            line(target, at(a[0],a[1]), at(b[0],b[1]), 2, amber);
        foreach (i, c; [grid.start, grid.goal])
            if (i ? grid.hasGoal : grid.hasStart)
            {
                line(target, at(c[0]-0.4,c[1]), at(c[0]+0.4,c[1]), 5, i ? red : cyan);
                line(target, at(c[0],c[1]-0.4), at(c[0],c[1]+0.4), 5, i ? red : cyan);
            }
        NavPoint last;
        foreach (i, p; navOverlay.route.waypoints)
        {
            auto c = grid.snap(p);
            auto current = at(c[0],c[1]);
            if (i) line(target, last, current, 4, cyan);
            last = current;
        }
    }

    // --- Overlay ---

    /// Projects a point of the scene to the pane, as the editor camera sees it.
    private bool project(const double[3] point, out double[2] screen)
    {
        double[3] view;
        if (!toView(point, view) || view[2] > -0.001)
            return false;
        screen = viewToScreen(view);
        return true;
    }

    private bool toView(const double[3] point, out double[3] view)
    {
        double[3] origin, right, up, back;
        cameraBasis(origin, right, up, back);
        double[3] offset;
        foreach (axis; 0 .. 3)
            offset[axis] = point[axis] - origin[axis];
        view = [dot(offset, right), dot(offset, up), dot(offset, back)];
        return true;
    }

    private double[2] viewToScreen(const double[3] view)
    {
        return projection().project(view);
    }

    private void line(sulfur_graphics_target* target, const double[3] from, const double[3] to, float thickness,
        sulfur_graphics_color color)
    {
        double[3] a, b;
        toView(from, a);
        toView(to, b);
        double near = distance * 0.002 > 0.01 ? distance * 0.002 : 0.01;
        if (a[2] > -near && b[2] > -near)
            return;
        if (a[2] > -near || b[2] > -near)
        {
            double t = (-near - a[2]) / (b[2] - a[2]);
            double[3] cut;
            foreach (axis; 0 .. 3)
                cut[axis] = a[axis] + (b[axis] - a[axis]) * t;
            if (a[2] > -near)
                a = cut;
            else
                b = cut;
        }
        double[2] p = viewToScreen(a), q = viewToScreen(b);
        cast(void) sulfur_graphics_stroke_line(target, cast(float) p[0], cast(float) p[1], cast(float) q[0],
            cast(float) q[1], thickness, color);
    }

    private void drawOverlay(GraphicsFrame frame)
    {
        auto sulfurFrame = cast(SulfurGraphicsFrame) frame;
        sulfur_graphics_target* target = sulfurFrame is null ? null : sulfurFrame.nativeTarget();
        if (target is null || instance is null)
            return;
        GraphicsExtent extent = frame.extent();
        cast(void) sulfur_graphics_set_orthographic(target, 0, cast(float) extent.width, 0, cast(float) extent.height);
        if (previewing && !showPreviewGrid)
            return;
        if (showsGame())
        {
            drawGameFrame(target, extent);
            return;
        }
        const status = grid.draw(graphicsAccess.nativeGraphics(), target, extent, frame.scale(),
            GridKey(this.target, distance, yaw, pitch, dimension, bounds, extent, frame.scale()),
            (sulfur_graphics_target* layer) {
                cast(void) sulfur_graphics_set_orthographic(layer, 0, cast(float) extent.width, 0,
                    cast(float) extent.height);
                if (!roomActive || brush.snap)
                    drawGrid(layer);
            });
        if (status != SULFUR_STATUS_SUCCESS)
            report("Could not replay the viewport's grid: " ~ status.to!string);
        if (!previewing)
        {
            if (navOverlay !is null) drawNavigation(target);
            if (roomActive && !flat())
                drawBuild(target);
            // The outlines of a whole building would hide what is being built.
            if (!roomActive)
                drawColliders(target);
            if (!roomActive)
                drawSelection(target);
            if (selection.length == 1 && !roomActive)
                drawColliderHandles(target);
            if (roomActive && !flat())
                drawBuildBand(target);
            if (drag == Drag.pick)
            {
                float x = cast(float)(pressX - paneX), y = cast(float)(pressY - paneY);
                float u = cast(float)(lastX - paneX), v = cast(float)(lastY - paneY);
                auto color = sulfur_graphics_color(1, 0.62f, 0.15f, 1);
                foreach (a; [x, u])
                    cast(void) sulfur_graphics_stroke_line(target, a, y, a, v, 1, color);
                foreach (b; [y, v])
                    cast(void) sulfur_graphics_stroke_line(target, x, b, u, b, 1, color);
            }
        }
    }

    /// The edge of the game's window, the area outside it, and the camera and window shape shown.
    private void drawGameFrame(sulfur_graphics_target* target, GraphicsExtent extent)
    {
        auto frame = fitGameFrame(gameFrame, bounds.width, bounds.height);
        float width = extent.width, height = extent.height;
        float left = frame.x, top = frame.y;
        float right = left + frame.width, bottom = top + frame.height;
        auto outside = sulfur_graphics_color(0.09f, 0.1f, 0.12f, 1);
        auto edge = sulfur_graphics_color(1, 0.62f, 0.15f, 1);
        cast(void) sulfur_graphics_fill_rect(target, 0, 0, width, top, outside);
        cast(void) sulfur_graphics_fill_rect(target, 0, bottom, width, height - bottom, outside);
        cast(void) sulfur_graphics_fill_rect(target, 0, top, left, bottom - top, outside);
        cast(void) sulfur_graphics_fill_rect(target, right, top, width - right, bottom - top, outside);
        cast(void) sulfur_graphics_fill_rect(target, left - 2, top - 2, right - left + 4, 2, edge);
        cast(void) sulfur_graphics_fill_rect(target, left - 2, bottom, right - left + 4, 2, edge);
        cast(void) sulfur_graphics_fill_rect(target, left - 2, top, 2, bottom - top, edge);
        cast(void) sulfur_graphics_fill_rect(target, right, top, 2, bottom - top, edge);
        string caption = "Game camera: " ~ gameCameraName ~ "   |   " ~ gameFrame.name;
        cast(void) sulfur_graphics_draw_text(target, caption.toStringz, 10, 18, 12, width - 20,
            sulfur_graphics_color(0.95f, 0.97f, 1, 1));
    }

    /// The ground grid (XZ) toward 3D, and the XY plane toward 2D, with the world axes.
    private void drawGrid(sulfur_graphics_target* target)
    {
        double step = roomActive ? brush.step : 1;
        while (!roomActive && distance / step > 60)
            step *= 10;
        int count = 30;
        double extent = step * count;
        // The grid's two axes: X and Z on the ground, or X and Y facing the 2D camera.
        int across = 0, along = dimension < 0.5 ? 1 : 2, normal = dimension < 0.5 ? 2 : 1;
        if (roomActive)
        {
            normal = brush.normal;
            across = (normal + 1) % 3;
            along = (normal + 2) % 3;
        }
        double centerA = cast(long)(this.target[across] / step) * step;
        double centerB = cast(long)(this.target[along] / step) * step;
        auto minor = sulfur_graphics_color(0.55f, 0.58f, 0.65f, 0.16f);
        auto major = sulfur_graphics_color(0.6f, 0.63f, 0.7f, 0.32f);
        double[3] point(double a, double b, double n = 0)
        {
            double[3] result = 0;
            result[across] = a;
            result[along] = b;
            result[normal] = n + (roomActive ? brush.level : 0);
            return result;
        }
        foreach (index; -count .. count + 1)
        {
            double a = centerA + index * step;
            double b = centerB + index * step;
            bool aMajor = cast(long)(a / step) % 10 == 0;
            bool bMajor = cast(long)(b / step) % 10 == 0;
            if (abs(a) > step / 2)
                line(target, point(a, centerB - extent), point(a, centerB + extent), 1, aMajor ? major : minor);
            if (abs(b) > step / 2)
                line(target, point(centerA - extent, b), point(centerA + extent, b), 1, bMajor ? major : minor);
        }
        static immutable float[3][3] colors = [[0.9f, 0.3f, 0.3f], [0.4f, 0.85f, 0.4f], [0.3f, 0.5f, 0.95f]];
        line(target, point(centerA - extent, 0), point(centerA + extent, 0), 2,
            sulfur_graphics_color(colors[across][0], colors[across][1], colors[across][2], 0.85f));
        line(target, point(0, centerB - extent), point(0, centerB + extent), 2,
            sulfur_graphics_color(colors[along][0], colors[along][1], colors[along][2], 0.85f));
        if (!flat())
            line(target, point(0, 0), point(0, 0, step * 3), 2,
                sulfur_graphics_color(colors[normal][0], colors[normal][1], colors[normal][2], 0.85f));
    }

    private void drawSelection(sulfur_graphics_target* target)
    {
        if (selected == size_t.max)
            return;
        foreach (row; selection)
            drawHighlight(target, row);
        drawGizmo(target);
    }

    private void drawHighlight(sulfur_graphics_target* target, size_t row)
    {
        uint node;
        sulfur_aabbd box;
        auto color = sulfur_graphics_color(1, 0.62f, 0.15f, 0.95f);
        if (sceneNodeFor(row, node) && subtreeBounds(node, box))
        {
            double[3][8] corners;
            foreach (index; 0 .. 8)
                corners[index] = [(index & 1) ? box.max.x : box.min.x, (index & 2) ? box.max.y : box.min.y,
                    (index & 4) ? box.max.z : box.min.z];
            foreach (index; 0 .. 8)
            {
                foreach (bit; [1, 2, 4])
                {
                    if ((index & bit) == 0)
                        line(target, corners[index], corners[index | bit], 1.5f, color);
                }
            }
        }
        else
        {
            double[3] origin;
            double[2] point;
            if (!entityOrigin(row, origin) || !project(origin, point))
                return;
            float x = cast(float) point[0], y = cast(float) point[1];
            cast(void) sulfur_graphics_stroke_line(target, x - 5, y, x + 5, y, 2, color);
            cast(void) sulfur_graphics_stroke_line(target, x, y - 5, x, y + 5, 2, color);
        }
    }

    private void drawGizmo(sulfur_graphics_target* target)
    {
        double[3] origin;
        if (tool == GizmoTool.select || !selectionPivot(origin))
            return;
        static immutable float[3][3] colors = [[0.95f, 0.3f, 0.3f], [0.35f, 0.9f, 0.35f], [0.3f, 0.55f, 1]];
        foreach (int axis; 0 .. 3)
        {
            if (!axisEditable(axis))
                continue;
            bool active = drag == Drag.gizmo && gizmoAxis == axis;
            auto color = active ? sulfur_graphics_color(1, 0.9f, 0.2f, 1) :
                sulfur_graphics_color(colors[axis][0], colors[axis][1], colors[axis][2], 1);
            double[2][] polyline = handlePolyline(origin, axis);
            foreach (index; 1 .. polyline.length)
                cast(void) sulfur_graphics_stroke_line(target, cast(float) polyline[index - 1][0],
                    cast(float) polyline[index - 1][1], cast(float) polyline[index][0], cast(float) polyline[index][1],
                    3, color);
            if (polyline.length == 2)
            {
                float size = tool == GizmoTool.scale ? 9 : 7;
                cast(void) sulfur_graphics_fill_rect(target, cast(float) polyline[1][0] - size / 2,
                    cast(float) polyline[1][1] - size / 2, size, size, color);
            }
        }
    }

    private static double propertyNumber(JSONValue properties, string key, double fallback)
    {
        if (properties.type != JSONType.object)
            return fallback;
        auto value = key in properties.object;
        if (value is null)
            return fallback;
        if (value.type == JSONType.float_)
            return value.floating;
        if (value.type == JSONType.integer)
            return value.integer;
        if (value.type == JSONType.uinteger)
            return value.uinteger;
        return fallback;
    }

    private static ViewportCollider readViewportCollider(JSONValue properties)
    {
        ViewportCollider collider;
        collider.shape = cast(int) propertyNumber(properties, "shape", 0);
        collider.radius = propertyNumber(properties, "radius", 0.5);
        collider.halfX = propertyNumber(properties, "halfX", 0.5);
        collider.halfY = propertyNumber(properties, "halfY", 0.5);
        collider.halfZ = propertyNumber(properties, "halfZ", 0.5);
        collider.x = propertyNumber(properties, "x", 0);
        collider.y = propertyNumber(properties, "y", 0);
        collider.z = propertyNumber(properties, "z", 0);
        collider.normalX = propertyNumber(properties, "normalX", 0);
        collider.normalY = propertyNumber(properties, "normalY", 1);
        collider.normalZ = propertyNumber(properties, "normalZ", 0);
        collider.planeOffset = propertyNumber(properties, "planeOffset", 0);
        return collider;
    }

    private static ColliderEdit colliderEdit(const ViewportCollider collider)
    {
        ColliderEdit edit;
        edit.radius = collider.radius;
        edit.half = [collider.halfX, collider.halfY, collider.halfZ];
        edit.offset = [collider.x, collider.y, collider.z];
        return edit;
    }

    private double[3] rotatePoint(const double[4] rotation, const double[3] point)
    {
        double[4] vector = [point[0], point[1], point[2], 0];
        double[4] conjugate = [-rotation[0], -rotation[1], -rotation[2], rotation[3]];
        double[4] rotated = multiply(multiply(rotation, vector), conjugate);
        return [rotated[0], rotated[1], rotated[2]];
    }

    private bool colliderWorld(size_t row, const double[3] local, out double[3] world)
    {
        auto transform = row in transforms;
        if (transform is null)
            return false;
        double[3] scaled = [
            local[0] * transform.scale[0],
            local[1] * transform.scale[1],
            local[2] * transform.scale[2],
        ];
        double[3] turned = rotatePoint(transform.rotation, scaled);
        world = [
            transform.translation[0] + turned[0],
            transform.translation[1] + turned[1],
            transform.translation[2] + turned[2],
        ];
        return true;
    }

    private double[3] colliderCenter(size_t row, const ViewportCollider collider)
    {
        double[3] world;
        if (!colliderWorld(row, [collider.x, collider.y, collider.z], world))
            return [0, 0, 0];
        return world;
    }

    private void strokeWorld(sulfur_graphics_target* target, const double[3] from, const double[3] to,
        float thickness, sulfur_graphics_color color)
    {
        line(target, from, to, thickness, color);
    }

    private void drawColliderShape(sulfur_graphics_target* target, size_t row, const ViewportCollider collider,
        sulfur_graphics_color color)
    {
        double[3] center = colliderCenter(row, collider);
        if (collider.shape == 2)
        {
            double[3][8] corners;
            foreach (index; 0 .. 8)
            {
                double[3] local = [
                    collider.x + ((index & 1) ? collider.halfX : -collider.halfX),
                    collider.y + ((index & 2) ? collider.halfY : -collider.halfY),
                    collider.z + ((index & 4) ? collider.halfZ : -collider.halfZ),
                ];
                if (!colliderWorld(row, local, corners[index]))
                    return;
            }
            foreach (index; 0 .. 8)
            {
                foreach (bit; [1, 2, 4])
                {
                    if ((index & bit) == 0)
                        strokeWorld(target, corners[index], corners[index | bit], 1.5f, color);
                }
            }
            return;
        }
        if (collider.shape == 4)
        {
            double[3] normal = [collider.normalX, collider.normalY, collider.normalZ];
            double length = sqrt(normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2]);
            if (length < 1e-9)
                normal = [0, 1, 0];
            else
            {
                normal[0] /= length;
                normal[1] /= length;
                normal[2] /= length;
            }
            double[3] helper = abs(normal[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0];
            double[3] across = cross(normal, helper);
            double acrossLength = sqrt(across[0] * across[0] + across[1] * across[1] + across[2] * across[2]);
            foreach (axis; 0 .. 3)
                across[axis] /= acrossLength == 0 ? 1 : acrossLength;
            double[3] along = cross(normal, across);
            double extent = 4;
            double[3] origin = center;
            foreach (axis; 0 .. 3)
                origin[axis] += normal[axis] * collider.planeOffset;
            double[3][4] corners;
            corners[0] = origin;
            corners[1] = origin;
            corners[2] = origin;
            corners[3] = origin;
            foreach (axis; 0 .. 3)
            {
                corners[0][axis] += -across[axis] * extent - along[axis] * extent;
                corners[1][axis] += across[axis] * extent - along[axis] * extent;
                corners[2][axis] += across[axis] * extent + along[axis] * extent;
                corners[3][axis] += -across[axis] * extent + along[axis] * extent;
            }
            foreach (index; 0 .. 4)
                strokeWorld(target, corners[index], corners[(index + 1) % 4], 1.5f, color);
            return;
        }
        double radius = collider.shape == 3 ? collider.radius : collider.radius;
        if (collider.shape == 3)
        {
            double[3] topLocal = [collider.x, collider.y + collider.halfY, collider.z];
            double[3] bottomLocal = [collider.x, collider.y - collider.halfY, collider.z];
            double[3] top, bottom;
            if (!colliderWorld(row, topLocal, top) || !colliderWorld(row, bottomLocal, bottom))
                return;
            drawCircle(target, top, radius, color);
            drawCircle(target, bottom, radius, color);
            foreach (axis; 0 .. 2)
            {
                double[3] offset = axis == 0 ? [radius, 0, 0] : [0, 0, radius];
                double[3] a = top, b = bottom;
                foreach (i; 0 .. 3)
                {
                    a[i] += offset[i];
                    b[i] += offset[i];
                }
                strokeWorld(target, a, b, 1.5f, color);
                foreach (i; 0 .. 3)
                {
                    a[i] -= 2 * offset[i];
                    b[i] -= 2 * offset[i];
                }
                strokeWorld(target, a, b, 1.5f, color);
            }
            return;
        }
        drawCircle(target, center, radius, color);
    }

    private void drawCircle(sulfur_graphics_target* target, const double[3] center, double radius,
        sulfur_graphics_color color)
    {
        double[3] previous;
        bool have;
        foreach (step; 0 .. 33)
        {
            double angle = step * 2 * PI / 32;
            double[3] point = [center[0] + cos(angle) * radius, center[1], center[2] + sin(angle) * radius];
            if (have)
                strokeWorld(target, previous, point, 1.5f, color);
            previous = point;
            have = true;
        }
        have = false;
        foreach (step; 0 .. 33)
        {
            double angle = step * 2 * PI / 32;
            double[3] point = [center[0] + cos(angle) * radius, center[1] + sin(angle) * radius, center[2]];
            if (have)
                strokeWorld(target, previous, point, 1.5f, color);
            previous = point;
            have = true;
        }
    }

    private void drawColliders(sulfur_graphics_target* target)
    {
        foreach (row, collider; colliders)
        {
            bool active = selection.canFind(row);
            auto color = active ? sulfur_graphics_color(0.2f, 0.85f, 0.95f, 0.95f) :
                sulfur_graphics_color(0.25f, 0.7f, 0.8f, 0.7f);
            drawColliderShape(target, row, collider, color);
        }
    }

    private size_t colliderAt(double x, double y)
    {
        size_t found = size_t.max;
        double best = 8;
        foreach (row, collider; colliders)
        {
            double[3] center = colliderCenter(row, collider);
            double[2] screen;
            if (!project(center, screen))
                continue;
            double gap = sqrt((screen[0] - x) * (screen[0] - x) + (screen[1] - y) * (screen[1] - y));
            double radius = collider.shape == 2 ?
                sqrt(collider.halfX * collider.halfX + collider.halfY * collider.halfY +
                    collider.halfZ * collider.halfZ) :
                collider.radius;
            double[3] edge = center;
            edge[0] += radius;
            double[2] rim;
            double reach = project(edge, rim) ?
                sqrt((rim[0] - screen[0]) * (rim[0] - screen[0]) + (rim[1] - screen[1]) * (rim[1] - screen[1])) : 12;
            if (gap <= reach + 6 && gap < best + reach)
            {
                best = gap;
                found = row;
            }
        }
        return found;
    }

    private int colliderHandleAt(double x, double y)
    {
        auto collider = selected in colliders;
        if (selected == size_t.max || collider is null)
            return -1;
        double best = 8;
        int found = -1;
        foreach (int handle; 0 .. 6)
        {
            double[3] point;
            if (!colliderHandlePoint(selected, *collider, handle, point))
                continue;
            double[2] screen;
            if (!project(point, screen))
                continue;
            double gap = sqrt((screen[0] - x) * (screen[0] - x) + (screen[1] - y) * (screen[1] - y));
            if (gap < best)
            {
                best = gap;
                found = handle;
            }
        }
        return found;
    }

    private bool colliderHandlePoint(size_t row, const ViewportCollider collider, int handle, out double[3] point)
    {
        double[3] local = [collider.x, collider.y, collider.z];
        if (handle < 3)
        {
            if (collider.shape == 0 || collider.shape == 1)
                local[handle] += collider.radius;
            else if (handle == 0)
                local[0] += collider.halfX;
            else if (handle == 1)
                local[1] += collider.shape == 3 ? collider.halfY : collider.halfY;
            else
                local[2] += collider.halfZ;
        }
        return colliderWorld(row, local, point);
    }

    private void drawColliderHandles(sulfur_graphics_target* target)
    {
        auto collider = selected in colliders;
        if (tool != GizmoTool.select || selected == size_t.max || collider is null)
            return;
        static immutable float[3][3] colors = [[0.95f, 0.3f, 0.3f], [0.35f, 0.9f, 0.35f], [0.3f, 0.55f, 1]];
        double[3] center = colliderCenter(selected, *collider);
        foreach (int handle; 0 .. 6)
        {
            double[3] point;
            if (!colliderHandlePoint(selected, *collider, handle, point))
                continue;
            double[2] from, to;
            if (!project(center, from) || !project(point, to))
                continue;
            int axis = handle % 3;
            bool active = drag == Drag.collider && colliderHandle == handle;
            auto color = active ? sulfur_graphics_color(1, 0.9f, 0.2f, 1) :
                sulfur_graphics_color(colors[axis][0], colors[axis][1], colors[axis][2], handle < 3 ? 1 : 0.7f);
            if (handle < 3)
                cast(void) sulfur_graphics_stroke_line(target, cast(float) from[0], cast(float) from[1],
                    cast(float) to[0], cast(float) to[1], 2, color);
            float size = handle < 3 ? 8 : 6;
            cast(void) sulfur_graphics_fill_rect(target, cast(float) to[0] - size / 2, cast(float) to[1] - size / 2,
                size, size, color);
        }
    }

    private void dragCollider(double dx, double dy)
    {
        auto collider = selected in colliders;
        if (collider is null || colliderHandle < 0)
            return;
        double[3] origin = colliderCenter(selected, *collider);
        int axis = colliderHandle % 3;
        double[3] end = origin;
        end[axis] += 1;
        double[2] from, to;
        if (!project(origin, from) || !project(end, to))
            return;
        double ax = to[0] - from[0], ay = to[1] - from[1];
        double squared = ax * ax + ay * ay;
        if (squared < 1)
            return;
        double along = (dx * ax + dy * ay) / squared;
        ViewportCollider next = *collider;
        if (colliderHandle >= 3)
        {
            dragAmount += along;
            if (axis == 0)
                next.x = colliderStart.x + dragAmount;
            else if (axis == 1)
                next.y = colliderStart.y + dragAmount;
            else
                next.z = colliderStart.z + dragAmount;
        }
        else
        {
            dragAmount += along;
            double size = (collider.shape == 0 || collider.shape == 1 || (collider.shape == 3 && axis != 1) ?
                colliderStart.radius : axis == 0 ? colliderStart.halfX : axis == 1 ? colliderStart.halfY :
                colliderStart.halfZ) + dragAmount;
            if (size < 0.01)
                size = 0.01;
            if (collider.shape == 0 || collider.shape == 1 || (collider.shape == 3 && axis != 1))
                next.radius = size;
            else if (axis == 0)
                next.halfX = size;
            else if (axis == 1)
                next.halfY = size;
            else
                next.halfZ = size;
        }
        colliders[selected] = next;
        redrawOverlay();
        if (listener !is null)
            listener.viewportColliderChanged(selected, colliderEdit(next), false);
    }
}

private double dot(const double[3] a, const double[3] b)
{
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

private double[3] cross(const double[3] a, const double[3] b)
{
    return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
}

/// Hamilton product of quaternions (x, y, z, w): `a` applied after `b`.
private double segmentDistance(double x, double y, const double[2] a, const double[2] b)
{
    double dx = b[0] - a[0], dy = b[1] - a[1];
    double squared = dx * dx + dy * dy;
    double t = squared == 0 ? 0 : ((x - a[0]) * dx + (y - a[1]) * dy) / squared;
    t = t < 0 ? 0 : t > 1 ? 1 : t;
    double px = a[0] + dx * t - x, py = a[1] + dy * t - y;
    return sqrt(px * px + py * py);
}
