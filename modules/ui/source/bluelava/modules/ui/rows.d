// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Lists whose rows are described again and again, such as live values.
module bluelava.modules.ui.rows;

import bluelava.modules.ui.api;

/// One row of a list control. A `parent` of 0 is the top level.
struct UiRow
{
    ulong id;
    ulong parent;
    string text;
    uint flags;
}

/// A list control and the rows it shows. Only what changed reaches the control, so it keeps its scroll
/// position, selection and open branches.
struct UiRowList
{
    UiCapability ui;
    UiControlHandle control;
    UiRow[] shown;

    void show(UiRow[] rows)
    {
        size_t[ulong] wanted;
        foreach (index, row; rows)
            wanted[row.id] = index;
        UiRow[] kept;
        foreach (row; shown)
        {
            if (row.id in wanted)
                kept ~= row;
            else
                // A branch takes its rows with it.
                cast(void) ui.removeCollectionItem(control, row.id);
        }
        bool inOrder = kept.length <= rows.length;
        foreach (index, row; kept)
            inOrder = inOrder && rows[index].id == row.id && rows[index].parent == row.parent;
        if (!inOrder && !appendsPerParent(kept, rows))
        {
            foreach_reverse (row; kept)
                cast(void) ui.removeCollectionItem(control, row.id);
            kept = null;
        }
        UiRow[ulong] known;
        foreach (row; kept)
            known[row.id] = row;
        foreach (row; rows)
        {
            UiCollectionItem item;
            item.id = row.id;
            item.parentId = row.parent;
            item.value = row.id;
            item.text = row.text;
            item.flags = row.flags;
            auto before = row.id in known;
            if (before is null)
            {
                cast(void) ui.insertCollectionItem(control, item);
                if ((row.flags & UiCollectionItemFlag.branch) != 0)
                    cast(void) ui.expandCollectionItem(control, row.id, true);
            }
            else if (*before != row)
                cast(void) ui.updateCollectionItem(control, item);
        }
        shown = rows;
    }

    /// Whether adding the new rows at the end of their branches gives the wanted order.
    static bool appendsPerParent(const UiRow[] kept, const UiRow[] rows)
    {
        ulong[][ulong] before, after;
        foreach (row; kept)
            before[row.parent] ~= row.id;
        foreach (row; rows)
            after[row.parent] ~= row.id;
        foreach (parent, children; before)
        {
            auto now = parent in after;
            if (now is null || now.length < children.length || (*now)[0 .. children.length] != children)
                return false;
        }
        return true;
    }
}
