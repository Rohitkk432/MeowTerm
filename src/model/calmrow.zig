//! The words on a tab: the second line of a two-line sidebar row (the state first, so a narrow row never cuts it), the short word
//! of a one-line row, and the name of a shell. Pure text, so it is tested without a window.
const std = @import("std");
const state = @import("../agent/state.zig");

pub const Word = enum { none, working, needs_you, done };

/// The state part alone: "Needs you", "Working 48s", "Done 5m ago", or "" when idle. `age_secs` null leaves the time out.
pub fn stateText(buf: []u8, w: Word, age_secs: ?i64) []const u8 {
    var ab: [16]u8 = undefined;
    const age = if (age_secs) |s| state.elapsedText(&ab, @max(0, s)) else "";
    return switch (w) {
        .none => "",
        .needs_you => "Needs you",
        .working => if (age.len == 0) "Working" else std.fmt.bufPrint(buf, "Working {s}", .{age}) catch "Working",
        .done => if (age.len == 0) "Done" else std.fmt.bufPrint(buf, "Done {s} ago", .{age}) catch "Done",
    };
}

/// The parts after the state: "folder · extra", or "folder · 15m · extra" for an idle agent. Parts that do not fit are dropped whole.
pub fn rest(buf: []u8, w: Word, folder: []const u8, age_secs: ?i64, extra: []const u8) []const u8 {
    var ab: [16]u8 = undefined;
    const age: []const u8 = if (w == .none) (if (age_secs) |s| (if (s < 60) "now" else state.elapsedText(&ab, s)) else "") else "";
    var n: usize = 0;
    for ([_][]const u8{ folder, age, extra }) |part| {
        if (part.len == 0) continue;
        const sep: []const u8 = if (n > 0) " \u{b7} " else "";
        if (n + sep.len + part.len > buf.len) break;
        @memcpy(buf[n..][0..sep.len], sep);
        n += sep.len;
        @memcpy(buf[n..][0..part.len], part);
        n += part.len;
    }
    return buf[0..n];
}

/// The trailing word of a one-line row: "needs you", or the age.
pub fn shortText(buf: []u8, w: Word, age_secs: ?i64) []const u8 {
    if (w == .needs_you) return "needs you";
    const s = age_secs orelse return "";
    return if (s < 60 and w != .working) "now" else state.elapsedText(buf, @max(0, s));
}

/// A shell's name: its running command, else "zsh". A path or a "user@host: dir" title that the shell set is not a name.
pub fn shellTitle(program: ?[]const u8, title: []const u8) []const u8 {
    if (program) |p| if (p.len > 0) return p;
    const path_like = title.len == 0 or title[0] == '/' or title[0] == '~' or std.mem.indexOf(u8, title, "/") != null or std.mem.indexOfScalar(u8, title, '@') != null;
    return if (path_like) "zsh" else title;
}

test "the state comes first and the folder follows" {
    var a: [48]u8 = undefined;
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Needs you", stateText(&a, .needs_you, 40));
    try std.testing.expectEqualStrings("Working 48s", stateText(&a, .working, 48));
    try std.testing.expectEqualStrings("Done 5m ago", stateText(&a, .done, 300));
    try std.testing.expectEqualStrings("", stateText(&a, .none, 300));
    try std.testing.expectEqualStrings("api-gateway", rest(&b, .needs_you, "api-gateway", 40, ""));
    try std.testing.expectEqualStrings("website \u{b7} 15m \u{b7} work", rest(&b, .none, "website", 900, "work"));
    try std.testing.expectEqualStrings("website \u{b7} now", rest(&b, .none, "website", 3, ""));
    var tiny: [10]u8 = undefined;
    try std.testing.expectEqualStrings("Developer", rest(&tiny, .none, "Developer", 7200, ""));
}

test "one-line rows and shells" {
    var a: [16]u8 = undefined;
    try std.testing.expectEqualStrings("needs you", shortText(&a, .needs_you, 5));
    try std.testing.expectEqualStrings("48s", shortText(&a, .working, 48));
    try std.testing.expectEqualStrings("", shortText(&a, .none, null));
    try std.testing.expectEqualStrings("vim", shellTitle("vim", "/Users/me/code"));
    try std.testing.expectEqualStrings("zsh", shellTitle(null, "/Users/me/code"));
    try std.testing.expectEqualStrings("zsh", shellTitle(null, "me@mac:~/code"));
    try std.testing.expectEqualStrings("deploy logs", shellTitle(null, "deploy logs"));
}
