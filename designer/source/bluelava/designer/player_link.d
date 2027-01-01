// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Designer's side of a run with the Designer overlay. The Player writes its state between the lines the game
/// prints, and reads commands from its standard input.
module bluelava.designer.player_link;

import std.algorithm.iteration : filter;
import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : array, replace, split;
import std.conv : to;
import std.json : JSONValue, parseJSON;
import std.string : indexOf;

/// Passes commands to the program that runs.
interface RunInput
{
    bool sendLine(string line);
}

/// A line of a script, named as the Player names it, such as `game://@script:player.js`.
struct ScriptBreakpoint
{
    string resource;
    int line;
}

/// How the connected run stands.
struct LinkedRun
{
    bool connected;
    bool paused;
    ulong steps;
    /// A script stopped at a breakpoint or after a step.
    bool stopped;
    string resource;
    int line;
    bool capturing;
    size_t frames, selected;
    ulong frame;
    string[] breakdown;
    string notice;
    /// Why each script that cannot stop at breakpoints cannot.
    string[string] unsupported;
}

final class PlayerLink
{
    private enum char mark = '\x1e';
    private RunInput input;
    private LinkedRun state;
    private string pending;
    private bool inState;
    /// Kept between runs, for as long as the Designer is open.
    private ScriptBreakpoint[] breakpoints_;

    this(RunInput input)
    {
        this.input = input;
    }

    ref const(LinkedRun) run() const
    {
        return state;
    }

    const(ScriptBreakpoint)[] breakpoints() const
    {
        return breakpoints_;
    }

    /// The lines of `resource` with a breakpoint.
    int[] breakpointLines(string resource) const
    {
        int[] lines;
        foreach (breakpoint; breakpoints_)
            if (breakpoint.resource == resource)
                lines ~= breakpoint.line;
        return lines;
    }

    /// Forgets the last run. Breakpoints stay for the next one.
    void reset()
    {
        state = LinkedRun.init;
        pending = null;
        inState = false;
    }

    void forgetBreakpoints()
    {
        breakpoints_ = null;
    }

    /// Takes the state out of what the program wrote and returns the rest. `changed` is whether the state changed.
    string receive(const(char)[] text, out bool changed)
    {
        string shown;
        while (text.length != 0)
        {
            const ptrdiff_t end = text.indexOf(inState ? '\n' : mark);
            const(char)[] part = end < 0 ? text : text[0 .. end];
            if (inState)
                pending ~= part;
            else
                shown ~= part;
            if (end < 0)
                break;
            text = text[end + 1 .. $];
            if (inState)
            {
                changed = update(pending) || changed;
                pending = null;
            }
            inState = !inState;
        }
        return shown;
    }

