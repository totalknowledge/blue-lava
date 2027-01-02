// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// Sculpting, importing and generating terrain heights for the Domain Modeler's Build tools.
module bluelava.designer.terrain;

public import bluelava.core.terrain;

import std.algorithm.comparison : clamp, max, min;
import std.conv : to;
import std.exception : enforce;
import std.format : format;
import std.math : abs, floor, isFinite, round, sqrt;

enum SculptMode { raise, lower, smooth, flatten }

/// One press, drag and release over a terrain. Each sample remembers the strongest touch of the brush, so the
/// result does not depend on how fast the pointer moved or how often it crossed a spot.
final class SculptStroke
{
    /// The heights as the stroke leaves them so far.
    Heightfield field;
    SculptMode mode;
    /// In local units.
    double radius, strength;
    double[3] cursor;
    /// The samples that differ from before the stroke, as a range of columns and rows. Empty until `changed`.
    int firstColumn, lastColumn = -1, firstRow, lastRow = -1;

    private const(double)[] before;
    private double[] smoothed;
    private double[] touch;
    private double level;
    private bool started;

    this(const Heightfield source, SculptMode mode, double radius, double strength)
    {
        enforce(radius > 0 && isFinite(radius), "The brush radius must be a number above 0.");
        enforce(strength > 0 && isFinite(strength), "The brush strength must be a number above 0.");
        field = source.dup;
        before = source.heights;
        this.mode = mode;
        this.radius = radius;
        this.strength = strength;
        touch = new double[before.length];
        touch[] = 0;
    }

    bool changed() const { return lastColumn >= firstColumn; }

    /// Moves the brush to a local point, touching everything on the way.
    void moveTo(const double[3] point)
    {
        if (!started)
        {
            started = true;
            cursor = point;
            if (mode == SculptMode.flatten)
                enforce(field.heightAt(point, level), "Start on the terrain to choose the height to flatten to.");
            if (mode == SculptMode.smooth)
                smoothed = blurred();
            dab(point);
            return;
        }
        double[3] from = cursor;
        double length = 0;
        foreach (axis; [field.columnAxis, field.rowAxis])
            length += (point[axis] - from[axis]) ^^ 2;
        int steps = cast(int) clamp(sqrt(length) / (radius / 4), 1.0, 4096.0);
        foreach (step; 1 .. steps + 1)
        {
            double[3] at;
            foreach (axis, ref value; at)
                value = from[axis] + (point[axis] - from[axis]) * step / steps;
            dab(at);
        }
        cursor = point;
    }

    private void dab(const double[3] point)
    {
        double u = (point[field.columnAxis] + field.width / 2) / field.spacing;
        double v = (point[field.rowAxis] + field.depth / 2) / field.spacing;
        double reach = radius / field.spacing;
        // Without any sample inside, a small brush still reaches the nearest one.
        reach = max(reach, 0.75);
        int left = cast(int) max(0.0, floor(u - reach)), right = cast(int) min(field.columns - 1.0, floor(u + reach) + 1);
        int top = cast(int) max(0.0, floor(v - reach)), bottom = cast(int) min(field.rows - 1.0, floor(v + reach) + 1);
        foreach (row; top .. bottom + 1)
            foreach (column; left .. right + 1)
            {
                double away = ((column - u) ^^ 2 + (row - v) ^^ 2) / (reach * reach);
                if (away >= 1)
                    continue;
                double weight = (1 - away) ^^ 2;
                size_t index = row * field.columns + column;
                if (weight <= touch[index])
                    continue;
                touch[index] = weight;
                double old = before[index], next;
                final switch (mode)
                {
                    case SculptMode.raise: next = old + strength * weight; break;
                    case SculptMode.lower: next = old - strength * weight; break;
                    case SculptMode.smooth: next = old + (smoothed[index] - old) * min(1.0, strength * weight); break;
                    case SculptMode.flatten: next = old + (level - old) * min(1.0, strength * weight * 2); break;
                }
                next = tidy(next);
                field.heights[index] = next;
                if (next == old)
                    continue;
                if (!changed())
                {
                    firstColumn = lastColumn = column;
                    firstRow = lastRow = row;
                }
                firstColumn = min(firstColumn, column);
                lastColumn = max(lastColumn, column);
                firstRow = min(firstRow, row);
                lastRow = max(lastRow, row);
            }
    }

