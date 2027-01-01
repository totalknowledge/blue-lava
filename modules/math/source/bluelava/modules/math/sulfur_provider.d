// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.math.sulfur_provider;

import bluelava.core.scripting : ScriptApiSurface, ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.shader.script : ScriptShaderApi;
import bluelava.core.context : EngineContext;
import bluelava.core.development : SimulationProfiler, runningSystem, WorkTicket, WorkMetrics;
import bluelava.core.domain : Domain, DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.domain_types : DomainLifecycleState;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import bluelava.modules.math.api;
import bluelava.modules.shader.api;
import bluelava.modules.shader.resource : loadShaderSource, ShaderSource, ShaderSourceAccess;
import bluelava.sulfur.native;
import core.memory : GC;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurMathModuleIdentifier = "bluelava.math.sulfur";

/// Resource cache class holding compute programs created by Sulfur Compute from shader definitions.
enum computeProgramResourceClass = "bluelava.compute.program";

/// Cached object of `computeProgramResourceClass`: Sulfur's program, its logical pipeline and the
/// definition they were created from.
final class ComputeProgram
{
    ShaderDefinition definition;
    sulfur_compute_program* native;
    sulfur_compute_pipeline* pipeline;
}

/// Creates compute programs from shader definition resources: the definition and its SPIR-V code are
/// read through the context's resource providers and cache, the code becomes a dependency, and Sulfur
/// validates and keeps its own copy of it. `sulfur_compute_prepare` gives each program one logical
/// pipeline, which names no device: Sulfur selects a compatible one when it executes. One cached
/// program serves every workload. Registered with the cache once and shared by every activation.
private final class ComputeProgramLoader : ResourceLoader
{
    private ShaderSourceAccess access;
    private ComputeFailure[string] failures;
    bool registered;
    uint classId;

    this(ShaderSourceAccess sourceAccess)
    {
        access = sourceAccess;
    }

    /// The reason the last load of `identifier` failed, removed once taken.
    bool takeFailure(string identifier, out ComputeFailure failure)
    {
        ComputeFailure* found = identifier in failures;
        if (found is null)
            return false;
        failure = *found;
        failures.remove(identifier);
        return true;
    }

    sulfur_status load(ref ResourceLoadContext context, string identifier, out void* object, out size_t residentBytes)
    {
        failures.remove(identifier);
        ShaderSource source;
        ShaderFailure shaderFailure;
        ShaderStatus loaded = loadShaderSource(context, access, identifier, source, shaderFailure);
        if (loaded != ShaderStatus.success)
        {
            failures[identifier] = ComputeFailure(loaded == ShaderStatus.resourceUnavailable
                ? ComputeStatus.programUnavailable : loaded == ShaderStatus.untrusted
                ? ComputeStatus.untrusted : ComputeStatus.invalidProgram, identifier, shaderFailure.reason);
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (source.definition.kind != ShaderKind.compute)
        {
            failures[identifier] = ComputeFailure(ComputeStatus.invalidProgram, identifier,
                "the definition is a " ~ to!string(source.definition.kind) ~ " shader, not a compute shader");
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_compute_binding_description[] bindings;
        foreach (binding; source.definition.compute.bindings)
        {
            sulfur_compute_binding_description native;
            native.binding = binding.binding;
            native.kind = binding.kind == ShaderBindingKind.uniformBuffer
                ? SULFUR_COMPUTE_UNIFORM_BUFFER : SULFUR_COMPUTE_STORAGE_BUFFER;
            final switch (binding.access)
            {
                case ShaderBindingAccess.read: native.access = SULFUR_COMPUTE_READ; break;
                case ShaderBindingAccess.write: native.access = SULFUR_COMPUTE_WRITE; break;
                case ShaderBindingAccess.readWrite: native.access = SULFUR_COMPUTE_READ_WRITE; break;
            }
            bindings ~= native;
        }

        sulfur_compute_program_description desc;
        foreach (feature; source.definition.compute.requiredFeatures)
        {
            if (!enableFeature(desc.required_features, feature))
            {
                failures[identifier] = ComputeFailure(ComputeStatus.invalidProgram, identifier,
                    "unknown device feature '" ~ feature ~ "'");
                return SULFUR_STATUS_INVALID_ARGUMENT;
            }
        }
        const(ubyte)[] code = source.stageCode(0);
        desc.spirv = code.ptr;
        desc.spirv_size = code.length;
        desc.entry_point = source.definition.stages[0].entryPoint.toStringz;
        desc.bindings = bindings.ptr;
        desc.binding_count = cast(uint) bindings.length;
        desc.push_constant_size = source.definition.parameterBlockSize;
        desc.local_size = source.definition.compute.localSize;
        desc.shared_memory_bytes = source.definition.compute.sharedMemoryBytes;

        auto program = new ComputeProgram;
        program.definition = source.definition;
        sulfur_status status = sulfur_compute_program_create(&desc, &program.native);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            failures[identifier] = ComputeFailure(ComputeStatus.invalidProgram, identifier,
                "Sulfur Compute rejected the program: " ~ statusText(status));
            return status;
        }
        status = sulfur_compute_prepare(program.native, &program.pipeline);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            cast(void) sulfur_compute_program_destroy(program.native);
            failures[identifier] = ComputeFailure(ComputeStatus.invalidProgram, identifier,
                "Sulfur Compute could not prepare the program: " ~ statusText(status));
            return status;
        }
        // The cache holds the object outside GC-visible memory.
        GC.addRoot(cast(void*) program);
        object = cast(void*) program;
        residentBytes = code.length;
        return SULFUR_STATUS_SUCCESS;
    }

