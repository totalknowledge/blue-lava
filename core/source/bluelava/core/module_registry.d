// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.module_registry;

import bluelava.core.module_descriptors;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.core.types : TypeRegistrationStatus;

enum ModuleActivationStatus
{
    success,
    moduleNotFound,
    alreadyActive,
    invalidDependency,
    missingRequiredDependency,
    circularDependency,
    incompatibleVersion,
    conflictingRequirements,
    ambiguousCapabilityProvider,
    unsupportedExecutionEnvironment,
    factoryFailed,
    initializationFailed,
    dependentsActive,
    domainDependenciesActive,
}

struct ModuleResolution
{
    ModuleActivationStatus status;
    string[] initializationOrder;
    /// When resolution fails: the requested module, each dependency followed, and finally the
    /// module, dependency or capability requirement that failed.
    string[] failurePath;
}

/// Why a module or capability could not be activated.
struct ModuleActivationFailure
{
    ModuleActivationStatus status = ModuleActivationStatus.success;
    /// The requested module or capability, each dependency followed, and finally the module,
    /// dependency or capability requirement that failed.
    string[] dependencyPath;

    /// One-line account of the failure for diagnostics.
    string describe() const
    {
        import std.array : join;
        import std.conv : to;

        string text = status.to!string;
        if (dependencyPath.length != 0)
        {
            text ~= " at " ~ dependencyPath.join(" -> ");
        }
        return text;
    }
}

final class ModuleRegistry
{
    private ModuleDescriptor[string] descriptors;
    private string[] identifiers;
    private EngineModule[string] activeInstances;
    private size_t[string] domainResourceCounts;
    private ModuleVersion engineVersion;
    private ModuleExecutionEnvironment executionEnvironment = ModuleExecutionEnvironment.headless;
    private TypeRegistry typeRegistry;
    private string[string] selectedProviders;

    this(TypeRegistry types = null)
    {
        typeRegistry = types;
        engineVersion = ModuleVersion(BlueLavaEngineVersion.major,
            BlueLavaEngineVersion.minor, BlueLavaEngineVersion.patch);
    }

    ModuleExecutionEnvironment actualExecutionEnvironment()
    {
        return executionEnvironment;
    }

    TypeRegistry types()
    {
        return typeRegistry;
    }

    ModuleRegistrationStatus registerDescriptor(ModuleDescriptor descriptor)
    {
        if (!validateModuleDescriptor(descriptor) ||
            !descriptor.engineCompatibility.accepts(engineVersion))
            return ModuleRegistrationStatus.invalidDescriptor;
        if ((descriptor.identifier in descriptors) !is null)
            return ModuleRegistrationStatus.duplicateIdentifier;
        descriptors[descriptor.identifier] = descriptor;
        identifiers ~= descriptor.identifier;
        return ModuleRegistrationStatus.success;
    }

    bool lookup(string identifier, out ModuleDescriptor descriptor)
    {
        ModuleDescriptor* found = identifier in descriptors;
        if (found is null)
        {
            descriptor = ModuleDescriptor.init;
            return false;
        }
        descriptor = *found;
        return true;
    }

    ModuleDescriptor[] enumerate()
    {
        ModuleDescriptor[] result;
        foreach (identifier; identifiers)
            result ~= descriptors[identifier];
        return result;
    }

    ModuleDescriptor[] findByCapability(string capability)
    {
        ModuleDescriptor[] result;
        foreach (identifier; identifiers)
            foreach (provided; descriptors[identifier].providedCapabilities)
                if (provided == capability)
                {
                    result ~= descriptors[identifier];
                    break;
                }
        return result;
    }

    ModuleDescriptor[] findByExecutionEnvironment(ModuleExecutionEnvironment environment)
    {
        ModuleDescriptor[] result;
        foreach (identifier; identifiers)
            foreach (supported; descriptors[identifier].executionEnvironments)
                if (supported == environment || supported == ModuleExecutionEnvironment.sharedEnvironment)
                {
                    result ~= descriptors[identifier];
                    break;
                }
        return result;
    }

    size_t count() { return identifiers.length; }

    void setExecutionEnvironment(ModuleExecutionEnvironment environment)
    {
        executionEnvironment = environment;
    }

    ModuleVersion actualEngineVersion() { return engineVersion; }

    void setEngineVersion(ModuleVersion engineCompatibilityVersion)
    {
        engineVersion = engineCompatibilityVersion;
    }

    ModuleResolution resolve(string identifier)
    {
        ModuleResolution resolution;
        if ((identifier in descriptors) is null)
        {
            resolution.status = ModuleActivationStatus.moduleNotFound;
            return resolution;
        }

        bool[string] visiting;
        bool[string] visited;
        string[] order;
        string[] path;
        ModuleActivationStatus status = visit(identifier, visiting, visited, order, path);
        resolution.status = status;
        resolution.initializationOrder = order;
        if (status != ModuleActivationStatus.success)
        {
            resolution.failurePath = path;
        }
        return resolution;
    }

