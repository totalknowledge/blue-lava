// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// Finds where a script sends the player: the screens, pages, dialogs, cutscenes and session states that its
/// handlers and event listeners lead to. It follows the syntax tree of the source with the values it can
/// know, such as `showPage("options")`, and takes both sides of every condition it cannot. The script itself
/// never runs, the engine functions it calls do nothing here, and the work is bounded.
module bluelava.designer.script_flow;

import bluelava.designer.script_api_catalog : findScriptApiFunction;
import bluelava.designer.script_languages : ScriptSource;
import bluelava.designer.script_tree;
import std.algorithm.searching : all, canFind, endsWith, startsWith;
import std.conv : to;
import std.math : floor, trunc;
import std.string : indexOf, strip, toLower;

/// A control of a screen, as far as a script can lead to or from it.
struct FlowControl
{
    string identifier;
    /// The page or dialog that holds the control, or null.
    string page;
    bool isPage;
    bool isDialog;
    bool isButton;
    /// False for a page that starts hidden.
    bool visible = true;
    /// What a click does, in order: a built-in action kind, or `handler` with the script and function.
    FlowStep[] steps;
}

struct FlowStep
{
    string kind;
    string script;
    string handler;
}

struct FlowScreenSource
{
    /// The identifier of the definition, and of each startup instance of it.
    string identifier;
    string[] instances;
    bool visible;
    FlowControl[] controls;
    /// Handlers that the definition calls for other events of a control, such as a dialog's result.
    FlowStep[][string] otherSteps;
}

struct FlowScriptSource
{
    string identifier;
    /// The files the script consists of.
    ScriptSource[] sources;
    string[] versions;
    string initialize;
    string update;
    string[] handlers;
}

enum sessionMenu = "mainMenu";
enum sessionActive = "active";
enum sessionPaused = "paused";
enum sessionExit = "exit";

enum FlowPlaceKind
{
    none,
    start,
    session,
    screen,
    page,
    dialog,
    cutscene,
    /// The source does not say where it leads without running it.
    unknown,
}

struct FlowPlace
{
    FlowPlaceKind kind;
    /// The screen of a page or dialog.
    string screen;
    string identifier;
}

enum FlowTriggerKind
{
    /// The script does it by itself, when it starts or when the session changes.
    script,
    control,
    input,
}

/// One way the script leads from a place to another.
struct ScriptMove
{
    FlowPlace from;
    FlowPlace to;
    FlowTriggerKind trigger;
    /// The control or the input action.
    string name;
    string screen;
    string handler;
    /// Where the source says so: a file of the script and a line, or 0 when unknown.
    string relative;
    size_t line;
}

struct ScriptSpot
{
    string relative;
    size_t line;
}

struct ScriptMoves
{
    ScriptMove[] moves;
    /// Handlers that were followed to their end and lead nowhere else.
    string[] staying;
    /// Where the source declares each handler.
    ScriptSpot[string] handlers;
    /// True when the script was too long to follow all of it.
    bool incomplete;
}

/// Follows `script` from the session state `start` on.
ScriptMoves findScriptMoves(const FlowScriptSource script, const FlowScreenSource[] screens, const string[] inputActions,
    string start, const(shared(bool))* cancelled = null)
{
    auto follower = new Follower(script, screens, inputActions, start);
    follower.cancelled = cancelled;
    follower.follow();
    return follower.found;
}

// --- Values ---

private enum ValueKind
{
    unknown,
    nothing,
    number,
    text,
    list,
    thing,
    function_,
    /// The `bluelava` module, and one of its functions.
    api,
    engine,
    screen,
    control,
    cutscene,
    event,
}

private struct Value
{
    ValueKind kind;
    double number = 0;
    /// A text, the identifier of a handle, or the name of an engine function.
    string text;
    string screen;
    Items items;
    Thing thing;
    ScriptFunction target;
    Scope scope_;
    /// What an unknown value can be, when the source limits it.
    Value[] options;
    bool character;
    /// True for a byte of an encoded event, which has whatever value the script checks for.
    bool expected;

    /// Whether it leads to something that can change.
    bool refers() const
    {
        return items !is null || thing !is null || scope_ !is null;
    }

    static Value of(double number)
    {
        Value value;
        value.kind = ValueKind.number;
        value.number = number;
        return value;
    }

    static Value of(string text)
    {
        Value value;
        value.kind = ValueKind.text;
        value.text = text;
        return value;
    }

    static Value named(ValueKind kind, string text, string screen = null)
    {
        Value value;
        value.kind = kind;
        value.text = text;
        value.screen = screen;
        return value;
    }

    static Value listOf(Value[] values, string type = null)
    {
        Value value;
        value.kind = ValueKind.list;
        value.items = new Items();
        value.items.values = values;
        value.items.type = type;
        return value;
    }

    static Value of(Thing thing)
    {
        Value value;
        value.kind = ValueKind.thing;
        value.thing = thing;
        return value;
    }

    bool known() const
    {
        return kind != ValueKind.unknown;
    }

    bool handle() const
    {
        return kind == ValueKind.screen || kind == ValueKind.control || kind == ValueKind.cutscene;
    }
}

private final class Items
{
    Value[] values;
    /// The type of the elements, for those that were never set.
    string type;
}

private final class Thing
{
    ScriptType type;
    Value[string] fields;
    /// True for a D struct, which is copied when it is assigned.
    bool copied;
}

/// The names of a block. There are few, so they are searched one by one.
private final class Scope
{
    string[] names;
    Value[] values;
    Scope outer;

    this(Scope outer)
    {
        this.outer = outer;
    }

    Value* find(string name)
    {
        foreach (index, known; names)
        {
            if (known == name)
            {
                return &values[index];
            }
        }
        return null;
    }

    void set(string name, Value value)
    {
        if (Value* known = find(name))
        {
            *known = value;
            return;
        }
        names ~= name;
        values ~= value;
    }
}

private final class Frame
{
    ScriptFunction function_;
    /// The call in the caller.
    Node call;
    Scope scope_;
    Thing self;
    Value result;
    size_t file;
    Frame below;
}

private struct Effect
{
    FlowPlace to;
    Node[] sites;
    ScriptFunction[] functions;
    /// True once the session has changed since the event, so what follows comes from the new state.
    bool later;
    string state;
}

/// What can differ between two moments of a script.
private final class World
{
    Value[string][] globals;
    string state;
    bool[string] visible;
    string dialog;
    Listener[] listeners;

    struct Listener
    {
        string event;
        Value callback;
    }

    World clone() const
    {
        auto copy = new World();
        auto copier = Copier();
        auto self = cast(World) this;
        foreach (names; self.globals)
        {
            copy.globals ~= copier.copy(names);
        }
        copy.state = state;
        copy.visible = self.visible.dup;
        copy.dialog = dialog;
        foreach (listener; self.listeners)
        {
            copy.listeners ~= Listener(listener.event, copier.copy(listener.callback));
        }
        return copy;
    }
}

private struct Copier
{
    private Items[Items] items;
    private Thing[Thing] things;
    private Scope[Scope] scopes;

    Value copy(Value value)
    {
        if (value.items !is null)
        {
            if (auto known = value.items in items)
            {
                value.items = *known;
            }
            else
            {
                auto made = new Items();
                items[value.items] = made;
                made.type = value.items.type;
                made.values = copy(value.items.values);
                value.items = made;
            }
        }
        if (value.thing !is null)
        {
            value.thing = copy(value.thing);
        }
        if (value.scope_ !is null)
        {
            value.scope_ = copy(value.scope_);
        }
        return value;
    }

    Thing copy(Thing thing)
    {
        if (auto known = thing in things)
        {
            return *known;
        }
        auto made = new Thing();
        things[thing] = made;
        made.type = thing.type;
        made.copied = thing.copied;
        made.fields = copy(thing.fields);
        return made;
    }

    Scope copy(Scope scope_)
    {
        if (auto known = scope_ in scopes)
        {
            return *known;
        }
        auto made = new Scope(null);
        scopes[scope_] = made;
        made.names = scope_.names.dup;
        made.values = copy(scope_.values);
        made.outer = scope_.outer is null ? null : copy(scope_.outer);
        return made;
    }

    Value[string] copy(Value[string] names)
    {
        Value[string] made = names.dup;
        foreach (ref value; made)
        {
            if (value.refers)
            {
                value = copy(value);
            }
        }
        return made;
    }

    private Value[] copy(Value[] values)
    {
        Value[] made = values.dup;
        foreach (ref value; made)
        {
            if (value.refers)
            {
                value = copy(value);
            }
        }
        return made;
    }
}

private final class TooLong : Exception
{
    this()
    {
        super("The script takes too long to follow.");
    }
}

/// Ends a function that only computes something, when that takes more work than its result is worth.
private final class TooQuiet : Exception
{
    this()
    {
        super("The result stays unknown.");
    }
}

private enum Flow
{
    next,
    break_,
    continue_,
    return_,
}

// --- Following ---

private final class Follower
{
    ScriptMoves found;
    const(shared(bool))* cancelled;

    private const FlowScriptSource script;
    private const FlowScreenSource[] screens;
    private const string[] inputActions;
    private string startState;

    private ScriptTree[] trees;
    private ScriptFunction[][string] functions;
    private ScriptType[string] types;
    private ScriptTree[string] enums;
    private struct Constant { Node node; size_t index; }
    private Constant[string][] constants;
    private bool[string] texts;

    // One path through the source.
    private World world;
    private Frame top;
    private size_t depth;
    private Effect[] effects;
    private bool changed;
    /// True once the script has changed something that lasts.
    private bool touched;
    /// The input actions that the script asks for by itself, rather than through an event.
    private bool[string] asked;
    private bool askedUnknown;
    /// True once the script compares the kind of an event with `pressed`, which some use in place of `activated`.
    private bool asksPressed;
    /// How many functions that cannot lead anywhere are being followed, one inside the other.
    private size_t quiet;
    /// The step at which the outermost of them is given up.
    private size_t quietEnd;
    /// The expression that is a statement of its own, so that its value is not used.
    private Node statement;
    /// Counts the calls that may have changed something.
    private size_t doings;
    /// True when the innermost of them depends on something unknown, so that its result is unknown too.
    private bool unclear;
    private string pressed;
    private size_t steps;
    private size_t allSteps;
    private bool unresolved;
    private Value[] lengths;
    private bool[Node] decided;
    private bool[] decisions;
    private const(bool)[] prefix;
    private bool[Node] guide;
    private string[] askedNow;

    // All paths from one event.
    private Path[] waiting;
    private bool[Node][2] covered;

    /// One way to answer the conditions that the source leaves open: the first ones in order, and then by place.
    private struct Path
    {
        const(bool)[] prefix;
        bool[Node] guide;
    }

    /// What is known of a moment from following it without any event.
    private struct Quiet
    {
        /// The path that took the most steps.
        bool[Node] longest;
        /// What events did at this moment, one for each course that the script took.
        bool[ulong] courses;
        FlowPlace[] usual;
        bool[Node][2] covered;
        /// For each input action that the script asks for, the paths that come to each place that asks.
        bool[Node][][string] askers;
        bool askedUnknown;
    }
    private bool[Node] longest;
    private size_t longestSteps;
    /// Which way every condition went, and what came of it, while `marking`.
    private bool[ulong] course;
    private bool marking;
    private bool[Node][string] askedAt;
    private bool[Node][][string] askers;

    private enum size_t pathSteps = 1_000_000;
    private enum size_t scriptSteps = 60_000_000;
    private enum size_t quietSteps = 1_000;
    private enum size_t mostPaths = 2_000;
    private enum size_t mostMoments = 40;
    private enum size_t deepest = 40;

    private struct Outcome
    {
        World world;
        Effect[] effects;
    }

