// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.script_assist;

import bluelava.designer.script_api_catalog;
import bluelava.designer.script_languages;
import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : join;
import std.conv : to;
import std.string : indexOf, strip, toLower;

/// The name of the script module that holds the engine's functions.
private enum engineModule = "bluelava";
/// A name is completed from this many letters on, unless it follows `bluelava.`.
private enum size_t shortestPrefix = 2;
private enum size_t mostSuggestions = 60;

/// True when the Script Editor completes engine calls and shows argument hints in `language`.
bool assistsLanguage(const ScriptSyntax language)
{
    return language.id == "javascript" || language.id == "python";
}

struct ScriptSuggestion
{
    /// What the list shows: the function and its parameters.
    string label;
    /// The text that replaces the name being typed, and where the caret goes in it.
    string insert;
    size_t caret;
    /// The engine function, or null for a function of the project.
    immutable(ScriptApiFunction)* api;
    ScriptSymbol symbol;
}

/// What the Script Editor knows about the place of the caret.
struct ScriptAssist
{
    ScriptSuggestion[] suggestions;
    /// The text a suggestion replaces.
    size_t start;
    size_t end;
    /// The call around the caret, or the function whose name holds the caret: an engine function or one
    /// of the project. `callName` is null when there is none.
    string callName;
    immutable(ScriptApiFunction)* api;
    ScriptSymbol symbol;
    /// The argument at the caret, counted from 0. `size_t.max` outside the parentheses.
    size_t argument = size_t.max;
}

/// Finds the suggestions and the call at `caret`, a byte offset in `source`. `symbols` are the functions
/// of the project. Reads the text only, so incomplete code works too.
ScriptAssist assistScript(const ScriptSyntax language, string relative, string source, size_t caret,
    const ScriptSymbol[] symbols)
{
    ScriptAssist assist;
    if (!assistsLanguage(language) || caret > source.length)
    {
        return assist;
    }
    bool quoted;
    Piece[] pieces;
    if (!splitAt(language, source, caret, pieces, quoted))
    {
        return assist;
    }
    EngineNames names = engineNames(language, pieces);
    size_t before;
    while (before < pieces.length && pieces[before].offset + pieces[before].text.length < caret)
    {
        ++before;
    }
    assist.start = assist.end = caret;
    size_t current = size_t.max;
    if (!quoted && before < pieces.length && pieces[before].offset < caret && isName(pieces[before].text))
    {
        current = before;
        assist.start = pieces[before].offset;
        assist.end = assist.start + pieces[before].text.length;
    }
    else if (before < pieces.length && pieces[before].offset < caret)
    {
        // The next name goes after this piece.
        ++before;
    }
    findCall(language, relative, pieces, caret, names, symbols, assist);
    if (!quoted)
    {
        bool callback = assist.api !is null && parameterAt(*assist.api, assist.argument).type == "callback";
        suggest(language, relative, source, pieces, current == size_t.max ? before : current,
            source[assist.start .. caret], names, symbols, callback, assist);
    }
    if (assist.callName.length == 0 && current != size_t.max)
    {
        resolve(relative, language, pieces, current, names, symbols, assist);
    }
    return assist;
}

/// The function name at `caret`, also inside a string such as the one that names a callback.
string scriptNameAt(string source, size_t caret)
{
    if (caret > source.length)
    {
        return null;
    }
    size_t start = caret;
    size_t end = caret;
    while (start != 0 && isNameCharacter(source[start - 1]))
    {
        --start;
    }
    while (end < source.length && isNameCharacter(source[end]))
    {
        ++end;
    }
    string name = source[start .. end];
    return isName(name) ? name : null;
}

/// The declarations of `name`, nearest first: those of the file `relative`, then those of its language.
ScriptSymbol[] findScriptDefinitions(const ScriptSymbol[] symbols, string name, string relative, string languageId)
{
    ScriptSymbol[][3] found;
    foreach (ref const symbol; symbols)
    {
        if (symbol.name == name)
        {
            size_t rank = symbol.relative == relative ? 0 : symbol.languageId == languageId ? 1 : 2;
            found[rank] ~= copy(symbol);
        }
    }
    return found[0] ~ found[1] ~ found[2];
}

/// One line of a project script that holds the searched text.
struct ScriptSearchMatch
{
    string relative;
    size_t line;
    string text;
}

