//! Layout math of Markdown tables and block quotes (Kore `MarkdownTableView`, the `.quote` case of `MarkdownBlocks`),
//! kept apart from AppKit so it is tested. A table is a grid of cells with a 1 pt rule around each, `Inset.tableCell`
//! 2 inside; a quote is a box indented 16 whose content is padded 4 above and below and 8 at the sides, and a quote in
//! a quote sits inside the outer one's padding.
const std = @import("std");
const look = @import("../ui/look.zig");

const md = look.markdown;

// Tables

/// A column's width: its widest cell's text and the padding on both sides.
pub fn columnWidth(text_w: f64) f64 {
    return text_w + 2 * md.table_cell_pad;
}

/// Where column `k`'s cell starts, from the table's left edge: past the rule on the left and every column before it
/// with the rule that follows it.
pub fn columnX(widths: []const f64, k: usize) f64 {
    var x: f64 = md.table_rule;
    for (widths[0..@min(k, widths.len)]) |w| x += w + md.table_rule;
    return x;
}

/// The grid's width, rules included.
pub fn tableWidth(widths: []const f64) f64 {
    return columnX(widths, widths.len);
}

/// The tab stop of column `k`: where a left aligned body cell's text starts, or where a header's text is centred.
pub fn tabStop(widths: []const f64, k: usize, header: bool) f64 {
    const x = columnX(widths, k);
    return if (header) x + widths[k] / 2 else x + md.table_cell_pad;
}

/// The space above a row's text (its rule, only above the first row, and the padding) and below it (padding, and the
/// rule that follows it). Paragraph spacing carries these, so a row's pitch is its line plus 4 plus the 1 pt rule.
pub fn rowBefore(first: bool) f64 {
    return md.table_cell_pad + if (first) md.table_rule else 0;
}

pub fn rowAfter() f64 {
    return md.table_cell_pad + md.table_rule;
}

/// A row's cell rectangle bounds from its line's top and bottom as the layout manager reports them; `zoom` scales the
/// padding.
pub const Band = struct { top: f64, h: f64 };

pub fn rowBand(line_top: f64, line_bottom: f64, zoom: f64) Band {
    const pad = md.table_cell_pad * zoom;
    return .{ .top = line_top - pad, .h = line_bottom - line_top + 2 * pad };
}

// Quotes

/// Where the text of a block in `depth` quotes starts from the column's left edge: every level is indented 16 and
/// pads 8.
pub fn quoteContentLeft(depth: u8) f64 {
    return @as(f64, @floatFromInt(depth)) * (md.quote_indent + md.quote_pad_h);
}

/// How far the text's right edge is in from the column's: 8 for every box around it.
pub fn quoteContentRight(depth: u8) f64 {
    return @as(f64, @floatFromInt(depth)) * md.quote_pad_h;
}

/// The box of level `d` (1 is the outermost): its left edge from the column's, and how far its right edge is in.
pub fn quoteBoxLeft(d: u8) f64 {
    return quoteContentLeft(d - 1) + md.quote_indent;
}

pub fn quoteBoxRight(d: u8) f64 {
    return quoteContentRight(d - 1);
}

/// How far the level `d` box reaches beyond the text of its first (or last) line when that line sits in `depth`
/// quotes: 4 for each box from `d` inward, because each pads its content.
pub fn quoteEdge(d: u8, depth: u8) f64 {
    return @as(f64, @floatFromInt(depth - d + 1)) * md.quote_pad_v;
}

test "column widths add the cell padding and the cells sit past the 1 pt rules" {
    try std.testing.expectEqual(@as(f64, 44), columnWidth(40));
    const w = [_]f64{ 44, 24, 60 };
    try std.testing.expectEqual(@as(f64, 1), columnX(&w, 0));
    try std.testing.expectEqual(@as(f64, 1 + 44 + 1), columnX(&w, 1));
    try std.testing.expectEqual(@as(f64, 1 + 45 + 25), columnX(&w, 2));
    try std.testing.expectEqual(@as(f64, 1 + 45 + 25 + 61), tableWidth(&w));
    try std.testing.expectEqual(@as(f64, 1), tableWidth(&.{}));
}

test "a body cell's text starts 2 into its cell and the header is centred on it" {
    const w = [_]f64{ 44, 24 };
    try std.testing.expectEqual(@as(f64, 1 + 2), tabStop(&w, 0, false));
    try std.testing.expectEqual(@as(f64, 46 + 2), tabStop(&w, 1, false));
    try std.testing.expectEqual(@as(f64, 1 + 22), tabStop(&w, 0, true));
    try std.testing.expectEqual(@as(f64, 46 + 12), tabStop(&w, 1, true));
}

test "a row is its line plus 4 and a rule; the first row also has the top rule" {
    try std.testing.expectEqual(@as(f64, 3), rowBefore(true));
    try std.testing.expectEqual(@as(f64, 2), rowBefore(false));
    try std.testing.expectEqual(@as(f64, 3), rowAfter());
    const b = rowBand(100, 115, 1);
    try std.testing.expectEqual(@as(f64, 98), b.top);
    try std.testing.expectEqual(@as(f64, 19), b.h);
    const z = rowBand(100, 130, 2);
    try std.testing.expectEqual(@as(f64, 96), z.top);
    try std.testing.expectEqual(@as(f64, 38), z.h);
    // Two rows of a 15 pt line: 3 + 15 + 3 below it, 2 + 15 + 3 for the next, so the pitch is 15 + 4 + 1.
    try std.testing.expectEqual(@as(f64, 20), 15 + rowAfter() + rowBefore(false));
}

test "quotes nest: 24 in per level for the text, 16 then 24 for the boxes, 8 in on the right per level" {
    try std.testing.expectEqual(@as(f64, 0), quoteContentLeft(0));
    try std.testing.expectEqual(@as(f64, 24), quoteContentLeft(1));
    try std.testing.expectEqual(@as(f64, 48), quoteContentLeft(2));
    try std.testing.expectEqual(@as(f64, 16), quoteBoxLeft(1));
    try std.testing.expectEqual(@as(f64, 40), quoteBoxLeft(2));
    try std.testing.expectEqual(@as(f64, 0), quoteBoxRight(1));
    try std.testing.expectEqual(@as(f64, 8), quoteBoxRight(2));
    try std.testing.expectEqual(@as(f64, 8), quoteContentRight(1));
    try std.testing.expectEqual(@as(f64, 16), quoteContentRight(2));
    // The inner box's text sits 8 inside the inner box.
    try std.testing.expectEqual(quoteBoxLeft(2) + 8, quoteContentLeft(2));
    try std.testing.expectEqual(quoteBoxRight(2) + 8, quoteContentRight(2));
}

test "a box reaches 4 past its text for itself and 4 for each box inside it" {
    try std.testing.expectEqual(@as(f64, 4), quoteEdge(1, 1));
    try std.testing.expectEqual(@as(f64, 8), quoteEdge(1, 2));
    try std.testing.expectEqual(@as(f64, 4), quoteEdge(2, 2));
    try std.testing.expectEqual(@as(f64, 12), quoteEdge(1, 3));
}
