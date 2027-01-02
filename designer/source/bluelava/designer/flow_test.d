// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.flow_test;

import bluelava.designer.flow;
import std.algorithm.searching : any, canFind, endsWith, startsWith;
import std.conv : to;
import std.file : SpanMode, copy, dirEntries, exists, mkdirRecurse, readText, rmdirRecurse, tempDir, write;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName, relativePath;
import std.process : environment;
import std.string : lineSplitter, splitLines;

private string scratchDirectory(string name)
{
    string directory = buildNormalizedPath(environment.get("TEST_TMPDIR", tempDir()), "flow-test-" ~ name);
    if (exists(directory))
    {
        rmdirRecurse(directory);
    }
    mkdirRecurse(directory);
    return directory;
}

/// A copy of an example project, which Bazel links into the working directory or lists in a manifest.
private string exampleProject(string root, string name)
{
    string from = "examples/" ~ name;
    string manifest = environment.get("RUNFILES_MANIFEST_FILE", "");
    if (!exists(from) && manifest.length != 0)
    {
        string entry = "_main/examples/" ~ name ~ "/project.json ";
        foreach (line; readText(manifest).lineSplitter)
        {
            if (line.startsWith(entry))
            {
                from = dirName(line[entry.length .. $]);
            }
        }
    }
    from = absolutePath(from);
    string project = buildPath(root, name);
    foreach (file; dirEntries(from, SpanMode.breadth))
    {
        string target = buildPath(project, relativePath(file.name, from));
        if (file.isDir)
        {
            mkdirRecurse(target);
        }
        else if (file.name.endsWith(".json") || file.name.endsWith(".js"))
        {
            mkdirRecurse(dirName(target));
            copy(file.name, target);
        }
    }
    return project;
}

private void addFile(string project, string name, string text)
{
    string path = buildPath(project, "project", "game", name);
    mkdirRecurse(dirName(path));
    write(path, text);
}

private string describe(const FlowGraph graph)
{
    string text;
    foreach (ref link; graph.links)
    {
        text ~= graph.nodes[link.from].id ~ " --[" ~ link.trigger ~ "]--> " ~ graph.nodes[link.to].id ~ " (" ~
            link.source.to!string ~ ", " ~ link.relative ~ ":" ~ link.line.to!string ~ ") " ~ link.note ~ "\n";
    }
    return text ~ graph.problems.to!string;
}

/// The link between two nodes with a trigger that contains `trigger`. Fails with the whole graph without one.
private FlowLink linkOf(const FlowGraph graph, string from, string to, string trigger = null)
{
    foreach (ref link; graph.links)
    {
        if (graph.nodes[link.from].id == from && graph.nodes[link.to].id == to &&
            (trigger.length == 0 || link.trigger.canFind(trigger)))
        {
            return link;
        }
    }
    assert(false, from ~ " to " ~ to ~ " by " ~ trigger ~ " is missing from\n" ~ describe(graph));
}

