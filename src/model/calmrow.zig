//! R1: the muted second line of a calm sidebar row, "project · age · state". Pure text, so it is tested without a window.
const std = @import("std");
const state = @import("../agent/state.zig");

pub const Word = enum { none, working, needs_you, done };

fn word(w: Word) []const u8 {
    return switch (w) {
        .none => "",
        .working => "working",
        .needs_you => "needs you",
        .done => "done",
    };
}

/// Parts present are joined with " · ". `age_secs` null gives no age; under a minute it reads "now". `extra` (an account
/// name, an exit code) follows the state. Cut at the buffer's end, never past a character.
pub fn subline(buf: []u8, project: []const u8, age_secs: ?i64, w: Word, extra: []const u8) []const u8 {
    var n: usize = 0;
    var ab: [12]u8 = undefined;
    const age: []const u8 = if (age_secs) |s| (if (s < 60) "now" else state.elapsedText(&ab, s)) else "";
    for ([_][]const u8{ project, age, word(w), extra }) |part| {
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

test "the second line joins the parts that exist" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Developer \u{b7} 6h \u{b7} needs you", subline(&b, "Developer", 6 * 3600, .needs_you, ""));
    try std.testing.expectEqualStrings("Developer \u{b7} now \u{b7} working", subline(&b, "Developer", 5, .working, ""));
    try std.testing.expectEqualStrings("Developer", subline(&b, "Developer", null, .none, ""));
    try std.testing.expectEqualStrings("1m", subline(&b, "", 90, .none, ""));
    try std.testing.expectEqualStrings("api \u{b7} done \u{b7} work", subline(&b, "api", null, .done, "work"));
}

test "a short buffer drops whole parts" {
    var b: [14]u8 = undefined;
    try std.testing.expectEqualStrings("Developer", subline(&b, "Developer", 7200, .none, ""));
}