    /// Returns `SULFUR_STATUS_RESOURCE_BUSY` while an execution still uses the program; the cache
    /// retries.
    sulfur_status destroy(void* object)
    {
        if (object is null)
            return SULFUR_STATUS_SUCCESS;
        auto program = cast(ComputeProgram) object;
        if (program.pipeline !is null)
        {
            sulfur_status released = sulfur_compute_pipeline_destroy(program.pipeline);
            if (released != SULFUR_STATUS_SUCCESS)
                return released;
            program.pipeline = null;
        }
        sulfur_status status = sulfur_compute_program_destroy(program.native);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        program.native = null;
        GC.removeRoot(object);
        return SULFUR_STATUS_SUCCESS;
    }

}

/// Sets the `sulfur_compute_capabilities` field named `name`.
private bool enableFeature(ref sulfur_compute_capabilities features, string name)
{
    static foreach (member; __traits(allMembers, sulfur_compute_capabilities))
    {
        if (name == member)
        {
            __traits(getMember, features, member) = true;
            return true;
        }
    }
    return false;
}

/// The `bluelava.math` and `bluelava.compute` provider over Sulfur. It needs no graphics, window or UI module and
/// selects no device: buffers are `sulfur_buffer`s from `sulfur_buffer_create`, and programs run
/// through their logical pipelines from `sulfur_compute_prepare`. Sulfur decides where each runs,
/// keeps buffers where they are processed and moves them when that changes. Due workloads run from
/// one runtime hook, one synchronous `sulfur_compute_execute` each, in creation order. Blue Lava adds
/// no queue, pipeline management or device logic; placement, transfers and synchronization are Sulfur's.
final class SulfurMathModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, ComputeCapability, MathCapability, PersistenceParticipant
{
    private static final class Buffer
    {
        ComputeBufferHandle handle;
        sulfur_buffer* native;
        ulong byteSize;
        ComputeBufferUsage usage = ComputeBufferUsage.storage;
        uint workloads;
    }

    private static final class Workload
    {
        ComputeWorkloadHandle handle;
        string programResource;
        ResourceHandle program;
        ComputeBufferBinding[] sourceBindings;
        sulfur_compute_buffer_binding[] bindings;
        Buffer[] buffers;
        ShaderParameterBlock parameters;
        uint[3] workgroups;
        ComputeSchedule schedule;
        Domain domain;
        bool requested;
        WorkTicket ticket;
        ulong dispatches;
        size_t executions;

        ComputeProgram compiled()
        {
            return cast(ComputeProgram) program.object();
        }
    }

    private static final class Execution
    {
        WorkTicket ticket;
        sulfur_compute_execution* native;
        sulfur_compute_batch batch;
        sulfur_compute_stage[] stages;
        Workload[] workloads;
    }

    private static final class MathWorkload
    {
        WorkTicket ticket;
        bool measured;
        sulfur_math_diagnostics diagnostics;
        sulfur_scheduler_native_job* native;
        const(double)[] left, right;
        double[] values;
        MathArrayOperation operation;
    }

    private EngineContext context;
    private ComputeProgramLoader loader;
    private Buffer[] buffers;
    private Workload[] workloads;
    private Execution[ulong] executions;
    private MathWorkload[ulong] mathWorkloads;
    private ulong nextHandle = 1;
    private sulfur_runtime_hook dispatchHook;
    private bool dispatchHookAdded;
    private sulfur_event_subscription domainSubscription;
    private bool domainSubscribed;

    private this(EngineContext context, ComputeProgramLoader loader)
    {
        this.context = context;
        this.loader = loader;
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        auto api = new ScriptShaderApi(context, null, this, ScriptApiSurface.compute);
        return ScriptBindings(api.functions() ~ api.parameterElementFunctions());
    }