// Classic Chess moves through its menus in JavaScript, and its JSON names no handler at all.
unittest
{
    string root = scratchDirectory("chess");
    scope (exit) rmdirRecurse(root);
    string project = exampleProject(root, "classic-chess");
    const graph = readFlow(project);
    assert(graph.problems.length == 0, describe(graph));
    string menu = "page/chess-menu/menu-page";
    cast(void) graph.linkOf("start", "cutscene/startup");
    cast(void) graph.linkOf("cutscene/startup", "session/mainMenu", "ends");
    cast(void) graph.linkOf("session/mainMenu", menu);
    cast(void) graph.linkOf(menu, "session/active", "New Game");
    cast(void) graph.linkOf("session/active", "session/paused", "Escape");
    cast(void) graph.linkOf("session/paused", menu);
    cast(void) graph.linkOf(menu, "session/active", "Escape");
    cast(void) graph.linkOf(menu, "session/exit", "Exit Game");

    const options = graph.linkOf(menu, "page/chess-menu/options-page", "Options");
    assert(options.source == FlowLinkSource.script && options.script == "menu");
    assert(options.relative == "project/game/script/menu.js");
    string line = readText(buildPath(project, options.relative)).splitLines()[options.line - 1];
    assert(line.canFind(`showPage("options")`), line);
    assert(graph.nodes[graph.find("page/chess-menu/options-page")].inferred);
    cast(void) graph.linkOf("page/chess-menu/options-page", menu, "Back");
    const updated = updateFlow(graph, readFlow(project, null, false));
    assert(updated.links.length == graph.links.length && updated.nodes.length == graph.nodes.length, describe(updated));
    cast(void) updated.linkOf("cutscene/startup", "session/mainMenu", "ends");

    // Nothing lies on anything else, and a picture of everything holds all of it.
    const shown = arrangeFlow(graph);
    const view = fitFlow(shown, 800, 600, 20);
    assert(view.scale > 0);
    foreach (index, ref node; shown.nodes)
    {
        assert(flowNodeAt(shown, node.x + 1, node.y + 1) == index);
        foreach (ref other; shown.nodes[index + 1 .. $])
        {
            assert(node.x + flowNodeWidth <= other.x || other.x + flowNodeWidth <= node.x ||
                node.y + flowNodeHeight <= other.y || other.y + flowNodeHeight <= node.y, node.id ~ " " ~ other.id);
        }
    }
    const edges = flowEdges(shown);
    foreach (index, ref edge; edges)
    {
        const middle = flowCurve(shown, edge)[$ / 2];
        size_t hit = flowEdgeAt(shown, edges, middle[0], middle[1], 4);
        assert(hit != size_t.max);
    }
    assert(searchFlow(shown, "options").canFind(shown.find("page/chess-menu/options-page")));
    assert(searchFlow(shown, "no such thing").length == 0);
}

private string smallProject(string root)
{
    string project = buildPath(root, "small");
    addFile(project, "manifest.json", `{"identifier":"small","title":"Small",
        "startupInterfaces":[{"interfaceIdentifier":"content://@ui:title","instanceIdentifier":"title"}],
        "scripts":["content://@script:guide","content://@script:tips","content://@script:packed"]}`);
    addFile(project, "ui/title.json", `{"identifier":"title","root":{"kind":"column","identifier":"root","children":[
        {"kind":"button","identifier":"play","text":"Play"},
        {"kind":"button","identifier":"help","text":"Help"},
        {"kind":"button","identifier":"credits","text":"Credits"},
        {"kind":"button","identifier":"lost","text":"Lost"},
        {"kind":"button","identifier":"tour","text":"Tour"},
        {"kind":"button","identifier":"beep","text":"Beep"},
        {"kind":"button","identifier":"typo","text":"Typo"},
        {"kind":"button","identifier":"tip","text":"Tip"},
        {"kind":"button","identifier":"sealed","text":"Sealed"},
        {"kind":"button","identifier":"nobody","text":"Nobody"}]},
        "actions":[
        {"controlIdentifier":"play","kind":"newGame"},
        {"controlIdentifier":"help","kind":"showScreen","screen":"content://@ui:help"},
        {"controlIdentifier":"credits","kind":"pushOverlay","screen":"content://@ui:credits"},
        {"controlIdentifier":"lost","kind":"showScreen","screen":"content://@ui:gone"},
        {"controlIdentifier":"tour","kind":"handler","target":"guide","value":"startTour"},
        {"controlIdentifier":"beep","kind":"handler","target":"guide","value":"beep"},
        {"controlIdentifier":"typo","kind":"handler","target":"guide","value":"noSuchFunction"},
        {"controlIdentifier":"tip","kind":"handler","target":"tips","value":"show_tip"},
        {"controlIdentifier":"sealed","kind":"handler","target":"packed","value":"unpack"},
        {"controlIdentifier":"nobody","kind":"handler","target":"absent","value":"run"}]}`);
    addFile(project, "ui/help.json", `{"identifier":"help","root":{"kind":"column","identifier":"root","children":[
        {"kind":"button","identifier":"return","text":"Return"}]},
        "actions":[{"controlIdentifier":"return","kind":"back"}]}`);
    addFile(project, "ui/credits.json", `{"identifier":"credits","root":{"kind":"column","identifier":"root","children":[
        {"kind":"button","identifier":"close","text":"Close"}]},
        "actions":[{"controlIdentifier":"close","kind":"popOverlay"}]}`);
    addFile(project, "script/guide.json", `{"identifier":"guide","resource":"game://@script:guide.js",
        "language":"javascript","handlers":["startTour","beep","noSuchFunction"]}`);
    addFile(project, "script/guide.js", "function startTour() {\n    bluelava.session_pause();\n}\n\n" ~
        "function beep() {\n    bluelava.write_log(\"beep\");\n}\n");
    addFile(project, "script/tips.json", `{"identifier":"tips","resource":"game://@script:tips.py",
        "language":"python","handlers":["show_tip"]}`);
    addFile(project, "script/tips.py", "def show_tip():\n    pass\n");
    addFile(project, "script/packed.json", `{"identifier":"packed","resource":"game://@script:packed.wasm",
        "language":"webassembly","handlers":["unpack"]}`);
    return project;
}

