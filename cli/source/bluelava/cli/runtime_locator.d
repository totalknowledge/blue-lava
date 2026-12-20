// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.runtime_locator;

import bluelava.cooking.cooker : BundleAssetEntry;
import bluelava.core.builtin_resource : builtinResourceRootEnvironment;
import bluelava.core.module_descriptors : BlueLavaEngineVersion;
import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : appender, join, split;
import std.digest : LetterCase, toHexString;
import std.digest.sha : sha256Of;
import std.json : JSONValue, parseJSON;
import std.conv : to;
import std.file : dirEntries, exists, isDir, isFile, read, readText, SpanMode, thisExePath;
import std.path : dirSeparator, absolutePath, baseName, buildNormalizedPath, buildPath, dirName, relativePath;
import std.process : environment;
import std.string : fromStringz, strip, toStringz;
import core.stdc.stdlib : free;
version (Posix)
{
    import core.sys.posix.stdlib : realpath;
}

private ushort readU16LE(const(ubyte)[] data, size_t off)
{
    return cast(ushort) (data[off] | (cast(ushort) data[off + 1] << 8));
}

private uint readU32LE(const(ubyte)[] data, size_t off)
{
    return cast(uint) data[off] |
        (cast(uint) data[off + 1] << 8) |
        (cast(uint) data[off + 2] << 16) |
        (cast(uint) data[off + 3] << 24);
}

private ulong readU64LE(const(ubyte)[] data, size_t off)
{
    return cast(ulong) readU32LE(data, off) |
        (cast(ulong) readU32LE(data, off + 4) << 32);
}

/// Reads `DT_NEEDED` shared library sonames directly from a 64-bit little-endian ELF binary
/// without requiring external CLI tools such as `readelf` or `ldd`.
bool readElfNeededLibraries(string elfPath, out string[] needed, out string error)
{
    needed = null;
    ubyte[] bytes;
    try
    {
        bytes = cast(ubyte[]) read(elfPath);
    }
    catch (Exception ex)
    {
        error = "Unable to read ELF file '" ~ elfPath ~ "': " ~ ex.msg;
        return false;
    }

    if (bytes.length < 64 || bytes[0] != 0x7F || bytes[1] != 'E' ||
        bytes[2] != 'L' || bytes[3] != 'F')
    {
        error = "File '" ~ elfPath ~ "' is not a valid ELF binary";
        return false;
    }
    if (bytes[4] != 2 || bytes[5] != 1)
    {
        error = "Unsupported ELF format in '" ~ elfPath ~ "' (expected 64-bit little-endian)";
        return false;
    }

    ulong shoff = readU64LE(bytes, 40);
    ushort shentsize = readU16LE(bytes, 58);
    ushort shnum = readU16LE(bytes, 60);
    if (shoff == 0 || shentsize < 64 || shnum == 0)
    {
        error = null;
        return true;
    }

    enum uint shtDynamic = 6;
    enum ulong dtNull = 0;
    enum ulong dtNeeded = 1;

    for (size_t idx = 0; idx < shnum; ++idx)
    {
        size_t secPos = cast(size_t) (shoff + idx * shentsize);
        if (secPos + 64 > bytes.length)
        {
            break;
        }
        uint shType = readU32LE(bytes, secPos + 4);
        if (shType != shtDynamic)
        {
            continue;
        }
        ulong dynOff = readU64LE(bytes, secPos + 24);
        ulong dynSize = readU64LE(bytes, secPos + 32);
        uint strSecIdx = readU32LE(bytes, secPos + 40);
        if (strSecIdx >= shnum)
        {
            error = "Invalid dynamic string table index in '" ~ elfPath ~ "'";
            return false;
        }
        size_t strSecPos = cast(size_t) (shoff + strSecIdx * shentsize);
        if (strSecPos + 64 > bytes.length)
        {
            error = "Truncated section header table in '" ~ elfPath ~ "'";
            return false;
        }
        ulong strOff = readU64LE(bytes, strSecPos + 24);
        ulong strSize = readU64LE(bytes, strSecPos + 32);
        if (strOff + strSize > bytes.length || dynOff + dynSize > bytes.length)
        {
            error = "Truncated dynamic section in '" ~ elfPath ~ "'";
            return false;
        }

        for (size_t pos = cast(size_t) dynOff; pos + 16 <= cast(size_t) (dynOff + dynSize); pos += 16)
        {
            ulong tag = readU64LE(bytes, pos);
            ulong val = readU64LE(bytes, pos + 8);
            if (tag == dtNull)
            {
                break;
            }
            if (tag == dtNeeded && val < strSize)
            {
                size_t sStart = cast(size_t) (strOff + val);
                size_t sEnd = sStart;
                while (sEnd < cast(size_t) (strOff + strSize) && bytes[sEnd] != 0)
                {
                    ++sEnd;
                }
                string soname = (cast(const(char)[]) bytes[sStart .. sEnd]).idup;
                if (soname.length != 0 && !needed.canFind(soname))
                {
                    needed ~= soname;
                }
            }
        }
        break;
    }

    error = null;
    return true;
}

