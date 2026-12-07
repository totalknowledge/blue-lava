// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.sulfur_provider;

import bluelava.core.scripting : ScriptBindingProvider, ScriptBindings, ScriptingConfig;
import bluelava.modules.ui.script : ScriptUiApi;
import bluelava.modules.ui.binding : UiBindings;
import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleIdentifier;
import bluelava.modules.ui.api;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;
import std.algorithm.mutation : remove;
import std.algorithm.searching : countUntil;
import std.conv : to;
import std.string : toStringz;

enum sulfurUiModuleIdentifier = "bluelava.ui.sulfur";

/// Sulfur UI context identifier this module creates; Sulfur stamps it on its UI events.
private enum ulong sulfurUiContextIdentifier = 1;

/// A control built from a description: the Sulfur pane of a container, or the Sulfur control,
/// and its place in the described tree.
private struct SulfurControl
{
    UiControlKind kind;
    string identifier;
    UiControlHandle parent;
    UiControlHandle[] children;
    sulfur_pane* pane;
    sulfur_ui_control* label;
    sulfur_ui_button* button;
    sulfur_ui_checkbox* checkbox;
    sulfur_ui_slider* slider;
    ulong nativeIdentifier;
    /// The icon artwork, kept while the control shows it.
    sulfur_visual* icon;

    sulfur_ui_control* nativeControl()
    {
        if (label !is null)
            return label;
        if (button !is null)
            return sulfur_ui_button_control(button);
        if (checkbox !is null)
            return sulfur_ui_checkbox_control(checkbox);
        if (slider !is null)
            return sulfur_ui_slider_control(slider);
        return null;
    }
}

interface SulfurUiAccess
{
    sulfur_ui_context* nativeUi();
}

