// SPDX-License-Identifier: MIT
module bluelava.cooking.localization;

public import bluelava.modules.ui.localization;
import std.algorithm : any, canFind;
import std.exception : enforce;
import std.file;
import std.json;
import std.path;

string catalogPath(string root)
{
    return buildPath(root, "asset", "localization.json");
}

UiCatalog readCatalog(string root)
{
    auto path = catalogPath(root);
    return UiCatalog(exists(path) ? readText(path) :
        `{"default":"en","bindings":{},"locales":{"en":{"messages":{}}}}`);
}

void saveCatalog(string root, UiCatalog catalog)
{
    string json = catalog.data.toPrettyString(JSONOptions.doNotEscapeSlashes) ~ "\n";
    // Check edits before replacing the last good catalog.
    auto checked = UiCatalog(json);
    auto path = catalogPath(root);
    mkdirRecurse(dirName(path));
    write(path ~ ".tmp", json);
    rename(path ~ ".tmp", path);
}

/// The text field `key`, or null when `value` has none.
private string textOf(const JSONValue value, string key)
{
    if (value.type == JSONType.object)
        if (auto field = key in value)
            if (field.type == JSONType.string) return field.str;
    return null;
}

/// Every text of the saved interfaces by the identifier of its binding.
private JSONValue scan(string root)
{
    auto result = parseJSON("{}");
    auto folder = buildPath(root, "ui");
    if (!exists(folder)) return result;
    foreach (entry; dirEntries(folder, "*.json", SpanMode.depth, false))
    {
        auto doc = parseJSON(readText(entry.name));
        if (doc.type != JSONType.object || !("root" in doc)) continue;
        string screen = member(doc, "identifier");
        if (!screen.length) screen = member(doc, "id");
        if (!screen.length) screen = stripExtension(baseName(entry.name));
        import std.string : replace;
        string file = relativePath(entry.name, root).replace("\\", "/");
        void visit(JSONValue node, string path)
        {
            import std.conv : to;
            string id = member(node, "identifier");
            if (!id.length) id = member(node, "id");
            // `suffix` matches ControlText.suffix, which the runtime looks the text up by.
            void found(string literal, string suffix, string where)
            {
                if (!literal.length) return;
                enforce(id.length, file ~ path ~ where ~ " needs a stable control identifier");
                string key = screen ~ "." ~ id ~ suffix;
                enforce(!(key in result), "Duplicate localization key " ~ key);
                result[key] = JSONValue(["key": JSONValue(key), "source": JSONValue(literal),
                    "location": JSONValue(file ~ "#" ~ path ~ where)]);
            }
            void field(string group, string[] names, string suffix)
            {
                JSONValue owner = node;
                if (group.length)
                {
                    if (node.type != JSONType.object || !(group in node)) return;
                    owner = node[group];
                }
                foreach (name; names)
                    if (string literal = textOf(owner, name))
                    {
                        found(literal, suffix, (group.length ? "/" ~ group : "") ~ "/" ~ name);
                        return;
                    }
            }
            void list(string group, string[] names, string part, string text)
            {
                if (node.type != JSONType.object || !(group in node) ||
                    node[group].type != JSONType.object) return;
                foreach (name; names)
                    if (auto items = name in node[group])
                    {
                        if (items.type != JSONType.array) return;
                        foreach (i, item; items.array)
                        {
                            long number = i + 1;
                            if (part != "tab")
                            {
                                if (item.type != JSONType.object || !("id" in item) ||
                                    !isNumber(item["id"])) continue;
                                number = item["id"].get!long;
                            }
                            found(textOf(item, text), "#" ~ part ~ "." ~ number.to!string,
                                "/" ~ group ~ "/" ~ name ~ "/" ~ i.to!string ~ "/" ~ text);
                        }
                        return;
                    }
            }
            field("", ["text"], "");
            field("modal", ["title"], "#title");
            field("modal", ["text"], "#message");
            field("textField", ["placeholder"], "#placeholder");
            field("", ["accessibilityName", "a11yName"], "#name");
            field("", ["accessibilityDescription", "a11yDesc"], "#description");
            list("dropdown", ["items", "dropdownItems"], "item", "label");
            list("modal", ["actions", "modalActions"], "action", "label");
            list("collection", ["items", "collectionItems"], "row", "text");
            list("tabs", ["items", "tabItems"], "tab", "label");
            foreach (group; ["children", "modalHeader", "modalBody", "modalFooter", "header", "body", "footer"])
                if (group in node)
                    foreach (i, child; node[group].array)
                        visit(child, path ~ "/" ~ group ~ "/" ~ i.to!string);
        }
        visit(doc["root"], "/root");
    }
    return result;
}