/// Locates Blue Lava Player executables, redistributable shared libraries, embed workers,
/// built-in resources, shader tools, and license notices from Bazel runfiles or installed layouts.
struct CliRuntimeLocator
{
    string executablePath;
    string[] runfilesRoots;

    static CliRuntimeLocator fromProcess()
    {
        CliRuntimeLocator loc;
        try
        {
            loc.executablePath = thisExePath();
        }
        catch (Exception)
        {
            loc.executablePath = null;
        }
        string envRunfiles = environment.get("RUNFILES_DIR", "");
        if (envRunfiles.length != 0 && exists(envRunfiles) && isDir(envRunfiles))
        {
            loc.runfilesRoots ~= envRunfiles;
        }
        if (loc.executablePath.length != 0)
        {
            string adjacent = loc.executablePath ~ ".runfiles";
            if (exists(adjacent) && isDir(adjacent) && !loc.runfilesRoots.canFind(adjacent))
            {
                loc.runfilesRoots ~= adjacent;
            }
        }
        return loc;
    }

    private string[] candidateMainRoots() const
    {
        string[] roots;
        foreach (rf; runfilesRoots)
        {
            string mainDir = buildPath(rf, "_main");
            if (exists(mainDir) && isDir(mainDir))
            {
                roots ~= mainDir;
            }
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            roots ~= exeDir;
            roots ~= buildNormalizedPath(exeDir, "..");
        }
        roots ~= ".";
        return roots;
    }

    private string[] candidateLibraryDirs() const
    {
        string[] dirs;
        void addIfDir(string p)
        {
            if (p.length != 0 && exists(p) && isDir(p) && !dirs.canFind(p))
            {
                dirs ~= p;
            }
        }

        foreach (rf; runfilesRoots)
        {
            addIfDir(buildPath(rf, "+sulfur_release_repository+sulfur_sdk", "lib"));
            addIfDir(buildPath(rf, "+local_repository+wardrobe_sdk", "lib"));
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            addIfDir(buildPath(exeDir, "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "external", "+sulfur_release_repository+sulfur_sdk", "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "external", "+local_repository+wardrobe_sdk", "lib"));
        }
        addIfDir(buildPath("external", "sulfur", "lib"));
        addIfDir(buildPath("external", "wardrobe", "lib"));
        return dirs;
    }

    package string findAudioBackendDirectory() const
    {
        foreach (dir; candidateLibraryDirs())
        {
            string backend = buildPath(dir, "libsulfur-audio-pipewire.so.0");
            if (exists(backend) && isFile(backend))
            {
                return absolutePath(dir);
            }
        }
        return null;
    }

    private string[] candidateWorkerDirs() const
    {
        string[] dirs;
        void addIfDir(string p)
        {
            if (p.length != 0 && exists(p) && isDir(p) && !dirs.canFind(p))
            {
                dirs ~= p;
            }
        }

        foreach (rf; runfilesRoots)
        {
            addIfDir(buildPath(rf, "+sulfur_release_repository+sulfur_sdk", "libexec"));
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            addIfDir(buildPath(exeDir, "libexec"));
            addIfDir(buildNormalizedPath(exeDir, "..", "libexec"));
        }
        addIfDir(buildPath("external", "sulfur", "libexec"));
        return dirs;
    }

