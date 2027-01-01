// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_runtime;

import bluelava.core.component_pool : ComponentLifecycleEvent, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.development : DebugProgram, DebugTarget, ProfileScope, ProfileSection, SimulationHold;
import bluelava.core.domain_types : DomainAuthority, DomainLifecycleState, DomainStepMode;
import bluelava.core.entity_model : Entity, EntityLifecycleEventKind, EntityLifecycleState,
    EntityReference;
import bluelava.core.manifest : GameManifest, ManifestStatus;
import bluelava.core.module_descriptors;
import bluelava.core.module_registry : ModuleActivationFailure, ModuleActivationStatus;
import bluelava.core.resource : ResourceId, validResourceReference;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.core.scripting_packages : packageScriptEvents, ScriptPackageApi;
import bluelava.core.scripting_persistence : persistenceScriptEvents, ScriptPersistenceApi;
import bluelava.core.scripting_session : ScriptSessionApi, sessionScriptEvents;
import bluelava.core.scripting_resource : ScriptResourceApi;
import bluelava.core.trust : ContentOrigin, NativeModuleSource;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import std.algorithm.iteration : splitter;
import std.algorithm.searching : canFind;
import std.string : startsWith;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : EntityLifecycleEvent, entityLifecycleEventType;
import bluelava.core.scripting;
import bluelava.core.system : SystemDescriptor, SystemExecutionContext, SystemExecutionMode,
    SystemPhase, SystemStatus, validateSystemDescriptor;
import bluelava.sulfur.native;
import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : Duration, hnsecs, MonoTime, msecs, seconds, usecs;
import std.conv : to;
import std.string : fromStringz, toStringz;

