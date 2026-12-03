//! The rounded well behind a code block in Markdown and notebook cells (the reference design `CodeWell`, `MarkdownView` code block:
//! `Theme.codeBlock` in a `Radius.chip` rectangle with `Inset.codeBlock` 8 on every side). The text view lays the text
//! out indented by the inset; this is the rectangle drawn behind it, from the first and last line's used rects.
const std = @import("std");

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };

/// `left` is where the block starts from the text container's left edge (a notebook's gutter, a quote's indent);
/// `top` and `bottom` are the first line's top and the last line's bottom as the layout manager reports them.
pub fn box(origin_x: f64, origin_y: f64, container_w: f64, pad: f64, left: f64, top: f64, bottom: f64, inset: f64) Rect {
    return .{
        .x = origin_x + pad + left,
        .y = origin_y + top - inset,
        .w = @max(0, container_w - 2 * pad - left),
        .h = @max(0, bottom - top) + 2 * inset,
    };
}

test "the well is the column less its left offset, 8 above and below the lines" {
    const r = box(28, 28, 600, 5, 36, 100, 160, 8);
    try std.testing.expectEqual(@as(f64, 28 + 5 + 36), r.x);
    try std.testing.expectEqual(@as(f64, 28 + 100 - 8), r.y);
    try std.testing.expectEqual(@as(f64, 600 - 10 - 36), r.w);
    try std.testing.expectEqual(@as(f64, 60 + 16), r.h);
    try std.testing.expectEqual(@as(f64, 0), box(0, 0, 20, 5, 36, 0, 10, 8).w);
}
