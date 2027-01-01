// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.scripting;

import bluelava.core.component : ComponentStatus;
import bluelava.core.configuration : ConfigurationManager, SettingRuntimeState, SettingsApplyResult, makeBool, makeFloat, makeString;
import bluelava.core.context : EngineContext;
import bluelava.core.domain : Domain;
import bluelava.core.domain_types : DomainStatus;
import bluelava.core.entity : Entity, EntityConfig, EntityStatus;
import bluelava.core.entity_model : EntityOperationOutcome;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationSettingPolicy, ConfigurationScope, ManifestStatus;
import bluelava.core.system : SystemDescriptor, SystemExecutionMode, SystemStatus, validateSystemDescriptor;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind, TypeDescriptor;
import bluelava.sulfur.native;
import std.conv : to;
import std.string : toStringz;

/// Script languages Blue Lava can enable. Member names are the Sulfur Embed adapter names
/// looked up in a `sulfur_embed_registry`; the languages themselves are implemented by Sulfur.
enum ScriptLanguage
{
    webassembly,
    javascript,
    python,
    java,
}

/// Engine API surfaces a game designer can expose to scripts.
enum ScriptApiSurface
{
    domain,
    entity,
    component,
    system,
    event,
    resource,
    /// Building game-defined interfaces and binding them to gameplay state, served by the
    /// UI module's script functions (`bluelava.modules.ui.script`) over the `bluelava.ui` capability.
    ui,
    /// Driving the scene representations of entities (animations, lights), served by the Scene
    /// module's script functions (`bluelava.modules.scene.script`) over the `bluelava.scene` capability.
    scene,
    /// Reading and writing the parameters of the shader programs entities hold and of compute
    /// workloads, served by the Shader module's script functions (`bluelava.modules.shader.script`)
    /// over the `bluelava.shader` and `bluelava.compute` capabilities.
    shader,
    physics,
    audio,
    compute,
    core,
    /// Input action queries, contexts, bindings, and device discovery, served by the Input
    /// module's script functions (`bluelava.modules.input.script`) over the `bluelava.input` capability.
    input,
    /// Authorized persistence scope discovery, game/script data access, and save/restore requests.
    persistence,
    /// Authorized content package discovery, status queries, and expansion/mod activation requests.
    packages,
    video,
    cutscene,
    /// Authorized game session management (new game, continue, load/save, pause/resume, menu, exit).
    session,
    settings,
    network,
}

/// Binding namespace of every Blue Lava script function. Sulfur qualifies a binding as
/// `space.name`; that qualified name is what execution policy grants refer to.
enum scriptBindingSpace = "bluelava";

/// Extra directories, separated by `:`, that hold Sulfur sandbox workers during development.
enum scriptWorkerPathEnvironment = "BLUELAVA_SCRIPT_WORKER_PATH";

enum scriptingLanguageSettingPrefix = "scripting.language.";
enum scriptingApiSettingPrefix = "scripting.api.";
enum scriptingProfileSetting = "scripting.permissions.profile";
enum scriptingModeSetting = "scripting.permissions.mode";

/// Sulfur execution mode selection; `profile` keeps the mode of the selected Sulfur profile.
enum ScriptExecutionModeSelection
{
    profile,
    trusted,
    restricted,
    sandboxed,
}

struct ScriptSandboxLimits
{
    ulong memoryBytes;
    ulong startupCpuNanoseconds;
    ulong startupWallNanoseconds;
    ulong cpuBurstNanoseconds;
}

/// Limits for a Java worker when the game sets none. The Java virtual machine reserves more address space than Sulfur's
/// default allows, so it cannot start under that default. Sulfur's adapter still caps the Java heap at 128 MiB.
enum ScriptSandboxLimits javaSandboxLimits = {
    memoryBytes: 1_610_612_736, startupCpuNanoseconds: 2_000_000_000, startupWallNanoseconds: 4_000_000_000,
    cpuBurstNanoseconds: 2_000_000_000
};

private enum scriptingSandboxSettingPrefix = "scripting.sandbox.";

/// Optional game-controlled limit on the instructions one WebAssembly call may execute. Sulfur owns
/// the default, which applies when the game does not set it, and enforces the limit.
enum scriptingWebAssemblyInstructionLimitSetting = "scripting.webassembly.instructionLimit";

/// Language enable flags and Sulfur execution-policy inputs for one engine context.
struct ScriptingConfig
{
    bool[ScriptLanguage.max + 1] languages;
    bool[ScriptApiSurface.max + 1] surfaces;
    sulfur_execution_profile profile = SULFUR_EXECUTION_ENGINE;
    ScriptExecutionModeSelection mode = ScriptExecutionModeSelection.profile;
    size_t resourceGrantCount;
    ScriptSandboxLimits sandboxLimits;
    string[] grantedNamedSurfaces;
    package string approvedArtifact;

    bool languageEnabled(ScriptLanguage language) const
    {
        return languages[language];
    }

    bool surfaceEnabled(ScriptApiSurface surface, string namedSurface = null) const
    {
        import std.algorithm.searching : canFind;
        return namedSurface.length != 0 ? grantedNamedSurfaces.canFind(namedSurface) : surfaces[surface];
    }
}

/// The typed parameters and result of an engine function. Sulfur marshals typed functions for
/// every language, WebAssembly included.
struct ScriptSignature
{
    sulfur_embed_value_kind[] parameters;
    sulfur_embed_value_kind result = SULFUR_EMBED_NULL;
    size_t optionalCount;
}

/// One language-neutral engine function registered through Sulfur's native binding
/// infrastructure. `signature` is null for a function whose arguments or results are dynamic
/// values, such as maps; it is available only to languages that take dynamic bindings.
struct ScriptFunction
{
    ScriptApiSurface surface;
    string name;
    ScriptSignature* signature;
    sulfur_embed_native_function call;
    void* user;
    ScriptSignature* portableSignature;
    string namedSurface;
    ScriptApiSurface[] additionalSurfaces;
}

struct ScriptEvent
{
    ScriptApiSurface surface;
    string name;
    const(sulfur_event_type)* type;
    sulfur_embed_event_convert_function convert;
    string namedSurface;
}

struct ScriptBindings
{
    ScriptFunction[] functions;
    ScriptEvent[] events;
    void delegate() cleanup;
}

interface ScriptBindingProvider
{
    ScriptBindings scriptBindings(const ScriptingConfig config);
}

struct ScriptEntryPoints
{
    string initialize;
    string activate;
    string update;
    string pause;
    string resume;
    string deactivate;
    string destroy;
}

struct ScriptSystemDefinition
{
    SystemDescriptor descriptor;
    string entryPoint;
}

struct ScriptDefinition
{
    string identifier;
    string resource;
    string language;
    bool compiled;
    ScriptEntryPoints entryPoints;
    ConfigurationEntry[] configuration;
    ScriptApiSurface[] requiredSurfaces;
    string[] requiredNamedSurfaces;
    string[] resources;
    ScriptSystemDefinition[] systems;
    /// Public game callbacks that authored content may invoke by name.
    string[] handlers;
    /// Runs the `update` entry point away from the engine's thread, so a long one never holds up a frame.
    /// A new update starts once the last has returned and receives the time since that one started. The
    /// update's engine calls are carried out between frames' systems, so those of a long update can be
    /// spread over several frames; other entry points, events, timers and handlers wait until it returns.
    bool backgroundUpdate;
}

interface ScriptDefinitionProvider
{
    bool loadScriptDefinition(string identifier, out ScriptDefinition definition, out string error);
}

