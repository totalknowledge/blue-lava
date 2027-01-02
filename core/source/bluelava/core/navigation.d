// SPDX-License-Identifier: MIT
module bluelava.core.navigation;

import std.json;
import std.math : isFinite, round, ceil;
import std.algorithm : min, max;
import std.exception : enforce;

enum navigationType = "bluelava.scene.navigation";
alias Cell = int[2];
alias NavPoint = double[3];

struct Route
{
    string status = "invalid";
    NavPoint[] waypoints;

    string json()
    {
        JSONValue result;
        result["status"] = status;
        result["waypoints"] = JSONValue(waypoints);
        return result.toString();
    }
}

struct Tile
{
    double cost = 1;
    double headroom = 0; // zero means open sky
}

struct Navigation
{
    string basis = "xzy"; // horizontal axes followed by the normal, in entity-local coordinates
    double unitMeters = 1, step = 1, elevation = 0;
    Tile[Cell] tiles;
    bool[Cell] blocked; // editor-only brush feedback
    Cell[Cell] links;
    Cell start, goal;
    bool hasStart, hasGoal;
    /// Where the surface is above each cell, along the normal. Empty for a flat surface at `elevation`.
    double[Cell] ground;

    int axis(int i) const { return basis[i] - 'x'; }

    double height(Cell c) const
    {
        auto known = c in ground;
        return known ? *known : elevation;
    }

    NavPoint point(Cell c) const
    {
        NavPoint p;
        p[axis(0)] = c[0] * step;
        p[axis(1)] = c[1] * step;
        p[axis(2)] = height(c);
        return p;
    }

    Cell snap(NavPoint p) const
    {
        Cell c;
        foreach (coordinate; p) enforce(isFinite(coordinate), "Invalid navigation point.");
        foreach (i; 0 .. 2)
        {
            double v = round(p[axis(i)] / step);
            enforce(v >= -1000000 && v <= 1000000, "Outside navigation grid.");
            c[i] = cast(int)v;
        }
        return c;
    }

    static Navigation settings(JSONValue data)
    {
        Navigation n;
        n.basis = data["basis"].str;
        n.step = data["step"].get!double;
        n.unitMeters = data["unitMeters"].get!double;
        n.elevation = data["elevation"].get!double;
        import std.algorithm : canFind;
        enforce(n.basis.length == 3 && n.basis.canFind('x') && n.basis.canFind('y') &&
            n.basis.canFind('z'), "Basis must be a permutation of xyz.");
        enforce(n.step > 0 && n.step <= 1e9 && n.unitMeters > 0 && isFinite(n.unitMeters) &&
            isFinite(n.elevation), "Invalid navigation spacing, unit or elevation.");
        return n;
    }

    private static Cell cell(JSONValue v)
    {
        enforce(v.array.length == 2, "Expected two cell coordinates.");
        Cell c;
        foreach (i; 0 .. 2)
        {
            auto x = v[i].integer;
            enforce(x >= -1000000 && x <= 1000000, "Cell outside supported range.");
            c[i] = cast(int)x;
        }
        return c;
    }

    /// Replay rectangular brushes in order. The Player receives only the final cells and edges.
    static Navigation paint(JSONValue data)
    {
        auto n = settings(data);
        long budget = 1000000;
        foreach (s; data["strokes"].array)
        {
            enforce(s.array.length == 4, "Expected brush, start, end and value.");
            auto a = cell(s[1]), b = cell(s[2]);
            string tool = s[0].str;
            if (tool == "Start") { n.start = b; n.hasStart = true; continue; }
            if (tool == "End") { n.goal = b; n.hasGoal = true; continue; }
            if (tool == "Link") { n.links[a] = b; continue; }
            double value = s[3].get!double;
            enforce(value > 0 && value <= 1e9, "Cost or clearance must be positive.");
            long width = max(a[0], b[0]) - min(a[0], b[0]) + 1;
            budget -= width * (max(a[1], b[1]) - min(a[1], b[1]) + 1);
            enforce(budget >= 0, "Navigation brush budget exceeded.");
            foreach (x; min(a[0], b[0]) .. max(a[0], b[0]) + 1)
            foreach (y; min(a[1], b[1]) .. max(a[1], b[1]) + 1)
            {
                Cell c = [x, y];
                switch (tool)
                {
                    case "Walk": n.tiles[c] = Tile.init; n.blocked.remove(c); break;
                    case "Block": n.tiles.remove(c); n.blocked[c] = true; break;
                    case "Unlink": n.links.remove(c); break;
                    case "Cost": if (auto t = c in n.tiles) t.cost = value; break;
                    case "Ceiling": if (auto t = c in n.tiles) t.headroom = value; break;
                    default: throw new Exception("Unknown navigation brush " ~ tool);
                }
                enforce(n.tiles.length + n.blocked.length <= 16384, "Limit a surface to 16,384 cells.");
            }
        }
        // A surface that follows terrain is walkable only where the Designer found ground to walk on.
        if (auto ground = "ground" in data)
        {
            foreach (v; ground.array)
                n.setGround(cell(v[0]), v[1].get!double);
            foreach (c; n.tiles.keys)
                if (c !in n.ground) n.tiles.remove(c);
        }
        return n;
    }