private extern(C) sulfur_status convertSettingsChanged(const(void)* data, void*,
    sulfur_embed_value* argument) nothrow
{
    import bluelava.core.configuration : ConfigurationChangedEvent;
    if (data is null || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    auto change = cast(const(ConfigurationChangedEvent)*) data;
    argument.kind = SULFUR_EMBED_U64;
    argument.as.u64 = change.revision;
    return SULFUR_STATUS_SUCCESS;
}

/// Loads a game's scripts into a context Core created for one parallel script system. Core
/// calls it on the thread that created the `ScriptRuntime`; the Player or Server loads the same
/// sources it loads into `ScriptRuntime.context()`, so the system's callback name resolves.
alias ScriptContextLoader = sulfur_status delegate(sulfur_embed_context* context,
    ScriptLanguage language, string systemIdentifier, ref sulfur_embed_diagnostic diagnostic);

/// `SULFUR_EMBED_MULTIPLE_CONTEXTS | SULFUR_EMBED_CONCURRENT_CONTEXTS | SULFUR_EMBED_THREAD_HANDOFF`
/// from `<sulfur/embed.h>`: what a parallel script system needs of its language. ImportC cannot
/// expand their `UINT64_C` definitions.
private enum ulong parallelContextCapabilities = (1UL << 32) | (1UL << 39) | (1UL << 41);

/// D's standard library counts wall-clock time in units of 100 nanoseconds.
private enum long hnsecsPerMillisecond = 10_000;

/// How long a gameplay script may take for one call.
private enum ulong callTimeLimitNanoseconds = 250_000_000;
/// How long one background update may compute.
private enum Duration backgroundUpdateLimit = 5.seconds;
/// The most one frame adds to that time, so a game that stops for a while does not use it up.
private enum Duration backgroundFrameLimit = 100.msecs;
/// How long a sandboxed background update may take. Its processor time is what limits it: its engine
/// calls wait for frames, which stop while the game is suspended.
private enum ulong backgroundWallNanoseconds = 24UL * 60 * 60 * 1_000_000_000;
/// How long the engine carries out the calls of background updates in one frame.
private enum Duration backgroundFrameTime = 2.msecs;
/// How long the engine waits for a background update to call it or to return before the frame goes on.
private enum Duration backgroundIdleTime = 200.usecs;

/// A call to the engine by an update on the update thread, waiting for the engine's thread.
private struct BackgroundCall
{
    BackgroundFunction target;
    sulfur_embed_context* context;
    void* object;
    const(sulfur_embed_value)* arguments;
    size_t count;
    sulfur_embed_value* result;
    sulfur_embed_diagnostic* diagnostic;
    sulfur_status status;
    bool answered;

    void run()
    {
        auto profiled = ProfileScope(target.runtime.engine.development.profiler, ProfileSection.scripting);
        status = target.call(context, object, cast(sulfur_embed_value*) arguments, count, result, diagnostic, target.user);
        if (status != SULFUR_STATUS_SUCCESS || result is null || result.owner !is null)
            return;
        // A borrowed result, such as text, lasts until the engine's thread answers another call.
        sulfur_embed_value borrowed = *result;
        *result = sulfur_embed_value.init;
        status = sulfur_embed_value_retain(&borrowed, result);
    }
}

/// An engine function bound to a script with background updates. Calls made on the update thread are
/// carried out on the engine's thread.
private final class BackgroundFunction
{
    ScriptRuntime runtime;
    sulfur_embed_native_function call;
    void* user;

    this(ScriptRuntime runtime, ScriptFunction bound)
    {
        this.runtime = runtime;
        call = bound.call;
        user = bound.user;
    }

    static extern(C) sulfur_status invoke(sulfur_embed_context* context, void* object,
        const(sulfur_embed_value)* arguments, size_t count, sulfur_embed_value* result,
        sulfur_embed_diagnostic* diagnostic, void* user) nothrow
    {
        try
        {
            auto self = cast(BackgroundFunction) user;
            ScriptUpdateThread thread = self.runtime.updateThread;
            if (thread is null || !thread.isCurrent())
                return self.call(context, object, cast(sulfur_embed_value*) arguments, count, result, diagnostic, self.user);
            // The engine's thread cannot keep a function that belongs to a running script.
            foreach (index; 0 .. count)
            {
                if (arguments[index].kind != SULFUR_EMBED_CALLABLE)
                    continue;
                if (diagnostic !is null)
                    setDiagnostic(*diagnostic, SULFUR_EMBED_ERROR_CONVERSION,
                        "a background update must pass a callback by its function name");
                return SULFUR_STATUS_INVALID_ARGUMENT;
            }
            auto call = BackgroundCall(self, context, object, arguments, count, result, diagnostic);
            thread.callEngine(call);
            return call.status;
        }
        catch (Exception)
        {
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }
}

/// The one thread that runs the background updates of an engine's in-process scripts, one after the
/// other. An update that calls the engine waits until the engine's thread carries the call out in
/// `service`, so scripts never touch the engine from here.
private final class ScriptUpdateThread
{
    private enum size_t stackBytes = 8 * 1024 * 1024;
    private Thread thread;
    private Mutex mutex;
    /// Signals the update thread: an update was submitted, or a call answered.
    private Condition work;
    /// Signals the engine's thread: the update called the engine or returned.
    private Condition progress;
    private ScriptRuntime firstQueued;
    private ScriptRuntime current;
    private BackgroundCall* call;
    private bool stopping;

    this()
    {
        mutex = new Mutex;
        work = new Condition(mutex);
        progress = new Condition(mutex);
        thread = new Thread(&run, stackBytes);
        thread.isDaemon = true;
        thread.start();
    }

    bool isCurrent()
    {
        return Thread.getThis() is thread;
    }

    void submit(ScriptRuntime runtime)
    {
        synchronized (mutex)
        {
            runtime.updateReturned = false;
            runtime.nextQueued = null;
            ScriptRuntime* last = &firstQueued;
            while (*last !is null)
                last = &(*last).nextQueued;
            *last = runtime;
            work.notify();
        }
    }

    /// Takes back an update that has not started.
    bool withdraw(ScriptRuntime runtime)
    {
        synchronized (mutex)
        {
            for (ScriptRuntime* queued = &firstQueued; *queued !is null; queued = &(*queued).nextQueued)
            {
                if (*queued is runtime)
                {
                    *queued = runtime.nextQueued;
                    return true;
                }
            }
        }
        return false;
    }

    bool isRunning(ScriptRuntime runtime)
    {
        synchronized (mutex)
            return current is runtime;
    }

    /// Carries out the engine calls of the runtime's update until it returns, `deadline` passes or it
    /// computes for longer than `backgroundIdleTime`. True once it has returned.
    bool service(ScriptRuntime runtime, MonoTime deadline)
    {
        synchronized (mutex)
        {
            MonoTime idle = MonoTime.currTime + backgroundIdleTime;
            while (!runtime.updateReturned)
            {
                if (current !is runtime && (current !is null || firstQueued !is runtime))
                    return false;
                if (call !is null)
                {
                    BackgroundCall* pending = call;
                    call = null;
                    mutex.unlock();
                    scope (exit)
                    {
                        mutex.lock();
                        pending.answered = true;
                        work.notify();
                        idle = MonoTime.currTime + backgroundIdleTime;
                    }
                    pending.run();
                    continue;
                }
                const MonoTime now = MonoTime.currTime;
                const MonoTime until = deadline < idle ? deadline : idle;
                if (now >= until)
                    return false;
                progress.wait(until - now);
            }
            return true;
        }
    }

    void callEngine(ref BackgroundCall request)
    {
        synchronized (mutex)
        {
            call = &request;
            progress.notify();
            while (!request.answered)
                work.wait();
        }
    }

    /// Ends the thread. No update may be running.
    void stop()
    {
        synchronized (mutex)
        {
            stopping = true;
            work.notify();
        }
        thread.join();
    }

    private void run()
    {
        while (true)
        {
            ScriptRuntime runtime;
            synchronized (mutex)
            {
                while (firstQueued is null && !stopping)
                    work.wait();
                if (firstQueued is null)
                    return;
                runtime = firstQueued;
                firstQueued = runtime.nextQueued;
                current = runtime;
            }
            runtime.runUpdate();
            synchronized (mutex)
            {
                runtime.updateReturned = true;
                current = null;
                progress.notify();
            }
        }
    }
}

/// One Sulfur Embed context bound to the Blue Lava engine API of one engine context.
///
/// Sulfur owns the language runtimes, finds the one for the chosen language and executes
/// scripts. The Player or Server chooses the language and loads scripts with
/// `sulfur_embed_execute` on `context()`. This object enforces the scripting
/// configuration, installs the permitted engine functions and owns the system and event
/// registrations scripts make. Create, use and destroy it on the engine Runtime's owner thread;
/// call `destroy` explicitly, it is not left to garbage collection.
final class ScriptRuntime
{
    private EngineContext engine;
    private ScriptApi api;
    private string adapterName;
    private sulfur_embed_configuration embedConfiguration;
    private ScriptExecutionPolicy executionPolicy;
    /// Lets a development host stop this script at breakpoints, or null.
    private DebugTarget debugTarget;
    private sulfur_embed_value_limits valueLimits;
    private sulfur_embed_webassembly_configuration webAssemblyConfiguration;
    private ScriptContextLoader contextLoader;
    private sulfur_status delegate(sulfur_embed_context*, ref sulfur_embed_diagnostic) artifactLoader;
    private sulfur_status delegate(ScriptRuntime, ref sulfur_embed_diagnostic) workerLoader;
    private string workerPath;
    private sulfur_embed_context* nativeContext;
    private sulfur_sandbox* sandbox;
    private sulfur_embed_sandbox_broker* broker;
    /// A call is running that cannot be nested: a worker request, or an in-process call of an
    /// adapter that is not re-entrant. Events raised meanwhile are deferred until it returns.
    private bool exclusiveCall;
    private bool managedCallbacks;
    private bool callbacksEnabled = true;
    private ulong nextCallback = 1;
    private GameplayCallback[ulong] callbacks;
    private ulong nextEvent = 1;
    private ulong activeEvent;
    private const(sulfur_embed_value)* activeEventPayload;
    private ScriptFunction[] boundFunctions;
    private sulfur_embed_binding[] bindings;
    private ScriptSystem[] systems;
    private bool[sulfur_embed_registration] eventRegistrations;
    private ScriptEvent[string] additionalEvents;
    private bool destroyed;
    private bool[sulfur_embed_registration] timerRegistrations;
    private string callbackFailure;
    /// Whether updates run away from the engine's thread: on `updateThread`, or in the sandbox worker.
    private bool background;
    private ScriptUpdateThread updateThread;
    /// An update was started with `beginUpdate` and not yet ended. Only the engine's thread uses it.
    private bool updating;
    /// The engine's thread is carrying out calls of this script's update.
    private bool servicing;
    /// Guarded by the update thread's lock.
    private bool updateReturned;
    private ScriptRuntime nextQueued;
    private sulfur_embed_request updateRequest;
    private const(char)* updateEntry;
    private sulfur_embed_value[3] updateArguments;
    private sulfur_embed_value updateResult;
    private sulfur_embed_diagnostic updateDiagnostic;
    private sulfur_status updateStatus;
    private MonoTime updateServiced;
    private Duration updateComputed;
    private bool updateInterrupted;
    /// Callbacks that came due during an update, and callables released during it.
    private GameplayCallback[] waitingCallbacks;
    private sulfur_embed_value[] releasedCallables;

    private this(EngineContext engineContext, string language)
    {
        engine = engineContext;
        api = new ScriptApi(engineContext);
        api.enableStructuredValues(&sulfur_embed_value_retain, &sulfur_embed_buffer_contiguous);
        adapterName = language;
    }

    /// Opens a Sulfur Embed context for `language`, which Sulfur finds among the language
    /// runtimes installed with the application. `embedConfig` supplies adapter configuration and
    /// limits; its execution policy is replaced by the one built from `config`.
    /// `additionalFunctions` adds functions of other engine surfaces, such as the resource surface.
    static sulfur_status create(EngineContext engine, const ScriptingConfig config, ScriptLanguage language,
        sulfur_embed_configuration embedConfig, ScriptFunction[] additionalFunctions, out ScriptRuntime runtime,
        out sulfur_embed_diagnostic diagnostic, const ScriptEvent[] events = null)
    {
        if (!config.languageEnabled(language))
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY,
                "Script language disabled by configuration: " ~ to!string(language));
            return SULFUR_STATUS_UNSUPPORTED;
        }

        return create(engine, config, to!string(language), embedConfig, additionalFunctions,
            runtime, diagnostic, events);
    }

    package static sulfur_status create(EngineContext engine, const ScriptingConfig config, string language,
        sulfur_embed_configuration embedConfig, ScriptFunction[] additionalFunctions, out ScriptRuntime runtime,
        out sulfur_embed_diagnostic diagnostic, const ScriptEvent[] events = null, string worker = null,
        bool managedCallbacks = false, bool background = false, DebugTarget debugTarget = null)
    {
        if (engine is null || engine.isDestroyed() || language.length == 0)
            return SULFUR_STATUS_INVALID_ARGUMENT;

        auto created = new ScriptRuntime(engine, language);
        created.managedCallbacks = managedCallbacks;
        created.callbacksEnabled = !managedCallbacks;
        created.background = background;
        created.debugTarget = debugTarget;
        foreach (event; events)
        {
            if (!config.surfaceEnabled(event.surface, event.namedSurface))
                continue;
            if (event.name.length == 0 || event.type is null || event.convert is null ||
                event.name == "entity_lifecycle" || event.name == "component_lifecycle" ||
                event.name in created.additionalEvents)
            {
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_CONVERSION, "Invalid additional script event");
                return SULFUR_STATUS_INVALID_ARGUMENT;
            }
            created.additionalEvents[event.name] = event;
        }
        ScriptFunction[] functions = created.api.functions() ~ created.functions() ~ additionalFunctions;
        if (config.surfaceEnabled(ScriptApiSurface.settings) && worker.length == 0 &&
            config.mode != ScriptExecutionModeSelection.sandboxed &&
            config.profile != SULFUR_EXECUTION_GAME_MOD && config.profile != SULFUR_EXECUTION_X3D)
        {
            functions ~= created.api.settingsFunctions();
            import bluelava.core.configuration : configurationChangedEventType;
            created.additionalEvents["settings_changed"] = ScriptEvent(ScriptApiSurface.settings,
                "settings_changed", &configurationChangedEventType, &convertSettingsChanged);
        }
        ScriptExecutionPolicy policy;
        sulfur_status status = buildScriptExecutionPolicy(config, functions, policy,
            worker.length == 0 ? SULFUR_EXECUTION_FINITE : SULFUR_EXECUTION_PERSISTENT, language);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, "Invalid scripting execution policy");
            return status;
        }
        if (debugTarget !is null)
            policy.grantBinding(debugTarget.bindingName());
        if (background)
        {
            // The sustained processor rate of the sandbox stays as it is.
            if (policy.policy.session.request_cpu_ns < policy.policy.session.cpu_ns.burst)
                policy.policy.session.request_cpu_ns = policy.policy.session.cpu_ns.burst;
            policy.policy.session.request_wall_ns = backgroundWallNanoseconds;
        }
        created.executionPolicy = policy;
        created.embedConfiguration = embedConfig;
        created.embedConfiguration.execution_policy = &created.executionPolicy.policy;
        // Script contexts serialize values within the scripting budget of the game's
        // configuration, unless the caller supplies limits. Scripts cannot change it.
        if (embedConfig.value_limits !is null)
        {
            created.valueLimits = *embedConfig.value_limits;
        }
        else
        {
            import bluelava.core.serialization : resolveSerializationBudgets, SerializationWorkload;
            created.valueLimits = resolveSerializationBudgets(engine.configuration())
                .local(SerializationWorkload.scripting).limits();
        }
        created.embedConfiguration.value_limits = &created.valueLimits;
        PropertyValue instructionLimit;
        if (language == ScriptLanguage.webassembly.to!string && embedConfig.adapter_config is null &&
            engine.configuration().get(scriptingWebAssemblyInstructionLimitSetting, instructionLimit))
        {
            if (worker.length != 0)
            {
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, "the Sulfur WebAssembly sandbox worker " ~
                    "cannot apply the game's " ~ scriptingWebAssemblyInstructionLimitSetting);
                return SULFUR_STATUS_UNSUPPORTED;
            }
            created.webAssemblyConfiguration.instruction_limit = cast(uint) instructionLimit.unsignedValue;
            created.embedConfiguration.adapter_config = &created.webAssemblyConfiguration;
        }
        ScriptFunction[] permitted = permittedScriptFunctions(created.executionPolicy, functions);
        if (debugTarget !is null)
        {
            ScriptFunction check = ScriptFunction(ScriptApiSurface.core, debugTarget.bindingName(),
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptRuntime, "debugCheck", "debug_check"), cast(void*) created);
            check.namedSurface = debugTarget.bindingName();
            permitted ~= check;
        }
        if (worker.length != 0)
        {
            created.workerPath = worker;
            status = created.openWorker(worker, permitted, diagnostic);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                created.destroy();
                return status;
            }
        }
        else
        {
            if (background)
            {
                foreach (ref function_; permitted)
                {
                    function_.user = cast(void*) new BackgroundFunction(created, function_);
                    function_.call = &BackgroundFunction.invoke;
                }
            }
            status = openBoundContext(language, created.embedConfiguration, permitted,
                created.nativeContext, created.bindings, diagnostic, managedCallbacks, &created.boundFunctions,
                background || debugTarget !is null ? 0 : callTimeLimitNanoseconds);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
            enum ulong threadHandoff = 1UL << 41;
            if (background && (sulfur_embed_context_adapter(created.nativeContext).capabilities & threadHandoff) == 0)
            {
                created.destroy();
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY,
                    "the " ~ language ~ " runtime cannot run updates in the background");
                return SULFUR_STATUS_UNSUPPORTED;
            }
        }
        runtime = created;
        return SULFUR_STATUS_SUCCESS;
    }

    version (Windows)
    {
        private sulfur_status openWorker(string worker, ScriptFunction[] permitted,
            ref sulfur_embed_diagnostic diagnostic)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, "Sandbox workers are unavailable on Windows");
            return SULFUR_STATUS_UNSUPPORTED;
        }
    }
    else
    {
        private sulfur_status openWorker(string worker, ScriptFunction[] permitted,
            ref sulfur_embed_diagnostic diagnostic)
        {
            sulfur_sandbox_diagnostic launch;
            string runtimeLibraries = scriptRuntimeLibraryDirectory(adapterName, worker);
            sulfur_status status = sulfur_sandbox_create_with_runtime(worker.toStringz,
                runtimeLibraries.length == 0 ? null : runtimeLibraries.toStringz,
                &executionPolicy.policy, &sandbox, &launch);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                workerDiagnostic(launch, diagnostic);
                return status;
            }
            sulfur_sandbox_state state;
            status = waitWorker(SULFUR_SANDBOX_STARTING, state);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                workerFailure(status, "wait for the worker to start", diagnostic);
                return status;
            }
            if (state != SULFUR_SANDBOX_IDLE)
            {
                sulfur_sandbox_diagnostic failure = sulfur_sandbox_last_diagnostic(sandbox);
                enum loaderFailure = 127;
                if (failure.exit_code == loaderFailure)
                    setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, missingScriptRuntime(adapterName));
                else
                    workerDiagnostic(failure, diagnostic);
                return SULFUR_STATUS_INITIALIZATION_FAILED;
            }
            status = sulfur_embed_sandbox_broker_create(&executionPolicy.policy, &broker);
            if (status == SULFUR_STATUS_SUCCESS)
                status = sulfur_sandbox_set_broker(sandbox, &sulfur_embed_sandbox_broker_handle, broker);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                workerFailure(status, "configure the binding broker", diagnostic);
                return status;
            }

            foreach (function_; permitted)
            {
                ScriptSignature* types = function_.signature is null ? function_.portableSignature : function_.signature;
                if (types is null)
                    continue;

                sulfur_embed_binding binding;
                binding.space = scriptBindingSpace.ptr;
                binding.name = function_.name.toStringz;
                binding.kind = SULFUR_EMBED_BIND_FUNCTION;
                __traits(getMember, binding.as, "function").call = function_.call;
                __traits(getMember, binding.as, "function").user = function_.user;
                sulfur_embed_signature signature = sulfur_embed_signature(types.parameters.ptr,
                    types.parameters.length, types.result, types.optionalCount);
                status = sulfur_embed_sandbox_broker_add_typed(broker, &binding, &signature);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    workerFailure(status, "authorize binding '" ~ function_.name ~ "'", diagnostic);
                    return status;
                }

                sulfur_embed_request request;
                request.operation = SULFUR_EMBED_REGISTER_TYPED_BINDING;
                request.as.typed_binding.binding = &binding;
                request.as.typed_binding.signature = &signature;
                status = execute(request, null, diagnostic);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    if (diagnostic.message[0] == 0)
                    {
                        workerFailure(status, "register binding '" ~ function_.name ~ "'", diagnostic);
                    }
                    return status;
                }
                boundFunctions ~= function_;
            }
            return SULFUR_STATUS_SUCCESS;
        }

        private void workerFailure(sulfur_status status, string action,
            ref sulfur_embed_diagnostic diagnostic)
        {
            auto failure = sulfur_sandbox_last_diagnostic(sandbox);
            if (failure.failure != SULFUR_SANDBOX_OK)
            {
                workerDiagnostic(failure, diagnostic);
                return;
            }
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME,
                "unable to " ~ action ~ ": " ~ sulfur_status_string(status).fromStringz.idup);
        }

        private sulfur_status waitWorker(sulfur_sandbox_state busy, out sulfur_sandbox_state state)
        {
            state = sulfur_sandbox_poll(sandbox);
            if (state != busy)
            {
                return SULFUR_STATUS_SUCCESS;
            }

            sulfur_event_context* events;
            sulfur_status status = sulfur_event_context_create(null, &events);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return status;
            }
            scope (exit) sulfur_event_context_destroy(events);
            sulfur_event_loop* loop;
            status = sulfur_event_loop_create(events, null, &loop);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return status;
            }
            scope (exit) sulfur_event_loop_destroy(loop);

            status = sulfur_sandbox_attach(sandbox, loop, &workerReady, &state);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return status;
            }
            scope (exit) cast(void) sulfur_sandbox_detach(sandbox);
            while (state == busy && status == SULFUR_STATUS_SUCCESS)
            {
                status = sulfur_event_loop_wait_timeout(loop, 10_000_000);
                if (state == busy && status == SULFUR_STATUS_SUCCESS)
                {
                    state = sulfur_sandbox_poll(sandbox);
                }
            }
            return status;
        }

        private sulfur_status takeWorkerReply(sulfur_sandbox_state state, sulfur_embed_value* result,
            ref sulfur_embed_diagnostic diagnostic)
        {
            if (state != SULFUR_SANDBOX_REPLY)
            {
                workerDiagnostic(sulfur_sandbox_last_diagnostic(sandbox), diagnostic);
                return SULFUR_STATUS_COMPUTE_FAILED;
            }
            sulfur_status operation;
            sulfur_status status = sulfur_embed_sandbox_take_execution(sandbox, &operation, result, &diagnostic);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                workerFailure(status, "read the worker reply", diagnostic);
                return status;
            }
            return operation;
        }

        private static extern(C) void workerReady(sulfur_sandbox* sandbox,
            sulfur_sandbox_state state, void* user) nothrow
        {
            *cast(sulfur_sandbox_state*) user = state;
        }
    }

    /// A breakpoint check in this script's program.
    package sulfur_status debugCheck(ref ScriptCall call)
    {
        long line;
        string stack, locals;
        if (!call.expectArguments(3) || !call.integer(0, line) || !call.text(1, stack) || !call.text(2, locals))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        string answer = debugTarget is null ? "" : debugTarget.check(line, stack, locals);
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value value;
        value.kind = SULFUR_EMBED_STRING;
        value.as.string.data = answer.ptr;
        value.as.string.size = answer.length;
        return sulfur_embed_value_retain(&value, call.result);
    }

    private void interruptCall()
    {
        if (nativeContext !is null)
            cast(void) sulfur_embed_interrupt(nativeContext);
    }

    /// Runs `source` in the script's context for the development host.
    private sulfur_status evaluateForDebugger(string source, ref sulfur_embed_diagnostic diagnostic)
    {
        sulfur_embed_request request;
        request.operation = SULFUR_EMBED_EVALUATE;
        request.as.evaluate.source = source.ptr;
        request.as.evaluate.size = source.length;
        request.as.evaluate.filename = "bluelava:debugger";
        sulfur_status status = sulfur_embed_execute(nativeContext, &request, null);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (auto last = sulfur_embed_last_diagnostic(nativeContext))
                diagnostic = *last;
        }
        return status;
    }

    private void enterDebugTarget()
    {
        string setup = debugTarget.entering(background ? null : &interruptCall);
        sulfur_embed_diagnostic ignored;
        if (setup.length != 0)
            cast(void) evaluateForDebugger(setup, ignored);
    }

    /// Loads the program with its breakpoint checks, or reports why the original must load instead.
    private sulfur_status loadDebugProgram(sulfur_embed_request request, ref sulfur_embed_diagnostic diagnostic)
    {
        sulfur_status status = evaluateForDebugger(debugTarget.prelude(), diagnostic);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            const(ubyte)[] checked = debugTarget.program();
            sulfur_embed_request original = request;
            request.as.evaluate.source = cast(const(char)*) checked.ptr;
            request.as.evaluate.size = checked.length;
            status = execute(request, null, diagnostic);
            if (status == SULFUR_STATUS_SUCCESS || !diagnostic.message.ptr.fromStringz.startsWith("SyntaxError"))
                return status;
            request = original;
        }
        debugTarget.rejected(describeScriptFailure(status, &diagnostic));
        debugTarget = null;
        diagnostic = sulfur_embed_diagnostic.init;
        return execute(request, null, diagnostic);
    }

    package sulfur_status execute(ref sulfur_embed_request request, sulfur_embed_value* result,
        ref sulfur_embed_diagnostic diagnostic)
    {
        auto profiled = ProfileScope(engine.development.profiler, ProfileSection.scripting);
        if (sandbox is null)
        {
            DebugTarget debugged = debugTarget;
            if (debugged !is null)
                enterDebugTarget();
            scope (exit)
            {
                if (debugged !is null)
                    debugged.left();
            }
            enum ulong reentrant = 1UL << 34;
            immutable bool previous = exclusiveCall;
            exclusiveCall = (sulfur_embed_context_adapter(nativeContext).capabilities & reentrant) == 0;
            scope (exit) exclusiveCall = previous;
            sulfur_status status = sulfur_embed_execute(nativeContext, &request, result);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                if (auto last = sulfur_embed_last_diagnostic(nativeContext))
                    diagnostic = *last;
            }
            return status;
        }

        version (Windows)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, "Sandbox workers are unavailable on Windows");
            return SULFUR_STATUS_UNSUPPORTED;
        }
        else
        {
            if (exclusiveCall)
            {
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME, "sandbox request is already running");
                return SULFUR_STATUS_RESOURCE_BUSY;
            }
            exclusiveCall = true;
            scope (exit) exclusiveCall = false;
            sulfur_status status = sulfur_embed_sandbox_submit_request(sandbox, &request);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                workerFailure(status, "submit the worker request", diagnostic);
                return status;
            }
            sulfur_sandbox_state state;
            status = waitWorker(SULFUR_SANDBOX_PENDING, state);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                workerFailure(status, "wait for the worker reply", diagnostic);
                return status;
            }
            return takeWorkerReply(state, result, diagnostic);
        }
    }

    /// Starts `entry` away from the engine's thread. Until `endUpdate`, nothing else can call the script:
    /// `exclusiveCall` holds back its events, and its timers wait.
    package sulfur_status beginUpdate(string entry, const long[3] values, ref sulfur_embed_diagnostic diagnostic)
    {
        foreach (index, value; values)
        {
            updateArguments[index].kind = SULFUR_EMBED_I64;
            updateArguments[index].as.i64 = value;
        }
        updateEntry = entry.toStringz;
        updateRequest = sulfur_embed_request.init;
        updateRequest.operation = SULFUR_EMBED_CALL;
        updateRequest.as.call.name = updateEntry;
        updateRequest.as.call.arguments = updateArguments.ptr;
        updateRequest.as.call.count = updateArguments.length;
        if (sandbox is null)
        {
            if (debugTarget !is null)
                enterDebugTarget();
            sulfur_status status = sulfur_embed_context_release_thread(nativeContext);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME, "unable to hand the script to the update thread");
                return status;
            }
            updateThread.submit(this);
        }
        else
        {
            version (Posix)
            {
                sulfur_status status = sulfur_embed_sandbox_submit_request(sandbox, &updateRequest);
                if (status != SULFUR_STATUS_SUCCESS)
                {
                    workerFailure(status, "submit the worker request", diagnostic);
                    return status;
                }
            }
        }
        updating = true;
        exclusiveCall = true;
        updateServiced = MonoTime.currTime;
        updateComputed = Duration.zero;
        updateInterrupted = false;
        return SULFUR_STATUS_SUCCESS;
    }

    /// Carries out the update's engine calls for a moment, on the engine's thread. True once it returned.
    package bool serviceUpdate(MonoTime deadline)
    {
        servicing = true;
        scope (exit) servicing = false;
        if (sandbox is null)
        {
            if (updateThread.service(this, deadline))
                return true;
            const MonoTime previous = updateServiced;
            updateServiced = MonoTime.currTime;
            const Duration passed = updateServiced - previous;
            if (updateThread.isRunning(this))
                updateComputed += passed < backgroundFrameLimit ? passed : backgroundFrameLimit;
            if (updateComputed >= backgroundUpdateLimit)
                interruptUpdate();
            return false;
        }
        version (Posix)
        {
            enum Duration pollInterval = 20.usecs;
            MonoTime idle = MonoTime.currTime + backgroundIdleTime;
            ulong calls = sulfur_sandbox_get_usage(sandbox).broker_calls;
            // Polling the worker carries out at most one of its calls.
            while (sulfur_sandbox_poll(sandbox) == SULFUR_SANDBOX_PENDING)
            {
                const MonoTime now = MonoTime.currTime;
                const ulong served = sulfur_sandbox_get_usage(sandbox).broker_calls;
                if (served != calls)
                    idle = now + backgroundIdleTime;
                if (now >= deadline || now >= idle)
                    return false;
                if (served == calls)
                    Thread.sleep(pollInterval);
                calls = served;
            }
        }
        return true;
    }

    /// Takes the outcome of an update that returned, and lets the script be called again.
    package sulfur_status endUpdate(ref sulfur_embed_diagnostic diagnostic)
    {
        sulfur_status status;
        sulfur_embed_value result;
        if (sandbox is null)
        {
            status = sulfur_embed_context_acquire_thread(nativeContext);
            if (status == SULFUR_STATUS_SUCCESS)
            {
                status = updateStatus;
                diagnostic = updateDiagnostic;
                if (status != SULFUR_STATUS_SUCCESS && updateInterrupted)
                    setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME, "the background update computed for longer than " ~
                        backgroundUpdateLimit.toString());
            }
            result = updateResult;
            updateResult = sulfur_embed_value.init;
        }
        else
        {
            version (Posix)
                status = takeWorkerReply(sulfur_sandbox_poll(sandbox), &result, diagnostic);
        }
        updating = false;
        exclusiveCall = false;
        if (debugTarget !is null)
            debugTarget.left();
        foreach (ref callable; releasedCallables)
            sulfur_embed_value_release(&callable);
        releasedCallables = null;
        return entryPointStatus(status, result, diagnostic);
    }

    /// Ends an update the script no longer needs, because it is being removed: one that has not started is
    /// taken back, and one that computes for longer than any other call may is interrupted.
    package void abandonUpdate()
    {
        if (sandbox is null && updateThread.withdraw(this))
        {
            cast(void) sulfur_embed_context_acquire_thread(nativeContext);
            updating = false;
            exclusiveCall = false;
            if (debugTarget !is null)
                debugTarget.left();
            return;
        }
        const MonoTime limit = MonoTime.currTime + (callTimeLimitNanoseconds / 100).hnsecs;
        while (!serviceUpdate(MonoTime.currTime + 10.msecs))
        {
            if (sandbox is null && MonoTime.currTime >= limit)
                interruptUpdate();
        }
        sulfur_embed_diagnostic ignored;
        cast(void) endUpdate(ignored);
    }

    private void interruptUpdate()
    {
        if (!updateInterrupted)
            cast(void) sulfur_embed_interrupt(nativeContext);
        updateInterrupted = true;
    }

    /// Delivers the events and timers that came due during the update.
    package void deliverWaitingCallbacks()
    {
        GameplayCallback[] waiting = waitingCallbacks;
        waitingCallbacks = null;
        foreach (callback; waiting)
            callback.deliverWaiting();
    }

    /// On the update thread.
    private void runUpdate()
    {
        updateDiagnostic = sulfur_embed_diagnostic.init;
        updateStatus = sulfur_embed_context_acquire_thread(nativeContext);
        if (updateStatus != SULFUR_STATUS_SUCCESS)
            return;
        {
            auto profiled = ProfileScope(engine.development.profiler, ProfileSection.scripting);
            updateStatus = sulfur_embed_execute(nativeContext, &updateRequest, &updateResult);
        }
        if (updateStatus != SULFUR_STATUS_SUCCESS)
        {
            if (auto last = sulfur_embed_last_diagnostic(nativeContext))
                updateDiagnostic = *last;
        }
        sulfur_status released = sulfur_embed_context_release_thread(nativeContext);
        if (updateStatus == SULFUR_STATUS_SUCCESS)
            updateStatus = released;
    }

    /// Sets the loader that fills the context of each parallel script system. Without one,
    /// `system_register` refuses `parallel`.
    void setParallelContextLoader(ScriptContextLoader loader)
    {
        contextLoader = loader;
    }

    /// Borrowed Sulfur Embed context for loading and calling scripts with Sulfur's API.
    sulfur_embed_context* context()
    {
        return nativeContext;
    }

    ScriptLanguage language() const
    {
        return to!ScriptLanguage(adapterName);
    }

    /// Serialization limits of this runtime's script contexts.
    sulfur_embed_value_limits serializationLimits() const
    {
        return valueLimits;
    }

    /// Engine functions installed in the script context.
    const(ScriptFunction)[] functionsBound() const
    {
        return boundFunctions;
    }

    /// System and event functions owned by this runtime.
    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        ScriptFunction[] registered = [
            ScriptFunction(ScriptApiSurface.system, "system_register", null,
                &scriptCallTrampoline!(ScriptRuntime, "systemRegister", "system_register"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_STRING])),
            ScriptFunction(ScriptApiSurface.system, "system_unregister",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptRuntime, "systemUnregister", "system_unregister"), self),
            ScriptFunction(ScriptApiSurface.system, "system_set_enabled", null,
                &scriptCallTrampoline!(ScriptRuntime, "systemSetEnabled", "system_set_enabled"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING, SULFUR_EMBED_I64])),
            ScriptFunction(ScriptApiSurface.event, "event_on", null,
                &scriptCallTrampoline!(ScriptRuntime, "eventOn", "event_on"), self,
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64)),
            ScriptFunction(ScriptApiSurface.core, "timer_add", null,
                &scriptCallTrampoline!(ScriptRuntime, "timerAdd", "timer_add"), self,
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_I64)),
            ScriptFunction(ScriptApiSurface.core, "timer_cancel",
                new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptRuntime, "timerCancel", "timer_cancel"), self),
            ScriptFunction(ScriptApiSurface.core, "time_utc", new ScriptSignature([], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptRuntime, "timeUtc", "time_utc"), self),
            ScriptFunction(ScriptApiSurface.core, "time_local_offset",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptRuntime, "timeLocalOffset", "time_local_offset"), self),
            ScriptFunction(ScriptApiSurface.event, "event_off", new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptRuntime, "eventOff", "event_off"), self),
        ];
        if (managedCallbacks)
        {
            registered ~= [
                ScriptFunction(ScriptApiSurface.event, "event_on_handle",
                    new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                    &scriptCallTrampoline!(ScriptRuntime, "eventOnHandle", "event_on_handle"), self),
                ScriptFunction(ScriptApiSurface.event, "event_integer",
                    new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                    &scriptCallTrampoline!(ScriptRuntime, "eventInteger", "event_integer"), self),
                ScriptFunction(ScriptApiSurface.event, "event_text",
                    new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_STRING),
                    &scriptCallTrampoline!(ScriptRuntime, "eventText", "event_text"), self),
            ];
        }
        return registered;
    }

    /// Removes script systems and event registrations, then destroys the Sulfur context.
    sulfur_status destroy()
    {
        if (destroyed && nativeContext is null)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        destroyed = true;
        if (debugTarget !is null && engine.development.scripts !is null)
            engine.development.scripts.close(debugTarget);
        foreach (registration; callbacks.byValue)
            registration.release();
        callbacks.clear();
        foreach (registration; eventRegistrations.keys)
        {
            (cast(void) sulfur_embed_registration_remove(nativeContext, registration));
        }
        eventRegistrations.clear();
        foreach (registration; timerRegistrations.keys)
            cast(void) sulfur_embed_registration_remove(nativeContext, registration);
        timerRegistrations.clear();
        foreach (system; systems)
        {
            system.release();
        }
        systems = null;
        version (Posix)
        {
            if (sandbox !is null)
            {
                sulfur_sandbox_destroy(sandbox);
                sandbox = null;
            }
        }
        if (broker !is null)
        {
            sulfur_embed_sandbox_broker_destroy(broker);
            broker = null;
        }
        if (nativeContext is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_status status = sulfur_embed_context_destroy(nativeContext);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            nativeContext = null;
        }
        return status;
    }

    package sulfur_status timerAdd(ref ScriptCall call)
    {
        ulong delay;
        long repeating;
        if (!call.expectArguments(3) || !call.identifier(0, delay) ||
            !call.integer(1, repeating) || !callbackArgument(call, 2))
            return SULFUR_STATUS_INVALID_ARGUMENT;

        if (managedCallbacks)
        {
            auto registration = new GameplayCallback(this, nextCallback, &call.arguments[2]);
            registration.loop = engine.eventLoop();
            registration.repeating = repeating != 0;
            registration.interval = delay;
            sulfur_status status = registration.startTimer();
            if (status != SULFUR_STATUS_SUCCESS)
            {
                registration.release();
                return call.failRuntime("timer registration failed: " ~ status.to!string);
            }
            callbacks[nextCallback] = registration;
            return call.returnInteger(cast(long) nextCallback++);
        }
        sulfur_embed_callback callback;
        __traits(getMember, callback, "function") = *cast(sulfur_embed_value*) &call.arguments[2];
        callback.error = &reportCallbackFailure;
        callback.user = cast(void*) this;
        sulfur_embed_registration registration;
        sulfur_status status = sulfur_embed_timer_add(nativeContext, engine.eventLoop(),
            delay, repeating != 0, &callback, &registration);
        if (status != SULFUR_STATUS_SUCCESS)
            return call.failRuntime("timer registration failed: " ~ status.to!string);
        timerRegistrations[registration] = true;
        return call.returnInteger(cast(long) registration);
    }

    /// Wall-clock time in milliseconds since the Unix epoch. Not for deterministic simulation.
    package sulfur_status timeUtc(ref ScriptCall call)
    {
        import std.datetime.systime : Clock, unixTimeToStdTime;

        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return call.returnInteger((Clock.currStdTime() - unixTimeToStdTime(0)) / hnsecsPerMillisecond);
    }

    /// Milliseconds to add to the given UTC time to get this machine's local time, daylight saving included.
    package sulfur_status timeLocalOffset(ref ScriptCall call)
    {
        import core.checkedint : adds, muls;
        import std.datetime.systime : unixTimeToStdTime;
        import std.datetime.timezone : LocalTime;

        long milliseconds;
        if (!call.expectArguments(1) || !call.integer(0, milliseconds))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        bool overflow;
        immutable long time = adds(muls(milliseconds, hnsecsPerMillisecond, overflow),
            unixTimeToStdTime(0), overflow);
        if (overflow)
            return call.failRuntime("time is out of range");
        return call.returnInteger(LocalTime().utcOffsetAt(time).total!"msecs");
    }

    package sulfur_status timerCancel(ref ScriptCall call)
    {
        ulong registration;
        if (!call.expectArguments(1) || !call.identifier(0, registration))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        if (managedCallbacks)
        {
            auto found = registration in callbacks;
            if (found is null || (*found).loop is null)
                return call.failRuntime("unknown timer registration " ~ registration.to!string);
            (*found).release();
            callbacks.remove(registration);
            return call.returnNothing();
        }
        if (!timerRegistrations.remove(registration) ||
            sulfur_embed_registration_remove(nativeContext, registration) != SULFUR_STATUS_SUCCESS)
            return call.failRuntime("unknown timer registration " ~ registration.to!string);
        return call.returnNothing();
    }

    private static extern(C) void reportCallbackFailure(sulfur_status status,
        const(sulfur_embed_diagnostic)* diagnostic, void* user)
    {
        try
        {
            auto runtime = cast(ScriptRuntime) user;
            runtime.callbackFailure = describeScriptFailure(status, diagnostic);
        }
        catch (Exception)
        {
        }
    }

    private ScriptSystem findSystem(ulong domainId, string identifier)
    {
        foreach (system; systems)
        {
            if (system.domainId == domainId && system.identifier == identifier)
            {
                return system;
            }
        }
        return null;
    }

    private bool callbackArgument(ref ScriptCall call, size_t index)
    {
        sulfur_embed_value_kind kind = call.arguments[index].kind;
        if (kind == SULFUR_EMBED_STRING)
        {
            string name;
            if (call.text(index, name) && name.length != 0 && !name.canFind('\0'))
                return true;
        }
        else if (kind == SULFUR_EMBED_CALLABLE && sandbox is null)
        {
            return true;
        }
        call.fail(SULFUR_EMBED_ERROR_CONVERSION,
            "argument " ~ to!string(index) ~ " must be a function or a function name");
        return false;
    }

    private string parallelRefusal()
    {
        if (sandbox !is null)
            return workerLoader is null ? "parallel system has no sandbox program loader" : null;
        if ((sulfur_embed_context_adapter(nativeContext).capabilities & parallelContextCapabilities) !=
            parallelContextCapabilities)
        {
            return "the " ~ adapterName ~
                " runtime cannot hand concurrent contexts to scheduler workers";
        }
        if (contextLoader is null && artifactLoader is null)
        {
            return "no parallel context loader was supplied";
        }
        return null;
    }

    private bool componentList(ref ScriptCall call, const(sulfur_embed_value)* value, string key,
        out string[] list)
    {
        if (value.kind != SULFUR_EMBED_ARRAY)
        {
            call.fail(SULFUR_EMBED_ERROR_CONVERSION, "option " ~ key ~ " must be a list of component types");
            return false;
        }
        foreach (index; 0 .. value.as.array.count)
        {
            const(sulfur_embed_value)* item = &value.as.array.items[index];
            if (item.kind != SULFUR_EMBED_STRING || item.as.string.size == 0)
            {
                call.fail(SULFUR_EMBED_ERROR_CONVERSION, "option " ~ key ~ " must be a list of component types");
                return false;
            }
            list ~= item.as.string.data[0 .. item.as.string.size].idup;
        }
        return true;
    }

    /// Options map: `parallel` (boolean) and the `read`, `write` and `exclude` component lists.
    private bool systemOptions(ref ScriptCall call, size_t index, ref SystemDescriptor descriptor)
    {
        const(sulfur_embed_value)* options = &call.arguments[index];
        if (options.kind != SULFUR_EMBED_MAP)
        {
            call.fail(SULFUR_EMBED_ERROR_CONVERSION, "argument " ~ to!string(index) ~ " must be an options map");
            return false;
        }
        foreach (pairIndex; 0 .. options.as.map.count)
        {
            const(sulfur_embed_pair)* pair = &options.as.map.items[pairIndex];
            string key = pair.key is null ? "" : pair.key[0 .. pair.key_size].idup;
            switch (key)
            {
            case "parallel":
                if (pair.value.kind != SULFUR_EMBED_BOOL)
                {
                    call.fail(SULFUR_EMBED_ERROR_CONVERSION, "option parallel must be a boolean");
                    return false;
                }
                descriptor.executionMode = pair.value.as.boolean
                    ? SystemExecutionMode.parallel : SystemExecutionMode.serial;
                break;
            case "workEstimate":
                if (sulfur_embed_value_to_f64(cast(sulfur_embed_value*) &pair.value,
                    &descriptor.workEstimate) != SULFUR_STATUS_SUCCESS)
                {
                    call.fail(SULFUR_EMBED_ERROR_CONVERSION, "option workEstimate must be a number");
                    return false;
                }
                break;
            case "read":
                if (!componentList(call, &pair.value, key, descriptor.readComponents))
                {
                    return false;
                }
                break;
            case "write":
                if (!componentList(call, &pair.value, key, descriptor.writeComponents))
                {
                    return false;
                }
                break;
            case "exclude":
                if (!componentList(call, &pair.value, key, descriptor.excludedComponents))
                {
                    return false;
                }
                break;
            default:
                call.fail(SULFUR_EMBED_ERROR_CONVERSION, "unknown system option " ~ key);
                return false;
            }
        }
        return true;
    }

    /// system_register(domain, identifier, phase, callback[, options]): the callback receives
    /// (domain, deltaNanoseconds) each phase update; returning false reports failure. A
    /// `parallel` system runs in its own context, so its callback must be a function name.
    sulfur_status systemRegister(ref ScriptCall call)
    {
        Domain domain;
        string identifier;
        string phaseName;
        if ((call.arguments.length != 5 && !call.expectArguments(4)) || !api.domainArgument(call, 0, domain) ||
            !call.text(1, identifier) || !call.text(2, phaseName) || !callbackArgument(call, 3))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        SystemDescriptor descriptor;
        descriptor.identifier = identifier;
        descriptor.displayName = identifier;
        bool phaseFound;
        foreach (phase; __traits(allMembers, SystemPhase))
        {
            if (phase == phaseName)
            {
                descriptor.phase = __traits(getMember, SystemPhase, phase);
                phaseFound = true;
            }
        }
        if (!phaseFound)
        {
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "unknown system phase " ~ phaseName);
        }
        if (call.arguments.length == 5 && !systemOptions(call, 4, descriptor))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        sulfur_embed_diagnostic diagnostic;
        sulfur_status status = registerSystem(domain, descriptor, &call.arguments[3], diagnostic);
        return status == SULFUR_STATUS_SUCCESS ? call.returnNothing()
            : call.fail(diagnostic.kind, describeScriptFailure(status, &diagnostic), status);
    }

    private sulfur_status registerSystem(Domain domain, SystemDescriptor descriptor,
        const(sulfur_embed_value)* callback, ref sulfur_embed_diagnostic diagnostic)
    {
        bool parallel = descriptor.executionMode == SystemExecutionMode.parallel;
        if (background && !parallel)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY,
                "a script with background updates can only register parallel systems");
            return SULFUR_STATUS_UNSUPPORTED;
        }
        if (parallel && callback.kind != SULFUR_EMBED_STRING)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_CONVERSION,
                "a parallel system's callback must be a function name");
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (parallel)
        {
            string refusal = parallelRefusal();
            if (refusal !is null)
            {
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, refusal);
                return SULFUR_STATUS_UNSUPPORTED;
            }
        }
        SystemStatus valid = validateSystemDescriptor(descriptor);
        if (valid != SystemStatus.success)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME, valid.to!string);
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        auto system = new ScriptSystem(this, domain.id(), descriptor.identifier);
        sulfur_status status = sulfur_embed_value_retain(cast(sulfur_embed_value*) callback, &system.callback);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        if (system.callback.kind == SULFUR_EMBED_STRING)
            system.callbackName = system.callback.as.string.data[0 .. system.callback.as.string.size].idup;
        if (parallel)
        {
            status = system.createContext(descriptor, diagnostic);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                system.release();
                return status;
            }
        }
        SystemStatus registered = domain.systems().register(descriptor, &system.execute);
        if (registered != SystemStatus.success)
        {
            system.release();
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME, registered.to!string);
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        system.registered = true;
        systems ~= system;
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status systemUnregister(ref ScriptCall call)
    {
        Domain domain;
        string identifier;
        if (!call.expectArguments(2) || !api.domainArgument(call, 0, domain) || !call.text(1, identifier))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        ScriptSystem system = findSystem(domain.id(), identifier);
        if (system is null)
        {
            return call.failRuntime(to!string(SystemStatus.systemNotFound));
        }
        SystemStatus status = domain.systems().unregister(identifier);
        if (status != SystemStatus.success)
        {
            return call.failRuntime(to!string(status));
        }
        system.registered = false;
        system.release();
        foreach (index, existing; systems)
        {
            if (existing is system)
            {
                systems = systems[0 .. index] ~ systems[index + 1 .. $];
                break;
            }
        }
        return call.returnNothing();
    }

    sulfur_status systemSetEnabled(ref ScriptCall call)
    {
        Domain domain;
        string identifier;
        long enabled;
        if (!call.expectArguments(3) || !api.domainArgument(call, 0, domain) || !call.text(1, identifier))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (call.arguments[2].kind == SULFUR_EMBED_BOOL)
        {
            enabled = call.arguments[2].as.boolean ? 1 : 0;
        }
        else if (!call.integer(2, enabled))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (findSystem(domain.id(), identifier) is null)
        {
            return call.failRuntime(to!string(SystemStatus.systemNotFound));
        }
        SystemStatus status = domain.systems().setEnabled(identifier, enabled != 0);
        return status == SystemStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    /// event_on(kind, callback): kind is "entity_lifecycle" or "component_lifecycle"; the
    /// callback receives one map describing the event. Returns the registration identifier.
    sulfur_status eventOn(ref ScriptCall call, bool useHandle = false)
    {
        string kind;
        if (!call.expectArguments(2) || !call.text(0, kind) || !callbackArgument(call, 1))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        const(sulfur_event_type)* eventType;
        sulfur_embed_event_convert_function convert;
        if (kind == "entity_lifecycle")
        {
            eventType = &entityLifecycleEventType;
            convert = &convertEntityLifecycleEvent;
        }
        else if (kind == "component_lifecycle")
        {
            eventType = &componentLifecycleEventType;
            convert = &convertComponentLifecycleEvent;
        }
        else if (auto event = kind in additionalEvents)
        {
            eventType = event.type;
            convert = event.convert;
        }
        else
        {
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "unknown event kind " ~ kind);
        }
        sulfur_event_context* events = engine.isDestroyed() ? null : engine.eventContext();
        if (events is null)
        {
            return call.failRuntime("engine context destroyed");
        }
        if (managedCallbacks)
        {
            auto registration = new GameplayCallback(this, nextCallback, &call.arguments[1]);
            registration.events = events;
            registration.convert = convert;
            registration.useHandle = useHandle;
            sulfur_status status = sulfur_event_on(events, cast(sulfur_event_type*) eventType, 0,
                &GameplayCallback.receiveEvent, cast(void*) registration, &registration.subscription);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                registration.release();
                return call.failRuntime("event registration failed: " ~ status.to!string);
            }
            callbacks[nextCallback] = registration;
            return call.returnInteger(cast(long) nextCallback++);
        }
        sulfur_embed_callback callback;
        __traits(getMember, callback, "function") = *cast(sulfur_embed_value*) &call.arguments[1];
        callback.error = &reportCallbackFailure;
        callback.user = cast(void*) this;
        sulfur_embed_registration registration;
        sulfur_status status = sulfur_embed_event_on(nativeContext, events,
            cast(sulfur_event_type*) eventType, 0, &callback, convert, &registration);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return call.failRuntime("event registration failed: " ~ to!string(status));
        }
        eventRegistrations[registration] = true;
        return call.returnInteger(cast(long) registration);
    }

    package sulfur_status eventOnHandle(ref ScriptCall call)
    {
        return eventOn(call, true);
    }

    private const(sulfur_embed_value)* eventField(ref ScriptCall call)
    {
        ulong handle;
        string key;
        if (!call.expectArguments(2) || !call.identifier(0, handle) || !call.text(1, key))
        {
            return null;
        }
        if (activeEvent != handle || activeEventPayload is null || activeEventPayload.kind != SULFUR_EMBED_MAP)
        {
            call.failRuntime("event handle has expired");
            return null;
        }
        foreach (ref const pair; activeEventPayload.as.map.items[0 .. activeEventPayload.as.map.count])
        {
            if (pair.key[0 .. pair.key_size] == key)
            {
                return &pair.value;
            }
        }
        call.failRuntime("event field '" ~ key ~ "' does not exist");
        return null;
    }

    package sulfur_status eventInteger(ref ScriptCall call)
    {
        auto value = eventField(call);
        if (value is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        long number;
        if (sulfur_embed_value_to_i64(cast(sulfur_embed_value*) value, &number) != SULFUR_STATUS_SUCCESS)
        {
            return call.failRuntime("event field is outside the signed integer range");
        }
        return call.returnInteger(number);
    }

    package sulfur_status eventText(ref ScriptCall call)
    {
        auto value = eventField(call);
        if (value is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (value.kind != SULFUR_EMBED_STRING)
        {
            return call.failRuntime("event field is not text");
        }
        return call.result is null ? SULFUR_STATUS_SUCCESS
            : sulfur_embed_value_retain(cast(sulfur_embed_value*) value, call.result);
    }

    sulfur_status eventOff(ref ScriptCall call)
    {
        ulong registration;
        if (!call.expectArguments(1) || !call.identifier(0, registration))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (managedCallbacks)
        {
            auto found = registration in callbacks;
            if (found is null || (*found).events is null)
                return call.failRuntime("unknown event registration " ~ registration.to!string);
            (*found).release();
            callbacks.remove(registration);
            return call.returnNothing();
        }
        if ((registration in eventRegistrations) is null)
        {
            return call.failRuntime("unknown event registration " ~ to!string(registration));
        }
        eventRegistrations.remove(registration);
        sulfur_status status = sulfur_embed_registration_remove(nativeContext, registration);
        return status == SULFUR_STATUS_SUCCESS
            ? call.returnNothing() : call.failRuntime("event removal failed: " ~ to!string(status));
    }
}

/// Domain system whose update calls a script function.
private final class ScriptSystem
{
    ScriptRuntime runtime;
    ulong domainId;
    string identifier;
    string callbackName;
    sulfur_embed_value callback;
    bool registered;
    sulfur_embed_context* ownContext;
    ScriptRuntime ownWorker;
    ScriptApi ownApi;
    sulfur_embed_binding[] ownBindings;

    string failure;

    this(ScriptRuntime owner, ulong owningDomainId, string systemIdentifier)
    {
        runtime = owner;
        domainId = owningDomainId;
        identifier = systemIdentifier;
    }

    /// Creates this parallel system's context with an API limited to the declared components,
    /// lets the Player or Server load the game's scripts into it, and releases it from the
    /// creating thread so the scheduler worker that runs the system can take it.
    sulfur_status createContext(const SystemDescriptor descriptor, ref sulfur_embed_diagnostic diagnostic)
    {
        ownApi = new ScriptApi(runtime.engine, descriptor.readComponents, descriptor.writeComponents, domainId);
        ownApi.enableStructuredValues(&sulfur_embed_value_retain, &sulfur_embed_buffer_contiguous);
        ScriptFunction[] permitted = permittedScriptFunctions(runtime.executionPolicy, ownApi.functions());
        if (runtime.sandbox !is null)
        {
            ownWorker = new ScriptRuntime(runtime.engine, runtime.adapterName);
            ownWorker.executionPolicy = runtime.executionPolicy;
            sulfur_status workerStatus = ownWorker.openWorker(runtime.workerPath, permitted, diagnostic);
            if (workerStatus == SULFUR_STATUS_SUCCESS)
                workerStatus = runtime.workerLoader(ownWorker, diagnostic);
            if (workerStatus != SULFUR_STATUS_SUCCESS)
            {
                ownWorker.destroy();
                ownWorker = null;
            }
            return workerStatus;
        }

        sulfur_status status = openBoundContext(runtime.adapterName, runtime.embedConfiguration, permitted,
            ownContext, ownBindings, diagnostic, runtime.managedCallbacks);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        status = runtime.artifactLoader !is null
            ? runtime.artifactLoader(ownContext, diagnostic)
            : runtime.contextLoader(ownContext, runtime.language(), identifier, diagnostic);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = sulfur_embed_context_release_thread(ownContext);
        }
        if (status != SULFUR_STATUS_SUCCESS)
        {
            (cast(void) sulfur_embed_context_destroy(ownContext));
            ownContext = null;
        }
        return status;
    }

    bool execute(ref SystemExecutionContext context)
    {
        sulfur_embed_context* scriptContext = ownContext !is null ? ownContext : runtime.nativeContext;
        if (!runtime.callbacksEnabled)
            return true;
        if (runtime.destroyed || (scriptContext is null && runtime.sandbox is null))
        {
            return false;
        }
        if (ownContext !is null ? sulfur_embed_context_acquire_thread(ownContext) != SULFUR_STATUS_SUCCESS
            : (scriptContext !is null && !sulfur_embed_context_is_owner(scriptContext)))
        {
            failure = "unable to acquire the Sulfur Embed context on the scheduler worker";
            return false;
        }
        scope (exit)
        {
            if (ownContext !is null)
            {
                (cast(void) sulfur_embed_context_release_thread(ownContext));
            }
        }
        sulfur_embed_value[2] arguments;
        arguments[0].kind = SULFUR_EMBED_I64;
        arguments[0].as.i64 = cast(long) domainId;
        arguments[1].kind = SULFUR_EMBED_I64;
        arguments[1].as.i64 = cast(long) context.deltaNanoseconds;
        sulfur_embed_request request;
        request.operation = SULFUR_EMBED_CALL;
        if (callback.kind == SULFUR_EMBED_STRING)
        {
            request.as.call.name = callbackName.toStringz;
        }
        else
        {
            request.as.call.callable = &callback;
        }
        request.as.call.arguments = arguments.ptr;
        request.as.call.count = arguments.length;
        sulfur_embed_value result;
        sulfur_embed_diagnostic diagnostic;
        sulfur_status status;
        if (ownWorker !is null)
            status = ownWorker.execute(request, &result, diagnostic);
        else if (ownContext !is null)
        {
            auto profiled = ProfileScope(runtime.engine.development.profiler, ProfileSection.scripting);
            status = sulfur_embed_execute(ownContext, &request, &result);
        }
        else
            status = runtime.execute(request, &result, diagnostic);
        bool succeeded = status == SULFUR_STATUS_SUCCESS &&
            !(result.kind == SULFUR_EMBED_BOOL && !result.as.boolean);
        sulfur_embed_value_release(&result);
        if (!succeeded)
        {
            auto details = ownContext is null ? &diagnostic : sulfur_embed_last_diagnostic(ownContext);
            failure = status == SULFUR_STATUS_SUCCESS ? "entry point returned false"
                : describeScriptFailure(status, details);
        }
        return succeeded;
    }

    void release()
    {
        if (registered)
        {
            Domain domain;
            foreach (candidate; runtime.engine.isDestroyed() ? null : runtime.engine.domains().enumerate())
            {
                if (candidate.id() == domainId)
                {
                    domain = candidate;
                }
            }
            if (domain !is null)
            {
                (cast(void) domain.systems().unregister(identifier));
            }
            registered = false;
        }
        sulfur_embed_value_release(&callback);
        if (ownWorker !is null)
        {
            ownWorker.destroy();
            ownWorker = null;
        }
        if (ownContext !is null)
        {
            (cast(void) sulfur_embed_context_acquire_thread(ownContext));
            (cast(void) sulfur_embed_context_destroy(ownContext));
            ownContext = null;
        }
    }
}

