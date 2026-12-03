//! The editor's buffer logic (R5): lines and columns, Go to Line, comment toggle, indent and outdent, the
//! indent after Return, bracket matching, and the document's saved state (dirty, changed on disk). The text
//! itself lives in the `NSTextView`, which owns selection and undo; the view hands this module the text as
//! UTF-8 plus a selection in bytes, and applies the `Edit` it gets back. Pure Zig.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");
const textfile = @import("textfile.zig");

/// A replacement of `text[start..end]` by `insert`, and where the selection goes afterwards (bytes of the new text).
pub const Edit = struct {
    start: usize,
    end: usize,
    insert: []u8,
    sel_start: usize,
    sel_end: usize,
    /// Only the selection moves (stepping over a closer): the text is not touched and nothing is undone.
    move_only: bool = false,

    pub fn deinit(self: *Edit, gpa: std.mem.Allocator) void {
        gpa.free(self.insert);
        self.insert = &.{};
    }
};

pub const Sel = struct { start: usize, end: usize };

// Lines

/// 0-based start offset of the line holding `offset`.
pub fn lineStart(text: []const u8, offset: usize) usize {
    const o = @min(offset, text.len);
    return if (std.mem.lastIndexOfScalar(u8, text[0..o], '\n')) |i| i + 1 else 0;
}

/// Offset of the newline that ends the line holding `offset`, or the text's end.
pub fn lineEnd(text: []const u8, offset: usize) usize {
    const o = @min(offset, text.len);
    return if (std.mem.indexOfScalarPos(u8, text, o, '\n')) |i| i else text.len;
}

/// The number of lines: a text with no newline has one, and a final newline starts one more (empty) line.
pub fn lineCount(text: []const u8) usize {
    return std.mem.count(u8, text, "\n") + 1;
}

pub const LineCol = struct { line: usize, col: usize };

/// 1-based line and column of `offset`. The column counts characters, not bytes.
pub fn lineCol(text: []const u8, offset: usize) LineCol {
    const o = @min(offset, text.len);
    const ls = lineStart(text, o);
    var col: usize = 1;
    for (text[ls..o]) |b| {
        if (b & 0xC0 != 0x80) col += 1;
    }
    return .{ .line = std.mem.count(u8, text[0..ls], "\n") + 1, .col = col };
}

/// Start of 1-based line `n`; a number past the end gives the last line, 0 or less the first (Go to Line).
pub fn offsetOfLine(text: []const u8, n: usize) usize {
    if (n <= 1) return 0;
    var off: usize = 0;
    var line: usize = 1;
    while (line < n) : (line += 1) {
        const nl = std.mem.indexOfScalarPos(u8, text, off, '\n') orelse return lineStart(text, text.len);
        off = nl + 1;
    }
    return off;
}

// Offsets of AppKit (UTF-16 units) and of the bytes

pub fn utf16ToByte(text: []const u8, units: usize) usize {
    var u: usize = 0;
    var i: usize = 0;
    while (i < text.len and u < units) {
        const b = text[i];
        const len: usize = if (b < 0x80) 1 else if (b < 0xE0) 2 else if (b < 0xF0) 3 else 4;
        u += if (len == 4) 2 else 1;
        i += len;
    }
    return @min(i, text.len);
}

pub fn byteToUtf16(text: []const u8, bytes: usize) usize {
    var u: usize = 0;
    var i: usize = 0;
    const end = @min(bytes, text.len);
    while (i < end) {
        const b = text[i];
        const len: usize = if (b < 0x80) 1 else if (b < 0xE0) 2 else if (b < 0xF0) 3 else 4;
        u += if (len == 4) 2 else 1;
        i += len;
    }
    return u;
}

// Editing

/// First and last line start of the lines a selection touches. A selection that ends at the start of a line
/// does not touch that line.
fn touched(text: []const u8, sel: Sel) struct { first: usize, last_end: usize } {
    const first = lineStart(text, sel.start);
    var e = sel.end;
    if (e > sel.start and e > 0 and text[e - 1] == '\n') e -= 1;
    return .{ .first = first, .last_end = lineEnd(text, e) };
}

fn blank(line: []const u8) bool {
    return std.mem.trim(u8, line, " \t\r").len == 0;
}

