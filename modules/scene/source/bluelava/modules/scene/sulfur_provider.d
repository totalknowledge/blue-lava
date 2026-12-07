// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.scene.script : ScriptSceneApi;
import bluelava.core.component : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.entity_model : Entity, EntityLifecycleState, EntityReference, EntityStatus;
import bluelava.core.types : TypeRegistrationStatus, componentIdentifierOf;
import bluelava.core.module_descriptors;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.core.trust : ContentOrigin, NativeModuleSource;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api;
import bluelava.sulfur : SulfurSceneAudioAccess;
import bluelava.sulfur.native;
import core.lifetime : emplace;
import core.stdc.stdlib : free, malloc;
import std.conv : to;
import std.file : exists, isFile, thisExePath;
import std.math : isFinite;
import std.path : absolutePath, buildPath, dirName;
import std.process : environment;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurSceneModuleIdentifier = "bluelava.scene.sulfur";

/// `SULFUR_SCENE_DOCUMENT_NONE`, which ImportC does not translate.
private enum uint noDocumentAnimation = uint.max;

/// Resource cache class holding scenes loaded by Sulfur's format libraries.
enum sulfurSceneResourceClass = "bluelava.scene.sulfur";

/// Sulfur-specific access to scene instances, for Sulfur-based consumers that edit, query or
/// render an instance through Sulfur's Scene and Graphics APIs.
interface SulfurSceneAccess
{
    /// Borrowed: valid until the instance is destroyed, and used by one host caller at a time on
    /// the runtime owner thread. Never destroy it.
    sulfur_scene_instance* nativeInstance(SceneInstanceHandle instance);
    bool usesAuthoredConvention(SceneInstanceHandle instance);
    void applyGameplayTransform(EntityReference entity);
}

interface SulfurSceneDocumentAccess
{
    /// Call on the Runtime owner thread with input already routed to the instance.
    sulfur_status setDocumentViewport(SceneInstanceHandle instance, double width, double height);
    sulfur_status forwardDocumentPointer(SceneInstanceHandle instance, sulfur_scene_viewport viewport,
        sulfur_vec2d position, sulfur_scene_document_pointer_phase phase, out bool captured);
    sulfur_status forwardDocumentKey(SceneInstanceHandle instance, ref sulfur_input_event event, out bool consumed);
    sulfur_status cancelDocumentInput(SceneInstanceHandle instance);
}

/// Payload of `sceneInstanceDestroyingEventType`.
struct SceneInstanceDestroyingEvent
{
    ulong contextIdentifier;
    SceneInstanceHandle instance;
}

/// Sulfur event emitted synchronously, on the runtime owner thread, just before an instance's
/// `sulfur_scene_instance` is destroyed: by `destroyInstance`, with its domain (including during
/// `EngineContext.destroy()`) and when the module is deactivated. Consumers holding Sulfur objects
/// that borrow the instance, such as scene renderers, destroy them from this event.
static immutable sulfur_event_type sceneInstanceDestroyingEventType = sulfur_event_type(
    SceneInstanceDestroyingEvent.sizeof, null, null, null, null);

/// A scene resource's cached object is the `sulfur_scene_document` Sulfur loaded it into. Sulfur
/// identifies the format and selects the loader; composed documents (X3D Inline) are loaded by
/// Sulfur too.
private sulfur_scene_document* sceneDocument(ref const ResourceHandle scene)
{
    return cast(sulfur_scene_document*) scene.object();
}

private sulfur_scene_asset* sceneAsset(ref const ResourceHandle scene)
{
    sulfur_scene_document* document = sceneDocument(scene);
    return document is null ? null : sulfur_scene_document_get_scene(document);
}

/// Loads scenes into the context's resource cache, so every instance of one scene resource shares
/// one Sulfur scene asset. Every resource a scene refers to resolves through the context's resource
/// providers. Registered with the cache once and shared by every activation of the module.
private final class SulfurSceneLoader : ResourceLoader
{
    private static struct Failure
    {
        SceneStatus status;
        string reason;
    }

    private EngineContext context;
    private Failure[string] failures;
    bool registered;
    uint classId;

    this(EngineContext context)
    {
        this.context = context;
    }

    /// The reason the last load of `identifier` failed, removed once taken.
    bool takeFailure(string identifier, out SceneStatus status, out string reason)
    {
        Failure* found = identifier in failures;
        if (found is null)
            return false;
        status = found.status;
        reason = found.reason;
        failures.remove(identifier);
        return true;
    }

    sulfur_status load(ref ResourceLoadContext loadContext, string identifier,
        out void* object, out size_t residentBytes)
    {
        failures.remove(identifier);
        // The document is read from the cache and loaded with its provider location as its source,
        // so Sulfur resolves the resources it refers to through the context's resource providers.
        string location = context.resources().nativeLocation(identifier);
        ResourceHandle source;
        sulfur_status status = location is null ? SULFUR_STATUS_UNSUPPORTED
            : loadContext.acquireBytes(identifier, source);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            failures[identifier] = Failure(SceneStatus.resourceUnavailable, statusText(status));
            return status;
        }
        const(ubyte)[] bytes = source.bytes();

        sulfur_scene_document_config config;
        sulfur_scene_document_config_default(&config);
        config.retain_scripts = true;

        sulfur_scene_document_diagnostic diagnostic;
        sulfur_scene_document* document;
        status = sulfur_scene_document_load_memory(bytes.ptr, bytes.length, location.toStringz, &config,
            &diagnostic, &document);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            failures[identifier] = Failure(SceneStatus.invalidScene, diagnosticText(diagnostic));
            return status;
        }
        reportRecoveredProblems(document, identifier);
        object = document;
        residentBytes = bytes.length;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status destroy(void* object)
    {
        sulfur_scene_document_destroy(cast(sulfur_scene_document*) object);
        return SULFUR_STATUS_SUCCESS;
    }

    /// Partial composition (failed Inlines, unsupported nodes) still yields a scene, so it is
    /// reported as a warning naming the first problem.
    private static void reportRecoveredProblems(sulfur_scene_document* document, string identifier)
    {
        sulfur_scene_document_info info;
        if (sulfur_scene_document_get_info(document, &info) != SULFUR_STATUS_SUCCESS)
            return;
        size_t problems = info.diagnostic_count + info.omitted_diagnostic_count;
        sulfur_scene_document_diagnostic first;
        if (problems == 0 || sulfur_scene_document_get_diagnostic(document, 0, &first) != SULFUR_STATUS_SUCCESS)
            return;
        stderr.writeln(sulfurSceneModuleIdentifier, ": warning: scene '", identifier, "' has ", problems,
            " unsupported or unresolved feature(s), first: ", diagnosticText(first), ".");
    }

    private static string diagnosticText(ref const sulfur_scene_document_diagnostic diagnostic)
    {
        string text = diagnostic.reason.ptr.fromStringz.idup;
        string source = diagnostic.source.ptr.fromStringz.idup;
        if (source.length != 0)
            text ~= " (" ~ source ~ (diagnostic.line != 0 ? ":" ~ diagnostic.line.to!string : "") ~ ")";
        else if (diagnostic.line != 0)
            text ~= " (line " ~ diagnostic.line.to!string ~ ")";
        return text;
    }
}

private string statusText(sulfur_status status)
{
    return sulfur_status_string(status).fromStringz.idup;
}

static assert(cast(int) SceneAxis.unspecified == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_UNKNOWN &&
    cast(int) SceneAxis.positiveX == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_POSITIVE_X &&
    cast(int) SceneAxis.negativeX == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_NEGATIVE_X &&
    cast(int) SceneAxis.positiveY == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_POSITIVE_Y &&
    cast(int) SceneAxis.negativeY == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_NEGATIVE_Y &&
    cast(int) SceneAxis.positiveZ == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_POSITIVE_Z &&
    cast(int) SceneAxis.negativeZ == cast(int) sulfur_scene_axis.SULFUR_SCENE_AXIS_NEGATIVE_Z);

private SceneConvention authoredConventionOf(sulfur_scene_asset* asset)
{
    SceneConvention convention;
    convention.axes = SceneAxes(cast(SceneAxis) asset.axes.right, cast(SceneAxis) asset.axes.up,
        cast(SceneAxis) asset.axes.front);
    if (!convention.isSpecified())
        convention.axes = SceneAxes.init;
    convention.unitMeters = asset.unit_meters > 0 ? asset.unit_meters : 0;
    return convention;
}

/// Sulfur's signed axis number: 1 to 3 for X to Z, negative for the negative direction.
private int signedAxis(SceneAxis axis)
{
    int direction = (cast(int) axis + 1) / 2;
    return (cast(int) axis & 1) != 0 ? direction : -direction;
}

