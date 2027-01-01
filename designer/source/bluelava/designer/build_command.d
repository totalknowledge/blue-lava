// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.build_command;

import std.algorithm.searching : endsWith;
import std.file : exists, getcwd, isFile, readText;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName;
import std.string : indexOf, lineSplitter, strip;

enum cliExecutableName = "bluelavacli";

/// The choices the Designer window passes to `bluelavacli build`.
struct BundleBuildRequest
{
    string projectPath;
    string outputPath;
    bool headless;
    bool forceRecook;
    bool devTrust;
}

/// Where to look for `bluelavacli`: an explicit path, the Bazel runfiles of this executable,
/// the Windows runfiles manifest, and the directories an installed or `bazel-bin` layout puts it in.
struct CliSearch
{
    string explicitPath;
    string executablePath;
    string[] runfilesRoots;
    string[] runfilesManifests;
}

/// Bazel names Windows executables with a `.exe` suffix. Linux keeps the bare name.
string[] cliExecutableFileNames()
{
    version (Windows)
    {
        return [cliExecutableName, cliExecutableName ~ ".exe"];
    }
    else
    {
        return [cliExecutableName];
    }
}

private bool takeExistingFile(string candidate, out string path)
{
    if (candidate.length != 0 && exists(candidate) && isFile(candidate))
    {
        path = absolutePath(candidate);
        return true;
    }
    return false;
}

private bool findManifestFile(string manifest, string runfilesPath, out string path)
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
            if (separator <= 0 || line[0 .. separator] != runfilesPath)
            {
                continue;
            }
            string target = line[separator + 1 .. $].strip;
            if (takeExistingFile(target, path))
            {
                return true;
            }
        }
    }
    catch (Exception)
    {
    }
    return false;
}

bool findCliExecutable(const CliSearch search, out string path, out string error)
{
    if (search.explicitPath.length != 0)
    {
        if (takeExistingFile(search.explicitPath, path))
        {
            return true;
        }
        version (Windows)
        {
            if (!search.explicitPath.endsWith(".exe") && takeExistingFile(search.explicitPath ~ ".exe", path))
            {
                return true;
            }
        }
        error = "the CLI executable '" ~ search.explicitPath ~ "' does not exist.";
        return false;
    }
    string[] candidates;
    foreach (root; search.runfilesRoots)
    {
        foreach (name; cliExecutableFileNames())
        {
            candidates ~= buildPath(root, "_main", "cli", name);
        }
    }
    if (search.executablePath.length != 0)
    {
        string directory = dirName(search.executablePath);
        foreach (name; cliExecutableFileNames())
        {
            candidates ~= buildPath(directory, name);
            candidates ~= buildNormalizedPath(directory, "..", "cli", name);
            candidates ~= buildNormalizedPath(directory, "..", "bin", name);
        }
    }
    try
    {
        string directory = getcwd();
        foreach (_; 0 .. 6)
        {
            foreach (name; cliExecutableFileNames())
            {
                candidates ~= buildNormalizedPath(directory, "bazel-bin", "cli", name);
                candidates ~= buildNormalizedPath(directory, "cli", name);
            }
            string parent = dirName(directory);
            if (parent == directory)
            {
                break;
            }
            directory = parent;
        }
    }
    catch (Exception)
    {
    }
    foreach (candidate; candidates)
    {
        if (takeExistingFile(candidate, path))
        {
            return true;
        }
    }
    foreach (manifest; search.runfilesManifests)
    {
        foreach (name; cliExecutableFileNames())
        {
            if (findManifestFile(manifest, "_main/cli/" ~ name, path))
            {
                return true;
            }
        }
    }
    error = "unable to locate '" ~ cliExecutableName ~ "'. Build //cli:bluelavacli or pass --cli PATH.";
    return false;
}

enum DesignerCommand
{
    run,
    build,
    package_,
    clean,
}

