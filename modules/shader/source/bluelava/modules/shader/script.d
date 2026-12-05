// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.script;

import bluelava.core.context : EngineContext;
import bluelava.core.entity_model : Entity, EntityReference;
import bluelava.core.scripting;
import bluelava.modules.compute.api;
import bluelava.modules.shader.api;
import bluelava.modules.shader.entity_api;
import bluelava.sulfur.native;
import std.conv : to;

/// Shader surface of the script API: scripts read and write the parameters of the shader programs that
/// entities hold through `ShaderMaterialComponent`, and of compute workloads. Entities are addressed
/// by numeric `Domain.id()` and entity identifiers and workloads by their numeric handle, as in the rest
/// of the script API; scripts never receive programs, buffers or native handles, and choose no program
/// or buffer: which program an entity holds is component state, and workloads are created by the
/// engine or game code. Either association may be null, and its functions are then not offered. Pass
/// `functions()` to `ScriptRuntime.create` as additional functions; this object and the capabilities
/// must outlive that runtime.
final class ScriptShaderApi
{
    private EngineContext engine;
    private ShaderEntityAssociation shaders;
    private ComputeCapability compute;

    this(EngineContext engine, ShaderEntityAssociation shaders, ComputeCapability compute)
    {
        this.engine = engine;
        this.shaders = shaders;
        this.compute = compute;
    }

    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        ScriptFunction[] offered;
        if (shaders !is null)
            offered ~= [
                ScriptFunction(ScriptApiSurface.shader, "shader_set_parameter", null,
                    &scriptCallTrampoline!(ScriptShaderApi, "setShaderParameter", "shader_set_parameter"), self),
                ScriptFunction(ScriptApiSurface.shader, "shader_parameter", null,
                    &scriptCallTrampoline!(ScriptShaderApi, "shaderParameter", "shader_parameter"), self),
            ];
        if (compute !is null)
            offered ~= [
                ScriptFunction(ScriptApiSurface.shader, "compute_set_parameter", null,
                    &scriptCallTrampoline!(ScriptShaderApi, "setComputeParameter", "compute_set_parameter"), self),
                ScriptFunction(ScriptApiSurface.shader, "compute_parameter", null,
                    &scriptCallTrampoline!(ScriptShaderApi, "computeParameter", "compute_parameter"), self),
            ];
        return offered;
    }

    /// shader_set_parameter(domain, entity, name, value[, value...]): sets every value of the entity's
    /// program parameter.
    sulfur_status setShaderParameter(ref ScriptCall call)
    {
        EntityReference entity;
        string name;
        double[] values;
        if (!atLeast(call, 4) || !entityArgument(call, entity) || !call.text(2, name) || !numbers(call, 3, values))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        ShaderFailure failure;
        if (shaders.setParameter(entity, name, values, failure) != ShaderStatus.success)
            return call.failRuntime(failure.describe());
        return call.returnNothing();
    }

    /// shader_parameter(domain, entity, name[, index]): value `index` (default 0) of the entity's program
    /// parameter, as a number.
    sulfur_status shaderParameter(ref ScriptCall call)
    {
        EntityReference entity;
        string name;
        long index;
        if (!between(call, 3, 4) || !entityArgument(call, entity) || !call.text(2, name) ||
            (call.arguments.length == 4 && !call.integer(3, index)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        double[] values;
        ShaderFailure failure;
        if (shaders.parameter(entity, name, values, failure) != ShaderStatus.success)
            return call.failRuntime(failure.describe());
        return returnValue(call, values, index);
    }

    /// compute_set_parameter(workload, name, value[, value...]): sets every value of the workload's
    /// program parameter, used from its next dispatch.
    sulfur_status setComputeParameter(ref ScriptCall call)
    {
        ulong workload;
        string name;
        double[] values;
        if (!atLeast(call, 3) || !call.identifier(0, workload) || !call.text(1, name) || !numbers(call, 2, values))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        ComputeFailure failure;
        if (compute.setParameter(ComputeWorkloadHandle(workload), name, values, failure) != ComputeStatus.success)
            return call.failRuntime(failure.describe());
        return call.returnNothing();
    }

    /// compute_parameter(workload, name[, index]): value `index` (default 0) of the workload's program
    /// parameter, as a number.
    sulfur_status computeParameter(ref ScriptCall call)
    {
        ulong workload;
        string name;
        long index;
        if (!between(call, 2, 3) || !call.identifier(0, workload) || !call.text(1, name) ||
            (call.arguments.length == 3 && !call.integer(2, index)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        double[] values;
        ComputeFailure failure;
        if (compute.parameter(ComputeWorkloadHandle(workload), name, values, failure) != ComputeStatus.success)
            return call.failRuntime(failure.describe());
        return returnValue(call, values, index);
    }

    /// The live entity named by the domain and entity identifiers in arguments 0 and 1.
    private bool entityArgument(ref ScriptCall call, out EntityReference entity)
    {
        ulong domainId, entityId;
        if (!call.identifier(0, domainId) || !call.identifier(1, entityId))
            return false;
        foreach (domain; engine.domains().enumerate())
        {
            if (domain.id() != domainId)
                continue;
            Entity live;
            if (!domain.entities().lookup(entityId, live))
            {
                call.failRuntime("unknown entity " ~ to!string(entityId));
                return false;
            }
            entity = live.reference();
            return true;
        }
        call.failRuntime("unknown domain " ~ to!string(domainId));
        return false;
    }

    private static bool atLeast(ref ScriptCall call, size_t count)
    {
        if (call.arguments.length >= count)
            return true;
        call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects at least " ~ to!string(count) ~ " arguments");
        return false;
    }

    private static bool between(ref ScriptCall call, size_t minimum, size_t maximum)
    {
        if (call.arguments.length >= minimum && call.arguments.length <= maximum)
            return true;
        call.fail(SULFUR_EMBED_ERROR_CONVERSION, "expects " ~ to!string(minimum) ~ " or " ~ to!string(maximum) ~
            " arguments");
        return false;
    }

    private static bool numbers(ref ScriptCall call, size_t first, out double[] values)
    {
        values = new double[call.arguments.length - first];
        foreach (index; first .. call.arguments.length)
            if (!call.floating(index, values[index - first]))
                return false;
        return true;
    }

    private static sulfur_status returnValue(ref ScriptCall call, const(double)[] values, long index)
    {
        if (index < 0 || index >= cast(long) values.length)
            return call.failRuntime("the parameter has " ~ to!string(values.length) ~ " values");
        if (call.result !is null)
        {
            *call.result = sulfur_embed_value.init;
            call.result.kind = SULFUR_EMBED_F64;
            call.result.as.f64 = values[cast(size_t) index];
        }
        return SULFUR_STATUS_SUCCESS;
    }
}
