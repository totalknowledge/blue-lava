// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.cooker;

import bluelava.cooking.desktop : clearWindowsReadOnly, desktopIcons;
version (Windows)
{
    import bluelava.cooking.desktop : embedIcons;
}
else
{
    import bluelava.cooking.desktop : stageDesktopEntry;
}
import bluelava.core.builtin_resource : playerApplicationId;
import bluelava.cooking.project_model;
import bluelava.cooking.source_parser;
import bluelava.core.content_package : ContentPackageRecord, ContentPackageState,
    PackageResolutionResult, resolveContentPackages;
import bluelava.core.content_verification : canonicalManifestBytes, ContentDigest,
    SignedContentManifest;
import bluelava.core.domain : DomainConfig, validateDomainConfig;
import bluelava.core.navigation : navigationType;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope, ContentPackageKind,
    GameManifest, ManifestStatus, validateGameManifest;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, ModuleVersion;
import bluelava.core.prefab_model : Prefab, PrefabComponentTemplate, PrefabStatus, validatePrefabStructure;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceMetadata, ResourceProvider,
    ResourceProviderRegistry;
import bluelava.core.scripting : ScriptDefinition, scriptingApiSettingPrefix, scriptingLanguageSettingPrefix,
    ScriptEntryPoints, ScriptLanguage, validateScriptDefinition;
import bluelava.core.shader_model : ShaderDefinition, ShaderStage, validateShaderDefinition;
import bluelava.core.types : PropertyValue, PropertyValueKind, validIdentifier;
import bluelava.modules.cutscene.api : CutsceneDefinition, validateCutsceneDefinition;
import bluelava.modules.input.api : InputDefinitionDocument, InputFailure, InputStatus,
    validateInputDefinition;
import bluelava.modules.scene.sulfur_provider : canLoadScene, SceneInventory;
import std.exception : enforce;
import bluelava.modules.ui.api : UiDefinition, UiFailure, UiStatus, validateUiDefinition;
import bluelava.sulfur.native : sulfur_sha256_digest, sulfur_sha256_single,
    SULFUR_STATUS_SUCCESS;
import bluelava.wardrobe.native : BsonValue, WARDROBE_READ_WRITE;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : replace, split;
import std.conv : to;
import std.datetime : Clock, dur, SysTime;
import std.digest : LetterCase, toHexString;
import std.file : copy, DirEntry, dirEntries, exists, isDir, isFile, mkdirRecurse, read, readText,
    remove, rename, rmdirRecurse, setAttributes, SpanMode, thisExePath, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildPath, dirName, extension, relativePath, stripExtension;
import std.process : Config, environment, execute;
import std.string : indexOf, lineSplitter, strip, toLower;
import std.uuid : randomUUID;

/// Optional external Ed25519 signing callback invoked during cooking/packaging to sign
/// `canonicalManifestBytes(integrityManifest)` without embedding private keys in Blue Lava.
public alias ContentSignerDelegate = bool delegate(const(ubyte)[] canonicalBytes,
    out ubyte[64] signature, out string error);

/// Configuration options controlling a cooking run.
struct CookOptions
{
    bool forceRecook = false;
    string buildRootOverride;
    string gameDatabaseNameOverride;
    string[string] expansionDatabaseNameOverrides;
    string[string] modDatabaseNameOverrides;
    string shaderCompilerPath;
    string spirvValidatorPath;
    /// Optional per-package signing callbacks (keyed by package identifier).
    ContentSignerDelegate[string] packageSigners;
    /// Optional compiler/toolchain version tag included in incremental invalidation checks.
    string compilerVersionTag = "bluelava-cook-v3";
}

/// One file or directory copied into an assembled production bundle.
struct BundleAssetEntry
{
    string sourcePath;
    string relativeDestination;
    bool executable = false;
}

/// Full configuration for assembling a self-contained redistributable production bundle.
struct BundleAssemblyOptions
{
    string bundleOutputDir;
    string playerExecutablePath;
    string gameIdentifier;
    string gameTitle;
    string gameIcon;
    bool headless;
    string executableName;
    string readmePath;
    string builtinResourcesDir;
    BundleAssetEntry[] runtimeLibraries;
    /// Copied beside the executable instead of into `lib/`.
    BundleAssetEntry[] programLibraries;
    BundleAssetEntry[] workerExecutables;
    BundleAssetEntry[] licenseFiles;
    BundleAssetEntry[] licenseDirectories;
    string generatedNoticeText;
}

/// Structured error or warning produced during source discovery, validation, or cooking.
struct CookDiagnostic
{
    bool isError = true;
    string packageIdentifier;
    string sourcePath;
    string message;
}

/// Per-package cooking report usable by Development Player, Builder, Designer, and CI.
struct CookPackageReport
{
    string packageIdentifier;
    ContentPackageKind kind = ContentPackageKind.game;
    string databasePath;
    string databaseName;
    bool ok = false;
    bool reused = false;
    size_t cookedCount = 0;
    size_t deletedCount = 0;
    size_t unchangedCount = 0;
    string[] changedPointers;
    string[] deletedPointers;
    CookDiagnostic[] diagnostics;
}

/// Project-wide cooking report.
struct CookReport
{
    bool ok = false;
    string buildRoot;
    string contentRoot;
    string modRoot;
    CookPackageReport[] packages;
    CookDiagnostic[] diagnostics;
}

private struct SourceFileEntry
{
    string relativePathStr;
    string absolutePath;
    string category;
    string sha256Hex;
}

/// A source file's hash and the file details it was computed from.
private struct SourceFileHash
{
    ulong size;
    SysTime modified;
    SysTime changed;
    string sha256Hex;
}

/// Extensions of the scene formats Sulfur loads. Other files in `scene/`, such as textures, glTF
/// buffers and collision data, are not scenes themselves.
private immutable string[] sceneExtensions = [".x3d", ".gltf", ".glb", ".obj", ".fbx"];

private struct SceneCheck
{
    string fingerprint;
    CookDiagnostic[] problems;
}

/// Serves a package's source files under the resource identifiers they are cooked to.
private final class SourceSceneProvider : ResourceProvider
{
    private string[string] paths;
    private immutable(ubyte)[] delegate(string) reader;

    void add(string pointer, string path)
    {
        paths[pointer] = path;
    }

    bool exists(ResourceId identifier)
    {
        return reader !is null || (identifier.value in paths) !is null;
    }

    ResourceMetadata metadata(ResourceId identifier)
    {
        return ResourceMetadata(identifier);
    }

    OwnedResource retrieve(ResourceId identifier)
    {
        auto result = OwnedResource(identifier, metadata(identifier));
        if (reader !is null)
        {
            result.bytes = reader(identifier.value);
        }
        else if (auto path = identifier.value in paths)
        {
            result.bytes = cast(immutable(ubyte)[]) read(*path);
        }
        return result;
    }

    void release(ResourceId identifier)
    {
    }

    void destroy()
    {
    }
}

/// An entity whose scene is the imported resource. `prefab` may inherit the entity from its base.
struct ModelPlacement
{
    string prefab;
    string localId;
    string name;
}

/// A scene import is prepared from a snapshot. Only apply writes to the project.
final class ModelImport
{
    private string game, relative, settings;
    private string[] previousDependencies;
    private immutable(ubyte)[][string] files;
    private string missing;
    private bool ready;
    string source;
    bool refreshDependencies = true;
    bool inProject;
    SceneInventory inventory;
    string[] dependencies, warnings;

    string resource() const
    {
        return "@scene:" ~ relative;
    }

    private this(string root, string target)
    {
        import std.path : buildNormalizedPath, isAbsolute;
        enforce(root.length, "Open a project first.");
        game = buildNormalizedPath(absolutePath(root));
        if (target.startsWith("content://") || target.startsWith("game://"))
        {
            target = target[target.indexOf("://") + 3 .. $];
        }
        enforce(target.startsWith("@scene:"), "Expected @scene: followed by the project model path.");
        relative = target["@scene:".length .. $];
        enforce(validPath(relative) && sceneExtensions.canFind(extension(relative).toLower),
            "Invalid scene resource: " ~ target);
        settings = child(game, ".bluelava/imports/" ~ relative ~ ".json");
        if (exists(settings))
        {
            auto record = parseJSON(readText(settings));
            string path = record["source"].str;
            enforce(path.length && !isAbsolute(path) && !path.canFind(':') && !path.canFind('\0'),
                "Invalid relative source in " ~ settings);
            source = buildNormalizedPath(game, path);
            refreshDependencies = record["refreshDependencies"].boolean;
            foreach (dependency; record["dependencies"].array)
            {
                previousDependencies ~= dependency.str;
            }
        }
    }

    static ModelImport forResource(string root, string target)
    {
        auto model = new ModelImport(root, target);
        enforce(model.source.length || (exists(model.destination()) && isFile(model.destination())),
            "Unknown scene resource: " ~ target);
        return model;
    }

    static ModelImport forSource(string root, string path)
    {
        import std.path : buildNormalizedPath;
        string file = buildNormalizedPath(absolutePath(path));
        enforce(exists(file) && isFile(file), "There is no file at " ~ file);
        string local = relativePath(file, buildNormalizedPath(absolutePath(root), "scene")).replace("\\", "/");
        if (validPath(local))
        {
            auto model = new ModelImport(root, "@scene:" ~ local);
            model.inProject = true;
            return model;
        }
        ModelImport linked;
        foreach (model; savedImports(root))
        {
            if (model.source == file)
            {
                enforce(linked is null, "Multiple resources use this file. Select a placement to reimport.");
                linked = model;
            }
        }
        if (linked !is null)
        {
            return linked;
        }
        string name = baseName(file);
        string stem = name.stripExtension;
        for (size_t index = 1; ; ++index)
        {
            string suffix = index == 1 ? "" : "-" ~ index.to!string;
            auto model = new ModelImport(root, "@scene:models/" ~ stem ~ suffix ~ name[stem.length .. $]);
            if (!model.source.length && !exists(model.destination()))
            {
                model.source = file;
                return model;
            }
        }
    }

    /// Whether the project records an external source for `target`.
    static bool linked(string root, string target)
    {
        return exists(buildPath(root, ".bluelava", "imports", target[target.indexOf("@scene:") + 7 .. $] ~ ".json"));
    }

    private static ModelImport[] savedImports(string root)
    {
        ModelImport[] result;
        string folder = child(root, ".bluelava/imports");
        if (exists(folder))
        {
            foreach (entry; dirEntries(folder, "*.json", SpanMode.depth, false))
            {
                if (entry.isFile && !entry.isSymlink)
                {
                    string target = relativePath(entry.name, folder).stripExtension.replace("\\", "/");
                    result ~= new ModelImport(root, "@scene:" ~ target);
                }
            }
        }
        return result;
    }

    private static bool validPath(string path)
    {
        if (!path.length || path.canFind(':') || path.canFind('\\') || path.canFind('\0') || path.canFind(".."))
        {
            return false;
        }
        foreach (part; path.split("/"))
        {
            if (!part.length || part == ".")
            {
                return false;
            }
        }
        return true;
    }

    private static string child(string root, string path)
    {
        import std.file : isSymlink;
        enforce(validPath(path), "Invalid model path: " ~ path);
        foreach (part; path.split("/"))
        {
            root = buildPath(root, part);
            enforce(!exists(root) || !isSymlink(root), "Model path contains a symbolic link: " ~ root);
        }
        return root;
    }

    private string destination()
    {
        return child(game, "scene/" ~ relative);
    }

    string[] outputPaths() { return files.keys; }

    string dependencyPrefix() const
    {
        return resource()[0 .. $ - baseName(relative).length];
    }

    private immutable(ubyte)[] loadFile(string pointer)
    {
        string prefix = dependencyPrefix();
        enforce(pointer.startsWith(prefix), "Dependency outside the model folder: " ~ pointer);
        string name = pointer[prefix.length .. $];
        string target = child(dirName(destination()), name);
        if (auto bytes = target in files)
        {
            return *bytes;
        }
        bool main = pointer == resource();
        string path = main ? source : refreshDependencies ? child(dirName(source), name) : target;
        if (!exists(path) || !isFile(path))
        {
            missing = path;
            return null;
        }
        auto data = cast(immutable(ubyte)[]) read(path);
        if (!main)
        {
            dependencies ~= name;
        }
        files[target] = data;
        return data;
    }

