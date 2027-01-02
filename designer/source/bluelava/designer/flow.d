// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// The flow of a game: which screens, pages, dialogs, cutscenes and session states a player can reach, and
/// what leads from one to the next. It is read from the project's JSON files and from the text of its
/// scripts. Nothing of the project runs, and nothing is written.
module bluelava.designer.flow;

import bluelava.designer.flow_notes : FlowNotes;
import bluelava.designer.interface_designer : contentPath;
import bluelava.designer.projects : callbackFunction, startupInstance;
import bluelava.designer.script_flow;
import bluelava.designer.script_languages;
import bluelava.designer.script_tree : ScriptTree, parseScript;
import std.algorithm.iteration : filter, map, sum;
import std.algorithm.searching : any, canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : array, join, replace, split;
import std.conv : to;
import std.file : SpanMode, dirEntries, exists, isDir, isFile, readText;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, extension, globMatch, relativePath,
    stripExtension;
import std.string : indexOf, splitLines, strip;
import std.uni : toUpper;

enum FlowNodeKind
{
    start,
    cutscene,
    session,
    screen,
    page,
    dialog,
    domain,
    script,
    /// Several similar nodes that are shown as one until the user opens it.
    group,
}

struct FlowNode
{
    /// Unique, and the same each time the project is read.
    string id;
    FlowNodeKind kind;
    string title;
    /// What the node is, in a few words.
    string detail;
    /// The file that defines it, beneath the project root, or null.
    string relative;
    size_t line;
    /// True for a page, which no file declares: the Designer concludes it from how the controls are used.
    bool inferred;
    /// False for a page that its screen does not show when it opens.
    bool opensFirst = true;
    /// The group that the node belongs to when it is shown by itself, or the group that the node is.
    string group;
    size_t count;
    /// The buttons that the player finds here, by their identifiers, and their texts.
    const(string)[] buttons;
    const(string)[] buttonLabels;
    /// The files that may be the source of a script when nothing says which one it is.
    const(string)[] candidates;
    double x = 0;
    double y = 0;
}

enum FlowLinkSource
{
    json,
    /// Read from the text of a script.
    script,
    /// A handler that the project names, without a source that says where it leads.
    unresolved,
}

struct FlowLink
{
    size_t from;
    size_t to;
    /// What the player or the game does, such as the text of a button.
    string trigger;
    FlowLinkSource source;
    /// Where the source says so.
    string relative;
    size_t line;
    string script;
    string handler;
    string note;
    /// The control that the player uses, when there is one.
    string control;
    /// For a link that one entry of a JSON file makes, and that the Flow Editor can change: the kind and the
    /// target of the button's action, or `startupLink` for the startup screen.
    string kind;
    string target;
}

enum startupLink = "startup";
/// The note of a link to a screen that the manifest opens when the game starts.
enum startupNote = "Shown from the start";

struct FlowGraph
{
    FlowNode[] nodes;
    FlowLink[] links;
    string[] problems;
    /// The handlers that controls call, as `callOf` writes them.
    string[] calls;

    size_t find(string id) const
    {
        foreach (index, ref node; nodes)
        {
            if (node.id == id)
            {
                return index;
            }
        }
        return size_t.max;
    }
}

enum double flowNodeWidth = 184;
enum double flowNodeHeight = 56;
private enum double columnGap = 152;
private enum double rowGap = 44;

/// Reads the flow of the project at `projectRoot`. Problems with single files are reported in the result.
/// It ends early, with part of the flow, once `cancelled` is set. Without `scripts` it has only what the JSON
/// files say, which takes no time to speak of.
FlowGraph readFlow(string projectRoot, const(shared(bool))* cancelled = null, bool scripts = true)
{
    auto reader = FlowReader(projectRoot);
    reader.cancelled = cancelled;
    reader.followsScripts = scripts;
    reader.read();
    return reader.graph;
}

/// The flow that the JSON files give now, with what `before` knew from the scripts where its steps are still
/// there. It is shown until the scripts have been read again.
FlowGraph updateFlow(const FlowGraph before, FlowGraph now)
{
    size_t[string] places;
    foreach (index, ref node; now.nodes)
    {
        places[node.id] = index;
    }
    foreach (ref node; before.nodes)
    {
        if (node.id !in places && (node.kind == FlowNodeKind.script || node.kind == FlowNodeKind.session ||
            node.kind == FlowNodeKind.cutscene))
        {
            places[node.id] = now.nodes.length;
            now.nodes ~= node;
        }
    }
    foreach (ref link; before.links)
    {
        auto from = before.nodes[link.from].id in places;
        auto to = before.nodes[link.to].id in places;
        // A cutscene that a script opens the game with leads on like the script does.
        bool read = link.source == FlowLinkSource.script || link.script.length != 0 ||
            before.nodes[link.from].kind == FlowNodeKind.cutscene;
        string call = callOf(link.control, link.script, link.handler);
        if (!read || from is null || to is null || (before.calls.canFind(call) && !now.calls.canFind(call)) ||
            (before.nodes[link.from].buttons.canFind(link.control) && !now.nodes[*from].buttons.canFind(link.control)))
        {
            continue;
        }
        FlowLink kept = link;
        kept.from = *from;
        kept.to = *to;
        now.links ~= kept;
    }
    bool opening = now.links.any!(link => now.nodes[link.from].kind == FlowNodeKind.start &&
        now.nodes[link.to].kind == FlowNodeKind.cutscene);
    now.links = now.links.filter!(link => !opening || now.nodes[link.from].kind != FlowNodeKind.start ||
        now.nodes[link.to].kind != FlowNodeKind.session).array;
    // A state that only a changed button led to is gone.
    auto linked = new bool[now.nodes.length];
    foreach (ref link; now.links)
    {
        linked[link.from] = linked[link.to] = true;
    }
    size_t[] moved = new size_t[now.nodes.length];
    FlowNode[] kept;
    foreach (index, ref node; now.nodes)
    {
        moved[index] = kept.length;
        if (linked[index] || node.kind != FlowNodeKind.session)
        {
            kept ~= node;
        }
    }
    now.nodes = kept;
    foreach (ref link; now.links)
    {
        link.from = moved[link.from];
        link.to = moved[link.to];
    }
    return now;
}

private string callOf(string control, string script, string handler)
{
    return control ~ ">" ~ script ~ "." ~ handler;
}

/// The links between two nodes, which are drawn as one line.
struct FlowEdge
{
    size_t from;
    size_t to;
    /// Indices of `FlowGraph.links`.
    size_t[] links;
    FlowLinkSource source;
    string label;
    /// Whether an entry of a JSON file makes one of the links, so that the line can be moved.
    bool movable;
}

FlowEdge[] flowEdges(const FlowGraph graph)
{
    FlowEdge[] edges;
    size_t[size_t[2]] known;
    foreach (index, ref link; graph.links)
    {
        size_t[2] ends = [link.from, link.to];
        if (auto edge = ends in known)
        {
            edges[*edge].links ~= index;
            continue;
        }
        known[ends] = edges.length;
        edges ~= FlowEdge(link.from, link.to, [index], link.source);
    }
    foreach (ref edge; edges)
    {
        string[] triggers;
        foreach (index; edge.links)
        {
            const link = graph.links[index];
            // One certain way is enough to draw the line as certain.
            edge.source = link.source < edge.source ? link.source : edge.source;
            edge.movable = edge.movable || link.kind.length != 0;
            if (link.trigger.length != 0 && !triggers.canFind(link.trigger))
            {
                triggers ~= link.trigger;
            }
        }
        string joined = triggers.join(", ");
        edge.label = triggers.length <= 1 || (triggers.length <= 3 && joined.length <= 34) ? joined :
            triggers.length.to!string ~ " ways";
    }
    return edges;
}

