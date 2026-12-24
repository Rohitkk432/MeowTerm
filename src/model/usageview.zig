//! The words of the usage popover: what a limit is called, when it starts again, and the line about this Mac. Pure;
//! ui/usageui.zig draws them.
const std = @import("std");
const hv = @import("historyview.zig");

/// The agents name the same two windows differently; the popover calls them Session and Week, or "5 h" where room is short.
pub fn limitName(label: []const u8, short: bool) []const u8 {
    if (std.mem.eql(u8, label, "Current session") or std.mem.eql(u8, label, "5-hour")) return if (short) "5 h" else "Session";
    if (std.mem.eql(u8, label, "All models") or std.mem.eql(u8, label, "Weekly")) return "Week";
    return label;
}

/// "resets 17:00" today, "resets Mon" within a week, "resets Jan 4" later; empty when the agent gave no time.
pub fn resetText(buf: []u8, now: i64, at: i64, tz: i64) []const u8 {
    if (at <= 0) return "";
    if (at <= now) return "resets now";
    const days = @divFloor(at + tz, 86400) - @divFloor(now + tz, 86400);
    const c = hv.civil(at, tz);
    if (days == 0) return std.fmt.bufPrint(buf, "resets {d:0>2}:{d:0>2}", .{ @as(u64, @intCast(c.hour)), @as(u64, @intCast(c.min)) }) catch "";
    const names = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
    // 1 January 1970 was a Thursday.
    if (days < 7) return std.fmt.bufPrint(buf, "resets {s}", .{names[@intCast(@mod(@divFloor(at + tz, 86400), 7))]}) catch "";
    return std.fmt.bufPrint(buf, "resets {s} {d}", .{ hv.month_names[c.month - 1], c.day }) catch "";
}

/// "read 2 min ago", "read just now".
pub fn readText(buf: []u8, now: i64, at: i64) []const u8 {
    if (at <= 0) return "";
    const m = @divFloor(@max(0, now - at), 60);
    if (m == 0) return "read just now";
    if (m < 60) return std.fmt.bufPrint(buf, "read {d} min ago", .{m}) catch "";
    return std.fmt.bufPrint(buf, "read {d} h ago", .{@divFloor(m, 60)}) catch "";
}

/// "CPU 8% \u{b7} 11.2 of 16 GB"; a part macOS did not give is left out.
pub fn macText(buf: []u8, cpu: ?u8, used: ?u64, total: ?u64) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    if (cpu) |c| w.print("CPU {d}%", .{c}) catch {};
    const gib = 1024.0 * 1024.0 * 1024.0;
    if (used != null and total != null) {
        if (cpu != null) w.writeAll(" \u{b7} ") catch {};
        w.print("{d:.1} of {d:.0} GB", .{ @as(f64, @floatFromInt(used.?)) / gib, @as(f64, @floatFromInt(total.?)) / gib }) catch {};
    }
    return w.buffered();
}

test "limits have one name for every agent" {
    try std.testing.expectEqualStrings("Session", limitName("Current session", false));
    try std.testing.expectEqualStrings("5 h", limitName("5-hour", true));
    try std.testing.expectEqualStrings("Week", limitName("All models", true));
    try std.testing.expectEqualStrings("Opus", limitName("Opus", false));
}

test "a reset is a time today, a day this week, then a date" {
    var b: [32]u8 = undefined;
    const now: i64 = 1766577600; // Wednesday 2025-12-24 12:00 UTC
    try std.testing.expectEqualStrings("resets 17:00", resetText(&b, now, now + 5 * 3600, 0));
    try std.testing.expectEqualStrings("resets Mon", resetText(&b, now, now + 5 * 86400, 0));
    try std.testing.expectEqualStrings("resets Jan 4", resetText(&b, now, now + 11 * 86400, 0));
    // 23:00 UTC is already tomorrow in a zone 5.5 hours ahead.
    try std.testing.expectEqualStrings("resets Thu", resetText(&b, now, now + 11 * 3600, 19800));
    try std.testing.expectEqualStrings("", resetText(&b, now, 0, 0));
}

test "the lines about the reading and about this Mac" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("read 2 min ago", readText(&b, 1000, 870));
    try std.testing.expectEqualStrings("read just now", readText(&b, 1000, 990));
    const gib: u64 = 1024 * 1024 * 1024;
    try std.testing.expectEqualStrings("CPU 8% \u{b7} 11.2 of 16 GB", macText(&b, 8, gib * 56 / 5, 16 * gib));
    try std.testing.expectEqualStrings("11.2 of 16 GB", macText(&b, null, gib * 56 / 5, 16 * gib));
    try std.testing.expectEqualStrings("", macText(&b, null, null, null));
}