/// Opens a context for `language` with the runtime's policy and binds `permitted` to it: typed
/// functions with Sulfur's typed bindings, which every language takes, and the others with
/// dynamic bindings where the language takes them. On failure the context is destroyed and
/// `diagnostic` explains why.
private sulfur_status openBoundContext(string language, sulfur_embed_configuration config,
    ScriptFunction[] permitted, out sulfur_embed_context* context, out sulfur_embed_binding[] bindings,
    ref sulfur_embed_diagnostic diagnostic, bool limitGameplay = false, ScriptFunction[]* registered = null,
    ulong timeLimit = callTimeLimitNanoseconds)
{
    if (limitGameplay)
        config.memory_limit_bytes = 64 * 1024 * 1024;
    sulfur_status status = sulfur_embed_context_open(language.toStringz, &config, &context,
        &diagnostic);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return status;
    }
    enum ulong timeLimitCapability = 1UL << 35;
    if (limitGameplay && timeLimit != 0 && (sulfur_embed_context_adapter(context).capabilities & timeLimitCapability) != 0)
    {
        cast(void) sulfur_embed_context_destroy(context);
        config.time_limit_ns = timeLimit;
        status = sulfur_embed_context_open(language.toStringz, &config, &context, &diagnostic);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
    }
    // Sulfur borrows the bindings, so the array never moves once they are registered.
    bindings.reserve(2 * permitted.length);
    bindings.length = permitted.length;
    sulfur_embed_binding[] dynamic;
    bool dynamicBindings = (sulfur_embed_context_adapter(context).capabilities &
        (1UL << SULFUR_EMBED_REGISTER_BINDINGS)) != 0;
    sulfur_embed_binding_capabilities capabilities;
    status = sulfur_embed_get_binding_capabilities(context, &capabilities);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        cast(void) sulfur_embed_context_destroy(context);
        context = null;
        return status;
    }
    foreach (index, function_; permitted)
    {
        bindings[index].space = scriptBindingSpace.ptr;
        bindings[index].name = function_.name.toStringz;
        bindings[index].kind = SULFUR_EMBED_BIND_FUNCTION;
        __traits(getMember, bindings[index].as, "function").call = function_.call;
        __traits(getMember, bindings[index].as, "function").user = function_.user;
        ScriptSignature* types = function_.signature;
        if (types is null && !dynamicBindings)
            types = function_.portableSignature;
        if (types is null)
        {
            if (dynamicBindings)
            {
                dynamic ~= bindings[index];
                if (registered !is null)
                    *registered ~= function_;
            }
            continue;
        }
        if (!supportsSignature(capabilities, *types))
            continue;
        sulfur_embed_signature signature = sulfur_embed_signature(types.parameters.ptr,
            types.parameters.length, types.result, types.optionalCount);
        status = sulfur_embed_register_typed_binding(context, &bindings[index], &signature);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            break;
        }
        if (registered !is null)
            *registered ~= function_;
    }
    if (status == SULFUR_STATUS_SUCCESS && dynamic.length != 0)
    {
        bindings ~= dynamic;
        status = sulfur_embed_register_bindings(context, bindings[permitted.length .. $].ptr, dynamic.length);
    }
    if (status != SULFUR_STATUS_SUCCESS)
    {
        const(sulfur_embed_diagnostic)* last = sulfur_embed_last_diagnostic(context);
        if (last !is null)
        {
            diagnostic = *last;
        }
        (cast(void) sulfur_embed_context_destroy(context));
        context = null;
    }
    return status;
}

