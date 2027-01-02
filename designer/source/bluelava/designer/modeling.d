// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.modeling;

import bluelava.core.terrain : Heightfield;
import bluelava.designer.projects : ProjectComposition;
import bluelava.designer.edit_history : FileState;
import bluelava.modules.ui.api : UiCapability, UiControlHandle, UiControlKind, UiStatus;

public import bluelava.core.navigation : Navigation, NavPoint, Cell, Route, navigationType;

final class NavigationOverlay
{
    Navigation grid;
    Route route;
    bool[Cell] allowed;
    bool cooked;
    /// The ground that the grid lies on, or an empty one for a flat grid.
    Heightfield ground;
    void delegate(Cell, Cell) stroke;
}

interface NavigationPainter
{
    void navigation(NavigationOverlay overlay);
}

/// What a press and drag in the Domain Modeler's viewport does to the selected entity.
enum GizmoTool
{
    select,
    move,
    rotate,
    scale,
}

/// Snapping of Move and Rotate drags in the Domain Modeler's viewport. It is an editor preference that only
/// shapes a drag: nothing about it is stored in a project, and with a toggle off that drag is continuous.
struct SnapSettings
{
    bool grid;
    bool angle;
    /// Distance between grid lines in world units.
    double gridSize = 1;
    /// Degrees between the angles a drag stops at.
    double angleStep = 15;

    static bool validStep(double step)
    {
        import std.math : isFinite;
        return isFinite(step) && step > 0;
    }

    /// How far a drag goes that would go `amount` without snapping. Move brings `pivot`, the selection pivot's
    /// world coordinate on the dragged axis, to a multiple of the grid size. Rotate turns from where the
    /// drag began in whole steps, in radians.
    double apply(GizmoTool tool, double pivot, double amount) const
    {
        import std.math : PI, isFinite, round;
        if (amount == 0)
            return 0;
        double snapped = amount;
        if (tool == GizmoTool.move && grid)
            snapped = round((pivot + amount) / gridSize) * gridSize - pivot;
        else if (tool == GizmoTool.rotate && angle)
        {
            double step = angleStep * PI / 180;
            snapped = round(amount / step) * step;
        }
        // A step too small to count in leaves the drag continuous.
        return isFinite(snapped) ? snapped : amount;
    }
}

/// Placement of one entity, in the coordinates of its node's parent.
struct EntityTransform
{
    double[3] translation = [0, 0, 0];
    double[4] rotation = [0, 0, 0, 1];
    double[3] scale = [1, 1, 1];
}

/// Edits the viewport asks the Domain Modeler to make, from its keyboard shortcuts.
enum ViewportCommand
{
    deleteSelection,
    duplicateSelection,
    /// The shown scene changed on disk.
    reloadScene,
}

/// The shape of the Player window that the viewport previews through the game's camera.
struct GameFrame
{
    string name;
    uint width, height;

    /// False for the editor view.
    bool shown() const
    {
        return width != 0 && height != 0;
    }
}

/// Where a game frame lies in the viewport, in pane pixels.
struct GameFrameArea
{
    int x, y;
    uint width, height;
}

/// Height of the caption above the previewed game frame.
enum uint gameFrameCaptionHeight = 28;

/// The largest area with the proportions of `frame` in a viewport, below the caption and centered.
GameFrameArea fitGameFrame(const GameFrame frame, uint width, uint height)
{
    import std.algorithm.comparison : max, min;
    import std.math : lround;
    enum margin = 8;
    double freeWidth = max(1.0, cast(double) width - 2 * margin);
    double freeHeight = max(1.0, cast(double) height - gameFrameCaptionHeight - margin);
    double scale = min(freeWidth / frame.width, freeHeight / frame.height);
    GameFrameArea area;
    area.width = cast(uint) max(1, lround(frame.width * scale));
    area.height = cast(uint) max(1, lround(frame.height * scale));
    area.x = (cast(int) width - cast(int) area.width) / 2;
    area.y = gameFrameCaptionHeight +
        max(0, (cast(int) height - cast(int) gameFrameCaptionHeight - margin - cast(int) area.height) / 2);
    return area;
}

