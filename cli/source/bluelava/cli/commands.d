// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.commands;

import bluelava.cli.options;
import bluelava.cli.runtime_locator;
import bluelava.cooking;
import bluelava.core.manifest : ContentPackageKind, GameManifest;
import bluelava.core.module_descriptors : BlueLavaEngineVersion;
import bluelava.core.scripting : scriptWorkerPathEnvironment;
import bluelava.core.types : validIdentifier;
import std.algorithm.iteration : map;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : array, join, replace;
import std.conv : to;
import std.datetime.systime : SysTime;
import std.file : dirEntries, exists, isDir, isFile, isSymlink, mkdirRecurse, readText, rmdirRecurse,
    SpanMode, timeLastModified, write;
import std.json : JSONValue;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, dirSeparator,
    pathSplitter, relativePath;
import std.process : Config, environment, execute, spawnProcess, wait;
import std.stdio : stderr, writeln;
import std.string : indexOf, lineSplitter, strip, toLower;

private string engineVersionString()
{
    return BlueLavaEngineVersion.major.to!string ~ "." ~
        BlueLavaEngineVersion.minor.to!string ~ "." ~
        BlueLavaEngineVersion.patch.to!string;
}

private void printDiagnostics(const CookDiagnostic[] diagnostics)
{
    foreach (ref d; diagnostics)
    {
        string level = d.isError ? "error" : "warning";
        if (d.packageIdentifier.length != 0 && d.sourcePath.length != 0)
        {
            stderr.writeln("bluelavacli: ", level, ": [", d.packageIdentifier, "] ",
                d.sourcePath, ": ", d.message);
        }
        else if (d.sourcePath.length != 0)
        {
            stderr.writeln("bluelavacli: ", level, ": ", d.sourcePath, ": ", d.message);
        }
        else
        {
            stderr.writeln("bluelavacli: ", level, ": ", d.message);
        }
    }
}

private CookOptions buildCookOptions(const CliOptions options, const CliRuntimeLocator locator,
    string explicitBuildDir = null)
{
    CookOptions cookOpts;
    cookOpts.forceRecook = options.force;
    cookOpts.buildRootOverride = explicitBuildDir.length != 0 ? explicitBuildDir : options.buildDir;
    cookOpts.gameDatabaseNameOverride = options.gameDatabaseName;
    foreach (k, v; options.expansionDatabaseNames)
    {
        cookOpts.expansionDatabaseNameOverrides[k] = v;
    }
    foreach (k, v; options.modDatabaseNames)
    {
        cookOpts.modDatabaseNameOverrides[k] = v;
    }
    locator.findShaderTools(cookOpts.shaderCompilerPath, cookOpts.spirvValidatorPath);
    return cookOpts;
}

private bool isPathSameOrAncestor(string candidate, string target)
{
    string normCand = buildNormalizedPath(absolutePath(candidate));
    string normTarget = buildNormalizedPath(absolutePath(target));
    if (normCand == normTarget)
    {
        return true;
    }
    if (isFilesystemRoot(normCand))
    {
        return true;
    }
    string prefix = normCand.endsWithSlash() ? normCand : normCand ~ dirSeparator;
    return normTarget.startsWith(prefix) ||
        normTarget.startsWith(normCand ~ (dirSeparator == "\\" ? "/" : "\\"));
}

private bool endsWithSlash(string p)
{
    return p.length != 0 && (p[$ - 1] == '/' || p[$ - 1] == '\\');
}

private bool isFilesystemRoot(string path)
{
    if (path == "/" || path == "\\")
    {
        return true;
    }
    version (Windows)
    {
        return path.length == 3 && path[1] == ':' && (path[2] == '\\' || path[2] == '/');
    }
    else
    {
        return false;
    }
}

/// Verifies a directory targeted by `bluelavacli clean` is a generated artifact directory and
/// never the project root, editable source content, a parent directory, saved games, or user config.
bool isSafeCleanTarget(string targetDir, string projectRoot, string sourceRoot, out string reason)
{
    if (targetDir.length == 0)
    {
        reason = "clean target directory is empty";
        return false;
    }
    string normTarget = buildNormalizedPath(absolutePath(targetDir));
    string normProject = buildNormalizedPath(absolutePath(projectRoot));
    string normSource = buildNormalizedPath(absolutePath(sourceRoot));

    if (isFilesystemRoot(normTarget) || normTarget.length <= 1)
    {
        reason = "refusing to remove filesystem root";
        return false;
    }
    if (isPathSameOrAncestor(normTarget, normProject))
    {
        reason = "refusing to remove project root or an ancestor directory: '" ~ normTarget ~ "'";
        return false;
    }
    if (isPathSameOrAncestor(normTarget, normSource) || isPathSameOrAncestor(normSource, normTarget))
    {
        reason = "refusing to remove editable source directory: '" ~ normTarget ~ "'";
        return false;
    }

    string leaf = baseName(normTarget).toLower();
    foreach (protectedName; ["project", "src", "source", "save", "saves", "saved", "saved-games",
        "user-config", "preferences", ".git"])
    {
        if (leaf == protectedName)
        {
            reason = "refusing to remove protected non-artifact directory '" ~ normTarget ~ "'";
            return false;
        }
    }

    reason = null;
    return true;
}

private int runVersion()
{
    string ver = engineVersionString();
    writeln("bluelavacli ", ver, " (Blue Lava Engine ", ver, ")");
    writeln("License: GPL-3.0-or-later (redistributable Blue Lava runtime: MIT)");
    return 0;
}

private int runHelp(string topic)
{
    writeln(topic.length != 0 ? commandUsage(topic) : globalUsage);
    return 0;
}

private string escapeXmlAttribute(string value)
{
    return value.replace("&", "&amp;")
        .replace("\"", "&quot;")
        .replace("<", "&lt;")
        .replace(">", "&gt;");
}