// Buttons that lead on by JSON, by a script, and by scripts that cannot be followed.
unittest
{
    string root = scratchDirectory("small");
    scope (exit) rmdirRecurse(root);
    string project = smallProject(root);
    const graph = readFlow(project);
    string title = "screen/title";
    assert(graph.linkOf(title, "session/active", "Play").source == FlowLinkSource.json);
    const help = graph.linkOf(title, "screen/help", "Help");
    assert(help.source == FlowLinkSource.json && help.relative == "project/game/ui/title.json" && help.control == "help");
    cast(void) graph.linkOf("screen/help", title, "Return");
    cast(void) graph.linkOf(title, "screen/credits", "Credits");
    cast(void) graph.linkOf("screen/credits", title, "Close");

    const tour = graph.linkOf(title, "session/paused", "Tour");
    assert(tour.source == FlowLinkSource.script && tour.relative == "project/game/script/guide.js" && tour.line == 2,
        describe(graph));
    const beep = graph.linkOf(title, "script/guide", "Beep");
    assert(beep.source == FlowLinkSource.script && beep.line == 5, describe(graph));

    // A handler without an answer stays in view with its script and the reason.
    foreach (button, script; ["Typo" : "guide", "Tip" : "tips", "Sealed" : "packed", "Nobody" : "absent"])
    {
        const link = graph.linkOf(title, "script/" ~ script, button);
        assert(link.source == FlowLinkSource.unresolved && link.note.length != 0, describe(graph));
        assert(!graph.links.any!(other => other.trigger == button && other.source != FlowLinkSource.unresolved));
    }
    assert(graph.linkOf(title, "script/tips", "Tip").note.canFind("Python"));
    assert(graph.linkOf(title, "missing/content://@ui:gone", "Lost").source == FlowLinkSource.unresolved);
    assert(flowEdges(graph).any!(edge => edge.source == FlowLinkSource.unresolved));
}

// A broken file is reported and hides nothing else. No project, and a project without a manifest, have no flow.
unittest
{
    string root = scratchDirectory("broken");
    scope (exit) rmdirRecurse(root);
    string project = smallProject(root);
    addFile(project, "ui/broken.json", `{"identifier":`);
    addFile(project, "script/guide.js", "function startTour( {{{ bluelava.session_pause(\n'");
    const graph = readFlow(project);
    assert(graph.problems.any!(problem => problem.canFind("broken.json")));
    cast(void) graph.linkOf("screen/title", "screen/help", "Help");
    assert(graph.links.any!(link => link.trigger == "Tour"));
    assert(readFlow(null).nodes.length == 0 && readFlow(root).nodes.length == 0);
    assert(arrangeFlow(FlowGraph.init).nodes.length == 0);
}

