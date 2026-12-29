// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Input page's model of one input definition file (`input/*.json`): its contexts, the actions
/// in them and the bindings of each action. Every edit is written at once and keeps the members,
/// order and layout of everything it does not change. Keyboard, mouse and controller bindings can
/// be edited, including analog axes, direction and dead zone.
module bluelava.designer.input_mapping;

import bluelava.designer.json_text : JsonLayout, member, prettyJson, removeMember, setMember;
import bluelava.designer.projects : PropertyEditor;
import bluelava.modules.input.api : InputBindingKind, InputControlKind,
    InputDeviceClassification, InputModifier, canonicalControlName;
import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : join, replace;
import std.conv : to;
import std.file : SpanMode, dirEntries, exists, isDir, mkdirRecurse, readText, write;
import std.json : JSONOptions, JSONType, JSONValue, parseJSON;
import std.path : baseName, buildPath, dirName, extension, relativePath, stripExtension;
import std.string : strip;

enum InputNodeKind
{
    context,
    action,
    binding,
}

/// One row of the Input page's list. `index` is the entry's place in its array in the file, and
/// `parent` the row it is under, or `size_t.max`.
struct InputNode
{
    InputNodeKind kind;
    size_t index;
    size_t parent = size_t.max;
    string label;
}

/// One setting of an entry and how the Property Inspector edits it. `choices` are the values of a
/// dropdown and `captions` what it shows for them.
struct InputSetting
{
    string key;
    string label;
    JSONValue value;
    PropertyEditor kind;
    string[] choices;
    string[] captions;
}

/// A key a binding can use: the name the game's input definitions use, and the name shown.
struct InputKey
{
    string control;
    string caption;
}

/// The keys of the Input page's dropdowns, in the order they show.
InputKey[] inputKeys()
{
    InputKey[] keys;
    void add(uint code, string caption)
    {
        keys ~= InputKey(canonicalControlName(InputDeviceClassification.keyboard, InputControlKind.key, code, code),
            caption);
    }
    foreach (index, code; [30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38, 50, 49, 24, 25, 16, 19, 31, 20, 22, 47,
        17, 45, 21, 44])
    {
        add(code, [cast(char) ('A' + index)].idup);
    }
    foreach (index; 0 .. 10)
    {
        add(index == 0 ? 11 : index + 1, index.to!string);
    }
    static struct Named
    {
        uint code;
        string caption;
    }
    foreach (named; [
        Named(103, "Up"), Named(108, "Down"), Named(105, "Left"), Named(106, "Right"), Named(57, "Space"),
        Named(28, "Enter"), Named(1, "Escape"), Named(15, "Tab"), Named(14, "Backspace"), Named(42, "Left Shift"),
        Named(54, "Right Shift"), Named(29, "Left Ctrl"), Named(97, "Right Ctrl"), Named(56, "Left Alt"),
        Named(100, "Right Alt"), Named(125, "Left Super"), Named(126, "Right Super"), Named(110, "Insert"),
        Named(111, "Delete"), Named(102, "Home"), Named(107, "End"), Named(104, "Page Up"), Named(109, "Page Down"),
        Named(12, "- (minus)"), Named(13, "= (equals)"), Named(26, "[ (left bracket)"),
        Named(27, "] (right bracket)"), Named(43, "\\ (backslash)"), Named(39, "; (semicolon)"),
        Named(40, "' (apostrophe)"), Named(41, "` (grave)"), Named(51, ", (comma)"), Named(52, ". (period)"),
        Named(53, "/ (slash)"),
    ])
    {
        add(named.code, named.caption);
    }
    foreach (index; 0 .. 12)
    {
        add(index < 10 ? 59 + index : 77 + index, "F" ~ (index + 1).to!string);
    }
    foreach (index, code; [82, 79, 80, 81, 75, 76, 77, 71, 72, 73])
    {
        add(code, "Keypad " ~ index.to!string);
    }
    foreach (named; [
        Named(78, "Keypad +"), Named(74, "Keypad -"), Named(55, "Keypad *"), Named(98, "Keypad /"),
        Named(83, "Keypad ."), Named(96, "Keypad Enter"), Named(58, "Caps Lock"), Named(69, "Num Lock"),
        Named(70, "Scroll Lock"), Named(99, "Print Screen"), Named(119, "Pause"), Named(127, "Menu"),
    ])
    {
        add(named.code, named.caption);
    }
    return keys;
}

/// The name shown for the control `control`, such as "Space" for `key.space`.
string inputKeyCaption(string control)
{
    foreach (key; inputKeys())
    {
        if (key.control == control)
        {
            return key.caption;
        }
    }
    return control;
}

/// A control a binding can use: its portable name, the name shown, and the device that owns it.
struct InputControlChoice
{
    string control;
    string caption;
    InputDeviceClassification device;
    InputControlKind kind;
}

