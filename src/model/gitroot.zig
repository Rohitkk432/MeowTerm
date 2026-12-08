//! Finds the git repository a folder is in, by walking up the folder tree. Pure: the caller says whether a path exists.
const std = @import("std");

/// The nearest folder at or above `folder` that holds a `.git` entry, or null. `exists(ctx, path)` answers for one path.
/// The walk stops at `home`: a repository in the home folder (dotfiles) does not claim every folder under it.
pub fn rootOf(folder: []const u8, home: []const u8, ctx: anytype, comptime exists: fn (@TypeOf(ctx), [:0]const u8) bool) ?[]const u8 {
    var cur: []const u8 = folder;
    var buf: [1024]u8 = undefined;
    while (cur.len > 1) {
        if (home.len > 1 and std.mem.eql(u8, cur, home)) return null;
        const probe = std.fmt.bufPrintSentinel(&buf, "{s}/.git", .{cur}, 0) catch return null;
        if (exists(ctx, probe)) return cur;
        cur = std.fs.path.dirname(cur) orelse return null;
    }
    return null;
}

const Fake = struct {
    fn has(want: []const u8, path: [:0]const u8) bool {
        return std.mem.eql(u8, want, path);
    }
};

test "the repository root is the nearest folder holding .git" {
    try std.testing.expectEqualStrings("/w/repo", rootOf("/w/repo/src/deep", "", @as([]const u8, "/w/repo/.git"), Fake.has).?);
    try std.testing.expectEqualStrings("/w/repo", rootOf("/w/repo", "", @as([]const u8, "/w/repo/.git"), Fake.has).?);
    try std.testing.expect(rootOf("/w/plain/x", "", @as([]const u8, "/w/repo/.git"), Fake.has) == null);
    try std.testing.expect(rootOf("/", "", @as([]const u8, "/.git"), Fake.has) == null);
    // A repository in the home folder is ignored.
    try std.testing.expect(rootOf("/h/u/Downloads", "/h/u", @as([]const u8, "/h/u/.git"), Fake.has) == null);
    try std.testing.expectEqualStrings("/h/u/p", rootOf("/h/u/p/src", "/h/u", @as([]const u8, "/h/u/p/.git"), Fake.has).?);
}
