// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.math.sulfur_provider_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.core.resource;
import bluelava.core.scripting : ScriptApiSurface, ScriptFunction;
import bluelava.modules.math.api;
import bluelava.modules.math.sulfur_provider;
import bluelava.modules.shader.script;
import bluelava.sulfur.native;
import core.stdc.string : strlen;
import std.file : read;
import std.conv : to;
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

/// `tests/scale_offset.comp`: values[i] = values[i] * scale + offset for each element, in place.
private ShaderDefinition scaleOffsetDefinition()
{
    ShaderDefinition definition;
    definition.identifier = "scale_offset";
    definition.kind = ShaderKind.compute;
    definition.stages = [ShaderStageProgram(ShaderStage.compute, "memory://shaders/scale_offset.spv")];
    definition.compute.localSize = [4, 1, 1];
    definition.compute.bindings = [ShaderBinding(0, ShaderBindingKind.storageBuffer, ShaderBindingAccess.readWrite)];
    definition.parameterBlockSize = 12;
    definition.parameters = [ShaderParameter("count", ShaderParameterType.uint32, 0),
        ShaderParameter("scale", ShaderParameterType.float32, 4, 1, [1]),
        ShaderParameter("offset", ShaderParameterType.float32, 8, 1, [0])];
    return definition;
}

import bluelava.core.development;

private final class WorkProbe : FrameProfiler, SimulationProfiler
{
    WorkMetrics metrics;
    WorkTicket completed;
    ulong submitted;
    string status;
    void enter(ProfileSection section) {}
    void leave() {}
    ulong cpuNow() { return 0; }
    void invocation(SystemOrigin origin, ulong wall, ulong before, ulong after, bool parallel) {}
    WorkTicket submit(SystemOrigin origin, string kind, string name)
    {
        return WorkTicket(1, ++submitted, 1, origin, kind, name);
    }
    void complete(WorkTicket ticket, string status, WorkMetrics metrics)
    {
        completed = ticket;
        this.status = status;
        this.metrics = metrics;
    }
}

private enum domainIdentifier = "bluelava.test.compute";

