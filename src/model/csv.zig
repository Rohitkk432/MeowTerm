//! CSV and TSV for the table renderer (Kore `DelimitedRenderer`, `DelimitedTable`): which character separates the
//! cells, and the cells themselves (RFC 4180: quotes, doubled quotes, line breaks inside quotes, CRLF). Pure Zig.
//! shortcut: files stop at 100,000 rows (Kore's limit); a longer one shows the first rows and says so (`truncated`).
const std = @import("std");

pub const Delim = enum {
    comma,
    tab,
    semicolon,
    pipe,

    pub fn char(self: Delim) u8 {
        return switch (self) {
            .comma => ',',
            .tab => '\t',
            .semicolon => ';',
            .pipe => '|',
        };
    }

    pub fn name(self: Delim) []const u8 {
        return switch (self) {
            .comma => "Comma",
            .tab => "Tab",
            .semicolon => "Semicolon",
            .pipe => "Pipe",
        };
    }
};

/// Kore `Limit.csvRows`: a longer file shows its first rows and a note says so.
pub const max_rows = 100_000;

/// A `.tsv` is tab separated. Otherwise the candidate that gives the same count (above zero) on most of the first
/// lines, quotes ignored, wins; ties go to the comma.
pub fn detect(text: []const u8, ext: []const u8) Delim {
    if (std.ascii.eqlIgnoreCase(ext, "tsv") or std.ascii.eqlIgnoreCase(ext, "tab")) return .tab;
    const cands = [_]Delim{ .comma, .tab, .semicolon, .pipe };
    var best: Delim = .comma;
    var best_score: usize = 0;
    for (cands) |d| {
        var counts: [8]usize = @splat(0);
        var lines: usize = 0;
        var it = std.mem.splitScalar(u8, text, '\n');
        var in_quote = false;
        while (it.next()) |line| {
            if (lines == counts.len) break;
            var n: usize = 0;
            for (line) |c| {
                if (c == '"') in_quote = !in_quote else if (!in_quote and c == d.char()) n += 1;
            }
            if (in_quote) continue;
            counts[lines] = n;
            lines += 1;
        }
        if (lines == 0 or counts[0] == 0) continue;
        var same: usize = 0;
        for (counts[0..lines]) |n| if (n == counts[0]) {
            same += 1;
        };
        const score = same * 1000 + @min(counts[0], 999);
        if (score > best_score) {
            best = d;
            best_score = score;
        }
    }
    return best;
}

pub const Table = struct {
    arena: std.heap.ArenaAllocator,
    /// Row-major, `rows * cols` cells; short rows are padded with empty cells.
    cells: [][]const u8,
    rows: usize,
    cols: usize,
    truncated: bool = false,

    pub fn deinit(self: *Table) void {
        self.arena.deinit();
    }

    pub fn cell(self: *const Table, row: usize, col: usize) []const u8 {
        return self.cells[row * self.cols + col];
    }

    /// The first row reads as a header when there is a row below it and no cell in it is a number.
    pub fn hasHeader(self: *const Table) bool {
        if (self.rows < 2) return false;
        var c: usize = 0;
        while (c < self.cols) : (c += 1) if (isNumber(self.cell(0, c))) return false;
        return true;
    }
};

pub fn isNumber(s: []const u8) bool {
    const t = std.mem.trim(u8, s, " ");
    if (t.len == 0) return false;
    _ = std.fmt.parseFloat(f64, t) catch return false;
    return true;
}

