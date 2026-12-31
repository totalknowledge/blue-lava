// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.sulfur_window_test;

import bluelava.core.context;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.api;
import bluelava.modules.ui.sulfur_provider;
import bluelava.modules.window.api : WindowRequest;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleDescriptor,
    sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;

private enum uint quietTicks = 10;

private struct Fixture
{
    EngineContext context;
    UiCapability ui;
    sulfur_pane* pane;

    sulfur_pane_render_stats stats()
    {
        sulfur_pane_render_stats current;
        assert(sulfur_pane_get_render_stats(pane, &current) == SULFUR_STATUS_SUCCESS);
        return current;
    }

    /// Runs `ticks` frames and returns how many of them drew the interface again. Sulfur counts a reused
    /// frame as rendered too, unless the pane is kept in a texture.
    ulong drawnIn(uint ticks)
    {
        ulong drawn;
        foreach (_; 0 .. ticks)
        {
            immutable before = stats();
            assert(context.tick() == SULFUR_STATUS_SUCCESS);
            immutable after = stats();
            if (after.reuse_count == before.reuse_count && after.render_count != before.render_count)
                ++drawn;
        }
        return drawn;
    }

    void settle()
    {
        foreach (_; 0 .. 20)
            if (drawnIn(quietTicks) == 0)
                return;
        assert(false, "an unchanged interface keeps being drawn");
    }

    /// The change made just before this call draws the interface again, and then it is still.
    void expectRedraw(string change)
    {
        assert(drawnIn(3) != 0, change ~ " does not draw the interface again");
        settle();
    }

    UiControlHandle create(UiControlHandle parent, const UiControlDescription description)
    {
        UiControlHandle control;
        UiFailure failure;
        assert(ui.createControl(parent, description, control, failure) == UiStatus.success);
        return control;
    }
}

// An interface that does not change is drawn once and then reused, and each kind of change draws it again.
unittest
{
    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    EngineContext context = EngineContext.create(config);
    assert(context !is null);
    scope (exit) context.destroy();
    context.modules().setExecutionEnvironment(ModuleExecutionEnvironment.client);
    WindowRequest request;
    request.title = "Blue Lava interface test";
    foreach (descriptor; [sulfurWindowModuleDescriptor(context, request), sulfurInputModuleDescriptor(context),
        sulfurUiModuleDescriptor(context)])
        assert(context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    assert(context.modules().activateCapabilities([uiCapability]) == ModuleActivationStatus.success);

    Fixture fixture;
    fixture.context = context;
    fixture.ui = cast(UiCapability) context.modules().capabilityProvider(uiCapability);
    auto window = cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
    assert(sulfur_window_get_default_pane(window.nativeWindow(), &fixture.pane) == SULFUR_STATUS_SUCCESS);

    UiControlDescription column;
    column.kind = UiControlKind.column;
    UiControlHandle root = fixture.create(UiControlHandle.init, column);
    UiControlDescription label;
    label.kind = UiControlKind.label;
    label.text = "Before";
    UiControlHandle text = fixture.create(root, label);
    // Sulfur keeps no pane that drew nothing, so something always shows.
    label.placement.absolute = true;
    label.placement.y = 100;
    fixture.create(UiControlHandle.init, label);
    label.placement = UiPlacement.init;
    assert(fixture.drawnIn(3) != 0);
    fixture.settle();

    assert(fixture.ui.setText(text, "After") == UiStatus.success);
    fixture.expectRedraw("new text");
    assert(fixture.ui.setVisible(text, false) == UiStatus.success);
    fixture.expectRedraw("hiding a control");
    assert(fixture.ui.setVisible(text, true) == UiStatus.success);
    fixture.expectRedraw("showing a control");
    assert(fixture.ui.setVisible(root, false) == UiStatus.success);
    fixture.expectRedraw("hiding a container");
    assert(fixture.ui.setVisible(root, true) == UiStatus.success);
    fixture.expectRedraw("showing a container");
    UiControlHandle added = fixture.create(root, label);
    fixture.expectRedraw("a new control");
    assert(fixture.ui.destroyControl(added));
    fixture.expectRedraw("a removed control");
}
