// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.cli_test;

import bluelava.cli.commands : isSafeCleanTarget, outdatedBundleReason, parseVulkanInfo, scaffoldNewProject,
    VulkanEnvironmentInfo;
import bluelava.cli.options;
import bluelava.cli.runtime_locator : CliRuntimeLocator, collectVisualCRuntime, newestVisualCRedist,
    readElfNeededLibraries, RuntimeNotices;
import bluelava.cooking.cooker : BundleAssetEntry;
import std.algorithm.iteration : map;
import std.algorithm.searching : any, canFind, endsWith, startsWith;
import std.array : array, replace, split;
import std.conv : to;
import std.file : copy, dirEntries, exists, isDir, isFile, mkdirRecurse, readText, remove,
    rmdirRecurse, SpanMode, tempDir, thisExePath, write;
import std.json : JSONValue, parseJSON;
import std.path : absolutePath, buildPath, dirName, relativePath;
import std.process : Config, environment, execute;
import std.string : indexOf, lineSplitter, replace, strip;
import std.uuid : randomUUID;

/// Resolves a Bazel runfile on Linux trees and Windows manifests.
private string runfilePath(string relative)
{
    string[] names = [relative];
    version (Windows)
    {
        if (!relative.endsWith(".exe"))
        {
            names ~= relative ~ ".exe";
        }
    }
    foreach (name; names)
    {
        if (exists(name) && isFile(name))
        {
            return absolutePath(name);
        }
    }
    string found = findRunfile(names, false);
    return found.length != 0 ? found : absolutePath(names[$ - 1]);
}

private string runfileDir(string relative)
{
    if (exists(relative) && isDir(relative))
    {
        return absolutePath(relative);
    }
    string found = findRunfile([relative], true);
    return found.length != 0 ? found : absolutePath(relative);
}

