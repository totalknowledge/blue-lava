// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting_runtime;

import bluelava.core.component_pool : ComponentLifecycleEvent, componentLifecycleEventType;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.entity_model : EntityLifecycleEvent, entityLifecycleEventType;
import bluelava.core.scripting;
import bluelava.core.system : SystemDescriptor, SystemExecutionContext, SystemExecutionMode,
    SystemPhase, SystemStatus, validateSystemDescriptor;
import bluelava.sulfur.native;
import std.conv : to;
import std.string : fromStringz, toStringz;

/// Loads a game's scripts into a context Core created for one parallel script system. Core
/// calls it on the thread that created the `ScriptRuntime`; the Player or Server loads the same
/// sources it loads into `ScriptRuntime.context()`, so the system's callback name resolves.
alias ScriptContextLoader = sulfur_status delegate(sulfur_embed_context* context,
    ScriptLanguage language, string systemIdentifier, ref sulfur_embed_diagnostic diagnostic);

/// True once Core can hand a script context to a scheduler worker (Sulfur request 004,
/// `sulfur-requests/004-embed-context-thread-handoff.md`). Until then `parallel` script systems
/// are refused. Package-visible so tests can run the parallel path on the creating thread.
package __gshared bool contextHandoffAvailable = false;

/// `SULFUR_EMBED_MULTIPLE_CONTEXTS | SULFUR_EMBED_CONCURRENT_CONTEXTS` from `<sulfur/embed.h>`.
/// ImportC cannot expand their `UINT64_C` definitions.
private enum ulong concurrentContextCapabilities = (1UL << 32) | (1UL << 39);

/// One Sulfur Embed context bound to the Blue Lava engine API of one engine context.
///
/// Sulfur owns the language runtime, adapter registration and execution. The Player or Server
/// registers the adapters it links in a `sulfur_embed_registry`, chooses the language and loads
/// scripts with `sulfur_embed_execute` on `context()`. This object enforces the scripting
/// configuration, installs the permitted engine functions and owns the system and event
/// registrations scripts make. Create, use and destroy it on the engine Runtime's owner thread;
/// call `destroy` explicitly, it is not left to garbage collection.
final class ScriptRuntime
{
    private EngineContext engine;
    private ScriptApi api;
    private ScriptLanguage scriptLanguage;
    private const(sulfur_embed_adapter)* adapter;
    private sulfur_embed_config embedConfiguration;
    private ScriptExecutionPolicy executionPolicy;
    private ScriptContextLoader contextLoader;
    private sulfur_embed_context* nativeContext;
    private ScriptFunction[] boundFunctions;
    private sulfur_embed_binding[] bindings;
    private ScriptSystem[] systems;
    private bool[sulfur_embed_registration] eventRegistrations;
    private bool destroyed;

    private this(EngineContext engineContext, ScriptLanguage language)
    {
        engine = engineContext;
        api = new ScriptApi(engineContext);
        scriptLanguage = language;
    }