    private struct Trigger
    {
        FlowTriggerKind kind;
        string name;
        string screen;
        string handler;
        FlowPlace from;
    }

    this(const FlowScriptSource script, const FlowScreenSource[] screens, const string[] inputActions, string start)
    {
        this.script = script;
        this.screens = screens;
        this.inputActions = inputActions;
        startState = start;
        foreach (index, source; script.sources)
        {
            trees ~= parseScript(ScriptSource(source.relative, cast() source.language, source.text), index, script.versions);
        }
        foreach (tree; trees)
        {
            foreach (made; tree.functions)
            {
                functions[made.name] ~= made;
            }
            foreach (type; tree.types)
            {
                if (type.name !in types)
                {
                    types[type.name] = type;
                }
            }
            foreach (name, _; tree.enumNames)
            {
                if (name !in enums)
                {
                    enums[name] = tree;
                }
            }
            Constant[string] own;
            if (isD(tree.source))
            {
                foreach (statement; tree.statements)
                {
                    foreach (index, name; statement.names)
                    {
                        own[name] = Constant(statement, index);
                    }
                }
            }
            constants ~= own;
            collectTexts(tree.source);
        }
    }

    private static bool isD(const ScriptSource source)
    {
        return source.language.id == "d";
    }

    private void collectTexts(const ScriptSource source)
    {
        import bluelava.designer.script_languages : ScriptToken, tokenize;
        foreach (token; tokenize(source.language, source.text))
        {
            if (token.kind == ScriptToken.Kind.stringLiteral && token.text.length > 2)
            {
                texts[token.text[1 .. $ - 1]] = true;
            }
        }
    }

    void follow()
    {
        if (trees.length == 0)
        {
            return;
        }
        foreach (handler; script.handlers)
        {
            if (auto target = lookup(handler))
            {
                found.handlers[handler] = ScriptSpot(script.sources[target.file].relative, target.line);
            }
        }
        auto first = new World();
        first.globals.length = trees.length;
        first.state = startState;
        foreach (screen; screens)
        {
            first.visible[screen.identifier] = screen.visible;
        }
        // Loading the file and the initialize function. Cutscenes they start come before everything else.
        Outcome[] loaded = explore(first, {
            load();
            runEntry(script.initialize);
        });
        Trigger opening;
        opening.from = FlowPlace(FlowPlaceKind.start);
        record(loaded, opening);
        World ready = loaded.length == 0 ? first : loaded[0].world;
        Trigger none;

        bool[string] seen;
        World[] moments;
        void reach(const Outcome[] outcomes)
        {
            foreach (outcome; outcomes)
            {
                string key = momentKey(outcome.world);
                if (key !in seen && moments.length < mostMoments && outcome.world.state != sessionExit)
                {
                    seen[key] = true;
                    moments ~= cast(World) outcome.world;
                }
            }
        }
        foreach (state; [startState, sessionMenu, sessionActive, sessionPaused])
        {
            World entered = ready.clone();
            entered.state = state;
            Outcome[] outcomes = explore(entered, { changed = true; runEntry(script.update); });
            none.from = FlowPlace(FlowPlaceKind.session, null, state);
            record(outcomes, none);
            reach(outcomes.length == 0 ? [Outcome(entered)] : outcomes);
        }
        bool[string] clicked;
        Quiet[] usuals;
        void idle(World moment)
        {
            // What happens in any case is not the doing of a button or a key.
            usual = null;
            // Another moment of the same session state has shown most of it.
            Quiet* known;
            foreach (index, ref other; usuals)
            {
                known = moments[index].state == moment.state ? &other : known;
            }
            Outcome[] outcomes = explore(moment, { settle(); }, known);
            none.from = FlowPlace(FlowPlaceKind.session, null, moment.state);
            record(outcomes, none);
            foreach (outcome; outcomes)
            {
                foreach (ref effect; outcome.effects)
                {
                    usual ~= effect.to;
                }
            }
            usual ~= known is null ? null : known.usual;
            auto made = Quiet(longest, null, usual, covered, askers, askedUnknown);
            if (known !is null)
            {
                foreach (action, guides; known.askers)
                {
                    made.askers[action] = made.askers.get(action, null) ~ guides;
                }
            }
            usuals ~= made;
        }
        void clickAll(World moment)
        {
            foreach (ref screen; screens)
            {
                string page = shownPage(moment, screen);
                foreach (ref control; screen.controls)
                {
                    bool here = control.page.length == 0 || control.page == page || control.page == moment.dialog;
                    if (!here || !moment.visible.get(screen.identifier, false) || (moment.dialog.length != 0 &&
                        control.page != moment.dialog && control.identifier != moment.dialog) || !concerns(screen, control))
                    {
                        continue;
                    }
                    clicked[screen.identifier ~ "/" ~ control.identifier] = true;
                    reach(click(moment, screen, control));
                }
            }
        }
        // The buttons of every moment come first, because most of a game's flow is in them.
        size_t next;
        size_t[string] tried;
        bool more = true;
        while (more && !isSpent)
        {
            more = false;
            for (; next < moments.length && !isSpent; ++next)
            {
                idle(moments[next]);
                clickAll(moments[next]);
            }
            foreach (action; inputActions)
            {
                if (action !in texts)
                {
                    continue;
                }
                size_t from = tried.get(action, 0);
                size_t until = moments.length;
                foreach (place; from .. until)
                {
                    if (place >= usuals.length || isSpent)
                    {
                        break;
                    }
                    usual = usuals[place].usual;
                    reach(press(moments[place], action, usuals[place]));
                    tried[action] = place + 1;
                    more = true;
                }
            }
            more = more || next < moments.length;
        }
        usual = null;
        // Controls on screens that the script never showed above, because it depends on something unknown.
        foreach (ref screen; screens)
        {
            foreach (ref control; screen.controls)
            {
                if (screen.identifier ~ "/" ~ control.identifier in clicked || !concerns(screen, control))
                {
                    continue;
                }
                foreach (state; [sessionMenu, sessionActive, sessionPaused])
                {
                    World entered = ready.clone();
                    entered.state = state;
                    entered.visible[screen.identifier] = true;
                    cast(void) click(entered, screen, control, true);
                }
            }
        }
        foreach (handler; script.handlers)
        {
            if (!found.moves.canFind!(move => move.handler == handler) && !found.staying.canFind(handler))
            {
                followHandler(ready, handler);
            }
        }
        found.incomplete = found.incomplete || isSpent;
    }

    private bool isSpent() const
    {
        import core.atomic : atomicLoad;
        return allSteps >= scriptSteps || (cancelled !is null && atomicLoad(*cancelled));
    }

    private Outcome[] press(World moment, string action, ref Quiet known)
    {
        Trigger trigger;
        trigger.kind = FlowTriggerKind.input;
        trigger.name = action;
        trigger.from = placeOf(moment);
        bool heard;
        void hear()
        {
            pressed = action;
            send("input_action", ["action": Value.of(action), "pressed": Value.of(1), "released": Value.of(0),
                "cancelled": Value.of(0), "repeated": Value.of(0), "owner": Value.of(0), "value": Value.of(1)]);
        }
        Outcome[] outcomes = explore(moment, {
            hear();
            heard = heard || touched || world.state != momentState;
        });
        record(outcomes, trigger);
        if (heard || known.askedUnknown)
        {
            // Many keys do the same, such as one for each square of a board. Two paths tell.
            ulong took = courseOf(moment, { hear(); settle(); }, null);
            took = took * 31 + courseOf(moment, { hear(); settle(); }, known.longest);
            if (took in known.courses)
            {
                return null;
            }
            known.courses[took] = true;
            outcomes = explore(moment, { hear(); settle(); }, &known, action);
            record(outcomes, trigger);
        }
        // A script that only asks for the action goes its usual way up to there.
        else if (action in known.askers)
        {
            outcomes = explore(moment, { pressed = action; settle(); }, &known, action);
            record(outcomes, trigger);
        }
        return outcomes;
    }

    /// The course of one path, which starts like `guide`.
    private ulong courseOf(World moment, scope void delegate() event, bool[Node] guide)
    {
        waiting = null;
        foreach (side; 0 .. 2)
        {
            covered[side] = null;
        }
        course = null;
        marking = true;
        scope (exit) marking = false;
        start(moment, Path(null, guide));
        try
        {
            event();
        }
        catch (TooLong)
        {
        }
        allSteps += steps;
        foreach (ref effect; effects)
        {
            mark(hashOf(effect.to));
        }
        // How often something was done does not count, because one key is found earlier in a list than another.
        ulong all;
        foreach (what; course.byKey)
        {
            all += hashOf(what, 7919);
        }
        return all;
    }

    /// Reads a handler that no control of a known screen calls.
    private void followHandler(World ready, string handler)
    {
        Trigger trigger;
        trigger.handler = handler;
        Outcome[] outcomes = explore(ready, { runEntry(handler); });
        note(outcomes, trigger);
    }

    /// Whether the script may do something when `control` is clicked.
    private bool concerns(ref const FlowScreenSource screen, ref const FlowControl control) const
    {
        bool own(const FlowStep[] steps)
        {
            foreach (step; steps)
            {
                if (step.script == script.identifier)
                {
                    return true;
                }
            }
            return false;
        }
        if (own(control.steps) || own(screen.otherSteps.get(control.identifier, null)))
        {
            return true;
        }
        return (control.isButton || control.isDialog) && (control.identifier in texts || (control.steps.length != 0 &&
            script.update.length != 0 && (screen.identifier in texts || screen.instances.canFind!(name => name in texts))));
    }

    private Outcome[] click(World moment, ref const FlowScreenSource screen, ref const FlowControl control,
        bool assumed = false)
    {
        Trigger trigger;
        trigger.kind = FlowTriggerKind.control;
        trigger.name = control.identifier;
        trigger.screen = screen.identifier;
        trigger.from = control.page.length == 0 ? FlowPlace(FlowPlaceKind.screen, null, screen.identifier) :
            FlowPlace(isDialog(screen, control.page) ? FlowPlaceKind.dialog : FlowPlaceKind.page, screen.identifier,
                control.page);
        if (!assumed && control.page.length == 0)
        {
            string page = shownPage(moment, screen);
            if (page.length != 0)
            {
                trigger.from = FlowPlace(FlowPlaceKind.page, screen.identifier, page);
            }
        }
        if (control.isDialog)
        {
            trigger.from = FlowPlace(FlowPlaceKind.dialog, screen.identifier, control.identifier);
        }
        Outcome[] all;
        foreach (step; control.steps ~ screen.otherSteps.get(control.identifier, null))
        {
            if (step.kind == "handler" && step.script == script.identifier)
            {
                trigger.handler = step.handler;
            }
        }
        void send(string kind)
        {
            Outcome[] outcomes = explore(moment, {
                if (kind != "pressed")
                {
                    foreach (step; control.steps ~ screen.otherSteps.get(control.identifier, null))
                    {
                        take(step);
                    }
                }
                this.send("ui_event", ["kind": Value.of(kind), "control_id": Value.of(control.identifier),
                    "interface": Value.named(ValueKind.screen, screen.identifier), "action_id": Value.of(1),
                    "item_id": Value.of(0)]);
                if (control.isDialog)
                {
                    world.dialog = null;
                }
                settle(false);
            });
            note(outcomes, trigger);
            all ~= outcomes;
        }
        send(control.isDialog ? "modalResult" : "activated");
        if (!control.isDialog && asksPressed)
        {
            send("pressed");
        }
        return all;
    }

    private void take(const FlowStep step)
    {
        switch (step.kind)
        {
            case "handler":
                if (step.script == script.identifier)
                {
                    runEntry(step.handler);
                }
                break;
            case "newGame", "continueGame", "resumeGame": world.state = sessionActive; break;
            case "pauseGame": world.state = sessionPaused; break;
            case "togglePause": world.state = world.state == sessionPaused ? sessionActive : sessionPaused; break;
            case "returnToMainMenu": world.state = sessionMenu; break;
            case "quit": world.state = sessionExit; break;
            default: break;
        }
    }

