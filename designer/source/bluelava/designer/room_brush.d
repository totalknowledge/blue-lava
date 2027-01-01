// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.room_brush;

import std.math : abs, round, sqrt;
import std.algorithm : max;

alias RoomPoint = double[3];
enum RoomAction { paint, replace, erase }

/// Mesh origin is the centre of the reference box in authored scene units.
struct RoomBrush
{
    string resource;
    RoomPoint size = [1,1,1];
    bool snap = true;
    int normal = 1;
    int direction = 1;
    int turns;
    int level;
    double spacing = 1;
    double step = 1;
    RoomAction action;
    RoomPoint[] stroke;
    RoomPoint cursor;
    bool hovering;
    void delegate(RoomBrush) commit;

    int u() const { return (normal + 2) % 3; }
    int v() const { return (normal + 1) % 3; }

    RoomPoint extent() const
    {
        RoomPoint result = size;
        if (turns % 2)
        {
            result[u] = size[v];
            result[v] = size[u];
        }
        return result;
    }

    double[4] rotation() const
    {
        enum h = 0.7071067811865476;
        double[4] q = 0;
        q[normal] = direction * [0.0,h,1.0,h][turns];
        q[3] = [1.0,h,0.0,-h][turns];
        return q;
    }

    void hit(RoomPoint eye, RoomPoint ray)
    {
        hovering = false;
        if (abs(ray[normal]) < 1e-8) return;
        double depth = (direction * level * step - eye[normal]) / ray[normal];
        if (!(depth > 0)) return;
        foreach (i; 0 .. 3)
        {
            double x = eye[i] + depth * ray[i];
            if (!(abs(x) <= 1e6)) return;
            cursor[i] = snap ? round(x / step) * step : x;
        }
        cursor[normal] = direction * level * step;
        hovering = true;
    }

    /// Resample sparse events from the last actual stamp.
    void sample()
    {
        if (!hovering || stroke.length >= 4096) return;
        if (!stroke.length) { stroke ~= cursor; return; }
        auto start = stroke[$-1];
        double a = cursor[u] - start[u], b = cursor[v] - start[v];
        double count = snap ? round(max(abs(a),abs(b))/step) : sqrt(a*a+b*b)/spacing;
        if (!(count >= 1 && count <= 4096)) return;
        for (int i = 1; i <= count && stroke.length < 4096; ++i)
        {
            auto p = start;
            foreach (axis; [u,v])
            {
                double x = start[axis] + (cursor[axis]-start[axis])*i/count;
                p[axis] = snap ? round(x/step)*step : x;
            }
            stroke ~= p;
        }
    }

    bool occupies(RoomPoint a, RoomPoint b, RoomPoint bounds) const
    {
        auto box = extent;
        foreach (i; 0 .. 3)
            if (snap ? round(a[i]/step) != round(b[i]/step) :
                abs(a[i]-b[i]) + 1e-8 >= (bounds[i]+box[i])*0.5)
                return false;
        return true;
    }
}

interface RoomPainter
{
    void startRoomBrush(RoomBrush brush);
}

/// Optional kit metadata lives outside the cooked scene directory. It describes
/// a placement contract, independent of changes to visual geometry.
struct RoomKitItem
{
    RoomPoint size = [1,1,1];
    string artwork;

    static RoomKitItem read(string root, string mesh)
    {
        import std.path : buildPath;
        import std.file : exists, getSize, readText, isFile, isSymlink;
        import std.json : parseJSON;
        auto prefix = buildPath(root,".bluelava","room-kit",mesh);
        RoomKitItem item;
        bool small(string file)
        {
            return exists(file) && !isSymlink(file) && isFile(file) && getSize(file) <= 65536;
        }
        if (small(prefix ~ ".svg")) item.artwork = readText(prefix ~ ".svg");
        if (small(prefix ~ ".json"))
        {
            auto dimensions = parseJSON(readText(prefix ~ ".json"))["size"].array;
            import std.exception : enforce;
            enforce(dimensions.length == 3,"Expected three room kit dimensions for " ~ mesh);
            foreach (i,value; dimensions)
            {
                auto side = value.get!double;
                enforce(side >= 0.001 && side <= 100000,"Invalid room kit size for " ~ mesh);
                item.size[i] = side;
            }
        }
        return item;
    }

    /// Isometric projection of the reference box, with three independently shaded faces.
    string thumbnail() const
    {
        import std.format : format;
        if (artwork.length) return artwork;
        double scale = 21 / max(size[0]+size[2],size[1]+0.45*(size[0]+size[2]));
        double x = size[0]*scale, y = size[1]*scale, z = size[2]*scale;
        double left = 12-(x+z)/2, top = 12-(y+0.45*(x+z))/2;
        string point(double a, double b, double c)
        {
            return format("%.2f,%.2f ",left+z+a-c,top+0.45*(a+c)+b);
        }
        auto front = point(x,0,z), bottom = point(x,y,z);
        return `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">` ~
            `<path fill="#70cfbd" d="M` ~ point(0,0,0) ~ point(x,0,0) ~ front ~ point(0,0,z) ~ `Z"/>` ~
            `<path fill="#459c96" d="M` ~ point(0,0,z) ~ front ~ bottom ~ point(0,y,z) ~ `Z"/>` ~
            `<path fill="#32737e" d="M` ~ front ~ point(x,0,0) ~ point(x,y,0) ~ bottom ~ `Z"/></svg>`;
    }
}
