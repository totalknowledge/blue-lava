// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.shader.script : ScriptShaderApi;
import bluelava.core.component : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : EntityReference, PersistentEntityId;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeRegistrationStatus, componentIdentifierOf;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.modules.graphics.api : GraphicsCapability, GraphicsDrawBufferBinding, GraphicsBufferUsage, GraphicsTextureHandle;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, sulfurGraphicsModuleIdentifier;
import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode, sceneCapability;
import bluelava.modules.scene.entity_api : SceneEntityAssociation;
import bluelava.modules.shader.api;
import bluelava.modules.shader.entity_api;
import bluelava.modules.shader.resource;
import bluelava.modules.shader.sulfur_api;
import bluelava.sulfur.native;
import core.memory : GC;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurShaderModuleIdentifier = "bluelava.shader.sulfur";

/// Runtime prepare-phase priority at which entity shader associations follow component edits:
/// after scene instances are evaluated (-100) and before scene presentations prepare their
/// renderers (-150), so the programs and parameters an entity holds are current when it is drawn.
enum int shaderAssociationPriority = -120;

/// The `bluelava.shader` provider for Sulfur rendering. It reads shader definitions and their
/// precompiled SPIR-V through the context's resource providers, subject to its content trust, and
/// shares them through the resource cache: definitions with their parameter declarations
/// (`ShaderProgramLibrary`) and the Sulfur shaders created from them on the graphics module's
/// context (`sulfurGraphicsShaderResourceClass`). It keeps the programs and parameter values that
/// entities hold through `ShaderMaterialComponent`, followed through Core's component lifecycle
/// events, and reports them as scene shader bindings, which the Sulfur scene presentation applies
/// to its renderers through `sulfur_graphics_scene_renderer_set_occurrence_shader`. Pipelines,
/// descriptor sets and shader execution stay in Sulfur.
final class SulfurShaderModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, ShaderEntityAssociation,
    SulfurShaderAccess, GraphicsShaderWorkloads, PersistenceParticipant
{
    private struct PendingEntityShaderRestore
    {
        string domain;
        ulong entityId;
        immutable(ubyte)[] parameterBytes;
    }
    private static struct EntityKey
    {
        ulong domain;
        ulong entity;
    }

    private static final class ShaderEntity
    {
        Domain domain;
        EntityReference entity;
        string shader;
        int section = -1;
        ShaderProgramHandle program;
        ShaderParameterBlock parameters;
        GraphicsTextureHandle[graphicsShaderTextureLimit] textures;
        ShaderFailure failure;
    }

    private static final class GraphicsCompute
    {
        sulfur_graphics_shader* native;
        ShaderProgramHandle program;
        ShaderParameterBlock parameters;
    }

    private EngineContext context;
    private ShaderProgramLibrary library;
    private SulfurGraphicsShaderLoader graphicsShaders;
    private ShaderEntity[EntityKey] shaderEntities;
    private GraphicsCompute[ulong] graphicsCompute;
    private ulong nextCompute = 1;
    private sulfur_event_subscription componentSubscription;
    private bool componentSubscribed;
    private sulfur_runtime_hook associationHook;
    private bool associationHookAdded;
    private PendingEntityShaderRestore[] pendingEntityRestores;

    private this(EngineContext context, ShaderProgramLibrary library, SulfurGraphicsShaderLoader graphicsShaders)
    {
        this.context = context;
        this.library = library;
        this.graphicsShaders = graphicsShaders;
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        auto api = new ScriptShaderApi(context, this, null);
        return ScriptBindings(api.functions() ~ api.parameterElementFunctions());
    }

    bool initializeModule()
    {
        if (context is null || context.resourceCache() is null)
            return false;
        auto graphics = cast(SulfurGraphicsAccess) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        if (graphics is null)
            return false;
        graphicsShaders.graphics = graphics;
        if (!library.registered() && library.register(context.resourceCache()) != SULFUR_STATUS_SUCCESS)
            return false;
        if (!graphicsShaders.registered() && graphicsShaders.register(context.resourceCache()) != SULFUR_STATUS_SUCCESS)
            return false;
        if (context.types().register!ShaderMaterialComponent(sulfurShaderModuleIdentifier) !=
            TypeRegistrationStatus.success)
            return false;
        if (context.registerEvent(&componentLifecycleEventType, 0, &followComponentEvent, cast(void*) this,
            &componentSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        componentSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_PREPARE, shaderAssociationPriority, &refreshAssociations,
            cast(void*) this, &associationHook) != SULFUR_STATUS_SUCCESS)
            return false;
        associationHookAdded = true;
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

    /// Releases every program entities hold. The programs stay in the resource cache until it releases them.
    void shutdownModule()
    {
        if (associationHookAdded)
        {
            cast(void) context.removeRuntimeHook(associationHook);
            associationHookAdded = false;
        }
        if (componentSubscribed)
        {
            cast(void) context.unregisterEvent(componentSubscription);
            componentSubscribed = false;
        }
        foreach (record; shaderEntities.byValue)
            releaseMaterial(record);
        shaderEntities = null;
        foreach (handle; graphicsCompute.keys)
        {
            if (!destroyGraphicsCompute(GraphicsShaderHandle(handle)))
                stderr.writeln(sulfurShaderModuleIdentifier, ": could not release graphics compute workload ", handle);
        }
        graphicsShaders.retireAll();
    }

    void destroyModule()
    {
    }

    ShaderStatus acquireGraphicsShader(string identifier, out SulfurGraphicsShaderHandle shader,
        out ShaderFailure failure)
    {
        return graphicsShaders.acquire(identifier, shader, failure);
    }

    ShaderStatus createBoundGraphicsShader(ref SulfurGraphicsShaderHandle shader,
        const(GraphicsDrawBufferBinding)[] bindings, out sulfur_graphics_shader* bound,
        out ShaderFailure failure)
    {
        return graphicsShaders.createBound(shader, bindings, bound, failure);
    }

    ShaderStatus createGraphicsCompute(string identifier, const(GraphicsShaderImage)[] images,
        out GraphicsShaderHandle handle, out ShaderFailure failure)
    {
        auto workload = new GraphicsCompute;
        auto status = library.acquire(identifier, workload.program, failure);
        if (status != ShaderStatus.success)
            return status;
        scope (exit)
        {
            if (handle.value == 0)
                workload.program.release();
        }
        auto definition = workload.program.definition();
        if (definition.kind != ShaderKind.compute || images.length > graphicsShaderTextureLimit ||
            definition.compute.bindings.length > uint.max)
            return fail(failure, ShaderStatus.invalidDefinition, "invalid graphics compute shader layout");
        sulfur_graphics_shader_buffer_layout[] buffers;
        foreach (ref binding; definition.compute.bindings)
        {
            auto usage = binding.kind == ShaderBindingKind.uniformBuffer ? SULFUR_BUFFER_UNIFORM : SULFUR_BUFFER_STORAGE;
            buffers ~= sulfur_graphics_shader_buffer_layout(binding.binding, usage, graphicsAccess(binding.access));
        }
        sulfur_graphics_shader_image_layout[] textures;
        foreach (ref image; images)
        {
            auto access = graphicsAccess(image.access);
            if (access == 0 || (access != SULFUR_GRAPHICS_SHADER_READ && !image.writable))
                return fail(failure, ShaderStatus.invalidDefinition, "invalid graphics compute image access");
            textures ~= sulfur_graphics_shader_image_layout(image.binding, access, image.writable);
        }
        auto stage = definition.stage(ShaderStage.compute);
        auto code = workload.program.stageCode(0);
        sulfur_graphics_compute_shader_description description;
        description.shader = sulfur_graphics_spirv(code.ptr, code.length, stage.entryPoint.toStringz);
        description.buffers = buffers.ptr;
        description.buffer_count = cast(uint) buffers.length;
        description.images = textures.ptr;
        description.image_count = cast(uint) textures.length;
        description.workgroup_size = definition.compute.localSize;
        description.push_constant_size = definition.parameterBlockSize;
        description.shared_memory_bytes = definition.compute.sharedMemoryBytes;
        foreach (feature; definition.compute.requiredFeatures)
        {
            bool found;
            static foreach (field; __traits(allMembers, sulfur_compute_capabilities))
            {
                if (feature == field)
                {
                    __traits(getMember, description.requirements, field) = true;
                    found = true;
                }
            }
            if (!found)
                return fail(failure, ShaderStatus.invalidDefinition, "unknown compute feature '" ~ feature ~ "'");
        }
        auto nativeStatus = sulfur_graphics_compute_shader_create(graphicsShaders.graphics.nativeGraphics(),
            &description, &workload.native);
        if (nativeStatus != SULFUR_STATUS_SUCCESS)
            return fail(failure, ShaderStatus.failed, statusText(nativeStatus));
        workload.parameters = ShaderParameterBlock(*definition);
        handle = GraphicsShaderHandle(nextCompute++);
        graphicsCompute[handle.value] = workload;
        return ShaderStatus.success;
    }

    ShaderStatus setGraphicsComputeParameter(GraphicsShaderHandle handle, string name, const(double)[] values,
        out ShaderFailure failure)
    {
        auto workload = handle.value in graphicsCompute;
        if (workload is null)
            return fail(failure, ShaderStatus.resourceUnavailable, "unknown graphics compute workload");
        return (*workload).parameters.set(*(*workload).program.definition(), name, values, failure);
    }

    ShaderStatus dispatchGraphicsCompute(GraphicsShaderHandle handle, uint[3] workgroups,
        const(GraphicsShaderBufferBinding)[] buffers, const(GraphicsShaderTextureBinding)[] textures,
        out ShaderFailure failure)
    {
        const GraphicsComputeStage[1] stages = [GraphicsComputeStage(handle, workgroups, buffers, textures)];
        return dispatchGraphicsComputeBatch(stages[], failure);
    }

    ShaderStatus dispatchGraphicsComputeBatch(const(GraphicsComputeStage)[] stages, out ShaderFailure failure)
    {
        if (stages.length == 0)
            return fail(failure, ShaderStatus.invalidDefinition, "the batch needs at least one stage");
        auto nativeStages = new sulfur_graphics_compute_stage[stages.length];
        foreach (index, ref stage; stages)
        {
            const status = describeComputeStage(stage, nativeStages[index], failure);
            if (status != ShaderStatus.success)
            {
                if (stages.length > 1)
                    failure.subject = "stage " ~ index.to!string;
                return status;
            }
            nativeStages[index].dependencies = index == 0 ? SULFUR_COMPUTE_DEPENDENCY_NONE
                : SULFUR_COMPUTE_DEPENDENCY_ALL;
        }
        const status = sulfur_graphics_shader_dispatch_compute_batch(graphicsShaders.graphics.nativeGraphics(),
            nativeStages.ptr, nativeStages.length);
        return status == SULFUR_STATUS_SUCCESS ? ShaderStatus.success : fail(failure, ShaderStatus.failed, statusText(status));
    }

    private ShaderStatus describeComputeStage(ref const GraphicsComputeStage stage,
        out sulfur_graphics_compute_stage native, out ShaderFailure failure)
    {
        const buffers = stage.buffers;
        const textures = stage.textures;
        auto found = stage.workload.value in graphicsCompute;
        if (found is null)
            return fail(failure, ShaderStatus.resourceUnavailable, "unknown graphics compute workload");
        auto workload = *found;
        if (buffers.length != workload.program.definition().compute.bindings.length ||
            textures.length > graphicsShaderTextureLimit)
            return fail(failure, ShaderStatus.invalidDefinition, "invalid graphics compute bindings");
        sulfur_graphics_shader_buffer_binding[] nativeBuffers;
        foreach (ref binding; buffers)
        {
            auto buffer = graphicsShaders.graphics.nativeBuffer(binding.buffer);
            if (buffer is null)
                return fail(failure, ShaderStatus.resourceUnavailable, "unknown graphics buffer");
            ulong size = binding.size;
            if (size == 0)
            {
                sulfur_buffer_information info;
                if (sulfur_buffer_get_information(buffer, &info) != SULFUR_STATUS_SUCCESS || binding.offset >= info.size)
                    return fail(failure, ShaderStatus.invalidDefinition, "graphics buffer range is empty");
                size = info.size - binding.offset;
            }
            auto layout = workload.program.definition().compute.bindings;
            import std.algorithm.searching : find;
            auto match = layout.find!(declared => declared.binding == binding.binding);
            if (match.length == 0)
                return fail(failure, ShaderStatus.invalidDefinition, "the shader does not declare this buffer binding");
            auto usage = match[0].kind == ShaderBindingKind.uniformBuffer ? SULFUR_BUFFER_UNIFORM : SULFUR_BUFFER_STORAGE;
            nativeBuffers ~= sulfur_graphics_shader_buffer_binding(binding.binding, buffer, binding.offset, size, usage);
        }
        sulfur_graphics_shader_image_binding[] nativeTextures;
        foreach (ref binding; textures)
        {
            auto texture = graphicsShaders.graphics.nativeTexture(binding.texture);
            if (texture is null)
                return fail(failure, ShaderStatus.resourceUnavailable, "unknown graphics texture");
            nativeTextures ~= sulfur_graphics_shader_image_binding(binding.binding, texture, SULFUR_GRAPHICS_FILTER_LINEAR);
        }
        auto parameters = workload.parameters.bytes();
        native.shader = workload.native;
        native.dispatch = sulfur_graphics_shader_dispatch(nativeBuffers.ptr,
            cast(uint) nativeBuffers.length, nativeTextures.ptr, cast(uint) nativeTextures.length, stage.workgroups,
            parameters.ptr, cast(uint) parameters.length);
        return ShaderStatus.success;
    }

    ShaderStatus waitGraphicsCompute(GraphicsShaderHandle handle, out ShaderFailure failure)
    {
        auto workload = handle.value in graphicsCompute;
        if (workload is null)
            return fail(failure, ShaderStatus.resourceUnavailable, "unknown graphics compute workload");
        auto status = sulfur_graphics_shader_wait((*workload).native);
        return status == SULFUR_STATUS_SUCCESS ? ShaderStatus.success : fail(failure, ShaderStatus.failed, statusText(status));
    }

    bool destroyGraphicsCompute(GraphicsShaderHandle handle)
    {
        auto workload = handle.value in graphicsCompute;
        if (workload is null)
            return false;
        auto status = sulfur_graphics_shader_destroy((*workload).native);
        (*workload).program.release();
        graphicsCompute.remove(handle.value);
        return status == SULFUR_STATUS_SUCCESS;
    }

    private static sulfur_graphics_shader_access graphicsAccess(ShaderBindingAccess access)
    {
        switch (access)
        {
            case ShaderBindingAccess.read: return SULFUR_GRAPHICS_SHADER_READ;
            case ShaderBindingAccess.write: return SULFUR_GRAPHICS_SHADER_WRITE;
            case ShaderBindingAccess.readWrite: return SULFUR_GRAPHICS_SHADER_READ_WRITE;
            default: return cast(sulfur_graphics_shader_access) 0;
        }
    }

    SceneShaderBinding[] sceneShaderBindings(SceneInstanceHandle instance)
    {
        auto scenes = cast(SceneEntityAssociation) context.modules().capabilityProvider(sceneCapability);
        if (scenes is null || !instance.isValid())
            return null;
        SceneShaderBinding[] bindings;
        foreach (record; shaderEntities.byValue)
        {
            refresh(record);
            if (!record.program.isValid())
                continue;
            SceneShaderBinding binding;
            SceneInstanceHandle host;
            if (scenes.entityNode(record.entity, host, binding.node) && host == instance)
                binding.wholeInstance = false;
            else if (scenes.entityInstance(record.entity) == instance)
                binding.wholeInstance = true;
            else
                continue;
            binding.entity = record.entity;
            binding.shader = record.shader;
            binding.section = record.section;
            sulfur_graphics_shader_inputs inputs;
            applyShaderParameters(record.parameters, inputs);
            binding.parameters = inputs.parameters;
            binding.textures = record.textures;
            bindings ~= binding;
        }
        return bindings;
    }

    string entityShader(EntityReference entity)
    {
        ShaderEntity record = shaderEntity(entity);
        if (record is null)
            return null;
        refresh(record);
        return record.program.isValid() ? record.shader : null;
    }

    ShaderStatus setParameter(EntityReference entity, string name, const(double)[] values, out ShaderFailure failure)
    {
        ShaderEntity record;
        if (!heldProgram(entity, record, failure))
            return failure.status;
        return record.parameters.set(*record.program.definition(), name, values, failure);
    }

    ShaderStatus parameter(EntityReference entity, string name, out double[] values, out ShaderFailure failure)
    {
        ShaderEntity record;
        if (!heldProgram(entity, record, failure))
            return failure.status;
        return record.parameters.get(*record.program.definition(), name, values, failure);
    }

    ShaderStatus setTexture(EntityReference entity, string name, GraphicsTextureHandle texture,
        out ShaderFailure failure)
    {
        ShaderEntity record;
        if (!heldProgram(entity, record, failure))
            return failure.status;
        foreach (ref binding; record.program.definition().textures)
        {
            if (binding.name != name)
                continue;
            if (record.textures[binding.slot] == texture)
                return ShaderStatus.success;
            if (texture.value != 0 && graphicsShaders.graphics.retainTexture(texture) is null)
                return fail(failure, ShaderStatus.resourceUnavailable, "unknown graphics texture");
            graphicsShaders.graphics.releaseTexture(record.textures[binding.slot]);
            record.textures[binding.slot] = texture;
            cast(void) context.requestRender();
            return ShaderStatus.success;
        }
        failure.subject = name;
        return fail(failure, ShaderStatus.parameterNotFound, "the shader does not declare this texture");
    }

    ShaderFailure associationFailure(EntityReference entity)
    {
        ShaderEntity record = shaderEntity(entity);
        if (record is null)
            return ShaderFailure.init;
        refresh(record);
        return record.failure;
    }

    private static EntityKey keyOf(EntityReference entity)
    {
        return EntityKey(entity.domainIdentifier, entity.entityIdentifier);
    }

    private ShaderEntity shaderEntity(EntityReference entity)
    {
        ShaderEntity* found = keyOf(entity) in shaderEntities;
        return found is null || (*found).entity != entity ? null : *found;
    }

    /// The entity's record once its component edits are applied, when it holds a program.
    private bool heldProgram(EntityReference entity, out ShaderEntity record, ref ShaderFailure failure)
    {
        record = shaderEntity(entity);
        if (record is null)
        {
            failure.status = ShaderStatus.entityNotFound;
            failure.reason = "the entity holds no ShaderMaterialComponent";
            return false;
        }
        refresh(record);
        if (record.program.isValid())
            return true;
        failure = record.failure.status != ShaderStatus.success ? record.failure
            : ShaderFailure(ShaderStatus.entityNotFound, null, "the entity's ShaderMaterialComponent names no shader");
        return false;
    }

    /// Applies an edited `ShaderMaterialComponent`. A program that cannot be loaded is reported once
    /// and not retried until the component names another one.
    private void refresh(ShaderEntity record)
    {
        ShaderMaterialComponent* component = record.domain.components().get!ShaderMaterialComponent(record.entity);
        if (component is null)
            return;
        record.section = component.section;
        if (component.shader == record.shader)
            return;
        record.shader = component.shader;
        releaseMaterial(record);
        record.parameters = ShaderParameterBlock.init;
        record.failure = ShaderFailure.init;
        if (record.shader.length == 0)
            return;
        ShaderProgramHandle program;
        if (library.acquire(record.shader, program, record.failure) != ShaderStatus.success)
        {
            stderr.writeln(sulfurShaderModuleIdentifier, ": entity ", record.entity.entityIdentifier, " in domain '",
                record.entity.domainName, "': ", record.failure.describe(), ".");
            return;
        }
        if (program.definition().kind != ShaderKind.geometry)
        {
            record.failure = ShaderFailure(ShaderStatus.invalidDefinition, record.shader,
                "a ShaderMaterialComponent needs a geometry shader");
            program.release();
            stderr.writeln(sulfurShaderModuleIdentifier, ": entity ", record.entity.entityIdentifier, " in domain '",
                record.entity.domainName, "': ", record.failure.describe(), ".");
            return;
        }
        record.program = program;
        record.parameters = ShaderParameterBlock(*program.definition());
    }

    private void follow(Domain domain, EntityReference entity)
    {
        ShaderEntity record = shaderEntity(entity);
        if (record !is null)
            return;
        forget(keyOf(entity));
        record = new ShaderEntity;
        record.domain = domain;
        record.entity = entity;
        shaderEntities[keyOf(entity)] = record;
    }

    private void forget(EntityKey key)
    {
        ShaderEntity* found = key in shaderEntities;
        if (found is null)
            return;
        releaseMaterial(*found);
        shaderEntities.remove(key);
    }

    private void releaseMaterial(ShaderEntity record)
    {
        foreach (ref texture; record.textures)
        {
            graphicsShaders.graphics.releaseTexture(texture);
            texture = GraphicsTextureHandle.init;
        }
        record.program.release();
    }

    private Domain liveDomain(ulong domainIdentifier)
    {
        foreach (domain; context.domains().enumerate())
            if (domain.id() == domainIdentifier)
                return domain;
        return null;
    }

    private static extern(C) sulfur_event_flow followComponentEvent(const(void)* payload, void* user)
    {
        try
        {
            SulfurShaderModule self = cast(SulfurShaderModule) user;
            auto event = cast(const(ComponentLifecycleEvent)*) payload;
            if (event.contextIdentifier != self.context.id() ||
                event.typeIdentifierBuffer[0 .. event.typeIdentifierLength] !=
                componentIdentifierOf!ShaderMaterialComponent)
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            EntityKey key = EntityKey(event.domainIdentifier, event.entityIdentifier);
            if (event.kind == ComponentLifecycleEventKind.removed)
            {
                self.forget(key);
                return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
            }
            Domain domain = self.liveDomain(event.domainIdentifier);
            if (domain !is null)
                self.follow(domain, EntityReference(domain.identifier(), event.domainIdentifier,
                    event.entityIdentifier, event.contextIdentifier, event.entityGeneration));
        }
        catch (Exception)
        {
        }
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_status refreshAssociations(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            SulfurShaderModule self = cast(SulfurShaderModule) user;
            foreach (record; self.shaderEntities.byValue)
                self.refresh(record);
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return sulfurShaderModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [sulfurGraphicsModuleIdentifier, coreComponentsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        import std.conv : to;
        error = null;
        foreach (ekey, rec; shaderEntities)
        {
            if (rec is null || rec.domain is null) continue;
            string domName = rec.domain.identifier();
            if (!context.permitsDomain(domName)) continue;
            context.recordRequiredResource(rec.shader);
            entries ~= PersistenceEntry(participantIdentifier(),
                "shader_entity:" ~ domName ~ ":" ~ ekey.entity.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("domain", propString(domName)),
                    PropertyMapEntry("entityId", propUint(ekey.entity)),
                    PropertyMapEntry("shader", propString(rec.shader)),
                    PropertyMapEntry("section", propInt(rec.section)),
                    PropertyMapEntry("parameterBytes", propBytes(rec.parameters.bytes)),
                ]));
        }
        foreach (cid, gc; graphicsCompute)
        {
            if (gc is null) continue;
            string defId = gc.program.definition().identifier;
            context.recordRequiredResource(defId);
            entries ~= PersistenceEntry(participantIdentifier(),
                "shader_compute:" ~ cid.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("handle", propUint(cid)),
                    PropertyMapEntry("shader", propString(defId)),
                    PropertyMapEntry("parameterBytes", propBytes(gc.parameters.bytes)),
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
                error = "Malformed shader persistence entry";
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
            if (entry.recordKey.length > 14 && entry.recordKey[0 .. 14] == "shader_entity:")
            {
                string domName = propMapString(entry.payload, "domain");
                ulong eid = propMapUint(entry.payload, "entityId", 0);
                PropertyValue pBytes;
                if (propMapGet(entry.payload, "parameterBytes", pBytes) &&
                    pBytes.kind == PropertyValueKind.bytes && eid != 0)
                {
                    pendingEntityRestores ~= PendingEntityShaderRestore(domName, eid, pBytes.bytesValue);
                }
            }
            else if (entry.recordKey.length > 15 && entry.recordKey[0 .. 15] == "shader_compute:")
            {
                ulong cid = propMapUint(entry.payload, "handle", 0);
                PropertyValue pBytes;
                if (propMapGet(entry.payload, "parameterBytes", pBytes) &&
                    pBytes.kind == PropertyValueKind.bytes)
                {
                    if (auto gc = cid in graphicsCompute)
                    {
                        if (*gc !is null)
                        {
                            cast(void) (*gc).parameters.restoreBytes(pBytes.bytesValue);
                        }
                    }
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        foreach (rec; shaderEntities.byValue)
        {
            if (rec !is null) refresh(rec);
        }
        foreach (ref pr; pendingEntityRestores)
        {
            EntityReference liveRef;
            if (!context.resolveEntityReference(PersistentEntityId(pr.domain, pr.entityId), liveRef))
                continue;
            auto rec = EntityKey(liveRef.domainIdentifier, liveRef.entityIdentifier) in shaderEntities;
            if (rec !is null && *rec !is null)
            {
                cast(void) (*rec).parameters.restoreBytes(pr.parameterBytes);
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

/// Creates Sulfur graphics shaders from geometry and post-processing definitions, with cached
/// code used for both the base shader and variants with per-presentation buffer bindings.
private final class SulfurGraphicsShaderLoader : ResourceLoader
{
    SulfurGraphicsAccess graphics;
    private ShaderSourceAccess access;
    private ResourceCache cache;
    private uint classId;
    private ShaderFailure[string] failures;
    private bool[string] created;

    this(ShaderSourceAccess sourceAccess)
    {
        access = sourceAccess;
    }

    /// Retires every shader this loader created, so the cache destroys each once no consumer holds
    /// it, while the graphics context still exists. Consumers that release a shader later collect
    /// the cache themselves.
    void retireAll()
    {
        if (cache is null)
            return;
        foreach (identifier; created.byKey)
            cast(void) cache.invalidate(identifier);
        created = null;
        cast(void) cache.collect();
    }

    sulfur_status register(ResourceCache resourceCache)
    {
        sulfur_status status = resourceCache.registerClass(sulfurGraphicsShaderResourceClass, this, classId);
        if (status == SULFUR_STATUS_SUCCESS)
            cache = resourceCache;
        return status;
    }

    bool registered() const
    {
        return cache !is null;
    }

    ShaderStatus acquire(string identifier, out SulfurGraphicsShaderHandle shader, out ShaderFailure failure)
    {
        failure.subject = identifier;
        if (cache is null)
            return fail(failure, ShaderStatus.failed, "the shader provider is not initialized");
        sulfur_status status = cache.acquire(classId, identifier, shader.entry);
        if (status == SULFUR_STATUS_SUCCESS)
            return ShaderStatus.success;
        if (ShaderFailure* recorded = identifier in failures)
        {
            failure = *recorded;
            failures.remove(identifier);
            return failure.status;
        }
        return fail(failure, ShaderStatus.failed, statusText(status));
    }

    sulfur_status load(ref ResourceLoadContext context, string identifier, out void* object, out size_t residentBytes)
    {
        failures.remove(identifier);
        ShaderSource source;
        ShaderFailure failure;
        if (loadShaderSource(context, access, identifier, source, failure) != ShaderStatus.success)
            return record(identifier, failure);
        if (source.definition.kind == ShaderKind.compute)
            return record(identifier, ShaderFailure(ShaderStatus.invalidDefinition, identifier,
                "a compute shader cannot draw; run it through bluelava.compute"));
        if (graphics is null || graphics.nativeGraphics() is null)
            return record(identifier, ShaderFailure(ShaderStatus.failed, identifier, "no graphics context"));

        auto shader = new SulfurGraphicsShader;
        shader.definition = source.definition;
        shader.code = source.code;
        bool committed;
        scope (exit)
            if (!committed)
                releaseResources(shader);
        foreach (ref binding; source.definition.textures)
        {
            if (binding.defaultTexture.length == 0 ||
                (source.definition.kind == ShaderKind.postProcess && binding.slot == 0))
                continue;
            ResourceHandle data;
            auto status = context.acquireBytes(binding.defaultTexture, data);
            if (status == SULFUR_STATUS_SUCCESS)
                status = context.dependOn(data);
            sulfur_image* image;
            scope (exit) sulfur_image_destroy(image);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                auto bytes = data.bytes();
                status = sulfur_image_decode_memory_with_limits(bytes.ptr, bytes.length, null, &image);
            }
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_graphics_texture_create_from_image(graphics.nativeGraphics(), image,
                    &shader.textures[binding.slot]);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return record(identifier, ShaderFailure(ShaderStatus.resourceUnavailable, binding.defaultTexture,
                    statusText(status)));
            }
        }
        auto graphicsBuffers = cast(GraphicsCapability) graphics;
        foreach (ref declaration; source.definition.drawBuffers)
        {
            if (declaration.defaultResource.length == 0)
                continue;
            ResourceHandle data;
            auto status = context.acquireBytes(declaration.defaultResource, data);
            if (status == SULFUR_STATUS_SUCCESS)
                status = context.dependOn(data);
            auto bytes = data.bytes();
            if (status != SULFUR_STATUS_SUCCESS || bytes.length == 0)
                return record(identifier, ShaderFailure(ShaderStatus.resourceUnavailable, declaration.defaultResource,
                    "could not load draw buffer bytes"));
            auto usage = declaration.kind == ShaderBindingKind.uniformBuffer
                ? GraphicsBufferUsage.uniform : GraphicsBufferUsage.storage;
            auto handle = graphicsBuffers.createBuffer(bytes.length, usage);
            shader.defaultBuffers ~= GraphicsDrawBufferBinding(declaration.binding, handle, 0, bytes.length, usage);
            if (handle.value == 0 || !graphicsBuffers.writeBuffer(handle, 0, bytes))
                return record(identifier, ShaderFailure(ShaderStatus.failed, declaration.defaultResource,
                    "could not create the default draw buffer"));
        }
        if (shader.defaultBuffers.length == source.definition.drawBuffers.length)
        {
            auto status = createNative(shader, shader.defaultBuffers, shader.native);
            if (status != SULFUR_STATUS_SUCCESS)
                return record(identifier, ShaderFailure(status == SULFUR_STATUS_INVALID_PROGRAM
                    ? ShaderStatus.invalidDefinition : ShaderStatus.failed, identifier,
                    "Sulfur could not create the shader: " ~ statusText(status)));
        }
        // The cache holds the object outside GC-visible memory.
        GC.addRoot(cast(void*) shader);
        created[identifier] = true;
        object = cast(void*) shader;
        residentBytes = __traits(classInstanceSize, SulfurGraphicsShader);
        committed = true;
        return SULFUR_STATUS_SUCCESS;
    }

    ShaderStatus createBound(ref SulfurGraphicsShaderHandle base, const(GraphicsDrawBufferBinding)[] bindings,
        out sulfur_graphics_shader* bound, out ShaderFailure failure)
    {
        auto shader = cast(SulfurGraphicsShader) base.entry.object();
        if (shader is null || bindings.length == 0 || bindings.length > uint.max)
            return fail(failure, ShaderStatus.invalidDefinition, "invalid draw shader buffer bindings");
        failure.subject = shader.definition.identifier;
        auto merged = shader.defaultBuffers.dup;
        bool[uint] supplied;
        foreach (binding; bindings)
        {
            if (binding.binding in supplied)
                return fail(failure, ShaderStatus.invalidDefinition, "duplicate draw buffer binding");
            supplied[binding.binding] = true;
            bool declared;
            foreach (ref declaration; shader.definition.drawBuffers)
            {
                if (declaration.binding != binding.binding)
                    continue;
                auto usage = declaration.kind == ShaderBindingKind.uniformBuffer
                    ? GraphicsBufferUsage.uniform : GraphicsBufferUsage.storage;
                declared = binding.usage == usage;
                break;
            }
            if (!declared)
                return fail(failure, ShaderStatus.invalidDefinition, "draw buffer binding or kind differs from the shader definition");
            bool replaced;
            foreach (ref candidate; merged)
                if (candidate.binding == binding.binding)
                {
                    candidate = binding;
                    replaced = true;
                    break;
                }
            if (!replaced)
                merged ~= binding;
        }
        if (merged.length != shader.definition.drawBuffers.length)
            return fail(failure, ShaderStatus.invalidDefinition, "one or more draw buffers are unbound");
        auto status = createNative(shader, merged, bound);
        return status == SULFUR_STATUS_SUCCESS ? ShaderStatus.success :
            fail(failure, ShaderStatus.failed, statusText(status));
    }

    private sulfur_status createNative(SulfurGraphicsShader shader, const(GraphicsDrawBufferBinding)[] bindings,
        out sulfur_graphics_shader* bound)
    {
        sulfur_graphics_shader_buffer_binding[] native;
        foreach (binding; bindings)
        {
            auto buffer = graphics.nativeBuffer(binding.buffer);
            if (buffer is null)
                return SULFUR_STATUS_INVALID_ARGUMENT;
            auto usage = binding.usage == GraphicsBufferUsage.uniform ? SULFUR_BUFFER_UNIFORM : SULFUR_BUFFER_STORAGE;
            native ~= sulfur_graphics_shader_buffer_binding(binding.binding, buffer, binding.offset, binding.size, usage);
        }
        sulfur_graphics_shader_description desc;
        desc.kind = shader.definition.kind == ShaderKind.postProcess
            ? sulfur_graphics_shader_kind.SULFUR_GRAPHICS_SHADER_POST_PROCESS
            : sulfur_graphics_shader_kind.SULFUR_GRAPHICS_SHADER_GEOMETRY;
        desc.texture_count = shader.definition.textureCount();
        foreach (index, ref stage; shader.definition.stages)
        {
            auto spirv = stage.stage == ShaderStage.vertex ? &desc.vertex : &desc.fragment;
            auto code = shader.code[index];
            *spirv = sulfur_graphics_spirv(code.ptr, code.length, stage.entryPoint.toStringz);
        }
        return sulfur_graphics_shader_create_with_buffers(graphics.nativeGraphics(), &desc, native.ptr,
            cast(uint) native.length, &bound);
    }

    /// A shader that a mesh or scene renderer still retains stays until they release it.
    sulfur_status destroy(void* object)
    {
        if (object is null)
            return SULFUR_STATUS_SUCCESS;
        auto shader = cast(SulfurGraphicsShader) object;
        if (shader.native !is null)
        {
            sulfur_status status = sulfur_graphics_shader_destroy(shader.native);
            if (status == SULFUR_STATUS_RESOURCE_BUSY)
                return status;
            shader.native = null;
        }
        releaseResources(shader);
        GC.removeRoot(object);
        return SULFUR_STATUS_SUCCESS;
    }

    private void releaseResources(SulfurGraphicsShader shader)
    {
        foreach (ref texture; shader.textures)
        {
            if (texture !is null)
                sulfur_graphics_texture_release(texture);
            texture = null;
        }
        auto graphicsBuffers = cast(GraphicsCapability) graphics;
        foreach (binding; shader.defaultBuffers)
            if (binding.buffer.value != 0)
                cast(void) graphicsBuffers.destroyBuffer(binding.buffer);
        shader.defaultBuffers = null;
    }

    private sulfur_status record(string identifier, ShaderFailure failure)
    {
        failures[identifier] = failure;
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

private ShaderStatus fail(ref ShaderFailure failure, ShaderStatus status, string reason)
{
    failure.status = status;
    failure.reason = reason;
    return status;
}

private string statusText(sulfur_status status)
{
    return fromStringz(sulfur_status_string(status)).idup;
}

/// The Sulfur shader provider for the context. Shader and compute programs run only from resource
/// providers whose content `context.contentTrust()` permits.
ModuleDescriptor sulfurShaderModuleDescriptor(EngineContext context)
{
    auto access = ShaderSourceAccess(context.resources(), context.contentTrust());
    auto library = new ShaderProgramLibrary(access);
    auto graphicsShaders = new SulfurGraphicsShaderLoader(access);
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurShaderModuleIdentifier;
    descriptor.displayName = "Sulfur Shaders";
    descriptor.description = "Geometry and post-processing shaders created by Sulfur Graphics, shared through the " ~
        "resource cache and associated with entities.";
    descriptor.semanticVersion = ModuleVersion(0, 2, 0);
    descriptor.providedCapabilities = [shaderCapability];
    descriptor.requiredDependencies = [sulfurGraphicsModuleIdentifier];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.headless,
        ModuleExecutionEnvironment.designer];
    version (BlueLavaShaderOffscreen)
    {
        descriptor.executionEnvironments ~= ModuleExecutionEnvironment.server;
    }
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurShaderModule(context, library, graphicsShaders);
    return descriptor;
}
