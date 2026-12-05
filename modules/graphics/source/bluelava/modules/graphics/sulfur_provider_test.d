// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.graphics.sulfur_provider_test;

import bluelava.core.context;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.sulfur.native;

version (BlueLavaGraphicsWindowPanes)
{
    import bluelava.modules.window.api : WindowRequest;
    import bluelava.modules.window.sulfur_provider : sulfurWindowModuleDescriptor,
        sulfurWindowModuleIdentifier;
}

/// A headless context. With window panes compiled in, the Sulfur window module is registered too,
/// as in the windowed Player started with --headless; it cannot run there, so graphics runs
/// without it. The offscreen-only build has no window module, as in the headless Player.
private EngineContext headlessContext()
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    version (BlueLavaGraphicsWindowPanes)
        assert(context.modules().registerDescriptor(
            sulfurWindowModuleDescriptor(context, WindowRequest.init)) == ModuleRegistrationStatus.success);
    assert(context.modules().registerDescriptor(sulfurGraphicsModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    return context;
}

private GraphicsCapability activeGraphics(EngineContext context)
{
    assert(context.modules().activateCapabilities([graphicsCapability]) ==
        ModuleActivationStatus.success);
    GraphicsCapability graphics =
        cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
    assert(graphics !is null);
    return graphics;
}

private void clearTo(GraphicsFrame frame, float red, float green, float blue)
{
    SulfurGraphicsFrame sulfurFrame = cast(SulfurGraphicsFrame) frame;
    assert(sulfurFrame !is null && sulfurFrame.nativeTarget() !is null);
    assert(sulfur_graphics_clear(sulfurFrame.nativeTarget(),
        sulfur_graphics_color(red, green, blue, 1.0f)) == SULFUR_STATUS_SUCCESS);
}

private OffscreenTargetDescription offscreen(uint width, uint height, int priority)
{
    OffscreenTargetDescription description;
    description.extent = GraphicsExtent(width, height);
    description.renderPriority = priority;
    return description;
}

// Without a window, graphics owns a graphics context and offers offscreen targets but no panes.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    GraphicsCapability graphics = activeGraphics(context);

    assert(context.modules().activeModuleIdentifiers() == [sulfurGraphicsModuleIdentifier]);
    version (BlueLavaGraphicsWindowPanes)
        assert(!context.modules().moduleIsActive(sulfurWindowModuleIdentifier));
    assert(!graphics.windowed());
    assert((cast(SulfurGraphicsAccess) graphics).nativeGraphics() !is null);
    assert(!graphics.createPane(PaneDescription.init, (GraphicsFrame frame) {}).isValid());
    assert(context.modules().activateModule(sulfurGraphicsModuleIdentifier) ==
        ModuleActivationStatus.alreadyActive);
}

// Offscreen targets render from their own runtime render hooks, ordered by Sulfur hook priority,
// in their own target space, and their results can be read back or sampled through Sulfur.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    GraphicsCapability graphics = activeGraphics(context);
    SulfurGraphicsAccess access = cast(SulfurGraphicsAccess) graphics;
    string[] calls;

    GraphicsHandle consumer = graphics.createOffscreenTarget(offscreen(8, 4, 100),
        (GraphicsFrame frame) {
            calls ~= "consumer";
            assert(frame.extent() == GraphicsExtent(8, 4));
            assert(frame.scale() == 1.0);
            clearTo(frame, 0.0f, 1.0f, 0.0f);
        });
    GraphicsHandle producer = graphics.createOffscreenTarget(offscreen(4, 4, 200),
        (GraphicsFrame frame) {
            calls ~= "producer";
            clearTo(frame, 1.0f, 0.0f, 0.0f);
        });
    assert(consumer.isValid() && producer.isValid() && consumer != producer);
    assert(!graphics.createOffscreenTarget(offscreen(0, 4, 0), (GraphicsFrame frame) {}).isValid());
    assert(!graphics.createOffscreenTarget(offscreen(4, 4, 0), null).isValid());

    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(calls == ["producer", "consumer"]);

    ubyte[8 * 4 * 4] pixels;
    assert(sulfur_graphics_target_read_rgba8(access.nativeTarget(consumer), pixels.ptr,
        pixels.length) == SULFUR_STATUS_SUCCESS);
    assert(pixels[0 .. 4] == [0, 255, 0, 255]);
    sulfur_graphics_texture* texture;
    assert(sulfur_graphics_target_get_texture(access.nativeTarget(producer), &texture) ==
        SULFUR_STATUS_SUCCESS && texture !is null);
}

