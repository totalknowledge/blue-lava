// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.native.bson;

import core.stdc.string : memcpy;
import std.conv : to;

enum BsonKind : ubyte
{
    nullValue = 0x0A,
    boolean = 0x08,
    int32 = 0x10,
    int64 = 0x12,
    floatingPoint = 0x01,
    stringValue = 0x02,
    document = 0x03,
    array = 0x04,
    binary = 0x05,
}

struct BsonEntry
{
    string key;
    BsonValue value;
}

struct BsonValue
{
    BsonKind kind = BsonKind.nullValue;
    bool boolValue;
    long intValue;
    double floatValue;
    string textValue;
    immutable(ubyte)[] binaryValue;
    ubyte binarySubtype;
    BsonValue[] arrayValues;
    BsonEntry[] entries;

    static BsonValue makeNull() { return BsonValue.init; }
    static BsonValue fromBool(bool v) { BsonValue r; r.kind = BsonKind.boolean; r.boolValue = v; return r; }
    static BsonValue fromInt32(int v) { BsonValue r; r.kind = BsonKind.int32; r.intValue = v; return r; }
    static BsonValue fromInt64(long v) { BsonValue r; r.kind = BsonKind.int64; r.intValue = v; return r; }
    static BsonValue fromDouble(double v) { BsonValue r; r.kind = BsonKind.floatingPoint; r.floatValue = v; return r; }
    static BsonValue fromString(string v) { BsonValue r; r.kind = BsonKind.stringValue; r.textValue = v is null ? "" : v; return r; }
    static BsonValue fromArray(BsonValue[] items) { BsonValue r; r.kind = BsonKind.array; r.arrayValues = items; return r; }
    static BsonValue makeDocument(BsonEntry[] e = null) { BsonValue r; r.kind = BsonKind.document; r.entries = e; return r; }

    static BsonValue fromBinary(const(ubyte)[] data, ubyte subtype = 0x00)
    {
        BsonValue r;
        r.kind = BsonKind.binary;
        r.binaryValue = data is null ? cast(immutable(ubyte)[]) [] : data.idup;
        r.binarySubtype = subtype;
        return r;
    }

    bool isNull() const { return kind == BsonKind.nullValue; }

    bool hasKey(string key) const
    {
        foreach (ref const entry; entries)
        {
            if (entry.key == key)
            {
                return true;
            }
        }
        return false;
    }

    BsonValue clone() const
    {
        BsonValue copy;
        copy.kind = kind;
        copy.boolValue = boolValue;
        copy.intValue = intValue;
        copy.floatValue = floatValue;
        copy.textValue = textValue;
        copy.binarySubtype = binarySubtype;
        copy.binaryValue = binaryValue.dup;
        foreach (item; arrayValues)
        {
            copy.arrayValues ~= item.clone();
        }
        foreach (entry; entries)
        {
            copy.entries ~= BsonEntry(entry.key, entry.value.clone());
        }
        return copy;
    }

    bool tryGet(string key, out BsonValue found) const
    {
        foreach (entry; entries)
        {
            if (entry.key == key)
            {
                found = entry.value.clone();
                return true;
            }
        }
        found = BsonValue.makeNull();
        return false;
    }

    void set(string key, BsonValue value)
    {
        if (kind != BsonKind.document)
        {
            kind = BsonKind.document;
        }
        foreach (ref entry; entries)
        {
            if (entry.key == key)
            {
                entry.value = value;
                return;
            }
        }
        entries ~= BsonEntry(key, value);
    }
}

private void appendLeInt32(ref ubyte[] buffer, int value)
{
    uint raw = cast(uint) value;
    buffer ~= cast(ubyte) (raw & 0xFF);
    buffer ~= cast(ubyte) ((raw >> 8) & 0xFF);
    buffer ~= cast(ubyte) ((raw >> 16) & 0xFF);
    buffer ~= cast(ubyte) ((raw >> 24) & 0xFF);
}

private void appendLeInt64(ref ubyte[] buffer, long value)
{
    ulong raw = cast(ulong) value;
    foreach (shift; 0 .. 8)
    {
        buffer ~= cast(ubyte) ((raw >> (shift * 8)) & 0xFF);
    }
}

private bool appendCString(ref ubyte[] buffer, string text)
{
    foreach (ch; cast(const(ubyte)[]) text)
    {
        if (ch == 0)
        {
            return false;
        }
    }
    buffer ~= cast(const(ubyte)[]) text;
    buffer ~= 0;
    return true;
}

private string indexKey(size_t index)
{
    return to!string(index);
}