    /// Creates a script context for `language` from the adapter registered under that
    /// language's name in `registry`. `embedConfig` supplies adapter configuration and limits;
    /// its execution policy is replaced by the one built from `config`. `additionalFunctions`
    /// adds functions of other engine surfaces, such as the resource surface.
    static sulfur_status create(EngineContext engine, sulfur_embed_registry* registry,
        const ScriptingConfig config, ScriptLanguage language, sulfur_embed_config embedConfig,
        ScriptFunction[] additionalFunctions, out ScriptRuntime runtime,
        out sulfur_embed_diagnostic diagnostic)
    {
        if (engine is null || engine.isDestroyed() || registry is null)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (!config.languageEnabled(language))
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY,
                "Script language disabled by configuration: " ~ to!string(language));
            return SULFUR_STATUS_UNSUPPORTED;
        }
        const(sulfur_embed_adapter)* adapter = sulfur_embed_registry_find(registry,
            to!string(language).toStringz);
        if (adapter is null)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_RUNTIME,
                "No Sulfur Embed adapter registered for " ~ to!string(language));
            return SULFUR_STATUS_UNSUPPORTED;
        }

        auto created = new ScriptRuntime(engine, language);
        ScriptFunction[] functions = created.api.functions() ~ created.functions() ~ additionalFunctions;
        ScriptExecutionPolicy policy;
        sulfur_status status = buildScriptExecutionPolicy(config, functions, policy);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            setDiagnostic(diagnostic, SULFUR_EMBED_ERROR_POLICY, "Invalid scripting execution policy");
            return status;
        }
        created.adapter = adapter;
        created.executionPolicy = policy;
        created.embedConfiguration = embedConfig;
        created.embedConfiguration.execution_policy = &created.executionPolicy.policy;
        ScriptFunction[] permitted = permittedScriptFunctions(created.executionPolicy, functions);
        status = createBoundContext(adapter, created.embedConfiguration, permitted,
            created.nativeContext, created.bindings, diagnostic);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        created.boundFunctions = permitted;
        runtime = created;
        return SULFUR_STATUS_SUCCESS;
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
        return scriptLanguage;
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
        return [
            ScriptFunction(ScriptApiSurface.system, "system_register", null,
                &scriptCallTrampoline!(ScriptRuntime, "systemRegister", "system_register"), self),
            ScriptFunction(ScriptApiSurface.system, "system_unregister", null,
                &scriptCallTrampoline!(ScriptRuntime, "systemUnregister", "system_unregister"), self),
            ScriptFunction(ScriptApiSurface.system, "system_set_enabled", null,
                &scriptCallTrampoline!(ScriptRuntime, "systemSetEnabled", "system_set_enabled"), self),
            ScriptFunction(ScriptApiSurface.event, "event_on", null,
                &scriptCallTrampoline!(ScriptRuntime, "eventOn", "event_on"), self),
            ScriptFunction(ScriptApiSurface.event, "event_off", null,
                &scriptCallTrampoline!(ScriptRuntime, "eventOff", "event_off"), self),
        ];
    }

    /// Removes script systems and event registrations, then destroys the Sulfur context.
    sulfur_status destroy()
    {
        if (destroyed)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        destroyed = true;
        foreach (registration; eventRegistrations.keys)
        {
            (cast(void) sulfur_embed_registration_remove(nativeContext, registration));
        }
        eventRegistrations.clear();
        foreach (system; systems)
        {
            system.release();
        }
        systems = null;
        sulfur_status status = sulfur_embed_context_destroy(nativeContext);
        nativeContext = null;
        return status;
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
        if (kind == SULFUR_EMBED_STRING || kind == SULFUR_EMBED_CALLABLE)
        {
            return true;
        }
        call.fail(SULFUR_EMBED_ERROR_CONVERSION,
            "argument " ~ to!string(index) ~ " must be a function or a function name");
        return false;
    }

    private string parallelRefusal()
    {
        if (!contextHandoffAvailable)
        {
            return "parallel script systems need Sulfur Embed context hand-off (Sulfur request 004)";
        }
        if ((adapter.capabilities & concurrentContextCapabilities) != concurrentContextCapabilities)
        {
            return scriptLanguage == ScriptLanguage.webassembly
                ? "parallel WebAssembly systems need several WebAssembly contexts (Sulfur request 005)"
                : "the " ~ to!string(scriptLanguage) ~ " adapter cannot run concurrent contexts";
        }
        if (contextLoader is null)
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
        bool parallel = descriptor.executionMode == SystemExecutionMode.parallel;
        if (parallel)
        {
            if (call.arguments[3].kind != SULFUR_EMBED_STRING)
            {
                return call.fail(SULFUR_EMBED_ERROR_CONVERSION,
                    "a parallel system's callback must be a function name");
            }
            string refusal = parallelRefusal();
            if (refusal !is null)
            {
                return call.fail(SULFUR_EMBED_ERROR_POLICY, refusal, SULFUR_STATUS_UNSUPPORTED);
            }
        }
        SystemStatus valid = validateSystemDescriptor(descriptor);
        if (valid != SystemStatus.success)
        {
            return call.failRuntime(to!string(valid));
        }

        auto system = new ScriptSystem(this, domain.id(), identifier);
        sulfur_status status = sulfur_embed_value_retain(
            cast(sulfur_embed_value*) &call.arguments[3], &system.callback);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return call.failRuntime("cannot retain system callback");
        }
        if (system.callback.kind == SULFUR_EMBED_STRING)
        {
            system.callbackName = system.callback.as.string.data[0 .. system.callback.as.string.size].idup;
        }
        if (parallel)
        {
            sulfur_embed_diagnostic contextDiagnostic;
            status = system.createContext(descriptor, contextDiagnostic);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                system.release();
                return call.failRuntime("parallel system context: " ~
                    fromStringz(contextDiagnostic.message.ptr).idup);
            }
        }
        SystemStatus registered = domain.systems().register(descriptor, &system.execute);
        if (registered != SystemStatus.success)
        {
            system.release();
            return call.failRuntime(to!string(registered));
        }
        system.registered = true;
        systems ~= system;
        return call.returnNothing();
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
    sulfur_status eventOn(ref ScriptCall call)
    {
        string kind;
        if (!call.expectArguments(2) || !call.text(0, kind) || !callbackArgument(call, 1))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        const(sulfur_event_type)* eventType;
        sulfur_embed_event_convert_fn convert;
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
        else
        {
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "unknown event kind " ~ kind);
        }
        sulfur_event_context* events = engine.isDestroyed() ? null : engine.eventContext();
        if (events is null)
        {
            return call.failRuntime("engine context destroyed");
        }
        sulfur_embed_callback callback;
        __traits(getMember, callback, "function") = *cast(sulfur_embed_value*) &call.arguments[1];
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

    sulfur_status eventOff(ref ScriptCall call)
    {
        ulong registration;
        if (!call.expectArguments(1) || !call.identifier(0, registration))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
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
    ScriptApi ownApi;
    sulfur_embed_binding[] ownBindings;

    this(ScriptRuntime owner, ulong owningDomainId, string systemIdentifier)
    {
        runtime = owner;
        domainId = owningDomainId;
        identifier = systemIdentifier;
    }

    /// Creates this parallel system's context with an API limited to the declared components,
    /// then lets the Player or Server load the game's scripts into it.
    sulfur_status createContext(const SystemDescriptor descriptor, ref sulfur_embed_diagnostic diagnostic)
    {
        ownApi = new ScriptApi(runtime.engine, descriptor.readComponents, descriptor.writeComponents);
        ScriptFunction[] permitted = permittedScriptFunctions(runtime.executionPolicy, ownApi.functions());
        sulfur_status status = createBoundContext(runtime.adapter, runtime.embedConfiguration, permitted,
            ownContext, ownBindings, diagnostic);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        status = runtime.contextLoader(ownContext, runtime.scriptLanguage, identifier, diagnostic);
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
        if (runtime.destroyed || scriptContext is null)
        {
            return false;
        }
        if (ownContext !is null ? acquireScriptContext(ownContext) != SULFUR_STATUS_SUCCESS
            : !sulfur_embed_context_is_owner(scriptContext))
        {
            return false;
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
        sulfur_status status = sulfur_embed_execute(scriptContext, &request, &result);
        bool succeeded = status == SULFUR_STATUS_SUCCESS &&
            !(result.kind == SULFUR_EMBED_BOOL && !result.as.boolean);
        sulfur_embed_value_release(&result);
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
        if (ownContext !is null)
        {
            (cast(void) sulfur_embed_context_destroy(ownContext));
            ownContext = null;
        }
    }
}

/// Makes the calling scheduler worker the owner of a parallel system's context. Until Sulfur
/// request 004 a context can only run on the thread that created it.
private sulfur_status acquireScriptContext(sulfur_embed_context* context)
{
    return sulfur_embed_context_is_owner(context) ? SULFUR_STATUS_SUCCESS : SULFUR_STATUS_RESOURCE_BUSY;
}

/// Creates and initializes a context with the runtime's adapter and policy, and binds
/// `permitted` to it. On failure the context is destroyed and `diagnostic` explains why.
private sulfur_status createBoundContext(const(sulfur_embed_adapter)* adapter,
    sulfur_embed_config config, ScriptFunction[] permitted, out sulfur_embed_context* context,
    out sulfur_embed_binding[] bindings, ref sulfur_embed_diagnostic diagnostic)
{
    sulfur_status status = sulfur_embed_context_create(cast(sulfur_embed_adapter*) adapter, &config,
        &context, &diagnostic);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return status;
    }
    status = sulfur_embed_context_initialize(context);
    if (status == SULFUR_STATUS_SUCCESS)
    {
        status = bindScriptFunctions(adapter, context, permitted, bindings);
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

private sulfur_status bindScriptFunctions(const(sulfur_embed_adapter)* adapter,
    sulfur_embed_context* context, ScriptFunction[] permitted, out sulfur_embed_binding[] bindings)
{
    bindings.length = permitted.length;
    foreach (index, function_; permitted)
    {
        bindings[index].space = scriptBindingSpace.ptr;
        bindings[index].name = function_.name.toStringz;
        bindings[index].kind = SULFUR_EMBED_BIND_FUNCTION;
        __traits(getMember, bindings[index].as, "function").call = function_.call;
        __traits(getMember, bindings[index].as, "function").user = function_.user;
    }
    if (bindings.length == 0)
    {
        return SULFUR_STATUS_SUCCESS;
    }
    if (adapter is sulfur_embed_webassembly_adapter())
    {
        foreach (index, function_; permitted)
        {
            if (function_.webassemblySignature is null)
            {
                continue;
            }
            sulfur_status status = sulfur_embed_webassembly_register_import(context,
                &bindings[index], function_.webassemblySignature.toStringz);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                return status;
            }
        }
        return SULFUR_STATUS_SUCCESS;
    }
    if ((adapter.capabilities & (1UL << SULFUR_EMBED_REGISTER_BINDINGS)) == 0)
    {
        return SULFUR_STATUS_UNSUPPORTED;
    }
    return sulfur_embed_register_bindings(context, bindings.ptr, bindings.length);
}

private void setDiagnostic(ref sulfur_embed_diagnostic diagnostic, sulfur_embed_error_kind kind, string message)
{
    diagnostic.kind = kind;
    size_t length = message.length < diagnostic.message.length - 1
        ? message.length : diagnostic.message.length - 1;
    diagnostic.message[0 .. length] = message[0 .. length];
    diagnostic.message[length] = '\0';
}

private sulfur_embed_pair textPair(string key, string value) nothrow
{
    sulfur_embed_pair pair;
    pair.key = key.ptr;
    pair.key_size = key.length;
    pair.value.kind = SULFUR_EMBED_STRING;
    pair.value.as.string.data = value.ptr;
    pair.value.as.string.size = value.length;
    return pair;
}

private sulfur_embed_pair integerPair(string key, ulong value) nothrow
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