bool validateScriptDefinition(const ref ScriptDefinition definition, out string error)
{
    import bluelava.core.resource : validResourceReference;
    import bluelava.core.types : validIdentifier;
    import std.algorithm.searching : canFind;
    import std.ascii : isAlphaNum;

    if (!validIdentifier(definition.identifier) || definition.identifier.canFind('\0') ||
        definition.language.length == 0 ||
        !validResourceReference(definition.resource))
    {
        error = "a script identifier, adapter name and resource reference are required";
        return false;
    }
    foreach (char character; definition.language)
    {
        if (!isAlphaNum(character) && character != '-' && character != '_')
        {
            error = "invalid Sulfur adapter name '" ~ definition.language ~ "'";
            return false;
        }
    }
    foreach (resource; definition.resources)
    {
        if (!validResourceReference(resource))
        {
            error = "invalid resource permission '" ~ resource ~ "'";
            return false;
        }
    }
    foreach (ref entry; definition.configuration)
    {
        if (!validIdentifier(entry.identifier) || entry.identifier.canFind('\0') ||
            entry.value.kind == PropertyValueKind.unsupported)
        {
            error = "invalid script configuration entry '" ~ entry.identifier ~ "'";
            return false;
        }
    }
    foreach (surface; definition.requiredSurfaces)
    {
        if (surface > ScriptApiSurface.max)
        {
            error = "invalid required script API surface";
            return false;
        }
    }
    foreach (surface; definition.requiredNamedSurfaces)
    {
        if (surface.length == 0)
        {
            error = "empty required script API surface";
            return false;
        }
        foreach (char character; surface)
        {
            if (!isAlphaNum(character) && character != '.' && character != '-' && character != '_')
            {
                error = "invalid required script API surface '" ~ surface ~ "'";
                return false;
            }
        }
    }
    if (definition.backgroundUpdate && definition.entryPoints.update.length == 0)
    {
        error = "backgroundUpdate requires an update entry point";
        return false;
    }
    bool[string] systemIdentifiers;
    foreach (ref system; definition.systems)
    {
        if (definition.backgroundUpdate && system.descriptor.executionMode != SystemExecutionMode.parallel)
        {
            error = "system '" ~ system.descriptor.identifier ~
                "' must be parallel, because its script has background updates";
            return false;
        }
        if (system.entryPoint.length == 0 || system.entryPoint.canFind('\0') ||
            system.descriptor.owningModule.length != 0 || system.descriptor.identifier in systemIdentifiers ||
            validateSystemDescriptor(system.descriptor) != SystemStatus.success)
        {
            error = "invalid gameplay system '" ~ system.descriptor.identifier ~ "'";
            return false;
        }
        systemIdentifiers[system.descriptor.identifier] = true;
    }
    bool[string] declared;
    foreach (handler; definition.handlers)
    {
        if (!validIdentifier(handler) || handler.canFind('\0') || handler in declared)
        {
            error = "Invalid or duplicate game handler '" ~ handler ~ "'.";
            return false;
        }
        declared[handler] = true;
    }
    foreach (member; __traits(allMembers, ScriptEntryPoints))
    {
        if (__traits(getMember, definition.entryPoints, member).canFind('\0'))
        {
            error = "invalid script entry point '" ~ member ~ "'";
            return false;
        }
    }
    return true;
}

/// Sulfur execution policy with the grant storage it borrows.
struct ScriptExecutionPolicy
{
    sulfur_execution_policy policy;
    private sulfur_execution_grant[] grants;

    /// Grants one more function of the binding space, which a development host adds beside the script's own.
    package void grantBinding(string name)
    {
        import std.string : fromStringz, toStringz;
        bool importable;
        foreach (ref grant; grants)
        {
            if (grant.access == SULFUR_EXECUTION_MODULE && grant.name !is null &&
                grant.name.fromStringz == scriptBindingSpace)
                importable = true;
        }
        sulfur_execution_grant added;
        added.access = SULFUR_EXECUTION_BINDING;
        added.name = qualifiedScriptBindingName(name).toStringz;
        grants ~= added;
        if (!importable)
        {
            sulfur_execution_grant module_;
            module_.access = SULFUR_EXECUTION_MODULE;
            module_.name = scriptBindingSpace;
            grants ~= module_;
        }
        policy.grants = grants.ptr;
        policy.grant_count = grants.length;
    }
}

/// Returns the Sulfur-qualified binding name used for policy grants.
string qualifiedScriptBindingName(string functionName)
{
    return scriptBindingSpace ~ "." ~ functionName;
}

private immutable string[] executionProfileNames = ["x3d", "game_mod", "engine", "scientific"];

/// Registers the scripting settings as engine defaults. Game manifests may set them;
/// no other scope may override them unless the manifest's own policy allows it.
ManifestStatus registerScriptingSettings(ConfigurationManager configuration)
{
    if (configuration is null)
    {
        return ManifestStatus.invalidSettingPolicy;
    }
    ScriptingConfig defaults;
    foreach (language; __traits(allMembers, ScriptLanguage))
    {
        ManifestStatus status = configuration.registerEngineDefault(booleanSetting(
            scriptingLanguageSettingPrefix ~ language,
            defaults.languageEnabled(__traits(getMember, ScriptLanguage, language))));
        if (status != ManifestStatus.success)
        {
            return status;
        }
    }
    foreach (surface; __traits(allMembers, ScriptApiSurface))
    {
        ManifestStatus status = configuration.registerEngineDefault(booleanSetting(
            scriptingApiSettingPrefix ~ surface,
            defaults.surfaceEnabled(__traits(getMember, ScriptApiSurface, surface))));
        if (status != ManifestStatus.success)
        {
            return status;
        }
    }
    foreach (member; __traits(allMembers, ScriptSandboxLimits))
    {
        ConfigurationSettingPolicy policy;
        policy.identifier = scriptingSandboxSettingPrefix ~ member;
        policy.displayName = policy.identifier;
        policy.valueKind = PropertyValueKind.unsignedInteger;
        policy.defaultValue.kind = PropertyValueKind.unsignedInteger;
        ManifestStatus registered = configuration.registerEngineDefault(policy);
        if (registered != ManifestStatus.success)
        {
            return registered;
        }
    }
    ConfigurationSettingPolicy instructionLimit;
    instructionLimit.identifier = scriptingWebAssemblyInstructionLimitSetting;
    instructionLimit.displayName = instructionLimit.identifier;
    instructionLimit.description = "Most instructions one WebAssembly call may execute. " ~
        "Sulfur's default applies when the game sets no value.";
    instructionLimit.valueKind = PropertyValueKind.unsignedInteger;
    instructionLimit.hasDefault = false;
    instructionLimit.hasMinimum = true;
    instructionLimit.minimum = 1;
    instructionLimit.hasMaximum = true;
    instructionLimit.maximum = int.max;
    ManifestStatus limited = configuration.registerGameControlledSetting(instructionLimit);
    if (limited != ManifestStatus.success)
    {
        return limited;
    }
    ManifestStatus status = configuration.registerEngineDefault(stringSetting(
        scriptingProfileSetting, executionProfileNames[defaults.profile]));
    if (status != ManifestStatus.success)
    {
        return status;
    }
    return configuration.registerEngineDefault(stringSetting(
        scriptingModeSetting, to!string(defaults.mode)));
}

