// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.types;

import std.meta : AliasSeq;
import std.traits : FieldNameTuple, Fields, isArray, isIntegral, isFloatingPoint,
    isUnsigned, isSomeString;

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
}

alias PropertyRead = bool function(void* instance, out PropertyValue value);
alias PropertyWrite = bool function(void* instance, const PropertyValue value);
alias PropertyValidate = bool function(const(void)* instance,
    const PropertyValue value);
alias TypeConstruct = void* function();
alias TypeDestroy = void function(void* instance);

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
    bool hasDefault;
    PropertyValue defaultValue;
    bool hasMinimum;
    double minimum;
    bool hasMaximum;
    double maximum;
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
    size_t size;
    size_t alignment;
    PropertyDescriptor[] properties;
    TypeConstruct construct;
    TypeDestroy destroy;
}

/// D user-defined attributes.
struct Component { string identifier; }
struct Configuration { string identifier; }
struct Property { string identifier; }
struct Editable { }
struct Minimum { double value; }
struct Maximum { double value; }
struct ReadOnly { }
struct CustomValidation
{
    PropertyValidate operation;
}

struct NativePropertyDescriptor
{
    const(char)* identifier;
    const(char)* name;
    uint valueKind;
    size_t size;
    size_t alignment;
    bool readable;
    bool writable;
    bool editable;
    bool hasMinimum;
    double minimum;
    bool hasMaximum;
    double maximum;
}

extern(C) alias NativePropertyRead = int function(void* instance,
    const(char)* identifier, PropertyValue* value);
extern(C) alias NativePropertyWrite = int function(void* instance,
    const(char)* identifier, const(PropertyValue)* value);
extern(C) alias NativePropertyValidate = int function(const(void)* instance,
    const(PropertyValue)* value);
extern(C) alias NativeTypeConstruct = void* function();
extern(C) alias NativeTypeDestroy = void function(void* instance);

struct NativeTypeDescriptor
{
    const(char)* identifier;
    const(char)* displayName;
    const(char)* owningModule;
    uint category;
    uint typeVersion;
    size_t size;
    size_t alignment;
    const(NativePropertyDescriptor)* properties;
    size_t propertyCount;
    NativePropertyRead read;
    NativePropertyWrite write;
    NativePropertyValidate validate;
}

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
            property.read is null)
        {
            return false;
        }
        if (property.writable && property.write is null)
        {
            return false;
        }
    }
    return true;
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

private bool attributeType(T, A)()
{
    foreach (attribute; __traits(getAttributes, __traits(getMember, T, FieldNameTuple!T[0])))
    {
        static if (is(typeof(attribute) == A))
        {
            return true;
        }
    }
    return false;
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

    bool isEditable;
    bool isReadOnly;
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

    descriptor.readable = true;
    descriptor.writable = !isReadOnly;
    descriptor.editable = isEditable;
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