/// ⌘/: puts `prefix ` at the first non-blank column of every touched line, or takes it away when every
/// non-blank touched line has it. Null when the language has no line comment or the selection has no text.
pub fn toggleComment(gpa: std.mem.Allocator, text: []const u8, sel: Sel, prefix: []const u8) !?Edit {
    if (prefix.len == 0) return null;
    const t = touched(text, sel);
    const region = text[t.first..t.last_end];
    var all = true;
    var any = false;
    var min_indent: usize = std.math.maxInt(usize);
    var it = std.mem.splitScalar(u8, region, '\n');
    while (it.next()) |line| {
        if (blank(line)) continue;
        any = true;
        const ind = line.len - std.mem.trimStart(u8, line, " \t").len;
        min_indent = @min(min_indent, ind);
        if (!std.mem.startsWith(u8, line[ind..], prefix)) all = false;
    }
    if (!any) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    it = std.mem.splitScalar(u8, region, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(gpa, '\n');
        first = false;
        if (blank(line)) {
            try out.appendSlice(gpa, line);
            continue;
        }
        if (all) {
            const ind = line.len - std.mem.trimStart(u8, line, " \t").len;
            var rest = line[ind + prefix.len ..];
            if (rest.len > 0 and rest[0] == ' ') rest = rest[1..];
            try out.appendSlice(gpa, line[0..ind]);
            try out.appendSlice(gpa, rest);
        } else {
            try out.appendSlice(gpa, line[0..min_indent]);
            try out.appendSlice(gpa, prefix);
            try out.append(gpa, ' ');
            try out.appendSlice(gpa, line[min_indent..]);
        }
    }
    const ins = try out.toOwnedSlice(gpa);
    return .{ .start = t.first, .end = t.last_end, .insert = ins, .sel_start = t.first, .sel_end = t.first + ins.len };
}

/// Tab with a selection over several lines, or ⌘]: `unit` in front of every touched line.
pub fn indent(gpa: std.mem.Allocator, text: []const u8, sel: Sel, unit: []const u8) !Edit {
    const t = touched(text, sel);
    const region = text[t.first..t.last_end];
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var it = std.mem.splitScalar(u8, region, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(gpa, '\n');
        first = false;
        if (!blank(line)) try out.appendSlice(gpa, unit);
        try out.appendSlice(gpa, line);
    }
    const ins = try out.toOwnedSlice(gpa);
    return .{ .start = t.first, .end = t.last_end, .insert = ins, .sel_start = t.first, .sel_end = t.first + ins.len };
}

/// ⇧Tab or ⌘[: one level (a tab, or up to `width` spaces) off every touched line.
pub fn outdent(gpa: std.mem.Allocator, text: []const u8, sel: Sel, width: usize) !Edit {
    const t = touched(text, sel);
    const region = text[t.first..t.last_end];
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var it = std.mem.splitScalar(u8, region, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(gpa, '\n');
        first = false;
        var cut: usize = 0;
        if (line.len > 0 and line[0] == '\t') cut = 1 else while (cut < width and cut < line.len and line[cut] == ' ') cut += 1;
        try out.appendSlice(gpa, line[cut..]);
    }
    const ins = try out.toOwnedSlice(gpa);
    return .{ .start = t.first, .end = t.last_end, .insert = ins, .sel_start = t.first, .sel_end = t.first + ins.len };
}

/// Return: a newline that keeps the indentation of the line it breaks, one level deeper after an opening
/// bracket or a colon at the line's end, and between `{` `}` it opens a line for the cursor with the
/// closing bracket on the next one. The selection (if any) is replaced.
pub fn newline(gpa: std.mem.Allocator, text: []const u8, sel: Sel, unit: []const u8) !Edit {
    const ls = lineStart(text, sel.start);
    const line = text[ls..sel.start];
    const ind_len = line.len - std.mem.trimStart(u8, line, " \t").len;
    const ind = line[0..ind_len];
    const before = std.mem.trimEnd(u8, line, " \t");
    const opens = before.len > 0 and std.mem.indexOfScalar(u8, "{([:", before[before.len - 1]) != null;
    const after_ch: u8 = if (sel.end < text.len) text[sel.end] else 0;
    const closes = opens and before[before.len - 1] != ':' and after_ch != 0 and std.mem.indexOfScalar(u8, "})]", after_ch) != null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '\n');
    try out.appendSlice(gpa, ind);
    if (opens) try out.appendSlice(gpa, unit);
    const caret = sel.start + out.items.len;
    if (closes) {
        try out.append(gpa, '\n');
        try out.appendSlice(gpa, ind);
    }
    const ins = try out.toOwnedSlice(gpa);
    return .{ .start = sel.start, .end = sel.end, .insert = ins, .sel_start = caret, .sel_end = caret };
}


// Typing and line commands (Kore `CodeEditor.swift` 1296-1580)

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c > 0x7F;
}

fn closerOf(c: u8) ?u8 {
    return switch (c) {
        '(' => ')',
        '[' => ']',
        '{' => '}',
        else => null,
    };
}

fn isQuote(c: u8) bool {
    return c == '"' or c == '\'' or c == '`';
}

