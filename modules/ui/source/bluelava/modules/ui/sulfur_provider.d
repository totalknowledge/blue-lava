// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleIdentifier;
import bluelava.modules.ui.api;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;

enum sulfurUiModuleIdentifier = "bluelava.ui.sulfur";

interface SulfurUiAccess
{
    sulfur_ui_context* nativeUi();
}

final class SulfurUiModule : EngineModule, ModuleLifecycle, SulfurUiAccess
{
    private EngineContext context;
    private SulfurWindowAccess windowAccess;
    private sulfur_ui_context* ui;
    private ulong windowIdentifier;
    private double logicalWidth;
    private double logicalHeight;
    private size_t frameRendererHandle;
    private sulfur_pane* defaultPane;
    private sulfur_event_subscription windowSubscription;
    private bool windowSubscribed;

    this(EngineContext context)
    {
        this.context = context;
    }

    bool initializeModule()
    {
        if (context is null)
            return false;
        windowAccess = cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
        SulfurInputAccess inputAccess =
            cast(SulfurInputAccess) context.modules().activeModule(sulfurInputModuleIdentifier);
        if (windowAccess is null || inputAccess is null ||
            sulfur_window_get_default_pane(windowAccess.nativeWindow(), &defaultPane) !=
                SULFUR_STATUS_SUCCESS)
            return false;

        sulfur_window_info info;
        if (sulfur_window_get_info(windowAccess.nativeWindow(), &info) != SULFUR_STATUS_SUCCESS)
            return false;
        windowIdentifier = info.id;
        logicalWidth = info.logical_width;
        logicalHeight = info.logical_height;

        sulfur_ui_config config;
        config.events = context.eventContext();
        config.input = inputAccess.nativeInput();
        config.loop = context.eventLoop();
        config.graphics = windowAccess.nativeGraphics();
        config.context_id = 1;
        config.window_id = windowIdentifier;
        config.input_priority = 100;
        config.width = logicalWidth;
        config.height = logicalHeight;
        if (sulfur_ui_context_create(&config, &ui) != SULFUR_STATUS_SUCCESS)
            return false;
        cast(void) sulfur_ui_set_theme(ui, SULFUR_UI_THEME_DARK);

        if (context.registerEvent(&sulfur_window_event_type, 0, &receiveWindowEvent,
            cast(void*) this, &windowSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        windowSubscribed = true;
        frameRendererHandle = windowAccess.addFrameRenderer(&render);
        return frameRendererHandle != 0;
    }

    bool startModule()
    {
        return true;
    }

    bool executeModule(ulong deltaNanoseconds)
    {
        return true;
    }

    void shutdownModule()
    {
        if (frameRendererHandle != 0)
        {
            windowAccess.removeFrameRenderer(frameRendererHandle);
            frameRendererHandle = 0;
        }
        if (windowSubscribed)
        {
            cast(void) context.unregisterEvent(windowSubscription);
            windowSubscribed = false;
        }
        if (ui !is null)
        {
            sulfur_ui_context_destroy(ui);
            ui = null;
        }
        windowAccess = null;
        defaultPane = null;
    }

    void destroyModule()
    {
    }

    sulfur_ui_context* nativeUi()
    {
        return ui;
    }

    private void render(sulfur_graphics_target* windowTarget, double scale)
    {
        sulfur_graphics_target* target;
        if (ui is null || sulfur_pane_frame_begin(defaultPane, &target) != SULFUR_STATUS_SUCCESS)
            return;
        cast(void) sulfur_graphics_set_orthographic(target, 0.0f, cast(float) logicalWidth,
            0.0f, cast(float) logicalHeight);
        if (sulfur_ui_render(ui, target, scale) == SULFUR_STATUS_SUCCESS)
            sulfur_ui_clear_dirty(ui);
        cast(void) sulfur_pane_frame_end(defaultPane);
    }

    private static extern(C) sulfur_event_flow receiveWindowEvent(const(void)* payload, void* user)
    {
        try
        {
            SulfurUiModule self = cast(SulfurUiModule) user;
            const(sulfur_window_event)* event = cast(const(sulfur_window_event)*) payload;
            if (self.ui !is null && event.kind == SULFUR_WINDOW_CONFIGURED &&
                event.info.id == self.windowIdentifier)
            {
                self.logicalWidth = event.info.logical_width;
                self.logicalHeight = event.info.logical_height;
                cast(void) sulfur_ui_set_region(self.ui, self.windowIdentifier, 0.0, 0.0,
                    self.logicalWidth, self.logicalHeight);
            }
        }
        catch (Exception)
        {
        }
        return SULFUR_EVENT_CONTINUE;
    }
}

ModuleDescriptor sulfurUiModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurUiModuleIdentifier;
    descriptor.displayName = "Sulfur UI";
    descriptor.description = "User interface controls rendered into Sulfur window frames.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.requiredDependencies = [sulfurWindowModuleIdentifier, sulfurInputModuleIdentifier];
    descriptor.providedCapabilities = [uiCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurUiModule(context);
    return descriptor;
}
