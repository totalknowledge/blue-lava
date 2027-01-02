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

/// A live instance as the run names it. Without an entity it names the domain.
struct LinkedKey
{
    ulong domain;
    ulong entity;
    uint generation;
}

struct LinkedInstance
{
    LinkedKey key;
    string text;
}

struct LinkedDomain
{
    ulong domain;
    string text;
    LinkedInstance[] instances;
}

/// One line about the selected instance. A line with a `property` can be chosen, to edit it or to read why not.
struct LinkedValue
{
    ulong id, parent;
    string text;
    bool branch;
    string component, property;
    string title, hint, input;
    bool editable;
}

/// What the run reports about its selection.
struct LinkedInspection
{
    LinkedKey key;
    string title, clock;
    LinkedValue[] values;
    /// The outcome of the last edit. The message is empty without one.
    string editedComponent, editedProperty, editMessage;
    bool editApplied;
}

/// How the connected run stands.
struct LinkedRun
{
    bool connected;
    /// Names this run, so that a command meant for it cannot reach the next one.
    string token;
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
    /// Live instances that match the filter, and how many more there are.
    LinkedDomain[] domains;
    size_t moreInstances;
    LinkedInspection inspection;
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
                if (auto token = "run" in value)
                    state.token = token.str;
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
            case "instances":
                LinkedDomain[] domains;
                foreach (domain; value["domains"].array)
                {
                    auto listed = LinkedDomain(domain["domain"].get!ulong, domain["text"].str);
                    foreach (instance; domain["instances"].array)
                        listed.instances ~= LinkedInstance(LinkedKey(listed.domain, instance["entity"].get!ulong,
                            instance["generation"].get!uint), instance["text"].str);
                    domains ~= listed;
                }
                state.moreInstances = value["more"].get!size_t;
                state.domains = domains;
                break;
            case "inspection":
                state.inspection = readInspection(value);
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

    private static LinkedInspection readInspection(JSONValue value)
    {
        LinkedInspection read;
        read.key = LinkedKey(value["domain"].get!ulong, value["entity"].get!ulong, value["generation"].get!uint);
        read.title = value["title"].str;
        read.clock = value["clock"].str;
        foreach (row; value["rows"].array)
        {
            LinkedValue line;
            line.id = row["id"].get!ulong;
            line.parent = row["parent"].get!ulong;
            line.text = row["text"].str;
            line.branch = row["branch"].boolean;
            if ("property" in row)
            {
                line.component = row["component"].str;
                line.property = row["property"].str;
                line.title = row["title"].str;
                line.hint = row["hint"].str;
                line.input = row["input"].str;
                line.editable = row["editable"].boolean;
            }
            read.values ~= line;
        }
        read.editedComponent = value["editedComponent"].str;
        read.editedProperty = value["editedProperty"].str;
        read.editApplied = value["editApplied"].boolean;
        read.editMessage = value["editMessage"].str;
        return read;
    }

    /// Asks for the live instances whose name or prefab contains `filter`, or for no more of them.
    bool inspect(bool on, string filter)
    {
        if (!on)
        {
            state.domains = null;
            state.moreInstances = 0;
            state.inspection = LinkedInspection.init;
        }
        return sendObject(["command": JSONValue("inspect"), "on": JSONValue(on), "filter": JSONValue(filter)]);
    }

    bool select(LinkedKey key)
    {
        return sendObject(withKey("select", key));
    }

    /// Asks the run to change a value of a live instance. The run checks it and reports the outcome.
    bool edit(LinkedKey key, string component, string property, string text)
    {
        auto command = withKey("edit", key);
        command["component"] = component;
        command["property"] = property;
        command["text"] = text;
        return sendObject(command);
    }

    private JSONValue[string] withKey(string command, LinkedKey key)
    {
        return ["command": JSONValue(command), "run": JSONValue(state.token), "domain": JSONValue(key.domain),
            "entity": JSONValue(key.entity), "generation": JSONValue(key.generation)];
    }

    private bool sendObject(JSONValue[string] command)
    {
        return state.connected && input !is null && input.sendLine(JSONValue(command).toString());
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

    // A command about an instance names the run that showed it.
    assert(!link.select(LinkedKey(2, 7, 3)) && input.lines.length == 3);
    cast(void) link.receive("\x1e{\"kind\":\"started\",\"version\":1,\"run\":\"first\"}\n" ~
        "\x1e{\"kind\":\"instances\",\"more\":4,\"domains\":[{\"domain\":2,\"text\":\"level\",\"instances\":[" ~
        "{\"entity\":7,\"generation\":3,\"text\":\"Crate\"}]}]}\n", changed);
    assert(link.run().domains[0].instances[0] == LinkedInstance(LinkedKey(2, 7, 3), "Crate"));
    assert(link.run().moreInstances == 4);
    assert(link.edit(LinkedKey(2, 7, 3), "body", "mass", "4"));
    auto sent = parseJSON(input.lines[$ - 1]);
    assert(sent["run"].str == "first" && sent["entity"].get!ulong == 7 && sent["text"].str == "4");
    // Another run does not take over what the last one showed.
    cast(void) link.receive("\x1e{\"kind\":\"started\",\"version\":1,\"run\":\"second\"}\n", changed);
    assert(link.run().domains.length == 0 && link.run().inspection == LinkedInspection.init);

    assert(scriptResource("project/game/script/field.js") == "game://@script:field.js");
    assert(scriptResource("game\\script\\ai\\guard.js") == "game://@script:ai/guard.js");
    assert(scriptResource("project/mod/storms/script/storm.js") == "storms://@script:storm.js");
    assert(scriptResource("project/game/scene/world.x3d") is null);
    assert(scriptName("game://@script:ai/guard.js") == "ai/guard.js");
}