/// The choices the Designer passes to `bluelavacli run`, `build`, `package`, or `clean`.
struct DesignerCommandRequest
{
    DesignerCommand command;
    string projectPath;
    string outputPath;
    bool headless;
    bool forceRecook;
    bool devTrust;
    bool noScripts;
    /// `run` only: the scripts were just built, so do not build them again.
    bool noScriptBuild;
    string[] allowMods;
    string[] denyMods;
    /// `package` only: format names, the folder for finished packages, and where to look for tools.
    string[] packageFormats;
    string packageOutputPath;
    string[] toolDirectories;
    bool packageWithoutBuild;
    string preset;
    bool allPresets;
    string runDomain;
    string runInterface;
    /// Run with the overlay and connect this Designer to it.
    bool designerOverlay;
}

/// The command line for Run, Build, Package, or Clean.
bool designerCommandArguments(string cliExecutable, const DesignerCommandRequest request,
    out string[] arguments, out string error)
{
    string project = request.projectPath.strip;
    if (project.length == 0)
    {
        error = "choose a project folder before building.";
        return false;
    }
    string verb;
    final switch (request.command)
    {
        case DesignerCommand.run:
            verb = "run";
            break;
        case DesignerCommand.build:
            verb = "build";
            break;
        case DesignerCommand.package_:
            verb = "package";
            break;
        case DesignerCommand.clean:
            verb = "clean";
            break;
    }
    arguments = [cliExecutable, verb, buildNormalizedPath(absolutePath(project))];
    string output = request.outputPath.strip;
    if (request.command == DesignerCommand.clean)
    {
        if (output.length != 0)
        {
            arguments ~= ["--output", buildNormalizedPath(absolutePath(output))];
        }
        return true;
    }
    if (request.command == DesignerCommand.build && output.length != 0)
    {
        arguments ~= ["--output", buildNormalizedPath(absolutePath(output))];
    }
    if (request.command == DesignerCommand.package_)
    {
        if (request.allPresets)
            arguments ~= "--all-presets";
        else if (request.preset.length)
            arguments ~= ["--preset", request.preset];
        else
        {
            foreach (format; request.packageFormats)
                arguments ~= ["--format", format];
            arguments ~= ["--output", buildNormalizedPath(absolutePath(request.packageOutputPath))];
            if (output.length != 0)
                arguments ~= ["--bundle", buildNormalizedPath(absolutePath(output))];
        }
        foreach (directory; request.toolDirectories)
        {
            arguments ~= ["--tool-path", directory];
        }
        if (request.packageWithoutBuild)
        {
            arguments ~= "--no-build";
        }
    }
    if (request.headless)
    {
        arguments ~= "--headless";
    }
    if (request.forceRecook)
    {
        arguments ~= "--force";
    }
    if (request.devTrust)
    {
        arguments ~= "--dev-trust";
    }
    if (request.command == DesignerCommand.run)
    {
        if (request.designerOverlay)
        {
            if (request.headless)
            {
                error = "Turn off Headless to run with the Designer overlay.";
                return false;
            }
            arguments ~= ["--designer-overlay", "--designer-link"];
        }
        if (request.runDomain.length && request.runInterface.length)
        {
            error = "Choose one domain or one interface to run.";
            return false;
        }
        if (request.runDomain.length)
            arguments ~= ["--domain", request.runDomain];
        if (request.runInterface.length)
        {
            if (request.headless)
            {
                error = "Turn off Headless to playtest an interface.";
                return false;
            }
            arguments ~= ["--interface", request.runInterface];
        }
        if (request.noScripts)
        {
            arguments ~= "--no-scripts";
        }
        if (request.noScriptBuild)
        {
            arguments ~= "--no-script-build";
        }
        foreach (id; request.allowMods)
        {
            arguments ~= ["--allow-mod", id];
        }
        foreach (id; request.denyMods)
        {
            arguments ~= ["--deny-mod", id];
        }
    }
    return true;
}

/// The command line that repeats `bluelavacli build` for the request.
bool bundleBuildArguments(string cliExecutable, const BundleBuildRequest request,
    out string[] arguments, out string error)
{
    DesignerCommandRequest command;
    command.command = DesignerCommand.build;
    command.projectPath = request.projectPath;
    command.outputPath = request.outputPath;
    command.headless = request.headless;
    command.forceRecook = request.forceRecook;
    command.devTrust = request.devTrust;
    return designerCommandArguments(cliExecutable, command, arguments, error);
}
