// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.entity_api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.types : Component, Editable, Property, PropertyValue;
import bluelava.modules.scene.api;
public import bluelava.core.navigation;

@Component(navigationType)
struct SceneNavigationComponent
{
    @Property("surface") string surface;

    Route query(NavPoint from, NavPoint destination, double radius, double height)
    {
        try
        {
            auto map = Navigation.load(surface);
            return map.path(map.snap(from), map.snap(destination), radius, height);
        }
        catch (Exception) { return Route.init; }
    }
}

/// Relationship from an entity placed in another entity's scene, through `SceneNodeComponent` or
/// `SceneMountComponent`, to that entity, which holds the scene instance.
enum sceneHostRelationship = "bluelava.scene.host";

/// Relationship from an entity that holds a scene instance to the camera the scene starts with: an
/// entity placed in that scene whose representation has a viewpoint. The scene binds the viewpoint once
/// the camera is placed, so its views, and cutscenes that name no camera, show what the camera sees and
/// follow it. The scene can still bind another viewpoint later. Without the relationship, or once the
/// camera is destroyed, the scene keeps the viewpoint it binds itself.
enum sceneCameraRelationship = "bluelava.scene.camera";

/// `SceneTransformComponent.authority`: the scene drives the transform, and the component reports it.
enum sceneAuthority = "scene";

/// `SceneTransformComponent.authority`: gameplay drives the transform, and the scene follows it.
enum gameplayAuthority = "gameplay";
enum physicsAuthority = "physics";

/// Gives an entity its own instance of the scene stored at `scene`, created in the entity's domain
/// and in the domain's coordinate convention. The instance exists while the entity holds the
/// component; changing `scene` replaces it, and an empty `scene` holds no instance. An entity that
/// holds the world of a domain, or one floor of it, holds this component, and the entities placed in
/// that world relate to it through `sceneHostRelationship`.
@Component("bluelava.scene.instance")
struct SceneInstanceComponent
{
    @Editable
    @Property("scene")
    string scene;
    @Editable SceneAxis rightAxis, upAxis, frontAxis;
    @Editable double unitMeters = 0;
}

/// Shows the entity's own scene (`SceneInstanceComponent`) across the whole window while the entity is
/// active and its domain is running or paused. The scene is seen through the viewpoint it binds,
/// which `sceneCameraRelationship` can choose, so
/// no script or cutscene is needed. Views are drawn lowest `stackingOrder` first and the UI is at 0,
/// so a negative order keeps the scene behind the menus and the HUD. The active
/// `bluelava.scene.presentation` provider draws the view; without a window there is none.
@Component("bluelava.scene.view")
struct SceneViewComponent
{
    @Editable bool enabled = true;
    @Editable int stackingOrder = -10;
}

/// Optional per-instance overrides. Sulfur applies occlusion, bloom, tone mapping and
/// display color adjustment in that order. "inherit" leaves the document's fog binding alone.
@Component("bluelava.scene.effects")
struct SceneEffectsComponent
{
    @Editable string fogMode = "inherit";
    @Editable float visibilityRange = 50;
    @Editable float fogRed = 1, fogGreen = 1, fogBlue = 1;
    @Editable bool ambientOcclusion;
    @Editable float occlusionRadius = 0.5f, occlusionIntensity = 1, occlusionBias = 0.02f;
    @Editable uint occlusionSamples = 16;
    @Editable bool depthAwareFilter = true;
    @Editable bool bloom;
    @Editable float bloomThreshold = 1, bloomKnee = 0.5f, bloomIntensity = 0.6f, bloomSpread = 3;
    @Editable uint bloomPasses = 2;
    @Editable string toneMap = "none";
    @Editable bool colorAdjustment;
    @Editable float brightness = 1, contrast = 1, saturation = 1;
    @Editable float tintRed = 1, tintGreen = 1, tintBlue = 1;