/// Finds the lines of `source` that hold `query`, in any case, until `matches` has `limit` entries.
void searchScript(const ScriptSource source, string query, size_t limit, ref ScriptSearchMatch[] matches)
{
    string wanted = query.toLower;
    if (wanted.length == 0)
    {
        return;
    }
    size_t start;
    for (size_t line = 1; start < source.text.length && matches.length < limit; ++line)
    {
        ptrdiff_t length = source.text[start .. $].indexOf('\n');
        string text = length < 0 ? source.text[start .. $] : source.text[start .. start + length];
        if (text.toLower.indexOf(wanted) >= 0)
        {
            matches ~= ScriptSearchMatch(source.relative, line, text.strip);
        }
        start = length < 0 ? source.text.length : start + length + 1;
    }
}

/// `name(first, [second]) -> type`. The argument hint adds the type of each argument as it is typed.
string describeScriptFunction(ref const ScriptApiFunction function_)
{
    string[] parameters;
    foreach (parameter; function_.parameters)
    {
        parameters ~= parameter.optional ? "[" ~ parameter.name ~ "]" : parameter.name;
    }
    if (function_.repeats)
    {
        parameters ~= "...";
    }
    return function_.name ~ "(" ~ parameters.join(", ") ~ ")" ~
        (function_.result.length != 0 ? " -> " ~ function_.result : "");
}

/// The current argument of the call at the caret, its `access` note, and its signature, or null when there
/// is no call. The signature can be long, so it follows the others.
string describeScriptCall(const ScriptAssist assist, string access = null)
{
    if (assist.callName.length == 0)
    {
        return null;
    }
    string signature = assist.api !is null ? describeScriptFunction(*assist.api) :
        assist.symbol.name ~ "(" ~ assist.symbol.parameters.join(", ") ~ ")";
    size_t count = assist.api !is null ? assist.api.parameters.length : assist.symbol.parameters.length;
    string argument;
    if (assist.argument == size_t.max)
    {
        argument = null;
    }
    else if (count == 0)
    {
        argument = "Takes no arguments.";
    }
    else if (assist.argument >= count && !(assist.api !is null && assist.api.repeats))
    {
        argument = "Takes at most " ~ count.to!string ~ (count == 1 ? " argument." : " arguments.");
    }
    else
    {
        string name;
        if (assist.api !is null)
        {
            auto parameter = parameterAt(*assist.api, assist.argument);
            name = parameter.name ~ ": " ~ parameter.type ~ (parameter.optional ? " (optional)" : "");
        }
        else
        {
            name = assist.symbol.parameters[assist.argument];
        }
        argument = "Argument " ~ (assist.argument + 1).to!string ~ ": " ~ name;
    }
    string place = assist.api !is null ? null :
        "Defined at " ~ assist.symbol.relative ~ ":" ~ assist.symbol.line.to!string;
    string[] lines;
    foreach (line; [argument, access, signature, place])
    {
        if (line.length != 0)
        {
            lines ~= line;
        }
    }
    return lines.join("\n");
}

/// The APIs that a script requests and that its project allows, as the Script page shows them.
struct ScriptAccess
{
    /// False when the script has no descriptor, and so no place to request an API.
    bool attached;
    /// True when this project's own settings decide. The base game decides for a mod or expansion.
    bool decides;
    string[] requested;
    bool[string] allowed;
}

/// Says which API `function_` needs and whether the script can use it now.
string describeScriptAccess(ref const ScriptApiFunction function_, const ScriptAccess access)
{
    string needs = "Needs the " ~ function_.surfaces.join(" and ") ~
        (function_.surfaces.length == 1 ? " API. " : " APIs. ");
    if (!access.attached)
    {
        return needs ~ "Attach this script to request it.";
    }
    string[] missing = missingScriptApis(function_, access);
    if (missing.length != 0)
    {
        return needs ~ "This script does not request " ~ missing.join(" or ") ~ ".";
    }
    if (!access.decides)
    {
        return needs ~ "Requested. The base game decides whether it is allowed.";
    }
    string[] refused;
    foreach (surface; function_.surfaces)
    {
        if (!access.allowed.get(surface, false))
        {
            refused ~= surface;
        }
    }
    return refused.length != 0 ? needs ~ "Requested, but this project does not allow " ~ refused.join(" or ") ~ "." :
        needs ~ "Requested and allowed.";
}

/// The same in a few words for the list of suggestions. Null when the script can call the function.
string shortScriptAccess(ref const ScriptApiFunction function_, const ScriptAccess access)
{
    string[] missing = access.attached ? missingScriptApis(function_, access) : function_.surfaces.dup;
    if (missing.length != 0)
    {
        return "needs " ~ missing.join(", ");
    }
    foreach (surface; function_.surfaces)
    {
        if (access.decides && !access.allowed.get(surface, false))
        {
            return surface ~ " not allowed";
        }
    }
    return null;
}

