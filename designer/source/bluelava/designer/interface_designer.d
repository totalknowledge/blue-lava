// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The UI Designer's model of one interface definition file (`ui/*.json`): its control tree as
/// rows, and the edits the Designer makes to it. Edits change the parsed file in place, so every
/// member the Designer does not touch keeps its value and its place when the file is written back.
module bluelava.designer.interface_designer;

import bluelava.designer.json_text : JsonLayout, member, prettyJson, removeMember, setMember;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import bluelava.modules.ui.api : UiAmbientSound, UiMotion, UiMotionRepeat, validUiAmbientSound;
import std.array : join, replace;
import std.conv : to;
import std.functional : toDelegate;
import std.file : DirEntry, SpanMode, dirEntries, exists, isDir, mkdirRecurse, readText, write;
import std.json : JSONException, JSONOptions, JSONType, JSONValue, parseJSON;
import std.path : baseName, buildPath, dirName, relativePath, stripExtension;
import std.string : strip, toLower;

private enum wiringGroups = ["bindings", "actions", "scriptHandlers", "handlers"];

struct ControlClipboard
{
    string[] roots;
    string[][string] wiring;
}

/// Empty fields inherit the theme. Weight is part of the actual font face used by Sulfur.
struct Typography
{
    string font;
    double size = 0;
    string color;
    string background;
}

enum regularFont = "builtin://fonts/LiberationSans-Regular.ttf";
enum boldFont = "builtin://fonts/LiberationSans-Bold.ttf";

private string textColor(JSONValue* color)
{
    import std.format : format;
    import std.math : round;
    import std.algorithm.comparison : clamp;

    if (color is null || color.type != JSONType.array || color.array.length < 3 || color.array.length > 4)
        return stringOf(color);
    string hex = "#";
    foreach (ref channel; color.array)
        hex ~= format!"%02X"(cast(uint) round(clamp(numberOr(&channel, 0), 0.0, 1.0) * 255));
    return hex;
}

private bool normalState(ref JSONValue state)
{
    string name = stringOf(member(state, "state"));
    return state.type == JSONType.object && (name.length == 0 || name == "normal");
}

package enum buttonStates = ["normal", "hovered", "focus", "pressed", "disabled"];
package enum buttonVariants = ["standard", "suggested", "destructive", "flat", "pill", "circular"];
package enum buttonColors = ["background", "border", "text"];

private string buttonColorKey(string state, string field)
{
    return state == "focus" && field == "border" ? "focus" : field;
}

package struct ButtonAppearance
{
    string variant = "standard";
    string[buttonColors.length][buttonStates.length] colors;
}

package struct ButtonPaint
{
    float[4] fill = [0.22f, 0.23f, 0.25f, 1];
    float[4] edge = [0.32f, 0.33f, 0.36f, 1];
    float[4] text = [0.96f, 0.96f, 0.97f, 1];
    float[4] unfocusedBorder = [0, 0, 0, 0];
    float radius = 6;
    bool focused;
    bool disabled;
}

package ButtonPaint buttonPaint(const ref ButtonAppearance appearance, size_t index)
{
    ButtonPaint paint;
    string state = buttonStates[index];
    paint.focused = state == "focus";
    paint.disabled = state == "disabled";
    float[4] ring = [0.20f, 0.52f, 0.92f, 1];
    switch (appearance.variant)
    {
        case "suggested":
        case "destructive":
            if (appearance.variant == "suggested")
            {
                paint.fill = [0.19f, 0.45f, 0.83f, 1];
                paint.edge = [0.12f, 0.35f, 0.72f, 1];
            }
            else
            {
                paint.fill = [0.78f, 0.18f, 0.20f, 1];
                paint.edge = [0.61f, 0.12f, 0.15f, 1];
            }
            ring = [1, 1, 1, 0.9f];
            paint.text = [1, 1, 1, 1];
            break;
        case "flat":
            paint.fill[3] = paint.edge[3] = 0;
            break;
        case "pill":
        case "circular":
            paint.radius = 10000;
            break;
        default: break;
    }
    parseColor(appearance.colors[0][0], paint.fill);
    parseColor(appearance.colors[0][1], paint.edge);
    parseColor(appearance.colors[0][2], paint.text);
    foreach (ref channel; paint.fill[0 .. 3])
    {
        if (state == "hovered")
        {
            channel += (1 - channel) * 0.08f;
        }
        else if (state == "pressed")
        {
            channel *= 0.78f;
        }
    }
    if (paint.focused)
    {
        paint.unfocusedBorder = paint.edge;
        paint.edge = ring;
    }
    if (index != 0)
    {
        parseColor(appearance.colors[index][0], paint.fill);
        parseColor(appearance.colors[index][1], paint.edge);
        parseColor(appearance.colors[index][2], paint.text);
    }
    if (paint.disabled)
    {
        paint.fill[3] *= 0.48f;
        paint.edge[3] *= 0.48f;
        paint.text[3] *= 0.48f;
    }
    return paint;
}

private size_t buttonStateIndex(ref JSONValue item)
{
    if (normalState(item))
    {
        return 0;
    }
    string name = stringOf(member(item, "state"));
    foreach (index, state; buttonStates)
    {
        if (name == state)
        {
            return index;
        }
    }
    return size_t.max;
}

/// Control kinds the palette inserts, as interface definition files spell them.
enum string[] paletteKinds = ["button", "label", "textField", "checkbox", "row", "column"];

/// Control kinds that hold children in an interface definition.
private enum string[] containerKinds = ["row", "column", "pane", "modal", "tabs"];

/// One control of the open interface: where it sits in the file and what the Designer shows of it.
struct InterfaceNode
{
    /// Row of the containing control; `size_t.max` for the root.
    size_t parent = size_t.max;
    size_t depth;
    /// Child indices from the root control down to this one; empty for the root.
    size_t[] path;
    string kind;
    string identifier;
    string text;
    bool container;
    /// The file sets `visible` to false.
    bool hidden;
    bool artwork;

    string displayKind() const
    {
        return artwork ? "Image" : kindLabel(kind);
    }
}

/// The interface definition files of a project's `ui` folder, as paths relative to the source root,
/// sorted.
string[] projectInterfaceFiles(string sourceRoot)
{
    string folder = buildPath(sourceRoot, "ui");
    string[] files;
    if (sourceRoot.length == 0 || !exists(folder) || !isDir(folder))
    {
        return files;
    }
    try
    {
        foreach (DirEntry entry; dirEntries(folder, "*.json", SpanMode.depth))
        {
            if (entry.isFile)
            {
                files ~= relativePath(entry.name, sourceRoot).replace("\\", "/");
            }
        }
    }
    catch (Exception)
    {
    }
    files.sort();
    return files;
}

/// Scans every interface file under `sourceRoot/ui` (optionally excluding `excludeFile`) for
/// navigation actions (`showScreen`, `pushOverlay`, `popOverlay`) targeting `resource`.
string[] findInterfaceNavigationReferences(string sourceRoot, string resource, string excludeFile = null)
{
    if (sourceRoot.length == 0 || resource.length == 0)
    {
        return null;
    }
    string[] references;
    foreach (file; projectInterfaceFiles(sourceRoot))
    {
        if (excludeFile.length != 0 && file == excludeFile)
        {
            continue;
        }
        string fullPath = buildPath(sourceRoot, file);
        try
        {
            JSONValue parsed = parseJSON(readText(fullPath), JSONOptions.preserveObjectOrder);
            if (parsed.type != JSONType.object)
            {
                continue;
            }
            auto actions = member(parsed, "actions");
            if (actions is null || actions.type != JSONType.array)
            {
                continue;
            }
            foreach (ref entry; actions.array)
            {
                if (entry.type != JSONType.object)
                {
                    continue;
                }
                string kind = stringOf(member(entry, "kind"));
                string screen = stringOf(member(entry, "screen"));
                if (actionUsesScreen(kind) && screen == resource)
                {
                    string control = stringOf(member(entry, "controlIdentifier"));
                    if (control.length == 0)
                    {
                        control = stringOf(member(entry, "control"));
                    }
                    references ~= control.length != 0
                        ? file ~ " '" ~ control ~ "' (" ~ kind ~ ")"
                        : file ~ " (" ~ kind ~ ")";
                }
            }
        }
        catch (Exception)
        {
        }
    }
    return references;
}

/// Rewrites every navigation action (`showScreen`, `pushOverlay`, `popOverlay`) targeting
/// `oldResource` to `newResource` across all interface files in `sourceRoot/ui`.
bool updateInterfaceNavigationReferences(string sourceRoot, string oldResource, string newResource,
    out size_t updatedCount, out string error)
{
    updatedCount = 0;
    if (sourceRoot.length == 0 || oldResource.length == 0 || newResource.length == 0 ||
        oldResource == newResource)
    {
        return true;
    }
    foreach (file; projectInterfaceFiles(sourceRoot))
    {
        string fullPath = buildPath(sourceRoot, file);
        try
        {
            string text = readText(fullPath);
            JSONValue parsed = parseJSON(text, JSONOptions.preserveObjectOrder);
            if (parsed.type != JSONType.object)
            {
                continue;
            }
            auto actions = member(parsed, "actions");
            if (actions is null || actions.type != JSONType.array)
            {
                continue;
            }
            size_t fileUpdates;
            foreach (ref entry; actions.array)
            {
                if (entry.type != JSONType.object)
                {
                    continue;
                }
                string kind = stringOf(member(entry, "kind"));
                auto screen = member(entry, "screen");
                if (actionUsesScreen(kind) && screen !is null && stringOf(screen) == oldResource)
                {
                    *screen = JSONValue(newResource);
                    fileUpdates++;
                }
            }
            if (fileUpdates != 0)
            {
                auto fileLayout = JsonLayout.of(text);
                write(fullPath, prettyJson(parsed, "", &fileLayout) ~ "\n");
                updatedCount += fileUpdates;
            }
        }
        catch (Exception ex)
        {
            error = "Could not update navigation references in " ~ file ~ ": " ~ ex.msg;
            return false;
        }
    }
    return true;
}

/// The tree row text for a control: its kind, then its identifier or text.
string interfaceNodeLabel(const InterfaceNode node)
{
    string kind = node.displayKind();
    string label = node.identifier.length != 0 ? kind ~ ": " ~ node.identifier :
        node.text.length != 0 ? kind ~ " \"" ~ node.text ~ "\"" : kind;
    return node.hidden ? label ~ " (hidden)" : label;
}

/// The name the palette and Property Inspector give a control kind.
string kindLabel(string kind)
{
    switch (kind)
    {
        case "textField": return "Text field";
        case "radioButton": return "Radio button";
        case "toggleSwitch": return "Switch";
        default:
            return kind.length == 0 ? "Control" : kind[0 .. 1].toUpper ~ kind[1 .. $];
    }
}

private string toUpper(string text)
{
    import std.uni : toUpper;
    return text.toUpper();
}

/// One button activation, independent of control value bindings and gameplay input mappings.
enum string[] flowActionKinds = [
    "newGame",
    "continueGame",
    "returnToMainMenu",
    "pauseGame",
    "resumeGame",
    "togglePause",
    "loadScene",
    "pushOverlay",
    "popOverlay",
    "back",
    "showControl",
    "hideControl",
    "toggleControl",
    "enableControl",
    "disableControl",
    "playAnimation",
    "stopAnimation",
    "resetAnimation",
    "playSound",
    "setState",
    "toggleState",
    "resetState",
    "applySettings",
    "discardSettings",
    "resetSettings",
];

bool actionIsSessionFlow(string kind)
{
    switch (kind)
    {
        case "newGame":
        case "continueGame":
        case "returnToMainMenu":
        case "pauseGame":
        case "resumeGame":
        case "togglePause":
            return true;
        default:
            return false;
    }
}

bool actionUsesScreen(string kind)
{
    return kind == "showScreen" || kind == "pushOverlay" || kind == "popOverlay";
}

bool actionUsesTargetDropdown(string kind)
{
    switch (kind)
    {
        case "loadScene":
        case "pushOverlay":
        case "popOverlay":
        case "showControl":
        case "hideControl":
        case "toggleControl":
        case "enableControl":
        case "disableControl":
        case "playAnimation":
        case "stopAnimation":
        case "resetAnimation":
        case "playSound":
        case "setState":
        case "toggleState":
        case "resetState":
        case "resetSettings":
            return true;
        default:
            return false;
    }
}

bool actionTargetsControl(string kind)
{
    switch (kind)
    {
        case "showControl":
        case "hideControl":
        case "toggleControl":
        case "enableControl":
        case "disableControl":
        case "playAnimation":
        case "stopAnimation":
        case "resetAnimation":
            return true;
        default:
            return false;
    }
}

bool actionTargetsAnimation(string kind)
{
    return kind == "playAnimation" || kind == "stopAnimation" || kind == "resetAnimation";
}

bool actionTargetsState(string kind)
{
    return kind == "setState" || kind == "toggleState" || kind == "resetState";
}

struct ButtonAction
{
    string kind;
    string target;
    string handler;
    string value;

    string label() const
    {
        enum uiPrefix = "content://@ui:";
        enum audioPrefix = "content://@audio:";
        string shortUi = target.startsWith(uiPrefix) ? target[uiPrefix.length .. $] : target;
        string shortAudio = target.startsWith(audioPrefix) ? target[audioPrefix.length .. $] : target;
        switch (kind)
        {
            case "showScreen": return "Show " ~ shortUi;
            case "handler": return "Call " ~ target ~ "." ~ handler;
            case "quit": return "Quit game";
            case "newGame": return "New game";
            case "continueGame": return "Continue game";
            case "returnToMainMenu": return "Return to menu";
            case "pauseGame": return "Pause game";
            case "resumeGame": return "Resume game";
            case "togglePause": return "Toggle pause";
            case "applySettings": return "Apply options";
            case "discardSettings": return "Discard options";
            case "resetSettings": return target.length != 0 ? "Reset options: " ~ target : "Reset options";
            case "loadScene": return target.length != 0 ? "Load scene: " ~ target : "Load scene…";
            case "pushOverlay": return target.length != 0 ? "Push overlay: " ~ shortUi : "Push overlay…";
            case "popOverlay": return target.length != 0 ? "Pop overlay: " ~ shortUi : "Pop overlay";
            case "back": return "Back";
            case "showControl": return target.length != 0 ? "Show element: " ~ target : "Show element…";
            case "hideControl": return target.length != 0 ? "Hide element: " ~ target : "Hide element…";
            case "toggleControl": return target.length != 0 ? "Toggle element: " ~ target : "Toggle element…";
            case "enableControl": return target.length != 0 ? "Enable control: " ~ target : "Enable control…";
            case "disableControl": return target.length != 0 ? "Disable control: " ~ target : "Disable control…";
            case "playAnimation": return target.length != 0 ? "Play animation: " ~ target : "Play animation…";
            case "stopAnimation": return target.length != 0 ? "Stop animation: " ~ target : "Stop animation…";
            case "resetAnimation": return target.length != 0 ? "Reset animation: " ~ target : "Reset animation…";
            case "playSound": return target.length != 0 ? "Play sound: " ~ shortAudio : "Play sound…";
            case "setState": return target.length != 0 ? "Set state: " ~ target : "Set state…";
            case "toggleState": return target.length != 0 ? "Toggle state: " ~ target : "Toggle state…";
            case "resetState": return target.length != 0 ? "Reset state: " ~ target : "Reset state…";
            default: return "None";
        }
    }