/// Mouse buttons, controller buttons, analog axes and triggers, after the keyboard keys.
InputControlChoice[] inputControls()
{
    InputControlChoice[] controls;
    foreach (key; inputKeys())
    {
        controls ~= InputControlChoice(key.control, key.caption, InputDeviceClassification.keyboard,
            InputControlKind.key);
    }
    void add(string control, string caption, InputDeviceClassification device, InputControlKind kind)
    {
        controls ~= InputControlChoice(control, caption, device, kind);
    }
    add("mouse.left", "Left mouse", InputDeviceClassification.pointer, InputControlKind.button);
    add("mouse.right", "Right mouse", InputDeviceClassification.pointer, InputControlKind.button);
    add("mouse.middle", "Middle mouse", InputDeviceClassification.pointer, InputControlKind.button);
    add("mouse.side", "Side mouse", InputDeviceClassification.pointer, InputControlKind.button);
    add("mouse.extra", "Extra mouse", InputDeviceClassification.pointer, InputControlKind.button);
    add("scroll.vertical", "Mouse wheel", InputDeviceClassification.pointer, InputControlKind.relativeAxis);
    add("scroll.horizontal", "Mouse wheel sideways", InputDeviceClassification.pointer,
        InputControlKind.relativeAxis);
    add("pointer.delta_x", "Mouse move X", InputDeviceClassification.pointer, InputControlKind.relativeAxis);
    add("pointer.delta_y", "Mouse move Y", InputDeviceClassification.pointer, InputControlKind.relativeAxis);
    add("controller.south", "South (A)", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.east", "East (B)", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.west", "West (X)", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.north", "North (Y)", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.left_bumper", "Left bumper", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.right_bumper", "Right bumper", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.select", "Select", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.start", "Start", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.mode", "Guide", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.left_stick", "Left stick press", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.right_stick", "Right stick press", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.dpad_up", "D-pad up", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.dpad_down", "D-pad down", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.dpad_left", "D-pad left", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.dpad_right", "D-pad right", InputDeviceClassification.controller, InputControlKind.button);
    add("controller.left_x", "Left stick X", InputDeviceClassification.controller, InputControlKind.absoluteAxis);
    add("controller.left_y", "Left stick Y", InputDeviceClassification.controller, InputControlKind.absoluteAxis);
    add("controller.right_x", "Right stick X", InputDeviceClassification.controller, InputControlKind.absoluteAxis);
    add("controller.right_y", "Right stick Y", InputDeviceClassification.controller, InputControlKind.absoluteAxis);
    add("controller.left_trigger", "Left trigger", InputDeviceClassification.controller, InputControlKind.trigger);
    add("controller.right_trigger", "Right trigger", InputDeviceClassification.controller, InputControlKind.trigger);
    return controls;
}

/// The name shown for any known control, or the portable name when it is unknown.
string inputControlCaption(string control)
{
    foreach (choice; inputControls())
    {
        if (choice.control == control)
        {
            return choice.caption;
        }
    }
    return control;
}

/// The device and kind that own `control`, or a keyboard key when the name is unknown.
InputControlChoice inputControlChoice(string control)
{
    foreach (choice; inputControls())
    {
        if (choice.control == control)
        {
            return choice;
        }
    }
    if (control.startsWith("mouse.") || control.startsWith("scroll.") || control.startsWith("pointer."))
    {
        return InputControlChoice(control, control, InputDeviceClassification.pointer,
            control.startsWith("mouse.") ? InputControlKind.button : InputControlKind.relativeAxis);
    }
    if (control.startsWith("controller."))
    {
        InputControlKind kind = control.canFind("trigger") ? InputControlKind.trigger :
            control.canFind("_x") || control.canFind("_y") ? InputControlKind.absoluteAxis :
            InputControlKind.button;
        return InputControlChoice(control, control, InputDeviceClassification.controller, kind);
    }
    return InputControlChoice(control, control, InputDeviceClassification.keyboard, InputControlKind.key);
}

/// Whether `control` is an analog axis or trigger, which can use a dead zone and a direction.
bool inputControlAnalog(string control)
{
    InputControlKind kind = inputControlChoice(control).kind;
    return kind == InputControlKind.absoluteAxis || kind == InputControlKind.trigger ||
        kind == InputControlKind.relativeAxis;
}

/// The input definition files of the project at `sourceRoot`, relative to it.
string[] projectInputFiles(string sourceRoot)
{
    string folder = buildPath(sourceRoot, "input");
    string[] files;
    if (sourceRoot.length == 0 || !exists(folder) || !isDir(folder))
    {
        return files;
    }
    foreach (entry; dirEntries(folder, SpanMode.depth))
    {
        if (entry.isFile && entry.name.extension == ".json")
        {
            files ~= relativePath(entry.name, sourceRoot).replace("\\", "/");
        }
    }
    files.sort();
    return files;
}

/// Creates an input definition file without contexts at `path`.
bool createInputFile(string path, string identifier, out string error)
{
    JSONValue root = parseJSON(`{"identifier":"","contexts":[],"actions":[],"bindings":[]}`,
        JSONOptions.preserveObjectOrder);
    setMember(root, "identifier", JSONValue(identifier));
    if (exists(path))
    {
        error = baseName(path) ~ " already exists.";
        return false;
    }
    try
    {
        mkdirRecurse(dirName(path));
        write(path, prettyJson(root) ~ "\n");
        return true;
    }
    catch (Exception ex)
    {
        error = ex.msg;
        return false;
    }
}

/// One input definition file and the rows the Input page shows for it.
final class InputDocument
{
    string path;
    InputNode[] nodes;
    private string text;
    private JSONValue root;

    private enum string[3] sections = ["contexts", "actions", "bindings"];
    private enum string[4] directions = ["up", "down", "left", "right"];
    private enum string[3] nouns = ["context", "action", "binding"];