    private bool update(string line)
    {
        try
        {
            auto value = parseJSON(line);
            switch (value["kind"].str)
            {
            case "started":
                state = LinkedRun.init;
                state.connected = true;
                sendBreakpoints();
                break;
            case "run":
                state.paused = value["paused"].boolean;
                state.steps = value["steps"].get!ulong;
                state.stopped = value["stopped"].boolean;
                state.resource = state.stopped ? value["resource"].str : null;
                state.line = state.stopped ? value["line"].get!int : 0;
                state.notice = value["notice"].str;
                break;
            case "scripts":
                state.unsupported = null;
                foreach (script; value["scripts"].array)
                    if (script["unsupported"].str.length != 0)
                        state.unsupported[script["resource"].str] = script["unsupported"].str;
                break;
            case "breakpoints":
                breakpoints_ = null;
                foreach (breakpoint; value["breakpoints"].array)
                    breakpoints_ ~= ScriptBreakpoint(breakpoint["resource"].str, breakpoint["line"].get!int);
                break;
            case "capture":
                state.capturing = value["capturing"].boolean;
                state.frames = value["frames"].get!size_t;
                state.breakdown = null;
                if ("breakdown" in value)
                {
                    state.selected = value["selected"].get!size_t;
                    state.frame = value["frame"].get!ulong;
                    foreach (row; value["breakdown"].array) state.breakdown ~= row.str;
                }
                break;
            case "ended":
                state = LinkedRun.init;
                break;
            default:
                return false;
            }
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// Sends a command without arguments, such as `pause`.
    bool send(string command)
    {
        return state.connected && input !is null && input.sendLine(JSONValue(["command": command]).toString());
    }

    /// Sets or clears a breakpoint. A run answers with the line it took, which can be a later one.
    void toggleBreakpoint(string resource, int line)
    {
        const breakpoint = ScriptBreakpoint(resource, line);
        const bool set = !breakpoints_.canFind(breakpoint);
        if (state.connected && input !is null)
        {
            cast(void) input.sendLine(JSONValue(["command": JSONValue("breakpoint"), "resource": JSONValue(resource),
                "line": JSONValue(line), "set": JSONValue(set)]).toString());
            return;
        }
        breakpoints_ = set ? breakpoints_ ~ breakpoint : breakpoints_.filter!(each => each != breakpoint).array;
        breakpoints_.sort!((a, b) => a.resource == b.resource ? a.line < b.line : a.resource < b.resource);
    }

    private void sendBreakpoints()
    {
        JSONValue[] list;
        foreach (breakpoint; breakpoints_)
            list ~= JSONValue(["resource": JSONValue(breakpoint.resource), "line": JSONValue(breakpoint.line)]);
        if (input !is null)
            cast(void) input.sendLine(JSONValue(["command": JSONValue("breakpoints"),
                "breakpoints": JSONValue(list)]).toString());
    }
}

/// The name a running game has for a script file of the project, such as `game://@script:player.js` for
/// `project/game/script/player.js`, or null for a file that is not a script of a package.
string scriptResource(string relative)
{
    auto parts = relative.replace("\\", "/").split("/");
    if (parts.length > 1 && parts[0] == "project")
        parts = parts[1 .. $];
    if (parts.length >= 3 && parts[0] == "game" && parts[1] == "script")
        return "game://@script:" ~ joinPath(parts[2 .. $]);
    if (parts.length >= 4 && (parts[0] == "mod" || parts[0] == "expansion") && parts[2] == "script")
        return parts[1] ~ "://@script:" ~ joinPath(parts[3 .. $]);
    return null;
}

private string joinPath(const string[] parts)
{
    string path;
    foreach (part; parts)
        path ~= (path.length == 0 ? "" : "/") ~ part;
    return path;
}

/// The name of a script for a message, such as `player.js`.
string scriptName(string resource)
{
    const ptrdiff_t at = resource.indexOf("@script:");
    return at < 0 ? resource : resource[at + "@script:".length .. $];
}

unittest
{
    static final class Recorder : RunInput
    {
        string[] lines;
        bool sendLine(string line)
        {
            lines ~= line;
            return true;
        }
    }

    auto input = new Recorder;
    auto link = new PlayerLink(input);
    bool changed;
    assert(!link.send("pause") && input.lines.length == 0);
    link.toggleBreakpoint("game://@script:a.js", 9);
    link.toggleBreakpoint("game://@script:a.js", 4);
    assert(link.breakpointLines("game://@script:a.js") == [4, 9]);

    // State can arrive in pieces and between the lines of the game.
    assert(link.receive("hello\n\x1e{\"kind\":\"star", changed) == "hello\n" && !changed);
    assert(link.receive("ted\",\"version\":1}\nworld\n", changed) == "world\n" && changed);
    assert(link.run().connected && input.lines.length == 1);
    assert(parseJSON(input.lines[0])["breakpoints"].array.length == 2);
    assert(link.receive("\x1e{\"kind\":\"run\",\"paused\":true,\"steps\":2,\"stopped\":true,\"resource\":" ~
        "\"game://@script:a.js\",\"line\":4,\"notice\":\"\"}\n\x1e{\"kind\":\"breakpoints\",\"breakpoints\":[" ~
        "{\"resource\":\"game://@script:a.js\",\"line\":5}]}\n", changed).length == 0 && changed);
    assert(link.run().paused && link.run().stopped && link.run().line == 4 && link.run().steps == 2);
    assert(link.breakpointLines("game://@script:a.js") == [5]);

    // A connected run decides about its breakpoints.
    link.toggleBreakpoint("game://@script:a.js", 5);
    assert(link.breakpoints().length == 1 && parseJSON(input.lines[1])["set"].boolean == false);
    assert(link.send("resume") && parseJSON(input.lines[2])["command"].str == "resume");
    assert(link.receive("\x1e{broken\n\x1e{\"kind\":\"ended\"}\n", changed).length == 0);
    assert(!link.run().connected && !link.run().paused && link.breakpoints().length == 1);

    assert(scriptResource("project/game/script/field.js") == "game://@script:field.js");
    assert(scriptResource("game\\script\\ai\\guard.js") == "game://@script:ai/guard.js");
    assert(scriptResource("project/mod/storms/script/storm.js") == "storms://@script:storm.js");
    assert(scriptResource("project/game/scene/world.x3d") is null);
    assert(scriptName("game://@script:ai/guard.js") == "ai/guard.js");
}
