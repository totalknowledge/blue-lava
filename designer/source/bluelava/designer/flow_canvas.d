// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Flow Editor's canvas. It draws the graph into an offscreen Sulfur target that a label in the page
/// shows, and a transparent pane above the label takes the pointer: dragging moves the view or a step, the
/// wheel scales it, a click chooses a step or a line, and dragging from the dot below a step or at the end of
/// the chosen line connects steps.
module bluelava.designer.flow_canvas;

import bluelava.core.context : EngineContext;
import bluelava.designer.flow;
import bluelava.designer.flow_panel : FlowCanvas, FlowCanvasListener;
import bluelava.designer.pages : flowImageIdentifier, flowSurfaceIdentifier;
import bluelava.modules.graphics.api;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsAccess, SulfurGraphicsFrame,
    sulfurGraphicsModuleIdentifier;
import bluelava.modules.ui.api;
import bluelava.sulfur.native;
import core.time : MonoTime, msecs;
import std.string : toStringz;

/// Above the Designer's interface, but without drawing anything, like the input pane of the UI Designer.
private enum int inputStackingOrder = 40;
private enum size_t leftButton = 2;
private enum double leastScale = 0.08;
private enum double mostScale = 2.5;
/// Below this, names would be too small to read.
private enum double readableScale = 0.72;
private enum double margin = 32;
/// How close to a dot the pointer has to be, and how large dots are, in units of the graph.
private enum double dotReach = 12;
private enum double dotRadius = 6;

private enum Drag
{
    none,
    view,
    node,
    connection,
    edge,
}

final class SulfurFlowCanvas : FlowCanvas
{
    private EngineContext context;
    private UiCapability ui;
    private UiControlGeometry geometry;
    private GraphicsCapability graphics;
    private SulfurGraphicsAccess graphicsAccess;
    private SulfurUiTextureAccess uiTextures;
    private FlowCanvasListener listener;
    private sulfur_runtime_hook frameHook;
    private bool hooked;

    private GraphicsHandle pane;
    private GraphicsHandle image;
    private GraphicsExtent imageExtent;
    private sulfur_graphics_texture* shownTexture;
    private bool imageStale;
    private PaneBounds bounds;
    private bool wantVisible;
    private bool paneVisible;

    private FlowGraph graph;
    private FlowEdge[] edges;
    private size_t node = size_t.max;
    private size_t edge = size_t.max;
    private const(bool)[] found;
    private FlowView view;
    private bool wantStart;

    private Drag drag;
    private bool dragging;
    /// The node or line being dragged, and where the pointer is in the graph.
    private size_t dragged = size_t.max;
    private string draggedId;
    private double pointerX = 0;
    private double pointerY = 0;
    private double pressX = 0;
    private double pressY = 0;
    private double pressLeft = 0;
    private double pressTop = 0;
    private size_t clicked = size_t.max;
    private MonoTime clickedAt;

