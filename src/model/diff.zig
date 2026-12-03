//! A line diff of two texts as unified rows (for the Compare button of a file that changed on disk: the reference design
//! `FileDocument.compare` and `DiffLayout`). Hunks carry three lines of context. Pure Zig.
//! shortcut: the difference between the common head and tail is found with a table of lengths, so a change in
//! the middle of two huge files falls back to "everything replaced" past 4 million cells.
const std = @import("std");

pub const Kind = enum { hunk, context, add, remove };

pub const Row = struct {
    kind: Kind,
    /// The line, a slice of the input (empty for a hunk strip).
    text: []const u8 = "",
    old: ?usize = null,
    new: ?usize = null,
    /// For a hunk strip: `@@ −a,b +c,d @@`.
    old_start: usize = 0,
    old_count: usize = 0,
    new_start: usize = 0,
    new_count: usize = 0,
};

pub const Diff = struct {
    rows: std.ArrayList(Row) = .empty,
    added: usize = 0,
    removed: usize = 0,

    pub fn deinit(self: *Diff, gpa: std.mem.Allocator) void {
        self.rows.deinit(gpa);
    }
};

pub const context_lines: usize = 3;
const max_cells: usize = 4_000_000;

fn lines(gpa: std.mem.Allocator, text: []const u8) !std.ArrayList([]const u8) {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    if (text.len == 0) return out;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try out.append(gpa, l);
    // A final newline does not start another line.
    if (text[text.len - 1] == '\n') _ = out.pop();
    return out;
}

const Op = struct { kind: Kind, a: usize, b: usize };

/// Unified rows from `old` to `new`.
pub fn compare(gpa: std.mem.Allocator, old: []const u8, new: []const u8) !Diff {
    var a = try lines(gpa, old);
    defer a.deinit(gpa);
    var b = try lines(gpa, new);
    defer b.deinit(gpa);
    var ops: std.ArrayList(Op) = .empty;
    defer ops.deinit(gpa);
    var head: usize = 0;
    while (head < a.items.len and head < b.items.len and std.mem.eql(u8, a.items[head], b.items[head])) head += 1;
    var tail: usize = 0;
    while (tail < a.items.len - head and tail < b.items.len - head and std.mem.eql(u8, a.items[a.items.len - 1 - tail], b.items[b.items.len - 1 - tail])) tail += 1;
    for (0..head) |i| try ops.append(gpa, .{ .kind = .context, .a = i, .b = i });
    const am = a.items[head .. a.items.len - tail];
    const bm = b.items[head .. b.items.len - tail];
    try middle(gpa, am, bm, head, &ops);
    for (0..tail) |i| try ops.append(gpa, .{ .kind = .context, .a = a.items.len - tail + i, .b = b.items.len - tail + i });
    return group(gpa, ops.items, a.items, b.items);
}

/// The shortest edit between two runs of lines, by the table of longest common subsequence lengths.
fn middle(gpa: std.mem.Allocator, am: []const []const u8, bm: []const []const u8, base: usize, ops: *std.ArrayList(Op)) !void {
    const n = am.len;
    const m = bm.len;
    if (n == 0 or m == 0 or (n + 1) * (m + 1) > max_cells) {
        for (0..n) |i| try ops.append(gpa, .{ .kind = .remove, .a = base + i, .b = 0 });
        for (0..m) |j| try ops.append(gpa, .{ .kind = .add, .a = 0, .b = base + j });
        return;
    }
    const w = m + 1;
    const t = try gpa.alloc(u32, (n + 1) * w);
    defer gpa.free(t);
    @memset(t, 0);
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        var j: usize = m;
        while (j > 0) {
            j -= 1;
            t[i * w + j] = if (std.mem.eql(u8, am[i], bm[j])) t[(i + 1) * w + j + 1] + 1 else @max(t[(i + 1) * w + j], t[i * w + j + 1]);
        }
    }
    var x: usize = 0;
    var y: usize = 0;
    while (x < n or y < m) {
        if (x < n and y < m and std.mem.eql(u8, am[x], bm[y])) {
            try ops.append(gpa, .{ .kind = .context, .a = base + x, .b = base + y });
            x += 1;
            y += 1;
        } else if (x < n and (y == m or t[(x + 1) * w + y] >= t[x * w + y + 1])) {
            try ops.append(gpa, .{ .kind = .remove, .a = base + x, .b = 0 });
            x += 1;
        } else {
            try ops.append(gpa, .{ .kind = .add, .a = 0, .b = base + y });
            y += 1;
        }
    }
}

