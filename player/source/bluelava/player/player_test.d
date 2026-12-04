// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.player_test;

import bluelava.core.context;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleIdentifier;
import bluelava.modules.ui.api : uiCapability;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleIdentifier;
import bluelava.modules.window.api : windowCapability;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleIdentifier;
import bluelava.player.options;
import bluelava.player.player : createPlayerContext;

unittest
{
    PlayerOptions options;
    string error;
    assert(parsePlayerOptions([], options, error));
    assert(!options.headless && options.frames == 0);
    assert(requestedCapabilities(options) == defaultClientCapabilities);

    assert(parsePlayerOptions(["--frames", "3", "--size", "800x600", "--title", "Test",
        "--provider", "bluelava.ui=bluelava.ui.sulfur"], options, error));
    assert(options.frames == 3);
    assert(options.width == 800 && options.height == 600);
    assert(options.title == "Test");
    assert(options.providers[uiCapability] == sulfurUiModuleIdentifier);

    assert(parsePlayerOptions(["--headless"], options, error));
    assert(requestedCapabilities(options).length == 0);

    assert(parsePlayerOptions(["--headless", "--capability", windowCapability], options, error));
    assert(requestedCapabilities(options) == [windowCapability]);

    assert(!parsePlayerOptions(["--frames"], options, error) && error.length != 0);
    assert(!parsePlayerOptions(["--frames", "0"], options, error));
    assert(!parsePlayerOptions(["--frames", "many"], options, error));
    assert(!parsePlayerOptions(["--size", "800"], options, error));
    assert(!parsePlayerOptions(["--size", "0x600"], options, error));
    assert(!parsePlayerOptions(["--provider", "bluelava.ui"], options, error));
    assert(!parsePlayerOptions(["--fullscreen"], options, error));
}

unittest
{
    PlayerOptions options;
    EngineContext context = createPlayerContext(options);
    assert(context !is null);
    scope (exit) context.destroy();

    ModuleResolution resolution = context.modules().resolve(sulfurUiModuleIdentifier);
    assert(resolution.status == ModuleActivationStatus.success);
    assert(resolution.initializationOrder ==
        [sulfurWindowModuleIdentifier, sulfurInputModuleIdentifier, sulfurUiModuleIdentifier]);

    ModuleDescriptor provider;
    assert(context.modules().resolveCapabilityProvider(windowCapability, provider) ==
        ModuleActivationStatus.success);
    assert(provider.identifier == sulfurWindowModuleIdentifier);
    assert(!context.modules().selectCapabilityProvider(windowCapability, sulfurUiModuleIdentifier));
}

unittest
{
    PlayerOptions options;
    options.headless = true;
    EngineContext context = createPlayerContext(options);
    assert(context !is null);
    scope (exit) context.destroy();

    assert(context.modules().activateCapabilities(requestedCapabilities(options)) ==
        ModuleActivationStatus.success);
    assert(context.modules().activeModuleIdentifiers().length == 0);
    assert(context.modules().activateCapabilities([windowCapability]) ==
        ModuleActivationStatus.unsupportedExecutionEnvironment);
    assert(!context.modules().moduleIsActive(sulfurWindowModuleIdentifier));
}