/// The transform presenting a scene authored in `authored` in `target`, computed by Sulfur Math.
/// False when the scene does not record the axes or unit the target asks to convert.
private bool presentationTransform(SceneConvention authored, SceneConvention target, out sulfur_mat4d transform,
    out string reason)
{
    transform = sulfur_transform_scale_f64(sulfur_vec3d(1, 1, 1));
    if (target.unitMeters > 0 && authored.unitMeters <= 0)
    {
        reason = "the scene records no unit to convert to " ~ describeConvention(target);
        return false;
    }
    if (target.isSpecified() && !authored.isSpecified())
    {
        reason = "the scene records no axes to convert to " ~ describeConvention(target);
        return false;
    }
    double scale = target.unitMeters > 0 ? authored.unitMeters / target.unitMeters : 1.0;
    sulfur_status status;
    if (target.isSpecified())
    {
        int[3] from = [signedAxis(authored.axes.right), signedAxis(authored.axes.up), signedAxis(authored.axes.front)];
        int[3] to = [signedAxis(target.axes.right), signedAxis(target.axes.up), signedAxis(target.axes.front)];
        status = sulfur_coordinate_axes_transform_f64(from.ptr, to.ptr, scale, &transform);
    }
    else
    {
        transform = sulfur_transform_scale_f64(sulfur_vec3d(scale, scale, scale));
        status = SULFUR_STATUS_SUCCESS;
    }
    if (status != SULFUR_STATUS_SUCCESS)
        reason = statusText(status);
    return status == SULFUR_STATUS_SUCCESS;
}

private string describeConvention(SceneConvention convention)
{
    string axes = convention.isSpecified()
        ? "right " ~ convention.axes.right.to!string ~ ", up " ~ convention.axes.up.to!string ~
            ", front " ~ convention.axes.front.to!string
        : "unrecorded axes";
    return axes ~ (convention.unitMeters > 0 ? ", " ~ convention.unitMeters.to!string ~ " m per unit" : "");
}

