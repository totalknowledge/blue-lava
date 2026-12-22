// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The UI Designer's canvas. The open interface file is drawn at its reference size, scaled into a
/// framed screen with the selection outlined, into an offscreen Sulfur target whose texture is the
/// image of a label in the page's center column. The canvas is therefore part of the Designer's
/// interface, and dropdown lists and dialogs open over it like over any other control. A
/// transparent pane over the column takes the pointer: clicking a control selects it, and dragging
/// one onto a row or column moves it there. Controls are drawn with the project's own SVG skins,
/// images and fonts, resolved the way the game resolves `content://` references.
module bluelava.designer.interface_canvas;

import bluelava.designer.interface_designer;
import bluelava.designer.pages : designerCanvasIdentifier, designerCanvasImageIdentifier;
import bluelava.core.context : EngineContext;
import bluelava.core.resource_cache : ResourceHandle;
import std.algorithm.searching : startsWith;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, SulfurGraphicsFrame,
    sulfurGraphicsModuleIdentifier;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleIdentifier;
import bluelava.modules.ui.api : UiCapability, UiControlGeometry, UiControlHandle, UiStatus;
import bluelava.sulfur.native;
import core.time : MonoTime;
import bluelava.modules.ui.api : UiMotion, UiMotionRepeat;
import std.file : exists, isFile, read;
import std.math : abs, floor, round;
import std.string : toStringz;

/// The input pane sits above the Designer interface but draws nothing, so the interface (and any
/// dropdown list or dialog it opens) shows through it. The interface handles pointer input before
/// panes do, so an open list takes its clicks first.
private enum int inputStackingOrder = 40;

private enum size_t leftButton = 2;