    /// Reads the file at `path`. Null, with `error`, when it is not an input definition.
    static InputDocument load(string path, out string error)
    {
        auto document = new InputDocument();
        document.path = path;
        try
        {
            document.text = readText(path);
            document.root = parseJSON(document.text, JSONOptions.preserveObjectOrder);
        }
        catch (Exception ex)
        {
            error = "Could not read " ~ baseName(path) ~ ": " ~ ex.msg;
            return null;
        }
        if (document.root.type != JSONType.object)
        {
            error = baseName(path) ~ " must hold a JSON object.";
            return null;
        }
        foreach (section; sections)
        {
            JSONValue* entries = member(document.root, section);
            if (entries is null)
            {
                continue;
            }
            bool valid = entries.type == JSONType.array;
            if (valid)
            {
                foreach (entry; entries.array)
                {
                    valid = valid && entry.type == JSONType.object;
                }
            }
            if (!valid)
            {
                error = "Expected " ~ section ~ " in " ~ baseName(path) ~ " to be an array of objects.";
                return null;
            }
        }
        document.readNodes();
        return document;
    }

    /// The identifier the manifest registers the file with.
    string identifier()
    {
        string saved = textOf(root, "identifier");
        return saved.length != 0 ? saved : stripExtension(baseName(path));
    }

    /// The identifier of the entry in row `node`.
    string identifierOf(size_t node)
    {
        return textOf(entry(root, nodes[node]), "identifier");
    }

    /// The row of the entry of `kind` at `index` in its array, or `size_t.max`.
    size_t nodeOf(InputNodeKind kind, size_t index) const
    {
        foreach (position, node; nodes)
        {
            if (node.kind == kind && node.index == index)
            {
                return position;
            }
        }
        return size_t.max;
    }

    /// The context row that row `node` is in, or `size_t.max`.
    size_t contextOf(size_t node) const
    {
        while (node < nodes.length && nodes[node].kind != InputNodeKind.context)
        {
            node = nodes[node].parent;
        }
        return node < nodes.length ? node : size_t.max;
    }

    /// Adds a context that is active from the start of the game.
    bool addContext(out size_t node, out string error)
    {
        JSONValue added = parseJSON(`{"identifier":"","displayName":"","activeByDefault":true}`,
            JSONOptions.preserveObjectOrder);
        string name = unused(InputNodeKind.context, entries(root, InputNodeKind.context).length == 0 ?
            "gameplay" : "context");
        setMember(added, "identifier", JSONValue(name));
        setMember(added, "displayName", JSONValue(readable(name)));
        return append(InputNodeKind.context, added, node, error);
    }

    /// Adds an on/off action to the context in row `context`.
    bool addAction(size_t context, out size_t node, out string error)
    {
        JSONValue added = parseJSON(
            `{"identifier":"","displayName":"","valueKind":"digital","contextIdentifier":""}`,
            JSONOptions.preserveObjectOrder);
        string name = unused(InputNodeKind.action, "action");
        setMember(added, "identifier", JSONValue(name));
        setMember(added, "displayName", JSONValue(readable(name)));
        setMember(added, "contextIdentifier", JSONValue(identifierOf(context)));
        return append(InputNodeKind.action, added, node, error);
    }

    /// Adds a binding of a key that its context does not use yet to the action in row `action`.
    /// The Property Inspector and Listen can then change it to a mouse or controller control.
    bool addBinding(size_t action, out size_t node, out string error)
    {
        JSONValue added = parseJSON(`{"identifier":"","action":"","context":"","kind":"control"}`,
            JSONOptions.preserveObjectOrder);
        string target = identifierOf(action);
        string context = actionContext(entry(root, nodes[action]));
        setMember(added, "identifier", JSONValue(unused(InputNodeKind.binding, target ~ "-key")));
        setMember(added, "action", JSONValue(target));
        setMember(added, "context", JSONValue(context));
        setKey(added, "primary", unusedKeys(context, 1)[0]);
        return append(InputNodeKind.binding, added, node, error);
    }

    /// Removes the entry in row `node`: a context with its actions, an action with its bindings.
    /// `removed` says what went with it.
    bool remove(size_t node, out string removed, out string error)
    {
        InputNode target = nodes[node];
        string name = identifierOf(node);
        size_t actions;
        size_t bindings;
        bool done = edit(delegate string(ref JSONValue edited)
        {
            JSONValue[] kept;
            string[] goneActions;
            if (target.kind == InputNodeKind.action)
            {
                goneActions = [name];
            }
            if (target.kind == InputNodeKind.context)
            {
                foreach (action; entries(edited, InputNodeKind.action))
                {
                    if (actionContext(action) == name)
                    {
                        goneActions ~= textOf(action, "identifier");
                        ++actions;
                    }
                    else
                    {
                        kept ~= action;
                    }
                }
                setEntries(edited, InputNodeKind.action, kept);
            }
            JSONValue[] own = entries(edited, target.kind);
            setEntries(edited, target.kind, own[0 .. target.index] ~ own[target.index + 1 .. $]);
            if (target.kind == InputNodeKind.binding)
            {
                return null;
            }
            kept = null;
            foreach (binding; entries(edited, InputNodeKind.binding))
            {
                if (goneActions.canFind(textOf(binding, "action")))
                {
                    ++bindings;
                    continue;
                }
                // Without a context of its own a binding uses its action's.
                if (target.kind == InputNodeKind.context && textOf(binding, "context") == name)
                {
                    removeMember(binding, "context");
                }
                kept ~= binding;
            }
            setEntries(edited, InputNodeKind.binding, kept);
            return null;
        }, error);
        string counted(size_t count, string noun)
        {
            return count.to!string ~ " " ~ noun ~ (count == 1 ? "" : "s");
        }
        string[] parts;
        if (actions != 0)
        {
            parts ~= counted(actions, "action");
        }
        if (bindings != 0)
        {
            parts ~= counted(bindings, "binding");
        }
        removed = nouns[target.kind] ~ " " ~ name ~ (parts.length == 0 ? "" : " with " ~ parts.join(" and "));
        return done;
    }

