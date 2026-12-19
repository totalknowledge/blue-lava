// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.script_languages;

import std.algorithm.searching : endsWith;
import std.file : DirEntry, dirEntries, exists, isDir, isFile, isSymlink, SpanMode;
import std.path : baseName, buildPath, relativePath;
import std.string : toLower;

/// Project-relative path of the Wasm build script cook, build, and bundle run for a trusted project.
enum scriptBuildScript = "project/game/script/src/build.sh";

/// One authoring language. Add a value to `scriptLanguages` to extend the Script Editor.
struct ScriptSyntax
{
    string id;
    string displayName;
    string[] extensions;
    /// Sulfur Embed adapter name when this source can run without a Wasm compile. Empty when it cannot.
    string embedAdapter;
    /// True when `scriptBuildScript` compiles this source to WebAssembly during cook, build, and bundle.
    bool compilesToWasm;
    string lineComment;
    string blockCommentStart;
    string blockCommentEnd;
    string[] keywords;
    /// Built-in type names the editor colors as types.
    string[] types;
    /// True when an identifier that starts with a capital letter names a type, as in D, Java, and X3D.
    bool capitalizedTypes;
}

struct ScriptToken
{
    enum Kind
    {
        other,
        keyword,
        comment,
        stringLiteral,
        number,
        typeName,
    }

    Kind kind;
    string text;
}

struct FoundScript
{
    string path;
    string relative;
    string label;
    string languageId;
    bool embeddedDocument;
    bool buildScript;
}

/// Languages the Script Editor detects from a file extension. D, JavaScript, and TypeScript are the
/// sources a project's `scriptBuildScript` usually compiles to Wasm. JavaScript, Python, Java, and
/// WebAssembly also name Sulfur Embed adapters. Shell and X3D are detected so the project build script
/// and embedded documents name their language.
ScriptSyntax[] scriptLanguages()
{
    ScriptSyntax[] languages;
    languages ~= ScriptSyntax("d", "D", [".d"], null, true, "//", "/*", "*/",
        ["module", "import", "struct", "class", "interface", "enum", "union", "alias", "return", "if",
            "else", "for", "foreach", "while", "do", "switch", "case", "default", "break", "continue",
            "new", "null", "true", "false", "this", "const", "immutable", "auto", "static", "private",
            "public", "package", "ref", "out", "in", "scope", "nothrow", "pure", "try", "catch", "finally",
            "throw"],
        ["void", "bool", "byte", "ubyte", "short", "ushort", "int", "uint", "long", "ulong", "float",
            "double", "real", "char", "wchar", "dchar", "string", "size_t"],
        true);
    languages ~= ScriptSyntax("javascript", "JavaScript", [".js", ".mjs"], "javascript", true,
        "//", "/*", "*/",
        ["function", "const", "let", "var", "return", "if", "else", "for", "while", "do", "switch",
            "case", "default", "break", "continue", "new", "class", "extends", "import", "export", "from",
            "async", "await", "try", "catch", "finally", "throw", "typeof", "instanceof", "null",
            "undefined", "true", "false", "this"],
        null, true);
    languages ~= ScriptSyntax("typescript", "TypeScript", [".ts", ".tsx"], null, true,
        "//", "/*", "*/",
        ["function", "const", "let", "var", "return", "if", "else", "for", "while", "switch", "case",
            "default", "break", "continue", "new", "class", "extends", "implements", "interface", "type",
            "enum", "import", "export", "from", "async", "await", "try", "catch", "finally", "throw",
            "null", "undefined", "true", "false", "this", "readonly", "public", "private"],
        ["void", "number", "string", "boolean", "any", "unknown", "never", "object"], true);
    languages ~= ScriptSyntax("python", "Python", [".py"], "python", false, "#", null, null,
        ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or",
            "import", "from", "as", "with", "try", "except", "finally", "raise", "lambda", "pass",
            "break", "continue", "yield", "None", "True", "False", "self"],
        ["int", "float", "str", "bool", "list", "dict", "tuple", "set", "bytes"], true);
    languages ~= ScriptSyntax("java", "Java", [".java"], "java", false, "//", "/*", "*/",
        ["class", "interface", "enum", "extends", "implements", "return", "if", "else", "for", "while",
            "do", "switch", "case", "default", "break", "continue", "new", "import", "package", "public",
            "private", "protected", "static", "final", "try", "catch", "finally", "throw", "throws",
            "null", "true", "false", "this"],
        ["void", "boolean", "byte", "short", "int", "long", "float", "double", "char", "var"], true);
    languages ~= ScriptSyntax("webassembly", "WebAssembly", [".wasm", ".wat"], "webassembly", false,
        ";;", "(;", ";)",
        ["module", "func", "export", "import", "param", "result", "local", "global", "memory", "table",
            "call", "block", "loop", "br", "br_if", "if", "then", "else", "end", "return"],
        ["i32", "i64", "f32", "f64"], false);
    languages ~= ScriptSyntax("shell", "Shell", [".sh"], null, false, "#", null, null,
        ["if", "then", "elif", "else", "fi", "for", "in", "do", "done", "while", "case", "esac",
            "function", "return", "exit", "set", "local", "export"],
        null, false);
    languages ~= ScriptSyntax("x3d", "X3D", [".x3d"], null, false, null, "<!--", "-->",
        ["DEF", "USE", "containerField", "name", "type", "accessType", "value", "url", "fromNode",
            "fromField", "toNode", "toField"],
        null, true);
    languages ~= ScriptSyntax("x3dv", "X3D Classic", [".x3dv"], null, false, "#", null, null,
        ["DEF", "USE", "ROUTE", "TO", "PROTO", "EXTERNPROTO", "IS", "field", "inputOnly", "outputOnly",
            "initializeOnly", "inputOutput", "TRUE", "FALSE", "NULL"],
        null, true);
    return languages;
}

