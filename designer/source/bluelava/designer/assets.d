// SPDX-License-Identifier: GPL-3.0-or-later
module bluelava.designer.assets;

static import bluelava.designer.edit_history;

import std.algorithm : canFind, sort, startsWith, endsWith;
import std.array : split;
import std.exception : enforce;
import std.file;
import std.json;
import std.path;
import std.string : indexOf;
import std.uni : toLower;
import std.uuid : randomUUID;

struct AssetPlan
{
    string root, query, destination, source, report;
    private string id;
    bool deleting, ready;
    private Revision[] revisions;

    void protectHistory(bluelava.designer.edit_history.EditHistory history)
    {
        foreach (edit; revisions)
            history.protectAssetPath(edit.path);
    }
}

private struct Revision
{
    string path;
    immutable(ubyte)[] before, after;
    bool existed = true, remains = true;
}

private immutable(ubyte)[] bytes(string path)
{
    return cast(immutable(ubyte)[]) read(path);
}

private void collect(string root, string folder, ref string[] files)
{
    foreach (entry; dirEntries(buildPath(root, folder), SpanMode.shallow, false))
    {
        auto name = baseName(entry.name);
        if (entry.isSymlink || name.startsWith(".")) continue;
        auto relative = folder.length ? folder ~ "/" ~ name : name;
        if (entry.isDir) collect(root, relative, files);
        else if (entry.isFile) files ~= relative;
    }
}

private string resourceId(string path)
{
    auto slash = path.indexOf('/');
    return slash < 0 ? path : "@" ~ path[0 .. slash] ~ ":" ~ path[slash + 1 .. $];
}

// Definitions are addressed by their declared ID, independently of the filename.
private string lookupId(string root, string file)
{
    if (file.endsWith(".json") && file.startsWith("ui/", "input/", "script/", "prefab/", "cutscene/"))
    {
        try
        {
            auto doc = parseJSON(readText(buildPath(root, file)));
            if (doc.type == JSONType.object)
                if (auto id = "identifier" in doc)
                    if (id.type == JSONType.string && id.str.length)
                        return "@" ~ file[0 .. file.indexOf('/')] ~ ":" ~ id.str;
        }
        catch (Exception) { /* Report unreadable documents during the reference scan. */ }
    }
    return resourceId(file);
}

private void checkDestination(string root, string path)
{
    auto parts = path.split("/");
    enforce(parts.length >= 2, "Enter a destination such as asset/icons/play.png.");
    foreach (part; parts)
    {
        enforce(part.length && !part.startsWith(".") && !part.endsWith(".", " "),
            "Invalid destination name.");
        foreach (c; part)
            enforce(c >= 32 && !":<>|?*\\\"".canFind(c), "Invalid destination character.");
        auto stem = part.split(".")[0].toLower;
        enforce(!["con","prn","aux","nul","conin$","conout$"].canFind(stem) &&
            !(stem.length == 4 && stem.startsWith("com","lpt") && stem[3] >= '0' && stem[3] <= '9'),
            "Reserved destination name.");
        root = buildPath(root, part);
        if (exists(root)) enforce(!isSymlink(root), "Linked paths are not supported.");
    }
    enforce(!exists(root), "Destination already exists. Nothing changed.");
    enforce(isDir(dirName(root)), "Choose an existing destination folder.");
}

private bool resourceField(string key)
{
    return ["image","images","icon","resource","background","backgroundImage","font","fontResource",
        "texture","atlas","artwork","source","scene","mesh","audio","sound","material","shader",
        "prefab","interface","ui","file","path","url","src","logo","asset","interfaceIdentifier",
        "inputDefinitions","scripts","prefabIdentifier","script","cutscene"].canFind(key);
}

