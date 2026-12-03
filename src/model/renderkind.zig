//! Which renderer shows a file (Kore `Renderers.all`): by extension, before any bytes are read. A file with a
//! renderer also has its source (the editor), and the path row toggles between them. Pure Zig.
const std = @import("std");

pub const Kind = enum {
    markdown,
    delimited,
    json,
    notebook,
    mermaid,
    html,
    svg,
    quicklook,

    pub fn label(self: Kind) []const u8 {
        return switch (self) {
            .markdown => "Markdown",
            .delimited => "Table",
            .json => "JSON",
            .notebook => "Notebook",
            .mermaid => "Diagram",
            .html => "Web page",
            .svg => "Vector image",
            .quicklook => "Quick Look",
        };
    }

    /// The largest file the renderer takes on before the file stays in the too-large state (Kore `Limit`:
    /// `csvBytes`, `jsonBytes` for JSON and notebooks, `renderBytes` for the rest).
    pub fn byteLimit(self: Kind) u64 {
        return switch (self) {
            .delimited => 50 * 1024 * 1024,
            .json, .notebook => 20 * 1024 * 1024,
            else => 5 * 1024 * 1024,
        };
    }

    /// Quick Look shows files the editor cannot read, so it has no source.
    pub fn hasSource(self: Kind) bool {
        return self != .quicklook;
    }
};

fn inList(list: []const u8, word: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, word)) return true;
    return false;
}

/// The size an SVG says it has, in points: its `width` and `height`, else its `viewBox` (Kore `SVGFile.size`). Null when it
/// says neither.
pub fn svgSize(head: []const u8) ?struct { w: f64, h: f64 } {
    const tag_start = std.mem.indexOf(u8, head, "<svg") orelse return null;
    const tag_end = std.mem.indexOfScalarPos(u8, head, tag_start, '>') orelse head.len;
    const tag = head[tag_start..tag_end];
    const w = attrNumber(tag, "width");
    const h = attrNumber(tag, "height");
    if (w != null and h != null and w.? > 0 and h.? > 0) return .{ .w = w.?, .h = h.? };
    const vb = attrText(tag, "viewBox") orelse return null;
    var it = std.mem.tokenizeAny(u8, vb, " ,");
    var v: [4]f64 = undefined;
    var n: usize = 0;
    while (it.next()) |tok| : (n += 1) {
        if (n == 4) break;
        v[n] = std.fmt.parseFloat(f64, tok) catch return null;
    }
    if (n < 4 or v[2] <= 0 or v[3] <= 0) return null;
    return .{ .w = v[2], .h = v[3] };
}

fn attrText(tag: []const u8, name: []const u8) ?[]const u8 {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, tag, from, name)) |i| {
        from = i + name.len;
        if (i == 0 or !(tag[i - 1] == ' ' or tag[i - 1] == '\n' or tag[i - 1] == '\t')) continue;
        var j = i + name.len;
        while (j < tag.len and tag[j] == ' ') j += 1;
        if (j >= tag.len or tag[j] != '=') continue;
        j += 1;
        while (j < tag.len and tag[j] == ' ') j += 1;
        if (j >= tag.len or (tag[j] != '"' and tag[j] != '\'')) continue;
        const q = tag[j];
        const end = std.mem.indexOfScalarPos(u8, tag, j + 1, q) orelse return null;
        return tag[j + 1 .. end];
    }
    return null;
}

/// A length in user units: digits with an optional unit; a percentage is none.
fn attrNumber(tag: []const u8, name: []const u8) ?f64 {
    const t = attrText(tag, name) orelse return null;
    if (std.mem.indexOfScalar(u8, t, '%') != null) return null;
    var end: usize = 0;
    while (end < t.len and (std.ascii.isDigit(t[end]) or t[end] == '.' or t[end] == '-')) end += 1;
    return std.fmt.parseFloat(f64, t[0..end]) catch null;
}

/// 0:42, 3:07, 1:02:09 (Kore `MediaFileView.clock`): a media file's length.
pub fn clock(buf: []u8, seconds: f64) []const u8 {
    const total: u64 = @intFromFloat(@max(0, @round(seconds)));
    const h = total / 3600;
    const m = total / 60 % 60;
    const s = total % 60;
    if (h > 0) return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ h, m, s }) catch "";
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ m, s }) catch "";
}

