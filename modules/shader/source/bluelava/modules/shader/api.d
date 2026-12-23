// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.api;

public import bluelava.core.shader_model;
import bluelava.modules.graphics.api : GraphicsBufferHandle, GraphicsTextureHandle;
import std.conv : to;

enum shaderCapability = "bluelava.shader";

struct GraphicsShaderHandle
{
    ulong value;
}

struct GraphicsShaderImage
{
    uint binding;
    ShaderBindingAccess access = ShaderBindingAccess.read;
    bool writable;
}

struct GraphicsShaderBufferBinding
{
    uint binding;
    GraphicsBufferHandle buffer;
    ulong offset, size;
}

struct GraphicsShaderTextureBinding
{
    uint binding;
    GraphicsTextureHandle texture;
}

/// One dispatch of a graphics compute batch.
struct GraphicsComputeStage
{
    GraphicsShaderHandle workload;
    uint[3] workgroups;
    const(GraphicsShaderBufferBinding)[] buffers;
    const(GraphicsShaderTextureBinding)[] textures;
}

interface GraphicsShaderWorkloads
{
    ShaderStatus createGraphicsCompute(string identifier, const(GraphicsShaderImage)[] images,
        out GraphicsShaderHandle workload, out ShaderFailure failure);
    ShaderStatus setGraphicsComputeParameter(GraphicsShaderHandle workload, string name, const(double)[] values,
        out ShaderFailure failure);
    ShaderStatus dispatchGraphicsCompute(GraphicsShaderHandle workload, uint[3] workgroups,
        const(GraphicsShaderBufferBinding)[] buffers, const(GraphicsShaderTextureBinding)[] textures,
        out ShaderFailure failure);
    /// Submits `stages` in order in one call. Each stage sees the writes of the stages before it. A
    /// workload used by several stages runs with the same parameters in all of them. Stages that bind
    /// textures are submitted one by one, so earlier stages may have run when a later one fails.
    ShaderStatus dispatchGraphicsComputeBatch(const(GraphicsComputeStage)[] stages, out ShaderFailure failure);
    ShaderStatus waitGraphicsCompute(GraphicsShaderHandle workload, out ShaderFailure failure);
    bool destroyGraphicsCompute(GraphicsShaderHandle workload);
}

enum ShaderStatus
{
    success,
    resourceUnavailable,
    invalidDefinition,
    parameterNotFound,
    invalidParameter,
    entityNotFound,
    /// The provider cannot do this. The failure names the missing capability.
    unsupported,
    /// The content trust policy does not permit programs from the definition's provider.
    untrusted,
    failed,
}

/// Why a shader operation failed: the status, the definition or parameter it concerns and the reason.
struct ShaderFailure
{
    ShaderStatus status;
    string subject;
    string reason;

    string describe() const
    {
        string text = "shader";
        if (subject.length != 0)
            text ~= " '" ~ subject ~ "'";
        text ~= ": " ~ statusText(status);
        if (reason.length != 0)
            text ~= ": " ~ reason;
        return text;
    }

    private static string statusText(ShaderStatus status)
    {
        final switch (status)
        {
            case ShaderStatus.success: return "success";
            case ShaderStatus.resourceUnavailable: return "resource unavailable";
            case ShaderStatus.invalidDefinition: return "invalid definition";
            case ShaderStatus.parameterNotFound: return "parameter not found";
            case ShaderStatus.invalidParameter: return "invalid parameter";
            case ShaderStatus.entityNotFound: return "entity not found";
            case ShaderStatus.unsupported: return "unsupported";
            case ShaderStatus.untrusted: return "untrusted";
            case ShaderStatus.failed: return "failed";
        }
    }
}

/// The values of one program's parameters, laid out as its parameter block. Starts from the
/// definition's defaults; every other byte is zero.
struct ShaderParameterBlock
{
    private ubyte[] block;

    this(const ref ShaderDefinition definition)
    {
        block = new ubyte[definition.parameterBlockSize];
        foreach (ref parameter; definition.parameters)
            foreach (index, value; parameter.defaultValues)
                store(parameter, index, value);
    }

    /// The bytes passed to the program.
    const(ubyte)[] bytes() const
    {
        return block;
    }

    /// Replaces the parameter block bytes when `data` matches the block size.
    bool restoreBytes(const(ubyte)[] data)
    {
        if (data.length != block.length)
            return false;
        if (block.length != 0)
            block[] = data[];
        return true;
    }

    /// Writes all `count` values of the parameter named `name`.
    ShaderStatus set(const ref ShaderDefinition definition, string name, const(double)[] values,
        out ShaderFailure failure)
    {
        failure.subject = name;
        const(ShaderParameter)* parameter = definition.parameter(name);
        if (parameter is null)
            return fail(failure, ShaderStatus.parameterNotFound, "the program declares no such parameter");
        if (values.length != parameter.count)
            return fail(failure, ShaderStatus.invalidParameter, "expects " ~ to!string(parameter.count) ~
                " values, got " ~ to!string(values.length));
        foreach (value; values)
            if (!shaderParameterRepresentable(parameter.type, value))
                return fail(failure, ShaderStatus.invalidParameter, to!string(value) ~ " does not fit " ~
                    to!string(parameter.type));
        foreach (index, value; values)
            store(*parameter, index, value);
        failure = ShaderFailure.init;
        return ShaderStatus.success;
    }

    /// Reads all values of the parameter named `name`.
    ShaderStatus get(const ref ShaderDefinition definition, string name, out double[] values,
        out ShaderFailure failure) const
    {
        failure.subject = name;
        const(ShaderParameter)* parameter = definition.parameter(name);
        if (parameter is null)
            return fail(failure, ShaderStatus.parameterNotFound, "the program declares no such parameter");
        values = new double[parameter.count];
        foreach (index; 0 .. parameter.count)
        {
            const(ubyte)* slot = block.ptr + parameter.offset + 4 * index;
            final switch (parameter.type)
            {
                case ShaderParameterType.float32: values[index] = *cast(const(float)*) slot; break;
                case ShaderParameterType.int32: values[index] = *cast(const(int)*) slot; break;
                case ShaderParameterType.uint32: values[index] = *cast(const(uint)*) slot; break;
            }
        }
        failure = ShaderFailure.init;
        return ShaderStatus.success;
    }

    private void store(const ref ShaderParameter parameter, size_t index, double value)
    {
        ubyte* slot = block.ptr + parameter.offset + 4 * index;
        final switch (parameter.type)
        {
            case ShaderParameterType.float32: *cast(float*) slot = cast(float) value; break;
            case ShaderParameterType.int32: *cast(int*) slot = cast(int) value; break;
            case ShaderParameterType.uint32: *cast(uint*) slot = cast(uint) value; break;
        }
    }
}

private ShaderStatus fail(ref ShaderFailure failure, ShaderStatus status, string reason)
{
    failure.status = status;
    failure.reason = reason;
    return status;
}
