//! Where the image viewer's canvas sits inside its pane (Kore `ImageRenderer.swift:21-25`): 24 at the sides and the top,
//! 68 at the bottom so the floating toolbar (16 up, 28 + 2 x 6 tall) never lies over the picture.
const std = @import("std");
const look = @import("../ui/look.zig");

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };

pub fn canvas(pane_w: f64, pane_h: f64) Rect {
    const v = look.viewer;
    return .{ .x = v.canvas_side, .y = v.canvas_top, .w = @max(0, pane_w - 2 * v.canvas_side), .h = @max(0, pane_h - v.canvas_top - v.canvas_bottom) };
}

test "the canvas keeps 24 at the sides and top and 68 at the bottom" {
    const r = canvas(800, 600);
    try std.testing.expectEqual(@as(f64, 24), r.x);
    try std.testing.expectEqual(@as(f64, 24), r.y);
    try std.testing.expectEqual(@as(f64, 752), r.w);
    try std.testing.expectEqual(@as(f64, 600 - 24 - 68), r.h);
    // the toolbar (16 + 40 tall) sits inside the bottom margin
    try std.testing.expect(16 + 40 <= look.viewer.canvas_bottom);
}

test "a pane smaller than the margins gives an empty canvas, never a negative one" {
    const r = canvas(30, 50);
    try std.testing.expectEqual(@as(f64, 0), r.w);
    try std.testing.expectEqual(@as(f64, 0), r.h);
}
