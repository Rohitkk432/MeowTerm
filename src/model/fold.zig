//! Where code can fold (Kore `FoldRegions.swift`, VS Code's default): by indentation. A line followed by lines
//! indented deeper folds up to the last of them. Blank lines inside count as part of the region but never end it,
//! and trailing blank lines stay outside. Pure Zig.
const std = @import("std");

pub const Regions = struct {
    /// Per line (0-based): the last line of the region that starts there, or -1.
    ends: []i32,

    pub fn deinit(self: Regions, gpa: std.mem.Allocator) void {
        gpa.free(self.ends);
    }

    pub fn endOf(self: Regions, line: usize) ?usize {
        if (line >= self.ends.len or self.ends[line] < 0) return null;
        return @intCast(self.ends[line]);
    }

    /// The regions that hold `line` (the one it starts too), innermost first, written to `out`.
    pub fn containing(self: Regions, line: usize, out: []usize) []usize {
        var n: usize = 0;
        var l: usize = @min(line, self.ends.len -| 1);
        while (true) {
            if (self.ends.len > 0 and self.ends[l] >= 0 and l <= line and line <= @as(usize, @intCast(self.ends[l])) and n < out.len) {
                out[n] = l;
                n += 1;
            }
            if (l == 0) break;
            l -= 1;
        }
        return out[0..n];
    }
};

/// Columns of leading white space; null for a blank line.
pub fn indentOf(line: []const u8, tab: usize) ?usize {
    var col: usize = 0;
    for (line) |c| switch (c) {
        ' ' => col += 1,
        '\t' => col += tab - col % tab,
        '\r' => {},
        else => return col,
    };
    return null;
}

pub fn compute(gpa: std.mem.Allocator, text: []const u8, tab_width: usize) !Regions {
    const tab = @max(tab_width, 1);
    var n_lines: usize = 1;
    for (text) |c| if (c == '\n') {
        n_lines += 1;
    };
    const ends = try gpa.alloc(i32, n_lines);
    errdefer gpa.free(ends);
    @memset(ends, -1);
    const Open = struct { line: usize, indent: usize };
    var open: std.ArrayList(Open) = .empty;
    defer open.deinit(gpa);
    var last_text: i64 = -1;
    var it = std.mem.splitScalar(u8, text, '\n');
    var line: usize = 0;
    while (it.next()) |raw| : (line += 1) {
        const ind = indentOf(raw, tab) orelse continue;
        while (open.items.len > 0 and open.items[open.items.len - 1].indent >= ind) {
            const top = open.pop().?;
            if (last_text > @as(i64, @intCast(top.line))) ends[top.line] = @intCast(last_text);
        }
        try open.append(gpa, .{ .line = line, .indent = ind });
        last_text = @intCast(line);
    }
    for (open.items) |top| if (last_text > @as(i64, @intCast(top.line))) {
        ends[top.line] = @intCast(last_text);
    };
    return .{ .ends = ends };
}

/// Indent guides of one line (Kore `guidePath`): how many 1 pt lines it draws, one per indent stop. A blank line
/// keeps the line above's count (`carried`); `carried` is updated for the next line.
pub fn guideLevels(line: []const u8, unit: usize, carried: *usize) usize {
    const u = @max(unit, 1);
    const cols = indentOf(line, u) orelse carried.*;
    carried.* = cols;
    return cols / u;
}

/// A text edit at `old_loc` of `old_len` UTF-16 units that changed the length by `delta`, applied to the folded
/// ranges (Kore `foldsEdited`): folds before the edit move with it, folds after it stay, and a fold the edit
/// touches opens (removed from `folds`, its new extent appended to `opened`). `T` has `location` and `length`.
pub fn edited(comptime T: type, gpa: std.mem.Allocator, folds: *std.ArrayList(T), opened: *std.ArrayList(T), old_loc: u64, old_len: u64, delta: i64) !void {
    var keep: usize = 0;
    for (folds.items) |f| {
        const old_end = old_loc + old_len;
        if (old_end <= f.location) {
            var m = f;
            m.location = @intCast(@as(i64, @intCast(f.location)) + delta);
            folds.items[keep] = m;
            keep += 1;
        } else if (old_loc >= f.location + f.length) {
            folds.items[keep] = f;
            keep += 1;
        } else {
            var o = f;
            o.length = @intCast(@max(0, @as(i64, @intCast(f.length)) + delta));
            try opened.append(gpa, o);
        }
    }
    folds.shrinkRetainingCapacity(keep);
}

/// The fold holding the selection end `index` of a range (a search hit, go to line), if the position is out of
/// sight: the first position, at the end of the fold's first line, is in sight.
pub fn hiding(comptime T: type, folds: []const T, index: u64) ?T {
    if (index == 0) return null;
    for (folds) |f| if (index - 1 >= f.location and index - 1 < f.location + f.length and index > f.location) return f;
    return null;
}

