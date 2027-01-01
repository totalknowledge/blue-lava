// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.graphics.api;

enum graphicsCapability = "bluelava.graphics";

/// Runtime hook priority at which offscreen targets render by default. The Sulfur Runtime runs
/// higher priorities first within a phase, and the window provider presents at priority 0, so
/// offscreen targets finish before the window frame that samples them. A target that another
/// target samples is given a higher priority than its consumer.
enum int defaultOffscreenRenderPriority = 100;

/// Size in logical units.
struct GraphicsExtent
{
    uint width;
    uint height;
}

/// Rectangle of a window in logical units, origin at the window's top-left corner.
struct PaneBounds
{
    int x;
    int y;
    uint width;
    uint height;
}

/// A pane of the window. Panes render in their own coordinate space and the provider composites
/// them by stacking order, lowest first. The window's default pane has stacking order 0.
struct PaneDescription
{
    PaneBounds bounds;
    int stackingOrder;
    bool visible = true;
    /// Keep the pane's rendering in its own GPU image so an unchanged pane is composited without redrawing.
    bool buffered;
    /// Draw every frame. When false the pane is drawn again only after `invalidate`, a resize or a change
    /// to a texture it shows, and its previous frame is reused in between.
    bool redrawEveryFrame;
}

/// An offscreen render target, rendered before presentation so its result can be sampled by
/// panes, scenes or other targets. It renders on demand: once after creation, then in the next
/// frame after each `invalidate` or resize, unless `redrawEveryFrame` is set.
struct OffscreenTargetDescription
{
    GraphicsExtent extent;
    /// Runtime render hook priority. Higher priorities render first.
    int renderPriority = defaultOffscreenRenderPriority;
    /// Draw every frame instead of on demand.
    bool redrawEveryFrame;
}

/// Identifies a pane or offscreen target of one graphics provider. Zero is never valid.
struct GraphicsHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

struct GraphicsBufferHandle
{
    ulong value;
}

struct GraphicsTextureHandle
{
    ulong value;
}

struct GraphicsGeometryHandle
{
    ulong value;
}

enum GraphicsTopology { triangles, triangleStrip, lines, lineStrip, points }

struct GraphicsGeometryBuffers
{
    GraphicsBufferHandle vertices, indices, indirect;
    ulong vertexOffset, indexOffset, indirectOffset;
    uint vertexCount, indexCount;
    GraphicsTopology topology;
    float[3] boundsMinimum = [0, 0, 0];
    float[3] boundsMaximum = [0, 0, 0];
    bool hasTextureCoordinates, hasNormals;
}

enum GraphicsTextureFormat { rgba8, rgba32Float }

enum GraphicsPresentationPreference : uint
{
    vsync = 0,
    lowLatency = 1,
    allowTearing = 2,
}

enum GraphicsPresentationMode : uint
{
    unconfigured = 0,
    queued = 1,
    latest = 2,
    immediate = 3,
}

struct GraphicsPresentationInfo
{
    GraphicsPresentationPreference requested = GraphicsPresentationPreference.vsync;
    GraphicsPresentationMode effective = GraphicsPresentationMode.unconfigured;
    bool changePending;
}

enum GraphicsBufferUsage : uint
{
    storage = 1 << 0,
    uniform = 1 << 1,
    vertex = 1 << 2,
    index = 1 << 3,
    indirect = 1 << 4,
}

struct GraphicsDrawBufferBinding
{
    uint binding;
    GraphicsBufferHandle buffer;
    ulong offset, size;
    GraphicsBufferUsage usage = GraphicsBufferUsage.storage;
}

/// The frame of one pane or offscreen target, valid only while its renderer runs. Coordinates
/// are local to the pane or target.
interface GraphicsFrame
{
    GraphicsHandle handle();
    GraphicsExtent extent();
    /// Ratio of framebuffer pixels to logical units.
    double scale();
    bool drawGeometry(GraphicsGeometryHandle geometry, float[4] color);
}

alias GraphicsRenderer = void delegate(GraphicsFrame frame);

interface GraphicsWindowExtent
{
    bool windowExtent(out GraphicsExtent extent);
}

/// Optional offscreen composition of game panes. The UI callback draws at stacking order zero.
interface GameFrameCapture
{
    bool drawGameFrame(GraphicsHandle output, bool delegate(GraphicsFrame) drawUi);
}

/// Library-neutral graphics capability. A provider renders panes inside the window's frames and
/// offscreen targets in the runtime's render phase; it runs no loop of its own.
interface GraphicsCapability
{
    /// True when the provider presents into a window, so panes can be created.
    bool windowed();

    /// Creates a pane of the window. Returns an invalid handle without a window.
    GraphicsHandle createPane(PaneDescription description, GraphicsRenderer renderer);
    bool setPaneBounds(GraphicsHandle pane, PaneBounds bounds);
    bool setPaneStackingOrder(GraphicsHandle pane, int stackingOrder);
    bool setPaneVisible(GraphicsHandle pane, bool visible);

    GraphicsHandle createOffscreenTarget(OffscreenTargetDescription description,
        GraphicsRenderer renderer);
    bool resizeOffscreenTarget(GraphicsHandle target, GraphicsExtent extent);

    /// Asks for a pane or target that does not redraw every frame to be drawn in the next frame.
    bool invalidate(GraphicsHandle handle);

    /// Destroys a pane or target. Refused from the renderer of the same pane or target.
    bool destroy(GraphicsHandle handle);

    GraphicsBufferHandle createBuffer(ulong size, uint usage);
    bool writeBuffer(GraphicsBufferHandle buffer, ulong offset, const(ubyte)[] bytes);
    bool readBuffer(GraphicsBufferHandle buffer, ulong offset, ubyte[] bytes);
    bool destroyBuffer(GraphicsBufferHandle buffer);
    GraphicsTextureHandle createWritableTexture(GraphicsExtent extent, GraphicsTextureFormat format);
    bool destroyTexture(GraphicsTextureHandle texture);
    GraphicsGeometryHandle createGeometry(GraphicsGeometryBuffers buffers);
    bool destroyGeometry(GraphicsGeometryHandle geometry);

    bool setTargetPresentationPreference(GraphicsHandle target,
        GraphicsPresentationPreference preference);
    bool targetPresentationInfo(GraphicsHandle target, out GraphicsPresentationInfo info);
}
