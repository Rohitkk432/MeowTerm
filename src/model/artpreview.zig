//! What a card in the Artifacts grid shows of a page, made without running it: a few lines of its text.
//! HTML is read as text only (tags dropped, `<script>`, `<style>` and `<head>` skipped, nothing loaded, no script runs)
//! and Markdown has its markers removed. The result is a small text file kept in the thumbnail cache, named by the
//! content hash, so a changed file (a new hash) makes a new preview and the old one is never read again.
//! Format: one line each, the first byte a kind (`H` heading, `T` text), then the text.
const std = @import("std");

pub const max_lines = 7;
pub const max_line = 72;
/// Only the start of a page is read.
pub const max_read = 256 * 1024;
/// Bumped when the preview format or the drawing changes: older cache files are then ignored.
pub const version = "v1";

pub const Kind = enum { text, image };

/// The cache file name for content with hash `hash` (64 hex digits): `<32 hex>-v1.txt` or `.png`.
pub fn cacheName(buf: []u8, hash: []const u8, kind: Kind) ?[]const u8 {
    if (hash.len < 32) return null;
    return std.fmt.bufPrint(buf, "{s}-{s}.{s}", .{ hash[0..32], version, if (kind == .image) "png" else "txt" }) catch null;
}

const Builder = struct {
    a: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    line: std.ArrayList(u8) = .empty,
    heading: bool = false,
    n: usize = 0,

    fn flush(self: *Builder) !void {
        defer {
            self.line.clearRetainingCapacity();
            self.heading = false;
        }
        const t = std.mem.trim(u8, self.line.items, " \t\r");
        if (t.len == 0 or self.n >= max_lines) return;
        try self.out.append(self.a, if (self.heading) 'H' else 'T');
        try self.out.appendSlice(self.a, cut(t));
        try self.out.append(self.a, '\n');
        self.n += 1;
    }

    fn full(self: *const Builder) bool {
        return self.n >= max_lines;
    }

    /// Text of a line: whitespace runs become one space.
    fn text(self: *Builder, s: []const u8) !void {
        for (s) |ch| {
            if (ch == '\n' or ch == '\r' or ch == '\t' or ch == ' ') {
                if (self.line.items.len > 0 and self.line.items[self.line.items.len - 1] != ' ') try self.line.append(self.a, ' ');
            } else if (ch >= 0x20) try self.line.append(self.a, ch);
            if (self.line.items.len > 4 * max_line) break;
        }
    }
};

/// At most `max_line` bytes, never ending inside a UTF-8 character.
fn cut(s: []const u8) []const u8 {
    if (s.len <= max_line) return s;
    var n: usize = max_line;
    while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
    return s[0..n];
}

fn isBlock(name: []const u8) bool {
    const blocks = [_][]const u8{ "p", "div", "br", "li", "tr", "section", "article", "header", "footer", "ul", "ol", "table", "pre", "blockquote", "hr", "main", "nav" };
    for (blocks) |b| if (std.ascii.eqlIgnoreCase(name, b)) return true;
    return false;
}

fn isHeading(name: []const u8) bool {
    return name.len == 2 and (name[0] == 'h' or name[0] == 'H') and name[1] >= '1' and name[1] <= '3';
}

fn entity(s: []const u8) ?struct { ch: []const u8, len: usize } {
    const table = [_]struct { name: []const u8, ch: []const u8 }{
        .{ .name = "&amp;", .ch = "&" },   .{ .name = "&lt;", .ch = "<" },    .{ .name = "&gt;", .ch = ">" },
        .{ .name = "&quot;", .ch = "\"" }, .{ .name = "&#39;", .ch = "'" },   .{ .name = "&nbsp;", .ch = " " },
        .{ .name = "&mdash;", .ch = "-" }, .{ .name = "&ndash;", .ch = "-" }, .{ .name = "&middot;", .ch = "." },
    };
    for (table) |t| if (std.mem.startsWith(u8, s, t.name)) return .{ .ch = t.ch, .len = t.name.len };
    return null;
}

