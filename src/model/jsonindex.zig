//! The JSON tree (Kore `JSONIndex.swift`, `JSONRenderer`): a document as flat nodes in document order, each with its
//! key or index, a value and its children, so the outline view asks for rows by number. Like Kore the nodes point
//! back into the file's bytes and nothing is decoded: strings keep their escapes, numbers read as written, and an
//! object keeps every member, a repeated key included. Copy Value decodes a string. Pure Zig.
const std = @import("std");

pub const Kind = enum { object, array, string, number, boolean, null_ };

pub const Node = struct {
    /// The key as written (escapes kept) for an object's member; empty for the root and for array items.
    label: []const u8,
    kind: Kind,
    /// Scalars: the value as written (a string without its quotes); containers: "{3 keys}" or "[12 items]".
    text: []const u8,
    first: u32 = 0,
    count: u32 = 0,
    /// The container holding it; `no_parent` for the root.
    parent: u32 = no_parent,
    /// The node's JSON as written: where it starts in `Tree.data` and how long it is (a string with its quotes).
    src_start: u32 = 0,
    src_len: u32 = 0,
};

pub const no_parent: u32 = std.math.maxInt(u32);

pub const Tree = struct {
    arena: std.heap.ArenaAllocator,
    /// The file's bytes (a copy; every slice in a node points here).
    data: []const u8,
    nodes: []Node,
    /// Children of every container, back to back; a node's are `kids[first .. first + count]`.
    kids: []u32,
    /// The top-level values: one for JSON, one a line for JSON Lines.
    roots: []u32,
    /// JSON Lines: each root's 1-based line in the file; empty for JSON (Kore `rootLines`).
    root_lines: []u32,

    pub fn deinit(self: *Tree) void {
        self.arena.deinit();
    }

    pub fn children(self: *const Tree, i: usize) []const u32 {
        const n = self.nodes[i];
        return self.kids[n.first .. n.first + n.count];
    }

    /// The node's JSON as written in the file (Kore `source`).
    pub fn source(self: *const Tree, i: usize) []const u8 {
        const n = self.nodes[i];
        return self.data[n.src_start .. n.src_start + n.src_len];
    }

    /// What Copy Value puts on the pasteboard: a string decoded, anything else as written (Kore `copyValue`).
    /// Owned by `a`.
    pub fn copyText(self: *const Tree, a: std.mem.Allocator, i: usize) std.mem.Allocator.Error![]u8 {
        const src = self.source(i);
        if (self.nodes[i].kind != .string) return a.dupe(u8, src);
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const decoded = std.json.parseFromSliceLeaky([]const u8, arena.allocator(), src, .{}) catch return a.dupe(u8, self.nodes[i].text);
        return a.dupe(u8, decoded);
    }
};

pub const Error = error{ BadJson, OutOfMemory };

