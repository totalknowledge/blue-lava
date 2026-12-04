// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player;

import bluelava.core.context;
import bluelava.player.options;
import bluelava.player.providers : registerLinkedProviders;
import std.conv : to;
import std.stdio : stderr;

private final class TickLimit
{
    EngineContext context;
    ulong remaining;
}

private extern(C) sulfur_status stopAfterTicks(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* frame, void* user)
{
    try
    {
        TickLimit limit = cast(TickLimit) user;
        if (limit.remaining > 0 && --limit.remaining == 0)
            return limit.context.requestStop();
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
}

EngineContext createPlayerContext(const PlayerOptions options)
{
    EngineConfig config;
    config.mode = EngineExecutionMode.fixedRate;
    config.fixedDeltaNanoseconds = 16_666_667;
    config.tickIntervalNanoseconds = 16_666_667;
    EngineContext context = EngineContext.create(config);
    if (context is null)
        return null;

    context.modules().setExecutionEnvironment(options.headless
        ? ModuleExecutionEnvironment.headless : ModuleExecutionEnvironment.client);
    if (registerLinkedProviders(context, options) != ModuleRegistrationStatus.success)
    {
        context.destroy();
        return null;
    }
    return context;
}

int runPlayer(const PlayerOptions options)
{
    EngineContext context = createPlayerContext(options);
    if (context is null)
    {
        stderr.writeln("bluelava-player: unable to create the engine context.");
        return 1;
    }
    scope (exit) context.destroy();

    foreach (capability, identifier; options.providers)
    {
        if (!context.modules().selectCapabilityProvider(capability, identifier))
        {
            stderr.writeln("bluelava-player: module '", identifier,
                "' is not a registered provider of '", capability, "'.");
            return 1;
        }
    }

    ModuleActivationStatus activation =
        context.modules().activateCapabilities(requestedCapabilities(options));
    if (activation != ModuleActivationStatus.success)
    {
        stderr.writeln("bluelava-player: unable to activate capabilities ",
            requestedCapabilities(options), ": ", activation.to!string, ".");
        return 1;
    }

    TickLimit limit = new TickLimit();
    limit.context = context;
    limit.remaining = options.frames;
    sulfur_runtime_hook limitHook;
    if (options.frames != 0 && context.registerRuntimeHook(SULFUR_RUNTIME_END_TICK, 0,
        &stopAfterTicks, cast(void*) limit, &limitHook) != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: unable to install the frame limit.");
        return 1;
    }

    sulfur_status status = context.run();
    cast(void) context.shutdown();
    if (status != SULFUR_STATUS_SUCCESS)
    {
        stderr.writeln("bluelava-player: runtime stopped with ",
            sulfur_status_string(status).to!string, ".");
        return 1;
    }
    return 0;
}
