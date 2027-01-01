// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Frame and processor time capture for the development Players. Nothing is measured until a capture starts.
module bluelava.player.development.profile;

import bluelava.core.development : FrameProfiler, ProfileSection;
import core.atomic : atomicExchange, atomicOp;
import std.array : appender;
import std.conv : to;
import std.json : JSONValue;

/// The sections a capture reports. `ProfileSection.excluded` is not one.
enum reportedSections = [ProfileSection.simulation, ProfileSection.scripting, ProfileSection.physics,
    ProfileSection.render, ProfileSection.tools];

/// The most frames one capture keeps.
enum size_t maximumCapturedFrames = 36_000;
enum size_t defaultCapturedFrames = 3_600;

/// One measured frame. Times are in nanoseconds.
struct FrameSample
{
    ulong number;
    /// From the start of this frame to the start of the next one, without time the game was held.
    ulong elapsed;
    /// Processor time of each section, without the sections nested in it. Scheduler workers count too.
    ulong[ProfileSection.max + 1] cpu;
    /// All processor time of the engine's thread.
    ulong engineThread;
    /// The game was paused or stopped at a breakpoint during this frame.
    bool held;
}

/// Which counters this run can report. A counter it cannot report is unavailable, not zero.
struct ProfileCounters
{
    bool cpuClock;
    bool[ProfileSection.max + 1] sections;
    /// Why there are no graphics card timings.
    string gpuUnavailable = "Sulfur does not report graphics card timings.";

    bool available(ProfileSection section) const
    {
        return cpuClock && sections[section];
    }
}

private struct ThreadState
{
    ulong capture;
    ulong last;
    size_t depth;
    ProfileSection[32] stack;
}

/// The engine state of a thread. Module variables are thread-local.
private ThreadState threadState;
private shared ulong nextCapture;

/// Processor time of the calling thread in nanoseconds, or 0 when the system does not report it.
ulong threadProcessorTime() nothrow @nogc
{
    version (Posix)
    {
        import core.sys.posix.time : clock_gettime, timespec;
        version (linux)
            import core.sys.linux.time : CLOCK_THREAD_CPUTIME_ID;
        else
            import core.sys.posix.time : CLOCK_THREAD_CPUTIME_ID;
        timespec now;
        if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &now) != 0)
            return 0;
        return cast(ulong) now.tv_sec * 1_000_000_000 + now.tv_nsec;
    }
    else version (Windows)
    {
        ulong cycles;
        if (cyclesPerMicrosecond == 0 || !QueryThreadCycleTime(GetCurrentThread(), &cycles))
            return 0;
        // DMD 2.112 crashes when it converts a floating-point value straight to ulong here.
        return cast(long) (cycles * (1000.0 / cyclesPerMicrosecond));
    }
    else
        return 0;
}

version (Windows)
{
    private extern(Windows) nothrow @nogc
    {
        int QueryThreadCycleTime(void* thread, ulong* cycles);
        void* GetCurrentThread();
    }
    private __gshared double cyclesPerMicrosecond = 0;

    /// Thread times are counted in cycles of a clock with a fixed but unknown speed.
    private void measureCycles()
    {
        import core.time : MonoTime, msecs;

        ulong first, last;
        if (!QueryThreadCycleTime(GetCurrentThread(), &first))
            return;
        const start = MonoTime.currTime;
        while (MonoTime.currTime - start < 5.msecs) {}
        const spent = (MonoTime.currTime - start).total!"nsecs";
        if (QueryThreadCycleTime(GetCurrentThread(), &last) && last > first)
            cyclesPerMicrosecond = (last - first) * 1000.0 / spent;
    }
}

/// Measures frames between `start` and `stop`, and keeps the newest or the first of them.
final class FrameCapture : FrameProfiler
{
    private ulong identifier;
    private shared ulong[ProfileSection.max + 1] spent;
    private FrameSample[] samples;
    private size_t capacity;
    private size_t first;
    private bool keepFirst;
    private ulong nextNumber;
    private ulong frameStart;
    private ulong threadStart;
    private bool started;
    private bool heldFrame;
    private ulong discarded;
    ProfileCounters counters;