    string kindLabel() const
    {
        switch (kind)
        {
            case "newGame": return "New game";
            case "continueGame": return "Continue game";
            case "returnToMainMenu": return "Return to menu";
            case "pauseGame": return "Pause game";
            case "resumeGame": return "Resume game";
            case "togglePause": return "Toggle pause";
            case "applySettings": return "Apply options";
            case "discardSettings": return "Discard options";
            case "resetSettings": return "Reset options…";
            case "loadScene": return "Load scene…";
            case "pushOverlay": return "Push overlay…";
            case "popOverlay": return "Pop overlay";
            case "back": return "Back";
            case "showControl": return "Show element…";
            case "hideControl": return "Hide element…";
            case "toggleControl": return "Toggle element…";
            case "enableControl": return "Enable control…";
            case "disableControl": return "Disable control…";
            case "playAnimation": return "Play animation…";
            case "stopAnimation": return "Stop animation…";
            case "resetAnimation": return "Reset animation…";
            case "playSound": return "Play sound…";
            case "setState": return "Set state…";
            case "toggleState": return "Toggle state…";
            case "resetState": return "Reset state…";
            default: return label();
        }
    }
}

final class InterfaceDocument
{
    string previewLocale;
    string previewCatalog;
    string localizationWarning;
    /// Absolute path of the file.
    string path;
    InterfaceNode[] nodes;
    private JSONValue document;
    /// How the file was laid out when it was read; unchanged parts are written the same way.
    private JsonLayout layout;

    /// Returns the current in-memory JSON document (including unsaved edits) for the Sulfur preview.
    string toJsonText() const
    {
        return document.toString();
    }

    /// Reads the interface definition at `path`. Returns null with `error` when it cannot be read
    /// or has no root control.
    static InterfaceDocument load(string path, out string error)
    {
        try
        {
            string text = readText(path);
            JSONValue parsed = parseJSON(text, JSONOptions.preserveObjectOrder);
            if (parsed.type != JSONType.object)
            {
                error = baseName(path) ~ " is not a JSON object.";
                return null;
            }
            JSONValue* root = member(parsed, "root");
            if (root is null || root.type != JSONType.object)
            {
                error = baseName(path) ~ " has no root control.";
                return null;
            }
            auto loaded = new InterfaceDocument();
            loaded.path = path;
            loaded.document = parsed;
            loaded.layout = JsonLayout.of(text);
            loaded.reindex();
            return loaded;
        }
        catch (Exception ex)
        {
            error = "Could not read " ~ baseName(path) ~ ": " ~ ex.msg;
            return null;
        }
    }

    /// Normalizes a user-typed interface name into its file stem and identifier, preserving all
    /// valid characters and rejecting empty names, folders, or leading dots.
    static string normalizeName(string name, out string error)
    {
        string identifier = name.strip.toLower.replace(" ", "-");
        if (identifier.endsWith(".json"))
        {
            identifier = identifier[0 .. $ - 5];
        }
        if (identifier.length == 0 || identifier.canFind('/') || identifier.canFind('\\') ||
            identifier.startsWith(".") || identifier == "..")
        {
            error = "Give the interface a file name without folders.";
            return null;
        }
        return identifier;
    }

    /// Describes the exact file path and resource identifier that `name` will write to before
    /// creating or renaming an interface file.
    static string destinationPreview(string sourceRoot, string name, string currentPath = null)
    {
        if (name.strip.length == 0)
        {
            return "Destination: ui/<name>.json";
        }
        string error;
        string identifier = normalizeName(name, error);
        if (identifier.length == 0)
        {
            return "Destination: — (" ~ error ~ ")";
        }
        string relative = "ui/" ~ identifier ~ ".json";
        string preview = "Destination: " ~ relative ~ " (content://@ui:" ~ identifier ~ ")";
        if (sourceRoot.length != 0)
        {
            string target = buildPath(sourceRoot, "ui", identifier ~ ".json");
            bool sameFile = currentPath.length != 0 && target == currentPath;
            if (exists(target) && !sameFile)
            {
                return preview ~ " — already exists";
            }
        }
        return preview;
    }

    /// Writes a new interface definition `ui/<name>.json` beneath `sourceRoot`, with a full-screen
    /// root column, and reads it back. Refuses a name already in use.
    static InterfaceDocument create(string sourceRoot, string name, out string error)
    {
        string identifier = normalizeName(name, error);
        if (identifier.length == 0)
        {
            return null;
        }
        string path = buildPath(sourceRoot, "ui", identifier ~ ".json");
        if (exists(path))
        {
            error = "ui/" ~ identifier ~ ".json already exists.";
            return null;
        }
        JSONValue document = parseJSON(`{"identifier": "", "scaling": {"referenceWidth": 1280,
            "referenceHeight": 720, "mode": "height"}, "root": {"kind": "column", "identifier": "root",
            "padding": 24, "gap": 12, "placement": {"width": {"mode": "percent", "value": 100},
            "height": {"mode": "percent", "value": 100}}, "children": []}}`, JSONOptions.preserveObjectOrder);
        setMember(document, "identifier", JSONValue(identifier));
        try
        {
            mkdirRecurse(dirName(path));
            write(path, prettyJson(document) ~ "\n");
        }
        catch (Exception ex)
        {
            error = "Could not write " ~ path ~ ": " ~ ex.msg;
            return null;
        }
        return load(path, error);
    }

    /// Returns this interface's logical identifier (the `identifier`/`id` member, or file stem).
    string identifier() const
    {
        auto id = "identifier" in document;
        if (id is null)
        {
            id = "id" in document;
        }
        if (id !is null && id.type == JSONType.string && id.str.length != 0)
        {
            return id.str;
        }
        return stripExtension(baseName(path));
    }

    /// Returns this interface's resource URI (`content://@ui:<identifier>`).
    string resourceIdentifier() const
    {
        return "content://@ui:" ~ identifier();
    }

    /// Safely renames this interface to `ui/<newName>.json`, updating its `identifier` member
    /// and refusing collisions with existing files.
    bool renameTo(string sourceRoot, string newName, out string oldResource, out string newResource,
        out string error)
    {
        import std.file : rename;

        string nextId = normalizeName(newName, error);
        if (nextId.length == 0)
        {
            return false;
        }
        string nextPath = buildPath(sourceRoot, "ui", nextId ~ ".json");
        bool samePath = nextPath == path;
        if (!samePath && exists(nextPath))
        {
            error = "ui/" ~ nextId ~ ".json already exists.";
            return false;
        }
        oldResource = resourceIdentifier();
        newResource = "content://@ui:" ~ nextId;
        string oldPath = path;
        JSONValue previousDocument = parseJSON(source(), JSONOptions.preserveObjectOrder);
        string previousId = identifier();
        setMember(document, "identifier", JSONValue(nextId));
        try
        {
            mkdirRecurse(dirName(nextPath));
            if (!samePath)
            {
                rename(oldPath, nextPath);
            }
            path = nextPath;
            write(path, source());
            return true;
        }
        catch (Exception ex)
        {
            if (!samePath && exists(nextPath) && !exists(oldPath))
            {
                try { rename(nextPath, oldPath); } catch (Exception) {}
            }
            document = previousDocument;
            setMember(document, "identifier", JSONValue(previousId));
            path = oldPath;
            error = "Could not rename " ~ baseName(oldPath) ~ ": " ~ ex.msg;
            return false;
        }
    }

    /// Removes this interface file from disk.
    bool removeFile(out string error)
    {
        import std.file : remove;

        try
        {
            if (exists(path))
            {
                remove(path);
            }
            return true;
        }
        catch (Exception ex)
        {
            error = "Could not delete " ~ baseName(path) ~ ": " ~ ex.msg;
            return false;
        }
    }

    /// The file's text as it is written: two-space indentation, members in their order.
    string source() const
    {
        return prettyJson(document, "", &layout) ~ "\n";
    }

    bool save(out string error)
    {
        try
        {
            write(path, source());
            return true;
        }
        catch (Exception ex)
        {
            error = "Could not write " ~ path ~ ": " ~ ex.msg;
            return false;
        }
    }

    /// The project's source root: the folder that holds the `ui` folder this file is in.
    string sourceRoot() const
    {
        for (string folder = dirName(path); folder.length != 0 && folder != dirName(folder); folder = dirName(folder))
        {
            if (baseName(folder) == "ui")
            {
                return dirName(folder);
            }
        }
        return dirName(dirName(path));
    }

    string projectTheme()
    {
        return stringOf(member(document, "projectTheme"));
    }

    string themeVariant(size_t row)
    {
        return row < nodes.length ? stringOf(member(*controlAt(row), "themeVariant")) : null;
    }

    private JSONValue localAppearance(size_t row)
    {
        import bluelava.cooking.source_parser : themeKeys;
        auto result = parseJSON("{}");
        auto control = controlAt(row);
        foreach (key; themeKeys)
            if (auto value = member(*control, key)) result.object[key] = parseJSON(value.toString());
        return result;
    }

    string stylePadding(size_t row, string key)
    {
        auto style = member(*controlAt(row), "style");
        auto states = style is null ? null : member(*style, "states");
        if (states !is null && states.type == JSONType.array)
            foreach (ref state; states.array)
                if (normalState(state))
                    if (auto value = member(state, key)) return value.toString();
        return null;
    }

    bool setStylePadding(size_t row, string x, string y)
    {
        if (stylePadding(row, "paddingX") == x && stylePadding(row, "paddingY") == y) return false;
        auto control = controlAt(row);
        if (member(*control, "style") is null)
            setMember(*control, "style", parseJSON("{}", JSONOptions.preserveObjectOrder));
        auto style = member(*control, "style");
        auto states = member(*style, "states");
        JSONValue[] entries = states is null ? null : states.array;
        size_t index = size_t.max;
        foreach (i, ref state; entries)
            if (normalState(state)) index = i;
        if (index == size_t.max)
        {
            index = entries.length;
            entries ~= parseJSON(`{"state":"normal"}`, JSONOptions.preserveObjectOrder);
        }
        foreach (i, key; ["paddingX", "paddingY"])
        {
            auto text = i ? y : x;
            if (text.length) setMember(entries[index], key, JSONValue(text.to!double));
            else removeMember(entries[index], key);
        }
        setMember(*style, "states", JSONValue(entries));
        return true;
    }

    void resetAppearance(size_t row)
    {
        import bluelava.cooking.source_parser : themeKeys;
        foreach (key; themeKeys) removeMember(*controlAt(row), key);
    }

    /// Promote just the local fields, so an edited variant continues to inherit its type defaults.
    void applyTheme(size_t row, string name, string variant, bool publish)
    {
        import bluelava.cooking.source_parser : projectThemePath, overlayAppearance;
        import std.exception : enforce;
        enforce(row < nodes.length, "Select one control.");
        auto control = controlAt(row);
        if (name.length)
        {
            auto file = projectThemePath(path, name);
            enforce(publish || exists(file), "Publish a style to create this theme first.");
            auto theme = parseJSON(exists(file) ? readText(file) : "{}");
            string kind = nodes[row].kind;
            if (publish)
            {
                auto local = localAppearance(row);
                enforce(local.object.length, "Edit Typography, Layout or Button style before publishing.");
                if (!(kind in theme)) theme.object[kind] = parseJSON("{}");
                auto rule = &theme[kind];
                string key = "defaults";
                if (variant.length)
                {
                    if (!("variants" in *rule)) rule.object["variants"] = parseJSON("{}");
                    rule = &(*rule)["variants"];
                    key = variant;
                }
                if (!(key in *rule)) rule.object[key] = parseJSON("{}");
                overlayAppearance((*rule)[key], local);
                mkdirRecurse(dirName(file));
                write(file, theme.toPrettyString() ~ "\n");
                resetAppearance(row);
            }
            else if (variant.length)
                enforce(kind in theme && "variants" in theme[kind] && variant in theme[kind]["variants"],
                    "No " ~ kind ~ " variant named " ~ variant ~ " in " ~ name ~ ".");
        }
        else enforce(!publish && !variant.length, "Enter a theme name.");
        if (variant.length) setMember(*control, "themeVariant", JSONValue(variant));
        else removeMember(*control, "themeVariant");
        if (name.length) setMember(document, "projectTheme", JSONValue(name));
        else removeMember(document, "projectTheme");
    }

    string appearanceSummary(size_t row)
    {
        import bluelava.cooking.source_parser : inheritedAppearance, projectThemePath;
        if (row >= nodes.length) return "Select one control to edit its appearance.";
        string[string] inherited, local;
        void describe(JSONValue appearance, ref string[string] fields)
        {
            foreach (key, value; appearance.object)
            {
                if (key == "style")
                {
                    foreach (field, setting; value.object)
                    {
                        if (field != "states") fields[field] = setting.toString();
                        else foreach (state; setting.array)
                        {
                            string prefix = "state" in state ? state["state"].str : "normal";
                            foreach (k, v; state.object)
                                if (k != "state") fields[prefix ~ " " ~ k] = v.toString();
                        }
                    }
                }
                else if (key == "skins")
                {
                    foreach (skin; value.array)
                    {
                        auto layer = "layer" in skin ? skin["layer"].str : "background";
                        auto state = "appearance" in skin ? skin["appearance"].str : "normal";
                        fields[state ~ " " ~ layer ~ " art"] = skin["resource"].str;
                    }
                }
                else fields[key] = value.toString();
            }
        }
        describe(localAppearance(row), local);
        string summary;
        if (projectTheme.length)
        {
            auto theme = parseJSON(readText(projectThemePath(path, projectTheme)));
            auto kind = nodes[row].kind;
            describe(inheritedAppearance(theme, kind, themeVariant(row)), inherited);
            if (kind in theme && "variants" in theme[kind])
                summary = "Variants · " ~ theme[kind]["variants"].object.keys.sort().join(", ");
        }
        foreach (key; inherited.keys.sort())
            if (!(key in local)) summary ~= "\nInherited " ~ key ~ " = " ~ inherited[key];
        foreach (key; local.keys.sort()) summary ~= "\nLocal " ~ key ~ " = " ~ local[key];
        return summary.length ? summary.strip : "Using built-in defaults.";
    }

    package PreviewPlacement controlLayout(size_t row)
    {
        auto control = controlAt(row);
        return control is null ? PreviewPlacement.init : readPlacement(*control);
    }