// By default a target renders on demand: once, then again only after invalidation or resizing.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    GraphicsCapability graphics = activeGraphics(context);
    ulong draws;
    OffscreenTargetDescription description = offscreen(4, 4, 100);
    assert(!description.redrawEveryFrame);
    GraphicsHandle target = graphics.createOffscreenTarget(description, (GraphicsFrame frame) {
        ++draws;
        clearTo(frame, 0.0f, 0.0f, 1.0f);
    });

    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == 1);
    assert(graphics.invalidate(target));
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == 2);
    assert(graphics.resizeOffscreenTarget(target, GraphicsExtent(6, 2)));
    assert(!graphics.resizeOffscreenTarget(target, GraphicsExtent(0, 2)));
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == 3);
    assert(!graphics.invalidate(GraphicsHandle(999)));
}

// A target that asks to redraw every frame renders in every frame.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    GraphicsCapability graphics = activeGraphics(context);
    ulong draws;
    OffscreenTargetDescription description = offscreen(4, 4, 100);
    description.redrawEveryFrame = true;
    graphics.createOffscreenTarget(description, (GraphicsFrame frame) {
        ++draws;
        clearTo(frame, 0.0f, 0.0f, 1.0f);
    });
    foreach (tick; 0 .. 3)
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == 3);
}

// A target cannot be destroyed from a renderer. Once destroyed, its hook is gone.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    GraphicsCapability graphics = activeGraphics(context);
    GraphicsHandle target;
    bool refused;
    ulong draws;
    target = graphics.createOffscreenTarget(offscreen(4, 4, 100), (GraphicsFrame frame) {
        ++draws;
        refused = !graphics.destroy(target);
        clearTo(frame, 0.0f, 0.0f, 0.0f);
    });

    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(refused && draws == 1);
    assert(graphics.destroy(target));
    assert(!graphics.destroy(target));
    assert((cast(SulfurGraphicsAccess) graphics).nativeTarget(target) is null);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == 1);
}

// Deactivation removes every hook and releases the targets and the owned context.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    GraphicsCapability graphics = activeGraphics(context);
    SulfurGraphicsAccess access = cast(SulfurGraphicsAccess) graphics;
    ulong draws;
    GraphicsHandle target = graphics.createOffscreenTarget(offscreen(4, 4, 100),
        (GraphicsFrame frame) { ++draws; clearTo(frame, 0.0f, 0.0f, 0.0f); });
    assert(context.tick() == SULFUR_STATUS_SUCCESS);

    assert(context.modules().deactivateModule(sulfurGraphicsModuleIdentifier) ==
        ModuleActivationStatus.success);
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == 1);
    assert(access.nativeGraphics() is null);
    assert(access.nativeTarget(target) is null);
    assert(!graphics.createOffscreenTarget(offscreen(4, 4, 100), (GraphicsFrame frame) {}).isValid());
}

private final class OtherGraphicsProvider : EngineModule
{
}

// Another active provider of the capability keeps the Sulfur provider from initializing, so a
// context never runs two graphics contexts.
unittest
{
    EngineContext context = headlessContext();
    scope (exit) context.destroy();
    ModuleDescriptor other;
    other.identifier = "test.graphics.other";
    other.displayName = "Other graphics";
    other.description = "Alternative graphics provider.";
    other.semanticVersion = ModuleVersion(1, 0, 0);
    other.providedCapabilities = [graphicsCapability];
    other.executionEnvironments = [ModuleExecutionEnvironment.headless];
    other.instanceFactory = () => cast(EngineModule) new OtherGraphicsProvider;
    assert(context.modules().registerDescriptor(other) == ModuleRegistrationStatus.success);

    assert(context.modules().activateModule("test.graphics.other") == ModuleActivationStatus.success);
    assert(context.modules().activateModule(sulfurGraphicsModuleIdentifier) ==
        ModuleActivationStatus.initializationFailed);
    assert(context.modules().selectCapabilityProvider(graphicsCapability, "test.graphics.other"));
    assert(context.modules().capabilityProvider(graphicsCapability) !is null);
}
