// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The UI Designer's canvas. The open interface file is built in an isolated Sulfur UI context using
/// the real UI provider and rendered into an offscreen Sulfur target via `sulfur_ui_render`. Its
/// texture is shown by a label in the page's center column so Designer dropdowns and dialogs open
/// over it. A transparent pane above the column routes pointer events: clicking selects via
/// `sulfur_ui_hit_test` and real Sulfur control bounds, dragging repositions absolute controls or
/// moves controls into containers, dragging a handle at the selection's edge resizes it, and editor
/// overlays (selection outline, drop target, resize handles, motion path/handles) are drawn on top.
module bluelava.designer.interface_canvas;

import bluelava.cooking.source_parser : parseUiDefinitionJson;
import bluelava.core.context : EngineContext;
import bluelava.designer.interface_designer;
import bluelava.designer.pages : designerCanvasIdentifier, designerCanvasImageIdentifier;
import bluelava.designer.recorded_layer : RecordedLayer;
import bluelava.designer.viewport : ProjectSourceProvider;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, SulfurGraphicsFrame,
    sulfurGraphicsModuleIdentifier;
import bluelava.modules.ui.api;
import bluelava.modules.ui.localization : UiCatalog;
import bluelava.modules.ui.sulfur_provider : SulfurUiModule;
import bluelava.sulfur.native;
import core.time : MonoTime;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.math : abs, round;
import std.path : baseName;
import std.stdio : stderr;
import std.string : toStringz;

/// The input pane sits above the Designer interface but draws nothing, so the interface (and any
/// dropdown list or dialog it opens) shows through it. The interface handles pointer input before
/// panes do, so an open list takes its clicks first.
private enum int inputStackingOrder = 40;

private enum size_t leftButton = 2;

/// Room around the framed screen, and the strip above it for the file's size.
private enum double margin = 24;
private enum double captionHeight = 20;

final class SulfurInterfaceCanvas : InterfaceCanvas
{
    private EngineContext context;
    private UiCapability ui;
    private UiControlGeometry geometry;
    private GraphicsCapability graphics;
    private SulfurGraphicsAccess graphicsAccess;
    private SulfurUiTextureAccess uiTextures;
    private ProjectSourceProvider source;
    private InterfaceCanvasListener listener;
    private sulfur_runtime_hook frameHook;
    private bool hooked;

    private SulfurUiModule previewUi;
    private UiControlHandle previewRoot;
    private UiControlHandle[] rowHandles;
    private size_t[sulfur_ui_control*] nativeToRow;
    private bool[] rowShown;
    private bool[] rowRevealed;
    private bool[] rowDisabled;
    private bool allRevealed;
    private string previewError;
    private bool motionPlaying;

    private GraphicsHandle pane;
    private GraphicsHandle uiImage;
    private GraphicsExtent uiExtent;
    private GraphicsHandle image;
    private GraphicsExtent imageExtent;
    private sulfur_graphics_geometry* frameQuad;
    private sulfur_graphics_texture* shownTexture;
    private bool imageStale;
    private PaneBounds bounds;
    private bool wantVisible;
    private bool paneVisible;

    private InterfaceDocument document;
    private size_t selected = size_t.max;
    private size_t[] selection, moving;
    private size_t pendingSingle = size_t.max;
    private bool showHidden;
    private size_t buttonPreview;
    private double[2] reference = [1280, 720];

    private struct BackdropKey
    {
        PaneBounds bounds;
        GraphicsExtent extent;
        double[4] frame;
        string caption;
    }

    private struct GuidesKey
    {
        ulong revision;
        PaneBounds bounds;
        GraphicsExtent extent;
        double[4] frame;
        double[4] mapping;
    }

    private RecordedLayer!BackdropKey backdrop;
    private RecordedLayer!GuidesKey guides;
    /// Increases whenever the preview's controls are rebuilt or moved.
    private ulong controlsRevision;

    private enum DragMode { none, reparent, move, motionStart, motionEnd, resize }

    /// How a row is laid out in the preview, to lay it out again with another size.
    private struct RowLayout
    {
        UiPlacement placement;
        bool icon;
        double iconWidth = 0, iconHeight = 0;
    }

    private RowLayout[] rowLayouts;
    /// The dimensions of the only selected control that can be dragged.
    private ResizeAxis[2] resizeAxes;
    private uint resizeEdges;
    private PreviewPlacement resizeBefore, resizeAfter;
    private bool pointerInside;
    private double pointerX = 0, pointerY = 0;

    private bool pressing;
    private DragMode dragMode;
    private double pressX, pressY;
    private double dragStartX, dragStartY;
    private double dragBaseX, dragBaseY;
    private double dragPlacementX, dragPlacementY;
    private UiMotion dragMotion;
    private size_t dropTarget = size_t.max;