    bool findPlayerExecutable(bool development, bool headless, string explicitOverride,
        out string path, out string error) const
    {
        path = null;
        if (explicitOverride.length != 0)
        {
            if (!exists(explicitOverride) || !isFile(explicitOverride))
            {
                error = "Specified Player executable does not exist: '" ~ explicitOverride ~ "'";
                return false;
            }
            path = absolutePath(explicitOverride);
            error = null;
            return true;
        }

        string binaryName = development
            ? (headless ? "bluelava-player-dev-headless" : "bluelava-player-dev")
            : (headless ? "bluelava-player-headless" : "bluelava-player");

        string[] candidates;
        foreach (rf; runfilesRoots)
        {
            candidates ~= buildPath(rf, "_main", "player", binaryName);
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            candidates ~= buildPath(exeDir, binaryName);
            candidates ~= buildNormalizedPath(exeDir, "..", "player", binaryName);
            candidates ~= buildNormalizedPath(exeDir, "..", "bin", binaryName);
        }
        candidates ~= buildPath("player", binaryName);
        candidates ~= buildPath("bazel-bin", "player", binaryName);

        foreach (cand; candidates)
        {
            if (exists(cand) && isFile(cand))
            {
                path = absolutePath(cand);
                error = null;
                return true;
            }
        }
        error = "Unable to locate Player executable '" ~ binaryName ~
            "'. Build it with Bazel or pass --player-binary PATH.";
        return false;
    }

    /// Locates `bluelava-admin` so a production bundle can ship it beside the Player.
    /// Returns false when it is not installed; packaging continues without it.
    bool findAdminExecutable(out string path) const
    {
        path = null;
        string[] candidates;
        foreach (rf; runfilesRoots)
        {
            candidates ~= buildPath(rf, "_main", "admin", "bluelava-admin");
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            candidates ~= buildPath(exeDir, "bluelava-admin");
            candidates ~= buildNormalizedPath(exeDir, "..", "admin", "bluelava-admin");
            candidates ~= buildNormalizedPath(exeDir, "..", "bin", "bluelava-admin");
        }
        candidates ~= buildPath("admin", "bluelava-admin");
        candidates ~= buildPath("bazel-bin", "admin", "bluelava-admin");
        foreach (cand; candidates)
        {
            if (exists(cand) && isFile(cand))
            {
                path = absolutePath(cand);
                return true;
            }
        }
        return false;
    }

    bool findBuiltinResourcesDir(string explicitOverride, out string path, out string error) const
    {
        path = null;
        if (explicitOverride.length != 0)
        {
            if (!exists(explicitOverride) || !isDir(explicitOverride))
            {
                error = "Specified built-in resources directory does not exist: '" ~ explicitOverride ~ "'";
                return false;
            }
            path = absolutePath(explicitOverride);
            error = null;
            return true;
        }

        string envRoot = environment.get(builtinResourceRootEnvironment, "");
        if (envRoot.length != 0 && exists(envRoot) && isDir(envRoot))
        {
            path = absolutePath(envRoot);
            error = null;
            return true;
        }

        foreach (rf; runfilesRoots)
        {
            string cand = buildPath(rf, "_main", "resources");
            if (exists(cand) && isDir(cand))
            {
                path = absolutePath(cand);
                error = null;
                return true;
            }
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            foreach (cand; [
                buildPath(exeDir, "resources"),
                buildNormalizedPath(exeDir, "..", "share", "bluelava", "resources"),
                buildNormalizedPath(exeDir, "..", "resources"),
            ])
            {
                if (exists(cand) && isDir(cand))
                {
                    path = absolutePath(cand);
                    error = null;
                    return true;
                }
            }
        }
        if (exists("resources") && isDir("resources"))
        {
            path = absolutePath("resources");
            error = null;
            return true;
        }
        error = null;
        return false;
    }

    void findShaderTools(out string glslcPath, out string spirvValPath) const
    {
        string findOne(string toolName, string envName)
        {
            string envVal = environment.get(envName, "");
            if (envVal.length != 0 && exists(envVal) && isFile(envVal))
            {
                return absolutePath(envVal);
            }
            version (Windows)
            {
                toolName ~= ".exe";
                string sdk = environment.get("VULKAN_SDK", "");
                if (sdk.length != 0)
                {
                    string installed = buildPath(sdk, "Bin", toolName);
                    if (exists(installed) && isFile(installed))
                    {
                        return absolutePath(installed);
                    }
                }
                enum toolRepository = "+windows_shader_tools+windows_shader_tools";
            }
            else
            {
                enum toolRepository = "+http_archive+vulkan_sdk_tools";
            }
            foreach (rf; runfilesRoots)
            {
                string cand = buildPath(rf, toolRepository, "bin", toolName);
                if (exists(cand) && isFile(cand))
                {
                    return absolutePath(cand);
                }
            }
            if (executablePath.length != 0)
            {
                string cand = buildPath(dirName(executablePath), toolName);
                if (exists(cand) && isFile(cand))
                {
                    return absolutePath(cand);
                }
            }
            return null;
        }

        glslcPath = findOne("glslc", "GLSLC");
        spirvValPath = findOne("spirv-val", "SPIRV_VAL");
    }

