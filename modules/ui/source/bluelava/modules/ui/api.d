// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.api;

import std.conv : to;
import std.math : isFinite;

/// Optional capability extension for runtime UI and text scaling preferences.
interface UiScaleAccess
{
    UiStatus setUiScale(double scale);
    double uiScale();
    UiStatus setTextScale(double scale);
    double textScale();
    /// Lays the interface out at a reference size and presents it scaled onto the window. Rendering,
    /// layout, pointer hit testing and focus indicators share the presentation transform. A
    /// disabled `scaling` returns to window units.
    UiStatus setLayoutScaling(const UiScaling scaling);
    UiScaling layoutScaling();
}

/// How a scaled interface maps its reference size onto the window.
enum UiScaleMode
{
    /// One logical unit per window unit; the reference area is centered.
    fixed,
    /// Each axis scales independently to fill the window.
    stretch,
    /// The smaller uniform scale; the whole reference area is visible and centered.
    fit,
    /// The larger uniform scale; the reference area covers the window and is cropped.
    fill,
    /// Matches the reference width; the logical height follows the window's aspect ratio.
    width,
    /// Matches the reference height; the logical width follows the window's aspect ratio.
    height,
}

/// Resolution-independent layout of an interface: a reference size and a scale mode.
struct UiScaling
{
    bool enabled;
    double referenceWidth = 0.0;
    double referenceHeight = 0.0;
    UiScaleMode mode = UiScaleMode.fit;
}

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

/// Identifies an instantiated UI definition instance. Zero is never valid.
struct UiInterfaceHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

/// Identifies a selection group of one UI provider. Zero is never valid.
struct UiSelectionGroupHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

/// Largest distance of a control's stacking order from 0, in either direction.
enum int uiStackingOrderLimit = 10_000;

/// Whether `order` is a stacking order a control can take.
bool validUiStackingOrder(long order)
{
    return order >= -uiStackingOrderLimit && order <= uiStackingOrderLimit;
}

/// The controls a game can describe. Containers lay their children out in a column, row, or pane;
/// the toolkit behind the provider does the layout, drawing, focus and input.
enum UiControlKind
{
    column,
    row,
    label,
    button,
    checkbox,
    slider,
    pane,
    radioButton,
    toggleSwitch,
    textField,
    dropdown,
    modal,
    collection,
    progress,
    tabs,
    splitter,
    scrollbar,
}