/// The window shapes a game can be previewed in, starting with the window the project opens.
GameFrame[] gameFrames(uint windowWidth, uint windowHeight)
{
    import std.conv : to;
    return [
        GameFrame("Game " ~ windowWidth.to!string ~ " x " ~ windowHeight.to!string, windowWidth, windowHeight),
        GameFrame("16:9", 16, 9),
        GameFrame("16:10", 16, 10),
        GameFrame("4:3", 4, 3),
        GameFrame("21:9", 21, 9),
        GameFrame("9:16", 9, 16),
    ];
}

/// Collider size and offset the viewport handles edit.
struct ColliderEdit
{
    double radius = 0.5;
    double[3] half = [0.5, 0.5, 0.5];
    double[3] offset = [0, 0, 0];
}

/// True while a text field has the keyboard, so keys belong to it and are not viewport shortcuts.
bool editingText(UiCapability ui)
{
    UiControlHandle focused;
    UiControlKind kind;
    return ui !is null && ui.focusedControl(focused) == UiStatus.success && focused.isValid() &&
        ui.controlKind(focused, kind) == UiStatus.success && kind == UiControlKind.textField;
}

/// What the viewport reports to the Domain Modeler. Node indexes are rows of the composition the
/// viewport last loaded.
interface DomainViewportListener
{
    /// A button went down in the viewport, before the press selects, drags or turns anything.
    void viewportPressed();
    /// The button came up, after `viewportPick` or `viewportCommit` for it.
    void viewportReleased();
    void viewportPick(size_t[] rows, bool additive, bool range, bool box = false);
    /// All changes from a single completed gesture, in parent coordinates.
    void viewportCommit(TransformEdit[] edits);
    /// `committed` is false while a gizmo drag is in progress and true when it ends.
    void viewportTransformChanged(size_t node, EntityTransform transform, bool committed);
    /// `committed` is false while a collider handle drag is in progress and true when it ends.
    void viewportColliderChanged(size_t node, ColliderEdit edit, bool committed);
    void viewportToolChanged(GizmoTool tool);
    void viewportCommand(ViewportCommand command);
    void viewportStatus(string text);
}

/// The two graph inputs feed a math operation and a fragment output. The standard
/// PBR output instead keeps the mesh's authored maps and lighting.
enum SurfaceOutput { pbr, multiply, add }

struct PreviewMaterial
{
    float[3] color = [1, 1, 1];
    SurfaceOutput output;
    string texture;
    float gain = 1;
    int section = -1;
    float metallic = 0;
    float roughness = 0.5f;

    string fragment() const
    {
        import std.exception : enforce;
        enforce(output != SurfaceOutput.pbr, "PBR uses the mesh's material shader.");
        string source = "#version 450\n";
        if (texture.length)
            source ~= "layout(location=1) in vec2 uv;\nlayout(set=0,binding=0) uniform sampler2D albedo;\n";
        source ~= `layout(location=0) out vec4 result;
layout(push_constant) uniform SulfurDraw {
    mat4 transform; vec4 tint; vec4 viewport; vec4 parameters; uvec4 metadata;
} draw;
void main() {
    vec3 tint = draw.parameters.rgb * draw.parameters.w;
`;
        if (texture.length)
            source ~= "    tint = texture(albedo, uv).rgb " ~ (output == SurfaceOutput.add ? "+" : "*") ~ " tint;\n";
        return source ~ "    result = vec4(tint, 1.0);\n}\n";
    }

    void validate() const
    {
        import std.exception : enforce;
        import std.algorithm : startsWith, canFind;
        enforce(section >= -1, "Surface section must be -1 (all) or a zero-based index.");
        enforce(gain >= 0 && gain <= 1 && roughness >= 0 && roughness <= 1 && metallic >= 0 && metallic <= 1,
            "Gain, roughness and metallic must be between 0 and 1.");
        foreach (c; color) enforce(c >= 0 && c <= 1, "Invalid base color.");
        enforce(!texture.length || output != SurfaceOutput.pbr, "Connect the texture to Multiply or Add.");
        enforce(output != SurfaceOutput.add || texture.length, "Add requires a texture input.");
        enforce(!texture.length || (texture.startsWith("content://@asset:") && texture.length > 17 &&
            !texture.canFind("..") && !texture.canFind('\\') && !texture[17 .. $].canFind(':') && texture[17] != '/'), "Texture must be a content://@asset: resource.");
    }