    string problem() const
    {
        import std.algorithm : canFind;
        if (!["inherit", "off", "linear", "exponential"].canFind(fogMode)) return "Unknown fog mode.";
        if (!["none", "reinhard", "aces"].canFind(toneMap)) return "Unknown tone map.";
        if (!(visibilityRange > 0 && visibilityRange <= 1e30f)) return "Use a fog range above zero and at most 1e30.";
        foreach (v; [fogRed, fogGreen, fogBlue])
            if (!(v >= 0 && v <= 1)) return "Fog color channels must be between 0 and 1.";
        if (!(occlusionRadius > 0 && occlusionRadius <= 1e6f && occlusionBias >= 0 && occlusionBias <= 1e6f))
            return "Occlusion radius must be positive and bias nonnegative, both at most 1000000.";
        if (!(occlusionIntensity >= 0 && occlusionIntensity <= 8 && occlusionSamples >= 4 && occlusionSamples <= 32))
            return "Use occlusion intensity 0–8 and 4–32 samples.";
        if (!(bloomThreshold >= 0 && bloomThreshold <= 1e6f && bloomKnee >= 0 && bloomKnee <= 1e6f))
            return "Bloom threshold and knee must be between 0 and 1000000.";
        if (!(bloomIntensity >= 0 && bloomIntensity <= 64 && bloomSpread >= 0.5 && bloomSpread <= 6 &&
            bloomPasses >= 1 && bloomPasses <= 4)) return "Use bloom intensity 0–64, spread 0.5–6 and 1–4 passes.";
        foreach (v; [brightness, contrast, saturation, tintRed, tintGreen, tintBlue])
            if (!(v >= 0 && v <= 16)) return "Color adjustments must be between 0 and 16.";
        return null;
    }
}

/// Override the lights in an entity's representation. The transform positions the light.
@Component("bluelava.scene.light")
struct SceneLightComponent
{
    @Editable bool enabled = true;
    @Editable string lightType = "point";
    @Editable float red = 1, green = 1, blue = 1, intensity = 1;
    @Editable float range = 10, minimumDistance = 0;
    @Editable float directionX = 0, directionY = 0, directionZ = -1;
    @Editable float innerCone = 0.3f, outerCone = 0.6f;
    @Editable string areaShape = "rectangle";
    @Editable float width = 1, height = 1, radius = 0.5f;
    @Editable bool doubleSided, shadows;
    @Editable float shadowIntensity = 1;

    string problem() const
    {
        import std.algorithm : canFind;
        import std.math : isFinite;
        if (!["point", "directional", "spot", "ambient", "area"].canFind(lightType)) return "Unknown light type.";
        if (!["rectangle", "disk", "sphere"].canFind(areaShape)) return "Unknown area shape.";
        static foreach (field; this.tupleof)
            static if (is(typeof(field) : float))
                if (!isFinite(cast(float) field)) return "Light values must be finite.";
        foreach (v; [red, green, blue, shadowIntensity])
            if (!(v >= 0 && v <= 1)) return "Light color and shadow strength must be between 0 and 1.";
        if (intensity < 0 || range < 0 || minimumDistance < 0) return "Intensity and distances cannot be negative.";
        if (directionX == 0 && directionY == 0 && directionZ == 0) return "Light direction cannot be zero.";
        if (innerCone < 0 || outerCone < innerCone || outerCone > 1.5707964f)
            return "Use cone angles in radians from zero to pi/2, inner no larger than outer.";
        if (width <= 0 || height <= 0 || radius <= 0) return "Area dimensions must be positive.";
        return null;
    }
}

/// Represents an entity by the authored node named `node` in the scene instance of its host. The
/// node stays part of the host's scene: binding it neither creates nor removes anything in the scene.
@Component("bluelava.scene.node")
struct SceneNodeComponent
{
    @Editable
    @Property("node")
    string node;
}

/// Places the scene stored at `scene` into the scene instance of the entity's host, beneath the node
/// named `parent` or at the top of the host's scene when `parent` is empty. Many entities share one
/// host instance this way, so one presentation draws them all. Changing `scene` swaps the placed
/// scene in place; removing the component or destroying the entity removes it from the host.
@Component("bluelava.scene.mount")
struct SceneMountComponent
{
    @Editable
    @Property("scene")
    string scene;

    @Editable
    @Property("parent")
    string parent;

