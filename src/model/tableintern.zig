//! The list of tables the markdown view has laid out (`ui/render/markdown.zig`): one entry per distinct shape.
const std = @import("std");

/// Where a table's text starts from the container's left edge and its column widths (points before zoom).
pub const Table = struct { left: f64, widths: []f64 };

/// Two tables are the same when the left edge and every width agree to the whole point: a window being resized or
/// zoomed gives widths that differ by fractions, and each of those must not add an entry. shortcut: a table reused
/// this way is drawn with the widths of the first one, at most half a point off; a resize across many whole points still
/// adds one entry per width, a few doubles each.
fn sameShape(x: Table, t: Table) bool {
    if (@round(x.left) != @round(t.left) or x.widths.len != t.widths.len) return false;
    for (x.widths, t.widths) |a, b| if (@round(a) != @round(b)) return false;
    return true;
}

/// The id (index plus one) of `t` in `list`. Takes ownership of `t.widths`, or frees it when an equal entry exists.
pub fn intern(list: *std.ArrayList(Table), a: std.mem.Allocator, t: Table) !u32 {
    for (list.items, 0..) |x, i| if (sameShape(x, t)) {
        a.free(t.widths);
        return @intCast(i + 1);
    };
    try list.append(a, t);
    return @intCast(list.items.len);
}

test "internTable reuses an equal table and keeps different ones" {
    const a = std.testing.allocator;
    var list: std.ArrayList(Table) = .empty;
    defer {
        for (list.items) |t| a.free(t.widths);
        list.deinit(a);
    }
    var n: usize = 0;
    while (n < 100) : (n += 1) {
        const w = try a.dupe(f64, &.{ 40, 80 });
        try std.testing.expectEqual(@as(u32, 1), try intern(&list, a, .{ .left = 10, .widths = w }));
    }
    try std.testing.expectEqual(@as(usize, 1), list.items.len);
    try std.testing.expectEqual(@as(u32, 2), try intern(&list, a, .{ .left = 10, .widths = try a.dupe(f64, &.{ 40, 90 }) }));
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    // A resize by fractions of a point reuses the entry.
    try std.testing.expectEqual(@as(u32, 1), try intern(&list, a, .{ .left = 10.2, .widths = try a.dupe(f64, &.{ 40.3, 79.8 }) }));
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
}
