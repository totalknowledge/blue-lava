# Blue Lava Architectural Decisions

This document is the authoritative record of major architectural decisions for Blue Lava. It records lasting design choices, their rationale, and constraints future development must respect. It is not an implementation journal, API reference, milestone tracker, or list of routine engineering decisions. The engine internals documentation describes the current implementation; Git records development history.

Accepted decisions include the project owner's confirmed decisions and their direct architectural consequences. Pending decisions remain pending until explicitly confirmed. Existing implementation is not evidence of approval. Consolidate amendments into the relevant decision rather than creating an entry for each feature. Record historical decisions only when they explain a compatibility obligation or an intentional transition. Routine implementation choices that respect this architecture do not require approval.

## Accepted decisions

### AD-01. Sulfur first

Blue Lava is a modular game and simulation engine built on Sulfur. Sulfur supplies general-purpose native functionality; Blue Lava supplies gameplay, simulation orchestration, content, and application-specific behavior. Use Sulfur's highest-level generic public API that satisfies the requirement, then generic foundational APIs if necessary. Format- or adapter-specific calls are exceptional. Do not duplicate functionality already supplied by Sulfur.

Sulfur changes are made in the Sulfur project. Open a GitHub issue on [totalknowledge/sulfur](https://github.com/totalknowledge/sulfur) for missing functionality, naming the capability and the Blue Lava work that depends on it. Search open issues first, and do not request behavior the current SDK already provides. Do not change `../sulfur` without explicit authorization. Work awaiting an unavailable SDK capability must not break the normal build; temporary manual targets may isolate it until the capability ships. Acquire Sulfur through its distribution mechanism rather than modifying its SDK or duplicating bindings.

### AD-02. Core coordinates; applications select capabilities; modules implement

Core owns the engine context, module registration and activation, dependencies, lifecycle, domains, entities, components, systems, game configuration, and integration with Sulfur Runtime, Events, Scheduler and resource services. Player, Server and Designer choose capabilities and supply application-specific coordination. Optional providers implement the capabilities; Core does not implement optional subsystem integrations.

Capability interfaces are library-neutral. Sulfur is the default native implementation, but alternate providers may be supplied without changing application logic. Applications may explicitly choose a library provider when several compete; ambiguity is reported rather than silently resolved. This choice concerns libraries, never physical devices. Required capability activation is atomic, and dependencies determine lifecycle and teardown order.

### AD-03. Modular repository, linking and execution environments

Core is headless. Runtime modules separate library-neutral interfaces from provider implementations, linking only the native libraries they need. Native integrations provide shared bindings, not alternate implementations of the engine. Sulfur C declarations use one ImportC binding translation unit so native handles retain consistent types. Wardrobe remains a selectable integration rather than a dependency of Core.

Player, Server and Designer reuse Core and runtime modules. Windowed and headless Players are separate linked builds; the dedicated Server is optional. Headless execution supports simulation, scene loading and optional offscreen rendering without a display server, window, input or UI dependency. Audio, Video, Physics, Networking, Graphics and other optional capabilities are selected according to the application and execution environment. Runtime and reusable libraries remain MIT-licensed; the graphical Designer is GPL development tooling.

### AD-04. Sulfur owns execution and hardware management

Sulfur Runtime, Events and Scheduler supply execution, timing, event delivery and workload coordination. Blue Lava owns the gameplay systems, domain simulation policy and application behavior executed through those foundations. Do not introduce a competing general-purpose runtime, event mechanism or scheduler.

Applications specify the operation, not its physical execution device. Sulfur owns automatic device selection, placement, memory residency, transfers and synchronization. Numerical and scientific work uses Sulfur's high-level Math API; specialized programmable workloads may use the appropriate low-level shader or Compute interfaces. Graphics owns rendering shaders. Blue Lava must not select devices, create private device-specific caches or manage cross-device transfers to work around missing Sulfur functionality.

### AD-05. Resource providers, generic caching and asset resolution

Sulfur owns generic caching and asset resolution. Blue Lava owns game-level resource identity, provider selection, content origins and resource lifetime policy. Each EngineContext owns one game resource cache over its provider registry, backed by Sulfur's existing cache infrastructure. It participates in Sulfur Runtime collection and is released before its providers. Independent internal cache instances are acceptable; separate CPU and GPU cache architectures are not.

Resources from Wardrobe, built-in content and other providers are exposed to Sulfur through its generic asset provider interface, including relative references. Sulfur selects format and language adapters automatically from the available linked implementations. Blue Lava does not register or select individual format adapters at the application level. Explicit linking of an optional library is a deployment decision, not format-specific application logic. Resource identity, provider boundaries, invalidation and dependency lifetimes must remain correct across contexts and packages.

### AD-06. Wardrobe is the installed game content mechanism

Installed games use embedded Wardrobe databases as their content distribution mechanism. Installed content is opened read-only during play, with shared read-only access where multiple contexts or processes use it. Core remains storage-neutral; the Wardrobe integration supplies providers through the native client library. User preferences, save data and server deployment configuration are separate storage boundaries, not modifications to installed game content.

Manifests, prefabs, script definitions, shader definitions, cutscenes and other structured content are Wardrobe records; program and asset bytes are ordinary resources. Core owns validation, inheritance, instantiation and runtime identity. Stored definitions do not contain live native handles or runtime entity references. Use singular resource and drawer names.

### AD-07. Manifest-driven configuration and startup

The game manifest defines required and optional capabilities, configuration, domains and startup content. Core applies configuration, activates dependencies, creates domains and instantiates startup content in a coherent lifecycle. An application may request additional capabilities through its normal provider mechanism. A failure in required activation cannot leave a partially activated required set.

Game content, official content, user preferences and deployment configuration retain distinct authority and precedence. Installed content cannot grant itself user or operator privileges. The manifest supplies game identity and presentation metadata, including the title and icon. Startup and restoration must not duplicate authored content.

### AD-08. Deterministic native resource ownership

EngineContext owns native runtime lifetime. Domains keep their context reachable, and native teardown is explicit and deterministic rather than dependent on garbage collection. Destroy dependent resources before their dependencies: domains and their state, modules, cache, providers and runtime. Asynchronous work must be cancelled or completed before its dependencies are released. Destruction is safe to repeat and must not silently ignore failure to release owned resources.

Use existing Sulfur lifecycle events to announce relevant domain, entity and resource changes while the required native state still exists. No separate general-purpose Blue Lava event mechanism is needed.

### AD-09. Scripting ownership and language interoperability

Sulfur owns language execution, contexts, marshalling, sandbox workers, execution limits and native binding infrastructure. Core owns game, domain and entity script lifetimes, script definitions and game-specific binding exposure. Providers supply their authorized binding surfaces. Player and Server coordinate startup through Core rather than implementing separate scripting systems.

Use the common typed value model and Sulfur's generic language API. Scripts receive safe game-level handles, not native pointers. Compiled artifacts and source resources are loaded through the normal content provider and trust model. Language-specific ABI requirements belong inside Sulfur's adapter and script tooling, not in each consuming Blue Lava module.

**Historical decision (former PD-2):** Integer 0/1 was approved as the portable representation for yes/no script API results before full cross-language marshalling existed. That approval remains valid for existing bindings. Native boolean values are now the preferred representation for genuinely boolean results where Sulfur's adapters support them. Convert affected bindings opportunistically when related code is touched, with appropriate compatibility handling and tests. Do not launch a standalone engine-wide conversion or indiscriminately change numeric values that are not booleans.

### AD-10. Execution trust and signed content

Discovery, authorization, registration and execution are distinct. Native modules run with process privileges; discovery must never execute them. Untrusted code cannot grant itself capabilities or elevate its origin. Apply trust checks to the supplying package and its executable dependencies, including shaders and script resources.

The accepted trust model distinguishes three tiers:

- Installed first-party games are trusted to run; official expansions require verified integrity. Unverified expansions remain untrusted. First-party verification cannot be bypassed by stored mod authorizations.
- Public mods are untrusted by default. Native modules, scripts and executable shader content require appropriate user authorization. Mod authorization belongs to user preferences, not distributed game content. Public mod scripts execute in Sulfur's sandbox.
- Embedded document scripts are enabled by default under Sulfur's worker sandbox, subject to origin-specific and global disable controls. An explicit global script-disable setting overrides stored allowances. Community content and official expansions remain subject to their applicable trust requirements.

Specific-origin authorization overrides global authorization; explicit command-line choices take precedence over earlier stored choices, with denial overriding allowance for the same authorization. Explicitly supplied native module paths are treated as user-authorized. Official expansion verification uses Ed25519 signatures over a canonical SHA-256 resource manifest. Private signing keys never ship with the game; the trusted public key is embedded in the relevant verification application. Missing or failed verification does not confer trust.

### AD-11. Graphics, UI and built-in resources

Graphics is a replaceable capability and thin integration over Sulfur's native panes, targets, scene rendering and shader services. Windowed Graphics borrows the window's graphics context; offscreen Graphics can operate independently. Sulfur owns rendering order, composition, frame lifecycle, invalidation and presentation. Offscreen rendering is on demand by default, with continuous rendering available when requested. Panes that show scenes reuse their last frame until the scene, its camera or their size changes. UI uses Sulfur's controls, layout, input and pane composition; the window's default pane participates in the normal stacking order.

Game UI is described through library-neutral interfaces and built by the selected UI provider. Component bindings are the default way for controls to drive game state, allowing authored interfaces to work without scripts. Callbacks are also supported when appropriate, including native and authorized script callbacks. No mandatory component-write intermediary is imposed on every button or interaction. UI does not duplicate Sulfur's toolkit.

Blue Lava's built-in resources and branding use its normal read-only resource providers. Games supply their own assets through game content. Sulfur-owned fonts, themes and defaults stay in Sulfur. Windowed applications use game branding when supplied and engine branding as a fallback; headless applications do not require presentation assets.

### AD-12. Scene assets, instances, composition and coordinates

Scene is a replaceable capability over Sulfur's generic scene document, asset and instance APIs. Shared assets may have many runtime instances. Sulfur identifies formats, resolves and composes dependencies, evaluates scenes, handles animation, and converts coordinate conventions. Blue Lava owns gameplay associations and domain lifetime. Scene must operate independently of Graphics; a separate optional presentation capability renders scenes through the selected Graphics and Scene providers.

Domains and scene instances can select their coordinate convention and unit scale, rather than hardcoding axes or handedness. Authored coordinates remain available. Entities may be associated with occurrences in a shared world, or mount, append and replace scene resources. Transform authority must be explicit, with one authority for a transform at a time. Inactive entities are hidden without destroying their scene representation. Scripts access scene associations through safe game-level handles. Reuse Sulfur's generic animation and composition mechanisms rather than implementing equivalent format-specific or mounted-scene evaluation in Blue Lava.

### AD-13. Physics, Audio, Video and presentation

Physics, Audio and Video are independently selectable capabilities. Sulfur owns worlds, simulation primitives, audio rendering, codec execution and native resource management. Blue Lava owns their domain and entity associations, game configuration, persistence participation and lifecycle. Scene, Graphics, Audio and Video cooperate through their providers without requiring windowing or UI where not needed.

Video playback is independent of presentation and recording. Cutscene coordination is game-specific and uses existing runtime capabilities. The supported initial video combination is AV1 video and Opus audio in WebM, with automatic hardware acceleration when available and software fallback. Do not add VP8 or VP9 unless a supported format or real application requires them. Additional containers, such as MP4 with supported codecs, are preferable to gratuitous codec expansion. No new codec licensing obligations are accepted implicitly.

### AD-14. Shader definitions and programmable work

Shader definitions are structured Wardrobe records referencing program resources and parameters. Sulfur owns shader and pipeline creation, execution, synchronization and hardware selection. Blue Lava manages game-level definitions, trust, parameters and associations. Use the shared resource cache, not a separate shader caching architecture. Math is the primary API for numerical work; low-level programmable execution is optional, including in headless and server applications.

Runtime applications consume precompiled SPIR-V rather than embedding a shader compiler. Development tooling, Builder and Designer may compile and validate shaders using the selected Vulkan tooling. Keep toolchain dependencies out of production runtime builds.

### AD-15. Modular persistence and provider-owned durability

Core coordinates game-defined persistence scopes, policies, schema compatibility, restoration and migrations over library-neutral participants and storage providers. The Wardrobe integration is the default persistent implementation. Optional modules contribute their own state and reconstruct transient native resources rather than serializing raw handles. Use one authoritative type metadata model for persistence, scripting, replication and development tooling.

Storage providers own transactions, durability and checked close according to their capabilities and configured policies. Applications do not issue database flushes or checkpoints to compensate for provider behavior. Atomic checkpoints must remain atomic, and write and close errors must be reported. A game owns the version of its saved state and the ordered migrations between versions. Restoring migrates and validates a copy before it changes the running simulation, and never rewrites or overwrites a stored save that it cannot read. Persistence follows authority: a remote replica cannot write the authoritative simulation's save state.

### AD-16. Shared sessions and application coordination

Core supplies reusable session management across menu and gameplay domains, using its existing domain, prefab, persistence, resource and event infrastructure. Game manifests define startup and session behavior. Player owns presentation and development integration; Server owns deployment and process integration. Shared application initialization is reusable by both. Do not duplicate session, domain, persistence or startup systems in the executables.

Local play can run authoritative gameplay without a network or separate Server. Dedicated server and listen-server modes reuse the same authority and gameplay infrastructure when selected by the game. Application selection concerns local or remote authority and capabilities, not hardware.

### AD-17. Transport-neutral networking and shared protocol

Networking is optional and selected per game and deployment. Sulfur owns transport, TLS, buffering, readiness and native connection lifecycle. Blue Lava owns gameplay protocols, participants, authentication and authorization integration, authority, commands and replication. Networking providers expose library-neutral interfaces. Transport I/O must integrate with Sulfur's asynchronous readiness and runtime mechanisms without blocking simulation on network I/O.

The shared application protocol uses Sulfur's portable structured value encoding with Blue Lava's existing property value model. Maintain versioned framing, message schemas and compatibility rules above the codec. Do not create a competing Blue Lava serialization format merely to bypass a limit in Sulfur. The shared protocol and replication libraries remain independently linkable; no dependency on language runtimes is required. Sulfur owns serialization functionality and its resource limits.

The portable encoding's maximum node count, nesting depth and byte size are software safety budgets, not architectural wire limits. Sulfur should support caller-configurable bounded encoding and decoding budgets, including decoded allocation limits, with safe defaults and overflow-checked resource accounting. Trusted large messages may use larger limits; untrusted inputs must be constrained by the receiving application's policy. Blue Lava configures appropriate limits through Sulfur rather than embedding a fixed Sulfur implementation constant in its protocol. Retain message framing, transport size limits and message segmentation where necessary. The wire encoding remains compatible when only resource budgets change.

### AD-18. Participants, entity identity and authoritative commands

Core owns transport-independent participant identity, lifecycle, domain membership and game-level network entity identity. Transport sessions are opaque connections, not player identities. Local and remote participants use the same gameplay identity and command architecture. Persistent principal identity is distinct from session-local participant and network entity identifiers. Never send native handles on the wire.

Authoritative commands use the existing type metadata, are validated by the authority and applied in the simulation lifecycle. Presentation submits through the common command route, independent of whether authority is local or remote. Input actions and their gameplay bindings are game data. A remote replica uses the ordinary entity and component pools and lifecycle events rather than a duplicate replica model. Server-owned gameplay state is persisted by stable principal where appropriate, not by temporary connection or participant identifiers.

### AD-19. Replication delivery is fine-grained and game-configurable

Use shared replication infrastructure with initial snapshots and resynchronization when replica state cannot be trusted. Reuse the component and property metadata and ordinary entity lifecycle. Blue Lava owns replication policy; Sulfur owns delivery mechanisms and network transport.

Delivery semantics must be configurable at the appropriate granularity: message or command type, component or property, and persistence operation or game policy. A game may choose reliable ordered delivery, best-effort latest-state delivery without confirmation, or acknowledged state delivery when it needs confirmation. An acknowledged latest-state value can be superseded by a newer value when the policy allows; do not retransmit obsolete position or other high-frequency updates merely to guarantee that every intermediate state arrived. Confirmations and retries are used where the operation needs them, not indiscriminately. Preserve bounded queues and backpressure, and avoid a global requirement to acknowledge every unreliable update.

Distinguish transport delivery acknowledgements from application-level completion. For example, a character save that requires durable confirmation is confirmed only after the authoritative storage provider reports successful durable commit, not because a packet arrived. A movement update may simply be replaced by the next authoritative position. Games control the required behavior; no single delivery policy is imposed on all data.

### AD-20. Game-defined reconnection, duplicate login and departure policies

Games configure reconnection availability and grace periods, duplicate-login handling and entity ownership behavior when a participant leaves. Support the existing replace, reject and allow options for duplicate logins; support release, destruction or retention by principal for entity departure where appropriate. No one policy is an architectural mandate. Defaults are explicit, documented, overridable configuration rather than permanent restrictions.

Reconnection authenticates the principal before reclaiming prior state and restores membership and ownership according to the game policy. Replicas resynchronize with the authority. Session-local identifiers are never treated as persistent authentication credentials. Expiration must not depend on whether gameplay is paused.

### AD-21. Explicit network endpoint ownership and routing

A listening endpoint has one logical accept owner. The application or selected network provider coordinates acceptance and routes incoming connections to registered services. Authority protocol handling and game-defined networking may coexist, but must never race to accept the same connection.

Use transport-supported service routing where available, such as WebTransport request paths, and pass the accepted session exclusively to the selected handler. A service can have an independent endpoint when shared routing is unavailable or the deployment calls for isolation. Unregistered or ambiguous routes are refused. The authority service owns its protocol route, not every connection on the host; game-defined services can register other routes or endpoints through the existing network capability and authorization model. Authorized scripts may accept or use connections delegated to their own service, but cannot intercept authority traffic or claim a route already owned by another service. Connection and session lifecycle events are reported through Sulfur. Keep the routing mechanism transport-neutral at the public Blue Lava boundary, and request missing generic transport functionality from Sulfur rather than introducing another socket or transport stack.

### AD-22. Distribution licensing

Blue Lava's redistributable runtime and reusable libraries remain MIT-licensed; development tooling retains its designated license. Bundled artifacts must carry the applicable upstream and third-party license and attribution notices, including statically incorporated dependencies. Use the SDK publisher's artifact-level redistribution metadata when available. Games and custom executables may supply their own required notices. Do not bundle unrelated operating-system libraries or assume that a source-code license removes codec patent obligations.

## Pending architectural and policy decisions

The following are unresolved approval questions, not a list of all implemented features. Existing implementations may be provisional. Do not interpret these entries as approval of all their current defaults or restrictions.

### P-01. Default script API grants (former PD-1)

The current proposal disables all game-specific scripting surfaces by default and requires explicit game grants. Decide whether this is the general default. The accepted tiered execution trust and sandbox rules remain in force independently of this decision.

### P-02. Parallel scripting context lifetime (former PD-3)

The current implementation uses a separate Sulfur Embed context per parallel script system, or a separate worker when sandboxed. Parallel systems declare access to components and execute through the existing scheduling model. Decide whether one context per system is a lasting requirement or an implementation strategy that may be replaced by safe context reuse or pooling. Avoid making interpreter count an architectural constraint without a demonstrated need.

### P-03. Package and development/production architecture (former PD-4, PD-14)

The existing proposal uses a unified game, expansion and mod manifest; deterministic package layering; a shared cooking library; and separate development and production Player builds. Production consumes cooked content and excludes source-build tooling. Review this architecture, particularly package override and activation policies. Exact bundle markers, directory lookup, development switches and command-line syntax belong in implementation documentation, not here. The accepted Wardrobe content and trust boundaries remain binding.

### P-04. Authentication and live authorization (former PD-19)

The proposed participant authenticator abstraction establishes a stable principal and permission grants. The existing implementation checks permissions granted on authentication rather than offering a separate dynamic authorization policy interface. Decide whether the authority must also support game-defined permission changes and authorization decisions during an active session. Credential material stays outside distributed game content. The authority must validate each privileged operation regardless of transport.

### P-05. Entity ownership and control (former PD-22)

The proposed model distinguishes an entity's owner from its controller and allows authority-governed assignment, transfer and revocation, with persistence by principal. Review this distinction and its permitted transfer rules. The game-configurable departure and reconnection principle in AD-20 is accepted; the exact ownership permissions and transfer semantics are not thereby approved.

### P-06. Replication visibility metadata (former PD-25, PD-30)

The proposal makes replication opt-in using existing type and property metadata, with recipient visibility (everyone, owner, controller, initial-only) and game-defined interest policies. Review visibility defaults, mandatory interest inclusion of owned or controlled entities, and the interaction between replication and persistence metadata. Native module types should have equivalent metadata capabilities without creating a parallel model. Delivery configurability in AD-19 is accepted separately.

### P-07. Client prediction, interpolation and reconciliation (former PD-32)

The current proposal predicts submitted commands on the replica and rolls back only replicated properties of predicted target entities. Review the scope and enablement of prediction, interpolation and reconciliation. The authority remains authoritative. A game must be able to choose whether and what to predict; the current limited rollback must not become a mandatory contract that silently leaves unrelated local side effects incorrect. Exact sample counts, interpolation delays, clock estimators and hook priorities are implementation details.

## Historical consolidation and implementation follow-up

The previous document's AD and PD numbers are retained only in the pending references and historical boolean note above. The accepted principles replace their prior, often overlapping entries. Implementation details, specific API signatures, milestone scopes, benchmarks, temporary SDK acquisition notes and developer activity do not belong in this decision log. Their removal here does not authorize removing implementation or deleting useful technical documentation.

The endpoint-routing design in AD-21 establishes the intended architecture, not a claim that the current implementation already meets it. Update endpoint acceptance to comply with AD-21, including tests for authority and game-defined service coexistence. Apply the delivery-policy change in AD-19 to the existing replication implementation without duplicating it. Migrate boolean bindings opportunistically under AD-09.