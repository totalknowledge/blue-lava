// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.dev_headless_main;

import bluelava.player.dev_cooking : cookDevelopmentProject;
import bluelava.player.headless_providers : registerHeadlessProviders;
import bluelava.player.options;
import bluelava.player.player : runPlayer;
import std.stdio : stderr, writeln;

int main(string[] arguments)
{
    PlayerOptions options;
    string error;
    if (!parsePlayerOptions!true(["--headless"] ~ arguments[1 .. $], options, error))
    {
        stderr.writeln("bluelava-player-dev-headless: ", error);
        stderr.writeln(playerUsage ~ playtestUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(playerUsage ~ playtestUsage);
        return 0;
    }
    return runPlayer(options, &registerHeadlessProviders, &cookDevelopmentProject);
}
