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

private struct PaneInputProbe
{
    bool pressed, focused, cancelled, locallyPositioned;
}

private extern(C) sulfur_status receivePaneInput(sulfur_pane* pane, const(sulfur_input_event)* event,
    sulfur_layout_rect viewport, sulfur_pane_input_result* result, void* user)
{
    auto probe = cast(PaneInputProbe*) user;
    switch (event.kind)
    {
        case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
            probe.pressed = true;
            probe.locallyPositioned = event.x == 10 && event.y == 10 && viewport.width == 120 && viewport.height == 80;
            result.consumed = result.capture = true;
            break;
        case sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED:
            probe.focused |= event.focused;
            probe.cancelled |= !event.focused;
            break;
        default:
            break;
    }
    return SULFUR_STATUS_SUCCESS;
}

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

    PaneInputProbe input;
    auto nativePane = (cast(SulfurGraphicsAccess) graphics).nativePane(pane);
    assert(sulfur_pane_set_input_handler(nativePane, &receivePaneInput, &input) == SULFUR_STATUS_SUCCESS);
    sulfur_window_information windowInfo;
    assert(sulfur_window_get_information(window.nativeWindow(), &windowInfo) == SULFUR_STATUS_SUCCESS);
    sulfur_input_event event;
    event.window_id = windowInfo.id;
    event.device_id = 1;
    event.x = 30;
    event.y = 20;
    event.kind = sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED;
    assert(sulfur_event_emit(context.eventContext(), &sulfur_input_event_type, &event) == SULFUR_STATUS_SUCCESS);
    event.kind = sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED;
    event.control_index = 1;
    assert(sulfur_event_emit(context.eventContext(), &sulfur_input_event_type, &event) == SULFUR_STATUS_SUCCESS);
    assert(input.pressed && input.focused && input.locallyPositioned);
    event.kind = sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED;
    event.focused = false;
    assert(sulfur_event_emit(context.eventContext(), &sulfur_input_event_type, &event) == SULFUR_STATUS_SUCCESS);
    assert(input.cancelled);

    assert(context.modules().deactivateModule(sulfurWindowModuleIdentifier) ==
        ModuleActivationStatus.dependentsActive);
    assert(context.modules().deactivateModule(sulfurGraphicsModuleIdentifier) ==
        ModuleActivationStatus.success);
    ulong drawsAtShutdown = draws;
    assert(context.tick() == SULFUR_STATUS_SUCCESS);
    assert(draws == drawsAtShutdown);
}
