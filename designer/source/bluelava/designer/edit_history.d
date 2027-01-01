// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// Undo and redo for the Designer's editors. Every edit the Designer makes is a write of whole
/// project files, so a history entry keeps the text of each file it changed from just before and
/// just after the edit. Undoing writes the earlier text back byte for byte, which keeps each
/// file's member order and formatting exactly as it was.
module bluelava.designer.edit_history;

import std.file : exists, isFile, readText, remove, write;

/// The text of one file at one moment, or that it did not exist.
struct FileState
{
    string path;
    bool exists;
    string text;

    // Room prefabs have one entity per line. Keep separate edits for distant
    // changes so erasing two walls does not retain the entire room between them.
    struct Splice
    {
        size_t offset, removed;
        string inserted;
    }
    Splice[] changes;
    ulong expected;

    private static ulong fingerprint(string value)
    {
        ulong hash = 14695981039346656037UL;
        foreach (char c; value) hash = (hash ^ c) * 1099511628211UL;
        return hash;
    }

    static FileState delta(string path, string from, string to)
    {
        import std.string : lineSplitter;
        import std.typecons : Yes;
        FileState result = FileState(path,true);
        result.expected = fingerprint(from);
        size_t[string] locations;
        size_t offset;
        foreach (line; from.lineSplitter!(Yes.keepTerminator))
        {
            locations[line] = offset;
            offset += line.length;
        }
        size_t oldStart, newStart;
        void appendChange(size_t oldEnd, size_t newEnd)
        {
            if (oldStart != oldEnd || newStart != newEnd)
                result.changes ~= Splice(oldStart,oldEnd-oldStart,to[newStart..newEnd].idup);
        }
        offset = 0;
        foreach (line; to.lineSplitter!(Yes.keepTerminator))
        {
            auto match = line in locations;
            if (match && *match >= oldStart)
            {
                appendChange(*match,offset);
                oldStart = *match + line.length;
                newStart = offset + line.length;
            }
            offset += line.length;
        }
        appendChange(from.length,to.length);
        return result;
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
                state.text = readText(path);
                state.exists = true;
            }
        }
        catch (Exception)
        {
            state.exists = false;
        }
        return state;
    }

    /// Puts the file back the way this state has it: its text, or no file.
    bool restore(out string error) const
    {
        try
        {
            if (changes.length)
            {
                auto current = readText(path);
                if (fingerprint(current) != expected)
                {
                    error = "File changed outside the editor: " ~ path;
                    return false;
                }
                import std.array : appender;
                auto output = appender!string;
                size_t start;
                foreach (change; changes)
                {
                    output.put(current[start..change.offset]);
                    output.put(change.inserted);
                    start = change.offset + change.removed;
                }
                output.put(current[start..$]);
                write(path,output.data);
            }
            else if (exists)
            {
                write(path, text);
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
}

/// The undo and redo stacks of one open file or editor.
final class EditHistory
{
    /// The most edits kept for undo; older ones are dropped.
    enum size_t limit = 200;

    private EditEntry[] undoStack;
    private EditEntry[] redoStack;

    /// Records an edit called `label` from the files as they were before it. The files are read
    /// again now for their state after it. Files the edit left alone are not kept, and an edit that
    /// changed nothing is not recorded. A new edit clears what could be redone.
    bool record(string label, const FileState[] before, bool compact = false)
    {
        EditEntry entry;
        entry.label = label;
        foreach (state; before)
        {
            FileState now = FileState.capture(state.path);
            if (now.exists != state.exists || now.text != state.text)
            {
                if (compact && state.exists && now.exists && state.path == before[0].path)
                {
                    entry.before ~= FileState.delta(state.path,now.text,state.text);
                    entry.after ~= FileState.delta(state.path,state.text,now.text);
                    continue;
                }
                entry.before ~= FileState(state.path,state.exists,state.text);
                entry.after ~= now;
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
        if (!apply(entry.before, error))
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
        if (!apply(entry.after, error))
        {
            return false;
        }
        redoStack = redoStack[0 .. $ - 1];
        undoStack ~= entry;
        label = entry.label;
        return true;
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
