// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.module_descriptors;
import bluelava.core.resource : nativeAssetResolver, nativeAssetResolveUser, nativeRelativeAssetResolver;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.modules.scene.api;
import bluelava.sulfur.native;
import core.lifetime : emplace;
import core.stdc.stdlib : calloc, free, malloc;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurSceneModuleIdentifier = "bluelava.scene.sulfur";

/// Resource cache class holding scenes loaded by Sulfur's format libraries.
enum sulfurSceneResourceClass = "bluelava.scene.sulfur";

/// Sulfur-specific access to scene instances, for Sulfur-based consumers that edit, query or
/// render an instance through Sulfur's Scene and Graphics APIs.
interface SulfurSceneAccess
{
    /// Borrowed: valid until the instance is destroyed, and used by one host caller at a time on
    /// the runtime owner thread. Never destroy it.
    sulfur_scene_instance* nativeInstance(SceneInstanceHandle instance);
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

/// A scene loaded by Sulfur. X3D documents are loaded by Sulfur's X3D library, which composes
/// their Inline documents (X3D, glTF and GLB) itself. Every other scene is loaded by Sulfur's
/// model library, which identifies OBJ, FBX, glTF and GLB. Lives in native memory owned by the
/// resource cache.
private struct SulfurLoadedScene
{
    sulfur_x3d* x3d;
    sulfur_model* model;
}

private sulfur_scene_asset* sceneAsset(ref const ResourceHandle scene)
{
    auto loaded = cast(SulfurLoadedScene*) scene.object();
    if (loaded is null)
        return null;
    return loaded.x3d !is null ? sulfur_x3d_get_scene(loaded.x3d) : sulfur_model_get_scene(loaded.model);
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
        void* resolveUser = nativeAssetResolveUser(context.resources());
        sulfur_asset_resource source;
        sulfur_status status = nativeAssetResolver()(identifier.toStringz, size_t.max, resolveUser, &source);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            failures[identifier] = Failure(SceneStatus.resourceUnavailable, statusText(status));
            return status;
        }
        scope (exit) sulfur_asset_resource_release(&source);

