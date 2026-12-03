//! Which lines of a file differ from the last commit (Kore `LineChanges`, the editor's change bars). The
//! reader runs `git diff --unified=0` and this parses the hunk headers: lines added or modified get a bar,
//! and a place where lines were removed gets a triangle. A hunk keeps the old text for the peek. Pure Zig.
const std = @import("std");

pub const Mark = enum { added, modified };

pub const Hunk = struct {
    /// 1-based first line in the new file, and how many lines it covers (0 for a pure deletion).
    new_start: usize,
    new_len: usize,
    old_start: usize,
    old_len: usize,
    /// The removed lines' text (without the `-`), newline separated; owned.
    old_text: []u8,
};

pub const Changes = struct {
    gpa: std.mem.Allocator,
    hunks: std.ArrayList(Hunk) = .empty,

    pub fn deinit(self: *Changes) void {
        for (self.hunks.items) |h| self.gpa.free(h.old_text);
        self.hunks.deinit(self.gpa);
    }

    /// The bar of a 0-based line.
    pub fn markOf(self: *const Changes, line: usize) ?Mark {
        const n = line + 1;
        for (self.hunks.items) |h| {
            if (h.new_len > 0 and n >= h.new_start and n < h.new_start + h.new_len) return if (h.old_len == 0) .added else .modified;
        }
        return null;
    }

    /// True when lines were removed just above the 0-based line.
    pub fn deletionAbove(self: *const Changes, line: usize) bool {
        for (self.hunks.items) |h| if (h.new_len == 0 and h.old_len > 0 and h.new_start + 1 == line + 1) return true;
        return false;
    }

    /// Lines were added (`delta` > 0) or removed (< 0) by an edit that left the caret on 1-based `caret`: the bars below it
    /// move with the text, and the hunk it is in grows or shrinks (Kore keeps its bars on their lines while typing).
    /// The next read of git replaces all of it.
    pub fn shift(self: *Changes, caret: usize, delta: i64) void {
        if (delta == 0) return;
        // The first line that moved: just under where lines were added, or under the caret where they were removed.
        const first_moved: i64 = if (delta > 0) @as(i64, @intCast(caret)) - delta + 1 else @as(i64, @intCast(caret)) + 1;
        for (self.hunks.items) |*h| {
            const start: i64 = @intCast(h.new_start);
            const len: i64 = @intCast(h.new_len);
            if (start >= first_moved) {
                h.new_start = @intCast(@max(start + delta, 1));
            } else if (len > 0 and start + len > first_moved - 1 and start <= first_moved - 1) {
                h.new_len = @intCast(@max(len + delta, 1));
            }
        }
    }

    /// The hunk a click on a 0-based line opens.
    pub fn hunkAt(self: *const Changes, line: usize) ?Hunk {
        const n = line + 1;
        for (self.hunks.items) |h| {
            if (h.new_len > 0 and n >= h.new_start and n < h.new_start + h.new_len) return h;
            if (h.new_len == 0 and h.new_start + 1 == n) return h;
        }
        return null;
    }
};

fn num(s: []const u8, i: *usize) ?usize {
    const st = i.*;
    while (i.* < s.len and std.ascii.isDigit(s[i.*])) i.* += 1;
    if (i.* == st) return null;
    return std.fmt.parseInt(usize, s[st..i.*], 10) catch null;
}

