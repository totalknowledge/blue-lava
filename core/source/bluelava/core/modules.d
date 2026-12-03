// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.modules;

/// Identifies an application environment supported by a module.
enum ModuleExecutionEnvironment
{
    client,
    server,
    headless,
    designer,
    sharedEnvironment,
}

/// Semantic module version.
struct ModuleVersion
{
    uint major;
    uint minor;
    uint patch;

    bool isValid() const
    {
        return major != 0 || minor != 0 || patch != 0;
    }

    bool isLessThan(const ModuleVersion other) const
    {
        if (major != other.major)
        {
            return major < other.major;
        }
        if (minor != other.minor)
        {
            return minor < other.minor;
        }
        return patch < other.patch;
    }

    bool isEqualTo(const ModuleVersion other) const
    {
        return major == other.major && minor == other.minor && patch == other.patch;
    }
}

/// Inclusive engine compatibility range.
struct ModuleEngineCompatibility
{
    ModuleVersion minimum;
    ModuleVersion maximum;

    bool accepts(const ModuleVersion engineVersion) const
    {
        if (engineVersion.isLessThan(minimum))
        {
            return false;
        }
        if (maximum.major != 0 || maximum.minor != 0 || maximum.patch != 0)
        {
            if (maximum.isLessThan(engineVersion))
            {
                return false;
            }
        }
        return true;
    }
}

/// Marker interface for a module instance created by a descriptor factory.
interface EngineModule
{
}

/// Module factories are functions only. Calling them is explicitly a separate
/// operation from descriptor registration and discovery.
alias ModuleFactory = EngineModule function();

/// Stable metadata describing an engine capability module.
struct ModuleDescriptor
{
    string identifier;
    string displayName;
    string description;
    ModuleVersion semanticVersion;
    ModuleEngineCompatibility engineCompatibility;
    string[] requiredDependencies;
    string[] optionalDependencies;
    string[] providedCapabilities;
    ModuleExecutionEnvironment[] executionEnvironments;
    ModuleFactory factory;
}

/// Result of registry operations.
enum ModuleRegistrationStatus
{
    success,
    invalidDescriptor,
    duplicateIdentifier,
    discoveryFailed,
}

private bool containsString(const string[] values, string value)
{
    foreach (item; values)
    {
        if (item == value)
        {
            return true;
        }
    }
    return false;
}

private bool validIdentifier(string identifier)
{
    if (identifier.length == 0)
    {
        return false;
    }
    foreach (character; identifier)
    {
        if (character == ' ' || character == '\t' || character == '\n' || character == '\r')
        {
            return false;
        }
    }
    return true;
}

/// Validates descriptor metadata without invoking the module factory.
bool validateModuleDescriptor(const ModuleDescriptor descriptor)
{
    if (!validIdentifier(descriptor.identifier) ||
        descriptor.displayName.length == 0 ||
        descriptor.description.length == 0)
    {
        return false;
    }

    if (!descriptor.semanticVersion.isValid())
    {
        return false;
    }

    if (!descriptor.engineCompatibility.accepts(descriptor.semanticVersion))
    {
        return false;
    }

    if (descriptor.executionEnvironments.length == 0 ||
        descriptor.providedCapabilities.length == 0 ||
        descriptor.factory is null)
    {
        return false;
    }

    foreach (dependency; descriptor.requiredDependencies)
    {
        if (!validIdentifier(dependency) ||
            containsString(descriptor.optionalDependencies, dependency))
        {
            return false;
        }
    }

    foreach (dependency; descriptor.optionalDependencies)
    {
        if (!validIdentifier(dependency))
        {
            return false;
        }
    }

    foreach (capability; descriptor.providedCapabilities)
    {
        if (capability.length == 0)
        {
            return false;
        }
    }

    foreach (environment; descriptor.executionEnvironments)
    {
        if (environment < ModuleExecutionEnvironment.client ||
            environment > ModuleExecutionEnvironment.sharedEnvironment)
        {
            return false;
        }
    }

    return true;
}

