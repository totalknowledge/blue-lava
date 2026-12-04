// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.providers;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors : ModuleDescriptor, ModuleRegistrationStatus;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleDescriptor;
import bluelava.modules.window.api : WindowRequest;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleDescriptor;
import bluelava.player.options : PlayerOptions;

ModuleRegistrationStatus registerLinkedProviders(EngineContext context, const PlayerOptions options)
{
    WindowRequest request;
    request.title = options.title;
    request.width = options.width;
    request.height = options.height;

    ModuleDescriptor[] linked = [
        sulfurWindowModuleDescriptor(context, request),
        sulfurInputModuleDescriptor(context),
        sulfurUiModuleDescriptor(context),
    ];
    foreach (descriptor; linked)
    {
        ModuleRegistrationStatus status = context.modules().registerDescriptor(descriptor);
        if (status != ModuleRegistrationStatus.success)
            return status;
    }
    return ModuleRegistrationStatus.success;
}
