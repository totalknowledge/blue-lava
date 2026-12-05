// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.compute.sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain, DomainDestroyedEvent, domainDestroyedEventType;
import bluelava.core.domain_types : DomainLifecycleState;
import bluelava.core.module_descriptors;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.modules.compute.api;
import bluelava.modules.shader.api;
import bluelava.modules.shader.resource : loadShaderSource, ShaderSource, ShaderSourceAccess;
import bluelava.sulfur.device : SulfurDeviceLender;
import bluelava.sulfur.native;
import core.memory : GC;
import std.conv : to;
import std.stdio : stderr;
import std.string : fromStringz, toStringz;

enum sulfurComputeModuleIdentifier = "bluelava.compute.sulfur";

/// Resource cache class holding compute programs created by Sulfur Compute from shader definitions.
enum computeProgramResourceClass = "bluelava.compute.program";

/// Cached object of `computeProgramResourceClass`: Sulfur's device-independent program and the
/// definition it was created from.
final class ComputeProgram
{
    ShaderDefinition definition;
    sulfur_compute_program* native;
}

/// Sulfur-specific access to the compute provider's devices, for Sulfur-based consumers that create
/// their own buffers or pipelines on them.
interface SulfurComputeAccess
{
    /// Borrowed: valid while the module is active. Never close it. Null for an unknown handle.
    sulfur_device* nativeDevice(ComputeDeviceHandle device);

    /// Borrowed: valid until the buffer is destroyed.
    sulfur_buffer* nativeBuffer(ComputeBufferHandle buffer);
}

