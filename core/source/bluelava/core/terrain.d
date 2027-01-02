// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Terrain height data. One file, `terrain/<name>.json`, holds the heights. The collider reads it directly, and
/// the scene that draws the terrain is written from it, so both have the same vertices and triangles.
module bluelava.core.terrain;

import std.conv : to;
import std.exception : enforce;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.math : abs, atan, floor, isFinite, sqrt, PI;

enum terrainResourcePrefix = "content://@terrain:";
/// The most heights along one side. Sulfur's X3D importer refuses an elevation grid whose mesh needs more than its
/// memory limit, which 385 by 385 heights stay under and 449 by 449 do not. Larger worlds use several terrains.
enum maxTerrainSide = 385;

/// A grid of heights around its own origin. The axes follow in cyclic order: rows run along the axis after `up`
/// and columns along the one after that, so for Y up the columns run along X and the rows along Z.
struct Heightfield
{
    int columns, rows;
    /// Distance between neighboring samples, in local units.
    double spacing = 1;
    /// 0, 1 or 2 for X, Y or Z.
    int up = 1;
    /// Row by row.
    double[] heights;

    static Heightfield flat(int columns, int rows, double spacing, int up = 1)
    {
        Heightfield field;
        field.columns = columns;
        field.rows = rows;
        field.spacing = spacing;
        field.up = up;
        field.checkSize();
        field.heights = new double[columns * rows];
        field.heights[] = 0;
        return field;
    }

    Heightfield dup() const
    {
        return Heightfield(columns, rows, spacing, up, heights.dup);
    }

    private void checkSize() const
    {
        enforce(columns >= 2 && rows >= 2 && columns <= maxTerrainSide && rows <= maxTerrainSide,
            format("A terrain needs 2 to %s samples on each side, not %s by %s.", maxTerrainSide, columns, rows));
        enforce(isFinite(spacing) && spacing >= 0.001 && spacing <= 10_000,
            "Terrain spacing must be a number from 0.001 to 10000.");
        enforce(up >= 0 && up <= 2, "The terrain's up axis must be 0, 1 or 2.");
    }

    void validate() const
    {
        checkSize();
        enforce(heights.length == cast(size_t) columns * rows,
            format("The terrain has %s heights instead of %s.", heights.length, columns * rows));
        foreach (height; heights)
            enforce(isFinite(height) && abs(height) <= 1_000_000, "Terrain heights must be from -1000000 to 1000000.");
    }

    int columnAxis() const { return (up + 2) % 3; }
    int rowAxis() const { return (up + 1) % 3; }
    double width() const { return (columns - 1) * spacing; }
    double depth() const { return (rows - 1) * spacing; }

    double[3] vertex(int column, int row) const
    {
        double[3] point;
        point[columnAxis] = column * spacing - width / 2;
        point[rowAxis] = row * spacing - depth / 2;
        point[up] = heights[row * columns + column];
        return point;
    }

    /// Two triangles for each cell, split from its first corner to the opposite one as X3D's ElevationGrid does,
    /// with the front facing up.
    uint[] indices() const
    {
        uint[] result;
        result.reserve(6 * (columns - 1) * (rows - 1));
        foreach (row; 0 .. rows - 1)
            foreach (column; 0 .. columns - 1)
            {
                uint a = cast(uint) (row * columns + column), c = a + columns;
                result ~= [a, c + 1, a + 1, a, c, c + 1];
            }
        return result;
    }

    /// The cell below a local point and the place in it, or false outside the terrain.
    private bool locate(const double[3] point, out int column, out int row, out double x, out double y) const
    {
        double u = (point[columnAxis] + width / 2) / spacing, v = (point[rowAxis] + depth / 2) / spacing;
        if (!(u >= -1e-9 && v >= -1e-9 && u <= columns - 1 + 1e-9 && v <= rows - 1 + 1e-9))
            return false;
        column = cast(int) floor(u);
        row = cast(int) floor(v);
        column = column < 0 ? 0 : column > columns - 2 ? columns - 2 : column;
        row = row < 0 ? 0 : row > rows - 2 ? rows - 2 : row;
        x = u - column;
        y = v - row;
        return true;
    }

    private bool surface(const double[3] point, out double height, out double slopeX, out double slopeY) const
    {
        int column, row;
        double x, y;
        if (!locate(point, column, row, x, y))
            return false;
        size_t first = row * columns + column;
        double a = heights[first], b = heights[first + 1], c = heights[first + columns], d = heights[first + columns + 1];
        slopeX = x >= y ? b - a : d - c;
        slopeY = x >= y ? d - b : c - a;
        height = a + slopeX * x + slopeY * y;
        return true;
    }

