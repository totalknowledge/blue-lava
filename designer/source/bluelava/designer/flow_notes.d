// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// What the author decided about the picture of a project's flow: where the steps are, and which parts of a
/// screen are pages. It is kept beside the game's sources and is no part of the game.
module bluelava.designer.flow_notes;

import std.algorithm.sorting : sort;
import std.array : array;
import std.file : exists, isFile, readText;
import std.json : JSONOptions, JSONType, JSONValue, parseJSON;
import std.path : buildPath;

struct FlowNotes
{
    /// The corner of each step that has a place, by the identifier of its node.
    double[2][string] places;
    /// Whether a control is a page, by screen and control, where the author said so.
    bool[string][string] pages;

    static string file(string sourceRoot)
    {
        return buildPath(sourceRoot, ".bluelava", "flow.json");
    }

    /// The notes of the game at `sourceRoot`. A file that is missing or cannot be read holds none.
    static FlowNotes load(string sourceRoot)
    {
        FlowNotes notes;
        string path = file(sourceRoot);
        try
        {
            if (!exists(path) || !isFile(path))
            {
                return notes;
            }
            JSONValue document = parseJSON(readText(path));
            if (document.type != JSONType.object)
            {
                return notes;
            }
            if (auto places = "places" in document)
            {
                foreach (string id, ref place; places.type == JSONType.object ? *places : emptyObject)
                {
                    if (place.type == JSONType.array && place.array.length == 2)
                    {
                        notes.places[id] = [place.array[0].get!double, place.array[1].get!double];
                    }
                }
            }
            if (auto pages = "pages" in document)
            {
                foreach (string screen, ref controls; pages.type == JSONType.object ? *pages : emptyObject)
                {
                    foreach (string control, ref page; controls.type == JSONType.object ? controls : emptyObject)
                    {
                        notes.pages[screen][control] = page.type == JSONType.true_;
                    }
                }
            }
        }
        catch (Exception)
        {
        }
        return notes;
    }

    /// The notes as a file, one step to a line and in the order of the names, for version control.
    string text() const
    {
        import std.conv : to;
        import std.math : lrint;
        string result = "{\n  \"places\": {";
        string comma = "\n";
        foreach (id; places.byKey.array.sort)
        {
            const place = places[id];
            result ~= comma ~ "    " ~ quoted(id) ~ ": [" ~ lrint(place[0]).to!string ~ ", " ~
                lrint(place[1]).to!string ~ "]";
            comma = ",\n";
        }
        return result ~ (places.length == 0 ? "" : "\n  ") ~ "},\n  \"pages\": " ~ pagesText() ~ "\n}\n";
    }

    /// The part that changes what the flow is, and not only how it looks.
    string pagesText() const
    {
        string result = "{";
        string comma = "\n";
        foreach (screen; pages.byKey.array.sort)
        {
            result ~= comma ~ "    " ~ quoted(screen) ~ ": {";
            comma = "";
            foreach (control; pages[screen].byKey.array.sort)
            {
                result ~= comma ~ quoted(control) ~ ": " ~ (pages[screen][control] ? "true" : "false");
                comma = ", ";
            }
            result ~= "}";
            comma = ",\n";
        }
        return result ~ (pages.length == 0 ? "" : "\n  ") ~ "}";
    }

    /// Keeps what belongs to a screen whose file was renamed. Returns whether there was anything.
    bool renameScreen(string from, string to)
    {
        import std.algorithm.searching : startsWith;
        bool found;
        foreach (id; places.keys)
        {
            foreach (kind; ["screen/", "page/", "dialog/"])
            {
                string old = kind ~ from;
                if (id == old || id.startsWith(old ~ "/"))
                {
                    places[kind ~ to ~ id[old.length .. $]] = places[id];
                    places.remove(id);
                    found = true;
                }
            }
        }
        if (auto known = from in pages)
        {
            pages[to] = *known;
            pages.remove(from);
            found = true;
        }
        return found;
    }

    private static string quoted(string text)
    {
        return JSONValue(text).toString(JSONOptions.doNotEscapeSlashes);
    }

    private static JSONValue emptyObject()
    {
        JSONValue[string] none;
        return JSONValue(none);
    }
}
