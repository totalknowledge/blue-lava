// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.builder.projects;

import std.algorithm.searching : canFind;
import std.algorithm.sorting : sort;
import std.file : DirEntry, copy, dirEntries, exists, isDir, isFile, isSymlink, mkdirRecurse,
    readText, rename, rmdirRecurse, write, SpanMode;
version (Posix) import std.file : readLink, symlink;
import std.json : JSONException, JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, dirSeparator,
    expandTilde, isAbsolute, pathSplitter;
import std.process : environment;
import std.string : icmp, strip;
import std.uni : isWhite, toLower;

/// One project the Builder can show, open, move, or delete.
struct ProjectRecord
{
    string path;
    string identifier;
    string displayName;
    /// True when the project was added from outside the projects directory.
    bool external;
    bool missing;
    bool open;
}

/// The Builder's saved project list: the projects directory, projects added from other
/// locations, and the project that Build bundle uses.
final class ProjectCatalog
{
    private string settingsPath;
    private string sdkRoot;
    private string customProjectsDirectory;
    private string[] externalProjects;
    private string openPath;
    private string loadFailure;
    private string settingsFailure;
    private bool naturalScroll;
    /// Mod and embedded-script authorization, keyed by project path. This is a user preference.
    private JSONValue userScriptTrust;

    /// `settingsPath` is the JSON file that remembers the list. An empty path keeps the list
    /// in memory only. `sdkRoot` is the Blue Lava checkout used for the default projects directory.
    this(string settingsPath, string sdkRoot)
    {
        if (settingsPath.length != 0)
        {
            this.settingsPath = buildNormalizedPath(absolutePath(settingsPath));
        }
        if (sdkRoot.length != 0)
        {
            this.sdkRoot = buildNormalizedPath(absolutePath(sdkRoot));
        }
        userScriptTrust = JSONValue(string[string].init);
        load();
    }

    /// Why the settings file could not be read. Empty when the file is missing or valid.
    string loadError() const
    {
        return loadFailure;
    }

    /// Why the latest change could not be written. Empty after a successful save.
    string settingsWarning() const
    {
        return settingsFailure;
    }

    /// Traditional scrolling is the default. Natural scrolling follows the wheel or finger.
    bool naturalScrolling() const
    {
        return naturalScroll;
    }

    void setNaturalScrolling(bool enabled)
    {
        if (naturalScroll == enabled)
        {
            return;
        }
        naturalScroll = enabled;
        saveSettings();
    }

    /// Overlays mod and embedded-script authorization stored with Designer preferences.
    void loadUserScriptTrust(string projectPath, ref ProjectScriptPolicy policy)
    {
        if (projectPath.length == 0 || userScriptTrust.type != JSONType.object)
        {
            return;
        }
        auto entry = projectPath in userScriptTrust;
        if (entry is null || entry.type != JSONType.object)
        {
            return;
        }
        applyUserScriptTrust(*entry, policy);
    }

    /// Saves mod and embedded-script authorization outside the project that would be exported.
    void saveUserScriptTrust(string projectPath, const ProjectScriptPolicy policy)
    {
        if (projectPath.length == 0)
        {
            return;
        }
        if (userScriptTrust.type != JSONType.object)
        {
            userScriptTrust = JSONValue(string[string].init);
        }
        userScriptTrust[projectPath] = userScriptTrustJson(policy);
        saveSettings();
    }

    /// The folder scanned for projects. This is the saved directory, or `<sdk>/projects`.
    string projectsDirectory() const
    {
        if (customProjectsDirectory.length != 0)
        {
            return customProjectsDirectory;
        }
        if (sdkRoot.length != 0)
        {
            return buildPath(sdkRoot, "projects");
        }
        return null;
    }

    /// True when the user has not chosen a projects directory.
    bool usingDefaultProjectsDirectory() const
    {
        return customProjectsDirectory.length == 0;
    }

    /// The project Build bundle uses. Empty when none is open.
    string openProjectPath() const
    {
        return openPath;
    }

    /// Projects under the projects directory, projects added from other locations, and the
    /// open project when its folder is no longer on disk.
    ProjectRecord[] listProjects(out string error)
    {
        ProjectRecord[] records;
        bool[string] seen;
        string root = projectsDirectory();
        if (root.length != 0 && exists(root) && !isDir(root))
        {
            error = "The projects directory is not a folder: '" ~ root ~ "'.";
        }
        else if (root.length != 0 && exists(root))
        {
            try
            {
                foreach (DirEntry entry; dirEntries(root, SpanMode.shallow))
                {
                    string name = baseName(entry.name);
                    if (name.length == 0 || name[0] == '.')
                    {
                        continue;
                    }
                    if (entry.isSymlink || !entry.isDir)
                    {
                        continue;
                    }
                    string path = buildNormalizedPath(entry.name);
                    if (!isProjectDirectory(path))
                    {
                        continue;
                    }
                    seen[path] = true;
                    records ~= describe(path, false);
                }
            }
            catch (Exception ex)
            {
                error = "The projects directory could not be read: " ~ ex.msg;
            }
        }

        foreach (path; externalProjects)
        {
            if ((path in seen) !is null)
            {
                continue;
            }
            seen[path] = true;
            records ~= describe(path, true);
        }
        if (openPath.length != 0 && (openPath in seen) is null)
        {
            records ~= describe(openPath, !isDirectChild(openPath));
        }
        records.sort!((ProjectRecord a, ProjectRecord b) {
            int order = icmp(a.displayName, b.displayName);
            if (order != 0)
            {
                return order < 0;
            }
            return a.path < b.path;
        });
        return records;
    }

