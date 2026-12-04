// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.options;

import bluelava.modules.input.api : inputCapability;
import bluelava.modules.ui.api : uiCapability;
import bluelava.modules.window.api : windowCapability;
import std.algorithm.searching : findSplit;
import std.conv : ConvException, to;

enum playerUsage = `Usage: bluelava-player [options]

  --headless                 Run without client capabilities.
  --frames N                 Stop after N runtime ticks.
  --title TEXT               Window title.
  --size WIDTHxHEIGHT        Window size in logical pixels.
  --capability ID            Request a capability. Repeat for more. Replaces the default set.
  --provider CAPABILITY=ID   Use module ID to provide CAPABILITY.
  --help                     Show this help.`;

immutable string[] defaultClientCapabilities = [windowCapability, inputCapability, uiCapability];

struct PlayerOptions
{
    bool showHelp;
    bool headless;
    ulong frames;
    string title = "Blue Lava Player";
    uint width = 1280;
    uint height = 720;
    string[] capabilities;
    string[string] providers;
}

const(string)[] requestedCapabilities(const PlayerOptions options)
{
    if (options.capabilities.length != 0)
        return options.capabilities;
    return options.headless ? [] : defaultClientCapabilities;
}

bool parsePlayerOptions(const string[] arguments, out PlayerOptions options, out string error)
{
    for (size_t index = 0; index < arguments.length; ++index)
    {
        string argument = arguments[index];
        if (argument == "--help")
        {
            options.showHelp = true;
            continue;
        }
        if (argument == "--headless")
        {
            options.headless = true;
            continue;
        }

        if (argument != "--frames" && argument != "--title" && argument != "--size" &&
            argument != "--capability" && argument != "--provider")
        {
            error = "Unknown option '" ~ argument ~ "'.";
            return false;
        }
        if (index + 1 >= arguments.length)
        {
            error = "Option '" ~ argument ~ "' requires a value.";
            return false;
        }
        string value = arguments[++index];

        try
        {
            if (argument == "--frames")
            {
                options.frames = value.to!ulong;
                if (options.frames == 0)
                {
                    error = "--frames must be greater than zero.";
                    return false;
                }
            }
            else if (argument == "--title")
            {
                options.title = value;
            }
            else if (argument == "--size")
            {
                auto parts = value.findSplit("x");
                if (parts[1].length == 0)
                {
                    error = "--size must look like 1280x720.";
                    return false;
                }
                options.width = parts[0].to!uint;
                options.height = parts[2].to!uint;
                if (options.width == 0 || options.height == 0)
                {
                    error = "--size dimensions must be greater than zero.";
                    return false;
                }
            }
            else if (argument == "--capability")
            {
                if (value.length == 0)
                {
                    error = "--capability requires an identifier.";
                    return false;
                }
                options.capabilities ~= value;
            }
            else
            {
                auto parts = value.findSplit("=");
                if (parts[0].length == 0 || parts[1].length == 0 || parts[2].length == 0)
                {
                    error = "--provider must look like bluelava.window=bluelava.window.sulfur.";
                    return false;
                }
                options.providers[parts[0]] = parts[2];
            }
        }
        catch (ConvException)
        {
            error = "Option '" ~ argument ~ "' has an invalid value '" ~ value ~ "'.";
            return false;
        }
    }
    return true;
}
