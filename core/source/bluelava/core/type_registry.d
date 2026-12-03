// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.type_registry;

import bluelava.core.types;

/// Engine-context-owned, in-memory registry for runtime type metadata.
final class TypeRegistry
{
    private TypeDescriptor[string] descriptors;
    private string[] identifiers;
    private size_t[string] owningModuleInstances;

    TypeRegistrationStatus registerDescriptor(TypeDescriptor descriptor)
    {
        if (!validateTypeDescriptor(descriptor))
        {
            return TypeRegistrationStatus.invalidDescriptor;
        }
        if ((descriptor.identifier in descriptors) !is null)
        {
            return TypeRegistrationStatus.duplicateIdentifier;
        }
        descriptors[descriptor.identifier] = descriptor;
        identifiers ~= descriptor.identifier;
        return TypeRegistrationStatus.success;
    }

    TypeRegistrationStatus register(T)(string owningModule)
    {
        return registerDescriptor(generateTypeDescriptor!T(owningModule));
    }

    bool lookup(string identifier, out TypeDescriptor descriptor)
    {
        TypeDescriptor* found = identifier in descriptors;
        if (found is null)
        {
            descriptor = TypeDescriptor.init;
            return false;
        }
        descriptor = *found;
        return true;
    }

    TypeDescriptor[] enumerate()
    {
        TypeDescriptor[] result;
        foreach (identifier; identifiers)
        {
            result ~= descriptors[identifier];
        }
        return result;
    }

    TypeDescriptor[] findByModule(string moduleIdentifier)
    {
        TypeDescriptor[] result;
        foreach (identifier; identifiers)
        {
            TypeDescriptor descriptor = descriptors[identifier];
            if (descriptor.owningModule == moduleIdentifier)
            {
                result ~= descriptor;
            }
        }
        return result;
    }

    size_t count()
    {
        return identifiers.length;
    }

    void retainInstance(string identifier)
    {
        if ((identifier in descriptors) !is null)
        {
            ++owningModuleInstances[identifier];
        }
    }

    void releaseInstance(string identifier)
    {
        if (auto count = identifier in owningModuleInstances)
        {
            if (*count > 0)
            {
                --*count;
            }
        }
    }

    bool canUnregister(string identifier)
    {
        auto count = identifier in owningModuleInstances;
        return count is null || *count == 0;
    }

    TypeRegistrationStatus unregister(string identifier)
    {
        if ((identifier in descriptors) is null)
        {
            return TypeRegistrationStatus.typeNotFound;
        }
        if (!canUnregister(identifier))
        {
            return TypeRegistrationStatus.validationFailed;
        }
        descriptors.remove(identifier);
        foreach (index, registered; identifiers)
        {
            if (registered == identifier)
            {
                identifiers = identifiers[0 .. index] ~ identifiers[index + 1 .. $];
                break;
            }
        }
        return TypeRegistrationStatus.success;
    }

    TypeRegistrationStatus unregisterModule(string moduleIdentifier)
    {
        string[] toRemove;
        foreach (identifier; identifiers)
        {
            TypeDescriptor descriptor = descriptors[identifier];
            if (descriptor.owningModule == moduleIdentifier)
            {
                auto instances = identifier in owningModuleInstances;
                if (instances !is null && *instances != 0)
                {
                    return TypeRegistrationStatus.validationFailed;
                }
                toRemove ~= identifier;
            }
        }
        foreach (identifier; toRemove)
        {
            unregister(identifier);
        }
        return TypeRegistrationStatus.success;
    }

    TypeRegistrationStatus getProperty(string typeIdentifier, void* instance,
        string propertyIdentifier, out PropertyValue value)
    {
        TypeDescriptor* descriptor = typeIdentifier in descriptors;
        if (descriptor is null) return TypeRegistrationStatus.typeNotFound;
        if (instance is null) return TypeRegistrationStatus.invalidInstance;
        foreach (property; descriptor.properties)
        {
            if (property.identifier == propertyIdentifier)
            {
                if (!property.readable || property.read is null)
                {
                    if (property.nativeRead is null)
                    {
                        return TypeRegistrationStatus.propertyNotFound;
                    }
                    return property.nativeRead(instance,
                        cast(const(char)*) property.identifier.ptr, &value) != 0
                        ? TypeRegistrationStatus.success
                        : TypeRegistrationStatus.invalidInstance;
                }
                return property.read(instance, value)
                    ? TypeRegistrationStatus.success
                    : TypeRegistrationStatus.invalidInstance;
            }
        }
        return TypeRegistrationStatus.propertyNotFound;
    }