/// Kore's order: Markdown, tables, JSON, notebooks, diagrams, web pages, then Quick Look's Office and iWork list.
pub fn of(name: []const u8) ?Kind {
    const ext = std.fs.path.extension(name);
    // `.babelrc` has no extension in the path sense; Kore opens it as JSON.
    if (std.mem.eql(u8, std.fs.path.basename(name), ".babelrc")) return .json;
    if (ext.len < 2 or ext.len > 12) return null;
    var buf: [12]u8 = undefined;
    const e = std.ascii.lowerString(&buf, ext[1..]);
    if (inList("md markdown mdx", e)) return .markdown;
    if (inList("csv tsv", e)) return .delimited;
    if (inList("json jsonl ndjson geojson webmanifest", e)) return .json;
    if (inList("ipynb", e)) return .notebook;
    if (inList("mmd mermaid", e)) return .mermaid;
    if (inList("html htm xhtml", e)) return .html;
    if (inList("svg", e)) return .svg;
    if (inList("xlsx xls docx doc pptx ppt numbers pages key rtf", e)) return .quicklook;
    return null;
}

/// A JSON Lines file: a value a line (Kore opens `jsonl` and `ndjson` that way).
pub fn jsonLines(name: []const u8) bool {
    const ext = std.fs.path.extension(name);
    return std.ascii.eqlIgnoreCase(ext, ".jsonl") or std.ascii.eqlIgnoreCase(ext, ".ndjson");
}

test "extensions pick their renderer" {
    try std.testing.expectEqual(Kind.json, of("events.ndjson").?);
    try std.testing.expectEqual(Kind.json, of("site.webmanifest").?);
    try std.testing.expectEqual(Kind.json, of("/a/.babelrc").?);
    try std.testing.expect(jsonLines("x.JSONL") and jsonLines("y.ndjson") and !jsonLines("z.json"));
    try std.testing.expectEqual(Kind.markdown, of("README.md").?);
    try std.testing.expectEqual(Kind.delimited, of("data.TSV").?);
    try std.testing.expectEqual(Kind.json, of("a.json").?);
    try std.testing.expectEqual(Kind.notebook, of("x.ipynb").?);
    try std.testing.expectEqual(Kind.mermaid, of("flow.mmd").?);
    try std.testing.expectEqual(Kind.html, of("index.html").?);
    try std.testing.expectEqual(Kind.svg, of("logo.SVG").?);
    try std.testing.expectEqual(Kind.quicklook, of("sheet.xlsx").?);
    try std.testing.expect(of("main.zig") == null);
    try std.testing.expect(of("noext") == null);
    try std.testing.expect(!Kind.quicklook.hasSource());
}

test "a renderer's byte limit follows Kore: CSV 50 MB, JSON and notebook 20 MB, the rest 5 MB" {
    const mb: u64 = 1024 * 1024;
    try std.testing.expectEqual(50 * mb, Kind.delimited.byteLimit());
    try std.testing.expectEqual(20 * mb, Kind.json.byteLimit());
    try std.testing.expectEqual(20 * mb, Kind.notebook.byteLimit());
    try std.testing.expectEqual(5 * mb, Kind.markdown.byteLimit());
}

test "an svg says its size by width and height or by its view box" {
    const a = svgSize("<?xml version=\"1.0\"?>\n<svg xmlns=\"x\" width=\"120px\" height='80'>").?;
    try std.testing.expectEqual(@as(f64, 120), a.w);
    try std.testing.expectEqual(@as(f64, 80), a.h);
    const b = svgSize("<svg viewBox=\"0 0 24,16\" width=\"100%\">").?;
    try std.testing.expectEqual(@as(f64, 24), b.w);
    try std.testing.expectEqual(@as(f64, 16), b.h);
    try std.testing.expect(svgSize("<svg>") == null);
    try std.testing.expect(svgSize("not svg") == null);
}

test "a length reads as m:ss or h:mm:ss" {
    var b: [16]u8 = undefined;
    try std.testing.expectEqualStrings("0:42", clock(&b, 42));
    try std.testing.expectEqualStrings("3:07", clock(&b, 187.2));
    try std.testing.expectEqualStrings("1:02:09", clock(&b, 3729));
}
