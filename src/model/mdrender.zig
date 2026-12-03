//! Markdown for the renderer (Kore `MarkdownRenderer`): the text as a flat list of styled runs the view turns into
//! an attributed string. Blocks: headings, paragraphs, fenced code, quotes, bullet and numbered lists (with task
//! boxes), rules and pipe tables, block quotes that nest and hold any block, a picture alone on a line (`![alt](src)`
//! or `<img src alt>`: Kore's one HTML block), and a mermaid fence (drawn by the view). Inline: code, bold, italic,
//! strike, links, images in a line of text (their alt text). Pure Zig.
//! shortcut: a quote's lazy continuation line (no `>`) ends the quote; Kore's parser continues the paragraph.
const std = @import("std");

/// `image`: a picture alone on its line (`text` is its alt, `link` its source). `diagram`: a mermaid fence (`text` is
/// its source).
pub const Block = enum { para, h1, h2, h3, h4, h5, h6, code, bullet, ordered, rule, table, image, diagram };

pub const Run = struct {
    text: []const u8,
    block: Block = .para,
    /// List depth, 0 for the first level.
    indent: u8 = 0,
    /// How many block quotes the run sits in.
    quote: u8 = 0,
    bold: bool = false,
    italic: bool = false,
    code: bool = false,
    strike: bool = false,
    link: ?[]const u8 = null,
    /// The last run of its paragraph: a line break follows.
    end: bool = false,
};

pub const Doc = struct {
    arena: std.heap.ArenaAllocator,
    runs: []Run,
    /// The first heading's text, for a title.
    pub fn deinit(self: *Doc) void {
        self.arena.deinit();
    }
};

fn isFence(line: []const u8) bool {
    const t = std.mem.trimStart(u8, line, " ");
    return std.mem.startsWith(u8, t, "```") or std.mem.startsWith(u8, t, "~~~");
}

fn isRule(t: []const u8) bool {
    if (t.len < 3) return false;
    const c = t[0];
    if (c != '-' and c != '*' and c != '_') return false;
    for (t) |x| if (x != c and x != ' ') return false;
    return true;
}

/// A fence whose info string is `mermaid`: the view draws it as a diagram (Kore `MarkdownSegment.split`).
fn isMermaid(line: []const u8) bool {
    const t = std.mem.trimStart(u8, line, " ");
    const info = std.mem.trim(u8, std.mem.trimStart(u8, t, "`~"), " \t");
    return std.ascii.eqlIgnoreCase(info, "mermaid");
}

pub const Picture = struct { src: []const u8, alt: []const u8 };

/// `![alt](src)` or `<img src="..." alt="...">` alone on its line (Kore `standaloneImage`); a title after the source
/// and `<>` around it are dropped.
pub fn standaloneImage(line: []const u8) ?Picture {
    const s = std.mem.trim(u8, line, " \t");
    if (std.mem.startsWith(u8, s, "![") and std.mem.endsWith(u8, s, ")")) {
        const close = std.mem.indexOf(u8, s, "](") orelse return null;
        const alt = s[2..close];
        var src = s[close + 2 .. s.len - 1];
        if (std.mem.indexOfScalar(u8, src, ' ')) |sp| src = src[0..sp];
        src = std.mem.trim(u8, src, "<>");
        if (src.len == 0 or std.mem.indexOfScalar(u8, alt, ']') != null) return null;
        return .{ .src = src, .alt = alt };
    }
    if (s.len > 4 and std.ascii.eqlIgnoreCase(s[0..4], "<img") and s[s.len - 1] == '>') {
        const src = attribute("src", s) orelse return null;
        return .{ .src = src, .alt = attribute("alt", s) orelse "" };
    }
    return null;
}

fn attribute(name: []const u8, tag: []const u8) ?[]const u8 {
    for ([_]u8{ '"', '\'' }) |q| {
        var key: [16]u8 = undefined;
        const k = std.fmt.bufPrint(&key, "{s}={c}", .{ name, q }) catch return null;
        const at = std.ascii.findIgnoreCase(tag, k) orelse continue;
        const from = at + k.len;
        const end = std.mem.indexOfScalarPos(u8, tag, from, q) orelse continue;
        return tag[from..end];
    }
    return null;
}