    string graphJson() const
    {
        import std.json : JSONValue, parseJSON;
        import std.conv : to;
        auto graph = parseJSON("{}");
        graph["baseColor"] = JSONValue([color[0], color[1], color[2]]);
        graph["metallic"] = metallic;
        graph["roughness"] = roughness;
        graph["gain"] = gain;
        graph["texture"] = texture.length ? texture : "";
        graph["output"] = output.to!string;
        return graph.toPrettyString() ~ "\n";
    }

    string shaderJson(string name) const
    {
        import std.json : JSONValue, parseJSON;
        auto shader = parseJSON(`{"kind":"geometry","stages":[{"stage":"fragment"}],
            "parameters":[{"name":"tint","type":"float32","offset":0,"count":4}]}`);
        foreach (key, value; parseJSON(graphJson()).object) shader[key] = value;
        shader["parameterBlockSize"] = 16;
        shader["identifier"] = name;
        shader["stages"][0]["source"] = name ~ ".frag";
        shader["parameters"][0]["defaultValues"] = JSONValue([color[0], color[1], color[2], gain]);
        if (texture.length)
        {
            shader["textures"] = parseJSON(`[{"name":"albedo","slot":0}]`);
            shader["textures"][0]["defaultTexture"] = texture;
        }
        return shader.toPrettyString() ~ "\n";
    }
}

struct PreviewAudio
{
    string resource;
    float gain = 1;
    float pitch = 1;
    bool looping;
}

