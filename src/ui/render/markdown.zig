//! Markdown, rendered: the runs of `model/mdrender.zig` as an attributed string in a
//! read-only text view. Headings by size, code on a faint fill, quotes indented and dim at each depth, lists with
//! their marks, a rule as a line, tables in the code font. A picture alone on a line is drawn from the file's folder,
//! fitted to the column and never scaled up (remote ones show their alt text); a mermaid fence is drawn by mermaid.js
//! in a web view laid over its place in the text and as tall as the diagram says; a link to another file opens it in a
//! preview tab, a web or mail link goes to the system, a bare `#anchor` does nothing.
//! A selection across a picture or diagram copies it as Markdown (`![alt](src)`, a mermaid fence) as the reference design does; a
//! picture's alt text is its tooltip; a diagram's web view is made when its place scrolls near, and only the last few
//! (`keep_views`) are kept, the others made again when they come back.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const mdrender = @import("../../model/mdrender.zig");
const fsutil = @import("../../agent/fsutil.zig");
const web = @import("web.zig");
const fv_mod = @import("../fileview.zig");
const files = @import("../files.zig");
const c = @import("common.zig");
const draw = @import("../draw.zig");
const tableintern = @import("../../model/tableintern.zig");
const codewell = @import("../../model/codewell.zig");
const mdmetrics = @import("../../model/mdmetrics.zig");
const mdlayout = @import("../../model/mdlayout.zig");
const overlay = @import("../overlay.zig");
const theme = @import("../theme.zig");

const gpa = std.heap.c_allocator;
const body_size = look.markdown.body;
const rule_line = "────────────────────────────────────────";
/// Diagram web views kept at once; the ones furthest back in use are let go.
const keep_views = 4;
/// Attributes on a picture's or diagram's character: what Copy puts in its place, and the alt text for the tooltip.
const copy_key = "MTMdCopy";
const alt_key = "MTMdAlt";

/// A diagram's place in the text: the character holding its cell, how tall the cell is, its web view once made.
const Diagram = struct {
    page: *Page,
    at: usize,
    source: []const u8,
    height: f64,
    view: ?objc.Object = null,
    block: web.BlockCtx = undefined,
    /// When it was last near the visible part (`Page.tick`), for letting the oldest views go.
    used: u64 = 0,
};

/// What a Markdown view (or a notebook's) keeps beyond its text: where pictures and links resolve, the diagrams over
/// it, and the objects that watch it.
pub const Page = struct {
    base: []u8,
    folder: []u8,
    /// Extra left indent of everything (a notebook's gutter).
    indent: f64 = 0,
    tv: objc.Object = undefined,
    scroll: objc.Object = undefined,
    diagrams: std.ArrayList(*Diagram) = .empty,
    observer: objc.Object = undefined,
    links: objc.Object = undefined,
    fv: ?*fv_mod.FileView = null,
    tick: u64 = 0,
};

var image_cell_class: ?objc.Class = null;
var diagram_cell_class: ?objc.Class = null;
var observer_class: ?objc.Class = null;
var links_class: ?objc.Class = null;
var textview_class: ?objc.Class = null;

pub fn newPage(base: []const u8, folder: []const u8) ?*Page {
    const p = gpa.create(Page) catch return null;
    const b = gpa.dupe(u8, base) catch {
        gpa.destroy(p);
        return null;
    };
    const f = gpa.dupe(u8, folder) catch {
        gpa.free(b);
        gpa.destroy(p);
        return null;
    };
    p.* = .{ .base = b, .folder = f };
    return p;
}

pub fn attach(ctx: ?*anyopaque, fv: *fv_mod.FileView) void {
    const p: *Page = @ptrCast(@alignCast(ctx orelse return));
    p.fv = fv;
}

// Styles

/// `after` is the gap under the block, to the next one (`mdmetrics.gapAfter`).
fn runStyle(page: *const Page, r: mdrender.Run, after: f64) c.Style {
    const p = c.pal();
    const size = mdmetrics.size(r.block);
    const indent = @as(f64, @floatFromInt(r.indent)) * 18;
    const quote = mdlayout.quoteContentLeft(r.quote);
    // A code block is set at the code size already; code inside a heading or a paragraph is a point smaller than the text.
    const block_mono = r.block == .code;
    var s = c.Style{
        .font = if (block_mono) c.monoFont(c.z(size), r.bold) else if (r.code) c.monoFont(c.z(size - 1), r.bold) else c.sysFont(c.z(size), r.bold, r.italic),
        .color = p.text,
        .link = r.link,
        .strike = r.strike,
        .quote = r.quote,
        .quote_base = page.indent,
    };
    if (r.quote > 0) s.tail = -c.z(mdlayout.quoteContentRight(r.quote));
    if (r.code and r.block != .code) {
        s.bg = p.surface;
        s.bg_alpha = 1;
    }
    s.after = after;
    switch (r.block) {
        .code => {}, // the well behind a code block is drawn by the view (`drawWells`)
        .bullet, .ordered => {
            s.first_indent = c.z(8 + indent);
            s.head_indent = c.z(24 + indent);
            s.line_spacing = look.markdown.line_spacing;
        },
        .para => s.line_spacing = look.markdown.line_spacing,
        else => {},
    }
    s.first_indent += c.z(quote) + page.indent;
    s.head_indent += c.z(quote) + page.indent;
    if (r.link != null) s.color = p.accent;
    return s;
}

/// The first run of the block that run `i` belongs to.
fn blockStart(runs: []const mdrender.Run, i: usize) usize {
    var j = i;
    while (j > 0 and !runs[j - 1].end) j -= 1;
    return j;
}

/// The run after the block of run `i`, if any.
fn nextBlock(runs: []const mdrender.Run, i: usize) ?mdrender.Run {
    var j = i;
    while (j < runs.len and !runs[j].end) : (j += 1) {}
    return if (j + 1 < runs.len) runs[j + 1] else null;
}

/// The room a quote's box needs above and below the block of run `i`: 4 for each box that opens or closes there.
fn quoteBefore(runs: []const mdrender.Run, i: usize) f64 {
    const st = blockStart(runs, i);
    const prev: u8 = if (st == 0) 0 else runs[st - 1].quote;
    return if (runs[i].quote > prev) c.z(look.markdown.quote_pad_v) * @as(f64, @floatFromInt(runs[i].quote - prev)) else 0;
}

