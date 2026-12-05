# Sulfur request 016: device sharing between Graphics and Compute

## Requested by

Blue Lava's Compute module (`bluelava.compute.sulfur`), which reuses the Graphics device obtained through `sulfur_graphics_get_device` instead of opening a second logical device, and opens devices of its own only for headless execution, additional GPUs and missing features (ARCHITECTURE.md PD-10).

## Need

Blue Lava can borrow the Graphics device and run Sulfur Compute batches on it today. Five gaps in public Sulfur APIs limit how far that reuse goes. Each one is generic device coordination, so it belongs in Sulfur rather than in Blue Lava.

### 1. Selecting the Graphics device before the first target

`sulfur_graphics_get_device` returns `SULFUR_STATUS_UNSUPPORTED` until the first pane or offscreen target is created, because the Graphics context selects its device then. When compute is first used before a frame has been drawn, which is common during startup, Blue Lava can only open a second device, and Graphics later opens its own.

Proposed, either of:

```c
/* Selects and opens the context's device now, for offscreen use; windows still check surface support. */
sulfur_status sulfur_graphics_context_select_device(sulfur_graphics_context *context);

/* Creates a Graphics context on a device the caller opened and keeps open for the context's lifetime. */
sulfur_status sulfur_graphics_context_create_on_device(sulfur_device *device,
    sulfur_graphics_context **context);
```

### 2. Identifying an opened device

An opened `sulfur_device` cannot be related to the entries `sulfur_device_get` reports. Blue Lava therefore cannot tell whether the borrowed Graphics device is the same physical device as a reported index the game asks for. It also cannot name the device or report its type. Only `sulfur_device_enabled_features` is available.

Proposed:

```c
/* Fills `info` for the physical device `device` was opened on, and its index in `context`'s report. */
sulfur_status sulfur_device_get_opened_info(const sulfur_device *device,
    const sulfur_device_context *context, size_t *index, sulfur_device_info *info);
```

### 3. Compute features on the Graphics device

The Graphics context opens its device with Graphics requirements only. A compute program that needs a feature the device supports but did not enable, such as 64-bit integers or a subgroup operation, cannot run on it. Blue Lava has to open a second device for that program.

Proposed: a way to ask the Graphics context to enable additional `sulfur_compute_capabilities` when it opens its device, for example a field of the description used by request 1, or a setter that must be called before the device is selected.

### 4. Graphics and compute synchronization without a host wait

Compute batches on the borrowed device complete before `sulfur_compute_execute_batch` returns. For results to feed rendering in the same frame without a CPU round trip, two things are needed:

- A compute buffer usable as a Graphics input, such as a vertex, instance or storage buffer read by a geometry shader.
- An ordering guarantee between a submitted compute batch (`sulfur_compute_submit_batch`) and the Graphics work recorded later on the same device, such as a semaphore or timeline value Graphics waits on.

Blue Lava adds no Vulkan synchronization of its own.

### 5. The scheduler on caller-held devices

`sulfur_scheduler_execute` partitions a workload across the devices it discovers and opens itself, with host-memory inputs and outputs. Blue Lava would like partitioned multi-GPU host workloads to include the borrowed Graphics device and devices the compute provider already holds, without the scheduler opening further logical devices on them.

Proposed: a scheduler option that lists the `sulfur_device` handles to use, held by the caller and borrowed for the call.

## Current Blue Lava behavior

- Compute borrows the Graphics device when the active Graphics provider has one when compute is first used. Otherwise it opens its own device, preferring discrete, then integrated, virtual, CPU and other device types.
- `openDevice(index)` and `selectDevice(features)` open more devices independently. Each device runs its own batch per tick.
- Partitioned scheduler workloads are not exposed.
