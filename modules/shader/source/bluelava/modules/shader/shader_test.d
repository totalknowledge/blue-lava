// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.shader_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity_model : Entity, EntityConfig, EntityReference, EntityStatus;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.prefab_model : Prefab, PrefabActivation, PrefabComponentTemplate, PrefabEntityTemplate, PrefabInstantiationResult,
    PrefabPropertyValue, PrefabStatus;
import bluelava.core.resource;
import bluelava.core.scripting : ScriptApiSurface, ScriptFunction;
import bluelava.core.types : PropertyValueKind, componentIdentifierOf;
import bluelava.modules.shader.api;
import bluelava.modules.shader.entity_api;
import bluelava.modules.shader.resource;
import bluelava.modules.shader.script;
import bluelava.modules.shader.sulfur_api;
import bluelava.modules.shader.sulfur_provider;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.sulfur.native;
import core.stdc.string : strlen;
import std.file : read;
import std.string : indexOf;

/// Serves synthetic resources and shader definitions from memory under `memory://`.
private final class MemoryResourceProvider : ResourceProvider, ShaderDefinitionProvider
{
    private immutable(ubyte)[][string] documents;
    private ShaderDefinition[string] definitions;

    void add(string path, const(ubyte)[] bytes)
    {
        documents[path] = bytes.idup;
    }

    void define(ShaderDefinition definition)
    {
        definitions[definition.identifier] = definition;
    }

    bool shaderExists(string identifier)
    {
        return (identifier in definitions) !is null;
    }

    bool loadShaderDefinition(string identifier, out ShaderDefinition definition, out string error)
    {
        ShaderDefinition* found = identifier in definitions;
        if (found is null)
        {
            error = "no shader definition '" ~ identifier ~ "'";
            return false;
        }
        definition = *found;
        return true;
    }

    bool exists(ResourceId identifier)
    {
        return (identifier.value in documents) !is null;
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata result;
        result.identifier = identifier;
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        if (auto found = identifier.value in documents)
            result.bytes = *found;
        return result;
    }

    void release(ResourceId identifier)
    {
    }

    void destroy()
    {
    }
}

/// Serves bytes only: it stores no shader definitions.
private final class PlainResourceProvider : ResourceProvider
{
    bool exists(ResourceId identifier) { return false; }
    ResourceMetadata metadata(ResourceId identifier) { return ResourceMetadata.init; }
    OwnedResource retrieve(ResourceId identifier) { return OwnedResource.init; }
    void release(ResourceId identifier) {}
    void destroy() {}
}

/// A SPIR-V module header: enough for the program library, which leaves validation to Sulfur.
private immutable uint[] spirvHeader = [0x07230203, 0x00010000, 0, 10, 0];

private enum domainIdentifier = "bluelava.test.shader";

/// Geometry shader whose fake code the library accepts and Sulfur would not.
private ShaderDefinition glowDefinition()
{
    ShaderDefinition definition;
    definition.identifier = "glow";
    definition.kind = ShaderKind.geometry;
    definition.stages = [ShaderStageProgram(ShaderStage.vertex, "memory://shaders/glow.vert.spv"),
        ShaderStageProgram(ShaderStage.fragment, "memory://shaders/glow.frag.spv", "fragmentMain",
            "memory://shaders/glow.frag")];
    definition.parameterBlockSize = 16;
    definition.parameters = [ShaderParameter("tint", ShaderParameterType.float32, 0, 3, [1, 0.5, 0.25]),
        ShaderParameter("pulses", ShaderParameterType.float32, 12, 1, [3])];
    return definition;
}

private ShaderDefinition otherDefinition()
{
    ShaderDefinition definition;
    definition.identifier = "other";
    definition.kind = ShaderKind.geometry;
    definition.stages = [ShaderStageProgram(ShaderStage.fragment, "memory://shaders/glow.frag.spv")];
    definition.parameterBlockSize = 4;
    definition.parameters = [ShaderParameter("strength", ShaderParameterType.float32, 0)];
    return definition;
}

/// Compiled by the `tint_spirv` and `swap_spirv` genrules.
private ShaderDefinition tintDefinition()
{
    ShaderDefinition definition;
    definition.identifier = "tint";
    definition.kind = ShaderKind.geometry;
    definition.stages = [ShaderStageProgram(ShaderStage.fragment, "memory://shaders/tint.frag.spv")];
    definition.parameterBlockSize = 16;
    definition.parameters = [ShaderParameter("color", ShaderParameterType.float32, 0, 4, [0, 1, 0, 1])];
    return definition;
}

private ShaderDefinition swapDefinition()
{
    ShaderDefinition definition;
    definition.identifier = "swap";
    definition.kind = ShaderKind.postProcess;
    definition.stages = [ShaderStageProgram(ShaderStage.fragment, "memory://shaders/swap.frag.spv")];
    definition.parameterBlockSize = 4;
    definition.parameters = [ShaderParameter("amount", ShaderParameterType.float32, 0, 1, [1])];
    definition.textures = [ShaderTextureBinding("frame", 0)];
    return definition;
}

