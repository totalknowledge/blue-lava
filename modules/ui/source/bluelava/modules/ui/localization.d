// SPDX-License-Identifier: MIT
module bluelava.modules.ui.localization;

import bluelava.modules.ui.api : UiControlDescription, UiControlHandle;
import std.array : array;
import std.algorithm : sort, startsWith;
import std.exception : enforce;
import std.json;
import std.string : lastIndexOf, replace;
import std.utf : count;

interface UiLanguageAccess
{
    void setLanguageImage(UiControlHandle handle, string resource, double width, double height);
    void setLanguageFonts(string[] fonts, bool rtl);
}

string member(const JSONValue value, string key)
{
    if (value.type == JSONType.object)
        if (auto field = key in value)
            return field.str;
    return null;
}

string[] placeholders(string text)
{
    import std.regex : matchAll;
    string[] result;
    foreach (m; matchAll(text, "\\{[^{}]+\\}"))
        result ~= m.hit;
    return result.sort.array;
}

string expandedLabel(string text)
{
    if (!text.length) return text;
    string result = "⟦" ~ text;
    foreach (i; 0 .. (text.count * 3 + 5) / 10)
        result ~= "ë";
    return result ~ "⟧";
}

/// Catalogs are ordinary UTF-8 game assets. Preview locale lives outside this document.
struct UiCatalog
{
    JSONValue data;

    this(string json)
    {
        data = parseJSON(json);
        enforce(data["locales"].type == JSONType.object && fallback.length &&
            (fallback in data["locales"]), "Choose a configured default locale");
        enforce(data["bindings"].type == JSONType.object, "Expected bindings object");
        foreach (id, binding; data["bindings"].object)
        {
            enforce(member(binding, "key").length, id ~ " needs a key");
            if ("arguments" in binding)
                foreach (field, value; binding["arguments"].object)
                    enforce(value.type == JSONType.string || value.type == JSONType.integer,
                        id ~ " expects text or an integer for " ~ field);
        }
        foreach (name, entry; data["locales"].object)
        {
            enforce(name.length && name != "pseudo" && entry["messages"].type == JSONType.object, "Invalid locale " ~ name);
            if ("fonts" in entry)
                foreach (font; entry["fonts"].array) cast(void) font.str;
            if ("rtl" in entry) cast(void) entry["rtl"].boolean;
            if ("assets" in entry)
                foreach (asset; entry["assets"].object) cast(void) asset.str;
            foreach (key, value; entry["messages"].object)
            {
                if (value.type == JSONType.string) continue;
                enforce(value.type == JSONType.object && ("other" in value), key ~ " needs plural form other");
                foreach (form; value.object) cast(void) form.str;
            }
        }
    }

    string fallback() { return data["default"].str; }
    string[] locales() { return data["locales"].object.keys.sort.array; }

    string[] chain(string locale)
    {
        string[] result;
        while (locale.length)
        {
            if (locale in data["locales"]) result ~= locale;
            auto dash = locale.lastIndexOf('-');
            if (dash < 0) break;
            locale = locale[0 .. dash];
        }
        if (!result.length || result[$-1] != fallback) result ~= fallback;
        return result;
    }

    string keyFor(string id)
    {
        if (auto binding = id in data["bindings"]) return member(*binding, "key");
        return null;
    }

    string label(string id, string locale, string literal, out string origin)
    {
        import std.conv : to;
        string key = keyFor(id);
        if (!key.length) return literal;
        auto binding = data["bindings"][id];
        string[string] arguments;
        long number;
        if ("arguments" in binding)
            foreach (field, value; binding["arguments"].object)
            {
                if (field == "count" && value.type == JSONType.integer) number = value.integer;
                arguments[field] = value.type == JSONType.string ? value.str : value.integer.to!string;
            }
        return resolve(locale, key, literal, origin, number, arguments);
    }

    string resolve(string locale, string key, string literal, out string origin,
        long number = 0, string[string] arguments = null)
    {
        foreach (name; chain(locale))
        {
            auto messages = data["locales"][name]["messages"];
            if (auto value = key in messages)
            {
                string text;
                if (value.type == JSONType.object)
                {
                    string form = number == 1 ? "one" : "other";
                    if (name.startsWith("ar"))
                        form = number == 0 ? "zero" : number == 1 ? "one" : number == 2 ? "two" :
                            number % 100 >= 3 && number % 100 <= 10 ? "few" :
                            number % 100 >= 11 ? "many" : "other";
                    else if (name.startsWith("fr") && number == 0) form = "one";
                    else if (name.startsWith("zh") || name.startsWith("ja") || name.startsWith("ko"))
                        form = "other";
                    text = member(*value, form);
                    if (!text.length) text = member(*value, "other");
                }
                else text = value.str;
                if (!text.length) continue;
                origin = name;
                foreach (field, replacement; arguments)
                    text = text.replace("{" ~ field ~ "}", replacement);
                return text;
            }
        }
        return literal.length ? literal : "[" ~ key ~ "]";
    }

    void preferences(UiLanguageAccess target, string locale)
    {
        if (target is null) return;
        string[] fonts;
        bool rtl;
        foreach (i, name; chain(locale))
        {
            auto entry = data["locales"][name];
            if (!i)
                rtl = "rtl" in entry ? entry["rtl"].boolean :
                    name.startsWith("ar") || name.startsWith("he") || name.startsWith("fa");
            if ("fonts" in entry)
            {
                foreach (font; entry["fonts"].array) fonts ~= font.str;
                break;
            }
        }
        target.setLanguageFonts(fonts, rtl);
    }

    void apply(ref UiControlDescription control, string screen, string locale, bool pseudo = false, string prefix = "")
    {
        string id = control.identifier;
        if (id.startsWith(prefix)) id = id[prefix.length .. $];
        string origin;
        control.text = label(screen ~ "." ~ id, locale, control.text, origin);
        if (pseudo) control.text = expandedLabel(control.text);
        if (control.image.length)
            foreach (name; chain(locale))
            {
                auto entry = data["locales"][name];
                if ("assets" in entry)
                {
                    string image = member(entry["assets"], control.image);
                    if (image.length)
                    {
                        control.image = image;
                        break;
                    }
                }
            }
        foreach (group; [control.children, control.modalHeader, control.modalBody, control.modalFooter])
            foreach (ref child; group) apply(child, screen, locale, pseudo, prefix);
    }
}
