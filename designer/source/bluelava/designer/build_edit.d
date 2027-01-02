// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// What the Build tools write to a project. Every function here changes all of its files or none of them, and returns
/// what they were, so that each use of a tool is one step to undo.
module bluelava.designer.build_edit;

import bluelava.core.navigation : navigationType;
import bluelava.core.terrain;
import bluelava.designer.build;
import bluelava.designer.edit_history : FileState;
import bluelava.designer.modeling : SnapSettings;
import bluelava.designer.projects;
import bluelava.designer.room : Point;
import bluelava.designer.terrain;
import bluelava.modules.physics.api : ColliderComponent, PhysicsMotion, PhysicsShape;
import std.algorithm : canFind, startsWith;
import std.conv : to;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, readText, remove, write;
import std.json : JSONOptions, JSONType, JSONValue, parseJSON;
import std.math : abs, round;
import std.path : buildPath, dirName;

/// Where new things go.
struct BuildTarget
{
    string prefab;
    /// The entity whose scene they join.
    string host;
    int up = 1;
}

/// The viewport's side of the Build tools.
interface BuildPainter
{
    BuildState buildState();
    /// Shows `state`. False when the viewport cannot build now, and then it has said why.
    bool build(BuildState state);
}

/// What the viewport asks the editor to do for the Build tools. Points are in the scene, and areas and surfaces are
/// ones that `buildAreas` and `buildTerrains` returned.
interface BuildEditor
{
    void openBuild();
    /// The viewport's keys changed something in the panel.
    void buildChanged(BuildState state);
    void buildSnapping(SnapSettings settings);
    void nextDefinition();
    /// What placing here would add. Throws with the reason when it cannot.
    BuildPlan buildPreview(Point from, Point to);
    void placeBuild(Point from, Point to);
    BuiltArea[] buildAreas();
    TerrainSurface[] buildTerrains();
    /// Generates again or erases, as the mode says.
    void pickBuild(BuiltArea area);
    void pickTerrain(TerrainSurface surface);
    void sculptTerrain(TerrainSurface surface, string label);
}

/// A finished change.
struct BuildChange
{
    FileState[] before;
    /// Resources to read again.
    string[] resources;
    string prefab, localId;
    string message;
}

/// Files of one change. They go back to what they were if it fails.
private final class Files
{
    BuildChange change;

    void keep(string path)
    {
        foreach (state; change.before)
            if (state.path == path)
                return;
        auto state = FileState.capture(path);
        enforce(state.exists || !exists(path), "Cannot read " ~ path ~ ".");
        change.before ~= state;
    }

    void put(string path, string text)
    {
        keep(path);
        mkdirRecurse(dirName(path));
        write(path, text);
    }

    void drop(string path)
    {
        keep(path);
        if (exists(path))
            remove(path);
    }

    static BuildChange run(void delegate(Files) edit)
    {
        auto files = new Files;
        try
            edit(files);
        catch (Exception ex)
        {
            string problem, all = ex.msg;
            foreach_reverse (state; files.change.before)
                if (!state.restore(problem))
                    all ~= " " ~ problem;
            throw new Exception(all);
        }
        return files.change;
    }
}

private enum string terrainScenePrefix = "content://@scene:terrain/";

/// A terrain that an entity shows.
struct TerrainSurface
{
    /// The entity's row of the composition.
    size_t row;
    string name;
    Terrain terrain;
}

/// The name of the terrain that the entity at `row` shows, or null.
string terrainName(const ProjectComposition composition, size_t row)
{
    import std.string : endsWith;
    size_t mount;
    if (row >= composition.nodes.length || !entityComponent(composition, row, sceneMountComponentType, mount))
        return null;
    auto properties = composition.nodes[mount].properties;
    auto scene = properties.type == JSONType.object ? "scene" in properties : null;
    if (scene is null || scene.type != JSONType.string || !scene.str.startsWith(terrainScenePrefix) ||
        !scene.str.endsWith(".x3d"))
        return null;
    auto name = scene.str[terrainScenePrefix.length .. $ - 4];
    return validTerrainName(name) && exists(terrainFile(composition.sourceRoot, name)) ? name : null;
}

/// The rows of the entities that show a terrain, in domain `domain` or in all of them.
size_t[] terrainRows(const ProjectComposition composition, size_t domain = size_t.max)
{
    size_t[] rows;
    foreach (row, node; composition.nodes)
    {
        if (node.kind != CompositionNodeKind.component || node.name != sceneMountComponentType ||
            (domain != size_t.max && compositionDomain(composition, row) != domain))
            continue;
        if (terrainName(composition, node.parent).length)
            rows ~= node.parent;
    }
    return rows;
}