    void prepare()
    {
        import std.path : buildNormalizedPath, isAbsolute;
        ready = false;
        files = null;
        dependencies = warnings = null;
        missing = null;
        inventory = SceneInventory.init;
        enforce(source.length, "Choose the original model file to link this resource.");
        source = buildNormalizedPath(absolutePath(source));
        string path = relativePath(source, game).replace("\\", "/");
        enforce(!isAbsolute(path) && !path.canFind(':'), "Keep the source on the project drive.");
        enforce(extension(source).toLower == extension(relative).toLower,
            "Choose a source with the same file format as " ~ resource());
        auto provider = new SourceSceneProvider;
        provider.reader = &loadFile;
        auto registry = new ResourceProviderRegistry;
        scope (exit) cast(void) registry.destroy();
        enforce(registry.add("game", provider), "Cannot register model resources.");
        string reason;
        bool loaded = canLoadScene(registry, "content://" ~ resource(), reason, &inventory);
        enforce(!missing.length, "Missing model file or dependency: " ~ missing);
        enforce(loaded, source ~ ": " ~ reason);
        dependencies.sort();
        warnings = inventory.warnings;
        if (refreshDependencies && dependencies.length)
        {
            checkDependencyTargets();
        }
        checkBindings();
        JSONValue record;
        record["source"] = path;
        record["refreshDependencies"] = refreshDependencies;
        record["dependencies"] = dependencies;
        files[settings] = cast(immutable(ubyte)[]) (record.toPrettyString() ~ "\n");
        ready = true;
    }

    private void checkDependencyTargets()
    {
        auto saved = savedImports(game);
        foreach (name; dependencies)
        {
            string target = child(dirName(destination()), name);
            if (!exists(target) || read(target) == files[target])
            {
                continue;
            }
            bool linked = exists(settings) ? previousDependencies.canFind(name) : exists(destination());
            enforce(linked, "Another file already exists at " ~ target ~ ". Keep project dependencies or rename it.");
            foreach (other; saved)
            {
                if (other.settings == settings)
                {
                    continue;
                }
                enforce(other.destination() != target, "A dependency would replace " ~ other.resource());
                foreach (dependency; other.previousDependencies)
                {
                    if (child(dirName(other.destination()), dependency) == target &&
                        dirName(other.source) != dirName(source))
                    {
                        throw new Exception(name ~ " is also used by " ~ other.resource() ~
                            " from another source. Keep project dependencies or rename the source dependency.");
                    }
                }
            }
        }
    }

    private static string propertyText(ref const PrefabComponentTemplate component, string key)
    {
        foreach (ref value; component.properties)
        {
            if (value.identifier == key)
            {
                return value.value.stringValue;
            }
        }
        return null;
    }

    private bool placedBy(ref const PrefabComponentTemplate component)
    {
        string scene = propertyText(component, "scene");
        return scene == resource() || scene == "content://" ~ resource() || scene == "game://" ~ resource();
    }

    /// The prefab entities that show this resource, including the ones a prefab inherits.
    ModelPlacement[] placements()
    {
        import bluelava.core.prefab : PrefabRegistry;
        string folder = buildPath(game, "prefab");
        if (!exists(folder))
        {
            return null;
        }
        Prefab[] prefabs;
        auto registry = new PrefabRegistry(null);
        foreach (entry; dirEntries(folder, "*.json", SpanMode.depth, false))
        {
            Prefab prefab;
            string error;
            if (parsePrefabJson(readText(entry.name), baseName(entry.name).stripExtension, prefab, error))
            {
                prefabs ~= prefab;
                cast(void) registry.register(prefab);
            }
        }
        prefabs.sort!((a, b) => a.identifier < b.identifier);
        ModelPlacement[] result;
        foreach (ref prefab; prefabs)
        {
            Prefab merged;
            string failedSubject;
            bool resolved = prefab.basePrefabIdentifier.length != 0 &&
                registry.resolveMerged(prefab.identifier, merged, failedSubject) == PrefabStatus.success;
            foreach (ref entity; resolved ? merged.entities : prefab.entities)
            {
                if (entity.components.canFind!(component => placedBy(component)))
                {
                    result ~= ModelPlacement(prefab.identifier, entity.localId, entity.name);
                }
            }
        }
        return result;
    }

    private void checkBindings()
    {
        string folder = buildPath(game, "prefab");
        if (!exists(folder))
        {
            return;
        }
        foreach (entry; dirEntries(folder, "*.json", SpanMode.depth, false))
        {
            Prefab prefab;
            string error;
            if (!parsePrefabJson(readText(entry.name), baseName(entry.name), prefab, error))
            {
                warnings ~= entry.name ~ ": " ~ error;
                continue;
            }
            bool[string] hosts;
            foreach (ref entity; prefab.entities)
            {
                foreach (ref component; entity.components)
                {
                    if (!placedBy(component))
                    {
                        continue;
                    }
                    hosts[entity.localId] = true;
                    string clip = propertyText(component, "defaultAnimation");
                    if (clip.length && !inventory.clips.canFind(clip))
                    {
                        warnings ~= prefab.identifier ~ "/" ~ entity.localId ~ " missing clip " ~ clip;
                    }
                }
            }
            foreach (ref entity; prefab.entities)
            {
                if (!entity.relationships.canFind!(rel => rel.name == "bluelava.scene.host" &&
                    (rel.targetLocalId in hosts) !is null))
                {
                    continue;
                }
                foreach (ref component; entity.components)
                {
                    string key = component.typeIdentifier == "bluelava.scene.node" ? "node" :
                        component.typeIdentifier == "bluelava.scene.mount" ? "parent" : null;
                    string node = key.length ? propertyText(component, key) : null;
                    if (node.length && !inventory.nodes.canFind(node))
                    {
                        warnings ~= prefab.identifier ~ "/" ~ entity.localId ~ " missing node " ~ node;
                    }
                }
            }
        }
    }

    void apply()
    {
        enforce(ready, "Preview the model before importing.");
        ready = false;
        string stage = child(game, ".bluelava/" ~ randomUUID().toString());
        mkdirRecurse(stage);
        string[] installed;
        string[string] backups;
        try
        {
            string[string] staged;
            foreach (target, bytes; files)
            {
                child(game, relativePath(target, game).replace("\\", "/"));
                if (!refreshDependencies && target != destination() && target != settings)
                {
                    enforce(exists(target) && read(target) == bytes, "Dependency changed. Reload the preview: " ~ target);
                    continue;
                }
                if (exists(target) && read(target) == bytes)
                {
                    continue;
                }
                mkdirRecurse(dirName(target));
                string temporary = buildPath(stage, staged.length.to!string);
                write(temporary, bytes);
                staged[target] = temporary;
            }
            foreach (target, temporary; staged)
            {
                if (exists(target))
                {
                    string backup = temporary ~ ".bak";
                    rename(target, backup);
                    backups[target] = backup;
                }
                rename(temporary, target);
                installed ~= target;
            }
        }
        catch (Exception failure)
        {
            foreach (target; installed)
            {
                remove(target);
            }
            foreach (target, backup; backups)
            {
                rename(backup, target);
            }
            rmdirRecurse(stage);
            throw failure;
        }
        rmdirRecurse(stage);
    }
}

private struct CookStateRecord
{
    string fingerprint;
    string[string] fileHashes;
    string[][string] filePointers;
    string[string] digestHexByPointer;
}

/// Computes lowercase SHA-256 hex digest using Sulfur Math (CPU, no Vulkan required).
public bool sha256Bytes(const(ubyte)[] data, out ubyte[32] digest)
{
    sulfur_sha256_digest raw;
    if (sulfur_sha256_single(data.length == 0 ? null : data.ptr, data.length, &raw) !=
        SULFUR_STATUS_SUCCESS)
    {
        return false;
    }
    digest = raw.bytes;
    return true;
}

public string sha256HexString(const(ubyte)[] data)
{
    ubyte[32] d;
    if (!sha256Bytes(data, d)) return "";
    return toHexString!(LetterCase.lower)(d)[].idup;
}

/// Clear the read-only attribute Bazel leaves on Windows build outputs.
private void clearGeneratedTreeReadOnly(string path)
{
    version (Windows)
    {
        if (path.length == 0 || !exists(path))
        {
            return;
        }
        clearWindowsReadOnly(path);
        if (isDir(path))
        {
            foreach (entry; dirEntries(path, SpanMode.depth))
            {
                clearWindowsReadOnly(entry.name);
            }
        }
    }
}

/// Rename a generated file or directory. Windows reports Access is denied when the
/// destination already exists, when a file inside the source is still open, or when
/// an indexer briefly holds a newly written file, so clear read-only bits and retry.
private void renameGeneratedPath(string from, string to)
{
    version (Windows)
    {
        import core.thread : Thread;
        import core.time : msecs;

        clearGeneratedTreeReadOnly(from);
        Exception last;
        foreach (attempt; 0 .. 40)
        {
            try
            {
                rename(from, to);
                return;
            }
            catch (Exception ex)
            {
                last = ex;
                Thread.sleep(msecs(50));
            }
        }
        throw last;
    }
    else
    {
        rename(from, to);
    }
}

/// Replace `destinationPath` with a fully written staging directory.
/// The destination is moved aside first so Windows never renames onto an existing directory.
private void activateGeneratedDirectory(string stagePath, string destinationPath, string backupPath)
{
    bool movedExisting = false;
    try
    {
        if (exists(destinationPath))
        {
            renameGeneratedPath(destinationPath, backupPath);
            movedExisting = true;
        }
        if (exists(destinationPath))
        {
            throw new Exception("destination '" ~ destinationPath ~ "' is still present");
        }
        renameGeneratedPath(stagePath, destinationPath);
        if (movedExisting && exists(backupPath))
        {
            try removeGeneratedDirectory(backupPath); catch (Exception) {}
        }
    }
    catch (Exception ex)
    {
        if (movedExisting && exists(backupPath) && !exists(destinationPath))
        {
            try renameGeneratedPath(backupPath, destinationPath); catch (Exception) {}
        }
        throw ex;
    }
}

/// Delete a generated directory. Windows refuses to delete a read-only file and
/// reports that refusal as access denied, so clear the attribute first.
void removeGeneratedDirectory(string path)
{
    if (path.length == 0 || !exists(path))
    {
        return;
    }
    clearGeneratedTreeReadOnly(path);
    version (Windows)
    {
        import core.thread : Thread;
        import core.time : msecs;

        Exception last;
        foreach (attempt; 0 .. 40)
        {
            try
            {
                rmdirRecurse(path);
                return;
            }
            catch (Exception ex)
            {
                last = ex;
                if (!exists(path))
                {
                    return;
                }
                clearGeneratedTreeReadOnly(path);
                Thread.sleep(msecs(50));
            }
        }
        throw last;
    }
    else
    {
        rmdirRecurse(path);
    }
}

private void bestEffortRemoveDir(string path)
{
    if (path.length != 0 && exists(path))
    {
        try removeGeneratedDirectory(path); catch (Exception) {}
    }
}

private void bestEffortRemoveFile(string path)
{
    if (path.length != 0 && exists(path))
    {
        try remove(path); catch (Exception) {}
    }
}

private bool hexToBytes32(string hex, out ubyte[32] outBytes)
{
    if (hex.length != 64) return false;
    static int nibble(char c)
    {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    }
    for (size_t i = 0; i < 32; ++i)
    {
        int hi = nibble(hex[i * 2]);
        int lo = nibble(hex[i * 2 + 1]);
        if (hi < 0 || lo < 0) return false;
        outBytes[i] = cast(ubyte) ((hi << 4) | lo);
    }
    return true;
}

private bool applyCookConfigOverrides(ref ProjectConfig config, const CookOptions options,
    out string error)
{
    if (options.gameDatabaseNameOverride.length != 0)
    {
        if (!validIdentifier(options.gameDatabaseNameOverride))
        {
            error = "Overridden game database name '" ~ options.gameDatabaseNameOverride ~
                "' is not a valid identifier";
            return false;
        }
        config.gameDatabaseName = options.gameDatabaseNameOverride;
    }
    foreach (id, name; options.expansionDatabaseNameOverrides)
    {
        if (!validIdentifier(name))
        {
            error = "Overridden expansion database name '" ~ name ~ "' for '" ~ id ~
                "' is not a valid identifier";
            return false;
        }
        config.expansionDatabaseNames[id] = name;
    }
    foreach (id, name; options.modDatabaseNameOverrides)
    {
        if (!validIdentifier(name))
        {
            error = "Overridden mod database name '" ~ name ~ "' for '" ~ id ~
                "' is not a valid identifier";
            return false;
        }
        config.modDatabaseNames[id] = name;
    }
    error = null;
    return true;
}

