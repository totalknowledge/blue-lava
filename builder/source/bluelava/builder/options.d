// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.builder.options;

import std.conv : ConvException, to;

enum builderUsage = `Usage: bluelava-builder [project] [options]

Opens the Blue Lava Designer window. The project list reads <blue-lava>/projects
unless a different projects directory has been saved. A project path on the
command line opens that project and adds it to the list. The Build menu
runs, builds, or cleans the open project and shows the command output.

Options:
  --project PATH                Project to open when the window starts.
  --cli PATH                    Use an explicit bluelavacli executable.
  --resources PATH              Override the built-in resources directory.
  --width PIXELS                Initial window width (default 1152).
  --height PIXELS               Initial window height (default 768).
  --frames N                    Stop after N runtime ticks.
  --help, -h                    Show this help.`;

struct BuilderOptions
{
    string projectPath;
    string cliExecutable;
    string resourceRoot;
    uint width = 1152;
    uint height = 768;
    ulong frames;
    bool showHelp;
}

bool parseBuilderOptions(const string[] arguments, out BuilderOptions options, out string error)
{
    bool hasProject;
    for (size_t index = 0; index < arguments.length; ++index)
    {
        string argument = arguments[index];
        if (argument == "--help" || argument == "-h")
        {
            options.showHelp = true;
            return true;
        }
        if (argument.length == 0 || argument[0] != '-')
        {
            if (hasProject)
            {
                error = "unexpected extra positional argument '" ~ argument ~ "'.";
                return false;
            }
            options.projectPath = argument;
            hasProject = true;
            continue;
        }
        if (argument != "--project" && argument != "--cli" && argument != "--resources" &&
            argument != "--width" && argument != "--height" && argument != "--frames")
        {
            error = "unknown option '" ~ argument ~ "'.";
            return false;
        }
        if (index + 1 >= arguments.length || arguments[index + 1].length == 0)
        {
            error = argument ~ " requires a value.";
            return false;
        }
        string value = arguments[++index];
        switch (argument)
        {
            case "--project":
                if (hasProject)
                {
                    error = "the project is given more than once.";
                    return false;
                }
                options.projectPath = value;
                hasProject = true;
                break;
            case "--cli":
                options.cliExecutable = value;
                break;
            case "--resources":
                options.resourceRoot = value;
                break;
            case "--width":
                if (!parsePositive(value, options.width))
                {
                    error = "--width requires a positive whole number.";
                    return false;
                }
                break;
            case "--height":
                if (!parsePositive(value, options.height))
                {
                    error = "--height requires a positive whole number.";
                    return false;
                }
                break;
            default:
                if (!parsePositive(value, options.frames))
                {
                    error = "--frames requires a positive whole number.";
                    return false;
                }
                break;
        }
    }
    return true;
}

private bool parsePositive(T)(string text, out T value)
{
    try
    {
        value = text.to!T;
    }
    catch (ConvException)
    {
        return false;
    }
    return value != 0;
}
