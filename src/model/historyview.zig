//! The words of the History popover: when a chat was made and last used, the search field's hint, the line for an agent that
//! did not answer. Pure; ui/historyui.zig draws what these return.
const std = @import("std");

const day: i64 = 86400;

const Civil = struct { year: i64, month: usize, day: i64, hour: i64, min: i64 };

/// The calendar date and clock of Unix second `t` shifted by `tz` seconds (the zone's offset from UTC).
pub fn civil(t: i64, tz: i64) Civil {
    const at = t + tz;
    const days = @divFloor(at, day);
    const secs = @mod(at, day);
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m: usize = @intCast(if (mp < 10) mp + 3 else mp - 9);
    return .{ .year = if (m <= 2) y + 1 else y, .month = m, .day = d, .hour = @divFloor(secs, 3600), .min = @divFloor(@mod(secs, 3600), 60) };
}

pub const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

/// "today 13:31", "yesterday 09:12", "Dec 9, 21:10", with the year when it is not this one. Empty when `t` is unknown, so the
/// caller leaves the line out.
pub fn dayText(buf: []u8, now: i64, t: i64, tz: i64) []const u8 {
    if (t <= 0) return "";
    const c = civil(t, tz);
    const h: u64 = @intCast(c.hour);
    const m: u64 = @intCast(c.min);
    const ago = @divFloor(now + tz, day) - @divFloor(t + tz, day);
    const r = if (ago == 0)
        std.fmt.bufPrint(buf, "today {d:0>2}:{d:0>2}", .{ h, m })
    else if (ago == 1)
        std.fmt.bufPrint(buf, "yesterday {d:0>2}:{d:0>2}", .{ h, m })
    else if (c.year == civil(now, tz).year)
        std.fmt.bufPrint(buf, "{s} {d}, {d:0>2}:{d:0>2}", .{ month_names[c.month - 1], c.day, h, m })
    else
        std.fmt.bufPrint(buf, "{s} {d} {d}, {d:0>2}:{d:0>2}", .{ month_names[c.month - 1], c.day, c.year, h, m });
    return r catch "";
}

/// The hint in the search field: "Search 15 chats", "Search 4 archived chats", "Search 5 chats in api-gateway".
pub fn searchHint(buf: []u8, n: usize, kind: []const u8, folder: []const u8) []const u8 {
    if (n == 0) return "Search chats";
    return std.fmt.bufPrint(buf, "Search {d} {s}{s}{s}{s}{s}", .{ n, kind, if (kind.len > 0) " " else "", if (n == 1) "chat" else "chats", if (folder.len > 0) " in " else "", folder }) catch "Search chats";
}

/// The line over the list for an agent that did not answer: "Kiro did not answer in 3 s. Claude chats are complete."
pub fn lateText(buf: []u8, late: []const u8, complete: []const []const u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print("{s} did not answer in 3 s.", .{late}) catch return w.buffered();
    for (complete, 0..) |n, i| w.print("{s}{s}", .{ if (i == 0) " " else " and ", n }) catch return w.buffered();
    if (complete.len > 0) w.writeAll(" chats are complete.") catch {};
    return w.buffered();
}

test "a day is named today and yesterday, then by its date, in the given zone" {
    var b: [40]u8 = undefined;
    const now: i64 = 1766577600; // 2025-12-24 12:00 UTC
    try std.testing.expectEqualStrings("today 09:30", dayText(&b, now, now - 9000, 0));
    // 00:30 in the zone is today there, though it is still yesterday in UTC.
    try std.testing.expectEqualStrings("today 00:30", dayText(&b, now, now - 17 * 3600, 19800));
    try std.testing.expectEqualStrings("yesterday 23:00", dayText(&b, now, now - 13 * 3600, 0));
    try std.testing.expectEqualStrings("Dec 20, 12:00", dayText(&b, now, now - 4 * day, 0));
    try std.testing.expectEqualStrings("Dec 24 2024, 12:00", dayText(&b, now, now - 365 * day, 0));
    try std.testing.expectEqualStrings("", dayText(&b, now, 0, 0));
}

test "the search hint counts what is searched" {
    var b: [80]u8 = undefined;
    try std.testing.expectEqualStrings("Search 15 chats", searchHint(&b, 15, "", ""));
    try std.testing.expectEqualStrings("Search 1 archived chat", searchHint(&b, 1, "archived", ""));
    try std.testing.expectEqualStrings("Search 5 chats in api", searchHint(&b, 5, "", "api"));
    try std.testing.expectEqualStrings("Search chats", searchHint(&b, 0, "", ""));
}

test "an agent that did not answer is named, and so are the ones that did" {
    var b: [120]u8 = undefined;
    try std.testing.expectEqualStrings("Kiro did not answer in 3 s. Claude chats are complete.", lateText(&b, "Kiro", &.{"Claude"}));
    try std.testing.expectEqualStrings("Kiro did not answer in 3 s. Claude and Codex chats are complete.", lateText(&b, "Kiro", &.{ "Claude", "Codex" }));
    try std.testing.expectEqualStrings("Claude did not answer in 3 s.", lateText(&b, "Claude", &.{}));
}