    /// True when `path` is already shown in the list.
    bool isListed(string path)
    {
        string error;
        string normal = normalizeUserPath(path, error);
        if (normal.length == 0)
        {
            return false;
        }
        string listError;
        foreach (ProjectRecord record; listProjects(listError))
        {
            if (record.path == normal)
            {
                return true;
            }
        }
        return false;
    }

    /// Creates an authoring project and leaves it closed. An empty location uses the projects directory.
    bool createProject(string displayName, string directoryName, string location,
        out string createdPath, out string error)
    {
        begin();
        string title = displayName.strip;
        if (title.length == 0)
        {
            error = "Enter a display name.";
            return false;
        }
        string folderName = directoryName.strip;
        if (folderName.length == 0)
        {
            folderName = directoryNameFromDisplayName(title, error);
            if (folderName.length == 0)
            {
                return false;
            }
        }
        else if (!validDirectoryName(folderName, error))
        {
            return false;
        }

        string parent = location.strip;
        if (parent.length == 0)
        {
            parent = projectsDirectory();
            if (parent.length == 0)
            {
                error = "Set the projects directory before creating a project.";
                return false;
            }
        }
        else
        {
            parent = normalizeUserPath(parent, error);
            if (parent.length == 0)
            {
                return false;
            }
        }
        if (exists(parent) && !isDir(parent))
        {
            error = "The project location is not a folder.";
            return false;
        }
        createdPath = buildNormalizedPath(parent, folderName);
        if (exists(createdPath))
        {
            error = "A folder named '" ~ folderName ~ "' already exists.";
            return false;
        }
        if (!writeNewProject(createdPath, folderName, title, error))
        {
            return false;
        }
        if (!isDirectChild(createdPath))
        {
            externalProjects ~= createdPath;
        }
        saveSettings();
        return true;
    }

    /// Adds an existing project from any location without copying or opening it.
    bool addProject(string path, out string error)
    {
        begin();
        string normal = requireProject(path, error);
        if (normal.length == 0)
        {
            return false;
        }
        if (isListed(normal))
        {
            error = "That project is already in the list.";
            return false;
        }
        externalProjects ~= normal;
        saveSettings();
        return true;
    }

    /// Copies an authoring project into the projects directory, or adds it in place.
    bool importProject(string source, string directoryName, bool copyIntoProjects,
        out string importedPath, out string error)
    {
        begin();
        string normal = requireProject(source, error);
        if (normal.length == 0)
        {
            return false;
        }
        if (!copyIntoProjects)
        {
            importedPath = normal;
            if (isListed(normal))
            {
                error = "That project is already in the list.";
                return false;
            }
            externalProjects ~= normal;
            saveSettings();
            return true;
        }
        string root = projectsDirectory();
        if (root.length == 0)
        {
            error = "Set the projects directory before importing a project into it.";
            return false;
        }
        string folderName = directoryName.strip;
        if (folderName.length == 0)
        {
            folderName = baseName(normal);
        }
        if (!validDirectoryName(folderName, error))
        {
            return false;
        }
        if (!exists(root))
        {
            try
            {
                mkdirRecurse(root);
            }
            catch (Exception ex)
            {
                error = ex.msg;
                return false;
            }
        }
        importedPath = buildPath(root, folderName);
        if (importedPath == normal)
        {
            error = "That project is already in the projects directory.";
            return false;
        }
        if (!copyAuthoringProject(normal, importedPath, error))
        {
            return false;
        }
        saveSettings();
        return true;
    }

    /// Writes a copy of the project's authoring files. Generated build and bundle folders are omitted.
    bool exportProject(string projectPath, string destination, out string exportedPath, out string error)
    {
        begin();
        string normal = requireProject(projectPath, error);
        if (normal.length == 0)
        {
            return false;
        }
        exportedPath = normalizeUserPath(destination, error);
        if (exportedPath.length == 0)
        {
            return false;
        }
        return copyAuthoringProject(normal, exportedPath, error);
    }

    /// Moves the project directory and keeps the list and the open project pointed at the new path.
    bool moveProject(string projectPath, string destination, out string movedPath, out string error)
    {
        begin();
        string normal = requireProject(projectPath, error);
        if (normal.length == 0)
        {
            return false;
        }
        movedPath = normalizeUserPath(destination, error);
        if (movedPath.length == 0)
        {
            return false;
        }
        if (movedPath == normal)
        {
            error = "The project is already at that location.";
            return false;
        }
        if (pathInside(normal, movedPath))
        {
            error = "The destination is inside the project.";
            return false;
        }
        if (exists(movedPath))
        {
            error = "The destination already exists.";
            return false;
        }
        if (isSymlink(normal))
        {
            error = "That project path is a link. Choose the real project directory.";
            return false;
        }
        try
        {
            string parent = dirName(movedPath);
            if (!exists(parent))
            {
                mkdirRecurse(parent);
            }
            rename(normal, movedPath);
        }
        catch (Exception renameError)
        {
            string fullError;
            if (!copyEntireDirectory(normal, movedPath, fullError))
            {
                error = fullError.length != 0 ? fullError : renameError.msg;
                return false;
            }
            try
            {
                rmdirRecurse(normal);
            }
            catch (Exception removeError)
            {
                error = "The project was copied to the new location, but the original could not be removed: " ~
                    removeError.msg;
                return false;
            }
        }
        retarget(normal, movedPath);
        saveSettings();
        return true;
    }