private bool encodeBsonElement(ref ubyte[] buffer, string key, const BsonValue value, uint depth)
{
    if (depth > 64)
    {
        return false;
    }
    buffer ~= cast(ubyte) value.kind;
    if (!appendCString(buffer, key))
    {
        return false;
    }

    final switch (value.kind)
    {
        case BsonKind.nullValue:
            return true;
        case BsonKind.boolean:
            buffer ~= value.boolValue ? ubyte(1) : ubyte(0);
            return true;
        case BsonKind.int32:
            appendLeInt32(buffer, cast(int) value.intValue);
            return true;
        case BsonKind.int64:
            appendLeInt64(buffer, value.intValue);
            return true;
        case BsonKind.floatingPoint:
            ulong rawBits;
            double v = value.floatValue;
            memcpy(&rawBits, &v, double.sizeof);
            appendLeInt64(buffer, cast(long) rawBits);
            return true;
        case BsonKind.stringValue:
            if (value.textValue.length >= int.max)
            {
                return false;
            }
            appendLeInt32(buffer, cast(int) (value.textValue.length + 1));
            buffer ~= cast(const(ubyte)[]) value.textValue;
            buffer ~= 0;
            return true;
        case BsonKind.binary:
            if (value.binaryValue.length > int.max)
            {
                return false;
            }
            appendLeInt32(buffer, cast(int) value.binaryValue.length);
            buffer ~= value.binarySubtype;
            buffer ~= value.binaryValue;
            return true;
        case BsonKind.document:
            return encodeBsonInto(buffer, value.entries, depth + 1);
        case BsonKind.array:
            return encodeBsonArrayInto(buffer, value.arrayValues, depth + 1);
    }
}

private bool finishDocumentLength(ref ubyte[] buffer, size_t startOffset)
{
    buffer ~= 0;
    size_t totalLength = buffer.length - startOffset;
    if (totalLength > int.max)
    {
        return false;
    }
    uint raw = cast(uint) totalLength;
    buffer[startOffset + 0] = cast(ubyte) (raw & 0xFF);
    buffer[startOffset + 1] = cast(ubyte) ((raw >> 8) & 0xFF);
    buffer[startOffset + 2] = cast(ubyte) ((raw >> 16) & 0xFF);
    buffer[startOffset + 3] = cast(ubyte) ((raw >> 24) & 0xFF);
    return true;
}

private bool encodeBsonArrayInto(ref ubyte[] buffer, const BsonValue[] items, uint depth)
{
    if (depth > 64)
    {
        return false;
    }
    size_t startOffset = buffer.length;
    appendLeInt32(buffer, 0);
    foreach (index, ref item; items)
    {
        if (!encodeBsonElement(buffer, indexKey(index), item, depth))
        {
            return false;
        }
    }
    return finishDocumentLength(buffer, startOffset);
}

private bool encodeBsonInto(ref ubyte[] buffer, const BsonEntry[] entries, uint depth)
{
    if (depth > 64)
    {
        return false;
    }
    size_t startOffset = buffer.length;
    appendLeInt32(buffer, 0);
    foreach (entry; entries)
    {
        if (!encodeBsonElement(buffer, entry.key, entry.value, depth))
        {
            return false;
        }
    }
    return finishDocumentLength(buffer, startOffset);
}

public bool encodeBsonDocument(const BsonValue document, out immutable(ubyte)[] encoded)
{
    if (document.kind != BsonKind.document)
    {
        encoded = null;
        return false;
    }
    ubyte[] buffer;
    if (!encodeBsonInto(buffer, document.entries, 0))
    {
        encoded = null;
        return false;
    }
    encoded = buffer.idup;
    return true;
}

private bool readLeInt32(const(ubyte)[] bytes, ref size_t offset, out int value)
{
    if (offset + 4 > bytes.length)
    {
        value = 0;
        return false;
    }
    uint raw = cast(uint) bytes[offset] |
        (cast(uint) bytes[offset + 1] << 8) |
        (cast(uint) bytes[offset + 2] << 16) |
        (cast(uint) bytes[offset + 3] << 24);
    offset += 4;
    value = cast(int) raw;
    return true;
}

private bool readLeInt64(const(ubyte)[] bytes, ref size_t offset, out long value)
{
    if (offset + 8 > bytes.length)
    {
        value = 0;
        return false;
    }
    ulong raw;
    foreach (shift; 0 .. 8)
    {
        raw |= cast(ulong) bytes[offset + shift] << (shift * 8);
    }
    offset += 8;
    value = cast(long) raw;
    return true;
}