bool isContainer(UiControlKind kind)
{
    return kind == UiControlKind.column || kind == UiControlKind.row ||
        kind == UiControlKind.pane || kind == UiControlKind.modal ||
        kind == UiControlKind.tabs;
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

enum UiOverflow
{
    clip,
    scroll,
    visible,
}

enum UiTheme
{
    light,
    dark,
}

struct UiColor
{
    float r = 0.0f;
    float g = 0.0f;
    float b = 0.0f;
    float a = 1.0f;
}

struct UiInsets
{
    double left = 0.0;
    double top = 0.0;
    double right = 0.0;
    double bottom = 0.0;

    static UiInsets uniform(double size)
    {
        return UiInsets(size, size, size, size);
    }
}

struct UiRect
{
    double x = 0.0;
    double y = 0.0;
    double width = 0.0;
    double height = 0.0;
}

enum UiContentLayout
{
    textOnly,
    imageOnly,
    imageBeforeText,
    imageAfterText,
    imageAboveText,
    imageBelowText,
}

enum UiContentAlignment
{
    start,
    center,
    end,
}

enum UiIndicatorPlacement
{
    leading,
    trailing,
    above,
    below,
}

/// Size of a checkbox indicator and the space between it and the label, in logical pixels.
struct UiIndicatorGeometry
{
    double width = 18.0;
    double height = 18.0;
    double radius = 4.0;
    double borderWidth = 1.0;
    double gap = 8.0;
    double markWidth = 2.0;
}

/// Track thickness and handle size of a slider, in logical pixels.
struct UiSliderGeometry
{
    double trackThickness = 6.0;
    double handleWidth = 18.0;
    double handleHeight = 18.0;
}

enum UiSkinSizing
{
    stretch,
    contain,
    cover,
    natural,
    nineSlice,
}

enum UiArtworkLayer
{
    background,
    indicator,
    selectionMark,
    track,
    thumb,
    trackContent,
    overlay,
    focus,
    decrement,
    increment,
    /// The list a dropdown opens. Its artwork is the whole SVG document, so the element is not used.
    popup,
}

enum UiArtworkAppearance
{
    normal,
    hovered,
    pressed,
    disabled,
}

struct UiSkinDescription
{
    UiArtworkLayer layer = UiArtworkLayer.background;
    bool selected;
    UiArtworkAppearance appearance = UiArtworkAppearance.normal;
    string resource;
    string elementId;
    UiSkinSizing sizing = UiSkinSizing.stretch;
    UiInsets nineSlice;
}

enum UiHitShape
{
    rectangle,
    rounded,
    ellipse,
    svgAlpha,
}

enum UiStyleVariant
{
    standard,
    suggested,
    destructive,
    flat,
    pill,
    circular,
}

enum UiVisualState
{
    normal,
    selected,
    hovered,
    pressed,
    disabled,
    selectedHovered,
    selectedPressed,
    focus,
}

enum UiStyleField : uint
{
    none = 0,
    background = 1U << 0,
    border = 1U << 1,
    text = 1U << 2,
    imageTint = 1U << 3,
    focus = 1U << 4,
    radius = 1U << 5,
    opacity = 1U << 6,
    fontSize = 1U << 7,
    padding = 1U << 8,
    gap = 1U << 9,
    minSize = 1U << 10,
    focusWidth = 1U << 11,
    font = 1U << 12,
    textShadow = 1U << 13,
}

struct UiStyleStateOverride
{
    /// Resource identifier of the TrueType or OpenType font used for the control's text when
    /// `fields` includes `UiStyleField.font`.
    string font;
    UiVisualState state = UiVisualState.normal;
    uint fields;
    UiColor background;
    UiColor border;
    UiColor text;
    UiColor imageTint;
    UiColor focus;
    double radius = 0.0;
    double opacity = 1.0;
    double fontSize = 14.0;
    double paddingX = 0.0;
    double paddingY = 0.0;
    double gap = 0.0;
    double minWidth = 0.0;
    double minHeight = 0.0;
    double focusWidth = 0.0;
    /// Shadow drawn behind the text when `fields` includes `UiStyleField.textShadow`. Offsets and
    /// blur radius are in logical pixels.
    UiColor textShadowColor;
    double textShadowOffsetX = 0.0;
    double textShadowOffsetY = 0.0;
    double textShadowBlur = 0.0;
}

struct UiStyle
{
    UiStyleVariant variant = UiStyleVariant.standard;
    UiStyleStateOverride[] states;
}

struct UiPaneAppearance
{
    UiColor background;
    UiColor border;
    float radius = 0.0f;
    float opacity = 1.0f;
}

enum UiAccessibilityRole
{
    generic,
    label,
    button,
    checkbox,
    slider,
    radioButton,
    toggleSwitch,
    menuButton,
    menuItem,
    combobox,
    option,
    separator,
    tab,
    splitter,
    scrollbar,
    textField,
    list,
    listItem,
    tree,
    treeItem,
    progress,
}

struct UiAccessibilityInfo
{
    UiAccessibilityRole role = UiAccessibilityRole.generic;
    string name;
    string description;
    UiRect bounds;
    bool enabled;
    bool visible;
    bool focused;
    bool selected;
    bool mixed;
    bool canActivate;
    bool hasNumericValue;
    double minimumValue = 0.0;
    double maximumValue = 0.0;
    double currentValue = 0.0;
    double stepSize = 0.0;
    bool vertical;
    ulong groupId;
    size_t positionInGroup;
    size_t groupSize;
}

// -----------------------------------------------------------------------------
// Selection groups, checkboxes, sliders
// -----------------------------------------------------------------------------

enum UiSelectionPolicy
{
    required,
    optional,
}

enum UiSelectionArrows
{
    none,
    horizontal,
    vertical,
    both,
}

struct UiSelectionGroupDescription
{
    string identifier;
    UiSelectionPolicy policy = UiSelectionPolicy.required;
    bool multiple;
    UiSelectionArrows navigationArrows = UiSelectionArrows.both;
    bool wrapNavigation = true;
}

enum UiCheckboxState
{
    unchecked = 0,
    checked = 1,
    indeterminate = 2,
}

enum UiSliderOrientation
{
    horizontal,
    vertical,
}

enum UiSliderUpdateMode
{
    live,
    commitOnRelease,
}

enum UiSliderTrackClick
{
    jump,
    page,
}

// -----------------------------------------------------------------------------
// Text input
// -----------------------------------------------------------------------------

enum UiTextWrap
{
    word,
    character,
    none,
}

enum UiTextPurpose
{
    general,
    multiline,
    number,
    decimal,
    telephone,
    email,
    url,
    password,
    pin,
    search,
}

enum UiTextHint : uint
{
    none = 0,
    autocorrect = 1U << 0,
    spellcheck = 1U << 1,
    capitalization = 1U << 2,
    completion = 1U << 3,
    sensitive = 1U << 4,
    hiddenText = 1U << 5,
}

/// A colored range of a text field's text: `length` bytes starting at byte `offset`.
struct UiTextRange
{
    size_t offset;
    size_t length;
    UiColor color;
}

struct UiTextFieldConfig
{
    bool multiline;
    bool readOnly;
    bool insertTab;
    size_t minLines;
    size_t maxLines;
    size_t maxCharacters;
    double lineHeight = 0.0;
    UiTextWrap wrap = UiTextWrap.word;
    string placeholder;
    UiTextPurpose purpose = UiTextPurpose.general;
    uint hints;
    bool password;
    /// Global input actions own undo and redo for this field.
    bool documentHistory;
}

// -----------------------------------------------------------------------------
// Dropdowns
// -----------------------------------------------------------------------------

enum UiDropdownKind
{
    menu,
    select,
    typeahead,
}

enum UiDropdownItemFlag : uint
{
    none = 0,
    disabled = 1U << 0,
    separator = 1U << 1,
    checked = 1U << 2,
    keepOpen = 1U << 3,
}

struct UiDropdownItem
{
    ulong id;
    ulong parentId;
    ulong value;
    string label;
    string shortcut;
    string icon;
    uint flags;
}

struct UiDropdownChoice
{
    ulong itemId;
    ulong value;
    string label;
    bool custom;
}

// -----------------------------------------------------------------------------
// Modals & Cards
// -----------------------------------------------------------------------------

enum UiModalVariant
{
    tooltip,
    dialog,
    card,
    popover,
    notification,
}

enum UiModalTone
{
    information,
    success,
    warning,
    error,
    confirmation,
}

enum UiModalActivation : uint
{
    none = 0,
    onHover = 1U << 0,
    onFocus = 1U << 1,
    onClick = 1U << 2,
}

enum UiModalPosition
{
    explicitPosition,
    anchored,
    pointer,
    centered,
}

enum UiModalSide
{
    above,
    below,
    left,
    right,
}

enum UiModalAlignment
{
    start,
    center,
    end,
}

enum UiModalCloseReason
{
    programmatic,
    outside,
    escape,
    controller,
    parent,
    owner,
    timeout,
    action,
}

struct UiModalAppearance
{
    UiColor background = UiColor(0.14f, 0.16f, 0.22f, 1.0f);
    UiColor border = UiColor(0.32f, 0.36f, 0.46f, 1.0f);
    double borderThickness = 1.0;
    double cornerRadius = 8.0;
    UiInsets padding = UiInsets(12.0, 12.0, 12.0, 12.0);
    bool shadow = true;
    bool dimBackground;
    UiColor dimColor = UiColor(0.0f, 0.0f, 0.0f, 0.45f);
}

struct UiModalDismissal
{
    bool outsidePress = true;
    bool escape = true;
    bool controllerCancel = true;
    bool ownerDestruction = true;
    bool windowLostFocus;
    bool consumeOutsidePress = true;
    bool clickThrough;
}

struct UiModalBoundaryBehavior
{
    bool flip = true;
    bool shift = true;
    bool restrictDimensions;
    bool allowOverflow;
}

struct UiModalActionDescription
{
    ulong id;
    string label;
    bool defaultAction;
    bool cancel;
    bool closes = true;
}

enum UiFileSelectorMode { none, file, directory }

/// A filesystem selector owns its dialog contents. On modalClosed the event text
/// holds a confirmed absolute path, or is empty if the user cancelled.
struct UiFileSelector
{
    UiFileSelectorMode mode;
    string initialDirectory;
    const(string)[] extensions; // Dotted file suffixes. An empty list accepts all files.

    bool acceptsFile(scope const(char)[] name) const nothrow @nogc
    {
        import std.ascii : toLower;
        if (mode != UiFileSelectorMode.file)
            return false;
        foreach (suffix; extensions)
        {
            if (suffix.length == 0 || suffix.length > name.length)
                continue;
            auto tail = name[$ - suffix.length .. $];
            size_t i;
            while (i < suffix.length && toLower(tail[i]) == toLower(suffix[i]))
                ++i;
            if (i == suffix.length)
                return true;
        }
        return extensions.length == 0;
    }
}

struct UiModalConfig
{
    UiModalVariant variant = UiModalVariant.dialog;
    UiModalTone tone = UiModalTone.information;
    uint activation;
    string title;
    string text;
    string icon;
    string image;
    ulong openDelayNanoseconds;
    ulong closeDelayNanoseconds;
    ulong timeoutNanoseconds;
    ulong animationNanoseconds;
    bool blocking = true;
    bool passive;
    bool acquireFocus = true;
    bool dimBackground;
    bool outsidePress;
    bool followPointer;
    bool anchorIndicator;
    bool pauseOnHover;
    bool stackNotifications;
    bool closeButton;
    bool draggable;
    bool resizable;
    bool openInitially;
    UiModalPosition position = UiModalPosition.centered;
    double positionX = 0.0;
    double positionY = 0.0;
    UiModalSide anchorSide = UiModalSide.below;
    UiModalAlignment anchorAlignment = UiModalAlignment.center;
    double anchorSpacing = 4.0;
    double offsetX = 0.0;
    double offsetY = 0.0;
    bool contentSized = true;
    bool hasAppearance;
    UiModalAppearance appearance;
    bool hasDismissal;
    UiModalDismissal dismissal;
    bool hasBoundaryBehavior;
    UiModalBoundaryBehavior boundaryBehavior;
    string svgSkin;
    UiSkinSizing svgSizing = UiSkinSizing.nineSlice;
    UiInsets svgNineSlice;
    UiFileSelector fileSelector;
}

// -----------------------------------------------------------------------------
// Pane decorations
// -----------------------------------------------------------------------------

enum UiPaneEdge
{
    top,
    bottom,
    left,
    right,
}

struct UiTabsConfig
{
    UiPaneEdge edge = UiPaneEdge.top;
    double stripSize = 32.0;
    double tabLength = 0.0;
    UiContentAlignment alignment = UiContentAlignment.start;
    bool dragReorder;
}

struct UiTabItemConfig
{
    string label;
    string icon;
    bool disabled;
    bool closable;
}

struct UiSplitterConfig
{
    double thickness = 6.0;
    double hitSize = 10.0;
    double keyboardStep = 16.0;
    bool preview;
    bool fixed;
    bool collapsible;
    bool resettable = true;
}

enum UiScrollbarVisibility
{
    automatic,
    always,
    hidden,
}

struct UiScrollbarConfig
{
    UiScrollbarVisibility visibility = UiScrollbarVisibility.automatic;
    double thickness = 12.0;
    double minimumThumb = 24.0;
    double thumbInset = 2.0;
    double step = 28.0;
    bool overlay;
    bool buttons;
}

// -----------------------------------------------------------------------------
// Collections (lists and trees)
// -----------------------------------------------------------------------------

enum UiCollectionActivation
{
    enter,
    singleClick,
    doubleClick,
}

enum UiCollectionItemFlag : uint
{
    none = 0,
    disabled = 1U << 0,
    branch = 1U << 1,
    lazyChildren = 1U << 2,
    checkbox = 1U << 3,
    checked = 1U << 4,
}

struct UiCollectionItem
{
    ulong id;
    ulong parentId;
    ulong value;
    string text;
    string icon;
    string image;
    double extent = 0.0;
    uint flags;
    UiControlDescription[] content;
}

struct UiCollectionConfig
{
    bool tree;
    bool horizontal;
    bool multiple;
    bool allowEmpty = true;
    bool alternating;
    bool separators;
    bool connectors;
    bool dragReorder;
    double itemExtent = 28.0;
    double spacing = 2.0;
    double indentation = 18.0;
    UiCollectionActivation activation = UiCollectionActivation.doubleClick;
    string emptyText;
    string branchIcon;
    string leafIcon;
}

// -----------------------------------------------------------------------------
// Progress and Activity
// -----------------------------------------------------------------------------

enum UiProgressMode
{
    determinate,
    indeterminate,
    spinner,
}

enum UiProgressState
{
    normal,
    active,
    paused,
    completed,
    warning,
    error,
}

enum UiProgressLabel
{
    text,
    percent,
    number,
}

struct UiProgressConfig
{
    UiProgressMode mode = UiProgressMode.determinate;
    UiProgressState state = UiProgressState.normal;
    UiProgressLabel label = UiProgressLabel.percent;
    double minimum = 0.0;
    double maximum = 100.0;
    double value = 0.0;
    double thickness = 0.0;
    ulong transitionNanoseconds;
    ulong periodNanoseconds;
    bool vertical;
    bool reversed;
    bool running = true;
}

// -----------------------------------------------------------------------------
// Placement and complete control description
// -----------------------------------------------------------------------------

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
    double shrink = 0;
    bool reserveHidden;
}

