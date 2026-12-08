//! First-run welcome, the pure part: which agents were found, the text of the sheet, the config lines the
//! "Enable" button writes, and the flag file that says the sheet was dismissed. The flag lives in MeowTerm's own
//! config folder (`paths.firstRunFile`), never in the user's Ghostty files. The sheet itself is ui/firstrun.zig.
const std = @import("std");
const config = @import("../app/config.zig");

/// One entry per provider, in the order Claude, Kiro, Codex.
pub const Found = struct { claude: bool = false, kiro: bool = false, codex: bool = false };

pub fn any(f: Found) bool {
    return f.claude or f.kiro or f.codex;
}

/// An agent counts as found when its CLI is installed or its session folder exists.
pub fn present(cli: bool, folder: bool) bool {
    return cli or folder;
}

/// Whether the sheet comes up by itself: never after it was dismissed, and not when nothing was found.
pub fn shouldShow(dismissed: bool, f: Found) bool {
    return !dismissed and any(f);
}

/// "Claude, Kiro and Codex" for the agents found.
pub fn names(buf: []u8, f: Found) []const u8 {
    const all = [_][]const u8{ "Claude", "Kiro", "Codex" };
    const on = [_]bool{ f.claude, f.kiro, f.codex };
    var list: [3][]const u8 = undefined;
    var n: usize = 0;
    for (all, on) |a, o| if (o) {
        list[n] = a;
        n += 1;
    };
    return switch (n) {
        0 => "",
        1 => list[0],
        2 => std.fmt.bufPrint(buf, "{s} and {s}", .{ list[0], list[1] }) catch "",
        else => std.fmt.bufPrint(buf, "{s}, {s} and {s}", .{ list[0], list[1], list[2] }) catch "",
    };
}

/// `text` (the MeowTerm config) with each found agent enabled and the agent bar on. Other lines stay as they are.
pub fn enableLines(gpa: std.mem.Allocator, text: []const u8, f: Found) ![]u8 {
    var cur = try gpa.dupe(u8, text);
    errdefer gpa.free(cur);
    const keys = [_]struct { k: []const u8, on: bool }{
        .{ .k = "agent-enabled-claude", .on = f.claude },
        .{ .k = "agent-enabled-kiro", .on = f.kiro },
        .{ .k = "agent-enabled-codex", .on = f.codex },
        .{ .k = "agent-bar", .on = true },
    };
    for (keys) |e| {
        if (!e.on) continue;
        const next = try config.setKey(gpa, cur, e.k, "true");
        gpa.free(cur);
        cur = next;
    }
    return cur;
}

test "found agents and the sheet text" {
    var b: [64]u8 = undefined;
    try std.testing.expect(present(true, false) and present(false, true) and !present(false, false));
    try std.testing.expectEqualStrings("Claude, Kiro and Codex", names(&b, .{ .claude = true, .kiro = true, .codex = true }));
    try std.testing.expectEqualStrings("Kiro and Codex", names(&b, .{ .kiro = true, .codex = true }));
    try std.testing.expectEqualStrings("Codex", names(&b, .{ .codex = true }));
    try std.testing.expectEqualStrings("", names(&b, .{}));
}

test "the sheet shows once and only with something found" {
    try std.testing.expect(shouldShow(false, .{ .claude = true }));
    try std.testing.expect(!shouldShow(true, .{ .claude = true }));
    try std.testing.expect(!shouldShow(false, .{}));
}

test "enable writes only the found agents and the agent bar" {
    const out = try enableLines(std.testing.allocator, "theme = x\nagent-enabled-codex = false\n", .{ .codex = true, .claude = true });
    defer std.testing.allocator.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "theme = x") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "agent-enabled-codex = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "agent-enabled-claude = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "agent-bar = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "agent-enabled-kiro") == null);
}
