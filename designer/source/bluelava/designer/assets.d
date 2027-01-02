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
        "interfaces","skin","skins","target","inputDefinitions","scripts","prefabIdentifier","script","cutscene"].canFind(key);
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
        auto index = EntityResources.scan(root);
        enforce(used || plan.source !in index.owners, "Change this reference through its owning component.");
        enforce(!plan.source.startsWith("scene/") ||
            !exists(buildPath(root, ".bluelava", "imports", plan.source[6 .. $] ~ ".json")),
            "Use model reimport to preserve source and dependency links.");
        foreach (owner; index.owners.get(plan.source, null))
            foreach (item; index.uses[owner])
                if (item.path == plan.source)
                    enforce(!item.property.endsWith(".frames", ".artwork", ".texture", ".atlas", ".dependency", ".map") &&
                        !plan.source.startsWith("asset/sprites/", "asset/tiles/"),
                        "Change this generated resource through its owning component.");
        enforce(!deleting || plan.source !in index.owners, "Delete blocked. Remove the references first.");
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
        auto marker = receipt(root, plan.source);
        if (exists(marker) && !isSymlink(marker))
        {
            if (!deleting) plan.revisions ~= Revision(receipt(root, destination), null, bytes(marker), false, true);
            plan.revisions ~= Revision(marker, bytes(marker), null, true, false);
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


struct ResourceUse
{
    string path, property, kind, details;
    string label() const { return kind ~ "  " ~ path ~ "  (" ~ property ~ ") " ~ details; }
}

/// Source-relative paths are resolved only against files found under the content root.
/// Keep prefab identity separate from display names and startup instance names.
struct EntityResources
{
    string root;
    string[string] paths;
    string[][string] owners;
    string[string] names;
    ResourceUse[][string] uses;
    bool[string] protectedFiles;
    bool incomplete;
    private JSONValue[string] documents;
    private bool[string] failed;

    static string key(string prefab, string id)
    {
        return buildNormalizedPath(prefab) ~ "\n" ~ id;
    }

    static EntityResources scan(string root, string[string] revisions = null)
    {
        EntityResources index;
        index.root = root;
        if (!root.length || !exists(root)) return index;
        try { index.load(revisions); }
        catch (Exception) { index.incomplete = true; }
        return index;
    }

    private static string field(JSONValue obj, string name)
    {
        if (obj.type == JSONType.object)
            if (auto v = name in obj)
                if (v.type == JSONType.string) return v.str;
        return null;
    }

    private void load(string[string] revisions)
    {
        string[] files;
        collect(root, "", files);
        files.sort();
        foreach (file; files)
        {
            paths[resourceId(file)] = file;
            if (!file.endsWith(".json", ".gltf")) continue;
            try
            {
                auto revision = file in revisions;
                if (revision && !revision.length) continue;
                auto doc = parseJSON(revision ? *revision : readText(buildPath(root, file)));
                documents[file] = doc;
                auto id = field(doc, "identifier");
                if (id.length && file.indexOf('/') > 0)
                    paths["@" ~ file.split("/")[0] ~ ":" ~ id] = file;
            }
            catch (Exception) { failed[file] = true; incomplete = true; }
        }
        foreach (file; files)
        {
            auto doc = file in documents;
            if (!doc || doc.type != JSONType.object) continue;
            if (!file.startsWith("prefab/"))
            {
                if (!file.startsWith("asset/", "scene/")) walk("", *doc, file);
                continue;
            }
            auto entities = "entities" in *doc;
            if (!entities || entities.type != JSONType.array) continue;
            foreach (entity; entities.array)
            {
                auto local = field(entity, "localId");
                if (!local.length) local = "root";
                auto owner = key(buildPath(root, file), local);
                names[owner] = field(entity, "name") ~ " (" ~ file ~ " / " ~ local ~ ")";
                walk(owner, entity, "");
            }
        }
    }

    private void walk(string owner, JSONValue value, string property)
    {
        if (value.type == JSONType.object)
        {
            string type = field(value, "typeIdentifier");
            foreach (name, child; value.object)
                walk(owner, child, name == "properties" && type.length ? type :
                    property.length ? property ~ "." ~ name : name);
        }
        else if (value.type == JSONType.array)
            foreach (child; value.array) walk(owner, child, property);
        else if (value.type == JSONType.string)
        {
            string id = value.str;
            if (id.startsWith("content://")) id = id["content://".length .. $];
            else if (id.startsWith("game://")) id = id["game://".length .. $];
            if (!id.startsWith("@") || id.indexOf(':') < 2) return;
            auto path = paths.get(id, null);
            if (!path.length)
            {
                auto colon = id.indexOf(':');
                path = id[1 .. colon] ~ "/" ~ id[colon+1 .. $];
                if (id.startsWith("@ui:", "@script:") && !path.endsWith(".json")) path ~= ".json";
            }
            // Navigation is a link to another screen, not ownership of its assets.
            if (id.startsWith("@ui:") && property != "interfaces") return;
            visit(owner, path, property);
        }
    }

    private void visit(string owner, string file, string property)
    {
        import std.conv : to;
        if (!owner.length)
        {
            if (file in protectedFiles) return;
            protectedFiles[file] = true;
        }
        else
        {
            if (owners.get(file, null).canFind(owner)) return;
            owners[file] ~= owner;
        }
        bool present = paths.get(resourceId(file), null) == file;
        auto lower = property.toLower;
        auto kind = file.startsWith("terrain/") ? "Terrain" : file.startsWith("collision/") ? "Collision" :
            file.startsWith("ui/") ? "Screen" :
            file.startsWith("audio/") ? "Audio" : file.startsWith("script/") ? "Script" :
            file.toLower.endsWith(".ttf") ? "TTF font" :
            lower.endsWith(".root.skin") ? "Background" : lower.canFind("skin") ? "SVG skin" :
            lower.canFind("background") ? "Background" :
            file.startsWith("asset/sprite-clips/") ? "Sprite sheet / sequence" :
            file.startsWith("asset/tiles/", "asset/atlases/") ? "Tile atlas" :
            file.startsWith("asset/sprites/") || file.endsWith(".svg", ".png") ? "Artwork" : "Model";
        if (owner.length)
        {
            string info = !present ? "Missing" : file in failed ? "Failed to read" :
                getSize(buildPath(root, file)).to!string ~ " bytes";
            if (info == "0 bytes") info = "Failed (empty file)";
            if (present && file.startsWith("scene/"))
            {
                string settings = buildPath(root, ".bluelava", "imports", file[6 .. $] ~ ".json");
                if (exists(settings) && !isSymlink(settings))
                {
                    string source = field(parseJSON(readText(settings)), "source");
                    if (source.length && !isAbsolute(source) && !exists(buildNormalizedPath(root, source)))
                        info ~= " (missing source)";
                }
            }
            uses[owner] ~= ResourceUse(file, property, kind, info);
        }
        if (!present) return;
        if (file.startsWith("asset/sprites/") && file.endsWith(".x3d"))
        {
            string image = file["asset/sprites/".length .. $-4];
            visit(owner, "asset/" ~ image, property ~ ".artwork");
            if (image.endsWith(".svg")) visit(owner, file[0 .. $-4] ~ ".png", property ~ ".texture");
        }
        if (file.startsWith("asset/tiles/") && file.endsWith(".x3d"))
            visit(owner, file[0 .. $-4] ~ ".json", property ~ ".map");
        if (file.startsWith("scene/"))
        {
            import std.string : replace;
            string settings = buildPath(root, ".bluelava", "imports", file[6 .. $] ~ ".json");
            if (exists(settings) && !isSymlink(settings))
            {
                auto record = parseJSON(readText(settings));
                foreach (entry; record["dependencies"].array)
                {
                    auto dependency = buildNormalizedPath(dirName(file), entry.str).replace("\\", "/");
                    visit(owner, dependency, property ~ ".dependency");
                }
            }
        }
        if (auto doc = file in documents)
        {
            if (file.startsWith("ui/", "script/")) walk(owner, *doc, file);
            if (file.startsWith("terrain/") && doc.type == JSONType.object)
                if (auto material = "material" in *doc)
                    if (field(*material, "texture").length)
                        visit(owner, "asset/" ~ field(*material, "texture"), property ~ ".texture");
            if (file.startsWith("asset/tiles/") && field(*doc, "image").length)
                visit(owner, "asset/" ~ field(*doc, "image"), property ~ ".atlas");
            if (file.startsWith("asset/sprite-clips/") && doc.type == JSONType.object)
                if (auto extras = "extras" in *doc)
                    if (extras.type == JSONType.object)
                        if (auto images = "images" in *extras)
                            if (images.type == JSONType.array)
                                foreach (image; images.array)
                                    if (image.type == JSONType.string)
                                        visit(owner, "asset/" ~ image.str, property ~ ".frames");
        }
    }

    string affected(string file)
    {
        import std.array : join;
        string[] labels;
        foreach (owner; owners.get(file, null)) labels ~= names[owner];
        return labels.join(", ");
    }
}


// Only copies created by an assignment are disposable. An existing project file,
// an external source or a copy subsequently edited elsewhere is never reclaimed.
private string signature(string path)
{
    import std.digest.sha : sha256Of;
    import std.digest : toHexString;
    return toHexString(sha256Of(read(path))).idup;
}

/// The ground's heights and the generated colliders go with their surface, which the cooker compares with the heights.
private bool disposable(string file)
{
    return file.startsWith("asset/", "scene/", "audio/", "script/", "terrain/", "collision/generated/") != 0;
}

private string receipt(string root, string file)
{
    import std.digest.sha : sha256Of;
    import std.digest : toHexString;
    auto folder = buildPath(root, ".bluelava");
    if (exists(folder) && isSymlink(folder)) throw new Exception("Linked project metadata directory.");
    return buildPath(folder, "copy-" ~ toHexString(sha256Of(file)).idup);
}

class ResourceEdit
{
    import bluelava.designer.edit_history : FileState;

    private string root;
    private FileState[] watched;

    this(string root) { this.root = root; }

    // A screen or prefab may have acquired another editor's import since
    // the history entry was made. Resolve references as they would be after undo.
    static bool safeRestore(string root, const FileState[] states, out string error)
    {
        import std.string : replace;
        string[string] revisions;
        string[] removed;
        foreach (state; states)
        {
            string file = relativePath(state.path, root).replace("\\", "/");
            if (file.endsWith(".json", ".gltf"))
            {
                try revisions[file] = state.content();
                catch (Exception ex) { error = "Could not restore " ~ state.path ~ ": " ~ ex.msg; return false; }
            }
            if (!state.exists && disposable(file))
                removed ~= file;
        }
        if (!removed.length) return true;
        auto index = EntityResources.scan(root, revisions);
        foreach (file; removed)
            if (file in index.owners || file in index.protectedFiles)
            {
                error = "Cannot remove " ~ file ~ ". Still referenced by " ~ index.affected(file);
                return false;
            }
        return true;
    }

    void watch(string path)
    {
        if (watched.canFind!(s => s.path == path)) return;
        auto state = FileState.capture(path);
        enforce(state.exists || !exists(path), "Cannot preserve " ~ path);
        watched ~= state;
    }

    void rollback()
    {
        string error;
        foreach_reverse (state; watched)
            if (!state.restore(error)) throw new Exception(error);
        watched = null;
    }

    FileState[] finish(ref EntityResources prior, const FileState[] originals)
    {
        import std.string : replace;
        auto after = EntityResources.scan(root);
        FileState[] states;
        foreach (item; originals) states ~= FileState(item.path, item.exists, item.text);
        foreach (state; watched)
            if (!states.canFind!(s => s.path == state.path)) states ~= state;
        try
        {
            foreach (state; states.dup)
            {
                if (!exists(state.path) || (state.exists && !watched.canFind!(s => s.path == state.path))) continue;
                auto file = relativePath(state.path, root).replace("\\", "/");
                if (!disposable(file) || file !in after.owners) continue;
                auto marker = receipt(root, file);
                if (exists(marker) && isSymlink(marker)) throw new Exception("Cannot use a linked import receipt.");
                if (state.exists)
                {
                    if (!exists(marker)) continue;
                    import std.digest.sha : sha256Of;
                    import std.digest : toHexString;
                    if (readText(marker) != toHexString(sha256Of(state.text))) continue;
                }
                mkdirRecurse(dirName(marker));
                states ~= FileState.capture(marker);
                write(marker, signature(state.path));
            }
            if (!after.incomplete && prior.root == root)
                foreach (file, users; prior.owners)
                {
                    if (file in after.owners || file in after.protectedFiles ||
                        after.paths.get(resourceId(file), null) != file) continue;
                    auto path = buildPath(root, file);
                    auto marker = receipt(root, file);
                    if (!exists(marker) || isSymlink(marker) || readText(marker) != signature(path)) continue;
                    if (!states.canFind!(s => buildNormalizedPath(s.path) == buildNormalizedPath(path)))
                    {
                        auto original = FileState.capture(path);
                        enforce(original.exists, "Cannot preserve " ~ path);
                        states ~= original;
                    }
                    states ~= FileState.capture(marker);
                    remove(path);
                    remove(marker);
                }
        }
        catch (Exception ex)
        {
            string ignored;
            foreach_reverse (state; states) state.restore(ignored);
            throw ex;
        }
        watched = null;
        prior = after;
        return states;
    }
}