    /// Deletes the project directory, or drops a missing entry from the list.
    bool deleteProject(string projectPath, out string error)
    {
        begin();
        string normal = normalizeUserPath(projectPath, error);
        if (normal.length == 0)
        {
            return false;
        }
        if (!exists(normal))
        {
            forget(normal);
            saveSettings();
            return true;
        }
        if (!isDir(normal))
        {
            error = "The project path is not a folder.";
            return false;
        }
        if (isSymlink(normal))
        {
            error = "That project path is a link. Choose the real project directory.";
            return false;
        }
        try
        {
            rmdirRecurse(normal);
        }
        catch (Exception ex)
        {
            error = ex.msg;
            return false;
        }
        forget(normal);
        saveSettings();
        return true;
    }

    /// Drops an externally added project from the list and leaves its files in place.
    bool removeFromList(string projectPath, out string error)
    {
        begin();
        string normal = normalizeUserPath(projectPath, error);
        if (normal.length == 0)
        {
            return false;
        }
        if (isDirectChild(normal) && exists(normal))
        {
            error = "That project stays in the list because it is in the projects directory. Delete it to remove it.";
            return false;
        }
        bool found = false;
        foreach (ProjectRecord record; listedOrOpen())
        {
            if (record.path == normal)
            {
                found = true;
                break;
            }
        }
        if (!found)
        {
            error = "That project is not in the list.";
            return false;
        }
        forget(normal);
        saveSettings();
        return true;
    }

    /// Makes `path` the project Build bundle uses, and adds it to the list when it was not listed.
    bool open(string path, out string error)
    {
        begin();
        string normal = requireProject(path, error);
        if (normal.length == 0)
        {
            return false;
        }
        if (!isDirectChild(normal) && !containsExternal(normal))
        {
            externalProjects ~= normal;
        }
        openPath = normal;
        saveSettings();
        return true;
    }

    /// Saves the projects directory. An empty path returns to `<sdk>/projects`.
    bool setProjectsDirectory(string path, out string error)
    {
        begin();
        if (path.strip.length == 0)
        {
            customProjectsDirectory = null;
            saveSettings();
            return true;
        }
        string normal = normalizeUserPath(path, error);
        if (normal.length == 0)
        {
            return false;
        }
        if (exists(normal) && !isDir(normal))
        {
            error = "The projects directory is not a folder.";
            return false;
        }
        if (!exists(normal))
        {
            try
            {
                mkdirRecurse(normal);
            }
            catch (Exception ex)
            {
                error = ex.msg;
                return false;
            }
        }
        customProjectsDirectory = normal;
        saveSettings();
        return true;
    }

    private void begin()
    {
        settingsFailure = null;
    }

    private ProjectRecord[] listedOrOpen()
    {
        string error;
        return listProjects(error);
    }

    private ProjectRecord describe(string path, bool external)
    {
        ProjectRecord record;
        record.path = path;
        record.external = external;
        record.open = path == openPath;
        record.missing = !exists(path) || !isDir(path);
        if (record.missing)
        {
            record.displayName = baseName(path);
            record.identifier = record.displayName;
            return record;
        }
        readProjectIdentity(path, record.identifier, record.displayName);
        return record;
    }

    private bool isDirectChild(string path)
    {
        string root = projectsDirectory();
        if (root.length == 0 || path.length == 0)
        {
            return false;
        }
        return buildNormalizedPath(dirName(path)) == buildNormalizedPath(root);
    }

    private bool containsExternal(string path)
    {
        return externalProjects.canFind(path);
    }

    private void forget(string path)
    {
        string[] kept;
        foreach (entry; externalProjects)
        {
            if (entry != path)
            {
                kept ~= entry;
            }
        }
        externalProjects = kept;
        if (openPath == path)
        {
            openPath = null;
        }
    }

    private void retarget(string from, string to)
    {
        bool found = false;
        foreach (ref entry; externalProjects)
        {
            if (entry == from)
            {
                entry = to;
                found = true;
            }
        }
        if (openPath == from)
        {
            openPath = to;
        }
        if (isDirectChild(to))
        {
            string[] kept;
            foreach (entry; externalProjects)
            {
                if (entry != to)
                {
                    kept ~= entry;
                }
            }
            externalProjects = kept;
        }
        else if (!found)
        {
            externalProjects ~= to;
        }
    }

    private string requireProject(string path, out string error)
    {
        string normal = normalizeUserPath(path, error);
        if (normal.length == 0)
        {
            return null;
        }
        if (!isProjectDirectory(normal))
        {
            error = "That folder is not a Blue Lava project. It needs a project.json file.";
            return null;
        }
        return normal;
    }

