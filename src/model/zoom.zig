//! Whole-UI zoom per display (R4, after the reference design's Shared/Theme/Zoom.swift). The level is 0.6 to 2.5 in
//! steps of 0.1, remembered per display in `zoom.json`, and follows the display of the window in use.
//! Pure: the AppKit side (ui/zoom.zig) asks which display a window is on and applies the answer.
const std = @import("std");
const look = @import("../ui/look.zig");

pub fn clamp(v: f64) f64 {
    if (!std.math.isFinite(v)) return 1;
    return std.math.clamp(@round(v * 100) / 100, look.zoom.min, look.zoom.max);
}

/// One step up or down, kept on the 0.1 grid so ten steps from 100 percent do not drift.
pub fn stepped(v: f64, dir: i32) f64 {
    const tenths = @round(v / look.zoom.step);
    const d: f64 = @floatFromInt(dir);
    return clamp((tenths + d) * look.zoom.step);
}

/// A percentage for the slider and its note.
pub fn percent(v: f64) u32 {
    return @intFromFloat(@round(clamp(v) * 100));
}

pub fn fromPercent(p: f64) f64 {
    return clamp(p / 100);
}

/// The terminal font size for a base size at a zoom: The reference design's `12 * scale`.
pub fn fontSize(base: f64, scale: f64) f64 {
    return @round(base * clamp(scale) * 10) / 10;
}

const Entry = struct { display: u32, scale: f64 };
const File = struct { zoom_by_display: []const Entry = &.{} };

/// The saved level of a display, 1 when none is saved.
pub fn get(text: []const u8, display: u32) f64 {
    if (text.len == 0) return 1;
    var buf: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const f = std.json.parseFromSliceLeaky(File, fba.allocator(), text, .{ .ignore_unknown_fields = true }) catch return 1;
    for (f.zoom_by_display) |e| if (e.display == display) return clamp(e.scale);
    return 1;
}

/// `text` with the level of `display` set. A level of 1 removes the entry. The caller frees the result.
pub fn set(gpa: std.mem.Allocator, text: []const u8, display: u32, scale: f64) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const old: []const Entry = if (text.len == 0) &.{} else blk: {
        const f = std.json.parseFromSliceLeaky(File, a, text, .{ .ignore_unknown_fields = true }) catch break :blk &.{};
        break :blk f.zoom_by_display;
    };
    var out: std.ArrayList(Entry) = .empty;
    for (old) |e| if (e.display != display) try out.append(a, e);
    const s = clamp(scale);
    if (s != 1) try out.append(a, .{ .display = display, .scale = s });
    return std.json.Stringify.valueAlloc(gpa, File{ .zoom_by_display = out.items }, .{ .whitespace = .indent_2 });
}

test "steps stay on the 0.1 grid and stop at the ends" {
    var v: f64 = 1;
    for (0..10) |_| v = stepped(v, 1);
    try std.testing.expectEqual(@as(f64, 2), v);
    for (0..30) |_| v = stepped(v, 1);
    try std.testing.expectEqual(@as(f64, 2.5), v);
    for (0..40) |_| v = stepped(v, -1);
    try std.testing.expectEqual(@as(f64, 0.6), v);
    try std.testing.expectEqual(@as(f64, 1.1), stepped(1, 1));
    try std.testing.expectEqual(@as(f64, 0.9), stepped(1, -1));
}

test "percent, clamp and terminal font size" {
    try std.testing.expectEqual(@as(u32, 100), percent(1));
    try std.testing.expectEqual(@as(u32, 250), percent(9));
    try std.testing.expectEqual(@as(u32, 60), percent(0.1));
    try std.testing.expectEqual(@as(f64, 1.5), fromPercent(150));
    try std.testing.expectEqual(@as(f64, 1), clamp(std.math.nan(f64)));
    try std.testing.expectEqual(@as(f64, 12), fontSize(12, 1));
    try std.testing.expectEqual(@as(f64, 18), fontSize(12, 1.5));
    try std.testing.expectEqual(@as(f64, 7.2), fontSize(12, 0.6));
    try std.testing.expectEqual(@as(f64, 30), fontSize(12, 9)); // clamped to 2.5
}

test "each display keeps its own level" {
    const gpa = std.testing.allocator;
    var text: []u8 = try gpa.dupe(u8, "");
    defer gpa.free(text);
    const steps = [_]struct { d: u32, s: f64 }{ .{ .d = 1, .s = 1.5 }, .{ .d = 2, .s = 0.8 }, .{ .d = 1, .s = 1.2 } };
    for (steps) |st| {
        const next = try set(gpa, text, st.d, st.s);
        gpa.free(text);
        text = next;
    }
    try std.testing.expectEqual(@as(f64, 1.2), get(text, 1));
    try std.testing.expectEqual(@as(f64, 0.8), get(text, 2));
    try std.testing.expectEqual(@as(f64, 1), get(text, 3));
    // Back to 100 percent removes the entry.
    const reset = try set(gpa, text, 1, 1);
    defer gpa.free(reset);
    try std.testing.expectEqual(@as(f64, 1), get(reset, 1));
    try std.testing.expectEqual(@as(f64, 0.8), get(reset, 2));
    // A damaged file reads as 100 percent.
    try std.testing.expectEqual(@as(f64, 1), get("not json", 1));
}
