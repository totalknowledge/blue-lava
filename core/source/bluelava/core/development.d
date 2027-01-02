// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// The points where a development host can observe and hold a running engine context. Every hook is null
/// unless a development build sets it, and the engine then runs as it does without them.
module bluelava.core.development;

import bluelava.core.entity_model : EntityReference;

/// Where the engine spends processor time.
enum ProfileSection
{
    simulation,
    scripting,
    physics,
    render,
    /// The development tools themselves.
    tools,
    /// Time that no section counts, such as a wait at a breakpoint.
    excluded,
}

/// Receives the sections as threads enter and leave them. Sections nest, and a nested section's time
/// belongs to it alone. Scheduler workers call it as well as the engine's thread.
interface FrameProfiler
{
    void enter(ProfileSection section);
    void leave();
}

/// Identity carried through scheduler callbacks. Thread-local state is restored on nested calls.
struct SystemOrigin
{
    string domain, system, phase;
}

SystemOrigin runningSystem;

/// A submission can outlive its capture. Keep only values here, never a profiler or device handle.
struct WorkTicket
{
    ulong capture, id, submitted;
    SystemOrigin origin;
    string kind, name;
}

struct WorkMetrics
{
    enum unknown = ulong.max;
    ulong partitions = unknown, devices = unknown, workers = unknown;
    ulong upload = unknown, readback = unknown, host = unknown, device = unknown, elapsed = unknown;
    string path;
}

/// Optional finer-grained hooks. Durations of concurrent invocations are never added to frame time.
interface SimulationProfiler
{
    ulong cpuNow();
    void invocation(SystemOrigin origin, ulong elapsed, ulong cpuStart, ulong cpuEnd, bool parallel);
    WorkTicket submit(SystemOrigin origin, string kind, string name);
    void complete(WorkTicket ticket, string status, WorkMetrics metrics);
}

/// Holds the simulation between two ticks or inside a script call.
interface SimulationHold
{
    /// The simulation is held. Window and input events still arrive, and scripts must not run.
    bool held();
    /// The current tick advances every running domain by exactly one step.
    bool stepping();
    /// Runs `work` on the engine's thread at the start of the next tick that is not held.
    void afterHold(void delegate() work);
}

/// The program of a gameplay script, before it loads.
struct DebugProgram
{
    /// The script definition, such as `@script:player`.
    string script;
    /// The resource the program was read from.
    string resource;
    string language;
    const(ubyte)[] source;
    bool compiled;
    /// The program runs in a sandbox worker.
    bool sandboxed;
    ulong domain;
    ulong entity;
}

/// One loaded program that can stop at breakpoints.
interface DebugTarget
{
    /// The program with breakpoint checks, on the lines of the original source.
    const(ubyte)[] program();
    /// A script run before the program, which defines what the checks call.
    string prelude();
    /// The checks did not load. The engine then loads the original program.
    void rejected(string reason);
    /// The name of the function the checks call, bound beside the script's granted functions.
    string bindingName();
    /// A check reached `line`. Runs on the engine's thread and returns once the script may go on.
    string check(long line, string stack, string locals);
    /// Called on the engine's thread before the engine calls the script. Returns a script to run first, or null.
    string entering(void delegate() interrupt);
    void left();
}

/// Decides which scripts can stop at breakpoints. It never changes what a script may do.
interface ScriptDebugging
{
    /// The target for `program`, or null when it cannot be debugged.
    DebugTarget open(const DebugProgram program);
    void close(DebugTarget target);
}

/// A module that can take the components of one entity between two updates. Its next update would fail on values
/// it cannot use, which ends the game, so a development host asks first.
interface ComponentSettings
{
    /// Whether the module reads components of this type.
    bool usesComponent(string typeIdentifier);
    /// Takes the components of `entity` as they are now. No time passes. Returns null, or why they were refused.
    /// After a refusal, put the earlier values back and call it again.
    string takeComponents(EntityReference entity);
}

struct DevelopmentHooks
{
    /// Set only while a capture runs.
    FrameProfiler profiler;
    SimulationHold hold;
    ScriptDebugging scripts;
}

/// Counts the time until the end of the scope toward `section`, when a capture runs.
struct ProfileScope
{
    private FrameProfiler profiler;

    this(FrameProfiler profiler, ProfileSection section)
    {
        this.profiler = profiler;
        if (profiler !is null)
            profiler.enter(section);
    }

    @disable this(this);

    ~this()
    {
        if (profiler !is null)
            profiler.leave();
    }
}