    private void load()
    {
        if (settingsPath.length == 0 || !exists(settingsPath))
        {
            return;
        }
        string text;
        try
        {
            text = readText(settingsPath);
        }
        catch (Exception ex)
        {
            loadFailure = "The Builder settings could not be read: " ~ ex.msg;
            return;
        }
        JSONValue root;
        try
        {
            root = parseJSON(text);
        }
        catch (JSONException ex)
        {
            loadFailure = "The Builder settings are not valid JSON: " ~ ex.msg;
            return;
        }
        if (root.type != JSONType.object)
        {
            loadFailure = "The Builder settings are not valid JSON.";
            return;
        }
        if (auto directory = "projectsDirectory" in root)
        {
            if (directory.type == JSONType.string && directory.str.strip.length != 0)
            {
                string error;
                customProjectsDirectory = normalizeUserPath(directory.str, error);
            }
        }
        if (auto externals = "externalProjects" in root)
        {
            if (externals.type == JSONType.array)
            {
                foreach (JSONValue item; externals.array)
                {
                    if (item.type != JSONType.string)
                    {
                        continue;
                    }
                    string error;
                    string path = normalizeUserPath(item.str, error);
                    if (path.length != 0 && !containsExternal(path))
                    {
                        externalProjects ~= path;
                    }
                }
            }
        }
        if (auto open = "openProject" in root)
        {
            if (open.type == JSONType.string && open.str.strip.length != 0)
            {
                string error;
                openPath = normalizeUserPath(open.str, error);
            }
        }
        if (auto scrolling = "naturalScrolling" in root)
        {
            if (scrolling.type == JSONType.true_)
            {
                naturalScroll = true;
            }
            else if (scrolling.type == JSONType.false_)
            {
                naturalScroll = false;
            }
        }
        if (auto trust = "scriptTrust" in root)
        {
            if (trust.type == JSONType.object)
            {
                userScriptTrust = *trust;
            }
        }
        if (openPath.length != 0 && !isDirectChild(openPath) && !containsExternal(openPath))
        {
            externalProjects ~= openPath;
        }
    }

    private void saveSettings()
    {
        if (settingsPath.length == 0)
        {
            settingsFailure = "The project list could not be saved because no settings location is available.";
            return;
        }
        try
        {
            string parent = dirName(settingsPath);
            if (!exists(parent))
            {
                mkdirRecurse(parent);
            }
            JSONValue root = JSONValue(string[string].init);
            if (customProjectsDirectory.length != 0)
            {
                root["projectsDirectory"] = JSONValue(customProjectsDirectory);
            }
            JSONValue[] externals;
            foreach (path; externalProjects)
            {
                externals ~= JSONValue(path);
            }
            root["externalProjects"] = JSONValue(externals);
            if (openPath.length != 0)
            {
                root["openProject"] = JSONValue(openPath);
            }
            root["naturalScrolling"] = JSONValue(naturalScroll);
            if (userScriptTrust.type == JSONType.object)
            {
                root["scriptTrust"] = userScriptTrust;
            }
            write(settingsPath, root.toPrettyString() ~ "\n");
        }
        catch (Exception ex)
        {
            settingsFailure = "The project list could not be saved: " ~ ex.msg;
        }
    }

    private bool writeNewProject(string projectRoot, string identifier, string displayName, out string error)
    {
        try
        {
            string gameDirectory = buildPath(projectRoot, "project", "game");
            mkdirRecurse(gameDirectory);
            foreach (category; contentCategories)
            {
                mkdirRecurse(buildPath(gameDirectory, category));
            }
            JSONValue project = JSONValue(string[string].init);
            project["projectIdentifier"] = JSONValue(identifier);
            project["displayName"] = JSONValue(displayName);
            project["sourceRoot"] = JSONValue("project");
            project["buildRoot"] = JSONValue("build");
            project["bundleRoot"] = JSONValue("bundle");
            project["gameDatabaseName"] = JSONValue(identifier);
            project["developmentTrustEnabled"] = JSONValue(false);
            write(buildPath(projectRoot, "project.json"), project.toPrettyString() ~ "\n");

            JSONValue manifest = JSONValue(string[string].init);
            manifest["identifier"] = JSONValue(identifier);
            manifest["title"] = JSONValue(displayName);
            manifest["version"] = JSONValue("1.0.0");
            manifest["packageKind"] = JSONValue("game");
            manifest["license"] = JSONValue("MIT");
            manifest["supportedEnvironments"] = JSONValue([
                JSONValue("client"), JSONValue("headless"),
            ]);
            write(buildPath(gameDirectory, "manifest.json"), manifest.toPrettyString() ~ "\n");
            return true;
        }
        catch (Exception ex)
        {
            try
            {
                if (exists(projectRoot))
                {
                    rmdirRecurse(projectRoot);
                }
            }
            catch (Exception)
            {
            }
            error = ex.msg;
            return false;
        }
    }
}

/// Editable project and manifest fields shown on the Projects page.
struct ProjectDetails
{
    string identifier;
    string title;
    string versionName;
    string author;
    string description;
    string license;
    string packageKind;
    string icon;
}

/// One game or project script runtime and the binding surfaces it may use.
struct ScriptLanguagePolicy
{
    bool enabled = true;
    bool scene = true;
    bool ui = true;
    bool input = true;
    bool physics = false;
    bool compile = false;
}

