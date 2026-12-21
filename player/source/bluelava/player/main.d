// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.main;

import bluelava.core.standard_streams : connectStandardStreams;
import bluelava.player.options;
import bluelava.player.player : runPlayer;
import bluelava.player.providers : registerLinkedProviders;
import std.stdio : stderr, writeln;

int main(string[] arguments)
{
    connectStandardStreams();
    PlayerOptions options;
    string error;
    if (!parsePlayerOptions(arguments[1 .. $], options, error))
    {
        stderr.writeln("bluelava-player: ", error);
        stderr.writeln(playerUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(playerUsage);
        return 0;
    }
    return runPlayer(options, &registerLinkedProviders);
}
