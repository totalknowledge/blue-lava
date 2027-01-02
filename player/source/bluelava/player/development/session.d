// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// The one state and the one set of controls behind the overlay and a connected Designer.
module bluelava.player.development.session;

import bluelava.core.context;
import bluelava.core.development : FrameProfiler, ProfileSection;
import bluelava.core.scripting_runtime : gameplayScriptingModuleIdentifier;
import bluelava.modules.graphics.api : graphicsCapability;
import bluelava.modules.window.api : windowCapability;
import bluelava.player.development.contacts : PhysicsWatch;
import bluelava.player.development.debugger;
import bluelava.player.development.editing : applyEdit, EditResult, PropertyEdit;
import bluelava.player.development.inspector;
import bluelava.player.development.link : DesignerLink;
import bluelava.player.development.profile;
import bluelava.player.development.movie;
import bluelava.player.options : MovieOptions;
import bluelava.modules.video.recording_api : videoRecordingCapability;
import bluelava.player.development.simulation;
import bluelava.player.player : DevelopmentTools;
import core.time : MonoTime, msecs;
import std.algorithm.iteration : filter;
import std.array : array;
import std.conv : to;
import std.file : mkdirRecurse;
import std.path : absolutePath, buildPath, dirName;
import std.stdio : File, stderr;

/// What a development run asked for.
struct DevelopmentRequest
{
    bool overlay;
    bool designerLink;
    /// Where a capture that starts with the game is written, or null for none.
    string profileOutput;
    size_t profileFrames;
    /// Where captures made during the run are written.
    string captureDirectory;
    bool headless;
    MovieOptions movie;
}

/// A view of the session, such as the overlay. It draws nothing by itself.
interface DevelopmentView
{
    /// Brings the view up to date. Called after every tick and about sixty times a second while the game is held.
    void refresh();
    /// The game stopped at a breakpoint.
    void scriptStopped();
    /// Draws a frame while the game is held.
    void drawHeld();
    void close();
}

alias DevelopmentViewFactory = DevelopmentView function(EngineContext context, DevelopmentSession session,
    out string error);

/// Set by the windowed development Player. The headless one has no overlay to link.
DevelopmentViewFactory developmentOverlayFactory;

final class DevelopmentSession : DevelopmentTools
{
    const DevelopmentRequest request;
    private EngineContext context;
    private DevelopmentClock clock;
    private Movie movie;
    private string movieMessage;

    bool recording() { return movie !is null && movie.active(); }
    string recordingStatus() { return recording() ? movie.progress() : movieMessage; }

    string startMovie(MovieOptions options)
    {
        if (paused() || (scriptDebugger !is null && scriptDebugger.stopped()))
            return "Resume the game before recording.";
        if (movie is null) movie = new Movie;
        if (auto problem = movie.start(context, options)) return problem;
        clock.movieTime(request.movie.destination.length ? 0 : movie.nextTime());
        changed();
        return null;
    }

    bool stopMovie(string failure = null)
    {
        if (!recording()) return true;
        auto problem = movie.finish();
        clock.endMovie();
        movieMessage = failure.length ? failure : problem.length ? problem : "Saved " ~ movie.progress() ~ " to " ~ movie.destination();
        if (failure.length || problem.length) stderr.writeln("bluelava-player: ", movieMessage);
        else stderr.writeln("bluelava-player: info: ", movieMessage);
        changed();
        return !failure.length && !problem.length;
    }

    private SimulationControl simulationControl;
    private ScriptDebugger scriptDebugger;
    private DevelopmentView overlay;
    private DesignerLink link;
    private string game;
    private sulfur_runtime_hook startupHook;
    private sulfur_runtime_hook beginHook;
    private sulfur_runtime_hook endHook;
    private bool attached;
    private bool closed;

    private FrameCapture frames;
    private bool capturing;
    private bool startupCapture;
    private MonoTime tickStarted;
    private ulong tickTime;
    private bool tickOpen;
    private ulong chosenFrame = ulong.max;
    private FrameProfiler[] heldProfilers;
    private string message;

    private PhysicsWatch physics;
    private PropertyEdit[] waitingEdits;
    private EditResult editResult;
    private InstanceKey selection;
    private bool selectionExists;
    private InstanceDetails selectedDetails;
    private DomainRow[] rows;
    private MonoTime refreshed;
    private bool refreshWanted = true;
    private ulong changes = 1;

