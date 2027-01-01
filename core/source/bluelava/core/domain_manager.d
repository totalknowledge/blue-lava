// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain_manager;

import bluelava.core.context : EngineContext;
import bluelava.core.development : DevelopmentHooks, ProfileScope, ProfileSection;
import bluelava.core.domain;
import bluelava.core.modules;
import bluelava.sulfur.native;

extern(C) private sulfur_status domainRuntimeUpdate(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    (cast(void) runtime);
    try
    {
        DomainManager manager = cast(DomainManager) user;
        if (manager is null || manager.isDestroyed() || context is null)
        {
            return SULFUR_STATUS_SUCCESS;
        }

        DevelopmentHooks development = manager.developmentHooks();
        auto profiled = ProfileScope(development.profiler, ProfileSection.simulation);
        const bool singleStep = development.hold !is null && development.hold.stepping();
        sulfur_status hookResult = SULFUR_STATUS_SUCCESS;
        foreach (domain; manager.enumerate())
        {
            if (domain.state() == DomainLifecycleState.running &&
                domain.stepMode() != DomainStepMode.manual)
            {
                import bluelava.core.development : SimulationProfiler, SystemOrigin;
                import core.time : MonoTime;
                auto observer = cast(SimulationProfiler)development.profiler;
                MonoTime start;
                ulong cpu;
                if (observer !is null)
                {
                    cpu = observer.cpuNow();
                    start = MonoTime.currTime;
                }
                scope (exit) if (observer !is null)
                    observer.invocation(SystemOrigin(domain.identifier()),
                        (MonoTime.currTime - start).total!"nsecs", cpu, observer.cpuNow(), false);
                if (singleStep)
                    cast(void) domain.advanceOneStep(context.delta_ns);
                else
                    domain.advanceRealTime(context.delta_ns);
                if (domain.lastStatus() != DomainStatus.success)
                {
                    hookResult = SULFUR_STATUS_COMPUTE_FAILED;
                }
            }
        }
        return hookResult;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}

extern(C) private sulfur_status domainRuntimePrepare(sulfur_runtime* runtime,
    const(sulfur_runtime_context)* context, void* user)
{
    (cast(void) runtime);
    try
    {
        DomainManager manager = cast(DomainManager) user;
        if (manager is null || manager.isDestroyed() || context is null)
        {
            return SULFUR_STATUS_SUCCESS;
        }
        auto profiled = ProfileScope(manager.developmentHooks().profiler, ProfileSection.render);
        sulfur_status hookResult = SULFUR_STATUS_SUCCESS;
        foreach (domain; manager.enumerate())
        {
            if (domain.state() == DomainLifecycleState.running &&
                !domain.executePrepareRender(context.delta_ns))
            {
                hookResult = SULFUR_STATUS_COMPUTE_FAILED;
            }
        }
        return hookResult;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_COMPUTE_FAILED;
    }
}

final class DomainManager
{
    private ModuleRegistry moduleRegistry;
    private Domain[string] domains;
    private string[] identifiers;
    private ulong nextStableIdentifier = 1;
    private ulong contextIdentifier;
    private sulfur_runtime* nativeRuntime;
    private EngineContext owningContext;
    private sulfur_runtime_hook runtimeHook;
    private sulfur_runtime_hook prepareHook;
    private bool managerDestroyed;
    private bool inBatchTeardown;

    /// Every domain created here holds a strong reference to `owner`.
    this(ModuleRegistry modules, sulfur_runtime* runtime, ulong owningContextId = 1,
        EngineContext owner = null)
    {
        owningContext = owner;
        moduleRegistry = modules;
        nativeRuntime = runtime;
        contextIdentifier = owningContextId;
    }

    private DevelopmentHooks developmentHooks()
    {
        return owningContext is null ? DevelopmentHooks.init : owningContext.development();
    }

    bool isDestroyed() const
    {
        return managerDestroyed;
    }

    bool hasRuntimeHook() const
    {
        return runtimeHook != 0;
    }

    DomainStatus create(DomainConfig config, out Domain domain)
    {
        domain = null;
        if (managerDestroyed)
        {
            return DomainStatus.contextDestroyed;
        }
        if (!validateDomainConfig(config))
        {
            return DomainStatus.invalidConfiguration;
        }
        if ((config.identifier in domains) !is null)
        {
            return DomainStatus.duplicateIdentifier;
        }

        bool registeredHookNow = false;
        if (nativeRuntime !is null && runtimeHook == 0)
        {
            sulfur_status status = sulfur_runtime_hook_add(nativeRuntime,
                SULFUR_RUNTIME_UPDATE, 0, &domainRuntimeUpdate,
                cast(void*) this, &runtimeHook);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                runtimeHook = 0;
                return DomainStatus.initializationFailed;
            }
            sulfur_status prepStatus = sulfur_runtime_hook_add(nativeRuntime,
                SULFUR_RUNTIME_PREPARE, 0, &domainRuntimePrepare,
                cast(void*) this, &prepareHook);
            if (prepStatus != SULFUR_STATUS_SUCCESS)
            {
                (cast(void) sulfur_runtime_hook_remove(nativeRuntime, runtimeHook));
                runtimeHook = 0;
                prepareHook = 0;
                return DomainStatus.initializationFailed;
            }
            registeredHookNow = true;
        }

        if (nextStableIdentifier == 0)
        {
            nextStableIdentifier = 1;
        }
        ulong stableId = nextStableIdentifier;
        if (nextStableIdentifier < ulong.max)
        {
            ++nextStableIdentifier;
        }
        else
        {
            nextStableIdentifier = 1;
        }

        domain = new Domain(moduleRegistry, config, stableId,
            contextIdentifier, nativeRuntime, owningContext, &removeDestroyedEntry);
        domains[config.identifier] = domain;
        identifiers ~= config.identifier;
        (cast(void) registeredHookNow);
        return DomainStatus.success;
    }

    bool lookup(string identifier, out Domain domain)
    {
        if (managerDestroyed)
        {
            domain = null;
            return false;
        }
        Domain* found = identifier in domains;
        if (found is null || (*found).state() == DomainLifecycleState.destroyed)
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
        if (managerDestroyed)
        {
            return result;
        }
        foreach (identifier; identifiers)
        {
            Domain* domain = identifier in domains;
            if (domain !is null && (*domain).state() != DomainLifecycleState.destroyed)
            {
                result ~= *domain;
            }
        }
        return result;
    }

    size_t count() const
    {
        return managerDestroyed ? 0 : identifiers.length;
    }

    private void removeDestroyedEntry(string identifier)
    {
        domains.remove(identifier);
        foreach (index, registered; identifiers)
        {
            if (registered == identifier)
            {
                identifiers = identifiers[0 .. index] ~ identifiers[index + 1 .. $];
                break;
            }
        }
        if (!inBatchTeardown && identifiers.length == 0)
        {
            detachRuntimeHook();
        }
    }

    private void detachRuntimeHook()
    {
        if (nativeRuntime !is null && runtimeHook != 0)
        {
            (cast(void) sulfur_runtime_hook_remove(nativeRuntime, runtimeHook));
        }
        if (nativeRuntime !is null && prepareHook != 0)
        {
            (cast(void) sulfur_runtime_hook_remove(nativeRuntime, prepareHook));
        }
        runtimeHook = 0;
        prepareHook = 0;
    }

    DomainStatus destroy(string identifier)
    {
        if (managerDestroyed)
        {
            return DomainStatus.domainNotFound;
        }
        Domain* found = identifier in domains;
        if (found is null)
        {
            return DomainStatus.domainNotFound;
        }
        Domain target = *found;
        DomainStatus status = target.destroy();
        if (target.state() == DomainLifecycleState.destroyed)
        {
            removeDestroyedEntry(identifier);
        }
        return status;
    }

    void destroyAll()
    {
        if (inBatchTeardown)
        {
            return;
        }
        inBatchTeardown = true;
        scope (exit) inBatchTeardown = false;

        string[] snapshot = identifiers.dup;
        identifiers = null;
        foreach_reverse (identifier; snapshot)
        {
            if (auto found = identifier in domains)
            {
                Domain target = *found;
                domains.remove(identifier);
                target.forceTerminalDestroy();
            }
        }
        domains.clear();
        detachRuntimeHook();
    }

    package void shutdownAndDestroy()
    {
        if (managerDestroyed)
        {
            return;
        }
        detachRuntimeHook();
        destroyAll();
        managerDestroyed = true;
        nativeRuntime = null;
    }
}
