// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.projects;

import bluelava.designer.build : BuildArea;
import bluelava.designer.room;

import bluelava.designer.tiles : TileMap;

import bluelava.designer.modeling : multiply, PreviewAudio, SnapSettings;
import bluelava.designer.timeline : timelineId;

import std.algorithm.iteration : filter;
import std.algorithm.searching : canFind, count, endsWith, startsWith;
import std.conv : to;
import std.algorithm.sorting : sort;
import std.array : array, join, replace;
import std.file : DirEntry, copy, dirEntries, exists, isDir, isFile, isSymlink, mkdirRecurse, read,
    readText, rename, rmdirRecurse, write, SpanMode;
version (Posix) import std.file : readLink, symlink;
import bluelava.designer.json_text : JsonLayout, compactJson, member, prettyJson, removeMember, setMember;
import bluelava.designer.script_languages : FoundScript, ScriptActionRead, ScriptFunctionInfo, ScriptInputUse,
    ScriptSource, ScriptSyntax, discoverScriptFunctions, findProjectScripts, findScriptInputUse, languageForPath,
    usesScriptBuildScript, validHandlerName;
import bluelava.cooking.packaging : defaultPackageDirectory;
import bluelava.cooking.project_model : isScriptBuildName, readScriptApiSettings;
import bluelava.cooking.source_parser : JavaClass, parseConfigurationLayerJson, readJavaArtifact, resolveJavaEntry;
import bluelava.core.configuration : settingWindowHeight, settingWindowWidth;
import bluelava.core.manifest : ConfigurationLayer, ConfigurationScope;
import bluelava.core.scripting : scriptingApiSettingPrefix;
import bluelava.core.types : PropertyValueKind, componentIdentifierOf, TypeDescriptor, TypeCategory,
    PropertyPersistence, PropertyValue;
import bluelava.modules.audio.api : SoundSourceComponent, audioCapability;
import bluelava.modules.input.api : inputCapability;
import bluelava.modules.physics.api : ColliderComponent, PhysicsMotion, PhysicsShape,
    RigidBodyComponent, physicsCapability;
import bluelava.modules.ui.api : uiCapability;
import bluelava.designer.interface_designer : ButtonAction, actionIsSessionFlow, contentPath;
import std.json : JSONException, JSONOptions, JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, dirSeparator,
    expandTilde, isAbsolute, pathSplitter, relativePath, stripExtension;
import std.process : environment;
import std.string : icmp, indexOf, strip;
import std.uni : isWhite, toLower;

/// Largest window width or height the settings accept, matching the engine's window settings.
enum uint maximumWindowExtent = 16_384;

/// One project the Designer can show, open, move, or delete.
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

