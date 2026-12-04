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
        ModuleActivationStatus status = visit(identifier, visiting, visited, order);
        resolution.status = status;
        resolution.initializationOrder = order;
        return resolution;
    }

    private ModuleActivationStatus visit(string identifier, ref bool[string] visiting,
        ref bool[string] visited, ref string[] order)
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
            ModuleActivationStatus status = visit(dependency, visiting, visited, order);
            if (status != ModuleActivationStatus.success)
                return status;
        }

        foreach (dependency; descriptor.optionalDependencies)
        {
            if ((dependency in descriptors) !is null)
            {
                ModuleActivationStatus status = visit(dependency, visiting, visited, order);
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
                        return ModuleActivationStatus.missingRequiredDependency;
                    continue;
                }
                if (!versionAccepted(provider.semanticVersion, requirement.minimum, requirement.maximum))
                    return ModuleActivationStatus.incompatibleVersion;
                ModuleActivationStatus status = visit(requirement.identifier, visiting, visited, order);
                if (status != ModuleActivationStatus.success)
                    return status;
            }
            else
            {
                ModuleDescriptor[] providers = findByCapability(requirement.capability);
                if (providers.length == 0)
                {
                    if (requirement.required)
                        return ModuleActivationStatus.missingRequiredDependency;
                    continue;
                }
                if (providers.length > 1)
                    return ModuleActivationStatus.ambiguousCapabilityProvider;
                ModuleDescriptor provider = providers[0];
                if (!versionAccepted(provider.semanticVersion, requirement.minimum, requirement.maximum))
                    return ModuleActivationStatus.incompatibleVersion;
                ModuleActivationStatus status = visit(provider.identifier, visiting, visited, order);
                if (status != ModuleActivationStatus.success)
                    return status;
            }
        }

        visiting.remove(identifier);
        visited[identifier] = true;
        order ~= identifier;
        return ModuleActivationStatus.success;
    }

    private bool versionAccepted(ModuleVersion actual, ModuleVersion minimum, ModuleVersion maximum)
    {
        if (minimum.isValid() && actual.isLessThan(minimum)) return false;
        if (maximum.isValid() && maximum.isLessThan(actual)) return false;
        return true;
    }

    ModuleActivationStatus activateModule(string identifier)
    {
        if ((identifier in activeInstances) !is null)
            return ModuleActivationStatus.alreadyActive;

        ModuleResolution resolution = resolve(identifier);
        if (resolution.status != ModuleActivationStatus.success)
            return resolution.status;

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
                return ModuleActivationStatus.factoryFailed;
            }
            activeInstances[moduleIdentifier] = instance;
            created ~= moduleIdentifier;

            ModuleLifecycle lifecycle = cast(ModuleLifecycle) instance;
            if (lifecycle !is null)
            {
                if (!lifecycle.initializeModule())
                {
                    rollback(created);
                    return ModuleActivationStatus.initializationFailed;
                }
                if (!lifecycle.startModule())
                {
                    rollback(created);
                    return ModuleActivationStatus.initializationFailed;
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