enum ModScriptAccess
{
    untrusted,
    sandbox,
    allowed,
}

/// Embedded X3D and other document scripts. They stay in Sulfur's sandbox unless disabled.
struct EmbeddedScriptPolicy
{
    bool enabled = true;
    bool network = false;
    bool filesystem = false;
    bool nativeModules = false;
    string[] allowedOrigins;
    string[] deniedOrigins;
}

/// Game, mod, and embedded script authorization for one project.
struct ProjectScriptPolicy
{
    ScriptLanguagePolicy wasm;
    ScriptLanguagePolicy javascript;
    ScriptLanguagePolicy python;
    ScriptLanguagePolicy java;
    ModScriptAccess modAccess;
    bool modNativeModules;
    bool modShaders;
    string[] allowedMods;
    string[] deniedMods;
    EmbeddedScriptPolicy embedded;
}

/// True when cook, build, or run should pass `--dev-trust`.
bool scriptsNeedDevTrust(const ProjectScriptPolicy policy)
{
    return (policy.wasm.enabled && policy.wasm.compile) ||
        (policy.javascript.enabled && policy.javascript.compile);
}

/// True when every game runtime and embedded document scripts are off, so run passes `--no-scripts`.
bool scriptsDisabled(const ProjectScriptPolicy policy)
{
    return !policy.wasm.enabled && !policy.javascript.enabled && !policy.python.enabled &&
        !policy.java.enabled && !policy.embedded.enabled;
}

string modScriptAccessLabel(ModScriptAccess access)
{
    final switch (access)
    {
        case ModScriptAccess.untrusted:
            return "untrusted";
        case ModScriptAccess.sandbox:
            return "sandbox";
        case ModScriptAccess.allowed:
            return "allowed";
    }
}

/// Reads the manifest, falling back to `project.json` for the name and title.
ProjectDetails readProjectDetails(string projectRoot)
{
    ProjectDetails details;
    readProjectIdentity(projectRoot, details.identifier, details.title);
    string path = manifestFile(projectRoot);
    if (!exists(path))
    {
        return details;
    }
    JSONValue root;
    string error;
    if (!readJsonObject(path, root, error))
    {
        return details;
    }
    details.identifier = jsonText(root, "identifier", details.identifier).strip;
    details.title = jsonText(root, "title", details.title).strip;
    details.versionName = jsonText(root, "version", "").strip;
    details.author = jsonText(root, "author", "").strip;
    details.description = jsonText(root, "description", "").strip;
    details.license = jsonText(root, "license", "").strip;
    details.packageKind = jsonText(root, "packageKind", "").strip;
    details.icon = jsonText(root, "icon", "").strip;
    if (details.identifier.length == 0)
    {
        readProjectIdentity(projectRoot, details.identifier, details.title);
    }
    return details;
}

/// Writes the manifest and the project name and title. Other manifest keys stay in place.
bool writeProjectDetails(string projectRoot, ProjectDetails details, out string error)
{
    if (projectRoot.length == 0 || !exists(projectRoot))
    {
        error = "Open a project before saving.";
        return false;
    }
    details.identifier = details.identifier.strip;
    details.title = details.title.strip;
    details.versionName = details.versionName.strip;
    details.author = details.author.strip;
    details.description = details.description.strip;
    details.license = details.license.strip;
    details.packageKind = details.packageKind.strip;
    details.icon = details.icon.strip;
    if (details.identifier.length == 0)
    {
        error = "Enter a project name.";
        return false;
    }
    if (details.title.length == 0)
    {
        error = "Enter a display name.";
        return false;
    }
    string manifestPath = manifestFile(projectRoot);
    JSONValue manifest;
    if (!readJsonObject(manifestPath, manifest, error))
    {
        return false;
    }
    manifest["identifier"] = JSONValue(details.identifier);
    manifest["title"] = JSONValue(details.title);
    manifest["version"] = JSONValue(details.versionName);
    manifest["author"] = JSONValue(details.author);
    manifest["description"] = JSONValue(details.description);
    manifest["license"] = JSONValue(details.license);
    manifest["packageKind"] = JSONValue(details.packageKind);
    manifest["icon"] = JSONValue(details.icon);
    if (!writeJsonObject(manifestPath, manifest, error))
    {
        return false;
    }
    string configPath = projectFile(projectRoot);
    JSONValue project;
    if (!readJsonObject(configPath, project, error))
    {
        return false;
    }
    project["projectIdentifier"] = JSONValue(details.identifier);
    project["displayName"] = JSONValue(details.title);
    return writeJsonObject(configPath, project, error);
}

ProjectScriptPolicy readScriptPolicy(string projectRoot)
{
    ProjectScriptPolicy policy;
    string path = projectFile(projectRoot);
    if (!exists(path))
    {
        return policy;
    }
    JSONValue root;
    string error;
    if (!readJsonObject(path, root, error))
    {
        return policy;
    }
    auto found = "scriptPolicy" in root;
    if (found is null || found.type != JSONType.object)
    {
        return policy;
    }
    policy.wasm = readLanguagePolicy(*found, "wasm", policy.wasm);
    policy.javascript = readLanguagePolicy(*found, "javascript", policy.javascript);
    policy.python = readLanguagePolicy(*found, "python", policy.python);
    policy.java = readLanguagePolicy(*found, "java", policy.java);
    return policy;
}