/// Also accepts the original baseColor, roughness and metallic JSON swatches.
bool readPreviewMaterial(string path, out PreviewMaterial material, out string error)
{
    import std.file : getSize, readText;
    import std.json : JSONType, JSONValue, parseJSON;
    import std.exception : enforce;

    float channel(JSONValue value)
    {
        double number = value.type == JSONType.float_ ? value.floating :
            value.type == JSONType.integer ? value.integer :
            value.type == JSONType.uinteger ? value.uinteger : double.nan;
        enforce(number >= 0 && number <= 1, "Material values must be numbers between 0 and 1.");
        return cast(float) number;
    }

    try
    {
        enforce(getSize(path) <= 65536, "Material file exceeds 64 KiB.");
        auto json = parseJSON(readText(path));
        enforce(json.type == JSONType.object && "baseColor" in json &&
            json["baseColor"].type == JSONType.array && json["baseColor"].array.length == 3,
            "Expected baseColor with three RGB values.");
        foreach (index, value; json["baseColor"].array)
            material.color[index] = channel(value);
        if (auto value = "metallic" in json)
            material.metallic = channel(*value);
        if (auto value = "roughness" in json)
            material.roughness = channel(*value);
        import std.conv : to;
        if (auto value = "gain" in json) material.gain = channel(*value);
        if (auto value = "output" in json) material.output = value.str.to!SurfaceOutput;
        if (auto value = "texture" in json) material.texture = value.str;
        material.validate();
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

enum surfaceShaderType = "bluelava.shader.material";
enum surfaceAssetPrefix = "content://@asset:materials/";
enum surfaceShaderPrefix = "game://surface-";

/// A named graph is shared. A copy gets a fresh resource and only the selected
/// entity's binding changes. Sections are properties of the binding, not the graph.
string saveSurface(const ProjectComposition composition, size_t entity, PreviewMaterial graph,
    string name, bool copy, string opened = null, scope void delegate(FileState[]) saved = null)
{
    import bluelava.designer.projects : entityComponent, sceneMaterialComponentType, appendComponent,
        writeComponentProperties;
    import std.algorithm : startsWith;
    import std.ascii : isAlphaNum;
    import std.conv : to;
    import std.exception : enforce;
    import std.file : exists, mkdirRecurse, readText, write;
    import std.json : JSONValue, parseJSON;
    import std.path : buildPath, dirName;
    import std.uuid : randomUUID;

    graph.validate();
    enforce(name.length && name.length <= 100, "Enter a material name.");
    foreach (c; name) enforce(isAlphaNum(c) || c == '-' || c == '_', "Use letters, digits, - or _ for the name.");
    if (copy) name ~= "-" ~ randomUUID().to!string[0 .. 8];
    bool shader = graph.output != SurfaceOutput.pbr;
    string program = "surface-" ~ name;
    string path = shader ? buildPath(composition.sourceRoot, "shader", program ~ ".json") :
        buildPath(composition.sourceRoot, "asset", "materials", name ~ ".json");
    string fragment = buildPath(composition.sourceRoot, "shader", program ~ ".frag");
    string resource = shader ? surfaceShaderPrefix ~ name : surfaceAssetPrefix ~ name ~ ".json";
    string type = shader ? surfaceShaderType : sceneMaterialComponentType;
    string field = shader ? "shader" : "surface";
    auto node = composition.nodes[entity];
    size_t component;
    bool existing = entityComponent(composition, entity, type, component);
    import std.path : buildNormalizedPath;
    bool loaded = opened.length && buildNormalizedPath(opened) == buildNormalizedPath(path);
    enforce(!exists(path) || (!copy && loaded), "Name already exists. Load it to share or save a copy.");
    enforce(!shader || !exists(fragment) || (loaded && exists(path)),
        "A different shader source already exists.");
    size_t clearShader = size_t.max;
    if (!shader)
    {
        size_t bound;
        if (entityComponent(composition, entity, surfaceShaderType, bound))
        {
            auto properties = composition.nodes[bound].properties;
            if ("shader" in properties && properties["shader"].str.length)
            {
                enforce(properties["shader"].str.startsWith(surfaceShaderPrefix),
                    "Remove the custom shader component before saving a lit material.");
                clearShader = composition.nodes[bound].componentIndex;
            }
        }
    }
    string[] files = [path, node.prefabPath];
    if (shader) files ~= [fragment, composition.manifestPath];
    FileState[] before;
    foreach (file; files)
        before ~= FileState(file, exists(file), exists(file) ? readText(file) : null);
    mkdirRecurse(dirName(path));
    scope (failure)
    {
        string problem;
        foreach_reverse (state; before) state.restore(problem);
    }
    string error;
    if (shader)
    {
        import bluelava.designer.projects : ensureManifestCapability;
        enforce(ensureManifestCapability(composition.manifestPath, "bluelava.shader", error), error);
        write(fragment, graph.fragment());
    }
    write(path, shader ? graph.shaderJson(program) : graph.graphJson());
    if (clearShader != size_t.max)
        enforce(writeComponentProperties(node.prefabPath, node.localId, clearShader,
            ["shader"], [JSONValue("")], error), error);
    if (existing)
    {
        enforce(writeComponentProperties(node.prefabPath, node.localId, composition.nodes[component].componentIndex,
            [field, "section"], [JSONValue(resource), JSONValue(graph.section)], error), error);
    }
    else
    {
        import bluelava.designer.json_text : setMember;
        import std.json : JSONOptions;
        auto entry = parseJSON("{}", JSONOptions.preserveObjectOrder);
        auto properties = parseJSON("{}", JSONOptions.preserveObjectOrder);
        setMember(properties, field, JSONValue(resource));
        setMember(properties, "section", JSONValue(graph.section));
        setMember(entry, "typeIdentifier", JSONValue(type));
        setMember(entry, "properties", properties);
        size_t index;
        enforce(appendComponent(node.prefabPath, node.localId, entry, index, error), error);
    }
    if (saved !is null) saved(before);
    return resource;
}

interface EntityPreview
{
    bool beginPreview(out string[] clips, out string[] parts);
    void showPreviewPart(size_t part, bool visible);
    void previewOptions(bool isolate, bool grid, bool sound);
    string playPreview(string clip, bool loop, PreviewAudio audio);
    void stopPreview();
    size_t previewSectionCount();
    /// Returns an error, or null after a successful change.
    string previewMaterial(const(PreviewMaterial)* material);
    void endPreview(const ProjectComposition composition);
}

/// The Domain Modeler's live view of one domain. The Designer runs without one in tests and when
/// no scene presentation provider is available.
interface DomainViewport
{
    string meshStatus(size_t entity);
    void setListener(DomainViewportListener listener);
    /// Shows the domain at row `domain` of `composition`, replacing what was shown.
    void load(const ProjectComposition composition, size_t domain);
    void unload();
    /// The domain row currently shown, or `size_t.max`.
    size_t loadedDomain();
    void setVisible(bool visible);
    /// Highlights the selection with `node` active, or clears it for `size_t.max`.
    void select(size_t node, size_t[] rows = null);
    void setTransform(size_t node, EntityTransform transform);
    void setName(size_t node, string name);
    void setTool(GizmoTool tool);
    /// How later drags snap. A drag in progress keeps the settings it started with.
    void setSnapping(SnapSettings settings);
    void frameSelection();
    void setNaturalScrolling(bool natural);
    /// How 2D or 3D the view is, from 0 (2D) to 1 (3D).
    void setDimension(double dimension);
    /// Shows what the Player's window of this shape shows, through the game's own camera, or returns
    /// to the editor view for `GameFrame.init`. The editor camera stays where it was.
    void showGameFrame(GameFrame frame);
    /// Draws the SVG file `source` into the PNG file `destination`, `width` by `height` pixels.
    bool drawSvg(string source, string destination, uint width, uint height, out string error);
    /// Reads the project resources `resources` again the next time they are shown.
    void refreshResources(const(string)[] resources);
}

/// True when a Domain Modeler view at `dimension`, from 0 (2D) to 1 (3D), is in 2D mode: flat,
/// front-on, and editing only in the XY plane.
bool twoDimensionalView(double dimension)
{
    return dimension < 1.0 / 6;
}

/// Perspective projection in pane pixels, using the camera's resolved vertical field of view.
struct ViewportProjection
{
    double width, height, verticalFov;

    double unitsPerPixel(double depth) const
    {
        import std.math : tan;
        return 2 * depth * tan(verticalFov / 2) / (height == 0 ? 1 : height);
    }

    double[2] project(const double[3] view) const
    {
        double scale = unitsPerPixel(-view[2]);
        return [width / 2 + view[0] / scale, height / 2 - view[1] / scale];
    }
}

/// The tool a toolbar button or shortcut letter stands for.
string gizmoToolName(GizmoTool tool)
{
    final switch (tool)
    {
        case GizmoTool.select: return "Select";
        case GizmoTool.move: return "Move";
        case GizmoTool.rotate: return "Rotate";
        case GizmoTool.scale: return "Scale";
    }
}

/// Euler angles in degrees, rotating about X, then Y, then Z, of the unit quaternion `rotation`
/// (x, y, z, w).
double[3] quaternionToEulerDegrees(const double[4] rotation)
{
    import std.math : asin, atan2, PI;
    double x = rotation[0], y = rotation[1], z = rotation[2], w = rotation[3];
    double sinPitch = 2 * (w * y - z * x);
    sinPitch = sinPitch > 1 ? 1 : sinPitch < -1 ? -1 : sinPitch;
    double[3] angles = [
        atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y)),
        asin(sinPitch),
        atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)),
    ];
    foreach (ref angle; angles)
    {
        angle = angle * 180 / PI;
        if (angle > -1e-9 && angle < 1e-9)
        {
            angle = 0;
        }
    }
    return angles;
}