/// The graph to show: similar nodes are gathered in groups, except for those in `opened`, and all of them
/// have a place: that in `places`, or one beside what leads to them.
FlowGraph arrangeFlow(const FlowGraph full, const string[] opened = null, const double[2][string] places = null)
{
    FlowGraph graph = gatherGroups(full, opened);
    placeNodes(graph);
    if (places.length != 0)
    {
        placeBesides(graph, places);
    }
    return graph;
}

/// The group that hides the node `id` when it is not opened, or null.
string groupOf(const FlowGraph full, string id)
{
    const each = gatherGroups(full, null, true);
    size_t node = each.find(id);
    return node == size_t.max ? null : each.nodes[node].group;
}

/// Puts the nodes where the author left them, and each other one on free ground.
private void placeBesides(ref FlowGraph graph, const double[2][string] places)
{
    FlowBox[] taken;
    auto placed = new bool[graph.nodes.length];
    foreach (index, ref node; graph.nodes)
    {
        if (auto place = node.id in places)
        {
            node.x = (*place)[0];
            node.y = (*place)[1];
            placed[index] = true;
            taken ~= FlowBox(node.x, node.y, flowNodeWidth, flowNodeHeight);
        }
    }
    foreach (index, ref node; graph.nodes)
    {
        if (placed[index])
        {
            continue;
        }
        foreach (ref link; graph.links)
        {
            if (link.to == index && placed[link.from])
            {
                node.x = graph.nodes[link.from].x + flowNodeWidth + columnGap;
                node.y = graph.nodes[link.from].y;
                break;
            }
        }
        FlowBox box = FlowBox(node.x - 12, node.y - 12, flowNodeWidth + 24, flowNodeHeight + 24);
        while (taken.any!(other => other.meets(box)))
        {
            box.y += flowNodeHeight + rowGap;
        }
        node.x = box.x + 12;
        node.y = box.y + 12;
        placed[index] = true;
        taken ~= FlowBox(node.x, node.y, flowNodeWidth, flowNodeHeight);
    }
}

/// Whether a line that the author draws can start at the node.
bool flowLeadsOn(const FlowNode node)
{
    return node.kind == FlowNodeKind.start || (isScreen(node) && node.relative.length != 0);
}

/// Whether the node is a screen or a part of one.
bool isScreen(const FlowNode node)
{
    return node.kind == FlowNodeKind.screen || node.kind == FlowNodeKind.page || node.kind == FlowNodeKind.dialog;
}

/// Nodes whose title, file, or links contain `text`, for the search field.
size_t[] searchFlow(const FlowGraph graph, string text)
{
    import std.uni : toLower;
    string wanted = text.strip.toLower;
    size_t[] found;
    if (wanted.length == 0)
    {
        return found;
    }
    foreach (index, ref node; graph.nodes)
    {
        bool matches = node.title.toLower.canFind(wanted) || node.id.toLower.canFind(wanted);
        foreach (ref link; graph.links)
        {
            matches = matches || (link.from == index && (link.trigger.toLower.canFind(wanted) ||
                link.handler.toLower.canFind(wanted)));
        }
        if (matches)
        {
            found ~= index;
        }
    }
    return found;
}

// --- The view ---

/// Which part of the graph the canvas shows: its corner, and screen units for each unit of the graph.
struct FlowView
{
    double left = 0;
    double top = 0;
    double scale = 1;

    double toScreenX(double x) const
    {
        return (x - left) * scale;
    }

    double toScreenY(double y) const
    {
        return (y - top) * scale;
    }
}

struct FlowBox
{
    double x = 0;
    double y = 0;
    double width = 0;
    double height = 0;

    bool meets(const FlowBox other) const
    {
        return x < other.x + other.width && other.x < x + width && y < other.y + other.height && other.y < y + height;
    }
}

FlowBox flowExtent(const FlowGraph graph)
{
    if (graph.nodes.length == 0)
    {
        return FlowBox(0, 0, flowNodeWidth, flowNodeHeight);
    }
    double right = -double.max;
    double bottom = -double.max;
    FlowBox box = FlowBox(double.max, double.max);
    foreach (ref node; graph.nodes)
    {
        box.x = node.x < box.x ? node.x : box.x;
        box.y = node.y < box.y ? node.y : box.y;
        right = node.x + flowNodeWidth > right ? node.x + flowNodeWidth : right;
        bottom = node.y + flowNodeHeight > bottom ? node.y + flowNodeHeight : bottom;
    }
    box.width = right - box.x;
    box.height = bottom - box.y;
    return box;
}

/// The view that holds the whole graph in the middle.
FlowView fitFlow(const FlowGraph graph, double width, double height, double margin)
{
    const box = flowExtent(graph);
    double across = (width - 2 * margin) / box.width;
    double down = (height - 2 * margin) / box.height;
    double scale = across < down ? across : down;
    scale = scale > 1 ? 1 : scale < 0.08 ? 0.08 : scale;
    return FlowView(box.x + box.width / 2 - width / scale / 2, box.y + box.height / 2 - height / scale / 2, scale);
}

/// The view at `scale` with the start of the graph at its left, halfway down.
FlowView startOfFlow(const FlowGraph graph, double width, double height, double margin, double scale)
{
    size_t start = graph.find("start");
    double x = start == size_t.max ? 0 : graph.nodes[start].x;
    double y = start == size_t.max ? 0 : graph.nodes[start].y + flowNodeHeight / 2;
    return FlowView(x - margin / scale, y - height / scale / 2, scale);
}

size_t flowNodeAt(const FlowGraph graph, double x, double y)
{
    foreach_reverse (index, ref node; graph.nodes)
    {
        if (x >= node.x && y >= node.y && x < node.x + flowNodeWidth && y < node.y + flowNodeHeight)
        {
            return index;
        }
    }
    return size_t.max;
}

/// The line that passes within `reach` of the point.
size_t flowEdgeAt(const FlowGraph graph, const FlowEdge[] edges, double x, double y, double reach)
{
    size_t best = size_t.max;
    double least = reach * reach;
    foreach (index, ref edge; edges)
    {
        const points = flowCurve(graph, edge);
        foreach (place; 1 .. points.length)
        {
            double ax = points[place - 1][0], ay = points[place - 1][1];
            double dx = points[place][0] - ax, dy = points[place][1] - ay;
            double length = dx * dx + dy * dy;
            double along = length == 0 ? 0 : ((x - ax) * dx + (y - ay) * dy) / length;
            along = along < 0 ? 0 : along > 1 ? 1 : along;
            double offX = x - ax - along * dx, offY = y - ay - along * dy;
            double distance = offX * offX + offY * offY;
            if (distance <= least)
            {
                least = distance;
                best = index;
            }
        }
    }
    return best;
}

/// The points of the line of an edge, from the side of one node to the side of the other.
double[2][] flowCurve(const FlowGraph graph, const FlowEdge edge)
{
    const from = graph.nodes[edge.from];
    const to = graph.nodes[edge.to];
    // Ways on are in the upper half of the sides and ways back in the lower half, so a pair of them stays apart.
    double forth = flowNodeHeight * 0.36;
    double back = flowNodeHeight * 0.68;
    double[2][4] ends;
    if (to.x > from.x)
    {
        double reach = (to.x - from.x - flowNodeWidth) / 2;
        ends = [[from.x + flowNodeWidth, from.y + forth], [from.x + flowNodeWidth + reach, from.y + forth],
            [to.x - reach, to.y + forth], [to.x, to.y + forth]];
    }
    else if (to.x == from.x)
    {
        // Between neighbours in a column: around their right side.
        ends = [[from.x + flowNodeWidth, from.y + back], [from.x + flowNodeWidth + 70, from.y + back],
            [to.x + flowNodeWidth + 70, to.y + back], [to.x + flowNodeWidth, to.y + back]];
    }
    else
    {
        double reach = (from.x - to.x - flowNodeWidth) / 2;
        ends = [[from.x, from.y + back], [from.x - reach, from.y + back],
            [to.x + flowNodeWidth + reach, to.y + back], [to.x + flowNodeWidth, to.y + back]];
    }
    enum steps = 24;
    auto points = new double[2][steps + 1];
    foreach (step, ref point; points)
    {
        double t = step / cast(double) steps;
        double u = 1 - t;
        foreach (axis; 0 .. 2)
        {
            point[axis] = u * u * u * ends[0][axis] + 3 * u * u * t * ends[1][axis] + 3 * u * t * t * ends[2][axis] +
                t * t * t * ends[3][axis];
        }
    }
    return points;
}

