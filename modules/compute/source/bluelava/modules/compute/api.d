// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.compute.api;

enum computeCapability = "bluelava.compute";
enum mathCapability = "bluelava.math";

/// Runtime update-phase priority at which due workloads are dispatched. Domains run their systems
/// at priority 0 of the same phase and higher priorities run first, so workloads see the state the
/// domains' systems wrote this tick, and their results are ready before the prepare phase.
enum int computeWorkloadPriority = -100;

/// Identifies a buffer of one compute provider. Zero is never valid.
struct ComputeBufferHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

/// Identifies a workload of one compute provider. Zero is never valid; scripts receive the value.
struct ComputeWorkloadHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

struct ComputeExecutionHandle
{
    ulong value;
}

enum MathArrayOperation { add, subtract, multiply, divide }

struct MathWorkloadHandle
{
    ulong value;
}

interface MathCapability
{
    ComputeStatus submitArrayOperation(MathArrayOperation operation, const(double)[] left, const(double)[] right,
        out MathWorkloadHandle workload, out ComputeFailure failure);
    ComputeStatus waitArrayOperation(MathWorkloadHandle workload, out double[] values, out ComputeFailure failure);
}

enum ComputeBufferUsage
{
    storage,
    uniform,
}

/// A buffer that workloads read and write and the application reads and writes through the
/// capability. The compute library keeps it where it is processed and decides when to move it;
/// the description names no device.
struct ComputeBufferDescription
{
    ulong byteSize;
    ComputeBufferUsage usage;
}

/// Binds `size` bytes of `buffer` from `offset` to one binding of the program. A zero size binds
/// the rest of the buffer.
struct ComputeBufferBinding
{
    uint binding;
    ComputeBufferHandle buffer;
    ulong offset;
    ulong size;
}

enum ComputeSchedule
{
    /// Dispatched once on the next runtime tick after each `dispatch` request.
    onDemand,
    /// Dispatched on every runtime tick, or, for a domain's workload, every tick while its domain runs.
    everyTick,
}

/// What to compute: one compute program dispatched over its bound buffers in `workgroups`
/// workgroups. The program is a compute shader definition (`provider://definition`); its parameters
/// are the workload's push constants. The workload names no device: the compute library decides
/// where it runs and moves its buffers there.
struct ComputeWorkloadDescription
{
    string program;
    ComputeBufferBinding[] bindings;
    uint[3] workgroups = [1, 1, 1];
    ComputeSchedule schedule;
    /// Optional owning domain: the workload is dispatched only while it runs and destroyed with it.
    /// Empty: the workload belongs to the engine context.
    string domain;
}

enum ComputeStatus
{
    success,
    programUnavailable,
    invalidProgram,
    invalidDescription,
    bufferNotFound,
    workloadNotFound,
    domainNotFound,
    parameterNotFound,
    invalidParameter,
    /// The content trust policy does not permit programs from the definition's provider.
    untrusted,
    failed,
}

/// Why a compute operation failed: the status, the program, buffer or parameter it concerns and the
/// compute library's diagnostic.
struct ComputeFailure
{
    ComputeStatus status;
    string subject;
    string reason;

    string describe() const
    {
        string text = "compute";
        if (subject.length != 0)
            text ~= " '" ~ subject ~ "'";
        text ~= ": " ~ statusText(status);
        if (reason.length != 0)
            text ~= ": " ~ reason;
        return text;
    }

    private static string statusText(ComputeStatus status)
    {
        final switch (status)
        {
            case ComputeStatus.success: return "success";
            case ComputeStatus.programUnavailable: return "program unavailable";
            case ComputeStatus.invalidProgram: return "invalid program";
            case ComputeStatus.invalidDescription: return "invalid description";
            case ComputeStatus.bufferNotFound: return "buffer not found";
            case ComputeStatus.workloadNotFound: return "workload not found";
            case ComputeStatus.domainNotFound: return "domain not found";
            case ComputeStatus.parameterNotFound: return "parameter not found";
            case ComputeStatus.invalidParameter: return "invalid parameter";
            case ComputeStatus.untrusted: return "untrusted";
            case ComputeStatus.failed: return "failed";
        }
    }
}

/// Library-neutral compute capability: buffers, and workloads that run compute programs over them
/// from the engine's runtime. Applications describe the work, never the device that does it. It needs
/// no graphics, window or UI capability, so Player, Server, Designer and headless applications may
/// activate it; applications that do not need compute leave it inactive. The provider runs no loop of
/// its own; due workloads run at `computeWorkloadPriority` of the runtime's update phase, in creation
/// order, each seeing the writes of the ones before it.
interface ComputeCapability
{
    ComputeStatus createBuffer(ComputeBufferDescription description, out ComputeBufferHandle buffer,
        out ComputeFailure failure);

    ComputeStatus writeBuffer(ComputeBufferHandle buffer, ulong offset, const(ubyte)[] bytes,
        out ComputeFailure failure);

    ComputeStatus readBuffer(ComputeBufferHandle buffer, ulong offset, ubyte[] bytes, out ComputeFailure failure);

    /// Refused while a workload binds the buffer.
    bool destroyBuffer(ComputeBufferHandle buffer);

    ComputeStatus createWorkload(ComputeWorkloadDescription description, out ComputeWorkloadHandle workload,
        out ComputeFailure failure);

    /// Requests one dispatch of an on-demand workload on the next tick.
    ComputeStatus dispatch(ComputeWorkloadHandle workload, out ComputeFailure failure);

    ComputeStatus submitBatch(const(ComputeWorkloadHandle)[] workloads, out ComputeExecutionHandle execution,
        out ComputeFailure failure);

    ComputeStatus waitExecution(ComputeExecutionHandle execution, out ComputeFailure failure);

    /// Sets every value of the workload's program parameter named `name`, used from its next dispatch.
    ComputeStatus setParameter(ComputeWorkloadHandle workload, string name, const(double)[] values,
        out ComputeFailure failure);

    ComputeStatus parameter(ComputeWorkloadHandle workload, string name, out double[] values,
        out ComputeFailure failure);

    /// How many times the workload has been dispatched.
    ulong dispatchCount(ComputeWorkloadHandle workload);

    bool destroyWorkload(ComputeWorkloadHandle workload);
}
