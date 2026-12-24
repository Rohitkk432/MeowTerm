//! Whether Cmd+Q asks first, and what the question says it would lose. Pure.
//! Order at quit: this question first, then the Save prompts for unsaved files (ui/files.zig guardQuit).
const std = @import("std");

pub const Facts = struct {
    /// Settings > General > "Confirm before quitting" (`quit-confirm`, default on).
    setting_on: bool,
    /// Restart now in the update banner was clicked: that was the confirmation.
    confirmed_by_update: bool = false,
    /// The question was answered and the Save prompts have now finished: quitting goes on.
    after_prompts: bool = false,
};

pub fn needed(f: Facts) bool {
    return f.setting_on and !f.confirmed_by_update and !f.after_prompts;
}

/// The body: the work that stops (`work`, from model/closewords.zig), the files that are asked about next, or that nothing is
/// running.
pub fn body(buf: []u8, work: []const u8, unsaved_files: usize) []const u8 {
    if (work.len == 0 and unsaved_files == 0) return "Nothing is running. MeowTerm will quit.";
    var w = std.Io.Writer.fixed(buf);
    w.writeAll(work) catch {};
    if (unsaved_files > 0) w.print("{s}{d} {s} unsaved changes. You are asked to save next.", .{ if (work.len > 0) " " else "", unsaved_files, if (unsaved_files == 1) "file has" else "files have" }) catch {};
    return w.buffered();
}

test "the question is asked when the setting is on and skipped when it is off" {
    try std.testing.expect(needed(.{ .setting_on = true }));
    try std.testing.expect(!needed(.{ .setting_on = false }));
}

test "an update restart or the step after the Save prompts is not asked again" {
    try std.testing.expect(!needed(.{ .setting_on = true, .confirmed_by_update = true }));
    try std.testing.expect(!needed(.{ .setting_on = true, .after_prompts = true }));
}

test "the body names the work and the unsaved files" {
    var b: [300]u8 = undefined;
    try std.testing.expectEqualStrings("Nothing is running. MeowTerm will quit.", body(&b, "", 0));
    try std.testing.expectEqualStrings("Claude is still working on \u{201C}api\u{201D}. Quitting stops it.", body(&b, "Claude is still working on \u{201C}api\u{201D}. Quitting stops it.", 0));
    try std.testing.expectEqualStrings("Quitting stops it. 3 files have unsaved changes. You are asked to save next.", body(&b, "Quitting stops it.", 3));
}