    /// Lets the script's update function see what an event left behind, and then a new session state.
    private void settle(bool always = true)
    {
        // The update after an event that left nothing behind is the same as without the event.
        if (!always && !touched && world.state == momentState)
        {
            return;
        }
        string before = world.state;
        string entered = pressed;
        changed = changed || world.state != momentState;
        runEntry(script.update);
        pressed = null;
        if (entered.length != 0 || world.state != before || world.state != momentState)
        {
            if (world.state != momentState)
            {
                changed = true;
                runEntry(script.update);
            }
        }
    }

    private string momentState;
    /// Where the script goes from the current moment without any event.
    private FlowPlace[] usual;

    private static bool isDialog(ref const FlowScreenSource screen, string page)
    {
        foreach (ref control; screen.controls)
        {
            if (control.isDialog && control.identifier == page)
            {
                return true;
            }
        }
        return false;
    }

    private string shownPage(const World moment, ref const FlowScreenSource screen) const
    {
        string shown;
        foreach (ref control; screen.controls)
        {
            if (control.isPage && moment.visible.get(screen.identifier ~ "/" ~ control.identifier, control.visible))
            {
                shown = control.identifier;
            }
        }
        return shown;
    }

    /// Where the player is: the dialog, page or screen with buttons that is in front, or the session state.
    private FlowPlace placeOf(const World moment) const
    {
        foreach_reverse (ref screen; screens)
        {
            if (!moment.visible.get(screen.identifier, false) || !screen.controls.canFind!(control => control.isButton) ||
                !known(screen))
            {
                continue;
            }
            if (moment.dialog.length != 0 && isDialog(screen, moment.dialog))
            {
                return FlowPlace(FlowPlaceKind.dialog, screen.identifier, moment.dialog);
            }
            string page = shownPage(moment, screen);
            return page.length != 0 ? FlowPlace(FlowPlaceKind.page, screen.identifier, page) :
                FlowPlace(FlowPlaceKind.screen, null, screen.identifier);
        }
        return FlowPlace(FlowPlaceKind.session, null, moment.state);
    }

    /// Whether the script works with `screen` at all.
    private bool known(ref const FlowScreenSource screen) const
    {
        return screen.identifier in texts || screen.instances.canFind!(name => name in texts);
    }

    private string momentKey(const World moment) const
    {
        FlowPlace place = placeOf(moment);
        return moment.state ~ "/" ~ place.screen ~ "/" ~ place.identifier ~ "/" ~ moment.dialog;
    }

    /// Records what came of a click or a handler, or that it came to nothing.
    private void note(Outcome[] outcomes, Trigger trigger)
    {
        size_t before = found.moves.length;
        bool missed = unresolved;
        record(outcomes, trigger);
        if (trigger.handler.length == 0 || found.moves[before .. $].canFind!(move => move.from == trigger.from))
        {
            return;
        }
        bool moved = outcomes.canFind!(outcome => outcome.effects.length != 0);
        if ((missed || lookup(trigger.handler) is null) && !moved)
        {
            ScriptMove move;
            move.from = trigger.from;
            move.to = FlowPlace(FlowPlaceKind.unknown, null, script.identifier ~ "." ~ trigger.handler);
            move.trigger = trigger.kind;
            move.name = trigger.name;
            move.screen = trigger.screen;
            move.handler = trigger.handler;
            if (auto target = lookup(trigger.handler))
            {
                move.relative = script.sources[target.file].relative;
                move.line = target.line;
            }
            add(move);
        }
        else if (!found.staying.canFind(trigger.handler))
        {
            found.staying ~= trigger.handler;
        }
    }

    private ScriptFunction lookup(string name)
    {
        // A JAR callback names its class too.
        string own = name[name.indexOf('#') + 1 .. $];
        auto known = own in functions;
        return known is null ? null : (*known)[0];
    }

    private void record(const Outcome[] outcomes, Trigger trigger)
    {
        foreach (outcome; outcomes)
        {
            foreach (ref effect; outcome.effects)
            {
                ScriptMove move;
                move.from = effect.later && trigger.from.kind != FlowPlaceKind.start ?
                    FlowPlace(FlowPlaceKind.session, null, effect.state) : trigger.from;
                move.to = effect.to;
                if (!effect.later)
                {
                    move.trigger = trigger.kind;
                    move.name = trigger.name;
                    move.screen = trigger.screen;
                    move.handler = trigger.handler;
                }
                if (trigger.kind != FlowTriggerKind.script && !effect.later && usual.canFind(effect.to))
                {
                    continue;
                }
                if (move.from == move.to || (move.from.kind == FlowPlaceKind.none && move.handler.length == 0) ||
                    (move.to.kind == FlowPlaceKind.screen && move.from.screen == move.to.identifier))
                {
                    continue;
                }
                size_t site = chooseSite(effect);
                if (effect.sites.length != 0)
                {
                    move.relative = script.sources[effect.sites[site].file].relative;
                    move.line = effect.sites[site].line;
                }
                add(move);
            }
        }
    }

    private void add(ScriptMove move)
    {
        foreach (ref known; found.moves)
        {
            if (known.from == move.from && known.to == move.to && known.trigger == move.trigger &&
                known.name == move.name && known.screen == move.screen)
            {
                return;
            }
        }
        found.moves ~= move;
    }

    /// The call that says where to go: the innermost one whose arguments are written out, outside of a
    /// function that only passes its parameters on.
    private static size_t chooseSite(ref const Effect effect)
    {
        foreach (index, site; effect.sites)
        {
            bool outermost = index + 1 == effect.sites.length;
            const ScriptFunction within = index < effect.functions.length ? effect.functions[index] : null;
            bool single = within !is null && within.body_ !is null && isSingleCall(within.body_);
            bool passes = single && within.parameters.length != 0;
            bool plain = single && !outermost && site.children.length == 1;
            bool written = true;
            foreach (argument; site.children.length == 0 ? null : site.children[1 .. $])
            {
                written = written && isWritten(argument);
            }
            if (written && !passes && !plain)
            {
                return index;
            }
        }
        return 0;
    }

    /// Whether a function does nothing but call another one.
    private static bool isSingleCall(const Node body_)
    {
        if (body_.kind != NodeKind.block)
        {
            return true;
        }
        if (body_.children.length != 1 || body_.children[0] is null)
        {
            return body_.children.length == 0;
        }
        NodeKind kind = body_.children[0].kind;
        return kind == NodeKind.call || kind == NodeKind.return_;
    }

    private static bool isWritten(const Node node)
    {
        switch (node.kind)
        {
            case NodeKind.text, NodeKind.number, NodeKind.nothing:
                return true;
            case NodeKind.member:
                return node.children[0].kind == NodeKind.name && node.children[0].text.length != 0 &&
                    node.children[0].text[0] >= 'A' && node.children[0].text[0] <= 'Z' || isWritten(node.children[0]);
            case NodeKind.unary:
                return isWritten(node.children[0]);
            default:
                return false;
        }
    }

    // --- Paths ---

    /// Follows `event` from `moment` once for every side of the conditions that the source leaves open.
    /// With `known`, it leaves out what following the moment without an event has shown already.
    private Outcome[] explore(World moment, scope void delegate() event, Quiet* known = null, string action = null)
    {
        Outcome[] outcomes;
        waiting = null;
        if (known !is null)
        {
            waiting = [Path.init, Path(null, known.longest)];
            foreach (guide; known.askers.get(action, null))
            {
                waiting ~= Path(null, guide);
            }
        }
        else
        {
            waiting = [Path.init];
        }
        foreach (side; 0 .. 2)
        {
            covered[side] = known is null ? null : known.covered[side].dup;
        }
        askedAt = null;
        askers = null;
        longest = null;
        longestSteps = 0;
        unresolved = false;
        for (size_t path; path < waiting.length; ++path)
        {
            if (path == mostPaths || isSpent)
            {
                found.incomplete = true;
                break;
            }
            start(moment, waiting[path]);
            bool ended = true;
            try
            {
                event();
            }
            catch (TooLong)
            {
                found.incomplete = true;
                unresolved = true;
                ended = false;
            }
            foreach (name; askedNow)
            {
                askers[name] ~= decided;
            }
            if (steps > longestSteps)
            {
                longestSteps = steps;
                longest = decided;
            }
            allSteps += steps;
            if (ended || effects.length != 0)
            {
                outcomes ~= Outcome(world, effects);
            }
        }
        return outcomes;
    }

    /// Goes back to `moment`, before a path is followed.
    private void start(World moment, Path path)
    {
        prefix = path.prefix;
        guide = path.guide;
        askedNow = null;
        world = moment.clone();
        momentState = world.state;
        top = null;
        depth = 0;
        effects = null;
        changed = false;
        touched = false;
        quiet = 0;
        unclear = false;
        pressed = null;
        steps = 0;
        lengths = null;
        decided = null;
        decisions = null;
    }

    private bool decide(Node site)
    {
        if (quiet != 0)
        {
            unclear = true;
            return false;
        }
        if (auto known = site in decided)
        {
            return *known;
        }
        bool outcome = decisions.length < prefix.length ? prefix[decisions.length] :
            guide.get(site, true);
        covered[outcome][site] = true;
        if (site !in covered[!outcome])
        {
            covered[!outcome][site] = true;
            waiting ~= Path(decisions.dup ~ !outcome, guide);
        }
        decisions ~= outcome;
        decided[site] = outcome;
        return outcome;
    }

    private void spend()
    {
        if (++steps > pathSteps)
        {
            throw new TooLong();
        }
        if (quiet != 0 && steps > quietEnd)
        {
            throw new TooQuiet();
        }
    }

    // --- Running functions ---

    private void load()
    {
        foreach (index, tree; trees)
        {
            if (isD(tree.source))
            {
                continue;
            }
            auto frame = new Frame();
            frame.file = index;
            frame.scope_ = new Scope(null);
            enter(frame);
            foreach (made; tree.functions)
            {
                if (made.body_ !is null)
                {
                    world.globals[index][made.name] = functionValue(made, null, null);
                }
            }
            foreach (type; tree.types)
            {
                world.globals[index].remove(type.name);
            }
            foreach (statement; tree.statements)
            {
                if (statement.kind == NodeKind.variables)
                {
                    foreach (place, name; statement.names)
                    {
                        world.globals[index][name] = statement.children[place] is null ? nothing() :
                            evaluate(statement.children[place]);
                    }
                }
                else
                {
                    cast(void) execute(statement);
                }
            }
            top = null;
            depth = 0;
        }
    }

    private static Value nothing()
    {
        Value value;
        value.kind = ValueKind.nothing;
        return value;
    }

    private static Value functionValue(ScriptFunction target, Scope scope_, Thing self)
    {
        Value value;
        value.kind = ValueKind.function_;
        value.target = target;
        value.scope_ = scope_;
        value.thing = self;
        return value;
    }

    private void runEntry(string name)
    {
        if (name.length == 0)
        {
            return;
        }
        ScriptFunction target = lookup(name);
        if (target is null)
        {
            unresolved = true;
            return;
        }
        cast(void) run(target, [Value.init, Value.init, Value.init], null, null, null);
    }

    private void send(string event, Value[string] fields)
    {
        foreach (listener; world.listeners.dup)
        {
            if (listener.event != event)
            {
                continue;
            }
            auto payload = new Thing();
            payload.fields = fields.dup;
            Value value;
            value.kind = ValueKind.event;
            value.thing = payload;
            Value callback = listener.callback;
            if (callback.kind == ValueKind.text)
            {
                ScriptFunction target = lookup(callback.text);
                if (target !is null)
                {
                    cast(void) run(target, [value, Value.init], null, null, null);
                }
            }
            else if (callback.kind == ValueKind.function_)
            {
                cast(void) run(callback.target, [value], callback.scope_, callback.thing, null);
            }
        }
    }

