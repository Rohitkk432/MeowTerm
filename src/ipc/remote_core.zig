//! The phone remote server core (docs/mobile-remote-build-report.md). It knows nothing of windows or agents: every read of or
//! write to the app goes through `Host`, which ipc/remote.zig fills in for the app and ipc/remote_test.zig fills in with a fake.
//! The phone remote server (docs/mobile-remote-build-report.md). Off by default: with `remote-enabled` false no socket exists.
//! When on, an accept thread listens on 127.0.0.1 only (Tailscale Serve is the way in, never Funnel); each connection has a
//! thread of its own. Nothing here touches the model: every read of or write to the app goes through `hop`, which runs a
//! function on the main thread and waits (the pattern ipc/app_host.zig uses). Streaming is event driven: the terminal's
//! own wakeup nudges a pump thread, which reads the screens that phones watch and pushes changes. No timer runs while idle.
const std = @import("std");
const sys = @import("sys.zig");
const proto = @import("protocol.zig");
const rm = @import("../model/remote.zig");
const rh = @import("../model/rhttp.zig");
const types = @import("remote_types.zig");
const config = @import("../app/config.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const chattext = @import("../agent/chattext.zig");
const qr = @import("../model/qr.zig");
const rs = @import("../model/remote_setup.zig");
const tsrun = @import("remote_ts.zig");

const gpa = std.heap.c_allocator;

/// What the server needs from the app. Everything except `cfg`, `log` and `setOutputHook` runs on the main thread (the server's
/// threads reach it through `hop`). In the unit tests `onMain` runs the work at once on the calling thread.
pub const Host = struct {
    cfg: *const fn () *const config.Config,
    test_mode: bool = false,
    onMain: *const fn (ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void,
    onMainAfter: *const fn (ms: u64, ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void,
    log: *const fn (msg: []const u8) void,
    setOutputHook: *const fn (hook: ?*const fn () void) void,
    collect: *const fn (a: std.mem.Allocator, with_approval: bool) []types.Row,
    rowFor: *const fn (uid: u64, tab: u64, with_approval: bool) ?types.Row,
    /// The tab's screen as the plain read, the Mac terminal's colours and, when `want_vt`, the tail of Ghostty's VT dump (main
    /// thread; the strings are allocated with `a`). Turning the dump into the phone's coloured text happens here, off the main thread.
    /// No dump is taken when the plain text hashes to `skip_hash` (non-zero): the coloured screen of that text is cached.
    screenRaw: *const fn (a: std.mem.Allocator, uid: u64, tab: u64, want_vt: bool, skip_hash: u64) ?types.RawScreen,
    typeInto: *const fn (uid: u64, tab: u64, text: []const u8, enter: bool) bool,
    pressKey: *const fn (uid: u64, tab: u64, key: types.Key) bool,
    /// Wheel ticks (up is positive) for a program that takes the mouse; false when the tab has none.
    wheel: *const fn (uid: u64, tab: u64, ticks: i32) bool,
    answerApproval: *const fn (uid: u64, tab: u64, allow: bool, pick: u8, asked: []const u8) types.Answer,
    accountsJson: *const fn (a: std.mem.Allocator, o: *proto.Out) void,
    /// The Mac's window colours by role, `{"dark":{...},"light":{...}}`, one half only for a theme that has one (main thread).
    themeJson: *const fn (o: *proto.Out) void,
    askBang: *const fn (id: u32) void,
    uiChanged: *const fn () void,
    /// Opens a new tab running `agent` (a shell for `.shell`) in `cwd`, which the caller has checked is a directory (main thread).
    newSession: *const fn (agent: types.Agent, cwd: []const u8) bool,
    /// The recent folders as a JSON array of strings. Reads a file only: called on the server thread.
    foldersJson: *const fn (a: std.mem.Allocator, o: *proto.Out) void,
    commit: *const fn (key: []const u8, value: []const u8) void,
};

pub var host: Host = undefined;

pub fn init(h: Host) void {
    host = h;
}

const page_html = @embedFile("phone.html");
const ansi = @import("remote_ansi.zig");
// The provider marks the Mac sidebar uses (copies of assets/logos; @embedFile cannot reach outside src). Served after the cookie check.
const logo_claude = @embedFile("phone-logo-claude.svg");
const logo_kiro = @embedFile("phone-logo-kiro.svg");
const logo_codex = @embedFile("phone-logo-codex.svg");
// Add to Home Screen: static, no secrets, so they are served before the cookie check (iOS fetches the icon without cookies).
const icon_180 = @embedFile("phone-icon-180.png");
const icon_192 = @embedFile("phone-icon-192.png");
const icon_512 = @embedFile("phone-icon-512.png");
const manifest_json =
    \\{"name":"MeowTerm","short_name":"MeowTerm","id":"/","start_url":"/","scope":"/","display":"standalone","orientation":"portrait","background_color":"#0f1115","theme_color":"#0f1115","icons":[{"src":"/icon-192.png","sizes":"192x192","type":"image/png","purpose":"any"},{"src":"/icon-512.png","sizes":"512x512","type":"image/png","purpose":"any"}]}
;

extern "c" fn arc4random_buf(buf: *anyopaque, n: usize) void;
extern "c" fn fseek(f: *std.c.FILE, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *std.c.FILE) c_long;
extern "c" fn chmod(path: [*:0]const u8, mode: u16) c_int;

const Mutex = struct {
    m: std.c.pthread_mutex_t = std.c.PTHREAD_MUTEX_INITIALIZER,
    fn lock(self: *Mutex) void {
        _ = std.c.pthread_mutex_lock(&self.m);
    }
    fn unlock(self: *Mutex) void {
        _ = std.c.pthread_mutex_unlock(&self.m);
    }
};

// State. `mu` guards everything below that is not atomic.

var mu = Mutex{};
var store = rm.Store{};
var pairing = rm.Pairing{};
var pair_limit = rm.Limiter{};
var auth_limit = rm.Limiter{};
var send_limit = rm.Limiter{};
var last_save: i64 = 0;
/// Serialises frames written to one phone (the pump and the phone's own thread both write). Never taken with `mu` held.
var wr_mu = Mutex{};

var running = false;
var stopping = std.atomic.Value(bool).init(false);
var listen_fd: c_int = -1;
var cur_port: u16 = 0;
var bind_failed = false;
var bind_err: [96]u8 = undefined;
var bind_err_len: usize = 0;
var accept_thread: ?std.Thread = null;
var gen = std.atomic.Value(u32).init(0);
var stop_pipe: [2]c_int = .{ -1, -1 };
var pump_pipe: [2]c_int = .{ -1, -1 };
/// The write end of the pump's pipe. Atomic: `kick` runs on any thread while `stop` closes it.
var pump_w = std.atomic.Value(c_int).init(-1);
var conns = std.atomic.Value(u32).init(0);
const max_conns = 48;

fn cfg() *const config.Config {
    return host.cfg();
}

fn nowS() i64 {
    return fsutil.now();
}

fn limits() rm.Limits {
    return .{ .idle_s = @as(i64, cfg().remote_idle_hours) * 3600, .abs_s = @as(i64, cfg().remote_max_days) * 86400 };
}

pub fn defaultPort() u16 {
    return if (paths.dev) rm.port_dev else rm.port_main;
}

pub fn configuredPort() u16 {
    const p = cfg().remote_port;
    return if (p == 0) defaultPort() else p;
}

/// The command the Phone popover shows. The dev build uses HTTPS port 8443 so it never replaces the main app's serve entry.
fn logf(comptime fmt: []const u8, args: anytype) void {
    var b: [200]u8 = undefined;
    host.log(std.fmt.bufPrint(&b, fmt, args) catch fmt);
}

pub fn serveCommand(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "tailscale serve --bg --https={d} http://127.0.0.1:{d}", .{ httpsPort(), configuredPort() }) catch "";
}

/// Both builds are reached on the same Tailscale host (only the HTTPS port differs) and cookies do not separate ports,
/// so the dev build uses its own cookie name: pairing one never replaces the other's login.
pub fn cookieName() []const u8 {
    return if (paths.dev) rm.cookie_name ++ "_dev" else rm.cookie_name;
}

fn randomBytes(out: []u8) void {
    arc4random_buf(out.ptr, out.len);
}

// Main-thread hop

const Hop = struct { ctx: *anyopaque, f: *const fn (*anyopaque) void, wfd: c_int, done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false) };

fn hopRun(p: ?*anyopaque) callconv(.c) void {
    const h: *Hop = @ptrCast(@alignCast(p.?));
    h.f(h.ctx);
    const w = h.wfd; // `h` lives on the waiter's stack: it is not touched after `done`
    h.done.store(true, .release);
    _ = sys.write(w, "x", 1);
}

/// Runs `f(ctx)` on the main thread and waits for it. Only for the remote's own threads.
pub fn hop(comptime T: type, ctx: *T, comptime f: fn (*T) void) void {
    const W = struct {
        fn call(p: *anyopaque) void {
            f(@ptrCast(@alignCast(p)));
        }
    };
    var fds: [2]c_int = undefined;
    if (sys.pipe(&fds) != 0) return;
    var h = Hop{ .ctx = ctx, .f = W.call, .wfd = fds[1] };
    host.onMain(&h, hopRun);
    var b: [1]u8 = undefined;
    var got = false;
    while (true) {
        const n = sys.read(fds[0], &b, 1);
        if (n < 0 and sys.errno() == sys.EINTR) continue;
        got = n > 0;
        break;
    }
    if (!got) {
        // The read failed: the main thread still holds `h` (and `ctx`) until it is done, so wait for it before returning.
        // The pipe is left open (leaked): the main thread's write may still come, and a closed fd number could be reused.
        while (!h.done.load(.acquire)) _ = sys.usleep(1000);
        return;
    }
    _ = sys.close(fds[0]);
    _ = sys.close(fds[1]);
}

// Audit log: time, device, action, detail. Never a token, never typed prompt text; `!` commands appear in full.

var audit_mu = Mutex{};

fn auditPath(buf: []u8) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const dir = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/remote-audit.log", .{dir}, 0) catch null;
}

fn clean(buf: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    for (s) |c| {
        if (n >= buf.len) break;
        buf[n] = if (c < 0x20 or c == 0x7f) ' ' else c;
        n += 1;
    }
    return buf[0..n];
}

pub fn audit(dev: []const u8, action: []const u8, detail: []const u8) void {
    var pb: [600]u8 = undefined;
    const path = auditPath(&pb) orelse return;
    var line: [900]u8 = undefined;
    var db: [420]u8 = undefined;
    const l = std.fmt.bufPrint(&line, "{d}\t{s}\t{s}\t{s}\n", .{ nowS(), dev, action, clean(&db, detail) }) catch return;
    audit_mu.lock();
    defer audit_mu.unlock();
    var f = std.c.fopen(path, "a") orelse return;
    _ = chmod(path, 0o600);
    if (fseek(f, 0, 2) == 0 and ftell(f) > 1024 * 1024) {
        _ = std.c.fclose(f);
        var ob: [610]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&ob, "{s}.1", .{path}, 0)) |old| _ = std.c.rename(path, old) else |_| {}
        f = std.c.fopen(path, "a") orelse return;
        _ = chmod(path, 0o600);
    }
    _ = std.c.fwrite(l.ptr, 1, l.len, f);
    _ = std.c.fclose(f);
}

fn auditTail(a: std.mem.Allocator, o: *proto.Out) !void {
    var pb: [600]u8 = undefined;
    try o.raw("[");
    const path = auditPath(&pb) orelse return o.raw("]");
    audit_mu.lock();
    const text = tailFile(a, path, 24 * 1024);
    audit_mu.unlock();
    const t = text orelse return o.raw("]");
    var lines: [60][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, t, '\n');
    _ = it.next(); // the first line of a tail may be cut
    while (it.next()) |l| {
        if (l.len == 0) continue;
        if (n == lines.len) {
            std.mem.copyForwards([]const u8, lines[0 .. n - 1], lines[1..n]);
            n -= 1;
        }
        lines[n] = l;
        n += 1;
    }
    var i = n;
    var first = true;
    while (i > 0) {
        i -= 1;
        var f = std.mem.splitScalar(u8, lines[i], '\t');
        const ts = f.next() orelse continue;
        const dev = f.next() orelse continue;
        const act = f.next() orelse continue;
        const det = f.next() orelse "";
        if (!first) try o.raw(",");
        first = false;
        try o.raw("{\"t\":");
        try o.int(std.fmt.parseInt(i64, ts, 10) catch 0);
        try o.raw(",\"dev\":");
        try o.str(dev);
        try o.raw(",\"act\":");
        try o.str(act);
        try o.raw(",\"detail\":");
        try o.str(det);
        try o.raw("}");
    }
    try o.raw("]");
}

/// The last `max` bytes of a file (or all of it), owned by the caller.
fn tailFile(a: std.mem.Allocator, path: [:0]const u8, max: usize) ?[]u8 {
    const f = std.c.fopen(path, "r") orelse return null;
    defer _ = std.c.fclose(f);
    if (fseek(f, 0, 2) != 0) return null;
    const size: usize = @intCast(@max(0, ftell(f)));
    const from = if (size > max) size - max else 0;
    if (fseek(f, @intCast(from), 0) != 0) return null;
    const buf = a.alloc(u8, size - from) catch return null;
    const n = std.c.fread(buf.ptr, 1, buf.len, f);
    return buf[0..n];
}

// Persistence of the device list: hashes only.

fn devicesPath(buf: []u8) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const dir = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/remote-devices.txt", .{dir}, 0) catch null;
}

/// Caller holds `mu`.
fn saveLocked() void {
    var pb: [600]u8 = undefined;
    const path = devicesPath(&pb) orelse return;
    var out: [8192]u8 = undefined;
    var w = std.Io.Writer.fixed(&out);
    rm.serialize(&store, &w) catch return;
    paths.makeParents(path);
    if (paths.writeAll(path, w.buffered())) _ = chmod(path, 0o600);
    last_save = nowS();
}

fn loadStore() void {
    var pb: [600]u8 = undefined;
    const path = devicesPath(&pb) orelse return;
    const text = paths.readAll(gpa, path) orelse return;
    defer gpa.free(text);
    mu.lock();
    defer mu.unlock();
    rm.load(&store, text);
}

// Hub of WebSocket clients

const Client = struct {
    used: bool = false,
    /// Counts up for every WebSocket opened, so a push can tell the phone it started with from one that took the slot since.
    seq: u32 = 0,
    fd: c_int = -1,
    dev: [8]u8 = @splat('0'),
    sub: [24]u8 = undefined,
    sub_len: u8 = 0,
    last_sessions: u64 = 0,
    last_screen: u64 = 0,
};

var clients: [16]Client = @splat(.{});
var client_seq: u32 = 0;
var hub_n = std.atomic.Value(u32).init(0);
var dirty = std.atomic.Value(bool).init(false);

/// From the terminal's wakeup (any thread): one nudge for a burst of output, and only while a phone is connected.
pub fn noteOutput() void {
    if (hub_n.load(.monotonic) == 0) return;
    kick();
}

fn kick() void {
    if (dirty.swap(true, .acq_rel)) return;
    const w = pump_w.load(.acquire);
    if (w >= 0) _ = sys.write(w, "x", 1);
}

fn connectedDevices() u32 {
    var seen: [16][8]u8 = undefined;
    var n: u32 = 0;
    for (clients) |c| {
        if (!c.used) continue;
        var dup = false;
        for (seen[0..n]) |s| dup = dup or std.mem.eql(u8, &s, &c.dev);
        if (!dup) {
            seen[n] = c.dev;
            n += 1;
        }
    }
    return n;
}

fn sendAll(fd: c_int, bytes: []const u8, nonblock: bool) bool {
    var off: usize = 0;
    var tries: u32 = 0;
    while (off < bytes.len) {
        const n = sys.send(fd, bytes.ptr + off, bytes.len - off, if (nonblock) sys.MSG_DONTWAIT else 0);
        if (n < 0) {
            const e = sys.errno();
            if (e == sys.EINTR) continue;
            if (e == sys.EAGAIN and tries < 50) {
                tries += 1;
                _ = sys.usleep(2000);
                continue;
            }
            return false;
        }
        if (n == 0) return false;
        off += @intCast(n);
    }
    return true;
}

