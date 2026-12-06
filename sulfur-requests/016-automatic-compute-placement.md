# Sulfur request 016: compute output consumed by rendering

## Status

Mostly resolved. Sulfur now provides these, without the application selecting a device:

- Resident buffers: `sulfur_buffer_create` with `SULFUR_MEMORY_AUTOMATIC`, and `sulfur_buffer_read` and `sulfur_buffer_write`.
- Logical pipelines: `sulfur_compute_prepare`.
- Dependent batches: `sulfur_compute_batch` stages with dependency flags.
- Asynchronous submission: `sulfur_compute_submit` and `sulfur_compute_wait`.
- Three-dimensional dispatches.

Blue Lava's Compute module (`bluelava.compute.sulfur`) now binds Sulfur buffers and runs prepared pipelines. It opens no device and no scheduler. One gap remains.

## Requested by

Blue Lava's Compute and Scene Presentation modules (ARCHITECTURE.md PD-10). The project owner decided that Blue Lava has no device selection logic. Applications describe what to compute, and Sulfur decides where it runs.

## Need: Graphics consumes compute buffers

Compute results that feed rendering are useful in the same frame: generated geometry, particle state, simulation fields shown as textures. Graphics consumes a `sulfur_buffer` only through Sulfur's own deformers (`sulfur_graphics_mesh_deformer_get_vertices`). An application buffer that a compute pipeline wrote cannot be bound as vertex, instance or storage input to a graphics mesh or shader.

Requested:

- A way to bind a `sulfur_buffer` as Graphics input.
- Sulfur reconciles the placement of the producing pipeline and the consuming graphics context, so the data needs no host round trip. Blue Lava would describe only the consumer relationship, never a device.
- Sulfur orders the Compute and Graphics work without a host wait. Video decode and encode would later join the same ordering.

## Blue Lava code waiting for it

None yet. A component that feeds a compute buffer to a scene presentation is not designed until Sulfur can consume it.

## Ownership

Placement, residency and ordering across Compute, Graphics and Video belong to Sulfur. Blue Lava owns only which workloads produce which data and which presentations consume it.