// --- Groups ---

private FlowGraph gatherGroups(const FlowGraph full, const string[] opened, bool openAll = false)
{
    string[] keys;
    size_t[][string] members;
    auto neighbours = new string[][](full.nodes.length);
    foreach (ref link; full.links)
    {
        neighbours[link.from] ~= ">" ~ full.nodes[link.to].id;
        neighbours[link.to] ~= "<" ~ full.nodes[link.from].id;
    }
    foreach (index, ref node; full.nodes)
    {
        if (node.kind == FlowNodeKind.start || node.kind == FlowNodeKind.session)
        {
            continue;
        }
        import std.algorithm.iteration : uniq;
        string key = node.kind.to!string ~ ":" ~ neighbours[index].sort.uniq.join(",");
        if (key !in members)
        {
            keys ~= key;
        }
        members[key] ~= index;
    }
    FlowGraph graph;
    graph.problems = full.problems.dup;
    auto place = new size_t[full.nodes.length];
    place[] = size_t.max;
    FlowNode[] groups;
    string[size_t] groupOf;
    foreach (key; keys)
    {
        size_t[] inside = members[key];
        bool alone = key.endsWith(":");
        if (inside.length <= (alone && full.nodes[inside[0]].kind == FlowNodeKind.script ? 1 : 3))
        {
            continue;
        }
        foreach (index; inside)
        {
            groupOf[index] = key;
        }
        if (openAll || opened.canFind(key))
        {
            continue;
        }
        FlowNode group;
        group.id = "group/" ~ key;
        group.kind = FlowNodeKind.group;
        group.group = key;
        group.count = inside.length;
        group.title = inside.length.to!string ~ (alone ? " other " : " ") ~ plural(full.nodes[inside[0]].kind);
        group.detail = alone ? (full.nodes[inside[0]].kind == FlowNodeKind.script ? "Click to list them" :
            "No way to them was found") : "Reached the same way";
        groups ~= group;
        foreach (index; inside)
        {
            place[index] = size_t.max - groups.length;
        }
    }
    foreach (index, ref node; full.nodes)
    {
        if (place[index] != size_t.max)
        {
            continue;
        }
        place[index] = graph.nodes.length;
        graph.nodes ~= node;
        graph.nodes[$ - 1].group = groupOf.get(index, null);
    }
    size_t first = graph.nodes.length;
    graph.nodes ~= groups;
    foreach (ref at; place)
    {
        if (at > size_t.max - 1 - groups.length)
        {
            at = first + (size_t.max - 1 - at);
        }
    }
    bool[string] known;
    foreach (ref link; full.links)
    {
        FlowLink moved = link;
        moved.from = place[link.from];
        moved.to = place[link.to];
        if (moved.from == moved.to)
        {
            continue;
        }
        string same = moved.from.to!string ~ ">" ~ moved.to.to!string ~ ":" ~ moved.trigger ~ ":" ~ moved.handler;
        if (same !in known)
        {
            known[same] = true;
            graph.links ~= moved;
        }
    }
    return graph;
}

private string plural(FlowNodeKind kind)
{
    final switch (kind)
    {
        case FlowNodeKind.start: return "starts";
        case FlowNodeKind.cutscene: return "cutscenes";
        case FlowNodeKind.session: return "states";
        case FlowNodeKind.screen: return "screens";
        case FlowNodeKind.page: return "pages";
        case FlowNodeKind.dialog: return "dialogs";
        case FlowNodeKind.domain: return "domains";
        case FlowNodeKind.script: return "scripts";
        case FlowNodeKind.group: return "groups";
    }
}

// --- Places ---

/// Puts each node in the column of its distance from the start, and orders the columns so that lines are short.
private void placeNodes(ref FlowGraph graph)
{
    size_t length = graph.nodes.length;
    if (length == 0)
    {
        return;
    }
    auto next = new size_t[][](length);
    auto before = new size_t[][](length);
    foreach (ref link; graph.links)
    {
        if (!next[link.from].canFind(link.to))
        {
            next[link.from] ~= link.to;
            before[link.to] ~= link.from;
        }
    }
    auto column = new int[length];
    column[] = -1;
    void spread(size_t from, int start)
    {
        size_t[] queue = [from];
        column[from] = start;
        for (size_t at; at < queue.length; ++at)
        {
            foreach (to; next[queue[at]])
            {
                if (column[to] < 0)
                {
                    column[to] = column[queue[at]] + 1;
                    queue ~= to;
                }
            }
        }
    }
    foreach (index, ref node; graph.nodes)
    {
        if (node.kind == FlowNodeKind.start)
        {
            spread(index, 0);
        }
    }
    // Parts that nothing leads to start one column before what they lead to.
    size_t[] loose;
    foreach (index; 0 .. length)
    {
        if (column[index] < 0 && next[index].length != 0 && !before[index].any!(from => column[from] < 0))
        {
            int reached = int.max;
            foreach (to; next[index])
            {
                reached = column[to] >= 0 && column[to] < reached ? column[to] : reached;
            }
            spread(index, reached == int.max || reached == 0 ? 1 : reached - 1);
        }
    }
    foreach (index; 0 .. length)
    {
        if (column[index] < 0 && next[index].length != 0)
        {
            spread(index, 1);
        }
        else if (column[index] < 0)
        {
            loose ~= index;
        }
    }
    size_t[][] columns;
    foreach (index; 0 .. length)
    {
        if (column[index] >= 0)
        {
            while (columns.length <= column[index])
            {
                columns ~= null;
            }
            columns[column[index]] ~= index;
        }
    }
    auto row = new double[length];
    row[] = 0;
    void number()
    {
        foreach (members; columns)
        {
            foreach (place, index; members)
            {
                row[index] = place - (members.length - 1.0) / 2;
            }
        }
    }
    number();
    foreach (round; 0 .. 6)
    {
        foreach (ref members; columns)
        {
            auto wanted = new double[length];
            foreach (index; members)
            {
                size_t[] near = before[index] ~ next[index];
                wanted[index] = near.length == 0 ? row[index] : near.map!(other => row[other]).sum / near.length;
            }
            import std.algorithm.mutation : SwapStrategy;
            members.sort!((a, b) => wanted[a] < wanted[b], SwapStrategy.stable);
        }
        number();
    }
    double least = 0;
    double most = 0;
    foreach (index; 0 .. length)
    {
        if (column[index] >= 0)
        {
            graph.nodes[index].x = column[index] * (flowNodeWidth + columnGap);
            graph.nodes[index].y = row[index] * (flowNodeHeight + rowGap);
            least = graph.nodes[index].y < least ? graph.nodes[index].y : least;
            most = graph.nodes[index].y > most ? graph.nodes[index].y : most;
        }
    }
    foreach (place, index; loose)
    {
        enum across = 6;
        graph.nodes[index].x = (place % across) * (flowNodeWidth + 40);
        graph.nodes[index].y = most + 2 * (flowNodeHeight + rowGap) + (place / across) * (flowNodeHeight + rowGap);
    }
    foreach (ref node; graph.nodes)
    {
        node.y -= least;
    }
}

