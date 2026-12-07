//! A crash leaves a note in `~/Library/Logs/MeowTerm/crash.log`: the signal, the time and the
//! stack. A Zig panic ends in abort, so it arrives here as SIGABRT. The handler uses only calls
//! that are safe in a signal handler (open, write, backtrace_symbols_fd, unlink, signal, raise).
//! The session file is written on every change, so it needs no flush here.
const std = @import("std");
const paths = @import("paths.zig");
const build_options = @import("build_options");

extern "c" fn signal(sig: c_int, handler: usize) usize;
extern "c" fn raise(sig: c_int) c_int;
extern "c" fn backtrace(buf: [*]?*anyopaque, size: c_int) c_int;
extern "c" fn backtrace_symbols_fd(buf: [*]const ?*anyopaque, size: c_int, fd: c_int) void;
extern "c" fn time(t: ?*i64) i64;
extern "c" fn getpid() c_int;

const sigs = [_]c_int{ 4, 5, 6, 8, 10, 11 }; // ILL TRAP ABRT FPE BUS SEGV

var log_path: [600:0]u8 = @splat(0);
var sock_path: [200:0]u8 = @splat(0);
var installed = false;

pub fn signalName(sig: c_int) []const u8 {
    return switch (sig) {
        4 => "SIGILL",
        5 => "SIGTRAP",
        6 => "SIGABRT",
        8 => "SIGFPE",
        10 => "SIGBUS",
        11 => "SIGSEGV",
        else => "signal",
    };
}

/// The first line of an entry.
pub fn header(buf: []u8, sig: c_int, when: i64, pid: c_int) []const u8 {
    return std.fmt.bufPrint(buf, "\n=== MeowTerm crash: {s} ({d}) at unix time {d}, pid {d}\n", .{ signalName(sig), sig, when, pid }) catch buf[0..0];
}

/// The log file for a home folder.
pub fn pathFor(buf: []u8, home: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/Library/Logs/MeowTerm/{s}", .{ home, if (build_options.test_mode) "crash-test.log" else if (build_options.dev) "crash-dev.log" else "crash.log" }, 0) catch null;
}

fn handler(sig: c_int) callconv(.c) void {
    if (sock_path[0] != 0) _ = std.c.unlink(&sock_path);
    const fd = std.c.open(&log_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true }, @as(std.c.mode_t, 0o600));
    if (fd >= 0) {
        var hb: [200]u8 = undefined;
        const h = header(&hb, sig, time(null), getpid());
        _ = std.c.write(fd, h.ptr, h.len);
        var frames: [64]?*anyopaque = undefined;
        const n = backtrace(&frames, 64);
        backtrace_symbols_fd(&frames, n, fd);
        _ = std.c.close(fd);
    }
    _ = signal(sig, 0); // back to the default action, then die the way the system expects
    _ = raise(sig);
}

/// Call once at launch. Creates the log folder.
pub fn install() void {
    if (installed) return;
    const home = paths.real_home orelse std.mem.span(std.c.getenv("HOME") orelse return);
    var pb: [600]u8 = undefined;
    const p = pathFor(&pb, home) orelse return;
    @memcpy(log_path[0..p.len], p);
    log_path[p.len] = 0;
    var i: usize = 1;
    while (i < p.len) : (i += 1) {
        if (p[i] != '/') continue;
        var d: [600:0]u8 = @splat(0);
        @memcpy(d[0..i], p[0..i]);
        _ = std.c.mkdir(&d, 0o755);
    }
    for (sigs) |s| _ = signal(s, @intFromPtr(&handler));
    installed = true;
}

/// The socket file to remove when the app dies.
pub fn setSocket(path: []const u8) void {
    if (path.len >= sock_path.len) return;
    @memcpy(sock_path[0..path.len], path);
    sock_path[path.len] = 0;
}

test "header and path" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("\n=== MeowTerm crash: SIGSEGV (11) at unix time 100, pid 7\n", header(&b, 11, 100, 7));
    try std.testing.expectEqualStrings("SIGABRT", signalName(6));
    var p: [200]u8 = undefined;
    try std.testing.expectEqualStrings("/Users/x/Library/Logs/MeowTerm/crash.log", pathFor(&p, "/Users/x").?);
}