/// The preview lines of an HTML page.
pub fn fromHtml(a: std.mem.Allocator, bytes_in: []const u8) ![]u8 {
    const bytes = bytes_in[0..@min(bytes_in.len, max_read)];
    var b = Builder{ .a = a };
    errdefer b.out.deinit(a);
    defer b.line.deinit(a);
    var i: usize = 0;
    var skip_until: ?[]const u8 = null; // a closing tag name: everything up to it is dropped
    var in_heading = false;
    while (i < bytes.len and !b.full()) {
        const ch = bytes[i];
        if (ch == '<') {
            const close = std.mem.indexOfScalarPos(u8, bytes, i, '>') orelse break;
            var tag = bytes[i + 1 .. close];
            i = close + 1;
            if (tag.len >= 3 and std.mem.startsWith(u8, tag, "!--")) {
                // A comment may hold a `>`: skip to its real end.
                const end = std.mem.indexOfPos(u8, bytes, close - @min(close, 2), "-->") orelse break;
                i = @max(i, end + 3);
                continue;
            }
            const closing = tag.len > 0 and tag[0] == '/';
            if (closing) tag = tag[1..];
            var name_end: usize = 0;
            while (name_end < tag.len and (std.ascii.isAlphanumeric(tag[name_end]) or tag[name_end] == '!')) name_end += 1;
            const name = tag[0..name_end];
            if (skip_until) |want| {
                if (closing and std.ascii.eqlIgnoreCase(name, want)) skip_until = null;
                continue;
            }
            if (!closing) {
                inline for (.{ "script", "style", "head", "svg", "noscript", "template" }) |s| if (std.ascii.eqlIgnoreCase(name, s)) {
                    skip_until = s;
                };
                if (skip_until != null) continue;
            }
            if (isHeading(name)) {
                try b.flush();
                in_heading = !closing;
                b.heading = in_heading;
                continue;
            }
            if (isBlock(name)) {
                try b.flush();
                b.heading = in_heading;
            }
            continue;
        }
        if (skip_until != null) {
            i = std.mem.indexOfScalarPos(u8, bytes, i, '<') orelse break;
            continue;
        }
        if (ch == '&') {
            if (entity(bytes[i..])) |e| {
                try b.text(e.ch);
                i += e.len;
                continue;
            }
        }
        // Plain text up to the next tag or entity.
        var j = i;
        while (j < bytes.len and bytes[j] != '<' and bytes[j] != '&') j += 1;
        if (j == i) j = i + 1;
        try b.text(bytes[i..j]);
        i = j;
    }
    try b.flush();
    return b.out.toOwnedSlice(a);
}

/// The preview lines of a Markdown file: `#` lines are headings, list and quote markers and emphasis marks are dropped,
/// fenced code and bare rules are skipped.
pub fn fromMarkdown(a: std.mem.Allocator, bytes_in: []const u8) ![]u8 {
    const bytes = bytes_in[0..@min(bytes_in.len, max_read)];
    var b = Builder{ .a = a };
    errdefer b.out.deinit(a);
    defer b.line.deinit(a);
    var in_fence = false;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        if (b.full()) break;
        var l = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, l, "```") or std.mem.startsWith(u8, l, "~~~")) {
            in_fence = !in_fence;
            continue;
        }
        if (in_fence or l.len == 0) continue;
        if (std.mem.startsWith(u8, l, "---") or std.mem.startsWith(u8, l, "***") or std.mem.startsWith(u8, l, "___")) continue;
        var heading = false;
        if (l[0] == '#') {
            heading = true;
            l = std.mem.trimStart(u8, l, "# ");
        } else {
            while (l.len > 0 and (l[0] == '>' or l[0] == '-' or l[0] == '*' or l[0] == '+' or l[0] == ' ')) l = l[1..];
        }
        b.heading = heading;
        for (l) |ch| {
            if (ch == '*' or ch == '`' or ch == '_' or ch == '|') continue;
            try b.line.append(a, ch);
        }
        try b.flush();
    }
    return b.out.toOwnedSlice(a);
}

/// The first lines of a plain text file.
pub fn fromText(a: std.mem.Allocator, bytes_in: []const u8) ![]u8 {
    const bytes = bytes_in[0..@min(bytes_in.len, max_read)];
    var b = Builder{ .a = a };
    errdefer b.out.deinit(a);
    defer b.line.deinit(a);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        if (b.full()) break;
        try b.text(raw);
        try b.flush();
    }
    return b.out.toOwnedSlice(a);
}