// Many screens that are reached the same way are one step until they are opened.
unittest
{
    string root = scratchDirectory("many");
    scope (exit) rmdirRecurse(root);
    string buttons;
    string actions;
    string project = buildPath(root, "many");
    foreach (number; 0 .. 12)
    {
        string name = "set-" ~ number.to!string;
        string comma = number == 0 ? "" : ",";
        buttons ~= comma ~ `{"kind":"button","identifier":"open-` ~ name ~ `","text":"` ~ name ~ `"}`;
        actions ~= comma ~ `{"controlIdentifier":"open-` ~ name ~ `","kind":"showScreen","screen":"content://@ui:` ~
            name ~ `"}`;
        addFile(project, "ui/" ~ name ~ ".json", `{"identifier":"` ~ name ~ `","root":{"kind":"column"}}`);
    }
    addFile(project, "manifest.json", `{"identifier":"many","title":"Many","startupInterfaces":[
        {"interfaceIdentifier":"content://@ui:title"}]}`);
    addFile(project, "ui/title.json", `{"identifier":"title","root":{"kind":"column","children":[` ~ buttons ~
        `]},"actions":[` ~ actions ~ `]}`);
    const full = readFlow(project);
    assert(full.find("screen/set-3") != size_t.max);
    const gathered = arrangeFlow(full);
    assert(gathered.find("screen/set-3") == size_t.max && gathered.nodes.length < 6, describe(gathered));
    FlowNode group;
    foreach (ref node; gathered.nodes)
    {
        if (node.kind == FlowNodeKind.group)
        {
            group = node;
        }
    }
    assert(group.count == 12);
    const opened = arrangeFlow(full, [group.group]);
    assert(opened.find("screen/set-3") != size_t.max && opened.find(group.id) == size_t.max);
}

// Designer finds nothing that stops it from running any of the example projects.
unittest
{
    import bluelava.designer.projects : physicsProblems, readProjectComposition;

    string root = scratchDirectory("examples");
    scope (exit) rmdirRecurse(root);
    foreach (name; ["causal-horizon", "classic-chess", "platformer"])
    {
        auto composition = readProjectComposition(exampleProject(root, name));
        assert(composition.nodes.length != 0, name);
        assert(composition.problems.length == 0, name ~ ": " ~ composition.problems.to!string);
        string[] problems = physicsProblems(composition);
        assert(problems.length == 0, name ~ ": " ~ problems.to!string);
    }
}

