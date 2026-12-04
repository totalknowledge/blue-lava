# Blue Lava Architectural Decisions

This file records the architectural decisions made for Blue Lava and the ones still waiting for confirmation. Read it before changing module boundaries, adding a module, or changing how Blue Lava reaches Sulfur. Add a new entry when a decision is made, and move a pending entry to accepted only when the project owner confirms it.

`docs/architecture.md` describes how the current code works. This file records why it is shaped that way and where new work belongs.

## Accepted decisions

### AD-1. Sulfur first

Keep as much functionality in Sulfur as possible. Blue Lava consumes Sulfur's public C API and adds game-specific and simulation-specific behavior on top of it.

- Codex makes all changes inside Sulfur. Blue Lava agents do not edit `../sulfur`.
- When Sulfur is missing something Blue Lava needs, write a numbered proposal in `sulfur-requests/` that names the missing capability, the proposed public API, and the Blue Lava code waiting for it.
- Blue Lava code that waits on a requested Sulfur API stays in the tree behind a Bazel target tagged `manual`, so `bazel build //...` stays green until the API ships.

### AD-2. Applications select, Core coordinates, modules implement, Sulfur provides

```text
  Player        Server        Designer          applications: choose capabilities
     \             |             /
      Blue Lava Core                            module selection, activation,
                                                dependencies, ownership, lifecycle
           |
  Optional Blue Lava modules                    graphics, scene, window, input,
                                                physics, animation, audio, UI, network
           |
  Sulfur (default)  |  alternative libraries    native implementations
```

- An application asks Core for capabilities, such as `bluelava.window` or `bluelava.ui`. It does not know how Sulfur initializes Vulkan, creates a window, or opens an audio context.
- Core owns access to the Sulfur Runtime, Events, Scheduler, resource caching and asset resolution. Core resolves which module provides each requested capability, orders dependencies, activates the modules, and tears them down in reverse order.
- Core does not contain the Sulfur integrations for optional subsystems. Each optional subsystem is a runtime module that initializes and manages its own Sulfur subsystem.
- Sulfur is the default implementation of every module. A different library can provide the same capability through its own module without changing the Player.

### AD-3. Responsibility breakdown

