// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.tiles;

import std.algorithm.comparison : min, max;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.exception : enforce;
import std.json : JSONValue, parseJSON;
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

enum mapWidth = 32;
enum mapHeight = 18;
enum mapCells = mapWidth * mapHeight;
immutable layerNames = ["Floor", "Walls", "Decor"];

struct TileState
{
    int[mapCells][3] layers;
    bool[] solid;
}

struct SolidRun { int x, y, length; }

final class TileMap
{
    TileSet atlas;
    TileState state;
    TileTool tool;
    int layer, brush = 1;
    int first = -1, last = -1;
    private TileState[] history;
    private int[] stamp;
    private int stampWidth;

    this(TileSet atlas)
    {
        atlas.validate();
        this.atlas = atlas;
        state.solid.length = atlas.count + 1;
    }

    void checkpoint()
    {
        if (history.length >= 64)
            history = history[1 .. $].dup;
        history ~= state;
        state.solid = state.solid.dup;
    }

    void undo()
    {
        if (!history.length)
            return;
        state = history[$-1];
        history.length--;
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
        auto cells = state.layers[layer][];
        int old = cells[at];
        if (old == brush)
            return;
        int[] queue = [at];
        cells[at] = brush;
        for (size_t i; i < queue.length; ++i)
        {
            int p = queue[i];
            foreach (q; [p - 1, p + 1, p - mapWidth, p + mapWidth])
            {
                if (q < 0 || q >= mapCells || cells[q] != old ||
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
            state.layers[layer][at] = 0;
        else if (tool == TileTool.paint)
        {
            if (!stamp.length)
                state.layers[layer][at] = brush;
            else foreach (i, id; stamp)
            {
                int x = at % mapWidth + cast(int)i % stampWidth;
                int y = at / mapWidth + cast(int)i / stampWidth;
                if (x < mapWidth && y < mapHeight)
                    state.layers[layer][y * mapWidth + x] = id;
            }
        }
    }

    void finish()
    {
        if (tool != TileTool.select || first < 0)
            return;
        int x = min(first % mapWidth, last % mapWidth);
        int right = max(first % mapWidth, last % mapWidth);
        stampWidth = right - x + 1;
        stamp = null;
        foreach (y; min(first, last) / mapWidth .. max(first, last) / mapWidth + 1)
            stamp ~= state.layers[layer][y * mapWidth + x .. y * mapWidth + right + 1];
        tool = TileTool.paint;
    }

    bool blocked(int index) const
    {
        foreach (ref cells; state.layers)
            if (state.solid[cells[index]])
                return true;
        return false;
    }

    SolidRun[] runs() const
    {
        SolidRun[] result;
        foreach (row; 0 .. mapHeight)
            for (int x; x < mapWidth;)
            {
                int start = x;
                while (x < mapWidth && blocked(row * mapWidth + x))
                    ++x;
                if (x == start)
                    ++x;
                else
                    result ~= SolidRun(start - mapWidth/2, mapHeight/2 - row - 1, x - start);
            }
        return result;
    }

    string encode()
    {
        JSONValue doc;
        doc["version"] = 1;
        doc["image"] = atlas.image;
        doc["grid"] = [atlas.width, atlas.height, atlas.cell, atlas.margin, atlas.spacing];
        int[] solid;
        foreach (i, value; state.solid)
            if (value)
                solid ~= cast(int)i;
        doc["solid"] = JSONValue(solid);
        foreach (i, name; layerNames)
            doc[name] = JSONValue(state.layers[i][]);
        return doc.toString();
    }

    static TileMap decode(string text, bool paletteOnly = false)
    {
        auto doc = parseJSON(text);
        enforce(doc["version"].integer == 1, "Unsupported tile map version.");
        auto grid = doc["grid"].array;
        enforce(grid.length == 5, "Invalid tile grid.");
        auto map = new TileMap(TileSet(doc["image"].str, grid[0].integer.to!int,
            grid[1].integer.to!int, grid[2].integer.to!int, grid[3].integer.to!int, grid[4].integer.to!int));
        foreach (id; doc["solid"].array)
        {
            enforce(id.integer > 0 && id.integer <= map.atlas.count, "Invalid solid tile.");
            map.state.solid[id.integer] = true;
        }
        if (!paletteOnly)
            foreach (i, name; layerNames)
            {
                auto cells = doc[name].array;
                enforce(cells.length == mapCells, "Invalid layer size.");
                foreach (j, id; cells)
                {
                    enforce(id.integer >= 0 && id.integer <= map.atlas.count, "Invalid tile reference.");
                    map.state.layers[i][j] = cast(int)id.integer;
                }
            }
        return map;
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

        foreach (l, ref cells; state.layers)
        {
            auto points = appender!string(), uv = appender!string(), faces = appender!string();
            int n;
            foreach (i, id; cells)
            {
                if (!id)
                    continue;
                int x = cast(int)i % mapWidth - mapWidth/2;
                int y = mapHeight/2 - cast(int)i / mapWidth - 1;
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

interface TilePainter
{
    bool openTiles(TileMap map, string path, bool delegate() save);
    bool undoTileStroke();
}