/// One whole frame to a phone. Must not be called with `mu` held: a slow phone is waited for (up to ~100 ms) and the main
/// thread takes `mu`.
fn wsSend(fd: c_int, op: rh.Op, payload: []const u8) bool {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    rh.encodeFrame(&out, gpa, op, payload) catch return false;
    wr_mu.lock();
    defer wr_mu.unlock();
    return sendAll(fd, out.items, true);
}

/// Closes the sockets of a device (revoked or expired): the phone page sees the close and shows the pairing screen.
/// Caller holds `mu`. Also ends the device's proxied connections (a WebSocket or a stream would otherwise outlive the revoke)
/// and answers No to the `!` questions it left waiting. `id` empty means every device.
fn kickDevice(id: []const u8) void {
    for (&clients) |*c| if (c.used and (id.len == 0 or std.mem.eql(u8, &c.dev, id))) {
        _ = sys.shutdown(c.fd, sys.SHUT_RDWR);
    };
    for (&proxy_conns) |*pc| if (pc.used and (id.len == 0 or std.mem.eql(u8, &pc.dev, id))) {
        _ = sys.shutdown(pc.fd, sys.SHUT_RDWR);
        _ = sys.shutdown(pc.up, sys.SHUT_RDWR);
    };
    for (&bangs) |*b| if (b.state == .waiting and (id.len == 0 or std.mem.eql(u8, &b.dev, id))) {
        b.state = .denied;
        cancelled_bangs = true;
    };
}

/// Open proxied connections, so a revoke, the kill switch and `stop` can end them.
const ProxyConn = struct { used: bool = false, fd: c_int = -1, up: c_int = -1, dev: [8]u8 = @splat(0) };
var proxy_conns: [32]ProxyConn = @splat(.{});
/// Set by `kickDevice` when it answered a waiting `!` question; the caller then audits and redraws outside `mu`.
var cancelled_bangs = false;

fn proxyRegister(fd: c_int, up: c_int, dev: [8]u8) ?usize {
    mu.lock();
    defer mu.unlock();
    // A device revoked since the check, or a server that is stopping, gets no new connection.
    if (stopping.load(.acquire) or store.find(&dev) == null) return null;
    for (&proxy_conns, 0..) |*pc, i| if (!pc.used) {
        pc.* = .{ .used = true, .fd = fd, .up = up, .dev = dev };
        return i;
    };
    return null;
}

fn proxyUnregister(i: usize) void {
    mu.lock();
    proxy_conns[i] = .{};
    mu.unlock();
}

/// After a `kickDevice` under `mu` (call with `mu` released).
fn afterKick(who: []const u8) void {
    mu.lock();
    const any = cancelled_bangs;
    cancelled_bangs = false;
    mu.unlock();
    if (!any) return;
    audit(who, "bang-cancelled", "waiting commands answered No");
    host.onMain(null, uiChangedHop);
}

fn uiChangedHop(_: ?*anyopaque) callconv(.c) void {
    host.uiChanged();
}

extern "c" fn clock_gettime_nsec_np(clock_id: c_int) u64;
extern "c" fn realpath(path: [*:0]const u8, resolved: [*]u8) ?[*]u8;

fn nowMs() i64 {
    return @intCast(clock_gettime_nsec_np(8) / 1_000_000);
}

// The coloured screens, one entry per watched tab (up to the 16 a push serves). A tab is dumped only when its own text changed. A tab's dump is taken at most every `max(250, 4 * cost)` ms;
// in between the phone gets the last coloured screen, and one trailing refresh is scheduled, so a screen is never left plain.

/// `plain_hash` is the screen key (text and theme, `RawScreen.hash`) of the last dump: its coloured text in `styled` with the rows
/// above it in `hist` (both or neither), or `failed`
/// when that dump gave nothing usable, so the same screen is not dumped again either way.
const StyleEntry = struct { used: bool = false, uid: u64 = 0, tab: u64 = 0, styled: ?[]u8 = null, hist: []u8 = &.{}, plain_hash: u64 = 0, failed: bool = false, last_ms: i64 = 0, prev_ms: i64 = 0, booked_ms: i64 = 0, cost_ms: u32 = 0, warned: bool = false };

const DumpPlan = struct { want: bool, skip: u64 };
var style: [16]StyleEntry = @splat(.{});
var style_next: usize = 0;
var style_mu = Mutex{};
const dump_gap_min_ms: i64 = 250;
var refresh_due = std.atomic.Value(i64).init(0);

fn gapOf(e: *const StyleEntry) i64 {
    return @max(dump_gap_min_ms, 4 * @as(i64, e.cost_ms));
}

/// Frees the coloured text of an entry. `style_mu` held.
fn dropStyled(e: *StyleEntry) void {
    if (e.styled) |old| {
        gpa.free(old);
        gpa.free(e.hist);
    }
    e.styled = null;
    e.hist = &.{};
}

/// The entry of a tab, made (and an old one dropped) when there is none. `style_mu` held.
fn styleSlot(uid: u64, tab: u64) *StyleEntry {
    for (&style) |*e| if (e.used and e.uid == uid and e.tab == tab) return e;
    const e = &style[style_next];
    style_next = (style_next + 1) % style.len;
    dropStyled(e);
    e.* = .{ .used = true, .uid = uid, .tab = tab };
    return e;
}

/// Whether a new dump may be taken for this tab now, and the text whose coloured form is cached (main thread, before
/// `screenRaw`). A tab whose text is unchanged is never dumped again: pushes come from output anywhere in the app, so an idle
/// watched tab would otherwise be dumped on every one. shortcut: a colour-only change with identical text (a highlight moving
/// with no marker) shows after the tab's next text change; a cheaper styled read from Ghostty would remove this.
/// A dump that is allowed is booked here, so a second reader inside the gap does not dump too; `screenText` gives the booking back
/// when the screen turned out unchanged and no dump was taken.
fn planDump(uid: u64, tab: u64) DumpPlan {
    style_mu.lock();
    defer style_mu.unlock();
    const now = nowMs();
    const e = styleSlot(uid, tab);
    const want = now - e.last_ms >= gapOf(e);
    if (want) {
        e.prev_ms = e.last_ms;
        e.last_ms = now;
        e.booked_ms = now;
    }
    return .{ .want = want, .skip = if (e.styled != null or e.failed) e.plain_hash else 0 };
}

/// Undoes the booking of `planDump` when no dump followed (same screen). Only this reader's booking. `style_mu` held.
fn unbook(e: *StyleEntry) void {
    if (e.booked_ms != 0 and e.last_ms == e.booked_ms) e.last_ms = e.prev_ms;
    e.booked_ms = 0;
}

/// Frees the entries of tabs that are gone (main thread, with the current rows).
fn pruneStyle(rows: []const types.Row) void {
    style_mu.lock();
    defer style_mu.unlock();
    for (&style) |*e| {
        if (!e.used) continue;
        const live = for (rows) |*r| {
            if (r.uid == e.uid and r.tab == e.tab) break true;
        } else false;
        if (live) continue;
        dropStyled(e);
        e.* = .{};
    }
}

fn refreshCb(_: ?*anyopaque) callconv(.c) void {
    const due = refresh_due.load(.acquire);
    if (due != 0 and due <= nowMs() + 5) refresh_due.store(0, .release);
    kick();
}

/// One trailing push `wait_ms` from now. A refresh already due sooner covers it; a later one does not, so the earliest wins.
fn scheduleRefresh(wait_ms: i64) void {
    const due = nowMs() + wait_ms + 30;
    const cur = refresh_due.load(.acquire);
    if (cur != 0 and cur <= due) return;
    refresh_due.store(due, .release);
    host.onMainAfter(@intCast(wait_ms + 30), null, refreshCb);
}

/// `hist` (rows above the screen) belongs to the same moment as `text`; empty without a coloured screen.
const Screen = struct { text: []u8, colour: bool, hist: []const u8 = "" };

/// The phone's text for a tab. Server thread. With a dump: normalised (costly, no lock held) and kept per tab. Without one because
/// it was held back: the last coloured screen plus a trailing refresh. Plain text only when no coloured one exists, and then
/// `colour` is false so the phone says so. The history is copied only for `want_hist`.
fn screenText(a: std.mem.Allocator, uid: u64, tab: u64, raw: types.RawScreen, want_hist: bool) Screen {
    const plain = a.dupe(u8, raw.plain) catch return .{ .text = &.{}, .colour = false };
    if (raw.vt) |vt| {
        style_mu.lock();
        styleSlot(uid, tab).cost_ms = raw.dump_ms;
        style_mu.unlock();
        const pal = ansi.fullPalette(&raw.theme);
        const res = ansi.viewport(a, vt, raw.plain, &pal) catch null;
        style_mu.lock();
        defer style_mu.unlock();
        const e = styleSlot(uid, tab);
        e.booked_ms = 0;
        dropStyled(e);
        e.plain_hash = raw.hash;
        if (res) |r| {
            if (gpa.dupe(u8, r.hist)) |hist| {
                e.styled = gpa.dupe(u8, r.screen) catch null;
                if (e.styled != null) e.hist = hist else gpa.free(hist);
            } else |_| {}
            e.failed = e.styled == null;
            e.warned = false;
            return .{ .text = r.screen, .colour = true, .hist = r.hist };
        }
        // Not retried until this tab's screen changes (planDump offers the hash as `skip`).
        e.failed = true;
        if (!e.warned) {
            e.warned = true;
            host.log("colours: the dump did not match the screen; the phone shows plain text for this tab");
        }
        return .{ .text = plain, .colour = false };
    }
    if (raw.tried) {
        // The dump was asked for and Ghostty gave none: not retried for this screen either.
        style_mu.lock();
        defer style_mu.unlock();
        const e = styleSlot(uid, tab);
        e.booked_ms = 0;
        dropStyled(e);
        e.plain_hash = raw.hash;
        e.failed = true;
        return .{ .text = plain, .colour = false };
    }
    style_mu.lock();
    const e = styleSlot(uid, tab);
    if (raw.same) unbook(e);
    const cached = if (e.styled) |st| a.dupe(u8, st) catch null else null;
    const hist: []const u8 = if (want_hist) a.dupe(u8, e.hist) catch "" else "";
    const exact = raw.same or (e.plain_hash == raw.hash and e.styled != null);
    const wait = gapOf(e) - (nowMs() - e.last_ms);
    style_mu.unlock();
    if (cached) |c| {
        // Held back by the gap: the last coloured screen now, and one refresh when the gap ends so the newest text is coloured too.
        if (!exact) scheduleRefresh(@max(0, wait));
        return .{ .text = c, .colour = true, .hist = hist };
    }
    if (!raw.same) scheduleRefresh(@max(0, wait));
    return .{ .text = plain, .colour = false };
}

const Frame = struct { key: [24]u8, key_len: u8, json: []u8, hash: u64 };

const Push = struct {
    keys: [16][24]u8 = undefined,
    key_lens: [16]u8 = @splat(0),
    nkeys: usize = 0,
    sessions: []u8 = &.{},
    sessions_hash: u64 = 0,
    frames: [16]Frame = undefined,
    nframes: usize = 0,
    // What the main thread read for each key (strings from `gpa`); the frames are built from them off the main thread.
    raws: [16]?types.RawScreen = @splat(null),
    uids: [16]u64 = undefined,
    tabs: [16]u64 = undefined,
    states: [16]types.State = undefined,
};

fn freeRaw(r: types.RawScreen) void {
    gpa.free(r.plain);
    if (r.vt) |v| gpa.free(v);
}

fn pushCollect(p: *Push) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = host.collect(a, true);
    var o = proto.Out.init(gpa);
    defer o.deinit();
    o.raw("{\"t\":\"sessions\",\"sessions\":") catch return;
    types.writeRows(&o, rows) catch return;
    o.raw("}") catch return;
    p.sessions = gpa.dupe(u8, o.bytes()) catch return;
    p.sessions_hash = std.hash.Wyhash.hash(1, p.sessions);
    for (p.keys[0..p.nkeys], p.key_lens[0..p.nkeys]) |k, kl| {
        const key = k[0..kl];
        const pk = types.parseKey(key) orelse continue;
        const row = for (rows) |*r| {
            if (r.uid == pk.uid and r.tab == pk.tab) break r;
        } else continue;
        const idx = for (p.keys[0..p.nkeys], 0..) |kk, x| {
            if (std.mem.eql(u8, kk[0..p.key_lens[x]], key)) break x;
        } else continue;
        const plan = planDump(pk.uid, pk.tab);
        p.raws[idx] = host.screenRaw(gpa, pk.uid, pk.tab, plan.want, plan.skip);
        p.uids[idx] = pk.uid;
        p.tabs[idx] = pk.tab;
        p.states[idx] = row.state;
    }
    pruneStyle(rows);
}

/// Off the main thread: the frames for the screens `pushCollect` read.
fn pushFrames(p: *Push) void {
    for (p.keys[0..p.nkeys], p.key_lens[0..p.nkeys], 0..) |k, kl, idx| {
        const raw = p.raws[idx] orelse continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const scr = screenText(arena.allocator(), p.uids[idx], p.tabs[idx], raw, false);
        var fo = proto.Out.init(gpa);
        defer fo.deinit();
        fo.raw("{\"t\":\"screen\",\"key\":") catch continue;
        fo.str(k[0..kl]) catch continue;
        fo.raw(",\"state\":") catch continue;
        fo.str(types.stateName(p.states[idx])) catch continue;
        fo.raw(",\"col\":") catch continue;
        fo.boolean(scr.colour) catch continue;
        writeGrid(&fo, &raw) catch continue;
        fo.raw(",\"text\":") catch continue;
        fo.str(scr.text) catch continue;
        fo.raw("}") catch continue;
        const js = gpa.dupe(u8, fo.bytes()) catch continue;
        p.frames[p.nframes] = .{ .key = k, .key_len = kl, .json = js, .hash = std.hash.Wyhash.hash(2, js) };
        p.nframes += 1;
    }
}

fn pushUpdates(my_gen: u32) void {
    var p = Push{};
    mu.lock();
    for (clients) |c| {
        if (!c.used or c.sub_len == 0) continue;
        var dup = false;
        for (p.keys[0..p.nkeys], p.key_lens[0..p.nkeys]) |k, kl| dup = dup or std.mem.eql(u8, k[0..kl], c.sub[0..c.sub_len]);
        if (!dup and p.nkeys < p.keys.len) {
            p.keys[p.nkeys] = c.sub;
            p.key_lens[p.nkeys] = c.sub_len;
            p.nkeys += 1;
        }
    }
    const any = hub_n.load(.acquire) > 0;
    mu.unlock();
    if (!any) return;
    hop(Push, &p, pushCollect);
    defer {
        gpa.free(p.sessions);
        for (p.frames[0..p.nframes]) |f| gpa.free(f.json);
    }
    defer for (p.raws) |r| if (r) |rr| freeRaw(rr);
    pushFrames(&p);
    if (p.sessions.len == 0 or gen.load(.acquire) != my_gen) return;
    // Under `mu` only a copy of each phone's state and a duplicate of its socket is taken; the frames are written after `mu`
    // is released, so a stalled phone can never hold up the main thread (which takes `mu`).
    const Target = struct { idx: usize, seq: u32, fd: c_int, sub: [24]u8, sub_len: u8, last_sessions: u64, last_screen: u64, new_sessions: u64, new_screen: u64 };
    var targets: [16]Target = undefined;
    var nt: usize = 0;
    const lim = limits();
    const now = nowS();
    mu.lock();
    for (&clients, 0..) |*c, i| {
        if (!c.used) continue;
        // A device that was revoked or expired is cut off here, before anything is sent.
        const d = store.find(&c.dev);
        if (d == null or now - d.?.last_seen > lim.idle_s or now - d.?.created > lim.abs_s) {
            _ = sys.shutdown(c.fd, sys.SHUT_RDWR);
            continue;
        }
        const dfd = sys.dup(c.fd);
        if (dfd < 0) continue;
        targets[nt] = .{ .idx = i, .seq = c.seq, .fd = dfd, .sub = c.sub, .sub_len = c.sub_len, .last_sessions = c.last_sessions, .last_screen = c.last_screen, .new_sessions = c.last_sessions, .new_screen = c.last_screen };
        nt += 1;
    }
    mu.unlock();
    for (targets[0..nt]) |*t| {
        defer _ = sys.close(t.fd);
        if (t.last_sessions != p.sessions_hash) {
            if (wsSend(t.fd, .text, p.sessions)) t.new_sessions = p.sessions_hash else {
                _ = sys.shutdown(t.fd, sys.SHUT_RDWR);
                continue;
            }
        }
        if (t.sub_len == 0) continue;
        for (p.frames[0..p.nframes]) |f| {
            if (!std.mem.eql(u8, f.key[0..f.key_len], t.sub[0..t.sub_len])) continue;
            if (t.last_screen == f.hash) break;
            if (wsSend(t.fd, .text, f.json)) t.new_screen = f.hash else _ = sys.shutdown(t.fd, sys.SHUT_RDWR);
            break;
        }
    }
    mu.lock();
    defer mu.unlock();
    for (targets[0..nt]) |t| {
        const c = &clients[t.idx];
        if (!c.used or c.seq != t.seq) continue;
        c.last_sessions = t.new_sessions;
        // A new subscription (which resets the screen hash) is not overwritten by the older frame.
        if (c.sub_len == t.sub_len and std.mem.eql(u8, c.sub[0..c.sub_len], t.sub[0..t.sub_len])) c.last_screen = t.new_screen;
    }
}

