//! Folder trust of the agent CLIs, without any file or window. Findings (docs/agents-usage-settings-report.md):
//!  - Claude Code keeps `projects["<absolute folder>"].hasTrustDialogAccepted` in `~/.claude.json` (or
//!    `$CLAUDE_CONFIG_DIR/.claude.json`). A folder under a trusted folder is trusted too. The home folder's flag is never
//!    saved as true, so a tab that sits in the home folder asks on every launch. `claude --help` has no trust command.
//!  - Kiro keeps no per-folder trust: `kiro-cli chat --trust-workspace` skips the prompt for one launch and "the decision
//!    is not saved". MeowTerm keeps its own list of folders the user added and passes that flag for them.
//! The JSON edit keeps every other key; it is done by ui/agent code that backs up and swaps the file atomically.
const std = @import("std");

pub const Status = enum { trusted, trusted_by_parent, not_trusted, unknown };

/// `path` with `//`, `/./` and a trailing `/` removed. Null for a path that is not absolute or has `..` parts
/// (symlinks are resolved by the caller with realpath before this).
pub fn normalize(out: []u8, path: []const u8) ?[]const u8 {
    if (path.len == 0 or path[0] != '/' or path.len > out.len) return null;
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) return null;
        if (n + 1 + part.len > out.len) return null;
        out[n] = '/';
        @memcpy(out[n + 1 ..][0..part.len], part);
        n += 1 + part.len;
    }
    if (n == 0) {
        out[0] = '/';
        return out[0..1];
    }
    return out[0..n];
}

/// The folder above `path`, or null at the root.
pub fn parentOf(path: []const u8) ?[]const u8 {
    if (path.len <= 1) return null;
    const i = std.mem.lastIndexOfScalar(u8, path, '/') orelse return null;
    return if (i == 0) "/" else path[0..i];
}

/// A folder trust may be written for: not `/`, not the home folder and not a folder that contains it (a blanket trust).
pub fn writable(folder: []const u8, home: []const u8) bool {
    if (folder.len <= 1) return false;
    if (std.mem.eql(u8, folder, home)) return false;
    if (std.mem.startsWith(u8, home, folder) and home.len > folder.len and home[folder.len] == '/') return false;
    return true;
}

fn projectsOf(root: std.json.Value) ?std.json.ObjectMap {
    if (root != .object) return null;
    const p = root.object.get("projects") orelse return null;
    return if (p == .object) p.object else null;
}

fn acceptedAt(projects: std.json.ObjectMap, key: []const u8) bool {
    const e = projects.get(key) orelse return false;
    if (e != .object) return false;
    const v = e.object.get("hasTrustDialogAccepted") orelse return false;
    return v == .bool and v.bool;
}

/// Whether Claude Code trusts `folder` (already normalised): its own flag, else a trusted folder above it.
pub fn claudeStatus(gpa: std.mem.Allocator, json_text: []const u8, folder: []const u8) Status {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json_text, .{}) catch return .unknown;
    defer parsed.deinit();
    const projects = projectsOf(parsed.value) orelse return .not_trusted;
    if (acceptedAt(projects, folder)) return .trusted;
    var cur = parentOf(folder);
    while (cur) |c| : (cur = parentOf(c)) {
        if (c.len > 1 and acceptedAt(projects, c)) return .trusted_by_parent;
    }
    return .not_trusted;
}

/// `json_text` with `projects[folder].hasTrustDialogAccepted = true`. Every other key and value is kept, in order. The
/// text is parsed and written again with two-space indent, the way Claude writes it, so only the layout of numbers and
/// escapes can differ. Caller frees. Error when the text is not a JSON object.
pub fn claudeSetTrusted(gpa: std.mem.Allocator, json_text: []const u8, folder: []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.json.parseFromSliceLeaky(std.json.Value, a, json_text, .{});
    if (root != .object) return error.NotAnObject;
    const key = try a.dupe(u8, folder);
    var projects_val = root.object.get("projects") orelse blk: {
        try root.object.put(a, "projects", .{ .object = .empty });
        break :blk root.object.get("projects").?;
    };
    if (projects_val != .object) return error.NotAnObject;
    var entry = projects_val.object.get(key) orelse blk: {
        try projects_val.object.put(a, key, .{ .object = .empty });
        break :blk projects_val.object.get(key).?;
    };
    if (entry != .object) return error.NotAnObject;
    try entry.object.put(a, "hasTrustDialogAccepted", .{ .bool = true });
    // `get` returned copies of the small value structs; the maps they point at are shared, but a freshly made map is not.
    try projects_val.object.put(a, key, entry);
    try root.object.put(a, "projects", projects_val);
    return std.json.Stringify.valueAlloc(gpa, root, .{ .whitespace = .indent_2 });
}