fn isCloser(c: u8) bool {
    return c == ')' or c == ']' or c == '}';
}

fn made(gpa: std.mem.Allocator, start: usize, end: usize, insert: []const u8, s0: usize, s1: usize) !Edit {
    return .{ .start = start, .end = end, .insert = try gpa.dupe(u8, insert), .sel_start = s0, .sel_end = s1 };
}

/// One typed ASCII character `c` over `sel`. Null: the text view inserts it as it is. Typing a closer or a quote that
/// already follows the caret steps over it; a bracket or quote over a selection wraps it; one before a space, a line
/// end, a closer, a comma or a semicolon adds its closer (a quote not after a word character or the same quote).
pub fn typeChar(gpa: std.mem.Allocator, text: []const u8, sel: Sel, c: u8, pairs_enabled: bool) !?Edit {
    if (!pairs_enabled) return null;
    const next: ?u8 = if (sel.end < text.len) text[sel.end] else null;
    if (sel.start == sel.end and next != null and next.? == c and (isCloser(c) or isQuote(c)))
        return .{ .start = sel.start, .end = sel.start, .insert = try gpa.dupe(u8, ""), .sel_start = sel.start + 1, .sel_end = sel.start + 1, .move_only = true };
    const close = closerOf(c) orelse (if (isQuote(c)) c else return null);
    if (sel.end > sel.start) {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.append(gpa, c);
        try out.appendSlice(gpa, text[sel.start..sel.end]);
        try out.append(gpa, close);
        return .{ .start = sel.start, .end = sel.end, .insert = try out.toOwnedSlice(gpa), .sel_start = sel.start + 1, .sel_end = sel.start + 1 + (sel.end - sel.start) };
    }
    const before: ?u8 = if (sel.start > 0) text[sel.start - 1] else null;
    const next_ok = next == null or next.? == ' ' or next.? == '\t' or next.? == '\n' or isCloser(next.?) or next.? == ',' or next.? == ';';
    const quote_ok = !isQuote(c) or before == null or !(isWordByte(before.?) or before.? == c);
    if (!(next_ok and quote_ok)) return null;
    return try made(gpa, sel.start, sel.start, &.{ c, close }, sel.start + 1, sel.start + 1);
}

/// Backspace with the caret alone: between a pair it removes both characters; in a line's leading spaces it goes back
/// to the previous tab stop (`stop` is the indent width, null for tabs). Null: the text view deletes one character.
pub fn backspace(gpa: std.mem.Allocator, text: []const u8, sel: Sel, pairs_enabled: bool, stop: ?usize) !?Edit {
    if (sel.start != sel.end or sel.start == 0) return null;
    const at = sel.start;
    const before = text[at - 1];
    if (pairs_enabled and at < text.len) {
        const after = text[at];
        if ((closerOf(before) != null and closerOf(before).? == after) or (isQuote(before) and before == after))
            return try made(gpa, at - 1, at + 1, "", at - 1, at - 1);
    }
    const w = stop orelse return null;
    if (w == 0) return null;
    const ls = lineStart(text, at);
    const col = at - ls;
    if (col == 0) return null;
    for (text[ls..at]) |b| if (b != ' ') return null;
    const back = if (col % w == 0) w else col % w;
    return try made(gpa, at - back, at, "", at - back, at - back);
}

/// The whole lines `sel` touches, with their newline. A selection that ends just after a newline stops there.
pub fn linesOf(text: []const u8, sel: Sel) Sel {
    const ls = lineStart(text, sel.start);
    var e = sel.end;
    if (e > sel.start and e > 0 and text[e - 1] == '\n') e -= 1;
    return .{ .start = ls, .end = @min(text.len, lineEnd(text, e) + 1) };
}

/// ⌘L: the caret's line; with that line already selected, it grows by the next line.
pub fn selectLine(text: []const u8, sel: Sel) Sel {
    var l = linesOf(text, sel);
    if (sel.start == l.start and sel.end == l.end and l.end < text.len) l.end = linesOf(text, .{ .start = l.end, .end = l.end }).end;
    return l;
}

/// ⇧⌘K: the lines `sel` touches go. The last line of a text with no final newline takes the newline before it.
pub fn deleteLines(gpa: std.mem.Allocator, text: []const u8, sel: Sel) !?Edit {
    const l = linesOf(text, sel);
    if (l.end == l.start) return null;
    var a = l.start;
    if (l.end == text.len and text[l.end - 1] != '\n' and a > 0) a -= 1;
    return try made(gpa, a, l.end, "", a, a);
}

