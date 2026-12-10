//! The title row's one-line arithmetic (UI fix 5): the session name starts at `left` (the terminal card's left edge), the
//! folder sits at the right end of the free room, and the name is cut before it can reach the folder. Pure Zig, no drawing.
const std = @import("std");

/// Left edge of the right-hand button cluster: the smallest `x` among the `{x, width}` pairs whose width is above zero, else `row_w`.
pub fn clusterLeft(row_w: f64, items: []const [2]f64) f64 {
    var m = row_w;
    for (items) |it| {
        if (it[1] > 0 and it[0] < m) m = it[0];
    }
    return m;
}

pub const Plan = struct { name_w: f64, folder_x: f64, folder_w: f64 };

/// `left`..`right` is the free room; `name_w` and `folder_w` are the natural text widths. The folder takes at most 40 percent of
/// the room; when the name would then get less than `min_name`, the folder is dropped and the name takes the room.
pub fn plan(left: f64, right: f64, gap: f64, min_name: f64, name_w: f64, folder_w: f64) Plan {
    const avail = right - left;
    if (avail <= 0) return .{ .name_w = 0, .folder_x = right, .folder_w = 0 };
    var fw = @min(folder_w, avail * 0.4);
    var nw = @min(name_w, avail - fw - gap);
    if (fw > 0 and nw < @min(name_w, min_name)) {
        fw = 0;
        nw = @min(name_w, avail);
    }
    return .{ .name_w = @max(0, nw), .folder_x = right - fw, .folder_w = fw };
}

/// The resize hint has priority over the name: it keeps its whole width (capped at the room) and the name is cut instead.
pub fn planHint(left: f64, right: f64, gap: f64, name_w: f64, hint_w: f64) Plan {
    const avail = right - left;
    if (avail <= 0) return .{ .name_w = 0, .folder_x = right, .folder_w = 0 };
    const hw = @min(hint_w, avail);
    return .{ .name_w = @max(0, @min(name_w, avail - hw - gap)), .folder_x = right - hw, .folder_w = hw };
}

test "hint keeps its full width and the name is cut" {
    const p = planHint(0, 400, 16, 900, 300);
    try std.testing.expectEqual(@as(f64, 300), p.folder_w);
    try std.testing.expectEqual(@as(f64, 84), p.name_w);
    try std.testing.expect(p.name_w + 16 <= p.folder_x);
}

test "hint wider than the room is capped, name gone" {
    const p = planHint(0, 200, 16, 50, 900);
    try std.testing.expectEqual(@as(f64, 200), p.folder_w);
    try std.testing.expectEqual(@as(f64, 0), p.name_w);
}

test "empty name with a folder, and a gap larger than the room" {
    const a = plan(0, 300, 16, 60, 0, 100);
    try std.testing.expectEqual(@as(f64, 0), a.name_w);
    try std.testing.expectEqual(@as(f64, 100), a.folder_w);
    const b = plan(0, 10, 50, 60, 100, 5);
    try std.testing.expectEqual(@as(f64, 0), b.folder_w);
    try std.testing.expectEqual(@as(f64, 10), b.name_w);
}

test "short name and folder keep their widths, folder right-aligned" {
    const p = plan(100, 700, 16, 60, 80, 50);
    try std.testing.expectEqual(@as(f64, 80), p.name_w);
    try std.testing.expectEqual(@as(f64, 50), p.folder_w);
    try std.testing.expectEqual(@as(f64, 650), p.folder_x);
}

test "long name is cut before the folder" {
    const p = plan(100, 700, 16, 60, 900, 100);
    try std.testing.expectEqual(@as(f64, 100), p.folder_w);
    try std.testing.expect(100 + p.name_w + 16 <= p.folder_x);
}

test "long folder is capped at 40 percent" {
    const p = plan(0, 500, 16, 60, 200, 900);
    try std.testing.expectEqual(@as(f64, 200), p.folder_w);
    try std.testing.expect(p.name_w + 16 <= p.folder_x);
}

test "folder is dropped when the name would be squeezed" {
    const p = plan(0, 100, 16, 60, 300, 80);
    try std.testing.expectEqual(@as(f64, 0), p.folder_w);
    try std.testing.expectEqual(@as(f64, 100), p.name_w);
}

test "no room" {
    const p = plan(50, 40, 16, 60, 10, 10);
    try std.testing.expectEqual(@as(f64, 0), p.name_w);
}

test "cluster left is the leftmost visible item, hidden ones ignored" {
    try std.testing.expectEqual(@as(f64, 300), clusterLeft(900, &.{ .{ 500, 30 }, .{ 300, 30 }, .{ 100, 0 } }));
    try std.testing.expectEqual(@as(f64, 900), clusterLeft(900, &.{.{ 100, 0 }}));
}

test "folder never reaches the cluster: name and folder end before right" {
    const right = clusterLeft(900, &.{ .{ 600, 30 }, .{ 700, 30 } }) - 16;
    const p = plan(100, right, 16, 60, 900, 200);
    try std.testing.expect(100 + p.name_w + 16 <= p.folder_x);
    try std.testing.expect(p.folder_x + p.folder_w <= right);
    const q = planHint(100, right, 16, 900, 300);
    try std.testing.expect(q.folder_x + q.folder_w <= right);
}
