// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Domain Modeler's Build tools: what each of them does, and the saved definitions that generate walls, rooms,
/// buildings and terrain. A definition is a file of settings with a seed in `project/definitions/`, outside the content a
/// game ships. What it generates are ordinary entities, which carry a tag that says what to generate again.
module bluelava.designer.build;

import bluelava.core.terrain : TerrainMaterial;
import bluelava.designer.room : Point;
import bluelava.designer.terrain : scramble, TerrainRules, terrainStyles;
import bluelava.modules.physics.api : ColliderComponent, PhysicsShape;
import std.algorithm : canFind, max, min, startsWith;
import std.conv : to;
import std.exception : enforce;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.math : abs, atan2, cos, isFinite, PI, round, sin, sqrt;

enum BuildTool { pieces, wall, room, building, terrain }

immutable string[BuildTool.max + 1] buildToolNames = ["Pieces", "Wall", "Room", "Building", "Terrain"];

/// What a press in the viewport does, which M steps through. The first one adds, the last one removes.
immutable(string)[] buildModes(BuildTool tool)
{
    final switch (tool)
    {
        case BuildTool.pieces: return ["Paint", "Replace", "Erase"];
        case BuildTool.wall, BuildTool.room, BuildTool.building: return ["Place", "Generate again", "Erase"];
        case BuildTool.terrain: return ["Place", "Raise", "Lower", "Smooth", "Flatten", "Generate again", "Erase"];
    }
}

/// The terrain modes that sculpt, in the order of `SculptMode`.
bool sculpts(BuildTool tool, int mode)
{
    return tool == BuildTool.terrain && mode >= 1 && mode <= 4;
}

/// What the panel and the viewport agree on.
struct BuildState
{
    bool open;
    BuildTool tool;
    /// An index of `buildModes(tool)`.
    int mode;
    /// Of the sculpting brush.
    double radius = 3, strength = 1;
    /// The definition in use, for the viewport's caption.
    string definition;
    /// The size that placing keeps to, or 0.
    double cell = 0;
}

/// A number of a definition. `initial` has the value it starts with for a wall, room, building and terrain, or NaN
/// where it means nothing.
struct BuildField
{
    string key, label, help;
    double[4] initial;
    double least, most;
    bool whole;

    bool used(BuildTool tool) const
    {
        return tool != BuildTool.pieces && !(initial[tool - 1] != initial[tool - 1]);
    }
}

private enum none = double.nan;

immutable BuildField[] buildFields = [
    {"seed", "Seed", "The same seed and settings always generate the same result", [1, 1, 1, 1], 0, 999_999_999, true},
    {"cell", "Cell", "Length of one wall or floor piece", [2, 2, 2, none], 0.1, 1000},
    {"spacing", "Spacing", "Distance between two heights of the terrain", [none, none, none, 1], 0.001, 10_000},
    {"height", "Height", "Height of a wall or storey, or of the highest terrain", [3, 3, 3, 4], 0.01, 100_000},
    {"thickness", "Thickness", "Thickness of walls and floors", [0.2, 0.2, 0.2, none], 0.01, 100},
    {"storeys", "Storeys", "Floors of the building, joined by ramps", [none, none, 2, none], 1, 50, true},
    {"roomCells", "Room cells", "Least length of the building's inner rooms, in cells", [none, none, 3, none], 1, 100, true},
    {"doors", "Doors", "Doors in the wall, or doors to the outside", [0, 1, 1, none], 0, 1000, true},
    {"doorWidth", "Door width", "Width of a door opening", [1.2, 1.2, 1.2, none], 0.05, 1000},
    {"doorHeight", "Door height", "Height of a door opening, and of the top of a window", [2.2, 2.2, 2.2, none], 0.05, 1000},
    {"windows", "Windows %", "Share of the outer wall pieces that have a window", [0, 30, 40, none], 0, 100},
    {"feature", "Hill size", "Distance from one hill to the next", [none, none, none, 16], 0.01, 1_000_000},
    {"detail", "Detail", "1 for smooth hills, up to 8 for rough ground", [none, none, none, 4], 1, 8, true},
    {"edge", "Flat edge", "Width of the border that falls to height 0", [none, none, none, 0], 0, 1_000_000},
    {"slope", "Walk slope", "Steepest ground to walk on, in degrees", [none, none, none, 45], 0, 89},
];