// --- Reading the project ---

private struct FlowReader
{
    FlowGraph graph;
    const(shared(bool))* cancelled;
    bool followsScripts = true;
    private FlowNotes notes;
    private string projectRoot;
    private string sourceRoot;
    private size_t[string] places;

    private struct Screen
    {
        FlowScreenSource source;
        string relative;
        string[string] labels;
        string[] buttons;
        JSONValue[] actions;
    }

    private Screen[] screens;
    private string[string] inputLabels;
    private string[] inputActions;
    private string startState;
    private string[] menuDomains;
    private string[] gameplayDomains;
    private string[] staying;
    private string[] quoted;

    this(string projectRoot)
    {
        this.projectRoot = projectRoot.length == 0 ? null : buildNormalizedPath(absolutePath(projectRoot));
        sourceRoot = buildPath(this.projectRoot, "project", "game");
        notes = FlowNotes.load(sourceRoot);
    }

    void read()
    {
        JSONValue manifest;
        if (projectRoot.length == 0 || !readObject(buildPath(sourceRoot, "manifest.json"), manifest))
        {
            return;
        }
        string file = relative(buildPath(sourceRoot, "manifest.json"));
        bool inMenu;
        if (auto session = "session" in manifest)
        {
            if (session.type == JSONType.object)
            {
                auto flag = "startInMainMenu" in *session;
                inMenu = flag !is null && flag.type == JSONType.true_;
                menuDomains = texts(*session, "menuDomains");
                gameplayDomains = texts(*session, "gameplayDomains");
            }
        }
        startState = inMenu ? sessionMenu : sessionActive;
        size_t start = add(FlowNode("start", FlowNodeKind.start, text(manifest, "title", "Start"), "The game starts",
            file));
        size_t first = session(startState);
        cast(void) session(sessionActive);
        readCutscenes();
        readInput();
        collectQuoted();
        readScreens(manifest);
        foreach (domain; objects(manifest, "startupDomains"))
        {
            string identifier = text(domain, "identifier", null);
            FlowNode node;
            node.id = "domain/" ~ identifier;
            node.kind = FlowNodeKind.domain;
            node.title = text(domain, "name", identifier);
            bool game = gameplayDomains.canFind(identifier);
            node.detail = game ? "Gameplay domain" : menuDomains.canFind(identifier) ? "Menu domain" : "Domain";
            node.relative = file;
            size_t place = add(node);
            if (game || menuDomains.canFind(identifier))
            {
                link(FlowLink(session(game ? sessionActive : sessionMenu), place, null, FlowLinkSource.json, file));
            }
        }
        readActions();
        if (followsScripts)
        {
            readScripts(manifest);
        }
        // The game goes from the start through its opening cutscenes to the first state.
        size_t[] openings;
        foreach (ref known; graph.links)
        {
            if (known.from == start && graph.nodes[known.to].kind == FlowNodeKind.cutscene)
            {
                openings ~= known.to;
            }
        }
        foreach (opening; openings)
        {
            link(FlowLink(opening, first, "ends", FlowLinkSource.json, file));
        }
        if (openings.length == 0)
        {
            link(FlowLink(start, first, null, FlowLinkSource.json, file));
        }
        listButtons();
        dropFrames();
    }

    /// Tells each step which buttons it has.
    private void listButtons()
    {
        foreach (index, ref screen; screens)
        {
            size_t first = front(index);
            foreach (ref control; screen.source.controls)
            {
                if (control.isPage)
                {
                    size_t page = partOf(index, control.identifier);
                    graph.nodes[page].opensFirst = page == first;
                }
                if (control.isButton && screen.buttons.canFind(control.identifier))
                {
                    size_t place = holder(index, control.identifier);
                    graph.nodes[place].buttons ~= control.identifier;
                    graph.nodes[place].buttonLabels ~= label(index, control.identifier);
                }
            }
        }
    }

    /// Leaves out the screens that only hold their pages, because each page says which screen it is in.
    private void dropFrames()
    {
        auto linked = new bool[graph.nodes.length];
        foreach (ref known; graph.links)
        {
            linked[known.from] = true;
            linked[known.to] = true;
        }
        bool[string] paged;
        foreach (ref screen; screens)
        {
            if (screen.source.controls.any!(control => control.isPage))
            {
                paged["screen/" ~ screen.source.identifier] = true;
            }
        }
        FlowNode[] kept;
        auto place = new size_t[graph.nodes.length];
        foreach (index, ref node; graph.nodes)
        {
            place[index] = kept.length;
            if (linked[index] || node.id !in paged)
            {
                kept ~= node;
            }
        }
        graph.nodes = kept;
        foreach (ref known; graph.links)
        {
            known.from = place[known.from];
            known.to = place[known.to];
        }
    }

    // --- The graph ---

    private size_t add(FlowNode node)
    {
        if (auto known = node.id in places)
        {
            return *known;
        }
        places[node.id] = graph.nodes.length;
        graph.nodes ~= node;
        return graph.nodes.length - 1;
    }

    private void link(FlowLink link)
    {
        if (link.from == size_t.max || link.to == size_t.max || link.from == link.to)
        {
            return;
        }
        foreach (ref known; graph.links)
        {
            if (known.from == link.from && known.to == link.to && known.trigger == link.trigger &&
                (known.handler == link.handler || known.source != FlowLinkSource.unresolved))
            {
                return;
            }
        }
        graph.links ~= link;
    }

    private size_t session(string state)
    {
        string title = state == sessionMenu ? "Main menu" : state == sessionActive ? "Playing" :
            state == sessionPaused ? "Paused" : "Quit";
        string detail = state == sessionExit ? "The game closes" : "Session state";
        return add(FlowNode("session/" ~ state, FlowNodeKind.session, title, detail,
            relative(buildPath(sourceRoot, "manifest.json"))));
    }

    // --- JSON ---

    private string relative(string path) const
    {
        return relativePath(path, projectRoot).replace("\\", "/");
    }

    private bool readObject(string path, out JSONValue value)
    {
        if (!exists(path) || !isFile(path))
        {
            return false;
        }
        try
        {
            value = parseJSON(readText(path));
            return value.type == JSONType.object;
        }
        catch (Exception failure)
        {
            graph.problems ~= relative(path) ~ ": " ~ failure.msg;
            return false;
        }
    }

    private static string text(const JSONValue from, string key, string fallback)
    {
        auto value = key in from;
        return value !is null && value.type == JSONType.string && value.str.length != 0 ? value.str : fallback;
    }

    private static string[] texts(const JSONValue from, string key)
    {
        string[] values;
        auto found = key in from;
        if (found !is null && found.type == JSONType.array)
        {
            foreach (ref value; found.array)
            {
                if (value.type == JSONType.string)
                {
                    values ~= value.str;
                }
            }
        }
        return values;
    }

    private static JSONValue[] objects(JSONValue from, string key)
    {
        JSONValue[] values;
        auto found = key in from;
        if (found !is null && found.type == JSONType.array)
        {
            foreach (value; found.array)
            {
                if (value.type == JSONType.object)
                {
                    values ~= value;
                }
            }
        }
        return values;
    }

    /// The objects of the JSON files in a folder of the project, by path.
    private JSONValue[string] folder(string name)
    {
        JSONValue[string] found;
        string path = buildPath(sourceRoot, name);
        if (!exists(path) || !isDir(path))
        {
            return found;
        }
        foreach (file; dirEntries(path, "*.json", SpanMode.depth, false).map!(entry => entry.name.idup).array.sort)
        {
            JSONValue value;
            if (isFile(file) && readObject(file, value))
            {
                found[file] = value;
            }
        }
        return found;
    }

