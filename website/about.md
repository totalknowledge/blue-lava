# About and goals

Blue Lava gives games and interactive simulations a shared runtime. A game can use it to manage encounters and save progress. A scientific application can run several models in headless domains and visualize selected results. A desktop application can combine native UI with live simulation.

## Choose capabilities per application

Blue Lava applications declare the capabilities they need. The same gameplay code can run in the Player and in an embedded headless application. Separate domain clocks make it possible to run an authoritative simulation, a preview, or a manual test independently within one application.

## Keep the native foundations reusable

Blue Lava owns game-specific orchestration. Sulfur supplies rendering, scene evaluation, numerical operations, and runtime infrastructure. Wardrobe handles structured persistence and binary storage. Both are independent projects with their own APIs and applications.

## Long-term goals

- Make code-driven and visual authoring use the same component metadata, game content, and runtime.
- Support games spanning 2D through 3D, dedicated multiplayer servers, persistent worlds, and scientific or interactive desktop software.
- Keep offline games and headless simulations usable with their required capabilities alone.
- Give third-party providers, tools, and mods explicit interfaces and permissions.
- Let authored content and gameplay move between the editor, Player, and future Server.

See the [roadmap](roadmap.md) for the current state of those goals.