    this(EngineContext context, UiCapability ui)
    {
        this.context = context;
        this.ui = ui;
        geometry = cast(UiControlGeometry) ui;
        uiTextures = cast(SulfurUiTextureAccess) ui;
        graphics = cast(GraphicsCapability) context.modules().capabilityProvider(graphicsCapability);
        graphicsAccess = cast(SulfurGraphicsAccess) context.modules().activeModule(sulfurGraphicsModuleIdentifier);
        hooked = available() && context.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, 0, &onFrame, cast(void*) this,
            &frameHook) == SULFUR_STATUS_SUCCESS;
    }

    bool available()
    {
        return geometry !is null && uiTextures !is null && graphics !is null && graphicsAccess !is null &&
            graphics.windowed();
    }

    void close()
    {
        if (image.isValid())
        {
            cast(void) uiTextures.setControlTexture(ui.findControl(flowImageIdentifier).value, null, 0, 0, 0, 0);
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

    void setListener(FlowCanvasListener listener)
    {
        this.listener = listener;
    }

    void show(FlowGraph graph, FlowEdge[] edges, size_t node, size_t edge, const bool[] found)
    {
        // A node that is being moved is drawn in another place than the page knows.
        graph.nodes = graph.nodes.dup;
        if (drag == Drag.node || drag == Drag.connection)
        {
            dragged = graph.find(draggedId);
            drag = dragged == size_t.max ? Drag.none : drag;
        }
        else if (drag == Drag.edge)
        {
            drag = Drag.none;
        }
        if (drag == Drag.node && dragging)
        {
            graph.nodes[dragged].x = pressLeft + pointerX - pressX;
            graph.nodes[dragged].y = pressTop + pointerY - pressY;
        }
        this.graph = graph;
        this.edges = edges;
        this.node = node;
        this.edge = edge;
        this.found = found;
        redraw();
    }

    void setVisible(bool visible)
    {
        wantVisible = visible;
        cast(void) context.requestRender();
    }

    void fit()
    {
        view = fitFlow(graph, bounds.width, bounds.height, margin);
        redraw();
    }

    void restart()
    {
        // The page may not have a size yet when the graph arrives.
        wantStart = true;
        redraw();
    }

    void reveal(size_t node)
    {
        if (node >= graph.nodes.length)
        {
            return;
        }
        const place = graph.nodes[node];
        double x = view.toScreenX(place.x), y = view.toScreenY(place.y);
        double width = flowNodeWidth * view.scale, height = flowNodeHeight * view.scale;
        if (x < 0 || y < 0 || x + width > bounds.width || y + height > bounds.height)
        {
            view.left = place.x + flowNodeWidth / 2 - bounds.width / view.scale / 2;
            view.top = place.y + flowNodeHeight / 2 - bounds.height / view.scale / 2;
        }
        redraw();
    }

    /// Where a node is on the canvas now, from the canvas's corner, for tests that use the pointer.
    bool nodePlace(string id, out FlowBox place) const
    {
        size_t found = graph.find(id);
        if (found == size_t.max)
        {
            return false;
        }
        const shown = graph.nodes[found];
        place = FlowBox(view.toScreenX(shown.x), view.toScreenY(shown.y), flowNodeWidth * view.scale,
            flowNodeHeight * view.scale);
        return true;
    }

    private void redraw()
    {
        if (image.isValid())
        {
            cast(void) graphics.invalidate(image);
            imageStale = true;
        }
        cast(void) context.requestRender();
    }

    private static extern(C) sulfur_status onFrame(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick,
        void* user)
    {
        try
        {
            (cast(SulfurFlowCanvas) user).update();
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    /// Creates the image and the input pane on first use and keeps them the size of the page's middle column.
    private void update()
    {
        if (!available() || (!wantVisible && !pane.isValid()))
        {
            return;
        }
        if (!wantVisible)
        {
            showPane(false);
            return;
        }
        PaneBounds previous = bounds;
        double x, y, width, height;
        UiControlHandle surface = ui.findControl(flowSurfaceIdentifier);
        if (!surface.isValid() || geometry.controlBounds(surface, x, y, width, height) != UiStatus.success ||
            width < 2 || height < 2)
        {
            return;
        }
        bounds = PaneBounds(cast(int) x, cast(int) y, cast(uint) width, cast(uint) height);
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
        showPane(true);
        if (wantStart)
        {
            wantStart = false;
            view = fitFlow(graph, bounds.width, bounds.height, margin);
            if (view.scale < readableScale)
            {
                view = startOfFlow(graph, bounds.width, bounds.height, margin, readableScale);
            }
            redraw();
        }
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
        {
            return;
        }
        sulfur_graphics_texture* texture;
        sulfur_graphics_target* target = graphicsAccess.nativeTarget(image);
        if (target is null || sulfur_graphics_target_get_texture(target, &texture) != SULFUR_STATUS_SUCCESS)
        {
            return;
        }
        // Handing the texture over again marks the label changed, so the interface shows the new drawing.
        if ((texture !is shownTexture || imageStale || bounds != previous) && uiTextures.setControlTexture(
            ui.findControl(flowImageIdentifier).value, texture, imageExtent.width, imageExtent.height, bounds.width,
            bounds.height) == SULFUR_STATUS_SUCCESS)
        {
            shownTexture = texture;
            imageStale = false;
            cast(void) context.requestRender();
        }
    }

    private void showPane(bool visible)
    {
        if (visible != paneVisible)
        {
            paneVisible = visible;
            cast(void) graphics.setPaneVisible(pane, visible);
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

    // --- Drawing ---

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
        cast(void) sulfur_graphics_fill_rect(target, 0, 0, width, height, rgba(0.10f, 0.11f, 0.13f, 1));
        foreach (index, ref line; edges)
        {
            if (index != edge)
            {
                drawEdge(target, index);
            }
        }
        if (edge < edges.length)
        {
            drawEdge(target, edge);
        }
        FlowBox[] taken;
        foreach (ref place; graph.nodes)
        {
            taken ~= FlowBox(place.x, place.y, flowNodeWidth, flowNodeHeight);
        }
        size_t aim = dragging && (drag == Drag.connection || drag == Drag.edge) ?
            flowNodeAt(graph, pointerX, pointerY) : size_t.max;
        foreach (index, ref place; graph.nodes)
        {
            drawNode(target, index, index == aim);
        }
        if (view.scale > 0.45)
        {
            foreach (index, ref line; edges)
            {
                drawLabel(target, index, taken);
            }
        }
        drawDots(target);
        drawLegend(target, height);
    }

    /// The dots to drag from, and the line that is being drawn.
    private void drawDots(sulfur_graphics_target* target)
    {
        auto white = rgba(0.94f, 0.95f, 0.97f, 1);
        if (dragging && (drag == Drag.connection || drag == Drag.edge))
        {
            const double[2] start = drag == Drag.edge ? flowCurve(graph, edges[dragged])[0] : connectionDot(dragged);
            line(target, view.toScreenX(start[0]), view.toScreenY(start[1]), view.toScreenX(pointerX),
                view.toScreenY(pointerY), 2.4f, white);
            drawArrow(target, view.toScreenX(start[0]), view.toScreenY(start[1]), view.toScreenX(pointerX),
                view.toScreenY(pointerY), white);
        }
        if (view.scale < 0.3)
        {
            return;
        }
        foreach (index, ref place; graph.nodes)
        {
            if (flowLeadsOn(place))
            {
                drawDot(target, connectionDot(index), index == node ? white : nodeColor(place.kind));
            }
        }
        if (edge < edges.length && edges[edge].movable)
        {
            drawDot(target, flowCurve(graph, edges[edge])[$ - 1], white);
        }
    }

    private void drawDot(sulfur_graphics_target* target, const double[2] place, sulfur_graphics_color color)
    {
        float radius = cast(float) (dotRadius * view.scale);
        float x = cast(float) view.toScreenX(place[0]), y = cast(float) view.toScreenY(place[1]);
        cast(void) sulfur_graphics_fill_rounded_rect(target, x - radius, y - radius, 2 * radius, 2 * radius, radius, color);
        radius *= 0.55f;
        cast(void) sulfur_graphics_fill_rounded_rect(target, x - radius, y - radius, 2 * radius, 2 * radius, radius,
            rgba(0.10f, 0.11f, 0.13f, 1));
    }

    /// Where a new line from the node starts: the middle of its lower side.
    private double[2] connectionDot(size_t index) const
    {
        return [graph.nodes[index].x + flowNodeWidth / 2, graph.nodes[index].y + flowNodeHeight];
    }

    private bool near(const double[2] dot, double x, double y) const
    {
        double dx = dot[0] - x, dy = dot[1] - y;
        return dx * dx + dy * dy <= dotReach * dotReach;
    }

    private bool isFaded(size_t index) const
    {
        return found.length != 0 && !found[index];
    }

    /// Whether the line belongs to what is chosen, so that it stands out.
    private bool isNear(size_t index) const
    {
        return index == edge || (node != size_t.max && (edges[index].from == node || edges[index].to == node));
    }

    private sulfur_graphics_color edgeColor(size_t index) const
    {
        bool near = isNear(index);
        bool dim = (node != size_t.max || edge != size_t.max) && !near;
        float alpha = dim ? 0.35f : 1;
        final switch (edges[index].source)
        {
            case FlowLinkSource.json: return rgba(0.45f, 0.65f, 0.95f, alpha);
            case FlowLinkSource.script: return rgba(0.45f, 0.80f, 0.60f, alpha);
            case FlowLinkSource.unresolved: return rgba(0.98f, 0.62f, 0.30f, alpha);
        }
    }

    private void drawEdge(sulfur_graphics_target* target, size_t index)
    {
        const points = flowCurve(graph, edges[index]);
        auto color = edgeColor(index);
        float thickness = isNear(index) ? 2.6f : 1.5f;
        // Solid, dashed and dotted, so that the kinds also differ without their colors.
        drawStroke(target, points, edges[index].source, thickness, color);
        const last = points[$ - 1];
        const before = points[$ - 2];
        drawArrow(target, view.toScreenX(before[0]), view.toScreenY(before[1]), view.toScreenX(last[0]),
            view.toScreenY(last[1]), color);
    }

    private void drawStroke(sulfur_graphics_target* target, const double[2][] points, FlowLinkSource source,
        float thickness, sulfur_graphics_color color)
    {
        double on = source == FlowLinkSource.script ? 9 : 2.5;
        double off = source == FlowLinkSource.script ? 4 : 5;
        double walked = 0;
        foreach (place; 1 .. points.length)
        {
            double x = view.toScreenX(points[place - 1][0]), y = view.toScreenY(points[place - 1][1]);
            double dx = view.toScreenX(points[place][0]) - x, dy = view.toScreenY(points[place][1]) - y;
            import std.math : sqrt;
            double length = sqrt(dx * dx + dy * dy);
            if (length < 0.01)
            {
                continue;
            }
            if (source == FlowLinkSource.json)
            {
                line(target, x, y, x + dx, y + dy, thickness, color);
                continue;
            }
            double at = 0;
            while (at < length)
            {
                double phase = walked % (on + off);
                bool drawn = phase < on;
                double step = (drawn ? on : on + off) - phase;
                step = step < 0.01 ? 0.01 : step > length - at ? length - at : step;
                if (drawn)
                {
                    line(target, x + dx * at / length, y + dy * at / length, x + dx * (at + step) / length,
                        y + dy * (at + step) / length, thickness, color);
                }
                at += step;
                walked += step;
            }
        }
    }

    private static void line(sulfur_graphics_target* target, double x1, double y1, double x2, double y2,
        float thickness, sulfur_graphics_color color)
    {
        cast(void) sulfur_graphics_stroke_line(target, cast(float) x1, cast(float) y1, cast(float) x2, cast(float) y2,
            thickness, color);
    }

    private void drawArrow(sulfur_graphics_target* target, double fromX, double fromY, double x, double y,
        sulfur_graphics_color color)
    {
        import std.math : sqrt;
        double dx = x - fromX, dy = y - fromY;
        double length = sqrt(dx * dx + dy * dy);
        if (length < 0.01)
        {
            return;
        }
        double size = 9 * (view.scale < 0.6 ? 0.6 : view.scale > 1.2 ? 1.2 : view.scale);
        dx *= size / length;
        dy *= size / length;
        line(target, x, y, x - dx - dy * 0.55, y - dy + dx * 0.55, 2, color);
        line(target, x, y, x - dx + dy * 0.55, y - dy - dx * 0.55, 2, color);
    }

    private static sulfur_graphics_color nodeColor(FlowNodeKind kind)
    {
        final switch (kind)
        {
            case FlowNodeKind.start: return rgba(0.95f, 0.75f, 0.35f, 1);
            case FlowNodeKind.cutscene: return rgba(0.80f, 0.55f, 0.90f, 1);
            case FlowNodeKind.session: return rgba(0.95f, 0.50f, 0.45f, 1);
            case FlowNodeKind.screen: return rgba(0.40f, 0.65f, 0.95f, 1);
            case FlowNodeKind.page: return rgba(0.45f, 0.78f, 0.95f, 1);
            case FlowNodeKind.dialog: return rgba(0.60f, 0.62f, 0.98f, 1);
            case FlowNodeKind.domain: return rgba(0.70f, 0.78f, 0.45f, 1);
            case FlowNodeKind.script: return rgba(0.45f, 0.80f, 0.60f, 1);
            case FlowNodeKind.group: return rgba(0.60f, 0.63f, 0.70f, 1);
        }
    }

    private void drawNode(sulfur_graphics_target* target, size_t index, bool aimed)
    {
        const place = graph.nodes[index];
        float scale = cast(float) view.scale;
        float x = cast(float) view.toScreenX(place.x), y = cast(float) view.toScreenY(place.y);
        float width = cast(float) flowNodeWidth * scale, height = cast(float) flowNodeHeight * scale;
        if (x > bounds.width || y > bounds.height || x + width < 0 || y + height < 0)
        {
            return;
        }
        float alpha = isFaded(index) ? 0.35f : 1;
        auto color = nodeColor(place.kind);
        color.alpha = alpha;
        bool chosen = index == node || aimed;
        float border = chosen ? 3 : 1.2f;
        auto edgeColor = chosen ? rgba(1, 1, 1, alpha) : color;
        float radius = 7 * scale;
        if (place.kind == FlowNodeKind.group)
        {
            // A second card behind the first shows that there are several.
            cast(void) sulfur_graphics_fill_rounded_rect(target, x + 5 * scale, y + 5 * scale, width, height, radius,
                rgba(0.34f, 0.36f, 0.42f, alpha));
        }
        cast(void) sulfur_graphics_fill_rounded_rect(target, x - border, y - border, width + 2 * border,
            height + 2 * border, radius + border, edgeColor);
        cast(void) sulfur_graphics_fill_rounded_rect(target, x, y, width, height, radius, rgba(0.17f, 0.185f, 0.22f, 1));
        cast(void) sulfur_graphics_fill_rect(target, x + 7 * scale, y + 10 * scale, 4 * scale, height - 20 * scale, color);
        float inside = width - 28 * scale;
        drawText(target, place.title, x + 20 * scale, y + 8 * scale, inside, 22 * scale, 14 * scale,
            rgba(0.94f, 0.95f, 0.97f, alpha));
        drawText(target, place.detail, x + 20 * scale, y + 30 * scale, inside, 18 * scale, 11 * scale,
            rgba(0.66f, 0.69f, 0.75f, alpha));
    }

    private void drawLabel(sulfur_graphics_target* target, size_t index, ref FlowBox[] taken)
    {
        string text = edges[index].label;
        if (text.length == 0)
        {
            return;
        }
        float scale = cast(float) view.scale;
        float size = 11 * scale;
        text = shortened(text, 150 * scale, size);
        double width = (measure(text, size) + 8 * scale) / scale, height = 17;
        const points = flowCurve(graph, edges[index]);
        FlowBox box;
        bool free;
        // Near the end of the line, where the lines from one step are apart, unless something is there already.
        foreach (place; [0.62, 0.7, 0.54, 0.78, 0.46, 0.38, 0.86, 0.3, 0.22])
        {
            const at = points[cast(size_t) (place * (points.length - 1))];
            box = FlowBox(at[0] - width / 2, at[1] - height / 2, width, height);
            free = true;
            foreach (ref other; taken)
            {
                free = free && !box.meets(other);
            }
            if (free)
            {
                break;
            }
        }
        if (!free && index != edge)
        {
            return;
        }
        taken ~= box;
        auto color = edgeColor(index);
        float x = cast(float) view.toScreenX(box.x), y = cast(float) view.toScreenY(box.y);
        cast(void) sulfur_graphics_fill_rounded_rect(target, x, y, cast(float) width * scale, cast(float) height * scale,
            4 * scale, rgba(0.10f, 0.11f, 0.13f, 0.92f));
        color.alpha = color.alpha < 1 ? 0.5f : 1;
        drawText(target, text, x + 4 * scale, y, cast(float) width * scale, cast(float) height * scale, size, color);
    }

    private void drawLegend(sulfur_graphics_target* target, float height)
    {
        if (graph.nodes.length == 0)
        {
            return;
        }
        float x = 12;
        float y = height - 26;
        static immutable names = ["From JSON", "Read from a script", "Not followed"];
        cast(void) sulfur_graphics_fill_rounded_rect(target, x - 6, y - 3, 392, 24, 5, rgba(0.10f, 0.11f, 0.13f, 0.9f));
        auto kept = view;
        view = FlowView(0, 0, 1);
        foreach (index, source; [FlowLinkSource.json, FlowLinkSource.script, FlowLinkSource.unresolved])
        {
            auto color = source == FlowLinkSource.json ? rgba(0.45f, 0.65f, 0.95f, 1) : source ==
                FlowLinkSource.script ? rgba(0.45f, 0.80f, 0.60f, 1) : rgba(0.98f, 0.62f, 0.30f, 1);
            double[2][2] stroke = [[x, y + 9], [x + 30, y + 9]];
            drawStroke(target, stroke[], source, 2, color);
            drawText(target, names[index], x + 36, y, 110, 18, 11, rgba(0.72f, 0.75f, 0.80f, 1));
            x += index == 1 ? 154 : 108;
        }
        view = kept;
    }

    private double measure(string text, double size)
    {
        float width = 0;
        sulfur_graphics_context* native = graphicsAccess.nativeGraphics();
        if (native is null || sulfur_graphics_text_measure(native, text.toStringz, cast(float) size, &width) !=
            SULFUR_STATUS_SUCCESS)
        {
            return text.length * size * 0.55;
        }
        return width;
    }

    private string shortened(string text, double width, double size)
    {
        if (measure(text, size) <= width)
        {
            return text;
        }
        import std.conv : to;
        dstring letters = text.to!dstring;
        size_t least = 0;
        size_t most = letters.length;
        while (least + 1 < most)
        {
            size_t middle = (least + most) / 2;
            if (measure(letters[0 .. middle].to!string ~ "...", size) <= width)
            {
                least = middle;
            }
            else
            {
                most = middle;
            }
        }
        return letters[0 .. least].to!string ~ "...";
    }

    private void drawText(sulfur_graphics_target* target, string text, float x, float top, float width, float height,
        float size, sulfur_graphics_color color)
    {
        if (text.length == 0 || size < 4)
        {
            return;
        }
        float baseline = sulfur_graphics_text_baseline(graphicsAccess.nativeGraphics(), top, height, size);
        cast(void) sulfur_graphics_draw_text(target, shortened(text, width, size).toStringz, x, baseline, size,
            100_000, color);
    }

    // --- Input ---

    private static extern(C) sulfur_status onPaneInput(sulfur_pane* pane, const(sulfur_input_event)* event,
        sulfur_layout_rect area, sulfur_pane_input_result* result, void* user)
    {
        try
        {
            (cast(SulfurFlowCanvas) user).handleInput(*event, event.x - area.x, event.y - area.y, *result);
        }
        catch (Exception)
        {
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void handleInput(const sulfur_input_event event, double x, double y, ref sulfur_pane_input_result result)
    {
        switch (event.kind)
        {
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_PRESSED:
                if (event.control_index != leftButton)
                {
                    return;
                }
                result.consumed = true;
                result.capture = true;
                press(x, y);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_POINTER_MOVED:
                if (drag == Drag.none)
                {
                    return;
                }
                result.consumed = true;
                move(x, y);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_BUTTON_RELEASED:
                if (event.control_index != leftButton || drag == Drag.none)
                {
                    return;
                }
                result.consumed = true;
                release(x, y);
                return;
            case sulfur_input_event_kind.SULFUR_INPUT_SCROLLED:
            {
                result.consumed = true;
                import std.math : pow;
                double scale = view.scale * pow(1.15, event.value);
                scale = scale < leastScale ? leastScale : scale > mostScale ? mostScale : scale;
                // The point under the pointer stays where it is.
                double graphX = view.left + x / view.scale, graphY = view.top + y / view.scale;
                view = FlowView(graphX - x / scale, graphY - y / scale, scale);
                redraw();
                return;
            }
            default:
                return;
        }
    }

    private void press(double x, double y)
    {
        pointerX = view.left + x / view.scale;
        pointerY = view.top + y / view.scale;
        dragging = false;
        drag = Drag.view;
        pressX = x;
        pressY = y;
        pressLeft = view.left;
        pressTop = view.top;
        if (edge < edges.length && edges[edge].movable && near(flowCurve(graph, edges[edge])[$ - 1], pointerX, pointerY))
        {
            drag = Drag.edge;
            dragged = edge;
            return;
        }
        foreach (index, ref place; graph.nodes)
        {
            if (view.scale >= 0.3 && flowLeadsOn(place) && near(connectionDot(index), pointerX, pointerY))
            {
                drag = Drag.connection;
                dragged = index;
                draggedId = place.id;
                return;
            }
        }
        size_t hit = flowNodeAt(graph, pointerX, pointerY);
        if (hit != size_t.max)
        {
            drag = Drag.node;
            dragged = hit;
            draggedId = graph.nodes[hit].id;
            pressX = pointerX;
            pressY = pointerY;
            pressLeft = graph.nodes[hit].x;
            pressTop = graph.nodes[hit].y;
        }
    }

    private void move(double x, double y)
    {
        double graphX = view.left + x / view.scale, graphY = view.top + y / view.scale;
        double dx = drag == Drag.view ? x - pressX : (graphX - pointerX) * view.scale;
        double dy = drag == Drag.view ? y - pressY : (graphY - pointerY) * view.scale;
        if (!dragging && dx * dx + dy * dy <= 16)
        {
            return;
        }
        dragging = true;
        if (drag == Drag.view)
        {
            view.left = pressLeft - dx / view.scale;
            view.top = pressTop - dy / view.scale;
        }
        else
        {
            pointerX = graphX;
            pointerY = graphY;
        }
        if (drag == Drag.node)
        {
            graph.nodes[dragged].x = pressLeft + pointerX - pressX;
            graph.nodes[dragged].y = pressTop + pointerY - pressY;
        }
        redraw();
    }

    private void release(double x, double y)
    {
        Drag done = drag;
        drag = Drag.none;
        if (!dragging)
        {
            click(x, y);
            return;
        }
        dragging = false;
        redraw();
        if (listener is null || done == Drag.view)
        {
            return;
        }
        if (done == Drag.node)
        {
            listener.flowNodeMoved(dragged, graph.nodes[dragged].x, graph.nodes[dragged].y);
            return;
        }
        size_t aim = flowNodeAt(graph, view.left + x / view.scale, view.top + y / view.scale);
        if (aim == size_t.max)
        {
            return;
        }
        if (done == Drag.connection)
        {
            listener.flowConnected(dragged, aim);
        }
        else
        {
            listener.flowEdgeMoved(dragged, aim);
        }
    }

    private void click(double x, double y)
    {
        if (listener is null)
        {
            return;
        }
        double graphX = view.left + x / view.scale, graphY = view.top + y / view.scale;
        size_t hit = flowNodeAt(graph, graphX, graphY);
        bool again = hit != size_t.max && hit == clicked && MonoTime.currTime - clickedAt < 400.msecs;
        clicked = hit;
        clickedAt = MonoTime.currTime;
        if (again)
        {
            listener.flowNodeOpened(hit);
            return;
        }
        if (hit == size_t.max)
        {
            size_t line = flowEdgeAt(graph, edges, graphX, graphY, 7 / view.scale);
            if (line != size_t.max)
            {
                listener.flowEdgeChosen(line);
                return;
            }
        }
        listener.flowNodeChosen(hit);
    }
}

private sulfur_graphics_color rgba(float r, float g, float b, float a)
{
    return sulfur_graphics_color(r, g, b, a);
}