private bool supportsSignature(sulfur_embed_binding_capabilities capabilities, const ref ScriptSignature signature)
{
    if ((capabilities.results & (1UL << signature.result)) == 0 ||
        (signature.optionalCount != 0 && !capabilities.optional_arguments))
        return false;
    foreach (kind; signature.parameters)
        if ((capabilities.parameters & (1UL << kind)) == 0)
            return false;
    return true;
}

version (Posix)
{
    private void workerDiagnostic(sulfur_sandbox_diagnostic failure, ref sulfur_embed_diagnostic diagnostic)
    {
        char[512] message;
        sulfur_sandbox_format_diagnostic(&failure, message.ptr, message.length);
        setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, message.ptr.fromStringz.idup);
    }
}

package string scriptWorkerPath(string adapter)
{
    import std.file : exists, isFile, thisExePath;
    import std.path : absolutePath, buildPath, dirName;
    import std.process : environment;

    enum sdk = "+sulfur_release_repository+sulfur_sdk";
    string name = "sulfur-embed-" ~ adapter ~ "-worker";
    string executable = thisExePath();
    string directory = dirName(executable);
    string runfiles = environment.get("RUNFILES_DIR", executable ~ ".runfiles");
    foreach (path; [buildPath(runfiles, sdk, "libexec", name),
        buildPath(directory, "libexec", name), buildPath(dirName(directory), "libexec", name)])
    {
        if (exists(path) && isFile(path))
            return absolutePath(path);
    }
    foreach (path; environment.get(scriptWorkerPathEnvironment, "").splitter(':'))
    {
        string worker = buildPath(path, name);
        if (path.length != 0 && exists(worker) && isFile(worker))
            return absolutePath(worker);
    }
    return null;
}

