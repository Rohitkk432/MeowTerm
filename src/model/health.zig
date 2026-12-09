//! One line per agent for Settings > Agents (round 2, 3r-B): how its sessions are detected and when the last signal came.
//! Pure Zig; ui/settings.zig gathers the facts (installed, folder readable, signed in, newest session time).
const std = @import("std");

pub const Facts = struct {
    installed: bool,
    /// The agent's session folder exists and can be listed.
    readable: bool,
    signed_in: ?bool = null,
    /// Seconds since 1970 of the newest session the listing knows; 0 for none.
    last_signal: i64 = 0,
};

fn ago(buf: []u8, now: i64, at: i64) []const u8 {
    const d = @max(0, now - at);
    if (d < 60) return std.fmt.bufPrint(buf, "{d} s ago", .{d}) catch "";
    if (d < 3600) return std.fmt.bufPrint(buf, "{d} min ago", .{d / 60}) catch "";
    if (d < 86400) return std.fmt.bufPrint(buf, "{d} h ago", .{d / 3600}) catch "";
    return std.fmt.bufPrint(buf, "{d} d ago", .{d / 86400}) catch "";
}

/// "session files, last signal 4 min ago", "not installed", "session folder not readable", "not signed in".
pub fn line(buf: []u8, f: Facts, now: i64) []const u8 {
    if (!f.installed) return "not installed";
    if (!f.readable) return "session folder not readable";
    var ab: [24]u8 = undefined;
    const signal: []const u8 = if (f.last_signal > 0) (std.fmt.bufPrint(buf, "last signal {s}", .{ago(&ab, now, f.last_signal)}) catch "") else "no signal yet";
    var out: [96]u8 = undefined;
    const text = std.fmt.bufPrint(&out, "session files \u{b7} {s}{s}", .{ signal, if (f.signed_in != null and !f.signed_in.?) " \u{b7} signed out" else "" }) catch return "session files";
    @memcpy(buf[0..text.len], text);
    return buf[0..text.len];
}

test "health lines say what is wrong first" {
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("not installed", line(&b, .{ .installed = false, .readable = false }, 100));
    try std.testing.expectEqualStrings("session folder not readable", line(&b, .{ .installed = true, .readable = false }, 100));
    try std.testing.expectEqualStrings("session files \u{b7} last signal 4 min ago", line(&b, .{ .installed = true, .readable = true, .last_signal = 760 }, 1000));
}

test "no signal and a signed-out agent" {
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("session files \u{b7} no signal yet", line(&b, .{ .installed = true, .readable = true }, 100));
    try std.testing.expectEqualStrings("session files \u{b7} last signal 12 s ago \u{b7} signed out", line(&b, .{ .installed = true, .readable = true, .signed_in = false, .last_signal = 988 }, 1000));
}
