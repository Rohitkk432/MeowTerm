//! The pure part of the one-card Welcome (ui/onboarding.zig): the staggered entrance, the permission health line, the
//! "Grant all" plan and the agent toggles. Nothing here draws, asks the system or touches a file.
const std = @import("std");

pub const block_gap_ms: i64 = 150;
pub const block_ms: i64 = 260;
/// Points a block rises while it fades in.
pub const rise: f64 = 14;

pub const Entrance = struct { alpha: f64, dy: f64 };

/// Block `i` of the card at `now_ms` after `start_ms`: blocks come in 150 ms apart, each over 260 ms (ease-out). With Reduce
/// Motion, or a start of 0 (no animation running), every block is fully there.
pub fn entrance(now_ms: i64, start_ms: i64, i: usize, reduce: bool) Entrance {
    if (reduce or start_ms == 0) return .{ .alpha = 1, .dy = 0 };
    const t0 = start_ms + @as(i64, @intCast(i)) * block_gap_ms;
    if (now_ms <= t0) return .{ .alpha = 0, .dy = rise };
    if (now_ms >= t0 + block_ms) return .{ .alpha = 1, .dy = 0 };
    const x = @as(f64, @floatFromInt(now_ms - t0)) / @as(f64, @floatFromInt(block_ms));
    const e = 1 - (1 - x) * (1 - x);
    return .{ .alpha = e, .dy = rise * (1 - e) };
}

/// The entrance of `blocks` blocks has ended.
pub fn entranceDone(now_ms: i64, start_ms: i64, blocks: usize) bool {
    return start_ms == 0 or now_ms >= start_ms + @as(i64, @intCast(blocks -| 1)) * block_gap_ms + block_ms;
}

/// "All 5 granted." or "3 of 5 granted. Not granted: Desktop folder, Full Disk Access (optional)."
pub fn healthLine(buf: []u8, names: []const []const u8, granted: []const bool, optional: []const bool) []const u8 {
    var n_ok: usize = 0;
    for (granted) |g| {
        if (g) n_ok += 1;
    }
    if (n_ok == granted.len) return std.fmt.bufPrint(buf, "All {d} granted.", .{granted.len}) catch "";
    var w: std.Io.Writer = .fixed(buf);
    w.print("{d} of {d} granted. Not granted: ", .{ n_ok, granted.len }) catch return "";
    var first = true;
    for (names, granted, optional) |nm, g, o| {
        if (g) continue;
        w.print("{s}{s}{s}", .{ if (first) "" else ", ", nm, if (o) " (optional)" else "" }) catch break;
        first = false;
    }
    w.writeAll(".") catch {};
    return w.buffered();
}

/// What "Grant all" does, in order: the notification question when it was never asked, then each folder never asked (a
/// system dialog each, on a worker thread). Full Disk Access cannot be granted by a click: it is left to the guide panel.
pub const Plan = struct { notifications: bool, folders: [3]bool };

pub fn grantPlan(notif_not_asked: bool, folders_not_asked: [3]bool) Plan {
    return .{ .notifications = notif_not_asked, .folders = folders_not_asked };
}

pub fn planIsEmpty(p: Plan) bool {
    return !p.notifications and !p.folders[0] and !p.folders[1] and !p.folders[2];
}

test "entrance staggers blocks and ends" {
    const a = entrance(1000, 1000, 0, false);
    try std.testing.expectEqual(@as(f64, 0), a.alpha);
    const b = entrance(1000 + 130, 1000, 0, false);
    try std.testing.expect(b.alpha > 0.5 and b.alpha < 1 and b.dy > 0 and b.dy < rise);
    // block 2 has not started at 200 ms; block 0 is done
    try std.testing.expectEqual(@as(f64, 0), entrance(1200, 1000, 2, false).alpha);
    try std.testing.expectEqual(@as(f64, 1), entrance(1300, 1000, 0, false).alpha);
    try std.testing.expectEqual(@as(f64, 1), entrance(1000, 1000, 3, true).alpha);
    try std.testing.expectEqual(@as(f64, 1), entrance(5, 0, 3, false).alpha);
    try std.testing.expect(!entranceDone(1500, 1000, 4));
    try std.testing.expect(entranceDone(1000 + 3 * 150 + 260, 1000, 4));
    try std.testing.expect(entranceDone(10, 0, 4));
}

test "healthLine names what is missing" {
    var b: [160]u8 = undefined;
    const names = [_][]const u8{ "Notifications", "Desktop folder", "Full Disk Access" };
    try std.testing.expectEqualStrings("All 3 granted.", healthLine(&b, &names, &.{ true, true, true }, &.{ false, false, true }));
    try std.testing.expectEqualStrings("1 of 3 granted. Not granted: Desktop folder, Full Disk Access (optional).", healthLine(&b, &names, &.{ true, false, false }, &.{ false, false, true }));
}

test "grantPlan" {
    try std.testing.expect(planIsEmpty(grantPlan(false, .{ false, false, false })));
    try std.testing.expect(!planIsEmpty(grantPlan(false, .{ false, true, false })));
}
