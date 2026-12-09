//! The title an agent reports for its task (round 2, 3p-A). Titles can carry control bytes and long paths, so what a row
//! shows is cleaned: control bytes dropped, spaces trimmed, cut at 40 characters on a character boundary.
const std = @import("std");

pub const max_chars = 40;

/// The part of `raw` a row may show. Does not copy: it trims and cuts, so a title with a control byte inside is refused
/// by `clean` and shown whole only by `cut`.
pub fn cut(raw: []const u8) []const u8 {
    const t = std.mem.trim(u8, raw, " \t");
    var chars: usize = 0;
    var i: usize = 0;
    while (i < t.len) {
        if (t[i] & 0xC0 != 0x80) {
            if (chars == max_chars) return t[0..i];
            chars += 1;
        }
        i += 1;
    }
    return t;
}

/// Control bytes become spaces (a title with an escape sequence must not reach the row).
pub fn clean(buf: []u8, raw: []const u8) []const u8 {
    const n = @min(raw.len, buf.len);
    for (raw[0..n], 0..) |c, i| buf[i] = if (c < 0x20 or c == 0x7f) ' ' else c;
    return buf[0..n];
}

test "cut stops at 40 characters, not in the middle of one" {
    try std.testing.expectEqualStrings("Fixing api/sync", cut("  Fixing api/sync "));
    const long = "0123456789012345678901234567890123456789\u{e9}tail";
    try std.testing.expectEqualStrings("0123456789012345678901234567890123456789", cut(long));
    try std.testing.expectEqualStrings("\u{e9}\u{e9}", cut("\u{e9}\u{e9}"));
}

test "control bytes become spaces" {
    var b: [16]u8 = undefined;
    try std.testing.expectEqualStrings("a b c", clean(&b, "a\x1bb\nc"));
}