    private void readCutscenes()
    {
        string root = buildPath(sourceRoot, "cutscene");
        auto files = folder("cutscene");
        foreach (file; files.byKey.array.sort)
        {
            string name = stripExtension(relativePath(file, root)).replace("\\", "/");
            add(FlowNode("cutscene/" ~ name, FlowNodeKind.cutscene, title(name), "Cutscene", relative(file)));
        }
    }

    private void readInput()
    {
        auto files = folder("input");
        foreach (file; files.byKey.array.sort)
        {
            foreach (action; objects(files[file], "actions"))
            {
                string identifier = text(action, "identifier", null);
                if (identifier.length != 0 && identifier !in inputLabels)
                {
                    inputActions ~= identifier;
                    inputLabels[identifier] = text(action, "displayName", title(identifier));
                }
            }
            foreach (binding; objects(files[file], "bindings"))
            {
                string action = text(binding, "action", null);
                string key = text(binding, "primary", null);
                if (auto label = action in inputLabels)
                {
                    if (key.length != 0 && !(*label).canFind(" ("))
                    {
                        string name = key.startsWith("key.") ? key["key.".length .. $] : key.replace(".", " ");
                        *label = title(name) ~ " (" ~ *label ~ ")";
                    }
                }
            }
        }
    }

    /// The texts that scripts contain, which tell the pages of a screen from groups that are always there.
    private void collectQuoted()
    {
        foreach (script; findProjectScripts(projectRoot))
        {
            ScriptSyntax language;
            if (script.buildScript || script.embeddedDocument || !languageForPath(script.path, language) ||
                !reads(language))
            {
                continue;
            }
            try
            {
                foreach (token; tokenize(language, readText(script.path)))
                {
                    if (token.kind == ScriptToken.Kind.stringLiteral && token.text.length > 2 &&
                        token.text.length < 80)
                    {
                        quoted ~= token.text[1 .. $ - 1];
                    }
                }
            }
            catch (Exception failure)
            {
                graph.problems ~= script.relative ~ ": " ~ failure.msg;
            }
        }
        quoted = quoted.sort.array;
    }

    private static bool reads(const ScriptSyntax language)
    {
        return language.id == "d" || language.id == "javascript";
    }

    private void readScreens(JSONValue manifest)
    {
        string root = buildPath(sourceRoot, "ui");
        auto files = folder("ui");
        foreach (file; files.byKey.array.sort)
        {
            JSONValue definition = files[file];
            auto tree = "root" in definition;
            if (tree is null || tree.type != JSONType.object)
            {
                continue;
            }
            Screen screen;
            screen.relative = relative(file);
            string name = stripExtension(relativePath(file, root)).replace("\\", "/");
            screen.source.identifier = name;
            screen.actions = objects(definition, "actions");
            collectControls(*tree, null, screen);
            markPages(*tree, screen);
            correctPages(*tree, screen);
            foreach (ref action; screen.actions)
            {
                FlowStep step;
                step.kind = text(action, "kind", null);
                step.script = step.kind == "handler" ? text(action, "target", null) : null;
                step.handler = step.kind == "handler" ? text(action, "value", null) : null;
                foreach (ref control; screen.source.controls)
                {
                    if (control.identifier == controlOf(action))
                    {
                        if (step.kind == "handler")
                        {
                            graph.calls ~= callOf(control.identifier, step.script, step.handler);
                        }
                        control.steps ~= step;
                    }
                }
            }
            foreach (group; ["scriptHandlers", "handlers"])
            {
                foreach (entry; objects(definition, group))
                {
                    string event = text(entry, "triggerEvent", text(entry, "event", null));
                    // Moving the focus and editing values are no steps of the game.
                    if (event.startsWith("focus") || event.startsWith("text") || event.startsWith("value"))
                    {
                        continue;
                    }
                    screen.source.otherSteps[controlOf(entry)] ~= FlowStep("handler",
                        text(entry, "scriptIdentifier", text(entry, "script", null)),
                        text(entry, "handlerFunction", text(entry, "handler", null)));
                }
            }
            screens ~= screen;
            bool paged = screen.source.controls.any!(control => control.isPage);
            add(FlowNode("screen/" ~ name, FlowNodeKind.screen, title(text(definition, "displayName", name)),
                paged ? "Screen with pages" : "Screen", screen.relative));
            foreach (ref control; screen.source.controls)
            {
                if (control.isPage || control.isDialog)
                {
                    FlowNode node;
                    node.id = (control.isPage ? "page/" : "dialog/") ~ name ~ "/" ~ control.identifier;
                    node.kind = control.isPage ? FlowNodeKind.page : FlowNodeKind.dialog;
                    node.title = screen.labels.get(control.identifier, title(control.identifier));
                    node.detail = (control.isPage ? "Page of " : "Dialog of ") ~ name;
                    node.relative = screen.relative;
                    node.inferred = control.isPage;
                    add(node);
                }
            }
        }
        foreach (instance; objects(manifest, "startupInterfaces"))
        {
            string resource = text(instance, "interfaceIdentifier", null);
            size_t place = screenOf(resource);
            if (place == size_t.max)
            {
                graph.problems ~= "manifest.json: no file for the startup interface " ~ resource;
                continue;
            }
            screens[place].source.instances ~= text(instance, "instanceIdentifier",
                screens[place].source.identifier);
            auto shown = "visible" in instance;
            if (shown is null || shown.type != JSONType.false_)
            {
                screens[place].source.visible = true;
                FlowLink made = FlowLink(session(startState), front(place), null, FlowLinkSource.json,
                    relative(buildPath(sourceRoot, "manifest.json")), 0, null, null, startupNote);
                if (text(instance, "instanceIdentifier", null) == startupInstance)
                {
                    made.kind = startupLink;
                    made.target = resource;
                }
                link(made);
            }
        }
    }

    private static string controlOf(const JSONValue entry)
    {
        return text(entry, "controlIdentifier", text(entry, "control", null));
    }

    private static bool isContainer(string kind)
    {
        switch (kind)
        {
            case "row", "column", "pane", "scroll", "scrollView", "grid", "stack", "panel", "container": return true;
            default: return false;
        }
    }

    private static bool isInteractive(const JSONValue control)
    {
        switch (text(control, "kind", null))
        {
            case "button", "dropdown", "slider", "textField", "checkbox", "radioButton", "toggleSwitch", "collection":
                auto enabled = "enabled" in control;
                // A disabled button that is never named is only a picture.
                return enabled is null || enabled.type != JSONType.false_;
            default:
                return false;
        }
    }

    private static JSONValue[] childrenOf(JSONValue control)
    {
        return objects(control, "children");
    }

    private static bool holdsInteractive(JSONValue control)
    {
        foreach (child; childrenOf(control))
        {
            if (text(child, "kind", null) != "modal" && (isInteractive(child) || holdsInteractive(child)))
            {
                return true;
            }
        }
        return false;
    }

    private static bool isHidden(const JSONValue control)
    {
        auto visible = "visible" in control;
        return visible !is null && visible.type == JSONType.false_;
    }

    private void collectControls(JSONValue node, string page, ref Screen screen)
    {
        FlowControl control;
        control.identifier = text(node, "identifier", null);
        string kind = text(node, "kind", null);
        control.page = page;
        control.isDialog = kind == "modal";
        control.isButton = kind == "button" || kind == "toggleSwitch" || kind == "checkbox" || kind == "radioButton";
        control.visible = !isHidden(node);
        if (control.identifier.length != 0)
        {
            string label = text(node, "text", text(node, "accessibilityName", null));
            if (auto modal = "modal" in node)
            {
                label = modal.type == JSONType.object ? text(*modal, "title", label) : label;
            }
            if (label.length != 0)
            {
                screen.labels[control.identifier] = label;
            }
            screen.source.controls ~= control;
            if (kind == "button")
            {
                screen.buttons ~= control.identifier;
            }
        }
        foreach (child; childrenOf(node))
        {
            collectControls(child, control.isDialog ? control.identifier : page, screen);
        }
    }