version (Windows)
{
    private void configureWindowsLibraries(string executable, string stageBundle,
        const BundleAssetEntry[] libraries)
    {
        import core.sys.windows.windows : BeginUpdateResourceW, EndUpdateResourceW, FindResourceW,
            FreeLibrary, GetLastError, LOAD_LIBRARY_AS_DATAFILE, LoadLibraryExW, MAKEINTRESOURCEW, UpdateResourceW;
        import std.exception : enforce;
        import std.utf : toUTF16z;
        import std.windows.syserror : WindowsException, wenforce;

        enum header = `<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">`;
        enum identity = `<assemblyIdentity type="win32" name="lib" version="1.0.0.0" processorArchitecture="amd64"/>`;
        enum application = header ~
            `<assemblyIdentity type="win32" name="BlueLava.Player" version="1.0.0.0" processorArchitecture="amd64"/>` ~
            "<dependency><dependentAssembly>" ~ identity ~ "</dependentAssembly></dependency></assembly>";
        string assembly = header ~ identity;
        foreach (ref library; libraries)
        {
            string name = library.relativeDestination.length != 0
                ? library.relativeDestination : baseName(library.sourcePath);
            enforce(name == baseName(name) && name.toLower.endsWith(".dll") &&
                name.indexOf('"') < 0 && name.indexOf('<') < 0 && name.indexOf('&') < 0,
                "Invalid runtime DLL name: " ~ name);
            assembly ~= `<file name="` ~ name ~ `"/>`;
        }
        mkdirRecurse(buildPath(stageBundle, "lib"));
        write(buildPath(stageBundle, "lib", "lib.manifest"), assembly ~ "</assembly>");

        clearWindowsReadOnly(executable);
        auto path = executable.toUTF16z;
        auto manifestType = MAKEINTRESOURCEW(24);
        auto processManifest = MAKEINTRESOURCEW(1);
        auto image = wenforce(LoadLibraryExW(path, null, LOAD_LIBRARY_AS_DATAFILE), "Inspect Player resources");
        bool embedded = FindResourceW(image, processManifest, manifestType) !is null;
        wenforce(FreeLibrary(image), "Close Player resources");
        enforce(!embedded, "Cannot replace a custom Player's embedded application manifest");

        auto data = application.dup;
        auto update = wenforce(BeginUpdateResourceW(path, false), "Open Player for manifest update");
        if (!UpdateResourceW(update, manifestType, processManifest, 0, data.ptr, cast(uint) data.length))
        {
            auto failure = new WindowsException(GetLastError(), "Embed Player application manifest");
            wenforce(EndUpdateResourceW(update, true), "Discard Player manifest update");
            throw failure;
        }
        wenforce(EndUpdateResourceW(update, false), "Save Player application manifest");
    }
}

private void stageApplicationIcon(string executable, string stageBundle, const CookReport report,
    const BundleAssemblyOptions options)
{
    import std.stdio : stderr;
    version (Windows)
    {
        enum multiple = true;
    }
    else
    {
        enum multiple = false;
        if (options.headless)
        {
            return;
        }
    }

    ubyte[][] icons;
    string uri = options.gameIcon;
    foreach (prefix; ["content://", "game://", options.gameIdentifier ~ "://"])
    {
        if (!uri.startsWith(prefix ~ "@"))
        {
            continue;
        }
        foreach (ref pkg; report.packages)
        {
            if (pkg.kind != ContentPackageKind.game)
            {
                continue;
            }
            auto provider = WardrobeResourceProvider.open(pkg.databasePath);
            if (provider is null)
            {
                throw new Exception("Unable to open cooked game for icon lookup: " ~ pkg.databasePath);
            }
            scope (failure) provider.destroy();
            auto resource = ResourceId(uri[prefix.length .. $]);
            auto data = provider.retrieve(resource);
            icons = desktopIcons(data.bytes, multiple);
            provider.release(resource);
            string error;
            if (!provider.closeChecked(error))
            {
                throw new Exception(error);
            }
            break;
        }
        break;
    }
    if (icons.length == 0)
    {
        if (uri.length != 0 && uri != "builtin://branding/icon.png")
        {
            stderr.writeln("Unable to load game icon '", uri, "', using Blue Lava branding.");
        }
        // A Player taken directly from a Windows build may not have release icons yet.
        string fallback = buildPath(options.builtinResourcesDir, "branding", "icon.png");
        if (options.builtinResourcesDir.length != 0 && exists(fallback))
        {
            icons = desktopIcons(cast(ubyte[]) read(fallback), multiple);
            if (icons.length == 0)
            {
                throw new Exception("Invalid Blue Lava icon: " ~ fallback);
            }
        }
    }
    version (Windows)
    {
        if (icons.length != 0)
        {
            embedIcons(executable, icons);
        }
    }
    else
    {
        stageDesktopEntry(stageBundle, playerApplicationId(options.gameIdentifier),
            options.gameTitle, baseName(executable), icons.length != 0 ? icons[0] : null);
    }
}

version (Windows)
{
    package(bluelava.cooking) enum desktopInstaller = "install.cmd";
}
else
{
    package(bluelava.cooking) enum desktopInstaller = "install.sh";
}

private void makeExecutable(string path)
{
    version (Posix)
    {
        setAttributes(path, octal!755);
    }
}

private enum octal(int n) = {
    int result = 0;
    int factor = 1;
    int value = n;
    while (value > 0)
    {
        result += (value % 10) * factor;
        factor *= 8;
        value /= 10;
    }
    return result;
}();

private string describeManifestProblem(const GameManifest manifest, ManifestStatus status)
{
    import bluelava.core.persistence_model : validatePersistenceManifestConfig;

    string reason;
    if (status == ManifestStatus.invalidPersistenceConfig &&
        !validatePersistenceManifestConfig(manifest.persistence, reason))
    {
        return status.to!string ~ ": " ~ reason;
    }
    return status.to!string;
}

/// Reusable content cooker shared by Development Player, Builder, Designer, and automated builds.
/// Cooks editable source project directories into Wardrobe content databases using incremental
/// SHA-256 tracking, staged atomic swaps, and `wardrobe_close_checked`.
final class ContentCooker
{
    /// Hashes from earlier cooks by this cooker, by absolute path, so live reload does not read unchanged files.
    private SourceFileHash[string] sourceHashes;
    /// Results of the last scene check of each package, by source directory, so live reload does not load
    /// every scene again while an unchanged one stays broken.
    private SceneCheck[string] sceneChecks;

    /// Cooks all discovered packages in `projectRoot` according to `project.json` and `options`.
    CookReport cookProject(string projectRoot, CookOptions options = CookOptions.init)
    {
        CookReport report;
        ProjectConfig config;
        string err;
        if (!loadProjectConfig(projectRoot, config, err) ||
            !applyCookConfigOverrides(config, options, err))
        {
            report.ok = false;
            report.diagnostics ~= CookDiagnostic(true, "", projectRoot, err);
            return report;
        }

        string buildRoot = options.buildRootOverride.length != 0
            ? options.buildRootOverride : resolveProjectPath(projectRoot, config.buildRoot);
        report.buildRoot = buildRoot;
        report.contentRoot = buildPath(buildRoot, "content");
        report.modRoot = buildPath(buildRoot, "mod");

        SourcePackageLayout[] layouts;
        if (!discoverSourcePackages(projectRoot, config, layouts, err, buildRoot))
        {
            report.ok = false;
            report.diagnostics ~= CookDiagnostic(true, config.projectIdentifier, projectRoot, err);
            return report;
        }

        string stateDir = buildPath(buildRoot, ".cook-state");
        mkdirRecurse(stateDir);

        // Pre-compute manifest hashes so dependency manifest changes trigger dependent recooks.
        string[string] manifestHashes;
        foreach (ref layout; layouts)
        {
            if (exists(layout.manifestPath) && isFile(layout.manifestPath))
            {
                auto bytes = cast(const(ubyte)[]) read(layout.manifestPath);
                manifestHashes[layout.packageIdentifier] = sha256HexString(bytes);
            }
        }

        report.ok = true;
        foreach (ref layout; layouts)
        {
            CookPackageReport pkgRep = cookPackage(layout, config, stateDir, options, manifestHashes);
            report.packages ~= pkgRep;
            foreach (d; pkgRep.diagnostics)
                report.diagnostics ~= d;
            if (!pkgRep.ok)
                report.ok = false;
        }
        return report;
    }

    /// Validates a development project's configuration, manifests, package dependency graph,
    /// all typed authored JSON definitions and all authored scenes without writing any cooked outputs.
    CookReport validateProject(string projectRoot, CookOptions options = CookOptions.init)
    {
        CookReport report;
        ProjectConfig config;
        string err;
        if (!loadProjectConfig(projectRoot, config, err) ||
            !applyCookConfigOverrides(config, options, err))
        {
            report.ok = false;
            report.diagnostics ~= CookDiagnostic(true, "", projectRoot, err);
            return report;
        }

        string buildRoot = options.buildRootOverride.length != 0
            ? options.buildRootOverride : resolveProjectPath(projectRoot, config.buildRoot);
        report.buildRoot = buildRoot;
        report.contentRoot = buildPath(buildRoot, "content");
        report.modRoot = buildPath(buildRoot, "mod");

        SourcePackageLayout[] layouts;
        if (!discoverSourcePackages(projectRoot, config, layouts, err, buildRoot))
        {
            report.ok = false;
            report.diagnostics ~= CookDiagnostic(true, config.projectIdentifier, projectRoot, err);
            return report;
        }

        report.ok = true;
        ContentPackageRecord[] records;
        string[] allIds;
        bool hasBaseGame = false;

        foreach (ref layout; layouts)
        {
            CookPackageReport pkgRep;
            pkgRep.packageIdentifier = layout.packageIdentifier;
            pkgRep.kind = layout.kind;
            pkgRep.databaseName = layout.databaseName;
            pkgRep.databasePath = layout.cookedDatabasePath;
            pkgRep.ok = true;

            if (!validIdentifier(layout.databaseName))
            {
                pkgRep.ok = false;
                pkgRep.diagnostics ~= CookDiagnostic(true, layout.packageIdentifier, layout.manifestPath,
                    "Configured database name '" ~ layout.databaseName ~ "' is not a valid identifier");
            }

            string manText;
            try
            {
                manText = readText(layout.manifestPath);
            }
            catch (Exception ex)
            {
                pkgRep.ok = false;
                pkgRep.diagnostics ~= CookDiagnostic(true, layout.packageIdentifier, layout.manifestPath,
                    "Unable to read manifest: " ~ ex.msg);
                report.packages ~= pkgRep;
                report.diagnostics ~= pkgRep.diagnostics;
                report.ok = false;
                continue;
            }

            GameManifest manifest;
            string parseErr;
            if (!parseManifestJson(manText, manifest, parseErr))
            {
                pkgRep.ok = false;
                pkgRep.diagnostics ~= CookDiagnostic(true, layout.packageIdentifier, layout.manifestPath, parseErr);
                report.packages ~= pkgRep;
                report.diagnostics ~= pkgRep.diagnostics;
                report.ok = false;
                continue;
            }

            if (manifest.identifier.length != 0)
            {
                pkgRep.packageIdentifier = manifest.identifier;
                layout.packageIdentifier = manifest.identifier;
            }
            pkgRep.kind = manifest.packageKind;
            layout.kind = manifest.packageKind;
            if (manifest.packageKind == ContentPackageKind.game)
            {
                hasBaseGame = true;
            }

            ManifestStatus mStatus = validateGameManifest(manifest);
            if (mStatus != ManifestStatus.success)
            {
                pkgRep.ok = false;
                pkgRep.diagnostics ~= CookDiagnostic(true, pkgRep.packageIdentifier, layout.manifestPath,
                    "Manifest validation failed: " ~ describeManifestProblem(manifest, mStatus));
            }
            else
            {
                ContentPackageRecord rec;
                rec.manifest = manifest;
                rec.state = ContentPackageState.available;
                rec.enabled = true;
                records ~= rec;
                allIds ~= manifest.identifier;
            }

            SourceFileEntry[] files;
            if (!scanSourceFiles(layout.sourceDirectory, layout.manifestPath, files, parseErr))
            {
                pkgRep.ok = false;
                pkgRep.diagnostics ~= CookDiagnostic(true, pkgRep.packageIdentifier, layout.sourceDirectory, parseErr);
            }
            else
            {
                foreach (ref f; files)
                {
                    string fileErr;
                    if (!validateSingleFile(f, layout, manifest, fileErr))
                    {
                        pkgRep.ok = false;
                        pkgRep.diagnostics ~= CookDiagnostic(true, pkgRep.packageIdentifier,
                            f.relativePathStr, fileErr);
                    }
                    else
                    {
                        ++pkgRep.cookedCount;
                    }
                }
                CookDiagnostic[] sceneProblems = checkScenes(files, layout) ~ checkTimeline(files, layout, manifest);
                if (sceneProblems.length != 0)
                {
                    pkgRep.ok = false;
                    pkgRep.diagnostics ~= sceneProblems;
                }
            }

            report.packages ~= pkgRep;
            foreach (d; pkgRep.diagnostics)
            {
                report.diagnostics ~= d;
            }
            if (!pkgRep.ok)
            {
                report.ok = false;
            }
        }

        if (hasBaseGame && records.length > 0)
        {
            PackageResolutionResult res = resolveContentPackages(records, allIds);
            if (!res.ok)
            {
                report.ok = false;
                foreach (resErr; res.errors)
                {
                    report.diagnostics ~= CookDiagnostic(true, config.projectIdentifier, projectRoot, resErr);
                }
            }
            foreach (warn; res.warnings)
            {
                report.diagnostics ~= CookDiagnostic(false, config.projectIdentifier, projectRoot, warn);
            }
        }

        return report;
    }