fn group(gpa: std.mem.Allocator, ops: []const Op, a: []const []const u8, b: []const []const u8) !Diff {
    var d = Diff{};
    errdefer d.deinit(gpa);
    var k: usize = 0;
    while (k < ops.len) {
        // The next change; none left ends the diff.
        while (k < ops.len and ops[k].kind == .context) k += 1;
        if (k >= ops.len) break;
        const start = k -| context_lines;
        // Walk to the end of the hunk: changes closer together than twice the context share it.
        var end = k;
        var last_change = k;
        while (end < ops.len) : (end += 1) {
            if (ops[end].kind != .context) last_change = end else if (end - last_change > 2 * context_lines) break;
        }
        const stop = @min(ops.len, last_change + 1 + context_lines);
        // Line numbers at the start of the hunk.
        var old_no: usize = 1;
        var new_no: usize = 1;
        for (ops[0..start]) |o| switch (o.kind) {
            .context => {
                old_no += 1;
                new_no += 1;
            },
            .remove => old_no += 1,
            .add => new_no += 1,
            .hunk => {},
        };
        var oc: usize = 0;
        var nc: usize = 0;
        for (ops[start..stop]) |o| switch (o.kind) {
            .context => {
                oc += 1;
                nc += 1;
            },
            .remove => oc += 1,
            .add => nc += 1,
            .hunk => {},
        };
        try d.rows.append(gpa, .{ .kind = .hunk, .old_start = old_no, .old_count = oc, .new_start = new_no, .new_count = nc });
        for (ops[start..stop]) |o| switch (o.kind) {
            .context => {
                try d.rows.append(gpa, .{ .kind = .context, .text = a[o.a], .old = old_no, .new = new_no });
                old_no += 1;
                new_no += 1;
            },
            .remove => {
                try d.rows.append(gpa, .{ .kind = .remove, .text = a[o.a], .old = old_no });
                old_no += 1;
                d.removed += 1;
            },
            .add => {
                try d.rows.append(gpa, .{ .kind = .add, .text = b[o.b], .new = new_no });
                new_no += 1;
                d.added += 1;
            },
            .hunk => {},
        };
        k = stop;
    }
    return d;
}

test "one changed line shows with its context" {
    const gpa = std.testing.allocator;
    var d = try compare(gpa, "a\nb\nc\nd\ne\nf\ng\nh\ni\n", "a\nb\nc\nd\nX\nf\ng\nh\ni\n");
    defer d.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), d.added);
    try std.testing.expectEqual(@as(usize, 1), d.removed);
    // hunk strip, 3 lines before, the pair, 3 lines after
    try std.testing.expectEqual(@as(usize, 1 + 3 + 2 + 3), d.rows.items.len);
    try std.testing.expectEqual(Kind.hunk, d.rows.items[0].kind);
    try std.testing.expectEqual(@as(usize, 2), d.rows.items[0].old_start);
    try std.testing.expectEqual(@as(usize, 7), d.rows.items[0].old_count);
    try std.testing.expectEqualStrings("e", d.rows.items[4].text);
    try std.testing.expectEqual(Kind.remove, d.rows.items[4].kind);
    try std.testing.expectEqual(@as(?usize, 5), d.rows.items[4].old);
    try std.testing.expectEqual(Kind.add, d.rows.items[5].kind);
    try std.testing.expectEqual(@as(?usize, 5), d.rows.items[5].new);
}

test "far apart changes make two hunks, near ones share one" {
    const gpa = std.testing.allocator;
    var text: [30][]const u8 = undefined;
    for (&text, 0..) |*t, i| t.* = if (i % 2 == 0) "even" else "odd";
    const old = try std.mem.join(gpa, "\n", &text);
    defer gpa.free(old);
    var changed = text;
    changed[2] = "NEW";
    changed[25] = "NEW";
    const new = try std.mem.join(gpa, "\n", &changed);
    defer gpa.free(new);
    var d = try compare(gpa, old, new);
    defer d.deinit(gpa);
    var hunks: usize = 0;
    for (d.rows.items) |r| if (r.kind == .hunk) {
        hunks += 1;
    };
    try std.testing.expectEqual(@as(usize, 2), hunks);
    changed[25] = text[25];
    changed[6] = "NEW";
    const near = try std.mem.join(gpa, "\n", &changed);
    defer gpa.free(near);
    var e = try compare(gpa, old, near);
    defer e.deinit(gpa);
    hunks = 0;
    for (e.rows.items) |r| if (r.kind == .hunk) {
        hunks += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), hunks);
}

test "added and removed lines, and equal texts" {
    const gpa = std.testing.allocator;
    var same = try compare(gpa, "x\ny\n", "x\ny\n");
    defer same.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 0), same.rows.items.len);
    var grown = try compare(gpa, "", "one\ntwo\n");
    defer grown.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), grown.added);
    try std.testing.expectEqual(@as(usize, 0), grown.removed);
    var shrunk = try compare(gpa, "one\ntwo\nthree\n", "one\nthree\n");
    defer shrunk.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), shrunk.removed);
    try std.testing.expectEqual(@as(usize, 0), shrunk.added);
}