// Long scripts are followed to the end: rounds that repeat themselves, keys that do the same, rows of a table
// that are not known, and local variables that are called like a function.
unittest
{
    string root = scratchDirectory("long");
    scope (exit) rmdirRecurse(root);
    string project = buildPath(root, "long");
    string actions, bindings;
    foreach (number; 0 .. 12)
    {
        string name = "slot-" ~ number.to!string;
        actions ~= (number == 0 ? "" : ",") ~ `{"identifier":"` ~ name ~ `","displayName":"` ~ name ~ `"}`;
        bindings ~= (number == 0 ? "" : ",") ~ `{"action":"` ~ name ~ `","primary":"key.` ~ number.to!string ~ `"}`;
    }
    addFile(project, "manifest.json", `{"identifier":"long","title":"Long","startupInterfaces":[
        {"interfaceIdentifier":"content://@ui:title","instanceIdentifier":"title"}],
        "scripts":["content://@script:board"]}`);
    addFile(project, "input/keys.json", `{"actions":[` ~ actions ~ `,{"identifier":"stop","displayName":"Stop"}],
        "bindings":[` ~ bindings ~ `,{"action":"stop","primary":"key.escape"}]}`);
    addFile(project, "ui/title.json", `{"identifier":"title","root":{"kind":"column","identifier":"root","children":[
        {"kind":"button","identifier":"leave","text":"Leave"},
        {"kind":"button","identifier":"deal","text":"Deal"}]},"actions":[
        {"controlIdentifier":"leave","kind":"handler","target":"board","value":"leave"},
        {"controlIdentifier":"deal","kind":"handler","target":"board","value":"deal"}]}`);
    addFile(project, "script/board.json", `{"identifier":"board","resource":"game://@script:board.js",
        "language":"javascript","entryPoints":{"update":"update"},"handlers":["leave","deal"]}`);
    addFile(project, "script/board.js", q"JS
const ways = [{ run: () => bluelava.session_pause() }, { run: () => bluelava.write_log("none") }];
let cells = [];
let picked = 0;
function paint(row, column) {
    if (cells[row * 8 + column]) bluelava.write_log("taken");
    else if ((row + column) % 2) bluelava.write_log("dark");
    else bluelava.write_log("light");
}
function draw() {
    for (let row = 0; row < 8; row++)
        for (let column = 0; column < 8; column++) paint(row, column);
}
function leave() {
    const draw = cells.length;
    if (draw > picked) bluelava.write_log("left");
    bluelava.session_exit();
}
function deal() {
    ways[cells.length].run();
}
function update() {
    for (let slot = 0; slot < 12; slot++)
        if (bluelava.input_action_pressed("slot-" + slot)) { picked = slot; draw(); }
    draw();
    if (bluelava.input_action_pressed("stop")) bluelava.session_exit();
}
JS");
    const graph = readFlow(project);
    assert(graph.problems.length == 0, describe(graph));
    cast(void) graph.linkOf("screen/title", "session/exit", "Leave");
    cast(void) graph.linkOf("screen/title", "session/paused", "Deal");
}

// The JSON files alone give their part at once, and what the scripts gave stays until they are read again.
unittest
{
    import bluelava.designer.flow_notes : FlowNotes;

    string root = scratchDirectory("update");
    scope (exit) rmdirRecurse(root);
    string project = smallProject(root);
    const before = readFlow(project);
    const same = updateFlow(before, readFlow(project, null, false));
    assert(same.links.length == before.links.length, describe(same));
    const tour = same.linkOf("screen/title", "session/paused", "Tour");
    assert(tour.source == FlowLinkSource.script && tour.kind.length == 0);
    assert(same.linkOf("screen/title", "screen/help", "Help").kind == "showScreen");

    // A button that no longer calls its handler leads nowhere, and a state without a way to it is gone.
    string title = buildPath(project, "project", "game", "ui", "title.json");
    import std.array : replace;
    write(title, readText(title).replace(`"value":"startTour"`, `"value":"beep"`));
    const changed = updateFlow(before, readFlow(project, null, false));
    assert(changed.find("session/paused") == size_t.max, describe(changed));

    // The notes of the author are read back as they were written.
    FlowNotes notes;
    notes.places["screen/\"odd\" name"] = [12.4, -7];
    notes.pages["title"] = ["root": true, "other": false];
    string folder = buildPath(project, "project", "game");
    addFile(project, ".bluelava/flow.json", notes.text());
    auto read = FlowNotes.load(folder);
    assert(read.places["screen/\"odd\" name"] == [12.0, -7.0]);
    assert(read.pages == notes.pages && read.text() == notes.text());
    assert(read.renameScreen("title", "front") && read.pages["front"]["root"] && "title" !in read.pages);
    assert(read.renameScreen("\"odd\" name", "even") && "screen/even" in read.places && read.places.length == 1);
    assert(!read.renameScreen("none", "other"));
    write(FlowNotes.file(folder), "[");
    assert(FlowNotes.load(folder).places.length == 0);
}