fn quoteAfter(runs: []const mdrender.Run, i: usize) f64 {
    const next: u8 = if (nextBlock(runs, i)) |n| n.quote else 0;
    return if (runs[i].quote > next) c.z(look.markdown.quote_pad_v) * @as(f64, @floatFromInt(runs[i].quote - next)) else 0;
}

/// A table drawn by the view: where its text starts from the container's left edge and its column widths (points
/// before zoom). The id is the index plus one.
///
/// An attributed string keeps its table id until it is drawn, so entries are never freed (views that are still open
/// would lose theirs). A table already in the list (same left edge and widths) is reused instead: drawing the same page
/// again adds nothing, so the list only grows with different table shapes.
const Table = tableintern.Table;
var tables: std.ArrayList(Table) = .empty;

fn textWidth(font: objc.Object, text: []const u8) f64 {
    const attrs = u.cls("NSDictionary").msgSend(objc.Object, "dictionaryWithObject:forKey:", .{ font.value, u.str("NSFont").value });
    return u.strn(text).msgSend(u.Size, "sizeWithAttributes:", .{attrs.value}).w / c.z(1);
}

/// The widths of the columns of the table in runs `from..to`: the widest cell of each (header bold) and its padding.
fn tableWidths(runs: []const mdrender.Run, from: usize, to: usize) ?[]f64 {
    var cols: usize = 1;
    for (runs[from..to]) |r| cols = @max(cols, std.mem.count(u8, r.text, "\t") + 1);
    const w = gpa.alloc(f64, cols) catch return null;
    @memset(w, 0);
    for (runs[from..to]) |r| {
        const font = c.sysFont(c.z(body_size), r.bold, false);
        var it = std.mem.splitScalar(u8, r.text, '\t');
        var k: usize = 0;
        while (it.next()) |cell| : (k += 1) w[k] = @max(w[k], textWidth(font, cell));
    }
    for (w) |*x| x.* = mdlayout.columnWidth(x.*);
    return w;
}

/// The runs of a document appended to `ms`.
pub fn appendDoc(page: *Page, ms: objc.Object, doc: mdrender.Doc) void {
    const p = c.pal();
    var table_id: i64 = 0;
    for (doc.runs, 0..) |r, i| {
        const after = mdmetrics.gapAfter(doc.runs, i);
        const q_before = quoteBefore(doc.runs, i);
        const q_after = quoteAfter(doc.runs, i);
        switch (r.block) {
            .rule => {
                const left = page.indent + c.z(mdlayout.quoteContentLeft(r.quote));
                const rs = c.Style{ .font = c.sysFont(c.z(body_size), false, false), .color = p.tertiary, .after = after + q_after, .before = q_before, .first_indent = left, .head_indent = left, .tail = -c.z(mdlayout.quoteContentRight(r.quote)), .quote = r.quote, .quote_base = page.indent };
                c.append(ms, rule_line, rs);
                c.append(ms, "\n", rs);
            },
            .image => appendPicture(page, ms, r.link orelse "", r.text, after),
            .diagram => appendDiagram(page, ms, r.text, after),
            .code => {
                // Under the well: the Copy row, then the gap to the next block (at least `block_gap`).
                var base = runStyle(page, r, 0);
                base.well_copy = true;
                base.before = q_before;
                appendWell(ms, r.text, base, c.z(look.markdown.copy_row) + @max(after, look.markdown.block_gap) - look.code_block.gap + q_after);
            },
            .table => {
                const first = i == 0 or doc.runs[i - 1].block != .table;
                const last = i + 1 >= doc.runs.len or doc.runs[i + 1].block != .table;
                if (first) {
                    var to = i;
                    while (to < doc.runs.len and doc.runs[to].block == .table) to += 1;
                    table_id = 0;
                    if (tableWidths(doc.runs, i, to)) |w| {
                        const t = Table{ .left = page.indent + c.z(mdlayout.quoteContentLeft(r.quote)), .widths = w };
                        table_id = tableintern.intern(&tables, gpa, t) catch blk: {
                            gpa.free(w);
                            break :blk 0;
                        };
                    }
                }
                if (table_id == 0) { // no room to measure: the row shows as plain text
                    var plain = runStyle(page, r, after + q_after);
                    plain.before = q_before;
                    c.append(ms, r.text, plain);
                    c.append(ms, "\n", plain);
                    continue;
                }
                var s = runStyle(page, r, 0);
                const t = tables.items[@intCast(table_id - 1)];
                s.tab_center = r.bold and first;
                s.table_id = table_id;
                s.before = c.z(mdlayout.rowBefore(first)) + if (first) q_before else 0;
                s.after = c.z(mdlayout.rowAfter()) + if (last) after + q_after else 0;
                var stops: [32]f64 = undefined;
                const n = @min(t.widths.len, stops.len);
                for (0..n) |k| stops[k] = t.left + c.z(mdlayout.tabStop(t.widths, k, s.tab_center));
                s.tab_stops = stops[0..n];
                c.append(ms, "\t", s);
                if (r.text.len > 0) c.append(ms, r.text, s);
                c.append(ms, "\n", s);
            },
            else => {
                var s = runStyle(page, r, after + q_after);
                s.before = q_before;
                if (r.text.len > 0) c.append(ms, r.text, s);
                if (r.end) c.append(ms, "\n", s);
            },
        }
    }
}

// Code wells

var next_well: i64 = 1;

pub fn nextWellId() i64 {
    next_well += 1;
    return next_well - 1;
}

/// One code block's lines as paragraphs of one well: indented by `Inset.codeBlock` on both sides, 8 more above the
/// first and below the last, which with the inset puts `Layout.Markdown.blockGap` between the well and what follows.
/// `gap` is extra room under the well (a notebook's output gap). The well starts where the block's left indent is.
///
/// shortcut: a long line wraps inside the well where the reference design scrolls it sideways (`SidewaysWhenWide`). One NSTextView
/// cannot hold a scroll view per block; upgrade by drawing each well as an attachment cell with its own scroll view.
pub fn appendWell(ms: objc.Object, text: []const u8, base: c.Style, gap: f64) void {
    const id = nextWellId();
    var it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (it.next()) |line| {
        const last = it.peek() == null;
        c.append(ms, line, wellStyle(base, id, first, last, gap));
        c.append(ms, "\n", wellStyle(base, id, first, last, gap));
        first = false;
    }
}

