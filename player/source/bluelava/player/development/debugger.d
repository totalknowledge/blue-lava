// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Breakpoints and statement stepping for JavaScript gameplay scripts.
module bluelava.player.development.debugger;

import bluelava.core.development : DebugProgram, DebugTarget, ScriptDebugging;
import bluelava.player.development.javascript;
import bluelava.player.development.simulation : DevelopmentClock;
import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : msecs;
import std.algorithm.iteration : filter, map;
import std.algorithm.searching : canFind, countUntil;
import std.algorithm.sorting : sort;
import std.array : array, join;
import std.conv : to;
import std.stdio : stderr;
import std.string : indexOf, lineSplitter;

/// How long a script call may run, as without the debugger. Time at a breakpoint does not count.
private enum ulong callLimitNanoseconds = 250_000_000;

/// A source line where a script stops. The check can be on a later line than the one asked for.
struct Breakpoint
{
    string resource;
    int line;
}

/// One program that gameplay scripts run.
final class DebuggedProgram
{
    string script;
    string resource;
    string language;
    string[] source;
    /// Why it cannot stop at breakpoints, or null.
    string unsupported;
    int[] lines;
    private const(ubyte)[] original;
    private const(ubyte)[] checked;

    bool supported() const
    {
        return unsupported.length == 0;
    }

    /// The first line from `line` on that can stop, or 0.
    int resolve(int line) const
    {
        foreach (candidate; lines)
            if (candidate >= line)
                return candidate;
        return 0;
    }
}

/// Where a script stopped.
struct ScriptStop
{
    DebuggedProgram program;
    int line;
    bool atBreakpoint;
    ulong domain;
    ulong entity;
    ScriptFrame[] stack;
    ScriptVariable[] locals;
    ScriptVariable[] script;
}

/// How the script goes on after a stop.
enum ScriptStep
{
    resume,
    into,
    over,
}

/// The full location of a program. One without a provider, such as `@script:player.js`, is the game's.
string programLocation(string location)
{
    return location.indexOf("://") >= 0 || location.length == 0 ? location : "game://" ~ location;
}

final class ScriptDebugger : ScriptDebugging
{
    private DevelopmentClock clock;
    private DebuggedProgram[] programs;
    private Breakpoint[] breakpoints;
    private Target[] targets;
    private CallWatch watch;
    private bool ending;
    private bool stoppedNow;
    private ScriptStop current;
    private ScriptStep wanted;
    private bool answered;

    // Counts every change of the breakpoints and of stepping, for scripts to take over.
    private ulong revision = 1;
    private ScriptStep stepping;
    private Target stepTarget;
    private ulong stepCall;
    private size_t stepNesting;
    private size_t stepDepth;
    private int stepLine;
    private size_t nesting;
    private ulong calls;

    /// Holds the game until the argument returns true.
    void delegate(scope bool delegate() released) hold;
    /// Called when the list of programs changed.
    void delegate() programsChanged;
    /// Called with a breakpoint that was dropped because its program loaded and cannot stop there.
    void delegate(Breakpoint breakpoint) breakpointDropped;

    this(DevelopmentClock clock)
    {
        this.clock = clock;
        watch = new CallWatch(clock);
    }

    /// Ends the debugger with the game. Scripts no longer stop.
    void end()
    {
        ending = true;
        proceed(ScriptStep.resume);
        ++revision;
    }

    void close()
    {
        end();
        watch.close();
    }

    const(DebuggedProgram)[] loadedPrograms() const
    {
        return programs;
    }

    const(Breakpoint)[] allBreakpoints() const
    {
        return breakpoints;
    }

    /// Counts the changes of the programs, breakpoints and stepping.
    ulong changeCount() const
    {
        return revision;
    }

    bool stopped() const
    {
        return stoppedNow;
    }

    ref const(ScriptStop) stop() const
    {
        return current;
    }

    DebuggedProgram findProgram(string resource)
    {
        const string location = programLocation(resource);
        foreach (program; programs)
            if (program.resource == location)
                return program;
        return null;
    }