unittest
{
    auto context = EngineContext.create();
    scope (exit) context.destroy();
    assert(context.modules().registerDescriptor(sulfurMathModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().activateCapabilities([mathCapability]) == ModuleActivationStatus.success);
    auto math = cast(MathCapability) context.modules().capabilityProvider(mathCapability);
    assert((cast(SulfurMathModule) math).participantIdentifier() == "bluelava.compute.sulfur");
    MathWorkloadHandle workload;
    ComputeFailure failure;
    assert(math.submitArrayOperation(MathArrayOperation.add, [1.0, 2.0], [10.0, 20.0], workload, failure) ==
        ComputeStatus.success, failure.describe());
    double[] values;
    assert(math.waitArrayOperation(workload, values, failure) == ComputeStatus.success, failure.describe());
    assert(values == [11.0, 22.0]);
    assert(math.waitArrayOperation(workload, values, failure) == ComputeStatus.workloadNotFound);
    auto observer = new WorkProbe;
    context.development().profiler = observer;
    assert(math.submitArrayOperation(MathArrayOperation.add, [1.0, 2.0], [10.0, 20.0], workload, failure) ==
        ComputeStatus.success);
    assert(observer.submitted == 1 && !observer.completed.id);
    assert(math.waitArrayOperation(workload, values, failure) == ComputeStatus.success);
    assert(values == [11.0, 22.0]);
    assert(observer.completed.kind == "Math" && observer.metrics.path.length && observer.status.length);
    assert(observer.metrics.elapsed != WorkMetrics.unknown);
}

/// A headless context with the compute provider active and no graphics module. The `memory` provider
/// is trusted as installed game content unless `trusted` is false.
private EngineContext computeContext(bool trusted = true)
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    MemoryResourceProvider memory = new MemoryResourceProvider;
    memory.add("shaders/scale_offset.spv", cast(const(ubyte)[]) read("modules/math/tests/scale_offset.spv"));
    memory.define(scaleOffsetDefinition());
    ShaderDefinition graphics;
    graphics.identifier = "graphics";
    graphics.kind = ShaderKind.geometry;
    graphics.stages = [ShaderStageProgram(ShaderStage.fragment, "memory://shaders/scale_offset.spv")];
    memory.define(graphics);
    ShaderDefinition mismatched = scaleOffsetDefinition();
    mismatched.identifier = "mismatched";
    mismatched.compute.localSize = [8, 1, 1];
    memory.define(mismatched);
    ShaderDefinition exotic = scaleOffsetDefinition();
    exotic.identifier = "exotic";
    exotic.compute.requiredFeatures = ["no_such_feature"];
    memory.define(exotic);
    assert(context.resources().add("memory", memory));
    if (trusted)
        context.contentTrust().recordProviderOrigin("memory",
            ContentOrigin(NativeModuleSource.installedGame, "bluelava.test.game", false));
    assert(context.modules().registerDescriptor(sulfurMathModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(context.modules().activateCapabilities([computeCapability]) == ModuleActivationStatus.success);
    return context;
}

private ComputeCapability computeOf(EngineContext context)
{
    auto compute = cast(ComputeCapability) context.modules().capabilityProvider(computeCapability);
    assert(compute !is null);
    return compute;
}

private ComputeBufferHandle valuesBuffer(ComputeCapability compute, const(float)[] values)
{
    ComputeBufferHandle buffer;
    ComputeFailure failure;
    assert(compute.createBuffer(ComputeBufferDescription(values.length * float.sizeof), buffer, failure) ==
        ComputeStatus.success, failure.describe());
    assert(compute.writeBuffer(buffer, 0, cast(const(ubyte)[]) values, failure) == ComputeStatus.success,
        failure.describe());
    return buffer;
}

private float[] readValues(ComputeCapability compute, ComputeBufferHandle buffer, size_t count)
{
    auto values = new float[count];
    ComputeFailure failure;
    assert(compute.readBuffer(buffer, 0, cast(ubyte[]) values, failure) == ComputeStatus.success, failure.describe());
    return values;
}

private void frame(EngineContext context)
{
    assert(context.requestRender() == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
}

// A compute program is a shader definition resource whose SPIR-V Sulfur validates. An on-demand
// workload runs once on the next runtime tick after each request, with its parameters as push
// constants. Neither the buffer nor the workload names a device.
unittest
{
    EngineContext context = computeContext();
    scope (exit) context.destroy();
    ComputeCapability compute = computeOf(context);
    ComputeBufferHandle buffer = valuesBuffer(compute, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);

    ComputeWorkloadHandle workload;
    ComputeFailure failure;
    ComputeWorkloadDescription description;
    description.program = "memory://scale_offset";
    description.bindings = [ComputeBufferBinding(0, buffer)];
    description.workgroups = [2, 1, 1];
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.success, failure.describe());
    assert(compute.setParameter(workload, "count", [8], failure) == ComputeStatus.success);
    assert(compute.setParameter(workload, "scale", [2], failure) == ComputeStatus.success);
    assert(compute.setParameter(workload, "offset", [1], failure) == ComputeStatus.success);

    frame(context);
    assert(compute.dispatchCount(workload) == 0);
    assert(compute.dispatch(workload, failure) == ComputeStatus.success);
    frame(context);
    assert(compute.dispatchCount(workload) == 1);
    assert(readValues(compute, buffer, 10) == [1, 3, 5, 7, 9, 11, 13, 15, 8, 9]);
    frame(context);
    assert(compute.dispatchCount(workload) == 1);

    assert(!compute.destroyBuffer(buffer));
    assert(compute.destroyWorkload(workload));
    assert(compute.destroyBuffer(buffer));
}

// A domain's every-tick workloads run while the domain runs, after its systems, and are destroyed
// with it. Workloads due in one tick run in creation order, each seeing the writes before it.
unittest
{
    EngineContext context = computeContext();
    scope (exit) context.destroy();
    ComputeCapability compute = computeOf(context);
    ComputeBufferHandle buffer = valuesBuffer(compute, [1, 1, 1, 1]);

    DomainConfig config;
    config.identifier = domainIdentifier;
    config.name = domainIdentifier;
    config.description = "Compute test domain";
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);

    ComputeWorkloadDescription description;
    description.program = "memory://scale_offset";
    description.bindings = [ComputeBufferBinding(0, buffer)];
    description.schedule = ComputeSchedule.everyTick;
    description.domain = domainIdentifier;
    ComputeWorkloadHandle doubling, adding;
    ComputeFailure failure;
    assert(compute.createWorkload(description, doubling, failure) == ComputeStatus.success, failure.describe());
    assert(compute.createWorkload(description, adding, failure) == ComputeStatus.success, failure.describe());
    assert(compute.setParameter(doubling, "count", [4], failure) == ComputeStatus.success);
    assert(compute.setParameter(doubling, "scale", [2], failure) == ComputeStatus.success);
    assert(compute.setParameter(adding, "count", [4], failure) == ComputeStatus.success);
    assert(compute.setParameter(adding, "offset", [3], failure) == ComputeStatus.success);

    frame(context);
    assert(compute.dispatchCount(doubling) == 0);
    assert(domain.start() == DomainStatus.success);
    frame(context);
    assert(readValues(compute, buffer, 4) == [5, 5, 5, 5]);
    auto observer = new WorkProbe;
    context.development().profiler = observer;
    frame(context);
    assert(observer.completed.kind == "Compute" && observer.completed.origin.domain == domainIdentifier);
    assert(observer.metrics.host != WorkMetrics.unknown);
    assert(readValues(compute, buffer, 4) == [13, 13, 13, 13]);
    ComputeExecutionHandle execution;
    assert(compute.submitBatch([doubling, adding], execution, failure) == ComputeStatus.success, failure.describe());
    assert(!compute.destroyWorkload(doubling));
    assert(compute.waitExecution(execution, failure) == ComputeStatus.success, failure.describe());
    assert(observer.completed.kind == "Compute batch" && observer.metrics.host != WorkMetrics.unknown);
    assert(readValues(compute, buffer, 4) == [29, 29, 29, 29]);
    assert(domain.pause() == DomainStatus.success);
    frame(context);
    assert(compute.dispatchCount(adding) == 3);

    assert(domain.destroy() == DomainStatus.success);
    assert(compute.dispatchCount(doubling) == 0);
    assert(!compute.destroyWorkload(doubling));
    assert(compute.destroyBuffer(buffer));
}

// Programs, bindings and workgroup counts are checked when a workload is created, and the failure
// says why. Sulfur refuses a definition whose local size its SPIR-V does not declare.
unittest
{
    EngineContext context = computeContext();
    scope (exit) context.destroy();
    ComputeCapability compute = computeOf(context);
    ComputeBufferHandle buffer = valuesBuffer(compute, [1, 2, 3, 4]);
    ComputeWorkloadHandle workload;
    ComputeFailure failure;

    ComputeWorkloadDescription description;
    description.program = "memory://absent";
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.programUnavailable);
    description.program = "memory://graphics";
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidProgram);
    assert(failure.describe() == "compute 'memory://graphics': invalid program: the definition " ~
        "is a geometry shader, not a compute shader", failure.describe());
    description.program = "memory://exotic";
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidProgram);
    assert(failure.reason == "unknown device feature 'no_such_feature'", failure.reason);

    description.program = "memory://mismatched";
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidProgram, failure.describe());
    assert(failure.reason == "Sulfur Compute rejected the program: Invalid computational program", failure.reason);

    description.program = "memory://scale_offset";
    description.workgroups = [1, 0, 1];
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidDescription);
    assert(failure.reason == "a workload needs at least one workgroup in each dimension", failure.reason);
    description.workgroups = [1, 1, 1];
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidDescription);
    assert(failure.reason == "binding 0 is not bound", failure.reason);
    description.bindings = [ComputeBufferBinding(0, buffer, 16)];
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidDescription);
    assert(failure.reason == "binding 0 needs a nonempty range within its buffer", failure.reason);
    description.bindings = [ComputeBufferBinding(0, ComputeBufferHandle(99))];
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.bufferNotFound);
    description.bindings = [ComputeBufferBinding(0, buffer), ComputeBufferBinding(3, buffer)];
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.invalidDescription);
    description.bindings = [ComputeBufferBinding(0, buffer)];
    description.domain = "bluelava.test.missing";
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.domainNotFound);
    description.domain = null;
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.success, failure.describe());

    assert(compute.setParameter(workload, "scale", [float.infinity], failure) == ComputeStatus.invalidParameter);
    assert(compute.setParameter(workload, "speed", [1], failure) == ComputeStatus.parameterNotFound);
    assert(compute.setParameter(ComputeWorkloadHandle(99), "scale", [1], failure) == ComputeStatus.workloadNotFound);
    ubyte[4] outside;
    assert(compute.readBuffer(buffer, 16, outside[], failure) == ComputeStatus.invalidDescription);
}

