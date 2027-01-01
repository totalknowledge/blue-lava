// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.script_assist_test;

import bluelava.designer.script_assist;
import bluelava.designer.script_languages;
import std.algorithm.searching : canFind;
import std.string : indexOf;

private ScriptSyntax syntax(string id)
{
    ScriptSyntax language;
    assert(languageById(id, language));
    return language;
}

/// Assists at the `|` of `marked`.
private ScriptAssist at(string id, string marked, const ScriptSymbol[] others = null)
{
    size_t caret = marked.indexOf('|');
    string source = marked[0 .. caret] ~ marked[caret + 1 .. $];
    auto own = findScriptSymbols(ScriptSource("main", syntax(id), source));
    return assistScript(syntax(id), "main", source, caret, own ~ others);
}

private bool offers(const ScriptAssist assist, string insert)
{
    foreach (suggestion; assist.suggestions)
    {
        if (suggestion.insert == insert)
        {
            return true;
        }
    }
    return false;
}

// Engine functions are completed where the script names the engine, and nowhere else.
unittest
{
    assert(at("javascript", "bluelava.entity_cr|").offers("entity_create()"));
    assert(at("javascript", "bluelava.|").suggestions.length != 0);
    assert(at("javascript", "const api = bluelava;\napi.entity_cr|").offers("entity_create()"));
    assert(at("javascript", "import * as api from 'bluelava';\napi.entity_cr|").offers("entity_create()"));
    assert(at("javascript", "const api = bluelava;\nentity_cr|").offers("api.entity_create()"));
    assert(at("javascript", "const { entity_create: make } = bluelava;\nmak|").offers("make()"));
    assert(at("python", "import bluelava as lava\nlava.entity_cr|").offers("entity_create()"));
    assert(at("python", "from bluelava import entity_create\nentity_cr|").offers("entity_create()"));
    assert(at("python", "entity_cr|").offers("bluelava.entity_create()"));
    // A call keeps its parentheses, and the whole name is replaced.
    auto called = at("javascript", "bluelava.entity_cr|eate(domain);");
    assert(called.offers("entity_create") && called.start == 9 && called.end == 22);

    foreach (marked; ["// bluelava.entity_cr|", "'bluelava.entity_cr|'", "'bluelava.entity_cr|", "`bluelava.entity_cr|\n`",
        "/* bluelava.entity_cr| */", "other.entity_cr|", "my.bluelava.entity_cr|", "const entity_cr|", "1.|", "e|", "|"])
    {
        assert(at("javascript", marked).suggestions.length == 0, marked);
    }
    assert(at("python", "\"\"\"\nbluelava.entity_cr|\n\"\"\"").suggestions.length == 0);
    assert(at("python", "# bluelava.entity_cr|").suggestions.length == 0);
    assert(at("typescript", "bluelava.entity_cr|").suggestions.length == 0);
}

// Project functions are offered by name, and the function of a callback without a call.
unittest
{
    ScriptSymbol[] others = [
        ScriptSymbol("startWave", ["size"], "waves", "javascript", 4, true),
        ScriptSymbol("startPump", null, "pump", "python", 2, true),
        ScriptSymbol("startInner", null, "waves", "javascript", 9, false),
    ];
    auto assist = at("javascript", "function startDive() {}\nsta|", others);
    assert(assist.suggestions[0].insert == "startDive()" && assist.suggestions[1].insert == "startWave()");
    assert(assist.suggestions[1].caret == "startWave(".length && assist.suggestions[1].label.canFind("waves"));
    assert(at("javascript", "function startDive() {}\nbluelava.timer_add(5, 0, startD|)").offers("startDive"));
}

