// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.module_capability_test;

import bluelava.core.module_descriptors;
import bluelava.core.module_registry;

private final class LifecycleLog
{
    string[] entries;
}

private final class RecordingModule : EngineModule, ModuleLifecycle
{
    private string identifier;
    private LifecycleLog log;

    this(string identifier, LifecycleLog log)
    {
        this.identifier = identifier;
        this.log = log;
    }

    bool initializeModule()
    {
        log.entries ~= "initialize " ~ identifier;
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
        log.entries ~= "shutdown " ~ identifier;
    }

    void destroyModule()
    {
    }
}

private ModuleDescriptor provider(string identifier, string[] providedCapabilities,
    LifecycleLog log)
{
    ModuleDescriptor descriptor;
    descriptor.identifier = identifier;
    descriptor.displayName = identifier;
    descriptor.description = "Capability test provider.";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.providedCapabilities = providedCapabilities;
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.client];
    descriptor.instanceFactory = () => cast(EngineModule) new RecordingModule(identifier, log);
    return descriptor;
}

private ModuleRegistry clientRegistry()
{
    ModuleRegistry registry = new ModuleRegistry();
    registry.setExecutionEnvironment(ModuleExecutionEnvironment.client);
    return registry;
}

unittest
{
    LifecycleLog log = new LifecycleLog();
    ModuleRegistry registry = clientRegistry();
    assert(registry.registerDescriptor(provider("test.window.sulfur", ["test.window"], log)) ==
        ModuleRegistrationStatus.success);
    assert(registry.registerDescriptor(provider("test.window.other", ["test.window"], log)) ==
        ModuleRegistrationStatus.success);

    assert(registry.activateCapabilities(["test.window"]) ==
        ModuleActivationStatus.ambiguousCapabilityProvider);
    assert(registry.activeModuleIdentifiers().length == 0);

    assert(!registry.selectCapabilityProvider("test.window", "test.missing"));
    assert(!registry.selectCapabilityProvider("test.ui", "test.window.other"));
    assert(!registry.selectCapabilityProvider("", "test.window.other"));
    assert(registry.selectedCapabilityProvider("test.window") is null);

    assert(registry.selectCapabilityProvider("test.window", "test.window.other"));
    assert(registry.selectedCapabilityProvider("test.window") == "test.window.other");
    assert(registry.activateCapabilities(["test.window"]) == ModuleActivationStatus.success);
    assert(registry.moduleIsActive("test.window.other"));
    assert(!registry.moduleIsActive("test.window.sulfur"));
    assert(registry.capabilityProvider("test.window") is registry.activeModule("test.window.other"));
    assert(registry.capabilityProvider("test.ui") is null);

    assert(registry.activateCapabilities(["test.window"]) == ModuleActivationStatus.success);
    assert(log.entries == ["initialize test.window.other"]);
}

unittest
{
    LifecycleLog log = new LifecycleLog();
    ModuleRegistry registry = clientRegistry();
    registry.registerDescriptor(provider("test.window.sulfur", ["test.window"], log));
    registry.registerDescriptor(provider("test.window.other", ["test.window"], log));

    ModuleDescriptor ui = provider("test.ui.sulfur", ["test.ui"], log);
    ModuleDependency windowRequirement;
    windowRequirement.capability = "test.window";
    ui.dependencyRequirements = [windowRequirement];
    registry.registerDescriptor(ui);

    assert(registry.activateCapabilities(["test.ui"]) ==
        ModuleActivationStatus.ambiguousCapabilityProvider);
    assert(registry.activeModuleIdentifiers().length == 0);

    assert(registry.selectCapabilityProvider("test.window", "test.window.sulfur"));
    assert(registry.activateCapabilities(["test.ui"]) == ModuleActivationStatus.success);
    assert(log.entries == ["initialize test.window.sulfur", "initialize test.ui.sulfur"]);

    registry.deactivateAll();
    assert(log.entries[2 .. $] == ["shutdown test.ui.sulfur", "shutdown test.window.sulfur"]);
}

unittest
{
    LifecycleLog log = new LifecycleLog();
    ModuleRegistry registry = clientRegistry();
    registry.registerDescriptor(provider("test.window.sulfur", ["test.window"], log));
    registry.registerDescriptor(provider("test.input.sulfur", ["test.input"], log));
    assert(registry.activateCapabilities(["test.input"]) == ModuleActivationStatus.success);

    assert(registry.activateCapabilities(["test.window", "test.audio"]) ==
        ModuleActivationStatus.missingRequiredDependency);
    assert(!registry.moduleIsActive("test.window.sulfur"));
    assert(registry.moduleIsActive("test.input.sulfur"));
    assert(log.entries == ["initialize test.input.sulfur", "initialize test.window.sulfur",
        "shutdown test.window.sulfur"]);
}

unittest
{
    LifecycleLog log = new LifecycleLog();
    ModuleRegistry registry = new ModuleRegistry();
    registry.registerDescriptor(provider("test.window.sulfur", ["test.window"], log));
    assert(registry.activateCapabilities(["test.window"]) ==
        ModuleActivationStatus.unsupportedExecutionEnvironment);
    assert(registry.activateCapabilities([]) == ModuleActivationStatus.success);
    assert(log.entries.length == 0);
}

// An optional dependency activates first when it can run, is skipped where its execution
// environment is unsupported, and keeps its dependent's teardown order and deactivation guard.
unittest
{
    LifecycleLog log = new LifecycleLog();
    ModuleRegistry registry = new ModuleRegistry();
    registry.setExecutionEnvironment(ModuleExecutionEnvironment.headless);
    ModuleDescriptor graphics = provider("test.graphics.sulfur", ["test.graphics"], log);
    graphics.optionalDependencies = ["test.window.sulfur"];
    graphics.executionEnvironments = [ModuleExecutionEnvironment.client,
        ModuleExecutionEnvironment.headless];
    assert(registry.registerDescriptor(graphics) == ModuleRegistrationStatus.success);
    assert(registry.registerDescriptor(provider("test.window.sulfur", ["test.window"], log)) ==
        ModuleRegistrationStatus.success);

    assert(registry.activateCapabilities(["test.graphics"]) == ModuleActivationStatus.success);
    assert(registry.activeModuleIdentifiers() == ["test.graphics.sulfur"]);
    registry.deactivateAll();

    registry.setExecutionEnvironment(ModuleExecutionEnvironment.client);
    log.entries = null;
    assert(registry.activateCapabilities(["test.graphics"]) == ModuleActivationStatus.success);
    assert(log.entries == ["initialize test.window.sulfur", "initialize test.graphics.sulfur"]);
    assert(registry.activeModuleIdentifiers() == ["test.window.sulfur", "test.graphics.sulfur"]);
    assert(registry.deactivateModule("test.window.sulfur") == ModuleActivationStatus.dependentsActive);
    registry.deactivateAll();
    assert(log.entries[2 .. $] == ["shutdown test.graphics.sulfur", "shutdown test.window.sulfur"]);
}