pub fn parse(gpa: std.mem.Allocator, text_in: []const u8, delim: Delim) !Table {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var text = text_in;
    if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text = text[3..];
    var rows: std.ArrayList(std.ArrayList([]const u8)) = .empty;
    var row: std.ArrayList([]const u8) = .empty;
    var field: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var in_quote = false;
    var truncated = false;
    var max_cols: usize = 0;
    const d = delim.char();
    var any = false;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        any = true;
        if (in_quote) {
            if (c == '"') {
                if (i + 1 < text.len and text[i + 1] == '"') {
                    try field.append(a, '"');
                    i += 1;
                } else in_quote = false;
            } else try field.append(a, c);
            continue;
        }
        if (c == '"' and field.items.len == 0) {
            in_quote = true;
        } else if (c == d) {
            try row.append(a, try field.toOwnedSlice(a));
        } else if (c == '\n' or c == '\r') {
            if (c == '\r' and i + 1 < text.len and text[i + 1] == '\n') i += 1;
            try row.append(a, try field.toOwnedSlice(a));
            max_cols = @max(max_cols, row.items.len);
            try rows.append(a, row);
            row = .empty;
            any = false;
            if (rows.items.len >= max_rows) {
                truncated = true;
                break;
            }
        } else try field.append(a, c);
    }
    if (any and !truncated) {
        try row.append(a, try field.toOwnedSlice(a));
        max_cols = @max(max_cols, row.items.len);
        try rows.append(a, row);
    }
    const cols = @max(max_cols, 1);
    const cells = try a.alloc([]const u8, @max(rows.items.len, 0) * cols);
    for (rows.items, 0..) |r, ri| {
        for (0..cols) |ci| cells[ri * cols + ci] = if (ci < r.items.len) r.items[ci] else "";
    }
    return .{ .arena = arena, .cells = cells, .rows = rows.items.len, .cols = cols, .truncated = truncated };
}

/// A column's width in characters: the widest of its first 200 cells, between 4 and 60.
pub fn columnChars(t: *const Table, col: usize) usize {
    var w: usize = 4;
    var r: usize = 0;
    while (r < @min(t.rows, 200)) : (r += 1) {
        const n = std.unicode.utf8CountCodepoints(t.cell(r, col)) catch t.cell(r, col).len;
        w = @max(w, n);
    }
    return @min(w, 60);
}

/// True when nine in ten of a column's filled cells (from row `first`) are numbers: it sorts as numbers (Kore `numeric`).
pub fn isNumericColumn(t: *const Table, first: usize, col: usize) bool {
    var filled: usize = 0;
    var numbers: usize = 0;
    var r = first;
    while (r < t.rows) : (r += 1) {
        const c = std.mem.trim(u8, t.cell(r, col), " ");
        if (c.len == 0) continue;
        filled += 1;
        if (isNumber(c)) numbers += 1;
    }
    return filled > 0 and numbers * 10 >= filled * 9;
}

/// Finder's order, near enough: case ignored, runs of digits compared as numbers.
pub fn naturalLess(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            var ie = i;
            while (ie < a.len and std.ascii.isDigit(a[ie])) ie += 1;
            var je = j;
            while (je < b.len and std.ascii.isDigit(b[je])) je += 1;
            const x = std.mem.trimStart(u8, a[i..ie], "0");
            const y = std.mem.trimStart(u8, b[j..je], "0");
            if (x.len != y.len) return x.len < y.len;
            const o = std.mem.order(u8, x, y);
            if (o != .eq) return o == .lt;
            i = ie;
            j = je;
            continue;
        }
        const x = std.ascii.toLower(a[i]);
        const y = std.ascii.toLower(b[j]);
        if (x != y) return x < y;
        i += 1;
        j += 1;
    }
    return a.len - i < b.len - j;
}

/// The data rows from `first`, as indices into the table, in a column's order: numbers as numbers in a numeric
/// column, text in `naturalLess` order; empty cells last either way; stable. Caller frees.
pub fn order(gpa: std.mem.Allocator, t: *const Table, first: usize, col: usize, ascending: bool) ![]u32 {
    const n = t.rows - @min(first, t.rows);
    const idx = try gpa.alloc(u32, n);
    errdefer gpa.free(idx);
    for (idx, 0..) |*x, k| x.* = @intCast(first + k);
    const numeric = isNumericColumn(t, first, col);
    const Ctx = struct {
        t: *const Table,
        col: usize,
        asc: bool,
        numeric: bool,
        fn num(self: @This(), r: u32) ?f64 {
            const c = std.mem.trim(u8, self.t.cell(r, self.col), " ");
            return std.fmt.parseFloat(f64, c) catch null;
        }
        fn less(self: @This(), a: u32, b: u32) bool {
            const x = self.t.cell(a, self.col);
            const y = self.t.cell(b, self.col);
            if (self.numeric) {
                const nx = self.num(a);
                const ny = self.num(b);
                if (nx == null or ny == null) return nx != null and ny == null;
                if (nx.? == ny.?) return false;
                return if (self.asc) nx.? < ny.? else nx.? > ny.?;
            }
            if ((x.len == 0) != (y.len == 0)) return x.len != 0;
            if (x.len == 0) return false;
            if (std.mem.eql(u8, x, y)) return false;
            const l = naturalLess(x, y);
            if (!l and !naturalLess(y, x)) return false;
            return if (self.asc) l else !l;
        }
    };
    std.mem.sort(u32, idx, Ctx{ .t = t, .col = col, .asc = ascending, .numeric = numeric }, Ctx.less);
    return idx;
}