    this(DevelopmentRequest request)
    {
        this.request = request;
        if (interactive() || request.movie.destination.length)
            clock = new DevelopmentClock;
    }

    /// Whether the run can be paused and inspected. A plain capture leaves the game as it is.
    bool interactive() const
    {
        return request.overlay || request.designerLink;
    }

    EngineContext engine() { return context; }
    SimulationControl simulation() { return simulationControl; }
    ScriptDebugger scripts() { return scriptDebugger; }

    // --- DevelopmentTools ---

    void configure(ref EngineConfig config)
    {
        if (clock !is null)
            clock.install(config);
    }

    bool attach(EngineContext context, string gameIdentifier, out string error)
    {
        this.context = context;
        game = gameIdentifier;
        attached = true;
        if (context.registerRuntimeHook(SULFUR_RUNTIME_BEGIN_TICK, int.max, &beginTick, cast(void*) this,
                &beginHook) != SULFUR_STATUS_SUCCESS ||
            context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, int.min, &endTick, cast(void*) this, &endHook) !=
                SULFUR_STATUS_SUCCESS)
        {
            error = "unable to attach the development tools to the Runtime";
            return false;
        }
        if (request.overlay || request.movie.destination.length)
        {
            cast(void) context.modules().activateCapabilities([graphicsCapability, videoRecordingCapability]);
            if (request.movie.destination.length)
            {
                if (context.registerRuntimeHook(SULFUR_RUNTIME_STARTUP, int.min, &primeMovie, cast(void*)this,
                        &startupHook) != SULFUR_STATUS_SUCCESS)
                {
                    error = "Cannot install the movie clock.";
                    return false;
                }
                error = startMovie(request.movie);
                if (error.length) return false;
            }
        }
        if (!interactive())
            return true;