/// The pump is never joined: it may be waiting for the main thread (inside `hop`) while the main thread stops the server.
/// It owns the read end of its pipe, ends when `gen` moves on, and closes the pipe itself.
fn pumpMain(my_gen: u32, rfd: c_int) void {
    var junk: [64]u8 = undefined;
    defer _ = sys.close(rfd);
    while (gen.load(.acquire) == my_gen) {
        var pfd = [_]sys.PollFd{.{ .fd = rfd, .events = sys.POLLIN, .revents = 0 }};
        const r = sys.poll(&pfd, 1, -1);
        if (r <= 0) continue;
        if (sys.read(rfd, &junk, junk.len) <= 0) break;
        if (gen.load(.acquire) != my_gen) break;
        // Debounce a burst of output into one read of the screens.
        _ = sys.usleep(120_000);
        dirty.store(false, .release);
        pushUpdates(my_gen);
    }
}

// Start and stop (main thread)

/// Brings the server in line with the settings. Called at launch and after every settings reload.
pub fn sync() void {
    const want = cfg().remote_enabled and !host.test_mode;
    if (running and (!want or cur_port != configuredPort())) stop();
    if (!running and want) {
        start();
        if (!running) refreshTailscale();
    }
    if (!want) tsReset();
    updateChip();
}

fn setBindError(msg: []const u8) void {
    bind_failed = true;
    const n = @min(msg.len, bind_err.len);
    @memcpy(bind_err[0..n], msg[0..n]);
    bind_err_len = n;
}

fn start() void {
    bind_failed = false;
    bind_err_len = 0;
    ts_mu.lock();
    ts_probe.checked = false;
    ts_mu.unlock();
    const port = configuredPort();
    loadStore();
    const fd = sys.socket(sys.AF_INET, sys.SOCK_STREAM, 0);
    if (fd < 0) return setBindError("could not create a socket");
    const one: c_int = 1;
    _ = sys.setsockopt(fd, sys.SOL_SOCKET, sys.SO_REUSEADDR, &one, @sizeOf(c_int));
    sys.noSigPipe(fd);
    const addr = sys.loopback(port);
    if (sys.bind(fd, &addr, @sizeOf(sys.SockAddrIn)) != 0) {
        _ = sys.close(fd);
        var b: [96]u8 = undefined;
        return setBindError(std.fmt.bufPrint(&b, "port {d} is busy (another MeowTerm or program uses it)", .{port}) catch "port is busy");
    }
    if (sys.listen(fd, 32) != 0 or sys.pipe(&stop_pipe) != 0 or sys.pipe(&pump_pipe) != 0) {
        _ = sys.close(fd);
        return setBindError("could not listen");
    }
    stopping.store(false, .release);
    dirty.store(false, .release);
    pump_w.store(pump_pipe[1], .release);
    listen_fd = fd;
    cur_port = port;
    accept_thread = std.Thread.spawn(.{}, acceptMain, .{}) catch {
        _ = sys.close(fd);
        listen_fd = -1;
        return setBindError("could not start the server thread");
    };
    if (std.Thread.spawn(.{}, pumpMain, .{ gen.load(.acquire), pump_pipe[0] })) |t| t.detach() else |_| {}
    running = true;
    host.setOutputHook(noteOutput);
    logf("remote: listening on 127.0.0.1:{d}", .{port});
    refreshTailscale();
}

/// The remote went off: no Tailscale command keeps running and the next Turn on starts from "checking".
fn tsReset() void {
    tsCancel();
    ts_mu.lock();
    ts_serve_job = .none;
    ts_serve_assumed = false;
    ts_probe.checked = false;
    ts_signin_len = 0;
    ts_mu.unlock();
}

fn stop() void {
    host.setOutputHook(null);
    stopping.store(true, .release);
    _ = gen.fetchAdd(1, .acq_rel);
    if (stop_pipe[1] >= 0) _ = sys.write(stop_pipe[1], "x", 1);
    const pw = pump_w.swap(-1, .acq_rel);
    if (pw >= 0) _ = sys.write(pw, "x", 1);
    mu.lock();
    kickDevice("");
    mu.unlock();
    afterKick("mac");
    // The accept thread never waits for the main thread, so it can be joined. The pump ends by itself (see `pumpMain`).
    if (accept_thread) |t| t.join();
    accept_thread = null;
    if (listen_fd >= 0) _ = sys.close(listen_fd);
    listen_fd = -1;
    for ([_]*c_int{ &stop_pipe[0], &stop_pipe[1], &pump_pipe[1] }) |p| {
        if (p.* >= 0) _ = sys.close(p.*);
        p.* = -1;
    }
    pump_pipe[0] = -1;
    mu.lock();
    pairing.cancel();
    mu.unlock();
    running = false;
    logf("remote: stopped", .{});
}

fn acceptMain() void {
    while (!stopping.load(.acquire)) {
        var pfd = [_]sys.PollFd{
            .{ .fd = listen_fd, .events = sys.POLLIN, .revents = 0 },
            .{ .fd = stop_pipe[0], .events = sys.POLLIN, .revents = 0 },
        };
        const r = sys.poll(&pfd, 2, -1);
        if (r <= 0) continue;
        if (pfd[1].revents != 0) break;
        const fd = sys.accept(listen_fd, null, null);
        if (fd < 0) continue;
        sys.noSigPipe(fd);
        if (conns.load(.acquire) >= max_conns) {
            _ = sys.close(fd);
            continue;
        }
        _ = conns.fetchAdd(1, .acq_rel);
        const t = std.Thread.spawn(.{}, connMain, .{fd}) catch {
            _ = conns.fetchSub(1, .acq_rel);
            _ = sys.close(fd);
            continue;
        };
        t.detach();
    }
}

// Responses

fn respond(fd: c_int, code: u16, ctype: []const u8, body: []const u8, extra: []const u8) void {
    var head: [1600]u8 = undefined;
    const h = std.fmt.bufPrint(&head, "HTTP/1.1 {d} {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n{s}X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n{s}\r\n", .{ code, rh.statusText(code), ctype, body.len, if (std.mem.startsWith(u8, extra, "Cache-Control:")) "" else "Cache-Control: no-store\r\n", extra }) catch return;
    if (!sendAll(fd, h, false)) return;
    _ = sendAll(fd, body, false);
}

fn respondJson(fd: c_int, code: u16, o: *const proto.Out, extra: []const u8) void {
    respond(fd, code, "application/json; charset=utf-8", o.bytes(), extra);
}

fn jerr(fd: c_int, code: u16, msg: []const u8) void {
    var o = proto.Out.init(gpa);
    defer o.deinit();
    o.raw("{\"error\":") catch return;
    o.str(msg) catch return;
    o.raw("}") catch return;
    respondJson(fd, code, &o, "");
}

fn jok(fd: c_int) void {
    respond(fd, 200, "application/json", "{\"ok\":true}", "");
}

const page_headers = "Content-Security-Policy: default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' data:; manifest-src 'self'; connect-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\nX-Frame-Options: DENY\r\n";

// One connection

fn readHead(fd: c_int, buf: []u8, have: *usize) ?rh.Head {
    // The whole head must arrive within 15 s: a byte every 9 s no longer holds a connection for minutes.
    const deadline = nowS() + 15;
    while (true) {
        if (nowS() > deadline) return null;
        if (rh.parseHead(buf[0..have.*])) |h| return h else |e| switch (e) {
            error.Incomplete => {},
            else => return null,
        }
        if (have.* >= buf.len) return null;
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.poll(&pfd, 1, 10_000) <= 0) return null;
        const n = sys.read(fd, buf.ptr + have.*, buf.len - have.*);
        if (n <= 0) return null;
        have.* += @intCast(n);
    }
}

fn connMain(fd: c_int) void {
    defer {
        _ = sys.close(fd);
        _ = conns.fetchSub(1, .acq_rel);
    }
    var buf: [rh.max_head]u8 = undefined;
    var have: usize = 0;
    const h = readHead(fd, &buf, &have) orelse return respond(fd, 400, "text/plain", "bad request", "");
    if (!rm.hostAllowed(h.host)) return respond(fd, 403, "text/plain", "unknown host", "");
    route(fd, &h, buf[h.len..have]);
}

/// One key for every caller. The address of the caller cannot be told apart behind Tailscale Serve (every request comes from
/// 127.0.0.1) and `X-Forwarded-For` is whatever the client sent, so it is not trusted: a client could rotate it to dodge a limit
/// or aim a lock at someone else. The limits below are written so that a shared key cannot lock a phone that holds a valid cookie.
fn limiterKey(_: *const rh.Head) u64 {
    return rm.keyOf("loopback");
}

/// The device behind the cookie, or null. Updates last_seen. A valid cookie is never refused because of failures by others.
/// A failure is counted only for a cookie that names a live device with a wrong token (a guess); a revoked, expired or unknown
/// cookie (a phone that was kicked and still has its page open) counts for nothing.
fn authenticate(h: *const rh.Head) ?rm.Device {
    const now = nowS();
    const key = limiterKey(h);
    mu.lock();
    defer mu.unlock();
    const ck = rh.cookieValue(h.cookie, cookieName()) orelse return null;
    switch (store.check(ck, now, limits())) {
        .ok => |d| {
            if (now - d.last_seen >= 30) {
                d.last_seen = now;
                if (now - last_save > 300) saveLocked();
            }
            return d.*;
        },
        .none => {
            const dot = std.mem.indexOfScalar(u8, ck, '.') orelse return null;
            if (store.find(ck[0..dot]) != null) auth_limit.fail(key, now);
            return null;
        },
        .expired => |d| {
            const id = d.id;
            _ = store.revoke(&id);
            saveLocked();
            kickDevice(&id);
            return null;
        },
    }
}

/// Whether the device may type into the Mac, read live from the store (the flag can change after the cookie was checked).
fn devInput(id: []const u8) bool {
    mu.lock();
    defer mu.unlock();
    return if (store.find(id)) |d| d.input else false;
}

const read_only_msg = "read-only: turn Input on for this phone in MeowTerm Settings > Phone remote";

fn route(fd: c_int, h: *const rh.Head, body_have: []u8) void {
    const path = h.path;
    if (std.mem.eql(u8, path, "/") and h.is("GET")) return respond(fd, 200, "text/html; charset=utf-8", page_html, page_headers);
    if (std.mem.eql(u8, path, "/api/pair") and h.is("POST")) return pairHandler(fd, h, body_have);
    if (h.is("GET")) {
        if (std.mem.eql(u8, path, "/manifest.webmanifest")) return respond(fd, 200, "application/manifest+json", manifest_json, "");
        if (std.mem.eql(u8, path, "/apple-touch-icon.png")) return respond(fd, 200, "image/png", icon_180, "");
        if (std.mem.eql(u8, path, "/icon-192.png")) return respond(fd, 200, "image/png", icon_192, "");
        if (std.mem.eql(u8, path, "/icon-512.png")) return respond(fd, 200, "image/png", icon_512, "");
    }
    if (std.mem.eql(u8, path, "/favicon.ico")) return respond(fd, 204, "text/plain", "", "");
    // A proxied page may hold a ticket in its path instead of a cookie.
    if (std.mem.startsWith(u8, path, "/p/")) return proxyHandler(fd, h, body_have);
    const dev = authenticate(h) orelse {
        afterKick("expired"); // a phone that just expired may have had a question waiting
        return jerr(fd, 401, "not paired");
    };
    if (!h.is("GET") and !rm.originOk(h.origin, h.host)) return jerr(fd, 403, "bad origin");
    if (std.mem.eql(u8, path, "/ws")) {
        if (!h.upgrade_ws) return jerr(fd, 400, "websocket expected");
        if (!rm.originOk(h.origin, h.host)) return jerr(fd, 403, "bad origin");
        return wsHandler(fd, h, dev);
    }
    if (!std.mem.startsWith(u8, path, "/api/")) return jerr(fd, 404, "not found");
    apiHandler(fd, h, body_have, dev);
}

/// The request body: what came with the head plus the rest by Content-Length. Owned by the caller.
fn readBody(fd: c_int, h: *const rh.Head, have: []const u8, max: usize) ?[]u8 {
    if (h.content_length > max) return null;
    const deadline = nowS() + 15;
    const out = gpa.alloc(u8, h.content_length) catch return null;
    const n0 = @min(have.len, out.len);
    @memcpy(out[0..n0], have[0..n0]);
    var got = n0;
    while (got < out.len and nowS() <= deadline) {
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.poll(&pfd, 1, 10_000) <= 0) break;
        const n = sys.read(fd, out.ptr + got, out.len - got);
        if (n <= 0) break;
        got += @intCast(n);
    }
    if (got < out.len) {
        gpa.free(out);
        return null;
    }
    return out;
}

fn pairHandler(fd: c_int, h: *const rh.Head, have: []u8) void {
    if (!rm.originOk(h.origin, h.host)) return jerr(fd, 403, "bad origin");
    const body = readBody(fd, h, have, 4096) orelse return jerr(fd, 400, "bad body");
    defer gpa.free(body);
    const PairReq = struct { token: []const u8 = "", name: []const u8 = "" };
    const parsed = std.json.parseFromSlice(PairReq, gpa, body, .{ .ignore_unknown_fields = true }) catch return jerr(fd, 400, "bad json");
    defer parsed.deinit();
    const now = nowS();
    const key = limiterKey(h);
    mu.lock();
    if (!pair_limit.hit(key, now, 5, 60) or auth_limit.locked(key, now)) {
        mu.unlock();
        return jerr(fd, 429, "too many attempts, try again in a few minutes");
    }
    const t = std.mem.trim(u8, parsed.value.token, " \t\r\n");
    if (t.len != 2 * rm.pair_bytes or !pairing.redeem(t, now)) {
        auth_limit.fail(key, now);
        mu.unlock();
        audit("-", "pair-denied", "wrong or expired code");
        return jerr(fd, 401, "wrong or expired code");
    }
    var idb: [4]u8 = undefined;
    var tokb: [rm.token_bytes]u8 = undefined;
    randomBytes(&idb);
    randomBytes(&tokb);
    var tokhex: [2 * rm.token_bytes]u8 = undefined;
    _ = rm.hex(&tokhex, &tokb);
    const d = store.add(idb, parsed.value.name, &tokhex, now, !cfg().remote_readonly_default) orelse {
        mu.unlock();
        return jerr(fd, 409, "too many paired phones: revoke one on the Mac first");
    };
    const id = d.id;
    const name_copy = gpa.dupe(u8, d.nameText()) catch "";
    saveLocked();
    mu.unlock();
    audit(&id, "pair", name_copy);
    gpa.free(name_copy);
    updateChipSoon();
    var cookie: [256]u8 = undefined;
    const ck = std.fmt.bufPrint(&cookie, "Set-Cookie: {s}={s}.{s}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age={d}\r\n", .{ cookieName(), id, tokhex, @as(i64, cfg().remote_max_days) * 86400 }) catch return;
    var o = proto.Out.init(gpa);
    defer o.deinit();
    o.raw("{\"ok\":true,\"id\":") catch return;
    o.str(&id) catch return;
    o.raw("}") catch return;
    respondJson(fd, 200, &o, ck);
}