void extractCatalog(string root, ref UiCatalog catalog)
{
    auto found = scan(root);
    foreach (id, binding; found.object)
    {
        string key = catalog.keyFor(id);
        if (!key.length) key = id;
        if (auto old = id in catalog.data["bindings"])
            if ("arguments" in *old) found[id]["arguments"] = (*old)["arguments"];
        found[id]["key"] = key;
        auto messages = catalog.data["locales"][catalog.fallback]["messages"];
        if (!(key in messages)) catalog.data["locales"][catalog.fallback]["messages"][key] = binding["source"];
    }
    catalog.data["bindings"] = found;
}

/// What is wrong with the message `key` of one locale. `source` is the text it translates.
string[] messageProblems(UiCatalog catalog, string locale, string key, string source)
{
    // The default message names the arguments. It can add `{value}` to the text of a bound label.
    if (auto original = key in catalog.data["locales"][catalog.fallback]["messages"])
    {
        string text = original.type == JSONType.string ? original.str : member(*original, "other");
        if (text.length) source = text;
    }
    auto value = key in catalog.data["locales"][locale]["messages"];
    if (!value || (value.type == JSONType.string && !value.str.length)) return ["missing translation"];
    string[] problems;
    void compare(string text, string form)
    {
        // A form such as "one" may leave an argument out, as in "Last life".
        auto wanted = placeholders(source), used = placeholders(text);
        if (form.length && form != "other " ? used.any!(name => !wanted.canFind(name)) : used != wanted)
            problems ~= form ~ "placeholder mismatch";
        foreach (placeholder; messagePlaceholders(text))
            if (!placeholder.valid)
                problems ~= form ~ "unknown format {" ~ placeholder.name ~ ", " ~ placeholder.kind ~
                    (placeholder.option.length ? ", " ~ placeholder.option : "") ~ "}";
    }
    if (value.type == JSONType.string) compare(value.str, "");
    else foreach (form, text; value.object) compare(text.str, form ~ " ");
    return problems;
}

/// A message of the project as one locale shows it.
struct CatalogRow
{
    string key;
    /// The text of the interface file. Empty for a message that only scripts use.
    string source;
    /// The text shown, and the locale that supplies it. `origin` is empty when none does.
    string shown, origin;
    /// The bindings `screen.control` that use the message, and where the first one is.
    string[] bindings;
    string location;
    string[] problems;
}

/// Every message of the catalog, in order of its key.
CatalogRow[] catalogRows(UiCatalog catalog, string locale)
{
    import std.algorithm : sort;
    CatalogRow[string] rows;
    foreach (id, binding; catalog.data["bindings"].object)
    {
        string key = member(binding, "key");
        auto row = rows.get(key, CatalogRow(key, member(binding, "source")));
        row.bindings ~= id;
        rows[key] = row;
    }
    foreach (name; catalog.locales)
        foreach (key, value; catalog.data["locales"][name]["messages"].object)
            if (!(key in rows)) rows[key] = CatalogRow(key);
    CatalogRow[] result = rows.values;
    foreach (ref row; result)
    {
        row.bindings.sort();
        if (row.bindings.length) row.location = member(catalog.data["bindings"][row.bindings[0]], "location");
        foreach (name; catalog.chain(locale))
            if (auto value = row.key in catalog.data["locales"][name]["messages"])
            {
                row.shown = value.type == JSONType.string ? value.str : member(*value, "other");
                if (!row.shown.length) continue;
                row.origin = name;
                break;
            }
        if (!row.origin.length) row.shown = row.source;
        row.problems = messageProblems(catalog, locale, row.key, row.source.length ? row.source : row.shown);
    }
    result.sort!((a, b) => a.key < b.key);
    return result;
}

string[] catalogProblems(string root, UiCatalog catalog)
{
    string[] issues;
    bool[string] checked;
    void check(string where, string key, string source)
    {
        checked[key] = true;
        foreach (name; catalog.locales)
            foreach (problem; messageProblems(catalog, name, key, source))
                issues ~= where ~ " [" ~ name ~ "] " ~ key ~ " " ~ problem;
    }
    foreach (id, source; scan(root).object)
    {
        string key = catalog.keyFor(id);
        string where = source["location"].str ~ " " ~ id;
        if (key.length) check(where, key, source["source"].str);
        else issues ~= where ~ " missing binding";
    }
    // Scripts show these by key. The default locale holds their source text.
    foreach (key, value; catalog.data["locales"][catalog.fallback]["messages"].object)
        if (!(key in checked))
            check("asset/localization.json", key, value.type == JSONType.string ? value.str : member(value, "other"));
    return issues;
}
