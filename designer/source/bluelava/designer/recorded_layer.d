// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.recorded_layer;

import bluelava.modules.graphics.api : GraphicsExtent;
import bluelava.sulfur.native;

/// Part of a Designer drawing that often stays the same between frames. A key describes everything
/// the drawing depends on. The first draw with a new key goes straight to the target. The second
/// records a Sulfur command list, which later draws with that key replay in one call. A drawing that
/// changes every frame is therefore never recorded.
///
/// The drawing sets its own mapping and clip and must not draw another target's texture, because a
/// command list keeps its textures in use and Sulfur does not render into a target in use.
struct RecordedLayer(Key)
{
    private sulfur_graphics_command_list* list;
    private Key drawnKey;
    private bool drawn;
    private bool refused;

    @disable this(this);

    /// `extent` and `scale` are those of the frame open on `target`. When recording fails, this draws
    /// directly, returns the failure once and does not record again until the key changes.
    sulfur_status draw(sulfur_graphics_context* graphics, sulfur_graphics_target* target, GraphicsExtent extent,
        double scale, Key key, scope void delegate(sulfur_graphics_target*) drawing)
    {
        if (!drawn || drawnKey != key)
        {
            release();
            drawnKey = key;
            drawn = true;
            drawing(target);
            return SULFUR_STATUS_SUCCESS;
        }
        if (refused)
        {
            drawing(target);
            return SULFUR_STATUS_SUCCESS;
        }
        if (list is null)
        {
            const status = record(graphics, extent, scale, drawing);
            if (status != SULFUR_STATUS_SUCCESS)
            {
                refused = true;
                drawing(target);
                return status;
            }
        }
        return sulfur_graphics_command_list_replay(target, list);
    }

    bool recorded() const
    {
        return list !is null;
    }

    void release()
    {
        sulfur_graphics_command_list_destroy(list);
        list = null;
        drawn = false;
        refused = false;
    }

    private sulfur_status record(sulfur_graphics_context* graphics, GraphicsExtent extent, double scale,
        scope void delegate(sulfur_graphics_target*) drawing)
    {
        sulfur_graphics_target* recorder;
        sulfur_status status = sulfur_graphics_offscreen_target_create(graphics,
            cast(uint) (extent.width * scale + 0.5), cast(uint) (extent.height * scale + 0.5), &recorder);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        scope (exit) sulfur_graphics_target_destroy(recorder);
        status = sulfur_graphics_begin(recorder, extent.width, extent.height, cast(float) scale);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        drawing(recorder);
        status = sulfur_graphics_command_list_capture(recorder, &list);
        const ended = sulfur_graphics_end(recorder);
        const waited = sulfur_graphics_target_wait(recorder);
        if (status == SULFUR_STATUS_SUCCESS)
            status = ended != SULFUR_STATUS_SUCCESS ? ended : waited;
        if (status != SULFUR_STATUS_SUCCESS)
        {
            sulfur_graphics_command_list_destroy(list);
            list = null;
        }
        return status;
    }
}