const ListItem = struct { indent: u8, ordered: bool, number: []const u8, rest: []const u8 };

fn listItem(line: []const u8) ?ListItem {
    var i: usize = 0;
    while (i < line.len and line[i] == ' ') i += 1;
    const ind: u8 = @intCast(@min(i / 2, 8));
    if (i + 1 < line.len and (line[i] == '-' or line[i] == '*' or line[i] == '+') and line[i + 1] == ' ') {
        return .{ .indent = ind, .ordered = false, .number = "", .rest = line[i + 2 ..] };
    }
    var d = i;
    while (d < line.len and std.ascii.isDigit(line[d])) d += 1;
    if (d > i and d + 1 < line.len and (line[d] == '.' or line[d] == ')') and line[d + 1] == ' ') {
        return .{ .indent = ind, .ordered = true, .number = line[i .. d + 1], .rest = line[d + 2 ..] };
    }
    return null;
}

fn splitRow(a: std.mem.Allocator, line: []const u8) ![][]const u8 {
    var t = std.mem.trim(u8, line, " ");
    if (t.len > 0 and t[0] == '|') t = t[1..];
    if (t.len > 0 and t[t.len - 1] == '|') t = t[0 .. t.len - 1];
    var cells: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, t, '|');
    while (it.next()) |c| try cells.append(a, std.mem.trim(u8, c, " "));
    return cells.items;
}

fn isSeparatorRow(line: []const u8) bool {
    if (std.mem.indexOfScalar(u8, line, '|') == null and std.mem.indexOfScalar(u8, line, '-') == null) return false;
    var any = false;
    for (line) |c| switch (c) {
        '|', '-', ':', ' ' => if (c == '-') {
            any = true;
        },
        else => return false,
    };
    return any and std.mem.indexOfScalar(u8, line, '|') != null;
}

/// Inline runs of `s`, each carrying `base`'s block and flags.
fn inl(a: std.mem.Allocator, out: *std.ArrayList(Run), s: []const u8, base: Run) !void {
    var plain_start: usize = 0;
    var i: usize = 0;
    const flush = struct {
        fn f(al: std.mem.Allocator, o: *std.ArrayList(Run), b: Run, text: []const u8) !void {
            if (text.len == 0) return;
            var r = b;
            r.text = text;
            r.end = false;
            try o.append(al, r);
        }
    }.f;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and i + 1 < s.len and (std.ascii.isPrint(s[i + 1]) and !std.ascii.isAlphanumeric(s[i + 1]) and s[i + 1] != ' ')) {
            try flush(a, out, base, s[plain_start..i]);
            plain_start = i + 1;
            i += 2;
            continue;
        }
        if (c == '`') {
            if (std.mem.indexOfScalarPos(u8, s, i + 1, '`')) |e| {
                try flush(a, out, base, s[plain_start..i]);
                var r = base;
                r.text = s[i + 1 .. e];
                r.code = true;
                try out.append(a, r);
                i = e + 1;
                plain_start = i;
                continue;
            }
        } else if ((c == '*' or c == '_') and i + 1 < s.len and s[i + 1] != ' ') {
            const run: usize = if (s[i + 1] == c) 2 else 1;
            const mark = s[i .. i + run];
            // A `_` inside a word is not emphasis.
            const word_inner = c == '_' and i > 0 and std.ascii.isAlphanumeric(s[i - 1]);
            if (!word_inner and i + run < s.len and s[i + run] != ' ') {
                if (std.mem.indexOfPos(u8, s, i + run, mark)) |e| {
                    if (e > i + run and s[e - 1] != ' ') {
                        try flush(a, out, base, s[plain_start..i]);
                        var inner = base;
                        if (run == 2) inner.bold = true else inner.italic = true;
                        try inl(a, out, s[i + run .. e], inner);
                        i = e + run;
                        plain_start = i;
                        continue;
                    }
                }
            }
        } else if (c == '~' and i + 1 < s.len and s[i + 1] == '~') {
            if (std.mem.indexOfPos(u8, s, i + 2, "~~")) |e| {
                try flush(a, out, base, s[plain_start..i]);
                var inner = base;
                inner.strike = true;
                try inl(a, out, s[i + 2 .. e], inner);
                i = e + 2;
                plain_start = i;
                continue;
            }
        } else if (c == '[' or (c == '!' and i + 1 < s.len and s[i + 1] == '[')) {
            const image = c == '!';
            const open = if (image) i + 1 else i;
            if (std.mem.indexOfScalarPos(u8, s, open + 1, ']')) |close| {
                if (close + 1 < s.len and s[close + 1] == '(') {
                    if (std.mem.indexOfScalarPos(u8, s, close + 2, ')')) |e| {
                        try flush(a, out, base, s[plain_start..i]);
                        var inner = base;
                        const dest = std.mem.trim(u8, s[close + 2 .. e], " ");
                        // A title after the address is not part of it.
                        inner.link = if (std.mem.indexOfScalar(u8, dest, ' ')) |sp| dest[0..sp] else dest;
                        if (image) {
                            inner.italic = true;
                            try inl(a, out, if (close > open + 1) s[open + 1 .. close] else "image", inner);
                        } else try inl(a, out, s[open + 1 .. close], inner);
                        i = e + 1;
                        plain_start = i;
                        continue;
                    }
                }
            }
        } else if (c == '<' and std.mem.startsWith(u8, s[i + 1 ..], "http")) {
            if (std.mem.indexOfScalarPos(u8, s, i + 1, '>')) |e| {
                try flush(a, out, base, s[plain_start..i]);
                var r = base;
                r.text = s[i + 1 .. e];
                r.link = r.text;
                try out.append(a, r);
                i = e + 1;
                plain_start = i;
                continue;
            }
        }
        i += 1;
    }
    try flush(a, out, base, s[plain_start..]);
}