    /// Finds the outermost group of siblings that hold controls and of which only some are shown at first.
    private void markPages(JSONValue root, ref Screen screen)
    {
        JSONValue[] level = [root];
        while (level.length != 0)
        {
            JSONValue[] below;
            foreach (node; level)
            {
                JSONValue[] hidden;
                JSONValue[] shown;
                foreach (child; childrenOf(node))
                {
                    string kind = text(child, "kind", null);
                    if (kind == "modal")
                    {
                        continue;
                    }
                    below ~= child;
                    string identifier = text(child, "identifier", null);
                    if (isContainer(kind) && identifier.length != 0 && holdsInteractive(child))
                    {
                        if (isHidden(child))
                        {
                            hidden ~= child;
                        }
                        else
                        {
                            shown ~= child;
                        }
                    }
                }
                if (hidden.length == 0)
                {
                    continue;
                }
                if (shown.length > 1)
                {
                    JSONValue[] switched;
                    foreach (child; shown)
                    {
                        if (isSwitched(text(child, "identifier", null), screen))
                        {
                            switched ~= child;
                        }
                    }
                    shown = switched;
                }
                if (hidden.length + shown.length < 2)
                {
                    continue;
                }
                foreach (child; shown ~ hidden)
                {
                    string identifier = text(child, "identifier", null);
                    bool[string] inside;
                    collectNames(child, inside);
                    foreach (ref control; screen.source.controls)
                    {
                        if (control.identifier == identifier)
                        {
                            control.isPage = true;
                        }
                        else if (control.identifier in inside && control.page.length == 0)
                        {
                            control.page = identifier;
                        }
                    }
                }
                return;
            }
            level = below;
        }
    }

    /// Applies what the author said about the pages that `markPages` found.
    private void correctPages(JSONValue root, ref Screen screen)
    {
        auto corrections = screen.source.identifier in notes.pages;
        if (corrections is null)
        {
            return;
        }
        foreach (ref control; screen.source.controls)
        {
            if (auto page = control.identifier in *corrections)
            {
                control.isPage = *page && !control.isDialog;
            }
        }
        void hold(JSONValue node, string page)
        {
            string identifier = text(node, "identifier", null);
            foreach (ref control; screen.source.controls)
            {
                if (identifier.length != 0 && control.identifier == identifier)
                {
                    control.page = page;
                    page = control.isPage || control.isDialog ? identifier : page;
                }
            }
            foreach (child; childrenOf(node))
            {
                hold(child, page);
            }
        }
        hold(root, null);
    }

    private static void collectNames(JSONValue node, ref bool[string] names)
    {
        foreach (child; childrenOf(node))
        {
            names[text(child, "identifier", null)] = true;
            collectNames(child, names);
        }
    }

    /// Whether an action or a script shows and hides the control.
    private bool isSwitched(string identifier, ref Screen screen) const
    {
        import std.range : assumeSorted;
        foreach (ref action; screen.actions)
        {
            if (text(action, "target", null) == identifier && text(action, "kind", null).endsWith("Control"))
            {
                return true;
            }
        }
        return !assumeSorted(quoted).equalRange(identifier).empty;
    }

    private size_t screenOf(string resource) const
    {
        string path = contentPath(sourceRoot, resource.startsWith("game://") ? resource["game://".length .. $] : resource);
        string name = path.length == 0 ? resource :
            stripExtension(relativePath(path, buildPath(sourceRoot, "ui"))).replace("\\", "/");
        foreach (index, ref screen; screens)
        {
            if (screen.source.identifier == name || screen.source.identifier == resource)
            {
                return index;
            }
        }
        return size_t.max;
    }

    /// The node of a screen, or of the page that it shows first.
    private size_t front(size_t screen) const
    {
        string name = screens[screen].source.identifier;
        foreach (ref control; screens[screen].source.controls)
        {
            if (control.isPage && control.visible)
            {
                return places["page/" ~ name ~ "/" ~ control.identifier];
            }
        }
        return places["screen/" ~ name];
    }

    /// The node that holds `control`.
    private size_t holder(size_t screen, string control) const
    {
        string name = screens[screen].source.identifier;
        foreach (ref candidate; screens[screen].source.controls)
        {
            if (candidate.identifier == control)
            {
                if (auto page = "page/" ~ name ~ "/" ~ candidate.page in places)
                {
                    return *page;
                }
                if (auto dialog = "dialog/" ~ name ~ "/" ~ (candidate.isDialog ? control : candidate.page) in places)
                {
                    return *dialog;
                }
            }
        }
        // A button beside the pages, such as one that is there on all of them.
        return front(screen);
    }

    private string label(size_t screen, string control) const
    {
        return screens[screen].labels.get(control, title(control));
    }

    private void readActions()
    {
        // `back` and `popOverlay` return to whatever opened the screen.
        size_t[][size_t] openers;
        foreach (index, ref screen; screens)
        {
            foreach (ref action; screen.actions)
            {
                string kind = text(action, "kind", null);
                if (kind == "showScreen" || kind == "pushOverlay")
                {
                    size_t target = screenOf(text(action, "screen", null));
                    if (target != size_t.max)
                    {
                        openers[target] ~= holder(index, controlOf(action));
                    }
                }
            }
        }
        foreach (index, ref screen; screens)
        {
            foreach (ref action; screen.actions)
            {
                string kind = text(action, "kind", null);
                string control = controlOf(action);
                size_t from = holder(index, control);
                FlowLink made = FlowLink(from, size_t.max, label(index, control), FlowLinkSource.json, screen.relative);
                made.control = control;
                made.kind = kind;
                made.target = text(action, kind == "showScreen" || kind == "pushOverlay" || kind == "popOverlay" ?
                    "screen" : "target", null);
                switch (kind)
                {
                    case "newGame", "continueGame", "resumeGame": made.to = session(sessionActive); break;
                    case "returnToMainMenu": made.to = session(sessionMenu); break;
                    case "pauseGame", "togglePause": made.to = session(sessionPaused); break;
                    case "quit": made.to = session(sessionExit); break;
                    case "showScreen", "pushOverlay":
                    {
                        string resource = text(action, "screen", null);
                        size_t target = screenOf(resource);
                        if (target == size_t.max)
                        {
                            made.to = missing(resource);
                            made.source = FlowLinkSource.unresolved;
                            made.note = "The project has no file for this screen";
                        }
                        else
                        {
                            made.to = front(target);
                            made.note = kind == "pushOverlay" ? "Opens over the screen" : null;
                        }
                        break;
                    }
                    case "back", "popOverlay":
                    {
                        size_t closed = index;
                        if (kind == "popOverlay" && text(action, "screen", null).length != 0)
                        {
                            closed = screenOf(text(action, "screen", null));
                        }
                        foreach (opener; openers.get(closed, null))
                        {
                            made.to = opener;
                            made.note = "Returns to what opened the screen";
                            link(made);
                        }
                        made.to = size_t.max;
                        break;
                    }
                    case "loadScene":
                    {
                        string target = text(action, "target", null);
                        made.to = menuDomains.canFind(target) ? session(sessionMenu) :
                            gameplayDomains.canFind(target) ? session(sessionActive) : missing(target);
                        if (!menuDomains.canFind(target) && !gameplayDomains.canFind(target))
                        {
                            made.source = FlowLinkSource.unresolved;
                            made.note = "The session of manifest.json has no such domain";
                        }
                        break;
                    }
                    case "showControl", "toggleControl":
                        made.to = partOf(index, text(action, "target", null));
                        break;
                    case "hideControl":
                    {
                        // Closing a dialog returns to what opened it.
                        size_t dialog = partOf(index, text(action, "target", null));
                        if (dialog != size_t.max && graph.nodes[dialog].kind == FlowNodeKind.dialog && dialog == from)
                        {
                            foreach (ref other; screen.actions)
                            {
                                if (["showControl", "toggleControl"].canFind(text(other, "kind", null)) &&
                                    text(other, "target", null) == text(action, "target", null))
                                {
                                    made.to = holder(index, controlOf(other));
                                    made.note = "Closes the dialog";
                                    link(made);
                                }
                            }
                        }
                        made.to = size_t.max;
                        break;
                    }
                    default: break;
                }
                link(made);
                if (kind == "togglePause")
                {
                    made.to = session(sessionActive);
                    link(made);
                }
            }
        }
    }