    bool hasBreakpoint(string resource, int line) const
    {
        return breakpoints.canFind(Breakpoint(programLocation(resource), line));
    }

    /// Sets or clears a breakpoint. One for a program that has not loaded yet waits for it. A known program
    /// moves it to the next line that can stop. Returns the line, or 0 when none can.
    int setBreakpoint(string resource, int line, bool set)
    {
        const string location = programLocation(resource);
        if (line < 1 || location.length == 0)
            return 0;
        if (auto program = findProgram(location))
        {
            if (!program.supported())
                return 0;
            const int resolved = program.resolve(line);
            if (resolved == 0)
                return 0;
            if (set || !hasBreakpoint(location, line))
                line = resolved;
        }
        const at = breakpoints.countUntil(Breakpoint(location, line));
        if (set == (at >= 0))
            return line;
        breakpoints = set ? breakpoints ~ Breakpoint(location, line) : breakpoints[0 .. at] ~ breakpoints[at + 1 .. $];
        breakpoints.sort!((a, b) => a.resource == b.resource ? a.line < b.line : a.resource < b.resource);
        ++revision;
        return line;
    }

    void clearBreakpoints()
    {
        breakpoints = null;
        ++revision;
    }

    /// Lets a stopped script go on.
    void proceed(ScriptStep step)
    {
        wanted = step;
        answered = true;
    }

    // --- ScriptDebugging ---

    DebugTarget open(const DebugProgram program)
    {
        DebuggedProgram known = findProgram(program.resource);
        if (known is null)
        {
            known = new DebuggedProgram;
            known.resource = programLocation(program.resource);
            programs ~= known;
            programs.sort!((a, b) => a.resource < b.resource);
        }
        if (known.original != program.source || known.language != program.language)
        {
            known.script = program.script;
            known.language = program.language;
            known.original = program.source.dup;
            known.unsupported = null;
            known.source = null;
            known.lines = null;
            known.checked = null;
            prepare(known, program);
            moveBreakpoints(known);
            ++revision;
            if (programsChanged !is null)
                programsChanged();
        }
        if (!known.supported())
            return null;
        auto target = new Target(this, known, program.script, program.domain, program.entity);
        targets ~= target;
        return target;
    }

    void close(DebugTarget target)
    {
        targets = targets.filter!(each => each !is target).array;
        if (stepTarget is target)
            finishStep();
    }

    private static void prepare(DebuggedProgram known, const DebugProgram program)
    {
        if (program.language != "javascript")
            known.unsupported = "Breakpoints work in JavaScript only, and this script is written in " ~
                languageName(program.language) ~ ".";
        else if (program.compiled)
            known.unsupported = "This script is a compiled program without its source.";
        if (!program.compiled)
            known.source = (cast(string) known.original).lineSplitter.array;
        if (!known.supported())
            return;
        if (program.sandboxed)
        {
            known.unsupported = "This script runs in a sandbox, which the debugger cannot enter.";
            return;
        }
        CheckedScript checked;
        string reason;
        if (!addBreakpointChecks(cast(string) known.original, checked, reason))
        {
            known.unsupported = "The debugger cannot read this script: " ~ reason ~ ".";
            return;
        }
        known.checked = cast(const(ubyte)[]) checked.text;
        known.lines = checked.lines;
    }

    private static string languageName(string language)
    {
        switch (language)
        {
            case "python": return "Python";
            case "java": return "Java";
            case "webassembly": return "WebAssembly";
            default: return language;
        }
    }

    /// Moves breakpoints set before the program loaded to lines that can stop, and drops those that cannot.
    private void moveBreakpoints(DebuggedProgram program)
    {
        Breakpoint[] moved;
        foreach (breakpoint; breakpoints)
        {
            if (breakpoint.resource == program.resource)
            {
                const int line = program.supported() ? program.resolve(breakpoint.line) : 0;
                if (line == 0)
                {
                    if (breakpointDropped !is null)
                        breakpointDropped(breakpoint);
                    continue;
                }
                breakpoint.line = line;
            }
            if (!moved.canFind(breakpoint))
                moved ~= breakpoint;
        }
        breakpoints = moved;
        ++revision;
    }

