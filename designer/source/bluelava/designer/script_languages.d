// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.script_languages;

import bluelava.cooking.project_model : hostScriptBuildNames, isScriptBuildName;
import std.algorithm.searching : endsWith;
import std.file : DirEntry, dirEntries, exists, isDir, isFile, isSymlink, mkdirRecurse, SpanMode, write;
import std.path : baseName, buildNormalizedPath, buildPath, dirName, extension, relativePath, stripExtension;
import std.string : indexOf, startsWith, strip, toLower;

/// Project-relative folder of the script build scripts.
private enum scriptBuildFolder = "project/game/script/src/";

/// Project-relative path of the script build script Designer creates on this platform. Cook, build, and
/// bundle run it for a trusted project (compiling WebAssembly, Java bytecode, or other compiled script
/// artifacts).
version (Windows)
{
    enum scriptBuildScript = scriptBuildFolder ~ "build.bat";
}
else
{
    enum scriptBuildScript = scriptBuildFolder ~ "build.sh";
}

/// Project-relative path of the build script that cook, build, and bundle run on this platform, or null
/// when the project has none. On Windows, `build.bat` is chosen before `build.ps1`.
string projectBuildScript(string projectRoot)
{
    if (projectRoot.length == 0)
    {
        return null;
    }
    foreach (name; hostScriptBuildNames)
    {
        string path = buildPath(projectRoot, scriptBuildFolder ~ name);
        if (exists(path) && isFile(path))
        {
            return scriptBuildFolder ~ name;
        }
    }
    return null;
}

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
    /// True when `scriptBuildScript` compiles this source to bytecode (for example Java `.class`/`.jar`).
    bool compilesToBytecode = false;
}

/// True when `language` is typically compiled by `scriptBuildScript` (to WebAssembly or bytecode).
bool usesScriptBuildScript(const ScriptSyntax language)
{
    return language.compilesToWasm || language.compilesToBytecode;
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
/// WebAssembly also name Sulfur Embed adapters. Shell, Batch, PowerShell, and X3D are detected so build
/// scripts and embedded documents name their language.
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
        ["void", "boolean", "byte", "short", "int", "long", "float", "double", "char", "var"], true, true);
    languages ~= ScriptSyntax("webassembly", "WebAssembly", [".wasm", ".wat"], "webassembly", false,
        ";;", "(;", ";)",
        ["module", "func", "export", "import", "param", "result", "local", "global", "memory", "table",
            "call", "block", "loop", "br", "br_if", "if", "then", "else", "end", "return"],
        ["i32", "i64", "f32", "f64"], false);
    languages ~= ScriptSyntax("shell", "Shell", [".sh"], null, false, "#", null, null,
        ["if", "then", "elif", "else", "fi", "for", "in", "do", "done", "while", "case", "esac",
            "function", "return", "exit", "set", "local", "export"],
        null, false);
    languages ~= ScriptSyntax("batch", "Batch", [".bat"], null, false, "::", null, null,
        ["call", "do", "echo", "else", "errorlevel", "exist", "exit", "for", "goto", "if", "in", "not",
            "rem", "set", "setlocal", "endlocal"],
        null, false);
    languages ~= ScriptSyntax("powershell", "PowerShell", [".ps1"], null, false, "#", "<#", "#>",
        ["if", "elseif", "else", "foreach", "for", "in", "while", "do", "switch", "function", "param",
            "return", "exit", "try", "catch", "finally", "throw"],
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
/// Embed adapter. `buildScript` is the result of `projectBuildScript`, or null when there is none.
string scriptLanguageSummary(const ScriptSyntax language, string buildScript)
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
    if (usesScriptBuildScript(language) && buildScript.length != 0)
    {
        text ~= " Cook, build, and bundle run " ~ buildScript ~ " when the project is trusted.";
    }
    return text;
}

/// Default project-relative folder where new game scripts are created.
enum defaultScriptFolder = "project/game/script";

