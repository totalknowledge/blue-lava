// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.tiles;

import std.algorithm.comparison : min, max;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.exception : enforce;
import std.json : JSONType, JSONValue, parseJSON;
import std.format : format;

enum TileTool { paint, fill, select, erase }

/// Tile IDs are one-based, row-major from the top left of the image. Zero is air.
struct TileSet
{
    string image;
    int width, height, cell, margin, spacing;
    int columns() const { return (width - 2 * margin + spacing) / (cell + spacing); }
    int rows() const { return (height - 2 * margin + spacing) / (cell + spacing); }
    int count() const { return columns * rows; }
    int left(int id) const { return margin + (id - 1) % columns * (cell + spacing); }
    int top(int id) const { return margin + (id - 1) / columns * (cell + spacing); }

    void validate() const
    {
        import std.path : isAbsolute;
        enforce(image.length && !isAbsolute(image) && !image.canFind("..") &&
            !image.canFind(":") && !image.canFind("\\"), "Invalid atlas path.");
        enforce(width > 0 && height > 0 && width <= 32768 && height <= 32768 &&
            cell > 0 && cell <= 32768 && margin >= 0 && margin <= 32768 &&
            spacing >= 0 && spacing <= 32768 && columns > 0 && rows > 0 && count <= 65536,
            "Choose a positive cell size, nonnegative margin and spacing, and 1–65536 complete tiles.");
    }
}

/// What a new map starts with, and what a map saved by version 1 of the format has.
enum defaultMapWidth = 32;
enum defaultMapHeight = 18;
immutable defaultLayerNames = ["Floor", "Walls", "Decor"];

enum maxMapSide = 4096;
enum maxMapLayers = 32;
/// Cells of all layers together. Bounds what one map allocates, keeps for undo and writes to its scene.
enum maxMapCells = 262_144;
/// A game package holds no larger file, so the Player could not open a level with one. Counts a little overhead.
enum maxLevelFile = 16_000_000;
private enum maxOrigin = 1_000_000;
private enum maxLayerName = 64;

/// Checks a map's size before anything is allocated for it.
void validateMapSize(long width, long height, size_t layers)
{
    enforce(width >= 1 && width <= maxMapSide && height >= 1 && height <= maxMapSide,
        format("Map width and height must be whole numbers from 1 to %s cells, not %s × %s.",
            maxMapSide, width, height));
    enforce(layers >= 1, "A map needs at least one layer.");
    enforce(layers <= maxMapLayers, format("A map can have at most %s layers.", maxMapLayers));
    enforce(width * height * layers <= maxMapCells,
        format("%s × %s cells in %s layers is %s cells. A map can have at most %s. Use a smaller size or fewer layers.",
            width, height, layers, width * height * layers, maxMapCells));
}

/// The part of a map that stays where it is when the map is resized. Cells are added or cut on the other sides.
enum TileAnchor
{
    topLeft, top, topRight,
    left, center, right,
    bottomLeft, bottom, bottomRight,
}

struct TileLayer
{
    string name;
    /// Tile IDs, row-major from the top left of the map.
    int[] cells;

    size_t painted() const
    {
        import std.algorithm.searching : count;
        return cells.count!(id => id != 0);
    }
}

/// Everything about a map that undo brings back. Layers are ordered back to front.
struct TileState
{
    int width, height;
    /// World X of the map's left edge and world Y of its top edge. A cell is one world unit. A resize moves these
    /// with the edges, so the cells it keeps, and everything placed around them, stay where they are in the level.
    int left, top;
    TileLayer[] layers;
    bool[] solid;

    static TileState create(int width, int height, const(string)[] names = defaultLayerNames)
    {
        validateMapSize(width, height, names.length);
        TileState state;
        state.width = width;
        state.height = height;
        state.left = -(width / 2);
        state.top = height / 2;
        foreach (name; names)
            state.addLayer(name);
        return state;
    }

    int cellCount() const { return width * height; }

