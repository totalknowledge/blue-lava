# Sulfur Native Integration

## Interoperability decision

Blue Lava uses direct D declarations with LDC and DUB for the initial Sulfur bindings. LDC successfully consumed the representative Status, Event and Runtime C headers in an ImportC compilation check, but the integration package uses direct `extern(C)` declarations for this initial ABI boundary.

This choice avoids maintaining headers through a wrapper library and keeps declarations limited to Status, Event and Runtime. Generated bindings and additional ImportC-based integration may be evaluated as later bindings expand.

Native ABI declarations are in `integrations/sulfur/source/bluelava/sulfur/native/package.d`. The public package namespace is `bluelava.sulfur`.

## Acquisition

Acquire local Sulfur artifacts from the Blue Lava repository root:

```bash
./tools/acquire-sulfur.sh
```

Dependency locations are configurable:

```bash
./tools/acquire-sulfur.sh --source /path/to/sulfur --destination /path/to/artifacts
```

The default source is `../sulfur` and the default destination is `external/sulfur/`. The acquisition process copies public headers, Status, Event and Runtime libraries, the Sulfur license and a source-revision manifest.

`external/` is excluded from Git. The source Sulfur repository is not modified.

## Library layout

```text
external/sulfur/
├── include/sulfur/
├── lib/linux-x86_64/
├── licenses/
└── manifest.json
```

The initial package uses the Linux shared libraries for Event and Runtime and the Sulfur Status archive. No Vulkan, Windowing, Graphics, UI or Audio library is required.

## Build and test

From `integrations/sulfur/`:

```bash
LD_LIBRARY_PATH=../../external/sulfur/lib/linux-x86_64 dub build --compiler=ldc2
LD_LIBRARY_PATH=../../external/sulfur/lib/linux-x86_64 dub build --compiler=ldc2 --build=release
LD_LIBRARY_PATH=../../external/sulfur/lib/linux-x86_64 dub test --compiler=ldc2
```

The native test creates and destroys Event contexts and Runtime contexts, registers an Event handler and a Runtime phase hook implemented in D, executes runtime and event operations, checks native error values and repeats resource cleanup.

## Existing core

From `core/`:

```bash
dub build --compiler=ldc2
dub build --compiler=ldc2 --build=release
dub test --compiler=ldc2
```

The integration package does not modify or initialize the existing core package and does not initialize Sulfur automatically.

## Ownership and linking limitations

Sulfur Event and Runtime objects are created and destroyed through their public create/destroy functions. D callback functions use `extern(C)` and contain no D exceptions.

At the inspected revision, the Sulfur Status target is restricted to Sulfur's test/internal build package and is distributed as a static archive. Event and Runtime are shared libraries; the Runtime shared library has unresolved Event symbols and does not itself provide an Event SONAME dependency. Blue Lava therefore links Runtime, Event and Status explicitly.

Runtime and Event shared-library discovery requires `LD_LIBRARY_PATH` or an equivalent installed-library and RPATH configuration. These limitations are recorded for a focused Sulfur external-packaging implementation request.