bool languageById(string id, out ScriptSyntax language)
{
    foreach (candidate; scriptLanguages())
    {
        if (candidate.id == id)
        {
            language = candidate;
            return true;
        }
    }
    return false;
}

bool languageForPath(string path, out ScriptSyntax language)
{
    string lower = path.toLower();
    size_t best;
    bool found;
    foreach (candidate; scriptLanguages())
    {
        foreach (extension; candidate.extensions)
        {
            if (lower.endsWith(extension) && extension.length > best)
            {
                language = candidate;
                best = extension.length;
                found = true;
            }
        }
    }
    return found;
}

/// What is true about a selected file: its detected language, how to comment a line, and its Sulfur
/// Embed adapter. `hasBuildScript` adds the project's Wasm build script only when the project has one.
string scriptLanguageSummary(const ScriptSyntax language, bool hasBuildScript)
{
    string text = "Language: " ~ language.displayName ~ ".";
    if (language.lineComment.length != 0)
    {
        text ~= " Line comment: " ~ language.lineComment ~ ".";
    }
    else if (language.blockCommentStart.length != 0)
    {
        text ~= " Comment: " ~ language.blockCommentStart ~ " " ~ language.blockCommentEnd ~ ".";
    }
    if (language.embedAdapter.length != 0)
    {
        text ~= " Sulfur Embed adapter: " ~ language.embedAdapter ~ ".";
    }
    if (language.compilesToWasm && hasBuildScript)
    {
        text ~= " Cook, build, and bundle run " ~ scriptBuildScript ~ " when the project is trusted.";
    }
    return text;
}

/// Classifies comments, strings, numbers, keywords, and type names for `language`. The keyword and
/// type lists are the extension point.
ScriptToken[] tokenize(const ScriptSyntax language, string source)
{
    ScriptToken[] tokens;
    size_t index;
    while (index < source.length)
    {
        if (language.lineComment.length != 0 && startsAt(source, index, language.lineComment))
        {
            size_t end = index;
            while (end < source.length && source[end] != '\n')
            {
                ++end;
            }
            tokens ~= ScriptToken(ScriptToken.Kind.comment, source[index .. end]);
            index = end;
            continue;
        }
        if (language.blockCommentStart.length != 0 && startsAt(source, index, language.blockCommentStart))
        {
            size_t end = index + language.blockCommentStart.length;
            while (end < source.length && !startsAt(source, end, language.blockCommentEnd))
            {
                ++end;
            }
            if (end < source.length)
            {
                end += language.blockCommentEnd.length;
            }
            tokens ~= ScriptToken(ScriptToken.Kind.comment, source[index .. end]);
            index = end;
            continue;
        }
        char quote = source[index];
        if (quote == '"' || quote == '\'')
        {
            size_t end = index + 1;
            while (end < source.length && source[end] != quote && source[end] != '\n')
            {
                if (source[end] == '\\' && end + 1 < source.length)
                {
                    end += 2;
                    continue;
                }
                ++end;
            }
            if (end < source.length && source[end] == quote)
            {
                ++end;
            }
            tokens ~= ScriptToken(ScriptToken.Kind.stringLiteral, source[index .. end]);
            index = end;
            continue;
        }
        if (isWord(source[index]))
        {
            size_t end = index + 1;
            while (end < source.length && isWord(source[end]))
            {
                ++end;
            }
            string word = source[index .. end];
            tokens ~= ScriptToken(wordKind(language, word), word);
            index = end;
            continue;
        }
        tokens ~= ScriptToken(ScriptToken.Kind.other, source[index .. index + 1]);
        ++index;
    }
    return tokens;
}