/// The state while a tree is built: nodes, the children of each container, and the children of the containers
/// still open (`pending`, so a container's children end up back to back).
const Build = struct {
    a: std.mem.Allocator,
    data: []const u8,
    nodes: std.ArrayList(Node) = .empty,
    kids: std.ArrayList(u32) = .empty,
    pending: std.ArrayList(u32) = .empty,
    open: std.ArrayList(Open) = .empty,

    const Open = struct { node: u32, base: u32, is_obj: bool };

    fn skipSpace(self: *Build, end: usize, pos: *usize) void {
        while (pos.* < end) switch (self.data[pos.*]) {
            ' ', '\t', '\n', '\r' => pos.* += 1,
            else => return,
        };
    }

    /// A string whose opening quote is at `pos`: its contents, leaving `pos` after the closing quote.
    fn string(self: *Build, end: usize, pos: *usize) Error![]const u8 {
        pos.* += 1;
        const start = pos.*;
        while (pos.* < end) switch (self.data[pos.*]) {
            '"' => {
                const s = self.data[start..pos.*];
                pos.* += 1;
                return s;
            },
            '\\' => pos.* += 2,
            '\n' => return error.BadJson,
            else => pos.* += 1,
        };
        return error.BadJson;
    }

    /// `"key":`, leaving `pos` at the value.
    fn memberKey(self: *Build, end: usize, pos: *usize) Error![]const u8 {
        self.skipSpace(end, pos);
        if (pos.* >= end or self.data[pos.*] != '"') return error.BadJson;
        const k = try self.string(end, pos);
        self.skipSpace(end, pos);
        if (pos.* >= end or self.data[pos.*] != ':') return error.BadJson;
        pos.* += 1;
        return k;
    }

    fn literal(self: *Build, end: usize, pos: *usize, word: []const u8) Error!void {
        if (pos.* + word.len > end or !std.mem.eql(u8, self.data[pos.* .. pos.* + word.len], word)) return error.BadJson;
        pos.* += word.len;
    }

    fn parentNow(self: *const Build) u32 {
        return if (self.open.items.len == 0) no_parent else self.open.items[self.open.items.len - 1].node;
    }

    /// Closes the innermost container, whose closing bracket was just read: its children are laid out.
    fn closeTop(self: *Build, pos: usize) Error!u32 {
        const top = self.open.pop().?;
        const n = &self.nodes.items[top.node];
        const kids = self.pending.items[top.base..];
        n.first = @intCast(self.kids.items.len);
        n.count = @intCast(kids.len);
        try self.kids.appendSlice(self.a, kids);
        self.pending.shrinkRetainingCapacity(top.base);
        n.src_len = @intCast(pos - n.src_start);
        const word: []const u8 = if (top.is_obj) (if (kids.len == 1) "key" else "keys") else (if (kids.len == 1) "item" else "items");
        n.text = try std.fmt.allocPrint(self.a, "{c}{d} {s}{c}", .{ @as(u8, if (top.is_obj) '{' else '['), kids.len, word, @as(u8, if (top.is_obj) '}' else ']') });
        return top.node;
    }

    /// One value at `pos` with its subtree, up to `end`, iteratively (a deep file cannot overflow the stack).
    /// Returns its node.
    fn value(self: *Build, end: usize, pos: *usize) Error!u32 {
        var key: []const u8 = "";
        while (true) {
            self.skipSpace(end, pos);
            if (pos.* >= end) return error.BadJson;
            const c = self.data[pos.*];
            var v: u32 = undefined;
            if (c == '{' or c == '[') {
                const is_obj = c == '{';
                v = @intCast(self.nodes.items.len);
                try self.nodes.append(self.a, .{ .label = key, .kind = if (is_obj) .object else .array, .text = "", .parent = self.parentNow(), .src_start = @intCast(pos.*) });
                try self.open.append(self.a, .{ .node = v, .base = @intCast(self.pending.items.len), .is_obj = is_obj });
                pos.* += 1;
                self.skipSpace(end, pos);
                if (pos.* < end and self.data[pos.*] == (if (is_obj) @as(u8, '}') else ']')) {
                    pos.* += 1;
                    v = try self.closeTop(pos.*);
                } else {
                    key = if (is_obj) try self.memberKey(end, pos) else "";
                    continue;
                }
            } else {
                v = try self.scalar(end, pos, key);
            }
            // After a value: a comma and the next member, or the closing bracket of the open container.
            while (true) {
                if (self.open.items.len == 0) return v;
                const top = self.open.items[self.open.items.len - 1];
                try self.pending.append(self.a, v);
                self.skipSpace(end, pos);
                if (pos.* >= end) return error.BadJson;
                const b = self.data[pos.*];
                if (b == ',') {
                    pos.* += 1;
                    key = if (top.is_obj) try self.memberKey(end, pos) else "";
                    break;
                }
                if (b != (if (top.is_obj) @as(u8, '}') else ']')) return error.BadJson;
                pos.* += 1;
                v = try self.closeTop(pos.*);
            }
        }
    }

    fn scalar(self: *Build, end: usize, pos: *usize, key: []const u8) Error!u32 {
        const start = pos.*;
        var kind: Kind = undefined;
        var text: []const u8 = undefined;
        switch (self.data[start]) {
            '"' => {
                kind = .string;
                text = try self.string(end, pos);
            },
            '-', '0'...'9' => {
                kind = .number;
                while (pos.* < end) : (pos.* += 1) switch (self.data[pos.*]) {
                    '0'...'9', '-', '+', '.', 'e', 'E' => {},
                    else => break,
                };
                text = self.data[start..pos.*];
            },
            't' => {
                try self.literal(end, pos, "true");
                kind = .boolean;
                text = "true";
            },
            'f' => {
                try self.literal(end, pos, "false");
                kind = .boolean;
                text = "false";
            },
            'n' => {
                try self.literal(end, pos, "null");
                kind = .null_;
                text = "null";
            },
            else => return error.BadJson,
        }
        const at: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(self.a, .{ .label = key, .kind = kind, .text = text, .parent = self.parentNow(), .src_start = @intCast(start), .src_len = @intCast(pos.* - start) });
        return at;
    }
};

