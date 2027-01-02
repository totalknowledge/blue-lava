// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// What the Flow Editor writes: the actions that lead from a button to a step of the flow. They go through the
/// UI Designer's interface document, so that both write the same files.
module bluelava.designer.flow_edit;

import bluelava.designer.flow;
import bluelava.designer.interface_designer : ButtonAction, InterfaceDocument;
import bluelava.designer.script_flow : sessionActive, sessionExit, sessionMenu, sessionPaused;
import std.algorithm.searching : startsWith;
import std.string : lastIndexOf;

/// What the Designer does for the Flow Editor's page.
interface FlowEditing
{
    /// The interface file `relative` beneath the project, with what was typed in the UI Designer.
    InterfaceDocument open(string relative, out string error);
    /// Writes the document as one edit that can be undone, and shows it in the UI Designer.
    bool save(InterfaceDocument document, string label, out string error);
    /// The actions that a button of the document can have, and the targets of one that needs a target.
    ButtonAction[] actions(InterfaceDocument document);
    string[] targets(InterfaceDocument document, string kind, out string[] labels);
    /// What is still missing in the project for the button's actions to work, or null.
    string advice(InterfaceDocument document, size_t row);
    /// Asks for the name of a screen and creates it.
    void newScreen();
    /// The resource of the screen that the Designer opens at startup, and a way to choose another or none.
    string startup();
    bool setStartup(string relative, out string error);
    /// Writes the notes about the picture as one edit that can be undone.
    bool saveNotes(string text, string label, out string error);
    void say(string message);
}

/// The control that a page or dialog is, or null for a whole screen.
string partOf(const FlowNode node)
{
    return node.kind == FlowNodeKind.page || node.kind == FlowNodeKind.dialog ?
        node.id[node.id.lastIndexOf('/') + 1 .. $] : null;
}

/// The identifier that the flow knows the node's screen by, which is the file's name beneath `ui`.
string screenOf(const FlowNode node)
{
    enum folder = "project/game/ui/";
    return isScreen(node) && node.relative.startsWith(folder) ? node.relative[folder.length .. $ - ".json".length] : null;
}

/// The actions that lead a button of `from` to `to`, or none with `error`.
ButtonAction[] actionsTo(const FlowNode from, const FlowNode to, InterfaceDocument document,
    string delegate(string relative) resourceOf, out string error)
{
    final switch (to.kind)
    {
        case FlowNodeKind.session:
            string state = to.id["session/".length .. $];
            return [ButtonAction(state == sessionActive ? "newGame" : state == sessionMenu ? "returnToMainMenu" :
                state == sessionPaused ? "pauseGame" : "quit")];
        case FlowNodeKind.domain:
            return [ButtonAction("loadScene", to.id["domain/".length .. $])];
        case FlowNodeKind.screen, FlowNodeKind.page, FlowNodeKind.dialog:
            if (to.relative.length == 0)
            {
                error = to.title ~ " is not in the project. Add the screen first.";
                return null;
            }
            if (to.relative != from.relative)
            {
                if (to.kind == FlowNodeKind.dialog)
                {
                    error = "Only a button on the same screen can open this dialog.";
                    return null;
                }
                if (!to.opensFirst)
                {
                    error = "Another screen opens with its first page. Connect to that page instead of " ~ to.title ~ ".";
                    return null;
                }
                string resource = resourceOf(to.relative);
                if (resource.length == 0)
                {
                    error = to.relative ~ " is no screen that can be shown.";
                    return null;
                }
                return [ButtonAction("showScreen", resource)];
            }
            string part = partOf(to);
            if (part.length == 0 || to.id == from.id)
            {
                error = "A button cannot lead to the step it is on.";
                return null;
            }
            ButtonAction[] actions = [ButtonAction("showControl", part)];
            if (to.kind == FlowNodeKind.page && from.kind != FlowNodeKind.screen)
            {
                // Pages are shown one at a time, and a dialog closes when it leads on.
                actions ~= ButtonAction("hideControl", partOf(from));
            }
            return actions;
        case FlowNodeKind.script:
            error = "Choose the function of this script as the button's action.";
            return null;
        case FlowNodeKind.group:
            error = "Open the group, and connect to one of its steps.";
            return null;
        case FlowNodeKind.start, FlowNodeKind.cutscene:
            error = "A button cannot lead to " ~ to.title ~ " by itself. A script can.";
            return null;
    }
}

/// Whether the action leads to another step, so that a new destination takes its place.
bool leadsOn(string kind)
{
    switch (kind)
    {
        case "showScreen", "newGame", "continueGame", "returnToMainMenu", "pauseGame", "resumeGame", "togglePause",
            "loadScene", "pushOverlay", "popOverlay", "back", "quit", "showControl", "toggleControl": return true;
        default: return false;
    }
}

/// Puts `actions` in the place of the button's action `index`, or after the last one. Without `actions` it is
/// removed. The action that closes the page `part` belongs to showing another one, and goes and comes with it.
bool replaceAction(InterfaceDocument document, size_t row, size_t index, ButtonAction[] actions, string part,
    out string error)
{
    const old = document.buttonAction(row, index);
    bool paired = part.length != 0 && old.kind == "showControl";
    if (!document.setButtonAction(row, actions.length == 0 ? ButtonAction.init : actions[0], error, index))
    {
        error = error.length != 0 ? error : "The button has no such action.";
        return false;
    }
    ButtonAction closing = ButtonAction("hideControl", part);
    size_t hide = size_t.max;
    bool shows;
    foreach (step; 0 .. document.buttonActionCount(row))
    {
        auto action = document.buttonAction(row, step);
        hide = part.length != 0 && action == closing ? step : hide;
        shows = shows || (action.kind == "showControl" && (actions.length == 0 || step != index));
    }
    if (actions.length > 1)
    {
        return hide != size_t.max || document.setButtonAction(row, actions[1], error, document.buttonActionCount(row));
    }
    if (paired && hide != size_t.max && !shows)
    {
        return document.setButtonAction(row, ButtonAction.init, error, hide);
    }
    return true;
}

/// Adds a button with `text` to the step `node` of the document. Returns its row, or `size_t.max` with `error`.
size_t addButton(InterfaceDocument document, const FlowNode node, string text, out string error)
{
    import std.ascii : isAlphaNum;
    import std.uni : toLower;
    string part = partOf(node);
    size_t container = part.length == 0 ? 0 : document.findIdentifier(part);
    size_t row = container == size_t.max ? size_t.max : document.insert(container, "button", error);
    if (row == size_t.max)
    {
        error = error.length != 0 ? error : "The file no longer has the part " ~ part ~ ".";
        return row;
    }
    document.setText(row, text);
    string name;
    foreach (character; text.toLower)
    {
        if (character < 128 && isAlphaNum(cast(char) character))
        {
            name ~= cast(char) character;
        }
        else if (name.length != 0 && name[$ - 1] != '-')
        {
            name ~= '-';
        }
    }
    name = name.length != 0 && name[$ - 1] == '-' ? name[0 .. $ - 1] : name;
    // The name that the document gave it stays when this one is taken.
    string taken;
    if (name.length != 0 && document.findIdentifier(name) == size_t.max)
    {
        cast(void) document.setIdentifier(row, name, taken);
    }
    return row;
}
