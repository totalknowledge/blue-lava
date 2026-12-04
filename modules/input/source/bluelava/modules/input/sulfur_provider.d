// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.input.sulfur_provider;

import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors;
import bluelava.modules.input.api;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.sulfur.native;

enum sulfurInputModuleIdentifier = "bluelava.input.sulfur";

interface SulfurInputAccess
{
    sulfur_input_context* nativeInput();
}

final class SulfurInputModule : EngineModule, ModuleLifecycle, SulfurInputAccess
{
    private EngineContext context;
    private sulfur_input_context* input;
    private sulfur_window_context* attachedWindowContext;

    this(EngineContext context)
    {
        this.context = context;
    }

    bool initializeModule()
    {
        SulfurWindowAccess windowAccess = context is null ? null :
            cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
        if (windowAccess is null || sulfur_input_context_create(&input) != SULFUR_STATUS_SUCCESS)
            return false;
        if (sulfur_window_attach_input(windowAccess.nativeWindowContext(), input) != SULFUR_STATUS_SUCCESS)
            return false;
        attachedWindowContext = windowAccess.nativeWindowContext();
        return true;
    }

    bool startModule()
    {
        return true;
    }

    bool executeModule(ulong deltaNanoseconds)
    {
        return true;
    }

    void shutdownModule()
    {
        if (attachedWindowContext !is null)
        {
            cast(void) sulfur_window_detach_input(attachedWindowContext);
            attachedWindowContext = null;
        }
        if (input !is null)
        {
            sulfur_input_context_destroy(input);
            input = null;
        }
    }

    void destroyModule()
    {
    }

    sulfur_input_context* nativeInput()
    {
        return input;
    }
}

ModuleDescriptor sulfurInputModuleDescriptor(EngineContext context)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = sulfurInputModuleIdentifier;
    descriptor.displayName = "Sulfur Input";
    descriptor.description = "Keyboard, pointer and touch input from Sulfur windows.";
    descriptor.semanticVersion = ModuleVersion(0, 1, 0);
    descriptor.requiredDependencies = [sulfurWindowModuleIdentifier];
    descriptor.providedCapabilities = [inputCapability];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.designer];
    descriptor.instanceFactory = () => cast(EngineModule) new SulfurInputModule(context);
    return descriptor;
}