    private string resolveSharedLibrary(string soname, const string[] libDirs) const
    {
        foreach (dir; libDirs)
        {
            string cand = buildPath(dir, soname);
            if (exists(cand) && isFile(cand))
            {
                return cand;
            }
        }
        return null;
    }

    private static bool isBundledRuntimeLibrary(string soname)
    {
        return soname.startsWith("libsulfur-") || soname.startsWith("libwardrobe-");
    }

    /// Collects the exact redistributable shared library closure, required embed workers,
    /// and applicable MIT/third-party license notices for a production Player binary.
    bool collectRuntimeBundleAssets(string playerExePath, string projectRoot, string builtinResources,
        string gameIdentifier, string gameLicense,
        out BundleAssetEntry[] libraries, out BundleAssetEntry[] workers,
        out BundleAssetEntry[] licenseFiles,
        out string generatedNotices, out string error) const
    {
        libraries = null;
        workers = null;
        licenseFiles = null;

        string[] libDirs = candidateLibraryDirs();
        string[] initialNeeded;
        if (!readElfNeededLibraries(playerExePath, initialNeeded, error))
        {
            return false;
        }

        string[] queue;
        bool[string] visited;
        foreach (soname; initialNeeded)
        {
            if (isBundledRuntimeLibrary(soname) && (soname in visited) is null)
            {
                visited[soname] = true;
                queue ~= soname;
            }
        }

        string[string] resolvedLibs;
        while (queue.length > 0)
        {
            string soname = queue[0];
            queue = queue[1 .. $];

            string libPath = resolveSharedLibrary(soname, libDirs);
            if (libPath is null)
            {
                error = "Required redistributable runtime library '" ~ soname ~
                    "' was not found in SDK or runfiles library directories.";
                return false;
            }
            resolvedLibs[soname] = libPath;

            string[] deps;
            string depErr;
            if (readElfNeededLibraries(libPath, deps, depErr))
            {
                foreach (dep; deps)
                {
                    if (isBundledRuntimeLibrary(dep) && (dep in visited) is null)
                    {
                        visited[dep] = true;
                        queue ~= dep;
                    }
                }
            }
        }

        // Dynamically loaded Sulfur audio backend when Sulfur Audio is bundled.
        if (("libsulfur-audio.so.0" in resolvedLibs) !is null &&
            ("libsulfur-audio-pipewire.so.0" in resolvedLibs) is null)
        {
            string pipewireLib = resolveSharedLibrary("libsulfur-audio-pipewire.so.0", libDirs);
            if (pipewireLib !is null)
            {
                resolvedLibs["libsulfur-audio-pipewire.so.0"] = pipewireLib;
            }
        }

        string[] sortedSonames = resolvedLibs.keys;
        sortedSonames.sort();
        foreach (soname; sortedSonames)
        {
            libraries ~= BundleAssetEntry(resolvedLibs[soname], soname, false);
        }

        // Collect required Sulfur embed sandbox workers for linked language adapters.
        string[] workerDirs = candidateWorkerDirs();
        void maybeAddWorker(string libKey, string workerName)
        {
            if ((libKey in resolvedLibs) is null)
            {
                return;
            }
            foreach (dir; workerDirs)
            {
                string cand = buildPath(dir, workerName);
                if (exists(cand) && isFile(cand))
                {
                    workers ~= BundleAssetEntry(cand, workerName, true);
                    return;
                }
            }
        }
        maybeAddWorker("libsulfur-embed-javascript.so.0", "sulfur-embed-javascript-worker");
        maybeAddWorker("libsulfur-embed-webassembly.so.0", "sulfur-embed-webassembly-worker");

        // Collect Blue Lava MIT runtime license notices (never GPL development-tool license).
        bool foundMit = false;
        foreach (root; candidateMainRoots())
        {
            string mitPath = buildPath(root, "LICENSES", "MIT.txt");
            if (exists(mitPath) && isFile(mitPath))
            {
                licenseFiles ~= BundleAssetEntry(mitPath, "BLUE-LAVA-MIT.txt", false);
                foundMit = true;
                break;
            }
        }

        // Include project-level license or notice files when present.
        if (projectRoot.length != 0)
        {
            foreach (name; ["LICENSE", "LICENSE.txt", "LICENSE.md", "NOTICE", "NOTICE.txt"])
            {
                string cand = buildPath(projectRoot, name);
                if (exists(cand) && isFile(cand))
                {
                    licenseFiles ~= BundleAssetEntry(cand, "PROJECT-" ~ name, false);
                }
            }
        }

        string verStr = BlueLavaEngineVersion.major.to!string ~ "." ~
            BlueLavaEngineVersion.minor.to!string ~ "." ~
            BlueLavaEngineVersion.patch.to!string;
        generatedNotices =
            "Third-party notices\n===================\n\n" ~
            "Game Identifier: " ~ gameIdentifier ~ "\n" ~
            "Game Declared License: " ~ (gameLicense.length != 0 ? gameLicense : "Unspecified") ~ "\n" ~
            "Blue Lava Engine Runtime: " ~ verStr ~ " (MIT License, Copyright (c) 2026 Bryan Patrick Coleman)\n";

        if (!foundMit)
        {
            error = "The Blue Lava MIT runtime license could not be located.";
            return false;
        }

        try
        {
            RuntimeNotices notices;
            foreach (entry; libraries ~ workers)
            {
                string artifactDir = dirName(entry.sourcePath);
                string manifest = buildPath(dirName(artifactDir), redistributionNoticeManifest);
                string path = buildPath(baseName(artifactDir), baseName(entry.sourcePath));
                if (!exists(manifest))
                {
                    error = "Missing redistribution notices for '" ~ entry.sourcePath ~ "'. " ~
                        "Acquire a current SDK containing " ~ redistributionNoticeManifest ~ ".";
                    return false;
                }
                if (!notices.addArtifact(manifest, path, entry.sourcePath, error))
                {
                    return false;
                }
            }
            string playerManifest = playerExePath ~ ".notices.json";
            if (exists(playerManifest) &&
                !notices.addArtifact(playerManifest, baseName(playerExePath), playerExePath, error))
            {
                return false;
            }
            if (builtinResources.length != 0)
            {
                string resourceManifest = builtinResources ~ ".notices.json";
                if (exists(resourceManifest))
                {
                    foreach (entry; dirEntries(builtinResources, SpanMode.depth))
                    {
                        if (entry.isFile &&
                            !notices.addArtifact(resourceManifest, relativePath(entry.name, dirName(builtinResources)),
                                entry.name, error))
                        {
                            return false;
                        }
                    }
                }
            }
            return notices.finish(licenseFiles, generatedNotices, error);
        }
        catch (Exception exception)
        {
            error = "Unable to collect redistribution notices: " ~ exception.msg;
            return false;
        }
    }
}