fn finish(arena: std.heap.ArenaAllocator, b: *Build, roots: []u32, root_lines: []u32) Tree {
    return .{ .arena = arena, .data = b.data, .nodes = b.nodes.items, .kids = b.kids.items, .roots = roots, .root_lines = root_lines };
}

/// The file's bytes into the arena, without a byte order mark (the offsets count from the copy).
fn copyBytes(a: std.mem.Allocator, text: []const u8) Error![]u8 {
    if (text.len > std.math.maxInt(u32)) return error.BadJson;
    const bom = std.mem.startsWith(u8, text, "\xEF\xBB\xBF");
    return a.dupe(u8, text[if (bom) 3 else 0..]);
}

/// Parses `text`; `BadJson` when it is not one JSON value.
pub fn parse(gpa: std.mem.Allocator, text: []const u8) Error!Tree {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var b = Build{ .a = a, .data = try copyBytes(a, text) };
    var pos: usize = 0;
    const root = try b.value(b.data.len, &pos);
    b.skipSpace(b.data.len, &pos);
    if (pos < b.data.len) return error.BadJson;
    const roots = try a.dupe(u32, &.{root});
    return finish(arena, &b, roots, &.{});
}

/// JSON Lines: a value a line, blank lines skipped. `BadJson` names the first bad line (1-based) in `bad_line`;
/// a file with no value at all is bad too (Kore: "The file is empty").
pub fn parseLines(gpa: std.mem.Allocator, text: []const u8, bad_line: *usize) Error!Tree {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var b = Build{ .a = a, .data = try copyBytes(a, text) };
    var roots: std.ArrayList(u32) = .empty;
    var lines: std.ArrayList(u32) = .empty;
    var n: u32 = 0;
    var line_start: usize = 0;
    while (line_start <= b.data.len) {
        const nl = std.mem.indexOfScalarPos(u8, b.data, line_start, '\n') orelse b.data.len;
        n += 1;
        var pos = line_start;
        b.skipSpace(nl, &pos);
        if (pos < nl) {
            const root = b.value(nl, &pos) catch |e| switch (e) {
                error.OutOfMemory => return e,
                else => {
                    bad_line.* = n;
                    return error.BadJson;
                },
            };
            b.skipSpace(nl, &pos);
            if (pos < nl) {
                bad_line.* = n;
                return error.BadJson;
            }
            try roots.append(a, root);
            try lines.append(a, n);
        }
        line_start = nl + 1;
    }
    if (roots.items.len == 0) {
        bad_line.* = 1;
        return error.BadJson;
    }
    return finish(arena, &b, roots.items, lines.items);
}

/// One row of the drawn tree: a node, its depth, and its position when it sits in an array (else -1).
pub const Row = struct { node: u32, depth: u32, ordinal: i32 };