    /// Visits `identifier` and its dependencies. `path` holds the dependencies being visited and,
    /// after a failure, ends with the module or requirement that failed.
    private ModuleActivationStatus visit(string identifier, ref bool[string] visiting,
        ref bool[string] visited, ref string[] order, ref string[] path)
    {
        path ~= identifier;
        ModuleActivationStatus status = visitDependencies(identifier, visiting, visited, order, path);
        if (status == ModuleActivationStatus.success)
        {
            path = path[0 .. $ - 1];
        }
        return status;
    }

    private ModuleActivationStatus visitDependencies(string identifier, ref bool[string] visiting,
        ref bool[string] visited, ref string[] order, ref string[] path)
    {
        ModuleDescriptor* descriptor = identifier in descriptors;
        if (descriptor is null)
            return ModuleActivationStatus.missingRequiredDependency;
        if ((identifier in visiting) !is null)
            return ModuleActivationStatus.circularDependency;
        if ((identifier in visited) !is null)
            return ModuleActivationStatus.success;

        bool environmentSupported;
        foreach (supported; descriptor.executionEnvironments)
        {
            if (supported == executionEnvironment || supported == ModuleExecutionEnvironment.sharedEnvironment)
                environmentSupported = true;
        }
        if (!environmentSupported)
            return ModuleActivationStatus.unsupportedExecutionEnvironment;
        if (!descriptor.engineCompatibility.accepts(engineVersion))
            return ModuleActivationStatus.incompatibleVersion;

        visiting[identifier] = true;
        foreach (dependency; descriptor.requiredDependencies)
        {
            ModuleActivationStatus status = visit(dependency, visiting, visited, order, path);
            if (status != ModuleActivationStatus.success)
                return status;
        }

        foreach (dependency; descriptor.optionalDependencies)
        {
            if ((dependency in descriptors) !is null)
            {
                ModuleActivationStatus status = visit(dependency, visiting, visited, order, path);
                if (status == ModuleActivationStatus.unsupportedExecutionEnvironment)
                {
                    path = path[0 .. $ - 1];
                    continue;
                }
                if (status != ModuleActivationStatus.success)
                    return status;
            }
        }

        foreach (requirement; descriptor.dependencyRequirements)
        {
            if (requirement.identifier.length != 0)
            {
                ModuleDescriptor* provider = requirement.identifier in descriptors;
                if (provider is null)
                {
                    if (requirement.required)
                    {
                        path ~= requirement.identifier;
                        return ModuleActivationStatus.missingRequiredDependency;
                    }
                    continue;
                }
                if (!versionAccepted(provider.semanticVersion, requirement.minimum, requirement.maximum))
                {
                    path ~= requirement.identifier;
                    return ModuleActivationStatus.incompatibleVersion;
                }
                ModuleActivationStatus status = visit(requirement.identifier, visiting, visited, order,
                    path);
                if (status != ModuleActivationStatus.success)
                    return status;
            }
            else
            {
                ModuleDescriptor[] providers = capabilityCandidates(requirement.capability);
                if (providers.length == 0)
                {
                    if (requirement.required)
                    {
                        path ~= "capability " ~ requirement.capability;
                        return ModuleActivationStatus.missingRequiredDependency;
                    }
                    continue;
                }
                if (providers.length > 1)
                {
                    path ~= "capability " ~ requirement.capability;
                    return ModuleActivationStatus.ambiguousCapabilityProvider;
                }
                ModuleDescriptor provider = providers[0];
                if (!versionAccepted(provider.semanticVersion, requirement.minimum, requirement.maximum))
                {
                    path ~= provider.identifier;
                    return ModuleActivationStatus.incompatibleVersion;
                }
                ModuleActivationStatus status = visit(provider.identifier, visiting, visited, order, path);
                if (status != ModuleActivationStatus.success)
                    return status;
            }
        }

        visiting.remove(identifier);
        visited[identifier] = true;
        order ~= identifier;
        return ModuleActivationStatus.success;
    }

    bool selectCapabilityProvider(string capability, string identifier)
    {
        ModuleDescriptor* descriptor = identifier in descriptors;
        if (capability.length == 0 || descriptor is null ||
            !providesCapability(*descriptor, capability))
            return false;
        selectedProviders[capability] = identifier;
        return true;
    }

    string selectedCapabilityProvider(string capability)
    {
        string* selected = capability in selectedProviders;
        return selected is null ? null : *selected;
    }