    /// The settings of the entry in row `node`. Chord, gesture and touch bindings keep only their
    /// name and action.
    InputSetting[] settings(size_t node)
    {
        JSONValue item = entry(root, nodes[node]);
        InputSetting[] result;
        void text(string key, string label)
        {
            result ~= InputSetting(key, label, JSONValue(textOf(item, key)), PropertyEditor.text);
        }
        void flag(string key, string label, bool initial)
        {
            JSONValue* saved = member(item, key);
            bool value = saved is null ? initial : saved.type == JSONType.true_;
            result ~= InputSetting(key, label, JSONValue(value), PropertyEditor.checkbox);
        }
        void choice(string key, string label, string value, string[] choices, string[] captions)
        {
            if (!choices.canFind(value))
            {
                choices ~= value;
                captions ~= value.length == 0 ? "None" : value;
            }
            result ~= InputSetting(key, label, JSONValue(value), PropertyEditor.choice, choices, captions);
        }
        void key(string member, string label, bool optional = false)
        {
            string[] controls;
            string[] captions;
            if (optional)
            {
                controls ~= "";
                captions ~= "None";
            }
            foreach (known; inputControls())
            {
                controls ~= known.control;
                captions ~= known.caption;
            }
            choice(member, label, keyOf(item, member), controls, captions);
        }

        final switch (nodes[node].kind)
        {
            case InputNodeKind.context:
                text("identifier", "Identifier");
                text("displayName", "Name");
                JSONValue* priority = member(item, "priority");
                result ~= InputSetting("priority", "Priority", priority is null ? JSONValue(0) : *priority,
                    PropertyEditor.number);
                flag("activeByDefault", "Active when the game starts", false);
                flag("globalContext", "Works behind blocking screens", false);
                flag("blocksLowerContexts", "Blocks contexts of lower priority", false);
                flag("consumesMatchedInputs", "Keeps its keys from lower contexts", true);
                break;
            case InputNodeKind.action:
                text("identifier", "Identifier");
                text("displayName", "Name");
                string[] contexts = identifiers(InputNodeKind.context);
                choice("contextIdentifier", "Context", actionContext(item), contexts, contexts);
                string valueKind = textOf(item, "valueKind");
                choice("valueKind", "Value", valueKind.length == 0 ? "digital" : valueKind,
                    ["digital", "scalar", "vector2", "relative2"],
                    ["On or off", "Amount", "Direction (2D)", "Movement (2D)"]);
                flag("enabled", "Enabled", true);
                flag("globalAction", "Works behind blocking screens", false);
                flag("allowDuringTextInput", "Works while typing text", false);
                break;
            case InputNodeKind.binding:
                text("identifier", "Identifier");
                string[] actions = identifiers(InputNodeKind.action);
                choice("action", "Action", textOf(item, "action"), actions, actions);
                if (!isEditable(item))
                {
                    break;
                }
                InputBindingKind kind = bindingKind(item);
                choice("kind", "Controls", kind.to!string, ["control", "axis1D", "composite2D"],
                    ["One control", "Two controls (less and more)", "Four controls (directions)"]);
                bool analog;
                if (kind == InputBindingKind.composite2D)
                {
                    foreach (index, direction; directions)
                    {
                        key(direction, ["Up", "Down", "Left", "Right"][index], true);
                        analog = analog || inputControlAnalog(keyOf(item, direction));
                    }
                }
                else if (kind == InputBindingKind.axis1D)
                {
                    key("negative", "Control for less");
                    key("primary", "Control for more");
                    analog = inputControlAnalog(keyOf(item, "negative")) ||
                        inputControlAnalog(keyOf(item, "primary"));
                }
                else
                {
                    key("primary", "Control");
                    analog = inputControlAnalog(keyOf(item, "primary"));
                }
                if (analog)
                {
                    JSONValue* dead = member(item, "deadZone");
                    result ~= InputSetting("deadZone", "Dead zone",
                        dead is null ? JSONValue(0.0) : *dead, PropertyEditor.number);
                    flag("invert", "Invert direction", false);
                }
                uint required = modifiers(item);
                foreach (index, modifier; editedModifiers)
                {
                    result ~= InputSetting(modifierSetting ~ modifier.to!string, "With " ~ modifierCaptions[index],
                        JSONValue((required & modifier) != 0), PropertyEditor.checkbox);
                }
                break;
        }
        return result;
    }

    /// Sets `key`, one of the settings of row `node`, to `value`. Renaming a context or an action
    /// also changes the entries of this file that name it. False, with `error`, when the value
    /// cannot be used or the file cannot be written.
    bool set(size_t node, string key, JSONValue value, out string error)
    {
        InputNode target = nodes[node];
        string old = identifierOf(node);
        return edit(delegate string(ref JSONValue edited)
        {
            JSONValue[] own = entries(edited, target.kind);
            JSONValue item = own[target.index];
            string problem;
            if (key == "identifier")
            {
                string name = value.str.strip;
                problem = identifierProblem(target, name);
                if (problem.length == 0)
                {
                    setMember(item, key, JSONValue(name));
                }
            }
            else if (target.kind == InputNodeKind.action && key == "contextIdentifier")
            {
                // The cooker reads the shorter name too.
                bool shorter = member(item, "contextIdentifier") is null && member(item, "context") !is null;
                setMember(item, shorter ? "context" : key, value);
            }
            else if (target.kind == InputNodeKind.context && key == "priority")
            {
                if (value.type == JSONType.integer && value.integer >= int.min && value.integer <= int.max)
                {
                    setMember(item, key, value);
                }
                else
                {
                    problem = "The priority must be a whole number.";
                }
            }
            else if (target.kind == InputNodeKind.binding)
            {
                problem = setBinding(item, key, value);
            }
            else
            {
                setMember(item, key, value);
            }
            if (problem.length != 0)
            {
                return problem;
            }
            own[target.index] = item;
            setEntries(edited, target.kind, own);
            if (key == "identifier" && target.kind != InputNodeKind.binding)
            {
                renameUses(edited, target.kind, old, value.str.strip);
            }
            if (target.kind == InputNodeKind.action && key == "contextIdentifier")
            {
                JSONValue[] bindings = entries(edited, InputNodeKind.binding);
                string before = actionContext(entry(root, target));
                foreach (ref binding; bindings)
                {
                    if (textOf(binding, "action") == old && textOf(binding, "context") == before)
                    {
                        setMember(binding, "context", value);
                    }
                }
                setEntries(edited, InputNodeKind.binding, bindings);
            }
            return null;
        }, error);
    }

