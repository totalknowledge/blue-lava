// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Connects a development Player to the Designer that started it. Commands arrive on standard input and the
/// state leaves on standard output, one JSON object a line. Each line of state starts with a control character,
/// so the Designer can tell it from what the game prints.
module bluelava.player.development.link;

import bluelava.player.development.debugger : ScriptStep;
import bluelava.player.development.inspector : InstanceKey;
import bluelava.player.development.profile : FrameCapture;
import bluelava.player.development.session : DevelopmentSession;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : MonoTime, msecs;
import std.conv : to;
import std.json : JSONType, JSONValue, parseJSON;
import std.stdio : stdout;
import std.string : indexOf;

/// Starts each line of state.
enum char linkMark = '\x1e';
enum linkVersion = 1;
/// The most instances sent at once.
private enum size_t maximumInstances = 2_000;
private enum size_t maximumCommandLength = 64 * 1_024;

final class DesignerLink
{
    private DevelopmentSession session;
    private string[string] sent;
    private ulong seen;
    private MonoTime refreshed;
    private bool closed;

    this(DevelopmentSession session)
    {
        this.session = session;
        commandReader();
        JSONValue start = ["version": JSONValue(linkVersion), "overlay": JSONValue(session.request.overlay)];
        send("started", start);
    }

    /// Carries out the commands that arrived and sends what changed.
    void refresh()
    {
        foreach (line; takeCommands())
            execute(session, line);
        const now = MonoTime.currTime;
        if (closed || session.revision() == seen || now - refreshed < 50.msecs)
            return;
        seen = session.revision();
        refreshed = now;
        send("run", describeRun(session));
        send("scripts", describeScripts(session));
        send("breakpoints", describeBreakpoints(session));
        send("instances", describeInstances(session));
        send("instance", describeInstance(session));
        send("capture", describeCapture(session));
    }

    void close()
    {
        if (closed)
            return;
        send("ended", JSONValue.emptyObject);
        closed = true;
    }

    private void send(string kind, JSONValue value)
    {
        value["kind"] = JSONValue(kind);
        string text = value.toString();
        if (auto last = kind in sent)
            if (*last == text)
                return;
        sent[kind] = text;
        try
        {
            stdout.write(linkMark, text, "\n");
            stdout.flush();
        }
        catch (Exception)
        {
            // The Designer is gone. The game goes on.
            closed = true;
        }
    }
}

private __gshared Mutex commandMutex;
private __gshared string[] commandLines;

/// Reads commands on a thread of its own, which ends with the process or with its input.
private void commandReader()
{
    commandMutex = new Mutex;
    commandLines = null;
    auto reader = new Thread({
        char[4_096] block;
        char[] pending;
        size_t count;
        while ((count = readInput(block[])) != 0)
        {
            pending ~= block[0 .. count];
            ptrdiff_t end;
            while ((end = pending.indexOf('\n')) >= 0)
            {
                synchronized (commandMutex)
                    commandLines ~= pending[0 .. end].idup;
                pending = pending[end + 1 .. $];
            }
            if (pending.length > maximumCommandLength)
                break;
        }
    });
    reader.isDaemon = true;
    reader.start();
}

/// Waits for input without the C library's lock on the stream, which the process takes when it exits.
private size_t readInput(char[] buffer)
{
    version (Windows)
    {
        import core.sys.windows.winbase : GetStdHandle, ReadFile, STD_INPUT_HANDLE;

        uint count;
        return ReadFile(GetStdHandle(STD_INPUT_HANDLE), buffer.ptr, cast(uint) buffer.length, &count, null) ? count
            : 0;
    }
    else
    {
        import core.stdc.errno : EINTR, errno;
        import core.sys.posix.unistd : read;

        ptrdiff_t count;
        do
            count = read(0, buffer.ptr, buffer.length);
        while (count < 0 && errno == EINTR);
        return count > 0 ? count : 0;
    }
}

private string[] takeCommands()
{
    synchronized (commandMutex)
    {
        auto taken = commandLines;
        commandLines = null;
        return taken;
    }
}

