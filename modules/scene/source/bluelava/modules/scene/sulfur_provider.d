// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.scene.script : ScriptSceneApi;
import bluelava.core.component : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.context : EngineContext, EngineExecutionMode;
import bluelava.core.domain : Domain, DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.domain_types : DomainLifecycleState, DomainStepMode;
import bluelava.core.entity_model : Entity, EntityLifecycleState, EntityReference, EntityStatus, PersistentEntityId;
import bluelava.core.persistence;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeRegistrationStatus, componentIdentifierOf;
import bluelava.core.module_descriptors;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceProvider, ResourceProviderRegistry;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.core.trust : ContentOrigin, NativeModuleSource;
import bluelava.modules.scene.api;
import bluelava.modules.scene.entity_api;
import bluelava.sulfur : SulfurSceneAudioAccess;
import bluelava.sulfur.native;
import core.lifetime : emplace;
import core.memory : GC;
import core.stdc.stdlib : free, malloc;
import std.conv : to;
import std.algorithm.comparison : min;
import std.file : exists, isFile, thisExePath;
import std.math : ceil, isFinite, sqrt;
import std.path : absolutePath, buildPath, dirName;
import std.process : environment;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurSceneModuleIdentifier = "bluelava.scene.sulfur";
private enum double documentSamplePeriod = 1.0 / 60;

/// `SULFUR_SCENE_DOCUMENT_NONE`, which ImportC does not translate.
private enum uint noDocumentAnimation = uint.max;

/// Resource cache class holding scenes loaded by Sulfur's format libraries.
enum sulfurSceneResourceClass = "bluelava.scene.sulfur";

/// Sulfur-specific access to scene instances, for Sulfur-based consumers that edit, query or
/// render an instance through Sulfur's Scene and Graphics APIs.
interface SulfurSceneAccess
{
    SceneEffectsComponent effects(SceneInstanceHandle handle);
    bool requestsShadows(SceneInstanceHandle handle);
    /// Borrowed: valid until the instance is destroyed, and used by one host caller at a time on
    /// the runtime owner thread. Never destroy it.
    sulfur_scene_instance* nativeInstance(SceneInstanceHandle instance);
    sulfur_status visitDocumentPhysics(SceneInstanceHandle instance,
        ref sulfur_scene_document_physics_visitor visitor,
        out sulfur_scene_document_diagnostic diagnostic);
    bool usesAuthoredConvention(SceneInstanceHandle instance);
    void applyGameplayTransform(EntityReference entity);
    /// Applies the instance's `SceneMaterialComponent` colors again when it is next evaluated, after a
    /// caller replaced its occurrence materials.
    void restoreMaterials(SceneInstanceHandle instance);
    /// Names accepted by SceneEntityAssociation.playAnimation for this representation.
    string[] animationNames(EntityReference entity);
    string meshStatus(EntityReference entity);
    void prepareDetails(SceneInstanceHandle handle, sulfur_scene_camera_pose pose);
    sulfur_status evaluateDocument(sulfur_scene_instance* instance, double seconds);
}

interface SulfurSceneDocumentAccess
{
    /// Call on the Runtime owner thread with input already routed to the instance.
    sulfur_status setDocumentViewport(SceneInstanceHandle instance, double width, double height);
    sulfur_status forwardDocumentPointer(SceneInstanceHandle instance, sulfur_scene_viewport viewport,
        sulfur_vec2d position, sulfur_scene_document_pointer_phase phase, out bool captured);
    sulfur_status forwardDocumentKey(SceneInstanceHandle instance, ref sulfur_input_event event, out bool consumed);
    sulfur_status forwardDocumentInput(SceneInstanceHandle instance, sulfur_scene_viewport viewport,
        const(sulfur_input_event)* event, out bool consumed, out bool capture);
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
    auto entry = cast(CachedSceneDocument) scene.object();
    return entry is null ? null : entry.document;
}

private sulfur_scene_asset* sceneAsset(ref const ResourceHandle scene)
{
    sulfur_scene_document* document = sceneDocument(scene);
    return document is null ? null : sulfur_scene_document_get_scene(document);
}

/// Loads scenes into the context's resource cache, so every instance of one scene resource shares
/// one Sulfur scene asset. Every resource a scene refers to resolves through the context's resource
/// providers. Registered with the cache once and shared by every activation of the module.
private final class CachedSceneDocument
{
    sulfur_scene_document* document;
    ResourceProviderRegistry providers;
    string rootLocation;
    string[][string] targetNames;

    // Some Sulfur importers expose glTF morph channels without extras.targetNames.
    // Match by node name, since composition can renumber the meshes.
    void readTargetNames(const(ubyte)[] bytes)
    {
        import std.json : parseJSON, JSONType;
        import std.algorithm.searching : canFind;
        import std.bitmanip : littleEndianToNative;
        if (bytes.length >= 20 && bytes[0 .. 4] == cast(const(ubyte)[]) "glTF")
        {
            uint size = littleEndianToNative!uint(bytes[12 .. 16]);
            if (size > bytes.length - 20)
                return;
            bytes = bytes[20 .. 20 + size];
        }
        if (!bytes.canFind(cast(const(ubyte)[]) "targetNames"))
            return;
        try
        {
            auto doc = parseJSON(cast(const(char)[]) bytes);
            if (doc.type != JSONType.object || "nodes" !in doc || "meshes" !in doc)
                return;
            auto meshes = doc["meshes"].array;
            foreach (node; doc["nodes"].array)
            {
                if ("name" !in node || "mesh" !in node)
                    continue;
                auto index = node["mesh"].integer;
                if (index < 0 || index >= meshes.length || "extras" !in meshes[index])
                    continue;
                auto extras = meshes[index]["extras"];
                if (extras.type != JSONType.object || "targetNames" !in extras)
                    continue;
                string[] names;
                foreach (item; extras["targetNames"].array)
                    names ~= item.str;
                targetNames[node["name"].str] = names;
            }
        }
        catch (Exception)
        {
            // Optional metadata must not prevent Sulfur from loading the scene.
        }
    }
    bool[string] dependencies;

    string[] takeDependencies()
    {
        synchronized (this)
        {
            auto result = dependencies.keys;
            dependencies = null;
            return result;
        }
    }

    static extern(C) sulfur_status resolve(const(char)* source, const(char)* reference, size_t limit,
        void* user, sulfur_asset_resource* resource, sulfur_asset_location* location)
    {
        import core.thread : Thread, thread_attachThis, thread_detachThis;

        auto entry = cast(CachedSceneDocument) user;
        bool attached = Thread.getThis() is null;
        if (attached)
            thread_attachThis();
        scope (exit)
        {
            if (attached)
                thread_detachThis();
        }
        try
        {
            const(char)* base = source is null ? entry.rootLocation.toStringz : source;
            auto status = sulfur_asset_resolve(base, reference, limit, null, resource, location);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            if (location.effective !is null)
            {
                string provider;
                string identifier = entry.providers.identityOfNativeLocation(location.effective.fromStringz, provider);
                if (identifier.length != 0)
                {
                    synchronized (entry)
                        entry.dependencies[identifier] = true;
                }
            }
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            sulfur_asset_resource_release(resource);
            return SULFUR_STATUS_TRANSFER_FAILED;
        }
    }
}

/// Loads a scene's `bytes`, stored at `location`, into a new `entry` that `destroySceneDocument`
/// releases. Every resource the scene refers to resolves through `providers`.
private sulfur_status loadSceneDocument(ResourceProviderRegistry providers, const(ubyte)[] bytes,
    string location, out CachedSceneDocument entry, out sulfur_scene_document_diagnostic diagnostic)
{
    sulfur_scene_document_configuration config;
    sulfur_scene_document_configuration_default(&config);
    config.retain_scripts = true;
    entry = new CachedSceneDocument;
    entry.providers = providers;
    entry.rootLocation = location;
    config.resolver.relative = &CachedSceneDocument.resolve;
    config.resolver.user = cast(void*) entry;
    GC.addRoot(cast(void*) entry);
    sulfur_status status = sulfur_scene_document_load_memory(bytes.ptr, bytes.length, location.toStringz,
        &config, &diagnostic, &entry.document);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        destroySceneDocument(entry);
        entry = null;
    }
    return status;
}

private void destroySceneDocument(CachedSceneDocument entry)
{
    sulfur_scene_document_destroy(entry.document);
    GC.removeRoot(cast(void*) entry);
}

/// Names and parent indices copied from a loaded document for authoring tools.
struct SceneInventory
{
    string[] nodes;
    uint[] parents;
    string[] meshes;
    string[] clips;
    string[] warnings;
}

