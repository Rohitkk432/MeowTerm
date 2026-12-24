//! Runs one command with an argument list (never a shell), reads what it prints, and ends it when its time is up or when
//! `kill_pid` is set by the person pressing Cancel. Blocking: call it from a worker thread only. Used for the Tailscale CLI
//! (docs: remote-phone-ux/v2/spec.md section 5.5 and 6) and for an agent's own list of chats.
const std = @import("std");

const FileActions = ?*anyopaque;
extern "c" fn posix_spawn_file_actions_init(fa: *FileActions) c_int;
extern "c" fn posix_spawn_file_actions_destroy(fa: *FileActions) c_int;
extern "c" fn posix_spawn_file_actions_adddup2(fa: *FileActions, fd: c_int, to: c_int) c_int;
extern "c" fn posix_spawn_file_actions_addopen(fa: *FileActions, fd: c_int, path: [*:0]const u8, oflag: c_int, mode: u16) c_int;
extern "c" fn posix_spawn(pid: *c_int, path: [*:0]const u8, fa: *const FileActions, attr: ?*const ?*anyopaque, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn posix_spawnattr_init(a: *?*anyopaque) c_int;
extern "c" fn posix_spawnattr_destroy(a: *?*anyopaque) c_int;
extern "c" fn posix_spawnattr_setflags(a: *?*anyopaque, flags: c_short) c_int;
extern "c" fn posix_spawnattr_setpgroup(a: *?*anyopaque, pgroup: c_int) c_int;
extern "c" fn _NSGetEnviron() *[*:null]?[*:0]u8;
extern "c" fn pipe(fds: *[2]c_int) c_int;
extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
extern "c" fn poll(fds: ?[*]Pollfd, n: c_uint, timeout: c_int) c_int;
const WNOHANG: c_int = 1;
extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;
extern "c" fn kill(pid: c_int, sig: c_int) c_int;
extern "c" fn read(fd: c_int, buf: [*]u8, n: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn clock_gettime_nsec_np(clock: c_int) u64;

const Pollfd = extern struct { fd: c_int, events: i16, revents: i16 };
const POLLIN: i16 = 0x1;
const F_SETFD: c_int = 2;
const FD_CLOEXEC: c_int = 1;
const O_WRONLY: c_int = 1;
const SIGTERM: c_int = 15;
const SIGKILL: c_int = 9;
const CLOCK_MONOTONIC_RAW: c_int = 4;
const POSIX_SPAWN_SETPGROUP: c_short = 2;

/// Gets each chunk as it is read (the sign-in link of `up --json` shows up while the command still runs).
pub const Sink = struct { ctx: ?*anyopaque, f: *const fn (?*anyopaque, []const u8) void };

pub const Result = struct {
    /// Exit status; -1 when it did not start or was killed.
    exit: i32 = -1,
    /// Bytes read into the caller's buffer (the rest of a long output is dropped).
    len: usize = 0,
    timed_out: bool = false,
    started: bool = false,
    cancelled: bool = false,
};

fn nowMs() i64 {
    return @intCast(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000);
}

/// `bin` is a full path. `be_cli` sets TAILSCALE_BE_CLI=1 (the app bundle's binary is the GUI without it). `merge_err`
/// puts stderr into the output; otherwise it is discarded. `pid_slot` gets the child's pid while it runs (0 after) so
/// another thread can end it; `cancel` is checked about every 100 ms.
pub fn run(
    bin: []const u8,
    args: []const []const u8,
    be_cli: bool,
    merge_err: bool,
    timeout_ms: u32,
    out: []u8,
    pid_slot: ?*std.atomic.Value(i32),
    cancel: ?*const std.atomic.Value(bool),
    sink: ?Sink,
) Result {
    var res = Result{};
    // The argument list, zero terminated, in one stack buffer.
    var sb: [16 * 1024]u8 = undefined;
    var ptrs: [12:null]?[*:0]const u8 = @splat(null);
    var used: usize = 0;
    const all_len = args.len + 1;
    if (all_len > 11) return res;
    var i: usize = 0;
    while (i < all_len) : (i += 1) {
        const s = if (i == 0) bin else args[i - 1];
        if (used + s.len + 1 > sb.len) return res;
        @memcpy(sb[used .. used + s.len], s);
        sb[used + s.len] = 0;
        ptrs[i] = @ptrCast(&sb[used]);
        used += s.len + 1;
    }
    // The environment: ours, plus TAILSCALE_BE_CLI.
    var envp: [256:null]?[*:0]const u8 = @splat(null);
    var en: usize = 0;
    const env = _NSGetEnviron().*;
    var k: usize = 0;
    while (env[k] != null and en < 254) : (k += 1) {
        const e: [*:0]const u8 = env[k].?;
        if (std.mem.startsWith(u8, std.mem.span(e), "TAILSCALE_BE_CLI=")) continue;
        envp[en] = e;
        en += 1;
    }
    if (be_cli) {
        envp[en] = "TAILSCALE_BE_CLI=1";
        en += 1;
    }
    var fds: [2]c_int = undefined;
    if (pipe(&fds) != 0) return res;
    _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC);
    _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC);
    var fa: FileActions = null;
    if (posix_spawn_file_actions_init(&fa) != 0) {
        _ = close(fds[0]);
        _ = close(fds[1]);
        return res;
    }
    defer _ = posix_spawn_file_actions_destroy(&fa);
    _ = posix_spawn_file_actions_adddup2(&fa, fds[1], 1);
    if (merge_err) _ = posix_spawn_file_actions_adddup2(&fa, fds[1], 2) else _ = posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
    var pid: c_int = 0;
    // A process group of its own, so the time limit also ends what the command started.
    var attr: ?*anyopaque = null;
    const grouped = posix_spawnattr_init(&attr) == 0;
    defer if (grouped) {
        _ = posix_spawnattr_destroy(&attr);
    };
    if (grouped) {
        _ = posix_spawnattr_setpgroup(&attr, 0);
        _ = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
    }
    const rc = posix_spawn(&pid, ptrs[0].?, &fa, if (grouped) &attr else null, &ptrs, &envp);
    _ = close(fds[1]);
    if (rc != 0) {
        _ = close(fds[0]);
        return res;
    }
    res.started = true;
    if (pid_slot) |s| s.store(pid, .release);
    const deadline = nowMs() + timeout_ms;
    var killed = false;
    // After a cancel the command has a second to end by itself.
    var grace: i64 = std.math.maxInt(i64);
    while (true) {
        if (nowMs() > grace) break;
        if (cancel) |c| if (c.load(.acquire) and !killed) {
            res.cancelled = true;
            _ = kill(if (grouped) -pid else pid, SIGTERM);
            killed = true;
            grace = nowMs() + 1000;
        };
        const left = deadline - nowMs();
        if (left <= 0 and !killed) {
            res.timed_out = true;
            _ = kill(if (grouped) -pid else pid, SIGKILL);
            killed = true;
        }
        var pf = [1]Pollfd{.{ .fd = fds[0], .events = POLLIN, .revents = 0 }};
        const wait: c_int = if (killed) 200 else @intCast(@min(@max(left, 1), 100));
        const pr = poll(&pf, 1, wait);
        if (pr > 0) {
            var tmp: [4096]u8 = undefined;
            const n = read(fds[0], &tmp, tmp.len);
            if (n <= 0) break;
            const un: usize = @intCast(n);
            const room = out.len - res.len;
            const take = @min(room, un);
            @memcpy(out[res.len .. res.len + take], tmp[0..take]);
            res.len += take;
            if (sink) |sk| sk.f(sk.ctx, tmp[0..un]);
        } else if (pr < 0 or (killed and res.timed_out)) break;
    }
    _ = close(fds[0]);
    var status: c_int = 0;
    if (killed) _ = kill(if (grouped) -pid else pid, SIGKILL);
    // Its output can end while it still runs: the time limit holds for that too.
    while (!killed and waitpid(pid, &status, WNOHANG) == 0) {
        if (nowMs() >= deadline or (if (cancel) |c| c.load(.acquire) else false)) {
            res.timed_out = nowMs() >= deadline;
            res.cancelled = !res.timed_out;
            _ = kill(if (grouped) -pid else pid, SIGKILL);
            killed = true;
        } else _ = poll(null, 0, 20);
    }
    if (killed) _ = waitpid(pid, &status, 0);
    if (pid_slot) |s| s.store(0, .release);
    // WIFEXITED: low 7 bits zero; the code is the next byte.
    if (status & 0x7f == 0) res.exit = (status >> 8) & 0xff;
    return res;
}

