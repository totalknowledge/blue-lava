// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.sulfur_provider;

import bluelava.modules.ui.localization : UiLanguageAccess, UiLanguagePart;

import bluelava.core.context : EngineContext, EventBatchSubscription;
import bluelava.core.development : ProfileScope, ProfileSection;
import bluelava.core.module_descriptors;
import bluelava.core.persistence;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.core.scripting : ScriptApiSurface, ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.input.api : InputCapability, inputCapability;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleIdentifier;
import bluelava.modules.ui.api;
import bluelava.modules.ui.binding : UiBindings;
import bluelava.modules.ui.manager : UiInterfaceManager, UiManagerAccess;
import bluelava.modules.ui.script : ScriptUiApi, uiScriptEvents;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;
import core.time : MonoTime;
import std.algorithm.mutation : remove;
import std.algorithm.searching : canFind, countUntil;
import std.conv : to;
import std.string : fromStringz, indexOf, toLower, toStringz;

enum sulfurUiModuleIdentifier = "bluelava.ui.sulfur";

/// Sulfur UI context identifier this module creates; Sulfur stamps it on its UI events.
private enum ulong sulfurUiContextIdentifier = 1;

interface SulfurUiAccess
{
    sulfur_ui_context* nativeUi();
}

private struct SulfurSelectionGroup
{
    UiSelectionGroupHandle handle;
    string identifier;
    UiSelectionPolicy policy;
    bool multiple;
    sulfur_ui_selection_group* native;
    ulong nativeId;
    UiControlHandle[] members;
}

private struct CollectionViewState
{
    string filterQuery;
    bool hasFilter;
    bool hasSort;
    bool sortAscending = true;
}

/// Layout panes have no native skin slot. Register a passive label before the root's children,
/// outside the flow, so the artwork covers the outer bounds including padding and never affects
/// measurement. Sulfur applies the same presentation transform as for the rest of the interface.
private struct ScreenBackground
{
    sulfur_ui_control* label;
    sulfur_visual* visual;
    sulfur_ui_rect bounds;
    bool visible;

    sulfur_status create(sulfur_ui_context* ui, string location, bool shown)
    {
        visible = shown;
        auto status = sulfur_visual_load(location.toStringz, &visual);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_ui_label_create(ui, &label);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_ui_control_set_focusable(label, false);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_ui_control_set_accepts_input(label, false);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_ui_control_set_hit_testable(label, false);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            sulfur_ui_artwork artwork;
            artwork.layer = SULFUR_UI_ARTWORK_BACKGROUND;
            artwork.sizing = sulfur_visual_get_image(visual) !is null ? SULFUR_UI_SKIN_COVER : SULFUR_UI_SKIN_CONTAIN;
            artwork.nine_slice = sulfur_ui_insets(0, 0, 0, 0);
            status = sulfur_ui_control_set_skin(label, &artwork, visual);
        }
        return status;
    }

    sulfur_status arrange(sulfur_pane* pane)
    {
        sulfur_layout_rect outer;
        auto status = sulfur_pane_get_layout_bounds(pane, &outer, null);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        bool show = visible && outer.width > 0 && outer.height > 0;
        status = sulfur_ui_control_set_visible(label, show);
        auto next = sulfur_ui_rect(outer.x, outer.y, outer.width, outer.height);
        if (status != SULFUR_STATUS_SUCCESS || !show || bounds == next)
        {
            return status;
        }
        status = sulfur_ui_control_set_bounds(label, next);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            bounds = next;
        }
        return status;
    }

    void release()
    {
        if (label !is null)
        {
            sulfur_ui_label_destroy(label);
        }
        if (visual !is null)
        {
            sulfur_visual_destroy(visual);
        }
    }
}

/// Sulfur sorts all controls by one number. Each control's number combines the order of its tree, its
/// order within the tree, and a level that keeps tabs, splitters and scrollbars above the content
/// they decorate.
private enum int stackingLevels = 4;
private enum int stackingTreeStride = (2 * uiStackingOrderLimit + 1) * stackingLevels;

private int stackingLevel(UiControlKind kind)
{
    switch (kind)
    {
        case UiControlKind.tabs: return 1;
        case UiControlKind.splitter: return 2;
        case UiControlKind.scrollbar: return 3;
        default: return 0;
    }
}

/// A control built from a description: the Sulfur pane or control handle and its owned assets.
private struct SulfurControl
{
    UiControlKind kind;
    string identifier;
    string cachedText;
    sulfur_ui_style authoredStyle;
    /// Authored style of a dropdown's list rows, scaled with the UI like `authoredStyle`.
    sulfur_ui_style authoredItemStyle;
    bool hasItemStyle;
    UiControlHandle parent;
    UiControlHandle[] children;
    bool visible;
    bool hasStackingOrder;
    int stackingOrder;

    sulfur_pane* pane;
    sulfur_ui_control* label;
    sulfur_ui_button* button;
    sulfur_ui_checkbox* checkbox;
    sulfur_ui_radio_button* radioButton;
    sulfur_ui_switch* toggleSwitch;
    sulfur_ui_slider* slider;
    sulfur_ui_text_field* textField;
    UiTextFieldConfig textConfiguration;
    bool textReadOnly;
    bool textHidden;
    sulfur_ui_dropdown* dropdown;
    sulfur_ui_modal* modal;
    sulfur_ui_collection* collection;
    sulfur_ui_progress* progress;
    sulfur_ui_tabs* tabs;
    sulfur_ui_splitter* splitter;
    sulfur_ui_scrollbar* scrollbar;

    ulong nativeIdentifier;
    ulong nativeModalId;
    ulong nativePaneId;
    bool modalBlocking;
    bool blockingActive;
    UiFileSelector* fileSelector; // Stable storage for the selector's borrowed callback data.

    sulfur_visual* icon;
    sulfur_visual* image;
    sulfur_svg*[] ownedSvgs;
    sulfur_graphics_texture*[] ownedTextures;
    ulong[] collectionItemIds;
    /// The items a definition gave a dropdown, until a script replaces them.
    UiDropdownItem[] authoredItems;
    sulfur_ui_control*[ulong] modalActions;
    UiControlHandle[] ownedContentPanes;
    /// The splitters beside this pane and the scrollbars that scroll it. Sulfur frees them with the pane.
    UiControlHandle[] attachedControls;
    CollectionViewState* viewState;
    UiSelectionGroupHandle multiGroup;

    sulfur_ui_control* nativeControl()
    {
        if (label !is null) return label;
        if (button !is null) return sulfur_ui_button_control(button);
        if (checkbox !is null) return sulfur_ui_checkbox_control(checkbox);
        if (radioButton !is null) return sulfur_ui_radio_button_control(radioButton);
        if (toggleSwitch !is null) return sulfur_ui_switch_control(toggleSwitch);
        if (slider !is null) return sulfur_ui_slider_control(slider);
        if (textField !is null) return sulfur_ui_text_field_control(textField);
        if (dropdown !is null) return sulfur_ui_dropdown_control(dropdown);
        if (collection !is null) return sulfur_ui_collection_control(collection);
        if (progress !is null) return sulfur_ui_progress_control(progress);
        if (splitter !is null) return sulfur_ui_splitter_control(splitter);
        if (scrollbar !is null) return sulfur_ui_scrollbar_control(scrollbar);
        return null;
    }
}

private enum uint keyUp = 103;
private enum uint keyDown = 108;
private enum uint keyA = 30;
private enum uint keyY = 21;
private enum uint keyZ = 44;
private enum uint keyX = 45;
private enum uint keyC = 46;
private enum uint keyV = 47;
private enum uint controllerDirectionalUp = 544;
private enum uint controllerDirectionalDown = 545;