bool writeScriptPolicy(string projectRoot, ProjectScriptPolicy policy, out string error)
{
    if (projectRoot.length == 0 || !exists(projectRoot))
    {
        error = "Open a project before saving.";
        return false;
    }
    string path = projectFile(projectRoot);
    JSONValue root;
    if (!readJsonObject(path, root, error))
    {
        return false;
    }
    JSONValue script = JSONValue(string[string].init);
    script["wasm"] = languagePolicyJson(policy.wasm, true);
    script["javascript"] = languagePolicyJson(policy.javascript, true);
    script["python"] = languagePolicyJson(policy.python, false);
    script["java"] = languagePolicyJson(policy.java, false);
    root["scriptPolicy"] = script;
    root["developmentTrustEnabled"] = JSONValue(scriptsNeedDevTrust(policy));
    return writeJsonObject(path, root, error);
}

/// The settings file under `$XDG_CONFIG_HOME/blue-lava` or `~/.config/blue-lava`.
string defaultBuilderSettingsPath()
{
    string configHome = environment.get("XDG_CONFIG_HOME", null);
    if (configHome.length == 0)
    {
        string home = environment.get("HOME", null);
        if (home.length == 0)
        {
            return null;
        }
        configHome = buildPath(home, ".config");
    }
    return buildPath(configHome, "blue-lava", "builder.json");
}

/// Walks upward from each start until it finds a Blue Lava checkout.
string findBlueLavaRoot(const string[] starts)
{
    foreach (start; starts)
    {
        if (start.length == 0)
        {
            continue;
        }
        string current;
        try
        {
            current = buildNormalizedPath(absolutePath(start));
        }
        catch (Exception)
        {
            continue;
        }
        for (int depth = 0; depth < 12 && current.length != 0; ++depth)
        {
            if (isBlueLavaRoot(current))
            {
                return current;
            }
            string parent = dirName(current);
            if (parent == current)
            {
                break;
            }
            current = parent;
        }
    }
    return null;
}

/// True when `directory` contains `project.json` or `project/project.json`.
bool isProjectDirectory(string directory)
{
    if (directory.length == 0 || !exists(directory) || !isDir(directory))
    {
        return false;
    }
    return isFile(buildPath(directory, "project.json")) ||
        isFile(buildPath(directory, "project", "project.json"));
}

private bool isBlueLavaRoot(string directory)
{
    string moduleFile = buildPath(directory, "MODULE.bazel");
    if (!exists(moduleFile) || !isFile(moduleFile) ||
        !exists(buildPath(directory, "builder", "BUILD.bazel")) ||
        !exists(buildPath(directory, "cli", "BUILD.bazel")))
    {
        return false;
    }
    try
    {
        return readText(moduleFile).canFind("name = \"blue-lava\"") ||
            readText(moduleFile).canFind("name = \"bluelava\"");
    }
    catch (Exception)
    {
        return false;
    }
}

private string manifestFile(string projectRoot)
{
    string nested = buildPath(projectRoot, "project", "game", "manifest.json");
    if (exists(nested))
    {
        return nested;
    }
    string flat = buildPath(projectRoot, "manifest.json");
    if (exists(flat))
    {
        return flat;
    }
    return nested;
}

private string projectFile(string projectRoot)
{
    string rootFile = buildPath(projectRoot, "project.json");
    if (exists(rootFile))
    {
        return rootFile;
    }
    string nested = buildPath(projectRoot, "project", "project.json");
    if (exists(nested))
    {
        return nested;
    }
    return rootFile;
}

