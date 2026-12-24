//! Where things stand in the History popover: one control row, the list under its folder headings, and the detail pane at the
//! right. Pure; ui/historyui.zig draws and handles events, and every place it hits tests comes from here.
const std = @import("std");
const look = @import("look.zig");
const history = @import("../model/history.zig");
const H = look.history;

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };

pub fn controlsH() f64 {
    return look.z(H.controls_h);
}

/// Too narrow for both, the popover keeps the list and drops the pane; Return and the menus still do everything.
pub fn hasPane(w: f64) bool {
    return w >= look.z(H.pane_min_w);
}

pub fn listW(w: f64) f64 {
    return if (hasPane(w)) w - look.z(H.pane_w) else w;
}

pub fn lineH(l: history.Line) f64 {
    return look.z(if (l.item == null) look.pop.head_h else look.pop.row_h);
}

/// The top of line `i`, from the top of the list.
pub fn lineTop(lines: []const history.Line, i: usize) f64 {
    var y: f64 = 0;
    for (lines[0..@min(i, lines.len)]) |l| y += lineH(l);
    return y;
}

pub fn listH(lines: []const history.Line) f64 {
    return lineTop(lines, lines.len);
}

pub fn lineAt(lines: []const history.Line, y: f64) ?usize {
    if (y < 0) return null;
    var top: f64 = 0;
    for (lines, 0..) |l, i| {
        top += lineH(l);
        if (y < top) return i;
    }
    return null;
}

pub fn maxScroll(lines: []const history.Line, view_h: f64) f64 {
    return @max(0, listH(lines) - view_h);
}

/// The scroll position nearest to `scroll` that shows line `i` whole, with its folder heading when that is right above it.
pub fn reveal(lines: []const history.Line, i: usize, scroll: f64, view_h: f64) f64 {
    const top = lineTop(lines, i);
    const from = if (i > 0 and lines[i - 1].item == null) lineTop(lines, i - 1) else top;
    var s = scroll;
    if (top + lineH(lines[i]) > s + view_h) s = top + lineH(lines[i]) - view_h;
    if (from < s) s = from;
    return std.math.clamp(s, 0, maxScroll(lines, view_h));
}

/// The parts of the agent filter: a box `h` high whose right edge is at `right`, one part per width. Returns the left edge.
pub fn segments(out: []Rect, widths: []const f64, right: f64, cy: f64, h: f64, inset: f64) f64 {
    var total = inset * @as(f64, @floatFromInt(widths.len + 1));
    for (widths) |w| total += w;
    var x = right - total + inset;
    for (widths, 0..) |w, i| {
        out[i] = .{ .x = x, .y = cy - h / 2 + inset, .w = w, .h = h - 2 * inset };
        x += w + inset;
    }
    return right - total;
}

const test_lines = [_]history.Line{ .{ .group = 0 }, .{ .group = 0, .item = 0 }, .{ .group = 0, .item = 1 }, .{ .group = 1 }, .{ .group = 1, .item = 2 } };

test "headings are 25 high, rows 40, and a point finds its line" {
    try std.testing.expectEqual(@as(f64, 25 + 40 + 40 + 25 + 40), listH(&test_lines));
    try std.testing.expectEqual(@as(?usize, 0), lineAt(&test_lines, 0));
    try std.testing.expectEqual(@as(?usize, 1), lineAt(&test_lines, 25));
    try std.testing.expectEqual(@as(?usize, 4), lineAt(&test_lines, 130));
    try std.testing.expectEqual(@as(?usize, null), lineAt(&test_lines, 170));
    try std.testing.expectEqual(@as(?usize, null), lineAt(&test_lines, -1));
}

test "the row the keyboard moves to shows, with the heading above it" {
    // Down past the edge scrolls just enough; up to the first row brings its heading back.
    try std.testing.expectEqual(@as(f64, 5), reveal(&test_lines, 2, 0, 100));
    try std.testing.expectEqual(@as(f64, 0), reveal(&test_lines, 1, 60, 100));
    try std.testing.expectEqual(@as(f64, 70), reveal(&test_lines, 4, 0, 100));
    try std.testing.expectEqual(@as(f64, 0), maxScroll(&test_lines, 500));
}

test "the detail pane needs room, and takes its width from the list" {
    try std.testing.expect(hasPane(640));
    try std.testing.expectEqual(@as(f64, 404), listW(640));
    try std.testing.expect(!hasPane(480));
    try std.testing.expectEqual(@as(f64, 480), listW(480));
}

test "the agent filter ends at its right edge, one gap between the parts" {
    var r: [3]Rect = undefined;
    try std.testing.expectEqual(@as(f64, 500 - 148), segments(&r, &.{ 30, 60, 50 }, 500, 24, 26, 2));
    try std.testing.expectEqual(@as(f64, 354), r[0].x);
    try std.testing.expectEqual(@as(f64, 498), r[2].x + r[2].w);
    try std.testing.expectEqual(@as(f64, 22), r[1].h);
}
