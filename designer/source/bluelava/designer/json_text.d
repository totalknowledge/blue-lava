// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// JSON text the way the project's hand-written files are laid out, for files the Designer edits
/// and writes back: object members keep their order, slashes stay unescaped, and numbers keep the
/// digits they were written with.
module bluelava.designer.json_text;

import std.conv : to;
import std.json : JSONOptions, JSONType, JSONValue;

/// Allocate against the destination and the rest of the current paste.
string reserveCopyId(string original, ref bool[string] used)
{
    string stem = original ~ "-copy";
    string id = stem;
    for (size_t suffix = 2; id in used; ++suffix)
        id = stem ~ "-" ~ suffix.to!string;
    used[id] = true;
    return id;
}

/// `value` as compact JSON, the style prefab entity lines are written in.
string compactJson(const JSONValue value)
{
    final switch (value.type)
    {
        case JSONType.object:
            string text = "{";
            foreach (index, entry; value.orderedObject)
            {
                text ~= (index == 0 ? "" : ",") ~ compactJson(JSONValue(entry.key)) ~ ":" ~ compactJson(entry.value);
            }
            return text ~ "}";
        case JSONType.array:
            string text = "[";
            foreach (index, element; value.array)
            {
                text ~= (index == 0 ? "" : ",") ~ compactJson(element);
            }
            return text ~ "]";
        case JSONType.float_:
            return shortestNumber(value.floating);
        case JSONType.string:
            return value.toString(JSONOptions.doNotEscapeSlashes);
        case JSONType.integer:
        case JSONType.uinteger:
        case JSONType.true_:
        case JSONType.false_:
        case JSONType.null_:
            return value.toString();
    }
}

/// How a file laid out its objects and arrays, so a file written back keeps the layout of every
/// part that did not change: a hand-written one-line object stays on one line.
struct JsonLayout
{
    /// Original text of each object and array, keyed by its indentation and its compact JSON.
    private string[string] spans;

    /// Records the layout of `text`, a JSON document. A document that cannot be read records nothing.
    static JsonLayout of(string text)
    {
        JsonLayout layout;
        try
        {
            size_t at = 0;
            cast(void) layout.scan(text, at, 0);
        }
        catch (Exception)
        {
            layout.spans = null;
        }
        return layout;
    }

    /// Records the value at `at` and returns it as `compactJson` writes it.
    private string scan(string text, ref size_t at, size_t depth)
    {
        import std.json : JSONOptions, parseJSON;

        skipSpace(text, at);
        if (at >= text.length)
        {
            return null;
        }
        char opening = text[at];
        size_t start = at;
        string compact()
        {
            return compactJson(parseJSON(text[start .. at], JSONOptions.preserveObjectOrder));
        }
        if (opening == '"')
        {
            skipString(text, at);
            return compact();
        }
        if (opening != '{' && opening != '[')
        {
            while (at < text.length && text[at] != ',' && text[at] != '}' && text[at] != ']' &&
                text[at] != ' ' && text[at] != '\n' && text[at] != '\r' && text[at] != '\t')
            {
                ++at;
            }
            return compact();
        }
        ++at;
        char closing = opening == '{' ? '}' : ']';
        string made = text[start .. at];
        for (;;)
        {
            skipSpace(text, at);
            if (at >= text.length)
            {
                throw new Exception("unterminated");
            }
            if (text[at] == closing)
            {
                ++at;
                break;
            }
            if (text[at] == ',')
            {
                ++at;
                continue;
            }
            made ~= made.length == 1 ? "" : ",";
            if (opening == '{')
            {
                size_t name = at;
                skipString(text, at);
                made ~= compactJson(parseJSON(text[name .. at])) ~ ":";
                skipSpace(text, at);
                if (at >= text.length || text[at] != ':')
                {
                    throw new Exception("missing colon");
                }
                ++at;
            }
            made ~= scan(text, at, depth + 1);
        }
        made ~= closing;
        string key = keyOf(depth, made);
        if ((key in spans) is null)
        {
            spans[key] = text[start .. at];
        }
        return made;
    }

    private static void skipSpace(string text, ref size_t at)
    {
        while (at < text.length && (text[at] == ' ' || text[at] == '\n' || text[at] == '\r' || text[at] == '\t'))
        {
            ++at;
        }
    }

    private static void skipString(string text, ref size_t at)
    {
        if (at >= text.length || text[at] != '"')
        {
            throw new Exception("expected a string");
        }
        for (++at; at < text.length; ++at)
        {
            if (text[at] == '\\')
            {
                ++at;
            }
            else if (text[at] == '"')
            {
                ++at;
                return;
            }
        }
        throw new Exception("unterminated string");
    }

    private static string keyOf(size_t depth, string compact)
    {
        import std.conv : to;
        return depth.to!string ~ "\n" ~ compact;
    }