/// How a control moves after reaching the end of its path.
enum UiMotionRepeat { once, loop, pingPong }

/// Linear offsets in logical pixels from the control's normal layout, timed in seconds per leg.
struct UiMotion
{
    bool enabled;
    double startX = 0;
    double startY = 0;
    double endX = 0;
    double endY = 0;
    double duration = 1;
    UiMotionRepeat repeat;

    bool valid() const
    {
        import std.math : abs;
        return abs(startX) <= int.max && abs(startY) <= int.max && abs(endX) <= int.max &&
            abs(endY) <= int.max && isFinite(duration) && duration > 0 &&
            repeat >= UiMotionRepeat.min && repeat <= UiMotionRepeat.max;
    }

    double[2] offset(double seconds) const
    {
        if (!enabled)
        {
            return [0.0, 0.0];
        }
        double elapsed = seconds > 0 ? seconds : 0;
        double progress;
        final switch (repeat)
        {
            case UiMotionRepeat.once:
                progress = elapsed >= duration ? 1 : elapsed / duration;
                break;
            case UiMotionRepeat.loop:
                progress = (elapsed % duration) / duration;
                break;
            case UiMotionRepeat.pingPong:
                progress = (elapsed % (2 * duration)) / duration;
                if (progress > 1)
                {
                    progress = 2 - progress;
                }
                break;
        }
        return [startX * (1 - progress) + endX * progress, startY * (1 - progress) + endY * progress];
    }
}

/// A library-neutral description of a control and its children. Game content and scripts build
/// interfaces from it; every provider builds the same interface with its own toolkit.
struct UiControlDescription
{
    UiControlKind kind;
    /// Names the control so content, scripts and bindings can find it. Unique among a provider's
    /// live controls (or within an interface instance); empty leaves the control unnamed.
    string identifier;
    /// Label, button, checkbox, radio, switch, dropdown, progress, or text field text.
    string text;
    /// Resource identifier of raster or vector icon artwork shown with the text.
    string icon;
    /// Resource identifier of raster or vector artwork drawn as the control's background skin.
    string skin;
    UiPlacement placement;
    /// Containers only: space between children and around them, in logical pixels.
    double gap = 0;
    double padding = 0;
    /// Sliders and progress: range and step (zero is continuous). Sliders, checkboxes, switches,
    /// and progress: initial value.
    double minimum = 0;
    double maximum = 100;
    double step = 0;
    double value = 0;
    bool enabled = true;
    bool visible = true;
    UiControlDescription[] children;