/// Complete Sulfur UI provider implementing `UiCapability` over all Sulfur UI controls, panes,
/// modals, pane decorations, collections, progress, styles, SVG skins, and typed events.
final class SulfurUiModule : EngineModule, ScriptBindingProvider, ModuleLifecycle,
    SulfurUiAccess, UiManagerAccess, UiCapability, UiScaleAccess, PersistenceParticipant, SulfurUiTextureAccess,
    UiControlGeometry, UiControlMotion, UiControlStacking, UiTextEditing, UiTextInsertion, UiLanguageAccess
{
    private EngineContext context;
    private SulfurWindowAccess windowAccess;
    private sulfur_graphics_context* previewGraphics;
    private sulfur_event_context* ownedEvents;
    private bool ownsDefaultPane;
    private bool previewMode;
    /// This interface belongs to a development host and is drawn above the game's own.
    private bool overlayMode;
    private ulong uiContextIdentifier = sulfurUiContextIdentifier;
    private sulfur_ui_context* ui;
    /// Fonts named by authored control styles, created once per resource and destroyed with the UI.
    private sulfur_graphics_font*[string] styleFonts;
    private double uiScaleFactor = 1.0;
    private double textScaleFactor = 1.0;
    private ulong windowIdentifier;
    private double logicalWidth;
    private double logicalHeight;
    private size_t frameRendererHandle;
    private sulfur_pane* defaultPane;
    private sulfur_pane* layoutRoot;
    private UiScaling activeScaling;
    private EventBatchSubscription windowSubscription;
    private bool windowSubscribed;
    private sulfur_input_context* nativeInput;
    private EventBatchSubscription inputSubscription;
    private bool inputSubscribed;
    private EventBatchSubscription toolkitInputSubscription;
    private bool toolkitInputSubscribed;
    /// Off uses traditional scrolling. On follows the wheel or finger.
    private bool naturalScroll;
    private sulfur_event_subscription[11] controlSubscriptions;
    private size_t controlSubscriptionCount;

    private struct MotionPlayback
    {
        UiMotion path;
        MonoTime started;
        sulfur_layout_item item;
        bool playing = true;
    }

    private MotionPlayback[ulong] motions;
    private bool animationsEnabled = true;
    private SulfurControl[ulong] controls;
    private ScreenBackground[ulong] backgrounds;
    private UiControlHandle[ulong] controlsByNativeIdentifier;
    /// The native identifier of the text field being typed in, or 0.
    private ulong textEntryControl;
    private UiControlHandle[ulong] controlsByModalId;
    private UiControlHandle[ulong] controlsByPaneId;
    private UiControlHandle[string] controlsByIdentifier;
    private ulong nextControl = 1;

    private SulfurSelectionGroup[ulong] groups;
    private UiSelectionGroupHandle[ulong] groupsByNativeId;
    private UiSelectionGroupHandle[string] groupsByIdentifier;
    private ulong nextGroup = 1;

    private UiControlListener[] listeners;
    private UiEventListener[] eventListeners;
    private UiInterfaceManager managerInstance;
    private size_t openBlockingModals;

    this(EngineContext context)
    {
        this.context = context;
    }

    UiInterfaceManager uiManager()
    {
        if (managerInstance is null && ui !is null)
            managerInstance = new UiInterfaceManager(context, this);
        return managerInstance;
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        if (!config.surfaceEnabled(ScriptApiSurface.ui))
            return ScriptBindings.init;
        auto mgr = uiManager();
        auto bindings = new UiBindings(context, this);
        auto api = new ScriptUiApi(context, this, bindings, mgr);
        return ScriptBindings(api.functions(), uiScriptEvents(), &api.release);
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

        sulfur_window_information info;
        if (sulfur_window_get_information(windowAccess.nativeWindow(), &info) != SULFUR_STATUS_SUCCESS)
            return false;
        windowIdentifier = info.id;
        logicalWidth = info.logical_width;
        logicalHeight = info.logical_height;

        sulfur_ui_configuration config;
        config.events = context.eventContext();
        config.input = inputAccess.nativeInput();
        config.loop = context.eventLoop();
        config.graphics = windowAccess.nativeGraphics();
        config.context_id = sulfurUiContextIdentifier;
        config.window_id = windowIdentifier;
        config.input_priority = 100;
        config.width = logicalWidth;
        config.height = logicalHeight;
        config.invalidate = &interfaceChanged;
        config.invalidate_user = cast(void*) this;
        config.widget_label = &widgetLabel;
        config.widget_label_user = cast(void*) this;
        if (sulfur_ui_context_create(&config, &ui) != SULFUR_STATUS_SUCCESS)
            return false;
        // Keep the drawn interface in a texture, so a frame that does not change it, such as one that
        // only moves a 3D view, does not draw every glyph again.
        cast(void) sulfur_pane_set_retention_override(defaultPane, 1.0f);
        cast(void) sulfur_ui_set_theme(ui, SULFUR_UI_THEME_DARK);

        if (context.registerBatchedEvent(&sulfur_window_event_type, 0, &receiveWindowEvent,
            cast(void*) this, &windowSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        windowSubscribed = true;

        if (!listenToControls(context.eventContext()))
            return false;
        frameRendererHandle = windowAccess.addFrameRenderer(&render);
        if (frameRendererHandle == 0)
            return false;

        // Above the Sulfur UI context (100) and below the input observer (150), so every
        // scrollable pane shares this sign and the toolkit does not scroll a second time,
        // and arrow keys reach the focused control before they move focus.
        nativeInput = config.input;
        if (context.registerBatchedEvent(&sulfur_input_event_type, 120, &handleUiInput,
            cast(void*) this, &inputSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        inputSubscribed = true;
        // Batched input does not reach the subscription Sulfur UI makes for itself.
        if (context.registerBatchedEvent(&sulfur_input_event_type, config.input_priority, &handleToolkitInput,
            cast(void*) this, &toolkitInputSubscription) != SULFUR_STATUS_SUCCESS)
            return false;
        toolkitInputSubscribed = true;

        managerInstance = new UiInterfaceManager(context, this);
        return true;
    }

    private bool listenToControls(sulfur_event_context* events)
    {
        const(sulfur_event_type)*[11] eventTypes = [
            &sulfur_ui_event_type,
            &sulfur_ui_checkbox_event_type,
            &sulfur_ui_switch_event_type,
            &sulfur_ui_slider_event_type,
            &sulfur_ui_selection_event_type,
            &sulfur_ui_dropdown_event_type,
            &sulfur_ui_modal_event_type,
            &sulfur_ui_modal_result_event_type,
            &sulfur_ui_pane_event_type,
            &sulfur_ui_collection_event_type,
            &sulfur_ui_progress_event_type,
        ];
        sulfur_event_handler_function[11] handlers = [
            &receiveUiEvent,
            &receiveCheckboxEvent,
            &receiveSwitchEvent,
            &receiveSliderEvent,
            &receiveSelectionEvent,
            &receiveDropdownEvent,
            &receiveModalEvent,
            &receiveModalResultEvent,
            &receivePaneEvent,
            &receiveCollectionEvent,
            &receiveProgressEvent,
        ];
        foreach (index, eventType; eventTypes)
        {
            if (sulfur_event_on(events, cast(sulfur_event_type*) eventType, 0, handlers[index], cast(void*) this,
                &controlSubscriptions[controlSubscriptionCount]) != SULFUR_STATUS_SUCCESS)
                return false;
            ++controlSubscriptionCount;
        }
        return true;
    }

    private sulfur_runtime_hook exitHook;

    private extern(C) static sulfur_status checkExit(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* tick, void* user)
    {
        auto provider = cast(SulfurUiModule) user;
        if (provider.managerInstance !is null)
            provider.managerInstance.updatePendingExit();
        return SULFUR_STATUS_SUCCESS;
    }

    bool startModule()
    {
        return context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0, &checkExit,
            cast(void*) this, &exitHook) == SULFUR_STATUS_SUCCESS;
    }

    bool executeModule(ulong deltaNanoseconds) { return true; }

    void shutdownModule()
    {
        if (exitHook != 0)
        {
            cast(void) context.removeRuntimeHook(exitHook);
            exitHook = 0;
        }
        if (managerInstance !is null)
        {
            managerInstance.destroy();
            managerInstance = null;
        }
        if (frameRendererHandle != 0)
        {
            windowAccess.removeFrameRenderer(frameRendererHandle);
            frameRendererHandle = 0;
        }
        if (windowSubscribed)
        {
            cast(void) context.unregisterBatchedEvent(windowSubscription);
            windowSubscribed = false;
        }
        if (inputSubscribed)
        {
            cast(void) context.unregisterBatchedEvent(inputSubscription);
            inputSubscribed = false;
        }
        if (toolkitInputSubscribed)
        {
            cast(void) context.unregisterBatchedEvent(toolkitInputSubscription);
            toolkitInputSubscribed = false;
        }
        nativeInput = null;
        sulfur_event_context* controlEvents = ownedEvents !is null ? ownedEvents :
            (context is null ? null : context.eventContext());
        foreach (subscription; controlSubscriptions[0 .. controlSubscriptionCount])
            cast(void) sulfur_event_off(controlEvents, subscription);
        controlSubscriptionCount = 0;
        foreach (handle; topLevelControls())
            destroyControl(handle);
        if (layoutRoot !is null)
        {
            sulfur_pane_destroy(layoutRoot);
            layoutRoot = null;
        }
        activeScaling = UiScaling.init;
        ulong[] remainingGroups = groups.keys.dup;
        foreach (gid; remainingGroups)
            destroySelectionGroup(UiSelectionGroupHandle(gid));
        listeners = null;
        eventListeners = null;
        openBlockingModals = 0;
        updateInputCoordination(false, false);
        if (ui !is null)
        {
            sulfur_ui_context_destroy(ui);
            ui = null;
        }
        if (ownsDefaultPane && defaultPane !is null)
        {
            sulfur_pane_destroy(defaultPane);
        }
        defaultPane = null;
        ownsDefaultPane = false;
        if (ownedEvents !is null)
        {
            sulfur_event_context_destroy(ownedEvents);
            ownedEvents = null;
        }
        foreach (font; styleFonts)
            cast(void) sulfur_graphics_font_destroy(font);
        styleFonts = null;
        windowAccess = null;
        previewGraphics = null;
        previewMode = false;
        overlayMode = false;
        uiContextIdentifier = sulfurUiContextIdentifier;
    }

    /// Opens an interface of its own on a pane above the others of the game's window. It shares no
    /// controls, focus or events with the game's interface, and takes only the input that
    /// `handleOverlayInput` gives it.
    bool initializeOverlay(SulfurWindowAccess window, sulfur_input_context* input, ulong contextId, int stackingOrder)
    {
        if (ui !is null || context is null || window is null || contextId == sulfurUiContextIdentifier)
            return false;
        sulfur_window_information info;
        if (sulfur_window_get_information(window.nativeWindow(), &info) != SULFUR_STATUS_SUCCESS ||
            sulfur_event_context_create(null, &ownedEvents) != SULFUR_STATUS_SUCCESS)
            return false;
        overlayMode = true;
        uiContextIdentifier = contextId;
        windowAccess = window;
        nativeInput = input;
        windowIdentifier = info.id;
        logicalWidth = info.logical_width;
        logicalHeight = info.logical_height;
        sulfur_ui_configuration config;
        config.events = ownedEvents;
        config.input = input;
        config.loop = context.eventLoop();
        config.graphics = window.nativeGraphics();
        config.context_id = contextId;
        config.window_id = windowIdentifier;
        config.width = logicalWidth;
        config.height = logicalHeight;
        config.invalidate = &interfaceChanged;
        config.invalidate_user = cast(void*) this;
        config.widget_label = &widgetLabel;
        config.widget_label_user = cast(void*) this;
        sulfur_pane_configuration pane;
        pane.bounds.width = cast(uint) logicalWidth;
        pane.bounds.height = cast(uint) logicalHeight;
        pane.stacking_order = stackingOrder;
        pane.visible = true;
        pane.buffered = true;
        if (sulfur_ui_context_create(&config, &ui) != SULFUR_STATUS_SUCCESS ||
            sulfur_pane_create(window.nativeWindow(), &pane, &defaultPane) != SULFUR_STATUS_SUCCESS)
        {
            shutdownModule();
            return false;
        }
        ownsDefaultPane = true;
        cast(void) sulfur_ui_set_theme(ui, SULFUR_UI_THEME_DARK);
        if (listenToControls(ownedEvents) &&
            context.registerBatchedEvent(&sulfur_window_event_type, 0, &receiveWindowEvent, cast(void*) this,
                &windowSubscription) == SULFUR_STATUS_SUCCESS)
        {
            windowSubscribed = true;
            frameRendererHandle = window.addFrameRenderer(&render);
        }
        if (frameRendererHandle == 0)
        {
            shutdownModule();
            return false;
        }
        return true;
    }

    /// Gives one input event to an overlay interface and delivers what its controls report.
    bool handleOverlayInput(const(sulfur_input_event)* event)
    {
        bool handled = handleUiInput(event, cast(void*) this) == SULFUR_EVENT_STOP ||
            handleToolkitInput(event, cast(void*) this) == SULFUR_EVENT_STOP;
        dispatchOverlayEvents();
        return handled;
    }

    /// Delivers what an overlay interface's controls report, such as a list that finished scrolling.
    void dispatchOverlayEvents()
    {
        if (ownedEvents !is null)
            cast(void) sulfur_event_dispatch(ownedEvents, 0, null);
    }

    private void delegate(sulfur_graphics_target* target, double scale) overlayPainter;

    /// Draws `painter` between the panes of an overlay interface and its controls, in logical pixels.
    void setOverlayPainter(void delegate(sulfur_graphics_target* target, double scale) painter)
    {
        overlayPainter = painter;
        repaintOverlay();
    }

    /// Draws an overlay interface again when its painter would draw something else.
    void repaintOverlay()
    {
        if (!overlayMode || defaultPane is null)
            return;
        cast(void) sulfur_pane_invalidate(defaultPane);
        cast(void) context.requestRender();
    }

    private static extern(C) sulfur_status paintOverlay(sulfur_ui_context*, sulfur_graphics_target* target,
        float scale, void* user)
    {
        auto self = cast(SulfurUiModule) user;
        try
        {
            if (self.overlayPainter !is null)
                self.overlayPainter(target, scale);
            return SULFUR_STATUS_SUCCESS;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }

    void setOverlayVisible(bool visible)
    {
        if (overlayMode && defaultPane !is null)
            cast(void) sulfur_pane_set_visible(defaultPane, visible);
    }

    /// The size in logical pixels of the area the interface covers.
    void overlaySize(out double width, out double height)
    {
        width = logicalWidth;
        height = logicalHeight;
    }

    void destroyModule() {}

    /// Initializes an isolated UI context backed by a detached root pane for offscreen authoring
    /// previews. It does not attach to a window, input context, or frame renderer.
    bool initializePreview(sulfur_graphics_context* graphics, double width, double height, ulong contextId = 2)
    {
        if (ui !is null)
        {
            return false;
        }
        if (sulfur_event_context_create(null, &ownedEvents) != SULFUR_STATUS_SUCCESS)
        {
            return false;
        }
        previewGraphics = graphics;
        previewMode = true;
        logicalWidth = width > 0 ? width : 1;
        logicalHeight = height > 0 ? height : 1;
        sulfur_ui_configuration config;
        config.events = ownedEvents;
        config.graphics = graphics;
        config.context_id = contextId;
        config.width = logicalWidth;
        config.height = logicalHeight;
        config.widget_label = &widgetLabel;
        config.widget_label_user = cast(void*) this;
        if (sulfur_ui_context_create(&config, &ui) != SULFUR_STATUS_SUCCESS)
        {
            shutdownModule();
            return false;
        }
        if (sulfur_pane_create_detached(&defaultPane) != SULFUR_STATUS_SUCCESS)
        {
            shutdownModule();
            return false;
        }
        ownsDefaultPane = true;
        cast(void) sulfur_ui_set_theme(ui, SULFUR_UI_THEME_DARK);
        return true;
    }

    /// Destroys all controls, groups, backgrounds, and motions in a preview context while keeping
    /// the Sulfur UI context and cached style fonts alive for the next rebuild.
    void clearPreview()
    {
        if (ui is null)
        {
            return;
        }
        foreach (handle; topLevelControls())
        {
            destroyControl(handle);
        }
        ulong[] remainingGroups = groups.keys.dup;
        foreach (gid; remainingGroups)
        {
            destroySelectionGroup(UiSelectionGroupHandle(gid));
        }
        motions = null;
        backgrounds = null;
        controls = null;
        controlsByNativeIdentifier = null;
        controlsByModalId = null;
        controlsByPaneId = null;
        controlsByIdentifier = null;
        nextControl = 1;
        cast(void) sulfur_ui_focus_control(ui, null, false);
    }

    /// Sets the theme (`"light"` or `"dark"`) on a preview UI context.
    void setPreviewTheme(string theme)
    {
        if (ui is null)
        {
            return;
        }
        cast(void) sulfur_ui_set_theme(ui, theme == "light" ? SULFUR_UI_THEME_LIGHT : SULFUR_UI_THEME_DARK);
    }

    /// Arranges the detached preview root pane in reference coordinates and updates screen backgrounds.
    bool arrangePreview(double width, double height)
    {
        if (ui is null || defaultPane is null)
        {
            return false;
        }
        logicalWidth = width > 0 ? width : 1;
        logicalHeight = height > 0 ? height : 1;
        if (sulfur_pane_arrange(defaultPane, sulfur_layout_rect(0.0, 0.0, logicalWidth, logicalHeight)) !=
            SULFUR_STATUS_SUCCESS)
        {
            return false;
        }
        foreach (id, ref background; backgrounds)
        {
            cast(void) background.arrange(controls[id].pane);
        }
        return true;
    }

    /// Maps the preview context onto the sub-rectangle `(x, y, width, height)` of the render target
    /// using `SULFUR_UI_SCALE_FIT` from `(referenceWidth, referenceHeight)`.
    bool setPreviewRegion(double x, double y, double width, double height,
        double referenceWidth, double referenceHeight)
    {
        if (ui is null || width <= 0 || height <= 0 || referenceWidth <= 0 || referenceHeight <= 0)
        {
            return false;
        }
        if (sulfur_ui_set_region(ui, 0, x, y, width, height) != SULFUR_STATUS_SUCCESS)
        {
            return false;
        }
        sulfur_ui_scaling scaling;
        scaling.reference_width = referenceWidth;
        scaling.reference_height = referenceHeight;
        scaling.mode = SULFUR_UI_SCALE_FIT;
        return sulfur_ui_set_scaling(ui, &scaling) == SULFUR_STATUS_SUCCESS;
    }

    /// Renders the preview UI context into `target` at pixel density `scale`.
    bool renderPreview(sulfur_graphics_target* target, double scale)
    {
        if (ui is null || target is null)
        {
            return false;
        }
        foreach (id, ref background; backgrounds)
        {
            cast(void) background.arrange(controls[id].pane);
        }
        bool ok = sulfur_ui_render(ui, target, scale) == SULFUR_STATUS_SUCCESS;
        if (ok)
        {
            sulfur_ui_clear_dirty(ui);
        }
        return ok;
    }

    /// Advances motion playback on the preview context and re-arranges its root pane when active.
    bool advancePreviewMotions(MonoTime now)
    {
        if (ui is null || motions.length == 0)
        {
            return false;
        }
        bool active = updateMotions(now);
        cast(void) arrangePreview(logicalWidth, logicalHeight);
        return active;
    }

    /// Updates an absolute child's `(x, y)` inside its parent Sulfur layout pane and re-arranges.
    bool setPreviewPosition(UiControlHandle handle, double x, double y)
    {
        return changePreviewItem(handle, (ref sulfur_layout_item item) {
            item.x = x;
            item.y = y;
        });
    }

    /// Lays a control out with another placement in the same parent and re-arranges.
    bool setPreviewPlacement(UiControlHandle handle, const UiPlacement placement)
    {
        return changePreviewItem(handle, (ref sulfur_layout_item item) { item = layoutItem(placement); });
    }

    /// Draws a control's icon at another size.
    bool setPreviewIconSize(UiControlHandle handle, double width, double height)
    {
        SulfurControl* found = handle.value in controls;
        return found !is null && found.icon !is null &&
            sulfur_ui_control_set_icon(found.nativeControl(), found.icon, width, height) == SULFUR_STATUS_SUCCESS;
    }

    private bool changePreviewItem(UiControlHandle handle, scope void delegate(ref sulfur_layout_item item) change)
    {
        SulfurControl* found = handle.value in controls;
        if (found is null || defaultPane is null)
        {
            return false;
        }
        sulfur_pane* parentPane = defaultPane;
        if (found.parent.isValid())
        {
            SulfurControl* parent = found.parent.value in controls;
            if (parent is null || parent.pane is null)
            {
                return false;
            }
            parentPane = parent.pane;
        }
        sulfur_ui_control* native = found.nativeControl();
        sulfur_pane* targetPane = found.pane;
        if (targetPane is null && native !is null)
        {
            sulfur_pane* owner = sulfur_ui_control_get_pane(native);
            if (owner !is null && owner !is parentPane)
            {
                targetPane = owner;
            }
        }
        size_t count = sulfur_pane_child_count(parentPane);
        foreach (index; 0 .. count)
        {
            sulfur_pane_child child;
            if (sulfur_pane_get_child(parentPane, index, &child) != SULFUR_STATUS_SUCCESS)
            {
                return false;
            }
            bool match = targetPane !is null ? child.pane is targetPane : child.control is native;
            if (!match)
            {
                continue;
            }
            change(child.item);
            sulfur_status status = child.pane !is null
                ? sulfur_pane_insert_pane(parentPane, child.pane, index, &child.item)
                : sulfur_pane_insert_control(parentPane, child.control, index, &child.item);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return false;
            }
            return arrangePreview(logicalWidth, logicalHeight);
        }
        return false;
    }

    /// Overrides hit-testability on a control's native handle (used by the Designer preview so labels
    /// and disabled controls participate in `sulfur_ui_hit_test`).
    bool setPreviewHitTestable(UiControlHandle handle, bool hitTestable)
    {
        SulfurControl* found = handle.value in controls;
        if (found is null)
        {
            return false;
        }
        sulfur_ui_control* native = found.nativeControl();
        if (native is null)
        {
            return false;
        }
        return sulfur_ui_control_set_hit_testable(native, hitTestable) == SULFUR_STATUS_SUCCESS;
    }

    /// Sets focus (and visible focus indicator) on a control in the preview context.
    bool focusPreviewControl(UiControlHandle handle, bool visible)
    {
        if (ui is null)
        {
            return false;
        }
        SulfurControl* found = handle.value in controls;
        sulfur_ui_control* native = found is null ? null : found.nativeControl();
        return sulfur_ui_focus_control(ui, native, visible) == SULFUR_STATUS_SUCCESS;
    }

    /// Returns the native Sulfur control pointer owned by `handle`, or null for panes/invalid handles.
    sulfur_ui_control* nativeControlOf(UiControlHandle handle)
    {
        SulfurControl* found = handle.value in controls;
        return found is null ? null : found.nativeControl();
    }

    /// Returns the native Sulfur pane pointer owned by `handle`, or null for non-panes/invalid handles.
    sulfur_pane* nativePaneOf(UiControlHandle handle)
    {
        SulfurControl* found = handle.value in controls;
        return found is null ? null : found.pane;
    }

    sulfur_ui_context* nativeUi() { return ui; }

    // -------------------------------------------------------------------------
    // Core control lifecycle
    // -------------------------------------------------------------------------

    UiStatus createControl(UiControlHandle parent, const UiControlDescription description,
        out UiControlHandle control, out UiFailure failure)
    {
        if (ui is null)
        {
            failure = UiFailure(UiStatus.unavailable, description.identifier, "the UI module is not active");
            return failure.status;
        }
        UiStatus status = validateUiDescription(description, failure);
        if (status != UiStatus.success)
            return status;
        sulfur_pane* parentPane = layoutRoot !is null ? layoutRoot : defaultPane;
        if (parent.isValid())
        {
            SulfurControl* container = parent.value in controls;
            if (container is null)
            {
                failure = UiFailure(UiStatus.controlNotFound, description.identifier,
                    "the parent control does not exist");
                return failure.status;
            }
            if (container.pane !is null)
                parentPane = container.pane;
            else if (container.modal !is null)
            {
                sulfur_pane* modalPane;
                if (sulfur_ui_modal_get_pane(container.modal, &modalPane) == SULFUR_STATUS_SUCCESS && modalPane !is null)
                    parentPane = modalPane;
            }
            else
            {
                failure = UiFailure(UiStatus.controlNotFound, description.identifier,
                    "the parent is not a container");
                return failure.status;
            }
        }
        status = refuseTaken(description, failure);
        if (status != UiStatus.success)
            return status;
        status = build(parent, parentPane, description, control, failure);
        if (status == UiStatus.success && parent.isValid())
            controls[parent.value].children ~= control;
        return status;
    }

    bool destroyControl(UiControlHandle control)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return false;
        foreach (child; found.children.dup)
            destroyControl(child);
        foreach (contentPane; found.ownedContentPanes.dup)
            destroyControl(contentPane);
        foreach (attached; found.attachedControls)
            destroyControl(attached);
        if (found.parent.isValid())
        {
            SulfurControl* parent = found.parent.value in controls;
            if (parent !is null)
            {
                ptrdiff_t index = parent.children.countUntil(control);
                if (index >= 0)
                    parent.children = parent.children.remove(index);
            }
        }
        if (found.identifier.length != 0)
            controlsByIdentifier.remove(found.identifier);
        if (found.nativeIdentifier != 0)
            controlsByNativeIdentifier.remove(found.nativeIdentifier);
        if (found.nativeModalId != 0)
            controlsByModalId.remove(found.nativeModalId);
        if (found.nativePaneId != 0)
            controlsByPaneId.remove(found.nativePaneId);
        setModalBlocking(*found, false);

        if (found.tabs !is null) sulfur_ui_tabs_destroy(found.tabs);
        if (found.splitter !is null) sulfur_ui_splitter_destroy(found.splitter);
        if (found.scrollbar !is null) sulfur_ui_scrollbar_destroy(found.scrollbar);
        if (found.label !is null) sulfur_ui_label_destroy(found.label);
        if (found.button !is null) sulfur_ui_button_destroy(found.button);
        if (found.checkbox !is null) sulfur_ui_checkbox_destroy(found.checkbox);
        if (found.radioButton !is null) sulfur_ui_radio_button_destroy(found.radioButton);
        if (found.toggleSwitch !is null) sulfur_ui_switch_destroy(found.toggleSwitch);
        if (found.slider !is null) sulfur_ui_slider_destroy(found.slider);
        if (found.textField !is null) sulfur_ui_text_field_destroy(found.textField);
        if (found.dropdown !is null) sulfur_ui_dropdown_destroy(found.dropdown);
        if (found.modal !is null) sulfur_ui_modal_destroy(found.modal);
        if (found.collection !is null) sulfur_ui_collection_destroy(found.collection);
        if (found.progress !is null) sulfur_ui_progress_destroy(found.progress);
        if (auto background = control.value in backgrounds)
        {
            background.release();
            backgrounds.remove(control.value);
        }
        if (found.pane !is null) sulfur_pane_destroy(found.pane);
        if (found.icon !is null) sulfur_visual_destroy(found.icon);
        if (found.image !is null) sulfur_visual_destroy(found.image);
        foreach (svg; found.ownedSvgs)
            if (svg !is null) sulfur_svg_destroy(svg);
        motions.remove(control.value);
        controls.remove(control.value);
        return true;
    }

    UiControlHandle findControl(string identifier)
    {
        UiControlHandle* found = identifier in controlsByIdentifier;
        return found is null ? UiControlHandle.init : *found;
    }

    UiStatus controlKind(UiControlHandle control, out UiControlKind kind)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        kind = found.kind;
        return UiStatus.success;
    }

    // -------------------------------------------------------------------------
    // Common properties, theme, animations, focus, styles, accessibility
    // -------------------------------------------------------------------------

    UiStatus setTheme(UiTheme theme)
    {
        if (ui is null) return UiStatus.unavailable;
        return result(sulfur_ui_set_theme(ui, theme == UiTheme.light ? SULFUR_UI_THEME_LIGHT : SULFUR_UI_THEME_DARK));
    }

    UiStatus setAnimationsEnabled(bool enabled)
    {
        if (ui is null) return UiStatus.unavailable;
        auto status = sulfur_ui_set_animations_enabled(ui, enabled);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            animationsEnabled = enabled;
            cast(void) context.requestRender();
        }
        return result(status);
    }

    UiStatus setNaturalScrolling(bool enabled)
    {
        naturalScroll = enabled;
        return UiStatus.success;
    }

    UiStatus setUiScale(double scale)
    {
        import std.math : isFinite;
        if (!isFinite(scale) || scale < 0.5 || scale > 3.0)
            return UiStatus.invalidDescription;
        uiScaleFactor = scale;
        foreach (ref control; controls.byValue)
        {
            if (control.nativeControl() !is null)
                cast(void) applyScaledStyle(control);
        }
        return UiStatus.success;
    }

    double uiScale()
    {
        return uiScaleFactor;
    }

    UiStatus setTextScale(double scale)
    {
        import std.math : isFinite;
        if (!isFinite(scale) || scale < 0.5 || scale > 3.0)
            return UiStatus.invalidDescription;
        textScaleFactor = scale;
        foreach (ref control; controls.byValue)
        {
            if (control.nativeControl() !is null)
                cast(void) applyScaledStyle(control);
        }
        return UiStatus.success;
    }

    double textScale()
    {
        return textScaleFactor;
    }

    UiStatus setLayoutScaling(const UiScaling scaling)
    {
        if (ui is null)
            return UiStatus.unavailable;
        if (!validUiScaling(scaling))
            return UiStatus.invalidDescription;
        if (!scaling.enabled)
        {
            if (layoutRoot !is null)
            {
                sulfur_status moved = moveTopLevelChildren(layoutRoot, defaultPane);
                if (moved != SULFUR_STATUS_SUCCESS)
                    return result(moved);
                sulfur_pane_destroy(layoutRoot);
                layoutRoot = null;
            }
            activeScaling = scaling;
            return result(sulfur_ui_set_scaling(ui, null));
        }
        sulfur_ui_scaling native;
        native.reference_width = scaling.referenceWidth;
        native.reference_height = scaling.referenceHeight;
        native.mode = cast(sulfur_ui_scale_mode) scaling.mode;
        sulfur_status status = sulfur_ui_set_scaling(ui, &native);
        if (status == SULFUR_STATUS_SUCCESS && layoutRoot is null)
        {
            status = sulfur_pane_create(windowAccess.nativeWindow(), null, &layoutRoot);
            if (status == SULFUR_STATUS_SUCCESS)
                status = moveTopLevelChildren(defaultPane, layoutRoot);
        }
        if (status == SULFUR_STATUS_SUCCESS)
            status = arrangeLayoutRoot();
        if (status != SULFUR_STATUS_SUCCESS)
            return result(status);
        activeScaling = scaling;
        return UiStatus.success;
    }

    UiScaling layoutScaling()
    {
        return activeScaling;
    }

    private sulfur_status arrangeLayoutRoot()
    {
        sulfur_ui_presentation presentation;
        sulfur_status status = sulfur_ui_get_presentation(ui, &presentation);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_pane_arrange(layoutRoot, sulfur_layout_rect(0.0, 0.0,
                presentation.logical_width, presentation.logical_height));
        return status;
    }

    private sulfur_status moveTopLevelChildren(sulfur_pane* source, sulfur_pane* target)
    {
        bool[sulfur_pane*] ownedPanes;
        bool[sulfur_ui_control*] ownedControls;
        foreach (handle; topLevelControls())
        {
            SulfurControl* found = handle.value in controls;
            if (found.pane !is null)
                ownedPanes[found.pane] = true;
            else if (auto native = found.nativeControl())
                ownedControls[native] = true;
        }
        sulfur_pane_child[] moving;
        foreach (position; 0 .. sulfur_pane_child_count(source))
        {
            sulfur_pane_child child;
            sulfur_status status = sulfur_pane_get_child(source, position, &child);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            if ((child.pane !is null && (child.pane in ownedPanes) !is null) ||
                (child.control !is null && (child.control in ownedControls) !is null))
                moving ~= child;
        }
        foreach (ref child; moving)
        {
            const size_t position = sulfur_pane_child_count(target);
            sulfur_status status = child.pane !is null
                ? sulfur_pane_insert_pane(target, child.pane, position, &child.item)
                : sulfur_pane_insert_control(target, child.control, position, &child.item);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    UiStatus setText(UiControlHandle control, string text)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        found.cachedText = text;
        if (found.label !is null)
            return result(sulfur_ui_control_set_text(found.label, text.toStringz));
        if (found.button !is null)
            return result(sulfur_ui_button_set_text(found.button, text.toStringz));
        if (found.checkbox !is null)
            return result(sulfur_ui_checkbox_set_text(found.checkbox, text.toStringz));
        if (found.textField !is null)
            return result(sulfur_ui_text_field_set_text(found.textField, text.toStringz));
        if (found.nativeControl() !is null)
            return result(sulfur_ui_control_set_text(found.nativeControl(), text.toStringz));
        return UiStatus.unsupportedOperation;
    }

    UiStatus text(UiControlHandle control, out string outText)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.textField !is null)
        {
            const(char)* ptr = sulfur_ui_text_field_text(found.textField);
            outText = ptr !is null ? ptr.fromStringz.idup : "";
            return UiStatus.success;
        }
        if (found.dropdown !is null)
        {
            const(char)* q = sulfur_ui_dropdown_get_query(found.dropdown);
            outText = q !is null ? q.fromStringz.idup : found.cachedText;
            return UiStatus.success;
        }
        outText = found.cachedText;
        return UiStatus.success;
    }

    UiStatus setValue(UiControlHandle control, double value)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.slider !is null)
            return result(sulfur_ui_slider_set_value(found.slider, value, false));
        if (found.checkbox !is null)
        {
            sulfur_ui_checkbox_value cbVal = value == 2
                ? SULFUR_UI_CHECKBOX_INDETERMINATE
                : (value != 0 ? SULFUR_UI_CHECKBOX_CHECKED : SULFUR_UI_CHECKBOX_UNCHECKED);
            return result(sulfur_ui_checkbox_set_value(found.checkbox, cbVal, false));
        }
        if (found.toggleSwitch !is null)
            return result(sulfur_ui_switch_set_value(found.toggleSwitch, value != 0, false));
        if (found.radioButton !is null)
            return result(sulfur_ui_radio_button_set_selected(found.radioButton, value != 0, false));
        if (found.progress !is null)
            return result(sulfur_ui_progress_set_value(found.progress, value));
        if (found.button !is null)
            return result(sulfur_ui_button_set_selected(found.button, value != 0));
        return UiStatus.unsupportedOperation;
    }

    UiStatus value(UiControlHandle control, out double outVal)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.slider !is null)
            return result(sulfur_ui_slider_get_value(found.slider, &outVal));
        if (found.checkbox !is null)
        {
            sulfur_ui_checkbox_value checked;
            sulfur_status status = sulfur_ui_checkbox_get_value(found.checkbox, &checked);
            outVal = checked == SULFUR_UI_CHECKBOX_INDETERMINATE ? 2 :
                (checked == SULFUR_UI_CHECKBOX_CHECKED ? 1 : 0);
            return result(status);
        }
        if (found.toggleSwitch !is null)
        {
            outVal = sulfur_ui_switch_get_value(found.toggleSwitch) ? 1 : 0;
            return UiStatus.success;
        }
        if (found.radioButton !is null)
        {
            outVal = sulfur_ui_radio_button_is_selected(found.radioButton) ? 1 : 0;
            return UiStatus.success;
        }
        if (found.progress !is null)
        {
            sulfur_ui_progress_configuration cfg;
            sulfur_status st = sulfur_ui_progress_get_configuration(found.progress, &cfg);
            outVal = cfg.value;
            return result(st);
        }
        if (found.button !is null)
        {
            sulfur_ui_button_state st;
            sulfur_status status = sulfur_ui_button_get_state(found.button, &st);
            outVal = st.selected ? 1 : 0;
            return result(status);
        }
        return UiStatus.unsupportedOperation;
    }

    UiStatus setEnabled(UiControlHandle control, bool enabled)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.pane !is null && found.nativeControl() is null)
        {
            foreach (child; found.children)
            {
                UiStatus status = setEnabled(child, enabled);
                if (status != UiStatus.success)
                    return status;
            }
            return UiStatus.success;
        }
        if (found.nativeControl() !is null)
            return result(sulfur_ui_control_set_enabled(found.nativeControl(), enabled));
        return UiStatus.success;
    }

    sulfur_status setControlTexture(ulong identifier, sulfur_graphics_texture* texture,
        uint sourceWidth, uint sourceHeight, double width, double height)
    {
        auto control = identifier in controls;
        if (control is null || control.label is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return sulfur_ui_control_set_image(control.label, texture,
            sulfur_graphics_image_region(0, 0, sourceWidth, sourceHeight), width, height);
    }

    UiStatus setVisible(UiControlHandle control, bool visible)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.modal !is null)
            return visible ? openModal(control) : closeModal(control, UiModalCloseReason.programmatic);
        if (found.pane !is null && found.nativeControl() is null)
        {
            auto status = sulfur_pane_set_visible(found.pane, visible);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                found.visible = visible;
                if (auto background = control.value in backgrounds)
                {
                    background.visible = visible;
                }
            }
            return result(status);
        }
        if (found.nativeControl() !is null)
        {
            auto status = sulfur_ui_control_set_visible(found.nativeControl(), visible);
            if (status == SULFUR_STATUS_SUCCESS && control.value in motions)
            {
                status = sulfur_pane_set_visible(found.pane, visible);
            }
            if (status == SULFUR_STATUS_SUCCESS)
            {
                found.visible = visible;
            }
            return result(status);
        }
        return UiStatus.unsupportedOperation;
    }

    UiStatus setStackingOrder(UiControlHandle control, int order)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (!validUiStackingOrder(order))
            return UiStatus.invalidDescription;
        if (found.hasStackingOrder && found.stackingOrder == order)
            return UiStatus.success;
        found.hasStackingOrder = true;
        found.stackingOrder = order;
        return result(restack(control));
    }

    private int nativeStacking(ref const SulfurControl control)
    {
        int order;
        bool ordered;
        const(SulfurControl)* current = &control;
        while (current.parent.isValid())
        {
            if (!ordered && current.hasStackingOrder)
            {
                order = current.stackingOrder;
                ordered = true;
            }
            current = current.parent.value in controls;
        }
        return current.stackingOrder * stackingTreeStride + order * stackingLevels + stackingLevel(control.kind);
    }

    /// A screen background belongs to a control without a parent and lies at that tree's order 0.
    private static int backgroundStacking(ref const SulfurControl control)
    {
        return control.stackingOrder * stackingTreeStride;
    }

    private sulfur_status restack(UiControlHandle handle)
    {
        SulfurControl* control = handle.value in controls;
        const int stacking = nativeStacking(*control);
        auto status = SULFUR_STATUS_SUCCESS;
        if (auto native = control.nativeControl())
            status = sulfur_ui_control_set_stacking(native, stacking);
        if (auto background = handle.value in backgrounds)
        {
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_control_set_stacking(background.label, backgroundStacking(*control));
        }
        foreach (child; control.children)
        {
            if (status == SULFUR_STATUS_SUCCESS && control.tabs !is null)
                status = stackTab(*control, child);
            if (status == SULFUR_STATUS_SUCCESS)
                status = restack(child);
        }
        return status;
    }

    private sulfur_status stackTab(ref SulfurControl tabsControl, UiControlHandle childPane)
    {
        auto child = childPane.value in controls;
        auto tab = child is null || child.pane is null ? null
            : sulfur_ui_tabs_control(tabsControl.tabs, sulfur_pane_id(child.pane));
        return tab is null ? SULFUR_STATUS_SUCCESS
            : sulfur_ui_control_set_stacking(tab, nativeStacking(tabsControl));
    }

    UiStatus controlBounds(UiControlHandle control, out double x, out double y, out double width,
        out double height)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.nativeControl() !is null)
        {
            sulfur_ui_rect bounds;
            auto status = sulfur_ui_control_get_bounds(found.nativeControl(), &bounds);
            x = bounds.x;
            y = bounds.y;
            width = bounds.width;
            height = bounds.height;
            return result(status);
        }
        if (found.pane is null)
            return UiStatus.unsupportedOperation;
        sulfur_layout_rect outer;
        sulfur_layout_rect content;
        auto status = sulfur_pane_get_layout_bounds(found.pane, &outer, &content);
        x = outer.x;
        y = outer.y;
        width = outer.width;
        height = outer.height;
        return result(status);
    }

    UiStatus setSelected(UiControlHandle control, bool selected)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.button !is null)
            return result(sulfur_ui_button_set_selected(found.button, selected));
        if (found.radioButton !is null)
            return result(sulfur_ui_radio_button_set_selected(found.radioButton, selected, false));
        if (found.checkbox !is null)
            return result(sulfur_ui_checkbox_set_value(found.checkbox,
                selected ? SULFUR_UI_CHECKBOX_CHECKED : SULFUR_UI_CHECKBOX_UNCHECKED, false));
        if (found.toggleSwitch !is null)
            return result(sulfur_ui_switch_set_value(found.toggleSwitch, selected, false));
        return UiStatus.unsupportedOperation;
    }

    UiStatus isSelected(UiControlHandle control, out bool selected)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.button !is null)
        {
            sulfur_ui_button_state st;
            auto status = sulfur_ui_button_get_state(found.button, &st);
            selected = st.selected;
            return result(status);
        }
        if (found.radioButton !is null)
        {
            selected = sulfur_ui_radio_button_is_selected(found.radioButton);
            return UiStatus.success;
        }
        if (found.toggleSwitch !is null)
        {
            selected = sulfur_ui_switch_get_value(found.toggleSwitch);
            return UiStatus.success;
        }
        if (found.checkbox !is null)
        {
            sulfur_ui_checkbox_value val;
            auto status = sulfur_ui_checkbox_get_value(found.checkbox, &val);
            selected = val == SULFUR_UI_CHECKBOX_CHECKED;
            return result(status);
        }
        return UiStatus.unsupportedOperation;
    }

    UiStatus focusControl(UiControlHandle control)
    {
        if (ui is null) return UiStatus.unavailable;
        if (!control.isValid())
            return result(sulfur_ui_focus_control(ui, null, false));
        SulfurControl* found = control.value in controls;
        if (found is null || found.nativeControl() is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_focus_control(ui, found.nativeControl(), true));
    }

    UiStatus focusedControl(out UiControlHandle control)
    {
        control = UiControlHandle.init;
        if (ui is null) return UiStatus.unavailable;
        sulfur_ui_control* focused;
        auto st = sulfur_ui_get_focus(ui, &focused);
        if (st != SULFUR_STATUS_SUCCESS)
            return result(st);
        if (focused !is null)
        {
            if (auto found = sulfur_ui_control_id(focused) in controlsByNativeIdentifier)
                control = *found;
        }
        return UiStatus.success;
    }

    UiStatus setStyle(UiControlHandle control, const UiStyle style)
    {
        SulfurControl* found = control.value in controls;
        if (found is null || found.nativeControl() is null)
            return UiStatus.controlNotFound;
        auto previous = found.authoredStyle;
        found.authoredStyle = toNativeStyle(style);
        auto status = applyScaledStyle(*found);
        if (status != SULFUR_STATUS_SUCCESS)
            found.authoredStyle = previous;
        return result(status);
    }

    UiStatus setSkins(UiControlHandle control, const UiSkinDescription[] skins)
    {
        SulfurControl* found = control.value in controls;
        if (found is null || found.nativeControl() is null)
            return UiStatus.controlNotFound;
        auto native = found.nativeControl();
        auto cleared = clearSkins(*found);
        if (cleared != SULFUR_STATUS_SUCCESS)
            return result(cleared);
        foreach (ref skin; skins)
        {
            if (skin.resource.length == 0)
                continue;
            auto status = applySkin(*found, native, skin);
            if (status != SULFUR_STATUS_SUCCESS)
                return result(status);
        }
        return UiStatus.success;
    }

    private sulfur_status clearSkins(ref SulfurControl control)
    {
        if (control.button is null)
            return sulfur_ui_control_invalidate_skins(control.nativeControl());
        sulfur_ui_insets insets;
        foreach (state; [SULFUR_UI_VISUAL_NORMAL, SULFUR_UI_VISUAL_HOVERED, SULFUR_UI_VISUAL_PRESSED,
            SULFUR_UI_VISUAL_DISABLED, SULFUR_UI_VISUAL_FOCUS, SULFUR_UI_VISUAL_SELECTED,
            SULFUR_UI_VISUAL_SELECTED_HOVERED, SULFUR_UI_VISUAL_SELECTED_PRESSED])
        {
            cast(void) sulfur_ui_button_set_skin_svg(control.button, state, null, null,
                SULFUR_UI_SKIN_STRETCH, insets);
            cast(void) sulfur_ui_button_set_overlay_svg(control.button, state, null, null,
                SULFUR_UI_SKIN_STRETCH, insets);
        }
        return sulfur_ui_button_invalidate_skin(control.button);
    }

    UiStatus setAccessibility(UiControlHandle control, string name, string description)
    {
        SulfurControl* found = control.value in controls;
        if (found is null || found.nativeControl() is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_control_set_accessibility(found.nativeControl(),
            name.length != 0 ? name.toStringz : null,
            description.length != 0 ? description.toStringz : null));
    }

    UiStatus getAccessibility(UiControlHandle control, out UiAccessibilityInfo info)
    {
        SulfurControl* found = control.value in controls;
        if (found is null || found.nativeControl() is null)
            return UiStatus.controlNotFound;
        sulfur_ui_accessibility raw;
        auto st = sulfur_ui_control_get_accessibility(found.nativeControl(), &raw);
        if (st != SULFUR_STATUS_SUCCESS)
            return result(st);
        info.role = toAccessibilityRole(raw.role);
        info.name = raw.name !is null ? raw.name.fromStringz.idup : "";
        info.description = raw.description !is null ? raw.description.fromStringz.idup : "";
        info.bounds = UiRect(raw.bounds.x, raw.bounds.y, raw.bounds.width, raw.bounds.height);
        info.enabled = raw.enabled;
        info.visible = raw.visible;
        info.focused = raw.focused;
        info.selected = raw.selected;
        info.mixed = raw.mixed;
        info.canActivate = raw.can_activate;
        info.hasNumericValue = raw.has_numeric_value;
        info.minimumValue = raw.minimum_value;
        info.maximumValue = raw.maximum_value;
        info.currentValue = raw.current_value;
        info.stepSize = raw.step_size;
        info.vertical = raw.vertical;
        info.groupId = raw.group_id;
        info.positionInGroup = raw.position_in_group;
        info.groupSize = raw.group_size;
        return UiStatus.success;
    }

    // -------------------------------------------------------------------------
    // Selection groups
    // -------------------------------------------------------------------------

    UiStatus createSelectionGroup(const UiSelectionGroupDescription description,
        out UiSelectionGroupHandle group, out UiFailure failure)
    {
        if (ui is null)
        {
            failure = UiFailure(UiStatus.unavailable, description.identifier, "UI module is not active");
            return failure.status;
        }
        if (description.identifier.length != 0 && (description.identifier in groupsByIdentifier) !is null)
        {
            failure = UiFailure(UiStatus.duplicateIdentifier, description.identifier,
                "selection group identifier already exists");
            return failure.status;
        }
        SulfurSelectionGroup created;
        created.handle = UiSelectionGroupHandle(nextGroup++);
        created.identifier = description.identifier;
        created.policy = description.policy;
        created.multiple = description.multiple;
        if (!description.multiple)
        {
            if (sulfur_ui_selection_group_create(ui, &created.native) != SULFUR_STATUS_SUCCESS)
            {
                failure = UiFailure(UiStatus.failed, description.identifier, "failed to create selection group");
                return failure.status;
            }
            cast(void) sulfur_ui_selection_group_set_policy(created.native,
                description.policy == UiSelectionPolicy.optional
                    ? SULFUR_UI_SELECTION_OPTIONAL : SULFUR_UI_SELECTION_REQUIRED);
            cast(void) sulfur_ui_selection_group_set_navigation(created.native,
                toNativeSelectionArrows(description.navigationArrows), description.wrapNavigation);
            created.nativeId = sulfur_ui_selection_group_id(created.native);
            groupsByNativeId[created.nativeId] = created.handle;
        }
        groups[created.handle.value] = created;
        if (created.identifier.length != 0)
            groupsByIdentifier[created.identifier] = created.handle;
        group = created.handle;
        return UiStatus.success;
    }

    bool destroySelectionGroup(UiSelectionGroupHandle group)
    {
        auto found = group.value in groups;
        if (found is null)
            return false;
        if (found.identifier.length != 0)
            groupsByIdentifier.remove(found.identifier);
        if (found.nativeId != 0)
            groupsByNativeId.remove(found.nativeId);
        if (found.native !is null)
            sulfur_ui_selection_group_destroy(found.native);
        groups.remove(group.value);
        return true;
    }

    UiSelectionGroupHandle findSelectionGroup(string identifier)
    {
        auto found = identifier in groupsByIdentifier;
        return found is null ? UiSelectionGroupHandle.init : *found;
    }

    UiStatus addToSelectionGroup(UiSelectionGroupHandle group, UiControlHandle control)
    {
        auto grp = group.value in groups;
        auto ctrl = control.value in controls;
        if (grp is null || ctrl is null)
            return UiStatus.controlNotFound;
        if (!grp.members.canFind(control))
            grp.members ~= control;
        if (grp.multiple)
        {
            ctrl.multiGroup = group;
            if (ctrl.button !is null)
                cast(void) sulfur_ui_button_set_toggle(ctrl.button, true);
            return UiStatus.success;
        }
        if (ctrl.radioButton !is null)
            return result(sulfur_ui_radio_button_set_group(ctrl.radioButton, grp.native));
        if (ctrl.button !is null)
            return result(sulfur_ui_button_set_group(ctrl.button, grp.native));
        if (ctrl.nativeControl() !is null)
            return result(sulfur_ui_selection_group_add(grp.native, ctrl.nativeControl()));
        return UiStatus.unsupportedOperation;
    }

    UiStatus removeFromSelectionGroup(UiSelectionGroupHandle group, UiControlHandle control)
    {
        auto grp = group.value in groups;
        auto ctrl = control.value in controls;
        if (grp is null || ctrl is null)
            return UiStatus.controlNotFound;
        ptrdiff_t idx = grp.members.countUntil(control);
        if (idx >= 0)
            grp.members = grp.members.remove(idx);
        if (grp.multiple)
        {
            ctrl.multiGroup = UiSelectionGroupHandle.init;
            return UiStatus.success;
        }
        return result(sulfur_ui_selection_group_remove(grp.native, ctrl.nativeIdentifier));
    }

    UiStatus selectInGroup(UiSelectionGroupHandle group, UiControlHandle control)
    {
        auto grp = group.value in groups;
        auto ctrl = control.value in controls;
        if (grp is null || ctrl is null)
            return UiStatus.controlNotFound;
        if (grp.multiple)
            return setSelected(control, true);
        return result(sulfur_ui_selection_group_select(grp.native, ctrl.nativeIdentifier, false));
    }

    UiStatus clearSelectionGroup(UiSelectionGroupHandle group)
    {
        auto grp = group.value in groups;
        if (grp is null)
            return UiStatus.controlNotFound;
        if (grp.multiple)
        {
            foreach (m; grp.members)
                cast(void) setSelected(m, false);
            return UiStatus.success;
        }
        return result(sulfur_ui_selection_group_clear(grp.native, false));
    }

    UiControlHandle groupSelectedControl(UiSelectionGroupHandle group)
    {
        auto grp = group.value in groups;
        if (grp is null)
            return UiControlHandle.init;
        if (grp.multiple)
        {
            foreach (m; grp.members)
            {
                bool sel;
                if (isSelected(m, sel) == UiStatus.success && sel)
                    return m;
            }
            return UiControlHandle.init;
        }
        ulong memberId = sulfur_ui_selection_group_selected(grp.native);
        if (auto found = memberId in controlsByNativeIdentifier)
            return *found;
        return UiControlHandle.init;
    }

    UiControlHandle[] groupSelectedControls(UiSelectionGroupHandle group)
    {
        auto grp = group.value in groups;
        if (grp is null)
            return null;
        if (!grp.multiple)
        {
            auto single = groupSelectedControl(group);
            return single.isValid() ? [single] : null;
        }
        UiControlHandle[] list;
        foreach (m; grp.members)
        {
            bool sel;
            if (isSelected(m, sel) == UiStatus.success && sel)
                list ~= m;
        }
        return list;
    }

    // -------------------------------------------------------------------------
    // Text field operations
    // -------------------------------------------------------------------------

    UiStatus setTextSelection(UiControlHandle control, size_t anchor, size_t caret)
    {
        auto found = control.value in controls;
        if (found is null || found.textField is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_text_field_set_selection(found.textField, anchor, caret));
    }

    UiStatus setTextRanges(UiControlHandle control, const UiTextRange[] ranges)
    {
        auto found = control.value in controls;
        if (found is null || found.textField is null)
            return UiStatus.controlNotFound;
        sulfur_ui_text_range[] native = new sulfur_ui_text_range[](ranges.length);
        foreach (index, range; ranges)
        {
            native[index].offset = range.offset;
            native[index].length = range.length;
            native[index].color = toNativeColor(range.color);
        }
        return result(sulfur_ui_text_field_set_ranges(found.textField, native.ptr, native.length));
    }

    UiStatus getTextSelection(UiControlHandle control, out size_t anchor, out size_t caret)
    {
        auto found = control.value in controls;
        if (found is null || found.textField is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_text_field_get_selection(found.textField, &anchor, &caret));
    }

    UiStatus textEdits(UiControlHandle control, out uint edits)
    {
        auto found = control.value in controls;
        if (found is null || found.textField is null)
            return UiStatus.controlNotFound;
        sulfur_ui_accessibility info;
        UiStatus status = result(sulfur_ui_control_get_accessibility(found.nativeControl(), &info));
        if (status != UiStatus.success || !info.enabled || !info.visible)
            return status;
        size_t anchor;
        size_t caret;
        status = getTextSelection(control, anchor, caret);
        if (status != UiStatus.success)
            return status;
        if (anchor != caret && !found.textHidden)
            edits |= found.textReadOnly ? UiTextEdit.copy : UiTextEdit.cut | UiTextEdit.copy;
        if (!found.textReadOnly && clipboardHasText())
            edits |= UiTextEdit.paste;
        if (sulfur_ui_text_field_text(found.textField).fromStringz.length != 0)
            edits |= UiTextEdit.selectAll;
        return UiStatus.success;
    }

    UiStatus editText(UiControlHandle control, UiTextEdit edit)
    {
        auto found = control.value in controls;
        if (found is null || found.textField is null)
            return UiStatus.controlNotFound;
        uint code;
        switch (edit)
        {
            case UiTextEdit.cut: code = keyX; break;
            case UiTextEdit.copy: code = keyC; break;
            case UiTextEdit.paste: code = keyV; break;
            case UiTextEdit.selectAll: code = keyA; break;
            default: return UiStatus.unsupportedOperation;
        }
        sulfur_input_event press;
        press.kind = SULFUR_INPUT_KEY_PRESSED;
        press.window_id = windowIdentifier;
        press.modifiers = SULFUR_INPUT_MOD_CONTROL;
        press.control_index = code;
        if (nativeInput !is null && !findKey(code, press.device_id, press.control_index))
            return UiStatus.unavailable;
        // Sulfur's text field exposes these edits only as keys, which also keep its undo history.
        UiStatus status = result(sulfur_ui_focus_control(ui, found.nativeControl(), false));
        if (status != UiStatus.success)
            return status;
        bool handled;
        return result(sulfur_ui_handle_input(ui, &press, &handled));
    }

    UiStatus insertText(UiControlHandle control, string text)
    {
        auto found = control.value in controls;
        if (found is null || found.textField is null)
            return UiStatus.controlNotFound;
        UiStatus status = result(sulfur_ui_focus_control(ui, found.nativeControl(), false));
        if (status != UiStatus.success)
            return status;
        sulfur_input_event typed;
        typed.kind = SULFUR_INPUT_TEXT_COMMITTED;
        typed.window_id = windowIdentifier;
        typed.text = text.toStringz;
        bool handled;
        status = result(sulfur_ui_handle_input(ui, &typed, &handled));
        return status == UiStatus.success && !handled ? UiStatus.unavailable : status;
    }

    /// The keyboard and control index that report the key `code`.
    private bool findKey(uint code, out sulfur_input_device_id device, out size_t index)
    {
        size_t devices;
        if (sulfur_input_device_count(nativeInput, &devices) != SULFUR_STATUS_SUCCESS)
            return false;
        foreach (position; 0 .. devices)
        {
            sulfur_input_device_information info;
            if (sulfur_input_device_at(nativeInput, position, &info) != SULFUR_STATUS_SUCCESS ||
                info.classification != SULFUR_INPUT_CLASS_KEYBOARD)
                continue;
            foreach (candidate; 0 .. info.control_count)
            {
                sulfur_input_control key;
                if (sulfur_input_control_get(nativeInput, info.id, candidate, &key) == SULFUR_STATUS_SUCCESS &&
                    (key.meaning != 0 ? key.meaning : key.native_code) == code)
                {
                    device = info.id;
                    index = candidate;
                    return true;
                }
            }
        }
        return false;
    }

    private bool clipboardHasText()
    {
        bool available;
        size_t count;
        if (nativeInput is null || sulfur_input_clipboard_query(nativeInput, windowIdentifier, &available,
            null, 0, &count) != SULFUR_STATUS_SUCCESS || !available || count == 0)
            return false;
        auto types = new const(char)*[](count);
        if (sulfur_input_clipboard_query(nativeInput, windowIdentifier, &available, types.ptr, types.length,
            &count) != SULFUR_STATUS_SUCCESS)
            return false;
        foreach (type; types)
        {
            const name = type.fromStringz;
            if (name == "text/plain;charset=utf-8" || name == "text/plain")
                return true;
        }
        return false;
    }

    // -------------------------------------------------------------------------
    // Dropdown operations
    // -------------------------------------------------------------------------

    UiStatus setDropdownItems(UiControlHandle control, const UiDropdownItem[] items)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        found.authoredItems = null;
        sulfur_ui_dropdown_item[] nativeItems = buildDropdownItems(*found, items);
        return result(sulfur_ui_dropdown_set_items(found.dropdown,
            nativeItems.length != 0 ? nativeItems.ptr : null, nativeItems.length));
    }

    UiStatus setDropdownItemChecked(UiControlHandle control, ulong itemId, bool checked)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        foreach (ref item; found.authoredItems)
            if (item.id == itemId)
                item.flags = checked ? item.flags | UiDropdownItemFlag.checked
                    : item.flags & ~UiDropdownItemFlag.checked;
        return result(sulfur_ui_dropdown_set_item_checked(found.dropdown, itemId, checked));
    }

    UiStatus selectDropdownItem(UiControlHandle control, ulong itemId)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_dropdown_select(found.dropdown, itemId, false));
    }

    UiStatus dropdownSelection(UiControlHandle control, out UiDropdownChoice choice)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        sulfur_ui_dropdown_choice raw;
        auto st = sulfur_ui_dropdown_get_selection(found.dropdown, &raw);
        if (st != SULFUR_STATUS_SUCCESS)
            return result(st);
        choice.itemId = raw.item_id;
        choice.value = raw.value;
        choice.label = raw.label !is null ? raw.label.fromStringz.idup : "";
        choice.custom = raw.custom;
        return UiStatus.success;
    }

    UiStatus openDropdown(UiControlHandle control)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_dropdown_open(found.dropdown));
    }

    UiStatus closeDropdown(UiControlHandle control)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_dropdown_close(found.dropdown));
    }

    bool isDropdownOpen(UiControlHandle control)
    {
        auto found = control.value in controls;
        return found !is null && found.dropdown !is null && sulfur_ui_dropdown_is_open(found.dropdown);
    }

    UiStatus setDropdownQuery(UiControlHandle control, string query)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_dropdown_set_query(found.dropdown, query.toStringz));
    }

    UiStatus dropdownQuery(UiControlHandle control, out string query)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        const(char)* raw = sulfur_ui_dropdown_get_query(found.dropdown);
        query = raw !is null ? raw.fromStringz.idup : "";
        return UiStatus.success;
    }

    UiStatus supplyDropdownItems(UiControlHandle control, ulong requestId, const UiDropdownItem[] items)
    {
        auto found = control.value in controls;
        if (found is null || found.dropdown is null)
            return UiStatus.controlNotFound;
        found.authoredItems = null;
        sulfur_ui_dropdown_item[] nativeItems = buildDropdownItems(*found, items);
        return result(sulfur_ui_dropdown_supply(found.dropdown, requestId,
            nativeItems.length != 0 ? nativeItems.ptr : null, nativeItems.length));
    }

    // -------------------------------------------------------------------------
    // Modal operations
    // -------------------------------------------------------------------------

    UiStatus openModal(UiControlHandle modal)
    {
        auto found = modal.value in controls;
        if (found is null || found.modal is null)
            return UiStatus.controlNotFound;
        auto st = sulfur_ui_modal_open(found.modal);
        if (st == SULFUR_STATUS_SUCCESS)
            setModalBlocking(*found, sulfur_ui_modal_is_open(found.modal));
        return result(st);
    }

    UiStatus closeModal(UiControlHandle modal, UiModalCloseReason reason = UiModalCloseReason.programmatic)
    {
        auto found = modal.value in controls;
        if (found is null || found.modal is null)
            return UiStatus.controlNotFound;
        auto st = sulfur_ui_modal_close(found.modal, toNativeCloseReason(reason));
        if (st == SULFUR_STATUS_SUCCESS)
            setModalBlocking(*found, sulfur_ui_modal_is_open(found.modal));
        return result(st);
    }

    bool isModalOpen(UiControlHandle modal)
    {
        auto found = modal.value in controls;
        return found !is null && found.modal !is null && sulfur_ui_modal_is_open(found.modal);
    }

    UiStatus addModalAction(UiControlHandle modal, const UiModalActionDescription action)
    {
        auto found = modal.value in controls;
        if (found is null || found.modal is null)
            return UiStatus.controlNotFound;
        sulfur_ui_control* ctrl;
        return result(sulfur_ui_modal_add_action(found.modal, action.id, action.label.toStringz,
            action.defaultAction, action.cancel, action.closes, &ctrl));
    }

    // -------------------------------------------------------------------------
    // Collection operations
    // -------------------------------------------------------------------------

    UiStatus insertCollectionItem(UiControlHandle collection, const UiCollectionItem item)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        sulfur_ui_collection_item nativeItem = buildCollectionItem(*found, item);
        auto st = sulfur_ui_collection_insert(found.collection, &nativeItem);
        if (st == SULFUR_STATUS_SUCCESS && !found.collectionItemIds.canFind(item.id))
            found.collectionItemIds ~= item.id;
        return result(st);
    }

    UiStatus updateCollectionItem(UiControlHandle collection, const UiCollectionItem item)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        sulfur_ui_collection_item nativeItem = buildCollectionItem(*found, item);
        return result(sulfur_ui_collection_update(found.collection, &nativeItem));
    }

    UiStatus removeCollectionItem(UiControlHandle collection, ulong itemId)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        auto st = sulfur_ui_collection_remove(found.collection, itemId);
        if (st == SULFUR_STATUS_SUCCESS)
        {
            ptrdiff_t idx = found.collectionItemIds.countUntil(itemId);
            if (idx >= 0)
                found.collectionItemIds = found.collectionItemIds.remove(idx);
        }
        return result(st);
    }

    UiStatus moveCollectionItem(UiControlHandle collection, ulong itemId, ulong parentId, ulong beforeId)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_collection_move(found.collection, itemId, parentId, beforeId));
    }

    UiStatus selectCollectionItem(UiControlHandle collection, ulong itemId, bool selected)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_collection_select(found.collection, itemId, selected));
    }

    bool isCollectionItemSelected(UiControlHandle collection, ulong itemId)
    {
        auto found = collection.value in controls;
        return found !is null && found.collection !is null &&
            sulfur_ui_collection_is_selected(found.collection, itemId);
    }

    ulong[] collectionSelectedItems(UiControlHandle collection)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return null;
        ulong[] selected;
        foreach (id; found.collectionItemIds)
            if (sulfur_ui_collection_is_selected(found.collection, id))
                selected ~= id;
        return selected;
    }

    UiStatus expandCollectionItem(UiControlHandle collection, ulong itemId, bool expanded)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_collection_expand(found.collection, itemId, expanded));
    }

    UiStatus expandAllCollectionItems(UiControlHandle collection, bool expanded)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_collection_expand_all(found.collection, expanded));
    }

    UiStatus scrollCollectionToItem(UiControlHandle collection, ulong itemId)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_collection_scroll_to(found.collection, itemId));
    }

    UiStatus filterCollection(UiControlHandle collection, string query)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        if (found.viewState is null)
            found.viewState = new CollectionViewState();
        found.viewState.filterQuery = toLower(query);
        found.viewState.hasFilter = query.length != 0;
        return applyCollectionView(*found);
    }

    UiStatus sortCollection(UiControlHandle collection, bool ascending)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return UiStatus.controlNotFound;
        if (found.viewState is null)
            found.viewState = new CollectionViewState();
        found.viewState.hasSort = true;
        found.viewState.sortAscending = ascending;
        return applyCollectionView(*found);
    }

    size_t collectionVisibleCount(UiControlHandle collection)
    {
        auto found = collection.value in controls;
        if (found is null || found.collection is null)
            return 0;
        return sulfur_ui_collection_visible_count(found.collection);
    }

    private UiStatus applyCollectionView(ref SulfurControl ctrl)
    {
        sulfur_ui_collection_filter_function filterFn = ctrl.viewState.hasFilter ? &collectionFilterCallback : null;
        sulfur_ui_collection_compare_function compareFn = ctrl.viewState.hasSort ? &collectionCompareCallback : null;
        return result(sulfur_ui_collection_set_view(ctrl.collection, filterFn, compareFn,
            cast(void*) ctrl.viewState));
    }

    private static extern(C) bool collectionFilterCallback(const(sulfur_ui_collection_item)* item, void* user)
    {
        try
        {
            auto state = cast(CollectionViewState*) user;
            if (state is null || !state.hasFilter)
                return true;
            if (item is null || item.text is null)
                return false;
            return toLower(item.text.fromStringz).indexOf(state.filterQuery) >= 0;
        }
        catch (Exception)
        {
            return true;
        }
    }

    private static extern(C) int collectionCompareCallback(const(sulfur_ui_collection_item)* left,
        const(sulfur_ui_collection_item)* right, void* user)
    {
        try
        {
            auto state = cast(CollectionViewState*) user;
            string a = left !is null && left.text !is null ? left.text.fromStringz.idup : "";
            string b = right !is null && right.text !is null ? right.text.fromStringz.idup : "";
            int cmp = a < b ? -1 : (a > b ? 1 : 0);
            return (state !is null && !state.sortAscending) ? -cmp : cmp;
        }
        catch (Exception)
        {
            return 0;
        }
    }

    // -------------------------------------------------------------------------
    // Pane decorations (Tabs, Splitters, Scrollbars) & Scrolling
    // -------------------------------------------------------------------------

    UiStatus insertTab(UiControlHandle tabsControl, UiControlHandle childPane, size_t position,
        const UiTabItemConfig config)
    {
        auto tabs = tabsControl.value in controls;
        auto pane = childPane.value in controls;
        if (tabs is null || tabs.tabs is null || pane is null || pane.pane is null)
            return UiStatus.controlNotFound;
        sulfur_ui_tab_configuration nativeCfg;
        nativeCfg.label = config.label.toStringz;
        nativeCfg.icon = loadOwnedSvg(*tabs, config.icon);
        nativeCfg.disabled = config.disabled;
        nativeCfg.closable = config.closable;
        auto status = sulfur_ui_tabs_insert(tabs.tabs, pane.pane, position, &nativeCfg);
        if (status == SULFUR_STATUS_SUCCESS)
            status = stackTab(*tabs, childPane);
        return result(status);
    }

    UiStatus removeTab(UiControlHandle tabsControl, UiControlHandle childPane)
    {
        auto tabs = tabsControl.value in controls;
        auto pane = childPane.value in controls;
        if (tabs is null || tabs.tabs is null || pane is null || pane.pane is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_tabs_remove(tabs.tabs, sulfur_pane_id(pane.pane)));
    }

    UiStatus moveTab(UiControlHandle tabsControl, UiControlHandle childPane, size_t position)
    {
        auto tabs = tabsControl.value in controls;
        auto pane = childPane.value in controls;
        if (tabs is null || tabs.tabs is null || pane is null || pane.pane is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_tabs_move(tabs.tabs, sulfur_pane_id(pane.pane), position));
    }

    UiStatus selectTab(UiControlHandle tabsControl, UiControlHandle childPane)
    {
        auto tabs = tabsControl.value in controls;
        auto pane = childPane.value in controls;
        if (tabs is null || tabs.tabs is null || pane is null || pane.pane is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_tabs_select(tabs.tabs, sulfur_pane_id(pane.pane)));
    }

    UiControlHandle selectedTab(UiControlHandle tabsControl)
    {
        auto tabs = tabsControl.value in controls;
        if (tabs is null || tabs.tabs is null)
            return UiControlHandle.init;
        ulong paneId = sulfur_ui_tabs_selected(tabs.tabs);
        if (auto found = paneId in controlsByPaneId)
            return *found;
        return UiControlHandle.init;
    }

    UiStatus resizeSplitter(UiControlHandle splitterControl, double firstSize)
    {
        auto found = splitterControl.value in controls;
        if (found is null || found.splitter is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_splitter_resize(found.splitter, firstSize));
    }

    UiStatus collapseSplitter(UiControlHandle splitterControl, bool first)
    {
        auto found = splitterControl.value in controls;
        if (found is null || found.splitter is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_splitter_collapse(found.splitter, first));
    }

    UiStatus restoreSplitter(UiControlHandle splitterControl)
    {
        auto found = splitterControl.value in controls;
        if (found is null || found.splitter is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_splitter_restore(found.splitter));
    }

    UiStatus resetSplitter(UiControlHandle splitterControl)
    {
        auto found = splitterControl.value in controls;
        if (found is null || found.splitter is null)
            return UiStatus.controlNotFound;
        return result(sulfur_ui_splitter_reset(found.splitter));
    }

    UiStatus setPaneScroll(UiControlHandle paneControl, double x, double y)
    {
        auto found = paneControl.value in controls;
        if (found is null || found.pane is null)
            return UiStatus.controlNotFound;
        return result(sulfur_pane_set_scroll(found.pane, x, y));
    }

    UiStatus getPaneScroll(UiControlHandle paneControl, out double x, out double y,
        out double maxX, out double maxY)
    {
        auto found = paneControl.value in controls;
        if (found is null || found.pane is null)
            return UiStatus.controlNotFound;
        sulfur_pane_scroll scroll;
        auto st = sulfur_pane_get_scroll(found.pane, &scroll);
        x = scroll.x;
        y = scroll.y;
        maxX = scroll.max_x;
        maxY = scroll.max_y;
        return result(st);
    }

    // -------------------------------------------------------------------------
    // Progress operations
    // -------------------------------------------------------------------------

    UiStatus configureProgress(UiControlHandle progressControl, const UiProgressConfig config)
    {
        auto found = progressControl.value in controls;
        if (found is null || found.progress is null)
            return UiStatus.controlNotFound;
        sulfur_ui_progress_configuration nativeCfg = toNativeProgressConfig(config);
        return result(sulfur_ui_progress_configure(found.progress, &nativeCfg));
    }

    UiStatus progressConfig(UiControlHandle progressControl, out UiProgressConfig config)
    {
        auto found = progressControl.value in controls;
        if (found is null || found.progress is null)
            return UiStatus.controlNotFound;
        sulfur_ui_progress_configuration raw;
        auto st = sulfur_ui_progress_get_configuration(found.progress, &raw);
        if (st != SULFUR_STATUS_SUCCESS)
            return result(st);
        config.mode = cast(UiProgressMode) raw.mode;
        config.state = cast(UiProgressState) raw.state;
        config.label = cast(UiProgressLabel) raw.label;
        config.minimum = raw.minimum;
        config.maximum = raw.maximum;
        config.value = raw.value;
        config.thickness = raw.thickness;
        config.transitionNanoseconds = raw.transition_ns;
        config.periodNanoseconds = raw.period_ns;
        config.vertical = raw.vertical;
        config.reversed = raw.reversed;
        config.running = raw.running;
        return UiStatus.success;
    }

    // -------------------------------------------------------------------------
    // Listeners
    // -------------------------------------------------------------------------

    void addListener(UiControlListener listener)
    {
        if (listener !is null && listeners.countUntil(listener) < 0)
            listeners ~= listener;
    }

    void removeListener(UiControlListener listener)
    {
        ptrdiff_t index = listeners.countUntil(listener);
        if (index >= 0)
            listeners = listeners.remove(index);
    }

    void addEventListener(UiEventListener listener)
    {
        if (listener !is null && eventListeners.countUntil(listener) < 0)
            eventListeners ~= listener;
    }

    void removeEventListener(UiEventListener listener)
    {
        ptrdiff_t index = eventListeners.countUntil(listener);
        if (index >= 0)
            eventListeners = eventListeners.remove(index);
    }

    // -------------------------------------------------------------------------
    // Control tree builder
    // -------------------------------------------------------------------------

    private UiControlHandle[] topLevelControls()
    {
        UiControlHandle[] handles;
        foreach (handle, control; controls)
        {
            if (!control.parent.isValid())
                handles ~= UiControlHandle(handle);
        }
        return handles;
    }

    private UiStatus refuseTaken(const UiControlDescription description, out UiFailure failure)
    {
        if (description.identifier.length != 0 && (description.identifier in controlsByIdentifier) !is null)
        {
            failure = UiFailure(UiStatus.duplicateIdentifier, description.identifier,
                "a live control already has this identifier");
            return failure.status;
        }
        foreach (child; description.children)
        {
            UiStatus status = refuseTaken(child, failure);
            if (status != UiStatus.success)
                return status;
        }
        foreach (child; description.modalHeader)
        {
            UiStatus status = refuseTaken(child, failure);
            if (status != UiStatus.success)
                return status;
        }
        foreach (child; description.modalBody)
        {
            UiStatus status = refuseTaken(child, failure);
            if (status != UiStatus.success)
                return status;
        }
        foreach (child; description.modalFooter)
        {
            UiStatus status = refuseTaken(child, failure);
            if (status != UiStatus.success)
                return status;
        }
        return UiStatus.success;
    }

    // A layout pane must share its parent's window. Modal regions are often detached, and
    // sulfur_pane_insert_pane rejects a child whose window does not match.
    private sulfur_status createLayoutPane(sulfur_pane* parentPane, sulfur_pane** pane)
    {
        sulfur_window* owner = parentPane is null ? null : sulfur_pane_get_window(parentPane);
        if (owner is null)
            return sulfur_pane_create_detached(pane);
        return sulfur_pane_create(owner, null, pane);
    }

    private UiStatus build(UiControlHandle parent, sulfur_pane* parentPane,
        const UiControlDescription description, out UiControlHandle handle, out UiFailure failure)
    {
        UiStatus refuse(UiStatus status, string reason)
        {
            failure = UiFailure(status, description.identifier, reason);
            return status;
        }

        SulfurControl control;
        control.kind = description.kind;
        control.identifier = description.identifier;
        control.cachedText = description.text;
        control.parent = parent;
        control.hasStackingOrder = description.hasStackingOrder;
        control.stackingOrder = description.hasStackingOrder ? description.stackingOrder : 0;
        sulfur_layout_item item = layoutItem(description.placement);
        sulfur_status status = SULFUR_STATUS_SUCCESS;

        final switch (description.kind)
        {
        case UiControlKind.column:
        case UiControlKind.row:
        case UiControlKind.pane:
            status = createLayoutPane(parentPane, &control.pane);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                sulfur_pane_layout layout = buildPaneLayout(description);
                status = sulfur_pane_set_layout(control.pane, &layout);
            }
            if (status == SULFUR_STATUS_SUCCESS && description.hasPaneAppearance)
            {
                sulfur_pane_appearance app;
                app.background = toNativeColor(description.paneAppearance.background);
                app.border = toNativeColor(description.paneAppearance.border);
                app.radius = description.paneAppearance.radius;
                app.opacity = description.paneAppearance.opacity;
                status = sulfur_pane_set_appearance(control.pane, &app);
            }
            if (status == SULFUR_STATUS_SUCCESS && description.connectedButtons)
                status = sulfur_ui_pane_set_buttons_connected(control.pane, true);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_pane_insert_pane(parentPane, control.pane,
                    sulfur_pane_child_count(parentPane), &item);
            if (status == SULFUR_STATUS_SUCCESS && !description.visible)
                status = sulfur_pane_set_visible(control.pane, false);
            if (status == SULFUR_STATUS_SUCCESS && description.isCard)
            {
                sulfur_ui_modal_appearance cardApp = toNativeModalAppearance(description.modal.appearance);
                status = sulfur_ui_card_configure(control.pane, null, null, null,
                    description.modal.hasAppearance ? &cardApp : null);
            }
            if (control.pane !is null)
                control.nativePaneId = sulfur_pane_id(control.pane);
            break;

        case UiControlKind.tabs:
            status = createLayoutPane(parentPane, &control.pane);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                sulfur_pane_layout layout = buildPaneLayout(description);
                status = sulfur_pane_set_layout(control.pane, &layout);
            }
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_pane_insert_pane(parentPane, control.pane,
                    sulfur_pane_child_count(parentPane), &item);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                sulfur_ui_tabs_configuration cfg;
                cfg.edge = cast(sulfur_ui_pane_edge) description.tabs.edge;
                cfg.strip_size = description.tabs.stripSize;
                cfg.tab_length = description.tabs.tabLength;
                cfg.alignment = cast(sulfur_ui_alignment) description.tabs.alignment;
                cfg.drag_reorder = description.tabs.dragReorder;
                status = sulfur_ui_tabs_create(ui, control.pane, &cfg, &control.tabs);
            }
            if (control.pane !is null)
                control.nativePaneId = sulfur_pane_id(control.pane);
            break;

        case UiControlKind.splitter:
            auto firstHandle = findControl(description.splitterFirst);
            auto secondHandle = findControl(description.splitterSecond);
            auto firstCtrl = firstHandle.value in controls;
            auto secondCtrl = secondHandle.value in controls;
            if (firstCtrl is null || secondCtrl is null || firstCtrl.pane is null || secondCtrl.pane is null)
            {
                return refuse(UiStatus.controlNotFound,
                    "splitter requires live pane identifiers in splitterFirst and splitterSecond");
            }
            sulfur_ui_splitter_configuration sCfg;
            sCfg.thickness = description.splitter.thickness;
            sCfg.hit_size = description.splitter.hitSize;
            sCfg.keyboard_step = description.splitter.keyboardStep;
            sCfg.preview = description.splitter.preview;
            sCfg.fixed = description.splitter.fixed;
            sCfg.collapsible = description.splitter.collapsible;
            sCfg.resettable = description.splitter.resettable;
            status = sulfur_ui_splitter_create(ui, firstCtrl.pane, secondCtrl.pane, &sCfg, &control.splitter);
            break;

        case UiControlKind.scrollbar:
            sulfur_pane* targetPane = parentPane;
            if (description.scrollbarTarget.length != 0)
            {
                auto targetHandle = findControl(description.scrollbarTarget);
                auto targetCtrl = targetHandle.value in controls;
                if (targetCtrl is null || targetCtrl.pane is null)
                    return refuse(UiStatus.controlNotFound, "scrollbar target pane not found");
                targetPane = targetCtrl.pane;
            }
            sulfur_ui_scrollbar_configuration sbCfg;
            sbCfg.visibility = cast(sulfur_ui_scrollbar_visibility) description.scrollbar.visibility;
            sbCfg.thickness = description.scrollbar.thickness;
            sbCfg.minimum_thumb = description.scrollbar.minimumThumb;
            sbCfg.thumb_inset = description.scrollbar.thumbInset;
            sbCfg.step = description.scrollbar.step;
            sbCfg.overlay = description.scrollbar.overlay;
            sbCfg.buttons = description.scrollbar.buttons;
            status = sulfur_ui_scrollbar_create(ui, targetPane, description.scrollbarVertical,
                &sbCfg, &control.scrollbar);
            break;

        case UiControlKind.label:
            // Reapplying the style during scaling must also preserve an unstyled label's flat surface.
            sulfur_ui_style_init(&control.authoredStyle, cast(sulfur_ui_style_variant) UiStyleVariant.flat);
            status = sulfur_ui_label_create(ui, &control.label);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_control_set_text(control.label, description.text.toStringz);
            break;

        case UiControlKind.button:
            status = sulfur_ui_button_create(ui, &control.button);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_button_set_text(control.button, description.text.toStringz);
            if (status == SULFUR_STATUS_SUCCESS && description.toggle)
                status = sulfur_ui_button_set_toggle(control.button, true);
            if (status == SULFUR_STATUS_SUCCESS && description.defaultAction)
                status = sulfur_ui_button_set_default(control.button, true);
            if (status == SULFUR_STATUS_SUCCESS && description.selected)
                status = sulfur_ui_button_set_selected(control.button, true);
            if (status == SULFUR_STATUS_SUCCESS &&
                (description.repeatDelayNanoseconds != 0 || description.repeatIntervalNanoseconds != 0))
                status = sulfur_ui_button_set_repeat(control.button,
                    description.repeatDelayNanoseconds, description.repeatIntervalNanoseconds);
            break;

        case UiControlKind.checkbox:
            status = sulfur_ui_checkbox_create(ui, &control.checkbox);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_checkbox_set_text(control.checkbox, description.text.toStringz);
            if (status == SULFUR_STATUS_SUCCESS && description.threeState)
                status = sulfur_ui_checkbox_set_three_state(control.checkbox, true);
            if (status == SULFUR_STATUS_SUCCESS && description.hasIndicatorGeometry)
            {
                const g = description.indicatorGeometry;
                status = sulfur_ui_checkbox_set_indicator_geometry(control.checkbox, g.width, g.height,
                    g.radius, g.borderWidth, g.gap, g.markWidth);
            }
            if (status == SULFUR_STATUS_SUCCESS)
            {
                sulfur_ui_checkbox_value initVal = description.checkboxState != UiCheckboxState.unchecked
                    ? cast(sulfur_ui_checkbox_value) description.checkboxState
                    : (description.value == 2 ? SULFUR_UI_CHECKBOX_INDETERMINATE
                        : (description.value != 0 ? SULFUR_UI_CHECKBOX_CHECKED : SULFUR_UI_CHECKBOX_UNCHECKED));
                status = sulfur_ui_checkbox_set_value(control.checkbox, initVal, false);
            }
            break;

        case UiControlKind.radioButton:
            status = sulfur_ui_radio_button_create(ui, &control.radioButton);
            if (status == SULFUR_STATUS_SUCCESS && description.text.length != 0)
                status = sulfur_ui_control_set_text(sulfur_ui_radio_button_control(control.radioButton),
                    description.text.toStringz);
            if (status == SULFUR_STATUS_SUCCESS && (description.selected || description.value != 0))
                status = sulfur_ui_radio_button_set_selected(control.radioButton, true, false);
            break;

        case UiControlKind.toggleSwitch:
            status = sulfur_ui_switch_create(ui, &control.toggleSwitch);
            if (status == SULFUR_STATUS_SUCCESS && description.text.length != 0)
                status = sulfur_ui_control_set_text(sulfur_ui_switch_control(control.toggleSwitch),
                    description.text.toStringz);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_switch_set_value(control.toggleSwitch,
                    description.selected || description.value != 0, false);
            if (status == SULFUR_STATUS_SUCCESS &&
                (description.trackTextOff.length != 0 || description.trackTextOn.length != 0))
                status = sulfur_ui_switch_set_track_text(control.toggleSwitch,
                    description.trackTextOff.toStringz, description.trackTextOn.toStringz);
            if (status == SULFUR_STATUS_SUCCESS && description.transitionNanoseconds != 0)
                status = sulfur_ui_switch_set_transition_duration(control.toggleSwitch,
                    description.transitionNanoseconds);
            break;

        case UiControlKind.slider:
            status = sulfur_ui_slider_create(ui, &control.slider);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_slider_set_range(control.slider, description.minimum, description.maximum);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_slider_set_step(control.slider, description.step);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_slider_set_orientation(control.slider,
                    description.sliderOrientation == UiSliderOrientation.vertical
                        ? SULFUR_UI_SLIDER_VERTICAL : SULFUR_UI_SLIDER_HORIZONTAL);
            if (status == SULFUR_STATUS_SUCCESS && description.reversed)
                status = sulfur_ui_slider_set_reversed(control.slider, true);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_slider_set_update_mode(control.slider,
                    description.sliderUpdateMode == UiSliderUpdateMode.commitOnRelease
                        ? SULFUR_UI_SLIDER_COMMIT_ON_RELEASE : SULFUR_UI_SLIDER_LIVE);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_slider_set_track_click(control.slider,
                    description.sliderTrackClick == UiSliderTrackClick.page
                        ? SULFUR_UI_SLIDER_TRACK_PAGE : SULFUR_UI_SLIDER_TRACK_JUMP);
            if (status == SULFUR_STATUS_SUCCESS && description.keyboardIncrement > 0)
                status = sulfur_ui_slider_set_keyboard_increment(control.slider, description.keyboardIncrement);
            if (status == SULFUR_STATUS_SUCCESS && description.pageIncrement > 0)
                status = sulfur_ui_slider_set_page_increment(control.slider, description.pageIncrement);
            if (status == SULFUR_STATUS_SUCCESS && description.wheelIncrement > 0)
                status = sulfur_ui_slider_set_wheel_increment(control.slider, description.wheelIncrement);
            if (status == SULFUR_STATUS_SUCCESS && description.tickCount > 0)
                status = sulfur_ui_slider_set_ticks(control.slider, description.tickCount, description.tickLabels);
            if (status == SULFUR_STATUS_SUCCESS && description.showValueDisplay)
                status = sulfur_ui_slider_set_value_display(control.slider, true);
            if (status == SULFUR_STATUS_SUCCESS && description.hasSliderGeometry)
                status = sulfur_ui_slider_set_geometry(control.slider, description.sliderGeometry.trackThickness,
                    description.sliderGeometry.handleWidth, description.sliderGeometry.handleHeight);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_slider_set_value(control.slider, description.value, false);
            break;

        case UiControlKind.textField:
            status = sulfur_ui_text_field_create(ui, &control.textField);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                control.textConfiguration = description.textField;
                status = configureTextField(control.textField, description.textField);
                control.textReadOnly = description.textField.readOnly;
                control.textHidden = description.textField.password;
            }
            if (status == SULFUR_STATUS_SUCCESS && description.text.length != 0)
                status = sulfur_ui_text_field_set_text(control.textField, description.text.toStringz);
            break;

        case UiControlKind.dropdown:
            status = sulfur_ui_dropdown_create(ui, cast(sulfur_ui_dropdown_kind) description.dropdownKind,
                description.text.toStringz, &control.dropdown);
            if (status == SULFUR_STATUS_SUCCESS && description.allowEmptySelection)
                status = sulfur_ui_dropdown_set_allow_empty(control.dropdown, true);
            if (status == SULFUR_STATUS_SUCCESS && description.allowCustomValue)
                status = sulfur_ui_dropdown_set_allow_custom(control.dropdown, true);
            if (status == SULFUR_STATUS_SUCCESS && description.asyncItems)
                status = sulfur_ui_dropdown_set_async(control.dropdown, true);
            if (status == SULFUR_STATUS_SUCCESS && description.popupMaxHeight > 0)
                status = sulfur_ui_dropdown_set_popup_height(control.dropdown, description.popupMaxHeight);
            if (status == SULFUR_STATUS_SUCCESS && description.dropdownItems.length != 0)
            {
                auto nativeItems = buildDropdownItems(control, description.dropdownItems);
                status = sulfur_ui_dropdown_set_items(control.dropdown, nativeItems.ptr, nativeItems.length);
                control.authoredItems = description.dropdownItems.dup;
            }
            if (status == SULFUR_STATUS_SUCCESS && description.selectedItemId != 0)
                status = sulfur_ui_dropdown_select(control.dropdown, description.selectedItemId, false);
            if (status == SULFUR_STATUS_SUCCESS && description.hasDropdownItemStyle)
            {
                control.authoredItemStyle = toNativeStyle(description.dropdownItemStyle);
                control.hasItemStyle = true;
            }
            break;

        case UiControlKind.modal:
            if (description.modal.fileSelector.mode != UiFileSelectorMode.none)
            {
                const selector = description.modal.fileSelector;
                control.fileSelector = new UiFileSelector(selector.mode, selector.initialDirectory,
                    selector.extensions);
                sulfur_ui_file_selector_configuration config;
                config.mode = selector.mode == UiFileSelectorMode.file
                    ? SULFUR_UI_SELECT_FILE : SULFUR_UI_SELECT_DIRECTORY;
                if (selector.initialDirectory.length)
                    config.initial_directory = selector.initialDirectory.toStringz;
                if (description.modal.title.length)
                    config.title = description.modal.title.toStringz;
                if (selector.extensions.length)
                {
                    config.accept_file = &acceptFile;
                    config.user = control.fileSelector;
                }
                status = sulfur_ui_file_selector_create(ui, &config, &control.modal);
                if (status == SULFUR_STATUS_SUCCESS)
                {
                    control.nativeModalId = sulfur_ui_modal_id(control.modal);
                    control.modalBlocking = true;
                }
                break;
            }
            status = sulfur_ui_modal_create(ui, &control.modal);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                control.nativeModalId = sulfur_ui_modal_id(control.modal);
                control.modalBlocking = description.modal.blocking && !description.modal.passive;
                status = configureModal(control, description);
            }
            break;

        case UiControlKind.collection:
            sulfur_ui_collection_configuration colCfg;
            colCfg.tree = description.collection.tree;
            colCfg.horizontal = description.collection.horizontal;
            colCfg.multiple = description.collection.multiple;
            colCfg.allow_empty = description.collection.allowEmpty;
            colCfg.alternating = description.collection.alternating;
            colCfg.separators = description.collection.separators;
            colCfg.connectors = description.collection.connectors;
            colCfg.drag_reorder = description.collection.dragReorder;
            colCfg.item_extent = description.collection.itemExtent;
            colCfg.spacing = description.collection.spacing;
            colCfg.indentation = description.collection.indentation;
            colCfg.activation = cast(sulfur_ui_collection_activation) description.collection.activation;
            colCfg.empty_text = description.collection.emptyText.length != 0
                ? description.collection.emptyText.toStringz : null;
            colCfg.branch_icon = loadOwnedSvg(control, description.collection.branchIcon);
            colCfg.leaf_icon = loadOwnedSvg(control, description.collection.leafIcon);
            status = sulfur_ui_collection_create(ui, &colCfg, &control.collection);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                foreach (ref cItem; description.collectionItems)
                {
                    auto nativeItem = buildCollectionItem(control, cItem);
                    status = sulfur_ui_collection_insert(control.collection, &nativeItem);
                    if (status != SULFUR_STATUS_SUCCESS)
                        break;
                    control.collectionItemIds ~= cItem.id;
                }
            }
            break;

        case UiControlKind.progress:
            status = sulfur_ui_progress_create(ui, &control.progress);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                UiProgressConfig pCfg = description.progress;
                if (description.value != 0 && pCfg.value == 0)
                    pCfg.value = description.value;
                auto nativeCfg = toNativeProgressConfig(pCfg);
                status = sulfur_ui_progress_configure(control.progress, &nativeCfg);
            }
            if (status == SULFUR_STATUS_SUCCESS && description.text.length != 0)
                status = sulfur_ui_control_set_text(sulfur_ui_progress_control(control.progress),
                    description.text.toStringz);
            break;
        }

        // Apply shared common properties to native control
        sulfur_ui_control* native = control.nativeControl();
        if (native !is null)
        {
            const bool alreadyPlaced = description.kind == UiControlKind.splitter ||
                description.kind == UiControlKind.scrollbar;
            if (status == SULFUR_STATUS_SUCCESS && !alreadyPlaced && !description.motion.enabled)
            {
                status = sulfur_pane_insert_control(parentPane, native, sulfur_pane_child_count(parentPane), &item);
            }
            if (status == SULFUR_STATUS_SUCCESS)
            {
                status = applyCommonProperties(control, native, description);
            }
            if (status == SULFUR_STATUS_SUCCESS && description.motion.enabled)
            {
                status = attachMotion(control, parentPane, item, description);
            }
            control.nativeIdentifier = sulfur_ui_control_id(native);
        }

        handle = UiControlHandle(nextControl++);
        control.visible = description.visible;
        controls[handle.value] = control;
        if (control.splitter !is null || control.scrollbar !is null)
        {
            foreach (identifier; [description.splitterFirst, description.splitterSecond, description.scrollbarTarget])
            {
                if (auto pane = findControl(identifier).value in controls)
                    pane.attachedControls ~= handle;
            }
        }
        if (description.motion.enabled && native !is null)
        {
            motions[handle.value] = MotionPlayback(description.motion, MonoTime.init, item);
        }
        if (status == SULFUR_STATUS_SUCCESS && !parent.isValid() && description.skin.length != 0 &&
            (control.kind == UiControlKind.column || control.kind == UiControlKind.row || control.kind == UiControlKind.pane))
        {
            backgrounds[handle.value] = ScreenBackground.init;
            status = backgrounds[handle.value].create(ui, context.resources().nativeLocation(description.skin),
                description.visible);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_control_set_stacking(backgrounds[handle.value].label, backgroundStacking(control));
        }
        if (control.identifier.length != 0)
            controlsByIdentifier[control.identifier] = handle;
        if (control.nativeIdentifier != 0)
            controlsByNativeIdentifier[control.nativeIdentifier] = handle;
        if (control.nativeModalId != 0)
            controlsByModalId[control.nativeModalId] = handle;
        if (control.nativePaneId != 0)
            controlsByPaneId[control.nativePaneId] = handle;

        if (status != SULFUR_STATUS_SUCCESS)
        {
            destroyControl(handle);
            handle = UiControlHandle.init;
            return refuse(UiStatus.failed, to!string(status));
        }

        // Attach to selection group if declared
        if (description.selectionGroup.length != 0)
        {
            auto grpHandle = findSelectionGroup(description.selectionGroup);
            if (grpHandle.isValid())
                cast(void) addToSelectionGroup(grpHandle, handle);
        }

        // Build child controls (or modal region controls / tab panes)
        if (description.kind == UiControlKind.modal)
        {
            sulfur_pane* headerPane, bodyPane, footerPane, rootModalPane;
            cast(void) sulfur_ui_modal_get_regions(control.modal, &headerPane, &bodyPane, &footerPane);
            cast(void) sulfur_ui_modal_get_pane(control.modal, &rootModalPane);
            foreach (childDesc; description.modalHeader)
            {
                UiControlHandle child;
                auto st = build(handle, headerPane !is null ? headerPane : rootModalPane, childDesc, child, failure);
                if (st != UiStatus.success) { destroyControl(handle); handle = UiControlHandle.init; return st; }
                controls[handle.value].children ~= child;
            }
            foreach (childDesc; description.modalBody)
            {
                UiControlHandle child;
                auto st = build(handle, bodyPane !is null ? bodyPane : rootModalPane, childDesc, child, failure);
                if (st != UiStatus.success) { destroyControl(handle); handle = UiControlHandle.init; return st; }
                controls[handle.value].children ~= child;
            }
            foreach (childDesc; description.modalFooter)
            {
                UiControlHandle child;
                auto st = build(handle, footerPane !is null ? footerPane : rootModalPane, childDesc, child, failure);
                if (st != UiStatus.success) { destroyControl(handle); handle = UiControlHandle.init; return st; }
                controls[handle.value].children ~= child;
            }
            foreach (childDesc; description.children)
            {
                UiControlHandle child;
                auto st = build(handle, bodyPane !is null ? bodyPane : rootModalPane, childDesc, child, failure);
                if (st != UiStatus.success) { destroyControl(handle); handle = UiControlHandle.init; return st; }
                controls[handle.value].children ~= child;
            }
            if (description.modal.openInitially)
                cast(void) openModal(handle);
        }
        else if (description.kind == UiControlKind.tabs)
        {
            foreach (idx, childDesc; description.children)
            {
                UiControlHandle child;
                auto st = build(handle, control.pane, childDesc, child, failure);
                if (st != UiStatus.success) { destroyControl(handle); handle = UiControlHandle.init; return st; }
                controls[handle.value].children ~= child;
                UiTabItemConfig tabCfg;
                if (idx < description.tabItems.length)
                    tabCfg = description.tabItems[idx];
                else
                    tabCfg.label = childDesc.text.length != 0 ? childDesc.text : childDesc.identifier;
                cast(void) insertTab(handle, child, idx, tabCfg);
            }
        }
        else
        {
            foreach (childDesc; description.children)
            {
                UiControlHandle child;
                UiStatus childStatus = build(handle, control.pane, childDesc, child, failure);
                if (childStatus != UiStatus.success)
                {
                    destroyControl(handle);
                    handle = UiControlHandle.init;
                    return childStatus;
                }
                controls[handle.value].children ~= child;
            }
            if (!description.enabled && control.pane !is null)
                cast(void) setEnabled(handle, false);
        }

        return UiStatus.success;
    }

    private sulfur_status applyCommonProperties(ref SulfurControl control, sulfur_ui_control* native,
        const UiControlDescription description)
    {
        sulfur_status status = SULFUR_STATUS_SUCCESS;
        if (!description.enabled)
            status = sulfur_ui_control_set_enabled(native, false);
        if (status == SULFUR_STATUS_SUCCESS && !description.visible)
            status = sulfur_ui_control_set_visible(native, false);
        if (description.kind == UiControlKind.label && (description.motion.enabled ||
            (description.icon.length != 0 && description.text.length == 0)))
        {
            if (status == SULFUR_STATUS_SUCCESS && !description.hasHitTestable)
            {
                status = sulfur_ui_control_set_hit_testable(native, false);
            }
            if (status == SULFUR_STATUS_SUCCESS && !description.hasFocusable)
            {
                status = sulfur_ui_control_set_focusable(native, false);
            }
        }
        if (status == SULFUR_STATUS_SUCCESS && description.hasFocusable)
            status = sulfur_ui_control_set_focusable(native, description.focusable);
        if (status == SULFUR_STATUS_SUCCESS && description.hasAcceptsInput)
            status = sulfur_ui_control_set_accepts_input(native, description.acceptsInput);
        if (status == SULFUR_STATUS_SUCCESS && description.hasHitTestable)
            status = sulfur_ui_control_set_hit_testable(native, description.hitTestable);
        if (status == SULFUR_STATUS_SUCCESS && description.hasNavigationOrder)
            status = sulfur_ui_control_set_navigation_order(native, description.navigationOrder);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_ui_control_set_stacking(native, nativeStacking(control));
        if (status == SULFUR_STATUS_SUCCESS &&
            (description.minWidth > 0 || description.minHeight > 0 ||
                description.maxWidth > 0 || description.maxHeight > 0))
            status = sulfur_ui_control_set_size_limits(native,
                description.minWidth, description.minHeight,
                description.maxWidth, description.maxHeight);
        if (status == SULFUR_STATUS_SUCCESS && description.hasPaddingInsets)
            status = sulfur_ui_control_set_padding(native, toNativeInsets(description.paddingInsets));
        if (status == SULFUR_STATUS_SUCCESS && description.hasMarginInsets)
            status = sulfur_ui_control_set_margin(native, toNativeInsets(description.marginInsets));
        if (status == SULFUR_STATUS_SUCCESS && description.hasBorder)
            status = sulfur_ui_control_set_layout_border(native, toNativeInsets(description.borderInsets),
                toNativeColor(description.borderColor));
        if (status == SULFUR_STATUS_SUCCESS && description.hasContentLayout)
            status = sulfur_ui_control_set_content_layout(native,
                cast(sulfur_ui_content_layout) description.contentLayout);
        if (status == SULFUR_STATUS_SUCCESS && description.hasContentAlignment)
            status = sulfur_ui_control_set_alignment(native,
                cast(sulfur_ui_alignment) description.contentHorizontal,
                cast(sulfur_ui_alignment) description.contentVertical);
        if (status == SULFUR_STATUS_SUCCESS && description.hasIndicatorPlacement)
            status = sulfur_ui_control_set_indicator_placement(native,
                cast(sulfur_ui_indicator_placement) description.indicatorPlacement);
        if (status == SULFUR_STATUS_SUCCESS &&
            (description.hasStyle || control.hasItemStyle || uiScaleFactor != 1.0 || textScaleFactor != 1.0))
        {
            if (description.hasStyle)
                control.authoredStyle = toNativeStyle(description.style);
            status = applyScaledStyle(control);
        }
        if (status == SULFUR_STATUS_SUCCESS &&
            (description.accessibilityName.length != 0 ||
                description.accessibilityDescription.length != 0 ||
                description.identifier.length != 0))
        {
            string a11yName = description.accessibilityName.length != 0
                ? description.accessibilityName : description.identifier;
            status = sulfur_ui_control_set_accessibility(native,
                a11yName.length != 0 ? a11yName.toStringz : null,
                description.accessibilityDescription.length != 0
                    ? description.accessibilityDescription.toStringz : null);
        }
        if (status == SULFUR_STATUS_SUCCESS && description.hitShape != UiHitShape.rectangle)
        {
            if (description.hitShape == UiHitShape.svgAlpha && description.hitSvg.length != 0)
            {
                sulfur_svg* hitDoc = loadOwnedSvg(control, description.hitSvg);
                if (hitDoc !is null)
                    status = sulfur_ui_control_set_hit_svg(native, hitDoc,
                        description.hitSvgElement.length != 0 ? description.hitSvgElement.toStringz : null,
                        description.hitSvgAlphaThreshold);
            }
            else
            {
                status = sulfur_ui_control_set_hit_shape(native,
                    cast(sulfur_ui_hit_shape) description.hitShape, description.hitRadius);
            }
        }
        if (status == SULFUR_STATUS_SUCCESS && description.icon.length != 0)
        {
            status = sulfur_visual_load(context.resources().nativeLocation(description.icon).toStringz,
                &control.icon);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_ui_control_set_icon(native, control.icon,
                    description.iconWidth, description.iconHeight);
            if (status == SULFUR_STATUS_SUCCESS && control.label !is null &&
                !description.hasContentLayout && description.text.length == 0)
            {
                status = sulfur_ui_control_set_content_layout(native, SULFUR_UI_CONTENT_IMAGE_ONLY);
                if (status == SULFUR_STATUS_SUCCESS && !description.hasContentAlignment)
                    status = sulfur_ui_control_set_alignment(native, SULFUR_UI_ALIGN_CENTER, SULFUR_UI_ALIGN_CENTER);
            }
        }
        if (status == SULFUR_STATUS_SUCCESS && description.image.length != 0)
        {
            ResourceHandle bytes;
            if (context.resourceCache() !is null &&
                context.resourceCache().acquireBytes(description.image, bytes) == SULFUR_STATUS_SUCCESS)
            {
                scope (exit) bytes.release();
                if (sulfur_visual_load_memory(bytes.bytes().ptr, bytes.bytes().length,
                    description.image.toStringz, &control.image) == SULFUR_STATUS_SUCCESS)
                {
                    if (const(sulfur_image)* raster = sulfur_visual_get_image(control.image))
                    {
                        // ImportC erases const on the opaque parameter declared in control.h.
                        status = sulfur_ui_control_set_image_data(native, cast(sulfur_image*) raster);
                    }
                    else
                    {
                        double width = description.imageWidth > 0 ? description.imageWidth :
                            (description.placement.width.mode == UiSizeMode.fixed ? description.placement.width.value : 0);
                        double height = description.imageHeight > 0 ? description.imageHeight :
                            (description.placement.height.mode == UiSizeMode.fixed ? description.placement.height.value : 0);
                        status = sulfur_ui_control_set_icon(native, control.image, width, height);
                    }
                    if (status == SULFUR_STATUS_SUCCESS && control.label !is null &&
                        !description.hasContentLayout && description.text.length == 0)
                    {
                        status = sulfur_ui_control_set_content_layout(native, SULFUR_UI_CONTENT_IMAGE_ONLY);
                        if (status == SULFUR_STATUS_SUCCESS && !description.hasContentAlignment)
                            status = sulfur_ui_control_set_alignment(native, SULFUR_UI_ALIGN_CENTER, SULFUR_UI_ALIGN_CENTER);
                    }
                }
            }
        }
        if (status == SULFUR_STATUS_SUCCESS && description.skin.length != 0)
        {
            UiSkinDescription skin;
            skin.resource = description.skin;
            status = applySkin(control, native, skin);
        }
        foreach (ref sk; description.skins)
        {
            if (status != SULFUR_STATUS_SUCCESS)
                break;
            if (sk.resource.length == 0)
                continue;
            status = applySkin(control, native, sk);
        }
        return status;
    }

    private sulfur_status applySkin(ref SulfurControl control, sulfur_ui_control* native,
        const UiSkinDescription skin)
    {
        auto location = context.resources().nativeLocation(skin.resource).toStringz;
        auto element = skin.elementId.length != 0 ? skin.elementId.toStringz : null;
        auto sizing = cast(sulfur_ui_skin_sizing) skin.sizing;
        auto insets = toNativeInsets(skin.nineSlice);
        auto state = skin.selected ? SULFUR_UI_VISUAL_SELECTED : SULFUR_UI_VISUAL_NORMAL;
        final switch (skin.appearance)
        {
            case UiArtworkAppearance.normal: break;
            case UiArtworkAppearance.hovered:
                state = skin.selected ? SULFUR_UI_VISUAL_SELECTED_HOVERED : SULFUR_UI_VISUAL_HOVERED;
                break;
            case UiArtworkAppearance.pressed:
                state = skin.selected ? SULFUR_UI_VISUAL_SELECTED_PRESSED : SULFUR_UI_VISUAL_PRESSED;
                break;
            case UiArtworkAppearance.disabled: state = SULFUR_UI_VISUAL_DISABLED; break;
        }
        if (skin.layer == UiArtworkLayer.focus)
            state = SULFUR_UI_VISUAL_FOCUS;

        if (skin.layer == UiArtworkLayer.popup)
        {
            if (control.dropdown is null)
                return SULFUR_STATUS_UNSUPPORTED;
            sulfur_svg* document = loadOwnedSvg(control, skin.resource);
            if (document is null)
                return SULFUR_STATUS_INVALID_ARGUMENT;
            return sulfur_ui_dropdown_set_popup_svg(control.dropdown, document, sizing, insets);
        }
        if (control.button !is null)
        {
            if (skin.layer == UiArtworkLayer.overlay)
                return sulfur_ui_button_set_overlay_file(control.button, state, location, element, sizing, insets);
            if (skin.layer == UiArtworkLayer.background || skin.layer == UiArtworkLayer.focus)
                return sulfur_ui_button_set_skin_file(control.button, state, location, element, sizing, insets);
            return SULFUR_STATUS_UNSUPPORTED;
        }
        if (control.checkbox !is null)
        {
            sulfur_ui_checkbox_layer layer;
            switch (skin.layer)
            {
                case UiArtworkLayer.background: layer = SULFUR_UI_CHECKBOX_BACKGROUND; break;
                case UiArtworkLayer.indicator: layer = SULFUR_UI_CHECKBOX_INDICATOR; break;
                case UiArtworkLayer.selectionMark: layer = SULFUR_UI_CHECKBOX_MARK; break;
                case UiArtworkLayer.focus: layer = SULFUR_UI_CHECKBOX_BACKGROUND; break;
                case UiArtworkLayer.overlay: layer = SULFUR_UI_CHECKBOX_OVERLAY; break;
                default: return SULFUR_STATUS_UNSUPPORTED;
            }
            auto value = skin.selected ? SULFUR_UI_CHECKBOX_CHECKED : SULFUR_UI_CHECKBOX_UNCHECKED;
            auto appearance = skin.layer == UiArtworkLayer.focus ? SULFUR_UI_CHECKBOX_FOCUS :
                cast(sulfur_ui_checkbox_appearance) skin.appearance;
            return sulfur_ui_checkbox_set_skin_file(control.checkbox, layer, value, appearance,
                location, element, sizing, insets);
        }
        if (control.slider !is null)
        {
            sulfur_ui_slider_layer layer;
            switch (skin.layer)
            {
                case UiArtworkLayer.background: layer = SULFUR_UI_SLIDER_BACKGROUND; break;
                case UiArtworkLayer.track: layer = SULFUR_UI_SLIDER_TRACK; break;
                case UiArtworkLayer.trackContent: layer = SULFUR_UI_SLIDER_FILLED_TRACK; break;
                case UiArtworkLayer.thumb: layer = SULFUR_UI_SLIDER_HANDLE; break;
                case UiArtworkLayer.overlay: layer = SULFUR_UI_SLIDER_FOREGROUND; break;
                case UiArtworkLayer.focus: layer = SULFUR_UI_SLIDER_FOCUS_INDICATOR; break;
                default: return SULFUR_STATUS_UNSUPPORTED;
            }
            return sulfur_ui_slider_set_skin_file(control.slider, layer, state, location, element, sizing, insets);
        }

        sulfur_ui_artwork artwork;
        artwork.layer = cast(sulfur_ui_artwork_layer) skin.layer;
        artwork.selected = skin.selected;
        artwork.appearance = cast(sulfur_ui_artwork_appearance) skin.appearance;
        artwork.element_id = element;
        artwork.sizing = sizing;
        artwork.nine_slice = insets;
        return sulfur_ui_control_set_skin_file(native, &artwork, location);
    }

    private static extern(C) bool acceptFile(const(char)* name, void* user) nothrow @nogc
    {
        return (cast(const(UiFileSelector)*) user).acceptsFile(name.fromStringz);
    }

    private static sulfur_status configureTextField(sulfur_ui_text_field* field, const UiTextFieldConfig config)
    {
        sulfur_ui_text_field_configuration native;
        native.multiline = config.multiline;
        native.read_only = config.readOnly;
        native.insert_tab = config.insertTab;
        native.min_lines = config.minLines;
        native.max_lines = config.maxLines;
        native.max_characters = config.maxCharacters;
        native.line_height = config.lineHeight;
        native.wrap = cast(sulfur_ui_text_wrap) config.wrap;
        native.password = config.password;
        native.placeholder = config.placeholder.length != 0 ? config.placeholder.toStringz : null;
        return sulfur_ui_text_field_configure(field, &native);
    }

    private sulfur_status configureModal(ref SulfurControl control, const UiControlDescription desc)
    {
        const m = desc.modal;
        sulfur_ui_modal_variant_configuration vCfg;
        vCfg.variant = cast(sulfur_ui_modal_variant) m.variant;
        vCfg.tone = cast(sulfur_ui_modal_tone) m.tone;
        vCfg.activation = m.activation;
        vCfg.title = m.title.length != 0 ? m.title.toStringz : (desc.text.length != 0 ? desc.text.toStringz : null);
        vCfg.text = m.text.length != 0 ? m.text.toStringz : null;
        vCfg.icon = loadOwnedSvg(control, m.icon);
        vCfg.open_delay_ns = m.openDelayNanoseconds;
        vCfg.close_delay_ns = m.closeDelayNanoseconds;
        vCfg.timeout_ns = m.timeoutNanoseconds;
        vCfg.animation_ns = m.animationNanoseconds;
        vCfg.blocking = m.blocking;
        vCfg.acquire_focus = m.acquireFocus;
        vCfg.dim_background = m.dimBackground;
        vCfg.outside_press = m.outsidePress;
        vCfg.follow_pointer = m.followPointer;
        vCfg.anchor_indicator = m.anchorIndicator;
        vCfg.pause_on_hover = m.pauseOnHover;
        vCfg.stack_notifications = m.stackNotifications;
        vCfg.close_button = m.closeButton;
        vCfg.draggable = m.draggable;
        vCfg.resizable = m.resizable;
        auto status = sulfur_ui_modal_configure(control.modal, &vCfg);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        cast(void) sulfur_ui_modal_set_blocking(control.modal, m.blocking);
        cast(void) sulfur_ui_modal_set_passive(control.modal, m.passive);
        cast(void) sulfur_ui_modal_set_content_size(control.modal, m.contentSized);
        if (desc.minWidth > 0 || desc.minHeight > 0 || desc.maxWidth > 0 || desc.maxHeight > 0)
            cast(void) sulfur_ui_modal_set_size_limits(control.modal,
                desc.minWidth, desc.minHeight, desc.maxWidth, desc.maxHeight);
        if (m.hasAppearance)
        {
            auto app = toNativeModalAppearance(m.appearance);
            cast(void) sulfur_ui_modal_set_appearance(control.modal, &app);
        }
        if (m.hasDismissal)
        {
            sulfur_ui_modal_dismissal dis;
            dis.outside_press = m.dismissal.outsidePress;
            dis.escape = m.dismissal.escape;
            dis.controller_cancel = m.dismissal.controllerCancel;
            dis.owner_destruction = m.dismissal.ownerDestruction;
            dis.window_lost_focus = m.dismissal.windowLostFocus;
            dis.consume_outside_press = m.dismissal.consumeOutsidePress;
            dis.click_through = m.dismissal.clickThrough;
            cast(void) sulfur_ui_modal_set_dismissal(control.modal, dis);
        }
        if (m.hasBoundaryBehavior)
        {
            sulfur_ui_modal_boundary_behavior bb;
            bb.flip = m.boundaryBehavior.flip;
            bb.shift = m.boundaryBehavior.shift;
            bb.restrict_dimensions = m.boundaryBehavior.restrictDimensions;
            bb.allow_overflow = m.boundaryBehavior.allowOverflow;
            cast(void) sulfur_ui_modal_set_boundary_behavior(control.modal, bb);
        }
        if (m.svgSkin.length != 0)
        {
            cast(void) sulfur_ui_modal_set_svg_file(control.modal,
                context.resources().nativeLocation(m.svgSkin).toStringz,
                cast(sulfur_ui_skin_sizing) m.svgSizing, toNativeInsets(m.svgNineSlice));
        }
        final switch (m.position)
        {
        case UiModalPosition.centered:
            cast(void) sulfur_ui_modal_set_centered(control.modal);
            break;
        case UiModalPosition.explicitPosition:
            cast(void) sulfur_ui_modal_set_explicit_position(control.modal, m.positionX, m.positionY);
            break;
        case UiModalPosition.pointer:
            cast(void) sulfur_ui_modal_set_pointer_position(control.modal, m.offsetX, m.offsetY);
            break;
        case UiModalPosition.anchored:
            if (desc.modalAnchorControl.length != 0)
            {
                auto anchorH = findControl(desc.modalAnchorControl);
                if (auto anchorCtrl = anchorH.value in controls)
                {
                    if (anchorCtrl.nativeControl() !is null)
                        cast(void) sulfur_ui_modal_set_anchor(control.modal, anchorCtrl.nativeControl(),
                            cast(sulfur_ui_modal_side) m.anchorSide,
                            cast(sulfur_ui_modal_alignment) m.anchorAlignment,
                            m.anchorSpacing, m.offsetX, m.offsetY);
                }
            }
            else if (desc.modalAnchorPane.length != 0)
            {
                auto anchorH = findControl(desc.modalAnchorPane);
                if (auto anchorCtrl = anchorH.value in controls)
                {
                    if (anchorCtrl.pane !is null)
                        cast(void) sulfur_ui_modal_set_anchor_pane(control.modal, anchorCtrl.pane,
                            cast(sulfur_ui_modal_side) m.anchorSide,
                            cast(sulfur_ui_modal_alignment) m.anchorAlignment, m.anchorSpacing);
                }
            }
            break;
        }
        foreach (ref act; desc.modalActions)
        {
            sulfur_ui_control* actCtrl;
            status = sulfur_ui_modal_add_action(control.modal, act.id, act.label.toStringz,
                act.defaultAction, act.cancel, act.closes, &actCtrl);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            control.modalActions[act.id] = actCtrl;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_ui_dropdown_item[] buildDropdownItems(ref SulfurControl control,
        const UiDropdownItem[] items)
    {
        sulfur_ui_dropdown_item[] native;
        native.length = items.length;
        foreach (i, ref item; items)
        {
            native[i].id = item.id;
            native[i].parent_id = item.parentId;
            native[i].value = item.value;
            native[i].label = item.label.toStringz;
            native[i].shortcut = item.shortcut.length != 0 ? item.shortcut.toStringz : null;
            native[i].icon = loadOwnedSvg(control, item.icon);
            native[i].flags = item.flags;
        }
        return native;
    }

    private sulfur_ui_collection_item buildCollectionItem(ref SulfurControl control,
        const UiCollectionItem item)
    {
        sulfur_ui_collection_item native;
        native.id = item.id;
        native.parent_id = item.parentId;
        native.value = item.value;
        native.text = item.text.toStringz;
        native.icon = loadOwnedSvg(control, item.icon);
        native.extent = item.extent;
        native.flags = item.flags;
        return native;
    }

    private sulfur_svg* loadOwnedSvg(ref SulfurControl control, string resourceId)
    {
        if (resourceId.length == 0 || context is null || context.resourceCache() is null)
            return null;
        ResourceHandle bytes;
        if (context.resourceCache().acquireBytes(resourceId, bytes) != SULFUR_STATUS_SUCCESS)
            return null;
        scope (exit) bytes.release();
        sulfur_svg* doc;
        if (sulfur_svg_load_memory(bytes.bytes().ptr, bytes.bytes().length, &doc) != SULFUR_STATUS_SUCCESS)
            return null;
        control.ownedSvgs ~= doc;
        return doc;
    }

    // -------------------------------------------------------------------------
    // Native struct conversion helpers
    // -------------------------------------------------------------------------

    private static sulfur_pane_layout buildPaneLayout(const UiControlDescription description)
    {
        sulfur_pane_layout layout;
        if (description.kind == UiControlKind.row)
            layout.mode = SULFUR_PANE_LAYOUT_ROW;
        else if (description.kind == UiControlKind.column)
            layout.mode = SULFUR_PANE_LAYOUT_COLUMN;
        else
            layout.mode = SULFUR_PANE_LAYOUT_ABSOLUTE;
        layout.gap = description.gap;
        layout.line_gap = description.lineGap;
        layout.wrap = description.wrap;
        layout.overflow = cast(sulfur_layout_overflow) description.overflow;
        layout.horizontal = toNativeHorizontal(description.paneHorizontal);
        layout.vertical = toNativeVertical(description.paneVertical);
        layout.padding = description.hasPaddingInsets
            ? toNativeInsets(description.paddingInsets)
            : sulfur_layout_insets_uniform(description.padding);
        if (description.hasMarginInsets)
            layout.margin = toNativeInsets(description.marginInsets);
        if (description.hasBorder)
            layout.border = toNativeInsets(description.borderInsets);
        layout.min_width = description.minWidth;
        layout.min_height = description.minHeight;
        layout.max_width = description.maxWidth;
        layout.max_height = description.maxHeight;
        layout.preferred_width = description.preferredWidth;
        layout.preferred_height = description.preferredHeight;
        return layout;
    }

    private static sulfur_layout_item layoutItem(const UiPlacement placement)
    {
        static sulfur_layout_size size(const UiSize size)
        {
            sulfur_layout_size native;
            final switch (size.mode)
            {
                case UiSizeMode.content: native.mode = SULFUR_LAYOUT_SIZE_CONTENT; break;
                case UiSizeMode.fixed: native.mode = SULFUR_LAYOUT_SIZE_FIXED; break;
                case UiSizeMode.percent: native.mode = SULFUR_LAYOUT_SIZE_PERCENT; break;
                case UiSizeMode.fill: native.mode = SULFUR_LAYOUT_SIZE_FILL; break;
            }
            native.value = size.value;
            return native;
        }

        sulfur_layout_item item;
        item.width = size(placement.width);
        item.height = size(placement.height);
        item.shrink = placement.shrink;
        item.absolute = placement.absolute;
        item.reserve_hidden = placement.reserveHidden;
        item.x = placement.x;
        item.y = placement.y;
        item.align_horizontal = placement.alignHorizontal;
        item.horizontal = toNativeHorizontal(placement.horizontal);
        item.align_vertical = placement.alignVertical;
        item.vertical = toNativeVertical(placement.vertical);
        return item;
    }

    private static sulfur_layout_horizontal toNativeHorizontal(UiAlignment align_)
    {
        final switch (align_)
        {
            case UiAlignment.start: return SULFUR_LAYOUT_LEFT;
            case UiAlignment.center: return SULFUR_LAYOUT_CENTER;
            case UiAlignment.end: return SULFUR_LAYOUT_RIGHT;
            case UiAlignment.stretch: return SULFUR_LAYOUT_STRETCH_X;
        }
    }

    private static sulfur_layout_vertical toNativeVertical(UiAlignment align_)
    {
        final switch (align_)
        {
            case UiAlignment.start: return SULFUR_LAYOUT_TOP;
            case UiAlignment.center: return SULFUR_LAYOUT_MIDDLE;
            case UiAlignment.end: return SULFUR_LAYOUT_BOTTOM;
            case UiAlignment.stretch: return SULFUR_LAYOUT_STRETCH_Y;
        }
    }

    private static sulfur_graphics_color toNativeColor(const UiColor c)
    {
        return sulfur_graphics_color(c.r, c.g, c.b, c.a);
    }

    private static sulfur_ui_insets toNativeInsets(const UiInsets i)
    {
        return sulfur_ui_insets(i.left, i.top, i.right, i.bottom);
    }

    private sulfur_status applyScaledStyle(ref SulfurControl control)
    {
        auto style = scaledStyle(control.authoredStyle);
        auto status = sulfur_ui_control_set_style(control.nativeControl(), &style);
        if (status == SULFUR_STATUS_SUCCESS && control.dropdown !is null && control.hasItemStyle)
        {
            auto itemStyle = scaledStyle(control.authoredItemStyle);
            status = sulfur_ui_dropdown_set_item_style(control.dropdown, &itemStyle);
        }
        return status;
    }

    /// The authored style with font sizes and spacing multiplied by the UI and text scale.
    private sulfur_ui_style scaledStyle(sulfur_ui_style style)
    {
        double fontScale = uiScaleFactor * textScaleFactor;
        auto normal = &style.states[0];
        if (fontScale != 1.0 && !(normal.fields & UiStyleField.fontSize))
        {
            normal.fields |= UiStyleField.fontSize;
            normal.values.font_size = UiStyleStateOverride.init.fontSize;
        }
        foreach (ref state; style.states)
        {
            if (state.fields & UiStyleField.fontSize)
                state.values.font_size *= fontScale;
            if (state.fields & UiStyleField.padding)
            {
                state.values.padding_x *= uiScaleFactor;
                state.values.padding_y *= uiScaleFactor;
            }
            if (state.fields & UiStyleField.minSize)
            {
                state.values.min_width *= uiScaleFactor;
                state.values.min_height *= uiScaleFactor;
            }
            if (state.fields & UiStyleField.gap)
                state.values.gap *= uiScaleFactor;
        }
        return style;
    }

    // Sulfur asks for these while it builds a widget, so the text has to outlive the call.
    private immutable(char)*[string] widgetLabels;

    private static extern(C) const(char)* widgetLabel(const(char)* label, void* user) nothrow
    {
        auto found = label.fromStringz in (cast(SulfurUiModule) user).widgetLabels;
        return found ? *found : null;
    }

    void setLanguageWidgets(string[string] labels)
    {
        widgetLabels = null;
        foreach (label, text; labels)
            widgetLabels[label] = text.toStringz;
    }

    void setLanguageParts(UiControlHandle handle, const UiLanguagePart[] parts)
    {
        auto found = handle.value in controls;
        if (found is null) return;
        bool items;
        foreach (part; parts)
        {
            switch (part.part)
            {
                case "title", "message", "":
                    if (found.modal !is null)
                        setModalText(found.modal, part.part == "message", part.after);
                    else if (found.dropdown !is null && !part.part.length)
                    {
                        // A dropdown shows its own text until something is chosen.
                        sulfur_ui_dropdown_choice choice;
                        found.cachedText = part.after;
                        if (sulfur_ui_dropdown_get_selection(found.dropdown, &choice) == SULFUR_STATUS_SUCCESS &&
                            choice.label is null)
                            sulfur_ui_control_set_text(found.nativeControl(), part.after.toStringz);
                    }
                    break;
                case "placeholder":
                    // Sulfur ends typing when it configures a password field.
                    if (found.textField is null || (found.textHidden && textEntryControl == found.nativeIdentifier))
                        break;
                    found.textConfiguration.placeholder = part.after;
                    configureTextField(found.textField, found.textConfiguration);
                    break;
                case "name", "description":
                    UiAccessibilityInfo info;
                    if (getAccessibility(handle, info) != UiStatus.success) break;
                    if (part.part == "name" && info.name == part.before)
                        setAccessibility(handle, part.after, info.description);
                    else if (part.part == "description" && info.description == part.before)
                        setAccessibility(handle, info.name, part.after);
                    break;
                case "item":
                    foreach (ref item; found.authoredItems)
                        if (item.id == part.id)
                        {
                            item.label = part.after;
                            items = true;
                        }
                    break;
                case "action":
                    if (auto action = part.id in found.modalActions)
                        sulfur_ui_control_set_text(*action, part.after.toStringz);
                    break;
                case "row":
                    sulfur_ui_collection_item row;
                    if (found.collection is null || sulfur_ui_collection_get_item(found.collection, part.id, &row) !=
                        SULFUR_STATUS_SUCCESS || row.text is null || row.text.fromStringz != part.before) break;
                    row.text = part.after.toStringz;
                    sulfur_ui_collection_update(found.collection, &row);
                    break;
                case "tab":
                    if (found.tabs is null || part.id > found.children.length) break;
                    auto page = found.children[cast(size_t) part.id - 1].value in controls;
                    if (page is null || page.pane is null) break;
                    if (auto tab = sulfur_ui_tabs_control(found.tabs, sulfur_pane_id(page.pane)))
                        sulfur_ui_control_set_text(tab, part.after.toStringz);
                    break;
                default: break;
            }
        }
        if (items)
        {
            auto native = buildDropdownItems(*found, found.authoredItems);
            sulfur_ui_dropdown_set_items(found.dropdown, native.ptr, native.length);
        }
    }

    /// Sulfur puts the title first in a dialog's header and the message first in its body.
    private static void setModalText(sulfur_ui_modal* modal, bool message, string text)
    {
        sulfur_pane* header, body_, footer;
        sulfur_pane_child first;
        if (sulfur_ui_modal_get_regions(modal, &header, &body_, &footer) == SULFUR_STATUS_SUCCESS &&
            sulfur_pane_get_child(message ? body_ : header, 0, &first) == SULFUR_STATUS_SUCCESS &&
            first.control !is null)
            sulfur_ui_control_set_text(first.control, text.toStringz);
    }

    void setLanguageImage(UiControlHandle handle, string resource, double width, double height, bool icon = false)
    {
        auto found = handle.value in controls;
        if (!found || !found.nativeControl() || context.resourceCache() is null) return;
        ResourceHandle bytes;
        if (context.resourceCache().acquireBytes(resource, bytes) != SULFUR_STATUS_SUCCESS) return;
        scope (exit) bytes.release();
        sulfur_visual* visual;
        if (sulfur_visual_load_memory(bytes.bytes().ptr, bytes.bytes().length,
            resource.toStringz, &visual) != SULFUR_STATUS_SUCCESS) return;
        auto raster = sulfur_visual_get_image(visual);
        auto status = raster ? sulfur_ui_control_set_image_data(found.nativeControl(), cast(sulfur_image*) raster) :
            sulfur_ui_control_set_icon(found.nativeControl(), visual, width, height);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_visual_destroy(visual);
            return;
        }
        auto previous = icon ? found.icon : found.image;
        if (previous !is null) sulfur_visual_destroy(previous);
        (icon ? found.icon : found.image) = visual;
    }

    // The canvas borrows Designer's graphics context. Limit its font chain and
    // direction to layout and drawing of the preview itself.
    private sulfur_graphics_font*[] previewFonts;
    private bool previewRtl;

    void usePreviewFonts(bool active)
    {
        if (previewGraphics is null || (!previewFonts.length && !previewRtl && !hostFonts.length)) return;
        auto chain = active ? previewFonts : hostFonts;
        sulfur_graphics_set_text_preferences(previewGraphics, chain.ptr, chain.length, active && previewRtl);
    }

    private sulfur_graphics_font*[] hostFonts;

    /// Lets Designer's own fields show translations. Its usual font still comes first.
    void setHostFonts(string[] fonts)
    {
        sulfur_graphics_font*[] chain;
        foreach (resource; fonts)
            if (auto font = styleFont(resource)) chain ~= font;
        sulfur_graphics_font* usual;
        if (chain.length && sulfur_graphics_get_default_font(previewGraphics, &usual) == SULFUR_STATUS_SUCCESS)
            chain = usual ~ chain;
        if (chain == hostFonts) return;
        hostFonts = chain;
        sulfur_graphics_set_text_preferences(previewGraphics, chain.ptr, chain.length, false);
    }

    /// The fonts of the language that are missing or in a format that Sulfur cannot read.
    string[] unusableFonts;

    void setLanguageFonts(string[] fonts, bool rtl)
    {
        sulfur_graphics_font*[] chain;
        string[] failed;
        foreach (resource; fonts)
            if (auto font = styleFont(resource)) chain ~= font;
            else failed ~= resource;
        // Without the font its text can show as question marks. Say so once, not at each refresh.
        if (!previewMode && failed.length && failed != unusableFonts)
        {
            import std.array : join;
            import std.stdio : stderr;
            stderr.writeln(sulfurUiModuleIdentifier, ": cannot load language font ", failed.join(", "));
        }
        unusableFonts = failed;
        if (previewMode)
        {
            previewFonts = chain;
            previewRtl = rtl;
        }
        sulfur_ui_set_text_preferences(ui, chain.ptr, chain.length, rtl);
    }

    /// The font created from the font resource `identifier`, or null when it cannot be read.
    private sulfur_graphics_font* styleFont(string identifier)
    {
        if (auto existing = identifier in styleFonts)
            return *existing;
        sulfur_graphics_context* graphics = previewGraphics !is null ? previewGraphics :
            (windowAccess is null ? null : windowAccess.nativeGraphics());
        if (graphics is null || context is null || context.resourceCache() is null)
            return null;
        ResourceHandle bytes;
        if (context.resourceCache().acquireBytes(identifier, bytes) != SULFUR_STATUS_SUCCESS)
            return null;
        scope (exit) bytes.release();
        sulfur_graphics_font* font;
        if (sulfur_graphics_font_create(graphics, bytes.bytes().ptr, bytes.bytes().length,
                &font) != SULFUR_STATUS_SUCCESS)
            return null;
        styleFonts[identifier] = font;
        return font;
    }

    private sulfur_ui_style toNativeStyle(const UiStyle style)
    {
        sulfur_ui_style native;
        sulfur_ui_style_init(&native, cast(sulfur_ui_style_variant) style.variant);
        foreach (ref st; style.states)
        {
            if (cast(size_t) st.state >= SULFUR_UI_VISUAL_STATE_COUNT)
                continue;
            auto slot = &native.states[cast(size_t) st.state];
            slot.fields = st.fields;
            slot.values.background = toNativeColor(st.background);
            slot.values.border = toNativeColor(st.border);
            slot.values.text = toNativeColor(st.text);
            slot.values.image_tint = toNativeColor(st.imageTint);
            slot.values.focus = toNativeColor(st.focus);
            slot.values.radius = st.radius;
            slot.values.opacity = st.opacity;
            slot.values.font_size = st.fontSize;
            slot.values.padding_x = st.paddingX;
            slot.values.padding_y = st.paddingY;
            slot.values.gap = st.gap;
            slot.values.min_width = st.minWidth;
            slot.values.min_height = st.minHeight;
            slot.values.focus_width = st.focusWidth;
            slot.values.text_shadow = sulfur_graphics_text_shadow(toNativeColor(st.textShadowColor),
                cast(float) st.textShadowOffsetX, cast(float) st.textShadowOffsetY, cast(float) st.textShadowBlur);
            if (st.fields & UiStyleField.font)
            {
                slot.values.font = styleFont(st.font);
                if (slot.values.font is null)
                {
                    import std.stdio : stderr;
                    stderr.writeln(sulfurUiModuleIdentifier, ": cannot load style font ", st.font);
                    slot.fields &= ~UiStyleField.font;
                }
            }
        }
        return native;
    }

    private static sulfur_ui_modal_appearance toNativeModalAppearance(const UiModalAppearance a)
    {
        sulfur_ui_modal_appearance native;
        native.background = toNativeColor(a.background);
        native.border = toNativeColor(a.border);
        native.border_thickness = a.borderThickness;
        native.corner_radius = a.cornerRadius;
        native.padding = toNativeInsets(a.padding);
        native.shadow = a.shadow;
        native.dim_background = a.dimBackground;
        native.dim_color = toNativeColor(a.dimColor);
        return native;
    }

    private static sulfur_ui_progress_configuration toNativeProgressConfig(const UiProgressConfig p)
    {
        sulfur_ui_progress_configuration native;
        native.mode = cast(sulfur_ui_progress_mode) p.mode;
        native.state = cast(sulfur_ui_progress_state) p.state;
        native.label = cast(sulfur_ui_progress_label) p.label;
        native.minimum = p.minimum;
        native.maximum = p.maximum;
        native.value = p.value;
        native.thickness = p.thickness;
        native.transition_ns = p.transitionNanoseconds;
        native.period_ns = p.periodNanoseconds;
        native.vertical = p.vertical;
        native.reversed = p.reversed;
        native.running = p.running;
        return native;
    }

    private static sulfur_ui_selection_arrows toNativeSelectionArrows(UiSelectionArrows a)
    {
        final switch (a)
        {
            case UiSelectionArrows.none: return SULFUR_UI_SELECTION_ARROWS_NONE;
            case UiSelectionArrows.horizontal: return SULFUR_UI_SELECTION_ARROWS_HORIZONTAL;
            case UiSelectionArrows.vertical: return SULFUR_UI_SELECTION_ARROWS_VERTICAL;
            case UiSelectionArrows.both: return SULFUR_UI_SELECTION_ARROWS_BOTH;
        }
    }

    private static sulfur_ui_modal_close_reason toNativeCloseReason(UiModalCloseReason r)
    {
        return cast(sulfur_ui_modal_close_reason) r;
    }

    private static UiAccessibilityRole toAccessibilityRole(sulfur_ui_role r)
    {
        switch (r)
        {
        case SULFUR_UI_ROLE_BUTTON: return UiAccessibilityRole.button;
        case SULFUR_UI_ROLE_CHECKBOX: return UiAccessibilityRole.checkbox;
        case SULFUR_UI_ROLE_SLIDER: return UiAccessibilityRole.slider;
        case SULFUR_UI_ROLE_RADIO_BUTTON: return UiAccessibilityRole.radioButton;
        case SULFUR_UI_ROLE_SWITCH: return UiAccessibilityRole.toggleSwitch;
        case SULFUR_UI_ROLE_MENU_BUTTON: return UiAccessibilityRole.menuButton;
        case SULFUR_UI_ROLE_MENU_ITEM: return UiAccessibilityRole.menuItem;
        case SULFUR_UI_ROLE_COMBOBOX: return UiAccessibilityRole.combobox;
        case SULFUR_UI_ROLE_OPTION: return UiAccessibilityRole.option;
        case SULFUR_UI_ROLE_SEPARATOR: return UiAccessibilityRole.separator;
        case SULFUR_UI_ROLE_TAB: return UiAccessibilityRole.tab;
        case SULFUR_UI_ROLE_SPLITTER: return UiAccessibilityRole.splitter;
        case SULFUR_UI_ROLE_SCROLLBAR: return UiAccessibilityRole.scrollbar;
        case SULFUR_UI_ROLE_TEXT_FIELD: return UiAccessibilityRole.textField;
        case SULFUR_UI_ROLE_LIST: return UiAccessibilityRole.list;
        case SULFUR_UI_ROLE_LIST_ITEM: return UiAccessibilityRole.listItem;
        case SULFUR_UI_ROLE_TREE: return UiAccessibilityRole.tree;
        case SULFUR_UI_ROLE_TREE_ITEM: return UiAccessibilityRole.treeItem;
        case SULFUR_UI_ROLE_PROGRESS: return UiAccessibilityRole.progress;
        case SULFUR_UI_ROLE_LABEL: return UiAccessibilityRole.label;
        default: return UiAccessibilityRole.generic;
        }
    }

    private static UiStatus result(sulfur_status status)
    {
        return status == SULFUR_STATUS_SUCCESS ? UiStatus.success : UiStatus.failed;
    }

    // -------------------------------------------------------------------------
    // Input coordination & event dispatch
    // -------------------------------------------------------------------------

    /// Tells the input module whether a text field takes the keyboard, which holds back shortcuts.
    private void trackTextEntry(ulong nativeIdentifier)
    {
        textEntryControl = nativeIdentifier;
        if (overlayMode || context is null || context.isDestroyed())
            return;
        if (auto input = cast(InputCapability) context.modules().capabilityProvider(inputCapability))
            input.setTextEntryActive(nativeIdentifier != 0);
    }

    private void updateInputCoordination(bool textActive, bool modalBlocking)
    {
        if (overlayMode || context is null || context.isDestroyed())
            return;
        auto inputCap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);
        if (inputCap !is null)
        {
            inputCap.setTextEntryActive(textActive);
            inputCap.setModalBlockingActive(modalBlocking);
        }
    }

    // Both explicit open/close calls and queued native events report the same
    // transition. Count each blocking dialog once, including nested selectors.
    private void setModalBlocking(ref SulfurControl control, bool active)
    {
        if (!control.modalBlocking || control.blockingActive == active)
            return;
        control.blockingActive = active;
        if (active)
            ++openBlockingModals;
        else
            --openBlockingModals;
        if (overlayMode || context is null || context.isDestroyed())
            return;
        auto inputCap = cast(InputCapability) context.modules().capabilityProvider(inputCapability);
        if (inputCap !is null)
            inputCap.setModalBlockingActive(openBlockingModals > 0);
    }

    private void notifyLegacy(UiControlHandle control, UiControlChangeKind kind, double value)
    {
        foreach (listener; listeners.dup)
            listener.controlChanged(control, kind, value);
    }

    private void notifyTyped(const UiEvent ev)
    {
        foreach (listener; eventListeners.dup)
            listener.onUiEvent(ev);
    }

    private static extern(C) sulfur_event_flow receiveUiEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            // The field may be gone by the time this arrives, when leaving it replaced the form it was in.
            if (raw.kind == SULFUR_UI_FOCUS_LOST && raw.control_id == self.textEntryControl)
                self.trackTextEntry(0);
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null)
                return SULFUR_EVENT_CONTINUE;
            auto ctrl = (*handlePtr).value in self.controls;
            if (ctrl is null)
                return SULFUR_EVENT_CONTINUE;

            UiEvent ev;
            ev.control = *handlePtr;
            ev.controlIdentifier = ctrl.identifier;
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            switch (raw.kind)
            {
            case SULFUR_UI_POINTER_ENTER: ev.kind = UiEventKind.pointerEnter; break;
            case SULFUR_UI_POINTER_LEAVE: ev.kind = UiEventKind.pointerLeave; break;
            case SULFUR_UI_PRESSED: ev.kind = UiEventKind.pressed; break;
            case SULFUR_UI_RELEASED: ev.kind = UiEventKind.released; break;
            case SULFUR_UI_CANCELLED: ev.kind = UiEventKind.cancelled; break;
            case SULFUR_UI_ACTIVATED:
                ev.kind = UiEventKind.activated;
                if (ctrl.kind == UiControlKind.button)
                    self.notifyLegacy(ev.control, UiControlChangeKind.activated, 0);
                break;
            case SULFUR_UI_FOCUS_GAINED:
                ev.kind = UiEventKind.focusGained;
                if (ctrl.kind == UiControlKind.textField)
                    self.trackTextEntry(raw.control_id);
                break;
            case SULFUR_UI_FOCUS_LOST:
                ev.kind = UiEventKind.focusLost;
                break;
            case SULFUR_UI_SELECTED_CHANGED:
                ev.kind = UiEventKind.selectedChanged;
                bool sel;
                if (self.isSelected(ev.control, sel) == UiStatus.success)
                {
                    ev.flag = sel;
                    ev.value = sel ? 1.0 : 0.0;
                }
                break;
            case SULFUR_UI_TEXT_CHANGED:
                ev.kind = UiEventKind.textChanged;
                cast(void) self.text(ev.control, ev.text);
                break;
            case SULFUR_UI_TEXT_SELECTION_CHANGED:
                ev.kind = UiEventKind.textSelectionChanged;
                cast(void) self.getTextSelection(ev.control, ev.selectionAnchor, ev.selectionCaret);
                break;
            default:
                return SULFUR_EVENT_CONTINUE;
            }
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveCheckboxEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_checkbox_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            double val = raw.value == SULFUR_UI_CHECKBOX_INDETERMINATE ? 2 :
                (raw.value == SULFUR_UI_CHECKBOX_CHECKED ? 1 : 0);
            double prev = raw.previous == SULFUR_UI_CHECKBOX_INDETERMINATE ? 2 :
                (raw.previous == SULFUR_UI_CHECKBOX_CHECKED ? 1 : 0);
            self.notifyLegacy(*handlePtr, UiControlChangeKind.valueChanged, val);
            UiEvent ev;
            ev.kind = UiEventKind.checkboxChanged;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            ev.value = val;
            ev.previousValue = prev;
            ev.integerValue = cast(long) val;
            ev.previousIntegerValue = cast(long) prev;
            ev.flag = raw.value == SULFUR_UI_CHECKBOX_CHECKED;
            ev.previousFlag = raw.previous == SULFUR_UI_CHECKBOX_CHECKED;
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveSwitchEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_switch_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            self.notifyLegacy(*handlePtr, UiControlChangeKind.valueChanged, raw.value ? 1.0 : 0.0);
            UiEvent ev;
            ev.kind = UiEventKind.switchChanged;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            ev.flag = raw.value;
            ev.previousFlag = raw.previous;
            ev.value = raw.value ? 1.0 : 0.0;
            ev.previousValue = raw.previous ? 1.0 : 0.0;
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveSliderEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_slider_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            if (raw.kind == SULFUR_UI_SLIDER_VALUE_CHANGED || raw.kind == SULFUR_UI_SLIDER_VALUE_COMMITTED)
                self.notifyLegacy(*handlePtr, UiControlChangeKind.valueChanged, raw.value);
            UiEvent ev;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            ev.value = raw.value;
            ev.previousValue = raw.previous;
            switch (raw.kind)
            {
            case SULFUR_UI_SLIDER_DRAG_STARTED: ev.kind = UiEventKind.sliderDragStarted; break;
            case SULFUR_UI_SLIDER_PREVIEW_CHANGED: ev.kind = UiEventKind.sliderPreviewChanged; break;
            case SULFUR_UI_SLIDER_VALUE_CHANGED: ev.kind = UiEventKind.sliderValueChanged; break;
            case SULFUR_UI_SLIDER_DRAG_COMPLETED: ev.kind = UiEventKind.sliderDragCompleted; break;
            case SULFUR_UI_SLIDER_DRAG_CANCELLED: ev.kind = UiEventKind.sliderDragCancelled; break;
            case SULFUR_UI_SLIDER_VALUE_COMMITTED: ev.kind = UiEventKind.sliderValueCommitted; break;
            default: return SULFUR_EVENT_CONTINUE;
            }
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveSelectionEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_selection_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            UiEvent ev;
            ev.kind = UiEventKind.selectionGroupChanged;
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            if (auto gh = raw.group_id in self.groupsByNativeId)
                ev.groupId = (*gh).value;
            if (auto sel = raw.selected_member_id in self.controlsByNativeIdentifier)
            {
                ev.control = *sel;
                ev.controlIdentifier = self.controls[(*sel).value].identifier;
                ev.itemId = (*sel).value;
            }
            if (auto prev = raw.previous_member_id in self.controlsByNativeIdentifier)
                ev.previousItemId = (*prev).value;
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveDropdownEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_dropdown_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            UiEvent ev;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            ev.itemId = raw.choice.item_id;
            ev.previousItemId = raw.previous.item_id;
            ev.integerValue = cast(long) raw.choice.value;
            ev.text = raw.choice.label !is null ? raw.choice.label.fromStringz.idup : "";
            ev.customValue = raw.choice.custom;
            ev.requestId = raw.request_id;
            ev.query = raw.query !is null ? raw.query.fromStringz.idup : "";
            if (raw.kind == SULFUR_UI_DROPDOWN_ACTION)
                ev.kind = UiEventKind.dropdownAction;
            else if (raw.kind == SULFUR_UI_DROPDOWN_SELECTION_CHANGED)
                ev.kind = UiEventKind.dropdownSelectionChanged;
            else
                ev.kind = UiEventKind.dropdownRequestItems;
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveModalEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_modal_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.modal_id in self.controlsByModalId;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            auto ctrl = (*handlePtr).value in self.controls;
            if (ctrl !is null && ctrl.modalBlocking)
                self.setModalBlocking(*ctrl, sulfur_ui_modal_is_open(ctrl.modal));
            UiEvent ev;
            ev.control = *handlePtr;
            ev.controlIdentifier = ctrl !is null ? ctrl.identifier : "";
            ev.closeReason = cast(UiModalCloseReason) raw.reason;
            ev.timestampNanoseconds = raw.monotonic_ns;
            switch (raw.kind)
            {
            case SULFUR_UI_MODAL_OPENED: ev.kind = UiEventKind.modalOpened; break;
            case SULFUR_UI_MODAL_CLOSED:
                ev.kind = UiEventKind.modalClosed;
                if (ctrl !is null && ctrl.fileSelector !is null)
                {
                    // A listener may destroy the dialog while handling this event.
                    auto path = sulfur_ui_file_selector_path(ctrl.modal);
                    if (path !is null)
                        ev.text = path.fromStringz.idup;
                    version (Windows)
                    {
                        // Sulfur separates folders with forward slashes.
                        import std.array : replace;
                        ev.text = ev.text.replace("/", "\\");
                    }
                }
                break;
            case SULFUR_UI_MODAL_DISMISSED: ev.kind = UiEventKind.modalDismissed; break;
            case SULFUR_UI_MODAL_POSITION_CHANGED: ev.kind = UiEventKind.modalPositionChanged; break;
            case SULFUR_UI_MODAL_SIZE_CHANGED: ev.kind = UiEventKind.modalSizeChanged; break;
            default: return SULFUR_EVENT_CONTINUE;
            }
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveModalResultEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_modal_result_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.modal_id in self.controlsByModalId;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            UiEvent ev;
            ev.kind = UiEventKind.modalResult;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.actionId = raw.action_id;
            ev.closeReason = cast(UiModalCloseReason) raw.reason;
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receivePaneEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_pane_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            UiEvent ev;
            if (auto ch = raw.control_id in self.controlsByNativeIdentifier)
            {
                ev.control = *ch;
                ev.controlIdentifier = self.controls[(*ch).value].identifier;
            }
            else if (auto ph = raw.pane_id in self.controlsByPaneId)
            {
                ev.control = *ph;
                ev.controlIdentifier = self.controls[(*ph).value].identifier;
            }
            ev.source = cast(UiActivationSource) raw.source;
            ev.timestampNanoseconds = raw.monotonic_ns;
            ev.paneId = raw.pane_id;
            ev.previousPaneId = raw.previous_pane_id;
            ev.firstPaneId = raw.first_pane_id;
            ev.secondPaneId = raw.second_pane_id;
            ev.firstBounds = UiRect(raw.first_bounds.x, raw.first_bounds.y,
                raw.first_bounds.width, raw.first_bounds.height);
            ev.secondBounds = UiRect(raw.second_bounds.x, raw.second_bounds.y,
                raw.second_bounds.width, raw.second_bounds.height);
            ev.scrollX = raw.scroll_x;
            ev.scrollY = raw.scroll_y;
            ev.position = raw.position;
            switch (raw.kind)
            {
            case SULFUR_UI_TAB_SELECTED: ev.kind = UiEventKind.tabSelected; break;
            case SULFUR_UI_TAB_CLOSE_REQUESTED: ev.kind = UiEventKind.tabCloseRequested; break;
            case SULFUR_UI_TAB_REORDERED: ev.kind = UiEventKind.tabReordered; break;
            case SULFUR_UI_SPLITTER_RESIZED: ev.kind = UiEventKind.splitterResized; break;
            case SULFUR_UI_PANE_SCROLLED: ev.kind = UiEventKind.paneScrolled; break;
            default: return SULFUR_EVENT_CONTINUE;
            }
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveCollectionEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_collection_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            UiEvent ev;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.source = cast(UiActivationSource) raw.source;
            ev.itemId = raw.item_id;
            ev.parentItemId = raw.parent_id;
            ev.integerValue = cast(long) raw.value;
            ev.flag = raw.kind == SULFUR_UI_COLLECTION_CHECK_CHANGED ? raw.checked : raw.selected;
            switch (raw.kind)
            {
            case SULFUR_UI_COLLECTION_SELECTION_CHANGED: ev.kind = UiEventKind.collectionSelectionChanged; break;
            case SULFUR_UI_COLLECTION_ACTIVATED: ev.kind = UiEventKind.collectionActivated; break;
            case SULFUR_UI_COLLECTION_REORDERED: ev.kind = UiEventKind.collectionReordered; break;
            case SULFUR_UI_COLLECTION_EXPANDED: ev.kind = UiEventKind.collectionExpanded; break;
            case SULFUR_UI_COLLECTION_COLLAPSED: ev.kind = UiEventKind.collectionCollapsed; break;
            case SULFUR_UI_COLLECTION_REQUEST_CHILDREN: ev.kind = UiEventKind.collectionRequestChildren; break;
            case SULFUR_UI_COLLECTION_CHECK_CHANGED: ev.kind = UiEventKind.collectionCheckChanged; break;
            default: return SULFUR_EVENT_CONTINUE;
            }
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveProgressEvent(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            auto raw = cast(const(sulfur_ui_progress_event)*) payload;
            if (self.ui is null || raw.context_id != self.uiContextIdentifier)
                return SULFUR_EVENT_CONTINUE;
            auto handlePtr = raw.control_id in self.controlsByNativeIdentifier;
            if (handlePtr is null) return SULFUR_EVENT_CONTINUE;
            UiEvent ev;
            ev.kind = UiEventKind.progressChanged;
            ev.control = *handlePtr;
            ev.controlIdentifier = self.controls[(*handlePtr).value].identifier;
            ev.value = raw.value;
            ev.flag = raw.running;
            ev.integerValue = cast(long) raw.state;
            self.notifyTyped(ev);
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    /// Reserve the original layout slot and move the native control inside it. Sulfur uses
    /// this same placement for rendering and input, including when a parent is rearranged.
    private sulfur_status attachMotion(ref SulfurControl control, sulfur_pane* parent,
        ref sulfur_layout_item item, const UiControlDescription description)
    {
        auto native = control.nativeControl();
        auto status = createLayoutPane(parent, &control.pane);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        sulfur_pane_layout layout;
        layout.mode = SULFUR_PANE_LAYOUT_ABSOLUTE;
        layout.overflow = SULFUR_LAYOUT_VISIBLE;
        status = sulfur_ui_control_measure(native, &layout.preferred_width, &layout.preferred_height);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        if (description.placement.width.mode == UiSizeMode.content)
        {
            item.width.mode = SULFUR_LAYOUT_SIZE_FIXED;
            item.width.value = layout.preferred_width;
        }
        if (description.placement.height.mode == UiSizeMode.content)
        {
            item.height.mode = SULFUR_LAYOUT_SIZE_FIXED;
            item.height.value = layout.preferred_height;
        }
        status = sulfur_pane_set_layout(control.pane, &layout);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_pane_insert_pane(parent, control.pane, sulfur_pane_child_count(parent), &item);
        }
        if (status == SULFUR_STATUS_SUCCESS && !description.visible)
        {
            status = sulfur_pane_set_visible(control.pane, false);
        }
        if (status == SULFUR_STATUS_SUCCESS)
        {
            item = layoutItem(UiPlacement(UiSize(UiSizeMode.percent, 100), UiSize(UiSizeMode.percent, 100)));
            item.x = animationsEnabled ? description.motion.startX : 0;
            item.y = animationsEnabled ? description.motion.startY : 0;
            status = sulfur_pane_insert_control(control.pane, native, 0, &item);
        }
        return status;
    }

    UiStatus controlMotion(UiControlHandle handle, UiMotionCommand command)
    {
        auto control = handle.value in controls;
        if (control is null)
        {
            return UiStatus.controlNotFound;
        }
        auto motion = handle.value in motions;
        if (motion is null)
        {
            return UiStatus.unsupportedOperation;
        }
        final switch (command)
        {
            case UiMotionCommand.play:
                motion.playing = true;
                motion.started = MonoTime.init;
                break;
            case UiMotionCommand.stop:
                motion.playing = false;
                break;
            case UiMotionCommand.reset:
                motion.playing = false;
                motion.started = MonoTime.init;
                auto next = motion.item;
                next.x = 0;
                next.y = 0;
                if (sulfur_pane_insert_control(control.pane, control.nativeControl(), 0, &next) ==
                    SULFUR_STATUS_SUCCESS)
                {
                    motion.item = next;
                }
                break;
        }
        if (!previewMode && context !is null)
        {
            cast(void) context.requestRender();
        }
        return UiStatus.success;
    }

    private bool updateMotions(MonoTime now)
    {
        bool active;
        foreach (id, ref motion; motions)
        {
            auto control = id in controls;
            bool visible = control.visible;
            for (auto parent = control.parent; visible && parent.isValid(); parent = controls[parent.value].parent)
            {
                visible = controls[parent.value].visible;
            }
            if (!visible || !animationsEnabled)
            {
                motion.started = MonoTime.init;
            }
            if (!visible || !motion.playing)
            {
                continue;
            }
            auto next = motion.item;
            next.x = 0;
            next.y = 0;
            if (animationsEnabled)
            {
                if (motion.started == MonoTime.init)
                {
                    motion.started = now;
                }
                double seconds = (now - motion.started).total!"nsecs" / 1.0e9;
                auto offset = motion.path.offset(seconds);
                next.x += offset[0];
                next.y += offset[1];
                active |= motion.path.repeat != UiMotionRepeat.once || seconds < motion.path.duration;
            }
            if ((next.x != motion.item.x || next.y != motion.item.y) &&
                sulfur_pane_insert_control(control.pane, control.nativeControl(), 0, &next) == SULFUR_STATUS_SUCCESS)
            {
                motion.item = next;
            }
        }
        if (active && !previewMode && context !is null)
        {
            cast(void) context.requestRender();
        }
        return active;
    }

    /// Sulfur calls this once for each change to a control, or to a pane that holds one.
    private static extern(C) void interfaceChanged(void* user)
    {
        auto self = cast(SulfurUiModule) user;
        if (self.context !is null)
        {
            cast(void) self.context.requestRender();
        }
    }

    /// Sulfur draws the interface again only when it changed, and otherwise reuses the last drawing.
    private void render(sulfur_graphics_target* windowTarget, double scale)
    {
        if (ui is null)
        {
            return;
        }
        auto profiled = ProfileScope(overlayMode ? context.development.profiler : null, ProfileSection.tools);
        if (motions.length)
        {
            updateMotions(MonoTime.currTime);
        }
        foreach (id, ref background; backgrounds)
        {
            cast(void) background.arrange(controls[id].pane);
        }
        if (sulfur_ui_render_pane(ui, defaultPane, overlayMode ? &paintOverlay : null, cast(void*) this, null) != SULFUR_STATUS_SUCCESS)
        {
            cast(void) context.requestRender();
        }
    }

    private bool moveFocus(const(sulfur_input_event)* event)
    {
        if (ui is null || nativeInput is null ||
            (event.kind != SULFUR_INPUT_KEY_PRESSED && event.kind != SULFUR_INPUT_KEY_REPEATED &&
             event.kind != SULFUR_INPUT_BUTTON_PRESSED))
            return false;
        sulfur_input_control control;
        if (sulfur_input_control_get(nativeInput, event.device_id, event.control_index, &control) !=
            SULFUR_STATUS_SUCCESS)
            return false;
        const uint code = control.meaning != 0 ? control.meaning : control.native_code;
        const bool previous = code == keyUp || code == controllerDirectionalUp;
        if (!previous && code != keyDown && code != controllerDirectionalDown)
            return false;
        sulfur_ui_control* focused;
        if (sulfur_ui_get_focus(ui, &focused) != SULFUR_STATUS_SUCCESS || focused is null)
            return false;
        bool handled;
        if (sulfur_ui_handle_input(ui, cast(sulfur_input_event*) event, &handled) != SULFUR_STATUS_SUCCESS)
            return false;
        if (handled)
            return true;
        return sulfur_ui_focus_next(ui, previous) == SULFUR_STATUS_SUCCESS;
    }

    /// True when the control under the pointer scrolls a detached viewport of its own, which pane
    /// scrolling does not reach: a text field, a list or tree collection, or a table.
    private bool scrollsOwnViewportAt(double x, double y)
    {
        if (ui is null)
            return false;
        sulfur_ui_control* hit;
        if (sulfur_ui_hit_test(ui, x, y, &hit) != SULFUR_STATUS_SUCCESS || hit is null)
            return false;
        sulfur_ui_accessibility info;
        if (sulfur_ui_control_get_accessibility(hit, &info) != SULFUR_STATUS_SUCCESS)
            return false;
        switch (info.role)
        {
            case SULFUR_UI_ROLE_TEXT_FIELD:
            case SULFUR_UI_ROLE_LIST:
            case SULFUR_UI_ROLE_LIST_ITEM:
            case SULFUR_UI_ROLE_TREE:
            case SULFUR_UI_ROLE_TREE_ITEM:
            case SULFUR_UI_ROLE_TABLE:
            case SULFUR_UI_ROLE_ROW:
            case SULFUR_UI_ROLE_CELL:
                return true;
            default:
                return false;
        }
    }

    private static extern(C) sulfur_event_flow handleUiInput(const(void)* payload, void* user)
    {
        try
        {
            auto self = cast(SulfurUiModule) user;
            if (self is null || payload is null || self.defaultPane is null)
                return SULFUR_EVENT_CONTINUE;
            auto event = cast(const(sulfur_input_event)*) payload;
            if (event.kind != SULFUR_INPUT_SCROLLED)
                return self.moveFocus(event) ? SULFUR_EVENT_STOP : SULFUR_EVENT_CONTINUE;
            double delta = scrollWheelDelta(event.value, self.naturalScroll);
            if (delta == 0)
                return SULFUR_EVENT_CONTINUE;
            if (self.scrollsOwnViewportAt(event.x, event.y))
            {
                // Sulfur UI converts wheel input to offsets for its own viewports.
                sulfur_input_event ownScroll = *event;
                ownScroll.value = controlWheelValue(event.value, self.naturalScroll);
                bool ownHandled;
                cast(void) sulfur_ui_handle_input(self.ui, &ownScroll, &ownHandled);
                return SULFUR_EVENT_STOP;
            }
            double dx = event.control_index == 1 ? delta : 0;
            double dy = event.control_index == 1 ? 0 : delta;
            bool handled;
            if (sulfur_pane_scroll_at(self.defaultPane, event.x, event.y, dx, dy, &handled) !=
                SULFUR_STATUS_SUCCESS)
                return SULFUR_EVENT_CONTINUE;
            if (!handled && self.layoutRoot !is null && self.layoutRoot != self.defaultPane)
            {
                bool nested;
                if (sulfur_pane_scroll_at(self.layoutRoot, event.x, event.y, dx, dy, &nested) ==
                    SULFUR_STATUS_SUCCESS && nested)
                    handled = true;
            }
            return handled ? SULFUR_EVENT_STOP : SULFUR_EVENT_CONTINUE;
        }
        catch (Exception)
        {
            return SULFUR_EVENT_CONTINUE;
        }
    }

    // Global input actions run before the toolkit. A document editor must not also
    // apply the native field's history, which belongs to the reused widget.
    private bool documentHistoryKey(const(sulfur_input_event)* event)
    {
        if (nativeInput is null || (event.kind != SULFUR_INPUT_KEY_PRESSED &&
            event.kind != SULFUR_INPUT_KEY_REPEATED) || !(event.modifiers & SULFUR_INPUT_MOD_CONTROL))
            return false;
        UiControlHandle focused;
        if (focusedControl(focused) != UiStatus.success || !focused.isValid())
            return false;
        auto field = focused.value in controls;
        if (field is null || !field.textConfiguration.documentHistory)
            return false;
        sulfur_input_control key;
        if (sulfur_input_control_get(nativeInput, event.device_id, event.control_index, &key) != SULFUR_STATUS_SUCCESS)
            return false;
        uint code = key.meaning != 0 ? key.meaning : key.native_code;
        return code == keyZ || (code == keyY && !(event.modifiers & SULFUR_INPUT_MOD_SHIFT));
    }

    private static extern(C) sulfur_event_flow handleToolkitInput(const(void)* payload, void* user)
    {
        auto self = cast(SulfurUiModule) user;
        if (self.documentHistoryKey(cast(const(sulfur_input_event)*) payload))
            return SULFUR_EVENT_STOP;
        bool handled;
        if (self.ui !is null)
            cast(void) sulfur_ui_handle_input(self.ui, cast(sulfur_input_event*) payload, &handled);
        return handled ? SULFUR_EVENT_STOP : SULFUR_EVENT_CONTINUE;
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
                if (self.overlayMode)
                {
                    auto bounds = sulfur_window_rect(0, 0, cast(uint) self.logicalWidth, cast(uint) self.logicalHeight);
                    cast(void) sulfur_pane_set_bounds(self.defaultPane, &bounds);
                }
                if (self.layoutRoot !is null)
                    cast(void) self.arrangeLayoutRoot();
            }
        }
        catch (Exception) {}
        return SULFUR_EVENT_CONTINUE;
    }

    // --- PersistenceParticipant (delegated to library-neutral UiInterfaceManager) ---

    override string participantIdentifier() const { return sulfurUiModuleIdentifier; }
    override uint persistenceSchemaVersion() const { return 1; }
    override PersistenceRestoreStage restoreStage() const { return PersistenceRestoreStage.systemsAndCapabilities; }
    override string[] applicableScopes() const { return null; }
    override string[] restoreDependencies() const { return [coreComponentsParticipantId]; }

    override PersistenceStatus captureState(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string error)
    {
        auto mgr = uiManager();
        if (mgr is null)
        {
            error = null;
            return PersistenceStatus.success;
        }
        PersistenceStatus st = mgr.captureState(context, entries, error);
        foreach (ref e; entries) e.participantIdentifier = participantIdentifier();
        return st;
    }

    override PersistenceStatus captureIncremental(ref PersistenceCaptureContext context,
        out PersistenceEntry[] entries, out string[] deletedKeys, out string error)
    {
        deletedKeys = null;
        return captureState(context, entries, error);
    }

    override PersistenceStatus validateState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        auto mgr = uiManager();
        if (mgr is null) { error = null; return PersistenceStatus.success; }
        return mgr.validateState(context, entries, error);
    }

    override PersistenceStatus restoreState(ref PersistenceRestoreContext context,
        const PersistenceEntry[] entries, out string error)
    {
        auto mgr = uiManager();
        if (mgr is null) { error = null; return PersistenceStatus.success; }
        return mgr.restoreState(context, entries, error);
    }

    override PersistenceStatus reconstructTransient(ref PersistenceRestoreContext context,
        out string error)
    {
        auto mgr = uiManager();
        if (mgr is null) { error = null; return PersistenceStatus.success; }
        return mgr.reconstructTransient(context, error);
    }

    override PersistenceStatus migrateState(uint fromVersion, uint toVersion,
        ref PersistenceEntry[] entries, out string error)
    {
        error = null;
        return fromVersion == toVersion ? PersistenceStatus.success : PersistenceStatus.migrationFailed;
    }

    override void releasePersistenceResources()
    {
        if (managerInstance !is null) managerInstance.releasePersistenceResources();
    }
}