    private double[] blurred() const
    {
        auto from = before.dup, to = new double[before.length];
        int columns = field.columns, rows = field.rows;
        foreach (pass; 0 .. 4)
        {
            foreach (row; 0 .. rows)
                foreach (column; 0 .. columns)
                {
                    double sum = 0;
                    int count;
                    foreach (y; max(0, row - 1) .. min(rows, row + 2))
                        foreach (x; max(0, column - 1) .. min(columns, column + 2))
                        {
                            sum += from[y * columns + x];
                            ++count;
                        }
                    to[row * columns + column] = sum / count;
                }
            auto swap = from;
            from = to;
            to = swap;
        }
        return from;
    }
}

/// Keeps heights short in the file.
private double tidy(double height)
{
    return clamp(round(height * 10_000) / 10_000, -1_000_000.0, 1_000_000.0);
}

enum terrainStyles = ["Hills", "Ridges", "Terraces"];

/// What the heights of a generated terrain follow.
struct TerrainRules
{
    /// An index of `terrainStyles`.
    int style;
    double height = 4, featureSize = 16;
    int detail = 4;
    /// Width of the border where the ground falls to 0, so that terrain meets flat floors.
    double edge = 0;
    ulong seed = 1;
}

/// Fills `field` from the rules. The same rules and size always give the same heights.
void generateTerrain(ref Heightfield field, TerrainRules rules)
{
    enforce(rules.featureSize > 0 && rules.detail >= 1 && rules.detail <= 8, "Invalid terrain rules.");
    foreach (row; 0 .. field.rows)
        foreach (column; 0 .. field.columns)
        {
            double x = column * field.spacing / rules.featureSize, y = row * field.spacing / rules.featureSize;
            double sum = 0, total = 0, weight = 1;
            foreach (octave; 0 .. rules.detail)
            {
                double value = noise(x, y, rules.seed * 1_000_003 + octave);
                if (rules.style == 1)
                    value = (1 - abs(2 * value - 1)) ^^ 2;
                sum += value * weight;
                total += weight;
                weight /= 2;
                x *= 2;
                y *= 2;
            }
            double height = sum / total;
            if (rules.style == 2)
            {
                double steps = height * 6, whole = floor(steps), part = steps - whole;
                part = clamp((part - 0.7) / 0.3, 0.0, 1.0);
                height = (whole + part * part * (3 - 2 * part)) / 6;
            }
            if (rules.edge > 0)
            {
                double inside = min(min(column, field.columns - 1 - column), min(row, field.rows - 1 - row)) *
                    field.spacing / rules.edge;
                inside = min(inside, 1.0);
                height *= inside * inside * (3 - 2 * inside);
            }
            field.heights[row * field.columns + column] = tidy(height * rules.height);
        }
}

/// Smooth noise from 0 to 1 with one value for each whole coordinate.
private double noise(double x, double y, ulong seed)
{
    double left = floor(x), top = floor(y);
    double u = x - left, v = y - top;
    u = u * u * u * (u * (u * 6 - 15) + 10);
    v = v * v * v * (v * (v * 6 - 15) + 10);
    double at(int i, int j)
    {
        ulong mixed = seed ^ ((cast(long) left + i) * 0x9E3779B97F4A7C15UL) ^ ((cast(long) top + j) * 0xC2B2AE3D27D4EB4FUL);
        return scramble(mixed) / 18446744073709551616.0;
    }
    double upper = at(0, 0) + (at(1, 0) - at(0, 0)) * u, lower = at(0, 1) + (at(1, 1) - at(0, 1)) * u;
    return upper + (lower - upper) * v;
}