    // Extended common content, presentation, layout, hit-testing, and accessibility properties
    string image;
    double iconWidth = 0;
    double iconHeight = 0;
    double imageWidth = 0;
    double imageHeight = 0;
    bool hasContentLayout;
    UiContentLayout contentLayout = UiContentLayout.imageBeforeText;
    bool hasContentAlignment;
    UiContentAlignment contentHorizontal = UiContentAlignment.start;
    UiContentAlignment contentVertical = UiContentAlignment.center;
    bool hasIndicatorPlacement;
    UiIndicatorPlacement indicatorPlacement = UiIndicatorPlacement.leading;
    UiTextWrap textWrap = UiTextWrap.none;
    bool selected;

    bool hasFocusable;
    bool focusable = true;
    bool hasAcceptsInput;
    bool acceptsInput = true;
    bool hasHitTestable;
    bool hitTestable = true;
    UiHitShape hitShape = UiHitShape.rectangle;
    double hitRadius = 0;
    string hitSvg;
    string hitSvgElement;
    ubyte hitSvgAlphaThreshold = 1;
    bool hasNavigationOrder;
    int navigationOrder;
    /// Higher orders draw on top and receive pointer input first. The order of a control without a
    /// parent, such as the root of an interface, places it and everything in it among the other
    /// controls without a parent. The order of a nested control places it within that tree, and its
    /// descendants share it unless they set their own. Controls with the same order draw in the order
    /// they were created. Must satisfy `validUiStackingOrder`.
    bool hasStackingOrder;
    int stackingOrder;

    double minWidth = 0;
    double minHeight = 0;
    double maxWidth = 0;
    double maxHeight = 0;
    double preferredWidth = 0;
    double preferredHeight = 0;

    bool hasPaddingInsets;
    UiInsets paddingInsets;
    bool hasMarginInsets;
    UiInsets marginInsets;
    bool hasBorder;
    UiInsets borderInsets;
    UiColor borderColor;

    double lineGap = 0;
    bool wrap;
    UiOverflow overflow = UiOverflow.clip;
    UiAlignment paneHorizontal = UiAlignment.start;
    UiAlignment paneVertical = UiAlignment.start;
    bool connectedButtons;
    bool hasPaneAppearance;
    UiPaneAppearance paneAppearance;
    bool isCard;

    bool hasStyle;
    UiStyle style;
    UiSkinDescription[] skins;

    string accessibilityName;
    string accessibilityDescription;

    // Button & Selection
    bool toggle;
    bool defaultAction;
    string selectionGroup;
    ulong repeatDelayNanoseconds;
    ulong repeatIntervalNanoseconds;

    // Checkbox
    bool threeState;
    UiCheckboxState checkboxState = UiCheckboxState.unchecked;
    bool hasIndicatorGeometry;
    UiIndicatorGeometry indicatorGeometry;

    // Switch
    string trackTextOff;
    string trackTextOn;
    ulong transitionNanoseconds;

    // Slider
    UiSliderOrientation sliderOrientation = UiSliderOrientation.horizontal;
    bool reversed;
    UiSliderUpdateMode sliderUpdateMode = UiSliderUpdateMode.live;
    UiSliderTrackClick sliderTrackClick = UiSliderTrackClick.jump;
    double keyboardIncrement = 0;
    double pageIncrement = 0;
    double wheelIncrement = 0;
    uint tickCount;
    bool tickLabels;
    bool showValueDisplay;
    bool hasSliderGeometry;
    UiSliderGeometry sliderGeometry;

    // Text field
    UiTextFieldConfig textField;

    // Dropdown
    UiDropdownKind dropdownKind = UiDropdownKind.select;
    UiDropdownItem[] dropdownItems;
    bool allowEmptySelection;
    bool allowCustomValue;
    bool asyncItems;
    double popupMaxHeight = 0;
    ulong selectedItemId;
    /// Style of the rows in the dropdown's list, when `hasDropdownItemStyle` is set. The list's own
    /// artwork is a skin on the `popup` layer.
    bool hasDropdownItemStyle;
    UiStyle dropdownItemStyle;

    // Modal
    UiModalConfig modal;
    string modalAnchorControl;
    string modalAnchorPane;
    UiModalActionDescription[] modalActions;
    UiControlDescription[] modalHeader;
    UiControlDescription[] modalBody;
    UiControlDescription[] modalFooter;

    // Collection
    UiCollectionConfig collection;
    UiCollectionItem[] collectionItems;

    // Progress
    UiProgressConfig progress;

    // Pane decorations
    UiTabsConfig tabs;
    UiTabItemConfig[] tabItems;
    UiSplitterConfig splitter;
    string splitterFirst;
    string splitterSecond;
    UiScrollbarConfig scrollbar;
    bool scrollbarVertical = true;
    string scrollbarTarget;

    UiMotion motion;
}

// -----------------------------------------------------------------------------
// Wardrobe UI Definitions (Section 15)
// -----------------------------------------------------------------------------

enum UiDefinitionValueKind
{
    none,
    boolean,
    signedInteger,
    unsignedInteger,
    floatingPoint,
    stringValue,
    enumeration,
}

struct UiDefinitionValue
{
    UiDefinitionValueKind kind = UiDefinitionValueKind.none;
    bool booleanValue;
    long signedValue;
    ulong unsignedValue;
    double floatingValue = 0.0;
    string stringValue;
}

enum UiDefinitionBindingTargetKind
{
    componentProperty,
    domainState,
    configuration,
    userPreference,
    scriptValue,
    pendingPreference,
    effectiveSetting,
}

enum UiDefinitionBindingProperty
{
    automatic,
    value,
    text,
    visible,
    enabled,
    selected,
    progress,
    selection,
    multiSelection,
    collectionItems,
}

enum UiDefinitionBindingDirection
{
    display,
    edit,
    both,
}

struct UiDefinitionBinding
{
    string controlIdentifier;
    UiDefinitionBindingTargetKind targetKind = UiDefinitionBindingTargetKind.componentProperty;
    string domainIdentifier;
    ulong entity;
    string entityName;
    string componentType;
    string property;
    string settingIdentifier;
    UiDefinitionBindingDirection direction = UiDefinitionBindingDirection.both;
    UiDefinitionBindingProperty controlProperty = UiDefinitionBindingProperty.automatic;
    UiDefinitionValue activationValue;
}

enum UiActionKind
{
    gameplay,
    showScreen,
    quit,
    loadScene,
    pushOverlay,
    popOverlay,
    back,
    showControl,
    hideControl,
    toggleControl,
    enableControl,
    disableControl,
    playAnimation,
    stopAnimation,
    resetAnimation,
    playSound,
    setState,
    toggleState,
    resetState,
    handler,
    newGame,
    continueGame,
    returnToMainMenu,
    pauseGame,
    resumeGame,
    togglePause,
    applySettings,
    discardSettings,
    resetSettings,
}