    /// Optional named clip to start once when this representation is placed.
    @Editable @Property("defaultAnimation")
    string defaultAnimation;
    @Editable @Property("loopAnimation")
    bool loopAnimation;

    /// Imported mesh and skeleton node names. Keep the asset's joint weights and bind matrices.
    @Editable string skinNode;
    @Editable string skeletonRoot;
    /// Comma-separated channel=weight overrides applied after animation sampling.
    @Editable string morphWeights;
    /// Mesh node names from near to far and increasing distances in host units.
    @Editable string lodMeshes;
    @Editable string lodThresholds;
}

/// The local transform of the node that represents the entity: the bound node, the placed scene's
/// node, or, for an entity's own instance, the instance's root. Values are in the coordinates of the
/// node's parent, as Sulfur Scene defines them.
///
/// `authority` decides which side drives the transform; the other only follows, so they never fight:
/// - `sceneAuthority` (the default): the scene, including its animations and sensors, drives the node,
///   and the component is overwritten with the evaluated transform each frame. Attaching the
///   component therefore never moves anything.
/// - `gameplayAuthority`: gameplay writes the component, and its values are written to the node when
///   they change and whenever the node is bound or placed again.
/// Switching from scene to gameplay authority keeps the last evaluated transform, so gameplay starts
/// from where the scene left the node.
@Component("bluelava.scene.transform")
struct SceneTransformComponent
{
    @Editable
    @Property("authority")
    string authority = sceneAuthority;

    @Editable double translationX = 0;
    @Editable double translationY = 0;
    @Editable double translationZ = 0;
    @Editable double rotationX = 0;
    @Editable double rotationY = 0;
    @Editable double rotationZ = 0;
    @Editable double rotationW = 1;
    @Editable double scaleX = 1;
    @Editable double scaleY = 1;
    @Editable double scaleZ = 1;
}

/// Colors this placement's surfaces. While the entity holds the component, the base color of every mesh
/// in its representation (its node and the nodes beneath it, or its whole instance) is replaced, except
/// where another entity is placed. The rest of each surface's material, including its textures, is
/// kept as it was when the color was applied, and textures and vertex colors combine with the color as
/// they do with the shared one. The scene resource, its shared materials and its other placements stay
/// unchanged, and removing the component shows the shared material again. Channels are sRGB, from 0 to 1.
@Component("bluelava.scene.material")
struct SceneMaterialComponent
{
    @Editable double baseColorRed = 1;
    @Editable double baseColorGreen = 1;
    @Editable double baseColorBlue = 1;
    /// Optional shared PBR asset. A negative section applies to every section.
    @Editable string surface;
    @Editable int section = -1;
}

@Component("bluelava.scene.environment")
struct SceneEnvironmentComponent
{
    @Editable string source = "panorama";
    @Editable string texture;
    @Editable bool enabled = true;
    @Editable bool backgroundVisible = true;
    @Editable bool includeAmbient = true;
    @Editable float rotationX = 0, rotationY = 0, rotationZ = 0, rotationW = 1;
    @Editable float intensity = 1;
    @Editable float diffuseIntensity = 1;
    @Editable float specularIntensity = 1;
    @Editable float backgroundIntensity = 1;
    @Editable float exposureEV = 0;
}