/// First-party scripts under `project/game/script`, plus X3D documents under scene and asset.
FoundScript[] findProjectScripts(string projectRoot)
{
    FoundScript[] found;
    if (projectRoot.length == 0 || !exists(projectRoot) || !isDir(projectRoot))
    {
        return found;
    }
    string buildScript = buildPath(projectRoot, scriptBuildScript);
    if (exists(buildScript) && isFile(buildScript))
    {
        FoundScript script;
        script.path = buildScript;
        script.relative = scriptBuildScript;
        script.label = scriptBuildScript ~ " - Wasm build";
        script.languageId = "shell";
        script.buildScript = true;
        found ~= script;
    }
    scanScripts(projectRoot, buildPath(projectRoot, "project", "game", "script"), false, 0, found);
    scanScripts(projectRoot, buildPath(projectRoot, "project", "game", "scene"), true, 0, found);
    scanScripts(projectRoot, buildPath(projectRoot, "project", "game", "asset"), true, 0, found);
    return found;
}

private void scanScripts(string projectRoot, string directory, bool documentsOnly, int depth,
    ref FoundScript[] found)
{
    if (depth > 8 || !exists(directory) || !isDir(directory))
    {
        return;
    }
    try
    {
        foreach (DirEntry entry; dirEntries(directory, SpanMode.shallow))
        {
            if (entry.isSymlink)
            {
                continue;
            }
            if (entry.isDir)
            {
                scanScripts(projectRoot, entry.name, documentsOnly, depth + 1, found);
                continue;
            }
            if (!entry.isFile)
            {
                continue;
            }
            string name = baseName(entry.name).toLower();
            bool document = name.endsWith(".x3d") || name.endsWith(".x3dv");
            if (documentsOnly)
            {
                if (!document)
                {
                    continue;
                }
            }
            else if (name == "build.sh")
            {
                continue;
            }
            ScriptSyntax language;
            bool known = languageForPath(entry.name, language);
            if (!known && !document)
            {
                continue;
            }
            FoundScript script;
            script.path = entry.name;
            script.relative = relativePath(entry.name, projectRoot);
            script.embeddedDocument = document;
            if (document)
            {
                script.languageId = "x3d";
                script.label = script.relative ~ " - Embedded document";
            }
            else
            {
                script.languageId = language.id;
                script.label = script.relative ~ " - " ~ language.displayName;
            }
            found ~= script;
        }
    }
    catch (Exception)
    {
    }
}

private bool startsAt(string source, size_t index, string token)
{
    return token.length != 0 && index + token.length <= source.length &&
        source[index .. index + token.length] == token;
}

private bool isWord(char character)
{
    return (character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z') ||
        (character >= '0' && character <= '9') || character == '_';
}

private ScriptToken.Kind wordKind(const ScriptSyntax language, string word)
{
    if (word[0] >= '0' && word[0] <= '9')
    {
        return ScriptToken.Kind.number;
    }
    foreach (keyword; language.keywords)
    {
        if (keyword == word)
        {
            return ScriptToken.Kind.keyword;
        }
    }
    foreach (type; language.types)
    {
        if (type == word)
        {
            return ScriptToken.Kind.typeName;
        }
    }
    if (language.capitalizedTypes && word[0] >= 'A' && word[0] <= 'Z')
    {
        return ScriptToken.Kind.typeName;
    }
    return ScriptToken.Kind.other;
}
