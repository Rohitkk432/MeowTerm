//! Occurrences of the selected word (Kore `CodeEditor.occurrencePath`): when the selection is one word of letters,
//! digits and underscores (at most 100 bytes), every other whole-word copy of it in the range shows a faint fill.
//! Pure Zig; offsets are bytes of the text.
const std = @import("std");

pub const max_word = 100;

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

/// The word `sel` selects, or null when the selection is empty, long or not a word.
pub fn wordOf(text: []const u8, sel_start: usize, sel_end: usize) ?[]const u8 {
    if (sel_end <= sel_start or sel_end > text.len or sel_end - sel_start > max_word) return null;
    const w = text[sel_start..sel_end];
    for (w) |c| if (!isWord(c)) return null;
    return w;
}

pub const Span = struct { start: usize, end: usize };

/// Whole-word copies of the selected word inside [from, to) (the visible part), without the selection itself.
pub fn find(gpa: std.mem.Allocator, text: []const u8, sel_start: usize, sel_end: usize, from: usize, to: usize, out: *std.ArrayList(Span)) !void {
    const word = wordOf(text, sel_start, sel_end) orelse return;
    var i = @min(from, text.len);
    const stop = @min(to, text.len);
    while (std.mem.indexOfPos(u8, text, i, word)) |at| {
        if (at >= stop) break;
        const end = at + word.len;
        const before = at == 0 or !isWord(text[at - 1]);
        const after = end >= text.len or !isWord(text[end]);
        if (before and after and at != sel_start) try out.append(gpa, .{ .start = at, .end = end });
        i = end;
    }
}

test "only a word counts, and only whole words match" {
    const gpa = std.testing.allocator;
    const text = "foo foobar _foo foo(x) a.foo";
    try std.testing.expect(wordOf(text, 0, 3) != null);
    try std.testing.expect(wordOf(text, 0, 4) == null); // a space
    try std.testing.expect(wordOf(text, 2, 2) == null);
    var out: std.ArrayList(Span) = .empty;
    defer out.deinit(gpa);
    try find(gpa, text, 0, 3, 0, text.len, &out);
    // foobar and _foo are other words; the selection itself is left out
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqual(@as(usize, 16), out.items[0].start);
    try std.testing.expectEqual(@as(usize, 25), out.items[1].start);
    out.clearRetainingCapacity();
    try find(gpa, text, 0, 3, 0, 10, &out); // only what is on screen
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}