/// Pieces whose mesh a definition can choose. Without one the tool makes a plain block of the right size.
immutable string[] buildParts = ["floor", "wall", "door", "window"];

struct BuildDefinition
{
    string name;
    BuildTool tool = BuildTool.room;
    double[string] numbers;
    string[string] meshes;
    /// A ceiling for a room, or a roof for a building.
    bool covered = true;
    /// An index of `terrainStyles`.
    int style;
    TerrainMaterial material;

    static BuildDefinition create(BuildTool tool, string name)
    {
        BuildDefinition made;
        made.tool = tool;
        made.name = name;
        foreach (field; buildFields)
            if (field.used(tool))
                made.numbers[field.key] = field.initial[tool - 1];
        if (tool != BuildTool.terrain)
            made.material.color = [0.72, 0.7, 0.66];
        made.covered = tool != BuildTool.room;
        return made;
    }

    double opIndex(string key) const { return numbers[key]; }

    void validate() const
    {
        import bluelava.core.terrain : validTerrainName;
        enforce(validTerrainName(name), "Name the definition with letters, digits, - or _.");
        enforce(tool != BuildTool.pieces, "Pieces have no definition.");
        foreach (field; buildFields)
        {
            if (!field.used(tool))
                continue;
            auto value = field.key in numbers;
            enforce(value && isFinite(*value) && *value >= field.least && *value <= field.most &&
                (!field.whole || round(*value) == *value), format("%s must be a %snumber from %s to %s.", field.label,
                    field.whole ? "whole " : "", field.least, field.most));
        }
        enforce(style >= 0 && style < terrainStyles.length, "Choose a terrain style.");
        foreach (part, scene; meshes)
            enforce(buildParts.canFind(part) && (!scene.length || scene.startsWith("content://@scene:")),
                "Choose meshes from the project's scene folder.");
        material.validate();
        if (tool != BuildTool.terrain)
            enforce(this["thickness"] < this["cell"] && this["thickness"] < this["height"],
                "Thickness must be less than the cell and the height.");
    }

    TerrainRules terrainRules() const
    {
        TerrainRules rules;
        rules.style = style;
        rules.height = this["height"];
        rules.featureSize = this["feature"];
        rules.detail = cast(int) this["detail"];
        rules.edge = this["edge"];
        rules.seed = cast(ulong) this["seed"];
        return rules;
    }

    string json() const
    {
        validate();
        JSONValue data, values = parseJSON("{}"), chosen = parseJSON("{}");
        foreach (field; buildFields)
            if (field.used(tool))
                values[field.key] = this[field.key];
        foreach (part, scene; meshes)
            if (scene.length)
                chosen[part] = scene;
        data["kind"] = tool.to!string;
        data["settings"] = values;
        data["meshes"] = chosen;
        data["covered"] = covered;
        data["style"] = terrainStyles[style];
        data["material"] = parseJSON(material.json());
        return data.toPrettyString() ~ "\n";
    }

    static BuildDefinition parse(string name, string text)
    {
        import std.algorithm : countUntil;
        auto data = parseJSON(text);
        enforce(data.type == JSONType.object, "Expected a definition.");
        auto made = create(data["kind"].str.to!BuildTool, name);
        // A setting this version adds keeps its usual value.
        foreach (key, value; data["settings"].object)
            if (key in made.numbers)
                made.numbers[key] = value.get!double;
        foreach (part, scene; data["meshes"].object)
            made.meshes[part] = scene.str;
        made.covered = data["covered"].boolean;
        made.style = cast(int) terrainStyles.countUntil(data["style"].str);
        made.material = TerrainMaterial.parse(data["material"]);
        made.validate();
        return made;
    }
}

/// Below `scene/` and `collision/`: the files that definitions generate. Not "build", which version control and tools
/// commonly leave out.
enum generatedFolder = "generated/";

string definitionFolder(string sourceRoot)
{
    import std.path : buildPath, dirName;
    return buildPath(dirName(sourceRoot), "definitions");
}

string definitionFile(string sourceRoot, string name)
{
    import std.path : buildPath;
    return buildPath(definitionFolder(sourceRoot), name ~ ".json");
}