/// Authoring languages offered by the New Script dialog.
ScriptSyntax[] creatableScriptLanguages()
{
    ScriptSyntax[] result;
    foreach (id; ["javascript", "python", "java", "d", "typescript"])
    {
        ScriptSyntax language;
        if (languageById(id, language))
        {
            result ~= language;
        }
    }
    return result;
}

/// Minimal starter source for a newly created script. Lifecycle methods match the runtime
/// contract in `core/source/bluelava/core/scripting_runtime.d` (`callEntry`), which passes
/// `(domain, entity, deltaNs)` as three `i64` (`long`) values to every `ScriptEntryPoints` phase.
string scriptTemplate(const ScriptSyntax language, string stem)
{
    switch (language.id)
    {
        case "javascript":
            return "// " ~ stem ~ "\n" ~
                "// Descriptor entryPoints: {\"initialize\": \"on_init\", \"update\": \"on_update\"}\n" ~
                "function on_init(domain, entity, deltaNs) {\n}\n\n" ~
                "function on_update(domain, entity, deltaNs) {\n" ~
                "    const dt = Number(deltaNs) / 1e9;\n" ~
                "}\n";
        case "python":
            return "# " ~ stem ~ "\n" ~
                "# Descriptor entryPoints: {\"initialize\": \"on_init\", \"update\": \"on_update\"}\n" ~
                "def on_init(domain, entity, delta_ns):\n    pass\n\n" ~
                "def on_update(domain, entity, delta_ns):\n    dt = delta_ns / 1e9\n";
        case "java":
            string className = javaClassName(stem);
            return "// " ~ stem ~ "\n" ~
                "// Descriptor entryPoints: {\"initialize\": \"on_init\", \"update\": \"on_update\"}\n" ~
                "public class " ~ className ~ " {\n" ~
                "    public static void on_init(long domain, long entity, long deltaNs) {\n" ~
                "    }\n\n" ~
                "    public static void on_update(long domain, long entity, long deltaNs) {\n" ~
                "        double dt = deltaNs / 1e9;\n" ~
                "    }\n" ~
                "}\n";
        case "d":
            return "// " ~ stem ~ "\n" ~
                "// Descriptor entryPoints: {\"initialize\": \"on_init\", \"update\": \"on_update\"}\n" ~
                "module " ~ safeModuleName(stem) ~ ";\n\n" ~
                "void on_init(long domain, long entity, long deltaNs)\n{\n}\n\n" ~
                "void on_update(long domain, long entity, long deltaNs)\n{\n" ~
                "    double dt = deltaNs / 1e9;\n}\n";
        case "typescript":
            return "// " ~ stem ~ "\n" ~
                "// Descriptor entryPoints: {\"initialize\": \"on_init\", \"update\": \"on_update\"}\n" ~
                "export function on_init(domain: number | bigint, entity: number | bigint, deltaNs: number | bigint): void {\n}\n\n" ~
                "export function on_update(domain: number | bigint, entity: number | bigint, deltaNs: number | bigint): void {\n" ~
                "    const dt = Number(deltaNs) / 1e9;\n" ~
                "}\n";
        default:
            return "";
    }
}

private string javaClassName(string stem)
{
    import std.ascii : isAlphaNum, toUpper;
    char[] result;
    bool upperNext = true;
    foreach (c; stem)
    {
        if (!isAlphaNum(c))
        {
            upperNext = true;
            continue;
        }
        result ~= upperNext ? cast(char) toUpper(c) : c;
        upperNext = false;
    }
    if (result.length == 0 || (result[0] >= '0' && result[0] <= '9'))
    {
        return "GameScript" ~ result.idup;
    }
    return result.idup;
}

private string safeModuleName(string stem)
{
    import std.ascii : isAlphaNum, toLower;
    char[] result;
    foreach (c; stem)
    {
        if (isAlphaNum(c) || c == '_')
        {
            result ~= cast(char) toLower(c);
        }
        else if (c == '-' && result.length != 0 && result[$ - 1] != '_')
        {
            result ~= '_';
        }
    }
    if (result.length == 0 || (result[0] >= '0' && result[0] <= '9'))
    {
        return "script_" ~ result.idup;
    }
    return result.idup;
}