    ModuleActivationStatus resolveCapabilityProvider(string capability, out ModuleDescriptor provider)
    {
        ModuleDescriptor[] providers = capabilityCandidates(capability);
        if (providers.length == 0)
            return ModuleActivationStatus.missingRequiredDependency;
        if (providers.length > 1)
            return ModuleActivationStatus.ambiguousCapabilityProvider;
        provider = providers[0];
        return ModuleActivationStatus.success;
    }

    ModuleActivationStatus activateCapabilities(const string[] capabilities)
    {
        ModuleActivationFailure ignored;
        return activateCapabilities(capabilities, ignored);
    }

    /// Activates a provider for every capability, or none of them; `failure` names the capability
    /// and the dependency path that failed.
    ModuleActivationStatus activateCapabilities(const string[] capabilities,
        out ModuleActivationFailure failure)
    {
        bool[string] activeBefore;
        foreach (identifier; activeModuleIdentifiers())
            activeBefore[identifier] = true;

        foreach (capability; capabilities)
        {
            ModuleDescriptor provider;
            ModuleActivationStatus status = resolveCapabilityProvider(capability, provider);
            ModuleActivationFailure moduleFailure;
            if (status == ModuleActivationStatus.success && !moduleIsActive(provider.identifier))
                status = activateModule(provider.identifier, moduleFailure);
            if (status != ModuleActivationStatus.success)
            {
                foreach_reverse (identifier; activeModuleIdentifiers())
                    if ((identifier in activeBefore) is null)
                        deactivateModule(identifier);
                failure.status = status;
                failure.dependencyPath = ["capability " ~ capability] ~ moduleFailure.dependencyPath;
                return status;
            }
        }
        return ModuleActivationStatus.success;
    }

    EngineModule capabilityProvider(string capability)
    {
        string* selected = capability in selectedProviders;
        if (selected !is null)
            return activeModule(*selected);
        foreach (identifier; activeModuleIdentifiers())
            if (providesCapability(descriptors[identifier], capability))
                return activeInstances[identifier];
        return null;
    }

    private ModuleDescriptor[] capabilityCandidates(string capability)
    {
        string* selected = capability in selectedProviders;
        if (selected !is null)
            return [descriptors[*selected]];
        return findByCapability(capability);
    }

    private static bool providesCapability(const ModuleDescriptor descriptor, string capability)
    {
        foreach (provided; descriptor.providedCapabilities)
            if (provided == capability)
                return true;
        return false;
    }

    private bool versionAccepted(ModuleVersion actual, ModuleVersion minimum, ModuleVersion maximum)
    {
        if (minimum.isValid() && actual.isLessThan(minimum)) return false;
        if (maximum.isValid() && maximum.isLessThan(actual)) return false;
        return true;
    }

    ModuleActivationStatus activateModule(string identifier)
    {
        ModuleActivationFailure ignored;
        return activateModule(identifier, ignored);
    }

    /// Activates `identifier` and its dependencies; on failure `failure` holds the dependency path
    /// to the module or requirement that failed.
    ModuleActivationStatus activateModule(string identifier, out ModuleActivationFailure failure)
    {
        if ((identifier in activeInstances) !is null)
            return ModuleActivationStatus.alreadyActive;

        ModuleResolution resolution = resolve(identifier);
        if (resolution.status != ModuleActivationStatus.success)
        {
            failure.status = resolution.status;
            failure.dependencyPath = resolution.failurePath.length != 0
                ? resolution.failurePath : [identifier];
            return resolution.status;
        }

        string[] created;
        foreach (moduleIdentifier; resolution.initializationOrder)
        {
            if ((moduleIdentifier in activeInstances) !is null)
                continue;
            ModuleDescriptor* descriptor = moduleIdentifier in descriptors;
            EngineModule instance = descriptor.instanceFactory !is null
                ? descriptor.instanceFactory()
                : descriptor.factory();
            if (instance is null)
            {
                rollback(created);
                failure.status = ModuleActivationStatus.factoryFailed;
                failure.dependencyPath = moduleIdentifier == identifier
                    ? [identifier] : [identifier, moduleIdentifier];
                return failure.status;
            }
            activeInstances[moduleIdentifier] = instance;
            created ~= moduleIdentifier;

            ModuleLifecycle lifecycle = cast(ModuleLifecycle) instance;
            if (lifecycle !is null)
            {
                if (!lifecycle.initializeModule() || !lifecycle.startModule())
                {
                    rollback(created);
                    failure.status = ModuleActivationStatus.initializationFailed;
                    failure.dependencyPath = moduleIdentifier == identifier
                        ? [identifier] : [identifier, moduleIdentifier];
                    return failure.status;
                }
            }
        }
        return ModuleActivationStatus.success;
    }

    private void rollback(string[] created)
    {
        foreach_reverse (moduleIdentifier; created)
        {
            EngineModule* instance = moduleIdentifier in activeInstances;
            if (instance !is null)
            {
                ModuleLifecycle lifecycle = cast(ModuleLifecycle) *instance;
                if (lifecycle !is null)
                {
                    lifecycle.shutdownModule();
                    lifecycle.destroyModule();
                }
                activeInstances.remove(moduleIdentifier);
            }
        }
    }