/// The project's definitions by name. `problems` names the files that could not be read.
BuildDefinition[] readDefinitions(string sourceRoot, out string[] problems)
{
    import std.algorithm : sort;
    import std.file : dirEntries, exists, isDir, readText, SpanMode;
    import std.path : baseName, stripExtension;
    BuildDefinition[] found;
    auto folder = definitionFolder(sourceRoot);
    if (!sourceRoot.length || !exists(folder) || !isDir(folder))
        return null;
    foreach (entry; dirEntries(folder, "*.json", SpanMode.shallow))
    {
        auto name = stripExtension(baseName(entry.name));
        try
            found ~= BuildDefinition.parse(name, readText(entry.name));
        catch (Exception ex)
            problems ~= baseName(entry.name) ~ ": " ~ ex.msg;
    }
    found.sort!((a, b) => a.name < b.name);
    return found;
}

/// Where a definition was used: two corners on the floor, on a plane across `up`. The tag on each generated entity
/// holds all of it, so copies, undo and merges of a prefab need nothing else.
struct BuildArea
{
    string definition;
    int number;
    Point from = [0, 0, 0], to = [0, 0, 0];
    int up = 1;

    enum prefix = "build:";

    /// The start of the identifiers of its entities.
    string id() const { return "build-" ~ definition ~ "-" ~ number.to!string; }

    string tag() const
    {
        return format("%s%s#%s@%(%.9g,%);%(%.9g,%);%s", prefix, definition, number, from[], to[], up);
    }

    static bool parse(string tag, out BuildArea area)
    {
        import std.algorithm : findSplit, splitter;
        import std.array : array;
        if (!tag.startsWith(prefix))
            return false;
        try
        {
            auto name = tag[prefix.length .. $].findSplit("#"), number = name[2].findSplit("@");
            auto parts = number[2].splitter(';').array;
            if (parts.length != 3)
                return false;
            area.definition = name[0];
            area.number = number[0].to!int;
            foreach (index, ref corner; [&area.from, &area.to])
            {
                auto values = parts[index].splitter(',').array;
                if (values.length != 3)
                    return false;
                foreach (axis, value; values)
                    (*corner)[axis] = value.to!double;
            }
            area.up = parts[2].to!int;
            return area.up >= 0 && area.up <= 2;
        }
        catch (Exception)
            return false;
    }

    /// True when a point of the floor plane is inside, with a margin for walls.
    bool contains(const Point point, double margin) const
    {
        foreach (axis; 0 .. 3)
            if (axis != up && (point[axis] < min(from[axis], to[axis]) - margin ||
                point[axis] > max(from[axis], to[axis]) + margin))
                return false;
        return true;
    }
}

/// One generated entity.
struct BuildPiece
{
    /// What it is and where in the plan, so that it keeps its identifier when it is generated again.
    string slot;
    string part;
    Point position = [0, 0, 0];
    double[4] rotation = [0, 0, 0, 1];
}

enum maxBuildPieces = 4096;

/// The axis that walls run along without a turn: X, or Y when X is up. And the one across it.
int alongAxis(int up) { return up == 0 ? 1 : 0; }
int acrossAxis(int up) { return 3 - up - alongAxis(up); }

private struct Random
{
    ulong state;

    ulong next()
    {
        state += 0x9E3779B97F4A7C15UL;
        return scramble(state);
    }

    size_t below(size_t count) { return cast(size_t) (next() % count); }

    void shuffle(T)(T[] items)
    {
        foreach_reverse (index; 1 .. items.length)
        {
            size_t other = below(index + 1);
            auto kept = items[index];
            items[index] = items[other];
            items[other] = kept;
        }
    }
}

/// The plan and measures of one use of a definition.
struct BuildPlan
{
    BuildDefinition definition;
    BuildArea area;
    int columns, rows;
    BuildPiece[] pieces;

    private Point corner;
    private int u, v, up;
    private double cell, height, thickness;

    /// Cells that a ramp needs for one storey, and the free cells at both of its ends.
    private int rampCells() const
    {
        import std.math : ceil;
        // No steeper than 40 degrees.
        return max(1, cast(int) ceil((height + thickness) / 0.84 / cell - 1e-9));
    }