/// The style of one line of a well (`wellStyle(base, id, true, ...)` is its first line, `last` its last).
pub fn wellStyle(base: c.Style, id: i64, first: bool, last: bool, gap: f64) c.Style {
    var s = base;
    const inset = c.z(look.code_block.inset);
    const left = base.first_indent;
    s.well = left;
    s.well_id = id;
    s.bg = null;
    s.first_indent = left + inset;
    s.head_indent = left + inset;
    s.tail = base.tail - inset;
    s.before = if (first) inset + base.before else 0;
    s.after = if (last) inset + c.z(look.code_block.gap) + gap else 0;
    return s;
}

/// One code block's well in the text view's coordinates, the run of characters it covers, and whether it has Copy.
const Well = struct { box: codewell.Rect, run: u.Range, copy: bool };

/// The well whose run `run` is: from the first line's used rect to the last one's. TextKit 1 reports a line's used rect
/// without its paragraph spacing (the fragment rect holds the spacing before and after, the used rect only the line),
/// so the top is the first line's top less the inset, and the gap to the previous block is its own spacing (N29).
fn wellOf(tv: objc.Object, run: u.Range, left: f64, copy: bool) ?Well {
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const cw = tc.getProperty(u.Size, "containerSize").w;
    const pad = tc.getProperty(f64, "lineFragmentPadding");
    const g = lm.msgSend(u.Range, "glyphRangeForCharacterRange:actualCharacterRange:", .{ run, @as(?*anyopaque, null) });
    if (g.length == 0) return null;
    const top = lm.msgSend(u.Rect, "lineFragmentUsedRectForGlyphAtIndex:effectiveRange:", .{ g.location, @as(?*anyopaque, null) });
    const bot = lm.msgSend(u.Rect, "lineFragmentUsedRectForGlyphAtIndex:effectiveRange:", .{ g.location + g.length - 1, @as(?*anyopaque, null) });
    return .{ .box = codewell.box(origin.x, origin.y, cw, pad, left, top.y, bot.y + bot.h, c.z(look.code_block.inset)), .run = run, .copy = copy };
}

/// The well that holds character `at`, if it is in one.
fn wellAt(tv: objc.Object, at: u64) ?Well {
    const storage = tv.getProperty(objc.Object, "textStorage");
    const total: u64 = @intCast(storage.getProperty(i64, "length"));
    if (at >= total) return null;
    var run: u.Range = undefined;
    const id = storage.msgSend(u.Id, "attribute:atIndex:longestEffectiveRange:inRange:", .{ u.str(c.well_key).value, at, &run, u.Range{ .location = 0, .length = total } });
    if (id == null) return null;
    const left = u.obj(storage.msgSend(u.Id, "attribute:atIndex:effectiveRange:", .{ u.str(c.well_left_key).value, run.location, @as(?*anyopaque, null) })).getProperty(f64, "doubleValue");
    const copy = storage.msgSend(u.Id, "attribute:atIndex:effectiveRange:", .{ u.str(c.well_copy_key).value, run.location, @as(?*anyopaque, null) }) != null;
    return wellOf(tv, run, left, copy);
}

/// The number stored under `key` at `at` and the run of characters that share it; null when there is none.
fn numberAt(storage: objc.Object, key: []const u8, at: u64, total: u64, run: *u.Range) ?objc.Object {
    const id = storage.msgSend(u.Id, "attribute:atIndex:longestEffectiveRange:inRange:", .{ u.strn(key).value, at, run, u.Range{ .location = 0, .length = total } });
    return if (id == null) null else u.obj(id);
}

/// The top of the first line and the bottom of the last in the characters `from..to`, as the layout manager reports them.
fn lineSpan(lm: objc.Object, from: u64, to: u64) ?struct { top: f64, bottom: f64 } {
    const g = lm.msgSend(u.Range, "glyphRangeForCharacterRange:actualCharacterRange:", .{ u.Range{ .location = from, .length = to - from }, @as(?*anyopaque, null) });
    if (g.length == 0) return null;
    const top = lm.msgSend(u.Rect, "lineFragmentUsedRectForGlyphAtIndex:effectiveRange:", .{ g.location, @as(?*anyopaque, null) });
    const bot = lm.msgSend(u.Rect, "lineFragmentUsedRectForGlyphAtIndex:effectiveRange:", .{ g.location + g.length - 1, @as(?*anyopaque, null) });
    return .{ .top = top.y, .bottom = bot.y + bot.h };
}

const QuoteOpen = struct { start: u64 = 0, first: u8 = 0 };

/// The box of quote level `d` over the characters `from..to` (the reference design `.background(Theme.quoteFill, in: RoundedRectangle(
/// Radius.chip))`), which is `first` and `last` deep at its first and last line.
fn drawQuoteBox(tv: objc.Object, d: u8, from: u64, to: u64, first: u8, last: u8, vis: u.Range) void {
    if (to <= vis.location or from >= vis.location + vis.length) return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const storage = tv.getProperty(objc.Object, "textStorage");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const cw = tc.getProperty(u.Size, "containerSize").w;
    const pad = tc.getProperty(f64, "lineFragmentPadding");
    const span = lineSpan(lm, from, to) orelse return;
    const base_id = storage.msgSend(u.Id, "attribute:atIndex:effectiveRange:", .{ u.str(c.quote_left_key).value, from, @as(?*anyopaque, null) });
    const base = if (base_id == null) 0 else u.obj(base_id).getProperty(f64, "doubleValue");
    const x = origin.x + pad + base + c.z(mdlayout.quoteBoxLeft(d));
    const right = origin.x + cw - pad - c.z(mdlayout.quoteBoxRight(d));
    const y = origin.y + span.top - c.z(mdlayout.quoteEdge(d, first));
    const bottom = origin.y + span.bottom + c.z(mdlayout.quoteEdge(d, last));
    draw.fillRound(.{ .x = x, .y = y, .w = @max(0, right - x), .h = bottom - y }, c.z(look.radius.chip), c.pal().surface, 1);
}

