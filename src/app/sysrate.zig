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