ulong scramble(ulong value)
{
    value = (value ^ (value >> 30)) * 0xBF58476D1CE4E5B9UL;
    value = (value ^ (value >> 27)) * 0x94D049BB133111EBUL;
    return value ^ (value >> 31);
}

enum heightmapExtensions = [".png", ".r16", ".raw"];

/// Reads a heightmap: a PNG, whose brightness is the height, or a square file of 16-bit little-endian heights.
/// White becomes `height`. An image with more samples than a terrain holds is reduced to fit.
Heightfield importHeightmap(string path, double spacing, double height, int up)
{
    import std.file : getSize, read;
    import std.path : extension;
    import std.string : toLower;
    enforce(getSize(path) <= 256 * 1024 * 1024, "The heightmap is larger than 256 MiB.");
    auto data = cast(const(ubyte)[]) read(path);
    int width, rows;
    float[] values;
    if (extension(path).toLower == ".png")
        values = readPng(data, width, rows);
    else
    {
        enforce(data.length % 2 == 0 && data.length, "A raw heightmap holds 2 bytes for each height.");
        width = rows = cast(int) round(sqrt(data.length / 2.0));
        enforce(cast(size_t) width * rows * 2 == data.length, "A raw heightmap must be square.");
        values.length = data.length / 2;
        foreach (index, ref value; values)
            value = (data[index * 2] | data[index * 2 + 1] << 8) / 65535f;
    }
    enforce(width >= 2 && rows >= 2, "The heightmap needs at least 2 by 2 pixels.");
    // Keep the proportions when reducing.
    double reduce = max(1.0, (max(width, rows) - 1) / cast(double) (maxTerrainSide - 1));
    auto field = Heightfield.flat(max(2, cast(int) round((width - 1) / reduce) + 1),
        max(2, cast(int) round((rows - 1) / reduce) + 1), spacing, up);
    foreach (row; 0 .. field.rows)
        foreach (column; 0 .. field.columns)
        {
            double x = column * (width - 1.0) / (field.columns - 1), y = row * (rows - 1.0) / (field.rows - 1);
            int left = min(cast(int) x, width - 2), top = min(cast(int) y, rows - 2);
            double u = x - left, v = y - top;
            size_t at = cast(size_t) top * width + left;
            double value = (values[at] * (1 - u) + values[at + 1] * u) * (1 - v) +
                (values[at + width] * (1 - u) + values[at + width + 1] * u) * v;
            field.heights[row * field.columns + column] = tidy(value * height);
        }
    return field;
}