// Only change complete string values. Keep captions, scripts and unrelated JSON values intact.
private void inspect(ref JSONValue value, string key, string location, ref AssetPlan plan,
    ref bool changed, ref bool used)
{
    if (value.type == JSONType.object)
    {
        foreach (ref entry; value.orderedObject)
            inspect(entry.value, entry.key, location ~ "." ~ entry.key, plan, changed, used);
    }
    else if (value.type == JSONType.array)
    {
        import std.conv : to;
        foreach (i; 0 .. value.array.length)
            inspect(value[i], key, location ~ "[" ~ i.to!string ~ "]", plan, changed, used);
    }
    else if (value.type == JSONType.string)
    {
        auto s = value.str;
        auto id = plan.id;
        string next;
        bool match;
        if (resourceField(key))
        {
            foreach (prefix; ["content://", "game://", ""])
                if (s == prefix ~ id)
                {
                    match = true;
                    next = prefix ~ resourceId(plan.destination);
                }
            if (s == plan.source)
            {
                match = true;
                next = plan.destination;
            }
            if (key == "prefabIdentifier" && id == "@prefab:" ~ s)
                match = true;
            if (plan.source.startsWith("asset/") && s == plan.source[6 .. $] &&
                ["image","images","icon","texture","atlas","artwork","backgroundImage"].canFind(key))
            {
                match = true;
                if (plan.destination.length >= 6) next = plan.destination[6 .. $];
            }
        }
        if (match)
        {
            used = true;
            plan.report ~= "\n  " ~ location ~ "  " ~ s;
            if (!plan.deleting && plan.destination.length)
            {
                value = JSONValue(next);
                changed = true;
            }
        }
        else if (s.canFind(baseName(plan.source)) || s.canFind(id) || (resourceField(key) &&
            (s.canFind("${") || s.canFind("{{"))))
            plan.report ~= "\nReview unresolved text in " ~ location ~ " (unchanged)";
    }
}

AssetPlan previewAsset(string root, string query, string destination, bool deleting)
{
    import bluelava.designer.json_text : JsonLayout, prettyJson;
    AssetPlan plan;
    plan.root = root;
    plan.query = query;
    plan.destination = destination;
    plan.deleting = deleting;
    try
    {
        enforce(root.length && isDir(root) && !isSymlink(root), "Open a project first.");
        string[] files, matches;
        string[string] ids;
        collect(root, "", files);
        files.sort();
        auto term = query.toLower;
        foreach (file; files)
        {
            if (!file.canFind('/')) continue;
            auto id = ids[file] = lookupId(root, file);
            if (query == file)
            {
                matches = [file];
                break;
            }
            if (file.toLower.canFind(term) || id.toLower.canFind(term) ||
                query == "content://" ~ id || query == "game://" ~ id) matches ~= file;
        }
        if (matches.length != 1)
        {
            plan.report = matches.length ? "Search again with a complete path or ID." : "No matching resources.";
            foreach (file; matches) plan.report ~= "\n" ~ file ~ "    " ~ ids[file];
            return plan;
        }
        plan.source = matches[0];
        plan.id = ids[plan.source];
        plan.report = (deleting ? "Delete " : "References to ") ~ plan.source ~
            (destination.length ? "  →  " ~ destination : "") ~ "\n" ~ plan.id;
        bool used, invalid, scripts;
        foreach (file; files)
        {
            auto path = buildPath(root, file);
            if (file == plan.source) continue;
            auto ext = extension(file).toLower;
            if (ext != ".json")
            {
                if (file.startsWith("script/") || [".js",".lua",".py",".d",".ts",".x3d",".gltf",".svg",".xml"].canFind(ext))
                {
                    scripts = true;
                    if ((cast(string)bytes(path)).canFind(baseName(plan.source)))
                        plan.report ~= "\nReview " ~ file ~ " (unchanged)";
                }
                continue;
            }
            auto raw = bytes(path);
            auto text = cast(string)raw;
            try
            {
                auto doc = parseJSON(text, JSONOptions.preserveObjectOrder);
                bool changed;
                inspect(doc, "", file, plan, changed, used);
                if (changed)
                {
                    auto layout = JsonLayout.of(text);
                    auto output = prettyJson(doc, "", &layout) ~ (text.endsWith("\n") ? "\n" : "");
                    enforce(parseJSON(output, JSONOptions.preserveObjectOrder) == doc, "JSON round trip failed");
                    plan.revisions ~= Revision(path, raw, cast(immutable(ubyte)[])output);
                }
            }
            catch (Exception ex)
            {
                invalid = true;
                plan.report ~= "\nCannot verify " ~ file ~ ": " ~ ex.msg;
            }
        }
        if (!used) plan.report ~= "\nNo supported references found.";
        if (scripts) plan.report ~= "\nReview dynamic references. Scripts and non-JSON files are never rewritten.";
        if (!deleting && !destination.length) return plan;
        enforce(!invalid, "Resolve unreadable JSON before editing.");
        enforce(!deleting || !used, "Delete blocked. Remove the references first.");
        enforce(plan.source.startsWith("asset/", "audio/", "font/", "scene/"),
            "Definition and script files are searchable only.");
        auto original = buildPath(root, plan.source);
        auto data = bytes(original);
        if (!deleting)
        {
            enforce(destination.startsWith(plan.source[0 .. plan.source.indexOf('/') + 1]),
                "Keep the file in the same resource category.");
            checkDestination(root, destination);
            plan.revisions = [Revision(buildPath(root, destination), null, data, false, true)] ~ plan.revisions;
        }
        plan.revisions ~= Revision(original, data, null, true, false);
        plan.ready = true;
        plan.report ~= "\nChoose Apply to confirm.";
    }
    catch (Exception ex) { plan.report ~= "\n" ~ ex.msg; }
    return plan;
}

