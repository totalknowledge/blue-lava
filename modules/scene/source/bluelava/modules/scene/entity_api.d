// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.entity_api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.types : Component, Editable, Property;
import bluelava.modules.scene.api;

/// Relationship from an entity placed in another entity's scene, through `SceneNodeComponent` or
/// `SceneMountComponent`, to that entity, which holds the scene instance.
enum sceneHostRelationship = "bluelava.scene.host";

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
    SceneStatus playAnimation(EntityReference entity, string animation, bool loop, out SceneFailure failure);

    /// Stops the animation the entity plays.
    SceneStatus stopAnimation(EntityReference entity, out SceneFailure failure);

    /// Sets the color of every light in the entity's representation: its node and the nodes beneath it,
    /// or every light of its own instance.
    SceneStatus setLightColor(EntityReference entity, float red, float green, float blue, out SceneFailure failure);
}

/// An application can temporarily own an entity's animation and restore its prior playback.
interface SceneAnimationOverride
{
    SceneStatus playTemporaryAnimation(EntityReference entity, string animation, bool loop,
        out bool delegate() restore, out SceneFailure failure);
}