        auto loaded = cast(SulfurLoadedScene*) calloc(1, SulfurLoadedScene.sizeof);
        if (loaded is null)
            return SULFUR_STATUS_ALLOCATION_FAILED;
        const(ubyte)[] bytes = (cast(const(ubyte)*) source.data)[0 .. source.size];
        string reason;
        status = startsAsXml(bytes)
            ? loadX3d(bytes, identifier, resolveUser, loaded, reason)
            : loadModel(bytes, identifier, resolveUser, loaded, reason);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            free(loaded);
            failures[identifier] = Failure(SceneStatus.invalidScene,
                reason.length != 0 ? reason : statusText(status));
            return status;
        }
        object = loaded;
        residentBytes = source.size;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status destroy(void* object)
    {
        auto loaded = cast(SulfurLoadedScene*) object;
        if (loaded !is null)
        {
            sulfur_x3d_destroy(loaded.x3d);
            sulfur_model_destroy(loaded.model);
            free(loaded);
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Document scripts are not converted: this module creates no X3D runtime, so no embedded
    /// script can run (AD-22).
    private static sulfur_status loadX3d(const(ubyte)[] bytes, string identifier, void* resolveUser,
        SulfurLoadedScene* loaded, out string reason)
    {
        sulfur_x3d_config config;
        sulfur_x3d_config_default(&config);
        config.resolve = nativeAssetResolver();
        config.resolve_relative = nativeRelativeAssetResolver();
        config.resolve_user = resolveUser;
        config.enable_scripts = false;

        sulfur_x3d_document_diagnostic diagnostic;
        sulfur_x3d_document* document;
        sulfur_status status = sulfur_x3d_document_load_memory(bytes.ptr, bytes.length, identifier.toStringz,
            &config, &diagnostic, &document);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_x3d_document_convert(document, &diagnostic, &loaded.x3d);
            sulfur_x3d_document_destroy(document);
        }
        if (status != SULFUR_STATUS_SUCCESS)
        {
            loaded.x3d = null;
            reason = x3dDiagnosticText(diagnostic);
            return status;
        }

        const(sulfur_x3d_scene_info)* info = sulfur_x3d_get_scene_info(loaded.x3d);
        if (info !is null && info.unsupported_count != 0)
            stderr.writeln(sulfurSceneModuleIdentifier, ": warning: scene '", identifier, "' has ",
                info.unsupported_count, " unsupported or unresolved feature(s), first: ",
                x3dDiagnosticText(info.first_unsupported), ".");
        return SULFUR_STATUS_SUCCESS;
    }

    private static sulfur_status loadModel(const(ubyte)[] bytes, string identifier, void* resolveUser,
        SulfurLoadedScene* loaded, out string reason)
    {
        sulfur_model_config config;
        config.format = sulfur_model_format.SULFUR_MODEL_AUTO;
        config.resolve = nativeAssetResolver();
        config.resolve_relative = nativeRelativeAssetResolver();
        config.resolve_user = resolveUser;

        sulfur_model_diagnostic diagnostic;
        sulfur_status status = sulfur_model_load_memory(bytes.ptr, bytes.length, identifier.toStringz,
            &config, &diagnostic, &loaded.model);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            loaded.model = null;
            reason = modelDiagnosticText(diagnostic);
        }
        return status;
    }

    /// X3D is Sulfur's only XML scene encoding; the model library identifies every other format.
    private static bool startsAsXml(const(ubyte)[] bytes)
    {
        size_t first = bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF ? 3 : 0;
        while (first < bytes.length && (bytes[first] == ' ' || bytes[first] == '\t' ||
            bytes[first] == '\r' || bytes[first] == '\n'))
            ++first;
        return first < bytes.length && bytes[first] == '<';
    }

    private static string x3dDiagnosticText(ref const sulfur_x3d_document_diagnostic diagnostic)
    {
        string text = diagnostic.reason.ptr.fromStringz.idup;
        string source = diagnostic.effective_url[0] != 0 ? diagnostic.effective_url.ptr.fromStringz.idup
            : diagnostic.source.ptr.fromStringz.idup;
        if (source.length != 0)
            text ~= " (" ~ source ~ (diagnostic.line != 0 ? ":" ~ diagnostic.line.to!string : "") ~ ")";
        else if (diagnostic.line != 0)
            text ~= " (line " ~ diagnostic.line.to!string ~ ")";
        return text;
    }

    private static string modelDiagnosticText(ref const sulfur_model_diagnostic diagnostic)
    {
        switch (diagnostic.format)
        {
            case sulfur_model_format.SULFUR_MODEL_OBJ:
                return diagnostic.obj.reason.ptr.fromStringz.idup ~
                    (diagnostic.obj.line != 0 ? " (line " ~ diagnostic.obj.line.to!string ~ ")" : "");
            case sulfur_model_format.SULFUR_MODEL_FBX:
                return diagnostic.fbx.reason.ptr.fromStringz.idup;
            case sulfur_model_format.SULFUR_MODEL_GLTF:
            case sulfur_model_format.SULFUR_MODEL_GLB:
                return diagnostic.gltf.asset.reason.ptr.fromStringz.idup;
            default:
                return null;
        }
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

private SceneConvention authoredConventionOf(const(sulfur_scene_asset)* asset)
{
    SceneConvention convention;
    convention.axes = SceneAxes(cast(SceneAxis) asset.axes.right, cast(SceneAxis) asset.axes.up,
        cast(SceneAxis) asset.axes.front);
    if (!convention.isSpecified())
        convention.axes = SceneAxes.init;
    convention.unitMeters = asset.unit_meters > 0 ? asset.unit_meters : 0;
    return convention;
}

/// True when a scene authored in `authored` already is in `target`. Sulfur records a scene's axes and
/// unit but offers no conversion between conventions (`sulfur-requests/011-scene-axis-conversion.md`).
private bool presentsIn(SceneConvention authored, SceneConvention target)
{
    bool axesMatch = !target.isSpecified() || authored.axes == target.axes;
    bool unitMatches = target.unitMeters == 0 || authored.unitMeters == target.unitMeters;
    return axesMatch && unitMatches;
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
/// evaluates every instance with `sulfur_scene_instance_update_at` at its domain's simulation time
/// in the runtime's prepare phase, and destroys a domain's instances when Core reports that the
/// domain was destroyed.
final class SulfurSceneModule : EngineModule, ModuleLifecycle, SceneCapability, SulfurSceneAccess
{
    private static final class Instance
    {
        SceneInstanceHandle handle;
        string resource;
        ResourceHandle scene;
        sulfur_scene_instance* native;
    }

    private static final class DomainInstances
    {
        Domain domain;
        SceneConvention convention;
        Instance[] instances;
    }

    private EngineContext context;
    private SulfurSceneLoader loader;
    private DomainInstances[] domains;
    private ulong nextHandle = 1;
    private sulfur_runtime_hook evaluationHook;
    private bool evaluationHookAdded;
    private sulfur_event_subscription domainSubscription;
    private bool domainSubscribed;
    private sulfur_event_context* events;

    private this(EngineContext context, SulfurSceneLoader loader)
    {
        this.context = context;
        this.loader = loader;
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
        events = context.eventContext();
        if (context.registerEvent(&domainDestroyedEventType, 0, &releaseDestroyedDomain,
            cast(void*) this, &domainSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        domainSubscribed = true;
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
        foreach_reverse (record; domains)
            releaseInstances(record);
        domains = null;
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

        SceneConvention target = convention == SceneConvention.init ? recordFor(domain).convention : convention;
        SceneConvention authored = authoredConventionOf(sceneAsset(scene));
        if (!presentsIn(authored, target))
            return fail(failure, SceneStatus.unsupportedConvention, "authored in " ~
                describeConvention(authored) ~ ", requested " ~ describeConvention(target) ~
                "; Sulfur offers no conversion between conventions yet");

        sulfur_scene_instance* native;
        sulfur_status status = sulfur_scene_instance_create(sceneAsset(scene), &native);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));

        Instance created = new Instance;
        created.handle = SceneInstanceHandle(nextHandle++);
        created.resource = sceneResource;
        created.scene = scene;
        created.native = native;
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
        ResourceHandle scene;
        if (!acquireScene(sceneResource, scene, failure))
            return failure.status;

        sulfur_scene_asset* child = sceneAsset(scene);
        sulfur_scene_asset* host = sulfur_scene_instance_get_asset(target.native);
        double scale = child.unit_meters > 0 && host.unit_meters > 0 ? child.unit_meters / host.unit_meters : 1.0;

        auto owner = cast(ResourceHandle*) malloc(ResourceHandle.sizeof);
        if (owner is null)
            return fail(failure, SceneStatus.failed, statusText(SULFUR_STATUS_ALLOCATION_FAILED));
        emplace(owner, scene);
        sulfur_scene_subscene_mapping mapping;
        sulfur_status status = sulfur_scene_instance_replace_subscene(target.native, parent.value, child, scale,
            &releaseAttachedScene, owner, &mapping);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            releaseAttachedScene(owner);
            return fail(failure, status == SULFUR_STATUS_INVALID_ARGUMENT ? SceneStatus.invalidNode
                : SceneStatus.failed, statusText(status));
        }
        return SceneStatus.success;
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

    sulfur_scene_instance* nativeInstance(SceneInstanceHandle instance)
    {
        Instance found = find(instance);
        return found is null ? null : found.native;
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

    /// Announces the instance's destruction, so its consumers release what borrows it, then destroys
    /// the Sulfur instance, which releases the scenes attached to it, and then its own reference to
    /// its scene, because an imported scene must outlive its instances.
    private void release(Instance instance)
    {
        if (events !is null)
        {
            SceneInstanceDestroyingEvent payload = SceneInstanceDestroyingEvent(context.id(), instance.handle);
            cast(void) sulfur_event_emit(events, cast(sulfur_event_type*) &sceneInstanceDestroyingEventType,
                &payload);
        }
        sulfur_scene_instance_destroy(instance.native);
        instance.native = null;
        instance.scene.release();
    }

    private void releaseInstances(DomainInstances record)
    {
        foreach_reverse (instance; record.instances)
            release(instance);
        record.instances = null;
    }

    private void releaseDomain(ulong domainIdentifier)
    {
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

    private static extern(C) sulfur_status evaluateInstances(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurSceneModule self = cast(SulfurSceneModule) user;
            foreach (record; self.domains)
            {
                double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
                foreach (instance; record.instances)
                {
                    sulfur_status status = sulfur_scene_instance_update_at(instance.native, seconds);
                    if (status != SULFUR_STATUS_SUCCESS)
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
}

ModuleDescriptor sulfurSceneModuleDescriptor(EngineContext context)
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
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurSceneModule(context, loader);
    return descriptor;
}
