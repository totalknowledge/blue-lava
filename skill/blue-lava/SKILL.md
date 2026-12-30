---
name: blue-lava
description: Build games, simulations, and interactive applications on Blue Lava, and change the Blue Lava D engine. Use for Blue Lava capabilities, domains, entities, components, systems, Designer, Player, Server, Server Admin, CLI, SDK releases, cooking, Wardrobe game content, or Sulfur-backed scene, graphics, shaders, windows, input, UI, physics, math, audio, video, cutscenes, scripting, persistence, and networking.
---

# Blue Lava

Blue Lava is a modular D engine for games, scientific simulations, and interactive applications on Linux and native Windows x86-64. Sulfur supplies native foundations. Wardrobe supplies installed content and durable storage. Blue Lava owns capability selection, gameplay and simulation orchestration, and application content.

Apply the core rules below on every Blue Lava task. Then read **only** the `references/*.md` file(s) matching the active subsystem before writing code. Also apply the Sulfur or Wardrobe skill when a change crosses that boundary. Do not read every reference, and do not scan the whole tree to rediscover these rules.

Authoritative decisions are in `ARCHITECTURE.md`. This skill is the working subset. Do not contradict an accepted decision to fit an implementation.

## Core rules

### 1. Select capabilities; do not assume a game

Applications declare the capabilities they need. Core activates that set atomically. Headless work must not link or initialize windows, input, or UI. Local play must not require a network or a separate Server process. Optional capabilities stay optional: physics, audio, video, scripting, persistence, graphics, and networking.

Capability names are stable strings such as `bluelava.scene`. The default native provider id ends in `.sulfur` (for example `bluelava.scene.sulfur`). When more than one provider is registered, select it with `--provider CAPABILITY=ID`. Report ambiguity. Never select a physical device; Sulfur owns device choice.

Core must not depend on Player, Server, or Designer. Shared engine behavior belongs in Core or in the module that owns the capability, not copied into each executable.

### 2. Sulfur and Wardrobe own foundations

Use Sulfur's highest-level generic API that satisfies the requirement. Do not reimplement graphics, math, physics, audio, video, windowing, input, UI, scheduling, synchronization, networking transport, format loading, or language execution. Do not parse X3D, glTF, GLB, or other formats Sulfur already loads. Do not add a second runtime, event bus, scheduler, cache architecture, or serializer.

Use Wardrobe for installed game content, preferences, and saves. Core stays storage-neutral. Do not invent another asset package format.

Missing foundation behavior is requested by opening a GitHub issue on [totalknowledge/sulfur](https://github.com/totalknowledge/sulfur) or [totalknowledge/wardrobe](https://github.com/totalknowledge/wardrobe). Search open issues first, and do not request behavior the current SDK already provides. Do not modify `../sulfur` or `../wardrobe` from this repository. Work that is waiting on an SDK must not break the normal build.

### 3. Own native resources explicitly

`EngineContext` owns native lifetime. Destroy dependents first: domain state, modules, the resource cache, providers, then the runtime. Cancel or finish asynchronous work before releasing what it uses. Destruction must be safe to repeat and must not ignore a failed release. Do not store live native handles or runtime entity ids in Wardrobe records. Scripts receive game-level handles, not native pointers.

### 4. Keep steady-state execution predictable

Do not allocate with the D garbage collector, block on disk or the network, or create and destroy resources on the steady-state simulation or frame path. Simulation stepping is independent of rendering frequency. Reuse query buffers, workers, and temporary storage. Do not create a thread per entity, component, or system. Do not add a competing scheduler. Engine interfaces and shared engine state must be safe for the threads that are allowed to call them.

### 5. Build and verify

Blue Lava 0.26.1230 targets Linux and native Windows x86-64 with Bazel 9.3.3 (or Bazelisk). Linux uses LDC 1.43.0 and glibc 2.43 with Wayland and Vulkan. Windows uses DMD, Git for Windows, Visual Studio 2026 C++ Build Tools (Visual Studio 2022 does not link the official Sulfur SDK), the Windows SDK, LLVM, Python 3, and Rust with the MSVC target. Bazel fetches and verifies the official Sulfur SDK (0.26.1230 or newer) on both platforms and the Wardrobe client SDK (built from source on Windows). WebTransport, remote Server Admin connections, and script sandbox workers are Linux-only.

```bash
# Linux (set TMPDIR if /tmp is small)
if [[ -d /media/windows/tmp && -w /media/windows/tmp ]]; then export TMPDIR=/media/windows/tmp; fi
bazel build //...
bazel test //...

# Release build on Linux or Windows (use bazelisk on Windows)
bazel build --config=release //...
```

Run the affected target while iterating, then the broader suite the change can break. The public engine version is `BlueLavaEngineVersion` in `core/source/bluelava/core/module_descriptors.d` and `version` in `MODULE.bazel`. Keep them the same and check the public version test in `core/source/bluelava/core/package.d`. See `project.md` for the SDK layout and release checks. Runtime libraries are MIT. Development tooling, including `//cli:bluelavacli`, `//cooking`, and `//designer:bluelava-designer`, is GPL-3.0-or-later and must not be linked into a redistributable player.

## On-demand component routing

| Task / Subsystem | Reference |
| --- | --- |
| Engine context, modules, domains, entities, components, systems, manifests, resources, native C ABI | [references/core.md](references/core.md) |
| Designer, Player, Server, Server Admin, CLI, sessions, selective gameplay domains, SDK releases | [references/execution.md](references/execution.md) |
| Scene, scene presentation, pane reuse, batched mounts/removals, graphics, shaders, windows | [references/presentation.md](references/presentation.md) |
| Input actions, bindings, native UI, stacking order, password fields | [references/input-ui.md](references/input-ui.md) |
| Physics, math, compute, and audio | [references/simulation.md](references/simulation.md) |
| Video playback, presentation, recording, and cutscenes | [references/media.md](references/media.md) |
| Script bindings, `backgroundUpdate`, native modules (`.so`/`.dll`), build hooks, and trust | [references/scripting.md](references/scripting.md) |
| Saves, preferences, installed content, cooking, hash caching, packages, Store logos | [references/persistence.md](references/persistence.md) |
| Networking, participants, authority, and replication | [references/networking.md](references/networking.md) |

## Cross-cutting references

- Project examples under `examples/` (`causal-horizon`, `classic-chess`, `platformer`) must use public capabilities. Do not add engine features that exist only for one example, and do not hide reusable engine behavior inside an example.
- Documentation: [Getting started](https://totalknowledge.github.io/blue-lava/getting-started.html) · [CLI](https://totalknowledge.github.io/blue-lava/cli.html) · [Scripting](https://totalknowledge.github.io/blue-lava/scripting.html) · [D API reference](https://totalknowledge.github.io/blue-lava/api/) · [Changelog](https://totalknowledge.github.io/blue-lava/changelog.html)
