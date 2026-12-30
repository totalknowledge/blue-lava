// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.builtin_resource;

import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata, ResourceProvider;
import std.algorithm.searching : startsWith;
import std.exception : assumeUnique;
import std.file : exists, FileException, getSize, isDir, isFile, read, readText, thisExePath;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName, extension, isAbsolute;
import std.process : environment;
import std.array : split;
import std.string : indexOf, lineSplitter, toLower;

/// Resource provider identifier and scheme of the resources that ship with Blue Lava.
enum builtinResourceProvider = "builtin";

/// Environment variable that names the built-in resource directory explicitly.
enum builtinResourceRootEnvironment = "BLUELAVA_RESOURCES";

/// Blue Lava's window and application icon.
enum builtinBrandingIcon = "builtin://branding/icon.png";

/// Stable Wayland application ID and desktop entry name for a Player or packaged game.
string playerApplicationId(string identifier)
{
    import std.ascii : isAlphaNum;
    if (identifier.length == 0)
    {
        return "com.totalknowledge.BlueLava.Player";
    }
    string id = "com.totalknowledge.BlueLava.Game.";
    foreach (char ch; identifier)
    {
        if (isAlphaNum(ch) || ch == '-')
        {
            id ~= ch;
        }
        else
        {
            enum digits = "0123456789abcdef";
            id ~= '_';
            id ~= digits[ch >> 4];
            id ~= digits[ch & 15];
        }
    }
    return id;
}

/// Blue Lava's full logo.
enum builtinBrandingLogo = "builtin://branding/logo.png";

/// Path of the resources directory inside Bazel runfiles. Bzlmod names the main repository `_main`.
enum builtinResourceRunfilesPath = "_main/resources";

/// File name of the marker that makes an executable's directory a bundled distribution.
enum bundleMarkerFileName = "bundle.json";

/// Bundle marker format version this engine reads.
enum bundleMarkerFormatVersion = 1;

/// Resource discovery mode selected from the installation layout at startup.
enum BuiltinResourceMode
{
    development,
    bundled,
}

/// Where the built-in resources were found. A runfiles manifest maps each resource to its own file;
/// otherwise every resource lives below `directory`.
struct BuiltinResourceRoot
{
    BuiltinResourceMode mode;
    /// Bundle marker that selected bundled mode.
    string bundleMarker;
    /// Why the bundle marker could not be read. Bundled mode then uses the default layout.
    string bundleMarkerError;
    string directory;
    string[string] manifestFiles;
    /// Cooked content beside the executable, independent of any explicit resource override.
    string bundledContentRoot;

    bool isFound() const
    {
        return directory.length != 0 || manifestFiles.length != 0;
    }
}

/// Inputs to the built-in resource search. None of them is the working directory.
struct BuiltinResourceSearch
{
    string explicitRoot;
    string environmentRoot;
    string runfilesDirectory;
    string runfilesManifest;
    string executablePath;

    /// Reads the process environment and executable location. `explicitRoot` is an application option.
    static BuiltinResourceSearch fromProcess(string explicitRoot)
    {
        BuiltinResourceSearch search;
        search.explicitRoot = explicitRoot;
        search.environmentRoot = environment.get(builtinResourceRootEnvironment, null);
        search.runfilesDirectory = environment.get("RUNFILES_DIR", null);
        search.runfilesManifest = environment.get("RUNFILES_MANIFEST_FILE", null);
        try
        {
            search.executablePath = thisExePath();
        }
        catch (Exception)
        {
            search.executablePath = null;
        }
        return search;
    }
}

enum BuiltinResourceRootStatus
{
    found,
    notFound,
    invalidExplicitRoot,
    invalidEnvironmentRoot,
}