    bool initializeModule()
    {
        ResourceCache cache = context is null ? null : context.resourceCache();
        if (cache is null)
            return false;
        if (!loader.registered)
        {
            if (cache.registerClass(computeProgramResourceClass, loader, loader.classId) != SULFUR_STATUS_SUCCESS)
                return false;
            loader.registered = true;
        }
        if (context.registerEvent(&domainDestroyedEventType, 0, &releaseDestroyedDomain, cast(void*) this,
            &domainSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        domainSubscribed = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, computeWorkloadPriority, &dispatchWorkloads,
            cast(void*) this, &dispatchHook) != SULFUR_STATUS_SUCCESS)
            return false;
        dispatchHookAdded = true;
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

    /// Destroys every workload and buffer, then lets the resource cache destroy the programs no one
    /// else holds.
    void shutdownModule()
    {
        if (dispatchHookAdded)
        {
            cast(void) context.removeRuntimeHook(dispatchHook);
            dispatchHookAdded = false;
        }
        if (domainSubscribed)
        {
            cast(void) context.unregisterEvent(domainSubscription);
            domainSubscribed = false;
        }
        foreach (workload; mathWorkloads)
        {
            sulfur_scheduler_native_job_cancel(workload.native);
            sulfur_scheduler_native_result result;
            if (sulfur_scheduler_native_job_join(workload.native, &result) == SULFUR_STATUS_SUCCESS)
                reportMath(workload, result);
            sulfur_scheduler_native_job_release(workload.native);
        }
        mathWorkloads = null;
        foreach (id; executions.keys)
        {
            auto status = finishExecution(id);
            if (status != SULFUR_STATUS_SUCCESS)
                stderr.writeln(sulfurMathModuleIdentifier, ": completing submitted batch: ", statusText(status));
        }
        foreach_reverse (workload; workloads)
            release(workload);
        workloads = null;
        foreach (buffer; buffers)
            sulfur_buffer_destroy(buffer.native);
        buffers = null;
        cast(void) context.resourceCache().collect();
    }

    void destroyModule()
    {
    }

    ComputeStatus createBuffer(ComputeBufferDescription description, out ComputeBufferHandle handle,
        out ComputeFailure failure)
    {
        if (description.byteSize == 0)
            return fail(failure, ComputeStatus.invalidDescription, "a buffer needs at least one byte");
        sulfur_buffer_description desc;
        desc.size = description.byteSize;
        desc.usage = description.usage == ComputeBufferUsage.uniform ? SULFUR_BUFFER_UNIFORM : SULFUR_BUFFER_STORAGE;
        desc.preference = SULFUR_MEMORY_AUTOMATIC;
        auto buffer = new Buffer;
        sulfur_status status = sulfur_buffer_create(&desc, &buffer.native);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, "Sulfur could not create the buffer: " ~ statusText(status));
        buffer.byteSize = description.byteSize;
        buffer.usage = description.usage;
        buffer.handle = ComputeBufferHandle(nextHandle++);
        buffers ~= buffer;
        handle = buffer.handle;
        return ComputeStatus.success;
    }

