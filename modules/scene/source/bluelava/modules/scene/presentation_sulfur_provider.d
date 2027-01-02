// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.presentation_sulfur_provider;

import bluelava.core.component : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainLifecycleState;
import bluelava.core.entity_model : Entity, EntityLifecycleState, EntityReference, EntityStatus;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, componentIdentifierOf;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, SulfurGraphicsFrame,
    sulfurGraphicsModuleIdentifier;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api : SceneEntityAssociation, SceneViewComponent, SceneEffectsComponent;
import bluelava.modules.scene.presentation_api;
import bluelava.modules.scene.sulfur_provider : SceneInstanceDestroyingEvent, SulfurSceneAccess, SulfurSceneDocumentAccess,
    sceneInstanceDestroyingEventType, sulfurSceneModuleIdentifier;
import bluelava.modules.shader.api : ShaderFailure, ShaderKind, ShaderParameterBlock, ShaderStatus, shaderCapability;
import bluelava.modules.shader.sulfur_api : SceneShaderBinding, SulfurGraphicsShaderHandle, SulfurShaderAccess,
    applyShaderParameters;
import bluelava.sulfur.native;
import std.algorithm.sorting : sort;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz;

enum sulfurScenePresentationModuleIdentifier = "bluelava.scene.presentation.sulfur";

interface SulfurScenePresentationInput
{
    /// Delivers an already routed action with coordinates in the window or offscreen target.
    sulfur_status forwardPointer(ScenePresentationHandle handle, sulfur_vec2d position,
        sulfur_scene_document_pointer_phase phase, out bool captured);
    sulfur_status forwardKey(ScenePresentationHandle handle, ref sulfur_input_event event, out bool consumed);
    sulfur_status cancelInput(ScenePresentationHandle handle);
}