/// Returns true when `kind` targets a UI control identifier inside the same interface.
bool isControlFlowAction(UiActionKind kind)
{
    switch (kind)
    {
        case UiActionKind.showControl:
        case UiActionKind.hideControl:
        case UiActionKind.toggleControl:
        case UiActionKind.enableControl:
        case UiActionKind.disableControl:
        case UiActionKind.playAnimation:
        case UiActionKind.stopAnimation:
        case UiActionKind.resetAnimation:
            return true;
        default:
            return false;
    }
}

/// Returns true when `kind` targets a control's motion playback.
bool isAnimationFlowAction(UiActionKind kind)
{
    return kind == UiActionKind.playAnimation ||
        kind == UiActionKind.stopAnimation ||
        kind == UiActionKind.resetAnimation;
}

/// Returns true when `kind` targets a state variable, setting, or component property.
bool isStateFlowAction(UiActionKind kind)
{
    return kind == UiActionKind.setState ||
        kind == UiActionKind.toggleState ||
        kind == UiActionKind.resetState;
}

struct UiDefinitionAction
{
    string controlIdentifier;
    UiEventKind triggerEvent = UiEventKind.activated;
    string actionIdentifier;
    double scalarValue = 1.0;
    ulong owner;
    bool useControlValue;
    UiActionKind kind;
    string screen;
    /// Target identifier or resource for declarative UI Flow actions (control ID, scene/domain,
    /// audio resource, or state target such as `setting:<id>`, `state:<key>`, `domain:<id>:<prop>`,
    /// or `entity:<domain>:<name>:<component>:<prop>`).
    string target;
    /// String-encoded parameter for `setState`, or function name for an ordered script handler.
    string value;
}

struct UiDefinitionHandler
{
    string controlIdentifier;
    UiEventKind triggerEvent = UiEventKind.activated;
    string scriptIdentifier;
    string handlerFunction;
}

/// Ambient sound scheduled randomly while a UI screen instance is visible.
struct UiAmbientSound
{
    string resource;
    double minIntervalSeconds = 5.0;
    double maxIntervalSeconds = 15.0;
}

/// Structured game-defined UI definition stored in Wardrobe at `@ui:<identifier>`.
struct UiDefinition
{
    string identifier;
    string displayName;
    string description;
    string theme;
    UiControlDescription root;
    UiSelectionGroupDescription[] selectionGroups;
    UiDefinitionBinding[] bindings;
    UiDefinitionAction[] actions;
    UiDefinitionHandler[] scriptHandlers;
    string[] scripts;
    string domainIdentifier;
    string presentationIdentifier;
    /// Optional reference size and scale mode the interface is laid out and presented with.
    UiScaling scaling;
    /// Occasional non-overlapping ambient sounds active only while this screen is visible.
    UiAmbientSound[] ambientSounds;
}

/// Reads structured UI definitions from a storage provider (implemented by Wardrobe).
interface UiDefinitionProvider
{
    bool uiDefinitionExists(string identifier);
    bool loadUiDefinition(string identifier, out UiDefinition definition, out string error);
    bool listUiDefinitions(out string[] identifiers, out string error);
}

// -----------------------------------------------------------------------------
// Status, Validation, Events
// -----------------------------------------------------------------------------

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
        string statusLabel;
        final switch (status)
        {
            case UiStatus.success: statusLabel = "ok"; break;
            case UiStatus.invalidDescription: statusLabel = "invalid description"; break;
            case UiStatus.duplicateIdentifier: statusLabel = "duplicate identifier"; break;
            case UiStatus.unsupportedControl: statusLabel = "unsupported control"; break;
            case UiStatus.controlNotFound: statusLabel = "control not found"; break;
            case UiStatus.unsupportedOperation: statusLabel = "unsupported operation"; break;
            case UiStatus.unavailable: statusLabel = "unavailable"; break;
            case UiStatus.failed: statusLabel = "failed"; break;
        }
        if (status != UiStatus.success)
            text ~= ": " ~ statusLabel;
        if (reason.length != 0)
            text ~= ": " ~ reason;
        return text;
    }
}

/// Whether `resource` names a safe `@audio:` resource identifier.
bool validUiAudioResource(string resource)
{
    import std.string : indexOf;
    auto marker = resource.indexOf("@audio:");
    return marker >= 0 && marker + 7 < resource.length && resource.indexOf('\0') < 0 &&
        resource.indexOf("..") < 0;
}

/// Whether an ambient sound references a valid `@audio:` resource and finite non-degenerate interval.
bool validUiAmbientSound(const UiAmbientSound sound)
{
    return validUiAudioResource(sound.resource) &&
        isFinite(sound.minIntervalSeconds) && isFinite(sound.maxIntervalSeconds) &&
        sound.minIntervalSeconds >= 0.0 && sound.maxIntervalSeconds >= sound.minIntervalSeconds &&
        sound.maxIntervalSeconds > 0.0;
}

/// Whether `scaling` is disabled or has a finite, positive reference size.
bool validUiScaling(const UiScaling scaling)
{
    return !scaling.enabled || (isFinite(scaling.referenceWidth) && isFinite(scaling.referenceHeight) &&
        scaling.referenceWidth > 0 && scaling.referenceHeight > 0);
}

/// Checks a description before any provider builds it: only containers have children,
/// identifiers are unique within the description, numbers are finite and control ranges are valid.
UiStatus validateUiDescription(const UiControlDescription description, out UiFailure failure)
{
    UiControlKind[string] identifiers;
    return validateUiControl(description, identifiers, failure);
}

