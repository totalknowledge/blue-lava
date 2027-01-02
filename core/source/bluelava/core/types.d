// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.types;

import bluelava_bindings;
import std.meta : AliasSeq;
import std.traits : FieldNameTuple, Fields, hasElaborateDestructor, isArray,
    isIntegral, isFloatingPoint, isUnsigned, isSomeString;

/// Stable, explicitly assigned category metadata.
enum TypeCategory
{
    component,
    configuration,
    resource,
    event,
    enumeration,
    structuredType,
}

/// Language-independent runtime value kinds.
enum PropertyValueKind
{
    boolean,
    signedInteger,
    unsignedInteger,
    floatingPoint,
    string,
    enumeration,
    unsupported,
    array,
    map,
    bytes,
}

/// Runtime representation passed through the generic property API.
struct PropertyValue
{
    PropertyValueKind kind;
    bool booleanValue;
    long signedValue;
    ulong unsignedValue;
    double floatingValue;
    string stringValue;
    immutable(PropertyValue)[] arrayValue;
    immutable(PropertyMapEntry)[] mapValue;
    immutable(ubyte)[] bytesValue;
}

struct PropertyMapEntry
{
    string key;
    PropertyValue value;
}

/// Persistence eligibility metadata for a registered property.
enum PropertyPersistence : uint
{
    persistent = 0,
    transient = 1,
    runtimeOnly = 2,
    reconstructedFromResource = 3,
}

/// Which participants receive a property's value from the authority. Declared beside
/// `PropertyPersistence` so one metadata definition drives persistence, replication and tooling.
enum PropertyReplication : uint
{
    /// Use the component's default (`TypeDescriptor.replication`). On a component, no default.
    inherit = 0,
    /// Never sent.
    none = 1,
    /// Sent to every participant whose interest includes the entity.
    everyone = 2,
    /// Sent only to the entity's owner (`EntityControl.owner`).
    ownerOnly = 3,
    /// Sent only to the participant that controls the entity (`EntityControl.canControl`).
    controllerOnly = 4,
    /// Sent to everyone when the entity or component first becomes visible, never updated.
    initialOnly = 5,
}

/// The channel replicated changes of a property travel on.
enum ReplicationDelivery : uint
{
    /// Ordered and reliable; every change arrives.
    reliable = 0,
    /// Unordered and unreliable; the latest value is resent until the participant acknowledges it.
    unreliable = 1,
}

/// Stable reference semantics carried by a registered property.
enum PropertyReferenceKind : uint
{
    none = 0,
    entity = 1,
    resource = 2,
}

alias PropertyRead = bool function(void* instance, out PropertyValue value);
alias PropertyWrite = bool function(void* instance, const PropertyValue value);
alias PropertyValidate = bool function(const(void)* instance,
    const PropertyValue value);
alias TypeSerialize = bool function(const(void)* instance, out PropertyValue value);
alias TypeDeserialize = bool function(void* instance, const PropertyValue value);
alias TypeConstruct = void* function();
alias TypeDestroy = void function(void* instance);
alias TypeInitPlacement = void function(void* instance);
alias TypeDestructPlacement = void function(void* instance);

struct EnumerationMember
{
    string name;
    long value;
}

struct PropertyDescriptor
{
    string identifier;
    string name;
    PropertyValueKind valueKind;
    size_t size;
    size_t alignment;
    bool readable;
    bool writable;
    bool editable;
    PropertyPersistence persistence = PropertyPersistence.persistent;
    PropertyReferenceKind referenceKind = PropertyReferenceKind.none;
    /// Replication policy; `inherit` uses the component default. See `effectiveReplication`.
    PropertyReplication replication = PropertyReplication.inherit;
    /// Channel used when `replication` is set on the property itself.
    ReplicationDelivery replicationDelivery = ReplicationDelivery.reliable;
    /// Replicas may interpolate between received values. Floating-point values and arrays of
    /// them only.
    bool interpolated;
    bool hasDefault;
    PropertyValue defaultValue;
    bool hasMinimum;
    double minimum;
    bool hasMaximum;
    double maximum;
    /// The values an enumeration property can take, in declaration order. Empty when the owner did not say.
    EnumerationMember[] members;
    PropertyRead read;
    PropertyWrite write;
    PropertyValidate validate;
    NativePropertyRead nativeRead;
    NativePropertyWrite nativeWrite;
    NativePropertyValidate nativeValidate;
}

