// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module windows_launcher;

import std.file : thisExePath;
import std.path : baseName, buildNormalizedPath, dirName;
import std.process : spawnProcess, wait;
import std.stdio : stderr;

int main(string[] args)
{
    version (BlueLavaGuiLauncher)
    {
        import bluelava.core.standard_streams : connectStandardStreams;
        connectStandardStreams();
    }
    string self = thisExePath();
    args[0] = buildNormalizedPath(dirName(self), "..", "lib", baseName(self));
    try
    {
        return wait(spawnProcess(args));
    }
    catch (Exception ex)
    {
        stderr.writeln("Unable to launch ", args[0], ": ", ex.msg);
        return 1;
    }
}