/// The rows of what is open, depth first, iteratively (Kore `TreeCanvas.rebuild`). With `keep` only those nodes show,
/// and every one of them is open (a filter is on). `out` is cleared first.
pub fn buildRows(gpa: std.mem.Allocator, t: *const Tree, expanded: []const bool, keep: ?[]const bool, out: *std.ArrayList(Row)) !void {
    out.clearRetainingCapacity();
    var stack: std.ArrayList(Row) = .empty;
    defer stack.deinit(gpa);
    var i = t.roots.len;
    while (i > 0) {
        i -= 1;
        try stack.append(gpa, .{ .node = t.roots[i], .depth = 0, .ordinal = -1 });
    }
    while (stack.pop()) |row| {
        if (keep) |k| if (!k[row.node]) continue;
        try out.append(gpa, row);
        const n = t.nodes[row.node];
        if (n.count == 0) continue;
        if (keep == null and !expanded[row.node]) continue;
        const kids = t.children(row.node);
        const in_array = n.kind == .array;
        var k = kids.len;
        while (k > 0) {
            k -= 1;
            try stack.append(gpa, .{ .node = kids[k], .depth = row.depth + 1, .ordinal = if (in_array) @intCast(k) else -1 });
        }
    }
}

/// The roots open, and their children too while that stays a screenful or so (Kore `defaultExpanded`): up to 200
/// roots, and the containers under them until 5,000 children have been opened.
pub fn defaultExpanded(t: *const Tree, expanded: []bool) void {
    @memset(expanded, false);
    if (t.roots.len > 200) return;
    for (t.roots) |r| if (t.nodes[r].count > 0) {
        expanded[r] = true;
    };
    var budget: i64 = 5_000;
    for (t.roots) |r| {
        if (!expanded[r]) continue;
        for (t.children(r)) |k| {
            if (t.nodes[k].count == 0) continue;
            budget -= t.nodes[k].count;
            if (budget < 0) return;
            expanded[k] = true;
        }
    }
}

/// The root a node sits under.
pub fn rootOf(t: *const Tree, node: usize) usize {
    var cur = node;
    while (t.nodes[cur].parent != no_parent) cur = t.nodes[cur].parent;
    return cur;
}

/// The JSON Lines line of the root over `node`, or null for a JSON file.
pub fn lineOf(t: *const Tree, node: usize) ?u32 {
    if (t.root_lines.len == 0) return null;
    const r = rootOf(t, node);
    for (t.roots, 0..) |x, i| if (x == r) return t.root_lines[i];
    return null;
}

/// `$.users[0].name`; a key that is not an identifier is bracketed (Kore `JSONTreeCanvas.path`).
pub fn path(a: std.mem.Allocator, t: *const Tree, node: usize) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(a);
    var cur = node;
    while (t.nodes[cur].parent != no_parent) {
        const n = t.nodes[cur];
        const parent: usize = n.parent;
        if (t.nodes[parent].kind == .array) {
            const at = std.mem.indexOfScalar(u32, t.children(parent), @intCast(cur)) orelse 0;
            try parts.append(a, try std.fmt.allocPrint(a, "[{d}]", .{at}));
        } else {
            const plain = n.label.len > 0 and !std.ascii.isDigit(n.label[0]) and for (n.label) |ch| {
                if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '$' or ch >= 0x80)) break false;
            } else true;
            if (plain) {
                try parts.append(a, try std.fmt.allocPrint(a, ".{s}", .{n.label}));
            } else {
                var esc: std.ArrayList(u8) = .empty;
                defer esc.deinit(a);
                for (n.label) |ch| {
                    if (ch == '"') try esc.append(a, '\\');
                    try esc.append(a, ch);
                }
                try parts.append(a, try std.fmt.allocPrint(a, "[\"{s}\"]", .{esc.items}));
            }
        }
        cur = parent;
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.append(a, '$');
    var i = parts.items.len;
    while (i > 0) {
        i -= 1;
        try out.appendSlice(a, parts.items[i]);
        a.free(parts.items[i]);
    }
    return out.toOwnedSlice(a);
}