/// The boxes behind block quotes: one per level, from the first line to the last, nested boxes inside the outer ones.
fn drawQuotes(tv: objc.Object, vis: u.Range) void {
    const storage = tv.getProperty(objc.Object, "textStorage");
    const total: u64 = @intCast(storage.getProperty(i64, "length"));
    var open: [8]QuoteOpen = @splat(.{});
    var prev: u8 = 0;
    var at: u64 = 0;
    while (at < total) {
        var run: u.Range = undefined;
        const depth: u8 = if (numberAt(storage, c.quote_key, at, total, &run)) |n| @intCast(@min(8, n.getProperty(i64, "integerValue"))) else 0;
        if (depth != prev) {
            var d = prev;
            while (d > depth) : (d -= 1) drawQuoteBox(tv, d, open[d - 1].start, at, open[d - 1].first, prev, vis);
            d = prev + 1;
            while (d <= depth) : (d += 1) open[d - 1] = .{ .start = at, .first = depth };
            prev = depth;
        }
        at = @max(run.location + run.length, at + 1);
    }
    var d = prev;
    while (d > 0) : (d -= 1) drawQuoteBox(tv, d, open[d - 1].start, total, open[d - 1].first, prev, vis);
}

/// The grid of each visible table: the rule colour behind, a background rectangle in every cell (the reference design
/// `MarkdownTableView`: cells on a rule-coloured ground with 1 pt between them).
fn drawTables(tv: objc.Object, vis: u.Range) void {
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const storage = tv.getProperty(objc.Object, "textStorage");
    const string = storage.getProperty(objc.Object, "string");
    const total: u64 = @intCast(storage.getProperty(i64, "length"));
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const pad = tc.getProperty(f64, "lineFragmentPadding");
    const p = c.pal();
    const zf = c.z(1);
    var at = vis.location;
    while (at < vis.location + vis.length and at < total) {
        var run: u.Range = undefined;
        const n = numberAt(storage, c.table_key, at, total, &run);
        const next = @max(run.location + run.length, at + 1);
        defer at = next;
        const id = if (n) |v| v.getProperty(i64, "longLongValue") else continue;
        if (id < 1 or id > tables.items.len) continue;
        const t = tables.items[@intCast(id - 1)];
        var bands: std.ArrayList(mdlayout.Band) = .empty;
        defer bands.deinit(gpa);
        var at_p = run.location;
        while (at_p < run.location + run.length) {
            const pr = string.msgSend(u.Range, "paragraphRangeForRange:", .{u.Range{ .location = at_p, .length = 0 }});
            if (pr.length == 0) break;
            if (lineSpan(lm, pr.location, pr.location + pr.length)) |sp| bands.append(gpa, mdlayout.rowBand(sp.top, sp.bottom, zf)) catch break;
            at_p = pr.location + pr.length;
        }
        if (bands.items.len == 0) continue;
        const gx = origin.x + pad + t.left;
        const rule = c.z(look.markdown.table_rule);
        const gy = origin.y + bands.items[0].top - rule;
        const last = bands.items[bands.items.len - 1];
        draw.fillRect(.{ .x = gx, .y = gy, .w = c.z(mdlayout.tableWidth(t.widths)), .h = origin.y + last.top + last.h + rule - gy }, p.text, look.alpha.timeline_line);
        for (bands.items) |b| for (t.widths, 0..) |w, k| {
            draw.fillRect(.{ .x = gx + c.z(mdlayout.columnX(t.widths, k)), .y = origin.y + b.top, .w = c.z(w), .h = b.h }, p.background, 1);
        };
    }
}

/// The wells behind the visible code blocks: one rounded rectangle from the first line to the last, the width of the
/// column from the block's left indent, and Copy under the one the pointer is on.
fn drawWells(tv: objc.Object, dirty: u.Rect) void {
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const storage = tv.getProperty(objc.Object, "textStorage");
    const total: u64 = @intCast(storage.getProperty(i64, "length"));
    if (total == 0) return;
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const win = u.Rect{ .x = dirty.x - origin.x, .y = dirty.y - origin.y, .w = dirty.w, .h = dirty.h };
    const gr = lm.msgSend(u.Range, "glyphRangeForBoundingRect:inTextContainer:", .{ win, tc.value });
    const vis = lm.msgSend(u.Range, "characterRangeForGlyphRange:actualGlyphRange:", .{ gr, @as(?*anyopaque, null) });
    const p = c.pal();
    drawQuotes(tv, vis);
    drawTables(tv, vis);
    var at: u64 = vis.location;
    const end = vis.location + vis.length;
    while (at < end) {
        const w = wellAt(tv, at) orelse {
            at += 1;
            continue;
        };
        defer at = @max(w.run.location + w.run.length, at + 1);
        const b = w.box;
        draw.fillRound(.{ .x = b.x, .y = b.y, .w = b.w, .h = b.h }, c.z(look.radius.chip), p.surface, 1);
        if (w.copy and hover.tv == tv.value and hover.at == w.run.location) drawCopy(b, p);
    }
}

// Copy under a code block.

/// Which text view and which well the pointer is on, whether it is on the button, and whether Copy was just pressed.
var hover: struct { tv: u.Id = null, at: u64 = 0, over_button: bool = false, copied: bool = false } = .{};

var copied_gen: u64 = 0;
const CopiedReset = struct { tv: u.Id, gen: u64 };

/// the reference design resets the check mark after `Motion.copied` (1.2 s); a later Copy keeps it for its own 1.2 s.
fn copiedReset(ctx: ?*anyopaque) callconv(.c) void {
    const r: *CopiedReset = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(r);
    // Leaving the block already cleared `hover`; only the same view and the latest Copy reset it.
    if (r.gen != copied_gen or hover.tv != r.tv or !hover.copied) return;
    hover.copied = false;
    u.obj(r.tv).msgSend(void, "setNeedsDisplay:", .{true});
}

fn copyRect(b: codewell.Rect) u.Rect {
    const s = c.z(look.markdown.copy_button);
    return .{ .x = b.x + b.w - s, .y = b.y + b.h, .w = s, .h = s };
}

fn drawCopy(b: codewell.Rect, p: theme.Palette) void {
    const r = copyRect(b);
    if (hover.over_button) draw.fillRound(r, c.z(look.radius.control), p.surface_hover, 1);
    draw.symbolAt(if (hover.copied) "checkmark" else "doc.on.doc", r.x + r.w / 2, r.y + r.h / 2, c.z(look.font.label), look.weight.regular, p.secondary, 1);
}

