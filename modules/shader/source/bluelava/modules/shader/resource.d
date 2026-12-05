// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.resource;

import bluelava.core.resource : ResourceId, ResourceProviderRegistry;
import bluelava.core.resource_cache : ResourceCache, ResourceHandle, ResourceLoadContext, ResourceLoader;
import bluelava.core.trust : ContentTrust;
import bluelava.modules.shader.api;
import bluelava.sulfur.native;
import core.memory : GC;
import std.string : fromStringz;

/// Resource cache class holding shader programs: a definition with its stages' compiled code.
enum shaderProgramResourceClass = "bluelava.shader.program";

/// First word of every SPIR-V module.
private enum uint spirvMagic = 0x07230203;

/// A shader definition and the compiled SPIR-V of each of its stages, in stage order.
struct ShaderSource
{
    ShaderDefinition definition;
    ResourceHandle[] code;

    /// Borrowed code of stage `index`; valid while this source is held.
    const(ubyte)[] stageCode(size_t index) const
    {
        return code[index].bytes();
    }

    void release()
    {
        foreach (ref handle; code)
            handle.release();
        code = null;
    }
}

/// Where shader programs come from, and whether they may run: the resource providers that store
/// definitions and compiled code, and the content trust that decides which providers' programs
/// may run.
struct ShaderSourceAccess
{
    ResourceProviderRegistry providers;
    const(ContentTrust) trust;
}

/// Reads the shader definition `identifier` (`provider://definition`, served by a provider that
/// implements `ShaderDefinitionProvider`, such as the game database's `shader` drawer) and each
/// stage's precompiled SPIR-V through the cache that is loading an entry, and makes that entry
/// depend on the code, so invalidating a code resource reloads everything built from it.
/// Invalidating `identifier` itself retires the entry directly, because the cache invalidates a
/// key in every class. The definition and every stage program must come from providers whose
/// content the trust policy permits to run shaders: Sulfur validates SPIR-V structure only, which
/// is not a security sandbox. Development source named by the definition is never read.
ShaderStatus loadShaderSource(ref ResourceLoadContext context, ShaderSourceAccess access, string identifier,
    out ShaderSource source, out ShaderFailure failure)
{
    failure.subject = identifier;
    if (access.providers is null || access.trust is null)
        return fail(failure, ShaderStatus.failed, "no resource providers or content trust");
    string providerIdentifier;
    ResourceId definitionId;
    auto definitions = cast(ShaderDefinitionProvider) access.providers.resolve(identifier, providerIdentifier,
        definitionId);
    if (definitions is null)
        return fail(failure, ShaderStatus.resourceUnavailable, providerIdentifier.length == 0
            ? "no registered resource provider serves it"
            : "the resource provider '" ~ providerIdentifier ~ "' stores no shader definitions");
    string reason;
    if (!access.trust.permitsShaders(providerIdentifier, reason))
        return fail(failure, ShaderStatus.untrusted, reason);
    if (!definitions.loadShaderDefinition(definitionId.value, source.definition, reason))
        return fail(failure, ShaderStatus.resourceUnavailable, reason);
    if (!validateShaderDefinition(source.definition, reason))
        return fail(failure, ShaderStatus.invalidDefinition, reason);

    foreach (stage; source.definition.stages)
    {
        string programProvider;
        ResourceId programId;
        if (access.providers.resolve(stage.program, programProvider, programId) is null)
        {
            source.release();
            return fail(failure, ShaderStatus.resourceUnavailable, "no registered resource provider serves the " ~
                "program '" ~ stage.program ~ "'");
        }
        if (!access.trust.permitsShaders(programProvider, reason))
        {
            source.release();
            return fail(failure, ShaderStatus.untrusted, "program '" ~ stage.program ~ "': " ~ reason);
        }
        ResourceHandle code;
        sulfur_status status = context.acquireBytes(stage.program, code);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            source.release();
            return fail(failure, ShaderStatus.resourceUnavailable, "program '" ~ stage.program ~ "': " ~
                statusText(status));
        }
        const(ubyte)[] bytes = code.bytes();
        if (bytes.length < 20 || bytes.length % 4 != 0 || *cast(const(uint)*) bytes.ptr != spirvMagic)
        {
            code.release();
            source.release();
            return fail(failure, ShaderStatus.invalidDefinition, "program '" ~ stage.program ~ "' is not a " ~
                "SPIR-V module; shaders are compiled to SPIR-V when the game is built");
        }
        status = context.dependOn(code);
        if (status != SULFUR_STATUS_SUCCESS)
        {
            code.release();
            source.release();
            return fail(failure, ShaderStatus.failed, statusText(status));
        }
        source.code ~= code;
    }
    return ShaderStatus.success;
}

