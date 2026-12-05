// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.compute.api;

enum computeCapability = "bluelava.compute";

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

/// Identifies a device of one compute provider. Zero is never valid; an invalid handle in a
/// description selects the provider's default device.
struct ComputeDeviceHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

enum ComputeDeviceKind
{
    discreteGpu,
    integratedGpu,
    virtualGpu,
    cpu,
    other,
}

/// A compute device the provider can use: a device it reports by index, or one it holds.
struct ComputeDeviceDescription
{
    /// Position in the provider's device report; `size_t.max` for a device borrowed from another
    /// module, which the report cannot identify.
    size_t index = size_t.max;
    string name;
    ComputeDeviceKind kind;
    /// Supported feature names for a reported device; enabled feature names for a held device.
    /// Names follow Sulfur's `sulfur_compute_capabilities` fields.
    string[] features;
    /// The held device, or an invalid handle for a device that is not open.
    ComputeDeviceHandle handle;
    /// Borrowed from the module that owns it, such as the graphics provider.
    bool borrowed;
}

enum ComputeBufferUsage
{
    storage,
    uniform,
}

struct ComputeBufferDescription
{
    ulong byteSize;
    ComputeBufferUsage usage;
    /// The device that holds the buffer; invalid selects the default device.
    ComputeDeviceHandle device;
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

/// One compute program dispatched over buffers. The program is a compute shader definition
/// (`provider://definition`); its parameters are the workload's push constants. The workload runs
/// on the device that holds its buffers; a workload without buffers runs on a device selected for
/// the program's required features.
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
    deviceUnavailable,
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
            case ComputeStatus.deviceUnavailable: return "device unavailable";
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

/// Library-neutral compute capability: devices, device buffers, and workloads that dispatch compute
/// programs over them from the engine's runtime. It needs no graphics, window or UI capability, so
/// Player, Server, Designer and headless applications may activate it; applications that do not
/// need compute leave it inactive. The provider runs no loop of its own; due workloads are
/// dispatched together at `computeWorkloadPriority` of the runtime's update phase, one batch per
/// device, in creation order, each seeing the writes of the ones before it on its device.
interface ComputeCapability
{
    /// The devices the provider can open, with their supported features, followed by any device it
    /// holds that the report cannot identify, such as one borrowed from the graphics provider.
    ComputeStatus devices(out ComputeDeviceDescription[] devices, out ComputeFailure failure);

    /// The default device, selected on first use: the active graphics provider's device when one
    /// lends it, otherwise a device the provider opens independently.
    ComputeStatus defaultDevice(out ComputeDeviceHandle device, out ComputeFailure failure);

    /// Opens the reported device `index` independently, such as an additional GPU, with every
    /// feature it supports. Returns the held device when this provider already opened it.
    ComputeStatus openDevice(size_t index, out ComputeDeviceHandle device, out ComputeFailure failure);

    /// A device with every feature in `requiredFeatures` enabled: the default device when it has
    /// them, otherwise another held device that has them, otherwise the first reported device that
    /// supports them, opened independently.
    ComputeStatus selectDevice(const(string)[] requiredFeatures, out ComputeDeviceHandle device,
        out ComputeFailure failure);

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

    /// Sets every value of the workload's program parameter named `name`, used from its next dispatch.
    ComputeStatus setParameter(ComputeWorkloadHandle workload, string name, const(double)[] values,
        out ComputeFailure failure);

    ComputeStatus parameter(ComputeWorkloadHandle workload, string name, out double[] values,
        out ComputeFailure failure);

    /// How many times the workload has been dispatched.
    ulong dispatchCount(ComputeWorkloadHandle workload);

    bool destroyWorkload(ComputeWorkloadHandle workload);
}