    ComputeStatus writeBuffer(ComputeBufferHandle handle, ulong offset, const(ubyte)[] bytes, out ComputeFailure failure)
    {
        Buffer buffer;
        if (!transferRange(handle, offset, bytes.length, buffer, failure))
            return failure.status;
        sulfur_status status = sulfur_buffer_write(buffer.native, offset, bytes.ptr, bytes.length);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, "writing the buffer: " ~ statusText(status));
        return ComputeStatus.success;
    }

    ComputeStatus readBuffer(ComputeBufferHandle handle, ulong offset, ubyte[] bytes, out ComputeFailure failure)
    {
        Buffer buffer;
        if (!transferRange(handle, offset, bytes.length, buffer, failure))
            return failure.status;
        sulfur_status status = sulfur_buffer_read(buffer.native, offset, bytes.ptr, bytes.length);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, "reading the buffer: " ~ statusText(status));
        return ComputeStatus.success;
    }

    bool destroyBuffer(ComputeBufferHandle handle)
    {
        foreach (index, buffer; buffers)
        {
            if (buffer.handle != handle)
                continue;
            if (buffer.workloads != 0)
                return false;
            sulfur_buffer_destroy(buffer.native);
            buffers = buffers[0 .. index] ~ buffers[index + 1 .. $];
            return true;
        }
        return false;
    }

    ComputeStatus createWorkload(ComputeWorkloadDescription description, out ComputeWorkloadHandle handle,
        out ComputeFailure failure)
    {
        failure.subject = description.program;
        auto workload = new Workload;
        workload.programResource = description.program;
        workload.workgroups = description.workgroups;
        workload.schedule = description.schedule;
        foreach (count; description.workgroups)
            if (count == 0)
                return fail(failure, ComputeStatus.invalidDescription, "a workload needs at least one workgroup " ~
                    "in each dimension");
        if (description.domain.length != 0 && !context.domains().lookup(description.domain, workload.domain))
            return fail(failure, ComputeStatus.domainNotFound, "no live domain '" ~ description.domain ~ "'");

        if (description.program.length == 0)
            return fail(failure, ComputeStatus.invalidDescription, "a workload needs a program");
        sulfur_status status = context.resourceCache().acquire(loader.classId, description.program, workload.program);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (!loader.takeFailure(description.program, failure))
                fail(failure, ComputeStatus.programUnavailable, statusText(status));
            return failure.status;
        }
        const(ShaderDefinition)* definition = &workload.compiled().definition;
        if (!bindBuffers(workload, *definition, description.bindings, failure))
        {
            workload.program.release();
            return failure.status;
        }
        workload.parameters = ShaderParameterBlock(*definition);
        foreach (buffer; workload.buffers)
            ++buffer.workloads;
        workload.handle = ComputeWorkloadHandle(nextHandle++);
        workloads ~= workload;
        handle = workload.handle;
        failure = ComputeFailure.init;
        return ComputeStatus.success;
    }

    private SimulationProfiler observer()
    {
        return cast(SimulationProfiler)context.development().profiler;
    }

    private static ulong nanos(double seconds)
    {
        if (!(seconds >= 0 && seconds < 9e9)) return WorkMetrics.unknown;
        return cast(long)(seconds * 1e9 + 0.5);
    }

    private static WorkMetrics directMetrics(const ref sulfur_compute_timing timing)
    {
        WorkMetrics metrics;
        metrics.path = "direct";
        metrics.host = nanos(timing.host_seconds);
        if (timing.device_time_available) metrics.device = nanos(timing.device_seconds);
        return metrics;
    }

    private void reportMath(MathWorkload workload, const ref sulfur_scheduler_native_result result)
    {
        if (!workload.ticket.id) return;
        auto sink = observer();
        if (sink is null) return;
        WorkMetrics metrics;
        if (workload.measured)
        {
            auto d = &workload.diagnostics;
            metrics.path = d.path == sulfur_math_execution_path.SULFUR_MATH_EXECUTION_SCHEDULED ?
                "scheduled" : d.path == sulfur_math_execution_path.SULFUR_MATH_EXECUTION_NATIVE ?
                "native" : "unavailable";
            metrics.partitions = d.partitions;
            metrics.workers = d.native_workers;
            metrics.devices = d.participating_devices;
            metrics.elapsed = nanos(d.elapsed_seconds);
            if (d.participating_devices)
            {
                metrics.upload = nanos(d.upload_seconds);
                metrics.readback = nanos(d.readback_seconds);
                metrics.host = nanos(d.compute_host_seconds);
                if (d.compute_device_seconds > 0) metrics.device = nanos(d.compute_device_seconds);
            }
        }
        sink.complete(workload.ticket, result.cancelled ? "cancelled" : statusText(result.status), metrics);
        workload.ticket = WorkTicket.init;
    }

    private WorkTicket submitDirect(Workload workload)
    {
        auto sink = observer();
        if (sink is null) return WorkTicket.init;
        auto origin = runningSystem;
        if (!origin.domain.length && workload.domain !is null) origin.domain = workload.domain.identifier();
        return sink.submit(origin, "Compute", workload.programResource);
    }

    ComputeStatus dispatch(ComputeWorkloadHandle handle, out ComputeFailure failure)
    {
        Workload workload = findWorkload(handle);
        if (workload is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(handle.value));
        if (!workload.requested) workload.ticket = submitDirect(workload);
        workload.requested = true;
        return ComputeStatus.success;
    }

    ComputeStatus submitBatch(const(ComputeWorkloadHandle)[] handles, out ComputeExecutionHandle handle,
        out ComputeFailure failure)
    {
        if (handles.length == 0 || handles.length > uint.max)
            return fail(failure, ComputeStatus.invalidDescription, "the batch needs at least one workload");
        auto execution = new Execution;
        execution.stages.length = handles.length;
        execution.workloads.length = handles.length;
        foreach (index, workloadHandle; handles)
        {
            auto workload = findWorkload(workloadHandle);
            if (workload is null)
                return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(workloadHandle.value));
            if (workload.domain !is null && workload.domain.state() != DomainLifecycleState.running)
                return fail(failure, ComputeStatus.invalidDescription, "the workload's domain is not running");
            execution.workloads[index] = workload;
            execution.stages[index].pipeline = workload.compiled().pipeline;
            execution.stages[index].dispatch = dispatchDescription(workload);
            if (index != 0)
                execution.stages[index].dependencies = SULFUR_COMPUTE_DEPENDENCY_ALL;
        }
        execution.batch.stages = execution.stages.ptr;
        execution.batch.stage_count = cast(uint) execution.stages.length;
        auto sink = observer();
        if (sink !is null)
            execution.ticket = sink.submit(runningSystem, "Compute batch", handles.length.to!string ~ " stages");
        const status = sulfur_compute_submit_batch(&execution.batch, &execution.native);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (sink !is null) sink.complete(execution.ticket, statusText(status), WorkMetrics.init);
            return fail(failure, ComputeStatus.failed, "submitting the batch: " ~ statusText(status));
        }
        foreach (workload; execution.workloads)
            ++workload.executions;
        handle = ComputeExecutionHandle(nextHandle++);
        executions[handle.value] = execution;
        return ComputeStatus.success;
    }

    ComputeStatus waitExecution(ComputeExecutionHandle handle, out ComputeFailure failure)
    {
        if (handle.value !in executions)
            return fail(failure, ComputeStatus.workloadNotFound, "no submitted batch " ~ to!string(handle.value));
        const status = finishExecution(handle.value);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, "waiting for the batch: " ~ statusText(status));
        return ComputeStatus.success;
    }

    ComputeStatus submitArrayOperation(MathArrayOperation operation, const(double)[] left, const(double)[] right,
        out MathWorkloadHandle handle, out ComputeFailure failure)
    {
        if (operation < MathArrayOperation.min || operation > MathArrayOperation.max ||
            left.length == 0 || left.length != right.length)
            return fail(failure, ComputeStatus.invalidDescription, "the operation needs inputs of equal nonzero length");
        auto workload = new MathWorkload;
        workload.operation = operation;
        workload.left = left.idup;
        workload.right = right.idup;
        workload.values.length = left.length;
        auto sink = observer();
        if (sink !is null) workload.ticket = sink.submit(runningSystem, "Math", operation.to!string);
        auto status = sulfur_scheduler_submit_native(&evaluateArrayOperation, cast(void*) workload, null,
            &workload.native);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (sink !is null) sink.complete(workload.ticket, statusText(status), WorkMetrics.init);
            return fail(failure, ComputeStatus.failed, "submitting the math workload: " ~ statusText(status));
        }
        handle = MathWorkloadHandle(nextHandle++);
        mathWorkloads[handle.value] = workload;
        return ComputeStatus.success;
    }

    ComputeStatus waitArrayOperation(MathWorkloadHandle handle, out double[] values, out ComputeFailure failure)
    {
        auto found = handle.value in mathWorkloads;
        if (found is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no math workload " ~ to!string(handle.value));
        auto workload = *found;
        sulfur_scheduler_native_result result;
        auto status = sulfur_scheduler_native_job_join(workload.native, &result);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, "waiting for the math workload: " ~ statusText(status));
        reportMath(workload, result);
        sulfur_scheduler_native_job_release(workload.native);
        mathWorkloads.remove(handle.value);
        if (result.status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, "executing the math workload: " ~ statusText(result.status));
        values = workload.values;
        return ComputeStatus.success;
    }

    private static extern(C) sulfur_status evaluateArrayOperation(const(sulfur_scheduler_native_job)* job, void* user)
    {
        auto workload = cast(MathWorkload) user;
        sulfur_math_context* math;
        auto status = sulfur_math_context_create(&math);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        scope (exit) sulfur_math_context_destroy(math);
        // The worker owns the context. Snapshot plain values here and publish only after the normal join.
        scope (exit) if (workload.ticket.id)
            workload.measured = sulfur_math_last_diagnostics(math, &workload.diagnostics) == SULFUR_STATUS_SUCCESS;
        auto left = workload.left.ptr;
        auto right = workload.right.ptr;
        auto values = workload.values.ptr;
        auto count = workload.values.length;
        final switch (workload.operation)
        {
            case MathArrayOperation.add: return sulfur_array_add_f64(math, left, right, values, count);
            case MathArrayOperation.subtract: return sulfur_array_sub_f64(math, left, right, values, count);
            case MathArrayOperation.multiply: return sulfur_array_mul_f64(math, left, right, values, count);
            case MathArrayOperation.divide: return sulfur_array_div_f64(math, left, right, values, count);
        }
    }

    private sulfur_status finishExecution(ulong id)
    {
        auto execution = executions[id];
        // Destroy already waits for this execution. At this same synchronization point
        // collect its cached timing before destroying it. No polling or buffer reads.
        auto sink = observer();
        if (sink !is null && execution.ticket.id)
        {
            sulfur_compute_timing timing;
            auto waited = sulfur_compute_wait(execution.native, &timing);
            sink.complete(execution.ticket, statusText(waited),
                waited == SULFUR_STATUS_SUCCESS ? directMetrics(timing) : WorkMetrics.init);
        }
        auto status = sulfur_compute_execution_destroy(execution.native);
        foreach (workload; execution.workloads)
        {
            --workload.executions;
            if (status == SULFUR_STATUS_SUCCESS)
                ++workload.dispatches;
        }
        executions.remove(id);
        return status;
    }

    ComputeStatus setParameter(ComputeWorkloadHandle handle, string name, const(double)[] values,
        out ComputeFailure failure)
    {
        Workload workload = findWorkload(handle);
        if (workload is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(handle.value));
        ShaderFailure shaderFailure;
        return parameterResult(workload.parameters.set(workload.compiled().definition, name, values, shaderFailure),
            shaderFailure, failure);
    }

    ComputeStatus parameter(ComputeWorkloadHandle handle, string name, out double[] values, out ComputeFailure failure)
    {
        Workload workload = findWorkload(handle);
        if (workload is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(handle.value));
        ShaderFailure shaderFailure;
        return parameterResult(workload.parameters.get(workload.compiled().definition, name, values, shaderFailure),
            shaderFailure, failure);
    }

    ulong dispatchCount(ComputeWorkloadHandle handle)
    {
        Workload workload = findWorkload(handle);
        return workload is null ? 0 : workload.dispatches;
    }

    bool destroyWorkload(ComputeWorkloadHandle handle)
    {
        foreach (index, workload; workloads)
        {
            if (workload.handle != handle)
                continue;
            if (workload.executions != 0)
                return false;
            release(workload);
            workloads = workloads[0 .. index] ~ workloads[index + 1 .. $];
            return true;
        }
        return false;
    }

    /// Matches the description's bindings to the program's: every declared binding bound once, to a
    /// nonempty range within its buffer.
    private bool bindBuffers(Workload workload, const ref ShaderDefinition definition,
        const(ComputeBufferBinding)[] requested, ref ComputeFailure failure)
    {
        foreach (declared; definition.compute.bindings)
        {
            const(ComputeBufferBinding)* match;
            foreach (ref candidate; requested)
            {
                if (candidate.binding != declared.binding)
                    continue;
                if (match !is null)
                {
                    fail(failure, ComputeStatus.invalidDescription, "binding " ~ to!string(declared.binding) ~
                        " is bound twice");
                    return false;
                }
                match = &candidate;
            }
            if (match is null)
            {
                fail(failure, ComputeStatus.invalidDescription, "binding " ~ to!string(declared.binding) ~ " is not bound");
                return false;
            }
            Buffer buffer = findBuffer(match.buffer);
            if (buffer is null)
            {
                fail(failure, ComputeStatus.bufferNotFound, "binding " ~ to!string(declared.binding) ~
                    " names no buffer of this module");
                return false;
            }
            ulong available = match.offset < buffer.byteSize ? buffer.byteSize - match.offset : 0;
            ulong size = match.size == 0 ? available : match.size;
            if (size == 0 || size > available)
            {
                fail(failure, ComputeStatus.invalidDescription, "binding " ~ to!string(declared.binding) ~
                    " needs a nonempty range within its buffer");
                return false;
            }
            workload.bindings ~= sulfur_compute_buffer_binding(declared.binding, buffer.native, match.offset, size);
            workload.buffers ~= buffer;
        }
        foreach (candidate; requested)
        {
            bool declared;
            foreach (binding; definition.compute.bindings)
                declared = declared || binding.binding == candidate.binding;
            if (!declared)
            {
                fail(failure, ComputeStatus.invalidDescription, "the program declares no binding " ~
                    to!string(candidate.binding));
                return false;
            }
        }
        return true;
    }

    private bool transferRange(ComputeBufferHandle handle, ulong offset, size_t length, out Buffer buffer,
        ref ComputeFailure failure)
    {
        buffer = findBuffer(handle);
        if (buffer is null)
        {
            fail(failure, ComputeStatus.bufferNotFound, "no buffer " ~ to!string(handle.value));
            return false;
        }
        if (length == 0 || offset > buffer.byteSize || length > buffer.byteSize - offset)
        {
            fail(failure, ComputeStatus.invalidDescription, "the range is empty or outside the buffer");
            return false;
        }
        return true;
    }

    private Buffer findBuffer(ComputeBufferHandle handle)
    {
        foreach (buffer; buffers)
            if (buffer.handle == handle)
                return buffer;
        return null;
    }

    private Workload findWorkload(ComputeWorkloadHandle handle)
    {
        foreach (workload; workloads)
            if (workload.handle == handle)
                return workload;
        return null;
    }

    private void release(Workload workload)
    {
        foreach (buffer; workload.buffers)
            --buffer.workloads;
        workload.buffers = null;
        workload.bindings = null;
        workload.program.release();
    }

    private void releaseDomain(ulong domainIdentifier)
    {
        foreach (id; executions.keys)
        {
            foreach (workload; executions[id].workloads)
            {
                if (workload.domain !is null && workload.domain.id() == domainIdentifier)
                {
                    auto status = finishExecution(id);
                    if (status != SULFUR_STATUS_SUCCESS)
                        stderr.writeln(sulfurMathModuleIdentifier, ": completing submitted batch: ", statusText(status));
                    break;
                }
            }
        }
        Workload[] kept;
        foreach (workload; workloads)
        {
            if (workload.domain !is null && workload.domain.id() == domainIdentifier)
                release(workload);
            else
                kept ~= workload;
        }
        workloads = kept;
    }

    private bool due(Workload workload)
    {
        if (workload.executions != 0 ||
            (workload.domain !is null && workload.domain.state() != DomainLifecycleState.running))
            return false;
        return workload.schedule == ComputeSchedule.everyTick || workload.requested;
    }

    private static sulfur_compute_dispatch dispatchDescription(Workload workload)
    {
        const(ubyte)[] pushConstants = workload.parameters.bytes();
        sulfur_compute_dispatch dispatch;
        dispatch.bindings = workload.bindings.ptr;
        dispatch.binding_count = cast(uint) workload.bindings.length;
        dispatch.push_constants = pushConstants.ptr;
        dispatch.push_constant_size = cast(uint) pushConstants.length;
        dispatch.workgroups = workload.workgroups;
        return dispatch;
    }

    /// Runs every due workload, in creation order. Each execution is synchronous, so each workload
    /// sees the writes of the ones before it.
    private sulfur_status dispatchDue()
    {
        foreach (workload; workloads)
        {
            if (!due(workload))
                continue;
            auto dispatch = dispatchDescription(workload);
            auto sink = observer();
            auto ticket = workload.ticket;
            if (sink !is null && !ticket.id) ticket = submitDirect(workload);
            sulfur_compute_timing timing;
            sulfur_status status = sulfur_compute_execute(workload.compiled().pipeline, &dispatch,
                sink is null ? null : &timing);
            if (sink !is null)
                sink.complete(ticket, statusText(status), status == SULFUR_STATUS_SUCCESS ?
                    directMetrics(timing) : WorkMetrics.init);
            workload.ticket = WorkTicket.init;
            if (status != SULFUR_STATUS_SUCCESS)
            {
                stderr.writeln(sulfurMathModuleIdentifier, ": running '", workload.programResource, "': ",
                    statusText(status), ".");
                return status;
            }
            workload.requested = false;
            ++workload.dispatches;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static ComputeStatus parameterResult(ShaderStatus status, ShaderFailure shaderFailure,
        ref ComputeFailure failure)
    {
        failure.subject = shaderFailure.subject;
        final switch (status)
        {
            case ShaderStatus.success:
                failure = ComputeFailure.init;
                return ComputeStatus.success;
            case ShaderStatus.parameterNotFound:
                return fail(failure, ComputeStatus.parameterNotFound, shaderFailure.reason);
            case ShaderStatus.invalidParameter:
                return fail(failure, ComputeStatus.invalidParameter, shaderFailure.reason);
            case ShaderStatus.resourceUnavailable:
            case ShaderStatus.invalidDefinition:
            case ShaderStatus.entityNotFound:
            case ShaderStatus.unsupported:
            case ShaderStatus.untrusted:
            case ShaderStatus.failed:
                return fail(failure, ComputeStatus.failed, shaderFailure.reason);
        }
    }

    private static ComputeStatus fail(ref ComputeFailure failure, ComputeStatus status, string reason)
    {
        failure.status = status;
        failure.reason = reason;
        return status;
    }

    private static extern(C) sulfur_event_flow releaseDestroyedDomain(const(void)* payload, void* user)
    {
        try
        {
            SulfurMathModule self = cast(SulfurMathModule) user;
            auto destroyed = cast(const(DomainDestroyedEvent)*) payload;
            if (destroyed.contextIdentifier == self.context.id())
                self.releaseDomain(destroyed.domainIdentifier);
        }
        catch (Exception)
        {
        }
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_status dispatchWorkloads(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        try
        {
            return (cast(SulfurMathModule) user).dispatchDue();
        }
        catch (Exception)
        {
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }

    // --- PersistenceParticipant ---

    override string participantIdentifier() const { return "bluelava.compute.sulfur"; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreDomainsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        error = null;
        // Synchronize in-flight compute batches and math workloads before buffer readback.
        foreach (id; executions.keys)
        {
            auto st = finishExecution(id);
            if (st != SULFUR_STATUS_SUCCESS)
            {
                error = "Failed to synchronize in-flight compute batch before capture";
                return PersistenceStatus.captureFailed;
            }
        }
        foreach (id, mw; mathWorkloads)
        {
            if (mw !is null && mw.native !is null)
            {
                sulfur_scheduler_native_result result;
                if (sulfur_scheduler_native_job_join(mw.native, &result) == SULFUR_STATUS_SUCCESS)
                    reportMath(mw, result);
            }
        }

        foreach (buf; buffers)
        {
            if (buf is null || buf.native is null) continue;
            auto data = new ubyte[cast(size_t) buf.byteSize];
            ComputeFailure failure;
            if (readBuffer(buf.handle, 0, data, failure) != ComputeStatus.success)
            {
                error = "Failed to read back compute buffer " ~ buf.handle.value.to!string ~ ": " ~ failure.reason;
                return PersistenceStatus.captureFailed;
            }
            entries ~= PersistenceEntry(participantIdentifier(),
                "compute_buffer:" ~ buf.handle.value.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("handle", propUint(buf.handle.value)),
                    PropertyMapEntry("byteSize", propUint(buf.byteSize)),
                    PropertyMapEntry("usage", propInt(cast(long) buf.usage)),
                    PropertyMapEntry("bytes", propBytes(data)),
                ]));
        }

        foreach (wl; workloads)
        {
            if (wl is null) continue;
            string domName = wl.domain is null ? "" : wl.domain.identifier();
            if (domName.length != 0 && !context.permitsDomain(domName)) continue;
            context.recordRequiredResource(wl.programResource);

            PropertyValue[] bindingVals;
            foreach (i, ref b; wl.bindings)
            {
                ulong bufHandle = i < wl.buffers.length && wl.buffers[i] !is null
                    ? wl.buffers[i].handle.value : 0;
                bindingVals ~= propMap([
                    PropertyMapEntry("binding", propUint(b.binding)),
                    PropertyMapEntry("bufferHandle", propUint(bufHandle)),
                    PropertyMapEntry("offset", propUint(b.offset)),
                    PropertyMapEntry("size", propUint(b.size)),
                ]);
            }
            PropertyValue[] paramBytes;
            if (wl.parameters.bytes.length != 0)
            {
                paramBytes ~= propBytes(wl.parameters.bytes);
            }

            entries ~= PersistenceEntry(participantIdentifier(),
                "compute_workload:" ~ wl.handle.value.to!string,
                persistenceSchemaVersion(), false, propMap([
                    PropertyMapEntry("handle", propUint(wl.handle.value)),
                    PropertyMapEntry("program", propString(wl.programResource)),
                    PropertyMapEntry("domain", propString(domName)),
                    PropertyMapEntry("schedule", propInt(cast(long) wl.schedule)),
                    PropertyMapEntry("wgX", propUint(wl.workgroups[0])),
                    PropertyMapEntry("wgY", propUint(wl.workgroups[1])),
                    PropertyMapEntry("wgZ", propUint(wl.workgroups[2])),
                    PropertyMapEntry("dispatches", propUint(wl.dispatches)),
                    PropertyMapEntry("bindings", propArray(bindingVals)),
                    PropertyMapEntry("parameterBytes", wl.parameters.bytes.length == 0
                        ? propBytes(null) : propBytes(wl.parameters.bytes)),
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
                error = "Malformed compute persistence entry '" ~ entry.recordKey ~ "'";
                return PersistenceStatus.corruptedData;
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        // Map saved buffer handles to live restored buffers.
        ComputeBufferHandle[ulong] restoredBuffers;

        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.recordKey.length > 15 && entry.recordKey[0 .. 15] == "compute_buffer:")
            {
                ulong oldHandle = propMapUint(entry.payload, "handle", 0);
                ulong byteSize = propMapUint(entry.payload, "byteSize", 0);
                auto usage = cast(ComputeBufferUsage) propMapInt(entry.payload, "usage", 0);
                if (byteSize == 0) continue;

                // Reuse matching existing buffer handle if same size, otherwise create fresh.
                ComputeBufferHandle targetHandle;
                Buffer existing = findBuffer(ComputeBufferHandle(oldHandle));
                ComputeFailure failure;
                if (existing !is null && existing.byteSize == byteSize)
                {
                    targetHandle = existing.handle;
                }
                else
                {
                    if (createBuffer(ComputeBufferDescription(byteSize, usage),
                            targetHandle, failure) != ComputeStatus.success)
                    {
                        error = "Failed to restore compute buffer: " ~ failure.reason;
                        return PersistenceStatus.restoreFailed;
                    }
                }
                PropertyValue bytesVal;
                if (propMapGet(entry.payload, "bytes", bytesVal) &&
                    bytesVal.kind == PropertyValueKind.bytes &&
                    bytesVal.bytesValue.length == byteSize)
                {
                    if (writeBuffer(targetHandle, 0, bytesVal.bytesValue, failure) != ComputeStatus.success)
                    {
                        error = "Failed to write restored compute buffer bytes: " ~ failure.reason;
                        return PersistenceStatus.restoreFailed;
                    }
                }
                restoredBuffers[oldHandle] = targetHandle;
            }
        }

        foreach (ref entry; entries)
        {
            if (entry.deleted) continue;
            if (entry.recordKey.length > 17 && entry.recordKey[0 .. 17] == "compute_workload:")
            {
                ulong oldHandle = propMapUint(entry.payload, "handle", 0);
                Workload existing = findWorkload(ComputeWorkloadHandle(oldHandle));
                PropertyValue paramBytesVal;
                bool hasParamBytes = propMapGet(entry.payload, "parameterBytes", paramBytesVal) &&
                    paramBytesVal.kind == PropertyValueKind.bytes;
                ulong savedDispatches = propMapUint(entry.payload, "dispatches", 0);

                if (existing !is null)
                {
                    if (hasParamBytes)
                    {
                        cast(void) existing.parameters.restoreBytes(paramBytesVal.bytesValue);
                    }
                    existing.dispatches = savedDispatches;
                    continue;
                }

                ComputeWorkloadDescription desc;
                desc.program = propMapString(entry.payload, "program");
                desc.domain = propMapString(entry.payload, "domain");
                desc.schedule = cast(ComputeSchedule) propMapInt(entry.payload, "schedule", 0);
                desc.workgroups = [
                    cast(uint) propMapUint(entry.payload, "wgX", 1),
                    cast(uint) propMapUint(entry.payload, "wgY", 1),
                    cast(uint) propMapUint(entry.payload, "wgZ", 1),
                ];
                PropertyValue bindingsVal;
                if (propMapGet(entry.payload, "bindings", bindingsVal) &&
                    bindingsVal.kind == PropertyValueKind.array)
                {
                    foreach (ref item; bindingsVal.arrayValue)
                    {
                        ulong oldBuf = propMapUint(item, "bufferHandle", 0);
                        auto mapped = oldBuf in restoredBuffers;
                        if (mapped is null) continue;
                        desc.bindings ~= ComputeBufferBinding(
                            cast(uint) propMapUint(item, "binding", 0),
                            *mapped,
                            propMapUint(item, "offset", 0),
                            propMapUint(item, "size", 0));
                    }
                }
                ComputeWorkloadHandle createdHandle;
                ComputeFailure failure;
                if (createWorkload(desc, createdHandle, failure) != ComputeStatus.success)
                {
                    error = "Failed to reconstruct compute workload '" ~ desc.program ~ "': " ~ failure.reason;
                    return PersistenceStatus.restoreFailed;
                }
                if (Workload created = findWorkload(createdHandle))
                {
                    if (hasParamBytes)
                    {
                        cast(void) created.parameters.restoreBytes(paramBytesVal.bytesValue);
                    }
                    created.dispatches = savedDispatches;
                }
            }
        }
        error = null;
        return PersistenceStatus.success;
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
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
    }
}

private string statusText(sulfur_status status)
{
    return fromStringz(sulfur_status_string(status)).idup;
}

/// The Sulfur Math provider. It runs in the `client`, `server`, `headless` and `designer`
/// environments, depends on no graphics, window or UI module, and leaves device placement to Sulfur.
/// Compute programs run only from resource providers whose content `context.contentTrust()` permits.
ModuleDescriptor sulfurMathModuleDescriptor(EngineContext context)
{
    ComputeProgramLoader loader = new ComputeProgramLoader(ShaderSourceAccess(context.resources(),
        context.contentTrust()));
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurMathModuleIdentifier;
    descriptor.displayName = "Sulfur Math";
    descriptor.description = "Scheduled Math operations and specialized Compute programs run by Sulfur.";
    descriptor.semanticVersion = ModuleVersion(0, 3, 0);
    descriptor.providedCapabilities = [mathCapability, computeCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.server,
        ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurMathModule(context, loader);
    return descriptor;
}