private string[] prefabPaths(const ProjectComposition composition)
{
    string[] paths;
    foreach (node; composition.nodes)
        if (node.kind == CompositionNodeKind.prefab && node.prefabPath.length && !paths.canFind(node.prefabPath))
            paths ~= node.prefabPath;
    return paths;
}

private void saveDefinition(Files files, const ProjectComposition composition, const BuildDefinition definition)
{
    files.put(definitionFile(composition.sourceRoot, definition.name), definition.json());
}

private void addPhysics(Files files, const ProjectComposition composition)
{
    string error;
    files.keep(composition.manifestPath);
    enforce(enableManifestPhysics(composition.manifestPath, error), error);
}

/// Saves a definition without using it.
BuildChange storeDefinition(const ProjectComposition composition, const BuildDefinition definition)
{
    return Files.run((files) {
        saveDefinition(files, composition, definition);
        files.change.message = "Saved the definition " ~ definition.name ~ ".";
    });
}

/// Writes the pieces of one plan, and the meshes and colliders that they use.
private size_t writePlan(Files files, const ProjectComposition composition, const BuildPlan plan, string prefab,
    string host, string oldTag, const Point[string] sizes)
{
    string[string] texts;
    auto parts = buildPartsOf(plan.definition, usedParts(plan.pieces), plan.area.up, sizes, texts);
    foreach (relative, text; texts)
    {
        files.put(buildPath(composition.sourceRoot, relative), text);
        files.change.resources ~= relative.startsWith("scene/") ? "content://@scene:" ~ relative["scene/".length .. $] :
            "content://@collision:" ~ relative["collision/".length .. $];
    }
    PlacedPiece[] pieces;
    foreach (piece; plan.pieces)
    {
        PlacedPiece placed;
        placed.localId = plan.area.id ~ "-" ~ piece.slot;
        placed.name = plan.definition.name ~ " " ~ plan.area.number.to!string ~ " " ~ piece.slot;
        placed.scene = parts[piece.part].scene;
        placed.position = piece.position;
        placed.rotation = piece.rotation;
        placed.collider = parts[piece.part].collider;
        pieces ~= placed;
    }
    files.keep(prefab);
    string error;
    auto tag = plan.area.tag;
    enforce(placePieces(prefab, host, oldTag.length ? oldTag : tag, tag, pieces, error), error);
    return pieces.length;
}

/// The number that the next use of a definition gets.
int nextBuildNumber(const ProjectComposition composition, string definition)
{
    int number = 1;
    foreach (path; prefabPaths(composition))
        foreach (built; builtEntities(path))
        {
            BuildArea other;
            if (BuildArea.parse(built.tag, other) && other.definition == definition && other.number >= number)
                number = other.number + 1;
        }
    return number;
}

/// Generates a wall, a room or a building between two points.
BuildChange placeBuild(const ProjectComposition composition, BuildTarget target, const BuildDefinition definition,
    Point from, Point to, const Point[string] sizes)
{
    return Files.run((files) {
        auto area = BuildArea(definition.name, nextBuildNumber(composition, definition.name), from, to, target.up);
        auto plan = BuildPlan.make(definition, area);
        saveDefinition(files, composition, definition);
        auto count = writePlan(files, composition, plan, target.prefab, target.host, null, sizes);
        addPhysics(files, composition);
        files.change.prefab = target.prefab;
        files.change.message = "Placed " ~ definition.name ~ " " ~ area.number.to!string ~ " with " ~ count.to!string ~
            " pieces.";
    });
}

/// One use of a definition in a prefab.
struct BuiltArea
{
    string prefab, host, tag;
    /// Where it is now.
    BuildArea area;
}

/// Every use of definitions in the project's prefabs. One that was moved as a whole is where it was moved to.
BuiltArea[] builtAreas(const ProjectComposition composition)
{
    BuiltArea[] found;
    foreach (path; prefabPaths(composition))
    {
        size_t[string] known;
        Point[string] moved;
        bool[string] scattered;
        foreach (built; builtEntities(path))
        {
            Point offset;
            offset[] = built.position[] - built.builtAt[];
            if (built.tag !in known)
            {
                BuiltArea area;
                if (!BuildArea.parse(built.tag, area.area))
                    continue;
                area.prefab = path;
                area.host = built.host;
                area.tag = built.tag;
                known[built.tag] = found.length;
                moved[built.tag] = offset;
                found ~= area;
                continue;
            }
            foreach (axis; 0 .. 3)
                if (abs(offset[axis] - moved[built.tag][axis]) > 1e-6)
                    scattered[built.tag] = true;
        }
        foreach (tag, index; known)
        {
            if (tag in scattered)
                continue;
            found[index].area.from[] += moved[tag][];
            found[index].area.to[] += moved[tag][];
        }
    }
    return found;
}