    package bool setLayout(size_t row, const PreviewPlacement value, out string error)
    {
        auto control = controlAt(row);
        if (control is null)
        {
            return false;
        }
        auto before = readPlacement(*control);
        auto place = member(*control, "placement");
        if (place !is null && place.type != JSONType.object)
        {
            error = "This control has an invalid placement.";
            return false;
        }
        if (value == before)
        {
            return false;
        }
        if (value.gap != before.gap)
        {
            setMember(*control, "gap", JSONValue(value.gap));
        }
        if (value.padding != before.padding)
        {
            setMember(*control, "padding", JSONValue(value.padding));
        }
        if (value.paneHorizontal != before.paneHorizontal)
        {
            setMember(*control, "paneHorizontal", JSONValue(value.paneHorizontal));
        }
        if (value.paneVertical != before.paneVertical)
        {
            setMember(*control, "paneVertical", JSONValue(value.paneVertical));
        }
        if (value.width == before.width && value.height == before.height &&
            value.horizontal == before.horizontal && value.vertical == before.vertical &&
            value.x == before.x && value.y == before.y)
        {
            return true;
        }
        if (nodes[row].artwork && stringOf(member(*control, "icon")).length != 0)
        {
            if (value.width != before.width && value.width.kind == UiSizeKind.fixed)
            {
                setMember(*control, "iconWidth", JSONValue(value.width.value));
            }
            if (value.height != before.height && value.height.kind == UiSizeKind.fixed)
            {
                setMember(*control, "iconHeight", JSONValue(value.height.value));
            }
        }
        place = member(*control, "placement");
        if (place is null)
        {
            setMember(*control, "placement", parseJSON(`{}`, JSONOptions.preserveObjectOrder));
            place = member(*control, "placement");
        }
        void update(string key, string shortKey, JSONValue field)
        {
            removeMember(*place, shortKey);
            if (field.type == JSONType.null_)
            {
                removeMember(*place, key);
            }
            else
            {
                setMember(*place, key, field);
            }
        }
        if (value.width != before.width)
        {
            update("width", "w", sizeJson(value.width));
        }
        if (value.height != before.height)
        {
            update("height", "h", sizeJson(value.height));
        }
        if (value.horizontal != before.horizontal)
        {
            update("horizontal", "ah", value.horizontal.length ? JSONValue(value.horizontal) : JSONValue.init);
        }
        if (value.vertical != before.vertical)
        {
            update("vertical", "av", value.vertical.length ? JSONValue(value.vertical) : JSONValue.init);
        }
        if (value.x != before.x)
        {
            update("x", "x", value.x == 0 ? JSONValue.init : JSONValue(value.x));
        }
        if (value.y != before.y)
        {
            update("y", "y", value.y == 0 ? JSONValue.init : JSONValue(value.y));
        }
        if (place.orderedObject.length == 0)
        {
            removeMember(*control, "placement");
        }
        return true;
    }

    package bool isAbsolute(size_t row)
    {
        return row < nodes.length && row != 0 && controlLayout(row).absolute;
    }

    /// Which dimensions of a control can be dragged, as its width and height. The screen's root fills the
    /// screen, and a percentage, fill or stretched dimension belongs to the container. The caller measures
    /// `size`, `startRate` and `endRate` in the laid-out preview.
    package ResizeAxis[2] resizeAxes(size_t row)
    {
        ResizeAxis[2] axes;
        auto control = controlAt(row);
        if (control is null || row == 0)
        {
            return axes;
        }
        auto placement = readPlacement(*control);
        size_t parent = nodes[row].parent;
        string flow = placement.absolute ? null : nodes[parent].kind;
        auto container = controlLayout(parent);
        string across = flow == "column" ? (placement.horizontal.length ? placement.horizontal :
            container.paneHorizontal) : flow == "row" ? (placement.vertical.length ? placement.vertical :
            container.paneVertical) : null;
        foreach (index, ref axis; axes)
        {
            auto size = index == 0 ? placement.width : placement.height;
            bool stretched = size.kind == UiSizeKind.content && across == "stretch" &&
                flow == (index == 0 ? "column" : "row");
            double minimum = numberOr(member(*control, index == 0 ? "minWidth" : "minHeight"), 0);
            axis.minimum = max(minimum, 1);
            axis.maximum = numberOr(member(*control, index == 0 ? "maxWidth" : "maxHeight"), 0);
            axis.positioned = placement.absolute;
            axis.enabled = (size.kind == UiSizeKind.content || size.kind == UiSizeKind.fixed) && !stretched &&
                (axis.maximum <= 0 || axis.maximum > axis.minimum);
        }
        return axes;
    }

    /// Updates an absolutely positioned control's base X/Y without reparenting or touching siblings.
    package bool setPosition(size_t row, double x, double y, out string error)
    {
        import std.math : isFinite;

        if (!isFinite(x) || !isFinite(y))
        {
            error = "Enter finite numbers for X and Y.";
            return false;
        }
        if (!isAbsolute(row))
        {
            error = "Select an absolutely positioned control to set its X and Y.";
            return false;
        }
        auto value = controlLayout(row);
        if (value.x == x && value.y == y)
        {
            return false;
        }
        value.x = x;
        value.y = y;
        return setLayout(row, value, error);
    }

    package bool isButton(size_t row) const
    {
        return row < nodes.length && nodes[row].kind == "button";
    }

    package bool hasButtonArtwork(size_t row)
    {
        if (!isButton(row))
        {
            return false;
        }
        auto control = controlAt(row);
        auto skins = member(*control, "skins");
        return stringOf(member(*control, "skin")).length != 0 ||
            (skins !is null && skins.type == JSONType.array && skins.array.length != 0);
    }

    private static bool matchesSkin(ref JSONValue entry, string state)
    {
        string layer = stringOf(member(entry, "layer"));
        string appearance = stringOf(member(entry, "appearance"));
        if (boolOr(member(entry, "selected"), false))
        {
            return false;
        }
        if (state == "focus")
        {
            return layer == "focus";
        }
        return (layer == "" || layer == "background") &&
            (appearance == state || (state == "normal" && appearance == ""));
    }

    package string buttonSkin(size_t row, string state)
    {
        if (!isButton(row))
        {
            return null;
        }
        auto button = controlAt(row);
        auto skins = member(*button, "skins");
        if (skins !is null && skins.type == JSONType.array)
        {
            foreach_reverse (ref entry; skins.array)
            {
                if (matchesSkin(entry, state))
                {
                    return stringOf(member(entry, "resource"));
                }
            }
        }
        return state == "normal" ? stringOf(member(*button, "skin")) : null;
    }

    private static PreviewSkin previewSkinOf(ref JSONValue entry)
    {
        PreviewSkin skin;
        skin.layer = stringOf(member(entry, "layer"));
        skin.layer = skin.layer.length == 0 ? "background" : skin.layer;
        skin.resource = stringOf(member(entry, "resource"));
        skin.elementId = stringOf(member(entry, "elementId"));
        string sizing = stringOf(member(entry, "sizing"));
        skin.sizing = sizing.length == 0 ? "stretch" : sizing;
        if (JSONValue* slice = member(entry, "nineSlice"))
        {
            skin.nineSlice = [numberOr(member(*slice, "left"), 0), numberOr(member(*slice, "top"), 0),
                numberOr(member(*slice, "right"), 0), numberOr(member(*slice, "bottom"), 0)];
        }
        return skin;
    }

    /// Artwork assigned to one button state, including element, sizing and nine-slice.
    package PreviewSkin buttonSkinArtwork(size_t row, string state)
    {
        PreviewSkin skin;
        if (!isButton(row))
        {
            return skin;
        }
        auto button = controlAt(row);
        auto skins = member(*button, "skins");
        if (skins !is null && skins.type == JSONType.array)
        {
            foreach_reverse (ref entry; skins.array)
            {
                if (matchesSkin(entry, state))
                {
                    return previewSkinOf(entry);
                }
            }
        }
        if (state == "normal")
        {
            skin.resource = stringOf(member(*button, "skin"));
        }
        return skin;
    }

    package bool setButtonSkin(size_t row, string state, string resource)
    {
        if (!isButton(row) || !buttonStates.canFind(state) || buttonSkin(row, state) == resource)
        {
            return false;
        }
        auto button = controlAt(row);
        auto skins = member(*button, "skins");
        JSONValue[] kept;
        if (skins !is null && skins.type == JSONType.array)
        {
            foreach (ref entry; skins.array)
            {
                if (!matchesSkin(entry, state))
                {
                    kept ~= entry;
                }
            }
        }
        if (state != "normal" && resource.length)
        {
            auto entry = parseJSON("{}", JSONOptions.preserveObjectOrder);
            if (state == "focus")
            {
                setMember(entry, "layer", JSONValue("focus"));
            }
            else
            {
                setMember(entry, "appearance", JSONValue(state));
            }
            setMember(entry, "resource", JSONValue(resource));
            kept ~= entry;
        }
        if (kept.length)
        {
            setMember(*button, "skins", JSONValue(kept));
        }
        else
        {
            removeMember(*button, "skins");
        }
        if (state == "normal")
        {
            if (resource.length)
            {
                setMember(*button, "skin", JSONValue(resource));
            }
            else
            {
                removeMember(*button, "skin");
            }
        }
        return true;
    }

    package ButtonAppearance buttonAppearance(size_t row)
    {
        ButtonAppearance result;
        if (!isButton(row))
        {
            return result;
        }
        auto style = member(*controlAt(row), "style");
        if (style is null)
        {
            return result;
        }
        if (auto variant = member(*style, "variant"))
        {
            result.variant = stringOf(variant);
        }
        auto states = member(*style, "states");
        if (states !is null && states.type == JSONType.array)
        {
            foreach (ref item; states.array)
            {
                size_t index = buttonStateIndex(item);
                if (index == size_t.max)
                {
                    continue;
                }
                foreach (column, field; buttonColors)
                {
                    if (auto color = member(item, buttonColorKey(buttonStates[index], field)))
                    {
                        result.colors[index][column] = textColor(color);
                    }
                }
            }
        }
        return result;
    }

    package bool setButtonAppearance(size_t row, const ButtonAppearance value, out string error)
    {
        auto before = buttonAppearance(row);
        if (!isButton(row) || before == value)
        {
            return false;
        }
        auto control = controlAt(row);
        auto style = member(*control, "style");
        if (style is null)
        {
            setMember(*control, "style", parseJSON(`{}`, JSONOptions.preserveObjectOrder));
            style = member(*control, "style");
        }
        auto states = member(*style, "states");
        if (style.type != JSONType.object || (states !is null && states.type != JSONType.array))
        {
            error = "This button has an invalid style or states list.";
            return false;
        }
        JSONValue[] entries = states is null ? null : states.array;
        foreach (index, name; buttonStates)
        {
            if (before.colors[index] == value.colors[index])
            {
                continue;
            }
            size_t target = size_t.max;
            foreach (position, ref item; entries)
            {
                if (buttonStateIndex(item) == index)
                {
                    target = position;
                }
            }
            if (target == size_t.max)
            {
                auto entry = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
                setMember(entry, "state", JSONValue(name));
                target = entries.length;
                entries ~= entry;
            }
            foreach (column, field; buttonColors)
            {
                string color = value.colors[index][column];
                if (color == before.colors[index][column])
                {
                    continue;
                }
                string key = buttonColorKey(name, field);
                if (color.length)
                {
                    setMember(entries[target], key, JSONValue(color));
                }
                else
                {
                    removeMember(entries[target], key);
                }
            }
            if (entries[target].orderedObject.length == (member(entries[target], "state") is null ? 0 : 1))
            {
                entries = entries[0 .. target] ~ entries[target + 1 .. $];
            }
        }
        if (before.variant != value.variant)
        {
            if (value.variant == "standard")
            {
                removeMember(*style, "variant");
            }
            else
            {
                setMember(*style, "variant", JSONValue(value.variant));
            }
        }
        if (entries.length)
        {
            setMember(*style, "states", JSONValue(entries));
        }
        else
        {
            removeMember(*style, "states");
        }
        if (style.orderedObject.length == 0)
        {
            removeMember(*control, "style");
        }
        return true;
    }

    bool supportsMotion(size_t row) const
    {
        return row < nodes.length && ["label", "button", "textField", "checkbox"].canFind(nodes[row].kind);
    }

    bool hasMotion()
    {
        foreach (row; 0 .. nodes.length)
        {
            if (motion(row).enabled)
            {
                return true;
            }
        }
        return false;
    }

    UiMotion motion(size_t row)
    {
        UiMotion result;
        if (!supportsMotion(row))
        {
            return result;
        }
        auto value = member(*controlAt(row), "motion");
        if (value is null || value.type != JSONType.object)
        {
            return result;
        }
        result.startX = numberOr(member(*value, "startX"), 0);
        result.startY = numberOr(member(*value, "startY"), 0);
        result.endX = numberOr(member(*value, "endX"), 0);
        result.endY = numberOr(member(*value, "endY"), 0);
        result.duration = numberOr(member(*value, "duration"), 1);
        string repeat = stringOf(member(*value, "repeat"));
        foreach (mode; [UiMotionRepeat.once, UiMotionRepeat.loop, UiMotionRepeat.pingPong])
        {
            if (repeat == mode.to!string)
            {
                result.repeat = mode;
            }
        }
        result.enabled = result.valid();
        return result;
    }

    bool setMotion(size_t row, UiMotion value, out string error)
    {
        if (!supportsMotion(row) || (value.enabled && !value.valid()))
        {
            error = "Choose a supported control, finite offsets and a positive duration.";
            return false;
        }
        auto control = controlAt(row);
        if (!value.enabled)
        {
            removeMember(*control, "motion");
            return true;
        }
        auto path = member(*control, "motion");
        if (path is null || path.type != JSONType.object)
        {
            setMember(*control, "motion", parseJSON("{}", JSONOptions.preserveObjectOrder));
            path = member(*control, "motion");
        }
        setMember(*path, "startX", JSONValue(value.startX));
        setMember(*path, "startY", JSONValue(value.startY));
        setMember(*path, "endX", JSONValue(value.endX));
        setMember(*path, "endY", JSONValue(value.endY));
        setMember(*path, "duration", JSONValue(value.duration));
        setMember(*path, "repeat", JSONValue(value.repeat.to!string));
        return true;
    }

    bool supportsTypography(size_t row) const
    {
        return row < nodes.length && ["label", "button", "textField", "checkbox", "radioButton",
            "toggleSwitch", "dropdown"].canFind(nodes[row].kind);
    }

    /// Artwork uses a label for its icon or image, with no text surface to edit.
    bool supportsLabelBackground(size_t row) const
    {
        return row < nodes.length && nodes[row].kind == "label" && !nodes[row].artwork;
    }

    bool isImage(size_t row) const
    {
        return row < nodes.length && nodes[row].artwork;
    }

    string imageSource(size_t row)
    {
        if (!isImage(row))
        {
            return null;
        }
        auto control = controlAt(row);
        string icon = stringOf(member(*control, "icon"));
        return icon.length != 0 ? icon : stringOf(member(*control, "image"));
    }

    bool setImageSource(size_t row, string resource, out string error)
    {
        if (!isImage(row))
        {
            error = "Select an image to replace.";
            return false;
        }
        if (resource.length == 0)
        {
            error = "Choose a supported image.";
            return false;
        }
        auto control = controlAt(row);
        string key = stringOf(member(*control, "icon")).length != 0 ? "icon" : "image";
        if (stringOf(member(*control, key)) == resource)
        {
            return false;
        }
        setMember(*control, key, JSONValue(resource));
        reindex();
        return true;
    }

    Typography typography(size_t row)
    {
        Typography result;
        if (!supportsTypography(row))
            return result;
        auto style = member(*controlAt(row), "style");
        auto states = style is null ? null : member(*style, "states");
        if (states !is null && states.type == JSONType.array)
        {
            foreach (ref state; states.array)
            {
                if (!normalState(state))
                    continue;
                if (auto font = member(state, "font"))
                    result.font = stringOf(font);
                result.size = numberOr(member(state, "fontSize"), result.size);
                if (auto color = member(state, "text"))
                    result.color = textColor(color);
                if (auto background = member(state, "background"))
                {
                    if (supportsLabelBackground(row))
                        result.background = textColor(background);
                }
            }
        }
        return result;
    }

