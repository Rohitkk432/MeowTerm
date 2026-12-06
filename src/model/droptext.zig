//! What a drop on a terminal types: dropped files become their paths, escaped for the shell and separated
//! by spaces, the way Ghostty and other macOS terminals do it. Agent CLIs such as Claude Code read a typed
//! image path as an attachment, so a dropped screenshot can go straight into a prompt. Pure: the view reads
//! the pasteboard and passes the paths here.
const std = @import("std");

/// Characters a POSIX shell would read as something other than part of a word; the same set Ghostty escapes, so agent
/// CLIs that already read Ghostty drops read these. Each is written after a backslash.
const special = " \t()[]{}<>\"'`!#$&;|*?\\";

/// `path` with every shell-special character escaped by a backslash.
pub fn escape(out: *std.ArrayList(u8), gpa: std.mem.Allocator, path: []const u8) !void {
    for (path) |ch| {
        if (std.mem.indexOfScalar(u8, special, ch) != null) try out.append(gpa, '\\');
        try out.append(gpa, ch);
    }
}

/// The text a drop of `paths` types: each escaped and separated by one space. Owned by the caller.
pub fn joinPaths(gpa: std.mem.Allocator, paths: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (paths, 0..) |p, i| {
        if (p.len == 0) continue;
        if (i > 0 and out.items.len > 0) try out.append(gpa, ' ');
        try escape(&out, gpa, p);
    }
    return out.toOwnedSlice(gpa);
}

/// The file a dropped image with no file of its own (one dragged from a browser) is saved to, in folder `dir`:
/// `<dir>/meowterm-drop-<ms>.png`. The milliseconds keep two drops apart.
pub fn imageName(buf: []u8, dir: []const u8, ms: i64) ?[]const u8 {
    const trimmed = std.mem.trimEnd(u8, dir, "/");
    return std.fmt.bufPrint(buf, "{s}/meowterm-drop-{d}.png", .{ trimmed, ms }) catch null;
}

test "plain paths pass through" {
    const gpa = std.testing.allocator;
    const s = try joinPaths(gpa, &.{"/Users/me/shot.png"});
    defer gpa.free(s);
    try std.testing.expectEqualStrings("/Users/me/shot.png", s);
}

test "spaces and shell characters are escaped" {
    const gpa = std.testing.allocator;
    const s = try joinPaths(gpa, &.{"/Users/me/Screenshot 2026-12-07 at 1.02.03 PM.png"});
    defer gpa.free(s);
    try std.testing.expectEqualStrings("/Users/me/Screenshot\\ 2026-12-07\\ at\\ 1.02.03\\ PM.png", s);
    const t = try joinPaths(gpa, &.{"/tmp/it's (1) & $x.png"});
    defer gpa.free(t);
    try std.testing.expectEqualStrings("/tmp/it\\'s\\ \\(1\\)\\ \\&\\ \\$x.png", t);
}

test "several files are separated by a space" {
    const gpa = std.testing.allocator;
    const s = try joinPaths(gpa, &.{ "/a/b.png", "", "/c d/e.jpg" });
    defer gpa.free(s);
    try std.testing.expectEqualStrings("/a/b.png /c\\ d/e.jpg", s);
    const none = try joinPaths(gpa, &.{});
    defer gpa.free(none);
    try std.testing.expectEqualStrings("", none);
}

test "unicode is kept" {
    const gpa = std.testing.allocator;
    const s = try joinPaths(gpa, &.{"/tmp/café ☕.png"});
    defer gpa.free(s);
    try std.testing.expectEqualStrings("/tmp/café\\ ☕.png", s);
}

test "saved image name" {
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("/var/tmp/meowterm-drop-42.png", imageName(&b, "/var/tmp/", 42).?);
    try std.testing.expectEqualStrings("/x/meowterm-drop-7.png", imageName(&b, "/x", 7).?);
    var tiny: [4]u8 = undefined;
    try std.testing.expect(imageName(&tiny, "/x", 7) == null);
}
