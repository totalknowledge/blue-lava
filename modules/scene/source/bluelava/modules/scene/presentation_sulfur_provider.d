// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.presentation_sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, SulfurGraphicsFrame,
    sulfurGraphicsModuleIdentifier;
import bluelava.modules.scene.api;
import bluelava.modules.scene.presentation_api;
import bluelava.modules.scene.sulfur_provider : SceneInstanceDestroyingEvent, SulfurSceneAccess,
    sceneInstanceDestroyingEventType, sulfurSceneModuleIdentifier;
import bluelava.sulfur.native;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz;

enum sulfurScenePresentationModuleIdentifier = "bluelava.scene.presentation.sulfur";

/// Sulfur scene presentation glue. Each presentation is one `sulfur_graphics_scene_renderer` over a
/// Sulfur scene instance, created on the graphics module's context and drawn into a pane or offscreen
/// target from that surface's graphics renderer. The module prepares every renderer in the runtime's
/// prepare phase after the scene module has evaluated the instances, views through the selected or
/// bound camera at the surface's aspect ratio, and destroys a renderer when its instance is about to
/// be destroyed. It requires the Sulfur scene and graphics modules, which Core therefore tears down
/// after it, so every renderer is destroyed before its instance and its graphics context.
final class SulfurScenePresentationModule : EngineModule, ModuleLifecycle, ScenePresentationCapability
{
    private static final class Presentation
    {
        ScenePresentationHandle handle;
        SceneInstanceHandle instance;
        sulfur_scene_instance* nativeInstance;
        sulfur_graphics_scene_renderer* renderer;
        GraphicsHandle surface;
        ScenePresentationDescription description;
        bool prepared;
        bool cameraChanged;
        ulong revision;
        ulong materialRevision;
        ulong lightingRevision;
        uint viewpoint;
    }

    private EngineContext context;
    private SulfurSceneAccess scene;
    private GraphicsCapability graphics;
    private SulfurGraphicsAccess graphicsAccess;
    private Presentation[] presentations;
    private ulong nextHandle = 1;
    private sulfur_runtime_hook prepareHook;
    private bool prepareHookAdded;
    private sulfur_runtime_hook presentHook;
    private bool presentHookAdded;
    private sulfur_event_subscription instanceSubscription;
    private bool instanceSubscribed;
    private sulfur_status drawFailure = SULFUR_STATUS_SUCCESS;
    private string drawFailureReason;

    this(EngineContext context)
    {
        this.context = context;
    }