private enum redistributionNoticeManifest = "redistribution-notices.json";

package struct RuntimeNotices
{
    private struct Section
    {
        string[] components;
        string text;
        BundleAssetEntry separate;
    }

    private JSONValue[string] inventories;
    private bool[string] seenRecords;
    private size_t[string] sectionByText;
    private size_t[string] sectionByFilename;
    private Section[] sections;

    bool addArtifact(string manifest, string artifact, string source, out string error)
    {
        string canonicalManifest = canonicalNoticePath(manifest);
        if ((canonicalManifest in inventories) is null)
        {
            auto document = parseJSON(readText(canonicalManifest));
            if (document["format"].integer != 1)
            {
                error = "Unsupported redistribution notice format in '" ~ manifest ~ "'.";
                return false;
            }
            inventories[canonicalManifest] = document["artifacts"];
        }
        auto inventory = inventories[canonicalManifest].object;
        auto entry = artifact in inventory;
        if (entry is null)
        {
            error = "No redistribution notice entry for '" ~ artifact ~ "' in '" ~ manifest ~ "'.";
            return false;
        }
        if ((*entry)["sha256"].str != sha256Of(cast(ubyte[]) read(source)).toHexString!(LetterCase.lower))
        {
            error = "Redistribution notices for '" ~ artifact ~ "' do not match the file being bundled.";
            return false;
        }
        string root = dirName(canonicalManifest);
        foreach (record; (*entry)["notices"].array)
        {
            string component = record["component"].str;
            string relative = record["path"].str;
            auto parts = relative.split("/");
            if (component.strip.length == 0 || parts.canFind("") || parts.canFind(".") ||
                parts.canFind("..") || relative.canFind('\\') || relative.canFind('\0'))
            {
                error = "Invalid redistribution notice entry in '" ~ manifest ~ "'.";
                return false;
            }
            string path = canonicalNoticePath(buildPath(root, relative));
            if (!path.startsWith(root ~ dirSeparator))
            {
                error = "Redistribution notice '" ~ relative ~ "' resolves outside its SDK or content directory.";
                return false;
            }

            string filename;
            if (auto destination = "separate" in record.object)
            {
                filename = destination.str;
                if (filename.length == 0 || filename == "." || filename == ".." ||
                    filename.canFind('/') || filename.canFind('\\') || filename.canFind('\0') ||
                    filename == "THIRD-PARTY-NOTICES.txt")
                {
                    error = "Invalid standalone notice filename in '" ~ manifest ~ "'.";
                    return false;
                }
            }
            string recordId = path ~ "\0" ~ component ~ "\0" ~ filename;
            if (recordId in seenRecords)
            {
                continue;
            }
            seenRecords[recordId] = true;

            size_t index = sections.length;
            if (filename.length != 0)
            {
                if (auto previous = filename in sectionByFilename)
                {
                    index = *previous;
                    if (read(sections[index].separate.sourcePath) != read(path))
                    {
                        error = "Conflicting standalone redistribution notices named '" ~ filename ~ "'.";
                        return false;
                    }
                }
                else
                {
                    sectionByFilename[filename] = index;
                    sections ~= Section(null, null, BundleAssetEntry(path, filename));
                }
            }
            else
            {
                string text = readText(path);
                if (text.strip.length == 0)
                {
                    error = "Empty redistribution notice '" ~ relative ~ "'.";
                    return false;
                }
                if (auto previous = text in sectionByText)
                {
                    index = *previous;
                }
                else
                {
                    sectionByText[text] = index;
                    sections ~= Section(null, text);
                }
            }
            if (!sections[index].components.canFind(component))
            {
                sections[index].components ~= component;
            }
        }
        return true;
    }

    bool finish(ref BundleAssetEntry[] files, ref string text, out string error)
    {
        auto output = appender!string();
        output.put(text);
        foreach (ref section; sections)
        {
            output.put("\n--- ");
            section.components.sort();
            output.put(section.components.join(", "));
            output.put(" ---\n\n");
            string filename = section.separate.relativeDestination;
            if (filename.length != 0)
            {
                foreach (ref existing; files)
                {
                    if (existing.relativeDestination == filename)
                    {
                        error = "Standalone redistribution notice conflicts with '" ~ filename ~ "'.";
                        return false;
                    }
                }
                files ~= section.separate;
                output.put("See " ~ filename ~ ".\n");
            }
            else
            {
                output.put(section.text);
                if (section.text[$ - 1] != '\n')
                {
                    output.put("\n");
                }
            }
        }
        text = output.data;
        return true;
    }
}