/// Cached object of `shaderProgramResourceClass`.
final class ShaderProgram
{
    ShaderSource source;
}

/// Counted reference to a cached shader program.
struct ShaderProgramHandle
{
    private ResourceHandle entry;

    this(ref return scope ShaderProgramHandle other)
    {
        entry = other.entry;
    }

    bool isValid() const
    {
        return entry.isValid();
    }

    /// Borrowed; valid while this handle is held.
    const(ShaderDefinition)* definition() const
    {
        auto program = cast(const(ShaderProgram)) entry.object();
        return program is null ? null : &program.source.definition;
    }

    /// Borrowed SPIR-V code of stage `index`; valid while this handle is held.
    const(ubyte)[] stageCode(size_t index) const
    {
        auto program = cast(const(ShaderProgram)) entry.object();
        return program is null ? null : program.source.stageCode(index);
    }

    /// The cache entry, for loaders that build on the program and depend on it.
    ref inout(ResourceHandle) resource() inout return
    {
        return entry;
    }

    /// Increases each time the program is reloaded after its definition or code was invalidated.
    ulong resourceVersion() const
    {
        return entry.resourceVersion();
    }

    void release()
    {
        entry.release();
    }
}

/// Shader programs of one engine context, read through its resource providers and shared through
/// its resource cache: each program resource is loaded once, released when unreferenced and over
/// budget, and reloaded for later users after its definition or code is invalidated. Create one per
/// context and register it with the context's cache once.
final class ShaderProgramLibrary : ResourceLoader
{
    private ShaderSourceAccess access;
    private ResourceCache cache;
    private uint classId;
    private ShaderFailure[string] failures;

    this(ShaderSourceAccess sourceAccess)
    {
        access = sourceAccess;
    }

    /// Registers the program class with `resourceCache`. Call once per cache.
    sulfur_status register(ResourceCache resourceCache)
    {
        if (resourceCache is null || cache !is null)
            return SULFUR_STATUS_INVALID_ARGUMENT;
        sulfur_status status = resourceCache.registerClass(shaderProgramResourceClass, this, classId);
        if (status == SULFUR_STATUS_SUCCESS)
            cache = resourceCache;
        return status;
    }

    bool registered() const
    {
        return cache !is null;
    }

    /// Acquires the program stored at `identifier`, loading it on first use.
    ShaderStatus acquire(string identifier, out ShaderProgramHandle program, out ShaderFailure failure)
    {
        failure.subject = identifier;
        if (cache is null)
            return fail(failure, ShaderStatus.failed, "the shader library is not registered with a resource cache");
        sulfur_status status = cache.acquire(classId, identifier, program.entry);
        if (status == SULFUR_STATUS_SUCCESS)
            return ShaderStatus.success;
        if (ShaderFailure* recorded = identifier in failures)
        {
            failure = *recorded;
            failures.remove(identifier);
            return failure.status;
        }
        return fail(failure, ShaderStatus.failed, statusText(status));
    }

    sulfur_status load(ref ResourceLoadContext context, string identifier, out void* object, out size_t residentBytes)
    {
        failures.remove(identifier);
        auto program = new ShaderProgram;
        ShaderFailure failure;
        if (loadShaderSource(context, access, identifier, program.source, failure) != ShaderStatus.success)
        {
            failures[identifier] = failure;
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        // The cache holds the object outside GC-visible memory.
        GC.addRoot(cast(void*) program);
        object = cast(void*) program;
        residentBytes = __traits(classInstanceSize, ShaderProgram);
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status destroy(void* object)
    {
        if (object is null)
            return SULFUR_STATUS_SUCCESS;
        auto program = cast(ShaderProgram) object;
        program.source.release();
        GC.removeRoot(object);
        return SULFUR_STATUS_SUCCESS;
    }
}

private ShaderStatus fail(ref ShaderFailure failure, ShaderStatus status, string reason)
{
    failure.status = status;
    failure.reason = reason;
    return status;
}

private string statusText(sulfur_status status)
{
    return fromStringz(sulfur_status_string(status)).idup;
}
