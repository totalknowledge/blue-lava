// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.script_api_catalog_test;

import bluelava.core.scripting;
import bluelava.designer.script_api_catalog;
import controllers = bluelava.modules.cutscene.controller;
import runtimes = bluelava.core.scripting_runtime;
import videoPresentation = bluelava.modules.video.presentation_sulfur;
import networking = bluelava.modules.network.script;
import bluelava.core.scripting_packages : ScriptPackageApi;
import bluelava.core.scripting_persistence : ScriptPersistenceApi;
import bluelava.core.scripting_resource : ScriptResourceApi;
import bluelava.core.scripting_session : ScriptSessionApi;
import bluelava.modules.audio.script : ScriptAudioApi;
import bluelava.modules.diagnostics.provider : DiagnosticsModule;
import bluelava.modules.input.script : ScriptInputApi;
import bluelava.modules.math.api : ComputeCapability, MathCapability;
import bluelava.modules.physics.script : ScriptPhysicsApi;
import bluelava.modules.scene.script : ScriptSceneApi;
import bluelava.modules.shader.script : ScriptShaderApi;
import bluelava.modules.shader.entity_api : ShaderEntityAssociation;
import bluelava.modules.ui.script : ScriptUiApi;
import bluelava.modules.video.script : VideoScript;
import bluelava.sulfur.native;
import std.conv : to;
import std.functional : toDelegate;
import std.typecons : BlackHole;

/// An object with its initial field values and no constructor run. The engine classes only list their
/// functions here, which needs none of the services a running engine gives them.
private T blank(T)()
{
    auto memory = new void*[](__traits(classInstanceSize, T) / (void*).sizeof + 1);
    (cast(ubyte*) memory.ptr)[0 .. __traits(classInstanceSize, T)] = cast(const(ubyte)[]) __traits(initSymbol, T);
    return cast(T) cast(void*) memory.ptr;
}
/// Calls a member that only the engine's own packages may name.
private auto hidden(T, string member)()
{
    alias method = __traits(getMember, T, member);
    typeof(&method) address = &method;
    typeof(toDelegate(address)) call;
    call.ptr = cast(void*) blank!T;
    call.funcptr = address;
    return call();
}

private abstract class ComputeAndMath : ComputeCapability, MathCapability
{
}

private abstract class EntityShaders : ShaderEntityAssociation
{
}

/// The Shader module serves entity shaders, and the Math module serves the compute functions.
private ScriptFunction[] shaderFunctions()
{
    auto shaders = new ScriptShaderApi(null, new BlackHole!EntityShaders, null);
    auto compute = new ScriptShaderApi(null, null, new BlackHole!ComputeAndMath, ScriptApiSurface.compute);
    return shaders.functions() ~ shaders.parameterElementFunctions() ~ compute.functions() ~
        compute.parameterElementFunctions();
}

// The catalog lists the functions that the engine registers, with their APIs and arguments.
unittest
{
    ScriptFunction[] engine = blank!ScriptApi.functions();
    engine ~= hidden!(ScriptApi, "settingsFunctions")();
    engine ~= blank!(runtimes.ScriptRuntime).functions();
    engine ~= blank!(__traits(getMember, runtimes, "GameplayScript")).functions();
    engine ~= blank!ScriptPackageApi.functions();
    engine ~= blank!ScriptPersistenceApi.functions();
    engine ~= blank!ScriptSessionApi.functions();
    engine ~= blank!ScriptResourceApi.functions();
    engine ~= blank!ScriptUiApi.functions();
    engine ~= blank!ScriptSceneApi.functions();
    engine ~= blank!ScriptPhysicsApi.functions();
    engine ~= blank!ScriptAudioApi.functions();
    engine ~= blank!ScriptInputApi.functions();
    engine ~= blank!VideoScript.bindings().functions;
    engine ~= blank!(__traits(getMember, videoPresentation, "SulfurVideoPresentation"))
        .scriptBindings(ScriptingConfig.init).functions;
    engine ~= blank!(__traits(getMember, controllers, "CutsceneScript")).bindings().functions;
    engine ~= hidden!(__traits(getMember, networking, "NetworkScript"), "bindings")().functions;
    engine ~= shaderFunctions();
    engine ~= blank!DiagnosticsModule.scriptBindings(ScriptingConfig.init).functions;

    bool[string] registered;
    foreach (function_; engine)
    {
        registered[function_.name] = true;
        auto listed = findScriptApiFunction(function_.name);
        assert(listed !is null, "script_api_catalog.d does not list " ~ function_.name);
        string[] surfaces = [function_.namedSurface.length != 0 ? function_.namedSurface :
            function_.surface.to!string];
        foreach (surface; function_.additionalSurfaces)
        {
            surfaces ~= surface.to!string;
        }
        assert(listed.surfaces == surfaces, function_.name ~ " needs other APIs than the catalog lists");
        // A dynamic function checks its own arguments. Its portable signature names the ones it needs.
        bool dynamic = function_.signature is null;
        auto signature = dynamic ? function_.portableSignature : function_.signature;
        if (signature is null)
        {
            continue;
        }
        assert(dynamic ? listed.parameters.length >= signature.parameters.length :
            listed.parameters.length == signature.parameters.length,
            function_.name ~ " takes another number of arguments than the catalog lists");
        foreach (index, kind; signature.parameters)
        {
            string type = listed.parameters[index].type;
            assert(type == typeName(kind) || (dynamic && type == "callback"),
                function_.name ~ " takes " ~ typeName(kind) ~ " as " ~ listed.parameters[index].name);
            assert(dynamic || listed.parameters[index].optional ==
                (index >= signature.parameters.length - signature.optionalCount),
                function_.name ~ ": " ~ listed.parameters[index].name);
        }
        assert(listed.result == typeName(signature.result), function_.name ~ " returns " ~ typeName(signature.result));
    }
    foreach (ref listed; scriptApiFunctions())
    {
        assert(listed.name in registered, "the engine does not register " ~ listed.name);
    }
    assert(registered.length == scriptApiFunctions().length);
}

private string typeName(sulfur_embed_value_kind kind)
{
    switch (kind)
    {
        case SULFUR_EMBED_I64: return "integer";
        case SULFUR_EMBED_F64: return "number";
        case SULFUR_EMBED_STRING: return "text";
        case SULFUR_EMBED_BOOL: return "boolean";
        case SULFUR_EMBED_BYTES: return "bytes";
        case SULFUR_EMBED_ARRAY: return "list";
        case SULFUR_EMBED_MAP: return "map";
        default: return null;
    }
}