    private Value run(ScriptFunction target, Value[] given, Scope outer, Thing self, Node call)
    {
        if (target.body_ is null || depth >= deepest)
        {
            return Value.init;
        }
        const Habits* habits = habitsOf(target);
        // Nobody takes the result, and there is nothing that it could change.
        if (call !is null && call is statement && habits !is null && !habits.leads && !given.canFind!(value =>
            value.kind == ValueKind.thing || value.kind == ValueKind.list || value.kind == ValueKind.event ||
            value.kind == ValueKind.function_) && (self is null || habits.changed.length == 0))
        {
            return Value.init;
        }
        doings += habits is null || habits.leads || habits.changed.length != 0;
        auto frame = new Frame();
        frame.function_ = target;
        frame.call = call;
        frame.file = target.file;
        frame.self = self;
        frame.scope_ = new Scope(outer);
        enter(frame);
        scope (exit) leave();
        foreach (index, name; target.parameters)
        {
            Value value = index < given.length ? given[index] :
                target.defaults[index] !is null ? evaluate(target.defaults[index]) : nothing();
            if (name.startsWith("{"))
            {
                bindPattern(name[1 .. $], value, frame.scope_);
            }
            else if (name.length != 0)
            {
                frame.scope_.set(name, value);
            }
        }
        frame.result = nothing();
        // What a function makes of an event, such as unpacking it, matters to what follows.
        if (habits !is null && !habits.leads && !given.canFind!(value => value.kind == ValueKind.event))
        {
            return runQuietly(target, *habits, given);
        }
        cast(void) execute(target.body_);
        return frame.result;
    }

    /// Runs a function that only computes something. Both sides of its conditions do not matter, so when it
    /// depends on something unknown, its result and what it changes are unknown.
    private Value runQuietly(ScriptFunction target, ref const Habits habits, Value[] given)
    {
        bool outermost = quiet == 0;
        size_t until = quietEnd;
        quietEnd = outermost ? steps + quietSteps : until;
        ++quiet;
        try
        {
            scope (exit) --quiet;
            cast(void) execute(target.body_);
        }
        catch (TooQuiet enough)
        {
            if (!outermost)
            {
                throw enough;
            }
            unclear = true;
        }
        quietEnd = until;
        if (!unclear)
        {
            return frame.result;
        }
        unclear = false;
        foreach (thing; (frame.self is null ? null : [frame.self]) ~ thingsIn(given))
        {
            forget(thing, habits, 0);
        }
        Value result;
        foreach (text; habits.results)
        {
            result.options ~= Value.of(text);
        }
        return result;
    }

    private static Thing[] thingsIn(Value[] values)
    {
        Thing[] things;
        foreach (value; values)
        {
            if (value.kind == ValueKind.thing)
            {
                things ~= value.thing;
            }
        }
        return things;
    }

    private static void forget(Thing thing, ref const Habits habits, int depth)
    {
        foreach (name, ref value; thing.fields)
        {
            if (name in habits.changed)
            {
                value = Value.init;
            }
            else if (value.kind == ValueKind.thing && depth < 4)
            {
                forget(value.thing, habits, depth + 1);
            }
        }
    }

    // --- What functions can do ---

    private struct Habits
    {
        /// True when the function, or one that it calls, can change where the player is or what a later event does.
        bool leads;
        bool[string] changed;
        /// The functions it names.
        bool[string] names;
        /// The texts it returns, when it returns nothing but texts.
        string[] results;
    }

    private Habits[ScriptFunction] habits;

    private const(Habits)* habitsOf(ScriptFunction target)
    {
        if (habits.length == 0)
        {
            learnHabits();
        }
        return target in habits;
    }

    private void learnHabits()
    {
        ScriptFunction[] all;
        foreach (tree; trees)
        {
            foreach (made; tree.functions)
            {
                all ~= made;
            }
            foreach (type; tree.types)
            {
                all ~= type.functions;
            }
        }
        ScriptFunction[][string] named;
        foreach (made; all)
        {
            if (made in habits || made.body_ is null)
            {
                continue;
            }
            Habits own;
            bool[string] local;
            foreach (name; made.parameters)
            {
                local[name] = true;
            }
            bool texts = true;
            collectLocals(made.body_, local);
            learn(made, made.body_, local, own, texts);
            own.results = texts ? own.results : null;
            habits[made] = own;
            named[made.name] ~= made;
        }
        bool more = true;
        while (more)
        {
            more = false;
            foreach (made, ref own; habits)
            {
                if (own.leads)
                {
                    continue;
                }
                foreach (name; own.names.byKey)
                {
                    foreach (other; named.get(name, null))
                    {
                        const known = other in habits;
                        if (known.leads)
                        {
                            own.leads = true;
                            more = true;
                        }
                        foreach (field; known.changed.byKey)
                        {
                            if (field !in own.changed)
                            {
                                own.changed[field] = true;
                                more = true;
                            }
                        }
                    }
                }
            }
        }
    }

    private static void collectLocals(Node node, ref bool[string] local)
    {
        if (node is null)
        {
            return;
        }
        if (node.kind == NodeKind.variables || node.kind == NodeKind.each)
        {
            foreach (name; node.names)
            {
                local[name] = true;
            }
        }
        if (node.target !is null)
        {
            foreach (name; node.target.parameters)
            {
                local[name] = true;
            }
            collectLocals(node.target.body_, local);
        }
        foreach (child; node.children)
        {
            collectLocals(child, local);
        }
    }

    private void learn(ScriptFunction within, Node node, ref bool[string] local, ref Habits own, ref bool texts)
    {
        if (node is null)
        {
            return;
        }
        switch (node.kind)
        {
            case NodeKind.name, NodeKind.member:
                own.leads = own.leads || leadsSomewhere(node.text);
                // A variable can have the name of a function elsewhere.
                if ((node.kind == NodeKind.member || node.text !in local) &&
                    (node.text in functions || isMethod(node.text)))
                {
                    own.names[node.text] = true;
                }
                break;
            case NodeKind.assign, NodeKind.step:
                learnChange(within, node.children[0], local, own);
                break;
            case NodeKind.call:
                if (node.children[0].kind == NodeKind.member)
                {
                    switch (node.children[0].text)
                    {
                        case "push", "pop", "shift", "unshift", "splice":
                            learnChange(within, node.children[0].children[0], local, own);
                            break;
                        default: break;
                    }
                }
                break;
            case NodeKind.return_:
                if (node.children[0] !is null)
                {
                    texts = texts && collectResults(node.children[0], own.results);
                }
                break;
            default: break;
        }
        if (node.target !is null)
        {
            bool inner = true;
            string[] kept = own.results;
            learn(within, node.target.body_, local, own, inner);
            own.results = kept;
        }
        foreach (child; node.children)
        {
            learn(within, child, local, own, texts);
        }
    }

    private bool isMethod(string name)
    {
        if (methods.length == 0)
        {
            foreach (type; types)
            {
                foreach (made; type.functions)
                {
                    methods[made.name] = true;
                }
            }
            methods[null] = true;
        }
        return (name in methods) !is null;
    }

    private bool[string] methods;

    private void learnChange(ScriptFunction within, Node changed, ref bool[string] local, ref Habits own)
    {
        Node root = changed;
        while (root.kind == NodeKind.member || root.kind == NodeKind.index || root.kind == NodeKind.slice)
        {
            if (root.kind == NodeKind.member)
            {
                own.changed[root.text] = true;
            }
            root = root.children[0];
        }
        if (root.kind != NodeKind.name || root.text == "this" || root.text in local)
        {
            return;
        }
        if (auto type = within.owner in types)
        {
            foreach (field; type.fields)
            {
                if (field.names.canFind(root.text))
                {
                    own.changed[root.text] = true;
                    return;
                }
            }
        }
        own.leads = true;
    }

    private static bool collectResults(Node node, ref string[] results)
    {
        switch (node.kind)
        {
            case NodeKind.text:
                results ~= node.text;
                return true;
            case NodeKind.choose:
                return collectResults(node.children[1], results) && collectResults(node.children[2], results);
            case NodeKind.nothing:
                return true;
            default:
                return false;
        }
    }

    private static bool leadsSomewhere(string name)
    {
        switch (name)
        {
            case "session_start_new_game", "session_continue_game", "session_load_game", "session_resume", "session_pause",
                "session_return_to_menu", "session_end", "session_exit", "cutscene_start", "ui_load_interface",
                "ui_interface_set_visible", "ui_set_visible", "ui_modal_open", "ui_modal_close", "event_on":
                return true;
            default:
                return false;
        }
    }

    /// Binds the names of a parameter such as `{ action, owner }`.
    private void bindPattern(string names, Value value, Scope scope_)
    {
        import std.algorithm.iteration : splitter;
        foreach (part; names.splitter(','))
        {
            ptrdiff_t colon = part.indexOf(':');
            string member = colon < 0 ? part : part[0 .. colon];
            string local = colon < 0 ? part : part[colon + 1 .. $];
            ptrdiff_t initial = local.indexOf('=');
            local = initial < 0 ? local : local[0 .. initial];
            if (local.length != 0)
            {
                scope_.set(local, memberOf(value, member));
            }
        }
    }

    private void enter(Frame next)
    {
        next.below = top;
        top = next;
        ++depth;
    }

    private void leave()
    {
        top = top.below;
        --depth;
    }

    private Frame frame()
    {
        return top;
    }

    private bool inD()
    {
        return isD(trees[frame.file].source);
    }

    // --- Statements ---

    private Flow execute(Node node)
    {
        if (node is null)
        {
            return Flow.next;
        }
        spend();
        if (unclear)
        {
            return Flow.return_;
        }
        switch (node.kind)
        {
            case NodeKind.block:
            {
                Scope outer = frame.scope_;
                foreach (child; node.children)
                {
                    if (child !is null && child.kind == NodeKind.variables)
                    {
                        frame.scope_ = new Scope(outer);
                        break;
                    }
                }
                scope (exit) frame.scope_ = outer;
                foreach (child; node.children)
                {
                    Flow flow = execute(child);
                    if (flow != Flow.next)
                    {
                        return flow;
                    }
                }
                return Flow.next;
            }
            case NodeKind.variables:
                foreach (index, name; node.names)
                {
                    frame.scope_.set(name, initial(node, index));
                }
                return Flow.next;
            case NodeKind.if_:
                return execute(truth(node.children[0]) ? node.children[1] : node.children[2]);
            case NodeKind.for_:
            {
                auto inner = new Scope(frame.scope_);
                frame.scope_ = inner;
                scope (exit) frame.scope_ = inner.outer;
                cast(void) execute(node.children[0]);
                return loop(node.children[1], node.children[3], node.children[2], false);
            }
            case NodeKind.while_:
                return loop(node.children[0], node.children[1], null, false);
            case NodeKind.doWhile:
                return loop(node.children[0], node.children[1], null, true);
            case NodeKind.each:
                return each(node);
            case NodeKind.switch_:
                return choose(node);
            case NodeKind.return_:
                frame.result = node.children[0] is null ? nothing() : evaluate(node.children[0]);
                return Flow.return_;
            case NodeKind.break_:
                return Flow.break_;
            case NodeKind.continue_:
                return Flow.continue_;
            default:
                statement = node;
                cast(void) evaluate(node);
                return Flow.next;
        }
    }

    private Value initial(Node node, size_t index)
    {
        if (node.children[index] !is null)
        {
            Value value = evaluate(node.children[index]);
            // `Text!8 label = void` and `char[8] buffer = void` are not text yet.
            return copied(value);
        }
        return inD() ? initialOf(node.types[index]) : nothing();
    }