fn pointInView(tv: u.Id, ev: u.Id) u.Point {
    const win_pt = u.obj(ev).getProperty(u.Point, "locationInWindow");
    return u.obj(tv).msgSend(u.Point, "convertPoint:fromView:", .{ win_pt, @as(?*anyopaque, null) });
}

/// The well with Copy whose block, or the Copy row under it, holds `pt`.
fn copyWellAt(tv: objc.Object, pt: u.Point) ?Well {
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const gi = lm.msgSend(u64, "glyphIndexForPoint:inTextContainer:", .{ u.Point{ .x = pt.x - origin.x, .y = pt.y - origin.y }, tc.value });
    const ci = lm.msgSend(u64, "characterIndexForGlyphAtIndex:", .{gi});
    // The row under a well has no text: the nearest glyph is the block's last line or the next block's first.
    var k: u64 = 0;
    while (k < 2) : (k += 1) {
        if (k == 1 and ci == 0) break;
        const w = wellAt(tv, ci - k) orelse continue;
        if (!w.copy) continue;
        const b = w.box;
        if (pt.x >= b.x and pt.x < b.x + b.w and pt.y >= b.y and pt.y < b.y + b.h + c.z(look.markdown.copy_row)) return w;
    }
    return null;
}

fn mouseMoved(self: u.Id, sel: u.Sel, ev: u.Id) callconv(.c) void {
    const tv = u.obj(self);
    const pt = pointInView(self, ev);
    const was = hover;
    if (copyWellAt(tv, pt)) |w| {
        const r = copyRect(w.box);
        hover = .{ .tv = self, .at = w.run.location, .over_button = pt.x >= r.x and pt.x < r.x + r.w and pt.y >= r.y and pt.y < r.y + r.h, .copied = hover.copied and hover.tv == self and hover.at == w.run.location };
    } else hover = .{};
    if (was.tv != hover.tv or was.at != hover.at or was.over_button != hover.over_button) tv.msgSend(void, "setNeedsDisplay:", .{true});
    callSuper(self, sel, ev);
}

fn mouseExited(self: u.Id, sel: u.Sel, ev: u.Id) callconv(.c) void {
    if (hover.tv == self) {
        hover = .{};
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
    callSuper(self, sel, ev);
}

fn mouseDown(self: u.Id, sel: u.Sel, ev: u.Id) callconv(.c) void {
    const tv = u.obj(self);
    if (hover.tv == self and hover.over_button) {
        if (copyWellAt(tv, pointInView(self, ev))) |w| {
            const text = tv.getProperty(objc.Object, "textStorage").getProperty(objc.Object, "string");
            // The run ends with the line break of its last line.
            const n = if (w.run.length > 0) w.run.length - 1 else 0;
            const part = text.msgSend(objc.Object, "substringWithRange:", .{u.Range{ .location = w.run.location, .length = n }});
            const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
            _ = pb.msgSend(i64, "clearContents", .{});
            _ = pb.msgSend(bool, "setString:forType:", .{ part.value, u.str("public.utf8-plain-text").value });
            hover.copied = true;
            copied_gen += 1;
            const ctx = gpa.create(CopiedReset) catch return;
            ctx.* = .{ .tv = self, .gen = copied_gen };
            u.onMainAfter(look.markdown.copied_ms, ctx, copiedReset);
            tv.msgSend(void, "setNeedsDisplay:", .{true});
            return;
        }
    }
    callSuper(self, sel, ev);
}

fn callSuper(self: u.Id, sel: u.Sel, ev: u.Id) void {
    const m = objc.c.class_getInstanceMethod(u.cls("NSTextView").value, sel);
    const f: *const fn (u.Id, u.Sel, u.Id) callconv(.c) void = @ptrCast(objc.c.method_getImplementation(m).?);
    f(self, sel, ev);
}

/// Mouse-moved events for the whole view, so Copy follows the pointer. Enter, exit and moved, always, in the visible rect.
fn trackHover(tv: objc.Object) void {
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), tv.value, @as(?*anyopaque, null) });
    tv.msgSend(void, "addTrackingArea:", .{area.value});
}

fn drawViewBackground(self: u.Id, sel: u.Sel, rect: u.Rect) callconv(.c) void {
    const m = objc.c.class_getInstanceMethod(u.cls("NSTextView").value, sel);
    const f: *const fn (u.Id, u.Sel, u.Rect) callconv(.c) void = @ptrCast(objc.c.method_getImplementation(m).?);
    f(self, sel, rect);
    drawWells(u.obj(self), rect);
}

// Pictures

/// The file a picture's source names: an absolute path as it is, a relative one in the page's folder, nothing for an
/// address on the network.
fn localPath(page: *const Page, src: []const u8, buf: []u8) ?[]const u8 {
    if (std.mem.indexOf(u8, src, "://")) |at| {
        if (!std.mem.eql(u8, src[0..at], "file")) return null;
        return decode(src["file://".len..], buf);
    }
    const dec = decode(src, buf) orelse return null;
    if (dec.len > 0 and dec[0] == '/') return dec;
    var out: [1024]u8 = undefined;
    const joined = std.fmt.bufPrint(&out, "{s}/{s}", .{ page.base, dec }) catch return null;
    @memcpy(buf[0..joined.len], joined);
    return buf[0..joined.len];
}

/// `%20` and its kind, undone; the text as it is when it is not valid.
fn decode(s: []const u8, buf: []u8) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (n >= buf.len) return null;
        if (s[i] == '%' and i + 2 < s.len) {
            const v = std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch null;
            if (v) |b| {
                buf[n] = b;
                n += 1;
                i += 2;
                continue;
            }
        }
        buf[n] = s[i];
        n += 1;
    }
    return buf[0..n];
}

fn imageFrame(self: u.Id, _: u.Sel, _: u.Id, line: u.Rect, _: u.Point, _: u64) callconv(.c) u.Rect {
    const img = u.obj(self).getProperty(u.Id, "image");
    if (img == null) return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    const sz = u.obj(img).getProperty(u.Size, "size");
    if (sz.w <= 0) return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    const w = @min(sz.w, @max(line.w, 1));
    return .{ .x = 0, .y = 0, .w = w, .h = sz.h * w / sz.w };
}