    /// The node of a page or dialog of a screen.
    private size_t partOf(size_t screen, string control) const
    {
        string name = screens[screen].source.identifier ~ "/" ~ control;
        auto page = "page/" ~ name in places;
        return page !is null ? *page : places.get("dialog/" ~ name, size_t.max);
    }

    private size_t missing(string name)
    {
        return add(FlowNode("missing/" ~ name, FlowNodeKind.screen, name.length == 0 ? "Nothing chosen" : name,
            "Not in the project"));
    }

    // --- Scripts ---

    private struct Work
    {
        FlowScriptSource script;
        size_t place;
        string shown;
        string reason;
        bool follows;
        ScriptMoves moves;
    }

    private void readScripts(JSONValue manifest)
    {
        string root = buildPath(sourceRoot, "script");
        auto files = folder("script");
        FlowScreenSource[] sources = screens.map!(screen => screen.source).array;
        string[] listed = texts(manifest, "scripts").map!(name => name[name.indexOf("@script:") < 0 ? 0 :
            name.indexOf("@script:") + "@script:".length .. $]).array;
        string[] known;
        Work[] works;
        foreach (file; files.byKey.array.sort)
        {
            JSONValue descriptor = files[file];
            string identifier = text(descriptor, "identifier", stripExtension(relativePath(file, root)).replace("\\", "/"));
            known ~= identifier;
            bool used = listed.canFind(identifier);
            FlowScriptSource script;
            script.identifier = identifier;
            script.handlers = texts(descriptor, "handlers");
            if (auto entries = "entryPoints" in descriptor)
            {
                if (entries.type == JSONType.object)
                {
                    script.initialize = text(*entries, "initialize", null);
                    script.update = text(*entries, "update", null);
                }
            }
            string reason;
            string shown;
            string[] candidates;
            findSources(descriptor, identifier, script, shown, reason, candidates);
            string detail = reason.length != 0 ? reason : used ? "Script" : "Script, not in manifest.json";
            size_t place = add(FlowNode("script/" ~ identifier, FlowNodeKind.script, identifier, detail, shown, 1));
            graph.nodes[place].candidates = candidates;
            // Handlers that a control names count even when the descriptor forgot them.
            foreach (ref screen; sources)
            {
                foreach (ref control; screen.controls)
                {
                    foreach (step; control.steps ~ screen.otherSteps.get(control.identifier, null))
                    {
                        if (step.script == identifier && !script.handlers.canFind(step.handler))
                        {
                            script.handlers ~= step.handler;
                        }
                    }
                }
            }
            works ~= Work(script, place, shown, reason, used && script.sources.length != 0);
        }
        foreach (ref work; works)
        {
            if (work.follows)
            {
                work.moves = findScriptMoves(work.script, sources, inputActions, startState, cancelled);
            }
        }
        string[] cut;
        foreach (ref work; works)
        {
            foreach (ref move; work.moves.moves)
            {
                addMove(move, work.script.identifier, work.place);
            }
            linkHandlers(work);
            if (work.moves.incomplete)
            {
                cut ~= work.script.identifier;
            }
        }
        if (cut.length != 0)
        {
            graph.problems ~= "Some ways may be missing, because these scripts are too long to follow completely: " ~
                cut.join(", ");
        }
        foreach (ref screen; screens)
        {
            foreach (ref control; screen.source.controls)
            {
                foreach (step; control.steps ~ screen.source.otherSteps.get(control.identifier, null))
                {
                    if (step.kind == "handler" && !known.canFind(step.script))
                    {
                        size_t place = add(FlowNode("script/" ~ step.script, FlowNodeKind.script,
                            step.script.length == 0 ? "No script chosen" : step.script, "Not in the project"));
                        link(FlowLink(holder(screenOf(screen.source.identifier), control.identifier), place,
                            label(screenOf(screen.source.identifier), control.identifier), FlowLinkSource.unresolved,
                            screen.relative, 0, step.script, step.handler, "The project has no such script"));
                    }
                }
            }
        }
    }

    /// Shows the handlers that no move came from: those that stay where they are, and those without an answer.
    private void linkHandlers(ref const Work work)
    {
        foreach (index, ref screen; screens)
        {
            foreach (ref control; screen.source.controls)
            {
                foreach (step; control.steps ~ screen.source.otherSteps.get(control.identifier, null))
                {
                    if (step.kind != "handler" || step.script != work.script.identifier || work.moves.moves.canFind!(
                        move => move.handler == step.handler && move.to.kind != FlowPlaceKind.unknown))
                    {
                        continue;
                    }
                    const spot = work.moves.handlers.get(step.handler, ScriptSpot(work.shown, 0));
                    FlowLink made = FlowLink(holder(index, control.identifier), work.place,
                        label(index, control.identifier), FlowLinkSource.script, spot.relative, spot.line,
                        step.script, step.handler, "Stays on the screen");
                    made.control = control.identifier;
                    if (!work.moves.staying.canFind(step.handler))
                    {
                        made.source = FlowLinkSource.unresolved;
                        made.note = work.reason.length != 0 ? work.reason :
                            step.handler in work.moves.handlers ? "The source does not say where this leads" :
                            "The script has no such function";
                    }
                    link(made);
                }
            }
        }
    }

    private void addMove(ref const ScriptMove move, string script, size_t scriptPlace)
    {
        if (move.to.kind == FlowPlaceKind.unknown)
        {
            return;
        }
        FlowLink made;
        made.from = move.from.kind == FlowPlaceKind.none ? scriptPlace : nodeOf(move.from);
        made.to = nodeOf(move.to);
        made.source = FlowLinkSource.script;
        made.relative = move.relative;
        made.line = move.line;
        made.script = script;
        made.handler = move.handler;
        final switch (move.trigger)
        {
            case FlowTriggerKind.script:
                made.trigger = move.handler.length != 0 ? move.handler : null;
                break;
            case FlowTriggerKind.control:
                size_t screen = screenOf(move.screen);
                made.control = move.name;
                made.trigger = screen == size_t.max ? move.name : label(screen, move.name);
                break;
            case FlowTriggerKind.input:
                made.trigger = inputLabels.get(move.name, move.name);
                break;
        }
        link(made);
    }

    private size_t nodeOf(const FlowPlace place)
    {
        final switch (place.kind)
        {
            case FlowPlaceKind.none, FlowPlaceKind.unknown: return size_t.max;
            case FlowPlaceKind.start: return places["start"];
            case FlowPlaceKind.session: return session(place.identifier);
            case FlowPlaceKind.screen:
            {
                size_t screen = screenOf(place.identifier);
                return screen == size_t.max ? size_t.max : front(screen);
            }
            case FlowPlaceKind.page: return places.get("page/" ~ place.screen ~ "/" ~ place.identifier, size_t.max);
            case FlowPlaceKind.dialog: return places.get("dialog/" ~ place.screen ~ "/" ~ place.identifier, size_t.max);
            case FlowPlaceKind.cutscene:
            {
                string name = place.identifier;
                ptrdiff_t at = name.indexOf("@cutscene:");
                name = at < 0 ? name : name[at + "@cutscene:".length .. $];
                return add(FlowNode("cutscene/" ~ name, FlowNodeKind.cutscene, name, "Not in the project"));
            }
        }
    }