/// The unit quaternion (x, y, z, w) rotating about X, then Y, then Z by `degrees`.
double[4] eulerDegreesToQuaternion(const double[3] degrees)
{
    import std.math : cos, PI, sin;
    double halfX = degrees[0] * PI / 360, halfY = degrees[1] * PI / 360, halfZ = degrees[2] * PI / 360;
    double cr = cos(halfX), sr = sin(halfX);
    double cp = cos(halfY), sp = sin(halfY);
    double cy = cos(halfZ), sy = sin(halfZ);
    return [
        sr * cp * cy - cr * sp * sy,
        cr * sp * cy + sr * cp * sy,
        cr * cp * sy - sr * sp * cy,
        cr * cp * cy + sr * sp * sy,
    ];
}

/// `value` with at most four decimals and no trailing zeros, as the Property Inspector shows it.
string formatNumber(double value)
{
    import std.format : format;
    import std.string : stripRight;
    if (value > -0.00005 && value < 0.00005)
    {
        return "0";
    }
    string text = format("%.4f", value);
    text = text.stripRight("0");
    if (text.length != 0 && text[$ - 1] == '.')
    {
        text = text[0 .. $ - 1];
    }
    return text;
}

/// `value` as a transform field shows it at rest: like `formatNumber`, but a number too wide for the
/// field keeps its sign and first digits and ends in an ellipsis.
string fieldNumber(double value)
{
    string text = formatNumber(value);
    if (fitsTransformField(text))
    {
        return text;
    }
    while (!fitsTransformField(text ~ "…"))
    {
        text = text[0 .. $ - 1];
    }
    return text ~ "…";
}

/// True when the number `text` fits a transform field of the narrowest Property Inspector, in
/// 12-point text.
bool fitsTransformField(string text)
{
    double width = 0;
    foreach (dchar letter; text)
    {
        width += letter == '-' ? 4.4 : letter == '.' ? 3.9 : letter == '…' ? 12 : 7.7;
    }
    return width <= 47;
}