// Stage every write before touching originals. Exclusive creation also catches a
// destination created after preview. Roll back completed changes in reverse order.
bool applyAsset(ref AssetPlan plan, bool undo, out string error)
{
    import std.stdio : File;
    string[] staged, backups;
    bool[] installed;
    auto edits = plan.revisions.dup;
    if (undo)
    {
        import std.algorithm : reverse, swap;
        edits.reverse();
        foreach (ref edit; edits)
        {
            swap(edit.before, edit.after);
            swap(edit.existed, edit.remains);
        }
    }
    staged.length = backups.length = installed.length = edits.length;
    try
    {
        enforce(plan.ready, "Preview a valid change first.");
        if (!undo)
        {
            auto current = previewAsset(plan.root, plan.query, plan.destination, plan.deleting);
            enforce(current.ready && current.revisions == plan.revisions && current.report == plan.report,
                "The project changed. Preview again.");
        }
        foreach (i, edit; edits)
        {
            auto parent = dirName(edit.path);
            while (parent != plan.root && parent != dirName(parent))
            {
                enforce(!isSymlink(parent), "Linked folders are not supported.");
                parent = dirName(parent);
            }
            enforce(!isSymlink(plan.root) && exists(edit.path) == edit.existed &&
                (!edit.existed || (!isSymlink(edit.path) && bytes(edit.path) == edit.before)),
                "File changed outside Designer: " ~ edit.path);
            if (edit.remains && edit.existed)
            {
                staged[i] = edit.path ~ "." ~ randomUUID().toString();
                write(staged[i], edit.after);
            }
        }
        foreach (i, edit; edits)
        {
            if (!edit.existed)
            {
                auto f = File(edit.path, "wbx");
                installed[i] = true;
                f.rawWrite(edit.after);
                f.close();
            }
            else
            {
                auto backup = edit.path ~ "." ~ randomUUID().toString();
                rename(edit.path, backup);
                backups[i] = backup;
                if (edit.remains)
                {
                    rename(staged[i], edit.path);
                    installed[i] = true;
                    staged[i] = null;
                }
            }
        }
    }
    catch (Exception ex)
    {
        error = ex.msg;
        foreach_reverse (i, edit; edits)
        {
            try
            {
                if (installed[i]) remove(edit.path);
                if (backups[i].length) rename(backups[i], edit.path);
                if (staged[i].length && exists(staged[i])) remove(staged[i]);
            }
            catch (Exception problem) { error ~= "\nRecovery needed: " ~ problem.msg; }
        }
        return false;
    }
    foreach (backup; backups)
        if (backup.length)
            try { remove(backup); }
            catch (Exception ex) { error ~= "\nBackup retained: " ~ backup; }
    return true;
}