    /// What the person should know about the entry in row `node`: keys that another binding of the
    /// same context also uses, or that this Designer does not edit the binding.
    string[] notes(size_t node)
    {
        InputNode target = nodes[node];
        JSONValue item = entry(root, target);
        string[] result;
        if (target.kind == InputNodeKind.context)
        {
            return result;
        }
        if (target.kind == InputNodeKind.action)
        {
            if (!identifiers(InputNodeKind.context).canFind(actionContext(item)))
            {
                result ~= "This action has no context in this file. Choose one so that its keys work.";
            }
            return result;
        }
        if (!identifiers(InputNodeKind.action).canFind(textOf(item, "action")))
        {
            result ~= "This binding's action is not in this file. Choose the action it triggers.";
        }
        if (!isEditable(item))
        {
            result ~= "This binding uses a chord, gesture or touch. Its controls are kept as they are in the file.";
            return result;
        }
        InputBindingKind kind = bindingKind(item);
        string valueKind;
        foreach (action; entries(root, InputNodeKind.action))
        {
            if (textOf(action, "identifier") == textOf(item, "action"))
            {
                valueKind = textOf(action, "valueKind");
            }
        }
        if (kind == InputBindingKind.composite2D && valueKind != "vector2")
        {
            result ~= "Four controls give a direction. Set the action's value to Direction (2D).";
        }
        else if (kind == InputBindingKind.axis1D && valueKind != "scalar")
        {
            result ~= "Two controls give an amount. Set the action's value to Amount.";
        }
        foreach (conflict; conflicts(target.index))
        {
            result ~= conflict;
        }
        return result;
    }

    // --- The file ---

    /// Applies `change` to the file as it is on disk and writes it, or returns the problem that
    /// `change` reports. The document keeps what it had when nothing was written.
    private bool edit(scope string delegate(ref JSONValue) change, out string error)
    {
        try
        {
            if (readText(path) != text)
            {
                error = baseName(path) ~ " changed outside the Designer, so it was read again. Repeat the edit.";
                return false;
            }
            JSONValue edited = parseJSON(text, JSONOptions.preserveObjectOrder);
            error = change(edited);
            if (error.length != 0)
            {
                return false;
            }
            JsonLayout layout = JsonLayout.of(text);
            foreach (kind; [InputNodeKind.context, InputNodeKind.action, InputNodeKind.binding])
            {
                auto before = entries(root, kind);
                auto after = entries(edited, kind);
                if (before.length == after.length)
                    foreach (i, item; after)
                        layout.keepInlineRecord(2, before[i], item);
            }
            string written = prettyJson(edited, "", &layout) ~ "\n";
            write(path, written);
            text = written;
            root = edited;
        }
        catch (Exception ex)
        {
            error = "Could not write " ~ baseName(path) ~ ": " ~ ex.msg;
            return false;
        }
        readNodes();
        return true;
    }

    private bool append(InputNodeKind kind, JSONValue added, out size_t node, out string error)
    {
        size_t index = entries(root, kind).length;
        if (!edit(delegate string(ref JSONValue edited)
        {
            setEntries(edited, kind, entries(edited, kind) ~ added);
            return null;
        }, error))
        {
            return false;
        }
        node = nodeOf(kind, index);
        return true;
    }

    /// Lists each context with its actions and each action with its bindings, in the file's order.
    /// Actions and bindings that name nothing in the file follow at the top level.
    private void readNodes()
    {
        nodes = null;
        JSONValue[] contexts = entries(root, InputNodeKind.context);
        JSONValue[] actions = entries(root, InputNodeKind.action);
        JSONValue[] bindings = entries(root, InputNodeKind.binding);
        bool[size_t] listedActions;
        bool[size_t] listedBindings;
        string caption(ref JSONValue item)
        {
            string name = textOf(item, "displayName");
            string identifier = textOf(item, "identifier");
            return name.length == 0 ? identifier : name ~ " (" ~ identifier ~ ")";
        }
        void listBinding(size_t index, size_t parent)
        {
            listedBindings[index] = true;
            nodes ~= InputNode(InputNodeKind.binding, index, parent, bindingCaption(bindings[index]) ~
                (conflicts(index).length != 0 ? "  (conflict)" : ""));
        }
        void listAction(size_t index, size_t parent)
        {
            listedActions[index] = true;
            size_t row = nodes.length;
            nodes ~= InputNode(InputNodeKind.action, index, parent, caption(actions[index]));
            string identifier = textOf(actions[index], "identifier");
            foreach (position; 0 .. bindings.length)
            {
                if (textOf(bindings[position], "action") == identifier && (position in listedBindings) is null)
                {
                    listBinding(position, row);
                }
            }
        }
        foreach (index; 0 .. contexts.length)
        {
            size_t row = nodes.length;
            nodes ~= InputNode(InputNodeKind.context, index, size_t.max, "Context: " ~ caption(contexts[index]));
            string identifier = textOf(contexts[index], "identifier");
            foreach (position; 0 .. actions.length)
            {
                if (actionContext(actions[position]) == identifier && (position in listedActions) is null)
                {
                    listAction(position, row);
                }
            }
        }
        foreach (index; 0 .. actions.length)
        {
            if ((index in listedActions) is null)
            {
                listAction(index, size_t.max);
            }
        }
        foreach (index; 0 .. bindings.length)
        {
            if ((index in listedBindings) is null)
            {
                listBinding(index, size_t.max);
            }
        }
    }