/// ⌥↑ ⌥↓ move the touched lines one line; with `copy` (⇧⌥) they are duplicated above or below instead. The selection
/// goes with the lines (on a copy, to the new ones). Null at the first line (up) or the last one (down).
pub fn moveLines(gpa: std.mem.Allocator, text: []const u8, sel: Sel, down: bool, copy: bool) !?Edit {
    const l = linesOf(text, sel);
    if (l.end == l.start) return null;
    const has_nl = text[l.end - 1] == '\n';
    var block: std.ArrayList(u8) = .empty;
    defer block.deinit(gpa);
    try block.appendSlice(gpa, text[l.start..l.end]);
    if (!has_nl) try block.append(gpa, '\n');
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var start: usize = undefined;
    var end: usize = undefined;
    var new_start: usize = undefined;
    if (copy) {
        if (down) {
            start = l.end;
            end = l.end;
            if (!has_nl) try out.append(gpa, '\n');
            try out.appendSlice(gpa, text[l.start..l.end]);
            new_start = l.end + @intFromBool(!has_nl);
        } else {
            start = l.start;
            end = l.start;
            try out.appendSlice(gpa, block.items);
            new_start = l.start;
        }
    } else if (down) {
        if (l.end >= text.len) return null;
        const nx = linesOf(text, .{ .start = l.end, .end = l.end });
        const other_nl = text[nx.end - 1] == '\n';
        start = l.start;
        end = nx.end;
        try out.appendSlice(gpa, text[nx.start..nx.end]);
        if (!other_nl) try out.append(gpa, '\n');
        new_start = l.start + out.items.len;
        try out.appendSlice(gpa, block.items);
        if (!other_nl) _ = out.pop();
    } else {
        if (l.start == 0) return null;
        const pv = linesOf(text, .{ .start = l.start - 1, .end = l.start - 1 });
        start = pv.start;
        end = l.end;
        new_start = pv.start;
        try out.appendSlice(gpa, block.items);
        try out.appendSlice(gpa, text[pv.start..pv.end]);
        if (!has_nl) _ = out.pop();
    }
    const s0 = new_start + (sel.start - l.start);
    return .{ .start = start, .end = end, .insert = try out.toOwnedSlice(gpa), .sel_start = s0, .sel_end = s0 + (sel.end - sel.start) };
}

// Brackets

fn pairOf(c: u8) ?struct { other: u8, forward: bool } {
    return switch (c) {
        '(' => .{ .other = ')', .forward = true },
        '[' => .{ .other = ']', .forward = true },
        '{' => .{ .other = '}', .forward = true },
        ')' => .{ .other = '(', .forward = false },
        ']' => .{ .other = '[', .forward = false },
        '}' => .{ .other = '{', .forward = false },
        else => null,
    };
}

const bracket_scan_limit = 200_000;

/// The bracket that pairs the one at `cursor` (the character after it), else the one before it. Offsets are
/// bytes; the result is the offset of the partner, and the one it pairs with is `from`. Brackets inside
/// strings and comments are counted too (Kore's editor does the same without a parse).
pub fn matchBracket(text: []const u8, cursor: usize) ?struct { from: usize, to: usize } {
    const cands = [2]?usize{ if (cursor < text.len) cursor else null, if (cursor > 0) cursor - 1 else null };
    for (cands) |maybe| {
        const at = maybe orelse continue;
        const info = pairOf(text[at]) orelse continue;
        const open = text[at];
        var depth: usize = 0;
        if (info.forward) {
            var i = at;
            const stop = @min(text.len, at + bracket_scan_limit);
            while (i < stop) : (i += 1) {
                if (text[i] == open) depth += 1;
                if (text[i] == info.other) {
                    depth -= 1;
                    if (depth == 0) return .{ .from = at, .to = i };
                }
            }
        } else {
            var i = at + 1;
            const stop = if (at > bracket_scan_limit) at - bracket_scan_limit else 0;
            while (i > stop) {
                i -= 1;
                if (text[i] == open) depth += 1;
                if (text[i] == info.other) {
                    depth -= 1;
                    if (depth == 0) return .{ .from = at, .to = i };
                }
            }
        }
    }
    return null;
}