/// "1,204" for a status row and a note (Kore `count`: thousands separators).
pub fn count(buf: []u8, n: usize) []const u8 {
    var tmp: [24]u8 = undefined;
    const digits = std.fmt.bufPrint(&tmp, "{d}", .{n}) catch return "";
    var o: usize = 0;
    for (digits, 0..) |ch, i| {
        if (i > 0 and (digits.len - i) % 3 == 0 and o < buf.len) {
            buf[o] = ',';
            o += 1;
        }
        if (o < buf.len) {
            buf[o] = ch;
            o += 1;
        }
    }
    return buf[0..o];
}

test "thousands separators" {
    var b: [16]u8 = undefined;
    try std.testing.expectEqualStrings("0", count(&b, 0));
    try std.testing.expectEqualStrings("999", count(&b, 999));
    try std.testing.expectEqualStrings("1,204", count(&b, 1204));
    try std.testing.expectEqualStrings("100,000", count(&b, 100000));
}

// The grid's geometry and selection (Kore `GridCanvas`): pure, so the drawn view only asks.

/// The table row a display row shows: the file's order is row 1 up (row 0 is the header), a sort is its list.
pub fn tableRow(sorted: ?[]const u32, display: usize) usize {
    return if (sorted) |o| o[display] else display + 1;
}

pub const Cell = struct { row: usize, col: usize };

/// A rectangle of display cells, both ends inclusive.
pub const Range = struct { r0: usize, r1: usize, c0: usize, c1: usize };

pub const Selection = struct {
    anchor: ?Cell = null,
    head: ?Cell = null,

    /// A click selects the cell; a shift-click or a drag keeps the anchor.
    pub fn select(self: *Selection, c: Cell, extend: bool) void {
        if (!extend or self.anchor == null) self.anchor = c;
        self.head = c;
    }

    pub fn range(self: Selection) ?Range {
        const a = self.anchor orelse return null;
        const h = self.head orelse return null;
        return .{ .r0 = @min(a.row, h.row), .r1 = @max(a.row, h.row), .c0 = @min(a.col, h.col), .c1 = @max(a.col, h.col) };
    }

    /// After a reload: a cell past the new size moves to the last one; none when the table is empty.
    pub fn clamp(self: *Selection, rows: usize, cols: usize) void {
        if (rows == 0 or cols == 0) {
            self.* = .{};
            return;
        }
        if (self.anchor) |*a| {
            a.row = @min(a.row, rows - 1);
            a.col = @min(a.col, cols - 1);
        }
        if (self.head) |*h| {
            h.row = @min(h.row, rows - 1);
            h.col = @min(h.col, cols - 1);
        }
    }

    pub fn all(self: *Selection, rows: usize, cols: usize) void {
        if (rows == 0 or cols == 0) return;
        self.anchor = .{ .row = 0, .col = 0 };
        self.head = .{ .row = rows - 1, .col = cols - 1 };
    }
};

/// The cell an arrow, page, Home or End key lands on from `cur` (Kore `keyDown`): rows and columns are clamped.
pub fn step(cur: Cell, dr: i64, dc: i64, rows: usize, cols: usize) Cell {
    const r: i64 = @as(i64, @intCast(cur.row)) + dr;
    const c: i64 = @as(i64, @intCast(cur.col)) + dc;
    return .{
        .row = @intCast(std.math.clamp(r, 0, @as(i64, @intCast(rows)) - 1)),
        .col = @intCast(std.math.clamp(c, 0, @as(i64, @intCast(cols)) - 1)),
    };
}