/// Brightness from 0 to 1 of a PNG with 8 or 16 bits for each channel. 16 bits keep the steps of a hillside small,
/// which a decoder for display would lose.
private float[] readPng(const(ubyte)[] data, out int width, out int height)
{
    import std.zlib : UnCompress;
    static immutable ubyte[8] signature = [137, 80, 78, 71, 13, 10, 26, 10];
    enforce(data.length > 33 && data[0 .. 8] == signature, "This is not a PNG image.");
    uint word(size_t at) { return data[at] << 24 | data[at + 1] << 16 | data[at + 2] << 8 | data[at + 3]; }
    int depth, kind;
    const(ubyte)[] packed;
    for (size_t at = 8; at + 12 <= data.length;)
    {
        size_t length = word(at);
        enforce(length <= data.length - at - 12, "The PNG image is cut short.");
        auto name = cast(const(char)[]) data[at + 4 .. at + 8];
        auto content = data[at + 8 .. at + 8 + length];
        if (name == "IHDR")
        {
            enforce(length == 13, "Invalid PNG header.");
            enforce(word(at + 8) <= 16_384 && word(at + 12) <= 16_384, "The heightmap is larger than 16384 pixels.");
            width = word(at + 8);
            height = word(at + 12);
            depth = content[8];
            kind = content[9];
            enforce((depth == 8 || depth == 16) && kind != 3 && content[12] == 0,
                "Save the heightmap as a PNG with 8 or 16 bits for each channel, without a palette or interlacing.");
        }
        else if (name == "IDAT")
            packed ~= content;
        else if (name == "IEND")
            break;
        at += length + 12;
    }
    enforce(width > 0 && height > 0 && packed.length, "The PNG image has no pixels.");
    int channels = kind == 0 ? 1 : kind == 4 ? 2 : kind == 2 ? 3 : 4;
    size_t pixel = channels * depth / 8, line = width * pixel;
    size_t expected = (line + 1) * height;
    ubyte[] raw;
    auto inflate = new UnCompress(cast(uint) min(expected, uint.max));
    for (size_t at; at < packed.length && raw.length <= expected; at += 65_536)
        raw ~= cast(const(ubyte)[]) inflate.uncompress(packed[at .. min($, at + 65_536)]);
    raw ~= cast(const(ubyte)[]) inflate.flush();
    enforce(raw.length == expected, "The PNG image is damaged.");
    auto result = new float[cast(size_t) width * height];
    auto above = new ubyte[line];
    foreach (row; 0 .. height)
    {
        auto now = raw[row * (line + 1) + 1 .. (row + 1) * (line + 1)];
        int filter = raw[row * (line + 1)];
        enforce(filter <= 4, "The PNG image is damaged.");
        foreach (index, ref value; now)
        {
            int a = index >= pixel ? now[index - pixel] : 0, b = above[index], c = index >= pixel ? above[index - pixel] : 0;
            int guess = a + b - c, da = abs(guess - a), db = abs(guess - b), dc = abs(guess - c);
            value += filter == 1 ? a : filter == 2 ? b : filter == 3 ? (a + b) / 2 :
                filter == 4 ? (da <= db && da <= dc ? a : db <= dc ? b : c) : 0;
        }
        foreach (column; 0 .. width)
        {
            float channel(int index)
            {
                size_t at = column * pixel + index * depth / 8;
                return depth == 8 ? now[at] / 255f : (now[at] << 8 | now[at + 1]) / 65535f;
            }
            result[cast(size_t) row * width + column] = channels < 3 ? channel(0) :
                0.2126f * channel(0) + 0.7152f * channel(1) + 0.0722f * channel(2);
        }
        above = now;
    }
    return result;
}

/// Writes the heights and the scene drawn from them.
void saveTerrain(string sourceRoot, string name, const Terrain terrain)
{
    import std.file : mkdirRecurse, write;
    import std.path : dirName;
    enforce(validTerrainName(name), "Use letters, digits, - or _ for the terrain's name.");
    string data = terrain.json(), scene = terrain.scene();
    foreach (pair; [[terrainFile(sourceRoot, name), data], [terrainSceneFile(sourceRoot, name), scene]])
    {
        mkdirRecurse(dirName(pair[0]));
        write(pair[0], pair[1]);
    }
}

string terrainFile(string sourceRoot, string name)
{
    import std.path : buildPath;
    return buildPath(sourceRoot, "terrain", name ~ ".json");
}

string terrainSceneFile(string sourceRoot, string name)
{
    import std.path : buildPath;
    return buildPath(sourceRoot, "scene", "terrain", name ~ ".x3d");
}

