// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.type_registry;

import bluelava.core.types;
import std.string : toStringz;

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
                if (!property.readable)
                {
                    return TypeRegistrationStatus.propertyNotFound;
                }
                if (property.read is null)
                {
                    if (property.nativeRead is null)
                    {
                        return TypeRegistrationStatus.propertyNotFound;
                    }
                    NativePropertyValue nativeVal;
                    if (property.nativeRead(instance,
                        toStringz(property.identifier), &nativeVal) == 0)
                    {
                        return TypeRegistrationStatus.invalidInstance;
                    }
                    value.kind = cast(PropertyValueKind) nativeVal.kind;
                    value.booleanValue = nativeVal.boolean_value;
                    value.signedValue = nativeVal.signed_value;
                    value.unsignedValue = nativeVal.unsigned_value;
                    value.floatingValue = nativeVal.floating_value;
                    value.stringValue = fromCString(nativeVal.string_value);
                    return TypeRegistrationStatus.success;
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
                if (!property.writable || (property.write is null && property.nativeWrite is null))
                {
                    return TypeRegistrationStatus.readOnlyProperty;
                }
                if (value.kind != property.valueKind)
                {
                    return TypeRegistrationStatus.invalidValue;
                }
                double numericCompare = value.floatingValue;
                if (value.kind == PropertyValueKind.signedInteger)
                {
                    numericCompare = cast(double) value.signedValue;
                }
                else if (value.kind == PropertyValueKind.unsignedInteger)
                {
                    numericCompare = cast(double) value.unsignedValue;
                }
                if (property.hasMinimum && numericCompare < property.minimum)
                {
                    return TypeRegistrationStatus.validationFailed;
                }
                if (property.hasMaximum && numericCompare > property.maximum)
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
                    NativePropertyValue nativeVal;
                    nativeVal.kind = cast(uint) value.kind;
                    nativeVal.boolean_value = value.booleanValue;
                    nativeVal.signed_value = value.signedValue;
                    nativeVal.unsigned_value = value.unsignedValue;
                    nativeVal.floating_value = value.floatingValue;
                    nativeVal.string_value = value.stringValue is null
                        ? null : toStringz(value.stringValue);
                    if (property.nativeValidate !is null &&
                        property.nativeValidate(instance, &nativeVal) == 0)
                    {
                        return TypeRegistrationStatus.validationFailed;
                    }
                    return property.nativeWrite(instance,
                        toStringz(property.identifier), &nativeVal) != 0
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

    TypeRegistrationStatus serializeType(string typeIdentifier, const(void)* instance,
        out PropertyValue serialized)
    {
        TypeDescriptor* descriptor = typeIdentifier in descriptors;
        if (descriptor is null) return TypeRegistrationStatus.typeNotFound;
        if (instance is null) return TypeRegistrationStatus.invalidInstance;
        if (descriptor.serialize is null) return TypeRegistrationStatus.propertyNotFound;
        return descriptor.serialize(instance, serialized)
            ? TypeRegistrationStatus.success
            : TypeRegistrationStatus.invalidValue;
    }

    TypeRegistrationStatus deserializeType(string typeIdentifier, void* instance,
        const PropertyValue serialized)
    {
        TypeDescriptor* descriptor = typeIdentifier in descriptors;
        if (descriptor is null) return TypeRegistrationStatus.typeNotFound;
        if (instance is null) return TypeRegistrationStatus.invalidInstance;
        if (descriptor.deserialize is null) return TypeRegistrationStatus.propertyNotFound;
        return descriptor.deserialize(instance, serialized)
            ? TypeRegistrationStatus.success
            : TypeRegistrationStatus.validationFailed;
    }

    TypeRegistrationStatus registerNative(const NativeTypeDescriptor nativeDescriptor)
    {
        if (nativeDescriptor.structure_size != 0 &&
            nativeDescriptor.structure_size != NativeTypeDescriptor.sizeof)
        {
            return TypeRegistrationStatus.invalidDescriptor;
        }
        string identifier = fromCString(nativeDescriptor.identifier);
        string moduleIdentifier = fromCString(nativeDescriptor.owning_module);
        if (!validIdentifier(identifier) || !validIdentifier(moduleIdentifier))
        {
            return TypeRegistrationStatus.invalidDescriptor;
        }

        TypeDescriptor descriptor;
        descriptor.identifier = identifier;
        descriptor.displayName = fromCString(nativeDescriptor.display_name);
        descriptor.owningModule = moduleIdentifier;
        descriptor.category = cast(TypeCategory) nativeDescriptor.category;
        descriptor.typeVersion = nativeDescriptor.type_version;
        descriptor.size = nativeDescriptor.size;
        descriptor.alignment = nativeDescriptor.alignment;

        if (nativeDescriptor.property_count > 0 && nativeDescriptor.properties is null)
        {
            return TypeRegistrationStatus.invalidDescriptor;
        }

        foreach (index; 0 .. nativeDescriptor.property_count)
        {
            const(NativePropertyDescriptor)* nativeProperty =
                nativeDescriptor.properties + index;
            PropertyDescriptor property;
            property.identifier = fromCString(nativeProperty.identifier);
            property.name = fromCString(nativeProperty.name);
            property.valueKind = cast(PropertyValueKind) nativeProperty.value_kind;
            property.size = nativeProperty.size;
            property.alignment = nativeProperty.alignment;
            property.readable = nativeProperty.readable;
            property.writable = nativeProperty.writable;
            property.editable = nativeProperty.editable;
            property.hasMinimum = nativeProperty.has_minimum;
            property.minimum = nativeProperty.minimum;
            property.hasMaximum = nativeProperty.has_maximum;
            property.maximum = nativeProperty.maximum;
            property.nativeRead = nativeDescriptor.read;
            property.nativeWrite = nativeDescriptor.write;
            property.nativeValidate = nativeDescriptor.validate;
            descriptor.properties ~= property;
        }

        return registerDescriptor(descriptor);
    }
}
