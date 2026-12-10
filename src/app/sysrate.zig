//! Pure arithmetic of the sidebar resource monitor: rates over time from running counters, and their text.
//! No macOS calls here, so it is unit tested. The readings come from `sysmon.zig`.
const std = @import("std");

/// More than this per second is a counter glitch (an interface that came back, a reset), not traffic.
pub const max_rate: u64 = 40 * 1024 * 1024 * 1024;

/// Bytes added to a 32-bit counter that may have wrapped once.
pub fn delta32(prev: u32, cur: u32) u32 {
    return cur -% prev;
}

/// Bytes per second from two readings of a 64-bit counter `ms` apart. Null when the counter went back (a reset),
/// no time passed, or the result is absurd.
pub fn rate64(prev: u64, cur: u64, ms: i64) ?u64 {
    if (cur < prev or ms <= 0) return null;
    return perSecond(cur - prev, ms);
}

pub fn perSecond(bytes: u64, ms: i64) ?u64 {
    if (ms <= 0) return null;
    const r = @as(u128, bytes) * 1000 / @as(u128, @intCast(ms));
    if (r > max_rate) return null;
    return @intCast(r);
}

pub const CpuTicks = struct { user: u32 = 0, system: u32 = 0, idle: u32 = 0, nice: u32 = 0 };

/// Busy share of the time between two tick readings, 0 to 100. Null when no ticks passed.
pub fn cpuPercent(prev: CpuTicks, cur: CpuTicks) ?u8 {
    const busy: u64 = @as(u64, delta32(prev.user, cur.user)) + delta32(prev.system, cur.system) + delta32(prev.nice, cur.nice);
    const idle: u64 = delta32(prev.idle, cur.idle);
    const total = busy + idle;
    if (total == 0) return null;
    return @intCast(@min(100, (busy * 100 + total / 2) / total));
}

/// "42%", or "-" for no reading.
pub fn percentText(buf: []u8, v: ?u8) []const u8 {
    const p = v orelse return "-";
    return std.fmt.bufPrint(buf, "{d}%", .{p}) catch "-";
}

/// "12.2G": bytes in gibibytes with one decimal, or "-" for no reading.
pub fn gbText(buf: []u8, v: ?u64) []const u8 {
    const b = v orelse return "-";
    const gb: f64 = @as(f64, @floatFromInt(b)) / (1024.0 * 1024.0 * 1024.0);
    return std.fmt.bufPrint(buf, "{d:.1}G", .{gb}) catch "-";
}

/// The status bar badge: "CPU 11% \u{b7} 12.2G" (memory in use), or "CPU 11%" while there is no memory reading.
pub fn badgeText(buf: []u8, cpu: ?u8, mem_used: ?u64) []const u8 {
    var cb: [8]u8 = undefined;
    var gb: [16]u8 = undefined;
    const g = gbText(&gb, mem_used);
    if (mem_used == null) return std.fmt.bufPrint(buf, "CPU {s}", .{percentText(&cb, cpu)}) catch "";
    return std.fmt.bufPrint(buf, "CPU {s} \u{b7} {s}", .{ percentText(&cb, cpu), g }) catch "";
}

/// The longest reading the badge can show; the sidebar sizes its pill from it so the pill keeps one width.
pub const badge_widest = "CPU 100% \u{b7} 99.9G";

/// A text of width `need` fits in `room` (half a point of slack, so two float routes to the same width agree).
pub fn fitsRoom(need: f64, room: f64) bool {
    return need <= room + 0.5;
}

/// The size factor of the usage cards (System, agent card, Usage window) with "compact-usage": 12 percent smaller, font too.
pub fn cardScale(compact: bool) f64 {
    return if (compact) 0.88 else 1.0;
}

/// The Memory row of the usage card. Compact: "12.2/16.0 GB \u{b7} 76%" (fits the smaller card); else the long form
/// "12.2 GB of 16.0 GB \u{b7} 76%".
pub fn memRowText(buf: []u8, used: ?u64, total: ?u64, pct: ?u8, compact: bool) []const u8 {
    const gib = 1024.0 * 1024.0 * 1024.0;
    const u = used orelse return "-";
    const t = total orelse return "-";
    var pb: [8]u8 = undefined;
    const uf: f64 = @as(f64, @floatFromInt(u)) / gib;
    const tf: f64 = @as(f64, @floatFromInt(t)) / gib;
    const out = if (compact)
        std.fmt.bufPrint(buf, "{d:.1}/{d:.1} GB \u{b7} {s}", .{ uf, tf, percentText(&pb, pct) })
    else
        std.fmt.bufPrint(buf, "{d:.1} GB of {d:.1} GB \u{b7} {s}", .{ uf, tf, percentText(&pb, pct) });
    return out catch "-";
}