    /// A copy that shares no cells, so changing one never changes the other.
    TileState dup() const
    {
        TileState copy;
        copy.width = width;
        copy.height = height;
        copy.left = left;
        copy.top = top;
        foreach (ref layer; layers)
            copy.layers ~= TileLayer(layer.name, layer.cells.dup);
        copy.solid = solid.dup;
        return copy;
    }

    /// The same map at another size. Cells outside it are gone and new cells are empty.
    TileState resized(int newWidth, int newHeight, TileAnchor anchor) const
    {
        validateMapSize(newWidth, newHeight, layers.length);
        // Where the old top left cell lands in the new map.
        int x = (newWidth - width) * (anchor % 3) / 2;
        int y = (newHeight - height) * (anchor / 3) / 2;
        TileState next;
        next.width = newWidth;
        next.height = newHeight;
        next.left = left - x;
        next.top = top + y;
        next.solid = solid.dup;
        enforce(next.left >= -maxOrigin && next.left <= maxOrigin && next.top >= -maxOrigin && next.top <= maxOrigin,
            "The map would be too far from the center of the world. Choose another anchor.");
        int first = max(0, x), end = min(newWidth, x + width);
        foreach (ref layer; layers)
        {
            auto cells = new int[next.cellCount];
            foreach (row; max(0, y) .. min(newHeight, y + height))
            {
                int from = (row - y) * width - x;
                cells[row * newWidth + first .. row * newWidth + end] = layer.cells[from + first .. from + end];
            }
            next.layers ~= TileLayer(layer.name, cells);
        }
        return next;
    }

    /// Adds an empty layer in front of the others and returns its index.
    int addLayer(string name)
    {
        validateMapSize(width, height, layers.length + 1);
        name = checkName(name, size_t.max);
        layers ~= TileLayer(name, new int[cellCount]);
        return cast(int) layers.length - 1;
    }

    void renameLayer(int index, string name)
    {
        layers[index].name = checkName(name, index);
    }

    /// Moves a layer by `steps` toward the front, or toward the back when negative, and returns its new index.
    int moveLayer(int index, int steps)
    {
        int to = max(0, min(cast(int) layers.length - 1, index + steps));
        auto moved = layers[index];
        layers = layers[0 .. index] ~ layers[index + 1 .. $];
        layers = layers[0 .. to] ~ moved ~ layers[to .. $];
        return to;
    }

    void removeLayer(int index)
    {
        enforce(layers.length > 1, "A map needs at least one layer.");
        layers = layers[0 .. index] ~ layers[index + 1 .. $];
    }

    private string checkName(string name, size_t self) const
    {
        import std.algorithm.searching : any;
        import std.string : strip;
        import std.uni : isControl;
        import std.utf : count;
        name = name.strip;
        enforce(name.length, "Give the layer a name.");
        enforce(name.count <= maxLayerName && !name.any!isControl,
            format("Layer names must fit on one line of at most %s characters.", maxLayerName));
        foreach (i, ref layer; layers)
            enforce(i == self || layer.name != name, format(`Another layer is already named "%s".`, name));
        return name;
    }
}

struct SolidRun { int x, y, length; }

final class TileMap
{
    TileSet atlas;
    TileState state;
    TileTool tool;
    int layer, brush = 1;
    int first = -1, last = -1;
    private struct Snapshot { TileState state; int layer; }
    private enum historyLimit = 64;
    private Snapshot[] undone, redone;
    private int[] stamp;
    private int stampWidth;

    this(TileSet atlas, int width = defaultMapWidth, int height = defaultMapHeight)
    {
        atlas.validate();
        this.atlas = atlas;
        state = TileState.create(width, height);
        state.solid.length = atlas.count + 1;
    }

    /// Keeps the map as it is for undo, before a change.
    void checkpoint()
    {
        remember(undone);
        redone = null;
    }

    bool undo() { return restore(undone, redone); }
    bool redo() { return restore(redone, undone); }