    /// Edits normal text properties while preserving other states, padding, shadows and style variants.
    bool setTypography(size_t row, Typography value, out string error)
    {
        if (!supportsTypography(row))
            return false;
        if (!supportsLabelBackground(row))
            value.background = null;
        auto previous = typography(row);
        if (previous == value)
            return false;
        auto control = controlAt(row);
        auto style = member(*control, "style");
        if (style is null)
        {
            setMember(*control, "style", parseJSON(`{}`, JSONOptions.preserveObjectOrder));
            style = member(*control, "style");
        }
        auto states = member(*style, "states");
        if (style.type != JSONType.object || (states !is null && states.type != JSONType.array))
        {
            error = "This control has an invalid style or states list.";
            return false;
        }
        JSONValue[] entries = states is null ? null : states.array;
        size_t target = size_t.max;
        foreach (index, ref entry; entries)
        {
            if (normalState(entry))
                target = index;
        }
        if (target == size_t.max)
        {
            target = entries.length;
            entries ~= parseJSON(`{"state":"normal"}`, JSONOptions.preserveObjectOrder);
        }
        JSONValue[] kept;
        foreach (index, ref entry; entries)
        {
            if (normalState(entry))
            {
                void change(string key, bool changed, bool present, JSONValue replacement)
                {
                    if (!changed)
                        return;
                    if (index == target && present)
                        setMember(entry, key, replacement);
                    else
                        removeMember(entry, key);
                }
                change("font", value.font != previous.font, value.font.length != 0, JSONValue(value.font));
                change("fontSize", value.size != previous.size, value.size > 0, JSONValue(value.size));
                change("text", value.color != previous.color, value.color.length != 0, JSONValue(value.color));
                change("background", value.background != previous.background, value.background.length != 0,
                    JSONValue(value.background));
                if (entry.orderedObject.length == (member(entry, "state") is null ? 0 : 1))
                    continue;
            }
            kept ~= entry;
        }
        if (kept.length != 0)
            setMember(*style, "states", JSONValue(kept));
        else
            removeMember(*style, "states");
        if (style.orderedObject.length == 0)
            removeMember(*control, "style");
        return true;
    }

    /// The single background skin on a layout root. Leave state-specific skins and child controls alone.
    bool supportsBackground() const
    {
        return nodes.length != 0 && (nodes[0].kind == "column" || nodes[0].kind == "row" || nodes[0].kind == "pane");
    }

    string background()
    {
        return supportsBackground() ? stringOf(member(*controlAt(0), "skin")) : null;
    }

    void setBackground(string resource)
    {
        if (!supportsBackground())
        {
            return;
        }
        if (resource.length == 0)
        {
            removeMember(*controlAt(0), "skin");
        }
        else
        {
            setMember(*controlAt(0), "skin", JSONValue(resource));
        }
    }

    /// The screen's primary ambient sound, or `UiAmbientSound.init` when none is configured.
    UiAmbientSound ambientSound()
    {
        JSONValue* list = member(document, "ambientSounds");
        if (list is null || list.type != JSONType.array || list.array.length == 0)
        {
            return UiAmbientSound.init;
        }
        JSONValue* entry = &list.array[0];
        if (entry.type != JSONType.object)
        {
            return UiAmbientSound.init;
        }
        UiAmbientSound sound;
        sound.resource = stringOf(member(*entry, "resource"));
        sound.minIntervalSeconds = numberOr(member(*entry, "minIntervalSeconds"), sound.minIntervalSeconds);
        sound.maxIntervalSeconds = numberOr(member(*entry, "maxIntervalSeconds"), sound.maxIntervalSeconds);
        return sound;
    }

    /// Sets or clears the screen's primary ambient sound while preserving any additional entries.
    bool setAmbientSound(UiAmbientSound sound, out string error)
    {
        JSONValue* existing = member(document, "ambientSounds");
        if (existing !is null && existing.type != JSONType.array)
        {
            error = "Expected an array for ambientSounds.";
            return false;
        }
        if (sound.resource.length == 0)
        {
            if (existing !is null && existing.array.length > 1)
            {
                setMember(document, "ambientSounds", JSONValue(existing.array[1 .. $].dup));
            }
            else if (existing !is null)
            {
                removeMember(document, "ambientSounds");
            }
            return true;
        }
        if (!validUiAmbientSound(sound))
        {
            error = "Choose an @audio: sound and finite interval with 0 <= min <= max and max > 0.";
            return false;
        }
        JSONValue entry = (existing !is null && existing.array.length != 0 &&
            existing.array[0].type == JSONType.object)
            ? existing.array[0]
            : parseJSON("{}", JSONOptions.preserveObjectOrder);
        setMember(entry, "resource", JSONValue(sound.resource));
        setMember(entry, "minIntervalSeconds", JSONValue(sound.minIntervalSeconds));
        setMember(entry, "maxIntervalSeconds", JSONValue(sound.maxIntervalSeconds));
        JSONValue[] updated;
        updated ~= entry;
        if (existing !is null && existing.array.length > 1)
        {
            updated ~= existing.array[1 .. $];
        }
        setMember(document, "ambientSounds", JSONValue(updated));
        return true;
    }

    /// The file's reference size from `scaling`, or 1280 by 720 when it has none.
    double[2] referenceSize()
    {
        double[2] size = [1280, 720];
        JSONValue* scaling = member(document, "scaling");
        if (scaling !is null)
        {
            size[0] = numberOr(member(*scaling, "referenceWidth"), size[0]);
            size[1] = numberOr(member(*scaling, "referenceHeight"), size[1]);
        }
        return size[0] > 0 && size[1] > 0 ? size : [1280.0, 720.0];
    }

    /// Rebuilds `nodes` from the file. Called after every edit.
    void reindex()
    {
        nodes = null;
        JSONValue* root = member(document, "root");
        if (root !is null)
        {
            addNode(*root, size_t.max, 0, null);
        }
    }

    private void addNode(ref JSONValue control, size_t parent, size_t depth, size_t[] path)
    {
        InterfaceNode node;
        node.parent = parent;
        node.depth = depth;
        node.path = path.dup;
        node.kind = stringOf(member(control, "kind"));
        node.identifier = stringOf(member(control, "identifier"));
        node.text = displayText(control);
        node.artwork = node.kind == "label" && !node.text.length &&
            (stringOf(member(control, "icon")).length != 0 || stringOf(member(control, "image")).length != 0);
        node.container = containerKinds.canFind(node.kind);
        JSONValue* visible = member(control, "visible");
        node.hidden = visible !is null && visible.type == JSONType.false_;
        size_t index = nodes.length;
        nodes ~= node;
        JSONValue* children = member(control, "children");
        if (children !is null && children.type == JSONType.array)
        {
            foreach (childIndex, ref child; children.array)
            {
                if (child.type == JSONType.object)
                {
                    addNode(child, index, depth + 1, path ~ childIndex);
                }
            }
        }
    }

    /// The row whose path is `path`, or `size_t.max`.
    size_t find(const size_t[] path) const
    {
        foreach (index, node; nodes)
        {
            if (node.path == path)
            {
                return index;
            }
        }
        return size_t.max;
    }

    /// The row of the control named `identifier`, or `size_t.max`.
    size_t findIdentifier(string identifier) const
    {
        foreach (index, node; nodes)
        {
            if (identifier.length != 0 && node.identifier == identifier)
            {
                return index;
            }
        }
        return size_t.max;
    }

    /// The text the Property Inspector edits: a text field's placeholder, otherwise the control's text.
    string text(size_t row)
    {
        JSONValue* control = controlAt(row);
        return control is null ? null : displayText(*control);
    }

    /// Inserts a new control of `kind` (one of `paletteKinds`). It goes into `selected` when that is
    /// a container, after `selected` in its container otherwise, and into the root when nothing is
    /// selected. Returns the new row.
    size_t insert(size_t selected, string kind, out string error, string artwork = null)
    {
        if (!paletteKinds.canFind(kind))
        {
            error = "Unknown control kind '" ~ kind ~ "'.";
            return size_t.max;
        }
        size_t container = 0;
        size_t position = size_t.max;
        if (selected < nodes.length)
        {
            if (nodes[selected].container)
            {
                container = selected;
            }
            else if (nodes[selected].parent != size_t.max)
            {
                container = nodes[selected].parent;
                position = nodes[selected].path[$ - 1] + 1;
            }
        }
        if (!nodes.length || !nodes[container].container)
        {
            error = "The root control does not hold children.";
            return size_t.max;
        }
        string name = kind == "textField" ? "text-field" : kind;
        if (artwork.length)
        {
            name = stripExtension(baseName(contentPath(sourceRoot(), artwork)));
            if (!name.length)
            {
                name = "image";
            }
        }
        JSONValue control = newControl(kind, uniqueIdentifier(name));
        if (artwork.length)
        {
            removeMember(control, "text");
            setMember(control, "icon", JSONValue(artwork));
            setMember(control, "iconWidth", JSONValue(96));
            setMember(control, "iconHeight", JSONValue(96));
            setMember(control, "placement", parseJSON(`{"absolute":true,"width":96,"height":96}`,
                JSONOptions.preserveObjectOrder));
        }
        size_t[] path = nodes[container].path.dup;
        size_t inserted = insertChild(container, position, control);
        reindex();
        return find(path ~ inserted);
    }

    /// Document order keeps an ancestor before all of its descendants. The screen root stays put.
    size_t[] selectionRoots(const size_t[] rows)
    {
        bool[size_t] wanted;
        foreach (row; rows) wanted[row] = true;
        size_t[] roots;
        foreach (i, node; nodes)
        {
            if (!i || !(i in wanted)) continue;
            if (!roots.length || !isInside(i, roots[$-1])) roots ~= i;
        }
        return roots;
    }

    size_t[] movableRows(const size_t[] rows)
    {
        size_t[] result;
        foreach (row; selectionRoots(rows))
            if (isAbsolute(row)) result ~= row;
        return result;
    }

    bool translateSelection(const size_t[] rows, double dx, double dy, out string error)
    {
        import std.math : isFinite;
        auto moving = movableRows(rows);
        if (!moving.length || (dx == 0 && dy == 0)) return false;
        foreach (row; moving)
        {
            auto placement = controlLayout(row);
            if (!isFinite(placement.x + dx) || !isFinite(placement.y + dy))
            {
                error = "The move would place a control outside the numeric range.";
                return false;
            }
        }
        foreach (row; moving)
        {
            auto placement = controlLayout(row);
            setPosition(row, placement.x + dx, placement.y + dy, error);
        }
        return true;
    }

    bool controlFlag(size_t row, string key)
    {
        return boolOr(member(*controlAt(row), key), true);
    }

    void setControlFlag(size_t row, string key, bool value)
    {
        assert(key == "visible" || key == "enabled");
        setMember(*controlAt(row), key, JSONValue(value));
        if (key == "visible") nodes[row].hidden = !value;
    }

    size_t[] duplicateSelection(size_t[] rows, out string error)
    {
        auto roots = selectionRoots(rows);
        size_t[] copies;
        insertCopies(copyControls(roots), size_t.max, roots, copies, error);
        return copies;
    }

    size_t removeSelection(size_t[] rows, out string error)
    {
        auto roots = selectionRoots(rows);
        size_t next = size_t.max;
        foreach_reverse (row; roots)
        {
            next = remove(row, error);
            if (error.length) return size_t.max;
        }
        return next;
    }

    /// Move blocks one sibling at a time. A swap never changes the rows still to be visited.
    size_t[] reorderSelection(size_t[] rows, int delta, out string error)
    {
        auto roots = selectionRoots(rows);
        size_t[] result;
        bool changed;
        foreach (i; 0 .. roots.length)
        {
            auto row = roots[delta < 0 ? i : $ - i - 1];
            auto path = nodes[row].path.dup;
            size_t neighbor = size_t.max;
            if (delta > 0 || path[$-1] > 0)
            {
                path[$-1] = delta < 0 ? path[$-1] - 1 : path[$-1] + 1;
                neighbor = find(path);
            }
            if (neighbor != size_t.max && !result.canFind(neighbor))
            {
                // Swapping across an unselected container can shift a previously processed
                // selection inside it, even though that selection has a different parent.
                auto end = row + 1;
                while (end < nodes.length && isInside(end, row)) ++end;
                auto moved = move(row, delta, error);
                foreach (ref done; result)
                {
                    if (delta < 0 && moved <= done && done < row) done += end - row;
                    if (delta > 0 && end <= done && done < moved + (end - row)) done -= end - row;
                }
                row = moved;
                changed = true;
            }
            result ~= row;
        }
        if (!changed)
        {
            error = "The selection is already at the edge of its containers.";
            return null;
        }
        return result;
    }

    /// Capture ordered JSON, independent of the live document and of later pastes.
    ControlClipboard copyControls(size_t[] rows)
    {
        ControlClipboard clip;
        bool[size_t] included;
        bool[string] owners;
        foreach (i, node; nodes)
        {
            if (node.parent in included)
                included[i] = true;
            else if (i && rows.canFind(i))
            {
                included[i] = true;
                clip.roots ~= prettyJson(*controlAt(i));
            }
            else continue;
            if (node.identifier.length) owners[node.identifier] = true;
        }
        foreach (group; wiringGroups)
        {
            auto entries = member(document, group);
            if (entries is null || entries.type != JSONType.array) continue;
            foreach (entry; entries.array)
                if (stringOf(wiringField(entry, "controlIdentifier", "control")) in owners)
                    clip.wiring[group] ~= prettyJson(entry);
        }
        return clip;
    }

    size_t pasteControls(ControlClipboard clip, size_t selected, out string error)
    {
        size_t[] copies;
        return insertCopies(clip, selected, null, copies, error);
    }

    // Pasting uses one destination. Duplicating inserts beside each original, sharing the ID map.
    private size_t insertCopies(ControlClipboard clip, size_t selected, size_t[] originals,
        out size_t[] copies, out string error)
    {
        import bluelava.designer.json_text : reserveCopyId;
        size_t parent = selected < nodes.length ? selected : 0;
        size_t position = size_t.max;
        if (parent < nodes.length && !nodes[parent].container && nodes[parent].parent != size_t.max)
        {
            position = nodes[parent].path[$ - 1] + 1;
            parent = nodes[parent].parent;
        }
        if (!clip.roots.length || parent >= nodes.length || !nodes[parent].container)
        {
            error = "Choose a container or a control in a container to paste into.";
            return size_t.max;
        }
        bool[string] used;
        foreach (node; nodes) used[node.identifier] = true;
        string[string] ids;
        void rename(ref JSONValue control)
        {
            string old = stringOf(member(control, "identifier"));
            string id = reserveCopyId(old.length ? old : "control", used);
            if (old.length) ids[old] = id;
            setMember(control, "identifier", JSONValue(id));
            auto children = member(control, "children");
            if (children !is null && children.type == JSONType.array)
                foreach (ref child; children.array) rename(child);
        }
        string[] rootIds;
        foreach (i; 0 .. clip.roots.length)
        {
            size_t index = originals.length ? clip.roots.length - 1 - i : i;
            auto copy = parseJSON(clip.roots[index], JSONOptions.preserveObjectOrder);
            rename(copy);
            rootIds ~= stringOf(member(copy, "identifier"));
            if (originals.length)
            {
                auto node = nodes[originals[index]];
                parent = node.parent;
                position = node.path[$-1] + 1;
            }
            position = insertChild(parent, position, copy) + 1;
        }
        // Resolve actions only after all sibling and descendant IDs are known.
        foreach (group; wiringGroups)
        {
            if (!(group in clip.wiring)) continue;
            auto entries = member(document, group);
            JSONValue[] result;
            if (entries !is null && entries.type == JSONType.array) result = entries.array.dup;
            foreach (text; clip.wiring[group])
            {
                auto entry = parseJSON(text, JSONOptions.preserveObjectOrder);
                auto owner = wiringField(entry, "controlIdentifier", "control");
                *owner = JSONValue(ids[stringOf(owner)]);
                if (group == "actions" && actionTargetsControl(stringOf(member(entry, "kind"))))
                {
                    auto target = member(entry, "target");
                    string old = stringOf(target);
                    if (auto mapped = old in ids) *target = JSONValue(*mapped);
                    else if (old.length && findIdentifier(old) == size_t.max)
                    {
                        error ~= "Skipped unresolved control target '" ~ old ~ "'. ";
                        continue;
                    }
                }
                result ~= entry;
            }
            if (result.length) setMember(document, group, JSONValue(result));
        }
        reindex();
        foreach (id; rootIds) copies ~= findIdentifier(id);
        return copies[0];
    }