    /// The height of the surface at a local point, whatever that point's own height is. False outside the terrain.
    bool heightAt(const double[3] point, out double height) const
    {
        double x, y;
        return surface(point, height, x, y);
    }

    /// The steepness of the triangle at a local point in degrees, or 90 outside the terrain.
    double slopeAt(const double[3] point) const
    {
        double height, x, y;
        return surface(point, height, x, y) ? atan(sqrt(x * x + y * y) / spacing) * 180 / PI : 90;
    }

    /// The first point of the surface on a local ray, from either side.
    bool raycast(const double[3] origin, const double[3] direction, out double[3] hit, out double distance) const
    {
        import std.algorithm.comparison : max, min;
        double low = double.infinity, high = -double.infinity;
        foreach (value; heights)
        {
            low = min(low, value);
            high = max(high, value);
        }
        double[3] from = [0, 0, 0], to = [0, 0, 0];
        from[columnAxis] = -width / 2;
        to[columnAxis] = width / 2;
        from[rowAxis] = -depth / 2;
        to[rowAxis] = depth / 2;
        from[up] = low - spacing * 1e-3;
        to[up] = high + spacing * 1e-3;
        double near = 0, far = double.infinity;
        foreach (axis; 0 .. 3)
        {
            if (direction[axis] == 0)
            {
                if (origin[axis] < from[axis] || origin[axis] > to[axis])
                    return false;
                continue;
            }
            double first = (from[axis] - origin[axis]) / direction[axis];
            double second = (to[axis] - origin[axis]) / direction[axis];
            near = max(near, min(first, second));
            far = min(far, max(first, second));
        }
        if (!(near <= far) || !isFinite(far))
            return false;
        double[3] at(double t)
        {
            double[3] point = origin;
            point[] += direction[] * t;
            return point;
        }
        // Above or below the surface. Rounding can put the ends of the ray just outside the grid.
        double side(double t)
        {
            auto point = at(t);
            foreach (axis; [columnAxis, rowAxis])
                point[axis] = min(max(point[axis], from[axis]), to[axis]);
            double height;
            cast(void) heightAt(point, height);
            return point[up] - height;
        }
        double across = sqrt(direction[columnAxis] ^^ 2 + direction[rowAxis] ^^ 2) * (far - near);
        int steps = cast(int) min(8192.0, 2 + across / spacing * 4);
        double last = near, lastSide = side(near);
        foreach (step; 1 .. steps + 1)
        {
            double t = near + (far - near) * step / steps, now = side(t);
            if ((lastSide >= 0) != (now >= 0))
            {
                foreach (_; 0 .. 48)
                {
                    double middle = (last + t) / 2;
                    if ((side(middle) >= 0) == (lastSide >= 0))
                        last = middle;
                    else
                        t = middle;
                }
                distance = t;
                hit = at(t);
                return true;
            }
            last = t;
            lastSide = now;
        }
        return false;
    }

    static Heightfield parse(JSONValue data)
    {
        enforce(data.type == JSONType.object, "Expected a heightfield object.");
        Heightfield field;
        field.columns = side(data, "columns");
        field.rows = side(data, "rows");
        field.spacing = data["spacing"].get!double;
        field.up = "up" in data ? cast(int) data["up"].integer : 1;
        field.checkSize();
        auto values = data["heights"].array;
        enforce(values.length == cast(size_t) field.columns * field.rows,
            format("The terrain has %s heights instead of %s.", values.length, field.columns * field.rows));
        field.heights.length = values.length;
        foreach (index, ref height; field.heights)
            height = values[index].get!double;
        field.validate();
        return field;
    }

    private static int side(JSONValue data, string key)
    {
        long value = data[key].integer;
        enforce(value >= 2 && value <= maxTerrainSide, format("Terrain %s must be from 2 to %s.", key, maxTerrainSide));
        return cast(int) value;
    }

    /// The object `parse` reads, with one row of heights on each line.
    string json() const
    {
        import std.array : appender;
        validate();
        auto text = appender!string;
        text ~= format(`{"columns":%s,"rows":%s,"spacing":%s,"up":%s,"heights":[`, columns, rows, number(spacing), up);
        foreach (index, height; heights)
        {
            if (index)
                text ~= ",";
            if (index % columns == 0)
                text ~= "\n";
            text ~= number(height);
        }
        text ~= "\n]}";
        return text[];
    }
}

/// Written the same way in the height data and the scene, so that both read the same number.
private string number(double value)
{
    return format("%.9g", value == 0 ? 0.0 : value);
}