/// Validates a New Script name, project-relative folder, and language without touching disk.
/// Rejects paths outside `project/game/script` and refuses to overwrite an existing file.
bool validateNewScript(string projectRoot, string rawName, string rawFolder, const ScriptSyntax language,
    out string scriptPath, out string relativeOut, out string error)
{
    if (projectRoot.length == 0 || !exists(projectRoot) || !isDir(projectRoot))
    {
        error = "Open a project before creating a script.";
        return false;
    }
    if (language.extensions.length == 0)
    {
        error = "Choose a supported script language.";
        return false;
    }
    string name = rawName.strip;
    if (name.length == 0)
    {
        error = "Enter a script name.";
        return false;
    }
    if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0 || name.indexOf('\0') >= 0 ||
        name.indexOf("..") >= 0 || name[0] == '.')
    {
        error = "Use a file name without folders or leading dots.";
        return false;
    }
    string ext = extension(name).toLower();
    string fileName = name;
    if (ext.length == 0)
    {
        fileName = name ~ language.extensions[0];
    }
    else
    {
        bool matches = false;
        foreach (allowed; language.extensions)
        {
            if (ext == allowed)
            {
                matches = true;
                break;
            }
        }
        if (!matches)
        {
            error = "Use the " ~ language.extensions[0] ~ " extension for " ~ language.displayName ~ ".";
            return false;
        }
    }
    string stem = stripExtension(fileName);
    if (stem.length == 0)
    {
        error = "Enter a script name.";
        return false;
    }
    foreach (c; stem)
    {
        bool valid = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '_' || c == '-';
        if (!valid)
        {
            error = "Script names may contain only letters, digits, underscores, and hyphens.";
            return false;
        }
    }
    string folder = rawFolder.strip;
    if (folder.length == 0)
    {
        folder = defaultScriptFolder;
    }
    if (folder.indexOf('\0') >= 0 || folder.indexOf("..") >= 0 || folder[0] == '/' || folder[0] == '\\' ||
        (folder.length >= 2 && folder[1] == ':'))
    {
        error = "Use a project-relative location under " ~ defaultScriptFolder ~ ".";
        return false;
    }
    string scriptsRoot = buildNormalizedPath(projectRoot, "project", "game", "script");
    string targetDir = buildNormalizedPath(projectRoot, folder);
    if (targetDir != scriptsRoot && !targetDir.startsWith(scriptsRoot ~ "/") &&
        !targetDir.startsWith(scriptsRoot ~ "\\"))
    {
        error = "Scripts must be placed inside " ~ defaultScriptFolder ~ ".";
        return false;
    }
    if (language.id == "java")
    {
        fileName = javaClassName(stem) ~ ".java";
    }
    scriptPath = buildNormalizedPath(targetDir, fileName);
    if (exists(scriptPath))
    {
        relativeOut = relativePath(scriptPath, projectRoot);
        error = "A file already exists at " ~ relativeOut ~ ". Choose a different name.";
        return false;
    }
    relativeOut = relativePath(scriptPath, projectRoot);
    error = null;
    return true;
}

