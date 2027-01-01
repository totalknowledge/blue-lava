// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.runtime_locator;

import bluelava.cooking.cooker : BundleAssetEntry;
import bluelava.core.builtin_resource : builtinResourceRootEnvironment;
import bluelava.core.module_descriptors : BlueLavaEngineVersion;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : appender, join, split;
import std.digest : LetterCase, toHexString;
import std.digest.sha : sha256Of;
import std.json : JSONValue, parseJSON;
import std.conv : to;
import std.file : dirEntries, exists, isDir, isFile, read, readText, SpanMode, thisExePath;
import std.path : dirSeparator, absolutePath, baseName, buildNormalizedPath, buildPath, dirName, relativePath;
import std.process : environment;
import std.string : fromStringz, indexOf, lineSplitter, replace, strip, toLower, toStringz;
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

private bool readAsciiZ(const(ubyte)[] bytes, size_t start, out string text)
{
    if (start >= bytes.length)
    {
        return false;
    }
    size_t end = start;
    while (end < bytes.length && bytes[end] != 0)
    {
        ++end;
    }
    if (end >= bytes.length)
    {
        return false;
    }
    text = (cast(const(char)[]) bytes[start .. end]).idup;
    return text.length != 0;
}

/// Reads imported DLL names from a PE32 or PE32+ image.
bool readPeImportedLibraries(string pePath, out string[] needed, out string error)
{
    needed = null;
    ubyte[] bytes;
    try
    {
        bytes = cast(ubyte[]) read(pePath);
    }
    catch (Exception ex)
    {
        error = "Unable to read PE file '" ~ pePath ~ "': " ~ ex.msg;
        return false;
    }

    if (bytes.length < 64 || bytes[0] != 'M' || bytes[1] != 'Z')
    {
        error = "File '" ~ pePath ~ "' is not a valid PE binary";
        return false;
    }
    uint peOffset = readU32LE(bytes, 0x3C);
    if (peOffset + 24 > bytes.length || bytes[peOffset] != 'P' || bytes[peOffset + 1] != 'E' ||
        bytes[peOffset + 2] != 0 || bytes[peOffset + 3] != 0)
    {
        error = "File '" ~ pePath ~ "' is not a valid PE binary";
        return false;
    }

    ushort sectionCount = readU16LE(bytes, peOffset + 6);
    ushort optionalSize = readU16LE(bytes, peOffset + 20);
    size_t optionalOffset = peOffset + 24;
    if (optionalOffset + optionalSize > bytes.length || optionalSize < 2)
    {
        error = "Truncated PE optional header in '" ~ pePath ~ "'";
        return false;
    }
    ushort magic = readU16LE(bytes, optionalOffset);
    size_t directoryOffset;
    if (magic == 0x20B)
    {
        directoryOffset = 112;
    }
    else if (magic == 0x10B)
    {
        directoryOffset = 96;
    }
    else
    {
        error = "Unsupported PE format in '" ~ pePath ~ "'";
        return false;
    }
    if (directoryOffset + 16 > optionalSize)
    {
        error = "PE image '" ~ pePath ~ "' has no import directory";
        return false;
    }
    uint importRva = readU32LE(bytes, optionalOffset + directoryOffset + 8);
    uint importSize = readU32LE(bytes, optionalOffset + directoryOffset + 12);
    if (importRva == 0 || importSize < 20)
    {
        error = null;
        return true;
    }

    size_t sectionOffset = optionalOffset + optionalSize;
    if (sectionOffset + cast(size_t) sectionCount * 40 > bytes.length)
    {
        error = "Truncated PE section table in '" ~ pePath ~ "'";
        return false;
    }

    size_t rvaToOffset(uint rva, out bool found)
    {
        found = false;
        for (ushort index = 0; index < sectionCount; ++index)
        {
            size_t section = sectionOffset + cast(size_t) index * 40;
            uint virtualSize = readU32LE(bytes, section + 8);
            uint virtualAddress = readU32LE(bytes, section + 12);
            uint rawSize = readU32LE(bytes, section + 16);
            uint rawPointer = readU32LE(bytes, section + 20);
            uint span = virtualSize > rawSize ? virtualSize : rawSize;
            if (rva >= virtualAddress && rva - virtualAddress < span)
            {
                size_t offset = cast(size_t) rawPointer + (rva - virtualAddress);
                if (offset < bytes.length)
                {
                    found = true;
                    return offset;
                }
            }
        }
        return 0;
    }

    bool mapped;
    size_t importOffset = rvaToOffset(importRva, mapped);
    if (!mapped)
    {
        error = "PE import directory in '" ~ pePath ~ "' is outside the image";
        return false;
    }

    for (size_t descriptor = importOffset; descriptor + 20 <= bytes.length; descriptor += 20)
    {
        uint nameRva = readU32LE(bytes, descriptor + 12);
        uint firstThunk = readU32LE(bytes, descriptor + 16);
        if (nameRva == 0 && firstThunk == 0 && readU32LE(bytes, descriptor) == 0)
        {
            break;
        }
        if (nameRva == 0)
        {
            continue;
        }
        bool nameMapped;
        size_t nameOffset = rvaToOffset(nameRva, nameMapped);
        string dllName;
        if (!nameMapped || !readAsciiZ(bytes, nameOffset, dllName))
        {
            error = "Truncated PE import name in '" ~ pePath ~ "'";
            return false;
        }
        if (!needed.canFind(dllName))
        {
            needed ~= dllName;
        }
    }

    error = null;
    return true;
}