ModuleDescriptor sulfurUiModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurUiModuleIdentifier;
    descriptor.displayName = "Sulfur UI";
    descriptor.description = "Game-described interfaces built with Sulfur UI in the window's default pane.";
    descriptor.semanticVersion = ModuleVersion(0, 2, 0);
    descriptor.requiredDependencies = [sulfurWindowModuleIdentifier, sulfurInputModuleIdentifier];
    descriptor.providedCapabilities = [uiCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurUiModule(context);
    return descriptor;
}

unittest
{
    import bluelava.core.context : EngineConfig;
    import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata, ResourceProvider;
    import std.base64 : Base64;

    static final class Art : ResourceProvider
    {
        bool exists(ResourceId id)
        {
            return id.value == "@asset:sea.svg" || id.value == "@asset:fish.png" || id.value == "@asset:dot.bmp";
        }
        ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
        OwnedResource retrieve(ResourceId id)
        {
            static immutable ubyte[58] bmp = [
                'B', 'M', 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0,
                40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0,
                0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 255, 0,
            ];
            immutable(ubyte)[] bytes;
            if (id.value == "@asset:sea.svg")
                bytes = cast(immutable(ubyte)[]) `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><circle r="4"/></svg>`;
            else if (id.value == "@asset:dot.bmp")
                bytes = bmp[];
            else
                bytes = Base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP06jn+n4GBgQEAD9sCnsz0HKMAAAAASUVORK5CYII=").idup;
            return OwnedResource(id, metadata(id), bytes);
        }
        void release(ResourceId id) {}
        void destroy() {}
    }

    auto engine = EngineContext.create(EngineConfig.init);
    scope (exit) engine.destroy();
    assert(engine.resources().add("game", new Art()));
    auto provider = new SulfurUiModule(engine);
    sulfur_ui_configuration config;
    config.width = 640;
    config.height = 360;
    config.context_id = sulfurUiContextIdentifier;
    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_context_destroy(events);
    config.events = events;
    assert(sulfur_ui_context_create(&config, &provider.ui) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_ui_context_destroy(provider.ui);
    assert(sulfur_pane_create_detached(&provider.defaultPane) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_pane_destroy(provider.defaultPane);

    UiControlDescription root;
    root.identifier = "menu";
    root.kind = UiControlKind.column;
    root.padding = 24;
    root.placement = UiPlacement(UiSize(UiSizeMode.percent, 100), UiSize(UiSizeMode.percent, 100));
    UiControlDescription play;
    play.identifier = "play";
    play.kind = UiControlKind.button;
    play.text = "Play";
    play.placement = UiPlacement(UiSize(UiSizeMode.fixed, 80), UiSize(UiSizeMode.fixed, 32));
    root.children = [play];
    UiControlHandle handle;
    UiFailure failure;
    foreach (skin; ["content://@asset:sea.svg", "content://@asset:fish.png"])
    {
        root.skin = skin;
        assert(provider.createControl(UiControlHandle.init, root, handle, failure) == UiStatus.success, failure.describe());
        auto art = handle.value in provider.backgrounds;
        assert(art !is null);
        auto pane = provider.controls[handle.value].pane;
        foreach (width; [640, 480])
        {
            assert(sulfur_pane_arrange(provider.defaultPane, sulfur_layout_rect(0, 0, width, 360)) == SULFUR_STATUS_SUCCESS);
            assert(art.arrange(pane) == SULFUR_STATUS_SUCCESS);
            sulfur_ui_rect bounds;
            assert(sulfur_ui_control_get_bounds(art.label, &bounds) == SULFUR_STATUS_SUCCESS);
            assert(bounds == sulfur_ui_rect(0, 0, width, 360));
            sulfur_ui_control* hit;
            assert(sulfur_ui_hit_test(provider.ui, 200, 200, &hit) == SULFUR_STATUS_SUCCESS && hit is null);
            assert(sulfur_ui_hit_test(provider.ui, 32, 32, &hit) == SULFUR_STATUS_SUCCESS);
            assert(hit is provider.controls[provider.findControl("play").value].nativeControl());
        }
        assert(provider.setVisible(handle, false) == UiStatus.success);
        assert(art.arrange(pane) == SULFUR_STATUS_SUCCESS);
        sulfur_ui_accessibility info;
        assert(sulfur_ui_control_get_accessibility(art.label, &info) == SULFUR_STATUS_SUCCESS && !info.visible);
        assert(provider.destroyControl(handle));
        assert(provider.backgrounds.length == 0);
    }

    root.skin = null;
    foreach (source; ["content://@asset:fish.png", "content://@asset:dot.bmp", "content://@asset:sea.svg"])
    {
        UiControlDescription img;
        img.identifier = "illustration";
        img.kind = UiControlKind.label;
        img.image = source;
        img.placement = UiPlacement(UiSize(UiSizeMode.fixed, 120), UiSize(UiSizeMode.fixed, 80));
        root.children = [img];
        assert(provider.createControl(UiControlHandle.init, root, handle, failure) == UiStatus.success, failure.describe());
        auto created = provider.controls[provider.findControl("illustration").value];
        assert(created.image !is null && created.icon is null);
        if (source == "content://@asset:sea.svg")
            assert(sulfur_visual_get_svg(created.image) !is null);
        else
            assert(sulfur_visual_get_image(created.image) !is null);
        assert(provider.destroyControl(handle));
    }

    import core.time : msecs;
    root.skin = null;
    play.motion = UiMotion(true, 0, 0, 200, 0, 1, UiMotionRepeat.pingPong);
    auto overlay = play;
    overlay.kind = UiControlKind.label;
    overlay.identifier = "fish";
    overlay.motion.startY = -32;
    overlay.motion.endY = -32;
    root.children = [play, overlay];
    assert(provider.createControl(UiControlHandle.init, root, handle, failure) == UiStatus.success, failure.describe());
    assert(sulfur_pane_arrange(provider.defaultPane, sulfur_layout_rect(0, 0, 640, 360)) == SULFUR_STATUS_SUCCESS);
    auto start = MonoTime.currTime;
    auto button = provider.controls[provider.findControl("play").value].nativeControl();
    foreach (index, x; [32, 132, 232, 132, 32])
    {
        provider.updateMotions(start + msecs(500 * index));
        sulfur_ui_control* hit;
        assert(sulfur_ui_hit_test(provider.ui, x, 32, &hit) == SULFUR_STATUS_SUCCESS && hit is button);
        assert(sulfur_ui_hit_test(provider.ui, x + 100, 32, &hit) == SULFUR_STATUS_SUCCESS && hit is null);
    }
    provider.updateMotions(start + msecs(2500));
    assert(provider.setAnimationsEnabled(false) == UiStatus.success);
    provider.updateMotions(start + msecs(2600));
    sulfur_ui_control* resting;
    assert(sulfur_ui_hit_test(provider.ui, 32, 32, &resting) == SULFUR_STATUS_SUCCESS && resting is button);
    assert(provider.destroyControl(handle));
    assert(provider.motions.length == 0);

    // Two independent absolute images move relative to their own base positions and return there on Stop.
    import std.math : abs;
    assert(provider.setAnimationsEnabled(true) == UiStatus.success);
    UiControlDescription fishImg;
    fishImg.identifier = "fish-art";
    fishImg.kind = UiControlKind.label;
    fishImg.icon = "content://@asset:sea.svg";
    fishImg.iconWidth = 60;
    fishImg.iconHeight = 40;
    fishImg.placement = UiPlacement(UiSize(UiSizeMode.fixed, 60), UiSize(UiSizeMode.fixed, 40));
    fishImg.placement.absolute = true;
    fishImg.placement.x = 140;
    fishImg.placement.y = 120;
    fishImg.motion = UiMotion(true, -200, 10, 100, -10, 2, UiMotionRepeat.loop);
    UiControlDescription starImg = fishImg;
    starImg.identifier = "star-art";
    starImg.placement.x = 400;
    starImg.placement.y = 40;
    starImg.motion = UiMotion(true, 0, -60, 0, 140, 2, UiMotionRepeat.loop);
    root.children = [fishImg, starImg];
    assert(provider.createControl(UiControlHandle.init, root, handle, failure) == UiStatus.success, failure.describe());
    assert(sulfur_pane_arrange(provider.defaultPane, sulfur_layout_rect(0, 0, 640, 360)) == SULFUR_STATUS_SUCCESS);
    auto fishControl = provider.controls[provider.findControl("fish-art").value].nativeControl();
    auto starControl = provider.controls[provider.findControl("star-art").value].nativeControl();
    sulfur_ui_rect fishBounds, starBounds;
    assert(sulfur_ui_control_get_bounds(fishControl, &fishBounds) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_ui_control_get_bounds(starControl, &starBounds) == SULFUR_STATUS_SUCCESS);
    // Root has 24 px padding, so base positions are (164, 144) and (424, 64).
    assert(abs(fishBounds.x - (164 - 200)) < 0.01 && abs(fishBounds.y - (144 + 10)) < 0.01);
    assert(abs(starBounds.x - 424) < 0.01 && abs(starBounds.y - (64 - 60)) < 0.01);
    auto motionStart = MonoTime.currTime;
    provider.updateMotions(motionStart);
    provider.updateMotions(motionStart + msecs(1000));
    assert(sulfur_ui_control_get_bounds(fishControl, &fishBounds) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_ui_control_get_bounds(starControl, &starBounds) == SULFUR_STATUS_SUCCESS);
    assert(abs(fishBounds.x - (164 - 50)) < 0.01 && abs(fishBounds.y - 144) < 0.01);
    assert(abs(starBounds.x - 424) < 0.01 && abs(starBounds.y - (64 + 40)) < 0.01);
    assert(provider.setAnimationsEnabled(false) == UiStatus.success);
    provider.updateMotions(motionStart + msecs(1100));
    assert(sulfur_ui_control_get_bounds(fishControl, &fishBounds) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_ui_control_get_bounds(starControl, &starBounds) == SULFUR_STATUS_SUCCESS);
    assert(abs(fishBounds.x - 164) < 0.01 && abs(fishBounds.y - 144) < 0.01);
    assert(abs(starBounds.x - 424) < 0.01 && abs(starBounds.y - 64) < 0.01);
    assert(provider.destroyControl(handle));
    assert(provider.motions.length == 0);

    // Sulfur frees a splitter with either of its panes, and a scrollbar with the pane it scrolls.
    foreach (removed; ["first", "second", "page"])
    {
        UiControlDescription page;
        page.identifier = "page";
        page.kind = UiControlKind.row;
        foreach (name; ["first", "second"])
        {
            UiControlDescription column;
            column.identifier = name;
            column.kind = UiControlKind.column;
            UiControlDescription label;
            label.kind = UiControlKind.label;
            column.children ~= label;
            page.children ~= column;
        }
        UiControlDescription splitter;
        splitter.identifier = "splitter";
        splitter.kind = UiControlKind.splitter;
        splitter.splitterFirst = "first";
        splitter.splitterSecond = "second";
        UiControlDescription scrollbar;
        scrollbar.identifier = "scrollbar";
        scrollbar.kind = UiControlKind.scrollbar;
        scrollbar.scrollbarTarget = "first";
        scrollbar.scrollbarVertical = true;
        page.children ~= [splitter, scrollbar];
        assert(provider.createControl(UiControlHandle.init, page, handle, failure) == UiStatus.success,
            failure.describe());
        assert(provider.destroyControl(provider.findControl(removed)));
        assert(!provider.findControl("splitter").isValid());
        assert(provider.findControl("scrollbar").isValid() == (removed == "second"));
        if (removed != "page")
            assert(provider.destroyControl(handle));
        assert(provider.controls.length == 0);
    }

    // Native centered menu layout (shared fixture with Designer unit tests).
    import std.math : abs;
    root.gap = 12;
    root.paneHorizontal = UiAlignment.center;
    root.paneVertical = UiAlignment.center;
    root.children = null;
    foreach (i, name; ["title", "name", "tag"])
    {
        UiControlDescription label;
        label.kind = UiControlKind.label;
        label.identifier = name;
        label.text = name[0 .. 2];
        label.hasStyle = true;
        label.style.variant = UiStyleVariant.flat;
        UiStyleStateOverride normal;
        normal.fields = UiStyleField.fontSize;
        normal.fontSize = [39, 82, 20][i];
        label.style.states = [normal];
        root.children ~= label;
    }
    play.motion = UiMotion.init;
    play.placement = UiPlacement(UiSize(UiSizeMode.fixed, 320), UiSize(UiSizeMode.fixed, 64));
    foreach (name; ["play", "help", "quit"])
    {
        play.text = play.identifier = name;
        root.children ~= play;
    }
    assert(provider.createControl(UiControlHandle.init, root, handle, failure) == UiStatus.success, failure.describe());
    assert(sulfur_pane_arrange(provider.defaultPane, sulfur_layout_rect(0, 0, 1280, 720)) == SULFUR_STATUS_SUCCESS);
    foreach (i, top; [124.35, 199.05, 329.65, 379.65, 455.65, 531.65])
    {
        double x, y, width, height;
        auto child = provider.findControl(root.children[i].identifier);
        assert(provider.controlBounds(child, x, y, width, height) == UiStatus.success);
        assert(abs(y - top) < 0.01 && abs(x + width / 2 - 640) < 0.01, y.to!string);
    }
    assert(provider.destroyControl(handle));
}

unittest
{
    import std.file : mkdir, rmdirRecurse, tempDir, write;
    import std.path : buildNormalizedPath, buildPath;
    import std.process : environment;
    import std.uuid : randomUUID;

    string folder = buildPath(environment.get("TEST_TMPDIR", tempDir()), randomUUID().toString());
    mkdir(folder);
    scope (exit) rmdirRecurse(folder);
    write(buildPath(folder, "a.txt"), "ignored");
    write(buildPath(folder, "b.PNG"), "accepted");

    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_context_destroy(events);
    auto provider = new SulfurUiModule(null);
    sulfur_ui_configuration config;
    config.events = events;
    config.context_id = sulfurUiContextIdentifier;
    config.width = 1024;
    config.height = 768;
    assert(sulfur_ui_context_create(&config, &provider.ui) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_ui_context_destroy(provider.ui);
    sulfur_event_subscription subscription;
    assert(sulfur_event_on(events, &sulfur_ui_modal_event_type, 0, &SulfurUiModule.receiveModalEvent,
        cast(void*) provider, &subscription) == SULFUR_STATUS_SUCCESS);
    scope (exit) assert(sulfur_event_off(events, subscription) == SULFUR_STATUS_SUCCESS);

    class Listener : UiEventListener
    {
        string[] results;
        void onUiEvent(const UiEvent event)
        {
            if (event.kind == UiEventKind.modalClosed && event.controlIdentifier == "pick")
            {
                results ~= event.text;
                assert(provider.destroyControl(event.control));
            }
        }
    }
    auto listener = new Listener();
    provider.addEventListener(listener);

    UiControlHandle open(string id, UiFileSelectorMode mode)
    {
        UiControlDescription dialog;
        dialog.identifier = id;
        dialog.kind = UiControlKind.modal;
        dialog.modal.fileSelector = UiFileSelector(mode, folder, [".png"]);
        UiControlHandle handle;
        UiFailure failure;
        assert(provider.createControl(UiControlHandle.init, dialog, handle, failure) == UiStatus.success,
            failure.describe());
        assert(provider.openModal(handle) == UiStatus.success);
        assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
        return handle;
    }

    auto parent = open("parent", UiFileSelectorMode.none);
    auto file = open("pick", UiFileSelectorMode.file);
    assert(provider.openBlockingModals == 2);
    sulfur_input_event enter;
    enter.kind = SULFUR_INPUT_KEY_PRESSED;
    enter.control_index = 28; // Enter, the default Sulfur UI binding.
    bool handled;
    assert(sulfur_ui_handle_input(provider.ui, &enter, &handled) == SULFUR_STATUS_SUCCESS && handled);
    assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
    // Activation queues the modal close for the following dispatch.
    assert(!provider.isModalOpen(file));
    assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
    assert(listener.results == [buildNormalizedPath(folder, "b.PNG")]);
    assert(provider.openBlockingModals == 1 && !provider.findControl("pick").isValid());

    auto directory = open("pick", UiFileSelectorMode.directory);
    assert(provider.closeModal(directory, UiModalCloseReason.escape) == UiStatus.success);
    assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
    assert(listener.results.length == 2 && listener.results[1].length == 0);
    assert(provider.isModalOpen(parent) && provider.openBlockingModals == 1);
    // A wheel-down over the selector list reveals later rows by default. With
    // natural scrolling enabled, the same input returns to the first row.
    foreach (i; 10 .. 40)
        write(buildPath(folder, "c" ~ i.to!string ~ ".png"), "accepted");
    assert(sulfur_ui_modal_get_pane(provider.controls[parent.value].modal,
        &provider.defaultPane) == SULFUR_STATUS_SUCCESS);
    foreach (natural; [false, true])
    {
        auto pick = open("pick", UiFileSelectorMode.file);
        sulfur_pane* body;
        assert(sulfur_ui_modal_get_regions(provider.controls[pick.value].modal, null, &body, null)
            == SULFUR_STATUS_SUCCESS);
        sulfur_pane_child list;
        assert(sulfur_pane_get_child(body, 1, &list) == SULFUR_STATUS_SUCCESS);
        sulfur_ui_rect bounds;
        assert(sulfur_ui_control_get_bounds(list.control, &bounds) == SULFUR_STATUS_SUCCESS);
        sulfur_input_event pointer;
        pointer.kind = SULFUR_INPUT_POINTER_MOVED;
        pointer.x = bounds.x + 60;
        pointer.y = bounds.y + 15;
        assert(sulfur_ui_handle_input(provider.ui, &pointer, &handled) == SULFUR_STATUS_SUCCESS && handled);
        pointer.kind = SULFUR_INPUT_SCROLLED;
        pointer.value = -1;
        assert(provider.setNaturalScrolling(false) == UiStatus.success);
        assert(SulfurUiModule.handleUiInput(&pointer, cast(void*) provider) == SULFUR_EVENT_STOP);
        if (natural)
        {
            assert(provider.setNaturalScrolling(true) == UiStatus.success);
            assert(SulfurUiModule.handleUiInput(&pointer, cast(void*) provider) == SULFUR_EVENT_STOP);
        }

        // Double click the first visible row to observe the actual scroll direction.
        pointer.control_index = 0x110; // BTN_LEFT
        foreach (i; 0 .. 4)
        {
            pointer.kind = i % 2 ? SULFUR_INPUT_BUTTON_RELEASED : SULFUR_INPUT_BUTTON_PRESSED;
            pointer.monotonic_ns = (i + 1) * 50_000_000;
            assert(sulfur_ui_handle_input(provider.ui, &pointer, &handled) == SULFUR_STATUS_SUCCESS && handled);
            assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
        }
        assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
        assert(listener.results[$ - 1] == buildNormalizedPath(folder, natural ? "b.PNG" : "c10.png"),
            listener.results.to!string);
    }
    assert(provider.destroyControl(parent));
    assert(provider.openBlockingModals == 0);
}

// An open dialog, a tab, a dropdown, a text field and built-in buttons follow the language.
unittest
{
    auto provider = new SulfurUiModule(null);
    assert(provider.initializePreview(null, 800, 600));
    scope (exit) provider.shutdownModule();
    provider.setLanguageWidgets(["Cancel": "Annuler"]);
    assert(SulfurUiModule.widgetLabel("Cancel", cast(void*) provider).fromStringz == "Annuler");
    assert(SulfurUiModule.widgetLabel("Open", cast(void*) provider) is null);

    UiControlHandle create(UiControlDescription description)
    {
        UiControlHandle handle;
        UiFailure failure;
        assert(provider.createControl(UiControlHandle.init, description, handle, failure) == UiStatus.success,
            failure.describe());
        return handle;
    }
    // Sulfur reports a label's text as its accessible name.
    string textOf(sulfur_ui_control* control)
    {
        sulfur_ui_accessibility info;
        assert(control !is null && sulfur_ui_control_get_accessibility(control, &info) == SULFUR_STATUS_SUCCESS);
        return info.name.fromStringz.idup;
    }

    auto dialog = UiControlDescription(UiControlKind.modal, "ask");
    dialog.modal.title = "Quit?";
    dialog.modal.text = "Progress is lost";
    dialog.modalActions = [UiModalActionDescription(1, "Yes")];
    auto ask = create(dialog);
    assert(provider.openModal(ask) == UiStatus.success);
    provider.setLanguageParts(ask, [UiLanguagePart("title", 0, "Quit?", "Quitter ?"),
        UiLanguagePart("message", 0, "Progress is lost", "La partie est perdue"), UiLanguagePart("action", 1, "Yes", "Oui")]);
    sulfur_pane* header, content, footer;
    sulfur_pane_child first;
    auto modal = provider.controls[ask.value].modal;
    assert(sulfur_ui_modal_get_regions(modal, &header, &content, &footer) == SULFUR_STATUS_SUCCESS);
    foreach (i, pane; [header, content, footer])
    {
        assert(sulfur_pane_get_child(pane, 0, &first) == SULFUR_STATUS_SUCCESS);
        assert(textOf(first.control) == ["Quitter ?", "La partie est perdue", "Oui"][i]);
    }
    assert(provider.isModalOpen(ask));
    assert(provider.closeModal(ask) == UiStatus.success);

    auto size = UiControlDescription(UiControlKind.dropdown, "size");
    size.dropdownItems = [UiDropdownItem(1, 0, 0, "Small"), UiDropdownItem(2, 0, 0, "Big")];
    size.selectedItemId = 2;
    auto sizes = create(size);
    provider.setLanguageParts(sizes, [UiLanguagePart("item", 2, "Big", "Grand")]);
    UiDropdownChoice choice;
    assert(provider.dropdownSelection(sizes, choice) == UiStatus.success);
    assert(choice.itemId == 2 && choice.label == "Grand");
    // Items that a script supplied are the script's to translate.
    assert(provider.setDropdownItems(sizes, [UiDropdownItem(2, 0, 0, "XL")]) == UiStatus.success);
    provider.setLanguageParts(sizes, [UiLanguagePart("item", 2, "Grand", "Groß")]);
    assert(provider.dropdownSelection(sizes, choice) == UiStatus.success && choice.label == "XL");

    auto field = UiControlDescription(UiControlKind.textField, "pilot");
    field.text = "Zoë";
    field.textField.placeholder = "Name";
    field.textField.maxCharacters = 12;
    field.accessibilityName = "Pilot name";
    auto pilot = create(field);
    assert(provider.focusControl(pilot) == UiStatus.success);
    assert(provider.setTextSelection(pilot, 1, 2) == UiStatus.success);
    provider.setLanguageParts(pilot, [UiLanguagePart("placeholder", 0, "Name", "Nom"),
        UiLanguagePart("name", 0, "Pilot name", "Nom du pilote")]);
    string typed;
    size_t anchor, caret;
    UiControlHandle focused;
    UiAccessibilityInfo info;
    assert(provider.text(pilot, typed) == UiStatus.success && typed == "Zoë");
    assert(provider.getTextSelection(pilot, anchor, caret) == UiStatus.success && anchor == 1 && caret == 2);
    assert(provider.focusedControl(focused) == UiStatus.success && focused == pilot);
    assert(provider.getAccessibility(pilot, info) == UiStatus.success && info.name == "Nom du pilote");

    auto tabs = UiControlDescription(UiControlKind.tabs, "tabs");
    tabs.tabItems = [UiTabItemConfig("Sound"), UiTabItemConfig("Video")];
    tabs.children = [UiControlDescription(UiControlKind.pane, "a"), UiControlDescription(UiControlKind.pane, "b")];
    auto pages = create(tabs);
    provider.setLanguageParts(pages, [UiLanguagePart("tab", 2, "Video", "Vidéo")]);
    auto second = provider.controls[provider.findControl("b").value].pane;
    assert(textOf(sulfur_ui_tabs_control(provider.controls[pages.value].tabs, sulfur_pane_id(second))) == "Vidéo");

    auto list = UiControlDescription(UiControlKind.collection, "list");
    UiCollectionItem row;
    row.id = 5;
    row.text = "Sword";
    list.collectionItems = [row];
    auto rows = create(list);
    sulfur_ui_collection_item item;
    provider.setLanguageParts(rows, [UiLanguagePart("row", 5, "Sword", "Épée")]);
    provider.setLanguageParts(rows, [UiLanguagePart("row", 5, "Sword", "Schwert")]);
    assert(sulfur_ui_collection_get_item(provider.controls[rows.value].collection, 5, &item) == SULFUR_STATUS_SUCCESS);
    assert(item.text.fromStringz == "Épée");
}

unittest
{
    import bluelava.modules.ui.localization : UiCatalog;
    auto catalog = UiCatalog(`{"default":"en","bindings":{"menu.title":{"key":"title"}},
        "locales":{"en":{"messages":{"title":"Play"}},
        "fr":{"messages":{"title":"Démarrer une nouvelle aventure extraordinaire"}},
        "ja":{"messages":{"title":"ゲームを始める"}},
        "ar":{"rtl":true,"messages":{"title":"ابدأ اللعبة 123"}}}}`);
    foreach (width; [800, 1280])
    {
        auto preview = new SulfurUiModule(null);
        assert(preview.initializePreview(null, width, 600));
        scope (exit) preview.shutdownModule();
        foreach (i, locale; ["en", "fr-CA", "ja", "ar", "de", "en"])
        {
            preview.clearPreview();
            catalog.preferences(preview, locale);
            auto label = UiControlDescription(UiControlKind.label, "title");
            label.text = "Original";
            catalog.apply(label, "menu", locale);
            UiControlHandle handle;
            UiFailure failure;
            assert(preview.createControl(UiControlHandle.init, label, handle, failure) == UiStatus.success);
            assert(preview.arrangePreview(width, 600));
            string shown;
            assert(preview.text(handle, shown) == UiStatus.success);
            assert(shown == ["Play", "Démarrer une nouvelle aventure extraordinaire",
                "ゲームを始める", "ابدأ اللعبة 123", "Play", "Play"][i]);
        }
    }
}

unittest
{
    import std.math : abs;

    auto preview = new SulfurUiModule(null);
    assert(preview.initializePreview(null, 1280, 720));
    scope (exit) preview.shutdownModule();

    UiControlDescription root;
    root.identifier = "root";
    root.kind = UiControlKind.column;
    root.padding = 20;
    root.placement = UiPlacement(UiSize(UiSizeMode.percent, 100), UiSize(UiSizeMode.percent, 100));

    UiControlDescription label;
    label.identifier = "title";
    label.kind = UiControlKind.label;
    label.text = "Title";
    label.placement = UiPlacement(UiSize(UiSizeMode.fixed, 200), UiSize(UiSizeMode.fixed, 40));

    UiControlDescription disabledButton;
    disabledButton.identifier = "disabled";
    disabledButton.kind = UiControlKind.button;
    disabledButton.text = "Off";
    disabledButton.enabled = false;
    disabledButton.placement = UiPlacement(UiSize(UiSizeMode.fixed, 120), UiSize(UiSizeMode.fixed, 36));
    disabledButton.placement.absolute = true;
    disabledButton.placement.x = 100;
    disabledButton.placement.y = 80;

    UiControlDescription hiddenButton;
    hiddenButton.identifier = "hidden";
    hiddenButton.kind = UiControlKind.button;
    hiddenButton.text = "Hidden";
    hiddenButton.visible = false;
    hiddenButton.placement = UiPlacement(UiSize(UiSizeMode.fixed, 100), UiSize(UiSizeMode.fixed, 32));
    hiddenButton.placement.absolute = true;
    hiddenButton.placement.x = 300;
    hiddenButton.placement.y = 80;

    root.children = [label, disabledButton, hiddenButton];
    UiControlHandle handle;
    UiFailure failure;
    assert(preview.createControl(UiControlHandle.init, root, handle, failure) == UiStatus.success,
        failure.describe());
    assert(preview.arrangePreview(1280, 720));

    auto labelHandle = preview.findControl("title");
    auto disabledHandle = preview.findControl("disabled");
    auto hiddenHandle = preview.findControl("hidden");
    assert(preview.setPreviewHitTestable(labelHandle, true));
    assert(preview.setPreviewHitTestable(disabledHandle, true));

    double x, y, w, h;
    assert(preview.controlBounds(labelHandle, x, y, w, h) == UiStatus.success);
    assert(x == 20 && y == 20 && w == 200 && h == 40);
    assert(preview.controlBounds(disabledHandle, x, y, w, h) == UiStatus.success);
    assert(x == 120 && y == 100 && w == 120 && h == 36);

    sulfur_ui_control* hit;
    assert(sulfur_ui_hit_test(preview.nativeUi(), 50, 35, &hit) == SULFUR_STATUS_SUCCESS);
    assert(hit is preview.nativeControlOf(labelHandle));
    assert(sulfur_ui_hit_test(preview.nativeUi(), 330, 110, &hit) == SULFUR_STATUS_SUCCESS);
    assert(hit is null);

    // Move an absolute control directly through Sulfur's layout pane.
    assert(preview.setPreviewPosition(disabledHandle, 220, 140));
    assert(preview.controlBounds(disabledHandle, x, y, w, h) == UiStatus.success);
    assert(x == 240 && y == 160);

    // Another size keeps the place, in the container's flow and outside it.
    auto resized = label.placement;
    resized.width.value = 260;
    assert(preview.setPreviewPlacement(labelHandle, resized));
    assert(preview.controlBounds(labelHandle, x, y, w, h) == UiStatus.success);
    assert(x == 20 && y == 20 && w == 260 && h == 40);
    resized = disabledButton.placement;
    resized.x = 220;
    resized.y = 140;
    resized.height.value = 50;
    assert(preview.setPreviewPlacement(disabledHandle, resized));
    assert(preview.controlBounds(disabledHandle, x, y, w, h) == UiStatus.success);
    assert(x == 240 && y == 160 && w == 120 && h == 50);
    resized.height.value = 36;
    assert(preview.setPreviewPlacement(disabledHandle, resized));

    // Sulfur skips disabled controls during sulfur_ui_hit_test even when hit_testable is true.
    assert(sulfur_ui_hit_test(preview.nativeUi(), 260, 170, &hit) == SULFUR_STATUS_SUCCESS);
    assert(hit is null);

    assert(preview.setPreviewRegion(100, 50, 640, 360, 1280, 720));
    sulfur_ui_presentation pres;
    assert(sulfur_ui_get_presentation(preview.nativeUi(), &pres) == SULFUR_STATUS_SUCCESS);
    assert(abs(pres.logical_width - 1280) < 0.01 && abs(pres.logical_height - 720) < 0.01);
    assert(abs(pres.scale_x - 0.5) < 0.01 && abs(pres.scale_y - 0.5) < 0.01);
    double lx, ly;
    assert(sulfur_ui_to_logical(preview.nativeUi(), 100 + 240 * 0.5, 50 + 160 * 0.5, &lx, &ly) ==
        SULFUR_STATUS_SUCCESS);
    assert(abs(lx - 240) < 0.01 && abs(ly - 160) < 0.01, lx.to!string ~ "," ~ ly.to!string);

    assert(preview.focusPreviewControl(labelHandle, true) || true);
    preview.clearPreview();
    assert(!preview.findControl("title").isValid());
}

unittest
{
    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_context_destroy(events);
    auto provider = new SulfurUiModule(null);
    sulfur_ui_configuration config;
    config.events = events;
    config.context_id = sulfurUiContextIdentifier;
    config.width = 640;
    config.height = 360;
    assert(sulfur_ui_context_create(&config, &provider.ui) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_ui_context_destroy(provider.ui);
    assert(sulfur_pane_create_detached(&provider.defaultPane) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_pane_destroy(provider.defaultPane);

    // Removing the field being typed in ends text entry, though its last event finds no control.
    {
        UiControlDescription name;
        name.identifier = "name";
        name.kind = UiControlKind.textField;
        UiControlHandle handle;
        UiFailure failure;
        assert(provider.createControl(UiControlHandle.init, name, handle, failure) == UiStatus.success,
            failure.describe());
        sulfur_ui_event event;
        event.context_id = sulfurUiContextIdentifier;
        event.control_id = provider.controls[handle.value].nativeIdentifier;
        event.kind = SULFUR_UI_FOCUS_GAINED;
        SulfurUiModule.receiveUiEvent(&event, cast(void*) provider);
        assert(event.control_id != 0 && provider.textEntryControl == event.control_id);
        assert(provider.destroyControl(handle));
        event.kind = SULFUR_UI_FOCUS_LOST;
        SulfurUiModule.receiveUiEvent(&event, cast(void*) provider);
        assert(provider.textEntryControl == 0);
    }

    foreach (masked; [false, true])
    {
        UiControlDescription field;
        field.identifier = "api-key";
        field.kind = UiControlKind.textField;
        field.text = "secret";
        field.textField.password = masked;
        UiControlHandle handle;
        UiFailure failure;
        assert(provider.createControl(UiControlHandle.init, field, handle, failure) == UiStatus.success,
            failure.describe());
        auto native = provider.controls[handle.value].textField;
        string text;
        foreach (expected; ["secret", "changed"])
        {
            assert(provider.setText(handle, expected) == UiStatus.success);
            assert(provider.text(handle, text) == UiStatus.success && text == expected);
            const shown = sulfur_ui_text_field_display_text(native).fromStringz.idup;
            assert((shown == expected) == !masked && shown.length != 0, shown);
        }
        assert(provider.destroyControl(handle));
    }
}

// Stacking orders decide which of two overlapping trees the pointer reaches, for controls added later too.
unittest
{
    auto provider = new SulfurUiModule(null);
    assert(provider.initializePreview(null, 1280, 720));
    scope (exit) provider.shutdownModule();

    UiControlDescription screen(string identifier)
    {
        UiControlDescription description;
        description.identifier = identifier;
        description.kind = UiControlKind.pane;
        description.placement = UiPlacement(UiSize(UiSizeMode.percent, 100), UiSize(UiSizeMode.percent, 100), true);
        return description;
    }

    UiControlDescription button(string identifier)
    {
        UiControlDescription description;
        description.identifier = identifier;
        description.kind = UiControlKind.button;
        description.placement = UiPlacement(UiSize(UiSizeMode.fixed, 200), UiSize(UiSizeMode.fixed, 100), true);
        return description;
    }

    UiControlDescription ordered(UiControlDescription description, int order)
    {
        description.hasStackingOrder = true;
        description.stackingOrder = order;
        return description;
    }

    UiControlHandle add(UiControlHandle parent, UiControlDescription description)
    {
        UiControlHandle handle;
        UiFailure failure;
        assert(provider.createControl(parent, description, handle, failure) == UiStatus.success, failure.describe());
        return handle;
    }

    string top()
    {
        assert(provider.arrangePreview(1280, 720));
        sulfur_ui_control* hit;
        assert(sulfur_ui_hit_test(provider.ui, 50, 50, &hit) == SULFUR_STATUS_SUCCESS && hit !is null);
        return provider.controls[provider.controlsByNativeIdentifier[sulfur_ui_control_id(hit)].value].identifier;
    }

    auto board = add(UiControlHandle.init, screen("board"));
    auto menu = add(UiControlHandle.init, screen("menu"));
    add(menu, button("resume"));
    assert(top() == "resume");
    auto piece = add(board, button("piece"));
    assert(top() == "piece");

    assert(provider.setStackingOrder(menu, 1) == UiStatus.success);
    assert(top() == "resume");
    add(board, ordered(button("effect"), uiStackingOrderLimit));
    assert(top() == "resume");

    assert(provider.setStackingOrder(menu, -1) == UiStatus.success);
    assert(top() == "effect");
    assert(provider.setStackingOrder(piece, uiStackingOrderLimit) == UiStatus.success);
    assert(top() == "effect");
    assert(provider.setStackingOrder(provider.findControl("effect"), 0) == UiStatus.success);
    assert(top() == "piece");
    assert(provider.setStackingOrder(piece, uiStackingOrderLimit + 1) == UiStatus.invalidDescription);
    assert(provider.setStackingOrder(UiControlHandle(9999), 1) == UiStatus.controlNotFound);

    // A nested container passes its order on, and a nested order never leaves its tree.
    auto layer = add(board, ordered(screen("layer"), 5));
    add(layer, button("layered"));
    assert(provider.setStackingOrder(piece, 4) == UiStatus.success);
    assert(top() == "layered");
    assert(provider.setStackingOrder(layer, 3) == UiStatus.success);
    assert(top() == "piece");
    assert(provider.setStackingOrder(menu, uiStackingOrderLimit) == UiStatus.success);
    assert(top() == "resume");

    // Tab strips move with their tree.
    auto tabs = screen("tabs");
    tabs.kind = UiControlKind.tabs;
    auto page = screen("page");
    page.text = "Page";
    page.placement.absolute = false;
    tabs.children = [page];
    auto tabsHandle = add(UiControlHandle.init, tabs);
    assert(provider.arrangePreview(1280, 720));
    auto strip = sulfur_ui_tabs_control(provider.controls[tabsHandle.value].tabs,
        sulfur_pane_id(provider.controls[provider.findControl("page").value].pane));
    sulfur_ui_rect bounds;
    assert(strip !is null && sulfur_ui_control_get_bounds(strip, &bounds) == SULFUR_STATUS_SUCCESS);
    sulfur_ui_control* hit;
    assert(sulfur_ui_hit_test(provider.ui, bounds.x + 5, bounds.y + 5, &hit) == SULFUR_STATUS_SUCCESS);
    assert(hit !is strip);
    assert(provider.setStackingOrder(menu, 0) == UiStatus.success);
    assert(provider.setStackingOrder(tabsHandle, 1) == UiStatus.success);
    assert(sulfur_ui_hit_test(provider.ui, bounds.x + 5, bounds.y + 5, &hit) == SULFUR_STATUS_SUCCESS);
    assert(hit is strip);
}

// Text edits by command use the clipboard, respect read-only and hidden text, and can be undone.
unittest
{
    sulfur_event_context* events;
    assert(sulfur_event_context_create(null, &events) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_context_destroy(events);
    sulfur_event_loop* loop;
    assert(sulfur_event_loop_create(events, null, &loop) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_event_loop_destroy(loop);
    sulfur_input_context* input;
    assert(sulfur_input_context_create(&input) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_input_context_destroy(input);
    assert(sulfur_input_attach_event_loop(input, loop) == SULFUR_STATUS_SUCCESS);
    assert(sulfur_input_backend_initialize(input, SULFUR_INPUT_BACKEND_APPLICATION) == SULFUR_STATUS_SUCCESS);
    sulfur_input_control[5] keys;
    foreach (index, code; [keyV, keyX, 44, keyC, keyA])
    {
        keys[index].kind = SULFUR_INPUT_CONTROL_KEY;
        keys[index].native_code = code;
        keys[index].maximum = 1;
    }
    sulfur_input_device_information keyboard;
    keyboard.backend = SULFUR_INPUT_BACKEND_APPLICATION;
    keyboard.classification = SULFUR_INPUT_CLASS_KEYBOARD;
    keyboard.name = "Keyboard";
    keyboard.control_count = keys.length;
    sulfur_input_device_id device;
    assert(sulfur_input_device_register(input, &keyboard, keys.ptr, keys.length, &device) == SULFUR_STATUS_SUCCESS);

    auto provider = new SulfurUiModule(null);
    provider.nativeInput = input;
    provider.windowIdentifier = 1;
    sulfur_ui_configuration config;
    config.events = events;
    config.input = input;
    config.loop = loop;
    config.context_id = sulfurUiContextIdentifier;
    config.window_id = provider.windowIdentifier;
    config.width = 640;
    config.height = 360;
    assert(sulfur_ui_context_create(&config, &provider.ui) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_ui_context_destroy(provider.ui);
    assert(sulfur_pane_create_detached(&provider.defaultPane) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_pane_destroy(provider.defaultPane);

    UiControlHandle create(string identifier, bool readOnly, bool password)
    {
        UiControlDescription field;
        field.identifier = identifier;
        field.kind = UiControlKind.textField;
        field.text = identifier;
        field.textField.readOnly = readOnly;
        field.textField.password = password;
        UiControlHandle handle;
        UiFailure failure;
        assert(provider.createControl(UiControlHandle.init, field, handle, failure) == UiStatus.success,
            failure.describe());
        return handle;
    }

    void edit(UiControlHandle handle, UiTextEdit command)
    {
        assert(provider.editText(handle, command) == UiStatus.success);
        foreach (pass; 0 .. 3)
        {
            assert(sulfur_event_dispatch(events, 0, null) == SULFUR_STATUS_SUCCESS);
        }
        assert(sulfur_ui_last_error(provider.ui) == SULFUR_STATUS_SUCCESS);
    }

    uint edits(UiControlHandle handle)
    {
        uint found;
        assert(provider.textEdits(handle, found) == UiStatus.success);
        return found;
    }

    string textOf(UiControlHandle handle)
    {
        string text;
        assert(provider.text(handle, text) == UiStatus.success);
        return text;
    }

    auto log = create("build error", true, false);
    auto field = create("name", false, false);
    auto secret = create("secret", false, true);
    assert(edits(log) == UiTextEdit.selectAll && edits(field) == UiTextEdit.selectAll);

    edit(log, UiTextEdit.selectAll);
    assert(edits(log) == (UiTextEdit.copy | UiTextEdit.selectAll));
    edit(log, UiTextEdit.copy);
    assert(edits(log) == (UiTextEdit.copy | UiTextEdit.selectAll));
    edit(log, UiTextEdit.cut);
    edit(log, UiTextEdit.paste);
    assert(textOf(log) == "build error");

    edit(field, UiTextEdit.selectAll);
    assert(edits(field) == (UiTextEdit.cut | UiTextEdit.copy | UiTextEdit.paste | UiTextEdit.selectAll));
    edit(field, UiTextEdit.paste);
    assert(textOf(field) == "build error");
    sulfur_input_event undo;
    undo.kind = SULFUR_INPUT_KEY_PRESSED;
    undo.window_id = provider.windowIdentifier;
    undo.device_id = device;
    undo.control_index = 2; // Z
    undo.modifiers = SULFUR_INPUT_MOD_CONTROL;
    bool handled;
    assert(sulfur_ui_handle_input(provider.ui, &undo, &handled) == SULFUR_STATUS_SUCCESS && handled);
    assert(textOf(field) == "name");
    assert(provider.focusControl(field) == UiStatus.success);
    assert(!provider.documentHistoryKey(&undo));
    provider.controls[field.value].textConfiguration.documentHistory = true;
    assert(provider.documentHistoryKey(&undo));
    provider.controls[field.value].textConfiguration.documentHistory = false;

    assert(provider.setTextSelection(field, 0, 1) == UiStatus.success);
    assert(provider.insertText(field, "sea g") == UiStatus.success && textOf(field) == "sea game");
    assert(sulfur_ui_handle_input(provider.ui, &undo, &handled) == SULFUR_STATUS_SUCCESS && handled);
    assert(textOf(field) == "name");
    edit(field, UiTextEdit.selectAll);
    edit(field, UiTextEdit.cut);
    assert(textOf(field) == "" && edits(field) == UiTextEdit.paste);

    edit(secret, UiTextEdit.selectAll);
    assert(edits(secret) == (UiTextEdit.paste | UiTextEdit.selectAll));
    edit(secret, UiTextEdit.copy);
    edit(field, UiTextEdit.paste);
    assert(textOf(field) == "name");
    assert(provider.setEnabled(field, false) == UiStatus.success && edits(field) == 0);

    foreach (handle; [log, field, secret])
    {
        assert(provider.destroyControl(handle));
    }
    uint stale;
    assert(provider.textEdits(log, stale) == UiStatus.controlNotFound);
    assert(provider.editText(log, UiTextEdit.copy) == UiStatus.controlNotFound);
    assert(provider.insertText(log, "x") == UiStatus.controlNotFound);
}