    static BuildPlan make(const BuildDefinition definition, BuildArea area)
    {
        definition.validate();
        BuildPlan plan;
        plan.definition = cast(BuildDefinition) definition;
        plan.area = area;
        plan.up = area.up;
        plan.u = alongAxis(area.up);
        plan.v = acrossAxis(area.up);
        plan.cell = definition["cell"];
        plan.height = definition["height"];
        plan.thickness = definition["thickness"];
        foreach (axis; 0 .. 3)
        {
            enforce(isFinite(area.from[axis]) && isFinite(area.to[axis]), "Choose an area in the viewport.");
            plan.corner[axis] = min(area.from[axis], area.to[axis]);
        }
        plan.corner[plan.up] = area.from[plan.up];
        double wide = abs(area.to[plan.u] - area.from[plan.u]) / plan.cell;
        double deep = abs(area.to[plan.v] - area.from[plan.v]) / plan.cell;
        enforce(wide <= maxBuildPieces && deep <= maxBuildPieces, "The area is too large for this cell size.");
        plan.columns = max(1, cast(int) round(wide));
        plan.rows = max(1, cast(int) round(deep));
        final switch (definition.tool)
        {
            case BuildTool.pieces, BuildTool.terrain: assert(0);
            case BuildTool.wall: plan.wall(wide >= deep); break;
            case BuildTool.room: plan.room(); break;
            case BuildTool.building: plan.building(); break;
        }
        enforce(plan.pieces.length <= maxBuildPieces,
            format("This would add %s pieces. Use a smaller area or larger cells to stay at %s.", plan.pieces.length,
                maxBuildPieces));
        return plan;
    }

    private Random random(ulong purpose) const
    {
        // Two rooms of one definition differ, and each stays the same when it is generated again.
        return Random(scramble(cast(ulong) definition["seed"] * 1_000_003 + area.number * 8191UL + purpose));
    }

    /// A point of the plan, in cells, and a height above the floor.
    private Point at(double column, double row, double above) const
    {
        Point point;
        point[u] = corner[u] + column * cell;
        point[v] = corner[v] + row * cell;
        point[up] = corner[up] + above;
        return point;
    }

    private double[4] quarterTurn() const
    {
        double[4] q = [0, 0, 0, sqrt(0.5)];
        q[up] = sqrt(0.5);
        return q;
    }

    private void add(string slot, string part, Point position, double[4] rotation = [0, 0, 0, 1])
    {
        enforce(pieces.length < 200_000, "The area is too large for this cell size.");
        pieces ~= BuildPiece(slot, part, position, rotation);
    }

    /// A side of a cell: the one before column or row `index`, along the rows when `turned`.
    private struct Edge
    {
        int column, row;
        bool turned;
    }

    private void addWall(int storey, Edge edge, string part)
    {
        double middle = storey * (height + thickness) + height / 2;
        auto slot = format("s%s-%s-%s-%s", storey, edge.turned ? "v" : "u", edge.column, edge.row);
        if (edge.turned)
            add(slot, part, at(edge.column, edge.row + 0.5, middle), quarterTurn());
        else
            add(slot, part, at(edge.column + 0.5, edge.row, middle));
    }

    /// Adds a run of wall pieces with the definition's doors and windows among them.
    private void addOuterWalls(int storey, Edge[] edges, long doors, bool delegate(Edge) blocked)
    {
        auto pick = random(100 + storey);
        size_t[] order;
        foreach (index, edge; edges)
            if (blocked is null || !blocked(edge))
                order ~= index;
        pick.shuffle(order);
        string[size_t] parts;
        foreach (index; order[0 .. cast(size_t) min(doors, cast(long) order.length)])
            parts[index] = "door";
        foreach (index, edge; edges)
        {
            bool window = pick.below(10_000) < definition["windows"] * 100;
            auto chosen = index in parts;
            addWall(storey, edge, chosen ? *chosen : window ? "window" : "wall");
        }
    }

    private void wall(bool along)
    {
        Edge[] edges;
        foreach (index; 0 .. along ? columns : rows)
            edges ~= along ? Edge(index, 0, false) : Edge(0, index, true);
        addOuterWalls(0, edges, cast(long) definition["doors"], null);
    }

