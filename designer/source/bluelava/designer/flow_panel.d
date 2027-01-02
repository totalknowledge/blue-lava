// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Flow Editor's page: it reads the flow of the open project beside the interface, shows it as a graph
/// and as a list, opens the script or screen behind a step, and connects the steps through their buttons.
module bluelava.designer.flow_panel;

import bluelava.designer.flow;
import bluelava.designer.flow_edit;
import bluelava.designer.flow_notes;
import bluelava.designer.interface_designer : ButtonAction, InterfaceDocument, actionUsesTargetDropdown,
    flowActionKinds;
import bluelava.designer.pages;
import bluelava.modules.ui.api;
import core.atomic : atomicLoad, atomicStore;
import core.thread : Thread;
import std.algorithm.searching : canFind;
import std.conv : to;
import std.file : SpanMode, dirEntries, exists, getSize, isDir, isFile, timeLastModified;
import std.path : buildPath;

/// What the canvas reports. Nodes are those of the graph it last showed.
interface FlowCanvasListener
{
    /// A click on a node, or beside all of them with `size_t.max`.
    void flowNodeChosen(size_t node);
    /// A click on a line, as its index in the edges it last showed.
    void flowEdgeChosen(size_t edge);
    void flowNodeOpened(size_t node);
    void flowNodeMoved(size_t node, double x, double y);
    /// A line was drawn from one node to another.
    void flowConnected(size_t from, size_t to);
    /// The end of a line was moved to another node.
    void flowEdgeMoved(size_t edge, size_t to);
}

/// Draws the graph. The Designer runs without one in tests and when no graphics provider is available.
interface FlowCanvas
{
    void setListener(FlowCanvasListener listener);
    /// `found` marks the nodes that a search matches; it is empty when there is no search.
    void show(FlowGraph graph, FlowEdge[] edges, size_t node, size_t edge, const bool[] found);
    void setVisible(bool visible);
    /// Moves and scales the view so that the whole graph is in it.
    void fit();
    /// Starts at the beginning of the graph, at a size that can be read.
    void restart();
    /// Brings a node into the view when it is outside of it.
    void reveal(size_t node);
}

/// Reads a project's flow on a thread of its own, so that a large project does not hold up the interface.
private final class FlowJob
{
    FlowGraph graph;
    private Thread thread;
    private shared bool done;
    private shared bool cancelled;

    this(string projectRoot)
    {
        thread = new Thread({
            scope (exit) atomicStore(done, true);
            try
            {
                graph = readFlow(projectRoot, &cancelled);
            }
            catch (Throwable failure)
            {
                graph = FlowGraph.init;
                graph.problems = ["The flow could not be read: " ~ failure.msg];
            }
        });
        thread.start();
    }

    bool finished() const
    {
        return atomicLoad(done);
    }

    void wait()
    {
        cast(void) thread.join(false);
    }

    void cancel()
    {
        atomicStore(cancelled, true);
        wait();
    }
}

final class FlowPanel : FlowCanvasListener
{
    private UiCapability ui;
    private FlowCanvas canvas;
    private bool delegate(string relative, size_t line) openScript;
    private void delegate(const FlowNode node, string control) openNode;

    private string projectRoot;
    /// The state of the files that `full` was read from, and of those that the running job reads.
    private string readStamp;
    private string jobStamp;
    private FlowJob job;
    private FlowGraph full;
    private FlowGraph graph;
    private FlowEdge[] edges;
    private string[] opened;
    /// The chosen node by its identifier, which stays the same when the project is read again.
    private string chosen;
    private string[2] chosenEdge;
    private string query;
    private ulong nextItem = 1;
    private string[ulong] stepIds;
    private size_t[ulong] linkIds;
    private FlowEditing editing;
    private FlowNotes notes;
    /// The button of the chosen step that the page edits, and which of its actions.
    private string button;
    private size_t step;
    /// Where a line was drawn to before its button is chosen.
    private string pending;
    private ButtonAction[] actions;
    private string[] targets;
    private string[] parts;
    /// What the lists and fields of the page show, so that a field being edited is left alone.
    private string[string] filled;
    private bool filling;

    this(UiCapability ui, FlowEditing editing, bool delegate(string relative, size_t line) openScript,
        void delegate(const FlowNode node, string control) openNode)
    {
        this.editing = editing;
        this.ui = ui;
        this.openScript = openScript;
        this.openNode = openNode;
    }

    void attach(FlowCanvas canvas)
    {
        this.canvas = canvas;
        canvas.setListener(this);
        showGraph();
    }

    void setVisible(bool visible)
    {
        if (canvas !is null)
        {
            canvas.setVisible(visible);
        }
    }