/// Kore `FileDocument.reindent` (VS Code's Convert Indentation): each line's leading tabs and spaces are
/// read as a column (a tab runs to the next multiple of `width`) and written back as tabs plus a remainder
/// of spaces, or as spaces. Blank lines and lines with no indent are kept. Lines end at `\n`.
/// shortcut: a lone CR or U+2028 is not a line end here (the text view holds LF), when needed split on them too.
pub fn reindent(gpa: std.mem.Allocator, text: []const u8, width: usize, to_tabs: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const w = @max(width, 1);
    var start: usize = 0;
    while (start < text.len) {
        const nl = std.mem.indexOfScalarPos(u8, text, start, '\n');
        const content_end = nl orelse text.len;
        const line_end = if (nl) |i| i + 1 else text.len;
        var col: usize = 0;
        var ie = start;
        while (ie < content_end and (text[ie] == ' ' or text[ie] == '\t')) : (ie += 1) {
            col = if (text[ie] == '\t') (col / w + 1) * w else col + 1;
        }
        if (ie == content_end or col == 0) {
            try out.appendSlice(gpa, text[start..line_end]);
        } else {
            if (to_tabs) {
                try out.appendNTimes(gpa, '\t', col / w);
                try out.appendNTimes(gpa, ' ', col % w);
            } else try out.appendNTimes(gpa, ' ', col);
            try out.appendSlice(gpa, text[ie..line_end]);
        }
        start = line_end;
    }
    return out.toOwnedSlice(gpa);
}

// Document state

/// What was last read from or written to disk, to tell an edit from the saved text and an outside change
/// from our own save.
pub const Doc = struct {
    saved_hash: u64,
    saved_len: usize,
    mtime: i64,
    size: u64,
    line_ending: textfile.LineEnding = .lf,
    saved_line_ending: textfile.LineEnding = .lf,
    bom: bool = false,
    encoding: textfile.Encoding = .utf8,
    indent: textfile.Indent = .{ .spaces = 4 },

    pub fn fromLoaded(l: textfile.Loaded) Doc {
        return .{
            .saved_hash = std.hash.Wyhash.hash(0, l.text),
            .saved_len = l.text.len,
            .mtime = l.mtime,
            .size = l.size,
            .line_ending = l.line_ending,
            .saved_line_ending = l.line_ending,
            .bom = l.bom,
            .encoding = l.encoding,
            .indent = l.indent,
        };
    }

    /// True when `text` (or the line ending) differs from what is on disk. Kore compares the whole text; a
    /// hash of it gives the same answer.
    pub fn isDirty(self: *const Doc, text: []const u8) bool {
        return self.line_ending != self.saved_line_ending or text.len != self.saved_len or std.hash.Wyhash.hash(0, text) != self.saved_hash;
    }

    /// After a successful save of `text`.
    pub fn saved(self: *Doc, text: []const u8, path: [:0]const u8) void {
        self.saved_hash = std.hash.Wyhash.hash(0, text);
        self.saved_len = text.len;
        self.saved_line_ending = self.line_ending;
        if (fsutil.stat(path)) |st| {
            self.mtime = st.mtime;
            self.size = st.size;
        }
    }

    /// The file on disk is not the one we read or wrote last (or it is gone).
    pub fn changedOnDisk(self: *const Doc, path: [:0]const u8) bool {
        const st = fsutil.stat(path) orelse return true;
        return st.mtime != self.mtime or st.size != self.size;
    }
};

/// The one span where `old` and `new` differ, with the common head and tail cut off on character boundaries
/// (Kore `FileDocument.reloadInPlace`: only what changed is replaced, so the caret and scroll stay).
pub const Changed = struct { start: usize, old_end: usize, new_end: usize };

pub fn changedSpan(old: []const u8, new: []const u8) Changed {
    const n = @min(old.len, new.len);
    var p: usize = 0;
    while (p < n and old[p] == new[p]) p += 1;
    while (p > 0 and ((p < old.len and old[p] & 0xC0 == 0x80) or (p < new.len and new[p] & 0xC0 == 0x80))) p -= 1;
    var s: usize = 0;
    while (s < n - p and old[old.len - 1 - s] == new[new.len - 1 - s]) s += 1;
    while (s > 0 and ((old.len - s < old.len and old[old.len - s] & 0xC0 == 0x80) or (new.len - s < new.len and new[new.len - s] & 0xC0 == 0x80))) s -= 1;
    return .{ .start = p, .old_end = old.len - s, .new_end = new.len - s };
}

// Tests

const T = std.testing;

test "lines, columns and Go to Line" {
    const t = "ab\ncdé\n\nlast";
    try T.expectEqual(@as(usize, 4), lineCount(t));
    try T.expectEqual(LineCol{ .line = 1, .col = 1 }, lineCol(t, 0));
    try T.expectEqual(LineCol{ .line = 2, .col = 4 }, lineCol(t, 3 + 4)); // after é: 2 bytes, 3 chars
    try T.expectEqual(LineCol{ .line = 4, .col = 5 }, lineCol(t, t.len));
    try T.expectEqual(@as(usize, 0), offsetOfLine(t, 0));
    try T.expectEqual(@as(usize, 3), offsetOfLine(t, 2));
    try T.expectEqual(@as(usize, 9), offsetOfLine(t, 4));
    try T.expectEqual(@as(usize, 9), offsetOfLine(t, 99)); // past the end: the last line
    try T.expectEqual(@as(usize, 2), lineEnd(t, 0));
    try T.expectEqual(@as(usize, 3), lineStart(t, 5));
}