private ShaderDefinition computeDefinition()
{
    ShaderDefinition definition;
    definition.identifier = "simulate";
    definition.kind = ShaderKind.compute;
    definition.stages = [ShaderStageProgram(ShaderStage.compute, "memory://shaders/glow.frag.spv")];
    definition.parameterBlockSize = 20;
    definition.parameters = [ShaderParameter("origin", ShaderParameterType.float32, 0, 4, [1, 0.5, 0.25, 1]),
        ShaderParameter("steps", ShaderParameterType.uint32, 16, 1, [3])];
    definition.compute.localSize = [64, 1, 1];
    return definition;
}

private const(ubyte)[] bytesOf(string text)
{
    return cast(const(ubyte)[]) text;
}

private MemoryResourceProvider memory;

/// A context whose `memory` provider holds the test definitions and is trusted as installed game content.
private EngineContext shaderContext(bool withProvider)
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    memory = new MemoryResourceProvider;
    foreach (definition; [glowDefinition(), otherDefinition(), tintDefinition(), swapDefinition(), computeDefinition()])
        memory.define(definition);
    ShaderDefinition source = otherDefinition();
    source.identifier = "source";
    source.stages[0].program = "memory://shaders/glow.frag";
    memory.define(source);
    ShaderDefinition missing = otherDefinition();
    missing.identifier = "missing-code";
    missing.stages[0].program = "memory://shaders/none.spv";
    memory.define(missing);
    memory.add("shaders/glow.vert.spv", cast(const(ubyte)[]) spirvHeader);
    memory.add("shaders/glow.frag.spv", cast(const(ubyte)[]) spirvHeader);
    memory.add("shaders/glow.frag", bytesOf("#version 450\nvoid main() {}\n"));
    memory.add("shaders/tint.frag.spv", cast(const(ubyte)[]) read("modules/shader/tests/tint.frag.spv"));
    memory.add("shaders/swap.frag.spv", cast(const(ubyte)[]) read("modules/shader/tests/swap.frag.spv"));
    assert(context.resources().add("memory", memory));
    assert(context.resources().add("plain", new PlainResourceProvider));
    context.contentTrust().recordProviderOrigin("memory",
        ContentOrigin(NativeModuleSource.installedGame, "bluelava.test.game", false));
    if (withProvider)
    {
        assert(context.modules().registerDescriptor(sulfurGraphicsModuleDescriptor(context)) ==
            ModuleRegistrationStatus.success);
        assert(context.modules().registerDescriptor(sulfurShaderModuleDescriptor(context)) ==
            ModuleRegistrationStatus.success);
    }
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    if (withProvider)
        assert(context.modules().activateCapabilities([shaderCapability]) == ModuleActivationStatus.success);
    return context;
}

private Domain manualDomain(EngineContext context)
{
    DomainConfig config;
    config.identifier = domainIdentifier;
    config.name = domainIdentifier;
    config.description = "Shader test domain";
    config.stepMode = DomainStepMode.manual;
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);
    return domain;
}

private EntityReference createEntity(Domain domain, ulong identifier)
{
    EntityConfig config;
    config.identifier = identifier;
    config.name = "entity";
    Entity entity;
    assert(domain.entities().create(config, entity) == EntityStatus.success);
    return entity.reference();
}

