//! The path row's crumb placement (Kore FileEditorView.swift:113-190): each crumb is a box, the next one
//! follows after a chevron's room. When the row is too short the file name (the last crumb) keeps its
//! width and the folders before it give way from the left, each cut at the head.
const std = @import("std");

pub const Slot = struct { x: f64 = 0, w: f64 = 0, shown: bool = false };

/// Fill `out[0..box.len]` with the placement of crumbs whose full box widths are `box`, starting at `x0`
/// with `room` points available and `sep` between boxes. A folder squeezed below `min_w` is dropped.
pub fn place(out: []Slot, box: []const f64, x0: f64, room: f64, sep: f64, min_w: f64) void {
    const n = box.len;
    var left = @max(room, 0);
    var i = n;
    while (i > 0) {
        i -= 1;
        out[i] = .{};
        const last = i + 1 == n;
        const need = box[i] + if (last) 0 else sep;
        if (left >= need) {
            out[i] = .{ .w = box[i], .shown = true };
            left -= need;
        } else if (last) {
            out[i] = .{ .w = left, .shown = left > 0 };
            left = 0;
        } else if (left - sep >= min_w) {
            out[i] = .{ .w = left - sep, .shown = true };
            left = 0;
        } else left = 0;
    }
    var x = x0;
    for (out[0..n]) |*s| {
        if (!s.shown) continue;
        s.x = x;
        x += s.w + sep;
    }
}

test "crumbs that fit keep their widths" {
    var out: [3]Slot = undefined;
    place(&out, &.{ 30, 40, 50 }, 12, 300, 16, 24);
    try std.testing.expectEqual(@as(f64, 12), out[0].x);
    try std.testing.expectEqual(@as(f64, 58), out[1].x);
    try std.testing.expectEqual(@as(f64, 114), out[2].x);
    try std.testing.expect(out[0].shown and out[1].shown and out[2].shown);
}

test "a long path keeps the file name whole and squeezes the folders from the left" {
    var out: [3]Slot = undefined;
    place(&out, &.{ 100, 100, 60 }, 0, 200, 16, 24);
    try std.testing.expect(out[2].shown);
    try std.testing.expectEqual(@as(f64, 60), out[2].w);
    // 200 - 60 - 16 = 124 left: the parent (100 + 16) fits, 8 left cannot hold the first.
    try std.testing.expect(out[1].shown and out[1].w == 100);
    try std.testing.expect(!out[0].shown);
}

test "a squeezed folder is cut, never the file name" {
    var out: [2]Slot = undefined;
    place(&out, &.{ 100, 60 }, 0, 120, 16, 24);
    try std.testing.expectEqual(@as(f64, 60), out[1].w);
    try std.testing.expectEqual(@as(f64, 44), out[0].w);
    try std.testing.expectEqual(@as(f64, 60), out[1].x);
}

test "a file name wider than the row is cut to the row" {
    var out: [1]Slot = undefined;
    place(&out, &.{500}, 12, 200, 16, 24);
    try std.testing.expectEqual(@as(f64, 200), out[0].w);
}
