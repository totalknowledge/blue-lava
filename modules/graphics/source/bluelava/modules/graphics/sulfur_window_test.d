// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.graphics.sulfur_window_test;

import bluelava.core.context;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider;
import bluelava.modules.window.api : WindowRequest;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleDescriptor,
    sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;

// With the window module, graphics borrows the window context's graphics context, renders its
// panes inside the window's frames in pane space, and keeps the window active until it shuts down.
unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    scope (exit) context.destroy();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
    WindowRequest request;
    request.title = "Blue Lava graphics test";
    request.width = 320;
    request.height = 200;
    assert(context.modules().registerDescriptor(sulfurGraphicsModuleDescriptor(context)) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().registerDescriptor(sulfurWindowModuleDescriptor(context, request)) ==
        ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);

    assert(context.modules().activateCapabilities([graphicsCapability]) ==
        ModuleActivationStatus.success);
    assert(context.modules().activeModuleIdentifiers() ==
        [sulfurWindowModuleIdentifier, sulfurGraphicsModuleIdentifier]);
    GraphicsCapability graphics =
        cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
    SulfurWindowAccess window =
        cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
    assert(graphics.windowed());
    sulfur_graphics_context* windowGraphics;
    assert(sulfur_window_context_get_graphics(window.nativeWindowContext(), &windowGraphics) ==
        SULFUR_STATUS_SUCCESS);
    assert((cast(SulfurGraphicsAccess) graphics).nativeGraphics() is windowGraphics);

    GraphicsExtent paneExtent;
    ulong draws;
    PaneDescription description;
    description.bounds = PaneBounds(20, 10, 120, 80);
    description.stackingOrder = -1;
    GraphicsHandle pane = graphics.createPane(description, (GraphicsFrame frame) {
        ++draws;
        paneExtent = frame.extent();
        assert(sulfur_graphics_fill_rect((cast(SulfurGraphicsFrame) frame).nativeTarget(), 0.0f, 0.0f,
            frame.extent().width, frame.extent().height,
            sulfur_graphics_color(0.2f, 0.6f, 0.3f, 1.0f)) == SULFUR_STATUS_SUCCESS);
    });
    assert(pane.isValid());
    assert((cast(SulfurGraphicsAccess) graphics).nativePane(pane) !is null);
    assert(graphics.setPaneStackingOrder(pane, -2));

    foreach (tick; 0 .. 120)
    {
        assert(context.tick() == SULFUR_STATUS_SUCCESS);
        if (draws >= 3)
            break;
    }
    assert(draws >= 3);
    assert(paneExtent == GraphicsExtent(120, 80));

    assert(context.modules().deactivateModule(sulfurWindowModuleIdentifier) ==
        ModuleActivationStatus.dependentsActive);
    assert(context.modules().deactivateModule(sulfurGraphicsModuleIdentifier) ==
        ModuleActivationStatus.success);
    ulong drawsAtShutdown = draws;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == drawsAtShutdown);
}