    // --- Entries ---

    private static JSONValue[] entries(ref JSONValue root, InputNodeKind kind)
    {
        JSONValue* found = member(root, sections[kind]);
        return found is null ? null : found.array;
    }

    private static void setEntries(ref JSONValue root, InputNodeKind kind, JSONValue[] items)
    {
        if (items.length != 0 || member(root, sections[kind]) !is null)
        {
            setMember(root, sections[kind], JSONValue(items));
        }
    }

    private static JSONValue entry(ref JSONValue root, InputNode node)
    {
        return entries(root, node.kind)[node.index];
    }

    private static string textOf(JSONValue item, string key)
    {
        JSONValue* found = member(item, key);
        return found is null || found.type != JSONType.string ? null : found.str;
    }

    private static string actionContext(JSONValue action)
    {
        return textOf(action, member(action, "contextIdentifier") !is null ? "contextIdentifier" : "context");
    }

    private string[] identifiers(InputNodeKind kind)
    {
        string[] result;
        foreach (item; entries(root, kind))
        {
            result ~= textOf(item, "identifier");
        }
        return result;
    }

    private string unused(InputNodeKind kind, string base)
    {
        string[] taken = identifiers(kind);
        string name = base;
        for (size_t suffix = 2; taken.canFind(name); ++suffix)
        {
            name = base ~ "-" ~ suffix.to!string;
        }
        return name;
    }

    private static string readable(string identifier)
    {
        import std.string : capitalize;
        return identifier.replace("-", " ").capitalize;
    }

    /// The cooker refuses a file with two entries of one kind and the same identifier.
    private string identifierProblem(InputNode target, string name)
    {
        string noun = nouns[target.kind];
        if (name.length == 0)
        {
            return "Give the " ~ noun ~ " an identifier.";
        }
        foreach (index, taken; identifiers(target.kind))
        {
            if (index != target.index && taken == name)
            {
                return "Another " ~ noun ~ " is already called '" ~ name ~ "'.";
            }
        }
        return null;
    }

    private static void renameUses(ref JSONValue edited, InputNodeKind kind, string old, string name)
    {
        void rename(InputNodeKind users, string[] keys)
        {
            JSONValue[] items = entries(edited, users);
            foreach (ref item; items)
            {
                foreach (key; keys)
                {
                    if (textOf(item, key) == old)
                    {
                        setMember(item, key, JSONValue(name));
                    }
                }
            }
            setEntries(edited, users, items);
        }
        if (kind == InputNodeKind.context)
        {
            rename(InputNodeKind.action, ["contextIdentifier", "context"]);
            rename(InputNodeKind.binding, ["context"]);
        }
        else
        {
            rename(InputNodeKind.binding, ["action"]);
        }
    }

    // --- Bindings ---

    private enum string modifierSetting = "requiredModifiers.";
    private enum InputModifier[4] editedModifiers = [InputModifier.control, InputModifier.shift, InputModifier.alt,
        InputModifier.superKey];
    private enum string[4] modifierCaptions = ["Ctrl", "Shift", "Alt", "Super"];

    private static InputBindingKind bindingKind(JSONValue binding)
    {
        string name = textOf(binding, "kind");
        foreach (kind; [InputBindingKind.axis1D, InputBindingKind.composite2D, InputBindingKind.chord,
            InputBindingKind.gesture, InputBindingKind.touch])
        {
            if (name == kind.to!string)
            {
                return kind;
            }
        }
        return InputBindingKind.control;
    }

    /// The members of a binding that hold its controls.
    private static string[] controlMembers(JSONValue binding)
    {
        switch (bindingKind(binding))
        {
            case InputBindingKind.composite2D: return directions.dup;
            case InputBindingKind.axis1D: return ["negative", "primary"];
            default: return ["primary"];
        }
    }

    /// The control that `key` of `binding` names, such as `key.space`, or null. A control given by
    /// its key code reads as the key's name.
    private static string keyOf(JSONValue binding, string key)
    {
        JSONValue* match = member(binding, key);
        if (match is null)
        {
            return null;
        }
        if (match.type == JSONType.string)
        {
            return match.str;
        }
        string control = textOf(*match, "control");
        if (control.length != 0)
        {
            return control;
        }
        string device = textOf(*match, "deviceClass");
        string kind = textOf(*match, "controlKind");
        if ((device.length != 0 && device != "keyboard") || (kind.length != 0 && kind != "key"))
        {
            return null;
        }
        foreach (code; ["meaning", "nativeCode"])
        {
            JSONValue* number = member(*match, code);
            if (number !is null && number.type == JSONType.integer && number.integer > 0)
            {
                uint value = cast(uint) number.integer;
                return canonicalControlName(InputDeviceClassification.keyboard, InputControlKind.key, value, value);
            }
        }
        return null;
    }