fn ensureClasses() void {
    if (image_cell_class != null) return;
    image_cell_class = u.defineClass("NSTextAttachmentCell", "MTImageCell", null, .{
        .{ "cellFrameForTextContainer:proposedLineFragment:glyphPosition:characterIndex:", imageFrame },
    }, null);
    diagram_cell_class = u.defineClass("NSTextAttachmentCell", "MTDiagramCell", "mt_ptr", .{
        .{ "cellFrameForTextContainer:proposedLineFragment:glyphPosition:characterIndex:", diagramFrame },
        .{ "drawWithFrame:inView:", drawNothing },
    }, null);
    textview_class = u.defineClass("NSTextView", "MTMdTextView", null, .{ .{ "copy:", copyAction }, .{ "drawViewBackgroundInRect:", drawViewBackground }, .{ "mouseMoved:", mouseMoved }, .{ "mouseExited:", mouseExited }, .{ "mouseDown:", mouseDown } }, null);
    observer_class = u.defineClass("NSObject", "MTMdObserver", "mt_ptr", .{.{ "textMoved:", textMoved }}, null);
    links_class = u.defineClass("NSObject", "MTMdLinks", "mt_ptr", .{.{ "textView:clickedOnLink:atIndex:", linkClicked }}, null);
}

fn paragraphIndent(after: f64, indent: f64) objc.Object {
    const ps = u.cls("NSMutableParagraphStyle").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    ps.msgSend(void, "setParagraphSpacing:", .{after});
    ps.msgSend(void, "setFirstLineHeadIndent:", .{indent});
    ps.msgSend(void, "setHeadIndent:", .{indent});
    return ps;
}

/// An image as a character of the text: a cell that sizes itself to the line it lands on.
/// `after` is the gap under it, in points before zoom.
pub fn appendImage(page: *const Page, ms: objc.Object, img: objc.Object, after: f64) void {
    ensureClasses();
    const cell = image_cell_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initImageCell:", .{img.value});
    const att = u.cls("NSTextAttachment").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    att.msgSend(void, "setAttachmentCell:", .{cell.value});
    const piece = u.cls("NSAttributedString").msgSend(objc.Object, "attributedStringWithAttachment:", .{att.value});
    const at = ms.getProperty(u64, "length");
    ms.msgSend(void, "appendAttributedString:", .{piece.value});
    ms.msgSend(void, "addAttribute:value:range:", .{ u.str("NSParagraphStyle").value, paragraphIndent(c.z(after), page.indent).value, u.Range{ .location = at, .length = 1 } });
    c.append(ms, "\n", .{ .font = c.sysFont(c.z(body_size), false, false), .color = c.pal().text });
}

fn appendPicture(page: *Page, ms: objc.Object, src: []const u8, alt: []const u8, after: f64) void {
    var buf: [1100]u8 = undefined;
    if (localPath(page, src, &buf)) |path| {
        const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(path).value});
        if (img != null and u.obj(img).getProperty(u.Size, "size").w > 0) {
            const at = ms.getProperty(u64, "length");
            appendImage(page, ms, u.obj(img), after);
            var cb: [2200]u8 = undefined;
            mark(ms, at, std.fmt.bufPrint(&cb, "![{s}]({s})", .{ alt, src }) catch "", alt);
            return;
        }
    }
    // Something that cannot load shows its alt text.
    if (alt.len > 0) {
        const s = c.Style{ .font = c.sysFont(c.z(look.font.label), false, false), .color = c.pal().tertiary, .after = c.z(after), .first_indent = page.indent, .head_indent = page.indent };
        c.append(ms, alt, s);
        c.append(ms, "\n", s);
    }
}

/// What Copy writes for the character at `at`, and its alt text (the picture's tooltip).
fn mark(ms: objc.Object, at: u64, markdown: []const u8, alt: []const u8) void {
    const r = u.Range{ .location = at, .length = 1 };
    ms.msgSend(void, "addAttribute:value:range:", .{ u.strn(copy_key).value, u.strn(markdown).value, r });
    if (alt.len > 0) ms.msgSend(void, "addAttribute:value:range:", .{ u.strn(alt_key).value, u.strn(alt).value, r });
}

// Selection and tooltip

const object_char = "\u{FFFC}";

/// ⌘C over a selection that holds pictures or diagrams: the text as it reads, each picture or diagram as its Markdown
///. Any other selection copies as the text view does.
fn copyAction(self: u.Id, sel: u.Sel, sender: u.Id) callconv(.c) void {
    const tv = u.obj(self);
    const range = tv.getProperty(u.Range, "selectedRange");
    const storage = tv.getProperty(objc.Object, "textStorage");
    const text = storage.getProperty(objc.Object, "string");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var found = false;
    var from = range.location;
    const end = range.location + range.length;
    while (from < end) {
        const hit = text.msgSend(u.Range, "rangeOfString:options:range:", .{ u.str(object_char).value, @as(u64, 0), u.Range{ .location = from, .length = end - from } });
        const upto = if (hit.length == 0) end else hit.location;
        if (upto > from) {
            const part = text.msgSend(objc.Object, "substringWithRange:", .{u.Range{ .location = from, .length = upto - from }});
            out.appendSlice(gpa, u.utf8(part)) catch return;
        }
        if (hit.length == 0) break;
        const src = storage.msgSend(u.Id, "attribute:atIndex:effectiveRange:", .{ u.strn(copy_key).value, hit.location, @as(?*anyopaque, null) });
        if (src != null) {
            found = true;
            if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') out.append(gpa, '\n') catch return;
            out.appendSlice(gpa, u.utf8(u.obj(src))) catch return;
        }
        from = hit.location + 1;
    }
    if (!found) {
        // Nothing to swap: the text view's own copy, with its formatting.
        const m = objc.c.class_getInstanceMethod(u.cls("NSTextView").value, objc.sel("copy:").value);
        const imp = objc.c.method_getImplementation(m);
        const f: *const fn (u.Id, u.Sel, u.Id) callconv(.c) void = @ptrCast(imp.?);
        return f(self, sel, sender);
    }
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    pb.msgSend(void, "clearContents", .{});
    _ = pb.msgSend(bool, "setString:forType:", .{ u.strn(out.items).value, u.str("public.utf8-plain-text").value });
}