    private Edge[] outline() const
    {
        Edge[] edges;
        foreach (column; 0 .. columns)
            edges ~= [Edge(column, 0, false), Edge(column, rows, false)];
        foreach (row; 0 .. rows)
            edges ~= [Edge(0, row, true), Edge(columns, row, true)];
        return edges;
    }

    private void corners(int storey)
    {
        foreach (index, place; [[0, 0], [columns, 0], [0, rows], [columns, rows]])
            add(format("s%s-post-%s", storey, index), "post",
                at(place[0], place[1], storey * (height + thickness) + height / 2));
    }

    private void floorAt(int storey, bool delegate(int, int) open = null)
    {
        foreach (row; 0 .. rows)
            foreach (column; 0 .. columns)
                if (open is null || !open(column, row))
                    add(format("s%s-floor-%s-%s", storey, column, row), "floor",
                        at(column + 0.5, row + 0.5, storey * (height + thickness) - thickness / 2));
    }

    private void room()
    {
        floorAt(0);
        addOuterWalls(0, outline(), cast(long) definition["doors"], null);
        corners(0);
        if (definition.covered)
            floorAt(1);
    }

    private void building()
    {
        int storeys = cast(int) definition["storeys"];
        enforce(cast(double) storeys * columns * rows <= maxBuildPieces,
            "This building has too many pieces. Use a smaller area, fewer storeys or larger cells.");
        int ramp = storeys > 1 ? rampCells() : 0;
        bool turned = rows > columns;
        int length = turned ? rows : columns, width = turned ? columns : rows;
        enforce(!ramp || (length >= ramp + 2 && width >= 2), format(
            "A ramp between storeys needs %s by 2 cells, and this area has %s by %s. Use a larger area, a lower height " ~
            "or 1 storey.", ramp + 2, length, width));
        // Every ramp has the same place in its storey, so there is a whole storey of space above it.
        bool rampAt(int column, int row)
        {
            int distance = turned ? row : column, side = turned ? column : row;
            return ramp && side == 0 && distance >= 1 && distance <= ramp;
        }
        bool landing(int column, int row)
        {
            int distance = turned ? row : column, side = turned ? column : row;
            return ramp && side == 0 && distance <= ramp + 1;
        }
        foreach (storey; 0 .. storeys)
        {
            floorAt(storey, storey ? (int column, int row) => rampAt(column, row) : null);
            addOuterWalls(storey, outline(), storey ? 0 : cast(long) definition["doors"], (Edge edge) {
                int column = min(edge.column, columns - 1), row = min(edge.row, rows - 1);
                return rampAt(column, row);
            });
            corners(storey);
            innerWalls(storey, &rampAt, &landing);
            if (ramp && storey + 1 < storeys)
            {
                double rise = height + thickness, run = ramp * cell, angle = atan2(rise, run);
                // The top of the slab leads from one floor to the next.
                double drop = thickness / 2;
                double middle = 1 + ramp / 2.0 + sin(angle) * drop / cell;
                double above = storey * rise + rise / 2 - cos(angle) * drop;
                int axis = turned ? v : u, hinge = 3 - axis - up;
                double[4] q = [0, 0, 0, cos(angle / 2)];
                q[hinge] = ((hinge + 1) % 3 == axis ? 1 : -1) * sin(angle / 2);
                add(format("s%s-ramp", storey), turned ? "ramp-across" : "ramp",
                    turned ? at(0.5, middle, above) : at(middle, 0.5, above), q);
            }
        }
        if (definition.covered)
            floorAt(storeys);
    }