    /// Copies `row` with fresh identifiers and puts the copy right after it. Returns the copy's row.
    size_t duplicate(size_t row, out string error)
    {
        if (row >= nodes.length || nodes[row].parent == size_t.max)
        {
            error = "Select a control other than the root to duplicate.";
            return size_t.max;
        }
        JSONValue copy = parseJSON(prettyJson(*controlAt(row)), JSONOptions.preserveObjectOrder);
        renameCopies(copy);
        size_t parent = nodes[row].parent;
        size_t[] parentPath = nodes[parent].path.dup;
        size_t inserted = insertChild(parent, nodes[row].path[$ - 1] + 1, copy);
        reindex();
        return find(parentPath ~ inserted);
    }

    /// Removes `row` and everything in it, and the bindings of the removed controls. Returns the
    /// row to select afterwards: the next sibling, else the previous one, else the container.
    size_t remove(size_t row, out string error)
    {
        if (row >= nodes.length || nodes[row].parent == size_t.max)
        {
            error = "The root control cannot be deleted.";
            return size_t.max;
        }
        string[] removed;
        foreach (index, node; nodes)
        {
            if (index == row || isInside(index, row))
            {
                if (node.identifier.length != 0)
                {
                    removed ~= node.identifier;
                }
            }
        }
        size_t parent = nodes[row].parent;
        size_t[] parentPath = nodes[parent].path.dup;
        size_t position = nodes[row].path[$ - 1];
        JSONValue* children = member(*controlAt(parent), "children");
        JSONValue[] kept = children.array[0 .. position] ~ children.array[position + 1 .. $];
        *children = JSONValue(kept);
        foreach (identifier; removed)
        {
            updateWiring(identifier, null);
        }
        reindex();
        if (position < kept.length)
        {
            return find(parentPath ~ position);
        }
        return position > 0 ? find(parentPath ~ (position - 1)) : find(parentPath);
    }

    /// Moves `row` one place earlier (`delta` -1) or later (+1) among its siblings. Returns its new row.
    size_t move(size_t row, int delta, out string error)
    {
        if (row >= nodes.length || nodes[row].parent == size_t.max)
        {
            error = "The root control cannot move.";
            return size_t.max;
        }
        size_t parent = nodes[row].parent;
        size_t[] parentPath = nodes[parent].path.dup;
        size_t position = nodes[row].path[$ - 1];
        JSONValue* children = member(*controlAt(parent), "children");
        long target = cast(long) position + delta;
        if (target < 0 || target >= cast(long) children.array.length)
        {
            error = delta < 0 ? "Already first in its container." : "Already last in its container.";
            return row;
        }
        JSONValue[] items = children.array.dup;
        JSONValue moving = items[position];
        items[position] = items[cast(size_t) target];
        items[cast(size_t) target] = moving;
        *children = JSONValue(items);
        reindex();
        return find(parentPath ~ cast(size_t) target);
    }

    /// Moves `row` to the end of `container`, as a drop onto a row or column does. Returns its new row.
    size_t moveInto(size_t row, size_t container, out string error)
    {
        if (row >= nodes.length || container >= nodes.length || nodes[row].parent == size_t.max)
        {
            error = "Nothing to move.";
            return size_t.max;
        }
        if (!nodes[container].container)
        {
            error = kindLabel(nodes[container].kind) ~ " does not hold controls.";
            return row;
        }
        if (container == row || isInside(container, row))
        {
            error = "A control cannot move into itself.";
            return row;
        }
        if (nodes[row].parent == container)
        {
            return row;
        }
        JSONValue moving = parseJSON(prettyJson(*controlAt(row)), JSONOptions.preserveObjectOrder);
        string identifier = nodes[row].identifier;
        // Insert first: removing first could shift the container's own path.
        size_t[] containerPath = nodes[container].path.dup;
        size_t[] rowPath = nodes[row].path.dup;
        size_t inserted = insertChild(container, size_t.max, moving);
        size_t parentRow = nodes[row].parent;
        JSONValue* children = member(*controlAt(parentRow), "children");
        size_t position = rowPath[$ - 1];
        *children = JSONValue(children.array[0 .. position] ~ children.array[position + 1 .. $]);
        // A container after the moved control among the same siblings has moved up by one.
        if (containerPath.length >= rowPath.length && containerPath[0 .. rowPath.length - 1] == rowPath[0 .. $ - 1] &&
            containerPath[rowPath.length - 1] > position)
        {
            --containerPath[rowPath.length - 1];
        }
        reindex();
        size_t found = find(containerPath ~ inserted);
        if (found == size_t.max && identifier.length != 0)
        {
            found = findIdentifier(identifier);
        }
        return found;
    }

    /// Renames `row`, keeping its bindings. Refuses an empty or duplicate identifier.
    bool setIdentifier(size_t row, string identifier, out string error)
    {
        identifier = identifier.strip;
        if (row >= nodes.length)
        {
            return false;
        }
        if (identifier == nodes[row].identifier)
        {
            return true;
        }
        if (identifier.length == 0)
        {
            error = "A control needs an identifier.";
            return false;
        }
        if (findIdentifier(identifier) != size_t.max)
        {
            error = "Another control is already called '" ~ identifier ~ "'.";
            return false;
        }
        string previous = nodes[row].identifier;
        setMember(*controlAt(row), "identifier", JSONValue(identifier));
        updateWiring(previous, identifier);
        reindex();
        return true;
    }

    /// Sets the text of `row`: a text field's placeholder, otherwise its `text`. An empty text is
    /// removed from the file.
    void setText(size_t row, string text)
    {
        JSONValue* control = controlAt(row);
        if (control is null)
        {
            return;
        }
        if (nodes[row].kind == "textField")
        {
            JSONValue* field = member(*control, "textField");
            if (field is null)
            {
                if (text.length == 0)
                {
                    return;
                }
                setMember(*control, "textField", parseJSON(`{}`, JSONOptions.preserveObjectOrder));
                field = member(*control, "textField");
            }
            if (text.length == 0)
            {
                removeMember(*field, "placeholder");
            }
            else
            {
                setMember(*field, "placeholder", JSONValue(text));
            }
        }
        else if (text.length == 0)
        {
            removeMember(*control, "text");
        }
        else
        {
            setMember(*control, "text", JSONValue(text));
        }
        reindex();
    }

    private static JSONValue* wiringField(ref JSONValue entry, string name, string aliasName)
    {
        auto field = member(entry, name);
        return field is null ? member(entry, aliasName) : field;
    }

    private static ButtonAction activation(string group, ref JSONValue entry, string identifier)
    {
        if (identifier.length == 0 ||
            stringOf(wiringField(entry, "controlIdentifier", "control")) != identifier)
        {
            return ButtonAction.init;
        }
        auto trigger = wiringField(entry, "triggerEvent", "event");
        if (trigger !is null && stringOf(trigger) != "activated")
        {
            return ButtonAction.init;
        }
        if (group != "actions")
        {
            return ButtonAction("handler", stringOf(wiringField(entry, "scriptIdentifier", "script")),
                stringOf(wiringField(entry, "handlerFunction", "handler")));
        }
        string kind = stringOf(member(entry, "kind"));
        if (kind == "handler")
            return ButtonAction(kind, stringOf(member(entry, "target")), stringOf(member(entry, "value")));
        if (kind == "quit" || kind == "back")
        {
            return ButtonAction(kind);
        }
        if (actionUsesScreen(kind))
        {
            return ButtonAction(kind, stringOf(member(entry, "screen")));
        }
        if (flowActionKinds.canFind(kind))
        {
            return ButtonAction(kind, stringOf(member(entry, "target")), "", stringOf(member(entry, "value")));
        }
        return ButtonAction.init;
    }

    private struct ClickEntry
    {
        ButtonAction action;
        JSONValue raw;
        string group;
    }

    // Legacy handlers run after the actions array. Preserve the original entry when moving it.
    private ClickEntry[] clickEntries(size_t row)
    {
        ClickEntry[] result;
        if (!isButton(row) || !nodes[row].identifier.length)
            return result;
        foreach (group; ["actions", "scriptHandlers", "handlers"])
        {
            auto entries = member(document, group);
            if (entries is null || entries.type != JSONType.array)
                continue;
            foreach (ref entry; entries.array)
            {
                auto action = activation(group, entry, nodes[row].identifier);
                if (action.kind.length)
                    result ~= ClickEntry(action, entry, group);
            }
        }
        return result;
    }

    /// Number of editable activations, excluding gameplay inputs and other events.
    size_t buttonActionCount(size_t row)
    {
        return clickEntries(row).length;
    }

    ButtonAction buttonAction(size_t row, size_t index = 0)
    {
        auto entries = clickEntries(row);
        return index < entries.length ? entries[index].action : ButtonAction.init;
    }

    /// Replace or remove one step. The position past the last step appends a new action.
    bool setButtonAction(size_t row, ButtonAction action, out string error, size_t index = 0)
    {
        import std.algorithm.mutation : remove;
        auto entries = clickEntries(row);
        if (index > entries.length)
            return false;
        if (!action.kind.length)
        {
            if (index == entries.length)
                return false;
            entries = entries.remove(index);
        }
        else if (index == entries.length)
            entries ~= ClickEntry(action);
        else
            entries[index] = ClickEntry(action);
        return writeClickEntries(row, entries, error);
    }

    /// Move a single activation without modifying bindings or other event wiring.
    bool moveButtonAction(size_t row, size_t index, size_t destination, out string error)
    {
        import std.algorithm.mutation : swap;
        auto entries = clickEntries(row);
        if (index >= entries.length || destination >= entries.length || index == destination)
            return false;
        while (index != destination)
        {
            size_t next = index < destination ? index + 1 : index - 1;
            swap(entries[index], entries[next]);
            index = next;
        }
        return writeClickEntries(row, entries, error);
    }

    private bool writeClickEntries(size_t row, ClickEntry[] steps, out string error)
    {
        if (!isButton(row) || !nodes[row].identifier.length)
        {
            error = "Give the button an identifier first.";
            return false;
        }
        string identifier = nodes[row].identifier;
        foreach (group; ["actions", "scriptHandlers", "handlers"])
        {
            auto entries = member(document, group);
            if (entries !is null && entries.type != JSONType.array)
            {
                error = "Expected an array for " ~ group ~ ".";
                return false;
            }
        }

        string legacy = member(document, "scriptHandlers") is null && member(document, "handlers") !is null ?
            "handlers" : "scriptHandlers";
        foreach (ref step; steps)
        {
            // A handler inside a sequence needs a position in the same ordered array as UI Flow.
            bool separate = steps.length == 1 && step.action.kind == "handler" && step.group != "actions";
            string destination = separate ? legacy : "actions";
            if (step.group == destination)
                continue;
            auto action = step.action;
            auto entry = parseJSON("{}", JSONOptions.preserveObjectOrder);
            setMember(entry, "controlIdentifier", JSONValue(identifier));
            if (separate)
            {
                setMember(entry, "scriptIdentifier", JSONValue(action.target));
                setMember(entry, "handlerFunction", JSONValue(action.handler));
            }
            else
            {
                setMember(entry, "kind", JSONValue(action.kind));
                if (action.target.length && (actionUsesScreen(action.kind) ||
                    actionUsesTargetDropdown(action.kind) || action.kind == "handler"))
                    setMember(entry, actionUsesScreen(action.kind) ? "screen" : "target", JSONValue(action.target));
                if (action.kind == "setState" || action.kind == "handler")
                    setMember(entry, "value", JSONValue(action.kind == "handler" ? action.handler : action.value));
            }
            step.raw = entry;
            step.group = destination;
        }

        foreach (group; ["actions", "scriptHandlers", "handlers"])
        {
            auto entries = member(document, group);
            JSONValue[] kept;
            size_t cursor;
            if (entries !is null)
            {
                foreach (ref entry; entries.array)
                {
                    if (!activation(group, entry, identifier).kind.length)
                        kept ~= entry;
                    else if (cursor < steps.length && steps[cursor].group == group)
                        kept ~= steps[cursor++].raw;
                }
            }
            foreach (step; steps[cursor .. $])
                if (step.group == group)
                    kept ~= step.raw;
            if (kept.length)
                setMember(document, group, JSONValue(kept));
            else if (entries !is null && entries.array.length)
                removeMember(document, group);
        }
        return true;
    }

    private void updateWiring(string previous, string identifier, bool duplicate = false)
    {
        if (previous.length == 0)
        {
            return;
        }
        foreach (group; wiringGroups)
        {
            auto entries = member(document, group);
            if (entries is null || entries.type != JSONType.array)
            {
                continue;
            }
            JSONValue[] updated;
            foreach (ref entry; entries.array)
            {
                if (group == "actions" && !duplicate)
                {
                    string actionKind = stringOf(member(entry, "kind"));
                    auto target = member(entry, "target");
                    if (actionTargetsControl(actionKind) && target !is null && stringOf(target) == previous)
                    {
                        *target = JSONValue(identifier);
                    }
                }
                auto control = wiringField(entry, "controlIdentifier", "control");
                if (stringOf(control) == previous)
                {
                    if (identifier.length == 0)
                    {
                        continue;
                    }
                    if (duplicate && group != "bindings" && activation(group, entry, previous).kind.length != 0)
                    {
                        auto copy = parseJSON(prettyJson(entry), JSONOptions.preserveObjectOrder);
                        *wiringField(copy, "controlIdentifier", "control") = JSONValue(identifier);
                        updated ~= copy;
                    }
                    else if (!duplicate)
                    {
                        *control = JSONValue(identifier);
                    }
                }
                updated ~= entry;
            }
            if (updated.length == 0 && entries.array.length != 0)
            {
                removeMember(document, group);
            }
            else
            {
                *entries = JSONValue(updated);
            }
        }
    }