UiStatus validateUiDefinition(const UiDefinition definition, out UiFailure failure)
{
    if (definition.identifier.length == 0)
    {
        failure = UiFailure(UiStatus.invalidDescription, "", "UI definition requires an identifier");
        return failure.status;
    }
    if (!validUiScaling(definition.scaling))
    {
        failure = UiFailure(UiStatus.invalidDescription, definition.identifier,
            "UI scaling needs a finite, positive reference width and height");
        return failure.status;
    }
    foreach (ref ambient; definition.ambientSounds)
    {
        if (!validUiAmbientSound(ambient))
        {
            failure = UiFailure(UiStatus.invalidDescription, definition.identifier,
                "an ambient sound requires a valid @audio: resource and finite interval with 0 <= min <= max and max > 0");
            return failure.status;
        }
    }
    bool[string] groups;
    foreach (ref g; definition.selectionGroups)
    {
        if (g.identifier.length == 0)
        {
            failure = UiFailure(UiStatus.invalidDescription, definition.identifier,
                "selection group requires an identifier");
            return failure.status;
        }
        if ((g.identifier in groups) !is null)
        {
            failure = UiFailure(UiStatus.duplicateIdentifier, g.identifier,
                "duplicate selection group identifier");
            return failure.status;
        }
        groups[g.identifier] = true;
    }
    UiControlKind[string] controls;
    auto status = validateUiControl(definition.root, controls, failure);
    if (status != UiStatus.success)
    {
        return status;
    }
    bool[string] animatedControls;
    collectAnimatedControls(definition.root, animatedControls);
    foreach (ref action; definition.actions)
    {
        if (action.kind == UiActionKind.gameplay)
        {
            continue;
        }
        auto kind = action.controlIdentifier in controls;
        if (kind is null || *kind != UiControlKind.button || action.triggerEvent != UiEventKind.activated)
        {
            failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                "a UI flow or quit action requires an existing button and the activated event");
            return failure.status;
        }
        if (action.kind == UiActionKind.showScreen || action.kind == UiActionKind.pushOverlay ||
            (action.kind == UiActionKind.popOverlay && action.screen.length != 0))
        {
            import std.string : indexOf;
            auto marker = action.screen.indexOf("@ui:");
            if (marker < 0 || marker + 4 == action.screen.length || action.screen.indexOf('\0') >= 0 ||
                action.screen.indexOf("..") >= 0 || action.screen[marker + 4 .. $] == definition.identifier)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "select a different @ui: resource to show");
                return failure.status;
            }
        }
        else if (action.kind == UiActionKind.loadScene)
        {
            import std.string : indexOf;
            if (action.target.length == 0 || action.target.indexOf('\0') >= 0 || action.target.indexOf("..") >= 0)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "a loadScene action requires a valid domain or scene target");
                return failure.status;
            }
        }
        else if (isControlFlowAction(action.kind))
        {
            if (action.target.length == 0 || (action.target in controls) is null)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "flow action target control '" ~ action.target ~ "' does not exist");
                return failure.status;
            }
            if (isAnimationFlowAction(action.kind) && (action.target in animatedControls) is null)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "animation action target control '" ~ action.target ~ "' has no motion configured");
                return failure.status;
            }
        }
        else if (action.kind == UiActionKind.handler)
        {
            if (!action.target.length || !action.value.length)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "a handler action requires a script and function");
                return failure.status;
            }
        }
        else if (action.kind == UiActionKind.playSound)
        {
            if (!validUiAudioResource(action.target))
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "a playSound action requires a valid @audio: resource");
                return failure.status;
            }
        }
        else if (isStateFlowAction(action.kind))
        {
            import std.string : indexOf;
            if (action.target.length == 0 || action.target.indexOf('\0') >= 0)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "a state action requires a target field");
                return failure.status;
            }
        }
        else if (action.kind == UiActionKind.resetSettings)
        {
            import std.string : indexOf;
            if (action.target.indexOf('\0') >= 0)
            {
                failure = UiFailure(UiStatus.invalidDescription, action.controlIdentifier,
                    "a resetSettings action requires a valid category name or empty target");
                return failure.status;
            }
        }
    }
    return UiStatus.success;
}

private void collectAnimatedControls(const UiControlDescription description, ref bool[string] animated)
{
    if (description.identifier.length != 0 && description.motion.enabled)
    {
        animated[description.identifier] = true;
    }
    foreach (ref child; description.children)
    {
        collectAnimatedControls(child, animated);
    }
    foreach (ref child; description.modalHeader)
    {
        collectAnimatedControls(child, animated);
    }
    foreach (ref child; description.modalBody)
    {
        collectAnimatedControls(child, animated);
    }
    foreach (ref child; description.modalFooter)
    {
        collectAnimatedControls(child, animated);
    }
}

private UiStatus validateUiControl(const UiControlDescription description, ref UiControlKind[string] identifiers,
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
        identifiers[description.identifier] = description.kind;
    }
    if (description.motion.enabled && (!description.motion.valid() ||
        (description.kind != UiControlKind.label && description.kind != UiControlKind.button &&
         description.kind != UiControlKind.textField && description.kind != UiControlKind.checkbox)))
    {
        return refuse(UiStatus.invalidDescription, "invalid motion or unsupported control");
    }
    const UiPlacement placement = description.placement;
    foreach (number; [placement.width.value, placement.height.value, placement.x, placement.y,
        placement.shrink, description.gap, description.padding, description.lineGap,
        description.minimum, description.maximum, description.step, description.value,
        description.minWidth, description.minHeight, description.maxWidth, description.maxHeight,
        description.preferredWidth, description.preferredHeight, description.iconWidth, description.iconHeight])
    {
        if (!isFinite(number))
            return refuse(UiStatus.invalidDescription, "numbers must be finite");
    }
    if (placement.width.value < 0 || placement.height.value < 0 || description.gap < 0 ||
        description.padding < 0 || description.lineGap < 0 || description.iconWidth < 0 ||
        description.iconHeight < 0)
        return refuse(UiStatus.invalidDescription, "sizes, gap and padding must not be negative");
    if (description.minWidth < 0 || description.minHeight < 0 || description.maxWidth < 0 ||
        description.maxHeight < 0 ||
        (description.maxWidth > 0 && description.maxWidth < description.minWidth) ||
        (description.maxHeight > 0 && description.maxHeight < description.minHeight))
        return refuse(UiStatus.invalidDescription,
            "size limits must not be negative, and a maximum must be 0 or at least the minimum");
    if (description.hasStackingOrder && !validUiStackingOrder(description.stackingOrder))
        return refuse(UiStatus.invalidDescription, "a stacking order must be from " ~
            to!string(-uiStackingOrderLimit) ~ " to " ~ to!string(uiStackingOrderLimit));
    if (!isContainer(description.kind) && description.children.length != 0)
        return refuse(UiStatus.invalidDescription, "only container controls have children");
    if (description.modal.fileSelector.mode != UiFileSelectorMode.none &&
        (description.kind != UiControlKind.modal || description.children.length != 0 ||
        description.modalHeader.length != 0 || description.modalBody.length != 0 ||
        description.modalFooter.length != 0 || description.modalActions.length != 0))
        return refuse(UiStatus.invalidDescription, "a file selector requires a modal with no custom contents");
    if (description.kind == UiControlKind.slider &&
        (!(description.minimum < description.maximum) || description.step < 0 ||
            description.value < description.minimum || description.value > description.maximum))
        return refuse(UiStatus.invalidDescription,
            "a slider needs minimum < maximum, a non-negative step and a value in range");
    if (description.hasIndicatorGeometry)
    {
        const g = description.indicatorGeometry;
        foreach (number; [g.width, g.height, g.radius, g.borderWidth, g.gap, g.markWidth])
            if (!isFinite(number) || number < 0)
                return refuse(UiStatus.invalidDescription, "indicator geometry must be finite and not negative");
        if ((g.width == 0) != (g.height == 0))
            return refuse(UiStatus.invalidDescription, "an indicator needs both a width and a height, or neither");
    }
    if (description.hasSliderGeometry)
    {
        const g = description.sliderGeometry;
        foreach (number; [g.trackThickness, g.handleWidth, g.handleHeight])
            if (!isFinite(number) || number <= 0)
                return refuse(UiStatus.invalidDescription, "slider geometry must be finite and positive");
    }
    if (description.kind == UiControlKind.textField && description.textField.password &&
        description.textField.multiline)
        return refuse(UiStatus.invalidDescription, "a password text field cannot be multiline");
    if (description.kind == UiControlKind.checkbox)
    {
        if (!description.threeState && description.value != 0 && description.value != 1)
            return refuse(UiStatus.invalidDescription, "a checkbox value is 0 or 1");
        if (description.threeState && description.value != 0 && description.value != 1 &&
            description.value != 2)
            return refuse(UiStatus.invalidDescription, "a three-state checkbox value is 0, 1 or 2");
    }
    if (description.kind == UiControlKind.progress &&
        description.progress.mode == UiProgressMode.determinate &&
        !(description.progress.minimum < description.progress.maximum))
        return refuse(UiStatus.invalidDescription, "a determinate progress control needs minimum < maximum");

    foreach (child; description.children)
    {
        UiStatus status = validateUiControl(child, identifiers, failure);
        if (status != UiStatus.success)
            return status;
    }
    foreach (child; description.modalHeader)
    {
        UiStatus status = validateUiControl(child, identifiers, failure);
        if (status != UiStatus.success)
            return status;
    }
    foreach (child; description.modalBody)
    {
        UiStatus status = validateUiControl(child, identifiers, failure);
        if (status != UiStatus.success)
            return status;
    }
    foreach (child; description.modalFooter)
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
    /// A checkbox (0, 1, or 2), switch (0 or 1), or slider changed value through user input.
    valueChanged,
}