/// One preview line: its kind and text. `null` at the end.
pub const Line = struct { heading: bool, text: []const u8 };

pub fn nextLine(it: *std.mem.SplitIterator(u8, .scalar)) ?Line {
    while (it.next()) |l| {
        if (l.len < 2) continue;
        return .{ .heading = l[0] == 'H', .text = l[1..] };
    }
    return null;
}

test "html preview: tags, script, style and head are dropped, headings marked, entities read" {
    const a = std.testing.allocator;
    const html =
        \\<!doctype html><html><head><title>Hidden</title><style>body{color:red}</style></head>
        \\<body><script>var x = "<b>no</b>";</script>
        \\<h1>Quarterly   plan</h1><p>Fish &amp; chips are <b>cheap</b>.</p>
        \\<!-- a > b --><div>Second<br>line</div><ul><li>one</li><li>two</li></ul></body></html>
    ;
    const out = try fromHtml(a, html);
    defer a.free(out);
    try std.testing.expectEqualStrings("HQuarterly plan\nTFish & chips are cheap.\nTSecond\nTline\nTone\nTtwo\n", out);
}

test "html preview: an unclosed tag or script ends the text, it never reads past the end" {
    const a = std.testing.allocator;
    const out = try fromHtml(a, "<p>Start</p><script>never closed");
    defer a.free(out);
    try std.testing.expectEqualStrings("TStart\n", out);
    const open = try fromHtml(a, "<p>Half <b");
    defer a.free(open);
    try std.testing.expectEqualStrings("THalf\n", open);
    const empty = try fromHtml(a, "");
    defer a.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
}

test "html preview: at most seven lines of at most 72 bytes, cut on a character edge" {
    const a = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(a);
    for (0..20) |_| try src.appendSlice(a, "<p>line</p>");
    try src.appendSlice(a, "<p>");
    for (0..40) |_| try src.appendSlice(a, "\u{e9}\u{e9}");
    const out = try fromHtml(a, src.items);
    defer a.free(out);
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, out, '\n');
    while (nextLine(&it)) |l| : (n += 1) try std.testing.expect(l.text.len <= max_line);
    try std.testing.expectEqual(@as(usize, max_lines), n);
    const ten = "\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}";
    const wide = try fromHtml(a, "<p>" ++ ten ++ ten ++ ten ++ ten ++ ten ++ ten ++ ten ++ ten ++ "</p>");
    defer a.free(wide);
    try std.testing.expect(std.unicode.utf8ValidateSlice(wide));
}

test "markdown preview: headings marked, markers and fences dropped" {
    const a = std.testing.allocator;
    const md = "# Title\n\n> quoted **bold** text\n\n```\ncode here\n```\n- item `one`\n---\n## Next\n";
    const out = try fromMarkdown(a, md);
    defer a.free(out);
    try std.testing.expectEqualStrings("HTitle\nTquoted bold text\nTitem one\nHNext\n", out);
}

test "text preview: first lines, blank lines skipped" {
    const a = std.testing.allocator;
    const out = try fromText(a, "alpha\n\n  beta  gamma \n");
    defer a.free(out);
    try std.testing.expectEqualStrings("Talpha\nTbeta gamma\n", out);
}

test "cache name: 32 hash digits, a version, the kind's extension; a short hash has none" {
    var b: [64]u8 = undefined;
    const h = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    try std.testing.expectEqualStrings("0123456789abcdef0123456789abcdef-v1.txt", cacheName(&b, h, .text).?);
    try std.testing.expectEqualStrings("0123456789abcdef0123456789abcdef-v1.png", cacheName(&b, h, .image).?);
    try std.testing.expect(cacheName(&b, "abc", .text) == null);
    // The same bytes always give the same file; other bytes give another one.
    const h2 = "ffffffffffffffffffffffffffffffff0123456789abcdef0123456789abcdef";
    try std.testing.expect(!std.mem.eql(u8, cacheName(&b, h, .text).?, cacheName(&b, h2, .text).?));
}