/// Which nodes a filter keeps (Kore `JSONTreeCanvas.setFilter`): those whose key or scalar value holds `query`
/// (case ignored), and the containers above them. `keep` and `hit` have one entry per node: `hit` marks the matches
/// themselves (drawn lit), `keep` the rows that show. Returns the number of matches.
pub fn filter(t: *const Tree, query: []const u8, keep: []bool, hit: []bool) usize {
    @memset(keep, false);
    @memset(hit, false);
    if (query.len == 0) return 0;
    var matches: usize = 0;
    for (t.nodes, 0..) |n, i| {
        const is_hit = std.ascii.findIgnoreCase(n.label, query) != null or (n.kind != .object and n.kind != .array and std.ascii.findIgnoreCase(n.text, query) != null);
        if (!is_hit) continue;
        matches += 1;
        hit[i] = true;
        var cur: usize = i;
        while (true) {
            if (keep[cur]) break;
            keep[cur] = true;
            if (t.nodes[cur].parent == no_parent) break;
            cur = t.nodes[cur].parent;
        }
    }
    return matches;
}

/// Why one document does not parse, and the line the scanner stopped on.
fn explain(gpa: std.mem.Allocator, text: []const u8, line_out: *usize) []const u8 {
    var scanner = std.json.Scanner.initCompleteInput(gpa, text);
    defer scanner.deinit();
    var diag = std.json.Diagnostics{};
    scanner.enableDiagnostics(&diag);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const why: []const u8 = if (std.json.parseFromTokenSourceLeaky(std.json.Value, arena.allocator(), &scanner, .{})) |_| "unexpected content" else |e| switch (e) {
        error.UnexpectedEndOfInput => "unexpected end of input",
        error.OutOfMemory => "out of memory",
        else => "syntax error",
    };
    line_out.* = diag.getLine();
    return why;
}

/// "This JSON couldn't be parsed: line 214, unexpected end of input. Showing the source." (Kore's notice text).
/// `line_out` gets the bad line: the source opens with the caret there.
pub fn failureText(gpa: std.mem.Allocator, text: []const u8, lines: bool, buf: []u8, line_out: *usize) []const u8 {
    var line: usize = 1;
    var why: []const u8 = "syntax error";
    if (lines) {
        var bad: usize = 1;
        if (parseLines(gpa, text, &bad)) |t| {
            var tt = t;
            tt.deinit();
        } else |_| {}
        line = bad;
        var it = std.mem.splitScalar(u8, text, '\n');
        var n: usize = 0;
        while (it.next()) |raw| {
            n += 1;
            if (n != bad) continue;
            var inner: usize = 1;
            const trimmed = std.mem.trim(u8, raw, " \t\r");
            why = if (trimmed.len == 0) "the file is empty" else explain(gpa, trimmed, &inner);
            break;
        }
    } else why = explain(gpa, text, &line);
    line_out.* = line;
    return std.fmt.bufPrint(buf, "This JSON couldn't be parsed: line {d}, {s}. Showing the source.", .{ line, why }) catch "This JSON couldn't be parsed. Showing the source.";
}

test "a path names keys with dots and brackets, an array by position" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "{\"users\":[{\"name\":\"a\",\"first-name\":\"b\"}]}");
    defer t.deinit();
    const users = t.children(0)[0];
    const user = t.children(users)[0];
    const name = t.children(user)[0];
    const first = t.children(user)[1];
    const p1 = try path(gpa, &t, name);
    defer gpa.free(p1);
    try std.testing.expectEqualStrings("$.users[0].name", p1);
    const p2 = try path(gpa, &t, first);
    defer gpa.free(p2);
    try std.testing.expectEqualStrings("$.users[0][\"first-name\"]", p2);
}

test "a filter keeps the matches and the containers above them" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "{\"a\":{\"x\":\"Meow\"},\"b\":[1,2],\"meow\":3}");
    defer t.deinit();
    const keep = try gpa.alloc(bool, t.nodes.len);
    defer gpa.free(keep);
    const hit = try gpa.alloc(bool, t.nodes.len);
    defer gpa.free(hit);
    try std.testing.expectEqual(@as(usize, 2), filter(&t, "meow", keep, hit));
    try std.testing.expect(keep[0]);
    const a = t.children(0)[0];
    const b = t.children(0)[1];
    try std.testing.expect(keep[a] and keep[t.children(a)[0]]);
    try std.testing.expect(!keep[b]);
    try std.testing.expectEqual(@as(usize, 0), filter(&t, "", keep, hit));
}