    /// With `keepFirst` the capture is full after `capacity` frames. Otherwise it drops the oldest.
    this(ProfileCounters counters, size_t capacity = defaultCapturedFrames, bool keepFirst = false)
    {
        version (Windows)
            measureCycles();
        this.counters = counters;
        this.counters.cpuClock = threadProcessorTime() != 0;
        this.capacity = capacity == 0 ? 1 : (capacity > maximumCapturedFrames ? maximumCapturedFrames : capacity);
        this.keepFirst = keepFirst;
        identifier = atomicOp!"+="(nextCapture, 1);
    }

    void enter(ProfileSection section)
    {
        charge();
        if (threadState.depth < threadState.stack.length)
            threadState.stack[threadState.depth] = section;
        ++threadState.depth;
    }

    void leave()
    {
        charge();
        if (threadState.depth != 0)
            --threadState.depth;
    }

    /// Adds the time since the last change to the innermost section of this thread.
    private void charge()
    {
        const now = threadProcessorTime();
        if (threadState.capture != identifier)
        {
            threadState = ThreadState.init;
            threadState.capture = identifier;
        }
        else if (threadState.depth != 0 && threadState.depth <= threadState.stack.length && now > threadState.last)
            atomicOp!"+="(spent[threadState.stack[threadState.depth - 1]], now - threadState.last);
        threadState.last = now;
    }

    /// Notes that the game was held during the current frame.
    void markHeld()
    {
        heldFrame = true;
    }

    /// Ends the current frame and starts the next, on the engine's thread. `now` stands still while the game
    /// is held. Returns false once the capture is full.
    bool frame(ulong now)
    {
        const thread = threadProcessorTime();
        if (started)
        {
            FrameSample sample;
            sample.number = nextNumber++;
            sample.elapsed = now > frameStart ? now - frameStart : 0;
            foreach (section; 0 .. sample.cpu.length)
                sample.cpu[section] = atomicExchange(&spent[section], 0UL);
            sample.engineThread = thread > threadStart ? thread - threadStart : 0;
            sample.engineThread -= sample.cpu[ProfileSection.excluded] < sample.engineThread
                ? sample.cpu[ProfileSection.excluded] : sample.engineThread;
            sample.held = heldFrame;
            append(sample);
        }
        else
        {
            started = true;
            foreach (ref section; spent)
                atomicExchange(&section, 0UL);
        }
        heldFrame = false;
        frameStart = now;
        threadStart = thread;
        return !(keepFirst && samples.length >= capacity);
    }

    private void append(FrameSample sample)
    {
        if (samples.length < capacity)
        {
            samples ~= sample;
            return;
        }
        ++discarded;
        if (keepFirst)
            return;
        samples[first] = sample;
        first = (first + 1) % capacity;
    }

    size_t length() const
    {
        return samples.length;
    }

    /// Frames that were measured but not kept.
    ulong dropped() const
    {
        return discarded;
    }

    /// The captured frame at `index`, the oldest first.
    FrameSample opIndex(size_t index) const
    {
        return samples[(first + index) % samples.length];
    }

    /// The position of the frame with this number, or -1 when it is no longer kept.
    ptrdiff_t find(ulong number) const
    {
        if (samples.length == 0 || number < this[0].number)
            return -1;
        const index = number - this[0].number;
        return index < samples.length ? cast(ptrdiff_t) index : -1;
    }

    /// The frame as JSON, with null for what this run cannot report.
    static JSONValue describe(const FrameSample sample, const ProfileCounters counters)
    {
        JSONValue cpu = JSONValue.emptyObject;
        foreach (section; reportedSections)
            cpu[section.to!string] = counters.available(section) ? JSONValue(sample.cpu[section]) : JSONValue(null);
        cpu["engineThread"] = counters.cpuClock ? JSONValue(sample.engineThread) : JSONValue(null);
        JSONValue result = ["frame": JSONValue(sample.number), "elapsed": JSONValue(sample.elapsed)];
        result["cpu"] = cpu;
        result["gpu"] = JSONValue(null);
        result["held"] = JSONValue(sample.held);
        return result;
    }

