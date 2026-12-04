// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.headless_main;

import bluelava.player.options;
import bluelava.player.player : runPlayer;
import std.stdio : stderr, writeln;

/// Standalone headless Player. It links no client modules and always runs in the headless
/// execution environment, so it suits dedicated simulation hosts without a display.
int main(string[] arguments)
{
    PlayerOptions options;
    string error;
    if (!parsePlayerOptions(arguments[1 .. $], options, error))
    {
        stderr.writeln("bluelava-player-headless: ", error);
        stderr.writeln(playerUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(playerUsage);
        return 0;
    }
    options.headless = true;
    return runPlayer(options);
}