/// Creates a new script file under `project/game/script` without overwriting existing files.
bool createProjectScript(string projectRoot, string rawName, string rawFolder, string languageId,
    out FoundScript created, out string error)
{
    ScriptSyntax language;
    if (!languageById(languageId, language) || language.id == "webassembly" || language.id == "shell" ||
        language.id == "batch" || language.id == "powershell" || language.id == "x3d" || language.id == "x3dv")
    {
        error = "Choose a supported script language.";
        return false;
    }
    string scriptPath;
    string relative;
    if (!validateNewScript(projectRoot, rawName, rawFolder, language, scriptPath, relative, error))
    {
        return false;
    }
    try
    {
        string parent = dirName(scriptPath);
        if (!exists(parent))
        {
            mkdirRecurse(parent);
        }
        if (exists(scriptPath))
        {
            error = "A file already exists at " ~ relative ~ ". Choose a different name.";
            return false;
        }
        string stem = stripExtension(baseName(scriptPath));
        write(scriptPath, scriptTemplate(language, stem));
    }
    catch (Exception ex)
    {
        error = "Could not create " ~ relative ~ ": " ~ ex.msg;
        return false;
    }
    created.path = scriptPath;
    created.relative = relative;
    created.languageId = language.id;
    created.label = relative ~ " - " ~ language.displayName;
    error = null;
    return true;
}

/// Starter build script for this platform, invoked by cook, build, and bundle when trusted.
string scriptBuildTemplate()
{
    version (Windows)
    {
        return "@echo off\r\n" ~
            "setlocal\r\n\r\n" ~
            ":: Runs from project\\game\\script\\src during cook, build, and bundle\r\n" ~
            ":: when \"Compile during cook and build\" is enabled under Execution trust.\r\n" ~
            ":: Compile WebAssembly, Java bytecode, or other script artifacts into\r\n" ~
            ":: project\\game\\script. End each command with || exit /b 1 to stop on errors,\r\n" ~
            ":: and use call to run another .bat or .cmd file. Examples:\r\n" ~
            "::   javac -d ..\\build ..\\*.java || exit /b 1\r\n" ~
            "::   jar --create --file ..\\game.jar -C ..\\build . || exit /b 1\r\n" ~
            "::   ldc2 -mtriple=wasm32-unknown-wasi -of=..\\game.wasm game.d || exit /b 1\r\n";
    }
    else
    {
        return "#!/usr/bin/env bash\n" ~
            "set -euo pipefail\n\n" ~
            "# Runs from project/game/script/src during cook, build, and bundle\n" ~
            "# when \"Compile during cook and build\" is enabled under Execution trust.\n" ~
            "# Compile WebAssembly, Java bytecode, or other script artifacts into ../\n" ~
            "# (project/game/script/). Examples:\n" ~
            "#   javac -d ../build ../*.java && jar --create --file ../game.jar -C ../build .\n" ~
            "#   ldc2 -mtriple=wasm32-unknown-wasi -of=../game.wasm game.d\n";
    }
}

/// Creates `scriptBuildScript` unless the project already has a build script for this platform.
bool createScriptBuildScript(string projectRoot, out FoundScript created, out string error)
{
    if (projectRoot.length == 0 || !exists(projectRoot) || !isDir(projectRoot))
    {
        error = "Open a project before creating a build script.";
        return false;
    }
    string scriptPath = buildNormalizedPath(projectRoot, scriptBuildScript);
    string existing = projectBuildScript(projectRoot);
    if (existing.length != 0 || exists(scriptPath))
    {
        error = (existing.length != 0 ? existing : scriptBuildScript) ~ " already exists.";
        return false;
    }
    try
    {
        string parent = dirName(scriptPath);
        if (!exists(parent))
        {
            mkdirRecurse(parent);
        }
        write(scriptPath, scriptBuildTemplate());
        version (Posix)
        {
            import std.file : getAttributes, setAttributes;
            import core.sys.posix.sys.stat : S_IXUSR, S_IXGRP, S_IXOTH;

            setAttributes(scriptPath, getAttributes(scriptPath) | S_IXUSR | S_IXGRP | S_IXOTH);
        }
    }
    catch (Exception ex)
    {
        error = "Could not create " ~ scriptBuildScript ~ ": " ~ ex.msg;
        return false;
    }
    created.path = scriptPath;
    created.relative = scriptBuildScript;
    created.label = scriptBuildScript ~ " - Script build";
    ScriptSyntax language;
    if (languageForPath(scriptPath, language))
    {
        created.languageId = language.id;
    }
    created.buildScript = true;
    error = null;
    return true;
}

