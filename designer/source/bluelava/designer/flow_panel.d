// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Flow Editor's page: it reads the flow of the open project beside the interface, shows it as a graph
/// and as a list, and opens the script or screen behind a step.
module bluelava.designer.flow_panel;

import bluelava.designer.flow;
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
    private void delegate(FlowNode node, string control) openNode;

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
    private bool listing;

    this(UiCapability ui, bool delegate(string relative, size_t line) openScript,
        void delegate(FlowNode node, string control) openNode)
    {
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
            setText(flowSearchIdentifier, "");
            showGraph();
        }
        foreach (identifier; [flowSearchIdentifier, flowFitIdentifier, flowScriptsIdentifier])
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), project.length != 0);
        }
        if (project.length == 0)
        {
            setText(flowStatusIdentifier, "Open a project to see its flow.");
            return;
        }
        string now = stamp(project);
        if (now == (job is null ? readStamp : jobStamp))
        {
            return;
        }
        stop();
        jobStamp = now;
        setText(flowStatusIdentifier, "Reading the project...");
        job = new FlowJob(project);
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
                    openLink(graph.links[*link]);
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
        chosen = null;
        chosenEdge = [graph.nodes[edges[edge].from].id, graph.nodes[edges[edge].to].id];
        showGraph();
    }

    void flowNodeOpened(size_t node)
    {
        open(node);
    }

    // --- Steps ---

    private void choose(size_t node)
    {
        chosen = node < graph.nodes.length ? graph.nodes[node].id : null;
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
        openNode(step, null);
    }

    private void openLink(const FlowLink link)
    {
        if (link.relative.length != 0 && !link.relative.canFind(".json"))
        {
            cast(void) openScript(link.relative, link.line);
            return;
        }
        openNode(graph.nodes[link.from], link.control);
    }

    // --- The page ---

    private void showGraph()
    {
        graph = arrangeFlow(full, opened);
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
        string details = "Lines show what leads from one step to the next.";
        bool canOpen;
        string group;
        if (node != size_t.max)
        {
            const step = graph.nodes[node];
            title = step.title;
            details = step.detail ~ "." ~ (step.relative.length == 0 ? "" : " " ~ step.relative) ~ (step.inferred ?
                "\nNo file names this page. It is one of several parts of the screen that are shown one at a time." : "");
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
            item.text = linkText(link, whole ? size_t.max : node);
            cast(void) ui.insertCollectionItem(list, item);
            linkIds[item.id] = index;
        }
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
