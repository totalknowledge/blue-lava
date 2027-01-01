// SPDX-License-Identifier: MIT
module bluelava.modules.ui.localization;

import bluelava.modules.ui.api : UiControlDescription, UiControlHandle;
public import bluelava.modules.ui.locale_format;
import std.array : array;
import std.algorithm : canFind, sort;
import std.exception : enforce;
import std.json;
import std.string : replace;
import std.utf : count;

/// One text of a control besides its own, such as a dialog's title, before and after a change of language.
struct UiLanguagePart
{
    string part;
    ulong id;
    string before, after;
}

interface UiLanguageAccess
{
    void setLanguageImage(UiControlHandle handle, string resource, double width, double height, bool icon = false);
    void setLanguageFonts(string[] fonts, bool rtl);
    /// Replaces the labels of built-in widgets such as `Cancel` in dialogs created from now on.
    void setLanguageWidgets(string[string] labels);
    /// Changes each part that still shows `before`, so text set by a script or typed by the player stays.
    void setLanguageParts(UiControlHandle handle, const UiLanguagePart[] parts);
}

string member(const JSONValue value, string key)
{
    if (value.type == JSONType.object)
        if (auto field = key in value)
            return field.str;
    return null;
}

/// The arguments that a message names, sorted. A translation may format one differently.
string[] placeholders(string text)
{
    string[] result;
    foreach (placeholder; messagePlaceholders(text))
        result ~= "{" ~ placeholder.name ~ "}";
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
    /// Hears about each key that no locale in the chain translates.
    void delegate(string key, string locale) missing;
    /// Says whether a localized asset can be loaded. Every asset counts as present when this is null.
    bool delegate(string resource) available;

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
                    enforce(value.type == JSONType.string || isNumber(value),
                        id ~ " expects text or a number for " ~ field);
        }
        foreach (name, entry; data["locales"].object)
        {
            enforce(name.length && name != "pseudo" && entry["messages"].type == JSONType.object, "Invalid locale " ~ name);
            if ("fonts" in entry)
                foreach (font; entry["fonts"].array) cast(void) font.str;
            if ("rtl" in entry) cast(void) entry["rtl"].boolean;
            foreach (table; ["assets", "widgets"])
                if (table in entry)
                    foreach (text; entry[table].object) cast(void) text.str;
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

    /// The configured locales to search for `locale`: itself, its parents and then the default.
    string[] chain(string locale)
    {
        string[] result = matches(locale);
        if (!result.canFind(fallback)) result ~= fallback;
        return result;
    }

    /// The configured locales that are `locale` or one of its parents.
    string[] matches(string locale)
    {
        string[] result;
        foreach (tag; localeParents(locale))
        {
            if (tag in data["locales"]) result ~= tag;
            else
                foreach (name; locales)
                    if (canonicalLocale(name) == tag) result ~= name;
        }
        return result;
    }

    string keyFor(string id)
    {
        if (auto binding = id in data["bindings"]) return member(*binding, "key");
        return null;
    }

    string label(string id, string locale, string literal, out string origin,
        const JSONValue[string] supplied = null)
    {
        string key = keyFor(id);
        if (!key.length) return literal;
        return resolve(locale, key, literal, origin, argumentsOf(id, supplied));
    }

    /// The arguments stored with a binding, replaced by any that the game supplies.
    private JSONValue[string] argumentsOf(string id, const JSONValue[string] supplied)
    {
        JSONValue[string] result;
        if (auto stored = "arguments" in data["bindings"][id])
            foreach (field, value; stored.object) result[field] = value;
        foreach (field, value; supplied) result[field] = value;
        return result;
    }

    /// The message for `key` with its plural form chosen by the `count` argument. `origin` is the
    /// locale it came from, or empty when none has it and the result is `literal` or `[key]`.
    string resolve(string locale, string key, string literal, out string origin,
        const JSONValue[string] arguments = null)
    {
        foreach (name; chain(locale))
        {
            auto value = key in data["locales"][name]["messages"];
            if (!value) continue;
            // A reader in Canada sees French text with Canadian numbers, and default English text
            // with English ones.
            string region = languageOf(locale) == languageOf(name) ? locale : name;
            string text;
            if (value.type == JSONType.object)
            {
                auto count = "count" in arguments;
                text = member(*value, count && isNumber(*count) ? pluralForm(region, *count) : "other");
                if (!text.length) text = member(*value, "other");
            }
            else text = value.str;
            if (!text.length) continue;
            origin = name;
            return substitute(text, region, arguments);
        }
        if (missing !is null) missing(key, locale);
        return literal.length ? literal : "[" ~ key ~ "]";
    }

    /// Whether the message for `key` has a placeholder called `argument` in the chain of `locale`.
    bool uses(string locale, string key, string argument)
    {
        foreach (name; chain(locale))
        {
            auto value = key in data["locales"][name]["messages"];
            if (!value) continue;
            string text = value.type == JSONType.object ? member(*value, "other") : value.str;
            if (text.length)
                return messagePlaceholders(text).canFind!(placeholder => placeholder.name == argument);
        }
        return false;
    }

    /// The localized replacement of `resource`, or `resource` itself.
    string asset(string resource, string locale)
    {
        if (!resource.length) return resource;
        foreach (name; chain(locale))
        {
            auto entry = data["locales"][name];
            if (!("assets" in entry)) continue;
            string localized = member(entry["assets"], resource);
            if (localized.length && (available is null || available(localized))) return localized;
        }
        return resource;
    }

    /// Labels for built-in widgets, with those of the nearest locale first.
    string[string] widgets(string locale)
    {
        string[string] result;
        foreach_reverse (name; chain(locale))
            if (auto table = "widgets" in data["locales"][name])
                foreach (label, text; table.object)
                    if (text.str.length) result[label] = text.str;
        return result;
    }

    /// The direction of a language whose catalog entry does not set one.
    static bool isRightToLeft(string locale)
    {
        return ["ar", "he", "fa", "ur", "yi", "ps", "sd", "ug", "ckb", "dv"].canFind(languageOf(locale));
    }

    void preferences(UiLanguageAccess target, string locale)
    {
        if (target is null) return;
        string[] fonts;
        bool rtl;
        foreach (i, name; chain(locale))
        {
            auto entry = data["locales"][name];
            if (!i) rtl = "rtl" in entry ? entry["rtl"].boolean : isRightToLeft(name);
            if ("fonts" in entry)
            {
                foreach (font; entry["fonts"].array) fonts ~= font.str;
                break;
            }
        }
        target.setLanguageFonts(fonts, rtl);
        target.setLanguageWidgets(widgets(locale));
    }

    void apply(ref UiControlDescription control, string screen, string locale, bool pseudo = false, string prefix = "")
    {
        import std.algorithm : startsWith;
        string id = control.identifier;
        if (id.startsWith(prefix)) id = id[prefix.length .. $];
        foreach (text; controlTexts(control))
        {
            string address = screen ~ "." ~ id ~ text.suffix;
            string origin;
            *text.value = label(address, locale, *text.value, origin);
            if (pseudo && (!text.suffix.length || keyFor(address).length))
                *text.value = expandedLabel(*text.value);
        }
        control.image = asset(control.image, locale);
        control.icon = asset(control.icon, locale);
        foreach (group; [control.children, control.modalHeader, control.modalBody, control.modalFooter])
            foreach (ref child; group) apply(child, screen, locale, pseudo, prefix);
    }
}

/// A text of a control that a translation can replace.
struct ControlText
{
    string part;
    ulong id;
    string* value;

    /// What follows `screen.control` in the identifier of its binding. Empty for the control's own text.
    string suffix() const
    {
        import std.conv : to;
        return !part.length ? "" : id ? "#" ~ part ~ "." ~ id.to!string : "#" ~ part;
    }
}

/// The control's own text, then the others it has, without its children's.
ControlText[] controlTexts(ref UiControlDescription control)
{
    ControlText[] result = [ControlText("", 0, &control.text)];
    void add(string part, ref string value, ulong id = 0)
    {
        if (value.length) result ~= ControlText(part, id, &value);
    }
    add("title", control.modal.title);
    add("message", control.modal.text);
    add("placeholder", control.textField.placeholder);
    add("name", control.accessibilityName);
    add("description", control.accessibilityDescription);
    foreach (ref item; control.dropdownItems) if (item.id) add("item", item.label, item.id);
    foreach (ref action; control.modalActions) if (action.id) add("action", action.label, action.id);
    foreach (ref row; control.collectionItems) if (row.id) add("row", row.text, row.id);
    foreach (i, ref tab; control.tabItems) add("tab", tab.label, i + 1);
    return result;
}
