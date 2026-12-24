//! The pure part of the first run (ui/onboarding.zig) and of the permissions line in Settings: the small story the Welcome step
//! plays, and the health line. Nothing here draws, asks the system or touches a file.
const std = @import("std");
const calmrow = @import("../model/calmrow.zig");

pub const Agent = enum { claude, kiro, codex };

/// The Welcome demo. Claude works in a tab that is not open, asks, the reader opens the tab and answers, and Claude finishes.
pub const Demo = struct {
    phase: Phase = .working,
    open: Agent = .kiro,

    pub const Phase = enum { working, asks, carries_on, finished };

    pub fn word(d: Demo, a: Agent) calmrow.Word {
        return switch (a) {
            .claude => switch (d.phase) {
                .working, .carries_on => .working,
                .asks => .needs_you,
                .finished => .done,
            },
            .kiro => .working,
            .codex => .none,
        };
    }

    pub fn age(d: Demo, a: Agent) ?i64 {
        return switch (a) {
            .claude => switch (d.phase) {
                .working => 48,
                .asks, .carries_on => 2,
                .finished => 1,
            },
            .kiro => 12,
            .codex => null,
        };
    }

    /// The question and its two answers are on screen.
    pub fn asking(d: Demo) bool {
        return d.phase == .asks and d.open == .claude;
    }

    pub fn caption(d: Demo) []const u8 {
        return switch (d.phase) {
            .working => "Three agents, each in its own tab.",
            .asks => if (d.open == .claude) "Answer, and Claude carries on." else "Claude has a question. Click its tab.",
            .carries_on => "Claude is back at work.",
            .finished => "Done. You stepped in only when asked.",
        };
    }

    /// What follows by itself, and after how many milliseconds. The question waits for the reader.
    pub fn next(d: Demo) ?struct { phase: Phase, ms: u64 } {
        return switch (d.phase) {
            .working => .{ .phase = .asks, .ms = 1800 },
            .carries_on => .{ .phase = .finished, .ms = 1500 },
            .asks, .finished => null,
        };
    }

    pub fn answer(d: *Demo) void {
        if (d.asking()) d.phase = .carries_on;
    }
};

/// True when the MeowTerm config says nothing about the theme yet, so a first run may choose for the user.
pub fn untouchedTheme(text: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |l| {
        const key = std.mem.trim(u8, l[0 .. std.mem.indexOfScalar(u8, l, '=') orelse continue], " \t");
        if (std.mem.startsWith(u8, key, "theme")) return false;
    }
    return true;
}

test "a first run leaves a config with a theme alone" {
    try std.testing.expect(untouchedTheme("") and untouchedTheme("# theme = x\nrestore-session = true\n"));
    try std.testing.expect(!untouchedTheme("theme = Merle\n") and !untouchedTheme("  theme-mode=dark\n"));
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

test "the demo waits for the reader at the question and ends by itself" {
    var d = Demo{};
    try std.testing.expectEqual(Demo.Phase.asks, d.next().?.phase);
    d.phase = .asks;
    try std.testing.expect(d.next() == null and !d.asking());
    try std.testing.expectEqual(calmrow.Word.needs_you, d.word(.claude));
    d.answer(); // the tab is not open yet: nothing to answer
    try std.testing.expectEqual(Demo.Phase.asks, d.phase);
    d.open = .claude;
    d.answer();
    try std.testing.expectEqual(Demo.Phase.finished, d.next().?.phase);
    d.phase = .finished;
    try std.testing.expect(d.next() == null and d.word(.claude) == .done and d.word(.codex) == .none);
}

test "healthLine names what is missing" {
    var b: [160]u8 = undefined;
    const names = [_][]const u8{ "Notifications", "Desktop folder", "Full Disk Access" };
    try std.testing.expectEqualStrings("All 3 granted.", healthLine(&b, &names, &.{ true, true, true }, &.{ false, false, true }));
    try std.testing.expectEqualStrings("1 of 3 granted. Not granted: Desktop folder, Full Disk Access (optional).", healthLine(&b, &names, &.{ true, false, false }, &.{ false, false, true }));
}