/// Opens the adapter installed with a language's worker, because Sulfur searches only its own directory
/// and the system's. Sulfur reports an adapter that is still missing.
private void openScriptAdapter(string adapter)
{
    version (linux)
    {
        import core.sys.linux.dlfcn : dlopen, RTLD_LOCAL, RTLD_NODELETE, RTLD_NOW;
        import std.path : buildPath, dirName;

        string worker = scriptWorkerPath(adapter);
        if (worker.length != 0)
        {
            string library = buildPath(dirName(dirName(worker)), "lib", "libsulfur-embed-" ~ adapter ~ ".so.0");
            cast(void) dlopen(library.toStringz, RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE);
        }
    }
}

/// The directory a worker loads its language runtime from: the host's override, the runtime bundled
/// beside the worker, or for Java the installation that JAVA_HOME names, then a Java 25 on PATH. Null uses
/// the system's libraries.
package string scriptRuntimeLibraryDirectory(string adapter, string worker)
{
    import std.file : exists;
    import std.path : absolutePath, buildPath, dirName;
    import std.process : environment;

    string directory = environment.get("SULFUR_EMBED_WORKER_LIBRARY_DIRECTORY", null);
    if (directory.length != 0)
        return directory;
    string bundled = buildPath(dirName(worker), adapter, "lib");
    if (adapter == "java")
    {
        foreach (libraries; [bundled, buildPath(environment.get("JAVA_HOME", ""), "lib"),
            javaLibrariesOnPath()])
        {
            if (libraries.length == 0)
            {
                continue;
            }
            string server = absolutePath(buildPath(libraries, "server"));
            if (exists(buildPath(server, "libjvm.so")))
                return server;
        }
        return null;
    }
    return exists(bundled) ? absolutePath(bundled) : null;
}

/// The library directory of the first Java 25 whose `java` command is on PATH, or null.
private string javaLibrariesOnPath()
{
    version (Posix)
    {
        import core.stdc.stdlib : free;
        import core.sys.posix.stdlib : realpath;
        import std.file : exists, FileException, isFile, readText;
        import std.path : buildPath, dirName, isAbsolute;
        import std.process : environment;
        import std.utf : UTFException;

        foreach (directory; environment.get("PATH", "").splitter(':'))
        {
            string command = buildPath(directory, "java");
            if (!isAbsolute(directory) || !exists(command))
            {
                continue;
            }
            char* resolved = realpath(command.toStringz, null);
            if (resolved is null)
            {
                continue;
            }
            scope (exit) free(resolved);
            string home = dirName(dirName(resolved.fromStringz.idup));
            string release = buildPath(home, "release");
            try
            {
                if (exists(release) && isFile(release) && readText(release).canFind("JAVA_VERSION=\"25"))
                {
                    return buildPath(home, "lib");
                }
            }
            catch (FileException)
            {
                continue;
            }
            catch (UTFException)
            {
                continue;
            }
        }
    }
    return null;
}

private string missingScriptCompanions(string adapter)
{
    return "the " ~ adapter ~ " adapter and worker are not installed with this application. Rebuild the game " ~
        "with bluelavacli, or copy lib/ and libexec/ from the Blue Lava " ~ adapter ~ " language package";
}

private string missingScriptRuntime(string adapter)
{
    string runtime = adapter == "java" ? "Install Java 25 and add it to PATH or set JAVA_HOME" :
        adapter == "python" ? "Install the Python version that the worker links" :
        "Install the worker's system libraries";
    return "the " ~ adapter ~ " worker could not load its shared libraries. " ~ runtime ~
        (adapter == "java" || adapter == "python"
            ? ", or bundle it with bluelavacli build --script-runtime " ~ adapter ~ "=PATH" : "");
}

private string describeScriptFailure(sulfur_status status, const(sulfur_embed_diagnostic)* diagnostic)
{
    if (diagnostic is null)
        return sulfur_status_string(status).fromStringz.idup;
    string message = diagnostic.message.ptr.fromStringz.idup;
    string detail = diagnostic.detail.ptr.fromStringz.idup;
    return (message.length == 0 ? sulfur_status_string(status).fromStringz.idup : message) ~
        (detail.length == 0 ? "" : " (" ~ detail ~ ")");
}

/// An entry point that returns false has failed. Releases the result.
private sulfur_status entryPointStatus(sulfur_status status, ref sulfur_embed_value result,
    ref sulfur_embed_diagnostic diagnostic)
{
    scope (exit) sulfur_embed_value_release(&result);
    if (status == SULFUR_STATUS_SUCCESS && result.kind == SULFUR_EMBED_BOOL && !result.as.boolean)
    {
        setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME, "entry point returned false");
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
    return status;
}

private void setDiagnostic(ref sulfur_embed_diagnostic diagnostic, sulfur_embed_error_kind kind, string message)
{
    diagnostic.kind = kind;
    size_t length = message.length < diagnostic.message.length - 1
        ? message.length : diagnostic.message.length - 1;
    diagnostic.message[0 .. length] = message[0 .. length];
    diagnostic.message[length] = '\0';
}

sulfur_embed_pair textPair(string key, string value) nothrow
{
    sulfur_embed_pair pair;
    pair.key = key.ptr;
    pair.key_size = key.length;
    pair.value.kind = SULFUR_EMBED_STRING;
    pair.value.as.string.data = value.ptr;
    pair.value.as.string.size = value.length;
    return pair;
}

sulfur_embed_pair integerPair(string key, ulong value) nothrow
{
    sulfur_embed_pair pair;
    pair.key = key.ptr;
    pair.key_size = key.length;
    pair.value.kind = SULFUR_EMBED_U64;
    pair.value.as.u64 = value;
    return pair;
}

private immutable string[] entityLifecycleKindNames = [__traits(allMembers,
    imported!"bluelava.core.entity_model".EntityLifecycleEventKind)];
private immutable string[] componentLifecycleKindNames = [__traits(allMembers,
    imported!"bluelava.core.component_pool".ComponentLifecycleEventKind)];