struct TypeDescriptor
{
    string identifier;
    string displayName;
    string owningModule;
    TypeCategory category;
    uint typeVersion;
    uint schemaVersion = 1;
    size_t size;
    size_t alignment;
    PropertyDescriptor[] properties;
    /// Default replication of the type's properties. `inherit` and `none` replicate nothing
    /// unless a property opts in.
    PropertyReplication replication = PropertyReplication.inherit;
    /// Default channel for properties that inherit the type's replication.
    ReplicationDelivery replicationDelivery = ReplicationDelivery.reliable;
    TypeConstruct construct;
    TypeDestroy destroy;
    TypeInitPlacement initPlacement;
    TypeDestructPlacement destructPlacement;
    TypeSerialize serialize;
    TypeDeserialize deserialize;
}

/// D user-defined attributes.
struct Component { string identifier; }
struct Configuration { string identifier; }
/// Marks a struct as the payload of a gameplay command (`TypeCategory.event`).
struct CommandPayload { string identifier; }
struct Property { string identifier; }
struct Editable { }
struct Minimum { double value; }
struct Maximum { double value; }
struct ReadOnly { }
struct Persistent { }
struct Transient { }
struct RuntimeOnly { }
struct ReconstructedFromResource { }
struct EntityRef { }
/// Replicates a component's properties by default, or one property, with a policy and channel.
/// Placed on a `@Transient` or `@RuntimeOnly` property it explicitly allows replication.
struct Replicated
{
    PropertyReplication policy = PropertyReplication.everyone;
    ReplicationDelivery delivery = ReplicationDelivery.reliable;
}
/// Excludes a property from its component's default replication.
struct NotReplicated { }
/// Allows replicas to interpolate a replicated floating-point property.
struct Interpolated { }
struct ResourceRef { }
struct SchemaVersion { uint value; }
struct CustomSerializer
{
    TypeSerialize serialize;
    TypeDeserialize deserialize;
}
struct CustomValidation
{
    PropertyValidate operation;
}

alias NativePropertyValue = bluelava_property_value;
alias NativePropertyDescriptor = bluelava_property_descriptor;
alias NativePropertyRead = bluelava_property_read_fn;
alias NativePropertyWrite = bluelava_property_write_fn;
alias NativePropertyValidate = bluelava_property_validate_fn;
alias NativeTypeDescriptor = bluelava_type_descriptor;

public string fromCString(const(char)* value)
{
    if (value is null)
    {
        return null;
    }
    import core.stdc.string : strlen;
    return value[0 .. strlen(value)].idup;
}

/// Result of type registry operations.
enum TypeRegistrationStatus
{
    success,
    invalidDescriptor,
    duplicateIdentifier,
    typeNotFound,
    propertyNotFound,
    invalidInstance,
    readOnlyProperty,
    invalidValue,
    validationFailed,
    owningModuleNotFound,
}

public bool validIdentifier(string identifier)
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

public bool validateTypeDescriptor(const TypeDescriptor descriptor)
{
    if (!validIdentifier(descriptor.identifier) ||
        descriptor.displayName.length == 0 ||
        descriptor.owningModule.length == 0 ||
        descriptor.size == 0)
    {
        return false;
    }
    foreach (property; descriptor.properties)
    {
        if (!validIdentifier(property.identifier) || property.name.length == 0 ||
            (property.read is null && property.nativeRead is null))
        {
            return false;
        }
        if (property.writable && property.write is null && property.nativeWrite is null)
        {
            return false;
        }
        if (property.replication > PropertyReplication.max ||
            property.replicationDelivery > ReplicationDelivery.max ||
            (property.interpolated && property.valueKind != PropertyValueKind.floatingPoint &&
                property.valueKind != PropertyValueKind.array))
        {
            return false;
        }
    }
    return descriptor.replication <= PropertyReplication.max &&
        descriptor.replicationDelivery <= ReplicationDelivery.max;
}

