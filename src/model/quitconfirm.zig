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

fn plural(n: usize, one: []const u8, many: []const u8) []const u8 {
    return if (n == 1) one else many;
}

/// The body: what quitting ends, or that nothing is running.
pub fn body(buf: []u8, agent_tabs: usize, live_terminals: usize, unsaved_files: usize) []const u8 {
    if (agent_tabs == 0 and live_terminals == 0 and unsaved_files == 0) return "Nothing is running. MeowTerm will quit.";
    var w = std.Io.Writer.fixed(buf);
    w.writeAll("Quitting ends: ") catch return "Quitting ends running work in your tabs.";
    var first = true;
    if (agent_tabs > 0) {
        w.print("{d} agent {s}", .{ agent_tabs, plural(agent_tabs, "tab", "tabs") }) catch {};
        first = false;
    }
    if (live_terminals > 0) {
        w.print("{s}{d} {s} with a live process", .{ if (first) "" else ", ", live_terminals, plural(live_terminals, "terminal", "terminals") }) catch {};
        first = false;
    }
    if (unsaved_files > 0) {
        w.print("{s}{d} {s} with unsaved changes (you are asked to save next)", .{ if (first) "" else ", ", unsaved_files, plural(unsaved_files, "file", "files") }) catch {};
    }
    w.writeAll(".") catch {};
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

test "the body names agents, terminals and unsaved files" {
    var b: [300]u8 = undefined;
    try std.testing.expectEqualStrings("Nothing is running. MeowTerm will quit.", body(&b, 0, 0, 0));
    try std.testing.expectEqualStrings("Quitting ends: 1 agent tab.", body(&b, 1, 0, 0));
    try std.testing.expectEqualStrings("Quitting ends: 2 agent tabs, 1 terminal with a live process, 3 files with unsaved changes (you are asked to save next).", body(&b, 2, 1, 3));
}