/// A particle emitter on the node that represents the entity, simulated in the scene's instance at
/// its domain's simulation time and drawn by the instance's presentations. The emitter sits at
/// `offset` from that node. Distances are in the node's coordinates, times in seconds and angles in
/// radians.
///
/// `shape` is `point`, `line`, `box`, `sphere`, `cone` or `disc`, sized by the dimensions as Sulfur
/// Scene defines them. `space` is `world`, where particles keep the frame they were born in, or
/// `local`, where they move with the node. `planar` keeps particles in the emitter's XY plane and
/// spreads their direction within it. Each particle gets the velocity plus `speed` along a direction
/// within `angularSpread` of `direction`, accelerates by `gravity` plus `acceleration`, loses
/// `damping` units of speed and `angularDamping` radians per second of turning each second, and turns
/// at `angularVelocity` from `rotation` about `spinAxis`. Each `...Variation` widens its value
/// uniformly on either side for every particle. `timeScale` speeds up the emitter's whole simulation;
/// damped or curve-driven particles advance in `step` seconds of particle time, so the frame rate does
/// not change them. `seed`, when `seeded`, repeats the same particles on every restart.
///
/// Over its lifetime a particle's size is scaled by `sizeStart`, `sizeMiddle` at half its life and
/// `sizeEnd`, and its color (linear RGBA, multiplied with the mesh's material) blends from the start
/// to the end color. The curves multiply these by authored points: `sizeCurve`, `velocityCurve` and
/// `angularVelocityCurve` take a number `value` and `colorCurve` a `[red, green, blue, alpha]` value.
/// Each point has a `time` in normalized age from 0 to 1, in increasing order, and an `interpolation`
/// of `constant`, `linear` (the default), `smooth` or `cubic` for the segment that follows it; cubic
/// segments use the point's `outgoing` and the next point's `incoming` slopes per unit of normalized
/// age. Any number of points may be given.
///
/// `meshScene` names a scene whose mesh at index `mesh` gives each particle its geometry, drawn with
/// that mesh's materials and textures; the scene is placed hidden beside the emitter, so only the
/// particles show it. An empty `meshScene` draws a plain unit quad. `presentation` is `billboard`
/// (facing the camera; author billboard meshes in the XY plane facing +Z), `axisBillboard` (turning
/// about `billboardAxis`) or `mesh` (turned by the particle's rotation about `spinAxis`, lit by the
/// scene when `lit`). `alignVelocity` turns mesh particles' Y axis toward their motion and billboards
/// about it. `atlasColumns` by `atlasRows` cells animate each particle at `atlasFramesPerSecond`, or
/// once over its lifetime at zero.
///
/// The emitter emits `rate` particles per second while `emitting` is true and `burst` particles each
/// time emission starts, after which `warmup` seconds are simulated at once. `paused` holds its
/// particles still. Stopping emission leaves existing particles to finish their lifetimes. When the
/// component is removed, or its entity is deactivated or destroyed, the emitter stops and its existing
/// particles finish where they are; the emitter is released after the last one expires. Scripts emit
/// bursts, restart, clear, destroy and count particles through the scene script functions.
@Component("bluelava.scene.particles")
struct SceneParticlesComponent
{
    @Editable string shape = "point";
    @Editable double dimensionX = 0, dimensionY = 0, dimensionZ = 0;
    @Editable double offsetX = 0, offsetY = 0, offsetZ = 0;
    @Editable string space = "world";
    @Editable bool planar = false;
    @Editable ulong maxParticles = 256;
    @Editable double rate = 10;
    @Editable ulong burst = 0;
    @Editable double lifetime = 1, lifetimeVariation = 0;
    @Editable double velocityX = 0, velocityY = 0, velocityZ = 0;
    @Editable double velocityVariationX = 0, velocityVariationY = 0, velocityVariationZ = 0;
    @Editable double directionX = 0, directionY = 1, directionZ = 0;
    @Editable double speed = 0, speedVariation = 0, angularSpread = 0;
    @Editable double gravityX = 0, gravityY = 0, gravityZ = 0;
    @Editable double accelerationX = 0, accelerationY = 0, accelerationZ = 0;
    @Editable double damping = 0, dampingVariation = 0;
    @Editable double size = 0.1, sizeVariation = 0;
    @Editable double rotation = 0, rotationVariation = 0;
    @Editable double angularVelocity = 0, angularVelocityVariation = 0;
    @Editable double angularDamping = 0, angularDampingVariation = 0;
    @Editable double spinAxisX = 0, spinAxisY = 0, spinAxisZ = 1;
    @Editable double timeScale = 1, step = 1.0 / 60, warmup = 0;
    @Editable bool seeded = false;
    @Editable ulong seed = 0;
    @Editable double sizeStart = 1, sizeMiddle = 1, sizeEnd = 1;
    @Editable double colorStartRed = 1, colorStartGreen = 1, colorStartBlue = 1, colorStartAlpha = 1;
    @Editable double colorEndRed = 1, colorEndGreen = 1, colorEndBlue = 1, colorEndAlpha = 1;
    @Editable immutable(PropertyValue)[] sizeCurve, colorCurve, velocityCurve, angularVelocityCurve;
    @Editable string meshScene;
    @Editable ulong mesh = 0;
    @Editable string presentation = "billboard";
    @Editable double billboardAxisX = 0, billboardAxisY = 1, billboardAxisZ = 0;
    @Editable bool alignVelocity = false;
    @Editable ulong atlasColumns = 0, atlasRows = 0;
    @Editable double atlasFramesPerSecond = 0;
    @Editable bool lit = false;
    @Editable bool emitting = true;
    @Editable bool paused = false;
}