    /// Lists the Sulfur language adapters to include with a project: the ones its `scriptPolicy` selects,
    /// or the ones its scripts use when it has no `scriptPolicy`. `unselected` describes each script
    /// whose language is not selected. Scripts inside X3D documents run as JavaScript.
    static bool resolveScriptLanguages(string projectRoot, const ProjectConfig config,
        out string[] languages, out string[] unselected, out string error)
    {
        languages = config.scriptLanguages.dup;
        void use(string language, string source)
        {
            if (languages.canFind(language))
            {
                return;
            }
            if (config.scriptLanguagesSelected)
            {
                unselected ~= source ~ " uses " ~ language ~ ", but " ~ language ~ " is not selected for this " ~
                    "project. Select it on the Script page in Designer, or set scriptPolicy." ~
                    (language == "webassembly" ? "wasm" : language) ~ ".enabled to true in project.json.";
                return;
            }
            languages ~= language;
        }

        SourcePackageLayout[] layouts;
        if (!discoverSourcePackages(projectRoot, config, layouts, error))
        {
            return false;
        }
        foreach (ref layout; layouts)
        {
            try
            {
                foreach (entry; dirEntries(layout.sourceDirectory, SpanMode.depth))
                {
                    string relative = relativePath(entry.name, layout.sourceDirectory).replace("\\", "/");
                    string suffix = extension(relative).toLower();
                    if (relative.startsWith(".") || relative.startsWith("script/src/") || !entry.isFile)
                    {
                        continue;
                    }
                    if (relative.startsWith("script/") && suffix == ".json")
                    {
                        ScriptDefinition definition;
                        if (!parseScriptDefinitionJson(readText(entry.name), "script", definition, error))
                        {
                            error = entry.name ~ ": " ~ error;
                            return false;
                        }
                        use(definition.language, relative);
                    }
                    else if ((suffix == ".x3d" || suffix == ".x3dv" || suffix == ".wrl") &&
                        (cast(const(char)[]) read(entry.name)).indexOf("Script") >= 0)
                    {
                        use("javascript", relative);
                    }
                }
            }
            catch (Exception ex)
            {
                error = "Unable to read the scripts in '" ~ layout.sourceDirectory ~ "': " ~ ex.msg;
                return false;
            }
        }
        languages.sort();
        unselected.sort();
        return true;
    }

    /// Lists the scripts of the base game that request an API its settings do not allow. The Player
    /// refuses to start those scripts, so builds and runs report them first.
    static string[] scriptApiProblems(string projectRoot, const ProjectConfig config)
    {
        string game = buildPath(resolveProjectPath(projectRoot, config.sourceRoot), "game");
        string folder = buildPath(game, "script");
        string[] problems;
        if (!exists(folder) || !isDir(folder))
        {
            return problems;
        }
        const bool[string] allowed = readScriptApiSettings(game);
        foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
        {
            string relative = relativePath(entry.name, game).replace("\\", "/");
            ScriptDefinition definition;
            string error;
            if (!entry.isFile || relative.startsWith("script/src/") ||
                !parseScriptDefinitionJson(readText(entry.name), "script", definition, error))
            {
                continue;
            }
            foreach (surface; definition.requiredSurfaces)
            {
                string api = surface.to!string;
                if (!allowed.get(api, false))
                {
                    problems ~= relative ~ " requests the " ~ api ~ " API, but the project does not allow it. " ~
                        "Choose Allow in project on the Script page in Designer, or set " ~
                        scriptingApiSettingPrefix ~ api ~ " to true in the game's configuration.";
                }
            }
        }
        problems.sort();
        return problems;
    }

    /// Checks that a Java script runs from a compiled class or JAR in its own package and that every
    /// callback it names is there. A missing artifact is an error only when `requireArtifact` is set,
    /// because validation does not run the script build that creates it.
    private static bool validateJavaScript(const ScriptDefinition definition, const SourcePackageLayout layout,
        bool requireArtifact, out string error)
    {
        if (definition.language != ScriptLanguage.java.to!string)
        {
            return true;
        }
        if (!definition.compiled)
        {
            error = "Java scripts run from a compiled class or JAR. Choose the artifact and attach the script again " ~
                "on the Script page in Designer, or set resource to the artifact and compiled to true.";
            return false;
        }
        string program;
        foreach (prefix; ["@script:", "content://@script:", layout.packageIdentifier ~ "://@script:",
            layout.kind == ContentPackageKind.game ? "game://@script:" : "@script:"])
        {
            if (definition.resource.startsWith(prefix))
            {
                program = definition.resource[prefix.length .. $];
            }
        }
        if (program.length == 0)
        {
            return true;
        }
        string path = buildPath(layout.sourceDirectory, "script", program);
        if (!exists(path) || !isFile(path))
        {
            error = "the compiled Java artifact script/" ~ program ~ " does not exist. Compile it with " ~
                "the script/src build script and --dev-trust, or choose another artifact on the Script page in Designer.";
            return !requireArtifact;
        }
        JavaClass[] classes;
        bool isArchive;
        if (!readJavaArtifact(cast(const(ubyte)[]) read(path), classes, isArchive, error))
        {
            error = "script/" ~ program ~ ": " ~ error ~ ".";
            return false;
        }
        foreach (phase; __traits(allMembers, ScriptEntryPoints))
        {
            string entry = __traits(getMember, definition.entryPoints, phase);
            if (entry.length != 0 && !resolveJavaEntry(classes, isArchive, entry, 3, error))
            {
                error = "script/" ~ program ~ ": " ~ phase ~ " callback: " ~ error ~ ".";
                return false;
            }
        }
        foreach (handler; definition.handlers)
        {
            if (!resolveJavaEntry(classes, isArchive, handler, 0, error))
            {
                error = "script/" ~ program ~ ": UI handler: " ~ error ~ ".";
                return false;
            }
        }
        return true;
    }