fn endPara(out: *std.ArrayList(Run), a: std.mem.Allocator, block: Block, indent: u8) !void {
    if (out.items.len > 0 and out.items[out.items.len - 1].block == block and !out.items[out.items.len - 1].end) {
        out.items[out.items.len - 1].end = true;
    } else try out.append(a, .{ .text = "", .block = block, .indent = indent, .end = true });
}

pub fn parse(gpa: std.mem.Allocator, src: []const u8) !Doc {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    var out: std.ArrayList(Run) = .empty;
    try blocks(a, lines.items, &out);
    return .{ .arena = arena, .runs = out.items };
}

/// The blocks of `lines`, appended to `out`; a block quote parses its inner lines the same way and marks their runs.
fn blocks(a: std.mem.Allocator, lines: []const []const u8, out: *std.ArrayList(Run)) std.mem.Allocator.Error!void {
    var para: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    const Flush = struct {
        fn f(al: std.mem.Allocator, o: *std.ArrayList(Run), p: *std.ArrayList(u8), block: Block) !void {
            if (p.items.len == 0) return;
            const text = try p.toOwnedSlice(al);
            try inl(al, o, text, .{ .text = "", .block = block });
            try endPara(o, al, block, 0);
        }
    }.f;
    while (i < lines.len) : (i += 1) {
        const line = lines[i];
        const t = std.mem.trim(u8, line, " \t");
        if (t.len == 0) {
            try Flush(a, out, &para, .para);
            continue;
        }
        if (isFence(line)) {
            try Flush(a, out, &para, .para);
            var code: std.ArrayList(u8) = .empty;
            i += 1;
            while (i < lines.len and !isFence(lines[i])) : (i += 1) {
                if (code.items.len > 0) try code.append(a, '\n');
                try code.appendSlice(a, lines[i]);
            }
            if (isMermaid(line)) {
                try out.append(a, .{ .text = code.items, .block = .diagram, .end = true });
            } else try out.append(a, .{ .text = code.items, .block = .code, .code = true, .end = true });
            continue;
        }
        if (t[0] == '#') {
            var h: usize = 0;
            while (h < t.len and t[h] == '#') h += 1;
            if (h <= 6 and h < t.len and t[h] == ' ') {
                try Flush(a, out, &para, .para);
                const block: Block = @enumFromInt(@intFromEnum(Block.h1) + h - 1);
                try inl(a, out, std.mem.trim(u8, std.mem.trimEnd(u8, t[h + 1 ..], "#"), " "), .{ .text = "", .block = block, .bold = true });
                try endPara(out, a, block, 0);
                continue;
            }
        }
        if (isRule(t)) {
            try Flush(a, out, &para, .para);
            try out.append(a, .{ .text = "", .block = .rule, .end = true });
            continue;
        }
        if (t[0] == '>') {
            try Flush(a, out, &para, .para);
            var inner: std.ArrayList([]const u8) = .empty;
            while (i < lines.len) : (i += 1) {
                const ql = std.mem.trimStart(u8, lines[i], " ");
                if (ql.len == 0 or ql[0] != '>') {
                    i -= 1;
                    break;
                }
                // One `>` and the space after it; a second `>` is a quote inside this one.
                try inner.append(a, if (ql.len > 1 and ql[1] == ' ') ql[2..] else ql[1..]);
            }
            const first = out.items.len;
            try blocks(a, inner.items, out);
            for (out.items[first..]) |*r| r.quote +|= 1;
            continue;
        }
        if (std.mem.indexOfScalar(u8, t, '|') != null and i + 1 < lines.len and isSeparatorRow(lines[i + 1])) {
            try Flush(a, out, &para, .para);
            var rows: std.ArrayList([][]const u8) = .empty;
            try rows.append(a, try splitRow(a, line));
            i += 2;
            while (i < lines.len and std.mem.indexOfScalar(u8, lines[i], '|') != null) : (i += 1) try rows.append(a, try splitRow(a, lines[i]));
            i -= 1;
            // One run per row, its cells joined by tabs; the view sets the tab stops from the cells' widths.
            for (rows.items, 0..) |r, ri| {
                var text: std.ArrayList(u8) = .empty;
                var cols: usize = 0;
                for (rows.items) |rr| cols = @max(cols, rr.len);
                for (0..cols) |ci| {
                    if (ci > 0) try text.append(a, '\t');
                    try text.appendSlice(a, if (ci < r.len) r[ci] else "");
                }
                try out.append(a, .{ .text = text.items, .block = .table, .bold = ri == 0, .end = true });
            }
            continue;
        }
        if (listItem(line)) |li| {
            try Flush(a, out, &para, .para);
            var text: std.ArrayList(u8) = .empty;
            var rest = li.rest;
            if (std.mem.startsWith(u8, rest, "[ ] ")) {
                try text.appendSlice(a, "\u{2610} ");
                rest = rest[4..];
            } else if (std.mem.startsWith(u8, rest, "[x] ") or std.mem.startsWith(u8, rest, "[X] ")) {
                try text.appendSlice(a, "\u{2611} ");
                rest = rest[4..];
            }
            try text.appendSlice(a, rest);
            // Indented lines that are not items continue the item.
            while (i + 1 < lines.len) {
                const nx = lines[i + 1];
                const nt = std.mem.trim(u8, nx, " \t");
                if (nt.len == 0 or listItem(nx) != null or nx[0] != ' ' or isFence(nx)) break;
                try text.append(a, ' ');
                try text.appendSlice(a, nt);
                i += 1;
            }
            const block: Block = if (li.ordered) .ordered else .bullet;
            const prefix = if (li.ordered) try std.fmt.allocPrint(a, "{s} ", .{li.number}) else "\u{2022} ";
            try out.append(a, .{ .text = prefix, .block = block, .indent = li.indent });
            try inl(a, out, text.items, .{ .text = "", .block = block, .indent = li.indent });
            try endPara(out, a, block, li.indent);
            continue;
        }
        if (standaloneImage(t)) |img| {
            try Flush(a, out, &para, .para);
            try out.append(a, .{ .text = img.alt, .block = .image, .link = img.src, .end = true });
            continue;
        }
        if (para.items.len > 0) try para.append(a, ' ');
        try para.appendSlice(a, t);
    }
    try Flush(a, out, &para, .para);
}

