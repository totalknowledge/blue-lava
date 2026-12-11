// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.module_descriptors;

struct BlueLavaEngineVersion
{
    enum major = 0;
    enum minor = 26;
    enum patch = 1211;
}

enum ModuleExecutionEnvironment
{
    client,
    server,
    headless,
    designer,
    sharedEnvironment,
}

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
        if (major != other.major) return major < other.major;
        if (minor != other.minor) return minor < other.minor;
        return patch < other.patch;
    }

    bool isEqualTo(const ModuleVersion other) const
    {
        return major == other.major && minor == other.minor && patch == other.patch;
    }

    bool isLessOrEqual(const ModuleVersion other) const
    {
        return isEqualTo(other) || isLessThan(other);
    }
}

struct ModuleEngineCompatibility
{
    ModuleVersion minimum;
    ModuleVersion maximum;

    bool accepts(const ModuleVersion engineVersion) const
    {
        if (engineVersion.isLessThan(minimum)) return false;
        if (maximum.isValid() && maximum.isLessThan(engineVersion)) return false;
        return true;
    }
}

struct ModuleDependency
{
    string identifier;
    string capability;
    ModuleVersion minimum;
    ModuleVersion maximum;
    bool required = true;
}

interface EngineModule
{
}

alias ModuleFactory = EngineModule function();
alias ModuleInstanceFactory = EngineModule delegate();

interface ModuleLifecycle
{
    bool initializeModule();
    bool startModule();
    bool executeModule(ulong deltaNanoseconds);
    void shutdownModule();
    void destroyModule();
}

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

struct ModuleDescriptor
{
    string identifier;
    string displayName;
    string description;
    ModuleVersion semanticVersion;
    ModuleEngineCompatibility engineCompatibility;
    string[] requiredDependencies;
    string[] optionalDependencies;
    ModuleDependency[] dependencyRequirements;
    string[] requiredCapabilities;
    string[] optionalCapabilities;
    string[] providedCapabilities;
    ModuleExecutionEnvironment[] executionEnvironments;
    ModuleFactory factory;
    ModuleInstanceFactory instanceFactory;
}

enum ModuleRegistrationStatus
{
    success,
    invalidDescriptor,
    duplicateIdentifier,
    discoveryFailed,
}

private bool validIdentifier(string identifier)
{
    if (identifier.length == 0) return false;
    foreach (character; identifier)
    {
        if (character == ' ' || character == '\t' || character == '\n' || character == '\r')
            return false;
    }
    return true;
}

private bool containsString(const string[] values, string value)
{
    foreach (item; values)
        if (item == value) return true;
    return false;
}

bool validateModuleDescriptor(const ModuleDescriptor descriptor)
{
    if (!validIdentifier(descriptor.identifier) || descriptor.displayName.length == 0 ||
        descriptor.description.length == 0 || !descriptor.semanticVersion.isValid())
        return false;

    if (descriptor.executionEnvironments.length == 0 ||
        (descriptor.factory is null && descriptor.instanceFactory is null))
    {
        return false;
    }

    foreach (dependency; descriptor.requiredDependencies)
    {
        if (!validIdentifier(dependency) || containsString(descriptor.optionalDependencies, dependency))
            return false;
    }
    foreach (dependency; descriptor.optionalDependencies)
    {
        if (!validIdentifier(dependency)) return false;
    }
    foreach (dependency; descriptor.dependencyRequirements)
    {
        if (!validIdentifier(dependency.identifier) && dependency.capability.length == 0)
            return false;
        if (dependency.minimum.isValid() && dependency.maximum.isValid() &&
            dependency.maximum.isLessThan(dependency.minimum))
            return false;
    }
    foreach (capability; descriptor.requiredCapabilities)
        if (capability.length == 0) return false;
    foreach (capability; descriptor.optionalCapabilities)
        if (capability.length == 0) return false;
    foreach (capability; descriptor.providedCapabilities)
        if (capability.length == 0) return false;
    foreach (environment; descriptor.executionEnvironments)
        if (environment < ModuleExecutionEnvironment.client ||
            environment > ModuleExecutionEnvironment.sharedEnvironment)
            return false;
    return true;
}

interface ModuleDiscovery
{
    ModuleDescriptor[] discoverDescriptors();
}

EngineModule noOpModuleFactory()
{
    return null;
}