/// The replication that applies to `property` of `type`. Properties whose value cannot be
/// represented never replicate. A policy set on the property wins, so it may explicitly allow a
/// `transient` or `runtimeOnly` property. Otherwise `transient` and `runtimeOnly` properties never
/// replicate, and the rest follow the type's default; `inherit` there means `none`.
PropertyReplication effectiveReplication(const ref TypeDescriptor type, const ref PropertyDescriptor property)
{
    if (property.valueKind == PropertyValueKind.unsupported || !property.readable)
    {
        return PropertyReplication.none;
    }
    if (property.replication != PropertyReplication.inherit)
    {
        return property.replication;
    }
    if (property.persistence == PropertyPersistence.transient ||
        property.persistence == PropertyPersistence.runtimeOnly)
    {
        return PropertyReplication.none;
    }
    return type.replication == PropertyReplication.inherit ? PropertyReplication.none : type.replication;
}

/// The channel for `property` of `type`: the property's own when it sets a policy, otherwise the
/// type's default.
ReplicationDelivery effectiveDelivery(const ref TypeDescriptor type, const ref PropertyDescriptor property)
{
    return property.replication != PropertyReplication.inherit ? property.replicationDelivery :
        type.replicationDelivery;
}

private PropertyValueKind kindOf(T)()
{
    static if (is(T == bool))
    {
        return PropertyValueKind.boolean;
    }
    else static if (is(T == enum))
    {
        return PropertyValueKind.enumeration;
    }
    else static if (isIntegral!T)
    {
        return isUnsigned!T
            ? PropertyValueKind.unsignedInteger
            : PropertyValueKind.signedInteger;
    }
    else static if (isFloatingPoint!T)
    {
        return PropertyValueKind.floatingPoint;
    }
    else static if (isSomeString!T)
    {
        return PropertyValueKind.string;
    }
    else static if (is(T == immutable(PropertyValue)[]))
    {
        return PropertyValueKind.array;
    }
    else static if (is(T == immutable(PropertyMapEntry)[]))
    {
        return PropertyValueKind.map;
    }
    else static if (is(T == immutable(ubyte)[]))
    {
        return PropertyValueKind.bytes;
    }
    else
    {
        return PropertyValueKind.unsupported;
    }
}

private bool valueKindMatches(T)(PropertyValueKind kind)
{
    return kindOf!T() == kind;
}

private void setDefault(T)(ref PropertyValue value)
{
    value.kind = kindOf!T();
    T initial = T.init;
    static if (is(T == bool))
    {
        value.booleanValue = initial;
    }
    else static if (is(T : ulong) && isUnsigned!T)
    {
        value.unsignedValue = cast(ulong) initial;
    }
    else static if (is(T : long))
    {
        value.signedValue = cast(long) initial;
    }
    else static if (isFloatingPoint!T)
    {
        value.floatingValue = cast(double) initial;
    }
    else static if (isSomeString!T)
    {
        value.stringValue = initial;
    }
    else static if (is(T == immutable(PropertyValue)[]))
        value.arrayValue = initial;
    else static if (is(T == immutable(PropertyMapEntry)[]))
        value.mapValue = initial;
    else static if (is(T == immutable(ubyte)[]))
        value.bytesValue = initial;
}

