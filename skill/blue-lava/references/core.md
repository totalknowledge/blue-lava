# Core

Core (`//core:bluelava_core`) is headless. It owns the engine context, module registry, domains, entities, components, systems, manifests, configuration, prefabs, and the resource-provider registry. It does not implement optional Sulfur integrations.

## Boundaries

- Player, Server, and Designer call Core. Core does not call them.
- A domain is an independent clock and state boundary. Do not assume one global simulation.
- Entity identity is independent of a scene node, a physics body, or a resource.
- Systems declare access and run in dependency order. Parallel execution is allowed only where those dependencies permit it.
- Application-defined components, systems, and prefabs enter through the established extension and content mechanisms. Do not special-case a game inside Core.

## Startup

The game manifest names required and optional capabilities, configuration, domains, and startup content. Required activation is atomic: a failure must not leave a partial required set. Configuration layers stay distinct: game content, official content, user preferences, and deployment. Installed content cannot grant itself user or operator authority.

Startup and restore must not duplicate authored content or store live native handles.

## Resources

Each `EngineContext` has one game resource cache over its provider registry, backed by Sulfur's cache. Release the cache before its providers. Wardrobe records, built-in content, and other providers are exposed to Sulfur through the generic asset provider interface. Sulfur selects format adapters. Blue Lava does not register format-specific loaders and does not keep a second CPU-versus-GPU cache.

Content package discovery shares one read-only provider while inspecting and verifying digests and signatures for a package, instead of reopening the database per resource.

## Ownership

Destroy in reverse dependency order: domain state, modules, cache, providers, runtime. Announce domain, entity, and resource changes through Sulfur lifecycle events while the native state still exists. Do not add a general-purpose Blue Lava event bus.

Module compatibility uses `BlueLavaEngineVersion`. A manifest minimum of `0.1.0` still accepts the current engine. A maximum excludes newer engines, so do not set a maximum below the engine you intend to run.

The component store and entity model expose revision counters so modules (such as Scene) can skip unchanged entities without rescanning every component every frame.

Public headers for native modules live at `include/bluelava/module.h`. The C ABI is versioned separately from the engine release. Discovery must not execute a module. Native modules must not expose D objects across the ABI.
