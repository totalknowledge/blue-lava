// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Frame and processor time capture for the development Players. Nothing is measured until a capture starts.
module bluelava.player.development.profile;

import bluelava.core.development : FrameProfiler, ProfileSection, SimulationProfiler, SystemOrigin, WorkTicket, WorkMetrics;
import core.sync.mutex : Mutex;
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

struct SystemSample
{
    SystemOrigin origin;
    ulong calls, elapsed, cpu;
    bool cpuAvailable = true;
    bool parallel;
}

struct WorkSample
{
    WorkTicket ticket;
    string status = "submitted";
    ulong observed = ulong.max;
    WorkMetrics metrics;
}

private JSONValue counter(ulong value)
{
    return value == WorkMetrics.unknown ? JSONValue(null) : JSONValue(value);
}

private JSONValue identity(const SystemOrigin origin)
{
    auto result = JSONValue.emptyObject;
    result["domain"] = origin.domain.length ? JSONValue(origin.domain) : JSONValue(null);
    result["system"] = origin.system.length ? JSONValue(origin.system) : JSONValue(null);
    result["phase"] = origin.phase.length ? JSONValue(origin.phase) : JSONValue(null);
    return result;
}

/// Common rows for the in-game view and linked Designer.
string[] breakdown(const FrameSample sample)
{
    import std.format : format;
    string time(ulong ns) { return ns == ulong.max ? "unavailable" : format("%.3f ms", ns / 1e6); }
    string count(ulong n) { return n == ulong.max ? "unavailable" : n.to!string; }
    string[] lines = ["Tick " ~ sample.tick.to!string ~ " · " ~ time(sample.elapsed) ~ " elapsed"];
    foreach (s; sample.systems)
    {
        auto o = s.origin;
        if (!o.system.length)
            lines ~= o.domain ~ " · simulation";
        else
            lines ~= o.domain ~ " / " ~ o.system ~ " · " ~ o.phase ~ (s.parallel ? " · parallel eligible" : "");
        lines ~= "  " ~ s.calls.to!string ~ " calls · elapsed " ~ time(s.elapsed) ~ " · CPU " ~
            (s.cpuAvailable ? time(s.cpu) : "unavailable");
    }
    foreach (w; sample.workloads)
    {
        auto t = w.ticket;
        auto m = w.metrics;
        lines ~= t.kind ~ " #" ~ t.id.to!string ~ " · " ~ t.name ~ " · " ~ w.status;
        lines ~= "  " ~ (t.origin.domain.length ? t.origin.domain : "unknown domain") ~ " / " ~
            (t.origin.system.length ? t.origin.system : "unknown system");
        lines ~= "  Submitted " ~ count(t.submitted) ~ " · completion observed " ~ count(w.observed);
        if (w.observed == ulong.max) continue;
        lines ~= "  " ~ m.path ~ " · partitions " ~ count(m.partitions) ~ " · devices " ~ count(m.devices);
        lines ~= "  Workers " ~ count(m.workers) ~ " · elapsed " ~ time(m.elapsed);
        lines ~= "  Host " ~ time(m.host) ~ " · device " ~ time(m.device);
        lines ~= "  Upload " ~ time(m.upload) ~ " · readback " ~ time(m.readback);
    }
    if (sample.detailsDropped) lines ~= "Details dropped: " ~ sample.detailsDropped.to!string;
    return lines;
}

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
    ulong tick, detailsDropped;
    const(SystemSample)[] systems;
    const(WorkSample)[] workloads;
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
final class FrameCapture : FrameProfiler, SimulationProfiler
{
    private Mutex lock;
    private SystemSample[] systems;
    private WorkSample[] work;
    private ulong detailsDropped, nextWork, currentTick;
    private size_t detailLimit;

    ulong cpuNow() { return threadProcessorTime(); }

    void invocation(SystemOrigin origin, ulong elapsed, ulong before, ulong after, bool parallel)
    {
        synchronized (lock)
        {
            size_t i;
            while (i < systems.length && systems[i].origin != origin) ++i;
            if (i == systems.length)
            {
                if (i >= detailLimit) { ++detailsDropped; return; }
                systems ~= SystemSample(origin);
            }
            auto item = &systems[i];
            ++item.calls;
            item.elapsed += elapsed;
            item.parallel = parallel;
            if (before && after >= before) item.cpu += after - before;
            else item.cpuAvailable = false;
        }
    }

