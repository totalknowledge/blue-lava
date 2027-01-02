// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// Undo and redo for the Designer's editors. Entries store complete file revisions
/// or, for room strokes, reversible line patches. Both restore formatting byte for byte.
module bluelava.designer.edit_history;

import std.file : exists, isFile, read, readText, remove, write;

/// The text of one file at one moment, or that it did not exist.
struct FileState
{
    string path;
    bool exists;
    string text;

    // For room strokes keep only changed entity lines and runs copied from
    // the opposite revision. Strings in the patch must not pin the entire file.
    private struct Run
    {
        size_t start, count;
        string inserted;
    }
    private Run[] runs;
    private size_t expectedHash;
    private bool patched;

    private void compact(string source)
    {
        import std.array : split;
        auto original = source.split("
");
        auto target = text.split("
");
        // Repeated JSON punctuation and properties must stay in the same run
        // as their entity. Only look up a new source position after a mismatch.
        size_t prefix;
        while (prefix < original.length && prefix < target.length && original[prefix] == target[prefix])
            ++prefix;
        size_t suffix;
        while (suffix < original.length - prefix && suffix < target.length - prefix &&
            original[$ - suffix - 1] == target[$ - suffix - 1])
            ++suffix;
        if (prefix)
            runs ~= Run(0, prefix);
        size_t[string] indices;
        foreach (i; prefix .. original.length - suffix)
            indices[original[i]] = i;
        size_t next = prefix;
        foreach (line; target[prefix .. $ - suffix])
        {
            if (next >= original.length - suffix || original[next] != line)
            {
                auto found = line in indices;
                if (!found)
                {
                    runs ~= Run(0, 0, line.idup);
                    continue;
                }
                next = *found;
            }
            if (runs.length && runs[$-1].count && runs[$-1].start + runs[$-1].count == next)
                runs[$-1].count++;
            else
                runs ~= Run(next, 1);
            ++next;
        }
        if (suffix)
            runs ~= Run(original.length - suffix, suffix);
        expectedHash = hashOf(source);
        patched = true;
        text = null;
    }

    /// The file at `path` as it is now.
    static FileState capture(string path)
    {
        FileState state;
        state.path = path;
        try
        {
            if (path.length != 0 && .exists(path) && isFile(path))
            {
                state.text = cast(string) read(path);
                state.exists = true;
            }
        }
        catch (Exception)
        {
            state.exists = false;
        }
        return state;
    }

    /// The text that restoring this state writes. A patched state needs the file as the opposite revision left it.
    string content() const
    {
        import std.array : split, join;
        if (!patched)
            return text;
        auto source = readText(path);
        if (hashOf(source) != expectedHash)
            throw new Exception("the file changed outside the editor.");
        auto lines = source.split("\n");
        string[] restored;
        foreach (run; runs)
            if (run.count)
                restored ~= lines[run.start .. run.start + run.count];
            else
                restored ~= run.inserted;
        return restored.join("\n");
    }

    /// Puts the file back the way this state has it: its text, or no file.
    bool restore(out string error) const
    {
        try
        {
            if (exists)
            {
                write(path, content());
            }
            else if (.exists(path))
            {
                remove(path);
            }
            return true;
        }
        catch (Exception ex)
        {
            error = "Could not restore " ~ path ~ ": " ~ ex.msg;
            return false;
        }
    }
}

/// The files as they are now, one state for each path.
FileState[] captureFiles(const(string)[] paths)
{
    FileState[] states;
    foreach (path; paths)
    {
        bool seen;
        foreach (state; states)
        {
            seen = seen || state.path == path;
        }
        if (!seen && path.length != 0)
        {
            states ~= FileState.capture(path);
        }
    }
    return states;
}

/// One undoable edit: what it is called, and the files it changed before and after it.
struct EditEntry
{
    string label;
    FileState[] before;
    FileState[] after;
    /// Counts the edits of all histories, so that the latest of several can be found.
    ulong order;
    /// Made in the Flow Editor, whose page undoes its edits of every file.
    bool flow;
}

/// The undo and redo stacks of one open file or editor.
final class EditHistory
{
    /// The most edits kept for undo; older ones are dropped.
    enum size_t limit = 200;

    private EditEntry[] undoStack;
    private EditEntry[] redoStack;
    private bool[string] assetPaths;
    bool delegate(const FileState[] states, out string error) canRestore;

    /// A different editor may have moved a resource since this snapshot was made.
    /// Retain the history so it is usable again after the move is undone.
    void protectAssetPath(string path)
    {
        import std.path : buildNormalizedPath;
        assetPaths[buildNormalizedPath(path)] = true;
    }

    private bool matchesAssets(const FileState[] expected, out string error)
    {
        import std.path : buildNormalizedPath;
        if (!assetPaths.length) return true;
        foreach (state; expected)
        {
            if (buildNormalizedPath(state.path) !in assetPaths) continue;
            auto now = FileState.capture(state.path);
            if (now.exists != state.exists || now.text != state.text)
            {
                error = "Asset references changed. Check the entity references before restoring " ~ state.path;
                return false;
            }
        }
        return true;
    }

    /// The files that the next undo, or redo, writes.
    const(string)[] nextPaths(bool backward) const
    {
        const stack = backward ? undoStack : redoStack;
        string[] paths;
        if (stack.length)
            foreach (state; stack[$ - 1].before)
                paths ~= state.path;
        return paths;
    }

    /// Records an edit called `label` from the files as they were before it. The files are read
    /// again now for their state after it. Files the edit left alone are not kept, and an edit that
    /// changed nothing is not recorded. A new edit clears what could be redone.
    void recordStroke(string label, const FileState[] before)
    {
        record(label, before, true);
    }

    bool record(string label, const FileState[] before, bool compact = false, bool flow = false)
    {
        import std.path : buildNormalizedPath;
        static ulong edits;
        EditEntry entry;
        entry.order = ++edits;
        entry.flow = flow;
        entry.label = label;
        foreach (state; before)
        {
            FileState now = FileState.capture(state.path);
            if (now.exists != state.exists || now.text != state.text)
            {
                entry.before ~= FileState(state.path, state.exists, state.text);
                entry.after ~= now;
                // Protected files are compared with their whole text.
                if (compact && state.exists && now.exists && buildNormalizedPath(state.path) !in assetPaths)
                {
                    entry.before[$-1].compact(now.text);
                    entry.after[$-1].compact(state.text);
                }
            }
        }
        if (entry.before.length == 0)
        {
            return false;
        }
        undoStack ~= entry;
        if (undoStack.length > limit)
        {
            undoStack = undoStack[$ - limit .. $].dup;
        }
        redoStack = null;
        return true;
    }

    bool canUndo() const
    {
        return undoStack.length != 0;
    }

    bool canRedo() const
    {
        return redoStack.length != 0;
    }

    /// What the next undo would undo, or null.
    string undoLabel() const
    {
        return undoStack.length == 0 ? null : undoStack[$ - 1].label;
    }

    /// What the next redo would redo, or null.
    string redoLabel() const
    {
        return redoStack.length == 0 ? null : redoStack[$ - 1].label;
    }

    /// Writes back the files as they were before the latest edit. False, with `error`, when there is
    /// nothing to undo or a file could not be written.
    bool undo(out string label, out string error)
    {
        if (undoStack.length == 0)
        {
            error = "Nothing to undo.";
            return false;
        }
        EditEntry entry = undoStack[$ - 1];
        if (!matchesAssets(entry.after, error) ||
            (canRestore !is null && !canRestore(entry.before, error)) || !apply(entry.before, error))
        {
            return false;
        }
        undoStack = undoStack[0 .. $ - 1];
        redoStack ~= entry;
        label = entry.label;
        return true;
    }

    /// Writes again the files as the latest undone edit left them.
    bool redo(out string label, out string error)
    {
        if (redoStack.length == 0)
        {
            error = "Nothing to redo.";
            return false;
        }
        EditEntry entry = redoStack[$ - 1];
        if (!matchesAssets(entry.before, error) ||
            (canRestore !is null && !canRestore(entry.after, error)) || !apply(entry.after, error))
        {
            return false;
        }
        redoStack = redoStack[0 .. $ - 1];
        undoStack ~= entry;
        label = entry.label;
        return true;
    }

    /// The place of the next undo or redo among the edits of all histories when it is one of the Flow
    /// Editor and the files are as it left them, or 0.
    ulong flowStep(bool backward) const
    {
        const stack = backward ? undoStack : redoStack;
        if (stack.length == 0 || !stack[$ - 1].flow)
        {
            return 0;
        }
        foreach (state; backward ? stack[$ - 1].after : stack[$ - 1].before)
        {
            auto now = FileState.capture(state.path);
            if (now.exists != state.exists || now.text != state.text)
            {
                return 0;
            }
        }
        return stack[$ - 1].order;
    }

    void clearRedo()
    {
        redoStack = null;
    }

    void clear()
    {
        undoStack = null;
        redoStack = null;
    }

    private static bool apply(const FileState[] states, out string error)
    {
        foreach (state; states)
        {
            if (!state.restore(error))
            {
                return false;
            }
        }
        return true;
    }
}

unittest
{
    import std.file : tempDir;
    import std.path : buildPath;
    import std.uuid : randomUUID;
    import std.conv : to;
    auto path = buildPath(tempDir, randomUUID().to!string);
    string a = "header\r\nitem1\nitem2\nfooter\n";
    string b = "header\r\nitem2\nitem3\nfooter\n";
    write(path, a);
    scope(exit) remove(path);
    auto history = new EditHistory;
    auto before = captureFiles([path]);
    write(path, b);
    history.recordStroke("paint", before);
    string label, error;
    assert(history.undo(label, error) && readText(path) == a);
    assert(history.redo(label, error) && readText(path) == b);
}

unittest
{
    import std.array : replicate;
    string repeated = "  {\n    \"type\": \"wall\"\n  },\n".replicate(500);
    FileState revision;
    revision.text = repeated ~ "new tile\n" ~ repeated;
    revision.compact(repeated ~ "old tile\n" ~ repeated);
    assert(revision.runs.length == 3 && revision.runs[1].inserted == "new tile");
}
