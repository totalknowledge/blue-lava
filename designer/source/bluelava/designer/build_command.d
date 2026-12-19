// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.build_command;

import std.file : exists, isFile;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName;
import std.string : strip;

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
/// and the directories an installed or `bazel-bin` layout puts it in.
struct CliSearch
{
    string explicitPath;
    string executablePath;
    string[] runfilesRoots;
}

bool findCliExecutable(const CliSearch search, out string path, out string error)
{
    if (search.explicitPath.length != 0)
    {
        if (!exists(search.explicitPath) || !isFile(search.explicitPath))
        {
            error = "the CLI executable '" ~ search.explicitPath ~ "' does not exist.";
            return false;
        }
        path = absolutePath(search.explicitPath);
        return true;
    }
    string[] candidates;
    foreach (root; search.runfilesRoots)
    {
        candidates ~= buildPath(root, "_main", "cli", cliExecutableName);
    }
    if (search.executablePath.length != 0)
    {
        string directory = dirName(search.executablePath);
        candidates ~= buildPath(directory, cliExecutableName);
        candidates ~= buildNormalizedPath(directory, "..", "cli", cliExecutableName);
        candidates ~= buildNormalizedPath(directory, "..", "bin", cliExecutableName);
    }
    foreach (candidate; candidates)
    {
        if (exists(candidate) && isFile(candidate))
        {
            path = absolutePath(candidate);
            return true;
        }
    }
    error = "unable to locate '" ~ cliExecutableName ~ "'. Build //cli:bluelavacli or pass --cli PATH.";
    return false;
}

enum DesignerCommand
{
    run,
    build,
    clean,
}

/// The choices the Designer passes to `bluelavacli run`, `build`, or `clean`.
struct DesignerCommandRequest
{
    DesignerCommand command;
    string projectPath;
    string outputPath;
    bool headless;
    bool forceRecook;
    bool devTrust;
    bool noScripts;
    string[] allowMods;
    string[] denyMods;
}

/// The command line for Run, Build, or Clean.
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
        if (request.noScripts)
        {
            arguments ~= "--no-scripts";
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