    /// Divides a storey into rooms, and opens one door wherever two parts of it are not joined yet, so that every
    /// room can be reached.
    private void innerWalls(int storey, bool delegate(int, int) ramp, bool delegate(int, int) landing)
    {
        auto pick = random(200 + storey);
        int least = cast(int) definition["roomCells"];
        Edge[] walls;
        void split(int left, int top, int wide, int deep)
        {
            bool canColumn = wide >= 2 * least, canRow = deep >= 2 * least;
            if (!canColumn && !canRow)
                return;
            bool column = canColumn && (!canRow || (wide != deep ? wide > deep : pick.below(2) == 0));
            int place = least + cast(int) pick.below((column ? wide : deep) - 2 * least + 1);
            if (column)
            {
                foreach (row; top .. top + deep)
                    walls ~= Edge(left + place, row, true);
                split(left, top, place, deep);
                split(left + place, top, wide - place, deep);
            }
            else
            {
                foreach (index; left .. left + wide)
                    walls ~= Edge(index, top + place, false);
                split(left, top, wide, place);
                split(left, top + place, wide, deep - place);
            }
        }
        split(0, 0, columns, rows);

        size_t cellOf(int column, int row) { return cast(size_t) row * columns + column; }
        auto group = new size_t[cast(size_t) columns * rows];
        foreach (index, ref value; group)
            value = index;
        size_t root(size_t index)
        {
            while (group[index] != index)
                index = group[index] = group[group[index]];
            return index;
        }
        bool[Edge] closed;
        Edge[] kept;
        foreach (wall; walls)
        {
            int column = wall.turned ? wall.column - 1 : wall.column, row = wall.turned ? wall.row : wall.row - 1;
            if (landing(column, row) && landing(wall.column, wall.row))
                continue;
            closed[wall] = true;
            kept ~= wall;
        }
        foreach (row; 0 .. rows)
            foreach (column; 0 .. columns)
            {
                if (ramp(column, row))
                    continue;
                if (column + 1 < columns && !ramp(column + 1, row) && Edge(column + 1, row, true) !in closed)
                    group[root(cellOf(column, row))] = root(cellOf(column + 1, row));
                if (row + 1 < rows && !ramp(column, row + 1) && Edge(column, row + 1, false) !in closed)
                    group[root(cellOf(column, row))] = root(cellOf(column, row + 1));
            }
        auto order = kept.dup;
        pick.shuffle(order);
        bool[Edge] doors;
        foreach (wall; order)
        {
            int column = wall.turned ? wall.column - 1 : wall.column, row = wall.turned ? wall.row : wall.row - 1;
            if (ramp(column, row) || ramp(wall.column, wall.row))
                continue;
            auto first = root(cellOf(column, row)), second = root(cellOf(wall.column, wall.row));
            if (first == second)
                continue;
            group[first] = second;
            doors[wall] = true;
        }
        foreach (wall; kept)
            addWall(storey, wall, wall in doors ? "door" : "wall");
    }
}

/// A box of a generated piece, around the piece's own center.
struct BuildBox
{
    Point center = [0, 0, 0], size = [1, 1, 1];
}

/// The boxes that make up a part of a definition, which are also its collision.
BuildBox[] partBoxes(const BuildDefinition definition, string part, int up)
{
    int u = alongAxis(up), v = acrossAxis(up);
    double cell = definition["cell"], height = definition["height"], thickness = definition["thickness"];
    BuildBox box(double along, double above, double length, double tall, double deep)
    {
        BuildBox made;
        made.center[u] = along;
        made.center[up] = above;
        made.size[u] = length;
        made.size[up] = tall;
        made.size[v] = deep;
        return made;
    }
    if (part == "floor")
        return [box(0, 0, cell, thickness, cell)];
    if (part == "post")
        return [box(0, 0, thickness, height, thickness)];
    if (part.startsWith("ramp"))
    {
        import std.math : ceil;
        double run = max(1, cast(int) ceil((height + thickness) / 0.84 / cell - 1e-9)) * cell;
        double length = sqrt(run * run + (height + thickness) ^^ 2);
        return [part == "ramp" ? box(0, 0, length, thickness, cell) : box(0, 0, cell, thickness, length)];
    }
    if (part == "wall")
        return [box(0, 0, cell, height, thickness)];
    // Leave some wall beside and above every opening.
    double wide = min(part == "window" ? cell * 0.6 : definition["doorWidth"], cell * 0.9);
    double top = min(definition["doorHeight"], height * 0.95), bottom = part == "window" ? top * 0.45 : 0;
    double side = (cell - wide) / 2;
    auto boxes = [
        box(-(wide + side) / 2, 0, side, height, thickness),
        box((wide + side) / 2, 0, side, height, thickness),
        box(0, (height / 2 + (top - height / 2)) / 2, wide, height - top, thickness),
    ];
    if (bottom > 0)
        boxes ~= box(0, bottom / 2 - height / 2, wide, bottom, thickness);
    return boxes;
}