    /// The whole capture as text, one frame a line.
    string toJson(string game, bool headless, bool scriptChecks) const
    {
        JSONValue header = ["format": JSONValue("bluelava-profile"), "version": JSONValue(1),
            "units": JSONValue("nanoseconds"), "game": JSONValue(game), "headless": JSONValue(headless)];
        header["scriptChecks"] = JSONValue(scriptChecks);
        header["framesDropped"] = JSONValue(discarded);
        JSONValue available = JSONValue.emptyObject;
        foreach (section; reportedSections)
            available[section.to!string] = JSONValue(counters.available(section));
        header["cpuCounters"] = available;
        header["gpuCounters"] = JSONValue(["available": JSONValue(false), "reason": JSONValue(counters.gpuUnavailable)]);
        string start = header.toString();
        auto text = appender!string;
        text ~= start[0 .. $ - 1];
        text ~= ",\"frames\":[";
        foreach (index; 0 .. samples.length)
        {
            text ~= index == 0 ? "\n" : ",\n";
            text ~= describe(this[index], counters).toString();
        }
        text ~= "\n]}\n";
        return text[];
    }
}

/// Nanoseconds as milliseconds, such as `16.67 ms`.
string milliseconds(ulong nanoseconds)
{
    import std.format : format;
    return format("%.2f ms", nanoseconds / 1_000_000.0);
}

/// The change from one frame to the next, such as `+1.20 ms`.
string millisecondChange(ulong previous, ulong current)
{
    import std.format : format;
    return format("%+.2f ms", (cast(double) current - cast(double) previous) / 1_000_000.0);
}

version (unittest)
{
    private void work(ulong nanoseconds)
    {
        const until = threadProcessorTime() + nanoseconds;
        while (threadProcessorTime() < until) {}
    }

    private ProfileCounters allCounters()
    {
        ProfileCounters counters;
        counters.sections[] = true;
        return counters;
    }
}

// A nested section's time belongs to it alone, and time at a breakpoint to none.
unittest
{
    auto capture = new FrameCapture(allCounters());
    assert(capture.frame(1000) && capture.length == 0);
    capture.enter(ProfileSection.simulation);
    capture.enter(ProfileSection.scripting);
    work(4_000_000);
    capture.enter(ProfileSection.excluded);
    work(8_000_000);
    capture.leave();
    capture.leave();
    work(1_000_000);
    capture.leave();
    capture.markHeld();
    assert(capture.frame(17_000));
    auto sample = capture[0];
    assert(sample.elapsed == 16_000 && sample.held);
    assert(sample.cpu[ProfileSection.scripting] >= 4_000_000 && sample.cpu[ProfileSection.scripting] < 7_000_000);
    assert(sample.cpu[ProfileSection.simulation] >= 1_000_000 && sample.cpu[ProfileSection.simulation] < 3_000_000);
    assert(sample.cpu[ProfileSection.physics] == 0);
    assert(sample.engineThread >= 5_000_000 && sample.engineThread < 11_000_000);
}

// Workers count toward the same frame.
unittest
{
    import core.thread : Thread;

    auto capture = new FrameCapture(allCounters());
    capture.frame(1);
    auto worker = new Thread({
        capture.enter(ProfileSection.physics);
        work(2_000_000);
        capture.leave();
    });
    worker.start();
    worker.join();
    capture.frame(2);
    assert(capture[0].cpu[ProfileSection.physics] >= 2_000_000);
}

// A capture is bounded, and what it cannot measure is null and not zero.
unittest
{
    import std.json : JSONType, parseJSON;

    ProfileCounters counters;
    counters.sections[ProfileSection.scripting] = true;
    auto newest = new FrameCapture(counters, 3);
    auto oldest = new FrameCapture(counters, 3, true);
    foreach (index; 0 .. 6)
    {
        assert(newest.frame(index * 10));
        assert(oldest.frame(index * 10) == (index < 3));
    }
    assert(newest.length == 3 && newest.dropped == 2 && newest[0].number == 2 && newest[2].number == 4);
    assert(newest.find(1) == -1 && newest.find(3) == 1 && newest.find(5) == -1);
    assert(oldest.length == 3 && oldest[0].number == 0 && oldest[2].number == 2);

    auto json = parseJSON(newest.toJson("game", true, false));
    assert(json["format"].str == "bluelava-profile" && json["units"].str == "nanoseconds");
    assert(json["frames"].array.length == 3 && json["framesDropped"].integer == 2);
    assert(json["frames"][0]["elapsed"].integer == 10);
    assert(json["frames"][0]["cpu"]["scripting"].type == JSONType.integer);
    assert(json["frames"][0]["cpu"]["physics"].type == JSONType.null_);
    assert(json["frames"][0]["gpu"].type == JSONType.null_ && !json["gpuCounters"]["available"].boolean);
    assert(milliseconds(16_666_667) == "16.67 ms" && millisecondChange(2_000_000, 1_500_000) == "-0.50 ms");
}