/// Sulfur scene glue. Scene resources are cached per context as Sulfur scene assets, and each
/// instance is a `sulfur_scene_instance` over one of them that belongs to a domain. The module
/// evaluates each document runtime at its domain's simulation time
/// in the runtime's prepare phase, and destroys a domain's instances when Core reports that the
/// domain was destroyed.
///
/// Entities are associated with instances through `SceneInstanceComponent` and `SceneNodeComponent`,
/// followed through Core's component lifecycle events. Component edits are applied in the prepare
/// phase, before evaluation.
final class SulfurSceneModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, SceneCapability, SulfurSceneAccess, SulfurSceneDocumentAccess,
    SceneEntityAssociation
{
    private static final class Instance
    {
        SceneInstanceHandle handle;
        Domain domain;
        string resource;
        ResourceHandle scene;
        sulfur_scene_instance* native;
        sulfur_scene_document_runtime* behavior;
        float aspect = 1;
        SulfurSceneAudioAccess audio;
        sulfur_audio_renderer* audioRenderer;
        ulong diagnosticRevision;
        /// The instance's root transform, the base of its top-level occurrences: gameplay's placement
        /// of the instance applied to `presentation`.
        sulfur_mat4d root = sulfur_mat4d([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
        /// Presents the scene's authored coordinates in its instance's or domain's convention.
        sulfur_mat4d presentation = sulfur_mat4d([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
    }

    private static struct DeferredLoad
    {
        Instance instance;
        sulfur_scene_document_load* request;
        double seconds;
    }

    /// A clip of a mounted scene, played on the host instance through Sulfur Animation: the host's
    /// document runtime plays only its own document's clips. The mappings take the mounted scene's
    /// occurrences and definitions to the host's.
    private static final class MountedAnimation
    {
        SceneInstanceHandle host;
        uint mountDefinition;
        sulfur_scene_asset* child;
        sulfur_animation_clip* clip;
        uint[] occurrences;
        uint[] definitions;
        ulong structureRevision;
        sulfur_animation_playback playback;
        double seconds;
    }

    private static final class DomainInstances
    {
        Domain domain;
        SceneConvention convention;
        Instance[] instances;
    }

    private static struct EntityKey
    {
        ulong domain;
        ulong entity;
    }

    private static struct NodeKey
    {
        ulong instance;
        uint occurrence;
    }

    /// What a placement was last attempted with, so an unchanged failed attempt is neither repeated
    /// nor reported again.
    private static struct PlacementAttempt
    {
        SceneInstanceHandle host;
        ulong structureRevision;
        string node;
        string scene;
        string parent;
        SceneFailure failure;
    }

    /// The scene state of one entity, kept from its scene components while it holds any of them.
    private static final class SceneEntity
    {
        Domain domain;
        EntityReference entity;

        bool holdsInstance;
        string scene;
        SceneInstanceHandle instance;
        SceneFailure instanceFailure;

        bool holdsNode;
        bool holdsMount;
        string node;
        string mountScene;
        string mountParent;
        SceneInstanceHandle host;
        uint occurrence = uint.max;
        uint mountDefinition = uint.max;
        ulong structureRevision;
        SceneFailure placementFailure;
        PlacementAttempt attempt;

        bool holdsTransform;
        bool transformCurrent;
        SceneTransformComponent transform;
        SceneFailure transformFailure;

        bool hidden;
        SceneInstanceHandle hiddenInstance;
        uint[] hiddenOccurrences;

        /// The clip the entity plays in its representation's scene, alongside other entities' clips.
        SceneInstanceHandle animationInstance;
        uint animation = noDocumentAnimation;
        /// The clip the entity plays in the scene mounted for it; null when it plays none.
        MountedAnimation mountedAnimation;

        bool holdsAny() const
        {
            return holdsInstance || holdsNode || holdsMount || holdsTransform;
        }

        bool placed() const
        {
            return host.isValid();
        }
    }

    private enum SceneComponentKind
    {
        none,
        instance,
        node,
        mount,
        transform,
    }

    private EngineContext context;
    private SulfurSceneLoader loader;
    private string scriptWorker;
    private DomainInstances[] domains;
    private ulong nextHandle = 1;
    private sulfur_runtime_hook evaluationHook;
    private bool evaluationHookAdded;
    private sulfur_event_subscription domainSubscription;
    private bool domainSubscribed;
    private sulfur_event_context* events;
    private sulfur_event_subscription componentSubscription;
    private bool componentSubscribed;
    private SceneEntity[EntityKey] sceneEntities;
    private EntityReference[NodeKey] placedNodes;

    private this(EngineContext context, SulfurSceneLoader loader, string scriptWorker)
    {
        this.context = context;
        this.loader = loader;
        this.scriptWorker = scriptWorker;
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        return ScriptBindings((new ScriptSceneApi(context, this)).functions());
    }

    bool initializeModule()
    {
        ResourceCache cache = context is null ? null : context.resourceCache();
        if (cache is null)
            return false;
        if (!loader.registered)
        {
            if (cache.registerClass(sulfurSceneResourceClass, loader, loader.classId) != SULFUR_STATUS_SUCCESS)
                return false;
            loader.registered = true;
        }
        if (!registerComponentType!SceneInstanceComponent() || !registerComponentType!SceneNodeComponent() ||
            !registerComponentType!SceneMountComponent() || !registerComponentType!SceneTransformComponent())
            return false;
        events = context.eventContext();
        if (context.registerEvent(&domainDestroyedEventType, 0, &releaseDestroyedDomain,
            cast(void*) this, &domainSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        domainSubscribed = true;
        if (context.registerEvent(&componentLifecycleEventType, 0, &followComponentEvent,
            cast(void*) this, &componentSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        componentSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, sceneEvaluationPriority, &evaluateInstances,
            cast(void*) this, &evaluationHook) != SULFUR_STATUS_SUCCESS)
            return false;
        evaluationHookAdded = true;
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

    /// Stops evaluation and destroys every remaining instance, newest first. The scenes themselves
    /// stay in the resource cache until it releases them.
    void shutdownModule()
    {
        if (evaluationHookAdded)
        {
            cast(void) context.removeRuntimeHook(evaluationHook);
            evaluationHookAdded = false;
        }
        if (domainSubscribed)
        {
            cast(void) context.unregisterEvent(domainSubscription);
            domainSubscribed = false;
        }
        if (componentSubscribed)
        {
            cast(void) context.unregisterEvent(componentSubscription);
            componentSubscribed = false;
        }
        foreach_reverse (record; domains)
            releaseInstances(record);
        domains = null;
        sceneEntities = null;
        placedNodes = null;
        events = null;
    }

    void destroyModule()
    {
    }

    SceneStatus createInstance(string domainIdentifier, string sceneResource,
        out SceneInstanceHandle instance, out SceneFailure failure)
    {
        return createInstance(domainIdentifier, sceneResource, SceneConvention.init, instance, failure);
    }

    SceneStatus createInstance(string domainIdentifier, string sceneResource, SceneConvention convention,
        out SceneInstanceHandle instance, out SceneFailure failure)
    {
        failure.resource = sceneResource;
        if (!convention.isValid())
            return fail(failure, SceneStatus.invalidConvention, describeConvention(convention));
        Domain domain;
        if (!context.domains().lookup(domainIdentifier, domain))
            return fail(failure, SceneStatus.domainNotFound, "no live domain '" ~ domainIdentifier ~ "'");
        ResourceHandle scene;
        if (!acquireScene(sceneResource, scene, failure))
            return failure.status;
        scope (exit)
            if (!instance.isValid())
                scene.release();

        SceneConvention target = convention == SceneConvention.init ? recordFor(domain).convention : convention;
        SceneConvention authored = authoredConventionOf(sceneAsset(scene));
        sulfur_mat4d presentation;
        string reason;
        if (!presentationTransform(authored, target, presentation, reason))
            return fail(failure, SceneStatus.unsupportedConvention, reason);

        Instance created = new Instance;
        created.domain = domain;
        sulfur_status status = sulfur_scene_document_instance_create(sceneDocument(scene), &created.native);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));
        scope (exit)
        {
            if (!instance.isValid())
            {
                sulfur_scene_document_runtime_destroy(created.behavior);
                sulfur_scene_instance_destroy(created.native);
                if (created.audioRenderer !is null)
                    created.audio.releaseSceneRenderer(created.audioRenderer);
            }
        }
        status = sulfur_scene_instance_set_root_f64(created.native, presentation);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));

        sulfur_scene_document_runtime_config config;
        sulfur_scene_document_runtime_config_default(&config);
        config.start_time = domain.elapsedSimulationNanoseconds() / 1e9;
        if (scriptWorker.length != 0 && context.contentTrust().policy().documentScriptsEnabled())
            config.script_worker_path = scriptWorker.toStringz;
        config.event_loop = context.eventLoop();
        created.audio = cast(SulfurSceneAudioAccess) context.modules().capabilityProvider("bluelava.audio");
        if (created.audio !is null)
        {
            status = created.audio.acquireSceneRenderer(domainIdentifier, created.audioRenderer,
                config.audio_sample_rate);
            if (status != SULFUR_STATUS_SUCCESS)
                return fail(failure, SceneStatus.failed, "scene audio: " ~ statusText(status));
            config.audio_renderer = created.audioRenderer;
        }
        sulfur_scene_document_script_permissions permissions =
            sulfur_scene_document_script_permissions(&allowDocumentScript, cast(void*) this);
        status = sulfur_scene_document_runtime_create_with_script_permissions(sceneDocument(scene),
            created.native, &config, &permissions, &created.behavior);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));

        created.handle = SceneInstanceHandle(nextHandle++);
        created.resource = sceneResource;
        created.scene = scene;
        created.root = created.presentation = presentation;
        recordFor(domain).instances ~= created;
        instance = created.handle;
        return SceneStatus.success;
    }

    SceneStatus setDomainConvention(string domainIdentifier, SceneConvention convention,
        out SceneFailure failure)
    {
        if (!convention.isValid())
            return fail(failure, SceneStatus.invalidConvention, describeConvention(convention));
        Domain domain;
        if (!context.domains().lookup(domainIdentifier, domain))
            return fail(failure, SceneStatus.domainNotFound, "no live domain '" ~ domainIdentifier ~ "'");
        recordFor(domain).convention = convention;
        return SceneStatus.success;
    }

    SceneConvention domainConvention(string domainIdentifier)
    {
        Domain domain;
        if (!context.domains().lookup(domainIdentifier, domain))
            return SceneConvention.init;
        foreach (record; domains)
            if (record.domain is domain)
                return record.convention;
        return SceneConvention.init;
    }

    SceneConvention authoredConvention(SceneInstanceHandle instance)
    {
        Instance found = find(instance);
        return found is null ? SceneConvention.init : authoredConventionOf(sceneAsset(found.scene));
    }

    SceneStatus attachScene(SceneInstanceHandle instance, SceneNode parent, string sceneResource,
        out SceneFailure failure)
    {
        failure.resource = sceneResource;
        Instance target = find(instance);
        if (target is null)
            return fail(failure, SceneStatus.instanceNotFound, null);
        return mountScene(target, parent.value, sceneResource, failure);
    }

    bool destroyInstance(SceneInstanceHandle instance)
    {
        foreach (record; domains)
        {
            foreach (index, candidate; record.instances)
            {
                if (candidate.handle == instance)
                {
                    record.instances = record.instances[0 .. index] ~ record.instances[index + 1 .. $];
                    release(candidate);
                    return true;
                }
            }
        }
        return false;
    }

    SceneInstanceHandle[] instances(string domainIdentifier)
    {
        Domain domain;
        if (!context.domains().lookup(domainIdentifier, domain))
            return null;
        SceneInstanceHandle[] handles;
        foreach (record; domains)
            if (record.domain is domain)
                foreach (candidate; record.instances)
                    handles ~= candidate.handle;
        return handles;
    }

    void applyGameplayTransform(EntityReference entity)
    {
        auto record = sceneEntity(entity);
        if (record !is null)
            pushTransform(record);
    }

    bool usesAuthoredConvention(SceneInstanceHandle instance)
    {
        auto found = find(instance);
        return found !is null &&
            found.presentation == sulfur_mat4d([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
    }

    sulfur_scene_instance* nativeInstance(SceneInstanceHandle instance)
    {
        Instance found = find(instance);
        return found is null ? null : found.native;
    }

    sulfur_status setDocumentViewport(SceneInstanceHandle instance, double width, double height)
    {
        Instance found = find(instance);
        float aspect = cast(float) (width / height);
        if (found is null || !(width > 0 && height > 0 && aspect > 0) || !isFinite(aspect))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        found.aspect = aspect;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status forwardDocumentPointer(SceneInstanceHandle instance, sulfur_scene_viewport viewport,
        sulfur_vec2d position, sulfur_scene_document_pointer_phase phase, out bool captured)
    {
        Instance found = find(instance);
        if (found is null || setDocumentViewport(instance, viewport.width, viewport.height) != SULFUR_STATUS_SUCCESS)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        sulfur_status status = sulfur_scene_document_runtime_pointer(found.behavior,
            found.domain.elapsedSimulationNanoseconds() / 1e9, viewport, position, phase, &captured);
        return status == SULFUR_STATUS_SUCCESS ? context.requestRender() : status;
    }

    sulfur_status forwardDocumentKey(SceneInstanceHandle instance, ref sulfur_input_event event, out bool consumed)
    {
        Instance found = find(instance);
        if (found is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (event.kind == sulfur_input_event_kind.SULFUR_INPUT_EVENTS_LOST ||
            event.kind == sulfur_input_event_kind.SULFUR_INPUT_DEVICE_DISCONNECTED ||
            event.kind == sulfur_input_event_kind.SULFUR_INPUT_CONTACT_CANCELLED)
            return cancelDocumentInput(instance);
        if (event.kind == sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED)
            return event.focused ? SULFUR_STATUS_SUCCESS : cancelDocumentInput(instance);
        sulfur_status status = sulfur_scene_document_runtime_key(found.behavior,
            found.domain.elapsedSimulationNanoseconds() / 1e9, &event, &consumed);
        return status == SULFUR_STATUS_SUCCESS ? context.requestRender() : status;
    }

    sulfur_status cancelDocumentInput(SceneInstanceHandle instance)
    {
        Instance found = find(instance);
        if (found is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        sulfur_status status = sulfur_scene_document_runtime_cancel_input(found.behavior,
            found.domain.elapsedSimulationNanoseconds() / 1e9);
        return status == SULFUR_STATUS_SUCCESS ? context.requestRender() : status;
    }

    private bool permitsScriptOrigin(const(char)* origin)
    {
        if (origin is null)
            return false;
        string provider;
        string identity = context.resources().identityOfNativeLocation(origin.fromStringz, provider);
        ContentOrigin content;
        string reason;
        auto trust = context.contentTrust();
        if (identity is null || !trust.providerOrigin(provider, content) ||
            !trust.policy().permitsDocumentScripts(identity, reason))
            return false;
        if (content.source == NativeModuleSource.communityModification)
            return trust.policy().permitsModScripts(content.origin, reason);
        return content.source != NativeModuleSource.officialExpansion || content.integrityVerified;
    }

    private static extern(C) bool allowDocumentScript(const(char)* document, const(char)* resource, void* user)
    {
        try
        {
            SulfurSceneModule self = cast(SulfurSceneModule) user;
            return self.permitsScriptOrigin(document) && (resource is null || self.permitsScriptOrigin(resource));
        }
        catch (Exception)
        {
            return false;
        }
    }

    SceneInstanceHandle entityInstance(EntityReference entity)
    {
        SceneEntity record = sceneEntity(entity);
        return record is null ? SceneInstanceHandle.init : record.instance;
    }

    bool entityNode(EntityReference entity, out SceneInstanceHandle instance, out SceneNode node)
    {
        SceneEntity record = sceneEntity(entity);
        if (record is null || !record.placed())
            return false;
        instance = record.host;
        node = SceneNode(record.occurrence);
        return true;
    }

    bool nodeEntity(SceneInstanceHandle instance, SceneNode node, out EntityReference entity)
    {
        Instance target = find(instance);
        if (target is null)
            return false;
        for (uint occurrence = node.value; occurrence != uint.max;
            occurrence = sulfur_scene_instance_parent(target.native, occurrence))
        {
            if (EntityReference* placed = NodeKey(instance.value, occurrence) in placedNodes)
            {
                entity = *placed;
                return true;
            }
        }
        foreach (record; sceneEntities.byValue)
        {
            if (record.instance == instance)
            {
                entity = record.entity;
                return true;
            }
        }
        return false;
    }

    SceneFailure associationFailure(EntityReference entity)
    {
        SceneEntity record = sceneEntity(entity);
        if (record is null)
            return SceneFailure.init;
        foreach (failure; [record.instanceFailure, record.placementFailure, record.transformFailure])
            if (failure.status != SceneStatus.success)
                return failure;
        return SceneFailure.init;
    }

    SceneStatus playAnimation(EntityReference entity, string animation, bool loop, out SceneFailure failure)
    {
        SceneEntity mounted = sceneEntity(entity);
        if (mounted !is null && mounted.placed() && mounted.mountDefinition != uint.max)
            return playMountedAnimation(mounted, animation, loop, failure);
        Instance target;
        if (!animatedScene(entity, target, failure))
            return failure.status;
        sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(target.native);
        foreach (uint index; 0 .. asset.clip_count)
        {
            if (asset.clips[index].name !is null && asset.clips[index].name.fromStringz == animation)
            {
                SceneEntity record = sceneEntity(entity);
                stopEntityAnimation(record);
                sulfur_animation_playback playback = sulfur_animation_playback(0, 1, loop, false);
                sulfur_status status = sulfur_scene_document_runtime_set_animation(target.behavior, index,
                    &playback, 1.0f);
                if (status != SULFUR_STATUS_SUCCESS)
                    return fail(failure, SceneStatus.failed, statusText(status));
                record.animationInstance = target.handle;
                record.animation = index;
                return SceneStatus.success;
            }
        }
        return fail(failure, SceneStatus.animationNotFound, "no animation named '" ~ animation ~ "'");
    }

    SceneStatus stopAnimation(EntityReference entity, out SceneFailure failure)
    {
        SceneEntity mounted = sceneEntity(entity);
        if (mounted !is null && mounted.placed() && mounted.mountDefinition != uint.max)
        {
            if (find(mounted.host) is null)
                return fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
            mounted.mountedAnimation = null;
            return SceneStatus.success;
        }
        Instance target;
        if (!animatedScene(entity, target, failure))
            return failure.status;
        sulfur_status status = stopEntityAnimation(sceneEntity(entity));
        return status == SULFUR_STATUS_SUCCESS ? SceneStatus.success
            : fail(failure, SceneStatus.failed, statusText(status));
    }

    /// Plays a clip of the scene mounted for the entity, by name, replacing the clip it played there.
    private SceneStatus playMountedAnimation(SceneEntity record, string animation, bool loop, ref SceneFailure failure)
    {
        Instance host = find(record.host);
        if (host is null)
            return fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
        auto playing = new MountedAnimation;
        playing.host = host.handle;
        playing.mountDefinition = record.mountDefinition;
        if (!mapMountedScene(host.native, playing))
            return fail(failure, SceneStatus.failed, "the mounted scene's occurrences cannot be found in the host");
        foreach (uint index; 0 .. playing.child.clip_count)
        {
            sulfur_animation_clip* clip = &playing.child.clips[index];
            if (clip.name is null || clip.name.fromStringz != animation)
                continue;
            playing.clip = clip;
            playing.playback = sulfur_animation_playback(clip.start, 1, loop, false);
            playing.seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            record.mountedAnimation = playing;
            return SceneStatus.success;
        }
        return fail(failure, SceneStatus.animationNotFound, playing.child.clip_count == 0
            ? "the scene has no animations" : "no animation named '" ~ animation ~ "'");
    }

    /// Maps the occurrences and definitions of the scene mounted beneath `playing.mountDefinition` to
    /// the host instance's. Sulfur composes a mounted scene's definitions in order from the mapping's
    /// base definition, and each of their occurrences in the order the mounted scene lists them.
    private static bool mapMountedScene(sulfur_scene_instance* host, MountedAnimation playing)
    {
        sulfur_scene_asset* hostAsset = sulfur_scene_instance_get_asset(host);
        sulfur_scene_subscene_mapping mapping;
        sulfur_scene_asset* child;
        if (sulfur_scene_get_subscene(hostAsset, playing.mountDefinition, &child, &mapping) != SULFUR_STATUS_SUCCESS ||
            child is null)
            return false;
        bool shared_ = child.native_scene !is null;
        playing.child = child;
        playing.definitions = new uint[](shared_ ? sulfur_scene_definition_slots(child) : child.node_count);
        foreach (uint index, ref definition; playing.definitions)
            definition = mapping.definition + index;
        playing.occurrences = new uint[](child.node_count);
        playing.occurrences[] = uint.max;
        uint[uint] lastOccurrence;
        foreach (uint occurrence; 0 .. child.node_count)
        {
            if (!sulfur_scene_occurrence_exists(child, occurrence))
                continue;
            uint definition = occurrence;
            if (shared_ && sulfur_scene_get_occurrence_definition(child, occurrence, &definition) != SULFUR_STATUS_SUCCESS)
                return false;
            uint mapped = sulfur_scene_next_occurrence(hostAsset, mapping.definition + definition,
                lastOccurrence.get(definition, uint.max));
            if (mapped == uint.max)
                return false;
            lastOccurrence[definition] = mapped;
            playing.occurrences[occurrence] = mapped;
        }
        playing.structureRevision = sulfur_scene_instance_structure_revision(host);
        return true;
    }

    /// Advances and applies every mounted scene clip, after the host instances were evaluated. A clip
    /// whose entity is no longer placed in that mount, or whose mount was replaced, stops.
    private sulfur_status applyMountedAnimations()
    {
        sulfur_animation_layer[][ulong] layers;
        foreach (record; sceneEntities.byValue)
        {
            MountedAnimation playing = record.mountedAnimation;
            if (playing is null)
                continue;
            Instance host = find(playing.host);
            if (host is null || !record.placed() || record.host != playing.host ||
                record.mountDefinition != playing.mountDefinition ||
                (sulfur_scene_instance_structure_revision(host.native) != playing.structureRevision &&
                    !remapMountedScene(host.native, playing)))
            {
                record.mountedAnimation = null;
                continue;
            }
            double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            if (seconds > playing.seconds)
            {
                sulfur_status status = sulfur_animation_playback_advance(playing.clip, seconds - playing.seconds,
                    &playing.playback);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
            }
            playing.seconds = seconds;
            sulfur_animation_layer layer;
            layer.sample.clip = playing.clip;
            layer.sample.time = playing.playback.time;
            layer.sample.node_mapping = playing.occurrences.ptr;
            layer.sample.mapping_count = cast(uint) playing.occurrences.length;
            layer.sample.definition_mapping = playing.definitions.ptr;
            layer.sample.definition_mapping_count = cast(uint) playing.definitions.length;
            layer.weight = 1.0f;
            layers[playing.host.value] ~= layer;
        }
        foreach (handle, hostLayers; layers)
        {
            sulfur_status status = sulfur_animation_apply_layers(find(SceneInstanceHandle(handle)).native,
                hostLayers.ptr, hostLayers.length);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Maps a playing clip again after the host's structure changed, keeping its playback, as long
    /// as the same scene is still mounted there.
    private static bool remapMountedScene(sulfur_scene_instance* host, MountedAnimation playing)
    {
        sulfur_scene_asset* child = playing.child;
        return mapMountedScene(host, playing) && playing.child is child;
    }

    /// Stops the clip the entity plays, leaving other entities' clips playing.
    private sulfur_status stopEntityAnimation(SceneEntity record)
    {
        if (record.animation == noDocumentAnimation)
            return SULFUR_STATUS_SUCCESS;
        Instance playing = find(record.animationInstance);
        sulfur_status status = playing is null || playing.behavior is null ? SULFUR_STATUS_SUCCESS
            : sulfur_scene_document_runtime_stop_animation(playing.behavior, record.animation);
        record.animationInstance = SceneInstanceHandle.init;
        record.animation = noDocumentAnimation;
        return status;
    }

    SceneStatus setLightColor(EntityReference entity, float red, float green, float blue, out SceneFailure failure)
    {
        uint scope_;
        Instance target = representation(sceneEntity(entity), scope_);
        if (target is null)
            return fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
        sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(target.native);
        uint changed;
        foreach (uint occurrence; 0 .. asset.node_count)
        {
            if (scope_ != uint.max && !sulfur_scene_instance_within(target.native, occurrence, scope_))
                continue;
            sulfur_scene_light* current;
            if (sulfur_scene_instance_get_occurrence_light_description(target.native, occurrence, &current) !=
                SULFUR_STATUS_SUCCESS || current is null)
                continue;
            sulfur_scene_light light = *current;
            light.color = sulfur_vec3f(red, green, blue);
            sulfur_status status = sulfur_scene_instance_set_occurrence_light(target.native, occurrence, &light);
            if (status != SULFUR_STATUS_SUCCESS)
                return fail(failure, SceneStatus.failed, statusText(status));
            ++changed;
        }
        return changed != 0 ? SceneStatus.success
            : fail(failure, SceneStatus.lightNotFound, "the entity's representation holds no light");
    }

    private bool acquireScene(string sceneResource, out ResourceHandle scene, ref SceneFailure failure)
    {
        sulfur_status status = context.resourceCache().acquire(loader.classId, sceneResource, scene);
        if (status == SULFUR_STATUS_SUCCESS && sceneAsset(scene) !is null)
            return true;
        SceneStatus reported;
        string reason;
        if (!loader.takeFailure(sceneResource, reported, reason))
        {
            reported = SceneStatus.resourceUnavailable;
            reason = statusText(status);
        }
        fail(failure, reported, reason);
        return false;
    }

    private static SceneStatus fail(ref SceneFailure failure, SceneStatus status, string reason)
    {
        failure.status = status;
        failure.reason = reason;
        return status;
    }

    private DomainInstances recordFor(Domain domain)
    {
        foreach (record; domains)
            if (record.domain is domain)
                return record;
        DomainInstances record = new DomainInstances;
        record.domain = domain;
        domains ~= record;
        return record;
    }

    private Instance find(SceneInstanceHandle handle)
    {
        foreach (record; domains)
            foreach (candidate; record.instances)
                if (candidate.handle == handle)
                    return candidate;
        return null;
    }

    /// Registered as this module's types, so Core refuses to deactivate the module while entities
    /// hold them and unregisters them when it is deactivated.
    private bool registerComponentType(T)()
    {
        return context.types().register!T(sulfurSceneModuleIdentifier) == TypeRegistrationStatus.success;
    }

    private static EntityKey keyOf(EntityReference entity)
    {
        return EntityKey(entity.domainIdentifier, entity.entityIdentifier);
    }

    private SceneEntity sceneEntity(EntityReference entity)
    {
        SceneEntity* found = keyOf(entity) in sceneEntities;
        return found is null || (*found).entity != entity ? null : *found;
    }

    private Domain liveDomain(ulong domainIdentifier)
    {
        foreach (domain; context.domains().enumerate())
            if (domain.id() == domainIdentifier)
                return domain;
        return null;
    }

    /// The instance that represents the entity and the node within it: its placement in its host, or
    /// its own instance as a whole (`uint.max`).
    private Instance representation(SceneEntity record, out uint occurrence)
    {
        occurrence = uint.max;
        if (record is null)
            return null;
        if (record.placed())
        {
            occurrence = record.occurrence;
            return find(record.host);
        }
        return find(record.instance);
    }

    /// The scene whose document behavior plays animations for the entity's representation.
    private bool animatedScene(EntityReference entity, out Instance target, ref SceneFailure failure)
    {
        SceneEntity record = sceneEntity(entity);
        uint occurrence;
        target = representation(record, occurrence);
        if (target is null)
        {
            fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
            return false;
        }
        if (target.behavior is null)
        {
            fail(failure, SceneStatus.animationNotFound, "the scene has no animations");
            return false;
        }
        return true;
    }

    private static void reportEntityFailure(EntityReference entity, SceneFailure failure)
    {
        stderr.writeln(sulfurSceneModuleIdentifier, ": entity ", entity.entityIdentifier, " in domain '",
            entity.domainName, "': ", failure.describe(), ".");
    }

    private static SceneComponentKind componentKindOf(const(char)[] type)
    {
        if (type == componentIdentifierOf!SceneInstanceComponent)
            return SceneComponentKind.instance;
        if (type == componentIdentifierOf!SceneNodeComponent)
            return SceneComponentKind.node;
        if (type == componentIdentifierOf!SceneMountComponent)
            return SceneComponentKind.mount;
        if (type == componentIdentifierOf!SceneTransformComponent)
            return SceneComponentKind.transform;
        return SceneComponentKind.none;
    }

    private void followComponent(Domain domain, EntityReference entity, SceneComponentKind kind)
    {
        SceneEntity* found = keyOf(entity) in sceneEntities;
        SceneEntity record = found is null ? null : *found;
        if (record is null || record.entity != entity)
        {
            if (record !is null)
                forgetEntity(keyOf(entity));
            record = new SceneEntity;
            record.domain = domain;
            record.entity = entity;
            sceneEntities[keyOf(entity)] = record;
        }
        final switch (kind)
        {
            case SceneComponentKind.none: break;
            case SceneComponentKind.instance: record.holdsInstance = true; break;
            case SceneComponentKind.node: record.holdsNode = true; break;
            case SceneComponentKind.mount: record.holdsMount = true; break;
            case SceneComponentKind.transform: record.holdsTransform = true; break;
        }
        refreshInstance(record);
        refreshPlacement(record);
        refreshVisibility(record);
        pushTransform(record);
    }

    private void unfollowComponent(EntityKey key, SceneComponentKind kind)
    {
        SceneEntity* found = key in sceneEntities;
        if (found is null)
            return;
        SceneEntity record = *found;
        final switch (kind)
        {
            case SceneComponentKind.none:
                break;
            case SceneComponentKind.instance:
                record.holdsInstance = false;
                replaceInstance(record, null);
                record.instanceFailure = SceneFailure.init;
                break;
            case SceneComponentKind.node:
            case SceneComponentKind.mount:
                if (kind == SceneComponentKind.node)
                    record.holdsNode = false;
                else
                    record.holdsMount = false;
                unplace(record);
                record.node = record.mountScene = record.mountParent = null;
                record.placementFailure = SceneFailure.init;
                record.attempt = PlacementAttempt.init;
                break;
            case SceneComponentKind.transform:
                record.holdsTransform = false;
                record.transformCurrent = false;
                record.transformFailure = SceneFailure.init;
                break;
        }
        if (!record.holdsAny())
            forgetEntity(key);
    }

    private void forgetEntity(EntityKey key)
    {
        SceneEntity* found = key in sceneEntities;
        if (found is null)
            return;
        SceneEntity record = *found;
        unplace(record);
        replaceInstance(record, null);
        reveal(record);
        sceneEntities.remove(key);
    }

    /// Applies an edited `SceneInstanceComponent.scene`. A scene that cannot be instantiated is reported
    /// once and not retried until the component names another scene.
    private void refreshInstance(SceneEntity record)
    {
        if (!record.holdsInstance)
            return;
        SceneInstanceComponent* component = record.domain.components().get!SceneInstanceComponent(record.entity);
        if (component is null || component.scene == record.scene)
            return;
        replaceInstance(record, component.scene);
    }

    private void replaceInstance(SceneEntity record, string scene)
    {
        if (record.instance.isValid())
        {
            SceneInstanceHandle previous = record.instance;
            if (record.hiddenInstance == previous)
                reveal(record);
            record.instance = SceneInstanceHandle.init;
            destroyInstance(previous);
        }
        record.scene = scene;
        record.instanceFailure = SceneFailure.init;
        if (scene.length == 0)
            return;
        SceneInstanceHandle created;
        SceneFailure failure;
        if (createInstance(record.domain.identifier(), scene, created, failure) != SceneStatus.success)
        {
            record.instanceFailure = failure;
            reportEntityFailure(record.entity, failure);
            return;
        }
        record.instance = created;
    }

    /// Keeps the entity placed in its host's instance as its node or mount component describes: binds or
    /// mounts when the host and its instance exist, swaps a mounted scene in place, and finds the
    /// entity's node again when the host's structure changes.
    private void refreshPlacement(SceneEntity record)
    {
        if (!record.holdsNode && !record.holdsMount)
            return;
        if (record.holdsNode && record.holdsMount)
        {
            unplace(record);
            fail(record.placementFailure, SceneStatus.unsupported,
                "an entity is placed by either SceneNodeComponent or SceneMountComponent, not both");
            return;
        }
        string node, scene, parent;
        if (record.holdsNode)
        {
            SceneNodeComponent* component = record.domain.components().get!SceneNodeComponent(record.entity);
            if (component is null)
                return;
            node = component.node;
        }
        else
        {
            SceneMountComponent* component = record.domain.components().get!SceneMountComponent(record.entity);
            if (component is null)
                return;
            scene = component.scene;
            parent = component.parent;
        }

        if (record.placed())
        {
            Instance target = find(record.host);
            bool sameInputs = record.node == node && record.mountScene == scene && record.mountParent == parent;
            if (sameInputs && sulfur_scene_instance_structure_revision(target.native) == record.structureRevision)
                return;
            if (sameInputs && relocate(record, target))
                return;
            if (record.holdsMount && record.mountParent == parent && record.mountScene != scene && scene.length != 0)
            {
                SceneFailure failure;
                failure.resource = scene;
                if (mountScene(target, record.mountDefinition, scene, failure) == SceneStatus.success)
                {
                    record.mountScene = scene;
                    if (relocate(record, target))
                        return;
                }
                else
                {
                    unplace(record);
                    record.mountScene = scene;
                    record.placementFailure = failure;
                    reportEntityFailure(record.entity, failure);
                    return;
                }
            }
            unplace(record);
        }
        place(record, node, scene, parent);
    }

    private void place(SceneEntity record, string node, string scene, string parent)
    {
        record.node = node;
        record.mountScene = scene;
        record.mountParent = parent;
        record.placementFailure = SceneFailure.init;
        if (record.holdsMount && scene.length == 0)
            return;
        Instance target = hostInstance(record, record.placementFailure);
        if (target is null)
            return;
        PlacementAttempt attempt = PlacementAttempt(target.handle,
            sulfur_scene_instance_structure_revision(target.native), node, scene, parent);
        if (record.attempt.host == attempt.host && record.attempt.structureRevision == attempt.structureRevision &&
            record.attempt.node == node && record.attempt.scene == scene && record.attempt.parent == parent)
        {
            record.placementFailure = record.attempt.failure;
            return;
        }
        uint occurrence;
        uint definition = uint.max;
        bool placed = record.holdsNode ? findOccurrence(target, node, occurrence, attempt.failure)
            : mount(target, scene, parent, definition, occurrence, attempt.failure);
        record.attempt = attempt;
        if (!placed)
        {
            record.placementFailure = attempt.failure;
            reportEntityFailure(record.entity, attempt.failure);
            return;
        }
        record.host = target.handle;
        record.occurrence = occurrence;
        record.mountDefinition = definition;
        record.structureRevision = sulfur_scene_instance_structure_revision(target.native);
        record.transformCurrent = false;
        placedNodes[NodeKey(target.handle.value, occurrence)] = record.entity;
    }

    /// Finds the entity's node again after its host's structure changed: by name for a bound node, by
    /// its definition for a mounted scene.
    private bool relocate(SceneEntity record, Instance target)
    {
        uint occurrence;
        if (record.mountDefinition != uint.max)
            occurrence = sulfur_scene_next_occurrence(sulfur_scene_instance_get_asset(target.native),
                record.mountDefinition, uint.max);
        else
        {
            SceneFailure ignored;
            if (!findOccurrence(target, record.node, occurrence, ignored))
                occurrence = uint.max;
        }
        if (occurrence == uint.max)
            return false;
        placedNodes.remove(NodeKey(target.handle.value, record.occurrence));
        placedNodes[NodeKey(target.handle.value, occurrence)] = record.entity;
        if (record.hidden && record.hiddenInstance == target.handle)
            foreach (ref hidden; record.hiddenOccurrences)
                if (hidden == record.occurrence)
                    hidden = occurrence;
        record.occurrence = occurrence;
        record.structureRevision = sulfur_scene_instance_structure_revision(target.native);
        return true;
    }

    /// Removes the entity from its host: a mounted scene and its node are removed from the host's
    /// instance, a bound node is left as authored.
    private void unplace(SceneEntity record)
    {
        if (!record.placed())
            return;
        if (record.hiddenInstance == record.host)
            reveal(record);
        placedNodes.remove(NodeKey(record.host.value, record.occurrence));
        Instance target = find(record.host);
        if (target !is null && record.mountDefinition != uint.max)
        {
            sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(target.native);
            for (uint occurrence = sulfur_scene_next_occurrence(asset, record.mountDefinition, uint.max);
                occurrence != uint.max;
                occurrence = sulfur_scene_next_occurrence(asset, record.mountDefinition, uint.max))
            {
                if (sulfur_scene_instance_remove_occurrence(target.native, occurrence) != SULFUR_STATUS_SUCCESS)
                    break;
                asset = sulfur_scene_instance_get_asset(target.native);
            }
            cast(void) sulfur_scene_instance_remove_definition(target.native, record.mountDefinition);
        }
        record.host = SceneInstanceHandle.init;
        record.occurrence = uint.max;
        record.mountDefinition = uint.max;
    }

    /// The instance of the entity the record's entity relates to through `sceneHostRelationship`.
    private Instance hostInstance(SceneEntity record, ref SceneFailure failure)
    {
        Entity live;
        if (record.domain.entities().resolve(record.entity, live) != EntityStatus.success)
            return null;
        EntityReference[] hosts = live.related(sceneHostRelationship);
        if (hosts.length != 1)
        {
            fail(failure, SceneStatus.instanceNotFound, hosts.length == 0
                ? "no '" ~ sceneHostRelationship ~ "' relationship"
                : "more than one '" ~ sceneHostRelationship ~ "' relationship");
            return null;
        }
        SceneEntity* host = keyOf(hosts[0]) in sceneEntities;
        Instance target = host is null ? null : find((*host).instance);
        if (target is null)
            fail(failure, SceneStatus.instanceNotFound, "host entity " ~ hosts[0].entityIdentifier.to!string ~
                " holds no scene instance");
        return target;
    }

    /// The first live occurrence named `name`.
    private static bool findOccurrence(Instance target, string name, out uint occurrence, ref SceneFailure failure)
    {
        occurrence = uint.max;
        if (sulfur_scene_instance_find_occurrence(target.native, uint.max, name.toStringz, &occurrence) ==
            SULFUR_STATUS_SUCCESS && occurrence != uint.max)
            return true;
        occurrence = uint.max;
        failure.resource = target.resource;
        fail(failure, SceneStatus.invalidNode, "no node named '" ~ name ~ "'");
        return false;
    }

    /// Places `scene` in the host as a node of its own: a new definition instantiated beneath `parent`
    /// (or at the top of the host), with the scene composed beneath it.
    private bool mount(Instance target, string scene, string parent, out uint definition, out uint occurrence,
        ref SceneFailure failure)
    {
        definition = occurrence = uint.max;
        uint parentOccurrence = uint.max;
        if (parent.length != 0 && !findOccurrence(target, parent, parentOccurrence, failure))
            return false;
        failure.resource = scene;
        sulfur_scene_node node = sulfur_scene_node_default();
        sulfur_status status = sulfur_scene_instance_add_definition(target.native, &node, &definition);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            definition = uint.max;
            fail(failure, SceneStatus.failed, statusText(status));
            return false;
        }
        uint created;
        status = sulfur_scene_instance_instantiate(target.native, definition, parentOccurrence, &created);
        if (status == SULFUR_STATUS_SUCCESS && mountScene(target, definition, scene, failure) == SceneStatus.success)
        {
            occurrence = sulfur_scene_next_occurrence(sulfur_scene_instance_get_asset(target.native), definition,
                uint.max);
            return true;
        }
        if (status != SULFUR_STATUS_SUCCESS)
            fail(failure, SceneStatus.failed, statusText(status));
        else
            cast(void) sulfur_scene_instance_remove_occurrence(target.native, created);
        cast(void) sulfur_scene_instance_remove_definition(target.native, definition);
        definition = uint.max;
        return false;
    }

    /// Composes the scene stored at `sceneResource` beneath `definition`, replacing what was composed
    /// there. Sulfur converts it from its axes and units to the host's. Sulfur's release callback drops
    /// the cache handle.
    private SceneStatus mountScene(Instance target, uint definition, string sceneResource, ref SceneFailure failure)
    {
        ResourceHandle scene;
        if (!acquireScene(sceneResource, scene, failure))
            return failure.status;
        sulfur_scene_asset* child = sceneAsset(scene);

        auto owner = cast(ResourceHandle*) malloc(ResourceHandle.sizeof);
        if (owner is null)
        {
            scene.release();
            return fail(failure, SceneStatus.failed, statusText(SULFUR_STATUS_ALLOCATION_FAILED));
        }
        emplace(owner, scene);
        sulfur_scene_subscene_mapping mapping;
        sulfur_status status = sulfur_scene_instance_replace_subscene(target.native, definition, child, 0,
            &releaseAttachedScene, owner, &mapping);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            releaseAttachedScene(owner);
            return fail(failure, status == SULFUR_STATUS_INVALID_ARGUMENT ? SceneStatus.invalidNode
                : SceneStatus.failed, statusText(status));
        }
        return SceneStatus.success;
    }

    /// Hides an inactive entity's representation and shows it again once the entity is active, with
    /// the visibility its scene evaluates. Nothing is destroyed.
    private void refreshVisibility(SceneEntity record)
    {
        Entity live;
        bool active = record.domain.entities().resolve(record.entity, live) == EntityStatus.success &&
            live.state() == EntityLifecycleState.active;
        if (active)
        {
            reveal(record);
            return;
        }
        if (record.hidden)
            return;
        uint occurrence;
        Instance target = representation(record, occurrence);
        if (target is null)
            return;
        sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(target.native);
        uint[] hiding;
        foreach (uint candidate; 0 .. asset.node_count)
        {
            bool represents = occurrence != uint.max ? candidate == occurrence
                : sulfur_scene_occurrence_exists(asset, candidate) && asset.nodes[candidate].parent == uint.max;
            if (represents && sulfur_scene_instance_set_hidden(target.native, candidate, true) == SULFUR_STATUS_SUCCESS)
                hiding ~= candidate;
        }
        record.hidden = true;
        record.hiddenInstance = target.handle;
        record.hiddenOccurrences = hiding;
    }

    private void reveal(SceneEntity record)
    {
        if (!record.hidden)
            return;
        Instance target = find(record.hiddenInstance);
        if (target !is null)
            foreach (occurrence; record.hiddenOccurrences)
                cast(void) sulfur_scene_instance_set_hidden(target.native, occurrence, false);
        record.hidden = false;
        record.hiddenInstance = SceneInstanceHandle.init;
        record.hiddenOccurrences = null;
    }

    /// Validates the transform's authority. An unknown authority is reported once.
    private SceneTransformComponent* transformComponent(SceneEntity record)
    {
        if (!record.holdsTransform)
            return null;
        SceneTransformComponent* component = record.domain.components().get!SceneTransformComponent(record.entity);
        if (component is null)
            return null;
        if (component.authority == sceneAuthority || component.authority == gameplayAuthority ||
            component.authority == physicsAuthority)
        {
            record.transformFailure = SceneFailure.init;
            return component;
        }
        string reason = "unknown transform authority '" ~ component.authority ~ "'; use '" ~ sceneAuthority ~
            "', '" ~ gameplayAuthority ~ "' or '" ~ physicsAuthority ~ "'";
        if (record.transformFailure.reason != reason)
        {
            fail(record.transformFailure, SceneStatus.failed, reason);
            reportEntityFailure(record.entity, record.transformFailure);
        }
        return null;
    }

    /// Gameplay authority: writes the component's transform to the representing node when it changed
    /// or the node was bound or placed again.
    private void pushTransform(SceneEntity record)
    {
        SceneTransformComponent* component = transformComponent(record);
        if (component is null || component.authority != gameplayAuthority)
            return;
        if (record.transformCurrent && *component == record.transform)
            return;
        uint occurrence;
        Instance target = representation(record, occurrence);
        if (target is null)
            return;
        sulfur_mat4d rotation;
        sulfur_status status = sulfur_transform_from_quat_f64(sulfur_quatd(component.rotationX, component.rotationY,
            component.rotationZ, component.rotationW), &rotation);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            sulfur_mat4d local = sulfur_transform_compose_f64(
                sulfur_transform_translation_f64(sulfur_vec3d(component.translationX, component.translationY,
                    component.translationZ)),
                sulfur_transform_compose_f64(rotation, sulfur_transform_scale_f64(sulfur_vec3d(component.scaleX,
                    component.scaleY, component.scaleZ))));
            if (occurrence == uint.max)
            {
                sulfur_mat4d root = sulfur_transform_compose_f64(local, target.presentation);
                status = sulfur_scene_instance_set_root_f64(target.native, root);
                if (status == SULFUR_STATUS_SUCCESS)
                    target.root = root;
            }
            else
            {
                // An authored placement (an X3D translation, for one) adds its position to the local
                // transform. Gameplay now drives the whole transform, so the placement's position is
                // disabled; it was already part of the values gameplay took over.
                sulfur_scene_placement placement;
                status = sulfur_scene_instance_get_placement(target.native, occurrence, &placement);
                if (status == SULFUR_STATUS_SUCCESS && placement.frame !is null)
                    status = SULFUR_STATUS_UNSUPPORTED;
                if (status == SULFUR_STATUS_SUCCESS && placement.enabled)
                {
                    placement.enabled = false;
                    status = sulfur_scene_instance_set_placement(target.native, occurrence, &placement);
                }
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_scene_instance_set_local_f64(target.native, occurrence, local);
            }
        }
        record.transform = *component;
        record.transformCurrent = true;
        if (status != SULFUR_STATUS_SUCCESS)
        {
            fail(record.transformFailure, SceneStatus.failed, "the transform cannot be applied: " ~
                statusText(status));
            reportEntityFailure(record.entity, record.transformFailure);
        }
    }

    /// Scene authority: reports the representing node's evaluated transform, relative to its parent, in
    /// the component. An entity's own instance has no authored root transform to report.
    private void pullTransform(SceneEntity record)
    {
        SceneTransformComponent* component = transformComponent(record);
        if (component is null || component.authority != sceneAuthority)
            return;
        uint occurrence;
        Instance target = representation(record, occurrence);
        if (target is null || occurrence == uint.max || !sulfur_scene_instance_is_evaluated(target.native))
            return;
        // The transform relative to the parent is the evaluated world transform brought into the
        // parent's world: the local transform alone omits an authored placement's position.
        uint parent = sulfur_scene_instance_parent(target.native, occurrence);
        sulfur_mat4d world, geometryWorld, base, inverseBase;
        if (parent == uint.max)
            base = target.root;
        else if (sulfur_scene_instance_get_world_f64(target.native, parent, &base, &geometryWorld) !=
            SULFUR_STATUS_SUCCESS)
            return;
        sulfur_scene_placement placement;
        if (sulfur_scene_instance_get_placement(target.native, occurrence, &placement) == SULFUR_STATUS_SUCCESS &&
            placement.frame !is null)
        {
            fail(record.transformFailure, SceneStatus.unsupported,
                "the node is placed in a reference frame, whose transform Sulfur does not publish");
            return;
        }
        if (sulfur_scene_instance_get_world_f64(target.native, occurrence, &world, &geometryWorld) !=
                SULFUR_STATUS_SUCCESS ||
            sulfur_transform_inverse_f64(base, &inverseBase) != SULFUR_STATUS_SUCCESS)
            return;
        sulfur_mat4d local = sulfur_transform_compose_f64(inverseBase, world);
        sulfur_vec3d translation, scale;
        sulfur_quatd rotation;
        if (sulfur_transform_decompose_trs_f64(local, &translation, &rotation, &scale) != SULFUR_STATUS_SUCCESS)
            return;
        component.translationX = translation.x;
        component.translationY = translation.y;
        component.translationZ = translation.z;
        component.rotationX = rotation.x;
        component.rotationY = rotation.y;
        component.rotationZ = rotation.z;
        component.rotationW = rotation.w;
        component.scaleX = scale.x;
        component.scaleY = scale.y;
        component.scaleZ = scale.z;
        record.transform = *component;
        record.transformCurrent = true;
    }

    /// Applies component edits and entity activation made since the last frame, before evaluation:
    /// entities' own instances first, so the placements that depend on them find them.
    private void refreshAssociations()
    {
        foreach (record; sceneEntities.byValue)
            refreshInstance(record);
        foreach (record; sceneEntities.byValue)
            refreshPlacement(record);
        foreach (record; sceneEntities.byValue)
        {
            refreshVisibility(record);
            pushTransform(record);
        }
    }

    /// Drops every association with an instance that is being destroyed. Placements wait for their
    /// host to have an instance again; an entity's own instance is not recreated until its component
    /// names another scene.
    private void forgetInstance(SceneInstanceHandle instance)
    {
        foreach (record; sceneEntities.byValue)
        {
            if (record.hiddenInstance == instance)
            {
                record.hidden = false;
                record.hiddenInstance = SceneInstanceHandle.init;
                record.hiddenOccurrences = null;
            }
            if (record.instance == instance)
                record.instance = SceneInstanceHandle.init;
            if (record.host == instance)
            {
                placedNodes.remove(NodeKey(instance.value, record.occurrence));
                record.host = SceneInstanceHandle.init;
                record.occurrence = uint.max;
                record.mountDefinition = uint.max;
                record.attempt = PlacementAttempt.init;
                fail(record.placementFailure, SceneStatus.instanceNotFound, "the host's scene instance was destroyed");
            }
        }
    }

    /// Announces the instance's destruction, so its consumers release what borrows it, then destroys
    /// the Sulfur instance, which releases the scenes attached to it, and then its own reference to
    /// its scene, because an imported scene must outlive its instances.
    private void release(Instance instance)
    {
        forgetInstance(instance.handle);
        if (events !is null)
        {
            SceneInstanceDestroyingEvent payload = SceneInstanceDestroyingEvent(context.id(), instance.handle);
            cast(void) sulfur_event_emit(events, cast(sulfur_event_type*) &sceneInstanceDestroyingEventType,
                &payload);
        }
        sulfur_scene_document_runtime_destroy(instance.behavior);
        instance.behavior = null;
        sulfur_scene_instance_destroy(instance.native);
        instance.native = null;
        instance.scene.release();
        if (instance.audioRenderer !is null)
        {
            instance.audio.releaseSceneRenderer(instance.audioRenderer);
            instance.audioRenderer = null;
        }
    }

    private void releaseInstances(DomainInstances record)
    {
        foreach_reverse (instance; record.instances)
            release(instance);
        record.instances = null;
    }

    private void releaseDomain(ulong domainIdentifier)
    {
        foreach (key; sceneEntities.keys)
            if (key.domain == domainIdentifier)
                forgetEntity(key);
        foreach (index, record; domains)
        {
            if (record.domain.id() == domainIdentifier)
            {
                releaseInstances(record);
                domains = domains[0 .. index] ~ domains[index + 1 .. $];
                return;
            }
        }
    }

    private static extern(C) void releaseAttachedScene(void* owner)
    {
        auto scene = cast(ResourceHandle*) owner;
        scene.release();
        free(owner);
    }

    private static extern(C) sulfur_event_flow releaseDestroyedDomain(const(void)* payload, void* user)
    {
        try
        {
            SulfurSceneModule self = cast(SulfurSceneModule) user;
            auto destroyed = cast(const(DomainDestroyedEvent)*) payload;
            if (destroyed.contextIdentifier == self.context.id())
                self.releaseDomain(destroyed.domainIdentifier);
        }
        catch (Exception)
        {
        }
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow followComponentEvent(const(void)* payload, void* user)
    {
        try
        {
            SulfurSceneModule self = cast(SulfurSceneModule) user;
            auto event = cast(const(ComponentLifecycleEvent)*) payload;
            if (event.contextIdentifier != self.context.id())
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            SceneComponentKind kind = componentKindOf(event.typeIdentifierBuffer[0 .. event.typeIdentifierLength]);
            if (kind == SceneComponentKind.none)
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            EntityKey key = EntityKey(event.domainIdentifier, event.entityIdentifier);
            if (event.kind == ComponentLifecycleEventKind.removed)
            {
                self.unfollowComponent(key, kind);
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            }
            Domain domain = self.liveDomain(event.domainIdentifier);
            if (domain is null)
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            self.followComponent(domain, EntityReference(domain.identifier(), event.domainIdentifier,
                event.entityIdentifier, event.contextIdentifier, event.entityGeneration), kind);
        }
        catch (Exception)
        {
        }
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_status evaluateInstances(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurSceneModule self = cast(SulfurSceneModule) user;
            self.refreshAssociations();
            foreach (record; self.domains)
            {
                double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
                foreach (instance; record.instances)
                {
                    sulfur_status status = sulfur_scene_document_runtime_step(instance.behavior, seconds,
                        instance.aspect);
                    if (status != SULFUR_STATUS_SUCCESS)
                        return status;
                }
            }
            sulfur_status loaded = self.serviceDeferredLoads();
            if (loaded != SULFUR_STATUS_SUCCESS)
                return loaded;
            sulfur_status animated = self.applyMountedAnimations();
            if (animated != SULFUR_STATUS_SUCCESS)
                return animated;
            foreach (entity; self.sceneEntities.byValue)
                self.pullTransform(entity);
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    private sulfur_status serviceDeferredLoads()
    {
        DeferredLoad[] loads;
        scope (exit)
        {
            foreach (ref load; loads)
            {
                if (load.request is null)
                    continue;
                sulfur_scene_document_load_cancel(load.request);
                cast(void) sulfur_scene_document_runtime_complete_load(load.instance.behavior, load.request,
                    load.seconds);
                sulfur_scene_document_load_destroy(load.request);
            }
        }

        foreach (record; domains)
        {
            double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            foreach (instance; record.instances)
            {
                sulfur_scene_document_load* request;
                sulfur_status status = sulfur_scene_document_runtime_take_load(instance.behavior, seconds, &request);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
                if (request !is null)
                    loads ~= DeferredLoad(instance, request, seconds);
            }
        }
        if (loads.length != 0)
        {
            sulfur_scheduler_run_native(loads.length, 65536.0 * loads.length, &runDeferredLoads, loads.ptr);
            foreach (ref load; loads)
            {
                sulfur_status status = sulfur_scene_document_runtime_complete_load(load.instance.behavior,
                    load.request, load.seconds);
                sulfur_scene_document_load_destroy(load.request);
                load.request = null;
                if (status != SULFUR_STATUS_SUCCESS && status != SULFUR_STATUS_RESOURCE_BUSY)
                    stderr.writeln(sulfurSceneModuleIdentifier, ": deferred resource in '", load.instance.resource,
                        "': ", statusText(status), ".");
            }
        }

        foreach (record; domains)
        {
            foreach (instance; record.instances)
            {
                ulong revision;
                size_t count = sulfur_scene_document_runtime_diagnostic_count(instance.behavior, &revision);
                if (revision == instance.diagnosticRevision)
                    continue;
                instance.diagnosticRevision = revision;
                sulfur_scene_document_diagnostic diagnostic;
                if (count != 0 && sulfur_scene_document_runtime_get_diagnostic(instance.behavior, count - 1,
                    &diagnostic) == SULFUR_STATUS_SUCCESS)
                    stderr.writeln(sulfurSceneModuleIdentifier, ": scene '", instance.resource, "': ",
                        SulfurSceneLoader.diagnosticText(diagnostic), ".");
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static extern(C) void runDeferredLoads(void* user, ulong first, ulong end, uint worker)
    {
        auto loads = cast(DeferredLoad*) user;
        foreach (index; first .. end)
            cast(void) sulfur_scene_document_load_run(loads[index].request);
    }
}

private string findSceneScriptWorker()
{
    enum worker = "sulfur-embed-javascript-worker";
    enum sdk = "+local_repository+sulfur_sdk";
    string executable = thisExePath();
    string executableDirectory = dirName(executable);
    string runfiles = environment.get("RUNFILES_DIR", null);
    if (runfiles.length != 0)
    {
        string path = buildPath(runfiles, sdk, "libexec", worker);
        if (exists(path) && isFile(path))
            return absolutePath(path);
    }
    foreach (path; [buildPath(executable ~ ".runfiles", sdk, "libexec", worker),
        buildPath(executableDirectory, "libexec", worker), buildPath(dirName(executableDirectory), "libexec", worker)])
    {
        if (exists(path) && isFile(path))
            return path;
    }
    return null;
}

ModuleDescriptor sulfurSceneModuleDescriptor(EngineContext context, string documentScriptWorker = null)
{
    SulfurSceneLoader loader = new SulfurSceneLoader(context);
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurSceneModuleIdentifier;
    descriptor.displayName = "Sulfur Scene";
    descriptor.description = "Scene assets loaded by Sulfur's format libraries and instances evaluated by Sulfur Scene.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.providedCapabilities = [sceneCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.server,
        ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurSceneModule(context, loader,
        documentScriptWorker.length == 0 ? findSceneScriptWorker() : absolutePath(documentScriptWorker));
    return descriptor;
}