private bool readField(T, string fieldName)(void* instance, out PropertyValue value)
{
    if (instance is null)
    {
        return false;
    }
    T* typed = cast(T*) instance;
    mixin("auto field = typed." ~ fieldName ~ ";");
    value.kind = kindOf!(typeof(field))();
    static if (is(typeof(field) == bool))
    {
        value.booleanValue = field;
    }
    else static if (is(typeof(field) == enum))
    {
        static if (isUnsigned!(typeof(field)))
        {
            value.unsignedValue = cast(ulong) field;
            value.signedValue = cast(long) field;
        }
        else
        {
            value.signedValue = cast(long) field;
            value.unsignedValue = cast(ulong) field;
        }
    }
    else static if (is(typeof(field) : ulong) && isUnsigned!(typeof(field)))
    {
        value.unsignedValue = cast(ulong) field;
    }
    else static if (is(typeof(field) : long))
    {
        value.signedValue = cast(long) field;
    }
    else static if (isFloatingPoint!(typeof(field)))
    {
        value.floatingValue = cast(double) field;
    }
    else static if (isSomeString!(typeof(field)))
    {
        value.stringValue = cast(string) field;
    }
    else static if (is(typeof(field) == immutable(PropertyValue)[]))
        value.arrayValue = field;
    else static if (is(typeof(field) == immutable(PropertyMapEntry)[]))
        value.mapValue = field;
    else static if (is(typeof(field) == immutable(ubyte)[]))
        value.bytesValue = field;
    else
    {
        return false;
    }
    return true;
}

private bool writeField(T, string fieldName)(void* instance,
    const PropertyValue value)
{
    if (instance is null)
    {
        return false;
    }
    T* typed = cast(T*) instance;
    mixin("auto field = &typed." ~ fieldName ~ ";");
    static if (is(typeof(*field) == bool))
    {
        if (value.kind != PropertyValueKind.boolean) return false;
        *field = value.booleanValue;
    }
    else static if (is(typeof(*field) == enum))
    {
        if (value.kind == PropertyValueKind.enumeration)
        {
            static if (isUnsigned!(typeof(*field)))
            {
                *field = cast(typeof(*field)) (value.unsignedValue != 0 || value.signedValue == 0
                    ? value.unsignedValue
                    : cast(ulong) value.signedValue);
            }
            else
            {
                *field = cast(typeof(*field)) value.signedValue;
            }
        }
        else if (value.kind == PropertyValueKind.unsignedInteger)
        {
            *field = cast(typeof(*field)) value.unsignedValue;
        }
        else if (value.kind == PropertyValueKind.signedInteger)
        {
            *field = cast(typeof(*field)) value.signedValue;
        }
        else
        {
            return false;
        }
    }
    else static if (is(typeof(*field) : ulong) && isUnsigned!(typeof(*field)))
    {
        if (value.kind != PropertyValueKind.unsignedInteger) return false;
        *field = cast(typeof(*field)) value.unsignedValue;
    }
    else static if (is(typeof(*field) : long))
    {
        if (value.kind != PropertyValueKind.signedInteger) return false;
        *field = cast(typeof(*field)) value.signedValue;
    }
    else static if (isFloatingPoint!(typeof(*field)))
    {
        if (value.kind != PropertyValueKind.floatingPoint) return false;
        *field = cast(typeof(*field)) value.floatingValue;
    }
    else static if (isSomeString!(typeof(*field)))
    {
        if (value.kind != PropertyValueKind.string) return false;
        *field = value.stringValue;
    }
    else static if (is(typeof(*field) == immutable(PropertyValue)[]) ||
        is(typeof(*field) == immutable(PropertyMapEntry)[]) || is(typeof(*field) == immutable(ubyte)[]))
    {
        if (value.kind != kindOf!(typeof(*field))()) return false;
        static if (is(typeof(*field) == immutable(PropertyValue)[]))
            *field = value.arrayValue;
        else static if (is(typeof(*field) == immutable(PropertyMapEntry)[]))
            *field = value.mapValue;
        else
            *field = value.bytesValue;
    }
    else
    {
        return false;
    }
    return true;
}

private void* constructType(T)()
{
    return cast(void*) new T();
}

private void destroyType(T)(void* instance)
{
    (cast(void) instance);
}

private void initPlacementType(T)(void* instance)
{
    if (instance !is null)
    {
        import core.stdc.string : memcpy;
        T initial = T.init;
        memcpy(instance, &initial, T.sizeof);
    }
}

private void destructPlacementType(T)(void* instance)
{
    static if (hasElaborateDestructor!T)
    {
        if (instance !is null)
        {
            destroy!false(*cast(T*) instance);
        }
    }
    else
    {
        (cast(void) instance);
    }
}