private enum : uint
{
    keyUp = 103,
    keyDown = 108,
    keyD = 32,
    keyDelete = 111,
}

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
    private sulfur_input_context* nativeInput;
    private InterfaceCanvasListener listener;
    private sulfur_runtime_hook frameHook;
    private bool hooked;

    private SulfurUiTextureAccess uiTextures;
    private GraphicsHandle pane;
    private GraphicsHandle image;
    private GraphicsExtent imageExtent;
    private sulfur_graphics_texture* shownTexture;
    private bool imageStale;
    private PaneBounds bounds;
    private bool wantVisible;
    private bool paneVisible;
    private SkinArtwork artwork;

    private InterfaceDocument document;
    private size_t selected = size_t.max;
    private bool showHidden;
    private size_t buttonPreview;
    private PreviewBox[] boxes;
    private struct MovingBox
    {
        size_t row;
        double x;
        double y;
        UiMotion path;
    }
    private MovingBox[] moving;
    private MonoTime previewStart;
    private string screenBackground;
    private double[2] reference = [1280, 720];

    private enum DragMode { none, reparent, move, motionStart, motionEnd }

    private bool pressing;
    private DragMode dragMode;
    private double pressX, pressY;
    private double dragStartX, dragStartY;
    private double dragBaseX, dragBaseY;
    private double dragPlacementX, dragPlacementY;
    private UiMotion dragMotion;
    private size_t dropTarget = size_t.max;

    this(EngineContext context, UiCapability ui)
    {
        this.context = context;
        this.ui = ui;
        geometry = cast(UiControlGeometry) ui;
        uiTextures = cast(SulfurUiTextureAccess) ui;
        graphics = cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
        graphicsAccess = cast(SulfurGraphicsAccess) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        auto input = cast(SulfurInputAccess) context.modules().activeModule(sulfurInputModuleIdentifier);
        nativeInput = input is null ? null : input.nativeInput();
        if (available())
            hooked = context.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 0, &onFrame, cast(void*) this,
                &frameHook) == SULFUR_STATUS_SUCCESS;
    }

    /// True when the providers the canvas draws with are active.
    bool available()
    {
        return geometry !is null && uiTextures !is null && graphics !is null && graphicsAccess !is null &&
            graphics.windowed();
    }

    void close()
    {
        if (image.isValid())
        {
            cast(void) uiTextures.setControlTexture(ui.findControl(designerCanvasImageIdentifier).value, null, 0, 0,
                0, 0);
            cast(void) graphics.destroy(image);
        }
        image = GraphicsHandle.init;
        if (pane.isValid())
            cast(void) graphics.destroy(pane);
        pane = GraphicsHandle.init;
        artwork.release();
        if (hooked)
            cast(void) context.removeRuntimeHook(frameHook);
        hooked = false;
    }

    void setListener(InterfaceCanvasListener listener)
    {
        this.listener = listener;
    }

    void show(InterfaceDocument document, size_t selected, bool showHidden, size_t buttonPreview = 0)
    {
        this.buttonPreview = buttonPreview;
        this.document = document;
        this.selected = selected;
        this.showHidden = showHidden;
        relayout();
    }

    void setVisible(bool visible)
    {
        wantVisible = visible;
        if (!visible)
        {
            pressing = false;
            dragMode = DragMode.none;
        }
        updatePane();
    }

    void previewMotion(bool playing)
    {
        previewStart = playing ? MonoTime.currTime : MonoTime.init;
        relayout();
    }

    private void advanceMotion()
    {
        if (!moving.length || !wantVisible)
        {
            return;
        }
        double elapsed = (MonoTime.currTime - previewStart).total!"nsecs" / 1.0e9;
        bool active;
        foreach (ref entry; moving)
        {
            auto offset = entry.path.offset(elapsed);
            boxes[entry.row].x = entry.x + offset[0];
            boxes[entry.row].y = entry.y + offset[1];
            active |= entry.path.repeat != UiMotionRepeat.once || elapsed < entry.path.duration;
        }
        if (!active)
        {
            moving = null;
        }
        redraw();
    }

    private void relayout()
    {
        moving = null;
        if (document is null)
        {
            boxes = null;
        }
        else
        {
            reference = document.referenceSize();
            string background = document.background();
            if (artwork.sourceRoot != document.sourceRoot() || screenBackground != background)
            {
                artwork.reset(context, graphicsAccess.nativeGraphics(), document.sourceRoot());
                screenBackground = background;
            }
            boxes = layoutInterface(document, selected, &measureText, showHidden, buttonPreview);
            if (previewStart != MonoTime.init)
            {
                foreach (row, ref box; boxes)
                {
                    auto path = document.motion(row);
                    if (box.shown && path.enabled)
                    {
                        moving ~= MovingBox(row, box.x, box.y, path);
                    }
                }
            }
        }
        redraw();
    }

    private double measureText(string text, double size, string font = null)
    {
        float width = 0;
        sulfur_graphics_font* face = artwork.font(font);
        if (face !is null && sulfur_graphics_font_measure(face, text.toStringz, cast(float) size, &width) ==
            SULFUR_STATUS_SUCCESS)
            return width;
        sulfur_graphics_context* native = graphicsAccess is null ? null : graphicsAccess.nativeGraphics();
        if (native is null || sulfur_graphics_text_measure(native, text.toStringz, cast(float) size, &width) !=
            SULFUR_STATUS_SUCCESS)
            return estimateTextWidth(text, size);
        return width;
    }

    private void redraw()
    {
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
            return;
        PaneBounds previous = bounds;
        bool laidOut = refreshBounds();
        if (!laidOut || (!wantVisible && !pane.isValid()))
            return;
        if (!pane.isValid())
        {
            PaneDescription description;
            description.bounds = bounds;
            description.stackingOrder = inputStackingOrder;
            description.visible = false;
            description.redrawEveryFrame = false;
            pane = graphics.createPane(description, (GraphicsFrame) {});
            sulfur_pane* native = pane.isValid() ? graphicsAccess.nativePane(pane) : null;
            if (native is null ||
                sulfur_pane_set_input_handler(native, &onPaneInput, cast(void*) this) != SULFUR_STATUS_SUCCESS)
                return;
            paneVisible = false;
        }
        if (bounds != previous)
            cast(void) graphics.setPaneBounds(pane, bounds);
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
            return;
        if (bounds != previous)
            redraw();
        sulfur_graphics_texture* texture;
        sulfur_graphics_target* target = graphicsAccess.nativeTarget(image);
        if (target is null || sulfur_graphics_target_get_texture(target, &texture) != SULFUR_STATUS_SUCCESS)
            return;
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
            return 1;
        double density = pixels.width / width;
        return density >= 1 && density <= 4 ? density : 1;
    }

    private bool refreshBounds()
    {
        UiControlHandle surface = ui.findControl(designerCanvasIdentifier);
        double x, y, width, height;
        if (!surface.isValid() || geometry.controlBounds(surface, x, y, width, height) != UiStatus.success ||
            width < 2 || height < 2)
            return false;
        bounds = PaneBounds(cast(int) x, cast(int) y, cast(uint) width, cast(uint) height);
        return true;
    }

    // --- Mapping between the pane and the interface's reference coordinates ---

    private double scale()
    {
        double width = bounds.width - 2 * margin;
        double height = bounds.height - 2 * margin - captionHeight;
        double s = width / reference[0];
        if (height / reference[1] < s)
            s = height / reference[1];
        return s > 0.01 ? s : 0.01;
    }

    /// Top-left corner of the framed screen in the pane.
    private double[2] origin()
    {
        double s = scale();
        return [
            floor((bounds.width - reference[0] * s) / 2),
            floor(captionHeight + margin + (bounds.height - 2 * margin - captionHeight - reference[1] * s) / 2),
        ];
    }

    private double[2] toReference(double x, double y)
    {
        double s = scale();
        double[2] at = origin();
        return [(x - at[0]) / s, (y - at[1]) / s];
    }

    // --- Drawing ---

    private void draw(GraphicsFrame frame)
    {
        auto sulfurFrame = cast(SulfurGraphicsFrame) frame;
        sulfur_graphics_target* target = sulfurFrame is null ? null : sulfurFrame.nativeTarget();
        if (target is null)
            return;
        float width = bounds.width, height = bounds.height;
        cast(void) sulfur_graphics_set_orthographic(target, 0, width, 0, height);
        artwork.density = imageExtent.width / (width > 0 ? width : 1);
        cast(void) sulfur_graphics_fill_rect(target, 0, 0, width, height, rgba(0.13f, 0.14f, 0.16f, 1));
        if (document is null)
        {
            text(target, "Choose or create an interface file to edit it here.", 0, height / 2 - 10, 20,
                width, 14, rgba(0.62f, 0.65f, 0.72f, 1), true);
            return;
        }
        double s = scale();
        double[2] at = origin();
        float frameX = cast(float) at[0], frameY = cast(float) at[1];
        float frameWidth = cast(float) (reference[0] * s), frameHeight = cast(float) (reference[1] * s);
        import std.conv : to;
        text(target, fileLabel() ~ " · " ~ reference[0].to!string ~ " × " ~ reference[1].to!string ~
            (showHidden ? " · showing hidden controls" : boxes.length != 0 && boxes[0].allRevealed ?
            " · everything starts hidden, so all controls show" : " · hidden controls show when selected"), frameX, frameY - captionHeight - 2, frameWidth, captionHeight, 12,
            rgba(0.55f, 0.58f, 0.65f, 1), false);
        // The target screen: a dark backdrop with a soft border.
        cast(void) sulfur_graphics_fill_rect(target, frameX - 1, frameY - 1, frameWidth + 2, frameHeight + 2,
            rgba(0.30f, 0.32f, 0.38f, 1));
        cast(void) sulfur_graphics_fill_rect(target, frameX, frameY, frameWidth, frameHeight,
            rgba(0.07f, 0.075f, 0.09f, 1));
        cast(void) sulfur_graphics_set_clip_mapped(target, frameX, frameY, frameWidth, frameHeight);
        foreach (row, box; boxes)
        {
            if (box.shown)
                drawBox(target, row, box, at, s);
        }
        if (dragMode == DragMode.reparent && dropTarget < boxes.length)
            outline(target, boxes[dropTarget], at, s, rgba(0.35f, 0.85f, 0.5f, 1), 2);
        if (selected < boxes.length && boxes[selected].shown)
        {
            PreviewBox box = boxes[selected];
            if (box.kind == "button")
            {
                double margin = 3 / s;
                box.x -= margin;
                box.y -= margin;
                box.width += margin * 2;
                box.height += margin * 2;
            }
            outline(target, box, at, s, rgba(0.30f, 0.62f, 1.0f, 1), 2);
            float tagX = cast(float) (at[0] + box.x * s), tagY = cast(float) (at[1] + box.y * s);
            string tag = document.nodes[selected].displayKind() ~ (document.nodes[selected].identifier.length != 0 ?
                " · " ~ document.nodes[selected].identifier : "") ~ (box.revealed ? " (hidden)" : "");
            float tagWidth = cast(float) measureText(tag, 11) + 10;
            float tagTop = tagY - 16 < frameY ? tagY : tagY - 16;
            cast(void) sulfur_graphics_fill_rect(target, tagX, tagTop, tagWidth, 16, rgba(0.30f, 0.62f, 1.0f, 1));
            text(target, tag, tagX + 5, tagTop, tagWidth, 16, 11, rgba(1, 1, 1, 1), false);
        }
        cast(void) sulfur_graphics_set_clip_mapped(target, 0, 0, width, height);
        // Draw motion endpoints outside the frame clip so partially offscreen positions remain visible.
        if (previewStart == MonoTime.init && selected < boxes.length && boxes[selected].shown)
        {
            UiMotion path = (dragMode == DragMode.motionStart || dragMode == DragMode.motionEnd) ?
                dragMotion : document.motion(selected);
            if (path.enabled)
                drawMotionOverlay(target, boxes[selected], path, at, s);
        }
    }

    private void drawMotionOverlay(sulfur_graphics_target* target, const PreviewBox box, const UiMotion path,
        const double[2] at, double s)
    {
        auto endpoints = motionEndpoints(box, path, s);
        auto start = endpoints[0];
        auto end = endpoints[1];
        float startCx = cast(float) (at[0] + (start.x + start.width / 2) * s);
        float startCy = cast(float) (at[1] + (start.y + start.height / 2) * s);
        float endCx = cast(float) (at[0] + (end.x + end.width / 2) * s);
        float endCy = cast(float) (at[1] + (end.y + end.height / 2) * s);
        cast(void) sulfur_graphics_stroke_line(target, startCx, startCy, endCx, endCy, 2,
            rgba(0.95f, 0.78f, 0.35f, 0.85f));
        foreach (endpoint; endpoints)
        {
            bool isStart = endpoint.handle == MotionHandle.start;
            auto color = isStart ? rgba(0.25f, 0.82f, 0.55f, 0.95f) : rgba(0.96f, 0.68f, 0.25f, 0.95f);
            float ex = cast(float) (at[0] + endpoint.x * s);
            float ey = cast(float) (at[1] + endpoint.y * s);
            float ew = cast(float) (endpoint.width * s);
            float eh = cast(float) (endpoint.height * s);
            cast(void) sulfur_graphics_stroke_rect(target, ex, ey, ew, eh, 1.5f, color);
            float tx = cast(float) (at[0] + endpoint.tagX * s);
            float ty = cast(float) (at[1] + endpoint.tagY * s);
            float tw = cast(float) (endpoint.tagWidth * s);
            float th = cast(float) (endpoint.tagHeight * s);
            string label = isStart ? "Start" : "End";
            cast(void) sulfur_graphics_fill_rect(target, tx, ty, tw, th, color);
            text(target, label, tx + 4, ty, tw, th, 11, rgba(0.08f, 0.09f, 0.11f, 1), false);
        }
    }

    private string fileLabel()
    {
        import std.path : baseName;
        return document is null ? "" : "ui/" ~ baseName(document.path);
    }

    private void drawBox(sulfur_graphics_target* target, size_t row, PreviewBox box, double[2] at, double s)
    {
        float x = cast(float) (at[0] + box.x * s), y = cast(float) (at[1] + box.y * s);
        float w = cast(float) (box.width * s), h = cast(float) (box.height * s);
        float size = cast(float) (box.fontSize * s);
        sulfur_graphics_color ink = box.hasTextColor ? rgba(box.textColor) : rgba(0.92f, 0.93f, 0.96f, 1);
        if (box.revealed)
            cast(void) sulfur_graphics_fill_rect(target, x, y, w, h, rgba(0.30f, 0.62f, 1.0f, 0.05f));
        if (box.kind == "button")
        {
            drawButton(target, box, x, y, w, h, s, ink);
            return;
        }
        if (box.hasBackground)
        {
            // Sulfur reserves a one-pixel border on labels even when the border is transparent.
            float inset = box.kind == "label" ? cast(float) s : 0;
            float radius = cast(float) ((box.kind == "label" ? 6 : 4) * s);
            if (w > 2 * inset && h > 2 * inset)
                cast(void) sulfur_graphics_fill_rounded_rect(target, x + inset, y + inset, w - 2 * inset,
                    h - 2 * inset, radius - inset, rgba(box.background));
        }
        if (box.skins.length != 0 && drawSkinned(target, box, x, y, w, h, s, ink))
            return;
        switch (box.kind)
        {
            case "row":
            case "column":
            case "pane":
            case "tabs":
                // Containers show only as faint guides, so the layout reads without covering it.
                cast(void) sulfur_graphics_stroke_rect(target, x, y, w, h, 1, rgba(0.6f, 0.65f, 0.8f, 0.16f));
                return;
            case "textField":
            case "dropdown":
                cast(void) sulfur_graphics_fill_rounded_rect(target, x, y, w, h, cast(float) (4 * s),
                    rgba(0.04f, 0.045f, 0.06f, 1));
                cast(void) sulfur_graphics_stroke_rect(target, x, y, w, h, 1, rgba(0.45f, 0.48f, 0.56f, 1));
                text(target, box.text, x + cast(float) (8 * s), y, w - cast(float) (16 * s), h, size,
                    box.kind == "textField" && !box.hasTextColor ? rgba(0.55f, 0.58f, 0.65f, 1) : ink, false, box);
                return;
            case "checkbox":
            case "radioButton":
            case "toggleSwitch":
                float mark = cast(float) ((box.fontSize - 2) * s);
                cast(void) sulfur_graphics_stroke_rect(target, x, y + (h - mark) / 2, mark, mark, 1.5f, ink);
                text(target, box.text, x + mark + cast(float) (8 * s), y, w - mark - cast(float) (8 * s), h, size, ink, false, box);
                return;
            case "slider":
            case "progress":
                cast(void) sulfur_graphics_fill_rounded_rect(target, x, y + h / 2 - 2, w, 4, 2,
                    rgba(0.45f, 0.48f, 0.56f, 1));
                cast(void) sulfur_graphics_fill_rounded_rect(target, x, y + h / 2 - 2, w * 0.4f, 4, 2,
                    rgba(0.30f, 0.62f, 1.0f, 1));
                return;
            default:
                drawContent(target, box, x, y, w, h, size, ink, false, s);
                return;
        }
    }

    private void drawButton(sulfur_graphics_target* target, PreviewBox box, float x, float y, float w, float h,
        double scale, sulfur_graphics_color ink)
    {
        import std.algorithm.comparison : min, max;
        auto paint = box.button;
        bool skinned = box.skins.length && artwork.drawSkin(target, box.skins[0], x, y, w, h, scale,
            paint.disabled ? 0.48f : 1.0f);
        bool separateRing = paint.focused && (skinned || paint.fill[3] < 1 || box.focusSkin.resource.length != 0);
        if (!skinned)
        {
            float radius = min(cast(float) (paint.radius * scale), min(w, h) / 2);
            float inset = cast(float) (scale * (paint.focused && !separateRing ? 2 : 1));
            auto edge = separateRing ? paint.unfocusedBorder : paint.edge;
            cast(void) sulfur_graphics_fill_rounded_rect(target, x, y, w, h, radius, rgba(edge));
            if (w > 2 * inset && h > 2 * inset)
            {
                cast(void) sulfur_graphics_fill_rounded_rect(target, x + inset, y + inset, w - 2 * inset,
                    h - 2 * inset, max(radius - inset, 0.0f), rgba(paint.fill));
            }
        }
        drawContent(target, box, x, y, w, h, cast(float) (box.fontSize * scale), ink, true, scale);
        if (paint.focused && box.focusSkin.resource.length)
        {
            artwork.drawSkin(target, box.focusSkin, x, y, w, h, scale);
        }
        else if (separateRing)
        {
            cast(void) sulfur_graphics_stroke_rect(target, x, y, w, h, cast(float) (2 * scale), rgba(paint.edge));
        }
    }

    /// A label's or button's icon placeholder and text.
    private void drawContent(sulfur_graphics_target* target, PreviewBox box, float x, float y, float w, float h,
        float size, sulfur_graphics_color ink, bool centered, double s)
    {
        float iconWidth = box.icon ? cast(float) (box.iconWidth * s) : 0;
        float iconHeight = box.icon ? cast(float) (box.iconHeight * s) : 0;
        float textWidth = box.text.length == 0 ? 0 : cast(float) (measureText(box.text, box.fontSize, box.font) * s);
        if (box.kind == "label" && box.text.length && !box.image)
        {
            float inset = cast(float) (box.paddingX * s);
            x += inset;
            w -= 2 * inset;
        }
        float gap = box.icon && box.text.length != 0 ? cast(float) (box.iconGap * s) : 0;
        float total = iconWidth + gap + textWidth;
        float start = centered && total < w ? x + (w - total) / 2 : x;
        if (box.image && artwork.drawImage(target, box.iconResource, x, y, w, h))
        {
            if (box.text.length != 0)
                text(target, box.text, x, y, w, h, size, ink, centered, box);
            return;
        }
        if (box.icon && artwork.drawImage(target, box.iconResource, start, y + (h - iconHeight) / 2, iconWidth,
            iconHeight))
        {
        }
        else if (box.icon)
        {
            float iconY = y + (h - iconHeight) / 2;
            cast(void) sulfur_graphics_fill_rounded_rect(target, start, iconY, iconWidth, iconHeight, 3,
                rgba(1, 1, 1, 0.08f));
            cast(void) sulfur_graphics_stroke_rect(target, start, iconY, iconWidth, iconHeight, 1, rgba(1, 1, 1, 0.25f));
            cast(void) sulfur_graphics_stroke_line(target, start, iconY, start + iconWidth, iconY + iconHeight, 1,
                rgba(1, 1, 1, 0.18f));
            cast(void) sulfur_graphics_stroke_line(target, start + iconWidth, iconY, start, iconY + iconHeight, 1,
                rgba(1, 1, 1, 0.18f));
        }
        if (box.text.length != 0)
            text(target, box.text, start + iconWidth + gap, y, w - (start + iconWidth + gap - x), h, size, ink, false,
                box);
    }

    /// Draws a control with the SVG skins its file gives it, the way the game's interface draws
    /// it at rest. False when no skin could be drawn, so the plain look is drawn instead.
    private bool drawSkinned(sulfur_graphics_target* target, PreviewBox box, float x, float y, float w, float h,
        double s, sulfur_graphics_color ink)
    {
        float size = cast(float) (box.fontSize * s);
        bool drew;
        float markWidth = 0;
        foreach (skin; box.skins)
        {
            float sx = x, sy = y, sw = w, sh = h;
            switch (skin.layer)
            {
                case "trackContent":
                    sw = w * 0.4f;
                    break;
                case "thumb":
                    sw = sh = h;
                    sx = x + w * 0.4f - h / 2;
                    break;
                case "indicator":
                    sw = sh = h;
                    markWidth = h;
                    break;
                default:
                    break;
            }
            drew = artwork.drawSkin(target, skin, sx, sy, sw, sh, s) || drew;
        }
        if (!drew)
            return false;
        switch (box.kind)
        {
            case "checkbox":
            case "radioButton":
            case "toggleSwitch":
                if (markWidth == 0)
                {
                    markWidth = cast(float) ((box.fontSize + 4) * s);
                    cast(void) sulfur_graphics_stroke_rect(target, x + 6, y + (h - markWidth) / 2, markWidth, markWidth,
                        1.5f, ink);
                }
                text(target, box.text, x + markWidth + cast(float) (12 * s), y, w - markWidth, h, size, ink, false, box);
                break;
            case "textField":
            case "dropdown":
                text(target, box.text, x + cast(float) (12 * s), y, w - cast(float) (24 * s), h, size, ink, false, box);
                break;
            case "slider":
            case "progress":
                break;
            default:
                drawContent(target, box, x, y, w, h, size, ink, false, s);
                break;
        }
        return true;
    }

    private void outline(sulfur_graphics_target* target, PreviewBox box, double[2] at, double s,
        sulfur_graphics_color color, float thickness)
    {
        float x = cast(float) (at[0] + box.x * s), y = cast(float) (at[1] + box.y * s);
        float w = cast(float) (box.width * s), h = cast(float) (box.height * s);
        if (w < 4)
            w = 4;
        if (h < 4)
            h = 4;
        cast(void) sulfur_graphics_stroke_rect(target, x - 1, y - 1, w + 2, h + 2, thickness, color);
    }

    /// `content` in a box from `top` of `height`, vertically centered on its baseline, in the
    /// style font and with the text shadow of `style` when it has them.
    private void text(sulfur_graphics_target* target, string content, float x, float top, float width, float height,
        float size, sulfur_graphics_color color, bool centered, const PreviewBox style = PreviewBox.init)
    {
        if (content.length == 0 || size < 3)
            return;
        sulfur_graphics_font* face = artwork.font(style.font);
        float baseline;
        sulfur_graphics_font_metrics metrics;
        if (face !is null && sulfur_graphics_font_get_metrics(face, size, &metrics) == SULFUR_STATUS_SUCCESS)
        {
            float descent = metrics.descent < 0 ? -metrics.descent : metrics.descent;
            baseline = top + (height - (metrics.ascent + descent)) / 2 + metrics.ascent;
        }
        else
        {
            sulfur_graphics_context* native = graphicsAccess.nativeGraphics();
            baseline = native is null ? top + height / 2 + size * 0.35f :
                sulfur_graphics_text_baseline(native, top, height, size);
        }
        float left = x;
        double scaleToSize = style.fontSize > 0 ? size / style.fontSize : 1;
        if (centered)
        {
            float measured = cast(float) (face is null ? measureText(content, size) :
                measureText(content, style.fontSize, style.font) * scaleToSize);
            x += (width - measured) / 2;
            if (x < left)
                x = left;
        }
        // Sulfur truncates text wider than max_width with an ellipsis, so zero would draw nothing.
        float available = width > 1 ? width - (x - left) + 2 : 100_000;
        available = available > 1 ? available : 1;
        auto text = content.toStringz;
        if (style.hasTextShadow)
        {
            sulfur_graphics_text_shadow shadow = {
                color: rgba(style.shadowColor),
                offset_x: cast(float) (style.shadowX * scaleToSize),
                offset_y: cast(float) (style.shadowY * scaleToSize),
                blur: cast(float) (style.shadowBlur * scaleToSize),
            };
            cast(void) sulfur_graphics_draw_text_shadow(target, face, text, x, baseline, size, available,
                sulfur_graphics_text_alignment.SULFUR_GRAPHICS_TEXT_LEFT, &shadow);
        }
        if (face !is null)
            cast(void) sulfur_graphics_draw_font_text(target, face, text, x, baseline, size, available,
                sulfur_graphics_text_alignment.SULFUR_GRAPHICS_TEXT_LEFT, color);
        else
            cast(void) sulfur_graphics_draw_text(target, text, x, baseline, size, available, color);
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
        bool control = (event.modifiers & SULFUR_INPUT_MOD_CONTROL) != 0;
        bool alt = (event.modifiers & SULFUR_INPUT_MOD_ALT) != 0;
        double x = event.x - area.x, y = event.y - area.y;
        switch (event.kind)
        {
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
                if (event.control_index != leftButton)
                    return;
                result.consumed = true;
                result.capture = true;
                pressing = true;
                dragMode = DragMode.none;
                pressX = x;
                pressY = y;
                double[2] point = toReference(x, y);
                if (previewStart == MonoTime.init && document !is null && selected < boxes.length &&
                    boxes[selected].shown)
                {
                    auto path = document.motion(selected);
                    if (path.enabled)
                    {
                        auto handle = hitMotionHandle(motionEndpoints(boxes[selected], path, scale()),
                            boxes[selected], point[0], point[1]);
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
                size_t hit = previewHit(boxes, point[0], point[1]);
                if (hit != selected && listener !is null)
                    listener.canvasSelected(hit == size_t.max ? 0 : hit);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED:
                if (!pressing)
                    return;
                result.consumed = true;
                double[2] point = toReference(x, y);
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
                    selected < boxes.length && selected != 0 && previewStart == MonoTime.init)
                {
                    if (document !is null && document.isAbsolute(selected))
                    {
                        dragMode = DragMode.move;
                        double[2] start = toReference(pressX, pressY);
                        dragStartX = start[0];
                        dragStartY = start[1];
                        dragBaseX = boxes[selected].x;
                        dragBaseY = boxes[selected].y;
                        auto placement = document.controlLayout(selected);
                        dragPlacementX = placement.x;
                        dragPlacementY = placement.y;
                    }
                    else
                    {
                        dragMode = DragMode.reparent;
                    }
                }
                if (dragMode == DragMode.move)
                {
                    double dx = round(point[0] - dragStartX);
                    double dy = round(point[1] - dragStartY);
                    boxes[selected].x = dragBaseX + dx;
                    boxes[selected].y = dragBaseY + dy;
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
                    return;
                result.consumed = true;
                pressing = false;
                auto mode = dragMode;
                dragMode = DragMode.none;
                if (mode == DragMode.motionStart || mode == DragMode.motionEnd)
                {
                    auto updated = dragMotion;
                    redraw();
                    if (listener !is null)
                        listener.canvasMotionChanged(selected, updated);
                }
                else if (mode == DragMode.move)
                {
                    double[2] point = toReference(x, y);
                    double newX = dragPlacementX + round(point[0] - dragStartX);
                    double newY = dragPlacementY + round(point[1] - dragStartY);
                    redraw();
                    if (listener !is null)
                        listener.canvasMove(selected, newX, newY);
                }
                else if (mode == DragMode.reparent)
                {
                    size_t target = dropTarget;
                    dropTarget = size_t.max;
                    redraw();
                    if (target != size_t.max && listener !is null)
                        listener.canvasMoveInto(selected, target);
                }
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_KEY_PRESSED:
                handleKey(event, control, alt, result);
                return;
            default:
                return;
        }
    }

    /// The row or column under (`x`, `y`) that the selection can move into, or `size_t.max`.
    private size_t dropContainerAt(double x, double y)
    {
        if (document is null || selected >= document.nodes.length)
            return size_t.max;
        double[2] point = toReference(x, y);
        foreach_reverse (row, box; boxes)
        {
            if (!box.shown || !document.nodes[row].container || row == selected ||
                document.isInside(row, selected))
                continue;
            if (point[0] >= box.x && point[1] >= box.y && point[0] < box.x + box.width &&
                point[1] < box.y + box.height)
                return row == document.nodes[selected].parent ? size_t.max : row;
        }
        return size_t.max;
    }

    private void handleKey(const sulfur_input_event event, bool control, bool alt,
        ref sulfur_pane_input_result result)
    {
        if (nativeInput is null || listener is null)
            return;
        sulfur_input_control key;
        if (sulfur_input_control_get(nativeInput, event.device_id, event.control_index, &key) != SULFUR_STATUS_SUCCESS)
            return;
        uint code = key.meaning != 0 ? key.meaning : key.native_code;
        switch (code)
        {
            case keyDelete:
                result.consumed = true;
                listener.canvasCommand(CanvasCommand.deleteSelection);
                return;
            case keyD:
                if (!control)
                    return;
                result.consumed = true;
                listener.canvasCommand(CanvasCommand.duplicateSelection);
                return;
            case keyUp:
            case keyDown:
                if (!alt)
                    return;
                result.consumed = true;
                listener.canvasCommand(code == keyUp ? CanvasCommand.moveUp : CanvasCommand.moveDown);
                return;
            default:
                return;
        }
    }
}

private sulfur_graphics_color rgba(float r, float g, float b, float a)
{
    return sulfur_graphics_color(r, g, b, a);
}

private sulfur_graphics_color rgba(const float[4] color)
{
    return sulfur_graphics_color(color[0], color[1], color[2], color[3]);
}

/// The project artwork the canvas draws with: SVG documents and their rasterized elements,
/// images, and fonts, each read once from the project's source folder.
private struct SkinArtwork
{
    string sourceRoot;
    /// Framebuffer pixels per logical unit of the canvas image; set before each frame is drawn.
    double density = 1;
    private sulfur_graphics_context* graphics;
    private sulfur_svg*[string] documents;
    private sulfur_graphics_texture*[string] rasters;
    private sulfur_graphics_texture*[string] images;
    private sulfur_graphics_font*[string] fonts;
    private ubyte[][string] fontData;
    private bool[string] missing;
    private sulfur_graphics_geometry* quad;

    private EngineContext context;

    void reset(EngineContext context, sulfur_graphics_context* graphics, string sourceRoot)
    {
        release();
        this.context = context;
        this.graphics = graphics;
        this.sourceRoot = sourceRoot;
    }

    void release()
    {
        foreach (texture; rasters)
            sulfur_graphics_texture_release(texture);
        foreach (texture; images)
            sulfur_graphics_texture_release(texture);
        foreach (document; documents)
            sulfur_svg_destroy(document);
        foreach (face; fonts)
            cast(void) sulfur_graphics_font_destroy(face);
        if (quad !is null)
            cast(void) sulfur_graphics_geometry_destroy(quad);
        rasters = null;
        images = null;
        documents = null;
        fonts = null;
        fontData = null;
        missing = null;
        quad = null;
    }

    /// The style font `reference` names, or null for the theme font or one that cannot be read.
    sulfur_graphics_font* font(string reference)
    {
        if (reference.length == 0 || graphics is null)
            return null;
        if (auto found = reference in fonts)
            return *found;
        if (reference in missing)
            return null;
        sulfur_graphics_font* face;
        if (reference.startsWith("builtin://"))
        {
            ResourceHandle data;
            if (context.resourceCache().acquireBytes(reference, data) == SULFUR_STATUS_SUCCESS)
            {
                scope (exit) data.release();
                if (sulfur_graphics_font_create(graphics, data.bytes().ptr, data.bytes().length, &face) ==
                    SULFUR_STATUS_SUCCESS)
                {
                    fonts[reference] = face;
                    return face;
                }
            }
            missing[reference] = true;
            return null;
        }
        string path = contentPath(sourceRoot, reference);
        try
        {
            if (path.length != 0 && exists(path) && isFile(path))
            {
                ubyte[] bytes = cast(ubyte[]) read(path);
                if (sulfur_graphics_font_create(graphics, bytes.ptr, bytes.length, &face) == SULFUR_STATUS_SUCCESS)
                {
                    fontData[reference] = bytes;
                    fonts[reference] = face;
                    return face;
                }
            }
        }
        catch (Exception)
        {
        }
        missing[reference] = true;
        return null;
    }

    private sulfur_svg* document(string path)
    {
        if (auto found = path in documents)
            return *found;
        if (path in missing)
            return null;
        sulfur_svg* loaded;
        if (exists(path) && isFile(path) && sulfur_svg_load_file(path.toStringz, &loaded) == SULFUR_STATUS_SUCCESS)
        {
            documents[path] = loaded;
            return loaded;
        }
        missing[path] = true;
        return null;
    }

    /// The SVG `path` rasterized `width` by `height` pixels, showing only `element` in its place
    /// in the document when one is named, as the game's skins rasterize it.
    private sulfur_graphics_texture* raster(string path, string element, uint width, uint height, bool stretch)
    {
        import std.conv : to;
        string key = path ~ "#" ~ element ~ "@" ~ width.to!string ~ "x" ~ height.to!string ~ (stretch ? "s" : "");
        if (auto found = key in rasters)
            return *found;
        if (key in missing)
            return null;
        sulfur_svg* svg = document(path);
        if (svg is null || width == 0 || height == 0 || width > 8192 || height > 8192)
            return null;
        sulfur_svg_raster_options options;
        options.width = width;
        options.height = height;
        options.element_id = element.length == 0 ? null : element.toStringz;
        options.element_mode = sulfur_svg_element_mode.SULFUR_SVG_ELEMENT_LAYER;
        options.stretch = stretch;
        sulfur_graphics_texture* texture;
        if (sulfur_graphics_texture_create_from_svg_options(graphics, svg, &options, &texture) != SULFUR_STATUS_SUCCESS)
        {
            missing[key] = true;
            return null;
        }
        rasters[key] = texture;
        return texture;
    }

    /// Draws one skin over the rectangle, scaled by `s` from reference units. False when its
    /// artwork cannot be read.
    bool drawSkin(sulfur_graphics_target* target, const PreviewSkin skin, float x, float y, float w, float h,
        double s, float opacity = 1)
    {
        import std.math : ceil;
        import std.path : extension;
        import std.uni : toLower;

        string path = contentPath(sourceRoot, skin.resource);
        if (path.length == 0 || graphics is null || w < 1 || h < 1)
            return false;
        if (extension(path).toLower != ".svg")
            return drawImage(target, skin.resource, x, y, w, h, skin.sizing == "cover");
        double pixels = s * density;
        if (skin.sizing != "nineSlice")
        {
            sulfur_graphics_texture* texture = raster(path, skin.elementId, cast(uint) ceil(w * density),
                cast(uint) ceil(h * density), skin.sizing == "stretch");
            return texture !is null && drawTexture(target, texture, null, x, y, w, h, opacity);
        }
        // A nine-slice skin is rasterized at the document's own size, then its corners keep their
        // size while the edges and middle stretch, as Sulfur's interface draws it.
        sulfur_svg* svg = document(path);
        sulfur_svg_info info;
        if (svg is null || sulfur_svg_get_info(svg, &info) != SULFUR_STATUS_SUCCESS || !info.has_intrinsic_pixels)
            return false;
        uint rasterWidth = cast(uint) ceil(info.intrinsic_pixel_width * pixels);
        uint rasterHeight = cast(uint) ceil(info.intrinsic_pixel_height * pixels);
        sulfur_graphics_texture* texture = raster(path, skin.elementId, rasterWidth, rasterHeight, false);
        if (texture is null)
            return false;
        double[4] inset = skin.nineSlice;
        float left = cast(float) (inset[0] * s), top = cast(float) (inset[1] * s);
        float right = cast(float) (inset[2] * s), bottom = cast(float) (inset[3] * s);
        left = left < w / 2 ? left : w / 2;
        right = right < w - left ? right : w - left;
        top = top < h / 2 ? top : h / 2;
        bottom = bottom < h - top ? bottom : h - top;
        float[4] xs = [x, x + left, x + w - right, x + w];
        float[4] ys = [y, y + top, y + h - bottom, y + h];
        uint sl = cast(uint) (inset[0] * pixels + 0.5), sr = cast(uint) (inset[2] * pixels + 0.5);
        uint st = cast(uint) (inset[1] * pixels + 0.5), sb = cast(uint) (inset[3] * pixels + 0.5);
        if (sl + sr > rasterWidth || st + sb > rasterHeight)
            return drawTexture(target, texture, null, x, y, w, h, opacity);
        uint[4] sx = [0, sl, rasterWidth - sr, rasterWidth];
        uint[4] sy = [0, st, rasterHeight - sb, rasterHeight];
        foreach (row; 0 .. 3)
        {
            foreach (column; 0 .. 3)
            {
                sulfur_graphics_image_region region = {
                    x: sx[column], y: sy[row], width: sx[column + 1] - sx[column], height: sy[row + 1] - sy[row],
                };
                if (region.width == 0 || region.height == 0)
                    continue;
                if (!drawTexture(target, texture, &region, xs[column], ys[row], xs[column + 1] - xs[column],
                    ys[row + 1] - ys[row], opacity))
                    return false;
            }
        }
        return true;
    }

    /// Draws the image (PNG, JPEG or SVG) `reference` names over the rectangle. False when it
    /// cannot be read.
    bool drawImage(sulfur_graphics_target* target, string reference, float x, float y, float w, float h,
        bool cover = false)
    {
        import std.algorithm.comparison : max, min;
        import std.math : ceil, round;
        import std.path : extension;
        import std.uni : toLower;

        string path = contentPath(sourceRoot, reference);
        if (path.length == 0 || graphics is null || w < 1 || h < 1)
            return false;
        if (extension(path).toLower == ".svg")
        {
            sulfur_graphics_texture* texture = raster(path, null, cast(uint) ceil(w * density),
                cast(uint) ceil(h * density), false);
            return texture !is null && drawTexture(target, texture, null, x, y, w, h);
        }
        sulfur_graphics_texture* texture;
        if (auto found = path in images)
            texture = *found;
        else if ((path in missing) is null)
        {
            sulfur_image* loaded;
            if (exists(path) && isFile(path) &&
                sulfur_image_load_file(path.toStringz, null, &loaded) == SULFUR_STATUS_SUCCESS)
            {
                if (sulfur_graphics_texture_create_from_image(graphics, loaded, &texture) == SULFUR_STATUS_SUCCESS)
                    images[path] = texture;
                sulfur_image_destroy(loaded);
            }
            if (texture is null)
                missing[path] = true;
        }
        if (texture is null)
        {
            return false;
        }
        if (cover)
        {
            sulfur_graphics_texture_info info;
            if (sulfur_graphics_texture_get_info(texture, &info) != SULFUR_STATUS_SUCCESS)
            {
                return false;
            }
            // Crop at the source, keeping the image inside the root even when the root is inset.
            double scale = min(info.width / cast(double) w, info.height / cast(double) h);
            sulfur_graphics_image_region region;
            region.width = max(1U, cast(uint) round(w * scale));
            region.height = max(1U, cast(uint) round(h * scale));
            region.x = (info.width - region.width) / 2;
            region.y = (info.height - region.height) / 2;
            return drawTexture(target, texture, &region, x, y, w, h);
        }
        return drawTexture(target, texture, null, x, y, w, h);
    }

    /// Draws `region` of `texture` (all of it for null) stretched over the rectangle.
    private bool drawTexture(sulfur_graphics_target* target, sulfur_graphics_texture* texture,
        const(sulfur_graphics_image_region)* region, float x, float y, float w, float h, float opacity = 1)
    {
        if (w <= 0 || h <= 0)
            return true;
        if (quad is null)
        {
            static immutable float[8] positions = [0, 0, 1, 0, 1, 1, 0, 1];
            static immutable uint[6] indices = [0, 1, 2, 0, 2, 3];
            sulfur_graphics_geometry_desc description;
            description.positions = positions.ptr;
            description.position_components = 2;
            description.vertex_count = 4;
            description.texcoords = positions.ptr;
            description.indices = indices.ptr;
            description.index_count = 6;
            description.topology = sulfur_graphics_topology.SULFUR_GRAPHICS_TRIANGLES;
            if (sulfur_graphics_geometry_create(graphics, &description, &quad) != SULFUR_STATUS_SUCCESS)
            {
                quad = null;
                return false;
            }
        }
        sulfur_mat4f previous;
        if (sulfur_graphics_get_mapping(target, &previous) != SULFUR_STATUS_SUCCESS)
            return false;
        sulfur_mat4f mapping = sulfur_transform_compose_f32(previous, sulfur_transform_compose_f32(
            sulfur_transform_translation_f32(sulfur_vec3f(x, y, 0)), sulfur_transform_scale_f32(sulfur_vec3f(w, h, 1))));
        bool drawn = sulfur_graphics_set_mapping(target, mapping) == SULFUR_STATUS_SUCCESS &&
            sulfur_graphics_draw_textured(target, quad, texture, cast(sulfur_graphics_image_region*) region,
                sulfur_graphics_filter.SULFUR_GRAPHICS_FILTER_LINEAR, sulfur_graphics_color(1, 1, 1, opacity)) ==
            SULFUR_STATUS_SUCCESS;
        cast(void) sulfur_graphics_set_mapping(target, previous);
        return drawn;
    }
}