test "a bad document says its line" {
    var buf: [200]u8 = undefined;
    var line: usize = 0;
    const m = failureText(std.testing.allocator, "{\n  \"a\": 1,\n  \"b\": }", false, &buf, &line);
    try std.testing.expect(std.mem.startsWith(u8, m, "This JSON couldn't be parsed: line 3"));
    try std.testing.expectEqual(@as(usize, 3), line);
}

test "JSON Lines: a root a line, numbered, blank lines skipped, the bad line named" {
    const gpa = std.testing.allocator;
    var bad: usize = 0;
    var t = try parseLines(gpa, "{\"a\":1}\n\n[1,2]\n 3 \n", &bad);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 3), t.roots.len);
    try std.testing.expectEqualSlices(u32, &.{ 1, 3, 4 }, t.root_lines);
    try std.testing.expectEqual(Kind.array, t.nodes[t.roots[1]].kind);
    try std.testing.expectEqual(no_parent, t.nodes[t.roots[2]].parent);
    try std.testing.expectError(error.BadJson, parseLines(gpa, "{\"a\":1}\n{\"b\":\n", &bad));
    try std.testing.expectEqual(@as(usize, 2), bad);
    try std.testing.expectError(error.BadJson, parseLines(gpa, "\n\n", &bad));
    var buf: [200]u8 = undefined;
    var line: usize = 0;
    const m = failureText(gpa, "1\n2\n{\"x\": }\n", true, &buf, &line);
    try std.testing.expect(std.mem.startsWith(u8, m, "This JSON couldn't be parsed: line 3,"));
    try std.testing.expectEqual(@as(usize, 3), line);
}

test "a document becomes a tree with labels, values and counts" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "{\"name\":\"meow\",\"n\":3,\"ok\":true,\"none\":null,\"list\":[1,{\"x\":2.5}]}");
    defer t.deinit();
    try std.testing.expectEqual(Kind.object, t.nodes[0].kind);
    try std.testing.expectEqualStrings("{5 keys}", t.nodes[0].text);
    const kids = t.children(0);
    try std.testing.expectEqual(@as(usize, 5), kids.len);
    try std.testing.expectEqualStrings("name", t.nodes[kids[0]].label);
    try std.testing.expectEqualStrings("meow", t.nodes[kids[0]].text);
    try std.testing.expectEqual(Kind.number, t.nodes[kids[1]].kind);
    try std.testing.expectEqual(Kind.boolean, t.nodes[kids[2]].kind);
    try std.testing.expectEqual(Kind.null_, t.nodes[kids[3]].kind);
    const list = t.nodes[kids[4]];
    try std.testing.expectEqualStrings("[2 items]", list.text);
    const items = t.children(kids[4]);
    try std.testing.expectEqualStrings("", t.nodes[items[0]].label);
    try std.testing.expectEqualStrings("1", t.nodes[items[0]].text);
    const inner = t.children(items[1]);
    try std.testing.expectEqualStrings("x", t.nodes[inner[0]].label);
    try std.testing.expectEqualStrings("2.5", t.nodes[inner[0]].text);
}

test "a scalar root and a broken document" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "\"hi\"");
    defer t.deinit();
    try std.testing.expectEqual(Kind.string, t.nodes[0].kind);
    try std.testing.expectEqual(@as(usize, 0), t.children(0).len);
    try std.testing.expectError(error.BadJson, parse(gpa, "{\"a\":"));
}

