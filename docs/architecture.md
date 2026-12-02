# Blue Lava Architecture

## Repository boundaries

Blue Lava is organized around reusable runtime components and development tooling. Runtime components must not depend on GPL development applications.

## Sulfur

Sulfur owns the native application runtime, event infrastructure, scheduling, graphics, mathematics, physics, scenes, windowing, input, UI, audio, networking and language embedding. Blue Lava must consume Sulfur public APIs and must not copy or modify Sulfur implementation.

## Wardrobe

Wardrobe owns structured database and resource storage behavior. Blue Lava will use it for project, distribution, configuration and persistent-state storage. Blue Lava must not introduce a competing database or archive format.

## Core

The core is a headless reusable library. It is independent of player executables, servers, designers, builders and development CLIs.

## Modularity

Capabilities must remain explicitly selectable. Multiple contexts, statically linked modules, dynamically loaded native modules and third-party modules must be possible without introducing mandatory global initialization.

A future native module ABI, when implemented, must use a versioned C-compatible interface and must not expose D implementation details unnecessarily.