fn find(d: Doc, text: []const u8) ?Run {
    for (d.runs) |r| if (std.mem.eql(u8, r.text, text)) return r;
    return null;
}

test "headings, paragraphs and inline styles" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "# Title\n\nSome **bold** and *it* and `code` with [a link](http://x.y \"t\") and ~~gone~~.\nSecond line.\n");
    defer d.deinit();
    try std.testing.expectEqual(Block.h1, d.runs[0].block);
    try std.testing.expect(d.runs[0].bold);
    try std.testing.expectEqualStrings("Title", d.runs[0].text);
    try std.testing.expect(find(d, "bold").?.bold);
    try std.testing.expect(find(d, "it").?.italic);
    try std.testing.expect(find(d, "code").?.code);
    try std.testing.expectEqualStrings("http://x.y", find(d, "a link").?.link.?);
    try std.testing.expect(find(d, "gone").?.strike);
    // the two lines are one paragraph; it ends once
    var ends: usize = 0;
    for (d.runs) |r| if (r.block == .para and r.end) {
        ends += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), ends);
}

test "lists, tasks, quotes, rules, fences and tables" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "- one\n  more\n  - nested\n1. first\n- [x] done\n\n> quoted\n> text\n\n---\n\n```zig\nconst a = 1;\n# not a heading\n```\n\n| a | bb |\n|---|---|\n| 1 | 22 |\n");
    defer d.deinit();
    try std.testing.expectEqualStrings("\u{2022} ", d.runs[0].text);
    try std.testing.expectEqual(Block.bullet, d.runs[0].block);
    try std.testing.expect(find(d, "one more") != null);
    var nested = false;
    var ordered = false;
    var rule = false;
    var code: ?Run = null;
    var table_rows: usize = 0;
    var quote = false;
    for (d.runs) |r| {
        if (r.block == .bullet and r.indent == 1) nested = true;
        if (r.block == .ordered and std.mem.eql(u8, r.text, "1. ")) ordered = true;
        if (r.block == .rule) rule = true;
        if (r.block == .code) code = r;
        if (r.block == .table) table_rows += 1;
        if (r.quote == 1 and std.mem.eql(u8, r.text, "quoted text")) quote = true;
    }
    try std.testing.expect(nested and ordered and rule and quote);
    try std.testing.expectEqualStrings("const a = 1;\n# not a heading", code.?.text);
    try std.testing.expectEqual(@as(usize, 2), table_rows);
    const header = find(d, "a\tbb") orelse return error.TestUnexpectedResult;
    try std.testing.expect(header.bold and header.block == .table and !header.code);
    try std.testing.expect(find(d, "1\t22") != null);
    try std.testing.expect(find(d, "\u{2611} done") != null);
}