// API

fn apiHandler(fd: c_int, h: *const rh.Head, have: []u8, dev: rm.Device) void {
    const path = h.path;
    const is = std.mem.eql;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var o = proto.Out.init(gpa);
    defer o.deinit();
    const dev_id = dev.idText();

    if (is(u8, path, "/api/me") and h.is("GET")) {
        mu.lock();
        const cur = store.find(dev_id);
        const input = if (cur) |c| c.input else false;
        mu.unlock();
        o.raw("{\"device\":{\"id\":") catch return;
        o.str(dev_id) catch return;
        o.raw(",\"name\":") catch return;
        o.str(dev.nameText()) catch return;
        o.raw(",\"input\":") catch return;
        o.boolean(input) catch return;
        o.raw("},\"mac\":") catch return;
        var hb: [64]u8 = undefined;
        o.str(macName(&hb)) catch return;
        o.raw(",\"mac_approval\":") catch return;
        o.boolean(cfg().remote_mac_approval) catch return;
        o.raw(",\"bang_chips\":") catch return;
        o.boolean(cfg().remote_bang_chips) catch return;
        o.raw(",\"proxy\":") catch return;
        o.boolean(cfg().remote_proxy) catch return;
        o.raw(",\"artifacts\":") catch return;
        o.boolean(cfg().remote_artifacts) catch return;
        o.raw(",\"build\":") catch return;
        o.str(if (paths.dev) "dev" else "main") catch return;
        o.raw(",\"idle_hours\":") catch return;
        o.int(cfg().remote_idle_hours) catch return;
        o.raw(",\"max_days\":") catch return;
        o.int(cfg().remote_max_days) catch return;
        o.raw(",\"theme\":") catch return;
        hop(proto.Out, &o, themeRun);
        o.raw("}") catch return;
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/sessions") and h.is("GET")) {
        var s = SessionsJob{ .a = a };
        hop(SessionsJob, &s, sessionsRun);
        o.raw("{\"sessions\":") catch return;
        types.writeRows(&o, s.rows) catch return;
        o.raw("}") catch return;
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/new-options") and h.is("GET")) {
        o.raw("{\"agents\":[") catch return;
        var first = true;
        for ([_]types.Agent{ .claude, .codex, .kiro, .shell }) |ag| {
            if (!agentEnabled(ag)) continue;
            if (!first) o.raw(",") catch return;
            first = false;
            o.str(types.agentName(ag)) catch return;
        }
        o.raw("],\"folders\":") catch return;
        host.foldersJson(a, &o);
        o.raw("}") catch return;
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/session") and h.is("GET")) return sessionHandler(fd, h, a, &o);
    if (std.mem.startsWith(u8, path, "/api/logo/") and h.is("GET")) {
        const svg = logoSvg(path["/api/logo/".len..]) orelse return jerr(fd, 404, "no such logo");
        defer gpa.free(svg);
        // The marks never change inside a build: let the phone keep them (the cookie check above still guards every first fetch).
        return respond(fd, 200, "image/svg+xml", svg, "Cache-Control: private, max-age=86400\r\n");
    }
    if (is(u8, path, "/api/devices") and h.is("GET")) {
        mu.lock();
        o.raw("{\"devices\":[") catch {};
        var first = true;
        for (store.devs) |d| {
            if (!d.used) continue;
            if (!first) o.raw(",") catch {};
            first = false;
            o.raw("{\"id\":") catch {};
            o.str(d.idText()) catch {};
            o.raw(",\"name\":") catch {};
            o.str(d.nameText()) catch {};
            o.raw(",\"created\":") catch {};
            o.int(d.created) catch {};
            o.raw(",\"last_seen\":") catch {};
            o.int(d.last_seen) catch {};
            o.raw(",\"input\":") catch {};
            o.boolean(d.input) catch {};
            o.raw(",\"me\":") catch {};
            o.boolean(std.mem.eql(u8, d.idText(), dev_id)) catch {};
            o.raw("}") catch {};
        }
        mu.unlock();
        o.raw("]}") catch return;
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/audit") and h.is("GET")) {
        // The log holds every `!` command in full: a view-only phone does not read it.
        if (!devInput(dev_id)) return jerr(fd, 403, read_only_msg);
        o.raw("{\"lines\":") catch return;
        auditTail(a, &o) catch return;
        o.raw("}") catch return;
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/accounts") and h.is("GET")) {
        var j = AccountsJob{ .a = a, .o = &o };
        hop(AccountsJob, &j, accountsRun);
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/ports") and h.is("GET")) {
        if (!cfg().remote_proxy) return jerr(fd, 404, "local sites are off in Settings");
        const list = portsFresh(a);
        o.raw("{\"ports\":[") catch return;
        for (list, 0..) |p, i| {
            if (i > 0) o.raw(",") catch return;
            var kb: [48]u8 = undefined;
            o.raw("{\"key\":") catch return;
            o.str(types.keyText(&kb, p.uid, p.tab)) catch return;
            o.raw(",\"title\":") catch return;
            o.str(p.title[0..p.title_len]) catch return;
            o.raw(",\"port\":") catch return;
            o.int(p.port) catch return;
            o.raw(",\"name\":") catch return;
            o.str(p.name[0..p.name_len]) catch return;
            o.raw("}") catch return;
        }
        o.raw("]}") catch return;
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/artifacts") and h.is("GET")) {
        artifactsList(a, &o);
        if (o.bytes().len == 0) o.raw("{\"available\":false,\"reason\":\"The artifact index could not be read.\",\"items\":[]}") catch {};
        return respondJson(fd, 200, &o, "");
    }
    if (is(u8, path, "/api/artifact") and h.is("GET")) return artifactGet(fd, h, a);

    // Everything below changes something: POST with a JSON body.
    if (!h.is("POST")) return jerr(fd, 405, "method not allowed");
    const body = readBody(fd, h, have, 16 * 1024) orelse return jerr(fd, 400, "bad body");
    defer gpa.free(body);
    postHandler(fd, path, body, dev);
}

fn themeRun(o: *proto.Out) void {
    host.themeJson(o);
}

const SessionsJob = struct { a: std.mem.Allocator, rows: []types.Row = &.{} };

fn sessionsRun(j: *SessionsJob) void {
    j.rows = host.collect(j.a, true);
}

const ViewJob = struct { uid: u64, tab: u64, row: ?types.Row = null, raw: ?types.RawScreen = null };

fn viewRun(j: *ViewJob) void {
    j.row = host.rowFor(j.uid, j.tab, true);
    if (j.row == null) return;
    const plan = planDump(j.uid, j.tab);
    j.raw = host.screenRaw(gpa, j.uid, j.tab, plan.want, plan.skip);
}

/// A mark for the phone. The Mac draws Kiro and Codex in white on a coloured tile, so `currentColor` becomes white; Claude keeps
/// its own orange. Caller frees.
fn logoSvg(name: []const u8) ?[]u8 {
    const src = if (std.mem.eql(u8, name, "claude.svg")) logo_claude else if (std.mem.eql(u8, name, "kiro.svg")) logo_kiro else if (std.mem.eql(u8, name, "codex.svg")) logo_codex else return null;
    const n = std.mem.replacementSize(u8, src, "currentColor", "#ffffff");
    const out = gpa.alloc(u8, n) catch return null;
    _ = std.mem.replace(u8, src, "currentColor", "#ffffff", out);
    return out;
}

fn queryValue(query: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        if (std.mem.eql(u8, kv[0..eq], name)) return kv[eq + 1 ..];
    }
    return null;
}

/// How the phone scrolls this tab (`wheel`: the program does it), and the width at which the Mac wraps a line.
fn writeGrid(o: *proto.Out, raw: *const types.RawScreen) !void {
    try o.raw(",\"wheel\":");
    try o.boolean(raw.mouse);
    try o.raw(",\"cols\":");
    try o.int(raw.cols);
}

/// Rows above the screen sent with it; the phone asks for all of them (`rows=0`) when the reader gets near the top.
const hist_rows = 200;

fn sessionHandler(fd: c_int, h: *const rh.Head, a: std.mem.Allocator, o: *proto.Out) void {
    const key = queryValue(h.query, "key") orelse return jerr(fd, 400, "key missing");
    const pk = types.parseKey(key) orelse return jerr(fd, 400, "bad key");
    const rows = if (queryValue(h.query, "rows")) |v| std.fmt.parseInt(usize, v, 10) catch return jerr(fd, 400, "bad rows") else hist_rows;
    var j = ViewJob{ .uid = pk.uid, .tab = pk.tab };
    hop(ViewJob, &j, viewRun);
    const row = j.row orelse return jerr(fd, 404, "no such session");
    const raw = j.raw orelse return jerr(fd, 404, "no such session");
    defer freeRaw(raw);
    const scr = screenText(a, pk.uid, pk.tab, raw, true);
    const all: []const u8 = if (raw.mouse) "" else scr.hist;
    const hist = ansi.lastRows(all, rows);
    o.raw("{\"session\":") catch return;
    types.writeRow(o, &row) catch return;
    o.raw(",\"screen\":") catch return;
    o.str(scr.text) catch return;
    o.raw(",\"col\":") catch return;
    o.boolean(scr.colour) catch return;
    writeGrid(o, &raw) catch return;
    o.raw(",\"hist\":") catch return;
    o.str(hist) catch return;
    o.raw(",\"more\":") catch return;
    o.boolean(hist.len < all.len) catch return;
    o.raw(",\"theme\":") catch return;
    ansi.writeThemeJson(o, &raw.theme) catch return;
    o.raw(",\"chips\":") catch return;
    // The chip finder reads text, not colours.
    chipsJson(a, o, &row, ansi.strip(a, scr.text) catch "");
    o.raw("}") catch return;
    respondJson(fd, 200, o, "");
}

// `!` suggestions: the assistant's text since the last user message (Claude transcripts), else the screen.

fn chipsJson(a: std.mem.Allocator, o: *proto.Out, row: *const types.Row, screen: []const u8) void {
    o.raw("[") catch return;
    defer o.raw("]") catch {};
    if (!cfg().remote_bang_chips or row.agent == .shell) return;
    var chips: [rm.max_chips]rm.Chip = undefined;
    var n: usize = 0;
    if (row.agent == .claude and row.transcript_len > 0) {
        if (lastTurnText(a, row.transcriptText())) |t| n = rm.detect(t, &chips);
    } else {
        n = rm.detect(screen, &chips);
    }
    for (chips[0..n], 0..) |*c, i| {
        if (i > 0) o.raw(",") catch return;
        o.raw("{\"cmd\":") catch return;
        o.str(c.text()) catch return;
        o.raw(",\"risk\":") catch return;
        o.boolean(c.risk) catch return;
        o.raw("}") catch return;
    }
}

/// The assistant's text parts after the last user message, from the tail of a Claude transcript (read-only).
pub fn lastTurnText(a: std.mem.Allocator, path: []const u8) ?[]const u8 {
    var pz: [720]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&pz, "{s}", .{path}, 0) catch return null;
    const tail = tailFile(a, p, 256 * 1024) orelse return null;
    var turn: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, tail, '\n');
    _ = lines.next(); // may be cut in the middle
    while (lines.next()) |line| {
        const is_user = std.mem.indexOf(u8, line, "\"type\":\"user\"") != null;
        const is_asst = std.mem.indexOf(u8, line, "\"type\":\"assistant\"") != null;
        if (!is_user and !is_asst) continue;
        const text = chattext.messageText(a, .claude, line) orelse continue;
        if (is_user) {
            turn.clearRetainingCapacity();
        } else {
            turn.appendSlice(a, text) catch return null;
            turn.append(a, '\n') catch return null;
        }
    }
    return if (turn.items.len == 0) null else turn.items;
}

// Accounts (view only)

const AccountsJob = struct { a: std.mem.Allocator, o: *proto.Out };

fn accountsRun(j: *AccountsJob) void {
    host.accountsJson(j.a, j.o);
}

extern "c" fn gethostname(name: [*]u8, len: usize) c_int;

/// The Mac's name for the phone's header: the host name without a trailing ".local".
fn macName(buf: []u8) []const u8 {
    if (gethostname(buf.ptr, buf.len - 1) != 0) return "Mac";
    buf[buf.len - 1] = 0;
    var n = std.mem.indexOfScalar(u8, buf, 0) orelse buf.len - 1;
    if (std.mem.endsWith(u8, buf[0..n], ".local")) n -= 6;
    return if (n == 0) "Mac" else buf[0..n];
}

fn agentEnabled(a: types.Agent) bool {
    return switch (a) {
        .shell => true,
        .claude => cfg().agent_enabled_claude,
        .kiro => cfg().agent_enabled_kiro,
        .codex => cfg().agent_enabled_codex,
    };
}

const Resolve = struct {
    in: [512]u8 = undefined,
    in_len: usize = 0,
    out: [1024]u8 = undefined,
    out_len: usize = 0,
    ok: bool = false,
    is_dir: bool = false,
    /// 0 running, 1 finished (the waiter frees), 2 given up on (the thread frees).
    state: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
};

fn resolveMain(j: *Resolve) void {
    var zin: [513]u8 = undefined;
    @memcpy(zin[0..j.in_len], j.in[0..j.in_len]);
    zin[j.in_len] = 0;
    const got = realpath(@ptrCast(&zin), &j.out);
    if (got != null) {
        j.out_len = std.mem.indexOfScalar(u8, &j.out, 0) orelse 0;
        j.ok = j.out_len > 0 and j.out[0] == '/';
        if (j.ok) {
            j.out[j.out_len] = 0;
            // The real name can differ from the one sent (a symlink): it must be clean text too, as it reaches the tab title.
            j.is_dir = rm.printable(j.out[0..j.out_len]) and sys.isDir(@ptrCast(&j.out));
        }
    }
    if (j.state.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) gpa.destroy(j);
}

pub const NewCheck = union(enum) { ok: []const u8, err: []const u8 };

/// Checks a new-session request. The agent must be a known, enabled one. The folder must be an absolute path that, with every
/// symlink and `..` resolved by the Mac (`realpath`), is an existing directory; the resolved path is what is returned and used.
/// It is never put through a shell. A stat on a dead network mount can hang, so the lookup runs in a short-lived thread that is
/// waited for at most 2 s. `buf` holds the resolved path.
pub fn checkNewSession(agent: []const u8, folder: []const u8, buf: *[1024]u8) NewCheck {
    const ag = std.meta.stringToEnum(types.Agent, agent) orelse return .{ .err = "unknown agent" };
    if (!agentEnabled(ag)) return .{ .err = "that agent is turned off on the Mac" };
    if (folder.len == 0 or folder.len > 500 or folder[0] != '/' or !rm.printable(folder)) return .{ .err = "folder must be an absolute path" };
    const j = gpa.create(Resolve) catch return .{ .err = "out of memory" };
    j.* = .{};
    @memcpy(j.in[0..folder.len], folder);
    j.in_len = folder.len;
    const t = std.Thread.spawn(.{}, resolveMain, .{j}) catch {
        gpa.destroy(j);
        return .{ .err = "could not look at the folder" };
    };
    // shortcut: a lookup that hangs (a dead network mount) leaves this detached thread until the kernel call returns; the 30 per
    // minute limit before the check bounds how many. Cancel would need a separate process.
    t.detach();
    var waited: u32 = 0;
    while (j.state.load(.acquire) == 0 and waited < 2000) : (waited += 2) _ = sys.usleep(2000);
    if (j.state.cmpxchgStrong(0, 2, .acq_rel, .acquire) == null) return .{ .err = "the Mac took too long to look at that folder" };
    defer gpa.destroy(j);
    if (!j.ok or !j.is_dir) return .{ .err = "that folder does not exist on the Mac" };
    @memcpy(buf[0..j.out_len], j.out[0..j.out_len]);
    return .{ .ok = buf[0..j.out_len] };
}