/// The alt text of the picture under the pointer, in MeowTerm's own tooltip.
fn pictureTip(view: u.Id, p: u.Point) ?[]const u8 {
    const tv = u.obj(view);
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(u.Id, "textContainer");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const local = u.Point{ .x = p.x - origin.x, .y = p.y - origin.y };
    const at = lm.msgSend(u64, "characterIndexForPoint:inTextContainer:fractionOfDistanceBetweenInsertionPoints:", .{ local, tc, @as(?*anyopaque, null) });
    const storage = tv.getProperty(objc.Object, "textStorage");
    if (at >= storage.getProperty(u64, "length")) return null;
    const alt = storage.msgSend(u.Id, "attribute:atIndex:effectiveRange:", .{ u.strn(alt_key).value, at, @as(?*anyopaque, null) });
    if (alt == null) return null;
    // The index is the nearest character: the pointer must be over the picture itself.
    const gr = lm.msgSend(u.Range, "glyphRangeForCharacterRange:actualCharacterRange:", .{ u.Range{ .location = at, .length = 1 }, @as(?*anyopaque, null) });
    const r = lm.msgSend(u.Rect, "boundingRectForGlyphRange:inTextContainer:", .{ gr, tc });
    if (local.x < r.x or local.x >= r.x + r.w or local.y < r.y or local.y >= r.y + r.h) return null;
    return u.utf8(u.obj(alt));
}

// Diagrams

fn diagramFrame(self: u.Id, _: u.Sel, _: u.Id, line: u.Rect, _: u.Point, _: u64) callconv(.c) u.Rect {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    const h: f64 = if (p == null) c.z(120) else @as(*Diagram, @ptrCast(@alignCast(p))).height;
    return .{ .x = 0, .y = 0, .w = @max(line.w, 1), .h = h };
}

/// The web view over it draws the diagram.
fn drawNothing(_: u.Id, _: u.Sel, _: u.Rect, _: u.Id) callconv(.c) void {}

fn appendDiagram(page: *Page, ms: objc.Object, source: []const u8, after: f64) void {
    ensureClasses();
    const d = gpa.create(Diagram) catch return;
    const src = gpa.dupe(u8, source) catch {
        gpa.destroy(d);
        return;
    };
    // the reference design `Size.Diagram.blockHeight`, until the diagram has measured itself.
    d.* = .{ .page = page, .at = ms.getProperty(u64, "length"), .source = src, .height = c.z(120) };
    d.block = .{ .ctx = d, .on_height = heightKnown };
    page.diagrams.append(gpa, d) catch return;
    const blank = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithSize:", .{u.Size{ .w = 1, .h = 1 }});
    const cell = diagram_cell_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initImageCell:", .{blank.value});
    cell.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    const att = u.cls("NSTextAttachment").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    att.msgSend(void, "setAttachmentCell:", .{cell.value});
    const piece = u.cls("NSAttributedString").msgSend(objc.Object, "attributedStringWithAttachment:", .{att.value});
    ms.msgSend(void, "appendAttributedString:", .{piece.value});
    ms.msgSend(void, "addAttribute:value:range:", .{ u.str("NSParagraphStyle").value, paragraphIndent(c.z(after), page.indent).value, u.Range{ .location = d.at, .length = 1 } });
    var cb: [4200]u8 = undefined;
    mark(ms, d.at, std.fmt.bufPrint(&cb, "```mermaid\n{s}\n```", .{source}) catch "", "");
    c.append(ms, "\n", .{ .font = c.sysFont(c.z(body_size), false, false), .color = c.pal().text });
}

/// The diagram's page measured itself: the cell is that tall, and the text lays out again around it.
fn heightKnown(ctx: ?*anyopaque, h: f64) void {
    const d: *Diagram = @ptrCast(@alignCast(ctx orelse return));
    if (h <= 0 or h == d.height) return;
    d.height = h;
    const lm = d.page.tv.getProperty(objc.Object, "layoutManager");
    lm.msgSend(void, "invalidateLayoutForCharacterRange:actualCharacterRange:", .{ u.Range{ .location = d.at, .length = 1 }, @as(?*anyopaque, null) });
    lm.msgSend(void, "ensureLayoutForTextContainer:", .{d.page.tv.getProperty(u.Id, "textContainer")});
    d.page.tv.msgSend(void, "setNeedsDisplay:", .{true});
    reposition(d.page);
}

/// Each diagram's web view sits over its cell. One is made when its place comes within a screen of the visible part.
fn reposition(p: *Page) void {
    if (p.diagrams.items.len == 0) return;
    const lm = p.tv.getProperty(objc.Object, "layoutManager");
    const tc = p.tv.getProperty(objc.Object, "textContainer");
    const origin = p.tv.getProperty(u.Point, "textContainerOrigin");
    const vis = p.tv.getProperty(u.Rect, "visibleRect");
    const pass = p.tick + 1;
    for (p.diagrams.items) |d| {
        const gr = lm.msgSend(u.Range, "glyphRangeForCharacterRange:actualCharacterRange:", .{ u.Range{ .location = d.at, .length = 1 }, @as(?*anyopaque, null) });
        const r = lm.msgSend(u.Rect, "boundingRectForGlyphRange:inTextContainer:", .{ gr, tc.value });
        const frame = u.Rect{ .x = r.x + origin.x, .y = r.y + origin.y, .w = r.w, .h = d.height };
        const near = frame.y + frame.h >= vis.y - vis.h and frame.y <= vis.y + 2 * vis.h;
        if (d.view == null and near) {
            const wv = web.buildMermaidBlock(d.source, &d.block) orelse continue;
            wv.msgSend(void, "setAutoresizingMask:", .{@as(u64, 0)});
            p.tv.msgSend(void, "addSubview:", .{wv.value});
            d.view = wv;
        }
        if (near) {
            p.tick += 1;
            d.used = p.tick;
        }
        if (d.view) |v| v.msgSend(void, "setFrame:", .{frame});
    }
    dropOldViews(p, pass);
}

/// Only the last `keep_views` web views stay; the one longest unused goes first (never one that is near now).
fn dropOldViews(p: *Page, pass: u64) void {
    while (true) {
        var live: usize = 0;
        var oldest: ?*Diagram = null;
        for (p.diagrams.items) |d| {
            if (d.view == null) continue;
            live += 1;
            if (d.used >= pass) continue;
            if (oldest == null or d.used < oldest.?.used) oldest = d;
        }
        if (live <= keep_views) return;
        const d = oldest orelse return;
        web.release(d.view.?);
        d.view.?.msgSend(void, "removeFromSuperview", .{});
        d.view = null;
    }
}