    /// Cooks a single source package directory into its target Wardrobe database.
    CookPackageReport cookPackage(SourcePackageLayout layout, const ProjectConfig config,
        string stateDir, CookOptions options, const string[string] allManifestHashes = null)
    {
        CookPackageReport rep;
        rep.packageIdentifier = layout.packageIdentifier;
        rep.kind = layout.kind;
        rep.databaseName = layout.databaseName;
        rep.databasePath = layout.cookedDatabasePath;

        // 1. Parse and validate the package manifest first.
        string manText;
        try
        {
            manText = readText(layout.manifestPath);
        }
        catch (Exception ex)
        {
            rep.diagnostics ~= CookDiagnostic(true, layout.packageIdentifier, layout.manifestPath,
                "Unable to read manifest: " ~ ex.msg);
            return rep;
        }

        GameManifest manifest;
        string parseErr;
        if (!parseManifestJson(manText, manifest, parseErr))
        {
            rep.diagnostics ~= CookDiagnostic(true, layout.packageIdentifier, layout.manifestPath, parseErr);
            return rep;
        }

        // Align layout metadata with manifest's declared identity and packageKind (important for standalone projects).
        if (manifest.identifier.length != 0)
        {
            rep.packageIdentifier = manifest.identifier;
            layout.packageIdentifier = manifest.identifier;
        }
        rep.kind = manifest.packageKind;
        layout.kind = manifest.packageKind;
        if (layout.kind == ContentPackageKind.expansion &&
            layout.cookedParentDirectory.indexOf("/mod/") >= 0)
        {
            layout.cookedParentDirectory = layout.cookedParentDirectory.replace("/mod/", "/content/expansion/");
            layout.cookedDatabasePath = buildPath(layout.cookedParentDirectory, layout.databaseName);
            rep.databasePath = layout.cookedDatabasePath;
        }

        ManifestStatus mStatus = validateGameManifest(manifest);
        if (mStatus != ManifestStatus.success)
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.manifestPath,
                "Manifest validation failed: " ~ describeManifestProblem(manifest, mStatus));
            return rep;
        }

        // 2. Discover and hash all source files in the package directory.
        SourceFileEntry[] files;
        if (!scanSourceFiles(layout.sourceDirectory, layout.manifestPath, files, parseErr, &sourceHashes))
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.sourceDirectory, parseErr);
            return rep;
        }

        // A removed prefab or sound can break an unchanged track during incremental cooking.
        auto timelineProblems = checkTimeline(files, layout, manifest);
        if (timelineProblems.length)
        {
            rep.diagnostics ~= timelineProblems;
            return rep;
        }

        // 3. Build deterministic configuration/manifest/compiler/dependency fingerprint.
        string depFingerprint = "";
        foreach (dep; manifest.packageDependencies)
        {
            if (auto h = dep.identifier in allManifestHashes)
                depFingerprint ~= dep.identifier ~ "=" ~ *h ~ ";";
        }
        if (manifest.targetGameIdentifier.length != 0)
        {
            if (auto h = manifest.targetGameIdentifier in allManifestHashes)
                depFingerprint ~= "target:" ~ manifest.targetGameIdentifier ~ "=" ~ *h ~ ";";
        }
        string engineVerTag = BlueLavaEngineVersion.major.to!string ~ "." ~
            BlueLavaEngineVersion.minor.to!string ~ "." ~ BlueLavaEngineVersion.patch.to!string;
        string manifestHash = sha256HexString(cast(const(ubyte)[]) manText);
        string signerFlag = (rep.packageIdentifier in options.packageSigners) !is null ? "signed" : "unsigned";
        string fingerprintInput = "engine=" ~ engineVerTag ~
            "|compiler=" ~ options.compilerVersionTag ~
            "|db=" ~ layout.databaseName ~
            "|manifest=" ~ manifestHash ~
            "|deps=" ~ depFingerprint ~
            (config.scriptLanguagesSelected ? "|languages=" ~ config.scriptLanguages.to!string : "") ~
            "|sig=" ~ signerFlag;
        string fingerprint = sha256HexString(cast(const(ubyte)[]) fingerprintInput);

        // 4. Load previous incremental cook state.
        string statePath = buildPath(stateDir, rep.packageIdentifier ~ ".json");
        CookStateRecord prevState;
        bool hasPrevState = loadCookState(statePath, prevState);
        bool priorDbExists = exists(buildPath(layout.cookedDatabasePath, ".catalog.drw"));

        // Determine changed, unchanged, and deleted source files.
        string[string] currentHashes;
        SourceFileEntry[] toCook;
        foreach (ref f; files)
        {
            currentHashes[f.relativePathStr] = f.sha256Hex;
        }
        string[] deletedFiles;
        if (hasPrevState)
        {
            foreach (oldRel, oldHash; prevState.fileHashes)
            {
                if ((oldRel in currentHashes) is null)
                {
                    deletedFiles ~= oldRel;
                }
            }
        }

        // A rebuilt artifact can lose a callback without its definition changing, so check every Java script.
        bool scriptsResolve = true;
        foreach (ref f; files)
        {
            ScriptDefinition definition;
            string scriptError;
            if (f.category == "script" && extension(f.relativePathStr).toLower() == ".json" &&
                parseScriptDefinitionJson(readText(f.absolutePath), "script", definition, scriptError) &&
                !validateJavaScript(definition, layout, true, scriptError))
            {
                rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, f.relativePathStr, scriptError);
                scriptsResolve = false;
            }
        }
        if (!scriptsResolve)
        {
            return rep;
        }

        foreach (ref f; files)
            if (f.category == "prefab" && extension(f.relativePathStr).toLower() == ".json")
                foreach (entity; staleNavigation(f.absolutePath))
                    rep.diagnostics ~= CookDiagnostic(false, rep.packageIdentifier, f.relativePathStr,
                        "The ground of " ~ entity ~ " changed after its navigation was made. In Designer, select it, " ~
                        "open Paint navigation and press Cook & save.");

        bool fullRecook = options.forceRecook || !hasPrevState || !priorDbExists ||
            prevState.fingerprint != fingerprint;

        if (!fullRecook)
        {
            foreach (ref f; files)
            {
                auto prevHash = f.relativePathStr in prevState.fileHashes;
                if (prevHash is null || *prevHash != f.sha256Hex)
                {
                    toCook ~= f;
                }
                else
                {
                    ++rep.unchangedCount;
                }
            }

            if (toCook.length == 0 && deletedFiles.length == 0)
            {
                rep.ok = true;
                rep.reused = true;
                return rep;
            }
        }
        else
        {
            toCook = files.dup;
            deletedFiles = null;
        }

        // A scene can break when a file it refers to changes, so check every scene of the package.
        if (toCook.canFind!(f => f.category == "scene") || deletedFiles.canFind!(f => f.startsWith("scene/")))
        {
            CookDiagnostic[] sceneProblems = checkScenes(files, layout);
            if (sceneProblems.length != 0)
            {
                rep.diagnostics ~= sceneProblems;
                return rep;
            }
        }

        // 5. Stage output into an isolated staging directory so any failure leaves
        //    the previously valid cooked database 100% intact and never mutates an
        //    actively opened read-only database in place!
        mkdirRecurse(layout.cookedParentDirectory);
        string stagePath = buildPath(layout.cookedParentDirectory,
            ".stage-" ~ layout.databaseName ~ "-" ~ randomUUID().toString());
        scope (exit) bestEffortRemoveDir(stagePath);

        if (!fullRecook && priorDbExists)
        {
            string copyErr;
            if (!copyDirectoryRecursive(layout.cookedDatabasePath, stagePath, copyErr))
            {
                rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, stagePath,
                    "Failed to stage existing database for incremental cook: " ~ copyErr);
                return rep;
            }
        }
        else
        {
            mkdirRecurse(stagePath);
        }

        string openErr;
        WardrobeResourceProvider writer = WardrobeResourceProvider.open(stagePath,
            WARDROBE_READ_WRITE, openErr);
        if (writer is null)
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, stagePath,
                "Failed to open staging Wardrobe database: " ~ openErr);
            return rep;
        }
        bool closedCleanly = false;
        scope (exit)
        {
            if (!closedCleanly && writer !is null)
            {
                writer.destroy();
            }
        }

        CookStateRecord nextState;
        nextState.fingerprint = fingerprint;
        if (!fullRecook)
        {
            foreach (k, v; prevState.fileHashes) nextState.fileHashes[k] = v;
            foreach (k, v; prevState.filePointers) nextState.filePointers[k] = v.dup;
            foreach (k, v; prevState.digestHexByPointer) nextState.digestHexByPointer[k] = v;
        }

        // Delete records for removed source files.
        foreach (delRel; deletedFiles)
        {
            nextState.fileHashes.remove(delRel);
            if (auto ptrs = delRel in nextState.filePointers)
            {
                foreach (ptr; *ptrs)
                {
                    size_t delCnt;
                    string delErr;
                    cast(void) writer.deleteResource(ResourceId(ptr), delCnt, delErr);
                    nextState.digestHexByPointer.remove(ptr);
                    rep.deletedPointers ~= ptr;
                    ++rep.deletedCount;
                }
                nextState.filePointers.remove(delRel);
            }
        }

        // Upsert validated manifest (always written on full cook or manifest change).
        manifest.builtWith = ModuleVersion(BlueLavaEngineVersion.major, BlueLavaEngineVersion.minor,
            BlueLavaEngineVersion.patch);
        string writeErr;
        if (!writer.upsertManifest(manifest, writeErr))
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.manifestPath,
                "Failed to store cooked manifest: " ~ writeErr);
            return rep;
        }
        if (fullRecook)
        {
            rep.changedPointers ~= "@manifest:" ~ manifest.identifier;
        }

        if (manifest.packageKind == ContentPackageKind.game && config.scriptLanguagesSelected)
        {
            ConfigurationLayer selection;
            selection.scopeLevel = ConfigurationScope.gameDeveloper;
            selection.sourceIdentifier = "project.script.languages";
            foreach (language; __traits(allMembers, ScriptLanguage))
            {
                selection.entries ~= ConfigurationEntry(scriptingLanguageSettingPrefix ~ language,
                    PropertyValue(PropertyValueKind.boolean, config.scriptLanguages.canFind(language)));
            }
            if (!writer.upsertConfiguration(selection, writeErr))
            {
                rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.manifestPath,
                    "Failed to store the selected script languages: " ~ writeErr);
                return rep;
            }
        }

        // Resolve shader compiler paths once for this package.
        string glslcPath = resolveToolPath(options.shaderCompilerPath, config.shaderCompilerPath,
            "GLSLC", "glslc");
        string spirvValPath = resolveToolPath(options.spirvValidatorPath, config.spirvValidatorPath,
            "SPIRV_VAL", "spirv-val");

        // Cook all new/modified files!
        foreach (ref f; toCook)
        {
            string[] producedPointers;
            string[string] producedDigests;
            string cookErr;
            if (!cookSingleFile(f, layout, config, manifest, writer, glslcPath, spirvValPath,
                producedPointers, producedDigests, cookErr))
            {
                rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, f.relativePathStr, cookErr);
                return rep;
            }
            if (auto prevPtrs = f.relativePathStr in nextState.filePointers)
            {
                foreach (oldPtr; *prevPtrs)
                {
                    if (!producedPointers.canFind(oldPtr))
                    {
                        size_t delCnt;
                        string delErr;
                        cast(void) writer.deleteResource(ResourceId(oldPtr), delCnt, delErr);
                        nextState.digestHexByPointer.remove(oldPtr);
                        rep.deletedPointers ~= oldPtr;
                        ++rep.deletedCount;
                    }
                }
            }
            nextState.fileHashes[f.relativePathStr] = f.sha256Hex;
            nextState.filePointers[f.relativePathStr] = producedPointers;
            foreach (ptr, dHex; producedDigests)
            {
                nextState.digestHexByPointer[ptr] = dHex;
            }
            foreach (ptr; producedPointers)
            {
                rep.changedPointers ~= ptr;
            }
            ++rep.cookedCount;
        }

        // Produce SignedContentManifest covering all binary resources in the cooked package.
        SignedContentManifest integrity;
        integrity.contentIdentifier = manifest.identifier;
        string[] digestPtrs = nextState.digestHexByPointer.keys;
        digestPtrs.sort();
        foreach (ptr; digestPtrs)
        {
            ContentDigest cd;
            cd.pointer = ptr;
            if (hexToBytes32(nextState.digestHexByPointer[ptr], cd.sha256))
            {
                integrity.digests ~= cd;
            }
        }
        if (auto signer = rep.packageIdentifier in options.packageSigners)
        {
            immutable(ubyte)[] canonical = canonicalManifestBytes(integrity);
            ubyte[64] sig;
            string signErr;
            if (!(*signer)(canonical, sig, signErr))
            {
                rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.manifestPath,
                    "Failed to sign integrity manifest: " ~ signErr);
                return rep;
            }
            integrity.signature = sig.idup;
        }
        string integrityPtr = manifest.signatureMetadata.manifestPointer.length != 0
            ? manifest.signatureMetadata.manifestPointer : "@integrity:manifest";
        if (!writer.upsertSignedContentManifest(integrity, writeErr, integrityPtr))
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.manifestPath,
                "Failed to store integrity manifest: " ~ writeErr);
            return rep;
        }

        // Finalize via wardrobe_close_checked so database is synced, WAL-checkpointed,
        // and immediately ready for shared WARDROBE_READ_ONLY opens!
        string closeErr;
        if (!writer.closeChecked(closeErr))
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, stagePath,
                "Wardrobe checked close failed: " ~ closeErr);
            return rep;
        }
        writer.destroy();
        writer = null;
        closedCleanly = true;

        // Atomically swap staging directory into final cookedDatabasePath.
        string backupPath = buildPath(layout.cookedParentDirectory,
            ".prev-" ~ layout.databaseName ~ "-" ~ randomUUID().toString());
        try
        {
            activateGeneratedDirectory(stagePath, layout.cookedDatabasePath, backupPath);
        }
        catch (Exception ex)
        {
            rep.diagnostics ~= CookDiagnostic(true, rep.packageIdentifier, layout.cookedDatabasePath,
                "Failed to activate cooked database: " ~ ex.msg);
            return rep;
        }

        saveCookState(statePath, nextState);
        rep.ok = true;
        return rep;
    }

    /// Assembles a production bundled distribution directory containing ONLY cooked Wardrobe
    /// databases (under `content/game/<dbName>`, `content/expansion/<id>/<dbName>`, `mod/<id>/<dbName>`)
    /// and optional engine bootstrap `resources/`. Never copies editable `project/` source files.
    static bool assembleBundle(const CookReport cookReport, string bundleOutputDir,
        out string error, string builtinResourcesDir = null)
    {
        BundleAssemblyOptions opts;
        opts.bundleOutputDir = bundleOutputDir;
        opts.builtinResourcesDir = builtinResourcesDir;
        return assembleBundle(cookReport, opts, error);
    }

    /// Assembles a complete redistributable production bundle containing cooked Wardrobe
    /// databases, optional production Player executable, README.md, runtime shared
    /// libraries, embed sandbox workers, built-in resources, and applicable license notices.
    /// Never copies editable `project/` source files, `.cook-state/`, or cooking tools.
    static bool assembleBundle(const CookReport cookReport, const BundleAssemblyOptions options,
        out string error)
    {
        if (!cookReport.ok)
        {
            error = "Cannot assemble production bundle from a failed cook report";
            return false;
        }
        if (options.bundleOutputDir.length == 0)
        {
            error = "Bundle output directory is required";
            return false;
        }

        string stageBundle = options.bundleOutputDir ~ ".stage-" ~ randomUUID().toString();
        scope (exit) bestEffortRemoveDir(stageBundle);
        mkdirRecurse(buildPath(stageBundle, "content", "game"));
        mkdirRecurse(buildPath(stageBundle, "content", "expansion"));
        mkdirRecurse(buildPath(stageBundle, "mod"));

        foreach (ref pkg; cookReport.packages)
        {
            string targetDir;
            final switch (pkg.kind)
            {
                case ContentPackageKind.game:
                    targetDir = buildPath(stageBundle, "content", "game", pkg.databaseName);
                    break;
                case ContentPackageKind.expansion:
                    targetDir = buildPath(stageBundle, "content", "expansion",
                        pkg.packageIdentifier, pkg.databaseName);
                    break;
                case ContentPackageKind.mod:
                    targetDir = buildPath(stageBundle, "mod",
                        pkg.packageIdentifier, pkg.databaseName);
                    break;
            }
            if (!copyDirectoryRecursive(pkg.databasePath, targetDir, error))
            {
                return false;
            }
        }

        if (options.builtinResourcesDir.length != 0 &&
            exists(options.builtinResourcesDir) && isDir(options.builtinResourcesDir))
        {
            if (!copyDirectoryRecursive(options.builtinResourcesDir, buildPath(stageBundle, "resources"), error))
            {
                return false;
            }
        }

        if (options.playerExecutablePath.length != 0)
        {
            if (!exists(options.playerExecutablePath) || !isFile(options.playerExecutablePath))
            {
                error = "Production Player executable not found: '" ~ options.playerExecutablePath ~ "'";
                return false;
            }
            string exeName = options.executableName.length != 0
                ? options.executableName : baseName(options.playerExecutablePath);
            version (Windows)
            {
                if (!exeName.toLower.endsWith(".exe"))
                {
                    exeName ~= ".exe";
                }
            }
            if (exeName.indexOf('/') >= 0 || exeName.indexOf('\\') >= 0 || exeName == "." || exeName == ".." ||
                exeName == desktopInstaller)
            {
                error = "Invalid executable name '" ~ exeName ~ "'";
                return false;
            }
            string dstExe = buildPath(stageBundle, exeName);
            try
            {
                copy(options.playerExecutablePath, dstExe);
                clearWindowsReadOnly(dstExe);
                makeExecutable(dstExe);
                stageApplicationIcon(dstExe, stageBundle, cookReport, options);
                if (!options.headless)
                {
                    string installer = buildPath(stageBundle, desktopInstaller);
                    write(installer, import(desktopInstaller));
                    makeExecutable(installer);
                }
                version (Windows)
                {
                    if (options.runtimeLibraries.length != 0)
                    {
                        configureWindowsLibraries(dstExe, stageBundle, options.runtimeLibraries);
                    }
                }
            }
            catch (Exception ex)
            {
                error = "Failed to stage production Player executable: " ~ ex.msg;
                return false;
            }
        }

        if (options.readmePath.length != 0)
        {
            string destination = buildPath(stageBundle, "README.md");
            if (exists(destination))
            {
                error = "The executable name conflicts with README.md";
                return false;
            }
            try
            {
                copy(options.readmePath, destination);
                clearWindowsReadOnly(destination);
            }
            catch (Exception ex)
            {
                error = "Failed to copy README.md: " ~ ex.msg;
                return false;
            }
        }

        static bool copyAssetList(const BundleAssetEntry[] entries, string stageRoot, string baseSubdir,
            bool forceExecutable, out string copyErr)
        {
            foreach (ref entry; entries)
            {
                if (entry.sourcePath.length == 0 || !exists(entry.sourcePath) || !isFile(entry.sourcePath))
                {
                    copyErr = "Bundle runtime file not found: '" ~ entry.sourcePath ~ "'";
                    return false;
                }
                string relDst = entry.relativeDestination.length != 0
                    ? entry.relativeDestination : baseName(entry.sourcePath);
                string dstPath = baseSubdir.length != 0
                    ? buildPath(stageRoot, baseSubdir, relDst)
                    : buildPath(stageRoot, relDst);
                try
                {
                    mkdirRecurse(dirName(dstPath));
                    copy(entry.sourcePath, dstPath);
                    clearWindowsReadOnly(dstPath);
                    if (forceExecutable || entry.executable)
                    {
                        makeExecutable(dstPath);
                    }
                }
                catch (Exception ex)
                {
                    copyErr = "Failed to copy '" ~ entry.sourcePath ~ "' to '" ~ dstPath ~ "': " ~ ex.msg;
                    return false;
                }
            }
            copyErr = null;
            return true;
        }

        if (!copyAssetList(options.runtimeLibraries, stageBundle, "lib", false, error))
        {
            return false;
        }
        if (!copyAssetList(options.programLibraries, stageBundle, null, false, error))
        {
            return false;
        }
        if (!copyAssetList(options.workerExecutables, stageBundle, "libexec", true, error))
        {
            return false;
        }
        if (!copyAssetList(options.licenseFiles, stageBundle, "licenses", false, error))
        {
            return false;
        }
        foreach (ref dirEntry; options.licenseDirectories)
        {
            if (dirEntry.sourcePath.length == 0 || !exists(dirEntry.sourcePath) || !isDir(dirEntry.sourcePath))
            {
                continue;
            }
            string relDst = dirEntry.relativeDestination.length != 0
                ? dirEntry.relativeDestination : baseName(dirEntry.sourcePath);
            if (!copyDirectoryRecursive(dirEntry.sourcePath, buildPath(stageBundle, "licenses", relDst), error))
            {
                return false;
            }
        }
        if (options.generatedNoticeText.length != 0)
        {
            try
            {
                mkdirRecurse(buildPath(stageBundle, "licenses"));
                write(buildPath(stageBundle, "licenses", "THIRD-PARTY-NOTICES.txt"), options.generatedNoticeText);
            }
            catch (Exception ex)
            {
                error = "Failed to write bundle license notice: " ~ ex.msg;
                return false;
            }
        }

        string backupBundle = options.bundleOutputDir ~ ".prev-" ~ randomUUID().toString();
        try
        {
            mkdirRecurse(dirName(options.bundleOutputDir));
            activateGeneratedDirectory(stageBundle, options.bundleOutputDir, backupBundle);
        }
        catch (Exception ex)
        {
            error = "Failed to finalize bundle directory '" ~ options.bundleOutputDir ~ "': " ~ ex.msg;
            return false;
        }
        error = null;
        return true;
    }

    private CookDiagnostic[] checkTimeline(const SourceFileEntry[] files, const SourcePackageLayout layout,
        const GameManifest manifest)
    {
        import bluelava.modules.cutscene.api : CutsceneCueKind;
        enum path = "cutscene/designer.timeline.json";
        CookDiagnostic[] errors;
        void report(string message)
        {
            errors ~= CookDiagnostic(true, layout.packageIdentifier, path, message);
        }
        bool startup = manifest.startupCutscene.resource == "game://@cutscene:designer.timeline";
        if (!files.canFind!(f => f.relativePathStr == path))
        {
            if (startup)
                report("Missing startup timeline.");
            return errors;
        }
        string text = readText(buildPath(layout.sourceDirectory, path));
        string error;
        CutsceneDefinition def;
        if (!parseCutsceneDefinitionJson(text, "designer.timeline", def, error) ||
            !validateCutsceneDefinition(def, error))
        {
            report(error);
            return errors;
        }
        auto root = parseJSON(text);
        auto domain = "designerDomain" in root;
        if (domain is null || domain.type != JSONType.string)
            return errors; // A hand-authored cutscene with the same file name.
        if (startup && manifest.startupCutscene.domain != domain.str)
            report("Timeline domain does not match the startup cutscene.");
        Prefab[string] prefabs;
        foreach (ref file; files)
        {
            if ((file.category != "prefab" && file.category != "entity") ||
                file.relativePathStr.extension.toLower != ".json")
                continue;
            Prefab prefab;
            auto stem = stripExtension(file.relativePathStr[file.category.length + 1 .. $]);
            if (parsePrefabJson(readText(file.absolutePath), stem, prefab, error))
                prefabs[prefab.identifier] = prefab;
        }
        foreach (segment; def.segments)
        foreach (cue; segment.cues)
        {
            if (cue.kind == CutsceneCueKind.audio && cue.resource.startsWith("@audio:") &&
                !files.canFind!(f => f.relativePathStr == "audio/" ~ cue.resource[7 .. $]))
                report("Missing sound " ~ cue.resource ~ " on " ~ cue.identifier ~ " at " ~
                    (cue.startNanoseconds / 1_000_000).to!string ~ " ms");
            if (!cue.keys.length)
                continue;
            size_t instances;
            foreach (instance; manifest.startupInstances)
                if (instance.domainIdentifier == domain.str && instance.prefabIdentifier == cue.prefab)
                    ++instances;
            bool gameplay, physics;
            if (auto prefab = cue.prefab in prefabs)
            foreach (entity; prefab.entities)
            {
                if (entity.localId != cue.localId)
                    continue;
                foreach (component; entity.components)
                {
                    physics |= component.typeIdentifier == "bluelava.physics.body";
                    if (component.typeIdentifier == "bluelava.scene.transform")
                        foreach (property; component.properties)
                            if (property.identifier == "authority")
                                gameplay = property.value.stringValue == "gameplay";
                }
            }
            if (instances != 1 || !gameplay || physics)
                report("Invalid or ambiguous track " ~ cue.prefab ~ "/" ~ cue.localId ~ "." ~ cue.target ~
                    " at " ~ (cue.keys[0].timeNanoseconds / 1_000_000).to!string ~
                    " ms. Expected one gameplay transform without a physics body in " ~ domain.str ~ ".");
        }
        return errors;
    }

    /// Loads each scene in the package's `scene/` folder as the Player does and describes the ones that
    /// fail. A scene reaches only files of that folder.
    private CookDiagnostic[] checkScenes(const SourceFileEntry[] files, const SourcePackageLayout layout)
    {
        string hashes;
        auto source = new SourceSceneProvider;
        foreach (ref f; files)
        {
            if (f.category != "scene")
            {
                continue;
            }
            hashes ~= f.relativePathStr ~ "=" ~ f.sha256Hex ~ ";";
            source.add(scenePointer(f), f.absolutePath);
        }
        string fingerprint = sha256HexString(cast(const(ubyte)[]) hashes);
        if (auto previous = layout.sourceDirectory in sceneChecks)
        {
            if (previous.fingerprint == fingerprint)
            {
                return previous.problems;
            }
        }

        auto providers = new ResourceProviderRegistry;
        scope (exit) cast(void) providers.destroy();
        cast(void) providers.add("game", source);
        CookDiagnostic[] problems;
        foreach (ref f; files)
        {
            if (f.category != "scene" || !sceneExtensions.canFind(extension(f.relativePathStr).toLower()))
            {
                continue;
            }
            string reason;
            try
            {
                if (canLoadScene(providers, "content://" ~ scenePointer(f), reason))
                {
                    continue;
                }
            }
            catch (Exception ex)
            {
                reason = "Unable to read scene: " ~ ex.msg;
            }
            problems ~= CookDiagnostic(true, layout.packageIdentifier, f.relativePathStr, reason);
        }
        sceneChecks[layout.sourceDirectory] = SceneCheck(fingerprint, problems);
        return problems;
    }

    private static string scenePointer(ref const SourceFileEntry f)
    {
        return "@scene:" ~ f.relativePathStr["scene/".length .. $];
    }

    private bool validateSingleFile(const SourceFileEntry f, const SourcePackageLayout layout,
        const GameManifest manifest, out string error)
    {
        string relInsideCat = f.relativePathStr;
        ptrdiff_t slash = relInsideCat.indexOf('/');
        if (slash >= 0)
        {
            relInsideCat = relInsideCat[slash + 1 .. $];
        }
        string stem = stripExtension(relInsideCat).replace("\\", "/");
        string ext = extension(f.relativePathStr).toLower();

        if (ext != ".json")
        {
            error = null;
            return true;
        }

        switch (f.category)
        {
            case "configuration":
            {
                ConfigurationScope defScope = ConfigurationScope.gameDeveloper;
                if (manifest.packageKind == ContentPackageKind.expansion)
                {
                    defScope = ConfigurationScope.officialContent;
                }
                else if (manifest.packageKind == ContentPackageKind.mod)
                {
                    defScope = ConfigurationScope.modification;
                }
                ConfigurationLayer layer;
                if (!parseConfigurationLayerJson(readText(f.absolutePath), stem, defScope, layer, error))
                {
                    return false;
                }
                if (layer.scopeLevel == ConfigurationScope.runtimeState)
                {
                    error = "Configuration layer '" ~ layer.sourceIdentifier ~ "' may not use runtimeState scope";
                    return false;
                }
                if (!validIdentifier(layer.sourceIdentifier))
                {
                    error = "Configuration layer requires a valid sourceIdentifier";
                    return false;
                }
                return true;
            }

            case "prefab":
            case "entity":
            {
                Prefab prefab;
                if (!parsePrefabJson(readText(f.absolutePath), stem, prefab, error))
                {
                    return false;
                }
                string failedSubject;
                PrefabStatus pst = validatePrefabStructure(prefab, failedSubject);
                if (pst != PrefabStatus.success)
                {
                    error = "Prefab validation failed (" ~ pst.to!string ~ " at '" ~ failedSubject ~ "')";
                    return false;
                }
                return true;
            }

            case "script":
            {
                ScriptDefinition sdef;
                if (!parseScriptDefinitionJson(readText(f.absolutePath), stem, sdef, error))
                {
                    return false;
                }
                return validateScriptDefinition(sdef, error) && validateJavaScript(sdef, layout, false, error);
            }

            case "shader":
            {
                ShaderDefinition shDef;
                if (!parseShaderDefinitionJson(readText(f.absolutePath), stem, shDef, error))
                {
                    return false;
                }
                foreach (ref st; shDef.stages)
                {
                    if (st.source.length != 0 && st.program.length == 0)
                    {
                        string srcFile = buildPath(layout.sourceDirectory, "shader", st.source);
                        if (!exists(srcFile) || !isFile(srcFile))
                        {
                            error = "Shader stage source file not found: '" ~ st.source ~ "'";
                            return false;
                        }
                        st.program = "content://@shader:" ~ stripExtension(st.source).replace("\\", "/") ~ ".spv";
                    }
                }
                return validateShaderDefinition(shDef, error);
            }

            case "domain":
            {
                JSONValue parsed;
                try parsed = parseJSON(readText(f.absolutePath));
                catch (Exception ex) { error = "Invalid domain JSON: " ~ ex.msg; return false; }
                DomainConfig dom = parseDomainConfigJsonValue(parsed);
                if (dom.identifier.length == 0) dom.identifier = stem;
                if (!validateDomainConfig(dom))
                {
                    error = "Invalid domain configuration '" ~ dom.identifier ~ "'";
                    return false;
                }
                return true;
            }

            case "input":
            {
                InputDefinitionDocument inputDef;
                if (!parseInputDefinitionJson(readText(f.absolutePath), stem, inputDef, error))
                {
                    return false;
                }
                InputFailure inputFailure;
                if (validateInputDefinition(inputDef, inputFailure) != InputStatus.success)
                {
                    error = "Input definition validation failed: " ~ inputFailure.describe();
                    return false;
                }
                return true;
            }

            case "ui":
            {
                UiDefinition uiDef;
                if (!parseUiDefinitionJson(readText(f.absolutePath), stem, uiDef, error, f.absolutePath))
                {
                    return false;
                }
                UiFailure uiFailure;
                if (validateUiDefinition(uiDef, uiFailure) != UiStatus.success)
                {
                    error = "UI definition validation failed: " ~ uiFailure.describe();
                    return false;
                }
                return true;
            }

            case "cutscene":
            {
                CutsceneDefinition cutsceneDef;
                if (!parseCutsceneDefinitionJson(readText(f.absolutePath), stem, cutsceneDef, error))
                {
                    return false;
                }
                if (!validateCutsceneDefinition(cutsceneDef, error))
                {
                    error = "Cutscene definition validation failed: " ~ error;
                    return false;
                }
                return true;
            }

            case "component":
            case "system":
            case "persistence":
            {
                try cast(void) parseJSON(readText(f.absolutePath));
                catch (Exception ex) { error = "Invalid " ~ f.category ~ " JSON: " ~ ex.msg; return false; }
                return true;
            }

            case "terrain":
            case "scene":
                return validateTerrain(f.relativePathStr, layout.sourceDirectory, error);

            default:
                return true;
        }
    }

    /// The names of a prefab's entities whose navigation Designer marked as older than the ground under it.
    private static string[] staleNavigation(string path)
    {
        string[] names;
        try
        {
            string text = readText(path);
            if (!text.canFind("stale"))
                return null;
            foreach (entity; parseJSON(text)["entities"].array)
                foreach (component; "components" in entity ? entity["components"].array : null)
                {
                    if (component["typeIdentifier"].str != navigationType)
                        continue;
                    auto surface = parseJSON(component["properties"]["surface"].str);
                    if (auto stale = "stale" in surface)
                        if (stale.type == JSONType.true_)
                            names ~= entity["name"].str;
                }
        }
        catch (Exception)
        {
            // What is wrong with the file is reported where it is cooked.
        }
        return names;
    }

    /// The collider reads `terrain/<name>.json` and the Player draws `scene/terrain/<name>.x3d`. A game in which one
    /// of them is from another version would have invisible or missing ground.
    private static bool validateTerrain(string relative, string sourceDirectory, out string error)
    {
        import bluelava.core.terrain : Terrain;
        if (!relative.startsWith("terrain/") && !relative.startsWith("scene/terrain/")) return true;
        string name = stripExtension(baseName(relative));
        if (relative != "terrain/" ~ name ~ ".json" && relative != "scene/terrain/" ~ name ~ ".x3d") return true;
        string data = buildPath(sourceDirectory, "terrain", name ~ ".json");
        string scene = buildPath(sourceDirectory, "scene", "terrain", name ~ ".x3d");
        try
        {
            // A scene without height data is an ordinary scene in a folder of this name.
            if (!exists(data)) return true;
            auto terrain = Terrain.parse(readText(data));
            if (exists(scene) && readText(scene).replace("\r\n", "\n") == terrain.scene()) return true;
            error = "The surface of terrain '" ~ name ~ "' does not match its heights, so it would not match its " ~
                "collision. In Designer, open Build, choose the terrain's definition and press Apply settings.";
        }
        catch (Exception ex) { error = "Invalid terrain '" ~ name ~ "': " ~ ex.msg; }
        return false;
    }

    private bool cookSingleFile(const SourceFileEntry f, const SourcePackageLayout layout,
        const ProjectConfig config, const GameManifest manifest, WardrobeResourceProvider writer,
        string glslcPath, string spirvValPath,
        out string[] producedPointers, out string[string] producedDigests, out string error)
    {
        string relInsideCat = f.relativePathStr;
        ptrdiff_t slash = relInsideCat.indexOf('/');
        if (slash >= 0)
        {
            relInsideCat = relInsideCat[slash + 1 .. $];
        }
        string stem = stripExtension(relInsideCat).replace("\\", "/");
        string ext = extension(f.relativePathStr).toLower();
        if (!validateTerrain(f.relativePathStr, layout.sourceDirectory, error))
            return false;

        switch (f.category)
        {
            case "configuration":
            {
                if (ext != ".json")
                {
                    error = null;
                    return true;
                }
                ConfigurationScope defScope = ConfigurationScope.gameDeveloper;
                if (manifest.packageKind == ContentPackageKind.expansion)
                    defScope = ConfigurationScope.officialContent;
                else if (manifest.packageKind == ContentPackageKind.mod)
                    defScope = ConfigurationScope.modification;

                ConfigurationLayer layer;
                if (!parseConfigurationLayerJson(readText(f.absolutePath), stem, defScope, layer, error))
                    return false;
                if (config.scriptLanguagesSelected && manifest.packageKind == ContentPackageKind.game)
                {
                    // The project's language selection replaces permissions authored in its settings.
                    ConfigurationEntry[] entries;
                    foreach (entry; layer.entries)
                    {
                        if (!entry.identifier.startsWith(scriptingLanguageSettingPrefix))
                            entries ~= entry;
                    }
                    layer.entries = entries;
                }
                if (!writer.upsertConfiguration(layer, error))
                    return false;
                producedPointers ~= "@configuration:" ~ layer.sourceIdentifier;
                return true;
            }

            case "prefab":
            case "entity":
            {
                if (ext != ".json")
                {
                    return cookBinaryResource(f, f.category, stem, writer,
                        producedPointers, producedDigests, error);
                }
                Prefab prefab;
                if (!parsePrefabJson(readText(f.absolutePath), stem, prefab, error))
                    return false;
                string failedSubject;
                PrefabStatus pst = validatePrefabStructure(prefab, failedSubject);
                if (pst != PrefabStatus.success)
                {
                    error = "Prefab validation failed (" ~ pst.to!string ~ " at '" ~ failedSubject ~ "')";
                    return false;
                }
                if (!writer.upsertPrefab(prefab, error))
                    return false;
                producedPointers ~= "@prefab:" ~ prefab.identifier;
                return true;
            }

            case "script":
            {
                if (ext == ".json")
                {
                    ScriptDefinition sdef;
                    if (!parseScriptDefinitionJson(readText(f.absolutePath), stem, sdef, error))
                        return false;
                    if (!validateScriptDefinition(sdef, error))
                        return false;
                    if (!writer.upsertScriptDefinition(sdef, error))
                        return false;
                    producedPointers ~= "@script:" ~ sdef.identifier;
                    return true;
                }
                // Preserve source scripts (.js/.py) and compiled artifacts (.wasm) as binary resources.
                return cookBinaryResource(f, "script", relInsideCat.replace("\\", "/"), writer,
                    producedPointers, producedDigests, error);
            }

            case "shader":
            {
                if (ext == ".json")
                {
                    ShaderDefinition shDef;
                    if (!parseShaderDefinitionJson(readText(f.absolutePath), stem, shDef, error))
                        return false;
                    // Compile any GLSL stage sources referenced by this shader definition if needed.
                    foreach (ref st; shDef.stages)
                    {
                        if (st.source.length != 0 && st.program.length == 0)
                        {
                            string srcFile = buildPath(layout.sourceDirectory, "shader", st.source);
                            if (!exists(srcFile) || !isFile(srcFile))
                            {
                                error = "Shader stage source file not found: '" ~ st.source ~ "'";
                                return false;
                            }
                            immutable(ubyte)[] spvBytes;
                            if (!compileShaderToSpirv(srcFile, st.stage, glslcPath, spirvValPath, spvBytes, error))
                                return false;
                            string spvId = stripExtension(st.source).replace("\\", "/") ~ ".spv";
                            string spvPtr = "@shader:" ~ spvId;
                            ResourceMetadata meta;
                            meta.identifier = ResourceId(spvPtr);
                            meta.typeName = "shader-spirv";
                            meta.mediaType = "application/x-spirv";
                            meta.byteSize = spvBytes.length;
                            if (!writer.upsertResource(meta.identifier, spvBytes, meta, error))
                                return false;
                            producedPointers ~= spvPtr;
                            producedDigests[spvPtr] = sha256HexString(spvBytes);
                            st.program = "content://" ~ spvPtr;
                        }
                    }
                    if (!validateShaderDefinition(shDef, error))
                        return false;
                    if (!writer.upsertShaderDefinition(shDef, error))
                        return false;
                    producedPointers ~= "@shader:" ~ shDef.identifier;
                    return true;
                }
                if (ext == ".vert" || ext == ".frag" || ext == ".comp" || ext == ".glsl")
                {
                    ShaderStage stage = ext == ".vert" ? ShaderStage.vertex
                        : (ext == ".comp" ? ShaderStage.compute : ShaderStage.fragment);
                    if (glslcPath.length != 0)
                    {
                        immutable(ubyte)[] spvBytes;
                        if (!compileShaderToSpirv(f.absolutePath, stage, glslcPath, spirvValPath, spvBytes, error))
                            return false;
                        string spvPtr = "@shader:" ~ stem ~ ".spv";
                        ResourceMetadata meta;
                        meta.identifier = ResourceId(spvPtr);
                        meta.typeName = "shader-spirv";
                        meta.mediaType = "application/x-spirv";
                        meta.byteSize = spvBytes.length;
                        if (!writer.upsertResource(meta.identifier, spvBytes, meta, error))
                            return false;
                        producedPointers ~= spvPtr;
                        producedDigests[spvPtr] = sha256HexString(spvBytes);
                        return true;
                    }
                    // Retain shader source as binary resource when no external compiler is configured.
                    return cookBinaryResource(f, "shader", relInsideCat.replace("\\", "/"), writer,
                        producedPointers, producedDigests, error);
                }
                return cookBinaryResource(f, "shader", relInsideCat.replace("\\", "/"), writer,
                    producedPointers, producedDigests, error);
            }

            case "domain":
            {
                if (ext != ".json")
                    return cookBinaryResource(f, "domain", stem, writer, producedPointers, producedDigests, error);
                JSONValue parsed;
                try parsed = parseJSON(readText(f.absolutePath));
                catch (Exception ex) { error = "Invalid domain JSON: " ~ ex.msg; return false; }
                DomainConfig dom = parseDomainConfigJsonValue(parsed);
                if (dom.identifier.length == 0) dom.identifier = stem;
                if (!validateDomainConfig(dom))
                {
                    error = "Invalid domain configuration '" ~ dom.identifier ~ "'";
                    return false;
                }
                if (!writer.upsertStructuredDocument("domain", dom.identifier, jsonToBson(parsed), error))
                    return false;
                producedPointers ~= "@domain:" ~ dom.identifier;
                return true;
            }

            case "component":
            case "system":
            case "persistence":
            {
                if (ext != ".json")
                    return cookBinaryResource(f, f.category, stem, writer, producedPointers, producedDigests, error);
                JSONValue parsed;
                try parsed = parseJSON(readText(f.absolutePath));
                catch (Exception ex) { error = "Invalid " ~ f.category ~ " JSON: " ~ ex.msg; return false; }
                string recId = stem;
                if (parsed.type == JSONType.object)
                    if (auto idField = "identifier" in parsed)
                        if (idField.type == JSONType.string && idField.str.length != 0)
                            recId = idField.str;
                if (!writer.upsertStructuredDocument(f.category, recId, jsonToBson(parsed), error))
                    return false;
                producedPointers ~= "@" ~ f.category ~ ":" ~ recId;
                return true;
            }

            case "input":
            {
                if (ext != ".json")
                {
                    return cookBinaryResource(f, "input", relInsideCat.replace("\\", "/"), writer,
                        producedPointers, producedDigests, error);
                }
                InputDefinitionDocument inputDef;
                if (!parseInputDefinitionJson(readText(f.absolutePath), stem, inputDef, error))
                {
                    return false;
                }
                InputFailure inputFailure;
                if (validateInputDefinition(inputDef, inputFailure) != InputStatus.success)
                {
                    error = "Input definition validation failed: " ~ inputFailure.describe();
                    return false;
                }
                if (!writer.upsertInputDefinition(inputDef, error))
                {
                    return false;
                }
                producedPointers ~= "@input:" ~ inputDef.identifier;
                return true;
            }

            case "ui":
            {
                if (ext != ".json")
                {
                    return cookBinaryResource(f, "ui", relInsideCat.replace("\\", "/"), writer,
                        producedPointers, producedDigests, error);
                }
                UiDefinition uiDef;
                if (!parseUiDefinitionJson(readText(f.absolutePath), stem, uiDef, error, f.absolutePath))
                {
                    return false;
                }
                UiFailure uiFailure;
                if (validateUiDefinition(uiDef, uiFailure) != UiStatus.success)
                {
                    error = "UI definition validation failed: " ~ uiFailure.describe();
                    return false;
                }
                if (!writer.upsertUiDefinition(uiDef, error))
                {
                    return false;
                }
                producedPointers ~= "@ui:" ~ uiDef.identifier;
                return true;
            }

            case "cutscene":
            {
                if (ext != ".json")
                {
                    return cookBinaryResource(f, "cutscene", relInsideCat.replace("\\", "/"), writer,
                        producedPointers, producedDigests, error);
                }
                CutsceneDefinition cutsceneDef;
                if (!parseCutsceneDefinitionJson(readText(f.absolutePath), stem, cutsceneDef, error))
                {
                    return false;
                }
                if (!validateCutsceneDefinition(cutsceneDef, error))
                {
                    error = "Cutscene definition validation failed: " ~ error;
                    return false;
                }
                if (!writer.upsertCutsceneDefinition(cutsceneDef, error))
                {
                    return false;
                }
                producedPointers ~= "@cutscene:" ~ cutsceneDef.identifier;
                return true;
            }

            case "module":
            {
                version (Windows)
                {
                    if (ext != ".dll")
                    {
                        return true;
                    }
                }
                else
                {
                    if (ext == ".dll")
                    {
                        return true;
                    }
                }
                auto rawBytes = cast(immutable(ubyte)[]) read(f.absolutePath);
                if (!writer.upsertNativeModule(stem, rawBytes, error))
                    return false;
                string modPtr = "@module:" ~ stem;
                producedPointers ~= modPtr;
                producedDigests[modPtr] = sha256HexString(rawBytes);
                return true;
            }

            default:
            {
                // Native assets (`asset/`, `scene/`, `audio/`, `video/`,
                // and game-specific categories): retain native format without unnecessary conversion!
                return cookBinaryResource(f, f.category, relInsideCat.replace("\\", "/"), writer,
                    producedPointers, producedDigests, error);
            }
        }
    }

    private bool cookBinaryResource(const SourceFileEntry f, string drawer, string resourceName,
        WardrobeResourceProvider writer, out string[] producedPointers,
        out string[string] producedDigests, out string error)
    {
        immutable(ubyte)[] bytes;
        try
        {
            bytes = cast(immutable(ubyte)[]) read(f.absolutePath);
        }
        catch (Exception ex)
        {
            error = "Unable to read source asset '" ~ f.relativePathStr ~ "': " ~ ex.msg;
            return false;
        }
        string pointer = "@" ~ drawer ~ ":" ~ resourceName;
        ResourceMetadata meta;
        meta.identifier = ResourceId(pointer);
        meta.typeName = drawer;
        meta.mediaType = inferMediaType(f.relativePathStr);
        meta.byteSize = bytes.length;
        meta.binarySubtype = 0x00;
        if (!writer.upsertResource(meta.identifier, bytes, meta, error))
        {
            return false;
        }
        producedPointers ~= pointer;
        producedDigests[pointer] = sha256HexString(bytes);
        error = null;
        return true;
    }

    /// Compile the same source the package will use, without writing to the project.
    static bool previewFragment(string source, out immutable(ubyte)[] code, out string error)
    {
        import std.file : tempDir, write, remove;
        import std.uuid : randomUUID;
        import std.conv : to;
        string path = buildPath(tempDir(), "material-" ~ randomUUID().to!string ~ ".frag");
        write(path, source);
        scope (exit) remove(path);
        return compileShaderToSpirv(path, ShaderStage.fragment,
            resolveToolPath("", "", "GLSLC", "glslc"), resolveToolPath("", "", "SPIRV_VAL", "spirv-val"),
            code, error);
    }

    private static bool compileShaderToSpirv(string sourcePath, ShaderStage stage,
        string glslcPath, string spirvValPath, out immutable(ubyte)[] spvBytes, out string error)
    {
        if (glslcPath.length == 0 || !exists(glslcPath))
        {
            error = "Shader compilation requires glslc, which was not found";
            return false;
        }
        string stageFlag = stage == ShaderStage.vertex ? "vert"
            : (stage == ShaderStage.compute ? "comp" : "frag");
        string tmpSpv = buildPath(dirName(sourcePath), ".cook-" ~ randomUUID().toString() ~ ".spv");
        // Write temp SPV outside source tree (in TMPDIR or /tmp) so source dir is never touched!
        import std.file : tempDir;
        tmpSpv = buildPath(tempDir(), "bluelava-cook-" ~ randomUUID().toString() ~ ".spv");
        scope (exit) bestEffortRemoveFile(tmpSpv);

        auto res = execute([glslcPath, "-fshader-stage=" ~ stageFlag, sourcePath, "-o", tmpSpv], null,
            Config.suppressConsole);
        if (res.status != 0)
        {
            error = "glslc failed for '" ~ sourcePath ~ "': " ~ res.output;
            return false;
        }
        if (spirvValPath.length != 0 && exists(spirvValPath))
        {
            auto valRes = execute([spirvValPath, tmpSpv], null, Config.suppressConsole);
            if (valRes.status != 0)
            {
                error = "spirv-val failed for '" ~ sourcePath ~ "': " ~ valRes.output;
                return false;
            }
        }
        spvBytes = cast(immutable(ubyte)[]) read(tmpSpv);
        error = null;
        return true;
    }

    private static string[] shaderToolFileNames(string toolName)
    {
        version (Windows)
        {
            return [toolName ~ ".exe", toolName];
        }
        else
        {
            return [toolName];
        }
    }

    /// LunarG installs shader tools in `Bin` on Windows and in `bin` or an architecture folder on Linux.
    private static string[] vulkanSdkToolDirectories(string sdk)
    {
        version (Windows)
        {
            return [buildPath(sdk, "Bin"), buildPath(sdk, "bin")];
        }
        else
        {
            return [
                buildPath(sdk, "bin"),
                buildPath(sdk, "x86_64", "bin"),
                buildPath(sdk, "aarch64", "bin"),
            ];
        }
    }

    private static bool findManifestShaderTool(string manifest, const string[] names, out string path)
    {
        try
        {
            if (!exists(manifest) || !isFile(manifest))
            {
                return false;
            }
            foreach (line; readText(manifest).lineSplitter)
            {
                ptrdiff_t separator = line.indexOf(' ');
                if (separator <= 0)
                {
                    continue;
                }
                string keyName = baseName(line[0 .. separator].replace("\\", "/"));
                string target = line[separator + 1 .. $].strip;
                string targetName = baseName(target);
                foreach (name; names)
                {
                    if ((keyName.toLower == name.toLower || targetName.toLower == name.toLower)
                        && exists(target) && isFile(target))
                    {
                        path = absolutePath(target);
                        return true;
                    }
                }
            }
        }
        catch (Exception)
        {
        }
        return false;
    }

    private static string resolveToolPath(string optionPath, string configPath,
        string envVar, string toolName)
    {
        if (optionPath.length != 0 && exists(optionPath)) return optionPath;
        if (configPath.length != 0 && exists(configPath)) return configPath;
        string fromEnv = environment.get(envVar, "");
        if (fromEnv.length != 0 && exists(fromEnv)) return fromEnv;

        string[] names = shaderToolFileNames(toolName);
        string sdk = environment.get("VULKAN_SDK", "");
        if (sdk.length != 0)
        {
            foreach (dir; vulkanSdkToolDirectories(sdk))
            {
                foreach (name; names)
                {
                    string installed = buildPath(dir, name);
                    if (exists(installed) && isFile(installed))
                    {
                        return absolutePath(installed);
                    }
                }
            }
        }

        string[] repositories = [
            "sulfur++windows_vulkan_sdk+sulfur_windows_vulkan_tools",
            "+windows_shader_tools+windows_shader_tools",
            "+http_archive+vulkan_sdk_tools",
            "+vulkan_sdk_tools",
            "vulkan_sdk_tools",
        ];
        string[] runfilesRoots;
        string runfilesDir = environment.get("RUNFILES_DIR", "");
        if (runfilesDir.length != 0)
        {
            runfilesRoots ~= runfilesDir;
        }
        string exePath;
        try
        {
            exePath = thisExePath();
            runfilesRoots ~= exePath ~ ".runfiles";
        }
        catch (Exception) {}

        string[] candidates;
        foreach (repository; repositories)
        {
            foreach (name; names)
            {
                candidates ~= buildPath("external", repository, "bin", name);
                candidates ~= buildPath("..", repository, "bin", name);
                foreach (root; runfilesRoots)
                {
                    candidates ~= buildPath(root, repository, "bin", name);
                }
            }
        }
        if (exePath.length != 0)
        {
            foreach (name; names)
            {
                candidates ~= buildPath(dirName(exePath), name);
            }
        }
        foreach (candidate; candidates)
        {
            if (exists(candidate) && isFile(candidate))
                return absolutePath(candidate);
        }

        string[] manifests;
        string envManifest = environment.get("RUNFILES_MANIFEST_FILE", "");
        if (envManifest.length != 0)
        {
            manifests ~= envManifest;
        }
        if (exePath.length != 0)
        {
            manifests ~= exePath ~ ".runfiles_manifest";
            manifests ~= buildPath(exePath ~ ".runfiles", "MANIFEST");
        }
        foreach (manifest; manifests)
        {
            string found;
            if (findManifestShaderTool(manifest, names, found))
            {
                return found;
            }
        }

        string pathEnv = environment.get("PATH", "");
        version (Windows)
        {
            string[] pathDirs = pathEnv.split(";");
        }
        else
        {
            string[] pathDirs = pathEnv.split(":");
        }
        foreach (dir; pathDirs)
        {
            if (dir.length == 0)
            {
                continue;
            }
            foreach (name; names)
            {
                string cand = buildPath(dir, name);
                if (exists(cand) && isFile(cand))
                {
                    return absolutePath(cand);
                }
            }
        }
        return null;
    }

    /// Hashes a file, or returns the known hash while the file's size and times are unchanged.
    private static string hashSourceFile(DirEntry entry, SourceFileHash[string]* known)
    {
        if (known is null)
        {
            return sha256HexString(cast(const(ubyte)[]) read(entry.name));
        }
        SourceFileHash current;
        current.size = entry.size;
        current.modified = entry.timeLastModified;
        version (Windows)
        {
            current.changed = entry.timeCreated;
        }
        else
        {
            current.changed = entry.timeStatusChanged;
        }
        if (auto previous = entry.name in *known)
        {
            if (previous.size == current.size && previous.modified == current.modified &&
                previous.changed == current.changed)
            {
                return previous.sha256Hex;
            }
        }
        // Another write soon after this one can leave the same times, so keep only the hashes of settled files.
        bool settled = Clock.currTime - current.modified > dur!"seconds"(2);
        current.sha256Hex = sha256HexString(cast(const(ubyte)[]) read(entry.name));
        if (settled)
        {
            (*known)[entry.name] = current;
        }
        else
        {
            (*known).remove(entry.name);
        }
        return current.sha256Hex;
    }

    private static bool scanSourceFiles(string packageDir, string manifestPath,
        out SourceFileEntry[] files, out string error, SourceFileHash[string]* known = null)
    {
        files = null;
        string manifestRel = relativePath(manifestPath, packageDir).replace("\\", "/");
        void scanDirectory(string directory, string relativeDirectory)
        {
            foreach (entry; dirEntries(directory, SpanMode.shallow))
            {
                string rel = relativeDirectory ~ baseName(entry.name);
                if (rel == manifestRel || rel.startsWith("."))
                {
                    continue;
                }
                if (entry.isDir)
                {
                    if (rel != "script/src")
                    {
                        scanDirectory(entry.name, rel ~ "/");
                    }
                    continue;
                }
                ptrdiff_t slash = rel.indexOf('/');
                if (slash <= 0 || !entry.isFile)
                {
                    continue;
                }

                SourceFileEntry item;
                item.relativePathStr = rel;
                item.absolutePath = entry.name;
                item.category = rel[0 .. slash];
                item.sha256Hex = hashSourceFile(entry, known);
                // Recompile UI definitions cached before labels inherited the flat style.
                if (item.category == "ui" && extension(rel).toLower() == ".json")
                {
                    import std.json : parseJSON;
                    string dependency;
                    try { dependency = screenThemeSource(entry.name, parseJSON(readText(entry.name))); }
                    catch (Exception) { dependency = "invalid"; } // Normal parsing reports the screen and cause.
                    item.sha256Hex = sha256HexString(cast(const(ubyte)[]) ("ui-v2:" ~ item.sha256Hex ~ dependency));
                }
                files ~= item;
            }
        }
        try
        {
            scanDirectory(packageDir, "");
        }
        catch (Exception ex)
        {
            error = "Failed to scan source directory '" ~ packageDir ~ "': " ~ ex.msg;
            return false;
        }
        files.sort!((a, b) => a.relativePathStr < b.relativePathStr);
        error = null;
        return true;
    }

    private static bool loadCookState(string path, out CookStateRecord state)
    {
        state = CookStateRecord.init;
        if (!exists(path) || !isFile(path)) return false;
        try
        {
            JSONValue root = parseJSON(readText(path));
            if (root.type != JSONType.object) return false;
            if (auto fp = "fingerprint" in root)
                if (fp.type == JSONType.string) state.fingerprint = fp.str;
            if (auto fh = "fileHashes" in root)
                if (fh.type == JSONType.object)
                    foreach (k, v; fh.object)
                        if (v.type == JSONType.string) state.fileHashes[k] = v.str;
            if (auto fpMap = "filePointers" in root)
                if (fpMap.type == JSONType.object)
                    foreach (k, v; fpMap.object)
                        if (v.type == JSONType.array)
                        {
                            string[] list;
                            foreach (item; v.array)
                                if (item.type == JSONType.string) list ~= item.str;
                            state.filePointers[k] = list;
                        }
            if (auto dm = "digests" in root)
                if (dm.type == JSONType.object)
                    foreach (k, v; dm.object)
                        if (v.type == JSONType.string) state.digestHexByPointer[k] = v.str;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private static void saveCookState(string path, const CookStateRecord state)
    {
        JSONValue root = JSONValue(string[string].init);
        root["fingerprint"] = JSONValue(state.fingerprint);

        JSONValue fh = JSONValue(string[string].init);
        foreach (k, v; state.fileHashes) fh[k] = JSONValue(v);
        root["fileHashes"] = fh;

        JSONValue fp = JSONValue(string[string].init);
        foreach (k, list; state.filePointers)
        {
            JSONValue[] arr;
            foreach (p; list) arr ~= JSONValue(p);
            fp[k] = JSONValue(arr);
        }
        root["filePointers"] = fp;

        JSONValue dm = JSONValue(string[string].init);
        foreach (k, v; state.digestHexByPointer) dm[k] = JSONValue(v);
        root["digests"] = dm;

        mkdirRecurse(dirName(path));
        write(path, root.toPrettyString());
    }

    private static bool copyDirectoryRecursive(string srcDir, string dstDir, out string error)
    {
        try
        {
            mkdirRecurse(dstDir);
            foreach (entry; dirEntries(srcDir, SpanMode.depth))
            {
                string rel = relativePath(entry.name, srcDir);
                string dstPath = buildPath(dstDir, rel);
                if (entry.isDir)
                {
                    mkdirRecurse(dstPath);
                }
                else if (entry.isFile)
                {
                    mkdirRecurse(dirName(dstPath));
                    copy(entry.name, dstPath);
                    clearWindowsReadOnly(dstPath);
                }
            }
            error = null;
            return true;
        }
        catch (Exception ex)
        {
            error = "Failed to copy directory '" ~ srcDir ~ "' to '" ~ dstDir ~ "': " ~ ex.msg;
            return false;
        }
    }
}