    bool initializeModule()
    {
        if (context is null)
            return false;
        scene = cast(SulfurSceneAccess) context.modules().activeModule(sulfurSceneModuleIdentifier);
        graphics = cast(GraphicsCapability) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        graphicsAccess = cast(SulfurGraphicsAccess) graphics;
        if (scene is null || graphicsAccess is null || graphicsAccess.nativeGraphics() is null)
            return false;
        if (context.registerEvent(&sceneInstanceDestroyingEventType, 0, &releaseDestroyingInstance,
            cast(void*) this, &instanceSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        instanceSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, scenePresentationPriority,
            &preparePresentations, cast(void*) this, &prepareHook) != SULFUR_STATUS_SUCCESS)
            return false;
        prepareHookAdded = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PRESENT, 0, &reportDrawFailure, cast(void*) this,
            &presentHook) != SULFUR_STATUS_SUCCESS)
            return false;
        presentHookAdded = true;
        return true;
    }

    bool startModule()
    {
        return true;
    }

    bool executeModule(ulong deltaNanoseconds)
    {
        return true;
    }

    /// Stops preparing and drawing, then releases every presentation, newest first: its surface,
    /// then its renderer.
    void shutdownModule()
    {
        if (presentHookAdded)
        {
            cast(void) context.removeRuntimeHook(presentHook);
            presentHookAdded = false;
        }
        if (prepareHookAdded)
        {
            cast(void) context.removeRuntimeHook(prepareHook);
            prepareHookAdded = false;
        }
        if (instanceSubscribed)
        {
            cast(void) context.unregisterEvent(instanceSubscription);
            instanceSubscribed = false;
        }
        foreach_reverse (presentation; presentations)
            cast(void) release(presentation, false);
        presentations = null;
        scene = null;
        graphics = null;
        graphicsAccess = null;
    }

    void destroyModule()
    {
    }

    ScenePresentationStatus presentInPane(SceneInstanceHandle instance, PaneDescription pane,
        ScenePresentationDescription description, out ScenePresentationHandle presentation,
        out GraphicsHandle surface, out ScenePresentationFailure failure)
    {
        return present(instance, description, (GraphicsRenderer renderer) => graphics.createPane(pane, renderer),
            presentation, surface, failure);
    }

    ScenePresentationStatus presentOffscreen(SceneInstanceHandle instance, OffscreenTargetDescription target,
        ScenePresentationDescription description, out ScenePresentationHandle presentation,
        out GraphicsHandle surface, out ScenePresentationFailure failure)
    {
        return present(instance, description,
            (GraphicsRenderer renderer) => graphics.createOffscreenTarget(target, renderer),
            presentation, surface, failure);
    }

    ScenePresentationStatus selectCamera(ScenePresentationHandle handle, SceneNode camera,
        out ScenePresentationFailure failure)
    {
        Presentation presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        string problem = cameraProblem(presentation.nativeInstance, camera);
        if (problem.length != 0)
            return fail(failure, ScenePresentationStatus.invalidCamera, problem);
        presentation.description.camera = camera;
        presentation.cameraChanged = true;
        return ScenePresentationStatus.success;
    }

    bool destroyPresentation(ScenePresentationHandle handle)
    {
        foreach (index, presentation; presentations)
        {
            if (presentation.handle == handle)
            {
                if (!release(presentation, true))
                    return false;
                presentations = presentations[0 .. index] ~ presentations[index + 1 .. $];
                return true;
            }
        }
        return false;
    }

    private ScenePresentationStatus present(SceneInstanceHandle instance, ScenePresentationDescription description,
        GraphicsHandle delegate(GraphicsRenderer) createSurface, out ScenePresentationHandle handle,
        out GraphicsHandle surface, out ScenePresentationFailure failure)
    {
        sulfur_scene_instance* native = scene.nativeInstance(instance);
        if (native is null)
            return fail(failure, ScenePresentationStatus.instanceNotFound, null);
        string problem = cameraProblem(native, description.camera);
        if (problem.length != 0)
            return fail(failure, ScenePresentationStatus.invalidCamera, problem);

        Presentation presentation = new Presentation;
        presentation.handle = ScenePresentationHandle(nextHandle++);
        presentation.instance = instance;
        presentation.nativeInstance = native;
        presentation.description = description;
        sulfur_status status = sulfur_graphics_scene_renderer_create(graphicsAccess.nativeGraphics(), native,
            &presentation.renderer);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ScenePresentationStatus.failed, statusText(status));
        presentation.surface = createSurface((GraphicsFrame frame) => draw(presentation, frame));
        if (!presentation.surface.isValid())
        {
            destroyRenderer(presentation);
            return fail(failure, ScenePresentationStatus.surfaceUnavailable,
                "the graphics provider created no " ~ (graphics.windowed() ? "surface" : "surface without a window"));
        }
        presentations ~= presentation;
        handle = presentation.handle;
        surface = presentation.surface;
        return ScenePresentationStatus.success;
    }

    /// Why `camera` cannot view `instance`, or null when it can.
    private static string cameraProblem(sulfur_scene_instance* instance, SceneNode camera)
    {
        uint occurrence = cameraOccurrence(instance, camera);
        if (camera == boundViewpoint && occurrence == uint.max)
            return "the scene binds no viewpoint; select a camera occurrence";
        uint cameraIndex = uint.max;
        if (!sulfur_scene_occurrence_exists(sulfur_scene_instance_get_asset(instance), occurrence) ||
            sulfur_scene_instance_get_associations(instance, occurrence, null, &cameraIndex, null) !=
                SULFUR_STATUS_SUCCESS || cameraIndex == uint.max)
            return "occurrence " ~ occurrence.to!string ~ " has no camera";
        return null;
    }

    private static uint cameraOccurrence(sulfur_scene_instance* instance, SceneNode camera)
    {
        return camera == boundViewpoint
            ? sulfur_scene_instance_binding(instance, sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_VIEWPOINT).occurrence
            : camera.value;
    }

    private Presentation find(ScenePresentationHandle handle)
    {
        foreach (presentation; presentations)
            if (presentation.handle == handle)
                return presentation;
        return null;
    }

    /// Destroys the surface and then the renderer, whose resources the surface's frames reference.
    /// When the surface cannot be destroyed because a graphics renderer is running, `refuse` keeps
    /// the presentation; otherwise the renderer is still destroyed, because its instance is going away.
    private bool release(Presentation presentation, bool refuse)
    {
        if (!graphics.destroy(presentation.surface) && surfaceExists(presentation.surface))
        {
            if (refuse)
                return false;
            stderr.writeln(sulfurScenePresentationModuleIdentifier,
                ": warning: unable to destroy the surface of a presentation while a graphics renderer runs.");
        }
        destroyRenderer(presentation);
        presentation.nativeInstance = null;
        return true;
    }

    private bool surfaceExists(GraphicsHandle surface)
    {
        return graphicsAccess.nativePane(surface) !is null || graphicsAccess.nativeTarget(surface) !is null;
    }

    private static void destroyRenderer(Presentation presentation)
    {
        if (presentation.renderer is null)
            return;
        sulfur_status status = sulfur_graphics_scene_renderer_destroy(presentation.renderer);
        if (status != SULFUR_STATUS_SUCCESS && status != SULFUR_STATUS_DEVICE_LOST)
            stderr.writeln(sulfurScenePresentationModuleIdentifier,
                ": warning: unable to destroy a scene renderer: ", statusText(status), ".");
        presentation.renderer = null;
        presentation.prepared = false;
    }

    /// Prepares the renderer from the evaluated instance. A change to the scene, its bound viewpoint
    /// or the selected camera invalidates the surface, which drops a pane's retained frame, so an
    /// on-demand surface is drawn again. A renderer whose resources a previous frame still holds is
    /// prepared again once a pane's retained frame is dropped or a target's submission completes.
    private sulfur_status prepare(Presentation presentation)
    {
        sulfur_scene_instance* instance = presentation.nativeInstance;
        ulong revision = sulfur_scene_instance_revision(instance);
        ulong materialRevision = sulfur_scene_instance_material_revision(instance);
        ulong lightingRevision = sulfur_scene_instance_lighting_revision(instance);
        uint viewpoint = cameraOccurrence(instance, boundViewpoint);
        if (!presentation.prepared || presentation.cameraChanged || revision != presentation.revision ||
            materialRevision != presentation.materialRevision ||
            lightingRevision != presentation.lightingRevision || viewpoint != presentation.viewpoint)
            cast(void) graphics.invalidate(presentation.surface);

        sulfur_deformation_policy deformation = sulfur_deformation_policy.SULFUR_DEFORMATION_AUTO;
        sulfur_status status = sulfur_graphics_scene_renderer_prepare(presentation.renderer, deformation);
        if (status == SULFUR_STATUS_RESOURCE_BUSY)
        {
            cast(void) graphics.invalidate(presentation.surface);
            sulfur_graphics_target* target = graphicsAccess.nativeTarget(presentation.surface);
            status = target is null ? SULFUR_STATUS_SUCCESS : sulfur_graphics_target_wait(target);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_graphics_scene_renderer_prepare(presentation.renderer, deformation);
        }
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        presentation.prepared = true;
        presentation.cameraChanged = false;
        presentation.revision = revision;
        presentation.materialRevision = materialRevision;
        presentation.lightingRevision = lightingRevision;
        presentation.viewpoint = viewpoint;
        return SULFUR_STATUS_SUCCESS;
    }

    /// The surface's graphics renderer: clears the surface and draws the prepared scene through the
    /// camera at the surface's aspect ratio. A failure is returned from the present phase.
    private void draw(Presentation presentation, GraphicsFrame frame)
    {
        SulfurGraphicsFrame sulfurFrame = cast(SulfurGraphicsFrame) frame;
        sulfur_graphics_target* target = sulfurFrame is null ? null : sulfurFrame.nativeTarget();
        if (target is null)
        {
            recordDrawFailure(SULFUR_STATUS_INVALID_ARGUMENT, "the graphics frame has no Sulfur target");
            return;
        }
        const float[4] clear = presentation.description.clearColor;
        sulfur_status status = sulfur_graphics_clear(target, sulfur_graphics_color(clear[0], clear[1], clear[2],
            clear[3]));
        GraphicsExtent extent = frame.extent();
        if (status != SULFUR_STATUS_SUCCESS || !presentation.prepared || extent.width == 0 || extent.height == 0)
        {
            if (status != SULFUR_STATUS_SUCCESS)
                recordDrawFailure(status, "unable to clear the surface");
            return;
        }

        sulfur_graphics_scene_draw command;
        command.depth.test = true;
        command.depth.write = true;
        command.depth.cull = sulfur_graphics_cull_mode.SULFUR_GRAPHICS_CULL_BACK;
        command.draw_background = presentation.description.drawBackground;
        command.shadow_atlas_size = presentation.description.shadowAtlasSize;
        uint camera = cameraOccurrence(presentation.nativeInstance, presentation.description.camera);
        status = sulfur_graphics_scene_camera_prepare(presentation.nativeInstance, camera,
            cast(float) extent.width / cast(float) extent.height, &command.camera);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            recordDrawFailure(status, "unable to prepare camera occurrence " ~ camera.to!string);
            return;
        }
        status = sulfur_graphics_scene_renderer_draw(presentation.renderer, target, &command);
        if (status != SULFUR_STATUS_SUCCESS)
            recordDrawFailure(status, "unable to draw the scene");
    }

    private void recordDrawFailure(sulfur_status status, string reason)
    {
        if (drawFailure != SULFUR_STATUS_SUCCESS)
            return;
        drawFailure = status;
        drawFailureReason = reason;
    }

    private void releaseInstance(SceneInstanceHandle instance)
    {
        Presentation[] remaining;
        foreach (presentation; presentations)
        {
            if (presentation.instance == instance)
                cast(void) release(presentation, false);
            else
                remaining ~= presentation;
        }
        presentations = remaining;
    }

    private static ScenePresentationStatus fail(ref ScenePresentationFailure failure,
        ScenePresentationStatus status, string reason)
    {
        failure.status = status;
        failure.reason = reason;
        return status;
    }

    private static string statusText(sulfur_status status)
    {
        return sulfur_status_string(status).fromStringz.idup;
    }

    private static extern(C) sulfur_event_flow releaseDestroyingInstance(const(void)* payload, void* user)
    {
        try
        {
            SulfurScenePresentationModule self = cast(SulfurScenePresentationModule) user;
            auto destroying = cast(const(SceneInstanceDestroyingEvent)*) payload;
            if (destroying.contextIdentifier == self.context.id())
                self.releaseInstance(destroying.instance);
        }
        catch (Exception)
        {
        }
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_status preparePresentations(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurScenePresentationModule self = cast(SulfurScenePresentationModule) user;
            foreach (presentation; self.presentations)
            {
                if (presentation.renderer is null)
                    continue;
                sulfur_status status = self.prepare(presentation);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    stderr.writeln(sulfurScenePresentationModuleIdentifier,
                        ": error: unable to prepare a scene renderer: ", statusText(status), ".");
                    return status;
                }
            }
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    /// Returns a failure recorded while drawing, which a graphics renderer cannot return itself, so
    /// Sulfur's run stops with that status.
    private static extern(C) sulfur_status reportDrawFailure(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurScenePresentationModule self = cast(SulfurScenePresentationModule) user;
            sulfur_status status = self.drawFailure;
            if (status != SULFUR_STATUS_SUCCESS)
                stderr.writeln(sulfurScenePresentationModuleIdentifier, ": error: ", self.drawFailureReason,
                    ": ", statusText(status), ".");
            self.drawFailure = SULFUR_STATUS_SUCCESS;
            self.drawFailureReason = null;
            return status;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }
}

ModuleDescriptor sulfurScenePresentationModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurScenePresentationModuleIdentifier;
    descriptor.displayName = "Sulfur Scene Presentation";
    descriptor.description = "Scene instances drawn into graphics panes and offscreen targets by Sulfur's scene renderer.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.providedCapabilities = [scenePresentationCapability];
    descriptor.requiredDependencies = [sulfurSceneModuleIdentifier, sulfurGraphicsModuleIdentifier];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.designer,
        ModuleExecutionEnvironment.headless];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurScenePresentationModule(context);
    return descriptor;
}