const NewJob = struct { agent: types.Agent, folder: []const u8, ok: bool = false };

fn newRun(j: *NewJob) void {
    j.ok = host.newSession(j.agent, j.folder);
}

// Changes

const Req = struct {
    agent: []const u8 = "",
    folder: []const u8 = "",
    key: []const u8 = "",
    text: []const u8 = "",
    cmd: []const u8 = "",
    name: []const u8 = "",
    id: []const u8 = "",
    port: u32 = 0,
    lines: i32 = 0,
    enter: bool = true,
    allow: bool = false,
    /// A numbered answer, 1 to 9; 0 is Allow or Deny.
    pick: u8 = 0,
    /// The question as the phone showed it (`Row.approvalText`).
    asked: []const u8 = "",
};

const TypeJob = struct { uid: u64, tab: u64, text: []const u8 = "", enter: bool = false, key: ?types.Key = null, allow: bool = false, pick: u8 = 0, asked: []const u8 = "", lines: i32 = 0, mode: enum { text, key, approve, wheel } = .text, no_shell: bool = false, shell: bool = false, ok: bool = false, answer: types.Answer = .ok };

fn typeRun(j: *TypeJob) void {
    // The shell check and the typing happen in this one main-thread call, so a tab cannot change between them.
    if (j.no_shell) if (host.rowFor(j.uid, j.tab, false)) |row| if (row.agent == .shell) {
        j.shell = true;
        return;
    };
    switch (j.mode) {
        .text => j.ok = host.typeInto(j.uid, j.tab, j.text, j.enter),
        .key => j.ok = host.pressKey(j.uid, j.tab, j.key.?),
        .wheel => j.ok = host.wheel(j.uid, j.tab, j.lines),
        .approve => {
            j.answer = host.answerApproval(j.uid, j.tab, j.allow, j.pick, j.asked);
            j.ok = j.answer == .ok;
        },
    }
}

fn postHandler(fd: c_int, path: []const u8, body: []const u8, dev: rm.Device) void {
    const is = std.mem.eql;
    const parsed = std.json.parseFromSlice(Req, gpa, body, .{ .ignore_unknown_fields = true }) catch return jerr(fd, 400, "bad json");
    defer parsed.deinit();
    const r = parsed.value;
    const dev_id = dev.idText();
    const now = nowS();

    if (is(u8, path, "/api/logout")) {
        mu.lock();
        _ = store.revoke(dev_id);
        saveLocked();
        kickDevice(dev_id);
        mu.unlock();
        afterKick(dev_id);
        audit(dev_id, "logout", "");
        updateChipSoon();
        var cb: [160]u8 = undefined;
        const clear = std.fmt.bufPrint(&cb, "Set-Cookie: {s}=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0\r\n", .{cookieName()}) catch return;
        return respond(fd, 200, "application/json", "{\"ok\":true}", clear);
    }
    if (is(u8, path, "/api/devices/revoke")) {
        // Another phone is revoked only by a phone that has Input on (or on the Mac); a view-only phone can only sign itself out.
        if (!std.mem.eql(u8, r.id, dev_id) and !devInput(dev_id)) return jerr(fd, 403, read_only_msg);
        mu.lock();
        const ok = store.revoke(r.id);
        if (ok) {
            saveLocked();
            kickDevice(r.id);
        }
        mu.unlock();
        if (!ok) return jerr(fd, 404, "no such device");
        afterKick(dev_id);
        audit(dev_id, "revoke", r.id);
        updateChipSoon();
        return jok(fd);
    }
    if (is(u8, path, "/api/proxy-ticket")) {
        if (!cfg().remote_proxy) return jerr(fd, 404, "local sites are off in Settings");
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const port: u16 = std.math.cast(u16, r.port) orelse return jerr(fd, 400, "bad port");
        if (!portOpen(arena.allocator(), port)) return jerr(fd, 404, "that port is not open in one of your tabs");
        var tb: [16]u8 = undefined;
        randomBytes(&tb);
        var th: [32]u8 = undefined;
        _ = rm.hex(&th, &tb);
        mu.lock();
        var slot: *Ticket = &tickets[0];
        for (&tickets) |*t| {
            if (!t.used or t.expires < now) {
                slot = t;
                break;
            }
            if (t.expires < slot.expires) slot = t;
        }
        slot.* = .{ .used = true, .port = port, .expires = now + 30 * 60, .ticket = th, .dev = dev.id };
        mu.unlock();
        audit(dev_id, "open-site", "port");
        var o = proto.Out.init(gpa);
        defer o.deinit();
        o.raw("{\"url\":\"/p/") catch return;
        o.int(port) catch return;
        o.raw("/~") catch return;
        o.raw(&th) catch return;
        o.raw("/\"}") catch return;
        return respondJson(fd, 200, &o, "");
    }

    // The rest types into the Mac: the device must have Input on. The stored flag can have changed since the cookie was checked.
    if (!devInput(dev_id)) return jerr(fd, 403, read_only_msg);
    if (is(u8, path, "/api/bang-status")) return bangStatus(fd, r.id, dev.id);
    if (is(u8, path, "/api/new-session")) {
        mu.lock();
        const allowed = send_limit.hit(rm.keyOf(dev_id) +% 7, now, 30, 60);
        mu.unlock();
        if (!allowed) return jerr(fd, 429, "slow down: too many requests");
        var rb: [1024]u8 = undefined;
        const folder = switch (checkNewSession(r.agent, r.folder, &rb)) {
            .ok => |f| f,
            .err => |why| return jerr(fd, 400, why),
        };
        // Only valid requests open tabs, so only they count against the tight limit.
        mu.lock();
        const may_open = send_limit.hit(rm.keyOf(dev_id) +% 8, now, 6, 60);
        mu.unlock();
        if (!may_open) return jerr(fd, 429, "slow down: 6 new sessions per minute");
        var j = NewJob{ .agent = std.meta.stringToEnum(types.Agent, r.agent).?, .folder = folder };
        hop(NewJob, &j, newRun);
        audit(dev_id, "new-session", r.agent);
        kick();
        if (!j.ok) return jerr(fd, 500, "the Mac could not open the tab");
        // The resolved folder, so the phone finds the new tab by the path the Mac shows.
        var ro = proto.Out.init(gpa);
        defer ro.deinit();
        // The tab is open: answer even when the reply cannot be built (out of memory), without the folder.
        ro.raw("{\"ok\":true,\"folder\":") catch return jok(fd);
        ro.str(folder) catch return jok(fd);
        ro.raw("}") catch return jok(fd);
        return respondJson(fd, 200, &ro, "");
    }
    const pk = types.parseKey(r.key) orelse return jerr(fd, 400, "bad key");
    if (is(u8, path, "/api/wheel")) {
        mu.lock();
        const may = send_limit.hit(rm.keyOf(dev_id) +% 9, now, 600, 60);
        mu.unlock();
        if (!may) return jerr(fd, 429, "slow down: too much scrolling");
        if (r.lines == 0) return jerr(fd, 400, "lines missing");
        var j = TypeJob{ .uid = pk.uid, .tab = pk.tab, .mode = .wheel, .lines = std.math.clamp(r.lines, -10, 10) };
        hop(TypeJob, &j, typeRun);
        // Not in the audit log: a swipe is many of these and would push the entries that matter out of it.
        return if (j.ok) jok(fd) else jerr(fd, 409, "this tab does not scroll that way now");
    }
    const is_key = is(u8, path, "/api/key") or is(u8, path, "/api/approve");
    mu.lock();
    const allowed = send_limit.hit(rm.keyOf(dev_id) +% @as(u64, @intFromBool(is_key)), now, if (is_key) 240 else 20, 60);
    mu.unlock();
    if (!allowed) return jerr(fd, 429, if (is_key) "slow down: too many keys" else "slow down: 20 inputs per minute");

    if (is(u8, path, "/api/send")) {
        if (r.text.len == 0 or r.text.len > 4000 or !rm.printable(r.text)) return jerr(fd, 400, "one line of text, no control characters");
        // Text is typed exactly as sent. Only with the (advanced) Mac-approval setting on is a `!` line held back for the command sheet.
        if (r.text[0] == '!' and cfg().remote_mac_approval) return jerr(fd, 400, "use the command sheet for ! lines");
        var j = TypeJob{ .uid = pk.uid, .tab = pk.tab, .text = r.text, .enter = r.enter, .no_shell = cfg().remote_mac_approval };
        hop(TypeJob, &j, typeRun);
        if (j.shell) return jerr(fd, 400, "this tab is a shell: use the command sheet");
        audit(dev_id, "text", lenText(r.text.len));
        kick();
        return if (j.ok) jok(fd) else jerr(fd, 404, "no such pane");
    }
    if (is(u8, path, "/api/key")) {
        const k = types.keyByName(r.name) orelse return jerr(fd, 400, "unknown key");
        // With Mac approval on, Return (or Tab) on a shell tab would run or complete whatever is on the prompt with no question
        // on the Mac: lines for a shell then go through the command sheet only. With approval off keys go straight through.
        var j = TypeJob{ .uid = pk.uid, .tab = pk.tab, .mode = .key, .key = k, .no_shell = cfg().remote_mac_approval and (k == .enter or k == .tab) };
        hop(TypeJob, &j, typeRun);
        if (j.shell) return jerr(fd, 400, "this tab is a shell: use the command sheet");
        audit(dev_id, "key", r.name);
        kick();
        return if (j.ok) jok(fd) else jerr(fd, 404, "no such pane");
    }
    if (is(u8, path, "/api/approve")) {
        if (r.pick > 9) return jerr(fd, 400, "no such answer");
        // A page from before an update does not say which question it answers.
        if (r.asked.len == 0) return jerr(fd, 409, "reload this page, then answer again");
        var j = TypeJob{ .uid = pk.uid, .tab = pk.tab, .mode = .approve, .allow = r.allow, .pick = r.pick, .asked = r.asked };
        hop(TypeJob, &j, typeRun);
        audit(dev_id, if (r.pick > 0) "answer" else if (r.allow) "approve" else "deny", if (j.ok) "sent" else @tagName(j.answer));
        kick();
        if (j.ok) return jok(fd);
        return jerr(fd, 409, switch (j.answer) {
            .not_waiting => "that question is gone or has changed",
            .unsupported => "this agent's prompt cannot be answered from the phone",
            else => "no such session",
        });
    }
    if (is(u8, path, "/api/bang")) return bangPost(fd, pk.uid, pk.tab, r.cmd, dev);
    jerr(fd, 404, "not found");
}

fn lenText(n: usize) []const u8 {
    return switch (n) {
        0...20 => "len<=20",
        21...200 => "len<=200",
        else => "len>200",
    };
}

const RowJob = struct { uid: u64, tab: u64, row: ?types.Row = null };

fn rowRun(j: *RowJob) void {
    j.row = host.rowFor(j.uid, j.tab, false);
}

// `!` commands: typed at once, or only after the Mac says yes when the advanced Mac-approval setting is on.

pub const BangState = enum { free, waiting, sent, denied, timeout, failed };

pub const Bang = struct {
    state: BangState = .free,
    id: u32 = 0,
    uid: u64 = 0,
    tab: u64 = 0,
    cmd: [rm.max_cmd]u8 = undefined,
    cmd_len: u16 = 0,
    dev: [8]u8 = @splat('0'),
    dev_name: [40]u8 = undefined,
    dev_name_len: u8 = 0,
    title: [64]u8 = undefined,
    title_len: u8 = 0,
    prefix: bool = true,
    danger: bool = false,
    created: i64 = 0,

    pub fn cmdText(self: *const Bang) []const u8 {
        return self.cmd[0..self.cmd_len];
    }
    pub fn deviceName(self: *const Bang) []const u8 {
        return self.dev_name[0..self.dev_name_len];
    }
    pub fn titleText(self: *const Bang) []const u8 {
        return self.title[0..self.title_len];
    }
};

var bangs: [8]Bang = @splat(.{});
var bang_next: u32 = 1;

fn bangPost(fd: c_int, uid: u64, tab: u64, cmd_in: []const u8, dev: rm.Device) void {
    var cmd = std.mem.trim(u8, cmd_in, " \t");
    if (std.mem.startsWith(u8, cmd, "!")) cmd = std.mem.trim(u8, cmd[1..], " \t");
    if (cmd.len == 0 or cmd.len > rm.max_cmd or !rm.printable(cmd)) return jerr(fd, 400, "one line, 1 to 400 characters, printable text only");
    var info = RowJob{ .uid = uid, .tab = tab };
    hop(RowJob, &info, rowRun);
    const row = info.row orelse return jerr(fd, 404, "no such session");
    // The Mac is asked only when the (advanced) setting is on; a risky line is flagged on the card then, and never gates by itself.
    const need_mac = cfg().remote_mac_approval;
    const danger = need_mac and rm.isDangerous(cmd);
    var b = Bang{ .uid = uid, .tab = tab, .prefix = row.agent != .shell, .danger = danger, .created = nowS(), .state = .waiting, .dev = dev.id };
    @memcpy(b.cmd[0..cmd.len], cmd);
    b.cmd_len = @intCast(cmd.len);
    b.dev_name_len = @intCast(dev.name_len);
    @memcpy(b.dev_name[0..dev.name_len], dev.name[0..dev.name_len]);
    b.title_len = row.title_len;
    @memcpy(b.title[0..row.title_len], row.title[0..row.title_len]);
    mu.lock();
    // A free slot first, else the oldest finished one, so a result another phone has not read yet lasts as long as possible.
    var slot: ?*Bang = null;
    for (&bangs) |*s| if (s.state == .free) {
        slot = s;
        break;
    };
    if (slot == null) for (&bangs) |*s| if (s.state != .waiting and (slot == null or s.created < slot.?.created)) {
        slot = s;
    };
    if (slot == null) {
        mu.unlock();
        return jerr(fd, 429, "too many commands are waiting for approval on the Mac");
    }
    b.id = bang_next;
    bang_next += 1;
    slot.?.* = b;
    mu.unlock();
    var o = proto.Out.init(gpa);
    defer o.deinit();
    o.raw("{\"id\":") catch return;
    o.int(b.id) catch return;
    o.raw(",\"danger\":") catch return;
    o.boolean(danger) catch return;
    if (!need_mac) {
        var id = b.id;
        var j = DecideJob{ .id = &id, .allow = true, .by_mac = false };
        hop(DecideJob, &j, decideRun);
        o.raw(",\"status\":") catch return;
        o.str(@tagName(j.result)) catch return;
    } else {
        var id = b.id;
        var j = AskJob{ .id = &id };
        hop(AskJob, &j, askRun);
        audit(dev.idText(), "bang-asked", cmd);
        o.raw(",\"status\":\"waiting\"") catch return;
    }
    o.raw("}") catch return;
    respondJson(fd, 200, &o, "");
}

const AskJob = struct { id: *u32 };

fn askRun(j: *AskJob) void {
    host.askBang(j.id.*);
    host.onMainAfter(60_000, @ptrFromInt(j.id.*), bangTimeout);
}

fn bangTimeout(ctx: ?*anyopaque) callconv(.c) void {
    const id: u32 = @intCast(@intFromPtr(ctx));
    mu.lock();
    var cmd_copy: [rm.max_cmd]u8 = undefined;
    var n: usize = 0;
    var dev: [8]u8 = undefined;
    var hit = false;
    for (&bangs) |*b| if (b.id == id and b.state == .waiting) {
        b.state = .timeout;
        n = b.cmd_len;
        @memcpy(cmd_copy[0..n], b.cmd[0..n]);
        dev = b.dev;
        hit = true;
    };
    mu.unlock();
    if (hit) {
        audit(&dev, "bang-timeout", cmd_copy[0..n]);
        host.uiChanged();
    }
}