/// How a terrain looks.
struct TerrainMaterial
{
    double[3] color = [0.36, 0.5, 0.26];
    double roughness = 0.95, metallic = 0;
    /// A file in `asset/`, or none for the plain color.
    string texture;
    /// Local units that one copy of the texture covers.
    double textureSize = 4;

    void validate() const
    {
        import std.algorithm.searching : any, canFind, startsWith;
        foreach (value; color[] ~ roughness ~ metallic)
            enforce(value >= 0 && value <= 1, "Color, roughness and metallic values must be from 0 to 1.");
        enforce(textureSize > 0 && isFinite(textureSize), "The texture size must be a number above 0.");
        enforce(!texture.canFind("..") && !texture.startsWith("/") && !texture.any!(c => c < ' ') &&
            !texture.canFind(':') && !texture.canFind('\\') && !texture.canFind('"') && !texture.canFind('<') &&
            !texture.canFind('&'), "Choose a texture from the project's asset folder.");
    }

    static TerrainMaterial parse(JSONValue data)
    {
        TerrainMaterial material;
        enforce(data["color"].array.length == 3, "Expected three color values.");
        foreach (index, ref channel; material.color)
            channel = data["color"][index].get!double;
        material.roughness = data["roughness"].get!double;
        material.metallic = data["metallic"].get!double;
        material.texture = data["texture"].str;
        material.textureSize = data["textureSize"].get!double;
        material.validate();
        return material;
    }

    string json() const
    {
        validate();
        return format(`{"color":[%s,%s,%s],"roughness":%s,"metallic":%s,"texture":%s,"textureSize":%s}`,
            number(color[0]), number(color[1]), number(color[2]), number(roughness), number(metallic),
            JSONValue(texture is null ? "" : texture).toString(), number(textureSize));
    }

    /// The X3D Appearance node for a surface whose texture coordinates run from 0 to 1 over `across` by `along` units.
    string appearance(double across, double along) const
    {
        validate();
        string text = format(`<Appearance><PhysicalMaterial baseColor="%s %s %s" roughness="%s" metallic="%s">`,
            number(color[0]), number(color[1]), number(color[2]), number(roughness), number(metallic));
        if (texture.length)
            text ~= `<ImageTexture containerField="baseTexture" url="&quot;/@asset:` ~ texture ~ `&quot;"/>`;
        text ~= "</PhysicalMaterial>";
        if (texture.length)
            text ~= format(`<TextureTransform scale="%s %s"/>`, number(across / textureSize), number(along / textureSize));
        return text ~ "</Appearance>";
    }
}

/// The contents of `terrain/<name>.json`. As a collider's resource it is a triangle mesh.
struct Terrain
{
    Heightfield field;
    TerrainMaterial material;
    /// The steepest ground that counts as walkable, in degrees.
    double walkableSlope = 45;
    /// The height setting that the heights were made for.
    double height = 1;
    /// The Designer's definition that generated the heights, if any.
    string definition;

    static Terrain parse(string text)
    {
        auto data = parseJSON(text);
        enforce(data.type == JSONType.object && "heightfield" in data, "Expected a terrain with a heightfield.");
        Terrain terrain;
        terrain.field = Heightfield.parse(data["heightfield"]);
        if (auto material = "material" in data)
            terrain.material = TerrainMaterial.parse(*material);
        if (auto slope = "walkableSlope" in data)
            terrain.walkableSlope = slope.get!double;
        if (auto height = "height" in data)
            terrain.height = height.get!double;
        if (auto definition = "definition" in data)
            terrain.definition = definition.str;
        terrain.validate();
        return terrain;
    }

    void validate() const
    {
        field.validate();
        material.validate();
        enforce(height > 0 && isFinite(height), "The height of a terrain must be a number above 0.");
        enforce(walkableSlope >= 0 && walkableSlope < 90, "The walkable slope must be from 0 to below 90 degrees.");
    }

    string json() const
    {
        validate();
        // 6 is the collider shape of a triangle mesh.
        return format("{\"shape\":6,\"walkableSlope\":%s,\"height\":%s,\"definition\":%s,\n\"material\":%s,\n\"heightfield\":%s}\n",
            number(walkableSlope), number(height), JSONValue(definition is null ? "" : definition).toString(), material.json(), field.json());
    }

    /// True where an actor can stand: the ground around a local point is no steeper than `walkableSlope`.
    bool walkable(const double[3] point, double reach = 0) const
    {
        foreach (offset; [[0, 0], [1, 0], [-1, 0], [0, 1], [0, -1]])
        {
            double[3] near = point;
            near[field.columnAxis] += offset[0] * reach;
            near[field.rowAxis] += offset[1] * reach;
            if (field.slopeAt(near) > walkableSlope)
                return false;
        }
        return true;
    }