    /// Finds the files that a script was written in: the file itself, or what a compiled script was built from.
    private void findSources(JSONValue descriptor, string identifier, ref FlowScriptSource script, out string shown,
        out string reason, out string[] candidates)
    {
        string resource = text(descriptor, "source", text(descriptor, "resource", null));
        resource = resource.startsWith("game://") ? resource["game://".length .. $] : resource;
        string path = contentPath(sourceRoot, resource.canFind("@script:") ? resource : "@script:" ~ resource);
        ScriptSyntax language;
        bool named = path.length != 0 && languageForPath(path, language);
        if (named && reads(language))
        {
            if (!exists(path))
            {
                reason = "The script file is missing";
                shown = path.length == 0 ? null : relative(path);
                return;
            }
            string[] paths = [path];
            closure(paths, script);
            shown = relative(path);
            return;
        }
        if (named && language.id != "webassembly")
        {
            shown = exists(path) ? relative(path) : null;
            reason = language.displayName ~ " is not read yet";
            return;
        }
        string stem = baseName(stripExtension(path.length == 0 ? identifier : path));
        string[] paths = builtFrom(stem, script.versions);
        if (paths.length == 0)
        {
            paths = namedLike(stem, script.handlers);
            candidates = paths.length > 1 ? paths.map!(path => relative(path)).array : null;
        }
        if (paths.length == 0)
        {
            reason = "The source of this compiled script was not found";
            return;
        }
        closure(paths, script);
        shown = entryFile(script, stem);
    }

    /// The file to open for a script: the one that declares its entry point, else the one that is named like it.
    private static string entryFile(const FlowScriptSource script, string stem)
    {
        foreach (source; script.sources)
        {
            if (stripExtension(baseName(source.relative)) == stem)
            {
                return source.relative;
            }
        }
        foreach (source; script.sources)
        {
            if (script.initialize.length != 0 && source.text.canFind(" " ~ script.initialize ~ "("))
            {
                return source.relative;
            }
        }
        return script.sources.length == 0 ? null : script.sources[0].relative;
    }

    private string[] allSources;
    private ScriptSource[string] readSources;
    private string[][string] importsOf;

    private string[] everySource()
    {
        if (allSources.length == 0)
        {
            string root = buildPath(sourceRoot, "script");
            if (exists(root) && isDir(root))
            {
                foreach (entry; dirEntries(root, "*.d", SpanMode.depth, false))
                {
                    allSources ~= buildNormalizedPath(entry.name);
                }
            }
            allSources.sort;
        }
        return allSources;
    }

    private bool source(string path, out ScriptSource read)
    {
        if (auto known = path in readSources)
        {
            read = *known;
            return true;
        }
        ScriptSyntax language;
        if (!languageForPath(path, language))
        {
            return false;
        }
        try
        {
            read = ScriptSource(relative(path), language, readText(path));
        }
        catch (Exception failure)
        {
            graph.problems ~= relative(path) ~ ": " ~ failure.msg;
            return false;
        }
        readSources[path] = read;
        importsOf[path] = parseScript(read, 0).imports;
        return true;
    }

    /// Adds the files and everything they import from the project.
    private void closure(string[] paths, ref FlowScriptSource script)
    {
        for (size_t at; at < paths.length && at < 200; ++at)
        {
            ScriptSource read;
            if (!source(paths[at], read))
            {
                continue;
            }
            script.sources ~= read;
            foreach (imported; importsOf[paths[at]])
            {
                string found = read.language.id == "d" ? moduleFile(imported, paths[at]) :
                    imported.startsWith(".") ? buildNormalizedPath(dirName(paths[at]),
                        imported.endsWith(".js") || imported.endsWith(".mjs") ? imported : imported ~ ".js") : null;
                if (found.length != 0 && exists(found) && !paths.canFind(found))
                {
                    paths ~= found;
                }
            }
        }
    }

    /// The file of a D module: the one beside the importing file, else the one closest to the script folder.
    private string moduleFile(string name, string from)
    {
        string wanted = "/" ~ name.replace(".", "/") ~ ".d";
        string best;
        foreach (path; everySource())
        {
            string slashed = path.replace("\\", "/");
            if (!slashed.endsWith(wanted) && !slashed.endsWith(wanted[0 .. $ - 2] ~ "/package.d"))
            {
                continue;
            }
            if (dirName(path) == dirName(from))
            {
                return path;
            }
            best = best.length == 0 || path.length < best.length ? path : best;
        }
        return best;
    }

    /// The D files that a build script compiles to `stem`, from the command that names both.
    private string[] builtFrom(string stem, out string[] versions)
    {
        string root = buildPath(sourceRoot, "script");
        string[] scripts = ["build.sh", "build.bat", "build.ps1"].map!(name => buildPath(projectRoot,
            scriptBuildFolder, name)).array;
        if (exists(root) && isDir(root))
        {
            foreach (pattern; ["*.sh", "*.bat", "*.ps1"])
            {
                scripts ~= dirEntries(root, pattern, SpanMode.depth, false).map!(entry => entry.name.idup).array;
            }
        }
        foreach (script; scripts)
        {
            if (!exists(script) || !isFile(script))
            {
                continue;
            }
            string content;
            try
            {
                content = readText(script).replace("\\\r\n", " ").replace("\\\n", " ").replace("^\r\n", " ").replace("`\n", " ");
            }
            catch (Exception)
            {
                continue;
            }
            foreach (line; content.splitLines)
            {
                string[] words = line.replace("\"", "").replace("'", "").replace("\\", "/").split;
                if (!words.any!(word => word == stem || baseName(word[word.indexOf('=') + 1 .. $]) == stem ~ ".wasm"))
                {
                    continue;
                }
                string[] found;
                versions = null;
                foreach (word; words)
                {
                    foreach (option; ["--d-version=", "-d-version=", "-version="])
                    {
                        if (word.startsWith(option))
                        {
                            versions ~= word[option.length .. $];
                        }
                    }
                    if (word.endsWith(".d"))
                    {
                        foreach (folder; [dirName(script), projectRoot])
                        {
                            string wanted = buildNormalizedPath(folder, word);
                            size_t before = found.length;
                            foreach (path; everySource())
                            {
                                if (dirName(path) == dirName(wanted) && globMatch(baseName(path), baseName(wanted)) &&
                                    !found.canFind(path))
                                {
                                    found ~= path;
                                }
                            }
                            if (found.length != before)
                            {
                                break;
                            }
                        }
                    }
                }
                if (found.length != 0)
                {
                    return found;
                }
            }
        }
        return null;
    }

    private string[] namedLike(string stem, const string[] handlers)
    {
        string[] found;
        foreach (path; everySource())
        {
            if (stripExtension(baseName(path)) == stem)
            {
                return [path];
            }
            if (baseName(dirName(path)) == stem)
            {
                found ~= path;
            }
        }
        if (found.length != 0 || handlers.length == 0)
        {
            return found;
        }
        foreach (path; everySource())
        {
            ScriptSource read;
            if (source(path, read) && discoverScriptFunctions(read.language, read.text).any!(made =>
                handlers.any!(handler => callbackFunction(handler) == made.name)))
            {
                found ~= path;
            }
        }
        return found;
    }
}

/// An identifier as words: `options-page` becomes `Options page`.
private string title(string identifier)
{
    if (identifier.length == 0)
    {
        return identifier;
    }
    string words = identifier.replace("-", " ").replace("_", " ");
    return words[0 .. 1].toUpper ~ words[1 .. $];
}