/// Resolves the compile-time @Component identifier declared on struct T.
template componentIdentifierOf(T)
{
    private static string extractComponentId()
    {
        foreach (attribute; __traits(getAttributes, T))
        {
            static if (is(typeof(attribute) == Component))
            {
                return attribute.identifier;
            }
        }
        return null;
    }

    enum string componentIdentifierOf = extractComponentId();
    static assert(componentIdentifierOf.length != 0,
        T.stringof ~ " must declare @Component(\"identifier\")");
}

private PropertyDescriptor makeProperty(T, string fieldName)()
{
    alias Field = typeof(__traits(getMember, T, fieldName));
    PropertyDescriptor descriptor;
    descriptor.name = fieldName;
    descriptor.identifier = fieldName;
    descriptor.valueKind = kindOf!Field();
    descriptor.size = Field.sizeof;
    descriptor.alignment = Field.alignof;
    static if (is(Field == enum) && is(Field : long))
        static foreach (member; __traits(allMembers, Field))
            descriptor.members ~= EnumerationMember(member, cast(long) __traits(getMember, Field, member));

    bool isEditable;
    bool isReadOnly;
    PropertyPersistence persistence = PropertyPersistence.persistent;
    PropertyReferenceKind referenceKind = PropertyReferenceKind.none;
    PropertyValidate customValidator;
    foreach (attribute; __traits(getAttributes, __traits(getMember, T, fieldName)))
    {
        static if (is(typeof(attribute) == Editable) || is(attribute == Editable))
        {
            isEditable = true;
        }
        static if (is(typeof(attribute) == ReadOnly) || is(attribute == ReadOnly))
        {
            isReadOnly = true;
        }
        static if (is(typeof(attribute) == Persistent) || is(attribute == Persistent))
        {
            persistence = PropertyPersistence.persistent;
        }
        static if (is(typeof(attribute) == Transient) || is(attribute == Transient))
        {
            persistence = PropertyPersistence.transient;
        }
        static if (is(typeof(attribute) == RuntimeOnly) || is(attribute == RuntimeOnly))
        {
            persistence = PropertyPersistence.runtimeOnly;
        }
        static if (is(typeof(attribute) == ReconstructedFromResource) || is(attribute == ReconstructedFromResource))
        {
            persistence = PropertyPersistence.reconstructedFromResource;
        }
        static if (is(typeof(attribute) == EntityRef) || is(attribute == EntityRef))
        {
            referenceKind = PropertyReferenceKind.entity;
        }
        static if (is(typeof(attribute) == Replicated))
        {
            descriptor.replication = attribute.policy;
            descriptor.replicationDelivery = attribute.delivery;
        }
        else static if (is(attribute == Replicated))
        {
            descriptor.replication = PropertyReplication.everyone;
        }
        static if (is(typeof(attribute) == NotReplicated) || is(attribute == NotReplicated))
        {
            descriptor.replication = PropertyReplication.none;
        }
        static if (is(typeof(attribute) == Interpolated) || is(attribute == Interpolated))
        {
            descriptor.interpolated = true;
        }
        static if (is(typeof(attribute) == ResourceRef) || is(attribute == ResourceRef))
        {
            referenceKind = PropertyReferenceKind.resource;
        }
        static if (is(typeof(attribute) == Property))
        {
            descriptor.identifier = attribute.identifier;
        }
        static if (is(typeof(attribute) == Minimum))
        {
            descriptor.hasMinimum = true;
            descriptor.minimum = attribute.value;
        }
        static if (is(typeof(attribute) == Maximum))
        {
            descriptor.hasMaximum = true;
            descriptor.maximum = attribute.value;
        }
        static if (is(typeof(attribute) == CustomValidation))
        {
            customValidator = attribute.operation;
        }
    }

    if (descriptor.valueKind == PropertyValueKind.unsupported)
    {
        persistence = PropertyPersistence.runtimeOnly;
    }

    descriptor.readable = true;
    descriptor.writable = !isReadOnly;
    descriptor.editable = isEditable;
    descriptor.persistence = persistence;
    descriptor.referenceKind = referenceKind;
    T defaults;
    mixin("Field fieldDefault = defaults." ~ fieldName ~ ";");
    descriptor.hasDefault = true;
    setDefault!(typeof(fieldDefault))(descriptor.defaultValue);
    static if (is(typeof(fieldDefault) == bool))
    {
        descriptor.defaultValue.booleanValue = fieldDefault;
    }
    else static if (is(typeof(fieldDefault) : ulong) && isUnsigned!(typeof(fieldDefault)))
    {
        descriptor.defaultValue.unsignedValue = cast(ulong) fieldDefault;
    }
    else static if (is(typeof(fieldDefault) : long))
    {
        descriptor.defaultValue.signedValue = cast(long) fieldDefault;
    }
    else static if (isFloatingPoint!(typeof(fieldDefault)))
    {
        descriptor.defaultValue.floatingValue = cast(double) fieldDefault;
    }
    else static if (isSomeString!(typeof(fieldDefault)))
    {
        descriptor.defaultValue.stringValue = fieldDefault;
    }
    else static if (is(typeof(fieldDefault) == immutable(PropertyValue)[]))
        descriptor.defaultValue.arrayValue = fieldDefault;
    else static if (is(typeof(fieldDefault) == immutable(PropertyMapEntry)[]))
        descriptor.defaultValue.mapValue = fieldDefault;
    else static if (is(typeof(fieldDefault) == immutable(ubyte)[]))
        descriptor.defaultValue.bytesValue = fieldDefault;
    descriptor.read = &readField!(T, fieldName);
    descriptor.write = &writeField!(T, fieldName);
    descriptor.validate = customValidator;
    return descriptor;
}

