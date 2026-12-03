//! The hex view's arithmetic (Kore `HexRenderer`, `Size.Hex`): which character column a byte stands in, which byte a
//! column means, how many rows a file has, how a row maps to the scroll position when the file is too long for one
//! view, and what the status row says. Pure Zig, so it is tested without a window.
const std = @import("std");

pub const bytes_per_row: usize = 16;
/// A wider gap after this many bytes.
pub const group: usize = 8;
pub const offset_digits: usize = 8;
/// Between columns, in characters.
pub const column_gap: usize = 3;
/// A view past this many points maps the scroll position onto the rows by proportion (AppKit loses precision far out).
pub const height_cap: f64 = 4_000_000;
/// A copy takes at most this many bytes.
pub const copy_cap: i64 = 16 * 1024 * 1024;
pub const page_size: usize = 64 * 1024;

/// The first character column of the hex pairs.
pub fn hexStart() usize {
    return offset_digits + column_gap;
}

/// The character column of byte `i` of a row: three characters each, one more after the group.
pub fn hexColumn(i: usize) usize {
    return hexStart() + i * 3 + (if (i >= group) @as(usize, 1) else 0);
}

pub fn asciiColumn() usize {
    return hexStart() + bytes_per_row * 3 + 1 + column_gap - 1;
}

pub fn columns() usize {
    return asciiColumn() + bytes_per_row;
}

pub fn rows(size: i64) i64 {
    return @max(@divTrunc(size + @as(i64, bytes_per_row) - 1, @as(i64, bytes_per_row)), 1);
}

pub const Hit = struct { byte: usize, ascii: bool };

/// The byte a character column means, and whether it is in the ASCII column; the last column used when it is left of
/// the hex ones (`last_ascii`).
pub fn byteAt(column: i64, last_ascii: bool) Hit {
    const ac: i64 = @intCast(asciiColumn());
    const hc: i64 = @intCast(hexStart());
    if (column >= ac) return .{ .byte = @intCast(@min(column - ac, @as(i64, bytes_per_row) - 1)), .ascii = true };
    if (column >= hc) {
        const within = column - hc;
        const g: i64 = @intCast(group * 3);
        const b = if (within >= g) @divTrunc(within - 1, 3) else @divTrunc(within, 3);
        return .{ .byte = @intCast(@min(b, @as(i64, bytes_per_row) - 1)), .ascii = false };
    }
    return .{ .byte = 0, .ascii = last_ascii };
}

/// The row at the top of the rows area for a scroll offset `y` in a document `doc_h` tall seen through `view_h`: the
/// rows' own position while the document is not capped, a proportion of the rows when it is.
pub fn topRow(y: f64, view_h: f64, doc_h: f64, row_h: f64, total_rows: i64) f64 {
    const visible_rows = @max((view_h - row_h) / row_h, 1);
    const scrollable = @max(doc_h - view_h, 1);
    const max_top = @max(@as(f64, @floatFromInt(total_rows)) - visible_rows, 0);
    if (doc_h - view_h <= 0) return 0;
    const fraction = std.math.clamp(y / scrollable, 0, 1);
    return fraction * max_top;
}

pub fn isPrintable(b: u8) bool {
    return b >= 0x20 and b < 0x7F;
}

/// "Offset 0x0000001F" and, over a selection, " (n bytes selected)".
pub fn status(buf: []u8, caret: i64, selected: i64) []const u8 {
    if (selected > 1) return std.fmt.bufPrint(buf, "Offset 0x{X:0>8} ({d} bytes selected)", .{ @as(u64, @intCast(caret)), selected }) catch "";
    return std.fmt.bufPrint(buf, "Offset 0x{X:0>8}", .{@as(u64, @intCast(caret))}) catch "";
}