private string[] missingScriptApis(ref const ScriptApiFunction function_, const ScriptAccess access)
{
    string[] missing;
    foreach (surface; function_.surfaces)
    {
        if (!access.requested.canFind(surface))
        {
            missing ~= surface;
        }
    }
    return missing;
}

// --- Reading the text ---

private struct Piece
{
    ScriptToken.Kind kind;
    string text;
    size_t offset;
    bool startsLine;
}

/// How the script names the engine's module and the functions it takes from it.
private struct EngineNames
{
    string[] modules = [engineModule];
    /// Engine function name by the script's own name for it.
    string[string] functions;
}

/// Splits `source` without its spaces and comments. False when `caret` is in a comment.
private bool splitAt(const ScriptSyntax language, string source, size_t caret, out Piece[] pieces, out bool quoted)
{
    size_t offset;
    bool startsLine = true;
    foreach (token; tokenize(language, source))
    {
        size_t end = offset + token.text.length;
        bool inside = caret > offset && caret < end;
        if (token.kind == ScriptToken.Kind.comment)
        {
            // A line comment goes on at its end. A block comment does not once it is closed.
            bool open = language.blockCommentEnd.length == 0 || token.text.length < 4 ||
                token.text[$ - language.blockCommentEnd.length .. $] != language.blockCommentEnd ||
                token.text.startsWith(language.lineComment);
            if (inside || (caret == end && open))
            {
                return false;
            }
        }
        else if (token.text != " " && token.text != "\t" && token.text != "\r" && token.text != "\n")
        {
            if (token.kind == ScriptToken.Kind.stringLiteral)
            {
                bool open = token.text.length < 2 || token.text[$ - 1] != token.text[0];
                quoted = quoted || inside || (caret == end && open);
            }
            pieces ~= Piece(token.kind, token.text, offset, startsLine);
            startsLine = false;
        }
        if (token.text.canFind('\n') && token.kind != ScriptToken.Kind.stringLiteral)
        {
            startsLine = true;
        }
        offset = end;
    }
    return true;
}

private string textAt(const Piece[] pieces, size_t index)
{
    return index < pieces.length ? pieces[index].text : null;
}

private EngineNames engineNames(const ScriptSyntax language, const Piece[] pieces)
{
    EngineNames names;
    string unquoted(size_t index)
    {
        string text = textAt(pieces, index);
        return text.length > 2 && pieces[index].kind == ScriptToken.Kind.stringLiteral ? text[1 .. $ - 1] : null;
    }

    // Reads `name`, `name: local`, and `name as local` from `first` up to `last`.
    void take(size_t first, size_t last)
    {
        for (size_t index = first; index < last; ++index)
        {
            string name = textAt(pieces, index);
            if (!isName(name))
            {
                continue;
            }
            string local = name;
            string link = textAt(pieces, index + 1);
            if (index + 2 < last && (link == ":" || link == "as"))
            {
                index += 2;
                local = textAt(pieces, index);
            }
            names.functions[local] = name;
        }
    }

    foreach (index, piece; pieces)
    {
        if (language.id == "python")
        {
            if (piece.text == "import" && textAt(pieces, index + 1) == engineModule &&
                textAt(pieces, index + 2) == "as" && !(index != 0 && textAt(pieces, index - 2) == "from"))
            {
                names.modules ~= textAt(pieces, index + 3);
            }
            if (piece.text == "from" && textAt(pieces, index + 1) == engineModule &&
                textAt(pieces, index + 2) == "import")
            {
                size_t first = index + 3;
                if (textAt(pieces, first) == "*")
                {
                    foreach (ref function_; scriptApiFunctions())
                    {
                        names.functions[function_.name] = function_.name;
                    }
                    continue;
                }
                bool bracketed = textAt(pieces, first) == "(";
                size_t last = first;
                while (last < pieces.length && (bracketed ? pieces[last].text != ")" : !pieces[last].startsLine))
                {
                    ++last;
                }
                take(first, last);
            }
            continue;
        }
        // `const api = bluelava;` and `const { entity_create } = bluelava;`
        bool assigned = piece.text == engineModule && index >= 2 && pieces[index - 1].text == "=" &&
            textAt(pieces, index + 1) != "." && textAt(pieces, index + 1) != "(";
        // `import * as api from "bluelava";` and `import { entity_create } from "bluelava";`
        bool imported = piece.text == "from" && unquoted(index + 1) == engineModule && index != 0;
        if (!assigned && !imported)
        {
            continue;
        }
        size_t target = assigned ? index - 2 : index - 1;
        if (pieces[target].text == "}")
        {
            size_t open = target;
            while (open != 0 && pieces[open].text != "{")
            {
                --open;
            }
            take(open + 1, target);
        }
        else if (isName(pieces[target].text))
        {
            names.modules ~= pieces[target].text;
        }
    }
    return names;
}

