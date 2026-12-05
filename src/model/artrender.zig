//! Pages the Artifacts viewer builds itself: Markdown as HTML, a source diff between two versions, an image on
//! a page of its own, and the head that carries the Tuxedo colour variables. Pure Zig. The text is always escaped, so a
//! page built here runs and loads nothing.
const std = @import("std");
const diff = @import("diff.zig");

pub fn escape(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        '&' => try out.appendSlice(gpa, "&amp;"),
        '<' => try out.appendSlice(gpa, "&lt;"),
        '>' => try out.appendSlice(gpa, "&gt;"),
        '"' => try out.appendSlice(gpa, "&quot;"),
        else => try out.append(gpa, ch),
    };
}

/// Base page style for the pages built here. `vars` is `:root{--bg:...}` from the window's palette.
pub fn pageStart(out: *std.ArrayList(u8), gpa: std.mem.Allocator, vars: []const u8) !void {
    try out.appendSlice(gpa, "<!doctype html><html><head><meta charset=\"utf-8\">" ++
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:\">" ++
        "<style>");
    try out.appendSlice(gpa, vars);
    try out.appendSlice(gpa,
        \\html,body{margin:0;background:var(--bg);color:var(--text);font:14px/1.6 -apple-system,BlinkMacSystemFont,'Helvetica Neue',sans-serif}
        \\body{padding:24px 32px;max-width:860px;margin:0 auto}
        \\h1,h2,h3,h4{line-height:1.25;margin:1.4em 0 .5em}h1{font-size:1.7em}h2{font-size:1.35em}h3{font-size:1.12em}
        \\a{color:var(--accent)}code{font:12.5px Menlo,monospace;background:var(--surface);padding:1px 5px;border-radius:4px}
        \\pre{background:var(--surface);padding:12px 14px;border-radius:8px;overflow:auto}pre code{background:none;padding:0}
        \\blockquote{margin:1em 0;padding:0 14px;border-left:3px solid var(--border);color:var(--secondary)}
        \\hr{border:0;border-top:1px solid var(--border)}li{margin:.2em 0}
        \\table.diff{border-collapse:collapse;width:100%;font:12px/1.5 Menlo,monospace}table.diff td{padding:0 8px;white-space:pre-wrap;word-break:break-all;vertical-align:top}
        \\td.n{width:1%;color:var(--tertiary);text-align:right;user-select:none}
        \\tr.add td{background:rgba(80,200,140,.14)}tr.rm td{background:rgba(240,90,90,.14)}tr.hunk td{color:var(--tertiary);background:var(--surface)}
        \\.note{color:var(--secondary)}
        \\</style></head><body>
    );
}

pub fn pageEnd(out: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    try out.appendSlice(gpa, "</body></html>");
}

/// Inline Markdown: `code`, **bold**, *italic*, [text](url) (shown as text, never a live link). Everything escaped.
fn inline_(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        if (ch == '`') {
            if (std.mem.indexOfScalarPos(u8, s, i + 1, '`')) |e| {
                try out.appendSlice(gpa, "<code>");
                try escape(out, gpa, s[i + 1 .. e]);
                try out.appendSlice(gpa, "</code>");
                i = e + 1;
                continue;
            }
        } else if (ch == '*' and i + 1 < s.len and s[i + 1] == '*') {
            if (std.mem.indexOfPos(u8, s, i + 2, "**")) |e| {
                try out.appendSlice(gpa, "<strong>");
                try inline_(out, gpa, s[i + 2 .. e]);
                try out.appendSlice(gpa, "</strong>");
                i = e + 2;
                continue;
            }
        } else if (ch == '*' or ch == '_') {
            const prev_word = i > 0 and std.ascii.isAlphanumeric(s[i - 1]);
            if (!prev_word and i + 1 < s.len and s[i + 1] != ' ') {
                if (std.mem.indexOfScalarPos(u8, s, i + 1, ch)) |e| {
                    if (e > i + 1) {
                        try out.appendSlice(gpa, "<em>");
                        try inline_(out, gpa, s[i + 1 .. e]);
                        try out.appendSlice(gpa, "</em>");
                        i = e + 1;
                        continue;
                    }
                }
            }
        } else if (ch == '[') {
            if (std.mem.indexOfScalarPos(u8, s, i + 1, ']')) |e| {
                if (e + 1 < s.len and s[e + 1] == '(') {
                    if (std.mem.indexOfScalarPos(u8, s, e + 2, ')')) |p| {
                        try out.appendSlice(gpa, "<a>");
                        try inline_(out, gpa, s[i + 1 .. e]);
                        try out.appendSlice(gpa, "</a>");
                        i = p + 1;
                        continue;
                    }
                }
            }
        }
        switch (ch) {
            '&' => try out.appendSlice(gpa, "&amp;"),
            '<' => try out.appendSlice(gpa, "&lt;"),
            '>' => try out.appendSlice(gpa, "&gt;"),
            '"' => try out.appendSlice(gpa, "&quot;"),
            else => try out.append(gpa, ch),
        }
        i += 1;
    }
}

