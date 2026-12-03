//! The editor's status row (Kore `FileEditorView.swift` StatusRow, 306-352): items right aligned in an HStack
//! of spacing `xl`; a menu item has `xs` padding each side, a plain text has none. Pure arithmetic so the
//! hit rectangles can be tested.
const std = @import("std");

pub const Kind = enum { read_only, caret, indent, encoding, eol, language };

pub const Item = struct { kind: Kind, text_w: f64 };

pub const Placed = struct { kind: Kind, x: f64, w: f64, text_x: f64 };

/// True for the items that open a menu (all but the read-only mark and the encoding name).
pub fn clickable(k: Kind) bool {
    return switch (k) {
        .read_only, .encoding => false,
        else => true,
    };
}

/// Places `items` (in reading order) against the right edge `width - inset`. Returns how many were written to `out`.
pub fn place(items: []const Item, width: f64, inset: f64, spacing: f64, pad: f64, out: []Placed) usize {
    var x = width - inset;
    var n: usize = 0;
    var i = items.len;
    while (i > 0 and n < out.len) {
        i -= 1;
        const it = items[i];
        const p: f64 = if (clickable(it.kind)) pad else 0;
        const w = it.text_w + 2 * p;
        x -= w;
        out[n] = .{ .kind = it.kind, .x = x, .w = w, .text_x = x + p };
        n += 1;
        x -= spacing;
    }
    return n;
}

pub fn hit(placed: []const Placed, px: f64) ?Kind {
    for (placed) |p| if (clickable(p.kind) and px >= p.x and px < p.x + p.w) return p.kind;
    return null;
}

/// Kore `FileDocument.encodingName`.
pub fn encodingName(enc: @import("textfile.zig").Encoding, bom: bool) []const u8 {
    return switch (enc) {
        .utf8 => if (bom) "UTF-8 with BOM" else "UTF-8",
        .utf16le, .utf16be => "UTF-16",
        .latin1 => "Western (ISO 8859-1)",
    };
}

test "items sit against the right edge with Kore's spacing" {
    const items = [_]Item{ .{ .kind = .caret, .text_w = 50 }, .{ .kind = .encoding, .text_w = 30 }, .{ .kind = .language, .text_w = 40 } };
    var out: [6]Placed = undefined;
    const n = place(&items, 400, 10, 12, 4, &out);
    try std.testing.expectEqual(@as(usize, 3), n);
    // Language (last): 40 + 8 wide, right edge 390.
    try std.testing.expectEqual(Kind.language, out[0].kind);
    try std.testing.expectEqual(@as(f64, 342), out[0].x);
    // Encoding has no padding: 30 wide, 12 left of the language item.
    try std.testing.expectEqual(@as(f64, 300), out[1].x);
    try std.testing.expectEqual(@as(f64, 30), out[1].w);
    try std.testing.expectEqual(@as(f64, 300 - 12 - 58), out[2].x);
    try std.testing.expectEqual(@as(?Kind, .language), hit(out[0..n], 350));
    try std.testing.expectEqual(@as(?Kind, null), hit(out[0..n], 310));
}

test "encoding names" {
    const tf = @import("textfile.zig");
    try std.testing.expectEqualStrings("UTF-8 with BOM", encodingName(tf.Encoding.utf8, true));
    try std.testing.expectEqualStrings("UTF-16", encodingName(tf.Encoding.utf16be, true));
    try std.testing.expectEqualStrings("Western (ISO 8859-1)", encodingName(tf.Encoding.latin1, false));
}