    private Value copied(Value value)
    {
        if (value.kind == ValueKind.thing && value.thing.copied)
        {
            return Copier().copy(value);
        }
        return value;
    }

    private Flow loop(Node condition, Node body_, Node next, bool first)
    {
        foreach (round; 0 .. 400)
        {
            if (!(first && round == 0) && condition !is null)
            {
                size_t before = decisions.length;
                bool goes = truth(condition);
                // What the source does not say is followed once.
                if (!goes || (decisions.length == before && round != 0 && dependsOnUnknown(condition)))
                {
                    return Flow.next;
                }
            }
            Flow flow = execute(body_);
            if (flow == Flow.break_)
            {
                return Flow.next;
            }
            if (flow == Flow.return_)
            {
                return flow;
            }
            if (next !is null)
            {
                cast(void) evaluate(next);
            }
        }
        return Flow.next;
    }

    private bool dependsOnUnknown(Node condition)
    {
        if (condition in decided)
        {
            return true;
        }
        foreach (child; condition.children)
        {
            if (child !is null && dependsOnUnknown(child))
            {
                return true;
            }
        }
        return false;
    }

    private Flow each(Node node)
    {
        Value over = evaluate(node.children[0]);
        Value[] values;
        bool ranges = node.children[1] !is null;
        if (ranges)
        {
            Value last = evaluate(node.children[1]);
            if (over.kind == ValueKind.number && last.kind == ValueKind.number)
            {
                for (double at = over.number; at < last.number && values.length < 400; ++at)
                {
                    values ~= Value.of(at);
                }
            }
            else
            {
                values = [Value.init];
            }
        }
        else if (over.kind == ValueKind.list)
        {
            values = over.items.values.dup;
            if (node.text == "in")
            {
                foreach (index, ref value; values)
                {
                    value = Value.of(index);
                }
            }
        }
        else if (over.kind == ValueKind.text)
        {
            foreach (character; 0 .. over.text.length)
            {
                Value value = Value.of(over.text[character .. character + 1]);
                value.character = inD();
                values ~= value;
            }
        }
        else if (over.kind == ValueKind.thing && node.text == "in")
        {
            foreach (name; over.thing.fields.byKey)
            {
                values ~= Value.of(name);
            }
        }
        else
        {
            values = over.options.length != 0 ? over.options : [Value.init];
        }
        foreach (index, value; values)
        {
            spend();
            auto inner = new Scope(frame.scope_);
            frame.scope_ = inner;
            scope (exit) frame.scope_ = inner.outer;
            if (node.flag)
            {
                foreach (place, name; node.names)
                {
                    inner.set(name, elementOf(value, Value.of(place)));
                }
            }
            else
            {
                inner.set(node.names[$ - 1], value);
                if (node.names.length > 1)
                {
                    inner.set(node.names[0], over.kind == ValueKind.list || over.kind == ValueKind.text ?
                        Value.of(index) : Value.init);
                }
            }
            size_t before = doings;
            Flow flow = execute(node.children[2]);
            if (flow == Flow.break_)
            {
                return Flow.next;
            }
            if (flow == Flow.return_)
            {
                return flow;
            }
            if (doings == before && onlyCalls(node.children[2]))
            {
                // None of it matters here, so the other rounds do not either.
                return Flow.next;
            }
        }
        return Flow.next;
    }

    /// Whether the body of a loop changes nothing by itself.
    private static bool onlyCalls(const Node body_)
    {
        if (body_ is null || body_.kind == NodeKind.call || body_.kind == NodeKind.variables)
        {
            return true;
        }
        return body_.kind == NodeKind.block && body_.children.all!(child => child is null || onlyCalls(child));
    }

    private Flow choose(Node node)
    {
        Value value = evaluate(node.children[0]);
        size_t from = size_t.max;
        foreach (index, child; node.children[1 .. $])
        {
            if (child.kind != NodeKind.case_ || child.flag || from != size_t.max)
            {
                continue;
            }
            foreach (label; child.children)
            {
                Value same = equal(value, evaluate(label));
                if (same.known ? same.number != 0 : decide(label))
                {
                    from = index + 1;
                    break;
                }
            }
        }
        if (from == size_t.max)
        {
            foreach (index, child; node.children[1 .. $])
            {
                if (child.kind == NodeKind.case_ && child.flag)
                {
                    from = index + 1;
                }
            }
        }
        if (from == size_t.max)
        {
            return Flow.next;
        }
        foreach (child; node.children[from .. $])
        {
            if (child.kind == NodeKind.case_)
            {
                continue;
            }
            Flow flow = execute(child);
            if (flow == Flow.break_)
            {
                return Flow.next;
            }
            if (flow != Flow.next)
            {
                return flow;
            }
        }
        return Flow.next;
    }

    // --- Expressions ---

    private bool truth(Node node)
    {
        if (node.kind == NodeKind.binary)
        {
            if (node.text == "&&")
            {
                return truth(node.children[0]) && truth(node.children[1]);
            }
            if (node.text == "||")
            {
                return truth(node.children[0]) || truth(node.children[1]);
            }
        }
        if (node.kind == NodeKind.unary && node.text == "!")
        {
            return !truth(node.children[0]);
        }
        return truthOf(evaluate(node), node);
    }

    private bool truthOf(Value value, Node site)
    {
        bool outcome = sideOf(value, site);
        // Functions that only compute something do not show in the course.
        if (quiet == 0)
        {
            mark((cast(ulong) cast(size_t) cast(void*) site << 1) + outcome);
        }
        return outcome;
    }

    private void mark(ulong what)
    {
        if (marking && what !in course)
        {
            course[what] = true;
        }
    }

    private bool sideOf(Value value, Node site)
    {
        final switch (value.kind)
        {
            case ValueKind.unknown: return decide(site);
            case ValueKind.nothing: return false;
            case ValueKind.number: return value.number != 0;
            case ValueKind.text: return value.text.length != 0;
            case ValueKind.list, ValueKind.thing, ValueKind.function_, ValueKind.api, ValueKind.engine, ValueKind.screen,
                ValueKind.control, ValueKind.cutscene, ValueKind.event:
                return true;
        }
    }

    private Value evaluate(Node node)
    {
        if (node is null)
        {
            return Value.init;
        }
        spend();
        if (unclear)
        {
            return Value.init;
        }
        switch (node.kind)
        {
            case NodeKind.nothing:
                return nothing();
            case NodeKind.number:
                return Value.of(node.number);
            case NodeKind.text:
            {
                Value value = Value.of(node.text);
                value.character = node.flag;
                return value;
            }
            case NodeKind.name:
                return nameValue(node.text);
            case NodeKind.list:
            {
                Value[] values;
                foreach (child; node.children)
                {
                    if (child.kind == NodeKind.unary && child.text == "...")
                    {
                        Value spread = evaluate(child.children[0]);
                        if (spread.kind == ValueKind.list)
                        {
                            values ~= spread.items.values;
                        }
                        continue;
                    }
                    values ~= evaluate(child);
                }
                return Value.listOf(values);
            }
            case NodeKind.record:
            {
                auto thing = new Thing();
                foreach (index, name; node.names)
                {
                    Value value = evaluate(node.children[index]);
                    if (name == "...")
                    {
                        if (value.kind == ValueKind.thing)
                        {
                            foreach (key, inner; value.thing.fields)
                            {
                                thing.fields[key] = inner;
                            }
                        }
                        continue;
                    }
                    if (value.kind == ValueKind.function_ && value.thing is null)
                    {
                        value.thing = thing;
                    }
                    thing.fields[name] = value;
                }
                return Value.of(thing);
            }
            case NodeKind.function_:
                return functionValue(node.target, frame.scope_, frame.self);
            case NodeKind.unary:
                return unary(node);
            case NodeKind.binary:
                return binary(node);
            case NodeKind.choose:
                return evaluate(truth(node.children[0]) ? node.children[1] : node.children[2]);
            case NodeKind.assign:
                return assign(node);
            case NodeKind.step:
            {
                Value before = evaluate(node.children[0]);
                Value after = before.kind == ValueKind.number ? Value.of(before.number + (node.text == "++" ? 1 : -1)) :
                    Value.init;
                store(node.children[0], after);
                return node.flag ? before : after;
            }
            case NodeKind.call:
                return call(node);
            case NodeKind.member:
                return member(node);
            case NodeKind.index:
            {
                Value from = evaluate(node.children[0]);
                lengths ~= from;
                scope (exit) lengths = lengths[0 .. $ - 1];
                return elementOf(from, evaluate(node.children[1]));
            }
            case NodeKind.slice:
                return sliceOf(node);
            default:
                foreach (child; node.children)
                {
                    cast(void) evaluate(child);
                }
                return Value.init;
        }
    }

    private Value nameValue(string name)
    {
        for (Scope scope_ = frame.scope_; scope_ !is null; scope_ = scope_.outer)
        {
            if (Value* value = scope_.find(name))
            {
                return *value;
            }
        }
        if (name == "this" || name == "super")
        {
            return frame.self is null ? Value.init : Value.of(frame.self);
        }
        if (name == "$" && lengths.length != 0)
        {
            return lengthOf(lengths[$ - 1]);
        }
        if (inD() && frame.self !is null)
        {
            if (auto value = name in frame.self.fields)
            {
                return *value;
            }
            // A D method without parameters is called by its name alone.
            if (ScriptFunction method = methodOf(frame.self, name, null))
            {
                return run(method, null, null, frame.self, null);
            }
        }
        bool found;
        Value value = globalValue(name, found);
        if (found)
        {
            return value;
        }
        if (name == "bluelava")
        {
            return Value.named(ValueKind.api, name);
        }
        if (findScriptApiFunction(name) !is null)
        {
            return Value.named(ValueKind.engine, name);
        }
        if (auto known = name in functions)
        {
            if (inD() && (*known)[0].parameters.length == 0 && (*known)[0].owner.length == 0)
            {
                return run((*known)[0], null, null, null, null);
            }
            if ((*known)[0].owner.length == 0)
            {
                return functionValue((*known)[0], null, null);
            }
        }
        return name == "NaN" || name == "Infinity" ? Value.of(0) : Value.init;
    }

    /// The constant or variable `name` of the file, or of the only other file that has one.
    private Value globalValue(string name, out bool found)
    {
        size_t own = frame.file;
        foreach (step; 0 .. trees.length + 1)
        {
            size_t file = step == 0 ? own : step - 1;
            if (step != 0 && file == own)
            {
                continue;
            }
            if (auto value = name in world.globals[file])
            {
                found = true;
                return *value;
            }
            if (auto constant = name in constants[file])
            {
                found = true;
                // Until it is known, so that a constant that names itself ends.
                world.globals[file][name] = Value.init;
                auto outer = new Frame();
                outer.file = file;
                outer.scope_ = new Scope(null);
                enter(outer);
                scope (exit) leave();
                Value value = initial(constant.node, constant.index);
                world.globals[file][name] = value;
                return value;
            }
        }
        return Value.init;
    }

    private Value unary(Node node)
    {
        if (node.text == "!")
        {
            return Value.of(!truth(node.children[0]));
        }
        Value value = evaluate(node.children[0]);
        if (node.text == "&" || node.text == "*" || node.text == "...")
        {
            return value;
        }
        if (value.kind != ValueKind.number)
        {
            return node.text == "+" && value.handle ? value : Value.init;
        }
        return Value.of(node.text == "-" ? -value.number : node.text == "~" ? cast(double) ~cast(long) value.number :
            value.number);
    }

