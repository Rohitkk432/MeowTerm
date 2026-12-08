//! The identifier of a posted notification carries the tab and pane it came from, so a click can select
//! them: `mt.<window>.<tab>.<pane>.<uuid>`. A notification without a tab uses `mt.0.0.0.<uuid>`.
//! The older `mt.<window>.<tab>.<uuid>` form still parses (pane 0).
const std = @import("std");

/// `pane` 0 means no particular pane.
pub const Target = struct { win: u64, tab: u64, pane: u64 = 0 };

pub fn format(buf: []u8, t: ?Target, uuid: []const u8) ?[]const u8 {
    const x = t orelse Target{ .win = 0, .tab = 0 };
    return std.fmt.bufPrint(buf, "mt.{d}.{d}.{d}.{s}", .{ x.win, x.tab, x.pane, uuid }) catch null;
}

/// The tab named by an identifier, or null for a foreign identifier or one without a tab.
pub fn parse(id: []const u8) ?Target {
    if (!std.mem.startsWith(u8, id, "mt.")) return null;
    var it = std.mem.splitScalar(u8, id[3..], '.');
    const w = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    const t = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    if (w == 0 or t == 0) return null;
    // The third field is a pane number, or the uuid of the older form (never all digits: it has hyphens).
    const pane = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch 0;
    return .{ .win = w, .tab = t, .pane = pane };
}

test "identifier round trip" {
    var b: [128]u8 = undefined;
    const id = format(&b, .{ .win = 3, .tab = 41 }, "AB-12").?;
    try std.testing.expectEqualStrings("mt.3.41.0.AB-12", id);
    const t = parse(id).?;
    try std.testing.expectEqual(@as(u64, 3), t.win);
    try std.testing.expectEqual(@as(u64, 41), t.tab);
    try std.testing.expect(parse(format(&b, null, "x").?) == null);
    try std.testing.expect(parse("other") == null);
    try std.testing.expect(parse("mt.a.b.c") == null);
    try std.testing.expect(parse("mt.1") == null);
    const with_pane = parse(format(&b, .{ .win = 2, .tab = 5, .pane = 9 }, "U-1").?).?;
    try std.testing.expectEqual(@as(u64, 9), with_pane.pane);
    const old = parse("mt.3.41.AB-12").?;
    try std.testing.expectEqual(@as(u64, 41), old.tab);
    try std.testing.expectEqual(@as(u64, 0), old.pane);
}