/// Receives the user's changes to controls. Programmatic changes made through `UiCapability`
/// are not reported, so a listener that writes a control never hears its own write.
interface UiControlListener
{
    void controlChanged(UiControlHandle control, UiControlChangeKind kind, double value);
}

enum UiActivationSource
{
    pointer,
    touch,
    keyboard,
    controller,
    programmatic,
}

enum UiEventKind
{
    pointerEnter,
    pointerLeave,
    pressed,
    released,
    cancelled,
    activated,
    focusGained,
    focusLost,
    selectedChanged,
    textChanged,
    textSelectionChanged,
    checkboxChanged,
    switchChanged,
    sliderDragStarted,
    sliderPreviewChanged,
    sliderValueChanged,
    sliderDragCompleted,
    sliderDragCancelled,
    sliderValueCommitted,
    selectionGroupChanged,
    dropdownAction,
    dropdownSelectionChanged,
    dropdownRequestItems,
    modalOpened,
    modalClosed,
    modalDismissed,
    modalPositionChanged,
    modalSizeChanged,
    modalResult,
    tabSelected,
    tabCloseRequested,
    tabReordered,
    splitterResized,
    paneScrolled,
    collectionSelectionChanged,
    collectionActivated,
    collectionReordered,
    collectionExpanded,
    collectionCollapsed,
    collectionRequestChildren,
    collectionCheckChanged,
    progressChanged,
}

/// Typed UI event carrying the fields relevant to any supported Sulfur control event.
struct UiEvent
{
    UiEventKind kind;
    UiControlHandle control;
    UiInterfaceHandle interfaceHandle;
    string controlIdentifier;
    UiActivationSource source = UiActivationSource.pointer;
    ulong timestampNanoseconds;

    double value = 0.0;
    double previousValue = 0.0;
    long integerValue;
    long previousIntegerValue;
    bool flag;
    bool previousFlag;
    string text;
    string query;
    size_t selectionAnchor;
    size_t selectionCaret;

    ulong groupId;
    ulong itemId;
    ulong previousItemId;
    ulong parentItemId;
    ulong actionId;
    ulong requestId;
    bool customValue;
    UiModalCloseReason closeReason = UiModalCloseReason.programmatic;

    ulong paneId;
    ulong previousPaneId;
    ulong firstPaneId;
    ulong secondPaneId;
    UiRect firstBounds;
    UiRect secondBounds;
    double scrollX = 0.0;
    double scrollY = 0.0;
    size_t position;
}

interface UiEventListener
{
    void onUiEvent(const UiEvent event);
}

/// Sulfur UI converts a negative wheel-down event to a positive scroll offset.
/// Only invert the input when the user opts into natural scrolling.
double controlWheelValue(double wheelValue, bool naturalScrolling)
{
    return naturalScrolling ? -wheelValue : wheelValue;
}

/// Direct pane scrolling takes an offset, so apply the same conversion as Sulfur UI.
double scrollWheelDelta(double wheelValue, bool naturalScrolling)
{
    return -controlWheelValue(wheelValue, naturalScrolling) * 28;
}

/// Where a provider laid out a control, in the window's logical coordinates. Applications that place
/// other surfaces, such as a graphics pane, over a control use it to follow the layout.
interface UiControlGeometry
{
    UiStatus controlBounds(UiControlHandle control, out double x, out double y, out double width,
        out double height);
}

/// Library-neutral UI capability. A provider builds described controls with its own toolkit,
/// which owns layout, drawing, focus and input dispatch, and reports user changes to listeners.
interface UiCapability
{
    // Existing core operations (preserved)
    UiStatus createControl(UiControlHandle parent, const UiControlDescription description,
        out UiControlHandle control, out UiFailure failure);
    bool destroyControl(UiControlHandle control);
    UiControlHandle findControl(string identifier);
    UiStatus controlKind(UiControlHandle control, out UiControlKind kind);
    UiStatus setText(UiControlHandle control, string text);
    UiStatus setValue(UiControlHandle control, double value);
    UiStatus value(UiControlHandle control, out double value);
    UiStatus setEnabled(UiControlHandle control, bool enabled);
    UiStatus setVisible(UiControlHandle control, bool visible);
    void addListener(UiControlListener listener);
    void removeListener(UiControlListener listener);

    // Typed event listeners
    void addEventListener(UiEventListener listener);
    void removeEventListener(UiEventListener listener);

    // Theme, animations, focus, and common properties
    UiStatus setTheme(UiTheme theme);
    UiStatus setAnimationsEnabled(bool enabled);
    /// Traditional scrolling is the default. Natural scrolling follows the wheel or finger.
    UiStatus setNaturalScrolling(bool enabled);
    UiStatus text(UiControlHandle control, out string text);
    UiStatus setSelected(UiControlHandle control, bool selected);
    UiStatus isSelected(UiControlHandle control, out bool selected);
    UiStatus focusControl(UiControlHandle control);
    UiStatus focusedControl(out UiControlHandle control);
    UiStatus setStyle(UiControlHandle control, const UiStyle style);
    /// Replaces the control's skins. An empty list removes every skin.
    UiStatus setSkins(UiControlHandle control, const UiSkinDescription[] skins);
    UiStatus setAccessibility(UiControlHandle control, string name, string description);
    UiStatus getAccessibility(UiControlHandle control, out UiAccessibilityInfo info);