/// Scaffolds a clean Blue Lava authoring project matching the engine's standard layout.
bool scaffoldNewProject(string targetPath, string titleOverride, out string createdPath, out string error)
{
    createdPath = null;
    string trimmedTarget = targetPath.strip;
    if (trimmedTarget.length == 0)
    {
        error = "Target project path cannot be empty.";
        return false;
    }

    string normalized = buildNormalizedPath(absolutePath(trimmedTarget));
    string identifier = baseName(normalized);
    if (identifier.length == 0 || identifier == "." || identifier == ".." ||
        identifier == "/" || identifier == "\\" || !validIdentifier(identifier) ||
        identifier.canFind('/') || identifier.canFind('\\'))
    {
        error = "Project directory name '" ~ identifier ~ "' is not a valid identifier.";
        return false;
    }

    if (exists(normalized))
    {
        error = "Target path already exists: '" ~ normalized ~ "'.";
        return false;
    }

    string displayName = titleOverride.strip.length != 0 ? titleOverride.strip : identifier;

    try
    {
        string gameDir = buildPath(normalized, "project", "game");
        mkdirRecurse(gameDir);
        foreach (category; standardContentCategories)
        {
            mkdirRecurse(buildPath(gameDir, category));
        }

        JSONValue jsPolicy = JSONValue([
            "compile": JSONValue(false),
            "enabled": JSONValue(true),
            "scene": JSONValue(true),
            "ui": JSONValue(true),
        ]);
        JSONValue scriptPolicy = JSONValue([
            "javascript": jsPolicy,
        ]);
        JSONValue projectJson = JSONValue([
            "projectIdentifier": JSONValue(identifier),
            "displayName": JSONValue(displayName),
            "sourceRoot": JSONValue("project"),
            "buildRoot": JSONValue("build"),
            "bundleRoot": JSONValue("bundle"),
            "gameDatabaseName": JSONValue(identifier),
            "developmentTrustEnabled": JSONValue(false),
            "scriptPolicy": scriptPolicy,
        ]);
        write(buildPath(normalized, "project.json"), projectJson.toPrettyString() ~ "\n");

        JSONValue startupDomain = JSONValue([
            "identifier": JSONValue("world"),
            "name": JSONValue("World"),
            "stepMode": JSONValue("fixed"),
            "fixedDeltaNanoseconds": JSONValue(16666667),
        ]);
        JSONValue startupInstance = JSONValue([
            "domainIdentifier": JSONValue("world"),
            "prefabIdentifier": JSONValue("world"),
        ]);
        JSONValue startupInterface = JSONValue([
            "interfaceIdentifier": JSONValue("content://@ui:main-menu"),
            "instanceIdentifier": JSONValue("main-menu"),
            "visible": JSONValue(true),
        ]);
        JSONValue manifestJson = JSONValue([
            "identifier": JSONValue(identifier),
            "title": JSONValue(displayName),
            "version": JSONValue("1.0.0"),
            "packageKind": JSONValue("game"),
            "license": JSONValue("MIT"),
            "supportedEnvironments": JSONValue([
                JSONValue("client"),
                JSONValue("headless"),
            ]),
            "startupDomains": JSONValue([startupDomain]),
            "startupInstances": JSONValue([startupInstance]),
            "requiredCapabilities": JSONValue([JSONValue("bluelava.scene")]),
            "optionalCapabilities": JSONValue([
                JSONValue("bluelava.window"),
                JSONValue("bluelava.ui"),
                JSONValue("bluelava.scene.presentation"),
            ]),
            "startupInterfaces": JSONValue([startupInterface]),
            "scripts": JSONValue([JSONValue("@script:game")]),
        ]);
        write(buildPath(gameDir, "manifest.json"), manifestJson.toPrettyString() ~ "\n");

        JSONValue defaultsJson = JSONValue([
            "scopeLevel": JSONValue("gameDeveloper"),
            "sourceIdentifier": JSONValue(identifier ~ "-defaults"),
            "entries": JSONValue([
                "scripting.language.javascript": JSONValue(true),
                "scripting.api.component": JSONValue(true),
                "scripting.api.domain": JSONValue(true),
                "scripting.api.entity": JSONValue(true),
                "scripting.api.scene": JSONValue(true),
                "scripting.api.ui": JSONValue(true),
                "window.width": JSONValue(1280),
                "window.height": JSONValue(720),
            ]),
        ]);
        write(buildPath(gameDir, "configuration", "defaults.json"), defaultsJson.toPrettyString() ~ "\n");

        string sceneXml =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" ~
            "<X3D profile=\"Full\" version=\"4.0\">\n" ~
            "  <head>\n" ~
            "    <meta name=\"description\" content=\"" ~ escapeXmlAttribute(displayName) ~ " starter scene\"/>\n" ~
            "  </head>\n" ~
            "  <Scene>\n" ~
            "    <NavigationInfo headlight=\"true\"/>\n" ~
            "    <Background skyColor=\"0.08 0.1 0.16\"/>\n" ~
            "    <Viewpoint description=\"Main camera\" position=\"0 1.5 6\"/>\n" ~
            "  </Scene>\n" ~
            "</X3D>\n";
        write(buildPath(gameDir, "scene", "world.x3d"), sceneXml);

        JSONValue prefabJson = JSONValue([
            "identifier": JSONValue("world"),
            "displayName": JSONValue("World"),
            "entities": JSONValue([
                JSONValue([
                    "localId": JSONValue("world"),
                    "name": JSONValue("World"),
                    "scripts": JSONValue([JSONValue("@script:game")]),
                    "components": JSONValue([
                        JSONValue([
                            "typeIdentifier": JSONValue("bluelava.scene.instance"),
                            "properties": JSONValue([
                                "scene": JSONValue("content://@scene:world.x3d"),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
        ]);
        write(buildPath(gameDir, "prefab", "world.json"), prefabJson.toPrettyString() ~ "\n");

        JSONValue uiJson = JSONValue([
            "identifier": JSONValue("main-menu"),
            "scaling": JSONValue([
                "referenceWidth": JSONValue(1280),
                "referenceHeight": JSONValue(720),
                "mode": JSONValue("height"),
            ]),
            "root": JSONValue([
                "kind": JSONValue("column"),
                "identifier": JSONValue("root"),
                "padding": JSONValue(32),
                "gap": JSONValue(16),
                "placement": JSONValue([
                    "width": JSONValue([
                        "mode": JSONValue("percent"),
                        "value": JSONValue(100),
                    ]),
                    "height": JSONValue([
                        "mode": JSONValue("percent"),
                        "value": JSONValue(100),
                    ]),
                ]),
                "children": JSONValue([
                    JSONValue([
                        "kind": JSONValue("label"),
                        "identifier": JSONValue("title"),
                        "text": JSONValue(displayName),
                    ]),
                ]),
            ]),
        ]);
        write(buildPath(gameDir, "ui", "main-menu.json"), uiJson.toPrettyString() ~ "\n");

        JSONValue scriptMetaJson = JSONValue([
            "identifier": JSONValue("game"),
            "resource": JSONValue("game://@script:game.js"),
            "language": JSONValue("javascript"),
            "entryPoints": JSONValue([
                "initialize": JSONValue("on_init"),
                "update": JSONValue("on_update"),
            ]),
            "requiredSurfaces": JSONValue([
                JSONValue("component"),
                JSONValue("domain"),
                JSONValue("entity"),
            ]),
        ]);
        write(buildPath(gameDir, "script", "game.json"), scriptMetaJson.toPrettyString() ~ "\n");

        string scriptSource =
            "let domain = 0;\n" ~
            "\n" ~
            "function on_init(domainId) {\n" ~
            "    domain = Number(domainId);\n" ~
            "}\n" ~
            "\n" ~
            "function on_update() {\n" ~
            "}\n";
        write(buildPath(gameDir, "script", "game.js"), scriptSource);
    }
    catch (Exception ex)
    {
        try
        {
            if (exists(normalized))
            {
                rmdirRecurse(normalized);
            }
        }
        catch (Exception)
        {
        }
        error = "Failed to scaffold project at '" ~ normalized ~ "': " ~ ex.msg;
        return false;
    }

    createdPath = normalized;
    error = null;
    return true;
}

private int runNew(const CliOptions options)
{
    string createdPath;
    string err;
    if (!scaffoldNewProject(options.projectPath, options.projectTitle, createdPath, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    writeln("Created Blue Lava project at ", createdPath);
    writeln("  Config:   project.json");
    writeln("  Manifest: project/game/manifest.json");
    writeln("  Scene:    project/game/scene/world.x3d");
    writeln("  Prefab:   project/game/prefab/world.json");
    writeln("  UI:       project/game/ui/main-menu.json");
    writeln("  Script:   project/game/script/game.js");
    writeln("Next: run 'bluelavacli validate ", options.projectPath, "' or 'bluelavacli run ", options.projectPath, "'.");
    return 0;
}

struct CompilerInfo
{
    string name;
    string path;
    string versionLine;
}

struct SdkComponentInfo
{
    string versionString;
    string libraryDir;
    size_t libraryCount;
    string headerPath;
    bool hasLibraries;
    bool hasHeaders;
}

struct VulkanEnvironmentInfo
{
    bool vulkanInfoAvailable;
    string instanceVersion;
    string[] devices;
    bool av1DecodeSupported;
    bool av1EncodeSupported;
    bool videoQueueSupported;
    bool sulfurAv1LibraryPresent;
}

struct CrossToolchainInfo
{
    string androidSdkPath;
    string androidNdkPath;
    string adbPath;
    string mingwGccPath;
    string winePath;
    string clPath;
    string vulkanSdkPath;
    string[] windowsRustTargets;
}

struct HostEnvironmentInfo
{
    CompilerInfo[] dCompilers;
    SdkComponentInfo sulfur;
    SdkComponentInfo wardrobe;
    VulkanEnvironmentInfo vulkan;
    CrossToolchainInfo cross;
}

private string findExecutableOnPath(string name)
{
    string pathEnv = environment.get("PATH", "");
    if (pathEnv.length == 0)
    {
        return null;
    }
    version (Windows)
    {
        enum separator = ';';
        string[] names = name.toLower.endsWith(".exe") ? [name] : [name, name ~ ".exe"];
    }
    else
    {
        enum separator = ':';
        string[] names = [name];
    }
    size_t start = 0;
    while (start <= pathEnv.length)
    {
        ptrdiff_t idx = pathEnv[start .. $].indexOf(separator);
        string dir = idx < 0 ? pathEnv[start .. $] : pathEnv[start .. start + idx];
        if (dir.length != 0)
        {
            foreach (candidateName; names)
            {
                string candidate = buildPath(dir, candidateName);
                if (exists(candidate) && isFile(candidate))
                {
                    return candidate;
                }
            }
        }
        if (idx < 0)
        {
            break;
        }
        start += idx + 1;
    }
    return null;
}

private string firstOutputLine(string text)
{
    foreach (line; text.lineSplitter)
    {
        string trimmed = line.strip;
        if (trimmed.length != 0)
        {
            return trimmed;
        }
    }
    return null;
}

private string probeCommandFirstLine(const string[] command)
{
    try
    {
        auto result = execute(command);
        if (result.status == 0)
        {
            return firstOutputLine(result.output);
        }
    }
    catch (Exception)
    {
    }
    return null;
}

/// Parses `vulkaninfo` output into structured device and AV1 video extension fields.
void parseVulkanInfo(string output, ref VulkanEnvironmentInfo info)
{
    foreach (line; output.lineSplitter)
    {
        string trimmed = line.strip;
        if (trimmed.startsWith("Vulkan Instance Version:"))
        {
            info.instanceVersion = trimmed["Vulkan Instance Version:".length .. $].strip;
        }
        else if (trimmed.startsWith("deviceName"))
        {
            ptrdiff_t eq = trimmed.indexOf('=');
            if (eq >= 0)
            {
                string dev = trimmed[eq + 1 .. $].strip;
                if (dev.length != 0 && !info.devices.canFind(dev))
                {
                    info.devices ~= dev;
                }
            }
        }
        else if (trimmed.startsWith("VK_KHR_video_decode_av1"))
        {
            info.av1DecodeSupported = true;
        }
        else if (trimmed.startsWith("VK_KHR_video_encode_av1"))
        {
            info.av1EncodeSupported = true;
        }
        else if (trimmed.startsWith("VK_KHR_video_queue"))
        {
            info.videoQueueSupported = true;
        }
    }
}

private string readTrimmedFile(string path)
{
    try
    {
        if (exists(path) && isFile(path))
        {
            return firstOutputLine(readText(path));
        }
    }
    catch (Exception)
    {
    }
    return null;
}

HostEnvironmentInfo inspectHostEnvironment(const CliRuntimeLocator locator)
{
    HostEnvironmentInfo info;

    // 1. D compilers (informational only; never treated as an error when missing).
    foreach (compilerName; ["ldc2", "dmd"])
    {
        string path = findExecutableOnPath(compilerName);
        if (path.length != 0)
        {
            string ver = probeCommandFirstLine([path, "--version"]);
            info.dCompilers ~= CompilerInfo(compilerName, path, ver);
        }
    }

    // 2. Sulfur SDK shared libraries, headers, and version.
    string[] libDirs = locator.librarySearchDirectories();
    string[] sdkRoots = locator.sdkSearchRoots();
    foreach (dir; libDirs)
    {
        size_t count = 0;
        try
        {
            foreach (entry; dirEntries(dir, SpanMode.shallow))
            {
                string leaf = baseName(entry.name).toLower;
                if (entry.isFile && (leaf.startsWith("libsulfur-") || leaf.startsWith("sulfur")))
                {
                    ++count;
                    if (leaf.startsWith("libsulfur-format-video") || leaf.startsWith("libsulfur-video") ||
                        leaf.canFind("sulfur-format-video") || leaf.canFind("sulfur-video"))
                    {
                        info.vulkan.sulfurAv1LibraryPresent = true;
                    }
                }
            }
        }
        catch (Exception)
        {
        }
        if (count > 0 && !info.sulfur.hasLibraries)
        {
            info.sulfur.hasLibraries = true;
            info.sulfur.libraryDir = absolutePath(dir);
            info.sulfur.libraryCount = count;
        }
    }
    foreach (root; sdkRoots)
    {
        string statusHeader = buildPath(root, "include", "sulfur", "status.h");
        if (!info.sulfur.hasHeaders && exists(statusHeader) && isFile(statusHeader))
        {
            info.sulfur.hasHeaders = true;
            info.sulfur.headerPath = buildPath(root, "include", "sulfur");
        }
        string verPath = buildPath(root, "VERSION");
        if (info.sulfur.versionString.length == 0 && exists(verPath) && isFile(verPath))
        {
            // Skip Blue Lava's own VERSION file if it lives next to sulfur headers.
            if (exists(statusHeader))
            {
                info.sulfur.versionString = readTrimmedFile(verPath);
            }
        }
    }

    // 3. Wardrobe bindings shared libraries, headers, and version.
    foreach (dir; libDirs)
    {
        version (Windows)
        {
            string libPath = buildPath(dir, "wardrobe_c.dll");
        }
        else
        {
            string libPath = buildPath(dir, "libwardrobe-client.so");
        }
        if (!info.wardrobe.hasLibraries && exists(libPath) && isFile(libPath))
        {
            info.wardrobe.hasLibraries = true;
            info.wardrobe.libraryDir = absolutePath(dir);
            info.wardrobe.libraryCount = 1;
        }
    }
    foreach (root; sdkRoots)
    {
        string headerPath = buildPath(root, "include", "wardrobe-client.h");
        if (!info.wardrobe.hasHeaders && exists(headerPath) && isFile(headerPath))
        {
            info.wardrobe.hasHeaders = true;
            info.wardrobe.headerPath = headerPath;
            string buildInfo = buildPath(root, "BUILD-INFO");
            if (info.wardrobe.versionString.length == 0 && exists(buildInfo) && isFile(buildInfo))
            {
                info.wardrobe.versionString = readTrimmedFile(buildInfo);
            }
        }
    }

    // 4. Vulkan driver and AV1 video support (informational).
    string vulkanInfoExe = findExecutableOnPath("vulkaninfo");
    if (vulkanInfoExe.length != 0)
    {
        try
        {
            auto res = execute([vulkanInfoExe]);
            if (res.status == 0)
            {
                info.vulkan.vulkanInfoAvailable = true;
                parseVulkanInfo(res.output, info.vulkan);
            }
        }
        catch (Exception)
        {
        }
    }

    // 5. Cross-compilation toolchains (informational).
    string androidHome = environment.get("ANDROID_HOME", "");
    if (androidHome.length == 0)
    {
        androidHome = environment.get("ANDROID_SDK_ROOT", "");
    }
    if (androidHome.length != 0 && exists(androidHome) && isDir(androidHome))
    {
        info.cross.androidSdkPath = androidHome;
    }
    string ndkHome = environment.get("ANDROID_NDK_HOME", "");
    if (ndkHome.length != 0 && exists(ndkHome) && isDir(ndkHome))
    {
        info.cross.androidNdkPath = ndkHome;
    }
    info.cross.adbPath = findExecutableOnPath("adb");
    info.cross.mingwGccPath = findExecutableOnPath("x86_64-w64-mingw32-gcc");
    info.cross.winePath = findExecutableOnPath("wine");
    info.cross.clPath = findExecutableOnPath("cl");
    string vulkanSdk = environment.get("VULKAN_SDK", "");
    if (vulkanSdk.length != 0 && exists(vulkanSdk) && isDir(vulkanSdk))
    {
        info.cross.vulkanSdkPath = vulkanSdk;
    }
    string rustupExe = findExecutableOnPath("rustup");
    if (rustupExe.length != 0)
    {
        try
        {
            auto res = execute([rustupExe, "target", "list", "--installed"]);
            if (res.status == 0)
            {
                foreach (line; res.output.lineSplitter)
                {
                    string target = line.strip;
                    if (target.canFind("windows"))
                    {
                        info.cross.windowsRustTargets ~= target;
                    }
                }
            }
        }
        catch (Exception)
        {
        }
    }

    return info;
}

private int runInfo(const CliOptions options, const CliRuntimeLocator locator)
{
    string ver = engineVersionString();
    writeln("Blue Lava Engine ", ver, " (bluelavacli ", ver, ")");
    version (Windows)
    {
        enum platformLabel = "windows";
    }
    else version (linux)
    {
        enum platformLabel = "linux";
    }
    else
    {
        enum platformLabel = "other";
    }
    version (X86_64)
    {
        enum archLabel = "x86_64";
    }
    else version (AArch64)
    {
        enum archLabel = "aarch64";
    }
    else
    {
        enum archLabel = "unknown";
    }
    writeln("Host: ", platformLabel, "-", archLabel);

    bool ok = true;
    writeln();
    writeln("Project:");
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    bool hasProjectFiles = exists(buildPath(projectRoot, "project.json")) ||
        exists(buildPath(projectRoot, "project", "game", "manifest.json"));
    if (options.hasProjectPath || hasProjectFiles)
    {
        ProjectConfig config;
        string err;
        SourcePackageLayout[] packages;
        if (!loadProjectConfig(projectRoot, config, err) ||
            !discoverSourcePackages(projectRoot, config, packages, err))
        {
            stderr.writeln("bluelavacli: error: ", err);
            writeln("  [error] Invalid project at ", projectRoot, ": ", err);
            ok = false;
        }
        else
        {
            writeln("  Path:     ", projectRoot);
            writeln("  Id:       ", config.projectIdentifier);
            writeln("  Title:    ", config.displayName);
            writeln("  Database: ", config.gameDatabaseName);
            writeln("  Packages: ", packages.length);
            foreach (ref pkg; packages)
            {
                writeln("    - ", pkg.packageIdentifier, " (", pkg.kind.to!string, ", db=", pkg.databaseName, ")");
            }
            string[] scriptLanguages;
            string[] unselectedScripts;
            string langErr;
            if (ContentCooker.resolveScriptLanguages(projectRoot, config, scriptLanguages, unselectedScripts, langErr))
            {
                writeln("  Scripts:  ", scriptLanguages.length != 0 ? scriptLanguages.join(", ") : "none");
            }
        }
    }
    else
    {
        writeln("  none (run inside a project directory or pass a project path)");
    }

    HostEnvironmentInfo env = inspectHostEnvironment(locator);

    writeln();
    writeln("D Compilers (optional):");
    if (env.dCompilers.length == 0)
    {
        writeln("  [info] Neither ldc2 nor dmd found (optional; games can be made without a D compiler)");
    }
    else
    {
        foreach (compiler; env.dCompilers)
        {
            writeln("  [ok] ", compiler.name, ": ", compiler.path,
                compiler.versionLine.length != 0 ? " (" ~ compiler.versionLine ~ ")" : "");
        }
    }

    writeln();
    writeln("Sulfur SDK:");
    if (env.sulfur.hasLibraries)
    {
        writeln("  [ok] Libraries: ", env.sulfur.libraryCount, " file(s) in ", env.sulfur.libraryDir);
    }
    else
    {
        version (Windows)
        {
            // Windows programs contain Sulfur, so building and running games needs no SDK.
            writeln("  [info] Shared libraries not found (only needed for native development)");
        }
        else
        {
            writeln("  [missing] Shared libraries not found");
            ok = false;
        }
    }
    if (env.sulfur.hasHeaders)
    {
        writeln("  [ok] Headers:   ", env.sulfur.headerPath);
    }
    else
    {
        writeln("  [info] Headers not found (only needed for native development)");
    }
    if (env.sulfur.versionString.length != 0)
    {
        writeln("  Version:        ", env.sulfur.versionString);
    }

    writeln();
    writeln("Wardrobe Bindings:");
    if (env.wardrobe.hasLibraries)
    {
        writeln("  [ok] Library: ", env.wardrobe.libraryDir);
    }
    else
    {
        writeln("  [missing] Shared library not found");
        ok = false;
    }
    if (env.wardrobe.hasHeaders)
    {
        writeln("  [ok] Header:  ", env.wardrobe.headerPath);
    }
    else
    {
        writeln("  [info] Header not found (only needed for native development)");
    }
    if (env.wardrobe.versionString.length != 0)
    {
        writeln("  Version:      ", env.wardrobe.versionString);
    }

    writeln();
    writeln("Vulkan & AV1:");
    if (env.vulkan.vulkanInfoAvailable)
    {
        writeln("  [ok] Instance: ", env.vulkan.instanceVersion.length != 0 ? env.vulkan.instanceVersion : "detected");
        writeln("  Devices:       ", env.vulkan.devices.length != 0 ? env.vulkan.devices.join(", ") : "none reported");
        writeln("  AV1 decode:    ", env.vulkan.av1DecodeSupported ? "supported (VK_KHR_video_decode_av1)" : "not reported");
        writeln("  AV1 encode:    ", env.vulkan.av1EncodeSupported ? "supported (VK_KHR_video_encode_av1)" : "not reported");
        writeln("  Video queue:   ", env.vulkan.videoQueueSupported ? "supported (VK_KHR_video_queue)" : "not reported");
    }
    else
    {
        writeln("  [info] vulkaninfo not available or no Vulkan driver accessible");
    }
    writeln("  Sulfur AV1:    ", env.vulkan.sulfurAv1LibraryPresent ? "video library present" : "not found");

    writeln();
    writeln("Cross-compilation Toolchains (optional):");
    writeln("  Android SDK:   ", env.cross.androidSdkPath.length != 0 ? env.cross.androidSdkPath : "not configured");
    writeln("  Android NDK:   ", env.cross.androidNdkPath.length != 0 ? env.cross.androidNdkPath : "not configured");
    writeln("  adb:           ", env.cross.adbPath.length != 0 ? env.cross.adbPath : "not found");
    writeln("  MinGW-w64:     ", env.cross.mingwGccPath.length != 0 ? env.cross.mingwGccPath : "not found");
    writeln("  Wine:          ", env.cross.winePath.length != 0 ? env.cross.winePath : "not found");
    writeln("  MSVC cl:       ", env.cross.clPath.length != 0 ? env.cross.clPath : "not found");
    writeln("  VULKAN_SDK:    ", env.cross.vulkanSdkPath.length != 0 ? env.cross.vulkanSdkPath : "not configured");
    writeln("  Rust Windows:  ", env.cross.windowsRustTargets.length != 0
        ? env.cross.windowsRustTargets.join(", ") : "no windows targets installed");

    return ok ? 0 : 1;
}

private bool buildProjectScripts(string projectRoot, const ProjectConfig config,
    bool trusted, out string error)
{
    string sourceDir = buildPath(resolveProjectPath(projectRoot, config.sourceRoot), "game", "script", "src");
    string scriptPath;
    try
    {
        foreach (name; hostScriptBuildNames)
        {
            if (exists(buildPath(sourceDir, name)))
            {
                scriptPath = buildPath(sourceDir, name);
                break;
            }
        }
        if (scriptPath.length == 0)
        {
            return true;
        }
        if (!trusted)
        {
            error = "script build '" ~ scriptPath ~ "' requires --dev-trust for a trusted source project.";
            return false;
        }
        if (!isFile(scriptPath))
        {
            error = "script build '" ~ scriptPath ~ "' is not a file.";
            return false;
        }
        version (Windows)
        {
            // The leading .\ finds the script even when NoDefaultCurrentDirectoryInExePath is set.
            string[] command;
            if (scriptPath.endsWith(".ps1"))
            {
                string powershell = buildPath(environment.get("SystemRoot", `C:\Windows`), "System32",
                    "WindowsPowerShell", "v1.0", "powershell.exe");
                command = [powershell, "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                    "-File", `.\build.ps1`];
            }
            else
            {
                command = [environment.get("ComSpec", "cmd.exe"), "/d", "/c", `.\build.bat`];
            }
            int status = wait(spawnProcess(command, null, Config.none, sourceDir));
        }
        else
        {
            int status = wait(spawnProcess(["bash", "--", "build.sh"], null, Config.none, sourceDir));
        }
        if (status != 0)
        {
            error = "script build '" ~ scriptPath ~ "' failed with exit status " ~ status.to!string ~ ".";
            return false;
        }
        return true;
    }
    catch (Exception ex)
    {
        error = "unable to execute script build '" ~ scriptPath ~ "': " ~ ex.msg;
        return false;
    }
}

private int localize(const CliOptions options)
{
    import bluelava.cooking.localization;
    import std.file : exists, readText;
    string root = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string error;
    if (!loadProjectConfig(root, config, error))
    {
        stderr.writeln(error);
        return 1;
    }
    try
    {
        string game = buildPath(resolveProjectPath(root, config.sourceRoot), "game");
        if (findPackageManifestFile(game) is null && findPackageManifestFile(root) !is null)
            game = root;
        if (options.command == CliCommand.validate && !exists(catalogPath(game))) return 0;
        UiCatalog catalog;
        if (options.command == CliCommand.importCatalog)
        {
            if (!options.catalogFile.length) throw new Exception("Specify --catalog FILE");
            catalog = UiCatalog(readText(options.catalogFile));
        }
        else catalog = readCatalog(game);
        if (options.command == CliCommand.extract) extractCatalog(game, catalog);
        else
        {
            auto issues = catalogProblems(game, catalog);
            bool failed;
            foreach (issue; issues)
            {
                import std.algorithm : endsWith;
                stderr.writeln(issue);
                if (options.command == CliCommand.validate || !issue.endsWith("missing translation"))
                    failed = true;
            }
            if (failed) return 1;
        }
        if (options.command != CliCommand.validate)
        {
            saveCatalog(game, catalog);
            writeln(catalogPath(game));
        }
        return 0;
    }
    catch (Exception ex)
    {
        stderr.writeln("Localization: ", ex.msg);
        return 1;
    }
}

private int runValidate(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    CookOptions cookOpts = buildCookOptions(options, locator);
    auto cooker = new ContentCooker();
    CookReport report = cooker.validateProject(projectRoot, cookOpts);
    printDiagnostics(report.diagnostics);
    if (!report.ok)
    {
        stderr.writeln("bluelavacli: validation failed for '", projectRoot, "'.");
        return 1;
    }
    size_t totalFiles = 0;
    foreach (ref pkg; report.packages)
    {
        totalFiles += pkg.cookedCount;
    }
    writeln("Validated project '", projectRoot, "': ", report.packages.length,
        " package(s), ", totalFiles, " file(s) checked.");
    return 0;
}

private int runCook(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err) ||
        !buildProjectScripts(projectRoot, config, options.devTrust, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    string explicitBuild = options.outputDir.length != 0 ? options.outputDir : options.buildDir;
    CookOptions cookOpts = buildCookOptions(options, locator, explicitBuild);
    auto cooker = new ContentCooker();
    CookReport report = cooker.cookProject(projectRoot, cookOpts);
    printDiagnostics(report.diagnostics);
    if (!report.ok)
    {
        stderr.writeln("bluelavacli: cooking failed for '", projectRoot, "'.");
        return 1;
    }
    foreach (ref pkg; report.packages)
    {
        if (pkg.reused)
        {
            writeln("  [reused] ", pkg.packageIdentifier, " -> ", pkg.databasePath);
        }
        else
        {
            writeln("  [cooked] ", pkg.packageIdentifier, " (cooked=", pkg.cookedCount,
                ", deleted=", pkg.deletedCount, ", unchanged=", pkg.unchangedCount,
                ") -> ", pkg.databasePath);
        }
    }
    writeln("Cooked ", report.packages.length, " package(s) into ", report.buildRoot);
    return 0;
}

private int runDevelopment(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err) ||
        (!options.noScriptBuild && !buildProjectScripts(projectRoot, config, options.devTrust, err)))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    bool useHeadless = options.headless || config.devHeadless;
    if (useHeadless && options.playerArgs.canFind("--designer-overlay"))
    {
        stderr.writeln("bluelavacli: ", overlayNeedsWindow, " The project runs headless (devHeadless in project.json).");
        return 1;
    }

    // When forcing a full recook or using expansion/mod DB name overrides, run ContentCooker
    // explicitly before handing off to the development Player (which reuses unchanged DBs and
    // attaches DevelopmentLiveUpdater for live session updates).
    string cookedRoot;
    if (options.multiplayer || options.force || options.expansionDatabaseNames.length != 0 || options.modDatabaseNames.length != 0)
    {
        CookOptions cookOpts = buildCookOptions(options, locator);
        auto cooker = new ContentCooker();
        CookReport cookRep = cooker.cookProject(projectRoot, cookOpts);
        cookedRoot = cookRep.buildRoot;
        printDiagnostics(cookRep.diagnostics);
        if (!cookRep.ok)
        {
            stderr.writeln("bluelavacli: cooking failed for '", projectRoot, "'.");
            return 1;
        }
    }

    string devPlayerExe;
    if (!locator.findPlayerExecutable(true, useHeadless, options.playerBinaryOverride, devPlayerExe, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    string[] scriptLanguages;
    string[] unselectedScripts;
    if (!options.playerArgs.canFind("--no-scripts") &&
        !ContentCooker.resolveScriptLanguages(projectRoot, config, scriptLanguages, unselectedScripts, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    foreach (script; unselectedScripts)
    {
        stderr.writeln("bluelavacli: warning: ", script);
    }
    if (!options.playerArgs.canFind("--no-scripts"))
    {
        foreach (problem; ContentCooker.scriptApiProblems(projectRoot, config))
        {
            stderr.writeln("bluelavacli: warning: ", problem);
        }
    }
    string[] languageRoots;
    version (linux)
    {
        foreach (language; scriptLanguages)
        {
            ScriptCompanions companions;
            if (!locator.findScriptCompanions(language, options.scriptSdks, companions, err))
            {
                stderr.writeln("bluelavacli: warning: ", err);
            }
            else if (!languageRoots.canFind(companions.root))
            {
                languageRoots ~= companions.root;
            }
        }
    }

    string[] cmd = [devPlayerExe, "--project", projectRoot];
    if (useHeadless)
    {
        cmd ~= "--headless";
    }
    if (options.buildDir.length != 0)
    {
        cmd ~= ["--build-dir", buildNormalizedPath(absolutePath(options.buildDir))];
    }
    if (options.gameDatabaseName.length != 0)
    {
        cmd ~= ["--game-db-name", options.gameDatabaseName];
    }

    if (options.resourcesDir.length != 0)
    {
        cmd ~= ["--resources", buildNormalizedPath(absolutePath(options.resourcesDir))];
    }
    else if (!useHeadless)
    {
        string foundRes;
        string resErr;
        if (locator.findBuiltinResourcesDir(null, foundRes, resErr))
        {
            cmd ~= ["--resources", foundRes];
        }
    }

    bool hasExplicitCapabilities = options.playerArgs.canFind("--capability");
    if (!hasExplicitCapabilities)
    {
        foreach (cap; config.devCapabilities)
        {
            cmd ~= ["--capability", cap];
        }
    }
    cmd ~= options.playerArgs;

    try
    {
        string[string] childEnvironment;
        // The development Player recooks on changes. Its own runfiles need
        // not include the shader tools shipped beside the CLI.
        string compiler, validator;
        locator.findShaderTools(compiler, validator);
        if (compiler.length) childEnvironment["GLSLC"] = compiler;
        if (validator.length) childEnvironment["SPIRV_VAL"] = validator;
        string backendDirectory = useHeadless ? null : locator.findAudioBackendDirectory();
        if (backendDirectory.length != 0)
        {
            string inherited = environment.get("LD_LIBRARY_PATH", "");
            childEnvironment["LD_LIBRARY_PATH"] = inherited.length == 0 ? backendDirectory :
                inherited ~ ":" ~ backendDirectory;
        }
        string[] workerPath;
        foreach (root; languageRoots)
        {
            workerPath ~= buildPath(root, "libexec");
        }
        if (workerPath.length != 0)
        {
            childEnvironment[scriptWorkerPathEnvironment] = workerPath.join(":");
        }
        if (options.multiplayer)
        {
            import bluelava.cli.multiplayer : runGroup;
            return runGroup(options, cmd, cookedRoot, childEnvironment);
        }
        auto pid = spawnProcess(cmd, childEnvironment);
        return wait(pid);
    }
    catch (Exception ex)
    {
        stderr.writeln("bluelavacli: failed to launch development Player '", devPlayerExe, "': ", ex.msg);
        return 1;
    }
}

/// Finds the script languages to bundle. False, after printing why, when a script uses one the project does not allow.
private bool resolveSelectedLanguages(string projectRoot, const ProjectConfig config, out string[] languages)
{
    string[] unselected;
    string err;
    if (!ContentCooker.resolveScriptLanguages(projectRoot, config, languages, unselected, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return false;
    }
    foreach (script; unselected)
    {
        stderr.writeln("bluelavacli: error: ", script);
    }
    return unselected.length == 0;
}

private int runBuild(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    string prodPlayerExe;
    if (!locator.findPlayerExecutable(false, options.headless, options.playerBinaryOverride, prodPlayerExe, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    if (options.playerBinaryOverride.length == 0 && baseName(prodPlayerExe).indexOf("-dev") >= 0)
    {
        stderr.writeln("bluelavacli: refusing to package development Player executable '",
            prodPlayerExe, "' into a production bundle.");
        return 1;
    }

    // Report a refused language before the script build, which can also need permission. The build can add scripts,
    // so the languages are resolved again after it.
    string[] authoredLanguages;
    if (!resolveSelectedLanguages(projectRoot, config, authoredLanguages))
    {
        return 1;
    }
    if (!buildProjectScripts(projectRoot, config, options.devTrust, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    CookOptions cookOpts = buildCookOptions(options, locator);
    auto cooker = new ContentCooker();
    CookReport cookRep = cooker.cookProject(projectRoot, cookOpts);
    printDiagnostics(cookRep.diagnostics);
    if (!cookRep.ok)
    {
        stderr.writeln("bluelavacli: build failed during cooking for '", projectRoot, "'.");
        return 1;
    }

    string gameId = config.projectIdentifier;
    string gameTitle = config.displayName;
    string gameIcon;
    string gameLicense = "Unspecified";
    string sourceRoot = resolveProjectPath(projectRoot, config.sourceRoot);
    string gameManPath = findPackageManifestFile(buildPath(sourceRoot, "game"));
    if (gameManPath !is null && exists(gameManPath) && isFile(gameManPath))
    {
        GameManifest man;
        string manErr;
        if (parseManifestJson(readText(gameManPath), man, manErr))
        {
            if (man.identifier.length != 0) gameId = man.identifier;
            if (man.license.length != 0) gameLicense = man.license;
            if (man.title.length != 0)
            {
                gameTitle = man.title;
            }
            gameIcon = man.icon;
        }
    }

    string builtinResDir;
    string resErr;
    bool hasBuiltinRes = false;
    if (!options.headless || options.resourcesDir.length != 0)
    {
        hasBuiltinRes = locator.findBuiltinResourcesDir(options.resourcesDir, builtinResDir, resErr);
        if (resErr.length != 0)
        {
            stderr.writeln("bluelavacli: ", resErr);
            return 1;
        }
        if (!hasBuiltinRes && !options.headless)
        {
            stderr.writeln("bluelavacli: unable to locate Blue Lava built-in resources for windowed bundle. ",
                "Pass --resources PATH or use --headless.");
            return 1;
        }
    }

    string[] scriptLanguages;
    if (!resolveSelectedLanguages(projectRoot, config, scriptLanguages))
    {
        return 1;
    }
    foreach (problem; ContentCooker.scriptApiProblems(projectRoot, config))
    {
        stderr.writeln("bluelavacli: warning: ", problem);
    }
    foreach (language; options.scriptRuntimes.keys)
    {
        if (!scriptLanguages.canFind(language))
        {
            stderr.writeln("bluelavacli: --script-runtime ", language, " was given, but the project does not use ",
                language, ".");
            return 1;
        }
    }

    BundleAssetEntry[] runtimeLibs;
    BundleAssetEntry[] workers;
    BundleAssetEntry[] licenseFiles;
    string notices;
    if (!locator.collectRuntimeBundleAssets(prodPlayerExe, projectRoot, hasBuiltinRes ? builtinResDir : null,
        gameId, gameLicense, scriptLanguages, options.scriptSdks,
        runtimeLibs, workers, licenseFiles, notices, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    BundleAssetEntry[] visualCRuntime;
    version (Windows)
    {
        string[] missingRuntime;
        if (!collectVisualCRuntime([prodPlayerExe] ~ runtimeLibs.map!(entry => entry.sourcePath).array,
            findVisualCRedist(), visualCRuntime, missingRuntime, err))
        {
            stderr.writeln("bluelavacli: ", err);
            return 1;
        }
        if (visualCRuntime.length != 0)
        {
            notices ~= "\nMicrosoft Visual C++ Runtime (" ~ visualCRuntime.map!(entry => entry.relativeDestination)
                .join(", ") ~ "): Copyright (c) Microsoft Corporation. Distributed unmodified under the Microsoft " ~
                "Visual Studio license terms.\n";
        }
        if (missingRuntime.length != 0)
        {
            stderr.writeln("bluelavacli: warning: the bundle does not include ", missingRuntime.join(", "),
                ". Install Visual Studio 2026 or its C++ Build Tools and build again, or have players install ",
                "https://aka.ms/vc14/vc_redist.x64.exe");
        }
    }

    BundleAssetEntry[] scriptRuntimeFiles;
    foreach (language, home; options.scriptRuntimes)
    {
        if (!collectScriptRuntime(language, home, workers, scriptRuntimeFiles, notices, err))
        {
            stderr.writeln("bluelavacli: ", err);
            return 1;
        }
    }

    string bundleOutputDir = options.outputDir.length != 0
        ? buildNormalizedPath(absolutePath(options.outputDir))
        : resolveProjectPath(projectRoot, config.bundleRoot);
    string exeName = options.executableName.length != 0
        ? options.executableName
        : (config.executableName.length != 0 ? config.executableName : gameId);

    BundleAssemblyOptions bundleOpts;
    bundleOpts.bundleOutputDir = bundleOutputDir;
    bundleOpts.playerExecutablePath = prodPlayerExe;
    bundleOpts.gameIdentifier = gameId;
    bundleOpts.gameTitle = gameTitle.length != 0 ? gameTitle : gameId;
    bundleOpts.gameIcon = gameIcon;
    bundleOpts.headless = options.headless;
    if (options.includeReadme.get(config.includeReadme))
    {
        string readme = buildPath(projectRoot, "README.md");
        if (exists(readme) && isFile(readme) && !isSymlink(readme))
        {
            bundleOpts.readmePath = readme;
        }
    }
    bundleOpts.executableName = exeName;
    bundleOpts.builtinResourcesDir = hasBuiltinRes ? builtinResDir : null;
    bundleOpts.runtimeLibraries = runtimeLibs;
    bundleOpts.programLibraries = visualCRuntime;
    bundleOpts.workerExecutables = workers ~ scriptRuntimeFiles;
    bundleOpts.licenseFiles = licenseFiles;
    bundleOpts.generatedNoticeText = notices;

    if (options.selectedContent.length)
    {
        import std.algorithm.iteration : filter;
        cookRep.packages = cookRep.packages.filter!(p =>
            options.selectedContent.canFind(p.packageIdentifier)).array;
    }
    if (!ContentCooker.assembleBundle(cookRep, bundleOpts, err))
    {
        stderr.writeln("bluelavacli: bundle assembly failed: ", err);
        return 1;
    }

    writeln("Built redistributable bundle at ", bundleOutputDir);
    version (Windows)
    {
        if (!exeName.toLower.endsWith(".exe"))
        {
            exeName ~= ".exe";
        }
    }
    writeln("  Executable: ", buildPath(bundleOutputDir, exeName),
        options.headless ? " (headless)" : " (windowed)");
    writeln("  Packages:   ", cookRep.packages.length);
    writeln("  Libraries:  ", runtimeLibs.length + visualCRuntime.length, " shared library file(s), ",
        workers.length, " sandbox worker(s)");
    if (scriptLanguages.length != 0)
    {
        writeln("  Languages:  ", scriptLanguages.join(", "));
    }
    foreach (language; scriptLanguages)
    {
        if (language == "java" || language == "python")
        {
            writeln("  Runtime:    ", language, (language in options.scriptRuntimes) !is null
                ? " runtime included"
                : " runtime not included. Players need " ~ scriptRuntimeRequirement(language, workers) ~
                    ", or rebuild with --script-runtime " ~ language ~ "=PATH.");
        }
    }
    writeln("  Licenses:   ", licenseFiles.length + 1, " notice file(s)");
    return 0;
}

/// Explains why a bundle no longer matches the project or the installed Player, or returns null.
string outdatedBundleReason(string bundle, string sourceRoot, string player)
{
    // Written last by every build, and left alone when the developer signs the executable.
    SysTime built = timeLastModified(buildPath(bundle, "licenses", "THIRD-PARTY-NOTICES.txt"), SysTime.min);
    foreach (packages; ["game", "expansion", "mod"])
    {
        string folder = buildPath(sourceRoot, packages);
        if (!exists(folder))
        {
            continue;
        }
        foreach (entry; dirEntries(folder, SpanMode.depth))
        {
            if (!entry.isSymlink && entry.isFile && entry.timeLastModified > built)
            {
                return "'" ~ relativePath(entry.name, sourceRoot) ~ "' changed after the game was built";
            }
        }
    }
    if (player.length != 0 && timeLastModified(player) > built)
    {
        return "Blue Lava was updated after the game was built";
    }
    return null;
}

private struct ExportJob
{
    CliOptions options;
    PackageProject project;
    PackageFormat[] formats;
    string destination;
}

private string outputKey(string path)
{
    auto key = buildNormalizedPath(absolutePath(path));
    version (Windows) return key.toLower;
    else return key;
}

private int exportPresets(CliOptions options, const CliRuntimeLocator locator, PackageProject project)
{
    import std.exception : enforce;
    ExportJob[] jobs;
    string[string] outputs;
    string current;
    try
    {
        enforce(!options.packageWithoutBuild, "Named exports require a rebuild for content isolation.");
        enforce(!options.allPresets || (!options.outputDir.length && !options.packageOutputDir.length &&
            !options.packageFormats.length), "Use per-preset paths and formats with --all-presets.");
        ProjectConfig config;
        SourcePackageLayout[] layouts;
        string error;
        if (!loadProjectConfig(project.projectRoot, config, error) ||
            !discoverSourcePackages(project.projectRoot, config, layouts, error))
            throw new Exception(error);
        GameManifest[] manifests;
        foreach (layout; layouts)
        {
            GameManifest manifest;
            if (!parseManifestJson(readText(layout.manifestPath), manifest, error))
                throw new Exception(layout.manifestPath ~ ": " ~ error);
            if (!manifest.identifier.length) manifest.identifier = layout.packageIdentifier;
            manifests ~= manifest;
        }
        auto names = options.allPresets ? project.presets.keys : [options.preset];
        foreach (name; names.sort)
        {
            current = name;
            enforce(name in project.presets, "Unknown export preset.");
            auto settings = project.presets[name];
            ExportJob job;
            job.project = project;
            job.project.settings = settings;
            job.options = options;
            job.options.headless |= settings.headless;
            job.options.force |= settings.force;
            if (options.includeReadme.isNull) job.options.includeReadme = settings.includeReadme;
            auto formats = options.packageFormats.length ? options.packageFormats : settings.formats;
            if (!formats.length && options.allPresets) continue;
            enforce(formats.length, "Choose a package format.");
            foreach (id; formats)
            {
                PackageFormatInfo info;
                enforce(findPackageFormat(id, info), "Unknown format " ~ id);
                if (info.platform != hostPackagePlatform() && !options.packageFormats.length) continue;
                auto problem = packageFormatUnavailable(info.format, options.toolPaths);
                if (!problem.length) problem = packageProblem(info.format, job.project);
                enforce(!problem.length, id ~ ": " ~ problem);
                if (!job.formats.canFind(info.format)) job.formats ~= info.format;
            }
            if (!job.formats.length && options.allPresets) continue;
            enforce(job.formats.length, "No formats for this host.");
            string player;
            if (!locator.findPlayerExecutable(false, job.options.headless, options.playerBinaryOverride,
                player, error)) throw new Exception(error);
            job.options.selectedContent = exportContent(settings, manifests);
            job.options.outputDir = options.outputDir.length ? absolutePath(options.outputDir) :
                project.bundleDirectory ~ "-" ~ name;
            job.project.bundleDirectory = job.options.outputDir;
            job.destination = options.packageOutputDir.length ? absolutePath(options.packageOutputDir) :
                resolveProjectPath(project.projectRoot, settings.outputDirectory.length ?
                    settings.outputDirectory : buildPath(defaultPackageDirectory, name));
            if (!isSafeCleanTarget(job.options.outputDir, project.projectRoot,
                resolveProjectPath(project.projectRoot, config.sourceRoot), error))
                throw new Exception(error);
            foreach (directory; [job.options.outputDir, job.destination])
                enforce(!exists(directory) || isDir(directory), "Output path is a file: " ~ directory);
            string[] paths = [job.options.outputDir];
            foreach (format; job.formats)
                paths ~= buildPath(job.destination, packageFileName(format, job.project));
            foreach (path; paths)
            {
                if (path != job.options.outputDir)
                    enforce(!exists(path) || !isDir(path), "Output collision with directory " ~ path);
                auto key = outputKey(path);
                foreach (existing, owner; outputs)
                    if (key == existing || key.startsWith(existing ~ dirSeparator) ||
                        existing.startsWith(key ~ dirSeparator))
                        throw new Exception("Output collision with " ~ owner ~ " at " ~ path);
                outputs[key] = name;
            }
            jobs ~= job;
        }
        enforce(jobs.length, "No compatible presets for this host.");
    }
    catch (Exception ex)
    {
        stderr.writeln("bluelavacli: export ", current, ": ", ex.msg);
        return 1;
    }
    foreach (ref job; jobs)
    {
        writeln("Exporting ", job.options.outputDir);
        if (runBuild(job.options, locator)) return 1;
        string error;
        if (!createPackages(job.project, job.formats, job.destination, options.toolPaths, error))
        {
            stderr.writeln("bluelavacli: ", error);
            return 1;
        }
    }
    return 0;
}

/// Builds the bundle unless told not to, then packages it. Problems with the choices are reported before the build.
private int runPackage(CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    PackageProject project;
    string err;
    if (!loadPackageProject(projectRoot, project, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    if (options.preset.length || options.allPresets)
        return exportPresets(options, locator, project);
    if (options.outputDir.length != 0)
    {
        project.bundleDirectory = buildNormalizedPath(absolutePath(options.outputDir));
    }
    PackageFormat[] formats;
    foreach (name; options.packageFormats.length != 0 ? options.packageFormats : project.settings.formats)
    {
        PackageFormatInfo info;
        if (!findPackageFormat(name, info))
        {
            stderr.writeln("bluelavacli: unknown package format '", name, "'. Run 'bluelavacli help package'.");
            return 1;
        }
        if (!formats.canFind(info.format))
        {
            formats ~= info.format;
        }
    }
    if (formats.length == 0)
    {
        stderr.writeln("bluelavacli: choose a package format with --format, or in Designer's Package dialog.");
        return 1;
    }
    bool ready = true;
    foreach (format; formats)
    {
        string problem = packageFormatUnavailable(format, options.toolPaths);
        if (problem.length == 0)
        {
            problem = packageProblem(format, project);
        }
        if (problem.length != 0)
        {
            stderr.writeln("bluelavacli: ", packageFormatInfo(format).label, ": ", problem);
            ready = false;
        }
    }
    if (!ready)
    {
        return 1;
    }
    if (!options.packageWithoutBuild)
    {
        int status = runBuild(options, locator);
        if (status != 0)
        {
            return status;
        }
    }
    else if (exists(project.bundleDirectory))
    {
        ProjectConfig config;
        if (!loadProjectConfig(projectRoot, config, err))
        {
            stderr.writeln("bluelavacli: ", err);
            return 1;
        }
        string player;
        string playerError;
        cast(void) locator.findPlayerExecutable(false, options.headless, options.playerBinaryOverride, player,
            playerError);
        string reason = outdatedBundleReason(project.bundleDirectory,
            resolveProjectPath(projectRoot, config.sourceRoot), player);
        if (reason.length != 0)
        {
            stderr.writeln("bluelavacli: the built game is out of date: ", reason, ". Package without --no-build, ",
                "or turn on Rebuild before packaging in Designer.");
            return 1;
        }
    }
    string saved = project.settings.outputDirectory;
    string outputDir = options.packageOutputDir.length != 0
        ? buildNormalizedPath(absolutePath(options.packageOutputDir))
        : resolveProjectPath(projectRoot, saved.length != 0 ? saved : defaultPackageDirectory);
    if (!createPackages(project, formats, outputDir, options.toolPaths, err))
    {
        stderr.writeln("bluelavacli: packaging failed: ", err);
        return 1;
    }
    return 0;
}

private int runClean(const CliOptions options)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    string sourceRoot = resolveProjectPath(projectRoot, config.sourceRoot);
    string[] targets;
    if (!options.cleanBundleOnly)
    {
        string buildTarget = options.buildDir.length != 0
            ? buildNormalizedPath(absolutePath(options.buildDir))
            : resolveProjectPath(projectRoot, config.buildRoot);
        targets ~= buildTarget;
    }
    if (!options.cleanBuildOnly)
    {
        string bundleTarget = options.outputDir.length != 0
            ? buildNormalizedPath(absolutePath(options.outputDir))
            : resolveProjectPath(projectRoot, config.bundleRoot);
        if (!targets.canFind(bundleTarget))
        {
            targets ~= bundleTarget;
        }
    }

    // Validate all targets before removing anything.
    foreach (target; targets)
    {
        string safetyErr;
        if (!isSafeCleanTarget(target, projectRoot, sourceRoot, safetyErr))
        {
            stderr.writeln("bluelavacli: ", safetyErr);
            return 1;
        }
    }

    size_t removedCount = 0;
    foreach (target; targets)
    {
        if (!exists(target))
        {
            continue;
        }
        if (!isDir(target))
        {
            stderr.writeln("bluelavacli: refusing to remove non-directory path '", target, "'.");
            return 1;
        }
        try
        {
            removeGeneratedDirectory(target);
            writeln("Removed ", target);
            ++removedCount;
        }
        catch (Exception ex)
        {
            stderr.writeln("bluelavacli: failed to remove '", target, "': ", ex.msg);
            return 1;
        }
    }

    if (removedCount == 0)
    {
        writeln("Nothing to clean for '", projectRoot, "'.");
    }
    return 0;
}

private int runReimport(const CliOptions options)
{
    string root = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string error;
    if (!loadProjectConfig(root, config, error))
    {
        stderr.writeln("bluelavacli: ", error);
        return 1;
    }
    try
    {
        string game = buildPath(resolveProjectPath(root, config.sourceRoot), "game");
        if (findPackageManifestFile(game) is null)
        {
            if (findPackageManifestFile(root) is null)
            {
                stderr.writeln("bluelavacli: no game manifest at ", game);
                return 1;
            }
            game = root;
        }
        auto model = ModelImport.forResource(game, options.modelResource);
        if (options.modelSource.length)
        {
            model.source = options.modelSource;
        }
        model.prepare();
        foreach (warning; model.warnings)
        {
            stderr.writeln("bluelavacli: warning: ", warning);
        }
        model.apply();
        writeln("Reimported ", model.resource(), " from ", model.source, " (",
            model.inventory.nodes.length, " nodes, ", model.inventory.meshes.length, " meshes, ",
            model.inventory.clips.length, " clips, ", model.dependencies.length, " dependencies).");
        return 0;
    }
    catch (Exception ex)
    {
        stderr.writeln("bluelavacli: reimport failed: ", ex.msg);
        return 1;
    }
}

int runCli(CliOptions options)
{
    if (options.showHelp || options.command == CliCommand.help)
    {
        return runHelp(options.helpTopic);
    }

    CliRuntimeLocator locator = CliRuntimeLocator.fromProcess();
    final switch (options.command)
    {
        case CliCommand.help:
            return runHelp(options.helpTopic);
        case CliCommand.version_:
            return runVersion();
        case CliCommand.new_:
            return runNew(options);
        case CliCommand.info:
            return runInfo(options, locator);
        case CliCommand.reimport:
            return runReimport(options);
        case CliCommand.extract:
        case CliCommand.importCatalog:
            return localize(options);
        case CliCommand.validate:
            if (localize(options)) return 1;
            return runValidate(options, locator);
        case CliCommand.cook:
            return runCook(options, locator);
        case CliCommand.run:
            import std.process : environment;
            if (options.locale.length) environment["BLUE_LAVA_LOCALE"] = options.locale;
            return runDevelopment(options, locator);
        case CliCommand.build:
            return runBuild(options, locator);
        case CliCommand.package_:
            return runPackage(options, locator);
        case CliCommand.clean:
            return runClean(options);
    }
}
