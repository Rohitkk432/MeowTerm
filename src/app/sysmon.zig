//! Live machine readings for the sidebar's resource box: CPU, memory, disk and network, read from macOS.
//! `sample` is called on the main thread about every two seconds. Rates come from the difference of two readings,
//! so the first sample has none. A reading macOS did not give stays null and the UI shows a dash.
//! Sources: host_statistics (CPU ticks), `resources.read` (memory), IOKit IOBlockStorageDriver statistics (disk bytes),
//! getifaddrs link-level counters (network bytes).
const std = @import("std");
const resources = @import("resources.zig");
const rate = @import("sysrate.zig");

pub const Readings = struct {
    cpu: ?u8 = null,
    mem_used: ?u64 = null,
    mem_total: ?u64 = null,
    disk_read: ?u64 = null,
    disk_write: ?u64 = null,
    net_down: ?u64 = null,
    net_up: ?u64 = null,

    /// Memory in use as a share of RAM, 0 to 100.
    pub fn memPercent(self: Readings) ?u8 {
        const t = self.mem_total orelse return null;
        const m = self.mem_used orelse return null;
        if (t == 0) return null;
        return @intCast(@min(100, m * 100 / t));
    }
};

/// Samples kept per series for the card's graphs (about two minutes at one sample per two seconds).
pub const hist_len = 60;

/// The last `hist_len` readings of one metric, oldest first. A reading macOS did not give is not stored.
pub const Series = struct {
    v: [hist_len]u64 = @splat(0),
    n: usize = 0,

    fn push(self: *Series, x: ?u64) void {
        const val = x orelse return;
        if (self.n == hist_len) {
            std.mem.copyForwards(u64, self.v[0 .. hist_len - 1], self.v[1..hist_len]);
            self.n -= 1;
        }
        self.v[self.n] = val;
        self.n += 1;
    }

    pub fn items(self: *const Series) []const u64 {
        return self.v[0..self.n];
    }
};

pub const Metric = enum { cpu, mem, disk_read, disk_write, net_down, net_up };
var series: [6]Series = @as([6]Series, @splat(.{}));

pub fn history(m: Metric) *const Series {
    return &series[@intFromEnum(m)];
}

/// A second sample inside this window returns the last one: several windows share one sampler.
const min_gap_ms: i64 = 1500;

const max_ifaces = 32;
const Iface = struct { name: [16]u8 = undefined, name_len: u8 = 0, rx: u32 = 0, tx: u32 = 0, seen: bool = false };

var last: Readings = .{};
var last_ms: i64 = 0;
var cpu_prev: ?rate.CpuTicks = null;
var disk_prev: ?struct { r: u64, w: u64 } = null;
var ifaces: [max_ifaces]Iface = @as([max_ifaces]Iface, @splat(.{}));
var have_net = false;

/// The latest readings without sampling.
pub fn latest() Readings {
    return last;
}

/// Reads the machine now, unless the last reading is under 1.5 s old. `now_ms` is a monotonic clock.
pub fn sample(now_ms: i64) Readings {
    if (last_ms != 0 and now_ms - last_ms < min_gap_ms) return last;
    const dt = if (last_ms == 0) 0 else now_ms - last_ms;
    var r = Readings{};

    if (readCpu()) |cur| {
        if (cpu_prev) |p| r.cpu = rate.cpuPercent(p, cur);
        cpu_prev = cur;
    } else cpu_prev = null;

    const m = resources.read();
    r.mem_used = m.used();
    r.mem_total = m.total;

    if (readDisk()) |cur| {
        if (disk_prev) |p| {
            r.disk_read = rate.rate64(p.r, cur.r, dt);
            r.disk_write = rate.rate64(p.w, cur.w, dt);
        }
        disk_prev = .{ .r = cur.r, .w = cur.w };
    } else disk_prev = null;

    if (readNet(dt)) |n| {
        r.net_down = n.down;
        r.net_up = n.up;
    }

    series[0].push(if (r.cpu) |c| c else null);
    series[1].push(if (r.memPercent()) |c| c else null);
    series[2].push(r.disk_read);
    series[3].push(r.disk_write);
    series[4].push(r.net_down);
    series[5].push(r.net_up);
    last = r;
    last_ms = now_ms;
    return r;
}

// CPU

extern "c" fn mach_host_self() u32;
extern "c" fn host_statistics(host: u32, flavor: c_int, info: [*]u32, count: *u32) c_int;

fn readCpu() ?rate.CpuTicks {
    // HOST_CPU_LOAD_INFO (3): cumulative ticks of user, system, idle and nice, over all cores.
    var info: [4]u32 = @splat(0);
    var count: u32 = 4;
    if (host_statistics(mach_host_self(), 3, &info, &count) != 0 or count < 4) return null;
    return .{ .user = info[0], .system = info[1], .idle = info[2], .nice = info[3] };
}

// Disk

const CFRef = ?*anyopaque;
extern "c" fn IOServiceMatching(name: [*:0]const u8) CFRef;
extern "c" fn IOServiceGetMatchingServices(main_port: u32, matching: CFRef, iter: *u32) c_int;
extern "c" fn IOIteratorNext(iter: u32) u32;
extern "c" fn IOObjectRelease(obj: u32) c_int;
extern "c" fn IORegistryEntryCreateCFProperty(entry: u32, key: CFRef, alloc: CFRef, options: u32) CFRef;
extern "c" fn CFStringCreateWithCString(alloc: CFRef, s: [*:0]const u8, encoding: u32) CFRef;
extern "c" fn CFDictionaryGetValue(dict: CFRef, key: CFRef) CFRef;
extern "c" fn CFNumberGetValue(num: CFRef, kind: c_int, out: *i64) bool;
extern "c" fn CFRelease(obj: CFRef) void;