test "normalize drops double and trailing slashes and refuses relative or .. paths" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/Users/a/b", normalize(&b, "/Users//a/./b/").?);
    try std.testing.expectEqualStrings("/", normalize(&b, "///").?);
    try std.testing.expect(normalize(&b, "a/b") == null);
    try std.testing.expect(normalize(&b, "/a/../b") == null);
    try std.testing.expect(normalize(&b, "") == null);
}

test "writable refuses the root, home and a folder above home" {
    try std.testing.expect(writable("/Users/a/Developer/x", "/Users/a"));
    try std.testing.expect(!writable("/Users/a", "/Users/a"));
    try std.testing.expect(!writable("/Users", "/Users/a"));
    try std.testing.expect(!writable("/", "/Users/a"));
    try std.testing.expect(writable("/Users/ab", "/Users/a"));
}

test "status: own flag, flag above, home never, missing" {
    const gpa = std.testing.allocator;
    const text =
        \\{"numStartups":3,"projects":{"/u/a":{"hasTrustDialogAccepted":false},"/u/a/dev":{"hasTrustDialogAccepted":true},"/u/b":{}}}
    ;
    try std.testing.expectEqual(Status.trusted, claudeStatus(gpa, text, "/u/a/dev"));
    try std.testing.expectEqual(Status.trusted_by_parent, claudeStatus(gpa, text, "/u/a/dev/wt/x"));
    try std.testing.expectEqual(Status.not_trusted, claudeStatus(gpa, text, "/u/a"));
    try std.testing.expectEqual(Status.not_trusted, claudeStatus(gpa, text, "/u/b"));
    try std.testing.expectEqual(Status.unknown, claudeStatus(gpa, "not json", "/u/a"));
    try std.testing.expectEqual(Status.not_trusted, claudeStatus(gpa, "{}", "/u/a"));
}

test "setting trust keeps every other key and adds only the one flag" {
    const gpa = std.testing.allocator;
    const text =
        \\{"keep":{"n":1,"s":"x","list":[1,2,{"k":null}]},"projects":{"/u/old":{"hasTrustDialogAccepted":true,"allowedTools":["a"]},"/u/b":{"other":5}},"tail":true}
    ;
    const out = try claudeSetTrusted(gpa, text, "/u/b");
    defer gpa.free(out);
    try std.testing.expectEqual(Status.trusted, claudeStatus(gpa, out, "/u/b"));
    try std.testing.expectEqual(Status.trusted, claudeStatus(gpa, out, "/u/old"));
    const p = try std.json.parseFromSlice(std.json.Value, gpa, out, .{});
    defer p.deinit();
    const o = p.value.object;
    try std.testing.expectEqual(@as(i64, 1), o.get("keep").?.object.get("n").?.integer);
    try std.testing.expectEqual(true, o.get("tail").?.bool);
    try std.testing.expectEqual(@as(i64, 5), o.get("projects").?.object.get("/u/b").?.object.get("other").?.integer);
    try std.testing.expectEqualStrings("a", o.get("projects").?.object.get("/u/old").?.object.get("allowedTools").?.array.items[0].string);
    // A new folder gets an entry, and the original keys keep their order.
    const out2 = try claudeSetTrusted(gpa, text, "/u/new");
    defer gpa.free(out2);
    try std.testing.expectEqual(Status.trusted, claudeStatus(gpa, out2, "/u/new"));
    try std.testing.expect(std.mem.indexOf(u8, out2, "\"keep\"").? < std.mem.indexOf(u8, out2, "\"projects\"").?);
    try std.testing.expect(std.mem.indexOf(u8, out2, "\"projects\"").? < std.mem.indexOf(u8, out2, "\"tail\"").?);
    try std.testing.expectError(error.NotAnObject, claudeSetTrusted(gpa, "[1]", "/u/x"));
}