    private static void setKey(ref JSONValue binding, string key, string control)
    {
        if (control.length == 0)
        {
            removeMember(binding, key);
            return;
        }
        InputControlChoice choice = inputControlChoice(control);
        JSONValue* saved = member(binding, key);
        if (saved !is null && saved.type == JSONType.string && choice.device == InputDeviceClassification.keyboard)
        {
            setMember(binding, key, JSONValue(control));
            return;
        }
        JSONValue match = saved !is null && saved.type == JSONType.object ? *saved :
            parseJSON(`{}`, JSONOptions.preserveObjectOrder);
        setMember(match, "deviceClass", JSONValue(choice.device.to!string));
        setMember(match, "controlKind", JSONValue(choice.kind.to!string));
        setMember(match, "control", JSONValue(control));
        removeMember(match, "meaning");
        removeMember(match, "nativeCode");
        setMember(binding, key, match);
        if (inputControlAnalog(control) && member(binding, "deadZone") is null)
        {
            setMember(binding, "deadZone", JSONValue(0.2));
        }
    }

    private static bool isKeyboard(JSONValue binding)
    {
        if (!isEditable(binding))
        {
            return false;
        }
        foreach (key; controlMembers(binding))
        {
            string control = keyOf(binding, key);
            if (control.length != 0 && !control.startsWith("key."))
            {
                return false;
            }
        }
        return true;
    }

    /// Whether the Input page can edit this binding's controls.
    private static bool isEditable(JSONValue binding)
    {
        InputBindingKind kind = bindingKind(binding);
        if (kind != InputBindingKind.control && kind != InputBindingKind.axis1D &&
            kind != InputBindingKind.composite2D)
        {
            return false;
        }
        foreach (key; controlMembers(binding))
        {
            string control = keyOf(binding, key);
            if (control.length == 0 && member(binding, key) !is null)
            {
                return false;
            }
        }
        return true;
    }

    private static uint modifiers(JSONValue binding)
    {
        JSONValue* saved = member(binding, "requiredModifiers");
        if (saved is null)
        {
            return 0;
        }
        if (saved.type == JSONType.integer)
        {
            return cast(uint) saved.integer;
        }
        uint mask;
        if (saved.type == JSONType.array)
        {
            foreach (name; saved.array)
            {
                foreach (modifier; allModifiers)
                {
                    if (name.type == JSONType.string && name.str == modifier.to!string)
                    {
                        mask |= modifier;
                    }
                }
            }
        }
        return mask;
    }

    private enum InputModifier[6] allModifiers = [InputModifier.control, InputModifier.shift, InputModifier.alt,
        InputModifier.superKey, InputModifier.capsLock, InputModifier.numLock];

    /// Changes one setting of a binding, or returns why it cannot be.
    private string setBinding(ref JSONValue binding, string key, JSONValue value)
    {
        if (key == "action")
        {
            string before = textOf(binding, "action");
            string context;
            string next;
            foreach (action; entries(root, InputNodeKind.action))
            {
                string identifier = textOf(action, "identifier");
                context = identifier == before ? actionContext(action) : context;
                next = identifier == value.str ? actionContext(action) : next;
            }
            setMember(binding, key, value);
            if (next.length != 0 && textOf(binding, "context") == context)
            {
                setMember(binding, "context", JSONValue(next));
            }
            return null;
        }
        if (key == "kind")
        {
            string[] keys;
            foreach (old; controlMembers(binding))
            {
                keys ~= keyOf(binding, old);
            }
            string first = keys[$ - 1].length != 0 ? keys[$ - 1] : keys[0];
            foreach (old; controlMembers(binding))
            {
                removeMember(binding, old);
            }
            setMember(binding, key, value);
            string context = textOf(binding, "context");
            string[] spare = unusedKeys(context, 1);
            if (bindingKind(binding) == InputBindingKind.composite2D)
            {
                foreach (index, direction; directions)
                {
                    setKey(binding, direction, ["key.w", "key.s", "key.a", "key.d"][index]);
                }
            }
            else
            {
                if (bindingKind(binding) == InputBindingKind.axis1D)
                {
                    setKey(binding, "negative", spare[0]);
                }
                setKey(binding, "primary", first.length != 0 ? first : spare[0]);
            }
            return null;
        }
        if (key.startsWith(modifierSetting))
        {
            uint mask = modifiers(binding);
            JSONValue[] names;
            foreach (modifier; allModifiers)
            {
                bool wanted = key[modifierSetting.length .. $] == modifier.to!string ? value.boolean :
                    (mask & modifier) != 0;
                if (wanted)
                {
                    names ~= JSONValue(modifier.to!string);
                }
            }
            if (names.length == 0)
            {
                removeMember(binding, "requiredModifiers");
            }
            else
            {
                setMember(binding, "requiredModifiers", JSONValue(names));
            }
            return null;
        }
        if (key == "deadZone")
        {
            if (value.type != JSONType.float_ && value.type != JSONType.integer &&
                value.type != JSONType.uinteger)
            {
                return "The dead zone must be at least 0 and less than 1.";
            }
            double zone = value.type == JSONType.float_ ? value.floating :
                value.type == JSONType.integer ? value.integer : value.uinteger;
            if (!(zone >= 0 && zone < 1))
            {
                return "The dead zone must be at least 0 and less than 1.";
            }
            setMember(binding, "deadZone", JSONValue(zone));
            return null;
        }
        if (key == "invert")
        {
            if (value.type == JSONType.true_)
            {
                setMember(binding, "invert", JSONValue(true));
            }
            else
            {
                removeMember(binding, "invert");
            }
            return null;
        }
        setKey(binding, key, value.str);
        foreach (control; controlMembers(binding))
        {
            if (keyOf(binding, control).length != 0)
            {
                return null;
            }
        }
        return "A binding needs at least one control.";
    }