test "UTF-16 and byte offsets agree on text with accents and an emoji" {
    const t = "aé😀b";
    try T.expectEqual(@as(usize, 0), byteToUtf16(t, 0));
    try T.expectEqual(@as(usize, 2), byteToUtf16(t, 3)); // after é
    try T.expectEqual(@as(usize, 4), byteToUtf16(t, 7)); // after the pair
    try T.expectEqual(@as(usize, 3), utf16ToByte(t, 2));
    try T.expectEqual(@as(usize, 7), utf16ToByte(t, 4));
    try T.expectEqual(t.len, utf16ToByte(t, 99));
}

test "toggle comment adds then removes, keeping the shallowest indent" {
    const gpa = T.allocator;
    const t = "fn a() {\n    x();\n\n    y();\n}\n";
    var e = (try toggleComment(gpa, t, .{ .start = 9, .end = 28 }, "//")).?;
    defer e.deinit(gpa);
    try T.expectEqualStrings("    // x();\n\n    // y();", e.insert);
    // apply and toggle back
    const applied = try std.mem.concat(gpa, u8, &.{ t[0..e.start], e.insert, t[e.end..] });
    defer gpa.free(applied);
    var back = (try toggleComment(gpa, applied, .{ .start = e.sel_start, .end = e.sel_end }, "//")).?;
    defer back.deinit(gpa);
    try T.expectEqualStrings("    x();\n\n    y();", back.insert);
    try T.expect((try toggleComment(gpa, t, .{ .start = 0, .end = 0 }, "")) == null);
    try T.expect((try toggleComment(gpa, "\n\n", .{ .start = 0, .end = 1 }, "//")) == null);
}

test "a selection that ends at a line start does not touch that line" {
    const gpa = T.allocator;
    const t = "a\nb\nc\n";
    var e = try indent(gpa, t, .{ .start = 0, .end = 4 }, "  ");
    defer e.deinit(gpa);
    try T.expectEqualStrings("  a\n  b", e.insert);
    try T.expectEqual(@as(usize, 0), e.start);
    try T.expectEqual(@as(usize, 3), e.end);
}

test "outdent takes a tab or up to the width in spaces" {
    const gpa = T.allocator;
    var e = try outdent(gpa, "\ta\n      b\n c\nd", .{ .start = 0, .end = 15 }, 4);
    defer e.deinit(gpa);
    try T.expectEqualStrings("a\n  b\nc\nd", e.insert);
}

test "return keeps the indent, adds a level after an open bracket and splits a pair" {
    const gpa = T.allocator;
    var a = try newline(gpa, "    foo();", .{ .start = 10, .end = 10 }, "    ");
    defer a.deinit(gpa);
    try T.expectEqualStrings("\n    ", a.insert);
    var b = try newline(gpa, "if (x) {", .{ .start = 8, .end = 8 }, "    ");
    defer b.deinit(gpa);
    try T.expectEqualStrings("\n    ", b.insert);
    var c = try newline(gpa, "f({})", .{ .start = 3, .end = 3 }, "  ");
    defer c.deinit(gpa);
    try T.expectEqualStrings("\n  \n", c.insert);
    try T.expectEqual(@as(usize, 3 + 3), c.sel_start);
    var d = try newline(gpa, "def f():", .{ .start = 8, .end = 8 }, "    ");
    defer d.deinit(gpa);
    try T.expectEqualStrings("\n    ", d.insert);
}

test "bracket matching forward, backward and unbalanced" {
    const t = "f(a[1], {b})";
    const m = matchBracket(t, 1).?;
    try T.expectEqual(@as(usize, 1), m.from);
    try T.expectEqual(@as(usize, 11), m.to);
    const back = matchBracket(t, 12).?; // after the last ")": the character before pairs
    try T.expectEqual(@as(usize, 11), back.from);
    try T.expectEqual(@as(usize, 1), back.to);
    try T.expect(matchBracket("(a", 0) == null);
    try T.expect(matchBracket("abc", 1) == null);
    const nested = matchBracket("((x))", 0).?;
    try T.expectEqual(@as(usize, 4), nested.to);
}