/// The engine function that the name at `index` stands for, or null.
private immutable(ScriptApiFunction)* engineFunction(const Piece[] pieces, size_t index, ref const EngineNames names)
{
    string name = pieces[index].text;
    if (index != 0 && pieces[index - 1].text == ".")
    {
        return followsEngine(pieces, index, names) ? findScriptApiFunction(name) : null;
    }
    auto original = name in names.functions;
    return original is null ? null : findScriptApiFunction(*original);
}

/// True when the piece at `index` comes after `bluelava.`, or after another name of that module.
private bool followsEngine(const Piece[] pieces, size_t index, ref const EngineNames names)
{
    return index >= 2 && pieces[index - 1].text == "." && names.modules.canFind(pieces[index - 2].text) &&
        pieces[index - 2].kind != ScriptToken.Kind.stringLiteral &&
        !(index >= 4 && pieces[index - 3].text == "." && pieces[index - 4].text != "globalThis");
}

/// True when the name at `index` is being declared, so it is no use of a function.
private bool declares(const Piece[] pieces, size_t index)
{
    if (index == 0)
    {
        return false;
    }
    foreach (word; ["function", "def", "class", "const", "let", "var", "import", "from", "as", "extends"])
    {
        if (pieces[index - 1].text == word)
        {
            return true;
        }
    }
    return false;
}

private bool resolve(string relative, const ScriptSyntax language, const Piece[] pieces, size_t index,
    ref const EngineNames names, const ScriptSymbol[] symbols, ref ScriptAssist assist)
{
    string name = pieces[index].text;
    if (auto api = engineFunction(pieces, index, names))
    {
        assist.callName = name;
        assist.api = api;
        return true;
    }
    if (declares(pieces, index) || (pieces[index].kind == ScriptToken.Kind.keyword))
    {
        return false;
    }
    bool member = index != 0 && pieces[index - 1].text == ".";
    bool own = member && index >= 2 && (pieces[index - 2].text == "this" || pieces[index - 2].text == "self");
    if (member && !own)
    {
        return false;
    }
    foreach (symbol; findScriptDefinitions(symbols, name, relative, language.id))
    {
        if (symbol.languageId != language.id || (own && symbol.relative != relative))
        {
            continue;
        }
        if (own && symbol.parameters.length != 0 && symbol.parameters[0] == "self")
        {
            symbol.parameters = symbol.parameters[1 .. $];
        }
        assist.callName = name;
        assist.symbol = symbol;
        return true;
    }
    return false;
}

/// Finds the innermost call whose parentheses hold `caret`.
private void findCall(const ScriptSyntax language, string relative, const Piece[] pieces, size_t caret,
    ref const EngineNames names, const ScriptSymbol[] symbols, ref ScriptAssist assist)
{
    struct Open
    {
        size_t index;
        size_t commas;
    }

    Open[] open;
    foreach (index, piece; pieces)
    {
        if (piece.offset >= caret)
        {
            break;
        }
        if (piece.kind == ScriptToken.Kind.stringLiteral)
        {
            continue;
        }
        if (piece.text == ";" || (piece.startsLine && startsStatement(language, piece.text)))
        {
            // A call that is still being typed does not reach into the next statement.
            while (open.length != 0 && pieces[open[$ - 1].index].text != "{")
            {
                open = open[0 .. $ - 1];
            }
        }
        switch (piece.text)
        {
            case "(": case "[": case "{":
                open ~= Open(index);
                break;
            case ")": case "]": case "}":
                if (open.length != 0)
                {
                    open = open[0 .. $ - 1];
                }
                break;
            case ",":
                if (open.length != 0)
                {
                    ++open[$ - 1].commas;
                }
                break;
            default: break;
        }
    }
    foreach_reverse (place; open)
    {
        string bracket = pieces[place.index].text;
        string previous = place.index == 0 ? null : pieces[place.index - 1].text;
        if (bracket == "{" && (previous == ")" || previous == ">" || previous == "else" || previous == "try" ||
            previous == "do" || previous is null))
        {
            return;
        }
        if (bracket == "(" && isName(previous) && !(place.index >= 2 && declares(pieces, place.index - 1)))
        {
            if (resolve(relative, language, pieces, place.index - 1, names, symbols, assist))
            {
                assist.argument = place.commas;
            }
            // `if (`, `return (` and the like only group. Another name is a call nothing is known about.
            if (pieces[place.index - 1].kind != ScriptToken.Kind.keyword)
            {
                return;
            }
        }
    }
}