private bool readCString(const(ubyte)[] bytes, ref size_t offset, out string text)
{
    size_t start = offset;
    while (offset < bytes.length && bytes[offset] != 0)
    {
        ++offset;
    }
    if (offset >= bytes.length)
    {
        text = null;
        return false;
    }
    text = (cast(const(char)[]) bytes[start .. offset]).idup;
    ++offset;
    return true;
}

private bool decodeBsonSlice(const(ubyte)[] bytes, uint depth, bool asArray, out BsonValue output)
{
    output = BsonValue.makeNull();
    if (depth > 64 || bytes.length < 5)
    {
        return false;
    }
    size_t offset = 0;
    int declaredLength;
    if (!readLeInt32(bytes, offset, declaredLength) ||
        declaredLength < 5 || cast(size_t) declaredLength != bytes.length ||
        bytes[$ - 1] != 0)
    {
        return false;
    }

    BsonEntry[] parsedEntries;
    size_t bodyLimit = bytes.length - 1;
    while (offset < bodyLimit)
    {
        ubyte tag = bytes[offset++];
        string key;
        if (!readCString(bytes, offset, key) || offset > bodyLimit)
        {
            return false;
        }

        BsonValue element;
        switch (tag)
        {
            case BsonKind.nullValue:
                element = BsonValue.makeNull();
                break;
            case BsonKind.boolean:
                if (offset + 1 > bodyLimit || bytes[offset] > 1)
                {
                    return false;
                }
                element = BsonValue.fromBool(bytes[offset++] == 1);
                break;
            case BsonKind.int32:
                int int32Val;
                if (!readLeInt32(bytes[0 .. bodyLimit], offset, int32Val))
                {
                    return false;
                }
                element = BsonValue.fromInt32(int32Val);
                break;
            case BsonKind.int64:
            case 0x11:
                long int64Val;
                if (!readLeInt64(bytes[0 .. bodyLimit], offset, int64Val))
                {
                    return false;
                }
                element = BsonValue.fromInt64(int64Val);
                break;
            case BsonKind.floatingPoint:
                long rawBits;
                if (!readLeInt64(bytes[0 .. bodyLimit], offset, rawBits))
                {
                    return false;
                }
                double dblVal;
                memcpy(&dblVal, &rawBits, double.sizeof);
                element = BsonValue.fromDouble(dblVal);
                break;
            case BsonKind.stringValue:
                int strBytes;
                if (!readLeInt32(bytes[0 .. bodyLimit], offset, strBytes) ||
                    strBytes < 1 || offset + cast(size_t) strBytes > bodyLimit ||
                    bytes[offset + cast(size_t) strBytes - 1] != 0)
                {
                    return false;
                }
                size_t textLen = cast(size_t) strBytes - 1;
                element = BsonValue.fromString(
                    (cast(const(char)[]) bytes[offset .. offset + textLen]).idup);
                offset += cast(size_t) strBytes;
                break;
            case BsonKind.binary:
                int binBytes;
                if (!readLeInt32(bytes[0 .. bodyLimit], offset, binBytes) ||
                    binBytes < 0 || offset + 1 + cast(size_t) binBytes > bodyLimit)
                {
                    return false;
                }
                ubyte subtype = bytes[offset++];
                size_t count = cast(size_t) binBytes;
                element = BsonValue.fromBinary(bytes[offset .. offset + count], subtype);
                offset += count;
                break;
            case BsonKind.document:
            case BsonKind.array:
                size_t childStart = offset;
                int childLength;
                if (!readLeInt32(bytes[0 .. bodyLimit], offset, childLength) ||
                    childLength < 5 || childStart + cast(size_t) childLength > bodyLimit)
                {
                    return false;
                }
                offset = childStart + cast(size_t) childLength;
                if (!decodeBsonSlice(bytes[childStart .. offset], depth + 1,
                    tag == BsonKind.array, element))
                {
                    return false;
                }
                break;
            default:
                return false;
        }
        parsedEntries ~= BsonEntry(key, element);
    }

    if (offset != bodyLimit)
    {
        return false;
    }

    if (asArray)
    {
        BsonValue[] items;
        items.reserve(parsedEntries.length);
        foreach (entry; parsedEntries)
        {
            items ~= entry.value;
        }
        output = BsonValue.fromArray(items);
    }
    else
    {
        output = BsonValue.makeDocument(parsedEntries);
    }
    return true;
}

public bool decodeBsonDocument(const(ubyte)[] bytes, out BsonValue document)
{
    return decodeBsonSlice(bytes, 0, false, document);
}
