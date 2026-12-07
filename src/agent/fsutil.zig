//! Small read-only file helpers over libc for the agent code: whole file, head, tail, directory
//! listing, modification time. Every reader returns null on failure, never an error, so a CLI that
//! changes its files cannot take MeowTerm down. Nothing here writes into a CLI's folders.
const std = @import("std");

extern "c" fn fseeko(f: *std.c.FILE, off: i64, whence: c_int) c_int;
extern "c" fn ftello(f: *std.c.FILE) i64;
extern "c" fn time(t: ?*i64) i64;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn rename(a: [*:0]const u8, b: [*:0]const u8) c_int;
extern "c" fn getpid() c_int;

pub fn now() i64 {
    return time(null);
}

pub fn home() []const u8 {
    return std.mem.span(getenv("HOME") orelse "/tmp");
}

pub fn env(name: [:0]const u8) ?[]const u8 {
    const p = getenv(name.ptr) orelse return null;
    const s = std.mem.span(p);
    return if (s.len == 0) null else s;
}

/// `CLAUDE_CONFIG_DIR`, else `~/.claude`.
pub fn claudeDir(buf: []u8) ?[]const u8 {
    if (env("CLAUDE_CONFIG_DIR")) |d| {
        if (d.len > buf.len) return null;
        @memcpy(buf[0..d.len], d);
        return buf[0..d.len];
    }
    return std.fmt.bufPrint(buf, "{s}/.claude", .{home()}) catch null;
}

/// Codex's home: `$CODEX_HOME`, else `~/.codex`.
pub fn codexDir(buf: []u8) ?[]const u8 {
    if (env("CODEX_HOME")) |d| {
        if (d.len > buf.len) return null;
        @memcpy(buf[0..d.len], d);
        return buf[0..d.len];
    }
    return std.fmt.bufPrint(buf, "{s}/.codex", .{home()}) catch null;
}

pub fn pathZ(buf: []u8, comptime fmt: []const u8, args: anytype) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch null;
}

pub fn readFile(gpa: std.mem.Allocator, path: [:0]const u8, max: usize) ?[]u8 {
    const f = std.c.fopen(path, "r") orelse return null;
    defer _ = std.c.fclose(f);
    var data: std.ArrayList(u8) = .empty;
    var chunk: [8192]u8 = undefined;
    while (data.items.len < max) {
        const n = std.c.fread(&chunk, 1, chunk.len, f);
        if (n == 0) break;
        data.appendSlice(gpa, chunk[0..n]) catch {
            data.deinit(gpa);
            return null;
        };
    }
    return data.toOwnedSlice(gpa) catch null;
}

pub const Ends = struct { head: []u8, tail: []u8, size: u64, owned: bool };

/// The first and the last `chunk` bytes of a file (both the whole file when it is small, tail empty).
pub fn headTail(gpa: std.mem.Allocator, path: [:0]const u8, chunk: usize) ?Ends {
    const f = std.c.fopen(path, "r") orelse return null;
    defer _ = std.c.fclose(f);
    if (fseeko(f, 0, 2) != 0) return null;
    const size: u64 = @intCast(@max(0, ftello(f)));
    _ = fseeko(f, 0, 0);
    const hn: usize = @intCast(@min(size, chunk));
    const head = gpa.alloc(u8, hn) catch return null;
    const got = std.c.fread(head.ptr, 1, hn, f);
    var tail: []u8 = &.{};
    if (size > chunk) {
        _ = fseeko(f, @intCast(size - chunk), 0);
        tail = gpa.alloc(u8, chunk) catch {
            gpa.free(head);
            return null;
        };
        const tg = std.c.fread(tail.ptr, 1, chunk, f);
        tail = tail[0..tg];
    }
    return .{ .head = head[0..got], .tail = tail, .size = size, .owned = true };
}