/// Engine-context-owned registry. It stores descriptors only and never calls factories.
final class ModuleRegistry
{
    private ModuleDescriptor[string] descriptors;
    private string[] identifiers;
    private EngineModule[string] activeInstances;
    private size_t[string] domainResourceCounts;
    private ModuleVersion engineVersion = ModuleVersion(0, 1, 0);
    private bool[string] activationStack;

    /// Explicitly registers one built-in or statically linked module descriptor.
    ModuleRegistrationStatus registerDescriptor(ModuleDescriptor descriptor)
    {
        if (!validateModuleDescriptor(descriptor) ||
            !descriptor.engineCompatibility.accepts(engineVersion))
        {
            return ModuleRegistrationStatus.invalidDescriptor;
        }

        if ((descriptor.identifier in descriptors) !is null)
        {
            return ModuleRegistrationStatus.duplicateIdentifier;
        }

        descriptors[descriptor.identifier] = descriptor;
        identifiers ~= descriptor.identifier;
        return ModuleRegistrationStatus.success;
    }

    /// Looks up descriptor metadata without creating a module instance.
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

    /// Enumerates descriptor metadata in registration order.
    ModuleDescriptor[] enumerate()
    {
        ModuleDescriptor[] result;
        foreach (identifier; identifiers)
        {
            result ~= descriptors[identifier];
        }
        return result;
    }

    /// Finds descriptors that provide the requested capability.
    ModuleDescriptor[] findByCapability(string capability)
    {
        ModuleDescriptor[] result;
        foreach (identifier; identifiers)
        {
            ModuleDescriptor descriptor = descriptors[identifier];
            if (containsString(descriptor.providedCapabilities, capability))
            {
                result ~= descriptor;
            }
        }
        return result;
    }

    /// Finds descriptors that support the requested execution environment.
    ModuleDescriptor[] findByExecutionEnvironment(ModuleExecutionEnvironment environment)
    {
        ModuleDescriptor[] result;
        foreach (identifier; identifiers)
        {
            ModuleDescriptor descriptor = descriptors[identifier];
            foreach (supported; descriptor.executionEnvironments)
            {
                if (supported == environment)
                {
                    result ~= descriptor;
                    break;
                }
            }
        }
        return result;
    }

    /// Registration count for diagnostics and tests.
    size_t count()
    {
        return identifiers.length;
    }

    private ModuleActivationStatus activateOne(string identifier)
    {
        ModuleDescriptor* found = identifier in descriptors;
        if (found is null)
        {
            return ModuleActivationStatus.moduleNotFound;
        }
        if ((identifier in activeInstances) !is null)
        {
            return ModuleActivationStatus.alreadyActive;
        }
        if ((identifier in activationStack) !is null)
        {
            return ModuleActivationStatus.invalidDependency;
        }
        activationStack[identifier] = true;
        foreach (dependency; found.requiredDependencies)
        {
            if ((dependency in descriptors) is null)
            {
                activationStack.remove(identifier);
                return ModuleActivationStatus.invalidDependency;
            }
            if ((dependency in activeInstances) is null)
            {
                ModuleActivationStatus status = activateOne(dependency);
                if (status != ModuleActivationStatus.success)
                {
                    activationStack.remove(identifier);
                    return status;
                }
            }
        }
        EngineModule instance = found.factory();
        activationStack.remove(identifier);
        if (instance is null)
        {
            return ModuleActivationStatus.factoryFailed;
        }
        activeInstances[identifier] = instance;
        return ModuleActivationStatus.success;
    }