/// Carries out one command of a connected Designer. Unknown and broken commands do nothing.
void execute(DevelopmentSession session, string line)
{
    try
    {
        auto command = parseJSON(line);
        switch (command["command"].str)
        {
        case "pause":
            session.pause();
            break;
        case "resume":
            session.resume();
            break;
        case "step":
            session.stepSimulation();
            break;
        case "continue":
            session.continueScript(ScriptStep.resume);
            break;
        case "stepInto":
            session.continueScript(ScriptStep.into);
            break;
        case "stepOver":
            session.continueScript(ScriptStep.over);
            break;
        case "stop":
            session.stopGame();
            break;
        case "breakpoint":
            session.scripts().setBreakpoint(command["resource"].str, command["line"].get!int, command["set"].boolean);
            session.changed();
            break;
        case "select":
            session.select(InstanceKey(command["domain"].get!ulong, command["entity"].get!ulong,
                command["generation"].get!uint));
            break;
        case "captureStart":
            session.startCapture();
            break;
        case "captureStop":
            session.stopCapture();
            break;
        case "captureExport":
            session.exportCapture();
            break;
        case "frame":
            session.selectFrame(command["frame"].get!ulong);
            break;
        default:
        }
    }
    catch (Exception) {}
}

private JSONValue describeRun(DevelopmentSession session)
{
    JSONValue run = ["paused": JSONValue(session.paused()), "stopped": JSONValue(session.scripts().stopped()),
        "steps": JSONValue(session.simulation().stepCount()), "notice": JSONValue(session.notice())];
    if (!session.scripts().stopped())
        return run;
    auto stop = &session.scripts().stop();
    run["resource"] = stop.program.resource;
    run["line"] = stop.line;
    JSONValue[] stack, locals, script;
    foreach (frame; stop.stack)
        stack ~= JSONValue(["function": JSONValue(frame.functionName), "line": JSONValue(frame.line)]);
    foreach (variable; stop.locals)
        locals ~= JSONValue([variable.name, variable.value]);
    foreach (variable; stop.script)
        script ~= JSONValue([variable.name, variable.value]);
    run["stack"] = stack;
    run["locals"] = locals;
    run["script"] = script;
    return run;
}

private JSONValue describeScripts(DevelopmentSession session)
{
    JSONValue[] list;
    foreach (program; session.scripts().loadedPrograms())
        list ~= JSONValue(["resource": JSONValue(program.resource), "language": JSONValue(program.language),
            "unsupported": JSONValue(program.unsupported)]);
    return JSONValue(["scripts": JSONValue(list)]);
}

private JSONValue describeBreakpoints(DevelopmentSession session)
{
    JSONValue[] list;
    foreach (breakpoint; session.scripts().allBreakpoints())
        list ~= JSONValue(["resource": JSONValue(breakpoint.resource), "line": JSONValue(breakpoint.line)]);
    return JSONValue(["breakpoints": JSONValue(list)]);
}

private JSONValue describeInstances(DevelopmentSession session)
{
    JSONValue[] domains;
    size_t count;
    foreach (domain; session.domains())
    {
        JSONValue[] instances;
        foreach (row; domain.instances)
        {
            if (++count > maximumInstances)
                break;
            instances ~= JSONValue(["entity": JSONValue(row.key.entity), "generation": JSONValue(row.key.generation),
                "name": JSONValue(row.name), "prefab": JSONValue(row.prefab), "active": JSONValue(row.active)]);
        }
        JSONValue entry = ["domain": JSONValue(domain.id), "name": JSONValue(domain.identifier),
            "state": JSONValue(domain.state), "total": JSONValue(domain.instances.length)];
        entry["instances"] = instances;
        domains ~= entry;
    }
    return JSONValue(["domains": JSONValue(domains)]);
}

private JSONValue describeInstance(DevelopmentSession session)
{
    JSONValue result = JSONValue.emptyObject;
    auto details = session.details();
    if (details is null)
        return result;
    result["domain"] = details.key.domain;
    result["entity"] = details.key.entity;
    result["generation"] = details.key.generation;
    result["name"] = details.name;
    result["prefab"] = details.prefab;
    JSONValue[] components;
    foreach (component; details.components)
    {
        JSONValue[] properties;
        foreach (property; component.properties)
            properties ~= JSONValue([property.name, property.value]);
        components ~= JSONValue(["name": JSONValue(component.name), "properties": JSONValue(properties)]);
    }
    result["components"] = components;
    return result;
}

private JSONValue describeCapture(DevelopmentSession session)
{
    JSONValue result = ["capturing": JSONValue(session.isCapturing())];
    auto capture = session.capture();
    result["frames"] = capture is null ? 0 : capture.length;
    const ptrdiff_t chosen = session.selectedFrame();
    if (chosen >= 0)
    {
        result["selected"] = FrameCapture.describe(capture[chosen], capture.counters);
        if (chosen > 0)
            result["previous"] = FrameCapture.describe(capture[chosen - 1], capture.counters);
    }
    return result;
}