    private void remember(ref Snapshot[] stack)
    {
        if (stack.length >= historyLimit)
            stack = stack[1 .. $].dup;
        stack ~= Snapshot(state.dup, layer);
    }

    private bool restore(ref Snapshot[] from, ref Snapshot[] to)
    {
        import std.algorithm.comparison : equal;
        import std.algorithm.iteration : map;
        if (!from.length)
            return false;
        remember(to);
        auto next = from[$-1];
        from = from[0 .. $-1].dup;
        // A painted stroke leaves the chosen layer alone. Undoing a change to the layers brings back the choice too.
        if (!equal(state.layers.map!(l => l.name), next.state.layers.map!(l => l.name)))
            layer = next.layer;
        state = next.state;
        choose(brush);
        return true;
    }

    /// Takes over an edited copy of `state`, such as a resized one, as one change that undo reverses.
    void apply(TileState next, int activeLayer)
    {
        validateMapSize(next.width, next.height, next.layers.length);
        checkpoint();
        state = next;
        layer = max(0, min(activeLayer, cast(int) next.layers.length - 1));
        choose(brush);
    }

    void choose(int id)
    {
        brush = id;
        tool = TileTool.paint;
        stamp = null;
        first = last = -1;
    }

    void toggleSolid()
    {
        checkpoint();
        state.solid[brush] = !state.solid[brush];
    }

    void begin(int at)
    {
        if (tool == TileTool.select)
        {
            first = last = at;
            return;
        }
        checkpoint();
        if (tool != TileTool.fill)
        {
            paint(at);
            return;
        }
        flood(at);
    }

    private void flood(int at)
    {
        auto cells = state.layers[layer].cells;
        int old = cells[at];
        int mapWidth = state.width;
        if (old == brush)
            return;
        int[] queue = [at];
        cells[at] = brush;
        for (size_t i; i < queue.length; ++i)
        {
            int p = queue[i];
            foreach (q; [p - 1, p + 1, p - mapWidth, p + mapWidth])
            {
                if (q < 0 || q >= state.cellCount || cells[q] != old ||
                    (p / mapWidth != q / mapWidth && p % mapWidth != q % mapWidth))
                    continue;
                cells[q] = brush;
                queue ~= q;
            }
        }
    }

    void paint(int at)
    {
        if (tool == TileTool.select)
            last = at;
        else if (tool == TileTool.erase)
            state.layers[layer].cells[at] = 0;
        else if (tool == TileTool.paint)
        {
            if (!stamp.length)
                state.layers[layer].cells[at] = brush;
            else foreach (i, id; stamp)
            {
                int mapWidth = state.width;
                int x = at % mapWidth + cast(int)i % stampWidth;
                int y = at / mapWidth + cast(int)i / stampWidth;
                if (x < mapWidth && y < state.height)
                    state.layers[layer].cells[y * mapWidth + x] = id;
            }
        }
    }

    void finish()
    {
        if (tool != TileTool.select || first < 0)
            return;
        int mapWidth = state.width;
        int x = min(first % mapWidth, last % mapWidth);
        int right = max(first % mapWidth, last % mapWidth);
        stampWidth = right - x + 1;
        stamp = null;
        foreach (y; min(first, last) / mapWidth .. max(first, last) / mapWidth + 1)
            stamp ~= state.layers[layer].cells[y * mapWidth + x .. y * mapWidth + right + 1];
        tool = TileTool.paint;
    }

    bool blocked(int index) const
    {
        foreach (ref layer; state.layers)
            if (state.solid[layer.cells[index]])
                return true;
        return false;
    }

    SolidRun[] runs() const
    {
        SolidRun[] result;
        int mapWidth = state.width;
        foreach (row; 0 .. state.height)
            for (int x; x < mapWidth;)
            {
                int start = x;
                while (x < mapWidth && blocked(row * mapWidth + x))
                    ++x;
                if (x == start)
                    ++x;
                else
                    result ~= SolidRun(state.left + start, state.top - row - 1, x - start);
            }
        return result;
    }