/// Builds described controls as Sulfur panes and controls inside the window's default pane
/// (AD-24). Sulfur lays them out, draws them, moves focus and dispatches their input; this module
/// only keeps the handle mapping and forwards Sulfur's control events to listeners.
final class SulfurUiModule : EngineModule, ScriptBindingProvider, ModuleLifecycle, SulfurUiAccess, UiCapability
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
    private sulfur_event_subscription[3] controlSubscriptions;
    private size_t controlSubscriptionCount;
    private SulfurControl[ulong] controls;
    private UiControlHandle[ulong] controlsByNativeIdentifier;
    private UiControlHandle[string] controlsByIdentifier;
    private ulong nextControl = 1;
    private UiControlListener[] listeners;

    this(EngineContext context)
    {
        this.context = context;
    }

    ScriptBindings scriptBindings(const ScriptingConfig config)
    {
        import bluelava.core.scripting : ScriptApiSurface;
        if (!config.surfaceEnabled(ScriptApiSurface.ui))
            return ScriptBindings.init;
        auto bindings = new UiBindings(context, this);
        auto api = new ScriptUiApi(context, this, bindings);
        return ScriptBindings(api.functions(), null, &api.release);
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
        config.context_id = sulfurUiContextIdentifier;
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
        const(sulfur_event_type)*[3] controlEventTypes = [&sulfur_ui_event_type,
            &sulfur_ui_checkbox_event_type, &sulfur_ui_slider_event_type];
        sulfur_event_handler_fn[3] controlHandlers = [&receiveActivation, &receiveCheckbox, &receiveSlider];
        foreach (index, eventType; controlEventTypes)
        {
            if (context.registerEvent(eventType, 0, controlHandlers[index], cast(void*) this,
                &controlSubscriptions[controlSubscriptionCount]) != SULFUR_STATUS_SUCCESS)
                return false;
            ++controlSubscriptionCount;
        }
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
        foreach (subscription; controlSubscriptions[0 .. controlSubscriptionCount])
            cast(void) context.unregisterEvent(subscription);
        controlSubscriptionCount = 0;
        foreach (handle; topLevelControls())
            destroyControl(handle);
        listeners = null;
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
        sulfur_pane* parentPane = defaultPane;
        if (parent.isValid())
        {
            SulfurControl* container = parent.value in controls;
            if (container is null || container.pane is null)
            {
                failure = UiFailure(UiStatus.controlNotFound, description.identifier,
                    "the parent is not a live row or column");
                return failure.status;
            }
            parentPane = container.pane;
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
        if (found.label !is null)
            sulfur_ui_label_destroy(found.label);
        sulfur_ui_button_destroy(found.button);
        sulfur_ui_checkbox_destroy(found.checkbox);
        sulfur_ui_slider_destroy(found.slider);
        sulfur_pane_destroy(found.pane);
        if (found.icon !is null)
            sulfur_visual_destroy(found.icon);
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

    UiStatus setText(UiControlHandle control, string text)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.label !is null)
            return result(sulfur_ui_control_set_text(found.label, text.toStringz));
        if (found.button !is null)
            return result(sulfur_ui_button_set_text(found.button, text.toStringz));
        if (found.checkbox !is null)
            return result(sulfur_ui_checkbox_set_text(found.checkbox, text.toStringz));
        return UiStatus.unsupportedOperation;
    }

    UiStatus setValue(UiControlHandle control, double value)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.slider !is null)
            return result(sulfur_ui_slider_set_value(found.slider, value, false));
        if (found.checkbox !is null)
            return result(sulfur_ui_checkbox_set_value(found.checkbox,
                value != 0 ? SULFUR_UI_CHECKBOX_CHECKED : SULFUR_UI_CHECKBOX_UNCHECKED, false));
        return UiStatus.unsupportedOperation;
    }

    UiStatus value(UiControlHandle control, out double value)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.slider !is null)
            return result(sulfur_ui_slider_get_value(found.slider, &value));
        if (found.checkbox !is null)
        {
            sulfur_ui_checkbox_value checked;
            sulfur_status status = sulfur_ui_checkbox_get_value(found.checkbox, &checked);
            value = checked == SULFUR_UI_CHECKBOX_CHECKED ? 1 : 0;
            return result(status);
        }
        return UiStatus.unsupportedOperation;
    }

    UiStatus setEnabled(UiControlHandle control, bool enabled)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.pane !is null)
        {
            foreach (child; found.children)
            {
                UiStatus status = setEnabled(child, enabled);
                if (status != UiStatus.success)
                    return status;
            }
            return UiStatus.success;
        }
        return result(sulfur_ui_control_set_enabled(found.nativeControl(), enabled));
    }

    UiStatus setVisible(UiControlHandle control, bool visible)
    {
        SulfurControl* found = control.value in controls;
        if (found is null)
            return UiStatus.controlNotFound;
        if (found.pane !is null)
            return result(sulfur_pane_set_visible(found.pane, visible));
        return result(sulfur_ui_control_set_visible(found.nativeControl(), visible));
    }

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
        return UiStatus.success;
    }

    /// Builds one described control in `parentPane`, then its children. A failure destroys
    /// whatever this call built.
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
        control.parent = parent;
        sulfur_layout_item item = layoutItem(description.placement);
        sulfur_status status;
        final switch (description.kind)
        {
            case UiControlKind.column:
            case UiControlKind.row:
                status = sulfur_pane_create(windowAccess.nativeWindow(), null, &control.pane);
                if (status == SULFUR_STATUS_SUCCESS)
                {
                    sulfur_pane_layout layout;
                    layout.mode = description.kind == UiControlKind.row ? SULFUR_PANE_LAYOUT_ROW
                        : SULFUR_PANE_LAYOUT_COLUMN;
                    layout.gap = description.gap;
                    layout.padding = sulfur_layout_insets_uniform(description.padding);
                    status = sulfur_pane_set_layout(control.pane, &layout);
                }
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_pane_insert_pane(parentPane, control.pane,
                        sulfur_pane_child_count(parentPane), &item);
                if (status == SULFUR_STATUS_SUCCESS && !description.visible)
                    status = sulfur_pane_set_visible(control.pane, false);
                break;
            case UiControlKind.label:
                status = sulfur_ui_label_create(ui, &control.label);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_control_set_text(control.label, description.text.toStringz);
                break;
            case UiControlKind.button:
                status = sulfur_ui_button_create(ui, &control.button);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_button_set_text(control.button, description.text.toStringz);
                break;
            case UiControlKind.checkbox:
                status = sulfur_ui_checkbox_create(ui, &control.checkbox);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_checkbox_set_text(control.checkbox, description.text.toStringz);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_checkbox_set_value(control.checkbox, description.value != 0
                        ? SULFUR_UI_CHECKBOX_CHECKED : SULFUR_UI_CHECKBOX_UNCHECKED, false);
                break;
            case UiControlKind.slider:
                status = sulfur_ui_slider_create(ui, &control.slider);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_slider_set_range(control.slider, description.minimum, description.maximum);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_slider_set_step(control.slider, description.step);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_slider_set_value(control.slider, description.value, false);
                break;
        }
        sulfur_ui_control* native = control.nativeControl();
        if (native !is null)
        {
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_pane_insert_control(parentPane, native, sulfur_pane_child_count(parentPane), &item);
            if (status == SULFUR_STATUS_SUCCESS && !description.enabled)
                status = sulfur_ui_control_set_enabled(native, false);
            if (status == SULFUR_STATUS_SUCCESS && !description.visible)
                status = sulfur_ui_control_set_visible(native, false);
            if (status == SULFUR_STATUS_SUCCESS && description.identifier.length != 0)
                status = sulfur_ui_control_set_accessibility(native, description.identifier.toStringz, null);
            // Artwork is read through the context's resource providers; Sulfur decodes raster or SVG.
            if (status == SULFUR_STATUS_SUCCESS && description.icon.length != 0)
            {
                status = sulfur_visual_load(context.resources().nativeLocation(description.icon).toStringz,
                    &control.icon);
                if (status == SULFUR_STATUS_SUCCESS)
                    status = sulfur_ui_control_set_icon(native, control.icon, 0, 0);
            }
            if (status == SULFUR_STATUS_SUCCESS && description.skin.length != 0)
            {
                sulfur_ui_artwork artwork;
                artwork.layer = SULFUR_UI_ARTWORK_BACKGROUND;
                artwork.sizing = SULFUR_UI_SKIN_STRETCH;
                status = sulfur_ui_control_set_skin_file(native, &artwork,
                    context.resources().nativeLocation(description.skin).toStringz);
            }
            control.nativeIdentifier = sulfur_ui_control_id(native);
        }

        handle = UiControlHandle(nextControl++);
        controls[handle.value] = control;
        if (control.identifier.length != 0)
            controlsByIdentifier[control.identifier] = handle;
        if (control.nativeIdentifier != 0)
            controlsByNativeIdentifier[control.nativeIdentifier] = handle;
        if (status != SULFUR_STATUS_SUCCESS)
        {
            destroyControl(handle);
            handle = UiControlHandle.init;
            return refuse(UiStatus.failed, to!string(status));
        }

        foreach (childDescription; description.children)
        {
            UiControlHandle child;
            UiStatus childStatus = build(handle, control.pane, childDescription, child, failure);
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
        return UiStatus.success;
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
        item.absolute = placement.absolute;
        item.x = placement.x;
        item.y = placement.y;
        item.align_horizontal = placement.alignHorizontal;
        final switch (placement.horizontal)
        {
            case UiAlignment.start: item.horizontal = SULFUR_LAYOUT_LEFT; break;
            case UiAlignment.center: item.horizontal = SULFUR_LAYOUT_CENTER; break;
            case UiAlignment.end: item.horizontal = SULFUR_LAYOUT_RIGHT; break;
            case UiAlignment.stretch: item.horizontal = SULFUR_LAYOUT_STRETCH_X; break;
        }
        item.align_vertical = placement.alignVertical;
        final switch (placement.vertical)
        {
            case UiAlignment.start: item.vertical = SULFUR_LAYOUT_TOP; break;
            case UiAlignment.center: item.vertical = SULFUR_LAYOUT_MIDDLE; break;
            case UiAlignment.end: item.vertical = SULFUR_LAYOUT_BOTTOM; break;
            case UiAlignment.stretch: item.vertical = SULFUR_LAYOUT_STRETCH_Y; break;
        }
        return item;
    }

    private static UiStatus result(sulfur_status status)
    {
        return status == SULFUR_STATUS_SUCCESS ? UiStatus.success : UiStatus.failed;
    }

    private void notify(ulong nativeIdentifier, UiControlChangeKind kind, double value,
        UiControlKind expectedKind)
    {
        UiControlHandle* handle = nativeIdentifier in controlsByNativeIdentifier;
        if (handle is null || controls[handle.value].kind != expectedKind)
            return;
        UiControlHandle control = *handle;
        foreach (listener; listeners.dup)
            listener.controlChanged(control, kind, value);
    }

    private static extern(C) sulfur_event_flow receiveActivation(const(void)* payload, void* user)
    {
        auto event = cast(const(sulfur_ui_event)*) payload;
        if (event.kind == SULFUR_UI_ACTIVATED)
            forward(user, event.context_id, event.control_id, UiControlChangeKind.activated, 0,
                UiControlKind.button);
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveCheckbox(const(void)* payload, void* user)
    {
        auto event = cast(const(sulfur_ui_checkbox_event)*) payload;
        forward(user, event.context_id, event.control_id, UiControlChangeKind.valueChanged,
            event.value == SULFUR_UI_CHECKBOX_CHECKED ? 1 : 0, UiControlKind.checkbox);
        return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow receiveSlider(const(void)* payload, void* user)
    {
        auto event = cast(const(sulfur_ui_slider_event)*) payload;
        if (event.kind == SULFUR_UI_SLIDER_VALUE_CHANGED)
            forward(user, event.context_id, event.control_id, UiControlChangeKind.valueChanged,
                event.value, UiControlKind.slider);
        return SULFUR_EVENT_CONTINUE;
    }

    private static void forward(void* user, ulong contextIdentifier, ulong nativeIdentifier,
        UiControlChangeKind kind, double value, UiControlKind expectedKind) nothrow
    {
        try
        {
            SulfurUiModule self = cast(SulfurUiModule) user;
            if (self.ui !is null && contextIdentifier == sulfurUiContextIdentifier)
                self.notify(nativeIdentifier, kind, value, expectedKind);
        }
        catch (Exception)
        {
        }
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
    descriptor.description = "Game-described interfaces built with Sulfur UI in the window's default pane.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.requiredDependencies = [sulfurWindowModuleIdentifier, sulfurInputModuleIdentifier];
    descriptor.providedCapabilities = [uiCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurUiModule(context);
    return descriptor;
}
