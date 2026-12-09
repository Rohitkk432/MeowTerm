//! Text of the status bar's extra segments (round 2, 3q-B). Pure Zig; ui/statusbar.zig draws them.
const std = @import("std");

/// "main ↑2 ↓1": ahead and behind appear only when not zero. The branch is cut at 24 bytes on a character boundary.
pub fn branch(buf: []u8, name: []const u8, ahead: u32, behind: u32) []const u8 {
    var n = @min(name.len, 24);
    while (n > 0 and n < name.len and name[n] & 0xC0 == 0x80) n -= 1;
    var w = std.Io.Writer.fixed(buf);
    w.writeAll(name[0..n]) catch return "";
    if (ahead > 0) w.print(" \u{2191}{d}", .{ahead}) catch {};
    if (behind > 0) w.print(" \u{2193}{d}", .{behind}) catch {};
    return w.buffered();
}

/// "14:05" from seconds since midnight.
pub fn clock(buf: []u8, secs_of_day: u32) []const u8 {
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ secs_of_day / 3600 % 24, secs_of_day / 60 % 60 }) catch "";
}

/// "80%" or "80% charging".
pub fn battery(buf: []u8, percent: u8, charging: bool) []const u8 {
    return std.fmt.bufPrint(buf, "{d}%{s}", .{ @min(percent, 100), if (charging) " \u{26a1}" else "" }) catch "";
}

test "branch shows ahead and behind only when set" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("main", branch(&b, "main", 0, 0));
    try std.testing.expectEqualStrings("main \u{2191}2", branch(&b, "main", 2, 0));
    try std.testing.expectEqualStrings("main \u{2191}2 \u{2193}1", branch(&b, "main", 2, 1));
    try std.testing.expectEqual(@as(usize, 24), branch(&b, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", 0, 0).len);
}

test "clock and battery" {
    var b: [16]u8 = undefined;
    try std.testing.expectEqualStrings("14:05", clock(&b, 14 * 3600 + 5 * 60 + 9));
    try std.testing.expectEqualStrings("00:00", clock(&b, 86400));
    try std.testing.expectEqualStrings("80%", battery(&b, 80, false));
}