/// The Designer's saved project list: the projects directory, projects added from other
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
    private SnapSettings snapSettings;
    private bool autoOpenProject = true;
    private string toolDirectories;
    private uint windowWidth;
    private uint windowHeight;
    private bool windowMaximized;
    private double[string] splitterSizes;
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

    bool openProjectOnNewAdd() const
    {
        return autoOpenProject;
    }

    void setOpenProjectOnNewAdd(bool enabled)
    {
        if (autoOpenProject != enabled)
        {
            autoOpenProject = enabled;
            saveSettings();
        }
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

    /// How drags in the Domain Modeler's viewport snap. Both kinds of snapping start off.
    SnapSettings snapping() const
    {
        return snapSettings;
    }

    void setSnapping(SnapSettings settings)
    {
        if (snapSettings == settings || !SnapSettings.validStep(settings.gridSize) ||
            !SnapSettings.validStep(settings.angleStep))
        {
            return;
        }
        snapSettings = settings;
        saveSettings();
    }

    /// Folders that hold packaging tools, separated like `PATH`. `PATH` itself is always searched.
    string packagingToolDirectories() const
    {
        return toolDirectories;
    }

    void setPackagingToolDirectories(string directories)
    {
        if (toolDirectories == directories)
        {
            return;
        }
        toolDirectories = directories;
        saveSettings();
    }

    /// The Designer window's last restored size and whether it was maximized. False until a size is saved.
    bool windowGeometry(out uint width, out uint height, out bool maximized) const
    {
        if (windowWidth == 0 || windowHeight == 0)
        {
            return false;
        }
        width = windowWidth;
        height = windowHeight;
        maximized = windowMaximized;
        return true;
    }

    /// Remembers the Designer window's restored size and maximized state. A zero size is ignored.
    void setWindowGeometry(uint width, uint height, bool maximized)
    {
        if (width == 0 || height == 0 || width > maximumWindowExtent || height > maximumWindowExtent)
        {
            return;
        }
        if (width == windowWidth && height == windowHeight && maximized == windowMaximized)
        {
            return;
        }
        windowWidth = width;
        windowHeight = height;
        windowMaximized = maximized;
        saveSettings();
    }

    /// The last saved size (width or height) of splitter `identifier`, or 0 when none is saved.
    double splitterSize(string identifier) const
    {
        return splitterSizes.get(identifier, 0);
    }

    /// All saved splitter sizes keyed by splitter identifier.
    const(double[string]) allSplitterSizes() const
    {
        return splitterSizes;
    }

    /// Remembers the size of a splitter's anchored pane. Invalid or unchanged sizes are ignored.
    void setSplitterSize(string identifier, double size)
    {
        import std.math : isFinite;
        if (identifier.length == 0 || !isFinite(size) || size < 1 || size > maximumWindowExtent)
        {
            return;
        }
        double rounded = cast(double) cast(long)(size + 0.5);
        if (auto existing = identifier in splitterSizes)
        {
            if (*existing == rounded)
            {
                return;
            }
        }
        splitterSizes[identifier] = rounded;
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
        size_t copied;
        return addNewProject(displayName, directoryName, location, null, createdPath, copied, error);
    }

    /// Creates a project from the artwork, audio, fonts and video of the project at `source` and
    /// leaves it closed. Files keep their bytes and their paths beneath the game folder. The manifest
    /// is new, nothing else is carried over, and the source project is not changed.
    bool cloneProject(string source, string displayName, string directoryName, string location,
        out string clonedPath, out size_t copied, out string error)
    {
        begin();
        string normal = requireProject(source, error);
        if (normal.length == 0)
        {
            return false;
        }
        return addNewProject(displayName, directoryName, location, normal, clonedPath, copied, error);
    }

    private bool addNewProject(string displayName, string directoryName, string location, string mediaSource,
        out string createdPath, out size_t copied, out string error)
    {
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
        if (mediaSource.length != 0 && pathInside(mediaSource, createdPath))
        {
            error = "The destination is inside the project.";
            return false;
        }
        if (!writeNewProject(createdPath, folderName, title, error))
        {
            return false;
        }
        if (mediaSource.length != 0 && !copyProjectMedia(mediaSource, createdPath, copied, error))
        {
            removePartial(createdPath);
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
            loadFailure = "The Designer settings could not be read: " ~ ex.msg;
            return;
        }
        JSONValue root;
        try
        {
            root = parseJSON(text);
        }
        catch (JSONException ex)
        {
            loadFailure = "The Designer settings are not valid JSON: " ~ ex.msg;
            return;
        }
        if (root.type != JSONType.object)
        {
            loadFailure = "The Designer settings are not valid JSON.";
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
        autoOpenProject = jsonFlag(root, "openProjectOnNewAdd", true);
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
        if (auto snap = "snapping" in root)
        {
            if (snap.type == JSONType.object)
            {
                snapSettings.grid = jsonFlag(*snap, "grid", false);
                snapSettings.angle = jsonFlag(*snap, "angle", false);
                snapSettings.gridSize = snapStep(*snap, "gridSize", snapSettings.gridSize);
                snapSettings.angleStep = snapStep(*snap, "angleStep", snapSettings.angleStep);
            }
        }
        toolDirectories = jsonText(root, "packagingTools", "").strip;
        if (auto window = "window" in root)
        {
            if (window.type == JSONType.object)
            {
                uint width = windowExtent(*window, "width");
                uint height = windowExtent(*window, "height");
                if (width != 0 && height != 0)
                {
                    windowWidth = width;
                    windowHeight = height;
                    auto maximized = "maximized" in *window;
                    windowMaximized = maximized !is null && maximized.type == JSONType.true_;
                }
            }
        }
        if (auto trust = "scriptTrust" in root)
        {
            if (trust.type == JSONType.object)
            {
                userScriptTrust = *trust;
            }
        }
        if (auto splitters = "splitters" in root)
        {
            if (splitters.type == JSONType.object)
            {
                import std.math : isFinite;
                foreach (key, value; splitters.object)
                {
                    double size = 0;
                    if (value.type == JSONType.integer)
                    {
                        size = cast(double) value.integer;
                    }
                    else if (value.type == JSONType.uinteger && value.uinteger <= maximumWindowExtent)
                    {
                        size = cast(double) value.uinteger;
                    }
                    else if (value.type == JSONType.float_)
                    {
                        size = value.floating;
                    }
                    if (key.length != 0 && isFinite(size) && size >= 1 && size <= maximumWindowExtent)
                    {
                        splitterSizes[key] = cast(double) cast(long)(size + 0.5);
                    }
                }
            }
        }
        if (openPath.length != 0 && !isDirectChild(openPath) && !containsExternal(openPath))
        {
            externalProjects ~= openPath;
        }
    }

    private static double snapStep(const JSONValue snap, string key, double fallback)
    {
        auto value = key in snap;
        if (value is null)
        {
            return fallback;
        }
        double step = value.type == JSONType.float_ ? value.floating : value.type == JSONType.integer ?
            value.integer : value.type == JSONType.uinteger ? value.uinteger : 0;
        return SnapSettings.validStep(step) ? step : fallback;
    }

    private static uint windowExtent(const JSONValue window, string key)
    {
        auto value = key in window;
        if (value is null)
        {
            return 0;
        }
        long extent;
        if (value.type == JSONType.integer)
        {
            extent = value.integer;
        }
        else if (value.type == JSONType.uinteger && value.uinteger <= maximumWindowExtent)
        {
            extent = cast(long) value.uinteger;
        }
        if (extent <= 0 || extent > maximumWindowExtent)
        {
            return 0;
        }
        return cast(uint) extent;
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
            root["openProjectOnNewAdd"] = JSONValue(autoOpenProject);
            root["naturalScrolling"] = JSONValue(naturalScroll);
            JSONValue snap = JSONValue(string[string].init);
            snap["grid"] = JSONValue(snapSettings.grid);
            snap["gridSize"] = JSONValue(snapSettings.gridSize);
            snap["angle"] = JSONValue(snapSettings.angle);
            snap["angleStep"] = JSONValue(snapSettings.angleStep);
            root["snapping"] = snap;
            if (toolDirectories.length != 0)
            {
                root["packagingTools"] = JSONValue(toolDirectories);
            }
            if (windowWidth != 0 && windowHeight != 0)
            {
                JSONValue window = JSONValue(string[string].init);
                window["width"] = JSONValue(windowWidth);
                window["height"] = JSONValue(windowHeight);
                window["maximized"] = JSONValue(windowMaximized);
                root["window"] = window;
            }
            if (userScriptTrust.type == JSONType.object)
            {
                root["scriptTrust"] = userScriptTrust;
            }
            if (splitterSizes.length != 0)
            {
                JSONValue splitters = JSONValue(string[string].init);
                foreach (key, size; splitterSizes)
                {
                    splitters[key] = JSONValue(size);
                }
                root["splitters"] = splitters;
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

/// What one row of the Domain Modeler's hierarchy stands for.
enum CompositionNodeKind
{
    manifest,
    domain,
    prefab,
    entity,
    component,
    script,
}

/// One row of the loaded project's composition: Manifest, Domain, Prefab, Entity, Component or
/// Script. `parent` indexes the containing row in `ProjectComposition.nodes`; the manifest has none.
/// Rows inside a prefab name the prefab's file, and entity rows the entity's local identifier, so
/// edits can be written back.
struct CompositionNode
{
    CompositionNodeKind kind;
    size_t parent = size_t.max;
    string name;
    string[] details;
    string domainIdentifier;
    string prefabIdentifier;
    string prefabPath;
    string localId;
    /// For an entity: the local identifier of the entity whose scene it is placed in.
    string sceneHost;
    /// For an entity that holds a scene: the local identifier of the camera entity the game uses in it.
    string sceneCamera;
    /// For an entity: it is the camera the game uses in its scene.
    bool gameCamera;
    /// For a prefab or its entities: the prefab builds on another one, whose entities are not listed.
    bool inherits;
    /// For a prefab: the rows of its entities that hold a scene of their own.
    size_t[] scenes;
    bool hasTransform;
    /// For a component: its place in the entity's `components`, and its `properties` object.
    size_t componentIndex = size_t.max;
    JSONValue properties;
    double[3] translation = [0, 0, 0];
    double[4] rotation = [0, 0, 0, 1];
    double[3] scale = [1, 1, 1];
}

/// The loaded project as the Domain Modeler shows it, and anything that could not be read.
struct ProjectComposition
{
    string manifestPath;
    string sourceRoot;
    /// Each row is followed by the rows inside it. A project can have thousands, so code that runs for
    /// each entity must not go through all of them.
    CompositionNode[] nodes;
    string[] problems;
}

/// The Domain Modeler's hierarchy text for `node`. Entities show their name alone, components their
/// type without the `bluelava.` prefix.
string compositionLabel(const CompositionNode node)
{
    final switch (node.kind)
    {
        case CompositionNodeKind.manifest: return "Manifest: " ~ node.name;
        case CompositionNodeKind.domain: return "Domain: " ~ node.name;
        case CompositionNodeKind.prefab: return "Prefab: " ~ node.name;
        case CompositionNodeKind.entity: return node.gameCamera ? "Game camera: " ~ node.name : node.name;
        case CompositionNodeKind.component:
            return node.name.length > 9 && node.name[0 .. 9] == "bluelava." ? node.name[9 .. $] : node.name;
        case CompositionNodeKind.script: return "Script: " ~ node.name;
    }
}

/// Reads the project's manifest and the prefabs its startup instances place in each domain.
ProjectComposition readProjectComposition(string projectRoot, bool includeUnplaced = false)
{
    return readSourceComposition(dirName(manifestFile(projectRoot)), baseName(projectRoot), includeUnplaced);
}

private ProjectComposition readSourceComposition(string sourceRoot, string defaultName = null, bool includeUnplaced = false)
{
    ProjectComposition composition;
    string manifestPath = buildPath(sourceRoot, "manifest.json");
    composition.manifestPath = manifestPath;
    composition.sourceRoot = dirName(manifestPath);
    if (!exists(manifestPath))
    {
        composition.problems ~= "No manifest at " ~ manifestPath ~ ".";
        return composition;
    }
    JSONValue manifest;
    string error;
    if (!readJsonObject(manifestPath, manifest, error))
    {
        composition.problems ~= "Could not read " ~ manifestPath ~ ": " ~ error;
        return composition;
    }

    CompositionNode root = {
        kind: CompositionNodeKind.manifest,
        name: jsonText(manifest, "title", jsonText(manifest, "identifier", defaultName)),
    };
    root.details ~= "Identifier: " ~ jsonText(manifest, "identifier", "");
    root.details ~= "Version: " ~ jsonText(manifest, "version", "");
    string[] capabilities = jsonTexts(manifest, "requiredCapabilities");
    if (capabilities.length != 0)
    {
        root.details ~= "Required capabilities: " ~ capabilities.join(", ");
    }
    composition.nodes ~= root;

    string[string] prefabPaths;
    JSONValue[string] prefabs = readPrefabs(buildPath(composition.sourceRoot, "prefab"), prefabPaths,
        composition.problems);
    JSONValue[] instances = jsonObjects(manifest, "startupInstances");
    foreach (JSONValue domainValue; jsonObjects(manifest, "startupDomains"))
    {
        string domainIdentifier = jsonText(domainValue, "identifier", "");
        CompositionNode domain = {
            kind: CompositionNodeKind.domain,
            parent: 0,
            name: jsonText(domainValue, "name", domainIdentifier),
            domainIdentifier: domainIdentifier,
        };
        domain.details ~= "Identifier: " ~ domainIdentifier;
        domain.details ~= "Step mode: " ~ jsonText(domainValue, "stepMode", "default");
        string description = jsonText(domainValue, "description", "");
        if (description.length != 0)
        {
            domain.details ~= description;
        }
        size_t domainIndex = composition.nodes.length;
        composition.nodes ~= domain;
        foreach (JSONValue instance; instances)
        {
            if (jsonText(instance, "domainIdentifier", "") == domainIdentifier)
            {
                string identifier = jsonText(instance, "prefabIdentifier", "");
                addPrefab(composition, domainIndex, identifier, identifier in prefabs,
                    prefabPaths.get(identifier, null));
            }
        }
    }
    if (includeUnplaced)
    {
        bool[string] placed;
        foreach (node; composition.nodes)
            if (node.kind == CompositionNodeKind.prefab) placed[node.prefabIdentifier] = true;
        foreach (id; prefabs.keys.sort)
            if (id !in placed)
                addPrefab(composition, 0, id, id in prefabs, prefabPaths[id]);
    }
    foreach (index; 0 .. composition.nodes.length)
    {
        size_t scene = placedScene(composition, index);
        composition.nodes[index].gameCamera = scene != size_t.max &&
            composition.nodes[scene].sceneCamera == composition.nodes[index].localId;
    }
    reportHiddenScenes(composition, capabilities ~ jsonTexts(manifest, "optionalCapabilities"));
    return composition;
}

/// Whether row `entity` has a component of type `typeIdentifier`; `component` is its row.
bool entityComponent(const ProjectComposition composition, size_t entity, string typeIdentifier, out size_t component)
{
    if (entity >= composition.nodes.length)
    {
        return false;
    }
    foreach (index; entity + 1 .. composition.nodes.length)
    {
        const CompositionNode* node = &composition.nodes[index];
        if (node.parent != entity)
        {
            break;
        }
        if (node.kind == CompositionNodeKind.component && node.name == typeIdentifier)
        {
            component = index;
            return true;
        }
    }
    return false;
}

/// The row of the entity whose scene the entity in row `entity` is placed in, or `size_t.max`.
size_t placedScene(const ProjectComposition composition, size_t entity)
{
    const node = composition.nodes[entity];
    if (node.kind == CompositionNodeKind.entity && node.sceneHost.length != 0)
    {
        foreach (scene; prefabScenes(composition, node.parent))
        {
            if (composition.nodes[scene].localId == node.sceneHost)
            {
                return scene;
            }
        }
    }
    return size_t.max;
}

/// Whether the entity in row `entity` holds a scene that the game shows without a cutscene.
bool sceneShown(const ProjectComposition composition, size_t entity)
{
    size_t instance, view;
    return entityComponent(composition, entity, sceneInstanceComponentType, instance) &&
        entityComponent(composition, entity, sceneViewComponentType, view) &&
        (composition.nodes[view].properties.type != JSONType.object ||
            jsonFlag(composition.nodes[view].properties, "enabled", true));
}

/// Whether the game shows a scene of the domain in row `domain` without a cutscene.
bool domainShowsScene(const ProjectComposition composition, size_t domain)
{
    foreach (index, node; composition.nodes)
    {
        if (node.kind == CompositionNodeKind.entity && compositionDomain(composition, index) == domain &&
            sceneShown(composition, index))
        {
            return true;
        }
    }
    return false;
}

/// The rows of the entities of the prefab in row `prefab` that hold a scene of their own.
const(size_t)[] prefabScenes(const ProjectComposition composition, size_t prefab)
{
    return prefab < composition.nodes.length ? composition.nodes[prefab].scenes : null;
}

/// Whether row `entity` is an entity to be drawn in a scene that is in none, so nothing shows it.
bool entityWithoutScene(const ProjectComposition composition, size_t entity)
{
    size_t component;
    if (entity >= composition.nodes.length || composition.nodes[entity].kind != CompositionNodeKind.entity ||
        entityComponent(composition, entity, sceneInstanceComponentType, component) ||
        !entityComponent(composition, entity, sceneMountComponentType, component))
    {
        return false;
    }
    const CompositionNode node = composition.nodes[entity];
    return !(node.inherits && node.sceneHost.length != 0) &&
        !prefabScenes(composition, node.parent).canFind!(scene => composition.nodes[scene].localId == node.sceneHost);
}

/// Reports, in the project's problems and on the entity, each placed scene that the game leaves out: an
/// entity in no scene, and a scene that entities are placed in but that neither a scene view nor a
/// cutscene shows.
private void reportHiddenScenes(ref ProjectComposition composition, const string[] capabilities)
{
    bool cutscenes = showsScenesInCutscenes(composition.sourceRoot);
    bool viewed;
    // The scenes that entities are placed in, and the domains whose game shows a scene.
    bool[size_t] hosts, showing;
    foreach (index, ref node; composition.nodes)
    {
        if (node.kind == CompositionNodeKind.entity)
        {
            size_t scene = placedScene(composition, index);
            if (scene != size_t.max)
            {
                hosts[scene] = true;
            }
            if (sceneShown(composition, index))
            {
                showing[compositionDomain(composition, index)] = true;
            }
        }
    }
    foreach (index, ref node; composition.nodes)
    {
        if (node.kind != CompositionNodeKind.entity)
        {
            continue;
        }
        size_t component;
        string problem, remedy;
        if (sceneShown(composition, index))
        {
            viewed = true;
        }
        else if (entityComponent(composition, index, sceneInstanceComponentType, component))
        {
            if (index in hosts && !cutscenes)
            {
                problem = compositionDomain(composition, index) in showing ?
                    "The game does not show the scene '" ~ node.name ~ "', because its domain already shows " ~
                        "another one. Place its entities in that scene's prefab." :
                    "The game does not show the scene '" ~ node.name ~
                        "'. Select it in the Domain Modeler and choose Show in game.";
            }
        }
        else if (entityWithoutScene(composition, index))
        {
            problem = "The game does not show '" ~ node.name ~ "', because it is in no scene.";
            remedy = " Select it in the Domain Modeler to put it in one.";
        }
        if (problem.length != 0)
        {
            node.details ~= problem;
            composition.problems ~= problem ~ remedy;
        }
    }
    if (viewed && !capabilities.canFind(scenePresentationCapabilityName))
    {
        composition.problems ~= "The game shows no scene, because manifest.json does not list " ~
            scenePresentationCapabilityName ~ " in requiredCapabilities or optionalCapabilities.";
    }
}

/// Whether a cutscene of the project shows a scene, as games that switch views from scripts do.
bool showsScenesInCutscenes(string sourceRoot)
{
    string folder = buildPath(sourceRoot, "cutscene");
    if (!exists(folder) || !isDir(folder))
    {
        return false;
    }
    foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
    {
        JSONValue cutscene;
        string error;
        if (!readJsonObject(entry.name, cutscene, error))
        {
            continue;
        }
        foreach (segment; jsonObjects(cutscene, "segments"))
        {
            if (jsonObjects(segment, "cues").canFind!(cue => jsonText(cue, "kind", "") == "scene"))
            {
                return true;
            }
        }
    }
    return false;
}

/// The prefab files of the project's prefab folder by identifier.
string[string] projectPrefabFiles(const ProjectComposition composition)
{
    string[string] paths;
    string[] ignored;
    readPrefabs(buildPath(composition.sourceRoot, "prefab"), paths, ignored);
    return paths;
}

/// Index of the domain row containing `index`, or `size_t.max`.
size_t compositionDomain(const ProjectComposition composition, size_t index)
{
    while (index < composition.nodes.length)
    {
        if (composition.nodes[index].kind == CompositionNodeKind.domain)
        {
            return index;
        }
        index = composition.nodes[index].parent;
    }
    return size_t.max;
}

/// Index of the entity row containing `index` (the row itself for an entity), or `size_t.max`.
size_t compositionEntity(const ProjectComposition composition, size_t index)
{
    while (index < composition.nodes.length)
    {
        CompositionNodeKind kind = composition.nodes[index].kind;
        if (kind == CompositionNodeKind.entity)
        {
            return index;
        }
        if (kind != CompositionNodeKind.component && kind != CompositionNodeKind.script)
        {
            return size_t.max;
        }
        index = composition.nodes[index].parent;
    }
    return size_t.max;
}

private void addPrefab(ref ProjectComposition composition, size_t domainIndex, string identifier,
    JSONValue* found, string path)
{
    CompositionNode prefab = {
        kind: CompositionNodeKind.prefab,
        parent: domainIndex,
        name: identifier,
        domainIdentifier: composition.nodes[domainIndex].domainIdentifier,
        prefabIdentifier: identifier,
        prefabPath: path,
        inherits: found !is null && jsonText(*found, "basePrefabIdentifier", "").length != 0,
    };
    prefab.details ~= "Identifier: " ~ identifier;
    if (found is null)
    {
        prefab.details ~= "No prefab with this identifier in the project's prefab folder.";
        composition.problems ~= "Prefab '" ~ identifier ~ "' was not found.";
        composition.nodes ~= prefab;
        return;
    }
    prefab.name = jsonText(*found, "displayName", identifier);
    string description = jsonText(*found, "description", "");
    if (description.length != 0)
    {
        prefab.details ~= description;
    }
    size_t prefabIndex = composition.nodes.length;
    composition.nodes ~= prefab;
    foreach (JSONValue entityValue; jsonObjects(*found, "entities"))
    {
        string localId = jsonText(entityValue, "localId", "root");
        CompositionNode entity = {
            kind: CompositionNodeKind.entity,
            parent: prefabIndex,
            name: jsonText(entityValue, "name", localId),
            domainIdentifier: prefab.domainIdentifier,
            prefabIdentifier: identifier,
            prefabPath: path,
            localId: localId,
            inherits: prefab.inherits,
        };
        entity.details ~= "Local identifier: " ~ localId;
        foreach (screen; jsonTexts(entityValue, "interfaces"))
            entity.details ~= "Screen: " ~ screen;
        foreach (JSONValue relationship; jsonObjects(entityValue, "relationships"))
        {
            entity.details ~= jsonText(relationship, "name", "") ~ " → " ~ jsonText(relationship, "targetLocalId", "");
            if (jsonText(relationship, "name", "") == sceneHostRelationshipName)
            {
                entity.sceneHost = jsonText(relationship, "targetLocalId", "");
            }
            else if (jsonText(relationship, "name", "") == sceneCameraRelationshipName)
            {
                entity.sceneCamera = jsonText(relationship, "targetLocalId", "");
            }
        }
        size_t entityIndex = composition.nodes.length;
        composition.nodes ~= entity;
        size_t componentIndex;
        foreach (JSONValue componentValue; jsonObjects(entityValue, "components"))
        {
            CompositionNode component = {
                kind: CompositionNodeKind.component,
                parent: entityIndex,
                name: jsonText(componentValue, "typeIdentifier", ""),
                domainIdentifier: prefab.domainIdentifier,
                prefabIdentifier: identifier,
                prefabPath: path,
                localId: localId,
                componentIndex: componentIndex++,
            };
            if (auto properties = "properties" in componentValue)
            {
                component.properties = *properties;
                if (properties.type == JSONType.object)
                {
                    foreach (key; properties.object.keys.sort)
                    {
                        component.details ~= key ~ ": " ~ propertyText(properties.object[key]);
                    }
                    if (component.name == transformComponentType)
                    {
                        CompositionNode* owner = &composition.nodes[entityIndex];
                        owner.hasTransform = true;
                        foreach (axis, key; translationKeys)
                        {
                            owner.translation[axis] = numberValue(*properties, key, 0);
                        }
                        foreach (axis, key; rotationKeys)
                        {
                            owner.rotation[axis] = numberValue(*properties, key, axis == 3 ? 1 : 0);
                        }
                        foreach (axis, key; scaleKeys)
                        {
                            owner.scale[axis] = numberValue(*properties, key, 1);
                        }
                    }
                }
            }
            if (component.name == sceneInstanceComponentType &&
                !composition.nodes[prefabIndex].scenes.canFind(entityIndex))
            {
                composition.nodes[prefabIndex].scenes ~= entityIndex;
            }
            composition.nodes ~= component;
        }
        foreach (string script; jsonTexts(entityValue, "scripts"))
        {
            CompositionNode scriptNode = {
                kind: CompositionNodeKind.script,
                parent: entityIndex,
                name: script,
                domainIdentifier: prefab.domainIdentifier,
                prefabIdentifier: identifier,
                prefabPath: path,
                localId: localId,
            };
            composition.nodes ~= scriptNode;
        }
    }
}

/// Component type of an entity's transform, which the Domain Modeler edits.
enum transformComponentType = "bluelava.scene.transform";
/// Component type of an entity that holds a scene of its own.
enum sceneInstanceComponentType = "bluelava.scene.instance";
/// Component type of an entity placed in another entity's scene.
enum sceneMountComponentType = "bluelava.scene.mount";
/// Component type of a color that one placement has instead of its shared material's.
enum sceneMaterialComponentType = "bluelava.scene.material";
/// Component type that shows its entity's scene in the game window, behind the interfaces.
enum sceneViewComponentType = "bluelava.scene.view";
private enum scenePresentationCapabilityName = "bluelava.scene.presentation";
/// Relationship from an entity placed in a scene to the entity holding that scene.
enum sceneHostRelationshipName = "bluelava.scene.host";
/// Relationship from an entity holding a scene to the entity in it whose camera the game uses.
enum sceneCameraRelationshipName = "bluelava.scene.camera";
private immutable string[3] translationKeys = ["translationX", "translationY", "translationZ"];
private immutable string[4] rotationKeys = ["rotationX", "rotationY", "rotationZ", "rotationW"];
private immutable string[3] scaleKeys = ["scaleX", "scaleY", "scaleZ"];

/// A change to one entity of a prefab. Only the parts marked present are written.
struct EntityEdit
{
    bool rename;
    string name;
    bool transform;
    double[3] translation = [0, 0, 0];
    double[4] rotation = [0, 0, 0, 1];
    double[3] scale = [1, 1, 1];
}

/// Writes `edit` to the entity with `localId` in the prefab file at `prefabPath`. A transform edit
/// updates the entity's transform component, or adds one with gameplay authority.
bool writeEntityEdit(string prefabPath, string localId, const EntityEdit edit, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entity = findEntity(prefab, localId);
    if (entity is null)
    {
        error = "No entity '" ~ localId ~ "' in " ~ prefabPath ~ ".";
        return false;
    }
    if (edit.rename)
    {
        (*entity)["name"] = JSONValue(edit.name);
    }
    if (edit.transform)
    {
        JSONValue* properties = transformProperties(*entity);
        foreach (axis, key; translationKeys)
        {
            setNumber(*properties, key, edit.translation[axis], 0);
        }
        foreach (axis, key; rotationKeys)
        {
            setNumber(*properties, key, edit.rotation[axis], axis == 3 ? 1 : 0);
        }
        foreach (axis, key; scaleKeys)
        {
            setNumber(*properties, key, edit.scale[axis], 1);
        }
    }
    return writeOrderedPrefab(prefabPath, prefab, error);
}

/// How the Property Inspector edits one component property.
enum PropertyEditor
{
    /// `true` or `false`: a checkbox.
    checkbox,
    /// A number: a numeric field.
    number,
    /// A string, such as a resource path: a text field.
    text,
    /// An array of two to four numbers, such as a vector or a color: one field for each.
    vector,
    /// Anything else, such as an object or a longer list: its JSON in one text field.
    json,
    /// A string chosen from a list, such as a project's sound: a dropdown.
    choice,
}

/// The editor for a property holding `value`.
PropertyEditor propertyEditor(const JSONValue value)
{
    switch (value.type)
    {
        case JSONType.true_:
        case JSONType.false_:
            return PropertyEditor.checkbox;
        case JSONType.integer:
        case JSONType.uinteger:
        case JSONType.float_:
            return PropertyEditor.number;
        case JSONType.string:
            return PropertyEditor.text;
        case JSONType.array:
            if (value.array.length < 2 || value.array.length > 4)
            {
                return PropertyEditor.json;
            }
            foreach (element; value.array)
            {
                if (element.type != JSONType.integer && element.type != JSONType.uinteger &&
                    element.type != JSONType.float_)
                {
                    return PropertyEditor.json;
                }
            }
            return PropertyEditor.vector;
        default:
            return PropertyEditor.json;
    }
}

/// A number as a property value: whole numbers stay integers, like the project's files write them.
JSONValue propertyNumber(double value)
{
    import std.math : rint;

    return value == rint(value) && value > -1e15 && value < 1e15 ? JSONValue(cast(long) value) : JSONValue(value);
}

/// Sets property `key` of component `componentIndex` of the entity with `localId` in the prefab at
/// `prefabPath` to `value`, keeping every other member and its place.
bool writeComponentProperty(string prefabPath, string localId, size_t componentIndex, string key,
    JSONValue value, out string error)
{
    return writeComponentProperties(prefabPath, localId, componentIndex, [key], [value], error);
}

/// Update related fields together so a mount never references a clip from another scene.
bool writeComponentProperties(string prefabPath, string localId, size_t componentIndex,
    string[] keys, JSONValue[] values, out string error, bool replaceAll = false)
{
    assert(keys.length == values.length);
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entity = findEntity(prefab, localId);
    JSONValue* components = entity is null ? null : member(*entity, "components");
    if (components is null || components.type != JSONType.array)
    {
        error = "No entity '" ~ localId ~ "' with components in " ~ prefabPath ~ ".";
        return false;
    }
    // Indexes count component objects only, as the composition reads them.
    size_t seen;
    foreach (ref JSONValue component; components.array)
    {
        if (component.type != JSONType.object)
        {
            continue;
        }
        if (seen++ != componentIndex)
        {
            continue;
        }
        JSONValue* properties = member(component, "properties");
        if (replaceAll)
        {
            auto replacement = parseJSON("{}", JSONOptions.preserveObjectOrder);
            foreach (i, key; keys) setMember(replacement, key, values[i]);
            setMember(component, "properties", replacement);
            return writeOrderedPrefab(prefabPath, prefab, error);
        }
        if (properties is null || properties.type != JSONType.object)
        {
            setMember(component, "properties", parseJSON("{}", JSONOptions.preserveObjectOrder));
            properties = member(component, "properties");
        }
        foreach (i, key; keys)
            setMember(*properties, key, values[i]);
        return writeOrderedPrefab(prefabPath, prefab, error);
    }
    error = "The entity '" ~ localId ~ "' has no component " ~ (componentIndex + 1).to!string ~ ".";
    return false;
}

/// One property the Property Inspector edits: its key in the file, the name shown for it (null
/// for a name made from the key), its value and its editor.
struct ComponentProperty
{
    string key;
    string label;
    JSONValue value;
    PropertyEditor kind;
}

/// The type of the component that plays a sound.
enum string audioSourceComponentType = componentIdentifierOf!SoundSourceComponent;
private immutable string[3] baseColorKeys = ["baseColorRed", "baseColorGreen", "baseColorBlue"];
/// Rigid body, collider, material and constraint components the Domain Modeler authors.
enum string physicsBodyComponentType = componentIdentifierOf!RigidBodyComponent;
enum string physicsColliderComponentType = componentIdentifierOf!ColliderComponent;
enum string physicsMaterialComponentType = "bluelava.physics.material";
enum string physicsConstraintComponentType = "bluelava.physics.constraint";
enum string physicsCapabilityName = physicsCapability;
enum string gameplayTransformAuthority = "gameplay";
enum string physicsTransformAuthority = "physics";

enum effectsType = "bluelava.scene.effects";
enum lightType = "bluelava.scene.light";

string[] appearanceChoices(string key)
{
    switch (key)
    {
        case "fogMode": return ["inherit", "off", "linear", "exponential"];
        case "toneMap": return ["none", "reinhard", "aces"];
        case "lightType": return ["point", "directional", "spot", "ambient", "area"];
        case "areaShape": return ["rectangle", "disk", "sphere"];
        default: return null;
    }
}

// Use the runtime's field types and initial values even for properties absent from the prefab.
private ComponentProperty[] appearanceFields(T)(JSONValue[string] saved)
{
    import std.ascii : isUpper, toLower, toUpper;
    ComponentProperty[] result;
    T defaults;
    static foreach (i; 0 .. T.tupleof.length)
    {{
        enum key = __traits(identifier, T.tupleof[i]);
        string label;
        foreach (j, c; key)
        {
            if (j && isUpper(c)) label ~= " ";
            label ~= j ? toLower(c) : toUpper(c);
        }
        if (key == "innerCone" || key == "outerCone") label ~= " (rad)";
        auto initial = JSONValue(defaults.tupleof[i]);
        auto kind = appearanceChoices(key).length ? PropertyEditor.choice : propertyEditor(initial);
        result ~= ComponentProperty(key, label, saved.get(key, initial), kind);
    }}
    return result;
}

private string checkAppearance(T)(JSONValue properties)
{
    T component;
    static foreach (i; 0 .. T.tupleof.length)
    {{
        enum key = __traits(identifier, T.tupleof[i]);
        if (auto value = key in properties)
        {
            static if (is(typeof(component.tupleof[i]) == bool)) component.tupleof[i] = value.boolean;
            else static if (is(typeof(component.tupleof[i]) == string)) component.tupleof[i] = value.str;
            else static if (is(typeof(component.tupleof[i]) == uint))
            {
                auto number = value.get!double;
                if (!(number >= 0 && number <= uint.max) || cast(uint) number != number)
                    return key ~ " must be a nonnegative whole number.";
                component.tupleof[i] = cast(uint) number;
            }
            else component.tupleof[i] = cast(float) value.get!double;
        }
    }}
    return component.problem();
}

string appearanceProblem(string type, JSONValue properties)
{
    import bluelava.modules.scene.entity_api : SceneEffectsComponent, SceneLightComponent;
    try
    {
        return type == effectsType ? checkAppearance!SceneEffectsComponent(properties) :
            checkAppearance!SceneLightComponent(properties);
    }
    catch (Exception ex) { return ex.msg; }
}

/// The properties of a component of type `typeIdentifier` holding `properties`: the saved ones
/// sorted by name, or for an audio source every setting it has, with the runtime's default for
/// each one that is not saved. `placed` is whether the audio source's entity shows a scene, which
/// a spatial sound follows.
ComponentProperty[] componentProperties(string typeIdentifier, JSONValue properties, bool placed)
{
    ComponentProperty[] result;
    JSONValue[string] saved;
    if (properties.type == JSONType.object)
    {
        saved = properties.object;
    }
    import bluelava.modules.scene.entity_api : SceneEffectsComponent, SceneLightComponent;
    if (typeIdentifier == effectsType) return appearanceFields!SceneEffectsComponent(saved);
    if (typeIdentifier == lightType) return appearanceFields!SceneLightComponent(saved);
    if (typeIdentifier == audioSourceComponentType)
    {
        void setting(T)(string key, string label, T initial)
        {
            JSONValue value;
            static if (is(T : double) && !is(T == bool))
            {
                value = propertyNumber(initial);
            }
            else
            {
                value = JSONValue(initial);
            }
            if (auto found = key in saved)
            {
                value = *found;
            }
            PropertyEditor kind = propertyEditor(value);
            result ~= ComponentProperty(key, label, value,
                key == "resource" && kind == PropertyEditor.text ? PropertyEditor.choice : kind);
        }
        string place = placed ? "Offset " : "Position ";
        SoundSourceComponent source;
        setting("resource", "Sound", source.resource);
        setting("gain", "Volume", source.gain);
        setting("looping", "Loop", source.looping);
        setting("autoplay", "Autoplay", source.autoplay);
        setting("spatial", "Spatial (3D)", source.spatial);
        setting("x", place ~ "X (spatial)", source.x);
        setting("y", place ~ "Y (spatial)", source.y);
        setting("z", place ~ "Z (spatial)", source.z);
        setting("group", "Volume group", source.group);
        setting("pitch", "Pitch", source.pitch);
        setting("streaming", "Stream from disk", source.streaming);
    }
    else if (typeIdentifier == physicsBodyComponentType || typeIdentifier == physicsColliderComponentType)
    {
        void setting(T)(string key, string label, T initial)
        {
            JSONValue value;
            static if (is(T : double) && !is(T == bool))
            {
                value = propertyNumber(initial);
            }
            else static if (is(T == PhysicsMotion) || is(T == PhysicsShape))
            {
                value = JSONValue(cast(long) initial);
            }
            else
            {
                value = JSONValue(initial);
            }
            if (auto found = key in saved)
            {
                value = *found;
            }
            result ~= ComponentProperty(key, label, value, propertyEditor(value));
        }
        if (typeIdentifier == physicsBodyComponentType)
        {
            RigidBodyComponent body;
            setting("motion", "Motion (0 static, 1 dynamic, 2 kinematic)", body.motion);
            setting("mass", "Mass", body.mass);
            setting("x", "Body X", body.x);
            setting("y", "Body Y", body.y);
            setting("z", "Body Z", body.z);
            setting("rotationX", "Body rotation X", body.rotationX);
            setting("rotationY", "Body rotation Y", body.rotationY);
            setting("rotationZ", "Body rotation Z", body.rotationZ);
            setting("rotationW", "Body rotation W", body.rotationW);
            setting("velocityX", "Velocity X", body.velocityX);
            setting("velocityY", "Velocity Y", body.velocityY);
            setting("velocityZ", "Velocity Z", body.velocityZ);
            setting("continuous", "Continuous collision", body.continuous);
            setting("allowSleep", "Allow sleep", body.allowSleep);
        }
        else
        {
            ColliderComponent collider;
            setting("shape", "Shape (0 sphere, 1 circle, 2 box, 3 capsule, 4 plane)", collider.shape);
            setting("radius", "Radius", collider.radius);
            setting("halfX", "Half X", collider.halfX);
            setting("halfY", "Half Y", collider.halfY);
            setting("halfZ", "Half Z", collider.halfZ);
            setting("x", "Offset X", collider.x);
            setting("y", "Offset Y", collider.y);
            setting("z", "Offset Z", collider.z);
            setting("normalX", "Plane normal X", collider.normalX);
            setting("normalY", "Plane normal Y", collider.normalY);
            setting("normalZ", "Plane normal Z", collider.normalZ);
            setting("planeOffset", "Plane offset", collider.planeOffset);
            setting("trigger", "Trigger", collider.trigger);
        }
    }
    else if (typeIdentifier == sceneMaterialComponentType)
    {
        foreach (index, key; baseColorKeys)
        {
            JSONValue value = saved.get(key, propertyNumber(1));
            result ~= ComponentProperty(key, ["Red", "Green", "Blue"][index] ~ " (0 to 1, this object only)", value,
                propertyEditor(value));
        }
    }
    if (typeIdentifier == sceneMountComponentType)
    {
        foreach (i, key; ["skinNode", "skeletonRoot", "morphWeights", "lodMeshes", "lodThresholds"])
        {
            auto label = ["Skin mesh node", "Skeleton root", "Morphs (Smile=1, Blink=0)",
                "LOD meshes (near, far)", "LOD distances (10, 30)"][i];
            result ~= ComponentProperty(key, label, saved.get(key, JSONValue("")), PropertyEditor.text);
        }
    }
    foreach (key; saved.keys.sort)
    {
        if (!result.canFind!(property => property.key == key))
        {
            result ~= ComponentProperty(key, null, saved[key], propertyEditor(saved[key]));
        }
    }
    return result;
}

/// The color, as `#RRGGBB`, that a material component holding `properties` gives its entity.
string baseColorText(JSONValue properties)
{
    import std.algorithm.comparison : clamp;
    import std.format : format;
    import std.math : round;

    string text = "#";
    foreach (key; baseColorKeys)
    {
        double channel = properties.type == JSONType.object ? numberValue(properties, key, 1) : 1;
        text ~= format!"%02X"(cast(uint) round(clamp(channel, 0.0, 1.0) * 255));
    }
    return text;
}

/// Gives the entity with `localId` in the prefab at `prefabPath` a color of its own, in the component at
/// `componentIndex` or, for `size_t.max`, a new one. Channels are sRGB, from 0 to 1.
bool writeBaseColor(string prefabPath, string localId, size_t componentIndex, float[3] color, out string error)
{
    import std.math : rint;

    JSONValue[] channels;
    foreach (channel; color)
    {
        channels ~= propertyNumber(rint(channel * 10_000.0) / 10_000);
    }
    if (componentIndex != size_t.max)
    {
        return writeComponentProperties(prefabPath, localId, componentIndex, baseColorKeys.dup, channels, error);
    }
    JSONValue component = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(component, "typeIdentifier", JSONValue(sceneMaterialComponentType));
    JSONValue properties = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    foreach (index, key; baseColorKeys)
    {
        setMember(properties, key, channels[index]);
    }
    setMember(component, "properties", properties);
    return appendComponent(prefabPath, localId, component, componentIndex, error);
}

/// Why `value` cannot be setting `key` of an audio source, or null. The Player stops at a sound
/// it cannot create.
string audioSourceProblem(string key, const JSONValue value)
{
    import std.math : isFinite;

    double number = value.type == JSONType.float_ ? value.floating :
        value.type == JSONType.integer ? value.integer : 0;
    if (!isFinite(number))
    {
        return "must be a finite number";
    }
    switch (key)
    {
        case "gain":
            return number < 0 ? "must be 0 or more" : null;
        case "pitch":
            return number <= 0 || number > maximumPitch ? "must be more than 0 and at most 4" : null;
        case "group":
            return value.type == JSONType.string && value.str.strip.length == 0 ? "needs a name" : null;
        default:
            return null;
    }
}

/// The highest pitch Sulfur's mixer plays.
private enum double maximumPitch = 4;

/// A new component that plays a sound at `position`, with no sound chosen yet.
JSONValue newAudioSource(double[3] position)
{
    JSONValue component = newComponent(audioSourceComponentType, "resource", "");
    foreach (axis, key; ["x", "y", "z"])
    {
        setNumber(*member(component, "properties"), key, position[axis], 0);
    }
    return component;
}

/// A rigid body of `motion` whose pose matches the entity transform.
JSONValue newRigidBody(PhysicsMotion motion, double[3] position, double[4] rotation = [0, 0, 0, 1])
{
    JSONValue component = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(component, "typeIdentifier", JSONValue(physicsBodyComponentType));
    JSONValue properties = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(properties, "motion", JSONValue(cast(long) motion));
    setMember(properties, "mass", JSONValue(1));
    foreach (axis, key; ["x", "y", "z"])
    {
        setNumber(properties, key, position[axis], 0);
    }
    foreach (axis, key; ["rotationX", "rotationY", "rotationZ", "rotationW"])
    {
        setNumber(properties, key, rotation[axis], axis == 3 ? 1 : 0);
    }
    setMember(properties, "allowSleep", JSONValue(true));
    setMember(component, "properties", properties);
    return component;
}

/// A collider with the saved shape, size and offset.
JSONValue newCollider(const ColliderComponent collider)
{
    JSONValue component = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(component, "typeIdentifier", JSONValue(physicsColliderComponentType));
    JSONValue properties = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(properties, "shape", JSONValue(cast(long) collider.shape));
    setNumber(properties, "radius", collider.radius, 0.5);
    setNumber(properties, "halfX", collider.halfX, 0.5);
    setNumber(properties, "halfY", collider.halfY, 0.5);
    setNumber(properties, "halfZ", collider.halfZ, 0.5);
    setNumber(properties, "x", collider.x, 0);
    setNumber(properties, "y", collider.y, 0);
    setNumber(properties, "z", collider.z, 0);
    setNumber(properties, "normalX", collider.normalX, 0);
    setNumber(properties, "normalY", collider.normalY, 1);
    setNumber(properties, "normalZ", collider.normalZ, 0);
    setNumber(properties, "planeOffset", collider.planeOffset, 0);
    if (collider.resource.length != 0)
    {
        setMember(properties, "resource", JSONValue(collider.resource));
    }
    setMember(component, "properties", properties);
    return component;
}

/// Reads a collider from saved properties, filling the runtime defaults.
ColliderComponent colliderFromProperties(JSONValue properties)
{
    ColliderComponent collider;
    if (properties.type != JSONType.object)
    {
        return collider;
    }
    collider.shape = cast(PhysicsShape) cast(int) numberValue(properties, "shape", 0);
    collider.radius = numberValue(properties, "radius", 0.5);
    collider.halfX = numberValue(properties, "halfX", 0.5);
    collider.halfY = numberValue(properties, "halfY", 0.5);
    collider.halfZ = numberValue(properties, "halfZ", 0.5);
    collider.x = numberValue(properties, "x", 0);
    collider.y = numberValue(properties, "y", 0);
    collider.z = numberValue(properties, "z", 0);
    collider.normalX = numberValue(properties, "normalX", 0);
    collider.normalY = numberValue(properties, "normalY", 1);
    collider.normalZ = numberValue(properties, "normalZ", 0);
    collider.planeOffset = numberValue(properties, "planeOffset", 0);
    return collider;
}

/// A collider that matches the entity's mounted shape or name, sized by its scale.
ColliderComponent compatibleCollider(const ProjectComposition composition, size_t entity)
{
    ColliderComponent collider;
    if (entity >= composition.nodes.length)
    {
        return collider;
    }
    const CompositionNode node = composition.nodes[entity];
    string hint = node.name;
    foreach (child; composition.nodes)
    {
        if (child.kind == CompositionNodeKind.component && child.parent == entity &&
            child.name == sceneMountComponentType)
        {
            auto scene = child.properties.type == JSONType.object ? "scene" in child.properties : null;
            if (scene !is null && scene.type == JSONType.string)
            {
                hint ~= " " ~ scene.str;
            }
        }
    }
    hint = hint.toLower;
    if (hint.canFind("sphere"))
    {
        collider.shape = PhysicsShape.sphere;
        collider.radius = 0.5;
    }
    else if (hint.canFind("cylinder") || hint.canFind("capsule"))
    {
        collider.shape = PhysicsShape.capsule;
        collider.radius = 0.5;
        collider.halfY = 0.5;
    }
    else if (hint.canFind("plane") || hint.canFind("floor"))
    {
        collider.shape = PhysicsShape.box;
        collider.halfX = hint.canFind("floor") ? 5 : 0.5;
        collider.halfY = 0.05;
        collider.halfZ = hint.canFind("floor") ? 5 : 0.5;
        collider.y = -0.05;
    }
    else if (hint.canFind("quad") || hint.canFind("2d"))
    {
        collider.shape = PhysicsShape.box;
        collider.halfX = 0.5;
        collider.halfY = 0.5;
        collider.halfZ = 0.05;
    }
    else
    {
        collider.shape = PhysicsShape.box;
        collider.halfX = 0.5;
        collider.halfY = 0.5;
        collider.halfZ = 0.5;
    }
    return collider;
}

/// Enables `bluelava.physics` in the manifest.
bool enableManifestPhysics(string manifestPath, out string error)
{
    return ensureManifestCapability(manifestPath, physicsCapabilityName, error);
}

/// Writes the transform authority of the entity with `localId`.
bool writeTransformAuthority(string prefabPath, string localId, string authority, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entity = findEntity(prefab, localId);
    if (entity is null)
    {
        error = "No entity '" ~ localId ~ "' in " ~ prefabPath ~ ".";
        return false;
    }
    JSONValue* properties = transformProperties(*entity);
    if (properties is null)
    {
        error = "The entity '" ~ localId ~ "' has no transform.";
        return false;
    }
    setMember(*properties, "authority", JSONValue(authority));
    return writeOrderedPrefab(prefabPath, prefab, error);
}

/// Copies the entity transform onto its rigid body pose, so Player starts from the authored place.
bool syncBodyPose(string prefabPath, string localId, double[3] translation, double[4] rotation, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entity = findEntity(prefab, localId);
    JSONValue* components = entity is null ? null : member(*entity, "components");
    if (components is null || components.type != JSONType.array)
    {
        return true;
    }
    bool found;
    foreach (ref JSONValue component; components.array)
    {
        if (component.type != JSONType.object ||
            jsonText(component, "typeIdentifier", "") != physicsBodyComponentType)
        {
            continue;
        }
        JSONValue* properties = member(component, "properties");
        if (properties is null || properties.type != JSONType.object)
        {
            setMember(component, "properties", JSONValue(string[string].init));
            properties = member(component, "properties");
        }
        foreach (axis, key; ["x", "y", "z"])
        {
            setNumber(*properties, key, translation[axis], 0);
        }
        foreach (axis, key; ["rotationX", "rotationY", "rotationZ", "rotationW"])
        {
            setNumber(*properties, key, rotation[axis], axis == 3 ? 1 : 0);
        }
        found = true;
        break;
    }
    return !found || writeOrderedPrefab(prefabPath, prefab, error);
}

/// Why a collider cannot run, or null.
string physicsColliderProblem(const ColliderComponent collider)
{
    import std.math : isFinite;

    bool finite(double value)
    {
        return isFinite(value);
    }
    if (!finite(collider.radius) || !finite(collider.halfX) || !finite(collider.halfY) ||
        !finite(collider.halfZ) || !finite(collider.x) || !finite(collider.y) || !finite(collider.z))
    {
        return "has a size or offset that is not a finite number";
    }
    final switch (collider.shape)
    {
        case PhysicsShape.sphere, PhysicsShape.circle:
            return collider.radius <= 0 ? "needs a radius greater than 0" : null;
        case PhysicsShape.box:
            return collider.halfX <= 0 || collider.halfY <= 0 || collider.halfZ <= 0 ?
                "needs half extents greater than 0" : null;
        case PhysicsShape.capsule:
            return collider.radius <= 0 || collider.halfY <= 0 ?
                "needs a radius and half length greater than 0" : null;
        case PhysicsShape.plane:
            return null;
        case PhysicsShape.convexHull, PhysicsShape.triangleMesh:
            return "needs a collision resource";
    }
}

/// Invalid physics combinations in `composition`, named so they can be shown before running.
string[] physicsProblems(const ProjectComposition composition)
{
    string[] problems;
    JSONValue manifest;
    string error;
    bool hasPhysics;
    if (composition.manifestPath.length != 0 && readJsonObject(composition.manifestPath, manifest, error))
    {
        hasPhysics = jsonTexts(manifest, "requiredCapabilities").canFind(physicsCapabilityName) ||
            jsonTexts(manifest, "optionalCapabilities").canFind(physicsCapabilityName);
    }
    bool anyPhysics;
    foreach (index, node; composition.nodes)
    {
        if (node.kind != CompositionNodeKind.entity)
        {
            continue;
        }
        size_t body, collider, transform;
        bool hasBody = entityComponent(composition, index, physicsBodyComponentType, body);
        bool hasCollider = entityComponent(composition, index, physicsColliderComponentType, collider);
        bool hasTransform = entityComponent(composition, index, transformComponentType, transform);
        if (!hasBody && !hasCollider)
        {
            continue;
        }
        anyPhysics = true;
        if (hasBody && !hasCollider)
        {
            string authored;
            auto properties = composition.nodes[body].properties;
            auto authoredBody = properties.type == JSONType.object ? "authoredBody" in properties : null;
            if (authoredBody !is null && authoredBody.type == JSONType.string)
            {
                authored = authoredBody.str;
            }
            if (authored.length == 0)
            {
                problems ~= node.name ~ " has a physics body without a collider.";
            }
        }
        if (hasCollider && !hasBody)
        {
            problems ~= node.name ~ " has a collider without a physics body.";
        }
        if (hasCollider)
        {
            string reason = physicsColliderProblem(colliderFromProperties(composition.nodes[collider].properties));
            auto resource = composition.nodes[collider].properties.type == JSONType.object ?
                "resource" in composition.nodes[collider].properties : null;
            if (reason == "needs a collision resource" && resource !is null &&
                resource.type == JSONType.string && resource.str.length != 0)
            {
                reason = null;
            }
            if (reason.length != 0)
            {
                problems ~= node.name ~ " collider " ~ reason ~ ".";
            }
        }
        if (hasBody)
        {
            long motion = 1;
            auto properties = composition.nodes[body].properties;
            if (properties.type == JSONType.object)
            {
                motion = cast(long) numberValue(properties, "motion", 1);
            }
            // Without a transform the body only has its own pose, which scripts read. Nothing competes to move it.
            if (hasTransform)
            {
                string authority = gameplayTransformAuthority;
                auto saved = composition.nodes[transform].properties;
                auto value = saved.type == JSONType.object ? "authority" in saved : null;
                if (value !is null && value.type == JSONType.string)
                {
                    authority = value.str;
                }
                if (motion == cast(long) PhysicsMotion.dynamicBody && authority != physicsTransformAuthority)
                {
                    problems ~= node.name ~ " is a dynamic body, so its transform authority must be physics.";
                }
                if (motion == cast(long) PhysicsMotion.staticBody && authority == physicsTransformAuthority)
                {
                    problems ~= node.name ~
                        " is a static body with physics authority; keep gameplay authority so the Domain Modeler can still move it.";
                }
            }
        }
    }
    if (anyPhysics && !hasPhysics)
    {
        problems ~= "The project uses physics components, so manifest.json must list bluelava.physics.";
    }
    return problems;
}

/// Audition the selected entity's source without starting its gameplay components.
PreviewAudio entityAudio(ProjectComposition composition, size_t entity)
{
    size_t index;
    PreviewAudio result;
    if (!entityComponent(composition, entity, audioSourceComponentType, index))
        return result;
    auto properties = composition.nodes[index].properties;
    if (properties.type != JSONType.object)
        return result;
    if (auto resource = "resource" in properties)
        if (resource.type == JSONType.string)
            result.resource = resource.str;
    result.gain = cast(float) numberValue(properties, "gain", 1);
    result.pitch = cast(float) numberValue(properties, "pitch", 1);
    if (auto looping = "looping" in properties)
        result.looping = looping.type == JSONType.true_;
    return result;
}

/// Appends `component` to the entity with `localId` in the prefab at `prefabPath`. `index` is its
/// place among the entity's components.
bool appendComponent(string prefabPath, string localId, JSONValue component, out size_t index, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entity = findEntity(prefab, localId);
    if (entity is null)
    {
        error = "No entity '" ~ localId ~ "' in " ~ prefabPath ~ ".";
        return false;
    }
    JSONValue* components = member(*entity, "components");
    if (components is null || components.type != JSONType.array)
    {
        setMember(*entity, "components", JSONValue(JSONValue[].init));
        components = member(*entity, "components");
    }
    index = components.array.count!(existing => existing.type == JSONType.object);
    components.array ~= component;
    return writeOrderedPrefab(prefabPath, prefab, error);
}

/// Removes component `componentIndex` of the entity with `localId` from the prefab at `prefabPath`.
bool removeComponent(string prefabPath, string localId, size_t componentIndex, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entity = findEntity(prefab, localId);
    JSONValue* components = entity is null ? null : member(*entity, "components");
    if (components !is null && components.type == JSONType.array)
    {
        size_t seen;
        foreach (index, component; components.array)
        {
            if (component.type == JSONType.object && seen++ == componentIndex)
            {
                components.array = components.array[0 .. index] ~ components.array[index + 1 .. $];
                return writeOrderedPrefab(prefabPath, prefab, error);
            }
        }
    }
    error = "The entity '" ~ localId ~ "' has no component " ~ (componentIndex + 1).to!string ~ ".";
    return false;
}

/// Appends `entity` (a prefab entity object) to the prefab at `prefabPath`, giving it a local
/// identifier unused in that prefab, based on `localIdBase`.
bool appendEntity(string prefabPath, JSONValue entity, string localIdBase, out string localId, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    localId = unusedLocalId(prefab, localIdBase);
    setMember(entity, "localId", JSONValue(localId));
    JSONValue* entities = member(prefab, "entities");
    if (entities is null || entities.type != JSONType.array)
    {
        setMember(prefab, "entities", JSONValue(JSONValue[].init));
        entities = member(prefab, "entities");
    }
    entities.array ~= entity;
    return writeOrderedPrefab(prefabPath, prefab, error);
}

/// Copies the entity with `localId` in the prefab at `prefabPath` as a new entity after it, named
/// with " copy", keeping its components, scripts and relationships. The camera of a copied scene stays
/// in the original one, so the copy names none.
bool duplicateEntity(string prefabPath, string localId, out string copyLocalId, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entities = member(prefab, "entities");
    if (entities is null || entities.type != JSONType.array)
    {
        error = "No entities in " ~ prefabPath ~ ".";
        return false;
    }
    foreach (index, ref JSONValue entity; entities.array)
    {
        if (entity.type == JSONType.object && jsonText(entity, "localId", "root") == localId)
        {
            JSONValue copy = parseJSON(entity.toString(), JSONOptions.preserveObjectOrder);
            copyLocalId = unusedLocalId(prefab, localId);
            setMember(copy, "localId", JSONValue(copyLocalId));
            setMember(copy, "name", JSONValue(jsonText(entity, "name", localId) ~ " copy"));
            if (jsonObjects(copy, "relationships").canFind!(relationship =>
                jsonText(relationship, "name", "") == sceneCameraRelationshipName))
            {
                setSceneCamera(copy, null);
            }
            entities.array = entities.array[0 .. index + 1] ~ copy ~ entities.array[index + 1 .. $];
            return writeOrderedPrefab(prefabPath, prefab, error);
        }
    }
    error = "No entity '" ~ localId ~ "' in " ~ prefabPath ~ ".";
    return false;
}

/// Prefab-local links are scoped to an instance, even when two instances share a file.
struct EntityClipboard
{
    struct Entry
    {
        size_t instanceRow;
        string path;
        string text;
    }
    Entry[] entries;

    static EntityClipboard capture(const ProjectComposition project, size_t[] rows, out string error)
    {
        EntityClipboard clip;
        bool[string][size_t] selected;
        foreach (row; rows)
        {
            if (row >= project.nodes.length || project.nodes[row].kind != CompositionNodeKind.entity)
                continue;
            const node = project.nodes[row];
            selected[node.parent][node.localId] = true;
        }
        // Scene hosts own their placed entities. Other relationships are links, not ownership.
        bool changed;
        do
        {
            changed = false;
            foreach (ref node; project.nodes)
                if (node.kind == CompositionNodeKind.entity && node.sceneHost.length &&
                    node.parent in selected && node.sceneHost in selected[node.parent] &&
                    !(node.localId in selected[node.parent]))
                {
                    selected[node.parent][node.localId] = true;
                    changed = true;
                }
        } while (changed);
        JSONValue[size_t] prefabs;
        foreach (ref node; project.nodes)
        {
            if (node.kind != CompositionNodeKind.entity || !(node.parent in selected) ||
                !(node.localId in selected[node.parent])) continue;
            if (!(node.parent in prefabs))
            {
                JSONValue prefab;
                if (!readOrderedPrefab(node.prefabPath, prefab, error)) return EntityClipboard.init;
                prefabs[node.parent] = prefab;
            }
            auto entity = findEntity(prefabs[node.parent], node.localId);
            if (entity is null)
            {
                error = "Cannot find " ~ node.localId;
                return EntityClipboard.init;
            }
            clip.entries ~= Entry(node.parent, node.prefabPath, compactJson(*entity));
        }
        if (!clip.entries.length) error = "Select entities to copy.";
        return clip;
    }

    bool paste(string path, string host, out string first, out string error)
    {
        import bluelava.designer.json_text : reserveCopyId;
        JSONValue prefab;
        if (!readOrderedPrefab(path, prefab, error)) return false;
        auto entities = member(prefab, "entities");
        if (!entries.length || entities is null || entities.type != JSONType.array ||
            (host.length && findEntity(prefab, host) is null))
        {
            error = "Choose a prefab with a valid destination.";
            return false;
        }
        bool[string] used;
        foreach (entity; entities.array) used[jsonText(entity, "localId", "root")] = true;
        string[string][size_t] ids;
        JSONValue[] copies;
        foreach (entry; entries)
        {
            auto copy = parseJSON(entry.text, JSONOptions.preserveObjectOrder);
            string old = jsonText(copy, "localId", "root");
            string fresh = reserveCopyId(old, used);
            if (!first.length) first = fresh;
            ids[entry.instanceRow][old] = fresh;
            setMember(copy, "localId", JSONValue(fresh));
            setMember(copy, "name", JSONValue(jsonText(copy, "name", old) ~ " copy"));
            copies ~= copy;
        }
        string warnings;
        foreach (i, ref copy; copies)
        {
            bool hasHost, changedHost;
            JSONValue[] resolved;
            foreach (link; jsonObjects(copy, "relationships"))
            {
                bool placement = jsonText(link, "name", "") == sceneHostRelationshipName;
                hasHost |= placement;
                string target = jsonText(link, "targetLocalId", "");
                if (target.length)
                {
                    if (auto mapped = target in ids[entries[i].instanceRow])
                        setMember(link, "targetLocalId", JSONValue(*mapped));
                    else if (placement && host.length)
                    {
                        changedHost = entries[i].path != path || target != host;
                        setMember(link, "targetLocalId", JSONValue(host));
                    }
                    else if (entries[i].path != path || findEntity(prefab, target) is null)
                    {
                        if (placement)
                        {
                            error = "Choose a scene for the unresolved host '" ~ target ~ "'.";
                            return false;
                        }
                        warnings ~= "Skipped unresolved entity link '" ~ target ~ "'. ";
                        continue;
                    }
                }
                resolved ~= link;
            }
            foreach (component; jsonObjects(copy, "components"))
            {
                if (jsonText(component, "typeIdentifier", "") != sceneMountComponentType) continue;
                if (!hasHost)
                {
                    if (!host.length)
                    {
                        error = "Select a scene to receive the mounted entity.";
                        return false;
                    }
                    auto link = parseJSON("{}", JSONOptions.preserveObjectOrder);
                    setMember(link, "name", JSONValue(sceneHostRelationshipName));
                    setMember(link, "targetLocalId", JSONValue(host));
                    resolved ~= link;
                    changedHost = true;
                }
                auto properties = member(component, "properties");
                if (changedHost && properties !is null)
                {
                    string parent = jsonText(*properties, "parent", "");
                    if (parent.length)
                    {
                        removeMember(*properties, "parent");
                        warnings ~= "Placed at scene root because node '" ~ parent ~ "' belongs to another scene. ";
                    }
                }
            }
            if (resolved.length || member(copy, "relationships") !is null)
                setMember(copy, "relationships", JSONValue(resolved));
        }
        entities.array = entities.array ~ copies;
        if (!writeOrderedPrefab(path, prefab, error)) return false;
        error = warnings;
        return true;
    }
}

/// Removes the entity with `localId` from the prefab at `prefabPath`, and the relationships other
/// entities of the prefab have to it.
bool removeEntity(string prefabPath, string localId, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entities = member(prefab, "entities");
    if (entities is null || entities.type != JSONType.array)
    {
        error = "No entities in " ~ prefabPath ~ ".";
        return false;
    }
    JSONValue[] kept;
    bool removed;
    foreach (JSONValue entity; entities.array)
    {
        if (entity.type == JSONType.object && jsonText(entity, "localId", "root") == localId)
        {
            removed = true;
            continue;
        }
        if (auto relationships = member(entity, "relationships"))
        {
            if (relationships.type == JSONType.array)
            {
                JSONValue[] remaining;
                foreach (JSONValue relationship; relationships.array)
                {
                    if (relationship.type != JSONType.object ||
                        jsonText(relationship, "targetLocalId", "") != localId)
                    {
                        remaining ~= relationship;
                    }
                }
                relationships.array = remaining;
            }
        }
        kept ~= entity;
    }
    if (!removed)
    {
        error = "No entity '" ~ localId ~ "' in " ~ prefabPath ~ ".";
        return false;
    }
    entities.array = kept;
    return writeOrderedPrefab(prefabPath, prefab, error);
}

/// Converts a display name into a lowercase identifier suitable for domains and prefabs.
string slugIdentifier(string name, string fallback)
{
    string result;
    bool pendingDash;
    foreach (char ch; name.strip.toLower)
    {
        if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_')
        {
            if (pendingDash && result.length != 0)
            {
                result ~= '-';
            }
            pendingDash = false;
            result ~= ch;
        }
        else if (ch == '-' || ch == ' ')
        {
            pendingDash = true;
        }
    }
    return result.length != 0 ? result : fallback;
}

/// Registers a new domain in `manifest.json` `startupDomains` and `session.gameplayDomains` or
/// `session.menuDomains`, preserving all unrelated manifest settings and formatting.
bool appendStartupDomain(string manifestPath, string identifier, string name, bool gameplay,
    out string error)
{
    import bluelava.core.types : validIdentifier;
    if (!validIdentifier(identifier))
    {
        error = "Give the domain a valid identifier (letters, digits, '-' or '_').";
        return false;
    }
    JSONValue manifest;
    JsonLayout layout;
    if (!readEditableManifest(manifestPath, manifest, error, &layout))
    {
        return false;
    }
    if (manifestDomainIds(manifest).canFind(identifier))
    {
        error = "A domain named '" ~ identifier ~ "' already exists.";
        return false;
    }
    JSONValue domain = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(domain, "identifier", JSONValue(identifier));
    setMember(domain, "name", JSONValue(name.length != 0 ? name : identifier));
    setMember(domain, "stepMode", JSONValue("fixed"));
    setMember(domain, "fixedDeltaNanoseconds", JSONValue(16_666_667L));

    JSONValue* domains = member(manifest, "startupDomains");
    if (domains is null)
    {
        setMember(manifest, "startupDomains", JSONValue(JSONValue[].init));
        domains = member(manifest, "startupDomains");
    }
    else if (domains.type != JSONType.array)
    {
        error = "Expected startupDomains in manifest.json to be an array.";
        return false;
    }
    domains.array ~= domain;

    JSONValue* session = member(manifest, "session");
    if (session is null)
    {
        setMember(manifest, "session", parseJSON(`{}`, JSONOptions.preserveObjectOrder));
        session = member(manifest, "session");
    }
    else if (session.type != JSONType.object)
    {
        error = "Expected session in manifest.json to be an object.";
        return false;
    }
    string listKey = gameplay ? "gameplayDomains" : "menuDomains";
    JSONValue* list = member(*session, listKey);
    if (list is null)
    {
        setMember(*session, listKey, JSONValue(JSONValue[].init));
        list = member(*session, listKey);
    }
    else if (list.type != JSONType.array)
    {
        error = "Expected session." ~ listKey ~ " in manifest.json to be an array.";
        return false;
    }
    if (!jsonTexts(*session, listKey).canFind(identifier))
    {
        list.array ~= JSONValue(identifier);
    }
    try
    {
        write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// Ensures `capability` is listed in `manifest.json` (required or optional) while preserving all
/// unrelated manifest settings and formatting.
bool ensureManifestCapability(string manifestPath, string capability, out string error)
{
    JSONValue manifest;
    JsonLayout layout;
    bool changed;
    if (!readEditableManifest(manifestPath, manifest, error, &layout) ||
        !ensureCapability(manifest, capability, changed, error))
    {
        return false;
    }
    if (!changed)
    {
        return true;
    }
    try
    {
        write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// Assign only a free startup slot. Preserve unrelated cutscenes and manifest layout.
bool assignTimeline(string manifestPath, string resource, string domain, out string error)
{
    JSONValue manifest;
    JsonLayout layout;
    bool changed;
    if (!readEditableManifest(manifestPath, manifest, error, &layout) ||
        !ensureCapability(manifest, "bluelava.cutscene", changed, error))
        return false;
    auto current = member(manifest, "startupCutscene");
    if (current !is null && jsonText(*current, "resource", "").length &&
        jsonText(*current, "resource", "") != resource)
    {
        error = "A different startup cutscene is already assigned.";
        return false;
    }
    auto start = parseJSON("{}", JSONOptions.preserveObjectOrder);
    start["resource"] = resource;
    start["domain"] = domain;
    start["allowGameplay"] = true;
    setMember(manifest, "startupCutscene", start);
    try
    {
        write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

/// Enables the audio capability in the manifest and declares the setting that lets the Player send a
/// domain's sounds to the speakers, which it does not do without one. A setting that the project
/// already declares keeps its value.
bool enableManifestAudio(string manifestPath, out string error)
{
    enum outputSetting = audioCapability ~ ".output";
    JSONValue manifest;
    JsonLayout layout;
    bool changed;
    if (!readEditableManifest(manifestPath, manifest, error, &layout) ||
        !ensureCapability(manifest, audioCapability, changed, error))
    {
        return false;
    }
    JSONValue* settings = member(manifest, "settings");
    if (settings is null)
    {
        setMember(manifest, "settings", JSONValue(JSONValue[].init));
        settings = member(manifest, "settings");
    }
    else if (settings.type != JSONType.array)
    {
        error = "Expected settings in manifest.json to be an array.";
        return false;
    }
    bool declared;
    foreach (ref setting; settings.array)
    {
        JSONValue* identifier = member(setting, "identifier");
        declared = declared || (identifier !is null && identifier.type == JSONType.string &&
            identifier.str == outputSetting);
    }
    if (!declared)
    {
        settings.array ~= parseJSON(`{"identifier":"` ~ outputSetting ~ `","displayName":"Play sound",` ~
            `"valueKind":"boolean","defaultValue":true,"overridableScopes":["userPreferences","deployment"]}`,
            JSONOptions.preserveObjectOrder);
        changed = true;
    }
    if (!changed)
    {
        return true;
    }
    try
    {
        write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// Lists the input definition `identifier` in the manifest, which the Player loads it from, and
/// enables the input capability.
bool registerInputDefinition(string manifestPath, string identifier, out string error)
{
    JSONValue manifest;
    JsonLayout layout;
    bool changed;
    if (!readEditableManifest(manifestPath, manifest, error, &layout) ||
        !ensureCapability(manifest, inputCapability, changed, error))
    {
        return false;
    }
    JSONValue* listed = member(manifest, "inputDefinitions");
    if (listed is null)
    {
        setMember(manifest, "inputDefinitions", JSONValue(JSONValue[].init));
        listed = member(manifest, "inputDefinitions");
    }
    else if (listed.type != JSONType.array)
    {
        error = "Expected inputDefinitions in manifest.json to be an array.";
        return false;
    }
    if (!listed.array.canFind!(entry => entry.type == JSONType.string &&
        (entry.str == identifier || entry.str.endsWith("@input:" ~ identifier))))
    {
        listed.array ~= JSONValue("content://@input:" ~ identifier);
        changed = true;
    }
    if (!changed)
    {
        return true;
    }
    try
    {
        write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// Copy complete source records, keeping only relationships internal to the new prefab.
bool createSelectionPrefab(const ProjectComposition composition, const size_t[] rows,
    string identifier, string name, out string path, out string error)
{
    JSONValue[] copies;
    string[string][size_t] ids;
    bool[string] used;
    foreach (row; rows)
    {
        if (row >= composition.nodes.length || composition.nodes[row].kind != CompositionNodeKind.entity)
        {
            error = "Select entities to copy.";
            return false;
        }
        const node = composition.nodes[row];
        JSONValue prefab;
        if (!readOrderedPrefab(node.prefabPath, prefab, error))
            return false;
        auto source = findEntity(prefab, node.localId);
        if (source is null)
        {
            error = "Cannot find " ~ node.localId;
            return false;
        }
        string id = node.localId;
        for (int suffix = 2; id in used; ++suffix)
            id = node.localId ~ "-" ~ suffix.to!string;
        used[id] = true;
        ids[node.parent][node.localId] = id;
        setMember(*source, "localId", JSONValue(id));
        copies ~= *source;
    }
    if (!copies.length)
    {
        error = "Select one or more entities first.";
        return false;
    }
    foreach (i, ref entity; copies)
    {
        if (member(entity, "relationships") is null)
            continue;
        JSONValue[] internal;
        foreach (link; jsonObjects(entity, "relationships"))
        {
            auto target = jsonText(link, "targetLocalId", "") in ids[composition.nodes[rows[i]].parent];
            if (target is null)
                continue;
            setMember(link, "targetLocalId", JSONValue(*target));
            internal ~= link;
        }
        setMember(entity, "relationships", JSONValue(internal));
    }
    return createPrefabFile(composition, identifier, name, copies, path, error);
}

/// Creates a new prefab JSON file beneath `sourceRoot/prefab/<identifier>.json`.
bool createPrefabFile(const ProjectComposition composition, string identifier, string displayName,
    JSONValue[] initialEntities, out string prefabPath, out string error)
{
    import bluelava.core.types : validIdentifier;
    if (!validIdentifier(identifier))
    {
        error = "Give the prefab a valid identifier (letters, digits, '-' or '_').";
        return false;
    }
    string folder = buildPath(composition.sourceRoot, "prefab");
    prefabPath = buildPath(folder, identifier ~ ".json");
    if (exists(prefabPath))
    {
        error = "A prefab named '" ~ identifier ~ "' already exists.";
        return false;
    }
    JSONValue prefab = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(prefab, "identifier", JSONValue(identifier));
    setMember(prefab, "displayName", JSONValue(displayName.length != 0 ? displayName : identifier));
    setMember(prefab, "entities", JSONValue(initialEntities));
    try
    {
        mkdirRecurse(folder);
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return writeOrderedPrefab(prefabPath, prefab, error);
}

/// Places the prefab `prefabIdentifier` in the domain `domainIdentifier` at startup, by adding a
/// startup instance to the manifest at `manifestPath` while preserving unrelated settings.
bool appendStartupInstance(string manifestPath, string domainIdentifier, string prefabIdentifier,
    out string error)
{
    JSONValue manifest;
    JsonLayout layout;
    if (!readEditableManifest(manifestPath, manifest, error, &layout))
    {
        return false;
    }
    JSONValue instance = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(instance, "domainIdentifier", JSONValue(domainIdentifier));
    setMember(instance, "prefabIdentifier", JSONValue(prefabIdentifier));
    JSONValue* instances = member(manifest, "startupInstances");
    if (instances is null || instances.type != JSONType.array)
    {
        setMember(manifest, "startupInstances", JSONValue(JSONValue[].init));
        instances = member(manifest, "startupInstances");
    }
    instances.array ~= instance;
    try
    {
        write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// A new prefab entity object named `name`, with the given components in order, a transform with
/// gameplay authority at `translation`, and, when `hostLocalId` is given, a scene host relationship.
JSONValue newEntity(string name, JSONValue[] components, double[3] translation, string hostLocalId)
{
    JSONValue entity = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(entity, "localId", JSONValue(""));
    setMember(entity, "name", JSONValue(name));
    JSONValue transform = parseJSON(`{"typeIdentifier":"` ~ transformComponentType ~
        `","properties":{"authority":"gameplay"}}`, JSONOptions.preserveObjectOrder);
    foreach (axis, key; translationKeys)
    {
        setNumber(*member(transform, "properties"), key, translation[axis], 0);
    }
    setMember(entity, "components", JSONValue(components ~ transform));
    if (hostLocalId.length != 0)
    {
        setMember(entity, "relationships", parseJSON(`[{"name":"` ~ sceneHostRelationshipName ~
            `","targetLocalId":"` ~ hostLocalId ~ `"}]`, JSONOptions.preserveObjectOrder));
    }
    return entity;
}

/// A new component that shows its entity's scene behind the interfaces. A scene in a menu domain is
/// drawn first, so the scene of a running game covers it.
JSONValue newSceneView(bool menuDomain)
{
    return parseJSON(`{"typeIdentifier":"` ~ sceneViewComponentType ~ `","properties":{"enabled":true,` ~
        `"stackingOrder":` ~ (menuDomain ? "-20" : "-10") ~ `}}`, JSONOptions.preserveObjectOrder);
}

/// Whether the manifest at `manifestPath` lists `domainIdentifier` among the session's menu domains.
bool isMenuDomain(string manifestPath, string domainIdentifier)
{
    JSONValue manifest;
    string error;
    if (!readJsonObject(manifestPath, manifest, error))
    {
        return false;
    }
    JSONValue* session = "session" in manifest;
    return session !is null && session.type == JSONType.object &&
        jsonTexts(*session, "menuDomains").canFind(domainIdentifier);
}

/// Places every entity of the prefab at `prefabPath` that shows a scene but is in none into the scene
/// of the entity `hostLocalId`. With `localIds`, places exactly those entities, moving any that name
/// another scene.
bool placeEntitiesInScene(string prefabPath, string hostLocalId, out string error, const(string)[] localIds = null)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* entities = member(prefab, "entities");
    bool changed;
    if (entities !is null && entities.type == JSONType.array)
    {
        foreach (ref JSONValue entity; entities.array)
        {
            bool hosts(JSONValue relationship)
            {
                return jsonText(relationship, "name", "") == sceneHostRelationshipName;
            }

            if (entity.type != JSONType.object ||
                !jsonObjects(entity, "components").canFind!(component =>
                    jsonText(component, "typeIdentifier", "") == sceneMountComponentType) ||
                (localIds.length != 0 ? !localIds.canFind(jsonText(entity, "localId", "root")) :
                    jsonObjects(entity, "relationships").canFind!hosts))
            {
                continue;
            }
            JSONValue placement = parseJSON(`{"name":"` ~ sceneHostRelationshipName ~ `"}`,
                JSONOptions.preserveObjectOrder);
            setMember(placement, "targetLocalId", JSONValue(hostLocalId));
            setMember(entity, "relationships",
                JSONValue(jsonObjects(entity, "relationships").filter!(relationship => !hosts(relationship)).array ~
                    placement));
            changed = true;
        }
    }
    return !changed || writeOrderedPrefab(prefabPath, prefab, error);
}

/// Makes the entity `cameraLocalId` the camera that the game uses in the scene of the entity `hostLocalId`,
/// or, for null, leaves the choice to the scene itself.
bool writeSceneCamera(string prefabPath, string hostLocalId, string cameraLocalId, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(prefabPath, prefab, error))
    {
        return false;
    }
    JSONValue* host = findEntity(prefab, hostLocalId);
    if (host is null)
    {
        error = "No entity '" ~ hostLocalId ~ "' in " ~ prefabPath ~ ".";
        return false;
    }
    setSceneCamera(*host, cameraLocalId);
    return writeOrderedPrefab(prefabPath, prefab, error);
}

private void setSceneCamera(ref JSONValue host, string cameraLocalId)
{
    JSONValue[] relationships = jsonObjects(host, "relationships").filter!(relationship =>
        jsonText(relationship, "name", "") != sceneCameraRelationshipName).array;
    if (cameraLocalId.length != 0)
    {
        JSONValue camera = parseJSON(`{"name":"` ~ sceneCameraRelationshipName ~ `"}`,
            JSONOptions.preserveObjectOrder);
        setMember(camera, "targetLocalId", JSONValue(cameraLocalId));
        relationships ~= camera;
    }
    setMember(host, "relationships", JSONValue(relationships));
}

/// A component object of type `typeIdentifier` with one string property.
JSONValue newComponent(string typeIdentifier, string property, string value)
{
    JSONValue component = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(component, "typeIdentifier", JSONValue(typeIdentifier));
    JSONValue properties = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(properties, property, JSONValue(value));
    setMember(component, "properties", properties);
    return component;
}

/// Writes `text` to `relativePath` beneath the project's source root unless the file exists, and
/// returns the file's path.
string ensureSourceFile(const ProjectComposition composition, string relativePath, string text, out string error)
{
    string path = buildPath(composition.sourceRoot, relativePath);
    try
    {
        if (!exists(path))
        {
            mkdirRecurse(dirName(path));
            write(path, text);
        }
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
    return path;
}

/// The folder under scene/ where the Domain Modeler writes its built-in primitives.
enum string designerSceneDirectory = "designer";

/// Use a project scene in place. External files are checked with their dependencies before publication.
string importSceneAsset(const ProjectComposition composition, string path, out string error, scope void delegate(string) watch = null)
{
    import bluelava.cooking.cooker : ModelImport;
    try
    {
        auto model = ModelImport.forSource(composition.sourceRoot, path);
        if (!model.inProject)
        {
            model.prepare();
            if (watch !is null) foreach (file; model.outputPaths) watch(file);
            model.apply();
        }
        return model.resource();
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
}

/// Validate before importing. A font already in the project keeps its existing resource path.
string importInterfaceFont(const ProjectComposition composition, string path, out string error, scope void delegate(string) watch = null)
{
    import bluelava.sulfur.native : sulfur_font, sulfur_font_create, sulfur_font_destroy, SULFUR_STATUS_SUCCESS;
    import std.path : extension;

    try
    {
        import std.file : getSize;
        if (extension(path).toLower() != ".ttf" || getSize(path) > 16 * 1024 * 1024)
        {
            error = "Choose a TrueType font (.ttf) up to 16 MiB.";
            return null;
        }
        sulfur_font* face;
        auto data = read(path);
        if (sulfur_font_create(data.ptr, data.length, &face) != SULFUR_STATUS_SUCCESS)
        {
            error = "Choose a valid TrueType font (.ttf).";
            return null;
        }
        sulfur_font_destroy(face);
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
    string pointer = importProjectFile(composition, path, "asset", "fonts", error, watch);
    return pointer.length == 0 ? null : "content://" ~ pointer;
}

string importProjectIcon(const ProjectComposition composition, string path, out string error)
{
    string pointer = importProjectFile(composition, path, "asset", "icons", error);
    return pointer.length == 0 ? null : "content://" ~ pointer;
}

/// Image and vector formats Sulfur can decode for UI images, backgrounds and icons.
immutable string[] imageExtensions = [
    ".png", ".jpg", ".jpeg", ".webp", ".bmp", ".pnm", ".ppm", ".pgm", ".pbm", ".hdr", ".ktx2", ".svg",
];

/// True when Sulfur can decode `path` as a supported image or SVG matching its suffix.
bool validateScreenArtwork(string path, out string error)
{
    import bluelava.sulfur.native : sulfur_visual, sulfur_visual_load_memory, sulfur_visual_destroy,
        sulfur_visual_get_svg, sulfur_visual_get_image, sulfur_image_get_png_information, sulfur_image_png_information,
        sulfur_image_get_jpeg_information, sulfur_image_jpeg_information, SULFUR_STATUS_SUCCESS;
    import std.path : extension;

    string suffix = extension(path).toLower();
    if (!imageExtensions.canFind(suffix))
    {
        error = "Choose an image format supported by Sulfur.";
        return false;
    }
    try
    {
        auto bytes = read(path);
        sulfur_visual* visual;
        if (sulfur_visual_load_memory(bytes.ptr, bytes.length, null, &visual) != SULFUR_STATUS_SUCCESS)
        {
            error = "Cannot decode " ~ baseName(path) ~ ".";
            return false;
        }
        scope (exit) sulfur_visual_destroy(visual);
        if (suffix == ".svg")
        {
            if (sulfur_visual_get_svg(visual) is null)
            {
                error = "Image contents do not match " ~ suffix ~ ".";
                return false;
            }
            return true;
        }
        auto image = sulfur_visual_get_image(visual);
        if (image is null)
        {
            error = "Image contents do not match " ~ suffix ~ ".";
            return false;
        }
        sulfur_image_png_information png;
        sulfur_image_jpeg_information jpeg;
        if ((suffix == ".png" && sulfur_image_get_png_information(image, &png) != SULFUR_STATUS_SUCCESS) ||
            ((suffix == ".jpg" || suffix == ".jpeg") && sulfur_image_get_jpeg_information(image, &jpeg) != SULFUR_STATUS_SUCCESS))
        {
            error = "Image contents do not match " ~ suffix ~ ".";
            return false;
        }
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// Validate with the same decoders used for the canvas before copying anything into the game.
string importScreenBackground(const ProjectComposition composition, string path, out string error, scope void delegate(string) watch = null)
{
    if (!validateScreenArtwork(path, error))
    {
        return null;
    }
    string pointer = importProjectFile(composition, path, "asset", "backgrounds", error, watch);
    return pointer.length == 0 ? null : "content://" ~ pointer;
}

/// Image formats a 2D entity can show: those Sulfur's scenes draw as textures, and SVG, which the
/// Domain Modeler draws into a PNG.
immutable string[] artworkExtensions = [".png", ".jpg", ".jpeg", ".webp", ".ktx2", ".svg"];

/// The folder under asset/ where the Domain Modeler writes the scenes that show artwork on 2D
/// entities. A scene reaches only files of its own content folder, so these sit beside the artwork.
private enum string spriteDirectory = "sprites";
private enum string assetPrefix = "content://@asset:";
private enum string spritePrefix = assetPrefix ~ spriteDirectory ~ "/";
private enum string spriteSuffix = ".x3d";

/// Pixels along the longer side of the PNG drawn from an SVG.
private enum uint drawnArtworkSize = 1024;

/// The scene of a 2D quad without artwork.
enum string plainQuadScene = "content://@scene:" ~ designerSceneDirectory ~ "/quad-2d.x3d";

/// The artwork the scene resource `scene` shows on a 2D entity, or null when it shows none.
string sceneArtwork(string scene)
{
    return scene.startsWith(spritePrefix) && scene.endsWith(spriteSuffix) &&
        scene.length > spritePrefix.length + spriteSuffix.length ?
        assetPrefix ~ scene[spritePrefix.length .. $ - spriteSuffix.length] : null;
}

/// The width and height of the image file at `path`, in pixels or, for an SVG, in its own units.
bool artworkSize(string path, out double width, out double height, out string error)
{
    import bluelava.sulfur.native : sulfur_image_get_information, sulfur_image_information, sulfur_svg_get_information,
        sulfur_svg_information, sulfur_visual, sulfur_visual_destroy, sulfur_visual_get_image,
        sulfur_visual_get_svg, sulfur_visual_load_memory, SULFUR_STATUS_SUCCESS;

    ubyte[] bytes;
    try
    {
        bytes = cast(ubyte[]) read(path);
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    sulfur_visual* visual;
    if (sulfur_visual_load_memory(bytes.ptr, bytes.length, null, &visual) != SULFUR_STATUS_SUCCESS)
    {
        error = "Cannot decode " ~ baseName(path) ~ ".";
        return false;
    }
    scope (exit) sulfur_visual_destroy(visual);
    if (auto svg = sulfur_visual_get_svg(visual))
    {
        sulfur_svg_information info;
        width = height = 1;
        if (sulfur_svg_get_information(svg, &info) == SULFUR_STATUS_SUCCESS && info.has_aspect_ratio &&
            info.aspect_ratio > 0)
        {
            width = info.aspect_ratio;
        }
        return true;
    }
    sulfur_image_information info;
    auto image = sulfur_visual_get_image(visual);
    if (image is null || sulfur_image_get_information(image, &info) != SULFUR_STATUS_SUCCESS || info.width == 0 ||
        info.height == 0)
    {
        error = "Cannot decode " ~ baseName(path) ~ ".";
        return false;
    }
    width = info.width;
    height = info.height;
    return true;
}

/// Makes the image file at `path` artwork a 2D entity can show and returns the scene to mount for it.
/// A file outside the project's asset folder is copied into asset/artwork. The scene is a quad with
/// the artwork's proportions that fits the 1 by 1 plain quad. `drawSvg` draws an SVG file into a PNG
/// file of a width and height. `changed` names the resources written or read anew.
string importEntityArtwork(const ProjectComposition composition, string path,
    scope bool delegate(string source, string destination, uint width, uint height, out string error) drawSvg,
    out string[] changed, out string error, scope void delegate(string) watch = null)
{
    import std.format : format;
    import std.path : extension;
    import std.uri : encodeComponent;

    if (!artworkExtensions.canFind(extension(path).toLower()))
    {
        error = "Choose a PNG, JPEG, WebP, KTX2 or SVG image.";
        return null;
    }
    double width, height;
    if (!validateScreenArtwork(path, error) || !artworkSize(path, width, height, error))
    {
        return null;
    }
    string pointer = importProjectFile(composition, path, "asset", "artwork", error, watch);
    if (pointer.length == 0)
    {
        return null;
    }
    double longest = width > height ? width : height;
    width /= longest;
    height /= longest;
    string relative = pointer["@asset:".length .. $];
    string scenePath = buildPath(composition.sourceRoot, "asset", spriteDirectory, relative ~ spriteSuffix);
    string image = relative;
    changed = ["content://" ~ pointer];
    try
    {
        if (watch !is null) watch(scenePath);
        mkdirRecurse(dirName(scenePath));
        if (extension(path).toLower() == ".svg")
        {
            uint pixels(double side)
            {
                uint size = cast(uint)(side * drawnArtworkSize + 0.5);
                return size == 0 ? 1 : size;
            }
            image = spriteDirectory ~ "/" ~ relative ~ ".png";
            if (watch !is null) watch(buildPath(composition.sourceRoot, "asset", image));
            if (!drawSvg(buildPath(composition.sourceRoot, "asset", relative),
                buildPath(composition.sourceRoot, "asset", image), pixels(width), pixels(height), error))
            {
                return null;
            }
            changed ~= assetPrefix ~ image;
        }
        string location;
        foreach (part; image.pathSplitter)
        {
            location ~= (location.length == 0 ? "" : "/") ~ encodeComponent(part);
        }
        double x = width / 2, y = height / 2;
        write(scenePath, `<?xml version="1.0" encoding="UTF-8"?>` ~ "\n" ~
            `<X3D profile="Full" version="4.0"><Scene><Shape><Appearance alphaMode="BLEND">` ~
            `<UnlitMaterial emissiveColor="1 1 1"/><ImageTexture url="&quot;/@asset:` ~ location ~ `&quot;">` ~
            `<TextureProperties generateMipMaps="true" boundaryModeS="CLAMP_TO_EDGE" boundaryModeT="CLAMP_TO_EDGE"/>` ~
            `</ImageTexture></Appearance><IndexedFaceSet solid="false" coordIndex="0 1 2 3 -1" ` ~
            `texCoordIndex="0 1 2 3 -1"><Coordinate point="` ~
            format("%.6g %.6g 0 %.6g %.6g 0 %.6g %.6g 0 %.6g %.6g 0", -x, -y, x, -y, x, y, -x, y) ~
            `"/><TextureCoordinate point="0 0 1 0 1 1 0 1"/></IndexedFaceSet></Shape></Scene></X3D>` ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
    string scene = spritePrefix ~ relative ~ spriteSuffix;
    changed ~= scene;
    return scene;
}

string importProjectFile(const ProjectComposition composition, string path, string category,
    string subfolder, out string error, scope void delegate(string) watch = null)
{
    if (composition.sourceRoot.length == 0)
    {
        error = "Open a project first.";
        return null;
    }
    try
    {
        string categoryRoot = buildNormalizedPath(absolutePath(buildPath(composition.sourceRoot, category)));
        string source = buildNormalizedPath(absolutePath(path));
        if (!exists(source) || !isFile(source))
        {
            error = "There is no file at " ~ path ~ ".";
            return null;
        }
        if (category == "audio" && !validatedSound(source, error).length) return null;
        string relative = relativePath(source, categoryRoot);
        if (!isAbsolute(relative) && !relative.startsWith(".."))
        {
            return "@" ~ category ~ ":" ~ relative.replace("\\", "/");
        }
        string folder = buildPath(categoryRoot, subfolder);
        mkdirRecurse(folder);
        string name = baseName(source);
        string stem = name.stripExtension;
        string extension = name[stem.length .. $];
        string target = buildPath(folder, name);
        for (size_t suffix = 2; exists(target) && read(target) != read(source); ++suffix)
        {
            target = buildPath(folder, stem ~ "-" ~ suffix.to!string ~ extension);
        }
        if (!exists(target))
        {
            if (watch !is null) watch(target);
            copy(source, target);
        }
        return "@" ~ category ~ ":" ~ subfolder ~ "/" ~ baseName(target);
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
}

private bool readOrderedPrefab(string path, out JSONValue prefab, out string error)
{
    try
    {
        prefab = parseJSON(readText(path), JSONOptions.preserveObjectOrder);
    }
    catch (Exception ex)
    {
        error = "Could not read " ~ path ~ ": " ~ ex.msg;
        return false;
    }
    if (prefab.type != JSONType.object)
    {
        error = "Expected a JSON object in " ~ path ~ ".";
        return false;
    }
    return true;
}

/// Writes a prefab in the layout the project's prefabs use: one member per line, and one entity
/// per line inside `entities`.
private bool writeOrderedPrefab(string path, JSONValue prefab, out string error)
{
    string text = "{\n";
    auto members = prefab.orderedObject;
    foreach (index, member; members)
    {
        text ~= "  " ~ compactJson(JSONValue(member.key)) ~ ": ";
        if (member.key == "entities" && member.value.type == JSONType.array)
        {
            text ~= "[\n";
            foreach (entityIndex, entity; member.value.array)
            {
                text ~= "    " ~ compactJson(entity) ~ (entityIndex + 1 < member.value.array.length ? ",\n" : "\n");
            }
            text ~= "  ]";
        }
        else
        {
            text ~= compactJson(member.value);
        }
        text ~= index + 1 < members.length ? ",\n" : "\n";
    }
    text ~= "}\n";
    try
    {
        write(path, text);
    }
    catch (Exception ex)
    {
        error = "Could not write " ~ path ~ ": " ~ ex.msg;
        return false;
    }
    return true;
}

private JSONValue* findEntity(ref JSONValue prefab, string localId)
{
    JSONValue* entities = member(prefab, "entities");
    if (entities is null || entities.type != JSONType.array)
    {
        return null;
    }
    foreach (ref JSONValue entity; entities.array)
    {
        if (entity.type == JSONType.object && jsonText(entity, "localId", "root") == localId)
        {
            return &entity;
        }
    }
    return null;
}

private JSONValue* transformProperties(ref JSONValue entity)
{
    JSONValue* components = member(entity, "components");
    if (components is null || components.type != JSONType.array)
    {
        setMember(entity, "components", JSONValue(JSONValue[].init));
        components = member(entity, "components");
    }
    foreach (ref JSONValue component; components.array)
    {
        if (component.type == JSONType.object && jsonText(component, "typeIdentifier", "") == transformComponentType)
        {
            JSONValue* properties = member(component, "properties");
            if (properties is null || properties.type != JSONType.object)
            {
                setMember(component, "properties", parseJSON(`{}`, JSONOptions.preserveObjectOrder));
                properties = member(component, "properties");
            }
            return properties;
        }
    }
    components.array ~= parseJSON(`{"typeIdentifier":"` ~ transformComponentType ~
        `","properties":{"authority":"gameplay"}}`, JSONOptions.preserveObjectOrder);
    return member(components.array[$ - 1], "properties");
}

/// Sets a number property, leaving it out when it equals `fallback` and is not already written.
private void setNumber(ref JSONValue properties, string key, double value, double fallback)
{
    auto existing = member(properties, key);
    if (existing is null && value == fallback)
    {
        return;
    }
    import std.math : rint;
    JSONValue number = value == rint(value) && value > -1e15 && value < 1e15
        ? JSONValue(cast(long) value) : JSONValue(value);
    setMember(properties, key, number);
}

private string unusedLocalId(JSONValue prefab, string base)
{
    bool[string] used;
    if (auto entities = member(prefab, "entities"))
    {
        if (entities.type == JSONType.array)
        {
            foreach (JSONValue entity; entities.array)
            {
                if (entity.type == JSONType.object)
                {
                    used[jsonText(entity, "localId", "root")] = true;
                }
            }
        }
    }
    string stem = base.length == 0 ? "entity" : base;
    if ((stem in used) is null)
    {
        return stem;
    }
    foreach (number; 2 .. 100_000)
    {
        string candidate = stem ~ "-" ~ number.to!string;
        if ((candidate in used) is null)
        {
            return candidate;
        }
    }
    return stem ~ "-" ~ used.length.to!string;
}

private JSONValue[string] readPrefabs(string directory, out string[string] paths, ref string[] problems)
{
    JSONValue[string] prefabs;
    if (!exists(directory) || !isDir(directory))
    {
        return prefabs;
    }
    string[] files;
    foreach (DirEntry entry; dirEntries(directory, "*.json", SpanMode.shallow))
    {
        if (entry.isFile)
        {
            files ~= entry.name;
        }
    }
    foreach (string path; files.sort)
    {
        JSONValue prefab;
        string error;
        if (!readJsonObject(path, prefab, error))
        {
            problems ~= "Could not read " ~ path ~ ": " ~ error;
            continue;
        }
        string identifier = jsonText(prefab, "identifier", baseName(path, ".json"));
        prefabs[identifier] = prefab;
        paths[identifier] = path;
    }
    return prefabs;
}

private JSONValue[] jsonObjects(JSONValue root, string key)
{
    JSONValue[] values;
    auto found = key in root;
    if (found is null || found.type != JSONType.array)
    {
        return values;
    }
    foreach (JSONValue item; found.array)
    {
        if (item.type == JSONType.object)
        {
            values ~= item;
        }
    }
    return values;
}

private string propertyText(JSONValue value)
{
    return value.type == JSONType.string ? value.str : value.toString();
}

private double numberValue(JSONValue root, string key, double fallback)
{
    auto value = key in root;
    if (value is null)
    {
        return fallback;
    }
    if (value.type == JSONType.float_)
    {
        return value.floating;
    }
    if (value.type == JSONType.integer)
    {
        return value.integer;
    }
    if (value.type == JSONType.uinteger)
    {
        return value.uinteger;
    }
    return fallback;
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
    /// Builds include the language and the game permits it only when this is on.
    bool enabled;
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

enum ModFilesystemAccess
{
    none,
    modDataDir,
    readOnly,
}

/// Host API surfaces a mod script may access inside the sandbox.
struct ModHostApis
{
    bool scene;
    bool ui;
    bool input;
    bool physics;
    bool audio;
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
    ModFilesystemAccess modFilesystem;
    bool modNetwork;
    ModHostApis modApis;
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
        (policy.javascript.enabled && policy.javascript.compile) ||
        (policy.java.enabled && policy.java.compile);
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

string modFilesystemAccessLabel(ModFilesystemAccess access)
{
    final switch (access)
    {
        case ModFilesystemAccess.none:
            return "none";
        case ModFilesystemAccess.modDataDir:
            return "mod data dir";
        case ModFilesystemAccess.readOnly:
            return "read-only";
    }
}

/// Actions the open screen can use, with other screens, declared game callbacks, and built-in
/// declarative UI Flow action kinds.
ButtonAction[] projectButtonActions(string sourceRoot, string currentFile, const string[] files)
{
    ButtonAction[] choices = [ButtonAction.init];
    string error;
    string current = interfaceResource(sourceRoot, currentFile, error);
    foreach (file; files)
    {
        if (file == currentFile)
        {
            continue;
        }
        auto target = interfaceResource(sourceRoot, file, error);
        if (target.length != 0 && target != current)
        {
            choices ~= ButtonAction("showScreen", target);
        }
    }
    choices ~= gameHandlerActions(sourceRoot);
    choices ~= ButtonAction("quit");
    foreach (kind; [
        "newGame", "continueGame", "returnToMainMenu", "pauseGame", "resumeGame", "togglePause",
        "loadScene", "pushOverlay", "popOverlay", "back",
        "showControl", "hideControl", "toggleControl", "enableControl", "disableControl",
        "playAnimation", "stopAnimation", "resetAnimation", "playSound",
        "setState", "toggleState", "resetState",
        "applySettings", "discardSettings", "resetSettings",
    ])
    {
        choices ~= ButtonAction(kind);
    }
    return choices;
}

private string[] manifestDomainIds(const JSONValue manifest)
{
    string[] ids;
    foreach (key; ["startupDomains", "domains"])
    {
        if (auto domains = key in manifest)
        {
            if (domains.type != JSONType.array)
            {
                continue;
            }
            foreach (ref entry; domains.array)
            {
                if (entry.type == JSONType.object)
                {
                    string id = jsonText(entry, "identifier", "");
                    if (id.length != 0 && !ids.canFind(id))
                    {
                        ids ~= id;
                    }
                }
            }
        }
    }
    return ids;
}

/// Validates `manifest.json` prerequisites for built-in session UI Flow actions and returns
/// actionable author guidance when configuration is missing, or empty when ready.
string sessionActionPrerequisite(string sourceRoot, string kind)
{
    if (!actionIsSessionFlow(kind))
    {
        return null;
    }
    JSONValue manifest;
    string error;
    string manifestPath = buildPath(sourceRoot, "manifest.json");
    if (sourceRoot.length == 0 || !exists(manifestPath) || !readJsonObject(manifestPath, manifest, error))
    {
        return "Add manifest.json with domains and session settings before using " ~
            ButtonAction(kind).label() ~ ".";
    }
    string[] declaredDomains = manifestDomainIds(manifest);
    string[] menuDomains;
    string[] gameplayDomains;
    if (auto session = "session" in manifest)
    {
        if (session.type == JSONType.object)
        {
            menuDomains = jsonTexts(*session, "menuDomains");
            gameplayDomains = jsonTexts(*session, "gameplayDomains");
        }
    }
    if (kind == "returnToMainMenu")
    {
        if (menuDomains.length == 0)
        {
            return "Add a menu domain to manifest.json session.menuDomains before using Return to menu.";
        }
        foreach (id; menuDomains)
        {
            if (!declaredDomains.canFind(id))
            {
                return "Menu domain '" ~ id ~
                    "' in manifest.json session.menuDomains is missing from startupDomains.";
            }
        }
        return null;
    }
    foreach (id; gameplayDomains)
    {
        if (!declaredDomains.canFind(id))
        {
            return "Gameplay domain '" ~ id ~
                "' in manifest.json session.gameplayDomains is missing from startupDomains.";
        }
    }
    string[] effectiveGameplay = gameplayDomains;
    if (effectiveGameplay.length == 0)
    {
        foreach (id; declaredDomains)
        {
            if (!menuDomains.canFind(id))
            {
                effectiveGameplay ~= id;
            }
        }
    }
    if (effectiveGameplay.length == 0)
    {
        if (declaredDomains.length == 0)
        {
            return "Add a gameplay domain in the Domain Modeler before using " ~
                ButtonAction(kind).label() ~ ".";
        }
        return "Configure at least one gameplay domain in manifest.json session.gameplayDomains " ~
            "(distinct from menuDomains) before using " ~ ButtonAction(kind).label() ~ ".";
    }
    return null;
}

/// What the author still has to set up so that a button whose click runs `actions` leads from its
/// screen into the game, or null. Starting a game changes no screen, and shows only the scenes that
/// the project presents.
string gameStartGuidance(string sourceRoot, const ButtonAction[] actions)
{
    if (!actions.canFind!(action => action.kind == "newGame" || action.kind == "continueGame"))
    {
        return null;
    }
    if (!actions.canFind!(action => ["showScreen", "handler", "popOverlay", "back", "hideControl"].canFind(action.kind)))
    {
        return "This starts the game but leaves this screen on top of it. Add a click action that shows the " ~
            "game's HUD screen.";
    }
    JSONValue manifest;
    string error;
    if (!readJsonObject(buildPath(sourceRoot, "manifest.json"), manifest, error))
    {
        return null;
    }
    const problems = readSourceComposition(sourceRoot).problems;
    if (problems.length != 0)
    {
        return problems[0];
    }
    JSONValue* session = "session" in manifest;
    bool menu = session !is null && session.type == JSONType.object && jsonTexts(*session, "menuDomains").length != 0;
    if (!menu || !jsonFlag(*session, "startInMainMenu", false))
    {
        return "The game also runs behind this screen from launch. To start it here, " ~
            (menu ? "" : "add a menu domain in the Domain Modeler and ") ~
            "set session.startInMainMenu to true in manifest.json.";
    }
    return null;
}

/// Domain identifiers declared in `manifest.json` for `loadScene`.
string[] projectSceneDomains(string sourceRoot)
{
    JSONValue manifest;
    string error;
    if (sourceRoot.length == 0 || !readJsonObject(buildPath(sourceRoot, "manifest.json"), manifest, error))
    {
        return null;
    }
    string[] result = manifestDomainIds(manifest);
    if (auto session = "session" in manifest)
    {
        if (session.type == JSONType.object)
        {
            foreach (key; ["menuDomains", "gameplayDomains"])
            {
                foreach (id; jsonTexts(*session, key))
                {
                    if (id.length != 0 && !result.canFind(id))
                    {
                        result ~= id;
                    }
                }
            }
        }
    }
    result.sort();
    return result;
}

/// Formats accepted by both the sound picker and the Play sound target list.
enum soundExtensions = [".wav", ".ogg", ".flac", ".opus", ".mp3"];

/// Generates a short mono PCM effect with a smooth envelope at both ends.
private ubyte[] soundWave(bool whale)
{
    import std.math : PI, sin, exp;
    import std.bitmanip : nativeToLittleEndian;

    enum rate = 48_000;
    uint frames = whale ? 2 * rate : rate / 4;
    ubyte[] bytes = cast(ubyte[]) "RIFF".dup;
    void put(T)(T n) { bytes ~= nativeToLittleEndian(n); }
    put(36u + 2 * frames);
    bytes ~= cast(const(ubyte)[]) "WAVEfmt ";
    put(16u);
    put(cast(ushort) 1); // PCM
    put(cast(ushort) 1); // mono
    put(cast(uint) rate);
    put(cast(uint) (rate * 2));
    put(cast(ushort) 2);
    put(cast(ushort) 16);
    bytes ~= cast(const(ubyte)[]) "data";
    put(frames * 2);
    bytes.reserve(44 + frames * 2);
    double phase = 0;
    static immutable frequencies = [510, 365, 735];
    foreach (i; 0 .. frames)
    {
        double t = cast(double) i / rate;
        double sample = 0;
        if (whale)
        {
            // A gliding fundamental with soft, slightly wavering harmonics.
            double arc = sin(PI * t / 2);
            phase += 2 * PI * (245 + 182 * arc - 52 * t + 5 * sin(28 * t)) / rate;
            sample = arc * arc * (0.38 * sin(phase) + 0.13 * sin(2 * phase) + 0.05 * sin(3 * phase));
        }
        else
        {
            // Three overlapping upward chirps, each decaying before the next pop.
            foreach (j, start; [0.0, 0.052, 0.112])
            {
                double age = t - start;
                if (age < 0 || age >= 0.138)
                    continue;
                double cycles = age * (frequencies[j] + 3300 * age);
                sample += 0.55 * (1 - exp(-900 * age)) * exp(-44 * age) * sin(2 * PI * cycles);
            }
        }
        put(cast(short) (sample * 32767));
    }
    return bytes;
}

private const(ubyte)[] validatedSound(string source, out string error)
{
    import bluelava.sulfur.native;
    import std.path : extension;
    import std.file : getSize;

    string ext = extension(source).toLower;
    const(ubyte)[] bytes;
    if (!soundExtensions.canFind(ext) || !isFile(source) || getSize(source) > 128 * 1024 * 1024)
    {
        error = "Choose a supported audio file up to 128 MiB.";
        return null;
    }
    bytes = cast(const(ubyte)[]) read(source);
    sulfur_audio_decoder* decoder;
    if (!bytes.length || sulfur_audio_load_memory(bytes.ptr, bytes.length, &decoder) != SULFUR_STATUS_SUCCESS)
    {
        error = "Cannot decode this audio file.";
        return null;
    }
    scope (exit) sulfur_audio_decoder_destroy(decoder);
    sulfur_audio_decoder_information info;
    sulfur_audio_resource* resource;
    if (sulfur_audio_decoder_get_information(decoder, &info) != SULFUR_STATUS_SUCCESS ||
        sulfur_audio_decoder_create_resource_limited(decoder, &info.format, 128 * 1024 * 1024,
            &resource) != SULFUR_STATUS_SUCCESS)
    {
        error = "Cannot decode this sound within the player memory limit.";
        return null;
    }
    sulfur_audio_resource_destroy(resource);
    return bytes;
}

/// Saves an imported or synthesized effect and enables audio for menu-only projects.
string saveProjectSound(string root, string name, string source, bool whale, out string error, scope void delegate(string) watch = null)
{
    import bluelava.sulfur.native;
    import std.path : extension;
    import std.file : getSize, remove;
    import std.ascii : isAlphaNum;

    name = name.strip;
    if (!root.length || !name.length || name.length > 100)
    {
        error = "Enter a sound name of 1 to 100 characters.";
        return null;
    }
    foreach (c; name)
    {
        if (!isAlphaNum(c) && c != '-' && c != '_')
        {
            error = "Use letters, digits, hyphens or underscores for the sound name.";
            return null;
        }
    }
    string ext = source.length ? extension(source).toLower : ".wav";
    string folder = buildPath(root, "audio");
    string file = name ~ ext;
    string path = buildPath(folder, file);
    string manifestPath = buildPath(root, "manifest.json");
    try
    {
        if (exists(folder) && isSymlink(folder))
        {
            error = "The audio folder must be inside the project.";
            return null;
        }
        if (exists(path))
        {
            error = "That sound already exists. Choose another name.";
            return null;
        }
        const(ubyte)[] bytes;
        if (source.length)
        {
            bytes = validatedSound(source, error);
            if (!bytes.length) return null;
        }
        else
            bytes = soundWave(whale);

        JSONValue manifest;
        JsonLayout layout;
        bool enable;
        if (!readEditableManifest(manifestPath, manifest, error, &layout) ||
            !ensureCapability(manifest, audioCapability, enable, error))
            return null;
        mkdirRecurse(folder);
        import std.stdio : File;
        if (watch !is null)
        {
            watch(path);
            if (enable) watch(manifestPath);
        }
        auto output = File(path, "wbx");
        scope (failure)
        {
            output.close();
            remove(path);
        }
        output.rawWrite(bytes);
        output.close();
        if (enable)
            write(manifestPath, prettyJson(manifest, "", &layout) ~ "\n");
        return "content://@audio:" ~ file;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return null;
    }
}

/// Audio asset references (`content://@audio:...`) available beneath `sourceRoot/audio`.
string[] projectAudioResources(string sourceRoot)
{
    import std.path : extension;
    string folder = buildPath(sourceRoot, "audio");
    string[] result;
    if (sourceRoot.length == 0 || !exists(folder) || !isDir(folder))
    {
        return result;
    }
    foreach (entry; dirEntries(folder, SpanMode.depth))
    {
        if (!entry.isFile)
        {
            continue;
        }
        string ext = entry.name.extension.toLower;
        if (soundExtensions.canFind(ext))
        {
            string rel = relativePath(entry.name, folder).replace("\\", "/");
            result ~= "content://@audio:" ~ rel;
        }
    }
    result.sort();
    return result;
}

/// Declared state targets available without scripts: manifest settings (`setting:<id>`), domain
/// state flags (`domain:<id>:paused`, `domain:<id>:timeScale`), and any `state:<key>` already
/// referenced by the project.
string[] projectStateTargets(string sourceRoot)
{
    string[] result = [
        "setting:audio.masterVolume",
        "setting:audio.masterMuted",
        "setting:audio.group.music",
        "setting:audio.group.effects",
        "setting:audio.group.voice",
        "setting:audio.group.ambient",
        "setting:audio.group.ui",
        "setting:window.fullscreen",
        "setting:window.maximized",
        "setting:graphics.vsync",
        "setting:graphics.renderScale",
        "setting:graphics.shadowsEnabled",
        "setting:graphics.qualityPreset",
        "setting:runtime.frameRateLimit",
        "setting:ui.theme",
        "setting:ui.scale",
        "setting:ui.textScale",
        "setting:ui.reducedMotion",
        "setting:ui.animationsEnabled",
        "setting:accessibility.subtitles",
        "setting:accessibility.captions",
        "setting:accessibility.subtitleScale",
    ];
    JSONValue manifest;
    string error;
    if (sourceRoot.length != 0 && readJsonObject(buildPath(sourceRoot, "manifest.json"), manifest, error))
    {
        if (auto settings = "settings" in manifest)
        {
            if (settings.type == JSONType.array)
            {
                foreach (ref entry; settings.array)
                {
                    if (entry.type != JSONType.object)
                    {
                        continue;
                    }
                    string id = jsonText(entry, "identifier", "");
                    if (id.length != 0)
                    {
                        string target = "setting:" ~ id;
                        if (!result.canFind(target))
                        {
                            result ~= target;
                        }
                    }
                }
            }
        }
    }
    foreach (domainId; projectSceneDomains(sourceRoot))
    {
        foreach (prop; ["paused", "timeScale"])
        {
            string target = "domain:" ~ domainId ~ ":" ~ prop;
            if (!result.canFind(target))
            {
                result ~= target;
            }
        }
    }
    result.sort();
    return result;
}

/// A UI handler declared in a project script descriptor (`script/*.json`).
struct RegisteredScriptHandler
{
    string scriptIdentifier;
    string descriptorPath;
    string scriptRelative;
    string handlerName;
    bool inManifest;
    bool scriptExists;
    /// False when the script source could be inspected and the function is missing or renamed.
    bool functionExists = true;
    /// False when the function exists with parameters (UI handlers must take zero arguments).
    bool compatible = true;
    bool hasUiSurface = true;
}

private string scriptSubPath(string scriptRelative)
{
    string normalized = scriptRelative.replace("\\", "/");
    foreach (prefix; ["project/game/script/", "game://@script:", "content://@script:", "@script:", "script/"])
    {
        if (normalized.startsWith(prefix))
        {
            return normalized[prefix.length .. $];
        }
    }
    return normalized;
}

private bool scriptRefListed(const string[] scripts, string identifier)
{
    string reference = "@script:" ~ identifier;
    return scripts.canFind(reference) || scripts.canFind("game://" ~ reference) ||
        scripts.canFind("content://" ~ reference);
}

/// The function name of a callback, without the class that a JAR callback names as `Class#method`.
string callbackFunction(string callback)
{
    return callback[callback.indexOf('#') + 1 .. $];
}

private bool inspectScriptHandler(string scriptPath, string handlerName,
    out bool functionExists, out bool compatible)
{
    functionExists = true;
    compatible = true;
    if (!exists(scriptPath) || !isFile(scriptPath))
    {
        functionExists = false;
        compatible = false;
        return false;
    }
    ScriptSyntax language;
    if (!languageForPath(scriptPath, language) || language.id == "webassembly")
    {
        return true;
    }
    try
    {
        auto functions = discoverScriptFunctions(language, readText(scriptPath));
        foreach (fn; functions)
        {
            if (fn.name == handlerName)
            {
                functionExists = true;
                compatible = fn.compatible;
                return compatible;
            }
        }
        functionExists = false;
        compatible = false;
        return false;
    }
    catch (Exception)
    {
        return true;
    }
}

/// Returns all declared handlers across scripts listed in `manifest.json`, with existence and
/// zero-argument compatibility checked against the saved script files.
RegisteredScriptHandler[] projectGameHandlers(string sourceRoot)
{
    JSONValue manifest;
    string error;
    string folder = buildPath(sourceRoot, "script");
    if (!exists(folder) || !isDir(folder) || !readJsonObject(buildPath(sourceRoot, "manifest.json"), manifest, error))
    {
        return null;
    }
    string[] scripts = jsonTexts(manifest, "scripts");
    if (scripts.length == 0)
    {
        return null;
    }
    RegisteredScriptHandler[] result;
    foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
    {
        JSONValue script;
        if (!entry.isFile || !readJsonObject(entry.name, script, error))
        {
            continue;
        }
        string identifier = jsonText(script, "identifier",
            stripExtension(relativePath(entry.name, folder)).replace("\\", "/"));
        if (!scriptRefListed(scripts, identifier))
        {
            continue;
        }
        string program = jsonText(script, "source", jsonText(script, "resource", ""));
        if (program.startsWith("game://"))
        {
            program = program["game://".length .. $];
        }
        string path = contentPath(sourceRoot, program);
        bool scriptExists = path.length != 0 && exists(path) && isFile(path);
        string[] surfaces = jsonTexts(script, "requiredSurfaces");
        bool hasUiSurface = surfaces.length == 0 || surfaces.canFind("ui");
        string relPath = scriptExists ? "project/game/script/" ~ scriptSubPath(program) : program;
        foreach (name; jsonTexts(script, "handlers"))
        {
            RegisteredScriptHandler item;
            item.scriptIdentifier = identifier;
            item.descriptorPath = entry.name;
            item.scriptRelative = relPath;
            item.handlerName = name;
            item.inManifest = true;
            item.scriptExists = scriptExists;
            item.hasUiSurface = hasUiSurface;
            if (scriptExists)
            {
                inspectScriptHandler(path, callbackFunction(name), item.functionExists, item.compatible);
            }
            else
            {
                item.functionExists = false;
                item.compatible = false;
            }
            result ~= item;
        }
    }
    result.sort!((a, b) => a.scriptIdentifier == b.scriptIdentifier
        ? a.handlerName < b.handlerName : a.scriptIdentifier < b.scriptIdentifier);
    return result;
}

private ButtonAction[] gameHandlerActions(string sourceRoot)
{
    ButtonAction[] handlers;
    foreach (item; projectGameHandlers(sourceRoot))
    {
        if (item.scriptExists && item.functionExists && item.compatible)
        {
            handlers ~= ButtonAction("handler", item.scriptIdentifier, item.handlerName);
        }
    }
    return handlers;
}

private bool readJsonOrdered(string path, out JSONValue root, out string rawText, out string error)
{
    if (!exists(path) || !isFile(path))
    {
        error = "Missing file: " ~ path;
        return false;
    }
    try
    {
        rawText = readText(path);
        root = parseJSON(rawText, JSONOptions.preserveObjectOrder);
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

private bool writeJsonOrdered(string path, const JSONValue root, string originalText, out string error)
{
    try
    {
        string parent = dirName(path);
        if (!exists(parent))
        {
            mkdirRecurse(parent);
        }
        JsonLayout layout = originalText.length != 0 ? JsonLayout.of(originalText) : JsonLayout.init;
        write(path, prettyJson(root, "", originalText.length != 0 ? &layout : null) ~ "\n");
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

/// Finds the descriptor whose `source` or `resource` is `scriptRelative` (if any), its identifier, declared handlers,
/// whether it is listed in `manifest.json`, and whether its `requiredSurfaces` allows UI.
bool findScriptDescriptor(string projectRoot, string scriptRelative,
    out string descriptorPath, out string scriptIdentifier, out string[] handlers,
    out bool inManifest, out bool hasUiSurface)
{
    descriptorPath = null;
    scriptIdentifier = null;
    handlers = null;
    inManifest = false;
    hasUiSurface = true;
    string sourceRoot = dirName(manifestFile(projectRoot));
    string folder = buildPath(sourceRoot, "script");
    if (!exists(folder) || !isDir(folder))
    {
        return false;
    }
    string subPath = scriptSubPath(scriptRelative);
    string[] expectedRefs = ["game://@script:" ~ subPath, "content://@script:" ~ subPath, "@script:" ~ subPath];
    JSONValue manifest;
    string err;
    string[] manifestScripts = readJsonObject(buildPath(sourceRoot, "manifest.json"), manifest, err)
        ? jsonTexts(manifest, "scripts") : null;
    foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
    {
        if (!entry.isFile)
        {
            continue;
        }
        JSONValue script;
        if (!readJsonObject(entry.name, script, err))
        {
            continue;
        }
        // A compiled script runs from `resource` and is edited in `source`.
        string resource = jsonText(script, "source", jsonText(script, "resource", "")).replace("\\", "/");
        if (!expectedRefs.canFind(resource))
        {
            continue;
        }
        descriptorPath = entry.name;
        scriptIdentifier = jsonText(script, "identifier",
            stripExtension(relativePath(entry.name, folder)).replace("\\", "/"));
        handlers = jsonTexts(script, "handlers");
        inManifest = scriptRefListed(manifestScripts, scriptIdentifier);
        string[] surfaces = jsonTexts(script, "requiredSurfaces");
        hasUiSurface = surfaces.length == 0 || surfaces.canFind("ui");
        return true;
    }
    return false;
}

/// Registers a zero-argument function from `scriptRelative` as a UI handler, creating or updating
/// its descriptor JSON and adding the script reference to `manifest.json` while preserving all
/// other manifest and descriptor fields.
bool registerScriptHandler(string projectRoot, string scriptRelative, string rawHandlerName,
    out string scriptIdentifier, out string error)
{
    scriptIdentifier = null;
    string handlerName = rawHandlerName.strip;
    if (projectRoot.length == 0 || !exists(projectRoot) || !isDir(projectRoot))
    {
        error = "Open a project before registering a handler.";
        return false;
    }
    string sourceRoot = dirName(manifestFile(projectRoot));
    string manifestPath = manifestFile(projectRoot);
    JSONValue manifest;
    string manifestRaw;
    if (!readJsonOrdered(manifestPath, manifest, manifestRaw, error))
    {
        error = "Could not read manifest.json: " ~ error;
        return false;
    }
    string subPath = scriptSubPath(scriptRelative);
    string scriptsRoot = buildNormalizedPath(sourceRoot, "script");
    string scriptPath = buildNormalizedPath(scriptsRoot, subPath);
    if (subPath.length == 0 || (!scriptPath.startsWith(scriptsRoot ~ "/") &&
        !scriptPath.startsWith(scriptsRoot ~ "\\")) || !exists(scriptPath) || !isFile(scriptPath))
    {
        error = "Select a saved script file under project/game/script/.";
        return false;
    }
    string lower = baseName(scriptPath).toLower();
    if (isScriptBuildName(lower) || lower.endsWith(".x3d") || lower.endsWith(".x3dv"))
    {
        error = "UI handlers cannot be registered on build scripts or embedded documents.";
        return false;
    }
    ScriptSyntax language;
    if (!languageForPath(scriptPath, language))
    {
        error = "Unsupported script file type.";
        return false;
    }
    if (language.embedAdapter.length == 0)
    {
        error = language.displayName ~ " scripts must be compiled to WebAssembly first. " ~
            "Register the exported handler from the compiled .wasm module.";
        return false;
    }
    if (!validHandlerName(handlerName))
    {
        error = "Enter a valid function name (letters, digits, and underscores, not starting with a digit).";
        return false;
    }
    bool functionExists = true;
    bool compatible = true;
    if (language.id != "webassembly")
    {
        string source;
        try
        {
            source = readText(scriptPath);
        }
        catch (Exception ex)
        {
            error = "Could not read " ~ scriptRelative ~ ": " ~ ex.msg;
            return false;
        }
        auto functions = discoverScriptFunctions(language, source);
        functionExists = false;
        size_t paramCount = 0;
        foreach (fn; functions)
        {
            if (fn.name == handlerName)
            {
                functionExists = true;
                compatible = fn.compatible;
                paramCount = fn.parameterCount;
                break;
            }
        }
        if (!functionExists)
        {
            error = "Function '" ~ handlerName ~ "' was not found in " ~ scriptRelative ~
                ". Save the script and try again.";
            return false;
        }
        if (!compatible)
        {
            error = "Function '" ~ handlerName ~ "' takes " ~ paramCount.to!string ~
                (paramCount == 1 ? " argument" : " arguments") ~
                "; UI handlers must take zero arguments.";
            return false;
        }
    }

    string descriptorPath;
    string[] existingHandlers;
    bool inManifest;
    bool hasUiSurface;
    bool found = findScriptDescriptor(projectRoot, scriptRelative, descriptorPath,
        scriptIdentifier, existingHandlers, inManifest, hasUiSurface);
    JSONValue descriptor;
    string descriptorRaw;
    if (found)
    {
        if (!readJsonOrdered(descriptorPath, descriptor, descriptorRaw, error))
        {
            error = "Could not read script descriptor: " ~ error;
            return false;
        }
        string entryClass = jsonText(descriptor, "entryClass", "");
        if (language.compilesToBytecode)
        {
            if (entryClass.length == 0)
            {
                error = "Choose the compiled class or JAR and attach this script before registering a handler.";
                return false;
            }
            if (isJavaArchive(jsonText(descriptor, "resource", "")))
            {
                handlerName = entryClass ~ "#" ~ handlerName;
            }
        }
        if (existingHandlers.canFind(handlerName))
        {
            error = "Handler '" ~ handlerName ~ "' is already registered for '" ~ scriptIdentifier ~ "'.";
            return false;
        }
        JSONValue[] updated;
        if (auto field = member(descriptor, "handlers"))
        {
            if (field.type != JSONType.array)
            {
                error = "Descriptor field 'handlers' must be an array.";
                return false;
            }
            updated = field.array.dup;
        }
        updated ~= JSONValue(handlerName);
        setMember(descriptor, "handlers", JSONValue(updated));
    }
    else
    {
        if (language.compilesToBytecode)
        {
            error = "Choose the compiled class or JAR and attach this script before registering a handler.";
            return false;
        }
        string stem = stripExtension(baseName(subPath));
        descriptorPath = buildNormalizedPath(scriptsRoot, stem ~ ".json");
        if (exists(descriptorPath))
        {
            error = "A descriptor already exists at project/game/script/" ~ stem ~
                ".json for a different script.";
            return false;
        }
        scriptIdentifier = stem;
        descriptor = parseJSON("{}", JSONOptions.preserveObjectOrder);
        setMember(descriptor, "identifier", JSONValue(scriptIdentifier));
        setMember(descriptor, "resource", JSONValue("game://@script:" ~ subPath));
        setMember(descriptor, "language", JSONValue(language.embedAdapter));
        setMember(descriptor, "requiredSurfaces", JSONValue([JSONValue("ui")]));
        setMember(descriptor, "handlers", JSONValue([JSONValue(handlerName)]));
    }

    if (!writeJsonOrdered(descriptorPath, descriptor, descriptorRaw, error))
    {
        error = "Could not write script descriptor: " ~ error;
        return false;
    }

    if (!inManifest)
    {
        JSONValue[] scriptsArray;
        if (auto field = member(manifest, "scripts"))
        {
            if (field.type != JSONType.array)
            {
                error = "Manifest field 'scripts' must be an array.";
                return false;
            }
            scriptsArray = field.array.dup;
        }
        scriptsArray ~= JSONValue("@script:" ~ scriptIdentifier);
        setMember(manifest, "scripts", JSONValue(scriptsArray));
        if (!writeJsonOrdered(manifestPath, manifest, manifestRaw, error))
        {
            error = "Could not update manifest.json: " ~ error;
            return false;
        }
    }
    error = null;
    return true;
}

/// Removes `handlerName` from the descriptor referencing `scriptRelative`, preserving all other
/// descriptor and manifest fields.
bool unregisterScriptHandler(string projectRoot, string scriptRelative, string handlerName,
    out string error)
{
    string target = handlerName.strip;
    if (projectRoot.length == 0 || target.length == 0)
    {
        error = "Select a registered handler to unregister.";
        return false;
    }
    string descriptorPath;
    string scriptIdentifier;
    string[] existingHandlers;
    bool inManifest;
    bool hasUiSurface;
    if (!findScriptDescriptor(projectRoot, scriptRelative, descriptorPath,
        scriptIdentifier, existingHandlers, inManifest, hasUiSurface))
    {
        error = "No script descriptor references " ~ scriptRelative ~ ".";
        return false;
    }
    JSONValue descriptor;
    string descriptorRaw;
    if (!readJsonOrdered(descriptorPath, descriptor, descriptorRaw, error))
    {
        error = "Could not read script descriptor: " ~ error;
        return false;
    }
    auto field = member(descriptor, "handlers");
    if (field is null || field.type != JSONType.array)
    {
        error = "Handler '" ~ target ~ "' is not registered.";
        return false;
    }
    JSONValue[] kept;
    bool removed = false;
    foreach (entry; field.array)
    {
        if (entry.type == JSONType.string && (entry.str == target || callbackFunction(entry.str) == target))
        {
            removed = true;
            continue;
        }
        kept ~= entry;
    }
    if (!removed)
    {
        error = "Handler '" ~ target ~ "' is not registered.";
        return false;
    }
    if (kept.length != 0)
    {
        setMember(descriptor, "handlers", JSONValue(kept));
    }
    else
    {
        removeMember(descriptor, "handlers");
    }
    return writeJsonOrdered(descriptorPath, descriptor, descriptorRaw, error);
}

private bool isJavaArchive(string path)
{
    return path.toLower().endsWith(".jar");
}

/// A compiled class or JAR under `project/game/script/` and the public classes a script can start from.
struct ScriptArtifact
{
    /// Path beneath `project/game/script/`.
    string path;
    string[] entryClasses;
    /// Why the file cannot be used, or empty.
    string problem;
}

/// Lists the project's compiled Java artifacts, JARs first. `script/src/` holds build inputs, which are not cooked.
ScriptArtifact[] listScriptArtifacts(string projectRoot)
{
    ScriptArtifact[] artifacts;
    string folder = projectRoot.length == 0 ? null : buildPath(dirName(manifestFile(projectRoot)), "script");
    if (folder.length == 0 || !exists(folder) || !isDir(folder))
    {
        return artifacts;
    }
    foreach (entry; dirEntries(folder, SpanMode.depth))
    {
        ScriptArtifact artifact;
        artifact.path = relativePath(entry.name, folder).replace("\\", "/");
        string lower = artifact.path.toLower();
        if (!entry.isFile || artifact.path.startsWith("src/") || !(lower.endsWith(".jar") || lower.endsWith(".class")))
        {
            continue;
        }
        JavaClass[] classes;
        bool isArchive;
        if (readScriptArtifact(entry.name, classes, isArchive, artifact.problem))
        {
            foreach (found; classes)
            {
                if (found.isPublic)
                {
                    artifact.entryClasses ~= found.name;
                }
            }
        }
        artifacts ~= artifact;
    }
    artifacts.sort!((a, b) => isJavaArchive(a.path) == isJavaArchive(b.path)
        ? a.path < b.path : isJavaArchive(a.path));
    return artifacts;
}

private bool readScriptArtifact(string path, out JavaClass[] classes, out bool isArchive, out string error)
{
    try
    {
        return readJavaArtifact(cast(const(ubyte)[]) read(path), classes, isArchive, error);
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

/// The artifact and entry class saved for the script at `scriptRelative`, or null for each that is not set.
void savedScriptArtifact(string projectRoot, string scriptRelative, out string artifact, out string entryClass)
{
    JSONValue descriptor;
    if (readScriptDescriptor(projectRoot, scriptRelative, descriptor))
    {
        string resource = scriptSubPath(jsonText(descriptor, "resource", ""));
        if (resource.toLower().endsWith(".jar") || resource.toLower().endsWith(".class"))
        {
            artifact = resource;
        }
        entryClass = jsonText(descriptor, "entryClass", null);
    }
}

private bool readScriptDescriptor(string projectRoot, string scriptRelative, out JSONValue descriptor)
{
    string path;
    string identifier;
    string[] handlers;
    bool inManifest;
    bool hasUiSurface;
    string raw;
    string error;
    return projectRoot.length != 0 && findScriptDescriptor(projectRoot, scriptRelative, path, identifier,
        handlers, inManifest, hasUiSurface) && readJsonOrdered(path, descriptor, raw, error);
}

/// Points `descriptor` at a compiled artifact and names the entry class of its callbacks, after
/// checking that the artifact holds every callback. `source` keeps the file the script is edited in.
private bool setScriptArtifact(ref JSONValue descriptor, string scriptsRoot, string source, string artifact,
    string entryClass, out string error)
{
    if (artifact.length == 0 || entryClass.length == 0)
    {
        error = "Compile this script, then choose its class or JAR and its entry class before attaching it.";
        return false;
    }
    JavaClass[] classes;
    bool isArchive;
    if (!readScriptArtifact(buildPath(scriptsRoot, artifact), classes, isArchive, error))
    {
        error = artifact ~ ": " ~ error ~ ".";
        return false;
    }
    string previousClass = jsonText(descriptor, "entryClass", "");
    string qualified(string callback)
    {
        ptrdiff_t separator = callback.indexOf('#');
        if (separator >= 0 && callback[0 .. separator] != previousClass)
        {
            return callback;
        }
        return isArchive ? entryClass ~ "#" ~ callbackFunction(callback) : callbackFunction(callback);
    }

    auto entryPoints = member(descriptor, "entryPoints");
    if (entryPoints !is null && entryPoints.type == JSONType.object)
    {
        JSONValue updated = *entryPoints;
        foreach (phase; ["initialize", "activate", "update", "pause", "resume", "deactivate", "destroy"])
        {
            string callback = jsonText(updated, phase, "");
            if (callback.length == 0)
            {
                continue;
            }
            callback = qualified(callback);
            if (!resolveJavaEntry(classes, isArchive, callback, 3, error))
            {
                error = artifact ~ ": " ~ error ~ ". Rebuild it or choose another entry class.";
                return false;
            }
            setMember(updated, phase, JSONValue(callback));
        }
        setMember(descriptor, "entryPoints", updated);
    }
    JSONValue[] handlers;
    foreach (name; jsonTexts(descriptor, "handlers"))
    {
        string handler = qualified(name);
        if (!resolveJavaEntry(classes, isArchive, handler, 0, error))
        {
            error = artifact ~ ": " ~ error ~ ". Rebuild it or choose another entry class.";
            return false;
        }
        handlers ~= JSONValue(handler);
    }
    if (handlers.length != 0)
    {
        setMember(descriptor, "handlers", JSONValue(handlers));
    }
    setMember(descriptor, "source", JSONValue("game://@script:" ~ source));
    setMember(descriptor, "resource", JSONValue("game://@script:" ~ artifact));
    setMember(descriptor, "entryClass", JSONValue(entryClass));
    setMember(descriptor, "compiled", JSONValue(true));
    return true;
}

/// Reads the API names that the script at `scriptRelative` requests. False when it has no descriptor yet.
bool scriptRequestedApis(string projectRoot, string scriptRelative, out string[] apis)
{
    JSONValue descriptor;
    if (!readScriptDescriptor(projectRoot, scriptRelative, descriptor))
    {
        return false;
    }
    apis = jsonTexts(descriptor, "requiredSurfaces");
    return true;
}

/// The APIs of modules, such as diagnostics, that the script at `scriptRelative` requests by name.
string[] scriptRequestedNamedApis(string projectRoot, string scriptRelative)
{
    JSONValue descriptor;
    return readScriptDescriptor(projectRoot, scriptRelative, descriptor) ?
        jsonTexts(descriptor, "requiredNamedSurfaces") : null;
}

/// Adds `api` to or removes it from the APIs that the script at `scriptRelative` requests.
bool requestScriptApi(string projectRoot, string scriptRelative, string api, bool requested, out string error)
{
    string path;
    string identifier;
    string[] handlers;
    bool inManifest;
    bool hasUiSurface;
    if (projectRoot.length == 0 || !findScriptDescriptor(projectRoot, scriptRelative, path, identifier,
        handlers, inManifest, hasUiSurface))
    {
        error = "Attach this script before choosing its APIs.";
        return false;
    }
    JSONValue descriptor;
    string raw;
    if (!readJsonOrdered(path, descriptor, raw, error))
    {
        return false;
    }
    JSONValue[] apis;
    foreach (name; jsonTexts(descriptor, "requiredSurfaces"))
    {
        if (name != api)
        {
            apis ~= JSONValue(name);
        }
    }
    if (requested)
    {
        apis ~= JSONValue(api);
    }
    setMember(descriptor, "requiredSurfaces", JSONValue(apis));
    return writeJsonOrdered(path, descriptor, raw, error);
}

/// The size of the window the Player opens for the project's game, in logical pixels.
void readGameWindowSize(string projectRoot, out uint width, out uint height)
{
    width = 1280;
    height = 720;
    string folder = projectRoot.length == 0 ? null : buildPath(dirName(manifestFile(projectRoot)), "configuration");
    if (folder is null || !exists(folder) || !isDir(folder))
    {
        return;
    }
    foreach (file; dirEntries(folder, "*.json", SpanMode.depth))
    {
        ConfigurationLayer layer;
        string error;
        try
        {
            if (!file.isFile || !parseConfigurationLayerJson(readText(file.name), "game",
                ConfigurationScope.gameDeveloper, layer, error) || layer.scopeLevel != ConfigurationScope.gameDeveloper)
            {
                continue;
            }
        }
        catch (Exception)
        {
            continue;
        }
        foreach (entry; layer.entries)
        {
            ulong value = entry.value.kind == PropertyValueKind.unsignedInteger ? entry.value.unsignedValue :
                entry.value.kind == PropertyValueKind.signedInteger && entry.value.signedValue > 0 ?
                    entry.value.signedValue : 0;
            if (value < 64 || value > 16384)
            {
                continue;
            }
            if (entry.identifier == settingWindowWidth)
            {
                width = cast(uint) value;
            }
            else if (entry.identifier == settingWindowHeight)
            {
                height = cast(uint) value;
            }
        }
    }
}

/// The `scripting.api.*` settings that the project's game sets, by API name.
bool[string] projectScriptApis(string projectRoot)
{
    try
    {
        return projectRoot.length == 0 ? null : readScriptApiSettings(dirName(manifestFile(projectRoot)));
    }
    catch (Exception)
    {
        return null;
    }
}

/// Allows or refuses `api` for every script of the project's game by setting `scripting.api.<api>`.
/// The setting changes where the game developer configuration already has it, or is added there.
bool allowScriptApi(string projectRoot, string api, bool allowed, out string error)
{
    string folder = buildPath(dirName(manifestFile(projectRoot)), "configuration");
    string setting = scriptingApiSettingPrefix ~ api;
    string[] files;
    if (exists(folder) && isDir(folder))
    {
        foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
        {
            JSONValue layer;
            if (entry.isFile && readJsonObject(entry.name, layer, error) &&
                jsonText(layer, "scopeLevel", jsonText(layer, "scope", "gameDeveloper")).toLower() == "gamedeveloper")
            {
                files ~= entry.name;
            }
        }
    }
    files.sort();
    string[] holders;
    foreach (file; files)
    {
        JSONValue layer;
        if (readJsonObject(file, layer, error))
        {
            auto entries = "entries" in layer;
            if (entries !is null && entries.type == JSONType.object && setting in entries.object)
            {
                holders ~= file;
            }
        }
    }
    if (holders.length == 0)
    {
        holders = [files.length != 0 ? files[0] : buildPath(folder, "game-defaults.json")];
    }
    foreach (file; holders)
    {
        JSONValue layer = parseJSON(`{"scopeLevel": "gameDeveloper", "sourceIdentifier": "game-defaults"}`,
            JSONOptions.preserveObjectOrder);
        string raw;
        if (exists(file) && !readJsonOrdered(file, layer, raw, error))
        {
            return false;
        }
        JSONValue entries = parseJSON("{}", JSONOptions.preserveObjectOrder);
        if (auto existing = member(layer, "entries"))
        {
            if (existing.type != JSONType.object)
            {
                error = "Set " ~ setting ~ " in " ~ baseName(file) ~ ". Its entries are a list, which Designer does not edit.";
                return false;
            }
            entries = *existing;
        }
        setMember(entries, setting, JSONValue(allowed));
        setMember(layer, "entries", entries);
        if (!writeJsonOrdered(file, layer, raw, error))
        {
            return false;
        }
    }
    error = null;
    return true;
}

enum ScriptAttachmentKind
{
    game,
    domain,
    entity,
}

/// One target in the project where a gameplay script (`@script:<id>`) can be attached.
struct ScriptAttachmentTarget
{
    ScriptAttachmentKind kind;
    string label;
    string domainIdentifier;
    string prefabPath;
    string prefabIdentifier;
    string localId;
}

/// Lists every attachable target in `projectRoot`: the game manifest, each startup domain, and
/// every entity in every prefab under `project/game/prefab/`.
ScriptAttachmentTarget[] listScriptAttachmentTargets(string projectRoot)
{
    ScriptAttachmentTarget[] targets;
    if (projectRoot.length == 0)
    {
        return targets;
    }
    string manifestPath = manifestFile(projectRoot);
    string sourceRoot = dirName(manifestPath);
    JSONValue manifest;
    string manifestRaw;
    string error;
    if (!exists(manifestPath) || !readJsonOrdered(manifestPath, manifest, manifestRaw, error))
    {
        return targets;
    }
    ScriptAttachmentTarget gameTarget;
    gameTarget.kind = ScriptAttachmentKind.game;
    gameTarget.label = "Game (manifest.json)";
    targets ~= gameTarget;

    if (auto domains = member(manifest, "startupDomains"))
    {
        if (domains.type == JSONType.array)
        {
            foreach (domain; domains.array)
            {
                if (domain.type != JSONType.object)
                {
                    continue;
                }
                string domainId = jsonText(domain, "identifier", "");
                if (domainId.length == 0)
                {
                    continue;
                }
                ScriptAttachmentTarget target;
                target.kind = ScriptAttachmentKind.domain;
                target.domainIdentifier = domainId;
                target.label = "Domain: " ~ domainId;
                targets ~= target;
            }
        }
    }

    string prefabDir = buildPath(sourceRoot, "prefab");
    if (exists(prefabDir) && isDir(prefabDir))
    {
        string[] prefabFiles;
        foreach (entry; dirEntries(prefabDir, "*.json", SpanMode.depth))
        {
            if (entry.isFile)
            {
                prefabFiles ~= entry.name;
            }
        }
        prefabFiles.sort();
        foreach (path; prefabFiles)
        {
            JSONValue prefab;
            if (!readOrderedPrefab(path, prefab, error))
            {
                continue;
            }
            string prefabId = jsonText(prefab, "identifier",
                stripExtension(relativePath(path, prefabDir)).replace("\\", "/"));
            auto entities = member(prefab, "entities");
            if (entities is null || entities.type != JSONType.array)
            {
                continue;
            }
            foreach (entity; entities.array)
            {
                if (entity.type != JSONType.object)
                {
                    continue;
                }
                string localId = jsonText(entity, "localId", "");
                if (localId.length == 0)
                {
                    continue;
                }
                string name = jsonText(entity, "name", "");
                ScriptAttachmentTarget target;
                target.kind = ScriptAttachmentKind.entity;
                target.prefabPath = path;
                target.prefabIdentifier = prefabId;
                target.localId = localId;
                target.label = "Entity: " ~ prefabId ~ " / " ~ (name.length != 0 ? name : localId);
                targets ~= target;
            }
        }
    }
    return targets;
}

/// Lists every game, domain, or entity target where the script at `scriptRelative` is attached.
ScriptAttachmentTarget[] listScriptAttachments(string projectRoot, string scriptRelative)
{
    string descriptorPath;
    string scriptIdentifier;
    string[] handlers;
    bool inManifest;
    bool hasUiSurface;
    if (!findScriptDescriptor(projectRoot, scriptRelative, descriptorPath,
        scriptIdentifier, handlers, inManifest, hasUiSurface))
    {
        return null;
    }
    string sourceRoot = dirName(manifestFile(projectRoot));
    JSONValue manifest;
    string manifestRaw;
    string error;
    if (!readJsonOrdered(buildPath(sourceRoot, "manifest.json"), manifest, manifestRaw, error))
    {
        return null;
    }
    ScriptAttachmentTarget[] attached;
    if (scriptRefListed(jsonTexts(manifest, "scripts"), scriptIdentifier))
    {
        ScriptAttachmentTarget gameTarget;
        gameTarget.kind = ScriptAttachmentKind.game;
        gameTarget.label = "Game (manifest.json)";
        attached ~= gameTarget;
    }
    if (auto domains = member(manifest, "startupDomains"))
    {
        if (domains.type == JSONType.array)
        {
            foreach (domain; domains.array)
            {
                if (domain.type != JSONType.object)
                {
                    continue;
                }
                string domainId = jsonText(domain, "identifier", "");
                if (domainId.length != 0 && scriptRefListed(jsonTexts(domain, "scripts"), scriptIdentifier))
                {
                    ScriptAttachmentTarget target;
                    target.kind = ScriptAttachmentKind.domain;
                    target.domainIdentifier = domainId;
                    target.label = "Domain: " ~ domainId;
                    attached ~= target;
                }
            }
        }
    }
    string prefabDir = buildPath(sourceRoot, "prefab");
    if (exists(prefabDir) && isDir(prefabDir))
    {
        string[] prefabFiles;
        foreach (entry; dirEntries(prefabDir, "*.json", SpanMode.depth))
        {
            if (entry.isFile)
            {
                prefabFiles ~= entry.name;
            }
        }
        prefabFiles.sort();
        foreach (path; prefabFiles)
        {
            JSONValue prefab;
            if (!readOrderedPrefab(path, prefab, error))
            {
                continue;
            }
            string prefabId = jsonText(prefab, "identifier",
                stripExtension(relativePath(path, prefabDir)).replace("\\", "/"));
            auto entities = member(prefab, "entities");
            if (entities is null || entities.type != JSONType.array)
            {
                continue;
            }
            foreach (entity; entities.array)
            {
                if (entity.type != JSONType.object)
                {
                    continue;
                }
                string localId = jsonText(entity, "localId", "");
                if (localId.length != 0 && scriptRefListed(jsonTexts(entity, "scripts"), scriptIdentifier))
                {
                    string name = jsonText(entity, "name", "");
                    ScriptAttachmentTarget target;
                    target.kind = ScriptAttachmentKind.entity;
                    target.prefabPath = path;
                    target.prefabIdentifier = prefabId;
                    target.localId = localId;
                    target.label = "Entity: " ~ prefabId ~ " / " ~ (name.length != 0 ? name : localId);
                    attached ~= target;
                }
            }
        }
    }
    return attached;
}

/// Something in the project that can react to input actions: a script, a cutscene or a native module.
struct InputConsumerSource
{
    string label;
    /// The project-relative script to open, or null when there is none to open.
    string scriptRelative;
    ScriptAttachmentTarget[] targets;
    ScriptInputUse use;
    /// Why Designer cannot see every action this reads, or null when it can.
    string hidden;
    /// Why this does not receive input yet, or null when it does.
    string blocked;
    /// For a cutscene: what each action does.
    string[string] effects;
}

/// One consumer of an input action, or something that may be one.
struct InputActionConsumer
{
    /// False when Designer cannot tell from the project's files whether this uses the action.
    bool known;
    string label;
    string detail;
    string blocked;
    string scriptRelative;
    size_t line;
    ScriptAttachmentTarget[] targets;
}

/// Reads everything in the project that can react to an input action, without running any of it.
InputConsumerSource[] readInputConsumers(string projectRoot)
{
    InputConsumerSource[] found;
    if (projectRoot.length == 0)
    {
        return found;
    }
    string sourceRoot = dirName(manifestFile(projectRoot));
    FoundScript[] scripts;
    foreach (script; findProjectScripts(projectRoot))
    {
        script.relative = script.relative.replace("\\", "/");
        if (!script.buildScript && !script.embeddedDocument)
        {
            scripts ~= script;
        }
    }
    bool[string] described;
    bool compiledReadsInput;
    string folder = buildPath(sourceRoot, "script");
    bool allowed;
    try
    {
        allowed = readScriptApiSettings(sourceRoot).get("input", false);
    }
    catch (Exception)
    {
    }

    bool readSource(string relative, ref InputConsumerSource consumer, ref ScriptSource[] sources)
    {
        string path = buildPath(projectRoot, relative);
        ScriptSyntax language;
        if (!languageForPath(path, language) || language.id == "webassembly")
        {
            return false;
        }
        try
        {
            sources ~= ScriptSource(relative, language, readText(path));
            described[relative] = true;
            return true;
        }
        catch (Exception)
        {
            consumer.hidden = "Designer could not read " ~ baseName(relative) ~ ".";
            return false;
        }
    }

    string[] descriptors;
    if (exists(folder) && isDir(folder))
    {
        foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
        {
            if (entry.isFile && !relativePath(entry.name, folder).replace("\\", "/").startsWith("src/"))
            {
                descriptors ~= entry.name;
            }
        }
    }
    descriptors.sort();
    foreach (path; descriptors)
    {
        JSONValue script;
        string error;
        InputConsumerSource consumer;
        if (!readJsonObject(path, script, error))
        {
            consumer.label = baseName(path);
            consumer.hidden = "Designer could not read this script definition.";
            found ~= consumer;
            continue;
        }
        string resource = scriptSubPath(jsonText(script, "resource", ""));
        string edited = scriptSubPath(jsonText(script, "source", resource));
        if (edited.length == 0)
        {
            continue;
        }
        string stem = stripExtension(baseName(resource));
        ScriptSource[] sources;
        consumer.label = baseName(edited);
        consumer.scriptRelative = "project/game/script/" ~ edited;
        cast(void) readSource(consumer.scriptRelative, consumer, sources);
        foreach (other; jsonTexts(script, "resources"))
        {
            if (other.canFind("@script:"))
            {
                cast(void) readSource("project/game/script/" ~ scriptSubPath(other), consumer, sources);
            }
        }
        ScriptSyntax language;
        bool compiled = !languageForPath(resource, language) || language.id == "webassembly";
        if (compiled && sources.length == 0)
        {
            foreach (candidate; scripts)
            {
                ScriptSyntax written;
                if (languageForPath(candidate.path, written) && usesScriptBuildScript(written) &&
                    stripExtension(baseName(candidate.path)) == stem &&
                    readSource(candidate.relative, consumer, sources))
                {
                    consumer.scriptRelative = candidate.relative;
                    consumer.label = baseName(candidate.path);
                    break;
                }
            }
        }
        if (compiled)
        {
            consumer.hidden = "It runs from the compiled file " ~ baseName(resource) ~ ", which Designer cannot read.";
        }
        consumer.use = findScriptInputUse(sources);
        consumer.targets = listScriptAttachments(projectRoot, "project/game/script/" ~ edited);
        bool requested = jsonTexts(script, "requiredSurfaces").canFind("input");
        if (!requested)
        {
            consumer.blocked = "It does not request the input API, so it cannot read actions. " ~
                "Request it on the Script page.";
        }
        else if (!allowed)
        {
            consumer.blocked = "The project does not allow the input API, so this script does not start. " ~
                "Choose Allow in project on the Script page.";
        }
        else if (consumer.targets.length == 0)
        {
            consumer.blocked = "It is not attached to an entity, a domain or the game, so it does not run.";
        }
        compiledReadsInput = compiledReadsInput || (compiled && requested);
        found ~= consumer;
    }

    foreach (script; scripts)
    {
        InputConsumerSource consumer;
        ScriptSource[] sources;
        if (script.relative in described || !readSource(script.relative, consumer, sources))
        {
            continue;
        }
        consumer.label = baseName(script.relative);
        consumer.scriptRelative = script.relative;
        consumer.use = findScriptInputUse(sources);
        bool needsBuild = sources[0].language.embedAdapter.length == 0 || sources[0].language.compilesToBytecode;
        consumer.blocked = needsBuild && compiledReadsInput ? "Designer cannot tell which compiled script contains this file." :
            "It is not attached to an entity, a domain or the game, so it does not run.";
        found ~= consumer;
    }

    string cutscenes = buildPath(sourceRoot, "cutscene");
    if (exists(cutscenes) && isDir(cutscenes))
    {
        foreach (entry; dirEntries(cutscenes, "*.json", SpanMode.depth))
        {
            if (!entry.isFile)
            {
                continue;
            }
            JSONValue cutscene;
            string error;
            InputConsumerSource consumer;
            consumer.label = "Cutscene " ~ stripExtension(relativePath(entry.name, cutscenes)).replace("\\", "/");
            if (!readJsonObject(entry.name, cutscene, error))
            {
                consumer.hidden = "Designer could not read this cutscene.";
                found ~= consumer;
                continue;
            }
            static immutable string[2][4] members = [["skipAction", "Skips the cutscene"],
                ["pauseAction", "Pauses the cutscene"], ["resumeAction", "Resumes the cutscene"],
                ["nextAction", "Goes to the next part of the cutscene"]];
            foreach (member; members)
            {
                string action = jsonText(cutscene, member[0], "");
                if (action.length != 0)
                {
                    consumer.effects[action] = action in consumer.effects ?
                        consumer.effects[action] ~ ". " ~ member[1] : member[1];
                }
            }
            if (consumer.effects.length != 0)
            {
                found ~= consumer;
            }
        }
    }

    string modules = buildPath(sourceRoot, "module");
    if (exists(modules) && isDir(modules))
    {
        foreach (entry; dirEntries(modules, SpanMode.depth))
        {
            if (entry.isFile)
            {
                InputConsumerSource consumer;
                consumer.label = "Native module " ~ baseName(entry.name);
                consumer.hidden = "Designer cannot read which actions a native module uses.";
                found ~= consumer;
            }
        }
    }
    return found;
}

/// The consumers of `action` in the input context `context` among `sources`: those that name it first,
/// then those that read actions in a way that Designer cannot follow. None means that nothing in the
/// project uses the action.
InputActionConsumer[] inputActionConsumers(const InputConsumerSource[] sources, string action, string context)
{
    InputActionConsumer[] known;
    InputActionConsumer[] working;
    InputActionConsumer[] possible;
    foreach (source; sources)
    {
        InputActionConsumer consumer;
        consumer.label = source.label;
        consumer.blocked = source.blocked;
        consumer.scriptRelative = source.scriptRelative;
        foreach (target; source.targets)
        {
            consumer.targets ~= target;
        }
        if (auto effect = action in source.effects)
        {
            consumer.known = true;
            consumer.detail = *effect ~ ".";
            working ~= consumer;
            continue;
        }
        string scriptLine(const ScriptActionRead read)
        {
            return (source.scriptRelative == read.relative ? "line " : baseName(read.relative) ~ ", line ") ~
                read.line.to!string;
        }
        ScriptActionRead[] reads;
        size_t events;
        foreach (read; source.use.named)
        {
            if (read.action != action)
            {
                continue;
            }
            if (!reads.canFind(read))
            {
                reads ~= read;
            }
            events += source.use.events.canFind(read);
        }
        if (reads.length != 0)
        {
            reads.sort!((a, b) => a.relative == b.relative ? a.line < b.line : a.relative == source.scriptRelative ||
                (b.relative != source.scriptRelative && a.relative < b.relative));
            consumer.line = reads[0].relative == source.scriptRelative ? reads[0].line : 0;
            string shown;
            foreach (index, read; reads)
            {
                if (index == 3)
                {
                    shown ~= " and " ~ (reads.length - 3).to!string ~ " more";
                    break;
                }
                shown ~= (index == 0 ? "" : index + 1 == reads.length ? " and " : ", ") ~ scriptLine(read);
            }
            consumer.known = events == 0 || source.use.contexts.length == 0 || source.use.contexts.canFind(context);
            consumer.detail = consumer.known ? "Reads this action on " ~ shown ~ "." :
                "Names this action on " ~ shown ~ ", but checks for the context " ~
                source.use.contexts.join(" or ") ~ ".";
            if (!consumer.known)
            {
                possible ~= consumer;
            }
            else if (consumer.blocked.length != 0)
            {
                known ~= consumer;
            }
            else
            {
                working ~= consumer;
            }
            continue;
        }
        // A source that does not receive input matters only when it names the action.
        if (source.blocked.length != 0 || (source.use.computed.length == 0 && source.hidden.length == 0))
        {
            continue;
        }
        if (source.use.computed.length != 0)
        {
            consumer.detail = "Reads an action whose name it works out while running, on " ~
                scriptLine(source.use.computed[0]) ~ ".";
            if (source.use.computed[0].relative == source.scriptRelative)
            {
                consumer.line = source.use.computed[0].line;
            }
            foreach (text; source.use.texts)
            {
                if (text.action == action)
                {
                    consumer.detail ~= " It has the text \"" ~ action ~ "\" on " ~ scriptLine(text) ~ ".";
                    break;
                }
            }
        }
        if (source.hidden.length != 0)
        {
            consumer.detail ~= (consumer.detail.length == 0 ? "" : " ") ~ source.hidden;
        }
        possible ~= consumer;
    }
    return working ~ known ~ possible;
}

/// Creates or updates the script descriptor for `scriptRelative` (merging `entryPoints` and
/// preserving existing descriptor fields) and attaches `@script:<id>` to `target` without
/// clobbering unrelated manifest, domain, or prefab fields. A script that compiles to bytecode runs
/// from `artifact`, a class or JAR beneath `project/game/script/`, and starts in `entryClass`.
bool attachGameplayScript(string projectRoot, string scriptRelative, const ScriptAttachmentTarget target,
    const string[string] entryPoints, out string scriptIdentifier, out string error,
    string artifact = null, string entryClass = null)
{
    scriptIdentifier = null;
    if (projectRoot.length == 0)
    {
        error = "Open a project before attaching a script.";
        return false;
    }
    string manifestPath = manifestFile(projectRoot);
    string sourceRoot = dirName(manifestPath);
    string manifestRaw;
    JSONValue manifest;
    if (!readJsonOrdered(manifestPath, manifest, manifestRaw, error))
    {
        error = "Could not read manifest.json: " ~ error;
        return false;
    }
    string subPath = scriptSubPath(scriptRelative);
    string scriptsRoot = buildNormalizedPath(sourceRoot, "script");
    string scriptPath = buildNormalizedPath(scriptsRoot, subPath);
    if (subPath.length == 0 || (!scriptPath.startsWith(scriptsRoot ~ "/") &&
        !scriptPath.startsWith(scriptsRoot ~ "\\")) || !exists(scriptPath) || !isFile(scriptPath))
    {
        error = "Select a saved script file under project/game/script/.";
        return false;
    }
    string lower = baseName(scriptPath).toLower();
    if (isScriptBuildName(lower) || lower.endsWith(".x3d") || lower.endsWith(".x3dv"))
    {
        error = "Build scripts and embedded documents cannot be attached as gameplay scripts.";
        return false;
    }
    ScriptSyntax language;
    if (!languageForPath(scriptPath, language))
    {
        error = "Unsupported script file type.";
        return false;
    }
    if (language.embedAdapter.length == 0)
    {
        error = language.displayName ~ " scripts must be compiled to WebAssembly first. " ~
            "Attach the compiled .wasm module instead.";
        return false;
    }

    string descriptorPath;
    string[] existingHandlers;
    bool inManifest;
    bool hasUiSurface;
    bool found = findScriptDescriptor(projectRoot, scriptRelative, descriptorPath,
        scriptIdentifier, existingHandlers, inManifest, hasUiSurface);
    JSONValue descriptor;
    string descriptorRaw;
    if (found)
    {
        if (!readJsonOrdered(descriptorPath, descriptor, descriptorRaw, error))
        {
            error = "Could not read script descriptor: " ~ error;
            return false;
        }
    }
    else
    {
        string stem = stripExtension(baseName(subPath));
        descriptorPath = buildNormalizedPath(scriptsRoot, stem ~ ".json");
        if (exists(descriptorPath))
        {
            error = "A descriptor already exists at project/game/script/" ~ stem ~
                ".json for a different script.";
            return false;
        }
        scriptIdentifier = stem;
        descriptor = parseJSON("{}", JSONOptions.preserveObjectOrder);
        setMember(descriptor, "identifier", JSONValue(scriptIdentifier));
        setMember(descriptor, "resource", JSONValue("game://@script:" ~ subPath));
        setMember(descriptor, "language", JSONValue(language.embedAdapter));
        setMember(descriptor, "requiredSurfaces", JSONValue([
            JSONValue("domain"),
            JSONValue("entity"),
            JSONValue("input"),
            JSONValue("scene"),
        ]));
    }
    if (entryPoints.length != 0)
    {
        JSONValue eps = parseJSON("{}", JSONOptions.preserveObjectOrder);
        if (auto existing = member(descriptor, "entryPoints"))
        {
            if (existing.type == JSONType.object)
            {
                eps = *existing;
            }
        }
        foreach (phase, fn; entryPoints)
        {
            if (fn.length != 0 && callbackFunction(jsonText(eps, phase, "")) != fn)
            {
                setMember(eps, phase, JSONValue(fn));
            }
        }
        setMember(descriptor, "entryPoints", eps);
    }
    if (language.compilesToBytecode &&
        !setScriptArtifact(descriptor, scriptsRoot, subPath, artifact, entryClass, error))
    {
        return false;
    }
    if (!writeJsonOrdered(descriptorPath, descriptor, descriptorRaw, error))
    {
        error = "Could not write script descriptor: " ~ error;
        return false;
    }

    string reference = "@script:" ~ scriptIdentifier;
    static bool appendScriptRef(ref JSONValue owner, string reference, string scriptIdentifier, out string err)
    {
        JSONValue[] scriptsArray;
        if (auto field = member(owner, "scripts"))
        {
            if (field.type != JSONType.array)
            {
                err = "Field 'scripts' must be an array.";
                return false;
            }
            scriptsArray = field.array.dup;
        }
        if (scriptRefListed(jsonTexts(owner, "scripts"), scriptIdentifier))
        {
            return true;
        }
        scriptsArray ~= JSONValue(reference);
        setMember(owner, "scripts", JSONValue(scriptsArray));
        return true;
    }

    final switch (target.kind)
    {
        case ScriptAttachmentKind.game:
            if (!appendScriptRef(manifest, reference, scriptIdentifier, error))
            {
                return false;
            }
            return writeJsonOrdered(manifestPath, manifest, manifestRaw, error);
        case ScriptAttachmentKind.domain:
            auto domains = member(manifest, "startupDomains");
            if (domains is null || domains.type != JSONType.array)
            {
                error = "Domain '" ~ target.domainIdentifier ~ "' was not found in manifest.json.";
                return false;
            }
            foreach (ref domain; domains.array)
            {
                if (domain.type == JSONType.object && jsonText(domain, "identifier", "") == target.domainIdentifier)
                {
                    if (!appendScriptRef(domain, reference, scriptIdentifier, error))
                    {
                        return false;
                    }
                    return writeJsonOrdered(manifestPath, manifest, manifestRaw, error);
                }
            }
            error = "Domain '" ~ target.domainIdentifier ~ "' was not found in manifest.json.";
            return false;
        case ScriptAttachmentKind.entity:
            JSONValue prefab;
            string prefabRaw;
            if (!readJsonOrdered(target.prefabPath, prefab, prefabRaw, error))
            {
                error = "Could not read prefab: " ~ error;
                return false;
            }
            JSONValue* entity = findEntity(prefab, target.localId);
            if (entity is null)
            {
                error = "Entity '" ~ target.localId ~ "' was not found in " ~ baseName(target.prefabPath) ~ ".";
                return false;
            }
            if (!appendScriptRef(*entity, reference, scriptIdentifier, error))
            {
                return false;
            }
            return writeJsonOrdered(target.prefabPath, prefab, prefabRaw, error);
    }
}

/// Removes `@script:<id>` (for `scriptRelative`) from `target`, preserving all unrelated fields.
bool detachGameplayScript(string projectRoot, string scriptRelative, const ScriptAttachmentTarget target,
    out string error)
{
    string descriptorPath;
    string scriptIdentifier;
    string[] handlers;
    bool inManifest;
    bool hasUiSurface;
    if (!findScriptDescriptor(projectRoot, scriptRelative, descriptorPath,
        scriptIdentifier, handlers, inManifest, hasUiSurface))
    {
        error = "No script descriptor found for " ~ scriptRelative ~ ".";
        return false;
    }
    string manifestPath = manifestFile(projectRoot);
    static bool removeScriptRef(ref JSONValue owner, string scriptIdentifier, out bool removed, out string err)
    {
        removed = false;
        auto field = member(owner, "scripts");
        if (field is null)
        {
            return true;
        }
        if (field.type != JSONType.array)
        {
            err = "Field 'scripts' must be an array.";
            return false;
        }
        string full = "@script:" ~ scriptIdentifier;
        JSONValue[] kept;
        foreach (entry; field.array)
        {
            if (entry.type == JSONType.string && (entry.str == full || entry.str == scriptIdentifier))
            {
                removed = true;
                continue;
            }
            kept ~= entry;
        }
        if (removed)
        {
            if (kept.length != 0)
            {
                setMember(owner, "scripts", JSONValue(kept));
            }
            else
            {
                removeMember(owner, "scripts");
            }
        }
        return true;
    }

    bool removed;
    final switch (target.kind)
    {
        case ScriptAttachmentKind.game:
            JSONValue manifest;
            string manifestRaw;
            if (!readJsonOrdered(manifestPath, manifest, manifestRaw, error))
            {
                return false;
            }
            if (!removeScriptRef(manifest, scriptIdentifier, removed, error))
            {
                return false;
            }
            if (!removed)
            {
                error = "Script '@script:" ~ scriptIdentifier ~ "' is not attached to Game.";
                return false;
            }
            return writeJsonOrdered(manifestPath, manifest, manifestRaw, error);
        case ScriptAttachmentKind.domain:
            JSONValue manifest;
            string manifestRaw;
            if (!readJsonOrdered(manifestPath, manifest, manifestRaw, error))
            {
                return false;
            }
            auto domains = member(manifest, "startupDomains");
            if (domains is null || domains.type != JSONType.array)
            {
                error = "Domain '" ~ target.domainIdentifier ~ "' was not found in manifest.json.";
                return false;
            }
            foreach (ref domain; domains.array)
            {
                if (domain.type == JSONType.object && jsonText(domain, "identifier", "") == target.domainIdentifier)
                {
                    if (!removeScriptRef(domain, scriptIdentifier, removed, error))
                    {
                        return false;
                    }
                    if (!removed)
                    {
                        error = "Script '@script:" ~ scriptIdentifier ~ "' is not attached to domain '" ~
                            target.domainIdentifier ~ "'.";
                        return false;
                    }
                    return writeJsonOrdered(manifestPath, manifest, manifestRaw, error);
                }
            }
            error = "Domain '" ~ target.domainIdentifier ~ "' was not found in manifest.json.";
            return false;
        case ScriptAttachmentKind.entity:
            JSONValue prefab;
            string prefabRaw;
            if (!readJsonOrdered(target.prefabPath, prefab, prefabRaw, error))
            {
                return false;
            }
            JSONValue* entity = findEntity(prefab, target.localId);
            if (entity is null)
            {
                error = "Entity '" ~ target.localId ~ "' was not found in " ~ baseName(target.prefabPath) ~ ".";
                return false;
            }
            if (!removeScriptRef(*entity, scriptIdentifier, removed, error))
            {
                return false;
            }
            if (!removed)
            {
                error = "Script '@script:" ~ scriptIdentifier ~ "' is not attached to entity '" ~
                    target.localId ~ "'.";
                return false;
            }
            return writeJsonOrdered(target.prefabPath, prefab, prefabRaw, error);
    }
}

/// The startup interface that the Designer manages, among others that the manifest may have.
enum startupInstance = "bluelava.designer.startup";

/// Resolves an interface file to the same identifier the cooker registers.
string interfaceResource(string sourceRoot, string file, out string error)
{
    if (!file.startsWith("ui/"))
    {
        error = "Expected an interface file under ui/.";
        return null;
    }
    string path = buildPath(sourceRoot, file);
    JSONValue document;
    if (!exists(path) || !isFile(path))
    {
        error = "Interface file missing: " ~ file;
        return null;
    }
    if (!readJsonObject(path, document, error))
    {
        return null;
    }
    auto root = "root" in document;
    auto identifier = "identifier" in document;
    if (identifier is null)
    {
        identifier = "id" in document;
    }
    if (root is null || root.type != JSONType.object ||
        (identifier !is null && (identifier.type != JSONType.string || identifier.str.length == 0)))
    {
        error = "Invalid interface in " ~ file ~ ".";
        return null;
    }
    string name = identifier is null ? stripExtension(file["ui/".length .. $]) : identifier.str;
    return "content://@ui:" ~ name;
}

private bool readEditableManifest(string path, out JSONValue manifest, out string error, JsonLayout* layout)
{
    try
    {
        string text = readText(path);
        manifest = parseJSON(text, JSONOptions.preserveObjectOrder);
        if (layout !is null)
        {
            *layout = JsonLayout.of(text);
        }
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    if (manifest.type != JSONType.object)
    {
        error = "Expected a JSON object in " ~ path ~ ".";
        return false;
    }
    return true;
}

private bool ensureCapability(ref JSONValue manifest, string capability, out bool changed, out string error)
{
    if (jsonTexts(manifest, "requiredCapabilities").canFind(capability) ||
        jsonTexts(manifest, "optionalCapabilities").canFind(capability))
        return true;

    auto optional = member(manifest, "optionalCapabilities");
    if (optional !is null && optional.type != JSONType.array)
    {
        error = "Expected optionalCapabilities to be an array.";
        return false;
    }
    JSONValue[] capabilities = optional is null ? null : optional.array;
    capabilities ~= JSONValue(capability);
    setMember(manifest, "optionalCapabilities", JSONValue(capabilities));
    changed = true;
    return true;
}

private bool startupManifest(string path, out JSONValue manifest, out size_t selected, out string error,
    JsonLayout* layout = null)
{
    selected = size_t.max;
    if (!readEditableManifest(path, manifest, error, layout))
        return false;
    auto entries = member(manifest, "startupInterfaces");
    if (entries is null)
    {
        return true;
    }
    if (entries.type != JSONType.array)
    {
        error = "Expected startupInterfaces to be an array in " ~ path ~ ".";
        return false;
    }
    foreach (index, entry; entries.array)
    {
        if (entry.type != JSONType.object)
        {
            error = "Invalid startup interface in " ~ path ~ ".";
            return false;
        }
        if (jsonText(entry, "instanceIdentifier", "") == startupInstance)
        {
            selected = index;
        }
    }
    return true;
}

/// Reads the startup resource controlled by UI Designer, independent of other startup instances.
string readStartupInterface(string projectRoot, out string error)
{
    JSONValue manifest;
    size_t selected;
    if (!startupManifest(manifestFile(projectRoot), manifest, selected, error) || selected == size_t.max)
    {
        return null;
    }
    return jsonText(member(manifest, "startupInterfaces").array[selected], "interfaceIdentifier", "");
}

/// What a project launch shows that a run of only `domain` or only the interface `screen` leaves out:
/// the startup timeline or cutscene, then the startup screens. The Player's playtest selection
/// (`bluelava.player.dev_selection`) applies the same rules.
string[] startupSkippedByRun(string projectRoot, string domain, string screen)
{
    string[] skipped;
    JSONValue manifest;
    string error;
    if ((domain.length == 0 && screen.length == 0) || !readJsonObject(manifestFile(projectRoot), manifest, error))
    {
        return skipped;
    }
    auto cutscene = "startupCutscene" in manifest;
    if (cutscene !is null && cutscene.type == JSONType.object && jsonText(*cutscene, "resource", "").length != 0)
    {
        skipped ~= jsonText(*cutscene, "resource", "").endsWith("@cutscene:" ~ timelineId)
            ? "startup timeline" : "startup cutscene";
    }
    string[] menus;
    string[] gameplay;
    bool startsInMenu;
    auto session = "session" in manifest;
    if (session !is null && session.type == JSONType.object)
    {
        menus = jsonTexts(*session, "menuDomains");
        gameplay = jsonTexts(*session, "gameplayDomains");
        startsInMenu = jsonFlag(*session, "startInMainMenu", false) && menus.length != 0;
    }
    bool playsDomain = gameplay.length != 0 ? gameplay.canFind(domain) : !menus.canFind(domain);
    foreach (entry; jsonObjects(manifest, "startupInterfaces"))
    {
        string resource = jsonText(entry, "interfaceIdentifier", "");
        ptrdiff_t prefix = resource.indexOf("@ui:");
        string name = prefix < 0 ? resource : resource[prefix + "@ui:".length .. $];
        string owner = jsonText(entry, "domainIdentifier", "");
        if (!jsonFlag(entry, "visible", true) || (startsInMenu && owner.length != 0 && !menus.canFind(owner)))
        {
            continue;
        }
        bool opens = screen.length != 0 ? name == screen : owner.length != 0 ? owner == domain :
            !(playsDomain && jsonText(entry, "instanceIdentifier", "") == startupInstance);
        string label = "startup screen " ~ name;
        if (!opens && !skipped.canFind(label))
        {
            skipped ~= label;
        }
    }
    return skipped;
}

/// Replaces or clears only the Designer's startup instance in the current manifest.
bool writeStartupInterface(string projectRoot, string resource, out string error)
{
    string path = manifestFile(projectRoot);
    JSONValue manifest;
    size_t selected;
    JsonLayout layout;
    if (!startupManifest(path, manifest, selected, error, &layout))
    {
        return false;
    }
    auto startup = member(manifest, "startupInterfaces");
    JSONValue[] entries = startup is null ? null : startup.array;
    if (resource.length == 0)
    {
        if (selected == size_t.max)
        {
            return true;
        }
        entries = entries[0 .. selected] ~ entries[selected + 1 .. $];
    }
    else
    {
        foreach (index, entry; entries)
        {
            if (index != selected && jsonText(entry, "interfaceIdentifier", "") == resource &&
                jsonFlag(entry, "visible", true) && jsonText(entry, "domainIdentifier", "").length == 0)
            {
                error = "This interface already opens at startup in another manifest entry.";
                return false;
            }
        }
        if (selected == size_t.max)
        {
            selected = entries.length;
            entries ~= parseJSON("{}", JSONOptions.preserveObjectOrder);
            setMember(entries[selected], "instanceIdentifier", JSONValue(startupInstance));
        }
        setMember(entries[selected], "interfaceIdentifier", JSONValue(resource));
        setMember(entries[selected], "visible", JSONValue(true));

        bool changed;
        if (!ensureCapability(manifest, uiCapability, changed, error))
            return false;
    }
    if (entries.length == 0)
    {
        removeMember(manifest, "startupInterfaces");
    }
    else
    {
        setMember(manifest, "startupInterfaces", JSONValue(entries));
    }
    try
    {
        write(path, prettyJson(manifest, "", &layout) ~ "\n");
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

/// Lists human-readable descriptions of every `startupInterfaces` entry referencing `resource`.
string[] findStartupInterfaceReferences(string projectRoot, string resource, out string error)
{
    if (projectRoot.length == 0 || resource.length == 0)
    {
        return null;
    }
    JSONValue manifest;
    size_t selected;
    if (!startupManifest(manifestFile(projectRoot), manifest, selected, error))
    {
        return null;
    }
    auto startup = member(manifest, "startupInterfaces");
    if (startup is null || startup.type != JSONType.array)
    {
        return null;
    }
    string[] references;
    foreach (index, entry; startup.array)
    {
        if (jsonText(entry, "interfaceIdentifier", "") == resource)
        {
            string instance = jsonText(entry, "instanceIdentifier", "");
            references ~= instance.length != 0
                ? "manifest.json startupInterfaces (" ~ instance ~ ")"
                : "manifest.json startupInterfaces[" ~ to!string(index) ~ "]";
        }
    }
    return references;
}

/// Rewrites every `startupInterfaces` entry referencing `oldResource` to `newResource`, preserving
/// all unrelated manifest fields and formatting.
bool renameStartupInterfaceReferences(string projectRoot, string oldResource, string newResource,
    out size_t updatedCount, out string error)
{
    updatedCount = 0;
    if (projectRoot.length == 0 || oldResource.length == 0 || newResource.length == 0 ||
        oldResource == newResource)
    {
        return true;
    }
    string path = manifestFile(projectRoot);
    JSONValue manifest;
    size_t selected;
    JsonLayout layout;
    if (!startupManifest(path, manifest, selected, error, &layout))
    {
        return false;
    }
    auto startup = member(manifest, "startupInterfaces");
    if (startup is null || startup.type != JSONType.array)
    {
        return true;
    }
    JSONValue[] entries = startup.array;
    foreach (ref entry; entries)
    {
        if (jsonText(entry, "interfaceIdentifier", "") == oldResource)
        {
            setMember(entry, "interfaceIdentifier", JSONValue(newResource));
            updatedCount++;
        }
    }
    if (updatedCount == 0)
    {
        return true;
    }
    setMember(manifest, "startupInterfaces", JSONValue(entries));
    try
    {
        write(path, prettyJson(manifest, "", &layout) ~ "\n");
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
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

bool readIncludeReadme(string projectRoot)
{
    if (projectRoot.length == 0)
    {
        return false;
    }
    string readme = buildPath(projectRoot, "README.md");
    bool available = exists(readme) && isFile(readme) && !isSymlink(readme);
    JSONValue config = readProjectConfig(projectRoot);
    return config.type == JSONType.object ? jsonFlag(config, "includeReadme", available) : available;
}

bool writeIncludeReadme(string projectRoot, bool enabled, out string error)
{
    if (projectRoot.length == 0 || !exists(projectRoot))
    {
        error = "Open a project before saving.";
        return false;
    }
    string path = projectFile(projectRoot);
    JSONValue config;
    if (!readJsonObject(path, config, error))
    {
        return false;
    }
    config["includeReadme"] = JSONValue(enabled);
    return writeJsonObject(path, config, error);
}

/// How 2D or 3D the Domain Modeler shows the project at `projectRoot`, from 0 (2D) to 1 (3D).
/// A project that never chose is shown in 3D.
double readModelerDimension(string projectRoot)
{
    JSONValue config = projectRoot.length == 0 ? JSONValue.init : readProjectConfig(projectRoot);
    if (config.type == JSONType.object)
    {
        if (auto view = "modelerDimension" in config)
        {
            double dimension = view.type == JSONType.float_ ? view.floating :
                view.type == JSONType.integer ? view.integer : double.nan;
            if (dimension >= 0 && dimension <= 1)
            {
                return dimension;
            }
        }
    }
    return 1;
}

/// Saves how 2D or 3D the Domain Modeler shows the project in its `project.json`.
bool writeModelerDimension(string projectRoot, double dimension, out string error)
{
    string path = projectFile(projectRoot);
    JSONValue config;
    JsonLayout layout;
    if (!readEditableManifest(path, config, error, &layout))
    {
        return false;
    }
    setMember(config, "modelerDimension", propertyNumber(dimension));
    try
    {
        write(path, prettyJson(config, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
}

/// Saves the Package dialog's choices as `packaging` in the project's `project.json`.
bool writePackagingSettings(string projectRoot, JSONValue packaging, out string error)
{
    string path = projectFile(projectRoot);
    JSONValue config;
    JsonLayout layout;
    if (!readEditableManifest(path, config, error, &layout))
    {
        return false;
    }
    setMember(config, "packaging", packaging);
    try
    {
        write(path, prettyJson(config, "", &layout) ~ "\n");
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
    return true;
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
        // A project that never selected its languages includes the ones its scripts use.
        foreach (language; describedScriptLanguages(projectRoot))
        {
            policy.wasm.enabled |= language == "webassembly";
            policy.javascript.enabled |= language == "javascript";
            policy.python.enabled |= language == "python";
            policy.java.enabled |= language == "java";
        }
        return policy;
    }
    policy.wasm = readLanguagePolicy(*found, "wasm", policy.wasm);
    policy.javascript = readLanguagePolicy(*found, "javascript", policy.javascript);
    policy.python = readLanguagePolicy(*found, "python", policy.python);
    policy.java = readLanguagePolicy(*found, "java", policy.java);
    // The Player reads one permission for all languages from the game's settings, so show what it does.
    const bool[string] allowed = projectScriptApis(projectRoot);
    foreach (language; [&policy.wasm, &policy.javascript, &policy.python, &policy.java])
    {
        static foreach (api; ["scene", "ui", "input", "physics"])
        {
            if (auto setting = api in allowed)
            {
                __traits(getMember, *language, api) = *setting;
            }
        }
    }
    return policy;
}

private string[] describedScriptLanguages(string projectRoot)
{
    string[] languages;
    string folder = buildPath(projectRoot, "project", "game", "script");
    if (!exists(folder))
    {
        return languages;
    }
    foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
    {
        JSONValue script;
        string error;
        if (!relativePath(entry.name, folder).startsWith("src") && readJsonObject(entry.name, script, error))
        {
            languages ~= jsonText(script, "language", "javascript");
        }
    }
    return languages;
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
    script["java"] = languagePolicyJson(policy.java, true);
    root["scriptPolicy"] = script;
    root["developmentTrustEnabled"] = JSONValue(scriptsNeedDevTrust(policy));
    return writeJsonObject(path, root, error);
}

/// The settings file under `$XDG_CONFIG_HOME/blue-lava` or `~/.config/blue-lava`.
string defaultDesignerSettingsPath()
{
    string configHome = environment.get("XDG_CONFIG_HOME", null);
    if (configHome.length == 0)
    {
        string home = environment.get("HOME", null);
        version (Windows)
        {
            // Git Bash sets HOME to the user profile, but the Start menu and Explorer do not set it.
            if (home.length == 0)
                home = environment.get("USERPROFILE", null);
        }
        if (home.length == 0)
        {
            return null;
        }
        configHome = buildPath(home, ".config");
    }
    return buildPath(configHome, "blue-lava", "designer.json");
}

/// Copies the settings the Designer saved when it was still called the Builder to `path`, the
/// first time the Designer runs without settings of its own.
void adoptBuilderSettings(string path)
{
    if (path.length == 0 || exists(path))
        return;
    string legacy = buildPath(dirName(path), "builder.json");
    try
    {
        if (exists(legacy) && isFile(legacy))
            copy(legacy, path);
    }
    catch (Exception)
    {
    }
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
    string config = buildPath(directory, "project.json");
    string nested = buildPath(directory, "project", "project.json");
    return (exists(config) && isFile(config)) || (exists(nested) && isFile(nested));
}

private bool isBlueLavaRoot(string directory)
{
    string installed = buildPath(directory, "share", "bluelava", "VERSION");
    if (exists(installed) && isFile(installed))
    {
        return true;
    }
    string moduleFile = buildPath(directory, "MODULE.bazel");
    if (!exists(moduleFile) || !isFile(moduleFile) ||
        !exists(buildPath(directory, "designer", "BUILD.bazel")) ||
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
        policy.modFilesystem = modFilesystemFromLabel(jsonText(*mods, "filesystem", "none"), policy.modFilesystem);
        policy.modNetwork = jsonFlag(*mods, "network", policy.modNetwork);
        auto apis = "apis" in *mods;
        if (apis !is null && apis.type == JSONType.object)
        {
            policy.modApis.scene = jsonFlag(*apis, "scene", policy.modApis.scene);
            policy.modApis.ui = jsonFlag(*apis, "ui", policy.modApis.ui);
            policy.modApis.input = jsonFlag(*apis, "input", policy.modApis.input);
            policy.modApis.physics = jsonFlag(*apis, "physics", policy.modApis.physics);
            policy.modApis.audio = jsonFlag(*apis, "audio", policy.modApis.audio);
        }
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
    mods["filesystem"] = JSONValue(modFilesystemStorageKey(policy.modFilesystem));
    mods["network"] = JSONValue(policy.modNetwork);
    JSONValue apis = JSONValue(string[string].init);
    apis["scene"] = JSONValue(policy.modApis.scene);
    apis["ui"] = JSONValue(policy.modApis.ui);
    apis["input"] = JSONValue(policy.modApis.input);
    apis["physics"] = JSONValue(policy.modApis.physics);
    apis["audio"] = JSONValue(policy.modApis.audio);
    mods["apis"] = apis;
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

private string modFilesystemStorageKey(ModFilesystemAccess access)
{
    final switch (access)
    {
        case ModFilesystemAccess.none:
            return "none";
        case ModFilesystemAccess.modDataDir:
            return "modDataDir";
        case ModFilesystemAccess.readOnly:
            return "readOnly";
    }
}

private ModFilesystemAccess modFilesystemFromLabel(string label, ModFilesystemAccess fallback)
{
    switch (label)
    {
        case "none":
            return ModFilesystemAccess.none;
        case "modDataDir":
        case "mod data dir":
            return ModFilesystemAccess.modDataDir;
        case "readOnly":
        case "read-only":
            return ModFilesystemAccess.readOnly;
        default:
            return fallback;
    }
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

/// Copies the media folders of the project at `source` into the new project at `destination`. Audio is
/// enabled in the new manifest when there is any, as it is when a sound is saved, because choosing an
/// existing sound for a button or a screen does not enable it.
private bool copyProjectMedia(string source, string destination, out size_t copied, out string error)
{
    string sourceRoot = dirName(manifestFile(source));
    string manifestPath = manifestFile(destination);
    foreach (folder; mediaFolders)
    {
        string media = buildPath(sourceRoot, folder);
        if (exists(media) && !copyMediaFolder(media, buildPath(dirName(manifestPath), folder), copied, error))
        {
            return false;
        }
    }
    if (copied == 0)
    {
        error = "That project has no artwork, audio, fonts or video to clone.";
        return false;
    }
    return projectAudioResources(dirName(manifestPath)).length == 0 ||
        ensureManifestCapability(manifestPath, audioCapability, error);
}

private bool copyMediaFolder(string source, string destination, ref size_t copied, out string error)
{
    try
    {
        if (isSymlink(source))
        {
            error = "Cannot clone the linked folder " ~ source ~ ". Replace the link with the folder.";
            return false;
        }
        mkdirRecurse(destination);
        foreach (DirEntry entry; dirEntries(source, SpanMode.shallow))
        {
            string target = buildPath(destination, baseName(entry.name));
            if (entry.isDir)
            {
                if (!copyMediaFolder(entry.name, target, copied, error))
                {
                    return false;
                }
            }
            else if (entry.isFile)
            {
                copy(entry.name, target);
                ++copied;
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
    JSONValue config = readProjectConfig(projectRoot);
    if (config.type == JSONType.object)
    {
        if (auto packaging = "packaging" in config)
        {
            if (jsonText(*packaging, "output", "").length == 0)
            {
                names ~= defaultPackageDirectory;
            }
            addGeneratedName(*packaging, "output", names);
        }
    }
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

/// The folders beneath the game folder that a cloned project keeps.
private immutable string[] mediaFolders = ["asset", "audio", "font", "video"];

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

/// Replace the generated collision runs for this map. Leave unrelated entities intact.
bool writeTileEntities(string path, string id, string name, string host, string scene,
    bool menu, bool existing, TileMap map, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(path, prefab, error))
        return false;
    JSONValue[] entities;
    string prefix = id ~ "-run-";
    bool found;
    foreach (entity; jsonObjects(prefab, "entities"))
    {
        string key = jsonText(entity, "localId", "");
        if (key == id)
        {
            foreach (component; jsonObjects(entity, "components"))
                if ("properties" in component && jsonText(component["properties"], "scene", "") == scene)
                    found = true;
        }
        if (key.startsWith(prefix) && jsonText(entity, "name", "") == "Solid " ~ key && existing)
            continue;
        entities ~= entity;
    }
    if (existing != found || (!existing && findEntity(prefab, id) !is null))
    {
        error = "Map name already taken or the original map entity is missing.";
        return false;
    }
    if (!existing)
    {
        JSONValue[] components = [newComponent(host.length ? "bluelava.scene.mount" :
            "bluelava.scene.instance", "scene", scene)];
        if (!host.length)
            components ~= newSceneView(menu);
        auto entity = newEntity(name, components, [0, 0, 0], host);
        setMember(entity, "localId", JSONValue(id));
        entities ~= entity;
    }
    bool[string] taken;
    foreach (entity; entities)
        taken[jsonText(entity, "localId", "")] = true;
    foreach (i, run; map.runs())
    {
        string key = prefix ~ i.to!string;
        if (key in taken)
        {
            error = "Map collider identifier already in use: " ~ key;
            return false;
        }
        ColliderComponent box;
        box.shape = PhysicsShape.box;
        box.halfX = run.length / 2.0;
        double[3] center = [run.x + box.halfX, run.y + 0.5, 0];
        auto body = newEntity("Solid " ~ key, [newRigidBody(PhysicsMotion.staticBody, center),
            newCollider(box)], center, null);
        setMember(body, "localId", JSONValue(key));
        entities ~= body;
    }
    setMember(prefab, "entities", JSONValue(entities));
    return writeOrderedPrefab(path, prefab, error);
}

/// Puts `replacements` in place of the entity's components of the same types, and adds those it does not have.
private void replaceComponents(ref JSONValue entity, JSONValue[] replacements)
{
    auto components = member(entity, "components").array.dup;
    foreach (replacement; replacements)
    {
        string type = jsonText(replacement, "typeIdentifier", "");
        size_t index;
        while (index < components.length && jsonText(components[index], "typeIdentifier", "") != type)
            ++index;
        if (index == components.length)
            components ~= replacement;
        else
            components[index] = replacement;
    }
    setMember(entity, "components", JSONValue(components));
}

/// The tag that keeps where a piece was generated, which tells a building that was moved as a whole.
private enum builtAtPrefix = "built-at:";

/// An entity that one of the Build tools placed.
struct BuiltEntity
{
    string localId, host;
    /// Its `build:` tag.
    string tag;
    /// Where it is, and where it was generated.
    Point position = [0, 0, 0], builtAt = [0, 0, 0];
}

/// The entities of a prefab that definitions generated.
BuiltEntity[] builtEntities(string path)
{
    import std.format : formattedRead;
    JSONValue prefab;
    string error;
    BuiltEntity[] found;
    if (!readOrderedPrefab(path, prefab, error))
        return null;
    auto list = member(prefab, "entities");
    if (list is null || list.type != JSONType.array)
        return null;
    foreach (entity; list.array)
    {
        auto tags = member(entity, "tags");
        if (tags is null || tags.type != JSONType.array)
            continue;
        BuiltEntity built;
        bool known;
        foreach (tag; tags.array)
        {
            if (tag.type != JSONType.string)
                continue;
            if (tag.str.startsWith(BuildArea.prefix))
                built.tag = tag.str;
            if (tag.str.startsWith(builtAtPrefix))
            {
                string text = tag.str[builtAtPrefix.length .. $];
                try
                    known = formattedRead(text, "%s,%s,%s", built.builtAt[0], built.builtAt[1], built.builtAt[2]) == 3;
                catch (Exception)
                    known = false;
            }
        }
        if (!built.tag.length)
            continue;
        built.localId = jsonText(entity, "localId", "");
        if (auto relationships = member(entity, "relationships"))
            if (relationships.type == JSONType.array)
                foreach (relationship; relationships.array)
                    if (jsonText(relationship, "name", "") == sceneHostRelationshipName)
                        built.host = jsonText(relationship, "targetLocalId", "");
        if (auto properties = transformProperties(entity))
            foreach (axis, key; translationKeys)
                built.position[axis] = numberValue(*properties, key, 0);
        if (!known)
            built.builtAt = built.position;
        found ~= built;
    }
    return found;
}

/// A static mesh with a collider for `placePieces` to put into a prefab.
struct PlacedPiece
{
    string localId, name, scene;
    Point position = [0, 0, 0];
    double[4] rotation = [0, 0, 0, 1];
    ColliderComponent collider;
}

/// Makes the entities tagged `tag` in the prefab the ones in `pieces`. An entity that stays keeps everything that was
/// added to it. An entity with the same identifier but without the tag was replaced by hand and is left alone.
bool placePieces(string path, string host, string tag, string newTag, const PlacedPiece[] pieces, out string error)
{
    import std.format : format;
    JSONValue prefab;
    if (!readOrderedPrefab(path, prefab, error))
        return false;
    auto list = member(prefab, "entities");
    if (list is null || list.type != JSONType.array)
    {
        error = "Missing prefab entities.";
        return false;
    }
    size_t[string] wanted;
    foreach (index, piece; pieces)
        wanted[piece.localId] = index;
    bool[string] placed;
    JSONValue make(const PlacedPiece piece)
    {
        auto entity = newEntity(piece.name, [
            newComponent(sceneMountComponentType, "scene", piece.scene),
            newRigidBody(PhysicsMotion.staticBody, piece.position, piece.rotation), newCollider(piece.collider)],
            piece.position, host);
        auto transform = &member(entity, "components").array[$ - 1];
        foreach (axis, key; rotationKeys)
            setNumber(*member(*transform, "properties"), key, piece.rotation[axis], axis == 3 ? 1 : 0);
        setMember(entity, "localId", JSONValue(piece.localId));
        setMember(entity, "tags", JSONValue(["room-kit", newTag,
            format("%s%(%.9g,%)", builtAtPrefix, piece.position[])]));
        return entity;
    }
    JSONValue[] entities;
    foreach (entity; list.array)
    {
        string id = jsonText(entity, "localId", "");
        auto tags = member(entity, "tags");
        bool ours = tags !is null && tags.type == JSONType.array && tags.array.canFind(JSONValue(tag));
        auto index = id in wanted;
        if (ours && index is null)
            continue;
        if (index !is null)
        {
            placed[id] = true;
            if (ours)
            {
                auto made = make(pieces[*index]);
                replaceComponents(entity, member(made, "components").array);
                auto extra = tags.array.filter!(value => value.type != JSONType.string || (value.str != "room-kit" &&
                    !value.str.startsWith(BuildArea.prefix) && !value.str.startsWith(builtAtPrefix)));
                setMember(entity, "tags", JSONValue(member(made, "tags").array ~ extra.array));
            }
        }
        entities ~= entity;
    }
    foreach (piece; pieces)
        if (piece.localId !in placed)
            entities ~= make(piece);
    setMember(prefab, "entities", JSONValue(entities));
    return writeOrderedPrefab(path, prefab, error);
}

/// Adds one entity to the prefab at `path`.
bool appendEntity(string path, JSONValue entity, out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(path, prefab, error))
        return false;
    auto list = member(prefab, "entities");
    if (list is null || list.type != JSONType.array)
        setMember(prefab, "entities", JSONValue(JSONValue[].init));
    member(prefab, "entities").array ~= entity;
    return writeOrderedPrefab(path, prefab, error);
}

/// The generated piece at a point of the brush's plane. Walls stand on the floor, so the taller piece comes first.
private size_t generatedAt(const Point point, int normal, const Point[size_t] positions, const Point[size_t] sizes,
    const double[4][size_t] generated)
{
    import std.math : abs;
    size_t best = size_t.max;
    double height, away;
    foreach (index, _; generated)
    {
        double distance = 0;
        bool inside = true;
        foreach (axis, value; positions[index])
        {
            double offset = abs(point[axis] - value);
            inside = inside && offset <= sizes[index][axis] / 2 + 1e-6;
            distance += offset * offset;
        }
        if (!inside)
            continue;
        double tall = sizes[index][normal];
        if (best == size_t.max || tall > height + 1e-6 || (tall > height - 1e-6 &&
            (distance < away - 1e-9 || (distance < away + 1e-9 && index < best))))
        {
            best = index;
            height = tall;
            away = distance;
        }
    }
    return best;
}

/// Only brush-owned mounts are eligible for removal. Use the actual saved transform
/// so moving a piece with the gizmo also moves its occupied cell.
bool applyRoomStroke(string path, string host, RoomStroke stroke, out string error)
{
    import std.math : sin, cos, PI;
    JSONValue prefab;
    if (!readOrderedPrefab(path, prefab, error))
        return false;
    auto list = member(prefab, "entities");
    if (list is null || list.type != JSONType.array)
    {
        error = "Missing prefab entities.";
        return false;
    }
    JSONValue[] entities = list.array.dup;
    Point[size_t] positions, sizes;
    // Pieces that a definition generated are found by what they cover, because their centers are not on the brush's
    // plane. They keep their place and direction when another mesh replaces them.
    double[4][size_t] generated;
    bool[string] used;
    foreach (i, entity; entities)
    {
        string id = jsonText(entity, "localId", "");
        used[id] = true;
        auto tags = member(entity, "tags");
        if (!tags || tags.type != JSONType.array || !tags.array.canFind(JSONValue("room-kit")))
            continue;
        auto components = member(entity, "components");
        if (!components || components.type != JSONType.array)
            continue;
        auto relationships = member(entity, "relationships");
        if (!relationships || relationships.type != JSONType.array)
            continue;
        bool hosted;
        foreach (relationship; relationships.array)
            hosted |= jsonText(relationship, "name", "") == sceneHostRelationshipName &&
                jsonText(relationship, "targetLocalId", "") == host;
        if (!hosted)
            continue;
        Point dimensions = [1,1,1];
        foreach (component; components.array)
            if (jsonText(component, "typeIdentifier", "") == physicsColliderComponentType)
                if (auto properties = member(component, "properties"))
                    foreach (axis, key; ["halfX","halfY","halfZ"])
                        dimensions[axis] = 2 * numberValue(*properties, key, 0.5);
        foreach (component; components.array)
            if (jsonText(component, "typeIdentifier", "") == transformComponentType)
            {
                Point p = 0;
                double[4] rotation = [0, 0, 0, 1];
                if (auto properties = member(component, "properties"))
                {
                    foreach (axis, key; translationKeys)
                        p[axis] = numberValue(*properties, key, 0);
                    foreach (axis, key; rotationKeys)
                        rotation[axis] = numberValue(*properties, key, rotation[axis]);
                }
                positions[i] = p;
                sizes[i] = rotatedRoomSize(dimensions, rotation);
                if (tags.array.canFind!(tag => tag.type == JSONType.string && tag.str.startsWith(BuildArea.prefix)))
                    generated[i] = rotation;
            }
    }

    double angle = stroke.turns * PI / 4;
    double[4] rotation = [0,0,0,cos(angle)];
    rotation[stroke.normal] = sin(angle);
    bool[size_t] touched;
    size_t serial;
    foreach (point; stroke.points)
    {
        size_t hit = size_t.max;
        double nearest = double.infinity;
        foreach (i, p; positions)
        {
            if (stroke.mode != RoomMode.paint && i in generated)
                continue;
            if (!stroke.occupied(point, p, sizes[i]))
                continue;
            double distance = 0;
            foreach (axis, v; point)
                distance += (v - p[axis]) * (v - p[axis]);
            if (distance < nearest || (distance == nearest && i < hit))
            {
                nearest = distance;
                hit = i;
            }
        }
        if (hit == size_t.max && stroke.mode != RoomMode.paint)
            hit = generatedAt(point, stroke.normal, positions, sizes, generated);
        bool empty = hit == size_t.max;
        if (empty != (stroke.mode == RoomMode.paint) || hit in touched)
            continue;
        // Replacement keeps the original pivot. Test the new footprint there,
        // not at the pointer, and leave neighboring pieces undisturbed.
        if (!stroke.snap && stroke.mode == RoomMode.replace && hit !in generated)
        {
            bool blocked;
            foreach (i, other; positions)
                if (i != hit && stroke.occupied(positions[hit], other, sizes[i]))
                {
                    blocked = true;
                    break;
                }
            if (blocked)
                continue;
        }
        if (stroke.mode == RoomMode.erase)
        {
            touched[hit] = true;
            continue;
        }
        string id;
        if (hit == size_t.max)
        {
            do id = "room-kit-" ~ (++serial).to!string;
            while (id in used);
            hit = entities.length;
            entities.length++;
            positions[hit] = point;
        }
        else
        {
            id = jsonText(entities[hit], "localId", "");
            point = positions[hit];
        }
        touched[hit] = true;
        ColliderComponent box;
        box.shape = PhysicsShape.box;
        sizes[hit] = stroke.extent();
        box.resource = stroke.collision;
        box.halfX = stroke.size[0] / 2;
        box.halfY = stroke.size[1] / 2;
        box.halfZ = stroke.size[2] / 2;
        double[4] turn = rotation;
        if (auto original = hit in generated)
            turn = multiply(*original, rotation);
        auto entity = newEntity(baseName(stroke.scene), [
            newComponent(sceneMountComponentType, "scene", stroke.scene),
            newRigidBody(PhysicsMotion.staticBody, point, turn), newCollider(box)], point, host);
        auto transform = &member(entity, "components").array[$-1];
        foreach (axis, key; rotationKeys)
            setNumber(*member(*transform, "properties"), key, turn[axis], axis == 3 ? 1 : 0);
        setMember(entity, "localId", JSONValue(id));
        setMember(entity, "tags", JSONValue(["room-kit"]));
        if (empty)
            entities[hit] = entity;
        else
        {
            // Keep scripts, extra components, tags and relationships attached
            // to this local ID. Only the kit components belong to the brush.
            // A generated piece replaced by hand is the author's from here on.
            auto original = entities[hit];
            replaceComponents(original, member(entity, "components").array);
            setMember(original, "name", JSONValue(baseName(stroke.scene)));
            auto tags = member(original, "tags").array.filter!(tag => tag.type != JSONType.string ||
                (!tag.str.startsWith(BuildArea.prefix) && !tag.str.startsWith(builtAtPrefix)));
            setMember(original, "tags", JSONValue(tags.array));
            entities[hit] = original;
        }
    }
    if (!touched.length)
    {
        error = "No room pieces changed.";
        return false;
    }
    if (stroke.mode == RoomMode.erase)
    {
        JSONValue[] kept;
        foreach (i, entity; entities)
            if (i !in touched)
                kept ~= entity;
        entities = kept;
    }
    setMember(prefab, "entities", JSONValue(entities));
    return writeOrderedPrefab(path, prefab, error);
}

/// Add the link and its optional target in one ordered prefab write. Entity ids are local to a prefab.
bool linkPrefabEntity(string path, string source, string relation, string target, string createName,
    out string error)
{
    JSONValue prefab;
    if (!readOrderedPrefab(path, prefab, error))
        return false;
    auto owner = findEntity(prefab, source);
    if (owner is null || !relation.length)
    {
        error = "Select an entity and enter a relationship name.";
        return false;
    }
    if (relation == sceneHostRelationshipName || relation == sceneCameraRelationshipName)
    {
        error = "Use the scene placement or camera controls for this relationship.";
        return false;
    }
    auto links = member(*owner, "relationships");
    if (links !is null && links.type != JSONType.array)
    {
        error = "The existing relationships are not an array.";
        return false;
    }
    if (links !is null)
        foreach (link; links.array)
            if (jsonText(link, "name", "") == relation)
            {
                error = "This entity already has a relationship named " ~ relation ~ ".";
                return false;
            }
    if (createName.length)
        target = unusedLocalId(prefab, slugIdentifier(createName, "entity"));
    else if (source == target || !target.length || findEntity(prefab, target) is null)
    {
        error = "Choose a different entity in this prefab or enter a new entity name.";
        return false;
    }
    if (links is null)
    {
        setMember(*owner, "relationships", JSONValue(JSONValue[].init));
        links = member(*owner, "relationships");
    }
    JSONValue link = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(link, "name", JSONValue(relation));
    setMember(link, "targetLocalId", JSONValue(target));
    links.array ~= link;
    if (createName.length)
    {
        auto created = newEntity(createName, null, [0, 0, 0], null);
        setMember(created, "localId", JSONValue(target));
        member(prefab, "entities").array ~= created;
    }
    return writeOrderedPrefab(path, prefab, error);
}

private JSONValue authoringDefault(const PropertyValue value)
{
    import std.math : isFinite;
    final switch (value.kind)
    {
        case PropertyValueKind.boolean: return JSONValue(value.booleanValue);
        case PropertyValueKind.enumeration:
        case PropertyValueKind.signedInteger: return JSONValue(value.signedValue);
        case PropertyValueKind.unsignedInteger: return JSONValue(value.unsignedValue);
        case PropertyValueKind.floatingPoint:
            return isFinite(value.floatingValue) ? propertyNumber(value.floatingValue) : JSONValue.init;
        case PropertyValueKind.string: return JSONValue(value.stringValue.length ? value.stringValue : "");
        case PropertyValueKind.array:
            JSONValue[] items;
            foreach (item; value.arrayValue) items ~= authoringDefault(item);
            return JSONValue(items);
        case PropertyValueKind.map:
            auto result = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
            foreach (entry; value.mapValue) setMember(result, entry.key, authoringDefault(entry.value));
            return result;
        case PropertyValueKind.bytes:
        case PropertyValueKind.unsupported:
            return JSONValue.init;
    }
}

/// Keep transient and read-only runtime state out of newly authored prefabs.
bool authorableComponent(TypeDescriptor descriptor, out JSONValue component)
{
    if (descriptor.category != TypeCategory.component)
        return false;
    auto properties = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    foreach (field; descriptor.properties)
    {
        if (!field.editable || !field.writable || field.persistence != PropertyPersistence.persistent)
            continue;
        auto value = field.defaultValue;
        if (!field.hasDefault) value.kind = field.valueKind;
        auto initial = authoringDefault(value);
        if (initial.type != JSONType.null_)
            setMember(properties, field.identifier, initial);
    }
    if (!properties.objectNoRef.length)
        return false;
    component = parseJSON(`{}`, JSONOptions.preserveObjectOrder);
    setMember(component, "typeIdentifier", JSONValue(descriptor.identifier));
    setMember(component, "properties", properties);
    return true;
}

string attachmentProblem(ref ProjectComposition composition, size_t entity, string type, bool removing)
{
    bool has(string id)
    {
        size_t index;
        return entityComponent(composition, entity, id, index);
    }
    if (!removing && has(type))
        return "This entity already has " ~ type ~ ".";
    auto owner = composition.nodes[entity];
    if (!removing)
    {
        if ((type == sceneViewComponentType || type == effectsType) && !has(sceneInstanceComponentType))
            return "Add a scene instance first.";
        if ((type == physicsConstraintComponentType || type == physicsMaterialComponentType ||
            type == physicsColliderComponentType) && !has(physicsBodyComponentType))
            return "Add a static or dynamic body first. It includes a compatible collider.";
        if ((type == sceneMountComponentType || type == "bluelava.scene.node") &&
            (has(sceneInstanceComponentType) || has(sceneMountComponentType) || has("bluelava.scene.node")))
            return "This entity already has a scene representation.";
        if (type == sceneInstanceComponentType && (has(sceneMountComponentType) || has("bluelava.scene.node")))
            return "Remove the mounted scene or node first.";
        if (type == "bluelava.scene.node" && !owner.sceneHost.length)
            return "Place the entity in a scene before binding a node.";
        return null;
    }
    if (type == sceneInstanceComponentType)
    {
        if (has(sceneViewComponentType) || has(effectsType) || owner.sceneCamera.length)
            return "Remove the scene view, effects and camera assignment first.";
        foreach (node; composition.nodes)
            if (node.kind == CompositionNodeKind.entity && node.prefabPath == owner.prefabPath &&
                node.sceneHost == owner.localId)
                return "This scene still hosts " ~ node.name ~ ".";
    }
    if (type == physicsColliderComponentType && has(physicsBodyComponentType))
        return "Remove the physics body and collider together from the body row.";
    if (type == physicsBodyComponentType && (has(physicsMaterialComponentType) || has(physicsConstraintComponentType)))
        return "Remove the physics material and constraints first.";
    if (type == transformComponentType && has(physicsBodyComponentType))
        return "Remove the physics body before its transform.";
    if (owner.gameCamera && (type == sceneMountComponentType || type == "bluelava.scene.node"))
        return "Choose another game camera first.";
    return null;
}

/// A screen has a real, reusable prefab entity even in a menu-only project.
/// This prefab is not a startup instance and never changes which screens are displayed.
bool linkScreen(string root, string resource, string path, string localId, out string error,
    string* createdPath = null)
{
    if (!path.length)
    {
        if (!resource.startsWith("content://@ui:") || resource.length == "content://@ui:".length)
        {
            error = "Choose a screen with a valid identifier.";
            return false;
        }
        string name = resource["content://@ui:".length .. $];
        string id = "screen-" ~ slugIdentifier(name, "ui");
        ProjectComposition workspace;
        workspace.sourceRoot = root;
        auto paths = projectPrefabFiles(workspace);
        string base = id;
        for (size_t i = 2; id in paths || exists(buildPath(root, "prefab", id ~ ".json")); i++)
            id = base ~ "-" ~ i.to!string;
        path = buildPath(root, "prefab", id ~ ".json");
        auto prefab = parseJSON(`{"identifier":"","entities":[{"localId":"screen","name":"","interfaces":[]}]}`,
            JSONOptions.preserveObjectOrder);
        prefab["identifier"] = id;
        prefab["entities"][0]["name"] = name;
        prefab["entities"][0]["interfaces"] = [resource];
        try
        {
            if (exists(dirName(path)) && isSymlink(dirName(path)))
                throw new Exception("Cannot create a screen entity in a linked prefab folder.");
            mkdirRecurse(dirName(path));
            if (!writeOrderedPrefab(path, prefab, error)) return false;
            if (createdPath !is null) *createdPath = path;
            return true;
        }
        catch (Exception ex) { error = ex.msg; return false; }
    }
    JSONValue prefab;
    if (!readOrderedPrefab(path, prefab, error)) return false;
    auto entity = findEntity(prefab, localId);
    if (!entity)
    {
        error = "The selected entity no longer exists.";
        return false;
    }
    auto list = member(*entity, "interfaces");
    if (list is null)
        setMember(*entity, "interfaces", JSONValue([resource]));
    else if (list.type != JSONType.array || list.array.canFind(JSONValue(resource)))
    {
        error = "Check the screen links. This screen may already be assigned.";
        return false;
    }
    else list.array ~= JSONValue(resource);
    return writeOrderedPrefab(path, prefab, error);
}

bool updateScreenLinks(string root, string oldResource, string replacement, out string error)
{
    ProjectComposition workspace;
    workspace.sourceRoot = root;
    foreach (path; projectPrefabFiles(workspace).values)
    {
        JSONValue prefab;
        if (!readOrderedPrefab(path, prefab, error)) return false;
        bool changed;
        foreach (entity; jsonObjects(prefab, "entities"))
        {
            auto list = member(entity, "interfaces");
            if (!list || list.type != JSONType.array || !list.array.canFind(JSONValue(oldResource))) continue;
            JSONValue[] next;
            foreach (item; list.array)
                if (item != JSONValue(oldResource)) next ~= item;
                else if (replacement.length) next ~= JSONValue(replacement);
            auto target = findEntity(prefab, jsonText(entity, "localId", "root"));
            if (target) setMember(*target, "interfaces", JSONValue(next));
            changed = true;
        }
        if (changed && !writeOrderedPrefab(path, prefab, error)) return false;
    }
    return true;
}


bool createSoundOwner(string root, string resource, out string error)
{
    import std.path : stripExtension;
    auto name = stripExtension(baseName(resource["content://@audio:".length .. $]));
    string stem = "sound-" ~ slugIdentifier(name, "audio");
    auto id = stem;
    ProjectComposition workspace;
    workspace.sourceRoot = root;
    auto paths = projectPrefabFiles(workspace);
    for (size_t i = 2; id in paths || exists(buildPath(root, "prefab", id ~ ".json")); ++i)
        id = stem ~ "-" ~ i.to!string;
    auto prefab = parseJSON(`{"identifier":"","entities":[{"localId":"sound","name":"","components":[]}]}`,
        JSONOptions.preserveObjectOrder);
    prefab["identifier"] = id;
    prefab["entities"][0]["name"] = name;
    auto component = newAudioSource([0, 0, 0]);
    component["properties"]["resource"] = resource;
    prefab["entities"][0]["components"] = [component];
    auto folder = buildPath(root, "prefab");
    try
    {
        if (exists(folder) && isSymlink(folder)) throw new Exception("Cannot use a linked prefab folder.");
        mkdirRecurse(folder);
        return writeOrderedPrefab(buildPath(folder, id ~ ".json"), prefab, error);
    }
    catch (Exception ex) { error = ex.msg; return false; }
}