private void frame(EngineContext context)
{
    assert(context.requestRender() == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
}

// A definition declares what SPIR-V does not tell Blue Lava. Each kind has its own stages, and
// geometry and post-processing shaders fit Sulfur's four float parameters and four textures.
unittest
{
    string reason;
    foreach (definition; [glowDefinition(), tintDefinition(), swapDefinition(), computeDefinition()])
        assert(validateShaderDefinition(definition, reason), definition.identifier ~ ": " ~ reason);
    assert(glowDefinition().parameter("tint").count == 3 && glowDefinition().parameter("missing") is null);
    assert(glowDefinition().stage(ShaderStage.fragment).entryPoint == "fragmentMain");
    assert(swapDefinition().textureCount() == 1);

    void refused(ShaderDefinition definition, string expected)
    {
        string why;
        assert(!validateShaderDefinition(definition, why), expected);
        assert(why == expected, why);
    }
    ShaderDefinition changed = glowDefinition();
    changed.identifier = null;
    refused(changed, "the definition has no identifier");
    changed = glowDefinition();
    changed.stages = changed.stages[0 .. 1];
    refused(changed, "a geometry shader needs a fragment stage");
    changed = glowDefinition();
    changed.stages ~= ShaderStageProgram(ShaderStage.compute, "memory://c.spv");
    refused(changed, "a geometry shader cannot have a compute stage");
    changed = glowDefinition();
    changed.stages ~= changed.stages[1];
    refused(changed, "the fragment stage appears twice");
    changed = glowDefinition();
    changed.parameterBlockSize = 20;
    refused(changed, "a geometry shader has at most 16 bytes of parameters");
    changed = glowDefinition();
    changed.parameters[1].type = ShaderParameterType.uint32;
    refused(changed, "parameter 'pulses' must be float32 in a geometry shader");
    changed = glowDefinition();
    changed.compute.localSize = [1, 1, 1];
    refused(changed, "compute requirements apply only to compute shaders");
    changed = swapDefinition();
    changed.textures = null;
    refused(changed, "a post-processing shader samples the frame it processes in texture slot 0");
    changed = swapDefinition();
    changed.textures[0].slot = 1;
    refused(changed, "texture slots must be consecutive from 0");
    changed = swapDefinition();
    changed.textures ~= ShaderTextureBinding("noise", 4);
    refused(changed, "texture 'noise' uses slot 4; slots are 0 to 3");
    changed = computeDefinition();
    changed.compute.localSize = [64, 0, 1];
    refused(changed, "a compute shader needs a local size of three positive numbers");
    changed = computeDefinition();
    changed.compute.bindings = [ShaderBinding(0), ShaderBinding(0)];
    refused(changed, "binding 0 appears twice");
    changed = computeDefinition();
    changed.parameters[0].offset = 2;
    refused(changed, "parameter 'origin' does not fit the parameter block at a 4-byte aligned offset");
    changed = computeDefinition();
    changed.parameters[1].offset = 12;
    refused(changed, "parameters 'origin' and 'steps' overlap");
    changed = computeDefinition();
    changed.parameters[1].defaultValues = [-1];
    refused(changed, "the default of 'steps' does not fit its type");
    changed = computeDefinition();
    changed.parameters[0].defaultValues = [1];
    refused(changed, "the default of 'origin' must hold 4 values");
}

// A parameter block starts from the definition's defaults and accepts only values its types can hold.
unittest
{
    ShaderDefinition definition = computeDefinition();
    ShaderParameterBlock block = ShaderParameterBlock(definition);
    assert(block.bytes().length == 20);
    double[] values;
    ShaderFailure failure;
    assert(block.get(definition, "origin", values, failure) == ShaderStatus.success);
    assert(values == [1, 0.5, 0.25, 1]);
    assert(block.set(definition, "steps", [7], failure) == ShaderStatus.success);
    assert(*cast(const(uint)*) (block.bytes().ptr + 16) == 7);
    assert(block.set(definition, "steps", [-1], failure) == ShaderStatus.invalidParameter);
    assert(block.set(definition, "steps", [1.5], failure) == ShaderStatus.invalidParameter);
    assert(block.set(definition, "origin", [1, 2], failure) == ShaderStatus.invalidParameter);
    assert(failure.describe() == "shader 'origin': invalid parameter: expects 4 values, got 2", failure.describe());
    assert(block.set(definition, "glow", [1], failure) == ShaderStatus.parameterNotFound);
    assert(block.get(definition, "steps", values, failure) == ShaderStatus.success && values == [7]);

    sulfur_graphics_shader_inputs inputs;
    ShaderDefinition glow = glowDefinition();
    ShaderParameterBlock glowParameters = ShaderParameterBlock(glow);
    applyShaderParameters(glowParameters, inputs);
    assert(inputs.parameters == [1, 0.5, 0.25, 3]);
}

// Programs are read through the context's resource providers and shared through its resource cache:
// one load serves every holder, and invalidating a program's code reloads it for later holders.
// Source code is refused, because shaders are compiled when the game is built; definitions from
// providers the content trust does not permit are refused before any code is read. The cache tears down
// cleanly once every holder has released.
unittest
{
    EngineContext context = shaderContext(false);
    scope (exit) context.destroy();
    auto library = new ShaderProgramLibrary(ShaderSourceAccess(context.resources(), context.contentTrust()));
    assert(library.register(context.resourceCache()) == SULFUR_STATUS_SUCCESS);

    ShaderProgramHandle first, second;
    ShaderFailure failure;
    assert(library.acquire("memory://glow", first, failure) == ShaderStatus.success, failure.describe());
    assert(library.acquire("memory://glow", second, failure) == ShaderStatus.success);
    assert(first.definition() is second.definition());
    assert(first.definition().stages[1].source == "memory://shaders/glow.frag");
    assert(first.stageCode(1).length == spirvHeader.length * 4);
    ulong loadedVersion = first.resourceVersion();

    assert(context.resourceCache().invalidate("memory://shaders/glow.frag.spv") == SULFUR_STATUS_SUCCESS);
    ShaderProgramHandle reloaded;
    assert(library.acquire("memory://glow", reloaded, failure) == ShaderStatus.success);
    assert(reloaded.resourceVersion() > loadedVersion);
    assert(first.definition() !is reloaded.definition());
    first.release();
    second.release();
    reloaded.release();

    ShaderProgramHandle refused;
    assert(library.acquire("memory://source", refused, failure) == ShaderStatus.invalidDefinition);
    assert(failure.describe() == "shader 'memory://source': invalid definition: program " ~
        "'memory://shaders/glow.frag' is not a SPIR-V module; shaders are compiled to SPIR-V when the game " ~
        "is built", failure.describe());
    assert(library.acquire("memory://missing-code", refused, failure) == ShaderStatus.resourceUnavailable);
    assert(library.acquire("memory://absent", refused, failure) == ShaderStatus.resourceUnavailable);
    assert(failure.reason == "no shader definition 'absent'", failure.reason);
    assert(library.acquire("plain://glow", refused, failure) == ShaderStatus.resourceUnavailable);
    assert(failure.reason == "the resource provider 'plain' stores no shader definitions", failure.reason);
    assert(library.acquire("nowhere://glow", refused, failure) == ShaderStatus.resourceUnavailable);
    assert(!refused.isValid());

    auto modContent = new MemoryResourceProvider;
    modContent.define(glowDefinition());
    assert(context.resources().add("mod", modContent));
    assert(library.acquire("mod://glow", refused, failure) == ShaderStatus.untrusted);
    assert(failure.reason.indexOf("no recorded content origin") >= 0, failure.reason);
    context.contentTrust().recordProviderOrigin("mod",
        ContentOrigin(NativeModuleSource.communityModification, "example.mod", false));
    assert(library.acquire("mod://glow", refused, failure) == ShaderStatus.untrusted);
    assert(failure.reason == "shaders from 'example.mod' are not authorized", failure.reason);
    ShaderDefinition borrowed = glowDefinition();
    borrowed.identifier = "borrowed";
    borrowed.stages[0].program = "mod://shaders/glow.vert.spv";
    memory.define(borrowed);
    assert(library.acquire("memory://borrowed", refused, failure) == ShaderStatus.untrusted);
    assert(failure.reason.indexOf("program 'mod://shaders/glow.vert.spv'") == 0, failure.reason);

    // Cached programs borrow their code through dependencies, so nothing is held at teardown.
    context.destroy();
    assert(context.resourceCacheTeardownStatus() == SULFUR_STATUS_SUCCESS);
}

// The provider creates Sulfur shaders on the graphics module's context from compiled SPIR-V, shares
// them through the resource cache, and refuses compute definitions and code Sulfur rejects.
unittest
{
    EngineContext context = shaderContext(true);
    scope (exit) context.destroy();
    auto graphics = cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
    OffscreenTargetDescription description;
    description.extent = GraphicsExtent(8, 8);
    GraphicsHandle target = graphics.createOffscreenTarget(description, (GraphicsFrame frame) {});
    assert(target.isValid());
    auto shaders = cast(SulfurShaderAccess) context.modules().capabilityProvider(shaderCapability);
    assert(shaders !is null);

    SulfurGraphicsShaderHandle tint, again, swap, refused;
    ShaderFailure failure;
    assert(shaders.acquireGraphicsShader("memory://tint", tint, failure) == ShaderStatus.success, failure.describe());
    assert(shaders.acquireGraphicsShader("memory://tint", again, failure) == ShaderStatus.success);
    assert(tint.native() !is null && tint.native() is again.native());
    assert(shaders.acquireGraphicsShader("memory://swap", swap, failure) == ShaderStatus.success, failure.describe());
    assert(swap.definition().kind == ShaderKind.postProcess);
    assert(shaders.acquireGraphicsShader("memory://simulate", refused, failure) == ShaderStatus.invalidDefinition);
    assert(failure.reason == "a compute shader cannot draw; run it through bluelava.compute", failure.reason);
    assert(shaders.acquireGraphicsShader("memory://glow", refused, failure) == ShaderStatus.invalidDefinition);
    assert(failure.reason.indexOf("Sulfur could not create the shader") == 0, failure.reason);
    tint.release();
    again.release();
    swap.release();
    assert(graphics.destroy(target));
}

// An entity holds a geometry program and its parameter values through ShaderMaterialComponent.
// Changing the component loads the other program with its defaults; a program that cannot be loaded
// is the entity's association failure; removing the component releases the program.
unittest
{
    EngineContext context = shaderContext(true);
    scope (exit) context.destroy();
    auto association = cast(ShaderEntityAssociation) context.modules().capabilityProvider(shaderCapability);
    Domain domain = manualDomain(context);
    EntityReference lamp = createEntity(domain, 1);
    assert(domain.components().attach(lamp, ShaderMaterialComponent("memory://glow", 0)) ==
        ComponentStatus.success);
    frame(context);
    assert(association.entityShader(lamp) == "memory://glow");

    double[] values;
    ShaderFailure failure;
    assert(association.parameter(lamp, "pulses", values, failure) == ShaderStatus.success && values == [3]);
    assert(association.setParameter(lamp, "tint", [0, 1, 0], failure) == ShaderStatus.success);
    assert(association.parameter(lamp, "tint", values, failure) == ShaderStatus.success && values == [0, 1, 0]);

    domain.components().get!ShaderMaterialComponent(lamp).shader = "memory://other";
    assert(association.entityShader(lamp) == "memory://other");
    assert(association.parameter(lamp, "tint", values, failure) == ShaderStatus.parameterNotFound);
    assert(association.parameter(lamp, "strength", values, failure) == ShaderStatus.success && values == [0]);

    domain.components().get!ShaderMaterialComponent(lamp).shader = "memory://simulate";
    assert(association.entityShader(lamp) is null);
    assert(association.associationFailure(lamp).reason == "a ShaderMaterialComponent needs a geometry shader");

    domain.components().get!ShaderMaterialComponent(lamp).shader = "memory://absent";
    frame(context);
    assert(association.entityShader(lamp) is null);
    assert(association.associationFailure(lamp).status == ShaderStatus.resourceUnavailable);
    assert(association.setParameter(lamp, "strength", [1], failure) == ShaderStatus.resourceUnavailable);

    assert(domain.components().remove!ShaderMaterialComponent(lamp) == ComponentStatus.success);
    assert(association.entityShader(lamp) is null);
    assert(association.setParameter(lamp, "strength", [1], failure) == ShaderStatus.entityNotFound);
}

// A prefab describes the association as ordinary component data.
unittest
{
    EngineContext context = shaderContext(true);
    scope (exit) context.destroy();
    auto association = cast(ShaderEntityAssociation) context.modules().capabilityProvider(shaderCapability);
    Domain domain = manualDomain(context);

    PrefabPropertyValue shader;
    shader.identifier = "shader";
    shader.value.kind = PropertyValueKind.string;
    shader.value.stringValue = "memory://glow";
    Prefab prefab;
    prefab.identifier = "bluelava.test.prefab.lamp";
    prefab.displayName = "Lamp";
    prefab.entities = [PrefabEntityTemplate("lamp", "Lamp", null, null, PrefabActivation.inherit,
        [PrefabComponentTemplate(componentIdentifierOf!ShaderMaterialComponent, [shader])])];
    assert(context.prefabs().register(prefab) == PrefabStatus.success);
    PrefabInstantiationResult result;
    assert(context.prefabs().instantiate(domain, prefab.identifier, result) == PrefabStatus.success);
    assert(association.entityShader(result.root) == "memory://glow");
}

// The shader module serves the shader surface of the script API, which addresses entities by domain
// and entity identifiers only.
unittest
{
    EngineContext context = shaderContext(true);
    scope (exit) context.destroy();
    auto association = cast(ShaderEntityAssociation) context.modules().capabilityProvider(shaderCapability);
    Domain domain = manualDomain(context);
    EntityReference lamp = createEntity(domain, 1);
    assert(domain.components().attach(lamp, ShaderMaterialComponent("memory://glow")) ==
        ComponentStatus.success);

    ScriptFunction[] functions = new ScriptShaderApi(context, association, null).functions();
    assert(functions.length == 3);
    foreach (function_; functions)
        assert(function_.surface == ScriptApiSurface.shader);
    sulfur_embed_value domainId = integerValue(cast(long) domain.id());
    sulfur_embed_value lampId = integerValue(cast(long) lamp.entityIdentifier);
    ScriptCallResult set = invoke(functions, "shader_set_parameter", domainId, lampId, textValue("tint"),
        floatValue(0.25), floatValue(0.5), floatValue(0.75));
    assert(set.status == SULFUR_STATUS_SUCCESS, set.message);
    ScriptCallResult green = invoke(functions, "shader_parameter", domainId, lampId, textValue("tint"), integerValue(1));
    assert(green.status == SULFUR_STATUS_SUCCESS && green.value.kind == SULFUR_EMBED_F64 && green.value.as.f64 == 0.5);
    ScriptCallResult pulses = invoke(functions, "shader_parameter", domainId, lampId, textValue("pulses"));
    assert(pulses.status == SULFUR_STATUS_SUCCESS && pulses.value.as.f64 == 3);

    ScriptCallResult wrong = invoke(functions, "shader_set_parameter", domainId, lampId, textValue("tint"),
        floatValue(1));
    assert(wrong.message == "shader_set_parameter: shader 'tint': invalid parameter: expects 3 values, got 1",
        wrong.message);
    ScriptCallResult outside = invoke(functions, "shader_parameter", domainId, lampId, textValue("pulses"),
        integerValue(1));
    assert(outside.message == "shader_parameter: the parameter has 1 values", outside.message);
    ScriptCallResult stranger = invoke(functions, "shader_parameter", domainId, integerValue(99), textValue("tint"));
    assert(stranger.message == "shader_parameter: unknown entity 99", stranger.message);
}

private struct ScriptCallResult
{
    sulfur_status status;
    sulfur_embed_value value;
    sulfur_embed_diagnostic diagnostic;

    string message() const
    {
        return diagnostic.message[0 .. strlen(diagnostic.message.ptr)].idup;
    }
}

private ScriptCallResult invoke(ScriptFunction[] functions, string name, sulfur_embed_value[] arguments...)
{
    foreach (function_; functions)
    {
        if (function_.name == name)
        {
            ScriptCallResult result;
            result.status = function_.call(null, null, arguments.ptr, arguments.length,
                &result.value, &result.diagnostic, function_.user);
            return result;
        }
    }
    assert(false, "unknown script function " ~ name);
}

private sulfur_embed_value integerValue(long value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_I64;
    result.as.i64 = value;
    return result;
}

private sulfur_embed_value floatValue(double value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_F64;
    result.as.f64 = value;
    return result;
}

private sulfur_embed_value textValue(string value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_STRING;
    result.as.string.data = value.ptr;
    result.as.string.size = value.length;
    return result;
}

/// A red, self-lit box filling the center of the view, for the drawing tests.
private enum boxX3d = `<?xml version="1.0" encoding="UTF-8"?>` ~
    `<X3D profile="Interchange" version="4.0"><Scene>` ~
    `<Viewpoint position="0 0 5"/>` ~
    `<Shape><Appearance><Material diffuseColor="0 0 0" emissiveColor="1 0 0"/></Appearance>` ~
    `<Box size="2 2 2"/></Shape>` ~
    `</Scene></X3D>`;

private enum uint drawSide = 16;

private ubyte[4] drawnPixel(SulfurGraphicsAccess graphics, GraphicsHandle surface, uint x, uint y)
{
    ubyte[drawSide * drawSide * 4] pixels;
    assert(sulfur_graphics_target_read_rgba8(graphics.nativeTarget(surface), pixels.ptr, pixels.length) ==
        SULFUR_STATUS_SUCCESS);
    size_t offset = (y * drawSide + x) * 4;
    ubyte[4] result = pixels[offset .. offset + 4];
    return result;
}

// Scene presentation draws with Sulfur shaders: a post-processing shader rewrites the presented frame,
// and an entity's ShaderMaterialComponent shades the occurrences of the scene instance it holds with
// its geometry shader and current parameters until the component is removed.
unittest
{
    import bluelava.modules.scene.api;
    import bluelava.modules.scene.entity_api : SceneInstanceComponent, SceneEntityAssociation;
    import bluelava.modules.scene.presentation_api;
    import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
    import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;

    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    scope (exit) context.destroy();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    memory = new MemoryResourceProvider;
    memory.define(tintDefinition());
    memory.define(swapDefinition());
    memory.add("shaders/tint.frag.spv", cast(const(ubyte)[]) read("modules/shader/tests/tint.frag.spv"));
    memory.add("shaders/swap.frag.spv", cast(const(ubyte)[]) read("modules/shader/tests/swap.frag.spv"));
    ShaderDefinition compute;
    compute.identifier = "scale_offset";
    compute.kind = ShaderKind.compute;
    compute.stages = [ShaderStageProgram(ShaderStage.compute, "memory://shaders/scale_offset.spv")];
    compute.compute.localSize = [4, 1, 1];
    compute.compute.bindings = [ShaderBinding(0, ShaderBindingKind.storageBuffer, ShaderBindingAccess.readWrite)];
    compute.parameterBlockSize = 12;
    compute.parameters = [ShaderParameter("count", ShaderParameterType.uint32, 0, 1, [4]),
        ShaderParameter("scale", ShaderParameterType.float32, 4, 1, [2]),
        ShaderParameter("offset", ShaderParameterType.float32, 8, 1, [1])];
    memory.define(compute);
    memory.add("shaders/scale_offset.spv", cast(const(ubyte)[]) read("modules/math/tests/scale_offset.spv"));
    memory.add("scenes/box.x3d", bytesOf(boxX3d));
    assert(context.resources().add("memory", memory));
    context.contentTrust().recordProviderOrigin("memory",
        ContentOrigin(NativeModuleSource.installedGame, "bluelava.test.game", false));
    foreach (descriptor; [sulfurSceneModuleDescriptor(context), sulfurGraphicsModuleDescriptor(context),
        sulfurShaderModuleDescriptor(context), sulfurScenePresentationModuleDescriptor(context)])
        assert(context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(context.modules().activateCapabilities([shaderCapability, scenePresentationCapability]) ==
        ModuleActivationStatus.success);
    auto presentations =
        cast(ScenePresentationCapability) context.modules().capabilityProvider(scenePresentationCapability);
    auto graphics = cast(SulfurGraphicsAccess) context.modules().capabilityProvider(graphicsCapability);
    auto scenes = cast(SceneEntityAssociation) context.modules().capabilityProvider(sceneCapability);
    auto shaders = cast(ShaderEntityAssociation) context.modules().capabilityProvider(shaderCapability);
    assert(presentations !is null && graphics !is null && scenes !is null && shaders !is null);
    Domain domain = manualDomain(context);

    EntityReference box = createEntity(domain, 1);
    assert(domain.components().attach(box, SceneInstanceComponent("memory://scenes/box.x3d")) ==
        ComponentStatus.success);
    SceneInstanceHandle instance = scenes.entityInstance(box);
    assert(instance.isValid());

    OffscreenTargetDescription target;
    target.extent = GraphicsExtent(drawSide, drawSide);
    ScenePresentationDescription plain;
    plain.clearColor = [0, 0, 1, 1];
    plain.drawBackground = false;
    ScenePresentationDescription swapped = plain;
    swapped.postProcessShaders = ["memory://swap"];
    ScenePresentationHandle plainPresentation, swappedPresentation;
    GraphicsHandle plainSurface, swappedSurface;
    ScenePresentationFailure failure;
    assert(presentations.presentOffscreen(instance, target, plain, plainPresentation, plainSurface, failure) ==
        ScenePresentationStatus.success, failure.describe());
    assert(presentations.presentOffscreen(instance, target, swapped, swappedPresentation, swappedSurface,
        failure) == ScenePresentationStatus.success, failure.describe());

    auto graphicsBuffers = cast(GraphicsCapability) graphics;
    auto computations = cast(GraphicsShaderWorkloads) shaders;
    assert(computations !is null);
    float[4] numbers = [1, 2, 3, 4];
    auto sharedBuffer = graphicsBuffers.createBuffer(numbers.sizeof, GraphicsBufferUsage.storage | GraphicsBufferUsage.vertex);
    assert(sharedBuffer.value != 0);
    assert(graphicsBuffers.writeBuffer(sharedBuffer, 0, cast(const(ubyte)[]) numbers[]));
    GraphicsShaderHandle workload;
    ShaderFailure graphicsComputeFailure;
    assert(computations.createGraphicsCompute("memory://scale_offset", null, workload, graphicsComputeFailure) ==
        ShaderStatus.success, graphicsComputeFailure.describe());
    assert(computations.dispatchGraphicsCompute(workload, [1, 1, 1], [GraphicsShaderBufferBinding(0, sharedBuffer)],
        null, graphicsComputeFailure) == ShaderStatus.success, graphicsComputeFailure.describe());
    assert(computations.waitGraphicsCompute(workload, graphicsComputeFailure) == ShaderStatus.success,
        graphicsComputeFailure.describe());
    assert(graphicsBuffers.readBuffer(sharedBuffer, 0, cast(ubyte[]) numbers[]));
    assert(numbers == [3.0f, 5.0f, 7.0f, 9.0f]);

    GraphicsShaderHandle doubling;
    assert(computations.createGraphicsCompute("memory://scale_offset", null, doubling, graphicsComputeFailure) ==
        ShaderStatus.success, graphicsComputeFailure.describe());
    assert(computations.setGraphicsComputeParameter(doubling, "offset", [0], graphicsComputeFailure) ==
        ShaderStatus.success, graphicsComputeFailure.describe());
    const sharedBinding = [GraphicsShaderBufferBinding(0, sharedBuffer)];
    // The shader computes value * 2 + 1 and value * 2, so another order gives another result.
    assert(computations.dispatchGraphicsComputeBatch([
        GraphicsComputeStage(workload, [1, 1, 1], sharedBinding),
        GraphicsComputeStage(doubling, [1, 1, 1], sharedBinding),
        GraphicsComputeStage(workload, [1, 1, 1], sharedBinding),
    ], graphicsComputeFailure) == ShaderStatus.success, graphicsComputeFailure.describe());
    assert(computations.waitGraphicsCompute(doubling, graphicsComputeFailure) == ShaderStatus.success,
        graphicsComputeFailure.describe());
    assert(graphicsBuffers.readBuffer(sharedBuffer, 0, cast(ubyte[]) numbers[]));
    assert(numbers == [29.0f, 45.0f, 61.0f, 77.0f]);
    assert(computations.dispatchGraphicsComputeBatch(null, graphicsComputeFailure) ==
        ShaderStatus.invalidDefinition);
    assert(computations.dispatchGraphicsComputeBatch([
        GraphicsComputeStage(workload, [1, 1, 1], sharedBinding),
        GraphicsComputeStage(GraphicsShaderHandle(ulong.max), [1, 1, 1], sharedBinding),
    ], graphicsComputeFailure) == ShaderStatus.resourceUnavailable);
    assert(graphicsComputeFailure.subject == "stage 1");
    assert(graphicsBuffers.readBuffer(sharedBuffer, 0, cast(ubyte[]) numbers[]));
    assert(numbers == [29.0f, 45.0f, 61.0f, 77.0f]);
    assert(computations.destroyGraphicsCompute(doubling));
    assert(computations.destroyGraphicsCompute(workload));
    assert(graphicsBuffers.destroyBuffer(sharedBuffer));

    enum uint center = drawSide / 2;
    frame(context);
    ubyte[4] drawn = drawnPixel(graphics, plainSurface, center, center);
    assert(drawn[0] > 200 && drawn[1] < 60 && drawn[2] < 60, "the box is not drawn red");
    assert(drawnPixel(graphics, plainSurface, 0, 0) == [0, 0, 255, 255]);
    // The swap shader exchanges red and blue: the red box turns blue and the blue background red.
    drawn = drawnPixel(graphics, swappedSurface, center, center);
    assert(drawn[0] < 60 && drawn[1] < 60 && drawn[2] > 200, "the post-processing shader did not run");
    drawn = drawnPixel(graphics, swappedSurface, 0, 0);
    assert(drawn[0] > 200 && drawn[1] < 60 && drawn[2] < 60);
    assert(presentations.setPostProcessParameter(swappedPresentation, 0, "amount", [0], failure) ==
        ScenePresentationStatus.success, failure.describe());
    frame(context);
    assert(drawnPixel(graphics, swappedSurface, 0, 0) == [0, 0, 255, 255]);

    ubyte[4] previewGreen, previewWhite;
    // The editor changes parameters on the same program and presentation.
    {
        import bluelava.modules.scene.presentation_sulfur_provider : SulfurScenePresentationModule;
        import bluelava.modules.scene.sulfur_provider : SulfurSceneAccess;
        auto preview = cast(SulfurScenePresentationModule) presentations;
        auto native = (cast(SulfurSceneAccess) scenes).nativeInstance(instance);
        uint[] meshes;
        foreach (uint i; 0 .. sulfur_scene_instance_get_asset(native).node_count)
            if (sulfur_scene_node_mesh(native, i) !is null) meshes ~= i;
        auto code = cast(immutable(ubyte)[]) read("modules/shader/tests/tint.frag.spv");
        auto original = drawnPixel(graphics, plainSurface, center, center);
        assert(preview.previewFragment(plainPresentation, meshes, -1, code, null, [0f, 1f, 0f, 1f]));
        frame(context);
        auto green = drawnPixel(graphics, plainSurface, center, center);
        previewGreen = green;
        import std.conv : to;
        assert(green[0] < 60 && green[1] > 200 && green[2] < 60, green.to!string);
        assert(preview.previewFragment(plainPresentation, meshes, -1, code, null, [1f, 1f, 1f, 1f]));
        frame(context);
        auto white = drawnPixel(graphics, plainSurface, center, center);
        previewWhite = white;
        assert(white[0] > 200 && white[1] > 200 && white[2] > 200, white.to!string);
        assert(preview.previewFragment(plainPresentation, meshes, -1, null, null, [0f, 0f, 0f, 0f]));
        frame(context);
        assert(drawnPixel(graphics, plainSurface, center, center) == original);
    }

    // The tint shader's default color is green, which the swap leaves green.
    assert(domain.components().attach(box, ShaderMaterialComponent("memory://tint")) == ComponentStatus.success);
    frame(context);
    drawn = drawnPixel(graphics, plainSurface, center, center);
    assert(drawn == previewGreen, "the entity shader and the green preview differ");
    drawn = drawnPixel(graphics, swappedSurface, center, center);
    assert(drawn[0] < 60 && drawn[1] > 200 && drawn[2] < 60);
    assert(drawnPixel(graphics, plainSurface, 0, 0) == [0, 0, 255, 255]);

    ShaderFailure shaderFailure;
    assert(shaders.setParameter(box, "color", [1, 1, 1, 1], shaderFailure) == ShaderStatus.success);
    frame(context);
    drawn = drawnPixel(graphics, plainSurface, center, center);
    assert(drawn == previewWhite, "the entity shader and the white preview differ");

    assert(domain.components().remove!ShaderMaterialComponent(box) == ComponentStatus.success);
    frame(context);
    drawn = drawnPixel(graphics, plainSurface, center, center);
    assert(drawn[0] > 200 && drawn[1] < 60 && drawn[2] < 60, "removing the component did not restore the material");

    auto bufferTint = tintDefinition();
    bufferTint.identifier = "buffer-tint";
    bufferTint.stages[0].program = "memory://shaders/tint_buffer.frag.spv";
    bufferTint.drawBuffers = [ShaderDrawBuffer(0, ShaderBindingKind.storageBuffer)];
    memory.define(bufferTint);
    auto bufferSwap = swapDefinition();
    bufferSwap.identifier = "buffer-swap";
    bufferSwap.stages[0].program = "memory://shaders/swap_buffer.frag.spv";
    bufferSwap.drawBuffers = [ShaderDrawBuffer(0, ShaderBindingKind.uniformBuffer, "memory://buffers/blend")];
    memory.define(bufferSwap);
    foreach (name; ["tint", "swap"])
        memory.add("shaders/" ~ name ~ "_buffer.frag.spv",
            cast(const(ubyte)[]) read("modules/shader/tests/" ~ name ~ "_buffer.frag.spv"));
    assert(presentations.destroyPresentation(swappedPresentation));
    swapped.postProcessShaders = ["memory://buffer-swap"];
    assert(presentations.presentOffscreen(instance, target, swapped, swappedPresentation, swappedSurface,
        failure) == ScenePresentationStatus.success, failure.describe());
    assert(domain.components().attach(box, ShaderMaterialComponent("memory://buffer-tint")) == ComponentStatus.success);
    assert(shaders.setParameter(box, "color", [1, 1, 1, 1], shaderFailure) == ShaderStatus.success);
    float[4] red = [1, 0, 0, 1];
    memory.add("buffers/blend", cast(const(ubyte)[]) red[]);
    auto tintBuffer = graphicsBuffers.createBuffer(red.sizeof, GraphicsBufferUsage.storage);
    assert(graphicsBuffers.writeBuffer(tintBuffer, 0, cast(const(ubyte)[]) red[]));
    auto blendBuffer = graphicsBuffers.createBuffer(red.sizeof, GraphicsBufferUsage.uniform);
    assert(graphicsBuffers.writeBuffer(blendBuffer, 0, cast(const(ubyte)[]) red[]));
    auto tintBinding = GraphicsDrawBufferBinding(0, tintBuffer, 0, red.sizeof);
    auto blendBinding = GraphicsDrawBufferBinding(0, blendBuffer, 0, red.sizeof, GraphicsBufferUsage.uniform);
    foreach (presentation; [plainPresentation, swappedPresentation])
        assert(presentations.setEntityShaderBuffers(presentation, box, [tintBinding], failure) ==
            ScenePresentationStatus.success, failure.describe());
    frame(context);
    assert(drawnPixel(graphics, plainSurface, center, center) == [255, 0, 0, 255]);
    assert(drawnPixel(graphics, swappedSurface, center, center) == [0, 0, 255, 255]);

    float[4] green = [0, 1, 0, 1];
    assert(graphicsBuffers.writeBuffer(blendBuffer, 0, cast(const(ubyte)[]) green[]));
    assert(presentations.setPostProcessBuffers(swappedPresentation, 0, [blendBinding], failure) ==
        ScenePresentationStatus.success, failure.describe());
    auto replacement = graphicsBuffers.createBuffer(green.sizeof, GraphicsBufferUsage.storage);
    assert(graphicsBuffers.writeBuffer(replacement, 0, cast(const(ubyte)[]) green[]));
    tintBinding.buffer = replacement;
    assert(presentations.setEntityShaderBuffers(plainPresentation, box, [tintBinding], failure) ==
        ScenePresentationStatus.success, failure.describe());
    frame(context);
    assert(drawnPixel(graphics, plainSurface, center, center) == [0, 255, 0, 255]);
    assert(drawnPixel(graphics, swappedSurface, center, center) == [255, 0, 0, 255]);

    assert(computations.createGraphicsCompute("memory://scale_offset", null, workload, graphicsComputeFailure) ==
        ShaderStatus.success, graphicsComputeFailure.describe());
    assert(computations.setGraphicsComputeParameter(workload, "scale", [0], graphicsComputeFailure) ==
        ShaderStatus.success);
    assert(computations.dispatchGraphicsCompute(workload, [1, 1, 1], [GraphicsShaderBufferBinding(0, replacement)],
        null, graphicsComputeFailure) == ShaderStatus.success, graphicsComputeFailure.describe());
    assert(graphicsBuffers.invalidate(plainSurface));
    frame(context);
    assert(drawnPixel(graphics, plainSurface, center, center) == [255, 255, 255, 255]);
    assert(computations.destroyGraphicsCompute(workload));
}