/// The selected cells as tab-separated text, a line per row (Kore `copy`). Caller frees.
pub fn tsv(gpa: std.mem.Allocator, t: *const Table, sorted: ?[]const u32, rg: Range) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var r = rg.r0;
    while (r <= rg.r1) : (r += 1) {
        if (r != rg.r0) try out.append(gpa, '\n');
        const tr = tableRow(sorted, r);
        var c = rg.c0;
        while (c <= rg.c1) : (c += 1) {
            if (c != rg.c0) try out.append(gpa, '\t');
            try out.appendSlice(gpa, t.cell(tr, c));
        }
    }
    return out.toOwnedSlice(gpa);
}

/// The column holding `x`, given each column's left edge (`lefts` has one more entry: the last right edge).
pub fn colAt(lefts: []const f64, x: f64) ?usize {
    if (lefts.len < 2 or x < 0 or x >= lefts[lefts.len - 1]) return null;
    var lo: usize = 0;
    var hi: usize = lefts.len - 2;
    while (lo < hi) {
        const mid = (lo + hi + 1) / 2;
        if (lefts[mid] <= x) lo = mid else hi = mid - 1;
    }
    return lo;
}

/// The column whose right edge is within `hit / 2` of `x` (Kore `edge(atX:)`): the drag area of a column's rule.
pub fn edgeAt(lefts: []const f64, x: f64, hit: f64) ?usize {
    if (lefts.len < 2) return null;
    const half = hit / 2;
    const col = colAt(lefts, x - half) orelse colAt(lefts, x + half) orelse return null;
    if (@abs(lefts[col + 1] - x) <= half) return col;
    if (col > 0 and @abs(lefts[col] - x) <= half) return col - 1;
    return null;
}

/// A cell's text on one line: line breaks inside a quoted cell show as spaces. Cut at `out.len`, on a character.
pub fn oneLine(out: []u8, text: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len and n < out.len) : (i += 1) {
        const ch = text[i];
        if (ch == '\r' and i + 1 < text.len and text[i + 1] == '\n') continue;
        out[n] = if (ch == '\n' or ch == '\r') ' ' else ch;
        n += 1;
    }
    if (i < text.len) while (n > 0 and out[n - 1] & 0xC0 == 0x80) {
        n -= 1;
    };
    if (i < text.len and n > 0 and out[n - 1] >= 0xC0) n -= 1;
    return out[0..n];
}

test "selection range, clamp and key steps" {
    var s: Selection = .{};
    try std.testing.expect(s.range() == null);
    s.select(.{ .row = 4, .col = 2 }, false);
    s.select(.{ .row = 1, .col = 3 }, true);
    const r = s.range().?;
    try std.testing.expectEqual(Range{ .r0 = 1, .r1 = 4, .c0 = 2, .c1 = 3 }, r);
    s.select(.{ .row = 0, .col = 0 }, false);
    try std.testing.expectEqual(Range{ .r0 = 0, .r1 = 0, .c0 = 0, .c1 = 0 }, s.range().?);
    s.select(.{ .row = 9, .col = 9 }, true);
    s.clamp(5, 3);
    try std.testing.expectEqual(Range{ .r0 = 0, .r1 = 4, .c0 = 0, .c1 = 2 }, s.range().?);
    s.clamp(0, 3);
    try std.testing.expect(s.range() == null);
    try std.testing.expectEqual(Cell{ .row = 0, .col = 2 }, step(.{ .row = 1, .col = 2 }, -5, 3, 10, 3));
    try std.testing.expectEqual(Cell{ .row = 9, .col = 0 }, step(.{ .row = 8, .col = 0 }, 4, -1, 10, 3));
}

test "tsv follows the sort order and skips the header" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "n,s\n10,b\n9,a\n8,c\n", .comma);
    defer t.deinit();
    const plain = try tsv(gpa, &t, null, .{ .r0 = 0, .r1 = 1, .c0 = 0, .c1 = 1 });
    defer gpa.free(plain);
    try std.testing.expectEqualStrings("10\tb\n9\ta", plain);
    const ord = [_]u32{ 3, 2, 1 };
    const sorted = try tsv(gpa, &t, &ord, .{ .r0 = 0, .r1 = 1, .c0 = 1, .c1 = 1 });
    defer gpa.free(sorted);
    try std.testing.expectEqualStrings("c\na", sorted);
    try std.testing.expectEqual(@as(usize, 1), tableRow(null, 0));
    try std.testing.expectEqual(@as(usize, 3), tableRow(&ord, 0));
}