    WorkTicket submit(SystemOrigin origin, string kind, string name)
    {
        synchronized (lock)
        {
            auto ticket = WorkTicket(identifier, ++nextWork, currentTick, origin, kind, name);
            if (work.length < detailLimit) work ~= WorkSample(ticket);
            else ++detailsDropped;
            return ticket;
        }
    }

    void complete(WorkTicket ticket, string status, WorkMetrics metrics)
    {
        if (ticket.capture != identifier) return;
        synchronized (lock)
        {
            auto event = WorkSample(ticket, status, currentTick, metrics);
            foreach_reverse (ref prior; work)
                if (prior.ticket.id == ticket.id) { prior = event; return; }
            if (work.length < detailLimit) work ~= event;
            else ++detailsDropped;
        }
    }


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
        lock = new Mutex;
        // Bound retained rows even for the largest ring and high dispatch rates.
        detailLimit = 262_144 / this.capacity;
        if (detailLimit > 256) detailLimit = 256;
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
    bool frame(ulong now, ulong tick = ulong.max)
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
            sample.tick = currentTick;
            sample.systems = systems;
            sample.workloads = work;
            sample.detailsDropped = detailsDropped;
            append(sample);
        }
        else
        {
            started = true;
            foreach (ref section; spent)
                atomicExchange(&section, 0UL);
        }
        systems = null;
        work = null;
        detailsDropped = 0;
        currentTick = tick == ulong.max ? nextNumber : tick;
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
        result["tick"] = sample.tick;
        result["detailsDropped"] = sample.detailsDropped;
        JSONValue[] domains, systems, workloads;
        foreach (s; sample.systems)
        {
            auto entry = identity(s.origin);
            entry["calls"] = s.calls;
            entry["elapsed"] = s.elapsed;
            entry["cpu"] = s.cpuAvailable ? JSONValue(s.cpu) : JSONValue(null);
            if (s.origin.system.length)
            {
                entry["parallelEligible"] = s.parallel;
                systems ~= entry;
            }
            else domains ~= entry;
        }
        foreach (w; sample.workloads)
        {
            auto entry = identity(w.ticket.origin);
            entry["id"] = w.ticket.id;
            entry["kind"] = w.ticket.kind;
            entry["name"] = w.ticket.name;
            entry["status"] = w.status;
            entry["submittedTick"] = w.ticket.submitted;
            entry["completionObservedTick"] = counter(w.observed);
            entry["path"] = w.metrics.path.length ? JSONValue(w.metrics.path) : JSONValue(null);
            static foreach (field; ["partitions", "devices", "workers", "upload", "readback", "host", "device", "elapsed"])
                entry[field] = counter(__traits(getMember, w.metrics, field));
            workloads ~= entry;
        }
        result["domains"] = domains;
        result["systems"] = systems;
        result["workloads"] = workloads;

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

// Submission and collection can be separated by other ticks. Keep missing counters distinct from zero.
unittest
{
    import std.json : JSONType, parseJSON;
    auto c = new FrameCapture(allCounters(), 4);
    c.frame(0, 41);
    auto origin = SystemOrigin("city", "steer", "update");
    auto ticket = c.submit(origin, "Math", "add");
    c.invocation(origin, 80, 0, 0, true);
    c.invocation(SystemOrigin("city", "move", "update"), 90, 10, 40, true);
    c.invocation(SystemOrigin("city"), 99, 20, 50, false);
    c.frame(100, 42);
    c.frame(200, 43);
    WorkMetrics metrics;
    metrics.partitions = 3;
    metrics.devices = 2;
    metrics.upload = 0;
    c.complete(ticket, "success", metrics);
    c.frame(300, 44);
    auto samples = parseJSON(c.toJson("city", true, false))["frames"].array;
    assert(samples[0]["elapsed"].integer == 100 && samples[0]["domains"][0]["elapsed"].integer == 99);
    assert(samples[0]["systems"][0]["cpu"].type == JSONType.null_);
    assert(samples[0]["systems"][1]["cpu"].integer == 30);
    auto pending = samples[0]["workloads"][0], done = samples[2]["workloads"][0];
    assert(pending["completionObservedTick"].type == JSONType.null_);
    assert(done["submittedTick"].integer == 41 && done["completionObservedTick"].integer == 43);
    assert(done["system"].str == "steer" && done["id"] == pending["id"]);
    assert(done["device"].type == JSONType.null_ && done["upload"].integer == 0);
    assert(done["partitions"].integer == 3 && done["devices"].integer == 2);
    foreach (i; 0 .. 300) c.submit(origin, "Compute", "burst");
    c.frame(400, 45);
    assert(c[3].workloads.length == 256 && c[3].detailsDropped == 44);
}