const ListKind = enum { none, ul, ol };

fn closeList(out: *std.ArrayList(u8), gpa: std.mem.Allocator, k: *ListKind) !void {
    switch (k.*) {
        .ul => try out.appendSlice(gpa, "</ul>"),
        .ol => try out.appendSlice(gpa, "</ol>"),
        .none => {},
    }
    k.* = .none;
}

fn orderedPrefix(t: []const u8) ?usize {
    var i: usize = 0;
    while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
    if (i == 0 or i + 1 >= t.len or t[i] != '.' or t[i + 1] != ' ') return null;
    return i + 2;
}

/// Markdown as HTML: headings, paragraphs, bullet and numbered lists, fenced code, block quotes, rules and the inline
/// forms above. Raw HTML in the source is shown as text.
/// shortcut: no tables, nested lists or images; upgrade when an artifact needs them.
pub fn markdownToHtml(out: *std.ArrayList(u8), gpa: std.mem.Allocator, md: []const u8) !void {
    var lines = std.mem.splitScalar(u8, md, '\n');
    var list: ListKind = .none;
    var in_code = false;
    var para = false;
    var quote = false;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const t = std.mem.trim(u8, line, " \t");
        if (std.mem.startsWith(u8, t, "```")) {
            if (in_code) {
                try out.appendSlice(gpa, "</code></pre>");
                in_code = false;
            } else {
                if (para) try out.appendSlice(gpa, "</p>");
                para = false;
                try closeList(out, gpa, &list);
                try out.appendSlice(gpa, "<pre><code>");
                in_code = true;
            }
            continue;
        }
        if (in_code) {
            try escape(out, gpa, line);
            try out.append(gpa, '\n');
            continue;
        }
        if (t.len == 0) {
            if (para) try out.appendSlice(gpa, "</p>");
            para = false;
            try closeList(out, gpa, &list);
            if (quote) try out.appendSlice(gpa, "</blockquote>");
            quote = false;
            continue;
        }
        if (t[0] == '#') {
            var n: usize = 0;
            while (n < t.len and t[n] == '#') n += 1;
            if (n <= 6 and n < t.len and t[n] == ' ') {
                if (para) try out.appendSlice(gpa, "</p>");
                para = false;
                try closeList(out, gpa, &list);
                try out.print(gpa, "<h{d}>", .{n});
                try inline_(out, gpa, std.mem.trim(u8, t[n + 1 ..], " #"));
                try out.print(gpa, "</h{d}>", .{n});
                continue;
            }
        }
        if (std.mem.eql(u8, t, "---") or std.mem.eql(u8, t, "***") or std.mem.eql(u8, t, "___")) {
            if (para) try out.appendSlice(gpa, "</p>");
            para = false;
            try closeList(out, gpa, &list);
            try out.appendSlice(gpa, "<hr>");
            continue;
        }
        if (t[0] == '>') {
            if (para) try out.appendSlice(gpa, "</p>");
            para = false;
            if (!quote) try out.appendSlice(gpa, "<blockquote>");
            quote = true;
            try out.appendSlice(gpa, "<p>");
            try inline_(out, gpa, std.mem.trim(u8, t[1..], " "));
            try out.appendSlice(gpa, "</p>");
            continue;
        }
        const bullet = t.len > 2 and (t[0] == '-' or t[0] == '*' or t[0] == '+') and t[1] == ' ';
        const ord = orderedPrefix(t);
        if (bullet or ord != null) {
            if (para) try out.appendSlice(gpa, "</p>");
            para = false;
            const want: ListKind = if (bullet) .ul else .ol;
            if (list != want) {
                try closeList(out, gpa, &list);
                try out.appendSlice(gpa, if (bullet) "<ul>" else "<ol>");
                list = want;
            }
            try out.appendSlice(gpa, "<li>");
            try inline_(out, gpa, if (bullet) t[2..] else t[ord.?..]);
            try out.appendSlice(gpa, "</li>");
            continue;
        }
        try closeList(out, gpa, &list);
        if (!para) try out.appendSlice(gpa, "<p>") else try out.append(gpa, ' ');
        para = true;
        try inline_(out, gpa, t);
    }
    if (in_code) try out.appendSlice(gpa, "</code></pre>");
    if (para) try out.appendSlice(gpa, "</p>");
    try closeList(out, gpa, &list);
    if (quote) try out.appendSlice(gpa, "</blockquote>");
}