private bool startsStatement(const ScriptSyntax language, string word)
{
    static immutable string[] python = ["def", "class", "return", "if", "for", "while", "import", "from", "with",
        "try", "raise", "pass", "break", "continue"];
    static immutable string[] javascript = ["const", "let", "var", "return", "if", "for", "while", "switch", "try",
        "throw", "import", "export"];
    return language.id == "python" ? python.canFind(word) : javascript.canFind(word);
}

private void suggest(const ScriptSyntax language, string relative, string source, const Piece[] pieces, size_t index,
    string prefix, ref const EngineNames names, const ScriptSymbol[] symbols, bool callback, ref ScriptAssist assist)
{
    bool member = index != 0 && textAt(pieces, index - 1) == ".";
    bool engine = member && followsEngine(pieces, index, names);
    if ((member && !engine) || (!engine && prefix.length < shortestPrefix) || (index != 0 && declares(pieces, index)))
    {
        return;
    }
    // A name that is already called keeps its parentheses.
    size_t next = assist.end;
    while (next < source.length && (source[next] == ' ' || source[next] == '\t'))
    {
        ++next;
    }
    bool called = next < source.length && source[next] == '(';
    string wanted = prefix.toLower;
    ScriptSuggestion[][3] found;

    ScriptSuggestion complete(string name, bool parameters, bool call)
    {
        ScriptSuggestion suggestion;
        suggestion.insert = call && !called ? name ~ "()" : name;
        suggestion.caret = call && !called && parameters ? name.length + 1 : suggestion.insert.length;
        return suggestion;
    }

    void add(ScriptSuggestion suggestion, string name)
    {
        ptrdiff_t place = name.toLower.indexOf(wanted);
        if (place >= 0 && (place == 0 || engine || wanted.length > shortestPrefix))
        {
            found[place != 0 ? 2 : suggestion.api is null ? 0 : 1] ~= suggestion;
        }
    }

    if (!engine)
    {
        bool[string] listed;
        foreach (own; [true, false])
        {
            foreach (ref const symbol; symbols)
            {
                if (!symbol.topLevel || symbol.languageId != language.id || (symbol.relative == relative) != own ||
                    symbol.name in listed)
                {
                    continue;
                }
                listed[symbol.name] = true;
                auto suggestion = complete(symbol.name, symbol.parameters.length != 0, !callback);
                suggestion.symbol = copy(symbol);
                suggestion.label = symbol.name ~ "(" ~ symbol.parameters.join(", ") ~ ")" ~
                    (own ? "" : "  " ~ symbol.relative);
                add(suggestion, symbol.name);
            }
        }
    }
    string[string] locals;
    foreach (local, name; names.functions)
    {
        locals[name] = local;
    }
    foreach (ref function_; scriptApiFunctions())
    {
        string local = engine ? function_.name : locals.get(function_.name, null);
        string name = local.length != 0 ? local : names.modules[$ - 1] ~ "." ~ function_.name;
        auto suggestion = complete(name, function_.parameters.length != 0, true);
        suggestion.api = &function_;
        suggestion.label = describeScriptFunction(function_);
        add(suggestion, local.length != 0 ? local : function_.name);
    }
    foreach (ref group; found)
    {
        group.sort!((left, right) => left.label < right.label);
    }
    auto suggestions = found[0] ~ found[1] ~ found[2];
    // A name that is complete needs no suggestion of itself.
    if (suggestions.length == 1 && suggestions[0].insert == prefix)
    {
        suggestions = null;
    }
    assist.suggestions = suggestions.length > mostSuggestions ? suggestions[0 .. mostSuggestions] : suggestions;
}

private ScriptApiParameter parameterAt(ref const ScriptApiFunction function_, size_t argument)
{
    if (function_.parameters.length == 0 || argument == size_t.max ||
        (argument >= function_.parameters.length && !function_.repeats))
    {
        return ScriptApiParameter.init;
    }
    return function_.parameters[argument < function_.parameters.length ? argument : $ - 1];
}

private ScriptSymbol copy(ref const ScriptSymbol symbol)
{
    return ScriptSymbol(symbol.name, symbol.parameters.dup, symbol.relative, symbol.languageId, symbol.line,
        symbol.topLevel);
}

private bool isNameCharacter(char character)
{
    return (character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z') ||
        (character >= '0' && character <= '9') || character == '_';
}

private bool isName(string text)
{
    return text.length != 0 && isNameCharacter(text[0]) && !(text[0] >= '0' && text[0] <= '9');
}
