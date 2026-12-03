//! The identifier of a posted notification carries the tab it came from, so a click can select
//! that tab: `mt.<window>.<tab>.<uuid>`. A notification without a tab uses `mt.0.0.<uuid>`.
const std = @import("std");

pub const Target = struct { win: u64, tab: u64 };

pub fn format(buf: []u8, t: ?Target, uuid: []const u8) ?[]const u8 {
    const x = t orelse Target{ .win = 0, .tab = 0 };
    return std.fmt.bufPrint(buf, "mt.{d}.{d}.{s}", .{ x.win, x.tab, uuid }) catch null;
}

/// The tab named by an identifier, or null for a foreign identifier or one without a tab.
pub fn parse(id: []const u8) ?Target {
    if (!std.mem.startsWith(u8, id, "mt.")) return null;
    var it = std.mem.splitScalar(u8, id[3..], '.');
    const w = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    const t = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    if (w == 0 or t == 0) return null;
    return .{ .win = w, .tab = t };
}

test "identifier round trip" {
    var b: [128]u8 = undefined;
    const id = format(&b, .{ .win = 3, .tab = 41 }, "AB-12").?;
    try std.testing.expectEqualStrings("mt.3.41.AB-12", id);
    const t = parse(id).?;
    try std.testing.expectEqual(@as(u64, 3), t.win);
    try std.testing.expectEqual(@as(u64, 41), t.tab);
    try std.testing.expect(parse(format(&b, null, "x").?) == null);
    try std.testing.expect(parse("other") == null);
    try std.testing.expect(parse("mt.a.b.c") == null);
    try std.testing.expect(parse("mt.1") == null);
}