    /// Keep a single-line record on one line when an editor changes a scalar field.
    /// Structural edits and new records still use the normal multi-line formatter.
    void keepInlineRecord(size_t depth, const JSONValue before, const JSONValue after)
    {
        import std.string : indexOf;
        if (before.type != JSONType.object || after.type != JSONType.object ||
            before.orderedObject.length != after.orderedObject.length)
            return;
        auto span = original(depth, compactJson(before));
        if (!span.length || span.indexOf('\n') >= 0 || span.indexOf('\r') >= 0)
            return;
        auto key = keyOf(depth, compactJson(after));
        if (key in spans)
            return;

        string text = "{ ";
        foreach (i, entry; after.orderedObject)
        {
            auto prior = before.orderedObject[i];
            if (entry.key != prior.key)
                return;
            auto value = compactJson(entry.value);
            if (entry.value.type == JSONType.object || entry.value.type == JSONType.array)
            {
                if (value != compactJson(prior.value))
                    return;
                value = original(depth + 1, value);
                if (value is null)
                    return;
            }
            if (value.indexOf('\n') >= 0 || value.indexOf('\r') >= 0)
                return;
            text ~= (i ? ", " : "") ~ compactJson(JSONValue(entry.key)) ~ ": " ~ value;
        }
        spans[key] = text ~ " }";
    }

    /// The original text of `compact` at `depth`, or null.
    string original(size_t depth, string compact) const
    {
        if (auto found = keyOf(depth, compact) in spans)
        {
            return *found;
        }
        return null;
    }
}

/// `value` indented by two spaces a level, one member or element a line, `": "` after each key:
/// the layout of the project's interface definition files. An object or array that `layout`
/// recorded unchanged at the same depth is written as it was.
string prettyJson(const JSONValue value, string indent = "", const(JsonLayout)* layout = null)
{
    string inner = indent ~ "  ";
    if (layout !is null && (value.type == JSONType.object || value.type == JSONType.array))
    {
        string kept = layout.original(indent.length / 2, compactJson(value));
        if (kept !is null)
        {
            return kept;
        }
    }
    switch (value.type)
    {
        case JSONType.object:
            if (value.orderedObject.length == 0)
            {
                return "{}";
            }
            string text = "{\n";
            foreach (index, entry; value.orderedObject)
            {
                text ~= inner ~ compactJson(JSONValue(entry.key)) ~ ": " ~ prettyJson(entry.value, inner, layout) ~
                    (index + 1 < value.orderedObject.length ? ",\n" : "\n");
            }
            return text ~ indent ~ "}";
        case JSONType.array:
            if (value.array.length == 0)
            {
                return "[]";
            }
            string text = "[\n";
            foreach (index, element; value.array)
            {
                text ~= inner ~ prettyJson(element, inner, layout) ~ (index + 1 < value.array.length ? ",\n" : "\n");
            }
            return text ~ indent ~ "]";
        default:
            return compactJson(value);
    }
}

/// The shortest `%g` text that reads back as exactly `number`, with `.0` kept on a whole number so
/// it still reads as a floating-point value.
string shortestNumber(double number)
{
    import std.algorithm.searching : canFind;
    import std.format : format;
    import std.math : isFinite;

    if (!isFinite(number))
    {
        return "null";
    }
    string text = format("%.17g", number);
    foreach (precision; 1 .. 18)
    {
        string candidate = format("%.*g", precision, number);
        if (candidate.to!double == number)
        {
            text = candidate;
            break;
        }
    }
    if (!text.canFind('.') && !text.canFind('e'))
    {
        text ~= ".0";
    }
    return text;
}

/// The member `key` of an object parsed with `JSONOptions.preserveObjectOrder`, which changes
/// through the pointer; `in` would only find it in a copy.
JSONValue* member(ref JSONValue value, string key)
{
    if (value.type != JSONType.object)
    {
        return null;
    }
    foreach (ref entry; value.orderedObject)
    {
        if (entry.key == key)
        {
            return &entry.value;
        }
    }
    return null;
}

/// Sets `key` on an object, keeping its place when it exists and appending it otherwise.
void setMember(ref JSONValue value, string key, JSONValue newValue)
{
    if (value.type != JSONType.object)
    {
        return;
    }
    auto members = value.orderedObject;
    foreach (ref existing; members)
    {
        if (existing.key == key)
        {
            existing.value = newValue;
            value.orderedObject = members;
            return;
        }
    }
    members ~= JSONValue.OrderedObjectMember(key, newValue);
    value.orderedObject = members;
}

/// Removes `key` from an object. Nothing happens when it is not there.
void removeMember(ref JSONValue value, string key)
{
    if (value.type != JSONType.object)
    {
        return;
    }
    JSONValue.OrderedObjectMember[] kept;
    foreach (entry; value.orderedObject)
    {
        if (entry.key != key)
        {
            kept ~= entry;
        }
    }
    value.orderedObject = kept;
}