/// Generates all uses of a definition again, or the one tagged `only`.
BuildChange regenerateBuild(const ProjectComposition composition, const BuildDefinition definition,
    const Point[string] sizes, string only = null)
{
    return Files.run((files) {
        size_t uses, count;
        foreach (built; builtAreas(composition))
        {
            if (built.area.definition != definition.name || (only.length && built.tag != only))
                continue;
            count += writePlan(files, composition, BuildPlan.make(definition, built.area), built.prefab, built.host,
                built.tag, sizes);
            ++uses;
            if (!files.change.prefab.length)
                files.change.prefab = built.prefab;
        }
        saveDefinition(files, composition, definition);
        if (uses)
            addPhysics(files, composition);
        files.change.message = !uses ? "Saved " ~ definition.name ~ ". Nothing uses it yet." :
            "Generated " ~ definition.name ~ " again in " ~ uses.to!string ~ (uses == 1 ? " place" : " places") ~ ", " ~
            count.to!string ~ " pieces.";
    });
}

BuildChange eraseBuild(const ProjectComposition composition, BuiltArea built)
{
    return Files.run((files) {
        string error;
        files.keep(built.prefab);
        enforce(placePieces(built.prefab, built.host, built.tag, built.tag, null, error), error);
        files.change.prefab = built.prefab;
        files.change.message = "Erased " ~ built.area.definition ~ " " ~ built.area.number.to!string ~ ".";
    });
}

private void writeTerrain(Files files, const ProjectComposition composition, string name, const Terrain terrain)
{
    // Both texts come from the same heights, so what is drawn is what is walked on.
    files.put(terrainFile(composition.sourceRoot, name), terrain.json());
    files.put(terrainSceneFile(composition.sourceRoot, name), terrain.scene());
    files.change.resources ~= [terrainResourcePrefix ~ name ~ ".json", terrainScenePrefix ~ name ~ ".x3d"];
}

/// Marks the navigation painted on a terrain as out of date, which Designer and the cook then say.
private size_t markNavigation(Files files, const ProjectComposition composition, string name)
{
    size_t marked;
    foreach (row; terrainRows(composition))
    {
        size_t index;
        if (terrainName(composition, row) != name || !entityComponent(composition, row, navigationType, index))
            continue;
        auto node = composition.nodes[row];
        auto surface = parseJSON(composition.nodes[index].properties["surface"].str);
        surface["stale"] = true;
        files.keep(node.prefabPath);
        string error;
        enforce(writeComponentProperty(node.prefabPath, node.localId, composition.nodes[index].componentIndex, "surface",
            JSONValue(surface.toString()), error), error);
        ++marked;
    }
    return marked;
}

private string navigationNote(size_t marked)
{
    return marked ? " Its navigation is out of date. Open Paint navigation and choose Cook & save." : "";
}

/// Adds a terrain with its center at `center`.
BuildChange addTerrain(const ProjectComposition composition, BuildTarget target, const BuildDefinition definition,
    Terrain terrain, Point center)
{
    return Files.run((files) {
        string name;
        for (int number = 1; !name.length || exists(terrainFile(composition.sourceRoot, name)) ||
            exists(terrainSceneFile(composition.sourceRoot, name)); ++number)
            name = definition.name ~ "-" ~ number.to!string;
        applySettings(terrain, definition);
        saveDefinition(files, composition, definition);
        writeTerrain(files, composition, name, terrain);
        ColliderComponent collider;
        collider.shape = PhysicsShape.triangleMesh;
        collider.resource = terrainResourcePrefix ~ name ~ ".json";
        auto entity = newEntity(name, [newComponent(sceneMountComponentType, "scene", terrainScenePrefix ~ name ~ ".x3d"),
            newRigidBody(PhysicsMotion.staticBody, center), newCollider(collider)], center, target.host);
        string id = "terrain-" ~ name, error;
        foreach (node; composition.nodes)
            enforce(node.prefabPath != target.prefab || node.localId != id, "The entity " ~ id ~ " exists already.");
        entity["localId"] = id;
        files.keep(target.prefab);
        enforce(appendEntity(target.prefab, entity, error), error);
        addPhysics(files, composition);
        files.change.prefab = target.prefab;
        files.change.localId = id;
        files.change.message = "Added the terrain " ~ name ~ ", " ~ terrain.field.columns.to!string ~ " by " ~
            terrain.field.rows.to!string ~ " heights.";
    });
}