// The hint follows the innermost call and its current argument, in code that is not finished.
unittest
{
    auto assist = at("javascript", "const api = bluelava;\napi.scene_play_animation(domain, [1, 2], |");
    assert(assist.callName == "scene_play_animation" && assist.argument == 2);
    string hint = describeScriptCall(assist);
    assert(hint.canFind("Argument 3: animation: text"), hint);
    assert(hint.canFind("[speed]"), hint);
    assert(at("javascript", "bluelava.audio_group(src, 'mu|')").argument == 1);
    assert(at("javascript", "bluelava.audio_gain(bluelava.audio_source(a, |), 1)").callName == "audio_source");
    assert(at("javascript", "bluelava.audio_gain(s, (1 + |").argument == 1);
    assert(at("javascript", "bluelava.ui_create_tree(0, { kind: |").argument == 1);
    assert(describeScriptCall(at("javascript", "bluelava.entity_count(a, |")).canFind("Takes at most 1 argument."));
    assert(at("javascript", "bluelava.shader_set_parameter(d, e, 'tint', 1, 0, |").argument == 5);
    assert(describeScriptCall(at("javascript", "bluelava.shader_set_parameter(d, e, 'tint', 1, 0, |"))
        .canFind("Argument 6: value: number"));
    // The caret in the name shows the signature without an argument.
    auto named = at("python", "import bluelava\nbluelava.entity_na|me(1, 2)");
    assert(named.callName == "entity_name" && named.argument == size_t.max);

    // Another statement, a function body, or an unknown call ends it.
    foreach (marked; ["bluelava.entity_name(1, 2);|", "bluelava.entity_name(1,\nconst x = |",
        "bluelava.entity_name(1, function () { |", "bluelava.entity_name(other(|", "// bluelava.entity_name(|",
        "function entity_name(|"])
    {
        assert(at("javascript", marked).callName is null, marked);
    }
    auto own = at("python", "class Pump:\n    def start(self, rate):\n        pass\n    def go(self):\n        self.start(|");
    assert(describeScriptCall(own).canFind("Argument 1: rate") && own.symbol.line == 2, describeScriptCall(own));
}

// The note tells what the script still has to request or the project to allow.
unittest
{
    auto assist = at("javascript", "bluelava.ui_bind(|");
    auto function_ = assist.api;
    assert(describeScriptAccess(*function_, ScriptAccess.init).canFind("Attach this script"));
    assert(shortScriptAccess(*function_, ScriptAccess.init) == "needs ui, component");
    auto access = ScriptAccess(true, true, ["ui"], ["ui": true]);
    assert(describeScriptAccess(*function_, access) ==
        "Needs the ui and component APIs. This script does not request component.");
    access.requested ~= "component";
    assert(describeScriptAccess(*function_, access).canFind("does not allow component"));
    assert(shortScriptAccess(*function_, access) == "component not allowed");
    access.allowed["component"] = true;
    assert(describeScriptAccess(*function_, access).canFind("Requested and allowed."));
    assert(shortScriptAccess(*function_, access) is null);
    access.decides = false;
    assert(describeScriptAccess(*function_, access).canFind("base game decides"));
}

// Definitions are read from the text of every supported language.
unittest
{
    string[2][] sources = [
        ["javascript", "// function no() {}\n\nconst go = (a, b) => a;\nclass A {\n  go2(c) { return new Map() }\n}\n"],
        ["typescript", "\n\nexport function go(a: number, b: string): void {\n}\nclass A { go2(c: number) {} }\n"],
        ["python", "'''\ndef no(): pass\n'''[0]; 1\ndef go(a, b=2):\n    def go2(c):\n        pass\n"],
        ["java", "\nclass A {\n  static void go(long a, String b) { new Thread() { }; }\n  void go2(int c) {}\n}\n"],
        ["d", "\nauto text = `\n  void no() {}`; void go(int a, string b) { version (X) { } }\nclass A { void go2(int c) {} }\n"],
    ];
    foreach (entry; sources)
    {
        auto symbols = findScriptSymbols(ScriptSource("file", syntax(entry[0]), entry[1]));
        auto go = findScriptDefinitions(symbols, "go", "file", entry[0]);
        assert(go.length == 1 && go[0].line == (entry[0] == "python" ? 4 : 3) && go[0].parameters == ["a", "b"], entry[0]);
        assert(findScriptDefinitions(symbols, "go2", "file", entry[0]).length == 1, entry[0]);
        assert(symbols.length == 2, entry[0]);
    }
    assert(scriptNameAt("on('startDive')", 6) == "startDive" && scriptNameAt("a  b", 2) is null);

    // The open file comes first, then its language.
    ScriptSymbol[] symbols = [ScriptSymbol("go", null, "a.py", "python", 1), ScriptSymbol("go", null, "b.js", "javascript", 1),
        ScriptSymbol("go", null, "c.js", "javascript", 1)];
    auto found = findScriptDefinitions(symbols, "go", "c.js", "javascript");
    assert(found[0].relative == "c.js" && found[1].relative == "b.js" && found[2].relative == "a.py");

    ScriptSearchMatch[] matches;
    searchScript(ScriptSource("f", syntax("javascript"), "Dive();\r\nx\n  dive()"), "dive", 10, matches);
    assert(matches == [ScriptSearchMatch("f", 1, "Dive();"), ScriptSearchMatch("f", 3, "dive()")]);
    searchScript(ScriptSource("f", syntax("javascript"), "dive\ndive"), "dive", 3, matches);
    assert(matches.length == 3);
}