| Sulfur capability | Blue Lava owner |
| --- | --- |
| Runtime | Core |
| Events | Core |
| Scheduler | Core |
| Resource caching | Core (consumes Sulfur's cache, see AD-9) |
| Asset resolution | Core |
| Language embedding | Core scripting integration (see AD-10) |
| Mathematics | Used wherever needed |
| Graphics | Graphics module |
| Scene management | Scene module |
| Windowing | Window module |
| Input | Input module |
| Physics | Physics module |
| Animation | Animation module |
| Audio | Audio module |
| UI | UI module |
| Networking | Network module |

### AD-4. Capabilities and providers

- A capability is a stable string identifier in the `bluelava.` namespace, such as `bluelava.window`, `bluelava.input` and `bluelava.ui`. Each module's `api` package exports its capability identifier and any library-neutral interface.
- A provider is a module whose `ModuleDescriptor` lists the capability in `providedCapabilities`. Provider identifiers name the capability and the library, such as `bluelava.window.sulfur`.
- `ModuleRegistry.activateCapabilities` activates the provider for each requested capability. When more than one provider is registered for a capability, the application chooses one with `ModuleRegistry.selectCapabilityProvider`. An unselected capability with several providers is rejected as ambiguous rather than picked silently.
- `ModuleRegistry.capabilityProvider` returns the active module for a capability. Applications cast it to the capability's library-neutral interface, such as `WindowCapability`.
- A failed `activateCapabilities` call deactivates every module it activated, so a partial capability set is never left running.
- Library-specific modules may depend on each other directly. The Sulfur UI module requires the Sulfur window and input modules because Sulfur UI renders into Sulfur window frames. Replacing the UI library therefore means supplying the UI provider and the providers it requires.

### AD-5. Module layout

Each runtime module lives in `modules/<name>/` and has separate Bazel targets:

- `<name>_api`: capability identifier, request structures and library-neutral interfaces. It does not depend on Sulfur, so alternative providers and applications can use it alone.
- `<name>_sulfur`: the Sulfur provider. It depends on Core, the module's `api` target, and only the Sulfur SDK libraries it uses.

Alternative providers add their own `<name>_<library>` target. Modules are added when there is work for them, not as empty directories.

### AD-6. Repository organization

```text
bluelava/
├── core/             headless engine library
├── player/           generic game runtime
├── server/           dedicated headless runtime (not started)
├── designer/         GPL development environment (not started)
├── modules/          optional runtime modules
│   ├── window/
│   ├── input/
│   └── ui/           (graphics, scene, physics, animation, audio, network to follow)
└── integrations/
    ├── sulfur/       Sulfur native bindings
    └── wardrobe/     Wardrobe storage integration
```

The Player and runtime modules are developed in parallel. Each Player feature that needs a Sulfur subsystem is built as a reusable module first.

### AD-7. Integrations supply bindings, modules link libraries

- `integrations/sulfur` holds one D ImportC translation unit, `sulfur_bindings.c`, that declares the Sulfur public headers Blue Lava uses. One translation unit keeps one D type per Sulfur handle, so Core and the modules can pass handles such as `sulfur_event_loop*` to each other without casts.
- Declaring a header does not link its library. Each module depends on the `@sulfur_sdk` target for the Sulfur libraries it calls, so a headless build never links windowing, graphics or UI.
- `integrations/wardrobe` holds the Wardrobe bindings and the Wardrobe resource provider. Wardrobe stays optional.

### AD-8. Module sets by application

| Module | Single-player game | Dedicated server | Headless scientific simulation |
| --- | --- | --- | --- |
| Core | ✓ | ✓ | ✓ |
| Graphics | ✓ | | |
| Scene | ✓ | Optional | Optional |
| Window | ✓ | | |
| Input | ✓ | | |
| Physics | ✓ | ✓ | ✓ |
| Audio | ✓ | | |
| UI | ✓ | | |
| Network | Optional | ✓ | Optional |
| Scripting | Optional | Optional | Optional |
| Wardrobe | Optional | Optional | Optional |

Execution environments enforce this at activation. The window, input and UI providers support only the `client` and `designer` environments, so a `server` or `headless` context cannot activate them.

### AD-9. Sulfur owns the generic resource cache

Sulfur owns the generic resource cache. Blue Lava consumes it and keeps game-specific resource identity, providers and lifetime policy. `core/source/bluelava/core/resource_cache.d` is tagged `manual` until `<sulfur/cache.h>` ships in the Sulfur SDK.

### AD-10. Scripting is split between Sulfur and Core

Sulfur owns the language runtimes, adapter registration, execution contexts and permissions. Core exposes the `bluelava` script API as one language-neutral binding table. WebAssembly is enabled by default. JavaScript, Python and Java are configurable. See `docs/scripting.md`. The runtime targets are tagged `manual` until the Sulfur Embed targets are acquired.

## Pending decisions

These are proposed and implemented as defaults where noted, but are not confirmed by the project owner.

### PD-1. Script API surfaces start off

Every `bluelava` script API surface starts disabled. A game grants each surface explicitly through Sulfur execution-binding grants.

### PD-2. Yes/no results return 1 or 0

Script API calls that answer yes or no return the integer 1 or 0, so every language adapter sees the same value type.

### PD-3. Parallel script systems get one context each

A script system registers as serial by default and then runs in the `ScriptRuntime` context on the Runtime owner thread. A system registered with `parallel` declares the components it reads, writes and excludes, and the scheduler plans it into parallel waves like a native system. Each parallel system gets its own Sulfur Embed context, which Core creates with the runtime's adapter and policy and the Player or Server fills through a `ScriptContextLoader`. That context exposes only the domain, entity and component functions, limited to the declared components, so every parallel system costs one interpreter. Core hands the context to the worker thread before the system runs.

Core refuses `parallel` until Sulfur can move an idle context to another thread (`sulfur-requests/004-embed-context-thread-handoff.md`). WebAssembly also needs several contexts per process (`sulfur-requests/005-webassembly-multiple-contexts.md`). Java stays serial, because Sulfur allows one Java VM per process.

## Open questions

- Linked providers. The Player currently links the Sulfur providers statically and registers them in `player/source/bluelava/player/providers.d`. Shipping a different library without relinking the Player needs those providers loaded as native modules through `include/bluelava/module.h`.
- Scripting and Wardrobe as modules. Both are optional today through separate Bazel targets, but neither is activated through capabilities yet.