/// Creates compute programs from shader definition resources: the definition and its SPIR-V code are
/// read through the context's resource providers and cache, the code becomes a dependency, and Sulfur
/// validates and keeps its own copy of it. A program needs no device, so one cached program serves
/// every workload. Registered with the cache once and shared by every activation of the module.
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
        scope (exit) source.release();
        if (source.definition.kind != ShaderKind.compute)
        {
            failures[identifier] = ComputeFailure(ComputeStatus.invalidProgram, identifier,
                "the definition is a " ~ to!string(source.definition.kind) ~ " shader, not a compute shader");
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        sulfur_compute_binding_desc[] bindings;
        foreach (binding; source.definition.compute.bindings)
        {
            sulfur_compute_binding_desc native;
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

        sulfur_compute_program_desc desc;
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
        // The cache holds the object outside GC-visible memory.
        GC.addRoot(cast(void*) program);
        object = cast(void*) program;
        residentBytes = code.length;
        return SULFUR_STATUS_SUCCESS;
    }

    /// Returns `SULFUR_STATUS_RESOURCE_BUSY` while pipelines of the program exist; the cache retries.
    sulfur_status destroy(void* object)
    {
        if (object is null)
            return SULFUR_STATUS_SUCCESS;
        auto program = cast(ComputeProgram) object;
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

/// The names of the enabled fields of `features`.
private string[] featureNames(const ref sulfur_compute_capabilities features)
{
    string[] names;
    static foreach (member; __traits(allMembers, sulfur_compute_capabilities))
        if (__traits(getMember, features, member))
            names ~= member;
    return names;
}

/// Whether every field enabled in `required` is enabled in `available`.
private bool featuresCover(const ref sulfur_compute_capabilities available, const ref sulfur_compute_capabilities required)
{
    static foreach (member; __traits(allMembers, sulfur_compute_capabilities))
        if (__traits(getMember, required, member) && !__traits(getMember, available, member))
            return false;
    return true;
}

private ComputeDeviceKind deviceKind(sulfur_device_type type)
{
    switch (type)
    {
        case SULFUR_DEVICE_TYPE_DISCRETE_GPU: return ComputeDeviceKind.discreteGpu;
        case SULFUR_DEVICE_TYPE_INTEGRATED_GPU: return ComputeDeviceKind.integratedGpu;
        case SULFUR_DEVICE_TYPE_VIRTUAL_GPU: return ComputeDeviceKind.virtualGpu;
        case SULFUR_DEVICE_TYPE_CPU: return ComputeDeviceKind.cpu;
        default: return ComputeDeviceKind.other;
    }
}

/// The `bluelava.compute` provider over Sulfur Compute. It needs no graphics, window or UI module.
/// Its default device is chosen on first use: the device an active module lends, such as the
/// graphics provider's (`sulfur_graphics_get_device`), so compute and rendering share one logical
/// device, and otherwise a device it opens itself, preferring discrete, integrated, virtual and CPU
/// devices in that order. Further devices are opened independently on request or for programs that
/// need features the held devices lack. Buffers live on one device; workloads run on their
/// buffers' device and are dispatched from one runtime hook as one Sulfur compute batch per device.
/// Blue Lava adds no scheduler, queue or pipeline management: ordering is each batch's stage order
/// with Sulfur's barriers between stages, and timing, validation and resource reuse are Sulfur's.
final class SulfurComputeModule : EngineModule, ModuleLifecycle, ComputeCapability, SulfurComputeAccess
{
    private static final class Device
    {
        ComputeDeviceHandle handle;
        sulfur_device* native;
        /// Reported index, or size_t.max for a borrowed device.
        size_t index = size_t.max;
        /// Identifier of the module that lent the device, kept active while it is held.
        string lender;
        string name;
        ComputeDeviceKind kind;
        sulfur_compute_capabilities enabled;
    }

    private static final class Buffer
    {
        ComputeBufferHandle handle;
        Device device;
        ComputeBufferUsage usage;
        ulong byteSize;
        sulfur_buffer* native;
        uint workloads;
    }

    private static final class Workload
    {
        ComputeWorkloadHandle handle;
        Device device;
        string programResource;
        ResourceHandle program;
        sulfur_compute_pipeline* pipeline;
        sulfur_compute_buffer_binding[] bindings;
        Buffer[] buffers;
        ShaderParameterBlock parameters;
        uint[3] workgroups;
        ComputeSchedule schedule;
        Domain domain;
        bool requested;
        ulong dispatches;

        const(ShaderDefinition)* definition() const
        {
            return &(cast(const(ComputeProgram)) program.object()).definition;
        }
    }

    private EngineContext context;
    private ComputeProgramLoader loader;
    private Device[] heldDevices;
    private Device defaultHeld;
    private Buffer[] buffers;
    private Workload[] workloads;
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

    /// Destroys every workload, newest first, then every buffer, then closes the devices it opened and
    /// returns borrowed ones. Programs stay in the resource cache, which destroys them once no
    /// pipeline uses them.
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
        foreach_reverse (workload; workloads)
            release(workload);
        workloads = null;
        foreach_reverse (buffer; buffers)
            sulfur_buffer_destroy(buffer.native);
        buffers = null;
        foreach_reverse (device; heldDevices)
        {
            if (device.lender.length != 0)
            {
                context.modules().releaseDomainResource(device.lender);
                continue;
            }
            sulfur_status status = sulfur_device_close(device.native);
            if (status != SULFUR_STATUS_SUCCESS)
                stderr.writeln(sulfurComputeModuleIdentifier, ": closing the compute device '", device.name, "': ",
                    statusText(status), ".");
        }
        heldDevices = null;
        defaultHeld = null;
    }

    void destroyModule()
    {
    }

    sulfur_device* nativeDevice(ComputeDeviceHandle handle)
    {
        Device device = findDevice(handle);
        return device is null ? null : device.native;
    }

    ComputeStatus devices(out ComputeDeviceDescription[] result, out ComputeFailure failure)
    {
        sulfur_device_context* report;
        sulfur_status status = sulfur_device_init(&report);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.deviceUnavailable, statusText(status));
        scope (exit) sulfur_device_destroy(report);
        size_t count;
        status = sulfur_device_count(report, &count);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.deviceUnavailable, statusText(status));
        foreach (index; 0 .. count)
        {
            sulfur_device_info info;
            if (sulfur_device_get(report, index, &info) != SULFUR_STATUS_SUCCESS)
                continue;
            ComputeDeviceDescription description;
            description.index = index;
            description.name = fromStringz(info.name.ptr).idup;
            description.kind = deviceKind(info.type);
            description.features = featureNames(info.capabilities);
            foreach (device; heldDevices)
                if (device.index == index)
                    description.handle = device.handle;
            result ~= description;
        }
        foreach (device; heldDevices)
            if (device.index == size_t.max)
                result ~= ComputeDeviceDescription(size_t.max, device.name, device.kind, featureNames(device.enabled),
                    device.handle, true);
        return ComputeStatus.success;
    }

    ComputeStatus defaultDevice(out ComputeDeviceHandle handle, out ComputeFailure failure)
    {
        Device device;
        if (!resolveDefault(device, failure))
            return failure.status;
        handle = device.handle;
        return ComputeStatus.success;
    }

    ComputeStatus openDevice(size_t index, out ComputeDeviceHandle handle, out ComputeFailure failure)
    {
        Device device;
        if (!openReported(index, device, failure))
            return failure.status;
        handle = device.handle;
        return ComputeStatus.success;
    }

    ComputeStatus selectDevice(const(string)[] requiredFeatures, out ComputeDeviceHandle handle,
        out ComputeFailure failure)
    {
        sulfur_compute_capabilities required;
        foreach (feature; requiredFeatures)
            if (!enableFeature(required, feature))
                return fail(failure, ComputeStatus.invalidDescription, "unknown device feature '" ~ feature ~ "'");
        Device device;
        if (!deviceWith(required, device, failure))
            return failure.status;
        handle = device.handle;
        return ComputeStatus.success;
    }

    sulfur_buffer* nativeBuffer(ComputeBufferHandle handle)
    {
        Buffer buffer = findBuffer(handle);
        return buffer is null ? null : buffer.native;
    }

    ComputeStatus createBuffer(ComputeBufferDescription description, out ComputeBufferHandle handle,
        out ComputeFailure failure)
    {
        if (description.byteSize == 0)
            return fail(failure, ComputeStatus.invalidDescription, "a buffer needs at least one byte");
        Device device;
        if (description.device.isValid())
        {
            device = findDevice(description.device);
            if (device is null)
                return fail(failure, ComputeStatus.deviceUnavailable, "no device " ~ to!string(description.device.value));
        }
        else if (!resolveDefault(device, failure))
            return failure.status;
        sulfur_buffer_desc desc;
        desc.size = description.byteSize;
        desc.usage = description.usage == ComputeBufferUsage.uniform ? SULFUR_BUFFER_UNIFORM : SULFUR_BUFFER_STORAGE;
        desc.preference = SULFUR_MEMORY_AUTOMATIC;
        auto buffer = new Buffer;
        sulfur_status status = sulfur_buffer_create(device.native, &desc, &buffer.native);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(failure, ComputeStatus.failed, statusText(status));
        buffer.device = device;
        buffer.handle = ComputeBufferHandle(nextHandle++);
        buffer.usage = description.usage;
        buffer.byteSize = description.byteSize;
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
        return status == SULFUR_STATUS_SUCCESS ? ComputeStatus.success
            : fail(failure, ComputeStatus.failed, statusText(status));
    }

    ComputeStatus readBuffer(ComputeBufferHandle handle, ulong offset, ubyte[] bytes, out ComputeFailure failure)
    {
        Buffer buffer;
        if (!transferRange(handle, offset, bytes.length, buffer, failure))
            return failure.status;
        sulfur_status status = sulfur_buffer_read(buffer.native, offset, bytes.ptr, bytes.length);
        return status == SULFUR_STATUS_SUCCESS ? ComputeStatus.success
            : fail(failure, ComputeStatus.failed, statusText(status));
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
        if (description.workgroups[0] == 0 || description.workgroups[1] == 0 || description.workgroups[2] == 0)
            return fail(failure, ComputeStatus.invalidDescription, "workgroup counts must be positive");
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
        const(ShaderDefinition)* definition = workload.definition();
        if (!bindBuffers(workload, *definition, description.bindings, failure))
        {
            workload.program.release();
            return failure.status;
        }
        auto program = cast(ComputeProgram) workload.program.object();
        sulfur_compute_capabilities required;
        foreach (feature; definition.compute.requiredFeatures)
            enableFeature(required, feature);
        if (workload.buffers.length != 0)
        {
            workload.device = workload.buffers[0].device;
            foreach (buffer; workload.buffers)
            {
                if (buffer.device !is workload.device)
                {
                    workload.program.release();
                    return fail(failure, ComputeStatus.invalidDescription, "the workload's buffers are on different " ~
                        "devices; a workload runs on one device");
                }
            }
            if (!featuresCover(workload.device.enabled, required))
            {
                workload.program.release();
                return fail(failure, ComputeStatus.invalidProgram, "the device '" ~ workload.device.name ~
                    "' holding the workload's buffers lacks features the program requires");
            }
        }
        else if (!deviceWith(required, workload.device, failure))
        {
            workload.program.release();
            return failure.status;
        }
        status = sulfur_compute_prepare(program.native, workload.device.native, &workload.pipeline);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            workload.program.release();
            return fail(failure, ComputeStatus.invalidProgram, "the device cannot run the program: " ~ statusText(status));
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

    ComputeStatus dispatch(ComputeWorkloadHandle handle, out ComputeFailure failure)
    {
        Workload workload = findWorkload(handle);
        if (workload is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(handle.value));
        workload.requested = true;
        return ComputeStatus.success;
    }

    ComputeStatus setParameter(ComputeWorkloadHandle handle, string name, const(double)[] values,
        out ComputeFailure failure)
    {
        Workload workload = findWorkload(handle);
        if (workload is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(handle.value));
        ShaderFailure shaderFailure;
        return parameterResult(workload.parameters.set(*workload.definition(), name, values, shaderFailure),
            shaderFailure, failure);
    }

    ComputeStatus parameter(ComputeWorkloadHandle handle, string name, out double[] values, out ComputeFailure failure)
    {
        Workload workload = findWorkload(handle);
        if (workload is null)
            return fail(failure, ComputeStatus.workloadNotFound, "no workload " ~ to!string(handle.value));
        ShaderFailure shaderFailure;
        return parameterResult(workload.parameters.get(*workload.definition(), name, values, shaderFailure),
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
            release(workload);
            workloads = workloads[0 .. index] ~ workloads[index + 1 .. $];
            return true;
        }
        return false;
    }

    /// The default device, chosen on first use: the device an active module lends, otherwise the
    /// first reported device among discrete, integrated, virtual and CPU devices, in that order.
    private bool resolveDefault(out Device device, ref ComputeFailure failure)
    {
        if (defaultHeld !is null)
        {
            device = defaultHeld;
            return true;
        }
        if (borrowLentDevice(device))
        {
            defaultHeld = device;
            return true;
        }
        sulfur_device_context* report;
        sulfur_status status = sulfur_device_init(&report);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            fail(failure, ComputeStatus.deviceUnavailable, statusText(status));
            return false;
        }
        size_t count;
        status = sulfur_device_count(report, &count);
        static immutable sulfur_device_type[] preference = [SULFUR_DEVICE_TYPE_DISCRETE_GPU,
            SULFUR_DEVICE_TYPE_INTEGRATED_GPU, SULFUR_DEVICE_TYPE_VIRTUAL_GPU, SULFUR_DEVICE_TYPE_CPU,
            SULFUR_DEVICE_TYPE_OTHER];
        size_t chosen = size_t.max;
        foreach (type; preference)
        {
            foreach (index; 0 .. status == SULFUR_STATUS_SUCCESS ? count : 0)
            {
                sulfur_device_info info;
                if (chosen == size_t.max && sulfur_device_get(report, index, &info) == SULFUR_STATUS_SUCCESS &&
                    info.type == type)
                    chosen = index;
            }
        }
        sulfur_device_destroy(report);
        if (chosen == size_t.max)
        {
            fail(failure, ComputeStatus.deviceUnavailable, status == SULFUR_STATUS_SUCCESS
                ? statusText(SULFUR_STATUS_NO_PHYSICAL_DEVICES) : statusText(status));
            return false;
        }
        if (!openReported(chosen, device, failure))
            return false;
        defaultHeld = device;
        return true;
    }

    /// Borrows the device of an active module that lends one, such as the graphics provider, and
    /// keeps that module active while the device is held.
    private bool borrowLentDevice(out Device device)
    {
        foreach (identifier; context.modules().activeModuleIdentifiers())
        {
            auto lender = cast(SulfurDeviceLender) context.modules().activeModule(identifier);
            sulfur_device* native = lender is null ? null : lender.lentDevice();
            if (native is null)
                continue;
            device = new Device;
            device.handle = ComputeDeviceHandle(nextHandle++);
            device.native = native;
            device.lender = identifier;
            device.name = "device of " ~ identifier;
            device.kind = ComputeDeviceKind.other;
            cast(void) sulfur_device_enabled_features(native, &device.enabled);
            context.modules().retainDomainResource(identifier);
            heldDevices ~= device;
            return true;
        }
        return false;
    }

    /// Opens the reported device `index` with every feature it supports, or returns it when held.
    private bool openReported(size_t index, out Device device, ref ComputeFailure failure)
    {
        foreach (held; heldDevices)
        {
            if (held.index == index)
            {
                device = held;
                return true;
            }
        }
        sulfur_device_context* report;
        sulfur_status status = sulfur_device_init(&report);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            fail(failure, ComputeStatus.deviceUnavailable, statusText(status));
            return false;
        }
        scope (exit) sulfur_device_destroy(report);
        sulfur_device_info info;
        status = sulfur_device_get(report, index, &info);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            fail(failure, ComputeStatus.deviceUnavailable, "no reported device " ~ to!string(index) ~ ": " ~
                statusText(status));
            return false;
        }
        auto opened = new Device;
        status = sulfur_device_open(report, index, &info.capabilities, &opened.native);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            fail(failure, ComputeStatus.deviceUnavailable, "unable to open '" ~ fromStringz(info.name.ptr).idup ~
                "': " ~ statusText(status));
            return false;
        }
        opened.handle = ComputeDeviceHandle(nextHandle++);
        opened.index = index;
        opened.name = fromStringz(info.name.ptr).idup;
        opened.kind = deviceKind(info.type);
        if (sulfur_device_enabled_features(opened.native, &opened.enabled) != SULFUR_STATUS_SUCCESS)
            opened.enabled = info.capabilities;
        heldDevices ~= opened;
        device = opened;
        return true;
    }

    /// The default device when its enabled features cover `required`, otherwise another held device
    /// that covers them, otherwise the first reported device that supports them, opened.
    private bool deviceWith(const ref sulfur_compute_capabilities required, out Device device, ref ComputeFailure failure)
    {
        if (!resolveDefault(device, failure))
            return false;
        if (featuresCover(device.enabled, required))
            return true;
        foreach (held; heldDevices)
        {
            if (featuresCover(held.enabled, required))
            {
                device = held;
                return true;
            }
        }
        sulfur_device_context* report;
        sulfur_status status = sulfur_device_init(&report);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            fail(failure, ComputeStatus.deviceUnavailable, statusText(status));
            return false;
        }
        size_t count;
        size_t chosen = size_t.max;
        if (sulfur_device_count(report, &count) == SULFUR_STATUS_SUCCESS)
        {
            foreach (index; 0 .. count)
            {
                sulfur_device_info info;
                if (chosen == size_t.max && sulfur_device_get(report, index, &info) == SULFUR_STATUS_SUCCESS &&
                    featuresCover(info.capabilities, required))
                    chosen = index;
            }
        }
        sulfur_device_destroy(report);
        if (chosen == size_t.max)
        {
            fail(failure, ComputeStatus.deviceUnavailable, "no device supports the required features " ~
                to!string(featureNames(required)));
            return false;
        }
        return openReported(chosen, device, failure);
    }

    private Device findDevice(ComputeDeviceHandle handle)
    {
        foreach (device; heldDevices)
            if (device.handle == handle)
                return device;
        return null;
    }

    /// Matches the description's bindings to the program's: every declared binding bound once, to a
    /// buffer of the matching usage, within the buffer.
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
            ComputeBufferUsage expected = declared.kind == ShaderBindingKind.uniformBuffer
                ? ComputeBufferUsage.uniform : ComputeBufferUsage.storage;
            ulong size = match.size == 0 && match.offset < buffer.byteSize ? buffer.byteSize - match.offset : match.size;
            if (buffer.usage != expected || size == 0 || match.offset > buffer.byteSize ||
                size > buffer.byteSize - match.offset)
            {
                fail(failure, ComputeStatus.invalidDescription, "binding " ~ to!string(declared.binding) ~
                    " needs a range of a " ~ to!string(expected) ~ " buffer");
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
        if (workload.pipeline !is null)
        {
            sulfur_status status = sulfur_compute_pipeline_destroy(workload.pipeline);
            if (status != SULFUR_STATUS_SUCCESS)
                stderr.writeln(sulfurComputeModuleIdentifier, ": destroying the pipeline of '", workload.programResource,
                    "': ", statusText(status), ".");
            workload.pipeline = null;
        }
        workload.program.release();
    }

    private void releaseDomain(ulong domainIdentifier)
    {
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
        if (workload.domain !is null && workload.domain.state() != DomainLifecycleState.running)
            return false;
        return workload.schedule == ComputeSchedule.everyTick || workload.requested;
    }

    /// Dispatches every due workload, one Sulfur batch per device (a batch runs on one device), in
    /// creation order, with a full barrier between consecutive stages so each sees the writes of the
    /// ones before it on its device.
    private sulfur_status dispatchDue()
    {
        foreach (device; heldDevices)
        {
            Workload[] dispatched;
            sulfur_compute_stage[] stages;
            foreach (workload; workloads)
            {
                if (workload.device !is device || !due(workload))
                    continue;
                sulfur_compute_stage stage;
                stage.pipeline = workload.pipeline;
                stage.dispatch.bindings = workload.bindings.ptr;
                stage.dispatch.binding_count = cast(uint) workload.bindings.length;
                const(ubyte)[] parameters = workload.parameters.bytes();
                stage.dispatch.push_constants = parameters.length == 0 ? null : parameters.ptr;
                stage.dispatch.push_constant_size = cast(uint) parameters.length;
                stage.dispatch.workgroups = workload.workgroups;
                stage.dependencies = stages.length == 0 ? SULFUR_COMPUTE_DEPENDENCY_NONE : SULFUR_COMPUTE_DEPENDENCY_ALL;
                stages ~= stage;
                dispatched ~= workload;
            }
            if (stages.length == 0)
                continue;
            sulfur_compute_batch batch;
            batch.stages = stages.ptr;
            batch.stage_count = cast(uint) stages.length;
            sulfur_compute_timing timing;
            sulfur_status status = sulfur_compute_execute_batch(&batch, &timing);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                stderr.writeln(sulfurComputeModuleIdentifier, ": dispatching ", stages.length, " workloads on '",
                    device.name, "': ", statusText(status), ".");
                return status;
            }
            foreach (workload; dispatched)
            {
                workload.requested = false;
                ++workload.dispatches;
            }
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
            SulfurComputeModule self = cast(SulfurComputeModule) user;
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
            return (cast(SulfurComputeModule) user).dispatchDue();
        }
        catch (Exception)
        {
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }
}

private string statusText(sulfur_status status)
{
    return fromStringz(sulfur_status_string(status)).idup;
}

/// The Sulfur compute provider. It runs in the `client`, `server`, `headless` and `designer`
/// environments and depends on no graphics, window or UI module. Compute programs run only from
/// resource providers whose content `context.contentTrust()` permits.
ModuleDescriptor sulfurComputeModuleDescriptor(EngineContext context)
{
    ComputeProgramLoader loader = new ComputeProgramLoader(ShaderSourceAccess(context.resources(),
        context.contentTrust()));
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurComputeModuleIdentifier;
    descriptor.displayName = "Sulfur Compute";
    descriptor.description = "Compute programs and workloads dispatched by Sulfur Compute from the engine's runtime.";
    descriptor.semanticVersion = ModuleVersion(0, 2, 0);
    descriptor.providedCapabilities = [computeCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client, ModuleExecutionEnvironment.server,
        ModuleExecutionEnvironment.headless, ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurComputeModule(context, loader);
    return descriptor;
}