/// Explains how to compile, register, or enable `script` for runtime execution. `buildScript` is the
/// result of `projectBuildScript`, or null when there is none.
string scriptRegistrationGuidance(const FoundScript script, const ScriptSyntax language,
    string buildScript = null, bool compileEnabled = false)
{
    if (script.buildScript && script.relative != buildScript)
    {
        return "Runtime: Cook, Build, and Bundle do not run this build script on this computer. Windows runs " ~
            "build.bat, or build.ps1 when there is no build.bat. Linux runs build.sh.";
    }
    if (script.buildScript)
    {
        return compileEnabled
            ? "Runtime: runs during Cook, Build, and Bundle to compile WebAssembly, Java bytecode, or other script artifacts."
            : "Runtime: Cook, Build, and Bundle will skip this build script until \"Compile during cook and build\" is enabled under Execution trust (Project / Game).";
    }
    if (script.embeddedDocument)
    {
        return "Runtime: embedded scripts are governed by the Embedded / X3D trust tab.";
    }
    string rel = script.relative;
    enum scriptPrefix = "project/game/script/";
    enum winPrefix = "project\\game\\script\\";
    string subPath = rel.startsWith(scriptPrefix) ? rel[scriptPrefix.length .. $]
        : rel.startsWith(winPrefix) ? rel[winPrefix.length .. $] : baseName(rel);
    string stem = stripExtension(baseName(subPath));
    string buildName = buildScript.length != 0 ? buildScript : scriptBuildScript;
    string buildNote = buildScript.length != 0
        ? (compileEnabled ? buildScript ~ " is present and enabled."
            : buildScript ~ " is present; enable \"Compile during cook and build\" under Execution trust.")
        : scriptBuildScript ~ " is missing; use Create build script to add it.";
    if (language.compilesToBytecode)
    {
        return "To run this script: compile it to bytecode (.class/.jar) via " ~ buildName ~
            " (" ~ buildNote ~ "), choose the compiled class or JAR and its entry class, attach it, " ~
            "and enable " ~ language.displayName ~ " in Execution trust (Project / Game).";
    }
    if (language.embedAdapter.length != 0 && language.id != "webassembly")
    {
        return "To run this script: add project/game/script/" ~ stem ~ ".json " ~
            "(\"resource\": \"game://@script:" ~ subPath ~ "\", \"language\": \"" ~ language.embedAdapter ~
            "\"), list \"@script:" ~ stem ~ "\" in project/game/manifest.json under \"scripts\", " ~
            "and enable " ~ language.displayName ~ " in Execution trust (Project / Game).";
    }
    if (language.compilesToWasm)
    {
        return "To run this script: compile it to WebAssembly via " ~ buildName ~
            " (" ~ buildNote ~ "), add a descriptor referencing the .wasm output, list \"@script:<name>\" in " ~
            "project/game/manifest.json under \"scripts\", and enable WASM in Execution trust.";
    }
    if (language.id == "webassembly")
    {
        return "To run this module: reference it from a script descriptor in project/game/script/, " ~
            "list \"@script:<name>\" in project/game/manifest.json under \"scripts\", " ~
            "and enable WASM in Execution trust (Project / Game).";
    }
    return "To run this script: add a descriptor in project/game/script/ and list it in " ~
        "project/game/manifest.json under \"scripts\".";
}

struct ScriptFunctionInfo
{
    string name;
    size_t parameterCount;
    bool compatible;
}

/// True when `name` is a valid UI handler function identifier (`[A-Za-z_][A-Za-z0-9_]*`).
bool validHandlerName(string name)
{
    if (name.length == 0)
    {
        return false;
    }
    foreach (index, char c; name)
    {
        bool alpha = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
        bool digit = c >= '0' && c <= '9';
        if (index == 0 ? !alpha : !(alpha || digit))
        {
            return false;
        }
    }
    return true;
}