    /// Activates a module and all of its registered required dependencies.
    ModuleActivationStatus activateModule(string identifier)
    {
        if ((identifier in activeInstances) !is null)
        {
            return ModuleActivationStatus.alreadyActive;
        }
        bool[string] before;
        foreach (registeredIdentifier; identifiers)
        {
            if ((registeredIdentifier in activeInstances) !is null)
            {
                before[registeredIdentifier] = true;
            }
        }
        ModuleActivationStatus status = activateOne(identifier);
        if (status != ModuleActivationStatus.success)
        {
            foreach (registeredIdentifier; identifiers)
            {
                if ((registeredIdentifier in activeInstances) !is null &&
                    (registeredIdentifier in before) is null)
                {
                    activeInstances.remove(registeredIdentifier);
                }
            }
            activationStack = null;
        }
        return status;
    }

    /// Releases an active module only when no dependents or domain resources remain.
    ModuleActivationStatus deactivateModule(string identifier)
    {
        if ((identifier in activeInstances) is null)
        {
            return ModuleActivationStatus.moduleNotFound;
        }
        foreach (registeredIdentifier; identifiers)
        {
            ModuleDescriptor descriptor = descriptors[registeredIdentifier];
            foreach (dependency; descriptor.requiredDependencies)
            {
                if (dependency == identifier &&
                    (registeredIdentifier in activeInstances) !is null)
                {
                    return ModuleActivationStatus.dependentsActive;
                }
            }
        }
        auto resources = identifier in domainResourceCounts;
        if (resources !is null && *resources != 0)
        {
            return ModuleActivationStatus.domainDependenciesActive;
        }
        activeInstances.remove(identifier);
        return ModuleActivationStatus.success;
    }

    /// Retains module-owned resources for one domain lifecycle.
    void retainDomainResource(string moduleIdentifier)
    {
        ++domainResourceCounts[moduleIdentifier];
    }

    /// Releases module-owned resources for one domain lifecycle.
    void releaseDomainResource(string moduleIdentifier)
    {
        auto resources = moduleIdentifier in domainResourceCounts;
        if (resources !is null && *resources > 0)
        {
            --*resources;
        }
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

    /// Returns active module instances in dependency-safe initialization order.
    string[] activeModuleIdentifiers()
    {
        string[] result;
        bool[string] visited;
        foreach (identifier; identifiers)
        {
            if ((identifier in activeInstances) !is null)
            {
                appendInitializationOrder(identifier, visited, result);
            }
        }
        return result;
    }

    private void appendInitializationOrder(string identifier,
        ref bool[string] visited, ref string[] result)
    {
        if ((identifier in visited) !is null ||
            (identifier in activeInstances) is null)
        {
            return;
        }
        visited[identifier] = true;
        ModuleDescriptor descriptor = descriptors[identifier];
        foreach (dependency; descriptor.requiredDependencies)
        {
            appendInitializationOrder(dependency, visited, result);
        }
        result ~= identifier;
    }

    ModuleVersion actualEngineVersion()
    {
        return engineVersion;
    }

    void setEngineVersion(ModuleVersion engineCompatibilityVersion)
    {
        engineVersion = engineCompatibilityVersion;
    }
}

/// Metadata-only discovery provider. Implementations must not initialize modules.
interface ModuleDiscovery
{
    ModuleDescriptor[] discoverDescriptors();
}

/// Discovers metadata supplied by an explicit provider and registers it.
ModuleRegistrationStatus discoverModules(ModuleRegistry registry, ModuleDiscovery discovery)
{
    if (registry is null || discovery is null)
    {
        return ModuleRegistrationStatus.discoveryFailed;
    }

    ModuleDescriptor[] descriptors = discovery.discoverDescriptors();
    foreach (descriptor; descriptors)
    {
        ModuleRegistrationStatus status = registry.registerDescriptor(descriptor);
        if (status != ModuleRegistrationStatus.success)
        {
            return status;
        }
    }
    return ModuleRegistrationStatus.success;
}

private static size_t factoryCallCount;

private final class TestModule : EngineModule
{
}

private EngineModule testModuleFactory()
{
    ++factoryCallCount;
    return new TestModule();
}

private final class TestDiscovery : ModuleDiscovery
{
    ModuleDescriptor[] discoverDescriptors()
    {
        ModuleDescriptor descriptor;
        descriptor.identifier = "bluelava.test.discovered";
        descriptor.displayName = "Discovered";
        descriptor.description = "Metadata supplied by a discovery provider";
        descriptor.semanticVersion = ModuleVersion(1, 0, 0);
        descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion(1, 0, 0));
        descriptor.providedCapabilities = ["discovery"];
        descriptor.executionEnvironments = [ModuleExecutionEnvironment.designer];
        descriptor.factory = &testModuleFactory;
        return [descriptor];
    }
}

