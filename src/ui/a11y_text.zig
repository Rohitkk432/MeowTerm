//! What VoiceOver says for MeowTerm's custom-drawn rows and overlays. Pure text, so the wording is
//! tested; ui/a11y.zig turns it into accessibility elements.
const std = @import("std");

pub const TabInfo = struct {
    title: []const u8,
    /// 1-based place among all tabs, and how many there are.
    place: usize,
    total: usize,
    selected: bool = false,
    group: ?[]const u8 = null,
    activity: bool = false,
    /// "Claude working", "Kiro needs you", "Claude idle", null for a plain terminal.
    agent: ?[]const u8 = null,
};

pub fn tabLabel(buf: []u8, t: TabInfo) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print("{s}, tab {d} of {d}", .{ if (t.title.len > 0) t.title else "Terminal", t.place, t.total }) catch return w.buffered();
    if (t.selected) w.writeAll(", selected") catch {};
    if (t.group) |g| w.print(", in group {s}", .{g}) catch {};
    if (t.activity) w.writeAll(", new activity") catch {};
    if (t.agent) |a| w.print(", {s}", .{a}) catch {};
    return w.buffered();
}

pub fn groupLabel(buf: []u8, name: []const u8, tabs: usize, folded: bool, working: bool) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print("{s}, group, {d} {s}, {s}", .{ name, tabs, if (tabs == 1) "tab" else "tabs", if (folded) "collapsed" else "expanded" }) catch return w.buffered();
    if (working) w.writeAll(", an agent is working") catch {};
    return w.buffered();
}

pub fn menuItemLabel(buf: []u8, title: []const u8, checked: bool, has_children: bool, key: []const u8, note: []const u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.writeAll(title) catch return w.buffered();
    if (checked) w.writeAll(", checked") catch {};
    if (has_children) w.writeAll(", submenu") catch {};
    if (note.len > 0) w.print(", {s}", .{note}) catch {};
    if (key.len > 0) w.print(", {s}", .{key}) catch {};
    return w.buffered();
}

pub fn dialogLabel(buf: []u8, title: []const u8, body: []const u8) []const u8 {
    // A title that is a question ends its own sentence.
    const stop = if (std.mem.endsWith(u8, title, "?")) "" else ".";
    return std.fmt.bufPrint(buf, "{s}{s} {s}", .{ title, stop, body }) catch title;
}

test "a tab says its place, state and agent" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("build, tab 2 of 5", tabLabel(&b, .{ .title = "build", .place = 2, .total = 5 }));
    try std.testing.expectEqualStrings("api, tab 1 of 3, selected, in group work, new activity, Claude working", tabLabel(&b, .{ .title = "api", .place = 1, .total = 3, .selected = true, .group = "work", .activity = true, .agent = "Claude working" }));
    try std.testing.expectEqualStrings("Terminal, tab 1 of 1", tabLabel(&b, .{ .title = "", .place = 1, .total = 1 }));
}

test "a group says its size and state" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("work, group, 1 tab, collapsed", groupLabel(&b, "work", 1, true, false));
    try std.testing.expectEqualStrings("work, group, 3 tabs, expanded, an agent is working", groupLabel(&b, "work", 3, false, true));
}

test "menu items and dialogs" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("Tab Colour, submenu", menuItemLabel(&b, "Tab Colour", false, true, "", ""));
    try std.testing.expectEqualStrings("Blue, checked", menuItemLabel(&b, "Blue", true, false, "", ""));
    try std.testing.expectEqualStrings("Close, ⌘W", menuItemLabel(&b, "Close", false, false, "⌘W", ""));
    try std.testing.expectEqualStrings("Keep Mac awake, While agents work", menuItemLabel(&b, "Keep Mac awake", false, false, "", "While agents work"));
    try std.testing.expectEqualStrings("Quit MeowTerm? A process is still running.", dialogLabel(&b, "Quit MeowTerm?", "A process is still running."));
}