    private Value binary(Node node)
    {
        string operator = node.text;
        if (operator == "&&" || operator == "||" || operator == "??")
        {
            Value left = evaluate(node.children[0]);
            bool first = operator == "??" ? left.kind != ValueKind.nothing && left.known : truthOf(left, node.children[0]);
            bool right = operator == "&&" ? first : !first;
            if (!right)
            {
                return left.known ? left : operator == "&&" ? Value.of(0) : left;
            }
            return evaluate(node.children[1]);
        }
        Value left = evaluate(node.children[0]);
        Value right = evaluate(node.children[1]);
        switch (operator)
        {
            case "==", "===": return equal(left, right);
            case "!=", "!==":
            {
                Value same = equal(left, right);
                return same.known ? Value.of(same.number == 0) : same;
            }
            default:
                return combine(operator, left, right);
        }
    }

    private Value combine(string operator, Value left, Value right)
    {
        bool joins = operator == "~" || (operator == "+" && !inD());
        if (joins)
        {
            if (left.options.length != 0 || right.options.length != 0)
            {
                Value value;
                foreach (one; left.options.length != 0 ? left.options : [left])
                {
                    foreach (other; right.options.length != 0 ? right.options : [right])
                    {
                        value.options ~= combine(operator, one, other);
                    }
                }
                return value;
            }
            if (left.kind == ValueKind.list)
            {
                return Value.listOf(left.items.values ~ (right.kind == ValueKind.list ? right.items.values : [right]),
                    left.items.type);
            }
            bool text = left.kind == ValueKind.text || right.kind == ValueKind.text;
            if (text && writable(left) && writable(right))
            {
                return Value.of(written(left) ~ written(right));
            }
        }
        if (left.kind != ValueKind.number || right.kind != ValueKind.number)
        {
            return Value.init;
        }
        double a = left.number;
        double b = right.number;
        switch (operator)
        {
            case "+": return Value.of(a + b);
            case "-": return Value.of(a - b);
            case "*": return Value.of(a * b);
            case "/": return b == 0 ? Value.init : Value.of(inD() && a == floor(a) && b == floor(b) ? trunc(a / b) : a / b);
            case "%": return b == 0 ? Value.init : Value.of(a - b * trunc(a / b));
            case "<": return Value.of(a < b);
            case ">": return Value.of(a > b);
            case "<=": return Value.of(a <= b);
            case ">=": return Value.of(a >= b);
            case "&": return Value.of(cast(double) (whole(a) & whole(b)));
            case "|": return Value.of(cast(double) (whole(a) | whole(b)));
            case "^": return Value.of(cast(double) (whole(a) ^ whole(b)));
            case "<<": return b >= 0 && b < 63 ? Value.of(cast(double) (whole(a) << whole(b))) : Value.init;
            case ">>", ">>>": return b >= 0 && b < 63 ? Value.of(cast(double) (whole(a) >> whole(b))) : Value.init;
            default: return Value.init;
        }
    }

    private static long whole(double number)
    {
        return number > -9e18 && number < 9e18 ? cast(long) number : 0;
    }

    private static bool writable(const Value value)
    {
        return value.kind == ValueKind.text || value.kind == ValueKind.number;
    }

    private static string written(const Value value)
    {
        return value.kind == ValueKind.text ? value.text :
            value.number == floor(value.number) ? whole(value.number).to!string : value.number.to!string;
    }

    /// 1, 0, or unknown.
    private Value equal(const Value left, const Value right)
    {
        if (left.kind == ValueKind.text && right.kind == ValueKind.text && (left.text == "pressed" ||
            right.text == "pressed"))
        {
            asksPressed = true;
        }
        if (!left.known || !right.known)
        {
            return left.expected || right.expected ? Value.of(1) : Value.init;
        }
        if (left.kind == right.kind)
        {
            final switch (left.kind)
            {
                case ValueKind.number: return Value.of(left.number == right.number);
                case ValueKind.text, ValueKind.engine, ValueKind.cutscene: return Value.of(left.text == right.text);
                case ValueKind.screen: return Value.of(left.text == right.text);
                case ValueKind.control: return Value.of(left.text == right.text && left.screen == right.screen);
                case ValueKind.nothing, ValueKind.api: return Value.of(1);
                case ValueKind.list: return left.items is right.items ? Value.of(1) : Value.init;
                case ValueKind.thing, ValueKind.event: return left.thing is right.thing ? Value.of(1) : Value.init;
                case ValueKind.function_: return Value.of(left.target is right.target);
                case ValueKind.unknown: return Value.init;
            }
        }
        // A handle is a number other than 0.
        const number = left.kind == ValueKind.number ? left : right;
        const other = left.kind == ValueKind.number ? right : left;
        if (number.kind == ValueKind.number && other.handle)
        {
            return number.number == 0 ? Value.of(0) : Value.init;
        }
        if (number.kind == ValueKind.number && other.kind == ValueKind.text && other.character)
        {
            return Value.of(other.text.length == 1 && other.text[0] == number.number);
        }
        return Value.of(0);
    }

    private Value assign(Node node)
    {
        string operator = node.text;
        Value value;
        if (operator == "=")
        {
            value = copied(evaluate(node.children[1]));
        }
        else
        {
            Value before = evaluate(node.children[0]);
            if (operator == "&&=" || operator == "||=" || operator == "??=")
            {
                bool first = operator == "??=" ? before.kind != ValueKind.nothing : truthOf(before, node);
                if (operator == "&&=" ? !first : first)
                {
                    return before;
                }
                value = evaluate(node.children[1]);
            }
            else
            {
                Value given = evaluate(node.children[1]);
                if (operator == "~=" && before.kind == ValueKind.list)
                {
                    append(before.items, given);
                    return before;
                }
                value = combine(operator[0 .. $ - 1], before, given);
            }
        }
        store(node.children[0], value);
        return value;
    }

    private void append(Items items, Value value)
    {
        touched = true;
        if (items.values.length < 4096)
        {
            items.values ~= value;
        }
    }

    private void store(Node target, Value value)
    {
        switch (target.kind)
        {
            case NodeKind.name:
                for (Scope scope_ = frame.scope_; scope_ !is null; scope_ = scope_.outer)
                {
                    if (Value* known = scope_.find(target.text))
                    {
                        *known = value;
                        return;
                    }
                }
                touched = true;
                if (inD() && frame.self !is null && target.text in frame.self.fields)
                {
                    frame.self.fields[target.text] = value;
                    return;
                }
                foreach (file; 0 .. trees.length)
                {
                    if (file != frame.file && target.text !in world.globals[frame.file] &&
                        target.text !in constants[frame.file] &&
                        (target.text in world.globals[file] || target.text in constants[file]))
                    {
                        world.globals[file][target.text] = value;
                        return;
                    }
                }
                world.globals[frame.file][target.text] = value;
                return;
            case NodeKind.member:
            {
                touched = true;
                Value owner = evaluate(target.children[0]);
                if (owner.kind == ValueKind.thing)
                {
                    owner.thing.fields[target.text] = value;
                }
                else if (owner.kind == ValueKind.list && target.text == "length" && value.kind == ValueKind.number &&
                    value.number >= 0 && value.number <= owner.items.values.length)
                {
                    owner.items.values.length = cast(size_t) value.number;
                }
                return;
            }
            case NodeKind.index:
            {
                touched = true;
                Value owner = evaluate(target.children[0]);
                lengths ~= owner;
                scope (exit) lengths = lengths[0 .. $ - 1];
                Value at = evaluate(target.children[1]);
                if (owner.kind == ValueKind.thing && at.kind == ValueKind.text)
                {
                    owner.thing.fields[at.text] = value;
                }
                else if (owner.kind == ValueKind.list && at.kind == ValueKind.number && at.number >= 0 && at.number < 4096)
                {
                    size_t place = cast(size_t) at.number;
                    while (owner.items.values.length <= place)
                    {
                        owner.items.values ~= initialOf(owner.items.type);
                    }
                    owner.items.values[place] = value;
                }
                return;
            }
            default:
                return;
        }
    }

    private Value lengthOf(const Value value)
    {
        return value.kind == ValueKind.text ? Value.of(value.text.length) :
            value.kind == ValueKind.list && value.items.type.length == 0 ? Value.of(value.items.values.length) : Value.init;
    }

    private Value elementOf(Value from, Value at)
    {
        if (from.kind == ValueKind.event)
        {
            if (at.kind == ValueKind.text)
            {
                return memberOf(from, at.text);
            }
            Value value;
            value.expected = true;
            return value;
        }
        if (from.kind == ValueKind.api)
        {
            return at.kind == ValueKind.text ? memberOf(from, at.text) : Value.init;
        }
        if (from.kind == ValueKind.thing)
        {
            if (at.kind == ValueKind.text)
            {
                return memberOf(from, at.text);
            }
            Value value;
            foreach (field; from.thing.fields)
            {
                value.options ~= field;
            }
            return value;
        }
        if (from.kind == ValueKind.text && at.kind == ValueKind.number && at.number >= 0 && at.number < from.text.length)
        {
            size_t place = cast(size_t) at.number;
            Value value = Value.of(from.text[place .. place + 1]);
            value.character = true;
            return value;
        }
        if (from.kind != ValueKind.list)
        {
            // One of several rows of a table.
            Value any;
            foreach (option; from.options.length <= 16 ? from.options : null)
            {
                Value item = elementOf(option, at);
                any.options ~= item.options.length != 0 ? item.options : [item];
            }
            return any;
        }
        if (at.kind == ValueKind.number)
        {
            size_t place = at.number >= 0 && at.number < 1e9 ? cast(size_t) at.number : size_t.max;
            return place < from.items.values.length ? from.items.values[place] :
                from.items.type.length != 0 && place != size_t.max ? initialOf(from.items.type) :
                inD() ? Value.init : nothing();
        }
        Value value;
        if (from.items.values.length <= 64)
        {
            foreach (item; from.items.values)
            {
                value.options ~= item.options.length != 0 ? item.options : [item];
            }
        }
        return value;
    }

    private Value sliceOf(Node node)
    {
        Value from = evaluate(node.children[0]);
        if (node.children[1] is null)
        {
            return from;
        }
        lengths ~= from;
        scope (exit) lengths = lengths[0 .. $ - 1];
        Value first = evaluate(node.children[1]);
        Value last = evaluate(node.children[2]);
        if (from.kind == ValueKind.event)
        {
            return from;
        }
        // `buffer[0 .. session_state(buffer.ptr, buffer.length)]` holds what the call wrote there.
        if (last.kind == ValueKind.text || last.options.length != 0)
        {
            return last;
        }
        if (first.kind == ValueKind.number && last.kind == ValueKind.number && first.number >= 0 && first.number <= last.number)
        {
            if (from.kind == ValueKind.text && last.number <= from.text.length)
            {
                return Value.of(from.text[cast(size_t) first.number .. cast(size_t) last.number]);
            }
            if (from.kind == ValueKind.list && last.number <= from.items.values.length)
            {
                return Value.listOf(from.items.values[cast(size_t) first.number .. cast(size_t) last.number].dup);
            }
            if (from.kind == ValueKind.list && from.items.type.length != 0 && last.number == first.number)
            {
                return Value.listOf(null);
            }
        }
        return Value.init;
    }

    private Value member(Node node)
    {
        Node owner = node.children[0];
        if (owner.kind == NodeKind.name && !isShadowed(owner.text))
        {
            if (auto tree = owner.text in enums)
            {
                return enumValue(*tree, owner.text, node.text);
            }
            if (auto type = owner.text in types)
            {
                foreach (field; type.fields)
                {
                    foreach (index, name; field.names)
                    {
                        if (name == node.text)
                        {
                            auto outer = new Frame();
                            outer.file = type.file;
                            outer.scope_ = new Scope(null);
                            enter(outer);
                            scope (exit) leave();
                            return initial(field, index);
                        }
                    }
                }
                if (node.text == "init")
                {
                    return initialOf(owner.text);
                }
                return Value.init;
            }
        }
        Value value = evaluate(owner);
        if (inD() && value.kind == ValueKind.thing && node.text !in value.thing.fields)
        {
            if (ScriptFunction method = methodOf(value.thing, node.text, null))
            {
                return run(method, null, null, value.thing, node);
            }
        }
        return memberOf(value, node.text);
    }