/// Sulfur scene presentation glue. Each presentation is one `sulfur_graphics_scene_renderer` over a
/// Sulfur scene instance, created on the graphics module's context and drawn into a pane or offscreen
/// target from that surface's graphics renderer. The module prepares every renderer in the runtime's
/// prepare phase after the scene module has evaluated the instances, views through the selected or
/// bound camera at the surface's aspect ratio, and destroys a renderer when its instance is about to
/// be destroyed. It requires the Sulfur scene and graphics modules, which Core therefore tears down
/// after it, so every renderer is destroyed before its instance and its graphics context.
///
/// With a `bluelava.shader` provider active, it applies the geometry shaders that entities give
/// their scene representation (`SulfurShaderAccess.sceneShaderBindings`) to its renderers with
/// `sulfur_graphics_scene_renderer_set_occurrence_shader`, and runs a presentation's
/// post-processing chain: the scene is drawn into an offscreen target, and each post-processing
/// shader reads the previous result in texture slot 0 through `sulfur_graphics_draw_post_process`,
/// alternating between two offscreen targets, the last writing the surface. Shader execution
/// stays in Sulfur.
///
/// Each entity with a `SceneViewComponent` has its own scene presented in a window pane that this
/// module creates, resizes with the window and destroys with the view.
final class SulfurScenePresentationModule : EngineModule, ModuleLifecycle, ScenePresentationCapability,
    ScenePresentationPicking, SulfurScenePresentationInput, PersistenceParticipant
{
    private static final class Presentation
    {
        ScenePresentationHandle handle;
        SceneInstanceHandle instance;
        sulfur_scene_instance* nativeInstance;
        SceneEffectsComponent effects;
        bool postWasActive;
        sulfur_graphics_scene_renderer* renderer;
        GraphicsHandle surface;
        ScenePresentationDescription description;
        bool prepared;
        bool cameraChanged;
        bool previewChanged;
        bool inputActive;
        version (BlueLavaScenePaneInput)
            SulfurSceneDocumentAccess documentInput;
        ulong revision;
        ulong materialRevision;
        ulong lightingRevision;
        ulong particleRevision;
        bool particlesDrawn;
        uint viewpoint;
        sulfur_scene_camera_pose cameraPose;
        // Post-processing chain, acquired at the first draw, when a graphics target exists.
        bool postProcessAcquired;
        SulfurGraphicsShaderHandle[] postProcess;
        sulfur_graphics_shader_inputs[] postProcessInputs;
        ShaderParameterBlock[] postProcessParameters;
        GraphicsTextureHandle[4][] postProcessTextures;
        sulfur_graphics_shader*[] postProcessVariants;
        sulfur_graphics_target*[2] intermediates;
        uint intermediateWidth;
        uint intermediateHeight;
        // Entity geometry shaders applied to the renderer.
        SceneShaderBinding[] appliedBindings;
        ulong appliedStructureRevision;
        OccurrenceSection[] appliedSections;
        SulfurGraphicsShaderHandle[string] sceneShaders;
        bool[string] refusedSceneShaders;
        sulfur_graphics_texture*[ulong] sceneTextures;
        BoundEntityShader[EntityReference] sceneVariants;
        bool sceneVariantsChanged;
        bool meshBuffersReplaced;
        sulfur_graphics_shader*[] retiredVariants;
        sulfur_graphics_shader* previewShader;
        sulfur_graphics_texture* previewTexture;
        immutable(ubyte)[] previewCode, previewPixels;
        OccurrenceSection[] previewSections;
    }

    private static struct BoundEntityShader
    {
        string definition;
        sulfur_graphics_shader* native;
    }

    private static struct OccurrenceSection
    {
        uint occurrence;
        uint section;
    }

    /// The window pane of one entity's `SceneViewComponent`.
    private static final class SceneView
    {
        Domain domain;
        EntityReference entity;
        SceneInstanceHandle instance;
        ScenePresentationHandle presentation;
        GraphicsHandle surface;
        PaneBounds bounds;
        int stackingOrder;
        ScenePresentationFailure failure;
    }

    private EngineContext context;
    private SulfurSceneAccess scene;
    private SulfurSceneDocumentAccess documentInput;
    private GraphicsCapability graphics;
    private SulfurGraphicsAccess graphicsAccess;
    private Presentation[] presentations;
    private SceneView[] views;
    private ulong nextHandle = 1;
    private sulfur_runtime_hook prepareHook;
    private bool prepareHookAdded;
    private sulfur_runtime_hook viewportHook;
    private bool viewportHookAdded;
    private sulfur_runtime_hook presentHook;
    private bool presentHookAdded;
    private sulfur_event_subscription instanceSubscription;
    private bool instanceSubscribed;
    private sulfur_event_subscription componentSubscription;
    private bool componentSubscribed;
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
        documentInput = cast(SulfurSceneDocumentAccess) scene;
        graphics = cast(GraphicsCapability) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        graphicsAccess = cast(SulfurGraphicsAccess) graphics;
        if (scene is null || graphicsAccess is null || graphicsAccess.nativeGraphics() is null)
            return false;
        if (context.registerEvent(&sceneInstanceDestroyingEventType, 0, &releaseDestroyingInstance,
            cast(void*) this, &instanceSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        instanceSubscribed = true;
        if (context.registerEvent(&componentLifecycleEventType, 0, &followViewComponent,
            cast(void*) this, &componentSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        componentSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, sceneEvaluationPriority + 1,
            &updateDocumentViewports, cast(void*) this, &viewportHook) != SULFUR_STATUS_SUCCESS)
            return false;
        viewportHookAdded = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, scenePresentationPriority,
            &preparePresentations, cast(void*) this, &prepareHook) != SULFUR_STATUS_SUCCESS)
            return false;
        prepareHookAdded = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PRESENT, 0, &reportDrawFailure, cast(void*) this,
            &presentHook) != SULFUR_STATUS_SUCCESS)
            return false;
        presentHookAdded = true;
        if (context.configuration() !is null)
        {
            configListenerHandle = context.configuration().addChangeListener(&onGraphicsSettingsChanged);
            applyConfiguredGraphicsSettings();
        }
        return true;
    }

    private ulong configListenerHandle;
    private double configuredRenderScale = 1.0;
    private sulfur_graphics_geometry* scaleQuad;
    private bool configuredShadowsEnabled = true;
    private uint configuredShadowAtlasSize = 1024;
    private bool hasConfiguredShadowOverride;

    private void onGraphicsSettingsChanged(const string[] changed)
    {
        import bluelava.core.configuration : settingGraphicsRenderScale,
            settingGraphicsShadowAtlasSize, settingGraphicsShadowsEnabled;
        import std.algorithm.searching : canFind;
        if (changed.canFind(settingGraphicsRenderScale) ||
            changed.canFind(settingGraphicsShadowsEnabled) ||
            changed.canFind(settingGraphicsShadowAtlasSize))
        {
            applyConfiguredGraphicsSettings();
            if (graphics !is null)
            {
                foreach (pres; presentations)
                    cast(void) graphics.invalidate(pres.surface);
            }
        }
    }

    private void applyConfiguredGraphicsSettings()
    {
        import bluelava.core.configuration : settingGraphicsRenderScale,
            settingGraphicsShadowAtlasSize, settingGraphicsShadowsEnabled;
        if (context is null || context.configuration() is null)
            return;
        PropertyValue val;
        if (context.configuration().get(settingGraphicsRenderScale, val) &&
            val.kind == PropertyValueKind.floatingPoint)
        {
            double clamped = val.floatingValue < 0.25 ? 0.25
                : (val.floatingValue > 2.0 ? 2.0 : val.floatingValue);
            configuredRenderScale = clamped;
        }
        if (context.configuration().get(settingGraphicsShadowsEnabled, val) &&
            val.kind == PropertyValueKind.boolean)
        {
            configuredShadowsEnabled = val.booleanValue;
            hasConfiguredShadowOverride = true;

        }
        if (context.configuration().get(settingGraphicsShadowAtlasSize, val) &&
            val.kind == PropertyValueKind.unsignedInteger)
        {
            configuredShadowAtlasSize = cast(uint) val.unsignedValue;
            hasConfiguredShadowOverride = true;
        }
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
        if (configListenerHandle != 0 && context !is null && context.configuration() !is null)
        {
            context.configuration().removeChangeListener(configListenerHandle);
            configListenerHandle = 0;
        }
        if (viewportHookAdded)
        {
            cast(void) context.removeRuntimeHook(viewportHook);
            viewportHookAdded = false;
        }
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
        if (componentSubscribed)
        {
            cast(void) context.unregisterEvent(componentSubscription);
            componentSubscribed = false;
        }
        views = null;
        foreach_reverse (presentation; presentations)
            cast(void) release(presentation, false);
        presentations = null;
        sulfur_graphics_geometry_destroy(scaleQuad);
        scaleQuad = null;
        documentInput = null;
        scene = null;
        graphics = null;
        graphicsAccess = null;
    }

    void destroyModule()
    {
    }

    sulfur_status forwardPointer(ScenePresentationHandle handle, sulfur_vec2d position,
        sulfur_scene_document_pointer_phase phase, out bool captured)
    {
        Presentation presentation = find(handle);
        sulfur_scene_viewport viewport;
        if (!documentViewport(presentation, viewport))
            return SULFUR_STATUS_UNSUPPORTED;
        sulfur_status status = documentInput.forwardDocumentPointer(presentation.instance, viewport, position, phase,
            captured);
        presentation.inputActive |= captured;
        return status;
    }

    sulfur_status forwardKey(ScenePresentationHandle handle, ref sulfur_input_event event, out bool consumed)
    {
        if ((event.kind == sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED && !event.focused) ||
            event.kind == sulfur_input_event_kind.SULFUR_INPUT_EVENTS_LOST ||
            event.kind == sulfur_input_event_kind.SULFUR_INPUT_DEVICE_DISCONNECTED ||
            event.kind == sulfur_input_event_kind.SULFUR_INPUT_CONTACT_CANCELLED)
            return cancelInput(handle);
        Presentation presentation = find(handle);
        sulfur_scene_viewport viewport;
        if (!documentViewport(presentation, viewport))
            return SULFUR_STATUS_UNSUPPORTED;
        sulfur_status status = documentInput.setDocumentViewport(presentation.instance, viewport.width, viewport.height);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = documentInput.forwardDocumentKey(presentation.instance, event, consumed);
            presentation.inputActive |= consumed;
        }
        return status;
    }

    sulfur_status cancelInput(ScenePresentationHandle handle)
    {
        Presentation presentation = find(handle);
        if (presentation is null || documentInput is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        sulfur_status status = documentInput.cancelDocumentInput(presentation.instance);
        if (status == SULFUR_STATUS_SUCCESS)
            presentation.inputActive = false;
        return status;
    }

    private bool documentViewport(Presentation presentation, out sulfur_scene_viewport viewport)
    {
        return presentation !is null && documentInput !is null && presentation.description.camera == boundViewpoint &&
            graphicsAccess.surfaceViewport(presentation.surface, viewport);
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

    ScenePresentationStatus pick(ScenePresentationHandle handle, double x, double y, out bool found,
        out ScenePresentationHit hit, out ScenePresentationFailure failure)
    {
        Presentation presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        sulfur_scene_viewport viewport;
        if (!graphicsAccess.surfaceViewport(presentation.surface, viewport))
            return fail(failure, ScenePresentationStatus.surfaceUnavailable, null);
        auto instance = scene.nativeInstance(presentation.instance);
        uint camera = cameraOccurrence(instance, presentation.description.camera);
        sulfur_scene_camera_pose pose;
        auto status = sulfur_scene_instance_camera_pose(instance, camera, cast(float)(viewport.width / viewport.height), &pose);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ScenePresentationStatus.invalidCamera, statusText(status));
        sulfur_rayd ray;
        sulfur_scene_pick_hit nativeHit;
        status = sulfur_scene_instance_pick_viewport(instance, &pose, viewport, sulfur_vec2d(x, y),
            true, null, null, &ray, &nativeHit, &found);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ScenePresentationStatus.failed, statusText(status));
        if (found)
        {
            if (auto association = cast(SceneEntityAssociation) scene)
                association.nodeEntity(presentation.instance, SceneNode(nativeHit.occurrence), hit.entity);
            hit.x = nativeHit.position.x;
            hit.y = nativeHit.position.y;
            hit.z = nativeHit.position.z;
        }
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

    ScenePresentationStatus setPostProcessParameter(ScenePresentationHandle handle, size_t pass,
        string name, const(double)[] values, out ScenePresentationFailure failure)
    {
        auto presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        if (pass >= presentation.description.postProcessShaders.length)
            return fail(failure, ScenePresentationStatus.failed, "post-processing pass is out of range");
        if (!acquirePostProcess(presentation))
            return fail(failure, ScenePresentationStatus.failed, "could not acquire the post-processing chain");
        ShaderFailure problem;
        auto shader = presentation.postProcess[pass].definition();
        if (presentation.postProcessParameters[pass].set(*shader, name, values, problem) != ShaderStatus.success)
            return fail(failure, ScenePresentationStatus.failed, problem.describe());
        applyShaderParameters(presentation.postProcessParameters[pass], presentation.postProcessInputs[pass]);
        if (!graphics.invalidate(presentation.surface))
            return fail(failure, ScenePresentationStatus.failed, "could not invalidate the surface");
        return ScenePresentationStatus.success;
    }

    ScenePresentationStatus replaceMeshBuffers(ScenePresentationHandle handle, uint mesh,
        SceneMeshBuffers buffers, out ScenePresentationFailure failure)
    {
        auto presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        sulfur_graphics_geometry_buffers native;
        if (!graphicsAccess.describeGeometryBuffers(buffers, native))
            return fail(failure, ScenePresentationStatus.failed, "invalid mesh buffer description");
        if (native.indirect !is null)
            return fail(failure, ScenePresentationStatus.unsupported, "Sulfur scene meshes do not accept indirect draws");
        if (!graphics.invalidate(presentation.surface))
            return fail(failure, ScenePresentationStatus.failed, "could not invalidate the surface");
        auto target = graphicsAccess.nativeTarget(presentation.surface);
        auto status = target is null ? SULFUR_STATUS_SUCCESS : sulfur_graphics_target_wait(target);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_graphics_scene_renderer_set_mesh_buffers(presentation.renderer, mesh, &native);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ScenePresentationStatus.failed, statusText(status));
        presentation.prepared = false;
        presentation.meshBuffersReplaced = true;
        return ScenePresentationStatus.success;
    }

    ScenePresentationStatus setPostProcessTexture(ScenePresentationHandle handle, size_t pass, uint slot,
        GraphicsTextureHandle texture, out ScenePresentationFailure failure)
    {
        auto presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        if (pass >= presentation.description.postProcessShaders.length || slot == 0)
            return fail(failure, ScenePresentationStatus.failed, "post-processing texture slot is out of range");
        if (!acquirePostProcess(presentation))
            return fail(failure, ScenePresentationStatus.failed, "could not acquire the post-processing chain");
        auto shader = &presentation.postProcess[pass];
        if (slot >= shader.definition().textureCount())
            return fail(failure, ScenePresentationStatus.failed, "the shader does not declare this texture slot");
        if (!graphics.invalidate(presentation.surface))
            return fail(failure, ScenePresentationStatus.failed, "could not invalidate the surface");
        sulfur_graphics_texture* native;
        if (texture.value != 0)
        {
            native = graphicsAccess.retainTexture(texture);
            if (native is null)
                return fail(failure, ScenePresentationStatus.failed, "graphics texture handle is unavailable");
        }
        else
        {
            sulfur_graphics_shader_inputs defaults;
            shader.applyDefaultTextures(defaults);
            native = defaults.textures[slot].texture;
        }
        graphicsAccess.releaseTexture(presentation.postProcessTextures[pass][slot]);
        presentation.postProcessTextures[pass][slot] = texture;
        presentation.postProcessInputs[pass].textures[slot].texture = native;
        return ScenePresentationStatus.success;
    }

    ScenePresentationStatus setPostProcessBuffers(ScenePresentationHandle handle, size_t pass,
        const(GraphicsDrawBufferBinding)[] buffers, out ScenePresentationFailure failure)
    {
        auto presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        if (pass >= presentation.description.postProcessShaders.length)
            return fail(failure, ScenePresentationStatus.failed, "post-processing pass is out of range");
        if (!acquirePostProcess(presentation))
            return fail(failure, ScenePresentationStatus.failed, "could not acquire the post-processing chain");
        if (!graphics.invalidate(presentation.surface))
            return fail(failure, ScenePresentationStatus.failed, "could not invalidate the surface");
        sulfur_graphics_shader* variant;
        if (!createVariant(presentation.postProcess[pass], buffers, variant, failure))
            return failure.status;
        auto old = presentation.postProcessVariants[pass];
        if (old !is null)
            presentation.retiredVariants ~= old;
        presentation.postProcessVariants[pass] = variant;
        return ScenePresentationStatus.success;
    }

    ScenePresentationStatus setEntityShaderBuffers(ScenePresentationHandle handle, EntityReference entity,
        const(GraphicsDrawBufferBinding)[] buffers, out ScenePresentationFailure failure)
    {
        auto presentation = find(handle);
        if (presentation is null)
            return fail(failure, ScenePresentationStatus.presentationNotFound, null);
        auto shaders = shaderAccess();
        if (shaders is null)
            return fail(failure, ScenePresentationStatus.unsupported, "no active shader provider");
        foreach (binding; shaders.sceneShaderBindings(presentation.instance))
        {
            if (binding.entity != entity)
                continue;
            if (!graphics.invalidate(presentation.surface))
                return fail(failure, ScenePresentationStatus.failed, "could not invalidate the surface");
            SulfurGraphicsShaderHandle base;
            ShaderFailure problem;
            if (shaders.acquireGraphicsShader(binding.shader, base, problem) != ShaderStatus.success)
                return fail(failure, ScenePresentationStatus.failed, problem.describe());
            scope (exit) base.release();
            sulfur_graphics_shader* variant;
            if (!createVariant(base, buffers, variant, failure))
                return failure.status;
            if (auto old = entity in presentation.sceneVariants)
                presentation.retiredVariants ~= old.native;
            if (variant is null)
                presentation.sceneVariants.remove(entity);
            else
                presentation.sceneVariants[entity] = BoundEntityShader(binding.shader, variant);
            presentation.sceneVariantsChanged = true;
            return ScenePresentationStatus.success;
        }
        return fail(failure, ScenePresentationStatus.failed, "no geometry shader is associated with this entity");
    }

    private bool createVariant(ref SulfurGraphicsShaderHandle base, const(GraphicsDrawBufferBinding)[] buffers,
        out sulfur_graphics_shader* variant, out ScenePresentationFailure failure)
    {
        if (buffers.length == 0)
        {
            if (base.native() !is null)
                return true;
            fail(failure, ScenePresentationStatus.failed, "the shader has required buffers without defaults");
            return false;
        }
        auto shaders = shaderAccess();
        if (shaders is null)
        {
            fail(failure, ScenePresentationStatus.unsupported, "no active shader provider");
            return false;
        }
        ShaderFailure problem;
        if (shaders.createBoundGraphicsShader(base, buffers, variant, problem) == ShaderStatus.success)
            return true;
        fail(failure, ScenePresentationStatus.failed, problem.describe());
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
        if (description.postProcessShaders.length != 0 && shaderAccess() is null)
            return fail(failure, ScenePresentationStatus.unsupported, "post-processing shaders need an active " ~
                shaderCapability ~ " provider for Sulfur");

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
        version (BlueLavaScenePaneInput)
        {
            auto pane = graphicsAccess.nativePane(presentation.surface);
            if (pane !is null && documentInput !is null)
            {
                presentation.documentInput = documentInput;
                status = sulfur_pane_set_input_handler(pane, &routeDocumentInput, cast(void*) presentation);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    graphics.destroy(presentation.surface);
                    destroyRenderer(presentation);
                    return fail(failure, ScenePresentationStatus.failed, statusText(status));
                }
            }
        }
        presentations ~= presentation;
        handle = presentation.handle;
        surface = presentation.surface;
        return ScenePresentationStatus.success;
    }

    version (BlueLavaScenePaneInput)
    {
        private static extern(C) sulfur_status routeDocumentInput(sulfur_pane* pane,
            const(sulfur_input_event)* event, sulfur_layout_rect bounds, sulfur_pane_input_result* result, void* user)
        {
            try
            {
                auto presentation = cast(Presentation) user;
                if (presentation.description.camera != boundViewpoint)
                    return SULFUR_STATUS_SUCCESS;
                auto viewport = sulfur_scene_viewport(bounds.x, bounds.y, bounds.width, bounds.height);
                auto status = presentation.documentInput.forwardDocumentInput(presentation.instance, viewport,
                    event, result.consumed, result.capture);
                if (status == SULFUR_STATUS_SUCCESS)
                {
                    if (event.kind == sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED && !event.focused)
                        presentation.inputActive = false;
                    else
                        presentation.inputActive |= result.consumed || result.capture;
                }
                return status;
            }
            catch (Exception)
            {
                return SULFUR_STATUS_INVALID_ARGUMENT;
            }
        }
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

    /// An editor preview owns its program separately from game shader bindings.
    /// Updating parameters reuses the compiled pipeline. Retire replaced programs
    /// with the other variants, after outstanding frames have released them.
    public bool previewFragment(ScenePresentationHandle handle, const(uint)[] meshes, int section,
        immutable(ubyte)[] code, immutable(ubyte)[] pixels, float[4] parameters)
    {
        auto p = find(handle);
        if (p is null || p.renderer is null) return !code.length;
        auto shader = p.previewShader;
        auto texture = p.previewTexture;
        bool replace = code !is p.previewCode || pixels != p.previewPixels;
        if (replace)
        {
            shader = null;
            texture = null;
            if (pixels.length)
            {
                sulfur_image* image;
                if (sulfur_image_decode_memory_with_limits(pixels.ptr, pixels.length, null, &image) !=
                    SULFUR_STATUS_SUCCESS) return false;
                scope (exit) sulfur_image_destroy(image);
                if (sulfur_graphics_texture_create_from_image(graphicsAccess.nativeGraphics(), image, &texture) !=
                    SULFUR_STATUS_SUCCESS) return false;
            }
            if (code.length)
            {
                sulfur_graphics_shader_description desc;
                desc.kind = sulfur_graphics_shader_kind.SULFUR_GRAPHICS_SHADER_GEOMETRY;
                desc.texture_count = texture is null ? 0 : 1;
                desc.fragment = sulfur_graphics_spirv(code.ptr, code.length, "main".ptr);
                if (sulfur_graphics_shader_create(graphicsAccess.nativeGraphics(), &desc, &shader) !=
                    SULFUR_STATUS_SUCCESS)
                {
                    if (texture !is null) sulfur_graphics_texture_release(texture);
                    return false;
                }
            }
        }
        foreach (entry; p.previewSections)
            sulfur_graphics_scene_renderer_set_occurrence_shader(p.renderer, entry.occurrence, entry.section, null);
        p.previewSections = null;
        if (replace)
        {
            if (p.previewShader !is null) p.retiredVariants ~= p.previewShader;
            if (p.previewTexture !is null) sulfur_graphics_texture_release(p.previewTexture);
            p.previewTexture = texture;
            p.previewShader = shader;
            p.previewCode = code;
            p.previewPixels = pixels;
        }
        p.previewChanged = true;
        if (shader is null) return true;
        sulfur_graphics_shader_material material;
        material.shader = shader;
        material.color = sulfur_graphics_color(1, 1, 1, 1);
        material.inputs.parameters = parameters;
        material.inputs.textures[0].texture = texture;
        foreach (index; meshes)
        {
            auto mesh = sulfur_scene_node_mesh(p.nativeInstance, index);
            if (mesh is null) continue;
            foreach (uint i; 0 .. mesh.geometry.section_count)
            {
                if (section >= 0 && i != section) continue;
                if (sulfur_graphics_scene_renderer_set_occurrence_shader(p.renderer, index, i, &material) !=
                    SULFUR_STATUS_SUCCESS) return false;
                p.previewSections ~= OccurrenceSection(index, i);
            }
        }
        return p.previewSections.length != 0;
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
        if (presentation.inputActive)
            cast(void) cancelInput(presentation.handle);
        destroyRenderer(presentation);
        releaseShaders(presentation);
        presentation.nativeInstance = null;
        return true;
    }

    private SulfurShaderAccess shaderAccess()
    {
        return cast(SulfurShaderAccess) context.modules().capabilityProvider(shaderCapability);
    }

    /// Releases the presentation's shaders and post-processing targets once its renderer is gone,
    /// then collects the resource cache, so Sulfur shaders that the shader provider has already
    /// retired are destroyed while the graphics context exists.
    private void releaseShaders(Presentation presentation)
    {
        foreach (ref target; presentation.intermediates)
        {
            if (target is null)
                continue;
            cast(void) sulfur_graphics_target_wait(target);
            sulfur_graphics_target_destroy(target);
            target = null;
        }
        if (presentation.previewShader !is null)
            presentation.retiredVariants ~= presentation.previewShader;
        if (presentation.previewTexture !is null)
            sulfur_graphics_texture_release(presentation.previewTexture);
        bool held = presentation.postProcess.length != 0 || presentation.sceneShaders.length != 0;
        foreach (ref shader; presentation.postProcess)
            shader.release();
        foreach (variant; presentation.postProcessVariants)
            if (variant !is null)
                presentation.retiredVariants ~= variant;
        presentation.postProcessVariants = null;
        foreach (variant; presentation.sceneVariants.byValue)
            presentation.retiredVariants ~= variant.native;
        presentation.sceneVariants = null;
        collectVariants(presentation);
        if (presentation.retiredVariants.length != 0)
            stderr.writeln(sulfurScenePresentationModuleIdentifier, ": could not release buffered shader variants");
        presentation.postProcess = null;
        presentation.postProcessInputs = null;
        presentation.postProcessParameters = null;
        foreach (ref textures; presentation.postProcessTextures)
            foreach (handle; textures)
                graphicsAccess.releaseTexture(handle);
        presentation.postProcessTextures = null;
        foreach (id; presentation.sceneTextures.byKey)
            graphicsAccess.releaseTexture(GraphicsTextureHandle(id));
        presentation.sceneTextures = null;
        foreach (ref shader; presentation.sceneShaders.byValue)
            shader.release();
        presentation.sceneShaders = null;
        presentation.appliedBindings = null;
        presentation.appliedSections = null;
        if (held && context.resourceCache() !is null)
            cast(void) context.resourceCache().collect();
    }

    private bool surfaceExists(GraphicsHandle surface)
    {
        return graphicsAccess.nativePane(surface) !is null || graphicsAccess.nativeTarget(surface) !is null;
    }

    private static void collectVariants(Presentation presentation)
    {
        size_t remaining;
        foreach (shader; presentation.retiredVariants)
        {
            auto status = sulfur_graphics_shader_destroy(shader);
            if (status != SULFUR_STATUS_SUCCESS && status != SULFUR_STATUS_DEVICE_LOST)
                presentation.retiredVariants[remaining++] = shader;
        }
        presentation.retiredVariants.length = remaining;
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

    /// Whether the presentation draws with textures or buffers bound through graphics handles. Their
    /// owners can write them at any time, for example with video frames or compute results.
    private static bool readsLiveResources(Presentation presentation)
    {
        if (presentation.meshBuffersReplaced || presentation.sceneTextures.length != 0 ||
            presentation.sceneVariants.length != 0)
            return true;
        foreach (variant; presentation.postProcessVariants)
            if (variant !is null)
                return true;
        foreach (ref textures; presentation.postProcessTextures)
            foreach (texture; textures)
                if (texture.value != 0)
                    return true;
        return false;
    }

    /// Prepares the renderer from the evaluated instance. A change to the scene, its bound viewpoint,
    /// the selected camera or that camera's pose invalidates the surface, which drops a pane's retained
    /// frame, so an on-demand surface is drawn again. A pane that reads live resources is invalidated
    /// every frame, because their contents can change without a change to the scene. A renderer whose
    /// resources a previous frame still holds is prepared again once a pane's retained frame is dropped
    /// or a target's submission completes.
    private sulfur_status prepare(Presentation presentation)
    {
        sulfur_scene_instance* instance = presentation.nativeInstance;
        ulong revision = sulfur_scene_instance_revision(instance);
        ulong materialRevision = sulfur_scene_instance_material_revision(instance);
        ulong lightingRevision = sulfur_scene_instance_lighting_revision(instance);
        ulong particleRevision = sulfur_scene_instance_particle_resource_revision(instance);
        uint viewpoint = cameraOccurrence(instance, boundViewpoint);
        // Navigation and viewpoint transitions move the camera without a new scene revision. A resized
        // surface is drawn again anyway, so any fixed aspect ratio shows whether the pose changed. A
        // camera without a pose is reported when the surface is drawn.
        sulfur_scene_camera_pose cameraPose;
        cast(void) sulfur_scene_instance_camera_pose(instance,
            cameraOccurrence(instance, presentation.description.camera), 1, &cameraPose);
        // Particles move every simulation step while any emitter has particles or emission, so a
        // surface showing them is drawn again, and once more after the effects complete.
        auto effects = scene.effects(presentation.instance);
        if (effects != presentation.effects)
        {
            presentation.effects = effects;
            cast(void) graphics.invalidate(presentation.surface);
        }
        bool particlesLive = sulfur_scene_instance_particles_pending(instance);
        bool readsLive = graphicsAccess.nativePane(presentation.surface) !is null && readsLiveResources(presentation);
        if (!presentation.prepared || presentation.previewChanged || presentation.cameraChanged || readsLive || revision != presentation.revision ||
            materialRevision != presentation.materialRevision ||
            lightingRevision != presentation.lightingRevision || viewpoint != presentation.viewpoint ||
            cameraPose != presentation.cameraPose ||
            particleRevision != presentation.particleRevision || particlesLive || presentation.particlesDrawn)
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
        status = applySceneShaders(presentation);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        collectVariants(presentation);
        presentation.prepared = true;
        presentation.previewChanged = false;
        presentation.cameraChanged = false;
        presentation.revision = revision;
        presentation.materialRevision = materialRevision;
        presentation.lightingRevision = lightingRevision;
        presentation.particleRevision = particleRevision;
        presentation.particlesDrawn = particlesLive;
        presentation.viewpoint = viewpoint;
        presentation.cameraPose = cameraPose;
        return SULFUR_STATUS_SUCCESS;
    }

    private static sulfur_post_process postProcess(const SceneEffectsComponent c)
    {
        auto post = sulfur_post_process_default();
        post.ambient_occlusion = sulfur_ambient_occlusion(c.ambientOcclusion, c.occlusionRadius,
            c.occlusionIntensity, c.occlusionBias, c.occlusionSamples, c.depthAwareFilter);
        post.bloom = sulfur_bloom(c.bloom, c.bloomThreshold, c.bloomKnee, c.bloomIntensity,
            c.bloomSpread, c.bloomPasses);
        post.color = sulfur_color_adjustment(c.colorAdjustment, c.brightness, c.contrast, c.saturation,
            sulfur_vec3f(c.tintRed, c.tintGreen, c.tintBlue), 0);
        return post;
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
        auto post = postProcess(presentation.effects);
        bool active = sulfur_post_process_active(&post);
        if (active || presentation.postWasActive) command.post_process = &post;
        presentation.postWasActive = active;
        alias Tone = sulfur_graphics_tone_map;
        if (presentation.effects.toneMap == "aces") command.tone_map = Tone.SULFUR_GRAPHICS_TONE_MAP_ACES;
        if (presentation.effects.toneMap == "reinhard") command.tone_map = Tone.SULFUR_GRAPHICS_TONE_MAP_REINHARD;
        uint effectiveShadowAtlas = presentation.description.shadowAtlasSize;
        // Match the Modeler atlas for authored light overrides. Player graphics settings still win.
        if (effectiveShadowAtlas == 0 && scene.requestsShadows(presentation.instance))
            effectiveShadowAtlas = 1024;
        if (hasConfiguredShadowOverride)
        {
            if (!configuredShadowsEnabled)
                effectiveShadowAtlas = 0;
            else if (effectiveShadowAtlas != 0 || configuredShadowAtlasSize != 1024)
                effectiveShadowAtlas = configuredShadowAtlasSize;
        }
        command.shadow_atlas_size = effectiveShadowAtlas;
        uint camera = cameraOccurrence(presentation.nativeInstance, presentation.description.camera);
        // Shared instances can be drawn by several cameras in a single frame.
        sulfur_scene_camera_pose pose;
        if (sulfur_scene_instance_camera_pose(presentation.nativeInstance, camera,
            cast(float) extent.width / cast(float) extent.height, &pose) == SULFUR_STATUS_SUCCESS)
            scene.prepareDetails(presentation.instance, pose);
        status = sulfur_graphics_scene_camera_prepare(presentation.nativeInstance, camera,
            cast(float) extent.width / cast(float) extent.height, &command.camera);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            recordDrawFailure(status, "unable to prepare camera occurrence " ~ camera.to!string);
            return;
        }
        if (presentation.description.postProcessShaders.length == 0 && configuredRenderScale == 1.0)
        {
            status = sulfur_graphics_scene_renderer_draw(presentation.renderer, target, &command);
            if (status != SULFUR_STATUS_SUCCESS)
                recordDrawFailure(status, "unable to draw the scene");
            else
                markGraphicsSettingsApplied(presentation, command.shadow_atlas_size);
            return;
        }
        drawPostProcessed(presentation, target, frame, command);
    }

    /// Draws the scene into the first offscreen target, then runs each post-processing shader on the
    /// previous result, alternating between the two offscreen targets; the last writes `target`.
    private void drawPostProcessed(Presentation presentation, sulfur_graphics_target* target, GraphicsFrame frame,
        ref sulfur_graphics_scene_draw command)
    {
        if (!acquirePostProcess(presentation))
            return;
        GraphicsExtent extent = frame.extent();
        double combinedScale = frame.scale() * configuredRenderScale;
        uint width = cast(uint)(extent.width * combinedScale + 0.5);
        uint height = cast(uint)(extent.height * combinedScale + 0.5);
        if (width == 0) width = 1;
        if (height == 0) height = 1;
        size_t needed = presentation.postProcess.length > 1 ? 2 : 1;
        foreach (index; 0 .. needed)
        {
            sulfur_status status = presentation.intermediates[index] is null
                ? sulfur_graphics_offscreen_target_create(graphicsAccess.nativeGraphics(), width, height,
                    &presentation.intermediates[index])
                : width == presentation.intermediateWidth && height == presentation.intermediateHeight
                    ? SULFUR_STATUS_SUCCESS
                    : sulfur_graphics_target_resize(presentation.intermediates[index], width, height);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                recordDrawFailure(status, "unable to allocate the scaled scene target");
                return;
            }
        }
        presentation.intermediateWidth = width;
        presentation.intermediateHeight = height;

        const float[4] clear = presentation.description.clearColor;
        sulfur_graphics_target* source = presentation.intermediates[0];
        sulfur_status status = sulfur_graphics_begin(source, width, height, 1);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_graphics_clear(source, sulfur_graphics_color(clear[0], clear[1], clear[2], clear[3]));
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_graphics_scene_renderer_draw(presentation.renderer, source, &command);
        sulfur_status ended = sulfur_graphics_end(source);
        if (status == SULFUR_STATUS_SUCCESS)
            status = ended;
        if (status != SULFUR_STATUS_SUCCESS)
        {
            recordDrawFailure(status, "unable to draw the scene for post-processing");
            return;
        }

        if (presentation.postProcess.length == 0)
        {
            status = drawScaledOutput(source, target, extent);
            if (status != SULFUR_STATUS_SUCCESS)
                recordDrawFailure(status, "unable to present the scaled scene");
            else
                markGraphicsSettingsApplied(presentation, command.shadow_atlas_size);
            return;
        }

        foreach (index, ref shader; presentation.postProcess)
        {
            sulfur_graphics_texture* frameTexture;
            status = sulfur_graphics_target_get_texture(source, &frameTexture);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                recordDrawFailure(status, "unable to read the frame to post-process");
                return;
            }
            sulfur_graphics_shader_inputs inputs = presentation.postProcessInputs[index];
            inputs.textures[0].texture = frameTexture;
            auto variant = presentation.postProcessVariants[index];
            auto program = variant is null ? shader.native() : variant;
            if (program is null)
            {
                recordDrawFailure(SULFUR_STATUS_INVALID_ARGUMENT, "the post-processing shader has unbound buffers");
                return;
            }
            foreach (ref binding; shader.definition().textures)
            {
                if (inputs.textures[binding.slot].texture is null)
                {
                    recordDrawFailure(SULFUR_STATUS_INVALID_ARGUMENT,
                        "post-processing texture '" ~ binding.name ~ "' is unbound");
                    return;
                }
            }
            bool last = index + 1 == presentation.postProcess.length;
            sulfur_graphics_target* destination = last ? target : presentation.intermediates[(index + 1) % 2];
            if (!last)
                status = sulfur_graphics_begin(destination, width, height, 1);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_graphics_draw_post_process(destination, program, &inputs);
            if (!last)
            {
                ended = sulfur_graphics_end(destination);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = ended;
            }
            if (status != SULFUR_STATUS_SUCCESS)
            {
                recordDrawFailure(status, "unable to apply post-processing shader '" ~
                    presentation.description.postProcessShaders[index] ~ "'");
                return;
            }
            source = destination;
        }
        markGraphicsSettingsApplied(presentation, command.shadow_atlas_size);
    }

    private sulfur_status drawScaledOutput(sulfur_graphics_target* source,
        sulfur_graphics_target* target, GraphicsExtent extent)
    {
        if (scaleQuad is null)
        {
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
            auto created = sulfur_graphics_geometry_create(graphicsAccess.nativeGraphics(), &quad, &scaleQuad);
            if (created != SULFUR_STATUS_SUCCESS)
                return created;
        }
        sulfur_graphics_texture* texture;
        auto status = sulfur_graphics_target_get_texture(source, &texture);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        status = sulfur_graphics_push_state(target);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;

        auto mapping = sulfur_transform_2d_to_mat4f(
            sulfur_transform_2d_matrix_f64(extent.width, 0, 0, extent.height, 0, 0));
        status = sulfur_graphics_apply_transform(target, mapping);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_graphics_draw_textured(target, scaleQuad, texture, null,
                SULFUR_GRAPHICS_FILTER_LINEAR, sulfur_graphics_color(1, 1, 1, 1));
        auto restored = sulfur_graphics_pop_state(target);
        return status == SULFUR_STATUS_SUCCESS ? restored : status;
    }

    private void markGraphicsSettingsApplied(Presentation presentation, uint shadowAtlasSize)
    {
        if (presentations.length == 0 || presentations[0] !is presentation)
            return;
        import bluelava.core.configuration : settingGraphicsRenderScale, settingGraphicsShadowAtlasSize,
            settingGraphicsShadowsEnabled;
        PropertyValue renderScale, atlasSize, shadows;
        renderScale.kind = PropertyValueKind.floatingPoint;
        renderScale.floatingValue = configuredRenderScale;
        atlasSize.kind = PropertyValueKind.unsignedInteger;
        atlasSize.unsignedValue = shadowAtlasSize;
        shadows.kind = PropertyValueKind.boolean;
        shadows.booleanValue = shadowAtlasSize != 0;
        context.configuration().setEffectiveValue(settingGraphicsShadowsEnabled, shadows);
        context.configuration().setEffectiveValue(settingGraphicsRenderScale, renderScale);
        context.configuration().setEffectiveValue(settingGraphicsShadowAtlasSize, atlasSize);
        context.configuration().clearPendingResourceRecreation(settingGraphicsShadowAtlasSize);
    }

    /// Acquires the presentation's post-processing shaders once. Each receives the frame it processes
    /// in texture slot 0 and its definition's default parameters.
    private bool acquirePostProcess(Presentation presentation)
    {
        if (presentation.postProcessAcquired)
            return presentation.postProcess.length == presentation.description.postProcessShaders.length;
        presentation.postProcessAcquired = true;
        SulfurShaderAccess shaders = shaderAccess();
        foreach (identifier; presentation.description.postProcessShaders)
        {
            SulfurGraphicsShaderHandle shader;
            ShaderFailure failure;
            string problem;
            if (shaders is null)
                problem = "no " ~ shaderCapability ~ " provider for Sulfur is active";
            else if (shaders.acquireGraphicsShader(identifier, shader, failure) != ShaderStatus.success)
                problem = failure.describe();
            else if (shader.definition().kind != ShaderKind.postProcess)
                problem = "shader '" ~ identifier ~ "' is not a post-processing shader";
            sulfur_graphics_shader_inputs inputs;
            if (problem.length == 0)
                shader.applyDefaultTextures(inputs);
            if (problem.length != 0)
            {
                shader.release();
                recordDrawFailure(SULFUR_STATUS_INVALID_ARGUMENT, problem);
                return false;
            }
            ShaderParameterBlock defaults = ShaderParameterBlock(*shader.definition());
            applyShaderParameters(defaults, inputs);
            presentation.postProcess ~= shader;
            presentation.postProcessVariants ~= cast(sulfur_graphics_shader*) null;
            presentation.postProcessInputs ~= inputs;
            presentation.postProcessParameters ~= defaults;
            presentation.postProcessTextures ~= (GraphicsTextureHandle[4]).init;
        }
        return true;
    }

    /// Applies the geometry shaders that entities give the presentation's instance to its renderer,
    /// when the bindings or the instance's structure changed since they were last applied. Bindings of
    /// whole instances apply first and deeper nodes last, so the innermost entity's shader wins.
    private sulfur_status applySceneShaders(Presentation presentation)
    {
        SulfurShaderAccess shaders = shaderAccess();
        SceneShaderBinding[] bindings = shaders is null ? null : shaders.sceneShaderBindings(presentation.instance);
        sulfur_scene_instance* instance = presentation.nativeInstance;
        ulong structure = sulfur_scene_instance_structure_revision(instance);
        if (bindings == presentation.appliedBindings && structure == presentation.appliedStructureRevision &&
            !presentation.sceneVariantsChanged)
            return SULFUR_STATUS_SUCCESS;

        // ImportC drops const from Sulfur's parameters; the asset is only read.
        sulfur_scene_asset* asset = cast(sulfur_scene_asset*) sulfur_scene_instance_get_asset(instance);
        uint depth(const ref SceneShaderBinding binding)
        {
            if (binding.wholeInstance)
                return 0;
            uint levels = 1;
            for (uint node = binding.node.value; node != uint.max; node = sulfur_scene_instance_parent(instance, node))
                ++levels;
            return levels;
        }
        SceneShaderBinding[] ordered = bindings.dup;
        ordered.sort!((a, b) => depth(a) < depth(b));

        sulfur_graphics_shader_material[OccurrenceSection] desired;
        bool[string] used;
        bool[ulong] usedTextures;
        bool[EntityReference] usedVariants;
        foreach (ref binding; ordered)
        {
            SulfurGraphicsShaderHandle* shader = binding.shader in presentation.sceneShaders;
            if (shader is null)
            {
                if ((binding.shader in presentation.refusedSceneShaders) !is null)
                    continue;
                SulfurGraphicsShaderHandle acquired;
                ShaderFailure failure;
                string problem;
                if (shaders.acquireGraphicsShader(binding.shader, acquired, failure) != ShaderStatus.success)
                    problem = failure.describe();
                else if (acquired.definition().kind != ShaderKind.geometry)
                {
                    problem = "the entity's shader is not a geometry shader";
                }
                if (problem.length != 0)
                {
                    acquired.release();
                    presentation.refusedSceneShaders[binding.shader] = true;
                    stderr.writeln(sulfurScenePresentationModuleIdentifier, ": warning: entity ",
                        binding.entity.entityIdentifier, ": ", problem, ".");
                    continue;
                }
                presentation.sceneShaders[binding.shader] = acquired;
                shader = binding.shader in presentation.sceneShaders;
            }
            used[binding.shader] = true;
            sulfur_graphics_shader_material material;
            material.shader = shader.native();
            if (auto variant = binding.entity in presentation.sceneVariants)
                if (variant.definition == binding.shader)
                {
                    material.shader = variant.native;
                    usedVariants[binding.entity] = true;
                }
            if (material.shader is null)
            {
                stderr.writeln(sulfurScenePresentationModuleIdentifier, ": warning: entity ",
                    binding.entity.entityIdentifier, ": shader buffers are unbound.");
                continue;
            }
            material.color = sulfur_graphics_color(1, 1, 1, 1);
            shader.applyDefaultTextures(material.inputs);
            material.inputs.parameters = binding.parameters;
            bool allBound = true;
            foreach (ref texture; shader.definition().textures)
            {
                auto handle = binding.textures[texture.slot];
                if (handle.value != 0)
                {
                    auto retained = handle.value in presentation.sceneTextures;
                    if (retained is null)
                    {
                        auto native = graphicsAccess.retainTexture(handle);
                        if (native !is null)
                        {
                            presentation.sceneTextures[handle.value] = native;
                            retained = handle.value in presentation.sceneTextures;
                        }
                    }
                    if (retained !is null)
                    {
                        usedTextures[handle.value] = true;
                        material.inputs.textures[texture.slot].texture = *retained;
                    }
                }
                if (material.inputs.textures[texture.slot].texture is null)
                {
                    stderr.writeln(sulfurScenePresentationModuleIdentifier, ": warning: entity ",
                        binding.entity.entityIdentifier, ": texture '", texture.name, "' is unbound.");
                    allBound = false;
                    break;
                }
            }
            if (!allBound)
                continue;
            foreach (uint occurrence; 0 .. asset.node_count)
            {
                uint mesh = uint.max;
                if (!sulfur_scene_occurrence_exists(asset, occurrence) ||
                    (!binding.wholeInstance && !sulfur_scene_instance_within(instance, occurrence, binding.node.value)) ||
                    sulfur_scene_instance_get_associations(instance, occurrence, &mesh, null, null) !=
                        SULFUR_STATUS_SUCCESS || mesh == uint.max)
                    continue;
                const(sulfur_scene_mesh)* source = sulfur_scene_instance_mesh_resource(instance, mesh, null);
                uint sections = source is null ? 0 : source.geometry.section_count;
                foreach (uint section; 0 .. sections)
                    if (binding.section < 0 || cast(uint) binding.section == section)
                        desired[OccurrenceSection(occurrence, section)] = material;
            }
        }

        sulfur_graphics_scene_renderer* renderer = presentation.renderer;
        OccurrenceSection[] applied;
        foreach (entry; presentation.appliedSections)
        {
            if ((entry in desired) !is null)
                continue;
            sulfur_status status = sulfur_graphics_scene_renderer_set_occurrence_shader(renderer, entry.occurrence,
                entry.section, null);
            if (status != SULFUR_STATUS_SUCCESS && status != SULFUR_STATUS_INVALID_ARGUMENT)
                return status;
        }
        foreach (entry, ref material; desired)
        {
            sulfur_status status = sulfur_graphics_scene_renderer_set_occurrence_shader(renderer, entry.occurrence,
                entry.section, &material);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            applied ~= entry;
        }
        foreach (identifier; presentation.sceneShaders.keys)
        {
            if ((identifier in used) is null)
            {
                presentation.sceneShaders[identifier].release();
                presentation.sceneShaders.remove(identifier);
            }
        }
        foreach (id; presentation.sceneTextures.keys)
        {
            if (id !in usedTextures)
            {
                graphicsAccess.releaseTexture(GraphicsTextureHandle(id));
                presentation.sceneTextures.remove(id);
            }
        }
        foreach (entity; presentation.sceneVariants.keys)
            if (entity !in usedVariants)
            {
                presentation.retiredVariants ~= presentation.sceneVariants[entity].native;
                presentation.sceneVariants.remove(entity);
            }
        presentation.appliedSections = applied;
        presentation.appliedBindings = bindings;
        presentation.appliedStructureRevision = structure;
        presentation.sceneVariantsChanged = false;
        cast(void) graphics.invalidate(presentation.surface);
        return SULFUR_STATUS_SUCCESS;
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

    private static extern(C) sulfur_event_flow followViewComponent(const(void)* payload, void* user)
    {
        try
        {
            SulfurScenePresentationModule self = cast(SulfurScenePresentationModule) user;
            auto event = cast(const(ComponentLifecycleEvent)*) payload;
            if (event.contextIdentifier != self.context.id() ||
                event.typeIdentifierBuffer[0 .. event.typeIdentifierLength] !=
                    componentIdentifierOf!SceneViewComponent)
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            if (event.kind == ComponentLifecycleEventKind.removed)
            {
                self.forgetView(event.domainIdentifier, event.entityIdentifier);
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            }
            foreach (domain; self.context.domains().enumerate())
            {
                if (domain.id() != event.domainIdentifier)
                    continue;
                SceneView view = new SceneView;
                view.domain = domain;
                view.entity = EntityReference(domain.identifier(), event.domainIdentifier, event.entityIdentifier,
                    event.contextIdentifier, event.entityGeneration);
                self.views ~= view;
                cast(void) self.context.requestRender();
            }
        }
        catch (Exception)
        {
        }
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    private void forgetView(ulong domainIdentifier, ulong entityIdentifier)
    {
        foreach (index, view; views)
        {
            if (view.entity.domainIdentifier == domainIdentifier && view.entity.entityIdentifier == entityIdentifier)
            {
                cast(void) destroyPresentation(view.presentation);
                views = views[0 .. index] ~ views[index + 1 .. $];
                return;
            }
        }
    }

    /// The settings of a view that is to be shown, or null.
    private static SceneViewComponent* shownView(SceneView view)
    {
        DomainLifecycleState state = view.domain.state();
        Entity live;
        if ((state != DomainLifecycleState.running && state != DomainLifecycleState.paused) ||
            view.domain.entities().resolve(view.entity, live) != EntityStatus.success ||
            live.state() != EntityLifecycleState.active)
            return null;
        SceneViewComponent* component = view.domain.components().get!SceneViewComponent(view.entity);
        return component !is null && component.enabled ? component : null;
    }

    /// Creates, moves or destroys the view's pane to match its component, its entity's scene instance
    /// and the window. A failure is reported once; only a missing camera is tried again, because the
    /// scene can still bind one.
    private void refreshView(SceneView view)
    {
        SceneViewComponent* component = graphics.windowed() ? shownView(view) : null;
        auto association = cast(SceneEntityAssociation) scene;
        SceneInstanceHandle instance = component is null || association is null ? SceneInstanceHandle.init :
            association.entityInstance(view.entity);
        if (instance != view.instance)
        {
            cast(void) destroyPresentation(view.presentation);
            view.presentation = ScenePresentationHandle.init;
            view.instance = instance;
            view.failure = ScenePresentationFailure.init;
        }
        auto window = cast(GraphicsWindowExtent) graphics;
        GraphicsExtent extent;
        if (!instance.isValid() || window is null || !window.windowExtent(extent) || extent.width == 0 ||
            extent.height == 0)
            return;
        PaneBounds bounds = PaneBounds(0, 0, extent.width, extent.height);
        if (view.presentation.isValid())
        {
            if (bounds != view.bounds && graphics.setPaneBounds(view.surface, bounds))
                view.bounds = bounds;
            if (component.stackingOrder != view.stackingOrder &&
                graphics.setPaneStackingOrder(view.surface, component.stackingOrder))
                view.stackingOrder = component.stackingOrder;
            return;
        }
        if (view.failure.status != ScenePresentationStatus.success &&
            view.failure.status != ScenePresentationStatus.invalidCamera)
            return;
        PaneDescription pane = PaneDescription(bounds, component.stackingOrder);
        ScenePresentationFailure failure;
        if (presentInPane(instance, pane, ScenePresentationDescription.init, view.presentation, view.surface,
            failure) != ScenePresentationStatus.success)
        {
            if (failure != view.failure)
                stderr.writeln(sulfurScenePresentationModuleIdentifier, ": cannot show the scene of entity ",
                    view.entity.entityIdentifier, " in domain '", view.entity.domainName, "': ",
                    failure.describe(), ".");
            view.failure = failure;
            return;
        }
        view.bounds = bounds;
        view.stackingOrder = component.stackingOrder;
    }

    private static extern(C) sulfur_status updateDocumentViewports(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurScenePresentationModule self = cast(SulfurScenePresentationModule) user;
            foreach (index, presentation; self.presentations)
            {
                sulfur_scene_viewport viewport;
                if (!self.documentViewport(presentation, viewport))
                {
                    if (presentation.inputActive)
                        cast(void) self.cancelInput(presentation.handle);
                    continue;
                }
                bool earlierView;
                foreach (earlier; self.presentations[0 .. index])
                {
                    sulfur_scene_viewport earlierViewport;
                    if (earlier.instance == presentation.instance && self.documentViewport(earlier, earlierViewport))
                    {
                        earlierView = true;
                        break;
                    }
                }
                if (earlierView)
                    continue;
                sulfur_status status = self.documentInput.setDocumentViewport(presentation.instance,
                    viewport.width, viewport.height);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
            }
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    private static extern(C) sulfur_status preparePresentations(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurScenePresentationModule self = cast(SulfurScenePresentationModule) user;
            foreach (view; self.views)
                self.refreshView(view);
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

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return sulfurScenePresentationModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [sulfurSceneModuleIdentifier, sulfurGraphicsModuleIdentifier]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        foreach (pres; presentations)
        {
            if (pres is null) continue;
            PropertyValue[] ppShaders;
            foreach (s; pres.description.postProcessShaders)
            {
                context.recordRequiredResource(s);
                ppShaders ~= propString(s);
            }
            PropertyValue[] ppParams;
            foreach (ref block; pres.postProcessParameters)
            {
                ppParams ~= propBytes(block.bytes);
            }
            entries ~= PersistenceEntry(participantIdentifier(),
                "scene_presentation:" ~ pres.handle.value.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("handle", propUint(pres.handle.value)),
                    PropertyMapEntry("camera", propUint(pres.description.camera.value)),
                    PropertyMapEntry("clearR", propFloat(pres.description.clearColor[0])),
                    PropertyMapEntry("clearG", propFloat(pres.description.clearColor[1])),
                    PropertyMapEntry("clearB", propFloat(pres.description.clearColor[2])),
                    PropertyMapEntry("clearA", propFloat(pres.description.clearColor[3])),
                    PropertyMapEntry("drawBackground", propBool(pres.description.drawBackground)),
                    PropertyMapEntry("shadowAtlasSize", propUint(pres.description.shadowAtlasSize)),
                    PropertyMapEntry("postProcessShaders", propArray(ppShaders)),
                    PropertyMapEntry("postProcessParams", propArray(ppParams)),
                ]));
        }
        return PersistenceStatus.success;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.payload.kind != PropertyValueKind.map)
            {
                error = "Malformed scene presentation persistence entry";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            ulong handleVal = propMapUint(entry.payload, "handle", 0);
            Presentation pres = find(ScenePresentationHandle(handleVal));
            if (pres is null && presentations.length == 1)
            {
                pres = presentations[0];
            }
            if (pres is null) continue;

            pres.description.clearColor = [
                cast(float) propMapFloat(entry.payload, "clearR", pres.description.clearColor[0]),
                cast(float) propMapFloat(entry.payload, "clearG", pres.description.clearColor[1]),
                cast(float) propMapFloat(entry.payload, "clearB", pres.description.clearColor[2]),
                cast(float) propMapFloat(entry.payload, "clearA", pres.description.clearColor[3]),
            ];
            pres.description.drawBackground = propMapBool(entry.payload, "drawBackground", pres.description.drawBackground);
            pres.description.shadowAtlasSize = cast(uint) propMapUint(entry.payload, "shadowAtlasSize", pres.description.shadowAtlasSize);

            SceneNode cam = SceneNode(cast(uint) propMapUint(entry.payload, "camera", boundViewpoint.value));
            ScenePresentationFailure failure;
            cast(void) selectCamera(pres.handle, cam, failure);

            PropertyValue ppParams;
            if (propMapGet(entry.payload, "postProcessParams", ppParams) &&
                ppParams.kind == PropertyValueKind.array)
            {
                foreach (i, ref item; ppParams.arrayValue)
                {
                    if (i < pres.postProcessParameters.length &&
                        item.kind == PropertyValueKind.bytes)
                    {
                        cast(void) pres.postProcessParameters[i].restoreBytes(item.bytesValue);
                    }
                }
            }
            if (graphics !is null)
            {
                cast(void) graphics.invalidate(pres.surface);
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
    }
}

ModuleDescriptor sulfurScenePresentationModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurScenePresentationModuleIdentifier;
    descriptor.displayName = "Sulfur Scene Presentation";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.providedCapabilities = [scenePresentationCapability];
    descriptor.requiredDependencies = [sulfurSceneModuleIdentifier, sulfurGraphicsModuleIdentifier];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.designer,
        ModuleExecutionEnvironment.headless];
    version (BlueLavaScenePaneInput)
    {
        descriptor.description = "Scene instances drawn into panes and offscreen targets by Sulfur's scene renderer.";
    }
    else
    {
        descriptor.description = "Scene instances drawn into offscreen targets by Sulfur's scene renderer.";
        descriptor.executionEnvironments ~= ModuleExecutionEnvironment.server;
    }
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurScenePresentationModule(context);
    return descriptor;
}