    private void finishStep()
    {
        if (stepping == ScriptStep.resume)
            return;
        stepping = ScriptStep.resume;
        stepTarget = null;
        ++revision;
    }

    /// The state of the checks, as `__bl_set` reads it.
    private string checkState(Target target)
    {
        target.revision = revision;
        if (ending)
            return "0|";
        const bool step = stepping == ScriptStep.into || (stepping == ScriptStep.over && stepTarget is target);
        return (step ? "1" : "0") ~ "|" ~ breakpoints
            .filter!(each => each.resource == target.program_.resource)
            .map!(each => each.line.to!string).join(",");
    }

    private bool shouldStop(Target target, long line, string stack)
    {
        if (ending || stoppedNow || hold is null)
            return false;
        if (line > 0)
            return true;
        if (stepping == ScriptStep.resume)
            return false;
        const size_t depth = readStack(stack, target.script).length;
        // Another statement on the same line, in the same call, is not a step.
        const bool moved = target !is stepTarget || target.call != stepCall || depth != stepDepth || -line != stepLine;
        if (stepping == ScriptStep.into)
            return moved;
        if (target !is stepTarget || !moved)
            return false;
        return target.call != stepCall ? target.nesting <= stepNesting : depth <= stepDepth;
    }

    private string stopAt(Target target, long line, string stack, string variables)
    {
        current = ScriptStop.init;
        current.program = target.program_;
        current.atBreakpoint = line > 0;
        current.line = cast(int) (line > 0 ? line : -line);
        current.domain = target.domain;
        current.entity = target.entity;
        current.stack = readStack(stack, target.script);
        readVariables(variables, current.locals, current.script);
        finishStep();
        wanted = ScriptStep.resume;
        answered = false;
        stoppedNow = true;
        hold(() => answered);
        stoppedNow = false;
        if (wanted != ScriptStep.resume && !ending)
        {
            stepping = wanted;
            stepTarget = target;
            stepCall = target.call;
            stepNesting = target.nesting;
            stepDepth = current.stack.length;
            stepLine = current.line;
            ++revision;
        }
        return checkState(target);
    }
}

/// One script context that runs a program with checks.
private final class Target : DebugTarget
{
    private ScriptDebugger debugger;
    private DebuggedProgram program_;
    private string script;
    private ulong domain;
    private ulong entity;
    private ulong revision;
    private ulong call;
    private size_t nesting;
    private ulong[] outerCalls;
    private bool[] watched;

    this(ScriptDebugger debugger, DebuggedProgram program, string script, ulong domain, ulong entity)
    {
        this.debugger = debugger;
        program_ = program;
        this.script = script;
        this.domain = domain;
        this.entity = entity;
    }

    const(ubyte)[] program()
    {
        return program_.checked;
    }

    string prelude()
    {
        return breakpointPrelude(bindingName());
    }

    string bindingName()
    {
        return "development_breakpoint";
    }

    void rejected(string reason)
    {
        program_.unsupported = "The debugger cannot load this script: " ~ reason ~ ".";
        program_.lines = null;
        debugger.moveBreakpoints(program_);
        debugger.close(this);
        if (debugger.programsChanged !is null)
            debugger.programsChanged();
    }

    string check(long line, string stack, string locals)
    {
        if (locals.length == 0)
            return debugger.shouldStop(this, line, stack) ? "?" : "";
        return debugger.stopAt(this, line, stack, locals);
    }

    string entering(void delegate() interrupt)
    {
        outerCalls ~= call;
        call = ++debugger.calls;
        nesting = ++debugger.nesting;
        watched ~= interrupt !is null;
        if (interrupt !is null)
            debugger.watch.begin(script, interrupt);
        return revision == debugger.revision ? null : "__bl_set(\"" ~ debugger.checkState(this) ~ "\");";
    }