/// A file whose head does not decode as text opens as hex (Kore `FileInfo.isText`): no NUL byte, and valid UTF-8 (a
/// sequence cut at the end of a full head still counts) or UTF-16 with a byte order mark.
pub fn headIsText(head: []const u8, full: bool) bool {
    if (head.len >= 2 and ((head[0] == 0xFF and head[1] == 0xFE) or (head[0] == 0xFE and head[1] == 0xFF))) return true;
    if (std.mem.indexOfScalar(u8, head, 0) != null) return false;
    var cut: usize = 0;
    while (cut < 4) : (cut += 1) {
        if (head.len < cut) return false;
        if (std.unicode.utf8ValidateSlice(head[0 .. head.len - cut])) return true;
        if (!full) return false;
    }
    return false;
}

/// ⌘C: the selected bytes as `XX XX`, or as ASCII with `.` for what does not print.
pub fn copyText(out: []u8, bytes: []const u8, ascii: bool) []const u8 {
    var n: usize = 0;
    for (bytes, 0..) |b, i| {
        if (ascii) {
            if (n >= out.len) break;
            out[n] = if (isPrintable(b)) b else '.';
            n += 1;
        } else {
            if (n + 3 > out.len) break;
            if (i > 0) {
                out[n] = ' ';
                n += 1;
            }
            const hex = "0123456789ABCDEF";
            out[n] = hex[b >> 4];
            out[n + 1] = hex[b & 15];
            n += 2;
        }
    }
    return out[0..n];
}

test "columns follow Kore's layout" {
    try std.testing.expectEqual(@as(usize, 11), hexStart());
    try std.testing.expectEqual(@as(usize, 11), hexColumn(0));
    try std.testing.expectEqual(@as(usize, 11 + 8 * 3 + 1), hexColumn(8));
    try std.testing.expectEqual(@as(usize, 11 + 48 + 1 + 2), asciiColumn());
    try std.testing.expectEqual(@as(usize, 62 + 16), columns());
}

test "a column maps back to its byte" {
    for (0..bytes_per_row) |i| {
        const h = byteAt(@intCast(hexColumn(i)), false);
        try std.testing.expectEqual(i, h.byte);
        try std.testing.expect(!h.ascii);
        const a = byteAt(@intCast(asciiColumn() + i), false);
        try std.testing.expectEqual(i, a.byte);
        try std.testing.expect(a.ascii);
    }
    // left of the pairs: byte 0 in the column last used
    try std.testing.expect(byteAt(2, true).ascii);
    try std.testing.expectEqual(@as(usize, 15), byteAt(500, false).byte);
}

test "rows and the proportional scroll" {
    try std.testing.expectEqual(@as(i64, 1), rows(0));
    try std.testing.expectEqual(@as(i64, 2), rows(17));
    try std.testing.expectEqual(@as(f64, 0), topRow(100, 500, 400, 18, 100));
    try std.testing.expectEqual(@as(f64, 0), topRow(0, 500, 4000, 18, 1000));
    const end = topRow(3500, 500, 4000, 18, 1000);
    const want: f64 = 1000.0 - (500.0 - 18.0) / 18.0;
    try std.testing.expectApproxEqAbs(want, end, 0.001);
}

test "status, text sniffing and copy" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Offset 0x0000001F", status(&b, 31, 1));
    try std.testing.expectEqualStrings("Offset 0x00000010 (4 bytes selected)", status(&b, 16, 4));
    try std.testing.expect(headIsText("plain text\n", false));
    try std.testing.expect(!headIsText("a\x00b", false));
    try std.testing.expect(headIsText("\xff\xfeh\x00", false));
    // a UTF-8 sequence cut at the end of a full head
    try std.testing.expect(headIsText("caf\xc3", true));
    try std.testing.expect(!headIsText("caf\xc3", false));
    var o: [32]u8 = undefined;
    try std.testing.expectEqualStrings("48 69 00", copyText(&o, "Hi\x00", false));
    try std.testing.expectEqualStrings("Hi.", copyText(&o, "Hi\x00", true));
}
