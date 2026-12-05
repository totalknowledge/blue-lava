// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.domain_test;

import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.modules;

private final class TestDomainModule : EngineModule, DomainModule
{
    ulong initialized;
    ulong starts;
    ulong pauses;
    ulong resumes;
    ulong stops;
    ulong destroys;
    ulong fixedUpdates;
    ulong variableUpdates;

    bool initializeDomain(void* domain)
    {
        ++initialized;
        return true;
    }

    bool startDomain(void* domain)
    {
        ++starts;
        return true;
    }

    bool pauseDomain(void* domain)
    {
        ++pauses;
        return true;
    }

    bool resumeDomain(void* domain)
    {
        ++resumes;
        return true;
    }

    bool stopDomain(void* domain)
    {
        ++stops;
        return true;
    }

    void destroyDomain(void* domain)
    {
        ++destroys;
    }

    bool fixedUpdateDomain(void* domain, ulong deltaNanoseconds)
    {
        fixedUpdates += deltaNanoseconds;
        return true;
    }

    bool variableUpdateDomain(void* domain, ulong deltaNanoseconds)
    {
        variableUpdates += deltaNanoseconds;
        return true;
    }
}

private TestDomainModule testModuleInstance;

private EngineModule testDomainModuleFactory()
{
    testModuleInstance = new TestDomainModule();
    return testModuleInstance;
}

private DomainConfig manualConfig(string identifier)
{
    DomainConfig config;
    config.identifier = identifier;
    config.name = identifier;
    config.description = "Headless test domain";
    config.stepMode = DomainStepMode.manual;
    config.timeScale = 1.0;
    config.fixedDeltaNanoseconds = 10;
    config.updateIntervalNanoseconds = 10;
    return config;
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    assert(context !is null);

    DomainConfig firstConfig = manualConfig("bluelava.test.domain.one");
    Domain first;
    assert(context.domains().create(firstConfig, first) == DomainStatus.success);
    assert(context.domains().count() == 1);
    assert(first.id() != 0);

    DomainConfig secondConfig = manualConfig("bluelava.test.domain.two");
    secondConfig.timeScale = 2.0;
    Domain second;
    assert(context.domains().create(secondConfig, second) == DomainStatus.success);
    assert(context.domains().count() == 2);

    assert(context.domains().lookup("bluelava.test.domain.one", first));
    assert(context.domains().enumerate().length == 2);

    Domain duplicate;
    assert(context.domains().create(firstConfig, duplicate) ==
        DomainStatus.duplicateIdentifier);

    Domain invalid;
    DomainConfig invalidConfig = manualConfig("");
    assert(context.domains().create(invalidConfig, invalid) ==
        DomainStatus.invalidConfiguration);

    assert(first.start() == DomainStatus.success);
    assert(second.start() == DomainStatus.success);
    assert(first.advanceManual(100) == 100);
    assert(second.advanceManual(100) == 200);
    assert(first.elapsedSimulationNanoseconds() == 100);
    assert(second.elapsedSimulationNanoseconds() == 200);

    assert(first.pause() == DomainStatus.success);
    assert(first.advanceManual(100) == 0);
    assert(second.advanceManual(100) == 200);
    assert(first.resume() == DomainStatus.success);

    assert(context.domains().destroy("bluelava.test.domain.one") ==
        DomainStatus.success);
    assert(context.domains().count() == 1);
    assert(second.state() == DomainLifecycleState.running);
    assert(context.domains().destroy("missing") == DomainStatus.domainNotFound);

    context.destroy();
}