/// "0 B/s", "812 KB/s", "3.4 MB/s", "1.2 GB/s", or "-" for no reading.
pub fn rateText(buf: []u8, v: ?u64) []const u8 {
    const r = v orelse return "-";
    const kb = 1024.0;
    const f: f64 = @floatFromInt(r);
    const out = if (r < 1024)
        std.fmt.bufPrint(buf, "{d} B/s", .{r})
    else if (f < kb * kb)
        std.fmt.bufPrint(buf, "{d:.0} KB/s", .{f / kb})
    else if (f < kb * kb * kb)
        std.fmt.bufPrint(buf, "{d:.1} MB/s", .{f / (kb * kb)})
    else
        std.fmt.bufPrint(buf, "{d:.1} GB/s", .{f / (kb * kb * kb)});
    return out catch "-";
}

test "32-bit counter wrap gives the small positive step" {
    try std.testing.expectEqual(@as(u32, 10), delta32(std.math.maxInt(u32) - 4, 5));
    try std.testing.expectEqual(@as(u32, 7), delta32(3, 10));
}

test "rate: per second, reset and absurd values give null" {
    try std.testing.expectEqual(@as(?u64, 1000), rate64(0, 2000, 2000));
    try std.testing.expectEqual(@as(?u64, null), rate64(5000, 100, 2000));
    try std.testing.expectEqual(@as(?u64, null), rate64(0, 100, 0));
    try std.testing.expectEqual(@as(?u64, null), rate64(0, std.math.maxInt(u64), 1000));
}

test "cpu percent from tick deltas" {
    const a = CpuTicks{ .user = 100, .system = 50, .idle = 850 };
    const b = CpuTicks{ .user = 130, .system = 70, .idle = 900 };
    try std.testing.expectEqual(@as(?u8, 50), cpuPercent(a, b));
    try std.testing.expectEqual(@as(?u8, null), cpuPercent(a, a));
    // idle counter wrapped
    try std.testing.expectEqual(@as(?u8, 0), cpuPercent(.{ .idle = std.math.maxInt(u32) }, .{ .idle = 9 }));
}

test "texts" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("-", rateText(&b, null));
    try std.testing.expectEqualStrings("0 B/s", rateText(&b, 0));
    try std.testing.expectEqualStrings("812 KB/s", rateText(&b, 812 * 1024));
    try std.testing.expectEqualStrings("3.5 MB/s", rateText(&b, 3_670_016));
    try std.testing.expectEqualStrings("42%", percentText(&b, 42));
    try std.testing.expectEqualStrings("-", percentText(&b, null));
}

test "badge and memory row texts are short" {
    try std.testing.expectEqual(@as(f64, 1.0), cardScale(false));
    try std.testing.expect(cardScale(true) < 1.0);
    var b: [40]u8 = undefined;
    const gib: u64 = 1024 * 1024 * 1024;
    try std.testing.expectEqualStrings("CPU 11% \u{b7} 12.2G", badgeText(&b, 11, 12 * gib + gib / 5));
    try std.testing.expectEqualStrings("CPU 11%", badgeText(&b, 11, null));
    try std.testing.expectEqualStrings("CPU -", badgeText(&b, null, null));
    try std.testing.expectEqualStrings("12.2/16.0 GB \u{b7} 76%", memRowText(&b, 12 * gib + gib / 5, 16 * gib, 76, true));
    try std.testing.expectEqualStrings("12.2 GB of 16.0 GB \u{b7} 76%", memRowText(&b, 12 * gib + gib / 5, 16 * gib, 76, false));
    try std.testing.expect(badgeText(&b, 100, 128 * gib).len <= 20);
}

test "fitsRoom tolerates float rounding" {
    try std.testing.expect(fitsRoom(100.0000001, 100));
    try std.testing.expect(!fitsRoom(101, 100));
}