    string encode() const
    {
        JSONValue doc;
        doc["version"] = 2;
        doc["image"] = atlas.image;
        doc["grid"] = [atlas.width, atlas.height, atlas.cell, atlas.margin, atlas.spacing];
        int[] solid;
        foreach (i, value; state.solid)
            if (value)
                solid ~= cast(int)i;
        doc["solid"] = JSONValue(solid);
        doc["size"] = [state.width, state.height];
        doc["origin"] = [state.left, state.top];
        JSONValue[] layers;
        foreach (ref layer; state.layers)
            layers ~= JSONValue(["name": JSONValue(layer.name), "cells": JSONValue(layer.cells)]);
        doc["layers"] = JSONValue(layers);
        return doc.toString();
    }

    /// Reads a saved map. Version 1 always has 32 × 18 cells and a member for each of its three layers.
    static TileMap decode(string text, bool paletteOnly = false)
    {
        JSONValue doc;
        try
            doc = parseJSON(text);
        catch (Exception ex)
            throw new Exception("The tile map is not valid JSON: " ~ ex.msg);
        enforce(doc.type == JSONType.object, "The tile map must be a JSON object.");
        long revision = whole(member(doc, "version"), "version", 0, int.max);
        enforce(revision == 1 || revision == 2,
            format("This tile map has version %s. This Designer reads versions 1 and 2.", revision));
        auto grid = numbers(member(doc, "grid"), "grid", 5, 0, 32_768);
        auto image = member(doc, "image");
        enforce(image.type == JSONType.string, `"image" must be the path of the atlas.`);
        auto map = new TileMap(TileSet(image.str, grid[0], grid[1], grid[2], grid[3], grid[4]));
        foreach (id; list(member(doc, "solid"), "solid"))
            map.state.solid[whole(id, "solid", 1, map.atlas.count)] = true;
        if (paletteOnly)
            return map;

        TileState state;
        if (revision == 1)
        {
            state = TileState.create(defaultMapWidth, defaultMapHeight);
            foreach (ref layer; state.layers)
                map.readCells(member(doc, layer.name), state, layer);
        }
        else
        {
            auto layers = list(member(doc, "layers"), "layers");
            auto size = numbers(member(doc, "size"), "size", 2, int.min, int.max);
            validateMapSize(size[0], size[1], layers.length);
            auto origin = numbers(member(doc, "origin"), "origin", 2, -maxOrigin, maxOrigin);
            state.width = size[0];
            state.height = size[1];
            state.left = origin[0];
            state.top = origin[1];
            foreach (i, entry; layers)
            {
                string where = format("layers[%s]", i);
                enforce(entry.type == JSONType.object, where ~ " must be an object with a name and cells.");
                auto name = member(entry, "name", where);
                enforce(name.type == JSONType.string, where ~ `: "name" must be text.`);
                try
                    state.addLayer(name.str);
                catch (Exception ex)
                    throw new Exception(where ~ ": " ~ ex.msg);
                map.readCells(member(entry, "cells", where), state, state.layers[$-1]);
            }
        }
        state.solid = map.state.solid;
        map.state = state;
        return map;
    }

    private void readCells(const JSONValue value, ref const TileState state, ref TileLayer layer) const
    {
        string where = format(`Layer "%s"`, layer.name);
        auto cells = list(value, layer.name);
        enforce(cells.length == state.cellCount, format("%s has %s cells, but a %s × %s map needs %s.",
            where, cells.length, state.width, state.height, state.cellCount));
        foreach (i, id; cells)
        {
            enforce(id.type == JSONType.integer && id.integer >= 0 && id.integer <= atlas.count,
                format("%s, column %s, row %s: %s is not a tile. Use 0 for empty or 1 to %s.", where,
                    i % state.width + 1, i / state.width + 1, id.toString(), atlas.count));
            layer.cells[i] = cast(int) id.integer;
        }
    }