    this(EngineContext context, UiCapability ui, ProjectSourceProvider source = null)
    {
        this.context = context;
        this.ui = ui;
        this.source = source;
        geometry = cast(UiControlGeometry) ui;
        uiTextures = cast(SulfurUiTextureAccess) ui;
        graphics = cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
        graphicsAccess = cast(SulfurGraphicsAccess) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        if (available())
        {
            hooked = context.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 0, &onFrame, cast(void*) this,
                &frameHook) == SULFUR_STATUS_SUCCESS;
        }
    }

    /// True when the providers the canvas draws with are active.
    bool available()
    {
        return geometry !is null && uiTextures !is null && graphics !is null && graphicsAccess !is null &&
            graphics.windowed();
    }

    void close()
    {
        if (previewUi !is null)
        {
            previewUi.shutdownModule();
            previewUi = null;
        }
        backdrop.release();
        guides.release();
        previewRoot = UiControlHandle.init;
        rowHandles = null;
        nativeToRow = null;
        rowShown = null;
        rowRevealed = null;
        rowDisabled = null;
        if (frameQuad !is null)
        {
            sulfur_graphics_geometry_release(frameQuad);
            frameQuad = null;
        }
        if (uiImage.isValid())
        {
            cast(void) graphics.destroy(uiImage);
        }
        uiImage = GraphicsHandle.init;
        uiExtent = GraphicsExtent.init;
        if (image.isValid())
        {
            cast(void) uiTextures.setControlTexture(ui.findControl(designerCanvasImageIdentifier).value, null, 0, 0,
                0, 0);
            cast(void) graphics.destroy(image);
        }
        image = GraphicsHandle.init;
        if (pane.isValid())
        {
            cast(void) graphics.destroy(pane);
        }
        pane = GraphicsHandle.init;
        if (hooked)
        {
            cast(void) context.removeRuntimeHook(frameHook);
        }
        hooked = false;
    }

    void setListener(InterfaceCanvasListener listener)
    {
        this.listener = listener;
    }

    void show(InterfaceDocument document, size_t selected, bool showHidden, size_t buttonPreview = 0,
        size_t[] rows = null)
    {
        if (dragMode != DragMode.none)
        {
            endDrag();
        }
        this.buttonPreview = buttonPreview;
        this.document = document;
        this.selected = selected;
        selection = rows.length ? rows.dup : selected != size_t.max ? [selected] : null;
        this.showHidden = showHidden;
        rebuildPreview();
    }

    void setVisible(bool visible)
    {
        wantVisible = visible;
        if (!visible)
        {
            cast(void) cancelDrag();
            pressing = false;
            pointerInside = false;
        }
        updatePane();
    }

    bool cancelDrag()
    {
        if (dragMode == DragMode.none)
        {
            return false;
        }
        bool resizing = dragMode == DragMode.resize;
        endDrag();
        rebuildPreview();
        double x, y, width, height;
        if (resizing && listener !is null && controlBounds(selected, x, y, width, height))
        {
            listener.canvasResizing(selected, resizeBefore, width, height);
        }
        return true;
    }

    private void endDrag()
    {
        pressing = false;
        dragMode = DragMode.none;
        dropTarget = size_t.max;
        pendingSingle = size_t.max;
    }

    void previewMotion(bool playing)
    {
        motionPlaying = playing;
        rebuildPreview();
    }

    bool controlBounds(size_t row, out double x, out double y, out double width, out double height)
    {
        if (previewUi is null || row >= rowHandles.length || !rowHandles[row].isValid())
        {
            return false;
        }
        return previewUi.controlBounds(rowHandles[row], x, y, width, height) == UiStatus.success;
    }

    /// The catalog whose fonts the rest of Designer uses for translations.
    private string fontCatalog;

    private bool ensurePreviewUi()
    {
        if (previewUi !is null)
        {
            return true;
        }
        sulfur_graphics_context* native = graphicsAccess is null ? null : graphicsAccess.nativeGraphics();
        if (native is null)
        {
            return false;
        }
        auto module_ = new SulfurUiModule(context);
        if (!module_.initializePreview(native, reference[0], reference[1]))
        {
            return false;
        }
        previewUi = module_;
        return true;
    }

    private void rebuildPreview()
    {
        ++controlsRevision;
        previewRoot = UiControlHandle.init;
        rowHandles = null;
        nativeToRow = null;
        rowShown = null;
        rowRevealed = null;
        rowDisabled = null;
        rowLayouts = null;
        resizeAxes = typeof(resizeAxes).init;
        allRevealed = false;
        previewError = null;
        if (document is null)
        {
            if (previewUi !is null)
            {
                previewUi.clearPreview();
            }
            redraw();
            return;
        }
        reference = document.referenceSize();
        if (source !is null)
        {
            source.setSourceRoot(document.sourceRoot());
        }
        if (!ensurePreviewUi())
        {
            previewError = "Could not create the Sulfur UI preview context.";
            redraw();
            return;
        }
        previewUi.clearPreview();
        previewUi.setAnimationsEnabled(motionPlaying);
        if (document.previewCatalog != fontCatalog)
        {
            fontCatalog = document.previewCatalog;
            string[] fonts;
            if (fontCatalog.length)
            {
                auto translations = UiCatalog(fontCatalog);
                foreach (name; translations.locales)
                    if (auto chain = "fonts" in translations.data["locales"][name])
                        foreach (font; chain.array)
                            if (!fonts.canFind(font.str)) fonts ~= font.str;
            }
            previewUi.setHostFonts(fonts);
        }

        UiDefinition definition;
        string parseError;
        if (!parseUiDefinitionJson(document.toJsonText(), baseName(document.path), definition, parseError, document.path))
        {
            previewError = parseError;
            redraw();
            return;
        }
        document.localizationWarning = null;
        if (document.previewLocale.length && document.previewCatalog.length)
        {
            auto catalog = UiCatalog(document.previewCatalog);
            catalog.preferences(previewUi, document.previewLocale);
            catalog.apply(definition.root, definition.identifier, document.previewLocale,
                document.previewLocale == "pseudo");
        }
        else previewUi.setLanguageFonts(null, false);
        scope (exit) previewUi.usePreviewFonts(false);
        previewUi.setPreviewTheme(definition.theme);

        size_t count = document.nodes.length;
        rowHandles = new UiControlHandle[count];
        rowShown = new bool[count];
        rowRevealed = new bool[count];
        rowDisabled = new bool[count];
        rowLayouts = new RowLayout[count];
        auto authoredVisible = new bool[count];
        auto effectiveVisible = new bool[count];
        auto previewIds = new string[count];
        bool[string] usedIds;
        size_t focusRow = size_t.max;

        UiControlDescription*[] descriptions = new UiControlDescription*[count];
        foreach (row, node; document.nodes)
        {
            descriptions[row] = controlAtPath(definition.root, node.path);
            if (descriptions[row] is null)
            {
                continue;
            }
            authoredVisible[row] = descriptions[row].visible;
            effectiveVisible[row] = showHidden || authoredVisible[row];
        }

        if (count != 0 && !drawsAnything(effectiveVisible))
        {
            allRevealed = true;
            foreach (row; 0 .. count)
            {
                if (!effectiveVisible[row])
                {
                    effectiveVisible[row] = true;
                    rowRevealed[row] = true;
                }
            }
        }
        foreach (row; selection)
        {
            for (size_t at = row; at < count; at = document.nodes[at].parent)
            {
                if (!effectiveVisible[at])
                {
                    effectiveVisible[at] = true;
                    rowRevealed[at] = !authoredVisible[at];
                }
            }
        }

        foreach (row; 0 .. count)
        {
            UiControlDescription* desc = descriptions[row];
            if (desc is null)
            {
                continue;
            }
            bool shown = true;
            for (size_t at = row; at != size_t.max && shown; at = document.nodes[at].parent)
            {
                shown = effectiveVisible[at];
            }
            rowShown[row] = shown;
            desc.visible = effectiveVisible[row];

            if (desc.identifier.length == 0 || (desc.identifier in usedIds) !is null)
            {
                string synthetic = "__designer_preview_" ~ row.to!string;
                while ((synthetic in usedIds) !is null)
                {
                    synthetic ~= "_";
                }
                desc.identifier = synthetic;
            }
            usedIds[desc.identifier] = true;
            previewIds[row] = desc.identifier;

            if (row == selected && desc.kind == UiControlKind.button &&
                buttonPreview > 0 && buttonPreview < buttonStates.length)
            {
                if (buttonPreview == 4)
                {
                    desc.enabled = false;
                }
                else if (buttonPreview == 2)
                {
                    focusRow = row;
                }
                else
                {
                    promoteButtonPreviewState(*desc, buttonPreview == 1 ? UiVisualState.hovered : UiVisualState.pressed,
                        buttonPreview == 1 ? UiArtworkAppearance.hovered : UiArtworkAppearance.pressed);
                }
            }
            rowDisabled[row] = !desc.enabled;
            rowLayouts[row] = RowLayout(desc.placement, desc.icon.length != 0, desc.iconWidth, desc.iconHeight);
        }

        UiFailure failure;
        if (previewUi.createControl(UiControlHandle.init, definition.root, previewRoot, failure) != UiStatus.success)
        {
            previewError = failure.describe();
            redraw();
            return;
        }
        foreach (row; 0 .. count)
        {
            if (previewIds[row].length == 0)
            {
                continue;
            }
            UiControlHandle handle = previewUi.findControl(previewIds[row]);
            rowHandles[row] = handle;
            if (!handle.isValid())
            {
                continue;
            }
            sulfur_ui_control* native = previewUi.nativeControlOf(handle);
            if (native !is null)
            {
                nativeToRow[native] = row;
                if (rowShown[row])
                {
                    previewUi.setPreviewHitTestable(handle, true);
                }
            }
        }
        if (focusRow < rowHandles.length && rowHandles[focusRow].isValid())
        {
            previewUi.focusPreviewControl(rowHandles[focusRow], true);
        }
        previewUi.arrangePreview(reference[0], reference[1]);
        if (document.previewLocale.length)
        {
            foreach (font; previewUi.unusableFonts)
                document.localizationWarning ~= " · Font not loaded: " ~ font;
            foreach (row, description; descriptions)
            {
                if (!rowShown[row] || description is null) continue;
                double x, y, w, h;
                if (!controlBounds(row, x, y, w, h)) continue;
                // A longer text can push a control past the end of a parent that cuts it off.
                size_t parent = document.nodes[row].parent;
                double left, top, width, height;
                if (parent < descriptions.length && descriptions[parent] !is null && !description.placement.absolute &&
                    descriptions[parent].overflow == UiOverflow.clip && controlBounds(parent, left, top, width, height) &&
                    cutOff(*descriptions[parent], x - left, y - top, left + width - x - w, top + height - y - h))
                {
                    document.localizationWarning ~= " · Cut off by " ~ previewIds[parent] ~ ": " ~ previewIds[row];
                    continue;
                }
                if (!description.text.length) continue;
                if (x < 0 || y < 0 || x + w > reference[0] || y + h > reference[1])
                    document.localizationWarning ~= " · Outside viewport: " ~ previewIds[row];
                else
                {
                    double wantedWidth, wantedHeight;
                    auto native = previewUi.nativeControlOf(rowHandles[row]);
                    if (native !is null && sulfur_ui_control_measure(native, &wantedWidth, &wantedHeight) ==
                        SULFUR_STATUS_SUCCESS && ((!description.textWrap && wantedWidth > w + 1) || wantedHeight > h + 1))
                        document.localizationWarning ~= " · Possible clipping: " ~ previewIds[row];
                }
            }
        }
        measureResizeAxes();
        syncPreviewRegion();
        redraw();
    }

    /// Finds which edges of the selected control can be dragged. How its container places it depends on its
    /// siblings too, so each dimension is tried at another size to see which edges that moves.
    private void measureResizeAxes()
    {
        double x, y, width, height;
        if (motionPlaying || selection.length != 1 || selected >= rowShown.length || !rowShown[selected] ||
            !controlBounds(selected, x, y, width, height))
        {
            return;
        }
        enum double step = 8;
        auto handle = rowHandles[selected];
        auto original = rowLayouts[selected].placement;
        auto axes = document.resizeAxes(selected);
        foreach (index, ref axis; axes)
        {
            axis.size = index == 0 ? width : height;
            double tried = axis.limited(axis.size + step);
            if (abs(tried - axis.size) < 1)
            {
                tried = axis.limited(axis.size - step);
            }
            if (!axis.enabled || tried == axis.size)
            {
                axis.enabled = false;
                continue;
            }
            auto placement = original;
            (index == 0 ? placement.width : placement.height) = UiSize(UiSizeMode.fixed, tried);
            double nextX, nextY, nextWidth, nextHeight;
            bool laidOut = previewUi.setPreviewPlacement(handle, placement) &&
                controlBounds(selected, nextX, nextY, nextWidth, nextHeight);
            double grown = index == 0 ? nextWidth - width : nextHeight - height;
            if (!laidOut || abs(grown) < 0.5)
            {
                axis.enabled = false;
                continue;
            }
            axis.startRate = (index == 0 ? nextX - x : nextY - y) / grown;
            axis.endRate = axis.startRate + 1;
        }
        cast(void) previewUi.setPreviewPlacement(handle, original);
        resizeAxes = axes;
    }

    /// The selected control's resize handles in pane coordinates.
    private ResizeHandle[] selectedHandles()
    {
        double x, y, width, height;
        if (motionPlaying || selection.length != 1 || !controlBounds(selected, x, y, width, height))
        {
            return null;
        }
        auto transform = canvasTransform();
        double[2] topLeft = transform.toScreen(x, y);
        return resizeHandles(topLeft[0], topLeft[1], width * transform.scaleX, height * transform.scaleY, resizeAxes);
    }

    /// Lays the selected control out with its dragged edges moved this far since the press, in design units.
    private void resizeTo(double deltaX, double deltaY)
    {
        auto layout = rowLayouts[selected];
        PreviewPlacement next = resizeBefore;
        foreach (index, ref axis; resizeAxes)
        {
            uint start = index == 0 ? ResizeEdge.left : ResizeEdge.top;
            uint end = index == 0 ? ResizeEdge.right : ResizeEdge.bottom;
            if (!(resizeEdges & (start | end)))
            {
                continue;
            }
            double size, shift;
            axis.drag((resizeEdges & start) != 0, index == 0 ? deltaX : deltaY, size, shift);
            if (size == axis.size)
            {
                continue;
            }
            if (index == 0)
            {
                next.width = PreviewSize(UiSizeKind.fixed, size);
                next.x += shift;
                layout.placement.width = UiSize(UiSizeMode.fixed, size);
                layout.iconWidth = size;
            }
            else
            {
                next.height = PreviewSize(UiSizeKind.fixed, size);
                next.y += shift;
                layout.placement.height = UiSize(UiSizeMode.fixed, size);
                layout.iconHeight = size;
            }
        }
        if (next == resizeAfter)
        {
            return;
        }
        resizeAfter = next;
        layout.placement.x = next.x;
        layout.placement.y = next.y;
        // An image fills the control, as it does once the size is saved.
        if (layout.icon && document.nodes[selected].artwork)
        {
            cast(void) previewUi.setPreviewIconSize(rowHandles[selected], layout.iconWidth, layout.iconHeight);
        }
        cast(void) previewUi.setPreviewPlacement(rowHandles[selected], layout.placement);
        ++controlsRevision;
        double x, y, width, height;
        if (listener !is null && controlBounds(selected, x, y, width, height))
        {
            listener.canvasResizing(selected, next, width, height);
        }
    }

    /// True when a child that is this far from the edges of its parent crosses the parent's padding.
    private static bool cutOff(const ref UiControlDescription parent, double left, double top, double right, double bottom)
    {
        auto inset = parent.hasPaddingInsets ? parent.paddingInsets :
            UiInsets(parent.padding, parent.padding, parent.padding, parent.padding);
        return left < inset.left - 1 || top < inset.top - 1 || right < inset.right - 1 || bottom < inset.bottom - 1;
    }

    private void syncPreviewRegion()
    {
        if (previewUi is null || bounds.width < 2 || bounds.height < 2)
        {
            return;
        }
        auto transform = frameTransform();
        GraphicsExtent targetExtent = uiExtent.width > 0 && uiExtent.height > 0 ?
            uiExtent : GraphicsExtent(transform.targetWidth, transform.targetHeight);
        previewUi.setPreviewRegion(0, 0, targetExtent.width, targetExtent.height, reference[0], reference[1]);
    }

    private bool drawsAnything(const bool[] effectiveVisible) const
    {
        foreach (row, node; document.nodes)
        {
            if (isContainerKind(node.kind))
            {
                continue;
            }
            bool shown = true;
            for (size_t at = row; at != size_t.max && shown; at = document.nodes[at].parent)
            {
                shown = effectiveVisible[at];
            }
            if (shown)
            {
                return true;
            }
        }
        return false;
    }

    private static bool isContainerKind(string kind)
    {
        return kind == "row" || kind == "column" || kind == "pane" || kind == "tabs";
    }

    private static UiControlDescription* controlAtPath(ref UiControlDescription root, const size_t[] path)
    {
        UiControlDescription* current = &root;
        foreach (index; path)
        {
            if (index >= current.children.length)
            {
                return null;
            }
            current = &current.children[index];
        }
        return current;
    }

    /// Sulfur does not yet expose an API to force hovered/pressed button states for preview, so
    /// copy any authored hovered/pressed style override and background skin into the normal slot
    /// so `sulfur_ui_render` renders that authored artwork and color through Sulfur.
    private static void promoteButtonPreviewState(ref UiControlDescription desc, UiVisualState state,
        UiArtworkAppearance appearance)
    {
        size_t activeStyle = size_t.max;
        size_t normalStyle = size_t.max;
        foreach (i, ref entry; desc.style.states)
        {
            if (entry.state == state)
            {
                activeStyle = i;
            }
            else if (entry.state == UiVisualState.normal)
            {
                normalStyle = i;
            }
        }
        if (activeStyle != size_t.max)
        {
            UiStyleStateOverride merged;
            if (normalStyle != size_t.max)
            {
                merged = desc.style.states[normalStyle];
            }
            auto override_ = desc.style.states[activeStyle];
            merged.state = UiVisualState.normal;
            if (override_.fields & UiStyleField.background) merged.background = override_.background;
            if (override_.fields & UiStyleField.border) merged.border = override_.border;
            if (override_.fields & UiStyleField.text) merged.text = override_.text;
            if (override_.fields & UiStyleField.imageTint) merged.imageTint = override_.imageTint;
            if (override_.fields & UiStyleField.focus) merged.focus = override_.focus;
            if (override_.fields & UiStyleField.radius) merged.radius = override_.radius;
            if (override_.fields & UiStyleField.opacity) merged.opacity = override_.opacity;
            if (override_.fields & UiStyleField.fontSize) merged.fontSize = override_.fontSize;
            if (override_.fields & UiStyleField.padding)
            {
                merged.paddingX = override_.paddingX;
                merged.paddingY = override_.paddingY;
            }
            if (override_.fields & UiStyleField.gap) merged.gap = override_.gap;
            if (override_.fields & UiStyleField.minSize)
            {
                merged.minWidth = override_.minWidth;
                merged.minHeight = override_.minHeight;
            }
            if (override_.fields & UiStyleField.focusWidth) merged.focusWidth = override_.focusWidth;
            if (override_.fields & UiStyleField.font) merged.font = override_.font;
            if (override_.fields & UiStyleField.textShadow)
            {
                merged.textShadowColor = override_.textShadowColor;
                merged.textShadowOffsetX = override_.textShadowOffsetX;
                merged.textShadowOffsetY = override_.textShadowOffsetY;
                merged.textShadowBlur = override_.textShadowBlur;
            }
            merged.fields |= override_.fields;
            if (normalStyle != size_t.max)
            {
                desc.style.states[normalStyle] = merged;
            }
            else
            {
                desc.style.states ~= merged;
            }
            desc.hasStyle = true;
        }

        size_t activeSkin = size_t.max;
        foreach (i, ref skin; desc.skins)
        {
            if (skin.layer == UiArtworkLayer.background && !skin.selected && skin.appearance == appearance &&
                skin.resource.length != 0)
            {
                activeSkin = i;
                break;
            }
        }
        if (activeSkin != size_t.max)
        {
            auto promoted = desc.skins[activeSkin];
            promoted.appearance = UiArtworkAppearance.normal;
            UiSkinDescription[] updated = [promoted];
            foreach (i, ref skin; desc.skins)
            {
                if (i == activeSkin)
                {
                    continue;
                }
                if (skin.layer == UiArtworkLayer.background && !skin.selected &&
                    skin.appearance == UiArtworkAppearance.normal)
                {
                    continue;
                }
                updated ~= skin;
            }
            desc.skins = updated;
        }
    }

    private void advanceMotion()
    {
        if (!motionPlaying || !wantVisible || previewUi is null)
        {
            return;
        }
        bool active = previewUi.advancePreviewMotions(MonoTime.currTime);
        ++controlsRevision;
        redraw();
        if (!active)
        {
            motionPlaying = false;
        }
    }

    private void redraw()
    {
        if (uiImage.isValid())
        {
            cast(void) graphics.invalidate(uiImage);
        }
        if (image.isValid())
        {
            cast(void) graphics.invalidate(image);
            imageStale = true;
        }
    }

    private static extern(C) sulfur_status onFrame(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick,
        void* user)
    {
        try
        {
            auto canvas = cast(SulfurInterfaceCanvas) user;
            canvas.advanceMotion();
            canvas.updatePane();
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Creates the offscreen image and the input pane on first use, keeps them the size of the
    /// canvas column, and hands the drawn image to the column's label.
    private void updatePane()
    {
        if (!available())
        {
            return;
        }
        PaneBounds previous = bounds;
        bool laidOut = refreshBounds();
        if (!laidOut || (!wantVisible && !pane.isValid()))
        {
            return;
        }
        if (!pane.isValid())
        {
            PaneDescription description;
            description.bounds = bounds;
            description.stackingOrder = inputStackingOrder;
            description.visible = false;
            pane = graphics.createPane(description, (GraphicsFrame) {});
            sulfur_pane* native = pane.isValid() ? graphicsAccess.nativePane(pane) : null;
            if (native is null ||
                sulfur_pane_set_input_handler(native, &onPaneInput, cast(void*) this) != SULFUR_STATUS_SUCCESS)
            {
                return;
            }
            paneVisible = false;
        }
        if (bounds != previous)
        {
            cast(void) graphics.setPaneBounds(pane, bounds);
        }
        bool visible = wantVisible;
        if (visible != paneVisible)
        {
            paneVisible = visible;
            cast(void) graphics.setPaneVisible(pane, visible);
        }
        // The image is drawn at the display's pixel density, so text and artwork stay sharp.
        double density = pixelDensity();
        GraphicsExtent extent = GraphicsExtent(cast(uint) (bounds.width * density + 0.5),
            cast(uint) (bounds.height * density + 0.5));
        double densityX = bounds.width > 0 ? cast(double) extent.width / bounds.width : density;
        double densityY = bounds.height > 0 ? cast(double) extent.height / bounds.height : density;
        auto frame = computeCanvasTransform(bounds.width, bounds.height, reference[0], reference[1],
            margin, captionHeight, densityX, densityY);
        GraphicsExtent nextUiExtent = GraphicsExtent(frame.targetWidth, frame.targetHeight);
        bool uiResized = false;
        if (!uiImage.isValid())
        {
            OffscreenTargetDescription uiDescription;
            uiDescription.extent = nextUiExtent;
            // Render the framed UI target before the canvas target composites it.
            uiDescription.renderPriority = defaultOffscreenRenderPriority + 1;
            uiImage = graphics.createOffscreenTarget(uiDescription, &drawUi);
            uiExtent = nextUiExtent;
            uiResized = true;
        }
        else if (nextUiExtent != uiExtent)
        {
            cast(void) graphics.resizeOffscreenTarget(uiImage, nextUiExtent);
            uiExtent = nextUiExtent;
            uiResized = true;
        }
        if (!image.isValid())
        {
            OffscreenTargetDescription description;
            description.extent = extent;
            image = graphics.createOffscreenTarget(description, &draw);
            imageExtent = extent;
            imageStale = true;
        }
        else if (extent != imageExtent)
        {
            cast(void) graphics.resizeOffscreenTarget(image, extent);
            imageExtent = extent;
            redraw();
        }
        if (!image.isValid())
        {
            return;
        }
        if (bounds != previous || uiResized)
        {
            syncPreviewRegion();
            redraw();
        }
        sulfur_graphics_texture* texture;
        sulfur_graphics_target* target = graphicsAccess.nativeTarget(image);
        if (target is null || sulfur_graphics_target_get_texture(target, &texture) != SULFUR_STATUS_SUCCESS)
        {
            return;
        }
        // Handing the texture over again marks the label changed, so the interface shows the new frame.
        if (texture !is shownTexture || imageStale)
        {
            if (uiTextures.setControlTexture(ui.findControl(designerCanvasImageIdentifier).value, texture,
                imageExtent.width, imageExtent.height, bounds.width, bounds.height) == SULFUR_STATUS_SUCCESS)
            {
                shownTexture = texture;
                imageStale = false;
                cast(void) context.requestRender();
            }
        }
    }

    /// Framebuffer pixels per logical unit of the Designer window.
    private double pixelDensity()
    {
        auto window = cast(GraphicsWindowExtent) graphics;
        GraphicsExtent pixels;
        double x, y, width, height;
        UiControlHandle workspace = ui.findControl("designer.workspace");
        if (window is null || !window.windowExtent(pixels) || !workspace.isValid() ||
            geometry.controlBounds(workspace, x, y, width, height) != UiStatus.success || width < 1)
        {
            return 1;
        }
        double density = pixels.width / width;
        return density >= 1 && density <= 4 ? density : 1;
    }

    private bool refreshBounds()
    {
        UiControlHandle surface = ui.findControl(designerCanvasIdentifier);
        double x, y, width, height;
        if (!surface.isValid() || geometry.controlBounds(surface, x, y, width, height) != UiStatus.success ||
            width < 2 || height < 2)
        {
            return false;
        }
        bounds = PaneBounds(cast(int) x, cast(int) y, cast(uint) width, cast(uint) height);
        return true;
    }

    // --- Mapping between the pane and the interface's reference coordinates ---

    private CanvasTransform frameTransform() const
    {
        double densityX = (bounds.width > 0 && imageExtent.width > 0) ?
            cast(double) imageExtent.width / bounds.width : 1;
        double densityY = (bounds.height > 0 && imageExtent.height > 0) ?
            cast(double) imageExtent.height / bounds.height : 1;
        auto transform = computeCanvasTransform(bounds.width, bounds.height, reference[0], reference[1],
            margin, captionHeight, densityX, densityY);
        if (uiExtent.width > 0 && uiExtent.height > 0)
        {
            transform.targetWidth = uiExtent.width;
            transform.targetHeight = uiExtent.height;
        }
        return transform;
    }

    private CanvasTransform canvasTransform()
    {
        double densityX = (bounds.width > 0 && imageExtent.width > 0) ?
            cast(double) imageExtent.width / bounds.width : 1;
        double densityY = (bounds.height > 0 && imageExtent.height > 0) ?
            cast(double) imageExtent.height / bounds.height : 1;
        sulfur_ui_presentation pres;
        bool hasPresentation = previewUi !is null && previewUi.nativeUi() !is null &&
            sulfur_ui_get_presentation(previewUi.nativeUi(), &pres) == SULFUR_STATUS_SUCCESS &&
            pres.scale_x > 0 && pres.scale_y > 0;
        auto transform = computeCanvasTransform(bounds.width, bounds.height, reference[0], reference[1],
            margin, captionHeight, densityX, densityY,
            hasPresentation, pres.scale_x, pres.scale_y, pres.offset_x, pres.offset_y);
        if (uiExtent.width > 0 && uiExtent.height > 0)
        {
            transform.targetWidth = uiExtent.width;
            transform.targetHeight = uiExtent.height;
            if (hasPresentation)
            {
                double invX = transform.frameWidth / uiExtent.width;
                double invY = transform.frameHeight / uiExtent.height;
                transform.scaleX = pres.scale_x * invX;
                transform.scaleY = pres.scale_y * invY;
                transform.offsetX = pres.offset_x * invX;
                transform.offsetY = pres.offset_y * invY;
            }
        }
        return transform;
    }

    private double[2] toReference(double x, double y)
    {
        auto transform = canvasTransform();
        if (previewUi !is null && previewUi.nativeUi() !is null)
        {
            double[2] targetPoint = transform.toUiTarget(x, y);
            double lx, ly;
            if (sulfur_ui_to_logical(previewUi.nativeUi(), targetPoint[0], targetPoint[1], &lx, &ly) ==
                SULFUR_STATUS_SUCCESS)
            {
                return [lx, ly];
            }
        }
        return transform.toReference(x, y);
    }

    // --- Drawing ---

    /// Renders the preview UI into its own frame-sized target with origin (0, 0), matching the
    /// Player's region convention (Sulfur ignores non-zero region origins during `sulfur_ui_render`).
    private void drawUi(GraphicsFrame frame)
    {
        auto sulfurFrame = cast(SulfurGraphicsFrame) frame;
        sulfur_graphics_target* target = sulfurFrame is null ? null : sulfurFrame.nativeTarget();
        if (target is null)
        {
            return;
        }
        cast(void) sulfur_graphics_clear(target, rgba(0.07f, 0.075f, 0.09f, 1));
        if (document is null || previewError.length != 0 || previewUi is null ||
            uiExtent.width == 0 || uiExtent.height == 0)
        {
            return;
        }
        previewUi.usePreviewFonts(true);
        scope (exit) previewUi.usePreviewFonts(false);
        previewUi.setPreviewRegion(0, 0, uiExtent.width, uiExtent.height, reference[0], reference[1]);
        previewUi.renderPreview(target, 1.0);
    }

    private bool ensureFrameQuad()
    {
        if (frameQuad !is null)
        {
            return true;
        }
        sulfur_graphics_context* native = graphicsAccess is null ? null : graphicsAccess.nativeGraphics();
        if (native is null)
        {
            return false;
        }
        immutable float[8] corners = [0, 0, 1, 0, 1, 1, 0, 1];
        immutable uint[6] indices = [0, 1, 2, 0, 2, 3];
        sulfur_graphics_geometry_description quad;
        quad.positions = corners.ptr;
        quad.position_components = 2;
        quad.vertex_count = 4;
        quad.texcoords = corners.ptr;
        quad.indices = indices.ptr;
        quad.index_count = 6;
        quad.topology = SULFUR_GRAPHICS_TRIANGLES;
        return sulfur_graphics_geometry_create(native, &quad, &frameQuad) == SULFUR_STATUS_SUCCESS;
    }

    private void draw(GraphicsFrame frame)
    {
        auto sulfurFrame = cast(SulfurGraphicsFrame) frame;
        sulfur_graphics_target* target = sulfurFrame is null ? null : sulfurFrame.nativeTarget();
        if (target is null)
        {
            return;
        }
        float width = bounds.width, height = bounds.height;
        cast(void) sulfur_graphics_set_orthographic(target, 0, width, 0, height);
        immutable background = rgba(0.13f, 0.14f, 0.16f, 1);
        if (document is null)
        {
            cast(void) sulfur_graphics_fill_rect(target, 0, 0, width, height, background);
            drawText(target, "Choose or create an interface file to edit it here.", 0, height / 2 - 10, 20,
                width, 14, rgba(0.62f, 0.65f, 0.72f, 1), true);
            return;
        }
        if (previewUi !is null && uiExtent.width > 0 && uiExtent.height > 0)
        {
            previewUi.setPreviewRegion(0, 0, uiExtent.width, uiExtent.height, reference[0], reference[1]);
        }
        auto transform = canvasTransform();
        float frameX = cast(float) transform.frameX, frameY = cast(float) transform.frameY;
        float frameWidth = cast(float) transform.frameWidth, frameHeight = cast(float) transform.frameHeight;
        double[4] framed = [transform.frameX, transform.frameY, transform.frameWidth, transform.frameHeight];
        sulfur_graphics_context* native = graphicsAccess.nativeGraphics();
        string caption = fileLabel() ~ " · " ~ reference[0].to!string ~ " × " ~ reference[1].to!string ~
            (showHidden ? " · showing hidden controls" : allRevealed ?
            " · everything starts hidden, so all controls show" : " · hidden controls show when selected");
        reportLayer("backdrop", backdrop.draw(native, target, frame.extent(), frame.scale(),
            BackdropKey(bounds, frame.extent(), framed, caption), (sulfur_graphics_target* layer) {
                cast(void) sulfur_graphics_set_orthographic(layer, 0, width, 0, height);
                cast(void) sulfur_graphics_fill_rect(layer, 0, 0, width, height, background);
                drawText(layer, caption, frameX, frameY - captionHeight - 2, frameWidth, captionHeight, 12,
                    rgba(0.55f, 0.58f, 0.65f, 1), false);
                cast(void) sulfur_graphics_fill_rect(layer, frameX - 1, frameY - 1, frameWidth + 2, frameHeight + 2,
                    rgba(0.30f, 0.32f, 0.38f, 1));
                cast(void) sulfur_graphics_fill_rect(layer, frameX, frameY, frameWidth, frameHeight,
                    rgba(0.07f, 0.075f, 0.09f, 1));
            }));

        if (previewError.length != 0)
        {
            drawText(target, previewError, frameX + 16, frameY + frameHeight / 2 - 10, 20,
                frameWidth - 32, 13, rgba(0.95f, 0.45f, 0.45f, 1), true);
            return;
        }

        if (uiImage.isValid() && ensureFrameQuad())
        {
            sulfur_graphics_target* uiTarget = graphicsAccess.nativeTarget(uiImage);
            sulfur_graphics_texture* uiTexture;
            if (uiTarget !is null && sulfur_graphics_target_get_texture(uiTarget, &uiTexture) == SULFUR_STATUS_SUCCESS &&
                uiTexture !is null)
            {
                if (sulfur_graphics_push_state(target) == SULFUR_STATUS_SUCCESS)
                {
                    auto mapping = sulfur_transform_2d_to_mat4f(
                        sulfur_transform_2d_matrix_f64(transform.frameWidth, 0, 0, transform.frameHeight,
                            transform.frameX, transform.frameY));
                    if (sulfur_graphics_apply_transform(target, mapping) == SULFUR_STATUS_SUCCESS)
                    {
                        cast(void) sulfur_graphics_draw_textured(target, frameQuad, uiTexture, null,
                            SULFUR_GRAPHICS_FILTER_LINEAR, rgba(1, 1, 1, 1));
                    }
                    cast(void) sulfur_graphics_pop_state(target);
                }
            }
        }

        reportLayer("guides", guides.draw(native, target, frame.extent(), frame.scale(),
            GuidesKey(controlsRevision, bounds, frame.extent(), framed,
                [transform.scaleX, transform.scaleY, transform.offsetX, transform.offsetY]),
            (sulfur_graphics_target* layer) {
                cast(void) sulfur_graphics_set_orthographic(layer, 0, width, 0, height);
                cast(void) sulfur_graphics_set_clip_mapped(layer, frameX, frameY, frameWidth, frameHeight);
                drawGuides(layer, transform);
            }));

        cast(void) sulfur_graphics_set_clip_mapped(target, frameX, frameY, frameWidth, frameHeight);

        if (dragMode == DragMode.reparent && dropTarget < rowHandles.length)
        {
            double dx, dy, dw, dh;
            if (controlBounds(dropTarget, dx, dy, dw, dh))
            {
                outline(target, dx, dy, dw, dh, transform, rgba(0.35f, 0.85f, 0.5f, 1), 2);
            }
        }
        foreach (row; selection)
        {
            if (row == selected || row >= rowShown.length || !rowShown[row]) continue;
            double x, y, w, h;
            if (controlBounds(row, x, y, w, h))
                outline(target, x, y, w, h, transform, rgba(0.33f, 0.83f, 1.0f, 1), 2);
        }
        if (selected < rowShown.length && rowShown[selected])
        {
            double sx, sy, sw, sh;
            if (controlBounds(selected, sx, sy, sw, sh))
            {
                if (document.nodes[selected].kind == "button")
                {
                    double padX = 3 / (transform.scaleX > 0.01 ? transform.scaleX : 0.01);
                    double padY = 3 / (transform.scaleY > 0.01 ? transform.scaleY : 0.01);
                    sx -= padX;
                    sy -= padY;
                    sw += padX * 2;
                    sh += padY * 2;
                }
                outline(target, sx, sy, sw, sh, transform, rgba(0.30f, 0.62f, 1.0f, 1), 2);
                double[2] tagAt = transform.toScreen(sx, sy);
                float tagX = cast(float) tagAt[0], tagY = cast(float) tagAt[1];
                string tag = document.nodes[selected].displayKind() ~
                    (document.nodes[selected].identifier.length != 0 ? " · " ~ document.nodes[selected].identifier : "") ~
                    (rowRevealed[selected] ? " (hidden)" : "");
                float tagWidth = cast(float) measureOverlayText(tag, 11) + 10;
                float tagTop = tagY - 16 < frameY ? tagY : tagY - 16;
                cast(void) sulfur_graphics_fill_rect(target, tagX, tagTop, tagWidth, 16, rgba(0.30f, 0.62f, 1.0f, 1));
                drawText(target, tag, tagX + 5, tagTop, tagWidth, 16, 11, rgba(1, 1, 1, 1), false);
            }
        }
        cast(void) sulfur_graphics_set_clip_mapped(target, 0, 0, width, height);

        // Draw motion endpoints outside the frame clip so partially offscreen positions remain visible.
        if (selection.length == 1 && !motionPlaying && selected < rowShown.length && rowShown[selected])
        {
            double sx, sy, sw, sh;
            UiMotion path = (dragMode == DragMode.motionStart || dragMode == DragMode.motionEnd) ?
                dragMotion : document.motion(selected);
            if (path.enabled && controlBounds(selected, sx, sy, sw, sh))
            {
                PreviewBox box;
                box.shown = true;
                box.x = sx;
                box.y = sy;
                box.width = sw;
                box.height = sh;
                drawMotionOverlay(target, box, path, transform);
            }
        }
        drawResizeHandles(target);
    }

    private void drawResizeHandles(sulfur_graphics_target* target)
    {
        immutable fill = rgba(1, 1, 1, 1), edge = rgba(0.10f, 0.36f, 0.78f, 1);
        enum float side = resizeHandleSize;
        auto handles = selectedHandles();
        foreach (handle; handles)
        {
            float x = cast(float) handle.x - side / 2, y = cast(float) handle.y - side / 2;
            cast(void) sulfur_graphics_fill_rect(target, x, y, side, side, fill);
            cast(void) sulfur_graphics_stroke_rect(target, x, y, side, side, 1.5f, edge);
        }
        if (!pointerInside || (pressing && dragMode != DragMode.resize))
        {
            return;
        }
        auto active = pressing ? ResizeHandle(resizeEdges) : hitResizeHandle(handles, pointerX, pointerY);
        if (active.edges != ResizeEdge.none)
        {
            drawResizeCursor(target, active.direction());
        }
    }

    /// Sulfur has no call that changes the pointer's shape, so the resize cursor is drawn beside it.
    private void drawResizeCursor(sulfur_graphics_target* target, const double[2] direction)
    {
        enum double half = 10, head = 5;
        double x = pointerX + 18 > bounds.width - half ? pointerX - 18 : pointerX + 18;
        double y = pointerY - 16 < half ? pointerY + 26 : pointerY - 16;
        foreach (pass; 0 .. 2)
        {
            immutable color = pass == 0 ? rgba(0.05f, 0.06f, 0.08f, 1) : rgba(1, 1, 1, 1);
            float thickness = pass == 0 ? 5 : 2;
            void line(double fromX, double fromY, double toX, double toY)
            {
                cast(void) sulfur_graphics_stroke_line(target, cast(float) fromX, cast(float) fromY,
                    cast(float) toX, cast(float) toY, thickness, color);
            }
            line(x - direction[0] * half, y - direction[1] * half, x + direction[0] * half, y + direction[1] * half);
            foreach (way; [-1.0, 1.0])
            {
                double tipX = x + way * direction[0] * half, tipY = y + way * direction[1] * half;
                double backX = tipX - way * direction[0] * head, backY = tipY - way * direction[1] * head;
                line(tipX, tipY, backX - direction[1] * head, backY + direction[0] * head);
                line(tipX, tipY, backX + direction[1] * head, backY - direction[0] * head);
            }
        }
    }

    /// Follows the pointer while nothing is dragged, to show the resize cursor over a handle.
    private void hover(bool inside, double x, double y)
    {
        auto handles = selectedHandles();
        bool before = pointerInside && hitResizeHandle(handles, pointerX, pointerY).edges != ResizeEdge.none;
        pointerInside = inside;
        pointerX = x;
        pointerY = y;
        if (before || (inside && hitResizeHandle(handles, x, y).edges != ResizeEdge.none))
        {
            redraw();
        }
    }

    /// Faint container outlines and tints on controls shown although they start hidden.
    private void drawGuides(sulfur_graphics_target* target, const CanvasTransform transform)
    {
        foreach (row, node; document.nodes)
        {
            if (row >= rowShown.length || !rowShown[row])
            {
                continue;
            }
            double bx, by, bw, bh;
            if (!controlBounds(row, bx, by, bw, bh))
            {
                continue;
            }
            double[2] topLeft = transform.toScreen(bx, by);
            float x = cast(float) topLeft[0];
            float y = cast(float) topLeft[1];
            float w = cast(float) (bw * transform.scaleX);
            float h = cast(float) (bh * transform.scaleY);
            if (rowRevealed[row])
            {
                cast(void) sulfur_graphics_fill_rect(target, x, y, w, h, rgba(0.30f, 0.62f, 1.0f, 0.05f));
            }
            if (isContainerKind(node.kind))
            {
                cast(void) sulfur_graphics_stroke_rect(target, x, y, w, h, 1, rgba(0.6f, 0.65f, 0.8f, 0.16f));
            }
        }
    }

    private static void reportLayer(string layer, sulfur_status status)
    {
        if (status != SULFUR_STATUS_SUCCESS)
        {
            stderr.writeln("The interface canvas could not replay its ", layer, ": ", status);
        }
    }

    private void drawMotionOverlay(sulfur_graphics_target* target, const PreviewBox box, const UiMotion path,
        const CanvasTransform transform)
    {
        auto endpoints = motionEndpoints(box, path, transform.scaleX);
        auto start = endpoints[0];
        auto end = endpoints[1];
        double[2] startCenter = transform.toScreen(start.x + start.width / 2, start.y + start.height / 2);
        double[2] endCenter = transform.toScreen(end.x + end.width / 2, end.y + end.height / 2);
        cast(void) sulfur_graphics_stroke_line(target, cast(float) startCenter[0], cast(float) startCenter[1],
            cast(float) endCenter[0], cast(float) endCenter[1], 2, rgba(0.95f, 0.78f, 0.35f, 0.85f));
        foreach (endpoint; endpoints)
        {
            bool isStart = endpoint.handle == MotionHandle.start;
            auto color = isStart ? rgba(0.25f, 0.82f, 0.55f, 0.95f) : rgba(0.96f, 0.68f, 0.25f, 0.95f);
            double[2] epAt = transform.toScreen(endpoint.x, endpoint.y);
            float ex = cast(float) epAt[0];
            float ey = cast(float) epAt[1];
            float ew = cast(float) (endpoint.width * transform.scaleX);
            float eh = cast(float) (endpoint.height * transform.scaleY);
            cast(void) sulfur_graphics_stroke_rect(target, ex, ey, ew, eh, 1.5f, color);
            double[2] tagAt = transform.toScreen(endpoint.tagX, endpoint.tagY);
            float tx = cast(float) tagAt[0];
            float ty = cast(float) tagAt[1];
            float tw = cast(float) (endpoint.tagWidth * transform.scaleX);
            float th = cast(float) (endpoint.tagHeight * transform.scaleY);
            string label = isStart ? "Start" : "End";
            cast(void) sulfur_graphics_fill_rect(target, tx, ty, tw, th, color);
            drawText(target, label, tx + 4, ty, tw, th, 11, rgba(0.08f, 0.09f, 0.11f, 1), false);
        }
    }

    private string fileLabel()
    {
        return document is null ? "" : "ui/" ~ baseName(document.path);
    }

    private void outline(sulfur_graphics_target* target, double bx, double by, double bw, double bh,
        const CanvasTransform transform, sulfur_graphics_color color, float thickness)
    {
        double[2] topLeft = transform.toScreen(bx, by);
        float x = cast(float) topLeft[0], y = cast(float) topLeft[1];
        float w = cast(float) (bw * transform.scaleX), h = cast(float) (bh * transform.scaleY);
        if (w < 4)
        {
            w = 4;
        }
        if (h < 4)
        {
            h = 4;
        }
        cast(void) sulfur_graphics_stroke_rect(target, x - 1, y - 1, w + 2, h + 2, thickness, color);
    }

    private double measureOverlayText(string content, double size)
    {
        float width = 0;
        sulfur_graphics_context* native = graphicsAccess is null ? null : graphicsAccess.nativeGraphics();
        if (native is null || sulfur_graphics_text_measure(native, content.toStringz, cast(float) size, &width) !=
            SULFUR_STATUS_SUCCESS)
        {
            return estimateTextWidth(content, size);
        }
        return width;
    }

    private void drawText(sulfur_graphics_target* target, string content, float x, float top, float width,
        float height, float size, sulfur_graphics_color color, bool centered)
    {
        if (content.length == 0 || size < 3)
        {
            return;
        }
        sulfur_graphics_context* native = graphicsAccess is null ? null : graphicsAccess.nativeGraphics();
        float baseline = native is null ? top + height / 2 + size * 0.35f :
            sulfur_graphics_text_baseline(native, top, height, size);
        float left = x;
        if (centered)
        {
            float measured = cast(float) measureOverlayText(content, size);
            x += (width - measured) / 2;
            if (x < left)
            {
                x = left;
            }
        }
        float available = width > 1 ? width - (x - left) + 2 : 100_000;
        available = available > 1 ? available : 1;
        cast(void) sulfur_graphics_draw_text(target, content.toStringz, x, baseline, size, available, color);
    }

    // --- Input ---

    private static extern(C) sulfur_status onPaneInput(sulfur_pane* pane, const(sulfur_input_event)* event,
        sulfur_layout_rect area, sulfur_pane_input_result* result, void* user)
    {
        try
        {
            (cast(SulfurInterfaceCanvas) user).handleInput(*event, area, *result);
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void handleInput(const sulfur_input_event event, sulfur_layout_rect area,
        ref sulfur_pane_input_result result)
    {
        double x = event.x - area.x, y = event.y - area.y;
        switch (event.kind)
        {
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
                if (event.control_index != leftButton)
                {
                    return;
                }
                result.consumed = true;
                result.capture = true;
                pressing = true;
                dragMode = DragMode.none;
                pressX = x;
                pressY = y;
                double[2] point = toReference(x, y);
                pendingSingle = size_t.max;
                bool toggle = (event.modifiers & SULFUR_INPUT_MOD_CONTROL) != 0;
                bool additive = (event.modifiers & SULFUR_INPUT_MOD_SHIFT) != 0;
                // Resize handles come first. They are small and outside the control, which leaves the motion
                // handles and the control itself within reach.
                auto resize = toggle || additive ? ResizeHandle.init : hitResizeHandle(selectedHandles(), x, y);
                if (resize.edges != ResizeEdge.none)
                {
                    beginResize(resize.edges, x, y, point);
                    return;
                }
                if (selection.length == 1 && !toggle && !additive && !motionPlaying && document !is null && selected < rowShown.length && rowShown[selected])
                {
                    auto path = document.motion(selected);
                    double sx, sy, sw, sh;
                    if (path.enabled && controlBounds(selected, sx, sy, sw, sh))
                    {
                        PreviewBox baseBox;
                        baseBox.shown = true;
                        baseBox.x = sx;
                        baseBox.y = sy;
                        baseBox.width = sw;
                        baseBox.height = sh;
                        auto handle = hitMotionHandle(motionEndpoints(baseBox, path, canvasTransform().scaleX),
                            baseBox, point[0], point[1]);
                        if (handle != MotionHandle.none)
                        {
                            dragMode = handle == MotionHandle.start ? DragMode.motionStart : DragMode.motionEnd;
                            dragStartX = point[0];
                            dragStartY = point[1];
                            dragBaseX = handle == MotionHandle.start ? path.startX : path.endX;
                            dragBaseY = handle == MotionHandle.start ? path.startY : path.endY;
                            dragMotion = path;
                            return;
                        }
                    }
                }
                size_t hit = hitRowAt(point[0], point[1]);
                import std.algorithm.searching : canFind;
                // A press on the group may start a drag. Collapse only on an unmodified click.
                if (!toggle && !additive && selection.length > 1 && selection.canFind(hit))
                    pendingSingle = hit;
                else if (listener !is null)
                {
                    if (toggle || additive) pressing = false;
                    listener.canvasSelected(hit, toggle, additive);
                }
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED:
                if (!pressing)
                {
                    hover(true, x, y);
                    return;
                }
                result.consumed = true;
                double[2] point = toReference(x, y);
                if (dragMode == DragMode.resize)
                {
                    pointerX = x;
                    pointerY = y;
                    resizeTo(point[0] - dragStartX, point[1] - dragStartY);
                    redraw();
                    return;
                }
                if (dragMode == DragMode.motionStart || dragMode == DragMode.motionEnd)
                {
                    double nextX = round(dragBaseX + (point[0] - dragStartX));
                    double nextY = round(dragBaseY + (point[1] - dragStartY));
                    if (dragMode == DragMode.motionStart)
                    {
                        dragMotion.startX = nextX;
                        dragMotion.startY = nextY;
                    }
                    else
                    {
                        dragMotion.endX = nextX;
                        dragMotion.endY = nextY;
                    }
                    redraw();
                    return;
                }
                if (dragMode == DragMode.none && (abs(x - pressX) > 5 || abs(y - pressY) > 5) &&
                    selected < rowShown.length && selected != 0 && !motionPlaying)
                {
                    pendingSingle = size_t.max;
                    moving = document.movableRows(selection);
                    if (moving.length)
                    {
                        dragMode = DragMode.move;
                        double[2] start = toReference(pressX, pressY);
                        dragStartX = start[0];
                        dragStartY = start[1];
                        auto placement = document.controlLayout(moving[0]);
                        dragPlacementX = placement.x;
                        dragPlacementY = placement.y;
                    }
                    else
                    {
                        if (selection.length > 1) return;
                        dragMode = DragMode.reparent;
                    }
                }
                if (dragMode == DragMode.move)
                {
                    double dx = round(point[0] - dragStartX);
                    double dy = round(point[1] - dragStartY);
                    foreach (row; moving)
                    {
                        if (previewUi is null || row >= rowHandles.length || !rowHandles[row].isValid()) continue;
                        auto start = document.controlLayout(row);
                        previewUi.setPreviewPosition(rowHandles[row], start.x + dx, start.y + dy);
                        ++controlsRevision;
                    }
                    redraw();
                }
                else if (dragMode == DragMode.reparent)
                {
                    size_t target = dropContainerAt(x, y);
                    if (target != dropTarget)
                    {
                        dropTarget = target;
                        redraw();
                    }
                }
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED:
                if (!pressing)
                {
                    return;
                }
                result.consumed = true;
                pressing = false;
                auto mode = dragMode;
                dragMode = DragMode.none;
                if (mode == DragMode.none && pendingSingle != size_t.max && listener !is null)
                    listener.canvasSelected(pendingSingle);
                else if (mode == DragMode.resize)
                {
                    redraw();
                    if (resizeAfter != resizeBefore && listener !is null)
                    {
                        listener.canvasResized(selected, resizeAfter);
                    }
                }
                else if (mode == DragMode.motionStart || mode == DragMode.motionEnd)
                {
                    auto updated = dragMotion;
                    redraw();
                    if (listener !is null)
                    {
                        listener.canvasMotionChanged(selected, updated);
                    }
                }
                else if (mode == DragMode.move)
                {
                    double[2] point = toReference(x, y);
                    double newX = dragPlacementX + round(point[0] - dragStartX);
                    double newY = dragPlacementY + round(point[1] - dragStartY);
                    redraw();
                    if (listener !is null)
                    {
                        listener.canvasMove(moving[0], newX, newY);
                    }
                }
                else if (mode == DragMode.reparent)
                {
                    size_t target = dropTarget;
                    dropTarget = size_t.max;
                    redraw();
                    if (target != size_t.max && listener !is null)
                    {
                        listener.canvasMoveInto(selected, target);
                    }
                }
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_POINTER_LEFT:
                if (!pressing)
                {
                    hover(false, x, y);
                }
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_FOCUS_CHANGED:
                // The window or the pointer went away during the drag, so its release will not arrive.
                if (!event.focused)
                {
                    cast(void) cancelDrag();
                }
                return;
            default:
                return;
        }
    }

    private void beginResize(uint edges, double x, double y, double[2] point)
    {
        // Saves what was typed in the inspector, as selecting does, and lays the control out again.
        if (listener !is null)
        {
            listener.canvasSelected(selected);
        }
        if (selection.length != 1 || selected >= rowLayouts.length || !rowHandles[selected].isValid())
        {
            pressing = false;
            return;
        }
        dragMode = DragMode.resize;
        resizeEdges = edges;
        resizeBefore = resizeAfter = document.controlLayout(selected);
        dragStartX = point[0];
        dragStartY = point[1];
        pointerInside = true;
        pointerX = x;
        pointerY = y;
        redraw();
    }

    private size_t hitRowAt(double refX, double refY)
    {
        if (document is null || previewUi is null || previewUi.nativeUi() is null)
        {
            return size_t.max;
        }
        size_t hitRow = size_t.max;
        sulfur_ui_control* hit;
        if (sulfur_ui_hit_test(previewUi.nativeUi(), refX, refY, &hit) == SULFUR_STATUS_SUCCESS && hit !is null)
        {
            if (auto found = hit in nativeToRow)
            {
                hitRow = *found;
            }
        }
        // Sulfur skips disabled controls during sulfur_ui_hit_test even when hit_testable is true,
        // so check disabled controls by their real Sulfur bounds if drawn above the hit control.
        foreach_reverse (row; 0 .. rowShown.length)
        {
            if (hitRow != size_t.max && row <= hitRow)
            {
                break;
            }
            if (!rowShown[row] || !rowDisabled[row] || isContainerKind(document.nodes[row].kind))
            {
                continue;
            }
            double bx, by, bw, bh;
            if (controlBounds(row, bx, by, bw, bh) &&
                refX >= bx && refY >= by && refX < bx + bw && refY < by + bh)
            {
                return row;
            }
        }
        if (hitRow != size_t.max)
        {
            return hitRow;
        }
        foreach_reverse (row; 0 .. rowShown.length)
        {
            if (!rowShown[row] || !isContainerKind(document.nodes[row].kind))
            {
                continue;
            }
            double bx, by, bw, bh;
            if (controlBounds(row, bx, by, bw, bh) &&
                refX >= bx && refY >= by && refX < bx + bw && refY < by + bh)
            {
                return row;
            }
        }
        return size_t.max;
    }

    /// The row or column under (`x`, `y`) that the selection can move into, or `size_t.max`.
    private size_t dropContainerAt(double x, double y)
    {
        if (document is null || selected >= document.nodes.length)
        {
            return size_t.max;
        }
        double[2] point = toReference(x, y);
        foreach_reverse (row; 0 .. rowShown.length)
        {
            if (!rowShown[row] || !document.nodes[row].container || row == selected ||
                document.isInside(row, selected))
            {
                continue;
            }
            double bx, by, bw, bh;
            if (controlBounds(row, bx, by, bw, bh) &&
                point[0] >= bx && point[1] >= by && point[0] < bx + bw && point[1] < by + bh)
            {
                return row == document.nodes[selected].parent ? size_t.max : row;
            }
        }
        return size_t.max;
    }
}

private sulfur_graphics_color rgba(float r, float g, float b, float a)
{
    return sulfur_graphics_color(r, g, b, a);
}