/// A source diff of two versions as an HTML table.
pub fn diffToHtml(out: *std.ArrayList(u8), gpa: std.mem.Allocator, old: []const u8, new: []const u8, old_label: []const u8, new_label: []const u8) !void {
    var d = try diff.compare(gpa, old, new);
    defer d.deinit(gpa);
    try out.appendSlice(gpa, "<p class=\"note\">");
    try escape(out, gpa, old_label);
    try out.appendSlice(gpa, " to ");
    try escape(out, gpa, new_label);
    try out.print(gpa, ": +{d} -{d} lines</p>", .{ d.added, d.removed });
    if (d.rows.items.len == 0) {
        try out.appendSlice(gpa, "<p class=\"note\">The two versions are the same.</p>");
        return;
    }
    try out.appendSlice(gpa, "<table class=\"diff\">");
    for (d.rows.items) |r| {
        switch (r.kind) {
            .hunk => try out.print(gpa, "<tr class=\"hunk\"><td class=\"n\"></td><td class=\"n\"></td><td>@@ -{d},{d} +{d},{d} @@</td></tr>", .{ r.old_start, r.old_count, r.new_start, r.new_count }),
            else => {
                const cls: []const u8 = switch (r.kind) {
                    .add => "add",
                    .remove => "rm",
                    else => "ctx",
                };
                try out.print(gpa, "<tr class=\"{s}\"><td class=\"n\">", .{cls});
                if (r.old) |n| try out.print(gpa, "{d}", .{n + 1});
                try out.appendSlice(gpa, "</td><td class=\"n\">");
                if (r.new) |n| try out.print(gpa, "{d}", .{n + 1});
                try out.appendSlice(gpa, "</td><td>");
                try escape(out, gpa, r.text);
                try out.appendSlice(gpa, "</td></tr>");
            },
        }
    }
    try out.appendSlice(gpa, "</table>");
}

/// A page with the file's own text, for a kind that has no renderer (plain text).
pub fn textPage(out: *std.ArrayList(u8), gpa: std.mem.Allocator, text: []const u8) !void {
    try out.appendSlice(gpa, "<pre><code>");
    try escape(out, gpa, text);
    try out.appendSlice(gpa, "</code></pre>");
}

pub fn imageMime(ext: []const u8) []const u8 {
    if (std.ascii.eqlIgnoreCase(ext, "png")) return "image/png";
    if (std.ascii.eqlIgnoreCase(ext, "jpg") or std.ascii.eqlIgnoreCase(ext, "jpeg")) return "image/jpeg";
    if (std.ascii.eqlIgnoreCase(ext, "gif")) return "image/gif";
    if (std.ascii.eqlIgnoreCase(ext, "webp")) return "image/webp";
    if (std.ascii.eqlIgnoreCase(ext, "svg")) return "image/svg+xml";
    return "application/octet-stream";
}