/// Resolves the scripting settings through the configuration precedence rules.
ManifestStatus resolveScriptingConfig(const ConfigurationManager configuration,
    out ScriptingConfig config)
{
    config = ScriptingConfig.init;
    if (configuration is null)
    {
        return ManifestStatus.unknownSetting;
    }
    foreach (language; __traits(allMembers, ScriptLanguage))
    {
        PropertyValue value;
        if (!configuration.get(scriptingLanguageSettingPrefix ~ language, value))
        {
            return ManifestStatus.unknownSetting;
        }
        if (value.kind != PropertyValueKind.boolean)
        {
            return ManifestStatus.invalidSettingValue;
        }
        config.languages[__traits(getMember, ScriptLanguage, language)] = value.booleanValue;
    }
    foreach (surface; __traits(allMembers, ScriptApiSurface))
    {
        PropertyValue value;
        if (!configuration.get(scriptingApiSettingPrefix ~ surface, value))
        {
            return ManifestStatus.unknownSetting;
        }
        if (value.kind != PropertyValueKind.boolean)
        {
            return ManifestStatus.invalidSettingValue;
        }
        config.surfaces[__traits(getMember, ScriptApiSurface, surface)] = value.booleanValue;
    }

    foreach (member; __traits(allMembers, ScriptSandboxLimits))
    {
        PropertyValue value;
        if (!configuration.get(scriptingSandboxSettingPrefix ~ member, value))
        {
            return ManifestStatus.unknownSetting;
        }
        if (value.kind != PropertyValueKind.unsignedInteger)
        {
            return ManifestStatus.invalidSettingValue;
        }
        __traits(getMember, config.sandboxLimits, member) = value.unsignedValue;
    }

    PropertyValue profileValue;
    if (!configuration.get(scriptingProfileSetting, profileValue))
    {
        return ManifestStatus.unknownSetting;
    }
    bool profileFound;
    foreach (index, name; executionProfileNames)
    {
        if (profileValue.kind == PropertyValueKind.string && profileValue.stringValue == name)
        {
            config.profile = cast(sulfur_execution_profile) index;
            profileFound = true;
        }
    }
    if (!profileFound)
    {
        return ManifestStatus.invalidSettingValue;
    }

    PropertyValue modeValue;
    if (!configuration.get(scriptingModeSetting, modeValue))
    {
        return ManifestStatus.unknownSetting;
    }
    bool modeFound;
    foreach (mode; __traits(allMembers, ScriptExecutionModeSelection))
    {
        if (modeValue.kind == PropertyValueKind.string && modeValue.stringValue == mode)
        {
            config.mode = __traits(getMember, ScriptExecutionModeSelection, mode);
            modeFound = true;
        }
    }
    return modeFound ? ManifestStatus.success : ManifestStatus.invalidSettingValue;
}

/// Builds the Sulfur execution policy for script contexts: Sulfur's default policy for the
/// configured profile, the configured mode, and one `SULFUR_EXECUTION_BINDING` grant per
/// function of every enabled API surface. Sulfur enforces the grants when bindings register.
/// `language` selects the default limits of a sandboxed worker.
sulfur_status buildScriptExecutionPolicy(const ScriptingConfig config,
    const ScriptFunction[] functions, out ScriptExecutionPolicy result,
    sulfur_execution_lifetime lifetime = SULFUR_EXECUTION_FINITE, string language = null)
{
    sulfur_status status = sulfur_execution_policy_default_with_lifetime(config.profile, lifetime, &result.policy);
    if (status != SULFUR_STATUS_SUCCESS)
    {
        return status;
    }
    final switch (config.mode)
    {
    case ScriptExecutionModeSelection.profile:
        break;
    case ScriptExecutionModeSelection.trusted:
        result.policy.mode = SULFUR_EXECUTION_TRUSTED;
        break;
    case ScriptExecutionModeSelection.restricted:
        result.policy.mode = SULFUR_EXECUTION_RESTRICTED;
        result.policy.unrestricted_module_imports = false;
        break;
    case ScriptExecutionModeSelection.sandboxed:
        result.policy.mode = SULFUR_EXECUTION_SANDBOXED;
        result.policy.unrestricted_module_imports = false;
        break;
    }

    if (result.policy.mode == SULFUR_EXECUTION_SANDBOXED &&
        result.policy.lifetime == SULFUR_EXECUTION_PERSISTENT)
    {
        ScriptSandboxLimits limits = config.sandboxLimits;
        if (language == "java")
        {
            static foreach (member; __traits(allMembers, ScriptSandboxLimits))
            {
                if (__traits(getMember, limits, member) == 0)
                {
                    __traits(getMember, limits, member) = __traits(getMember, javaSandboxLimits, member);
                }
            }
        }
        if (limits.memoryBytes > size_t.max)
        {
            return SULFUR_STATUS_INVALID_RANGE;
        }
        if (limits.memoryBytes != 0)
        {
            result.policy.limits.memory_bytes = cast(size_t) limits.memoryBytes;
        }
        if (limits.startupCpuNanoseconds != 0)
        {
            result.policy.session.startup_cpu_ns = limits.startupCpuNanoseconds;
        }
        if (limits.startupWallNanoseconds != 0)
        {
            result.policy.session.startup_wall_ns = limits.startupWallNanoseconds;
        }
        if (limits.cpuBurstNanoseconds != 0)
        {
            result.policy.session.cpu_ns.burst = limits.cpuBurstNanoseconds;
        }
    }

    if (result.policy.grant_count != 0)
    {
        result.grants = result.policy.grants[0 .. result.policy.grant_count].dup;
    }
    foreach (ref const function_; functions)
    {
        if (!config.surfaceEnabled(function_.surface, function_.namedSurface))
        {
            continue;
        }
        bool granted = true;
        foreach (required; function_.additionalSurfaces)
        {
            if (!config.surfaceEnabled(required))
            {
                granted = false;
                break;
            }
        }
        if (granted)
        {
            sulfur_execution_grant grant;
            grant.access = SULFUR_EXECUTION_BINDING;
            grant.name = qualifiedScriptBindingName(function_.name).toStringz;
            result.grants ~= grant;
        }
    }
    // Scripts import the granted functions from the binding space's module, which restricted
    // policies otherwise deny.
    if (result.grants.length > result.policy.grant_count)
    {
        sulfur_execution_grant module_;
        module_.access = SULFUR_EXECUTION_MODULE;
        module_.name = scriptBindingSpace;
        result.grants ~= module_;
    }
    foreach (index; 0 .. config.resourceGrantCount)
    {
        sulfur_execution_grant grant;
        grant.access = SULFUR_EXECUTION_RESOURCE;
        grant.identity = index + 1;
        result.grants ~= grant;
    }
    if (config.approvedArtifact.length != 0)
    {
        sulfur_execution_grant grant;
        grant.access = SULFUR_EXECUTION_MODULE;
        grant.name = config.approvedArtifact.toStringz;
        result.grants ~= grant;
    }
    result.policy.grants = result.grants.ptr;
    result.policy.grant_count = result.grants.length;
    return sulfur_execution_policy_validate(&result.policy);
}

/// Returns the functions Sulfur's execution policy allows to be bound.
ScriptFunction[] permittedScriptFunctions(ref ScriptExecutionPolicy policy,
    ScriptFunction[] functions)
{
    ScriptFunction[] permitted;
    foreach (function_; functions)
    {
        if (sulfur_execution_policy_allows(&policy.policy, SULFUR_EXECUTION_BINDING,
            qualifiedScriptBindingName(function_.name).toStringz, 0))
        {
            permitted ~= function_;
        }
    }
    return permitted;
}

/// Arguments, result and diagnostic of one script call into the engine.
struct ScriptCall
{
    const(sulfur_embed_value)[] arguments;
    sulfur_embed_value* result;
    sulfur_embed_diagnostic* diagnostic;
    string functionName;

    bool expectArguments(size_t count)
    {
        if (arguments.length == count)
        {
            return true;
        }
        fail(SULFUR_EMBED_ERROR_CONVERSION, "expects " ~ to!string(count) ~ " arguments");
        return false;
    }

    bool integer(size_t index, out long value)
    {
        const(sulfur_embed_value)* argument = &arguments[index];
        switch (argument.kind)
        {
        case SULFUR_EMBED_I64:
            value = argument.as.i64;
            return true;
        case SULFUR_EMBED_U64:
            if (argument.as.u64 <= long.max)
            {
                value = cast(long) argument.as.u64;
                return true;
            }
            break;
        case SULFUR_EMBED_F64:
            double real_ = argument.as.f64;
            if (real_ >= -0x1p63 && real_ < 0x1p63 && cast(double) cast(long) real_ == real_)
            {
                value = cast(long) real_;
                return true;
            }
            break;
        default:
            break;
        }
        fail(SULFUR_EMBED_ERROR_CONVERSION, "argument " ~ to!string(index) ~ " must be an integer");
        return false;
    }

    bool identifier(size_t index, out ulong value)
    {
        long signed;
        if (!integer(index, signed))
        {
            return false;
        }
        if (signed <= 0)
        {
            fail(SULFUR_EMBED_ERROR_CONVERSION, "argument " ~ to!string(index) ~ " must be a positive identifier");
            return false;
        }
        value = cast(ulong) signed;
        return true;
    }