        physics = new PhysicsWatch;
        if (!physics.attach(context))
        {
            error = "unable to watch the physics events of the game";
            return false;
        }
        simulationControl = new SimulationControl(context, clock);
        simulationControl.whileHeld = &whileHeld;
        simulationControl.holdChanged = &holdChanged;
        scriptDebugger = new ScriptDebugger(clock);
        scriptDebugger.hold = &holdForScript;
        scriptDebugger.programsChanged = &changed;
        scriptDebugger.breakpointDropped = &reportDroppedBreakpoint;
        context.development().scripts = scriptDebugger;
        if (request.overlay)
        {
            if (developmentOverlayFactory is null)
            {
                error = "this Player has no window for the Designer overlay";
                return false;
            }
            overlay = developmentOverlayFactory(context, this, error);
            if (overlay is null)
                return false;
        }
        if (request.designerLink)
            link = new DesignerLink(this);
        return true;
    }

    void started()
    {
        if (request.profileOutput.length != 0)
        {
            startupCapture = true;
            startCapture(request.profileFrames == 0 ? defaultCapturedFrames : request.profileFrames, true);
        }
    }

    void finish()
    {
        if (closed)
            return;
        closed = true;
        stopMovie();
        if (startupCapture)
            finishStartupCapture();
        stopCapture();
        if (simulationControl !is null)
            simulationControl.end();
        if (link !is null)
            link.close();
        if (overlay !is null)
            overlay.close();
        if (scriptDebugger !is null)
            scriptDebugger.close();
        if (context is null || context.isDestroyed())
            return;
        if (physics !is null)
            physics.close();
        context.development() = DevelopmentHooks.init;
        if (startupHook != 0)
            cast(void) context.removeRuntimeHook(startupHook);
        if (beginHook != 0)
            cast(void) context.removeRuntimeHook(beginHook);
        if (endHook != 0)
            cast(void) context.removeRuntimeHook(endHook);
    }

    /// Sets or clears a breakpoint and says when that is not possible.
    void setBreakpoint(string resource, int line, bool set)
    {
        if (scriptDebugger.setBreakpoint(resource, line, set) == 0)
            reportDroppedBreakpoint(Breakpoint(resource, line));
        changed();
    }

    private void reportDroppedBreakpoint(Breakpoint breakpoint)
    {
        notify("The breakpoint on line " ~ breakpoint.line.to!string ~ " was removed. No statement there can stop.");
    }

    // --- Simulation ---

    bool paused() const
    {
        return simulationControl !is null && simulationControl.paused();
    }

    void pause()
    {
        simulationControl.pause();
        changed();
    }

    /// Lets the simulation run, and a script that stopped at a breakpoint as well.
    void resume()
    {
        simulationControl.resume();
        if (scriptDebugger.stopped())
            scriptDebugger.proceed(ScriptStep.resume);
        changed();
    }

    /// Advances a paused simulation by one step. A script that stopped must go on first.
    bool stepSimulation()
    {
        if (scriptDebugger.stopped() || !simulationControl.step())
            return false;
        changed();
        return true;
    }

    void continueScript(ScriptStep step)
    {
        if (!scriptDebugger.stopped())
            return;
        scriptDebugger.proceed(step);
        changed();
    }

    /// Ends the game as if its window was closed.
    void stopGame()
    {
        letGo();
        cast(void) context.requestStop();
    }

    /// Lets a held game go on for good, so it can end as usual.
    void letGo()
    {
        simulationControl.end();
        scriptDebugger.end();
    }

    private void holdForScript(scope bool delegate() released)
    {
        if (overlay !is null)
            overlay.scriptStopped();
        changed();
        simulationControl.hold(released);
    }

    private void holdChanged(bool held)
    {
        // A capture can start or stop during the hold, so the one that was told about it is kept.
        if (held)
        {
            heldProfilers ~= context.development().profiler;
            if (heldProfilers[$ - 1] !is null)
                heldProfilers[$ - 1].enter(ProfileSection.excluded);
            if (capturing)
                frames.markHeld();
        }
        else
        {
            if (heldProfilers[$ - 1] !is null)
                heldProfilers[$ - 1].leave();
            heldProfilers = heldProfilers[0 .. $ - 1];
        }
        changed();
    }

    private void whileHeld()
    {
        refreshViews();
        if (overlay !is null)
            overlay.drawHeld();
    }

    // --- Instances ---

    /// Every domain and its instances, as of the last refresh.
    const(DomainRow)[] domains() const
    {
        return rows;
    }

    InstanceKey selected() const
    {
        return selection;
    }

    /// The selected instance, or null when none is selected or it was removed.
    const(InstanceDetails)* details() const
    {
        return selectionExists ? &selectedDetails : null;
    }

    /// Selects an instance, or a domain with a key that names no entity.
    void select(InstanceKey key)
    {
        if (key != selection)
            editResult = EditResult.init;
        selection = key;
        if (physics !is null)
            physics.watch(key.domain, key.entity);
        refreshSelection();
        changed();
    }

    private void refreshSelection()
    {
        selectionExists = false;
        if (!selection.valid())
        {
            if (selection.domain != 0 && selectedDomain() is null)
            {
                notify("The selected domain was removed.");
                selection = InstanceKey.init;
            }
            return;
        }
        InstanceDetails found;
        if (inspectInstance(context, selection, physics, found))
        {
            selectedDetails = found;
            selectionExists = true;
            return;
        }
        // A new instance in the same slot is not the one that was chosen.
        notify(selectedDetails.key == selection ? "'" ~ selectedDetails.name ~ "' was removed."
            : "The selected instance was removed.");
        selection = InstanceKey.init;
        selectedDetails = InstanceDetails.init;
        editResult = EditResult.init;
    }

    /// The domain of the selection, or null without one.
    const(DomainRow)* selectedDomain() const
    {
        foreach (ref row; rows)
            if (row.id == selection.domain)
                return &row;
        return null;
    }

    // --- Edits ---

    /// Changes a value of a live instance: at once while the simulation is paused, and otherwise before the next
    /// tick. `lastEdit` then says what became of it.
    void edit(PropertyEdit wanted)
    {
        waitingEdits ~= wanted;
        if (simulationControl.held() && !scriptDebugger.stopped())
            applyEdits();
        else
            editResult = EditResult(wanted, false, scriptDebugger.stopped()
                ? wanted.property ~ " changes before the next tick, once the stopped script has finished." : null);
        changed();
    }

    /// Reports an edit that was not even tried.
    void refuseEdit(PropertyEdit wanted, string why)
    {
        editResult = EditResult(wanted, false, wanted.property ~ " was not changed. " ~ why);
        changed();
    }

    /// The outcome of the last edit of the selected instance. Its message is null without one.
    EditResult lastEdit() const
    {
        return editResult;
    }

    private void applyEdits()
    {
        auto edits = waitingEdits;
        waitingEdits = null;
        foreach (wanted; edits)
        {
            try
                editResult = applyEdit(context, wanted);
            catch (Exception failure)
                editResult = EditResult(wanted, false, wanted.property ~ " was not changed. " ~ failure.msg);
            if (editResult.edit.instance != selection)
                notify(editResult.message);
            else if (editResult.applied)
                refreshSelection();
            changed();
        }
    }

    // --- Capture ---

    bool isCapturing() const
    {
        return capturing;
    }

    const(FrameCapture) capture() const
    {
        return frames;
    }

    /// Whether scripts run with breakpoint checks, which take processor time of their own.
    bool scriptChecks() const
    {
        if (scriptDebugger is null)
            return false;
        foreach (program; scriptDebugger.loadedPrograms())
            if (program.supported())
                return true;
        return false;
    }

    void startCapture(size_t capacity = defaultCapturedFrames, bool keepFirst = false)
    {
        if (capturing)
            return;
        ProfileCounters counters;
        counters.sections[ProfileSection.simulation] = true;
        counters.sections[ProfileSection.scripting] =
            context.modules().activeModule(gameplayScriptingModuleIdentifier) !is null;
        counters.sections[ProfileSection.physics] = context.modules().capabilityProvider("bluelava.physics") !is null;
        counters.sections[ProfileSection.render] = context.modules().capabilityProvider(windowCapability) !is null ||
            context.modules().capabilityProvider(graphicsCapability) !is null;
        counters.sections[ProfileSection.tools] = request.overlay;
        frames = new FrameCapture(counters, capacity, keepFirst);
        chosenFrame = ulong.max;
        capturing = true;
        context.development().profiler = frames;
        changed();
    }

    void stopCapture()
    {
        if (!capturing)
            return;
        if (tickOpen)
        {
            // No next begin-tick callback on a controlled stop. Finish the last tick
            // using its measured duration instead of losing its systems and results.
            auto elapsed = (MonoTime.currTime - tickStarted).total!"nsecs";
            frames.frame(clock is null ? tickTime + elapsed : clock.now());
            tickOpen = false;
        }
        capturing = false;
        context.development().profiler = null;
        changed();
    }

    /// The frame shown in detail: the chosen one, or the newest. -1 without any.
    ptrdiff_t selectedFrame() const
    {
        if (frames is null || frames.length == 0)
            return -1;
        const ptrdiff_t chosen = chosenFrame == ulong.max ? -1 : frames.find(chosenFrame);
        return chosen >= 0 ? chosen : cast(ptrdiff_t) frames.length - 1;
    }

    /// Chooses a captured frame by its number, or the newest with `ulong.max`.
    void selectFrame(ulong number)
    {
        chosenFrame = number;
        changed();
    }

    /// Writes the capture to `path`, or to a new file of its own. Returns the file, or null.
    string exportCapture(string path = null)
    {
        import std.datetime.systime : Clock;
        import std.string : replace;

        if (frames is null || frames.length == 0)
        {
            notify("There are no captured frames to export.");
            return null;
        }
        if (path.length == 0)
        {
            auto now = Clock.currTime();
            now.fracSecs = typeof(now.fracSecs).zero;
            path = buildPath(request.captureDirectory, "profile-" ~ now.toISOString() ~ ".json");
        }
        try
        {
            mkdirRecurse(dirName(absolutePath(path)));
            auto file = File(path, "wb");
            file.rawWrite(frames.toJson(game, request.headless, scriptChecks()));
            file.close();
        }
        catch (Exception failure)
        {
            notify("The capture could not be written: " ~ failure.msg);
            return null;
        }
        notify("Capture written to " ~ path);
        return path;
    }

    private void finishStartupCapture()
    {
        startupCapture = false;
        stopCapture();
        const string path = exportCapture(request.profileOutput);
        if (path.length != 0)
            stderr.writeln("bluelava-player: info: ", frames.length, " captured frames written to ", path, ".");
        else
            stderr.writeln("bluelava-player: ", message);
    }

    // --- Views ---

    /// The last thing worth telling the developer, or null.
    string notice() const
    {
        return message;
    }

    void notify(string text)
    {
        message = text;
        changed();
    }

    /// Counts the changes of everything the views show.
    ulong revision() const
    {
        return changes;
    }

    void changed()
    {
        ++changes;
        refreshWanted = true;
    }

    private void refreshViews()
    {
        // Live values change all the time. Ten times a second is enough to read them.
        const now = MonoTime.currTime;
        if (refreshWanted || now - refreshed >= 100.msecs)
        {
            refreshWanted = false;
            refreshed = now;
            rows = inspectDomains(context);
            ulong[] live;
            foreach (row; rows)
                live ~= row.id;
            physics.keep(live);
            refreshSelection();
            ++changes;
        }
        if (link !is null)
            link.refresh();
        if (overlay !is null)
            overlay.refresh();
    }

    private static extern(C) sulfur_status primeMovie(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick,
        void* user)
    {
        auto self = cast(DevelopmentSession) user;
        self.clock.movieTime(self.movie.nextTime());
        return SULFUR_STATUS_SUCCESS;
    }

    private static extern(C) sulfur_status beginTick(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick,
        void* user)
    {
        auto self = cast(DevelopmentSession) user;
        try
        {
            if (self.capturing)
            {
                self.tickStarted = MonoTime.currTime;
                self.tickTime = self.clock !is null ? self.clock.now() : tick.elapsed_ns;
                self.tickOpen = self.frames.frame(self.tickTime, tick.tick);
                if (!self.tickOpen)
                {
                    if (self.startupCapture) self.finishStartupCapture();
                    else self.stopCapture();
                }
            }
            if (self.simulationControl !is null)
                self.simulationControl.beginTick();
            // No system runs yet, so the whole tick sees the new values.
            self.applyEdits();
        }
        catch (Exception failure)
        {
            self.report(failure);
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private static extern(C) sulfur_status endTick(sulfur_runtime* runtime, const(sulfur_runtime_context)* tick,
        void* user)
    {
        auto self = cast(DevelopmentSession) user;
        try
        {
            if (self.recording())
            {
                string failure;
                try { failure = self.movie.capture(); }
                catch (Exception ex) { failure = ex.msg; }
                if (failure.length || self.movie.full())
                {
                    bool saved = self.stopMovie(failure);
                    if (self.request.movie.destination.length)
                    {
                        if (!saved)
                            return SULFUR_STATUS_INVALID_ARGUMENT;
                        cast(void) self.context.requestStop();
                    }
                }
                else self.clock.movieTime(self.movie.nextTime());
            }
            if (self.interactive())
            {
                auto profiler = self.context.development().profiler;
                if (profiler !is null)
                    profiler.enter(ProfileSection.tools);
                scope (exit)
                {
                    if (profiler !is null)
                        profiler.leave();
                }
                if (self.simulationControl.stepping())
                    self.refreshWanted = true;
                self.refreshViews();
            }
        }
        catch (Exception failure)
        {
            self.report(failure);
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private void report(Exception failure)
    {
        stderr.writeln("bluelava-player: development tools: ", failure.msg);
    }
}

version (unittest)
{
    import bluelava.core.domain : Domain;
    import bluelava.core.domain_types : DomainConfig, DomainStatus, DomainStepMode;
    import bluelava.core.entity_model : Entity, EntityConfig, EntityStatus;
    import bluelava.core.system : SystemDescriptor, SystemPhase, SystemStatus;
    import core.thread : Thread;
    import std.algorithm.searching : canFind;

    private extern(C) bool countUpdate(void* domain, ulong delta, uint worker, void* user)
    {
        ++*cast(ulong*) user;
        return true;
    }

    /// Stands in for the overlay, which needs a window.
    private final class TestView : DevelopmentView
    {
        void delegate() refreshed;
        bool closed;

        void refresh()
        {
            if (refreshed !is null)
                refreshed();
        }

        void scriptStopped() {}
        void drawHeld() {}
        void close() { closed = true; }
    }

    private TestView testView;

    private DevelopmentView openTestView(EngineContext, DevelopmentSession, out string)
    {
        testView = new TestView;
        return testView;
    }
}

// A paused simulation stands still, one step advances it by exactly one update, and an instance that is gone is no
// longer selected.
unittest
{
    DevelopmentRequest request;
    request.overlay = true;
    auto session = new DevelopmentSession(request);
    developmentOverlayFactory = &openTestView;
    scope (exit) developmentOverlayFactory = null;

    EngineConfig config;
    config.mode = EngineExecutionMode.manual;
    session.configure(config);
    auto context = EngineContext.create(config);
    scope (exit) context.destroy();
    DomainConfig domainConfig;
    domainConfig.identifier = domainConfig.name = domainConfig.description = "level";
    domainConfig.stepMode = DomainStepMode.fixed;
    domainConfig.fixedDeltaNanoseconds = domainConfig.updateIntervalNanoseconds = 1_000_000;
    Domain domain;
    assert(context.domains().create(domainConfig, domain) == DomainStatus.success);
    ulong updates;
    SystemDescriptor counter;
    counter.identifier = counter.displayName = "count";
    counter.phase = SystemPhase.fixedUpdate;
    import bluelava.core.system : SystemExecutionMode;
    counter.executionMode = SystemExecutionMode.parallel;
    assert(domain.systems().registerNative(counter, &countUpdate, &updates) == SystemStatus.success);
    ulong otherUpdates;
    counter.identifier = counter.displayName = "other";
    assert(domain.systems().registerNative(counter, &countUpdate, &otherUpdates) == SystemStatus.success);
    assert(domain.start() == DomainStatus.success);
    string error;
    assert(session.attach(context, "test", error), error);
    assert(context.initialize() == SULFUR_STATUS_SUCCESS);
    session.started();
    assert(!session.isCapturing() && session.capture() is null);

    void tick()
    {
        Thread.sleep(2.msecs);
        const sulfur_status status = context.tick();
        assert(status == SULFUR_STATUS_SUCCESS, status.to!string ~ " " ~ domain.lastStatus().to!string);
    }

    Entity create()
    {
        EntityConfig entityConfig;
        entityConfig.name = "Projectile";
        Entity entity;
        assert(domain.entities().create(entityConfig, entity) == EntityStatus.success);
        session.changed();
        tick();
        return entity;
    }

    tick();
    tick();
    assert(updates > 1);
    auto shot = create();
    assert(session.domains().length == 1 && session.domains()[0].instances.length == 1);
    const key = session.domains()[0].instances[0].key;
    session.select(key);
    assert(session.details() !is null && session.details().name == "Projectile");

    // Nothing moves between two steps, however long that takes.
    session.pause();
    ulong paused = updates;
    size_t looks;
    testView.refreshed = {
        if (!session.simulation().held())
            return;
        assert(updates == paused && session.details() !is null);
        if (++looks == 3)
            assert(session.stepSimulation());
    };
    tick();
    assert(looks == 3 && updates == paused + 1 && session.simulation().stepCount() == 1);
    paused = updates;
    looks = 0;
    testView.refreshed = {
        if (!session.simulation().held())
            return;
        assert(updates == paused);
        if (++looks == 3)
            session.resume();
    };
    tick();
    assert(looks == 3 && !session.paused());
    testView.refreshed = null;
    tick();
    assert(updates > paused);

    // The next instance can take the same slot and is not the selected one.
    assert(domain.entities().destroy(shot.id()) == EntityStatus.success);
    create();
    assert(session.details() is null && !session.selected().valid() && session.notice().canFind("removed"));
    assert(session.domains()[0].instances.length == 1 && session.domains()[0].instances[0].key != key);

    auto baseline = updates;
    assert(otherUpdates == baseline);
    session.startCapture();
    tick();
    tick();
    tick();
    session.stopCapture();
    assert(session.capture().length == 3 && session.selectedFrame() == 2);
    ulong count, other;
    foreach (i; 0 .. session.capture().length)
    foreach (s; session.capture()[i].systems)
    {
        assert(s.origin.domain == "level");
        if (!s.origin.system.length) continue;
        assert(s.parallel && s.origin.phase == "fixedUpdate");
        if (s.origin.system == "count") count += s.calls;
        if (s.origin.system == "other") other += s.calls;
    }
    assert(count && count == other && updates == baseline + count && otherUpdates == updates);
    session.finish();
    assert(testView.closed && context.development().hold is null && context.development().profiler is null);
}