    // Selection groups
    UiStatus createSelectionGroup(const UiSelectionGroupDescription description,
        out UiSelectionGroupHandle group, out UiFailure failure);
    bool destroySelectionGroup(UiSelectionGroupHandle group);
    UiSelectionGroupHandle findSelectionGroup(string identifier);
    UiStatus addToSelectionGroup(UiSelectionGroupHandle group, UiControlHandle control);
    UiStatus removeFromSelectionGroup(UiSelectionGroupHandle group, UiControlHandle control);
    UiStatus selectInGroup(UiSelectionGroupHandle group, UiControlHandle control);
    UiStatus clearSelectionGroup(UiSelectionGroupHandle group);
    UiControlHandle groupSelectedControl(UiSelectionGroupHandle group);
    UiControlHandle[] groupSelectedControls(UiSelectionGroupHandle group);

    // Text field operations
    UiStatus setTextSelection(UiControlHandle control, size_t anchor, size_t caret);
    UiStatus getTextSelection(UiControlHandle control, out size_t anchor, out size_t caret);
    /// Replaces a text field's colored ranges as a whole; an empty list clears them. Where ranges
    /// overlap, the later one wins. Text outside every range keeps the style's text color. Edits shift
    /// and trim the ranges, so a caller that tokenizes the text sets them again after `textChanged`.
    UiStatus setTextRanges(UiControlHandle control, const UiTextRange[] ranges);

    // Dropdown operations
    UiStatus setDropdownItems(UiControlHandle control, const UiDropdownItem[] items);
    UiStatus setDropdownItemChecked(UiControlHandle control, ulong itemId, bool checked);
    UiStatus selectDropdownItem(UiControlHandle control, ulong itemId);
    UiStatus dropdownSelection(UiControlHandle control, out UiDropdownChoice choice);
    UiStatus openDropdown(UiControlHandle control);
    UiStatus closeDropdown(UiControlHandle control);
    bool isDropdownOpen(UiControlHandle control);
    UiStatus setDropdownQuery(UiControlHandle control, string query);
    UiStatus dropdownQuery(UiControlHandle control, out string query);
    UiStatus supplyDropdownItems(UiControlHandle control, ulong requestId, const UiDropdownItem[] items);

    // Modal operations
    UiStatus openModal(UiControlHandle modal);
    UiStatus closeModal(UiControlHandle modal, UiModalCloseReason reason = UiModalCloseReason.programmatic);
    bool isModalOpen(UiControlHandle modal);
    UiStatus addModalAction(UiControlHandle modal, const UiModalActionDescription action);

    // Collection (list / tree) operations
    UiStatus insertCollectionItem(UiControlHandle collection, const UiCollectionItem item);
    UiStatus updateCollectionItem(UiControlHandle collection, const UiCollectionItem item);
    UiStatus removeCollectionItem(UiControlHandle collection, ulong itemId);
    UiStatus moveCollectionItem(UiControlHandle collection, ulong itemId, ulong parentId, ulong beforeId);
    UiStatus selectCollectionItem(UiControlHandle collection, ulong itemId, bool selected);
    bool isCollectionItemSelected(UiControlHandle collection, ulong itemId);
    ulong[] collectionSelectedItems(UiControlHandle collection);
    UiStatus expandCollectionItem(UiControlHandle collection, ulong itemId, bool expanded);
    UiStatus expandAllCollectionItems(UiControlHandle collection, bool expanded);
    UiStatus scrollCollectionToItem(UiControlHandle collection, ulong itemId);
    UiStatus filterCollection(UiControlHandle collection, string query);
    UiStatus sortCollection(UiControlHandle collection, bool ascending);
    size_t collectionVisibleCount(UiControlHandle collection);

    // Pane decorations & scrolling
    UiStatus insertTab(UiControlHandle tabsControl, UiControlHandle childPane, size_t position,
        const UiTabItemConfig config);
    UiStatus removeTab(UiControlHandle tabsControl, UiControlHandle childPane);
    UiStatus moveTab(UiControlHandle tabsControl, UiControlHandle childPane, size_t position);
    UiStatus selectTab(UiControlHandle tabsControl, UiControlHandle childPane);
    UiControlHandle selectedTab(UiControlHandle tabsControl);
    UiStatus resizeSplitter(UiControlHandle splitterControl, double firstSize);
    UiStatus collapseSplitter(UiControlHandle splitterControl, bool first);
    UiStatus restoreSplitter(UiControlHandle splitterControl);
    UiStatus resetSplitter(UiControlHandle splitterControl);
    UiStatus setPaneScroll(UiControlHandle paneControl, double x, double y);
    UiStatus getPaneScroll(UiControlHandle paneControl, out double x, out double y,
        out double maxX, out double maxY);

    // Progress operations
    UiStatus configureProgress(UiControlHandle progressControl, const UiProgressConfig config);
    UiStatus progressConfig(UiControlHandle progressControl, out UiProgressConfig config);
}

enum UiMotionCommand
{
    play,
    stop,
    reset,
}

/// Optional provider interface for controlling per-control motion playback without affecting global
/// animation settings.
interface UiControlMotion
{
    UiStatus controlMotion(UiControlHandle control, UiMotionCommand command);
}

/// Optional provider interface for changing the stacking order of a live control. It has the same
/// meaning as `UiControlDescription.stackingOrder`.
interface UiControlStacking
{
    UiStatus setStackingOrder(UiControlHandle control, int order);
}

/// Edits of a text field's selection, as bits.
enum UiTextEdit : uint
{
    none = 0,
    cut = 1U << 0,
    copy = 1U << 1,
    paste = 1U << 2,
    selectAll = 1U << 3,
}

/// Optional provider interface for editing a text field from a menu or button instead of the keyboard.
/// Cut, copy and paste use the system clipboard, and each edit can be undone like its key.
interface UiTextEditing
{
    /// The edits that apply to the field now, as `UiTextEdit` bits. Read-only text can be copied but
    /// not changed, and a password can be neither cut nor copied.
    UiStatus textEdits(UiControlHandle control, out uint edits);
    /// Focuses the field and performs `edit`. Pasted text can arrive later, while the field keeps focus.
    UiStatus editText(UiControlHandle control, UiTextEdit edit);
}

/// Optional provider interface for typing into a text field from code.
interface UiTextInsertion
{
    /// Focuses the field and replaces its selection with `text`, as if the user had typed it. The user can
    /// undo it, unlike a change made with `setText`.
    UiStatus insertText(UiControlHandle control, string text);
}