test "nested quotes carry their depth, and hold lists and code" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "> outer\n> > inner\n> > - item\n>\n> back\n\nplain\n");
    defer d.deinit();
    var depth: [4]u8 = @splat(255);
    var seen: usize = 0;
    for (d.runs) |r| {
        if (std.mem.eql(u8, r.text, "outer")) depth[0] = r.quote;
        if (std.mem.eql(u8, r.text, "inner")) depth[1] = r.quote;
        if (std.mem.eql(u8, r.text, "item")) depth[2] = r.quote;
        if (std.mem.eql(u8, r.text, "back")) depth[3] = r.quote;
        if (std.mem.eql(u8, r.text, "plain")) seen = r.quote + 1;
    }
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 2, 1 }, &depth);
    try std.testing.expectEqual(@as(usize, 1), seen);
}

test "a picture alone on a line, in Markdown or as an img tag, and a mermaid fence" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "Text\n![logo](img/a b.png \"t\")\n<img src='x.png' alt=\"An X\">\n![a](<p.png>)\ninline ![no](n.png) here\n```mermaid\ngraph TD\nA-->B\n```\n```zig\nconst a = 1;\n```\n");
    defer d.deinit();
    var pics: [3]Run = undefined;
    var n: usize = 0;
    var diagram: ?Run = null;
    var code = false;
    for (d.runs) |r| {
        if (r.block == .image) {
            pics[n] = r;
            n += 1;
        }
        if (r.block == .diagram) diagram = r;
        if (r.block == .code) code = true;
    }
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqualStrings("logo", pics[0].text);
    try std.testing.expectEqualStrings("img/a", pics[0].link.?);
    try std.testing.expectEqualStrings("x.png", pics[1].link.?);
    try std.testing.expectEqualStrings("An X", pics[1].text);
    try std.testing.expectEqualStrings("p.png", pics[2].link.?);
    try std.testing.expectEqualStrings("graph TD\nA-->B", diagram.?.text);
    try std.testing.expect(code);
    try std.testing.expect(standaloneImage("not an image") == null);
    try std.testing.expect(standaloneImage("![a](b) and more") == null);
}
