# Foundations

## Sulfur

Sulfur is Blue Lava’s native application and computation foundation. It supplies the runtime, events, scheduling, coordinate mathematics, physics, Vulkan rendering, scene and asset handling, native windowing and input, audio, networking, and language embedding. Blue Lava uses those capabilities to implement gameplay-specific behavior.

Blue Lava acquires a packaged SDK and uses its public C headers through D ImportC. A provider links the Sulfur libraries it calls. Headless execution can leave Windowing and UI inactive.

[Sulfur website](https://totalknowledge.github.io/sulfur/) · [Repository](https://github.com/totalknowledge/sulfur) · [C API](https://totalknowledge.github.io/sulfur/api/)

## Wardrobe

Wardrobe is Blue Lava’s object and resource storage foundation. The Player opens an installed game read-only, reads its manifest and configuration, and exposes its assets to the engine. Wardrobe can store prefab definitions as structured BSON and asset bytes as native BSON binary. A separate user preferences database supplies authorized overrides.

Blue Lava owns the schema, game resource identity, and configuration policy. Wardrobe owns database operations and storage. Core consumes a database-independent resource provider, keeping Wardrobe optional for embedded applications.

[Wardrobe website](https://totalknowledge.github.io/wardrobe/) · [Repository](https://github.com/totalknowledge/wardrobe) · [Wardrobe API](https://github.com/totalknowledge/wardrobe/blob/master/API.md)
