//! MeowTerm's own log: `~/Library/Logs/MeowTerm/meowterm.log`, one line per event:
//! `2026-12-07 17:22:01.123 INFO  area  message`. Info, warn and error are always written; debug only while
//! "Verbose logging" (Settings > General > Advanced) is on. The file rotates at 2 MB and keeps three files in all
//! (`meowterm.log`, `.1`, `.2`). Safe from any thread.
//! Callers never pass secrets, tokens, cookies, message text or URLs with a query: use `hostPath` for a URL.
//! shortcut: a spin lock guards the file; lines are short and rare, so contention is not a concern.
const std = @import("std");
const paths = @import("paths.zig");
const build_options = @import("build_options");

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn clock_gettime_nsec_np(clock_id: c_int) u64;
extern "c" fn localtime_r(t: *const i64, out: *anyopaque) ?*anyopaque;
extern "c" fn strftime(buf: [*]u8, max: usize, fmt: [*:0]const u8, tm: *const anyopaque) usize;
extern "c" fn rename(a: [*:0]const u8, b: [*:0]const u8) c_int;
extern "c" fn unlink(p: [*:0]const u8) c_int;
extern "c" fn fflush(f: *std.c.FILE) c_int;
extern "c" fn mkdir(p: [*:0]const u8, mode: u16) c_int;

pub const max_bytes: usize = 2 * 1024 * 1024;
pub const keep_files = 3;
const line_max = 1024;

pub const Level = enum {
    debug,
    info,
    warn,
    err,

    fn tag(self: Level) []const u8 {
        return switch (self) {
            .debug => "DEBUG",
            .info => "INFO ",
            .warn => "WARN ",
            .err => "ERROR",
        };
    }
};

/// Debug lines are written only while this is true (the "Verbose logging" setting).
pub var verbose = false;

var lock = std.atomic.Value(bool).init(false);
var file: ?*std.c.FILE = null;
var size: usize = 0;
var path_buf: [600:0]u8 = undefined;
var path_len: usize = 0;
var opened = false;

fn acquire() void {
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn release() void {
    lock.store(false, .release);
}

/// The log folder for a home folder: `<home>/Library/Logs/MeowTerm`.
pub fn dirFor(buf: []u8, home: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/Library/Logs/MeowTerm", .{home}, 0) catch null;
}

fn homeDir() []const u8 {
    if (paths.real_home) |h| return h;
    return std.mem.span(getenv("HOME") orelse "/tmp");
}

/// The folder the log lives in (for "Open log folder"). Null when the path does not fit.
pub fn folder(buf: []u8) ?[:0]const u8 {
    return dirFor(buf, homeDir());
}

/// `host` and `path` of an http(s) URL, with no query, fragment, user info or port. Anything else gives "-".
pub fn hostPath(buf: []u8, url: []const u8) []const u8 {
    const rest = if (std.mem.startsWith(u8, url, "https://")) url[8..] else if (std.mem.startsWith(u8, url, "http://")) url[7..] else if (std.mem.startsWith(u8, url, "file://")) {
        const p = url[7..];
        const cut = std.mem.indexOfAny(u8, p, "?#") orelse p.len;
        return std.fmt.bufPrint(buf, "file:{s}", .{p[0..cut]}) catch "-";
    } else return "-";
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    var host = rest[0..end];
    if (std.mem.lastIndexOfScalar(u8, host, '@')) |at| host = host[at + 1 ..];
    const tail = rest[end..];
    const pend = std.mem.indexOfAny(u8, tail, "?#") orelse tail.len;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ host, tail[0..pend] }) catch "-";
}

/// Rotation names: `meowterm.log` -> `.1` -> `.2`; the oldest is dropped. Returns false when a path did not fit.
fn rotate() bool {
    if (file) |f| _ = std.c.fclose(f);
    file = null;
    const base = path_buf[0..path_len];
    var a: [620:0]u8 = undefined;
    var b: [620:0]u8 = undefined;
    var i: usize = keep_files - 1;
    while (i >= 1) : (i -= 1) {
        const from = if (i == 1) std.fmt.bufPrintSentinel(&a, "{s}", .{base}, 0) catch return false else std.fmt.bufPrintSentinel(&a, "{s}.{d}", .{ base, i - 1 }, 0) catch return false;
        const to = std.fmt.bufPrintSentinel(&b, "{s}.{d}", .{ base, i }, 0) catch return false;
        _ = rename(from.ptr, to.ptr);
    }
    size = 0;
    return true;
}

