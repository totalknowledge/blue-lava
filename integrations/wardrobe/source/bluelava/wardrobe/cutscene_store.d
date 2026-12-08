// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.cutscene_store;

import bluelava.modules.cutscene.api;
import bluelava.wardrobe.native.bson;
import std.conv : to;
import std.traits : FieldNameTuple, isDynamicArray, isFloatingPoint, isIntegral;

package bool encodeCutsceneRecord(const CutsceneDefinition definition, out BsonValue record, out string error)
{
    if (!validateCutsceneDefinition(definition, error))
        return false;
    try
    {
        record = encode(definition);
        record.set("_id", BsonValue.fromString("@cutscene:" ~ definition.identifier));
        return true;
    }
    catch (Exception exception)
    {
        error = exception.msg;
        return false;
    }
}

package bool decodeCutsceneRecord(const BsonValue record, out CutsceneDefinition definition, out string error)
{
    try
    {
        if (!decode(record, definition))
        {
            error = "cutscene record contains a field with an invalid type or value";
            return false;
        }
        return validateCutsceneDefinition(definition, error);
    }
    catch (Exception exception)
    {
        error = exception.msg;
        return false;
    }
}

private BsonValue encode(T)(const T value)
{
    static if (is(T == string))
        return BsonValue.fromString(value);
    else static if (is(T == bool))
        return BsonValue.fromBool(value);
    else static if (is(T == enum))
        return BsonValue.fromString(to!string(value));
    else static if (isIntegral!T)
        return BsonValue.fromInt64(to!long(value));
    else static if (isFloatingPoint!T)
        return BsonValue.fromDouble(value);
    else static if (isDynamicArray!T)
    {
        BsonValue[] items;
        items.reserve(value.length);
        foreach (ref item; value)
            items ~= encode(item);
        return BsonValue.fromArray(items);
    }
    else static if (is(T == struct))
    {
        BsonEntry[] fields;
        static foreach (field; FieldNameTuple!T)
            fields ~= BsonEntry(field, encode(__traits(getMember, value, field)));
        return BsonValue.makeDocument(fields);
    }
    else
        static assert(0, "unsupported cutscene field " ~ T.stringof);
}

private bool decode(T)(const BsonValue stored, ref T value)
{
    static if (is(T == string))
    {
        if (stored.kind != BsonKind.stringValue)
            return false;
        value = stored.textValue;
    }
    else static if (is(T == bool))
    {
        if (stored.kind != BsonKind.boolean)
            return false;
        value = stored.boolValue;
    }
    else static if (is(T == enum))
    {
        if (stored.kind != BsonKind.stringValue)
            return false;
        value = to!T(stored.textValue);
    }
    else static if (isIntegral!T)
    {
        if (stored.kind != BsonKind.int32 && stored.kind != BsonKind.int64)
            return false;
        value = to!T(stored.intValue);
    }
    else static if (isFloatingPoint!T)
    {
        if (stored.kind == BsonKind.floatingPoint)
            value = cast(T) stored.floatValue;
        else if (stored.kind == BsonKind.int32 || stored.kind == BsonKind.int64)
            value = cast(T) stored.intValue;
        else
            return false;
    }
    else static if (isDynamicArray!T)
    {
        if (stored.kind != BsonKind.array)
            return false;
        value.length = stored.arrayValues.length;
        foreach (index, ref item; value)
            if (!decode(stored.arrayValues[index], item))
                return false;
    }
    else static if (is(T == struct))
    {
        if (stored.kind != BsonKind.document)
            return false;
        foreach (ref entry; stored.entries)
        {
            fieldSwitch: switch (entry.key)
            {
                static foreach (field; FieldNameTuple!T)
                {
                    case field:
                        if (!decode(entry.value, __traits(getMember, value, field)))
                            return false;
                        break fieldSwitch;
                }
                default: break;
            }
        }
    }
    else
        static assert(0, "unsupported cutscene field " ~ T.stringof);
    return true;
}
