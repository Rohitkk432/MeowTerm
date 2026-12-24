//! The title's one-line arithmetic: the open tab's name starts at `left`, its branch or folder follows it, and the resize hint
//! sits at the right end. Pure Zig, no drawing.
const std = @import("std");

pub const Plan = struct { name_w: f64, sub_x: f64, sub_w: f64 };

/// `left`..`right` is the free room; `name_w` and `sub_w` are the natural text widths. The name goes first; what follows it gets the
/// rest of the room, and is left out when less than `min_sub` (or its own width) is left.
pub fn plan(left: f64, right: f64, gap: f64, name_w: f64, sub_w: f64, min_sub: f64) Plan {
    const nw = std.math.clamp(right - left, 0, name_w);
    const x = left + nw + gap;
    const sw = @min(sub_w, right - x);
    return .{ .name_w = nw, .sub_x = x, .sub_w = if (sw >= @min(sub_w, min_sub)) @max(0, sw) else 0 };
}

/// The resize hint has priority over the name: it keeps its whole width (capped at the room) and the name is cut instead.
pub fn planHint(left: f64, right: f64, gap: f64, name_w: f64, hint_w: f64) Plan {
    const avail = right - left;
    if (avail <= 0) return .{ .name_w = 0, .sub_x = right, .sub_w = 0 };
    const hw = @min(hint_w, avail);
    return .{ .name_w = @max(0, @min(name_w, avail - hw - gap)), .sub_x = right - hw, .sub_w = hw };
}

test "hint keeps its full width and the name is cut" {
    const p = planHint(0, 400, 16, 900, 300);
    try std.testing.expectEqual(@as(f64, 300), p.sub_w);
    try std.testing.expectEqual(@as(f64, 84), p.name_w);
    try std.testing.expect(p.name_w + 16 <= p.sub_x);
}

test "hint wider than the room is capped, name gone" {
    const p = planHint(0, 200, 16, 50, 900);
    try std.testing.expectEqual(@as(f64, 200), p.sub_w);
    try std.testing.expectEqual(@as(f64, 0), p.name_w);
}

test "the branch follows the name, is cut, then left out" {
    const e = std.testing.expectEqual;
    try e(Plan{ .name_w = 80, .sub_x = 190, .sub_w = 50 }, plan(100, 700, 10, 80, 50, 40));
    try e(@as(f64, 60), plan(0, 150, 10, 80, 100, 40).sub_w);
    try e(@as(f64, 0), plan(0, 120, 10, 80, 100, 40).sub_w);
    // A short branch shows whole or not at all.
    try e(@as(f64, 20), plan(0, 110, 10, 80, 20, 40).sub_w);
    try e(@as(f64, 100), plan(0, 100, 10, 300, 20, 40).name_w);
    try e(@as(f64, 0), plan(50, 40, 10, 10, 10, 40).name_w);
}