/// The last `n` bytes of a file, or all of it when it is shorter.
pub fn tailOf(gpa: std.mem.Allocator, path: [:0]const u8, n: usize) ?[]u8 {
    const f = std.c.fopen(path, "r") orelse return null;
    defer _ = std.c.fclose(f);
    if (fseeko(f, 0, 2) != 0) return null;
    const size: u64 = @intCast(@max(0, ftello(f)));
    const take: usize = @intCast(@min(size, n));
    _ = fseeko(f, @intCast(size - take), 0);
    const buf = gpa.alloc(u8, take) catch return null;
    const got = std.c.fread(buf.ptr, 1, take, f);
    return buf[0..got];
}

/// Reads up to `buf.len` bytes of `path` from `offset`; the number read (0 at the end or when it cannot open).
pub fn readAt(path: [:0]const u8, offset: u64, buf: []u8) usize {
    const f = std.c.fopen(path, "r") orelse return 0;
    defer _ = std.c.fclose(f);
    if (fseeko(f, @intCast(offset), 0) != 0) return 0;
    return std.c.fread(buf.ptr, 1, buf.len, f);
}

pub const Stat = struct { mtime: i64, size: u64, is_dir: bool };

pub fn stat(path: [:0]const u8) ?Stat {
    var st: std.c.Stat = undefined;
    if (std.c.stat(path.ptr, &st) != 0) return null;
    return .{ .mtime = st.mtime().sec, .size = @intCast(@max(0, st.size)), .is_dir = (st.mode & 0o170000) == 0o040000 };
}

pub fn exists(path: [:0]const u8) bool {
    return stat(path) != null;
}

/// Names in a directory (not `.` and `..`), each owned. Empty when the folder is missing.
pub fn listDir(gpa: std.mem.Allocator, path: [:0]const u8) std.ArrayList([]u8) {
    var out: std.ArrayList([]u8) = .empty;
    const d = std.c.opendir(path.ptr) orelse return out;
    defer _ = std.c.closedir(d);
    while (std.c.readdir(d)) |e| {
        const name = std.mem.sliceTo(&e.name, 0);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        const copy = gpa.dupe(u8, name) catch continue;
        out.append(gpa, copy) catch gpa.free(copy);
    }
    return out;
}

pub fn freeNames(gpa: std.mem.Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |n| gpa.free(n);
    list.deinit(gpa);
}

/// Writes through a temporary file and a rename. False on failure.
pub fn writeAtomic(path: [:0]const u8, bytes: []const u8) bool {
    var tb: [700]u8 = undefined;
    const tmp = std.fmt.bufPrintSentinel(&tb, "{s}.tmp{d}", .{ path, getpid() }, 0) catch return false;
    const f = std.c.fopen(tmp, "w") orelse return false;
    const wrote = std.c.fwrite(bytes.ptr, 1, bytes.len, f);
    _ = std.c.fclose(f);
    if (wrote != bytes.len) return false;
    return rename(tmp.ptr, path.ptr) == 0;
}

/// Moves a bad file aside so a fresh one can start.
pub fn moveAside(path: [:0]const u8, stamp: i64) void {
    var nb: [700]u8 = undefined;
    const to = std.fmt.bufPrintSentinel(&nb, "{s}.bad-{d}", .{ path, stamp }, 0) catch return;
    _ = rename(path.ptr, to.ptr);
}

/// Whether a process exists (signal 0).
pub fn alive(pid: i64) bool {
    if (pid <= 0) return false;
    return std.c.kill(@intCast(pid), @enumFromInt(0)) == 0;
}

extern "c" fn popen(cmd: [*:0]const u8, mode: [*:0]const u8) ?*std.c.FILE;
extern "c" fn pclose(f: *std.c.FILE) c_int;

/// Runs a shell command line and returns what it printed (at most `max` bytes). Blocks: call it from a
/// worker thread. Only read-only listing commands go through here.
pub fn runShell(gpa: std.mem.Allocator, cmd: [:0]const u8, max: usize) ?[]u8 {
    const f = popen(cmd.ptr, "r") orelse return null;
    defer _ = pclose(f);
    var data: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    while (data.items.len < max) {
        const n = std.c.fread(&chunk, 1, chunk.len, f);
        if (n == 0) break;
        data.appendSlice(gpa, chunk[0..n]) catch {
            data.deinit(gpa);
            return null;
        };
    }
    return data.toOwnedSlice(gpa) catch null;
}