    bool floating(size_t index, out double value)
    {
        const(sulfur_embed_value)* argument = &arguments[index];
        switch (argument.kind)
        {
        case SULFUR_EMBED_F64:
            value = argument.as.f64;
            return true;
        case SULFUR_EMBED_I64:
            value = cast(double) argument.as.i64;
            return true;
        case SULFUR_EMBED_U64:
            value = cast(double) argument.as.u64;
            return true;
        default:
            fail(SULFUR_EMBED_ERROR_CONVERSION, "argument " ~ to!string(index) ~ " must be a number");
            return false;
        }
    }

    bool text(size_t index, out string value)
    {
        const(sulfur_embed_value)* argument = &arguments[index];
        if (argument.kind != SULFUR_EMBED_STRING ||
            (argument.as.string.data is null && argument.as.string.size != 0))
        {
            fail(SULFUR_EMBED_ERROR_CONVERSION, "argument " ~ to!string(index) ~ " must be a string");
            return false;
        }
        value = argument.as.string.size == 0
            ? "" : argument.as.string.data[0 .. argument.as.string.size].idup;
        return true;
    }

    sulfur_status returnInteger(long value)
    {
        if (result !is null)
        {
            *result = sulfur_embed_value.init;
            result.kind = SULFUR_EMBED_I64;
            result.as.i64 = value;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status returnFloat(double value)
    {
        if (result !is null)
        {
            *result = sulfur_embed_value.init;
            result.kind = SULFUR_EMBED_F64;
            result.as.f64 = value;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status returnNothing()
    {
        if (result !is null)
        {
            *result = sulfur_embed_value.init;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status fail(sulfur_embed_error_kind kind, string message,
        sulfur_status status = SULFUR_STATUS_INVALID_ARGUMENT)
    {
        if (diagnostic !is null)
        {
            diagnostic.kind = kind;
            string full = functionName ~ ": " ~ message;
            size_t length = full.length < diagnostic.message.length - 1
                ? full.length : diagnostic.message.length - 1;
            diagnostic.message[0 .. length] = full[0 .. length];
            diagnostic.message[length] = '\0';
        }
        return status;
    }

    sulfur_status failRuntime(string message)
    {
        return fail(SULFUR_EMBED_ERROR_RUNTIME, message, SULFUR_STATUS_INVALID_ARGUMENT);
    }
}

/// Adapts a `ScriptCall` handler on `Owner` to Sulfur's native function ABI. D exceptions
/// never cross into the script runtime.
extern(C) sulfur_status scriptCallTrampoline(Owner, string method, string functionName)(
    sulfur_embed_context* context, void* object, const(sulfur_embed_value)* arguments,
    size_t count, sulfur_embed_value* result, sulfur_embed_diagnostic* diagnostic, void* user) nothrow
{
    ScriptCall call;
    call.functionName = functionName;
    call.result = result;
    call.diagnostic = diagnostic;
    if (user is null || (arguments is null && count != 0))
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        call.arguments = arguments is null ? null : arguments[0 .. count];
        Owner owner = cast(Owner) user;
        return mixin("owner." ~ method ~ "(call)");
    }
    catch (Exception exception)
    {
        try
        {
            return call.failRuntime(exception.msg);
        }
        catch (Exception)
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
    }
}

/// Text result of the last string-returning call on this thread. Module variables are
/// thread-local, so script contexts running on different workers never share it.
private string textResult;

/// Language-neutral domain, entity and component API exposed to scripts of one engine
/// context. Register its functions through Sulfur's Embed bindings; the object must outlive
/// every script context it is bound to.
final class ScriptApi
{
    private EngineContext engine;
    private bool accessDeclared;
    private ulong parallelDomain;
    private string[] readableComponents;
    private string[] writableComponents;
    private typeof(&sulfur_embed_value_retain) retainValue;
    private typeof(&sulfur_embed_buffer_contiguous) contiguousBufferSize;
    private size_t scriptValueDepth;
    private ulong scriptValueRevision = ulong.max;

    /// Deepest nesting of a value passed to or from scripts: the scripting serialization budget.
    private size_t valueDepth()
    {
        import bluelava.core.serialization : resolveSerializationBudgets, SerializationWorkload;
        if (engine is null || engine.isDestroyed())
        {
            return SULFUR_EMBED_PORTABLE_MAX_DEPTH;
        }
        if (engine.configuration().revision() != scriptValueRevision)
        {
            scriptValueRevision = engine.configuration().revision();
            scriptValueDepth = resolveSerializationBudgets(engine.configuration())
                .local(SerializationWorkload.scripting).maxDepth;
        }
        return scriptValueDepth;
    }

    package void enableStructuredValues(typeof(retainValue) retain, typeof(contiguousBufferSize) bufferSize)
    {
        retainValue = retain;
        contiguousBufferSize = bufferSize;
    }

    this(EngineContext engineContext)
    {
        engine = engineContext;
    }

    /// API for the context of one parallel script system. Component functions accept only the
    /// declared types: reads need a read or write declaration, attach, remove and set need a
    /// write declaration. Domain pause, resume and time scale are refused.
    this(EngineContext engineContext, const string[] readComponents, const string[] writeComponents,
        ulong owningDomain = 0)
    {
        engine = engineContext;
        accessDeclared = true;
        parallelDomain = owningDomain;
        readableComponents = readComponents.dup;
        writableComponents = writeComponents.dup;
    }

    /// Domain, entity and component functions with this object as their binding user.
    ScriptFunction[] functions()
    {
        void* self = cast(void*) this;
        ScriptFunction[] functions = [
            ScriptFunction(ScriptApiSurface.domain, "domain_count", new ScriptSignature([], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "domainCount", "domain_count"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_at",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "domainAt", "domain_at"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_find",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "domainFind", "domain_find"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_identifier",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptApi, "domainIdentifier", "domain_identifier"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_state",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "domainState", "domain_state"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_simulation_time",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "domainSimulationTime", "domain_simulation_time"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_set_time_scale",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptApi, "domainSetTimeScale", "domain_set_time_scale"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_pause", new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptApi, "domainPause", "domain_pause"), self),
            ScriptFunction(ScriptApiSurface.domain, "domain_resume", new ScriptSignature([SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptApi, "domainResume", "domain_resume"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_create",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "entityCreate", "entity_create"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_destroy",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptApi, "entityDestroy", "entity_destroy"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_exists",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "entityExists", "entity_exists"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_activate",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptApi, "entityActivate", "entity_activate"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_deactivate",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptApi, "entityDeactivate", "entity_deactivate"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_count",
                new ScriptSignature([SULFUR_EMBED_I64], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "entityCount", "entity_count"), self),
            ScriptFunction(ScriptApiSurface.entity, "entity_name",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptApi, "entityName", "entity_name"), self),
            ScriptFunction(ScriptApiSurface.component, "component_attach",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptApi, "componentAttach", "component_attach"), self),
            ScriptFunction(ScriptApiSurface.component, "component_remove",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptApi, "componentRemove", "component_remove"), self),
            ScriptFunction(ScriptApiSurface.component, "component_has",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "componentHas", "component_has"), self),
            ScriptFunction(ScriptApiSurface.component, "component_get_integer",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING], SULFUR_EMBED_I64),
                &scriptCallTrampoline!(ScriptApi, "componentGetInteger", "component_get_integer"), self),
            ScriptFunction(ScriptApiSurface.component, "component_get_number",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING], SULFUR_EMBED_F64),
                &scriptCallTrampoline!(ScriptApi, "componentGetNumber", "component_get_number"), self),
            ScriptFunction(ScriptApiSurface.component, "component_get_text",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING], SULFUR_EMBED_STRING),
                &scriptCallTrampoline!(ScriptApi, "componentGetText", "component_get_text"), self),
            ScriptFunction(ScriptApiSurface.component, "component_set_integer",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_I64]),
                &scriptCallTrampoline!(ScriptApi, "componentSet", "component_set_integer"), self),
            ScriptFunction(ScriptApiSurface.component, "component_set_number",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_F64]),
                &scriptCallTrampoline!(ScriptApi, "componentSet", "component_set_number"), self),
            ScriptFunction(ScriptApiSurface.component, "component_set_text",
                new ScriptSignature([SULFUR_EMBED_I64, SULFUR_EMBED_I64, SULFUR_EMBED_STRING,
                    SULFUR_EMBED_STRING, SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptApi, "componentSet", "component_set_text"), self),
            ScriptFunction(ScriptApiSurface.component, "component_get", null,
                &scriptCallTrampoline!(ScriptApi, "componentGet", "component_get"), self),
            ScriptFunction(ScriptApiSurface.component, "component_set", null,
                &scriptCallTrampoline!(ScriptApi, "componentSet", "component_set"), self),
        ];
        static foreach (index, name; ["array", "map", "bytes"])
        {{
            enum embedKind = [SULFUR_EMBED_ARRAY, SULFUR_EMBED_MAP, SULFUR_EMBED_BYTES][index];
            enum getName = "component_get_" ~ name;
            enum setName = "component_set_" ~ name;
            sulfur_embed_value_kind[] address = [SULFUR_EMBED_I64, SULFUR_EMBED_I64,
                SULFUR_EMBED_STRING, SULFUR_EMBED_STRING];
            functions ~= ScriptFunction(ScriptApiSurface.component, getName, new ScriptSignature(address, embedKind),
                &scriptCallTrampoline!(ScriptApi, "componentGet_" ~ name, getName), self);
            functions ~= ScriptFunction(ScriptApiSurface.component, setName, new ScriptSignature(address ~ embedKind),
                &scriptCallTrampoline!(ScriptApi, "componentSet", setName), self);
        }}
        return functions;
    }

    package ScriptFunction[] settingsFunctions()
    {
        void* self = cast(void*) this;
        ScriptFunction[] functions = [
            ScriptFunction(ScriptApiSurface.settings, "settings_list",
                new ScriptSignature([], SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptApi, "settingsList", "settings_list"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_get",
                new ScriptSignature([SULFUR_EMBED_STRING], SULFUR_EMBED_MAP),
                &scriptCallTrampoline!(ScriptApi, "settingsGet", "settings_get"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_set", null,
                &scriptCallTrampoline!(ScriptApi, "settingsSet", "settings_set"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_stage", null,
                &scriptCallTrampoline!(ScriptApi, "settingsStage", "settings_stage"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_apply", new ScriptSignature(),
                &scriptCallTrampoline!(ScriptApi, "settingsApply", "settings_apply"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_cancel", new ScriptSignature(),
                &scriptCallTrampoline!(ScriptApi, "settingsCancel", "settings_cancel"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_restore",
                new ScriptSignature([SULFUR_EMBED_STRING]),
                &scriptCallTrampoline!(ScriptApi, "settingsRestore", "settings_restore"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_presets",
                new ScriptSignature([], SULFUR_EMBED_ARRAY),
                &scriptCallTrampoline!(ScriptApi, "settingsPresets", "settings_presets"), self),
            ScriptFunction(ScriptApiSurface.settings, "settings_preset",
                new ScriptSignature([SULFUR_EMBED_STRING, SULFUR_EMBED_I64], SULFUR_EMBED_NULL, 1),
                &scriptCallTrampoline!(ScriptApi, "settingsPreset", "settings_preset"), self),
        ];
        static foreach (index, name; ["boolean", "integer", "number", "text"])
        {{
            enum embedKind = [SULFUR_EMBED_BOOL, SULFUR_EMBED_I64, SULFUR_EMBED_F64, SULFUR_EMBED_STRING][index];
            enum setName = "settings_set_" ~ name;
            enum stageName = "settings_stage_" ~ name;
            functions ~= ScriptFunction(ScriptApiSurface.settings, setName,
                new ScriptSignature([SULFUR_EMBED_STRING, embedKind]),
                &scriptCallTrampoline!(ScriptApi, "settingsSet", setName), self);
            functions ~= ScriptFunction(ScriptApiSurface.settings, stageName,
                new ScriptSignature([SULFUR_EMBED_STRING, embedKind]),
                &scriptCallTrampoline!(ScriptApi, "settingsStage", stageName), self);
        }}
        return functions;
    }

    sulfur_status settingsList(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue[] settings;
        foreach (id; engine.configuration().settingIdentifiers())
        {
            ConfigurationSettingPolicy policy;
            if (engine.configuration().lookupPolicy(id, policy) && !policy.confidential)
                settings ~= makeString(id);
        }
        PropertyValue result;
        result.kind = PropertyValueKind.array;
        result.arrayValue = settings.idup;
        return returnSettingValue(call, result);
    }

    sulfur_status settingsGet(ref ScriptCall call)
    {
        string id;
        if (!call.expectArguments(1) || !call.text(0, id))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto configuration = engine.configuration();
        ConfigurationSettingPolicy policy;
        SettingRuntimeState state;
        if (!configuration.lookupPolicy(id, policy) || policy.confidential ||
            !configuration.settingState(id, state))
            return call.failRuntime("setting is unavailable: " ~ id);
        auto fields = [
            PropertyMapEntry("category", makeString(policy.category)),
            PropertyMapEntry("displayName", makeString(policy.displayName)),
            PropertyMapEntry("description", makeString(policy.description)),
            PropertyMapEntry("requiresRestart", makeBool(state.requiresRestart)),
            PropertyMapEntry("requiresResourceRecreation", makeBool(state.requiresResourceRecreation)),
            PropertyMapEntry("pendingRestart", makeBool(state.pendingRestart)),
            PropertyMapEntry("pendingResourceRecreation", makeBool(state.pendingResourceRecreation)),
        ];
        if (state.requested.kind != PropertyValueKind.unsupported)
            fields ~= PropertyMapEntry("requested", state.requested);
        if (state.effective.kind != PropertyValueKind.unsupported)
            fields ~= PropertyMapEntry("effective", state.effective);
        if (policy.hasDefault)
            fields ~= PropertyMapEntry("default", policy.defaultValue);
        if (policy.hasMinimum)
            fields ~= PropertyMapEntry("minimum", makeFloat(policy.minimum));
        if (policy.hasMaximum)
            fields ~= PropertyMapEntry("maximum", makeFloat(policy.maximum));
        if (policy.allowedValues.length != 0)
        {
            PropertyValue values;
            values.kind = PropertyValueKind.array;
            PropertyValue[] allowed;
            foreach (allowedValue; policy.allowedValues)
                allowed ~= makeString(allowedValue);
            values.arrayValue = allowed.idup;
            fields ~= PropertyMapEntry("allowedValues", values);
        }
        if (state.hasPendingChange)
            fields ~= PropertyMapEntry("pending", state.pendingValue);
        PropertyValue result;
        result.kind = PropertyValueKind.map;
        result.mapValue = fields.idup;
        return returnSettingValue(call, result);
    }

    alias settingsSet = settingsWrite!false;
    alias settingsStage = settingsWrite!true;

    private sulfur_status settingsWrite(bool stage)(ref ScriptCall call)
    {
        string id;
        if (!call.expectArguments(2) || !call.text(0, id))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto configuration = engine.configuration();
        ConfigurationSettingPolicy policy;
        if (!configuration.lookupPolicy(id, policy) || policy.confidential)
            return call.failRuntime("setting is unavailable: " ~ id);
        PropertyValue value;
        value.kind = policy.valueKind;
        if (!propertyArgument(call, 1, value))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        auto environment = engine.modules().actualExecutionEnvironment();
        static if (stage)
        {
            auto status = configuration.stageUserPreference(id, value, environment);
            return status == ManifestStatus.success ? call.returnNothing() : call.failRuntime(to!string(status));
        }
        else
        {
            return settingsOutcome(call, configuration.setUserPreference(id, value, environment));
        }
    }

    sulfur_status settingsApply(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return settingsOutcome(call, engine.configuration().applyPendingChanges(
            engine.modules().actualExecutionEnvironment()));
    }

    sulfur_status settingsCancel(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        engine.configuration().cancelPendingChanges();
        return call.returnNothing();
    }

    sulfur_status settingsRestore(ref ScriptCall call)
    {
        string id;
        if (!call.expectArguments(1) || !call.text(0, id))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        import std.algorithm.searching : canFind;
        ConfigurationSettingPolicy policy;
        if (!engine.configuration().lookupPolicy(id, policy) || policy.confidential ||
            !policy.overridableScopes.canFind(ConfigurationScope.userPreferences))
            return call.failRuntime("setting cannot be restored by the user: " ~ id);
        return settingsOutcome(call, engine.configuration().restoreDefault(id));
    }

    sulfur_status settingsPresets(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        PropertyValue[] presets;
        foreach (ref preset; engine.configuration().presets())
        {
            PropertyValue item;
            item.kind = PropertyValueKind.map;
            item.mapValue = [
                PropertyMapEntry("identifier", makeString(preset.identifier)),
                PropertyMapEntry("displayName", makeString(preset.displayName)),
                PropertyMapEntry("category", makeString(preset.category)),
            ].idup;
            presets ~= item;
        }
        PropertyValue result;
        result.kind = PropertyValueKind.array;
        result.arrayValue = presets.idup;
        return returnSettingValue(call, result);
    }

    sulfur_status settingsPreset(ref ScriptCall call)
    {
        string id;
        long stage;
        if (call.arguments.length < 1 || call.arguments.length > 2 || !call.text(0, id) ||
            (call.arguments.length == 2 && !call.integer(1, stage)))
            return SULFUR_STATUS_INVALID_ARGUMENT;
        return settingsOutcome(call, engine.configuration().applyPreset(id,
            engine.modules().actualExecutionEnvironment(), stage != 0));
    }

    private sulfur_status returnSettingValue(ref ScriptCall call, ref PropertyValue value)
    {
        if (call.result is null)
            return SULFUR_STATUS_SUCCESS;
        sulfur_embed_value encoded;
        if (!propertyToEmbed(value, encoded, valueDepth()))
            return call.failRuntime("unsupported settings value");
        return retainValue(&encoded, call.result);
    }

    private static sulfur_status settingsOutcome(ref ScriptCall call, SettingsApplyResult result)
    {
        if (!result.ok())
            return call.failRuntime(to!string(result.status) ~ ": " ~ result.failedSetting);
        if (result.persistenceError.length != 0)
            return call.failRuntime(result.persistenceError);
        return call.returnNothing();
    }

    /// Resolves a script domain argument, a positive `Domain.id()`.
    bool domainArgument(ref ScriptCall call, size_t index, out Domain domain)
    {
        ulong domainId;
        if (!call.identifier(index, domainId))
        {
            return false;
        }
        if (parallelDomain != 0 && domainId != parallelDomain)
        {
            call.fail(SULFUR_EMBED_ERROR_POLICY, "parallel systems can only access their own domain");
            return false;
        }
        if (engine is null || engine.isDestroyed())
        {
            call.failRuntime("engine context destroyed");
            return false;
        }
        foreach (candidate; engine.domains().enumerate())
        {
            if (candidate.id() == domainId)
            {
                domain = candidate;
                return true;
            }
        }
        call.failRuntime("unknown domain " ~ to!string(domainId));
        return false;
    }

    private bool componentAccess(ref ScriptCall call, string typeIdentifier, bool write)
    {
        if (!accessDeclared)
        {
            return true;
        }
        foreach (declared; writableComponents)
        {
            if (declared == typeIdentifier)
            {
                return true;
            }
        }
        if (!write)
        {
            foreach (declared; readableComponents)
            {
                if (declared == typeIdentifier)
                {
                    return true;
                }
            }
        }
        call.fail(SULFUR_EMBED_ERROR_POLICY, typeIdentifier ~ " is not declared for " ~
            (write ? "writing" : "reading") ~ " by this system");
        return false;
    }

    private bool domainControlAllowed(ref ScriptCall call)
    {
        if (!accessDeclared)
        {
            return true;
        }
        call.fail(SULFUR_EMBED_ERROR_POLICY, "not available to parallel systems");
        return false;
    }

    private sulfur_status returnText(ref ScriptCall call, string value)
    {
        textResult = value;
        if (call.result !is null)
        {
            *call.result = sulfur_embed_value.init;
            call.result.kind = SULFUR_EMBED_STRING;
            call.result.as.string.data = textResult.ptr;
            call.result.as.string.size = textResult.length;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    private sulfur_status domainStatusResult(ref ScriptCall call, DomainStatus status)
    {
        return status == DomainStatus.success
            ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    private sulfur_status entityStatusResult(ref ScriptCall call, EntityStatus status)
    {
        return status == EntityStatus.success
            ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    private sulfur_status componentStatusResult(ref ScriptCall call, ComponentStatus status)
    {
        return status == ComponentStatus.success
            ? call.returnNothing() : call.failRuntime(to!string(status));
    }

    sulfur_status domainCount(ref ScriptCall call)
    {
        if (!call.expectArguments(0))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (engine is null || engine.isDestroyed())
        {
            return call.failRuntime("engine context destroyed");
        }
        return call.returnInteger(cast(long) engine.domains().count());
    }

    sulfur_status domainAt(ref ScriptCall call)
    {
        long index;
        if (!call.expectArguments(1) || !call.integer(0, index))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (engine is null || engine.isDestroyed())
        {
            return call.failRuntime("engine context destroyed");
        }
        Domain[] domains = engine.domains().enumerate();
        if (index < 0 || index >= domains.length)
        {
            return call.fail(SULFUR_EMBED_ERROR_CONVERSION, "domain index out of range",
                SULFUR_STATUS_INVALID_RANGE);
        }
        return call.returnInteger(cast(long) domains[cast(size_t) index].id());
    }

    sulfur_status domainFind(ref ScriptCall call)
    {
        string identifier;
        if (!call.expectArguments(1) || !call.text(0, identifier))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (engine is null || engine.isDestroyed())
        {
            return call.failRuntime("engine context destroyed");
        }
        Domain domain;
        if (!engine.domains().lookup(identifier, domain))
        {
            return call.failRuntime("unknown domain " ~ identifier);
        }
        return call.returnInteger(cast(long) domain.id());
    }

    sulfur_status domainIdentifier(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return returnText(call, domain.identifier());
    }

    sulfur_status domainState(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return call.returnInteger(cast(long) domain.state());
    }

    sulfur_status domainSimulationTime(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return call.returnInteger(cast(long) domain.elapsedSimulationNanoseconds());
    }

    sulfur_status domainSetTimeScale(ref ScriptCall call)
    {
        Domain domain;
        double scale;
        if (!call.expectArguments(2) || !domainArgument(call, 0, domain) || !call.floating(1, scale) ||
            !domainControlAllowed(call))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return domainStatusResult(call, domain.setTimeScale(scale));
    }

    sulfur_status domainPause(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain) || !domainControlAllowed(call))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return domainStatusResult(call, domain.pause());
    }

    sulfur_status domainResume(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain) || !domainControlAllowed(call))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return domainStatusResult(call, domain.resume());
    }

    sulfur_status entityCreate(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        Entity entity;
        EntityOperationOutcome outcome;
        EntityStatus status = domain.entities().create(EntityConfig.init, entity, outcome);
        if (status != EntityStatus.success)
        {
            return call.failRuntime(to!string(status));
        }
        return call.returnInteger(cast(long) outcome.reference.entityIdentifier);
    }

    sulfur_status entityDestroy(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        if (!call.expectArguments(2) || !domainArgument(call, 0, domain) || !call.identifier(1, entityId))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return entityStatusResult(call, domain.entities().destroy(entityId));
    }

    sulfur_status entityExists(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        if (!call.expectArguments(2) || !domainArgument(call, 0, domain) || !call.identifier(1, entityId))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        Entity entity;
        return call.returnInteger(domain.entities().lookup(entityId, entity) ? 1 : 0);
    }

    sulfur_status entityActivate(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        if (!call.expectArguments(2) || !domainArgument(call, 0, domain) || !call.identifier(1, entityId) ||
            !domainControlAllowed(call))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return entityStatusResult(call, domain.entities().activate(entityId));
    }

    sulfur_status entityDeactivate(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        if (!call.expectArguments(2) || !domainArgument(call, 0, domain) || !call.identifier(1, entityId) ||
            !domainControlAllowed(call))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return entityStatusResult(call, domain.entities().deactivate(entityId));
    }

    sulfur_status entityCount(ref ScriptCall call)
    {
        Domain domain;
        if (!call.expectArguments(1) || !domainArgument(call, 0, domain))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return call.returnInteger(cast(long) domain.entities().count());
    }

    sulfur_status entityName(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        if (!call.expectArguments(2) || !domainArgument(call, 0, domain) || !call.identifier(1, entityId))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        Entity entity;
        if (!domain.entities().lookup(entityId, entity))
        {
            return call.failRuntime(to!string(EntityStatus.entityNotFound));
        }
        return returnText(call, entity.name());
    }

    private bool componentArguments(ref ScriptCall call, size_t count, out Domain domain,
        out ulong entityId, out string typeIdentifier, bool write)
    {
        return call.expectArguments(count) && domainArgument(call, 0, domain) &&
            call.identifier(1, entityId) && call.text(2, typeIdentifier) &&
            componentAccess(call, typeIdentifier, write);
    }

    sulfur_status componentAttach(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        string typeIdentifier;
        if (!componentArguments(call, 3, domain, entityId, typeIdentifier, true))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return componentStatusResult(call, domain.components().attachRaw(entityId, typeIdentifier));
    }

    sulfur_status componentRemove(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        string typeIdentifier;
        if (!componentArguments(call, 3, domain, entityId, typeIdentifier, true))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return componentStatusResult(call, domain.components().remove(entityId, typeIdentifier));
    }

    sulfur_status componentHas(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        string typeIdentifier;
        if (!componentArguments(call, 3, domain, entityId, typeIdentifier, false))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return call.returnInteger(domain.components().has(entityId, typeIdentifier) ? 1 : 0);
    }

    sulfur_status componentGet(ref ScriptCall call)
    {
        return componentGetStructured!(PropertyValueKind.unsupported)(call);
    }

    alias componentGet_array = componentGetStructured!(PropertyValueKind.array);
    alias componentGet_map = componentGetStructured!(PropertyValueKind.map);
    alias componentGet_bytes = componentGetStructured!(PropertyValueKind.bytes);

    sulfur_status componentGetStructured(PropertyValueKind expected, bool scalarOnly = false)(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        string typeIdentifier;
        string propertyIdentifier;
        if (!componentArguments(call, 4, domain, entityId, typeIdentifier, false) ||
            !call.text(3, propertyIdentifier))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        PropertyValue value;
        ComponentStatus status = domain.components().getProperty(entityId,
            typeIdentifier, propertyIdentifier, value);
        if (status != ComponentStatus.success)
        {
            return call.failRuntime(to!string(status));
        }
        static if (expected != PropertyValueKind.unsupported)
            if (value.kind != expected)
                return call.failRuntime("property has a different value kind");
        static if (scalarOnly)
            if (value.kind == PropertyValueKind.array || value.kind == PropertyValueKind.map ||
                value.kind == PropertyValueKind.bytes)
                return call.failRuntime("expected a scalar component property");
        final switch (value.kind)
        {
        case PropertyValueKind.boolean:
            if (call.result !is null)
            {
                *call.result = sulfur_embed_value.init;
                call.result.kind = SULFUR_EMBED_BOOL;
                call.result.as.boolean = value.booleanValue;
            }
            return SULFUR_STATUS_SUCCESS;
        case PropertyValueKind.signedInteger:
            return call.returnInteger(value.signedValue);
        case PropertyValueKind.unsignedInteger:
            if (call.result !is null)
            {
                *call.result = sulfur_embed_value.init;
                call.result.kind = SULFUR_EMBED_U64;
                call.result.as.u64 = value.unsignedValue;
            }
            return SULFUR_STATUS_SUCCESS;
        case PropertyValueKind.floatingPoint:
            if (call.result !is null)
            {
                *call.result = sulfur_embed_value.init;
                call.result.kind = SULFUR_EMBED_F64;
                call.result.as.f64 = value.floatingValue;
            }
            return SULFUR_STATUS_SUCCESS;
        case PropertyValueKind.string:
        case PropertyValueKind.enumeration:
            return returnText(call, value.stringValue);
        case PropertyValueKind.array:
        case PropertyValueKind.map:
        case PropertyValueKind.bytes:
            if (call.result is null)
                return SULFUR_STATUS_SUCCESS;
            sulfur_embed_value structured;
            if (!propertyToEmbed(value, structured, valueDepth()))
                return call.failRuntime("unsupported nested component property value");
            return retainValue is null ? SULFUR_STATUS_UNSUPPORTED : retainValue(&structured, call.result);
        case PropertyValueKind.unsupported:
            return call.failRuntime("unsupported property kind");
        }
    }

    sulfur_status componentGetInteger(ref ScriptCall call)
    {
        sulfur_embed_value value;
        auto read = call;
        read.result = &value;
        sulfur_status status = componentGetStructured!(PropertyValueKind.unsupported, true)(read);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        if (value.kind == SULFUR_EMBED_BOOL)
        {
            return call.returnInteger(value.as.boolean ? 1 : 0);
        }
        long integer;
        read.arguments = (&value)[0 .. 1];
        if (!read.integer(0, integer))
        {
            return call.failRuntime("property is outside the signed integer range");
        }
        return call.returnInteger(integer);
    }

    sulfur_status componentGetNumber(ref ScriptCall call)
    {
        sulfur_embed_value value;
        auto read = call;
        read.result = &value;
        sulfur_status status = componentGetStructured!(PropertyValueKind.unsupported, true)(read);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            return status;
        }
        double number;
        read.arguments = (&value)[0 .. 1];
        if (!read.floating(0, number))
        {
            return call.failRuntime("property is not numeric");
        }
        if (call.result !is null)
        {
            *call.result = sulfur_embed_value.init;
            call.result.kind = SULFUR_EMBED_F64;
            call.result.as.f64 = number;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status componentGetText(ref ScriptCall call)
    {
        if (call.result is null)
        {
            return componentGetStructured!(PropertyValueKind.unsupported, true)(call);
        }
        sulfur_status status = componentGetStructured!(PropertyValueKind.unsupported, true)(call);
        if (status == SULFUR_STATUS_SUCCESS && call.result.kind != SULFUR_EMBED_STRING)
        {
            *call.result = sulfur_embed_value.init;
            return call.failRuntime("property is not text");
        }
        return status;
    }

    sulfur_status componentSet(ref ScriptCall call)
    {
        Domain domain;
        ulong entityId;
        string typeIdentifier;
        string propertyIdentifier;
        if (!componentArguments(call, 5, domain, entityId, typeIdentifier, true) ||
            !call.text(3, propertyIdentifier))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        TypeDescriptor descriptor;
        if (!engine.types().lookup(typeIdentifier, descriptor))
        {
            return call.failRuntime(to!string(ComponentStatus.typeNotRegistered));
        }
        PropertyValue value;
        bool propertyFound;
        foreach (property; descriptor.properties)
        {
            if (property.identifier == propertyIdentifier)
            {
                value.kind = property.valueKind;
                propertyFound = true;
            }
        }
        if (!propertyFound)
        {
            return call.failRuntime("unknown property " ~ propertyIdentifier);
        }
        if (!propertyArgument(call, 4, value))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        return componentStatusResult(call, domain.components().setProperty(entityId,
            typeIdentifier, propertyIdentifier, value));
    }

    private bool propertyArgument(ref ScriptCall call, size_t index, ref PropertyValue value)
    {
        final switch (value.kind)
        {
        case PropertyValueKind.boolean:
            if (call.arguments[index].kind == SULFUR_EMBED_BOOL)
            {
                value.booleanValue = call.arguments[index].as.boolean;
                return true;
            }
            long flag;
            if (!call.integer(index, flag))
            {
                return false;
            }
            value.booleanValue = flag != 0;
            return true;
        case PropertyValueKind.signedInteger:
            return call.integer(index, value.signedValue);
        case PropertyValueKind.unsignedInteger:
            if (call.arguments[index].kind == SULFUR_EMBED_U64)
            {
                value.unsignedValue = call.arguments[index].as.u64;
                return true;
            }
            long unsigned;
            if (!call.integer(index, unsigned) || unsigned < 0)
            {
                call.fail(SULFUR_EMBED_ERROR_CONVERSION, "property value must be a non-negative integer");
                return false;
            }
            value.unsignedValue = cast(ulong) unsigned;
            return true;
        case PropertyValueKind.floatingPoint:
            return call.floating(index, value.floatingValue);
        case PropertyValueKind.string:
        case PropertyValueKind.enumeration:
            return call.text(index, value.stringValue);
        case PropertyValueKind.array:
        case PropertyValueKind.map:
        case PropertyValueKind.bytes:
            PropertyValue decoded;
            if (!propertyFromEmbed(call.arguments[index], decoded, contiguousBufferSize, valueDepth()) || value.kind != decoded.kind)
            {
                call.fail(SULFUR_EMBED_ERROR_CONVERSION, "value does not match the structured property kind");
                return false;
            }
            value = decoded;
            return true;
        case PropertyValueKind.unsupported:
            call.failRuntime("unsupported property kind");
            return false;
        }
    }
}

/// Converts a property value to a Sulfur Embed value that borrows `source`'s storage.
package bool propertyToEmbed(ref const PropertyValue source, out sulfur_embed_value target,
    size_t maxDepth = SULFUR_EMBED_PORTABLE_MAX_DEPTH, size_t depth = 0)
{
    if (depth >= maxDepth)
        return false;
    final switch (source.kind)
    {
    case PropertyValueKind.boolean:
        target.kind = SULFUR_EMBED_BOOL;
        target.as.boolean = source.booleanValue;
        return true;
    case PropertyValueKind.signedInteger:
    case PropertyValueKind.enumeration:
        target.kind = SULFUR_EMBED_I64;
        target.as.i64 = source.signedValue;
        return true;
    case PropertyValueKind.unsignedInteger:
        target.kind = SULFUR_EMBED_U64;
        target.as.u64 = source.unsignedValue;
        return true;
    case PropertyValueKind.floatingPoint:
        target.kind = SULFUR_EMBED_F64;
        target.as.f64 = source.floatingValue;
        return true;
    case PropertyValueKind.string:
        target.kind = SULFUR_EMBED_STRING;
        target.as.string.data = source.stringValue.ptr;
        target.as.string.size = source.stringValue.length;
        return true;
    case PropertyValueKind.bytes:
        target.kind = SULFUR_EMBED_BYTES;
        target.as.bytes.data = source.bytesValue.ptr;
        target.as.bytes.size = source.bytesValue.length;
        return true;
    case PropertyValueKind.array:
        auto items = new sulfur_embed_value[source.arrayValue.length];
        foreach (index, ref item; source.arrayValue)
            if (!propertyToEmbed(item, items[index], maxDepth, depth + 1))
                return false;
        target.kind = SULFUR_EMBED_ARRAY;
        target.as.array.items = items.ptr;
        target.as.array.count = items.length;
        return true;
    case PropertyValueKind.map:
        auto pairs = new sulfur_embed_pair[source.mapValue.length];
        foreach (index, ref item; source.mapValue)
        {
            auto pair = &pairs[index];
            pair.key = item.key.ptr;
            pair.key_size = item.key.length;
            if (!propertyToEmbed(item.value, pair.value, maxDepth, depth + 1))
                return false;
        }
        target.kind = SULFUR_EMBED_MAP;
        target.as.map.items = pairs.ptr;
        target.as.map.count = pairs.length;
        return true;
    case PropertyValueKind.unsupported:
        return false;
    }
}

/// Converts a Sulfur Embed value to an owned property value.
package bool propertyFromEmbed(ref const sulfur_embed_value source, out PropertyValue target,
    typeof(&sulfur_embed_buffer_contiguous) contiguousBufferSize,
    size_t maxDepth = SULFUR_EMBED_PORTABLE_MAX_DEPTH, size_t depth = 0)
{
    if (depth >= maxDepth)
        return false;
    switch (source.kind)
    {
    case SULFUR_EMBED_BOOL:
        target.kind = PropertyValueKind.boolean;
        target.booleanValue = source.as.boolean;
        return true;
    case SULFUR_EMBED_I64:
        target.kind = PropertyValueKind.signedInteger;
        target.signedValue = source.as.i64;
        return true;
    case SULFUR_EMBED_U64:
        target.kind = PropertyValueKind.unsignedInteger;
        target.unsignedValue = source.as.u64;
        return true;
    case SULFUR_EMBED_F64:
        target.kind = PropertyValueKind.floatingPoint;
        target.floatingValue = source.as.f64;
        return true;
    case SULFUR_EMBED_STRING:
        target.kind = PropertyValueKind.string;
        target.stringValue = source.as.string.data[0 .. source.as.string.size].idup;
        return true;
    case SULFUR_EMBED_BYTES:
        target.kind = PropertyValueKind.bytes;
        target.bytesValue = (cast(const(ubyte)*) source.as.bytes.data)[0 .. source.as.bytes.size].idup;
        return true;
    case SULFUR_EMBED_BUFFER:
        auto buffer = source.as.buffer;
        size_t size;
        if (contiguousBufferSize is null || buffer.element != SULFUR_EMBED_U8_ELEMENT || buffer.dimensions != 1 ||
            contiguousBufferSize(cast(sulfur_embed_buffer*) &buffer, &size) != SULFUR_STATUS_SUCCESS)
            return false;
        target.kind = PropertyValueKind.bytes;
        auto data = cast(const(ubyte)*) buffer.data + buffer.offset;
        target.bytesValue = data[0 .. size].idup;
        return true;
    case SULFUR_EMBED_ARRAY:
        auto items = new PropertyValue[source.as.array.count];
        foreach (index, ref item; source.as.array.items[0 .. source.as.array.count])
            if (!propertyFromEmbed(item, items[index], contiguousBufferSize, maxDepth, depth + 1))
                return false;
        target.kind = PropertyValueKind.array;
        target.arrayValue = cast(immutable) items;
        return true;
    case SULFUR_EMBED_MAP:
        auto entries = new PropertyMapEntry[source.as.map.count];
        bool[string] keys;
        foreach (index, ref pair; source.as.map.items[0 .. source.as.map.count])
        {
            auto key = pair.key[0 .. pair.key_size].idup;
            if (key in keys || !propertyFromEmbed(pair.value, entries[index].value, contiguousBufferSize, maxDepth, depth + 1))
                return false;
            keys[key] = true;
            entries[index].key = key;
        }
        target.kind = PropertyValueKind.map;
        target.mapValue = cast(immutable) entries;
        return true;
    default:
        return false;
    }
}

private ConfigurationSettingPolicy booleanSetting(string identifier, bool enabled)
{
    ConfigurationSettingPolicy policy;
    policy.identifier = identifier;
    policy.displayName = identifier;
    policy.valueKind = PropertyValueKind.boolean;
    policy.hasDefault = true;
    policy.defaultValue.kind = PropertyValueKind.boolean;
    policy.defaultValue.booleanValue = enabled;
    return policy;
}

private ConfigurationSettingPolicy stringSetting(string identifier, string value)
{
    ConfigurationSettingPolicy policy;
    policy.identifier = identifier;
    policy.displayName = identifier;
    policy.valueKind = PropertyValueKind.string;
    policy.hasDefault = true;
    policy.defaultValue.kind = PropertyValueKind.string;
    policy.defaultValue.stringValue = value;
    return policy;
}