    ModuleActivationStatus deactivateModule(string identifier)
    {
        if ((identifier in activeInstances) is null)
            return ModuleActivationStatus.moduleNotFound;

        foreach (registeredIdentifier; identifiers)
        {
            ModuleDescriptor descriptor = descriptors[registeredIdentifier];
            foreach (dependency; descriptor.requiredDependencies)
                if (dependency == identifier && (registeredIdentifier in activeInstances) !is null)
                    return ModuleActivationStatus.dependentsActive;
            foreach (dependency; descriptor.optionalDependencies)
                if (dependency == identifier && (registeredIdentifier in activeInstances) !is null)
                    return ModuleActivationStatus.dependentsActive;
            foreach (requirement; descriptor.dependencyRequirements)
                if (requirement.required && requirement.identifier == identifier &&
                    (registeredIdentifier in activeInstances) !is null)
                    return ModuleActivationStatus.dependentsActive;
        }

        size_t* resources = identifier in domainResourceCounts;
        if (resources !is null && *resources != 0)
            return ModuleActivationStatus.domainDependenciesActive;

        if (typeRegistry !is null)
        {
            foreach (typeDesc; typeRegistry.findByModule(identifier))
            {
                if (!typeRegistry.canUnregister(typeDesc.identifier))
                {
                    return ModuleActivationStatus.domainDependenciesActive;
                }
            }
        }

        EngineModule* instance = identifier in activeInstances;
        ModuleLifecycle lifecycle = cast(ModuleLifecycle) *instance;
        if (lifecycle !is null)
        {
            lifecycle.shutdownModule();
            lifecycle.destroyModule();
        }
        if (typeRegistry !is null)
        {
            typeRegistry.unregisterModule(identifier);
        }
        activeInstances.remove(identifier);
        return ModuleActivationStatus.success;
    }

    bool executeActiveModules(ulong deltaNanoseconds)
    {
        foreach (identifier; activeModuleIdentifiers())
        {
            EngineModule* instance = identifier in activeInstances;
            if (instance !is null)
            {
                ModuleLifecycle lifecycle = cast(ModuleLifecycle) *instance;
                if (lifecycle !is null && !lifecycle.executeModule(deltaNanoseconds))
                {
                    return false;
                }
            }
        }
        return true;
    }

    void deactivateAll()
    {
        string[] ordered = activeModuleIdentifiers();
        foreach_reverse (identifier; ordered)
        {
            deactivateModule(identifier);
        }
    }

    void retainDomainResource(string moduleIdentifier)
    {
        ++domainResourceCounts[moduleIdentifier];
    }

    void releaseDomainResource(string moduleIdentifier)
    {
        size_t* resources = moduleIdentifier in domainResourceCounts;
        if (resources !is null && *resources > 0) --*resources;
    }

    bool moduleIsActive(string identifier)
    {
        return (identifier in activeInstances) !is null;
    }

    EngineModule activeModule(string identifier)
    {
        EngineModule* found = identifier in activeInstances;
        return found is null ? null : *found;
    }

    string[] activeModuleIdentifiers()
    {
        string[] result;
        foreach (identifier; identifiers)
            if ((identifier in activeInstances) !is null)
                result ~= identifier;

        string[] ordered;
        bool[string] visited;
        foreach (identifier; result)
            appendOrder(identifier, visited, ordered);
        return ordered;
    }

    private void appendOrder(string identifier, ref bool[string] visited, ref string[] ordered)
    {
        if ((identifier in visited) !is null) return;
        ModuleDescriptor* descriptor = identifier in descriptors;
        if (descriptor is null) return;
        foreach (dependency; descriptor.requiredDependencies)
            appendOrder(dependency, visited, ordered);
        foreach (dependency; descriptor.optionalDependencies)
            if ((dependency in activeInstances) !is null)
                appendOrder(dependency, visited, ordered);
        foreach (requirement; descriptor.dependencyRequirements)
            if (requirement.required && requirement.identifier.length != 0)
                appendOrder(requirement.identifier, visited, ordered);
        visited[identifier] = true;
        ordered ~= identifier;
    }
}

ModuleRegistrationStatus discoverModules(ModuleRegistry registry, ModuleDiscovery discovery)
{
    if (registry is null || discovery is null)
        return ModuleRegistrationStatus.discoveryFailed;
    foreach (descriptor; discovery.discoverDescriptors())
    {
        ModuleRegistrationStatus status = registry.registerDescriptor(descriptor);
        if (status != ModuleRegistrationStatus.success)
            return status;
    }
    return ModuleRegistrationStatus.success;
}