unittest
{
    import std.file : remove, tempDir, write;
    import std.path : buildPath;
    import std.uuid : randomUUID;
    import std.zlib : compress, crc32;
    import std.bitmanip : nativeToBigEndian;
    import std.exception : assertThrown;

    auto field = Heightfield.flat(33, 33, 0.5);
    TerrainRules rules;
    rules.edge = 3;
    foreach (style; 0 .. 3)
    {
        rules.style = style;
        generateTerrain(field, rules);
        auto again = Heightfield.flat(33, 33, 0.5);
        generateTerrain(again, rules);
        assert(again == field);
        double top = 0;
        foreach (column; 0 .. 33)
            assert(field.heights[column] == 0 && field.heights[32 * 33 + column] == 0);
        foreach (value; field.heights)
        {
            assert(value >= 0 && value <= rules.height);
            top = max(top, value);
        }
        assert(top > 1);
        rules.seed = 2;
        generateTerrain(again, rules);
        assert(again != field);
        rules.seed = 1;
    }

    // The same path gives the same ground, however many events it arrives in.
    auto fast = new SculptStroke(field, SculptMode.raise, 2, 1.5), slow = new SculptStroke(field, SculptMode.raise, 2, 1.5);
    fast.moveTo([-4, 0, 0]);
    fast.moveTo([4, 0, 0]);
    foreach (index; 0 .. 17)
        slow.moveTo([-4 + index * 0.5, 0, 0]);
    assert(fast.changed);
    foreach (index, value; fast.field.heights)
        assert(abs(value - slow.field.heights[index]) < 1e-3);
    size_t middle = 16 * 33 + 16;
    assert(abs(fast.field.heights[middle] - field.heights[middle] - 1.5) < 1e-3);
    assert(fast.field.heights[0] == field.heights[0]);

    double roughness(const Heightfield ground)
    {
        double sum = 0;
        foreach (row; 12 .. 20)
            foreach (column; 12 .. 20)
                sum += abs(2 * ground.heights[row * 33 + column] - ground.heights[row * 33 + column - 1] -
                    ground.heights[row * 33 + column + 1]);
        return sum;
    }
    auto smooth = new SculptStroke(field, SculptMode.smooth, 6, 1);
    smooth.moveTo([0, 0, 0]);
    assert(roughness(smooth.field) < roughness(field));
    auto flat = new SculptStroke(field, SculptMode.flatten, 4, 1);
    double level, height;
    flat.moveTo([0, 0, 0]);
    flat.moveTo([2, 0, 0]);
    assert(field.heightAt([0, 0, 0], level) && flat.field.heightAt([1, 0, 0.5], height) && abs(level - height) < 1e-3);

    auto path = buildPath(tempDir, randomUUID().to!string);
    scope (exit)
        foreach (suffix; [".png", ".r16"])
            remove(path ~ suffix);
    ubyte[] chunk(string name, const(ubyte)[] content)
    {
        auto body = cast(const(ubyte)[]) name ~ content;
        return nativeToBigEndian(cast(uint) content.length)[] ~ body ~ nativeToBigEndian(crc32(0, body))[];
    }
    // 16 bits, 3 by 2, with the second row stored as its difference from the first.
    ubyte[] header = [0, 0, 0, 3, 0, 0, 0, 2, 16, 0, 0, 0, 0];
    ubyte[] pixels = [0, 0, 0, 0x80, 0, 0xFF, 0xFF, 2, 0, 0, 0, 1, 0, 0];
    write(path ~ ".png", cast(ubyte[]) [137, 80, 78, 71, 13, 10, 26, 10] ~ chunk("IHDR", header) ~
        chunk("IDAT", cast(const(ubyte)[]) compress(pixels)) ~ chunk("IEND", null));
    auto picture = importHeightmap(path ~ ".png", 2, 10, 1);
    assert(picture.columns == 3 && picture.rows == 2 && picture.spacing == 2);
    assert(abs(picture.heights[1] - 5.0001) < 1e-3 && picture.heights[2] == 10 && picture.heights[5] == 10);
    assert(abs(picture.heights[4] - 5.002) < 2e-3);
    write(path ~ ".r16", cast(ubyte[]) [0, 0, 255, 255, 0, 0, 255, 255]);
    assert(importHeightmap(path ~ ".r16", 1, 3, 2).heights == [0.0, 3, 0, 3]);
    write(path ~ ".r16", cast(ubyte[]) [0, 0, 255, 255, 0, 0]);
    assertThrown(importHeightmap(path ~ ".r16", 1, 3, 2));
    write(path ~ ".png", "not an image, and long enough to look at properly");
    assertThrown(importHeightmap(path ~ ".png", 1, 3, 2));
}