test "column hit and the drag area of a rule" {
    const lefts = [_]f64{ 0, 100, 160, 300 };
    try std.testing.expectEqual(@as(?usize, 0), colAt(&lefts, 0));
    try std.testing.expectEqual(@as(?usize, 1), colAt(&lefts, 100));
    try std.testing.expectEqual(@as(?usize, 2), colAt(&lefts, 299));
    try std.testing.expectEqual(@as(?usize, null), colAt(&lefts, 300));
    try std.testing.expectEqual(@as(?usize, null), colAt(&lefts, -1));
    try std.testing.expectEqual(@as(?usize, 0), edgeAt(&lefts, 102, 6));
    try std.testing.expectEqual(@as(?usize, 0), edgeAt(&lefts, 98, 6));
    try std.testing.expectEqual(@as(?usize, 2), edgeAt(&lefts, 299, 6));
    try std.testing.expectEqual(@as(?usize, null), edgeAt(&lefts, 130, 6));
}

test "a cell on one line" {
    var b: [8]u8 = undefined;
    try std.testing.expectEqualStrings("a b c", oneLine(&b, "a\r\nb\nc"));
    try std.testing.expectEqualStrings("abcdefgh", oneLine(&b, "abcdefghij"));
    // a two-byte letter is not cut in half
    try std.testing.expectEqualStrings("abcdefg", oneLine(&b, "abcdefg\xC3\xA9x"));
}

test "a numeric column sorts as numbers, text in natural order, empty cells last" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "n,s\n10,b2\n9,B10\n,\n100,a\n", .comma);
    defer t.deinit();
    try std.testing.expect(isNumericColumn(&t, 1, 0));
    try std.testing.expect(!isNumericColumn(&t, 1, 1));
    const up = try order(gpa, &t, 1, 0, true);
    defer gpa.free(up);
    try std.testing.expectEqualSlices(u32, &.{ 2, 1, 4, 3 }, up);
    const down = try order(gpa, &t, 1, 0, false);
    defer gpa.free(down);
    try std.testing.expectEqualSlices(u32, &.{ 4, 1, 2, 3 }, down);
    const text = try order(gpa, &t, 1, 1, true);
    defer gpa.free(text);
    // a, b2, B10 (2 before 10), then the empty one
    try std.testing.expectEqualSlices(u32, &.{ 4, 1, 2, 3 }, text);
}

test "detect the separator" {
    try std.testing.expectEqual(Delim.tab, detect("a,b\n1,2\n", "tsv"));
    try std.testing.expectEqual(Delim.comma, detect("a,b,c\n1,2,3\n4,5,6\n", "csv"));
    try std.testing.expectEqual(Delim.semicolon, detect("a;b;c\n1;2;3\n", "csv"));
    try std.testing.expectEqual(Delim.tab, detect("a\tb\n1\t2\n", "txt"));
    try std.testing.expectEqual(Delim.pipe, detect("a|b\n1|2\n", "csv"));
    // commas inside quotes do not count
    try std.testing.expectEqual(Delim.semicolon, detect("\"a,b\";c\n\"1,2\";3\n", "csv"));
}

test "quotes, doubled quotes, line breaks inside a cell, CRLF and ragged rows" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "name,note\r\n\"Ann, B\",\"said \"\"hi\"\"\"\r\nBob,\"two\nlines\"\r\nCy\r\n", .comma);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 4), t.rows);
    try std.testing.expectEqual(@as(usize, 2), t.cols);
    try std.testing.expectEqualStrings("Ann, B", t.cell(1, 0));
    try std.testing.expectEqualStrings("said \"hi\"", t.cell(1, 1));
    try std.testing.expectEqualStrings("two\nlines", t.cell(2, 1));
    try std.testing.expectEqualStrings("", t.cell(3, 1)); // padded
    try std.testing.expect(t.hasHeader());
}

test "no final newline, empty file, BOM" {
    const gpa = std.testing.allocator;
    var t = try parse(gpa, "\xEF\xBB\xBFa\tb\n1\t2", .tab);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 2), t.rows);
    try std.testing.expectEqualStrings("a", t.cell(0, 0));
    try std.testing.expectEqualStrings("2", t.cell(1, 1));
    var e = try parse(gpa, "", .comma);
    defer e.deinit();
    try std.testing.expectEqual(@as(usize, 0), e.rows);
}
