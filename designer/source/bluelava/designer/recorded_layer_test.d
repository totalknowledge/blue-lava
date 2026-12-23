// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.recorded_layer_test;

import bluelava.designer.recorded_layer;
import bluelava.modules.graphics.api : GraphicsExtent;
import bluelava.sulfur.native;

private enum GraphicsExtent extent = GraphicsExtent(96, 64);

private ubyte[] pixels(sulfur_graphics_target* target, double scale)
{
    auto result = new ubyte[cast(size_t) (extent.width * scale) * cast(size_t) (extent.height * scale) * 4];
    assert(sulfur_graphics_target_read_rgba8(target, result.ptr, result.length) == SULFUR_STATUS_SUCCESS);
    return result;
}

private void checkReplay(double scale)
{
    sulfur_graphics_context* graphics;
    assert(sulfur_graphics_context_create(&graphics) == SULFUR_STATUS_SUCCESS);
    scope (exit) assert(sulfur_graphics_context_destroy(graphics) == SULFUR_STATUS_SUCCESS);
    sulfur_graphics_target* target;
    assert(sulfur_graphics_offscreen_target_create(graphics, cast(uint) (extent.width * scale),
        cast(uint) (extent.height * scale), &target) == SULFUR_STATUS_SUCCESS);
    scope (exit) sulfur_graphics_target_destroy(target);

    static struct Key
    {
        float offset;
    }
    RecordedLayer!Key layer;
    scope (exit) layer.release();
    int drawings;

    ubyte[] frame(float offset)
    {
        assert(sulfur_graphics_begin(target, extent.width, extent.height, cast(float) scale) ==
            SULFUR_STATUS_SUCCESS);
        assert(sulfur_graphics_clear(target, sulfur_graphics_color(0, 0, 0.5f, 1)) == SULFUR_STATUS_SUCCESS);
        assert(layer.draw(graphics, target, extent, scale, Key(offset), (sulfur_graphics_target* recording) {
            ++drawings;
            assert(sulfur_graphics_set_orthographic(recording, 0, extent.width, 0, extent.height) ==
                SULFUR_STATUS_SUCCESS);
            assert(sulfur_graphics_set_clip_mapped(recording, 8, 8, 80, 48) == SULFUR_STATUS_SUCCESS);
            assert(sulfur_graphics_fill_rect(recording, offset, 4, 30, 30, sulfur_graphics_color(1, 0, 0, 0.5f)) ==
                SULFUR_STATUS_SUCCESS);
            assert(sulfur_graphics_stroke_line(recording, 5, 60, 90, 6, 1.5f,
                sulfur_graphics_color(0, 1, 0, 0.8f)) == SULFUR_STATUS_SUCCESS);
            assert(sulfur_graphics_stroke_rect(recording, 40, 20, 30, 20, 1,
                sulfur_graphics_color(1, 1, 1, 0.3f)) == SULFUR_STATUS_SUCCESS);
            assert(sulfur_graphics_draw_text(recording, "Grid", 12, 50, 14, 60,
                sulfur_graphics_color(1, 1, 0, 1)) == SULFUR_STATUS_SUCCESS);
        }) == SULFUR_STATUS_SUCCESS);
        assert(sulfur_graphics_set_orthographic(target, 0, extent.width, 0, extent.height) ==
            SULFUR_STATUS_SUCCESS);
        assert(sulfur_graphics_set_clip_mapped(target, 0, 0, extent.width, extent.height) == SULFUR_STATUS_SUCCESS);
        assert(sulfur_graphics_fill_rect(target, 0, 0, 6, 6, sulfur_graphics_color(1, 1, 1, 1)) ==
            SULFUR_STATUS_SUCCESS);
        assert(sulfur_graphics_end(target) == SULFUR_STATUS_SUCCESS);
        return pixels(target, scale);
    }

    const direct = frame(10);
    assert(drawings == 1 && !layer.recorded());
    assert(frame(10) == direct, "the first replay differs from drawing directly");
    assert(drawings == 2 && layer.recorded());
    assert(frame(10) == direct, "a later replay differs from drawing directly");
    assert(drawings == 2);

    const moved = frame(20);
    assert(drawings == 3 && !layer.recorded());
    assert(moved != direct);
    assert(frame(20) == moved);
    assert(frame(10) == direct);
}

unittest
{
    checkReplay(1);
    checkReplay(2);
}
