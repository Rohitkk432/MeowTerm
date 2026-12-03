//! The reference design's Markdown metrics (`Theme/Markdown.swift`, `MarkdownView.swift` `MarkdownBlocks.gap`, `ChatColumn.fitting`):
//! heading sizes, the collapsed gap between two blocks, and the page's side margin. Pure, so the layout math is tested.
const std = @import("std");
const look = @import("../ui/look.zig");
const mdrender = @import("mdrender.zig");

const md = look.markdown;

/// What decides a block's margin: its kind, list depth and quote depth.
pub const Edge = struct { block: mdrender.Block, indent: u8 = 0, quote: u8 = 0 };

pub fn edgeOf(r: mdrender.Run) Edge {
    return .{ .block = r.block, .indent = r.indent, .quote = r.quote };
}

/// The font size of a block's text, before the whole-UI zoom.
pub fn size(block: mdrender.Block) f64 {
    return switch (block) {
        .h1 => md.heading[0],
        .h2 => md.heading[1],
        .h3 => md.heading[2],
        .h4 => md.heading[3],
        .h5 => md.heading[4],
        .h6 => md.heading[5],
        .code => md.code,
        else => md.body,
    };
}

/// `MarkdownBlocks.margin`: a nested list sits right under its item, so it has none.
fn margin(e: Edge) f64 {
    return switch (e.block) {
        .h1, .h2, .h3, .h4, .h5, .h6 => md.heading_gap,
        .para => md.paragraph_gap,
        .bullet, .ordered => if (e.indent > 0) 0 else md.list_gap,
        .code, .table, .image, .diagram => md.block_gap,
        .rule => md.rule_gap,
    };
}

fn isList(b: mdrender.Block) bool {
    return b == .bullet or b == .ordered;
}

/// The gap between two neighbouring blocks: the larger of their margins, as CSS collapses them. List items have no
/// gap between them; a quote's edge adds the block gap; table rows have none (a row's rule and padding are its paragraph spacing).
pub fn gap(above: Edge, below: Edge) f64 {
    if (isList(above.block) and isList(below.block)) return 0;
    if (above.block == .table and below.block == .table) return 0;
    var g = @max(margin(above), margin(below));
    if (above.quote != below.quote) g = @max(g, md.block_gap);
    return g;
}

/// The gap under the block whose last run is at or after `i`, to the block that follows; 0 under the last block.
pub fn gapAfter(runs: []const mdrender.Run, i: usize) f64 {
    var j = i;
    while (j < runs.len and !runs[j].end) : (j += 1) {}
    if (j + 1 >= runs.len) return 0;
    return gap(edgeOf(runs[i]), edgeOf(runs[j + 1]));
}

/// `ChatColumn.fitting(width).padding`: the side margin of a reading column.
pub fn sidePad(width: f64) f64 {
    const raw = md.side_min + (width - md.side_base_w) * md.side_slope;
    return @round(std.math.clamp(raw, md.side_min, md.side_max)) + md.side_extra;
}

test "heading ladder is the reference design's 26 20 15 13 11 11, body 13, code 12" {
    try std.testing.expectEqual(@as(f64, 26), size(.h1));
    try std.testing.expectEqual(@as(f64, 20), size(.h2));
    try std.testing.expectEqual(@as(f64, 15), size(.h3));
    try std.testing.expectEqual(@as(f64, 13), size(.h4));
    try std.testing.expectEqual(@as(f64, 11), size(.h5));
    try std.testing.expectEqual(@as(f64, 11), size(.h6));
    try std.testing.expectEqual(@as(f64, 13), size(.para));
    try std.testing.expectEqual(@as(f64, 12), size(.code));
}

test "gaps collapse to the larger margin" {
    const p = Edge{ .block = .para };
    try std.testing.expectEqual(@as(f64, 16), gap(p, .{ .block = .h2 }));
    try std.testing.expectEqual(@as(f64, 16), gap(.{ .block = .h2 }, p));
    try std.testing.expectEqual(@as(f64, 2), gap(p, p));
    try std.testing.expectEqual(@as(f64, 12), gap(p, .{ .block = .bullet }));
    try std.testing.expectEqual(@as(f64, 8), gap(p, .{ .block = .code }));
    try std.testing.expectEqual(@as(f64, 12), gap(.{ .block = .code }, .{ .block = .ordered }));
    try std.testing.expectEqual(@as(f64, 6), gap(.{ .block = .rule }, p));
}

test "list items touch, a nested list has no margin, a quote's edge adds the block gap, table rows touch" {
    const b = Edge{ .block = .bullet };
    try std.testing.expectEqual(@as(f64, 0), gap(b, b));
    try std.testing.expectEqual(@as(f64, 0), gap(b, .{ .block = .bullet, .indent = 1 }));
    try std.testing.expectEqual(@as(f64, 8), gap(.{ .block = .para }, .{ .block = .para, .quote = 1 }));
    try std.testing.expectEqual(@as(f64, 0), gap(.{ .block = .table }, .{ .block = .table }));
}

test "gapAfter reads the block's last run and the next block's first" {
    const runs = [_]mdrender.Run{
        .{ .text = "a", .block = .para },
        .{ .text = "b", .block = .para, .end = true },
        .{ .text = "H", .block = .h1, .end = true },
        .{ .text = "x", .block = .para, .end = true },
    };
    try std.testing.expectEqual(@as(f64, 16), gapAfter(&runs, 0)); // para -> h1
    try std.testing.expectEqual(@as(f64, 16), gapAfter(&runs, 1));
    try std.testing.expectEqual(@as(f64, 16), gapAfter(&runs, 2)); // h1 -> para
    try std.testing.expectEqual(@as(f64, 0), gapAfter(&runs, 3)); // last block
}

test "side margin grows from 24 at 800 to 48 and carries 12 more; the file view reads it at 880" {
    try std.testing.expectEqual(@as(f64, 36), sidePad(800));
    try std.testing.expectEqual(@as(f64, 36), sidePad(500)); // clamped at 24
    try std.testing.expectEqual(@as(f64, 39), sidePad(md.window_w)); // 24 + 80 x 0.04 = 27.2 -> 27, +12
    try std.testing.expectEqual(@as(f64, 60), sidePad(3000)); // clamped at 48
    try std.testing.expectEqual(@as(f64, 12 + @round(24 + 600 * 0.04)), sidePad(1400)); // 48, the cap
}