/// Finds the built-in resources.
///
/// A content/game directory beside the executable selects bundled mode. Older bundles can
/// specify resource directories in a marker beside the executable or in ../share/bluelava/.
///
/// Development: the explicit root, then `BLUELAVA_RESOURCES`, then Bazel runfiles (`RUNFILES_DIR`,
/// `RUNFILES_MANIFEST_FILE`, `<exe>.runfiles`, `<exe>.runfiles_manifest`), then a versioned SDK.
/// Bundled: the explicit root, then the marker's resource directories (default: the layout's
/// `resources/` directory). `BLUELAVA_RESOURCES` and runfiles are ignored, so a development
/// environment cannot redirect a shipped game.
///
/// An explicit or environment root that is not a directory is an error, never skipped.
BuiltinResourceRootStatus findBuiltinResourceRoot(const BuiltinResourceSearch search,
    out BuiltinResourceRoot root)
{
    string[] bundledDirectories = detectBundle(search.executablePath, root);
    if (search.explicitRoot.length != 0)
    {
        if (!directoryExists(search.explicitRoot))
            return BuiltinResourceRootStatus.invalidExplicitRoot;
        root.directory = absolutePath(search.explicitRoot);
        return BuiltinResourceRootStatus.found;
    }
    if (root.mode == BuiltinResourceMode.bundled)
    {
        foreach (candidate; bundledDirectories)
        {
            if (directoryExists(candidate))
            {
                root.directory = absolutePath(candidate);
                return BuiltinResourceRootStatus.found;
            }
        }
        return BuiltinResourceRootStatus.notFound;
    }

    if (search.environmentRoot.length != 0)
    {
        if (!directoryExists(search.environmentRoot))
            return BuiltinResourceRootStatus.invalidEnvironmentRoot;
        root.directory = absolutePath(search.environmentRoot);
        return BuiltinResourceRootStatus.found;
    }

    string[] runfilesDirectories;
    string[] runfilesManifests;
    if (search.runfilesDirectory.length != 0)
        runfilesDirectories ~= search.runfilesDirectory;
    if (search.runfilesManifest.length != 0)
        runfilesManifests ~= search.runfilesManifest;
    if (search.executablePath.length != 0)
    {
        runfilesDirectories ~= search.executablePath ~ ".runfiles";
        runfilesManifests ~= search.executablePath ~ ".runfiles_manifest";
    }

    foreach (runfiles; runfilesDirectories)
    {
        string candidate = buildNormalizedPath(runfiles, builtinResourceRunfilesPath);
        if (directoryExists(candidate))
        {
            root.directory = absolutePath(candidate);
            return BuiltinResourceRootStatus.found;
        }
    }
    foreach (manifest; runfilesManifests)
    {
        string[string] files = readRunfilesManifest(manifest);
        if (files.length != 0)
        {
            root.manifestFiles = files;
            return BuiltinResourceRootStatus.found;
        }
    }
    if (search.executablePath.length != 0)
    {
        string installed = buildNormalizedPath(dirName(search.executablePath), "..", "share", "bluelava");
        string marker = buildPath(installed, "VERSION");
        string resources = buildPath(installed, "resources");
        if (exists(marker) && isFile(marker) && directoryExists(resources))
        {
            root.directory = resources;
            return BuiltinResourceRootStatus.found;
        }
    }
    return BuiltinResourceRootStatus.notFound;
}

private string[] detectBundle(string executablePath, ref BuiltinResourceRoot root)
{
    if (executablePath.length == 0)
        return null;
    string executableDirectory = dirName(executablePath);
    string content = buildPath(executableDirectory, "content");
    if (directoryExists(buildPath(content, "game")))
    {
        root.bundledContentRoot = content;
        root.mode = BuiltinResourceMode.bundled;
    }
    string[] markerDirectories = [
        buildNormalizedPath(executableDirectory, "..", "share", "bluelava"),
        executableDirectory,
    ];
    foreach (markerDirectory; markerDirectories)
    {
        string marker = buildPath(markerDirectory, bundleMarkerFileName);
        try
        {
            if (!.exists(marker) || !isFile(marker))
                continue;
        }
        catch (FileException)
        {
            continue;
        }
        root.mode = BuiltinResourceMode.bundled;
        root.bundleMarker = marker;
        string[] directories;
        foreach (relative; readBundleResourceDirectories(marker, root.bundleMarkerError))
            directories ~= buildNormalizedPath(markerDirectory, relative);
        return directories.length != 0 ? directories : [buildPath(markerDirectory, "resources")];
    }
    if (root.mode == BuiltinResourceMode.bundled)
    {
        return [buildPath(executableDirectory, "resources")];
    }
    return null;
}

/// Reads `{"format": 1, "game": {...}, "resources": ["resources"]}`. Only `format` and `resources`
/// matter to built-in resource lookup. Resource directories must be relative and stay inside the bundle.
private string[] readBundleResourceDirectories(string marker, out string error)
{
    string[] directories;
    try
    {
        JSONValue document = parseJSON(readText(marker));
        if (document.type != JSONType.object)
        {
            error = "the bundle marker is not a JSON object";
            return null;
        }
        const(JSONValue)* format = "format" in document;
        if (format is null || format.type != JSONType.integer || format.integer != bundleMarkerFormatVersion)
        {
            error = "the bundle marker's format is not 1";
            return null;
        }
        const(JSONValue)* resources = "resources" in document;
        if (resources is null)
            return null;
        if (resources.type != JSONType.array)
        {
            error = "the bundle marker's resources is not an array";
            return null;
        }
        foreach (entry; resources.array)
        {
            if (entry.type != JSONType.string || entry.str.length == 0 || isAbsolute(entry.str) ||
                entry.str.indexOf("..") >= 0)
            {
                error = "the bundle marker names a resource directory outside the bundle";
                return null;
            }
            directories ~= entry.str;
        }
    }
    catch (Exception exception)
    {
        error = "the bundle marker cannot be read: " ~ exception.msg;
        return null;
    }
    return directories;
}