    /// Reads the project again when one of its files has changed since the last time.
    void refresh(string project)
    {
        if (project != projectRoot)
        {
            stop();
            projectRoot = project;
            readStamp = null;
            full = FlowGraph.init;
            opened = null;
            chosen = null;
            chosenEdge = null;
            query = null;
            notes = FlowNotes.init;
            forgetButton();
            setText(flowSearchIdentifier, "");
            showGraph();
        }
        foreach (identifier; [flowSearchIdentifier, flowFitIdentifier, flowScriptsIdentifier, flowAddScreenIdentifier])
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), project.length != 0);
        }
        if (project.length == 0)
        {
            setText(flowStatusIdentifier, "Open a project to see its flow.");
            return;
        }
        FlowNotes read = FlowNotes.load(buildPath(project, "project", "game"));
        bool arranged = read.text() != notes.text();
        notes = read;
        string now = stamp(project) ~ notes.pagesText();
        if (now == (job is null ? readStamp : jobStamp))
        {
            if (arranged)
            {
                showGraph();
            }
            return;
        }
        stop();
        jobStamp = now;
        job = new FlowJob(project);
        if (full.nodes.length != 0)
        {
            // What the JSON files say is there at once. Scripts can take a while.
            full = updateFlow(full, readFlow(project, null, false));
            showGraph();
        }
        setText(flowStatusIdentifier, "Reading the project...");
    }

    /// Reads the project again after a change in the script editor, if its flow has been looked at.
    void scriptSaved(string project)
    {
        if (project == projectRoot && (job !is null || readStamp.length != 0))
        {
            refresh(project);
        }
    }

    /// Shows a finished reading. Called on every tick.
    void poll()
    {
        if (job !is null && job.finished())
        {
            finish();
        }
    }

    /// Waits for the reading that is under way, and shows it.
    void finish()
    {
        if (job is null)
        {
            return;
        }
        job.wait();
        bool first = readStamp.length == 0;
        full = job.graph;
        readStamp = jobStamp;
        job = null;
        showGraph();
        if (first && canvas !is null)
        {
            canvas.restart();
        }
    }

    void stop()
    {
        if (job !is null)
        {
            job.cancel();
            job = null;
        }
    }

    /// The graph on the page, for tests.
    const(FlowGraph) shown() const
    {
        return graph;
    }

    bool handle(const UiEvent event)
    {
        if (event.kind == UiEventKind.activated)
        {
            switch (event.controlIdentifier)
            {
                case flowFitIdentifier:
                    if (canvas !is null)
                    {
                        canvas.fit();
                    }
                    return true;
                case flowOpenIdentifier:
                    open(graph.find(chosen));
                    return true;
                case flowGroupIdentifier:
                    toggleGroup(graph.find(chosen));
                    return true;
                case flowAddScreenIdentifier:
                    editing.newScreen();
                    return true;
                case flowArrangeIdentifier:
                    notes.places = null;
                    saveNotes("Arrange the flow again");
                    if (canvas !is null)
                    {
                        canvas.restart();
                    }
                    return true;
                case flowAddButtonIdentifier:
                    addButtonFor(null);
                    return true;
                case flowRemoveIdentifier:
                    changeAction(null, "Remove a click action");
                    return true;
                default: break;
            }
        }
        if (event.controlIdentifier == flowTextIdentifier || event.controlIdentifier == flowValueIdentifier)
        {
            if (event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated)
            {
                commitFields();
            }
            // The Designer follows the focus too, to leave the undo of typed text to the field.
            return false;
        }
        if (event.kind == UiEventKind.checkboxChanged && event.controlIdentifier == flowStartupIdentifier)
        {
            size_t node = graph.find(chosen);
            if (!filling && event.source != UiActivationSource.programmatic && node != size_t.max)
            {
                changeStartup(event.value == 1 ? graph.nodes[node].relative : null);
            }
            return true;
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged)
        {
            switch (event.controlIdentifier)
            {
                case flowButtonIdentifier, flowActionStepIdentifier, flowActionIdentifier, flowTargetIdentifier,
                    flowPagesIdentifier:
                    if (!filling && event.itemId != 0)
                    {
                        choosePart(event.controlIdentifier, cast(size_t) event.itemId - 1);
                    }
                    return true;
                default: break;
            }
        }
        if (event.kind == UiEventKind.textChanged && event.controlIdentifier == flowSearchIdentifier)
        {
            string text;
            cast(void) ui.text(ui.findControl(flowSearchIdentifier), text);
            if (text != query)
            {
                query = text;
                showGraph();
                auto found = searchFlow(graph, query);
                if (found.length != 0 && canvas !is null)
                {
                    canvas.reveal(found[0]);
                }
            }
            return true;
        }
        if (event.controlIdentifier == flowStepsIdentifier)
        {
            if (event.kind == UiEventKind.collectionActivated)
            {
                if (auto id = event.itemId in stepIds)
                {
                    size_t node = graph.find(*id);
                    choose(node);
                    if (canvas !is null && node != size_t.max)
                    {
                        canvas.reveal(node);
                    }
                }
            }
            return true;
        }
        if (event.controlIdentifier == flowLinksIdentifier)
        {
            if (event.kind == UiEventKind.collectionActivated)
            {
                if (auto link = event.itemId in linkIds)
                {
                    chooseLink(graph.links[*link]);
                }
            }
            return true;
        }
        return false;
    }

    // --- The canvas ---

    void flowNodeChosen(size_t node)
    {
        if (node < graph.nodes.length && graph.nodes[node].kind == FlowNodeKind.group)
        {
            toggleGroup(node);
            return;
        }
        choose(node);
        // A script has nothing to look at here but its source.
        if (node < graph.nodes.length && graph.nodes[node].kind == FlowNodeKind.script)
        {
            open(node);
        }
    }

    void flowEdgeChosen(size_t edge)
    {
        if (edge >= edges.length)
        {
            return;
        }
        commitFields();
        if (edges[edge].links.length == 1)
        {
            chooseLink(graph.links[edges[edge].links[0]]);
            return;
        }
        chosen = null;
        forgetButton();
        chosenEdge = [graph.nodes[edges[edge].from].id, graph.nodes[edges[edge].to].id];
        showGraph();
    }

    void flowNodeMoved(size_t node, double x, double y)
    {
        if (node >= graph.nodes.length)
        {
            return;
        }
        // The others stay where they are from now on, and no longer make way.
        foreach (ref other; graph.nodes)
        {
            notes.places[other.id] = [other.x, other.y];
        }
        notes.places[graph.nodes[node].id] = [x, y];
        saveNotes("Move " ~ graph.nodes[node].title);
    }

    void flowConnected(size_t from, size_t to)
    {
        if (from >= graph.nodes.length || to >= graph.nodes.length || from == to)
        {
            return;
        }
        commitFields();
        const start = graph.nodes[from];
        const end = graph.nodes[to];
        if (start.kind == FlowNodeKind.start)
        {
            chooseStartup(end);
            return;
        }
        if (!flowLeadsOn(start))
        {
            editing.say("Draw a line from a screen, page or dialog, whose buttons can lead on.");
            return;
        }
        string error;
        InterfaceDocument document = editing.open(start.relative, error);
        if (document is null || actionsTo(start, end, document, &resourceOf, error).length == 0)
        {
            editing.say(error);
            return;
        }
        // A button that leads somewhere already keeps its way until the author says otherwise.
        bool known = chosen == start.id && button.length != 0;
        size_t row = known ? document.findIdentifier(button) : size_t.max;
        foreach (index; 0 .. known ? document.buttonActionCount(row) : 0)
        {
            known = known && !leadsOn(document.buttonAction(row, index).kind);
        }
        chosen = start.id;
        chosenEdge = null;
        pending = end.id;
        if (known)
        {
            step = document.buttonActionCount(row);
            connectButton();
        }
        else if (start.buttons.length == 0)
        {
            addButtonFor(end.id);
        }
        else
        {
            forgetButton(false);
            showGraph();
        }
    }

    void flowEdgeMoved(size_t edge, size_t to)
    {
        if (edge >= edges.length || to >= graph.nodes.length || edges[edge].to == to)
        {
            return;
        }
        commitFields();
        size_t[] movable;
        foreach (index; edges[edge].links)
        {
            const link = graph.links[index];
            if (link.kind.length != 0 && (button.length == 0 || link.control == button))
            {
                movable ~= index;
            }
        }
        if (movable.length != 1)
        {
            editing.say(movable.length == 0 ? "A script makes this line. Change it in the script." :
                "This line stands for several ways. Choose one of them first.");
            return;
        }
        const link = graph.links[movable[0]];
        if (link.kind == startupLink)
        {
            chooseStartup(graph.nodes[to]);
            return;
        }
        string end = graph.nodes[to].id;
        if (selectButton(link))
        {
            pending = end;
            connectButton();
        }
    }

    // --- Assembling ---

    /// Shows a screen that was added, so that it can be connected.
    void screenAdded(string project, string id)
    {
        if (project != projectRoot || (job is null && readStamp.length == 0))
        {
            return;
        }
        refresh(project);
        chosen = id;
        chosenEdge = null;
        forgetButton();
        showGraph();
        if (canvas !is null)
        {
            canvas.reveal(graph.find(id));
        }
    }

    private void forgetButton(bool pendingToo = true)
    {
        button = null;
        step = 0;
        pending = pendingToo ? null : pending;
    }

    private string resourceOf(string relative)
    {
        import bluelava.designer.projects : interfaceResource;
        enum folder = "project/game/";
        string error;
        return interfaceResource(buildPath(projectRoot, "project", "game"), relative[folder.length .. $], error);
    }

    private void saveNotes(string label)
    {
        string error;
        if (!editing.saveNotes(notes.text(), label, error))
        {
            editing.say(error);
        }
        refresh(projectRoot);
        showGraph();
    }

    private void chooseStartup(const FlowNode node)
    {
        if (!isScreen(node) || node.relative.length == 0 || node.kind == FlowNodeKind.dialog || !node.opensFirst)
        {
            editing.say("The game starts with a whole screen. Connect to one.");
            return;
        }
        chosen = node.id;
        chosenEdge = null;
        forgetButton();
        changeStartup(node.relative);
    }

    private void changeStartup(string relative)
    {
        string error;
        if (!editing.setStartup(relative, error))
        {
            editing.say(error);
        }
        refresh(projectRoot);
        showGraph();
    }

    /// The document of the chosen step and the row of its chosen button.
    private InterfaceDocument openButton(out size_t row)
    {
        row = size_t.max;
        size_t node = graph.find(chosen);
        if (node == size_t.max || !isScreen(graph.nodes[node]) || graph.nodes[node].relative.length == 0)
        {
            return null;
        }
        string error;
        InterfaceDocument document = editing.open(graph.nodes[node].relative, error);
        if (document is null)
        {
            editing.say(error);
            return null;
        }
        row = button.length == 0 ? size_t.max : document.findIdentifier(button);
        row = row != size_t.max && document.isButton(row) ? row : size_t.max;
        return document;
    }

    private void saveButton(InterfaceDocument document, string label)
    {
        string error;
        if (!editing.save(document, label, error))
        {
            editing.say(error);
        }
        refresh(projectRoot);
        showGraph();
    }

    /// Gives the chosen button the action that leads to the pending step.
    private void connectButton()
    {
        size_t row;
        InterfaceDocument document = openButton(row);
        size_t to = graph.find(pending);
        pending = null;
        if (document is null || row == size_t.max || to == size_t.max)
        {
            showGraph();
            return;
        }
        const from = graph.nodes[graph.find(chosen)];
        string error;
        ButtonAction[] made = actionsTo(from, graph.nodes[to], document, &resourceOf, error);
        if (made.length == 0 || !replaceAction(document, row, step, made, partOf(from), error))
        {
            editing.say(error);
            showGraph();
            return;
        }
        chosenEdge = [from.id, graph.nodes[to].id];
        saveButton(document, "Connect " ~ from.title ~ " to " ~ graph.nodes[to].title);
    }

    /// Adds a button to the chosen step, which leads to the step `to` when there is one.
    private void addButtonFor(string to)
    {
        commitFields();
        size_t row;
        InterfaceDocument document = openButton(row);
        if (document is null)
        {
            return;
        }
        const from = graph.nodes[graph.find(chosen)];
        size_t target = to.length == 0 ? size_t.max : graph.find(to);
        pending = null;
        string error;
        ButtonAction[] made = target == size_t.max ? null :
            actionsTo(from, graph.nodes[target], document, &resourceOf, error);
        string text = target == size_t.max ? "Button" : made.length != 0 && graph.nodes[target].kind ==
            FlowNodeKind.session ? made[0].label() : graph.nodes[target].title;
        row = error.length != 0 ? size_t.max : addButton(document, from, text, error);
        if (row == size_t.max || (made.length != 0 && !replaceAction(document, row, 0, made, partOf(from), error)))
        {
            editing.say(error);
            return;
        }
        button = document.nodes[row].identifier;
        step = 0;
        if (target != size_t.max)
        {
            chosenEdge = [from.id, graph.nodes[target].id];
        }
        saveButton(document, "Add button " ~ text);
    }

    /// Replaces the chosen action of the chosen button, or removes it without `made`.
    private void changeAction(ButtonAction[] made, string label)
    {
        commitFields();
        size_t row;
        InterfaceDocument document = openButton(row);
        if (document is null || row == size_t.max || (made.length == 0 && step >= document.buttonActionCount(row)))
        {
            return;
        }
        string error;
        if (!replaceAction(document, row, step, made, partOf(graph.nodes[graph.find(chosen)]), error))
        {
            editing.say(error);
            showGraph();
            return;
        }
        chosenEdge = null;
        size_t count = document.buttonActionCount(row);
        step = step >= count && made.length == 0 ? (count == 0 ? 0 : count - 1) : step;
        saveButton(document, label);
    }

    /// Writes the text of the button and the value of its action when they were changed.
    private void commitFields()
    {
        size_t row;
        string text, value;
        if (filling || button.length == 0 || ui.text(ui.findControl(flowTextIdentifier), text) != UiStatus.success)
        {
            return;
        }
        cast(void) ui.text(ui.findControl(flowValueIdentifier), value);
        InterfaceDocument document = openButton(row);
        if (document is null || row == size_t.max)
        {
            return;
        }
        string label;
        if (text != document.text(row) && filled.get(flowTextIdentifier, null) != fieldKey(flowTextIdentifier, text))
        {
            document.setText(row, text);
            label = "Change the text of a button";
        }
        auto action = document.buttonAction(row, step);
        string error;
        if (action.kind == "setState" && value != action.value &&
            filled.get(flowValueIdentifier, null) != fieldKey(flowValueIdentifier, value))
        {
            action.value = value;
            if (!document.setButtonAction(row, action, error, step))
            {
                editing.say(error);
                return;
            }
            label = "Change the value of an action";
        }
        if (label.length != 0)
        {
            saveButton(document, label);
        }
    }

    /// The user chose the item `index` of one of the page's lists.
    private void choosePart(string identifier, size_t index)
    {
        size_t node = graph.find(chosen);
        if (node == size_t.max)
        {
            return;
        }
        // The list shows the new choice already, also when it turns out not to be possible.
        filled.remove(identifier);
        commitFields();
        node = graph.find(chosen);
        const shownStep = graph.nodes[node];
        if (identifier == flowPagesIdentifier)
        {
            if (index == 0 || index > parts.length)
            {
                return;
            }
            string screen = screenOf(shownStep);
            bool page = graph.find("page/" ~ screen ~ "/" ~ parts[index - 1]) != size_t.max ||
                full.find("page/" ~ screen ~ "/" ~ parts[index - 1]) != size_t.max;
            notes.pages[screen][parts[index - 1]] = !page;
            if (page && partOf(shownStep) == parts[index - 1])
            {
                chosen = "screen/" ~ screen;
            }
            saveNotes(page ? "Show " ~ parts[index - 1] ~ " as no page" : "Show " ~ parts[index - 1] ~ " as a page");
            return;
        }
        if (identifier == flowButtonIdentifier)
        {
            if (index > shownStep.buttons.length)
            {
                addButtonFor(pending);
                return;
            }
            button = index == 0 ? null : shownStep.buttons[index - 1];
            step = 0;
            if (pending.length != 0 && button.length != 0)
            {
                size_t row;
                InterfaceDocument document = openButton(row);
                // Another action of the button stays. One that leads elsewhere gives way.
                size_t count = document is null ? 0 : document.buttonActionCount(row);
                while (step < count && !leadsOn(document.buttonAction(row, step).kind))
                {
                    ++step;
                }
                connectButton();
                return;
            }
            chosenEdge = null;
            showGraph();
            return;
        }
        if (identifier == flowActionStepIdentifier)
        {
            step = index;
            showGraph();
            return;
        }
        size_t row;
        InterfaceDocument document = openButton(row);
        if (document is null || row == size_t.max)
        {
            return;
        }
        ButtonAction saved = document.buttonAction(row, step);
        if (identifier == flowTargetIdentifier)
        {
            if (index < targets.length && targets[index] != saved.target)
            {
                saved.target = targets[index];
                changeAction([saved], "Change the target of an action");
            }
            return;
        }
        if (index >= actions.length || actions[index] == saved ||
            (flowActionKinds.canFind(saved.kind) && saved.kind == actions[index].kind))
        {
            return;
        }
        ButtonAction made = actions[index];
        if (actionUsesTargetDropdown(made.kind))
        {
            string[] labels;
            string[] options = editing.targets(document, made.kind, labels);
            if (options.length == 0)
            {
                showGraph();
                editing.say("The project has nothing to choose for " ~ made.label() ~ " yet.");
                return;
            }
            made.target = options[0];
        }
        made.value = made.kind == "setState" ? "true" : null;
        changeAction(made.kind.length == 0 ? null : [made], made.kind.length == 0 ? "Remove a click action" :
            "Change a click action");
    }

    /// Chooses the button and the action behind a link from JSON.
    private bool selectButton(const FlowLink link)
    {
        chosen = graph.nodes[link.from].id;
        chosenEdge = [chosen, graph.nodes[link.to].id];
        pending = null;
        button = link.control;
        step = 0;
        size_t row;
        InterfaceDocument document = openButton(row);
        if (document is null || row == size_t.max)
        {
            forgetButton();
            return false;
        }
        foreach (index; 0 .. document.buttonActionCount(row))
        {
            const action = document.buttonAction(row, index);
            if (link.kind.length != 0 ? action.kind == link.kind && action.target == link.target :
                action.kind == "handler" && action.target == link.script && action.handler == link.handler)
            {
                step = index;
                break;
            }
        }
        return true;
    }

    void flowNodeOpened(size_t node)
    {
        open(node);
    }

    // --- Steps ---

    private void choose(size_t node)
    {
        commitFields();
        string id = node < graph.nodes.length ? graph.nodes[node].id : null;
        forgetButton();
        chosen = id;
        chosenEdge = null;
        showGraph();
    }

    private void toggleGroup(size_t node)
    {
        if (node >= graph.nodes.length || graph.nodes[node].group.length == 0)
        {
            return;
        }
        string group = graph.nodes[node].group;
        if (graph.nodes[node].kind == FlowNodeKind.group)
        {
            opened ~= group;
            chosen = null;
        }
        else
        {
            string[] kept;
            foreach (known; opened)
            {
                if (known != group)
                {
                    kept ~= known;
                }
            }
            opened = kept;
            chosen = "group/" ~ group;
        }
        chosenEdge = null;
        showGraph();
    }

    private void open(size_t node)
    {
        if (node >= graph.nodes.length)
        {
            return;
        }
        const step = graph.nodes[node];
        if (step.kind == FlowNodeKind.script)
        {
            if (step.relative.length != 0)
            {
                cast(void) openScript(step.relative, step.line > 1 ? step.line : 0);
            }
            return;
        }
        openNode(step, button);
    }

    /// Opens the source of a link that a script makes, and shows the button of one that a file makes.
    private void chooseLink(const FlowLink link)
    {
        if (link.kind == startupLink)
        {
            choose(link.to);
            chosenEdge = [graph.nodes[link.from].id, graph.nodes[link.to].id];
            showGraph();
            return;
        }
        if (link.relative.length != 0 && !link.relative.canFind(".json"))
        {
            cast(void) openScript(link.relative, link.line);
            return;
        }
        if (link.control.length != 0 && graph.nodes[link.from].buttons.canFind(link.control) && selectButton(link))
        {
            showGraph();
            return;
        }
        openNode(graph.nodes[link.from], link.control);
    }

    // --- The page ---

    private void showGraph()
    {
        graph = arrangeFlow(full, opened, notes.places);
        if (chosen.length != 0 && graph.find(chosen) == size_t.max && full.find(chosen) != size_t.max)
        {
            opened ~= groupOf(full, chosen);
            graph = arrangeFlow(full, opened, notes.places);
        }
        edges = flowEdges(graph);
        size_t node = chosen.length == 0 ? size_t.max : graph.find(chosen);
        size_t edge = size_t.max;
        foreach (index, ref known; edges)
        {
            if (graph.nodes[known.from].id == chosenEdge[0] && graph.nodes[known.to].id == chosenEdge[1])
            {
                edge = index;
            }
        }
        bool[] found;
        if (query.length != 0)
        {
            found = new bool[graph.nodes.length];
            foreach (index; searchFlow(graph, query))
            {
                found[index] = true;
            }
        }
        listSteps(node, found);
        showDetails(node, edge);
        showEditor(node);
        cast(void) ui.setEnabled(ui.findControl(flowArrangeIdentifier), notes.places.length != 0);
        if (job is null)
        {
            showCounts();
        }
        if (canvas !is null)
        {
            canvas.show(graph, edges, node, edge, found);
        }
    }

    private void showCounts()
    {
        if (full.nodes.length == 0)
        {
            setText(flowStatusIdentifier, full.problems.length != 0 ? full.problems[0] : projectRoot.length == 0 ?
                "Open a project to see its flow." : "This project has no manifest.json to read a flow from.");
            return;
        }
        size_t lost;
        foreach (ref link; full.links)
        {
            lost += link.source == FlowLinkSource.unresolved;
        }
        string text = lost == 0 ? "" : lost == 1 ? "1 step could not be followed." :
            lost.to!string ~ " steps could not be followed.";
        foreach (problem; full.problems)
        {
            text ~= (text.length == 0 ? "" : " ") ~ problem ~ ".";
        }
        setText(flowStatusIdentifier, text.length == 0 ? "Read from the project's files. Nothing was run." : text);
    }

    private void listSteps(size_t chosenNode, const bool[] found)
    {
        UiControlHandle list = ui.findControl(flowStepsIdentifier);
        foreach (id; stepIds.byKey)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        stepIds = null;
        ulong selected;
        foreach (index, ref node; graph.nodes)
        {
            if (found.length != 0 && !found[index])
            {
                continue;
            }
            UiCollectionItem item;
            item.id = nextItem++;
            item.text = node.title ~ " - " ~ node.detail;
            cast(void) ui.insertCollectionItem(list, item);
            stepIds[item.id] = node.id;
            selected = index == chosenNode ? item.id : selected;
        }
        if (selected != 0)
        {
            cast(void) ui.selectCollectionItem(list, selected, true);
        }
    }

    private void showDetails(size_t node, size_t edge)
    {
        string title = "Choose a step or a line";
        string details = "Lines show what leads from one step to the next. Drag from the dot below a screen to " ~
            "another step to connect them, and drag a step to move it.";
        bool canOpen;
        string group;
        if (node != size_t.max)
        {
            const step = graph.nodes[node];
            title = step.title;
            details = step.detail ~ "." ~ (step.relative.length == 0 ? "" : " " ~ step.relative) ~ (step.inferred ?
                "\nDesigner concluded that this is a page, because parts of the screen are shown one at a time. " ~
                "Correct it under Pages." : "");
            if (step.candidates.length != 0)
            {
                import std.array : join;
                details ~= "\nNothing says which file this script is built from. It may be any of " ~
                    step.candidates.join(", ") ~ ".";
            }
            canOpen = step.relative.length != 0 && (step.kind == FlowNodeKind.script || step.kind ==
                FlowNodeKind.screen || step.kind == FlowNodeKind.page || step.kind == FlowNodeKind.dialog ||
                step.kind == FlowNodeKind.domain);
            group = step.kind == FlowNodeKind.group ? "Show each" : step.group.length != 0 ? "Group again" : null;
        }
        else if (edge != size_t.max)
        {
            title = graph.nodes[edges[edge].from].title ~ " \u2192 " ~ graph.nodes[edges[edge].to].title;
            details = "Choose a way to open what it comes from.";
        }
        setText(flowTitleIdentifier, title);
        setText(flowDetailsIdentifier, details);
        cast(void) ui.setEnabled(ui.findControl(flowOpenIdentifier), canOpen);
        cast(void) ui.setVisible(ui.findControl(flowGroupIdentifier), group.length != 0);
        setText(flowGroupIdentifier, group.length == 0 ? "Show each" : group);

        UiControlHandle list = ui.findControl(flowLinksIdentifier);
        foreach (id; linkIds.byKey)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        linkIds = null;
        foreach (index, ref link; graph.links)
        {
            bool whole = edge != size_t.max && edges[edge].links.canFind(index);
            if (!whole && (node == size_t.max || (link.from != node && link.to != node)))
            {
                continue;
            }
            UiCollectionItem item;
            item.id = nextItem++;
            item.text = linkText(link, node);
            cast(void) ui.insertCollectionItem(list, item);
            linkIds[item.id] = index;
        }
    }

    /// Shows the buttons of the chosen step and what the chosen one does.
    private void showEditor(size_t node)
    {
        filling = true;
        scope (exit) filling = false;
        size_t row;
        InterfaceDocument document = openButton(row);
        setShown(flowEditorIdentifier, document !is null);
        setShown(flowAdviceIdentifier, false);
        bool whole = document !is null && graph.nodes[node].kind != FlowNodeKind.dialog && graph.nodes[node].opensFirst;
        setShown(flowStartupIdentifier, whole);
        showParts(node, document);
        if (document is null)
        {
            return;
        }
        const shownStep = graph.nodes[node];
        if (whole)
        {
            string resource = resourceOf(shownStep.relative);
            bool chosenHere = resource.length != 0 && editing.startup() == resource;
            // Another entry of the manifest can open the screen too, and is not the Designer's to change.
            bool elsewhere = !chosenHere && graph.links.canFind!(link => link.to == node && link.kind.length == 0 &&
                link.source == FlowLinkSource.json && link.note == startupNote);
            cast(void) ui.setValue(ui.findControl(flowStartupIdentifier), chosenHere || elsewhere ? 1 : 0);
            cast(void) ui.setEnabled(ui.findControl(flowStartupIdentifier), !elsewhere);
        }
        size_t to = pending.length == 0 ? size_t.max : graph.find(pending);
        string[] labels = [shownStep.buttons.length == 0 ? "No buttons yet" : "Choose a button"];
        size_t selected;
        foreach (index, identifier; shownStep.buttons)
        {
            labels ~= shownStep.buttonLabels[index] ~ (shownStep.buttonLabels[index] == identifier ? "" :
                " (" ~ identifier ~ ")");
            selected = identifier == button ? index + 1 : selected;
        }
        if (to != size_t.max)
        {
            labels ~= "New button: " ~ graph.nodes[to].title;
            setText(flowDetailsIdentifier, "Choose the button that leads to " ~ graph.nodes[to].title ~ ".");
        }
        fill(flowButtonIdentifier, labels, selected);

        bool editable = row != size_t.max;
        size_t count = editable ? document.buttonActionCount(row) : 0;
        step = step > count ? count : step;
        ButtonAction saved = editable ? document.buttonAction(row, step) : ButtonAction.init;
        foreach (identifier; [flowTextIdentifier, flowActionStepIdentifier, flowActionIdentifier])
        {
            setShown(identifier ~ ".row", editable);
        }
        bool targeted = editable && actionUsesTargetDropdown(saved.kind);
        setShown(flowTargetIdentifier ~ ".row", targeted);
        setShown(flowValueIdentifier ~ ".row", saved.kind == "setState");
        cast(void) ui.setEnabled(ui.findControl(flowRemoveIdentifier), step < count);
        string advice = editable ? editing.advice(document, row) : null;
        setText(flowAdviceIdentifier, advice);
        setShown(flowAdviceIdentifier, advice.length != 0);
        if (!editable)
        {
            return;
        }
        showField(flowTextIdentifier, document.text(row));
        showField(flowValueIdentifier, saved.value);
        labels = null;
        foreach (index; 0 .. count)
        {
            labels ~= (index + 1).to!string ~ ". " ~ document.buttonAction(row, index).label();
        }
        fill(flowActionStepIdentifier, labels ~ (count == 0 ? "Does nothing yet" : "Add an action"), step);

        actions = editing.actions(document);
        labels = null;
        selected = size_t.max;
        foreach (index, ref action; actions)
        {
            bool kind = flowActionKinds.canFind(action.kind);
            labels ~= action.kind.length == 0 ? (step < count ? "Remove this action" : "Choose an action") :
                kind ? action.kindLabel() : action.label();
            selected = kind ? (action.kind == saved.kind ? index : selected) :
                action.kind == saved.kind && action.target == saved.target && action.handler == saved.handler ? index :
                selected;
        }
        fillSaved(flowActionIdentifier, labels, selected, saved.label());
        if (targeted)
        {
            targets = editing.targets(document, saved.kind, labels);
            selected = size_t.max;
            foreach (index, target; targets)
            {
                selected = target == saved.target ? index : selected;
            }
            fillSaved(flowTargetIdentifier, labels, selected, saved.target);
        }
    }

    /// Lists the parts of the screen that can be pages, so that the author can correct what the Designer concluded.
    private void showParts(size_t node, InterfaceDocument document)
    {
        parts = null;
        string[] labels = ["Pages are shown one at a time"];
        string screen = document is null ? null : screenOf(graph.nodes[node]);
        if (document !is null)
        {
            foreach (row, ref item; document.nodes)
            {
                if (row != 0 && item.container && item.identifier.length != 0 && item.kind != "modal")
                {
                    parts ~= item.identifier;
                    bool page = full.find("page/" ~ screen ~ "/" ~ item.identifier) != size_t.max;
                    labels ~= page ? item.identifier ~ " is a page. Choose to make it none" :
                        "Make " ~ item.identifier ~ " a page";
                }
            }
        }
        setShown(flowPagesIdentifier ~ ".row", parts.length != 0);
        fill(flowPagesIdentifier, labels, 0);
    }

    private void fillSaved(string identifier, string[] labels, size_t selected, string saved)
    {
        if (selected == size_t.max)
        {
            selected = labels.length;
            labels ~= "Missing: " ~ saved;
        }
        fill(identifier, labels, selected);
    }

    private void fill(string identifier, const string[] labels, size_t selected)
    {
        string key = selected.to!string ~ labels.to!string;
        if (filled.get(identifier, null) == key)
        {
            return;
        }
        filled[identifier] = key;
        UiDropdownItem[] items;
        foreach (index, label; labels)
        {
            items ~= UiDropdownItem(index + 1, 0, index + 1, label);
        }
        UiControlHandle list = ui.findControl(identifier);
        cast(void) ui.setDropdownItems(list, items);
        cast(void) ui.selectDropdownItem(list, selected + 1);
    }

    private string fieldKey(string identifier, string text) const
    {
        return chosen ~ "\n" ~ button ~ "\n" ~ step.to!string ~ "\n" ~ text;
    }

    /// Shows a text, and leaves what is being typed alone when the text is the one shown before.
    private void showField(string identifier, string text)
    {
        string key = fieldKey(identifier, text);
        if (filled.get(identifier, null) != key)
        {
            filled[identifier] = key;
            setText(identifier, text);
        }
    }

    private void setShown(string identifier, bool shown)
    {
        cast(void) ui.setVisible(ui.findControl(identifier), shown);
    }

    private string linkText(const FlowLink link, size_t node) const
    {
        string trigger = link.trigger.length != 0 ? link.trigger : "By itself";
        string text = node == size_t.max ? trigger : link.from == node ?
            trigger ~ " \u2192 " ~ graph.nodes[link.to].title :
            graph.nodes[link.from].title ~ " \u2192 here: " ~ trigger;
        if (link.source == FlowLinkSource.unresolved)
        {
            return text ~ " (not followed: " ~ link.note ~ ")";
        }
        return link.relative.length == 0 || link.line == 0 ? text :
            text ~ " (" ~ link.relative[fileStart(link.relative) .. $] ~ ":" ~ link.line.to!string ~ ")";
    }

    private static size_t fileStart(string path)
    {
        foreach_reverse (index, character; path)
        {
            if (character == '/')
            {
                return index + 1;
            }
        }
        return 0;
    }

    private void setText(string identifier, string text)
    {
        cast(void) ui.setText(ui.findControl(identifier), text);
    }

    /// Changes whenever a file that the flow is read from does.
    private static string stamp(string project)
    {
        import std.digest.sha : SHA256, toHexString;
        SHA256 digest;
        digest.start();
        void add(string path)
        {
            try
            {
                string line = path ~ "|" ~ getSize(path).to!string ~ "|" ~ timeLastModified(path).stdTime.to!string ~ "\n";
                digest.put(cast(const(ubyte)[]) line);
            }
            catch (Exception)
            {
            }
        }
        string root = buildPath(project, "project", "game");
        add(buildPath(root, "manifest.json"));
        foreach (folder; ["script", "ui", "input", "cutscene"])
        {
            string path = buildPath(root, folder);
            if (!exists(path) || !isDir(path))
            {
                continue;
            }
            try
            {
                foreach (entry; dirEntries(path, SpanMode.depth, false))
                {
                    if (entry.isFile)
                    {
                        add(entry.name);
                    }
                }
            }
            catch (Exception)
            {
            }
        }
        return digest.finish().toHexString().idup;
    }
}