    /// The binding of `row` as the Property Inspector shows it: `setting:<id>` for a setting,
    /// `script:<name>` for a script value, `<component type>:<property>` for a component property,
    /// or empty.
    string binding(size_t row)
    {
        if (row >= nodes.length || nodes[row].identifier.length == 0)
        {
            return null;
        }
        JSONValue* entry = bindingEntry(nodes[row].identifier);
        if (entry is null)
        {
            return null;
        }
        string kind = stringOf(member(*entry, "targetKind"));
        string property = stringOf(member(*entry, "property"));
        string setting = stringOf(member(*entry, "settingIdentifier"));
        if (setting.length != 0)
        {
            return "setting:" ~ setting;
        }
        if (kind == "scriptValue")
        {
            return "script:" ~ property;
        }
        string component = stringOf(member(*entry, "componentType"));
        return component.length != 0 ? component ~ ":" ~ property : property;
    }

    /// Sets the binding of `row` from the Property Inspector's text (see `binding`). Empty text
    /// removes it. A control needs an identifier to be bound.
    bool setBinding(size_t row, string text, out string error)
    {
        text = text.strip;
        if (row >= nodes.length)
        {
            return false;
        }
        if (nodes[row].identifier.length == 0)
        {
            error = "Give the control an identifier before binding it.";
            return false;
        }
        if (text == binding(row))
        {
            return true;
        }
        if (text.length == 0)
        {
            setBindingEntry(nodes[row].identifier, null);
            return true;
        }
        JSONValue entry = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
        setMember(entry, "controlIdentifier", JSONValue(nodes[row].identifier));
        if (text.startsWith("setting:"))
        {
            setMember(entry, "targetKind", JSONValue("configuration"));
            setMember(entry, "settingIdentifier", JSONValue(text["setting:".length .. $].strip));
        }
        else if (text.startsWith("script:"))
        {
            setMember(entry, "targetKind", JSONValue("scriptValue"));
            setMember(entry, "property", JSONValue(text["script:".length .. $].strip));
        }
        else
        {
            ptrdiff_t colon = -1;
            foreach_reverse (index, character; text)
            {
                if (character == ':')
                {
                    colon = index;
                    break;
                }
            }
            if (colon <= 0 || colon + 1 >= text.length)
            {
                error = "Write a binding as component.type:property, setting:identifier or script:name.";
                return false;
            }
            setMember(entry, "targetKind", JSONValue("componentProperty"));
            setMember(entry, "componentType", JSONValue(text[0 .. colon].strip));
            setMember(entry, "property", JSONValue(text[colon + 1 .. $].strip));
        }
        if (JSONValue* existing = bindingEntry(nodes[row].identifier))
        {
            // Keep the members the Designer does not edit, such as the direction.
            foreach (key; ["targetKind", "settingIdentifier", "componentType", "property"])
            {
                removeMember(*existing, key);
            }
            foreach (item; entry.orderedObject)
            {
                setMember(*existing, item.key, item.value);
            }
        }
        else
        {
            setBindingEntry(nodes[row].identifier, &entry);
        }
        return true;
    }

    private JSONValue* bindingEntry(string identifier)
    {
        JSONValue* bindings = member(document, "bindings");
        if (bindings is null || bindings.type != JSONType.array)
        {
            return null;
        }
        foreach (ref binding; bindings.array)
        {
            JSONValue* control = member(binding, "controlIdentifier");
            if (control !is null && control.type == JSONType.string && control.str == identifier)
            {
                return &binding;
            }
        }
        return null;
    }

    /// Replaces the binding of `identifier` with `entry`, or removes it when `entry` is null.
    private void setBindingEntry(string identifier, JSONValue* entry)
    {
        JSONValue* bindings = member(document, "bindings");
        if (bindings is null || bindings.type != JSONType.array)
        {
            if (entry is null)
            {
                return;
            }
            setMember(document, "bindings", JSONValue(cast(JSONValue[]) []));
            bindings = member(document, "bindings");
        }
        JSONValue[] kept;
        foreach (binding; bindings.array)
        {
            JSONValue* control = member(binding, "controlIdentifier");
            if (control is null || control.type != JSONType.string || control.str != identifier)
            {
                kept ~= binding;
            }
        }
        if (entry !is null)
        {
            kept ~= *entry;
        }
        if (kept.length == 0)
        {
            removeMember(document, "bindings");
        }
        else
        {
            *bindings = JSONValue(kept);
        }
    }

    /// True when row `index` lies somewhere inside row `ancestor`.
    bool isInside(size_t index, size_t ancestor) const
    {
        for (size_t at = index < nodes.length ? nodes[index].parent : size_t.max; at != size_t.max;
            at = nodes[at].parent)
        {
            if (at == ancestor)
            {
                return true;
            }
        }
        return false;
    }

    private JSONValue* controlAt(size_t row)
    {
        if (row >= nodes.length)
        {
            return null;
        }
        JSONValue* control = member(document, "root");
        foreach (step; nodes[row].path)
        {
            control = &member(*control, "children").array[step];
        }
        return control;
    }

    /// Puts `control` among the children of row `container` at `position` (the end when past it).
    /// Returns the index it landed at.
    private size_t insertChild(size_t container, size_t position, JSONValue control)
    {
        JSONValue* parent = controlAt(container);
        JSONValue* children = member(*parent, "children");
        if (children is null || children.type != JSONType.array)
        {
            setMember(*parent, "children", JSONValue(cast(JSONValue[]) []));
            children = member(*parent, "children");
        }
        JSONValue[] items = children.array;
        if (position > items.length)
        {
            position = items.length;
        }
        *children = JSONValue(items[0 .. position] ~ control ~ items[position .. $]);
        return position;
    }

    private string uniqueIdentifier(string base)
    {
        bool[string] used;
        foreach (node; nodes)
        {
            used[node.identifier] = true;
        }
        if ((base in used) is null)
        {
            return base;
        }
        for (size_t suffix = 2;; ++suffix)
        {
            string candidate = base ~ "-" ~ suffix.to!string;
            if ((candidate in used) is null)
            {
                used[candidate] = true;
                return candidate;
            }
        }
    }

    /// Gives every control in `copy` an identifier no control in the file has.
    private void renameCopies(ref JSONValue copy)
    {
        JSONValue* identifier = member(copy, "identifier");
        if (identifier !is null && identifier.type == JSONType.string && identifier.str.length != 0)
        {
            string fresh = uniqueIdentifier(identifier.str ~ "-copy");
            updateWiring(identifier.str, fresh, true);
            *identifier = JSONValue(fresh);
            nodes ~= InterfaceNode(size_t.max, 0, null, null, fresh);
        }
        JSONValue* children = member(copy, "children");
        if (children !is null && children.type == JSONType.array)
        {
            foreach (ref child; children.array)
            {
                renameCopies(child);
            }
        }
    }
}

private JSONValue newControl(string kind, string identifier)
{
    JSONValue control = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(control, "kind", JSONValue(kind));
    setMember(control, "identifier", JSONValue(identifier));
    switch (kind)
    {
        case "button":
            setMember(control, "text", JSONValue("Button"));
            break;
        case "label":
            setMember(control, "text", JSONValue("Label"));
            break;
        case "checkbox":
            setMember(control, "text", JSONValue("Checkbox"));
            break;
        case "textField":
            setMember(control, "textField", parseJSON(`{"placeholder": "Text"}`, JSONOptions.preserveObjectOrder));
            break;
        case "row":
        case "column":
            setMember(control, "gap", JSONValue(8));
            setMember(control, "children", JSONValue(cast(JSONValue[]) []));
            break;
        default:
            break;
    }
    return control;
}

private string displayText(ref JSONValue control)
{
    if (stringOf(member(control, "kind")) == "textField")
    {
        JSONValue* field = member(control, "textField");
        string placeholder = field is null ? null : stringOf(member(*field, "placeholder"));
        if (placeholder.length != 0)
        {
            return placeholder;
        }
    }
    return stringOf(member(control, "text"));
}

private string stringOf(const(JSONValue)* value)
{
    return value !is null && value.type == JSONType.string ? value.str : null;
}

private double numberOr(const(JSONValue)* value, double fallback)
{
    if (value is null)
    {
        return fallback;
    }
    switch (value.type)
    {
        case JSONType.integer: return value.integer;
        case JSONType.uinteger: return value.uinteger;
        case JSONType.float_: return value.floating;
        default: return fallback;
    }
}

// --- Preview layout ---

/// One control of the preview, in the interface's reference coordinates.
struct PreviewBox
{
    /// False for a hidden control the selection does not reveal; it is neither drawn nor hit.
    bool shown;
    double x = 0;
    double y = 0;
    double width = 0;
    double height = 0;
    string kind;
    string text;
    double fontSize = 16;
    double paddingX = 0;
    double paddingY = 0;
    double iconGap = 8;
    /// RGBA, from the style's normal state; `hasTextColor` and `hasBackground` say whether set.
    float[4] textColor = [0.92f, 0.93f, 0.96f, 1];
    bool hasTextColor;
    float[4] background = [0, 0, 0, 0];
    bool hasBackground;
    ButtonPaint button;
    bool icon;
    /// The `icon` or `image` resource, as the file writes it (`content://@asset:...`).
    string iconResource;
    /// True for an `image`, which fills the control; an `icon` keeps its icon size.
    bool image;
    /// SVG or image skins for the previewed state, in drawing order.
    PreviewSkin[] skins;
    PreviewSkin focusSkin;
    /// The style's font resource; empty for the theme font.
    string font;
    bool hasTextShadow;
    float[4] shadowColor = [0, 0, 0, 0.5f];
    double shadowX = 0;
    double shadowY = 0;
    double shadowBlur = 0;
    double iconWidth = 0;
    double iconHeight = 0;
    bool centered;
    /// Hidden in the file, shown because the selection is inside it, or because the file hides
    /// everything it would draw.
    bool revealed;
    /// On the root's box: the file hides every control that draws, as a game's interface often does
    /// until its scripts show a menu or HUD, so the preview shows them all.
    bool allRevealed;
}

/// SVG or image artwork drawn over part of a control.
struct PreviewSkin
{
    /// `background`, `track`, `trackContent`, `indicator`, `thumb` or another artwork layer.
    string layer = "background";
    string resource;
    string elementId;
    /// `stretch`, `contain`, `cover`, `natural` or `nineSlice`.
    string sizing = "stretch";
    /// Left, top, right, bottom.
    double[4] nineSlice = [0, 0, 0, 0];
}

/// Skin layers drawn at rest.
private enum string[] restingLayers = ["background", "track", "trackContent", "indicator", "thumb"];

/// Background and focus artwork a button shows in `buttonStates[index]`. Hover, Pressed and
/// Disabled fall back to Normal. Focused keeps the Normal background and adds the focus layer.
package void buttonSampleArtwork(const PreviewSkin[] assigned, size_t index, out PreviewSkin background,
    out PreviewSkin focus)
{
    background = PreviewSkin.init;
    focus = PreviewSkin.init;
    if (index >= buttonStates.length || assigned.length < buttonStates.length)
    {
        return;
    }
    if (buttonStates[index] == "focus")
    {
        background = assigned[0];
        focus = assigned[2];
        focus.layer = "focus";
        return;
    }
    background = assigned[index].resource.length != 0 ? assigned[index] : assigned[0];
}

/// The file a `content://@category:path` reference names beneath the project's source root, the
/// way the Designer's `game` resource provider resolves it; null for one outside the root.
string contentPath(string sourceRoot, string reference)
{
    import std.path : buildNormalizedPath;
    import std.string : indexOf;

    string value = reference;
    if (value.startsWith("content://"))
    {
        value = value["content://".length .. $];
    }
    else if (value.canFind("://"))
    {
        return null;
    }
    string category = "scene";
    if (value.length > 1 && value[0] == '@')
    {
        ptrdiff_t colon = value.indexOf(':');
        if (colon <= 1)
        {
            return null;
        }
        category = value[1 .. colon];
        value = value[colon + 1 .. $];
    }
    if (sourceRoot.length == 0 || value.length == 0 || value.canFind("..") || value[0] == '/')
    {
        return null;
    }
    return buildNormalizedPath(sourceRoot, category, value);
}

/// Measures `text` at `size` logical pixels; the preview's canvas uses the renderer's font.
/// `font` is the style's font resource, empty for the theme font.
alias TextMeasure = double delegate(string text, double size, string font);

/// A rough width for `text` when no renderer is at hand: an average glyph of 0.55 em.
double estimateTextWidth(string text, double size, string font = null)
{
    import std.utf : count;
    return count(text) * size * 0.55;
}

/// What the Designer can see of one control's placement.
package struct PreviewSize
{
    UiSizeKind kind;
    double value = 0;
}

package enum UiSizeKind { content, fixed, percent, fill }

package struct PreviewPlacement
{
    PreviewSize width;
    PreviewSize height;
    double gap = 0;
    double padding = 0;
    string paneHorizontal = "start";
    string paneVertical = "start";
    bool absolute;
    double x = 0;
    double y = 0;
    string horizontal;
    string vertical;
    bool reserveHidden;
}

private JSONValue* placementMember(ref JSONValue place, string name, string aliasKey)
{
    auto field = member(place, name);
    return field is null ? member(place, aliasKey) : field;
}

private PreviewPlacement readPlacement(ref JSONValue control)
{
    PreviewPlacement placement;
    if (JSONValue* place = member(control, "placement"))
    {
        placement.width = sizeOf(placementMember(*place, "width", "w"));
        placement.height = sizeOf(placementMember(*place, "height", "h"));
        placement.absolute = boolOr(placementMember(*place, "absolute", "abs"), false);
        placement.x = numberOr(member(*place, "x"), 0);
        placement.y = numberOr(member(*place, "y"), 0);
        placement.horizontal = stringOf(placementMember(*place, "horizontal", "ah"));
        placement.vertical = stringOf(placementMember(*place, "vertical", "av"));
        placement.reserveHidden = boolOr(member(*place, "reserveHidden"), false);
    }
    placement.gap = numberOr(member(control, "gap"), 0);
    placement.padding = numberOr(member(control, "padding"), 0);
    if (auto horizontal = member(control, "paneHorizontal"))
    {
        placement.paneHorizontal = stringOf(horizontal);
    }
    if (auto vertical = member(control, "paneVertical"))
    {
        placement.paneVertical = stringOf(vertical);
    }
    return placement;
}

/// Lays the interface out at its reference size the way its rows, columns and panes stack their
/// controls: each child gets its fixed, percent or content size, and fill children share the
/// space left on the main axis. Hidden controls take no space unless the selection is inside them.
/// Returns one box a row of `document.nodes`.
PreviewBox[] layoutInterface(InterfaceDocument document, size_t selected, TextMeasure measure,
    bool showHidden = false, size_t buttonPreview = 0)
{
    auto layout = PreviewLayout(document, selected, measure);
    layout.buttonPreview = buttonPreview;
    layout.showHidden = showHidden;
    return layout.run();
}

private struct PreviewLayout
{
    InterfaceDocument document;
    size_t selected;
    TextMeasure measure;
    bool showHidden;
    size_t buttonPreview;
    PreviewBox[] boxes;
    PreviewPlacement[] placements;
    size_t[][] children;
    bool[] visible;

    this(InterfaceDocument document, size_t selected, TextMeasure measure)
    {
        this.document = document;
        this.selected = selected;
        this.measure = measure is null ? toDelegate(&estimateTextWidth) : measure;
    }