fn textMoved(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return;
    reposition(@ptrCast(@alignCast(p)));
}

// Links

/// A link in the text: a file in the page's folder opens in a preview tab; a web or mail address goes to the system
/// (false: the text view does that); a bare `#anchor` does nothing.
fn linkClicked(self: u.Id, _: u.Sel, _: u.Id, link: u.Id, _: u64) callconv(.c) bool {
    const pp = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (pp == null) return false;
    const page: *Page = @ptrCast(@alignCast(pp));
    const lo = u.obj(link);
    var raw: []const u8 = undefined;
    if (lo.msgSend(bool, "isKindOfClass:", .{u.cls("NSURL").value})) {
        const scheme = lo.getProperty(u.Id, "scheme");
        if (scheme != null and !std.mem.eql(u8, u.utf8(u.obj(scheme)), "file")) return false;
        raw = u.utf8(lo.getProperty(objc.Object, "path"));
    } else raw = u.utf8(lo);
    openRelative(page, raw);
    return true;
}

fn openRelative(page: *Page, raw: []const u8) void {
    const fv = page.fv orelse return;
    const w = fv_mod.winOf(fv) orelse return;
    var end = raw.len;
    if (std.mem.indexOfAny(u8, raw, "#?")) |at| end = at;
    var dec: [1100]u8 = undefined;
    const rel = decode(raw[0..end], &dec) orelse return;
    if (rel.len == 0) return;
    var rb: [1100]u8 = undefined;
    const joined = if (rel[0] == '/') rel else (std.fmt.bufPrint(&rb, "{s}/{s}", .{ page.base, rel }) catch return);
    const resolved = std.fs.path.resolve(gpa, &.{joined}) catch return;
    defer gpa.free(resolved);
    const inside = std.mem.eql(u8, resolved, page.folder) or (std.mem.startsWith(u8, resolved, page.folder) and (page.folder.len == 0 or page.folder[page.folder.len - 1] == '/' or resolved[page.folder.len] == '/'));
    if (!inside) return;
    const z = gpa.dupeSentinel(u8, resolved, 0) catch return;
    defer gpa.free(z);
    if (!fsutil.exists(z)) return;
    files.openFile(w, resolved, false, true);
}

// The view

/// The text view of `ms` in its scroll view, with the page's link handler and the observers that keep a diagram's web
/// view over its place. The page margins are the reference design's reading column (`ChatColumn.window`, `Layout.Renderer.column*`).
pub fn finish(page: *Page, ms: objc.Object) objc.Object {
    ensureClasses();
    const scroll = c.textView(ms, 0);
    const tv = scroll.getProperty(objc.Object, "documentView");
    // Sides and top by the text container's inset (less the line fragment padding the container adds itself); the
    // bottom by a content inset on the scroll view, which only lengthens the scroll range.
    const side = mdmetrics.sidePad(look.markdown.window_w) - tv.getProperty(objc.Object, "textContainer").getProperty(f64, "lineFragmentPadding");
    tv.msgSend(void, "setTextContainerInset:", .{u.Size{ .w = side, .h = look.markdown.column_top }});
    scroll.msgSend(void, "setAutomaticallyAdjustsContentInsets:", .{false});
    // NSEdgeInsets (top, left, bottom, right) has the layout of four doubles, as `Rect` does.
    scroll.msgSend(void, "setContentInsets:", .{u.Rect{ .x = 0, .y = 0, .w = look.markdown.column_bottom - look.markdown.column_top, .h = 0 }});
    trackHover(tv);
    // Its own Copy for a selection with pictures in it, and the picture's alt text as a tooltip.
    _ = objc.c.object_setClass(tv.value, textview_class.?.value);
    overlay.registerUndoableTooltip(tv, pictureTip);
    page.tv = tv;
    page.scroll = scroll;
    page.links = links_class.?.msgSend(objc.Object, "new", .{});
    page.links.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(page))));
    tv.msgSend(void, "setDelegate:", .{page.links.value});
    if (page.diagrams.items.len > 0) {
        page.observer = observer_class.?.msgSend(objc.Object, "new", .{});
        page.observer.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(page))));
        const nc = u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{});
        // The text view moves when it lays out again (a new width, a diagram's height); the clip view when it scrolls.
        nc.msgSend(void, "addObserver:selector:name:object:", .{ page.observer.value, objc.sel("textMoved:").value, u.str("NSViewFrameDidChangeNotification").value, tv.value });
        const clip = scroll.getProperty(objc.Object, "contentView");
        clip.msgSend(void, "setPostsBoundsChangedNotifications:", .{true});
        nc.msgSend(void, "addObserver:selector:name:object:", .{ page.observer.value, objc.sel("textMoved:").value, u.str("NSViewBoundsDidChangeNotification").value, clip.value });
    }
    return scroll;
}

pub fn free(ctx: ?*anyopaque) void {
    const p: *Page = @ptrCast(@alignCast(ctx orelse return));
    if (hover.tv == p.tv.value) hover = .{};
    if (p.diagrams.items.len > 0) {
        u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{}).msgSend(void, "removeObserver:", .{p.observer.value});
        p.observer.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    }
    p.links.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    overlay.unregisterTooltip(p.tv); // before the page's view goes: the registration holds its pointer
    p.tv.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    for (p.diagrams.items) |d| {
        if (d.view) |v| {
            web.release(v);
            v.msgSend(void, "removeFromSuperview", .{});
        }
        gpa.free(d.source);
        gpa.destroy(d);
    }
    p.diagrams.deinit(gpa);
    gpa.free(p.base);
    gpa.free(p.folder);
    gpa.destroy(p);
}

/// The view of a Markdown file with its page (freed by `free`), or null when it cannot be parsed (it cannot fail
/// here). `path` is the file, `folder` what a link may open.
pub fn build(text: []const u8, path: []const u8, folder: []const u8) ?struct { view: objc.Object, ctx: *Page } {
    var doc = mdrender.parse(gpa, text) catch return null;
    defer doc.deinit();
    const page = newPage(std.fs.path.dirname(path) orelse "/", folder) orelse return null;
    const ms = c.newString();
    appendDoc(page, ms, doc);
    const scroll = finish(page, ms);
    return .{ .view = scroll, .ctx = page };
}