    void left()
    {
        if (watched[$ - 1])
            debugger.watch.end();
        watched = watched[0 .. $ - 1];
        call = outerCalls[$ - 1];
        outerCalls = outerCalls[0 .. $ - 1];
        if (debugger.nesting != 0)
            --debugger.nesting;
    }
}

/// Ends script calls that run for too long, in place of Sulfur's own limit, which would also count the time
/// at a breakpoint.
private final class CallWatch
{
    private struct Call
    {
        string script;
        void delegate() interrupt;
        ulong started;
        bool interrupted;
    }

    private DevelopmentClock clock;
    private Mutex mutex;
    private Condition changed;
    private Thread thread;
    private Call[] active;
    private bool ending;

    this(DevelopmentClock clock)
    {
        this.clock = clock;
        mutex = new Mutex;
        changed = new Condition(mutex);
    }

    void begin(string script, void delegate() interrupt)
    {
        synchronized (mutex)
        {
            active ~= Call(script, interrupt, clock.now());
            active.assumeSafeAppend();
            if (thread is null)
            {
                thread = new Thread(&run);
                thread.isDaemon = true;
                thread.start();
            }
        }
    }

    void end()
    {
        synchronized (mutex)
        {
            active = active[0 .. $ - 1];
            active.assumeSafeAppend();
        }
    }

    void close()
    {
        synchronized (mutex)
        {
            ending = true;
            changed.notify();
        }
        if (thread !is null)
            thread.join();
        thread = null;
    }

    private void run()
    {
        synchronized (mutex)
        {
            while (!ending)
            {
                cast(void) changed.wait(25.msecs);
                const now = clock.now();
                foreach (ref call; active)
                {
                    if (call.interrupted || now - call.started < callLimitNanoseconds)
                        continue;
                    call.interrupted = true;
                    try
                        stderr.writeln("bluelava-player: gameplay script '", call.script, "' ran for longer than ",
                            callLimitNanoseconds / 1_000_000, " ms and was interrupted.");
                    catch (Exception) {}
                    call.interrupt();
                }
            }
        }
    }
}

unittest
{
    auto debugger = new ScriptDebugger(null);
    scope (exit) debugger.close();
    DebugProgram program(string resource, string language, string source)
    {
        DebugProgram result;
        result.script = "test";
        result.resource = programLocation(resource);
        result.language = language;
        result.source = cast(const(ubyte)[]) source;
        return result;
    }

    // A breakpoint can wait for its program, which moves it to the next statement.
    assert(debugger.setBreakpoint("@script:a.js", 2, true) == 2);
    assert(debugger.open(program("@script:a.js", "javascript", "let a = 1;\n\nfunction f() {\n    a++;\n}\n")) !is null);
    assert(debugger.allBreakpoints() == [Breakpoint("game://@script:a.js", 4)]);
    assert(debugger.setBreakpoint("game://@script:a.js", 3, true) == 4);
    assert(debugger.setBreakpoint("@script:a.js", 5, true) == 0);
    assert(debugger.setBreakpoint("@script:a.js", 4, false) == 4 && debugger.allBreakpoints().length == 0);

    // Another language, a compiled program and a sandboxed one say why they cannot stop.
    auto python = program("@script:b.py", "python", "def on_update():\n    pass\n");
    auto compiled = program("@script:c.js", "javascript", "\x01\x02");
    compiled.compiled = true;
    auto sandboxed = program("@script:d.js", "javascript", "let d = 1;");
    sandboxed.sandboxed = true;
    foreach (unsupported; [python, compiled, sandboxed])
    {
        assert(debugger.open(unsupported) is null);
        assert(debugger.findProgram(unsupported.resource).unsupported.length != 0);
        assert(debugger.setBreakpoint(unsupported.resource, 1, true) == 0);
    }
    assert(debugger.findProgram("@script:b.py").unsupported.canFind("Python"));
    assert(debugger.findProgram("@script:b.py").source.length == 2);
    assert(debugger.findProgram("@script:c.js").source.length == 0);
}
