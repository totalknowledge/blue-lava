// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.project_model;

import bluelava.cooking.source_parser : parseConfigurationLayerJson, parseManifestJson;
import bluelava.core.manifest : ConfigurationLayer, ConfigurationScope, ContentPackageKind, GameManifest;
import bluelava.core.scripting : scriptingApiSettingPrefix, ScriptLanguage;
import bluelava.core.types : PropertyValue, PropertyValueKind, validIdentifier;
import std.algorithm.searching : startsWith;
import std.algorithm.sorting : sort;
import std.file : dirEntries, exists, isDir, isFile, readText, SpanMode;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : baseName, buildPath, isAbsolute;
import std.uni : toLower;

/// Canonical singular content category directories under each source content package.
public static immutable string[] standardContentCategories = [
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

/// Build script file names this platform runs from `game/script/src`, in order of preference. Only the
/// first one present runs.
version (Windows)
{
    public static immutable string[] hostScriptBuildNames = ["build.bat", "build.ps1"];
}
else
{
    public static immutable string[] hostScriptBuildNames = ["build.sh"];
}

/// True when `fileName` names a script build script on any supported platform.
bool isScriptBuildName(string fileName)
{
    string lower = fileName.toLower();
    return lower == "build.sh" || lower == "build.bat" || lower == "build.ps1";
}

/// Authoring project configuration (`project.json`), reusable across Development Player,
/// Builder, Designer, and automated build pipelines.
struct ProjectConfig
{
    string projectIdentifier;
    string displayName;
    /// Relative (to project root) or absolute source content root; defaults to `"project"`.
    string sourceRoot = "project";
    /// Relative (to project root) or absolute cooking output root; defaults to `"build"`.
    string buildRoot = "build";
    /// Relative (to project root) or absolute production bundle output root; defaults to `"bundle"`.
    string bundleRoot = "bundle";
    /// Optional base executable filename for assembled production bundles (defaults to game identifier).
    string executableName;
    bool includeReadme = true;
    /// Configurable base name for the cooked base game Wardrobe database.
    /// Defaults to `projectIdentifier` (or the base game manifest identifier). Never hard-coded to `"wardrobe"`.
    string gameDatabaseName;
    /// Optional per-expansion database base name overrides (defaults to each expansion's package identifier).
    string[string] expansionDatabaseNames;
    /// Optional per-mod database base name overrides (defaults to each mod's package identifier).
    string[string] modDatabaseNames;
    /// Optional explicit expansion allowlist; empty includes all discovered `project/expansion/*`.
    string[] includedExpansions;
    /// Optional explicit mod allowlist; empty includes all discovered `project/mod/*`.
    string[] includedMods;
    /// Optional path to an installed or separately developed base game for standalone expansion/mod projects.
    string externalBaseGamePath;
    /// Whether development trust applies to cooked development packages in dev runs.
    bool developmentTrustEnabled = true;
    /// Optional explicit paths to shader compiler (`glslc`) and SPIR-V validator (`spirv-val`).
    string shaderCompilerPath;
    string spirvValidatorPath;
    /// Development execution defaults.
    string[] devCapabilities;
    bool devHeadless = false;
    /// True when `scriptPolicy` selects the script languages, so builds include and permit only those.
    bool scriptLanguagesSelected;
    /// Sulfur adapter names of the selected script languages.
    string[] scriptLanguages;
}

/// Discovered editable source package and its target cooked output paths.
struct SourcePackageLayout
{
    ContentPackageKind kind = ContentPackageKind.game;
    string packageIdentifier;
    string sourceDirectory;
    string manifestPath;
    /// Configurable Wardrobe database base name (e.g. `my-game`, `resources`, `northern-reaches`).
    string databaseName;
    /// Parent directory holding the cooked database (`build/content/game`, `build/content/expansion/<id>`, `build/mod/<id>`).
    string cookedParentDirectory;
    /// Concrete Wardrobe database directory (`<cookedParentDirectory>/<databaseName>`).
    string cookedDatabasePath;
}

public string resolveProjectPath(string projectRoot, string configuredPath)
{
    if (configuredPath.length == 0)
    {
        return projectRoot;
    }
    return isAbsolute(configuredPath) ? configuredPath : buildPath(projectRoot, configuredPath);
}

/// Locates a package's editable manifest file (`manifest.json` or `manifest`).
public string findPackageManifestFile(string packageSourceDir)
{
    string jsonPath = buildPath(packageSourceDir, "manifest.json");
    if (exists(jsonPath) && isFile(jsonPath))
    {
        return jsonPath;
    }
    string plainPath = buildPath(packageSourceDir, "manifest");
    if (exists(plainPath) && isFile(plainPath))
    {
        return plainPath;
    }
    return null;
}

/// Reads the `scripting.api.*` settings that the game in `gameDirectory` sets in its manifest and its
/// game developer configuration, by API name. An API that is absent stays off in the Player.
public bool[string] readScriptApiSettings(string gameDirectory)
{
    bool[string] settings;
    void apply(string identifier, const PropertyValue value)
    {
        if (identifier.startsWith(scriptingApiSettingPrefix) && value.kind == PropertyValueKind.boolean)
        {
            settings[identifier[scriptingApiSettingPrefix.length .. $]] = value.booleanValue;
        }
    }

    string manifestPath = findPackageManifestFile(gameDirectory);
    GameManifest manifest;
    string error;
    if (manifestPath !is null && parseManifestJson(readText(manifestPath), manifest, error))
    {
        foreach (setting; manifest.settings)
        {
            if (setting.hasDefault)
            {
                apply(setting.identifier, setting.defaultValue);
            }
        }
    }
    string folder = buildPath(gameDirectory, "configuration");
    if (exists(folder) && isDir(folder))
    {
        foreach (entry; dirEntries(folder, "*.json", SpanMode.depth))
        {
            ConfigurationLayer layer;
            if (entry.isFile && parseConfigurationLayerJson(readText(entry.name), "game",
                ConfigurationScope.gameDeveloper, layer, error) &&
                layer.scopeLevel == ConfigurationScope.gameDeveloper)
            {
                foreach (item; layer.entries)
                {
                    apply(item.identifier, item.value);
                }
            }
        }
    }
    return settings;
}

/// Loads `project.json` (or `project/project.json`) if present, or synthesizes a valid
/// default `ProjectConfig` from the project directory name and base game manifest.
public bool loadProjectConfig(string projectRoot, out ProjectConfig config, out string error)
{
    config = ProjectConfig.init;
    if (projectRoot.length == 0 || !exists(projectRoot) || !isDir(projectRoot))
    {
        error = "Development project directory does not exist: '" ~ projectRoot ~ "'";
        return false;
    }

    string configPath = buildPath(projectRoot, "project.json");
    if (!exists(configPath) || !isFile(configPath))
    {
        string altPath = buildPath(projectRoot, "project", "project.json");
        if (exists(altPath) && isFile(altPath))
        {
            configPath = altPath;
        }
        else
        {
            configPath = null;
        }
    }

    if (configPath !is null)
    {
        try
        {
            JSONValue root = parseJSON(readText(configPath));
            if (root.type != JSONType.object)
            {
                error = "Project configuration '" ~ configPath ~ "' must be a JSON object";
                return false;
            }
            if (auto f = "projectIdentifier" in root)
                if (f.type == JSONType.string) config.projectIdentifier = f.str;
            if (auto f = "identifier" in root)
                if (config.projectIdentifier.length == 0 && f.type == JSONType.string)
                    config.projectIdentifier = f.str;
            if (auto f = "displayName" in root)
                if (f.type == JSONType.string) config.displayName = f.str;
            if (auto f = "sourceRoot" in root)
                if (f.type == JSONType.string && f.str.length != 0) config.sourceRoot = f.str;
            if (auto f = "buildRoot" in root)
                if (f.type == JSONType.string && f.str.length != 0) config.buildRoot = f.str;
            if (auto f = "bundleRoot" in root)
                if (f.type == JSONType.string && f.str.length != 0) config.bundleRoot = f.str;
            if (auto f = "includeReadme" in root)
            {
                if (f.type != JSONType.true_ && f.type != JSONType.false_)
                {
                    error = "includeReadme must be a boolean in " ~ configPath;
                    return false;
                }
                config.includeReadme = f.boolean;
            }
            if (auto f = "executableName" in root)
                if (f.type == JSONType.string) config.executableName = f.str;
            if (auto f = "gameDatabaseName" in root)
                if (f.type == JSONType.string) config.gameDatabaseName = f.str;
            if (auto f = "externalBaseGamePath" in root)
                if (f.type == JSONType.string) config.externalBaseGamePath = f.str;
            if (auto f = "developmentTrustEnabled" in root)
                if (f.type == JSONType.true_ || f.type == JSONType.false_)
                    config.developmentTrustEnabled = f.boolean;
            if (auto f = "shaderCompilerPath" in root)
                if (f.type == JSONType.string) config.shaderCompilerPath = f.str;
            if (auto f = "spirvValidatorPath" in root)
                if (f.type == JSONType.string) config.spirvValidatorPath = f.str;
            if (auto f = "devHeadless" in root)
                if (f.type == JSONType.true_ || f.type == JSONType.false_)
                    config.devHeadless = f.boolean;
            if (auto policy = "scriptPolicy" in root)
                if (policy.type == JSONType.object)
                {
                    config.scriptLanguagesSelected = true;
                    foreach (language; __traits(allMembers, ScriptLanguage))
                    {
                        auto entry = (language == "webassembly" ? "wasm" : language) in policy.object;
                        if (entry is null || entry.type != JSONType.object)
                            continue;
                        if (auto enabled = "enabled" in entry.object)
                            if (enabled.type == JSONType.true_) config.scriptLanguages ~= language;
                    }
                }
            if (auto f = "includedExpansions" in root)
                if (f.type == JSONType.array)
                    foreach (item; f.array)
                        if (item.type == JSONType.string) config.includedExpansions ~= item.str;
            if (auto f = "includedMods" in root)
                if (f.type == JSONType.array)
                    foreach (item; f.array)
                        if (item.type == JSONType.string) config.includedMods ~= item.str;
            if (auto f = "devCapabilities" in root)
                if (f.type == JSONType.array)
                    foreach (item; f.array)
                        if (item.type == JSONType.string) config.devCapabilities ~= item.str;
            if (auto f = "expansionDatabaseNames" in root)
                if (f.type == JSONType.object)
                    foreach (k, v; f.object)
                        if (v.type == JSONType.string) config.expansionDatabaseNames[k] = v.str;
            if (auto f = "modDatabaseNames" in root)
                if (f.type == JSONType.object)
                    foreach (k, v; f.object)
                        if (v.type == JSONType.string) config.modDatabaseNames[k] = v.str;
        }
        catch (Exception ex)
        {
            error = "Failed to parse project configuration '" ~ configPath ~ "': " ~ ex.msg;
            return false;
        }
    }

    if (config.projectIdentifier.length == 0)
    {
        config.projectIdentifier = baseName(projectRoot);
    }
    if (config.displayName.length == 0)
    {
        config.displayName = config.projectIdentifier;
    }
    if (config.gameDatabaseName.length == 0)
    {
        config.gameDatabaseName = config.projectIdentifier;
    }
    if (!validIdentifier(config.gameDatabaseName))
    {
        error = "Configured gameDatabaseName '" ~ config.gameDatabaseName ~ "' is not a valid identifier";
        return false;
    }
    error = null;
    return true;
}

/// Discovers editable source packages under a Blue Lava development project:
///   - `project/game/` (base game)
///   - `project/expansion/<name>/` (official expansions)
///   - `project/mod/<name>/` (community mods)
///   - OR standalone expansion/mod project where `project/manifest(.json)` exists directly.
public bool discoverSourcePackages(string projectRoot, const ProjectConfig config,
    out SourcePackageLayout[] packages, out string error, string buildRootOverride = null)
{
    packages = null;
    string sourceRoot = resolveProjectPath(projectRoot, config.sourceRoot);
    if (!exists(sourceRoot) || !isDir(sourceRoot))
    {
        error = "Project source directory does not exist: '" ~ sourceRoot ~ "'";
        return false;
    }
    string buildRoot = buildRootOverride.length != 0
        ? buildRootOverride : resolveProjectPath(projectRoot, config.buildRoot);
    string contentRoot = buildPath(buildRoot, "content");
    string modOutRoot = buildPath(buildRoot, "mod");

    // 1. Base game (`project/game/`)
    string gameDir = buildPath(sourceRoot, "game");
    if (exists(gameDir) && isDir(gameDir))
    {
        string manPath = findPackageManifestFile(gameDir);
        if (manPath is null)
        {
            error = "Base game source directory '" ~ gameDir ~ "' is missing a manifest file";
            return false;
        }
        string dbName = config.gameDatabaseName.length != 0
            ? config.gameDatabaseName : config.projectIdentifier;
        SourcePackageLayout layout;
        layout.kind = ContentPackageKind.game;
        layout.packageIdentifier = config.projectIdentifier;
        layout.sourceDirectory = gameDir;
        layout.manifestPath = manPath;
        layout.databaseName = dbName;
        layout.cookedParentDirectory = buildPath(contentRoot, "game");
        layout.cookedDatabasePath = buildPath(layout.cookedParentDirectory, dbName);
        packages ~= layout;
    }

    // 2. Expansions (`project/expansion/<name>/`)
    string expRoot = buildPath(sourceRoot, "expansion");
    if (exists(expRoot) && isDir(expRoot))
    {
        string[] expDirs;
        foreach (entry; dirEntries(expRoot, SpanMode.shallow))
        {
            if (entry.isDir && baseName(entry.name)[0] != '.')
                expDirs ~= entry.name;
        }
        expDirs.sort();
        foreach (expDir; expDirs)
        {
            string dirName = baseName(expDir);
            if (config.includedExpansions.length != 0 && !containsStr(config.includedExpansions, dirName))
                continue;
            string manPath = findPackageManifestFile(expDir);
            if (manPath is null) continue;
            string dbName = dirName;
            if (auto customName = dirName in config.expansionDatabaseNames)
                dbName = *customName;
            SourcePackageLayout layout;
            layout.kind = ContentPackageKind.expansion;
            layout.packageIdentifier = dirName;
            layout.sourceDirectory = expDir;
            layout.manifestPath = manPath;
            layout.databaseName = dbName;
            layout.cookedParentDirectory = buildPath(contentRoot, "expansion", dirName);
            layout.cookedDatabasePath = buildPath(layout.cookedParentDirectory, dbName);
            packages ~= layout;
        }
    }

    // 3. Mods (`project/mod/<name>/`)
    string modRoot = buildPath(sourceRoot, "mod");
    if (exists(modRoot) && isDir(modRoot))
    {
        string[] modDirs;
        foreach (entry; dirEntries(modRoot, SpanMode.shallow))
        {
            if (entry.isDir && baseName(entry.name)[0] != '.')
                modDirs ~= entry.name;
        }
        modDirs.sort();
        foreach (modDir; modDirs)
        {
            string dirName = baseName(modDir);
            if (config.includedMods.length != 0 && !containsStr(config.includedMods, dirName))
                continue;
            string manPath = findPackageManifestFile(modDir);
            if (manPath is null) continue;
            string dbName = dirName;
            if (auto customName = dirName in config.modDatabaseNames)
                dbName = *customName;
            SourcePackageLayout layout;
            layout.kind = ContentPackageKind.mod;
            layout.packageIdentifier = dirName;
            layout.sourceDirectory = modDir;
            layout.manifestPath = manPath;
            layout.databaseName = dbName;
            layout.cookedParentDirectory = buildPath(modOutRoot, dirName);
            layout.cookedDatabasePath = buildPath(layout.cookedParentDirectory, dbName);
            packages ~= layout;
        }
    }

    // 4. Standalone expansion or mod project (`project/manifest.json` directly in sourceRoot)
    if (packages.length == 0)
    {
        string standaloneMan = findPackageManifestFile(sourceRoot);
        if (standaloneMan !is null)
        {
            SourcePackageLayout layout;
            layout.kind = ContentPackageKind.mod; // refined after parsing manifest.packageKind
            layout.packageIdentifier = config.projectIdentifier;
            layout.sourceDirectory = sourceRoot;
            layout.manifestPath = standaloneMan;
            layout.databaseName = config.gameDatabaseName.length != 0
                ? config.gameDatabaseName : config.projectIdentifier;
            layout.cookedParentDirectory = buildPath(modOutRoot, layout.packageIdentifier);
            layout.cookedDatabasePath = buildPath(layout.cookedParentDirectory, layout.databaseName);
            packages ~= layout;
        }
    }

    if (packages.length == 0)
    {
        error = "No editable content packages found under '" ~ sourceRoot ~ "'";
        return false;
    }

    error = null;
    return true;
}

private bool containsStr(const string[] list, string target)
{
    foreach (item; list)
        if (item == target) return true;
    return false;
}
