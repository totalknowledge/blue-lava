// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.room;

import std.math : abs, round, sqrt, isFinite;

alias Point = double[3];

interface RoomEditor
{
    RoomPiece[] roomPalette();
    int roomUpAxis();
    void commitRoom(RoomStroke stroke);
}

struct RoomPiece
{
    string scene;
    string thumbnail;
    Point size = [1,1,1];
    /// A collision resource, for a piece that a box does not fit, such as a generated door.
    string collision;
}

/// Import records name the same scene resources as local meshes. A linked
/// source can live outside scene/, so enumerate logical names and deduplicate.
string[] roomMeshNames(string sourceRoot, const(string)[] extensions)
{
    import std.algorithm : canFind, sort;
    import std.file : dirEntries, exists, isDir, SpanMode;
    import std.path : buildPath, extension, relativePath, stripExtension;
    import std.string : replace, toLower;

    if (!sourceRoot.length) return null;
    bool[string] names;
    foreach (folder; ["scene", ".bluelava/imports"])
    {
        auto root = buildPath(sourceRoot, folder);
        if (!exists(root) || !isDir(root)) continue;
        foreach (entry; dirEntries(root, SpanMode.depth, false))
        {
            if (entry.isSymlink || !entry.isFile) continue;
            auto name = relativePath(entry.name, root).replace("\\", "/");
            if (folder != "scene")
            {
                if (extension(name) != ".json") continue;
                name = stripExtension(name);
            }
            if (extensions.canFind(extension(name).toLower)) names[name] = true;
        }
    }
    auto keys = names.keys;
    keys.sort();
    return keys;
}

/// Full world-space AABB dimensions for a box with a unit quaternion.
/// Take the absolute value of each rotation matrix entry before projecting.
Point rotatedRoomSize(Point size, double[4] q)
{
    Point result;
    foreach (i; 0 .. 3)
    {
        int j = (i + 1) % 3, k = (i + 2) % 3;
        result[i] = abs(1 - 2 * (q[j]*q[j] + q[k]*q[k])) * size[i] +
            2 * abs(q[i]*q[j] - q[k]*q[3]) * size[j] +
            2 * abs(q[i]*q[k] + q[j]*q[3]) * size[k];
    }
    return result;
}

enum RoomMode { paint, replace, erase }

struct RoomStroke
{
    string scene, collision;
    Point size = [1,1,1];

    Point extent() const
    {
        Point result = size;
        if (turns % 2)
        {
            int a = (normal + 1) % 3, b = (normal + 2) % 3;
            result[a] = size[b];
            result[b] = size[a];
        }
        return result;
    }

    RoomMode mode;
    bool snap = true;
    bool alignEdges;
    private int strokeAxis = -1;
    double step = 1;
    double level = 0;
    int normal = 1;
    int turns;
    Point[] points;
    private Point previous;
    private double remaining = 0;

    Point anchor(Point point) const
    {
        if (snap)
            foreach (ref v; point)
                v = round(v / step) * step;
        point[normal] = level;
        return point;
    }

    // Start off-grid, then lock a straight run to the first edge crossed.
    // The rotated footprint sets the pitch, independently of the grid step.
    private void sampleEdges(Point p)
    {
        int a = (normal + 1) % 3, b = (normal + 2) % 3;
        auto pitch = extent();
        if (strokeAxis < 0)
        {
            double da = abs(p[a] - points[0][a]) / pitch[a];
            double db = abs(p[b] - points[0][b]) / pitch[b];
            if (da < 0.5 && db < 0.5)
                return;
            strokeAxis = da >= db ? a : b;
        }
        int axis = strokeAxis;
        double cells = round((p[axis] - points[0][axis]) / pitch[axis]);
        if (!isFinite(cells) || abs(cells) >= 4096)
            return;
        int target = cast(int)cells;
        int current = cast(int)round((points[$-1][axis] - points[0][axis]) / pitch[axis]);
        while (current != target && points.length < 4096)
        {
            current += target > current ? 1 : -1;
            Point next = points[0];
            next[axis] += current * pitch[axis];
            append(next);
        }
    }

    // Resample pointer events in world units. Carry distance through short events.
    void sample(Point p)
    {
        p[normal] = level;
        if (!points.length)
        {
            strokeAxis = -1;
            points ~= anchor(p);
            previous = p;
            remaining = step;
            return;
        }
        if (!snap && alignEdges && mode == RoomMode.paint)
        {
            sampleEdges(p);
            return;
        }
        Point delta;
        double length = 0;
        foreach (i, ref d; delta)
        {
            d = p[i] - previous[i];
            length += d * d;
        }
        length = sqrt(length);
        if (!isFinite(length) || length > 4096 * step)
            return;
        double stride = snap ? step / 2 : step;
        for (double t = snap ? stride : remaining; t <= length && points.length < 4096; t += stride)
        {
            Point next;
            foreach (i, ref v; next)
                v = previous[i] + delta[i] * t / length;
            append(anchor(next));
            remaining = t + stride;
        }
        if (snap)
            append(anchor(p));
        else
            remaining -= length;
        previous = p;
    }

    private void append(Point p)
    {
        if (points.length < 4096 && points[$-1] != p)
            points ~= p;
    }

    bool occupied(Point a, Point b, Point other = [1,1,1]) const
    {
        foreach (i, v; a)
            if (snap ? round(v / step) != round(b[i] / step) :
                abs(v - b[i]) >= (extent()[i] + other[i]) * 0.5 * (1 - 1e-8))
                return false;
        return true;
    }
}

unittest
{
    auto rotated = rotatedRoomSize([3, 2, 1], [0, sqrt(0.5), 0, sqrt(0.5)]);
    assert(abs(rotated[0] - 1) < 1e-8 && abs(rotated[2] - 3) < 1e-8);
    RoomStroke s;
    s.level = 2;
    s.sample([0,0,0]);
    s.sample([3,0,0]);
    assert(s.points.length == 4 && s.points[2] == [2,2,0]);
    assert(!s.occupied(s.points[0], [0,0,0]));
    s = RoomStroke.init;
    s.snap = false;
    s.normal = 2;
    s.sample([0.25,0,0]);
    s.sample([0.5,0,0]);
    s.sample([2.5,0,0]);
    assert(s.points.length == 3 && s.points[2] == [2.25,0,0]);
}

unittest
{
    import std.math : abs;
    foreach (axis; 0 .. 3)
    {
        RoomStroke wall;
        wall.snap = false;
        wall.alignEdges = true;
        wall.normal = axis;
        wall.level = 2.75;
        wall.turns = 1;
        int across = (axis + 1) % 3, along = (axis + 2) % 3;
        wall.size[along] = 1.2;
        Point cursor = [0.125, 0.125, 0.125];
        wall.sample(cursor);
        cursor[across] -= 3.6;
        cursor[along] += 0.1;
        wall.sample(cursor);
        assert(wall.points.length == 4);
        foreach (i, p; wall.points)
        {
            assert(p[axis] == wall.level && p[along] == 0.125);
            assert(abs(p[across] - (0.125 - 1.2 * i)) < 1e-9);
            if (i) assert(!wall.occupied(wall.points[i-1], p, wall.extent()));
        }
    }
}
