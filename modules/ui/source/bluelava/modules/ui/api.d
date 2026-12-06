// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.api;

import std.math : isFinite;

enum uiCapability = "bluelava.ui";

/// Identifies a control of one UI provider. Zero is never valid.
struct UiControlHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

/// The controls a game can describe. Containers lay their children out in a column or a row;
/// the toolkit behind the provider does the layout, drawing, focus and input.
enum UiControlKind
{
    column,
    row,
    label,
    button,
    checkbox,
    slider,
}

bool isContainer(UiControlKind kind)
{
    return kind == UiControlKind.column || kind == UiControlKind.row;
}

enum UiSizeMode
{
    content,
    fixed,
    percent,
    fill,
}

/// One dimension of a control in its parent: its content size, a fixed size in logical pixels,
/// a percentage of the parent, or a weighted share of the remaining space.
struct UiSize
{
    UiSizeMode mode;
    double value = 0;
}

enum UiAlignment
{
    start,
    center,
    end,
    stretch,
}

/// How a control sits in its parent's layout. The provider hands it to its toolkit's layout.
/// A top-level interface is placed in the window the same way.
struct UiPlacement
{
    UiSize width;
    UiSize height;
    /// Place at `x`, `y` in the parent instead of in the parent's row or column.
    bool absolute;
    double x = 0;
    double y = 0;
    bool alignHorizontal;
    UiAlignment horizontal;
    bool alignVertical;
    UiAlignment vertical;
}

/// A library-neutral description of a control and its children. Game content and scripts build
/// interfaces from it; every provider builds the same interface with its own toolkit.
struct UiControlDescription
{
    UiControlKind kind;
    /// Names the control so content, scripts and bindings can find it. Unique among a provider's
    /// live controls; empty leaves the control unnamed.
    string identifier;
    /// Label, button and checkbox text.
    string text;
    /// Labels, buttons and checkboxes: resource identifier of raster or vector artwork shown with
    /// the text at its own size. Empty shows none.
    string icon;
    /// Buttons, checkboxes and sliders: resource identifier of raster or vector artwork drawn as the
    /// control's background in place of the theme's. Empty keeps the theme's.
    string skin;
    UiPlacement placement;
    /// Containers only: space between children and around them, in logical pixels.
    double gap = 0;
    double padding = 0;
    /// Sliders: range and step (zero is continuous). Sliders and checkboxes: initial value.
    double minimum = 0;
    double maximum = 100;
    double step = 0;
    double value = 0;
    bool enabled = true;
    bool visible = true;
    UiControlDescription[] children;
}

enum UiStatus
{
    success,
    invalidDescription,
    duplicateIdentifier,
    unsupportedControl,
    controlNotFound,
    unsupportedOperation,
    unavailable,
    failed,
}

/// Why a UI operation failed: the status, the control involved and the toolkit's own diagnostic.
struct UiFailure
{
    UiStatus status;
    string control;
    string reason;

    string describe() const
    {
        string text = "ui";
        if (control.length != 0)
            text ~= " control '" ~ control ~ "'";
        text ~= ": " ~ statusText(status);
        if (reason.length != 0)
            text ~= ": " ~ reason;
        return text;
    }

    private static string statusText(UiStatus status)
    {
        final switch (status)
        {
            case UiStatus.success: return "success";
            case UiStatus.invalidDescription: return "invalid description";
            case UiStatus.duplicateIdentifier: return "duplicate identifier";
            case UiStatus.unsupportedControl: return "unsupported control";
            case UiStatus.controlNotFound: return "control not found";
            case UiStatus.unsupportedOperation: return "unsupported operation";
            case UiStatus.unavailable: return "unavailable";
            case UiStatus.failed: return "failed";
        }
    }
}

/// Checks a description before any provider builds it: only containers have children,
/// identifiers are unique within the description, numbers are finite and slider ranges are valid.
UiStatus validateUiDescription(const UiControlDescription description, out UiFailure failure)
{
    bool[string] identifiers;
    return validateUiControl(description, identifiers, failure);
}

private UiStatus validateUiControl(const UiControlDescription description, ref bool[string] identifiers,
    out UiFailure failure)
{
    UiStatus refuse(UiStatus status, string reason)
    {
        failure = UiFailure(status, description.identifier, reason);
        return status;
    }

    if (description.identifier.length != 0)
    {
        if ((description.identifier in identifiers) !is null)
            return refuse(UiStatus.duplicateIdentifier, "appears more than once");
        identifiers[description.identifier] = true;
    }
    const UiPlacement placement = description.placement;
    foreach (number; [placement.width.value, placement.height.value, placement.x, placement.y,
        description.gap, description.padding, description.minimum, description.maximum,
        description.step, description.value])
    {
        if (!isFinite(number))
            return refuse(UiStatus.invalidDescription, "numbers must be finite");
    }
    if (placement.width.value < 0 || placement.height.value < 0 || description.gap < 0 ||
        description.padding < 0)
        return refuse(UiStatus.invalidDescription, "sizes, gap and padding must not be negative");
    if (!isContainer(description.kind) && description.children.length != 0)
        return refuse(UiStatus.invalidDescription, "only rows and columns have children");
    if (description.kind == UiControlKind.slider &&
        (!(description.minimum < description.maximum) || description.step < 0 ||
            description.value < description.minimum || description.value > description.maximum))
        return refuse(UiStatus.invalidDescription,
            "a slider needs minimum < maximum, a non-negative step and a value in range");
    if (description.kind == UiControlKind.checkbox && description.value != 0 && description.value != 1)
        return refuse(UiStatus.invalidDescription, "a checkbox value is 0 or 1");
    foreach (child; description.children)
    {
        UiStatus status = validateUiControl(child, identifiers, failure);
        if (status != UiStatus.success)
            return status;
    }
    return UiStatus.success;
}

enum UiControlChangeKind
{
    /// A button was activated by pointer, touch, keyboard or controller.
    activated,
    /// A checkbox (0 or 1) or slider changed value through user input.
    valueChanged,
}

/// Receives the user's changes to controls. Programmatic changes made through `UiCapability`
/// are not reported, so a listener that writes a control never hears its own write.
interface UiControlListener
{
    void controlChanged(UiControlHandle control, UiControlChangeKind kind, double value);
}

/// Library-neutral UI capability. A provider builds described controls with its own toolkit,
/// which owns layout, drawing, focus and input dispatch, and reports user changes to listeners.
/// Values are numbers: a checkbox is 0 or 1, a slider is its value. Labels and buttons have text.
interface UiCapability
{
    /// Builds `description` and its children. With an invalid `parent` the control is a new
    /// top-level interface in the window; otherwise it is appended to the container `parent`.
    UiStatus createControl(UiControlHandle parent, const UiControlDescription description,
        out UiControlHandle control, out UiFailure failure);

    /// Destroys the control and its children. False when the control does not exist.
    bool destroyControl(UiControlHandle control);

    /// The live control named `identifier`, or an invalid handle.
    UiControlHandle findControl(string identifier);

    UiStatus controlKind(UiControlHandle control, out UiControlKind kind);
    UiStatus setText(UiControlHandle control, string text);
    UiStatus setValue(UiControlHandle control, double value);
    UiStatus value(UiControlHandle control, out double value);
    UiStatus setEnabled(UiControlHandle control, bool enabled);
    UiStatus setVisible(UiControlHandle control, bool visible);

    void addListener(UiControlListener listener);
    void removeListener(UiControlListener listener);
}
