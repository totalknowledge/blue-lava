// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.presentation_api;

import bluelava.core.entity_model : EntityReference;
import bluelava.modules.graphics.api : GraphicsDrawBufferBinding, GraphicsGeometryBuffers, GraphicsHandle, GraphicsTextureHandle, GraphicsTopology,
    OffscreenTargetDescription, PaneDescription;
import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode;

enum scenePresentationCapability = "bluelava.scene.presentation";

/// Runtime prepare-phase priority at which presentations prepare their renderers. Scene instances
/// are evaluated at `sceneEvaluationPriority` (-100) of the same phase, and higher priorities run
/// first, so renderers are prepared from the evaluated scene, before the render phase draws it.
enum int scenePresentationPriority = -150;

/// Selects the viewpoint the scene itself binds, which can change while the scene runs.
enum SceneNode boundViewpoint = SceneNode(uint.max);

/// How a scene instance is drawn into its pane or offscreen target. The scene supplies its own
/// cameras, lights, materials, meshes and background; these values only choose among them and are
/// passed to the scene library's renderer as they are.
struct ScenePresentationDescription
{
    /// The camera occurrence to view through, or `boundViewpoint`.
    SceneNode camera = boundViewpoint;
    /// Red, green, blue and alpha the surface is cleared to before the scene is drawn.
    float[4] clearColor = [0, 0, 0, 1];
    /// Draw the scene's own background.
    bool drawBackground = true;
    /// Side of the shadow atlas in pixels; zero draws no shadows.
    uint shadowAtlasSize;
    /// Post-processing shader definitions applied to the drawn scene, in order, each reading the
    /// previous result. Refused with `unsupported` when no shader provider for the presentation's
    /// renderer is active.
    string[] postProcessShaders;
}

/// Identifies a presentation of one presentation provider. Zero is never valid.
struct ScenePresentationHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

alias SceneMeshTopology = GraphicsTopology;
alias SceneMeshBuffers = GraphicsGeometryBuffers;

enum ScenePresentationStatus
{
    success,
    instanceNotFound,
    presentationNotFound,
    invalidCamera,
    surfaceUnavailable,
    unsupported,
    failed,
}

/// Why a presentation operation failed: the status and the scene or graphics library's diagnostic.
struct ScenePresentationFailure
{
    ScenePresentationStatus status;
    string reason;

    string describe() const
    {
        string text = "scene presentation: " ~ statusText(status);
        if (reason.length != 0)
            text ~= ": " ~ reason;
        return text;
    }

    private static string statusText(ScenePresentationStatus status)
    {
        final switch (status)
        {
            case ScenePresentationStatus.success: return "success";
            case ScenePresentationStatus.instanceNotFound: return "instance not found";
            case ScenePresentationStatus.presentationNotFound: return "presentation not found";
            case ScenePresentationStatus.invalidCamera: return "invalid camera";
            case ScenePresentationStatus.surfaceUnavailable: return "surface unavailable";
            case ScenePresentationStatus.unsupported: return "unsupported";
            case ScenePresentationStatus.failed: return "failed";
        }
    }
}

/// Library-neutral scene presentation capability. A presentation draws one scene instance into a
/// pane or offscreen target it creates through the graphics capability, viewed through one of the
/// scene's cameras at the surface's aspect ratio. The surface is moved, resized, restacked and
/// sampled through the graphics capability, but destroyed only with its presentation.
///
/// A presentation ends with `destroyPresentation`, when its instance is destroyed (including with
/// its domain), or when the provider is deactivated. It is released before its instance and before
/// the graphics context it draws with. The provider runs no loop of its own.
interface ScenePresentationCapability
{
    /// Presents `instance` in a new pane of the window. A pane whose `redrawEveryFrame` is false is
    /// drawn again whenever the scene, its bound viewpoint or the selected camera changes, and every
    /// frame while it draws with textures or buffers bound through graphics handles.
    ScenePresentationStatus presentInPane(SceneInstanceHandle instance, PaneDescription pane,
        ScenePresentationDescription description, out ScenePresentationHandle presentation,
        out GraphicsHandle surface, out ScenePresentationFailure failure);

    /// Presents `instance` in a new offscreen target. An on-demand target is drawn again whenever
    /// the scene, its bound viewpoint or the selected camera changes.
    ScenePresentationStatus presentOffscreen(SceneInstanceHandle instance, OffscreenTargetDescription target,
        ScenePresentationDescription description, out ScenePresentationHandle presentation,
        out GraphicsHandle surface, out ScenePresentationFailure failure);

    /// Views the presentation through another camera occurrence, or `boundViewpoint`.
    ScenePresentationStatus selectCamera(ScenePresentationHandle presentation, SceneNode camera,
        out ScenePresentationFailure failure);

    ScenePresentationStatus setPostProcessParameter(ScenePresentationHandle presentation, size_t pass,
        string name, const(double)[] values, out ScenePresentationFailure failure);

    ScenePresentationStatus setPostProcessTexture(ScenePresentationHandle presentation, size_t pass,
        uint slot, GraphicsTextureHandle texture, out ScenePresentationFailure failure);

    ScenePresentationStatus setPostProcessBuffers(ScenePresentationHandle presentation, size_t pass,
        const(GraphicsDrawBufferBinding)[] buffers, out ScenePresentationFailure failure);

    ScenePresentationStatus setEntityShaderBuffers(ScenePresentationHandle presentation, EntityReference entity,
        const(GraphicsDrawBufferBinding)[] buffers, out ScenePresentationFailure failure);

    ScenePresentationStatus replaceMeshBuffers(ScenePresentationHandle presentation, uint mesh,
        SceneMeshBuffers buffers, out ScenePresentationFailure failure);

    /// Releases the presentation's renderer and destroys its surface. Refused while a graphics
    /// renderer is running.
    bool destroyPresentation(ScenePresentationHandle presentation);
}

struct ScenePresentationHit
{
    EntityReference entity;
    double x = 0, y = 0, z = 0;
}

/// Picks the nearest visible scene mesh using the camera and viewport of a presentation.
interface ScenePresentationPicking
{
    ScenePresentationStatus pick(ScenePresentationHandle presentation, double x, double y,
        out bool found, out ScenePresentationHit hit, out ScenePresentationFailure failure);
}