test "rows follow what is open; a filter opens everything it keeps" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "{\"a\":{\"x\":1,\"y\":[true,null]},\"b\":2}");
    defer t.deinit();
    const open = try gpa.alloc(bool, t.nodes.len);
    defer gpa.free(open);
    defaultExpanded(&t, open);
    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(gpa);
    try buildRows(gpa, &t, open, null, &rows);
    // the root, a and b under it, and a's x and y (a is open: it is a container under an open root)
    try std.testing.expectEqual(@as(usize, 5), rows.items.len);
    try std.testing.expectEqual(@as(u32, 0), rows.items[0].depth);
    try std.testing.expectEqual(@as(u32, 1), rows.items[1].depth);
    @memset(open, false);
    try buildRows(gpa, &t, open, null, &rows);
    try std.testing.expectEqual(@as(usize, 1), rows.items.len);
    const keep = try gpa.alloc(bool, t.nodes.len);
    defer gpa.free(keep);
    const hit = try gpa.alloc(bool, t.nodes.len);
    defer gpa.free(hit);
    try std.testing.expectEqual(@as(usize, 1), filter(&t, "null", keep, hit));
    try buildRows(gpa, &t, open, keep, &rows);
    // root, a, y, the null
    try std.testing.expectEqual(@as(usize, 4), rows.items.len);
    try std.testing.expectEqual(@as(i32, 1), rows.items[3].ordinal);
}

test "default expansion is capped at 200 roots, and a line is found for a JSON Lines node" {
    const gpa = std.testing.allocator;
    var bad: usize = 0;
    var t = try parseLines(gpa, "{\"a\":[1]}\n\n{\"b\":2}\n", &bad);
    defer t.deinit();
    try std.testing.expectEqual(@as(?u32, 3), lineOf(&t, t.children(t.roots[1])[0]));
    var one = try parse(gpa, "[1]");
    defer one.deinit();
    try std.testing.expectEqual(@as(?u32, null), lineOf(&one, 0));
    const open = try gpa.alloc(bool, t.nodes.len);
    defer gpa.free(open);
    defaultExpanded(&t, open);
    try std.testing.expect(open[t.roots[0]] and open[t.roots[1]]);
}

test "values show as written: 1.0, 1e3, an escaped string and a repeated key" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "{\"a\":1.0,\"b\":1e3,\"c\":\"\\u00e9\",\"a\":2,\"d\":-0.50}");
    defer t.deinit();
    const k = t.children(0);
    try std.testing.expectEqual(@as(usize, 5), k.len);
    try std.testing.expectEqualStrings("{5 keys}", t.nodes[0].text);
    try std.testing.expectEqualStrings("1.0", t.nodes[k[0]].text);
    try std.testing.expectEqualStrings("1e3", t.nodes[k[1]].text);
    try std.testing.expectEqualStrings("\\u00e9", t.nodes[k[2]].text);
    try std.testing.expectEqualStrings("a", t.nodes[k[3]].label);
    try std.testing.expectEqualStrings("2", t.nodes[k[3]].text);
    try std.testing.expectEqualStrings("a", t.nodes[k[0]].label);
    try std.testing.expectEqualStrings("-0.50", t.nodes[k[4]].text);
    // Copy Value: a string decoded, a number or a container as written.
    const s = try t.copyText(gpa, k[2]);
    defer gpa.free(s);
    try std.testing.expectEqualStrings("\u{e9}", s);
    const n = try t.copyText(gpa, k[0]);
    defer gpa.free(n);
    try std.testing.expectEqualStrings("1.0", n);
    const whole = try t.copyText(gpa, 0);
    defer gpa.free(whole);
    try std.testing.expectEqualStrings("{\"a\":1.0,\"b\":1e3,\"c\":\"\\u00e9\",\"a\":2,\"d\":-0.50}", whole);
}

test "the parser refuses what is not JSON and keeps nesting off the stack" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{ "", "[1,]", "{\"a\" 1}", "{\"a\":1,}", "[1 2]", "tru", "{} x", "\"open" }) |bad|
        try std.testing.expectError(error.BadJson, parse(gpa, bad));
    var deep: std.ArrayList(u8) = .empty;
    defer deep.deinit(gpa);
    try deep.appendNTimes(gpa, '[', 20000);
    try deep.appendNTimes(gpa, ']', 20000);
    var t = try parse(gpa, deep.items);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 20000), t.nodes.len);
}