private bool readJsonObject(string path, out JSONValue root, out string error)
{
    if (!exists(path))
    {
        root = JSONValue(string[string].init);
        return true;
    }
    try
    {
        root = parseJSON(readText(path));
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    if (root.type != JSONType.object)
    {
        error = "Expected a JSON object in " ~ path ~ ".";
        return false;
    }
    return true;
}

private bool writeJsonObject(string path, JSONValue root, out string error)
{
    try
    {
        string parent = dirName(path);
        if (!exists(parent))
        {
            mkdirRecurse(parent);
        }
        write(path, root.toPrettyString() ~ "\n");
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

private string jsonText(JSONValue root, string key, string fallback)
{
    auto value = key in root;
    if (value is null || value.type != JSONType.string)
    {
        return fallback;
    }
    return value.str;
}

private bool jsonFlag(JSONValue root, string key, bool fallback)
{
    auto value = key in root;
    if (value is null)
    {
        return fallback;
    }
    if (value.type == JSONType.true_)
    {
        return true;
    }
    if (value.type == JSONType.false_)
    {
        return false;
    }
    return fallback;
}

private string[] jsonTexts(JSONValue root, string key)
{
    string[] values;
    auto found = key in root;
    if (found is null || found.type != JSONType.array)
    {
        return values;
    }
    foreach (JSONValue item; found.array)
    {
        if (item.type == JSONType.string && item.str.strip.length != 0)
        {
            values ~= item.str.strip;
        }
    }
    return values;
}

private JSONValue jsonStringArray(const string[] values)
{
    JSONValue[] items;
    foreach (value; values)
    {
        items ~= JSONValue(value);
    }
    return JSONValue(items);
}

private ScriptLanguagePolicy readLanguagePolicy(JSONValue root, string key, ScriptLanguagePolicy fallback)
{
    auto found = key in root;
    if (found is null || found.type != JSONType.object)
    {
        return fallback;
    }
    ScriptLanguagePolicy policy = fallback;
    policy.enabled = jsonFlag(*found, "enabled", fallback.enabled);
    policy.scene = jsonFlag(*found, "scene", fallback.scene);
    policy.ui = jsonFlag(*found, "ui", fallback.ui);
    policy.input = jsonFlag(*found, "input", fallback.input);
    policy.physics = jsonFlag(*found, "physics", fallback.physics);
    policy.compile = jsonFlag(*found, "compile", fallback.compile);
    return policy;
}

private JSONValue languagePolicyJson(ScriptLanguagePolicy policy, bool includeCompile)
{
    JSONValue root = JSONValue(string[string].init);
    root["enabled"] = JSONValue(policy.enabled);
    root["scene"] = JSONValue(policy.scene);
    root["ui"] = JSONValue(policy.ui);
    root["input"] = JSONValue(policy.input);
    root["physics"] = JSONValue(policy.physics);
    if (includeCompile)
    {
        root["compile"] = JSONValue(policy.compile);
    }
    return root;
}

private void applyUserScriptTrust(JSONValue entry, ref ProjectScriptPolicy policy)
{
    auto mods = "mods" in entry;
    if (mods !is null && mods.type == JSONType.object)
    {
        policy.modAccess = modAccessFromLabel(jsonText(*mods, "access", "untrusted"), policy.modAccess);
        policy.modNativeModules = jsonFlag(*mods, "nativeModules", policy.modNativeModules);
        policy.modShaders = jsonFlag(*mods, "shaders", policy.modShaders);
        policy.allowedMods = jsonTexts(*mods, "allowed");
        policy.deniedMods = jsonTexts(*mods, "denied");
    }
    auto embedded = "embedded" in entry;
    if (embedded !is null && embedded.type == JSONType.object)
    {
        policy.embedded.enabled = jsonFlag(*embedded, "enabled", policy.embedded.enabled);
        policy.embedded.network = jsonFlag(*embedded, "network", policy.embedded.network);
        policy.embedded.filesystem = jsonFlag(*embedded, "filesystem", policy.embedded.filesystem);
        policy.embedded.nativeModules = jsonFlag(*embedded, "nativeModules", policy.embedded.nativeModules);
        policy.embedded.allowedOrigins = jsonTexts(*embedded, "allowedOrigins");
        policy.embedded.deniedOrigins = jsonTexts(*embedded, "deniedOrigins");
    }
}

private JSONValue userScriptTrustJson(const ProjectScriptPolicy policy)
{
    JSONValue mods = JSONValue(string[string].init);
    mods["access"] = JSONValue(modScriptAccessLabel(policy.modAccess));
    mods["nativeModules"] = JSONValue(policy.modNativeModules);
    mods["shaders"] = JSONValue(policy.modShaders);
    mods["allowed"] = jsonStringArray(policy.allowedMods);
    mods["denied"] = jsonStringArray(policy.deniedMods);
    JSONValue embedded = JSONValue(string[string].init);
    embedded["enabled"] = JSONValue(policy.embedded.enabled);
    embedded["network"] = JSONValue(policy.embedded.network);
    embedded["filesystem"] = JSONValue(policy.embedded.filesystem);
    embedded["nativeModules"] = JSONValue(policy.embedded.nativeModules);
    embedded["allowedOrigins"] = jsonStringArray(policy.embedded.allowedOrigins);
    embedded["deniedOrigins"] = jsonStringArray(policy.embedded.deniedOrigins);
    JSONValue entry = JSONValue(string[string].init);
    entry["mods"] = mods;
    entry["embedded"] = embedded;
    return entry;
}

private ModScriptAccess modAccessFromLabel(string label, ModScriptAccess fallback)
{
    switch (label)
    {
        case "sandbox":
            return ModScriptAccess.sandbox;
        case "allowed":
            return ModScriptAccess.allowed;
        case "untrusted":
            return ModScriptAccess.untrusted;
        default:
            return fallback;
    }
}

private void readProjectIdentity(string projectRoot, out string identifier, out string displayName)
{
    identifier = baseName(projectRoot);
    displayName = identifier;
    string configPath = buildPath(projectRoot, "project.json");
    if (!exists(configPath))
    {
        configPath = buildPath(projectRoot, "project", "project.json");
    }
    if (!exists(configPath))
    {
        return;
    }
    try
    {
        JSONValue root = parseJSON(readText(configPath));
        if (root.type != JSONType.object)
        {
            return;
        }
        if (auto name = "displayName" in root)
        {
            if (name.type == JSONType.string && name.str.strip.length != 0)
            {
                displayName = name.str.strip;
            }
        }
        if (auto id = "projectIdentifier" in root)
        {
            if (id.type == JSONType.string && id.str.strip.length != 0)
            {
                identifier = id.str.strip;
            }
        }
        else if (auto id = "identifier" in root)
        {
            if (id.type == JSONType.string && id.str.strip.length != 0)
            {
                identifier = id.str.strip;
            }
        }
    }
    catch (Exception)
    {
    }
}

private string directoryNameFromDisplayName(string displayName, out string error)
{
    string slug;
    bool hyphen = false;
    foreach (dchar character; displayName.strip)
    {
        dchar lower = toLower(character);
        bool separator = isWhite(character) || character == '_' || character == '-';
        bool keep = (lower >= 'a' && lower <= 'z') || (lower >= '0' && lower <= '9') || lower > 127;
        if (separator || !keep)
        {
            if (slug.length != 0 && !hyphen)
            {
                slug ~= '-';
                hyphen = true;
            }
            continue;
        }
        hyphen = false;
        slug ~= lower;
    }
    if (slug.length != 0 && slug[$ - 1] == '-')
    {
        slug = slug[0 .. $ - 1];
    }
    if (slug.length == 0)
    {
        error = "The display name needs a letter or number to name the project folder.";
        return null;
    }
    return slug;
}

private bool validDirectoryName(string name, out string error)
{
    if (name.length == 0 || name == "." || name == "..")
    {
        error = "The directory name is not valid.";
        return false;
    }
    foreach (char character; name)
    {
        if (character == '/' || character == '\\' || character < 32 || character == ' ' || character == '\t')
        {
            error = "The directory name has to be a single folder name without spaces.";
            return false;
        }
    }
    return true;
}

private string normalizeUserPath(string path, out string error)
{
    string trimmed = path.strip;
    if (trimmed.length == 0)
    {
        error = "Enter a path.";
        return null;
    }
    try
    {
        return buildNormalizedPath(absolutePath(expandTilde(trimmed)));
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
}

private bool pathInside(string parent, string child)
{
    string parentPath = buildNormalizedPath(parent);
    string childPath = buildNormalizedPath(child);
    if (childPath == parentPath)
    {
        return true;
    }
    string prefix = parentPath ~ dirSeparator;
    return childPath.length > prefix.length && childPath[0 .. prefix.length] == prefix;
}

private bool copyAuthoringProject(string source, string destination, out string error)
{
    if (exists(destination))
    {
        error = "The destination already exists.";
        return false;
    }
    if (pathInside(source, destination))
    {
        error = "The destination is inside the project.";
        return false;
    }
    string[] excluded = generatedDirectoryNames(source);
    if (!copyChildren(source, destination, excluded, error))
    {
        removePartial(destination);
        return false;
    }
    return true;
}

private bool copyEntireDirectory(string source, string destination, out string error)
{
    if (exists(destination))
    {
        error = "The destination already exists.";
        return false;
    }
    if (!copyChildren(source, destination, null, error))
    {
        removePartial(destination);
        return false;
    }
    return true;
}

private bool copyChildren(string source, string destination, const string[] excluded, out string error)
{
    try
    {
        mkdirRecurse(destination);
        foreach (DirEntry entry; dirEntries(source, SpanMode.shallow))
        {
            string name = baseName(entry.name);
            if (excluded.canFind(name))
            {
                continue;
            }
            string target = buildPath(destination, name);
            if (entry.isSymlink)
            {
                version (Windows)
                {
                    error = "Cannot preserve a Windows reparse point while copying " ~ entry.name;
                    return false;
                }
                else
                {
                    symlink(readLink(entry.name), target);
                }
                continue;
            }
            if (entry.isDir)
            {
                if (!copyChildren(entry.name, target, null, error))
                {
                    return false;
                }
                continue;
            }
            if (entry.isFile)
            {
                copy(entry.name, target);
            }
        }
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

private void removePartial(string destination)
{
    try
    {
        if (exists(destination))
        {
            rmdirRecurse(destination);
        }
    }
    catch (Exception)
    {
    }
}

private string[] generatedDirectoryNames(string projectRoot)
{
    string[] names = ["build", "bundle"];
    addGeneratedName(readProjectConfig(projectRoot), "buildRoot", names);
    addGeneratedName(readProjectConfig(projectRoot), "bundleRoot", names);
    return names;
}

private JSONValue readProjectConfig(string projectRoot)
{
    string configPath = buildPath(projectRoot, "project.json");
    if (!exists(configPath))
    {
        configPath = buildPath(projectRoot, "project", "project.json");
    }
    if (!exists(configPath))
    {
        return JSONValue.init;
    }
    try
    {
        return parseJSON(readText(configPath));
    }
    catch (Exception)
    {
        return JSONValue.init;
    }
}

private void addGeneratedName(JSONValue config, string key, ref string[] names)
{
    if (config.type != JSONType.object)
    {
        return;
    }
    auto configured = key in config;
    if (configured is null || configured.type != JSONType.string)
    {
        return;
    }
    string path = configured.str.strip;
    if (path.length == 0 || isAbsolute(path))
    {
        return;
    }
    auto parts = pathSplitter(path);
    if (parts.empty)
    {
        return;
    }
    string first = parts.front;
    if (first.length == 0 || first == "." || first == "..")
    {
        return;
    }
    if (!names.canFind(first))
    {
        names ~= first;
    }
}

private immutable string[] contentCategories = [
    "asset",
    "scene",
    "domain",
    "entity",
    "prefab",
    "component",
    "system",
    "script",
    "shader",
    "audio",
    "video",
    "input",
    "ui",
    "cutscene",
    "configuration",
    "persistence",
    "module",
];