unittest
{
    EngineContext firstContext = EngineContext.create(EngineConfig.init);
    EngineContext secondContext = EngineContext.create(EngineConfig.init);
    assert(firstContext !is null);
    assert(secondContext !is null);
    assert(firstContext.domains() !is secondContext.domains());

    DomainConfig config = manualConfig("bluelava.test.independent");
    Domain firstDomain;
    Domain secondDomain;
    assert(firstContext.domains().create(config, firstDomain) ==
        DomainStatus.success);
    assert(secondContext.domains().create(config, secondDomain) ==
        DomainStatus.success);
    assert(firstDomain.id() == secondDomain.id());

    firstContext.destroy();
    assert(secondContext.domains().count() == 1);
    assert(secondContext.domains().lookup(config.identifier, secondDomain));
    secondContext.destroy();
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    ModuleDescriptor descriptor;
    descriptor.identifier = "bluelava.test.domain-module";
    descriptor.displayName = "Domain Test Module";
    descriptor.description = "Exercises domain module lifecycle";
    descriptor.semanticVersion = ModuleVersion(1, 0, 0);
    descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    descriptor.requiredDependencies = null;
    descriptor.providedCapabilities = ["domain-test"];
    descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
    descriptor.factory = &testDomainModuleFactory;

    assert(context.modules().registerDescriptor(descriptor) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(descriptor.identifier) ==
        ModuleActivationStatus.success);

    DomainConfig config = manualConfig("bluelava.test.module-domain");
    Domain domain;
    assert(context.domains().create(config, domain) == DomainStatus.success);
    assert(domain.start() == DomainStatus.success);

    DomainModule activeModule = cast(DomainModule) testModuleInstance;
    assert(activeModule !is null);
    assert(testModuleInstance.initialized == 1);
    assert(testModuleInstance.starts == 1);

    domain.setModuleStateValue(descriptor.identifier, cast(void*) testModuleInstance);
    assert(domain.moduleStateValue(descriptor.identifier) !is null);

    assert(domain.pause() == DomainStatus.success);
    assert(testModuleInstance.pauses == 1);
    assert(domain.resume() == DomainStatus.success);
    assert(testModuleInstance.resumes == 1);

    assert(context.modules().deactivateModule(descriptor.identifier) ==
        ModuleActivationStatus.domainDependenciesActive);
    assert(domain.stop() == DomainStatus.success);
    assert(testModuleInstance.stops == 1);
    assert(testModuleInstance.destroys == 1);

    assert(context.modules().deactivateModule(descriptor.identifier) ==
        ModuleActivationStatus.success);
    context.destroy();
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    ModuleDescriptor dependency;
    dependency.identifier = "bluelava.test.domain-dependency";
    dependency.displayName = "Dependency";
    dependency.description = "Required domain module dependency";
    dependency.semanticVersion = ModuleVersion(1, 0, 0);
    dependency.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
    dependency.providedCapabilities = ["domain-dependency"];
    dependency.executionEnvironments = [ModuleExecutionEnvironment.headless];
    dependency.factory = &testDomainModuleFactory;

    ModuleDescriptor dependent = dependency;
    dependent.identifier = "bluelava.test.domain-dependent";
    dependent.displayName = "Dependent";
    dependent.description = "Domain module with a required dependency";
    dependent.requiredDependencies = [dependency.identifier];

    assert(context.modules().registerDescriptor(dependency) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().registerDescriptor(dependent) ==
        ModuleRegistrationStatus.success);
    assert(context.modules().activateModule(dependent.identifier) ==
        ModuleActivationStatus.success);
    assert(context.modules().moduleIsActive(dependency.identifier));

    assert(context.modules().deactivateModule(dependency.identifier) ==
        ModuleActivationStatus.dependentsActive);

    assert(context.modules().deactivateModule(dependent.identifier) ==
        ModuleActivationStatus.success);
    assert(context.modules().deactivateModule(dependency.identifier) ==
        ModuleActivationStatus.success);
    context.destroy();
}

unittest
{
    EngineContext context = EngineContext.create(EngineConfig.init);
    DomainConfig fixed = manualConfig("bluelava.test.fixed");
    fixed.stepMode = DomainStepMode.fixed;
    fixed.fixedDeltaNanoseconds = 10;

    Domain fixedDomain;
    assert(context.domains().create(fixed, fixedDomain) == DomainStatus.success);
    assert(fixedDomain.start() == DomainStatus.success);
    assert(fixedDomain.advanceRealTime(25) == 2);
    assert(fixedDomain.elapsedSimulationNanoseconds() == 20);

    assert(fixedDomain.pause() == DomainStatus.success);
    assert(fixedDomain.advanceRealTime(100) == 0);
    assert(fixedDomain.resume() == DomainStatus.success);
    assert(fixedDomain.advanceRealTime(10) == 1);

    context.destroy();
}

// Destroying a domain, explicitly or through EngineContext.destroy(), emits one
// DomainDestroyedEvent carrying the context and the domain's stable identifier.
unittest
{
    import bluelava.sulfur.native;

    static DomainDestroyedEvent[] received;
    extern(C) static sulfur_event_flow recordDestroyed(const(void)* payload, void* user)
    {
        received ~= *cast(const(DomainDestroyedEvent)*) payload;
        return sulfur_event_flow.SULFUR_EVENT_CONTINUE;
    }

    received = null;
    EngineContext context = EngineContext.create(EngineConfig.init);
    sulfur_event_subscription subscription;
    assert(context.registerEvent(&domainDestroyedEventType, 0, &recordDestroyed, null,
        &subscription) == SULFUR_STATUS_SUCCESS);

    Domain stopped;
    Domain running;
    assert(context.domains().create(manualConfig("bluelava.test.destroyed.stopped"), stopped) ==
        DomainStatus.success);
    assert(context.domains().create(manualConfig("bluelava.test.destroyed.running"), running) ==
        DomainStatus.success);
    assert(running.start() == DomainStatus.success);

    assert(context.domains().destroy("bluelava.test.destroyed.stopped") == DomainStatus.success);
    assert(received.length == 1);
    assert(received[0].contextIdentifier == context.id());
    assert(received[0].domainIdentifier == stopped.id());
    assert(stopped.destroy() == DomainStatus.success);
    assert(received.length == 1);

    context.destroy();
    assert(received.length == 2);
    assert(received[1].domainIdentifier == running.id());
}
