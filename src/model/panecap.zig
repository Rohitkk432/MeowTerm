//! The caption above a pane of a split: whether it shows, and its text. Pure, so the rules are tested without a window.
const std = @import("std");
const config = @import("../app/config.zig");

/// A caption shows when the setting asks for it, the tab holds enough panes and is tall enough.
pub fn wanted(mode: config.PaneCaptions, pane_count: usize, tab_h: f64, min_tab_h: f64) bool {
    if (tab_h < min_tab_h) return false;
    return switch (mode) {
        .off => false,
        .splits => pane_count >= 2,
        .always => pane_count >= 1,
    };
}

/// The caption text of a pane: an agent's name, else the running command (the terminal's title), after the folder.
/// A title that only repeats the folder or a path is left out. `buf` holds the result.
pub fn text(buf: []u8, folder: []const u8, title: []const u8, agent: ?[]const u8) []const u8 {
    const t = std.mem.trim(u8, title, " ");
    const detail: []const u8 = agent orelse if (t.len == 0 or std.mem.eql(u8, t, folder) or std.mem.startsWith(u8, t, "/") or std.mem.startsWith(u8, t, "~")) "" else t;
    if (folder.len == 0) return std.fmt.bufPrint(buf, "{s}", .{detail}) catch "";
    if (detail.len == 0) return std.fmt.bufPrint(buf, "{s}", .{folder}) catch "";
    return std.fmt.bufPrint(buf, "{s} \u{00B7} {s}", .{ folder, detail }) catch folder;
}

test "captions show by mode, pane count and tab height" {
    try std.testing.expect(!wanted(.off, 3, 600, 320));
    try std.testing.expect(!wanted(.splits, 1, 600, 320));
    try std.testing.expect(wanted(.splits, 2, 600, 320));
    try std.testing.expect(wanted(.always, 1, 600, 320));
    try std.testing.expect(!wanted(.splits, 2, 300, 320));
}

test "caption text: folder, then agent or command, never a bare path" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("api \u{00B7} npm test", text(&b, "api", "npm test", null));
    try std.testing.expectEqualStrings("web \u{00B7} Claude", text(&b, "web", "npm test", "Claude"));
    try std.testing.expectEqualStrings("api", text(&b, "api", "api", null));
    try std.testing.expectEqualStrings("api", text(&b, "api", "~/Developer/api", null));
    try std.testing.expectEqualStrings("zsh", text(&b, "", "zsh", null));
}