/// Ends a child started by `run` (the person pressed Cancel, the card closed or the remote went off).
pub fn terminate(pid_slot: *std.atomic.Value(i32)) void {
    const p = pid_slot.load(.acquire);
    if (p > 1) _ = kill(p, SIGTERM);
}

test "run reads the output of a command and its exit status" {
    var out: [64]u8 = undefined;
    const r = run("/bin/echo", &.{ "hello", "world" }, false, false, 5000, &out, null, null, null);
    try std.testing.expect(r.started and !r.timed_out);
    try std.testing.expectEqual(@as(i32, 0), r.exit);
    try std.testing.expectEqualStrings("hello world\n", out[0..r.len]);
}

test "the time limit holds for a command that closes its output and stays" {
    var out: [16]u8 = undefined;
    const t0 = nowMs();
    const r = run("/bin/sh", &.{ "-c", "exec >&-; sleep 20" }, false, false, 300, &out, null, null, null);
    try std.testing.expect(r.started and r.timed_out and nowMs() - t0 < 5000);
}

test "run gives the environment variable only when asked, and hides stderr unless merged" {
    var out: [16384]u8 = undefined;
    var r = run("/usr/bin/env", &.{}, true, false, 5000, &out, null, null, null);
    try std.testing.expect(std.mem.indexOf(u8, out[0..r.len], "TAILSCALE_BE_CLI=1\n") != null);
    r = run("/usr/bin/env", &.{}, false, false, 5000, &out, null, null, null);
    try std.testing.expect(std.mem.indexOf(u8, out[0..r.len], "TAILSCALE_BE_CLI") == null);
    r = run("/bin/ls", &.{"/nonexistent-dir-xyz"}, false, false, 5000, &out, null, null, null);
    try std.testing.expect(r.exit != 0 and r.len == 0);
    r = run("/bin/ls", &.{"/nonexistent-dir-xyz"}, false, true, 5000, &out, null, null, null);
    try std.testing.expect(r.exit != 0 and r.len > 0);
}

test "run ends a command that takes too long, and one the person cancels" {
    var out: [16]u8 = undefined;
    var r = run("/bin/sleep", &.{"10"}, false, false, 300, &out, null, null, null);
    try std.testing.expect(r.timed_out);
    var c = std.atomic.Value(bool).init(true);
    r = run("/bin/sleep", &.{"10"}, false, false, 8000, &out, null, &c, null);
    try std.testing.expect(r.cancelled and !r.timed_out);
}

test "run reports a program that does not exist" {
    var out: [16]u8 = undefined;
    const r = run("/nonexistent/tailscale", &.{"status"}, false, false, 1000, &out, null, null, null);
    try std.testing.expect(!r.started);
}

test "the time limit also ends what the command started" {
    var out: [16]u8 = undefined;
    const t0 = nowMs();
    const r = run("/bin/sh", &.{ "-c", "/bin/sleep 7 & /bin/sleep 7; echo late" }, false, false, 300, &out, null, null, null);
    try std.testing.expect(r.timed_out and r.len == 0);
    try std.testing.expect(nowMs() - t0 < 3000);
}