// Scripts read and write workload parameters through the shader surface by the workload's handle.
unittest
{
    EngineContext context = computeContext();
    scope (exit) context.destroy();
    ComputeCapability compute = computeOf(context);
    ComputeBufferHandle buffer = valuesBuffer(compute, [1, 2, 3, 4]);
    ComputeWorkloadDescription description;
    description.program = "memory://scale_offset";
    description.bindings = [ComputeBufferBinding(0, buffer)];
    ComputeWorkloadHandle workload;
    ComputeFailure failure;
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.success, failure.describe());

    ScriptFunction[] functions = new ScriptShaderApi(context, null, compute).functions();
    assert(functions.length == 3);
    foreach (function_; functions)
        assert(function_.surface == ScriptApiSurface.shader);
    sulfur_embed_value workloadId = integerValue(cast(long) workload.value);
    ScriptCallResult set = invoke(functions, "compute_set_parameter", workloadId, textValue("scale"), floatValue(3));
    assert(set.status == SULFUR_STATUS_SUCCESS, set.message);
    ScriptCallResult scale = invoke(functions, "compute_parameter", workloadId, textValue("scale"));
    assert(scale.status == SULFUR_STATUS_SUCCESS && scale.value.as.f64 == 3);
    ScriptCallResult missing = invoke(functions, "compute_parameter", integerValue(99), textValue("scale"));
    assert(missing.message == "compute_parameter: compute: workload not found: no workload 99", missing.message);
}