unittest
{
    ModuleVersion coreVersion = ModuleVersion(0, 1, 0);
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.rendering";
    descriptor.displayName = "Test Rendering";
    descriptor.description = "A test module descriptor";
    descriptor.semanticVersion = coreVersion;
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion(0, 2, 0));
    descriptor.requiredDependencies = ["bluelava.test.core"];
    descriptor.optionalDependencies = ["bluelava.test.audio"];
    descriptor.providedCapabilities = ["rendering", "windowing"];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.headless];
    descriptor.factory = &testModuleFactory;

    factoryCallCount = 0;
    ModuleRegistry registry = new ModuleRegistry();
    assert(registry.registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
    assert(factoryCallCount == 0);

    ModuleDescriptor found;
    assert(registry.lookup("bluelava.test.rendering", found));
    assert(found.displayName == "Test Rendering");
    assert(registry.enumerate().length == 1);
    assert(registry.findByCapability("rendering").length == 1);
    assert(registry.findByExecutionEnvironment(ModuleExecutionEnvironment.client).length == 1);
    assert(registry.findByExecutionEnvironment(ModuleExecutionEnvironment.server).length == 0);

    assert(registry.registerDescriptor(descriptor) == ModuleRegistrationStatus.duplicateIdentifier);
}

unittest
{
    ModuleRegistry registry = new ModuleRegistry();
    ModuleDescriptor invalid;
    invalid.identifier = "";
    assert(registry.registerDescriptor(invalid) == ModuleRegistrationStatus.invalidDescriptor);

    ModuleDescriptor first;
    first.identifier = "bluelava.test.first";
    first.displayName = "First";
    first.description = "First test module";
    first.semanticVersion = ModuleVersion(1, 0, 0);
    first.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    first.providedCapabilities = ["simulation"];
    first.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    first.factory = &testModuleFactory;

    assert(registry.registerDescriptor(first) == ModuleRegistrationStatus.success);

    ModuleDescriptor second = first;
    second.identifier = "bluelava.test.second";
    assert(registry.registerDescriptor(second) == ModuleRegistrationStatus.success);

    assert(registry.count() == 2);
    assert(registry.findByCapability("simulation").length == 2);

    ModuleRegistry independent = new ModuleRegistry();
    assert(independent.count() == 0);
}

unittest
{
    ModuleRegistry registry = new ModuleRegistry();
    assert(discoverModules(registry, new TestDiscovery()) == ModuleRegistrationStatus.success);
    assert(registry.count() == 1);
    assert(registry.findByCapability("discovery").length == 1);
    assert(factoryCallCount == 0);
}

/// Lifecycle interface for modules that participate in domain-owned state.
interface DomainModule
{
    bool initializeDomain(void* domain);
    bool startDomain(void* domain);
    bool pauseDomain(void* domain);
    bool resumeDomain(void* domain);
    bool stopDomain(void* domain);
    void destroyDomain(void* domain);
    bool fixedUpdateDomain(void* domain, ulong deltaNanoseconds);
    bool variableUpdateDomain(void* domain, ulong deltaNanoseconds);
}

/// Result of module activation and unloading operations.
enum ModuleActivationStatus
{
    success,
    moduleNotFound,
    alreadyActive,
    invalidDependency,
    factoryFailed,
    dependentsActive,
    domainDependenciesActive,
}

EngineModule noOpModuleFactory()
{
    return null;
}