/// `value` with every digit needed to read the same number back, as a transform field shows it while
/// it is edited.
string completeNumber(double value)
{
    import std.conv : to;
    import std.format : format;
    if (value == 0)
    {
        return "0";
    }
    foreach (digits; 15 .. 17)
    {
        string text = format("%.*g", digits, value);
        if (text.to!double == value)
        {
            return text;
        }
    }
    return format("%.17g", value);
}

/// What an Add menu item creates.
enum NewEntity
{
    none,
    empty,
    world2D,
    world3D,
    quad2D,
    box,
    sphere,
    cylinder,
    plane,
    directionalLight,
    pointLight,
    camera,
}

NewEntity newEntityKind(ulong item)
{
    import bluelava.designer.pages;
    switch (item)
    {
        case modelerAddEmpty: return NewEntity.empty;
        case modelerAddWorld2D: return NewEntity.world2D;
        case modelerAddWorld3D: return NewEntity.world3D;
        case modelerAddQuad2D: return NewEntity.quad2D;
        case modelerAddBox: return NewEntity.box;
        case modelerAddSphere: return NewEntity.sphere;
        case modelerAddCylinder: return NewEntity.cylinder;
        case modelerAddPlane: return NewEntity.plane;
        case modelerAddDirectionalLight: return NewEntity.directionalLight;
        case modelerAddPointLight: return NewEntity.pointLight;
        case modelerAddCamera: return NewEntity.camera;
        default: return NewEntity.none;
    }
}

/// File name, beneath the project's `scene/designer` folder, of the X3D scene a new entity of
/// `kind` places, or null for an empty entity.
string builtinSceneFile(NewEntity kind)
{
    final switch (kind)
    {
        case NewEntity.none, NewEntity.empty: return null;
        case NewEntity.world2D: return "world-2d.x3d";
        case NewEntity.world3D: return "world-3d.x3d";
        case NewEntity.quad2D: return "quad-2d.x3d";
        case NewEntity.box: return "box.x3d";
        case NewEntity.sphere: return "sphere.x3d";
        case NewEntity.cylinder: return "cylinder.x3d";
        case NewEntity.plane: return "plane.x3d";
        case NewEntity.directionalLight: return "directional-light.x3d";
        case NewEntity.pointLight: return "point-light.x3d";
        case NewEntity.camera: return "camera.x3d";
    }
}

/// Whether `resource` is a scene that Designer writes itself, such as a sphere, rather than an imported model.
bool isBuiltinScene(string resource)
{
    import bluelava.designer.projects : designerSceneDirectory;
    import std.algorithm.searching : canFind, findSplitAfter;
    import std.traits : EnumMembers;

    string file = resource.findSplitAfter("@scene:" ~ designerSceneDirectory ~ "/")[1];
    return file.length != 0 && [EnumMembers!NewEntity].canFind!(kind => builtinSceneFile(kind) == file);
}

/// Whether `resource` is a scene that Designer writes itself and that draws no surface: a starting scene, a
/// light or a camera.
bool isSurfacelessScene(string resource)
{
    import std.algorithm.searching : canFind, endsWith;

    return isBuiltinScene(resource) && [NewEntity.world2D, NewEntity.world3D, NewEntity.directionalLight,
        NewEntity.pointLight, NewEntity.camera].canFind!(kind => resource.endsWith("/" ~ builtinSceneFile(kind)));
}

/// Whether `resource` is the camera that Designer adds.
bool isCameraScene(string resource)
{
    import std.algorithm.searching : endsWith;

    return isBuiltinScene(resource) && resource.endsWith("/" ~ builtinSceneFile(NewEntity.camera));
}

