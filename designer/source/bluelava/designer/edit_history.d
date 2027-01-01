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
            if (exists)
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
    private bool[string] assetPaths;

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
                error = "Asset references changed. Check the Assets page before restoring " ~ state.path;
                return false;
            }
        }
        return true;
    }

    /// Records an edit called `label` from the files as they were before it. The files are read
    /// again now for their state after it. Files the edit left alone are not kept, and an edit that
    /// changed nothing is not recorded. A new edit clears what could be redone.
    bool record(string label, const FileState[] before)
    {
        EditEntry entry;
        entry.label = label;
        foreach (state; before)
        {
            FileState now = FileState.capture(state.path);
            if (now.exists != state.exists || now.text != state.text)
            {
                entry.before ~= state;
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
        if (!matchesAssets(entry.after, error) || !apply(entry.before, error))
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
        if (!matchesAssets(entry.before, error) || !apply(entry.after, error))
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
