// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.shader_model;

import std.conv : to;

/// What a shader program is used for.
enum ShaderKind
{
    /// Shades geometry: an entity's mesh sections or planar geometry.
    geometry,
    /// Reads completed frames and writes a full viewport.
    postProcess,
    /// A general-purpose compute program.
    compute,
}

/// A programmable stage.
enum ShaderStage
{
    compute,
    vertex,
    fragment,
}

enum ShaderBindingKind
{
    storageBuffer,
    uniformBuffer,
}

enum ShaderBindingAccess
{
    read,
    write,
    readWrite,
}

/// One buffer binding of a compute program's descriptor set 0.
struct ShaderBinding
{
    uint binding;
    ShaderBindingKind kind;
    ShaderBindingAccess access = ShaderBindingAccess.readWrite;
}

enum ShaderParameterType
{
    float32,
    int32,
    uint32,
}

/// A named value in the program's parameter block. `count` scalars of `type` start at byte
/// `offset`: 1 for a scalar, 2 to 4 for a vector, 16 for a 4x4 matrix.
struct ShaderParameter
{
    string name;
    ShaderParameterType type;
    uint offset;
    uint count = 1;
    /// Empty, or `count` values.
    double[] defaultValues;
}

/// One stage's compiled program: a precompiled SPIR-V resource and its entry point. `source` is
/// the identifier of the stage's source resource, retained for development tooling only; runtime
/// applications never read or compile it.
struct ShaderStageProgram
{
    ShaderStage stage;
    string program;
    string entryPoint = "main";
    string source;
}

/// One sampled texture of a geometry or post-processing program, bound to a combined sampler at
/// binding 0 of descriptor set `slot`. A post-processing program receives the frame it processes
/// in slot 0. `defaultTexture` is the resource identifier of the texture used when the consumer
/// binds none.
struct ShaderTextureBinding
{
    string name;
    uint slot;
    string defaultTexture;
}

struct ShaderDrawBuffer
{
    uint binding;
    ShaderBindingKind kind;
    string defaultResource;
}

/// What a compute program needs beyond its code.
struct ShaderComputeRequirements
{
    uint[3] localSize;
    uint sharedMemoryBytes;
    ShaderBinding[] bindings;
    /// Feature names, as Sulfur's `sulfur_compute_capabilities` fields name them. Sulfur runs the
    /// program only where they are available.
    string[] requiredFeatures;
}

/// Parameter block size of geometry and post-processing programs: the four floats Sulfur passes
/// to them as the `parameters` vector of its draw push constants.
enum uint graphicsShaderParameterBlockSize = 16;

/// Most textures a geometry or post-processing program samples.
enum uint graphicsShaderTextureLimit = 4;

/// An authored shader program: its kind, compiled stage programs, parameter declarations with
/// defaults, texture bindings and compute requirements. Definitions name resources; they hold no
/// code, and they do not depend on the graphics or compute provider that runs them. Sulfur
/// reflects no SPIR-V, so the definition declares the interface the code implements.
struct ShaderDefinition
{
    string identifier;
    string displayName;
    string description;
    ShaderKind kind;
    ShaderStageProgram[] stages;
    ShaderParameter[] parameters;
    uint parameterBlockSize;
    ShaderTextureBinding[] textures;
    ShaderComputeRequirements compute;
    ShaderDrawBuffer[] drawBuffers;

    /// The parameter named `name`, or null.
    const(ShaderParameter)* parameter(string name) const
    {
        foreach (ref candidate; parameters)
            if (candidate.name == name)
                return &candidate;
        return null;
    }

    /// The program of `stage`, or null.
    const(ShaderStageProgram)* stage(ShaderStage stage) const
    {
        foreach (ref candidate; stages)
            if (candidate.stage == stage)
                return &candidate;
        return null;
    }

    /// One more than the highest texture slot: the descriptor sets the program declares.
    uint textureCount() const
    {
        uint count;
        foreach (ref texture; textures)
            if (texture.slot + 1 > count)
                count = texture.slot + 1;
        return count;
    }
}

/// Source of authored shader definitions, such as a Wardrobe database's `shader` drawer.
interface ShaderDefinitionProvider
{
    bool shaderExists(string identifier);
    bool loadShaderDefinition(string identifier, out ShaderDefinition definition, out string error);
}