/// How many heights a terrain between two points has along its two axes. Throws when that is too many.
int[2] terrainSamples(double spacing, Point from, Point to, int up)
{
    int[2] samples;
    foreach (index, axis; [(up + 2) % 3, (up + 1) % 3])
    {
        double count = round(abs(to[axis] - from[axis]) / spacing);
        enforce(count <= maxTerrainSide - 1, "This area needs " ~ (count + 1).to!string ~ " heights on one side, and " ~
            "a terrain can have " ~ maxTerrainSide.to!string ~ ". Use a larger spacing or a smaller area.");
        enforce(count >= 1, "Drag over the area that the terrain should cover.");
        samples[index] = cast(int) count + 1;
    }
    return samples;
}

/// A terrain that covers the area between two points, generated by the definition.
Terrain generatedTerrain(const BuildDefinition definition, Point from, Point to, int up)
{
    definition.validate();
    auto samples = terrainSamples(definition["spacing"], from, to, up);
    Terrain terrain;
    terrain.field = Heightfield.flat(samples[0], samples[1], definition["spacing"], up);
    generateTerrain(terrain.field, definition.terrainRules());
    return terrain;
}

private void applySettings(ref Terrain terrain, const BuildDefinition definition)
{
    terrain.material = definition.material;
    terrain.walkableSlope = definition["slope"];
    terrain.height = definition["height"];
    terrain.definition = definition.name;
}

/// Saves new heights of a terrain.
BuildChange changeTerrain(const ProjectComposition composition, string name, const Terrain terrain, string message)
{
    return Files.run((files) {
        writeTerrain(files, composition, name, terrain);
        files.change.message = message ~ navigationNote(markNavigation(files, composition, name));
    });
}

/// The names of the terrains in the project that `definition` made.
string[] terrainsOf(const ProjectComposition composition, string definition)
{
    string[] names;
    foreach (row; terrainRows(composition))
    {
        auto name = terrainName(composition, row);
        if (!names.canFind(name) &&
            Terrain.parse(readText(terrainFile(composition.sourceRoot, name))).definition == definition)
            names ~= name;
    }
    return names;
}

/// Gives terrains new heights from the definition, in place of sculpted ones, or with `keepHeights` only its look,
/// scale and walkable slope. Changing the height then stretches the ground by as much.
BuildChange updateTerrains(const ProjectComposition composition, const BuildDefinition definition, string[] names,
    bool keepHeights)
{
    return Files.run((files) {
        size_t marked;
        foreach (name; names)
        {
            auto terrain = Terrain.parse(readText(terrainFile(composition.sourceRoot, name)));
            auto before = terrain;
            before.field = terrain.field.dup;
            terrain.field.spacing = definition["spacing"];
            if (keepHeights)
                terrain.field.heights[] *= definition["height"] / terrain.height;
            else
                generateTerrain(terrain.field, definition.terrainRules());
            applySettings(terrain, definition);
            writeTerrain(files, composition, name, terrain);
            if (before.field != terrain.field || before.walkableSlope != terrain.walkableSlope)
                marked += markNavigation(files, composition, name);
        }
        saveDefinition(files, composition, definition);
        files.change.message = !names.length ? "Saved " ~ definition.name ~ ". Nothing uses it yet." :
            (keepHeights ? "Applied the settings to " : "Generated new heights for ") ~ names.length.to!string ~
            (names.length == 1 ? " terrain." : " terrains.") ~ navigationNote(marked);
    });
}

/// Removes the terrain entity at `row`, and its files when nothing else shows it.
BuildChange eraseTerrain(const ProjectComposition composition, size_t row)
{
    return Files.run((files) {
        auto node = composition.nodes[row];
        auto name = terrainName(composition, row);
        string error;
        files.keep(node.prefabPath);
        enforce(removeEntity(node.prefabPath, node.localId, error), error);
        size_t uses;
        foreach (other; terrainRows(composition))
            uses += terrainName(composition, other) == name && (composition.nodes[other].prefabPath != node.prefabPath ||
                composition.nodes[other].localId != node.localId);
        if (!uses)
        {
            files.drop(terrainFile(composition.sourceRoot, name));
            files.drop(terrainSceneFile(composition.sourceRoot, name));
        }
        files.change.prefab = node.prefabPath;
        files.change.message = "Erased the terrain " ~ name ~ ".";
    });
}
