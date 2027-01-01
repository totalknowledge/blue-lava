// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.dev_main;

import bluelava.core.standard_streams : connectStandardStreams;
import bluelava.player.dev_cooking : cookDevelopmentProject;
import bluelava.player.development.overlay : createDesignerOverlay, renderMovieUi;
import bluelava.player.development.movie : drawMovieUi;
import bluelava.player.development.session : developmentOverlayFactory;
import bluelava.player.options;
import bluelava.player.player : runPlayer;
import bluelava.player.providers : registerLinkedProviders;
import std.stdio : stderr, writeln;

int main(string[] arguments)
{
    connectStandardStreams();
    PlayerOptions options;
    string error;
    if (!parsePlayerOptions!true(arguments[1 .. $], options, error))
    {
        stderr.writeln("bluelava-player-dev: ", error);
        stderr.writeln(playerUsage ~ playtestUsage);
        return 2;
    }
    if (options.showHelp)
    {
        writeln(playerUsage ~ playtestUsage);
        return 0;
    }
    drawMovieUi = &renderMovieUi;
    developmentOverlayFactory = &createDesignerOverlay;
    return runPlayer(options, &registerLinkedProviders, &cookDevelopmentProject);
}