    PreviewBox[] run()
    {
        size_t count = document.nodes.length;
        boxes = new PreviewBox[count];
        placements = new PreviewPlacement[count];
        children = new size_t[][count];
        visible = new bool[count];
        foreach (row; 0 .. count)
        {
            JSONValue* control = document.controlAt(row);
            describe(row, *control);
            if (document.nodes[row].parent != size_t.max)
            {
                children[document.nodes[row].parent] ~= row;
            }
        }
        // A file whose every drawn control starts hidden would preview as an empty screen, so then
        // everything is shown, marked as hidden.
        if (count != 0 && !drawsAnything())
        {
            foreach (row; 0 .. count)
            {
                if (!visible[row])
                {
                    visible[row] = true;
                    boxes[row].revealed = true;
                }
            }
            boxes[0].allRevealed = true;
        }
        // The selection and every control around it are shown even when the file hides them.
        for (size_t at = selected; at < count; at = document.nodes[at].parent)
        {
            if (!visible[at])
            {
                visible[at] = true;
                boxes[at].revealed = true;
            }
        }
        if (count == 0)
        {
            return boxes;
        }
        double[2] reference = document.referenceSize();
        double width = resolve(placements[0].width, reference[0], contentWidth(0), reference[0]);
        double height = resolve(placements[0].height, reference[1], contentHeight(0), reference[1]);
        arrange(0, placements[0].absolute ? placements[0].x : 0, placements[0].absolute ? placements[0].y : 0,
            width, height, true);
        return boxes;
    }

    /// True when some control other than a row, column or pane is shown with all its parents.
    private bool drawsAnything()
    {
        foreach (row, node; document.nodes)
        {
            if (["row", "column", "pane", "tabs"].canFind(node.kind))
            {
                continue;
            }
            bool shown = true;
            for (size_t at = row; at != size_t.max && shown; at = document.nodes[at].parent)
            {
                shown = visible[at];
            }
            if (shown)
            {
                return true;
            }
        }
        return false;
    }

    private void describe(size_t row, ref JSONValue control)
    {
        PreviewBox box;
        box.kind = document.nodes[row].kind;
        // Sulfur's flat labels still have the theme's content insets and minimum size.
        if (box.kind == "label")
        {
            box.fontSize = 14;
            box.paddingX = 12;
            box.paddingY = 6;
            box.iconGap = 6;
        }
        box.text = document.nodes[row].text;
        visible[row] = showHidden || boolOr(member(control, "visible"), true);
        string iconPath = stringOf(member(control, "icon"));
        string imagePath = stringOf(member(control, "image"));
        box.icon = iconPath.length != 0 || imagePath.length != 0;
        box.image = iconPath.length == 0 && imagePath.length != 0;
        box.iconResource = iconPath.length != 0 ? iconPath : imagePath;
        size_t stateIndex = row == selected && box.kind == "button" && buttonPreview < buttonStates.length ?
            buttonPreview : 0;
        if (row != selected && box.kind == "button" && !boolOr(member(control, "enabled"), true))
        {
            stateIndex = buttonStates.length - 1;
        }
        string previewState = buttonStates[stateIndex];
        if (JSONValue* skins = member(control, "skins"))
        {
            if (skins.type == JSONType.array)
            {
                foreach (ref skin; skins.array)
                {
                    PreviewSkin entry;
                    entry.layer = stringOf(member(skin, "layer"));
                    entry.layer = entry.layer.length == 0 ? "background" : entry.layer;
                    string appearance = stringOf(member(skin, "appearance"));
                    bool activeSkin = stateIndex != 0 && entry.layer == "background" && appearance == previewState;
                    bool focusSkin = previewState == "focus" && entry.layer == "focus";
                    if ((!focusSkin && !activeSkin && (!restingLayers.canFind(entry.layer) ||
                        (appearance.length != 0 && appearance != "normal"))) || boolOr(member(skin, "selected"), false))
                    {
                        continue;
                    }
                    entry.resource = stringOf(member(skin, "resource"));
                    entry.elementId = stringOf(member(skin, "elementId"));
                    string sizing = stringOf(member(skin, "sizing"));
                    entry.sizing = sizing.length == 0 ? "stretch" : sizing;
                    if (JSONValue* slice = member(skin, "nineSlice"))
                    {
                        entry.nineSlice = [numberOr(member(*slice, "left"), 0), numberOr(member(*slice, "top"), 0),
                            numberOr(member(*slice, "right"), 0), numberOr(member(*slice, "bottom"), 0)];
                    }
                    if (entry.resource.length != 0)
                    {
                        if (activeSkin)
                        {
                            box.skins = [entry];
                        }
                        else if (focusSkin)
                        {
                            box.focusSkin = entry;
                        }
                        else if (box.kind != "button" || box.skins.length == 0)
                        {
                            box.skins ~= entry;
                        }
                    }
                }
            }
        }
        string skin = stringOf(member(control, "skin"));
        if (skin.length != 0 && (box.kind != "button" || box.skins.length == 0))
        {
            PreviewSkin entry;
            entry.resource = skin;
            if (row == 0 && document.supportsBackground())
            {
                // Respect the SVG's viewBox. Raster backgrounds cover the pane without distortion.
                entry.sizing = skin.toLower().endsWith(".svg") ? "contain" : "cover";
            }
            box.skins = entry ~ box.skins;
        }
        box.iconWidth = numberOr(member(control, "iconWidth"), box.icon ? 24 : 0);
        box.iconHeight = numberOr(member(control, "iconHeight"), box.iconWidth);
        if (JSONValue* style = member(control, "style"))
        {
            JSONValue* states = member(*style, "states");
            if (states !is null && states.type == JSONType.array)
            {
                foreach (ref state; states.array)
                {
                    if (!normalState(state))
                    {
                        continue;
                    }
                    box.fontSize = numberOr(member(state, "fontSize"), box.fontSize);
                    if (box.kind == "label" && (member(state, "paddingX") !is null ||
                        member(state, "paddingY") !is null))
                    {
                        box.paddingX = numberOr(member(state, "paddingX"), 0);
                        box.paddingY = numberOr(member(state, "paddingY"), 0);
                    }
                    string font = stringOf(member(state, "font"));
                    box.font = font.length != 0 ? font : box.font;
                    if (JSONValue* shadow = member(state, "textShadow"))
                    {
                        box.hasTextShadow = parseColor(stringOf(member(*shadow, "color")), box.shadowColor);
                        box.shadowX = numberOr(member(*shadow, "offsetX"), 0);
                        box.shadowY = numberOr(member(*shadow, "offsetY"), 0);
                        box.shadowBlur = numberOr(member(*shadow, "blur"), 0);
                    }
                    box.hasTextColor = parseColor(textColor(member(state, "text")), box.textColor) || box.hasTextColor;
                    box.hasBackground = parseColor(textColor(member(state, "background")), box.background) ||
                        box.hasBackground;
                }
            }
        }
        if (box.kind == "button")
        {
            auto appearance = document.buttonAppearance(row);
            box.button = buttonPaint(appearance, stateIndex);
            box.textColor = box.button.text;
            box.hasTextColor = true;
        }
        box.centered = box.kind == "button";
        boxes[row] = box;
        placements[row] = readPlacement(control);
    }

    /// The children of `row` that take part in its layout.
    private size_t[] flowChildren(size_t row)
    {
        size_t[] result;
        foreach (child; children[row])
        {
            if ((visible[child] || placements[child].reserveHidden) && !placements[child].absolute)
            {
                result ~= child;
            }
        }
        return result;
    }

    private double textHeight(size_t row)
    {
        return boxes[row].fontSize * 1.3;
    }

    private double textWidth(size_t row)
    {
        return boxes[row].text.length == 0 ? 0 : measure(boxes[row].text, boxes[row].fontSize, boxes[row].font);
    }

    double contentWidth(size_t row)
    {
        PreviewBox box = boxes[row];
        double icon = box.icon ? box.iconWidth + (box.text.length != 0 ? box.iconGap : 0) : 0;
        switch (box.kind)
        {
            case "label": return max(34.0, textWidth(row) + icon + 2 * box.paddingX);
            case "button": return max(textWidth(row) + icon + 28, 32);
            case "textField": return max(textWidth(row) + 16, 180);
            case "checkbox":
            case "radioButton":
            case "toggleSwitch": return box.fontSize + 8 + textWidth(row);
            case "slider":
            case "progress": return 160;
            case "dropdown": return max(textWidth(row) + 40, 140);
            case "row":
            case "column":
            case "pane":
            case "tabs":
                return containerContent(row, true);
            default: return 40;
        }
    }

    double contentHeight(size_t row)
    {
        PreviewBox box = boxes[row];
        double text = box.text.length != 0 || box.kind != "label" ? textHeight(row) : 0;
        double icon = box.icon ? box.iconHeight : 0;
        switch (box.kind)
        {
            case "label": return max(34.0, max(text, icon) + 2 * box.paddingY);
            case "button":
            case "textField":
            case "dropdown": return max(max(text, icon) + 12, 32);
            case "checkbox":
            case "radioButton":
            case "toggleSwitch": return max(text, box.fontSize + 4);
            case "slider": return 24;
            case "progress": return 16;
            case "row":
            case "column":
            case "pane":
            case "tabs":
                return containerContent(row, false);
            default: return 24;
        }
    }

    /// The content size of a container along x (`horizontal`) or y.
    private double containerContent(size_t row, bool horizontal)
    {
        size_t[] flow = flowChildren(row);
        bool alongMain = (boxes[row].kind == "row") == horizontal && boxes[row].kind != "pane" &&
            boxes[row].kind != "tabs";
        double total = 0;
        foreach (index, child; flow)
        {
            PreviewSize size = horizontal ? placements[child].width : placements[child].height;
            double own = size.kind == UiSizeKind.fixed ? size.value :
                size.kind == UiSizeKind.percent ? 0 : (horizontal ? contentWidth(child) : contentHeight(child));
            if (alongMain)
            {
                total += own + (index == 0 ? 0 : placements[row].gap);
            }
            else
            {
                total = max(total, own);
            }
        }
        return total + 2 * placements[row].padding;
    }

    private double resolve(PreviewSize size, double available, double content, double fillSpace)
    {
        final switch (size.kind)
        {
            case UiSizeKind.content: return content;
            case UiSizeKind.fixed: return size.value;
            case UiSizeKind.percent: return available * size.value / 100;
            case UiSizeKind.fill: return fillSpace;
        }
    }

    private static double alignmentOffset(string alignment, double space)
    {
        if (space <= 0)
        {
            return 0;
        }
        return alignment == "center" ? space / 2 : alignment == "end" ? space : 0;
    }

    private void arrange(size_t row, double x, double y, double width, double height, bool shown)
    {
        shown = shown && visible[row];
        boxes[row].shown = shown;
        boxes[row].x = x;
        boxes[row].y = y;
        boxes[row].width = max(width, 0);
        boxes[row].height = max(height, 0);
        if (children[row].length == 0)
        {
            return;
        }
        double pad = placements[row].padding;
        double innerX = x + pad, innerY = y + pad;
        double innerWidth = max(width - 2 * pad, 0), innerHeight = max(height - 2 * pad, 0);
        string kind = boxes[row].kind;
        size_t[] flow = flowChildren(row);
        if (kind == "row" || kind == "column")
        {
            bool horizontal = kind == "row";
            double mainSpace = horizontal ? innerWidth : innerHeight;
            double used = flow.length > 1 ? placements[row].gap * (flow.length - 1) : 0;
            double available = max(mainSpace - used, 0);
            double weights = 0;
            double[] main = new double[flow.length];
            foreach (index, child; flow)
            {
                PreviewSize size = horizontal ? placements[child].width : placements[child].height;
                if (size.kind == UiSizeKind.fill)
                {
                    weights += size.value > 0 ? size.value : 1;
                    continue;
                }
                main[index] = resolve(size, available, horizontal ? contentWidth(child) : contentHeight(child), 0);
                used += main[index];
            }
            double left = max(mainSpace - used, 0);
            double at = horizontal ? innerX : innerY;
            if (weights == 0)
            {
                at += alignmentOffset(horizontal ? placements[row].paneHorizontal : placements[row].paneVertical, left);
            }
            foreach (index, child; flow)
            {
                PreviewSize size = horizontal ? placements[child].width : placements[child].height;
                if (size.kind == UiSizeKind.fill)
                {
                    main[index] = weights > 0 ? left * (size.value > 0 ? size.value : 1) / weights : 0;
                }
                PreviewSize crossSize = horizontal ? placements[child].height : placements[child].width;
                double crossSpace = horizontal ? innerHeight : innerWidth;
                double cross = resolve(crossSize, crossSpace,
                    horizontal ? contentHeight(child) : contentWidth(child), crossSpace);
                string align_ = horizontal ? placements[child].vertical : placements[child].horizontal;
                if (!align_.length)
                {
                    align_ = horizontal ? placements[row].paneVertical : placements[row].paneHorizontal;
                }
                if (align_ == "stretch" && crossSize.kind == UiSizeKind.content)
                {
                    cross = crossSpace;
                }
                double offset = alignmentOffset(align_, crossSpace - cross);
                if (horizontal)
                {
                    arrange(child, at, innerY + offset, main[index], cross, shown);
                }
                else
                {
                    arrange(child, innerX + offset, at, cross, main[index], shown);
                }
                at += main[index] + placements[row].gap;
            }
        }
        else
        {
            foreach (child; flow)
            {
                double childWidth = resolve(placements[child].width, innerWidth, contentWidth(child), innerWidth);
                double childHeight = resolve(placements[child].height, innerHeight, contentHeight(child), innerHeight);
                string horizontal = placements[child].horizontal, vertical = placements[child].vertical;
                double offsetX = horizontal == "center" ? (innerWidth - childWidth) / 2 :
                    horizontal == "end" ? innerWidth - childWidth : 0;
                double offsetY = vertical == "center" ? (innerHeight - childHeight) / 2 :
                    vertical == "end" ? innerHeight - childHeight : 0;
                arrange(child, innerX + offsetX, innerY + offsetY, childWidth, childHeight, shown);
            }
        }
        foreach (child; children[row])
        {
            if (placements[child].absolute && (visible[child] || placements[child].reserveHidden))
            {
                double childWidth = resolve(placements[child].width, innerWidth, contentWidth(child), innerWidth);
                double childHeight = resolve(placements[child].height, innerHeight, contentHeight(child), innerHeight);
                arrange(child, innerX + placements[child].x, innerY + placements[child].y, childWidth, childHeight, shown);
            }
            else if (!visible[child] && !placements[child].reserveHidden)
            {
                arrange(child, x, y, 0, 0, false);
            }
        }
    }
}

/// The deepest shown box at (`x`, `y`) in reference coordinates, or `size_t.max`. Later rows draw
/// over earlier ones, so they are hit first.
size_t previewHit(const PreviewBox[] boxes, double x, double y)
{
    foreach_reverse (row, box; boxes)
    {
        if (box.shown && x >= box.x && y >= box.y && x < box.x + box.width && y < box.y + box.height)
        {
            return row;
        }
    }
    return size_t.max;
}

private JSONValue sizeJson(const PreviewSize size)
{
    if (size.kind == UiSizeKind.content)
    {
        return JSONValue.init;
    }
    if (size.kind == UiSizeKind.fixed)
    {
        return JSONValue(size.value);
    }
    auto field = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(field, "mode", JSONValue(size.kind.to!string));
    setMember(field, "value", JSONValue(size.value));
    return field;
}