    TypeRegistrationStatus setProperty(string typeIdentifier, void* instance,
        string propertyIdentifier, PropertyValue value)
    {
        TypeDescriptor* descriptor = typeIdentifier in descriptors;
        if (descriptor is null) return TypeRegistrationStatus.typeNotFound;
        if (instance is null) return TypeRegistrationStatus.invalidInstance;
        foreach (property; descriptor.properties)
        {
            if (property.identifier == propertyIdentifier)
            {
                if (!property.writable || property.write is null)
                {
                    return TypeRegistrationStatus.readOnlyProperty;
                }
                if (value.kind != property.valueKind)
                {
                    return TypeRegistrationStatus.invalidValue;
                }
                if (property.hasMinimum && value.floatingValue < property.minimum)
                {
                    return TypeRegistrationStatus.validationFailed;
                }
                if (property.hasMaximum && value.floatingValue > property.maximum)
                {
                    return TypeRegistrationStatus.validationFailed;
                }
                if (property.validate !is null &&
                    !property.validate(instance, value))
                {
                    return TypeRegistrationStatus.validationFailed;
                }
                if (property.nativeWrite !is null)
                {
                    return property.nativeWrite(instance,
                        cast(const(char)*) property.identifier.ptr, &value) != 0
                        ? TypeRegistrationStatus.success
                        : TypeRegistrationStatus.invalidValue;
                }
                return property.write(instance, value)
                    ? TypeRegistrationStatus.success
                    : TypeRegistrationStatus.invalidValue;
            }
        }
        return TypeRegistrationStatus.propertyNotFound;
    }

    TypeRegistrationStatus registerNative(NativeTypeDescriptor nativeDescriptor)
    {
        string identifier = fromCString(nativeDescriptor.identifier);
        string moduleIdentifier = fromCString(nativeDescriptor.owningModule);
        if (!validIdentifier(identifier) || !validIdentifier(moduleIdentifier))
        {
            return TypeRegistrationStatus.invalidDescriptor;
        }

        TypeDescriptor descriptor;
        descriptor.identifier = identifier;
        descriptor.displayName = fromCString(nativeDescriptor.displayName);
        descriptor.owningModule = moduleIdentifier;
        descriptor.category = cast(TypeCategory) nativeDescriptor.category;
        descriptor.typeVersion = nativeDescriptor.typeVersion;
        descriptor.size = nativeDescriptor.size;
        descriptor.alignment = nativeDescriptor.alignment;

        foreach (index; 0 .. nativeDescriptor.propertyCount)
        {
            const(NativePropertyDescriptor)* nativeProperty =
                nativeDescriptor.properties + index;
            PropertyDescriptor property;
            property.identifier = fromCString(nativeProperty.identifier);
            property.name = fromCString(nativeProperty.name);
            property.valueKind = cast(PropertyValueKind) nativeProperty.valueKind;
            property.size = nativeProperty.size;
            property.alignment = nativeProperty.alignment;
            property.readable = nativeProperty.readable;
            property.writable = nativeProperty.writable;
            property.editable = nativeProperty.editable;
            property.hasMinimum = nativeProperty.hasMinimum;
            property.minimum = nativeProperty.minimum;
            property.hasMaximum = nativeProperty.hasMaximum;
            property.maximum = nativeProperty.maximum;
            property.nativeRead = nativeDescriptor.read;
            property.nativeWrite = nativeDescriptor.write;
            property.nativeValidate = nativeDescriptor.validate;
            descriptor.properties ~= property;
        }

        return registerDescriptor(descriptor);
    }
}