/// Read-only provider of the resources that ship with Blue Lava, registered under `builtin`.
/// Identifiers are paths relative to the resources directory, such as `branding/icon.png`.
/// It reads files on request and keeps nothing; the context's ResourceCache does the caching.
final class BuiltinResourceProvider : ResourceProvider
{
    private BuiltinResourceRoot root;
    private bool destroyed;

    this(BuiltinResourceRoot root)
    {
        this.root = root;
    }

    bool exists(ResourceId identifier)
    {
        string path = filePath(identifier);
        try
        {
            return path !is null && .exists(path) && isFile(path);
        }
        catch (FileException)
        {
            return false;
        }
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        ResourceMetadata result;
        result.identifier = identifier;
        if (!exists(identifier))
            return result;
        try
        {
            result.byteSize = cast(size_t) getSize(filePath(identifier));
        }
        catch (FileException)
        {
            return ResourceMetadata(identifier);
        }
        result.typeName = "binary";
        result.mediaType = mediaTypeOf(identifier.value);
        return result;
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        OwnedResource result;
        result.identifier = identifier;
        result.metadata = metadata(identifier);
        if (result.metadata.typeName.length == 0)
            return result;
        try
        {
            result.bytes = assumeUnique(cast(ubyte[]) read(filePath(identifier)));
        }
        catch (FileException)
        {
            return OwnedResource(identifier, ResourceMetadata(identifier));
        }
        result.metadata.byteSize = result.bytes.length;
        return result;
    }

    void release(ResourceId identifier)
    {
        (cast(void) identifier);
    }

    void destroy()
    {
        destroyed = true;
    }

    private string filePath(ResourceId identifier)
    {
        if (destroyed || !validBuiltinIdentifier(identifier.value))
            return null;
        if (root.manifestFiles.length != 0)
        {
            const(string)* mapped = identifier.value in root.manifestFiles;
            return mapped is null ? null : *mapped;
        }
        return root.directory.length == 0 ? null : buildPath(root.directory, identifier.value);
    }
}

/// A built-in identifier is a relative path that stays inside the resources directory.
bool validBuiltinIdentifier(string identifier)
{
    if (identifier.length == 0 || identifier.startsWith("/") ||
        identifier.indexOf('\\') >= 0 || identifier.indexOf(':') >= 0 || identifier.indexOf('\0') >= 0)
        return false;
    foreach (segment; identifier.split("/"))
    {
        if (segment.length == 0 || segment == "." || segment == "..")
            return false;
    }
    return true;
}

private string mediaTypeOf(string identifier)
{
    switch (extension(identifier).toLower)
    {
    case ".png":
        return "image/png";
    case ".jpg":
    case ".jpeg":
        return "image/jpeg";
    case ".svg":
        return "image/svg+xml";
    case ".ttf":
        return "font/ttf";
    case ".otf":
        return "font/otf";
    case ".json":
        return "application/json";
    case ".txt":
        return "text/plain";
    default:
        return "application/octet-stream";
    }
}

private bool directoryExists(string path)
{
    try
    {
        return .exists(path) && isDir(path);
    }
    catch (FileException)
    {
        return false;
    }
}

/// Maps the resources listed in a Bazel runfiles manifest (`<runfiles path> <file path>` per line).
private string[string] readRunfilesManifest(string manifest)
{
    string[string] files;
    string prefix = builtinResourceRunfilesPath ~ "/";
    try
    {
        if (!.exists(manifest) || !isFile(manifest))
            return files;
        foreach (line; readText(manifest).lineSplitter)
        {
            ptrdiff_t separator = line.indexOf(' ');
            if (separator <= 0 || !line.startsWith(prefix))
                continue;
            string relative = line[prefix.length .. separator];
            string target = line[separator + 1 .. $];
            if (relative.length != 0 && target.length != 0)
                files[relative] = target;
        }
    }
    catch (Exception)
    {
        files = null;
    }
    return files;
}