    private bool isShadowed(string name)
    {
        for (Scope scope_ = frame.scope_; scope_ !is null; scope_ = scope_.outer)
        {
            if (scope_.find(name) !is null)
            {
                return true;
            }
        }
        return false;
    }

    private Value enumValue(ScriptTree tree, string type, string name)
    {
        string[] names = tree.enumNames[type];
        Node[] values = tree.enumValues[type];
        Value value = Value.of(-1);
        Value least;
        Value most;
        foreach (index, member; names)
        {
            value = values[index] !is null ? evaluate(values[index]) :
                value.kind == ValueKind.number ? Value.of(value.number + 1) : Value.init;
            if (member == name)
            {
                return value;
            }
            if (value.kind == ValueKind.number)
            {
                least = least.known && least.number <= value.number ? least : value;
                most = most.known && most.number >= value.number ? most : value;
            }
        }
        return name == "min" || name == "init" ? least : name == "max" ? most : Value.init;
    }

    private Value memberOf(Value value, string name)
    {
        switch (value.kind)
        {
            case ValueKind.thing:
                if (auto field = name in value.thing.fields)
                {
                    return *field;
                }
                if (ScriptFunction method = methodOf(value.thing, name, null))
                {
                    return functionValue(method, null, value.thing);
                }
                return Value.init;
            case ValueKind.event:
                // A compiled script gets the event as bytes, which are as many as it wants.
                return name in value.thing.fields ? value.thing.fields[name] : name == "length" ? Value.of(65_536) :
                    name == "ptr" ? value : Value.init;
            case ValueKind.api:
                return findScriptApiFunction(name) !is null ? Value.named(ValueKind.engine, name) : Value.init;
            case ValueKind.list, ValueKind.text:
                if (name == "length")
                {
                    return lengthOf(value);
                }
                return name == "ptr" || name == "dup" || name == "idup" ? value : Value.init;
            case ValueKind.unknown:
                // `globalThis.bluelava`, and an object that holds a copy of the module's functions.
                return name == "bluelava" ? Value.named(ValueKind.api, name) :
                    name == "ptr" ? value : Value.init;
            default:
                return Value.init;
        }
    }

    // --- Types ---

    private Value initialOf(string type)
    {
        string name = type.strip;
        while (true)
        {
            bool stripped;
            foreach (word; ["const ", "immutable ", "static ", "scope ", "shared ", "ref ", "in ", "out ", "__gshared "])
            {
                if (name.startsWith(word))
                {
                    name = name[word.length .. $];
                    stripped = true;
                }
            }
            if (!stripped)
            {
                break;
            }
        }
        if (name.length == 0)
        {
            return Value.init;
        }
        if (name.endsWith("*"))
        {
            return nothing();
        }
        if (name.endsWith("]"))
        {
            size_t open = name.length - 1;
            for (size_t depth; open != 0; --open)
            {
                depth += name[open] == ']';
                depth -= name[open] == '[';
                if (depth == 0)
                {
                    break;
                }
            }
            string element = name[0 .. open];
            if (element.canFind("char"))
            {
                return open + 2 == name.length ? Value.of("") : Value.init;
            }
            return Value.listOf(null, open + 2 == name.length ? null : element);
        }
        ptrdiff_t template_ = name.indexOf('!');
        string own = template_ < 0 ? name : name[0 .. template_];
        ptrdiff_t dot = own.indexOf('.');
        own = dot < 0 ? own : own[dot + 1 .. $];
        switch (own)
        {
            case "string": return Value.of("");
            case "bool", "byte", "ubyte", "short", "ushort", "int", "uint", "long", "ulong", "size_t", "ptrdiff_t", "float",
                "double", "real", "char":
                return Value.of(0);
            default: break;
        }
        if (auto tree = own in enums)
        {
            return enumValue(*tree, own, "min");
        }
        if (auto made = own in types)
        {
            return isD(trees[made.file].source) ? Value.of(make(*made)) : Value.init;
        }
        return Value.init;
    }

    private Thing make(ScriptType type)
    {
        auto thing = new Thing();
        thing.type = type;
        thing.copied = isD(trees[type.file].source);
        if (depth >= deepest)
        {
            return thing;
        }
        auto outer = new Frame();
        outer.file = type.file;
        outer.scope_ = new Scope(null);
        outer.self = thing;
        enter(outer);
        scope (exit) leave();
        if (auto base = type.base in types)
        {
            if (*base !is type)
            {
                foreach (name, value; make(*base).fields)
                {
                    thing.fields[name] = value;
                }
            }
        }
        foreach (field; type.fields)
        {
            foreach (index, name; field.names)
            {
                thing.fields[name] = initial(field, index);
            }
        }
        return thing;
    }

    private ScriptFunction methodOf(const Thing thing, string name, const Value[] given)
    {
        ScriptType type = cast() thing.type;
        foreach (_; 0 .. 8)
        {
            if (type is null)
            {
                return null;
            }
            if (ScriptFunction method = bestOf(type.functions, name, given, type.file))
            {
                return method;
            }
            auto base = type.base in types;
            type = base is null ? null : *base;
        }
        return null;
    }

    /// The function of `candidates` that fits the arguments best.
    private static ScriptFunction bestOf(ScriptFunction[] candidates, string name, const Value[] given, size_t file)
    {
        ScriptFunction best;
        int most = int.min;
        foreach (candidate; candidates)
        {
            if (candidate.name != name || candidate.body_ is null)
            {
                continue;
            }
            int fit = candidate.file == file ? 4 : 0;
            fit -= candidate.parameters.length == given.length ? 0 : 20;
            foreach (index, type; candidate.types)
            {
                if (type.length == 0 || index >= given.length)
                {
                    continue;
                }
                bool text = type.canFind("string") || type.canFind("char)[") || type.canFind("char[");
                bool character = type == "char";
                if (given[index].kind == ValueKind.text)
                {
                    fit += given[index].character ? (character ? 3 : text ? -1 : -3) : text ? 3 : -3;
                }
                else if (given[index].known)
                {
                    fit += text || character ? -3 : 1;
                }
            }
            if (fit > most)
            {
                most = fit;
                best = candidate;
            }
        }
        return best;
    }

    // --- Calls ---

    /// Evaluates the arguments. D passes a text to the engine as its pointer and its length, which count as one.
    private Value[] arguments(Node node)
    {
        Value[] given;
        given.reserve(node.children.length - 1);
        foreach (index, argument; node.children[1 .. $])
        {
            if (index != 0 && argument.kind == NodeKind.member && argument.text == "length")
            {
                Node before = node.children[index];
                if (before.kind == NodeKind.member && before.text == "ptr")
                {
                    continue;
                }
            }
            if (argument.kind == NodeKind.unary && argument.text == "...")
            {
                Value spread = evaluate(argument.children[0]);
                if (spread.kind == ValueKind.list)
                {
                    given ~= spread.items.values;
                }
                continue;
            }
            given ~= evaluate(argument);
        }
        return given;
    }

    private Value call(Node node)
    {
        Node callee = node.children[0];
        if (callee.kind == NodeKind.member)
        {
            return callMember(node, callee);
        }
        Value[] given = arguments(node);
        if (callee.kind != NodeKind.name)
        {
            return callValue(node, evaluate(callee), given);
        }
        string name = callee.text;
        for (Scope scope_ = frame.scope_; scope_ !is null; scope_ = scope_.outer)
        {
            if (Value* value = scope_.find(name))
            {
                return callValue(node, *value, given);
            }
        }
        if (frame.self !is null && inD())
        {
            if (ScriptFunction method = methodOf(frame.self, name, given))
            {
                return run(method, given, null, frame.self, node);
            }
        }
        if (auto value = name in world.globals[frame.file])
        {
            if (value.kind == ValueKind.function_ || value.kind == ValueKind.engine)
            {
                return callValue(node, *value, given);
            }
        }
        ptrdiff_t template_ = name.indexOf('!');
        if (auto type = (template_ < 0 ? name : name[0 .. template_]) in types)
        {
            return construct(node, *type, given);
        }
        if (auto known = name in functions)
        {
            ScriptFunction target = bestOf(*known, name, given, frame.file);
            if (target !is null && target.owner.length == 0)
            {
                return run(target, given, null, null, node);
            }
        }
        if (findScriptApiFunction(name) !is null)
        {
            return engine(node, name, given);
        }
        return callBuiltin(name, given);
    }

    private Value construct(Node node, ScriptType type, Value[] given)
    {
        Thing thing = make(type);
        ScriptFunction constructor = methodOf(thing, "this", given);
        if (constructor !is null)
        {
            cast(void) run(constructor, given, null, thing, node);
            return Value.of(thing);
        }
        size_t next;
        foreach (field; type.fields)
        {
            foreach (name; field.names)
            {
                // A constant of the struct is no part of its constructor.
                if (next < given.length && !(field.children[0] !is null && field.types[0].length == 0))
                {
                    thing.fields[name] = given[next++];
                }
            }
        }
        return Value.of(thing);
    }

    private Value callValue(Node node, Value callee, Value[] given)
    {
        if (callee.kind == ValueKind.function_)
        {
            return run(callee.target, given, callee.scope_, callee.thing, node);
        }
        if (callee.kind == ValueKind.engine)
        {
            return engine(node, callee.text, given);
        }
        return callUnknown(node, given);
    }

    /// An unknown function may call the functions it is given, such as the one for `setTimeout`.
    private Value callUnknown(Node node, Value[] given)
    {
        foreach (argument; given)
        {
            if (argument.kind == ValueKind.function_)
            {
                cast(void) run(argument.target, [Value.init, Value.init], argument.scope_, argument.thing, node);
            }
        }
        return Value.init;
    }

    private static Value callBuiltin(string name, Value[] given)
    {
        if (given.length == 0)
        {
            return Value.init;
        }
        switch (name)
        {
            case "Number", "BigInt", "parseInt", "parseFloat":
                return given[0].kind == ValueKind.number || given[0].handle ? given[0] : Value.init;
            case "String":
                return writable(given[0]) ? Value.of(written(given[0])) : given[0].options.length != 0 ? given[0] : Value.init;
            case "Boolean":
                return given[0].kind == ValueKind.number ? Value.of(given[0].number != 0) :
                    given[0].kind == ValueKind.text ? Value.of(given[0].text.length != 0) :
                    given[0].handle ? Value.of(1) : given[0].kind == ValueKind.nothing ? Value.of(0) : Value.init;
            default:
                return Value.init;
        }
    }