    private static const(JSONValue) member(const JSONValue doc, string key, string where = "The tile map")
    {
        auto value = key in doc.object;
        enforce(value !is null, format(`%s has no "%s".`, where, key));
        return *value;
    }

    private static const(JSONValue)[] list(const JSONValue value, string key)
    {
        enforce(value.type == JSONType.array, format(`"%s" must be a list.`, key));
        return value.array;
    }

    private static int whole(const JSONValue value, string key, int least, int most)
    {
        enforce(value.type == JSONType.integer && value.integer >= least && value.integer <= most,
            format(`"%s" must hold whole numbers from %s to %s, not %s.`, key, least, most, value.toString()));
        return cast(int) value.integer;
    }

    private static int[] numbers(const JSONValue value, string key, size_t count, int least, int most)
    {
        auto items = list(value, key);
        enforce(items.length == count, format(`"%s" must hold %s numbers, not %s.`, key, count, items.length));
        int[] result;
        foreach (item; items)
            result ~= whole(item, key, least, most);
        return result;
    }

    /// One indexed mesh per populated layer. Inset by half a texel to exclude gutters.
    string scene(string world = null) const
    {
        import std.array : appender;
        import std.uri : encodeComponent;
        import std.string : split;
        string url;
        foreach (part; atlas.image.split("/"))
            url ~= (url.length ? "/" : "") ~ encodeComponent(part);
        auto xml = appender!string();

        foreach (l, ref layer; state.layers)
        {
            auto points = appender!string(), uv = appender!string(), faces = appender!string();
            int n;
            foreach (i, id; layer.cells)
            {
                if (!id)
                    continue;
                int x = state.left + cast(int)i % state.width;
                int y = state.top - cast(int)i / state.width - 1;
                double u = (atlas.left(id) + 0.5) / atlas.width;
                double v = 1 - (atlas.top(id) + 0.5) / atlas.height;
                double r = u + (atlas.cell - 1.0) / atlas.width;
                double b = v - (atlas.cell - 1.0) / atlas.height;
                points.put(format("%s %s 0 %s %s 0 %s %s 0 %s %s 0 ", x,y,x+1,y,x+1,y+1,x,y+1));
                uv.put(format("%.12g %.12g %.12g %.12g %.12g %.12g %.12g %.12g ", u,b,r,b,r,v,u,v));
                faces.put(format("%s %s %s %s -1 ", n,n+1,n+2,n+3));
                n += 4;
            }
            if (!n)
                continue;
            xml.put(format(`<Transform translation="0 0 %.3f"><Shape><Appearance alphaMode="BLEND">` ~
                `<UnlitMaterial emissiveColor="1 1 1"/><ImageTexture url="&quot;/@asset:%s&quot;">` ~
                `<TextureProperties generateMipMaps="false" magnificationFilter="NEAREST_PIXEL" minificationFilter="NEAREST_PIXEL"/>` ~
                `</ImageTexture></Appearance><IndexedFaceSet solid="false" coordIndex="%s" texCoordIndex="%s">` ~
                `<Coordinate point="%s"/><TextureCoordinate point="%s"/></IndexedFaceSet></Shape></Transform>`,
                l * 0.01, url, faces.data, faces.data, points.data, uv.data));
        }
        import std.array : replace;
        if (!world.length)
            world = `<X3D profile="Full" version="4.0"><Scene></Scene></X3D>`;
        return world.replace(`profile="Interchange"`, `profile="Full"`).replace("</Scene>", xml.data ~ "</Scene>");
    }
}

/// Where the painter draws a map: how large a cell is and where its top left corner lies, in pane pixels.
struct TileView
{
    /// The tool, layer and palette rows above the map, and the status line below it.
    enum headerHeight = 110, footerHeight = 34;
    private enum margin = 6, minCell = 4.0, maxCell = 128.0;