private string canonicalNoticePath(string path)
{
    version (Windows)
    {
        import core.sys.windows.windows : CreateFileW, CloseHandle, INVALID_HANDLE_VALUE,
            FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_SHARE_DELETE, OPEN_EXISTING,
            GetFinalPathNameByHandleW;
        import std.utf : toUTF16z, toUTF8;

        auto file = CreateFileW(path.toUTF16z, 0, FILE_SHARE_READ | FILE_SHARE_WRITE |
            FILE_SHARE_DELETE, null, OPEN_EXISTING, 0, null);
        if (file == INVALID_HANDLE_VALUE)
        {
            throw new Exception("Unable to open notice file '" ~ path ~ "'.");
        }
        scope (exit) CloseHandle(file);
        auto size = GetFinalPathNameByHandleW(file, null, 0, 0);
        if (size == 0)
        {
            throw new Exception("Unable to resolve notice file '" ~ path ~ "'.");
        }
        auto buffer = new wchar[size];
        auto count = GetFinalPathNameByHandleW(file, buffer.ptr, size, 0);
        if (count == 0 || count >= size)
        {
            throw new Exception("Unable to resolve notice file '" ~ path ~ "'.");
        }
        return buffer[0 .. count].toUTF8;
    }
    else
    {
        auto resolved = realpath(path.toStringz, null);
        if (resolved is null)
        {
            throw new Exception("Unable to resolve notice file '" ~ path ~ "'.");
        }
        scope (exit) free(resolved);
        return resolved.fromStringz.idup;
    }
}