    private Value callMember(Node node, Node callee)
    {
        string name = callee.text;
        Node ownerNode = callee.children[0];
        if (ownerNode.kind == NodeKind.name && !isShadowed(ownerNode.text))
        {
            if (auto type = ownerNode.text in types)
            {
                if (ScriptFunction method = bestOf(type.functions, name, arguments(node), type.file))
                {
                    return run(method, arguments(node), null, null, node);
                }
            }
        }
        Value owner = evaluate(ownerNode);
        Value[] given = arguments(node);
        if (owner.kind == ValueKind.api)
        {
            return findScriptApiFunction(name) is null ? Value.init : engine(node, name, given);
        }
        if (Value* payload = eventOf(owner))
        {
            if (given.length >= 1 && given[0].kind == ValueKind.text)
            {
                return payload.thing.fields.get(given[0].text, Value.init);
            }
        }
        if (owner.kind == ValueKind.thing)
        {
            if (auto field = name in owner.thing.fields)
            {
                Value value = *field;
                return callValue(node, value, given);
            }
            if (ScriptFunction method = methodOf(owner.thing, name, given))
            {
                return run(method, given, null, owner.thing, node);
            }
        }
        if (owner.kind == ValueKind.list)
        {
            bool handled;
            Value value = callList(node, owner, name, given, handled);
            if (handled)
            {
                return value;
            }
        }
        if (owner.kind == ValueKind.text)
        {
            switch (name)
            {
                case "trim", "strip": return Value.of(owner.text.strip);
                case "toLowerCase", "toLower": return Value.of(owner.text.toLower);
                case "toString", "valueOf": return owner;
                case "includes", "canFind", "startsWith", "endsWith":
                    if (given.length != 0 && given[0].kind == ValueKind.text)
                    {
                        return Value.of(name == "startsWith" ? owner.text.startsWith(given[0].text) :
                            name == "endsWith" ? owner.text.endsWith(given[0].text) : owner.text.canFind(given[0].text));
                    }
                    break;
                default: break;
            }
        }
        // `value.function(other)` is `function(value, other)` in D.
        if (inD())
        {
            if (auto known = name in functions)
            {
                ScriptFunction target = bestOf(*known, name, owner ~ given, frame.file);
                if (target !is null && target.owner.length == 0)
                {
                    return run(target, owner ~ given, null, null, node);
                }
            }
        }
        return callUnknown(node, given);
    }

    /// The event that `value` is or wraps.
    private static Value* eventOf(ref Value value)
    {
        if (value.kind == ValueKind.event)
        {
            return &value;
        }
        if (value.kind == ValueKind.thing)
        {
            foreach (ref field; value.thing.fields)
            {
                if (field.kind == ValueKind.event)
                {
                    return &field;
                }
            }
        }
        return null;
    }

    private Value callList(Node node, Value owner, string name, Value[] given, out bool handled)
    {
        ++doings;
        handled = true;
        Value[] values = owner.items.values;
        Value each(Value item, size_t index)
        {
            return given.length != 0 && given[0].kind == ValueKind.function_ ?
                run(given[0].target, [item, Value.of(index)], given[0].scope_, given[0].thing, node) : Value.init;
        }
        switch (name)
        {
            case "push":
                foreach (value; given)
                {
                    append(owner.items, value);
                }
                return Value.of(owner.items.values.length);
            case "pop", "shift":
            {
                if (values.length == 0)
                {
                    return nothing();
                }
                touched = true;
                Value taken = name == "pop" ? values[$ - 1] : values[0];
                owner.items.values = (name == "pop" ? values[0 .. $ - 1] : values[1 .. $]).dup;
                return taken;
            }
            case "splice":
            {
                if (given.length == 0 || given[0].kind != ValueKind.number || given[0].number < 0)
                {
                    return Value.init;
                }
                size_t from = given[0].number < values.length ? cast(size_t) given[0].number : values.length;
                size_t count = values.length - from;
                if (given.length > 1 && given[1].kind == ValueKind.number && given[1].number < count)
                {
                    count = given[1].number < 0 ? 0 : cast(size_t) given[1].number;
                }
                touched = true;
                owner.items.values = values[0 .. from].dup ~ (given.length > 2 ? given[2 .. $] : null) ~
                    values[from + count .. $];
                return Value.listOf(values[from .. from + count].dup);
            }
            case "slice":
                return given.length == 0 ? Value.listOf(values.dup) : Value.init;
            case "concat":
            {
                Value[] joined = values.dup;
                foreach (value; given)
                {
                    joined ~= value.kind == ValueKind.list ? value.items.values : [value];
                }
                return Value.listOf(joined);
            }
            case "includes", "indexOf", "canFind":
                foreach (index, value; values)
                {
                    if (given.length == 0)
                    {
                        return Value.init;
                    }
                    Value same = equal(value, given[0]);
                    if (!same.known)
                    {
                        return Value.init;
                    }
                    if (same.number != 0)
                    {
                        return Value.of(name == "indexOf" ? index : 1);
                    }
                }
                return Value.of(name == "indexOf" ? -1 : 0);
            case "forEach", "map", "filter", "find", "some", "every", "findIndex":
            {
                Value[] results;
                foreach (index, value; values.dup)
                {
                    spend();
                    Value result = each(value, index);
                    if (name == "map")
                    {
                        results ~= result;
                        continue;
                    }
                    if (name == "forEach")
                    {
                        continue;
                    }
                    if (!result.known && name != "filter")
                    {
                        return Value.init;
                    }
                    bool yes = truthOf(result, node);
                    if (name == "filter" && yes)
                    {
                        results ~= value;
                    }
                    else if (yes && name != "every" && name != "filter")
                    {
                        return name == "find" ? value : Value.of(name == "findIndex" ? index : 1);
                    }
                    else if (!yes && name == "every")
                    {
                        return Value.of(0);
                    }
                }
                return name == "map" || name == "filter" ? Value.listOf(results) : name == "every" ? Value.of(1) :
                    name == "find" || name == "forEach" ? nothing() : Value.of(name == "findIndex" ? -1 : 0);
            }
            default:
                handled = false;
                return Value.init;
        }
    }

    // --- The engine ---

    /// What a value can be, one by one.
    private static Value[] possible(Value value)
    {
        Value[] all;
        if (value.known)
        {
            return [value];
        }
        foreach (option; value.options)
        {
            foreach (one; possible(option))
            {
                all ~= one;
            }
        }
        return all;
    }

    private string screenCalled(string name) const
    {
        foreach (prefix; ["content://@ui:", "game://@ui:", "@ui:"])
        {
            if (name.startsWith(prefix))
            {
                name = name[prefix.length .. $];
            }
        }
        foreach (ref screen; screens)
        {
            if (screen.identifier == name || screen.instances.canFind(name))
            {
                return screen.identifier;
            }
        }
        return null;
    }

    private Value engine(Node node, string name, Value[] given)
    {
        ++doings;
        Value argument(size_t index)
        {
            return index < given.length ? given[index] : Value.init;
        }
        void go(FlowPlaceKind kind, string screen, string identifier)
        {
            Effect effect;
            effect.to = FlowPlace(kind, screen, identifier);
            effect.later = changed;
            effect.state = world.state;
            effect.sites = [node];
            for (Frame outer = top; outer !is null; outer = outer.below)
            {
                effect.functions ~= outer.function_;
                if (outer.call !is null)
                {
                    effect.sites ~= outer.call;
                }
            }
            effects ~= effect;
        }
        void enterState(string state)
        {
            go(FlowPlaceKind.session, null, state);
            world.state = state;
        }
        switch (name)
        {
            case "session_state": return Value.of(world.state);
            case "session_start_new_game", "session_continue_game", "session_load_game", "session_resume":
                enterState(sessionActive);
                return Value.of(1);
            case "session_pause":
                enterState(sessionPaused);
                return Value.of(1);
            case "session_return_to_menu", "session_end":
                enterState(sessionMenu);
                return Value.of(1);
            case "session_exit":
                enterState(sessionExit);
                return Value.of(1);
            case "cutscene_start":
            {
                Value resource = argument(0);
                foreach (one; possible(resource))
                {
                    if (one.kind == ValueKind.text)
                    {
                        go(FlowPlaceKind.cutscene, null, one.text);
                    }
                }
                if (possible(resource).length == 0)
                {
                    unresolved = true;
                }
                return Value.named(ValueKind.cutscene, resource.text);
            }
            case "cutscene_state":
                // Follow what comes after the cutscene.
                return Value.of(3);
            case "ui_find_interface":
            {
                Value value;
                foreach (one; possible(argument(0)))
                {
                    string screen = one.kind == ValueKind.text ? screenCalled(one.text) : null;
                    if (screen.length != 0)
                    {
                        value.options ~= Value.named(ValueKind.screen, screen);
                    }
                }
                return value.options.length == 1 ? value.options[0] : value;
            }
            case "ui_load_interface":
            {
                Value made;
                foreach (one; possible(argument(0)))
                {
                    string screen = one.kind == ValueKind.text ? screenCalled(one.text) : null;
                    if (screen.length != 0)
                    {
                        go(FlowPlaceKind.screen, null, screen);
                        world.visible[screen] = true;
                        made = Value.named(ValueKind.screen, screen);
                    }
                }
                unresolved = unresolved || !made.known;
                return made;
            }
            case "ui_interface_find":
                return controlValue(argument(0), argument(1));
            case "ui_find":
                return controlValue(Value.init, argument(0));
            case "ui_interface_set_visible", "ui_set_visible":
            {
                Value shown = argument(1);
                if (!shown.known)
                {
                    return Value.init;
                }
                foreach (one; possible(argument(0)))
                {
                    show(one, shown.kind == ValueKind.number ? shown.number != 0 : shown.kind != ValueKind.nothing, &go);
                }
                if (shown.number != 0 && possible(argument(0)).length == 0)
                {
                    unresolved = true;
                }
                return Value.init;
            }
            case "ui_modal_open":
                foreach (one; possible(argument(0)))
                {
                    if (one.kind == ValueKind.control)
                    {
                        go(FlowPlaceKind.dialog, one.screen, one.text);
                        world.dialog = one.text;
                    }
                }
                unresolved = unresolved || possible(argument(0)).length == 0;
                return Value.init;
            case "ui_modal_close":
                world.dialog = null;
                return Value.init;
            case "ui_modal_is_open":
                return argument(0).kind == ValueKind.control ? Value.of(argument(0).text == world.dialog) : Value.init;
            case "ui_dropdown_is_open":
                return Value.of(0);
            case "event_on":
                if (argument(0).kind == ValueKind.text)
                {
                    world.listeners ~= World.Listener(argument(0).text, argument(1));
                }
                return Value.of(world.listeners.length);
            case "input_action_pressed", "input_action_active", "input_action_value":
                if (argument(0).kind == ValueKind.text)
                {
                    asked[argument(0).text] = true;
                    if (node !in askedAt.get(argument(0).text, null))
                    {
                        askedAt[argument(0).text][node] = true;
                        if (!askedNow.canFind(argument(0).text))
                        {
                            askedNow ~= argument(0).text;
                        }
                    }
                }
                else
                {
                    askedUnknown = true;
                }
                if (name == "input_action_value")
                {
                    return Value.init;
                }
                return argument(0).kind == ValueKind.text ? Value.of(argument(0).text == pressed) : Value.init;
            case "input_action_released":
                return Value.of(0);
            default:
                return Value.init;
        }
    }

    private void show(Value target, bool visible, scope void delegate(FlowPlaceKind, string, string) go)
    {
        if (target.kind == ValueKind.screen)
        {
            if (visible)
            {
                go(FlowPlaceKind.screen, null, target.text);
            }
            world.visible[target.text] = visible;
        }
        else if (target.kind == ValueKind.control)
        {
            foreach (ref screen; screens)
            {
                foreach (ref control; screen.controls)
                {
                    if (screen.identifier == target.screen && control.isPage && control.identifier == target.text)
                    {
                        if (visible)
                        {
                            go(FlowPlaceKind.page, screen.identifier, control.identifier);
                        }
                        world.visible[screen.identifier ~ "/" ~ control.identifier] = visible;
                    }
                }
            }
        }
    }

    private Value controlValue(Value screen, Value identifier)
    {
        Value value;
        foreach (one; possible(identifier))
        {
            if (one.kind != ValueKind.text)
            {
                continue;
            }
            string owner = screen.kind == ValueKind.screen ? screen.text : null;
            foreach (ref candidate; screens)
            {
                if (owner.length == 0 && candidate.controls.canFind!(control => control.identifier == one.text))
                {
                    owner = candidate.identifier;
                }
            }
            value.options ~= Value.named(ValueKind.control, one.text, owner);
        }
        return value.options.length == 1 ? value.options[0] : value;
    }
}
