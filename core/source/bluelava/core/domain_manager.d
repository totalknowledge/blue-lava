// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain_manager;

import bluelava.core.domain;
import bluelava.core.modules;
import bluelava.core.types;
import bluelava.sulfur.native;

extern(C) private sulfur_status domainRuntimeUpdate(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    DomainManager manager = cast(DomainManager) user;
    if (manager !is null && context !is null)
    {
        foreach (domain; manager.enumerate())
        {
            domain.advanceRealTime(context.delta_ns);
        }
    }
    return SULFUR_STATUS_SUCCESS;
}

final class DomainManager
{
    private ModuleRegistry moduleRegistry;
    private Domain[string] domains;
    private string[] identifiers;
    private ulong nextStableIdentifier = 1;
    private sulfur_runtime* nativeRuntime;
    private sulfur_runtime_hook runtimeHook;

    this(ModuleRegistry modules, sulfur_runtime* runtime)
    {
        moduleRegistry = modules;
        nativeRuntime = runtime;
    }

    DomainStatus create(DomainConfig config, out Domain domain)
    {
        domain = null;
        if (!validIdentifier(config.identifier) || config.name.length == 0 ||
            config.description.length == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        if ((config.identifier in domains) !is null)
        {
            return DomainStatus.duplicateIdentifier;
        }
        if (config.stepMode == DomainStepMode.fixed && config.fixedDeltaNanoseconds == 0)
        {
            return DomainStatus.invalidConfiguration;
        }
        if (config.stepMode == DomainStepMode.variable && config.updateIntervalNanoseconds == 0)
        {
            return DomainStatus.invalidConfiguration;
        }

        ulong stableId = nextStableIdentifier++;
        domain = new Domain(moduleRegistry, config, stableId, nativeRuntime);
        domains[config.identifier] = domain;
        identifiers ~= config.identifier;

        if (nativeRuntime !is null && runtimeHook == 0)
        {
            sulfur_status status = sulfur_runtime_hook_add(nativeRuntime,
                SULFUR_RUNTIME_UPDATE, 0, &domainRuntimeUpdate,
                cast(void*) this, &runtimeHook);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                runtimeHook = 0;
                domains.remove(config.identifier);
                identifiers = identifiers[0 .. identifiers.length - 1];
                return DomainStatus.initializationFailed;
            }
        }
        return DomainStatus.success;
    }

    bool lookup(string identifier, out Domain domain)
    {
        Domain* found = identifier in domains;
        if (found is null)
        {
            domain = null;
            return false;
        }
        domain = *found;
        return true;
    }

    Domain[] enumerate()
    {
        Domain[] result;
        foreach (identifier; identifiers)
        {
            Domain* domain = identifier in domains;
            if (domain !is null) result ~= *domain;
        }
        return result;
    }

    size_t count() { return identifiers.length; }

    DomainStatus destroy(string identifier)
    {
        Domain* found = identifier in domains;
        if (found is null) return DomainStatus.domainNotFound;
        Domain domain = *found;
        DomainStatus destroyed = domain.destroy();
        if (destroyed != DomainStatus.success) return destroyed;
        domains.remove(identifier);
        foreach (index, registered; identifiers)
        {
            if (registered == identifier)
            {
                identifiers = identifiers[0 .. index] ~ identifiers[index + 1 .. $];
                break;
            }
        }
        if (identifiers.length == 0 && nativeRuntime !is null && runtimeHook != 0)
        {
            sulfur_runtime_hook_remove(nativeRuntime, runtimeHook);
            runtimeHook = 0;
        }
        return DomainStatus.success;
    }

    void destroyAll()
    {
        while (identifiers.length != 0)
        {
            string identifier = identifiers[$ - 1];
            destroy(identifier);
        }
    }
}