bool readNeededLibraries(string binaryPath, out string[] needed, out string error)
{
    version (Windows)
    {
        return readPeImportedLibraries(binaryPath, needed, error);
    }
    else
    {
        return readElfNeededLibraries(binaryPath, needed, error);
    }
}

/// Collects the Visual C++ runtime DLLs that the given PE files import, directly or through each other,
/// from a Visual Studio redistributable folder. DLLs that the folder does not have go to `missing`.
bool collectVisualCRuntime(const string[] binaries, string redistDir, out BundleAssetEntry[] libraries,
    out string[] missing, out string error)
{
    string[string] available;
    if (redistDir.length != 0)
    {
        foreach (entry; dirEntries(redistDir, "*.dll", SpanMode.shallow))
        {
            available[baseName(entry.name).toLower] = entry.name;
        }
    }

    bool[string] visited;
    string[] queue = binaries.dup;
    while (queue.length != 0)
    {
        string[] imports;
        if (!readPeImportedLibraries(queue[0], imports, error))
        {
            return false;
        }
        queue = queue[1 .. $];
        foreach (name; imports)
        {
            string key = name.toLower;
            if (key in visited || !["vcruntime140", "msvcp140", "concrt140"].canFind!(p => key.startsWith(p)))
            {
                continue;
            }
            visited[key] = true;
            if (auto path = key in available)
            {
                libraries ~= BundleAssetEntry(*path, name);
                queue ~= *path;
            }
            else
            {
                missing ~= name;
            }
        }
    }
    return true;
}

/// Picks the newest x64 runtime folder from `vswhere -find` output. The Sulfur SDK needs Visual Studio 2026,
/// and a game loads an older DLL beside it even when Windows has a newer one, so older runtimes are skipped.
string newestVisualCRedist(string vswhereOutput)
{
    int[] newest = [14, 50];
    string found;
    foreach (line; vswhereOutput.replace("\\", "/").lineSplitter)
    {
        // .../VC/Redist/MSVC/<version>/x64/Microsoft.VC145.CRT/vcruntime140.dll
        string folder = dirName(line.strip);
        int[] candidate;
        try
        {
            candidate = baseName(dirName(dirName(folder))).split(".").to!(int[]);
        }
        catch (Exception)
        {
            continue;
        }
        if (candidate >= newest)
        {
            newest = candidate;
            found = folder;
        }
    }
    return found;
}

