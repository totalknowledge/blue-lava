// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.types_test;

import bluelava.core.types;
import bluelava.core.type_registry;

@Component("bluelava.test.health")
struct Health
{
    @Editable
    @Minimum(0)
    @Maximum(100)
    float current = 100;

    @Editable
    @Minimum(1)
    float maximum = 100;

    @Editable
    @ReadOnly
    bool invulnerable = false;

    @Property("named-count")
    int count = 7;
}

unittest
{
    TypeRegistry registry = new TypeRegistry();
    assert(registry.register!Health("bluelava.test.module") ==
        TypeRegistrationStatus.success);
    assert(registry.count() == 1);

    TypeDescriptor descriptor;
    assert(registry.lookup("bluelava.test.health", descriptor));
    assert(descriptor.owningModule == "bluelava.test.module");
    assert(descriptor.category == TypeCategory.component);
    assert(descriptor.properties.length == 4);

    void* instance = descriptor.construct();
    PropertyValue value;
    assert(registry.getProperty("bluelava.test.health", instance,
        "current", value) == TypeRegistrationStatus.success);
    assert(value.kind == PropertyValueKind.floatingPoint);
    assert(value.floatingValue == 100);

    value.floatingValue = 25;
    assert(registry.setProperty("bluelava.test.health", instance,
        "current", value) == TypeRegistrationStatus.success);
    assert(registry.getProperty("bluelava.test.health", instance,
        "current", value) == TypeRegistrationStatus.success);
    assert(value.floatingValue == 25);

    value.floatingValue = -1;
    assert(registry.setProperty("bluelava.test.health", instance,
        "current", value) == TypeRegistrationStatus.validationFailed);

    value.floatingValue = 101;
    assert(registry.setProperty("bluelava.test.health", instance,
        "current", value) == TypeRegistrationStatus.validationFailed);

    value.booleanValue = true;
    assert(registry.setProperty("bluelava.test.health", instance,
        "invulnerable", value) == TypeRegistrationStatus.readOnlyProperty);

    assert(registry.unregister("bluelava.test.health") ==
        TypeRegistrationStatus.success);
    assert(registry.count() == 0);
}

unittest
{
    TypeRegistry registry = new TypeRegistry();
    TypeDescriptor invalid = TypeDescriptor.init;
    assert(registry.registerDescriptor(invalid) ==
        TypeRegistrationStatus.invalidDescriptor);

    TypeDescriptor descriptor;
    descriptor.identifier = "bluelava.test.native";
    descriptor.displayName = "Native";
    descriptor.owningModule = "bluelava.test.c-module";
    descriptor.category = TypeCategory.structuredType;
    descriptor.size = 4;
    descriptor.alignment = 4;

    PropertyDescriptor property;
    property.identifier = "value";
    property.name = "Value";
    property.valueKind = PropertyValueKind.signedInteger;
    property.size = 4;
    property.alignment = 4;
    property.readable = true;
    property.writable = true;
    descriptor.properties = [property];

    assert(registry.registerDescriptor(descriptor) ==
        TypeRegistrationStatus.invalidDescriptor);

    property.read = (void* instance, out PropertyValue value) {
        value = PropertyValue(PropertyValueKind.signedInteger, false, 42, 0, 0, null);
        return true;
    };
    property.write = (void* instance, const PropertyValue value) { return true; };
    descriptor.properties = [property];
    assert(registry.registerDescriptor(descriptor) ==
        TypeRegistrationStatus.success);
    assert(registry.findByModule("bluelava.test.c-module").length == 1);

    assert(registry.registerDescriptor(descriptor) ==
        TypeRegistrationStatus.duplicateIdentifier);
}

unittest
{
    TypeRegistry first = new TypeRegistry();
    TypeRegistry second = new TypeRegistry();

    assert(first.register!Health("module-a") == TypeRegistrationStatus.success);
    assert(first.count() == 1);
    assert(second.count() == 0);

    assert(first.unregisterModule("module-a") == TypeRegistrationStatus.success);
    assert(first.count() == 0);

    assert(first.register!Health("module-a") == TypeRegistrationStatus.success);
    TypeDescriptor descriptor;
    assert(first.lookup("bluelava.test.health", descriptor));
    first.retainInstance("bluelava.test.health");
    assert(first.unregisterModule("module-a") == TypeRegistrationStatus.validationFailed);
    first.releaseInstance("bluelava.test.health");
    assert(first.unregisterModule("module-a") == TypeRegistrationStatus.success);
}

private @Component("test.replicated.body") @Replicated
struct ReplicatedBody
{
    @Editable @Interpolated double x = 0;
    @Editable @Replicated(PropertyReplication.ownerOnly, ReplicationDelivery.unreliable) int stamina = 10;
    @Editable @NotReplicated int secret = 0;
    @Editable @Transient int cachedPath = 0;
    @Editable @Transient @Replicated(PropertyReplication.initialOnly) int spawnSeed = 0;
    @Editable @RuntimeOnly ulong handle = 0;
}

private @Component("test.replicated.plain")
struct UnreplicatedState
{
    @Editable int value = 0;
    @Editable @Replicated(PropertyReplication.controllerOnly) int aim = 0;
}

// Replication policy is part of the type metadata: component defaults, property overrides,
// opt-outs, and transient or runtime-only properties that replicate only when explicitly allowed.
unittest
{
    TypeDescriptor body = generateTypeDescriptor!ReplicatedBody("test.mod");
    assert(body.replication == PropertyReplication.everyone);
    assert(validateTypeDescriptor(body));
    PropertyReplication[string] policies;
    ReplicationDelivery[string] deliveries;
    bool[string] interpolated;
    foreach (ref property; body.properties)
    {
        policies[property.identifier] = effectiveReplication(body, property);
        deliveries[property.identifier] = effectiveDelivery(body, property);
        interpolated[property.identifier] = property.interpolated;
    }
    assert(policies["x"] == PropertyReplication.everyone && interpolated["x"]);
    assert(policies["stamina"] == PropertyReplication.ownerOnly);
    assert(deliveries["stamina"] == ReplicationDelivery.unreliable);
    assert(deliveries["x"] == ReplicationDelivery.reliable);
    assert(policies["secret"] == PropertyReplication.none);
    assert(policies["cachedPath"] == PropertyReplication.none);
    assert(policies["spawnSeed"] == PropertyReplication.initialOnly);
    assert(policies["handle"] == PropertyReplication.none);

    TypeDescriptor plain = generateTypeDescriptor!UnreplicatedState("test.mod");
    assert(plain.replication == PropertyReplication.inherit);
    foreach (ref property; plain.properties)
    {
        assert(effectiveReplication(plain, property) == (property.identifier == "aim"
            ? PropertyReplication.controllerOnly : PropertyReplication.none));
    }

    TypeDescriptor invalid = body;
    invalid.properties = body.properties.dup;
    foreach (ref property; invalid.properties)
    {
        if (property.identifier == "stamina")
        {
            property.interpolated = true;
        }
    }
    assert(!validateTypeDescriptor(invalid));
}
