// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Pausing and stepping of a development Player's simulation.
module bluelava.player.development.simulation;

import bluelava.core.context : EngineConfig, EngineContext;
import bluelava.core.development : SimulationHold;
import bluelava.sulfur.native;
import core.sync.mutex : Mutex;
import core.time : MonoTime, ticksToNSecs;

/// The Runtime's clock. It stands still while the game is held, so no time passes for timers, script
/// limits or the frame after it.
final class DevelopmentClock
{
    private Mutex mutex;
    private ulong skipped;
    private ulong movieStart, movieElapsed;
    private bool fixed;

    void movieTime(ulong elapsed)
    {
        synchronized (mutex)
        {
            if (!fixed) movieStart = freezes ? frozenAt : system() - skipped;
            fixed = true;
            movieElapsed = elapsed;
        }
    }

    void endMovie()
    {
        synchronized (mutex)
        {
            skipped = system() - (movieStart + movieElapsed);
            fixed = false;
        }
    }
    private ulong frozenAt;
    private size_t freezes;

    this()
    {
        mutex = new Mutex;
    }

    private static ulong system()
    {
        return cast(ulong) ticksToNSecs(MonoTime.currTime.ticks);
    }

    ulong now()
    {
        synchronized (mutex)
            return fixed ? movieStart + movieElapsed : freezes != 0 ? frozenAt : system() - skipped;
    }

    void freeze()
    {
        synchronized (mutex)
        {
            if (freezes++ == 0)
                frozenAt = fixed ? movieStart + movieElapsed : system() - skipped;
        }
    }

    void thaw()
    {
        synchronized (mutex)
        {
            if (--freezes == 0)
                skipped = system() - frozenAt;
        }
    }

    /// Makes this the clock of a context created with `config`.
    void install(ref EngineConfig config)
    {
        config.clock = &read;
        config.clockUser = cast(void*) this;
        config.clockFollowsSystem = true;
    }

    private static extern(C) ulong read(void* user)
    {
        return (cast(DevelopmentClock) user).now();
    }
}

unittest
{
    auto clock = new DevelopmentClock;
    clock.movieTime(0);
    auto origin = clock.now();
    foreach (i; 1 .. 121)
    {
        clock.movieTime(i * 1_000_000_000UL / 30);
        assert(clock.now() == origin + i * 1_000_000_000UL / 30);
    }
    assert(clock.now() - origin == 4_000_000_000UL);
    clock.endMovie();
    assert(clock.now() >= origin + 4_000_000_000UL);
}

/// Holds the game between two ticks, or inside a script call for the debugger. While it is held, window and
/// input events still arrive and `whileHeld` keeps the tools running.
final class SimulationControl : SimulationHold
{
    private EngineContext context;
    private DevelopmentClock clock;
    private size_t holds;
    private bool pauseWanted;
    private bool stepWanted;
    private bool stepTick;
    private bool ending;
    private ulong steps;
    private void delegate()[] waiting;
    /// Called about sixty times a second while the game is held.
    void delegate() whileHeld;
    /// Called when a hold begins and, after it, when the game goes on.
    void delegate(bool held) holdChanged;

    this(EngineContext context, DevelopmentClock clock)
    {
        this.context = context;
        this.clock = clock;
        context.development().hold = this;
    }

    bool held()
    {
        return holds != 0;
    }

    bool stepping()
    {
        return stepTick;
    }

    void afterHold(void delegate() work)
    {
        waiting ~= work;
    }

    /// The simulation is paused, or pauses as soon as the script that is running returns.
    bool paused() const
    {
        return pauseWanted;
    }

    /// How many single steps ran.
    ulong stepCount() const
    {
        return steps;
    }

    bool stopping() const
    {
        return ending;
    }

    void pause()
    {
        if (!ending)
            pauseWanted = true;
        cast(void) context.requestRender();
    }

    void resume()
    {
        pauseWanted = false;
        stepWanted = false;
    }

    /// Advances a paused simulation by one step. It does nothing unless the simulation stands between two ticks.
    bool step()
    {
        if (!pauseWanted || ending || stepWanted || stepTick || holds != 1)
            return false;
        stepWanted = true;
        return true;
    }

    /// Lets everything go on so the Player can close. Nothing holds the game again.
    void end()
    {
        ending = true;
        resume();
    }

    /// At the start of every tick, before anything else in it.
    void beginTick()
    {
        stepTick = false;
        if (pauseWanted && !ending)
        {
            hold(() => !pauseWanted || stepWanted);
            if (stepWanted)
            {
                stepWanted = false;
                stepTick = true;
                ++steps;
            }
        }
        auto work = waiting;
        waiting = null;
        foreach (each; work)
            each();
    }

    /// Returns once `released` is true or the Player closes.
    void hold(scope bool delegate() released)
    {
        if (ending)
            return;
        enum ulong interval = 16_000_000;
        sulfur_event_loop* loop = context.eventLoop();
        clock.freeze();
        ++holds;
        scope (exit)
        {
            --holds;
            clock.thaw();
            if (holdChanged !is null)
                holdChanged(holds != 0);
        }
        if (holdChanged !is null)
            holdChanged(true);
        while (!ending && !released())
        {
            cast(void) sulfur_event_loop_wait_timeout(loop, interval);
            cast(void) context.dispatchEvents(size_t.max);
            if (whileHeld !is null)
                whileHeld();
        }
    }
}