const DecideJob = struct { id: *u32, allow: bool, by_mac: bool, result: BangState = .failed };

fn decideRun(j: *DecideJob) void {
    j.result = decide(j.id.*, j.allow);
}

/// Main thread. The Mac's answer (or the immediate yes when no approval is needed): types the line, or records the refusal.
pub fn decide(id: u32, allow: bool) BangState {
    mu.lock();
    var snap: ?Bang = null;
    var go = false;
    for (&bangs) |*b| if (b.id == id and b.state == .waiting) {
        snap = b.*;
        // A phone that was revoked since it asked gets No whatever the Mac presses (stop and revoke also clear the question).
        go = allow and store.find(&b.dev) != null;
        if (!go) b.state = .denied;
    };
    mu.unlock();
    const b = snap orelse return .failed;
    if (!go) {
        audit(&b.dev, "bang-denied", if (allow) "phone no longer paired" else b.cmdText());
        return .denied;
    }
    var line: [rm.max_cmd + 3]u8 = undefined;
    const text = if (b.prefix) std.fmt.bufPrint(&line, "! {s}", .{b.cmdText()}) catch "" else b.cmdText();
    // The tab is read again: one that stopped running an agent (or started one) since the question gets no line.
    const row = host.rowFor(b.uid, b.tab, false);
    const same_tab = row != null and (row.?.agent != .shell) == b.prefix;
    const ok = same_tab and text.len > 0 and host.typeInto(b.uid, b.tab, text, true);
    mu.lock();
    for (&bangs) |*s| if (s.id == id) {
        s.state = if (ok) .sent else .failed;
    };
    mu.unlock();
    audit(&b.dev, if (ok) "bang-allowed" else "bang-failed", b.cmdText());
    kick();
    return if (ok) .sent else .failed;
}

pub fn bangOf(id: u32) ?Bang {
    mu.lock();
    defer mu.unlock();
    for (bangs) |b| if (b.id == id and b.state != .free) return b;
    return null;
}

fn bangStatus(fd: c_int, id_text: []const u8, dev: [8]u8) void {
    const id = std.fmt.parseInt(u32, id_text, 10) catch return jerr(fd, 400, "bad id");
    const b = bangOf(id) orelse return jerr(fd, 404, "unknown command");
    if (!std.mem.eql(u8, &b.dev, &dev)) return jerr(fd, 404, "unknown command"); // another phone's command
    var o = proto.Out.init(gpa);
    defer o.deinit();
    o.raw("{\"status\":") catch return;
    o.str(@tagName(b.state)) catch return;
    o.raw("}") catch return;
    respondJson(fd, 200, &o, "");
}

// Ports of every tab (the app's own scan covers the active tab only), and the proxy ticket table

const PortRow = struct { uid: u64, tab: u64, title: [64]u8, title_len: u8, port: u16, name: [16]u8, name_len: u8 };

const Ticket = struct { used: bool = false, port: u16 = 0, expires: i64 = 0, ticket: [32]u8 = @splat(0), dev: [8]u8 = @splat(0) };
var tickets: [16]Ticket = @splat(.{});

var port_cache: [64]PortRow = undefined;
var port_n: usize = 0;
var port_at: i64 = 0;
var port_mu = Mutex{};
const max_scan_tabs = 32;

const PgidJob = struct { a: std.mem.Allocator, rows: []types.Row = &.{} };

fn pgidRun(j: *PgidJob) void {
    j.rows = host.collect(j.a, false);
}

/// The ports listening in the foreground process group of each terminal tab, at most 8 per tab and 64 in all. The scan is
/// one `lsof` run on the calling (connection) thread and is cached for 4 seconds, so a burst of proxy requests runs it once.
fn portsFresh(a: std.mem.Allocator) []const PortRow {
    port_mu.lock();
    defer port_mu.unlock();
    return a.dupe(PortRow, portsLocked(a)) catch &.{};
}

fn portsLocked(a: std.mem.Allocator) []const PortRow {
    const now = nowS();
    if (now - port_at < 4 and port_at != 0) return port_cache[0..port_n];
    port_at = now;
    port_n = 0;
    var j = PgidJob{ .a = a };
    hop(PgidJob, &j, pgidRun);
    var cmd: std.ArrayList(u8) = .empty;
    var count: usize = 0;
    for (j.rows) |r| {
        if (r.pgid <= 0 or count >= max_scan_tabs) continue;
        cmd.print(a, "{s}{d}", .{ if (count > 0) "," else "", r.pgid }) catch return port_cache[0..0];
        count += 1;
    }
    if (count == 0) return port_cache[0..0];
    var line: std.ArrayList(u8) = .empty;
    line.print(a, "/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -a -g {s} -Fgcn 2>/dev/null", .{cmd.items}) catch return port_cache[0..0];
    const z = a.dupeSentinel(u8, line.items, 0) catch return port_cache[0..0];
    const out = fsutil.runShell(a, z, 128 * 1024) orelse return port_cache[0..0];
    var pgid: i64 = 0;
    var cname: []const u8 = "";
    var per_tab: [max_scan_tabs * 2]u8 = @splat(0);
    var it = std.mem.splitScalar(u8, out, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, "\r");
        if (l.len < 2) continue;
        switch (l[0]) {
            'p' => {
                pgid = 0;
                cname = "";
            },
            'g' => pgid = std.fmt.parseInt(i64, l[1..], 10) catch 0,
            'c' => cname = l[1..],
            'n' => {
                const colon = std.mem.lastIndexOfScalar(u8, l, ':') orelse continue;
                const port = std.fmt.parseInt(u16, l[colon + 1 ..], 10) catch continue;
                if (port < 1024 or port_n >= port_cache.len) continue;
                var dup = false;
                for (port_cache[0..port_n]) |p| dup = dup or p.port == port;
                if (dup) continue;
                for (j.rows, 0..) |r, ri| {
                    if (r.pgid != pgid or pgid == 0 or ri >= per_tab.len) continue;
                    if (per_tab[ri] >= 8) break;
                    per_tab[ri] += 1;
                    var row = PortRow{ .uid = r.uid, .tab = r.tab, .title = r.title, .title_len = r.title_len, .port = port, .name = undefined, .name_len = @intCast(@min(cname.len, 16)) };
                    @memcpy(row.name[0..row.name_len], cname[0..row.name_len]);
                    port_cache[port_n] = row;
                    port_n += 1;
                    break;
                }
            },
            else => {},
        }
    }
    std.mem.sort(PortRow, port_cache[0..port_n], {}, struct {
        fn lt(_: void, x: PortRow, y: PortRow) bool {
            return x.port < y.port;
        }
    }.lt);
    return port_cache[0..port_n];
}

fn portOpen(a: std.mem.Allocator, port: u16) bool {
    const list = portsFresh(a);
    var ports: [64]u16 = undefined;
    for (list, 0..) |p, i| ports[i] = p.port;
    return rm.portAllowed(port, ports[0..list.len], &.{ cur_port, rm.port_main, rm.port_dev });
}

fn ticketValid(port: u16, ticket: []const u8) ?[8]u8 {
    const now = nowS();
    mu.lock();
    defer mu.unlock();
    for (tickets) |t| {
        if (!t.used or t.expires < now or t.port != port or ticket.len != 32) continue;
        if (!std.crypto.timing_safe.eql([32]u8, t.ticket, ticket[0..32].*)) continue;
        const d = store.find(&t.dev) orelse return null;
        const lim = limits();
        if (now - d.last_seen > lim.idle_s or now - d.created > lim.abs_s) return null;
        return t.dev;
    }
    return null;
}

// Artifacts: a read-only list of the index MeowTerm kept earlier (the Artifacts screen itself was removed from the app).

fn artifactsIndexPath(buf: []u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/Library/Application Support/MeowTerm/artifacts.json", .{fsutil.home()}, 0) catch null;
}

fn artifactsList(a: std.mem.Allocator, o: *proto.Out) void {
    if (!cfg().remote_artifacts) return o.raw("{\"available\":false,\"reason\":\"Artifacts are switched off in MeowTerm Settings > Phone remote.\",\"items\":[]}") catch {};
    var pb: [700]u8 = undefined;
    const path = artifactsIndexPath(&pb) orelse return;
    const text = paths.readAll(a, path) orelse {
        return o.raw("{\"available\":false,\"reason\":\"MeowTerm has no artifact index on this Mac (the Artifacts screen was removed from the app).\",\"items\":[]}") catch {};
    };
    const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch {
        return o.raw("{\"available\":false,\"reason\":\"The artifact index could not be read.\",\"items\":[]}") catch {};
    };
    const root = if (parsed.value == .object) parsed.value.object else return;
    const entries = root.get("entries") orelse return;
    if (entries != .array) return;
    o.raw("{\"available\":true,\"reason\":\"\",\"items\":[") catch return;
    var n: usize = 0;
    for (entries.array.items) |e| {
        if (e != .object or n >= 200) continue;
        const src = strOf(e.object.get("source"));
        const id = strOf(e.object.get("id"));
        const kind = strOf(e.object.get("kind"));
        if (src.len == 0 or id.len == 0 or !showable(kind)) continue;
        if (intOf(e.object.get("missing_since")) > 0) continue;
        if (n > 0) o.raw(",") catch return;
        n += 1;
        o.raw("{\"id\":") catch return;
        var ib: [200]u8 = undefined;
        o.str(std.fmt.bufPrint(&ib, "{s}:{s}", .{ src, id }) catch "") catch return;
        o.raw(",\"title\":") catch return;
        o.str(strOf(e.object.get("title"))) catch return;
        o.raw(",\"source\":") catch return;
        o.str(src) catch return;
        o.raw(",\"kind\":") catch return;
        o.str(kind) catch return;
        o.raw(",\"mtime\":") catch return;
        o.int(intOf(e.object.get("mtime"))) catch return;
        o.raw("}") catch return;
    }
    o.raw("]}") catch return;
}

fn strOf(v: ?std.json.Value) []const u8 {
    const x = v orelse return "";
    return if (x == .string) x.string else "";
}

fn intOf(v: ?std.json.Value) i64 {
    const x = v orelse return 0;
    return if (x == .integer) x.integer else 0;
}

fn showable(kind: []const u8) bool {
    for ([_][]const u8{ "html", "htm", "md", "markdown", "txt", "text" }) |k| if (std.mem.eql(u8, kind, k)) return true;
    return false;
}

fn artifactGet(fd: c_int, h: *const rh.Head, a: std.mem.Allocator) void {
    if (!cfg().remote_artifacts) return jerr(fd, 404, "Artifacts are off");
    const want = queryValue(h.query, "id") orelse return jerr(fd, 400, "id missing");
    var wb: [200]u8 = undefined;
    const want_dec = percentDecode(&wb, want) orelse return jerr(fd, 400, "bad id");
    var pb: [700]u8 = undefined;
    const path = artifactsIndexPath(&pb) orelse return jerr(fd, 404, "no index");
    const text = paths.readAll(a, path) orelse return jerr(fd, 404, "no index");
    const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return jerr(fd, 404, "no index");
    const root = if (parsed.value == .object) parsed.value.object else return jerr(fd, 404, "no index");
    const entries = root.get("entries") orelse return jerr(fd, 404, "no index");
    if (entries != .array) return jerr(fd, 404, "no index");
    for (entries.array.items) |e| {
        if (e != .object) continue;
        var ib: [200]u8 = undefined;
        const id = std.fmt.bufPrint(&ib, "{s}:{s}", .{ strOf(e.object.get("source")), strOf(e.object.get("id")) }) catch continue;
        if (!std.mem.eql(u8, id, want_dec)) continue;
        const kind = strOf(e.object.get("kind"));
        if (!showable(kind)) return jerr(fd, 404, "not a text artifact");
        const file = strOf(e.object.get("path"));
        var zb: [1100]u8 = undefined;
        const fz = std.fmt.bufPrintSentinel(&zb, "{s}", .{file}, 0) catch return jerr(fd, 404, "bad path");
        var rb: [1100]u8 = undefined;
        const rp = sys.realpath(fz, &rb) orelse return jerr(fd, 404, "file is gone");
        const real = std.mem.span(rp);
        if (!rm.artifactPathOk(real, fsutil.home())) return jerr(fd, 403, "outside the artifact folders");
        const f = std.c.fopen(rp, "r") orelse return jerr(fd, 404, "file is gone");
        defer _ = std.c.fclose(f);
        if (fseek(f, 0, 2) != 0) return jerr(fd, 404, "unreadable");
        const size: usize = @intCast(@max(0, ftell(f)));
        if (size > 2 * 1024 * 1024) return jerr(fd, 413, "too large for the phone (over 2 MB)");
        _ = fseek(f, 0, 0);
        const buf = a.alloc(u8, size) catch return jerr(fd, 500, "memory");
        const n = std.c.fread(buf.ptr, 1, size, f);
        var o = proto.Out.init(gpa);
        defer o.deinit();
        o.raw("{\"title\":") catch return;
        o.str(strOf(e.object.get("title"))) catch return;
        o.raw(",\"kind\":") catch return;
        o.str(kind) catch return;
        o.raw(",\"text\":") catch return;
        o.str(buf[0..n]) catch return;
        o.raw("}") catch return;
        audit("-", "artifact", id);
        return respondJson(fd, 200, &o, "");
    }
    jerr(fd, 404, "no such artifact");
}

fn percentDecode(out: []u8, s: []const u8) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (n >= out.len) return null;
        if (s[i] == '%' and i + 2 < s.len) {
            out[n] = std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch return null;
            i += 2;
        } else out[n] = if (s[i] == '+') ' ' else s[i];
        n += 1;
    }
    return out[0..n];
}

// WebSocket

fn wsHandler(fd: c_int, h: *const rh.Head, dev: rm.Device) void {
    var acc: [28]u8 = undefined;
    const key = rh.wsAccept(h.ws_key, &acc);
    var head: [256]u8 = undefined;
    const resp = std.fmt.bufPrint(&head, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{key}) catch return;
    if (!sendAll(fd, resp, false)) return;
    const keep: c_int = 1;
    _ = sys.setsockopt(fd, sys.SOL_SOCKET, 0x0008, &keep, @sizeOf(c_int)); // SO_KEEPALIVE
    mu.lock();
    var idx: ?usize = null;
    for (&clients, 0..) |*c, i| if (!c.used) {
        client_seq +%= 1;
        c.* = .{ .used = true, .seq = client_seq, .fd = fd, .dev = dev.id };
        idx = i;
        break;
    };
    if (idx != null) _ = hub_n.fetchAdd(1, .acq_rel);
    mu.unlock();
    const slot = idx orelse return;
    audit(dev.idText(), "ws-open", "");
    updateChipSoon();
    kick();
    var buf: [16 * 1024]u8 = undefined;
    var have: usize = 0;
    loop: while (!stopping.load(.acquire)) {
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        const pr = sys.poll(&pfd, 1, -1);
        if (pr <= 0) continue;
        const n = sys.read(fd, buf[have..].ptr, buf.len - have);
        if (n <= 0) break;
        have += @intCast(n);
        while (have > 0) {
            const f = rh.decodeFrame(buf[0..have]) catch |e| switch (e) {
                error.Incomplete => if (have == buf.len) break :loop else break,
                else => break :loop,
            };
            switch (f.op) {
                .text => wsMessage(slot, fd, f.payload, dev.idText()),
                .ping => _ = wsSend(fd, .pong, f.payload),
                .close => break :loop,
                else => {},
            }
            std.mem.copyForwards(u8, buf[0 .. have - f.used], buf[f.used..have]);
            have -= f.used;
        }
    }
    mu.lock();
    clients[slot] = .{};
    _ = hub_n.fetchSub(1, .acq_rel);
    mu.unlock();
    audit(dev.idText(), "ws-close", "");
    updateChipSoon();
}