/// The size of a box around all of `boxes`, which are around the piece's center.
Point partSize(const BuildBox[] boxes)
{
    Point size = [0, 0, 0];
    foreach (box; boxes)
        foreach (axis, ref value; size)
            value = max(value, 2 * abs(box.center[axis]) + box.size[axis]);
    return size;
}

string boxesScene(const BuildBox[] boxes, const TerrainMaterial material)
{
    string text = "<X3D profile=\"Immersive\" version=\"4.0\"><Scene>\n";
    foreach (box; boxes)
    {
        double across = max(box.size[0], box.size[2]);
        text ~= format("<Transform translation=\"%(%.9g %)\"><Shape>%s<Box size=\"%(%.9g %)\"/></Shape></Transform>\n",
            box.center[], material.appearance(across, max(box.size[1], min(box.size[0], box.size[2]))), box.size[]);
    }
    return text ~ "</Scene></X3D>\n";
}

/// A collision resource of several boxes.
string boxesCollision(const BuildBox[] boxes)
{
    string text = "{\"shapes\":[\n";
    foreach (index, box; boxes)
        text ~= format("{\"shape\":%s,\"halfX\":%.9g,\"halfY\":%.9g,\"halfZ\":%.9g,\"x\":%.9g,\"y\":%.9g,\"z\":%.9g}%s\n",
            cast(int) PhysicsShape.box, box.size[0] / 2, box.size[1] / 2, box.size[2] / 2, box.center[0], box.center[1],
            box.center[2], index + 1 < boxes.length ? "," : "");
    return text ~ "]}\n";
}

/// The mesh and the collider of a part.
struct BuildPart
{
    string scene;
    ColliderComponent collider;
}

/// The parts a definition uses, and the text of the files they need below the game's source folder. `sizes` has the
/// dimensions of project meshes that `room-kit.json` gives.
BuildPart[string] buildPartsOf(const BuildDefinition definition, const(string)[] used, int up, const Point[string] sizes,
    out string[string] files)
{
    BuildPart[string] parts;
    foreach (name; used)
    {
        auto boxes = partBoxes(definition, name, up);
        // The axes change the shape of a part, so a project with more than one of them needs both.
        string stem = generatedFolder ~ definition.name ~ "/" ~ name ~ (up == 1 ? "" : ["-x", "", "-z"][up]);
        BuildPart part;
        auto chosen = name in definition.meshes;
        if (chosen && chosen.length)
            part.scene = *chosen;
        else
        {
            part.scene = "content://@scene:" ~ stem ~ ".x3d";
            files["scene/" ~ stem ~ ".x3d"] = boxesScene(boxes, definition.material);
        }
        Point size = partSize(boxes);
        if (boxes.length == 1 && chosen && chosen.length)
            if (auto known = *chosen in sizes)
                size = *known;
        part.collider.shape = PhysicsShape.box;
        part.collider.halfX = size[0] / 2;
        part.collider.halfY = size[1] / 2;
        part.collider.halfZ = size[2] / 2;
        if (boxes.length > 1)
        {
            // The resource has the real shape. The half sizes above tell the brush how large the piece is.
            part.collider.resource = "content://@collision:" ~ stem ~ ".json";
            files["collision/" ~ stem ~ ".json"] = boxesCollision(boxes);
        }
        parts[name] = part;
    }
    return parts;
}

/// The names of the parts in a plan.
string[] usedParts(const BuildPiece[] pieces)
{
    string[] used;
    foreach (piece; pieces)
        if (!used.canFind(piece.part))
            used ~= piece.part;
    return used;
}