test "document dirty state follows the saved text and the line ending" {
    const gpa = T.allocator;
    var db: [100]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-doc-{d}.txt", .{std.c.getpid()}, 0);
    defer _ = std.c.unlink(path);
    try T.expect(textfile.write(gpa, path, "one\n", .lf, false));
    var l = textfile.read(gpa, path);
    defer l.deinit(gpa);
    var doc = Doc.fromLoaded(l);
    try T.expect(!doc.isDirty("one\n"));
    try T.expect(doc.isDirty("one!\n"));
    try T.expect(doc.isDirty("onx\n")); // same length, other bytes
    doc.line_ending = .crlf;
    try T.expect(doc.isDirty("one\n"));
    doc.line_ending = .lf;
    try T.expect(!doc.changedOnDisk(path));
    try T.expect(textfile.write(gpa, path, "two!\n", .lf, false));
    try T.expect(doc.changedOnDisk(path));
    doc.saved("two!\n", path);
    try T.expect(!doc.isDirty("two!\n"));
    try T.expect(!doc.changedOnDisk(path));
}

test "changedSpan keeps the head and tail and never cuts a character" {
    const a = changedSpan("one\ntwo\nthree\n", "one\nTWO!\nthree\n");
    try T.expectEqual(@as(usize, 4), a.start);
    try T.expectEqual(@as(usize, 7), a.old_end);
    try T.expectEqual(@as(usize, 8), a.new_end);
    const same = changedSpan("abc", "abc");
    try T.expectEqual(@as(usize, 3), same.start);
    try T.expectEqual(@as(usize, 3), same.old_end);
    // é (c3 a9) and è (c3 a8) share their first byte: the span starts before it
    const acc = changedSpan("a\u{e9}b", "a\u{e8}b");
    try T.expectEqual(@as(usize, 1), acc.start);
    try T.expectEqual(@as(usize, 3), acc.old_end);
    const grown = changedSpan("ab", "aXXb");
    try T.expectEqual(@as(usize, 1), grown.start);
    try T.expectEqual(@as(usize, 1), grown.old_end);
    try T.expectEqual(@as(usize, 3), grown.new_end);
    const empty = changedSpan("", "text");
    try T.expectEqual(@as(usize, 0), empty.start);
    try T.expectEqual(@as(usize, 4), empty.new_end);
}

test "reindent converts leading whitespace and keeps the rest" {
    const a = std.testing.allocator;
    const to_tabs = try reindent(a, "a\n        b\n      c\n\n  \nd  x", 4, true);
    defer a.free(to_tabs);
    try std.testing.expectEqualStrings("a\n\t\tb\n\t  c\n\n  \nd  x", to_tabs);
    const to_spaces = try reindent(a, "\tx\n \ty\n", 4, false);
    defer a.free(to_spaces);
    try std.testing.expectEqualStrings("    x\n    y\n", to_spaces);
}

fn applyTo(text: []const u8, e: Edit) ![]u8 {
    return std.fmt.allocPrint(T.allocator, "{s}{s}{s}", .{ text[0..e.start], e.insert, text[e.end..] });
}

test "typing a bracket adds its closer, a quote after a word does not" {
    var e = (try typeChar(T.allocator, "foo ", .{ .start = 4, .end = 4 }, '(', true)).?;
    defer e.deinit(T.allocator);
    try T.expectEqualStrings("()", e.insert);
    try T.expectEqual(@as(usize, 5), e.sel_start);
    // before a letter: plain
    try T.expect((try typeChar(T.allocator, "ab", .{ .start = 0, .end = 0 }, '(', true)) == null);
    // a quote straight after a word character stays single
    try T.expect((try typeChar(T.allocator, "it", .{ .start = 2, .end = 2 }, '\'', true)) == null);
    // plain text is never paired
    try T.expect((try typeChar(T.allocator, "", .{ .start = 0, .end = 0 }, '(', false)) == null);
    // an opening quote after a space pairs
    var q = (try typeChar(T.allocator, "x = ", .{ .start = 4, .end = 4 }, '"', true)).?;
    defer q.deinit(T.allocator);
    try T.expectEqualStrings("\"\"", q.insert);
}

test "typing a closer over the same closer steps over it" {
    var e = (try typeChar(T.allocator, "f()", .{ .start = 2, .end = 2 }, ')', true)).?;
    defer e.deinit(T.allocator);
    try T.expect(e.move_only);
    try T.expectEqual(@as(usize, 3), e.sel_start);
    var q = (try typeChar(T.allocator, "\"a\"", .{ .start = 2, .end = 2 }, '"', true)).?;
    defer q.deinit(T.allocator);
    try T.expect(q.move_only);
}

test "typing a bracket over a selection wraps it and keeps it selected" {
    var e = (try typeChar(T.allocator, "a bc d", .{ .start = 2, .end = 4 }, '[', true)).?;
    defer e.deinit(T.allocator);
    const out = try applyTo("a bc d", e);
    defer T.allocator.free(out);
    try T.expectEqualStrings("a [bc] d", out);
    try T.expectEqual(@as(usize, 3), e.sel_start);
    try T.expectEqual(@as(usize, 5), e.sel_end);
}

