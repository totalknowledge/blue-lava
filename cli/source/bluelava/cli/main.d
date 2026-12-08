// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.main;

import bluelava.cli.commands : runCli;
import bluelava.cli.options : globalUsage, parseCliOptions, CliOptions;
import std.stdio : stderr;

int main(string[] arguments)
{
    CliOptions options;
    string error;
    if (!parseCliOptions(arguments[1 .. $], options, error))
    {
        stderr.writeln("bluelavacli: ", error);
        stderr.writeln(globalUsage);
        return 2;
    }
    return runCli(options);
}