    private void setGround(Cell c, double value)
    {
        enforce(isFinite(value), "Invalid ground height.");
        ground[c] = value;
    }

    string cook()
    {
        import std.algorithm : sort;
        JSONValue data;
        data["basis"] = basis;
        data["unitMeters"] = unitMeters;
        data["step"] = step;
        data["elevation"] = elevation;
        JSONValue[] cells, edges;
        foreach (c; tiles.keys.sort())
        {
            auto t = tiles[c];
            auto entry = [JSONValue(c[]), JSONValue(t.cost), JSONValue(t.headroom)];
            if (auto value = c in ground) entry ~= JSONValue(*value);
            cells ~= JSONValue(entry);
        }
        foreach (c; links.keys.sort())
        {
            enforce(c in tiles && links[c] in tiles, "Place both link endpoints on walkable cells.");
            edges ~= JSONValue([JSONValue(c[]), JSONValue(links[c][])]);
        }
        enforce(cells.length, "Paint a walkable region first.");
        data["cells"] = cells;
        data["edges"] = edges;
        return data.toString();
    }

    static Navigation load(string cooked)
    {
        auto data = parseJSON(cooked);
        auto n = settings(data);
        foreach (v; data["cells"].array)
        {
            Tile t = Tile(v[1].get!double, v[2].get!double);
            enforce(t.cost > 0 && t.cost <= 1e9 && t.headroom >= 0 && isFinite(t.headroom));
            n.tiles[cell(v[0])] = t;
            if (v.array.length > 3) n.setGround(cell(v[0]), v[3].get!double);
        }
        foreach (v; data["edges"].array) n.links[cell(v[0])] = cell(v[1]);
        return n;
    }

    // Clearance of a circular footprint against closed squares, including unpainted space.
    bool fits(Cell c, double radius, double height) const
    {
        if (!(radius >= 0 && radius <= step * 64 && height > 0 && isFinite(height))) return false;
        int reach = cast(int)ceil(radius / step);
        foreach (x; -reach .. reach + 1)
        foreach (y; -reach .. reach + 1)
        {
            import std.math : abs;
            double dx = max(0.0, abs(x) - 0.5), dy = max(0.0, abs(y) - 0.5);
            if ((x || y) && dx * dx + dy * dy >= (radius / step) ^^ 2) continue;
            Cell other = [c[0] + x, c[1] + y];
            auto t = other in tiles;
            if (!t || (t.headroom && t.headroom < height)) return false;
        }
        return true;
    }

    Route path(Cell a, Cell b, double radius, double height)
    {
        import std.container : BinaryHeap;
        if (!(radius >= 0 && radius <= step * 64 && height > 0 && isFinite(height)) ||
            a !in tiles || b !in tiles) return Route.init;
        if (!fits(a, radius, height) || !fits(b, radius, height)) return Route("unreachable");
        struct Visit { Cell c; double cost; }
        auto queue = BinaryHeap!(Visit[], "a.cost > b.cost")([Visit(a, 0)]);
        double[Cell] distances;
        Cell[Cell] previous;
        distances[a] = 0;
        while (!queue.empty)
        {
            auto visit = queue.front;
            queue.removeFront();
            auto c = visit.c;
            if (visit.cost != distances[c]) continue;
            if (c == b)
            {
                import std.algorithm : reverse;
                Route result = Route("ok");
                for (;; c = previous[c])
                {
                    result.waypoints ~= point(c);
                    if (c == a) break;
                }
                reverse(result.waypoints);
                return result;
            }
            Cell[5] neighbors = [[c[0]+1,c[1]], [c[0]-1,c[1]], [c[0],c[1]+1], [c[0],c[1]-1], [c[0],c[1]]];
            if (auto link = c in links) neighbors[4] = *link;
            foreach (next; neighbors)
            {
                auto t = next in tiles;
                if (!t) continue;
                auto cost = visit.cost + t.cost;
                if (next in distances && distances[next] <= cost) continue;
                if (!fits(next, radius, height)) continue;
                distances[next] = cost;
                previous[next] = c;
                queue.insert(Visit(next, cost));
            }
        }
        return Route("unreachable");
    }
}

unittest
{
    auto data = parseJSON(`{"basis":"xzy","unitMeters":1,"step":1,"elevation":9,
        "strokes":[["Walk",[0,0],[3,0],1]],"ground":[[[0,0],0],[[1,0],0.5],[[2,0],1]]}`);
    auto n = Navigation.load(Navigation.paint(data).cook());
    assert(n.tiles.length == 3 && n.path([0,0], [2,0], 0, 1).waypoints[$-1] == [2.0, 1.0, 0.0]);
    assert(n.path([0,0], [3,0], 0, 1).status == "invalid");
}