unittest
{
    import std.algorithm : count, filter, map, sort, uniq;
    import std.array : array;

    foreach (tool; [BuildTool.wall, BuildTool.room, BuildTool.building, BuildTool.terrain])
    {
        auto definition = BuildDefinition.create(tool, "sample");
        definition.material.texture = "brick.png";
        auto read = BuildDefinition.parse("sample", definition.json());
        assert(read == definition && read.json() == definition.json());
    }
    BuildArea area = BuildArea("sample", 3, [-4, 1.5, 2], [4, 1.5, 8], 1), again;
    assert(BuildArea.parse(area.tag, again) && again == area);
    assert(!BuildArea.parse("room-kit", again) && !BuildArea.parse("build:x#1@1,2;3", again));

    auto room = BuildDefinition.create(BuildTool.room, "sample");
    room.numbers["doors"] = 2;
    auto plan = BuildPlan.make(room, area);
    assert(plan.columns == 4 && plan.rows == 3);
    assert(plan.pieces.count!(p => p.part == "floor") == 12 && plan.pieces.count!(p => p.part == "door") == 2);
    assert(plan.pieces.filter!(p => p.slot.startsWith("s0-u") || p.slot.startsWith("s0-v")).count == 14);
    assert(plan.pieces.map!(p => p.slot).array.sort.uniq.count == plan.pieces.length);
    assert(BuildPlan.make(room, area).pieces == plan.pieces);
    room.covered = true;
    assert(BuildPlan.make(room, area).pieces.count!(p => p.part == "floor") == 24);
    // Dragging from any corner gives the same room.
    BuildArea other = area;
    other.from = [4, 1.5, 8];
    other.to = [-4, 1.5, 2];
    room.covered = false;
    assert(BuildPlan.make(room, other).pieces == plan.pieces);

    import std.exception : assertThrown;
    auto building = BuildDefinition.create(BuildTool.building, "sample");
    area.to[0] = 2;
    assertThrown(BuildPlan.make(building, area));
    foreach (up; 0 .. 3)
        foreach (seed; 1 .. 40)
        {
            building.numbers["seed"] = seed;
            building.numbers["storeys"] = 3;
            building.numbers["roomCells"] = 1 + seed % 3;
            BuildArea lot = BuildArea("sample", 1, [0, 0, 0], [0, 0, 0], up);
            lot.to[alongAxis(up)] = seed % 2 ? 16 : 8;
            lot.to[acrossAxis(up)] = seed % 2 ? 8 : 18;
            auto made = BuildPlan.make(building, lot);
            assert(made.pieces.map!(p => p.slot).array.sort.uniq.count == made.pieces.length);
            checkReachable(made);
        }
}

/// Walks through the plan the way a player would: across floors, through doors and up ramps.
version (unittest) private void checkReachable(const BuildPlan plan)
{
    bool[string] floors;
    string[string] walls;
    int ramps;
    foreach (piece; plan.pieces)
    {
        if (piece.part == "floor")
            floors[piece.slot] = true;
        else if (piece.part.startsWith("ramp"))
            ++ramps;
        else
            walls[piece.slot] = piece.part;
    }
    assert(ramps == 2);
    bool turned = plan.rows > plan.columns;
    int ramp = plan.rampCells();
    bool onRamp(int column, int row)
    {
        int distance = turned ? row : column, side = turned ? column : row;
        return side == 0 && distance >= 1 && distance <= ramp;
    }
    bool[int[3]] seen;
    int[3][] open = [[0, 0, 0]];
    seen[[0, 0, 0]] = true;
    void visit(int storey, int column, int row)
    {
        int[3] place = [storey, column, row];
        if (column < 0 || row < 0 || column >= plan.columns || row >= plan.rows || place in seen || onRamp(column, row) ||
            format("s%s-floor-%s-%s", storey, column, row) !in floors)
            return;
        seen[place] = true;
        open ~= place;
    }
    bool passes(string slot) { auto wall = slot in walls; return wall is null || *wall == "door"; }
    while (open.length)
    {
        auto p = open[$ - 1];
        open = open[0 .. $ - 1];
        int s = p[0], c = p[1], r = p[2];
        if (passes(format("s%s-v-%s-%s", s, c + 1, r))) visit(s, c + 1, r);
        if (passes(format("s%s-v-%s-%s", s, c, r))) visit(s, c - 1, r);
        if (passes(format("s%s-u-%s-%s", s, c, r + 1))) visit(s, c, r + 1);
        if (passes(format("s%s-u-%s-%s", s, c, r))) visit(s, c, r - 1);
        if (s + 1 < 3 && c == 0 && r == 0)
            visit(s + 1, turned ? 0 : ramp + 1, turned ? ramp + 1 : 0);
    }
    size_t cells = plan.columns * plan.rows - ramp;
    assert(seen.length == 3 * cells, format("Reached %s of %s cells.", seen.length, 3 * cells));
}