var key_stats: CFRef = null;
var key_read: CFRef = null;
var key_write: CFRef = null;

fn cfNumber(dict: CFRef, key: CFRef) ?u64 {
    const n = CFDictionaryGetValue(dict, key) orelse return null;
    var v: i64 = 0;
    // kCFNumberSInt64Type
    if (!CFNumberGetValue(n, 4, &v) or v < 0) return null;
    return @intCast(v);
}

/// Total bytes read and written by every block storage driver since boot.
fn readDisk() ?struct { r: u64, w: u64 } {
    if (key_stats == null) {
        key_stats = CFStringCreateWithCString(null, "Statistics", 0x08000100);
        key_read = CFStringCreateWithCString(null, "Bytes (Read)", 0x08000100);
        key_write = CFStringCreateWithCString(null, "Bytes (Write)", 0x08000100);
    }
    if (key_stats == null or key_read == null or key_write == null) return null;
    const matching = IOServiceMatching("IOBlockStorageDriver") orelse return null;
    var iter: u32 = 0;
    // kIOMainPortDefault is 0. The call takes over `matching`.
    if (IOServiceGetMatchingServices(0, matching, &iter) != 0) return null;
    defer _ = IOObjectRelease(iter);
    var total_r: u64 = 0;
    var total_w: u64 = 0;
    var found = false;
    while (true) {
        const svc = IOIteratorNext(iter);
        if (svc == 0) break;
        defer _ = IOObjectRelease(svc);
        const stats = IORegistryEntryCreateCFProperty(svc, key_stats, null, 0) orelse continue;
        defer CFRelease(stats);
        const rd = cfNumber(stats, key_read) orelse continue;
        const wr = cfNumber(stats, key_write) orelse continue;
        total_r +|= rd;
        total_w +|= wr;
        found = true;
    }
    return if (found) .{ .r = total_r, .w = total_w } else null;
}

// Network

const Ifaddrs = extern struct {
    next: ?*Ifaddrs,
    name: [*:0]const u8,
    flags: u32,
    addr: ?*extern struct { len: u8, family: u8 },
    netmask: ?*anyopaque,
    dst: ?*anyopaque,
    data: ?*anyopaque,
};
extern "c" fn getifaddrs(out: *?*Ifaddrs) c_int;
extern "c" fn freeifaddrs(p: ?*Ifaddrs) void;

const AF_LINK: u8 = 18;
const IFF_UP: u32 = 0x1;
const IFF_LOOPBACK: u32 = 0x8;

fn ifaceSlot(name: []const u8) ?*Iface {
    var free: ?*Iface = null;
    for (&ifaces) |*i| {
        if (i.name_len > 0 and std.mem.eql(u8, i.name[0..i.name_len], name)) return i;
        if (i.name_len == 0 and free == null) free = i;
    }
    return free;
}

/// Download and upload bytes per second over all running non-loopback interfaces. The kernel's counters are 32-bit
/// and wrap, so each interface's step is taken with wrapping subtraction; a new interface counts from its first reading.
fn readNet(dt: i64) ?struct { down: ?u64, up: ?u64 } {
    var head: ?*Ifaddrs = null;
    if (getifaddrs(&head) != 0) return null;
    defer freeifaddrs(head);
    for (&ifaces) |*i| i.seen = false;
    var down: u64 = 0;
    var up: u64 = 0;
    var any = false;
    var p = head;
    while (p) |ifa| : (p = ifa.next) {
        const addr = ifa.addr orelse continue;
        if (addr.family != AF_LINK or ifa.flags & IFF_UP == 0 or ifa.flags & IFF_LOOPBACK != 0) continue;
        const data = ifa.data orelse continue;
        const name = std.mem.span(ifa.name);
        if (name.len == 0 or name.len > 16) continue;
        // if_data: ifi_ibytes at byte 40, ifi_obytes at byte 44 (both u32).
        const bytes: [*]const u8 = @ptrCast(data);
        const rx = std.mem.readInt(u32, bytes[40..44], builtin_endian);
        const tx = std.mem.readInt(u32, bytes[44..48], builtin_endian);
        const slot = ifaceSlot(name) orelse continue;
        if (slot.name_len != 0 and have_net) {
            down += rate.delta32(slot.rx, rx);
            up += rate.delta32(slot.tx, tx);
            any = true;
        } else {
            @memcpy(slot.name[0..name.len], name);
            slot.name_len = @intCast(name.len);
        }
        slot.rx = rx;
        slot.tx = tx;
        slot.seen = true;
    }
    // An interface that went away is forgotten, so its return starts a fresh baseline instead of a jump.
    for (&ifaces) |*i| if (!i.seen) {
        i.name_len = 0;
    };
    const first = !have_net;
    have_net = true;
    if (first or !any or dt <= 0) return null;
    return .{ .down = rate.perSecond(down, dt), .up = rate.perSecond(up, dt) };
}

const builtin_endian = @import("builtin").cpu.arch.endian();

test "series keeps the last 60 readings and skips missing ones" {
    var s = Series{};
    s.push(null);
    try std.testing.expectEqual(@as(usize, 0), s.n);
    var i: u64 = 0;
    while (i < 70) : (i += 1) s.push(i);
    try std.testing.expectEqual(@as(usize, hist_len), s.n);
    try std.testing.expectEqual(@as(u64, 10), s.items()[0]);
    try std.testing.expectEqual(@as(u64, 69), s.items()[hist_len - 1]);
}