private PreviewSize sizeOf(const(JSONValue)* value)
{
    PreviewSize size;
    if (value is null)
    {
        return size;
    }
    if (value.type == JSONType.integer || value.type == JSONType.uinteger || value.type == JSONType.float_)
    {
        return PreviewSize(UiSizeKind.fixed, numberOr(value, 0));
    }
    if (value.type == JSONType.object)
    {
        JSONValue copy = *value;
        string mode = stringOf(member(copy, "mode"));
        double amount = numberOr(member(copy, "value"), 0);
        switch (mode)
        {
            case "fixed": return PreviewSize(UiSizeKind.fixed, amount);
            case "percent": return PreviewSize(UiSizeKind.percent, amount);
            case "fill": return PreviewSize(UiSizeKind.fill, amount);
            default: return size;
        }
    }
    return size;
}

/// Reads `#rgb`, `#rrggbb` or `#rrggbbaa` into `color`. False leaves it unchanged.
bool parseColor(string text, ref float[4] color)
{
    import std.conv : parse;

    if (text.length < 4 || text[0] != '#')
    {
        return false;
    }
    string digits = text[1 .. $];
    if (digits.length == 3)
    {
        digits = [digits[0], digits[0], digits[1], digits[1], digits[2], digits[2]].idup;
    }
    if (digits.length != 6 && digits.length != 8)
    {
        return false;
    }
    try
    {
        float[4] result = [0, 0, 0, 1];
        foreach (channel; 0 .. digits.length / 2)
        {
            string pair = digits[channel * 2 .. channel * 2 + 2];
            result[channel] = parse!uint(pair, 16) / 255.0f;
        }
        color = result;
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

private bool boolOr(const(JSONValue)* value, bool fallback)
{
    if (value is null)
    {
        return fallback;
    }
    if (value.type == JSONType.true_)
    {
        return true;
    }
    return value.type == JSONType.false_ ? false : fallback;
}

private double max(double a, double b)
{
    return a > b ? a : b;
}

enum MotionHandle { none, start, end }

struct MotionEndpoint
{
    MotionHandle handle;
    double x;
    double y;
    double width;
    double height;
    double tagX;
    double tagY;
    double tagWidth;
    double tagHeight;
}

/// Computes the canvas rectangles and handle tags for a control's motion Start and End offsets
/// relative to its base layout box (`box.x`, `box.y`).
MotionEndpoint[] motionEndpoints(const PreviewBox box, const UiMotion path, double scale)
{
    double safeScale = scale > 0.01 ? scale : 0.01;
    double tagHeight = 16 / safeScale;
    double startTagWidth = 42 / safeScale;
    double endTagWidth = 34 / safeScale;
    double startX = box.x + path.startX;
    double startY = box.y + path.startY;
    double endX = box.x + path.endX;
    double endY = box.y + path.endY;
    // Place Start above its box and End below (or to the side when overlapping) so both tags stay distinct.
    double startTagY = startY - tagHeight;
    double endTagY = endY + box.height;
    return [
        MotionEndpoint(MotionHandle.start, startX, startY, box.width, box.height,
            startX, startTagY, startTagWidth, tagHeight),
        MotionEndpoint(MotionHandle.end, endX, endY, box.width, box.height,
            endX, endTagY, endTagWidth, tagHeight),
    ];
}

/// Hit-tests motion endpoint tags first, then endpoint boxes that are offset away from the base box.
/// Coordinates are in reference space and are not clamped to the screen frame so offscreen handles work.
MotionHandle hitMotionHandle(const MotionEndpoint[] endpoints, const PreviewBox baseBox, double x, double y)
{
    static bool inside(double px, double py, double rx, double ry, double rw, double rh)
    {
        return px >= rx && py >= ry && px < rx + rw && py < ry + rh;
    }

    foreach_reverse (endpoint; endpoints)
    {
        if (inside(x, y, endpoint.tagX, endpoint.tagY, endpoint.tagWidth, endpoint.tagHeight))
        {
            return endpoint.handle;
        }
    }
    foreach_reverse (endpoint; endpoints)
    {
        if (inside(x, y, endpoint.x, endpoint.y, endpoint.width, endpoint.height) &&
            (endpoint.x != baseBox.x || endpoint.y != baseBox.y) &&
            !inside(x, y, baseBox.x, baseBox.y, baseBox.width, baseBox.height))
        {
            return endpoint.handle;
        }
    }
    return MotionHandle.none;
}

/// One dimension of a control that is resized on the canvas, in design units.
package struct ResizeAxis
{
    bool enabled;
    /// The control has its own X or Y, so either edge can move. Otherwise its container places it.
    bool positioned;
    double size = 0;
    double minimum = 1;
    /// 0 for no limit.
    double maximum = 0;
    /// How far the left or top edge, and the right or bottom edge, move for each unit the control grows:
    /// 0 and 1 at the start of its container, -1 and 0 at the end, -0.5 and 0.5 in the center.
    double startRate = 0;
    double endRate = 1;

    /// Whether the left or top edge can be dragged.
    bool start() const
    {
        return enabled && (positioned || startRate < -0.01);
    }

    /// Whether the right or bottom edge can be dragged.
    bool end() const
    {
        return enabled && (positioned || endRate > 0.01);
    }

    double limited(double value) const
    {
        value = value < minimum ? minimum : value;
        return maximum > 0 && value > maximum ? maximum : value;
    }

    /// The size, and the change of X or Y that keeps the opposite edge in place, after an edge was dragged
    /// by `delta`. Sizes are whole design units unless a limit is not.
    void drag(bool startEdge, double delta, out double newSize, out double shift) const
    {
        import std.math : round;

        newSize = size;
        shift = 0;
        if (delta == 0 || !(startEdge ? start() : end()))
        {
            return;
        }
        double rate = positioned ? 1 : startEdge ? -startRate : endRate;
        newSize = limited(round(size + (startEdge ? -delta : delta) / rate));
        if (positioned && newSize != size)
        {
            shift = -(startEdge ? endRate : startRate) * (newSize - size);
        }
    }
}

/// The edges a resize handle moves. A corner combines two.
package enum ResizeEdge : uint { none = 0, left = 1, right = 2, top = 4, bottom = 8 }

package struct ResizeHandle
{
    uint edges;
    /// The center, in canvas-pane coordinates.
    double x = 0;
    double y = 0;

    /// The direction a resize cursor points in.
    double[2] direction() const
    {
        enum double diagonal = 0.7071;
        bool across = (edges & (ResizeEdge.left | ResizeEdge.right)) != 0;
        bool down = (edges & (ResizeEdge.top | ResizeEdge.bottom)) != 0;
        if (across && down)
        {
            bool falling = ((edges & ResizeEdge.left) != 0) == ((edges & ResizeEdge.top) != 0);
            return [diagonal, falling ? diagonal : -diagonal];
        }
        return across ? [1, 0] : [0, 1];
    }
}

/// Side of a drawn resize handle in canvas-pane units, at any zoom.
package enum double resizeHandleSize = 8;

/// The handles around a control at (`x`, `y`) in canvas-pane coordinates. They sit just outside its edges, so
/// that a press on even a small control still moves it. Only edges that can move have handles.
package ResizeHandle[] resizeHandles(double x, double y, double width, double height, const ResizeAxis[2] axes)
{
    enum double outset = resizeHandleSize / 2 + 1, room = 3 * resizeHandleSize;
    double left = x - outset, right = x + width + outset, top = y - outset, bottom = y + height + outset;
    double centerX = x + width / 2, centerY = y + height / 2;
    bool start = axes[0].start(), end = axes[0].end(), above = axes[1].start(), below = axes[1].end();
    ResizeHandle[] handles;
    if (start && above) handles ~= ResizeHandle(ResizeEdge.left | ResizeEdge.top, left, top);
    if (end && above) handles ~= ResizeHandle(ResizeEdge.right | ResizeEdge.top, right, top);
    if (start && below) handles ~= ResizeHandle(ResizeEdge.left | ResizeEdge.bottom, left, bottom);
    if (end && below) handles ~= ResizeHandle(ResizeEdge.right | ResizeEdge.bottom, right, bottom);
    // Between two corners of a small control there is no room for another handle.
    bool tall = height >= room || !(above || below), wide = width >= room || !(start || end);
    if (start && tall) handles ~= ResizeHandle(ResizeEdge.left, left, centerY);
    if (end && tall) handles ~= ResizeHandle(ResizeEdge.right, right, centerY);
    if (above && wide) handles ~= ResizeHandle(ResizeEdge.top, centerX, top);
    if (below && wide) handles ~= ResizeHandle(ResizeEdge.bottom, centerX, bottom);
    return handles;
}

/// The handle at a canvas-pane point; one with no edges when there is none.
package ResizeHandle hitResizeHandle(const ResizeHandle[] handles, double x, double y)
{
    import std.math : abs;

    enum double reach = resizeHandleSize / 2 + 1;
    foreach (handle; handles)
    {
        if (abs(x - handle.x) < reach && abs(y - handle.y) < reach)
        {
            return handle;
        }
    }
    return ResizeHandle.init;
}

/// Describes the canvas coordinates of a motion's Start and End endpoints relative to its base position.
string motionPositionSummary(double baseX, double baseY, const UiMotion path)
{
    import std.format : format;

    return format!"Start at (%.15g, %.15g) px · End at (%.15g, %.15g) px"(
        baseX + path.startX, baseY + path.startY, baseX + path.endX, baseY + path.endY);
}

/// Describes the framed preview rectangle inside the Designer canvas pane and the exact
/// linear mapping between Sulfur UI reference coordinates and canvas-pane logical coordinates.
struct CanvasTransform
{
    double frameX;
    double frameY;
    double frameWidth;
    double frameHeight;
    uint targetWidth;
    uint targetHeight;
    double offsetX;
    double offsetY;
    double scaleX = 1;
    double scaleY = 1;

    /// Converts a reference-space point to canvas-pane logical coordinates.
    double[2] toScreen(double refX, double refY) const
    {
        return [frameX + offsetX + refX * scaleX, frameY + offsetY + refY * scaleY];
    }

    /// Converts a canvas-pane logical point to reference coordinates.
    double[2] toReference(double x, double y) const
    {
        double sx = scaleX > 0.0001 ? scaleX : 1;
        double sy = scaleY > 0.0001 ? scaleY : 1;
        return [(x - frameX - offsetX) / sx, (y - frameY - offsetY) / sy];
    }

    /// Converts a canvas-pane logical point to pixel coordinates inside the frame-sized UI target.
    double[2] toUiTarget(double x, double y) const
    {
        double sx = frameWidth > 0 ? targetWidth / frameWidth : 1;
        double sy = frameHeight > 0 ? targetHeight / frameHeight : 1;
        return [(x - frameX) * sx, (y - frameY) * sy];
    }
}

/// Computes the framed preview rectangle and its shared canvas transform for a pane of
/// (`paneWidth`, `paneHeight`) showing a (`referenceWidth`, `referenceHeight`) interface.
/// When Sulfur reports presentation metrics for the frame-sized target (`hasPresentation`),
/// those exact `scale` and `offset` values drive overlays, hit testing, and dragging so they
/// match the rendered UI artwork across window sizes, aspect ratios, and display densities.
CanvasTransform computeCanvasTransform(double paneWidth, double paneHeight,
    double referenceWidth, double referenceHeight, double margin, double captionHeight,
    double densityX = 1, double densityY = 1,
    bool hasPresentation = false,
    double presentationScaleX = 1, double presentationScaleY = 1,
    double presentationOffsetX = 0, double presentationOffsetY = 0)
{
    import std.math : floor;

    double refW = referenceWidth > 0 ? referenceWidth : 1;
    double refH = referenceHeight > 0 ? referenceHeight : 1;
    double availW = paneWidth - 2 * margin;
    double availH = paneHeight - 2 * margin - captionHeight;
    double s = availW / refW;
    if (availH / refH < s)
    {
        s = availH / refH;
    }
    if (s < 0.01)
    {
        s = 0.01;
    }
    double frameW = refW * s;
    double frameH = refH * s;
    double frameX = floor((paneWidth - frameW) / 2);
    double frameY = floor(captionHeight + margin + (availH - frameH) / 2);
    double safeDx = densityX > 0 ? densityX : 1;
    double safeDy = densityY > 0 ? densityY : 1;
    uint targetW = cast(uint) (frameW * safeDx + 0.5);
    uint targetH = cast(uint) (frameH * safeDy + 0.5);
    if (targetW < 1)
    {
        targetW = 1;
    }
    if (targetH < 1)
    {
        targetH = 1;
    }

    CanvasTransform transform;
    transform.frameX = frameX;
    transform.frameY = frameY;
    transform.frameWidth = frameW;
    transform.frameHeight = frameH;
    transform.targetWidth = targetW;
    transform.targetHeight = targetH;
    if (hasPresentation && presentationScaleX > 0 && presentationScaleY > 0)
    {
        double invX = frameW / targetW;
        double invY = frameH / targetH;
        transform.scaleX = presentationScaleX * invX;
        transform.scaleY = presentationScaleY * invY;
        transform.offsetX = presentationOffsetX * invX;
        transform.offsetY = presentationOffsetY * invY;
    }
    else
    {
        transform.scaleX = s;
        transform.scaleY = s;
        transform.offsetX = 0;
        transform.offsetY = 0;
    }
    return transform;
}

/// What the UI Designer's canvas reports. Rows are rows of the document it last showed.
interface InterfaceCanvasListener
{
    void canvasSelected(size_t row, bool toggle = false, bool additive = false);
    /// A drag moved an absolutely positioned control to (`x`, `y`) without reparenting.
    void canvasMove(size_t row, double x, double y);
    /// A drag adjusted a control's motion Start or End offsets on the canvas.
    void canvasMotionChanged(size_t row, UiMotion motion);
    /// A drag is resizing a control, which is now `width` by `height` design units. Nothing is saved yet. A
    /// cancelled drag reports the placement and size from before it.
    void canvasResizing(size_t row, const PreviewPlacement placement, double width, double height);
    /// A drag resized a control.
    void canvasResized(size_t row, const PreviewPlacement placement);
    /// A drag dropped `row` onto the container at row `container`.
    void canvasMoveInto(size_t row, size_t container);
    void canvasCommand(CanvasCommand command);
}

enum CanvasCommand
{
    deleteSelection,
    duplicateSelection,
    moveUp,
    moveDown,
}

/// The UI Designer's live preview of one interface file. The Designer runs without one in tests
/// and when no graphics provider is available.
interface InterfaceCanvas
{
    void setListener(InterfaceCanvasListener listener);
    /// Outlines all selected rows in `document`, labels the active one and reveals hidden controls
    /// when `showHidden` is set. Call again after every edit.
    void show(InterfaceDocument document, size_t selected, bool showHidden, size_t buttonPreview = 0,
        size_t[] rows = null);
    void setVisible(bool visible);
    void previewMotion(bool playing);
    /// Gives up the drag in progress and shows the document as it is. False when nothing is dragged.
    bool cancelDrag();
    /// Returns the laid-out bounds of `row` in reference coordinates when a live preview is active.
    bool controlBounds(size_t row, out double x, out double y, out double width, out double height);
}