/// Associations between entities and scene instances, kept by the scene provider from the entities'
/// scene components. Nodes reported here are occurrences: one placement of a node in the instance's
/// hierarchy. An inactive entity's representation is hidden, not destroyed, and shown again when the
/// entity is activated.
interface SceneEntityAssociation
{
    /// The instance the entity holds through `SceneInstanceComponent`, or an invalid handle.
    SceneInstanceHandle entityInstance(EntityReference entity);

    /// The host instance and node that represent the entity, through `SceneNodeComponent` or
    /// `SceneMountComponent`.
    bool entityNode(EntityReference entity, out SceneInstanceHandle instance, out SceneNode node);

    /// The entity bound to or placed at `node` or its nearest ancestor, otherwise the entity holding
    /// the instance. Lets a hit on any part of a scene, such as a pick, be answered with gameplay identity.
    bool nodeEntity(SceneInstanceHandle instance, SceneNode node, out EntityReference entity);

    /// Why one of the entity's scene components has no effect. `SceneStatus.success` when nothing failed.
    SceneFailure associationFailure(EntityReference entity);

    /// Plays the animation named `animation` of the scene that contains the entity's representation,
    /// from its start, replacing the animation the entity was playing. Animations other entities play
    /// in the same scene continue and blend with it. For an entity placed with `SceneMountComponent`,
    /// the animation is one of the mounted scene's own.
    SceneStatus playAnimation(EntityReference entity, string animation, bool loop, out SceneFailure failure,
        double speed = 1);
    SceneStatus setAnimationSpeed(EntityReference entity, double speed, out SceneFailure failure);
    SceneStatus animationSpeed(EntityReference entity, out double speed, out SceneFailure failure);

    /// Stops the animation the entity plays.
    SceneStatus stopAnimation(EntityReference entity, out SceneFailure failure);

    /// Sets the color of every light in the entity's representation: its node and the nodes beneath it,
    /// or every light of its own instance.
    SceneStatus setLightColor(EntityReference entity, float red, float green, float blue, out SceneFailure failure);

    /// Emits a burst of up to `count` particles from the entity's `SceneParticlesComponent` emitter at
    /// once; `emitted` is the number its capacity admitted. The emitter is created when the scene
    /// is next evaluated, so a burst in the frame the component is attached reports `instanceNotFound`.
    SceneStatus emitParticles(EntityReference entity, uint count, out uint emitted, out SceneFailure failure);

    /// Clears the entity's particles, restores the emitter's random sequence and, when the component's
    /// `emitting` is true, starts emission again with its `burst` and `warmup`.
    SceneStatus restartParticles(EntityReference entity, out SceneFailure failure);

    /// Removes the entity's live particles at once. Emission continues as the component sets it.
    SceneStatus clearParticles(EntityReference entity, out SceneFailure failure);

    /// Destroys the entity's emitter and its particles at once and removes its `SceneParticlesComponent`.
    /// Removing the component instead lets the existing particles finish.
    SceneStatus destroyParticles(EntityReference entity, out SceneFailure failure);

    /// The number of live particles of the entity's emitter.
    SceneStatus particleCount(EntityReference entity, out uint count, out SceneFailure failure);
}

/// An application can temporarily own an entity's animation and restore its prior playback.
interface SceneAnimationOverride
{
    SceneStatus playTemporaryAnimation(EntityReference entity, string animation, bool loop,
        out bool delegate() restore, out SceneFailure failure);
}
