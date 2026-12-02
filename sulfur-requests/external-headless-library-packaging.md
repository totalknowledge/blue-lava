# Sulfur External Headless Library Packaging

## Required capability

Provide reproducible external artifacts for the public headless Status, Event and Runtime libraries without requiring consumers to build or vendor private Sulfur sources.

## Reason Blue Lava requires it

Blue Lava consumes Sulfur through D ImportC/direct ABI declarations and DUB. The initial native integration must distribute the public Status, Event and Runtime declarations and libraries separately from Sulfur's source repository.

## Relevant existing functionality

- Public headers: `include/sulfur/status.h`, `include/sulfur/event.h`, `include/sulfur/runtime.h`, and required public `include/sulfur/device.h` declarations.
- Public Bazel targets: `//:sulfur_status`, `//:sulfur_event`, and `//:sulfur_runtime`.
- Sulfur's Event and Runtime targets are independent of Vulkan, graphics, windowing and UI.
- Bazel emits `libsulfur_event.so` and `libsulfur_runtime.so`.
- Sulfur emits `libsulfur_status.a`.

## Identified deficiency

The Status target is not currently part of Sulfur's external public library surface: it has restricted visibility and is static-only. Runtime and Event shared artifacts also do not provide a complete install/runtime dependency relationship. The inspected Runtime `.so` unresolved symbols include Event APIs, but its ELF dynamic dependency metadata only records libc and no `libsulfur_event.so` SONAME dependency.

Blue Lava cannot currently acquire a complete publicly supported external SDK package by direct public build metadata. It instead copies Bazel outputs and headers using an integration-specific script.

## Proposed implementation requirements

1. Expose Status, Event and Runtime as documented public external-consumption targets.
2. Emit supported static and/or shared library artifacts for the Linux target.
3. Ensure Runtime declares and resolves its Event dependency when built as a shared library.
4. Provide an install/export layout containing public headers, library files, a license notice and a version or source-revision manifest.
5. Preserve independently selectable Event and Runtime capabilities.
6. Avoid adding Vulkan, graphics, windowing or UI dependencies to Status, Event or Runtime.
7. Keep Sulfur's existing Bazel build system authoritative.
8. Provide stable SONAME and public ABI metadata where shared libraries are distributed.

## Public API and interoperability requirements

Keep existing public C23 signatures in `status.h`, `event.h` and `runtime.h` unchanged unless a compatibility revision is explicitly proposed and tested. Preserve opaque handle types, callback calling conventions, integer widths and resource ownership contracts.

## Resource ownership and lifecycle

The package must preserve public creation/destruction ownership contracts and must not require graphics initialization or device discovery for Event or Runtime operation.

## Testing and verification

Test external SDK acquisition and linking from outside the Sulfur repository. Verify:

- Status string lookup.
- Event context create/destroy.
- Event handler callbacks.
- Runtime create/initialize/tick/shutdown/destroy.
- Repeated resource creation and destruction.
- Dynamic linking without Vulkan or graphics.
- Static linking without unresolved Event symbols.

## Acceptance criteria

- Public external build targets exist for Status, Event and Runtime.
- Headers and libraries can be installed or exported as a complete package.
- A version/revision manifest is available.
- Shared libraries declare their Sulfur Event dependency explicitly or document a deliberately static-only strategy.
- Runtime and Event tests pass from a consumer repository without a Sulfur source checkout.
- Sulfur public API and ABI behavior remains compatible.