private string findRunfile(const string[] names, bool directory)
{
    string[] manifests;
    string envManifest = environment.get("RUNFILES_MANIFEST_FILE", "");
    if (envManifest.length != 0)
    {
        manifests ~= envManifest;
    }
    try
    {
        string exe = thisExePath();
        manifests ~= exe ~ ".runfiles_manifest";
        manifests ~= buildPath(exe ~ ".runfiles", "MANIFEST");
    }
    catch (Exception)
    {
    }
    foreach (manifest; manifests)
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
                foreach (name; names)
                {
                    string unixName = name.replace("\\", "/");
                    if (directory)
                    {
                        string prefix = "_main/" ~ unixName ~ "/";
                        if (key.startsWith(prefix) && exists(target))
                        {
                            string resolved = absolutePath(target);
                            string suffix = key[prefix.length .. $];
                            foreach (_; 0 .. suffix.split("/").length)
                            {
                                resolved = dirName(resolved);
                            }
                            if (exists(resolved) && isDir(resolved))
                            {
                                return resolved;
                            }
                        }
                    }
                    else if ((key == unixName || key == "_main/" ~ unixName) && exists(target) && isFile(target))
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
    return null;
}

private void copyTree(string srcDir, string dstDir)
{
    string absSrc = absolutePath(srcDir);
    mkdirRecurse(dstDir);
    foreach (entry; dirEntries(absSrc, SpanMode.depth))
    {
        string rel = relativePath(absolutePath(entry.name), absSrc);
        string dst = buildPath(dstDir, rel);
        if (entry.isDir)
        {
            mkdirRecurse(dst);
        }
        else if (entry.isFile)
        {
            mkdirRecurse(dirName(dst));
            copy(entry.name, dst);
        }
    }
}

private string scriptProject(string work, string language, string program, bool compiled, string source)
{
    string project = buildPath(work, "project");
    string game = buildPath(project, "project", "game");
    foreach (folder; ["configuration", "script"])
    {
        mkdirRecurse(buildPath(game, folder));
    }
    write(buildPath(game, "manifest.json"), `{"identifier":"smoke","title":"Smoke","version":"1.0.0",` ~
        `"packageKind":"game","license":"MIT","supportedEnvironments":["headless"],` ~
        `"startupDomains":[{"identifier":"world","name":"World","stepMode":"fixed",` ~
        `"fixedDeltaNanoseconds":16666667}],"scripts":["@script:smoke"]}`);
    write(buildPath(game, "configuration", "defaults.json"),
        `{"sourceIdentifier":"smoke-defaults","scopeLevel":"gameDeveloper","entries":{` ~
        `"scripting.language.` ~ language ~ `":true,"scripting.api.domain":true,` ~
        `"scripting.sandbox.memoryBytes":1610612736,"scripting.sandbox.startupCpuNanoseconds":20000000000,` ~
        `"scripting.sandbox.startupWallNanoseconds":40000000000,"scripting.sandbox.cpuBurstNanoseconds":2000000000}}`);
    write(buildPath(game, "script", "smoke.json"), `{"identifier":"smoke","resource":"game://@script:` ~ program ~
        `","language":"` ~ language ~ `","compiled":` ~ (compiled ? "true" : "false") ~
        `,"entryPoints":{"initialize":"on_init","update":"on_update"},"requiredSurfaces":["domain"]}`);
    if (source.length != 0)
    {
        write(buildPath(game, "script", program), source);
    }
    return project;
}

// The CLI runs this platform's script build script before cooking, only with --dev-trust, and stops when it fails.
unittest
{
    string work = buildPath(tempDir(), "bluelava-script-build-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(work);
    string project = scriptProject(work, "javascript", "smoke.js", false, "function on_init() {}\n");
    string source = buildPath(project, "project", "game", "script", "src");
    mkdirRecurse(source);
    string cliExe = runfilePath("cli/bluelavacli");
    string[string] settings = ["NoDefaultCurrentDirectoryInExePath": "1"];
    auto cook(string[] options...)
    {
        return execute([cliExe, "cook", project] ~ options, settings);
    }

    version (Windows)
    {
        write(buildPath(source, "build.sh"), "exit 35\n");
        write(buildPath(source, "build.ps1"), "Write-Output 'from powershell'\r\nexit 36\r\n");
        auto untrusted = cook();
        assert(untrusted.status == 1 && untrusted.output.canFind("requires --dev-trust"), untrusted.output);
        assert(!untrusted.output.canFind("from powershell"), untrusted.output);
        auto powershell = cook("--dev-trust");
        assert(powershell.status == 1 && powershell.output.canFind("from powershell") &&
            powershell.output.canFind("exit status 36"), powershell.output);

        // build.bat runs instead of build.ps1 when a project has both.
        write(buildPath(source, "build.bat"), "@echo off\r\necho from batch\r\nexit /b 37\r\n");
        auto batch = cook("--dev-trust");
        assert(batch.status == 1 && batch.output.canFind("from batch") &&
            batch.output.canFind("exit status 37") && !batch.output.canFind("from powershell"), batch.output);
    }
    else
    {
        write(buildPath(source, "build.bat"), "exit /b 37\r\n");
        write(buildPath(source, "build.ps1"), "exit 36\r\n");
        write(buildPath(source, "build.sh"), "echo from bash\nexit 35\n");
        auto untrusted = cook();
        assert(untrusted.status == 1 && untrusted.output.canFind("requires --dev-trust"), untrusted.output);
        auto bash = cook("--dev-trust");
        assert(bash.status == 1 && bash.output.canFind("from bash") &&
            bash.output.canFind("exit status 35"), bash.output);
    }
}

// Packaging refuses a bundle that is older than the project's sources or the Player.
unittest
{
    import std.datetime : days, SysTime, UTC;
    import std.datetime.date : DateTime;
    import std.file : setTimes;

    string work = buildPath(tempDir(), "bluelava-outdated-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(work);
    string bundle = buildPath(work, "bundle");
    string source = buildPath(work, "project");
    string manifest = buildPath(source, "game", "manifest.json");
    string player = buildPath(work, "player");
    string notices = buildPath(bundle, "licenses", "THIRD-PARTY-NOTICES.txt");
    SysTime built = SysTime(DateTime(2026, 1, 10), UTC());
    foreach (path; [manifest, player, notices])
    {
        mkdirRecurse(dirName(path));
        write(path, "");
        setTimes(path, built, built);
    }
    assert(outdatedBundleReason(bundle, source, player) is null);
    assert(outdatedBundleReason(bundle, source, null) is null);
    setTimes(player, built, built + 1.days);
    assert(outdatedBundleReason(bundle, source, player).canFind("Blue Lava was updated"));
    setTimes(manifest, built, built + 1.days);
    assert(outdatedBundleReason(bundle, source, null).canFind("manifest.json"));
    setTimes(manifest, built, built);
    remove(notices);
    assert(outdatedBundleReason(bundle, source, null).length != 0);
}

// 1. Unit tests for CLI option parsing, help/version dispatch, and error handling.
unittest
{
    CliOptions opts;
    string err;

    assert(parseCliOptions([], opts, err));
    assert(opts.command == CliCommand.help && opts.showHelp);

    assert(parseCliOptions(["help", "build"], opts, err));
    assert(opts.command == CliCommand.help && opts.helpTopic == "build");

    assert(parseCliOptions(["version"], opts, err));
    assert(opts.command == CliCommand.version_);
    assert(parseCliOptions(["--version"], opts, err));
    assert(opts.command == CliCommand.version_);
    assert(!parseCliOptions(["version", "extra"], opts, err));

    assert(parseCliOptions(["new", "my-game"], opts, err), err);
    assert(opts.command == CliCommand.new_ && opts.projectPath == "my-game" && opts.hasProjectPath);
    assert(parseCliOptions(["new", "path/to/my-game", "--title", "My Game"], opts, err), err);
    assert(opts.command == CliCommand.new_ && opts.projectPath == "path/to/my-game" && opts.projectTitle == "My Game");
    assert(parseCliOptions(["new", "--help"], opts, err), err);
    assert(opts.showHelp && opts.helpTopic == "new");
    assert(!parseCliOptions(["new"], opts, err));
    assert(!parseCliOptions(["new", "my-game", "--title"], opts, err));
    assert(!parseCliOptions(["new", "my-game", "--title", ""], opts, err));
    assert(!parseCliOptions(["build", "my-game", "--title", "My Game"], opts, err));

    assert(parseCliOptions(["info"], opts, err), err);
    assert(opts.command == CliCommand.info && !opts.hasProjectPath);
    assert(parseCliOptions(["info", "my-game"], opts, err), err);
    assert(opts.command == CliCommand.info && opts.hasProjectPath && opts.projectPath == "my-game");
    assert(parseCliOptions(["info", "--help"], opts, err), err);
    assert(opts.showHelp && opts.helpTopic == "info");
    assert(!parseCliOptions(["info", "--bogus"], opts, err));

    assert(!parseCliOptions(["build", ".", "--no-script-build"], opts, err));
    assert(err == "--no-script-build is only valid for 'run'.");
    assert(parseCliOptions(["run", ".", "--no-script-build"], opts, err), err);
    assert(opts.noScriptBuild && opts.playerArgs.length == 0);
    assert(parseCliOptions(["run", ".", "--headless", "--frames", "4", "--dev-trust",
        "--live-reload-interval-ms", "0", "--game-db-name", "my_db", "--continue-game", "--", "--size", "800x600"],
        opts, err), err);
    assert(opts.command == CliCommand.run);
    assert(opts.projectPath == ".");
    assert(opts.headless);
    assert(opts.gameDatabaseName == "my_db");
    assert(opts.playerArgs == ["--frames", "4", "--dev-trust", "--live-reload-interval-ms", "0",
        "--continue-game", "--size", "800x600"]);
    assert(parseCliOptions(["run", ".", "--domain", "second"], opts, err), err);
    assert(opts.playerArgs == ["--domain", "second"]);
    assert(parseCliOptions(["run", ".", "--interface", "options"], opts, err), err);
    assert(opts.playerArgs == ["--interface", "options"]);
    assert(!parseCliOptions(["run", "--domain", "first", "--interface", "options"], opts, err));
    assert(!parseCliOptions(["run", "--domain", "first", "--domain", "second"], opts, err));
    assert(!parseCliOptions(["run", "--domain", "second", "--continue-game"], opts, err));
    assert(!parseCliOptions(["run", "--headless", "--interface", "options"], opts, err));
    assert(!parseCliOptions(["build", "--domain", "second"], opts, err));
    assert(parseCliOptions(["run", ".", "--designer-overlay", "--profile-output", "a.json", "--profile-frames", "60"],
        opts, err), err);
    assert(opts.playerArgs == ["--designer-overlay", "--profile-output", "a.json", "--profile-frames", "60"]);
    assert(parseCliOptions(["run", ".", "--headless", "--profile-output", "a.json"], opts, err), err);
    assert(!parseCliOptions(["run", ".", "--designer-overlay", "--headless"], opts, err));
    assert(err.canFind("window"), err);
    string[] movie = ["--record", "clip.webm", "--size", "640x360", "--record-fps", "30",
        "--record-frames", "120", "--record-audio"];
    assert(parseCliOptions(["run", "."] ~ movie, opts, err), err);
    assert(opts.playerArgs == movie);
    assert(!parseCliOptions(["run", ".", "--headless"] ~ movie, opts, err) && err.canFind("window"));
    assert(!parseCliOptions(["build", "."] ~ movie, opts, err));
    assert(!parseCliOptions(["build", "--designer-overlay"], opts, err));
    assert(!parseCliOptions(["package", "--profile-output", "a.json"], opts, err));
    assert(!parseCliOptions(["package", "--interface", "options"], opts, err));
    assert(parseCliOptions(["package", "--preset", "Demo"], opts, err) && opts.preset == "Demo");
    assert(parseCliOptions(["package", "--all-presets"], opts, err) && opts.allPresets);
    assert(!parseCliOptions(["package", "--preset"], opts, err));
    assert(!parseCliOptions(["package", "--all-presets", "--preset", "Full"], opts, err));
    assert(!parseCliOptions(["run", "--preset", "Demo"], opts, err));
    assert(!parseCliOptions(["run", ".", "--icon", "game://@asset:icon.png"], opts, err));
    assert(!parseCliOptions(["run", ".", "--title", "Game"], opts, err));

    assert(parseCliOptions(["build", "path/to/proj", "-o", "dist/out", "--build-dir", "tmp/build",
        "--executable-name", "mygame", "--game-db-name", "resources",
        "--expansion-db", "exp1=e1", "--mod-db", "mod1=m1", "--headless", "--force"], opts, err), err);
    assert(opts.command == CliCommand.build);
    assert(opts.projectPath == "path/to/proj");
    assert(opts.outputDir == "dist/out");
    assert(opts.buildDir == "tmp/build");
    assert(opts.executableName == "mygame");
    assert(opts.gameDatabaseName == "resources");
    assert(opts.expansionDatabaseNames["exp1"] == "e1");
    assert(opts.modDatabaseNames["mod1"] == "m1");
    assert(opts.headless && opts.force);
    assert(opts.includeReadme.isNull);
    assert(parseCliOptions(["build", "--no-readme"], opts, err) && !opts.includeReadme.get);
    assert(parseCliOptions(["build", "--include-readme"], opts, err) && opts.includeReadme.get);
    assert(!parseCliOptions(["build", "--include-readme", "--no-readme"], opts, err));
    assert(!parseCliOptions(["run", "--no-readme"], opts, err));
    assert(parseCliOptions(["build", "--script-sdk", "sulfur", "--script-sdk", "java-package",
        "--script-runtime", "java=/opt/jdk"], opts, err), err);
    assert(opts.scriptSdks == ["sulfur", "java-package"] && opts.scriptRuntimes == ["java": "/opt/jdk"]);
    assert(!parseCliOptions(["build", "--script-runtime", "javascript=/opt/qjs"], opts, err));
    assert(!parseCliOptions(["run", "--script-runtime", "java=/opt/jdk"], opts, err));

    assert(parseCliOptions(["cook", "myproj", "--force"], opts, err), err);
    assert(opts.command == CliCommand.cook && opts.projectPath == "myproj" && opts.force);

    assert(parseCliOptions(["reimport", ".", "@scene:ship.obj", "../ship.obj"], opts, err), err);
    assert(opts.command == CliCommand.reimport && opts.modelResource == "@scene:ship.obj" &&
        opts.modelSource == "../ship.obj");
    assert(!parseCliOptions(["reimport", "."], opts, err));
    assert(!parseCliOptions(["reimport", ".", "@scene:a.obj", "b.obj", "c.obj"], opts, err));

    assert(parseCliOptions(["validate", "myproj"], opts, err), err);
    assert(opts.command == CliCommand.validate && opts.projectPath == "myproj");

    assert(parseCliOptions(["clean", "myproj", "--build-only"], opts, err), err);
    assert(opts.command == CliCommand.clean && opts.cleanBuildOnly && !opts.cleanBundleOnly);

    assert(!parseCliOptions(["clean", "myproj", "--build-only", "--bundle-only"], opts, err));
    assert(!parseCliOptions(["unknown-cmd"], opts, err));
    assert(!parseCliOptions(["build", "p1", "p2"], opts, err));
    assert(!parseCliOptions(["build", "p1", "--output"], opts, err));
    assert(!parseCliOptions(["cook", "p1", "--headless"], opts, err));
    assert(!parseCliOptions(["build", "p1", "--expansion-db", "badformat"], opts, err));

    assert(parseCliOptions(["package", "myproj", "--format", "deb", "--format", "tar.gz", "-o", "out",
        "--bundle", "dist/game", "--tool-path", "/opt/nfpm", "--no-build", "--dev-trust"], opts, err), err);
    assert(opts.command == CliCommand.package_ && opts.projectPath == "myproj");
    assert(opts.packageFormats == ["deb", "tar.gz"] && opts.toolPaths == ["/opt/nfpm"]);
    assert(opts.packageOutputDir == "out" && opts.outputDir == "dist/game");
    assert(opts.packageWithoutBuild && opts.devTrust);
    assert(!parseCliOptions(["build", "--format", "deb"], opts, err));
    assert(!parseCliOptions(["build", "--no-build"], opts, err));
    assert(!parseCliOptions(["package", "--executable-name", "game"], opts, err));
}

// The Visual C++ runtime comes from the newest Visual Studio 2026 toolset and includes indirect imports.
unittest
{
    enum root = `C:\Program Files\Microsoft Visual Studio\18\Community\VC\Redist\MSVC\`;
    enum file = `\x64\Microsoft.VC145.CRT\vcruntime140.dll`;
    assert(newestVisualCRedist(root ~ "14.50.9" ~ file ~ "\r\n" ~ root ~ "14.52.37025" ~ file ~ "\r\n" ~
        root ~ "14.51.40000" ~ file ~ "\r\n") ==
        "C:/Program Files/Microsoft Visual Studio/18/Community/VC/Redist/MSVC/14.52.37025/x64/Microsoft.VC145.CRT");
    assert(newestVisualCRedist(root ~ "14.44.35112" ~ file ~ "\r\n") is null);
    assert(newestVisualCRedist("") is null);

    // A PE32+ image with one section that holds only an import table.
    static void writeImage(string path, const string[] imports)
    {
        import std.bitmanip : write;
        import std.file : writeFile = write;
        import std.system : Endian;

        auto image = new ubyte[](0x600);
        void put(T)(size_t offset, T value)
        {
            image.write!(T, Endian.littleEndian)(value, offset);
        }
        image[0 .. 2] = ['M', 'Z'];
        put!uint(0x3C, 0x40);
        image[0x40 .. 0x44] = ['P', 'E', 0, 0];
        put!ushort(0x46, 1);
        put!ushort(0x54, 240);
        put!ushort(0x58, 0x20B);
        put!uint(0x58 + 120, 0x1000);
        put!uint(0x58 + 124, cast(uint) (imports.length + 1) * 20);
        enum section = 0x58 + 240;
        put!uint(section + 8, 0x400);
        put!uint(section + 12, 0x1000);
        put!uint(section + 16, 0x400);
        put!uint(section + 20, 0x200);
        size_t text = 0x300;
        foreach (index, name; imports)
        {
            put!uint(0x200 + index * 20 + 12, cast(uint) (text - 0x200 + 0x1000));
            image[text .. text + name.length] = cast(const(ubyte)[]) name;
            text += name.length + 1;
        }
        writeFile(path, image);
    }

    string work = buildPath(tempDir(), "bluelava-vc-runtime-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(work);
    string redist = buildPath(work, "redist");
    mkdirRecurse(redist);
    string player = buildPath(work, "player.exe");
    writeImage(player, ["KERNEL32.dll", "MSVCP140.dll", "lib.dll", "VCRUNTIME140_1.dll"]);
    writeImage(buildPath(redist, "msvcp140.dll"), ["VCRUNTIME140.dll", "api-ms-win-crt-heap-l1-1-0.dll"]);
    writeImage(buildPath(redist, "vcruntime140.dll"), ["KERNEL32.dll"]);
    writeImage(buildPath(redist, "concrt140.dll"), []);

    BundleAssetEntry[] libraries;
    string[] missing;
    string error;
    assert(collectVisualCRuntime([player], redist, libraries, missing, error), error);
    assert(libraries.map!(entry => entry.relativeDestination).array == ["MSVCP140.dll", "VCRUNTIME140.dll"]);
    assert(missing == ["VCRUNTIME140_1.dll"]);
    assert(collectVisualCRuntime([player], null, libraries, missing, error), error);
    assert(libraries.length == 0 && missing == ["MSVCP140.dll", "VCRUNTIME140_1.dll"]);
}

// 2. Unit tests for `clean` safety guards: never remove source, project root, saves, or user config.
unittest
{
    string proj = "/tmp/fake-project";
    string src = "/tmp/fake-project/project";
    string reason;

    assert(isSafeCleanTarget("/tmp/fake-project/build", proj, src, reason), reason);
    assert(isSafeCleanTarget("/tmp/fake-project/bundle", proj, src, reason), reason);
    assert(isSafeCleanTarget("/tmp/other-build-dir", proj, src, reason), reason);

    assert(!isSafeCleanTarget("/", proj, src, reason));
    assert(!isSafeCleanTarget("/tmp", proj, src, reason));
    assert(!isSafeCleanTarget(proj, proj, src, reason));
    assert(!isSafeCleanTarget(src, proj, src, reason));
    assert(!isSafeCleanTarget("/tmp/fake-project/project/game", proj, src, reason));
    assert(!isSafeCleanTarget("/tmp/fake-project/saves", proj, src, reason));
    assert(!isSafeCleanTarget("/tmp/fake-project/user-config", proj, src, reason));
    assert(!isSafeCleanTarget("/tmp/fake-project/.git", proj, src, reason));
}

// 3. Unit tests for runtime library inspection on production headless vs windowed Player executables.
unittest
{
    auto loc = CliRuntimeLocator.fromProcess();
    string headlessExe, windowedExe, err;
    assert(loc.findPlayerExecutable(false, true, null, headlessExe, err), err);
    assert(loc.findPlayerExecutable(false, false, null, windowedExe, err), err);

    string glslcPath, spirvValPath;
    loc.findShaderTools(glslcPath, spirvValPath);
    assert(glslcPath.length != 0 && exists(glslcPath),
        "glslc should be found from Bazel runfiles or the Vulkan SDK");
    assert(spirvValPath.length != 0 && exists(spirvValPath),
        "spirv-val should be found from Bazel runfiles or the Vulkan SDK");

    version (Windows)
    {
        import bluelava.cli.runtime_locator : readPeImportedLibraries;
        string[] headlessNeeded;
        assert(readPeImportedLibraries(headlessExe, headlessNeeded, err), err);
        assert(headlessNeeded.canFind("wardrobe_c.dll"));
        assert(headlessNeeded.canFind("libcurl-x64.dll"));

        string[] windowedNeeded;
        assert(readPeImportedLibraries(windowedExe, windowedNeeded, err), err);
        assert(windowedNeeded.canFind("wardrobe_c.dll"));
        assert(windowedNeeded.canFind("libcurl-x64.dll"));
    }
    else
    {
        string[] headlessNeeded;
        assert(readElfNeededLibraries(headlessExe, headlessNeeded, err), err);
        assert(headlessNeeded.canFind("libsulfur-core.so.0"));
        assert(headlessNeeded.canFind("libwardrobe-client.so"));
        assert(!headlessNeeded.canFind("libsulfur-window.so.0"));
        assert(!headlessNeeded.canFind("libsulfur-ui.so.0"));
        assert(!headlessNeeded.canFind!(name => name.startsWith("libsulfur-embed-")));

        string[] windowedNeeded;
        assert(readElfNeededLibraries(windowedExe, windowedNeeded, err), err);
        assert(windowedNeeded.canFind("libsulfur-window.so.0"));
        assert(windowedNeeded.canFind("libsulfur-ui.so.0"));
        assert(windowedNeeded.canFind("libwardrobe-client.so"));
        assert(!windowedNeeded.canFind!(name => name.startsWith("libsulfur-embed-")));
    }

    // Non-native file is cleanly rejected.
    string tmpText = buildPath(tempDir(), "bluelava-cli-not-native-" ~ randomUUID().toString() ~ ".txt");
    write(tmpText, "not a native binary");
    scope (exit) { if (exists(tmpText)) remove(tmpText); }
    string[] badNeeded;
    version (Windows)
    {
        import bluelava.cli.runtime_locator : readPeImportedLibraries;
        assert(!readPeImportedLibraries(tmpText, badNeeded, err));
    }
    else
    {
        assert(!readElfNeededLibraries(tmpText, badNeeded, err));
    }
}

// A batch must validate every preset before replacing the first game's artifacts.
unittest
{
    auto cli = runfilePath("cli/bluelavacli");
    auto root = buildPath(tempDir(), "bluelava-exports-" ~ randomUUID().toString());
    copyTree(runfileDir("tests/integration/fixtures/frontier"), root);
    scope (exit) rmdirRecurse(root);
    auto path = buildPath(root, "project.json");
    auto config = parseJSON(readText(path));
    config["packaging"] = parseJSON(`{"presets":{
        "Demo":{"headless":true,"formats":["zip","tar.gz"],"include":["frontier"]},
        "Full":{"headless":true,"formats":["zip","tar.gz"]}
    }}`);
    write(path, config.toString());
    auto command = [cli, "package", root, "--all-presets"];
    auto result = execute(command);
    assert(result.status == 0, result.output);
    foreach (name; ["Demo", "Full"])
    {
        auto bundle = buildPath(root, "bundle-" ~ name);
        assert(exists(buildPath(bundle, "content", "game", "frontier")));
        assert(exists(buildPath(bundle, "content", "expansion", "northern-reaches")) == (name == "Full"));
        assert(exists(buildPath(bundle, "mod", "enhanced-weather")) == (name == "Full"));
        assert(exists(buildPath(root, "dist", name)));
    }
    auto marker = buildPath(root, "bundle-Demo", "keep.txt");
    write(marker, "original");
    config["packaging"]["presets"]["Full"]["output"] = "dist/Demo";
    write(path, config.toString());
    result = execute(command);
    assert(result.status != 0 && result.output.canFind("collision"), result.output);
    assert(readText(marker) == "original");
    auto game = buildPath(root, "project", "game", "manifest.json");
    auto manifest = parseJSON(readText(game));
    manifest["packageDependencies"] = parseJSON(`[{"identifier":"northern-reaches"}]`);
    write(game, manifest.toString());
    result = execute([cli, "package", root, "--preset", "Demo"]);
    assert(result.status != 0 && result.output.canFind("requires missing package northern-reaches"), result.output);
    assert(readText(marker) == "original");
}

// 4. End-to-end integration test executing the real `bluelavacli` binary across all commands,
//    verifying standalone redistributable bundle execution after deleting the source project!
unittest
{
    string cliExe = runfilePath("cli/bluelavacli");
    assert(exists(cliExe), "bluelavacli binary not found in runfiles");

    // version & help & invalid usage exit codes
    auto verRes = execute([cliExe, "version"]);
    assert(verRes.status == 0, verRes.output);
    assert(verRes.output.indexOf("bluelavacli") >= 0, verRes.output);

    auto helpRes = execute([cliExe, "help", "build"]);
    assert(helpRes.status == 0, helpRes.output);
    assert(helpRes.output.indexOf("--executable-name") >= 0, helpRes.output);

    auto badCmd = execute([cliExe, "does-not-exist"]);
    assert(badCmd.status == 2, badCmd.output);

    string work = buildPath(tempDir(), "bluelava-cli-e2e-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);

    string srcProject = runfileDir("tests/integration/fixtures/frontier");
    assert(exists(srcProject) && isDir(srcProject));
    string projDir = buildPath(work, "frontier");
    copyTree(srcProject, projDir);

    // Add saves and user-config directories that `clean` must NEVER touch!
    mkdirRecurse(buildPath(projDir, "saves"));
    write(buildPath(projDir, "saves", "slot1.sav"), "precious-save-data");
    mkdirRecurse(buildPath(projDir, "user-config"));
    write(buildPath(projDir, "user-config", "prefs.txt"), "precious-user-prefs");

    // 4a. `bluelavacli validate <project>` succeeds without writing `build/`.
    auto valOk = execute([cliExe, "validate", projDir]);
    assert(valOk.status == 0, "validate failed:\n" ~ valOk.output);
    assert(!exists(buildPath(projDir, "build")));

    // Broken definition fails `validate` with diagnostic and exit code 1.
    string badCutscene = buildPath(projDir, "project", "game", "cutscene", "broken.json");
    mkdirRecurse(dirName(badCutscene));
    write(badCutscene, `{ "identifier": "broken", "segments": [] }`);
    auto valFail = execute([cliExe, "validate", projDir]);
    assert(valFail.status == 1, valFail.output);
    assert(valFail.output.indexOf("broken.json") >= 0, valFail.output);
    remove(badCutscene);

    // 4b. `bluelavacli cook <project>` with custom database name + incremental reuse.
    auto cook1 = execute([cliExe, "cook", projDir, "--game-db-name", "frontier_assets"]);
    assert(cook1.status == 0, "cook 1 failed:\n" ~ cook1.output);
    assert(exists(buildPath(projDir, "build", "content", "game", "frontier_assets", ".catalog.drw")));

    string scriptDir = buildPath(projDir, "project", "game", "script");
    string scriptSource = buildPath(scriptDir, "src");
    mkdirRecurse(buildPath(scriptSource, "dependencies"));
    write(buildPath(scriptSource, "dependencies", "compiler.json"), "not a game definition");
    auto cook2 = execute([cliExe, "cook", projDir, "--game-db-name", "frontier_assets"]);
    assert(cook2.status == 0, "cook 2 failed:\n" ~ cook2.output);
    assert(cook2.output.indexOf("[reused]") >= 0, cook2.output);

    // 4c. `bluelavacli run .` (from project directory) and `bluelavacli run <path>` with dev live reload.
    auto runDot = execute(
        [cliExe, "run", ".", "--headless", "--dev-trust", "--live-reload-interval-ms", "0", "--frames", "2"],
        null, Config.none, size_t.max, projDir);
    assert(runDot.status == 0, "bluelavacli run . failed:\n" ~ runDot.output);

    auto runPath = execute([
        cliExe, "run", projDir, "--headless", "--dev-trust",
        "--expansion", "northern-reaches", "--mod", "enhanced-weather",
        "--frames", "2",
    ]);
    assert(runPath.status == 0, "bluelavacli run <path> failed:\n" ~ runPath.output);

    string program = buildPath(scriptDir, "bootstrap.js");
    version (Windows)
    {
        string buildScript = buildPath(scriptSource, "build.bat");
    }
    else
    {
        string buildScript = buildPath(scriptSource, "build.sh");
    }
    string buildLog = buildPath(scriptSource, "invocations.log");
    copy(program, buildPath(scriptSource, "bootstrap.input"));
    remove(program);
    version (Windows)
    {
        write(buildScript, "@echo off\r\n" ~
            "if not exist dependencies\\compiler.json exit /b 1\r\n" ~
            "echo script built\r\n" ~
            "echo compiler diagnostic 1>&2\r\n" ~
            "<nul set /p dummy=\".\">>invocations.log\r\n" ~
            "copy /y bootstrap.input ..\\bootstrap.js >nul\r\n");
    }
    else
    {
        write(buildScript, `set -eu
test -f dependencies/compiler.json
printf '%s\n' 'script built'
printf '%s\n' 'compiler diagnostic' >&2
printf '.' >> invocations.log
cp bootstrap.input ../bootstrap.js
`);
    }
    auto untrustedRun = execute([cliExe, "run", projDir, "--headless", "--frames", "2"]);
    assert(untrustedRun.status == 1 && untrustedRun.output.canFind("requires --dev-trust"), untrustedRun.output);
    assert(!exists(program) && !exists(buildLog));

    auto sourceBuildRun = execute([cliExe, "run", projDir, "--headless", "--dev-trust", "--force", "--frames", "2"]);
    assert(sourceBuildRun.status == 0, sourceBuildRun.output);
    assert(sourceBuildRun.output.canFind("script built") &&
        sourceBuildRun.output.canFind("compiler diagnostic"), sourceBuildRun.output);
    assert(readText(buildLog) == ".");
    auto builtRun = execute([cliExe, "run", projDir, "--headless", "--dev-trust", "--no-script-build", "--frames", "2"]);
    assert(builtRun.status == 0 && !builtRun.output.canFind("script built"), builtRun.output);
    assert(readText(buildLog) == ".");
    remove(program);
    auto sourceBuildCook = execute([cliExe, "cook", projDir, "--dev-trust"]);
    assert(sourceBuildCook.status == 0 && exists(program), sourceBuildCook.output);
    assert(readText(buildLog) == "..");
    remove(program);

    // 4d. `bluelavacli build <project> --headless` with configurable output, executable name, and DB name!
    string headlessBundle = buildPath(work, "dist-headless");
    auto buildHeadless = execute([
        cliExe, "build", projDir,
        "--headless",
        "--dev-trust",
        "--output", headlessBundle,
        "--executable-name", "frontier-headless",
        "--game-db-name", "frontier_data",
    ]);
    assert(buildHeadless.status == 0, "build headless failed:\n" ~ buildHeadless.output);
    assert(readText(buildLog) == "...");
    auto cookedScriptState = parseJSON(readText(buildPath(projDir, "build", ".cook-state", "frontier.json")));
    assert(("script/bootstrap.js" in cookedScriptState["filePointers"].object) !is null);
    foreach (key; cookedScriptState["digests"].object.keys)
    {
        assert(!key.canFind("@script:src/"), key);
    }

    version (Windows)
    {
        write(buildScript, "@echo off\r\necho compiler failed 1>&2\r\nexit /b 37\r\n");
    }
    else
    {
        write(buildScript, "printf 'compiler failed\\n' >&2\nexit 37\n");
    }
    auto validateWithHook = execute([cliExe, "validate", projDir]);
    assert(validateWithHook.status == 0, validateWithHook.output);
    assert(!validateWithHook.output.canFind("compiler failed"), validateWithHook.output);
    auto failedRun = execute([cliExe, "run", projDir, "--headless", "--dev-trust", "--frames", "2"]);
    assert(failedRun.status == 1 && failedRun.output.canFind("exit status 37"), failedRun.output);
    assert(failedRun.output.canFind("compiler failed") && !failedRun.output.canFind("development mode"), failedRun.output);
    string failedBundle = buildPath(work, "failed-bundle");
    auto failedBuild = execute([cliExe, "build", projDir, "--headless", "--dev-trust", "--output", failedBundle]);
    assert(failedBuild.status == 1 && failedBuild.output.canFind("exit status 37"), failedBuild.output);
    assert(!exists(failedBundle));
    auto directPlayer = execute([runfilePath("player/bluelava-player-dev-headless"), "--project",
        projDir, "--frames", "2"]);
    assert(directPlayer.status == 0 && !directPlayer.output.canFind("compiler failed"), directPlayer.output);
    remove(buildScript);

    string bundledExe = buildPath(headlessBundle, "frontier-headless");
    version (Windows)
    {
        if (!exists(bundledExe) && exists(bundledExe ~ ".exe"))
        {
            bundledExe ~= ".exe";
        }
    }
    assert(exists(bundledExe) && isFile(bundledExe));
    assert(!exists(buildPath(headlessBundle, "bundle.json")));
    assert(!exists(buildPath(headlessBundle, "bluelava-admin")));
    assert(!exists(buildPath(headlessBundle, "README.md")));

    assert(exists(buildPath(headlessBundle, "content", "game", "frontier_data", ".catalog.drw")));
    assert(exists(buildPath(headlessBundle, "content", "expansion", "northern-reaches",
        "northern-reaches", ".catalog.drw")));
    assert(exists(buildPath(headlessBundle, "mod", "enhanced-weather",
        "enhanced-weather", ".catalog.drw")));
    version (Windows)
    {
        assert(exists(buildPath(headlessBundle, "lib", "wardrobe_c.dll")));
        assert(exists(buildPath(headlessBundle, "lib", "libcurl-x64.dll")));
    }
    else
    {
        assert(exists(buildPath(headlessBundle, "lib", "libsulfur-core.so.0")));
        assert(exists(buildPath(headlessBundle, "lib", "libwardrobe-client.so")));
        assert(!exists(buildPath(headlessBundle, "lib", "libsulfur-window.so.0")));
        assert(!exists(buildPath(headlessBundle, "lib", "libsulfur-ui.so.0")));
        assert(!exists(buildPath(headlessBundle, "resources")));
    }
    version (linux)
    {
        // The project's scripts are JavaScript, so its bundle has no other language.
        assert(exists(buildPath(headlessBundle, "lib", "libsulfur-embed-javascript.so.0")));
        assert(exists(buildPath(headlessBundle, "libexec", "sulfur-embed-javascript-worker")));
        foreach (language; ["webassembly", "python", "java"])
        {
            assert(!exists(buildPath(headlessBundle, "lib", "libsulfur-embed-" ~ language ~ ".so.0")));
            assert(!exists(buildPath(headlessBundle, "libexec", "sulfur-embed-" ~ language ~ "-worker")));
        }
    }
    string headlessNotices = readText(buildPath(headlessBundle, "licenses", "THIRD-PARTY-NOTICES.txt"));
    version (linux)
    {
        assert(headlessNotices.indexOf("QuickJS") >= 0);
        assert(headlessNotices.indexOf("WAMR") < 0);
        assert(headlessNotices.indexOf("libaom-PATENTS") >= 0);
        assert(headlessNotices.indexOf("xdg_toplevel_icon") < 0 && headlessNotices.indexOf("xdg-toplevel-icon") < 0);
        assert(headlessNotices.indexOf("curl-COPYING") < 0 &&
            headlessNotices.indexOf("OpenSSL-WebTransport-LICENSE") < 0);
        assert((headlessNotices.indexOf("Picoquic-LICENSE") >= 0) ==
            exists(buildPath(headlessBundle, "lib", "libsulfur-network-webtransport.so.0")));
        assert(headlessNotices.indexOf("Samuli Raivio") >= 0 && headlessNotices.indexOf("ALTERNATIVE B") < 0);
        assert(headlessNotices.indexOf("Copyright 2019 The Fuchsia Authors.") >= 0);
    }
    else
    {
        assert(headlessNotices.indexOf("libcurl-x64.dll") >= 0);
    }
    version (linux)
    {
        assert(headlessNotices.indexOf("Wardrobe") >= 0);
    }
    else
    {
        assert(headlessNotices.indexOf("wardrobe_c.dll") >= 0 ||
            exists(buildPath(headlessBundle, "licenses", "WARDROBE-LICENSE.txt")));
    }
    assert(headlessNotices.indexOf("CPython") < 0 && headlessNotices.indexOf("Temurin") < 0);
    foreach (entry; dirEntries(buildPath(headlessBundle, "licenses"), SpanMode.shallow))
    {
        assert(entry.isFile, entry.name);
    }
    assert(exists(buildPath(headlessBundle, "licenses", "BLUE-LAVA-MIT.txt")));
    assert(exists(buildPath(headlessBundle, "licenses", "UNICODE-LICENSE.txt")));
    assert(!exists(buildPath(headlessBundle, "licenses", "GPL-3.0-or-later.txt")));
    assert(!exists(buildPath(headlessBundle, "project")));
    assert(!exists(buildPath(headlessBundle, ".cook-state")));
    assert(!exists(buildPath(headlessBundle, "bluelavacli")));

    // 4e. `bluelavacli build .` (windowed production bundle in default `<project>/bundle`).
    string readme = "# Frontier\r\n\r\nHow to play.";
    write(buildPath(projDir, "README.md"), readme);
    auto buildWindowed = execute([cliExe, "build", "."], null, Config.none, size_t.max, projDir);
    assert(buildWindowed.status == 0, "bluelavacli build . failed:\n" ~ buildWindowed.output);
    string windowedBundle = buildPath(projDir, "bundle");
    version (Windows)
    {
        assert(exists(buildPath(windowedBundle, "frontier.exe")));
        assert(exists(buildPath(windowedBundle, "lib", "wardrobe_c.dll")));
        assert(exists(buildPath(windowedBundle, "install.cmd")));
    }
    else
    {
        assert(exists(buildPath(windowedBundle, "frontier")));
    }
    assert(!exists(buildPath(windowedBundle, "bundle.json")));
    assert(!exists(buildPath(windowedBundle, "bluelava-admin")));
    assert(readText(buildPath(windowedBundle, "README.md")) == readme);
    assert(exists(buildPath(windowedBundle, "resources", "branding", "icon.png")));
    enum appId = "com.totalknowledge.BlueLava.Game.frontier";
    version (linux)
    {
        string launcher = readText(buildPath(windowedBundle, "share", "applications", appId ~ ".desktop"));
        assert(launcher.canFind("Icon=" ~ appId) && launcher.canFind("Exec=\"frontier\""), launcher);
        assert(exists(buildPath(windowedBundle, "share", "icons", "hicolor", "256x256", "apps", appId ~ ".png")));
        assert(!exists(buildPath(headlessBundle, "share", "applications")));
        assert(!exists(buildPath(headlessBundle, "install.sh")));
        assert(exists(buildPath(windowedBundle, "lib", "libsulfur-window.so.0")));
        assert(exists(buildPath(windowedBundle, "lib", "libsulfur-ui.so.0")));
    }

    version (linux)
    {
        string packages = buildPath(work, "packages");
        auto packaged = execute([cliExe, "package", projDir, "--no-build", "--format", "tar.gz", "--output", packages]);
        assert(packaged.status == 0, packaged.output);
        string[] produced = dirEntries(packages, SpanMode.shallow).map!(entry => entry.name.idup).array;
        assert(produced.length == 1 && produced[0].endsWith(".tar.gz"), produced.to!string);
        auto listing = execute(["tar", "-tvzf", produced[0]]);
        assert(listing.status == 0, listing.output);
        assert(listing.output.lineSplitter.any!(line => line.startsWith("-rwxr-xr-x") && line.endsWith("/frontier")),
            listing.output);
        assert(listing.output.lineSplitter.any!(line => line.startsWith("-rwxr-xr-x") && line.endsWith("/install.sh")),
            listing.output);
        string home = buildPath(work, "test home");
        string data = buildPath(home, "user data");
        mkdirRecurse(buildPath(home, "Desktop"));
        string extracted = buildPath(work, "Game 100% complete");
        mkdirRecurse(extracted);
        auto unpack = execute(["tar", "-xzf", produced[0], "--strip-components=1", "-C", extracted]);
        assert(unpack.status == 0, unpack.output);
        foreach (folder; [windowedBundle, extracted])
        {
            auto install = execute([buildPath(folder, "install.sh")],
                ["HOME": home, "XDG_CONFIG_HOME": home, "XDG_DATA_HOME": data]);
            assert(install.status == 0, install.output);
            auto installed = readText(buildPath(data, "applications", appId ~ ".desktop"));
            string command = folder.canFind("%") ? "Exec=/usr/bin/env -- " : "Exec=";
            assert(installed.canFind(command ~ "\"" ~ folder.replace("%", "%%") ~ "/frontier\""), installed);
            assert(readText(buildPath(home, "Desktop", appId ~ ".desktop")) == installed);
            assert(exists(buildPath(data, "icons", "hicolor", "256x256", "apps", appId ~ ".png")));
        }
        auto wrongHost = execute([cliExe, "package", projDir, "--format", "msix"]);
        assert(wrongHost.status == 1 && wrongHost.output.canFind("Needs Windows"), wrongHost.output);
    }
    auto unknownFormat = execute([cliExe, "package", projDir, "--format", "floppy"]);
    assert(unknownFormat.status == 1 && unknownFormat.output.canFind("unknown package format"));
    string windowedNotices = readText(buildPath(windowedBundle, "licenses", "THIRD-PARTY-NOTICES.txt"));
    version (linux)
    {
        assert(windowedNotices.indexOf("xdg-toplevel-icon") >= 0);
    }
    assert(windowedNotices.indexOf("CPython") < 0 && windowedNotices.indexOf("Temurin") < 0);
    assert(!exists(buildPath(windowedBundle, "project")));

    string configPath = buildPath(projDir, "project.json");
    auto config = parseJSON(readText(configPath));
    config["includeReadme"] = JSONValue(false);
    write(configPath, config.toString);
    auto rebuild = execute([cliExe, "build", projDir, "--headless"]);
    assert(rebuild.status == 0, rebuild.output);
    assert(!exists(buildPath(windowedBundle, "README.md")));

    string customResources = buildPath(work, "licensed-resources");
    mkdirRecurse(customResources);
    write(buildPath(customResources, "sample.txt"), "test asset");
    write(buildPath(work, "asset-license.txt"), "Sample asset copyright and license terms.\n");
    import std.digest : LetterCase, toHexString;
    import std.digest.sha : sha256Of;
    string assetDigest = sha256Of(cast(const(ubyte)[]) "test asset").toHexString!(LetterCase.lower).idup;
    write(customResources ~ ".notices.json",
        `{"format":1,"artifacts":{"licensed-resources/sample.txt":{"sha256":"` ~ assetDigest ~
        `","notices":[{"component":"Sample asset","path":"asset-license.txt"}]}}}`);
    string resourceBundle = buildPath(work, "dist-custom-resources");
    auto buildWithResources = execute([cliExe, "build", projDir, "--headless",
        "--resources", customResources, "--output", resourceBundle, "--include-readme"]);
    assert(buildWithResources.status == 0, buildWithResources.output);
    assert(readText(buildPath(resourceBundle, "README.md")) == readme);
    assert(!parseJSON(readText(configPath))["includeReadme"].boolean);
    assert(readText(buildPath(resourceBundle, "resources", "sample.txt")) == "test asset");
    assert(readText(buildPath(resourceBundle, "licenses", "THIRD-PARTY-NOTICES.txt"))
        .indexOf("Sample asset copyright and license terms.") >= 0);
    assert(headlessNotices.indexOf("Sample asset copyright and license terms.") < 0);

    // 4f. `bluelavacli clean <project>` removes generated build/ and bundle/ ONLY!
    auto cleanRes = execute([cliExe, "clean", projDir]);
    assert(cleanRes.status == 0, "clean failed:\n" ~ cleanRes.output);
    assert(!exists(buildPath(projDir, "build")));
    assert(!exists(buildPath(projDir, "bundle")));
    assert(exists(buildPath(projDir, "project.json")));
    assert(exists(buildPath(projDir, "project", "game", "manifest.json")));
    assert(readText(buildPath(projDir, "saves", "slot1.sav")) == "precious-save-data");
    assert(readText(buildPath(projDir, "user-config", "prefs.txt")) == "precious-user-prefs");

    // 4g. Delete the ENTIRE source project and run the standalone production bundle executable
    //     directly with ZERO --game/--content-root flags and stripped RUNFILES_DIR/LD_LIBRARY_PATH!
    rmdirRecurse(projDir);
    assert(!exists(projDir));
    string[string] cleanEnv = [
        "RUNFILES_DIR": "",
        "RUNFILES_MANIFEST_FILE": "",
        "LD_LIBRARY_PATH": "",
        "BLUELAVA_RESOURCES": "",
        "PATH": work,
    ];
    // Production fail-closed verification: unsigned official expansion requiring signature is rejected!
    auto unsignedExpRejected = execute([bundledExe, "--frames", "2"], cleanEnv, Config.none, size_t.max, work);
    assert(unsignedExpRejected.status != 0);
    assert(unsignedExpRejected.output.indexOf("bundled mode") >= 0, unsignedExpRejected.output);
    assert(unsignedExpRejected.output.indexOf("not authorized") >= 0, unsignedExpRejected.output);

    // Base game in the standalone bundle launches cleanly with no source project or dev tooling!
    auto standaloneRun = execute(
        [bundledExe, "--disable-expansion", "northern-reaches", "--frames", "2"],
        cleanEnv, Config.none, size_t.max, work);
    assert(standaloneRun.status == 0,
        "Standalone production bundle failed to execute:\n" ~ standaloneRun.output);
    assert(standaloneRun.output.indexOf("bundled mode") >= 0, standaloneRun.output);

    // Bundled production executable still rejects `--project`!
    auto bundleRejectsDev = execute([bundledExe, "--project", work, "--frames", "1"], cleanEnv);
    assert(bundleRejectsDev.status != 0);
    assert(bundleRejectsDev.output.indexOf("development Player") >= 0, bundleRejectsDev.output);
}

unittest
{
    import std.digest : LetterCase, toHexString;
    import std.digest.sha : sha256Of;
    import std.string : lastIndexOf;

    string work = buildPath(tempDir(), "bluelava-notices-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);
    string path = buildPath(work, "binary");
    string manifest = buildPath(work, "redistribution-notices.json");
    write(path, "test artifact");
    write(buildPath(work, "license-a.txt"), "Shared license text\n");
    mkdirRecurse(buildPath(work, "notices"));
    write(buildPath(work, "notices", "license-b.txt"), "Shared license text\n");
    write(buildPath(work, "unused.txt"), "Unused dependency\n");
    write(buildPath(work, "source-terms.txt"), "Keep this notice as a separate file.\n");
    string digest = sha256Of(cast(const(ubyte)[]) "test artifact").toHexString!(LetterCase.lower).idup;
    write(manifest, `{"format":1,"artifacts":{"binary":{"sha256":"` ~ digest ~
        `","notices":[{"component":"A","path":"license-a.txt"},{"component":"B","path":"notices/license-b.txt"},` ~
        `{"component":"Source terms","path":"source-terms.txt","separate":"SOURCE-TERMS.txt"}]},` ~
        `"unused":{"sha256":"` ~ digest ~ `","notices":[{"component":"Unused","path":"unused.txt"}]}}}`);

    RuntimeNotices notices;
    string error;
    assert(notices.addArtifact(manifest, "binary", path, error), error);
    assert(!notices.addArtifact(manifest, "missing", path, error) && error.indexOf("No redistribution") >= 0);
    BundleAssetEntry[] separate;
    string report;
    assert(notices.finish(separate, report, error), error);
    assert(report.indexOf("--- A, B ---") >= 0 && report.indexOf("Unused") < 0);
    assert(report.indexOf("Shared license text") == report.lastIndexOf("Shared license text"));
    assert(separate.length == 1 && separate[0].relativeDestination == "SOURCE-TERMS.txt");
    assert(report.indexOf("See SOURCE-TERMS.txt.") >= 0 && report.indexOf("Keep this notice") < 0);
    write(path, "changed artifact");
    assert(!notices.addArtifact(manifest, "binary", path, error) && error.indexOf("do not match") >= 0);
}

// A bundle includes only the languages in use, and names the package to install for a missing one.
version (linux) unittest
{
    string cliExe = runfilePath("cli/bluelavacli");
    string work = buildPath(tempDir(), "bluelava-languages-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);
    string project = scriptProject(work, "python", "smoke.py", false, "def on_init(domain, entity, delta):\n    pass\n");
    string bundle = buildPath(work, "bundle");

    auto included = execute([cliExe, "build", project, "--headless", "--output", bundle]);
    assert(included.status == 0, included.output);
    assert(included.output.canFind("python runtime not included") && included.output.canFind("libpython"),
        included.output);
    assert(exists(buildPath(bundle, "lib", "libsulfur-embed-python.so.0")));
    assert(exists(buildPath(bundle, "libexec", "sulfur-embed-python-worker")));
    foreach (language; ["webassembly", "javascript", "java"])
    {
        assert(!exists(buildPath(bundle, "lib", "libsulfur-embed-" ~ language ~ ".so.0")));
        assert(!exists(buildPath(bundle, "libexec", "sulfur-embed-" ~ language ~ "-worker")));
    }

    auto unused = execute([cliExe, "build", project, "--headless", "--script-runtime", "java=" ~ work]);
    assert(unused.status == 1 && unused.output.canFind("the project does not use java"), unused.output);
    auto invalid = execute([cliExe, "build", project, "--headless", "--script-runtime", "python=" ~ work]);
    assert(invalid.status == 1 && invalid.output.canFind("is not a python runtime"), invalid.output);

    // Selecting languages decides what the bundle includes and what the game permits.
    write(buildPath(project, "project.json"), `{"scriptPolicy":{"python":{"enabled":false}}}`);
    string buildFolder = buildPath(project, "project", "game", "script", "source");
    mkdirRecurse(buildFolder);
    write(buildPath(buildFolder, "build.sh"), "exit 3\n");
    auto unselected = execute([cliExe, "build", project, "--headless", "--output", buildPath(work, "unselected")]);
    assert(unselected.status == 1 && unselected.output.canFind("scriptPolicy.python.enabled") &&
        !unselected.output.canFind("--dev-trust"), unselected.output);
    rmdirRecurse(buildFolder);
    write(buildPath(project, "project.json"),
        `{"scriptPolicy":{"python":{"enabled":true},"wasm":{"enabled":true},"java":{"enabled":false}}}`);
    auto selected = execute([cliExe, "build", project, "--headless", "--output", bundle]);
    assert(selected.status == 0 && selected.output.canFind("python, webassembly"), selected.output);
    assert(exists(buildPath(bundle, "libexec", "sulfur-embed-webassembly-worker")));
    assert(!exists(buildPath(bundle, "libexec", "sulfur-embed-java-worker")));
    remove(buildPath(project, "project.json"));

    // An API that the game's settings refuse is reported before the Player starts.
    string definition = buildPath(project, "project", "game", "script", "smoke.json");
    string original = readText(definition);
    write(definition, original.replace(`["domain"]`, `["domain","audio"]`));
    auto refused = execute([cliExe, "build", project, "--headless", "--output", bundle]);
    assert(refused.status == 0 && refused.output.canFind("requests the audio API") &&
        !refused.output.canFind("requests the domain API"), refused.output);
    write(definition, original);

    // The file does not have to exist: the build stops at the adapter that Sulfur does not provide.
    write(buildPath(project, "project", "game", "script", "smoke.json"),
        `{"identifier":"smoke","resource":"game://@script:smoke.py","language":"lua"}`);
    auto missing = execute([cliExe, "build", project, "--headless", "--output", buildPath(work, "missing")]);
    assert(missing.status == 1 && missing.output.canFind("bluelava-lua-linux-x86_64") &&
        missing.output.canFind("--script-sdk"), missing.output);
    assert(!exists(buildPath(work, "missing")));
}

// Opt-in: set BLUELAVA_TEST_JAVA_HOME to a Java 25 JDK. Java workers need Linux 7.0 or newer.
version (linux) unittest
{
    string javaHome = environment.get("BLUELAVA_TEST_JAVA_HOME", "");
    if (javaHome.length == 0)
    {
        return;
    }
    string cliExe = runfilePath("cli/bluelavacli");
    string work = buildPath(tempDir(), "bluelava-java-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);
    string project = scriptProject(work, "java", "Smoke.class", true, null);
    string source = buildPath(work, "Smoke.java");
    write(source, `public class Smoke {
    public static void on_init(long domain, long entity, long deltaNs) {}
    public static void on_update(long domain, long entity, long deltaNs) {
        throw new IllegalStateException("java gameplay callback ran");
    }
}
`);
    auto compiled = execute([buildPath(javaHome, "bin", "javac"), "--release", "25", "-d",
        buildPath(project, "project", "game", "script"), source]);
    assert(compiled.status == 0, compiled.output);

    string bundle = buildPath(work, "bundle");
    auto built = execute([cliExe, "build", project, "--headless", "--output", bundle,
        "--script-runtime", "java=" ~ javaHome]);
    assert(built.status == 0, built.output);
    assert(exists(buildPath(bundle, "libexec", "java", "legal", "java.base", "LICENSE")));

    // The callback's exception reaches the Player's output only if the bundled runtime ran it.
    auto ran = execute([buildPath(bundle, "smoke"), "--frames", "30"], ["PATH": work], Config.newEnv,
        size_t.max, work);
    assert(ran.status != 0 && ran.output.canFind("java gameplay callback ran"), ran.output);

    string withoutRuntime = buildPath(work, "system-runtime");
    auto rebuilt = execute([cliExe, "build", project, "--headless", "--output", withoutRuntime]);
    assert(rebuilt.status == 0, rebuilt.output);
    auto missing = execute([buildPath(withoutRuntime, "smoke"), "--frames", "2"], ["PATH": work], Config.newEnv,
        size_t.max, work);
    assert(missing.status != 0 &&
        missing.output.canFind("Install Java 25 and add it to PATH or set JAVA_HOME"), missing.output);
}

// Unit test for `parseVulkanInfo` output parsing.
unittest
{
    VulkanEnvironmentInfo vk;
    parseVulkanInfo("", vk);
    assert(vk.instanceVersion.length == 0 && vk.devices.length == 0 &&
        !vk.av1DecodeSupported && !vk.av1EncodeSupported && !vk.videoQueueSupported);

    string sample = `
Vulkan Instance Version: 1.4.341
    deviceName        = NVIDIA GeForce RTX 3080 Ti
    VK_KHR_video_decode_av1                       : extension revision 1
    VK_KHR_video_queue                            : extension revision 8
    deviceName        = llvmpipe (LLVM 22.1.2, 256 bits)
    deviceName        = NVIDIA GeForce RTX 3080 Ti
    VK_KHR_video_encode_av1                       : extension revision 1
`;
    parseVulkanInfo(sample, vk);
    assert(vk.instanceVersion == "1.4.341");
    assert(vk.devices == ["NVIDIA GeForce RTX 3080 Ti", "llvmpipe (LLVM 22.1.2, 256 bits)"]);
    assert(vk.av1DecodeSupported && vk.av1EncodeSupported && vk.videoQueueSupported);
}

// Unit and end-to-end tests for `bluelavacli new` and `bluelavacli info`.
unittest
{
    string work = buildPath(tempDir(), "bluelava-new-info-" ~ randomUUID().toString());
    mkdirRecurse(work);
    scope (exit) rmdirRecurse(work);

    // Reject invalid identifiers.
    string created;
    string err;
    assert(!scaffoldNewProject("", null, created, err));
    assert(!scaffoldNewProject(buildPath(work, "bad name"), null, created, err));
    assert(!scaffoldNewProject(work, null, created, err));

    // Direct scaffold test with special characters in display title.
    string directDir = buildPath(work, "escape-test");
    assert(scaffoldNewProject(directDir, `My "Cool" & <Game>`, created, err), err);
    assert(created == directDir);
    auto directProject = parseJSON(readText(buildPath(directDir, "project.json")));
    assert(directProject["projectIdentifier"].str == "escape-test");
    assert(directProject["displayName"].str == `My "Cool" & <Game>`);
    auto directManifest = parseJSON(readText(buildPath(directDir, "project", "game", "manifest.json")));
    assert(directManifest["title"].str == `My "Cool" & <Game>`);
    assert(readText(buildPath(directDir, "project", "game", "scene", "world.x3d"))
        .canFind(`My &quot;Cool&quot; &amp; &lt;Game&gt;`));
    assert(!scaffoldNewProject(directDir, "Again", created, err));

    // End-to-end CLI commands: new -> validate -> cook -> info.
    string cliExe = runfilePath("cli/bluelavacli");
    assert(exists(cliExe), "bluelavacli binary not found in runfiles");

    auto newMissing = execute([cliExe, "new"]);
    assert(newMissing.status == 2, newMissing.output);

    string newHelp = execute([cliExe, "help", "new"]).output;
    assert(newHelp.canFind("--title"), newHelp);
    string infoHelp = execute([cliExe, "help", "info"]).output;
    assert(infoHelp.canFind("Sulfur"), infoHelp);

    string cliProject = buildPath(work, "starter-game");
    auto newRes = execute([cliExe, "new", cliProject, "--title", "Starter Game"]);
    assert(newRes.status == 0, "new failed:\n" ~ newRes.output);
    assert(exists(buildPath(cliProject, "project.json")));
    assert(exists(buildPath(cliProject, "project", "game", "manifest.json")));
    assert(exists(buildPath(cliProject, "project", "game", "scene", "world.x3d")));
    assert(exists(buildPath(cliProject, "project", "game", "prefab", "world.json")));
    assert(exists(buildPath(cliProject, "project", "game", "ui", "main-menu.json")));
    assert(exists(buildPath(cliProject, "project", "game", "script", "game.json")));
    assert(exists(buildPath(cliProject, "project", "game", "script", "game.js")));
    assert(exists(buildPath(cliProject, "project", "game", "configuration", "defaults.json")));

    // A translator can edit the exported file outside the project and round-trip it.
    string catalogPath = buildPath(cliProject, "project", "game", "asset", "localization.json");
    auto extracted = execute([cliExe, "extract", cliProject]);
    assert(extracted.status == 0, extracted.output);
    auto catalog = parseJSON(readText(catalogPath));
    enum titleKey = "main-menu.title";
    assert(catalog["bindings"][titleKey]["location"].str.endsWith("#/root/children/0/text"));
    string translation = buildPath(work, "translated.json");
    catalog["locales"]["fr"] = parseJSON(`{"messages":{"main-menu.title":"Démarrer une nouvelle aventure extraordinaire"}}`);
    catalog["locales"]["ja"] = parseJSON(`{"messages":{"main-menu.title":"ゲームを始める"}}`);
    catalog["locales"]["ar"] = parseJSON(`{"rtl":true,"messages":{"main-menu.title":"ابدأ اللعبة 123"}}`);
    write(translation, catalog.toPrettyString());
    auto imported = execute([cliExe, "import-catalog", cliProject, "--catalog", translation]);
    assert(imported.status == 0, imported.output);
    assert(execute([cliExe, "extract", cliProject]).status == 0);
    auto again = parseJSON(readText(catalogPath));
    assert(again["locales"] == catalog["locales"]);
    again["locales"]["ja"]["messages"][titleKey] = "";
    again["locales"]["fr"]["messages"][titleKey] = "{wrong}";
    write(catalogPath, again.toPrettyString());
    auto invalid = execute([cliExe, "validate", cliProject]);
    assert(invalid.status != 0 && invalid.output.canFind("missing translation") &&
        invalid.output.canFind("placeholder mismatch"), invalid.output);
    write(catalogPath, catalog.toPrettyString());
    auto valRes = execute([cliExe, "validate", cliProject]);
    assert(valRes.status == 0, "validate on scaffolded project failed:\n" ~ valRes.output);

    auto cookRes = execute([cliExe, "cook", cliProject]);
    assert(cookRes.status == 0, "cook on scaffolded project failed:\n" ~ cookRes.output);
    assert(exists(buildPath(cliProject, "build", "content", "game", "starter-game", ".catalog.drw")));

    // The new project lists `headless`, so it runs headless unchanged.
    auto headlessRun = execute([cliExe, "run", cliProject, "--locale", "fr-CA", "--headless", "--frames", "5"]);
    assert(headlessRun.status == 0, "headless run of scaffolded project failed:\n" ~ headlessRun.output);

    auto selected = execute([cliExe, "run", cliProject, "--headless", "--domain", "world", "--frames", "3"]);
    assert(selected.status == 0 && selected.output.canFind("playtesting domain world (active)"), selected.output);
    auto missing = execute([cliExe, "run", cliProject, "--headless", "--domain", "missing", "--frames", "3"]);
    assert(missing.status != 0 && missing.output.canFind("Domain 'missing' is not runnable"), missing.output);

    // A scene the Player cannot load stops `validate`, `build` and `run`.
    string worldScene = buildPath(cliProject, "project", "game", "scene", "world.x3d");
    string starterScene = readText(worldScene);
    write(worldScene, starterScene.replace("</Scene>", "<Group DEF=\"Same\"/><Group DEF=\"Same\"/></Scene>"));
    foreach (arguments; [["validate", cliProject], ["build", cliProject, "--headless"],
        ["run", cliProject, "--locale", "fr-CA", "--headless", "--frames", "5"]])
    {
        auto brokenScene = execute([cliExe] ~ arguments);
        assert(brokenScene.status == 1 && brokenScene.output.canFind("scene/world.x3d") &&
            brokenScene.output.canFind("Invalid or duplicate DEF name (line 10)"), brokenScene.output);
    }
    assert(!exists(buildPath(cliProject, "bundle")));
    write(worldScene, starterScene);

    auto infoRes = execute([cliExe, "info", cliProject]);
    assert(infoRes.status == 0, "info failed:\n" ~ infoRes.output);
    assert(infoRes.output.canFind("starter-game"), infoRes.output);
    assert(infoRes.output.canFind("D Compilers (optional):"), infoRes.output);
    assert(infoRes.output.canFind("Sulfur SDK:"), infoRes.output);
    assert(infoRes.output.canFind("Wardrobe Bindings:"), infoRes.output);
    assert(infoRes.output.canFind("Vulkan & AV1:"), infoRes.output);
    assert(infoRes.output.canFind("Cross-compilation Toolchains (optional):"), infoRes.output);

    // Missing D compiler, vulkaninfo, and cross-compilation tools must NOT be an error.
    string[string] emptyPathEnv = [
        "PATH": work,
        "ANDROID_HOME": "",
        "ANDROID_SDK_ROOT": "",
        "ANDROID_NDK_HOME": "",
        "VULKAN_SDK": "",
    ];
    auto infoNoTools = execute([cliExe, "info", cliProject], emptyPathEnv, Config.none, size_t.max, work);
    assert(infoNoTools.status == 0, "info with empty PATH failed:\n" ~ infoNoTools.output);
    assert(infoNoTools.output.canFind("Neither ldc2 nor dmd found"), infoNoTools.output);
    assert(!infoNoTools.output.canFind("[missing]"), infoNoTools.output);

    // Explicitly passed invalid project path must exit non-zero.
    auto infoBadProj = execute([cliExe, "info", buildPath(work, "does-not-exist")]);
    assert(infoBadProj.status == 1, infoBadProj.output);
}

unittest
{
    import bluelava.cli.commands : runCli;
    string root = buildPath(tempDir(), "bluelava-cli-reimport-" ~ randomUUID().toString());
    scope (exit) rmdirRecurse(root);
    string game = buildPath(root, "project", "game");
    mkdirRecurse(buildPath(game, "scene"));
    write(buildPath(root, "project.json"), `{"projectIdentifier":"boat"}`);
    write(buildPath(game, "manifest.json"), `{"identifier":"boat"}`);
    string target = buildPath(game, "scene", "boat.obj");
    string source = buildPath(root, "design.obj");
    enum geometry = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n";
    write(target, geometry);
    write(source, "o Hull\n" ~ geometry);
    CliOptions options;
    string error;
    assert(parseCliOptions(["reimport", root, "@scene:boat.obj", source], options, error), error);
    auto result = runCli(options);
    assert(result == 0 && readText(target) == readText(source));
    write(source, "o Deck\n" ~ geometry);
    assert(parseCliOptions(["reimport", root, "@scene:boat.obj"], options, error), error);
    result = runCli(options);
    assert(result == 0 && readText(target) == readText(source));
    write(source, "broken");
    result = runCli(options);
    assert(result != 0 && readText(target) == "o Deck\n" ~ geometry);
}
