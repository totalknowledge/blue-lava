// SPDX-License-Identifier: MIT
module bluelava.cooking.localization;

public import bluelava.modules.ui.localization;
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
    string json = catalog.data.toPrettyString() ~ "\n";
    // Check edits before replacing the last good catalog.
    auto checked = UiCatalog(json);
    auto path = catalogPath(root);
    mkdirRecurse(dirName(path));
    write(path ~ ".tmp", json);
    rename(path ~ ".tmp", path);
}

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
            string literal = member(node, "text");
            if (literal.length)
            {
                enforce(id.length, file ~ path ~ " needs a stable control identifier");
                string key = screen ~ "." ~ id;
                enforce(!(key in result), "Duplicate localization key " ~ key);
                result[key] = JSONValue(["key": JSONValue(key), "source": JSONValue(literal),
                    "location": JSONValue(file ~ "#" ~ path ~ "/text")]);
            }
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

string[] catalogProblems(string root, UiCatalog catalog)
{
    string[] issues;
    foreach (id, source; scan(root).object)
    {
        string key = catalog.keyFor(id);
        string where = source["location"].str ~ " " ~ id;
        if (!key.length)
        {
            issues ~= where ~ " missing binding";
            continue;
        }
        foreach (name; catalog.locales)
        {
            auto messages = catalog.data["locales"][name]["messages"];
            string label = where ~ " [" ~ name ~ "] " ~ key;
            auto value = key in messages;
            if (!value || (value.type == JSONType.string && !value.str.length))
                issues ~= label ~ " missing translation";
            else
            {
                void check(string text, string form)
                {
                    if (placeholders(text) != placeholders(source["source"].str))
                        issues ~= label ~ " " ~ form ~ " placeholder mismatch";
                }
                if (value.type == JSONType.string) check(value.str, "");
                else foreach (form, text; value.object) check(text.str, form);
            }
        }
    }
    return issues;
}