fn wsMessage(slot: usize, fd: c_int, payload: []const u8, dev_id: []const u8) void {
    const M = struct { t: []const u8 = "", key: []const u8 = "" };
    const parsed = std.json.parseFromSlice(M, gpa, payload, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    const m = parsed.value;
    const now = nowS();
    mu.lock();
    // A message from the phone is activity: it keeps the idle expiry away while the page is open.
    if (store.find(dev_id)) |d| d.last_seen = now;
    var pong = false;
    if (std.mem.eql(u8, m.t, "sub")) {
        if (m.key.len == 0 or m.key.len > 24 or types.parseKey(m.key) == null) return mu.unlock();
        const c = &clients[slot];
        @memcpy(c.sub[0..m.key.len], m.key);
        c.sub_len = @intCast(m.key.len);
        c.last_screen = 0;
        c.last_sessions = 0;
    } else if (std.mem.eql(u8, m.t, "unsub")) {
        clients[slot].sub_len = 0;
    } else if (std.mem.eql(u8, m.t, "ping")) {
        pong = true;
    }
    mu.unlock();
    if (std.mem.eql(u8, m.t, "sub")) kick();
    if (pong) _ = wsSend(fd, .text, "{\"t\":\"pong\"}");
}

// The proxy: /p/<port>/..., only ports of the user's tabs, always 127.0.0.1, auth on every request, WebSocket pass-through

/// The device behind a proxied request (ticket or cookie), or null.
fn proxyAuth(h: *const rh.Head, pp: rm.ProxyPath) ?[8]u8 {
    if (pp.ticket) |t| return ticketValid(pp.port, t);
    const d = authenticate(h) orelse return null;
    return d.id;
}

fn headerNameIs(l: []const u8, name: []const u8) bool {
    const c = std.mem.indexOfScalar(u8, l, ':') orelse return false;
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, l[0..c], " \t"), name);
}

fn upstreamConnect(port: u16) c_int {
    const fd = sys.socket(sys.AF_INET, sys.SOCK_STREAM, 0);
    if (fd < 0) return -1;
    sys.noSigPipe(fd);
    const addr = sys.loopback(port);
    if (sys.connect(fd, &addr, @sizeOf(sys.SockAddrIn)) != 0) {
        _ = sys.close(fd);
        return -1;
    }
    return fd;
}

fn readSome(fd: c_int, buf: []u8, timeout_ms: c_int) isize {
    var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
    const r = sys.poll(&pfd, 1, timeout_ms);
    if (r < 0) return -1;
    if (r == 0) return -2;
    return sys.read(fd, buf.ptr, buf.len);
}

fn proxyHandler(fd: c_int, h: *const rh.Head, have: []u8) void {
    if (!cfg().remote_proxy) return jerr(fd, 404, "local sites are off in Settings");
    const pp = rm.parseProxyPath(h.target) orelse return jerr(fd, 400, "bad path");
    const dev_id = proxyAuth(h, pp) orelse return jerr(fd, 401, "not paired");
    // A view-only phone may read pages (GET, HEAD) but not send anything that changes a dev server, nor open a WebSocket.
    if ((!h.is("GET") and !h.is("HEAD")) or h.upgrade_ws) {
        if (!devInput(&dev_id)) return jerr(fd, 403, read_only_msg);
    }
    // A ticket in the path cannot be guessed by another site; a cookie can be sent by one, so that path checks the Origin.
    if (pp.ticket == null and !h.is("GET") and !h.is("HEAD") and !rm.originOk(h.origin, h.host)) return jerr(fd, 403, "bad origin");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (!portOpen(a, pp.port)) return jerr(fd, 404, "that port is not open in one of your tabs");
    const up = upstreamConnect(pp.port);
    if (up < 0) return jerr(fd, 502, "the local server did not answer");
    defer _ = sys.close(up);
    // Registered so a revoke, the kill switch or `stop` can end this connection while it streams.
    const pslot = proxyRegister(fd, up, dev_id) orelse return jerr(fd, 503, "the remote is stopping or this phone was revoked");
    defer proxyUnregister(pslot);
    const ws_req = h.upgrade_ws;

    // The request to the dev server: never the phone's cookie or login, always its own Host and Origin.
    var req: std.ArrayList(u8) = .empty;
    req.print(a, "{s} {s} HTTP/{s}\r\nHost: 127.0.0.1:{d}\r\nConnection: {s}\r\n", .{ h.method, pp.rest, if (ws_req) "1.1" else "1.0", pp.port, if (ws_req) "Upgrade" else "close" }) catch return;
    if (!ws_req) req.appendSlice(a, "Accept-Encoding: identity\r\n") catch return;
    if (h.origin != null) req.print(a, "Origin: http://127.0.0.1:{d}\r\n", .{pp.port}) catch return;
    var lines = std.mem.splitSequence(u8, h.headers, "\r\n");
    while (lines.next()) |l| {
        if (l.len == 0) continue;
        const drop = [_][]const u8{ "host", "cookie", "authorization", "connection", "accept-encoding", "origin", "referer", "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "proxy-authorization", "x-http-method-override", "x-method-override", "x-http-method", "tailscale-user-login", "tailscale-user-name", "tailscale-user-profile-pic" };
        var skip = false;
        for (drop) |d| skip = skip or headerNameIs(l, d);
        if (skip) continue;
        req.print(a, "{s}\r\n", .{l}) catch return;
    }
    req.appendSlice(a, "\r\n") catch return;
    if (!sendAll(up, req.items, false)) return jerr(fd, 502, "the local server closed the connection");
    // The body: what came with the head, then the rest by Content-Length.
    var sent: usize = 0;
    const first = @min(have.len, h.content_length);
    if (first > 0 and !sendAll(up, have[0..first], false)) return;
    sent = first;
    var chunk: [8192]u8 = undefined;
    while (sent < h.content_length) {
        const n = readSome(fd, &chunk, 10_000);
        if (n <= 0) return;
        const take: usize = @min(@as(usize, @intCast(n)), h.content_length - sent);
        if (!sendAll(up, chunk[0..take], false)) return;
        sent += take;
    }

    // The response head.
    var hb: [rh.max_head]u8 = undefined;
    var hn: usize = 0;
    const end = while (true) {
        if (std.mem.indexOf(u8, hb[0..hn], "\r\n\r\n")) |e| break e;
        if (hn >= hb.len) return jerr(fd, 502, "the local server sent too long a header");
        const n = readSome(up, hb[hn..], 30_000);
        if (n == -2) return jerr(fd, 502, "the local server did not answer in time");
        if (n <= 0) return jerr(fd, 502, "the local server closed the connection");
        hn += @intCast(n);
    };
    const head_block = hb[0..end];
    const nl = std.mem.indexOf(u8, head_block, "\r\n") orelse head_block.len;
    const status_line = head_block[0..nl];
    const is_101 = std.mem.indexOf(u8, status_line, " 101") != null;
    var ctype: []const u8 = "";
    var cencoding: []const u8 = "";
    var clen: ?usize = null;
    var out: std.ArrayList(u8) = .empty;
    out.print(a, "{s}\r\n", .{status_line}) catch return;
    var hl = std.mem.splitSequence(u8, if (nl < head_block.len) head_block[nl + 2 ..] else "", "\r\n");
    // A page reached with a ticket keeps it in every redirect, cookie path and relative link, so the next request is still allowed.
    var prefix_buf: [96]u8 = undefined;
    const prefix = (if (pp.ticket) |t| std.fmt.bufPrint(&prefix_buf, "/p/{d}/~{s}", .{ pp.port, t }) else std.fmt.bufPrint(&prefix_buf, "/p/{d}", .{pp.port})) catch return;
    while (hl.next()) |l| {
        if (l.len == 0) continue;
        const c = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        const name = std.mem.trim(u8, l[0..c], " \t");
        const val = std.mem.trim(u8, l[c + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "content-type")) ctype = val;
        if (std.ascii.eqlIgnoreCase(name, "content-encoding")) cencoding = val;
        if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            clen = std.fmt.parseInt(usize, val, 10) catch null;
            continue; // written again below
        }
        if (std.ascii.eqlIgnoreCase(name, "connection") or std.ascii.eqlIgnoreCase(name, "keep-alive") or std.ascii.eqlIgnoreCase(name, "transfer-encoding") and !is_101) continue;
        if (std.ascii.eqlIgnoreCase(name, "strict-transport-security") or std.ascii.eqlIgnoreCase(name, "x-frame-options")) continue;
        if (std.ascii.eqlIgnoreCase(name, "location")) {
            // Only this server's own paths stay; anything else is dropped (no redirect to another host or port).
            if (rm.rewriteLocation(a, val, pp.port, prefix)) |nv| out.print(a, "Location: {s}\r\n", .{nv}) catch return;
            continue;
        }
        if (std.ascii.eqlIgnoreCase(name, "set-cookie")) {
            // Cookies of the dev server are scoped to its own path, so two servers never share one.
            if (rm.rewriteCookie(a, val, prefix)) |nv| out.print(a, "Set-Cookie: {s}\r\n", .{nv}) catch return;
            continue;
        }
        out.print(a, "{s}\r\n", .{l}) catch return;
    }
    if (is_101) {
        out.appendSlice(a, "\r\n") catch return;
        if (!sendAll(fd, out.items, false)) return;
        const rest = hb[end + 4 .. hn];
        if (rest.len > 0 and !sendAll(fd, rest, false)) return;
        return pipeBoth(fd, up);
    }
    // The page may not read the phone app's cookie or API: a sandbox without allow-same-origin gives it an opaque origin.
    out.appendSlice(a, "Content-Security-Policy: sandbox allow-scripts allow-forms allow-popups allow-modals allow-downloads\r\nCache-Control: no-store\r\nConnection: close\r\n") catch return;
    const is_html = std.ascii.startsWithIgnoreCase(ctype, "text/html") and cencoding.len == 0 and !h.is("HEAD");
    var body_have: std.ArrayList(u8) = .empty;
    body_have.appendSlice(a, hb[end + 4 .. hn]) catch return;
    if (is_html) {
        // Read the page (up to 2 MB) and put a <base> in it, so relative links stay under /p/<port>/.
        while (body_have.items.len < 2 * 1024 * 1024) {
            if (clen) |cl| if (body_have.items.len >= cl) break;
            const n = readSome(up, &chunk, 30_000);
            if (n <= 0) break;
            body_have.appendSlice(a, chunk[0..@intCast(n)]) catch return;
        }
        var base: [128]u8 = undefined;
        const base_href = std.fmt.bufPrint(&base, "{s}/", .{prefix}) catch return;
        const page = rm.injectBase(a, body_have.items, base_href) catch body_have.items;
        out.print(a, "Content-Length: {d}\r\n\r\n", .{page.len}) catch return;
        if (!sendAll(fd, out.items, false)) return;
        if (!h.is("HEAD")) _ = sendAll(fd, page, false);
        return;
    }
    if (clen) |cl| out.print(a, "Content-Length: {d}\r\n", .{cl}) catch return;
    out.appendSlice(a, "\r\n") catch return;
    if (!sendAll(fd, out.items, false)) return;
    if (body_have.items.len > 0 and !sendAll(fd, body_have.items, false)) return;
    var total = body_have.items.len;
    while (true) {
        if (clen) |cl| if (total >= cl) break;
        const n = readSome(up, &chunk, 60_000);
        if (n <= 0) break;
        if (!sendAll(fd, chunk[0..@intCast(n)], false)) break;
        total += @intCast(n);
    }
}

fn pipeBoth(a: c_int, b: c_int) void {
    var buf: [8192]u8 = undefined;
    while (!stopping.load(.acquire)) {
        var pfd = [_]sys.PollFd{
            .{ .fd = a, .events = sys.POLLIN, .revents = 0 },
            .{ .fd = b, .events = sys.POLLIN, .revents = 0 },
        };
        // A shutdown by `kickDevice` or `stop` wakes this poll (hang-up), the read returns 0 and the pipe ends.
        if (sys.poll(&pfd, 2, -1) <= 0) continue;
        for (pfd, 0..) |p, i| {
            if (p.revents == 0) continue;
            const src: c_int = if (i == 0) a else b;
            const dst: c_int = if (i == 0) b else a;
            const n = sys.read(src, &buf, buf.len);
            if (n <= 0) return;
            if (!sendAll(dst, buf[0..@intCast(n)], false)) return;
        }
    }
}

// Tailscale (docs: remote-phone-ux/v2/spec.md section 5 and 6). Three kinds of work, all on worker threads, one of each at a
// time: the probe (read-only: `status --json`, `serve status --json`), and one action (`up`, `up --json`, `serve --bg`) that
// only a button press starts. `remote-tailscale-run` off keeps the old behaviour: a file check and a command to copy.
// Everything shared is under `ts_mu`; the main thread reads it through `snapshot`.

var ts_mu = Mutex{};
var ts_busy = false;
var ts_probe = rs.Probe{};
var ts_dl: rs.Dl = .none;
var ts_dl_text: [120]u8 = undefined;
var ts_dl_text_len: usize = 0;
var ts_serve_job: rs.Sj = .none;
var ts_up_running = false;
/// A `serve` that exited 0 but whose entry `serve status` did not show in a form we read (spec U7): counted as linked.
var ts_serve_assumed = false;
var ts_job_busy = false;
var ts_job_line: [120]u8 = undefined;
var ts_job_line_len: usize = 0;
var ts_job_exit: i32 = 0;
var ts_admin: [200]u8 = undefined;
var ts_admin_len: usize = 0;
var ts_signin: [200]u8 = undefined;
var ts_signin_len: usize = 0;
var ts_signin_at: i64 = 0;
var ts_url: [120]u8 = undefined;
var ts_url_len: usize = 0;
var ts_pid = std.atomic.Value(i32).init(0);
var ts_cancel = std.atomic.Value(bool).init(false);

/// The app bundle first (its binary is the CLI with TAILSCALE_BE_CLI=1), then the wrappers and Homebrew.
const ts_bins = [_][:0]const u8{ "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale" };
const ts_app_bin = ts_bins[0];

pub fn httpsPort() u16 {
    return if (paths.dev) 8443 else 443;
}

fn tsBin() ?[:0]const u8 {
    for (ts_bins) |b| if (fsutil.exists(b)) return b;
    return null;
}

/// The setup card was opened or Recheck was pressed (main thread): one probe, unless one is running.
pub fn refreshTailscale() void {
    if (host.test_mode) return;
    ts_mu.lock();
    if (ts_busy) {
        ts_mu.unlock();
        return;
    }
    ts_busy = true;
    ts_mu.unlock();
    const t = std.Thread.spawn(.{}, tsWorker, .{}) catch {
        ts_mu.lock();
        ts_busy = false;
        ts_mu.unlock();
        return;
    };
    t.detach();
}

fn tsWorker() void {
    var pr = rs.Probe{};
    const run_ok = cfg().remote_tailscale_run;
    const bin = tsBin();
    pr.installed = bin != null;
    if (run_ok and bin != null) {
        const out = gpa.alloc(u8, 64 * 1024) catch null;
        if (out) |o| {
            defer gpa.free(o);
            const be = std.mem.endsWith(u8, bin.?, "/MacOS/Tailscale");
            var av = rs.Argv{};
            rs.buildArgv(&av, .status, httpsPort(), configuredPort());
            const r = tsrun.run(bin.?, av.slice(), be, false, 5000, o, null, null, null);
            if (r.started and !r.timed_out and rs.parseStatus(o[0..r.len], &pr)) {
                pr.cli_ok = true;
                rs.buildArgv(&av, .serve_status, httpsPort(), configuredPort());
                const r2 = tsrun.run(bin.?, av.slice(), be, false, 5000, o, null, null, null);
                if (r2.started and !r2.timed_out) rs.parseServeStatus(o[0..r2.len], pr.dnsText(), httpsPort(), configuredPort(), &pr);
            }
        }
    }
    // A manual host (Settings, advanced) is used when Tailscale tells none.
    if (pr.dns_len == 0 and cfg().remote_host.len > 0) {
        const h = cfg().remote_host;
        pr.dns_len = @min(pr.dns.len, h.len);
        @memcpy(pr.dns[0..pr.dns_len], h[0..pr.dns_len]);
    }
    pr.checked = true;
    ts_mu.lock();
    if (ts_serve_assumed and !pr.serve_entry) {
        pr.serve_entry = true;
        pr.serve_proxy_ok = true;
    }
    ts_probe = pr;
    var ub: [160]u8 = undefined;
    const base = rs.linkBase(&ub, pr.dnsText(), httpsPort());
    @memcpy(ts_url[0..base.len], base);
    ts_url_len = base.len;
    ts_busy = false;
    ts_mu.unlock();
    updateChipSoon();
}