// Compute programs run only from providers whose content the trust policy permits.
unittest
{
    EngineContext context = computeContext(false);
    scope (exit) context.destroy();
    ComputeCapability compute = computeOf(context);
    ComputeWorkloadDescription description;
    description.program = "memory://scale_offset";
    ComputeWorkloadHandle workload;
    ComputeFailure failure;
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.untrusted);
    assert(failure.reason.indexOf("no recorded content origin") >= 0, failure.reason);
}

// Buffers stay with Sulfur between executions: a workload dispatched on many ticks keeps working on
// the same data without the application reading or writing it in between.
unittest
{
    EngineContext context = computeContext();
    scope (exit) context.destroy();
    ComputeCapability compute = computeOf(context);
    enum size_t elementCount = 1 << 16;
    auto initial = new float[elementCount];
    initial[] = 1;
    ComputeBufferHandle values = valuesBuffer(compute, initial);

    ComputeWorkloadDescription description;
    description.program = "memory://scale_offset";
    description.bindings = [ComputeBufferBinding(0, values)];
    description.workgroups = [cast(uint) (elementCount / 4), 1, 1];
    description.schedule = ComputeSchedule.everyTick;
    ComputeWorkloadHandle workload;
    ComputeFailure failure;
    assert(compute.createWorkload(description, workload, failure) == ComputeStatus.success, failure.describe());
    assert(compute.setParameter(workload, "count", [elementCount], failure) == ComputeStatus.success);
    assert(compute.setParameter(workload, "offset", [0.5], failure) == ComputeStatus.success);
    foreach (tick; 0 .. 8)
        frame(context);
    assert(compute.dispatchCount(workload) == 8);
    float[] result = readValues(compute, values, elementCount);
    foreach (index, value; result)
        assert(value == 5, "element " ~ index.to!string ~ " is " ~ value.to!string);
    assert(compute.destroyWorkload(workload));
}

// The Math provider runs on the dedicated server, which activates no graphics, window or UI module.
unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    scope (exit) context.destroy();
    ModuleDescriptor descriptor = sulfurMathModuleDescriptor(context);
    assert(descriptor.identifier == "bluelava.math.sulfur");
    assert(descriptor.displayName == "Sulfur Math");
    assert(descriptor.providedCapabilities == [mathCapability, computeCapability]);
    bool server;
    foreach (environment; descriptor.executionEnvironments)
        server = server || environment == ModuleExecutionEnvironment.server;
    assert(server && descriptor.requiredDependencies.length == 0 && descriptor.optionalDependencies.length == 0);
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