/// Loads the scene resource `identifier` as the Sulfur scene provider does and releases it again, so
/// tools can check a scene without an engine context. `reason` says why a scene does not load.
bool canLoadScene(ResourceProviderRegistry providers, string identifier, out string reason,
    SceneInventory* inventory = null)
{
    string providerIdentifier;
    ResourceId resource;
    string location = providers.nativeLocation(identifier);
    ResourceProvider provider = providers.resolve(identifier, providerIdentifier, resource);
    if (location is null || provider is null || !provider.exists(resource))
    {
        reason = SceneFailure.statusText(SceneStatus.resourceUnavailable);
        return false;
    }
    OwnedResource source = provider.retrieve(resource);
    scope (exit) provider.release(resource);

    CachedSceneDocument entry;
    sulfur_scene_document_diagnostic diagnostic;
    if (loadSceneDocument(providers, source.bytes, location, entry, diagnostic) == SULFUR_STATUS_SUCCESS)
    {
        scope (exit) destroySceneDocument(entry);
        if (inventory !is null)
        {
            *inventory = SceneInventory.init;
            sulfur_scene_document_information info;
            if (sulfur_scene_document_get_information(entry.document, &info) != SULFUR_STATUS_SUCCESS)
            {
                reason = "Cannot inspect the scene document.";
                return false;
            }
            foreach (index; 0 .. info.diagnostic_count)
            {
                sulfur_scene_document_diagnostic problem;
                if (sulfur_scene_document_get_diagnostic(entry.document, index, &problem) != SULFUR_STATUS_SUCCESS)
                {
                    reason = "Cannot inspect scene diagnostics.";
                    return false;
                }
                string message = SulfurSceneLoader.diagnosticText(problem);
                if (problem.kind == sulfur_scene_document_diagnostic_kind.SULFUR_SCENE_DOCUMENT_DIAGNOSTIC_RESOURCE)
                {
                    reason = message;
                    return false;
                }
                inventory.warnings ~= message;
            }
            auto asset = sulfur_scene_document_get_scene(entry.document);
            foreach (i; 0 .. asset.node_count)
            {
                inventory.nodes ~= asset.nodes[i].name.fromStringz.idup;
                inventory.parents ~= asset.nodes[i].parent;
            }
            foreach (i; 0 .. asset.mesh_count)
            {
                inventory.meshes ~= asset.meshes[i].name.fromStringz.idup;
            }
            foreach (i; 0 .. asset.clip_count)
            {
                inventory.clips ~= asset.clips[i].name.fromStringz.idup;
            }
        }
        return true;
    }
    if (diagnostic.source.ptr.fromStringz == location)
    {
        diagnostic.source[0] = '\0';
    }
    reason = SceneFailure.statusText(SceneStatus.invalidScene) ~ ": " ~
        SulfurSceneLoader.diagnosticText(diagnostic);
    return false;
}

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

        CachedSceneDocument entry;
        sulfur_scene_document_diagnostic diagnostic;
        status = loadSceneDocument(context.resources(), bytes, location, entry, diagnostic);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            failures[identifier] = Failure(SceneStatus.invalidScene, diagnosticText(diagnostic));
            return status;
        }
        bool committed;
        scope (exit)
        {
            if (!committed)
                destroySceneDocument(entry);
        }
        auto asset = sulfur_scene_document_get_scene(entry.document);
        if (asset !is null)
            foreach (mesh; asset.meshes[0 .. asset.mesh_count])
                if (mesh.morph_count)
                {
                    entry.readTargetNames(bytes);
                    break;
                }
        status = loadContext.dependOn(source);
        foreach (dependency; entry.takeDependencies())
        {
            if (status != SULFUR_STATUS_SUCCESS)
                break;
            ResourceHandle input;
            status = loadContext.acquireBytes(dependency, input);
            if (status == SULFUR_STATUS_SUCCESS)
                status = loadContext.dependOn(input);
        }
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        reportRecoveredProblems(entry.document, identifier);
        object = cast(void*) entry;
        residentBytes = bytes.length;
        committed = true;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status destroy(void* object)
    {
        destroySceneDocument(cast(CachedSceneDocument) object);
        return SULFUR_STATUS_SUCCESS;
    }

    /// Partial composition (failed Inlines, unsupported nodes) still yields a scene, so it is
    /// reported as a warning naming the first problem.
    private static void reportRecoveredProblems(sulfur_scene_document* document, string identifier)
    {
        sulfur_scene_document_information info;
        if (sulfur_scene_document_get_information(document, &info) != SULFUR_STATUS_SUCCESS)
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

package(bluelava.modules) int nativeAxis(sulfur_scene_axis axis)
{
    int axisIndex = (cast(int) axis + 1) / 2;
    return (cast(int) axis & 1) != 0 ? axisIndex : -axisIndex;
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
    SceneEntityAssociation, SceneAnimationOverride, PersistenceParticipant
{
    private struct LightColorOverride
    {
        bool applied;
        float red = 1, green = 1, blue = 1;
    }

    private struct PendingEntitySceneRestore
    {
        string domain;
        ulong entityId;
        bool hasAnimation;
        string animationName;
        bool animationLoop;
        double animationTime;
        double animationSpeed = 1;
        float animationWeight = 1.0f;
        bool animationPaused;
        LightColorOverride lightColor;
    }

    private static final class InstanceEnvironment
    {
        SceneEnvironmentComponent applied;
        sulfur_environment_source source;
        sulfur_image* image;
    }

    private static final class Instance
    {
        SceneInstanceHandle handle;
        Domain domain;
        string resource;
        ResourceHandle scene;
        sulfur_scene_instance* native;
        sulfur_scene_document_runtime* behavior;
        InstanceEnvironment environment;
        SceneEffectsComponent effects;
        uint fogDefinition = uint.max;
        float aspect = 1;
        SulfurSceneAudioAccess audio;
        sulfur_audio_renderer* audioRenderer;
        bool audioEnabled = true;
        ulong diagnosticRevision;
        sulfur_scene_document_load* pendingLoad;
        bool usesAuthoredConvention = true;
        sulfur_scene_axes authoredAxes;
        double authoredUnit;
        /// The domain simulation time, in seconds, the instance's particles were last advanced to.
        double particleSeconds = double.nan;
        /// The native revisions whose transforms were last reported to the entities it represents.
        ulong reportedRevision = ulong.max;
        ulong reportedStructureRevision = ulong.max;
        /// A definition that is never instantiated. Sulfur composes a batch of mounts beneath it, and
        /// keeps the batch for as long as a mount group still refers to any of its mounts.
        uint mountStaging = uint.max;
        MountGroup[] mountGroups;
        /// The mesh sections that hold an entity's `SceneMaterialComponent` color, and the hierarchy and
        /// associations they were found in.
        OccurrenceSection[] coloredSections;
        bool materialsStale;
        ulong materialStructure;
        ulong materialAssociations;
    }

    private static struct OccurrenceSection
    {
        uint occurrence;
        uint section;
    }

    /// A node of a host instance that holds the scenes mounted beneath one parent, so that a frame's
    /// mounts are attached, or removed, with one change of the host's hierarchy.
    private static final class MountGroup
    {
        uint definition = uint.max;
        /// The definitions of the mounts attached to it.
        uint[] mounts;
    }

    /// A mount waiting to be attached to its host with the others of its batch.
    private static struct PendingMount
    {
        SceneEntity record;
        Instance target;
        uint parent = uint.max;
        PlacementAttempt attempt;
        /// Whether its scene is part of the composed batch, and where: in `batch`, whose first definition
        /// became `batchBase`, beneath `definition`.
        bool composed;
        sulfur_scene_asset* batch;
        uint batchBase;
        uint definition;
    }

    /// A mount of an entity that is no longer placed, waiting to be removed from its host.
    private static struct RemovedMount
    {
        SceneInstanceHandle host;
        MountGroup group;
        uint definition;
    }

    /// The Sulfur emitter made for an entity's `SceneParticlesComponent`. It sits on an anchor node
    /// placed beneath the node that represents the entity, at the component's offset; the scene that
    /// gives the particles their mesh is placed hidden beneath the anchor. The host instance owns all
    /// of them and destroys them with itself.
    private static final class ParticleEmitter
    {
        SceneInstanceHandle host;
        uint parent = uint.max;
        uint anchorDefinition = uint.max, anchor = uint.max;
        uint meshDefinition = uint.max;
        sulfur_scene_particle_emitter* native;
        SceneParticlesComponent applied;
        SceneFailure failure;
    }

    /// A clip of a mounted scene, played on the host instance through Sulfur Animation: the host's
    /// document runtime plays only its own document's clips. The mappings take the mounted scene's
    /// occurrences and definitions to the host's.
    private static final class MountedAnimation
    {
        SceneInstanceHandle host;
        uint mountDefinition;
        sulfur_scene_asset* mountBatch;
        uint mountBatchBase;
        sulfur_scene_asset* child;
        sulfur_animation_clip* clip;
        uint[] occurrences;
        uint[] definitions;
        ulong structureRevision;
        sulfur_animation_playback playback;
        double seconds;

        /// Whether more simulation time changes the pose.
        bool advances() const
        {
            return !playback.paused && playback.speed != 0 && clip.end > clip.start && (playback.loop ||
                (playback.speed > 0 ? playback.time < clip.end : playback.time > clip.start));
        }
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

    /// The evaluated node a scene-driven transform was read from. Sulfur changes an instance's revision
    /// whenever evaluation changes the instance.
    private static struct ReportedTransform
    {
        SceneInstanceHandle instance;
        uint occurrence;
        ulong revision;
        ulong structureRevision;
    }

    /// The entity a scene is seen through and the placement its viewpoint was bound in.
    private static struct CameraPlacement
    {
        SceneInstanceHandle instance;
        EntityReference entity;
        uint mountDefinition = uint.max;
        string mountScene;
        string node;
    }

    /// The scene state of one entity, kept from its scene components while it holds any of them.
    private static final class SceneEntity
    {
        Domain domain;
        EntityReference entity;
        /// The live entity `entity` refers to, and its components, found again when `componentLayout`
        /// is no longer the domain's `ComponentManager.layoutRevision`. Read them through `isActive`
        /// and `componentOf`.
        Entity live;
        ulong componentLayout;
        SceneInstanceComponent* instanceComponent;
        SceneNodeComponent* nodeComponent;
        SceneMountComponent* mountComponent;
        SceneTransformComponent* transformComponent;
        SceneEnvironmentComponent* environmentComponent;
        SceneParticlesComponent* particlesComponent;
        SceneMaterialComponent* materialComponent;
        SceneEffectsComponent* effectsComponent;
        SceneLightComponent* lightComponent;
        SceneLightComponent appliedLight;
        bool effectsApplied, lightApplied;
        SceneInstanceHandle lightHost;
        ulong lightRevision;
        uint lightRoot;

        /// What the entity's associations were last brought up to date with; see `upToDate`.
        bool refreshed;
        EntityLifecycleState refreshedState;
        TransformAuthority refreshedAuthority;
        ulong refreshedLayout;
        ulong refreshedAssociations;
        ulong refreshedRelationships;
        size_t position;
        /// Whether `followedEntities` holds the entity: once, however many components it gained.
        bool followed;

        bool holdsInstance;
        string scene;
        SceneConvention convention;
        SceneInstanceHandle instance;
        SceneFailure instanceFailure;
        SceneFailure environmentFailure;

        /// The entity's `SceneMaterialComponent` as last applied, while it holds one.
        bool colored;
        SceneMaterialComponent material;
        SceneFailure materialFailure;

        /// The camera chosen for the entity's instance, as it was last bound, and what the choice was
        /// last brought up to date with.
        CameraPlacement camera;
        SceneFailure cameraFailure;
        ulong cameraAssociations = ulong.max;
        ulong cameraRelationships = ulong.max;

        bool holdsNode;
        bool holdsMount;
        string node;
        string mountScene;
        string mountParent;
        bool defaultStarted;
        MeshSettings details;
        string detailProblem;
        uint activeLevel = uint.max;
        SceneInstanceHandle host;
        Instance hostInstance;
        /// The entity waits for a host entity that holds an instance.
        bool awaitsHost;
        uint occurrence = uint.max;
        uint mountDefinition = uint.max;
        MountGroup mountGroup;
        /// The scene the mount was composed in with others of its batch, and the host definition its first
        /// definition became.
        sulfur_scene_asset* mountBatch;
        uint mountBatchBase;
        ulong structureRevision;
        SceneFailure placementFailure;
        PlacementAttempt attempt;

        bool holdsTransform;
        bool transformCurrent;
        SceneTransformComponent transform;
        SceneFailure transformFailure;
        /// What `transform` was last reported from, so an unchanged node's transform is not derived again.
        ReportedTransform reported;

        bool hidden;
        SceneInstanceHandle hiddenInstance;
        uint[] hiddenOccurrences;

        /// The clip the entity plays in its representation's scene, alongside other entities' clips.
        SceneInstanceHandle animationInstance;
        ulong animationRevision;
        uint animation = noDocumentAnimation;
        string animationName;
        bool animationLoop;
        /// The clip the entity plays in the scene mounted for it; null when it plays none.
        MountedAnimation mountedAnimation;
        LightColorOverride lightColor;

        bool holdsAny() const
        {
            return holdsInstance || holdsNode || holdsMount || holdsTransform;
        }

        bool placed() const
        {
            return host.isValid();
        }
    }

    private enum TransformAuthority
    {
        unknown,
        scene,
        gameplay,
        physics,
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
    private Instance[ulong] instancesByHandle;
    private Instance[] pendingLoads;
    private ulong nextHandle = 1;
    private PendingEntitySceneRestore[] pendingEntityRestores;
    private sulfur_runtime_hook evaluationHook;
    private bool evaluationHookAdded;
    private sulfur_runtime_hook readinessHook;
    private bool readinessHookAdded;
    private sulfur_event_timer deadlineTimer;
    private bool deadlineTimerActive;
    private sulfur_event_subscription domainSubscription;
    private bool domainSubscribed;
    private sulfur_event_context* events;
    private sulfur_event_subscription componentSubscription;
    private bool componentSubscribed;
    private SceneEntity[EntityKey] sceneEntities;
    /// `sceneEntities` as an array, which every frame visits.
    private SceneEntity[] sceneEntityList;
    /// This frame's entities whose associations were refreshed, that play a mounted clip, that hold a
    /// particle component, and that hold or held a material component.
    private SceneEntity[] refreshedEntities, animatedEntities, particleEntities, materialEntities, appearanceEntities;
    /// Entities that gained a scene component since their placements were last settled.
    private SceneEntity[] followedEntities;
    /// The entities a pass over the placements found without one, and the mounts it attaches together.
    private SceneEntity[] unplacedEntities;
    private PendingMount[] pendingMounts;
    private RemovedMount[] removedMounts;
    /// Changes whenever an instance is created or destroyed or an entity is placed or unplaced.
    private ulong associationRevision;
    private ParticleEmitter[EntityKey] particleEmitters;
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
            !registerComponentType!SceneMountComponent() || !registerComponentType!SceneTransformComponent() ||
            !registerComponentType!SceneParticlesComponent() || !registerComponentType!SceneEnvironmentComponent() ||
            !registerComponentType!SceneNavigationComponent() ||
            !registerComponentType!SceneEffectsComponent() || !registerComponentType!SceneLightComponent() ||
            !registerComponentType!SceneViewComponent() || !registerComponentType!SceneMaterialComponent())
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
        if (context.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, sceneEvaluationPriority, &checkDocumentReadiness,
            cast(void*) this, &readinessHook) != SULFUR_STATUS_SUCCESS)
            return false;
        readinessHookAdded = true;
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
        if (deadlineTimerActive)
        {
            cast(void) sulfur_event_loop_cancel_timer(context.eventLoop(), deadlineTimer);
            deadlineTimerActive = false;
        }
        if (readinessHookAdded)
        {
            cast(void) context.removeRuntimeHook(readinessHook);
            readinessHookAdded = false;
        }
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
        instancesByHandle = null;
        foreach (record; sceneEntityList)
            clearDetails(record);
        sceneEntities = null;
        sceneEntityList = refreshedEntities = animatedEntities = particleEntities = null;
        followedEntities = unplacedEntities = null;
        pendingMounts = null;
        removedMounts = null;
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
                created.scene.release();
                if (created.audioRenderer !is null)
                    created.audio.releaseSceneRenderer(created.audioRenderer);
            }
        }
        created.scene = scene;
        status = sulfur_scene_instance_get_axes(created.native, &created.authoredAxes, &created.authoredUnit);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));
        if (target != SceneConvention.init && applyConvention(created, target, failure) != SceneStatus.success)
            return failure.status;

        sulfur_scene_document_runtime_configuration config;
        sulfur_scene_document_runtime_configuration_default(&config);
        config.start_time = domain.elapsedSimulationNanoseconds() / 1e9;
        if (scriptWorker.length != 0 && context.contentTrust().policy().documentScriptsEnabled())
            config.script_worker_path = scriptWorker.toStringz;
        config.event_loop = context.eventLoop();
        sulfur_scene_document_script_permissions permissions =
            sulfur_scene_document_script_permissions(&allowDocumentScript, cast(void*) this);
        status = sulfur_scene_document_runtime_create_with_script_permissions(sceneDocument(scene),
            created.native, &config, &permissions, &created.behavior);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));
        sulfur_scene_document_runtime_state state;
        status = sulfur_scene_document_runtime_get_state(created.behavior, documentSamplePeriod, &state);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            if (state.has_scripts && scriptWorker.length == 0 &&
                context.contentTrust().policy().documentScriptsEnabled())
                stderr.writeln(sulfurSceneModuleIdentifier, ": scene '", sceneResource,
                    "' requires an Embed worker for its scripts.");
            status = updateDocumentAudio(created, state.has_audio);
        }
        if (status == SULFUR_STATUS_SUCCESS)
            status = context.requestRender();
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));

        created.handle = SceneInstanceHandle(nextHandle++);
        created.resource = sceneResource;
        recordFor(domain).instances ~= created;
        instancesByHandle[created.handle.value] = created;
        ++associationRevision;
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

    SceneStatus setInstanceConvention(SceneInstanceHandle handle, SceneConvention convention,
        out SceneFailure failure)
    {
        auto instance = find(handle);
        if (instance is null)
            return fail(failure, SceneStatus.instanceNotFound, null);
        failure.resource = instance.resource;
        if (!convention.isValid())
            return fail(failure, SceneStatus.invalidConvention, describeConvention(convention));
        auto target = convention == SceneConvention.init ? domainConvention(instance.domain.identifier()) : convention;
        auto result = applyConvention(instance, target, failure);
        if (result != SceneStatus.success)
            return result;
        foreach (entity; sceneEntityList)
        {
            uint occurrence;
            if (representation(entity, occurrence) is instance)
            {
                entity.transformCurrent = false;
                entity.reported = ReportedTransform.init;
            }
        }
        auto status = context.requestRender();
        return status == SULFUR_STATUS_SUCCESS ? SceneStatus.success :
            fail(failure, SceneStatus.failed, statusText(status));
    }

    private static SceneStatus applyConvention(Instance instance, SceneConvention target, ref SceneFailure failure)
    {
        auto authored = authoredConventionOf(sceneAsset(instance.scene));
        if (target.unitMeters > 0 && authored.unitMeters <= 0)
            return fail(failure, SceneStatus.unsupportedConvention,
                "the scene records no unit to convert to " ~ describeConvention(target));
        if (target.isSpecified() && !authored.isSpecified())
            return fail(failure, SceneStatus.unsupportedConvention,
                "the scene records no axes to convert to " ~ describeConvention(target));
        auto axes = instance.authoredAxes;
        if (target.isSpecified())
        {
            axes = sulfur_scene_axes(cast(sulfur_scene_axis) target.axes.right,
                cast(sulfur_scene_axis) target.axes.up, cast(sulfur_scene_axis) target.axes.front);
        }
        double units = target.unitMeters == 0 ? instance.authoredUnit : target.unitMeters;
        auto status = sulfur_scene_instance_set_axes(instance.native, axes, units);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.unsupportedConvention, statusText(status));
        instance.usesAuthoredConvention = (!target.isSpecified() || authored.axes == target.axes) &&
            (target.unitMeters == 0 || authored.unitMeters == target.unitMeters);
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
        settlePlacements();
        return mountScene(target, parent.value, sceneResource, failure);
    }

    SceneStatus setDocumentAudioEnabled(SceneInstanceHandle instance, bool enabled, out SceneFailure failure)
    {
        auto found = find(instance);
        if (found is null)
            return fail(failure, SceneStatus.instanceNotFound, null);
        failure.resource = found.resource;
        sulfur_scene_document_runtime_state state;
        auto status = sulfur_scene_document_runtime_get_state(found.behavior, documentSamplePeriod, &state);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            const bool previous = found.audioEnabled;
            found.audioEnabled = enabled;
            status = updateDocumentAudio(found, state.has_audio);
            if (status != SULFUR_STATUS_SUCCESS)
                found.audioEnabled = previous;
        }
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, SceneStatus.failed, statusText(status));
        return SceneStatus.success;
    }

    private sulfur_status updateDocumentAudio(Instance instance, bool required)
    {
        auto provider = required && instance.audioEnabled ?
            cast(SulfurSceneAudioAccess) context.modules().capabilityProvider("bluelava.audio") : null;
        if (instance.audio is provider)
            return SULFUR_STATUS_SUCCESS;
        if (instance.audio !is null)
        {
            auto status = sulfur_scene_document_runtime_set_audio(instance.behavior, null, 0);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            instance.audio.releaseSceneRenderer(instance.audioRenderer);
            instance.audio = null;
            instance.audioRenderer = null;
        }
        if (provider is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_audio_renderer* renderer;
        uint sampleRate;
        auto status = provider.acquireSceneRenderer(instance.domain.identifier(), renderer, sampleRate);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        status = sulfur_scene_document_runtime_set_audio(instance.behavior, renderer, sampleRate);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            instance.audio = provider;
            instance.audioRenderer = renderer;
        }
        else
            provider.releaseSceneRenderer(renderer);
        return status;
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
                    instancesByHandle.remove(instance.value);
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

    void restoreMaterials(SceneInstanceHandle instance)
    {
        if (auto found = find(instance))
            found.materialsStale = true;
    }

    bool usesAuthoredConvention(SceneInstanceHandle instance)
    {
        auto found = find(instance);
        return found !is null && found.usesAuthoredConvention;
    }

    sulfur_scene_instance* nativeInstance(SceneInstanceHandle instance)
    {
        settlePlacements();
        Instance found = find(instance);
        return found is null ? null : found.native;
    }

    sulfur_status visitDocumentPhysics(SceneInstanceHandle instance,
        ref sulfur_scene_document_physics_visitor visitor,
        out sulfur_scene_document_diagnostic diagnostic)
    {
        auto found = find(instance);
        return found is null ? SULFUR_STATUS_INVALID_ARGUMENT :
            sulfur_scene_document_visit_physics(sceneDocument(found.scene), &visitor, &diagnostic);
    }

    sulfur_status evaluateDocument(sulfur_scene_instance* native, double seconds)
    {
        foreach (record; domains)
            foreach (instance; record.instances)
                if (instance.native == native)
                    return sulfur_scene_document_runtime_evaluate_instance(instance.behavior, native, seconds);
        return SULFUR_STATUS_INVALID_ARGUMENT;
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

    sulfur_status forwardDocumentInput(SceneInstanceHandle instance, sulfur_scene_viewport viewport,
        const(sulfur_input_event)* event, out bool consumed, out bool capture)
    {
        Instance found = find(instance);
        if (found is null || event is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (viewport.width > 0 && viewport.height > 0)
        {
            auto status = setDocumentViewport(instance, viewport.width, viewport.height);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        sulfur_input_event routed = *event;
        auto status = sulfur_scene_document_runtime_input(found.behavior,
            found.domain.elapsedSimulationNanoseconds() / 1e9, viewport, &routed, &consumed, &capture);
        return status == SULFUR_STATUS_SUCCESS ? context.requestRender() : status;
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
        settlePlacements();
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
        foreach (record; sceneEntityList)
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
        foreach (failure; [record.instanceFailure, record.environmentFailure, record.placementFailure,
            record.transformFailure, record.materialFailure, record.cameraFailure])
            if (failure.status != SceneStatus.success)
                return failure;
        ParticleEmitter* particles = keyOf(entity) in particleEmitters;
        return particles is null ? SceneFailure.init : (*particles).failure;
    }

    private struct Channel
    {
        uint occurrence, index;
        float weight;
    }

    private static class MeshSettings
    {
        SceneMountComponent source;
        ulong revision;
        uint[] meshes;
        string[] names;
        string status;
        Channel[] channels;
        sulfur_scene_instance* selector;
    }

    private static void clearDetails(SceneEntity record)
    {
        if (record.details !is null)
            sulfur_scene_instance_destroy(record.details.selector);
        record.details = null;
        record.detailProblem = null;
        record.activeLevel = uint.max;
    }

    string meshStatus(EntityReference entity)
    {
        auto record = sceneEntity(entity);
        if (record is null)
            return null;
        if (record.placementFailure.status != SceneStatus.success)
            return record.placementFailure.describe();
        if (record.detailProblem.length)
            return record.detailProblem;
        if (record.details !is null)
            return record.details.status;
        return null;
    }

    // An isolated Sulfur LOD group keeps the imported hierarchy intact. Reparenting
    // the actual mesh nodes would change their joint transforms and clip mappings.
    private static bool makeSelector(sulfur_scene_asset* asset, double[] distances, MeshSettings settings)
    {
        sulfur_scene* scene;
        if (sulfur_scene_create(asset.coordinates, &scene) != SULFUR_STATUS_SUCCESS)
            return false;
        scope (exit) sulfur_scene_destroy(scene);
        auto group = sulfur_scene_node_default();
        group.lod = true;
        group.lod_ranges = distances.ptr;
        group.lod_range_count = cast(uint) distances.length;
        uint root;
        if (sulfur_scene_add_node(scene, &group, &root) != SULFUR_STATUS_SUCCESS)
            return false;
        foreach (i; 0 .. distances.length + 1)
        {
            auto child = sulfur_scene_node_default();
            child.parent = root;
            uint index;
            if (sulfur_scene_add_node(scene, &child, &index) != SULFUR_STATUS_SUCCESS)
                return false;
        }
        return sulfur_scene_instance_create(sulfur_scene_get_asset(scene), &settings.selector) == SULFUR_STATUS_SUCCESS;
    }

    private string bindDetails(SceneEntity record, sulfur_scene_instance* host, MeshSettings settings)
    {
        import std.string : split, strip;
        import std.conv : ConvException;
        auto source = settings.source;
        auto mapping = new MountedAnimation;
        mapping.mountDefinition = record.mountDefinition;
        mapping.mountBatch = record.mountBatch;
        mapping.mountBatchBase = record.mountBatchBase;
        if (!mapMountedScene(host, mapping))
            return "Cannot resolve mounted mesh asset";
        auto asset = mapping.child;
        uint[string] nodes;
        foreach (uint i; 0 .. asset.node_count)
        {
            if (mapping.occurrences[i] == uint.max || asset.nodes[i].name is null)
                continue;
            string name = asset.nodes[i].name.fromStringz.idup;
            nodes[name] = name in nodes ? uint.max : i;
        }
        uint skin = nodes.get(source.skinNode, uint.max);
        if (source.skinNode.length)
        {
            if (skin == uint.max || asset.nodes[skin].mesh >= asset.mesh_count ||
                asset.meshes[asset.nodes[skin].mesh].skin is null)
                return "Missing or ambiguous skinned mesh node: " ~ source.skinNode;
        }
        if (source.skeletonRoot.length)
        {
            uint root = nodes.get(source.skeletonRoot, uint.max);
            if (root == uint.max || skin == uint.max)
                return "Skeleton needs a skin and a unique root: " ~ source.skeletonRoot;
            auto binding = asset.meshes[asset.nodes[skin].mesh].skin;
            foreach (joint; binding.joints[0 .. binding.joint_count])
            {
                uint node = joint.node;
                if (binding.joints_are_definitions)
                    node = sulfur_scene_next_occurrence(asset, node, uint.max);
                while (node < asset.node_count && node != root)
                    node = asset.nodes[node].parent;
                if (node != root)
                    return "Skin joint outside skeleton: " ~ source.skeletonRoot;
            }
        }
        try
        {
            if (source.lodMeshes.length || source.lodThresholds.length)
            {
                foreach (part; source.lodMeshes.split(","))
                {
                    string name = part.strip;
                    uint node = nodes.get(name, uint.max);
                    if (!name.length || node == uint.max || asset.nodes[node].mesh >= asset.mesh_count)
                        return "Missing or ambiguous LOD mesh: " ~ name;
                    foreach (previous; settings.meshes)
                    {
                        auto current = mapping.occurrences[node];
                        for (uint ancestor = current; ancestor != uint.max;
                            ancestor = sulfur_scene_instance_parent(host, ancestor))
                            if (ancestor == previous)
                                return "LOD meshes must be distinct and independent: " ~ name;
                        for (uint ancestor = previous; ancestor != uint.max;
                            ancestor = sulfur_scene_instance_parent(host, ancestor))
                            if (ancestor == current)
                                return "LOD meshes must be distinct and independent: " ~ name;
                    }
                    settings.names ~= name;
                    settings.meshes ~= mapping.occurrences[node];
                }
                double[] distances;
                foreach (part; source.lodThresholds.split(","))
                {
                    double distance = part.strip.to!double;
                    if (!isFinite(distance) || distance <= (distances.length ? distances[$-1] : 0))
                        return "LOD distances must be finite, positive and increasing";
                    distances ~= distance;
                }
                if (!distances.length || distances.length + 1 != settings.meshes.length)
                    return "Supply one distance between each pair of LOD meshes";
                if (!makeSelector(asset, distances, settings))
                    return "Sulfur rejected the LOD group";
            }
            if (!source.morphWeights.length)
                return null;
            ResourceHandle resource;
            SceneFailure failure;
            if (!acquireScene(source.scene, resource, failure))
                return failure.describe();
            scope (exit) resource.release();
            auto document = cast(CachedSceneDocument) resource.object();
            bool[string] seen;
            foreach (entry; source.morphWeights.split(","))
            {
                auto pair = entry.split("=");
                if (pair.length != 2 || !pair[0].strip.length)
                    return "Use morph name=weight";
                string name = pair[0].strip;
                if (name in seen)
                    return "Repeated morph: " ~ name;
                seen[name] = true;
                float weight = pair[1].strip.to!float;
                if (!isFinite(weight))
                    return "Invalid weight for " ~ name;
                auto before = settings.channels.length;
                foreach (i, occurrence; mapping.occurrences)
                {
                    if (occurrence == uint.max)
                        continue;
                    bool selected = !source.skinNode.length && !settings.meshes.length || i == skin;
                    foreach (level; settings.meshes)
                        selected |= occurrence == level;
                    if (!selected)
                        continue;
                    auto mesh = sulfur_scene_node_mesh(host, occurrence);
                    if (mesh is null)
                        continue;
                    string[] aliases;
                    if (asset.nodes[i].name !is null)
                        aliases = document.targetNames.get(asset.nodes[i].name.fromStringz.idup, null);
                    foreach (uint channel; 0 .. mesh.morph_count)
                    {
                        auto label = mesh.morphs[channel].name.fromStringz;
                        if (!label.length && aliases.length == mesh.morph_count)
                            label = aliases[channel];
                        if (label == name)
                        {
                            if (weight < mesh.morphs[channel].min_weight || weight > mesh.morphs[channel].max_weight)
                                return "Weight outside morph range: " ~ name;
                            settings.channels ~= Channel(occurrence, channel, weight);
                        }
                    }
                }
                if (before == settings.channels.length)
                    return "Missing morph: " ~ name;
            }
        }
        catch (ConvException)
            return "Invalid numeric morph weight or LOD distance";
        return null;
    }

    private void applyMeshSettings()
    {
        foreach (record; sceneEntityList)
        {
            if (!record.placed() || record.mountDefinition == uint.max)
                continue;
            auto mount = componentOf!"mountComponent"(record);
            if (mount is null)
                continue;
            auto settings = record.details;
            if (settings is null && !mount.skinNode.length && !mount.skeletonRoot.length &&
                !mount.morphWeights.length && !mount.lodMeshes.length && !mount.lodThresholds.length)
                continue;
            auto host = record.hostInstance.native;
            auto revision = sulfur_scene_instance_structure_revision(host);
            if (settings is null || settings.revision != revision || settings.source != *mount)
            {
                if (settings !is null && settings.revision == revision && !record.detailProblem.length)
                {
                    foreach (node; settings.meshes)
                        sulfur_scene_instance_set_hidden(host, node, false);
                    foreach (channel; settings.channels)
                    {
                        auto mesh = sulfur_scene_node_mesh(host, channel.occurrence);
                        if (mesh !is null && channel.index < mesh.morph_count)
                            sulfur_scene_instance_set_morph(host, channel.occurrence, channel.index,
                                mesh.morphs[channel.index].default_weight);
                    }
                }
                clearDetails(record);
                settings = record.details = new MeshSettings;
                settings.source = *mount;
                settings.revision = revision;
                record.detailProblem = bindDetails(record, host, settings);
            }
            if (!record.detailProblem.length)
                foreach (channel; settings.channels)
                    if (sulfur_scene_instance_set_morph(host, channel.occurrence, channel.index, channel.weight)
                        != SULFUR_STATUS_SUCCESS)
                        record.detailProblem = "Sulfur rejected morph weight";
        }
    }

    void prepareDetails(SceneInstanceHandle handle, sulfur_scene_camera_pose pose)
    {
        sulfur_scene_instance* changed;
        foreach (record; sceneEntityList)
        {
            auto settings = record.details;
            if (record.host != handle || settings is null || settings.selector is null || record.detailProblem.length)
                continue;
            auto host = record.hostInstance.native;
            sulfur_mat4d world, geometry;
            sulfur_vec3d origin;
            if (settings.revision != sulfur_scene_instance_structure_revision(host) ||
                sulfur_scene_instance_get_world_f64(host, record.occurrence, &world, &geometry) != SULFUR_STATUS_SUCCESS ||
                sulfur_transform_point_f64(world, sulfur_vec3d(0, 0, 0), &origin) != SULFUR_STATUS_SUCCESS)
                continue;
            auto relative = pose;
            relative.origin.x -= origin.x;
            relative.origin.y -= origin.y;
            relative.origin.z -= origin.z;
            uint level;
            if (sulfur_scene_instance_evaluate_camera(settings.selector, &relative) != SULFUR_STATUS_SUCCESS ||
                sulfur_scene_instance_lod_level(settings.selector, 0, &level) != SULFUR_STATUS_SUCCESS)
                continue;
            if (record.activeLevel == level)
                continue;
            changed = host;
            record.activeLevel = level;
            settings.status = "LOD " ~ level.to!string ~ " · " ~ settings.names[level];
            foreach (index, node; settings.meshes)
                sulfur_scene_instance_set_hidden(host, node, index != level);
        }
        if (changed !is null)
            sulfur_scene_instance_update(changed);
    }

    string[] animationNames(EntityReference entity)
    {
        SceneEntity record = sceneEntity(entity);
        sulfur_scene_asset* asset;
        if (record !is null && record.placed() && record.mountDefinition != uint.max)
        {
            auto host = find(record.host);
            sulfur_scene_subscene_mapping mapping;
            if (host is null || !mountedAsset(host.native, record.mountDefinition, record.mountBatch,
                    record.mountBatchBase, asset, mapping))
                return null;
        }
        else
        {
            Instance target;
            SceneFailure failure;
            if (!animatedScene(entity, target, failure))
                return null;
            asset = sulfur_scene_instance_get_asset(target.native);
        }
        string[] names;
        foreach (uint index; 0 .. asset.clip_count)
            if (asset.clips[index].name !is null && asset.clips[index].name[0] != 0)
                names ~= asset.clips[index].name.fromStringz.idup;
        return names;
    }

    SceneStatus playAnimation(EntityReference entity, string animation, bool loop, out SceneFailure failure,
        double speed = 1)
    {
        if (!isFinite(speed))
            return fail(failure, SceneStatus.failed, "animation speed must be finite");
        SceneEntity mounted = sceneEntity(entity);
        if (mounted !is null && mounted.placed() && mounted.mountDefinition != uint.max)
            return playMountedAnimation(mounted, animation, loop, speed, failure);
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
                sulfur_animation_playback playback = sulfur_animation_playback(0, speed, loop, false);
                sulfur_status status = sulfur_scene_document_runtime_set_animation(target.behavior, index,
                    &playback, 1.0f);
                if (status != SULFUR_STATUS_SUCCESS)
                    return fail(failure, SceneStatus.failed, statusText(status));
                record.animationInstance = target.handle;
                record.animation = index;
                ++record.animationRevision;
                return SceneStatus.success;
            }
        }
        return fail(failure, SceneStatus.animationNotFound, "no animation named '" ~ animation ~ "'");
    }

    SceneStatus setAnimationSpeed(EntityReference entity, double speed, out SceneFailure failure)
    {
        if (!isFinite(speed))
            return fail(failure, SceneStatus.failed, "animation speed must be finite");
        auto record = sceneEntity(entity);
        if (record !is null && record.mountedAnimation !is null)
        {
            record.mountedAnimation.playback.speed = speed;
            return SceneStatus.success;
        }
        sulfur_animation_playback playback;
        float weight;
        auto target = documentAnimation(record, playback, weight, failure);
        if (target is null)
            return failure.status;
        if (playback.speed == speed)
            return SceneStatus.success;
        playback.speed = speed;
        auto status = sulfur_scene_document_runtime_set_animation(target.behavior, record.animation, &playback, weight);
        return status == SULFUR_STATUS_SUCCESS ? SceneStatus.success : fail(failure, SceneStatus.failed, statusText(status));
    }

    SceneStatus animationSpeed(EntityReference entity, out double speed, out SceneFailure failure)
    {
        auto record = sceneEntity(entity);
        if (record !is null && record.mountedAnimation !is null)
        {
            speed = record.mountedAnimation.playback.speed;
            return SceneStatus.success;
        }
        sulfur_animation_playback playback;
        float weight;
        if (documentAnimation(record, playback, weight, failure) is null)
            return failure.status;
        speed = playback.speed;
        return SceneStatus.success;
    }

    private Instance documentAnimation(SceneEntity record, out sulfur_animation_playback playback,
        out float weight, ref SceneFailure failure)
    {
        if (record !is null && record.animation != noDocumentAnimation)
        {
            auto target = find(record.animationInstance);
            if (target !is null && target.behavior !is null)
            {
                auto status = sulfur_scene_document_runtime_get_animation(target.behavior, record.animation,
                    &playback, &weight);
                if (status == SULFUR_STATUS_SUCCESS && weight > 0)
                    return target;
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    fail(failure, SceneStatus.failed, statusText(status));
                    return null;
                }
            }
        }
        fail(failure, SceneStatus.animationNotFound, "the entity has no active animation");
        return null;
    }

    SceneStatus playTemporaryAnimation(EntityReference entity, string animation, bool loop,
        out bool delegate() restore, out SceneFailure failure)
    {
        auto record = sceneEntity(entity);
        if (record is null)
            return fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
        auto previousMounted = record.mountedAnimation;
        auto previousScene = record.animationInstance;
        uint previousIndex = record.animation;
        sulfur_animation_playback previousPlayback;
        float previousWeight;
        auto formerInstance = find(previousScene);
        if (previousIndex != noDocumentAnimation && formerInstance !is null)
        {
            auto result = sulfur_scene_document_runtime_get_animation(formerInstance.behavior, previousIndex,
                &previousPlayback, &previousWeight);
            if (result != SULFUR_STATUS_SUCCESS)
                return fail(failure, SceneStatus.failed, statusText(result));
        }

        auto status = playAnimation(entity, animation, loop, failure);
        ulong revision = record.animationRevision;
        bool restorePlayback()
        {
            auto active = sceneEntity(entity);
            if (active !is record || active.animationRevision != revision)
                return true;
            if (previousMounted !is null)
            {
                auto host = find(previousMounted.host);
                if (host is null || active.host != previousMounted.host ||
                    active.mountDefinition != previousMounted.mountDefinition)
                    return true;
                previousMounted.seconds = active.domain.elapsedSimulationNanoseconds() / 1e9;
                active.mountedAnimation = previousMounted;
                ++active.animationRevision;
                return true;
            }
            SceneFailure ignored;
            if (stopAnimation(entity, ignored) != SceneStatus.success)
                return false;
            auto instance = find(previousScene);
            if (instance is null || previousIndex == noDocumentAnimation || previousWeight == 0)
                return true;
            auto result = sulfur_scene_document_runtime_set_animation(instance.behavior, previousIndex,
                &previousPlayback, previousWeight);
            if (result != SULFUR_STATUS_SUCCESS)
                return false;
            active.animationInstance = previousScene;
            active.animation = previousIndex;
            ++active.animationRevision;
            return true;
        }
        if (status == SceneStatus.success)
            restore = &restorePlayback;
        else if (record.animation == noDocumentAnimation && previousIndex != noDocumentAnimation && !restorePlayback())
            return fail(failure, SceneStatus.failed, "could not restore the animation after the override failed");
        return status;
    }

    SceneStatus stopAnimation(EntityReference entity, out SceneFailure failure)
    {
        SceneEntity mounted = sceneEntity(entity);
        if (mounted !is null && mounted.placed() && mounted.mountDefinition != uint.max)
        {
            if (find(mounted.host) is null)
                return fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
            mounted.mountedAnimation = null;
            ++mounted.animationRevision;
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
    private SceneStatus playMountedAnimation(SceneEntity record, string animation, bool loop, double speed,
        ref SceneFailure failure)
    {
        Instance host = find(record.host);
        if (host is null)
            return fail(failure, SceneStatus.instanceNotFound, "the entity has no scene representation");
        auto playing = new MountedAnimation;
        playing.host = host.handle;
        playing.mountDefinition = record.mountDefinition;
        playing.mountBatch = record.mountBatch;
        playing.mountBatchBase = record.mountBatchBase;
        if (!mapMountedScene(host.native, playing))
            return fail(failure, SceneStatus.failed, "the mounted scene's occurrences cannot be found in the host");
        foreach (uint index; 0 .. playing.child.clip_count)
        {
            sulfur_animation_clip* clip = &playing.child.clips[index];
            if (clip.name is null || clip.name.fromStringz != animation)
                continue;
            playing.clip = clip;
            playing.playback = sulfur_animation_playback(clip.start, speed, loop, false);
            playing.seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            record.mountedAnimation = playing;
            ++record.animationRevision;
            return SceneStatus.success;
        }
        return fail(failure, SceneStatus.animationNotFound, playing.child.clip_count == 0
            ? "the scene has no animations" : "no animation named '" ~ animation ~ "'");
    }

    private static bool mountedAsset(sulfur_scene_instance* host, uint definition, sulfur_scene_asset* batch,
        uint base, out sulfur_scene_asset* child, out sulfur_scene_subscene_mapping mapping)
    {
        // Swapped scenes belong to the host, original scenes to the batch.
        auto asset = sulfur_scene_instance_get_asset(host);
        if (sulfur_scene_get_subscene(asset, definition, &child, &mapping) != SULFUR_STATUS_SUCCESS)
            return false;
        if (child is null)
        {
            if (sulfur_scene_get_subscene(batch, definition - base, &child, &mapping) != SULFUR_STATUS_SUCCESS ||
                child is null)
                return false;
            mapping.definition += base;
        }
        return true;
    }

    /// Maps the occurrences and definitions of the scene mounted beneath `playing.mountDefinition` to
    /// the host instance's. Sulfur composes a mounted scene's definitions in order from the mapping's
    /// base definition, and each of their occurrences in the order the mounted scene lists them.
    private static bool mapMountedScene(sulfur_scene_instance* host, MountedAnimation playing)
    {
        sulfur_scene_asset* hostAsset = sulfur_scene_instance_get_asset(host);
        sulfur_scene_subscene_mapping mapping;
        sulfur_scene_asset* child;
        if (!mountedAsset(host, playing.mountDefinition, playing.mountBatch, playing.mountBatchBase, child, mapping))
            return false;
        bool shared_ = child.native_scene !is null;
        playing.child = child;
        playing.definitions = new uint[](shared_ ? sulfur_scene_definition_slots(child) : child.node_count);
        foreach (size_t index, ref definition; playing.definitions)
            definition = mapping.definition + cast(uint) index;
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
        foreach (record; animatedEntities)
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
        ++record.animationRevision;
        record.animationInstance = SceneInstanceHandle.init;
        record.animation = noDocumentAnimation;
        return status;
    }

    /// The entity's emitter, or a failure when it has none.
    private ParticleEmitter particleEmitter(EntityReference entity, ref SceneFailure failure)
    {
        ParticleEmitter* emitter = keyOf(entity) in particleEmitters;
        if (emitter is null || (*emitter).native is null || sceneEntity(entity) is null)
        {
            fail(failure, SceneStatus.instanceNotFound, "the entity has no particle emitter");
            return null;
        }
        return *emitter;
    }

    SceneStatus emitParticles(EntityReference entity, uint count, out uint emitted, out SceneFailure failure)
    {
        ParticleEmitter emitter = particleEmitter(entity, failure);
        if (emitter is null)
            return failure.status;
        sulfur_status status = sulfur_scene_particle_emitter_emit(emitter.native, count, &emitted);
        return status == SULFUR_STATUS_SUCCESS ? SceneStatus.success :
            fail(failure, SceneStatus.failed, statusText(status));
    }

    /// Restarts emission with its burst and warmup and sets the component's `emitting`, as starting a
    /// stopped emitter does. A restart requested in the frame the entity is deactivated still emits its
    /// burst where the entity was.
    SceneStatus restartParticles(EntityReference entity, out SceneFailure failure)
    {
        ParticleEmitter emitter = particleEmitter(entity, failure);
        if (emitter is null)
            return failure.status;
        sulfur_scene_particle_emitter_restart(emitter.native);
        SceneEntity* record = keyOf(entity) in sceneEntities;
        SceneParticlesComponent* component = (*record).domain.components().get!SceneParticlesComponent(entity);
        if (component !is null)
            component.emitting = true;
        emitter.applied.emitting = true;
        if (emitter.applied.paused)
            sulfur_scene_particle_emitter_pause(emitter.native);
        return SceneStatus.success;
    }

    SceneStatus clearParticles(EntityReference entity, out SceneFailure failure)
    {
        ParticleEmitter emitter = particleEmitter(entity, failure);
        if (emitter is null)
            return failure.status;
        sulfur_scene_particle_emitter_clear(emitter.native);
        return SceneStatus.success;
    }

    SceneStatus destroyParticles(EntityReference entity, out SceneFailure failure)
    {
        if (particleEmitter(entity, failure) is null)
            return failure.status;
        SceneEntity* record = keyOf(entity) in sceneEntities;
        releaseParticles(keyOf(entity), false);
        cast(void) (*record).domain.components().remove!SceneParticlesComponent(entity);
        return SceneStatus.success;
    }

    SceneStatus particleCount(EntityReference entity, out uint count, out SceneFailure failure)
    {
        ParticleEmitter emitter = particleEmitter(entity, failure);
        if (emitter is null)
            return failure.status;
        count = sulfur_scene_particle_emitter_count(emitter.native);
        return SceneStatus.success;
    }

    /// Creates, reconfigures, starts, stops, pauses and resumes the entities' emitters from their
    /// particle components, then advances every instance's particles to its domain's simulation time.
    /// Paused domains keep their particles still. An emitter whose component is removed, whose entity
    /// is inactive or whose node is replaced is retired: Sulfur stops it where it is and releases it
    /// once its existing particles expire.
    private sulfur_status advanceParticles()
    {
        if (particleEmitters.length != 0)
        {
            foreach (key; particleEmitters.keys)
            {
                SceneEntity* record = key in sceneEntities;
                if (record is null || !isActive(*record) || componentOf!"particlesComponent"(*record) is null)
                    releaseParticles(key, true);
            }
        }
        foreach (record; particleEntities)
        {
            const EntityKey key = keyOf(record.entity);
            SceneParticlesComponent* component = componentOf!"particlesComponent"(record);
            if (component is null || !isActive(record) || sceneEntity(record.entity) !is record)
                continue;
            uint occurrence;
            Instance target = representation(record, occurrence);
            ParticleEmitter* existing = key in particleEmitters;
            if (existing !is null && (target is null || !particlesAnchored(*existing, target, occurrence) ||
                (*existing).applied.meshScene != component.meshScene || (*existing).applied.mesh != component.mesh ||
                (*existing).applied.offsetX != component.offsetX || (*existing).applied.offsetY != component.offsetY ||
                (*existing).applied.offsetZ != component.offsetZ ||
                ((*existing).native is null && (*existing).applied != *component)))
            {
                releaseParticles(key, true);
                existing = null;
            }
            if (target is null)
                continue;
            if (existing is null)
            {
                SceneFailure failure;
                ParticleEmitter created = createParticles(*component, target, occurrence, failure);
                if (created.native is null)
                {
                    if (failure.resource.length == 0)
                        failure.resource = target.resource;
                    reportEntityFailure(record.entity, failure);
                }
                created.failure = failure;
                particleEmitters[key] = created;
                continue;
            }
            ParticleEmitter emitter = *existing;
            if (emitter.native is null || emitter.applied == *component)
                continue;
            SceneParticlesComponent configuration = emitter.applied;
            configuration.emitting = component.emitting;
            configuration.paused = component.paused;
            if (configuration != *component)
            {
                SceneFailure failure;
                ParticleCurves curves;
                sulfur_scene_particle_emitter_description description;
                sulfur_status status = SULFUR_STATUS_INVALID_ARGUMENT;
                if (particleDescription(*component, curves, description, failure))
                {
                    description.presentation.mesh = sulfur_scene_particle_emitter_presentation(emitter.native).mesh;
                    if (component.maxParticles < sulfur_scene_particle_emitter_count(emitter.native))
                        sulfur_scene_particle_emitter_stop(emitter.native, true);
                    status = sulfur_scene_particle_emitter_configure(emitter.native, &description);
                    if (status != SULFUR_STATUS_SUCCESS)
                        fail(failure, SceneStatus.failed, "the particle emitter cannot be configured: " ~
                            statusText(status));
                }
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    failure.resource = target.resource;
                    reportEntityFailure(record.entity, failure);
                }
                emitter.failure = failure;
            }
            if (component.emitting)
                sulfur_scene_particle_emitter_start(emitter.native);
            else if (emitter.applied.emitting)
                sulfur_scene_particle_emitter_stop(emitter.native, false);
            if (component.paused)
                sulfur_scene_particle_emitter_pause(emitter.native);
            else
                sulfur_scene_particle_emitter_resume(emitter.native);
            emitter.applied = *component;
        }
        foreach (domainRecord; domains)
        {
            double seconds = domainRecord.domain.elapsedSimulationNanoseconds() / 1e9;
            foreach (instance; domainRecord.instances)
            {
                double elapsed = instance.particleSeconds.isFinite && seconds > instance.particleSeconds
                    ? seconds - instance.particleSeconds : 0;
                instance.particleSeconds = seconds;
                if (sulfur_scene_instance_next_particle_emitter(instance.native, null) is null)
                    continue;
                sulfur_status status = sulfur_scene_instance_advance_particles(instance.native, elapsed);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Whether the emitter's anchor is still placed beneath `parent` of `target`: removing or
    /// replacing the entity's node removes the anchor with it.
    private static bool particlesAnchored(ParticleEmitter emitter, Instance target, uint parent)
    {
        if (emitter.host != target.handle || emitter.parent != parent)
            return false;
        if (emitter.native is null)
            return true;
        sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(target.native);
        uint definition;
        return sulfur_scene_occurrence_exists(asset, emitter.anchor) &&
            sulfur_scene_get_occurrence_definition(asset, emitter.anchor, &definition) == SULFUR_STATUS_SUCCESS &&
            definition == emitter.anchorDefinition && asset.nodes[emitter.anchor].parent == parent;
    }

    /// Places the anchor and the hidden mesh scene for `component` beneath `parent` of `target` and
    /// creates the emitter on the anchor. On failure the result holds no emitter and nothing stays
    /// placed.
    private ParticleEmitter createParticles(const SceneParticlesComponent component, Instance target, uint parent,
        ref SceneFailure failure)
    {
        ParticleEmitter created = new ParticleEmitter;
        created.host = target.handle;
        created.parent = parent;
        created.applied = component;
        ParticleCurves curves;
        sulfur_scene_particle_emitter_description description;
        if (!particleDescription(component, curves, description, failure))
            return created;
        sulfur_scene_node anchorNode = sulfur_scene_node_default();
        anchorNode.rest.translation = sulfur_vec3f(cast(float) component.offsetX, cast(float) component.offsetY,
            cast(float) component.offsetZ);
        anchorNode.local = sulfur_transform_translation_f32(anchorNode.rest.translation);
        sulfur_status status = sulfur_scene_instance_add_definition(target.native, &anchorNode,
            &created.anchorDefinition);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_scene_instance_instantiate(target.native, created.anchorDefinition, parent, &created.anchor);
        if (status == SULFUR_STATUS_SUCCESS && component.meshScene.length != 0)
        {
            sulfur_scene_node meshNode = sulfur_scene_node_default();
            meshNode.visible = false;
            uint meshOccurrence;
            status = sulfur_scene_instance_add_definition(target.native, &meshNode, &created.meshDefinition);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_scene_instance_instantiate(target.native, created.meshDefinition, created.anchor,
                    &meshOccurrence);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_scene_instance_set_hidden(target.native, meshOccurrence, true);
            if (status != SULFUR_STATUS_SUCCESS)
                fail(failure, SceneStatus.failed, statusText(status));
            else if (mountScene(target, created.meshDefinition, component.meshScene, failure) != SceneStatus.success)
                status = SULFUR_STATUS_INVALID_ARGUMENT;
            else
            {
                sulfur_scene_asset* mounted;
                sulfur_scene_subscene_mapping mapping;
                status = sulfur_scene_get_subscene(sulfur_scene_instance_get_asset(target.native),
                    created.meshDefinition, &mounted, &mapping);
                if (status != SULFUR_STATUS_SUCCESS || mounted is null || component.mesh >= mounted.mesh_count)
                {
                    status = SULFUR_STATUS_INVALID_ARGUMENT;
                    failure.resource = component.meshScene;
                    fail(failure, SceneStatus.invalidScene, "the scene has no mesh " ~ to!string(component.mesh));
                }
                else
                    description.presentation.mesh = mapping.mesh + cast(uint) component.mesh;
            }
        }
        else if (status != SULFUR_STATUS_SUCCESS)
            fail(failure, SceneStatus.failed, statusText(status));
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_scene_particle_emitter_create(target.native, created.anchor, &description, &created.native);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                created.native = null;
                fail(failure, SceneStatus.failed, "the particle emitter cannot be created: " ~ statusText(status));
            }
        }
        if (created.native is null)
        {
            removeParticleNodes(created, target);
            return created;
        }
        if (component.emitting)
            sulfur_scene_particle_emitter_start(created.native);
        if (component.paused)
            sulfur_scene_particle_emitter_pause(created.native);
        return created;
    }

    /// Removes the entity's emitter record and its anchor. `keepParticles` retires the Sulfur emitter,
    /// which stops where it is and is released after its particles expire; otherwise it is destroyed
    /// with its particles.
    private void releaseParticles(EntityKey key, bool keepParticles)
    {
        ParticleEmitter* found = key in particleEmitters;
        if (found is null)
            return;
        Instance target = find((*found).host);
        if (target !is null)
        {
            if ((*found).native !is null)
            {
                if (keepParticles)
                    sulfur_scene_particle_emitter_retire((*found).native);
                else
                    sulfur_scene_particle_emitter_destroy((*found).native);
            }
            removeParticleNodes(*found, target);
        }
        particleEmitters.remove(key);
    }

    /// Removes the emitter's anchor and hidden mesh scene from the host.
    private static void removeParticleNodes(ParticleEmitter emitter, Instance target)
    {
        foreach (definition; [emitter.meshDefinition, emitter.anchorDefinition])
        {
            if (definition == uint.max)
                continue;
            sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(target.native);
            for (uint occurrence = sulfur_scene_next_occurrence(asset, definition, uint.max); occurrence != uint.max;
                occurrence = sulfur_scene_next_occurrence(asset, definition, uint.max))
            {
                if (sulfur_scene_instance_remove_occurrence(target.native, occurrence) != SULFUR_STATUS_SUCCESS)
                    break;
                asset = sulfur_scene_instance_get_asset(target.native);
            }
            cast(void) sulfur_scene_instance_remove_definition(target.native, definition);
        }
        emitter.meshDefinition = emitter.anchorDefinition = emitter.anchor = uint.max;
    }

    /// Sulfur particle curves for a component, which its description points into.
    private static struct ParticleCurves
    {
        sulfur_scene_particle_key[3] keys;
        sulfur_scene_particle_curve_point[] size, color, velocity, angularVelocity;
    }

    /// The Sulfur description of `component`, drawing the plain quad; `curves` holds the lifetime keys
    /// and curve points it points to.
    private static bool particleDescription(const SceneParticlesComponent component, ref ParticleCurves curves,
        out sulfur_scene_particle_emitter_description description, ref SceneFailure failure)
    {
        description = sulfur_scene_particle_emitter_default();
        switch (component.shape)
        {
            case "point": description.shape = SULFUR_SAMPLE_POINT; break;
            case "line": description.shape = SULFUR_SAMPLE_LINE; break;
            case "box": description.shape = SULFUR_SAMPLE_BOX; break;
            case "sphere": description.shape = SULFUR_SAMPLE_SPHERE; break;
            case "cone": description.shape = SULFUR_SAMPLE_CONE; break;
            case "disc": description.shape = SULFUR_SAMPLE_DISC; break;
            default:
                fail(failure, SceneStatus.unsupported, "unknown particle shape '" ~ component.shape ~ "'");
                return false;
        }
        switch (component.space)
        {
            case "world": description.space = SULFUR_SCENE_PARTICLE_WORLD; break;
            case "local": description.space = SULFUR_SCENE_PARTICLE_LOCAL; break;
            default:
                fail(failure, SceneStatus.unsupported, "unknown particle space '" ~ component.space ~ "'");
                return false;
        }
        switch (component.presentation)
        {
            case "billboard": description.presentation.mode = SULFUR_SCENE_PARTICLE_BILLBOARD; break;
            case "axisBillboard": description.presentation.mode = SULFUR_SCENE_PARTICLE_AXIS_BILLBOARD; break;
            case "mesh": description.presentation.mode = SULFUR_SCENE_PARTICLE_MESH; break;
            default:
                fail(failure, SceneStatus.unsupported, "unknown particle presentation '" ~ component.presentation ~ "'");
                return false;
        }
        if (component.maxParticles > uint.max || component.burst > uint.max || component.atlasColumns > uint.max ||
            component.atlasRows > uint.max)
        {
            fail(failure, SceneStatus.unsupported, "too many particles or atlas cells");
            return false;
        }
        if (!particleCurve(component.sizeCurve, false, "sizeCurve", curves.size, description.size_curve, failure) ||
            !particleCurve(component.colorCurve, true, "colorCurve", curves.color, description.color_curve, failure) ||
            !particleCurve(component.velocityCurve, false, "velocityCurve", curves.velocity,
                description.velocity_curve, failure) ||
            !particleCurve(component.angularVelocityCurve, false, "angularVelocityCurve", curves.angularVelocity,
                description.angular_velocity_curve, failure))
            return false;
        description.dimensions = sulfur_vec3d(component.dimensionX, component.dimensionY, component.dimensionZ);
        description.planar = component.planar;
        description.max_particles = cast(uint) component.maxParticles;
        description.emission_rate = component.rate;
        description.burst = cast(uint) component.burst;
        description.lifetime = component.lifetime;
        description.lifetime_variation = component.lifetimeVariation;
        description.velocity = sulfur_vec3d(component.velocityX, component.velocityY, component.velocityZ);
        description.velocity_variation = sulfur_vec3d(component.velocityVariationX, component.velocityVariationY,
            component.velocityVariationZ);
        description.direction = sulfur_vec3d(component.directionX, component.directionY, component.directionZ);
        description.gravity = sulfur_vec3d(component.gravityX, component.gravityY, component.gravityZ);
        description.acceleration = sulfur_vec3d(component.accelerationX, component.accelerationY,
            component.accelerationZ);
        description.damping = component.damping;
        description.damping_variation = component.dampingVariation;
        description.speed = component.speed;
        description.speed_variation = component.speedVariation;
        description.angular_spread = component.angularSpread;
        description.size = component.size;
        description.size_variation = component.sizeVariation;
        description.rotation = component.rotation;
        description.rotation_variation = component.rotationVariation;
        description.angular_velocity = component.angularVelocity;
        description.angular_velocity_variation = component.angularVelocityVariation;
        description.angular_damping = component.angularDamping;
        description.angular_damping_variation = component.angularDampingVariation;
        description.spin_axis = sulfur_vec3d(component.spinAxisX, component.spinAxisY, component.spinAxisZ);
        description.time_scale = component.timeScale;
        description.step = component.step;
        description.warmup = component.warmup;
        description.seeded = component.seeded;
        description.seed = component.seed;
        description.presentation.lit = component.lit;
        description.presentation.align_velocity = component.alignVelocity;
        description.presentation.billboard_axis = sulfur_vec3d(component.billboardAxisX, component.billboardAxisY,
            component.billboardAxisZ);
        description.presentation.atlas_columns = cast(uint) component.atlasColumns;
        description.presentation.atlas_rows = cast(uint) component.atlasRows;
        description.presentation.atlas_frames_per_second = component.atlasFramesPerSecond;
        sulfur_vec4f start = sulfur_vec4f(cast(float) component.colorStartRed, cast(float) component.colorStartGreen,
            cast(float) component.colorStartBlue, cast(float) component.colorStartAlpha);
        sulfur_vec4f end = sulfur_vec4f(cast(float) component.colorEndRed, cast(float) component.colorEndGreen,
            cast(float) component.colorEndBlue, cast(float) component.colorEndAlpha);
        sulfur_vec4f middle = sulfur_vec4f((start.x + end.x) / 2, (start.y + end.y) / 2, (start.z + end.z) / 2,
            (start.w + end.w) / 2);
        curves.keys[0] = sulfur_scene_particle_key(0, cast(float) component.sizeStart, start);
        curves.keys[1] = sulfur_scene_particle_key(0.5f, cast(float) component.sizeMiddle, middle);
        curves.keys[2] = sulfur_scene_particle_key(1, cast(float) component.sizeEnd, end);
        description.keys = curves.keys.ptr;
        description.key_count = cast(uint) curves.keys.length;
        return true;
    }

    /// Reads the points of a curve property: maps with a `time`, a number `value` (or for a color an
    /// array of red, green, blue and alpha), an `interpolation` and, for cubic segments, `incoming`
    /// and `outgoing` slopes shaped like the value. Sulfur validates the ordering and ranges.
    private static bool particleCurve(const(PropertyValue)[] property, bool color, string name,
        ref sulfur_scene_particle_curve_point[] points, out sulfur_scene_particle_curve curve, ref SceneFailure failure)
    {
        points.length = property.length;
        foreach (index, item; property)
        {
            bool invalid(string detail)
            {
                fail(failure, SceneStatus.unsupported, name ~ " point " ~ to!string(index) ~ " " ~ detail);
                return false;
            }
            if (item.kind != PropertyValueKind.map)
                return invalid("is not an object");
            sulfur_scene_particle_curve_point point;
            point.interpolation = SULFUR_SCENE_PARTICLE_LINEAR;
            bool timed, valued;
            foreach (entry; item.mapValue)
            {
                switch (entry.key)
                {
                    case "time":
                        double time;
                        if (!particleNumber(entry.value, time))
                            return invalid("has a time that is not a number");
                        point.time = cast(float) time;
                        timed = true;
                        break;
                    case "value":
                        if (!particleVector(entry.value, color, point.value))
                            return invalid(color ? "needs a [red, green, blue, alpha] value" : "needs a number value");
                        valued = true;
                        break;
                    case "incoming":
                        if (!particleVector(entry.value, color, point.incoming))
                            return invalid("has an incoming slope shaped unlike its value");
                        break;
                    case "outgoing":
                        if (!particleVector(entry.value, color, point.outgoing))
                            return invalid("has an outgoing slope shaped unlike its value");
                        break;
                    case "interpolation":
                        switch (entry.value.kind == PropertyValueKind.string ? entry.value.stringValue : "")
                        {
                            case "constant": point.interpolation = SULFUR_SCENE_PARTICLE_CONSTANT; break;
                            case "linear": point.interpolation = SULFUR_SCENE_PARTICLE_LINEAR; break;
                            case "smooth": point.interpolation = SULFUR_SCENE_PARTICLE_SMOOTH; break;
                            case "cubic": point.interpolation = SULFUR_SCENE_PARTICLE_CUBIC; break;
                            default: return invalid("has an interpolation other than constant, linear, smooth or cubic");
                        }
                        break;
                    default:
                        return invalid("has an unknown field '" ~ entry.key ~ "'");
                }
            }
            if (!timed || !valued)
                return invalid("needs a time and a value");
            points[index] = point;
        }
        curve.points = points.ptr;
        curve.count = cast(uint) points.length;
        return true;
    }

    private static bool particleNumber(const PropertyValue value, out double number)
    {
        switch (value.kind)
        {
            case PropertyValueKind.floatingPoint: number = value.floatingValue; return true;
            case PropertyValueKind.signedInteger: number = value.signedValue; return true;
            case PropertyValueKind.unsignedInteger: number = value.unsignedValue; return true;
            default: return false;
        }
    }

    private static bool particleVector(const PropertyValue value, bool color, out sulfur_vec4f vector)
    {
        double number;
        if (!color)
        {
            if (!particleNumber(value, number))
                return false;
            vector = sulfur_vec4f(cast(float) number, 0, 0, 0);
            return true;
        }
        if (value.kind != PropertyValueKind.array || value.arrayValue.length != 4)
            return false;
        float[4] channels;
        foreach (i, channel; value.arrayValue)
        {
            if (!particleNumber(channel, number))
                return false;
            channels[i] = cast(float) number;
        }
        vector = sulfur_vec4f(channels[0], channels[1], channels[2], channels[3]);
        return true;
    }

    SceneEffectsComponent effects(SceneInstanceHandle handle)
    {
        auto target = find(handle);
        return target is null ? SceneEffectsComponent.init : target.effects;
    }

    bool requestsShadows(SceneInstanceHandle handle)
    {
        foreach (record; appearanceEntities)
            if (record.lightApplied && record.lightHost == handle && record.appliedLight.enabled &&
                record.appliedLight.shadows) return true;
        return false;
    }

    private static sulfur_status updateFog(Instance target, SceneEffectsComponent next)
    {
        enum binding = sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_FOG;
        // Bind a separate global fog so removing the component restores the document's stack.
        auto native = target.native;
        auto old = target.effects;
        if (old.fogMode == next.fogMode && old.visibilityRange == next.visibilityRange &&
            old.fogRed == next.fogRed && old.fogGreen == next.fogGreen && old.fogBlue == next.fogBlue)
            return SULFUR_STATUS_SUCCESS;
        if (next.fogMode == "inherit")
        {
            if (target.fogDefinition == uint.max) return SULFUR_STATUS_SUCCESS;
            uint occurrence = sulfur_scene_next_occurrence(sulfur_scene_instance_get_asset(native),
                target.fogDefinition, uint.max);
            return sulfur_scene_instance_bind(native, binding, occurrence, false, 0);
        }
        sulfur_fog fog;
        fog.enabled = next.fogMode != "off";
        fog.visibility_range = next.visibilityRange;
        fog.color = sulfur_vec3f(next.fogRed, next.fogGreen, next.fogBlue);
        fog.mode = next.fogMode == "exponential" ? sulfur_fog_mode.SULFUR_FOG_EXPONENTIAL :
            sulfur_fog_mode.SULFUR_FOG_LINEAR;
        uint occurrence;
        if (target.fogDefinition == uint.max)
        {
            auto node = sulfur_scene_node_default();
            node.has_fog = true;
            node.fog = fog;
            uint definition;
            auto status = sulfur_scene_instance_add_definition(native, &node, &definition);
            if (status != SULFUR_STATUS_SUCCESS) return status;
            status = sulfur_scene_instance_instantiate(native, definition, uint.max, &occurrence);
            if (status != SULFUR_STATUS_SUCCESS) return status;
            target.fogDefinition = definition;
        }
        else
        {
            auto status = sulfur_scene_instance_set_definition_fog(native, target.fogDefinition, &fog);
            if (status != SULFUR_STATUS_SUCCESS) return status;
            occurrence = sulfur_scene_next_occurrence(sulfur_scene_instance_get_asset(native),
                target.fogDefinition, uint.max);
        }
        return sulfur_scene_instance_bind(native, binding, occurrence, true, 0);
    }

    private static sulfur_scene_light makeLight(const SceneLightComponent c)
    {
        alias Type = sulfur_light_type;
        alias Shape = sulfur_light_area_shape;
        auto light = sulfur_scene_light_default(c.lightType == "directional" ? Type.SULFUR_LIGHT_DIRECTIONAL :
            c.lightType == "spot" ? Type.SULFUR_LIGHT_SPOT : c.lightType == "ambient" ? Type.SULFUR_LIGHT_AMBIENT :
            c.lightType == "area" ? Type.SULFUR_LIGHT_AREA : Type.SULFUR_LIGHT_POINT);
        light.enabled = c.enabled;
        light.color = sulfur_vec3f(c.red, c.green, c.blue);
        light.intensity = c.intensity;
        light.range = c.range;
        light.range_limited = c.range > 0;
        light.minimum_distance = c.minimumDistance;
        light.direction = sulfur_vec3f(c.directionX, c.directionY, c.directionZ);
        if (c.directionX == 0 && c.directionZ == 0) light.up = sulfur_vec3f(0, 0, 1);
        light.inner_cone = c.innerCone;
        light.outer_cone = c.outerCone;
        light.area_shape = c.areaShape == "disk" ? Shape.SULFUR_LIGHT_AREA_DISK :
            c.areaShape == "sphere" ? Shape.SULFUR_LIGHT_AREA_SPHERE : Shape.SULFUR_LIGHT_AREA_RECTANGLE;
        light.width = c.width;
        light.height = c.height;
        light.radius = c.radius;
        light.area_double_sided = c.doubleSided;
        light.shadow.requested = c.shadows;
        light.shadow.intensity = c.shadowIntensity;
        return light;
    }

    private sulfur_status applyAppearance()
    {
        foreach (record; appearanceEntities)
        {
            auto effects = componentOf!"effectsComponent"(record);
            if (auto instance = find(record.instance))
            {
                auto next = effects is null ? SceneEffectsComponent.init : *effects;
                if (instance.effects != next)
                {
                    if (next.problem.length) return SULFUR_STATUS_INVALID_ARGUMENT;
                    auto status = updateFog(instance, next);
                    if (status != SULFUR_STATUS_SUCCESS) return status;
                    instance.effects = next;
                }
                record.effectsApplied = effects !is null;
            }
            auto component = componentOf!"lightComponent"(record);
            if (component is null && !record.lightApplied) continue;
            uint root;
            auto target = representation(record, root);
            if (target is null) continue;
            auto revision = sulfur_scene_instance_structure_revision(target.native);
            if (component !is null && record.lightApplied && record.appliedLight == *component &&
                record.lightHost == target.handle && record.lightRoot == root && record.lightRevision == revision)
                continue;
            if (component !is null && component.problem.length) return SULFUR_STATUS_INVALID_ARGUMENT;
            auto asset = sulfur_scene_instance_get_asset(target.native);
            foreach (uint i; 0 .. asset.node_count)
            {
                if (root != uint.max && !sulfur_scene_instance_within(target.native, i, root)) continue;
                sulfur_scene_light* current;
                if (sulfur_scene_instance_get_occurrence_light_description(target.native, i, &current) !=
                    SULFUR_STATUS_SUCCESS || current is null) continue;
                sulfur_scene_light light;
                if (component !is null)
                {
                    light = makeLight(*component);
                    light.position = current.position;
                }
                auto status = sulfur_scene_instance_set_occurrence_light(target.native, i,
                    component is null ? null : &light);
                if (status != SULFUR_STATUS_SUCCESS) return status;
            }
            record.lightApplied = component !is null;
            if (component !is null) record.appliedLight = *component;
            record.lightHost = target.handle;
            record.lightRevision = revision;
            record.lightRoot = root;
        }
        return SULFUR_STATUS_SUCCESS;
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
        if (changed != 0)
        {
            if (auto entRecord = sceneEntity(entity))
            {
                entRecord.lightColor = LightColorOverride(true, red, green, blue);
            }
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
        Instance* found = handle.value in instancesByHandle;
        return found is null ? null : *found;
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
        settlePlacements();
        return followedEntity(entity);
    }

    /// As `sceneEntity`, without settling placements that are pending.
    private SceneEntity followedEntity(EntityReference entity)
    {
        SceneEntity* found = keyOf(entity) in sceneEntities;
        return found is null || (*found).entity != entity ? null : *found;
    }

    /// Finds the entity and its scene components again after components were added to or removed from
    /// its domain. False once the entity is destroyed.
    private static bool resolveComponents(SceneEntity record)
    {
        if (record.live is null &&
            record.domain.entities().resolve(record.entity, record.live) != EntityStatus.success)
            return false;
        if (record.live.state() == EntityLifecycleState.destroyed)
            return false;
        auto components = record.domain.components();
        const ulong layout = components.layoutRevision();
        if (record.componentLayout != layout)
        {
            record.instanceComponent = components.get!SceneInstanceComponent(record.entity);
            record.nodeComponent = components.get!SceneNodeComponent(record.entity);
            record.mountComponent = components.get!SceneMountComponent(record.entity);
            record.transformComponent = components.get!SceneTransformComponent(record.entity);
            record.environmentComponent = components.get!SceneEnvironmentComponent(record.entity);
            record.particlesComponent = components.get!SceneParticlesComponent(record.entity);
            record.effectsComponent = components.get!SceneEffectsComponent(record.entity);
            record.lightComponent = components.get!SceneLightComponent(record.entity);
            record.materialComponent = components.get!SceneMaterialComponent(record.entity);
            record.componentLayout = layout;
        }
        return true;
    }

    /// The entity's component `name` of `SceneEntity`, or null when it holds none. Use the pointer at
    /// once: adding or removing a component can move it.
    private static auto componentOf(string name)(SceneEntity record)
    {
        return resolveComponents(record) ? __traits(getMember, record, name) : null;
    }

    private static bool isActive(SceneEntity record)
    {
        return resolveComponents(record) && record.live.state() == EntityLifecycleState.active;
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
            record.position = sceneEntityList.length;
            sceneEntityList ~= record;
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
        if (!record.followed)
        {
            record.followed = true;
            followedEntities ~= record;
        }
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
        releaseParticles(key, true);
        unplace(record);
        replaceInstance(record, null);
        reveal(record);
        sceneEntities.remove(key);
        SceneEntity last = sceneEntityList[$ - 1];
        sceneEntityList[record.position] = last;
        last.position = record.position;
        sceneEntityList[$ - 1] = null;
        sceneEntityList = sceneEntityList[0 .. $ - 1];
        sceneEntityList.assumeSafeAppend();
    }

    /// Applies an edited `SceneInstanceComponent.scene`. A scene that cannot be instantiated is reported
    /// once and not retried until the component names another scene.
    private void refreshInstance(SceneEntity record)
    {
        if (!record.holdsInstance)
            return;
        SceneInstanceComponent* component = componentOf!"instanceComponent"(record);
        if (component is null)
            return;
        auto convention = SceneConvention(SceneAxes(component.rightAxis, component.upAxis, component.frontAxis),
            component.unitMeters);
        if (component.scene == record.scene && convention == record.convention)
            return;
        record.convention = convention;
        if (component.scene == record.scene && record.instance.isValid())
        {
            if (setInstanceConvention(record.instance, convention, record.instanceFailure) != SceneStatus.success)
                reportEntityFailure(record.entity, record.instanceFailure);
            return;
        }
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
        if (createInstance(record.domain.identifier(), scene, record.convention, created, failure) != SceneStatus.success)
        {
            record.instanceFailure = failure;
            reportEntityFailure(record.entity, failure);
            return;
        }
        record.instance = created;
    }

    /// Places the entities that gained a scene component and removes the mounts that lost their entity.
    /// Component events only record both, so the changes of a whole frame reach each host's hierarchy
    /// together: in the prepare phase, or earlier when something asks for a placement.
    private void settlePlacements()
    {
        if (followedEntities.length == 0 && removedMounts.length == 0)
            return;
        SceneEntity[] records = takeFollowedEntities();
        refreshPlacements(records);
        foreach (record; records)
        {
            if (followedEntity(record.entity) !is record)
                continue;
            refreshVisibility(record);
            pushTransform(record);
        }
    }

    private SceneEntity[] takeFollowedEntities()
    {
        SceneEntity[] records = followedEntities;
        followedEntities = null;
        foreach (record; records)
            record.followed = false;
        return records;
    }

    /// Refreshes the entities' placements. Every mount they lose is removed before any is attached, and
    /// both are applied together.
    private void refreshPlacements(SceneEntity[] records)
    {
        unplacedEntities = unplacedEntities[0 .. 0].assumeSafeAppend();
        foreach (record; records)
            if (followedEntity(record.entity) is record && refreshPlacement(record))
                unplacedEntities ~= record;
        detachMounts();
        foreach (record; unplacedEntities)
            place(record);
        attachMounts();
    }

    /// Keeps the entity placed in its host's instance as its node or mount component describes: swaps a
    /// mounted scene in place, and finds the entity's node again when the host's structure changes.
    /// True when the entity has to be placed.
    private bool refreshPlacement(SceneEntity record)
    {
        if (!record.holdsNode && !record.holdsMount)
            return false;
        if (record.holdsNode && record.holdsMount)
        {
            unplace(record);
            fail(record.placementFailure, SceneStatus.unsupported,
                "an entity is placed by either SceneNodeComponent or SceneMountComponent, not both");
            return false;
        }
        string node, scene, parent;
        if (!placementInputs(record, node, scene, parent))
            return false;

        if (record.placed())
        {
            Instance target = find(record.host);
            bool sameInputs = record.node == node && record.mountScene == scene && record.mountParent == parent;
            if (sameInputs && sulfur_scene_instance_structure_revision(target.native) == record.structureRevision)
                return false;
            if (sameInputs && relocate(record, target))
                return false;
            if (record.holdsMount && record.mountParent == parent && record.mountScene != scene && scene.length != 0)
            {
                SceneFailure failure;
                failure.resource = scene;
                if (mountScene(target, record.mountDefinition, scene, failure) == SceneStatus.success)
                {
                    record.mountScene = scene;
                    record.defaultStarted = false;
                    record.mountedAnimation = null;
                    ++associationRevision;
                    if (relocate(record, target))
                        return false;
                }
                else
                {
                    unplace(record);
                    record.mountScene = scene;
                    record.placementFailure = failure;
                    reportEntityFailure(record.entity, failure);
                    return false;
                }
            }
            unplace(record);
        }
        return true;
    }

    /// What the entity's node or mount component asks for. False when it holds neither any more.
    private static bool placementInputs(SceneEntity record, out string node, out string scene, out string parent)
    {
        if (record.holdsNode)
        {
            SceneNodeComponent* component = componentOf!"nodeComponent"(record);
            if (component is null)
                return false;
            node = component.node;
            return true;
        }
        SceneMountComponent* component = componentOf!"mountComponent"(record);
        if (component is null)
            return false;
        scene = component.scene;
        parent = component.parent;
        return true;
    }

    /// Binds the entity to its node, or adds its scene to the mounts attached together, when the host and
    /// its instance exist. A node that another of those mounts brings is found once they are attached.
    private void place(SceneEntity record)
    {
        string node, scene, parent;
        if (!placementInputs(record, node, scene, parent))
            return;
        record.node = node;
        record.mountScene = scene;
        record.mountParent = parent;
        record.placementFailure = SceneFailure.init;
        record.awaitsHost = false;
        if (record.holdsMount && scene.length == 0)
            return;
        Instance target = hostInstance(record, record.placementFailure);
        record.awaitsHost = target is null;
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
        const string name = record.holdsNode ? node : parent;
        uint occurrence = uint.max;
        bool found = (record.holdsMount && parent.length == 0) ||
            findOccurrence(target, name, occurrence, attempt.failure);
        if (!found && pendingMounts.length != 0)
        {
            attachMounts();
            attempt.structureRevision = sulfur_scene_instance_structure_revision(target.native);
            attempt.failure = SceneFailure.init;
            found = findOccurrence(target, name, occurrence, attempt.failure);
        }
        if (!found)
            failPlacement(record, attempt);
        else if (record.holdsMount)
            pendingMounts ~= PendingMount(record, target, occurrence, attempt);
        else
            completePlacement(record, target, attempt, occurrence);
    }

    private static void failPlacement(SceneEntity record, PlacementAttempt attempt)
    {
        record.attempt = attempt;
        record.placementFailure = attempt.failure;
        reportEntityFailure(record.entity, attempt.failure);
    }

    private void completePlacement(SceneEntity record, Instance target, PlacementAttempt attempt, uint occurrence)
    {
        record.attempt = attempt;
        record.host = target.handle;
        record.hostInstance = target;
        ++associationRevision;
        record.occurrence = occurrence;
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
    /// instance by the next `detachMounts`, a bound node is left as authored.
    private void unplace(SceneEntity record)
    {
        if (!record.placed())
            return;
        if (record.hiddenInstance == record.host)
            reveal(record);
        placedNodes.remove(NodeKey(record.host.value, record.occurrence));
        Instance target = find(record.host);
        if (target !is null && record.mountDefinition != uint.max)
            removedMounts ~= RemovedMount(record.host, record.mountGroup, record.mountDefinition);
        clearDetails(record);
        record.host = SceneInstanceHandle.init;
        record.hostInstance = null;
        ++associationRevision;
        record.occurrence = uint.max;
        record.mountDefinition = uint.max;
        record.defaultStarted = false;
        record.mountedAnimation = null;
        record.mountGroup = null;
        record.mountBatch = null;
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

    /// Removes the mounts whose entities are no longer placed, with one hierarchy change for each group
    /// that held any. Sulfur releases a batch's scenes once none of its mounts is attached.
    private void detachMounts()
    {
        while (removedMounts.length != 0)
        {
            const SceneInstanceHandle host = removedMounts[0].host;
            MountGroup group = removedMounts[0].group;
            bool[uint] removed;
            size_t others;
            foreach (mount; removedMounts)
            {
                if (mount.group is group)
                    removed[mount.definition] = true;
                else
                    removedMounts[others++] = mount;
            }
            removedMounts = removedMounts[0 .. others].assumeSafeAppend();
            Instance target = find(host);
            if (target is null)
                continue;
            uint[] remaining;
            foreach (definition; group.mounts)
                if (definition !in removed)
                    remaining ~= definition;
            sulfur_status status = sulfur_scene_instance_set_definition_children(target.native, group.definition,
                remaining.ptr, cast(uint) remaining.length);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                stderr.writeln(sulfurSceneModuleIdentifier, ": scene '", target.resource,
                    "': mounted scenes cannot be removed: ", statusText(status), ".");
                continue;
            }
            group.mounts = remaining;
            // A scene swapped into a mount belongs to the host, not to the batch that may keep the mount.
            foreach (definition; removed.byKey)
            {
                sulfur_scene_subscene_mapping mapping;
                sulfur_scene_asset* swapped;
                if (sulfur_scene_get_subscene(sulfur_scene_instance_get_asset(target.native), definition, &swapped,
                        &mapping) == SULFUR_STATUS_SUCCESS && swapped !is null)
                    cast(void) sulfur_scene_instance_set_definition_children(target.native, definition, null, 0);
            }
            // The group's own node went with the parent it was beneath.
            if (remaining.length == 0 && groupOccurrence(target, group) == uint.max)
            {
                cast(void) sulfur_scene_instance_remove_definition(target.native, group.definition);
                foreach (index, candidate; target.mountGroups)
                {
                    if (candidate is group)
                    {
                        target.mountGroups = target.mountGroups[0 .. index] ~ target.mountGroups[index + 1 .. $];
                        break;
                    }
                }
            }
        }
    }

    /// Attaches the pending mounts, those of one host together. When Sulfur refuses a batch, each of its
    /// mounts is attached on its own, so only the ones at fault fail.
    private void attachMounts()
    {
        while (pendingMounts.length != 0)
        {
            Instance target = pendingMounts[0].target;
            PendingMount[] batch;
            size_t others;
            foreach (mount; pendingMounts)
            {
                if (mount.target is target)
                    batch ~= mount;
                else
                    pendingMounts[others++] = mount;
            }
            pendingMounts = pendingMounts[0 .. others].assumeSafeAppend();
            sulfur_status status = attachBatch(target, batch);
            if (status == SULFUR_STATUS_SUCCESS)
                continue;
            foreach (index; 0 .. batch.length)
            {
                if (batch.length != 1)
                    status = attachBatch(target, batch[index .. index + 1]);
                if (status == SULFUR_STATUS_SUCCESS)
                    continue;
                batch[index].attempt.failure.resource = batch[index].attempt.scene;
                fail(batch[index].attempt.failure, status == SULFUR_STATUS_INVALID_ARGUMENT ? SceneStatus.invalidNode
                    : SceneStatus.failed, statusText(status));
                failPlacement(batch[index].record, batch[index].attempt);
            }
        }
    }

    /// Places every scene of `batch` in the host as a node of its own beneath its parent, or at the top of
    /// the host. The scenes are composed away from it, so the host's hierarchy changes a fixed
    /// number of times however many there are. Fails without having placed any; a scene that cannot be
    /// loaded fails its own entity alone.
    private sulfur_status attachBatch(Instance target, PendingMount[] batch)
    {
        sulfur_scene_instance* composed;
        sulfur_status status = composeMounts(target, batch, composed);
        scope (exit) sulfur_scene_instance_destroy(composed);
        PendingMount[] loaded;
        foreach (mount; batch)
            if (mount.composed)
                loaded ~= mount;
        if (status != SULFUR_STATUS_SUCCESS || loaded.length == 0)
            return status;

        if (target.mountStaging == uint.max)
        {
            sulfur_scene_node node = sulfur_scene_node_default();
            status = sulfur_scene_instance_add_definition(target.native, &node, &target.mountStaging);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                target.mountStaging = uint.max;
                return status;
            }
        }
        sulfur_scene_subscene_mapping mapping;
        status = sulfur_scene_instance_replace_subscene(target.native, target.mountStaging,
            sulfur_scene_instance_get_asset(composed), 1, null, null, &mapping);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;

        MountGroup[] groups;
        uint[][] added;
        foreach (ref mount; loaded)
        {
            mount.definition += mapping.definition;
            MountGroup group = mountGroup(target, mount.parent, status);
            if (group is null)
                break;
            mount.record.mountGroup = group;
            size_t index;
            while (index < groups.length && groups[index] !is group)
                ++index;
            if (index == groups.length)
            {
                groups ~= group;
                added ~= null;
            }
            added[index] ~= mount.definition;
        }
        size_t attached;
        while (status == SULFUR_STATUS_SUCCESS && attached < groups.length)
        {
            status = sulfur_scene_instance_add_definition_children(target.native, groups[attached].definition,
                added[attached].ptr, cast(uint) added[attached].length);
            if (status == SULFUR_STATUS_SUCCESS)
                ++attached;
        }
        if (status != SULFUR_STATUS_SUCCESS)
            foreach (group; groups[0 .. attached])
                cast(void) sulfur_scene_instance_set_definition_children(target.native, group.definition,
                    group.mounts.ptr, cast(uint) group.mounts.length);
        // The groups hold the mounts now; a staged batch would never be released.
        cast(void) sulfur_scene_instance_set_definition_children(target.native, target.mountStaging, null, 0);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            foreach (mount; loaded)
                mount.record.mountGroup = null;
            return status;
        }
        foreach (index, group; groups)
            group.mounts ~= added[index];
        foreach (mount; loaded)
        {
            mount.record.mountDefinition = mount.definition;
            mount.record.mountBatch = mount.batch;
            mount.record.mountBatchBase = mapping.definition + mount.batchBase;
            completePlacement(mount.record, target, mount.attempt,
                sulfur_scene_next_occurrence(sulfur_scene_instance_get_asset(target.native), mount.definition, uint.max));
        }
        // Attaching the others is no reason to try a scene again that could not be loaded.
        foreach (mount; batch)
            if (!mount.composed)
                mount.record.attempt.structureRevision = sulfur_scene_instance_structure_revision(target.native);
        return SULFUR_STATUS_SUCCESS;
    }

    /// Composes the batch's scenes away from the host, in its axes and units. Each composition copies the
    /// ones before it, so the scenes are composed in chunks and the chunks in one instance: neither
    /// holds more than about the square root of the batch.
    private sulfur_status composeMounts(Instance target, PendingMount[] batch, out sulfur_scene_instance* composed)
    {
        const size_t chunk = cast(size_t) ceil(sqrt(cast(double) batch.length));
        const size_t chunks = (batch.length + chunk - 1) / chunk;
        sulfur_status status = createComposition(target, chunks, composed);
        foreach (index; 0 .. chunks)
        {
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            PendingMount[] mounts = batch[index * chunk .. min(batch.length, (index + 1) * chunk)];
            sulfur_scene_instance* part;
            status = composeChunk(target, mounts, part);
            scope (exit) sulfur_scene_instance_destroy(part);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(part);
            sulfur_scene_subscene_mapping mapping;
            status = sulfur_scene_instance_replace_subscene(composed, cast(uint) index, asset, 1, null, null, &mapping);
            foreach (offset, ref mount; mounts)
            {
                if (!mount.composed)
                    continue;
                mount.batch = asset;
                mount.batchBase = mapping.definition;
                mount.definition = mapping.definition + cast(uint) offset;
            }
        }
        return status;
    }

    /// Composes each mount's scene beneath the definition at its position. A scene that cannot be loaded is
    /// reported and left out.
    private sulfur_status composeChunk(Instance target, PendingMount[] mounts, out sulfur_scene_instance* composed)
    {
        sulfur_status status = createComposition(target, mounts.length, composed);
        foreach (index, ref mount; mounts)
        {
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            mount.composed = false;
            if (mount.attempt.failure.status != SceneStatus.success)
                continue;
            mount.attempt.failure.resource = mount.attempt.scene;
            if (mountScene(composed, sulfur_scene_instance_get_asset(target.native).unit_meters, cast(uint) index,
                    mount.attempt.scene, mount.attempt.failure, status) == SceneStatus.success)
                mount.composed = true;
            else if (status == SULFUR_STATUS_SUCCESS)
                failPlacement(mount.record, mount.attempt);
            else
                mount.attempt.failure = SceneFailure.init;
        }
        return status;
    }

    /// An instance in the host's axes and units that holds only `definitions` empty definitions.
    private static sulfur_status createComposition(Instance target, size_t definitions,
        out sulfur_scene_instance* composed)
    {
        sulfur_scene_asset* host = sulfur_scene_instance_get_asset(target.native);
        sulfur_scene* scene;
        sulfur_status status = sulfur_scene_create(host.coordinates, &scene);
        scope (exit) sulfur_scene_destroy(scene);
        if (status == SULFUR_STATUS_SUCCESS && host.axes.right != sulfur_scene_axis.SULFUR_SCENE_AXIS_UNKNOWN)
            status = sulfur_scene_set_axes(scene, host.axes, host.unit_meters);
        foreach (index; 0 .. definitions)
        {
            sulfur_scene_node node = sulfur_scene_node_default();
            uint definition;
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_scene_add_definition(scene, &node, &definition);
        }
        return status == SULFUR_STATUS_SUCCESS
            ? sulfur_scene_instance_create(sulfur_scene_get_asset(scene), &composed) : status;
    }

    /// The group that holds the scenes mounted beneath `parent`, made on first use.
    private static MountGroup mountGroup(Instance target, uint parent, out sulfur_status status)
    {
        foreach (group; target.mountGroups)
        {
            const uint occurrence = groupOccurrence(target, group);
            if (occurrence != uint.max && sulfur_scene_instance_parent(target.native, occurrence) == parent)
                return group;
        }
        auto created = new MountGroup;
        sulfur_scene_node node = sulfur_scene_node_default();
        status = sulfur_scene_instance_add_definition(target.native, &node, &created.definition);
        if (status != SULFUR_STATUS_SUCCESS)
            return null;
        uint occurrence;
        status = sulfur_scene_instance_instantiate(target.native, created.definition, parent, &occurrence);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            cast(void) sulfur_scene_instance_remove_definition(target.native, created.definition);
            return null;
        }
        target.mountGroups ~= created;
        return created;
    }

    private static uint groupOccurrence(Instance target, MountGroup group)
    {
        return sulfur_scene_next_occurrence(sulfur_scene_instance_get_asset(target.native), group.definition,
            uint.max);
    }

    /// The node the entity's own is placed beneath; `uint.max` at the top of the host. A mounted scene's
    /// group is not the entity's parent: it only stands for the node the scene is mounted beneath.
    private static uint placementParent(SceneEntity record, Instance target, uint occurrence)
    {
        const uint parent = sulfur_scene_instance_parent(target.native, occurrence);
        return record.mountGroup is null || parent == uint.max ? parent
            : sulfur_scene_instance_parent(target.native, parent);
    }

    /// Composes the scene stored at `sceneResource` beneath `definition`, replacing what was composed
    /// there. Sulfur converts it from its axes and units to the host's. Sulfur's release callback drops
    /// the cache handle.
    private SceneStatus mountScene(Instance target, uint definition, string sceneResource, ref SceneFailure failure)
    {
        sulfur_status status;
        return mountScene(target.native, sulfur_scene_instance_get_asset(target.native).unit_meters, definition,
            sceneResource, failure, status);
    }

    /// `unitMeters` is the unit the scene is converted to. `status` tells a failure of Sulfur's from a
    /// scene that cannot be loaded.
    private SceneStatus mountScene(sulfur_scene_instance* target, double unitMeters, uint definition,
        string sceneResource, ref SceneFailure failure, out sulfur_status status)
    {
        ResourceHandle scene;
        if (!acquireScene(sceneResource, scene, failure))
            return failure.status;
        sulfur_scene_asset* child = sceneAsset(scene);

        auto owner = cast(ResourceHandle*) malloc(ResourceHandle.sizeof);
        if (owner is null)
        {
            scene.release();
            status = SULFUR_STATUS_ALLOCATION_FAILED;
            return fail(failure, SceneStatus.failed, statusText(status));
        }
        emplace(owner, scene);
        sulfur_scene_subscene_mapping mapping;
        status = sulfur_scene_instance_replace_subscene(target, definition, child,
            child.unit_meters / unitMeters,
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
        if (isActive(record))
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
        SceneTransformComponent* component = componentOf!"transformComponent"(record);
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
                status = sulfur_scene_instance_set_root_f64(target.native, local);
            }
            else
            {
                if (!target.usesAuthoredConvention && placementParent(record, target, occurrence) == uint.max)
                {
                    sulfur_scene_axes presented;
                    double meters;
                    sulfur_scene_asset* asset = sceneAsset(target.scene);
                    status = sulfur_scene_instance_get_axes(target.native, &presented, &meters);
                    if (status == SULFUR_STATUS_SUCCESS)
                    {
                        auto authored = asset.axes;
                        if (!authoredConventionOf(asset).isSpecified())
                            authored = presented;
                        int[3] from = [nativeAxis(presented.right), nativeAxis(presented.up), nativeAxis(presented.front)];
                        int[3] to = [nativeAxis(authored.right), nativeAxis(authored.up), nativeAxis(authored.front)];
                        sulfur_mat4d toLocal;
                        double scale = asset.unit_meters > 0 ? meters / asset.unit_meters : 1;
                        status = sulfur_coordinate_axes_transform_f64(from.ptr, to.ptr, scale, &toLocal);
                        if (status == SULFUR_STATUS_SUCCESS)
                            local = sulfur_transform_compose_f64(toLocal, local);
                    }
                }
                // An authored placement (an X3D translation, for one) adds its position to the local
                // transform. Gameplay now drives the whole transform, so the placement's position is
                // disabled; it was already part of the values gameplay took over.
                sulfur_scene_placement placement;
                if (status == SULFUR_STATUS_SUCCESS)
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
    /// the component, unless the component still holds it and the scene has not changed since. An
    /// entity's own instance has no authored root transform to report.
    private void pullTransform(SceneEntity record)
    {
        SceneTransformComponent* component = transformComponent(record);
        if (component is null || component.authority != sceneAuthority)
            return;
        uint occurrence;
        Instance target = representation(record, occurrence);
        if (target is null || occurrence == uint.max || !sulfur_scene_instance_is_evaluated(target.native))
            return;
        const reporting = ReportedTransform(target.handle, occurrence, sulfur_scene_instance_revision(target.native),
            sulfur_scene_instance_structure_revision(target.native));
        if (record.reported == reporting && *component == record.transform)
            return;
        // The transform relative to the parent is the evaluated world transform brought into the
        // parent's world: the local transform alone omits an authored placement's position.
        uint parent = placementParent(record, target, occurrence);
        sulfur_mat4d world, geometryWorld, base, inverseBase;
        sulfur_status baseStatus = parent == uint.max
            ? sulfur_scene_instance_get_root_f64(target.native, &base)
            : sulfur_scene_instance_get_world_f64(target.native, parent, &base, &geometryWorld);
        if (baseStatus != SULFUR_STATUS_SUCCESS)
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
        record.reported = reporting;
    }

    /// Applies component edits and entity activation made since the last frame, before evaluation.
    /// Entities whose associations are up to date are left alone, until one of the others changes an
    /// instance or a placement that they may depend on.
    private void refreshAssociations()
    {
        refreshedEntities = refreshedEntities[0 .. 0].assumeSafeAppend();
        animatedEntities = animatedEntities[0 .. 0].assumeSafeAppend();
        particleEntities = particleEntities[0 .. 0].assumeSafeAppend();
        appearanceEntities = appearanceEntities[0 .. 0].assumeSafeAppend();
        materialEntities = materialEntities[0 .. 0].assumeSafeAppend();
        cast(void) takeFollowedEntities();
        detachMounts();
        foreach (record; sceneEntityList)
        {
            if (!upToDate(record))
                refreshedEntities ~= record;
            if (record.mountedAnimation !is null)
                animatedEntities ~= record;
            if (componentOf!"particlesComponent"(record) !is null)
                particleEntities ~= record;
            if (record.lightApplied || record.effectsApplied || record.lightComponent !is null ||
                record.effectsComponent !is null) appearanceEntities ~= record;
            if (record.colored || componentOf!"materialComponent"(record) !is null)
                materialEntities ~= record;
        }
        if (refreshedEntities.length == 0)
            return;
        const ulong previous = associationRevision;
        refreshAssociations(refreshedEntities);
        if (associationRevision != previous)
        {
            refreshedEntities.length = sceneEntityList.length;
            refreshedEntities[] = sceneEntityList[];
            refreshAssociations(refreshedEntities);
        }
        foreach (record; refreshedEntities)
        {
            record.refreshed = resolveComponents(record);
            if (!record.refreshed)
                continue;
            record.refreshedState = record.live.state();
            record.refreshedLayout = record.componentLayout;
            record.refreshedAssociations = associationRevision;
            record.refreshedRelationships = record.live.relationshipRevision();
            SceneTransformComponent* transform = componentOf!"transformComponent"(record);
            record.refreshedAuthority = transform is null ? TransformAuthority.unknown
                : transformAuthority(transform.authority);
        }
        // Placements can replace a running clip or add a new one on this same tick.
        animatedEntities = animatedEntities[0 .. 0].assumeSafeAppend();
        foreach (record; sceneEntityList)
        {
            if (!record.defaultStarted && record.placed() && record.mountDefinition != uint.max)
            {
                auto mount = componentOf!"mountComponent"(record);
                if (mount !is null && mount.defaultAnimation.length)
                {
                    record.defaultStarted = true;
                    SceneFailure failure;
                    if (record.mountedAnimation is null &&
                        playMountedAnimation(record, mount.defaultAnimation, mount.loopAnimation, 1, failure) != SceneStatus.success)
                        reportEntityFailure(record.entity, failure);
                }
            }
            if (record.mountedAnimation !is null)
                animatedEntities ~= record;
        }
    }

    /// Binds the viewpoint of the camera chosen through `sceneCameraRelationship` in each instance whose
    /// choice, or its camera's placement, changed.
    private void bindCameras()
    {
        foreach (record; sceneEntityList)
        {
            if (!record.holdsInstance || !resolveComponents(record) ||
                (record.cameraAssociations == associationRevision &&
                    record.cameraRelationships == record.live.relationshipRevision()))
                continue;
            record.cameraAssociations = associationRevision;
            record.cameraRelationships = record.live.relationshipRevision();
            bindCamera(record);
        }
    }

    private void bindCamera(SceneEntity record)
    {
        const SceneFailure previousFailure = record.cameraFailure;
        record.cameraFailure = SceneFailure.init;
        Instance target = find(record.instance);
        CameraPlacement chosen;
        uint viewpoint = uint.max;
        EntityReference[] cameras = record.live.related(sceneCameraRelationship);
        if (cameras.length > 1)
            fail(record.cameraFailure, SceneStatus.unsupported,
                "more than one '" ~ sceneCameraRelationship ~ "' relationship");
        else if (cameras.length == 1 && target !is null)
        {
            chosen = cameraPlacement(cameras[0], target);
            if (chosen.instance.isValid())
                viewpoint = viewpointBeneath(target, followedEntity(cameras[0]).occurrence);
            if (viewpoint == uint.max)
            {
                fail(record.cameraFailure, SceneStatus.invalidNode, "camera entity " ~
                    cameras[0].entityIdentifier.to!string ~ (chosen.instance.isValid() ? " has no viewpoint"
                        : " is not placed in this entity's scene"));
                chosen = CameraPlacement.init;
            }
        }
        if (chosen != record.camera)
        {
            const double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            if (target !is null && record.camera.instance == target.handle &&
                cameraPlacement(record.camera.entity, target) == record.camera)
            {
                const uint previous = viewpointBeneath(target, followedEntity(record.camera.entity).occurrence);
                if (previous != uint.max)
                    cast(void) sulfur_scene_instance_bind(target.native,
                        sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_VIEWPOINT, previous, false, seconds);
            }
            if (viewpoint != uint.max)
            {
                const status = sulfur_scene_instance_bind(target.native,
                    sulfur_scene_bindable_kind.SULFUR_SCENE_BIND_VIEWPOINT, viewpoint, true, seconds);
                if (status != SULFUR_STATUS_SUCCESS)
                    fail(record.cameraFailure, SceneStatus.failed, "the camera cannot be bound: " ~ statusText(status));
            }
            record.camera = chosen;
        }
        if (record.cameraFailure.status != SceneStatus.success && record.cameraFailure != previousFailure)
            reportEntityFailure(record.entity, record.cameraFailure);
    }

    /// Where `camera` is placed in `target`, or a placement without an instance when it is not in it.
    private CameraPlacement cameraPlacement(EntityReference camera, Instance target)
    {
        SceneEntity placed = followedEntity(camera);
        return placed is null || !placed.placed() || placed.host != target.handle ? CameraPlacement.init
            : CameraPlacement(target.handle, camera, placed.mountDefinition, placed.mountScene, placed.node);
    }

    /// The first viewpoint authored at `root` or beneath it, or `uint.max`. The view that Sulfur gives a scene
    /// without a viewpoint, which frames all of it, is none.
    private static uint viewpointBeneath(Instance target, uint root)
    {
        auto asset = sulfur_scene_instance_get_asset(target.native);
        foreach (uint occurrence; 0 .. asset.node_count)
        {
            uint index = uint.max;
            sulfur_scene_camera* camera;
            if (!sulfur_scene_occurrence_exists(asset, occurrence) ||
                sulfur_scene_instance_get_associations(target.native, occurrence, null, &index, null) !=
                    SULFUR_STATUS_SUCCESS || index == uint.max ||
                sulfur_scene_instance_get_occurrence_camera(target.native, occurrence, &camera) !=
                    SULFUR_STATUS_SUCCESS || camera.frame_on_bind)
                continue;
            for (uint node = occurrence; node != uint.max; node = sulfur_scene_instance_parent(target.native, node))
                if (node == root)
                    return occurrence;
        }
        return uint.max;
    }

    /// Entities' own instances first, so the placements that depend on them find them.
    private void refreshAssociations(SceneEntity[] records)
    {
        foreach (record; records)
        {
            refreshInstance(record);
            refreshEnvironment(record);
        }
        refreshPlacements(records);
        foreach (record; records)
        {
            refreshVisibility(record);
            pushTransform(record);
        }
    }

    private static bool sameText(string a, string b)
    {
        return a is b || a == b;
    }

    private static TransformAuthority transformAuthority(string authority)
    {
        return authority == sceneAuthority ? TransformAuthority.scene
            : authority == gameplayAuthority ? TransformAuthority.gameplay
            : authority == physicsAuthority ? TransformAuthority.physics : TransformAuthority.unknown;
    }

    /// Whether refreshing the entity's associations would change nothing: its components, activation,
    /// host and the node that represents it are as they were when it was last refreshed. Entities that
    /// hold an environment, or that failed to be placed in an existing host, are always refreshed.
    private bool upToDate(SceneEntity record)
    {
        if (!record.refreshed || !resolveComponents(record) || record.componentLayout != record.refreshedLayout ||
            record.live.state() != record.refreshedState || record.environmentComponent !is null)
            return false;
        if (SceneInstanceComponent* component = record.instanceComponent)
        {
            if (!sameText(component.scene, record.scene) || component.unitMeters != record.convention.unitMeters ||
                SceneAxes(component.rightAxis, component.upAxis, component.frontAxis) != record.convention.axes)
                return false;
        }
        if (record.nodeComponent !is null || record.mountComponent !is null)
        {
            if (record.nodeComponent !is null && !sameText(record.nodeComponent.node, record.node))
                return false;
            if (record.mountComponent !is null && (!sameText(record.mountComponent.scene, record.mountScene) ||
                !sameText(record.mountComponent.parent, record.mountParent)))
                return false;
            if (record.placed())
            {
                if (sulfur_scene_instance_structure_revision(record.hostInstance.native) != record.structureRevision)
                    return false;
            }
            else if (record.awaitsHost ? record.refreshedAssociations != associationRevision ||
                    record.refreshedRelationships != record.live.relationshipRevision()
                : record.nodeComponent !is null || record.mountScene.length != 0)
                return false;
        }
        if (SceneTransformComponent* component = record.transformComponent)
        {
            if (transformAuthority(component.authority) != record.refreshedAuthority)
                return false;
            final switch (record.refreshedAuthority)
            {
                case TransformAuthority.unknown:
                    return false;
                case TransformAuthority.physics:
                    break;
                case TransformAuthority.gameplay:
                    if ((record.placed() || record.instance.isValid()) &&
                        (!record.transformCurrent || *component != record.transform))
                        return false;
                    break;
                case TransformAuthority.scene:
                    if (record.placed() && (record.reported.instance != record.host || *component != record.transform))
                        return false;
                    break;
            }
        }
        return true;
    }

    /// Reports evaluated transforms to the entities the scene drives. Unless an instance changed, only
    /// the entities refreshed in this frame can hold another transform than the one last reported.
    private void reportTransforms()
    {
        bool changed;
        foreach (record; domains)
        {
            foreach (instance; record.instances)
            {
                const ulong revision = sulfur_scene_instance_revision(instance.native);
                const ulong structureRevision = sulfur_scene_instance_structure_revision(instance.native);
                if (revision == instance.reportedRevision && structureRevision == instance.reportedStructureRevision)
                    continue;
                changed = true;
                if (!sulfur_scene_instance_is_evaluated(instance.native))
                    continue;
                instance.reportedRevision = revision;
                instance.reportedStructureRevision = structureRevision;
            }
        }
        foreach (record; changed ? sceneEntityList : refreshedEntities)
            pullTransform(record);
    }

    private void refreshEnvironment(SceneEntity record)
    {
        auto target = find(record.instance);
        if (target is null)
            return;
        auto component = componentOf!"environmentComponent"(record);
        auto previous = target.environment;
        if (component is null || !component.enabled)
        {
            if (previous !is null &&
                sulfur_scene_instance_set_environment(target.native, null) == SULFUR_STATUS_SUCCESS)
            {
                sulfur_image_destroy(previous.image);
                target.environment = null;
            }
            record.environmentFailure = SceneFailure.init;
            return;
        }
        if (previous !is null && previous.applied == *component)
        {
            record.environmentFailure = SceneFailure.init;
            return;
        }

        bool newSource = previous is null || previous.applied.texture != component.texture ||
            previous.applied.source != component.source;
        auto environment = newSource ? new InstanceEnvironment : previous;
        bool applied;
        scope (exit)
            if (newSource && !applied)
                sulfur_image_destroy(environment.image);
        sulfur_status status = SULFUR_STATUS_SUCCESS;
        if (newSource)
        {
            switch (component.source)
            {
                case "panorama": environment.source.type = SULFUR_ENVIRONMENT_PANORAMA; break;
                case "cubemap": environment.source.type = SULFUR_ENVIRONMENT_CUBEMAP; break;
                default: status = SULFUR_STATUS_INVALID_ARGUMENT; break;
            }
            ResourceHandle texture;
            if (status == SULFUR_STATUS_SUCCESS)
                status = context.resourceCache().acquireBytes(component.texture, texture);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                auto bytes = texture.bytes();
                status = sulfur_image_decode_memory(bytes.ptr, bytes.length, 16384, 64 * 1024 * 1024,
                    &environment.image);
                environment.source.image = environment.image;
            }
            if (status == SULFUR_STATUS_SUCCESS)
            {
                sulfur_image_layout layout;
                status = sulfur_image_get_layout(environment.image, &layout);
                uint faces = environment.source.type == SULFUR_ENVIRONMENT_CUBEMAP ? 6 : 1;
                if (status == SULFUR_STATUS_SUCCESS && (layout.faces != faces || layout.array))
                    status = SULFUR_STATUS_INVALID_ARGUMENT;
            }
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            auto native = sulfur_scene_environment_default(&environment.source);
            native.settings.background_visible = component.backgroundVisible;
            native.settings.include_ambient = component.includeAmbient;
            native.settings.intensity = component.intensity;
            native.settings.diffuse_intensity = component.diffuseIntensity;
            native.settings.specular_intensity = component.specularIntensity;
            native.settings.background_intensity = component.backgroundIntensity;
            native.exposure_ev = component.exposureEV;
            status = sulfur_quatf_to_mat3(sulfur_quatf(component.rotationX, component.rotationY,
                component.rotationZ, component.rotationW), &native.settings.orientation);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_scene_instance_set_environment(target.native, &native);
        }
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (record.environmentFailure.status == SceneStatus.success)
            {
                fail(record.environmentFailure, SceneStatus.invalidScene, statusText(status));
                record.environmentFailure.resource = component.texture;
                reportEntityFailure(record.entity, record.environmentFailure);
            }
            return;
        }
        applied = true;
        environment.applied = *component;
        target.environment = environment;
        if (newSource && previous !is null)
            sulfur_image_destroy(previous.image);
        record.environmentFailure = SceneFailure.init;
    }

    /// Colors the surfaces of the entities that hold a `SceneMaterialComponent`, and shows the shared
    /// materials again where one was removed. An instance is visited only when one of its colors, its
    /// hierarchy or its associations changed.
    private sulfur_status applyMaterials()
    {
        foreach (record; materialEntities)
        {
            SceneMaterialComponent* component = componentOf!"materialComponent"(record);
            if (component is null ? !record.colored : record.colored && *component is record.material)
                continue;
            record.colored = component !is null;
            record.material = component is null ? SceneMaterialComponent.init : *component;
            record.materialFailure = SceneFailure.init;
            if (record.colored && !validColor(record.material))
            {
                fail(record.materialFailure, SceneStatus.failed, "base color channels must be from 0 to 1");
                reportEntityFailure(record.entity, record.materialFailure);
            }
            uint occurrence;
            if (Instance target = representation(record, occurrence))
                target.materialsStale = true;
        }
        foreach (record; domains)
        {
            foreach (instance; record.instances)
            {
                if (!instance.materialsStale && instance.coloredSections.length == 0 && materialEntities.length == 0)
                    continue;
                const ulong structure = sulfur_scene_instance_structure_revision(instance.native);
                if (!instance.materialsStale && structure == instance.materialStructure &&
                    associationRevision == instance.materialAssociations)
                    continue;
                sulfur_status status = colorSections(instance);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
                instance.materialsStale = false;
                instance.materialStructure = structure;
                instance.materialAssociations = associationRevision;
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static bool validColor(const SceneMaterialComponent material)
    {
        foreach (channel; [material.baseColorRed, material.baseColorGreen, material.baseColorBlue])
            if (!(channel >= 0 && channel <= 1))
                return false;
        return true;
    }

    private sulfur_status colorSections(Instance instance)
    {
        foreach (entry; instance.coloredSections)
        {
            // The section is gone when the hierarchy changed.
            sulfur_status status = sulfur_scene_instance_set_occurrence_material(instance.native, entry.occurrence,
                entry.section, null);
            if (status != SULFUR_STATUS_SUCCESS && status != SULFUR_STATUS_INVALID_ARGUMENT)
                return status;
        }
        instance.coloredSections = null;
        if (materialEntities.length == 0)
            return SULFUR_STATUS_SUCCESS;
        SceneEntity owner;
        foreach (record; materialEntities)
            if (!record.placed() && record.instance == instance.handle)
                owner = record;
        sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(instance.native);
        foreach (uint occurrence; 0 .. asset.node_count)
        {
            if (!sulfur_scene_occurrence_exists(asset, occurrence))
                continue;
            sulfur_scene_mesh* mesh = sulfur_scene_node_mesh(instance.native, occurrence);
            if (mesh is null)
                continue;
            SceneEntity record = owner;
            for (uint node = occurrence; node != uint.max; node = sulfur_scene_instance_parent(instance.native, node))
            {
                if (auto placed = NodeKey(instance.handle.value, node) in placedNodes)
                {
                    record = followedEntity(*placed);
                    break;
                }
            }
            if (record is null || !record.colored || !validColor(record.material))
                continue;
            record.materialFailure = SceneFailure.init;
            auto color = record.material;
            float roughness = -1, metallic = -1;
            if (color.surface.length)
            {
                import std.json : parseJSON;
                import std.exception : enforce;
                try
                {
                    ResourceHandle bytes;
                    enforce(context.resourceCache().acquireBytes(color.surface, bytes) == SULFUR_STATUS_SUCCESS,
                        "Missing material " ~ color.surface);
                    scope (exit) bytes.release();
                    auto graph = parseJSON(cast(string) bytes.bytes());
                    auto rgb = graph["baseColor"].array;
                    enforce(rgb.length == 3, "Expected three base color channels");
                    color.baseColorRed = rgb[0].get!double;
                    color.baseColorGreen = rgb[1].get!double;
                    color.baseColorBlue = rgb[2].get!double;
                    roughness = cast(float) graph["roughness"].get!double;
                    metallic = cast(float) graph["metallic"].get!double;
                    enforce(validColor(color) && roughness >= 0 && roughness <= 1 && metallic >= 0 && metallic <= 1,
                        "Material values must be between 0 and 1");
                }
                catch (Exception ex)
                {
                    fail(record.materialFailure, SceneStatus.failed, ex.msg);
                    reportEntityFailure(record.entity, record.materialFailure);
                    continue;
                }
            }
            foreach (uint section; 0 .. mesh.geometry.section_count)
            {
                if (color.section >= 0 && section != color.section) continue;
                sulfur_status status = colorSection(instance.native, occurrence, section, color, roughness, metallic);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    fail(record.materialFailure, SceneStatus.failed, "a surface cannot be colored: " ~ statusText(status));
                    reportEntityFailure(record.entity, record.materialFailure);
                    break;
                }
                instance.coloredSections ~= OccurrenceSection(occurrence, section);
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }

    public static sulfur_status colorSection(sulfur_scene_instance* instance, uint occurrence, uint section,
        const SceneMaterialComponent color, float roughness, float metallic)
    {
        import std.math : pow;

        uint shared_;
        sulfur_mesh_material* current;
        sulfur_status status = sulfur_scene_instance_resolve_material(instance, occurrence, section, &shared_,
            &current);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        sulfur_mesh_material material = current is null ?
            sulfur_mesh_material_default(sulfur_shading_model.SULFUR_SHADING_PBR) : *current;
        float channel(double value)
        {
            if (material.color_encoding == SULFUR_COLOR_LINEAR)
                value = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4);
            return cast(float) value;
        }
        const base = sulfur_vec3f(channel(color.baseColorRed), channel(color.baseColorGreen),
            channel(color.baseColorBlue));
        if (material.unlit_emission_base)
            material.emissive = base;
        else
            material.diffuse = base;
        if (material.ambient_uses_diffuse)
            material.ambient = sulfur_vec3f(base.x * material.ambient_intensity, base.y * material.ambient_intensity,
                base.z * material.ambient_intensity);
        if (roughness >= 0)
        {
            material.shading = sulfur_shading_model.SULFUR_SHADING_PBR;
            material.pbr.roughness = roughness;
            material.pbr.metallic = metallic;
        }
        return sulfur_scene_instance_set_occurrence_material(instance, occurrence, section, &material);
    }

    /// Drops every association with an instance that is being destroyed. Placements wait for their
    /// host to have an instance again; an entity's own instance is not recreated until its component
    /// names another scene.
    private void forgetInstance(SceneInstanceHandle instance)
    {
        ++associationRevision;
        foreach (record; sceneEntityList)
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
                clearDetails(record);
                placedNodes.remove(NodeKey(instance.value, record.occurrence));
                record.host = SceneInstanceHandle.init;
                record.hostInstance = null;
                record.occurrence = uint.max;
                record.mountDefinition = uint.max;
                record.mountGroup = null;
                record.mountBatch = null;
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
        if (instance.pendingLoad !is null)
        {
            foreach (index, pending; pendingLoads)
            {
                if (pending is instance)
                {
                    pendingLoads = pendingLoads[0 .. index] ~ pendingLoads[index + 1 .. $];
                    break;
                }
            }
            sulfur_scene_document_load_cancel(instance.pendingLoad);
            sulfur_scene_document_load_destroy(instance.pendingLoad);
            instance.pendingLoad = null;
        }
        forgetInstance(instance.handle);
        foreach (key; particleEmitters.keys)
            if (particleEmitters[key].host == instance.handle)
                particleEmitters.remove(key);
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
        if (instance.environment !is null)
            sulfur_image_destroy(instance.environment.image);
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
        {
            release(instance);
            instancesByHandle.remove(instance.handle.value);
        }
        record.instances = null;
    }

    /// The domain's instances go first, with everything placed in them, so nothing is taken out of an
    /// instance that is about to be destroyed.
    private void releaseDomain(ulong domainIdentifier)
    {
        foreach (index, record; domains)
        {
            if (record.domain.id() == domainIdentifier)
            {
                releaseInstances(record);
                domains = domains[0 .. index] ~ domains[index + 1 .. $];
                break;
            }
        }
        foreach (key; sceneEntities.keys)
            if (key.domain == domainIdentifier)
                forgetEntity(key);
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

    private static extern(C) sulfur_status checkDocumentReadiness(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            return (cast(SulfurSceneModule) user).serviceDocumentState(runtime, true);
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    private sulfur_status serviceDocumentState(sulfur_runtime* runtime, bool beforeEvaluation)
    {
        bool render;
        double nextWake = double.infinity;
        bool schedule = context.executionMode() == EngineExecutionMode.eventDriven;
        foreach (record; domains)
        {
            double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            double timeScale = record.domain.timeScale();
            bool advancesAutomatically = schedule && timeScale > 0 &&
                record.domain.state() == DomainLifecycleState.running &&
                record.domain.stepMode() != DomainStepMode.manual;
            foreach (instance; record.instances)
            {
                sulfur_scene_document_runtime_state state;
                auto status = sulfur_scene_document_runtime_get_state(instance.behavior, documentSamplePeriod, &state);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
                if (beforeEvaluation)
                {
                    status = updateDocumentAudio(instance, state.has_audio);
                    if (status != SULFUR_STATUS_SUCCESS)
                        return status;
                }
                double deadline = instance.pendingLoad is null ?
                    min(state.evaluation_deadline, state.load_deadline) : state.evaluation_deadline;
                render |= deadline <= seconds;
                render |= beforeEvaluation && instance.pendingLoad !is null &&
                    sulfur_scene_document_load_poll(instance.pendingLoad, null);
                if (advancesAutomatically && deadline > seconds)
                    nextWake = min(nextWake, (deadline - seconds) / timeScale);
            }
        }
        foreach (record; sceneEntityList)
        {
            render |= record.mountedAnimation !is null && record.mountedAnimation.advances();
        }
        if (deadlineTimerActive)
        {
            cast(void) sulfur_event_loop_cancel_timer(context.eventLoop(), deadlineTimer);
            deadlineTimerActive = false;
        }
        if (nextWake < ulong.max / 1e9)
        {
            ulong delay = nextWake < 1e-9 ? 1 : cast(ulong) (nextWake * 1e9);
            auto status = sulfur_event_loop_after(context.eventLoop(), delay, &documentDeadline,
                cast(void*) this, &deadlineTimer);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            deadlineTimerActive = true;
        }
        return beforeEvaluation && render && context.renderOnDemand() ?
            sulfur_runtime_request_render(runtime) : SULFUR_STATUS_SUCCESS;
    }

    private static extern(C) void documentDeadline(void* user)
    {
        auto self = cast(SulfurSceneModule) user;
        self.deadlineTimerActive = false;
    }

    private static extern(C) sulfur_status evaluateInstances(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurSceneModule self = cast(SulfurSceneModule) user;
            self.refreshAssociations();
            auto appearance = self.applyAppearance();
            if (appearance != SULFUR_STATUS_SUCCESS) return appearance;
            self.bindCameras();
            sulfur_status colored = self.applyMaterials();
            if (colored != SULFUR_STATUS_SUCCESS)
                return colored;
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
            sulfur_status loaded = self.serviceDeferredLoads(runtime);
            if (loaded != SULFUR_STATUS_SUCCESS)
                return loaded;
            sulfur_status animated = self.applyMountedAnimations();
            if (animated != SULFUR_STATUS_SUCCESS)
                return animated;
            self.applyMeshSettings();
            self.reportTransforms();
            sulfur_status particles = self.advanceParticles();
            if (particles != SULFUR_STATUS_SUCCESS)
                return particles;
            if (self.context.executionMode() == EngineExecutionMode.eventDriven)
                return self.serviceDocumentState(runtime, false);
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    private sulfur_status serviceDeferredLoads(sulfur_runtime* runtime)
    {
        size_t completed;
        scope (exit) pendingLoads = pendingLoads[completed .. $];
        foreach (instance; pendingLoads)
        {
            if (!sulfur_scene_document_load_poll(instance.pendingLoad, null))
                break;
            double seconds = instance.domain.elapsedSimulationNanoseconds() / 1e9;
            sulfur_status status = sulfur_scene_document_runtime_complete_load(instance.behavior,
                instance.pendingLoad, seconds);
            sulfur_scene_document_load_destroy(instance.pendingLoad);
            instance.pendingLoad = null;
            ++completed;
            auto document = cast(CachedSceneDocument) instance.scene.object();
            foreach (dependency; document.takeDependencies())
            {
                ResourceHandle input;
                auto recorded = context.resourceCache().acquireBytes(dependency, input);
                if (recorded == SULFUR_STATUS_SUCCESS)
                    recorded = instance.scene.dependOn(input);
                if (recorded != SULFUR_STATUS_SUCCESS)
                    stderr.writeln(sulfurSceneModuleIdentifier, ": tracking '", dependency, "': ",
                        statusText(recorded), ".");
            }
            if (status != SULFUR_STATUS_SUCCESS && status != SULFUR_STATUS_RESOURCE_BUSY)
                stderr.writeln(sulfurSceneModuleIdentifier, ": deferred resource in '", instance.resource,
                    "': ", statusText(status), ".");
        }

        foreach (record; domains)
        {
            double seconds = record.domain.elapsedSimulationNanoseconds() / 1e9;
            foreach (instance; record.instances)
            {
                if (instance.pendingLoad !is null)
                    continue;
                sulfur_scene_document_load* request;
                sulfur_status status = sulfur_scene_document_runtime_take_load(instance.behavior, seconds, &request);
                if (status != SULFUR_STATUS_SUCCESS)
                    return status;
                if (request is null)
                    continue;
                status = sulfur_scene_document_load_submit_notify(request, &notifyDeferredLoad, runtime);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    sulfur_scene_document_load_cancel(request);
                    cast(void) sulfur_scene_document_runtime_complete_load(instance.behavior, request, seconds);
                    sulfur_scene_document_load_destroy(request);
                    return status;
                }
                instance.pendingLoad = request;
                pendingLoads ~= instance;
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

    private static extern(C) void notifyDeferredLoad(void* user)
    {
        cast(void) sulfur_runtime_request_render(cast(sulfur_runtime*) user);
    }

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return sulfurSceneModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreRelationshipsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        settlePlacements();
        foreach (domRec; domains)
        {
            if (domRec is null || domRec.domain is null) continue;
            string domName = domRec.domain.identifier();
            if (!context.permitsDomain(domName)) continue;

            if (domRec.convention.isSpecified() || domRec.convention.unitMeters > 0)
            {
                entries ~= PersistenceEntry(participantIdentifier(),
                    "scene_domain:" ~ domName,
                    persistenceSchemaVersion(), false, propMap([
                        PropertyMapEntry("domain", propString(domName)),
                        PropertyMapEntry("rightAxis", propInt(cast(long) domRec.convention.axes.right)),
                        PropertyMapEntry("upAxis", propInt(cast(long) domRec.convention.axes.up)),
                        PropertyMapEntry("frontAxis", propInt(cast(long) domRec.convention.axes.front)),
                        PropertyMapEntry("unitMeters", propFloat(domRec.convention.unitMeters)),
                    ]));
            }

            foreach (inst; domRec.instances)
            {
                if (inst is null || inst.native is null) continue;
                // Record standalone (non-entity-owned) instances; entity instances restore via SceneInstanceComponent.
                bool entityOwned = false;
                foreach (se; sceneEntities.byValue)
                {
                    if (se !is null && se.instance == inst.handle)
                    {
                        entityOwned = true;
                        break;
                    }
                }
                context.recordRequiredResource(inst.resource);
                if (!entityOwned)
                {
                    sulfur_mat4d rootMat;
                    sulfur_vec3d t = sulfur_vec3d(0, 0, 0);
                    sulfur_quatd r = sulfur_quatd(0, 0, 0, 1);
                    sulfur_vec3d s = sulfur_vec3d(1, 1, 1);
                    if (sulfur_scene_instance_get_root_f64(inst.native, &rootMat) == SULFUR_STATUS_SUCCESS)
                    {
                        cast(void) sulfur_transform_decompose_trs_f64(rootMat, &t, &r, &s);
                    }
                    entries ~= PersistenceEntry(participantIdentifier(),
                        "scene_instance:" ~ domName ~ ":" ~ inst.handle.value.to!string,
                        persistenceSchemaVersion(), false, propMap([
                            PropertyMapEntry("domain", propString(domName)),
                            PropertyMapEntry("handle", propUint(inst.handle.value)),
                            PropertyMapEntry("resource", propString(inst.resource)),
                            PropertyMapEntry("audioEnabled", propBool(inst.audioEnabled)),
                            PropertyMapEntry("tx", propFloat(t.x)),
                            PropertyMapEntry("ty", propFloat(t.y)),
                            PropertyMapEntry("tz", propFloat(t.z)),
                            PropertyMapEntry("rx", propFloat(r.x)),
                            PropertyMapEntry("ry", propFloat(r.y)),
                            PropertyMapEntry("rz", propFloat(r.z)),
                            PropertyMapEntry("rw", propFloat(r.w)),
                            PropertyMapEntry("sx", propFloat(s.x)),
                            PropertyMapEntry("sy", propFloat(s.y)),
                            PropertyMapEntry("sz", propFloat(s.z)),
                        ]));
                }
            }
        }

        foreach (ekey, se; sceneEntities)
        {
            if (se is null || se.domain is null) continue;
            string domName = se.domain.identifier();
            if (!context.permitsDomain(domName)) continue;
            Entity ent;
            if (!se.domain.entities().lookup(ekey.entity, ent) || !context.permitsEntity(ent))
                continue;

            bool hasAnim = false;
            string animName;
            bool animLoop = false;
            double animTime = 0.0;
            double animSpeed = 1;
            float animWeight = 1.0f;
            bool animPaused = false;

            if (se.mountedAnimation !is null && se.mountedAnimation.clip !is null)
            {
                hasAnim = true;
                animName = se.mountedAnimation.clip.name is null
                    ? se.animationName : se.mountedAnimation.clip.name.fromStringz.idup;
                animLoop = se.mountedAnimation.playback.loop;
                animTime = se.mountedAnimation.playback.time;
                animSpeed = se.mountedAnimation.playback.speed;
                animPaused = se.mountedAnimation.playback.paused;
            }
            else if (se.animation != noDocumentAnimation && se.animationInstance.isValid())
            {
                Instance inst = find(se.animationInstance);
                if (inst !is null && inst.behavior !is null)
                {
                    sulfur_animation_playback pb;
                    float w = 1.0f;
                    if (sulfur_scene_document_runtime_get_animation(inst.behavior, se.animation, &pb, &w) ==
                        SULFUR_STATUS_SUCCESS)
                    {
                        hasAnim = true;
                        animLoop = pb.loop;
                        animTime = pb.time;
                        animSpeed = pb.speed;
                        animWeight = w;
                        animPaused = pb.paused;
                        sulfur_scene_asset* asset = sulfur_scene_instance_get_asset(inst.native);
                        if (asset !is null && se.animation < asset.clip_count &&
                            asset.clips[se.animation].name !is null)
                        {
                            animName = asset.clips[se.animation].name.fromStringz.idup;
                        }
                        else
                        {
                            animName = se.animationName;
                        }
                    }
                }
            }

            if (!hasAnim && !se.lightColor.applied) continue;

            entries ~= PersistenceEntry(participantIdentifier(),
                "scene_entity:" ~ domName ~ ":" ~ ekey.entity.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("domain", propString(domName)),
                    PropertyMapEntry("entityId", propUint(ekey.entity)),
                    PropertyMapEntry("hasAnimation", propBool(hasAnim)),
                    PropertyMapEntry("animationName", propString(animName)),
                    PropertyMapEntry("animationLoop", propBool(animLoop)),
                    PropertyMapEntry("animationTime", propFloat(animTime)),
                    PropertyMapEntry("animationSpeed", propFloat(animSpeed)),
                    PropertyMapEntry("animationWeight", propFloat(animWeight)),
                    PropertyMapEntry("animationPaused", propBool(animPaused)),
                    PropertyMapEntry("hasLightColor", propBool(se.lightColor.applied)),
                    PropertyMapEntry("lightR", propFloat(se.lightColor.red)),
                    PropertyMapEntry("lightG", propFloat(se.lightColor.green)),
                    PropertyMapEntry("lightB", propFloat(se.lightColor.blue)),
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
            if (entry.payload.kind != PropertyValueKind.map ||
                propMapString(entry.payload, "domain").length == 0)
            {
                error = "Malformed scene persistence entry '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        pendingEntityRestores = null;
        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            string domName = propMapString(entry.payload, "domain");
            if (entry.recordKey.length > 13 && entry.recordKey[0 .. 13] == "scene_domain:")
            {
                SceneConvention conv;
                conv.axes.right = cast(SceneAxis) propMapInt(entry.payload, "rightAxis", 0);
                conv.axes.up = cast(SceneAxis) propMapInt(entry.payload, "upAxis", 0);
                conv.axes.front = cast(SceneAxis) propMapInt(entry.payload, "frontAxis", 0);
                conv.unitMeters = propMapFloat(entry.payload, "unitMeters", 0.0);
                SceneFailure failure;
                cast(void) setDomainConvention(domName, conv, failure);
            }
            else if (entry.recordKey.length > 15 && entry.recordKey[0 .. 15] == "scene_instance:")
            {
                string res = propMapString(entry.payload, "resource");
                if (res.length == 0) continue;
                SceneInstanceHandle instHandle;
                SceneFailure failure;
                if (createInstance(domName, res, instHandle, failure) == SceneStatus.success)
                {
                    cast(void) setDocumentAudioEnabled(instHandle,
                        propMapBool(entry.payload, "audioEnabled", true), failure);
                    if (auto inst = find(instHandle))
                    {
                        if (inst.native !is null)
                        {
                            sulfur_mat4d rotMat;
                            if (sulfur_transform_from_quat_f64(sulfur_quatd(
                                    propMapFloat(entry.payload, "rx", 0),
                                    propMapFloat(entry.payload, "ry", 0),
                                    propMapFloat(entry.payload, "rz", 0),
                                    propMapFloat(entry.payload, "rw", 1)), &rotMat) == SULFUR_STATUS_SUCCESS)
                            {
                                sulfur_mat4d rootMat = sulfur_transform_compose_f64(
                                    sulfur_transform_translation_f64(sulfur_vec3d(
                                        propMapFloat(entry.payload, "tx", 0),
                                        propMapFloat(entry.payload, "ty", 0),
                                        propMapFloat(entry.payload, "tz", 0))),
                                    sulfur_transform_compose_f64(rotMat, sulfur_transform_scale_f64(sulfur_vec3d(
                                        propMapFloat(entry.payload, "sx", 1),
                                        propMapFloat(entry.payload, "sy", 1),
                                        propMapFloat(entry.payload, "sz", 1)))));
                                cast(void) sulfur_scene_instance_set_root_f64(inst.native, rootMat);
                            }
                        }
                    }
                }
            }
            else if (entry.recordKey.length > 13 && entry.recordKey[0 .. 13] == "scene_entity:")
            {
                PendingEntitySceneRestore pr;
                pr.domain = domName;
                pr.entityId = propMapUint(entry.payload, "entityId", 0);
                pr.hasAnimation = propMapBool(entry.payload, "hasAnimation", false);
                pr.animationName = propMapString(entry.payload, "animationName");
                pr.animationLoop = propMapBool(entry.payload, "animationLoop", false);
                pr.animationTime = propMapFloat(entry.payload, "animationTime", 0.0);
                pr.animationSpeed = propMapFloat(entry.payload, "animationSpeed", 1.0);
                pr.animationWeight = cast(float) propMapFloat(entry.payload, "animationWeight", 1.0);
                pr.animationPaused = propMapBool(entry.payload, "animationPaused", false);
                pr.lightColor = LightColorOverride(
                    propMapBool(entry.payload, "hasLightColor", false),
                    cast(float) propMapFloat(entry.payload, "lightR", 1.0),
                    cast(float) propMapFloat(entry.payload, "lightG", 1.0),
                    cast(float) propMapFloat(entry.payload, "lightB", 1.0));
                pendingEntityRestores ~= pr;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        refreshAssociations();
        foreach (ref pr; pendingEntityRestores)
        {
            EntityReference liveRef;
            if (!context.resolveEntityReference(PersistentEntityId(pr.domain, pr.entityId), liveRef))
                continue;
            SceneFailure failure;
            if (pr.hasAnimation && pr.animationName.length != 0)
            {
                if (playAnimation(liveRef, pr.animationName, pr.animationLoop, failure, pr.animationSpeed) ==
                    SceneStatus.success)
                {
                    if (auto se = sceneEntity(liveRef))
                    {
                        se.animationName = pr.animationName;
                        se.animationLoop = pr.animationLoop;
                        if (se.mountedAnimation !is null)
                        {
                            se.mountedAnimation.playback.time = pr.animationTime;
                            se.mountedAnimation.playback.paused = pr.animationPaused;
                        }
                        else if (se.animation != noDocumentAnimation && se.animationInstance.isValid())
                        {
                            if (auto inst = find(se.animationInstance))
                            {
                                if (inst.behavior !is null)
                                {
                                    sulfur_animation_playback pb;
                                    float existingW;
                                    if (sulfur_scene_document_runtime_get_animation(inst.behavior,
                                            se.animation, &pb, &existingW) == SULFUR_STATUS_SUCCESS)
                                    {
                                        pb.time = pr.animationTime;
                                        pb.paused = pr.animationPaused;
                                        pb.loop = pr.animationLoop;
                                        cast(void) sulfur_scene_document_runtime_set_animation(
                                            inst.behavior, se.animation, &pb, pr.animationWeight);
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if (pr.lightColor.applied)
            {
                cast(void) setLightColor(liveRef, pr.lightColor.red, pr.lightColor.green,
                    pr.lightColor.blue, failure);
            }
        }
        pendingEntityRestores = null;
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
        pendingEntityRestores = null;
    }
}

private string findSceneScriptWorker()
{
    enum worker = "sulfur-embed-javascript-worker";
    enum sdk = "+sulfur_release_repository+sulfur_sdk";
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