/// Generates a stable type descriptor and property callbacks from D reflection.
TypeDescriptor generateTypeDescriptor(T)(string owningModule)
{
    TypeDescriptor descriptor;
    descriptor.owningModule = owningModule;
    descriptor.displayName = T.stringof;
    descriptor.size = T.sizeof;
    descriptor.alignment = T.alignof;
    descriptor.category = TypeCategory.structuredType;
    descriptor.typeVersion = 1;
    descriptor.schemaVersion = 1;

    foreach (attribute; __traits(getAttributes, T))
    {
        static if (is(typeof(attribute) == Component))
        {
            descriptor.identifier = attribute.identifier;
            descriptor.category = TypeCategory.component;
            descriptor.displayName = T.stringof;
        }
        static if (is(typeof(attribute) == Configuration))
        {
            descriptor.identifier = attribute.identifier;
            descriptor.category = TypeCategory.configuration;
        }
        static if (is(typeof(attribute) == Replicated))
        {
            descriptor.replication = attribute.policy;
            descriptor.replicationDelivery = attribute.delivery;
        }
        else static if (is(attribute == Replicated))
        {
            descriptor.replication = PropertyReplication.everyone;
        }
        static if (is(typeof(attribute) == CommandPayload))
        {
            descriptor.identifier = attribute.identifier;
            descriptor.category = TypeCategory.event;
        }
        static if (is(typeof(attribute) == SchemaVersion))
        {
            descriptor.schemaVersion = attribute.value;
        }
        static if (is(typeof(attribute) == CustomSerializer))
        {
            descriptor.serialize = attribute.serialize;
            descriptor.deserialize = attribute.deserialize;
        }
    }

    static foreach (fieldName; FieldNameTuple!T)
    {
        static if (isFieldExposed!(T, fieldName))
        {
            descriptor.properties ~= makeProperty!(T, fieldName);
        }
    }

    descriptor.construct = &constructType!T;
    descriptor.destroy = &destroyType!T;
    descriptor.initPlacement = &initPlacementType!T;
    descriptor.destructPlacement = &destructPlacementType!T;
    return descriptor;
}

private bool isFieldExposed(T, string fieldName)()
{
    static foreach (attribute; __traits(getAttributes, __traits(getMember, T, fieldName)))
    {
        static if (is(attribute == Editable) ||
            is(typeof(attribute) == Property))
        {
            return true;
        }
    }
    return false;
}