    double size = 0, x = 0, y = 0;
    private double paneWidth = 0, paneHeight = 0;
    private int width, height, left, top;
    private bool fitted = true;

    /// Follows the pane and the map. A map whose edges moved is shown whole again, as is one not yet zoomed.
    void update(double newPaneWidth, double newPaneHeight, ref const TileState state)
    {
        bool moved = width != state.width || height != state.height || left != state.left || top != state.top;
        if (!moved && paneWidth == newPaneWidth && paneHeight == newPaneHeight)
            return;
        paneWidth = newPaneWidth;
        paneHeight = newPaneHeight;
        width = state.width;
        height = state.height;
        left = state.left;
        top = state.top;
        if (moved || fitted)
            fit();
        else
            clampOffset();
    }

    /// Shows the whole map, or as much as cells that are still large enough to click allow.
    void fit()
    {
        fitted = true;
        size = max(minCell, min(maxCell, (paneWidth - 2 * margin) / width, (canvasHeight - 2 * margin) / height));
        x = y = double.infinity;
        clampOffset();
    }

    /// Zooms in for positive `steps` and out for negative ones. The cell at the pointer stays there.
    void zoom(double steps, double px, double py)
    {
        import std.math : pow;
        double next = max(minCell, min(maxCell, size * pow(1 / 0.88, steps)));
        x = px - (px - x) * next / size;
        y = py - (py - y) * next / size;
        size = next;
        fitted = false;
        clampOffset();
    }

    void pan(double dx, double dy)
    {
        x += dx;
        y += dy;
        fitted = false;
        clampOffset();
    }

    /// The cell at a point of the pane, or -1.
    int cell(double px, double py) const
    {
        if (py < headerHeight || py >= paneHeight - footerHeight || px < 0 || px >= paneWidth || px < x || py < y)
            return -1;
        int column = cast(int)((px - x) / size), row = cast(int)((py - y) / size);
        return column < width && row < height ? row * width + column : -1;
    }

    /// The columns and rows that are at least partly in sight: first and one past the last.
    int[2] columns() const { return shown(x, 0, paneWidth, width); }
    int[2] rows() const { return shown(y, headerHeight, paneHeight - footerHeight, height); }

    private int[2] shown(double offset, double from, double to, int count) const
    {
        import std.math : ceil, floor;
        int first = max(0, min(count, cast(int) floor((from - offset) / size)));
        return [first, max(first, min(count, cast(int) ceil((to - offset) / size)))];
    }

    private double canvasHeight() const { return max(1.0, paneHeight - headerHeight - footerHeight); }

    private void clampOffset()
    {
        x = clampAxis(x, 0, paneWidth, size * width);
        y = clampAxis(y, headerHeight, canvasHeight, size * height);
    }

    /// Centers a map that fits. A larger one can be moved until each of its edges is in sight.
    private static double clampAxis(double offset, double start, double room, double length)
    {
        if (length <= room - 2 * margin)
            return start + (room - length) / 2;
        return max(start + room - margin - length, min(start + margin, offset));
    }
}

/// The run of layer tabs the painter shows, when not all fit in its row.
struct TileTabs
{
    enum arrow = 28;
    int first, shown;
    float x, width;

    this(float paneWidth, int layers, int wanted)
    {
        enum float least = 90;
        bool all = layers * least <= paneWidth;
        x = all ? 0 : arrow;
        float room = paneWidth - 2 * x;
        shown = all ? layers : max(1, min(layers, cast(int)(room / least)));
        width = room / shown;
        first = max(0, min(wanted, layers - shown));
    }
}

interface TilePainter
{
    /// `settings` opens the map's size and layers; `tilesChanged` is called when they were changed.
    bool openTiles(TileMap map, string path, bool delegate() save, void delegate() settings);
    void tilesChanged();
    bool undoTileStroke();
    /// Redoes the latest undone change. False when no map is being painted.
    bool redoTileStroke();
}