/// An image fitted to the pane, as a data URI (an SVG shown as an image runs no script).
pub fn imagePage(out: *std.ArrayList(u8), gpa: std.mem.Allocator, bytes: []const u8, ext: []const u8) !void {
    const enc = std.base64.standard.Encoder;
    const b64 = try gpa.alloc(u8, enc.calcSize(bytes.len));
    defer gpa.free(b64);
    _ = enc.encode(b64, bytes);
    try out.print(gpa, "<style>body{{max-width:none;padding:24px;display:flex;justify-content:center}}img{{max-width:100%;height:auto;object-fit:contain}}</style><img src=\"data:{s};base64,", .{imageMime(ext)});
    try out.appendSlice(gpa, b64);
    try out.appendSlice(gpa, "\">");
}

/// `snippet` placed inside the page's head (after `<head...>`, else in a new head after `<html...>`, else in front), so
/// a doctype stays first and the page keeps its standards mode.
pub fn injectHead(out: *std.ArrayList(u8), gpa: std.mem.Allocator, html: []const u8, snippet: []const u8) !void {
    if (tagEnd(html, "<head")) |i| {
        try out.appendSlice(gpa, html[0..i]);
        try out.appendSlice(gpa, snippet);
        try out.appendSlice(gpa, html[i..]);
    } else if (tagEnd(html, "<html")) |i| {
        try out.appendSlice(gpa, html[0..i]);
        try out.appendSlice(gpa, "<head>");
        try out.appendSlice(gpa, snippet);
        try out.appendSlice(gpa, "</head>");
        try out.appendSlice(gpa, html[i..]);
    } else {
        try out.appendSlice(gpa, snippet);
        try out.appendSlice(gpa, html);
    }
}

/// The index just after the `>` of the first tag that starts with `open` (case-insensitive, whole tag name).
fn tagEnd(html: []const u8, open: []const u8) ?usize {
    var i: usize = 0;
    while (i + open.len < html.len) : (i += 1) {
        if (html[i] != '<' or !std.ascii.eqlIgnoreCase(html[i..][0..open.len], open)) continue;
        const nx = html[i + open.len];
        if (nx != '>' and nx != ' ' and nx != '\t' and nx != '\n' and nx != '\r' and nx != '/') continue;
        const gt = std.mem.indexOfScalarPos(u8, html, i, '>') orelse return null;
        return gt + 1;
    }
    return null;
}

test "head injection keeps the doctype first" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try injectHead(&out, gpa, "<!DOCTYPE html><HTML><head lang=x><title>t</title></head>", "<style>x</style>");
    try std.testing.expectEqualStrings("<!DOCTYPE html><HTML><head lang=x><style>x</style><title>t</title></head>", out.items);
    out.clearRetainingCapacity();
    try injectHead(&out, gpa, "<html><body>b</body></html>", "<s/>");
    try std.testing.expectEqualStrings("<html><head><s/></head><body>b</body></html>", out.items);
    out.clearRetainingCapacity();
    try injectHead(&out, gpa, "<p>x</p>", "<s/>");
    try std.testing.expectEqualStrings("<s/><p>x</p>", out.items);
}

test "markdown: headings, lists, code, escaping, no live links or raw html" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try markdownToHtml(&out, gpa, "# Title\n\nSome **bold** and `a<b` text [link](http://x.y)\n\n- one\n- two\n\n1. first\n\n```\n<script>x</script>\n```\n<img src=x onerror=y>\n");
    const h = out.items;
    try std.testing.expect(std.mem.indexOf(u8, h, "<h1>Title</h1>") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "<strong>bold</strong>") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "<code>a&lt;b</code>") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "<a>link</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "href") == null);
    try std.testing.expect(std.mem.indexOf(u8, h, "<ul><li>one</li><li>two</li></ul>") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "<ol><li>first</li></ol>") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "&lt;script&gt;x&lt;/script&gt;") != null);
    try std.testing.expect(std.mem.indexOf(u8, h, "<img") == null);
}

test "diff page marks added and removed lines and escapes them" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try diffToHtml(&out, gpa, "a\n<b>\nc\n", "a\n<x>\nc\n", "v1", "v2");
    try std.testing.expect(std.mem.indexOf(u8, out.items, "class=\"rm\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "class=\"add\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "&lt;x&gt;") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "<x>") == null);
}
