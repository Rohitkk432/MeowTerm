//! What the Mac's memory looks like right now, read from macOS, and the Memory guard's decision.
//! Every number is `null` when macOS gave none: the UI shows a dash, never a made-up value.
//! The guard only answers "should MeowTerm start more work now?". It never kills, suspends or limits a process.
const std = @import("std");

pub const Pressure = enum {
    normal,
    warning,
    critical,

    pub fn label(self: Pressure) []const u8 {
        return switch (self) {
            .normal => "Normal",
            .warning => "Warning",
            .critical => "Critical",
        };
    }
};

pub const Snapshot = struct {
    /// Physical RAM installed, bytes.
    total: ?u64 = null,
    /// Free, inactive and purgeable pages: memory macOS can give an app without swapping.
    available: ?u64 = null,
    swap_used: ?u64 = null,
    swap_total: ?u64 = null,
    /// This process's footprint (the figure Activity Monitor calls Memory).
    app: ?u64 = null,
    /// macOS's memory-pressure state (`kern.memorystatus_vm_pressure_level`).
    pressure: ?Pressure = null,

    /// RAM in use: total less available. Null unless both are known.
    pub fn used(self: Snapshot) ?u64 {
        const t = self.total orelse return null;
        const a = self.available orelse return null;
        return t -| a;
    }
};

// macOS calls

extern "c" fn mach_host_self() u32;
extern "c" fn host_statistics64(host: u32, flavor: c_int, info: [*]u32, count: *u32) c_int;
extern "c" fn task_info(task: u32, flavor: u32, info: [*]u32, count: *u32) c_int;
extern "c" var mach_task_self_: u32;

const host_vm_info64: c_int = 4;
const host_vm_info64_count: u32 = 38;
const task_vm_info: u32 = 22;

fn sysctlInt(comptime T: type, name: [*:0]const u8) ?T {
    var v: T = 0;
    var len: usize = @sizeOf(T);
    if (std.c.sysctlbyname(name, &v, &len, null, 0) != 0 or len != @sizeOf(T)) return null;
    return v;
}

/// `xsw_usage` from `vm.swapusage`: total, available and used bytes, a page size and a flag.
const XswUsage = extern struct { total: u64, avail: u64, used: u64, pagesize: u32, encrypted: u8 };

pub fn read() Snapshot {
    var s = Snapshot{};
    if (sysctlInt(u64, "hw.memsize")) |m| s.total = m;
    const page: u64 = if (sysctlInt(u32, "hw.pagesize")) |p| p else 0;
    if (page > 0) {
        var info: [host_vm_info64_count]u32 = @splat(0);
        var count: u32 = host_vm_info64_count;
        if (host_statistics64(mach_host_self(), host_vm_info64, &info, &count) == 0 and count >= 24) {
            // vm_statistics64: free_count, active_count, inactive_count, wire_count, then 64-bit counters
            // (packed to 4 bytes), purgeable_count at word 22. The pages the system can hand out at once.
            const pages: u64 = @as(u64, info[0]) + info[2] + info[22];
            var a = pages * page;
            if (s.total) |t| a = @min(a, t);
            s.available = a;
        }
    }
    var swap: XswUsage = undefined;
    var len: usize = @sizeOf(XswUsage);
    if (std.c.sysctlbyname("vm.swapusage", &swap, &len, null, 0) == 0 and len >= 24) {
        s.swap_total = swap.total;
        s.swap_used = swap.used;
    }
    if (sysctlInt(c_int, "kern.memorystatus_vm_pressure_level")) |lvl| s.pressure = pressureOf(lvl);
    var ti: [128]u32 = @splat(0);
    var tc: u32 = ti.len;
    if (task_info(mach_task_self_, task_vm_info, &ti, &tc) == 0 and tc * 4 >= 152) {
        // task_vm_info: phys_footprint is the 64-bit value at byte 144.
        s.app = @as(u64, ti[37]) << 32 | ti[36];
    }
    return s;
}

/// 1 normal, 2 warning, 4 critical. Any other value is unknown.
pub fn pressureOf(level: c_int) ?Pressure {
    return switch (level) {
        1 => .normal,
        2 => .warning,
        4 => .critical,
        else => null,
    };
}

// The guard

pub const Reason = enum {
    pressure_warning,
    pressure_critical,
    below_floor,

    pub fn text(self: Reason) []const u8 {
        return switch (self) {
            .pressure_warning => "macOS reports memory pressure: warning",
            .pressure_critical => "macOS reports memory pressure: critical",
            .below_floor => "available memory is under the floor set in Settings",
        };
    }
};