test "backspace removes an empty pair and goes back to the tab stop" {
    var e = (try backspace(T.allocator, "f()", .{ .start = 2, .end = 2 }, true, 4)).?;
    defer e.deinit(T.allocator);
    try T.expectEqual(@as(usize, 1), e.start);
    try T.expectEqual(@as(usize, 3), e.end);
    // six leading spaces with a stop of 4: back to column 4
    var t = (try backspace(T.allocator, "      x", .{ .start = 6, .end = 6 }, true, 4)).?;
    defer t.deinit(T.allocator);
    try T.expectEqual(@as(usize, 4), t.start);
    // exactly on a stop: a whole level
    var w2 = (try backspace(T.allocator, "        x", .{ .start = 8, .end = 8 }, true, 4)).?;
    defer w2.deinit(T.allocator);
    try T.expectEqual(@as(usize, 4), w2.start);
    // text before the caret, tabs or a selection: the text view's own
    try T.expect((try backspace(T.allocator, "  a ", .{ .start = 4, .end = 4 }, true, 4)) == null);
    try T.expect((try backspace(T.allocator, "    ", .{ .start = 4, .end = 4 }, true, null)) == null);
    try T.expect((try backspace(T.allocator, "ab", .{ .start = 0, .end = 2 }, true, 4)) == null);
}

test "select line grows by one line each time" {
    const text = "one\ntwo\nthree";
    const a = selectLine(text, .{ .start = 5, .end = 5 });
    try T.expectEqual(@as(usize, 4), a.start);
    try T.expectEqual(@as(usize, 8), a.end);
    const b = selectLine(text, a);
    try T.expectEqual(@as(usize, 13), b.end);
}

test "delete lines takes the newline before the last line" {
    var e = (try deleteLines(T.allocator, "a\nb\nc", .{ .start = 4, .end = 4 })).?;
    defer e.deinit(T.allocator);
    const out = try applyTo("a\nb\nc", e);
    defer T.allocator.free(out);
    try T.expectEqualStrings("a\nb", out);
    var m = (try deleteLines(T.allocator, "a\nb\nc", .{ .start = 2, .end = 4 })).?;
    defer m.deinit(T.allocator);
    const out2 = try applyTo("a\nb\nc", m);
    defer T.allocator.free(out2);
    try T.expectEqualStrings("a\nc", out2);
}

fn moveRes(text: []const u8, sel: Sel, down: bool, copy: bool) !?[]u8 {
    var e = (try moveLines(T.allocator, text, sel, down, copy)) orelse return null;
    defer e.deinit(T.allocator);
    return try applyTo(text, e);
}

test "move lines swaps with the neighbour and the selection follows" {
    const down = (try moveRes("a\nb\nc\n", .{ .start = 0, .end = 0 }, true, false)).?;
    defer T.allocator.free(down);
    try T.expectEqualStrings("b\na\nc\n", down);
    const up = (try moveRes("a\nb\nc", .{ .start = 4, .end = 4 }, false, false)).?;
    defer T.allocator.free(up);
    try T.expectEqualStrings("a\nc\nb", up);
    // down into a last line with no newline keeps the text without a final newline
    const last = (try moveRes("a\nb", .{ .start = 0, .end = 0 }, true, false)).?;
    defer T.allocator.free(last);
    try T.expectEqualStrings("b\na", last);
    try T.expect((try moveRes("a\nb", .{ .start = 0, .end = 0 }, false, false)) == null);
    try T.expect((try moveRes("a\nb", .{ .start = 2, .end = 2 }, true, false)) == null);
    var e = (try moveLines(T.allocator, "ab\ncd\n", .{ .start = 1, .end = 1 }, true, false)).?;
    defer e.deinit(T.allocator);
    try T.expectEqual(@as(usize, 4), e.sel_start);
}

test "copy lines duplicates below or above" {
    const dn = (try moveRes("a\nb\n", .{ .start = 0, .end = 0 }, true, true)).?;
    defer T.allocator.free(dn);
    try T.expectEqualStrings("a\na\nb\n", dn);
    const upc = (try moveRes("a\nb\n", .{ .start = 2, .end = 2 }, false, true)).?;
    defer T.allocator.free(upc);
    try T.expectEqualStrings("a\nb\nb\n", upc);
    const tail = (try moveRes("a\nb", .{ .start = 2, .end = 2 }, true, true)).?;
    defer T.allocator.free(tail);
    try T.expectEqualStrings("a\nb\nb", tail);
    var e = (try moveLines(T.allocator, "a\nb", .{ .start = 2, .end = 2 }, true, true)).?;
    defer e.deinit(T.allocator);
    try T.expectEqual(@as(usize, 4), e.sel_start);
}
