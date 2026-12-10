// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain_types;

import bluelava.core.modules : DomainModule, ModuleRegistry;
import bluelava.core.types;
import bluelava.sulfur.native : sulfur_event_type;
import std.math : isInfinity, isNaN;

/// Independent execution policy for one domain.
enum DomainStepMode
{
    fixed,
    variable,
    manual,
}

/// Domain lifecycle state.
enum DomainLifecycleState
{
    created,
    initializing,
    running,
    paused,
    stopping,
    stopped,
    destroyed,
}

/// Payload of `domainDestroyedEventType`. `domainIdentifier` is the domain's stable `id()`.
struct DomainDestroyedEvent
{
    ulong contextIdentifier;
    ulong domainIdentifier;
}

/// Sulfur event emitted synchronously, on the runtime owner thread, when a domain becomes
/// `DomainLifecycleState.destroyed`, including during `EngineContext.destroy()` while the
/// runtime still exists. Modules that keep native state per domain release it from this event.
static immutable sulfur_event_type domainDestroyedEventType = sulfur_event_type(
    DomainDestroyedEvent.sizeof, null, null, null, null);

/// Who decides a domain's state. A `replica` domain mirrors a remote authority: replication writes
/// its entities and components, and authority-only systems and domain scripts do not run in it.
enum DomainAuthority : uint
{
    authoritative = 0,
    replica = 1,
}

/// Domain configuration. Spatial and environmental properties are intentionally absent.
@Configuration("bluelava.core.domain-config")
struct DomainConfig
{
    @Property("identifier")
    string identifier;

    @Property("name")
    string name;

    @Property("description")
    string description;

    @Editable
    double timeScale = 1.0;

    @Editable
    ulong fixedDeltaNanoseconds = 16_666_667;

    @Editable
    ulong updateIntervalNanoseconds = 16_666_667;

    @Editable
    ulong maxElapsedNanoseconds = 250_000_000;

    @Editable
    uint maxFixedSteps = 64;

    DomainStepMode stepMode = DomainStepMode.variable;
    string[] scripts;
}

/// Result of domain registry and lifecycle operations.
enum DomainStatus
{
    success,
    invalidConfiguration,
    duplicateIdentifier,
    domainNotFound,
    invalidLifecycleTransition,
    initializationFailed,
    updateFailed,
    stopFailed,
    contextDestroyed,
}

public bool isValidTimeScale(double value)
{
    return !(value < 0.0 || isNaN(value) || isInfinity(value));
}

public bool validateDomainConfig(const DomainConfig config)
{
    if (!validIdentifier(config.identifier) ||
        config.name.length == 0 ||
        config.description.length == 0)
    {
        return false;
    }
    if (!isValidTimeScale(config.timeScale))
    {
        return false;
    }
    if (config.stepMode < DomainStepMode.fixed ||
        config.stepMode > DomainStepMode.manual)
    {
        return false;
    }
    if (config.stepMode == DomainStepMode.fixed &&
        (config.fixedDeltaNanoseconds == 0 || config.maxFixedSteps == 0))
    {
        return false;
    }
    if (config.stepMode == DomainStepMode.variable &&
        config.updateIntervalNanoseconds == 0)
    {
        return false;
    }
    return true;
}

package ulong saturatingAddNanoseconds(ulong left, ulong right)
{
    return (ulong.max - left < right) ? ulong.max : left + right;
}

package ulong computeScaledDomainDelta(const ref DomainConfig config,
    ulong realDelta, bool clampMaxElapsed)
{
    if (realDelta == 0 || config.timeScale == 0.0)
    {
        return 0;
    }
    ulong bounded = realDelta;
    if (clampMaxElapsed && config.maxElapsedNanoseconds > 0 &&
        bounded > config.maxElapsedNanoseconds)
    {
        bounded = config.maxElapsedNanoseconds;
    }
    if (config.timeScale == 1.0)
    {
        return bounded;
    }
    double scaled = cast(double) bounded * config.timeScale;
    if (isNaN(scaled) || isInfinity(scaled) || scaled >= cast(double) ulong.max)
    {
        return ulong.max;
    }
    return cast(ulong) scaled;
}

package DomainModule lookupActiveDomainModule(ModuleRegistry registry, string modId)
{
    return registry is null ? null : cast(DomainModule) registry.activeModule(modId);
}

package void rollbackInitializedDomainModules(ModuleRegistry registry, void* domainHandle,
    string[] moduleIds, ref void*[string] moduleState)
{
    foreach_reverse (modId; moduleIds)
    {
        DomainModule domMod = lookupActiveDomainModule(registry, modId);
        if (domMod !is null)
        {
            domMod.destroyDomain(domainHandle);
        }
        moduleState.remove(modId);
        if (registry !is null)
        {
            registry.releaseDomainResource(modId);
        }
    }
}

package DomainStatus stopAndDestroyDomainModules(ModuleRegistry registry, void* domainHandle,
    string[] moduleIds, ref void*[string] moduleState, out string failedModule)
{
    DomainStatus result = DomainStatus.success;
    failedModule = null;
    foreach_reverse (modId; moduleIds)
    {
        DomainModule domMod = lookupActiveDomainModule(registry, modId);
        if (domMod !is null)
        {
            if (!domMod.stopDomain(domainHandle) && result == DomainStatus.success)
            {
                result = DomainStatus.stopFailed;
                failedModule = modId;
            }
            domMod.destroyDomain(domainHandle);
        }
        moduleState.remove(modId);
        if (registry !is null)
        {
            registry.releaseDomainResource(modId);
        }
    }
    return result;
}

package DomainStatus pauseDomainModules(ModuleRegistry registry, void* domainHandle,
    string[] initializedModules, out string failedModule)
{
    failedModule = null;
    string[] pausedSoFar;
    foreach_reverse (modId; initializedModules)
    {
        DomainModule domMod = lookupActiveDomainModule(registry, modId);
        if (domMod !is null && !domMod.pauseDomain(domainHandle))
        {
            failedModule = modId;
            foreach_reverse (alreadyPaused; pausedSoFar)
            {
                DomainModule rollbackMod = lookupActiveDomainModule(registry, alreadyPaused);
                if (rollbackMod !is null)
                {
                    (cast(void) rollbackMod.resumeDomain(domainHandle));
                }
            }
            return DomainStatus.initializationFailed;
        }
        pausedSoFar ~= modId;
    }
    return DomainStatus.success;
}

package DomainStatus resumeDomainModules(ModuleRegistry registry, void* domainHandle,
    string[] initializedModules, out string failedModule)
{
    failedModule = null;
    string[] resumedSoFar;
    foreach (modId; initializedModules)
    {
        DomainModule domMod = lookupActiveDomainModule(registry, modId);
        if (domMod !is null && !domMod.resumeDomain(domainHandle))
        {
            failedModule = modId;
            foreach_reverse (alreadyResumed; resumedSoFar)
            {
                DomainModule rollbackMod = lookupActiveDomainModule(registry, alreadyResumed);
                if (rollbackMod !is null)
                {
                    (cast(void) rollbackMod.pauseDomain(domainHandle));
                }
            }
            return DomainStatus.initializationFailed;
        }
        resumedSoFar ~= modId;
    }
    return DomainStatus.success;
}