    /// The control member that Listen writes for the binding in row `node`.
    string listenMember(size_t node)
    {
        if (node >= nodes.length || nodes[node].kind != InputNodeKind.binding)
        {
            return null;
        }
        JSONValue binding = entry(root, nodes[node]);
        if (!isEditable(binding))
        {
            return null;
        }
        InputBindingKind kind = bindingKind(binding);
        if (kind == InputBindingKind.composite2D)
        {
            foreach (direction; directions)
            {
                if (keyOf(binding, direction).length == 0)
                {
                    return direction;
                }
            }
            return "up";
        }
        return "primary";
    }

    /// Writes a captured control onto the binding in row `node`. Keyboard modifiers from the
    /// capture become the binding's required modifiers.
    bool applyCapture(size_t node, string control, uint capturedModifiers, out string error)
    {
        string memberName = listenMember(node);
        if (memberName.length == 0 || control.length == 0)
        {
            error = "Select a binding before listening for a control.";
            return false;
        }
        InputNode target = nodes[node];
        return edit(delegate string(ref JSONValue edited)
        {
            JSONValue[] own = entries(edited, InputNodeKind.binding);
            JSONValue binding = own[target.index];
            setKey(binding, memberName, control);
            if (capturedModifiers != 0 && control.startsWith("key."))
            {
                JSONValue[] names;
                foreach (modifier; allModifiers)
                {
                    if ((capturedModifiers & modifier) != 0)
                    {
                        names ~= JSONValue(modifier.to!string);
                    }
                }
                if (names.length != 0)
                {
                    setMember(binding, "requiredModifiers", JSONValue(names));
                }
            }
            own[target.index] = binding;
            setEntries(edited, InputNodeKind.binding, own);
            return null;
        }, error);
    }

    private static string modifierPrefix(uint mask)
    {
        string prefix;
        foreach (index, modifier; editedModifiers)
        {
            prefix ~= (mask & modifier) != 0 ? modifierCaptions[index] ~ "+" : "";
        }
        return prefix;
    }

    private static string bindingCaption(JSONValue binding)
    {
        string[] captions;
        bool keyboard = isKeyboard(binding);
        string device = "Other device";
        foreach (key; controlMembers(binding))
        {
            string control = keyOf(binding, key);
            if (control.length != 0)
            {
                captions ~= inputControlCaption(control);
                InputDeviceClassification owner = inputControlChoice(control).device;
                if (owner == InputDeviceClassification.pointer)
                {
                    device = "Mouse";
                }
                else if (owner == InputDeviceClassification.controller)
                {
                    device = "Controller";
                }
            }
        }
        if (captions.length == 0)
        {
            captions = [textOf(binding, "identifier")];
        }
        return keyboard ? "Key: " ~ modifierPrefix(modifiers(binding)) ~ captions.join(" / ") :
            device ~ ": " ~ captions.join(" / ");
    }

    private string bindingContext(JSONValue binding)
    {
        string context = textOf(binding, "context");
        if (context.length != 0)
        {
            return context;
        }
        foreach (action; entries(root, InputNodeKind.action))
        {
            if (textOf(action, "identifier") == textOf(binding, "action"))
            {
                return actionContext(action);
            }
        }
        return null;
    }

    /// The controls of binding `index` that are used twice, by the rule the engine reports
    /// binding conflicts with: the same context, the same modifiers, the same direction and a
    /// shared control. Opposite directions of one stick are not a conflict.
    private string[] conflicts(size_t index)
    {
        JSONValue[] bindings = entries(root, InputNodeKind.binding);
        JSONValue own = bindings[index];
        string[] result;
        if (!isEditable(own))
        {
            return result;
        }
        bool inverted(JSONValue binding)
        {
            JSONValue* saved = member(binding, "invert");
            return saved !is null && saved.type == JSONType.true_;
        }
        string[] ownKeys;
        foreach (member; controlMembers(own))
        {
            string control = keyOf(own, member);
            if (control.length != 0 && ownKeys.canFind(control))
            {
                result ~= "This binding uses " ~ inputControlCaption(control) ~ " more than once.";
            }
            else if (control.length != 0)
            {
                ownKeys ~= control;
            }
        }
        foreach (position, other; bindings)
        {
            if (position == index || !isEditable(other) || modifiers(other) != modifiers(own) ||
                inverted(other) != inverted(own) || bindingContext(other) != bindingContext(own))
            {
                continue;
            }
            foreach (member; controlMembers(other))
            {
                string control = keyOf(other, member);
                if (ownKeys.canFind(control))
                {
                    result ~= "Conflict: " ~ modifierPrefix(modifiers(own)) ~ inputControlCaption(control) ~
                        " also triggers " ~ textOf(other, "action") ~ " in this context (binding " ~
                        textOf(other, "identifier") ~ ").";
                }
            }
        }
        return result;
    }

    /// `count` keys that no keyboard binding of `context` uses.
    private string[] unusedKeys(string context, size_t count)
    {
        string[] taken;
        foreach (binding; entries(root, InputNodeKind.binding))
        {
            if (bindingContext(binding) == context && isEditable(binding))
            {
                foreach (member; controlMembers(binding))
                {
                    taken ~= keyOf(binding, member);
                }
            }
        }
        InputKey[] keys = inputKeys();
        string[] result;
        foreach (key; keys)
        {
            if (result.length < count && !taken.canFind(key.control))
            {
                result ~= key.control;
            }
        }
        return result.length == count ? result : [keys[0].control];
    }
}