fn openFile() void {
    opened = true;
    var db: [560]u8 = undefined;
    const dir = dirFor(&db, homeDir()) orelse return;
    // ~/Library/Logs exists already; the MeowTerm folder may not.
    var lb: [560]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&lb, "{s}/Library/Logs", .{homeDir()}, 0)) |l| _ = mkdir(l.ptr, 0o755) else |_| {}
    _ = mkdir(dir.ptr, 0o755);
    const p = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ dir, if (build_options.test_mode) "meowterm-test.log" else if (build_options.dev) "meowterm-dev.log" else "meowterm.log" }, 0) catch return;
    path_len = p.len;
    var st: std.c.Stat = undefined;
    file = std.c.fopen(p.ptr, "a");
    size = if (std.c.stat(p.ptr, &st) == 0) @intCast(@max(0, st.size)) else 0;
}

fn stamp(buf: []u8) []const u8 {
    const ns = clock_gettime_nsec_np(0);
    const secs: i64 = @intCast(ns / 1_000_000_000);
    const ms: u64 = (ns / 1_000_000) % 1000;
    var tm: [64]u8 align(16) = undefined;
    if (localtime_r(&secs, &tm) == null) return "0000-00-00 00:00:00.000";
    var tb: [32]u8 = undefined;
    const n = strftime(&tb, tb.len, "%Y-%m-%d %H:%M:%S", &tm);
    return std.fmt.bufPrint(buf, "{s}.{d:0>3}", .{ tb[0..n], ms }) catch "";
}

/// One finished line (no newline in `msg`) goes to the file.
fn write(level: Level, area: []const u8, msg: []const u8) void {
    var tb: [40]u8 = undefined;
    var lb: [line_max + 96]u8 = undefined;
    const line = std.fmt.bufPrint(&lb, "{s} {s} {s: <10} {s}\n", .{ stamp(&tb), level.tag(), area, msg }) catch return;
    acquire();
    defer release();
    if (!opened) openFile();
    if (size + line.len > max_bytes) {
        if (rotate()) file = std.c.fopen(@ptrCast(&path_buf), "a");
    }
    const f = file orelse return;
    const n = std.c.fwrite(line.ptr, 1, line.len, f);
    _ = fflush(f);
    size += n;
}

fn emit(level: Level, comptime area: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (level == .debug and !verbose) return;
    var mb: [line_max]u8 = undefined;
    const msg = std.fmt.bufPrint(&mb, fmt, args) catch mb[0..];
    // One event is one line: control characters (newlines in an error text) become spaces.
    for (msg) |*ch| if (ch.* < 0x20) {
        ch.* = ' ';
    };
    write(level, area, msg);
}

/// Debug counters for the performance paths, read and reset once a minute by `agent/manager.zig` (`tick`) and written
/// with `debug`, so they cost one line a minute and only with Verbose logging on.
pub const counters = struct {
    pub var screen_reads = std.atomic.Value(u32).init(0);
    pub var session_scans = std.atomic.Value(u32).init(0);
    pub var git_spawns = std.atomic.Value(u32).init(0);
    pub var wakeups = std.atomic.Value(u32).init(0);
    pub var wakeups_posted = std.atomic.Value(u32).init(0);
    pub var chromes = std.atomic.Value(u32).init(0);
    pub var session_saves = std.atomic.Value(u32).init(0);
    pub var usage_reads = std.atomic.Value(u32).init(0);
};

pub fn bump(c: *std.atomic.Value(u32)) void {
    _ = c.fetchAdd(1, .monotonic);
}

pub fn debug(comptime area: []const u8, comptime fmt: []const u8, args: anytype) void {
    emit(.debug, area, fmt, args);
}

pub fn info(comptime area: []const u8, comptime fmt: []const u8, args: anytype) void {
    emit(.info, area, fmt, args);
}

pub fn warn(comptime area: []const u8, comptime fmt: []const u8, args: anytype) void {
    emit(.warn, area, fmt, args);
}

pub fn err(comptime area: []const u8, comptime fmt: []const u8, args: anytype) void {
    emit(.err, area, fmt, args);
}

/// Milliseconds on a monotonic clock, for "took N ms".
pub fn nowMs() u64 {
    return clock_gettime_nsec_np(8) / 1_000_000;
}

test "hostPath drops the query, fragment, user info and port-free host stays" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("claude.ai/api/organizations", hostPath(&b, "https://claude.ai/api/organizations?token=abc#x"));
    try std.testing.expectEqualStrings("claude.ai", hostPath(&b, "https://user:pw@claude.ai?x=1"));
    try std.testing.expectEqualStrings("127.0.0.1:8765/page", hostPath(&b, "http://127.0.0.1:8765/page?q=1"));
    try std.testing.expectEqualStrings("file:/a/b.html", hostPath(&b, "file:///a/b.html?x"));
    try std.testing.expectEqualStrings("-", hostPath(&b, "javascript:alert(1)"));
}

test "dirFor builds the Library/Logs path" {
    var b: [100]u8 = undefined;
    try std.testing.expectEqualStrings("/Users/x/Library/Logs/MeowTerm", dirFor(&b, "/Users/x").?);
}