extern(C) private sulfur_status convertEntityLifecycleEvent(const(void)* payload, void* user,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    const(EntityLifecycleEvent)* event = cast(const(EntityLifecycleEvent)*) payload;
    if (event.kind >= entityLifecycleKindNames.length)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    sulfur_embed_pair[4] pairs = [
        textPair("kind", entityLifecycleKindNames[event.kind]),
        integerPair("domain", event.domainIdentifier),
        integerPair("entity", event.entityIdentifier),
        integerPair("generation", event.generation),
    ];
    sulfur_embed_value map;
    map.kind = SULFUR_EMBED_MAP;
    map.as.map.items = pairs.ptr;
    map.as.map.count = pairs.length;
    try
    {
        return sulfur_embed_value_retain(&map, argument);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

extern(C) private sulfur_status convertComponentLifecycleEvent(const(void)* payload, void* user,
    sulfur_embed_value* argument) nothrow
{
    if (payload is null || argument is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    const(ComponentLifecycleEvent)* event = cast(const(ComponentLifecycleEvent)*) payload;
    if (event.kind >= componentLifecycleKindNames.length ||
        event.typeIdentifierLength > event.typeIdentifierBuffer.length)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    sulfur_embed_pair[5] pairs = [
        textPair("kind", componentLifecycleKindNames[event.kind]),
        integerPair("domain", event.domainIdentifier),
        integerPair("entity", event.entityIdentifier),
        integerPair("generation", event.entityGeneration),
        textPair("type", cast(string) event.typeIdentifierBuffer[0 .. event.typeIdentifierLength]),
    ];
    sulfur_embed_value map;
    map.kind = SULFUR_EMBED_MAP;
    map.as.map.items = pairs.ptr;
    map.as.map.count = pairs.length;
    try
    {
        return sulfur_embed_value_retain(&map, argument);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

sulfur_status scriptEventIntegers(const(string)[] keys, const(ulong)[] values,
    sulfur_embed_value* argument) nothrow
{
    if (keys.length != values.length || keys.length > 8 || argument is null)
        return SULFUR_STATUS_INVALID_ARGUMENT;
    sulfur_embed_pair[8] pairs;
    foreach (i, key; keys)
    {
        pairs[i].key = key.ptr;
        pairs[i].key_size = key.length;
        pairs[i].value.kind = SULFUR_EMBED_U64;
        pairs[i].value.as.u64 = values[i];
    }
    sulfur_embed_value map;
    map.kind = SULFUR_EMBED_MAP;
    map.as.map.items = pairs.ptr;
    map.as.map.count = keys.length;
    try
    {
        return sulfur_embed_value_retain(&map, argument);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

enum gameplayScriptingModuleIdentifier = "bluelava.scripting.gameplay";

final class GameplayScripting : EngineModule, ModuleLifecycle, DomainModule
{
    private EngineContext engine;
    private string defaultProvider;
    private string[] gameDefinitions;
    private ScriptingConfig settings;
    private GameplayScript[] gameScripts;
    private DomainScripts[ulong] domains;
    private sulfur_runtime_hook updateHook;
    private sulfur_event_subscription lifecycleSubscription;
    private bool updateHookRegistered;
    private bool deferGameScripts;
    private bool gameScriptsStarted;
    private bool failed;
    private string lastFailure;
    /// Runs the background updates of in-process scripts. Made for the first of them.
    private ScriptUpdateThread updateThread;
    /// The scripts whose background update has not returned yet.
    private GameplayScript[] updatingScripts;
    private Duration remainingUpdateTime;

    private this(EngineContext engine, string provider, const string[] definitions)
    {
        this.engine = engine;
        defaultProvider = provider;
        gameDefinitions = definitions.dup;
    }

    static bool start(EngineContext engine, const GameManifest manifest, string provider,
        out GameplayScripting scripting, out string error, bool deferGameScripts = false)
    {
        auto created = new GameplayScripting(engine, provider, manifest.scripts);
        created.deferGameScripts = deferGameScripts;
        ModuleDescriptor descriptor;
        descriptor.identifier = gameplayScriptingModuleIdentifier;
        descriptor.displayName = "Gameplay scripting";
        descriptor.description = "Script lifecycle and bindings through Sulfur Embed";
        descriptor.semanticVersion = ModuleVersion(1, 0, 0);
        descriptor.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
        descriptor.instanceFactory = () => created;
        auto registered = engine.modules().registerDescriptor(descriptor);
        if (registered != ModuleRegistrationStatus.success)
        {
            error = "unable to register gameplay scripting: " ~ registered.to!string;
            return false;
        }
        ModuleActivationFailure failure;
        if (engine.modules().activateModule(descriptor.identifier, failure) != ModuleActivationStatus.success)
        {
            error = created.lastFailure.length == 0 ? failure.describe() : created.lastFailure;
            return false;
        }
        scripting = created;
        return true;
    }

    string error()
    {
        if (lastFailure.length != 0)
            return lastFailure;
        string systemFailure(GameplayScript[] scripts)
        {
            foreach (script; scripts)
            {
                if (script.runtime is null)
                    continue;
                foreach (system; script.runtime.systems)
                {
                    if (system.failure.length != 0)
                    {
                        fail(script, "system '" ~ system.identifier ~ "'", system.failure);
                        return lastFailure;
                    }
                }
            }
            return null;
        }
        string reason = systemFailure(gameScripts);
        if (reason.length != 0)
            return reason;
        foreach (state; domains.byValue)
        {
            reason = systemFailure(state.scripts);
            if (reason.length != 0)
                return reason;
            foreach (entity; state.entities)
            {
                reason = systemFailure(entity.scripts);
                if (reason.length != 0)
                    return reason;
            }
        }
        return null;
    }

    bool initializeModule()
    {
        ManifestStatus status = resolveScriptingConfig(engine.configuration(), settings);
        if (status == ManifestStatus.success)
            return true;
        lastFailure = "unable to resolve scripting settings: " ~ status.to!string;
        return false;
    }

    bool startModule()
    {
        if (!deferGameScripts && !startGameScripts())
            return false;
        sulfur_status status = engine.registerEvent(&entityLifecycleEventType, 200,
            &entityLifecycle, cast(void*) this, &lifecycleSubscription);
        if (status == SULFUR_STATUS_SUCCESS)
        {
            status = engine.registerRuntimeHook(SULFUR_RUNTIME_UPDATE, -50,
                &gameUpdate, cast(void*) this, &updateHook);
            updateHookRegistered = status == SULFUR_STATUS_SUCCESS;
        }
        if (status == SULFUR_STATUS_SUCCESS)
            return true;
        lastFailure = "unable to attach gameplay scripting to the Sulfur Runtime: " ~
            describeScriptFailure(status, null);
        return false;
    }

    bool startGameScripts()
    {
        if (!gameScriptsStarted)
        {
            gameScriptsStarted = load(gameDefinitions, 0, 0, gameScripts) &&
                invoke(gameScripts, "activate");
        }
        return gameScriptsStarted;
    }

    bool executeModule(ulong deltaNanoseconds) { return true; }

    void shutdownModule()
    {
        finish();
    }

    bool finish()
    {
        if (updateHookRegistered)
        {
            cast(void) engine.removeRuntimeHook(updateHook);
            updateHookRegistered = false;
        }
        if (lifecycleSubscription != 0)
        {
            cast(void) engine.unregisterEvent(lifecycleSubscription);
            lifecycleSubscription = 0;
        }
        return release(gameScripts);
    }

    void destroyModule()
    {
        if (updateThread !is null && updatingScripts.length == 0)
        {
            updateThread.stop();
            updateThread = null;
        }
    }

    bool initializeDomain(void* domain) { return true; }

    bool startDomain(void* owner)
    {
        auto domain = cast(Domain) owner;
        // A replica's state comes from its remote authority; its domain and entity scripts run there.
        if (domain.authority() == DomainAuthority.replica)
            return true;
        auto state = new DomainScripts(domain);
        domains[domain.id()] = state;
        return load(domain.config().scripts, domain.id(), 0, state.scripts) &&
            invoke(state.scripts, "activate") && reconcileEntities(state);
    }

    bool pauseDomain(void* owner)
    {
        return changeDomainPause(cast(Domain) owner, true);
    }

    bool resumeDomain(void* owner)
    {
        return changeDomainPause(cast(Domain) owner, false);
    }

    private bool changeDomainPause(Domain domain, bool paused)
    {
        if (invokeDomain(domain, paused ? "pause" : "resume"))
        {
            return true;
        }
        if (auto state = domain.id() in domains)
        {
            foreach (script; (*state).scripts)
            {
                script.runtime.callbacksEnabled = paused && script.active;
            }
            foreach (entity; (*state).entities)
            {
                foreach (script; entity.scripts)
                {
                    script.runtime.callbacksEnabled = paused && script.active;
                }
            }
        }
        return false;
    }

    bool stopDomain(void* owner)
    {
        auto domain = cast(Domain) owner;
        auto state = domain.id() in domains;
        if (state is null)
            return true;
        bool result = releaseDomain(*state);
        domains.remove(domain.id());
        return result;
    }

    void destroyDomain(void* owner)
    {
        stopDomain(owner);
    }

    bool fixedUpdateDomain(void* owner, ulong deltaNanoseconds)
    {
        return advanceDomain(cast(Domain) owner, deltaNanoseconds);
    }

    bool variableUpdateDomain(void* owner, ulong deltaNanoseconds)
    {
        return advanceDomain(cast(Domain) owner, deltaNanoseconds);
    }

    private bool releaseDomain(DomainScripts state)
    {
        bool succeeded = true;
        foreach_reverse (entity; state.entities)
            succeeded = release(entity.scripts) && succeeded;
        state.entities = null;
        return release(state.scripts) && succeeded;
    }

    private bool advanceDomain(Domain domain, ulong delta)
    {
        auto state = domain.id() in domains;
        return state is null ||
            (reconcileEntities(*state) && invokeDomain(domain, "update", delta));
    }

    private bool invokeDomain(Domain domain, string phase, ulong delta = 0)
    {
        auto state = domain.id() in domains;
        if (state is null)
            return true;
        if (!invoke(state.scripts, phase, delta))
            return false;
        foreach (entity; state.entities)
        {
            if (entity.active && !invoke(entity.scripts, phase, delta))
                return false;
        }
        return true;
    }

    private static extern(C) sulfur_event_flow entityLifecycle(const(void)* payload, void* user)
    {
        auto scripting = cast(GameplayScripting) user;
        auto event = cast(const(EntityLifecycleEvent)*) payload;
        try
        {
            if (auto state = event.domainIdentifier in scripting.domains)
            {
                (*state).entitiesChanged = true;
                if (event.kind != EntityLifecycleEventKind.created)
                {
                    foreach (owner; (*state).entities)
                    {
                        if (owner.reference.entityIdentifier != event.entityIdentifier ||
                            owner.reference.generation != event.generation)
                            continue;
                        owner.transitions ~= event.kind;
                        if (event.kind != EntityLifecycleEventKind.activated)
                        {
                            foreach (script; owner.scripts)
                            {
                                if (script.runtime !is null)
                                    script.runtime.callbacksEnabled = false;
                            }
                        }
                        break;
                    }
                }
            }
        }
        catch (Exception cause)
        {
            scripting.lastFailure = cause.msg;
            scripting.failed = true;
        }
        return SULFUR_EVENT_CONTINUE;
    }

    private bool reconcileEntities(DomainScripts state, bool initializeNew = true)
    {
        if (!state.entitiesChanged)
            return true;
        state.entitiesChanged = false;
        auto domain = state.domain;
        foreach_reverse (index, entity; state.entities)
        {
            auto transitions = entity.transitions;
            entity.transitions = null;
            foreach (transition; transitions)
            {
                if (transition == EntityLifecycleEventKind.destroyed)
                    break;
                bool active = transition == EntityLifecycleEventKind.activated;
                if (entity.active != active)
                {
                    entity.active = active;
                    if (!invoke(entity.scripts, active ? "activate" : "deactivate"))
                        return false;
                    if (active && domain.state() == DomainLifecycleState.paused)
                    {
                        foreach (script; entity.scripts)
                            script.runtime.callbacksEnabled = false;
                    }
                }
            }
            Entity live;
            if (!domain.entities().lookup(entity.reference.entityIdentifier, live) ||
                live.reference() != entity.reference)
            {
                if (!release(entity.scripts))
                    return false;
                state.entities = state.entities[0 .. index] ~ state.entities[index + 1 .. $];
            }
        }

        if (!initializeNew)
        {
            state.entitiesChanged = true;
            return true;
        }
        foreach (entity; domain.entities().enumerate())
        {
            if (entity.scripts().length == 0)
                continue;
            EntityReference reference = entity.reference();
            EntityScripts scriptOwner;
            foreach (existing; state.entities)
            {
                if (existing.reference == reference)
                {
                    scriptOwner = existing;
                    break;
                }
            }
            if (scriptOwner is null)
            {
                scriptOwner = new EntityScripts(reference);
                state.entities ~= scriptOwner;
                if (!load(entity.scripts(), domain.id(), entity.id(), scriptOwner.scripts))
                    return false;
            }
            bool active = entity.state() == EntityLifecycleState.active;
            if (active && scriptOwner.active && domain.state() != DomainLifecycleState.paused)
            {
                foreach (script; scriptOwner.scripts)
                    script.runtime.callbacksEnabled = true;
            }
            if (scriptOwner.active != active)
            {
                scriptOwner.active = active;
                if (!invoke(scriptOwner.scripts, active ? "activate" : "deactivate"))
                    return false;
            }
        }
        return true;
    }

    private static extern(C) sulfur_status gameUpdate(sulfur_runtime* runtime,
        const(sulfur_runtime_context)* context, void* user)
    {
        try
        {
            auto scripting = cast(GameplayScripting) user;
            if (scripting.failed)
                return SULFUR_STATUS_COMPUTE_FAILED;
            scripting.remainingUpdateTime = backgroundFrameTime;
            if (!scripting.serviceUpdates())
                return SULFUR_STATUS_COMPUTE_FAILED;
            auto restart = scripting.engine.session().completeScriptRestart();
            if (!restart.ok())
            {
                scripting.lastFailure = "gameplay script requested a new game: " ~ restart.error;
                return SULFUR_STATUS_COMPUTE_FAILED;
            }
            foreach (domain; scripting.engine.domains().enumerate())
            {
                auto state = domain.id() in scripting.domains;
                if (state !is null && !scripting.reconcileEntities(*state,
                    domain.state() == DomainLifecycleState.running))
                    return SULFUR_STATUS_COMPUTE_FAILED;
            }
            return scripting.invoke(scripting.gameScripts, "update", context.delta_ns)
                ? SULFUR_STATUS_SUCCESS : SULFUR_STATUS_COMPUTE_FAILED;
        }
        catch (Exception cause)
        {
            (cast(GameplayScripting) user).lastFailure = cause.msg;
            return SULFUR_STATUS_COMPUTE_FAILED;
        }
    }

    private bool load(const string[] declarations, ulong domain, ulong entity, ref GameplayScript[] scripts)
    {
        foreach (reference; declarations)
        {
            auto script = new GameplayScript(domain, entity);
            scripts ~= script;
            if (!loadDefinition(script, reference))
                return false;
        }
        return true;
    }

    private bool loadDefinition(GameplayScript script, string reference)
    {
        script.reference = reference;
        string location = reference.startsWith("@script:") ? defaultProvider ~ "://" ~ reference : reference;
        string provider;
        ResourceId pointer;
        auto definitions = cast(ScriptDefinitionProvider) engine.resources().resolve(location, provider, pointer);
        ContentOrigin definitionOrigin;
        string reason;
        if (definitions is null || !pointer.value.startsWith("@script:"))
            return fail(script, "definition", "no script definition provider for '" ~ location ~ "'");
        if (!engine.contentTrust().providerOrigin(provider, definitionOrigin))
            return fail(script, "authorization", "the definition provider '" ~ provider ~ "' has no content origin");
        if (!engine.contentTrust().policy().permitsGameplayScripts(definitionOrigin, reason))
            return fail(script, "authorization", reason);
        if (!definitions.loadScriptDefinition(pointer.value["@script:".length .. $], script.definition, reason) ||
            !validateScriptDefinition(script.definition, reason))
            return fail(script, "definition", reason);

        string program = script.definition.resource;
        if (program.startsWith("@resource:"))
            program = provider ~ "://" ~ program;
        string programProvider;
        ResourceId programId;
        ContentOrigin programOrigin;
        if (engine.resources().resolve(program, programProvider, programId) is null ||
            !engine.contentTrust().providerOrigin(programProvider, programOrigin))
            return fail(script, "authorization", "the program resource '" ~ program ~ "' has no trusted provider");
        if (!engine.contentTrust().policy().permitsGameplayScripts(programOrigin, reason))
            return fail(script, "authorization", reason);

        PropertyValue allowed;
        string language = script.definition.language;
        if (!engine.configuration().get(scriptingLanguageSettingPrefix ~ language, allowed) ||
            allowed.kind != PropertyValueKind.boolean || !allowed.booleanValue)
            return fail(script, "authorization", "adapter '" ~ language ~ "' is disabled by configuration");

        ScriptingConfig config = settings;
        config.surfaces[] = false;
        foreach (surface; script.definition.requiredSurfaces)
        {
            if (!settings.surfaceEnabled(surface))
                return fail(script, "authorization", "surface '" ~ surface.to!string ~ "' is not granted");
            config.surfaces[surface] = true;
        }

        foreach (surface; script.definition.requiredNamedSurfaces)
        {
            if (!engine.configuration().get(scriptingApiSettingPrefix ~ surface, allowed) ||
                allowed.kind != PropertyValueKind.boolean || !allowed.booleanValue)
            {
                return fail(script, "authorization", "surface '" ~ surface ~ "' is not granted");
            }
            config.grantedNamedSurfaces ~= surface;
        }

        bool publicContent = definitionOrigin.source == NativeModuleSource.communityModification ||
            programOrigin.source == NativeModuleSource.communityModification;
        if (publicContent || config.profile == SULFUR_EXECUTION_GAME_MOD || config.profile == SULFUR_EXECUTION_X3D)
        {
            config.profile = SULFUR_EXECUTION_GAME_MOD;
            config.mode = ScriptExecutionModeSelection.sandboxed;
        }
        else if (config.mode == ScriptExecutionModeSelection.profile)
            config.mode = ScriptExecutionModeSelection.restricted;
        else if (config.mode == ScriptExecutionModeSelection.trusted)
            return fail(script, "authorization", "gameplay scripts require restricted or sandboxed execution");

        ScriptFunction[] bindings = script.functions();
        ScriptEvent[] events;
        ScriptResourceApi resourceApi;
        if (config.surfaceEnabled(ScriptApiSurface.resource))
        {
            string[] grants;
            foreach (resource; script.definition.resources)
            {
                string resourceProvider;
                ResourceId id;
                if (!validResourceReference(resource) ||
                    engine.resources().resolve(resource, resourceProvider, id) is null)
                    return fail(script, "authorization", "unknown resource '" ~ resource ~ "'");
                if (publicContent && (programProvider != provider || resourceProvider != provider))
                    return fail(script, "authorization", "a public mod can only grant its own resources");
                grants ~= resource;
            }
            config.resourceGrantCount = grants.length;
            resourceApi = new ScriptResourceApi(engine.resourceCache(), grants);
            bindings ~= resourceApi.functions();
        }
        ScriptPersistenceApi persistenceApi;
        if (config.surfaceEnabled(ScriptApiSurface.persistence))
        {
            persistenceApi = new ScriptPersistenceApi(engine, script.definition.identifier);
            bindings ~= persistenceApi.functions();
            events ~= persistenceScriptEvents();
            script.cleanup ~= () { auto keep = persistenceApi; (cast(void) keep); };
        }
        ScriptPackageApi packageApi;
        if (config.surfaceEnabled(ScriptApiSurface.packages))
        {
            packageApi = new ScriptPackageApi(engine);
            bindings ~= packageApi.functions();
            events ~= packageScriptEvents();
            script.cleanup ~= () { auto keep = packageApi; (cast(void) keep); };
        }
        ScriptSessionApi sessionApi;
        if (config.surfaceEnabled(ScriptApiSurface.session))
        {
            sessionApi = new ScriptSessionApi(engine, script.domain);
            bindings ~= sessionApi.functions();
            events ~= sessionScriptEvents();
            script.cleanup ~= () { auto keep = sessionApi; (cast(void) keep); };
        }

        foreach (identifier; engine.modules().activeModuleIdentifiers())
        {
            auto bindingProvider = cast(ScriptBindingProvider) engine.modules().activeModule(identifier);
            if (bindingProvider is null)
                continue;
            ScriptBindings offered = bindingProvider.scriptBindings(config);
            bool used;
            foreach (function_; offered.functions)
            {
                if (config.surfaceEnabled(function_.surface, function_.namedSurface))
                {
                    bindings ~= function_;
                    used = true;
                }
            }
            foreach (event; offered.events)
            {
                if (config.surfaceEnabled(event.surface, event.namedSurface))
                {
                    events ~= event;
                    used = true;
                }
            }
            if (used)
            {
                script.providers ~= identifier;
                engine.modules().retainDomainResource(identifier);
            }
            if (offered.cleanup !is null)
                script.cleanup ~= offered.cleanup;
        }

        sulfur_status status = engine.resourceCache().acquireBytes(program, script.program);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(script, "load '" ~ program ~ "'", describeScriptFailure(status, null));
        if (script.definition.compiled)
        {
            const bytes = script.program.bytes();
            version (Windows)
            {
                import std.digest : LetterCase, toHexString;
                import std.digest.sha : sha256Of;
                if (!bytes.length)
                    return fail(script, "authorize artifact", "empty compiled artifact");
                config.approvedArtifact = "artifact.sha256." ~ sha256Of(bytes).toHexString!(LetterCase.lower).idup;
            }
            else
            {
                char["artifact.sha256.".length + 65] approval;
                status = sulfur_embed_sandbox_artifact_policy_name(bytes.ptr, bytes.length, approval.ptr);
                if (status != SULFUR_STATUS_SUCCESS)
                    return fail(script, "authorize artifact", describeScriptFailure(status, null));
                config.approvedArtifact = approval.ptr.fromStringz.idup;
            }
        }

        string worker;
        if (config.mode == ScriptExecutionModeSelection.sandboxed)
        {
            worker = scriptWorkerPath(language);
            if (worker.length == 0)
                return fail(script, "open " ~ language, missingScriptCompanions(language));
        }
        else
        {
            openScriptAdapter(language);
        }
        DebugTarget debugTarget;
        auto debugging = engine.development.scripts;
        if (debugging !is null)
        {
            DebugProgram debugged;
            debugged.script = script.reference;
            debugged.resource = programProvider ~ "://" ~ programId.value;
            debugged.language = language;
            debugged.source = script.program.bytes();
            debugged.compiled = script.definition.compiled;
            debugged.sandboxed = worker.length != 0;
            debugged.domain = script.domain;
            debugged.entity = script.entity;
            debugTarget = debugging.open(debugged);
        }
        sulfur_embed_diagnostic diagnostic;
        status = ScriptRuntime.create(engine, config, language, sulfur_embed_configuration.init,
            bindings, script.runtime, diagnostic, events, worker, true, script.definition.backgroundUpdate, debugTarget);
        if (status != SULFUR_STATUS_SUCCESS && debugTarget !is null)
            debugging.close(debugTarget);
        if (status == SULFUR_STATUS_SUCCESS && worker.length == 0 && script.definition.compiled)
        {
            const ulong capabilities = sulfur_embed_context_adapter(script.runtime.context()).capabilities;
            enum ulong policyArtifacts = 1UL << 43;
            if ((capabilities & policyArtifacts) == 0 ||
                (capabilities & (1UL << SULFUR_EMBED_LOAD_ARTIFACT)) == 0)
            {
                script.runtime.destroy();
                script.runtime = null;
                status = SULFUR_STATUS_UNSUPPORTED;
                setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY,
                    "the adapter requires a sandbox worker for this compiled artifact");
            }
        }
        if (status == SULFUR_STATUS_UNSUPPORTED && worker.length == 0)
        {
            worker = scriptWorkerPath(language);
            if (worker.length != 0)
            {
                config.mode = ScriptExecutionModeSelection.sandboxed;
                status = ScriptRuntime.create(engine, config, language, sulfur_embed_configuration.init,
                    bindings, script.runtime, diagnostic, events, worker, true, script.definition.backgroundUpdate);
            }
            else if (diagnostic.message.ptr.fromStringz.startsWith("No available adapter"))
                return fail(script, "open " ~ language, missingScriptCompanions(language) ~ " (" ~
                    describeScriptFailure(status, &diagnostic) ~ ")");
        }
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(script, "open " ~ language, describeScriptFailure(status, &diagnostic));

        if (script.runtime.background && script.runtime.sandbox is null)
        {
            if (updateThread is null)
                updateThread = new ScriptUpdateThread;
            script.runtime.updateThread = updateThread;
        }
        if (resourceApi !is null)
            resourceApi.setPolicy(&script.runtime.executionPolicy.policy);

        bool[ScriptApiSurface.max + 1] available;
        bool[string] namedAvailable;
        foreach (function_; script.runtime.functionsBound())
        {
            if (function_.namedSurface.length == 0)
            {
                available[function_.surface] = true;
            }
            else
            {
                namedAvailable[function_.namedSurface] = true;
            }
        }
        foreach (event; events)
        {
            if (event.namedSurface.length != 0 && config.surfaceEnabled(ScriptApiSurface.event))
            {
                namedAvailable[event.namedSurface] = true;
            }
        }
        foreach (surface; script.definition.requiredSurfaces)
        {
            if (!available[surface] && !(surface == ScriptApiSurface.system &&
                script.definition.systems.length != 0 && script.domain != 0))
                return fail(script, "bind", "surface '" ~ surface.to!string ~ "' is unavailable for adapter '" ~
                    language ~ "' and the active capabilities");
        }

        foreach (surface; script.definition.requiredNamedSurfaces)
        {
            if (surface !in namedAvailable)
            {
                return fail(script, "bind", "surface '" ~ surface ~ "' is unavailable for adapter '" ~
                    language ~ "' and the active capabilities");
            }
        }

        script.runtime.artifactLoader = &script.loadParallelProgram;
        script.runtime.workerLoader = &script.loadWorkerProgram;
        status = script.loadProgram(diagnostic);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(script, "load '" ~ program ~ "'", describeScriptFailure(status, &diagnostic));

        script.loaded = true;
        if (!invoke([script], "initialize"))
            return false;
        if (script.definition.systems.length == 0)
            return true;
        if (!config.surfaceEnabled(ScriptApiSurface.system) || script.domain == 0)
            return fail(script, "register systems", "declared systems require a domain and the system grant");

        Domain domain;
        foreach (candidate; engine.domains().enumerate())
        {
            if (candidate.id() == script.domain)
                domain = candidate;
        }
        foreach (ref system; script.definition.systems)
        {
            auto callback = textPair("", system.entryPoint).value;
            status = script.runtime.registerSystem(domain, system.descriptor, &callback, diagnostic);
            if (status != SULFUR_STATUS_SUCCESS)
                return fail(script, "system '" ~ system.descriptor.identifier ~ "'",
                    describeScriptFailure(status, &diagnostic));
        }
        return true;
    }

    /// Invokes a declared, zero-argument callback on an already authorized game script.
    bool callGameHandler(string identifier, string handler, out string error)
    {
        foreach (script; gameScripts)
        {
            if ((script.definition.identifier != identifier && script.reference != identifier) ||
                !script.loaded || !script.active || !script.runtime.callbacksEnabled ||
                !script.definition.handlers.canFind(handler))
            {
                continue;
            }
            if (script.runtime.updating)
            {
                script.waitingEntries ~= WaitingEntry(null, handler);
                return true;
            }
            SimulationHold hold = engine.development.hold;
            if (hold !is null && hold.held())
            {
                hold.afterHold({
                    string failure;
                    if (!callGameHandler(identifier, handler, failure))
                        script.runtime.callbackFailure = failure;
                });
                return true;
            }
            sulfur_embed_diagnostic diagnostic;
            auto status = script.callEntry(handler, 0, diagnostic, false);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                error = describeScriptFailure(status, &diagnostic);
                return false;
            }
            return true;
        }
        error = "Game handler '" ~ identifier ~ "." ~ handler ~ "' is not declared by an active game script.";
        return false;
    }

    private bool invoke(GameplayScript[] scripts, string phase, ulong delta = 0)
    {
        foreach (script; scripts)
        {
            if (!script.loaded)
                continue;
            if (script.runtime.callbackFailure.length != 0 && phase == "update")
                return fail(script, "callback", script.runtime.callbackFailure);
            string entryPoint;
            foreach (member; __traits(allMembers, ScriptEntryPoints))
            {
                if (phase == member)
                    entryPoint = __traits(getMember, script.definition.entryPoints, member);
            }
            if (phase == "activate" && !script.runtime.updating)
                script.active = true;
            if (phase == "deactivate")
                script.active = false;
            if (phase == "deactivate" || phase == "pause" || phase == "destroy")
                script.runtime.callbacksEnabled = false;
            if (phase != "update" && script.runtime.updating)
            {
                script.waitingEntries ~= WaitingEntry(phase, null);
                continue;
            }
            if (entryPoint.length == 0)
            {
                if (phase == "activate" || phase == "resume")
                    script.runtime.callbacksEnabled = true;
                continue;
            }

            if (phase == "update" && script.runtime.background)
            {
                if (!startUpdate(script, entryPoint, delta))
                    return false;
                continue;
            }
            sulfur_embed_diagnostic diagnostic;
            sulfur_status status = script.callEntry(entryPoint, delta, diagnostic);
            if (status != SULFUR_STATUS_SUCCESS)
                return fail(script, phase ~ " (" ~ entryPoint ~ ")", describeScriptFailure(status, &diagnostic));
            if (phase == "activate" || phase == "resume")
                script.runtime.callbacksEnabled = true;
        }
        return true;
    }

    /// Starts the script's background update with the time since its last one, unless that is still running.
    private bool startUpdate(GameplayScript script, string entryPoint, ulong delta)
    {
        script.elapsed += delta;
        if (script.runtime.updating)
            return true;
        sulfur_embed_diagnostic diagnostic;
        sulfur_status status = script.runtime.beginUpdate(entryPoint,
            [cast(long) script.domain, cast(long) script.entity, cast(long) script.elapsed], diagnostic);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(script, "update (" ~ entryPoint ~ ")", describeScriptFailure(status, &diagnostic));
        script.elapsed = 0;
        updatingScripts ~= script;
        // A short update returns within the frame that started it, as it would on this thread.
        return serviceUpdate(script);
    }

    /// The point in each frame where background updates may call the engine, and where they end.
    private bool serviceUpdates()
    {
        // Carrying out a call can remove scripts, so the list is read anew each time.
        for (size_t index = 0; index < updatingScripts.length;)
        {
            GameplayScript script = updatingScripts[index];
            if (!serviceUpdate(script))
                return false;
            if (index < updatingScripts.length && updatingScripts[index] is script)
                ++index;
        }
        return true;
    }

    /// Carries out the engine calls of the script's update within what is left of the frame's time for
    /// them. When the update has returned, what waited for it follows. False when the script failed.
    private bool serviceUpdate(GameplayScript script)
    {
        const MonoTime start = MonoTime.currTime;
        bool returned = script.runtime.serviceUpdate(start + remainingUpdateTime);
        const Duration spent = MonoTime.currTime - start;
        remainingUpdateTime = spent < remainingUpdateTime ? remainingUpdateTime - spent : Duration.zero;
        if (!returned)
            return true;

        sulfur_embed_diagnostic diagnostic;
        sulfur_status status = script.runtime.endUpdate(diagnostic);
        forgetUpdate(script);
        if (script.closing)
            return close(script);
        if (status != SULFUR_STATUS_SUCCESS)
            return fail(script, "update (" ~ script.definition.entryPoints.update ~ ")",
                describeScriptFailure(status, &diagnostic));
        return finishWaiting(script);
    }

    private void forgetUpdate(GameplayScript script)
    {
        foreach (index, candidate; updatingScripts)
        {
            if (candidate is script)
            {
                foreach (next; index + 1 .. updatingScripts.length)
                    updatingScripts[next - 1] = updatingScripts[next];
                updatingScripts[$ - 1] = null;
                updatingScripts = updatingScripts[0 .. $ - 1];
                updatingScripts.assumeSafeAppend();
                return;
            }
        }
    }

    /// Runs what waited for the script's update to return: events and timers, then entry points and
    /// handlers in the order they were asked for.
    private bool finishWaiting(GameplayScript script)
    {
        script.runtime.deliverWaitingCallbacks();
        WaitingEntry[] waiting = script.waitingEntries;
        script.waitingEntries = null;
        foreach (entry; waiting)
        {
            if (entry.phase.length != 0)
            {
                if (!invoke([script], entry.phase))
                    return false;
                continue;
            }
            if (!script.active)
                continue;
            sulfur_embed_diagnostic diagnostic;
            sulfur_status status = script.callEntry(entry.handler, 0, diagnostic, false);
            if (status != SULFUR_STATUS_SUCCESS)
                return fail(script, "handler '" ~ entry.handler ~ "'", describeScriptFailure(status, &diagnostic));
        }
        return true;
    }

    private bool release(ref GameplayScript[] scripts)
    {
        bool success = true;
        foreach_reverse (script; scripts)
        {
            // A script removed by its own background update is closed once that returns.
            if (script.runtime !is null && script.runtime.updating && script.runtime.servicing)
                script.closing = true;
            else
                success = close(script) && success;
        }
        scripts = null;
        return success;
    }

    private bool close(GameplayScript script)
    {
        bool success = true;
        if (script.runtime !is null && script.runtime.updating)
        {
            script.runtime.abandonUpdate();
            forgetUpdate(script);
        }
        if (script.waitingEntries.length != 0)
            success = finishWaiting(script);
        if (script.active)
            success = invoke([script], "deactivate") && success;
        success = invoke([script], "destroy") && success;
        if (script.runtime !is null)
        {
            sulfur_status status = script.runtime.destroy();
            if (status != SULFUR_STATUS_SUCCESS)
                success = fail(script, "close", describeScriptFailure(status, null));
        }
        foreach_reverse (cleanup; script.cleanup)
            cleanup();
        foreach (provider; script.providers)
            engine.modules().releaseDomainResource(provider);
        script.program.release();
        return success;
    }

    private bool fail(GameplayScript script, string operation, string reason)
    {
        lastFailure = "gameplay script '" ~ script.reference ~ "' (domain " ~ script.domain.to!string ~
            ", entity " ~ script.entity.to!string ~ "), " ~ operation ~ ": " ~ reason;
        return false;
    }
}

private final class GameplayCallback
{
    ScriptRuntime runtime;
    ulong identifier;
    string name;
    sulfur_embed_value callable;
    sulfur_event_context* events;
    sulfur_event_subscription subscription;
    sulfur_embed_event_convert_function convert;
    bool useHandle;
    sulfur_embed_value[] deferredEvents;
    sulfur_event_timer deferredTimer;
    sulfur_event_loop* loop;
    sulfur_event_timer timer;
    bool repeating;
    ulong interval;
    /// The timer elapsed, or an event was raised, during the script's background update.
    bool waiting, elapsed;

    this(ScriptRuntime runtime, ulong identifier, const(sulfur_embed_value)* callback)
    {
        this.runtime = runtime;
        this.identifier = identifier;
        if (callback.kind == SULFUR_EMBED_STRING)
            name = callback.as.string.data[0 .. callback.as.string.size].idup;
        else
            cast(void) sulfur_embed_value_retain(cast(sulfur_embed_value*) callback, &callable);
    }

    void release()
    {
        if (subscription != 0)
            cast(void) sulfur_event_off(events, subscription);
        if (timer != 0)
            cast(void) sulfur_event_loop_cancel_timer(loop, timer);
        if (deferredTimer != 0)
        {
            cast(void) sulfur_event_loop_cancel_timer(runtime.engine.eventLoop(), deferredTimer);
            deferredTimer = 0;
        }
        foreach (ref value; deferredEvents)
        {
            sulfur_embed_value_release(&value);
        }
        deferredEvents = null;
        subscription = 0;
        timer = 0;
        elapsed = false;
        if (runtime.updating && callable.kind == SULFUR_EMBED_CALLABLE)
        {
            // The update thread holds the script the function belongs to.
            runtime.releasedCallables ~= callable;
            callable = sulfur_embed_value.init;
            return;
        }
        sulfur_embed_value_release(&callable);
    }

    private bool held()
    {
        SimulationHold hold = runtime.engine.development.hold;
        return hold !is null && hold.held();
    }

    /// Delivers this callback once the development host lets the game go on.
    private void waitForHold()
    {
        if (!waiting)
            runtime.engine.development.hold.afterHold(&deliverWaiting);
        waiting = true;
    }

    private void waitForUpdate()
    {
        if (!waiting)
            runtime.waitingCallbacks ~= this;
        waiting = true;
    }

    void deliverWaiting()
    {
        waiting = false;
        if (deferredEvents.length != 0)
            deliverDeferredEvents(cast(void*) this);
        if (elapsed)
        {
            elapsed = false;
            timerElapsed(cast(void*) this);
        }
    }

    sulfur_status startTimer()
    {
        return repeating
            ? sulfur_event_loop_every(loop, interval, &timerElapsed, cast(void*) this, &timer)
            : sulfur_event_loop_after(loop, interval, &timerElapsed, cast(void*) this, &timer);
    }

    private bool invoke(sulfur_embed_value* arguments, size_t count)
    {
        sulfur_embed_request request;
        request.operation = SULFUR_EMBED_CALL;
        sulfur_embed_value retainedCallable;
        scope (exit) sulfur_embed_value_release(&retainedCallable);
        if (name !is null)
        {
            request.as.call.name = name.toStringz;
        }
        else
        {
            if (sulfur_embed_value_retain(&callable, &retainedCallable) != SULFUR_STATUS_SUCCESS)
            {
                runtime.callbackFailure = "unable to retain the script callback during dispatch";
                return false;
            }
            request.as.call.callable = &retainedCallable;
        }
        request.as.call.arguments = arguments;
        request.as.call.count = count;
        sulfur_embed_diagnostic diagnostic;
        sulfur_embed_value result;
        sulfur_status status = runtime.execute(request, &result, diagnostic);
        scope (exit) sulfur_embed_value_release(&result);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            runtime.callbackFailure = describeScriptFailure(status, &diagnostic);
            return false;
        }
        return result.kind == SULFUR_EMBED_BOOL && result.as.boolean;
    }

    private bool invokeEvent(ref sulfur_embed_value value)
    {
        if (!useHandle)
        {
            return invoke(&value, 1);
        }
        if (runtime.nextEvent > long.max)
        {
            runtime.callbackFailure = "event handle space exhausted";
            return false;
        }
        ulong previous = runtime.activeEvent;
        auto previousPayload = runtime.activeEventPayload;
        runtime.activeEvent = runtime.nextEvent++;
        runtime.activeEventPayload = &value;
        scope (exit)
        {
            runtime.activeEvent = previous;
            runtime.activeEventPayload = previousPayload;
        }
        sulfur_embed_value handle;
        handle.kind = SULFUR_EMBED_I64;
        handle.as.i64 = cast(long) runtime.activeEvent;
        return invoke(&handle, 1);
    }

    private void deferEvent(ref sulfur_embed_value value)
    {
        if (runtime.updating)
        {
            waitForUpdate();
        }
        else if (held())
        {
            waitForHold();
        }
        else if (deferredTimer == 0)
        {
            sulfur_status status = sulfur_event_loop_after(runtime.engine.eventLoop(), 1,
                &deliverDeferredEvents, cast(void*) this, &deferredTimer);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                runtime.callbackFailure = "unable to defer an event raised during a script call";
                return;
            }
        }
        deferredEvents ~= value;
        value = sulfur_embed_value.init;
    }

    private static extern(C) void deliverDeferredEvents(void* user)
    {
        auto registration = cast(GameplayCallback) user;
        if (registration.runtime.updating)
        {
            registration.deferredTimer = 0;
            registration.waitForUpdate();
            return;
        }
        if (registration.held())
        {
            registration.deferredTimer = 0;
            registration.waitForHold();
            return;
        }
        auto pending = registration.deferredEvents;
        registration.deferredEvents = null;
        registration.deferredTimer = 0;
        scope (exit)
        {
            foreach (ref value; pending)
            {
                sulfur_embed_value_release(&value);
            }
        }
        try
        {
            foreach (ref value; pending)
            {
                if (registration.subscription == 0 || !registration.runtime.callbacksEnabled)
                {
                    break;
                }
                registration.invokeEvent(value);
            }
        }
        catch (Exception failure)
        {
            registration.runtime.callbackFailure = failure.msg;
        }
    }

    static extern(C) sulfur_event_flow receiveEvent(const(void)* payload, void* user)
    {
        auto registration = cast(GameplayCallback) user;
        try
        {
            if (!registration.runtime.callbacksEnabled)
                return SULFUR_EVENT_CONTINUE;
            sulfur_embed_value value;
            scope (exit) sulfur_embed_value_release(&value);
            sulfur_status status = registration.convert(payload, null, &value);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                registration.runtime.callbackFailure = describeScriptFailure(status, null);
            }
            else if (registration.runtime.exclusiveCall || registration.held())
            {
                registration.deferEvent(value);
            }
            else if (registration.invokeEvent(value))
            {
                return SULFUR_EVENT_STOP;
            }
        }
        catch (Exception failure)
        {
            registration.runtime.callbackFailure = failure.msg;
        }
        return SULFUR_EVENT_CONTINUE;
    }

    static extern(C) void timerElapsed(void* user)
    {
        auto registration = cast(GameplayCallback) user;
        try
        {
            if (!registration.repeating)
                registration.timer = 0;
            if (registration.runtime.updating)
            {
                registration.elapsed = true;
                registration.waitForUpdate();
                return;
            }
            if (registration.held())
            {
                registration.elapsed = true;
                registration.waitForHold();
                return;
            }
            if (registration.runtime.callbacksEnabled)
            {
                registration.invoke(null, 0);
                if (!registration.repeating)
                {
                    registration.release();
                    registration.runtime.callbacks.remove(registration.identifier);
                }
            }
            else if (!registration.repeating && registration.startTimer() != SULFUR_STATUS_SUCCESS)
                registration.runtime.callbackFailure = "unable to defer a timer for a paused script";
        }
        catch (Exception failure)
        {
            registration.runtime.callbackFailure = failure.msg;
        }
    }
}

private final class DomainScripts
{
    Domain domain;
    GameplayScript[] scripts;
    EntityScripts[] entities;
    bool entitiesChanged = true;

    this(Domain domain) { this.domain = domain; }
}

private final class EntityScripts
{
    EntityReference reference;
    GameplayScript[] scripts;
    bool active;
    EntityLifecycleEventKind[] transitions;

    this(EntityReference reference) { this.reference = reference; }
}

/// A lifecycle phase or a handler asked for during a script's background update.
private struct WaitingEntry
{
    string phase;
    string handler;
}

private final class GameplayScript
{
    ScriptDefinition definition;
    string reference;
    ScriptRuntime runtime;
    ResourceHandle program;
    ulong domain;
    ulong entity;
    bool loaded;
    bool active;
    string[] providers;
    void delegate()[] cleanup;
    /// Time that passed without a new background update, in nanoseconds.
    ulong elapsed;
    WaitingEntry[] waitingEntries;
    /// Its own background update removed it.
    bool closing;

    this(ulong domain, ulong entity)
    {
        this.domain = domain;
        this.entity = entity;
    }

    ScriptFunction[] functions()
    {
        return [ScriptFunction(ScriptApiSurface.core, "script_config",
            new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_STRING),
            &scriptCallTrampoline!(GameplayScript, "configuration", "script_config"), cast(void*) this)];
    }

    sulfur_status configuration(ref ScriptCall call)
    {
        string key;
        if (!call.expectArguments(1) || !call.text(0, key))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        foreach (ref entry; definition.configuration)
        {
            if (entry.identifier != key)
                continue;
            string text;
            final switch (entry.value.kind)
            {
            case PropertyValueKind.string:
            case PropertyValueKind.enumeration:
                text = entry.value.stringValue;
                break;
            case PropertyValueKind.boolean:
                text = entry.value.booleanValue.to!string;
                break;
            case PropertyValueKind.signedInteger:
                text = entry.value.signedValue.to!string;
                break;
            case PropertyValueKind.unsignedInteger:
                text = entry.value.unsignedValue.to!string;
                break;
            case PropertyValueKind.floatingPoint:
                text = entry.value.floatingValue.to!string;
                break;
            case PropertyValueKind.unsupported:
            case PropertyValueKind.array:
            case PropertyValueKind.map:
            case PropertyValueKind.bytes:
                return call.failRuntime("unsupported configuration value");
            }
            if (call.result is null)
                return SULFUR_STATUS_SUCCESS;
            sulfur_embed_value value;
            value.kind = SULFUR_EMBED_STRING;
            value.as.string.data = text.ptr;
            value.as.string.size = text.length;
            return sulfur_embed_value_retain(&value, call.result);
        }
        return call.failRuntime("unknown script configuration key '" ~ key ~ "'");
    }

    private sulfur_embed_request programRequest()
    {
        const(ubyte)[] bytes = program.bytes();
        sulfur_embed_request request;
        if (definition.compiled)
        {
            request.operation = SULFUR_EMBED_LOAD_ARTIFACT;
            request.as.artifact.data = bytes.ptr;
            request.as.artifact.size = bytes.length;
        }
        else
        {
            request.operation = SULFUR_EMBED_EVALUATE;
            request.as.evaluate.source = cast(const(char)*) bytes.ptr;
            request.as.evaluate.size = bytes.length;
            request.as.evaluate.filename = reference.toStringz;
        }
        return request;
    }

    sulfur_status loadProgram(ref sulfur_embed_diagnostic diagnostic)
    {
        return loadWorkerProgram(runtime, diagnostic);
    }

    sulfur_status loadWorkerProgram(ScriptRuntime target, ref sulfur_embed_diagnostic diagnostic)
    {
        auto request = programRequest();
        return target.debugTarget !is null ? target.loadDebugProgram(request, diagnostic)
            : target.execute(request, null, diagnostic);
    }

    sulfur_status loadParallelProgram(sulfur_embed_context* context, ref sulfur_embed_diagnostic diagnostic)
    {
        auto request = programRequest();
        sulfur_status status = sulfur_embed_execute(context, &request, null);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            if (auto last = sulfur_embed_last_diagnostic(context))
                diagnostic = *last;
        }
        return status;
    }

    sulfur_status callEntry(string entry, ulong delta, out sulfur_embed_diagnostic diagnostic,
        bool lifecycle = true)
    {
        sulfur_embed_value[3] arguments;
        foreach (index, value; [domain, entity, delta])
        {
            arguments[index].kind = SULFUR_EMBED_I64;
            arguments[index].as.i64 = cast(long) value;
        }
        sulfur_embed_request request;
        request.operation = SULFUR_EMBED_CALL;
        request.as.call.name = entry.toStringz;
        if (lifecycle)
        {
            request.as.call.arguments = arguments.ptr;
            request.as.call.count = arguments.length;
        }
        sulfur_embed_value result;
        sulfur_status status = runtime.execute(request, &result, diagnostic);
        return entryPointStatus(status, result, diagnostic);
    }
}
