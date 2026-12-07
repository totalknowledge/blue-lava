// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.shader.script : ScriptShaderApi;
import bluelava.core.component : ComponentLifecycleEvent, ComponentLifecycleEventKind, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : EntityReference;
import bluelava.core.module_descriptors;
import bluelava.core.types : TypeRegistrationStatus, componentIdentifierOf;
import bluelava.core.resource_cache : ResourceCache, ResourceLoadContext, ResourceLoader;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, sulfurGraphicsModuleIdentifier;
import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode, sceneCapability;
import bluelava.modules.scene.entity_api : SceneEntityAssociation;
import bluelava.modules.shader.api;
import bluelava.modules.shader.entity_api;
import bluelava.modules.shader.resource;
import bluelava.modules.shader.sulfur_api;
import bluelava.sulfur.native;
import core.memory : GC;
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
final class SulfurShaderModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, ShaderEntityAssociation, SulfurShaderAccess
{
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
        ShaderFailure failure;
    }

    private EngineContext context;
    private ShaderProgramLibrary library;
    private SulfurGraphicsShaderLoader graphicsShaders;
    private ShaderEntity[EntityKey] shaderEntities;
    private sulfur_event_subscription componentSubscription;
    private bool componentSubscribed;
    private sulfur_runtime_hook associationHook;
    private bool associationHookAdded;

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
            record.program.release();
        shaderEntities = null;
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
        record.program.release();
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
        (*found).program.release();
        shaderEntities.remove(key);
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
}

/// Creates Sulfur graphics shaders from geometry and post-processing definitions. Sulfur consumes
/// the SPIR-V at creation, so the code is released once the shader exists; invalidating the
/// definition or its code creates the shader again for later users.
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

        sulfur_graphics_shader_desc desc;
        desc.kind = source.definition.kind == ShaderKind.postProcess
            ? sulfur_graphics_shader_kind.SULFUR_GRAPHICS_SHADER_POST_PROCESS
            : sulfur_graphics_shader_kind.SULFUR_GRAPHICS_SHADER_GEOMETRY;
        desc.texture_count = source.definition.textureCount();
        foreach (index, ref stage; source.definition.stages)
        {
            sulfur_graphics_spirv* spirv = stage.stage == ShaderStage.vertex ? &desc.vertex : &desc.fragment;
            const(ubyte)[] code = source.stageCode(index);
            spirv.bytes = code.ptr;
            spirv.size = code.length;
            spirv.entry_point = stage.entryPoint.toStringz;
        }
        auto shader = new SulfurGraphicsShader;
        shader.definition = source.definition;
        sulfur_status status = sulfur_graphics_shader_create(graphics.nativeGraphics(), &desc, &shader.native);
        if (status != SULFUR_STATUS_SUCCESS)
            return record(identifier, ShaderFailure(status == SULFUR_STATUS_INVALID_PROGRAM
                ? ShaderStatus.invalidDefinition : ShaderStatus.failed, identifier,
                "Sulfur could not create the shader: " ~ statusText(status)));
        // The cache holds the object outside GC-visible memory.
        GC.addRoot(cast(void*) shader);
        created[identifier] = true;
        object = cast(void*) shader;
        residentBytes = __traits(classInstanceSize, SulfurGraphicsShader);
        return SULFUR_STATUS_SUCCESS;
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
        GC.removeRoot(object);
        return SULFUR_STATUS_SUCCESS;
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
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurShaderModule(context, library, graphicsShaders);
    return descriptor;
}