/// The X3D scene `builtinSceneFile(kind)` holds: a 2D or 3D starting scene, a 2D quad, a unit primitive, a
/// light or a viewpoint.
string builtinSceneText(NewEntity kind)
{
    enum material = `<Appearance><Material diffuseColor="0.8 0.8 0.8"/></Appearance>`;
    string content;
    final switch (kind)
    {
        case NewEntity.none, NewEntity.empty: return null;
        case NewEntity.world2D:
            content = `<NavigationInfo headlight="true"/>` ~
                `<Background skyColor="0.04 0.06 0.1"/>` ~
                `<Transform translation="0 0 40"><OrthoViewpoint position="0 0 0" fieldOfView="-16 -9 16 9"/></Transform>`;
            break;
        case NewEntity.world3D:
            // Looks at the origin, where new entities are placed, from a little above.
            content = `<NavigationInfo headlight="true"/>` ~
                `<Background skyColor="0.04 0.06 0.1"/>` ~
                `<Viewpoint position="0 3 10" orientation="-1 0 0 0.2914568" description="Camera"/>`;
            break;
        case NewEntity.quad2D:
            content = `<Shape>` ~ material ~
                `<TriangleSet2D solid="false" vertices="-0.5 -0.5 0.5 -0.5 0.5 0.5 -0.5 -0.5 0.5 0.5 -0.5 0.5"/></Shape>`;
            break;
        case NewEntity.box: content = `<Shape>` ~ material ~ `<Box size="1 1 1"/></Shape>`; break;
        case NewEntity.sphere: content = `<Shape>` ~ material ~ `<Sphere radius="0.5"/></Shape>`; break;
        case NewEntity.cylinder:
            content = `<Shape>` ~ material ~ `<Cylinder radius="0.5" height="1"/></Shape>`;
            break;
        case NewEntity.plane:
            content = `<Shape>` ~ material ~ `<IndexedFaceSet solid="false" coordIndex="0 1 2 3 -1">` ~
                `<Coordinate point="-0.5 0 -0.5 -0.5 0 0.5 0.5 0 0.5 0.5 0 -0.5"/></IndexedFaceSet></Shape>`;
            break;
        case NewEntity.directionalLight:
            content = `<DirectionalLight direction="-0.3 -1 -0.4" intensity="1" global="true"/>`;
            break;
        case NewEntity.pointLight:
            content = `<PointLight location="0 0 0" radius="10" intensity="1" global="true"/>`;
            break;
        case NewEntity.camera: content = `<Viewpoint position="0 0 0" description="Camera"/>`; break;
    }
    return `<?xml version="1.0" encoding="UTF-8"?>` ~ "\n" ~
        `<X3D profile="Interchange" version="4.0"><Scene>` ~ content ~ `</Scene></X3D>` ~ "\n";
}

struct TransformEdit
{
    size_t row;
    EntityTransform value;
}

/// Only roots receive local edits. Descendants inherit the same gesture through the scene.
bool selectionRoot(uint node, const bool[uint] selected, uint delegate(uint) parent)
{
    for (uint p = parent(node); p != uint.max; p = parent(p))
        if (p in selected)
            return false;
    return true;
}

/// Compute from the press pose on every update, avoiding incremental rounding drift.
EntityTransform groupTransform(EntityTransform start, double[3] position, double[3] pivot,
    GizmoTool tool, int axis, double amount, double[4] parentRotation = [0, 0, 0, 1],
    double[3] parentScale = [1, 1, 1])
{
    import std.math : cos, sin;
    if (amount == 0)
        return start;
    double[4] delta = [0, 0, 0, 0];
    double[4] inverse = [-parentRotation[0], -parentRotation[1], -parentRotation[2], parentRotation[3]];
    if (tool == GizmoTool.rotate)
    {
        double[4] turn = [0, 0, 0, cos(amount / 2)];
        turn[axis] = sin(amount / 2);
        double[4] reverse = turn;
        reverse[axis] *= -1;
        double[4] offset = [position[0]-pivot[0], position[1]-pivot[1], position[2]-pivot[2], 0];
        delta = multiply(multiply(turn, offset), reverse);
        foreach (i; 0 .. 3)
            delta[i] -= offset[i];
        start.rotation = normalize(multiply(multiply(multiply(inverse, turn), parentRotation), start.rotation));
    }
    else if (tool == GizmoTool.scale)
    {
        double factor = amount < -0.99 ? 0.01 : 1 + amount;
        delta[axis] = (position[axis] - pivot[axis]) * (factor - 1);
        start.scale[axis] *= factor;
    }
    else if (tool == GizmoTool.move)
        delta[axis] = amount;
    delta = multiply(multiply(inverse, delta), parentRotation);
    foreach (i; 0 .. 3)
        start.translation[i] += delta[i] / parentScale[i];
    return start;
}

double[4] multiply(const double[4] a, const double[4] b)
{
    return [
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2],
    ];
}

double[4] normalize(double[4] q)
{
    import std.math : sqrt;
    double length = sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    if (length < 1e-12)
        return [0, 0, 0, 1];
    foreach (ref component; q)
        component /= length;
    return q;
}