pub const TsAction = enum { up, signin, link };

/// A button press (main thread): starts the action on a worker unless one is running. Returns false when busy or off.
pub fn tsAction(a: TsAction) bool {
    if (host.test_mode) return false; // a test copy never changes this Mac's Tailscale
    if (!cfg().remote_tailscale_run) return false;
    const bin = tsBin() orelse return false;
    ts_mu.lock();
    if (ts_job_busy) {
        ts_mu.unlock();
        return false;
    }
    ts_job_busy = true;
    ts_cancel.store(false, .release);
    ts_job_line_len = 0;
    ts_job_exit = 0;
    ts_admin_len = 0;
    switch (a) {
        .up => ts_up_running = true,
        .signin => {
            ts_up_running = true;
            ts_signin_len = 0;
            ts_signin_at = nowS();
        },
        .link => {
            ts_serve_job = .running;
        },
    }
    ts_mu.unlock();
    const t = std.Thread.spawn(.{}, tsJob, .{ a, bin }) catch {
        ts_mu.lock();
        ts_job_busy = false;
        ts_up_running = false;
        if (ts_serve_job == .running) ts_serve_job = .none;
        ts_mu.unlock();
        return false;
    };
    t.detach();
    updateChip();
    return true;
}

var up_parser = rs.UpParser{};

fn upSink(_: ?*anyopaque, bytes: []const u8) void {
    up_parser.feed(bytes);
    if (up_parser.url_len == 0) return;
    const url = up_parser.urlText();
    if (!rs.signInUrlOk(url)) return;
    ts_mu.lock();
    const fresh = ts_signin_len == 0;
    if (fresh) {
        @memcpy(ts_signin[0..url.len], url);
        ts_signin_len = url.len;
    }
    ts_mu.unlock();
    if (fresh) updateChipSoon();
}

fn tsJob(a: TsAction, bin: [:0]const u8) void {
    const out = gpa.alloc(u8, 64 * 1024) catch {
        tsJobEnd(a, .{}, "");
        return;
    };
    defer gpa.free(out);
    const be = std.mem.endsWith(u8, bin, "/MacOS/Tailscale");
    var av = rs.Argv{};
    switch (a) {
        .up => rs.buildArgv(&av, .up, httpsPort(), configuredPort()),
        .signin => rs.buildArgv(&av, .up_json, httpsPort(), configuredPort()),
        .link => rs.buildArgv(&av, .serve, httpsPort(), configuredPort()),
    }
    up_parser = .{};
    const timeout: u32 = switch (a) {
        .up => 65_000,
        .signin => 305_000,
        .link => 20_000,
    };
    const r = tsrun.run(bin, av.slice(), be, a != .signin, timeout, out, &ts_pid, &ts_cancel, if (a == .signin) tsrun.Sink{ .ctx = null, .f = upSink } else null);
    tsJobEnd(a, r, out[0..r.len]);
}

fn tsJobEnd(a: TsAction, r: tsrun.Result, text: []const u8) void {
    var https = false;
    {
        ts_mu.lock();
        ts_job_line_len = @min(ts_job_line.len, rs.lastLine(text, ts_job_line.len).len);
        @memcpy(ts_job_line[0..ts_job_line_len], rs.lastLine(text, ts_job_line.len)[0..ts_job_line_len]);
        ts_job_exit = if (r.cancelled) 0 else r.exit;
        const adm = rs.findAdminUrl(text);
        ts_admin_len = @min(ts_admin.len, adm.len);
        @memcpy(ts_admin[0..ts_admin_len], adm[0..ts_admin_len]);
        ts_mu.unlock();
    }
    ts_mu.lock();
    ts_job_busy = false;
    ts_up_running = false;
    ts_mu.unlock();
    if (a == .link) {
        // The entry is the truth, whatever the exit code says (spec 5.4).
        refreshSync();
        ts_mu.lock();
        const have = ts_probe.serve_entry and ts_probe.serve_proxy_ok;
        const certs = ts_probe.cert_domains;
        if (r.cancelled) {
            ts_serve_job = .none;
        } else if (have) {
            ts_serve_job = .none;
        } else if (r.exit == 0 and !r.timed_out) {
            ts_serve_assumed = true;
            ts_probe.serve_entry = true;
            ts_probe.serve_proxy_ok = true;
            ts_serve_job = .none;
        } else {
            https = (certs == 0 and text.len > 0) or rs.looksHttpsOff(text);
            ts_serve_job = if (https) .https else .failed;
        }
        ts_mu.unlock();
    } else refreshSync();
    updateChipSoon();
}

/// A probe on this (worker) thread, so the job's result is read before the state is shown.
fn refreshSync() void {
    ts_mu.lock();
    const was = ts_busy;
    ts_busy = true;
    ts_mu.unlock();
    if (was) {
        // A probe is running: wait for it, then read once more.
        var n: u32 = 0;
        while (n < 60) : (n += 1) {
            _ = sys.usleep(100_000);
            ts_mu.lock();
            const b = ts_busy;
            ts_mu.unlock();
            if (!b) break;
        }
        ts_mu.lock();
        ts_busy = true;
        ts_mu.unlock();
    }
    tsWorker();
}

/// Cancel (a button) or the card closed or the remote went off: ends the running action.
pub fn tsCancel() void {
    ts_cancel.store(true, .release);
    tsrun.terminate(&ts_pid);
}

/// Quit: no Tailscale command outlives the app.
pub fn tsShutdown() void {
    tsCancel();
}

/// The `https` or `failed` result is cleared so the card is back at "Link" (Try again / I turned it on).
pub fn tsClearServe() void {
    ts_mu.lock();
    if (ts_serve_job != .running) ts_serve_job = .none;
    ts_mu.unlock();
}

/// The download of the installer, as the app glue reports it (ipc/remote.zig).
pub fn setDownload(d: rs.Dl, text: []const u8) void {
    ts_mu.lock();
    ts_dl = d;
    ts_dl_text_len = @min(ts_dl_text.len, text.len);
    @memcpy(ts_dl_text[0..ts_dl_text_len], text[0..ts_dl_text_len]);
    ts_mu.unlock();
    updateChipSoon();
}

// What the UI reads (main thread)

pub const Snapshot = struct {
    enabled: bool,
    listening: bool,
    bind_failed: bool,
    bind_error: []const u8,
    port: u16,
    devices: u32,
    connected: u32,
    steps: [5]rm.Step,
    pairing_left: i64,
    ts_busy: bool,
    ts_checked: bool,
    /// The link base, `https://<host>` (empty when no host is known).
    url: []const u8,
    setup: rs.Setup,
    probe: rs.Probe,
    run: bool,
    https_port: u16,
    dl_text: []const u8,
    job_line: []const u8,
    job_exit: i32,
    admin_url: []const u8,
    signin_url: []const u8,
    signin_at: i64,
    job_busy: bool,
    up_running: bool,
    phone_marked: bool,
};

/// A test copy never runs the server or Tailscale. The state it shows is the word in the environment's MEOWTERM_HOME/phone-state.
fn testSetup() ?rs.Setup {
    if (!host.test_mode) return null;
    var pb: [700]u8 = undefined;
    const home = std.mem.span(std.c.getenv("MEOWTERM_HOME") orelse return null);
    const p = std.fmt.bufPrintSentinel(&pb, "{s}/phone-state", .{home}, 0) catch return null;
    const text = paths.readAll(gpa, p) orelse return null;
    defer gpa.free(text);
    return std.meta.stringToEnum(rs.Setup, std.mem.trim(u8, text, " \n"));
}

var snap_url: [120]u8 = undefined;
var snap_dl: [120]u8 = undefined;
var snap_line: [120]u8 = undefined;
var snap_admin: [200]u8 = undefined;
var snap_signin: [200]u8 = undefined;

pub fn snapshot() Snapshot {
    ts_mu.lock();
    const probe = ts_probe;
    const busy = ts_busy;
    const ul = ts_url_len;
    @memcpy(snap_url[0..ul], ts_url[0..ul]);
    const dl = ts_dl;
    const dll = ts_dl_text_len;
    @memcpy(snap_dl[0..dll], ts_dl_text[0..dll]);
    const sj = ts_serve_job;
    const upr = ts_up_running;
    const ll = ts_job_line_len;
    @memcpy(snap_line[0..ll], ts_job_line[0..ll]);
    const jexit = ts_job_exit;
    const al = ts_admin_len;
    @memcpy(snap_admin[0..al], ts_admin[0..al]);
    const sl = ts_signin_len;
    @memcpy(snap_signin[0..sl], ts_signin[0..sl]);
    const sat = ts_signin_at;
    const jbusy = ts_job_busy;
    ts_mu.unlock();
    mu.lock();
    defer mu.unlock();
    const devs: u32 = @intCast(store.count());
    const now = nowS();
    const run = cfg().remote_tailscale_run;
    const setup = testSetup() orelse rs.next(.{
        .enabled = cfg().remote_enabled,
        .run = run,
        .bind_failed = bind_failed,
        .dl = dl,
        .probe = probe,
        .serve = sj,
        .up_running = upr,
        .devices = devs,
    });
    return .{
        .enabled = cfg().remote_enabled,
        .listening = running,
        .bind_failed = bind_failed,
        .bind_error = bind_err[0..bind_err_len],
        .port = if (running) cur_port else configuredPort(),
        .devices = devs,
        .connected = connectedDevices(),
        .steps = rs.marks(setup, run, cfg().remote_phone_tailscale or probe.phone_peer, devs),
        .pairing_left = pairing.remaining(now),
        .ts_busy = busy,
        .ts_checked = probe.checked,
        .url = snap_url[0..ul],
        .setup = setup,
        .probe = probe,
        .run = run,
        .https_port = httpsPort(),
        .dl_text = snap_dl[0..dll],
        .job_line = snap_line[0..ll],
        .job_exit = jexit,
        .admin_url = snap_admin[0..al],
        .signin_url = snap_signin[0..sl],
        .signin_at = sat,
        .job_busy = jbusy,
        .up_running = upr,
        .phone_marked = cfg().remote_phone_tailscale,
    };
}

pub const DeviceView = struct { id: [8]u8, name: [40]u8, name_len: u8, input: bool, last_seen: i64, connected: bool };

pub fn deviceList(out: []DeviceView) usize {
    mu.lock();
    defer mu.unlock();
    var n: usize = 0;
    for (store.devs) |d| {
        if (!d.used or n >= out.len) continue;
        var conn = false;
        for (clients) |c| conn = conn or (c.used and std.mem.eql(u8, &c.dev, &d.id));
        out[n] = .{ .id = d.id, .name = d.name, .name_len = d.name_len, .input = d.input, .last_seen = d.last_seen, .connected = conn };
        n += 1;
    }
    return n;
}

pub fn revokeDevice(id: []const u8) void {
    mu.lock();
    const ok = store.revoke(id);
    if (ok) {
        saveLocked();
        kickDevice(id);
    }
    mu.unlock();
    if (ok) audit("mac", "revoke", id);
    afterKick("mac");
    updateChip();
}

/// Turns Input on or off for the device (by id, read under the lock, so the flag flipped is the one stored now).
pub fn toggleDeviceInput(id: []const u8) void {
    mu.lock();
    var on = false;
    if (store.find(id)) |d| {
        d.input = !d.input;
        on = d.input;
        saveLocked();
    }
    mu.unlock();
    audit("mac", if (on) "input-on" else "input-off", id);
    updateChip();
}

/// The oldest `!` question still waiting for the Mac, if any.
pub fn nextWaiting() ?u32 {
    mu.lock();
    defer mu.unlock();
    var best: ?u32 = null;
    for (bangs) |b| if (b.state == .waiting and (best == null or b.id < best.?)) {
        best = b.id;
    };
    return best;
}

pub fn setDeviceInput(id: []const u8, on: bool) void {
    mu.lock();
    if (store.find(id)) |d| {
        d.input = on;
        saveLocked();
    }
    mu.unlock();
    audit("mac", if (on) "input-on" else "input-off", id);
    updateChip();
}

/// The kill switch: every phone is revoked, every socket closed, the server stops and the switch goes off.
pub fn killSwitch() void {
    mu.lock();
    store.revokeAll();
    saveLocked();
    kickDevice("");
    pairing.cancel();
    mu.unlock();
    afterKick("mac");
    audit("mac", "kill-switch", "all devices revoked");
    host.commit("remote-enabled", "false");
}

pub const Pair = struct { code: [2 * rm.pair_bytes]u8, link: [200]u8, link_len: usize, left: i64 };

/// A new one-time code (the old one stops working) and the text the QR holds.
pub fn issuePairing() ?Pair {
    if (!running) return null;
    var b: [rm.pair_bytes]u8 = undefined;
    randomBytes(&b);
    var p: Pair = undefined;
    _ = rm.hex(&p.code, &b);
    const now = nowS();
    mu.lock();
    pairing.issue(&p.code, now);
    // The person at the Mac asked for a code: counts from earlier failures (a locked pairing) are cleared.
    pair_limit.reset();
    auth_limit.reset();
    mu.unlock();
    ts_mu.lock();
    const base: []const u8 = ts_url[0..ts_url_len];
    const lk: []const u8 = std.fmt.bufPrint(&p.link, "{s}/#p={s}", .{ base, p.code }) catch &.{};
    p.link_len = lk.len;
    ts_mu.unlock();
    if (base.len == 0) {
        const l2: []const u8 = std.fmt.bufPrint(&p.link, "{s}", .{p.code}) catch &.{};
        p.link_len = l2.len;
    }
    p.left = rm.pair_ttl_s;
    audit("mac", "pair-code", "shown");
    updateChip();
    return p;
}

pub fn pairingCancel() void {
    mu.lock();
    pairing.cancel();
    mu.unlock();
}

/// The QR matrix of `text`, or null when it does not fit.
pub fn qrOf(text: []const u8) ?qr.Qr {
    return qr.encode(text);
}

// The chip

var chip_state = std.atomic.Value(u8).init(0);
/// How many of the five setup steps are done, for the chip's words.
var chip_done = std.atomic.Value(u32).init(0);
var chip_count = std.atomic.Value(u32).init(0);

pub fn chipNow() struct { state: rm.ChipState, count: u32, on: bool } {
    return .{ .state = @fromBackingInt(@intCast(chip_state.load(.acquire))), .count = chip_count.load(.acquire), .on = cfg().remote_chip };
}

/// The chip's tooltip: its state in words (the bind error when the port is busy).
pub fn chipLabelNow(buf: []u8) []const u8 {
    const c = chipNow();
    if (c.state == .failed and bind_err_len > 0) return std.fmt.bufPrint(buf, "Phone remote: {s}", .{bind_err[0..bind_err_len]}) catch "Phone remote: error";
    if (c.state == .setup) return std.fmt.bufPrint(buf, "Phone remote: {d} of 5 done", .{chip_done.load(.acquire)}) catch "Phone remote";
    return rm.chipLabel(buf, c.state, c.count);
}

/// Main thread: recomputes the chip and redraws the title rows when it changed.
pub fn updateChip() void {
    const s = snapshot();
    const state = rm.chipState(.{ .enabled = s.enabled, .bind_failed = s.bind_failed, .ready = rs.doneCount(s.steps) == rs.step_count, .connected = s.connected });
    chip_state.store(@backingInt(state), .release);
    chip_count.store(s.connected, .release);
    chip_done.store(@intCast(rs.doneCount(s.steps)), .release);
    host.uiChanged();
}

fn chipHop(_: ?*anyopaque) callconv(.c) void {
    updateChip();
}

/// From any thread.
pub fn updateChipSoon() void {
    host.onMain(null, chipHop);
}