/// Why background work should wait, or null. Pure. `floor_mb` 0 turns the floor off; the pressure state still counts.
pub fn decide(snap: Snapshot, enabled: bool, floor_mb: u32) ?Reason {
    if (!enabled) return null;
    if (snap.pressure) |p| switch (p) {
        .critical => return .pressure_critical,
        .warning => return .pressure_warning,
        .normal => {},
    };
    if (floor_mb > 0) if (snap.available) |a| if (a < @as(u64, floor_mb) * 1024 * 1024) return .below_floor;
    return null;
}

var cached: Snapshot = .{};
var cached_at: i64 = 0;

/// A reading no older than two seconds, so a busy caller does not ask the kernel on every call.
pub fn recent(now: i64) Snapshot {
    if (cached_at == 0 or now - cached_at >= 2) {
        cached = read();
        cached_at = now;
    }
    return cached;
}

/// Whether the guard asks background work (indexing, thumbnails, web fetches) to wait now.
pub fn paused(now: i64, enabled: bool, floor_mb: u32) ?Reason {
    if (!enabled) return null;
    return decide(recent(now), enabled, floor_mb);
}

/// The most agents MeowTerm starts: 0 means no limit.
pub fn agentLimitReached(running: usize, max: u32) bool {
    return max != 0 and running >= max;
}

/// "7.9 GB", "512 MB", or "-" for a value macOS did not give.
pub fn bytesText(buf: []u8, v: ?u64) []const u8 {
    const b = v orelse return "-";
    const gb = @as(f64, @floatFromInt(b)) / (1024.0 * 1024.0 * 1024.0);
    if (gb >= 1) return std.fmt.bufPrint(buf, "{d:.1} GB", .{gb}) catch "-";
    const mb = @as(f64, @floatFromInt(b)) / (1024.0 * 1024.0);
    return std.fmt.bufPrint(buf, "{d:.0} MB", .{mb}) catch "-";
}

test "bytes text: GB, MB and a dash for unknown" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("-", bytesText(&b, null));
    try std.testing.expectEqualStrings("512 MB", bytesText(&b, 512 * 1024 * 1024));
    try std.testing.expectEqualStrings("16.0 GB", bytesText(&b, 16 * 1024 * 1024 * 1024));
    try std.testing.expectEqualStrings("0 MB", bytesText(&b, 0));
}

test "used is total less available, null when either is unknown" {
    try std.testing.expectEqual(@as(?u64, 6), (Snapshot{ .total = 10, .available = 4 }).used());
    try std.testing.expectEqual(@as(?u64, null), (Snapshot{ .total = 10 }).used());
    try std.testing.expectEqual(@as(?u64, 0), (Snapshot{ .total = 10, .available = 12 }).used());
}

test "pressure levels map from the kernel's numbers" {
    try std.testing.expectEqual(Pressure.normal, pressureOf(1).?);
    try std.testing.expectEqual(Pressure.warning, pressureOf(2).?);
    try std.testing.expectEqual(Pressure.critical, pressureOf(4).?);
    try std.testing.expect(pressureOf(3) == null);
}

test "guard: off does nothing, pressure pauses, the floor pauses, unknown numbers never pause" {
    const mb: u64 = 1024 * 1024;
    const calm = Snapshot{ .pressure = .normal, .available = 8000 * mb };
    try std.testing.expect(decide(calm, true, 1024) == null);
    try std.testing.expect(decide(.{ .pressure = .critical }, false, 1024) == null);
    try std.testing.expectEqual(Reason.pressure_warning, decide(.{ .pressure = .warning }, true, 0).?);
    try std.testing.expectEqual(Reason.pressure_critical, decide(.{ .pressure = .critical, .available = 9000 * mb }, true, 0).?);
    try std.testing.expectEqual(Reason.below_floor, decide(.{ .pressure = .normal, .available = 900 * mb }, true, 1024).?);
    try std.testing.expect(decide(.{ .pressure = .normal, .available = 900 * mb }, true, 0) == null);
    try std.testing.expect(decide(.{}, true, 4096) == null);
}

test "agent limit: zero is unlimited, else running at the limit is full" {
    try std.testing.expect(!agentLimitReached(100, 0));
    try std.testing.expect(!agentLimitReached(3, 4));
    try std.testing.expect(agentLimitReached(4, 4));
    try std.testing.expect(agentLimitReached(5, 4));
}