version (Windows)
{
    /// Finds the redistributable Visual C++ runtime of the developer's own Visual Studio or Build Tools.
    string findVisualCRedist()
    {
        import std.process : Config, execute;

        string vswhere = buildPath(environment.get("ProgramFiles(x86)", `C:\Program Files (x86)`),
            "Microsoft Visual Studio", "Installer", "vswhere.exe");
        try
        {
            // Without -prerelease, vswhere leaves out previews, which may not be redistributed.
            auto result = execute([vswhere, "-products", "*", "-utf8", "-find",
                `VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT\vcruntime140.dll`], null, Config.suppressConsole);
            return result.status == 0 ? newestVisualCRedist(result.output) : null;
        }
        catch (Exception)
        {
            return null;
        }
    }
}

/// Locates Blue Lava Player executables, redistributable shared libraries, embed workers,
/// built-in resources, shader tools, and license notices from Bazel runfiles or installed layouts.
struct CliRuntimeLocator
{
    string executablePath;
    string[] runfilesRoots;
    string[] runfilesManifests;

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
        string envManifest = environment.get("RUNFILES_MANIFEST_FILE", "");
        if (envManifest.length != 0 && exists(envManifest) && isFile(envManifest))
        {
            loc.runfilesManifests ~= envManifest;
        }
        if (loc.executablePath.length != 0)
        {
            string adjacent = loc.executablePath ~ ".runfiles";
            if (exists(adjacent) && isDir(adjacent) && !loc.runfilesRoots.canFind(adjacent))
            {
                loc.runfilesRoots ~= adjacent;
            }
            foreach (manifest; [loc.executablePath ~ ".runfiles_manifest",
                loc.executablePath ~ ".runfiles/MANIFEST"])
            {
                if (exists(manifest) && isFile(manifest) && !loc.runfilesManifests.canFind(manifest))
                {
                    loc.runfilesManifests ~= manifest;
                }
            }
        }
        return loc;
    }

    private string[] executableFileNames(string baseName) const
    {
        version (Windows)
        {
            return [baseName, baseName ~ ".exe"];
        }
        else
        {
            return [baseName];
        }
    }

    /// LunarG installs shader tools in `Bin` on Windows and in `bin` or an architecture folder on Linux.
    private string[] vulkanSdkToolDirectories(string sdk) const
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

    private bool findManifestPath(string runfilesPath, out string path) const
    {
        foreach (manifest; runfilesManifests)
        {
            try
            {
                if (!exists(manifest) || !isFile(manifest))
                {
                    continue;
                }
                foreach (line; readText(manifest).lineSplitter)
                {
                    ptrdiff_t separator = line.indexOf(' ');
                    if (separator <= 0 || line[0 .. separator] != runfilesPath)
                    {
                        continue;
                    }
                    string target = line[separator + 1 .. $].strip;
                    if (target.length != 0 && exists(target) && isFile(target))
                    {
                        path = absolutePath(target);
                        return true;
                    }
                }
            }
            catch (Exception)
            {
            }
        }
        return false;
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
        addManifestLibraryDirs(&addIfDir);
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            addIfDir(exeDir);
            addIfDir(buildPath(exeDir, "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "external", "+sulfur_release_repository+sulfur_sdk", "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "external", "+local_repository+wardrobe_sdk", "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "..", "external", "+sulfur_release_repository+sulfur_sdk", "lib"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "..", "external", "+local_repository+wardrobe_sdk", "lib"));
        }
        addIfDir(buildPath("external", "sulfur", "lib"));
        addIfDir(buildPath("external", "wardrobe", "lib"));
        return dirs;
    }

    /// Windows Bazel tests keep SDK libraries in the runfiles manifest instead of a materialized tree.
    private void addManifestLibraryDirs(void delegate(string) addIfDir) const
    {
        foreach (manifest; runfilesManifests)
        {
            try
            {
                if (!exists(manifest) || !isFile(manifest))
                {
                    continue;
                }
                foreach (line; readText(manifest).lineSplitter)
                {
                    ptrdiff_t separator = line.indexOf(' ');
                    if (separator <= 0)
                    {
                        continue;
                    }
                    string key = line[0 .. separator].replace("\\", "/");
                    string target = line[separator + 1 .. $].strip;
                    if ((key.canFind("+sulfur_release_repository+sulfur_sdk/lib/") ||
                            key.canFind("+local_repository+wardrobe_sdk/lib/")) &&
                        exists(target) && isFile(target))
                    {
                        addIfDir(dirName(target));
                    }
                }
            }
            catch (Exception)
            {
            }
        }
    }

    package string[] librarySearchDirectories() const
    {
        return candidateLibraryDirs();
    }

    package string[] sdkSearchRoots() const
    {
        string[] roots;
        void addIfDir(string p)
        {
            if (p.length != 0 && exists(p) && isDir(p))
            {
                string norm = buildNormalizedPath(absolutePath(p));
                if (!roots.canFind(norm))
                {
                    roots ~= norm;
                }
            }
        }

        foreach (dir; candidateLibraryDirs())
        {
            addIfDir(dirName(dir));
        }
        foreach (rf; runfilesRoots)
        {
            addIfDir(buildPath(rf, "+sulfur_release_repository+sulfur_sdk"));
            addIfDir(buildPath(rf, "+local_repository+wardrobe_sdk"));
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            addIfDir(buildNormalizedPath(exeDir, ".."));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "external", "+sulfur_release_repository+sulfur_sdk"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "external", "+local_repository+wardrobe_sdk"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "..", "external", "+sulfur_release_repository+sulfur_sdk"));
            addIfDir(buildNormalizedPath(exeDir, "..", "..", "..", "..", "external", "+local_repository+wardrobe_sdk"));
        }
        addIfDir(buildPath("external", "sulfur"));
        addIfDir(buildPath("external", "wardrobe"));
        return roots;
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
            foreach (name; executableFileNames(binaryName))
            {
                candidates ~= buildPath(rf, "_main", "player", name);
            }
        }
        if (executablePath.length != 0)
        {
            string exeDir = dirName(executablePath);
            foreach (name; executableFileNames(binaryName))
            {
                candidates ~= buildPath(exeDir, name);
                candidates ~= buildNormalizedPath(exeDir, "..", "player", name);
                candidates ~= buildNormalizedPath(exeDir, "..", "bin", name);
            }
        }
        foreach (name; executableFileNames(binaryName))
        {
            candidates ~= buildPath("player", name);
            candidates ~= buildPath("bazel-bin", "player", name);
        }

        foreach (cand; candidates)
        {
            if (exists(cand) && isFile(cand))
            {
                path = absolutePath(cand);
                error = null;
                return true;
            }
        }
        foreach (name; executableFileNames(binaryName))
        {
            if (findManifestPath("_main/player/" ~ name, path))
            {
                error = null;
                return true;
            }
        }
        error = "Unable to locate Player executable '" ~ binaryName ~
            "'. Build it with Bazel or pass --player-binary PATH.";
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
        if (findManifestResourcesDir(path))
        {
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
            string[] names = executableFileNames(toolName);
            string envVal = environment.get(envName, "");
            if (envVal.length != 0 && exists(envVal) && isFile(envVal))
            {
                return absolutePath(envVal);
            }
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

            // Bazel runfiles repository names for the shader tools, current first.
            string[] repositories = [
                "sulfur++windows_vulkan_sdk+sulfur_windows_vulkan_tools",
                "+windows_shader_tools+windows_shader_tools",
                "+http_archive+vulkan_sdk_tools",
                "+vulkan_sdk_tools",
                "vulkan_sdk_tools",
            ];
            foreach (rf; runfilesRoots)
            {
                foreach (repository; repositories)
                {
                    foreach (name; names)
                    {
                        string cand = buildPath(rf, repository, "bin", name);
                        if (exists(cand) && isFile(cand))
                        {
                            return absolutePath(cand);
                        }
                    }
                }
            }
            foreach (repository; repositories)
            {
                foreach (name; names)
                {
                    string found;
                    if (findManifestPath(repository ~ "/bin/" ~ name, found))
                    {
                        return found;
                    }
                }
            }
            foreach (manifest; runfilesManifests)
            {
                try
                {
                    if (!exists(manifest) || !isFile(manifest))
                    {
                        continue;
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
                                return absolutePath(target);
                            }
                        }
                    }
                }
                catch (Exception)
                {
                }
            }
            if (executablePath.length != 0)
            {
                foreach (name; names)
                {
                    string cand = buildPath(dirName(executablePath), name);
                    if (exists(cand) && isFile(cand))
                    {
                        return absolutePath(cand);
                    }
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

    private string resolveRuntimeLibrary(string soname, const string[] libDirs) const
    {
        string found = resolveSharedLibrary(soname, libDirs);
        if (found !is null)
        {
            return found;
        }
        version (Windows)
        {
            string wanted = baseName(soname).toLower;
            foreach (manifest; runfilesManifests)
            {
                try
                {
                    if (!exists(manifest) || !isFile(manifest))
                    {
                        continue;
                    }
                    foreach (line; readText(manifest).lineSplitter)
                    {
                        ptrdiff_t separator = line.indexOf(' ');
                        if (separator <= 0)
                        {
                            continue;
                        }
                        string target = line[separator + 1 .. $].strip;
                        if (baseName(target).toLower == wanted && exists(target) && isFile(target))
                        {
                            return absolutePath(target);
                        }
                    }
                }
                catch (Exception)
                {
                }
            }
        }
        return null;
    }

    private static bool isBundledRuntimeLibrary(string soname)
    {
        return soname.startsWith("libsulfur-") || soname.startsWith("libwardrobe-");
    }

    private bool shouldBundleRuntimeLibrary(string soname, const string[] libDirs, string playerExePath) const
    {
        version (Windows)
        {
            return resolveRuntimeLibrary(soname, libDirs) !is null;
        }
        else
        {
            return isBundledRuntimeLibrary(soname);
        }
    }

    private bool findManifestResourcesDir(out string path) const
    {
        enum prefix = "_main/resources/";
        foreach (manifest; runfilesManifests)
        {
            try
            {
                if (!exists(manifest) || !isFile(manifest))
                {
                    continue;
                }
                foreach (line; readText(manifest).lineSplitter)
                {
                    ptrdiff_t separator = line.indexOf(' ');
                    if (separator <= 0 || !line.startsWith(prefix))
                    {
                        continue;
                    }
                    string relative = line[prefix.length .. separator].replace("\\", "/");
                    string target = line[separator + 1 .. $].strip.replace("\\", "/");
                    if (relative.length == 0 || target.length <= relative.length)
                    {
                        continue;
                    }
                    if (!target.toLower.endsWith("/" ~ relative.toLower) && target.toLower != relative.toLower)
                    {
                        continue;
                    }
                    string directory = target[0 .. $ - relative.length];
                    if (directory.endsWith("/"))
                    {
                        directory = directory[0 .. $ - 1];
                    }
                    if (directory.length != 0 && exists(directory) && isDir(directory))
                    {
                        path = absolutePath(directory);
                        return true;
                    }
                }
            }
            catch (Exception)
            {
            }
        }
        return false;
    }

    private bool appendWindowsLibraryNotice(string libraryPath, ref BundleAssetEntry[] licenseFiles,
        ref string generatedNotices) const
    {
        string[] candidates = [
            buildPath(dirName(libraryPath), "LICENSE"),
            buildPath(dirName(libraryPath), "COPYING.txt"),
            buildPath(dirName(dirName(libraryPath)), "LICENSE"),
            buildPath(dirName(dirName(libraryPath)), "COPYING.txt"),
        ];
        string wardrobeLicense;
        if (findManifestPath("+local_repository+wardrobe_sdk/LICENSE", wardrobeLicense))
        {
            candidates ~= wardrobeLicense;
        }
        string libraryName = baseName(libraryPath).toLower;
        foreach (candidate; candidates)
        {
            if (candidate.length == 0 || !exists(candidate) || !isFile(candidate))
            {
                continue;
            }
            if (libraryName == "wardrobe_c.dll" && baseName(candidate).toLower != "license")
            {
                continue;
            }
            if (libraryName == "libcurl-x64.dll" && baseName(candidate).toLower != "copying.txt")
            {
                continue;
            }
            string destination = libraryName == "libcurl-x64.dll" ? "curl-COPYING.txt" : "WARDROBE-LICENSE.txt";
            bool already;
            foreach (entry; licenseFiles)
            {
                if (entry.relativeDestination == destination)
                {
                    already = true;
                    break;
                }
            }
            if (!already)
            {
                licenseFiles ~= BundleAssetEntry(candidate, destination, false);
            }
            generatedNotices ~= "\n" ~ baseName(libraryPath) ~ ": see licenses/" ~ destination ~ "\n";
            return true;
        }
        return false;
    }

    /// Finds the adapter and sandbox worker for one script language. Explicit SDK directories are
    /// searched first, then `languages/<language>/` beside the installed tools, then the build's own SDK.
    bool findScriptCompanions(string language, const string[] scriptSdks, out ScriptCompanions companions,
        out string error) const
    {
        string[] roots;
        foreach (sdk; scriptSdks)
        {
            if (!exists(sdk) || !isDir(sdk))
            {
                error = "Specified script SDK directory does not exist: '" ~ sdk ~ "'";
                return false;
            }
            roots ~= sdk;
        }
        if (executablePath.length != 0)
        {
            roots ~= buildNormalizedPath(dirName(executablePath), "..", "languages", language);
        }
        foreach (directory; candidateLibraryDirs())
        {
            roots ~= dirName(directory);
        }
        foreach (root; roots)
        {
            string adapter = buildPath(root, "lib", scriptAdapterLibrary(language));
            string worker = buildPath(root, "libexec", "sulfur-embed-" ~ language ~ "-worker");
            if (exists(adapter) && isFile(adapter) && exists(worker) && isFile(worker))
            {
                companions = ScriptCompanions(buildNormalizedPath(absolutePath(root)), absolutePath(adapter),
                    absolutePath(worker));
                return true;
            }
        }
        error = "The project includes " ~ language ~ ", but the " ~ language ~
            " adapter and worker are not installed. Extract the bluelava-" ~ language ~
            "-linux-x86_64 language package over the Blue Lava directory, or pass --script-sdk PATH with " ~
            "a language package or the matching Sulfur SDK. If the game does not need " ~ language ~
            ", clear it on the Script page in Designer.";
        return false;
    }

    /// Collects the exact redistributable shared library closure, the adapters and workers of the
    /// script languages in use,
    /// and applicable MIT/third-party license notices for a production Player binary.
    bool collectRuntimeBundleAssets(string playerExePath, string projectRoot, string builtinResources,
        string gameIdentifier, string gameLicense,
        const string[] scriptLanguages, const string[] scriptSdks,
        out BundleAssetEntry[] libraries, out BundleAssetEntry[] workers,
        out BundleAssetEntry[] licenseFiles,
        out string generatedNotices, out string error) const
    {
        libraries = null;
        workers = null;
        licenseFiles = null;

        string[] libDirs = candidateLibraryDirs();
        version (Windows)
        {
            string playerDir = dirName(playerExePath);
            if (playerDir.length != 0 && exists(playerDir) && isDir(playerDir) && !libDirs.canFind(playerDir))
            {
                libDirs ~= playerDir;
            }
        }
        string[] initialNeeded;
        if (!readNeededLibraries(playerExePath, initialNeeded, error))
        {
            return false;
        }

        string[] queue;
        bool[string] visited;
        foreach (soname; initialNeeded)
        {
            if (shouldBundleRuntimeLibrary(soname, libDirs, playerExePath) && (soname in visited) is null)
            {
                visited[soname] = true;
                queue ~= soname;
            }
        }

        string[string] resolvedLibs;
        ScriptCompanions[] scripts;
        foreach (language; scriptLanguages)
        {
            version (Windows)
            {
                if (language != "javascript" && language != "webassembly")
                {
                    error = "The project includes " ~ language ~ ", but the Windows Player supports only " ~
                        "JavaScript and WebAssembly.";
                    return false;
                }
            }
            else
            {
                ScriptCompanions companions;
                if (!findScriptCompanions(language, scriptSdks, companions, error))
                {
                    return false;
                }
                scripts ~= companions;
                string soname = scriptAdapterLibrary(language);
                visited[soname] = true;
                resolvedLibs[soname] = companions.adapter;
                string[] adapterNeeded;
                if (!readNeededLibraries(companions.adapter, adapterNeeded, error))
                {
                    return false;
                }
                foreach (dependency; adapterNeeded)
                {
                    if (isBundledRuntimeLibrary(dependency) && (dependency in visited) is null)
                    {
                        visited[dependency] = true;
                        queue ~= dependency;
                    }
                }
            }
        }
        while (queue.length > 0)
        {
            string soname = queue[0];
            queue = queue[1 .. $];

            string libPath = resolveRuntimeLibrary(soname, libDirs);
            if (libPath is null)
            {
                error = "Required redistributable runtime library '" ~ soname ~
                    "' was not found in SDK or runfiles library directories.";
                return false;
            }
            resolvedLibs[soname] = libPath;

            string[] deps;
            string depErr;
            if (readNeededLibraries(libPath, deps, depErr))
            {
                foreach (dep; deps)
                {
                    if (shouldBundleRuntimeLibrary(dep, libDirs, playerExePath) && (dep in visited) is null)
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

        foreach (companions; scripts)
        {
            string packagedEmbed = buildPath(companions.root, "lib", "libsulfur-embed.so.0");
            if (exists(packagedEmbed) && read(packagedEmbed) != read(resolvedLibs["libsulfur-embed.so.0"]))
            {
                error = "The Sulfur SDK in '" ~ companions.root ~ "' does not match the Sulfur version in this " ~
                    "Blue Lava distribution. Use the matching SDK or a language package from the same release.";
                return false;
            }
            workers ~= BundleAssetEntry(companions.worker, baseName(companions.worker), true);
        }

        // Collect the license notices of the runtime itself (never the GPL development-tool license):
        // Blue Lava's own, and the one of the Unicode locale data in its UI module.
        bool addNotice(string name, string destination)
        {
            string path;
            foreach (root; candidateMainRoots())
            {
                path = buildPath(root, "LICENSES", name);
                if (exists(path) && isFile(path)) break;
                path = null;
            }
            if (!path.length && !findManifestPath("_main/LICENSES/" ~ name, path)) return false;
            licenseFiles ~= BundleAssetEntry(path, destination, false);
            return true;
        }
        bool foundMit = addNotice("MIT.txt", "BLUE-LAVA-MIT.txt");
        bool foundUnicode = addNotice("Unicode-3.0.txt", "UNICODE-LICENSE.txt");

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
            "Blue Lava Engine Runtime: " ~ verStr ~ " (MIT License, Copyright (c) 2026 Bryan Patrick Coleman)\n" ~
            "Unicode CLDR locale data: see licenses/UNICODE-LICENSE.txt\n";

        if (!foundMit)
        {
            error = "The Blue Lava MIT runtime license could not be located.";
            return false;
        }
        if (!foundUnicode)
        {
            error = "The license of the Unicode locale data could not be located.";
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
                    version (Windows)
                    {
                        if (!appendWindowsLibraryNotice(entry.sourcePath, licenseFiles, generatedNotices))
                        {
                            generatedNotices ~= "\nBundled runtime library: " ~ baseName(entry.sourcePath) ~ "\n";
                        }
                        continue;
                    }
                    else
                    {
                        error = "Missing redistribution notices for '" ~ entry.sourcePath ~ "'. " ~
                            "Acquire a current SDK containing " ~ redistributionNoticeManifest ~ ".";
                        return false;
                    }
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
            version (Windows)
            {
                string inventory = buildPath(dirName(playerDir), redistributionNoticeManifest);
                if (!exists(playerManifest) && baseName(playerDir) == "lib" && exists(inventory) &&
                    !notices.addArtifact(inventory, "lib/" ~ baseName(playerExePath), playerExePath, error))
                {
                    return false;
                }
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

/// The adapter and sandbox worker of one script language, and the SDK directory that holds them.
struct ScriptCompanions
{
    string root;
    string adapter;
    string worker;
}

private string scriptAdapterLibrary(string language)
{
    return "libsulfur-embed-" ~ language ~ ".so.0";
}

/// The CPython shared library that the bundled Python worker links, such as `libpython3.15.so.1.0`.
private string pythonLibrary(const BundleAssetEntry[] workers)
{
    foreach (worker; workers)
    {
        string[] needed;
        string error;
        if (worker.relativeDestination == "sulfur-embed-python-worker" &&
            readNeededLibraries(worker.sourcePath, needed, error))
        {
            foreach (soname; needed)
            {
                if (soname.startsWith("libpython"))
                {
                    return soname;
                }
            }
        }
    }
    return null;
}

/// Names the system runtime a game needs when its bundle does not include one.
string scriptRuntimeRequirement(string language, const BundleAssetEntry[] workers)
{
    return language == "java" ? "Java 25 on PATH or named by JAVA_HOME" : "a system Python that provides " ~
        pythonLibrary(workers);
}

/// Lists the files of an installed Java or Python runtime to copy into `libexec/<language>/`.
bool collectScriptRuntime(string language, string home, const BundleAssetEntry[] workers,
    ref BundleAssetEntry[] files, ref string generatedNotices, out string error)
{
    string[] required;
    string[] folders;
    string[] skipped;
    string license;
    if (language == "java")
    {
        required = ["lib/server/libjvm.so", "lib/modules", "release", "legal/java.base"];
        folders = ["lib", "conf", "legal"];
        skipped = ["src.zip", "ct.sym"];
        license = "legal";
    }
    else
    {
        string soname = pythonLibrary(workers);
        if (soname.length == 0)
        {
            error = "Unable to find the Python version that the bundled worker needs.";
            return false;
        }
        string library = "lib/" ~ soname["lib".length .. soname.indexOf(".so")];
        required = ["lib/" ~ soname, library ~ "/encodings/__init__.py", library ~ "/LICENSE.txt"];
        folders = [library];
        skipped = ["__pycache__"];
        license = library ~ "/LICENSE.txt";
        files ~= BundleAssetEntry(buildPath(home, "lib", soname), "python/lib/" ~ soname, false);
    }
    foreach (path; required)
    {
        if (!exists(buildPath(home, path)))
        {
            error = "'" ~ home ~ "' is not a " ~ language ~ " runtime that can be bundled: '" ~ path ~
                "' is missing.";
            return false;
        }
    }
    try
    {
        if (language == "java")
        {
            string release = buildPath(home, "release");
            if (readText(release).indexOf("JAVA_VERSION=\"25") < 0)
            {
                error = "Sulfur needs a Java 25 runtime, but '" ~ home ~ "' has another version.";
                return false;
            }
            files ~= BundleAssetEntry(release, "java/release", false);
        }
        void addFolder(string folder)
        {
            foreach (entry; dirEntries(buildPath(home, folder), SpanMode.shallow))
            {
                string name = baseName(entry.name);
                if (skipped.canFind(name))
                {
                    continue;
                }
                if (entry.isDir)
                {
                    addFolder(buildPath(folder, name));
                }
                else
                {
                    files ~= BundleAssetEntry(entry.name, buildPath(language, folder, name), false);
                }
            }
        }
        foreach (folder; folders)
        {
            addFolder(folder);
        }
    }
    catch (Exception exception)
    {
        error = "Unable to read the " ~ language ~ " runtime in '" ~ home ~ "': " ~ exception.msg;
        return false;
    }
    generatedNotices ~= "\nBundled " ~ language ~ " runtime: see libexec/" ~ language ~ "/" ~ license ~ "\n";
    return true;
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
        version (Windows)
        {
            // Inventory keys always use forward slashes, including for Windows artifacts.
            artifact = artifact.replace("\\", "/");
        }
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
            string path = canonicalNoticePath(buildPath(root, parts.join(dirSeparator)));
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