/// Checks the definition's structure: stages for its kind, the parameter block layout, texture
/// slots and compute requirements. A valid definition can still be refused by the provider that
/// runs it, for example when its code does not implement the declared interface.
bool validateShaderDefinition(const ref ShaderDefinition definition, out string reason)
{
    if (definition.identifier.length == 0)
        return invalid(reason, "the definition has no identifier");
    bool[ShaderStage] seen;
    foreach (ref stage; definition.stages)
    {
        if (stage.program.length == 0 || stage.entryPoint.length == 0)
            return invalid(reason, "the " ~ stage.stage.to!string ~ " stage needs a program resource and an entry point");
        if (stage.stage in seen)
            return invalid(reason, "the " ~ stage.stage.to!string ~ " stage appears twice");
        seen[stage.stage] = true;
        bool allowed = definition.kind == ShaderKind.compute
            ? stage.stage == ShaderStage.compute
            : stage.stage != ShaderStage.compute;
        if (!allowed)
            return invalid(reason, "a " ~ definition.kind.to!string ~ " shader cannot have a " ~
                stage.stage.to!string ~ " stage");
    }

    if (definition.kind == ShaderKind.compute)
    {
        if (definition.stage(ShaderStage.compute) is null)
            return invalid(reason, "a compute shader needs a compute stage");
        foreach (size; definition.compute.localSize)
            if (size == 0)
                return invalid(reason, "a compute shader needs a local size of three positive numbers");
        if (definition.textures.length != 0 || definition.drawBuffers.length != 0)
            return invalid(reason, "compute shaders use their own resource layout");
        foreach (index, ref binding; definition.compute.bindings)
            foreach (ref other; definition.compute.bindings[0 .. index])
                if (other.binding == binding.binding)
                    return invalid(reason, "binding " ~ binding.binding.to!string ~ " appears twice");
    }
    else
    {
        if (definition.stage(ShaderStage.fragment) is null)
            return invalid(reason, "a " ~ definition.kind.to!string ~ " shader needs a fragment stage");
        if (definition.compute != ShaderComputeRequirements.init)
            return invalid(reason, "compute requirements apply only to compute shaders");
        if (definition.parameterBlockSize > graphicsShaderParameterBlockSize)
            return invalid(reason, "a " ~ definition.kind.to!string ~ " shader has at most " ~
                graphicsShaderParameterBlockSize.to!string ~ " bytes of parameters");
        foreach (ref parameter; definition.parameters)
            if (parameter.type != ShaderParameterType.float32)
                return invalid(reason, "parameter '" ~ parameter.name ~ "' must be float32 in a " ~
                    definition.kind.to!string ~ " shader");
        foreach (index, ref texture; definition.textures)
        {
            if (texture.name.length == 0)
                return invalid(reason, "a texture binding has no name");
            if (texture.slot >= graphicsShaderTextureLimit)
                return invalid(reason, "texture '" ~ texture.name ~ "' uses slot " ~ texture.slot.to!string ~
                    "; slots are 0 to " ~ (graphicsShaderTextureLimit - 1).to!string);
            foreach (ref other; definition.textures[0 .. index])
                if (other.slot == texture.slot || other.name == texture.name)
                    return invalid(reason, "textures '" ~ other.name ~ "' and '" ~ texture.name ~
                        "' share a slot or a name");
        }
        if (definition.textures.length != definition.textureCount())
            return invalid(reason, "texture slots must be consecutive from 0");
        if (definition.kind == ShaderKind.postProcess && definition.textures.length == 0)
            return invalid(reason, "a post-processing shader samples the frame it processes in texture slot 0");
        foreach (index, ref buffer; definition.drawBuffers)
        {
            if (buffer.kind != ShaderBindingKind.uniformBuffer && buffer.kind != ShaderBindingKind.storageBuffer)
                return invalid(reason, "invalid draw buffer kind");
            foreach (ref previous; definition.drawBuffers[0 .. index])
                if (previous.binding == buffer.binding)
                    return invalid(reason, "draw buffer binding " ~ buffer.binding.to!string ~ " appears twice");
        }
    }

    if (definition.parameterBlockSize % 4 != 0)
        return invalid(reason, "the parameter block size must be a multiple of 4");
    foreach (index, ref parameter; definition.parameters)
    {
        if (parameter.name.length == 0)
            return invalid(reason, "a parameter has no name");
        if (parameter.count == 0 || parameter.count > 16)
            return invalid(reason, "parameter '" ~ parameter.name ~ "' must have 1 to 16 values");
        if (parameter.offset % 4 != 0 ||
            cast(ulong) parameter.offset + 4UL * parameter.count > definition.parameterBlockSize)
            return invalid(reason, "parameter '" ~ parameter.name ~ "' does not fit the parameter block " ~
                "at a 4-byte aligned offset");
        if (parameter.defaultValues.length != 0 && parameter.defaultValues.length != parameter.count)
            return invalid(reason, "the default of '" ~ parameter.name ~ "' must hold " ~
                parameter.count.to!string ~ " values");
        foreach (value; parameter.defaultValues)
            if (!shaderParameterRepresentable(parameter.type, value))
                return invalid(reason, "the default of '" ~ parameter.name ~ "' does not fit its type");
        foreach (ref other; definition.parameters[0 .. index])
        {
            if (other.name == parameter.name)
                return invalid(reason, "parameter '" ~ parameter.name ~ "' appears twice");
            if (parameter.offset < other.offset + 4 * other.count && other.offset < parameter.offset + 4 * parameter.count)
                return invalid(reason, "parameters '" ~ other.name ~ "' and '" ~ parameter.name ~ "' overlap");
        }
    }
    return true;
}

/// Whether `value` can be stored in a parameter of `type` without loss of range or integrality.
bool shaderParameterRepresentable(ShaderParameterType type, double value)
{
    import std.math : isFinite;

    final switch (type)
    {
        case ShaderParameterType.float32:
            return isFinite(value) && value >= -float.max && value <= float.max;
        case ShaderParameterType.int32:
            return isFinite(value) && value == cast(double) cast(long) value && value >= int.min && value <= int.max;
        case ShaderParameterType.uint32:
            return isFinite(value) && value == cast(double) cast(long) value && value >= 0 && value <= uint.max;
    }
}

private bool invalid(ref string reason, string text)
{
    reason = text;
    return false;
}