/// Detects standard gameplay lifecycle entry points (`on_init`, `on_update`) in `source`.
string[string] detectScriptEntryPoints(const ScriptSyntax language, string source)
{
    string[string] entryPoints;
    foreach (fn; discoverScriptFunctions(language, source))
    {
        if (fn.name == "on_init")
        {
            entryPoints["initialize"] = "on_init";
        }
        else if (fn.name == "on_update")
        {
            entryPoints["update"] = "on_update";
        }
    }
    return entryPoints;
}

/// Discovers top-level callable function declarations in `source` for `language`.
/// Uses `tokenize` so comments and string literals are ignored.
ScriptFunctionInfo[] discoverScriptFunctions(const ScriptSyntax language, string source)
{
    struct Lexeme
    {
        ScriptToken.Kind kind;
        string text;
        bool atColumnZero;
    }

    Lexeme[] lexemes;
    bool lineStart = true;
    foreach (token; tokenize(language, source))
    {
        if (token.kind == ScriptToken.Kind.comment)
        {
            if (token.text.indexOf('\n') >= 0)
            {
                lineStart = token.text.endsWith("\n");
            }
            else
            {
                lineStart = false;
            }
            continue;
        }
        if (token.kind == ScriptToken.Kind.other)
        {
            if (token.text == "\n")
            {
                lineStart = true;
                continue;
            }
            if (token.text == " " || token.text == "\t" || token.text == "\r")
            {
                lineStart = false;
                continue;
            }
        }
        lexemes ~= Lexeme(token.kind, token.text, lineStart);
        lineStart = false;
    }

    bool countParams(size_t openParen, out size_t count, out size_t closeParen)
    {
        if (openParen >= lexemes.length || lexemes[openParen].text != "(")
        {
            return false;
        }
        size_t depth = 0;
        size_t angleDepth = 0;
        bool hasContent = false;
        size_t commas = 0;
        for (size_t i = openParen; i < lexemes.length; ++i)
        {
            string t = lexemes[i].text;
            if (t == "(" || t == "[" || t == "{")
            {
                if (i == openParen)
                {
                    depth = 1;
                    continue;
                }
                ++depth;
                hasContent = true;
                continue;
            }
            if (t == ")" || t == "]" || t == "}")
            {
                if (depth == 1 && t == ")")
                {
                    count = hasContent ? commas + 1 : 0;
                    closeParen = i;
                    return true;
                }
                if (depth > 0)
                {
                    --depth;
                }
                continue;
            }
            if (t == "<")
            {
                ++angleDepth;
                hasContent = true;
                continue;
            }
            if (t == ">" && angleDepth > 0)
            {
                --angleDepth;
                continue;
            }
            if (depth == 1 && angleDepth == 0 && t == ",")
            {
                ++commas;
            }
            else if (depth >= 1)
            {
                hasContent = true;
            }
        }
        return false;
    }

    ScriptFunctionInfo[] result;
    void record(string name, size_t paramCount)
    {
        if (!validHandlerName(name))
        {
            return;
        }
        bool compat = paramCount == 0;
        foreach (ref existing; result)
        {
            if (existing.name == name)
            {
                if (!compat)
                {
                    existing.parameterCount = paramCount;
                    existing.compatible = false;
                }
                return;
            }
        }
        result ~= ScriptFunctionInfo(name, paramCount, compat);
    }

    bool isWordToken(size_t index)
    {
        return index < lexemes.length && lexemes[index].kind != ScriptToken.Kind.stringLiteral &&
            lexemes[index].kind != ScriptToken.Kind.number && validHandlerName(lexemes[index].text);
    }

    size_t braceDepth = 0;
    for (size_t i = 0; i < lexemes.length; ++i)
    {
        string text = lexemes[i].text;
        if (text == "{")
        {
            ++braceDepth;
            continue;
        }
        if (text == "}")
        {
            if (braceDepth > 0)
            {
                --braceDepth;
            }
            continue;
        }

        if (language.id == "javascript" || language.id == "typescript")
        {
            if (braceDepth != 0)
            {
                continue;
            }
            if (text == "function")
            {
                size_t nameIdx = i + 1;
                if (nameIdx < lexemes.length && lexemes[nameIdx].text == "*")
                {
                    ++nameIdx;
                }
                size_t paramCount;
                size_t closeParen;
                if (isWordToken(nameIdx) && countParams(nameIdx + 1, paramCount, closeParen))
                {
                    record(lexemes[nameIdx].text, paramCount);
                    i = closeParen;
                }
                continue;
            }
            if ((text == "const" || text == "let" || text == "var") &&
                i + 2 < lexemes.length && isWordToken(i + 1) && lexemes[i + 2].text == "=")
            {
                size_t rhs = i + 3;
                if (rhs < lexemes.length && lexemes[rhs].text == "async")
                {
                    ++rhs;
                }
                if (rhs < lexemes.length && lexemes[rhs].text == "function")
                {
                    ++rhs;
                    if (rhs < lexemes.length && lexemes[rhs].text == "*")
                    {
                        ++rhs;
                    }
                    size_t paramCount;
                    size_t closeParen;
                    if (countParams(rhs, paramCount, closeParen))
                    {
                        record(lexemes[i + 1].text, paramCount);
                        i = closeParen;
                    }
                }
                else
                {
                    size_t paramCount;
                    size_t closeParen;
                    if (countParams(rhs, paramCount, closeParen) &&
                        closeParen + 2 < lexemes.length &&
                        lexemes[closeParen + 1].text == "=" &&
                        lexemes[closeParen + 2].text == ">")
                    {
                        record(lexemes[i + 1].text, paramCount);
                        i = closeParen + 2;
                    }
                }
                continue;
            }
        }
        else if (language.id == "python")
        {
            if (text == "def" && isWordToken(i + 1))
            {
                bool topLevel = lexemes[i].atColumnZero ||
                    (i > 0 && lexemes[i - 1].text == "async" && lexemes[i - 1].atColumnZero);
                size_t paramCount;
                size_t closeParen;
                if (topLevel && countParams(i + 2, paramCount, closeParen))
                {
                    record(lexemes[i + 1].text, paramCount);
                    i = closeParen;
                }
            }
        }
        else if (language.id == "java")
        {
            if (braceDepth == 1 && text == "static" && i + 3 < lexemes.length &&
                isWordToken(i + 1) && isWordToken(i + 2))
            {
                size_t paramCount;
                size_t closeParen;
                if (countParams(i + 3, paramCount, closeParen))
                {
                    record(lexemes[i + 2].text, paramCount);
                    i = closeParen;
                }
            }
        }
        else if (language.id == "d")
        {
            if (braceDepth == 0 && isWordToken(i) && isWordToken(i + 1) &&
                i + 2 < lexemes.length && lexemes[i + 2].text == "(")
            {
                string lead = text;
                if (lead != "if" && lead != "else" && lead != "for" && lead != "foreach" &&
                    lead != "while" && lead != "switch" && lead != "catch" && lead != "return" &&
                    lead != "struct" && lead != "class" && lead != "interface" && lead != "enum")
                {
                    size_t paramCount;
                    size_t closeParen;
                    if (countParams(i + 2, paramCount, closeParen))
                    {
                        record(lexemes[i + 1].text, paramCount);
                        i = closeParen;
                    }
                }
            }
        }
    }
    return result;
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
    foreach (name; ["build.sh", "build.bat", "build.ps1"])
    {
        FoundScript script;
        script.relative = scriptBuildFolder ~ name;
        script.path = buildNormalizedPath(projectRoot, script.relative);
        ScriptSyntax language;
        if (!exists(script.path) || !isFile(script.path) || !languageForPath(script.path, language))
        {
            continue;
        }
        script.label = script.relative ~ " - Script build";
        script.languageId = language.id;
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
            else if (isScriptBuildName(name))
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