/// Parses `@@ -a[,b] +c[,d] @@` and the `-` lines after it, from the output of `git diff --unified=0`.
pub fn parse(gpa: std.mem.Allocator, diff: []const u8) !Changes {
    var out = Changes{ .gpa = gpa };
    errdefer out.deinit();
    var old_text: std.ArrayList(u8) = .empty;
    defer old_text.deinit(gpa);
    var cur: ?Hunk = null;
    var it = std.mem.splitScalar(u8, diff, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "@@ -")) {
            if (cur) |*h| {
                h.old_text = try old_text.toOwnedSlice(gpa);
                try out.hunks.append(gpa, h.*);
            }
            old_text.clearRetainingCapacity();
            var i: usize = 4;
            const os = num(line, &i) orelse continue;
            var ol: usize = 1;
            if (i < line.len and line[i] == ',') {
                i += 1;
                ol = num(line, &i) orelse 1;
            }
            while (i < line.len and line[i] != '+') i += 1;
            i += 1;
            const ns = num(line, &i) orelse continue;
            var nl: usize = 1;
            if (i < line.len and line[i] == ',') {
                i += 1;
                nl = num(line, &i) orelse 1;
            }
            cur = .{ .new_start = ns, .new_len = nl, .old_start = os, .old_len = ol, .old_text = &.{} };
        } else if (cur != null and line.len > 0 and line[0] == '-' and !std.mem.startsWith(u8, line, "---")) {
            if (old_text.items.len > 0) try old_text.append(gpa, '\n');
            try old_text.appendSlice(gpa, line[1..]);
        }
    }
    if (cur) |*h| {
        h.old_text = try old_text.toOwnedSlice(gpa);
        try out.hunks.append(gpa, h.*);
    }
    return out;
}

/// The changes of `path` against HEAD; null when git has nothing to say (not a repository, untracked file).
/// Blocks: call from a worker thread.
pub fn read(gpa: std.mem.Allocator, folder: []const u8, path: []const u8) ?Changes {
    const fsutil = @import("../agent/fsutil.zig");
    var buf: [4096]u8 = undefined;
    const cmd = std.fmt.bufPrintSentinel(&buf, "git -C '{s}' diff --no-color --no-ext-diff --unified=0 HEAD -- '{s}' 2>/dev/null", .{ folder, path }, 0) catch return null;
    // A quote in either name would end the string: not worth a bar.
    if (std.mem.indexOfScalar(u8, folder, '\'') != null or std.mem.indexOfScalar(u8, path, '\'') != null) return null;
    const out = fsutil.runShell(gpa, cmd, 4 << 20) orelse return null;
    defer gpa.free(out);
    return parse(gpa, out) catch null;
}

test "hunks give bars, deletions and the old text" {
    const gpa = std.testing.allocator;
    const diff =
        \\diff --git a/x b/x
        \\--- a/x
        \\+++ b/x
        \\@@ -3,0 +4,2 @@
        \\+new1
        \\+new2
        \\@@ -10 +12 @@
        \\-old
        \\+changed
        \\@@ -20,2 +21,0 @@
        \\-gone1
        \\-gone2
    ;
    var c = try parse(gpa, diff);
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 3), c.hunks.items.len);
    try std.testing.expectEqual(Mark.added, c.markOf(3).?); // line 4, 0-based 3
    try std.testing.expectEqual(Mark.added, c.markOf(4).?);
    try std.testing.expect(c.markOf(5) == null);
    try std.testing.expectEqual(Mark.modified, c.markOf(11).?);
    try std.testing.expectEqualStrings("old", c.hunks.items[1].old_text);
    // lines were removed after line 21 (0-based 21 is the first line after it)
    try std.testing.expect(c.deletionAbove(21));
    try std.testing.expectEqualStrings("gone1\ngone2", c.hunkAt(21).?.old_text);
    try std.testing.expect(c.hunkAt(0) == null);
}

test "bars move with lines added or removed above them, and the hunk being typed in grows" {
    const gpa = std.testing.allocator;
    var c = try parse(gpa, "@@ -2,0 +3,2 @@\n@@ -9 +11 @@\n-x\n");
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 2), c.hunks.items.len);
    // A line is added on line 1: both bars move down one.
    c.shift(2, 1);
    try std.testing.expectEqual(@as(usize, 4), c.hunks.items[0].new_start);
    try std.testing.expectEqual(@as(usize, 12), c.hunks.items[1].new_start);
    // A line is added inside the first hunk (caret on its second line): it grows, the second moves.
    c.shift(5, 1);
    try std.testing.expectEqual(@as(usize, 3), c.hunks.items[0].new_len);
    try std.testing.expectEqual(@as(usize, 13), c.hunks.items[1].new_start);
    // A line removed above both.
    c.shift(1, -1);
    try std.testing.expectEqual(@as(usize, 3), c.hunks.items[0].new_start);
    try std.testing.expectEqual(@as(usize, 12), c.hunks.items[1].new_start);
}