    /// The scene that draws the terrain: Sulfur's elevation grid of the same heights, turned so that it rises along
    /// `up` and centered on the origin.
    string scene() const
    {
        import std.array : appender;
        validate();
        // A third of a turn around the diagonal moves every axis to the next one.
        string turn = field.up == 1 ? "0 1 0 0" : field.up == 2 ? "1 1 1 2.0943951023931953" : "1 1 1 -2.0943951023931953";
        auto text = appender!string;
        text ~= "<X3D profile=\"Immersive\" version=\"4.0\"><Scene>\n<Transform rotation=\"" ~ turn ~
            format("\"><Transform translation=\"%s 0 %s\"><Shape>", number(-field.width / 2), number(-field.depth / 2));
        text ~= material.appearance(field.width, field.depth);
        text ~= format("\n<ElevationGrid creaseAngle=\"3.2\" xDimension=\"%s\" zDimension=\"%s\" " ~
            "xSpacing=\"%s\" zSpacing=\"%s\" height=\"", field.columns, field.rows, number(field.spacing),
            number(field.spacing));
        foreach (index, height; field.heights)
        {
            if (index % field.columns == 0)
                text ~= "\n";
            text ~= number(height);
            text ~= " ";
        }
        text ~= "\"/></Shape></Transform></Transform>\n</Scene></X3D>\n";
        return text[];
    }
}

/// True when `name` can name a terrain: letters, digits, `-` and `_`.
bool validTerrainName(string name)
{
    import std.algorithm.searching : all;
    import std.ascii : isAlphaNum;
    return name.length > 0 && name.length <= 64 && name.all!(c => isAlphaNum(c) || c == '-' || c == '_');
}

unittest
{
    foreach (up; 0 .. 3)
    {
        auto field = Heightfield.flat(5, 4, 0.5, up);
        foreach (index, ref height; field.heights)
            height = (index * 7 % 5) * 0.25 - 0.3;
        Terrain terrain;
        terrain.field = field;
        terrain.material.texture = "grass.png";
        auto read = Terrain.parse(terrain.json());
        assert(read.json() == terrain.json() && read.scene() == terrain.scene());

        auto indices = field.indices();
        assert(indices.length == 6 * 4 * 3);
        for (size_t at; at < indices.length; at += 3)
        {
            double[3][3] corners;
            foreach (i, ref corner; corners)
                corner = field.vertex(indices[at + i] % 5, indices[at + i] / 5);
            double[3] first, second, middle;
            foreach (axis; 0 .. 3)
            {
                first[axis] = corners[1][axis] - corners[0][axis];
                second[axis] = corners[2][axis] - corners[0][axis];
                middle[axis] = (corners[0][axis] + corners[1][axis] + corners[2][axis]) / 3;
            }
            int a = (up + 1) % 3, b = (up + 2) % 3;
            assert(first[a] * second[b] - first[b] * second[a] > 0, "A triangle faces down.");
            double height, distance;
            assert(field.heightAt(middle, height) && abs(height - middle[up]) < 1e-9);
            double[3] above = middle, down = [0, 0, 0], hit;
            above[up] += 10;
            down[up] = -2;
            assert(field.raycast(above, down, hit, distance) && abs(hit[up] - middle[up]) < 1e-9 &&
                abs(distance - 5) < 1e-9);
        }
        double[3] outside = [9, 9, 9];
        double height;
        assert(!field.heightAt(outside, height) && field.slopeAt(outside) == 90);
    }
    auto ramp = Terrain(Heightfield.flat(3, 3, 2));
    foreach (row; 0 .. 3)
        foreach (column; 0 .. 3)
            ramp.field.heights[row * 3 + column] = column * 2;
    assert(abs(ramp.field.slopeAt([0.3, 0, 0.1]) - 45) < 1e-9);
    ramp.walkableSlope = 46;
    assert(ramp.walkable([0, 0, 0], 0.5) && !ramp.walkable([1.9, 0, 0], 0.5));
    ramp.walkableSlope = 44;
    assert(!ramp.walkable([0, 0, 0]));
    import std.exception : assertThrown;
    assertThrown(Heightfield.parse(parseJSON(`{"columns":2,"rows":2,"spacing":1,"heights":[0,0,0]}`)));
    assertThrown(Heightfield.parse(parseJSON(`{"columns":100000,"rows":100000,"spacing":1,"heights":[]}`)));
}