const TestSpan = struct { location: u64, length: u64 };

test "guides: one per indent stop, a blank line keeps the line above's" {
    var c: usize = 0;
    try std.testing.expectEqual(@as(usize, 0), guideLevels("a", 4, &c));
    try std.testing.expectEqual(@as(usize, 2), guideLevels("        b", 4, &c));
    try std.testing.expectEqual(@as(usize, 2), guideLevels("", 4, &c));
    try std.testing.expectEqual(@as(usize, 2), guideLevels("   ", 4, &c));
    try std.testing.expectEqual(@as(usize, 1), guideLevels("\tc", 4, &c));
    try std.testing.expectEqual(@as(usize, 1), guideLevels("      d", 4, &c)); // 6 columns: one full stop
}

test "folds survive edits: before moves, after stays, touched opens" {
    const gpa = std.testing.allocator;
    var folds: std.ArrayList(TestSpan) = .empty;
    defer folds.deinit(gpa);
    var opened: std.ArrayList(TestSpan) = .empty;
    defer opened.deinit(gpa);
    try folds.appendSlice(gpa, &.{ .{ .location = 10, .length = 20 }, .{ .location = 50, .length = 10 }, .{ .location = 80, .length = 5 } });
    // 3 characters typed at 0: every fold moves.
    try edited(TestSpan, gpa, &folds, &opened, 0, 0, 3);
    try std.testing.expectEqual(@as(usize, 3), folds.items.len);
    try std.testing.expectEqual(@as(u64, 13), folds.items[0].location);
    // An edit inside the middle fold (53..63 now) opens only that one.
    try edited(TestSpan, gpa, &folds, &opened, 55, 0, 1);
    try std.testing.expectEqual(@as(usize, 2), folds.items.len);
    try std.testing.expectEqual(@as(usize, 1), opened.items.len);
    try std.testing.expectEqual(@as(u64, 11), opened.items[0].length);
    try std.testing.expectEqual(@as(u64, 84), folds.items[1].location);
    // Typing at the end of the header line (the fold's first position) moves the fold; at its end it stays.
    opened.clearRetainingCapacity();
    try edited(TestSpan, gpa, &folds, &opened, 13, 0, 1);
    try std.testing.expectEqual(@as(u64, 14), folds.items[0].location);
    try edited(TestSpan, gpa, &folds, &opened, 34, 0, 1); // fold 14..34 ends at 34: after it
    try std.testing.expectEqual(@as(u64, 14), folds.items[0].location);
    try std.testing.expectEqual(@as(usize, 0), opened.items.len);
}

test "a position in a fold's hidden text reveals that fold only" {
    const folds = [_]TestSpan{ .{ .location = 10, .length = 20 }, .{ .location = 50, .length = 10 } };
    try std.testing.expect(hiding(TestSpan, &folds, 10) == null); // end of the header line is in sight
    try std.testing.expect(hiding(TestSpan, &folds, 11) != null);
    try std.testing.expectEqual(@as(u64, 10), hiding(TestSpan, &folds, 30).?.location);
    try std.testing.expect(hiding(TestSpan, &folds, 31) == null);
    try std.testing.expectEqual(@as(u64, 50), hiding(TestSpan, &folds, 55).?.location);
}

test "regions follow indentation; blank lines inside stay, trailing ones do not" {
    const gpa = std.testing.allocator;
    const r = try compute(gpa, "a\n  b\n\n  c\nd\n  e\n\n", 4);
    defer r.deinit(gpa);
    try std.testing.expectEqual(@as(?usize, 3), r.endOf(0)); // the blank line between b and c is inside
    try std.testing.expectEqual(@as(?usize, null), r.endOf(1));
    try std.testing.expectEqual(@as(?usize, 5), r.endOf(4)); // `e`'s region ends at e, not at the blank line after it
}

test "nested regions and the ones holding a line" {
    const gpa = std.testing.allocator;
    const r = try compute(gpa, "a\n  b\n    c\n    d\n  e\nf\n", 4);
    defer r.deinit(gpa);
    try std.testing.expectEqual(@as(?usize, 4), r.endOf(0));
    try std.testing.expectEqual(@as(?usize, 3), r.endOf(1));
    var buf: [8]usize = undefined;
    const held = r.containing(2, &buf);
    try std.testing.expectEqual(@as(usize, 2), held.len);
    try std.testing.expectEqual(@as(usize, 1), held[0]); // innermost first
    try std.testing.expectEqual(@as(usize, 0), held[1]);
}

test "tabs count to the tab width" {
    const gpa = std.testing.allocator;
    const r = try compute(gpa, "a\n\tb\n    c\n", 4);
    defer r.deinit(gpa);
    try std.testing.expectEqual(@as(?usize, 2), r.endOf(0)); // tab and four spaces are the same depth
    try std.testing.expectEqual(@as(?usize, null), r.endOf(1));
}
